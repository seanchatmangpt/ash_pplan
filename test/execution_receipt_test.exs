defmodule AshPPlan.ExecutionReceiptTest do
  @moduledoc """
  Proves every receipt status, content-addressed digests (P5), receipt binding (P6),
  PROV-O / N-Triples escaping (P7), subject identity anchoring, and run identity sharing.
  """

  use ExUnit.Case, async: true

  alias AshPPlan.{Compiler, ExecutionReceipt}

  @plan "https://w3id.org/ash-pplan#SubscriptionRenewal"
  @authorize "https://w3id.org/ash-pplan#AuthorizePayment"
  @renew "https://w3id.org/ash-pplan#RenewSubscription"

  defmodule OkStep do
    use Reactor.Step

    @impl true
    def run(_arguments, context, _options), do: {:ok, context.ash_pplan.step_iri}
  end

  defmodule FailingStep do
    use Reactor.Step

    @impl true
    def run(_arguments, _context, _options), do: {:error, :payment_declined}
  end

  defmodule ReportReactorRunIdStep do
    use Reactor.Step

    @impl true
    def run(arguments, _context, _options) do
      [%{run_id: run_id} | _] = Process.get(:__reactor__)
      send(arguments.input.test_pid, {:reactor_run_id, run_id})
      {:ok, :reported}
    end
  end

  defmodule HaltingStep do
    use Reactor.Step

    @impl true
    def run(_arguments, _context, _options), do: {:halt, :awaiting_authorization}
  end

  defp all_ok, do: %{@authorize => OkStep, @renew => OkStep}
  defp mono_now, do: System.monotonic_time(:microsecond)

  defp observe(outcome \\ {:ok, :done}, run_id \\ "r1", opts \\ []),
    do:
      ExecutionReceipt.observe(
        "urn:plan:x",
        run_id,
        outcome,
        DateTime.utc_now(),
        mono_now(),
        opts
      )

  defp pending_ontology_terms,
    do: ["repo", "subjectSha", "baseSha", "durationUs", "releaseReceiptDigest"]

  describe "observed outcomes, run identity, and refusals" do
    test "succeeded, failed, and halted runs produce typed receipts with sha512 digests" do
      assert {{:ok, @renew}, ok_r} = AshPPlan.execute(@plan, all_ok(), %{}, %{}, run_id: "ok-run")
      assert %ExecutionReceipt{plan_iri: @plan, run_id: "ok-run", status: :succeeded} = ok_r
      assert ok_r.duration_us >= 0
      assert DateTime.compare(ok_r.finished_at, ok_r.started_at) in [:gt, :eq]
      assert ok_r.outcome_digest =~ ~r/^[0-9a-f]{128}$/

      assert {{:error, _}, fail_r} =
               AshPPlan.execute(@plan, %{@authorize => FailingStep, @renew => OkStep}, %{}, %{},
                 run_id: "failed-run"
               )

      assert %ExecutionReceipt{run_id: "failed-run", status: :failed} = fail_r
      assert fail_r.outcome_digest =~ ~r/^[0-9a-f]{128}$/
      refute ok_r.outcome_digest == fail_r.outcome_digest

      assert {{:halted, halted}, halt_r} =
               AshPPlan.execute(@plan, %{@authorize => HaltingStep, @renew => OkStep}, %{}, %{},
                 run_id: "halted-run"
               )

      assert halt_r.status == :halted and halted.state == :halted
      assert halt_r.outcome_digest =~ ~r/^[0-9a-f]{128}$/
      refute Map.has_key?(halt_r, :continuation)
      assert [%{status: "reuse", owner: "durable"}] = AshPPlan.projections_for(:persistence)
    end

    test "identical outcomes and failures digest identically across distinct run_ids" do
      {{:ok, _}, a} = AshPPlan.execute(@plan, all_ok(), %{}, %{}, run_id: "digest-a")
      {{:ok, _}, b} = AshPPlan.execute(@plan, all_ok(), %{}, %{}, run_id: "digest-b")
      assert a.outcome_digest == b.outcome_digest and a.run_id != b.run_id

      fail_h = %{@authorize => FailingStep, @renew => OkStep}
      {{:error, _}, fa} = AshPPlan.execute(@plan, fail_h, %{}, %{}, run_id: "fail-a")
      {{:error, _}, fb} = AshPPlan.execute(@plan, fail_h, %{}, %{}, run_id: "fail-b")
      assert fa.outcome_digest == fb.outcome_digest
    end

    test "generates default run_id, shares explicit run_id with Reactor, refuses reserved context and compile failure" do
      assert {{:ok, _}, auto} = AshPPlan.execute(@plan, all_ok(), %{})
      assert auto.run_id =~ ~r/^ash-pplan-[0-9a-f]{32}$/

      handlers = %{@authorize => ReportReactorRunIdStep, @renew => OkStep}

      assert {{:ok, _}, shared} =
               AshPPlan.execute(@plan, handlers, %{test_pid: self()}, %{}, run_id: "shared-run")

      assert_receive {:reactor_run_id, "shared-run"}
      assert shared.run_id == "shared-run"

      assert {:error,
              %Compiler.Error{reason: :reserved_context_keys, details: %{keys: [:ash_pplan]}}} =
               AshPPlan.execute(@plan, all_ok(), %{}, %{ash_pplan: %{step_iri: "spoofed"}})

      assert {:error, %Compiler.Error{reason: :missing_handlers}} =
               AshPPlan.execute(@plan, %{@authorize => OkStep}, %{})
    end
  end

  describe "PROV-O projection and N-Triples escaping" do
    @iriref ~S/<[^\x00-\x20<>"{}|^`\\]*>/
    @literal ~S/"(?:[^"\\\n\r]|\\[tbnrf"'\\]|\\u[0-9A-F]{4})*"/

    defp ntriples_line?(line),
      do:
        Regex.match?(
          ~r/\A#{@iriref} #{@iriref} (?:#{@iriref}|#{@literal}(?:\^\^#{@iriref})?) \.\z/u,
          line
        )

    defp hostile_receipt(plan_iri, run_id) do
      now = DateTime.utc_now()

      %ExecutionReceipt{
        plan_iri: plan_iri,
        run_id: run_id,
        status: :succeeded,
        started_at: now,
        finished_at: now,
        duration_us: 0,
        outcome_digest: String.duplicate("a", 64)
      }
    end

    test "projects prov:Entity, SemanticExecution, declared ontology properties, and per-subject line counts" do
      {{:ok, _}, receipt} = AshPPlan.execute(@plan, all_ok(), %{}, %{}, run_id: "prov-run")
      triples = ExecutionReceipt.to_rdf(receipt)
      receipt_iri = "urn:ash-pplan:receipt:prov-run:#{receipt.outcome_digest}"
      execution_iri = "urn:ash-pplan:execution:prov-run"

      assert triples =~
               "<#{receipt_iri}> <http://www.w3.org/1999/02/22-rdf-syntax-ns#type> <https://w3id.org/ash-pplan#ExecutionReceipt> ."

      assert triples =~
               "<#{receipt_iri}> <http://www.w3.org/ns/prov#wasGeneratedBy> <#{execution_iri}> ."

      assert triples =~
               "<#{execution_iri}> <http://www.w3.org/1999/02/22-rdf-syntax-ns#type> <https://w3id.org/ash-pplan#SemanticExecution> ."

      assert triples =~ "<#{execution_iri}> <http://www.w3.org/ns/prov#used> <#{@plan}> ."
      assert triples =~ ~s(<https://w3id.org/ash-pplan#runIdentifier> "prov-run" .)
      assert triples =~ ~s(<https://w3id.org/ash-pplan#executionStatus> "succeeded" .)

      assert triples =~
               ~s(<https://w3id.org/ash-pplan#resultDigest> "#{receipt.outcome_digest}" .)

      assert triples =~
               ~s(<#{execution_iri}> <http://purl.org/net/p-plan#correspondsToStep> <#{@authorize}> .)

      assert triples =~
               ~s(<#{execution_iri}> <http://purl.org/net/p-plan#correspondsToStep> <#{@renew}> .)

      ontology = __DIR__ |> Path.join("../ontology.ttl") |> Path.expand() |> File.read!()

      emitted =
        ~r{<https://w3id\.org/ash-pplan\#(\w+)>}
        |> Regex.scan(triples)
        |> Enum.map(&List.last/1)
        |> Enum.uniq()

      declared = ["runIdentifier", "executionStatus", "resultDigest"]
      assert Enum.filter(emitted, &(&1 in declared)) == declared
      for prop <- declared, do: assert(ontology =~ ~r/^ap:#{prop} a rdf:Property\b/m)

      lines = String.split(triples, "\n", trim: true)
      assert Enum.count(lines, &String.starts_with?(&1, "<#{receipt_iri}>")) == 7
      assert Enum.count(lines, &String.starts_with?(&1, "<#{execution_iri}>")) == 7

      for line <- lines,
          do: assert(String.starts_with?(line, "<") and String.ends_with?(line, " ."))
    end

    test "anchored subject identity projects onto receipt IRI; unanchored omits identity triples" do
      head = String.duplicate("a", 40)
      base = String.duplicate("b", 40)

      anchored =
        observe({:ok, :done}, "anchored", repo: "ash_pplan", subject_sha: head, base_sha: base)

      triples = ExecutionReceipt.to_rdf(anchored)

      assert triples =~
               ~s(<urn:ash-pplan:receipt:anchored:#{anchored.outcome_digest}> <https://w3id.org/ash-pplan#repo> "ash_pplan" .)

      assert triples =~ ~s(<https://w3id.org/ash-pplan#subjectSha> "#{head}" .)
      assert triples =~ ~s(<https://w3id.org/ash-pplan#baseSha> "#{base}" .)

      lines = String.split(triples, "\n", trim: true)

      assert Enum.count(
               lines,
               &String.starts_with?(
                 &1,
                 "<urn:ash-pplan:receipt:anchored:#{anchored.outcome_digest}>"
               )
             ) == 10

      assert Enum.count(lines, &String.starts_with?(&1, "<urn:ash-pplan:execution:anchored>")) ==
               5

      emitted =
        ~r{<https://w3id\.org/ash-pplan\#(\w+)>}
        |> Regex.scan(triples)
        |> Enum.map(&List.last/1)
        |> Enum.uniq()

      vocab =
        ["runIdentifier", "executionStatus", "resultDigest"] ++
          (pending_ontology_terms() -- ["releaseReceiptDigest"])

      refute "releaseReceiptDigest" in emitted
      assert Enum.sort(Enum.filter(emitted, &(&1 in vocab))) == Enum.sort(vocab)

      bare_rdf = ExecutionReceipt.to_rdf(observe({:ok, :done}, "bare"))

      refute bare_rdf =~ "ash-pplan#repo" or bare_rdf =~ "ash-pplan#subjectSha" or
               bare_rdf =~ "ash-pplan#baseSha"
    end

    test "distinct run_ids get distinct receipt and execution IRIs; non-binary ids normalize" do
      {{:ok, _}, first} = AshPPlan.execute(@plan, all_ok(), %{}, %{}, run_id: "iri-a")
      {{:ok, _}, second} = AshPPlan.execute(@plan, all_ok(), %{}, %{}, run_id: "iri-b")
      assert first.outcome_digest == second.outcome_digest

      iri = fn re, r ->
        [_, v] = Regex.run(re, ExecutionReceipt.to_rdf(r))
        v
      end

      assert iri.(~r/<(urn:ash-pplan:receipt:[^>]*)>/, first) ==
               "urn:ash-pplan:receipt:iri-a:#{first.outcome_digest}"

      assert iri.(~r/<(urn:ash-pplan:receipt:[^>]*)>/, second) ==
               "urn:ash-pplan:receipt:iri-b:#{second.outcome_digest}"

      exec_iri = fn id ->
        iri.(~r/<(urn:ash-pplan:execution:[^>]*)>/, hostile_receipt("urn:plan", id))
      end

      assert exec_iri.("a b") != exec_iri.("a%20b")
      assert exec_iri.("run-1") == "urn:ash-pplan:execution:run-1"

      assert ExecutionReceipt.run_identifier(:atom_run) == "atom_run"
      assert ExecutionReceipt.run_identifier(42) == "42"
      assert ExecutionReceipt.run_identifier({:composite, 1}) == "{:composite, 1}"
      non_utf8 = <<255, 254, 65>>
      refute String.valid?(non_utf8)
      assert is_binary(ExecutionReceipt.run_identifier(non_utf8))
    end

    test "hostile identities keep valid single-line N-Triples; durationUs is xsd:long; escape_literal escapes controls" do
      hostile = [
        "x>\n<urn:evil> <urn:p> <urn:o> .\n<urn:y",
        "tab\tcr\rnul\0bell\a del\x7F",
        ~S(back\slash "quote" {brace} |pipe| ^caret^ `tick`),
        "caf\u00e9 \u2603",
        <<0xFF, 0xFE, ?x>>
      ]

      for run_id <- hostile, plan_iri <- ["urn:plan:ok", "urn:plan:" <> run_id] do
        triples = ExecutionReceipt.to_rdf(hostile_receipt(plan_iri, run_id))
        lines = String.split(triples, "\n", trim: true)
        assert String.valid?(triples)

        assert Enum.count(
                 lines,
                 &String.contains?(
                   &1,
                   ~s(<https://w3id.org/ash-pplan#resultDigest> "#{String.duplicate("a", 64)}" .)
                 )
               ) == 1

        assert Enum.count(lines, &String.starts_with?(&1, "<urn:ash-pplan:execution:")) == 5
        for line <- lines, do: assert(ntriples_line?(line), "invalid N-Triples: #{inspect(line)}")
      end

      r = observe({:ok, :v})

      assert String.contains?(
               ExecutionReceipt.to_rdf(r),
               ~s(<https://w3id.org/ash-pplan#durationUs> "#{r.duration_us}"^^<http://www.w3.org/2001/XMLSchema#long>)
             )

      escaped = ExecutionReceipt.escape_literal("a\"b\\c\nd\re\tnul:\0del:\x7F")
      refute String.contains?(escaped, ["\n", "\r", "\t", "\0", "\x7F"])
      assert escaped == "a\\\"b\\\\c\\nd\\re\\tnul:\\u0000del:\\u007F"
    end
  end

  describe "identity validation, canonical digest (P5), and receipt binding (P6)" do
    test "validates identity fields and threads :receipt_identity through execute/5" do
      bare = observe()
      assert bare.repo == nil and bare.subject_sha == nil and bare.base_sha == nil
      assert :ok == ExecutionReceipt.validate_identity(bare)

      head = String.duplicate("a", 40)
      base = String.duplicate("b", 40)

      assert :ok ==
               ExecutionReceipt.validate_identity(
                 observe({:ok, :done}, "r1", repo: "ash_pplan", subject_sha: head, base_sha: base)
               )

      sha_c = String.duplicate("c", 40)

      assert {{:ok, @renew}, r} =
               AshPPlan.execute(@plan, all_ok(), %{}, %{},
                 run_id: "anchored-run",
                 receipt_identity: [repo: "ash_pplan", subject_sha: sha_c, base_sha: sha_c]
               )

      assert r.repo == "ash_pplan" and r.subject_sha == sha_c

      for {opts, field} <- [
            {[subject_sha: String.duplicate("a", 39)], :subject_sha},
            {[base_sha: "ZZ" <> String.duplicate("a", 38)], :base_sha},
            {[subject_sha: 42], :subject_sha},
            {[repo: "   "], :repo}
          ] do
        assert {:error, {:bad_identity, ^field}} =
                 ExecutionReceipt.validate_identity(observe({:ok, :done}, "r1", opts))
      end
    end

    test "canonical outcome digest stabilizes pids, distinguishes depth >70, and handles unknown shapes" do
      outcome = {:ok, %{a: 1, b: [1, 2, {:t, :x}]}}
      assert observe(outcome).outcome_digest == ExecutionReceipt.outcome_digest(outcome)

      pid_digest = observe({:ok, %{worker: self()}}).outcome_digest
      assert pid_digest == observe({:ok, %{worker: self()}}).outcome_digest
      assert pid_digest == ExecutionReceipt.outcome_digest({:ok, %{worker: :"$pid"}})

      deep = Enum.reduce(1..90, :leaf, fn _i, acc -> %{n: acc} end)
      other = Enum.reduce(1..90, :leaf2, fn _i, acc -> %{n: acc} end)

      assert ExecutionReceipt.outcome_digest({:ok, deep}) ==
               ExecutionReceipt.outcome_digest({:ok, deep})

      assert ExecutionReceipt.outcome_digest({:ok, deep}) !=
               ExecutionReceipt.outcome_digest({:ok, other})

      w1 = observe({:weird, self()}, "r1")
      w2 = observe({:weird, spawn(fn -> :ok end)}, "r2")
      assert w1.outcome_digest == w2.outcome_digest and w1.status == :unknown
    end

    test "release_receipt_digest binds plan, inputs, tape, and outcome and emits conditionally" do
      bare = observe({:ok, :v})
      assert bare.release_receipt_digest == nil
      refute ExecutionReceipt.to_rdf(bare) =~ "releaseReceiptDigest"

      r1 =
        observe({:ok, :same}, "r1",
          receipt_binding: %{plan: "urn:plan:alpha", inputs: %{"k" => 1}, tape: nil}
        )

      r2 =
        observe({:ok, :same}, "r2",
          receipt_binding: %{plan: "urn:plan:beta", inputs: %{"k" => 1}, tape: nil}
        )

      assert r1.outcome_digest == r2.outcome_digest
      assert r1.release_receipt_digest != r2.release_receipt_digest

      assert ExecutionReceipt.to_rdf(r1) =~
               ~s(<https://w3id.org/ash-pplan#releaseReceiptDigest> "#{r1.release_receipt_digest}")

      a =
        ExecutionReceipt.release_receipt_digest(%{plan: :p, inputs: %{k: 1}, tape: :t}, {:ok, 1})

      assert a !=
               ExecutionReceipt.release_receipt_digest(
                 %{plan: :p, inputs: %{k: 2}, tape: :t},
                 {:ok, 1}
               )

      assert a !=
               ExecutionReceipt.release_receipt_digest(
                 %{plan: :p, inputs: %{k: 1}, tape: :t},
                 {:ok, 2}
               )

      assert a ==
               ExecutionReceipt.release_receipt_digest(%{
                 plan: :p,
                 inputs: %{k: 1},
                 tape: :t,
                 outcome: {:ok, 1}
               })

      assert {{:ok, @renew}, bound} =
               AshPPlan.execute(@plan, all_ok(), %{"amount" => 10}, %{},
                 run_id: "bound-run",
                 receipt_binding: %{plan: @plan, inputs: %{"amount" => 10}, tape: nil}
               )

      assert is_binary(bound.release_receipt_digest)
    end
  end
end
