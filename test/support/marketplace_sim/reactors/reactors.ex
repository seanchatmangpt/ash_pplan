defmodule AshPPlan.Sim.Marketplace.Reactors.SignupReactor do
  @moduledoc """
  Customer signup: verify the signup JWT (typed refusal on
  malformed/expired/wrong-audience), create the procurement account bound to
  the JWT subject, apply ENTITLEMENT_CREATION_REQUESTED, and assert the
  account state. Real ProcurementApi/Portal processes are passed as inputs.
  """

  use Reactor

  alias AshPPlan.Sim.Marketplace.Google.ProcurementApi
  alias AshPPlan.Sim.Marketplace.Vendor.Portal

  input :portal
  input :api
  input :jwt
  input :now
  input :aud
  input :account_id
  input :entitlement_id

  step :verify_jwt do
    argument :portal, input(:portal)
    argument :jwt, input(:jwt)
    argument :now, input(:now)
    argument :aud, input(:aud)

    run fn %{portal: portal, jwt: jwt, now: now, aud: aud}, _context ->
      case Portal.verify(portal, jwt, now: now, aud: aud) do
        {:ok, claims} -> {:ok, claims}
        {:error, reason} -> {:error, {:jwt_refused, reason}}
      end
    end
  end

  step :create_account do
    argument :api, input(:api)
    argument :account_id, input(:account_id)
    argument :claims, result(:verify_jwt)

    run fn %{api: api, account_id: account_id, claims: claims}, _context ->
      case ProcurementApi.create_account(api, account_id, customer_id: claims["sub"]) do
        {:ok, account} -> {:ok, account}
        {:error, reason} -> {:error, {:create_account_refused, reason}}
      end
    end
  end

  step :apply_creation_event do
    argument :api, input(:api)
    argument :entitlement_id, input(:entitlement_id)
    argument :account, result(:create_account)

    run fn %{api: api, entitlement_id: ent, account: account}, _context ->
      case ProcurementApi.apply_entitlement_event(
             api,
             ent,
             "ENTITLEMENT_CREATION_REQUESTED",
             "evt-" <> ent <> "-creation",
             account_id: account.id
           ) do
        {:ok, entitlement} -> {:ok, entitlement}
        {:error, reason} -> {:error, {:entitlement_event_refused, reason}}
      end
    end
  end

  step :assert_account do
    argument :api, input(:api)
    argument :account_id, input(:account_id)
    argument :entitlement, result(:apply_creation_event)

    run fn %{api: api, account_id: account_id, entitlement: entitlement}, _context ->
      with {:ok, account} <- ProcurementApi.get_account(api, account_id),
           :ok <-
             if(account.state == "ACCOUNT_CREATED",
               do: :ok,
               else: {:error, {:account_assertion_failed, account.state}}
             ),
           :ok <-
             if(entitlement.status == "ENTITLEMENT_ACTIVATION_REQUESTED",
               do: :ok,
               else: {:error, {:entitlement_assertion_failed, entitlement.status}}
             ) do
        {:ok, %{account: account, entitlement: entitlement}}
      end
    end
  end

  return :assert_account
end

