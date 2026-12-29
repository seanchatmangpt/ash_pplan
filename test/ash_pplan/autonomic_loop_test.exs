defmodule AshPPlan.AutonomicLoopTest do
  use ExUnit.Case, async: true

  alias AshPPlan.AutonomicLoop

  @u64_max 0xFFFFFFFFFFFFFFFF

  @e501 0xE501
  @e546 0xE546
  @e547 0xE547
  @e812 0xE812

  describe "canonical contract constants" do
    test "exposes closed 5-stage, kappa verdict, u64_max, and refusal code constants" do
      assert AutonomicLoop.contract_version() == "v26.12.19"
      assert AutonomicLoop.u64_max() == @u64_max

      assert AutonomicLoop.stages() == %{
               sense: 1,
               plan: 2,
               admit: 3,
               actuate: 4,
               receipt: 5
             }

      assert AutonomicLoop.kappa_verdicts() == %{
               admit: 1,
               refuse: 2,
               partial: 3
             }

      assert AutonomicLoop.refusal_codes() == %{
               E501BadEnvelope: 0xE501,
               E546StaleOrDestroyedEpoch: 0xE546,
               E547BrokenCausalLink: 0xE547,
               E812IfrRefusal: 0xE812
             }
    end
  end

  describe "canonical 16 contract vectors" do
    test "5 positive vectors return :ok" do
      positive_vectors = [
        {:sense_to_plan, 1, 2, 1, 1, 1},
        {:plan_to_admit, 2, 3, 1, 1, 1},
        {:admit_to_actuate, 3, 4, 1, 1, 1},
        {:actuate_to_receipt, 4, 5, 1, 1, 1},
        {:receipt_wrap_sense, 5, 1, 1, 2, 1}
      ]

      for {id, from_stage, to_stage, from_epoch, to_epoch, kappa} <- positive_vectors do
        assert AutonomicLoop.validate_transition(
                 from_stage,
                 to_stage,
                 from_epoch,
                 to_epoch,
                 kappa
               ) == :ok,
               "expected positive vector #{id} to return :ok"

        assert AutonomicLoop.validate_loop_transition(
                 from_stage,
                 to_stage,
                 from_epoch,
                 to_epoch,
                 kappa
               ) == :ok
      end
    end

    test "11 negative vectors return exact typed refusal codes" do
      negative_vectors = [
        {:epoch_zero, 1, 2, 0, 0, 1, @e546},
        {:stale_epoch_wrap, 5, 1, 1, 1, 1, @e546},
        {:skipped_epoch_intra, 1, 2, 1, 2, 1, @e546},
        {:u64_max_wrap_overflow, 5, 1, @u64_max, @u64_max, 1, @e546},
        {:skip_1_to_4, 1, 4, 1, 1, 1, @e547},
        {:reverse_4_to_2, 4, 2, 1, 1, 1, @e547},
        {:self_loop_1_to_1, 1, 1, 1, 1, 1, @e547},
        {:invalid_stage_6, 5, 6, 1, 1, 1, @e547},
        {:refuse_at_actuate_0xe812, 3, 4, 1, 1, 2, @e812},
        {:partial_at_actuate_0xe812, 3, 4, 1, 1, 3, @e812},
        {:invalid_kappa_0_0xe501, 3, 4, 1, 1, 0, @e501}
      ]

      for {id, from_stage, to_stage, from_epoch, to_epoch, kappa, expected_code} <-
            negative_vectors do
        assert AutonomicLoop.validate_transition(
                 from_stage,
                 to_stage,
                 from_epoch,
                 to_epoch,
                 kappa
               ) == {:error, expected_code},
               "expected negative vector #{id} to refuse with #{inspect(expected_code)}"

        assert AutonomicLoop.validate_loop_transition(
                 from_stage,
                 to_stage,
                 from_epoch,
                 to_epoch,
                 kappa
               ) == {:error, expected_code}
      end
    end
  end

  describe "rule precedence, u64 boundaries, and stage matrix" do
    test "non-actuation steps permit Refuse (2) and Partial (3) verdicts" do
      for {from_stage, to_stage, from_epoch, to_epoch, kappa} <- [
            {1, 2, 2, 2, 2},
            {2, 3, 2, 2, 3},
            {4, 5, 2, 2, 3},
            {5, 1, 2, 3, 2}
          ] do
        assert :ok =
                 AutonomicLoop.validate_transition(
                   from_stage,
                   to_stage,
                   from_epoch,
                   to_epoch,
                   kappa
                 )
      end
    end

    test "admits u64_max - 1 -> u64_max on 5->1 and intra-epoch transitions at u64_max" do
      assert :ok = AutonomicLoop.validate_transition(5, 1, @u64_max - 1, @u64_max, 1)
      assert :ok = AutonomicLoop.validate_transition(1, 2, @u64_max, @u64_max, 1)
      assert :ok = AutonomicLoop.validate_transition(3, 4, @u64_max, @u64_max, 1)
    end

    test "refuses u64_max wrap overflow variants with 0xE546" do
      for to_epoch <- [0, 1, @u64_max - 1, @u64_max] do
        assert {:error, @e546} = AutonomicLoop.validate_transition(5, 1, @u64_max, to_epoch, 1)
      end
    end

    test "exhaustive 1..5 matrix refuses every non-successor pair except 5->1 with 0xE547" do
      for from_stage <- 1..5, to_stage <- 1..5 do
        legal_edge? = (from_stage == 5 and to_stage == 1) or to_stage == from_stage + 1
        to_epoch = if from_stage == 5 and to_stage == 1, do: 2, else: 1

        if legal_edge? do
          assert :ok = AutonomicLoop.validate_transition(from_stage, to_stage, 1, to_epoch, 1)
        else
          assert {:error, @e547} =
                   AutonomicLoop.validate_transition(from_stage, to_stage, 1, 1, 1)
        end
      end
    end

    test "enforces strict 6-step precedence across conflicting violations" do
      # Step 1 (stage bounds) precedes Step 2 (kappa) and Step 3 (zero epoch).
      for {from_stage, to_stage} <- [
            {0, 1},
            {1, 0},
            {5, 6},
            {6, 1},
            {0, 6},
            {255, 2},
            {1, 255}
          ] do
        assert {:error, @e547} = AutonomicLoop.validate_transition(from_stage, to_stage, 0, 0, 0)
      end

      # Step 1 (stage bounds) precedes Step 5 (epoch mismatch) and kappa != 1.
      assert {:error, @e547} = AutonomicLoop.validate_transition(5, 6, 1, 2, 2)

      # Step 2 (kappa bounds) precedes Step 3 (zero epoch), Step 5 (0xE812), and Step 6 (0xE547).
      for bad_kappa <- [0, 4, 255] do
        assert {:error, @e501} = AutonomicLoop.validate_transition(3, 4, 0, 0, bad_kappa)
        assert {:error, @e501} = AutonomicLoop.validate_transition(1, 4, 0, 0, bad_kappa)
      end

      # Step 3 (zero epoch) precedes Step 5 (3->4 kappa == 2 -> 0xE812) and Step 6 (in-range causal jump).
      assert {:error, @e546} = AutonomicLoop.validate_transition(3, 4, 0, 0, 2)
      assert {:error, @e546} = AutonomicLoop.validate_transition(1, 4, 0, 1, 1)
      assert {:error, @e546} = AutonomicLoop.validate_transition(1, 4, 1, 0, 1)

      # Step 4 (5->1 wrap epoch increment) refuses stale epoch even with kappa == 2.
      assert {:error, @e546} = AutonomicLoop.validate_transition(5, 1, 1, 1, 2)

      # Step 5 (epoch equality) precedes Step 5 (3->4 kappa == 1).
      assert {:error, @e546} = AutonomicLoop.validate_transition(3, 4, 1, 2, 2)
    end
  end

  describe "integer, non-boolean, and u8/u64 domain guards" do
    test "refuses booleans, floats, binaries, atoms, nil, and out-of-range integers with 0xE501" do
      bad_u8s = [true, false, nil, :sense, "1", 1.0, -1, 256]
      bad_u64s = [true, false, nil, :epoch, "1", 1.0, -1, @u64_max + 1]

      for bad <- bad_u8s do
        assert {:error, @e501} = AutonomicLoop.validate_transition(bad, 2, 1, 1, 1)
        assert {:error, @e501} = AutonomicLoop.validate_transition(1, bad, 1, 1, 1)
        assert {:error, @e501} = AutonomicLoop.validate_transition(1, 2, 1, 1, bad)
      end

      for bad <- bad_u64s do
        assert {:error, @e501} = AutonomicLoop.validate_transition(1, 2, bad, 1, 1)
        assert {:error, @e501} = AutonomicLoop.validate_transition(1, 2, 1, bad, 1)
        assert {:error, @e501} = AutonomicLoop.validate_transition(5, 1, @u64_max, bad, 1)
      end
    end
  end
end
