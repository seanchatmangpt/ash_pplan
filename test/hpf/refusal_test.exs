defmodule AshPPlan.HPF.RefusalTest do
  @moduledoc """
  Court for `AshPPlan.HPF.Refusal` (RFC-HPF-26.12.11): the registry of the HPF band
  0xE830 + 0xE52D..0xE52E + 0xE833..0xE836 (per D-i) plus the
  reused 0xE812/0xE813/0xE814, byte-identical in name to the sjira Python mirror.
  """

  use ExUnit.Case, async: true

  alias AshPPlan.HPF.Refusal

  doctest AshPPlan.HPF.Refusal

  @owned [
    {:htn_unsatisfiable, 0xE830, "0xE830_HTN_UNSATISFIABLE"},
    {:fond_not_strong_cyclic, 0xE52D, "0xE52D_FOND_NOT_STRONG_CYCLIC"},
    {:cyclic_choice, 0xE52E, "0xE52E_CYCLIC_CHOICE"},
    {:non_separable_unsound, 0xE833, "0xE833_NON_SEPARABLE_UNSOUND"},
    {:missing_saga_compensator, 0xE834, "0xE834_MISSING_SAGA_COMPENSATOR"},
    {:tau_state_leak, 0xE835, "0xE835_TAU_STATE_LEAK"},
    {:heuristic_plan_unverified, 0xE836, "0xE836_HEURISTIC_PLAN_UNVERIFIED"}
  ]

  @reused [
    {:vacuous, 0xE812, "0xE812_VACUOUS_PLAN"},
    {:lease_not_released, 0xE813, "0xE813_LEASE_NOT_RELEASED"},
    {:pin_drift, 0xE814, "0xE814_PIN_DRIFT"}
  ]

  test "table holds exactly the owned and reused rows with the pinned names" do
    assert Enum.sort(Refusal.table()) == Enum.sort(@owned ++ @reused)
  end

  test "every name starts with its own hex code" do
    for {_reason, code, name} <- Refusal.table() do
      assert String.starts_with?(name, "0x" <> Integer.to_string(code, 16) <> "_")
    end
  end

  test "codes and names are unique" do
    table = Refusal.table()
    assert length(Enum.uniq_by(table, &elem(&1, 1))) == length(table)
    assert length(Enum.uniq_by(table, &elem(&1, 2))) == length(table)
  end

  test "code/1 and name/1 agree with the table for every reason" do
    for {reason, code, name} <- Refusal.table() do
      assert Refusal.code(reason) == code
      assert Refusal.name(reason) == name
    end
  end

  test "format/2 joins name and detail; non-binary detail is inspected" do
    assert Refusal.format(:cyclic_choice, "a -> b -> a") == "0xE52E_CYCLIC_CHOICE: a -> b -> a"

    assert Refusal.format(:tau_state_leak, %{step: "gate"}) ==
             "0xE835_TAU_STATE_LEAK: " <> inspect(%{step: "gate"})
  end

  test "error/2 builds the typed refusal tuple" do
    assert {:error, err} = Refusal.error(:missing_saga_compensator, %{steps: ["x"]})
    assert err.code == 0xE834
    assert err.name == "0xE834_MISSING_SAGA_COMPENSATOR"
    assert err.reason == :missing_saga_compensator
    assert err.details == %{steps: ["x"]}

    assert {:error, %{details: nil, code: 0xE812}} = Refusal.error(:vacuous)
  end

  test "classify/1 maps every listed structural atom" do
    expected = %{
      cyclic_choice_graph: :cyclic_choice,
      non_separable_block: :non_separable_unsound,
      loop_choice_body: :non_separable_unsound,
      dangling_choice_endpoint: :non_separable_unsound,
      unreachable_choice_child: :non_separable_unsound,
      not_strong_cyclic: :fond_not_strong_cyclic,
      cyclic_decomposition: :htn_unsatisfiable,
      cyclic_methods: :htn_unsatisfiable
    }

    for {atom, reason} <- expected do
      assert Refusal.classify(atom) == reason

      # the classified reason is itself a registered row
      assert Enum.any?(Refusal.table(), &(elem(&1, 0) == reason))
    end
  end

  test "classify/1 never mints a reason for an unknown atom" do
    assert Refusal.classify(:definitely_not_a_finding) == :unclassified
    assert Refusal.classify(:vacuous) == :unclassified
  end
end