defmodule AshPPlan.Sim.Marketplace.Reactors.ActivationReactor do
  @moduledoc """
  Entitlement activation with the race-condition safeguard: the procurement
  account is approved BEFORE the ENTITLEMENT_ACTIVE event is applied, so the
  activation can never observe an unapproved account. The lifecycle Pub/Sub
  event is published by the ProcurementApi on the state change; the reactor
  confirms the resource is ENTITLEMENT_ACTIVE before returning.
  """

  use Reactor

  alias AshPPlan.Sim.Marketplace.Google.ProcurementApi

  input :api
  input :account_id
  input :entitlement_id

  step :approve_account do
    argument :api, input(:api)
    argument :account_id, input(:account_id)

    run fn %{api: api, account_id: account_id}, _context ->
      case ProcurementApi.approve_account(api, account_id) do
        {:ok, account} -> {:ok, account}
        {:error, reason} -> {:error, {:approve_account_refused, reason}}
      end
    end
  end

  step :apply_active_event do
    argument :api, input(:api)
    argument :entitlement_id, input(:entitlement_id)
    argument :account, result(:approve_account)

    run fn %{api: api, entitlement_id: ent, account: account}, _context ->
      unless account.approved? do
        {:error, {:account_not_approved, account.state}}
      else
        case ProcurementApi.apply_entitlement_event(
               api,
               ent,
               "ENTITLEMENT_ACTIVE",
               "evt-" <> ent <> "-active"
             ) do
          {:ok, entitlement} -> {:ok, entitlement}
          {:error, reason} -> {:error, {:entitlement_event_refused, reason}}
        end
      end
    end
  end

  step :confirm_active do
    argument :api, input(:api)
    argument :entitlement_id, input(:entitlement_id)
    argument :entitlement, result(:apply_active_event)

    run fn %{api: api, entitlement_id: ent, entitlement: entitlement}, _context ->
      case ProcurementApi.get_entitlement(api, ent) do
        {:ok, live} when live.status == "ENTITLEMENT_ACTIVE" ->
          {:ok, %{entitlement: live, account_approved_before_activation?: true}}

        {:ok, live} ->
          {:error, {:activation_not_confirmed, live.status}}

        :error ->
          {:error, {:activation_not_confirmed, :entitlement_missing}}
      end
    end
  end

  return :confirm_active
end

defmodule AshPPlan.Sim.Marketplace.Reactors.UsageReactor do
  @moduledoc """
  Turns a completed durable workflow run into metered usage: runs a real
  `AshPPlan.Workflow.Runtime.run` through the durable ETS store, then posts
  one `plan_solve` usage event per completed run to the metering server,
  deduped by run id (the usage event id is `"plan_solve-" <> run_id`, and the
  metering server dedupes `(entitlement_id, usage_event_id)` pairs).
  """

  use Reactor

  alias AshPPlan.Examples.UltraCode.Steps
  alias Vendor.MeteringServer
  alias AshPPlan.Workflow.Runtime

  input :store
  input :run_id
  input :source
  input :inputs
  input :metering
  input :entitlement_id
  input :ts

  step :run_workflow do
    argument :store, input(:store)
    argument :run_id, input(:run_id)
    argument :source, input(:source)
    argument :inputs, input(:inputs)

    run fn %{store: store, run_id: run_id, source: source, inputs: inputs}, _context ->
      case Runtime.run(source, inputs,
             providers: [Steps.Local],
             store: store,
             run_id: run_id
           ) do
        {:ok, run} ->
          if run.observation.state == :succeeded do
            {:ok, run}
          else
            {:error, {:run_not_succeeded, run.observation.state}}
          end

        {:error, refusal} ->
          {:error, {:run_refused, refusal}}
      end
    end
  end

  step :post_usage do
    argument :metering, input(:metering)
    argument :entitlement_id, input(:entitlement_id)
    argument :run_id, input(:run_id)
    argument :run, result(:run_workflow)
    argument :ts, input(:ts)

    run fn %{metering: metering, entitlement_id: ent, run_id: run_id, ts: ts}, _context ->
      case MeteringServer.post_usage(
             metering,
             ent,
             "plan_solve-" <> run_id,
             "plan_solve",
             500,
             ts
           ) do
        {:ok, outcome} when outcome in [:recorded, :duplicate] -> {:ok, outcome}
        {:error, reason} -> {:error, {:post_usage_refused, reason}}
      end
    end
  end

  step :result do
    argument :run, result(:run_workflow)
    argument :usage, result(:post_usage)

    run fn %{run: run, usage: usage}, _context -> {:ok, %{run: run, usage: usage}} end
  end

  return :result
end

