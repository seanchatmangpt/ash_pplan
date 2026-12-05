defmodule AshPPlan.StateMirrorTest do
  use ExUnit.Case, async: true

  alias AshPPlan.StateMirror

  describe "OTP :gen_statem 4-tuple lifecycle" do
    test "starts a real :gen_statem process per participant with initial 4-tuple (O*, T, Δ, π(Δ))" do
      {:ok, pid} =
        StateMirror.start_link(
          participant_id: "participant-alpha",
          initial_o_star: %{role: "planner", step: 0}
        )

      on_exit(fn -> if Process.alive?(pid), do: StateMirror.stop(pid) end)

      # Verify it is a real OTP :gen_statem process via :sys.get_state/1
      {state, _data} = :sys.get_state(pid)
      assert state == :active

      assert {o_star, t, delta, pi_delta} = StateMirror.state_tuple(pid)
      assert o_star == %{role: "planner", step: 0}
      assert t == []
      assert delta == %{}
      assert pi_delta == %{}

      status = StateMirror.status(pid)
      assert status.participant_id == "participant-alpha"
      assert status.state == :active
      assert status.seq == 0
      assert is_binary(status.head_digest)
    end

    test "refuses invalid participant_id on start" do
      Process.flag(:trap_exit, true)
      assert {:error, {:invalid_participant_id, ""}} = StateMirror.start_link(participant_id: "")
      assert {:error, {:invalid_participant_id, nil}} = StateMirror.start_link([])
    end
  end

  describe "atomic delta projection" do
    test "updates O*, appends hash-chained T, records Δ and π(Δ) atomically" do
      projector = fn delta, o_star, participant_id ->
        {:ok,
         %{
           who: participant_id,
           keys: delta |> Map.keys() |> Enum.sort(),
           total_keys: map_size(o_star)
         }}
      end

      {:ok, pid} =
        StateMirror.start_link(
          participant_id: "participant-beta",
          projector: projector
        )

      on_exit(fn -> if Process.alive?(pid), do: StateMirror.stop(pid) end)

      {:ok, res1} = StateMirror.apply_delta(pid, %{a: 1, b: 2})
      assert res1.seq == 1
      {o1, t1, d1, pi1} = res1.tuple
      assert o1 == %{a: 1, b: 2}
      assert length(t1) == 1
      assert d1 == %{a: 1, b: 2}
      assert pi1 == %{who: "participant-beta", keys: [:a, :b], total_keys: 2}

      {:ok, res2} = StateMirror.apply_delta(pid, %{b: 20, c: 30})
      assert res2.seq == 2
      {o2, t2, d2, pi2} = res2.tuple
      assert o2 == %{a: 1, b: 20, c: 30}
      assert length(t2) == 2
      assert d2 == %{b: 20, c: 30}
      assert pi2 == %{who: "participant-beta", keys: [:b, :c], total_keys: 3}

      # Hash chain links entry 2 to entry 1
      [e1, e2] = t2
      assert e2.prev_digest == e1.digest
      assert e2.digest == res2.digest
    end

    test "rolls back atomically when projector returns {:error, reason}" do
      projector = fn
        %{trigger_fail: true}, _o_star -> {:error, :projection_rejected}
        delta, _o_star -> {:ok, %{ok_keys: Map.keys(delta)}}
      end

      {:ok, pid} =
        StateMirror.start_link(
          participant_id: "participant-atomic",
          initial_o_star: %{safe: true},
          projector: projector
        )

      on_exit(fn -> if Process.alive?(pid), do: StateMirror.stop(pid) end)

      before_tuple = StateMirror.state_tuple(pid)

      assert {:error, :projection_rejected} =
               StateMirror.apply_delta(pid, %{trigger_fail: true, leaked: "nope"})

      # 4-tuple is completely unchanged
      assert StateMirror.state_tuple(pid) == before_tuple
      assert StateMirror.status(pid).seq == 0
    end
  end

  describe "policy-sanitized O* updates" do
    test "declarative policy denies forbidden keys and redacts sensitive keys" do
      policy = %{
        deny_keys: [:raw_secret, :admin_override],
        redact_keys: [:api_token],
        redacted_value: "[REDACTED]"
      }

      {:ok, pid} =
        StateMirror.start_link(
          participant_id: "participant-policy",
          policy: policy
        )

      on_exit(fn -> if Process.alive?(pid), do: StateMirror.stop(pid) end)

      assert {:error, {:policy_denied_keys, [:raw_secret]}} =
               StateMirror.apply_delta(pid, %{raw_secret: "xyz", ok: 1})

      # Refused update did not mutate O* or T
      assert {%{}, [], %{}, %{}} = StateMirror.state_tuple(pid)

      assert {:ok, %{tuple: {o_star, _t, delta, _pi}}} =
               StateMirror.apply_delta(pid, %{api_token: "tok_live_123", status: "ready"})

      assert o_star == %{api_token: "[REDACTED]", status: "ready"}
      assert delta == %{api_token: "[REDACTED]", status: "ready"}
    end

    test "custom policy function can sanitize or refuse deltas" do
      policy_fn = fn _o_star, delta, _participant_id ->
        if Map.get(delta, :score, 0) < 0 do
          {:error, :negative_score_refused}
        else
          {:ok, Map.drop(delta, [:transient_debug])}
        end
      end

      {:ok, pid} =
        StateMirror.start_link(
          participant_id: "participant-fn-policy",
          policy: policy_fn
        )

      on_exit(fn -> if Process.alive?(pid), do: StateMirror.stop(pid) end)

      assert {:error, :negative_score_refused} = StateMirror.apply_delta(pid, %{score: -5})

      assert {:ok, %{tuple: {o_star, _, _, _}}} =
               StateMirror.apply_delta(pid, %{score: 42, transient_debug: "drop-me"})

      assert o_star == %{score: 42}
    end
  end

  describe "park, resume, and seal lifecycle transitions" do
    test "parks awaiting signal, refuses deltas while parked, resumes on exact signal, seals permanently" do
      {:ok, pid} = StateMirror.start_link(participant_id: "participant-life")
      on_exit(fn -> if Process.alive?(pid), do: StateMirror.stop(pid) end)

      assert {:ok, %{state: :parked, parked_on: "step_up"}} = StateMirror.park(pid, "step_up")
      assert {:error, {:invalid_state, :parked}} = StateMirror.apply_delta(pid, %{x: 1})

      assert {:error, {:unexpected_signal, expected: "step_up", got: "wrong"}} =
               StateMirror.resume(pid, "wrong", %{})

      assert {:ok, %{state: :active, resumed_by: "step_up"}} =
               StateMirror.resume(pid, "step_up", %{approved: true})

      assert {:ok, _} = StateMirror.apply_delta(pid, %{x: 1})
      assert {:ok, %{state: :sealed}} = StateMirror.seal(pid)
      assert {:error, {:invalid_state, :sealed}} = StateMirror.apply_delta(pid, %{x: 2})
      assert {:error, {:invalid_state, :sealed}} = StateMirror.park(pid, "again")
      assert {:error, {:invalid_state, :sealed}} = StateMirror.seal(pid)
    end
  end

  describe "deterministic snapshot export" do
    test "two participants with identical history produce byte-identical JSON and digests regardless of key order" do
      {:ok, pid1} = StateMirror.start_link(participant_id: "participant-det")
      {:ok, pid2} = StateMirror.start_link(participant_id: "participant-det")

      on_exit(fn ->
        if Process.alive?(pid1), do: StateMirror.stop(pid1)
        if Process.alive?(pid2), do: StateMirror.stop(pid2)
      end)

      {:ok, _} = StateMirror.apply_delta(pid1, %{z: 3, a: 1, m: %{y: 2, x: 1}})
      {:ok, _} = StateMirror.apply_delta(pid2, %{a: 1, m: %{x: 1, y: 2}, z: 3})

      {:ok, exp1} = StateMirror.export_snapshot(pid1)
      {:ok, exp2} = StateMirror.export_snapshot(pid2)

      assert exp1.json == exp2.json
      assert exp1.digest == exp2.digest
      assert exp1.snapshot.schema == "ash_pplan.state_mirror.snapshot.v1"
      assert exp1.snapshot.seq == 1
    end
  end

  describe "invalid-delta refusal" do
    test "refuses non-map deltas without mutating 4-tuple, seq, or head_digest" do
      {:ok, pid} =
        StateMirror.start_link(
          participant_id: "participant-invalid-delta",
          initial_o_star: %{baseline: true}
        )

      on_exit(fn -> if Process.alive?(pid), do: StateMirror.stop(pid) end)

      before_tuple = StateMirror.state_tuple(pid)
      before_status = StateMirror.status(pid)

      for bad_delta <- [nil, [:a, 1], "not-a-map", 42, :atom_delta] do
        assert {:error, {:invalid_delta, :expected_map}} = StateMirror.apply_delta(pid, bad_delta)
      end

      assert StateMirror.state_tuple(pid) == before_tuple
      assert StateMirror.status(pid).seq == before_status.seq
      assert StateMirror.status(pid).head_digest == before_status.head_digest

      # Mirror remains healthy and accepts valid deltas afterward
      assert {:ok, %{seq: 1}} = StateMirror.apply_delta(pid, %{valid: :ok})
    end

    test "refuses disallowed keys under allow_keys policy without mutating state" do
      {:ok, pid} =
        StateMirror.start_link(
          participant_id: "participant-allow-keys",
          policy: %{allow_keys: [:step, :status]}
        )

      on_exit(fn -> if Process.alive?(pid), do: StateMirror.stop(pid) end)

      assert {:error, {:policy_disallowed_keys, [:extra, :forbidden]}} =
               StateMirror.apply_delta(pid, %{step: 1, extra: true, forbidden: "no"})

      assert {%{}, [], %{}, %{}} = StateMirror.state_tuple(pid)
      assert StateMirror.status(pid).seq == 0

      assert {:ok, %{seq: 1, tuple: {%{step: 1, status: "ok"}, _, _, _}}} =
               StateMirror.apply_delta(pid, %{step: 1, status: "ok"})
    end

    test "refuses malformed policy and projector return values atomically" do
      {:ok, policy_pid} =
        StateMirror.start_link(
          participant_id: "participant-bad-policy-ret",
          policy: fn
            _o_star, delta, _id when map_size(delta) == 0 -> {:ok, delta}
            _o_star, _delta, _id -> :unexpected_return
          end
        )

      on_exit(fn -> if Process.alive?(policy_pid), do: StateMirror.stop(policy_pid) end)

      assert {:error, {:invalid_policy_return, :unexpected_return}} =
               StateMirror.apply_delta(policy_pid, %{a: 1})

      assert {%{}, [], %{}, %{}} = StateMirror.state_tuple(policy_pid)

      {:ok, proj_pid} =
        StateMirror.start_link(
          participant_id: "participant-bad-proj-ret",
          projector: fn _delta, _o_star -> :not_a_tuple end
        )

      on_exit(fn -> if Process.alive?(proj_pid), do: StateMirror.stop(proj_pid) end)

      assert {:error, {:invalid_projector_return, :not_a_tuple}} =
               StateMirror.apply_delta(proj_pid, %{a: 1})

      assert {%{}, [], %{}, %{}} = StateMirror.state_tuple(proj_pid)
    end
  end

  describe "crash recovery" do
    test "supervisor restarts crashed :gen_statem mirror and restores active lifecycle" do
      name = :"state_mirror_crash_#{System.unique_integer([:positive])}"

      children = [
        {StateMirror,
         participant_id: "participant-crash-sup",
         name: {:local, name},
         initial_o_star: %{boot: :clean}}
      ]

      {:ok, sup} = Supervisor.start_link(children, strategy: :one_for_one)

      on_exit(fn ->
        try do
          if Process.alive?(sup), do: Supervisor.stop(sup)
        catch
          :exit, _ -> :ok
        end
      end)

      pid1 = Process.whereis(name)
      assert is_pid(pid1)
      assert {:ok, %{seq: 1}} = StateMirror.apply_delta(name, %{step: 1})

      ref = Process.monitor(pid1)
      Process.exit(pid1, :kill)
      assert_receive {:DOWN, ^ref, :process, ^pid1, :killed}, 1_000

      # Wait for supervisor to restart the child under the registered name
      assert {:ok, pid2} =
               await_until(fn ->
                 case Process.whereis(name) do
                   pid when is_pid(pid) and pid != pid1 -> {:ok, pid}
                   _ -> :retry
                 end
               end)

      assert is_pid(pid2)
      assert pid2 != pid1
      assert StateMirror.status(name).state == :active
      assert StateMirror.status(name).seq == 0
      assert {%{boot: :clean}, [], %{}, %{}} = StateMirror.state_tuple(name)

      # Recovered mirror accepts new deltas normally
      assert {:ok, %{seq: 1, tuple: {%{boot: :clean, recovered: true}, [_], _, _}}} =
               StateMirror.apply_delta(name, %{recovered: true})
    end

    test "transient child_spec does not restart mirror after clean stop" do
      name = :"state_mirror_clean_stop_#{System.unique_integer([:positive])}"

      children = [
        {StateMirror, participant_id: "participant-clean-stop", name: {:local, name}}
      ]

      {:ok, sup} = Supervisor.start_link(children, strategy: :one_for_one)

      on_exit(fn ->
        try do
          if Process.alive?(sup), do: Supervisor.stop(sup)
        catch
          :exit, _ -> :ok
        end
      end)

      pid = Process.whereis(name)
      ref = Process.monitor(pid)
      assert :ok = StateMirror.stop(pid)
      assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 1_000

      assert {:ok, :undefined} =
               await_until(fn ->
                 case Supervisor.which_children(sup) do
                   [{_, ^pid, :worker, [StateMirror]}] -> :retry
                   [{_, child_pid, :worker, [StateMirror]}] -> {:ok, child_pid}
                 end
               end)

      assert Process.whereis(name) == nil
    end

    test "recovers admitted O* from exported snapshot after an abnormal crash" do
      {:ok, pid1} =
        StateMirror.start_link(
          participant_id: "participant-snap-recover",
          initial_o_star: %{phase: "init"}
        )

      assert {:ok, _} = StateMirror.apply_delta(pid1, %{phase: "running", count: 3})
      {:ok, exported} = StateMirror.export_snapshot(pid1)

      Process.flag(:trap_exit, true)
      ref = Process.monitor(pid1)
      Process.exit(pid1, :kill)
      assert_receive {:DOWN, ^ref, :process, ^pid1, :killed}, 1_000
      assert_receive {:EXIT, ^pid1, :killed}, 1_000

      {:ok, pid2} =
        StateMirror.start_link(
          participant_id: exported.snapshot.participant_id,
          initial_o_star: exported.snapshot.o_star
        )

      on_exit(fn -> if Process.alive?(pid2), do: StateMirror.stop(pid2) end)

      assert {o_star, [], %{}, %{}} = StateMirror.state_tuple(pid2)
      assert o_star == %{phase: "running", count: 3}

      assert {:ok, %{seq: 1, tuple: {%{phase: "recovered", count: 3}, [entry], _, _}}} =
               StateMirror.apply_delta(pid2, %{phase: "recovered"})

      assert is_binary(entry.digest)
      assert is_binary(entry.prev_digest)
    end
  end

  describe "B = 1 isolation" do
    test "crashing one participant mirror under :one_for_one supervision has blast radius B = 1" do
      suffix = System.unique_integer([:positive])
      name_a = :"state_mirror_b1_a_#{suffix}"
      name_b = :"state_mirror_b1_b_#{suffix}"
      name_c = :"state_mirror_b1_c_#{suffix}"

      children = [
        {StateMirror,
         participant_id: "participant-b1-a", name: {:local, name_a}, initial_o_star: %{owner: "a"}},
        {StateMirror,
         participant_id: "participant-b1-b", name: {:local, name_b}, initial_o_star: %{owner: "b"}},
        {StateMirror,
         participant_id: "participant-b1-c", name: {:local, name_c}, initial_o_star: %{owner: "c"}}
      ]

      {:ok, sup} = Supervisor.start_link(children, strategy: :one_for_one)

      on_exit(fn ->
        try do
          if Process.alive?(sup), do: Supervisor.stop(sup)
        catch
          :exit, _ -> :ok
        end
      end)

      pid_a1 = Process.whereis(name_a)
      pid_b1 = Process.whereis(name_b)
      pid_c1 = Process.whereis(name_c)

      assert {:ok, _} = StateMirror.apply_delta(name_a, %{step: 1})
      assert {:ok, _} = StateMirror.apply_delta(name_b, %{step: 2, token: "b-intact"})
      assert {:ok, _} = StateMirror.apply_delta(name_c, %{step: 3})
      assert {:ok, %{state: :parked}} = StateMirror.park(name_c, "await_approval")

      tuple_b_before = StateMirror.state_tuple(name_b)
      status_b_before = StateMirror.status(name_b)
      tuple_c_before = StateMirror.state_tuple(name_c)
      status_c_before = StateMirror.status(name_c)

      # Kill participant A abnormally
      ref_a = Process.monitor(pid_a1)
      Process.exit(pid_a1, :kill)
      assert_receive {:DOWN, ^ref_a, :process, ^pid_a1, :killed}, 1_000

      # Wait for supervisor to restart participant A
      assert {:ok, pid_a2} =
               await_until(fn ->
                 case Process.whereis(name_a) do
                   pid when is_pid(pid) and pid != pid_a1 -> {:ok, pid}
                   _ -> :retry
                 end
               end)

      assert is_pid(pid_a2)
      assert pid_a2 != pid_a1

      # B = 1: sibling participants B and C kept their exact PIDs and full 4-tuple state
      assert Process.whereis(name_b) == pid_b1
      assert Process.whereis(name_c) == pid_c1
      assert StateMirror.state_tuple(name_b) == tuple_b_before
      assert StateMirror.status(name_b) == status_b_before
      assert StateMirror.state_tuple(name_c) == tuple_c_before
      assert StateMirror.status(name_c) == status_c_before

      # Sibling B continues mutating normally; sibling C resumes normally
      assert {:ok, %{seq: 2}} = StateMirror.apply_delta(name_b, %{after_crash: true})
      assert {:ok, %{state: :active}} = StateMirror.resume(name_c, "await_approval", %{})
    end

    test "mutations, policy refusals, parking, and sealing on one participant do not affect another" do
      {:ok, pid_a} =
        StateMirror.start_link(
          participant_id: "participant-iso-a",
          initial_o_star: %{tenant: "alpha"},
          policy: %{deny_keys: [:forbidden]}
        )

      {:ok, pid_b} =
        StateMirror.start_link(
          participant_id: "participant-iso-b",
          initial_o_star: %{tenant: "beta"}
        )

      on_exit(fn ->
        if Process.alive?(pid_a), do: StateMirror.stop(pid_a)
        if Process.alive?(pid_b), do: StateMirror.stop(pid_b)
      end)

      b_tuple_initial = StateMirror.state_tuple(pid_b)
      b_status_initial = StateMirror.status(pid_b)

      # Mutate, refuse, park, and seal participant A
      assert {:ok, _} = StateMirror.apply_delta(pid_a, %{secret: "a-only"})

      assert {:error, {:policy_denied_keys, [:forbidden]}} =
               StateMirror.apply_delta(pid_a, %{forbidden: true})

      assert {:ok, %{state: :parked}} = StateMirror.park(pid_a, "gate")
      assert {:ok, %{state: :sealed}} = StateMirror.seal(pid_a)

      # Participant B is completely untouched
      assert StateMirror.state_tuple(pid_b) == b_tuple_initial
      assert StateMirror.status(pid_b) == b_status_initial

      assert {:ok, %{seq: 1, tuple: {%{tenant: "beta", ok: true}, [_], _, _}}} =
               StateMirror.apply_delta(pid_b, %{ok: true})
    end
  end

  defp await_until(fun, timeout_ms \\ 1_000) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    do_await_until(fun, deadline)
  end

  defp do_await_until(fun, deadline) do
    case fun.() do
      {:ok, value} ->
        {:ok, value}

      :retry ->
        if System.monotonic_time(:millisecond) >= deadline do
          {:error, :timeout}
        else
          :erlang.yield()
          do_await_until(fun, deadline)
        end
    end
  end
end
