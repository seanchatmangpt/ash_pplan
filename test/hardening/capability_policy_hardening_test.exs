defmodule AshPPlan.Hardening.CapabilityPolicyTest do
  @moduledoc """
  HARDEN lane: nil/garbage capability ids, capability packs, and provider
  resolver/registry fault containment. Every bad input returns a typed error,
  never raises.
  """

  use ExUnit.Case, async: true

  alias AshPPlan.{Capability, CapabilityPack, Realization}
  alias AshPPlan.Providers.{Registry, Resolver}

  defmodule OkProvider do
    @behaviour AshPPlan.Provider
    def id, do: :ok_provider
    def capabilities, do: ["Observation.Telemetry"]
    def properties, do: [:durable]
    def evidence, do: [:receipt]
    def cost, do: 1.0
    def qualify(_req, _ctx), do: :ok

    def realize(_req, _ctx),
      do:
        Realization.new(
          %{provider: __MODULE__, adapter: :local, op: :observation_telemetry},
          "Observation.Telemetry"
        )
  end

  defmodule RaisingProvider do
    @behaviour AshPPlan.Provider
    def id, do: :raising
    def capabilities, do: ["File.Read"]
    def properties, do: []
    def evidence, do: []
    def cost, do: 0.1
    def qualify(_req, _ctx), do: :ok
    def realize(_req, _ctx), do: raise("boom")
  end

  defmodule GarbageProvider do
    @behaviour AshPPlan.Provider
    def id, do: :garbage
    def capabilities, do: ["File.Read"]
    def properties, do: []
    def evidence, do: []
    def cost, do: 0.0
    def qualify(_req, _ctx), do: :ok
    def realize(_req, _ctx), do: {:ok, %{not: :a_realization}}
  end

  defmodule RaisingQualifyProvider do
    @behaviour AshPPlan.Provider
    def id, do: :raising_qualify
    def capabilities, do: ["File.Read"]
    def properties, do: []
    def evidence, do: []
    def cost, do: 0.5
    def qualify(_req, _ctx), do: raise("qualify boom")
    def realize(_req, _ctx), do: {:ok, nil}
  end

  defmodule OtherCapabilityProvider do
    @behaviour AshPPlan.Provider
    def id, do: :other_capability
    def capabilities, do: ["Network.Call"]
    def properties, do: []
    def evidence, do: []
    def cost, do: 0.0
    def qualify(_req, _ctx), do: :ok

    def realize(_req, _ctx),
      do: Realization.new(%{provider: __MODULE__, adapter: :anon, op: :net}, "Network.Call")
  end

  describe "capability id parsing and normalization" do
    test "non-strings, malformed strings, and unknown families refuse typed" do
      for bad <- [nil, 123, [], %{}, {:odd, :tuple}, 1.5] do
        assert {:error, %{reason: :invalid_capability}} = Capability.parse(bad)
      end

      for bad <- [
            "",
            "nope",
            "File",
            "9File.Write",
            "File.",
            ".Write",
            "File..Write",
            "File.9Write"
          ] do
        refute Capability.valid?(bad), "expected refusal for #{inspect(bad)}"
      end

      assert {:error, %{reason: :invalid_capability, capability: "Galaxy.Spin"}} =
               Capability.parse("Galaxy.Spin")

      assert {:error, %{reason: :invalid_capability}} = Capability.normalize(42)
    end

    test "valid ids parse, normalize idempotently, and preserve distinctness" do
      assert {:ok, %Capability{family: :file, name: "Write", id: "File.Write"}} =
               Capability.parse("File.Write")

      assert {:ok, %Capability{family: :file, name: "Write.Binary"}} =
               Capability.parse("File.Write.Binary")

      assert Capability.valid?(:"File.Write")

      # Only the family segment is underscored; name case is preserved.
      assert {:ok, "file.Write"} = Capability.normalize("File.Write")
      assert {:ok, "file.Write"} = Capability.normalize(:"File.Write")
      assert {:ok, "file.Write"} = Capability.normalize("file.Write")
      assert {:ok, "file.write"} = Capability.normalize("file.write")

      assert {:ok, "file.x"} =
               Capability.normalize(%Capability{id: "x", family: :file, name: "x"})

      assert {:ok, write} = Capability.normalize("File.Write")
      assert {:ok, read} = Capability.normalize("file.read")
      assert {:ok, other} = Capability.normalize("Remote.Write")
      assert length(Enum.uniq([write, read, other])) == 3
    end
  end

  describe "capability pack loading" do
    test "garbage shapes and invalid fields refuse with exact reasons" do
      for bad <- [nil, 123, "pack", :atom, [1, 2], {:a, :b}] do
        assert {:error, %{reason: :invalid_pack}} = CapabilityPack.load(bad)
      end

      cases = [
        {[], %{reason: :invalid_pack, detail: :not_a_map}},
        {%{capabilities: ["File.Read"]},
         %{reason: :invalid_pack, detail: :missing_id_or_capabilities}},
        {%{id: "p"}, %{reason: :invalid_pack, detail: :missing_id_or_capabilities}},
        {%{1 => :x, 2.5 => :y}, %{reason: :invalid_pack, detail: :missing_id_or_capabilities}},
        {%{id: "p", capabilities: ["File.Read"], authority: 123},
         %{reason: :authority_ceiling, authority: 123, max: :construct}},
        {%{id: "p", capabilities: [123]}, %{reason: :invalid_capability, capability: "123"}},
        {%{id: "p", capabilities: []}, %{reason: :invalid_pack, detail: :no_capabilities}},
        {%{id: "p", capabilities: ["File.Read", "File.Read"]},
         %{reason: :invalid_pack, detail: :duplicate_capabilities}}
      ]

      for {input, expected} <- cases do
        assert {:error, ^expected} = CapabilityPack.load(input)
      end
    end

    test "string keys and mixed extra keys load equivalently without minting atoms" do
      assert {:ok, %CapabilityPack{capabilities: ["File.Read"], id: "p"}} =
               CapabilityPack.load(%{"id" => "p", "capabilities" => ["File.Read"]})

      assert {:ok, %CapabilityPack{id: "p"}} =
               CapabilityPack.load(%{1 => :x, "id" => "p", "capabilities" => ["File.Read"]})

      assert {:error, {:unknown_string_value, "Galaxy.Spin"}} =
               CapabilityPack.load(%{
                 id: "p",
                 capabilities: ["File.Read"],
                 evidence: ["Galaxy.Spin"]
               })

      for bad <- ["Bad Atom", "1bad", "Élan", "never_minted_atom_xyz"] do
        assert {:error, {:unknown_string_value, ^bad}} =
                 CapabilityPack.load(%{id: "p", capabilities: ["File.Read"], properties: [bad]})
      end

      assert {:ok, %CapabilityPack{properties: [:durable]}} =
               CapabilityPack.load(%{
                 id: "p",
                 capabilities: ["File.Read"],
                 properties: ["durable"]
               })
    end
  end

  describe "resolver and registry fault containment" do
    test "malformed requirements and capability ids refuse typed" do
      for bad <- [nil, :atom, ["capability"], "File.Read", 42, %{"capability" => "File.Read"}] do
        assert {:error, %{reason: :no_qualified_provider}} = Resolver.resolve([OkProvider], bad)
      end

      for bad <- [nil, "", "nope", "7File.Write", 123, :garbage] do
        assert {:error, %{reason: :no_qualified_provider}} =
                 Resolver.resolve([OkProvider], %{capability: bad})
      end
    end

    test "unsupported capabilities, raising callbacks, and garbage realizations stay typed" do
      for {provider, reason} <- [
            {OtherCapabilityProvider, :capability_unsupported},
            {RaisingQualifyProvider, {:qualify_raised, "qualify boom"}},
            {RaisingProvider, {:realize_failed, {:raised, "boom"}}}
          ] do
        assert {:error, %{reason: :no_qualified_provider, rejected: [{^provider, ^reason}]}} =
                 Resolver.resolve([provider], %{capability: "File.Read"})
      end

      assert {:error,
              %{
                reason: :no_qualified_provider,
                rejected: [{GarbageProvider, {:realize_failed, {:not_a_realization, _}}}]
              }} = Resolver.resolve([GarbageProvider], %{capability: "File.Read"})
    end

    test "authority refusals carry exact detail" do
      for {req, ctx, detail} <- [
            {%{capability: "File.Read", authority: :warp}, %{}, {:unknown_authority, :warp}},
            {%{capability: "File.Read", authority: :do}, %{}, {:authority_refused, :do}},
            {%{capability: "File.Read", authority: :select}, %{ceiling: :observe},
             {:authority_exceeds_ceiling, :select, :observe}}
          ] do
        assert {:error, %{reason: :no_qualified_provider, detail: ^detail}} =
                 Resolver.resolve([], req, ctx)
      end
    end

    test "happy path selects provider and binds a loadable step module" do
      assert {:ok, %{provider: OkProvider, step: {step, _opts}}} =
               Resolver.resolve([OkProvider], %{capability: "Observation.Telemetry"})

      assert is_atom(step) and step != nil and Code.ensure_loaded?(step)
    end

    test "registry seal, unknown-seal no-op, and dedup generation bump" do
      empty = Registry.new([])
      assert Registry.seal(empty, DoesNotExist, :x) == empty

      sealed = Registry.new([OkProvider]) |> Registry.seal(OkProvider)

      assert {:error, %{reason: :no_qualified_provider}} =
               Registry.resolve(sealed, %{capability: "File.Read"})

      deduped = Registry.new([OkProvider]) |> Registry.register(OkProvider)
      assert Registry.providers(deduped) == [OkProvider]
      assert deduped.generation == 1
    end
  end
