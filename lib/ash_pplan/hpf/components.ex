defmodule AshPPlan.HPF.Refusal do
  @moduledoc """
  Typed refusal registry for the HPF planning kernel (RFC-HPF-26.12.11).

  Owns codes `0xE830`, `0xE52D`..`0xE52E` and `0xE833`..`0xE836` (HPF band per D-i);
  `0xE812` (vacuity), `0xE813` (lease not released) and
  `0xE814` (pin drift) are reused by name only. String names are byte-identical to the
  Python mirror `bin/actuators/hpf_plan.py` in sjira.

  Pure functions, no processes.

  ## Examples

      iex> AshPPlan.HPF.Refusal.code(:cyclic_choice)
      0xE52E

      iex> AshPPlan.HPF.Refusal.format(:cyclic_choice, "a -> b -> a")
      "0xE52E_CYCLIC_CHOICE: a -> b -> a"

      iex> AshPPlan.HPF.Refusal.classify(:loop_choice_body)
      :non_separable_unsound
  """

  @table [
    {:htn_unsatisfiable, 0xE830, "0xE830_HTN_UNSATISFIABLE"},
    {:fond_not_strong_cyclic, 0xE52D, "0xE52D_FOND_NOT_STRONG_CYCLIC"},
    {:cyclic_choice, 0xE52E, "0xE52E_CYCLIC_CHOICE"},
    {:non_separable_unsound, 0xE833, "0xE833_NON_SEPARABLE_UNSOUND"},
    {:missing_saga_compensator, 0xE834, "0xE834_MISSING_SAGA_COMPENSATOR"},
    {:tau_state_leak, 0xE835, "0xE835_TAU_STATE_LEAK"},
    {:heuristic_plan_unverified, 0xE836, "0xE836_HEURISTIC_PLAN_UNVERIFIED"},
    # Reused by name only; owned by sjira.
    {:vacuous, 0xE812, "0xE812_VACUOUS_PLAN"},
    {:lease_not_released, 0xE813, "0xE813_LEASE_NOT_RELEASED"},
    {:pin_drift, 0xE814, "0xE814_PIN_DRIFT"}
  ]

  @type reason ::
          :htn_unsatisfiable
          | :fond_not_strong_cyclic
          | :cyclic_choice
          | :non_separable_unsound
          | :missing_saga_compensator
          | :tau_state_leak
          | :heuristic_plan_unverified
          | :vacuous
          | :lease_not_released
          | :pin_drift

  @type t :: %{code: non_neg_integer(), name: String.t(), reason: reason(), details: term()}

  @classes %{
    cyclic_choice_graph: :cyclic_choice,
    non_separable_block: :non_separable_unsound,
    loop_choice_body: :non_separable_unsound,
    dangling_choice_endpoint: :non_separable_unsound,
    unreachable_choice_child: :non_separable_unsound,
    not_strong_cyclic: :fond_not_strong_cyclic,
    cyclic_decomposition: :htn_unsatisfiable,
    cyclic_methods: :htn_unsatisfiable
  }

  @doc "Registry rows `{reason, integer_code, name}`."
  @spec table() :: [{reason(), non_neg_integer(), String.t()}]
  def table, do: @table

  @doc "Integer code for a reason atom."
  @spec code(reason()) :: non_neg_integer()
  for {reason, code, _name} <- @table do
    def code(unquote(reason)), do: unquote(code)
  end

  @doc "String name for a reason atom."
  @spec name(reason()) :: String.t()
  for {reason, _code, name} <- @table do
    def name(unquote(reason)), do: unquote(name)
  end

  @doc "Formats `\"<NAME>: detail\"`."
  @spec format(reason(), term()) :: String.t()
  def format(reason, detail) when is_binary(detail), do: name(reason) <> ": " <> detail
  def format(reason, detail), do: name(reason) <> ": " <> inspect(detail)

  @doc "Builds the typed error tuple."
  @spec error(reason(), term()) :: {:error, t()}
  def error(reason, details \\ nil) do
    {:error, %{code: code(reason), name: name(reason), reason: reason, details: details}}
  end

  @doc """
  Maps a structural finding atom to its refusal reason; unknown atoms return `:unclassified`.
  """
  @spec classify(atom()) :: reason() | :unclassified
  def classify(atom) when is_atom(atom), do: Map.get(@classes, atom, :unclassified)
