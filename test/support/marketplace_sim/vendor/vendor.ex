defmodule Vendor.Billing do
  @moduledoc """
  Marketplace-sim billing: EDP committed-spend drawdown over real shared
  ETS state. All amounts are integer cents.
  """

  @table :vendor_billing_edp
  @refs_table :vendor_billing_refs

  def start do
    if :ets.whereis(@table) == :undefined do
      :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])
    end

    if :ets.whereis(@refs_table) == :undefined do
      :ets.new(@refs_table, [:named_table, :public, :set])
    end

    :ok
  end

  @doc "Commits `committed_amount` cents of spend to `pool_id`."
  @spec allocate(term(), pos_integer()) :: :ok
  def allocate(pool_id, committed_amount)
      when is_integer(committed_amount) and committed_amount > 0 do
    start()
    :ets.insert(@table, {pool_id, committed_amount, 0})
    :ok
  end

  @doc """
  Draws `amount` cents against `pool_id`. Idempotent by `ref`: a repeated ref
  returns `{:ok, :duplicate}` without a second drawdown. Refuses draws beyond
  the committed amount with `{:error, {:overdraw, requested, remaining}}`.
  """
  @spec record(term(), pos_integer(), term()) ::
          {:ok, :recorded}
          | {:ok, :duplicate}
          | {:error, {:overdraw, integer(), integer()}}
          | {:error, :unknown_pool}
  def record(pool_id, amount, ref) when is_integer(amount) and amount > 0 do
    start()

    case :ets.lookup(@table, pool_id) do
      [] ->
        {:error, :unknown_pool}

      [{^pool_id, committed, spent}] ->
        if :ets.member(@refs_table, {pool_id, ref}) do
          {:ok, :duplicate}
        else
          remaining = committed - spent

          if amount > remaining do
            {:error, {:overdraw, amount, remaining}}
          else
            :ets.insert(@table, {pool_id, committed, spent + amount})
            :ets.insert(@refs_table, {{pool_id, ref}, true})
            {:ok, :recorded}
          end
        end
    end
  end

  @doc "Returns `{committed, spent, remaining}` in cents for `pool_id`."
  @spec balance(term()) :: {:ok, {integer(), integer(), integer()}} | {:error, :unknown_pool}
  def balance(pool_id) do
    case :ets.lookup(@table, pool_id) do
      [] -> {:error, :unknown_pool}
      [{^pool_id, committed, spent}] -> {:ok, {committed, spent, committed - spent}}
    end
  end
end

defmodule Vendor.MeteringServer do
  @moduledoc """
  Marketplace-sim metering server: per-entitlement usage aggregation.

  Dedupes usage events by `(entitlement_id, usage_event_id)`. Aggregates over
  a half-open window `[from_ts, to_ts)`. All timestamps are passed in as
  arguments — never taken from `:erlang.system_time/0` — so the court can pin
  them deterministically.
  """

  use GenServer

  @name __MODULE__

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, @name))
  end

  @doc """
  Records a usage event. Duplicate `(entitlement_id, usage_event_id)` pairs
  return `{:ok, :duplicate}` and are not counted again.
  """
  def post_usage(server \\ @name, entitlement_id, usage_event_id, metric, amount, ts) do
    GenServer.call(server, {:post_usage, entitlement_id, usage_event_id, metric, amount, ts})
  end

  @doc """
  Sums usage for `entitlement_id` over the half-open window `[{from_ts, to_ts}]` —
  events with `ts == to_ts` are excluded.
  """
  def aggregate(server \\ @name, entitlement_id, window) do
    GenServer.call(server, {:aggregate, entitlement_id, window})
  end

  @doc "Full per-entitlement totals, for court inspection."
  def totals(server \\ @name) do
    GenServer.call(server, :totals)
  end

  @impl true
  def init(_opts) do
    {:ok, %{events: %{}, seen: MapSet.new()}}
  end

  @impl true
  def handle_call({:post_usage, ent, event_id, metric, amount, ts}, _from, state) do
    key = {ent, event_id}

    if MapSet.member?(state.seen, key) do
      {:reply, {:ok, :duplicate}, state}
    else
      event = %{metric: metric, amount: amount, ts: ts}
      events = Map.update(state.events, ent, [event], &[event | &1])
      {:reply, {:ok, :recorded}, %{state | events: events, seen: MapSet.put(state.seen, key)}}
    end
  end

  def handle_call({:aggregate, ent, {from_ts, to_ts}}, _from, state) do
    total =
      state.events
      |> Map.get(ent, [])
      |> Enum.filter(fn %{ts: ts} -> ts >= from_ts and ts < to_ts end)
      |> Enum.map(& &1.amount)
      |> Enum.sum()

    {:reply, {:ok, total}, state}
  end

  def handle_call(:totals, _from, state) do
    totals =
      Map.new(state.events, fn {ent, events} ->
        {ent, events |> Enum.map(& &1.amount) |> Enum.sum()}
      end)

    {:reply, {:ok, totals}, state}
  end