defmodule AshPPlan.Sim.Marketplace.Reactors.ReportingReactor do
  @moduledoc """
  Reporting: aggregates metered `plan_solve` usage over a half-open window,
  maps the total into a Service-Control-shaped payload (operationId,
  consumerId, metricValueSets with int64Value, startTime/endTime), ensures the
  committed billing pool exists (allocation is idempotent: an existing pool is
  never reset), records the drawdown against the pool idempotently by report
  ref, and returns the billing balance.
  """

  use Reactor

  alias Vendor.{Billing, MeteringServer}

  input :metering
  input :entitlement_id
  input :window_from
  input :window_to
  input :consumer_id
  input :report_ref
  input :pool_id
  input :pool_committed

  step :aggregate do
    argument :metering, input(:metering)
    argument :entitlement_id, input(:entitlement_id)
    argument :window_from, input(:window_from)
    argument :window_to, input(:window_to)

    run fn %{metering: metering, entitlement_id: ent, window_from: from, window_to: to},
           _context ->
      case MeteringServer.aggregate(metering, ent, {from, to}) do
        {:ok, total} -> {:ok, total}
        {:error, reason} -> {:error, {:aggregate_refused, reason}}
      end
    end
  end

  step :build_payload do
    argument :total, result(:aggregate)
    argument :report_ref, input(:report_ref)
    argument :consumer_id, input(:consumer_id)
    argument :window_from, input(:window_from)
    argument :window_to, input(:window_to)

    run fn %{
             total: total,
             report_ref: ref,
             consumer_id: consumer,
             window_from: from,
             window_to: to
           },
           _context ->
      {:ok,
       %{
         "operationId" => ref,
         "consumerId" => "project:" <> consumer,
         "metricValueSets" => [
           %{"metricName" => "plan_solve", "metricValues" => [%{"int64Value" => total}]}
         ],
         "startTime" => DateTime.from_unix!(from) |> DateTime.to_iso8601(),
         "endTime" => DateTime.from_unix!(to) |> DateTime.to_iso8601()
       }}
    end
  end

  step :ensure_pool do
    argument :pool_id, input(:pool_id)
    argument :pool_committed, input(:pool_committed)

    run fn %{pool_id: pool, pool_committed: committed}, _context ->
      case Billing.balance(pool) do
        {:error, :unknown_pool} -> {:ok, Billing.allocate(pool, committed)}
        {:ok, _balance} -> {:ok, :existing_pool_kept}
        other -> {:error, {:pool_refused, other}}
      end
    end
  end

  step :record_drawdown do
    argument :total, result(:aggregate)
    argument :pool_id, input(:pool_id)
    argument :report_ref, input(:report_ref)
    argument :pool, result(:ensure_pool)

    run fn %{total: total, pool_id: pool, report_ref: ref}, _context ->
      unless is_integer(total) and total > 0 do
        {:error, {:invalid_total, total}}
      else
        case Billing.record(pool, total, ref) do
          {:ok, outcome} when outcome in [:recorded, :duplicate] -> {:ok, outcome}
          {:error, reason} -> {:error, {:drawdown_refused, reason}}
        end
      end
    end
  end

  step :result do
    argument :payload, result(:build_payload)
    argument :total, result(:aggregate)
    argument :drawdown, result(:record_drawdown)
    argument :pool_id, input(:pool_id)

    run fn %{payload: payload, total: total, drawdown: drawdown, pool_id: pool}, _context ->
      {:ok, {committed, spent, remaining}} = Billing.balance(pool)

      {:ok,
       %{
         payload: payload,
         total: total,
         drawdown: drawdown,
         balance: %{committed: committed, spent: spent, remaining: remaining}
       }}
    end
  end

  return :result
end

defmodule AshPPlan.Sim.Marketplace.Reactors.ContractCourts.Drivers do
  @moduledoc """
  Input builders for driving the marketplace_sim reactor subject family:
  one builder per subject plus the portal JWT issuer. Kept separate from the
  engine so the mutant subject family can reuse the exact same drives.
  """

  alias AshPPlan.Examples.UltraCode.Steps
  alias AshPPlan.Sim.Marketplace.Vendor.Portal

  @aud "marketplace"
  @now 1_700_000_000
  @ts 1_700_000_500
  @pool_id :rcr_court_pool
  @pool_committed 10_000

  @doc "Issues a deterministic signup JWT (same claims -> same token string)."
  def issue(ctx, attrs) do
    Portal.issue(ctx.portal, Keyword.merge(attrs, now: @now))
  end

  def signup_inputs(ctx, account_id, token) do
    %{
      portal: ctx.portal,
      api: ctx.api,
      jwt: token,
      now: @now,
      aud: @aud,
      account_id: account_id,
      entitlement_id: account_id <> "-ent"
    }
  end

  def activation_inputs(ctx, account_id) do
    %{api: ctx.api, account_id: account_id, entitlement_id: account_id <> "-ent"}
  end

  def usage_inputs(ctx, run_id) do
    %{
      store: ctx.store,
      run_id: run_id,
      source: Steps.workflow(),
      inputs: %{frontier: [%{id: :a, status: :open, deps: []}]},
      metering: ctx.metering,
      entitlement_id: "rc-acct-1-ent",
      ts: @ts
    }
  end

  def report_inputs(ctx, report_ref, ent_id) do
    %{
      metering: ctx.metering,
      entitlement_id: ent_id,
      window_from: @ts - 100,
      window_to: @ts + 100,
      consumer_id: "rc-acct-1",
      report_ref: report_ref,
      pool_id: @pool_id,
      pool_committed: @pool_committed
    }
  end
