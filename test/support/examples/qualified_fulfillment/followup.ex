defmodule AshPPlan.Examples.QualifiedFulfillment.Followup do
  @moduledoc """
  Timer-based scheduling of `CheckDeliveryStatus` after shipment commit.

  The `DeliveryCheck` record carries the run reference (the
  `AshPPlan.Reactor.Durable.Engine` run id of the durable run) so the deferred check is
  traceable to the run that committed the shipment. Dispatch goes through
  `AshPPlan.Scheduler` (a supervised `Process.send_after/3` GenServer).
  """

  defmodule Domain do
    @moduledoc false
    use Ash.Domain, validate_config_inclusion?: false

    resources do
      resource AshPPlan.Examples.QualifiedFulfillment.Followup.DeliveryCheck
    end
  end

  defmodule DeliveryCheck do
    @moduledoc "Deferred delivery-status check carrying a durable run reference."
    use Ash.Resource,
      domain: AshPPlan.Examples.QualifiedFulfillment.Followup.Domain,
      data_layer: Ash.DataLayer.Ets

    actions do
      default_accept :*
      defaults [:create, :read]

      update :check_delivery_status do
        change set_attribute(:checked, true)
      end
    end

    ets do
      private? true
    end

    attributes do
      uuid_primary_key :id
      attribute :run_ref, :string, allow_nil?: false, public?: true
      attribute :checked, :boolean, default: false, allow_nil?: false, public?: true
    end
  end

  @doc "Creates the deferred check record carrying the durable run reference."
  @spec record(String.t()) :: {:ok, struct()} | {:error, term()}
  def record(run_ref) do
    DeliveryCheck
    |> Ash.Changeset.for_create(:create, %{run_ref: run_ref}, domain: Domain)
    |> Ash.create()
  end

  @doc """
  Records the check and schedules `{:check_delivery_status, record}` for delivery
  to `:notify` (default `self()`) after `:delay_ms` (default 0).

  Options: `:server` (scheduler pid or name), `:delay_ms`, `:notify`.
  """
  @spec schedule(String.t(), keyword()) ::
          {:ok, %{record: struct(), job: AshPPlan.Scheduler.id()}} | {:error, term()}
  def schedule(run_ref, opts \\ []) do
    notify = Keyword.get(opts, :notify, self())
    delay_ms = Keyword.get(opts, :delay_ms, 0)
    sched_opts = Keyword.take(opts, [:server])

    with {:ok, record} <- record(run_ref),
         {:ok, job} <-
           AshPPlan.Scheduler.schedule(
             {:send, notify, {:check_delivery_status, record}},
             delay_ms,
             sched_opts
           ) do
      {:ok, %{record: record, job: job}}
    end
  end
end
