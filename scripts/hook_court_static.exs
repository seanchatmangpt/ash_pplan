# Hermetic static court for the Knowledge Hook manifest, receipts, and TriG resolutions
# (run as: elixir scripts/hook_court_static.exs <mode> [args]).
#
# Modes:
#   seal                  positive gate: recompute SHA-512 pins in hook_dispatch.toml, exit 0.
#   flip                  Red Witness: flip 1 byte of hook_dispatch.toml, exit 1 on 0xE811.
#   static                positive gate: forbidden-token scan over lib/ash_pplan/hooks, exit 0.
#   plant                 Red Witness: scan a planted offending line, exit 1 when detected.
#   receipts              positive gate: scan receipts/**/*.toml (excl. archive/) vs 3-file allowlist.
#   receipt_flip          Red Witness: inject [projection_seal] into live receipt, exit 1 on 0xE811.
#   trig                  positive gate: verify priv/ontology/aporia_resolutions.trig invariants.
#   trig_flip             Red Witness: inject bnode/dcat/private-HTTP into TriG, exit 1 on 0xE880/0xE301.
#   registry_parity       positive gate: ensure Hooks.* and EvaluateHook emit zero banned/unallocated codes.
#   registry_flip         Red Witness: plant 0xE500/0xE605/0xE906 code snippets, exit 1 when detected.
#   verify_receipt <path> validate live Stage 4 receipt schema, discipline, and zero [projection_seal].

