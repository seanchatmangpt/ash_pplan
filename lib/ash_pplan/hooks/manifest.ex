defmodule AshPPlan.Hooks.Manifest do
  @moduledoc """
  Fail-closed seal verifier for the projected read-only manifest
  `priv/manifests/hook_dispatch.toml`.

  The manifest pins `priv/ontology/knowledge_hooks.ttl` and the root `ontology.ttl` by full
  128-hex lowercase `sha512:` digests. Any drift (one flipped bit in the manifest, in a pinned
  graph, or a missing/forbidden field) refuses with `{:error, 0xE811}`.

  Parsing reuses `AshPPlan.Planlaw.Manifest.parse_toml/1` (pure Elixir, zero TOML dependency).
  This module only verifies; it never writes a manifest or a `[projection_seal]`.
  """

  alias AshPPlan.Planlaw.Manifest, as: Toml

  @refusal 0xE811
  @hex128 ~r/\A[0-9a-f]{128}\z/

  @doc "Repository root used to resolve manifest-relative graph paths."
  @spec root() :: String.t()
  def root, do: Path.expand("../../..", __DIR__)

  @doc "Default path of the projected manifest."
  @spec default_path() :: String.t()
  def default_path, do: Path.join([root(), "priv", "manifests", "hook_dispatch.toml"])

  @doc "Lowercase 128-hex SHA-512 digest of `bin`."
  @spec sha512_hex(binary()) :: String.t()
  def sha512_hex(bin) when is_binary(bin),
    do: Base.encode16(:crypto.hash(:sha512, bin), case: :lower)

  @doc "Load and verify the manifest at `opts[:manifest_path]` (default `default_path/0`)."
  @spec verify(keyword()) :: {:ok, map()} | {:error, 0xE811}
  def verify(opts \\ []) when is_list(opts) do
    path = Keyword.get(opts, :manifest_path, default_path())

    case File.read(path) do
      {:ok, content} -> verify_content(content, opts)
      {:error, _} -> {:error, @refusal}
    end
  end

  @doc "Verify manifest `content` (TOML text) against the pinned graphs on disk."
  @spec verify_content(binary(), keyword()) :: {:ok, map()} | {:error, 0xE811}
  def verify_content(content, opts \\ []) when is_binary(content) and is_list(opts) do
    base = Keyword.get(opts, :root, root())

    with {:ok, parsed} <- parse(content),
         {:ok, seal} <- fetch_seal(parsed),
         :ok <- check_flags(seal),
         :ok <- check_pin(seal, "source_graph_path", "source_graph_sha512", base),
         :ok <- check_pin(seal, "root_ontology_path", "root_ontology_sha512", base),
         :ok <- check_orchestrator(parsed) do
      {:ok, parsed}
    end
  end

  defp parse(content) do
    case Toml.parse_toml(content) do
      {:ok, map} when is_map(map) -> {:ok, map}
      _ -> {:error, @refusal}
    end
  end

  defp fetch_seal(%{"projection_seal" => %{} = seal}), do: {:ok, seal}
  defp fetch_seal(_), do: {:error, @refusal}

  defp check_flags(seal) do
    if Map.get(seal, "generator") == "ggen" and
         Map.get(seal, "ifr_authority") == "graphlaw" and
         Map.get(seal, "dcat_enabled") == false and
         Map.get(seal, "read_only") == true and
         Map.get(seal, "drift_refusal") == "0xE811" do
      :ok
    else
      {:error, @refusal}
    end
  end

  defp check_pin(seal, path_key, digest_key, base) do
    with {:ok, path, hex} <- pin_fields(Map.get(seal, path_key), Map.get(seal, digest_key)),
         {:ok, bin} <- read_pin(base, path) do
      compare_pin(hex, bin)
    end
  end

  defp pin_fields(path, "sha512:" <> hex) when is_binary(path) do
    if Regex.match?(@hex128, hex) and safe_relative?(path),
      do: {:ok, path, hex},
      else: {:error, @refusal}
  end

  defp pin_fields(_, _), do: {:error, @refusal}

  # Fail-closed path containment: relative, no `..` segment, no empty/NUL path.
  defp safe_relative?(path) do
    path != "" and not String.contains?(path, <<0>>) and Path.type(path) == :relative and
      ".." not in Path.split(path)
  end

  # The resolved file must stay inside `base` and be a regular file. `File.lstat/1` does not
  # follow symlinks, so a symlinked pin (or a symlinked parent resolved by expansion) refuses.
  defp read_pin(base, path) do
    canon_base = Path.expand(base)
    full = Path.expand(path, canon_base)

    if String.starts_with?(full, canon_base <> "/") do
      read_contained(canon_base, full)
    else
      {:error, @refusal}
    end
  end

  defp read_contained(canon_base, full) do
    with :ok <- no_symlink_components(canon_base, full),
         {:ok, %File.Stat{type: :regular}} <- File.lstat(full) do
      read_regular(full)
    else
      :error -> {:error, @refusal}
      {:ok, %File.Stat{}} -> {:error, @refusal}
      {:error, _} -> {:error, @refusal}
    end
  end

  defp read_regular(full) do
    case File.read(full) do
      {:ok, bin} -> {:ok, bin}
      {:error, _} -> {:error, @refusal}
    end
  end

  defp no_symlink_components(canon_base, full) do
    rel = Path.relative_to(full, canon_base)

    rel
    |> Path.split()
    |> Enum.reduce_while(canon_base, fn seg, acc ->
      next = Path.join(acc, seg)

      case File.lstat(next) do
        {:ok, %File.Stat{type: :symlink}} -> {:halt, :symlink}
        {:ok, _} -> {:cont, next}
        {:error, _} -> {:halt, :missing}
      end
    end)
    |> case do
      :symlink -> :error
      :missing -> :error
      _ok -> :ok
    end
  end

  defp compare_pin(hex, bin) do
    actual = sha512_hex(bin)

    if byte_size(actual) == byte_size(hex) and :crypto.hash_equals(actual, hex),
      do: :ok,
      else: {:error, @refusal}
  end

  defp check_orchestrator(%{"orchestrator" => %{} = o}) do
    if Map.get(o, "ring1_owner") == "ash_pplan" and
         Map.get(o, "zero_ash_signals") == true and
         Map.get(o, "construct8_max_triples") == 8 and
         Map.get(o, "build_ceiling") == 1 do
      :ok
    else
      {:error, @refusal}
    end
  end

  defp check_orchestrator(_), do: {:error, @refusal}
end
