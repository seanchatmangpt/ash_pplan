defmodule AshPPlan.StandingTest do
  @moduledoc """
  Court for `AshPPlan.Standing` over pure evidence: verdict truth table, per-layer
  refusals, five-field receipt schema validation, `Chain` seal-once and
  parent-hash closure, and `Ladder` single-rung promotion/refusal.
  """
  use ExUnit.Case, async: true
  @moduletag :slow

  alias AshPPlan.ProcessEvidence.Event
  alias AshPPlan.Standing
  alias AshPPlan.Standing.{Chain, Ladder, Receipt}

  @head String.duplicate("a", 40)
  @base String.duplicate("b", 40)
  @model %{
    tasks: [
      %{id: :admit, depends_on: []},
      %{id: :pay, depends_on: [:admit]},
      %{id: :ship, depends_on: [:pay]}
    ]
  }
  @selection %{admit: :p1, pay: :p2, ship: :p3}
  @gates [%{task: "pay", admit: ["authorized"], successors: ["ship"]}]

  defp event(task, seq, provider, outcome \\ nil) do
    %Event{
      id: "run:r1/#{task}",
      activity: "task_succeeded",
      timestamp: ~U[2026-10-01 00:00:00Z],
      objects: [{"WorkflowRun", "run:r1", "run"}],
      attributes: %{task: task, seq: seq, provider: provider, outcome: outcome},
      subject_id: "subject-1"
    }
  end

  defp events(pay_outcome \\ "authorized"),
    do: [event("admit", 1, "p1"), event("pay", 2, "p2", pay_outcome), event("ship", 3, "p3")]

  defp run(overrides \\ %{}) do
    Map.merge(
      %{
        run_id: "r1",
        repo: "ash_pplan",
        head: @head,
        base: @base,
        events: events(),
        model: @model,
        selection: @selection,
        fond_gates: @gates,
        execution: {%{pay: 1}, %{pay: 1}},
        consequence: [order_fulfilled: true, one_shipment: true],
        observation: %{shipments: 1}
      },
      overrides
    )
  end

  defp cmds, do: [%{cmd: "mix test test/standing_test.exs", cwd: File.cwd!(), exit: 0}]

  defp sealed_chain do
    {:ok, c} = Chain.append_pending([], "p1", "s", "act")
    {:ok, c} = Chain.append_outcome(c, "o1", "ALIVE", "s", "act")
    {:ok, c} = Chain.seal(c, "seal", "ALIVE", "s")
    c
  end

  test "verdict truth table and per-layer falsifiers" do
    assert Standing.verdict(:ok, :ok, :ok) == :alive
    assert Standing.verdict({:error, 1}, :ok, :ok) == {:lost, [:plan_correct]}

    assert Standing.verdict(:ok, {:error, 1}, {:error, 2}) ==
             {:lost, [:execution_correct, :observed_consequence_correct]}

    assert Standing.verdict({:error, 1}, {:error, 2}, {:error, 3}) == {:lost, Standing.layers()}
    assert Standing.standing(run()) == :alive
    assert {:lost, layers} = Standing.standing(%{})
    assert layers == Standing.layers()

    wrong_provider = run(%{events: [event("admit", 1, "other") | tl(events())]})

    assert {:error, {:provider_not_selected, "admit", "other", :p1}} =
             Standing.plan_correct(wrong_provider)

    assert Standing.standing(wrong_provider) == {:lost, [:plan_correct]}

    reordered = run(%{events: [event("pay", 1, "p2", "authorized"), event("admit", 2, "p1")]})
    assert {:error, {:dependency_order, "pay"}} = Standing.plan_correct(reordered)

    assert {:error, {:task_outside_model, "ghost"}} =
             Standing.plan_correct(run(%{events: [event("ghost", 1, nil)]}))

    assert {:error, {:inadmissible_path, :pay, "declined"}} =
             Standing.plan_correct(run(%{events: events("declined")}))

    assert Standing.standing(run(%{execution: {%{pay: 2}, %{pay: 1}}})) ==
             {:lost, [:execution_correct]}

    no_ship = run(%{consequence: [order_fulfilled: true, one_shipment: false]})
    assert {:error, [:one_shipment]} = Standing.observed_consequence_correct(no_ship)
    assert Standing.standing(no_ship) == {:lost, [:observed_consequence_correct]}
  end

  test "receipt five fields, refused broken term, missing-field refusals, evidence opt, and schema mutations" do
    assert {:ok, receipt} = Standing.receipt(run(), replay_commands: cmds())

    assert receipt.identity == %{
             subject: "subject-1",
             run_id: "r1",
             repo: "ash_pplan",
             subject_sha: @head,
             base_sha: @base
           }

    assert receipt.authority == %{ceiling: "CONSTRUCT", grant: "NONE", actor: "ash_pplan"}
    assert receipt.consequence.remote_effects == ["order_fulfilled=true", "one_shipment=true"]
    assert receipt.consequence.observed == %{shipments: 1}
    assert receipt.replay.ledger_digest =~ ~r/^[0-9a-f]{128}$/
    assert receipt.replay.evidence.ocel2_sha512 =~ ~r/^ni:\/\/\/sha-512;[A-Za-z0-9_-]{86}$/
    assert receipt.replay.evidence.ex4pm in ["valid", "invalid", "unsupported", "error"]
    assert receipt.standing.value == "ALIVE"
    refute Map.has_key?(receipt.standing, :broken_term)

    good = full(receipt)
    assert [] == schema_errors(good)
    refute [] == schema_errors(put_in(good, ["identity", "subject_sha"], "not-a-sha"))
    refute [] == schema_errors(put_in(good, ["authority", "ceiling"], "ROOT"))
    refute [] == schema_errors(put_in(good, ["standing", "value"], "MAYBE"))
    refute [] == schema_errors(Map.delete(good, "replay"))
    refute [] == schema_errors(put_in(good, ["standing", "value"], "REFUSED(plan_correct)"))

    assert {:ok, refused_r} =
             Standing.receipt(run(%{execution: {%{pay: 2}, %{pay: 1}}}), replay_commands: cmds())

    assert refused_r.standing.value == "REFUSED(execution_correct)"
    assert refused_r.standing.broken_term == "mu_unlawful"
    assert [] == schema_errors(full(refused_r))

    assert {:error, %{broken_term: "R_missing_identity"}} =
             Standing.receipt(run(%{run_id: nil}), replay_commands: cmds())

    assert {:error, %{broken_term: "R_missing_authority", reason: {:do_ceiling_unleased, "DO"}}} =
             Standing.receipt(run(), replay_commands: cmds(), ceiling: "DO")

    assert {:error, %{broken_term: "R_missing_consequence"}} =
             Standing.receipt(run(%{consequence: nil}), replay_commands: cmds())

    assert {:error, %{broken_term: "R_missing_replay"}} = Standing.receipt(run())

    assert {:error, %{broken_term: "R_missing_replay"}} =
             Standing.receipt(run(%{events: [], subject_id: "subject-1"}),
               replay_commands: cmds()
             )

    assert {:error, %{broken_term: "R_missing_standing"}} =
             Receipt.validate(%Receipt{
               identity: %{subject: "s", run_id: "r"},
               authority: %{ceiling: "CONSTRUCT", grant: "NONE", actor: "a"},
               consequence: %{commits: [], files_changed: [], remote_effects: []},
               replay: %{commands: cmds(), ledger_digest: "d"}
             })

    assert {:ok, no_ev} = Standing.receipt(run(), replay_commands: cmds(), evidence: false)
    assert no_ev.replay.evidence == %{}

    changed =
      run(%{
        events:
          [event("admit", 1, "p1") | tl(events())]
          |> List.update_at(2, &%{&1 | id: "run:r1/other"})
      })

    assert {:ok, b} = Standing.receipt(changed, replay_commands: cmds())
    refute receipt.replay.ledger_digest == b.replay.ledger_digest
  end

  test "Chain discipline, build_sealed parity, seal-once, and parent-hash closure" do
    {:ok, c0} = Chain.append_pending([], "p1", "s", "act")

    assert {:error, :outcome_without_pending} =
             Chain.append_outcome(c0, "o1", "ALIVE", "s", "other")

    assert {:error, :unpaired_pending} = Chain.seal(c0, "seal", "ALIVE", "s")

    c = sealed_chain()
    assert Chain.verify(c)
    assert hd(c).parent_hash == Chain.genesis()

    for [prev, next] <- Enum.chunk_every(c, 2, 1, :discard),
        do: assert(next.parent_hash == prev.hash)

    assert {:error, :sealed} = Chain.append_pending(c, "p2", "s", "act")
    assert {:error, :sealed} = Chain.append_outcome(c, "o2", "ALIVE", "s", "act")
    assert {:error, :already_sealed} = Chain.seal(c, "seal-2", "ALIVE", "s")

    refute Chain.verify(List.update_at(c, 1, &%{&1 | standing: "REFUSED"}))
    refute Chain.verify(List.update_at(c, 1, &%{&1 | parent_hash: String.duplicate("0", 64)}))
    refute Chain.verify(List.update_at(c, 2, &%{&1 | subject: "s2"}))
    refute Chain.verify(List.update_at(c, 0, &%{&1 | action: "act2"}))

    second_seal = %{(c |> List.last() |> Map.put(:entry_id, "seal-2")) | hash: nil}

    double_sealed =
      second_seal
      |> Map.put(:parent_hash, Chain.head(c))
      |> Map.put(:hash, Chain.digest(Chain.canonical(second_seal)))

    refute Chain.verify(c ++ [double_sealed])

    broken_link =
      List.update_at(c, 2, fn seal ->
        e = %{seal | parent_hash: String.duplicate("d", 64)}
        Map.put(e, :hash, Chain.digest(Chain.canonical(e)))
      end)

    assert Chain.digest(Chain.canonical(List.last(broken_link))) == Chain.head(broken_link)
    refute Chain.verify(broken_link)

    triples = for i <- 1..250, do: {"ev-#{i}", "task-#{rem(i, 7)}", "ALIVE"}

    {:ok, seq} =
      Enum.reduce(triples, {:ok, []}, fn {id, task, outcome}, {:ok, acc} ->
        with {:ok, acc} <- Chain.append_pending(acc, "p:" <> id, "s", task),
             {:ok, acc} <- Chain.append_outcome(acc, "o:" <> id, outcome, "s", task),
             do: {:ok, acc}
      end)

    {:ok, seq} = Chain.seal(seq, "seal", "ALIVE", "s")
    {:ok, batched} = Chain.build_sealed(triples, "seal", "ALIVE", "s")
    assert batched == seq and Chain.head(batched) == Chain.head(seq) and Chain.verify(batched)

    assert {:error, :bad_phase_or_standing} =
             Chain.build_sealed([{"e1", "t", "ALIVE"}], "seal", "NOPE", "s")

    assert {:error, :bad_phase_or_standing} =
             Chain.build_sealed([{"e1", "t", "NOPE"}], "seal", "ALIVE", "s")

    assert {:error, :bad_phase_or_standing} =
             Chain.build_sealed([{"e1", "t"}], "seal", "ALIVE", "s")

    {:ok, empty} = Chain.build_sealed([], "seal", "ALIVE", "s")
    assert Chain.verify(empty) and length(empty) == 1 and hd(empty).seal
    {:ok, c1} = Chain.build_sealed([{"e1", "t", "ALIVE"}], "seal", "ALIVE", "s")
    {:ok, c2} = Chain.build_sealed([{"e1", "t", "REFUSED"}], "seal", "REFUSED", "s")
    refute Chain.head(c1) == Chain.head(c2)
    assert Chain.verify(c2)
    assert Enum.at(c2, 1).standing == "REFUSED"

    {:ok, mixed} =
      Chain.build_sealed(
        [{"e1", "t1", "COMPENSATED"}, {"e2", "t2", "REFUSED"}],
        "seal",
        "REFUSED",
        "s"
      )

    assert Chain.verify(mixed)
    assert Enum.at(mixed, 1).standing == "COMPENSATED"
    assert Enum.at(mixed, 3).standing == "REFUSED"
    assert List.last(mixed).standing == "REFUSED"

    for bad_subject <- ["", "   ", nil] do
      {:ok, bad_chain} = Chain.build_sealed([{"e1", "t", "ALIVE"}], "seal", "ALIVE", bad_subject)
      refute Chain.verify(bad_chain)
    end

    {:ok, d0} = Chain.append_pending([], "dup-id", "s", "act")
    {:ok, d1} = Chain.append_outcome(d0, "dup-id", "ALIVE", "s", "act")
    {:ok, d2} = Chain.seal(d1, "seal", "ALIVE", "s")
    refute Chain.verify(d2)
  end

  test "Ladder climbs single-rung to VERIFIED, stops at first gap, re-admits, and refuses illegal claims" do
    assert {:ok, %{state: :VERIFIED, index: 9, trail: trail}} =
             Standing.ladder(run(), replay_commands: cmds())

    assert Enum.map(trail, & &1.to) == tl(Ladder.states())
    assert Enum.map(trail, & &1.order) == Enum.to_list(1..9)
    assert Enum.all?(trail, &(is_binary(&1.evidence) and &1.evidence != ""))

    assert hd(trail) == %{
             from: :UNKNOWN,
             to: :OBSERVED,
             evidence: "process_evidence events=3",
             order: 1
           }

    assert List.last(trail).evidence =~ ~r/ocel2_sha512 ni:\/\/\/sha-512;[A-Za-z0-9_-]{86}$/

    for {t, i} <- Enum.with_index(trail, 1) do
      assert t.from == if(i == 1, do: :UNKNOWN, else: Enum.at(trail, i - 2).to)
      assert Ladder.index(t.to) == Ladder.index(t.from) + 1
    end

    assert {:ok, %{state: :ADMITTED}} =
             Ladder.admit(%{
               fact: "run:r1",
               state: :ADMITTED,
               transitions:
                 trail
                 |> Enum.take(Ladder.index(:ADMITTED))
                 |> Enum.map(&Map.take(&1, [:from, :to, :evidence]))
             })

    assert {:error, %{broken_term: "STL_extra_transitions", reason: :stl_extra_transitions}} =
             Ladder.admit(%{
               fact: "run:r1",
               state: :ADMITTED,
               transitions: Enum.map(trail, &Map.take(&1, [:from, :to, :evidence]))
             })

    assert {:ok, %{state: :DERIVED, index: 3, trail: d_trail}} =
             Standing.ladder(run(%{consequence: nil}))

    assert length(d_trail) == 3

    assert {:ok, %{state: :UNKNOWN, index: 0, trail: []}} =
             Standing.ladder(run(%{events: [], subject_id: "subject-1"}))

    assert {:ok, %{state: :VALIDATED, index: 2}} =
             Standing.ladder(run(%{execution: {%{pay: 2}, %{pay: 1}}}))

    assert {:error, %{broken_term: "STL_missing_rung", missing_rung_index: 2}} =
             Ladder.admit(%{
               fact: "run:r1",
               state: :ADMITTED,
               transitions: [
                 %{from: :UNKNOWN, to: :OBSERVED, evidence: "3 events"},
                 %{from: :OBSERVED, to: :ADMITTED, evidence: "skipped eight rungs"}
               ]
             })

    assert {:error, %{broken_term: "STL_missing_rung", missing_rung_index: 1}} =
             Ladder.admit(%{
               fact: "run:r1",
               state: :OBSERVED,
               transitions: [%{from: :UNKNOWN, to: :OBSERVED, evidence: " "}]
             })

    assert {:error, %{broken_term: "STL_dangling_fact"}} =
             Ladder.admit(%{fact: nil, state: :UNKNOWN, transitions: []})

    assert {:error, %{broken_term: "STL_unknown_state"}} = Ladder.index(:ALIVE)
  end

  defp full(receipt) do
    Map.merge(Receipt.to_map(receipt), %{
      "work_order_id" => "wo-1",
      "origin_authority" => %{"ceiling" => "CONSTRUCT", "grant" => "NONE", "actor" => "ash_pplan"},
      "provider" => %{"name" => "ash_pplan_standing"},
      "provider_execution_id" => "r1"
    })
  end

  defp schema do
    home = Path.expand("~/.claude/dfcm/receipt.schema.json")

    vendored =
      Path.join(
        File.cwd!(),
        "priv/ggen/ash-pplan-standing-pack/qualification-receipt.schema.json"
      )

    if(File.exists?(home), do: home, else: vendored) |> File.read!() |> Jason.decode!()
  end

  defp schema_errors(doc), do: validate(schema(), doc, "$")

  defp validate(s, v, path) do
    List.flatten([
      if(s["type"] && not type_ok?(s["type"], v), do: ["#{path}: not a #{s["type"]}"], else: []),
      if(s["enum"] && v not in s["enum"], do: ["#{path}: #{inspect(v)} not in enum"], else: []),
      if(
        is_binary(s["pattern"]) and is_binary(v) and
          not Regex.match?(Regex.compile!(s["pattern"]), v),
        do: ["#{path}: !~ #{s["pattern"]}"],
        else: []
      ),
      if(is_integer(s["minLength"]) and is_binary(v) and String.length(v) < s["minLength"],
        do: ["#{path}: too short"],
        else: []
      ),
      if(is_integer(s["minItems"]) and is_list(v) and length(v) < s["minItems"],
        do: ["#{path}: too few items"],
        else: []
      ),
      if(is_list(s["required"]) and is_map(v),
        do: for(k <- s["required"], not Map.has_key?(v, k), do: "#{path}: missing #{k}"),
        else: []
      ),
      if(is_map(s["properties"]) and is_map(v),
        do:
          for(
            {k, sub} <- s["properties"],
            Map.has_key?(v, k),
            do: validate(sub, v[k], "#{path}.#{k}")
          ),
        else: []
      ),
      if(is_map(s["items"]) and is_list(v),
        do:
          v
          |> Enum.with_index()
          |> Enum.map(fn {x, i} -> validate(s["items"], x, "#{path}[#{i}]") end),
        else: []
      ),
      for(
        %{"if" => c, "then" => t} <- s["allOf"] || [],
        validate(c, v, path) == [],
        do: validate(t, v, path)
      )
    ])
  end

  defp type_ok?("object", v), do: is_map(v)
  defp type_ok?("array", v), do: is_list(v)
  defp type_ok?("string", v), do: is_binary(v)
  defp type_ok?("integer", v), do: is_integer(v)
end
