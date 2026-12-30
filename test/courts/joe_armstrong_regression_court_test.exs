defmodule AshPPlan.Courts.JoeArmstrongRegressionCourtTest do
  @moduledoc """
  Regression court for P0/P1 Joe Armstrong fail-closed bugs across scheduling,
  capability packs, process evidence, durable execution, authorization,
  cgap projection, chronon workers, leases, and gate script path hygiene.
  """

  use ExUnit.Case, async: true

  alias AshPPlan.Capability
  alias AshPPlan.CapabilityPack
  alias AshPPlan.CgapBridge
  alias AshPPlan.Chronon.Parity
  alias AshPPlan.Chronon.Worker
  alias AshPPlan.Cron.Projector
  alias AshPPlan.FOND
  alias AshPPlan.FOND.PolicySupervisor
  alias AshPPlan.ProcessEvidence
  alias AshPPlan.ProcessEvidence.AshEx4pm
  alias AshPPlan.ProcessEvidence.Event
  alias AshPPlan.Reactor.Durable.LeaseMonitor
  alias AshPPlan.Reactor.Durable.Run, as: DurableRun
  alias AshPPlan.Reactor.Durable.Unwind
  alias AshPPlan.Reactor.Steps.DomainAction

  # The chronon gate's strict required-inputs contract refuses missing keys with 0xE101;
  # commit proposals must carry the full admissible input set (mirrors the planlaw court's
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

  test "1. Cron.Projector refuses trailing newlines instead of raising ArgumentError" do
    for rrule <- ["FREQ=DAILY;COUNT=2\n", "FREQ=DAILY;COUNT=1;INTERVAL=1\n", "INTERVAL=1\n"] do
      assert {:error, %{code: "CRON-E006", reason: :refuse_invalid_or_unbounded_rrule}} =
               Projector.parse_rrule(rrule)
    end

    schedule = %{
      rrule: "FREQ=DAILY;COUNT=2\n",
      start_utc_sec: 1_767_621_600,
      tz: "America/Los_Angeles",
      dst_policy: :skip_gap
    }

    assert {:error, %{code: "CRON-E006", reason: :refuse_invalid_or_unbounded_rrule}} =
             Projector.expand(schedule, horizon_sec: 1_769_436_000)
  end

  test "2. CapabilityPack.validate/1 refuses falsy capability entries" do
    for bad <- [nil, false] do
      pack = %CapabilityPack{id: "pack.joe", capabilities: [bad]}

      assert {:error, %{reason: :invalid_capability, capability: ^bad}} =
               CapabilityPack.validate(pack)
    end
  end

  test "3. ProcessEvidence.export/2 refuses falsy event entries" do
    for bad <- [nil, false] do
      assert {:error, %{reason: :malformed_event, event: ^bad}} =
               ProcessEvidence.export([bad], :ocel2_json)
    end
  end

  test "4. ProcessEvidence.AshEx4pm.validate/2 refuses non-list, [nil], and nil timestamp" do
    if AshEx4pm.ex4pm_available?() do
      assert {:error, %{reason: :malformed_events, detail: :not_a_list}} =
               AshEx4pm.validate(:not_a_list)

      assert {:error, %{reason: :malformed_event, event: nil}} =
               AshEx4pm.validate([nil])

      bad_ts = %Event{id: "e1", activity: "task_attempted", timestamp: nil}
      assert {:error, %{reason: :invalid_timestamp, event: "e1"}} = AshEx4pm.validate([bad_ts])
    else
      assert {:error, %{reason: :unsupported, detail: :ex4pm_not_available}} =
               AshEx4pm.validate(:not_a_list)
    end
  end

  test "5. Durable.Unwind.unwind_segments/3 refuses [nil] with 0xE897" do
    assert {:error, :"0xE897"} = Unwind.unwind_segments([nil], :test_refusal)
  end

  test "6. Durable.Run.assert_own_step!/2 raises ArgumentError for malformed contexts" do
    for ctx <- [nil, %{a: 1}, %{}] do
      assert_raise ArgumentError, fn ->
        DurableRun.assert_own_step!(ctx, "step")
      end
    end
  end

  test "7. DomainAction.run/3 fails closed on duplicate :authorize? keys" do
    opts = [
      resource: AshPPlan.Realization,
      action: :read,
      kind: :read,
      authorize?: false,
      authorize?: true
    ]

    assert {:error, {:authorize_bypass_refused, false}} = DomainAction.run(%{}, %{}, opts)
  end

  test "8. CgapBridge.project_ocel2/4 refuses explicit blocks: nil while omitted opts succeeds" do
    zero32 = <<0::256>>
    origin32 = :binary.copy(<<0xAB>>, 32)
    h0 = :binary.copy(<<0x11>>, 32)
    b0 = :binary.copy(<<0xAA>>, 32)

    license = %{
      license_magic: "P28S",
      version: 1,
      attestation_flags: 0x0001,
      safe_harbor_ceiling_cents: 5_000_000_000,
      origin_authority_digest: origin32,
      upstream_receipt: zero32
    }

    receipts = [%{index: 0, hash: h0, block_digest: b0, prev_hash: zero32}]
    witnesses = [%{lease_id: 1, file: nil}]

    assert {:ok, %{events: [%{event_id: 0}]}} =
             CgapBridge.project_ocel2(receipts, license, witnesses)

    assert {:error, :spoliation} =
             CgapBridge.project_ocel2(receipts, license, witnesses, blocks: nil)
  end

  test "9. Chronon.Parity.sweep_10m/1 rejects :infinity and 0 timeouts" do
    for bad <- [:infinity, 0] do
      assert_raise ArgumentError, fn ->
        Parity.sweep_10m(timeout: bad)
      end
    end
  end

  test "10. Chronon.Worker refuses commit_segment_and_wait/3 after :escalation_required" do
    lease_id = "joe-esc-#{System.unique_integer([:positive])}"

    {:ok, pid} =
      start_supervised(%{
        id: {Worker, lease_id},
        start: {Worker, :start_link, [[lease_id: lease_id]]}
      })

    proposal =
      full_proposal(%{
        segment_name: :seg_fail,
        compensator: fn _ -> {:error, :boom} end,
        compensator_args: %{}
      })

    wake_abs_ms = System.monotonic_time(:millisecond) + 60_000
    assert {:ok, %{receipt: %{receipt_kind: "FORWARD"}}} =
             Worker.commit_segment_and_wait(pid, proposal, wake_abs_ms)

    prio = Worker.priority_alias(pid)
    assert :ok = Worker.abort_high_priority(prio, :test_abort)
    assert %{state: :escalation_required} = Worker.state_snapshot(pid)

    assert {:error, :escalation_required} =
             Worker.commit_segment_and_wait(pid, proposal, wake_abs_ms)
  end

  test "11. Durable.LeaseMonitor.claim/3 refuses nil run_id without leaking ETS or monitors" do
    # {:global, term} names accept any term — uniqueness without minting a runtime atom
    # (AC-AST-004 fix: the previous :"...#{unique_integer}" interpolation minted atoms).
    name = {:global, {:joe_lease_monitor, System.unique_integer([:positive])}}
    {:ok, lm} = start_supervised({LeaseMonitor, name: name})

    assert {:error, _} = LeaseMonitor.claim(lm, nil, self())
    assert :vacant = LeaseMonitor.status(lm, nil)

    state = :sys.get_state(lm)
    assert :ets.info(state.table, :size) == 0
    assert state.monitors == %{}
  end

  test "12. bin/gate and bin/demonstrate reference only existing test .exs files" do
    root = Path.expand("../..", __DIR__)
    regex = ~r{test/[a-zA-Z0-9_/.-]*\.exs}

    refs =
      for script <- ["bin/gate", "bin/demonstrate"],
          line <- root |> Path.join(script) |> File.read!() |> String.split("\n"),
          not String.starts_with?(String.trim_leading(line), "#"),
          [rel] <- Regex.scan(regex, line) do
        {script, rel}
      end
      |> Enum.uniq()

    assert refs != []

    missing =
      for {script, rel} <- refs, not File.regular?(Path.join(root, rel)) do
        "#{script}: #{rel}"
      end

    assert missing == [], "missing test files referenced by gate scripts: #{inspect(missing)}"
  end

  test "13. Cron.Projector classifies trailing-newline floats as invalid RRULE (not float_syntax)" do
    for rrule <- [
          "FREQ=DAILY;INTERVAL=1.5\n",
          "FREQ=DAILY;INTERVAL=1e3\n",
          "FREQ=DAILY;COUNT=1.5\n",
          "FREQ=DAILY;COUNT=1e3\n",
          "FREQ=DAILY;UNTIL=1.5\n",
          "FREQ=DAILY;UNTIL=1e3\n"
        ] do
      assert {:error, %{code: "CRON-E006", reason: :refuse_invalid_or_unbounded_rrule}} =
               Projector.parse_rrule(rrule)
    end

    for rrule <- [
          "FREQ=DAILY;INTERVAL=1.5",
          "FREQ=DAILY;INTERVAL=1e3",
          "FREQ=DAILY;COUNT=1.5",
          "FREQ=DAILY;UNTIL=1e3"
        ] do
      assert {:error, %{code: "CRON-E013", reason: :refuse_precision_or_duration_violation}} =
               Projector.parse_rrule(rrule)
    end
  end

  test "14. Capability.parse/1 refuses trailing newlines and unknown or nil family names" do
    for bad <- ["File.Write\n", "File.Write\nextra", "Unknown.Write", "Nil.Write"] do
      assert {:error, %{reason: :invalid_capability, capability: ^bad}} = Capability.parse(bad)
    end

    assert {:ok, %Capability{id: "File.Write", family: :file, name: "Write"}} =
             Capability.parse("File.Write")
  end

  test "15. FOND.PolicySupervisor validates horizon bounds and strict integer epochs" do
    {:ok, domain} = FOND.new(%{pending: %{promote: [:done, :pending]}, done: %{}}, [:done])

    assert {:error, {:invalid_horizon, -1}} =
             PolicySupervisor.start(domain, :pending, :strong_cyclic, horizon: -1)

    assert {:ok, exhausted} =
             PolicySupervisor.start(domain, :pending, :strong_cyclic, horizon: 0)

    assert PolicySupervisor.horizon_exceeded?(exhausted)

    assert {:error, {:horizon_exceeded, 0, _witness}} =
             PolicySupervisor.observe(exhausted, 0, :pending)

    assert {:ok, sup} = PolicySupervisor.start(domain, :pending, :strong_cyclic, horizon: 2)
    assert {:error, {:stale_epoch, got, 0}} = PolicySupervisor.observe(sup, 0.0, :pending)
    assert got === 0.0
    assert {:ok, %{epoch: 1, attempts: 1}} = PolicySupervisor.observe(sup, 0, :pending)
  end
