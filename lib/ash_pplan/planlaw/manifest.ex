defmodule AshPPlan.Planlaw.Manifest do
  @moduledoc """
  Pure-Elixir TOML parser and fail-closed seal verifier for
  `priv/manifests/planlaw_integration.toml` and `priv/wasm/planlaw_wasm.wasm`.

  Enforces:
  - `0xE811`: any drift, missing seal, tampered manifest/WASM/ontology bytes, or
    non-`SHA-512-CHAIN-PHASE0` / `ga_eligible != false` posture.
  - `0xE812`: unconverged or non-passing IFR verdict (`ifr_converged != true` or
    `ifr_engine_verdict != "earl:passed"`).
  - `0xE882`: invalid or mismatched 86-char unpadded Base64url `ni:///sha-512;` URI.

  100% pure Elixir (`FMAM_POPCORN=1` compatible, zero `:toml` dependency, zero
  JSON on the internal seam, zero ambient wall clock).
  """

  alias AshPPlan.Planlaw
  alias AshPPlan.Planlaw.Codec

  @expected_receipt_phase "SHA-512-CHAIN-PHASE0"
  @expected_profile_oid "urn:oid:1.3.6.1.4.1.0.20.2"
  @expected_canonicalization "SHA-512-FILE"
  @expected_standing_target "PARTIAL_ALIVE"
  @max_wasm_bytes 524_288
  @max_initial_pages 192

  @doc "Default path to `priv/manifests/planlaw_integration.toml`."
  @spec default_manifest_path() :: String.t()
  def default_manifest_path do
    repo_path = Path.expand("../../../priv/manifests/planlaw_integration.toml", __DIR__)

    if File.regular?(repo_path) do
      repo_path
    else
      case :code.priv_dir(:ash_pplan) do
        {:error, _} -> repo_path
        priv_dir -> Path.join([List.to_string(priv_dir), "manifests", "planlaw_integration.toml"])
      end
    end
  end

  @doc "Parse a pure-Elixir subset of TOML (tables, nested tables, strings, ints, bools, arrays)."
  @spec parse_toml(String.t()) :: {:ok, map()} | {:error, Codec.g_hex_refusal()}
  def parse_toml(content) when is_binary(content) do
    with {:ok, lines} <- join_multiline_arrays(String.split(content, ~r/\r?\n/)),
         {:ok, parsed} <- parse_lines(lines, [], %{}) do
      {:ok, parsed}
    end
  end

  def parse_toml(_), do: Codec.refuse(0xE811, %{reason: :manifest_not_binary})

  @doc "Load and parse `priv/manifests/planlaw_integration.toml`."
  @spec load(keyword()) :: {:ok, map()} | {:error, Codec.g_hex_refusal()}
  def load(opts \\ []) when is_list(opts) do
    path = Keyword.get(opts, :manifest_path, default_manifest_path())

    case File.read(path) do
      {:ok, content} ->
        parse_toml(content)

      {:error, reason} ->
        Codec.refuse(0xE811, %{reason: :manifest_unreadable, path: path, detail: reason})
    end
  end

  @doc """
  Parse and seal-check `priv/manifests/planlaw_integration.toml` and verify
  `priv/wasm/planlaw_wasm.wasm` (`0xE811` on drift/tamper, `0xE812` on unconverged
  IFR, `0xE882` on malformed/mismatched `ni:///sha-512;`).
  """
  @spec verify(keyword()) :: {:ok, map()} | {:error, Codec.g_hex_refusal()}
  def verify(opts \\ []) when is_list(opts) do
    manifest_path = Keyword.get(opts, :manifest_path, default_manifest_path())
    root_dir = Keyword.get_lazy(opts, :root_dir, fn -> infer_root_dir(manifest_path) end)
    verify_files? = Keyword.get(opts, :verify_files, true)
    expected_wasm_ni = Keyword.get(opts, :expected_ni_sha512, Planlaw.default_ni_sha512())

    with {:ok, manifest} <- load(manifest_path: manifest_path),
         {:ok, seal} <- fetch_seal(manifest),
         :ok <- verify_seal_policy(seal),
         :ok <- verify_wafer_bounds(manifest),
         :ok <- verify_ifr_converged(seal),
         :ok <- verify_ni_uris(seal, manifest),
         :ok <- verify_pinned_wasm_ni(seal["wasm_artifact_sha512"], expected_wasm_ni, opts),
         {:ok, wasm_meta} <-
           maybe_verify_disk_files(seal, manifest, root_dir, verify_files?, opts) do
      {:ok,
       %{
         manifest_path: manifest_path,
         manifest: manifest,
         projection_seal: seal,
         wasm_meta: wasm_meta
       }}
    end
  end

  @doc "Verify a WASM file path against an 86-char `ni:///sha-512;` pin (`0xE882` / `0xE811`)."
  @spec verify_wasm_ni(String.t(), String.t(), keyword()) ::
          {:ok, Planlaw.ni_artifact_meta()} | {:error, Codec.g_hex_refusal()}
  def verify_wasm_ni(wasm_path, expected_ni, opts \\ [])
      when is_binary(wasm_path) and is_binary(expected_ni) and is_list(opts) do
    if Planlaw.valid_ni_sha512?(expected_ni) do
      tamper_code = Keyword.get(opts, :tamper_code, :"0xE811")

      Planlaw.verify_ni_artifact(
        Keyword.merge(opts,
          wasm_path: wasm_path,
          expected_ni_sha512: expected_ni,
          tamper_code: tamper_code
        )
      )
    else
      Codec.refuse(0xE882, %{reason: :invalid_ni_sha512, expected: expected_ni})
    end
  end

  # -- Seal validation --------------------------------------------------------

  defp fetch_seal(%{"projection_seal" => seal}) when is_map(seal), do: {:ok, seal}
  defp fetch_seal(_), do: Codec.refuse(0xE811, %{reason: :missing_projection_seal})

  defp verify_seal_policy(seal) do
    cond do
      Map.get(seal, "receipt_phase") != @expected_receipt_phase ->
        Codec.refuse(0xE811, %{
          reason: :invalid_receipt_phase,
          receipt_phase: seal["receipt_phase"]
        })

      Map.get(seal, "ga_eligible") != false ->
        Codec.refuse(0xE811, %{reason: :ga_eligible_must_be_false})

      Map.get(seal, "dcat_enabled") != false ->
        Codec.refuse(0xE811, %{reason: :dcat_must_be_false})

      Map.get(seal, "blank_nodes") != 0 ->
        Codec.refuse(0xE880, %{reason: :blank_nodes_nonzero, blank_nodes: seal["blank_nodes"]})

      Map.get(seal, "crypto_profile_oid") != @expected_profile_oid ->
        Codec.refuse(0xE824, %{
          reason: :crypto_profile_mismatch,
          profile: seal["crypto_profile_oid"]
        })

      Map.get(seal, "canonicalization") != @expected_canonicalization ->
        Codec.refuse(0xE811, %{reason: :invalid_canonicalization})

      Map.has_key?(seal, "standing_target") and
          Map.get(seal, "standing_target") != @expected_standing_target ->
        Codec.refuse(0xE811, %{
          reason: :invalid_standing_target,
          standing_target: seal["standing_target"]
        })

      true ->
        :ok
    end
  end

  defp verify_wafer_bounds(manifest) do
    wafer = Map.get(manifest, "wasm_wafer", %{})
    max_bytes = Map.get(wafer, "max_bytes")
    measured_pages = Map.get(wafer, "measured_initial_pages")
    max_pages = Map.get(wafer, "max_initial_pages")

    cond do
      not is_nil(max_bytes) and (not is_integer(max_bytes) or max_bytes > @max_wasm_bytes) ->
        Codec.refuse(0xE811, %{reason: :max_bytes_exceeds_v26_12_18_bound, max_bytes: max_bytes})

      Map.has_key?(wafer, "hot_path_worker_recycle") and
          Map.get(wafer, "hot_path_worker_recycle") != false ->
        Codec.refuse(0xE811, %{reason: :hot_path_worker_recycle_must_be_false})

      Map.has_key?(wafer, "precompile_shared_wasm_module") and
          Map.get(wafer, "precompile_shared_wasm_module") != true ->
        Codec.refuse(0xE811, %{reason: :precompile_shared_wasm_module_must_be_true})

      Map.has_key?(wafer, "wasm_soak_max_page_growth") and
          Map.get(wafer, "wasm_soak_max_page_growth") != 0 ->
        Codec.refuse(0xE811, %{reason: :wasm_soak_max_page_growth_must_be_zero})

      not is_nil(max_pages) and (not is_integer(max_pages) or max_pages > @max_initial_pages) ->
        Codec.refuse(0xE811, %{reason: :max_initial_pages_exceeded, max_initial_pages: max_pages})

      not is_nil(measured_pages) and not is_nil(max_pages) and measured_pages > max_pages ->
        Codec.refuse(0xE811, %{
          reason: :measured_initial_pages_exceeds_bound,
          measured_initial_pages: measured_pages,
          max_initial_pages: max_pages
        })

      true ->
        :ok
    end
  end

  defp verify_ifr_converged(seal) do
    converged? = Map.get(seal, "ifr_converged") == true
    verdict = Map.get(seal, "ifr_engine_verdict")
    engines = Map.get(seal, "ifr_engines", [])

    if converged? and verdict == "earl:passed" and is_list(engines) and engines != [] do
      :ok
    else
      Codec.refuse(0xE812, %{
        reason: :unconverged_ifr,
        ifr_converged: seal["ifr_converged"],
        ifr_engine_verdict: verdict
      })
    end
  end

  defp verify_ni_uris(seal, manifest) do
    uri_keys = ["wasm_artifact_sha512", "source_graph_sha512", "root_ontology_sha512"]

    with :ok <- check_all_ni_uris(seal, uri_keys) do
      wafer_ni = get_in(manifest, ["wasm_wafer", "sha512_ni"])

      if is_nil(wafer_ni) or wafer_ni == seal["wasm_artifact_sha512"] do
        :ok
      else
        Codec.refuse(0xE811, %{reason: :wafer_manifest_pin_drift})
      end
    end
  end

  defp check_all_ni_uris(seal, keys) do
    Enum.reduce_while(keys, :ok, fn key, :ok ->
      val = Map.get(seal, key)

      if Planlaw.valid_ni_sha512?(val) do
        {:cont, :ok}
      else
        {:halt, Codec.refuse(0xE882, %{reason: :invalid_ni_sha512, key: key, value: val})}
      end
    end)
  end

  defp verify_pinned_wasm_ni(manifest_ni, expected_wasm_ni, opts) do
    if Keyword.get(opts, :allow_unpinned_manifest, false) do
      :ok
    else
      if manifest_ni == expected_wasm_ni do
        :ok
      else
        Codec.refuse(0xE811, %{
          reason: :wasm_pin_drift,
          manifest_ni: manifest_ni,
          expected_ni: expected_wasm_ni
        })
      end
    end
  end

  defp maybe_verify_disk_files(_seal, _manifest, _root_dir, false, _opts), do: {:ok, nil}

  defp maybe_verify_disk_files(seal, manifest, root_dir, true, opts) do
    wasm_rel = Map.get(seal, "wasm_artifact_path", "priv/wasm/planlaw_wasm.wasm")
    wasm_path = Keyword.get(opts, :wasm_path, Path.expand(wasm_rel, root_dir))
    expected_bytes = Map.get(seal, "wasm_artifact_bytes")
    max_bytes = get_in(manifest, ["wasm_wafer", "max_bytes"]) || Planlaw.max_wasm_bytes()

    with {:ok, wasm_meta} <-
           verify_wasm_ni(wasm_path, seal["wasm_artifact_sha512"],
             max_bytes: max_bytes,
             tamper_code: :"0xE811"
           ),
         :ok <- check_expected_byte_size(wasm_meta.byte_size, expected_bytes),
         :ok <-
           verify_sealed_disk_file(
             root_dir,
             seal["source_graph_path"],
             seal["source_graph_sha512"]
           ),
         :ok <-
           verify_sealed_disk_file(
             root_dir,
             seal["root_ontology_path"],
             seal["root_ontology_sha512"]
           ) do
      {:ok, wasm_meta}
    end
  end

  defp check_expected_byte_size(_actual, nil), do: :ok
  defp check_expected_byte_size(actual, actual), do: :ok

  defp check_expected_byte_size(actual, expected) do
    Codec.refuse(0xE811, %{reason: :wasm_size_drift, expected: expected, actual: actual})
  end

  defp verify_sealed_disk_file(_root_dir, nil, _expected_ni),
    do: Codec.refuse(0xE811, %{reason: :sealed_file_path_missing})

  defp verify_sealed_disk_file(root_dir, rel_path, expected_ni) when is_binary(rel_path) do
    with :ok <- ensure_relative_contained(root_dir, rel_path),
         abs_path = Path.expand(rel_path, root_dir),
         {:ok, %File.Stat{type: :regular}} <- File.lstat(abs_path),
         {:ok, bytes} <- File.read(abs_path) do
      actual_ni = Planlaw.compute_ni_sha512(bytes)

      if actual_ni == expected_ni do
        :ok
      else
        Codec.refuse(0xE811, %{
          reason: :sealed_file_drift,
          path: rel_path,
          expected: expected_ni,
          actual: actual_ni
        })
      end
    else
      {:ok, %File.Stat{type: other}} ->
        Codec.refuse(0xE811, %{reason: :sealed_file_not_regular, path: rel_path, type: other})

      {:error, %{} = refusal} ->
        {:error, refusal}

      {:error, reason} ->
        Codec.refuse(0xE811, %{reason: :sealed_file_missing, path: rel_path, detail: reason})
    end
  end

  defp ensure_relative_contained(root_dir, rel_path) do
    expanded_root = Path.expand(root_dir)
    expanded_path = Path.expand(rel_path, expanded_root)

    prefix =
      if String.ends_with?(expanded_root, "/"), do: expanded_root, else: expanded_root <> "/"

    cond do
      Path.type(rel_path) != :relative ->
        Codec.refuse(0xE811, %{reason: :sealed_file_path_not_relative, path: rel_path})

      not String.starts_with?(expanded_path, prefix) ->
        Codec.refuse(0xE811, %{reason: :sealed_file_path_traversal, path: rel_path})

      true ->
        :ok
    end
  end

  defp infer_root_dir(manifest_path) do
    abs = Path.expand(manifest_path)
    dir = Path.dirname(abs)

    candidates = [
      if(Path.basename(dir) == "manifests" and Path.basename(Path.dirname(dir)) == "priv",
        do: dir |> Path.dirname() |> Path.dirname(),
        else: nil
      ),
      File.cwd!(),
      Path.expand("../../..", __DIR__)
    ]

    Enum.find(candidates, File.cwd!(), fn
      nil -> false
      c -> File.regular?(Path.join(c, "ontology.ttl"))
    end)
  end

  # -- Pure-Elixir TOML parser ------------------------------------------------

  defp join_multiline_arrays(raw_lines) do
    Enum.reduce_while(raw_lines, {:ok, {[], nil}}, fn raw, {:ok, {acc, buf}} ->
      stripped = strip_comment(raw) |> String.trim()

      case buf do
        nil ->
          cond do
            stripped == "" ->
              {:cont, {:ok, {acc, nil}}}

            opens_unclosed_array?(stripped) ->
              {:cont, {:ok, {acc, stripped}}}

            true ->
              {:cont, {:ok, {[stripped | acc], nil}}}
          end

        pending ->
          joined = pending <> " " <> stripped

          if bracket_depth(joined) <= 0 do
            {:cont, {:ok, {[joined | acc], nil}}}
          else
            {:cont, {:ok, {acc, joined}}}
          end
      end
    end)
    |> case do
      {:ok, {acc, nil}} -> {:ok, Enum.reverse(acc)}
      {:ok, {_acc, _pending}} -> Codec.refuse(0xE811, %{reason: :toml_unclosed_array})
      {:error, _} = err -> err
    end
  end

  defp opens_unclosed_array?(line) do
    String.contains?(line, "=") and bracket_depth(line) > 0
  end

  defp bracket_depth(str) do
    str
    |> String.graphemes()
    |> Enum.reduce({0, false, false}, fn
      "\\", {d, true, _esc} -> {d, true, true}
      _ch, {d, true, true} -> {d, true, false}
      "\"", {d, in_str, false} -> {d, not in_str, false}
      "[", {d, false, false} -> {d + 1, false, false}
      "]", {d, false, false} -> {d - 1, false, false}
      _ch, acc -> acc
    end)
    |> elem(0)
  end

  defp parse_lines([], _section, acc), do: {:ok, acc}

  defp parse_lines([line | rest], section, acc) do
    cond do
      String.starts_with?(line, "[") and String.ends_with?(line, "]") ->
        inner = line |> String.slice(1..-2//1) |> String.trim()
        next_section = split_dotted_key(inner)

        with {:ok, next_acc} <- ensure_section(acc, next_section) do
          parse_lines(rest, next_section, next_acc)
        end

      true ->
        case split_kv(line) do
          {:ok, key_raw, val_raw} ->
            with {:ok, key} <- parse_key(key_raw),
                 {:ok, val} <- parse_value(val_raw),
                 {:ok, updated} <- put_in_path(acc, section ++ [key], val) do
              parse_lines(rest, section, updated)
            end

          :error ->
            Codec.refuse(0xE811, %{reason: :toml_syntax_error, line: line})
        end
    end
  end

  defp ensure_section(map, []) when is_map(map), do: {:ok, map}

  defp ensure_section(map, [head | tail]) when is_map(map) do
    case Map.get(map, head, %{}) do
      child when is_map(child) ->
        with {:ok, updated_child} <- ensure_section(child, tail) do
          {:ok, Map.put(map, head, updated_child)}
        end

      _non_map ->
        Codec.refuse(0xE811, %{reason: :toml_section_conflict, key: head})
    end
  end

  defp put_in_path(map, [key], val) when is_map(map) do
    if Map.has_key?(map, key) do
      Codec.refuse(0xE811, %{reason: :toml_duplicate_key, key: key})
    else
      {:ok, Map.put(map, key, val)}
    end
  end

  defp put_in_path(map, [head | tail], val) when is_map(map) do
    case Map.get(map, head, %{}) do
      child when is_map(child) ->
        with {:ok, updated_child} <- put_in_path(child, tail, val) do
          {:ok, Map.put(map, head, updated_child)}
        end

      _non_map ->
        Codec.refuse(0xE811, %{reason: :toml_section_conflict, key: head})
    end
  end

  defp split_dotted_key(inner) do
    inner
    |> String.split(".")
    |> Enum.map(&String.trim/1)
    |> Enum.map(&unquote_if_quoted/1)
  end

  defp unquote_if_quoted("\"" <> rest) do
    if String.ends_with?(rest, "\""), do: String.slice(rest, 0..-2//1), else: rest
  end

  defp unquote_if_quoted(other), do: other

  defp split_kv(line) do
    case find_equals(line, 0, false, false) do
      {:ok, idx} ->
        k = line |> binary_part(0, idx) |> String.trim()
        v = line |> binary_part(idx + 1, byte_size(line) - idx - 1) |> String.trim()
        {:ok, k, v}

      :error ->
        :error
    end
  end

  defp find_equals(<<>>, _idx, _in_str, _esc), do: :error

  defp find_equals(<<"\\", _::8, rest::binary>>, idx, true, _esc),
    do: find_equals(rest, idx + 2, true, false)

  defp find_equals(<<"\"", rest::binary>>, idx, in_str, false),
    do: find_equals(rest, idx + 1, not in_str, false)

  defp find_equals(<<"=", _rest::binary>>, idx, false, false), do: {:ok, idx}

  defp find_equals(<<_::8, rest::binary>>, idx, in_str, _esc),
    do: find_equals(rest, idx + 1, in_str, false)

  defp parse_key("\"" <> _ = raw), do: parse_string(raw)

  defp parse_key(raw) do
    if Regex.match?(~r/\A[A-Za-z0-9_-]+\z/, raw) do
      {:ok, raw}
    else
      Codec.refuse(0xE811, %{reason: :toml_invalid_key, key: raw})
    end
  end

  defp parse_value("true"), do: {:ok, true}
  defp parse_value("false"), do: {:ok, false}

  defp parse_value("\"" <> _ = raw), do: parse_string(raw)

  defp parse_value("[" <> _ = raw) do
    if String.ends_with?(raw, "]") do
      inner = raw |> String.slice(1..-2//1) |> String.trim()

      if inner == "" do
        {:ok, []}
      else
        inner
        |> split_array_items()
        |> Enum.reject(&(&1 == ""))
        |> Enum.reduce_while({:ok, []}, fn item, {:ok, acc} ->
          case parse_value(item) do
            {:ok, v} -> {:cont, {:ok, [v | acc]}}
            {:error, _} = err -> {:halt, err}
          end
        end)
        |> case do
          {:ok, list} -> {:ok, Enum.reverse(list)}
          err -> err
        end
      end
    else
      Codec.refuse(0xE811, %{reason: :toml_invalid_array, value: raw})
    end
  end

  defp parse_value(raw) do
    cleaned = String.replace(raw, "_", "")

    case Integer.parse(cleaned) do
      {n, ""} -> {:ok, n}
      _ -> Codec.refuse(0xE811, %{reason: :toml_invalid_value, value: raw})
    end
  end

  defp parse_string(<<"\"", rest::binary>>) do
    decode_toml_string(rest, [])
  end

  defp decode_toml_string(<<"\"", "">>, acc), do: {:ok, IO.iodata_to_binary(Enum.reverse(acc))}

  defp decode_toml_string(<<"\\\"", rest::binary>>, acc),
    do: decode_toml_string(rest, ["\"" | acc])

  defp decode_toml_string(<<"\\\\", rest::binary>>, acc),
    do: decode_toml_string(rest, ["\\" | acc])

  defp decode_toml_string(<<"\\n", rest::binary>>, acc),
    do: decode_toml_string(rest, ["\n" | acc])

  defp decode_toml_string(<<"\\t", rest::binary>>, acc),
    do: decode_toml_string(rest, ["\t" | acc])

  defp decode_toml_string(<<c::utf8, rest::binary>>, acc),
    do: decode_toml_string(rest, [<<c::utf8>> | acc])

  defp decode_toml_string(_, _acc), do: Codec.refuse(0xE811, %{reason: :toml_unclosed_string})

  defp split_array_items(inner) do
    {items, current, _in_str, _esc} =
      inner
      |> String.graphemes()
      |> Enum.reduce({[], [], false, false}, fn
        "\\", {items, cur, true, _esc} ->
          {items, ["\\" | cur], true, true}

        ch, {items, cur, true, true} ->
          {items, [ch | cur], true, false}

        "\"", {items, cur, in_str, false} ->
          {items, ["\"" | cur], not in_str, false}

        ",", {items, cur, false, false} ->
          {[cur |> Enum.reverse() |> IO.iodata_to_binary() |> String.trim() | items], [], false,
           false}

        ch, {items, cur, in_str, false} ->
          {items, [ch | cur], in_str, false}
      end)

    last = current |> Enum.reverse() |> IO.iodata_to_binary() |> String.trim()
    Enum.reverse([last | items])
  end

  defp strip_comment(line) do
    line
    |> String.graphemes()
    |> Enum.reduce_while({[], false, false}, fn
      "\\", {acc, true, _esc} -> {:cont, {["\\" | acc], true, true}}
      ch, {acc, true, true} -> {:cont, {[ch | acc], true, false}}
      "\"", {acc, in_str, false} -> {:cont, {["\"" | acc], not in_str, false}}
      "#", {acc, false, false} -> {:halt, {acc, false, false}}
      ch, {acc, in_str, false} -> {:cont, {[ch | acc], in_str, false}}
    end)
    |> elem(0)
    |> Enum.reverse()
    |> IO.iodata_to_binary()
  end
end
