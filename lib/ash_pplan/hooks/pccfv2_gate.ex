defmodule AshPPlan.Hooks.PccfV2Gate do
  @moduledoc """
  768-byte `PccfV2` envelope gate with profile isolation: keeps `0x0014` (`CNSA2-NSS`)
  separate from `0x0015` (`EU-NATO-HYBRID`).

  Layout (64-byte aligned, 12 cache lines), mirroring the graphlaw `PccfV2` wire frame
  (`/Users/sac/graphlaw/src/pccf.rs`):

  - `0x000..0x200` (512 B) 8-rung SHA-512 ladder; rung `0` = `SHA-512(seed)`, rung `n` =
    `SHA-512(rung n-1)`
  - `0x200..0x2C0` (192 B) structured header region: `0x200..0x208` magic `PCCFV2\0\0`,
    `0x208..0x20A` version `2` (u16 LE), `0x20B` receipt profile `0x01`
    (`SHA-512-CHAIN-PHASE0`); `0x20C..0x280` zero — fields this Phase 0 sealer cannot
    honestly populate from `(seed, header)` (engine profile, refusal code, statutory flags,
    OID arc tail, calver ordinal, cron tzdb pin, Line 9 monetary bounds); `0x280..0x2C0`
    (64 B) the caller's deontic header, zero padded
  - `0x2C0..0x300` (64 B) integrity seal = `SHA-512(0x000..0x2C0)`

  `seal_phase0/2` builds `SHA-512-CHAIN-PHASE0` envelopes only (`ga_eligible = false`). It is
  not an HSM-custodied post-quantum seal. Verification here never alters a Ring 0 verdict.
  Arity-1 `verify/1` is the integrity-only check; the seed-bound form (`expected_seed_digest`)
  is the authenticity check that binds the envelope's seed material.

  Profiles: `0x0014` (`CNSA2-NSS`) never mixes with
  `0x0015` (`EU-NATO-HYBRID`). Under the NSS profile,
  stateless `SLH-DSA` is excluded (`0xE824`); any other excluded primitive refuses `0xE820`.
  """

  @envelope_bytes 768
  @ladder_bytes 512
  @header_bytes 192
  @deontic_bytes 64
  @seal_offset 0x2C0
  @refusal_seal 0xE607
  @magic "PCCFV2\0\0"
  @version 2
  @phase0_receipt_profile 0x01
  @profile_cnsa2_nss 0x0014
  @profile_eu_nato_hybrid 0x0015
  @cnsa2_excluded_slh_dsa "SLH-DSA"

  @nss_allowed ~w(ML-KEM-1024 ML-DSA-87 AES-256-GCM AES-256-GMAC SHA-384 SHA-512 HKDF-SHA-512 LMS XMSS)

  @doc """
  Build a Phase 0 envelope from `seed` and a deontic `header` (1 to 64 bytes; empty seed or empty header refuses `0xE607`; placed on the
  deontic line `0x280..0x2C0`, zero padded). Stamps the exact `PCCFV2\0\0` magic at
  `0x200..0x208` and the u16-LE version `2` at `0x208..0x20A` exactly as graphlaw's
  `seal_pccf_v2` does, stamps receipt profile `0x01` at `0x20B`, then seals `0x000..0x2C0`
  with `SHA-512`.
  """
  @spec seal_phase0(binary(), binary()) :: {:ok, binary()} | {:error, 0xE607}
  def seal_phase0(seed, header)
      when is_binary(seed) and byte_size(seed) > 0 and is_binary(header) and
             byte_size(header) > 0 and byte_size(header) <= @deontic_bytes do
    ladder = ladder(seed)
    body = ladder <> header_region(header)
    {:ok, body <> :crypto.hash(:sha512, body)}
  end

  def seal_phase0(_, _), do: {:error, @refusal_seal}

  @doc """
  Verify an envelope's size, header identity, ladder chain and integrity seal.

  Arity-1 (`expected_seed_digest` defaults to `nil`) is the documented integrity-only check:
  it requires the exact `PCCFV2\0\0` magic at `0x200..0x208` and the version `2` u16 LE at
  `0x208..0x20A` (either mismatch refuses `{:error, 0xE607}`, mirroring graphlaw's
  `BadMagic` / `BadVersion` registry mapping) and returns the 8 ladder rungs plus the raw
  `0x200..0x2C0` header region.

  Passing a SHA-512 `expected_seed_digest` (64 bytes) upgrades the check to authenticity: the
  envelope's ladder rung `0` — `SHA-512(seed)` as stamped by `seal_phase0/2` — must equal it.
  Any binding mismatch, including a malformed `expected_seed_digest`, refuses
  `{:error, :seed_digest_mismatch}` (module-local atom; no new registry code). Integrity
  failures refuse `0xE607` in both forms.
  """
  @spec verify(term()) ::
          {:ok, %{ladder: [binary()], header: binary()}} | {:error, 0xE607}
  @spec verify(term(), term()) ::
          {:ok, %{ladder: [binary()], header: binary()}}
          | {:error, 0xE607 | :seed_digest_mismatch}
  def verify(envelope, expected_seed_digest \\ nil)

  def verify(
        <<ladder::binary-size(@ladder_bytes), header::binary-size(@header_bytes),
          seal::binary-size(64)>> = envelope,
        nil
      )
      when byte_size(envelope) == @envelope_bytes do
    <<magic::binary-size(8), version::little-integer-size(16), _::binary>> = header

    if magic != @magic or version != @version do
      {:error, @refusal_seal}
    else
      body = binary_part(envelope, 0, @seal_offset)
      rungs = for <<r::binary-size(64) <- ladder>>, do: r

      if ct_eq?(:crypto.hash(:sha512, body), seal) and chained?(rungs) do
        {:ok, %{ladder: rungs, header: header}}
      else
        {:error, @refusal_seal}
      end
    end
  end

  def verify(_, nil), do: {:error, @refusal_seal}

  def verify(envelope, expected_seed_digest)
      when is_binary(expected_seed_digest) and byte_size(expected_seed_digest) == 64 do
    case verify(envelope, nil) do
      {:ok, verified} ->
        if ct_eq?(hd(verified.ladder), expected_seed_digest) do
          {:ok, verified}
        else
          {:error, :seed_digest_mismatch}
        end

      {:error, _} = refusal ->
        refusal
    end
  end

  def verify(_, _), do: {:error, :seed_digest_mismatch}

  @doc """
  Refuse any frame that mixes profile `0x0014`
  with profile `0x0015` (`0xE824`).
  """
  @spec check_mix([non_neg_integer()]) :: :ok | {:error, 0xE820 | 0xE824}
  def check_mix(profile_ids) when is_list(profile_ids) do
    ids = Enum.uniq(profile_ids)
    allowed = [@profile_cnsa2_nss, @profile_eu_nato_hybrid]

    cond do
      ids == [] -> {:error, 0xE820}
      Enum.any?(ids, &(&1 not in allowed)) -> {:error, 0xE820}
      length(ids) > 1 -> {:error, 0xE824}
      true -> :ok
    end
  end

  @doc """
  Check cryptographic primitive names against `profile_id`. Empty primitive evidence proves
  nothing and refuses `:empty_primitives`.
  """
  @spec check_profile(non_neg_integer(), [String.t()]) ::
          :ok | {:error, 0xE820 | 0xE824 | :empty_primitives}
  def check_profile(profile_id, [])
      when profile_id in [@profile_cnsa2_nss, @profile_eu_nato_hybrid] do
    {:error, :empty_primitives}
  end

  def check_profile(@profile_cnsa2_nss, primitives) when is_list(primitives) do
    Enum.reduce_while(primitives, :ok, fn p, :ok ->
      cond do
        p in @nss_allowed -> {:cont, :ok}
        p == @cnsa2_excluded_slh_dsa -> {:halt, {:error, 0xE824}}
        true -> {:halt, {:error, 0xE820}}
      end
    end)
  end

  def check_profile(@profile_eu_nato_hybrid, primitives) when is_list(primitives) do
    if Enum.all?(primitives, &(&1 in [@cnsa2_excluded_slh_dsa | @nss_allowed])),
      do: :ok,
      else: {:error, 0xE820}
  end

  def check_profile(_, _), do: {:error, 0xE820}

  defp ladder(seed) do
    rung0 = :crypto.hash(:sha512, seed)

    rest = Enum.scan(1..7, rung0, fn _, prev -> :crypto.hash(:sha512, prev) end)

    IO.iodata_to_binary([rung0 | rest])
  end

  defp header_region(deontic) when byte_size(deontic) <= @deontic_bytes do
    padded = deontic <> :binary.copy(<<0>>, @deontic_bytes - byte_size(deontic))

    IO.iodata_to_binary([
      # 0x200..0x208 envelope identity
      @magic,
      # 0x208..0x20A wire version, u16 LE
      <<@version::little-integer-size(16)>>,
      # 0x20A engine (unset), 0x20B receipt = Phase 0
      <<0x00, @phase0_receipt_profile>>,
      # 0x20C..0x240 Line 8 remainder (no claim)
      :binary.copy(<<0>>, 52),
      # 0x240..0x280 Line 9 bounds (no monetary claim)
      :binary.copy(<<0>>, 64),
      # 0x280..0x2C0 Line 10 deontic line
      padded
    ])
  end

  defp chained?([_ | _] = rungs) when length(rungs) == 8 do
    rungs
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.all?(fn [a, b] -> ct_eq?(:crypto.hash(:sha512, a), b) end)
  end

  defp chained?(_), do: false

  defp ct_eq?(a, b) when is_binary(a) and is_binary(b) and byte_size(a) == byte_size(b) do
    :crypto.hash_equals(a, b)
  end

  defp ct_eq?(_, _), do: false
end