end

defmodule AshPPlan.Hardening.AuthorityCeilingFuzzTest do
  @moduledoc """
  Seeded fuzz court for `AshPPlan.PolicyClosure.AuthorityCeiling.admit/1`.
  Only `[:observe, :select, :construct]` admit; everything else returns
  `{:error, :authority_ceiling}`.
  """

  use ExUnit.Case, async: true

  @moduletag :slow

  alias AshPPlan.PolicyClosure.AuthorityCeiling

  @members [:observe, :select, :construct]

  @garbage [
    nil,
    true,
    false,
    :do,
    :observe_alias,
    42,
    0,
    -1,
    1.5,
    "observe",
    "select",
    "",
    <<0, 255>>,
    <<1::1>>,
    [],
    [:observe],
    %{},
    %{op: :observe},
    {:observe},
    {:ok, :construct},
    &String.length/1,
    MapSet.new([:observe]),
    Date.utc_today()
  ]

  test "members admit; garbage, lookalikes, and random non-members refuse exactly" do
    for m <- @members do
      assert AuthorityCeiling.admit(m) == {:ok, m}
    end

    near =
      for m <- @members,
          v <- [Atom.to_string(m), String.to_atom("#{m}s"), {:ok, m}, [m], %{x: m}, :"#{m} "] do
        v
      end

    :rand.seed(:exsss, {31, 300_000, 200_000})

    random_atoms =
      for i <- 1..500, do: String.to_atom("authority_fuzz_#{i}_#{:rand.uniform(4096)}")

    random_terms =
      for _ <- 1..500 do
        case :rand.uniform(5) do
          1 -> :rand.uniform(1_000_000)
          2 -> :crypto.strong_rand_bytes(8)
          3 -> String.to_atom("fuzz_#{:rand.uniform(100_000)}")
          4 -> {make_ref(), self()}
          _ -> %{:rand.uniform(9) => make_ref()}
        end
      end

    for term <- [self() | @garbage] ++ near ++ random_atoms ++ random_terms do
      expected = if term in @members, do: {:ok, term}, else: {:error, :authority_ceiling}
      assert AuthorityCeiling.admit(term) == expected, "unexpected result for #{inspect(term)}"
    end
  end
