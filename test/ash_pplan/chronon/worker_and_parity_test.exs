defmodule AshPPlan.Chronon.WorkerAndParityTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias AshPPlan.Chronon.Parity
  alias AshPPlan.Chronon.Worker

  @doc false
  def mfa_compensate(parent, tag, args) do
    send(parent, {:mfa_compensated, tag, args})
    :ok
  end

  defp unique_lease(prefix) do
    "#{prefix}-#{System.unique_integer([:positive])}"
  end

  defp start_worker!(lease_id) do
    start_supervised!(%{
      id: {Worker, lease_id},
      start: {Worker, :start_link, [[lease_id: lease_id]]}
    })
  end

  defp wait_for_state(pid, expected, attempts \\ 200)

  defp wait_for_state(pid, expected, attempts) when attempts > 0 do
    case Worker.state_snapshot(pid) do
      %{state: ^expected} = snap ->
        snap

      _other ->
        Process.sleep(5)
        wait_for_state(pid, expected, attempts - 1)
    end
  end

  defp wait_for_state(pid, expected, 0) do
    flunk(
      "expected worker state #{inspect(expected)}, got #{inspect(Worker.state_snapshot(pid))}"
    )
  end

  # The gate's strict required-inputs contract refuses missing keys with 0xE101; commit
  # proposals must carry the full admissible input set (mirrors the planlaw court's
  # full_admissible_proposal/1 fixture).
  defp full_proposal(overrides) do
    Map.merge(
      %{
        source_plane: :heuristic,
        requests_upward_commit: false,
        earl_outcome: :passed,
        algorithms: ["sha512", "ml_dsa_87"],
        crypto_profile_oid: "urn:oid:1.3.6.1.4.1.0.20.1",
        crypto_profiles: ["urn:oid:1.3.6.1.4.1.0.20.1"],
        lms_software_key: false,
        triples: [],
        dcat_enabled: false,
        debit_minor_units: 0,
        credit_minor_units: 0,
        custodian_kind: :external_bank,
        contains_g_vault_triples: false,
        odrl_delegation_active: true,
        odrl_sort_valid: true,
        lease_epoch: 1,
        art14: %{
          behavioral_profiling_attrs: [],
          in_sleep_interval: false,
          in_meal_interval: false,
          decisions_in_2h: 3,
          max_decisions_per_2h: 12
        },
        force_coerce_partial: false
      },
      overrides
    )
  end

  describe "AshPPlan.Chronon.Worker" do
    test ":ready_next_segment round-trip accepts a subsequent segment after timeout" do
      pid = start_worker!(unique_lease("chronon-ready"))
      noop_comp = fn _args -> :ok end

      seg1 =
        full_proposal(%{segment_name: :seg_1, compensator: noop_comp, compensator_args: %{n: 1}})
      wake_soon = System.monotonic_time(:millisecond) + 10

      assert {:ok, %{receipt: %{receipt_kind: "FORWARD"}}} =
               Worker.commit_segment_and_wait(pid, seg1, wake_soon)

      assert %{state: :ready_next_segment, committed_count: 1} =
               wait_for_state(pid, :ready_next_segment)

      seg2 =
        full_proposal(%{segment_name: :seg_2, compensator: noop_comp, compensator_args: %{n: 2}})
      wake_later = System.monotonic_time(:millisecond) + 60_000

      assert {:ok, %{receipt: %{receipt_kind: "FORWARD"}}} =
               Worker.commit_segment_and_wait(pid, seg2, wake_later)

      assert %{state: :waiting_tau, committed_count: 2} = Worker.state_snapshot(pid)
    end

    test ":already_compensated refuses new segments and ignores repeated aborts" do
      parent = self()
      pid = start_worker!(unique_lease("chronon-idem"))
      wake_abs_ms = System.monotonic_time(:millisecond) + 60_000

      proposal =
        full_proposal(%{
          segment_name: :seg_ok,
          compensator: fn args ->
            send(parent, {:compensated, args})
            :ok
          end,
          compensator_args: %{id: 1}
        })

      assert {:ok, %{receipt: %{receipt_kind: "FORWARD", envelope_digest_ni: forward_uri}}} =
               Worker.commit_segment_and_wait(pid, proposal, wake_abs_ms)

      prio = Worker.priority_alias(pid)
      assert :ok = Worker.abort_high_priority(prio, :test_abort)

      assert %{
               state: :compensated,
               committed_count: 0,
               last_refusal: :test_abort,
               compensation_receipts: [receipt]
             } = Worker.state_snapshot(pid)

      assert_receive {:compensated, %{id: 1}}
      assert receipt.receipt_kind == "COMPENSATED"
      assert receipt.compensates_receipt_uri == forward_uri
      assert receipt.triggering_refusal_code == "test_abort"
      assert receipt.append_only == true

      assert {:error, :already_compensated} =
               Worker.commit_segment_and_wait(pid, proposal, wake_abs_ms)

      assert :ok = Worker.abort_high_priority(prio, :second_abort)

      assert %{
               state: :compensated,
               committed_count: 0,
               last_refusal: :test_abort,
               compensation_receipts: [^receipt]
             } = Worker.state_snapshot(pid)

      refute_receive {:compensated, _}
    end

    test ":escalation_required refuses subsequent commit_segment_and_wait/3" do
      lease_id = unique_lease("chronon-esc")
      pid = start_worker!(lease_id)
      wake_abs_ms = System.monotonic_time(:millisecond) + 60_000

      proposal =
        full_proposal(%{
          segment_name: :seg_fail,
          compensator: fn _args -> {:error, :boom} end,
          compensator_args: %{}
        })

      assert {:ok, %{receipt: %{receipt_kind: "FORWARD", envelope_digest_ni: forward_uri}}} =
               Worker.commit_segment_and_wait(pid, proposal, wake_abs_ms)

      prio = Worker.priority_alias(pid)

      log =
        capture_log(fn ->
          assert :ok = Worker.abort_high_priority(prio, :abort_on_fail)

          assert %{
                   state: :escalation_required,
                   committed_count: 1,
                   last_refusal: :abort_on_fail,
                   compensation_receipts: [receipt]
                 } = Worker.state_snapshot(pid)

          assert receipt.receipt_kind == "ALGEDONIC_ESCALATION"
          assert receipt.compensates_receipt_uri == forward_uri
          assert receipt.triggering_refusal_code == "abort_on_fail"
        end)

      assert log =~ "AshPPlan.Chronon.Worker compensator returned unexpected result"
      assert log =~ lease_id

      assert {:error, :escalation_required} =
               Worker.commit_segment_and_wait(pid, proposal, wake_abs_ms)
    end

    test "invokes MFA compensator with appended compensator_args on high-priority abort" do
      pid = start_worker!(unique_lease("chronon-mfa"))
      wake_abs_ms = System.monotonic_time(:millisecond) + 60_000

      proposal =
        full_proposal(%{
          segment_name: :seg_mfa,
          compensator: {__MODULE__, :mfa_compensate, [self(), :seg_mfa_tag]},
          compensator_args: %{step: 42}
        })

      assert {:ok, %{receipt: %{receipt_kind: "FORWARD", envelope_digest_ni: forward_uri}}} =
               Worker.commit_segment_and_wait(pid, proposal, wake_abs_ms)

      prio = Worker.priority_alias(pid)
      assert :ok = Worker.abort_high_priority(prio, :mfa_abort)

      assert %{
               state: :compensated,
               committed_count: 0,
               compensation_receipts: [receipt]
             } = Worker.state_snapshot(pid)

      assert_receive {:mfa_compensated, :seg_mfa_tag, %{step: 42}}
      assert receipt.receipt_kind == "COMPENSATED"
      assert receipt.compensates_receipt_uri == forward_uri
      assert receipt.triggering_refusal_code == "mfa_abort"
      assert receipt.meta == %{segment: :seg_mfa}
    end

    test "logs raising compensator and records :algedonic_escalation receipt" do
      lease_id = unique_lease("chronon-raise")
      pid = start_worker!(lease_id)
      wake_abs_ms = System.monotonic_time(:millisecond) + 60_000

      proposal =
        full_proposal(%{
          segment_name: :seg_raise,
          compensator: fn _args -> raise "compensator-boom" end,
          compensator_args: %{}
        })

      assert {:ok, %{receipt: %{receipt_kind: "FORWARD", envelope_digest_ni: forward_uri}}} =
               Worker.commit_segment_and_wait(pid, proposal, wake_abs_ms)

      prio = Worker.priority_alias(pid)

      log =
        capture_log(fn ->
          assert :ok = Worker.abort_high_priority(prio, :raise_abort)

          assert %{
                   state: :escalation_required,
                   committed_count: 1,
                   last_refusal: :raise_abort,
                   compensation_receipts: [receipt]
                 } = Worker.state_snapshot(pid)

          assert receipt.receipt_kind == "ALGEDONIC_ESCALATION"
          assert receipt.compensates_receipt_uri == forward_uri
          assert receipt.triggering_refusal_code == "raise_abort"
          assert receipt.meta == %{segment: :seg_raise}
          assert receipt.append_only == true
        end)

      assert log =~ "AshPPlan.Chronon.Worker compensator raised"
      assert log =~ lease_id
      assert log =~ "compensator-boom"
    end
  end

  describe "AshPPlan.Chronon.Parity.sweep_10m/1" do
    test "raises ArgumentError for invalid :timeout values" do
      for bad <- [:infinity, 0, -1, "bad"] do
        expected =
          "AshPPlan.Chronon.Parity.sweep_10m :timeout must be a positive integer (ms), got: #{inspect(bad)}"

        assert_raise ArgumentError, expected, fn ->
          Parity.sweep_10m(timeout: bad)
        end
      end
    end
  end
end
