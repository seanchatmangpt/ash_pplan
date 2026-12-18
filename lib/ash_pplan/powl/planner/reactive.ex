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
    ArgumentError -> refuse(0xE502, %{detail: :invalid_method_htn_payload})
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
      Keyword.get(opts, :allow_cyclic_downgrade, Map.get(problem, :allow_cyclic_downgrade, false))

    silent_downgrade? =
      Keyword.get(opts, :silent_downgrade?, Map.get(problem, :silent_downgrade?, false))

    cond do
      tier == :strong and (allow_downgrade? == true or silent_downgrade? == true) ->
        refuse(0xE50A, %{reason_detail: :cyclic_downgrade_forbidden_for_strong})

      tier not in [:strong, :strong_cyclic] ->
        refuse(0xE50A, %{reason_detail: :unsupported_policy_tier, tier: tier})

      true ->
        :ok
    end
  end

  defp check_loop_variant_horizon(problem, opts) do
    years =
      Keyword.get(opts, :horizon_years) ||
        Map.get(problem, :horizon_years) ||
        Map.get(problem, :loop_variant_years) ||
        Map.get(problem, :variant_years, 0)

    unbounded? =
      Keyword.get(opts, :unbounded, false) == true or
        Map.get(problem, :unbounded, false) == true or
        Map.get(problem, :variant_bounded?, true) == false

    cond do
      unbounded? ->
        refuse(0xE90C, %{reason_detail: :unbounded_loop_variant})

      not is_integer(years) or years < 0 or years > @max_horizon_years ->
        refuse(0xE90C, %{
          reason_detail: :loop_variant_exceeds_400_yr,
          horizon_years: years,
          max_years: @max_horizon_years
        })

      true ->
        :ok
    end
  end

  defp check_escort_weights(tier, problem, opts) do
    has_single? = Keyword.has_key?(opts, :escort_weight) or Map.has_key?(problem, :escort_weight)
    single = Keyword.get(opts, :escort_weight, Map.get(problem, :escort_weight))

    weights =
      Keyword.get(opts, :escort_weights) ||
        Map.get(problem, :escort_weights)

    require_on_cyclic? =
      Keyword.get(opts, :require_escort_weight, Map.get(problem, :require_escort_weight, false))

    cond do
      has_single? and not (is_integer(single) and single > 0) ->
        refuse(0xE909, %{reason_detail: :non_positive_escort_weight, escort_weight: single})

      is_list(weights) and Enum.any?(weights, &(not (is_integer(&1) and &1 > 0))) ->
        refuse(0xE909, %{reason_detail: :non_positive_escort_weight, escort_weights: weights})

      is_map(weights) and Enum.any?(Map.values(weights), &(not (is_integer(&1) and &1 > 0))) ->
        refuse(0xE909, %{reason_detail: :non_positive_escort_weight, escort_weights: weights})

      tier == :strong_cyclic and require_on_cyclic? and not has_single? and is_nil(weights) ->
        refuse(0xE909, %{reason_detail: :missing_positive_escort_weight})

      true ->
        :ok
    end
  end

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
        nodes =
          for <<kind::unsigned-little-32, id::unsigned-little-32 <- chunk>> do
            case kind do
              0 -> {:primitive, id}
              1 -> {:compound, id}
              _ -> {:unknown, id}
            end
          end

        {:ok, nodes, tail}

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
