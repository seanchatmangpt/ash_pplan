defmodule AshPPlan.Loop0xAuto do
  @moduledoc """
  `LOOP-0xAUTO` v26.12.19 transition guard and SHA-512 hash-chain verifier.

  Pure Elixir + `:crypto` (zero external dependencies). Enforces:
  - Legal closed-loop state transitions (`legal_transition?/2`)
  - Single-writer WIP ceiling (`wip_ceiling/0 == 1`)
  - Bounded `replan_depth` (`k_max/0 == 8`, overrideable via `:max_replan_depth`)
  - Monotonic non-decreasing `epoch`
  - Constant-time digest comparison via `:crypto.hash_equals/2`
  - Typed `{:error, atom()}` refusals with catch-all `:invalid_input`
  """

  @version "v26.12.19"
  @wip_ceiling 1
  @default_k_max 8
  @sha512_prefix "sha512:"
  @zero_sha512_digest @sha512_prefix <> String.duplicate("0", 128)
  @genesis_digest @sha512_prefix <>
                    (:crypto.hash(:sha512, "ash_pplan:loop_0xauto:v26.12.19:genesis")
                     |> Base.encode16(case: :lower))
  @valid_opt_keys [:genesis_digest, :max_replan_depth]

  @legal_transitions %{
    sense: [:ingest, :refused],
    ingest: [:validate, :rollback, :refused],
    validate: [:mutate, :rollback, :refused],
    mutate: [:verify, :rollback, :refused],
    verify: [:commit, :rollback, :mutate, :refused],
    commit: [:sense],
    rollback: [:sense],
    refused: [:sense]
  }

  @type state ::
          :sense
          | :ingest
          | :validate
          | :mutate
          | :verify
          | :commit
          | :rollback
          | :refused

  @type refusal ::
          :broken_chain
          | :digest_mismatch
          | :empty_chain
          | :epoch_regression
          | :illegal_transition
          | :invalid_input
          | :replan_depth_exceeded
          | :wip_ceiling_exceeded

  @type verify_summary :: %{
          version: String.t(),
          length: pos_integer(),
          head_digest: String.t(),
          last_epoch: non_neg_integer(),
          wip_ceiling: pos_integer()
        }

  @doc "Returns the `LOOP-0xAUTO` protocol version."
  @spec version() :: String.t()
  def version, do: @version

  @doc "Returns the hard WIP ceiling (`1`)."
  @spec wip_ceiling() :: pos_integer()
  def wip_ceiling, do: @wip_ceiling

  @doc "Returns the default maximum `replan_depth` (`8`, per RFC-LOOP-0XAUTO-0001)."
  @spec k_max() :: pos_integer()
  def k_max, do: @default_k_max

  @doc "Returns the default 128-hex-char SHA-512 genesis `prev_digest`."
  @spec genesis_digest() :: String.t()
  def genesis_digest, do: @genesis_digest

  @doc """
  Returns `true` if `from -> to` is an admitted `LOOP-0xAUTO` state transition,
  otherwise `false`. Non-atom inputs safely return `false`.
  """
  @spec legal_transition?(term(), term()) :: boolean()
  def legal_transition?(from, to) when is_atom(from) and is_atom(to) do
    case Map.fetch(@legal_transitions, from) do
      {:ok, allowed} -> to in allowed
      :error -> false
    end
  end

  def legal_transition?(_from, _to), do: false

  @doc """
  Returns `true` if `s` is an ABI v2 `sha512:<128 lowercase hex>` digest (non-zero),
  otherwise `false`.
  """
  @spec valid_sha512_hex?(term()) :: boolean()
  def valid_sha512_hex?(<<@sha512_prefix, hex::binary-size(128)>> = s) do
    Regex.match?(~r/\A[0-9a-f]{128}\z/, hex) and s != @zero_sha512_digest
  end

  def valid_sha512_hex?(_), do: false

  @doc """
  Computes the deterministic lowercase hex SHA-512 digest for a transition entry
  chained onto `prev_digest`. Any existing `:digest` / `"digest"` key in `entry`
  is excluded so sealed entries round-trip cleanly.
  """
  @spec compute_digest(term(), term()) :: {:ok, String.t()} | {:error, :invalid_input}
  def compute_digest(entry, prev_digest) when is_map(entry) and not is_struct(entry) do
    if valid_sha512_hex?(prev_digest) and
         not (Map.has_key?(entry, :digest) and Map.has_key?(entry, "digest")) do
      canonical_fields =
        entry
        |> Map.drop([:digest, "digest"])
        |> Enum.sort()

      bytes = :erlang.term_to_binary([@version, prev_digest | canonical_fields], [:deterministic])
      digest = @sha512_prefix <> (:crypto.hash(:sha512, bytes) |> Base.encode16(case: :lower))
      {:ok, digest}
    else
      {:error, :invalid_input}
    end
  end

  def compute_digest(_entry, _prev_digest), do: {:error, :invalid_input}

  @doc """
  Verifies a `LOOP-0xAUTO` transition chain from genesis (or `:genesis_digest`).

  Each entry must be a map containing:
  - `:from` (atom)
  - `:to` (atom)
  - `:wip` (non-negative integer, must be `<= wip_ceiling/0`)
  - `:replan_depth` (non-negative integer, must be `<= :max_replan_depth`, default `8`)
  - `:epoch` (non-negative integer, monotonically non-decreasing)
  - `:prev_digest` (binary, must match previous `:digest` in constant time)
  - `:digest` (binary, must match `compute_digest(entry, prev_digest)` in constant time)

  Returns `{:ok, summary}` or `{:error, refusal()}`.
  """
  @spec verify_chain(term(), term()) :: {:ok, verify_summary()} | {:error, refusal()}
  def verify_chain(entries, opts \\ [])

  def verify_chain(entries, opts) when is_list(entries) and (is_list(opts) or is_map(opts)) do
    with {:ok, opts_map} <- normalize_opts(opts),
         {:ok, genesis} <- fetch_genesis(opts_map),
         {:ok, max_replan_depth} <- fetch_max_replan_depth(opts_map) do
      case entries do
        [] -> {:error, :empty_chain}
        _ -> do_verify_chain(entries, genesis, nil, 0, max_replan_depth)
      end
    end
  end

  def verify_chain(_entries, _opts), do: {:error, :invalid_input}

  defp do_verify_chain([], head_digest, last_epoch, count, _max_replan_depth) do
    {:ok,
     %{
       version: @version,
       length: count,
       head_digest: head_digest,
       last_epoch: last_epoch,
       wip_ceiling: @wip_ceiling
     }}
  end

  defp do_verify_chain([entry | rest], expected_prev, last_epoch, count, max_replan_depth) do
    with {:ok, fields} <- validate_entry(entry),
         :ok <- check_transition(fields.from, fields.to),
         :ok <- check_wip(fields.wip),
         :ok <- check_replan_depth(fields.replan_depth, max_replan_depth),
         :ok <- check_epoch(fields.epoch, last_epoch),
         :ok <- check_prev_digest(fields.prev_digest, expected_prev),
         :ok <- check_digest(entry, fields.prev_digest, fields.digest) do
      do_verify_chain(rest, fields.digest, fields.epoch, count + 1, max_replan_depth)
    end
  end

  defp validate_entry(
         %{
           from: from,
           to: to,
           wip: wip,
           replan_depth: replan_depth,
           epoch: epoch,
           prev_digest: prev_digest,
           digest: digest
         } = entry
       )
       when not is_struct(entry) and
              is_atom(from) and is_atom(to) and
              is_integer(wip) and wip >= 0 and
              is_integer(replan_depth) and replan_depth >= 0 and
              is_integer(epoch) and epoch >= 0 do
    if valid_sha512_hex?(prev_digest) and valid_sha512_hex?(digest) and
         not Map.has_key?(entry, "digest") do
      {:ok,
       %{
         from: from,
         to: to,
         wip: wip,
         replan_depth: replan_depth,
         epoch: epoch,
         prev_digest: prev_digest,
         digest: digest
       }}
    else
      {:error, :invalid_input}
    end
  end

  defp validate_entry(_entry), do: {:error, :invalid_input}

  defp check_transition(from, to) do
    if legal_transition?(from, to), do: :ok, else: {:error, :illegal_transition}
  end

  defp check_wip(wip) when wip <= @wip_ceiling, do: :ok
  defp check_wip(_wip), do: {:error, :wip_ceiling_exceeded}

  defp check_replan_depth(depth, max_depth) when depth <= max_depth, do: :ok
  defp check_replan_depth(_depth, _max_depth), do: {:error, :replan_depth_exceeded}

  defp check_epoch(_epoch, nil), do: :ok
  defp check_epoch(epoch, last_epoch) when epoch >= last_epoch, do: :ok
  defp check_epoch(_epoch, _last_epoch), do: {:error, :epoch_regression}

  defp check_prev_digest(actual, expected) do
    if secure_equal?(actual, expected), do: :ok, else: {:error, :broken_chain}
  end

  defp check_digest(entry, prev_digest, actual_digest) do
    with {:ok, expected_digest} <- compute_digest(entry, prev_digest) do
      if secure_equal?(actual_digest, expected_digest) do
        :ok
      else
        {:error, :digest_mismatch}
      end
    end
  end

  defp secure_equal?(a, b) when is_binary(a) and is_binary(b) do
    byte_size(a) == byte_size(b) and :crypto.hash_equals(a, b)
  end

  defp normalize_opts(opts) when is_map(opts) and not is_struct(opts) do
    if Enum.all?(Map.keys(opts), &(&1 in @valid_opt_keys)) do
      {:ok, opts}
    else
      {:error, :invalid_input}
    end
  end

  defp normalize_opts(opts) when is_list(opts) do
    if Keyword.keyword?(opts) do
      keys = Keyword.keys(opts)

      if length(Enum.uniq(keys)) == length(keys) and
           Enum.all?(keys, &(&1 in @valid_opt_keys)) do
        {:ok, Map.new(opts)}
      else
        {:error, :invalid_input}
      end
    else
      {:error, :invalid_input}
    end
  end

  defp normalize_opts(_opts), do: {:error, :invalid_input}

  defp fetch_genesis(opts_map) do
    digest = Map.get(opts_map, :genesis_digest, @genesis_digest)

    if valid_sha512_hex?(digest) do
      {:ok, digest}
    else
      {:error, :invalid_input}
    end
  end

  defp fetch_max_replan_depth(opts_map) do
    case Map.get(opts_map, :max_replan_depth, @default_k_max) do
      max when is_integer(max) and max >= 0 -> {:ok, max}
      _ -> {:error, :invalid_input}
    end
  end
end
