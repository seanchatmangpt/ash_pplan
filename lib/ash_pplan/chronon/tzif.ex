defmodule AshPPlan.Chronon.Tzif do
  @moduledoc """
  Pure-Elixir RFC 9636 binary TZif v2/v3 parser and SHA-512 pin verifier (`0xE88A`,
  `0xE888` DST gap, `0xE889` DST fold). Bit-exact counterpart to `affidavit-core::chronon::TzifSlice`.
  """

  defstruct [:transitions, :type_indices, :utoffs, :timecnt, :typecnt, :ni_sha512]

  @type t :: %__MODULE__{
          transitions: tuple(),
          type_indices: tuple(),
          utoffs: tuple(),
          timecnt: non_neg_integer(),
          typecnt: pos_integer(),
          ni_sha512: String.t()
        }

  @spec hash_ni_sha512(binary()) :: String.t()
  def hash_ni_sha512(bytes) when is_binary(bytes) do
    "ni:///sha-512;" <> Base.url_encode64(:crypto.hash(:sha512, bytes), padding: false)
  end

  @spec parse(binary(), String.t() | nil) :: {:ok, t()} | {:error, atom()}
  def parse(data, expected_pin \\ nil)

  def parse(data, expected_pin) when is_binary(data) do
    actual_pin = hash_ni_sha512(data)

    cond do
      is_binary(expected_pin) and expected_pin != actual_pin ->
        {:error, :"0xE88A"}

      byte_size(data) < 44 ->
        {:error, :"0xE88A"}

      true ->
        case data do
          <<"TZif", ver, _reserved::binary-size(15), v1_isut::big-unsigned-32,
            v1_isstd::big-unsigned-32, v1_leap::big-unsigned-32, v1_time::big-unsigned-32,
            v1_type::big-unsigned-32, v1_char::big-unsigned-32, _rest::binary>>
          when ver in [?2, ?3] ->
            v2_off =
              44 + v1_time * 5 + v1_type * 6 + v1_char + v1_leap * 8 + v1_isstd + v1_isut

            parse_v2_block(data, v2_off, actual_pin)

          _ ->
            {:error, :"0xE88A"}
        end
    end
  end

  def parse(_other, _expected_pin), do: {:error, :"0xE88A"}

  defp parse_v2_block(data, v2_off, actual_pin) do
    if v2_off + 44 > byte_size(data) do
      {:error, :"0xE88A"}
    else
      <<_skip::binary-size(^v2_off), "TZif", _ver, _res::binary-size(15), _isut::big-unsigned-32,
        _isstd::big-unsigned-32, _leap::big-unsigned-32, timecnt::big-unsigned-32,
        typecnt::big-unsigned-32, _char::big-unsigned-32, body::binary>> = data

      trans_len = timecnt * 8
      ttinfo_len = typecnt * 6

      if typecnt == 0 or trans_len + timecnt + ttinfo_len > byte_size(body) do
        {:error, :"0xE88A"}
      else
        <<trans_bin::binary-size(^trans_len), idx_bin::binary-size(^timecnt),
          tt_bin::binary-size(^ttinfo_len), _tail::binary>> = body

        transitions = for(<<t::big-signed-64 <- trans_bin>>, do: t) |> List.to_tuple()
        type_indices = for(<<i::unsigned-8 <- idx_bin>>, do: i) |> List.to_tuple()
        utoffs = for(<<u::big-signed-32, _isdst::8, _des::8 <- tt_bin>>, do: u) |> List.to_tuple()

        {:ok,
         %__MODULE__{
           transitions: transitions,
           type_indices: type_indices,
           utoffs: utoffs,
           timecnt: timecnt,
           typecnt: typecnt,
           ni_sha512: actual_pin
         }}
      end
    end
  end

  @spec utc_offset_at(t(), integer()) :: {:ok, integer()} | {:error, atom()}
  def utc_offset_at(%__MODULE__{timecnt: 0, utoffs: utoffs}, _unix_sec) do
    {:ok, elem(utoffs, 0)}
  end

  def utc_offset_at(
        %__MODULE__{transitions: trans, type_indices: idxs, utoffs: utoffs, timecnt: n},
        unix_sec
      ) do
    if unix_sec < elem(trans, 0) do
      {:ok, elem(utoffs, 0)}
    else
      lo = bsearch_le(trans, unix_sec, 0, n)
      tidx = elem(idxs, lo)
      {:ok, elem(utoffs, tidx)}
    end
  end

  defp bsearch_le(_trans, _target, lo, hi) when lo + 1 >= hi, do: lo

  defp bsearch_le(trans, target, lo, hi) do
    mid = lo + div(hi - lo, 2)

    if elem(trans, mid) <= target do
      bsearch_le(trans, target, mid, hi)
    else
      bsearch_le(trans, target, lo, mid)
    end
  end

  @spec local_to_utc(t(), integer(), non_neg_integer(), non_neg_integer()) ::
          {:ok, integer()} | {:error, atom()}
  def local_to_utc(%__MODULE__{} = tz, local_sec, gap_policy, fold_policy) do
    {:ok, o_before} = utc_offset_at(tz, local_sec - 86_400)
    {:ok, o_mid} = utc_offset_at(tz, local_sec)
    {:ok, o_after} = utc_offset_at(tz, local_sec + 86_400)

    matches =
      [o_before, o_mid, o_after]
      |> Enum.reduce([], fn off, acc ->
        cand_u = local_sec - off
        {:ok, actual_off} = utc_offset_at(tz, cand_u)

        if actual_off == off and cand_u not in acc do
          [cand_u | acc]
        else
          acc
        end
      end)
      |> Enum.sort()

    case matches do
      [single] ->
        {:ok, single}

      [earlier, later | _] ->
        case fold_policy do
          1 -> {:ok, earlier}
          2 -> {:ok, later}
          _ -> {:error, :"0xE889"}
        end

      [] ->
        case gap_policy do
          2 ->
            base_u = local_sec - o_before
            idx = bsearch_ge(tz.transitions, base_u, 0, tz.timecnt)

            if idx < tz.timecnt do
              {:ok, elem(tz.transitions, idx)}
            else
              {:ok, local_sec - o_after}
            end

          _ ->
            {:error, :"0xE888"}
        end
    end
  end

  defp bsearch_ge(_trans, _target, lo, hi) when lo >= hi, do: lo

  defp bsearch_ge(trans, target, lo, hi) do
    mid = lo + div(hi - lo, 2)

    if elem(trans, mid) < target do
      bsearch_ge(trans, target, mid + 1, hi)
    else
      bsearch_ge(trans, target, lo, mid)
    end
  end
end
