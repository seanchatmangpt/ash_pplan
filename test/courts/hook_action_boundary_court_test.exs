defmodule AshPPlan.Courts.HookActionBoundaryCourtTest do
  @moduledoc """
  Real-Ash-boundary court for `AshPPlan.Action.EvaluateHook` (the P1-12 seam):
  generic actions on a real ETS resource run through `Ash.ActionInput.for_action` +
  `Ash.run_action/2`, exactly like the `Action.Run` courts. Positive gates are
  paired with Red Witnesses; verdict-level refusals surface as data, contract
  violations as the typed `Refusal`. No mocks, no sleeps.
  """

  use ExUnit.Case, async: false

  alias AshPPlan.Action.EvaluateHook
  alias AshPPlan.Action.EvaluateHook.Refusal
  alias AshPPlan.Hooks.PccfV2Gate

  defmodule HookBoundaryDomain do
    @moduledoc false
    use Ash.Domain, validate_config_inclusion?: false

    resources do
      resource AshPPlan.Courts.HookActionBoundaryCourtTest.HookBoundaryResource
    end
  end

  defmodule HookBoundaryResource do
    @moduledoc false
    use Ash.Resource,
      domain: AshPPlan.Courts.HookActionBoundaryCourtTest.HookBoundaryDomain,
      data_layer: Ash.DataLayer.Ets,
      authorizers: [Ash.Policy.Authorizer]

    @hook_id "urn:uuid:7d0c6f0e-0000-4000-8000-000000000001"
    @blocked_id "urn:uuid:7d0c6f0e-0000-4000-8000-000000000002"
    @replay_id "urn:uuid:7d0c6f0e-0000-4000-8000-000000000003"
    @badlist_id "urn:uuid:7d0c6f0e-0000-4000-8000-000000000004"
    @nomft_id "urn:uuid:7d0c6f0e-0000-4000-8000-000000000005"

    ets do
      private? true
    end

    policies do
      policy always() do
        authorize_if actor_attribute_equals(:role, :hook_operator)
      end
    end

    attributes do
      uuid_primary_key :id
    end

    actions do
      defaults [:read]

      action :evaluate_hook, :map do
        argument :hook_id, :string, allow_nil?: false
        argument :candidate, :term

        run {AshPPlan.Action.EvaluateHook,
             hooks: %{
               @hook_id => %{
                 id: @hook_id,
                 iri: "urn:oid:1.3.6.1.4.1.0.20.40.10",
                 tier: :ring0,
                 engines: ["SHACL-AllConform", "ASK"],
                 mode: :repair,
                 inputs: [:g_tbox, :g_charter, :g_design, :g_verdict],
                 ticks: 8
               }
             },
             last_epoch: 0}
      end

      action :evaluate_hook_blocked, :map do
        argument :hook_id, :string, allow_nil?: false
        argument :candidate, :term

        run {AshPPlan.Action.EvaluateHook,
             hooks: %{
               @blocked_id => %{
                 id: @blocked_id,
                 iri: "urn:oid:1.3.6.1.4.1.0.20.40.10",
                 tier: :ring0,
                 engines: ["SHACL-AllConform", "ASK"],
                 mode: :block,
                 inputs: [:g_tbox, :g_charter, :g_design, :g_verdict],
                 ticks: 8
               }
             },
             last_epoch: 0}
      end

      action :evaluate_hook_replay, :map do
        argument :hook_id, :string, allow_nil?: false
        argument :candidate, :term

        run {AshPPlan.Action.EvaluateHook,
             hooks: %{
               @replay_id => %{
                 id: @replay_id,
                 iri: "urn:oid:1.3.6.1.4.1.0.20.40.10",
                 tier: :ring0,
                 engines: ["SHACL-AllConform", "ASK"],
                 mode: :block,
                 inputs: [:g_tbox, :g_charter, :g_design, :g_verdict],
                 ticks: 8
               }
             },
             last_epoch: 5}
      end

      action :evaluate_hook_badlist, :map do
        argument :hook_id, :string, allow_nil?: false
        argument :candidate, :term

        run {AshPPlan.Action.EvaluateHook,
             hooks: %{
               @badlist_id => %{
                 id: @badlist_id,
                 iri: "urn:oid:1.3.6.1.4.1.0.20.40.10",
                 tier: :ring0,
                 engines: ["SHACL-AllConform", "ASK"],
                 mode: :repair,
                 inputs: [:g_tbox, :g_charter, :g_design, :g_verdict],
                 ticks: 9
               }
             },
             last_epoch: 0}
      end

      action :evaluate_hook_nomft, :map do
        argument :hook_id, :string, allow_nil?: false
        argument :candidate, :term

        run {AshPPlan.Action.EvaluateHook,
             hooks: %{
               @nomft_id => %{
                 id: @nomft_id,
                 iri: "urn:oid:1.3.6.1.4.1.0.20.40.10",
                 tier: :ring0,
                 engines: ["SHACL-AllConform", "ASK"],
                 mode: :repair,
                 inputs: [:g_tbox, :g_charter, :g_design, :g_verdict],
                 ticks: 8
               }
             },
             last_epoch: 0,
             manifest_path: "/nonexistent/hook_dispatch.toml"}
      end
    end
  end

  @hook_id "urn:uuid:7d0c6f0e-0000-4000-8000-000000000001"
  @blocked_hook_id "urn:uuid:7d0c6f0e-0000-4000-8000-000000000002"
  @hook_def %{
    id: @hook_id,
    iri: "urn:oid:1.3.6.1.4.1.0.20.40.10",
    tier: :ring0,
    engines: ["SHACL-AllConform", "ASK"],
    mode: :repair,
    inputs: [:g_tbox, :g_charter, :g_design, :g_verdict],
    ticks: 8
  }

  defp run(action, args, opts \\ []) do
    authorize? = Keyword.get(opts, :authorize?, true)
    actor = Keyword.get(opts, :actor, %{role: :hook_operator})

    AshPPlan.Courts.HookActionBoundaryCourtTest.HookBoundaryResource
    |> Ash.ActionInput.for_action(action, args, authorize?: authorize?, actor: actor)
    |> Ash.run_action()
  end

  defp refusal!({:error, error}) do
    assert [%Refusal{} = refusal] = error |> Ash.Error.to_error_class() |> Map.fetch!(:errors)
    refusal
  end

  defp receipt do
    {:ok, r} = PccfV2Gate.seal_phase0("seed", "deontic-header")
    r
  end

  # Receipt sealed over the (hook id, epoch, :admit) seed, as `Pipeline.evaluate/3` requires.
  defp bound_receipt(hook_id, epoch) when is_integer(epoch) and epoch >= 0 do
    {:ok, r} =
      PccfV2Gate.seal_phase0(
        AshPPlan.Hooks.Pipeline.verdict_seed(hook_id, epoch, :admit),
        "deontic-header"
      )

    r
  end

  defp bound_receipt(_hook_id, _epoch), do: receipt()

  defp candidate(overrides) do
    merged =
      Map.merge(
        %{
          epoch: 1,
          queue_bytes: 1024,
          ring0_verdict: :admit,
          profile: 0x0014,
          primitives: ["SHA-512", "ML-DSA-87"],
          delta: [{"urn:uuid:a", "urn:uuid:b", "urn:uuid:c"}]
        },
        overrides
      )

    Map.put_new_lazy(merged, :receipt, fn -> bound_receipt(@hook_id, merged.epoch) end)
  end

  # -- positive gates ----------------------------------------------------------

  describe "authorized Ash boundary: positive gates" do
    test "P-AB-01 repair-mode admit returns the bounded delta as construction" do
      assert {:ok, %{verdict: :admit, detail: %{delta: [_], mutated: true, epoch: 1}}} =
               run(:evaluate_hook, %{
                 hook_id: @hook_id,
                 candidate: candidate(%{})
               })
    end

    test "P-AB-02 block-mode verdict surfaces as data with zero delta and zero mutation" do
      assert {:ok, %{verdict: :refuse, detail: %{reason: :blocked_by_hook_mode} = d}} =
               run(:evaluate_hook_blocked, %{
                 hook_id: @blocked_hook_id,
                 candidate: candidate(%{receipt: bound_receipt(@blocked_hook_id, 1)})
               })

      refute Map.has_key?(d, :delta)
      refute Map.has_key?(d, :mutated)
    end

    test "P-AB-03 unified dispatch envelope surfaces through EvaluateHook across :admit, :partial, and Ring 0 :refuse" do
      triples = [{"urn:uuid:a", "urn:uuid:b", "urn:uuid:c"}]
      repair_out = %{mode: :repair, delta: triples, mutated: true}

      assert {:ok,
              %{
                verdict: :admit,
                detail: %{
                  hook: @hook_id,
                  epoch: 1,
                  mode: :repair,
                  delta: ^triples,
                  mutated: true,
                  enforcement: ^repair_out
                }
              }} =
               run(:evaluate_hook, %{
                 hook_id: @hook_id,
                 candidate: candidate(%{})
               })

      annotate_hook = %{@hook_def | mode: :annotate}
      annotate_out = %{mode: :annotate, delta: [], mutated: false, annotations: [:warn]}

      assert {:ok,
              %{
                verdict: :partial,
                detail: %{
                  hook: @hook_id,
                  epoch: 1,
                  mode: :annotate,
                  delta: [],
                  mutated: false,
                  annotations: [:warn],
                  enforcement: ^annotate_out
                }
              }} =
               EvaluateHook.run(
                 %{
                   arguments: %{
                     hook_id: @hook_id,
                     candidate:
                       candidate(%{ring0_verdict: :partial, enforcement: [violation: :warn]})
                   }
                 },
                 [hooks: %{@hook_id => annotate_hook}, last_epoch: 0],
                 %{}
               )

      block_hook = %{@hook_def | mode: :block}
      block_out = %{mode: :block, delta: [], mutated: false}

      assert {:ok,
              %{
                verdict: :refuse,
                detail:
                  %{
                    hook: @hook_id,
                    epoch: 1,
                    mode: :block,
                    delta: [],
                    mutated: false,
                    enforcement: ^block_out
                  } = refuse_detail
              }} =
               EvaluateHook.run(
                 %{
                   arguments: %{
                     hook_id: @hook_id,
                     candidate: candidate(%{ring0_verdict: :refuse})
                   }
                 },
                 [hooks: %{@hook_id => block_hook}, last_epoch: 0],
                 %{}
               )

      refute Map.has_key?(refuse_detail, :code)
    end
  end

  # -- Red Witnesses ------------------------------------------------------------

  describe "authorized Ash boundary: Red Witnesses" do
    test "RW-AB-01 foreign hook_id refuses :hook_not_allowed" do
      assert %Refusal{reason: :hook_not_allowed, details: %{hook_id: "urn:uuid:attacker"}} =
               refusal!(
                 run(:evaluate_hook, %{
                   hook_id: "urn:uuid:attacker",
                   candidate: candidate(%{})
                 })
               )
    end

    test "RW-AB-02 invalid allowlisted hook refuses :invalid_hook_definition with 0xE20D" do
      assert %Refusal{reason: :invalid_hook_definition, details: %{reason: 0xE20D}} =
               refusal!(
                 run(:evaluate_hook_badlist, %{
                   hook_id: "urn:uuid:7d0c6f0e-0000-4000-8000-000000000004",
                   candidate: candidate(%{})
                 })
               )
    end

    test "RW-AB-03 stale epoch refuses 0xE201 as verdict data with zero delta" do
      assert {:ok, %{verdict: :refuse, detail: %{code: 0xE201} = d}} =
               run(:evaluate_hook_replay, %{
                 hook_id: "urn:uuid:7d0c6f0e-0000-4000-8000-000000000003",
                 candidate: candidate(%{epoch: 5})
               })

      refute Map.has_key?(d, :delta)
    end

    test "RW-AB-04 caller-supplied :hook argument refused on direct invocation" do
      args = %{
        hook: %{@hook_def | id: "urn:uuid:attacker"},
        hook_id: @hook_id,
        candidate: candidate(%{})
      }

      assert %Refusal{reason: :hook_argument_refused} =
               refusal!(
                 EvaluateHook.run(
                   %{arguments: args},
                   [hooks: %{@hook_id => @hook_def}, last_epoch: 0],
                   %{}
                 )
               )
    end

    test "RW-AB-05 caller-supplied :verify_manifest argument refused on direct invocation" do
      args = %{
        verify_manifest: false,
        hook_id: @hook_id,
        candidate: candidate(%{})
      }

      assert %Refusal{reason: :verify_manifest_argument_refused} =
               refusal!(
                 EvaluateHook.run(
                   %{arguments: args},
                   [hooks: %{@hook_id => @hook_def}, last_epoch: 0],
                   %{}
                 )
               )
    end

    test "RW-AB-06 missing required option refuses :invalid_action_options" do
      assert %Refusal{reason: :invalid_action_options, details: %{option: :last_epoch}} =
               refusal!(
                 EvaluateHook.run(
                   %{arguments: %{hook_id: @hook_id, candidate: candidate(%{})}},
                   [hooks: %{@hook_id => @hook_def}],
                   %{}
                 )
               )

      assert %Refusal{reason: :invalid_action_options, details: %{option: :hooks}} =
               refusal!(
                 EvaluateHook.run(
                   %{arguments: %{hook_id: @hook_id, candidate: candidate(%{})}},
                   [],
                   %{}
                 )
               )
    end

    test "RW-AB-07 malformed direct invocation refuses typed, never raises" do
      assert %Refusal{reason: :invalid_action_invocation} =
               refusal!(EvaluateHook.run("not a map", [], %{}))

      assert %Refusal{reason: :invalid_action_invocation} =
               refusal!(EvaluateHook.run(%{arguments: %{}}, :not_a_list, %{}))
    end

    test "RW-AB-08 manifest drift through the boundary refuses 0xE811 as verdict data" do
      assert {:ok, %{verdict: :refuse, detail: %{code: 0xE811}}} =
               run(:evaluate_hook_nomft, %{
                 hook_id: "urn:uuid:7d0c6f0e-0000-4000-8000-000000000005",
                 candidate: candidate(%{})
               })
    end

    test "RW-AB-09 unauthorized actor or missing actor is refused with Ash.Error.Forbidden" do
      args = %{hook_id: @hook_id, candidate: candidate(%{})}

      assert {:error, %Ash.Error.Forbidden{}} =
               run(:evaluate_hook, args, authorize?: true, actor: %{role: :viewer})

      assert {:error, %Ash.Error.Forbidden{}} =
               run(:evaluate_hook, args, authorize?: true, actor: nil)
    end

    test "RW-AB-10 verify_manifest: false in action options refuses :manifest_verification_required" do
      args = %{hook_id: @hook_id, candidate: candidate(%{})}

      assert {:ok, %{verdict: :admit, detail: %{epoch: 1}}} =
               EvaluateHook.run(
                 %{arguments: args},
                 [hooks: %{@hook_id => @hook_def}, last_epoch: 0, verify_manifest: true],
                 %{}
               )

      for bad_verify <- [false, nil, :skip] do
        assert %Refusal{
                 reason: :manifest_verification_required,
                 details: %{option: :verify_manifest}
               } =
                 refusal!(
                   EvaluateHook.run(
                     %{arguments: args},
                     [
                       hooks: %{@hook_id => @hook_def},
                       last_epoch: 0,
                       verify_manifest: bad_verify
                     ],
                     %{}
                   )
                 )
      end
    end

    test "RW-AB-11 nil manifest opts admit; non-map candidate refuses typed" do
      assert {:ok, %{verdict: :admit, detail: %{delta: [_], mutated: true, epoch: 1}}} =
               EvaluateHook.run(
                 %{arguments: %{hook_id: @hook_id, candidate: candidate(%{})}},
                 [
                   hooks: %{@hook_id => @hook_def},
                   last_epoch: 0,
                   manifest_path: nil,
                   root: nil
                 ],
                 %{}
               )

      assert %Refusal{
               reason: :invalid_action_arguments,
               details: %{argument: :candidate}
             } =
               refusal!(
                 EvaluateHook.run(
                   %{arguments: %{hook_id: @hook_id, candidate: "not-a-map"}},
                   [hooks: %{@hook_id => @hook_def}, last_epoch: 0],
                   %{}
                 )
               )
    end

    test "RW-AB-12 unified dispatch boundary refusals surface as verdict data without :delta, :mutated, or :enforcement" do
      for verdict <- [:partial, :refuse] do
        assert {:ok,
                %{
                  verdict: :refuse,
                  detail: %{enforcement_error: :repair_requires_admit} = d
                }} =
                 run(:evaluate_hook, %{
                   hook_id: @hook_id,
                   candidate: candidate(%{ring0_verdict: verdict})
                 })

        assert d.hook == @hook_id
        assert d.epoch == 1

        for forbidden <- [:delta, :mutated, :enforcement, :mode, :code] do
          refute Map.has_key?(d, forbidden)
        end
      end

      assert {:ok,
              %{
                verdict: :refuse,
                detail: %{enforcement_error: :missing_delta} = d_missing
              }} =
               run(:evaluate_hook, %{
                 hook_id: @hook_id,
                 candidate: Map.delete(candidate(%{}), :delta)
               })

      assert d_missing.hook == @hook_id
      assert d_missing.epoch == 1

      for forbidden <- [:delta, :mutated, :enforcement, :mode, :code] do
        refute Map.has_key?(d_missing, forbidden)
      end
    end
  end
end