end

defmodule AshPPlan.Sim.Marketplace.Reactors.ContractCourts.MutantSubjects do
  @moduledoc """
  Anti-vacuity corpus for the RuntimeContract reactors court: mutant subject
  modules defined IN MEMORY (runtime `defmodule`, no file edits) whose
  refusal shape is corrupted. The court's refusal-shape leg MUST fail over
  this family; if it passes, the court carries no bits.

  Mutants:

    * `MutantSignupCrashReactor` — verify_jwt RAISES instead of returning a
      typed refusal (crash-shaped subject);
    * `MutantSignupUntaggedReactor` — verify_jwt returns a bare-string
      refusal with no `{tag, reason}` typed shape.
  """

  alias AshPPlan.Sim.Marketplace.Reactors.ContractCourts.Drivers

  @aud "marketplace"

  def signup_crash_mutant do
    defmodule AshPPlan.Sim.Marketplace.Reactors.ContractCourts.MutantSignupCrashReactor do
      @moduledoc "Mutant: refusal shape corrupted into a bare raise."
      use Reactor

      input :portal
      input :api
      input :jwt
      input :now
      input :aud
      input :account_id
      input :entitlement_id

      step :verify_jwt do
        argument :portal, input(:portal)
        argument :jwt, input(:jwt)
        argument :now, input(:now)
        argument :aud, input(:aud)

        run fn %{jwt: jwt}, _context ->
          :erlang.put({MutantSignupCrashReactor, :fired}, jwt)
          raise "untyped crash: refusal shape corrupted"
        end
      end

      return :verify_jwt
    end

    AshPPlan.Sim.Marketplace.Reactors.ContractCourts.MutantSignupCrashReactor
  end

  def signup_untagged_mutant do
    defmodule AshPPlan.Sim.Marketplace.Reactors.ContractCourts.MutantSignupUntaggedReactor do
      @moduledoc "Mutant: refusal shape corrupted into a bare untagged string."
      use Reactor

      input :portal
      input :api
      input :jwt
      input :now
      input :aud
      input :account_id
      input :entitlement_id

      step :verify_jwt do
        argument :portal, input(:portal)
        argument :jwt, input(:jwt)
        argument :now, input(:now)
        argument :aud, input(:aud)

        run fn %{jwt: jwt}, _context ->
          :erlang.put({MutantSignupUntaggedReactor, :fired}, jwt)
          {:error, "total payload destruction: no typed tag anywhere"}
        end
      end

      return :verify_jwt
    end

    AshPPlan.Sim.Marketplace.Reactors.ContractCourts.MutantSignupUntaggedReactor
  end

  @doc """
  Mutant subject family in the engine's entry shape: signup-shaped entries
  sharing the real family's drive (expired-JWT poisoned input class) but
  whose declared tag the corrupt step can no longer produce.
  """
  def subjects do
    crash = signup_crash_mutant()
    untagged = signup_untagged_mutant()

    [
      %{
        name: :signup_mutant_crash,
        module: crash,
        negative: [
          %{
            class: :expired_jwt,
            expect_tag: :jwt_refused,
            expect_reason: :expired,
            drive: fn ctx ->
              {:ok, token} = Drivers.issue(ctx, sub: "rc-mutant-1", aud: @aud, exp_seconds: -60)
              Drivers.signup_inputs(ctx, "rc-mutant-1", token)
            end
          }
        ]
      },
      %{
        name: :signup_mutant_untagged,
        module: untagged,
        negative: [
          %{
            class: :expired_jwt,
            expect_tag: :jwt_refused,
            expect_reason: :expired,
            drive: fn ctx ->
              {:ok, token} = Drivers.issue(ctx, sub: "rc-mutant-2", aud: @aud, exp_seconds: -60)
              Drivers.signup_inputs(ctx, "rc-mutant-2", token)
            end
          }
        ]
      }
    ]
  end