defmodule HookCourtStatic do
  @root Path.expand("..", __DIR__)
  @manifest Path.join(@root, "priv/manifests/hook_dispatch.toml")
  @hooks_dir Path.join(@root, "lib/ash_pplan/hooks")
  @evaluate_hook_path Path.join(@root, "lib/ash_pplan/action/evaluate_hook.ex")
  @receipts_dir Path.join(@root, "receipts")
  @trig_path Path.join(@root, "priv/ontology/aporia_resolutions.trig")
  @sha_pin ~r/^sha512:[0-9a-f]{128}\z/

  @forbidden_registry_codes %{
    0xE500 => "0xE500",
    0xE605 => "0xE605",
    0xE549 => "0xE549",
    0xE906 => "0xE906",
    0xE908 => "0xE908",
    0xE909 => "0xE909",
    0xE90C => "0xE90C",
    0xE90D => "0xE90D",
    0xE547 => "0xE547"
  }
  @forbidden_registry_regex ~r/(?<![0-9a-fA-F])0x(?:e500|e605|e549|e906|e908|e909|e90c|e90d|e547)(?![0-9a-fA-F])/i

  @pin_freshness_paths [
    {"manifest", "priv/manifests/hook_dispatch.toml"},
    {"source_graph", "priv/ontology/knowledge_hooks.ttl"},
    {"trig", "priv/ontology/aporia_resolutions.trig"},
    {"glaw", "/Users/sac/.local/bin/glaw"}
  ]

  @frozen_projection_seal_allowlist MapSet.new([
                                      "wave_v26_12_18_A_seal.toml",
                                      "release_v26_12_18_phase0.toml",
                                      "wave_W0_seal.toml"
                                    ])

  @standing_vocab MapSet.new([
                    "UNKNOWN",
                    "PARTIAL_ALIVE",
                    "ALIVE",
                    "BLOCKED",
                    "BUILD_BROKEN",
                    "UNSUPPORTED",
                    "REFUSED"
                  ])

  @allowed_public_http_prefixes [
    "http://www.w3.org/",
    "https://www.w3.org/",
    "http://purl.org/net/p-plan#",
    "http://qudt.org/",
    "http://open-services.net/ns/cm#",
    "https://w3id.org/airo#",
    "https://w3id.org/dpv#",
    "https://ocel-standard.org/2.0/",
    "https://spdx.org/rdf/"
  ]

  @forbidden [
    {~r/~H["']/, "STR_LITERAL_FORBIDDEN"},
    {~r/Ash\.Notifier/, "ZERO_ASH_SIGNALS"},
    {~r/(Process\.sleep|:timer\.sleep)(\(|\s)/, "ZERO_SLEEPS"}
  ]

  def main(["seal"]) do
    errors = verify_seal(File.read!(@manifest))
    puts_result("seal", "OK", errors)
    if errors == [], do: 0, else: 1
  end

  def main(["flip"]) do
    raw = File.read!(@manifest)
    start = pin_offset(raw)
    patched = flip_hex_byte(raw, start + 8)
    errors = verify_seal(patched)

    drift_detected? =
      Enum.any?(errors, &(String.contains?(&1, "0xE811") and String.contains?(&1, "drift")))

    puts_detected("flip", if(drift_detected?, do: errors, else: []))
    if drift_detected?, do: 1, else: 0
  end

  def main(["static"]) do
    files = Path.wildcard(Path.join(@hooks_dir, "*.ex"))

    findings =
      files
      |> Enum.sort()
      |> Enum.flat_map(fn src ->
        Enum.map(scan(File.read!(src)), fn label -> "#{Path.basename(src)}: #{label}" end)
      end)

    puts_result("static", "OK", findings)
    if findings == [], do: 0, else: 1
  end

  def main(["plant"]) do
    findings = scan("def render, do: ~H\"<div></div>\"\n")
    puts_detected("plant", findings)
    if findings != [], do: 1, else: 0
  end

  def main(["receipts"]) do
    errors = verify_all_receipts()
    puts_result("receipts", "OK", errors)
    if errors == [], do: 0, else: 1
  end

  def main(["receipt_flip"]) do
    glaw_sha = "sha512:" <> String.duplicate("a", 128)

    valid_base = """
    [receipt_meta]
    court = "knowledge_hook_court"
    verifier_script = "bin/hook-court"
    crypto_mode = "SHA-512-CHAIN-PHASE0"
    ga_eligible = false
    pushed = false
    standing = "PARTIAL_ALIVE"
    gates_passed = 1
    gates_total = 1
    pos_passed = 1
    rw_passed = 0
    red_witness_count = 0
    anti_cheat_scan = "PASS (0 findings, 0 blocking across 7 paths)"
    glaw_present = true
    glaw_path = "/Users/sac/.local/bin/glaw"
    glaw_sha512 = "#{glaw_sha}"

    [[receipt_meta.gates]]
    name = "seal"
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

    base_file_errors = verify_receipt_entry("receipts/forged_seal.toml", valid_base)
    base_live_errors = verify_live_receipt_text(valid_base)
    base_errors = Enum.uniq(base_file_errors ++ base_live_errors)

    if base_errors != [] do
      IO.puts(:stderr, "FAIL receipt_flip baseline invalid: #{Enum.join(base_errors, "; ")}")
      2
    else
      injected = valid_base <> "\n[projection_seal]\nforged = true\n"
      file_errors = verify_receipt_entry("receipts/forged_seal.toml", injected)
      live_errors = verify_live_receipt_text(injected)
      errors = Enum.uniq(file_errors ++ live_errors)

      file_flipped? =
        Enum.any?(
          file_errors,
          &(String.contains?(&1, "0xE811") and String.contains?(&1, "[projection_seal]"))
        )

      live_flipped? =
        Enum.any?(
          live_errors,
          &(String.contains?(&1, "0xE811") and String.contains?(&1, "[projection_seal]"))
        )

      seal_detected? = file_flipped? and live_flipped?
      outcome = if seal_detected?, do: receipt_pin_flip(), else: :undetected

      case outcome do
        {:detected, pin_errors} ->
          puts_detected("receipt_flip", errors ++ pin_errors)
          1

        :baseline_invalid ->
          2

        _ ->
          puts_detected("receipt_flip", [])
          0
      end
    end
  end

  def main(["trig"]) do
    errors =
      case File.read(@trig_path) do
        {:ok, text} -> verify_trig(text)
        {:error, reason} -> ["0xE880 missing #{@trig_path}: #{inspect(reason)}"]
      end

    puts_result("trig", "OK", errors)
    if errors == [], do: 0, else: 1
  end

  def main(["trig_flip"]) do
    base =
      case File.read(@trig_path) do
        {:ok, text} -> text
        {:error, _} -> ""
      end

    bnode_errors =
      verify_trig(
        base <>
          "\nGRAPH <urn:oid:1.3.6.1.4.1.0.20.41.14> { _:b0 <urn:oid:1.3.6.1.4.1.0.20.41.106> \"x\" . }\n"
      )

    collection_bnode_errors =
      verify_trig(
        base <>
          "\nGRAPH <urn:oid:1.3.6.1.4.1.0.20.41.14> { <urn:oid:1.3.6.1.4.1.0.20.41.201> <urn:oid:1.3.6.1.4.1.0.20.41.106> ( \"a\" \"b\" ) . }\n"
      )

    dcat_errors =
      verify_trig("PREFIX dcat: <http://www.w3.org/ns/dcat#>\n" <> base)

    http_errors =
      verify_trig(
        base <>
          "\nGRAPH <urn:oid:1.3.6.1.4.1.0.20.41.14> { <http://evil.invalid/aporia> <urn:oid:1.3.6.1.4.1.0.20.41.106> \"x\" . }\n"
      )

    upper_http_errors =
      verify_trig(
        base <>
          "\nGRAPH <urn:oid:1.3.6.1.4.1.0.20.41.14> { <HTTP://evil.invalid/aporia> <urn:oid:1.3.6.1.4.1.0.20.41.106> \"x\" . }\n"
      )

    detected =
      Enum.filter(bnode_errors, &String.contains?(&1, "0xE880")) ++
        Enum.filter(collection_bnode_errors, &String.contains?(&1, "0xE880")) ++
        Enum.filter(dcat_errors, &String.contains?(&1, "0xE301")) ++
        Enum.filter(http_errors, &String.contains?(&1, "0xE301")) ++
        Enum.filter(upper_http_errors, &String.contains?(&1, "0xE301"))

    all_flipped? =
      Enum.any?(bnode_errors, &String.contains?(&1, "0xE880")) and
        Enum.any?(collection_bnode_errors, &String.contains?(&1, "0xE880")) and
        Enum.any?(dcat_errors, &String.contains?(&1, "0xE301")) and
        Enum.any?(http_errors, &String.contains?(&1, "0xE301")) and
        Enum.any?(upper_http_errors, &String.contains?(&1, "0xE301"))

    puts_detected("trig_flip", if(all_flipped?, do: detected, else: []))
    if all_flipped?, do: 1, else: 0
  end

  def main(["registry_parity"]) do
    files =
      (Path.wildcard(Path.join(@hooks_dir, "*.ex")) ++ [@evaluate_hook_path])
      |> Enum.uniq()
      |> Enum.sort()

    findings =
      if files == [] do
        ["0xE811 no hook source files found for registry_parity"]
      else
        Enum.flat_map(files, fn src_path ->
          case File.read(src_path) do
            {:ok, text} ->
              rel = Path.relative_to(src_path, @root)
              Enum.map(scan_registry_parity(text), fn code -> "#{rel}: #{code}" end)

            {:error, reason} ->
              ["0xE811 cannot read #{Path.relative_to(src_path, @root)}: #{inspect(reason)}"]
          end
        end)
      end

    puts_result("registry_parity", "OK", findings)
    if findings == [], do: 0, else: 1
  end

  def main(["registry_flip"]) do
    doc_and_comment_only = """
    @moduledoc \"\"\"
    Mentions 0xE605 and 0xE500 in docs only.
    \"\"\"
    # Comment citing 0xE906 and 0xE547
    @doc ~s(0xE908 0xE909)
    def ok, do: :ok
    """

    baseline_findings = scan_registry_parity(doc_and_comment_only)
    f_e500 = scan_registry_parity("def bad, do: {:error, 0xE500}\n")
    f_e605 = scan_registry_parity("def bad, do: {:error, 0xE605}\n")
    f_e906 = scan_registry_parity("def bad, do: {:error, 0xE906}\n")

    detected? =
      baseline_findings == [] and
        Enum.any?(f_e500, &(String.downcase(&1) == "0xe500")) and
        Enum.any?(f_e605, &(String.downcase(&1) == "0xe605")) and
        Enum.any?(f_e906, &(String.downcase(&1) == "0xe906"))

    detected = if detected?, do: f_e500 ++ f_e605 ++ f_e906, else: []
    puts_detected("registry_flip", detected)
    if detected?, do: 1, else: 0
  end

  def main(["verify_receipt", path]) when is_binary(path) do
    errors =
      case File.read(path) do
        {:ok, text} -> verify_live_receipt_text(text)
        {:error, reason} -> ["0xE811 cannot read #{path}: #{inspect(reason)}"]
      end

    puts_result("verify_receipt", "OK", errors)
    if errors == [], do: 0, else: 1
  end

  def main(_other) do
    IO.puts(
      :stderr,
      "usage: hook_court_static.exs seal|flip|static|plant|receipts|receipt_flip|trig|trig_flip|registry_parity|registry_flip|verify_receipt <path>"
    )

    2
  end

  # --- seal verification -----------------------------------------------------------

  defp verify_seal(text) do
    case parse_toml(text) do
      {:ok, data} -> check_seal(Map.get(data, "projection_seal"))
      :error -> ["0xE811 manifest does not parse"]
    end
  end

  defp check_seal(seal) when is_map(seal) do
    dcat =
      if Map.get(seal, "dcat_enabled") == false,
        do: [],
        else: ["0xE301 dcat_enabled must be false"]

    pins = [
      {"source_graph_path", "source_graph_sha512"},
      {"root_ontology_path", "root_ontology_sha512"}
    ]

    dcat ++
      Enum.flat_map(pins, fn {path_key, digest_key} ->
        digest = to_string(Map.get(seal, digest_key, ""))

        cond do
          not Regex.match?(@sha_pin, digest) ->
            ["0xE811 #{digest_key} malformed"]

          file_sha512(Map.get(seal, path_key, "")) != String.slice(digest, 7, 128) ->
            ["0xE811 #{path_key} drift"]

          true ->
            []
        end
      end)
  end

  defp check_seal(_other), do: ["0xE811 missing [projection_seal]"]

  defp file_sha512(path) do
    data = @root |> Path.join(to_string(path)) |> File.read!()
    Base.encode16(:crypto.hash(:sha512, data), case: :lower)
  end

  # --- receipt hygiene & live receipt validation -----------------------------------

  defp verify_all_receipts do
    files =
      [@receipts_dir, "**", "*.toml"]
      |> Path.join()
      |> Path.wildcard()
      |> Enum.reject(fn path ->
        rel = Path.relative_to(path, @root)

        String.starts_with?(rel, "receipts/archive/") or
          String.starts_with?(Path.basename(path), "._")
      end)
      |> Enum.sort()

    if files == [] do
      ["0xE811 no receipt .toml files found under receipts/"]
    else
      Enum.flat_map(files, fn path ->
        rel = Path.relative_to(path, @root)
        verify_receipt_entry(rel, File.read!(path))
      end)
    end
  end

  defp verify_receipt_entry(rel_path, text) do
    case parse_toml(text) do
      :error ->
        ["0xE811 #{rel_path}: TOML parse error"]

      {:ok, data} ->
        has_seal? = Map.has_key?(data, "projection_seal")
        basename = Path.basename(rel_path)

        allowlisted? =
          Path.dirname(rel_path) == "receipts" and
            MapSet.member?(@frozen_projection_seal_allowlist, basename)

        cond do
          has_seal? and not allowlisted? ->
            ["0xE811 #{rel_path}: forbidden [projection_seal] outside 3-file v26.12.18 allowlist"]

          not has_seal? and allowlisted? ->
            ["0xE811 #{rel_path}: frozen v26.12.18 allowlisted receipt missing [projection_seal]"]

          true ->
            []
        end
    end
  end

  defp verify_live_receipt_text(text) do
    case parse_toml(text) do
      :error ->
        ["0xE811 live receipt TOML parse error"]

      {:ok, data} ->
        seal_err =
          if Map.has_key?(data, "projection_seal"),
            do: ["0xE811 live receipt must not contain [projection_seal]"],
            else: []

        meta_err = check_receipt_meta(Map.get(data, "receipt_meta"))
        disc_err = check_execution_discipline(Map.get(data, "execution_discipline"))
        aporia_err = check_aporia_summary(Map.get(data, "aporia_court_summary"))
        seal_err ++ meta_err ++ disc_err ++ aporia_err
    end
  end

  defp check_receipt_meta(meta) when is_map(meta) do
    standing = Map.get(meta, "standing")
    verifier_script = Map.get(meta, "verifier_script")
    glaw_present = Map.get(meta, "glaw_present")
    glaw_path = Map.get(meta, "glaw_path")
    glaw_sha = Map.get(meta, "glaw_sha512")
    gates = Map.get(meta, "gates")
    gates_total = Map.get(meta, "gates_total")
    gates_passed = Map.get(meta, "gates_passed")
    pos_passed = Map.get(meta, "pos_passed")
    rw_passed = Map.get(meta, "rw_passed")
    red_witness_count = Map.get(meta, "red_witness_count")
    anti_cheat_scan = Map.get(meta, "anti_cheat_scan")

    errors = []

    errors =
      if is_binary(verifier_script) and String.trim(verifier_script) != "",
        do: errors,
        else: ["0xE811 receipt_meta.verifier_script must be a non-empty string" | errors]

    errors =
      if Map.get(meta, "crypto_mode") == "SHA-512-CHAIN-PHASE0",
        do: errors,
        else: ["0xE811 receipt_meta.crypto_mode must be SHA-512-CHAIN-PHASE0" | errors]

    errors =
      if Map.get(meta, "ga_eligible") == false,
        do: errors,
        else: ["0xE811 receipt_meta.ga_eligible must be false" | errors]

    errors =
      if Map.get(meta, "pushed") == false,
        do: errors,
        else: ["0xE811 receipt_meta.pushed must be false" | errors]

    errors =
      if is_binary(standing) and MapSet.member?(@standing_vocab, standing),
        do: errors,
        else: ["0xE811 receipt_meta.standing outside closed vocabulary" | errors]

    errors =
      if is_binary(anti_cheat_scan) and String.trim(anti_cheat_scan) != "",
        do: errors,
        else: ["0xE811 receipt_meta.anti_cheat_scan must be a non-empty string" | errors]

    errors =
      if is_integer(pos_passed) and pos_passed >= 0,
        do: errors,
        else: ["0xE811 receipt_meta.pos_passed must be a non-negative integer" | errors]

    errors =
      if is_integer(rw_passed) and rw_passed >= 0,
        do: errors,
        else: ["0xE811 receipt_meta.rw_passed must be a non-negative integer" | errors]

    errors =
      if is_boolean(glaw_present) and is_binary(glaw_path) and glaw_path != "",
        do: errors,
        else: ["0xE811 receipt_meta glaw_present/glaw_path invalid" | errors]

    errors =
      cond do
        glaw_present == true and is_binary(glaw_sha) and Regex.match?(@sha_pin, glaw_sha) ->
          errors

        glaw_present == false and glaw_sha == "none" ->
          errors

        true ->
          [
            "0xE811 receipt_meta.glaw_sha512 invalid for glaw_present=#{inspect(glaw_present)}"
            | errors
          ]
      end

    errors =
      if is_list(gates) and gates != [] and Enum.all?(gates, &valid_gate_row?/1) do
        errors
      else
        ["0xE811 receipt_meta.gates must be a non-empty array of valid gate tables" | errors]
      end

    counts_ok? =
      is_list(gates) and is_integer(gates_total) and gates_total > 0 and
        gates_passed == gates_total and gates_passed == length(gates) and
        red_witness_count == Enum.count(gates, &(Map.get(&1, "expect") == "nonzero")) and
        is_integer(pos_passed) and pos_passed >= 0 and
        is_integer(rw_passed) and rw_passed >= 0 and
        pos_passed + rw_passed == gates_passed and
        rw_passed == red_witness_count

    errors =
      if counts_ok? do
        errors
      else
        [
          "0xE811 receipt_meta gate counts inconsistent (gates_total/gates_passed/pos_passed/rw_passed/red_witness_count)"
          | errors
        ]
      end

    # Optional Stage-4 emission block. Absent keys = legacy receipt, valid, no
    # freshness enforcement. Present keys are enforced (typed refusals below).
    {emitted_epoch, emitted_errors} =
      case Map.fetch(meta, "emitted_at") do
        :error ->
          {nil, []}

        {:ok, raw} ->
          case parse_emitted_at(raw) do
            {:ok, epoch} ->
              {epoch, []}

            :error ->
              msg =
                "0xE811 receipt_meta.emitted_at is not parseable ISO8601 UTC: " <> inspect(raw)

              {nil, [msg]}
          end
      end

    errors = Enum.reverse(emitted_errors) ++ errors

    errors =
      case Map.fetch(meta, "porcelain_count") do
        :error ->
          errors

        {:ok, count} when is_integer(count) and count >= 0 ->
          errors

        {:ok, count} ->
          [
            "0xE811 receipt_meta.porcelain_count must be a non-negative integer: #{inspect(count)}"
            | errors
          ]
      end

    errors =
      case Map.fetch(meta, "pin_freshness") do
        :error ->
          errors

        {:ok, rows} ->
          Enum.reverse(check_pin_freshness(rows, emitted_epoch)) ++ errors
      end

    Enum.reverse(errors)
  end

  defp check_receipt_meta(_), do: ["0xE811 missing [receipt_meta]"]

  defp valid_gate_row?(g) when is_map(g) do
    expect = Map.get(g, "expect")
    exit_code = Map.get(g, "exit")

    is_binary(Map.get(g, "name")) and is_binary(Map.get(g, "cmd")) and
      expect in ["zero", "nonzero"] and is_integer(exit_code) and
      ((expect == "zero" and exit_code == 0) or (expect == "nonzero" and exit_code != 0))
  end

  defp valid_gate_row?(_), do: false

  # --- receipt pin freshness (Stage-4 emission block) --------------------------------

  defp parse_emitted_at(raw) do
    case DateTime.from_iso8601(to_string(raw)) do
      {:ok, dt, _offset} -> {:ok, DateTime.to_unix(dt)}
      :error -> :error
    end
  end

  defp check_pin_freshness(rows, emitted_epoch) when is_list(rows) do
    Enum.flat_map(rows, &check_pin_row(&1, emitted_epoch))
  end

  defp check_pin_freshness(other, _emitted_epoch) do
    ["0xE811 receipt_meta.pin_freshness must be an array of pin tables, got: #{inspect(other)}"]
  end

  defp check_pin_row(row, emitted_epoch) when is_map(row) do
    name = Map.get(row, "name")
    path = Map.get(row, "path")
    sha = Map.get(row, "sha512")
    mtime_epoch = Map.get(row, "mtime_epoch")

    cond do
      not valid_pin_row_shape?(name, path, sha, mtime_epoch) ->
        [
          "0xE811 pin_freshness row shape invalid" <>
            " (want name/path strings, sha512:<128 lowercase hex>, integer mtime_epoch):" <>
            " #{inspect(row)}"
        ]

      emitted_epoch == nil ->
        ["0xE811 pin_freshness[#{name}] requires a parseable receipt_meta.emitted_at"]

      true ->
        enforce_pin_freshness(name, path, sha, emitted_epoch)
    end
  end

  defp check_pin_row(other, _emitted_epoch) do
    ["0xE811 pin_freshness row must be a table, got: #{inspect(other)}"]
  end

  defp valid_pin_row_shape?(name, path, sha, mtime_epoch) do
    is_binary(name) and name != "" and is_binary(path) and path != "" and
      is_binary(sha) and Regex.match?(@sha_pin, sha) and is_integer(mtime_epoch)
  end

  # Row enforcement order: (a) path exists, (b) digest re-derived from disk, then
  # (c) disk mtime must not be newer than the receipt's emitted_at epoch.
  defp enforce_pin_freshness(name, path, sha, emitted_epoch) do
    abs = repo_path(path)

    cond do
      not File.exists?(abs) ->
        ["0xE811 pin_freshness[#{name}] path missing on disk: #{path}"]

      true ->
        case File.read(abs) do
          {:ok, data} ->
            disk_sha = Base.encode16(:crypto.hash(:sha512, data), case: :lower)

            cond do
              disk_sha != String.slice(sha, 7, 128) ->
                [
                  "0xE811 pin_freshness[#{name}] sha512 drift for #{path}:" <>
                    " receipt #{sha} vs disk #{disk_sha}"
                ]

              true ->
                check_pin_mtime(name, path, emitted_epoch, abs)
            end

          {:error, reason} ->
            ["0xE811 pin_freshness[#{name}] unreadable: #{path} (#{inspect(reason)})"]
        end
    end
  end

  defp check_pin_mtime(name, path, emitted_epoch, abs) do
    case File.stat(abs, time: :posix) do
      {:ok, %{mtime: mtime}} when is_integer(mtime) and mtime > emitted_epoch ->
        [
          "0xE811 pin_freshness[#{name}] freshness violation:" <>
            " #{path} mtime #{mtime} is newer than emitted_at epoch #{emitted_epoch}"
        ]

      {:ok, _stat} ->
        []

      {:error, reason} ->
        ["0xE811 pin_freshness[#{name}] stat failed: #{path} (#{inspect(reason)})"]
    end
  end

  # Absolute paths (the glaw pin) pass through; repo-relative paths join @root.
  defp repo_path("/" <> _ = abs), do: abs
  defp repo_path(rel), do: Path.join(@root, rel)

  # --- receipt_flip pin_freshness Red Witness -----------------------------------------
  #
  # Builds an honest pin-carrying receipt from CURRENT disk digests, proves the
  # baseline passes the extended verifier, then flips one hex byte inside one
  # [[receipt_meta.pin_freshness]] sha512. The flipped digest stays regex-valid
  # (hex -> hex), so the refusal must come from the disk re-derivation (drift),
  # never from the shape check alone.

  defp receipt_pin_flip do
    pin_receipt = build_pin_receipt()
    baseline = verify_live_receipt_text(pin_receipt)

    if baseline != [] do
      IO.puts(:stderr, "FAIL receipt_flip pin baseline invalid: #{Enum.join(baseline, "; ")}")
      :baseline_invalid
    else
      flip_at = pin_freshness_sha_offset(pin_receipt)
      flipped = flip_hex_byte(pin_receipt, flip_at + 8)
      sha_errors = verify_live_receipt_text(flipped)

      sha_flipped? =
        Enum.any?(
          sha_errors,
          &(String.contains?(&1, "0xE811") and String.contains?(&1, "pin_freshness") and
              String.contains?(&1, "drift"))
        )

      min_pin_mtime =
        @pin_freshness_paths
        |> Enum.map(fn {_name, path} -> mtime_epoch_of(path) end)
        |> Enum.min()

      stale_emitted_at =
        (min_pin_mtime - 1)
        |> DateTime.from_unix!()
        |> DateTime.to_iso8601()

      stale_receipt = build_pin_receipt(stale_emitted_at)
      mtime_errors = verify_live_receipt_text(stale_receipt)

      mtime_flipped? =
        Enum.any?(
          mtime_errors,
          &(String.contains?(&1, "0xE811") and String.contains?(&1, "freshness violation"))
        )

      if sha_flipped? and mtime_flipped? do
        {:detected, sha_errors ++ mtime_errors}
      else
        :undetected
      end
    end
  end

  defp build_pin_receipt do
    max_pin_mtime =
      @pin_freshness_paths
      |> Enum.map(fn {_name, path} -> mtime_epoch_of(path) end)
      |> Enum.max()

    emitted_at =
      max(DateTime.to_unix(DateTime.utc_now()), max_pin_mtime)
      |> DateTime.from_unix!()
      |> DateTime.to_iso8601()

    build_pin_receipt(emitted_at)
  end

  defp build_pin_receipt(emitted_at) do
    glaw_sha = "sha512:" <> String.duplicate("a", 128)

    pin_rows =
      Enum.map_join(@pin_freshness_paths, "\n", fn {name, path} ->
        """
        [[receipt_meta.pin_freshness]]
        name = "#{name}"
        path = "#{path}"
        sha512 = "sha512:#{file_sha512_abs(path)}"
        mtime_epoch = #{mtime_epoch_of(path)}
        """
      end)

    """
    [receipt_meta]
    court = "knowledge_hook_court"
    verifier_script = "bin/hook-court"
    crypto_mode = "SHA-512-CHAIN-PHASE0"
    ga_eligible = false
    pushed = false
    standing = "PARTIAL_ALIVE"
    gates_passed = 1
    gates_total = 1
    pos_passed = 1
    rw_passed = 0
    red_witness_count = 0
    anti_cheat_scan = "PASS (0 findings, 0 blocking across 7 paths)"
    glaw_present = true
    glaw_path = "/Users/sac/.local/bin/glaw"
    glaw_sha512 = "#{glaw_sha}"
    emitted_at = "#{emitted_at}"
    porcelain_count = 4

    [[receipt_meta.gates]]
    name = "seal"
    cmd = "elixir scripts/hook_court_static.exs seal"
    expect = "zero"
    exit = 0

    #{pin_rows}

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

  defp file_sha512_abs(path) do
    data = path |> repo_path() |> File.read!()
    Base.encode16(:crypto.hash(:sha512, data), case: :lower)
  end

  defp mtime_epoch_of(path) do
    case File.stat(repo_path(path), time: :posix) do
      {:ok, %{mtime: mtime}} when is_integer(mtime) -> mtime
      _ -> 0
    end
  end

  defp pin_freshness_sha_offset(text) do
    marker = "[[receipt_meta.pin_freshness]]"

    case :binary.match(text, marker) do
      :nomatch ->
        raise "receipt_flip target missing: no [[receipt_meta.pin_freshness]] row"

      {pos, _len} ->
        suffix = :binary.part(text, pos, byte_size(text) - pos)

        case :binary.match(suffix, "sha512:") do
          :nomatch ->
            raise "receipt_flip target missing: no sha512 pin inside pin_freshness row"

          {rel, _len} ->
            pos + rel
        end
    end
  end

  # Mirrors the flip mode's one-byte mutation: a hex byte maps to a different hex
  # byte ('0' <-> '1', anything else -> '0'), so the pin regex still matches.
  defp flip_hex_byte(text, offset) do
    c = :binary.at(text, offset)

    if c not in ?0..?9 and c not in ?a..?f do
      raise "receipt_flip target at offset #{offset} is not a hex byte"
    end

    replacement = if c == ?0, do: ?1, else: ?0
    <<head::binary-size(^offset), _::binary-size(1), tail::binary>> = text
    <<head::binary, replacement, tail::binary>>
  end

  defp check_execution_discipline(disc) when is_map(disc) do
    checks = [
      {Map.get(disc, "verdict") == "DRY_RUN_INTENT_ONLY",
       "0xE811 execution_discipline.verdict must be DRY_RUN_INTENT_ONLY"},
      {Map.get(disc, "pre_push_guard") == "AUTONOMOUS_PUSH_FORBIDDEN",
       "0xE811 execution_discipline.pre_push_guard must be AUTONOMOUS_PUSH_FORBIDDEN"},
      {Map.get(disc, "build_ceiling") == 1,
       "0xE811 execution_discipline.build_ceiling must be 1"},
      {Map.get(disc, "operator_wip_ceiling") == 1,
       "0xE811 execution_discipline.operator_wip_ceiling must be 1"}
    ]

    for {false, msg} <- checks, do: msg
  end

  defp check_execution_discipline(_), do: ["0xE811 missing [execution_discipline]"]

  defp check_aporia_summary(summary) when is_map(summary) do
    ap_count = Map.get(summary, "ap_count")
    resolved_codes = Map.get(summary, "resolved_codes")
    ap_count_ok? = is_integer(ap_count) and ap_count > 0

    resolved_ok? =
      ap_count_ok? and is_list(resolved_codes) and length(resolved_codes) == ap_count and
        Enum.all?(resolved_codes, &(is_binary(&1) and &1 != ""))

    checks = [
      {Map.get(summary, "trig_path") == "priv/ontology/aporia_resolutions.trig",
       "0xE811 aporia_court_summary.trig_path mismatch"},
      {ap_count_ok?, "0xE811 aporia_court_summary.ap_count must be a positive integer"},
      {resolved_ok?,
       "0xE811 aporia_court_summary.resolved_codes must be a list of ap_count non-empty strings"},
      {Map.get(summary, "dcat_enabled") == false,
       "0xE301 aporia_court_summary.dcat_enabled must be false"},
      {Map.get(summary, "blank_nodes") == 0, "0xE880 aporia_court_summary.blank_nodes must be 0"}
    ]

    for {false, msg} <- checks, do: msg
  end

  defp check_aporia_summary(_), do: ["0xE811 missing [aporia_court_summary]"]

  # --- TriG verification -----------------------------------------------------------

  defp verify_trig(text) when is_binary(text) do
    no_comments_or_strings = strip_trig_comments_and_strings(text)
    no_iris = strip_trig_iris(no_comments_or_strings)

    bnode_err =
      if Regex.match?(~r/_:[A-Za-z0-9_.-]*/, no_iris) or
           Regex.match?(~r/\[|\]/, no_iris) do
        ["0xE880 blank node forbidden in TriG"]
      else
        []
      end

    collection_bnode_err =
      if no_iris =~ ~r/[()]/ do
        ["0xE880 RDF collection blank node (...) forbidden in TriG"]
      else
        []
      end

    dcat_err =
      if String.contains?(String.downcase(no_comments_or_strings), "www.w3.org/ns/dcat") or
           Regex.match?(~r/\bdcat:/i, no_comments_or_strings) do
        ["0xE301 DCAT namespace or prefix disallowed in TriG"]
      else
        []
      end

    http_iris =
      Regex.scan(~r/<(https?:\/\/[^>\s]+)>/i, no_comments_or_strings)
      |> Enum.map(fn [_, iri] -> iri end)

    priv_http_err =
      http_iris
      |> Enum.reject(&allowed_public_http_iri?/1)
      |> Enum.map(fn iri -> "0xE301 private HTTP IRI forbidden: <#{iri}>" end)

    required_graphs = [
      {"G_TBOX", "<urn:oid:1.3.6.1.4.1.0.20.41.10>"},
      {"G_CHARTER", "<urn:oid:1.3.6.1.4.1.0.20.41.11>"},
      {"G_TELEMETRY", "<urn:oid:1.3.6.1.4.1.0.20.41.12>"},
      {"G_DESIGN", "<urn:oid:1.3.6.1.4.1.0.20.41.13>"},
      {"G_VERDICT", "<urn:oid:1.3.6.1.4.1.0.20.41.14>"}
    ]

    graph_err =
      Enum.flat_map(required_graphs, fn {label, iri} ->
        if Regex.match?(~r/\bGRAPH\s+#{Regex.escape(iri)}/, no_comments_or_strings) do
          []
        else
          ["0xE301 missing named graph #{label} (#{iri}) in TriG"]
        end
      end)

    bnode_err ++ collection_bnode_err ++ dcat_err ++ priv_http_err ++ graph_err
  end

  defp allowed_public_http_iri?(iri) do
    normalized = normalize_scheme_and_host(iri)
    Enum.any?(@allowed_public_http_prefixes, &String.starts_with?(normalized, &1))
  end

  defp normalize_scheme_and_host(iri) do
    case Regex.run(~r/^(https?:\/\/[^\/?#]+)(.*)$/i, iri) do
      [_, scheme_host, rest] -> String.downcase(scheme_host) <> rest
      _ -> iri
    end
  end

  defp strip_trig_iris(bin), do: Regex.replace(~r/<[^>]*>/, bin, "<>")

  # Preserves IRIs <...> while blanking out "..." string literals and #... comments
  # so syntax checks never misclassify literal text or comments.
  defp strip_trig_comments_and_strings(text), do: strip_trig(text, [])

  defp strip_trig(<<>>, acc), do: acc |> Enum.reverse() |> IO.iodata_to_binary()

  defp strip_trig("<" <> rest, acc) do
    {iri, after_iri} = take_until_gt(rest, ["<"])
    strip_trig(after_iri, [iri | acc])
  end

  defp strip_trig("\"" <> rest, acc) do
    after_str = skip_trig_string(rest)
    strip_trig(after_str, ["\"\"" | acc])
  end

  defp strip_trig("#" <> rest, acc) do
    after_comment = skip_to_eol(rest)
    strip_trig(after_comment, ["\n" | acc])
  end

  defp strip_trig(<<ch::utf8, rest::binary>>, acc) do
    strip_trig(rest, [<<ch::utf8>> | acc])
  end

  defp take_until_gt(<<>>, acc), do: {acc |> Enum.reverse() |> IO.iodata_to_binary(), <<>>}

  defp take_until_gt(">" <> rest, acc),
    do: {(acc |> Enum.reverse() |> IO.iodata_to_binary()) <> ">", rest}

  defp take_until_gt(<<ch::utf8, rest::binary>>, acc),
    do: take_until_gt(rest, [<<ch::utf8>> | acc])

  defp skip_trig_string(<<>>), do: <<>>
  defp skip_trig_string(<<"\\", _::utf8, rest::binary>>), do: skip_trig_string(rest)
  defp skip_trig_string("\"" <> rest), do: rest
  defp skip_trig_string(<<_::utf8, rest::binary>>), do: skip_trig_string(rest)

  defp skip_to_eol(<<>>), do: <<>>
  defp skip_to_eol("\n" <> rest), do: rest
  defp skip_to_eol(<<_::utf8, rest::binary>>), do: skip_to_eol(rest)

  # --- forbidden-token scan --------------------------------------------------------

  defp scan(text) do
    for {pattern, label} <- @forbidden, Regex.match?(pattern, text) do
      label
    end
  end

  # --- registry-parity scan (AST-stripped comments and @moduledoc/@doc) -------------

  defp scan_registry_parity(text) when is_binary(text) do
    case Code.string_to_quoted(text) do
      {:ok, ast} ->
        ast_no_docs =
          Macro.prewalk(ast, fn
            {:@, _, [{attr, _, _}]} when attr in [:moduledoc, :doc] -> nil
            other -> other
          end)

        {_ast, findings} =
          Macro.prewalk(ast_no_docs, [], fn
            n, acc when is_integer(n) ->
              case Map.fetch(@forbidden_registry_codes, n) do
                {:ok, label} -> {n, [label | acc]}
                :error -> {n, acc}
              end

            s, acc when is_binary(s) ->
              hits = Regex.scan(@forbidden_registry_regex, s) |> Enum.map(&hd/1)
              {s, hits ++ acc}

            a, acc when is_atom(a) ->
              hits =
                @forbidden_registry_regex
                |> Regex.scan(Atom.to_string(a))
                |> Enum.map(&hd/1)

              {a, hits ++ acc}

            other, acc ->
              {other, acc}
          end)

        findings |> Enum.uniq() |> Enum.sort()

      {:error, {meta, error, token}} ->
        line = Keyword.get(meta, :line, 0)
        ["parse_error(line=#{line}): #{inspect(error)} #{inspect(token)}"]
    end
  end

  # --- comment-and-string-aware TOML parser ----------------------------------------

  defp parse_toml(text) when is_binary(text) do
    try do
      {:ok, parse_doc(text, %{}, {:root, []}, MapSet.new())}
    rescue
      ArgumentError -> :error
    end
  end

  defp parse_doc(rest, root, ctx, seen) do
    rest = skip_ws_and_comments(rest)

    case rest do
      <<>> ->
        root

      "[[" <> after_open ->
        {path, after_hdr} = parse_header_path(after_open, "]]")
        after_eol = expect_eol_or_eof(after_hdr)

        if MapSet.member?(seen, path) do
          raise ArgumentError
        end

        root = append_array_table(root, path)
        parse_doc(after_eol, root, {:array_table, path}, seen)

      "[" <> after_open ->
        {path, after_hdr} = parse_header_path(after_open, "]")
        after_eol = expect_eol_or_eof(after_hdr)

        if MapSet.member?(seen, path) do
          raise ArgumentError
        end

        root = ensure_table_path(root, path)
        parse_doc(after_eol, root, {:table, path}, MapSet.put(seen, path))

      _ ->
        {key, after_key} = parse_key(rest)
        after_eq = after_key |> skip_horiz_ws() |> expect_char("=") |> skip_horiz_ws()
        {val, after_val} = parse_toml_value(after_eq)
        after_eol = expect_eol_or_eof(after_val)
        root = put_ctx_entry(root, ctx, key, val)
        parse_doc(after_eol, root, ctx, seen)
    end
  end

  defp skip_ws_and_comments(<<c, rest::binary>>) when c in [?\s, ?\t, ?\r, ?\n],
    do: skip_ws_and_comments(rest)

  defp skip_ws_and_comments("#" <> rest), do: rest |> skip_to_eol() |> skip_ws_and_comments()
  defp skip_ws_and_comments(rest), do: rest

  defp skip_horiz_ws(<<c, rest::binary>>) when c in [?\s, ?\t], do: skip_horiz_ws(rest)
  defp skip_horiz_ws(rest), do: rest

  defp expect_eol_or_eof(rest) do
    rest = skip_horiz_ws(rest)

    case rest do
      <<>> -> <<>>
      "\n" <> r -> r
      "\r\n" <> r -> r
      "#" <> r -> skip_to_eol(r)
      _ -> raise ArgumentError
    end
  end

  defp expect_char(<<c, rest::binary>>, <<c>>), do: rest
  defp expect_char(_, _), do: raise(ArgumentError)

  defp parse_header_path(rest, close_delim) do
    {segments, after_close} = parse_path_segments(rest, close_delim, [])
    if segments == [], do: raise(ArgumentError)
    {segments, after_close}
  end

  defp parse_path_segments(rest, close_delim, acc) do
    rest = skip_horiz_ws(rest)

    cond do
      String.starts_with?(rest, close_delim) ->
        len = byte_size(close_delim)
        <<_::binary-size(^len), tail::binary>> = rest
        {Enum.reverse(acc), tail}

      true ->
        {seg, after_seg} = parse_key(rest)
        after_seg = skip_horiz_ws(after_seg)

        cond do
          String.starts_with?(after_seg, ".") ->
            <<".", tail::binary>> = after_seg
            parse_path_segments(tail, close_delim, [seg | acc])

          String.starts_with?(after_seg, close_delim) ->
            len = byte_size(close_delim)
            <<_::binary-size(^len), tail::binary>> = after_seg
            {Enum.reverse([seg | acc]), tail}

          true ->
            raise ArgumentError
        end
    end
  end

  defp parse_key("\"" <> rest), do: parse_basic_string(rest, [])

  defp parse_key(rest) do
    {key, tail} = take_bare_key(rest, [])
    if key == "", do: raise(ArgumentError)
    {key, tail}
  end

  defp take_bare_key(<<c, rest::binary>>, acc)
       when c in ?A..?Z or c in ?a..?z or c in ?0..?9 or c in [?_, ?-] do
    take_bare_key(rest, [c | acc])
  end

  defp take_bare_key(rest, acc), do: {acc |> Enum.reverse() |> List.to_string(), rest}

  defp parse_toml_value("\"" <> rest), do: parse_basic_string(rest, [])
  defp parse_toml_value("'" <> rest), do: parse_literal_string(rest, [])
  defp parse_toml_value("[" <> rest), do: parse_array(rest, [])

  defp parse_toml_value(rest) do
    {token, tail} = take_scalar(rest, [])

    val =
      case token do
        "true" ->
          true

        "false" ->
          false

        _ ->
          cond do
            Regex.match?(~r/^-?\d+\z/, token) ->
              String.to_integer(token)

            Regex.match?(~r/^-?\d+\.\d+\z/, token) ->
              String.to_float(token)

            true ->
              raise ArgumentError
          end
      end

    {val, tail}
  end

  defp parse_basic_string(<<>>, _acc), do: raise(ArgumentError)
  defp parse_basic_string("\n" <> _, _acc), do: raise(ArgumentError)
  defp parse_basic_string("\r" <> _, _acc), do: raise(ArgumentError)

  defp parse_basic_string("\"" <> rest, acc) do
    {acc |> Enum.reverse() |> IO.iodata_to_binary(), rest}
  end

  defp parse_basic_string(<<"\\", esc::utf8, rest::binary>>, acc) do
    ch =
      case esc do
        ?" -> "\""
        ?\\ -> "\\"
        ?n -> "\n"
        ?r -> "\r"
        ?t -> "\t"
        ?b -> "\b"
        ?f -> "\f"
        _ -> raise ArgumentError
      end

    parse_basic_string(rest, [ch | acc])
  end

  defp parse_basic_string(<<ch::utf8, rest::binary>>, acc) do
    parse_basic_string(rest, [<<ch::utf8>> | acc])
  end

  defp parse_literal_string(<<>>, _acc), do: raise(ArgumentError)
  defp parse_literal_string("\n" <> _, _acc), do: raise(ArgumentError)

  defp parse_literal_string("'" <> rest, acc),
    do: {acc |> Enum.reverse() |> IO.iodata_to_binary(), rest}

  defp parse_literal_string(<<ch::utf8, rest::binary>>, acc),
    do: parse_literal_string(rest, [<<ch::utf8>> | acc])

  defp parse_array(rest, acc) do
    rest = skip_ws_and_comments(rest)

    case rest do
      "]" <> tail ->
        {Enum.reverse(acc), tail}

      <<>> ->
        raise ArgumentError

      _ ->
        {val, after_val} = parse_toml_value(rest)
        after_val = skip_ws_and_comments(after_val)

        case after_val do
          "," <> tail -> parse_array(tail, [val | acc])
          "]" <> tail -> {Enum.reverse([val | acc]), tail}
          _ -> raise ArgumentError
        end
    end
  end

  defp take_scalar(<<c, _::binary>> = rest, acc)
       when c in [?\s, ?\t, ?\r, ?\n, ?#, ?,, ?]],
       do: {acc |> Enum.reverse() |> List.to_string(), rest}

  defp take_scalar(<<>>, acc), do: {acc |> Enum.reverse() |> List.to_string(), <<>>}

  defp take_scalar(<<c, rest::binary>>, acc), do: take_scalar(rest, [c | acc])

  defp ensure_table_path(map, []), do: map

  defp ensure_table_path(map, [seg | rest]) do
    sub =
      case Map.get(map, seg) do
        nil -> %{}
        m when is_map(m) -> m
        _ -> raise ArgumentError
      end

    Map.put(map, seg, ensure_table_path(sub, rest))
  end

  defp append_array_table(map, [last]) do
    existing = Map.get(map, last, [])
    if not is_list(existing), do: raise(ArgumentError)
    Map.put(map, last, existing ++ [%{}])
  end

  defp append_array_table(map, [seg | rest]) do
    sub =
      case Map.get(map, seg) do
        nil -> %{}
        m when is_map(m) -> m
        _ -> raise ArgumentError
      end

    Map.put(map, seg, append_array_table(sub, rest))
  end

  defp put_ctx_entry(map, {:root, []}, key, val), do: Map.put(map, key, val)
  defp put_ctx_entry(map, {:table, path}, key, val), do: put_in_map_path(map, path, key, val)

  defp put_ctx_entry(map, {:array_table, path}, key, val),
    do: put_in_array_tail(map, path, key, val)

  defp put_in_map_path(map, [], key, val), do: Map.put(map, key, val)

  defp put_in_map_path(map, [seg | rest], key, val) do
    sub = Map.fetch!(map, seg)
    Map.put(map, seg, put_in_map_path(sub, rest, key, val))
  end

  defp put_in_array_tail(map, [last], key, val) do
    list = Map.fetch!(map, last)
    {head_items, [tail_map]} = Enum.split(list, length(list) - 1)
    Map.put(map, last, head_items ++ [Map.put(tail_map, key, val)])
  end

  defp put_in_array_tail(map, [seg | rest], key, val) do
    sub = Map.fetch!(map, seg)
    Map.put(map, seg, put_in_array_tail(sub, rest, key, val))
  end

  # --- flip Red Witness offset -----------------------------------------------------

  defp pin_offset(raw) do
    case :binary.match(raw, "sha512:") do
      {pos, _len} -> pos
      :nomatch -> raise "manifest carries no sha512: pin to flip"
    end
  end

  # --- output helpers --------------------------------------------------------------

  defp puts_result(label, ok_text, []), do: IO.puts("#{label}: #{ok_text}")
  defp puts_result(label, _ok_text, list), do: IO.puts("#{label}: #{Enum.join(list, "; ")}")

  defp puts_detected(label, []), do: IO.puts("#{label}: UNDETECTED")
  defp puts_detected(label, list), do: IO.puts("#{label}: DETECTED #{Enum.join(list, "; ")}")
end

{:ok, _apps} = Application.ensure_all_started(:crypto)
System.halt(HookCourtStatic.main(System.argv()))
