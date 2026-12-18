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
             length(col) == length(w) and length(row_off) == n + 1 do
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
  end

  def encode_stn_payload(%{n: n} = stn, mode) when is_integer(n) and n > 0 do
    edges = Map.get(stn, :constraints) || Map.get(stn, :edges) || []
    sorted = Enum.sort_by(edges, &elem(&1, 0))
    counts = Enum.reduce(sorted, %{}, fn {u, _v, _w}, acc -> Map.update(acc, u, 1, &(&1 + 1)) end)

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
    case Map.get(problem, :branch_methods) do
      branches when is_map(branches) ->
        branches
        |> Map.values()
        |> Enum.reduce(%{}, fn
          assignments, acc when is_map(assignments) ->
            Enum.reduce(assignments, acc, fn {task, method}, m ->
              Map.update(m, task, MapSet.new([method]), &MapSet.put(&1, method))
            end)

          _other, acc ->
            acc
        end)
        |> Enum.find(fn {_task, methods} -> MapSet.size(methods) > 1 end)

      _ ->
        nil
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
           code: String.to_atom(hex),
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