end

defmodule AshPPlan.HPF.LeaseLedger do
  @moduledoc """
  Pure lease ledger. Every acquired lease must be released on both the success and the
  Saga-compensation path; `assert_released/1` returns the `0xE813` refusal otherwise.
  """

  alias AshPPlan.HPF.Refusal

  defstruct leases: []

  @type lease :: %{
          lease_id: term(),
          ticket_urn: String.t() | nil,
          holder: String.t() | nil,
          acquired_iso: String.t() | nil,
          ttl_s: non_neg_integer() | nil,
          released: boolean()
        }
  @type t :: %__MODULE__{leases: [lease()]}

  @doc "Empty ledger."
  @spec new() :: t()
  def new, do: %__MODULE__{}

  @doc "Acquires a lease from `attrs` (requires `:lease_id`); the lease starts unreleased."
  @spec acquire(t(), map()) :: {:ok, t()} | {:error, :duplicate_lease}
  def acquire(%__MODULE__{leases: leases} = ledger, attrs) when is_map(attrs) do
    id = Map.fetch!(attrs, :lease_id)

    if Enum.any?(leases, &(&1.lease_id == id)) do
      {:error, :duplicate_lease}
    else
      lease = %{
        lease_id: id,
        ticket_urn: Map.get(attrs, :ticket_urn),
        holder: Map.get(attrs, :holder),
        acquired_iso: Map.get(attrs, :acquired_iso),
        ttl_s: Map.get(attrs, :ttl_s),
        released: false
      }

      {:ok, %{ledger | leases: leases ++ [lease]}}
    end
  end

  @doc "Builds a ledger by acquiring every attrs map in order."
  @spec from_leases([map()]) :: {:ok, t()} | {:error, :duplicate_lease}
  def from_leases(list) do
    Enum.reduce_while(list, {:ok, new()}, fn attrs, {:ok, acc} ->
      case acquire(acc, attrs) do
        {:ok, next} -> {:cont, {:ok, next}}
        {:error, _} = err -> {:halt, err}
      end
    end)
  end

  @doc "Releases one lease by id."
  @spec release(t(), term()) :: {:ok, t()} | {:error, :unknown_lease}
  def release(%__MODULE__{leases: leases} = ledger, id) do
    if Enum.any?(leases, &(&1.lease_id == id)) do
      {:ok,
       %{
         ledger
         | leases:
             Enum.map(leases, fn l -> if l.lease_id == id, do: %{l | released: true}, else: l end)
       }}
    else
      {:error, :unknown_lease}
    end
  end

  @doc "Releases every lease."
  @spec release_all(t()) :: t()
  def release_all(%__MODULE__{leases: leases} = ledger) do
    %{ledger | leases: Enum.map(leases, &%{&1 | released: true})}
  end

  @doc "Count of unreleased leases."
  @spec active_leases(t()) :: non_neg_integer()
  def active_leases(%__MODULE__{leases: leases}), do: Enum.count(leases, &(not &1.released))

  @doc "All leases in acquisition order."
  @spec leases(t()) :: [lease()]
  def leases(%__MODULE__{leases: leases}), do: leases

  @doc "`:ok` when no lease is active, else a `0xE813` refusal."
  @spec assert_released(t()) :: :ok | {:error, Refusal.t()}
  def assert_released(%__MODULE__{} = ledger) do
    case active_leases(ledger) do
      0 -> :ok
      n -> Refusal.error(:lease_not_released, %{active_leases: n})
    end
  end
