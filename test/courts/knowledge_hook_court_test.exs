defmodule AshPPlan.Courts.KnowledgeHookCourtTest do
  @moduledoc """
  Zero-mock Knowledge Hook court: positive admission gates paired 1:1 with Red Witnesses
  `RW-HP-01..RW-HP-08`. Every witness runs real compiled modules against the real sealed
  manifest `priv/manifests/hook_dispatch.toml`, the real pinned graphs, and real SHA-512
  receipts. No mocks, no sleeps.
  """

  use ExUnit.Case, async: false

  import Bitwise, only: [bxor: 2]

  alias AshPPlan.Chronon.DflssDmedi
  alias AshPPlan.Hooks.{Enforcement, Manifest, PccfV2Gate, Pipeline, Quarantine}
  alias AshPPlan.Planlaw.Codec

  defmodule Comp do
    @moduledoc false
    def undo(agent, id), do: Agent.update(agent, &[id | &1])
    def fail(_id), do: :error
  end

  @hook %{
    id: "urn:uuid:7d0c6f0e-0000-4000-8000-000000000001",
    iri: "urn:oid:1.3.6.1.4.1.0.20.40.10",
    tier: :ring0,
    engines: ["SHACL-AllConform", "ASK"],
    mode: :block,
    inputs: [:g_tbox, :g_charter, :g_design, :g_verdict],
    ticks: 8,
    ui: %{literals: ["Appeal"], targets: [{48, 48}]}
  }

  defp receipt do
    {:ok, r} = PccfV2Gate.seal_phase0("seed", "deontic-header")
    r
  end

  # Receipt sealed over the (hook id, epoch, :admit) seed, as `Pipeline.evaluate/3` requires.
  defp bound_receipt(hook_id, epoch) when is_integer(epoch) and epoch >= 0 do
    {:ok, r} =
      PccfV2Gate.seal_phase0(Pipeline.verdict_seed(hook_id, epoch, :admit), "deontic-header")

    r
  end

  defp bound_receipt(_hook_id, _epoch), do: receipt()

  defp candidate(overrides \\ %{}) do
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

    Map.put_new_lazy(merged, :receipt, fn -> bound_receipt(@hook.id, merged.epoch) end)
  end

  defp flip(bin, byte_index, mask \\ 1) do
    <<pre::binary-size(^byte_index), b, post::binary>> = bin
    <<pre::binary, bxor(b, mask), post::binary>>
  end

  # -- positive gates --------------------------------------------------------

  describe "positive gates" do
    test "P-01 hook registers and the sealed manifest verifies" do
      assert {:ok, registered} = Pipeline.register_hook(@hook)
      assert registered.warnings == []
      assert {:ok, %{"orchestrator" => %{"ring1_owner" => "ash_pplan"}}} = Manifest.verify()
    end

    test "P-02 compliant transition on a repair-mode hook is ADMITted with a bounded delta" do
      {:ok, hook} = Pipeline.register_hook(%{@hook | mode: :repair})

      assert {:admit, %{delta: [_], mutated: true, epoch: 1}} =
               Pipeline.dispatch(hook, candidate(), last_epoch: 0)
    end

    test "block-mode hook on an admitting candidate refuses :blocked_by_hook_mode with zero delta" do
      {:ok, hook} = Pipeline.register_hook(@hook)

      assert {:refuse,
              %{
                hook: "urn:uuid:7d0c6f0e-0000-4000-8000-000000000001",
                epoch: 1,
                reason: :blocked_by_hook_mode
              } = d} =
               Pipeline.dispatch(hook, candidate(), last_epoch: 0)

      refute Map.has_key?(d, :delta)
      refute Map.has_key?(d, :mutated)
    end

    test "P-03 PARTIAL and REFUSE come from Ring 0 and are never upgraded" do
      {:ok, hook} = Pipeline.register_hook(@hook)

      assert {:partial,
              %{
                hook: "urn:uuid:7d0c6f0e-0000-4000-8000-000000000001",
                epoch: 1
              } = partial_detail} =
               Pipeline.evaluate(hook, candidate(%{ring0_verdict: :partial}), last_epoch: 0)

      refute Map.has_key?(partial_detail, :code)

      assert {:refuse,
              %{
                hook: "urn:uuid:7d0c6f0e-0000-4000-8000-000000000001",
                epoch: 1
              } = refuse_detail} =
               Pipeline.evaluate(hook, candidate(%{ring0_verdict: :refuse}), last_epoch: 0)

      refute Map.has_key?(refuse_detail, :code)
    end

    test "P-04 all five enforcement modes run" do
      assert {:ok, %{mutated: false}} = Enforcement.enforce(:block, [])
      assert {:ok, %{annotations: [:v]}} = Enforcement.enforce(:annotate, violation: :v)
      assert {:ok, %{delta: [_]}} = Enforcement.enforce(:repair, triples: [{"s", "p", "o"}])

      {:ok, agent} = Agent.start_link(fn -> [] end)
      steps = for id <- [:a, :b, :c], do: %{id: id, compensator: {Comp, :undo, [agent]}}

      assert {:ok, %{compensated: [:c, :b, :a]}} =
               Enforcement.enforce(:saga_rollback,
                 steps: steps,
                 allowed_compensators: [{Comp, :undo}]
               )

      assert Agent.get(agent, & &1) == [:a, :b, :c]

      lease = Quarantine.issue_lease(:g_quarantine, 1)

      assert {:ok, %{sink: :g_quarantine}} =
               Enforcement.enforce(:quarantine, lease: lease, record: "urn:uuid:r")
    end

    test "P-05 ladder and seal verify; both profiles accept their own primitives" do
      assert {:ok, %{ladder: rungs}} = PccfV2Gate.verify(receipt())
      assert length(rungs) == 8
      assert :ok = PccfV2Gate.check_profile(0x0014, ["SHA-384", "HKDF-SHA-512", "LMS"])
      assert :ok = PccfV2Gate.check_profile(0x0015, ["SLH-DSA", "SHA-512"])
    end
  end

  # -- Red Witnesses ---------------------------------------------------------

  describe "RW-HP-01 tick and CONSTRUCT8 bounds, Ring 0 duckdb" do
    test "9-triple CONSTRUCT refuses 0xE20D; 8 triples are admitted" do
      nine = for i <- 1..9, do: {"s#{i}", "p", "o"}
      assert {:error, 0xE20D} = Enforcement.enforce(:repair, triples: nine)
      assert {:ok, %{delta: d}} = Enforcement.enforce(:repair, triples: Enum.take(nine, 8))
      assert length(d) == 8
    end

    test "9 ticks refuse 0xE20D; duckdb in a Ring 0 hook refuses 0xE304" do
      assert {:error, 0xE20D} = Pipeline.register_hook(%{@hook | ticks: 9})

      assert {:error, 0xE304} =
               Pipeline.register_hook(%{@hook | engines: ["SHACL-AllConform", "DuckDB"]})

      assert {:ok, %{tier: :ring1, engines: ["duckdb"], warnings: []}} =
               Pipeline.register_hook(%{@hook | tier: :ring1, engines: ["duckdb"]})
    end

    test "queue beyond 1 MiB refuses 0xE210" do
      {:ok, hook} = Pipeline.register_hook(@hook)

      assert {:refuse, %{code: 0xE210}} =
               Pipeline.evaluate(hook, candidate(%{queue_bytes: 1_048_577}), last_epoch: 0)
    end
  end

  describe "RW-HP-02 profile isolation" do
    test "SLH-DSA in 0x0014 refuses 0xE824; SHA-256 and ML-KEM-768 refuse 0xE820" do
      assert {:error, 0xE824} = PccfV2Gate.check_profile(0x0014, ["SHA-512", "SLH-DSA"])
      assert {:error, 0xE820} = PccfV2Gate.check_profile(0x0014, ["SHA-256"])
      assert {:error, 0xE820} = PccfV2Gate.check_profile(0x0014, ["ML-KEM-768"])
      assert {:error, 0xE824} = PccfV2Gate.check_mix([0x0014, 0x0015])
      assert {:error, :empty_primitives} = PccfV2Gate.check_profile(0x0014, [])
      assert {:error, :empty_primitives} = PccfV2Gate.check_profile(0x0015, [])
    end

    test "downgrade reaches the pipeline as REFUSE with zero delta" do
      {:ok, hook} = Pipeline.register_hook(@hook)

      assert {:refuse, %{code: 0xE820} = d} =
               Pipeline.dispatch(hook, candidate(%{primitives: ["SHA-256"]}), last_epoch: 0)

      refute Map.has_key?(d, :delta)
    end
  end

  describe "RW-HP-03 one-bit flips" do
    test "flipping 1 bit anywhere in the 768 B receipt refuses 0xE607" do
      r = receipt()
      assert byte_size(r) == 768
      assert binary_part(r, 0x200, 8) == <<"PCCFV2", 0, 0>>

      for i <- [0, 63, 64, 511, 512, 0x2BF, 0x2C0, 0x2FF] do
        assert {:error, 0xE607} = PccfV2Gate.verify(flip(r, i)), "offset #{i}"
      end

      assert {:error, 0xE607} = PccfV2Gate.verify(binary_part(r, 0, 767))
    end

    @tag :tmp_dir
    test "flipping 1 bit in the manifest or a pinned graph refuses 0xE811", %{tmp_dir: tmp} do
      content = File.read!(Manifest.default_path())
      graph = File.read!(Path.join(Manifest.root(), "priv/ontology/knowledge_hooks.ttl"))
      root_ttl = File.read!(Path.join(Manifest.root(), "ontology.ttl"))

      File.mkdir_p!(Path.join(tmp, "priv/ontology"))
      File.write!(Path.join(tmp, "priv/ontology/knowledge_hooks.ttl"), graph)
      File.write!(Path.join(tmp, "ontology.ttl"), root_ttl)

      # positive control on the copied tree
      assert {:ok, _} = Manifest.verify_content(content, root: tmp)

      # flip a digest character in the manifest text
      {idx, _} = :binary.match(content, "sha512:")
      assert {:error, 0xE811} = Manifest.verify_content(flip(content, idx + 8), root: tmp)

      # flip one bit in the pinned overlay graph
      File.write!(Path.join(tmp, "priv/ontology/knowledge_hooks.ttl"), flip(graph, 10))
      assert {:error, 0xE811} = Manifest.verify_content(content, root: tmp)
    end

    test "missing manifest refuses 0xE811 through evaluate" do
      {:ok, hook} = Pipeline.register_hook(@hook)

      assert {:refuse, %{code: 0xE811}} =
               Pipeline.evaluate(hook, candidate(),
                 last_epoch: 0,
                 manifest_path: "/nonexistent/hook_dispatch.toml"
               )
    end

    test "skipping manifest verification refuses :manifest_verification_required" do
      {:ok, hook} = Pipeline.register_hook(@hook)

      assert {:refuse,
              %{
                hook: "urn:uuid:7d0c6f0e-0000-4000-8000-000000000001",
                code: :manifest_verification_required
              }} =
               Pipeline.dispatch(hook, candidate(), last_epoch: 0, verify_manifest: false)
    end
  end

  describe "RW-HP-04 stale CAS epoch" do
    test "equal or lower epoch refuses 0xE201 with zero delta" do
      {:ok, hook} = Pipeline.register_hook(@hook)

      for e <- [5, 4, 0] do
        assert {:refuse, %{code: 0xE201} = d} =
                 Pipeline.dispatch(hook, candidate(%{epoch: e}), last_epoch: 5)

        refute Map.has_key?(d, :delta)
      end

      assert {:admit, %{hook: "urn:uuid:7d0c6f0e-0000-4000-8000-000000000001", epoch: 6}} =
               Pipeline.evaluate(hook, candidate(%{epoch: 6}), last_epoch: 5)
    end
  end

  describe "RW-HP-05 uncompensated Saga" do
    test "step without compensator or with failing compensator refuses 0xE302" do
      assert {:error, 0xE302} = Enforcement.enforce(:saga_rollback, steps: [%{id: :a}])

      assert {:error, 0xE302} =
               Enforcement.enforce(:saga_rollback,
                 steps: [%{id: :a, compensator: {Comp, :fail, []}}],
                 allowed_compensators: [{Comp, :fail}]
               )

      assert {:error, 0xE302} = Enforcement.enforce(:saga_rollback, steps: :not_a_list)
    end
  end

  describe "RW-HP-06 accessible projection" do
    test "raw HEEx literal, WebGPU canvas and sub-24px target are refused" do
      ui = fn u -> %{@hook | ui: u} end

      assert {:error, :str_literal_forbidden} =
               Pipeline.register_hook(ui.(%{literals: ["~H\"<div>x</div>\""]}))

      assert {:error, :normative_gpu_ui_forbidden} =
               Pipeline.register_hook(ui.(%{renderer: :webgpu}))

      assert {:error, :target_below_statutory_floor} =
               Pipeline.register_hook(ui.(%{targets: [{48, 23}]}))

      assert {:ok, %{warnings: [:below_house_floor_48px]}} =
               Pipeline.register_hook(ui.(%{targets: [{30, 30}]}))

      assert {:ok, %{warnings: []}} = Pipeline.register_hook(ui.(%{targets: [{48, 48}]}))
    end

    test "malformed UI shapes refuse with typed atoms instead of crashing" do
      ui = fn u -> %{@hook | ui: u} end

      assert {:error, :normative_gpu_ui_forbidden} =
               Pipeline.register_hook(ui.(%{renderer: "webgpu"}))

      assert {:error, :malformed_renderer} = Pipeline.register_hook(ui.(%{renderer: 42}))
      assert {:error, :non_binary_literal} = Pipeline.register_hook(ui.(%{literals: [42]}))
      assert {:error, :malformed_target} = Pipeline.register_hook(ui.(%{targets: [32]}))
    end
  end

  describe "RW-HP-07 ontology hygiene and quarantine boundary" do
    test "dcat and private http IRIs refuse 0xE301" do
      for iri <- [
            "http://www.w3.org/ns/dcat#Dataset",
            "https://example.com/hook/1",
            "dcat:Dataset",
            "hook-1"
          ] do
        assert {:error, 0xE301} = Pipeline.register_hook(%{@hook | iri: iri}), iri
      end
    end

    test "G_QUARANTINE as an admission input refuses 0xE409" do
      assert {:error, 0xE409} = Quarantine.admission_read(:g_quarantine)

      assert {:error, 0xE409} =
               Pipeline.register_hook(%{@hook | inputs: [:g_tbox, :g_quarantine]})

      assert :ok = Quarantine.admission_inputs(Quarantine.graphs() -- [:g_quarantine])

      assert {:error, :empty_hooks} = Pipeline.register_hook(%{@hook | inputs: []})
    end

    test "offload lease must sink to G_QUARANTINE and keep its seal" do
      good = Quarantine.issue_lease(:g_quarantine, 3)

      assert {:ok, %{version: "P28-SIL v3.0", sink: :g_quarantine, epoch: 3, seal: <<_::512>>}} =
               Quarantine.validate_lease(good)

      assert {:error, 0xE409} = Quarantine.validate_lease(Quarantine.issue_lease(:g_tbox, 3))
      assert {:error, :lease_seal_mismatch} = Quarantine.validate_lease(%{good | epoch: 4})

      assert {:error, 0xE409} =
               Enforcement.enforce(:quarantine,
                 lease: Quarantine.issue_lease(:g_verdict, 1),
                 record: "r"
               )
    end
  end

  describe "RW-HP-08 anti-vacuity" do
    test "exit-0 Red Witness, mutating witness or mocked collaborator refuses 0xE812" do
      ok = %{positive_exit: 0, red_exit: 1, mutated: false, collaborators: :real}
      assert :ok = Pipeline.check_witness(ok)
      assert {:error, 0xE812} = Pipeline.check_witness(%{ok | red_exit: 0})
      assert {:error, 0xE812} = Pipeline.check_witness(%{ok | mutated: true})
      assert {:error, 0xE812} = Pipeline.check_witness(%{ok | collaborators: :mock})
      assert {:error, 0xE812} = Pipeline.check_witness(%{positive_exit: 0})
    end

    test "hook sources contain no executable sleeps" do
      sources =
        Manifest.root()
        |> Path.join("lib/ash_pplan/hooks/*.ex")
        |> Path.wildcard()
        |> Enum.map(&File.read!/1)

      assert length(sources) >= 5

      for src <- sources do
        refute src =~ ~r/(:timer\.sleep|Process\.sleep)(\s|\()/
      end
    end
  end

  describe "AP-02 receipt hygiene and 0xE811 Red Witness" do
    test "non-archive receipts outside the 3-file frozen v26.12.18 allowlist contain zero [projection_seal]" do
      root = Manifest.root()

      frozen_allowlist = [
        "receipts/release_v26_12_18_phase0.toml",
        "receipts/wave_W0_seal.toml",
        "receipts/wave_v26_12_18_A_seal.toml"
      ]

      for rel <- frozen_allowlist do
        path = Path.join(root, rel)
        assert File.regular?(path), "missing frozen allowlist receipt: #{rel}"

        assert File.read!(path) =~ ~r/^\s*\[projection_seal\]\s*(?:#.*)?$/m,
               "expected frozen [projection_seal] in #{rel}"
      end

      receipt_files =
        root
        |> Path.join("receipts/**/*.toml")
        |> Path.wildcard()
        |> Enum.reject(&String.contains?(&1, "/receipts/archive/"))
        |> Enum.map(&Path.relative_to(&1, root))
        |> Enum.sort()

      assert receipt_files != []

      for rel <- receipt_files -- frozen_allowlist do
        raw = File.read!(Path.join(root, rel))

        refute raw =~ ~r/^\s*\[projection_seal\]\s*(?:#.*)?$/m,
               "unexpected [projection_seal] in non-allowlisted receipt: #{rel}"
      end

      elixir = System.find_executable("elixir")
      assert is_binary(elixir)
      script = Path.join(root, "scripts/hook_court_static.exs")

      {out, code} = System.cmd(elixir, [script, "receipts"], stderr_to_stdout: true)
      assert code == 0, "hook_court_static.exs receipts failed (#{code}): #{out}"
    end

    @tag :tmp_dir
    test "Red Witness: non-allowlisted receipt with [projection_seal] refuses 0xE811", %{
      tmp_dir: tmp
    } do
      root = Manifest.root()
      elixir = System.find_executable("elixir")
      assert is_binary(elixir)
      script = Path.join(root, "scripts/hook_court_static.exs")

      {flip_out, flip_code} =
        System.cmd(elixir, [script, "receipt_flip"], stderr_to_stdout: true)

      assert flip_code != 0
      assert flip_out =~ "0xE811"

      valid_receipt = valid_stage4_receipt()
      valid_path = Path.join(tmp, "valid_stage4.toml")
      forged_path = Path.join(tmp, "forged_stage4.toml")
      File.write!(valid_path, valid_receipt)
      File.write!(forged_path, valid_receipt <> "\n[projection_seal]\nforged = true\n")

      {valid_out, valid_code} =
        System.cmd(elixir, [script, "verify_receipt", valid_path], stderr_to_stdout: true)

      assert valid_code == 0,
             "expected valid Stage 4 receipt to pass (#{valid_code}): #{valid_out}"

      {forged_out, forged_code} =
        System.cmd(elixir, [script, "verify_receipt", forged_path], stderr_to_stdout: true)

      assert forged_code != 0
      assert forged_out =~ "0xE811"
      assert forged_out =~ "[projection_seal]"
    end

    @tag :tmp_dir
    test "Red Witness: verify_receipt rejects gate, count, crypto_mode, and resolved_codes mutants",
         %{tmp_dir: tmp} do
      root = Manifest.root()
      elixir = System.find_executable("elixir")
      assert is_binary(elixir)
      script = Path.join(root, "scripts/hook_court_static.exs")

      base = valid_stage4_receipt()
      base_path = Path.join(tmp, "base_valid.toml")
      File.write!(base_path, base)

      {base_out, base_code} =
        System.cmd(elixir, [script, "verify_receipt", base_path], stderr_to_stdout: true)

      assert base_code == 0, "expected baseline receipt to pass (#{base_code}): #{base_out}"

      mutants = [
        {"gate_exit_nonzero", String.replace(base, "exit = 0", "exit = 1")},
        {"gates_passed_mismatch", String.replace(base, "gates_passed = 1", "gates_passed = 0")},
        {"disallowed_crypto_mode_b3",
         String.replace(
           base,
           ~s(crypto_mode = "SHA-512-CHAIN-PHASE0"),
           ~s(crypto_mode = ") <> "BLAKE" <> ~s(3")
         )},
        {"disallowed_crypto_mode_other",
         String.replace(
           base,
           ~s(crypto_mode = "SHA-512-CHAIN-PHASE0"),
           ~s(crypto_mode = "INSECURE_HASH_MODE")
         )},
        {"empty_resolved_codes",
         String.replace(base, ~s(resolved_codes = ["AP-01"]), "resolved_codes = []")}
      ]

      for {label, content} <- mutants do
        mutant_path = Path.join(tmp, "#{label}.toml")
        File.write!(mutant_path, content)

        {out, code} =
          System.cmd(elixir, [script, "verify_receipt", mutant_path], stderr_to_stdout: true)

        assert code != 0, "expected mutant #{label} to be refused, got exit 0: #{out}"
        assert out =~ ~r/0xE[0-9A-F]{3}/i, "expected refusal code for #{label}, got: #{out}"
      end
    end

    @tag :live_receipt
    test "receipts/knowledge_hook_court_phase0.toml satisfies Stage 4 receipt discipline" do
      root = Manifest.root()
      receipt_path = Path.join(root, "receipts/knowledge_hook_court_phase0.toml")

      assert File.regular?(receipt_path), "missing live receipt: #{receipt_path}"

      raw = File.read!(receipt_path)
      assert raw =~ ~r/^\s*\[receipt_meta\]\s*$/m
      assert raw =~ ~r/^\s*\[execution_discipline\]\s*$/m
      assert raw =~ ~r/^\s*\[aporia_court_summary\]\s*$/m
      assert raw =~ ~r/^\s*verifier_script\s*=\s*"bin\/hook-court"\s*(?:#.*)?$/m
      assert raw =~ ~r/^\s*pos_passed\s*=\s*\d+\s*(?:#.*)?$/m
      assert raw =~ ~r/^\s*rw_passed\s*=\s*\d+\s*(?:#.*)?$/m
      assert raw =~ ~r/^\s*anti_cheat_scan\s*=\s*"[^"]+"\s*(?:#.*)?$/m
      assert raw =~ ~r/^\s*verdict\s*=\s*"DRY_RUN_INTENT_ONLY"\s*(?:#.*)?$/m
      assert raw =~ ~r/^\s*ga_eligible\s*=\s*false\s*(?:#.*)?$/m
      assert raw =~ ~r/^\s*pushed\s*=\s*false\s*(?:#.*)?$/m
      assert raw =~ ~r/^\s*pre_push_guard\s*=\s*"AUTONOMOUS_PUSH_FORBIDDEN"\s*(?:#.*)?$/m
      refute raw =~ ~r/^\s*\[projection_seal\]\s*(?:#.*)?$/m
      refute raw =~ "/tmp/"

      elixir = System.find_executable("elixir")
      assert is_binary(elixir)
      script = Path.join(root, "scripts/hook_court_static.exs")

      {out, code} =
        System.cmd(elixir, [script, "verify_receipt", receipt_path], stderr_to_stdout: true)

      assert code == 0, "verify_receipt failed (#{code}): #{out}"
    end
  end

  describe "fail-closed explore hold, manifest flag, registration and graph inputs" do
    test "malformed or explore-intent gamma fields refuse 0xE550; sound ones admit" do
      {:ok, hook} = Pipeline.register_hook(@hook)

      # positive controls
      assert {:admit, _} = Pipeline.evaluate(hook, candidate(%{gamma_ep: 0}), last_epoch: 0)

      assert {:admit, _} =
               Pipeline.evaluate(hook, candidate(%{gamma_ep: 2, req_gamma: 1}), last_epoch: 0)

      for bad <- [
            %{gamma_ep: -1},
            %{gamma_ep: 0.0},
            %{gamma_ep: nil},
            %{req_gamma: "1"},
            %{req_gamma: 0.5},
            %{req_gamma: -1},
            %{explore: "true"},
            %{explore: 1},
            %{gamma_ep: 0, req_gamma: 1},
            %{explore: true}
          ] do
        assert {:refuse, %{code: 0xE550}} =
                 Pipeline.evaluate(hook, candidate(bad), last_epoch: 0),
               inspect(bad)
      end
    end

    test "only verify_manifest === true runs the gate; every other value refuses" do
      {:ok, hook} = Pipeline.register_hook(@hook)

      assert {:admit, _} =
               Pipeline.evaluate(hook, candidate(), last_epoch: 0, verify_manifest: true)

      for v <- [:skip, "false", 0, 1, false, nil] do
        assert {:refuse, %{code: :manifest_verification_required}} =
                 Pipeline.evaluate(hook, candidate(), last_epoch: 0, verify_manifest: v),
               inspect(v)
      end
    end

    test "Chronon.Gate.evaluate_knowledge_hook/3 registers before evaluating" do
      alias AshPPlan.Chronon.Gate

      assert {:admit, %{epoch: 1}} =
               Gate.evaluate_knowledge_hook(@hook, candidate(), last_epoch: 0)

      assert {:refuse, %{code: 0xE301}} =
               Gate.evaluate_knowledge_hook(
                 %{@hook | iri: "https://example.com/hook"},
                 candidate(),
                 last_epoch: 0
               )

      assert {:refuse, %{code: 0xE304}} =
               Gate.evaluate_knowledge_hook(%{@hook | engines: ["duckdb"]}, candidate(),
                 last_epoch: 0
               )

      assert {:refuse, %{hook: nil, code: :malformed_hook}} =
               Gate.evaluate_knowledge_hook(:not_a_map, candidate(), last_epoch: 0)
    end

    test "Quarantine.admission_inputs/1 refuses non-list input instead of crashing" do
      assert :ok = Quarantine.admission_inputs([:g_tbox, :g_charter])
      assert {:error, 0xE101} = Quarantine.admission_inputs(nil)
      assert {:error, 0xE101} = Quarantine.admission_inputs(%{g_tbox: true})
      assert {:error, 0xE101} = Quarantine.admission_inputs([])
    end
  end

  describe "ring0 verdict binding (no self-attested admit)" do
    test "receipt sealed for another hook, epoch or verdict is refused; the bound one admits" do
      {:ok, hook} = Pipeline.register_hook(@hook)
      other = "urn:uuid:7d0c6f0e-0000-4000-8000-0000000000ff"

      # positive control: receipt bound to (hook id, epoch 3, :admit)
      assert {:admit, %{epoch: 3}} =
               Pipeline.evaluate(hook, candidate(%{epoch: 3}), last_epoch: 2)

      # negative: valid 768 B receipts bound to a different hook, epoch, or verdict
      for foreign <- [
            bound_receipt(other, 3),
            bound_receipt(@hook.id, 4),
            elem(
              PccfV2Gate.seal_phase0(
                Pipeline.verdict_seed(@hook.id, 3, :partial),
                "deontic-header"
              ),
              1
            ),
            receipt()
          ] do
        assert {:refuse, %{code: :seed_digest_mismatch}} =
                 Pipeline.evaluate(hook, candidate(%{epoch: 3, receipt: foreign}), last_epoch: 2)
      end
    end

    test "AshPPlan.evaluate_hook/3 and dispatch_hook/3 delegate to the pipeline" do
      {:ok, hook} = Pipeline.register_hook(%{@hook | mode: :repair})

      assert {:admit, %{epoch: 1}} = AshPPlan.evaluate_hook(hook, candidate(), last_epoch: 0)

      assert {:admit, %{delta: [{"urn:uuid:a", "urn:uuid:b", "urn:uuid:c"}], mutated: true}} =
               AshPPlan.dispatch_hook(hook, candidate(), last_epoch: 0)

      assert {:refuse, %{code: 0xE201}} =
               AshPPlan.evaluate_hook(hook, candidate(), last_epoch: 1)
    end
  end

  describe "DEFCON sabotage witnesses (paired positive and negative controls)" do
    defp repin(content, key_prefix, path, bin) do
      digest = "sha512:" <> Manifest.sha512_hex(bin)

      content
      |> String.replace(~r/^#{key_prefix}_path = ".*"$/m, ~s(#{key_prefix}_path = "#{path}"))
      |> String.replace(
        ~r/^#{key_prefix}_sha512 = ".*"$/m,
        ~s(#{key_prefix}_sha512 = "#{digest}")
      )
    end

    @tag :tmp_dir
    test "manifest pin path traversal and symlink escape refuse 0xE811", %{tmp_dir: tmp} do
      content = File.read!(Manifest.default_path())
      graph = File.read!(Path.join(Manifest.root(), "priv/ontology/knowledge_hooks.ttl"))
      root_ttl = File.read!(Path.join(Manifest.root(), "ontology.ttl"))
      root = Path.join(tmp, "inner")
      File.mkdir_p!(Path.join(root, "priv/ontology"))
      File.write!(Path.join(root, "ontology.ttl"), root_ttl)
      File.write!(Path.join(tmp, "outside.ttl"), graph)

      # positive control: pin an in-root regular file with its true digest
      File.write!(Path.join(root, "priv/ontology/knowledge_hooks.ttl"), graph)
      assert {:ok, _} = Manifest.verify_content(content, root: root)

      # negative: the digest is correct for the outside file, only containment can refuse
      traversal = repin(content, "source_graph", "../outside.ttl", graph)
      assert traversal =~ ~s(source_graph_path = "../outside.ttl")
      assert {:error, 0xE811} = Manifest.verify_content(traversal, root: root)

      # negative: symlink inside the root pointing at a file with the correct digest
      link = Path.join(root, "priv/ontology/knowledge_hooks.ttl")
      File.rm!(link)
      File.ln_s!(Path.join(tmp, "outside.ttl"), link)
      assert {:error, 0xE811} = Manifest.verify_content(content, root: root)
    end

    test "Manifest.sha512_hex/1 matches the SHA-512 test vector" do
      assert Manifest.sha512_hex("") ==
               "cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce" <>
                 "47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e"
    end

    test "saga compensators outside the allowlist never run (0xE302)" do
      {:ok, agent} = Agent.start_link(fn -> [] end)
      step = %{id: :a, compensator: {Comp, :undo, [agent]}}

      # positive control: allowlisted compensator runs
      assert {:ok, %{compensated: [:a]}} =
               Enforcement.enforce(:saga_rollback,
                 steps: [step],
                 allowed_compensators: [{Comp, :undo}]
               )

      assert Agent.get(agent, & &1) == [:a]

      # negative: same step without allowlist, and an arbitrary MFA, are refused with no effect
      assert {:error, 0xE302} = Enforcement.enforce(:saga_rollback, steps: [step])

      assert {:error, 0xE302} =
               Enforcement.enforce(:saga_rollback,
                 steps: [%{id: 1, compensator: {System, :cmd, ["id", []]}}],
                 allowed_compensators: [{Comp, :undo}]
               )

      assert Agent.get(agent, & &1) == [:a]
    end

    test "empty triples are refused 0xE812 and modes/0 lists the five modes" do
      assert {:error, 0xE812} = Enforcement.enforce(:repair, triples: [{"", "", ""}])
      assert {:error, 0xE812} = Enforcement.enforce(:repair, triples: [{"s", "", "o"}])

      assert {:ok, %{delta: [{"s", "p", "o"}]}} =
               Enforcement.enforce(:repair, triples: [{"s", "p", "o"}])

      assert Enum.sort(Enforcement.modes()) ==
               Enum.sort([:block, :annotate, :repair, :saga_rollback, :quarantine])
    end

    test "PccfV2 seal refuses empty seed or header; seed-bound verify/2 binds the seed" do
      assert {:error, 0xE607} = PccfV2Gate.seal_phase0("", "h")
      assert {:error, 0xE607} = PccfV2Gate.seal_phase0("s", "")
      assert {:error, 0xE607} = PccfV2Gate.seal_phase0("", "")

      {:ok, env} = PccfV2Gate.seal_phase0("seed", "deontic-header")
      good = :crypto.hash(:sha512, "seed")
      assert {:ok, %{ladder: [^good | _]}} = PccfV2Gate.verify(env, good)

      assert {:error, :seed_digest_mismatch} =
               PccfV2Gate.verify(env, :crypto.hash(:sha512, "other"))

      assert {:error, :seed_digest_mismatch} = PccfV2Gate.verify(env, "short")
    end

    test "lease with a truncated seal refuses :lease_seal_mismatch" do
      lease = Quarantine.issue_lease(:g_quarantine, 2)
      assert {:ok, _} = Quarantine.validate_lease(lease)

      truncated = %{lease | seal: binary_part(lease.seal, 0, 32)}
      assert {:error, :lease_seal_mismatch} = Quarantine.validate_lease(truncated)
    end

    test "case-folded HTML literals, empty engines and non-allowlisted renderers are refused" do
      ui = fn u -> %{@hook | ui: u} end

      for lit <- [
            "<SCRIPT>alert(1)</SCRIPT>",
            "<DiV>x</DiV>",
            "<svg onload=x>",
            "<img src=x>",
            "~H\"\"\"x\"\"\""
          ] do
        assert {:error, :str_literal_forbidden} =
                 Pipeline.register_hook(ui.(%{literals: [lit]})),
               lit
      end

      assert {:ok, _} = Pipeline.register_hook(ui.(%{literals: ["Appeal the decision"]}))

      assert {:error, 0xE304} = Pipeline.register_hook(%{@hook | engines: []})

      assert {:error, :malformed_hook} =
               Pipeline.register_hook(%{@hook | tier: :ring1, engines: []})

      for r <- [:webgl, "webgl2", "gpu", :gpu_canvas] do
        assert {:error, :normative_gpu_ui_forbidden} =
                 Pipeline.register_hook(ui.(%{renderer: r})),
               inspect(r)
      end

      for r <- [:semantic_html, "OPFS_HTML", nil] do
        assert {:ok, _} = Pipeline.register_hook(ui.(%{renderer: r})), inspect(r)
      end
    end
  end

  describe "AP-03 refusal alignment (0xE301 and 0xE801)" do
    test "DflssDmedi.run_define_phase/3 refuses dcat and private http IRIs with 0xE301 and admits public IRIs" do
      tbox_pins = %{
        expected: %{g_tbox: "sha512:" <> String.duplicate("a", 128)},
        actual: %{g_tbox: "sha512:" <> String.duplicate("a", 128)}
      }

      lease_ctx = %{prev_epoch: 0, proposed_epoch: 1, now_sec: 100, expires_at_sec: 200}

      assert {:ok, %{state: :DEFINE_LOCKED, epoch: 1}} =
               DflssDmedi.run_define_phase(
                 tbox_pins,
                 %{
                   dcat_enabled: false,
                   predicate_iris: [
                     "http://www.w3.org/ns/prov#Plan",
                     "http://purl.org/net/p-plan#Step",
                     "https://spec.edmcouncil.org/fibo/ontology/FND/AgentsAndPeople/Agents/AutonomousAgent",
                     "urn:oid:1.3.6.1.4.1.0.20.41.10"
                   ]
                 },
                 lease_ctx
               )

      for dcat_charter <- [
            %{dcat_enabled: true, predicate_iris: ["http://www.w3.org/ns/prov#Plan"]},
            %{dcat_enabled: false, predicate_iris: ["http://www.w3.org/ns/dcat#Dataset"]},
            %{dcat_enabled: false, predicate_iris: ["http://WWW.W3.ORG/ns/dcat#Dataset"]},
            %{dcat_enabled: false, predicate_iris: ["dcat:Dataset"]}
          ] do
        assert {:error, :"0xE301", :dcat_disallowed} =
                 DflssDmedi.run_define_phase(tbox_pins, dcat_charter, lease_ctx)
      end

      for private_iri <- [
            "http://internal.corp/ontology#Hook",
            "https://private.example.com/ns/hook",
            "HTTP://evil.invalid/aporia",
            "HTTPS://evil.invalid/aporia",
            "Http://evil.invalid/aporia"
          ] do
        assert {:error, :"0xE301", :private_http_namespace} =
                 DflssDmedi.run_define_phase(
                   tbox_pins,
                   %{dcat_enabled: false, predicate_iris: [private_iri]},
                   lease_ctx
                 )
      end
    end

    test "Planlaw.Codec aligns 0xE301 (:ontology_hygiene) and 0xE801 (:unanchored_internal_syntax)" do
      assert Codec.refusal_name(0xE301) == :ontology_hygiene
      assert Codec.refusal_name(0xE801) == :unanchored_internal_syntax
      assert Codec.to_g_hex(0xE301) == :"0xE301"
      assert Codec.to_g_hex("0xE801") == :"0xE801"
      assert Codec.g_hex_string(0xE301) == "0xE301"
      assert Codec.g_hex_string(0xE801) == "0xE801"

      assert %{
               code: :"0xE301",
               code_int: 0xE301,
               hex: "0xE301",
               name: :ontology_hygiene,
               reason: :ontology_hygiene,
               graph: "G_HEX",
               delta_e: 0,
               delta_s: []
             } = Codec.refusal_map(0xE301)

      assert %{
               code: :"0xE801",
               code_int: 0xE801,
               hex: "0xE801",
               name: :unanchored_internal_syntax,
               reason: :unanchored_internal_syntax,
               graph: "G_HEX",
               delta_e: 0,
               delta_s: []
             } = Codec.refusal_map(0xE801)
    end
  end

  describe "RDF 1.2 TriG hygiene (priv/ontology/aporia_resolutions.trig)" do
    test "aporia_resolutions.trig exists, includes G_TBOX and G_VERDICT, has 0 blank nodes, and 0 dcat/private http IRIs" do
      trig_path = Path.join(Manifest.root(), "priv/ontology/aporia_resolutions.trig")
      assert File.regular?(trig_path)
      trig = File.read!(trig_path)

      assert trig =~ "urn:oid:1.3.6.1.4.1.0.20.41."
      assert trig =~ "G_TBOX"
      assert trig =~ "G_VERDICT"

      no_comments_or_strings = strip_trig_comments_and_strings(trig)
      syntax_only = strip_trig_iris(no_comments_or_strings)

      refute syntax_only =~ ~r/(?:^|[\s(,;\[{])_:/m
      refute syntax_only =~ ~r/\[\s*\]/
      refute syntax_only =~ ~r/[()]/
      refute no_comments_or_strings =~ ~r/\bdcat:/i
      refute trig =~ ~r/www\.w3\.org\/ns\/dcat/i

      http_iris =
        Regex.scan(~r/<(https?:\/\/[^>\s]+)>/i, no_comments_or_strings)
        |> Enum.map(fn [_, iri] ->
          case String.split(iri, "://", parts: 2) do
            [scheme, rest] ->
              case String.split(rest, "/", parts: 2) do
                [host, path] ->
                  "#{String.downcase(scheme)}://#{String.downcase(host)}/#{path}"

                [host] ->
                  "#{String.downcase(scheme)}://#{String.downcase(host)}"
              end

            _ ->
              iri
          end
        end)

      allowed_public_prefixes = [
        "http://www.w3.org/",
        "https://www.w3.org/",
        "http://purl.org/net/p-plan#",
        "http://purl.org/goodrelations/v1#",
        "http://qudt.org/",
        "http://open-services.net/ns/cm#",
        "https://spec.edmcouncil.org/fibo/",
        "https://www.gleif.org/ontology/",
        "https://w3id.org/",
        "https://ocel-standard.org/",
        "https://spdx.org/rdf/"
      ]

      for iri <- http_iris do
        assert Enum.any?(allowed_public_prefixes, &String.starts_with?(iri, &1)),
               "unexpected private HTTP/HTTPS IRI in aporia_resolutions.trig: #{iri}"
      end
    end

    test "hook_court_static.exs trig passes and trig_flip Red Witness refuses 0xE880 and 0xE301" do
      root = Manifest.root()
      elixir = System.find_executable("elixir")
      assert is_binary(elixir)
      script = Path.join(root, "scripts/hook_court_static.exs")

      {trig_out, trig_code} = System.cmd(elixir, [script, "trig"], stderr_to_stdout: true)
      assert trig_code == 0, "hook_court_static.exs trig failed (#{trig_code}): #{trig_out}"

      {flip_out, flip_code} =
        System.cmd(elixir, [script, "trig_flip"], stderr_to_stdout: true)

      assert flip_code != 0
      assert flip_out =~ "0xE880"
      assert flip_out =~ "0xE301"
      assert flip_out =~ "HTTP://"
    end
  end

  describe "Chronon.Gate wiring, gamma_ep=0 explore-hold (0xE550), and empty admission_inputs" do
    test "Chronon.Gate.evaluate_knowledge_hook/3 refuses gamma_ep=0 explore_hold with 0xE550 and ignores req_gamma: nil" do
      {:ok, hook} = Pipeline.register_hook(%{@hook | id: "hk-chronon-0xE550"})

      bad_candidate = candidate(%{gamma_ep: 0, req_gamma: 1})

      assert {:refuse, %{hook: "hk-chronon-0xE550", code: 0xE550}} =
               AshPPlan.Chronon.Gate.evaluate_knowledge_hook(hook, bad_candidate, last_epoch: 0)

      explore_candidate = candidate(%{gamma_ep: 0, req_gamma: nil, explore: true})

      assert {:refuse, %{hook: "hk-chronon-0xE550", code: 0xE550}} =
               AshPPlan.Chronon.Gate.evaluate_knowledge_hook(
                 hook,
                 explore_candidate,
                 last_epoch: 0
               )

      ok_candidate =
        candidate(%{
          gamma_ep: 0,
          req_gamma: nil,
          receipt: bound_receipt("hk-chronon-0xE550", 1)
        })

      assert {:admit, %{hook: "hk-chronon-0xE550", epoch: 1}} =
               AshPPlan.Chronon.Gate.evaluate_knowledge_hook(hook, ok_candidate, last_epoch: 0)
    end

    test "Quarantine.admission_inputs([]) fails closed with 0xE101" do
      assert {:error, 0xE101} = Quarantine.admission_inputs([])
      assert :ok = Quarantine.admission_inputs([:g_charter])
    end
  end

  describe "M1/M2 Chicago purity and registry parity gates" do
    test "Pipeline.dispatch/3 short-circuits Ring 1 refusals (0xE201, 0xE820) without calling Enforcement" do
      {:ok, repair_hook} = Pipeline.register_hook(%{@hook | mode: :repair})
      {:ok, saga_hook} = Pipeline.register_hook(%{@hook | mode: :saga_rollback})

      # Positive control: valid repair admit runs Enforcement.enforce(:repair, ...)
      assert {:admit, %{delta: [_], mutated: true, epoch: 1}} =
               Pipeline.dispatch(repair_hook, candidate(), last_epoch: 0)

      # Negative controls: invalid enforcement options must never be reached on Ring 1 refusals
      for {hook, bad_cand, expected_code} <- [
            {repair_hook, candidate(%{epoch: 0, enforcement: [triples: :not_a_list]}), 0xE201},
            {repair_hook, candidate(%{primitives: ["SHA-256"], enforcement: [triples: :bad]}),
             0xE820},
            {saga_hook, candidate(%{epoch: 0, enforcement: [steps: []]}), 0xE201},
            {saga_hook, candidate(%{primitives: ["SHA-256"], enforcement: [steps: []]}), 0xE820}
          ] do
        assert {:refuse, %{code: ^expected_code} = d} =
                 Pipeline.dispatch(hook, bad_cand, last_epoch: 0)

        refute Map.has_key?(d, :enforcement_error)
        refute Map.has_key?(d, :enforcement)
        refute Map.has_key?(d, :delta)
        refute Map.has_key?(d, :mutated)
      end
    end

    test "Pipeline.dispatch/3 with mode: :repair refuses Ring 0 :partial and :refuse with :repair_requires_admit" do
      {:ok, repair_hook} = Pipeline.register_hook(%{@hook | mode: :repair})
      {:ok, annotate_hook} = Pipeline.register_hook(%{@hook | mode: :annotate})

      # Positive controls: :repair on :admit succeeds; :annotate on :partial routes to Enforcement
      assert {:admit, %{delta: [_], mutated: true}} =
               Pipeline.dispatch(repair_hook, candidate(), last_epoch: 0)

      assert {:partial, %{enforcement: %{annotations: [:warn]}}} =
               Pipeline.dispatch(
                 annotate_hook,
                 candidate(%{ring0_verdict: :partial, enforcement: [violation: :warn]}),
                 last_epoch: 0
               )

      # Negative controls: :repair on :partial or :refuse cannot emit :delta or :mutated
      for verdict <- [:partial, :refuse] do
        cand =
          candidate(%{
            ring0_verdict: verdict,
            delta: [{"urn:uuid:s", "urn:uuid:p", "urn:uuid:o"}],
            enforcement: [triples: [{"urn:uuid:s", "urn:uuid:p", "urn:uuid:o"}]]
          })

        assert {:refuse, %{enforcement_error: :repair_requires_admit} = d} =
                 Pipeline.dispatch(repair_hook, cand, last_epoch: 0)

        refute Map.has_key?(d, :delta)
        refute Map.has_key?(d, :mutated)
        refute Map.has_key?(d, :enforcement)
      end
    end

    test "Pipeline.dispatch/3 refuses malformed non-keyword :enforcement instead of crashing" do
      {:ok, annotate_hook} = Pipeline.register_hook(%{@hook | mode: :annotate})

      assert {:refuse, %{enforcement_error: :malformed_enforcement} = d} =
               Pipeline.dispatch(
                 annotate_hook,
                 candidate(%{ring0_verdict: :partial, enforcement: :not_a_keyword}),
                 last_epoch: 0
               )

      refute Map.has_key?(d, :delta)
      refute Map.has_key?(d, :enforcement)
    end

    test "Enforcement.enforce(:saga_rollback) refuses empty steps and unexported MFAs before running any compensator" do
      assert {:error, 0xE302} = Enforcement.enforce(:saga_rollback, steps: [])
      assert {:error, 0xE302} = Enforcement.enforce(:saga_rollback, [])

      {:ok, agent} = Agent.start_link(fn -> [] end)

      # Last step in list runs first in unwind(Enum.reverse(steps)), so pre-check must reject
      # before step :runs_first executes Comp.undo/2.
      missing_mod = AshPPlan.Courts.KnowledgeHookCourtTest.MissingCompensator

      steps_unexported = [
        %{id: :bad, compensator: {missing_mod, :nope, []}},
        %{id: :runs_first, compensator: {Comp, :undo, [agent]}}
      ]

      assert {:error, 0xE302} =
               Enforcement.enforce(:saga_rollback,
                 steps: steps_unexported,
                 allowed_compensators: [{Comp, :undo}, {missing_mod, :nope}]
               )

      assert Agent.get(agent, & &1) == []

      steps_wrong_arity = [
        %{id: :bad_arity, compensator: {Comp, :undo, [agent, :extra]}},
        %{id: :runs_first, compensator: {Comp, :undo, [agent]}}
      ]

      assert {:error, 0xE302} =
               Enforcement.enforce(:saga_rollback,
                 steps: steps_wrong_arity,
                 allowed_compensators: [{Comp, :undo}]
               )

      assert Agent.get(agent, & &1) == []

      # Positive control: valid allowlisted compensators run in reverse order
      assert {:ok, %{compensated: [:b, :a]}} =
               Enforcement.enforce(:saga_rollback,
                 steps: [
                   %{id: :a, compensator: {Comp, :undo, [agent]}},
                   %{id: :b, compensator: {Comp, :undo, [agent]}}
                 ],
                 allowed_compensators: [{Comp, :undo}]
               )

      assert Agent.get(agent, & &1) == [:a, :b]
    end

    test "Enforcement.enforce(:quarantine) requires non-empty binary :record (0xE409)" do
      lease = Quarantine.issue_lease(:g_quarantine, 1)

      assert {:ok, %{sink: :g_quarantine, quarantined: ["urn:uuid:r"]}} =
               Enforcement.enforce(:quarantine, lease: lease, record: "urn:uuid:r")

      for bad_opts <- [
            [lease: lease],
            [lease: lease, record: nil],
            [lease: lease, record: ""],
            [lease: lease, record: 123]
          ] do
        assert {:error, 0xE409} = Enforcement.enforce(:quarantine, bad_opts)
      end
    end

    test "Codec parity: active hook codes, reserved_no_emit, unregistered, and foreign_do_not_emit" do
      active_hook_codes = [
        0xE101,
        0xE201,
        0xE20D,
        0xE210,
        0xE301,
        0xE302,
        0xE304,
        0xE409,
        0xE607,
        0xE811,
        0xE812,
        0xE820,
        0xE824
      ]

      for code <- active_hook_codes do
        assert Codec.registry_status(code) == :active, "expected :active for #{inspect(code)}"
        assert Codec.canonical_owner(code) == :none
        assert Codec.active_hook_code?(code) == true
        refute Codec.refusal_name(code) == :unknown
      end

      assert Codec.refusal_name(0xE101) == :err_wire_grammar_invalid
      assert Codec.to_g_hex(0xE101) == :"0xE101"

      for {code, owner} <- [{0xE906, 0xE80C}, {0xE908, 0xE802}, {0xE909, 0xE826}] do
        assert Codec.registry_status(code) == :reserved_no_emit
        assert Codec.canonical_owner(code) == {:ok, owner}
        assert Codec.active_hook_code?(code) == false
      end

      for code <- [0xE90C, 0xE90D] do
        assert Codec.registry_status(code) == :unregistered
        assert Codec.canonical_owner(code) == :none
        assert Codec.active_hook_code?(code) == false
      end

      assert Codec.registry_status(0xE605) == :foreign_do_not_emit
      assert Codec.canonical_owner(0xE605) == :none
      assert Codec.active_hook_code?(0xE605) == false

      assert Codec.registry_status(0xE500) == :unknown
      assert Codec.canonical_owner(0xE500) == :none
      assert Codec.active_hook_code?(0xE500) == false
    end
  end

  describe "unified Pipeline.dispatch/3 output contract" do
    test "enforced outcomes across :admit, :partial, and Ring 0 :refuse preserve :hook/:epoch and expose :mode, :delta, :mutated, :enforcement" do
      {:ok, agent} = Agent.start_link(fn -> [] end)
      lease = Quarantine.issue_lease(:g_quarantine, 3)
      triples = [{"urn:uuid:a", "urn:uuid:b", "urn:uuid:c"}]

      mode_cases = [
        {:repair, %{delta: triples}, %{mode: :repair, delta: triples, mutated: true}},
        {:annotate, %{enforcement: [violation: :drift]},
         %{mode: :annotate, delta: [], mutated: false, annotations: [:drift]}},
        {:saga_rollback,
         %{
           enforcement: [
             steps: [%{id: :step1, compensator: {Comp, :undo, [agent]}}],
             allowed_compensators: [{Comp, :undo}]
           ]
         }, %{mode: :saga_rollback, delta: [], mutated: false, compensated: [:step1]}},
        {:quarantine, %{enforcement: [lease: lease, record: "urn:uuid:rec-1"]},
         %{
           mode: :quarantine,
           delta: [],
           mutated: false,
           sink: :g_quarantine,
           lease_epoch: 3,
           quarantined: ["urn:uuid:rec-1"]
         }},
        {:block, %{}, %{mode: :block, delta: [], mutated: false}}
      ]

      verdict_modes = [
        {:admit, [:repair, :annotate, :saga_rollback, :quarantine]},
        {:partial, [:annotate, :saga_rollback, :quarantine, :block]},
        {:refuse, [:annotate, :saga_rollback, :quarantine, :block]}
      ]

      for {verdict, allowed_modes} <- verdict_modes,
          {mode, cand_overrides, expected_out} <- mode_cases,
          mode in allowed_modes do
        hook_id = "urn:uuid:7d0c6f0e-0000-4000-8000-000000000010"
        {:ok, hook} = Pipeline.register_hook(%{@hook | id: hook_id, mode: mode})

        cand =
          candidate(
            Map.merge(
              %{
                epoch: 2,
                ring0_verdict: verdict,
                receipt: bound_receipt(hook_id, 2)
              },
              cand_overrides
            )
          )

        assert {^verdict, detail} = Pipeline.dispatch(hook, cand, last_epoch: 1)
        assert detail.hook == hook_id
        assert detail.epoch == 2
        assert detail.mode == mode
        assert detail.delta == expected_out.delta
        assert detail.mutated == expected_out.mutated
        assert detail.enforcement == expected_out

        for {k, v} <- expected_out do
          assert Map.fetch!(detail, k) == v
        end

        if verdict == :refuse do
          refute Map.has_key?(detail, :code)
        end
      end

      assert Agent.get(agent, & &1) == [:step1, :step1, :step1]
    end

    test "Red Witness: Ring 1 refusals short-circuit without :delta, :mutated, :enforcement, or :enforcement_error" do
      for mode <- Enforcement.modes(),
          {overrides, expected_code} <- [
            {%{epoch: 1}, 0xE201},
            {%{primitives: ["SHA-256"]}, 0xE820},
            {%{gamma_ep: 0, req_gamma: 1}, 0xE550},
            {%{queue_bytes: 1_048_577}, 0xE210}
          ] do
        {:ok, hook} = Pipeline.register_hook(%{@hook | mode: mode})

        cand =
          candidate(
            Map.merge(
              %{epoch: 2, enforcement: :invalid_shape},
              overrides
            )
          )

        assert {:refuse, %{hook: hook_id, code: ^expected_code} = d} =
                 Pipeline.dispatch(hook, cand, last_epoch: 1)

        assert hook_id == hook.id

        for forbidden <- [:delta, :mutated, :enforcement, :enforcement_error, :mode] do
          refute Map.has_key?(d, forbidden)
        end
      end
    end

    test "Red Witness: :admit + :block, non-admit + :repair, missing :delta, and enforcement errors refuse cleanly" do
      {:ok, block_hook} = Pipeline.register_hook(%{@hook | mode: :block})
      {:ok, repair_hook} = Pipeline.register_hook(%{@hook | mode: :repair})
      {:ok, saga_hook} = Pipeline.register_hook(%{@hook | mode: :saga_rollback})
      {:ok, quarantine_hook} = Pipeline.register_hook(%{@hook | mode: :quarantine})
      {:ok, annotate_hook} = Pipeline.register_hook(%{@hook | mode: :annotate})

      assert {:refuse, %{hook: hook_id, epoch: 2, reason: :blocked_by_hook_mode} = blocked} =
               Pipeline.dispatch(block_hook, candidate(%{epoch: 2}), last_epoch: 1)

      assert hook_id == block_hook.id

      for forbidden <- [:delta, :mutated, :enforcement, :enforcement_error, :mode, :code] do
        refute Map.has_key?(blocked, forbidden)
      end

      for verdict <- [:partial, :refuse] do
        cand = candidate(%{epoch: 2, ring0_verdict: verdict})

        assert {:refuse, %{enforcement_error: :repair_requires_admit} = d} =
                 Pipeline.dispatch(repair_hook, cand, last_epoch: 1)

        assert d.hook == hook_id
        assert d.epoch == 2

        for forbidden <- [:delta, :mutated, :enforcement, :mode, :code] do
          refute Map.has_key?(d, forbidden)
        end
      end

      no_delta = candidate(%{epoch: 2}) |> Map.delete(:delta)

      assert {:refuse, %{enforcement_error: :missing_delta} = d_missing} =
               Pipeline.dispatch(repair_hook, no_delta, last_epoch: 1)

      assert d_missing.hook == hook_id
      assert d_missing.epoch == 2

      for forbidden <- [:delta, :mutated, :enforcement, :mode, :code] do
        refute Map.has_key?(d_missing, forbidden)
      end

      nine_triples = for i <- 1..9, do: {"urn:uuid:s#{i}", "urn:uuid:p", "urn:uuid:o"}
      lease = Quarantine.issue_lease(:g_quarantine, 1)
      q_cand = candidate(%{epoch: 2, ring0_verdict: :partial, enforcement: [lease: lease]})
      a_cand = candidate(%{epoch: 2, enforcement: "not-a-keyword"})

      boundary_refusals = [
        {repair_hook, candidate(%{epoch: 2, delta: nine_triples}), 0xE20D},
        {saga_hook, candidate(%{epoch: 2, enforcement: [steps: []]}), 0xE302},
        {quarantine_hook, q_cand, 0xE409},
        {annotate_hook, a_cand, :malformed_enforcement}
      ]

      for {hook, cand, expected_err} <- boundary_refusals do
        assert {:refuse, %{hook: ^hook_id, epoch: 2, enforcement_error: ^expected_err} = d} =
                 Pipeline.dispatch(hook, cand, last_epoch: 1)

        for forbidden <- [:delta, :mutated, :enforcement, :mode, :code] do
          refute Map.has_key?(d, forbidden)
        end
      end
    end
  end

  defp valid_stage4_receipt do
    """
    [receipt_meta]
    court = "knowledge_hook_court"
    verifier_script = "bin/hook-court"
    git_head = "7219a516d894af59c73d55326b1254a89e3d0359"
    crypto_mode = "SHA-512-CHAIN-PHASE0"
    extraction_mode = "PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT"
    ga_eligible = false
    pushed = false
    standing = "PARTIAL_ALIVE"
    gates_passed = 1
    gates_total = 1
    pos_passed = 1
    rw_passed = 0
    red_witness_count = 0
    anti_cheat_scan = "exit 0, findings 0, blocking 0"
    glaw_present = false
    glaw_path = "none"
    glaw_sha512 = "none"

    [[receipt_meta.gates]]
    name = "seal positive"
    cmd = "elixir scripts/hook_court_static.exs seal"
    expect = "zero"
    exit = 0

    [execution_discipline]
    verdict = "DRY_RUN_INTENT_ONLY"
    pre_push_guard = "AUTONOMOUS_PUSH_FORBIDDEN"
    build_ceiling = 1
    operator_wip_ceiling = 1

    [aporia_court_summary]
    trig_path = "priv/ontology/aporia_resolutions.trig"
    ap_count = 1
    resolved_codes = ["AP-01"]
    dcat_enabled = false
    blank_nodes = 0
    """
  end

  defp strip_trig_comments_and_strings(bin), do: do_strip_trig(bin, [])

  defp do_strip_trig(<<>>, acc), do: acc |> Enum.reverse() |> IO.iodata_to_binary()

  defp do_strip_trig(<<"<", rest::binary>>, acc) do
    {iri, after_iri} = take_trig_iri(rest, ["<"])
    do_strip_trig(after_iri, [iri | acc])
  end

  defp do_strip_trig(<<"\"", rest::binary>>, acc) do
    do_strip_trig(skip_quoted_string(rest), ["\"\"" | acc])
  end

  defp do_strip_trig(<<"#", rest::binary>>, acc) do
    do_strip_trig(skip_until_byte(rest, ?\n), ["\n" | acc])
  end

  defp do_strip_trig(<<c::8, rest::binary>>, acc) do
    do_strip_trig(rest, [<<c::8>> | acc])
  end

  defp strip_trig_iris(bin), do: Regex.replace(~r/<[^>]*>/, bin, "<>")

  defp take_trig_iri(<<>>, acc), do: {acc |> Enum.reverse() |> IO.iodata_to_binary(), <<>>}

  defp take_trig_iri(<<">", rest::binary>>, acc) do
    {(acc |> Enum.reverse() |> IO.iodata_to_binary()) <> ">", rest}
  end

  defp take_trig_iri(<<c::8, rest::binary>>, acc), do: take_trig_iri(rest, [<<c::8>> | acc])

  defp skip_until_byte(<<>>, _stop), do: <<>>
  defp skip_until_byte(<<stop::8, rest::binary>>, stop), do: rest
  defp skip_until_byte(<<_::8, rest::binary>>, stop), do: skip_until_byte(rest, stop)

  defp skip_quoted_string(<<>>), do: <<>>
  defp skip_quoted_string(<<"\\", _::8, rest::binary>>), do: skip_quoted_string(rest)
  defp skip_quoted_string(<<"\"", rest::binary>>), do: rest
  defp skip_quoted_string(<<_::8, rest::binary>>), do: skip_quoted_string(rest)
end
