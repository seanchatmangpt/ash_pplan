defmodule AshPPlan.POWL.Planner.FixedOd do
  @moduledoc """
  Pure-Elixir Fixed-Method Outcome-Dependent (`FixedOd`) FOND + Chronicle STN planner
  facade delegating to `AshPPlan.Planlaw.Engine`:

  - Opcode `0x0305` (`planlaw_fond::and_star_cyclic`): strong-cyclic FOND policy synthesis.
  - Opcode `0x0306` (`planlaw_chronicle::stn_farkas`): Simple Temporal Network consistency.
  - `0xE906` branch synchronization discipline: every compound task and parallel branch
    must commit to a single synchronized method across concurrent outcomes (no AO* sync drift).

  100% pure Elixir (`FMAM_POPCORN=1` compatible, zero native NIF/WASM host calls, zero ambient clock).
  """

  alias AshPPlan.Planlaw.Codec

  @opcode_fond 0x0305
  @opcode_stn 0x0306
  @refusal_code_atoms %{
    0xE502 => :"0xE502",
    0xE605 => :"0xE605",
    0xE906 => :"0xE906"
  }

  @doc """
  Verify `0xE906` branch synchronization across compound tasks and parallel branches.

  Refuses with `{:error, g_hex_refusal}` (`0xE906`) when `branch_sync: false`,
  `branch_sync_ok?: false`, `desynced_branches` is non-empty, or any compound task
  commits conflicting methods across branches/outcomes.
  """
  @spec verify_branch_sync(map()) :: :ok | {:error, map()}
  def verify_branch_sync(problem) when is_map(problem) do
    cond do
      Map.get(problem, :branch_sync, true) == false or
          Map.get(problem, :branch_sync_ok?, true) == false ->
        refuse(0xE906, %{reason_detail: :branch_sync_disabled})

      Map.get(problem, :desynced_branches, []) != [] ->
        refuse(0xE906, %{
          reason_detail: :desynced_branches,
          branches: Map.get(problem, :desynced_branches)
        })

      conflict = find_method_conflict(problem) ->
        refuse(0xE906, %{reason_detail: :conflicting_branch_methods, conflict: conflict})

      true ->
        :ok
    end
  end

  @doc """
  Solve a Fixed-OD planning problem (`0xE906` branch sync + optional `0x0306` STN + `0x0305` FOND).
  """
  @spec plan(map(), keyword()) :: {:ok, map()} | {:error, map()}
  def plan(problem, opts \\ []) when is_map(problem) and is_list(opts) do
    with :ok <- verify_branch_sync(problem),
         {:ok, stn_res} <- maybe_solve_stn(problem, opts),
         {:ok, fond_res} <- maybe_solve_fond(problem, opts) do
      {:ok,
       %{
         status: :solved,
         branch_sync: :verified,
         fond: fond_res,
         stn: stn_res
       }}
    end
  end

  @doc """
  Synthesize a strong-cyclic FOND policy via `AshPPlan.Planlaw.Engine` opcode `0x0305`.
  """
  @spec solve_fond(map(), keyword()) :: {:ok, map()} | {:error, map()}
  def solve_fond(problem, opts \\ []) when is_map(problem) and is_list(opts) do
    with :ok <- verify_branch_sync(problem),
         {:ok, payload} <- encode_fond_payload(problem),
         {:ok, resp} <- call_engine(@opcode_fond, payload, opts) do
      decode_fond_response(resp)
    end
  end

  @doc """
  Verify temporal consistency and compute earliest-start schedule via `AshPPlan.Planlaw.Engine`
  opcode `0x0306`.
  """
  @spec solve_temporal_stn(map(), keyword()) :: {:ok, map()} | {:error, map()}
  def solve_temporal_stn(stn, opts \\ []) when is_map(stn) and is_list(opts) do
    mode = Keyword.get(opts, :mode, Map.get(stn, :mode, :bellman_ford))

    with {:ok, payload} <- encode_stn_payload(stn, mode),
         {:ok, resp} <- call_engine(@opcode_stn, payload, opts) do
      decode_stn_response(resp, mode)
    end
  end

  @doc "Encode a FOND CSR or ergonomic action-table problem into `0x0305` slice-v1 payload."
  @spec encode_fond_payload(map()) :: {:ok, binary()} | {:error, map()}
  def encode_fond_payload(
        %{
          n_states: n_states,
          init: init,
          st_off: st_off,
          act_op: act_op,
          out_off: out_off,
          out_idx: out_idx
        } = p
      ) do
    goal = Map.get(p, :goal) || goal_bits_from_list(n_states, Map.get(p, :goals, []))
    encode_fond_csr(n_states, init, goal, st_off, act_op, out_off, out_idx)
  end

  def encode_fond_payload(%{n_states: n_states, init: init, actions: actions} = p)
      when is_integer(n_states) and n_states > 0 and is_list(actions) do
    goal = Map.get(p, :goal) || goal_bits_from_list(n_states, Map.get(p, :goals, []))

    sorted =
      actions
      |> Enum.map(fn act ->
        {Map.fetch!(act, :state), Map.fetch!(act, :op), Map.get(act, :outcomes, [])}
      end)
      |> Enum.sort_by(&elem(&1, 0))

    counts =
      Enum.reduce(sorted, %{}, fn {s, _op, _outs}, acc -> Map.update(acc, s, 1, &(&1 + 1)) end)

    {st_off_rev, _} =
      Enum.reduce(0..(n_states - 1), {[0], 0}, fn s, {acc, cur} ->
        nxt = cur + Map.get(counts, s, 0)
        {[nxt | acc], nxt}
      end)

    st_off = Enum.reverse(st_off_rev)
    act_op = Enum.map(sorted, &elem(&1, 1))

    {out_off_rev, out_idx_rev, _} =
      Enum.reduce(sorted, {[0], [], 0}, fn {_s, _op, outs}, {offs, idx_acc, cur} ->
        nxt = cur + length(outs)
        {[nxt | offs], Enum.reverse(outs, idx_acc), nxt}
      end)

    out_off = Enum.reverse(out_off_rev)
    out_idx = Enum.reverse(out_idx_rev)
    encode_fond_csr(n_states, init, goal, st_off, act_op, out_off, out_idx)
  end

  def encode_fond_payload(_), do: refuse(0xE502, %{detail: :invalid_fond_problem})

  defp encode_fond_csr(n_states, init, goal, st_off, act_op, out_off, out_idx)
       when is_integer(n_states) and n_states > 0 and is_integer(init) and init >= 0 and
              is_list(goal) and is_list(st_off) and is_list(act_op) and is_list(out_off) and
              is_list(out_idx) do
    n_actions = length(act_op)
    n_out = length(out_idx)

    if length(goal) == n_states and length(st_off) == n_states + 1 and
         length(out_off) == n_actions + 1 do
      bin =
        IO.iodata_to_binary([
          <<n_states::unsigned-little-32, n_actions::unsigned-little-32,
            init::unsigned-little-32>>,
          for(g <- goal, do: <<g::unsigned-little-32>>),
          for(o <- st_off, do: <<o::unsigned-little-32>>),
          for(op <- act_op, do: <<op::unsigned-little-32>>),
          for(o <- out_off, do: <<o::unsigned-little-32>>),
          <<n_out::unsigned-little-32>>,
          for(t <- out_idx, do: <<t::unsigned-little-32>>)
        ])

      {:ok, bin}
    else
      refuse(0xE502, %{detail: :invalid_fond_csr_lengths})
    end
  end

  defp encode_fond_csr(_, _, _, _, _, _, _),
    do: refuse(0xE502, %{detail: :invalid_fond_csr_types})

  @doc "Decode `0x0305` slice-v1 response payload into a policy map."
  @spec decode_fond_response(binary()) :: {:ok, map()} | {:error, map()}
  def decode_fond_response(<<n::unsigned-little-32, rest::binary>>)
      when byte_size(rest) == n * 8 do
    states_bytes = n * 4
    <<states_bin::binary-size(^states_bytes), ops_bin::binary-size(^states_bytes)>> = rest
    states = for <<s::unsigned-little-32 <- states_bin>>, do: s
    ops = for <<op::unsigned-little-32 <- ops_bin>>, do: op
    {:ok, %{n: n, states: states, ops: ops, policy: Map.new(Enum.zip(states, ops))}}
  end

  def decode_fond_response(_), do: refuse(0xE502, %{detail: :invalid_fond_response})

  @doc "Encode an STN CSR or constraint-edge map into `0x0306` slice-v1 payload."
  @spec encode_stn_payload(map(), :bellman_ford | :floyd_warshall) ::
          {:ok, binary()} | {:error, map()}
  def encode_stn_payload(stn, mode \\ :bellman_ford)

  def encode_stn_payload(%{n: n, row_off: row_off, col: col, w: w}, mode)
      when is_integer(n) and n > 0 and is_list(row_off) and is_list(col) and is_list(w) and
             length(col) == length(w) and length(row_off) == n + 1 and
             mode in [:bellman_ford, :floyd_warshall] do
    if Enum.all?(col, &(is_integer(&1) and &1 >= 0 and &1 < n)) and
         Enum.all?(w, &is_integer/1) and
         Enum.all?(row_off, &(is_integer(&1) and &1 >= 0)) do
      mode_byte = if mode == :floyd_warshall, do: <<1>>, else: <<0>>
      m = length(col)

      bin =
        IO.iodata_to_binary([
          <<n::unsigned-little-32, m::unsigned-little-32>>,
          for(r <- row_off, do: <<r::unsigned-little-32>>),
          for(c <- col, do: <<c::unsigned-little-32>>),
          for(wt <- w, do: <<wt::signed-little-64>>),
          mode_byte
        ])

      {:ok, bin}
    else
      refuse(0xE502, %{detail: :invalid_stn_csr_values})
    end
  end

  def encode_stn_payload(%{n: n} = stn, mode)
      when is_integer(n) and n > 0 and mode in [:bellman_ford, :floyd_warshall] do
    edges = Map.get(stn, :constraints) || Map.get(stn, :edges) || []

    if is_list(edges) and
         Enum.all?(edges, fn
           {u, v, wt} when is_integer(u) and is_integer(v) and is_integer(wt) ->
             u >= 0 and u < n and v >= 0 and v < n

           _ ->
             false
         end) do
      sorted = Enum.sort_by(edges, &elem(&1, 0))

      counts =
        Enum.reduce(sorted, %{}, fn {u, _v, _w}, acc -> Map.update(acc, u, 1, &(&1 + 1)) end)

      {row_off_rev, _} =
        Enum.reduce(0..(n - 1), {[0], 0}, fn u, {acc, cur} ->
          nxt = cur + Map.get(counts, u, 0)
          {[nxt | acc], nxt}
        end)

      encode_stn_payload(
        %{
          n: n,
          row_off: Enum.reverse(row_off_rev),
          col: Enum.map(sorted, &elem(&1, 1)),
          w: Enum.map(sorted, &elem(&1, 2))
        },
        mode
      )
    else
      refuse(0xE502, %{detail: :invalid_stn_edges})
    end
  end

  def encode_stn_payload(_, _), do: refuse(0xE502, %{detail: :invalid_stn_problem})

  @doc "Decode `0x0306` slice-v1 response payload."
  @spec decode_stn_response(binary(), :bellman_ford | :floyd_warshall) ::
          {:ok, map()} | {:error, map()}
  def decode_stn_response(<<n::unsigned-little-32, rest::binary>>, :bellman_ford)
      when byte_size(rest) == n * 8 do
    schedule = for <<t::signed-little-64 <- rest>>, do: t
    {:ok, %{mode: :bellman_ford, n: n, schedule: schedule}}
  end

  def decode_stn_response(<<n::unsigned-little-32, rest::binary>>, :floyd_warshall)
      when byte_size(rest) == n * n * 8 do
    bounds = for <<b::signed-little-64 <- rest>>, do: b
    {:ok, %{mode: :floyd_warshall, n: n, bounds: bounds}}
  end

  def decode_stn_response(_, _), do: refuse(0xE502, %{detail: :invalid_stn_response})

  # --- Private helpers ---

  defp maybe_solve_stn(problem, opts) do
    cond do
      is_map(Map.get(problem, :stn)) ->
        solve_temporal_stn(problem.stn, opts)

      is_list(Map.get(problem, :temporal_constraints)) and
          is_integer(Map.get(problem, :n_timepoints)) ->
        solve_temporal_stn(
          %{n: problem.n_timepoints, constraints: problem.temporal_constraints},
          opts
        )

      true ->
        {:ok, nil}
    end
  end

  defp maybe_solve_fond(problem, opts) do
    if Map.has_key?(problem, :actions) or Map.has_key?(problem, :st_off) do
      solve_fond(problem, opts)
    else
      {:ok, nil}
    end
  end

  defp find_method_conflict(problem) do
    case Map.fetch(problem, :branch_methods) do
      :error ->
        nil

      {:ok, nil} ->
        nil

      {:ok, branches} when is_map(branches) ->
        if Enum.all?(Map.values(branches), &is_map/1) do
          branches
          |> Map.values()
          |> Enum.reduce(%{}, fn assignments, acc ->
            Enum.reduce(assignments, acc, fn {task, method}, m ->
              Map.update(m, task, MapSet.new([method]), &MapSet.put(&1, method))
            end)
          end)
          |> Enum.find(fn {_task, methods} -> MapSet.size(methods) > 1 end)
        else
          {:malformed_branch_methods, branches}
        end

      {:ok, invalid} ->
        {:malformed_branch_methods, invalid}
    end
  end

  defp goal_bits_from_list(n_states, goals) do
    goal_set = MapSet.new(goals)
    for s <- 0..(n_states - 1), do: if(MapSet.member?(goal_set, s), do: 1, else: 0)
  end

  defp call_engine(opcode, payload, opts) do
    engine = Keyword.get(opts, :engine, AshPPlan.Planlaw.Engine)

    if Code.ensure_loaded?(engine) do
      engine_opts = Keyword.drop(opts, [:engine, :mode])

      if apply(engine, :available?, [engine_opts]) or Keyword.has_key?(opts, :adapter) or
           Keyword.has_key?(opts, :engine) do
        apply(engine, :call_slice, [opcode, payload, engine_opts])
      else
        refuse(0xE605, %{reason: :engine_unavailable, opcode: opcode})
      end
    else
      refuse(0xE605, %{reason: :engine_not_loaded, opcode: opcode})
    end
  end

  defp refuse(code, extra) do
    if Code.ensure_loaded?(Codec) do
      Codec.refuse(code, extra)
    else
      hex =
        "0x" <> (code |> Integer.to_string(16) |> String.upcase() |> String.pad_leading(4, "0"))

      {:error,
       Map.merge(
         %{
           code: Map.get(@refusal_code_atoms, code, :unknown_code),
           code_int: code,
           hex: hex,
           reason: :refused,
           graph: "G_HEX",
           delta_e: 0,
           delta_s: []
         },
         extra
       )}
    end
  end