end

defmodule AshPPlan.HPF.HTNCheck do
  @moduledoc """
  Finite HTN decomposition check (pure).

  Domain shape:

      %{
        initial: [fact],
        goal: [fact],
        primitives: %{task => %{pre: [fact], add: [fact], del: [fact]}},
        methods: %{task => [%{name: term, pre: [fact], subtasks: [task]}]}
      }

  `decompose/2` chooses, per compound task, the first method (in declaration order) that is
  applicable and whose subtasks decompose; the choice is committed once made. It refuses with
  `0xE830` when no method applies, when a `{task, state}` pair repeats along a decomposition
  path (cyclic decomposition), or when the goal is not satisfied by the final state.
  """

  alias AshPPlan.HPF.Refusal

  @type task :: term()

  @doc "Decomposes `root` against `htn`; returns the primitive plan and final state."
  @spec decompose(map(), task()) ::
          {:ok, %{plan: [task()], final_state: MapSet.t()}} | {:error, Refusal.t()}
  def decompose(htn, root) when is_map(htn) do
    state = MapSet.new(Map.get(htn, :initial, []))

    case seq([root], state, [], htn) do
      {:ok, plan, final} ->
        missing = htn |> Map.get(:goal, []) |> Enum.reject(&MapSet.member?(final, &1))

        if missing == [] do
          {:ok, %{plan: plan, final_state: final}}
        else
          Refusal.error(:htn_unsatisfiable, %{reason: :goal_unreachable, missing: missing})
        end

      {:error, detail} ->
        Refusal.error(:htn_unsatisfiable, detail)
    end
  end

  defp seq([], state, _stack, _htn), do: {:ok, [], state}

  defp seq([task | rest], state, stack, htn) do
    with {:ok, plan1, state1} <- one(task, state, stack, htn),
         {:ok, plan2, state2} <- seq(rest, state1, stack, htn) do
      {:ok, plan1 ++ plan2, state2}
    end
  end

  defp one(task, state, stack, htn) do
    prims = Map.get(htn, :primitives, %{})
    methods = Map.get(htn, :methods, %{})

    cond do
      Map.has_key?(prims, task) ->
        apply_primitive(task, Map.fetch!(prims, task), state)

      Map.has_key?(methods, task) ->
        key = {task, state}

        if key in stack do
          {:error, %{reason: :cyclic_decomposition, task: task}}
        else
          try_methods(task, Map.fetch!(methods, task), state, [key | stack], htn)
        end

      true ->
        {:error, %{reason: :no_applicable_method, task: task}}
    end
  end

  defp apply_primitive(task, op, state) do
    pre = Map.get(op, :pre, [])

    if Enum.all?(pre, &MapSet.member?(state, &1)) do
      next =
        state
        |> MapSet.difference(MapSet.new(Map.get(op, :del, [])))
        |> MapSet.union(MapSet.new(Map.get(op, :add, [])))

      {:ok, [task], next}
    else
      {:error, %{reason: :primitive_not_applicable, task: task}}
    end
  end

  defp try_methods(task, methods, state, stack, htn) do
    applicable =
      Enum.filter(methods, fn m ->
        Enum.all?(Map.get(m, :pre, []), &MapSet.member?(state, &1))
      end)

    if applicable == [] do
      {:error, %{reason: :no_applicable_method, task: task}}
    else
      first_success(applicable, task, state, stack, htn, nil)
    end
  end

  defp first_success([], _task, _state, _stack, _htn, last_error), do: {:error, last_error}

  defp first_success([m | rest], task, state, stack, htn, _last) do
    case seq(Map.get(m, :subtasks, []), state, stack, htn) do
      {:ok, _, _} = ok -> ok
      {:error, detail} -> first_success(rest, task, state, stack, htn, detail)
    end
  end
end