end

defmodule AshPPlan.Courts.OntologySemanticsCourtTest do
  @moduledoc """
  Court: `ontology.ttl` is the semantic source of truth; generated
  `CapabilityCatalog` matches it exactly in both directions and every generated
  provider declares only ontology capability ids.
  """

  use ExUnit.Case, async: true

  @moduletag :slow

  @ontology_path "ontology.ttl"
  @providers_dir "lib/ash_pplan/providers"
  @min_capabilities 30

  defp ontology_capabilities do
    query = """
    PREFIX ap: <https://w3id.org/ash-pplan#>
    SELECT ?id ?family WHERE {
      ?cap a ap:Capability ; ap:capabilityId ?id ; ap:family ?family .
    }
    """

    case System.cmd("/Users/sac/.local/bin/glaw", [
           "rdf",
           "query",
           "--input",
           @ontology_path,
           "--dialect",
           "turtle",
           "--query",
           query,
           "--format",
           "json"
         ]) do
      {out, 0} ->
        %{"ok" => true, "variables" => vars, "rows" => rows} = Jason.decode!(out)

        rows
        |> Enum.map(fn row ->
          map =
            vars
            |> Enum.zip(row)
            |> Map.new(fn
              {k, %{"value" => v}} -> {k, v}
              {k, v} -> {k, v}
            end)

          %{id: to_string(map["id"]), family: to_string(map["family"])}
        end)
        |> Enum.uniq_by(& &1.id)

      {out, status} ->
        flunk("ontology.ttl glaw rdf query failed (exit #{status}): #{out}")
    end
  end

  setup_all do
    %{onto: ontology_capabilities()}
  end

  test "ontology parse exceeds the capability floor", %{onto: onto} do
    assert length(onto) > @min_capabilities,
           "ontology.ttl yielded #{length(onto)} capabilities (floor: >#{@min_capabilities})"
  end

  test "CapabilityCatalog matches ontology ids and families exactly", %{onto: onto} do
    onto_map = Map.new(onto, &{&1.id, &1.family})
    catalog_map = Map.new(AshPPlan.Workflow.CapabilityCatalog.all(), &{&1.id, &1.family})

    assert onto_map == catalog_map,
           "drift between ontology and catalog — ontology-only: " <>
             inspect(Map.keys(onto_map) -- Map.keys(catalog_map)) <>
             "; catalog-only: " <> inspect(Map.keys(catalog_map) -- Map.keys(onto_map))
  end

  test "every generated provider declares only ontology capabilities", %{onto: onto} do
    onto_ids = MapSet.new(onto, & &1.id)

    provider_files =
      @providers_dir
      |> File.ls!()
      |> Enum.filter(&String.ends_with?(&1, ".ex"))
      |> Enum.reject(&(&1 in ["index.ex", "registry.ex", "resolver.ex", "qualify.ex"]))

    assert length(provider_files) >= 10, "expected >=10 generated providers on disk"

    for f <- provider_files do
      content = File.read!(Path.join(@providers_dir, f))

      mod =
        case Regex.run(~r/defmodule ([\w.]+)/, content) do
          [_, name] -> String.to_atom("Elixir." <> name)
          _ -> flunk("no defmodule found in #{f}")
        end

      assert Code.ensure_loaded?(mod), "provider module #{mod} not loadable"
      assert function_exported?(mod, :capabilities, 0), "#{mod} missing capabilities/0"

      for cap <- mod.capabilities() do
        assert MapSet.member?(onto_ids, cap),
               "#{mod} declares capability #{inspect(cap)} missing from ontology.ttl"
      end
    end
  end