end

defmodule AshPPlan.POWL.Planner.Guidance do
  @moduledoc """
  Pure-Elixir incremental LM-cut heuristic guidance facade delegating to
  `AshPPlan.Planlaw.Engine` opcode `0x0320` (`planlaw_classical::lmcut_incremental`).

  Enforces strict **Heuristic Quarantine (`0xE908`)**:
  - Guidance outputs are strictly advisory (`authority: :select`, `proof?: false`,
    `heuristic_only?: true`).
  - Any request claiming heuristic-as-proof (`as_proof?: true`, `claim_proof?: true`,
    `use_as_certificate?: true`, `bypass_verifier?: true`, `authority: :do | :construct`,
    `requests_upward_commit: true`) or any call to `promote_to_proof/1` is refused
    fail-closed with `0xE908`.

  100% pure Elixir (`FMAM_POPCORN=1` compatible, zero native NIF/WASM host calls, zero ambient clock).
  """

  import Bitwise

  alias AshPPlan.Planlaw.Codec

  @opcode_lmcut_inc 0x0320
  @max_dim 16_777_216
  @refusal_code_atoms %{
    0xE502 => :"0xE502",
    0xE507 => :"0xE507",
    0xE605 => :"0xE605",
    0xE908 => :"0xE908"
  }

  @doc """
  Evaluate fresh or incremental LM-cut heuristic guidance via `AshPPlan.Planlaw.Engine`
  opcode `0x0320`.

  Accepts:
  - `arena` map with `:n_facts`, `:ops` (list of `%{pre:, add:, del:, cost:}`) or CSR arrays,
    `:init` (fact list or bitset words), `:goal` (fact list or bitset words).
  - Optional `:mode` (`:fresh` default, or `:incremental` with `:applied_op` and `:parent_cache`).

  Refuses any heuristic-as-proof escalation with `0xE908`.
  """
  @spec evaluate(map(), keyword()) :: {:ok, map()} | {:error, map()}
  def evaluate(arena, opts \\ []) when is_map(arena) and is_list(opts) do
    with :ok <- check_heuristic_quarantine(arena, opts),
         {:ok, payload} <- encode_lmcut_payload(arena, opts),
         {:ok, resp} <- call_engine(@opcode_lmcut_inc, payload, opts),
         {:ok, cache} <- decode_lmcut_response(resp) do
      {:ok,
       Map.merge(cache, %{
         authority: :select,
         proof?: false,
         heuristic_only?: true,
         quarantined?: true
       })}
    end
  end

  @doc """
  Explicitly refuses promoting heuristic guidance to proof or DO authority (`0xE908`).
  """
  @spec promote_to_proof(term()) :: {:error, map()}
  def promote_to_proof(_guidance) do
    refuse(0xE908, %{reason_detail: :heuristic_cannot_be_promoted_to_proof})
  end

  @doc "Verify heuristic quarantine constraints on `spec` / `opts` (`0xE908`)."
  @spec check_heuristic_quarantine(map(), keyword()) :: :ok | {:error, map()}
  def check_heuristic_quarantine(spec, opts \\ []) when is_map(spec) and is_list(opts) do
    spec_auth = Map.get(spec, :authority, :select)
    opt_auth = Keyword.get(opts, :authority, :select)

    escalation_keys = [
      :as_proof?,
      :claim_proof?,
      :use_as_certificate?,
      :bypass_verifier?,
      :requests_upward_commit
    ]

    escalated? =
      Enum.any?(escalation_keys, fn key ->
        spec_val = Map.get(spec, key, false)
        opt_val = Keyword.get(opts, key, false)
        spec_val != false or opt_val != false
      end)

    cond do
      escalated? ->
        refuse(0xE908, %{reason_detail: :heuristic_as_proof_forbidden})

      spec_auth not in [:select, :observe] ->
        refuse(0xE908, %{reason_detail: :heuristic_do_authority_forbidden, authority: spec_auth})

      opt_auth not in [:select, :observe] ->
        refuse(0xE908, %{reason_detail: :heuristic_do_authority_forbidden, authority: opt_auth})

      true ->
        :ok
    end
  end

  @doc "Encode a grounded planning arena + mode (`:fresh` | `:incremental`) for opcode `0x0320`."
  @spec encode_lmcut_payload(map(), keyword()) :: {:ok, binary()} | {:error, map()}
  def encode_lmcut_payload(arena, opts \\ []) when is_map(arena) and is_list(opts) do
    n_facts = Map.get(arena, :n_facts, 0)
    mode = Keyword.get(opts, :mode, Map.get(arena, :mode, :fresh))

    with {:ok, arena_bin} <- encode_arena(arena, n_facts),
         {:ok, mode_bin} <- encode_mode(mode, arena, opts) do
      {:ok, arena_bin <> mode_bin}
    end
  end

  @doc "Decode `0x0320` response payload into `%{h_val: integer(), cuts: [...]}`."
  @spec decode_lmcut_response(binary()) :: {:ok, map()} | {:error, map()}
  def decode_lmcut_response(<<h_val::signed-little-64, n_cuts::unsigned-little-32, rest::binary>>) do
    with {:ok, cuts, <<>>} <- decode_cuts(rest, n_cuts, []) do
      {:ok, %{h_val: h_val, cuts: cuts}}
    else
      {:ok, _, _trailing} -> refuse(0xE502, %{detail: :trailing_lmcut_bytes})
      {:error, _} = err -> err
    end
  end

  def decode_lmcut_response(_), do: refuse(0xE502, %{detail: :invalid_lmcut_response})

  # --- Private: Arena & Mode Codecs ---

  defp encode_arena(arena, n_facts)
       when is_integer(n_facts) and n_facts >= 0 and n_facts <= @max_dim do
    {n_ops, pre_off, pre_idx, add_off, add_idx, del_off, del_idx, costs} =
      extract_ops_csr(arena)

    nw = div(n_facts + 63, 64)

    with {:ok, init_words} <- to_bitset_words(Map.get(arena, :init, []), nw, n_facts),
         {:ok, goal_words} <- to_bitset_words(Map.get(arena, :goal, []), nw, n_facts) do
      if length(init_words) != nw or length(goal_words) != nw do
        refuse(0xE502, %{detail: :bitset_length_mismatch, expected_words: nw})
      else
        bin =
          IO.iodata_to_binary([
            <<n_facts::unsigned-little-32, n_ops::unsigned-little-32>>,
            encode_csr(pre_off, pre_idx),
            encode_csr(add_off, add_idx),
            encode_csr(del_off, del_idx),
            for(c <- costs, do: <<c::signed-little-64>>),
            <<nw::unsigned-little-32>>,
            for(w <- init_words, do: <<w::unsigned-little-64>>),
            <<nw::unsigned-little-32>>,
            for(w <- goal_words, do: <<w::unsigned-little-64>>)
          ])

        {:ok, bin}
      end
    end
  end

  defp encode_arena(_arena, n_facts) do
    if is_integer(n_facts) and n_facts > @max_dim do
      refuse(0xE507, %{n_facts: n_facts, max_dim: @max_dim})
    else
      refuse(0xE502, %{detail: :invalid_n_facts})
    end
  end

  defp extract_ops_csr(%{ops: ops}) when is_list(ops) do
    n_ops = length(ops)

    {pre_off, pre_idx} = build_csr(Enum.map(ops, &Map.get(&1, :pre, [])))
    {add_off, add_idx} = build_csr(Enum.map(ops, &Map.get(&1, :add, [])))
    {del_off, del_idx} = build_csr(Enum.map(ops, &Map.get(&1, :del, [])))
    costs = Enum.map(ops, &Map.get(&1, :cost, 1))

    {n_ops, pre_off, pre_idx, add_off, add_idx, del_off, del_idx, costs}
  end

  defp extract_ops_csr(%{
         pre_off: pre_off,
         pre_idx: pre_idx,
         add_off: add_off,
         add_idx: add_idx,
         del_off: del_off,
         del_idx: del_idx,
         cost: costs
       }) do
    {length(costs), pre_off, pre_idx, add_off, add_idx, del_off, del_idx, costs}
  end

  defp build_csr(lists) do
    {offs_rev, idxs_rev, _} =
      Enum.reduce(lists, {[0], [], 0}, fn list, {offs, idxs, cur} ->
        nxt = cur + length(list)
        {[nxt | offs], Enum.reverse(list, idxs), nxt}
      end)

    {Enum.reverse(offs_rev), Enum.reverse(idxs_rev)}
  end

  defp encode_csr(off, idx) do
    [
      for(o <- off, do: <<o::unsigned-little-32>>),
      <<length(idx)::unsigned-little-32>>,
      for(i <- idx, do: <<i::unsigned-little-32>>)
    ]
  end

  defp to_bitset_words(%{words: words}, _nw, _n_facts) when is_list(words), do: {:ok, words}

  defp to_bitset_words(facts, nw, n_facts) when is_list(facts) do
    base = List.duplicate(0, nw)

    Enum.reduce_while(facts, {:ok, base}, fn f, {:ok, acc} ->
      if is_integer(f) and f >= 0 and f < n_facts do
        word_idx = div(f, 64)
        bit_idx = rem(f, 64)
        {:cont, {:ok, List.update_at(acc, word_idx, &(&1 ||| 1 <<< bit_idx))}}
      else
        {:halt, refuse(0xE502, %{detail: :fact_out_of_range, fact: f, n_facts: n_facts})}
      end
    end)
  end

  defp to_bitset_words(_other, _nw, _n_facts),
    do: refuse(0xE502, %{detail: :invalid_bitset_input})

  defp encode_mode(:fresh, _arena, _opts), do: {:ok, <<0::unsigned-little-32>>}

  defp encode_mode(:incremental, arena, opts) do
    applied_op = Keyword.get(opts, :applied_op, Map.get(arena, :applied_op))
    parent = Keyword.get(opts, :parent_cache, Map.get(arena, :parent_cache))

    if is_integer(applied_op) and applied_op >= 0 and is_map(parent) do
      parent_h = Map.get(parent, :h_val, 0)
      cuts = Map.get(parent, :cuts, [])

      bin =
        IO.iodata_to_binary([
          <<1::unsigned-little-32, applied_op::unsigned-little-32, parent_h::signed-little-64>>,
          <<length(cuts)::unsigned-little-32>>,
          Enum.map(cuts, fn cut ->
            ops = Map.get(cut, :ops, [])
            cost = Map.get(cut, :cost, 0)

            [
              <<cost::signed-little-64, length(ops)::unsigned-little-32>>,
              for(op <- ops, do: <<op::unsigned-little-32>>)
            ]
          end)
        ])

      {:ok, bin}
    else
      refuse(0xE502, %{detail: :invalid_incremental_lmcut_args})
    end
  end

  defp encode_mode(other, _arena, _opts),
    do: refuse(0xE502, %{detail: :invalid_lmcut_mode, mode: other})

  defp decode_cuts(rest, 0, acc), do: {:ok, Enum.reverse(acc), rest}

  defp decode_cuts(<<cost::signed-little-64, n_ops::unsigned-little-32, rest::binary>>, rem, acc)
       when rem > 0 do
    bytes = n_ops * 4

    case rest do
      <<chunk::binary-size(^bytes), tail::binary>> ->
        ops = for <<op::unsigned-little-32 <- chunk>>, do: op
        decode_cuts(tail, rem - 1, [%{cost: cost, ops: ops} | acc])

      _ ->
        refuse(0xE502, %{detail: :truncated_lmcut_cut})
    end
  end

  defp decode_cuts(_, _, _), do: refuse(0xE502, %{detail: :truncated_lmcut_cuts})

  # --- Private: Engine Dispatch & Refusal ---

  defp call_engine(opcode, payload, opts) do
    engine = Keyword.get(opts, :engine, AshPPlan.Planlaw.Engine)

    if Code.ensure_loaded?(engine) do
      engine_opts =
        Keyword.drop(opts, [:engine, :mode, :applied_op, :parent_cache, :as_proof?, :authority])

      if apply(engine, :available?, [engine_opts]) or Keyword.has_key?(opts, :adapter) or
           Keyword.has_key?(opts, :engine) do
        apply(engine, :call_slice, [opcode, payload, engine_opts])
      else
        refuse(0xE605, %{reason: :engine_unavailable, opcode: opcode})
      end
    else
      refuse(0xE605, %{reason: :engine_not_loaded, opcode: opcode})
    end
  end

  defp refuse(code, extra) do
    if Code.ensure_loaded?(Codec) do
      Codec.refuse(code, extra)
    else
      hex =
        "0x" <> (code |> Integer.to_string(16) |> String.upcase() |> String.pad_leading(4, "0"))

      {:error,
       Map.merge(
         %{
           code: Map.get(@refusal_code_atoms, code, :unknown_code),
           code_int: code,
           hex: hex,
           reason: :refused,
           graph: "G_HEX",
           delta_e: 0,
           delta_s: []
         },
         extra
       )}
    end
  end
