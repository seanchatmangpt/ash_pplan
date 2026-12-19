defmodule AshPPlan.HPF.Pipeline do
  @moduledoc """
  Pure HTN -> FOND -> POWL-IR pipeline with Saga compensators (RFC-HPF-26.12.11).

  `run/1` takes a spec map:

    * `:steps` - list of `%{id, kind (:task | :tau | :loop | :choice), effect (:none default),
      compensator, max_iterations, label, lease}`
    * `:order_edges` - `{from, to}` partial-order edges (cycle -> `0xE833`)
    * `:choice_edges` - `{from, to}` choice-graph edges (cycle -> `0xE52E`)
    * `:known_compensators` - externally declared compensator names
    * `:leases` - lease attr maps for the ledger
    * `:htn` - `%{domain: htn_domain, root: task}` (optional; failure -> `0xE830`)
    * `:fond` - `%{domain:, policy: policy | nil, provenance: :heuristic | :verified, stamp: map}`
      (optional; heuristic policies need a stamp whose digest equals the exact policy digest,
      else `0xE836`; non-strong-cyclic -> `0xE52D`)
    * `:profile` - `:cnsa2_nss` (default) or `:eu_nato_hybrid`

  An empty plan is refused `0xE812`. Errors are `{:error, %{code: int, name: str, ...}}` from
  `AshPPlan.HPF.Refusal`. `execute/2` simulates success or Saga compensation and asserts that no
  lease remains active (`0xE813`).
  """

  alias AshPPlan.HPF.{HTNCheck, LeaseLedger, PlanIR, Refusal, StrongCyclic}

  @type result :: {:ok, map()} | {:error, term()}

  @doc "Composes HTN, FOND and structural checks into a plan IR."
  @spec run(map()) :: result()
  def run(spec) when is_map(spec) do
    steps = spec |> Map.get(:steps, []) |> Enum.map(&normalize/1)
    order = Map.get(spec, :order_edges, [])
    choice = Map.get(spec, :choice_edges, [])
    known = spec |> Map.get(:known_compensators, []) |> MapSet.new()
    profile = Map.get(spec, :profile, :cnsa2_nss)

    with :ok <- check_nonempty(steps),
         :ok <- check_profile(profile),
         :ok <- check_htn(Map.get(spec, :htn)),
         {:ok, policy_info} <- check_fond(Map.get(spec, :fond)),
         ids = Enum.map(steps, & &1.id),
         :ok <- check_unique(ids),
         :ok <- check_endpoints(ids, order ++ choice),
         :ok <- check_order_acyclic(ids, order),
         :ok <- check_choice_acyclic(ids, choice),
         :ok <- check_loops(steps),
         :ok <- check_tau(steps),
         :ok <- check_compensators(steps, ids, known),
         {:ok, ledger} <- build_ledger(Map.get(spec, :leases, [])) do
      {:ok,
       PlanIR.build(%{
         steps: steps,
         order_edges: order,
         choice_edges: choice,
         leases: LeaseLedger.leases(ledger),
         known_compensators: known |> MapSet.to_list() |> Enum.sort(),
         profile: profile,
         provenance: policy_info.provenance,
         verified_digest: policy_info.verified_digest
       })}
    end
  end

  @doc "Stamps `policy` with verified evidence (digest + semantics) or refuses."
  @spec stamp(map(), map()) :: {:ok, map()} | {:error, Refusal.t()}
  def stamp(domain, policy), do: StrongCyclic.verify(domain, policy)

  @doc """
  Simulates execution of an IR built by `run/1`.

  Options: `:fail_at` (step id that fails; completed effectful steps are compensated in
  reverse completion order), `:release_leases` (default `true`; `false` leaves leases active
  and yields `0xE813`).
  """
  @spec execute(map(), keyword()) :: result()
  def execute(ir, opts \\ []) do
    fail_at = Keyword.get(opts, :fail_at)
    release? = Keyword.get(opts, :release_leases, true)
    by_id = Map.new(ir.steps, &{&1.id, &1})

    order_edges = for %{kind: :order, from: a, to: b} <- ir.edges, do: {a, b}

    with {:ok, order} <- toposort(Enum.map(ir.steps, & &1.id), order_edges),
         {:ok, ledger} <- LeaseLedger.from_leases(ir.leases) do
      {completed, outcome} = run_steps(order, fail_at, [])

      compensations =
        case outcome do
          :completed ->
            []

          :compensated ->
            for id <- completed,
                step = Map.fetch!(by_id, id),
                step.effect != :none and step.compensator != nil,
                do: {:compensate, id, step.compensator}
        end

      trace = Enum.map(Enum.reverse(completed), &{:run, &1}) ++ compensations
      ledger = if release?, do: LeaseLedger.release_all(ledger), else: ledger

      case LeaseLedger.assert_released(ledger) do
        :ok ->
          {:ok, %{outcome: outcome, trace: trace, active_leases: 0, ledger: ledger}}

        {:error, _} = err ->
          err
      end
    else
      {:cycle, ids} ->
        Refusal.error(:non_separable_unsound, %{reason: :order_cycle, steps: ids})

      {:error, :duplicate_lease} ->
        Refusal.error(:lease_not_released, %{reason: :duplicate_lease})
    end
  end

  @doc """
  Deterministic Kahn topological order, ties broken by smallest id.

  Returns `{:ok, ids}` or `{:cycle, remaining_ids}`.
  """
  @spec toposort([term()], [{term(), term()}]) :: {:ok, [term()]} | {:cycle, [term()]}
  def toposort(ids, edges) do
    indeg =
      Enum.reduce(edges, Map.new(ids, &{&1, 0}), fn {_a, b}, acc ->
        Map.update(acc, b, 1, &(&1 + 1))
      end)

    do_topo(indeg, edges, [])
  end

  defp do_topo(indeg, _edges, acc) when map_size(indeg) == 0, do: {:ok, Enum.reverse(acc)}

  defp do_topo(indeg, edges, acc) do
    case for({id, 0} <- indeg, do: id) do
      [] ->
        {:cycle, indeg |> Map.keys() |> Enum.sort()}

      ready ->
        n = Enum.min(ready)
        rest = Map.delete(indeg, n)

        rest =
          Enum.reduce(edges, rest, fn {a, b}, m ->
            if a == n and Map.has_key?(m, b), do: Map.update!(m, b, &(&1 - 1)), else: m
          end)

        do_topo(rest, edges, [n | acc])
    end
  end

  # -- execution -------------------------------------------------------------

  defp run_steps([], _fail_at, completed), do: {completed, :completed}
  defp run_steps([id | _], id, completed), do: {completed, :compensated}
  defp run_steps([id | rest], fail_at, completed), do: run_steps(rest, fail_at, [id | completed])

  # -- checks ----------------------------------------------------------------

  defp normalize(step) do
    kind = Map.get(step, :kind, :task)
    id = Map.fetch!(step, :id)

    %{
      id: id,
      kind: kind,
      effect: Map.get(step, :effect, :none),
      label: if(kind == :tau, do: nil, else: Map.get(step, :label, to_string(id))),
      compensator: Map.get(step, :compensator),
      bound: Map.get(step, :max_iterations),
      lease: Map.get(step, :lease)
    }
  end

  defp check_nonempty([]), do: Refusal.error(:vacuous, %{reason: :empty_plan})
  defp check_nonempty(_), do: :ok

  defp check_profile(profile) do
    case PlanIR.profile_urn(profile) do
      {:ok, _} -> :ok
      :error -> {:error, {:unknown_profile, profile}}
    end
  end

  defp check_htn(nil), do: :ok

  defp check_htn(%{domain: domain, root: root}) do
    case HTNCheck.decompose(domain, root) do
      {:ok, _} -> :ok
      {:error, _} = err -> err
    end
  end

  defp check_fond(nil), do: {:ok, %{provenance: :none, verified_digest: nil}}

  defp check_fond(%{domain: domain} = fond) do
    with {:ok, policy, synthesized?} <- fond_policy(fond),
         :ok <- check_stamp(fond, policy, synthesized?),
         {:ok, evidence} <- StrongCyclic.verify(domain, policy) do
      {:ok, %{provenance: evidence.provenance, verified_digest: evidence.digest}}
    end
  end

  defp fond_policy(%{policy: policy}) when is_map(policy), do: {:ok, policy, false}

  defp fond_policy(%{policy: invalid}) when not is_nil(invalid),
    do: Refusal.error(:fond_not_strong_cyclic, %{reason: :invalid_policy, policy: invalid})

  defp fond_policy(%{domain: domain}) do
    with {:ok, %{policy: policy}} <- StrongCyclic.synthesize(domain), do: {:ok, policy, true}
  end

  defp check_stamp(_fond, _policy, true), do: :ok

  defp check_stamp(fond, policy, false) do
    case Map.get(fond, :provenance, :heuristic) do
      :verified ->
        :ok

      _heuristic ->
        expected = StrongCyclic.digest(policy)

        case Map.get(fond, :stamp) do
          %{digest: ^expected} -> :ok
          stamp -> Refusal.error(:heuristic_plan_unverified, %{expected: expected, stamp: stamp})
        end
    end
  end

  defp check_unique(ids) do
    case ids -- Enum.uniq(ids) do
      [] ->
        :ok

      dups ->
        Refusal.error(:non_separable_unsound, %{reason: :duplicate_step, ids: Enum.uniq(dups)})
    end
  end

  defp check_endpoints(ids, edges) do
    bad = for {a, b} <- edges, x <- [a, b], x not in ids, do: x

    case bad do
      [] ->
        :ok

      _ ->
        Refusal.error(:non_separable_unsound, %{reason: :undeclared_endpoint, ids: Enum.uniq(bad)})
    end
  end

  defp check_order_acyclic(ids, edges) do
    case toposort(ids, edges) do
      {:ok, _} ->
        :ok

      {:cycle, rem} ->
        Refusal.error(:non_separable_unsound, %{reason: :partial_order_cycle, steps: rem})
    end
  end

  defp check_choice_acyclic(ids, edges) do
    case toposort(ids, edges) do
      {:ok, _} -> :ok
      {:cycle, rem} -> Refusal.error(:cyclic_choice, %{reason: :choice_cycle, steps: rem})
    end
  end

  defp check_loops(steps) do
    bad = for %{kind: :loop, id: id, bound: b} <- steps, not (is_integer(b) and b > 0), do: id

    case bad do
      [] -> :ok
      _ -> Refusal.error(:non_separable_unsound, %{reason: :loop_without_bound, steps: bad})
    end
  end

  defp check_tau(steps) do
    bad = for %{kind: :tau, id: id} = s <- steps, s.effect != :none or s.lease != nil, do: id

    case bad do
      [] -> :ok
      _ -> Refusal.error(:tau_state_leak, %{reason: :tau_mutates_state, steps: bad})
    end
  end

  defp check_compensators(steps, _ids, known) do
    non_tau_ids = MapSet.new(for s <- steps, s.kind != :tau, do: s.id)

    bad =
      for s <- steps,
          s.kind != :tau and s.effect != :none,
          not compensated?(s, non_tau_ids, known),
          do: s.id

    case bad do
      [] -> :ok
      _ -> Refusal.error(:missing_saga_compensator, %{steps: bad})
    end
  end

  defp compensated?(%{compensator: nil}, _ids, _known), do: false
  defp compensated?(%{id: id, compensator: id}, _ids, _known), do: false

  defp compensated?(%{compensator: c}, ids, known),
    do: MapSet.member?(ids, c) or MapSet.member?(known, c)

  defp build_ledger(leases) do
    case LeaseLedger.from_leases(leases) do
      {:ok, ledger} ->
        {:ok, LeaseLedger.release_all(ledger)}

      {:error, :duplicate_lease} ->
        Refusal.error(:lease_not_released, %{reason: :duplicate_lease})
    end
  end
end