end

defmodule AshPPlan.Reactor.Durable.DetsCrashCourtTest do
  @moduledoc """
  Adversarial DETS court for `AshPPlan.Reactor.Durable.Store.Dets` on real DETS
  files and real process kills:
    1. Concurrent open & dead-owner takeover: 1 winner, typed `{:path_in_use, _}` losers.
    2. Garbage paths: typed `{:dets_open_failed, _}`, no orphan path lock.
    3. Mid-burst kill & reopen: acked writes intact, seq continues, no orphan lock.
  """

  use ExUnit.Case, async: true

  @moduletag :slow

  alias AshPPlan.Reactor.Durable.Store.Dets

  setup do
    Process.flag(:trap_exit, true)

    path =
      Path.join(
        System.tmp_dir!(),
        "ash_pplan_court_#{System.unique_integer([:positive])}_#{:erlang.phash2(make_ref())}.dets"
      )

    on_exit(fn -> File.rm(path) end)
    %{path: path}
  end

  test "N racers on one path: exactly one winner, typed path_in_use refusals for the rest",
       %{path: path} do
    racers = spawn_racers(12, fn -> Dets.start_link(path: path) end)
    results = collect_racers(12, [])

    winners = Enum.filter(results, &match?({:ok, pid} when is_pid(pid), &1))
    losers = results -- winners

    assert length(winners) == 1, "expected 1 winner, got #{inspect(results, pretty: true)}"
    assert Enum.all?(losers, &match?({:error, {:path_in_use, _}}, &1))

    {:ok, winner} = hd(winners)
    {:ok, _} = Dets.start_run(winner, %{id: "r1", model: :m, bindings: %{}})
    GenServer.stop(winner, :normal)

    {:ok, reopened} = Dets.start_link(path: path)
    assert Dets.get_run(reopened, "r1").id == "r1"
    GenServer.stop(reopened, :normal)

    Enum.each(racers, &send(&1, :released))
  end

  test "dead-owner takeover race yields one winner and intact run", %{path: path} do
    {:ok, s} = Dets.start_link(path: path)
    {:ok, _} = Dets.start_run(s, %{id: "r1", model: :m, bindings: %{}})

    Process.unlink(s)
    ref = Process.monitor(s)
    Process.exit(s, :kill)
    assert_receive {:DOWN, ^ref, :process, ^s, :killed}

    deadline = System.monotonic_time(:millisecond) + 30_000
    racers = spawn_racers(8, fn -> open_repaired(path, deadline) end)
    results = collect_racers(8, [])

    winners = Enum.filter(results, &match?({:ok, pid} when is_pid(pid), &1))
    losers = results -- winners

    assert length(winners) == 1, "takeover race produced #{inspect(results, pretty: true)}"
    assert Enum.all?(losers, &match?({:error, {:path_in_use, _}}, &1))

    {:ok, winner} = hd(winners)
    assert Dets.get_run(winner, "r1").id == "r1"
    GenServer.stop(winner, :normal)

    Enum.each(racers, &send(&1, :released))
  end

  test "nonexistent directory refuses typed and leaves no orphan lock" do
    dir =
      Path.join(
        System.tmp_dir!(),
        "no_such_dir_court_#{System.unique_integer([:positive])}_#{:erlang.phash2(make_ref())}"
      )

    bad = Path.join(dir, "x.dets")
    assert {:error, {:dets_open_failed, _}} = Dets.start_link(path: bad)

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)

    {:ok, s} = Dets.start_link(path: bad)
    {:ok, _} = Dets.start_run(s, %{id: "r1", model: :m, bindings: %{}})
    GenServer.stop(s, :normal)
  end

  test "permission-denied directory refuses typed and leaves no orphan lock" do
    if uid() != "0" do
      dir =
        Path.join(
          System.tmp_dir!(),
          "ash_pplan_denied_#{System.unique_integer([:positive])}_#{:erlang.phash2(make_ref())}"
        )

      File.mkdir_p!(dir)
      File.chmod!(dir, 0o000)

      on_exit(fn ->
        File.chmod(dir, 0o755)
        File.rm_rf(dir)
      end)

      bad = Path.join(dir, "x.dets")
      assert {:error, {:dets_open_failed, _}} = Dets.start_link(path: bad)

      File.chmod!(dir, 0o755)
      {:ok, s} = Dets.start_link(path: bad)
      assert {:ok, _} = Dets.start_run(s, %{id: "r1", model: :m, bindings: %{}})
      GenServer.stop(s, :normal)
    end
  end

  test "kill mid-burst preserves every acked write, frees lock, and advances seq",
       %{path: path} do
    {:ok, s} = Dets.start_link(path: path)
    {:ok, _} = Dets.start_run(s, %{id: "r1", model: :m, bindings: %{}})
    me = self()

    Enum.each(1..60, fn n ->
      Task.start(fn ->
        case Dets.deliver_signal(s, "r1", "go#{n}", n) do
          {:ok, sig} ->
            {:ok, _cp} = Dets.record(s, "r1", "k#{n}", "l", n, %{})
            send(me, {:acked, sig.id, sig.seq})

          _ ->
            :ok
        end
      end)
    end)

    first_ack =
      receive do
        {:acked, id, seq} -> {id, seq}
      after
        10_000 -> flunk("burst stalled: no write acknowledged within 10s")
      end

    Process.unlink(s)
    down = Process.monitor(s)
    Process.exit(s, :kill)
    assert_receive {:DOWN, ^down, :process, ^s, :killed}

    acked = drain_acked([first_ack])
    assert acked != []

    {:ok, s2} = open_repaired(path, System.monotonic_time(:millisecond) + 10_000)
    by_id = Dets.signals(s2, "r1") |> Map.new(&{&1.id, &1})

    for {id, seq} <- acked do
      assert sig = by_id[id], "acknowledged signal #{id} lost after reopen"
      assert sig.seq == seq
    end

    {:ok, next_sig} = Dets.deliver_signal(s2, "r1", "after", 0)
    max_acked = acked |> Enum.map(&elem(&1, 0)) |> Enum.max()
    assert next_sig.id > max_acked

    GenServer.stop(s2, :normal)
    {:ok, s3} = Dets.start_link(path: path)
    assert Dets.get_run(s3, "r1").id == "r1"
    GenServer.stop(s3, :normal)
  end

  defp spawn_racers(count, open_fun) do
    me = self()

    for _ <- 1..count do
      spawn(fn ->
        Process.flag(:trap_exit, true)

        case open_fun.() do
          {:ok, pid} ->
            send(me, {:racer, self(), {:ok, pid}})

            receive do
              :released -> :ok
            end

          error ->
            send(me, {:racer, self(), error})
        end
      end)
    end
  end

  defp collect_racers(0, acc), do: Enum.reverse(acc)

  defp collect_racers(n, acc) do
    receive do
      {:racer, _launcher, result} -> collect_racers(n - 1, [result | acc])
    after
      60_000 -> flunk("racers did not all report: got #{length(acc)}")
    end
  end

  defp drain_acked(acc) do
    receive do
      {:acked, id, seq} -> drain_acked([{id, seq} | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp open_repaired(path, deadline) do
    case Dets.start_link(path: path) do
      {:ok, pid} ->
        {:ok, pid}

      {:error, {:dets_open_failed, {:not_a_dets_file, _}}} ->
        if System.monotonic_time(:millisecond) >= deadline do
          raise("reopen stalled through DETS repair past deadline")
        end

        :erlang.yield()
        open_repaired(path, deadline)

      error ->
        error
    end
  end

  defp uid do
    case System.cmd("id", ["-u"]) do
      {out, 0} -> String.trim(out)
      _ -> "0"
    end
  end
end
