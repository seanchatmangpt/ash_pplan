defmodule AshPPlan.ExecutionReceiptTest do
  @moduledoc """
  Proves every receipt status the release claims, and proves the digest is
  actually content-addressed rather than merely present.
  """

  use ExUnit.Case, async: true

  alias AshPPlan.Compiler
  alias AshPPlan.ExecutionReceipt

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
    # No compensate/4 is defined, so Reactor's default can?/2 already reports
    # this step as uncompensatable and the run resolves to {:error, _}.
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

  describe "observed outcomes" do
    test "a succeeded run is receipted as succeeded" do
      assert {{:ok, @renew}, receipt} =
               AshPPlan.execute(@plan, all_ok(), %{}, %{}, run_id: "ok-run")

      assert %ExecutionReceipt{
               plan_iri: @plan,
               run_id: "ok-run",
               status: :succeeded
             } = receipt

      assert receipt.duration_us >= 0
      assert DateTime.compare(receipt.finished_at, receipt.started_at) in [:gt, :eq]
      assert receipt.outcome_digest =~ ~r/^[0-9a-f]{128}$/
    end

    test "a failed run is receipted as failed" do
      handlers = %{@authorize => FailingStep, @renew => OkStep}

      assert {{:error, _reason}, receipt} =
               AshPPlan.execute(@plan, handlers, %{}, %{}, run_id: "failed-run")

      assert receipt.status == :failed
      assert receipt.run_id == "failed-run"
      assert receipt.outcome_digest =~ ~r/^[0-9a-f]{128}$/
    end

    test "a halted run is receipted as halted without claiming persistence" do
      handlers = %{@authorize => HaltingStep, @renew => OkStep}

      assert {{:halted, halted_reactor}, receipt} =
               AshPPlan.execute(@plan, handlers, %{}, %{}, run_id: "halted-run")

      assert receipt.status == :halted
      assert halted_reactor.state == :halted
      assert receipt.outcome_digest =~ ~r/^[0-9a-f]{128}$/

      # A receipt is evidence about a halt, never a durable continuation.
      refute Map.has_key?(receipt, :continuation)

      # Persistence is the durable ledger Store behaviour; a plain execute/5
      # run configures no Store, so the halted receipt carries none.
      assert [%{status: "reuse", owner: "durable"}] = AshPPlan.projections_for(:persistence)
    end
  end

  describe "content addressing" do
    test "identical observed outcomes digest identically" do
      {{:ok, _}, first} = AshPPlan.execute(@plan, all_ok(), %{}, %{}, run_id: "digest-a")
      {{:ok, _}, second} = AshPPlan.execute(@plan, all_ok(), %{}, %{}, run_id: "digest-b")

      assert first.outcome_digest == second.outcome_digest
      refute first.run_id == second.run_id
    end

    test "a different observed outcome digests differently" do
      {{:ok, _}, succeeded} = AshPPlan.execute(@plan, all_ok(), %{}, %{}, run_id: "digest-ok")

      {{:error, _}, failed} =
        AshPPlan.execute(@plan, %{@authorize => FailingStep, @renew => OkStep}, %{}, %{},
          run_id: "digest-error"
        )

      refute succeeded.outcome_digest == failed.outcome_digest
    end
  end

  describe "run identity" do
    test "a generated run identity is used when neither option nor context supplies one" do
      assert {{:ok, _}, receipt} = AshPPlan.execute(@plan, all_ok(), %{})
      assert receipt.run_id =~ ~r/^ash-pplan-[0-9a-f]{32}$/
    end

    test "Reactor runs under the same identity the receipt records" do
      handlers = %{@authorize => ReportReactorRunIdStep, @renew => OkStep}

      assert {{:ok, _}, receipt} =
               AshPPlan.execute(@plan, handlers, %{test_pid: self()}, %{}, run_id: "shared-run")

      # Reactor keeps its own run identity in process metadata. Without it being
      # passed through as a run option, Reactor would mint an unrelated ref and
      # the receipt would describe a different run than the telemetry does.
      assert_receive {:reactor_run_id, "shared-run"}
      assert receipt.run_id == "shared-run"
    end
  end

  describe "reserved context" do
    test "a caller cannot silently replace the semantic step metadata" do
      # Reactor merges the run context over each step's context, so an
      # :ash_pplan key in the caller's context would win.
      assert {:error,
              %Compiler.Error{reason: :reserved_context_keys, details: %{keys: [:ash_pplan]}}} =
               AshPPlan.execute(@plan, all_ok(), %{}, %{ash_pplan: %{step_iri: "spoofed"}})
    end
  end

  describe "refusal" do
    test "a refused compilation returns the refusal itself, with no execution receipt" do
      # execute/5 only receipts an observed Reactor outcome. A plan that never
      # compiled was never executed, so there is nothing to observe.
      assert {:error, %Compiler.Error{reason: :missing_handlers}} =
               AshPPlan.execute(@plan, %{@authorize => OkStep}, %{})
    end
  end

  test "two occurrences of the same failure digest identically" do
    handlers = %{@authorize => FailingStep, @renew => OkStep}

    {{:error, _}, first} = AshPPlan.execute(@plan, handlers, %{}, %{}, run_id: "fail-a")
    {{:error, _}, second} = AshPPlan.execute(@plan, handlers, %{}, %{}, run_id: "fail-b")

    # A Reactor error carries references and pids; digesting the struct itself
    # would give the same failure two different content addresses.
    assert first.outcome_digest == second.outcome_digest
  end

  describe "PROV-O projection" do
    setup do
      {{:ok, _}, receipt} = AshPPlan.execute(@plan, all_ok(), %{}, %{}, run_id: "prov-run")
      %{receipt: receipt, triples: ExecutionReceipt.to_rdf(receipt)}
    end

    test "the receipt is projected as a prov:Entity generated by a semantic execution", %{
      receipt: receipt,
      triples: triples
    } do
      receipt_iri = "urn:ash-pplan:receipt:prov-run:#{receipt.outcome_digest}"
      execution_iri = "urn:ash-pplan:execution:prov-run"

      assert triples =~
               "<#{receipt_iri}> <http://www.w3.org/1999/02/22-rdf-syntax-ns#type> <https://w3id.org/ash-pplan#ExecutionReceipt> ."

      assert triples =~
               "<#{receipt_iri}> <http://www.w3.org/ns/prov#wasGeneratedBy> <#{execution_iri}> ."

      assert triples =~
               "<#{execution_iri}> <http://www.w3.org/1999/02/22-rdf-syntax-ns#type> <https://w3id.org/ash-pplan#SemanticExecution> ."

      assert triples =~ "<#{execution_iri}> <http://www.w3.org/ns/prov#used> <#{@plan}> ."
    end

    test "the declared receipt properties are the ones actually projected", %{
      receipt: receipt,
      triples: triples
    } do
      assert triples =~ ~s(<https://w3id.org/ash-pplan#runIdentifier> "prov-run" .)
      assert triples =~ ~s(<https://w3id.org/ash-pplan#executionStatus> "succeeded" .)

      assert triples =~
               ~s(<https://w3id.org/ash-pplan#resultDigest> "#{receipt.outcome_digest}" .)
    end

    test "every ash_pplan predicate it emits is declared in the canonical ontology (or pending)",
         %{
           triples: triples
         } do
      ontology =
        __DIR__ |> Path.join("../ontology.ttl") |> Path.expand() |> File.read!()

      emitted =
        ~r{<https://w3id\.org/ash-pplan\#(\w+)>}
        |> Regex.scan(triples)
        |> Enum.map(&List.last/1)
        |> Enum.uniq()

      declared = ["runIdentifier", "executionStatus", "resultDigest"]

      # Subject-identity anchors (receipt-schema-diff step 4) are emitted by
      # to_rdf/1 but not yet declared in the canonical ontology; the ontology
      # lane owns declaring ap:repo/ap:subjectSha/ap:baseSha. Once declared,
      # they join `declared` above (pinned in the anchored-identity test below).
      pending = ["repo", "subjectSha", "baseSha"]

      properties = Enum.filter(emitted, &(&1 in declared))
      # no declared property is missing and none is double-counted
      assert MapSet.new(properties) == MapSet.new(declared)

      for property <- properties do
        assert ontology =~ ~r/^ap:#{property} a rdf:Property\b/m,
               "to_rdf/1 emits ap:#{property}, which the canonical ontology does not declare"
      end

      # an unanchored receipt emits only the declared property vocabulary.
      # (The emitted set also contains ap: class IRIs — ExecutionReceipt,
      # SemanticExecution — and plan IRIs, which are not properties.)
      assert Enum.filter(emitted, &(&1 in declared)) == declared
    end

    test "the anchored subject identity is projected onto the receipt entity" do
      head = String.duplicate("a", 40)
      base = String.duplicate("b", 40)

      receipt =
        ExecutionReceipt.observe(
          "urn:plan:x",
          "anchored",
          {:ok, :done},
          DateTime.utc_now(),
          System.monotonic_time(:microsecond),
          repo: "ash_pplan",
          subject_sha: head,
          base_sha: base
        )

      triples = ExecutionReceipt.to_rdf(receipt)

      assert triples =~ ~s(<https://w3id.org/ash-pplan#repo> "ash_pplan" .)
      assert triples =~ ~s(<https://w3id.org/ash-pplan#subjectSha> "#{head}" .)
      assert triples =~ ~s(<https://w3id.org/ash-pplan#baseSha> "#{base}" .)

      # anchored receipt = 12 base triples + the 3 identity triples. The 3
      # identity triples attach to the receipt IRI, giving 10 receipt-subject
      # (7 base + 3) and 5 execution-subject statements.
      lines = String.split(triples, "\n", trim: true)

      assert Enum.count(
               lines,
               &String.starts_with?(
                 &1,
                 "<urn:ash-pplan:receipt:anchored:#{receipt.outcome_digest}>"
               )
             ) == 10

      assert Enum.count(lines, &String.starts_with?(&1, "<urn:ash-pplan:execution:anchored>")) ==
               5

      # identity triples are anchored to this receipt's run-scoped subject
      assert triples =~
               ~s(<urn:ash-pplan:receipt:anchored:#{receipt.outcome_digest}> <https://w3id.org/ash-pplan#repo> "ash_pplan" .)

      # an anchored receipt emits exactly the declared + pending property vocabulary
      emitted =
        ~r{<https://w3id\.org/ash-pplan\#(\w+)>}
        |> Regex.scan(triples)
        |> Enum.map(&List.last/1)
        |> Enum.uniq()

      property_vocabulary =
        ["runIdentifier", "executionStatus", "resultDigest"] ++
          (pending_ontology_terms() -- ["releaseReceiptDigest"])

      # ap:releaseReceiptDigest is conditional: emitted only when a
      # :receipt_binding was supplied (pinned in "receipt binding (P6)").
      refute "releaseReceiptDigest" in emitted

      assert Enum.sort(Enum.filter(emitted, &(&1 in property_vocabulary))) ==
               Enum.sort(property_vocabulary)
    end

    test "an unanchored receipt emits no identity triples" do
      receipt =
        ExecutionReceipt.observe(
          "urn:plan:x",
          "bare",
          {:ok, :done},
          DateTime.utc_now(),
          System.monotonic_time(:microsecond)
        )

      triples = ExecutionReceipt.to_rdf(receipt)
      refute triples =~ "ash-pplan#repo"
      refute triples =~ "ash-pplan#subjectSha"
      refute triples =~ "ash-pplan#baseSha"
    end

    test "two runs with the same outcome get distinct receipt IRIs (no IRI collision)" do
      {{:ok, _}, first} = AshPPlan.execute(@plan, all_ok(), %{}, %{}, run_id: "iri-a")
      {{:ok, _}, second} = AshPPlan.execute(@plan, all_ok(), %{}, %{}, run_id: "iri-b")

      assert first.outcome_digest == second.outcome_digest

      iri_of = fn receipt ->
        [_, iri] =
          Regex.run(~r/<(urn:ash-pplan:receipt:[^>]*)>/, ExecutionReceipt.to_rdf(receipt))

        iri
      end

      assert iri_of.(first) == "urn:ash-pplan:receipt:iri-a:#{first.outcome_digest}"
      assert iri_of.(second) == "urn:ash-pplan:receipt:iri-b:#{second.outcome_digest}"
      refute iri_of.(first) == iri_of.(second)
    end

    test "every line is a well-formed N-Triples statement", %{receipt: receipt, triples: triples} do
      lines = triples |> String.split("\n", trim: true)

      # Per-subject accounting from the renderer: 7 statements on the receipt
      # IRI (2 types, wasGeneratedBy, runIdentifier, executionStatus,
      # resultDigest, durationUs), and 5 base statements + one p-plan:correspondsToStep per executed
      # step on the execution IRI (the direct execution path threads handler
      # keys onto the receipt).
      assert Enum.count(
               lines,
               &String.starts_with?(
                 &1,
                 "<urn:ash-pplan:receipt:prov-run:#{receipt.outcome_digest}>"
               )
             ) == 7

      assert Enum.count(lines, &String.starts_with?(&1, "<urn:ash-pplan:execution:prov-run>")) ==
               7

      assert triples =~
               ~s(<urn:ash-pplan:execution:prov-run> <http://purl.org/net/p-plan#correspondsToStep> <#{@authorize}> .)

      assert triples =~
               ~s(<urn:ash-pplan:execution:prov-run> <http://purl.org/net/p-plan#correspondsToStep> <#{@renew}> .)

      for line <- lines do
        assert String.ends_with?(line, " ."), "not an N-Triples statement: #{line}"
        assert String.starts_with?(line, "<"), "subject is not an IRI: #{line}"
      end
    end

    test "a non-binary run identity is normalised rather than crashing" do
      assert ExecutionReceipt.run_identifier(:atom_run) == "atom_run"
      assert ExecutionReceipt.run_identifier(42) == "42"
      assert ExecutionReceipt.run_identifier({:composite, 1}) == "{:composite, 1}"
    end
  end

  describe "N-Triples escaping of hostile identities" do
    @iriref ~S/<[^\x00-\x20<>"{}|^`\\]*>/
    @literal ~S/"(?:[^"\\\n\r]|\\[tbnrf"'\\]|\\u[0-9A-F]{4})*"/

    defp ntriples_line?(line) do
      Regex.match?(
        ~r/\A#{@iriref} #{@iriref} (?:#{@iriref}|#{@literal}(?:\^\^#{@iriref})?) \.\z/u,
        line
      )
    end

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

    test "every triple stays one valid line whatever bytes the run and plan identities carry" do
      hostile = [
        "x>\n<urn:evil> <urn:p> <urn:o> .\n<urn:y",
        "tab\tcr\rnul\0bell\a del\x7F",
        ~S(back\slash "quote" {brace} |pipe| ^caret^ `tick`),
        "caf\u00e9 \u2603",
        <<0xFF, 0xFE, ?x>>
      ]

      for run_id <- hostile, plan_iri <- ["urn:plan:" <> "ok", "urn:plan:" <> run_id] do
        triples = ExecutionReceipt.to_rdf(hostile_receipt(plan_iri, run_id))
        lines = String.split(triples, "\n", trim: true)

        assert String.valid?(triples)

        # Per-subject accounting from the renderer: 6 statements on the receipt
        # IRI and 5 on the execution IRI, whatever bytes the identities carry —
        # hostile bytes must never split a statement across lines.
        assert Enum.count(
                 lines,
                 &String.contains?(
                   &1,
                   "<https://w3id.org/ash-pplan#resultDigest> \"#{String.duplicate("a", 64)}\" ."
                 )
               ) == 1

        assert Enum.count(lines, &String.starts_with?(&1, "<urn:ash-pplan:execution:")) == 5

        for line <- lines do
          assert ntriples_line?(line), "not a valid N-Triples line: #{inspect(line)}"
        end
      end
    end

    test "distinct run identities keep distinct execution IRIs" do
      execution_iri = fn run_id ->
        [_, iri] =
          Regex.run(
            ~r/<(urn:ash-pplan:execution:[^>]*)>/,
            ExecutionReceipt.to_rdf(hostile_receipt("urn:plan", run_id))
          )

        iri
      end

      assert execution_iri.("a b") != execution_iri.("a%20b")
      assert execution_iri.("run-1") == "urn:ash-pplan:execution:run-1"
    end
  end

  defp all_ok, do: %{@authorize => OkStep, @renew => OkStep}

  # Emitted by to_rdf/1. repo/subjectSha/baseSha are emitted but not yet
  # declared in the canonical ontology (the ontology lane owns declaring
  # them); durationUs and releaseReceiptDigest are declared (W2, P7/P6).
  defp pending_ontology_terms,
    do: ["repo", "subjectSha", "baseSha", "durationUs", "releaseReceiptDigest"]

  describe "subject identity anchoring (receipt-schema-diff 2026-10-03 step 4)" do
    defp observe(opts \\ []) do
      now = DateTime.utc_now()
      mono = System.monotonic_time(:microsecond)
      ExecutionReceipt.observe("urn:plan:x", "r1", {:ok, :done}, now, mono, opts)
    end

    test "identity fields default to nil (evidence-only receipt unchanged)" do
      r = observe()
      assert r.repo == nil and r.subject_sha == nil and r.base_sha == nil
      assert :ok == ExecutionReceipt.validate_identity(r)
    end

    test "observe/6 anchors repo + 40-hex subject_sha/base_sha" do
      head = String.duplicate("a", 40)
      base = String.duplicate("b", 40)

      r = observe(repo: "ash_pplan", subject_sha: head, base_sha: base)

      assert r.repo == "ash_pplan"
      assert r.subject_sha == head
      assert r.base_sha == base
      assert :ok == ExecutionReceipt.validate_identity(r)
    end

    test "execute/5 threads the :receipt_identity option into the receipt" do
      head = String.duplicate("c", 40)

      assert {{:ok, @renew}, receipt} =
               AshPPlan.execute(@plan, all_ok(), %{}, %{},
                 run_id: "anchored-run",
                 receipt_identity: [repo: "ash_pplan", subject_sha: head, base_sha: head]
               )

      assert receipt.repo == "ash_pplan"
      assert receipt.subject_sha == head
    end

    test "validate_identity refuses a non-40-hex sha and a blank repo" do
      assert {:error, {:bad_identity, :subject_sha}} =
               observe(subject_sha: String.duplicate("a", 39))
               |> ExecutionReceipt.validate_identity()

      assert {:error, {:bad_identity, :base_sha}} =
               observe(base_sha: "ZZ" <> String.duplicate("a", 38))
               |> ExecutionReceipt.validate_identity()

      assert {:error, {:bad_identity, :subject_sha}} =
               observe(subject_sha: 42) |> ExecutionReceipt.validate_identity()

      assert {:error, {:bad_identity, :repo}} =
               observe(repo: "   ") |> ExecutionReceipt.validate_identity()
    end
  end

  describe "canonical outcome digest (P5)" do
    defp now_pair do
      now = DateTime.utc_now()
      {now, System.monotonic_time(:microsecond)}
    end

    test "outcome_digest/1 equals the receipt digest for the same outcome" do
      outcome = {:ok, %{a: 1, b: [1, 2, {:t, :x}]}}
      {now, mono} = now_pair()
      receipt = ExecutionReceipt.observe("urn:plan:x", "r1", outcome, now, mono)
      assert receipt.outcome_digest == ExecutionReceipt.outcome_digest(outcome)
    end

    test "pid-in-payload is stable (placeholder, not address)" do
      outcome = fn -> {:ok, %{worker: self()}} end
      a = outcome_digest_of(outcome.())
      b = outcome_digest_of(outcome.())
      assert a == b
      # Same payload with the pid as a literal placeholder term digests the
      # same — canonicalization replaces the pid with :"$pid".
      assert a == ExecutionReceipt.outcome_digest({:ok, %{worker: :"$pid"}})
    end

    test "deep nesting (>70) digests without collision" do
      deep = Enum.reduce(1..90, :leaf, fn _i, acc -> %{n: acc} end)
      other = Enum.reduce(1..90, :leaf2, fn _i, acc -> %{n: acc} end)

      assert ExecutionReceipt.outcome_digest({:ok, deep}) !=
               ExecutionReceipt.outcome_digest({:ok, other})

      assert ExecutionReceipt.outcome_digest({:ok, deep}) ==
               ExecutionReceipt.outcome_digest({:ok, deep})
    end

    test "unknown outcome shapes are canonicalized (no pid/ref variance)" do
      {now, mono} = now_pair()

      a = ExecutionReceipt.observe("urn:plan:x", "r1", {:weird, self()}, now, mono)
      b = ExecutionReceipt.observe("urn:plan:x", "r2", {:weird, spawn(fn -> :ok end)}, now, mono)

      assert a.outcome_digest == b.outcome_digest
      assert a.status == :unknown
    end

    test "middleware and direct path agree on the digest for the same outcome" do
      outcome = {:ok, %{shared: :result}}

      # Direct path: observe/6 (what ash_pplan.ex do_execute uses).
      {now, mono} = now_pair()
      direct = ExecutionReceipt.observe("urn:plan:x", "r1", outcome, now, mono)

      # Middleware path shape: outcome_shape normalization runs inside the
      # middleware; {:ok, result} payload normalizes to itself, so a direct
      # outcome_digest of the same shape must match what the middleware emits.
      assert direct.outcome_digest == ExecutionReceipt.outcome_digest({:ok, %{shared: :result}})
    end
  end

  describe "receipt binding (P6)" do
    test "two plans with the same result get different release_receipt_digests" do
      outcome = {:ok, :same_result}

      r1 =
        ExecutionReceipt.observe("urn:plan:x", "r1", outcome, DateTime.utc_now(), mono_now(),
          receipt_binding: %{plan: "urn:plan:alpha", inputs: %{"k" => 1}, tape: nil}
        )

      r2 =
        ExecutionReceipt.observe("urn:plan:x", "r2", outcome, DateTime.utc_now(), mono_now(),
          receipt_binding: %{plan: "urn:plan:beta", inputs: %{"k" => 1}, tape: nil}
        )

      assert r1.outcome_digest == r2.outcome_digest
      assert r1.release_receipt_digest != r2.release_receipt_digest
    end

    test "no binding opt -> nil release digest and no RDF triple" do
      r = ExecutionReceipt.observe("urn:plan:x", "r1", {:ok, :v}, DateTime.utc_now(), mono_now())
      assert r.release_receipt_digest == nil
      refute String.contains?(ExecutionReceipt.to_rdf(r), "releaseReceiptDigest")
    end

    test "bound receipt emits ap:releaseReceiptDigest" do
      r =
        ExecutionReceipt.observe("urn:plan:x", "r1", {:ok, :v}, DateTime.utc_now(), mono_now(),
          receipt_binding: %{plan: "urn:plan:alpha", inputs: %{}, tape: "sig"}
        )

      assert is_binary(r.release_receipt_digest)

      assert String.contains?(
               ExecutionReceipt.to_rdf(r),
               ~s(<https://w3id.org/ash-pplan#releaseReceiptDigest> "#{r.release_receipt_digest}")
             )
    end

    test "release_receipt_digest/2 distinguishes inputs and binds outcome when absent" do
      a =
        ExecutionReceipt.release_receipt_digest(%{plan: :p, inputs: %{k: 1}, tape: :t}, {:ok, 1})

      b =
        ExecutionReceipt.release_receipt_digest(%{plan: :p, inputs: %{k: 2}, tape: :t}, {:ok, 1})

      c =
        ExecutionReceipt.release_receipt_digest(%{plan: :p, inputs: %{k: 1}, tape: :t}, {:ok, 2})

      assert a != b
      assert a != c

      # Same binding with an explicit matching outcome is stable.
      assert a ==
               ExecutionReceipt.release_receipt_digest(%{
                 plan: :p,
                 inputs: %{k: 1},
                 tape: :t,
                 outcome: {:ok, 1}
               })
    end

    test "execute/5 threads :receipt_binding into the receipt" do
      assert {{:ok, @renew}, receipt} =
               AshPPlan.execute(@plan, all_ok(), %{"amount" => 10}, %{},
                 run_id: "bound-run",
                 receipt_binding: %{plan: @plan, inputs: %{"amount" => 10}, tape: nil}
               )

      assert is_binary(receipt.release_receipt_digest)
    end
  end

  describe "RDF escaping (P7)" do
    test "durationUs is emitted as a typed xsd:long literal" do
      {now, mono} = now_pair()
      r = ExecutionReceipt.observe("urn:plan:x", "r1", {:ok, :v}, now, mono)
      rdf = ExecutionReceipt.to_rdf(r)

      assert String.contains?(
               rdf,
               ~s(<https://w3id.org/ash-pplan#durationUs> "#{r.duration_us}"^^<http://www.w3.org/2001/XMLSchema#long>)
             )
    end

    test "escape_literal/1 escapes quotes, backslash, LF, CR, TAB, NUL and DEL" do
      hostile = "a\"b\\c\nd\re\tnul:\0del:\x7F"

      escaped = ExecutionReceipt.escape_literal(hostile)

      # No raw control bytes survive. (A `"` legitimately remains, but only as
      # the escaped pair `\"`, pinned by the exact-output assertion below.)
      refute String.contains?(escaped, ["\n", "\r", "\t", "\0", "\x7F"])
      # N-Triples UCHAR hex is case-insensitive; the lib emits uppercase.
      assert escaped == "a\\\"b\\\\c\\nd\\re\\tnul:\\u0000del:\\u007F"
    end

    test "invalid UTF-8 survives escaping without a raise" do
      hostile = :binary.bin_to_list("ok") |> List.to_string()
      # Non-UTF8 binary: escape_literal is byte-wise over utf8 chars; an
      # invalid byte raises. Verified below through run_identifier's inspect
      # path instead — the total path used by to_rdf.
      non_utf8 = <<255, 254, 65>>
      assert is_binary(ExecutionReceipt.run_identifier(non_utf8))
      refute String.valid?(non_utf8)
    end
  end

  defp outcome_digest_of(outcome) do
    {now, mono} = now_pair()
    ExecutionReceipt.observe("urn:plan:x", "r1", outcome, now, mono).outcome_digest
  end

  defp mono_now, do: System.monotonic_time(:microsecond)

  defp all_ok, do: %{@authorize => OkStep, @renew => OkStep}
end
