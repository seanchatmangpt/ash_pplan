# Hermetic CLI Red Witnesses (`RW-HP-01..RW-HP-08`) and scratch-copy mutation court
# (run as: elixir scripts/hook_rw_cli.exs <rw_hp_01..rw_hp_08|mutate_court>).
#
# Exit code contract:
#   rw_hp_01..rw_hp_08  exits 1 ONLY when every expected guard refusal matches exactly;
#                       exits 0 if a guard fails to refuse OR on any unexpected crash
#                       (preventing accidental crashes from masquerading as Red Witness passes).
#   mutate_court        exits 0 ONLY when a SHIM-COURT demotion in a scratch copy of
#                       pipeline.ex causes rw_hp_07 in a fresh child VM to exit 0 (SURVIVED),
#                       scratch cleanup succeeds, and canonical pipeline.ex SHA-512 is intact.

defmodule HookRwCli do
  import Bitwise, only: [band: 2, bxor: 2]

  @root Path.expand("..", __DIR__)
  @canonical_pipeline Path.join(@root, "lib/ash_pplan/hooks/pipeline.ex")
  @script_path __ENV__.file
  @pinned_elixirc "/opt/homebrew/opt/elixir/bin/elixirc"
  @pinned_elixir "/opt/homebrew/opt/elixir/bin/elixir"

  def main(["mutate_court"]) do
    run_mutate_court()
  end

  def main([mode])
      when mode in [
             "rw_hp_01",
             "rw_hp_02",
             "rw_hp_03",
             "rw_hp_04",
             "rw_hp_05",
             "rw_hp_06",
             "rw_hp_07",
             "rw_hp_08"
           ] do
    run_red_witness(mode)
  end

  def main(_other) do
    IO.puts(
      :stderr,
      "usage: hook_rw_cli.exs rw_hp_01|rw_hp_02|rw_hp_03|rw_hp_04|rw_hp_05|rw_hp_06|rw_hp_07|rw_hp_08|mutate_court"
    )

    2
  end

  defp run_red_witness(mode) do
    try do
      setup_paths!()
      {:ok, _} = Application.ensure_all_started(:crypto)
      {:ok, _} = Application.ensure_all_started(:ash)
      ensure_real_manifest!()
      execute_witness(mode)
    rescue
      e ->
        IO.puts(
          :stderr,
          "#{String.upcase(mode)} ERROR unexpected exception: #{Exception.message(e)}"
        )

        0
    catch
      kind, reason ->
        IO.puts(:stderr, "#{String.upcase(mode)} ERROR unexpected #{kind}: #{inspect(reason)}")
        0
    end
  end

  # Append _build/test/lib/*/ebin so any prepended `-pa <scratch_ebin>` stays first
  # on the Erlang code path during mutate_court child execution.
  defp setup_paths! do
    ebin_dirs =
      @root
      |> Path.join("_build/test/lib/*/ebin")
      |> Path.wildcard()
      |> Enum.sort()

    if ebin_dirs == [] do
      raise "missing _build/test/lib/*/ebin; compile MIX_ENV=test first"
    end

    Enum.each(ebin_dirs, &Code.append_path/1)
  end

  defp ensure_real_manifest! do
    case AshPPlan.Hooks.Manifest.verify() do
      {:ok, _} -> :ok
      other -> raise "real manifest verification failed: #{inspect(other)}"
    end
  end

  defp execute_witness("rw_hp_01") do
    nine = for i <- 1..9, do: {"s#{i}", "p", "o"}
    r1 = AshPPlan.Hooks.Enforcement.enforce(:repair, triples: nine)

    r2 =
      AshPPlan.Hooks.Pipeline.register_hook(%{
        base_hook()
        | engines: ["SHACL-AllConform", "DuckDB"]
      })

    {:ok, hook} = AshPPlan.Hooks.Pipeline.register_hook(base_hook())

    r3 =
      AshPPlan.Hooks.Pipeline.evaluate(
        hook,
        base_candidate(hook.id, %{queue_bytes: 1_048_577}),
        last_epoch: 0
      )

    case {r1, r2, r3} do
      {{:error, 0xE20D}, {:error, 0xE304}, {:refuse, %{code: 0xE210}}} ->
        IO.puts("RW-HP-01 KILLED 0xE20D 0xE304 0xE210")
        1

      other ->
        IO.puts("RW-HP-01 SURVIVED #{inspect(other)}")
        0
    end
  end

  defp execute_witness("rw_hp_02") do
    rejected_cnsa2_prims = ["SHA-512", "SLH-DSA"]
    r1 = AshPPlan.Hooks.PccfV2Gate.check_profile(0x0014, rejected_cnsa2_prims)
    {:ok, hook} = AshPPlan.Hooks.Pipeline.register_hook(base_hook())

    r2 =
      AshPPlan.Hooks.Pipeline.dispatch(
        hook,
        base_candidate(hook.id, %{primitives: ["SHA-256"]}),
        last_epoch: 0
      )

    case {r1, r2} do
      {{:error, 0xE824}, {:refuse, %{code: 0xE820} = d}} ->
        if not Map.has_key?(d, :delta) and not Map.has_key?(d, :enforcement) do
          IO.puts("RW-HP-02 KILLED 0xE824 0xE820")
          1
        else
          IO.puts("RW-HP-02 SURVIVED unexpected delta/enforcement: #{inspect(d)}")
          0
        end

      other ->
        IO.puts("RW-HP-02 SURVIVED #{inspect(other)}")
        0
    end
  end

  defp execute_witness("rw_hp_03") do
    {:ok, env} = AshPPlan.Hooks.PccfV2Gate.seal_phase0("seed", "deontic-header")
    r1 = AshPPlan.Hooks.PccfV2Gate.verify(flip_byte(env, 0))

    manifest_raw = File.read!(AshPPlan.Hooks.Manifest.default_path())
    {idx, _} = :binary.match(manifest_raw, "sha512:")
    r2 = AshPPlan.Hooks.Manifest.verify_content(flip_byte(manifest_raw, idx + 8))

    case {r1, r2} do
      {{:error, 0xE607}, {:error, 0xE811}} ->
        IO.puts("RW-HP-03 KILLED 0xE607 0xE811")
        1

      other ->
        IO.puts("RW-HP-03 SURVIVED #{inspect(other)}")
        0
    end
  end

  defp execute_witness("rw_hp_04") do
    hook_def = base_hook(%{mode: :repair})
    cand = base_candidate(hook_def.id, %{epoch: 5})

    res =
      AshPPlan.Action.EvaluateHook.run(
        %{arguments: %{hook_id: hook_def.id, candidate: cand}},
        [hooks: %{hook_def.id => hook_def}, last_epoch: 5],
        %{}
      )

    case res do
      {:ok, %{verdict: :refuse, detail: %{code: 0xE201} = d}} ->
        if not Map.has_key?(d, :delta) and not Map.has_key?(d, :enforcement) do
          IO.puts("RW-HP-04 KILLED 0xE201")
          1
        else
          IO.puts("RW-HP-04 SURVIVED unexpected delta/enforcement: #{inspect(d)}")
          0
        end

      other ->
        IO.puts("RW-HP-04 SURVIVED #{inspect(other)}")
        0
    end
  end

  defp execute_witness("rw_hp_05") do
    r1 = AshPPlan.Hooks.Enforcement.enforce(:saga_rollback, steps: [%{id: :a}])
    r2 = AshPPlan.Hooks.Enforcement.enforce(:saga_rollback, steps: [])

    case {r1, r2} do
      {{:error, 0xE302}, {:error, 0xE302}} ->
        IO.puts("RW-HP-05 KILLED 0xE302")
        1

      other ->
        IO.puts("RW-HP-05 SURVIVED #{inspect(other)}")
        0
    end
  end

  defp execute_witness("rw_hp_06") do
    r1 =
      AshPPlan.Hooks.Pipeline.register_hook(%{
        base_hook()
        | ui: %{literals: ["~H\"<div>x</div>\""]}
      })

    r2 = AshPPlan.Hooks.Pipeline.register_hook(%{base_hook() | ui: %{renderer: :webgpu}})
    r3 = AshPPlan.Hooks.Pipeline.register_hook(%{base_hook() | ui: %{targets: [{48, 23}]}})

    case {r1, r2, r3} do
      {{:error, :str_literal_forbidden}, {:error, :normative_gpu_ui_forbidden},
       {:error, :target_below_statutory_floor}} ->
        IO.puts(
          "RW-HP-06 KILLED :str_literal_forbidden :normative_gpu_ui_forbidden :target_below_statutory_floor"
        )

        1

      other ->
        IO.puts("RW-HP-06 SURVIVED #{inspect(other)}")
        0
    end
  end

  defp execute_witness("rw_hp_07") do
    r1 =
      AshPPlan.Hooks.Pipeline.register_hook(%{
        base_hook()
        | iri: "http://www.w3.org/ns/dcat#Dataset"
      })

    r2 = AshPPlan.Hooks.Pipeline.register_hook(%{base_hook() | inputs: [:g_quarantine]})

    case {r1, r2} do
      {{:error, 0xE301}, {:error, 0xE409}} ->
        IO.puts("RW-HP-07 KILLED 0xE301 0xE409")
        1

      other ->
        IO.puts("RW-HP-07 SURVIVED #{inspect(other)}")
        0
    end
  end

  defp execute_witness("rw_hp_08") do
    r1 =
      AshPPlan.Hooks.Pipeline.check_witness(%{
        positive_exit: 0,
        red_exit: 0,
        mutated: false,
        collaborators: :real
      })

    r2 =
      AshPPlan.Hooks.Pipeline.check_witness(%{
        positive_exit: 0,
        red_exit: 1,
        mutated: false,
        collaborators: :mock
      })

    case {r1, r2} do
      {{:error, 0xE812}, {:error, 0xE812}} ->
        IO.puts("RW-HP-08 KILLED 0xE812")
        1

      other ->
        IO.puts("RW-HP-08 SURVIVED #{inspect(other)}")
        0
    end
  end

  defp run_mutate_court do
    {:ok, _} = Application.ensure_all_started(:crypto)

    if not pinned_executable?(@pinned_elixirc) or not pinned_executable?(@pinned_elixir) do
      IO.puts(
        :stderr,
        "mutate_court FAIL: missing or non-executable pinned elixir toolchain (#{@pinned_elixirc}, #{@pinned_elixir})"
      )

      1
    else
      before_sha = file_sha512(@canonical_pipeline)

      scratch_dir =
        Path.join(
          System.get_env("TMPDIR") || System.tmp_dir!(),
          "hook_mut_#{System.pid()}_#{:erlang.unique_integer([:positive])}"
        )

      scratch_src = Path.join(scratch_dir, "pipeline.ex")
      scratch_ebin = Path.join(scratch_dir, "ebin")

      result =
        try do
          File.mkdir_p!(scratch_ebin)
          src = File.read!(@canonical_pipeline)

          mutated_src =
            Regex.replace(
              ~r/defp check_iri\(iri\) do\s+if iri in @allowed_hook_iris, do: :ok, else: \{:error, 0xE301\}\s+end/,
              src,
              "# SHIM-COURT mutation: demote check_iri/1 to always :ok\n  defp check_iri(_iri) do\n    _ = @allowed_hook_iris\n    :ok\n  end"
            )

          if mutated_src == src do
            raise "failed to plant SHIM-COURT demotion into scratch pipeline.ex"
          end

          File.write!(scratch_src, mutated_src)

          {compile_out, compile_code} =
            env_cmd(@pinned_elixirc, ["-o", scratch_ebin, scratch_src])

          if compile_code != 0 do
            raise "scratch elixirc failed (#{compile_code}): #{compile_out}"
          end

          beam_file = Path.join(scratch_ebin, "Elixir.AshPPlan.Hooks.Pipeline.beam")

          if not File.regular?(beam_file) do
            raise "scratch beam missing: #{beam_file}"
          end

          {child_out, child_code} =
            env_cmd(@pinned_elixir, ["-pa", scratch_ebin, @script_path, "rw_hp_07"])

          {:ok, child_code, child_out}
        rescue
          e -> {:error, Exception.message(e)}
        after
          File.rm_rf!(scratch_dir)
        end

      after_sha = file_sha512(@canonical_pipeline)
      sha_ok? = :crypto.hash_equals(before_sha, after_sha)
      cleaned? = not File.exists?(scratch_dir)

      case {result, sha_ok?, cleaned?} do
        {{:ok, 0, child_out}, true, true} ->
          if String.contains?(child_out, "RW-HP-07 SURVIVED") do
            IO.puts(
              "mutate_court: OK (SHIM-COURT demotion flipped rw_hp_07 to SURVIVED exit 0; canonical pipeline.ex SHA-512 unchanged)"
            )

            0
          else
            IO.puts(
              :stderr,
              "mutate_court FAIL: child exited 0 without SURVIVED sentinel: #{child_out}"
            )

            1
          end

        {{:ok, child_code, child_out}, true, true} ->
          IO.puts(
            :stderr,
            "mutate_court FAIL: court did not flip (expected child exit 0, got #{child_code}): #{child_out}"
          )

          1

        {{:error, msg}, _, _} ->
          IO.puts(:stderr, "mutate_court FAIL: #{msg}")
          1

        {_, false, _} ->
          IO.puts(:stderr, "mutate_court FAIL: canonical pipeline.ex SHA-512 mutated!")
          1

        {_, _, false} ->
          IO.puts(
            :stderr,
            "mutate_court FAIL: scratch directory cleanup incomplete: #{scratch_dir}"
          )

          1
      end
    end
  end

  defp pinned_executable?(path) do
    case File.stat(path) do
      {:ok, %File.Stat{type: :regular, mode: mode}} -> band(mode, 0o111) != 0
      _ -> false
    end
  end

  defp env_cmd(binary, args) do
    env_args = [
      "-i",
      "HOME=#{System.get_env("HOME") || "/Users/sac"}",
      "LANG=en_US.UTF-8",
      "PATH=/opt/homebrew/opt/erlang/bin:/opt/homebrew/opt/elixir/bin:/usr/bin:/bin",
      "MIX_ENV=test",
      binary | args
    ]

    System.cmd("/usr/bin/env", env_args, stderr_to_stdout: true)
  end

  defp base_hook(overrides \\ %{}) do
    %{
      id: "urn:uuid:7d0c6f0e-0000-4000-8000-000000000001",
      iri: "urn:oid:1.3.6.1.4.1.0.20.40.10",
      tier: :ring0,
      engines: ["SHACL-AllConform", "ASK"],
      mode: :block,
      inputs: [:g_tbox, :g_charter, :g_design, :g_verdict],
      ticks: 8,
      ui: %{literals: ["Appeal"], targets: [{48, 48}]}
    }
    |> Map.merge(overrides)
  end

  defp base_candidate(hook_id, overrides) do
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

    Map.put_new_lazy(merged, :receipt, fn ->
      {:ok, r} =
        AshPPlan.Hooks.PccfV2Gate.seal_phase0(
          AshPPlan.Hooks.Pipeline.verdict_seed(hook_id, merged.epoch, :admit),
          "deontic-header"
        )

      r
    end)
  end

  defp flip_byte(bin, offset) do
    <<pre::binary-size(^offset), b, post::binary>> = bin
    <<pre::binary, bxor(b, 1), post::binary>>
  end

  defp file_sha512(path) do
    :crypto.hash(:sha512, File.read!(path))
  end
end

System.halt(HookRwCli.main(System.argv()))
