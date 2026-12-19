defmodule AshPPlan.Test.DomainActionTenantFixtures do
  @moduledoc """
  Real ETS-backed multitenant Ash resources and Reactor fixtures for
  `AshPPlan.Reactor.DomainActionTenantCourtTest`.
  """

  defmodule Domain do
    @moduledoc false
    use Ash.Domain, validate_config_inclusion?: false

    resources do
      resource AshPPlan.Test.DomainActionTenantFixtures.TenantNote
      resource AshPPlan.Test.DomainActionTenantFixtures.PlanGateway
    end
  end

  defmodule TenantNote do
    @moduledoc false
    use Ash.Resource,
      domain: AshPPlan.Test.DomainActionTenantFixtures.Domain,
      data_layer: Ash.DataLayer.Ets,
      authorizers: [Ash.Policy.Authorizer],
      primary_read_warning?: false

    ets do
      private? false
    end

    multitenancy do
      strategy :attribute
      attribute :tenant_id
    end

    attributes do
      uuid_primary_key :id
      attribute :tenant_id, :string, allow_nil?: false, public?: true
      attribute :body, :string, allow_nil?: false, public?: true
    end

    actions do
      defaults [:destroy]

      read :read do
        primary? true
        argument :body, :string, allow_nil?: true
        filter expr(is_nil(^arg(:body)) or body == ^arg(:body))
      end

      create :create do
        accept [:body]
      end

      update :update do
        require_atomic? false
        accept [:body]
      end

      action :whoami, :map do
        run fn input, ctx ->
          {:ok,
           %{
             input_tenant: input.tenant,
             ctx_tenant: ctx.tenant,
             actor: ctx.actor
           }}
        end
      end

      action :ping do
        run fn _input, ctx ->
          if is_binary(ctx.tenant), do: :ok, else: {:error, :missing_tenant}
        end
      end
    end

    policies do
      policy always() do
        authorize_if actor_attribute_equals(:allowed?, true)
      end
    end
  end

  defmodule PlanGateway do
    @moduledoc false
    use Ash.Resource,
      domain: AshPPlan.Test.DomainActionTenantFixtures.Domain,
      data_layer: Ash.DataLayer.Ets

    ets do
      private? true
    end

    attributes do
      uuid_primary_key :id
    end

    actions do
      action :run_tenant_plan, :map do
        argument :plan_iri, :string, allow_nil?: false
        argument :input, :map, allow_nil?: true

        run {AshPPlan.Action.Run,
             plans: ["https://w3id.org/ash-pplan#SubscriptionRenewal"],
             handlers: %{
               "https://w3id.org/ash-pplan#AuthorizePayment" =>
                 {AshPPlan.Reactor.Steps.DomainAction,
                  [
                    resource: AshPPlan.Test.DomainActionTenantFixtures.TenantNote,
                    action: :create,
                    kind: :create
                  ]},
               "https://w3id.org/ash-pplan#RenewSubscription" =>
                 {AshPPlan.Reactor.Steps.DomainAction,
                  [
                    resource: AshPPlan.Test.DomainActionTenantFixtures.TenantNote,
                    action: :read,
                    kind: :read
                  ]}
             }}
      end
    end
  end

  defmodule TenantCrudReactor do
    @moduledoc false
    use Reactor

    alias AshPPlan.Reactor.Steps.DomainAction
    alias AshPPlan.Test.DomainActionTenantFixtures.TenantNote

    input :input

    step :create_note, {DomainAction, resource: TenantNote, action: :create, kind: :create} do
      argument :input, input(:input)
    end

    step :read_notes, {DomainAction, resource: TenantNote, action: :read, kind: :read} do
      wait_for :create_note
    end

    return :read_notes
  end
end