end

defmodule AshPPlan.Courts.PackDslSmokeCourtTest do
  @moduledoc """
  Smoke-level pack court for `priv/ggen/ash-pplan-dsl-pack/`: the pack's
  `bin/manufacture-dsl` script must render the project-local Spark DSL
  surface (`lib/ash_pplan/dsl.ex`, `lib/ash_pplan/dsl/*.ex`,
  `lib/ash_pplan/dsl/pplan/*.ex`) byte-identically to the checked-in
  projections. Modeled on the `@pack_courts` entry in
  `test/manufacture_test.exs`, as a standalone court so the DSL pack has its
  own named receipt.

  Honors MANUFACTURE_MANIFEST_ROOT (unique per court) like every other
  pack-regeneration court; MIX_BUILD_ROOT is inherited from the runner so the
  nested sync's verify compile stays warm (see test/manufacture_test.exs).
  Select-only court: no DO authority.
  """

  use ExUnit.Case, async: false

  @moduletag :slow

  @repo Path.expand("../..", __DIR__)

  @pack_files [
    "lib/ash_pplan/dsl.ex",
    "lib/ash_pplan/dsl/pplan.ex",
    "lib/ash_pplan/dsl/pplan/lift.ex"
  ]

  @pack "priv/ggen/ash-pplan-dsl-pack"

  # Recipes of priv/ggen/ash-pplan-dsl-pack/bin/manufacture-dsl, rendered in-VM in one concurrent batch (no nested mix, no
  # whole-tree verify compile). The script's trailing `mix format` is reproduced by comparing
  # format-normalized bytes, as test/manufacture_test.exs does.
  @tag :slow
  test "dsl pack recipes render lib/ash_pplan/dsl* byte-identical" do
    scratch = Path.join(@repo, "tmp/dsl_smoke/run-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf(scratch) end)

    jobs =
      for {template, out} <- [
            {"dsl_extension.ex.eex", "lib/ash_pplan/dsl/pplan.ex"},
            {"lift.ex.eex", "lib/ash_pplan/dsl/pplan/lift.ex"},
            {"wrapper.ex.eex", "lib/ash_pplan/dsl.ex"}
          ] do
        %{pack_dir: @pack, template: Path.join([@pack, "templates", template]), out: out}
      end

    AshPPlan.Test.GgenSync.render_jobs!(jobs, scratch)

    normalize = &(&1 |> File.read!() |> Code.format_string!() |> IO.iodata_to_binary())

    for rel <- @pack_files do
      assert File.regular?(Path.join(scratch, rel)), "#{rel} was not rendered"

      assert normalize.(Path.join(scratch, rel)) == normalize.(Path.join(@repo, rel)),
             "#{rel} no longer manufactures byte-identically"
    end
  end
end