defmodule AshPPlan.HPF.StrongCyclic do
  @moduledoc """
  Strong-cyclic policy verification and synthesis over a finite FOND domain (pure).

  A domain is `%{initial: state, goals: [state], transitions: %{state => %{action => [outcome]}}}`.
  A policy is `%{state => action}`. Cycles are legal (retry loops); dead ends and states that
  cannot reach a goal under the policy are not. Refusals: `0xE52D` (not strong-cyclic) and
  `0xE812` (vacuous domain), via `AshPPlan.HPF.Refusal`.

  Digests are SHA-512 over the canonical (sorted, deterministic) term encoding of the policy.
  """

  alias AshPPlan.HPF.Refusal

  @type state :: term()
  @type action :: term()
  @type domain :: %{
          required(:initial) => state(),
          required(:goals) => [state()] | MapSet.t(),
          required(:transitions) => %{state() => %{action() => [state()]}}
        }
  @type policy :: %{state() => action()}

  @doc "Lowercase hex SHA-512 of the canonical policy term."
  @spec digest(policy()) :: String.t()
  def digest(policy) when is_map(policy) do
    policy
    |> Map.to_list()
    |> Enum.sort()
    |> :erlang.term_to_binary([:deterministic])
    |> then(&:crypto.hash(:sha512, &1))
    |> Base.encode16(case: :lower)
  end

  @doc """
  Verifies `policy` against `domain`.

  Returns `{:ok, evidence}` with `%{provenance: :verified, digest: hex, semantics: :strong_cyclic,
  reachable: n}` or a typed refusal.
  """
  @spec verify(domain(), policy()) :: {:ok, map()} | {:error, Refusal.t()}
  def verify(domain, policy) when is_map(domain) and is_map(policy) do
    goals = goal_set(domain)

    if MapSet.size(goals) == 0 do
      Refusal.error(:vacuous, %{reason: :empty_goals})
    else
      case walk([domain.initial], MapSet.new(), [], domain, policy, goals) do
        {:error, detail} ->
          Refusal.error(:fond_not_strong_cyclic, detail)

        {:ok, seen, edges} ->
          good = reach_goal(seen, edges, goals)
          bad = seen |> MapSet.difference(good) |> Enum.sort()

          if bad == [] do
            {:ok,
             %{
               provenance: :verified,
               digest: digest(policy),
               semantics: :strong_cyclic,
               reachable: MapSet.size(seen)
             }}
          else
            Refusal.error(:fond_not_strong_cyclic, %{reason: :cannot_reach_goal, states: bad})
          end
      end
    end
  end

  @doc """
  Synthesizes a policy by greatest-fixpoint winning-set computation with BFS layering.

  The result is tagged `provenance: :heuristic`; it is only admissible after `verify/2`.
  """
  @spec synthesize(domain()) ::
          {:ok, %{policy: policy(), provenance: :heuristic, win: MapSet.t()}}
          | {:error, Refusal.t()}
  def synthesize(domain) when is_map(domain) do
    goals = goal_set(domain)

    if MapSet.size(goals) == 0 or map_size(domain.transitions) == 0 do
      Refusal.error(:vacuous, %{reason: :empty_goals_or_transitions})
    else
      all = all_states(domain, goals)
      {win, choices} = fixpoint(domain, goals, all)

      if MapSet.member?(win, domain.initial) do
        policy = Map.drop(choices, MapSet.to_list(goals))
        {:ok, %{policy: policy, provenance: :heuristic, win: win}}
      else
        Refusal.error(:fond_not_strong_cyclic, %{
          reason: :initial_not_winning,
          initial: domain.initial
        })
      end
    end
  end

  # -- verification internals ------------------------------------------------

  defp walk([], seen, edges, _d, _p, _g), do: {:ok, seen, edges}

  defp walk([s | rest], seen, edges, d, p, g) do
    cond do
      MapSet.member?(seen, s) ->
        walk(rest, seen, edges, d, p, g)

      MapSet.member?(g, s) ->
        walk(rest, MapSet.put(seen, s), edges, d, p, g)

      true ->
        case Map.fetch(p, s) do
          :error ->
            {:error, %{reason: :missing_action, state: s}}

          {:ok, a} ->
            case outcomes(d, s, a) do
              [] ->
                {:error, %{reason: :dead_end, state: s, action: a}}

              outs ->
                walk(
                  outs ++ rest,
                  MapSet.put(seen, s),
                  Enum.map(outs, &{s, &1}) ++ edges,
                  d,
                  p,
                  g
                )
            end
        end
    end
  end

  defp reach_goal(seen, edges, goals) do
    preds = Enum.group_by(edges, &elem(&1, 1), &elem(&1, 0))
    start = goals |> MapSet.intersection(seen) |> MapSet.to_list()
    back(start, preds, MapSet.new(start))
  end

  defp back([], _preds, good), do: good

  defp back([s | rest], preds, good) do
    new =
      preds
      |> Map.get(s, [])
      |> Enum.reject(&MapSet.member?(good, &1))
      |> Enum.uniq()

    back(new ++ rest, preds, Enum.reduce(new, good, &MapSet.put(&2, &1)))
  end

  # -- synthesis internals ---------------------------------------------------

  defp fixpoint(domain, goals, win) do
    {reached, choices} = lfp(domain, goals, win)

    if MapSet.equal?(reached, win) do
      {win, choices}
    else
      fixpoint(domain, goals, reached)
    end
  end

  # Least fixpoint of goal reachability restricted to actions whose outcomes stay inside `win`.
  defp lfp(domain, goals, win) do
    layers = goals |> MapSet.intersection(win) |> Map.new(&{&1, 0})
    {layers, choices} = layer(domain, win, layers, %{}, 1)
    {layers |> Map.keys() |> MapSet.new(), choices}
  end

  defp layer(domain, win, layers, choices, n) do
    additions =
      win
      |> MapSet.to_list()
      |> Enum.sort()
      |> Enum.reject(&Map.has_key?(layers, &1))
      |> Enum.flat_map(fn s ->
        case safe_action(domain, s, win, layers) do
          {:ok, a} -> [{s, a}]
          :none -> []
        end
      end)

    case additions do
      [] ->
        {layers, choices}

      _ ->
        layers = Enum.reduce(additions, layers, fn {s, _}, acc -> Map.put(acc, s, n) end)
        choices = Enum.reduce(additions, choices, fn {s, a}, acc -> Map.put(acc, s, a) end)
        layer(domain, win, layers, choices, n + 1)
    end
  end

  defp safe_action(domain, s, win, layers) do
    domain.transitions
    |> Map.get(s, %{})
    |> Enum.sort()
    |> Enum.find_value(:none, fn {a, outs} ->
      if outs != [] and Enum.all?(outs, &MapSet.member?(win, &1)) and
           Enum.any?(outs, &Map.has_key?(layers, &1)) do
        {:ok, a}
      end
    end)
  end

  # -- shared ----------------------------------------------------------------

  defp outcomes(domain, s, a) do
    domain.transitions |> Map.get(s, %{}) |> Map.get(a, [])
  end

  defp goal_set(domain), do: MapSet.new(Map.get(domain, :goals, []))

  defp all_states(domain, goals) do
    from_transitions =
      Enum.flat_map(domain.transitions, fn {s, acts} ->
        [s | Enum.flat_map(acts, fn {_a, outs} -> outs end)]
      end)

    MapSet.new([domain.initial | from_transitions]) |> MapSet.union(goals)
  end