end

defmodule AshPPlan.POWL.Planner.Reactive do
  @moduledoc """
  Pure-Elixir Reactive Method-FOND-HTN planner facade delegating to `AshPPlan.Planlaw.Engine`:

  - Opcode `0x031E` (`planlaw_fond::method_fond_acyclic`): strict `Strong` acyclic policy.
  - Opcode `0x031F` (`planlaw_fond::method_fond_cyclic`): `StrongCyclic` policy.
  - Zero silent downgrade (`0xE50A`): `:strong` NEVER silently falls back to `:strong_cyclic`.
  - Bounded loop variant (`0xE90C`): `horizon_years <= 400`, zero unbounded loops.
  - Positive escort weight (`0xE909`): termination escort weights MUST be strictly positive (`> 0`).
  - Fuel & state caps (`0xE508` / `0xE507`).

  100% pure Elixir (`FMAM_POPCORN=1` compatible, zero native NIF/WASM host calls, zero ambient clock).
  """

  alias AshPPlan.Planlaw.Codec

  @opcode_strong 0x031E
  @opcode_strong_cyclic 0x031F
  @max_horizon_years 400
  @max_wave8_elems 1_048_576
  @default_max_states 4_096
  @refusal_code_atoms %{
    0xE502 => :"0xE502",
    0xE507 => :"0xE507",
    0xE508 => :"0xE508",
    0xE50A => :"0xE50A",
    0xE605 => :"0xE605",
    0xE909 => :"0xE909",
    0xE90C => :"0xE90C"
  }

  @doc """
  Synthesize a reactive Method-FOND-HTN policy for `problem`.

  Options:
  - `:tier` — `:strong` (default, `0x031E`) or `:strong_cyclic` (`0x031F`)
  - `:max_states` — state exploration cap (`1..#{@max_wave8_elems}`, default `#{@default_max_states}`)
  - `:fuel` — positive execution fuel budget (`> 0`)
  - `:engine` — optional Engine module override
  """
  @spec plan(map(), keyword()) :: {:ok, map()} | {:error, map()}
  def plan(problem, opts \\ []) when is_map(problem) and is_list(opts) do
    tier = Keyword.get(opts, :tier, Map.get(problem, :tier, :strong))

    with :ok <- check_no_silent_downgrade(tier, problem, opts),
         :ok <- check_loop_variant_horizon(problem, opts),
         :ok <- check_escort_weights(tier, problem, opts),
         {:ok, max_states} <- check_caps_and_fuel(problem, opts),
         {:ok, opcode} <- opcode_for_tier(tier),
         {:ok, payload} <- encode_method_htn_payload(problem, max_states),
         {:ok, resp} <- call_engine(opcode, payload, opts),
         {:ok, policy} <- decode_method_htn_policy(resp) do
      if tier == :strong and policy.tier != :strong do
        refuse(0xE50A, %{reason_detail: :silent_downgrade_detected, got_tier: policy.tier})
      else
        {:ok, Map.put(policy, :requested_tier, tier)}
      end
    end
  end

  @doc "Synthesize a strict acyclic `Strong` policy (`0x031E`), refusing downgrade with `0xE50A`."
  @spec solve_strong(map(), keyword()) :: {:ok, map()} | {:error, map()}
  def solve_strong(problem, opts \\ []) when is_map(problem) and is_list(opts) do
    plan(problem, Keyword.put(opts, :tier, :strong))
  end

  @doc "Synthesize a `StrongCyclic` policy (`0x031F`)."
  @spec solve_strong_cyclic(map(), keyword()) :: {:ok, map()} | {:error, map()}
  def solve_strong_cyclic(problem, opts \\ []) when is_map(problem) and is_list(opts) do
    plan(problem, Keyword.put(opts, :tier, :strong_cyclic))
  end

  @doc "Encode a Method-FOND-HTN problem into the `0x031E` / `0x031F` slice-v1 binary payload."
  @spec encode_method_htn_payload(map(), pos_integer()) :: {:ok, binary()} | {:error, map()}
  def encode_method_htn_payload(problem, max_states \\ @default_max_states)
      when is_map(problem) do
    n_facts = Map.get(problem, :n_facts, 0)
    actions = Map.get(problem, :actions, [])
    methods = Map.get(problem, :methods, [])
    root_tasks = Map.get(problem, :root_tasks, [])
    root_ordering = Map.get(problem, :root_ordering, [])
    init_facts = Map.get(problem, :init_facts, [])
    goal_pos = Map.get(problem, :goal_pos, [])
    goal_neg = Map.get(problem, :goal_neg, [])

    cond do
      not is_integer(n_facts) or n_facts < 0 ->
        refuse(0xE502, %{detail: :invalid_n_facts})

      n_facts > @max_wave8_elems or max_states > @max_wave8_elems ->
        refuse(0xE507, %{n_facts: n_facts, max_states: max_states})

      length(actions) > @max_wave8_elems or length(methods) > @max_wave8_elems ->
        refuse(0xE507, %{n_actions: length(actions), n_methods: length(methods)})

      true ->
        bin =
          IO.iodata_to_binary([
            <<n_facts::unsigned-little-32, max_states::unsigned-little-32>>,
            <<length(actions)::unsigned-little-32>>,
            Enum.map(actions, &encode_action/1),
            <<length(methods)::unsigned-little-32>>,
            Enum.map(methods, &encode_method/1),
            encode_node_vec(root_tasks),
            encode_ord_vec(root_ordering),
            encode_u32_vec(init_facts),
            encode_u32_vec(goal_pos),
            encode_u32_vec(goal_neg)
          ])

        {:ok, bin}
    end
  rescue
    e in [ArgumentError, KeyError, FunctionClauseError, MatchError] ->
      refuse(0xE502, %{detail: :invalid_method_htn_payload, error: Exception.message(e)})
  end

  @doc "Decode `0x031E` / `0x031F` slice-v1 policy response payload."
  @spec decode_method_htn_policy(binary()) :: {:ok, map()} | {:error, map()}
  def decode_method_htn_policy(
        <<tier_raw::unsigned-little-32, n_entries::unsigned-little-32, rest::binary>>
      ) do
    tier =
      case tier_raw do
        0 -> :strong
        1 -> :strong_cyclic
        _ -> :unknown
      end

    if tier == :unknown do
      refuse(0xE502, %{detail: :invalid_policy_tier, tier: tier_raw})
    else
      with {:ok, entries, <<>>} <- decode_policy_entries(rest, n_entries, []) do
        {:ok, %{tier: tier, n_entries: n_entries, decisions: entries}}
      else
        {:ok, _, _trailing} -> refuse(0xE502, %{detail: :trailing_bytes})
        {:error, _} = err -> err
      end
    end
  end

  def decode_method_htn_policy(_), do: refuse(0xE502, %{detail: :invalid_policy_header})

  # --- Private: Invariant Checks ---

  defp check_no_silent_downgrade(tier, problem, opts) do
    allow_downgrade? =
      Keyword.get(opts, :allow_cyclic_downgrade, false) == true or
        Map.get(problem, :allow_cyclic_downgrade, false) == true

    silent_downgrade? =
      Keyword.get(opts, :silent_downgrade?, false) == true or
        Map.get(problem, :silent_downgrade?, false) == true

    cond do
      tier == :strong and (allow_downgrade? or silent_downgrade?) ->
        refuse(0xE50A, %{reason_detail: :cyclic_downgrade_forbidden_for_strong})

      tier not in [:strong, :strong_cyclic] ->
        refuse(0xE50A, %{reason_detail: :unsupported_policy_tier, tier: tier})

      true ->
        :ok
    end
  end

  defp check_loop_variant_horizon(problem, opts) do
    raw_years =
      cond do
        Keyword.has_key?(opts, :horizon_years) -> Keyword.get(opts, :horizon_years)
        Map.has_key?(problem, :horizon_years) -> Map.get(problem, :horizon_years)
        Map.has_key?(problem, :loop_variant_years) -> Map.get(problem, :loop_variant_years)
        Map.has_key?(problem, :variant_years) -> Map.get(problem, :variant_years)
        true -> 0
      end

    prob_years = Map.get(problem, :horizon_years, 0)

    unbounded? =
      Keyword.get(opts, :unbounded, false) == true or
        Map.get(problem, :unbounded, false) == true or
        Map.get(problem, :variant_bounded?, true) == false

    cond do
      unbounded? ->
        refuse(0xE90C, %{reason_detail: :unbounded_loop_variant})

      not is_integer(raw_years) or raw_years < 0 or raw_years > @max_horizon_years ->
        refuse(0xE90C, %{
          reason_detail: :loop_variant_exceeds_400_yr,
          horizon_years: raw_years,
          max_years: @max_horizon_years
        })

      Map.has_key?(problem, :horizon_years) and
          (not is_integer(prob_years) or prob_years < 0 or prob_years > @max_horizon_years) ->
        refuse(0xE90C, %{
          reason_detail: :loop_variant_exceeds_400_yr,
          horizon_years: prob_years,
          max_years: @max_horizon_years
        })

      true ->
        :ok
    end
  end

  defp check_escort_weights(tier, problem, opts) do
    opt_has_single? = Keyword.has_key?(opts, :escort_weight)
    prob_has_single? = Map.has_key?(problem, :escort_weight)
    opt_single = Keyword.get(opts, :escort_weight)
    prob_single = Map.get(problem, :escort_weight)

    opt_has_weights? = Keyword.has_key?(opts, :escort_weights)
    prob_has_weights? = Map.has_key?(problem, :escort_weights)
    opt_weights = Keyword.get(opts, :escort_weights)
    prob_weights = Map.get(problem, :escort_weights)

    require_on_cyclic? =
      Keyword.get(opts, :require_escort_weight, false) == true or
        Map.get(problem, :require_escort_weight, false) == true

    cond do
      opt_has_single? and not (is_integer(opt_single) and opt_single > 0) ->
        refuse(0xE909, %{reason_detail: :non_positive_escort_weight, escort_weight: opt_single})

      prob_has_single? and not (is_integer(prob_single) and prob_single > 0) ->
        refuse(0xE909, %{reason_detail: :non_positive_escort_weight, escort_weight: prob_single})

      opt_has_weights? and not valid_escort_weights?(opt_weights) ->
        refuse(0xE909, %{reason_detail: :non_positive_escort_weight, escort_weights: opt_weights})

      prob_has_weights? and not valid_escort_weights?(prob_weights) ->
        refuse(0xE909, %{reason_detail: :non_positive_escort_weight, escort_weights: prob_weights})

      tier == :strong_cyclic and require_on_cyclic? and
        not (opt_has_single? or prob_has_single?) and
          not (opt_has_weights? or prob_has_weights?) ->
        refuse(0xE909, %{reason_detail: :missing_positive_escort_weight})

      true ->
        :ok
    end
  end

  defp valid_escort_weights?(weights) when is_list(weights) and weights != [] do
    Enum.all?(weights, &(is_integer(&1) and &1 > 0))
  end

  defp valid_escort_weights?(weights) when is_map(weights) and map_size(weights) > 0 do
    weights |> Map.values() |> Enum.all?(&(is_integer(&1) and &1 > 0))
  end

  defp valid_escort_weights?(_), do: false

  defp check_caps_and_fuel(problem, opts) do
    max_states =
      Keyword.get(opts, :max_states, Map.get(problem, :max_states, @default_max_states))

    fuel = Keyword.get(opts, :fuel, Map.get(problem, :fuel, 1_000_000))
    n_facts = Map.get(problem, :n_facts, 0)

    cond do
      not is_integer(fuel) or fuel <= 0 ->
        refuse(0xE508, %{reason_detail: :non_positive_fuel_budget, fuel: fuel})

      not is_integer(max_states) or max_states <= 0 or max_states > @max_wave8_elems ->
        refuse(0xE507, %{reason_detail: :state_cap_exceeded, max_states: max_states})

      is_integer(n_facts) and n_facts > @max_wave8_elems ->
        refuse(0xE507, %{reason_detail: :fact_cap_exceeded, n_facts: n_facts})

      true ->
        {:ok, max_states}
    end
  end

  defp opcode_for_tier(:strong), do: {:ok, @opcode_strong}
  defp opcode_for_tier(:strong_cyclic), do: {:ok, @opcode_strong_cyclic}
  defp opcode_for_tier(other), do: refuse(0xE50A, %{tier: other})

  # --- Private: Binary Wire Encoding/Decoding ---

  defp encode_action(action) do
    pre_pos = Map.get(action, :pre_pos, [])
    pre_neg = Map.get(action, :pre_neg, [])
    outcomes = Map.get(action, :outcomes, [])

    [
      encode_u32_vec(pre_pos),
      encode_u32_vec(pre_neg),
      <<length(outcomes)::unsigned-little-32>>,
      Enum.map(outcomes, fn out ->
        [
          encode_u32_vec(Map.get(out, :add, [])),
          encode_u32_vec(Map.get(out, :del, []))
        ]
      end)
    ]
  end

  defp encode_method(method) do
    compound_task = Map.fetch!(method, :compound_task)
    pre_pos = Map.get(method, :pre_pos, [])
    pre_neg = Map.get(method, :pre_neg, [])
    subtasks = Map.get(method, :subtasks, [])
    ordering = Map.get(method, :ordering, [])

    [
      <<compound_task::unsigned-little-32>>,
      encode_u32_vec(pre_pos),
      encode_u32_vec(pre_neg),
      encode_node_vec(subtasks),
      encode_ord_vec(ordering)
    ]
  end

  defp encode_u32_vec(list) when is_list(list) do
    [<<length(list)::unsigned-little-32>>, for(x <- list, do: <<x::unsigned-little-32>>)]
  end

  defp encode_node_vec(nodes) when is_list(nodes) do
    encoded =
      Enum.map(nodes, fn
        {:primitive, id} -> <<0::unsigned-little-32, id::unsigned-little-32>>
        {:compound, id} -> <<1::unsigned-little-32, id::unsigned-little-32>>
        %{kind: :primitive, id: id} -> <<0::unsigned-little-32, id::unsigned-little-32>>
        %{kind: :compound, id: id} -> <<1::unsigned-little-32, id::unsigned-little-32>>
      end)

    [<<length(nodes)::unsigned-little-32>>, encoded]
  end

  defp encode_ord_vec(pairs) when is_list(pairs) do
    encoded = Enum.map(pairs, fn {u, v} -> <<u::unsigned-little-32, v::unsigned-little-32>> end)
    [<<length(pairs)::unsigned-little-32>>, encoded]
  end

  defp decode_policy_entries(rest, 0, acc), do: {:ok, Enum.reverse(acc), rest}

  defp decode_policy_entries(bin, rem, acc) when rem > 0 do
    with {:ok, tasks, r1} <- decode_nodes(bin),
         {:ok, ordering, r2} <- decode_ords(r1),
         {:ok, words, r3} <- decode_u64s(r2),
         {:ok, decision, r4} <- decode_decision(r3) do
      entry = %{
        key: %{tasks: tasks, ordering: ordering, state_words: words},
        decision: decision
      }

      decode_policy_entries(r4, rem - 1, [entry | acc])
    end
  end

  defp decode_nodes(<<n::unsigned-little-32, rest::binary>>) do
    bytes = n * 8

    case rest do
      <<chunk::binary-size(^bytes), tail::binary>> ->
        chunk_pairs =
          for <<kind::unsigned-little-32, id::unsigned-little-32 <- chunk>>, do: {kind, id}

        Enum.reduce_while(chunk_pairs, {:ok, []}, fn
          {0, id}, {:ok, acc} ->
            {:cont, {:ok, [{:primitive, id} | acc]}}

          {1, id}, {:ok, acc} ->
            {:cont, {:ok, [{:compound, id} | acc]}}

          {kind, id}, _acc ->
            {:halt, refuse(0xE502, %{detail: :invalid_policy_node_kind, kind: kind, id: id})}
        end)
        |> case do
          {:ok, nodes_rev} -> {:ok, Enum.reverse(nodes_rev), tail}
          {:error, _} = err -> err
        end

      _ ->
        refuse(0xE502, %{detail: :truncated_policy_nodes})
    end
  end

  defp decode_nodes(_), do: refuse(0xE502, %{detail: :truncated_policy_nodes})

  defp decode_ords(<<n::unsigned-little-32, rest::binary>>) do
    bytes = n * 8

    case rest do
      <<chunk::binary-size(^bytes), tail::binary>> ->
        ords = for <<u::unsigned-little-32, v::unsigned-little-32 <- chunk>>, do: {u, v}
        {:ok, ords, tail}

      _ ->
        refuse(0xE502, %{detail: :truncated_policy_ords})
    end
  end

  defp decode_ords(_), do: refuse(0xE502, %{detail: :truncated_policy_ords})

  defp decode_u64s(<<n::unsigned-little-32, rest::binary>>) do
    bytes = n * 8

    case rest do
      <<chunk::binary-size(^bytes), tail::binary>> ->
        words = for <<w::unsigned-little-64 <- chunk>>, do: w
        {:ok, words, tail}

      _ ->
        refuse(0xE502, %{detail: :truncated_policy_words})
    end
  end

  defp decode_u64s(_), do: refuse(0xE502, %{detail: :truncated_policy_words})

  defp decode_decision(
         <<0::unsigned-little-32, slot::unsigned-little-32, _::unsigned-little-32, rest::binary>>
       ) do
    {:ok, {:apply_primitive, slot}, rest}
  end

  defp decode_decision(
         <<1::unsigned-little-32, task_slot::unsigned-little-32, method_idx::unsigned-little-32,
           rest::binary>>
       ) do
    {:ok, {:expand_method, task_slot, method_idx}, rest}
  end

  defp decode_decision(_), do: refuse(0xE502, %{detail: :invalid_policy_decision})

  # --- Private: Engine Dispatch & Refusal ---

  defp call_engine(opcode, payload, opts) do
    engine = Keyword.get(opts, :engine, AshPPlan.Planlaw.Engine)

    if Code.ensure_loaded?(engine) do
      engine_opts =
        Keyword.drop(opts, [
          :engine,
          :tier,
          :max_states,
          :horizon_years,
          :escort_weight,
          :escort_weights
        ])

      if apply(engine, :available?, [engine_opts]) or Keyword.has_key?(opts, :adapter) or
           Keyword.has_key?(opts, :engine) do
        apply(engine, :call_slice, [opcode, payload, engine_opts])
      else
        refuse(0xE605, %{reason: :engine_unavailable, opcode: opcode})
      end
    else
      refuse(0xE605, %{reason: :engine_not_loaded, opcode: opcode})
    end
  end

  defp refuse(code, extra) do
    if Code.ensure_loaded?(Codec) do
      Codec.refuse(code, extra)
    else
      hex =
        "0x" <> (code |> Integer.to_string(16) |> String.upcase() |> String.pad_leading(4, "0"))

      {:error,
       Map.merge(
         %{
           code: Map.get(@refusal_code_atoms, code, :unknown_code),
           code_int: code,
           hex: hex,
           reason: :refused,
           graph: "G_HEX",
           delta_e: 0,
           delta_s: []
         },
         extra
       )}
    end
  end
end