end

defmodule AshPPlan.Sim.Marketplace.Vendor.Portal do
  @moduledoc """
  In-process simulation of the vendor signup portal: issues and verifies
  structured JWTs (Base64url(header).Base64url(payload).Base64url(HMAC-SHA512 sig))
  with claims `sub`, `exp`, `aud`.
  """

  use GenServer

  @alg "HS512"

  # -- client API --

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc "Issue a signup JWT for `sub` with audience `aud`, expiring in `exp_seconds`."
  def issue(portal, attrs) do
    GenServer.call(portal, {:issue, attrs})
  end

  @doc "Verify a token. Returns {:ok, claims} or {:error, :expired | :wrong_aud | :malformed}."
  def verify(portal, token, opts \\ []) do
    GenServer.call(portal, {:verify, token, opts})
  end

  # -- server --

  @impl true
  def init(opts) do
    {:ok, %{secret: Keyword.fetch!(opts, :secret), issued: []}}
  end

  @impl true
  def handle_call({:issue, attrs}, _from, st) do
    attrs = Map.new(attrs)
    now = Map.fetch!(attrs, :now)
    exp_seconds = Map.fetch!(attrs, :exp_seconds)

    claims = %{
      "sub" => Map.fetch!(attrs, :sub),
      "aud" => Map.fetch!(attrs, :aud),
      "exp" => now + exp_seconds,
      "iat" => now
    }

    token = sign(st.secret, claims)
    {:reply, {:ok, token}, %{st | issued: [token | st.issued]}}
  end

  def handle_call({:verify, token, opts}, _from, st) do
    {:reply, do_verify(st.secret, token, opts), st}
  end

  # -- jwt --

  defp sign(secret, claims) do
    header = b64url_encode(Jason.encode!(%{"alg" => @alg, "typ" => "JWT"}))
    payload = b64url_encode(Jason.encode!(claims))
    header <> "." <> payload <> "." <> sig_b64(secret, header <> "." <> payload)
  end

  defp do_verify(secret, token, opts) do
    case String.split(to_string(token), ".", parts: 3) do
      [header, payload, sig] when header != "" and payload != "" and sig != "" ->
        expected = sig_b64(secret, header <> "." <> payload)

        if Plug.Crypto.secure_compare(sig, expected) do
          with {:ok, json} <- Base.url_decode64(payload, padding: false),
               {:ok, claims} <- Jason.decode(json) do
            check_claims(claims, opts)
          else
            _ -> {:error, :malformed}
          end
        else
          {:error, :malformed}
        end

      _ ->
        {:error, :malformed}
    end
  end

  defp check_claims(claims, opts) do
    now = Keyword.get(opts, :now, 0)
    aud = Keyword.get(opts, :aud)

    cond do
      is_integer(claims["exp"]) and claims["exp"] <= now -> {:error, :expired}
      not is_nil(aud) and claims["aud"] != aud -> {:error, :wrong_aud}
      true -> {:ok, claims}
    end
  end

  defp sig_b64(secret, signing_input) do
    :crypto.mac(:hmac, :sha512, secret, signing_input) |> b64url_encode()
  end

  defp b64url_encode(bin), do: Base.url_encode64(bin, padding: false)
end