end

defmodule AshPPlan.HPF.PlanIR do
  @moduledoc """
  JSON plan IR `hpf-plan/26.12.11` (pure).

  Fields: `schema`, `profile` (URN, IR field only; 0xE820-E824 enforcement lives in sjira),
  `plan_id`, `nodes`, `edges`, `steps` (`id, effect, label|nil for tau, compensator|nil, bound`),
  `leases`, `policy` (`provenance, verified_digest, plan_digest`), `known_compensators`,
  `refusals`. All digests are SHA-512 (lowercase hex); no other hash is used.
  """

  alias AshPPlan.HPF.StrongCyclic

  @schema "hpf-plan/26.12.11"
  @profiles %{
    cnsa2_nss: "urn:oid:1.3.6.1.4.1.0.20.1",
    eu_nato_hybrid: "urn:oid:1.3.6.1.4.1.0.20.2"
  }

  @doc "Schema identifier."
  @spec schema() :: String.t()
  def schema, do: @schema

  @doc "Profile URN for an atom (`:cnsa2_nss` default, `:eu_nato_hybrid`)."
  @spec profile_urn(atom()) :: {:ok, String.t()} | :error
  def profile_urn(profile), do: Map.fetch(@profiles, profile)

  @doc "Lowercase hex SHA-512 of the canonical policy term."
  @spec policy_digest(map()) :: String.t()
  defdelegate policy_digest(policy), to: StrongCyclic, as: :digest

  @doc """
  Builds the IR map. Required attrs: `:steps` (normalized step maps). Optional: `:order_edges`,
  `:choice_edges` (`{from, to}` tuples), `:leases`, `:known_compensators`, `:profile`,
  `:verified_digest`, `:provenance`.
  """
  @spec build(map()) :: map()
  def build(attrs) do
    profile = Map.get(attrs, :profile, :cnsa2_nss)
    urn = Map.fetch!(@profiles, profile)
    steps = Map.fetch!(attrs, :steps)

    edges =
      Enum.map(Map.get(attrs, :order_edges, []), fn {a, b} -> %{from: a, to: b, kind: :order} end) ++
        Enum.map(Map.get(attrs, :choice_edges, []), fn {a, b} ->
          %{from: a, to: b, kind: :choice}
        end)

    policy = %{
      provenance: Map.get(attrs, :provenance, :none),
      verified_digest: Map.get(attrs, :verified_digest),
      plan_digest: nil
    }

    ir = %{
      schema: @schema,
      profile: urn,
      plan_id: nil,
      nodes: Enum.map(steps, &%{id: &1.id, kind: Map.get(&1, :kind, :task)}),
      edges: edges,
      steps: Enum.map(steps, &Map.take(&1, [:id, :effect, :label, :compensator, :bound])),
      leases: Map.get(attrs, :leases, []),
      policy: policy,
      known_compensators: attrs |> Map.get(:known_compensators, []) |> Enum.sort(),
      refusals: []
    }

    digest = plan_digest(ir)
    %{ir | plan_id: "hpf-" <> binary_part(digest, 0, 16), policy: %{policy | plan_digest: digest}}
  end

  @doc "SHA-512 hex over the IR with `plan_id` and `policy.plan_digest` blanked."
  @spec plan_digest(map()) :: String.t()
  def plan_digest(ir) do
    ir
    |> Map.put(:plan_id, nil)
    |> update_in([:policy, :plan_digest], fn _ -> nil end)
    |> :erlang.term_to_binary([:deterministic])
    |> then(&:crypto.hash(:sha512, &1))
    |> Base.encode16(case: :lower)
  end

  @doc "Encodes the IR as JSON."
  @spec to_json(map()) :: String.t()
  def to_json(ir), do: Jason.encode!(ir)

  @doc "Decodes IR JSON into string-keyed maps."
  @spec from_json(String.t()) :: {:ok, map()} | {:error, Jason.DecodeError.t()}
  def from_json(json), do: Jason.decode(json)