defmodule AshPPlan.Test.FONDCorpus do
  @moduledoc """
  Shared FOND x TLA+ court corpus and a seeded generator of small random
  domains.

  `cases/0` is the hand-written corpus (name => {transitions, goals, policy,
  initial, expected %{strong:, strong_cyclic:}}). `random/2` produces
  `{transitions, goals, policy, initial}` tuples from an explicit `:rand` seed so
  every run of the differential courts examines the same domains (replayable),
  including policies with missing decisions and invented actions.
  """

  def cases do
    [
      retry_cycle:
        {%{pending: %{attempt: [:pending, :succeeded]}, succeeded: %{}}, [:succeeded],
         %{pending: :attempt}, :pending, %{strong: :refused, strong_cyclic: :admitted}},
      two_state_retry:
        {%{
           s0: %{try: [:s0, :s1]},
           s1: %{try: [:s0, :done]},
           done: %{}
         }, [:done], %{s0: :try, s1: :try}, :s0, %{strong: :refused, strong_cyclic: :admitted}},
      pure_strong_fanout:
        {%{pending: %{finish: [:succeeded, :failed]}, succeeded: %{}, failed: %{}},
         [:succeeded, :failed], %{pending: :finish}, :pending,
         %{strong: :admitted, strong_cyclic: :admitted}},
      pure_strong_chain:
        {%{
           a: %{go: [:b, :c]},
           b: %{go: [:c]},
           c: %{go: [:goal_1, :goal_2]},
           goal_1: %{},
           goal_2: %{}
         }, [:goal_1, :goal_2], %{a: :go, b: :go, c: :go}, :a,
         %{strong: :admitted, strong_cyclic: :admitted}},
      dead_end:
        {%{pending: %{finish: [:succeeded, :failed]}, succeeded: %{}, failed: %{}}, [:succeeded],
         %{pending: :finish}, :pending, %{strong: :refused, strong_cyclic: :refused}},
      retry_into_dead_end:
        {%{pending: %{attempt: [:pending, :broken]}, broken: %{}, succeeded: %{}}, [:succeeded],
         %{pending: :attempt}, :pending, %{strong: :refused, strong_cyclic: :refused}},
      missing_decision:
        {%{
           pending: %{attempt: [:review]},
           review: %{approve: [:succeeded]},
           succeeded: %{}
         }, [:succeeded], %{pending: :attempt}, :pending,
         %{strong: :refused, strong_cyclic: :refused}},
      unavailable_action:
        {%{pending: %{attempt: [:succeeded]}, succeeded: %{}}, [:succeeded],
         %{pending: :invented}, :pending, %{strong: :refused, strong_cyclic: :refused}},
      closed_trap:
        {%{pending: %{attempt: [:stuck]}, stuck: %{retry: [:stuck]}, succeeded: %{}},
         [:succeeded], %{pending: :attempt, stuck: :retry}, :pending,
         %{strong: :refused, strong_cyclic: :refused}},
      branch_into_trap:
        {%{
           pending: %{attempt: [:succeeded, :trap]},
           trap: %{spin: [:trap_b]},
           trap_b: %{spin: [:trap]},
           succeeded: %{}
         }, [:succeeded], %{pending: :attempt, trap: :spin, trap_b: :spin}, :pending,
         %{strong: :refused, strong_cyclic: :refused}},
      initial_is_goal:
        {%{done: %{}}, [:done], %{}, :done, %{strong: :admitted, strong_cyclic: :admitted}},
      unreachable_undecided_state:
        {%{
           pending: %{attempt: [:succeeded]},
           orphan: %{attempt: [:orphan]},
           succeeded: %{}
         }, [:succeeded], %{pending: :attempt}, :pending,
         %{strong: :admitted, strong_cyclic: :admitted}},
      decision_choice_matters:
        {%{
           pending: %{safe: [:succeeded], risky: [:pending, :succeeded]},
           succeeded: %{}
         }, [:succeeded], %{pending: :risky}, :pending,
         %{strong: :refused, strong_cyclic: :admitted}}
    ]
  end

  @doc "Deterministic list of `count` random `{transitions, goals, policy, initial}`."
  def random(count, seed \\ {1, 2, 3}) do
    state = :rand.seed_s(:exsss, seed)

    {cases, _state} =
      Enum.map_reduce(1..count, state, fn _i, st -> random_case(st) end)

    cases
  end

  defp random_case(st) do
    {n, st} = uniform(st, 6)
    n = n + 1
    states = Enum.map(1..n, &:"q#{&1}")

    {transitions, st} =
      Enum.map_reduce(states, st, fn s, st ->
        {k, st} = uniform(st, 3)

        {actions, st} =
          Enum.map_reduce(1..(k - 1)//1, st, fn j, st ->
            {m, st} = uniform(st, 3)
            {outs, st} = Enum.map_reduce(1..m, st, fn _o, st -> pick(st, states) end)
            {{:"a#{j}", outs}, st}
          end)

        {{s, Map.new(actions)}, st}
      end)

    transitions = Map.new(transitions)

    {goal_count, st} = uniform(st, 3)
    {goals, st} = Enum.map_reduce(1..(goal_count - 1)//1, st, fn _g, st -> pick(st, states) end)

    {policy, st} =
      Enum.flat_map_reduce(states, st, fn s, st ->
        actions = transitions |> Map.fetch!(s) |> Map.keys() |> Enum.sort()
        {roll, st} = uniform(st, 10)

        cond do
          roll == 1 -> {[], st}
          roll == 2 -> {[{s, :invented}], st}
          actions == [] -> {[], st}
          true -> pick(st, actions) |> then(fn {a, st} -> {[{s, a}], st} end)
        end
      end)

    {initial, st} = pick(st, states)
    {{transitions, Enum.uniq(goals), Map.new(policy), initial}, st}
  end

  defp uniform(st, n) do
    {x, st} = :rand.uniform_s(n, st)
    {x, st}
  end

  defp pick(st, [_ | _] = list) do
    {i, st} = uniform(st, length(list))

    if i >= 1 and i <= length(list) do
      {elem(List.to_tuple(list), i - 1), st}
    else
      raise ArgumentError, "pick index #{i} out of range for list of length #{length(list)}"
    end
  end
end

defmodule AshPPlan.Test.FONDFixture do
  @moduledoc false

  @root Path.expand("../fixtures/fond/tla", __DIR__)

  def all do
    @root
    |> Path.join("*.json")
    |> Path.wildcard()
    |> Enum.sort()
    |> Enum.map(&load/1)
  end

  @modes %{"strong" => :strong, "strong_cyclic" => :strong_cyclic}
  @expected %{"admitted" => :admitted, "refused" => :refused}
  @failure_classes %{"deadlock" => :deadlock, "liveness" => :liveness}

  @fixture_atoms %{
    "advance" => :advance,
    "approve" => :approve,
    "attempt" => :attempt,
    "cancelled" => :cancelled,
    "dead" => :dead,
    "done" => :done,
    "finish" => :finish,
    "go" => :go,
    "invented" => :invented,
    "ok" => :ok,
    "orphan" => :orphan,
    "pending" => :pending,
    "review" => :review,
    "risky" => :risky,
    "safe" => :safe,
    "spin" => :spin,
    "start" => :start,
    "trap_a" => :trap_a,
    "trap_b" => :trap_b
  }

  # Jason, not stdlib JSON: JSON only exists from Elixir 1.18 and mix.exs declares ~> 1.17.
  def load(path) do
    data = path |> File.read!() |> Jason.decode!()

    %{
      path: path,
      name: data["name"],
      mode: Map.fetch!(@modes, data["mode"]),
      transitions: decode_transitions(data["transitions"]),
      goals: Enum.map(data["goals"], &decode_atom/1),
      policy:
        Map.new(data["policy"], fn {state, action} ->
          {decode_atom(state), decode_atom(action)}
        end),
      initial: decode_atom(data["initial"]),
      expected: Map.fetch!(@expected, data["expected"]),
      failure_class: decode_optional_atom(data["failure_class"]),
      falsifier: data["falsifier"]
    }
  end

  # Scoped runs (e.g. `mix test test/tokyo_depeg/`) load only part of the
  # suite, so atoms that full-suite runs take for granted (:strong_cyclic,
  # :admitted, ...) may not exist yet in the VM. Map the closed fixture
  # vocabulary explicitly and fall back to existing atoms only.
  defp decode_atom(s) when is_binary(s) do
    case Map.fetch(@fixture_atoms, s) do
      {:ok, atom} -> atom
      :error -> String.to_existing_atom(s)
    end
  end

  defp decode_transitions(transitions) do
    Map.new(transitions, fn {state, actions} ->
      {decode_atom(state),
       Map.new(actions, fn {action, outcomes} ->
         {decode_atom(action), Enum.map(outcomes, &decode_atom/1)}
       end)}
    end)
  end

  defp decode_optional_atom(nil), do: nil
  defp decode_optional_atom(value), do: Map.fetch!(@failure_classes, value)
end