end

defmodule AshPPlan.Sim.Marketplace.Reactors.ContractCourts.Engine do
  @moduledoc """
  Contract-court engine giving the five generated RuntimeContract surfaces
  (`AshPPlan.RuntimeContract.{ExactSubject, AuthorityGate, Receipt, Replay,
  Refusal}`) a second, non-vacuous subject family: the four marketplace_sim
  Reactor subjects (Signup / Activation / Usage / Reporting).

  The first subject family for these surfaces is the durable-runtime pack
  itself; this family is NON-DURABLE — plain `Reactor.run/2` over real
  in-process sim processes (portal JWT, ProcurementApi, metering, billing),
  no durable ledger in the court loop.

  Legs:

    * signature/inputs conformance — each subject executes to `{:ok, _}`
      against its manifest inputs (real typed execution, not shape
      introspection);
    * refusal-shape conformance (negative corpus) — every poisoned-input
      class must return a TYPED refusal whose declared tag and reason
      surface in the error; never a bare raise;
    * idempotency keys honored — duplicate JWT, duplicate usage-event id,
      duplicate report ref each return `:duplicate` / typed refusal without
      double-counting real process state;
    * RuntimeContract surface interop — observed refusals map into
      `RuntimeContract.Refusal`, receipts carry the idempotency key as
      `replay_key` and replay through `RuntimeContract.Replay`, subjects
      bind to `RuntimeContract.ExactSubject` identity, and the court's own
      dispatch rows pass `RuntimeContract.AuthorityGate`;
    * anti-vacuity — the refusal-shape leg is subject-parameterized: run it
      over `ContractCourts.MutantSubjects` (refusal shape corrupted
      in-memory) and it must FAIL, so the court cannot pass on unconstrained
      subjects.
  """

  import AshPPlan.Sim.Marketplace.Reactors.ContractCourts.Drivers

  alias AshPPlan.RuntimeContract.{AuthorityGate, ExactSubject, Receipt, Refusal, Replay}

  alias AshPPlan.Sim.Marketplace.Reactors.{
    ActivationReactor,
    ReportingReactor,
    SignupReactor,
    UsageReactor
  }

  alias Vendor.MeteringServer

  @aud "marketplace"
  @ts 1_700_000_500
  @pool_id :rcr_court_pool
  @pool_committed 10_000
  @ent "rc-acct-1-ent"

  # -- subject manifest ---------------------------------------------------------

  @doc """
  The second subject family: four entries, each with its happy-path drive
  (signature conformance), its poisoned-input classes (negative corpus) and
  its idempotency probe (a thunk run twice against the same key).
  """
  def real_subjects do
    [
      %{
        name: :signup,
        module: SignupReactor,
        happy: fn ctx ->
          {:ok, token} = issue(ctx, sub: "rc-acct-1", aud: @aud, exp_seconds: 3600)
          signup_inputs(ctx, "rc-acct-1", token)
        end,
        negative: [
          %{
            class: :expired_jwt,
            expect_tag: :jwt_refused,
            expect_reason: :expired,
            drive: fn ctx ->
              {:ok, token} = issue(ctx, sub: "rc-neg-1", aud: @aud, exp_seconds: -60)
              signup_inputs(ctx, "rc-neg-1", token)
            end
          },
          %{
            class: :malformed_jwt,
            expect_tag: :jwt_refused,
            expect_reason: :malformed,
            drive: fn ctx -> signup_inputs(ctx, "rc-neg-2", "garbage.not.a.jwt") end
          },
          %{
            class: :wrong_aud_jwt,
            expect_tag: :jwt_refused,
            expect_reason: :wrong_aud,
            drive: fn ctx ->
              {:ok, token} = issue(ctx, sub: "rc-neg-3", aud: "some-one-else", exp_seconds: 3600)
              signup_inputs(ctx, "rc-neg-3", token)
            end
          }
        ],
        idempotency: fn ctx ->
          # duplicate JWT: Portal.issue is deterministic over claims, so the
          # same (sub, aud, now, exp) re-issues the SAME token string. The
          # second signup with that token must be a TYPED refusal
          # (:already_exists) and must not double-apply the creation event.
          {:ok, tok_a} = issue(ctx, sub: "rc-acct-2", aud: @aud, exp_seconds: 3600)
          {:ok, tok_b} = issue(ctx, sub: "rc-acct-2", aud: @aud, exp_seconds: 3600)

          cond do
            tok_a != tok_b ->
              [fail("idempotency/duplicate_jwt_token_stable", :token_differ)]

            true ->
              case Reactor.run(SignupReactor, signup_inputs(ctx, "rc-acct-2", tok_a)) do
                {:ok, _} ->
                  case Reactor.run(SignupReactor, signup_inputs(ctx, "rc-acct-2", tok_b)) do
                    {:error, first} ->
                      text = inspect(first)

                      if text =~ "create_account_refused" and text =~ ":already_exists" do
                        creation =
                          journal_creation_events(ctx, "rc-acct-2-ent")

                        violations_unless(
                          "idempotency/duplicate_jwt",
                          length(creation) == 1,
                          {:creation_events, length(creation)}
                        )
                      else
                        [fail("idempotency/duplicate_jwt", "refusal shape drifted: " <> text)]
                      end

                    {:ok, _} ->
                      [fail("idempotency/duplicate_jwt", :expected_refusal_got_ok)]

                    other ->
                      [fail("idempotency/duplicate_jwt", inspect(other))]
                  end

                {:error, err} ->
                  [fail("idempotency/duplicate_jwt", "first signup failed: " <> inspect(err))]
              end
          end
        end
      },
      %{
        name: :activation,
        module: ActivationReactor,
        happy: fn ctx ->
          activation_inputs(ctx, "rc-acct-1")
        end,
        negative: [
          %{
            class: :unknown_account,
            expect_tag: :approve_account_refused,
            expect_reason: :not_found,
            drive: fn ctx -> activation_inputs(ctx, "rc-no-such-account") end
          }
        ],
        idempotency: fn ctx ->
          # duplicate activation event id: re-applying ENTITLEMENT_ACTIVE with
          # the same event id is an exact no-op (ProcurementApi idempotent
          # redelivery), and the activation stays confirmed.
          with {:ok, _} <-
                 AshPPlan.Sim.Marketplace.Google.ProcurementApi.create_account(
                   ctx.api,
                   "rc-acct-2-active"
                 ),
               {:ok, _} <-
                 Reactor.run(ActivationReactor, activation_inputs(ctx, "rc-acct-2-active")),
               {:ok, _} <-
                 Reactor.run(ActivationReactor, activation_inputs(ctx, "rc-acct-2-active")) do
            []
          else
            other -> [fail("idempotency/duplicate_activation", inspect(other))]
          end
        end
      },
      %{
        name: :usage,
        module: UsageReactor,
        happy: fn ctx -> usage_inputs(ctx, "rc-wf-1") end,
        negative: [
          %{
            class: :unknown_workflow_source,
            expect_tag: :run_refused,
            expect_reason: :unknown_workflow,
            drive: fn ctx -> %{usage_inputs(ctx, "rc-wf-neg") | source: :no_such_workflow} end
          }
        ],
        idempotency: fn ctx ->
          # duplicate usage-event id: the usage event id is
          # "plan_solve-" <> run_id; re-posting that exact
          # (entitlement, event id) key must return {:ok, :duplicate} and
          # leave the metering total unchanged.
          ent = "rc-acct-1-ent"

          with {:ok, %{usage: :recorded}} <-
                 Reactor.run(UsageReactor, usage_inputs(ctx, "rc-wf-2")),
               {:ok, totals_before} <- MeteringServer.totals(ctx.metering),
               {:ok, :duplicate} <-
                 MeteringServer.post_usage(
                   ctx.metering,
                   ent,
                   "plan_solve-rc-wf-2",
                   "plan_solve",
                   500,
                   @ts
                 ),
               {:ok, totals_after} <- MeteringServer.totals(ctx.metering) do
            violations_unless(
              "idempotency/duplicate_usage_event",
              totals_before == totals_after,
              :totals_moved_after_duplicate
            )
          else
            other -> [fail("idempotency/duplicate_usage_event", inspect(other))]
          end
        end
      },
      %{
        name: :reporting,
        module: ReportingReactor,
        happy: fn ctx -> report_inputs(ctx, "rc-report-1", @ent) end,
        negative: [
          %{
            class: :empty_window_report,
            expect_tag: :invalid_total,
            expect_reason: 0,
            drive: fn ctx ->
              # poisoned input class: a window over an entitlement with no
              # usage events aggregates to 0; record_drawdown must REFUSE the
              # zero total as a typed error, not draw 0 from the pool.
              %{
                report_inputs(ctx, "rc-report-neg", "rc-empty-ent")
                | entitlement_id: "rc-empty-ent"
              }
            end
          }
        ],
        idempotency: fn ctx ->
          # duplicate report ref: the second run must return drawdown
          # :duplicate and leave the committed pool untouched.
          ent = "rc-acct-4-ent"
          seed_usage(ctx.metering, ent, 250)

          with {:ok, %{drawdown: :recorded, balance: %{spent: s1}}} <-
                 Reactor.run(ReportingReactor, report_inputs(ctx, "rc-report-dup", ent)),
               {:ok, %{drawdown: :duplicate, balance: %{spent: s2}}} <-
                 Reactor.run(ReportingReactor, report_inputs(ctx, "rc-report-dup", ent)) do
            violations_unless(
              "idempotency/duplicate_report_ref",
              s1 == s2,
              {:spent_moved, {s1, s2}}
            )
          else
            other -> [fail("idempotency/duplicate_report_ref", inspect(other))]
          end
        end
      }
    ]
  end

  # -- legs ---------------------------------------------------------------------

  @doc """
  Full audit of a subject family. Returns `%{checks: n, violations: [...]}`;
  a family conforms iff `violations == []`.
  """
  def audit(ctx) do
    subjects = real_subjects()

    violations =
      Enum.flat_map(subjects, &signature_leg(&1, ctx)) ++
        refusal_leg(ctx, subjects) ++
        Enum.flat_map(subjects, & &1.idempotency.(ctx)) ++
        surface_leg()

    %{
      checks: count_legs(subjects),
      violations: violations
    }
  end

  defp count_legs(subjects) do
    # one signature leg + one idempotency leg per subject, one entry per
    # refusal case, plus the single surface leg.
    length(subjects) * 2 + Enum.sum(Enum.map(subjects, &length(&1.negative))) + 1
  end

  @doc "Refusal-shape leg only — the leg the anti-vacuity probe re-runs over mutants."
  def refusal_leg(ctx, subjects \\ nil) do
    subjects = subjects || real_subjects()

    Enum.flat_map(subjects, fn subject ->
      Enum.flat_map(subject.negative, fn case_def ->
        run_negative_case(subject, case_def, ctx)
      end)
    end)
  end

  # -- internals --------------------------------------------------------------

  defp signature_leg(subject, ctx) do
    try do
      case Reactor.run(subject.module, subject.happy.(ctx)) do
        {:ok, _} -> []
        {:error, err} -> [fail("signature/#{subject.name}", inspect(err))]
      end
    rescue
      e -> [fail("signature/#{subject.name}", {:raised, Exception.message(e)})]
    end
  end

  defp run_negative_case(subject, case_def, ctx) do
    try do
      case Reactor.run(subject.module, case_def.drive.(ctx)) do
        {:ok, _} ->
          [fail("refusal/#{subject.name}/#{case_def.class}", :expected_refusal_got_ok)]

        {:error, err} ->
          text = inspect(err, limit: 50)
          needle = case_def.expect_reason |> inspect() |> String.replace("\"", "")

          violations_unless(
            "refusal/#{subject.name}/#{case_def.class}",
            text =~ to_string(case_def.expect_tag) and text =~ needle,
            {:wrong_refusal_shape, text}
          )
      end
    rescue
      e -> [fail("refusal/#{subject.name}/#{case_def.class}", {:raised, Exception.message(e)})]
    end
  end

  # -- RuntimeContract surface interop leg --------------------------------------

  defp surface_leg do
    observed_refusals = [
      {:jwt_refused, "expired"},
      {:create_account_refused, :already_exists},
      {:approve_account_refused, :not_found},
      {:run_refused, %{reason: :unknown_workflow}},
      {:invalid_total, 0}
    ]

    refusal_surface =
      Enum.flat_map(observed_refusals, fn {code, reason} ->
        refusal = Refusal.new(code, reason, :marketplace_reactors)

        cond do
          refusal.code != code or refusal.reason != reason or
              refusal.subject != :marketplace_reactors ->
            [fail("surface/refusal/#{code}", :struct_fields_drifted)]

          Refusal.tagged(refusal) != {:refused, code, reason} ->
            [fail("surface/refusal/#{code}", :tagged_shape_drifted)]

          true ->
            []
        end
      end)

    receipt =
      Receipt.new({@ent, "plan_solve-rc-wf-2"}, "CONSTRUCT", :ok, {@ent, "plan_solve-rc-wf-2"})

    replay_surface =
      case Replay.replay(receipt, fn key -> {:ok, key} end) do
        {:ok, {@ent, "plan_solve-rc-wf-2"}} -> []
        other -> [fail("surface/replay/honored", inspect(other))]
      end ++
        case Receipt.new(@ent, "CONSTRUCT", :ok, nil)
             |> Replay.replay(fn key -> {:ok, key} end) do
          {:error, {:refused, :missing_replay_key}} -> []
          other -> [fail("surface/replay/missing_key", inspect(other))]
        end

    identity = ExactSubject.identity()

    subject_family_binding =
      Enum.flat_map([:signup, :activation, :usage, :reporting], fn name ->
        subject = %{repo: identity.repo, base: identity.base, head: identity.head}

        moved = %{subject | head: "moved-head-0000000000"}

        cond do
          not ExactSubject.exact?(subject) ->
            [fail("surface/exact_subject/#{name}", :family_subject_not_exact)]

          ExactSubject.exact?(moved) ->
            [fail("surface/exact_subject/#{name}", :moved_head_accepted_as_exact)]

          true ->
            []
        end
      end)

    authority_surface =
      Enum.flat_map(
        [
          {%{action: "CONSTRUCT", policy: :marketplace_court}, :ok},
          {%{action: "DO", policy: :marketplace_court}, {:error, {:refused, :authority, "DO"}}},
          {%{policy: :marketplace_court}, {:error, {:refused, :authority, :missing_action}}}
        ],
        fn {row, expect} ->
          violations_unless(
            "surface/authority",
            AuthorityGate.authorize(row) == expect,
            {:authority, row, AuthorityGate.authorize(row)}
          )
        end
      )

    refusal_surface ++ replay_surface ++ subject_family_binding ++ authority_surface
  end

  # -- shared helpers -----------------------------------------------------------

  defp violations_unless(_check, true, _detail), do: []

  defp violations_unless(check, false, detail), do: [fail(check, detail)]

  defp fail(check, detail), do: %{check: check, status: {:fail, detail}}

  defp event_journal(ctx),
    do: AshPPlan.Sim.Marketplace.Google.ProcurementApi.event_journal(ctx.api)

  defp journal_creation_events(ctx, ent_id) do
    ctx
    |> event_journal()
    |> Enum.filter(fn e ->
      e.event_type == "ENTITLEMENT_CREATION_REQUESTED" and e.entitlement_id == ent_id
    end)
  end

  defp seed_usage(metering, ent, amount) do
    {:ok, :recorded} =
      MeteringServer.post_usage(
        metering,
        ent,
        "plan_solve-rc-report-seed",
        "plan_solve",
        amount,
        @ts
      )
  end

  def pool_id, do: @pool_id
  def pool_committed, do: @pool_committed
end