end

defmodule AshPPlan.HPF.PQCDomains do
  @moduledoc """
  Finite data fixtures for the HPF kernel: hybrid post-quantum key rollout domains.

  Transition shape mirrors the autofde FOND payload: `state => action => [outcomes]`.
  Pure data; no processes.
  """

  @doc """
  Hybrid-key rollout with a retry cycle: `rotate_key` may land in `:migrated` or retry from
  `:hybrid_staged`. Strong-cyclic under `hybrid_rollout_policy/0`.
  """
  @spec hybrid_rollout() :: map()
  def hybrid_rollout do
    %{
      initial: :classical,
      goals: [:migrated],
      transitions: %{
        classical: %{provision_hybrid: [:hybrid_staged]},
        hybrid_staged: %{rotate_key: [:migrated, :hybrid_staged]}
      }
    }
  end

  @doc "The strong-cyclic policy for `hybrid_rollout/0`."
  @spec hybrid_rollout_policy() :: map()
  def hybrid_rollout_policy, do: %{classical: :provision_hybrid, hybrid_staged: :rotate_key}

  @doc "Same domain with the escape outcome removed: the retry cycle can never reach the goal."
  @spec retry_without_escape() :: map()
  def retry_without_escape do
    base = hybrid_rollout()

    %{
      base
      | transitions: %{
          base.transitions
          | hybrid_staged: %{rotate_key: [:hybrid_staged]}
        }
    }
  end

  @doc "Dead-end rollback domain: `rotate_key` can only brick the node (`0xE52D`)."
  @spec dead_end_rollback() :: map()
  def dead_end_rollback do
    %{
      initial: :classical,
      goals: [:migrated],
      transitions: %{
        classical: %{rotate_key: [:bricked]},
        bricked: %{}
      }
    }
  end

  @doc "HTN domain whose root task has no method and is not primitive (`0xE830`)."
  @spec methodless_htn() :: map()
  def methodless_htn do
    %{initial: [:classical], goal: [:migrated], primitives: %{}, methods: %{}}
  end

  @doc "HTN domain that decomposes `:rollout` into stage then rotate."
  @spec rollout_htn() :: map()
  def rollout_htn do
    %{
      initial: [:classical],
      goal: [:migrated],
      primitives: %{
        provision_hybrid: %{pre: [:classical], add: [:hybrid_staged], del: [:classical]},
        rotate_key: %{pre: [:hybrid_staged], add: [:migrated], del: [:hybrid_staged]}
      },
      methods: %{
        rollout: [%{name: :staged, pre: [:classical], subtasks: [:provision_hybrid, :rotate_key]}]
      }
    }
  end

  @doc "HTN domain whose method recurses on itself with unchanged state (cyclic decomposition)."
  @spec cyclic_htn() :: map()
  def cyclic_htn do
    %{
      initial: [:classical],
      goal: [:migrated],
      primitives: %{},
      methods: %{rollout: [%{name: :again, pre: [], subtasks: [:rollout]}]}
    }
  end

  @doc "A well-formed `AshPPlan.HPF.Pipeline.run/1` spec over `hybrid_rollout/0`."
  @spec rollout_spec() :: map()
  def rollout_spec do
    %{
      steps: [
        %{id: "provision", effect: :write, compensator: "deprovision"},
        %{id: "deprovision", effect: :write, compensator: "provision"},
        %{id: "gate", kind: :tau},
        %{
          id: "rotate",
          kind: :loop,
          effect: :write,
          compensator: "rollback_key",
          max_iterations: 3
        }
      ],
      order_edges: [{"provision", "gate"}, {"gate", "rotate"}],
      choice_edges: [],
      known_compensators: ["rollback_key"],
      leases: [
        %{
          lease_id: "lease-1",
          ticket_urn: "urn:sjira:ticket:hpf-rollout-1",
          holder: "hpf-kernel",
          acquired_iso: "2026-12-11T12:00:00-08:00",
          ttl_s: 600
        }
      ],
      htn: %{domain: rollout_htn(), root: :rollout},
      fond: %{
        domain: hybrid_rollout(),
        policy: hybrid_rollout_policy(),
        provenance: :verified
      },
      profile: :cnsa2_nss
    }
  end
end
