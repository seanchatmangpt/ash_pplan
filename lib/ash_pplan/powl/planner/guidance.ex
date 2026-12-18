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
    authority = Keyword.get(opts, :authority, Map.get(spec, :authority, :select))

    as_proof? =
      Keyword.get(opts, :as_proof?, Map.get(spec, :as_proof?, false)) == true or
        Keyword.get(opts, :claim_proof?, Map.get(spec, :claim_proof?, false)) == true or
        Keyword.get(opts, :use_as_certificate?, Map.get(spec, :use_as_certificate?, false)) ==
          true or
        Keyword.get(opts, :bypass_verifier?, Map.get(spec, :bypass_verifier?, false)) == true or
        Keyword.get(opts, :requests_upward_commit, Map.get(spec, :requests_upward_commit, false)) ==
          true

    cond do
      as_proof? ->
        refuse(0xE908, %{reason_detail: :heuristic_as_proof_forbidden})

      authority in [:do, :construct, :DO, :CONSTRUCT] ->
        refuse(0xE908, %{reason_detail: :heuristic_do_authority_forbidden, authority: authority})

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
    init_words = to_bitset_words(Map.get(arena, :init, []), nw)
    goal_words = to_bitset_words(Map.get(arena, :goal, []), nw)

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

  defp to_bitset_words(%{words: words}, _nw) when is_list(words), do: words

  defp to_bitset_words(facts, nw) when is_list(facts) do
    base = List.duplicate(0, nw)

    Enum.reduce(facts, base, fn f, acc ->
      word_idx = div(f, 64)
      bit_idx = rem(f, 64)
      List.update_at(acc, word_idx, &(&1 ||| 1 <<< bit_idx))
    end)
  end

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
