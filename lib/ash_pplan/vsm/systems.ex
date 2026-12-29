defmodule AshPPlan.VSM.AlgedonicInterrupt.Mint.Owner do
  @moduledoc """
  Sole holder of the 64-byte HMAC key. The key lives in a `:private` ETS table owned by this
  process, so no other process on the node can read it.

  Does not expose a raw arbitrary-binary signing oracle. Callers may only:

    * verify a `(payload, mac)` pair in constant time via `verify/2` (no MAC is returned);
    * seal a validated, gate-open canonical T0 admit payload via `seal_admit/2`.
  """

  use GenServer

  @domain_prefix "ash_pplan:vsm:algedonic_interrupt:admit:v1\0"
  @rails ["azure_macc_private_offer", "wawf_dfas_eft", "commercial_subcontract_po"]
  @sha512_prefixed ~r/\Asha512:(?!0{128}\z)[a-f0-9]{128}\z/

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc """
  Constant-time HMAC-SHA512 check of `mac` against `payload` under the owner's secret.
  Never returns the key or an expected MAC.
  """
  @spec verify(binary(), term()) :: boolean()
  def verify(payload, mac) when is_binary(payload) and is_binary(mac),
    do: GenServer.call(__MODULE__, {:verify, payload, mac})

  def verify(_payload, _mac), do: false

  @doc false
  @spec seal_admit(map(), term()) :: {:ok, binary()} | {:error, atom()}
  def seal_admit(attrs, {:open, _} = gate_verdict) when is_map(attrs),
    do: GenServer.call(__MODULE__, {:seal_admit, attrs, gate_verdict})

  def seal_admit(_attrs, {:open, _}), do: {:error, :invalid_admit_attrs}
  def seal_admit(_attrs, _gate_verdict), do: {:error, :gate_not_open}

  @doc false
  @spec canonical_admit(map()) :: {:ok, binary()} | {:error, atom()}
  def canonical_admit(attrs) when is_map(attrs) do
    with {:ok, rail} <- fetch_attr(attrs, :settlement_rail),
         :ok <- validate_rail(rail),
         {:ok, raw_amount} <- fetch_attr(attrs, :settled_amount_usd),
         {:ok, amount} <- validate_amount(raw_amount),
         {:ok, acceptance_hex} <- fetch_attr(attrs, :acceptance_receipt_hex),
         :ok <- validate_receipt_digest(acceptance_hex),
         {:ok, crcb_hex} <- fetch_attr(attrs, :crcb_receipt_hex),
         :ok <- validate_receipt_digest(crcb_hex) do
      pairs = [
        {:settlement_rail, rail},
        {:settled_amount_usd, Decimal.to_string(amount)},
        {:acceptance_receipt_hex, acceptance_hex},
        {:crcb_receipt_hex, crcb_hex}
      ]

      {:ok, @domain_prefix <> :erlang.term_to_binary(pairs, [:deterministic])}
    end
  end

  def canonical_admit(_), do: {:error, :invalid_admit_attrs}

  @impl true
  def init(_opts) do
    table = :ets.new(:vsm_algedonic_mint_secret, [:private, :set])
    :ets.insert(table, {:secret, :crypto.strong_rand_bytes(64)})
    {:ok, table}
  end

  @impl true
  def handle_call({:verify, payload, mac}, _from, table)
      when is_binary(payload) and is_binary(mac) do
    [{:secret, key}] = :ets.lookup(table, :secret)
    expected = :crypto.mac(:hmac, :sha512, key, payload)
    valid = byte_size(mac) == byte_size(expected) and :crypto.hash_equals(expected, mac)
    {:reply, valid, table}
  end

  def handle_call({:seal_admit, attrs, {:open, _}}, _from, table) when is_map(attrs) do
    case canonical_admit(attrs) do
      {:ok, payload} ->
        [{:secret, key}] = :ets.lookup(table, :secret)
        {:reply, {:ok, :crypto.mac(:hmac, :sha512, key, payload)}, table}

      {:error, _} = err ->
        {:reply, err, table}
    end
  end

  def handle_call({:seal_admit, _attrs, {:open, _}}, _from, table),
    do: {:reply, {:error, :invalid_admit_attrs}, table}

  def handle_call({:seal_admit, _attrs, _gate_verdict}, _from, table),
    do: {:reply, {:error, :gate_not_open}, table}

  def handle_call(_request, _from, table),
    do: {:reply, {:error, :unauthorized}, table}

  defp fetch_attr(attrs, field) do
    str_key = Atom.to_string(field)

    case {Map.fetch(attrs, field), Map.fetch(attrs, str_key)} do
      {{:ok, val}, :error} -> {:ok, val}
      {:error, {:ok, val}} -> {:ok, val}
      {:error, :error} -> {:ok, nil}
      {{:ok, val}, {:ok, val}} -> {:ok, val}
      {{:ok, _}, {:ok, _}} -> {:error, :ambiguous_admit_attr}
    end
  end

  defp validate_rail(rail) when is_binary(rail) and rail in @rails, do: :ok
  defp validate_rail(_), do: {:error, :invalid_admit_attrs}

  defp validate_receipt_digest(digest) when is_binary(digest) do
    if byte_size(digest) == 135 and Regex.match?(@sha512_prefixed, digest) do
      :ok
    else
      {:error, :invalid_admit_attrs}
    end
  end

  defp validate_receipt_digest(_), do: {:error, :invalid_admit_attrs}

  defp validate_amount(raw) do
    case Decimal.cast(raw) do
      {:ok, %Decimal{} = d} ->
        if not Decimal.nan?(d) and not Decimal.inf?(d) and
             Decimal.compare(d, Decimal.new("1.0")) in [:gt, :eq] do
          {:ok, d}
        else
          {:error, :invalid_admit_attrs}
        end

      :error ->
        {:error, :invalid_admit_attrs}
    end
  end
end

defmodule AshPPlan.VSM.AlgedonicInterrupt.Mint do
  @moduledoc """
  Issues and verifies HMAC-SHA512 seals over the four `:admit` attributes. The 64-byte key
  is held in a `:private` ETS table owned by `Mint.Owner` (under `AshPPlan.VSM.Supervisor`).
  Verification runs inside `Mint.Owner` in constant time; sealing is restricted to bounded,
  gate-open, invariant-validated `AdmitToken` payloads.
  """

  alias AshPPlan.VSM.AlgedonicInterrupt.Mint.Owner

  defmodule AdmitToken do
    @moduledoc false
    @enforce_keys [:attrs, :gate_verdict]
    defstruct [:attrs, :gate_verdict]

    @type t :: %__MODULE__{attrs: map(), gate_verdict: term()}
  end

  @doc false
  @spec admit_token(map(), term()) :: AdmitToken.t()
  def admit_token(attrs, gate_verdict) when is_map(attrs),
    do: %AdmitToken{attrs: attrs, gate_verdict: gate_verdict}

  @doc false
  # Sealing accepts only a bounded `AdmitToken` carrying an open gate verdict;
  # `Mint.Owner` validates all four admit invariants and domain-separates the payload.
  @spec seal_for_admit(term()) :: {:ok, binary()} | {:error, atom()}
  def seal_for_admit(%AdmitToken{attrs: attrs, gate_verdict: {:open, _} = gate_verdict})
      when is_map(attrs) do
    seal_with_retry(attrs, gate_verdict)
  end

  def seal_for_admit(%AdmitToken{}), do: {:error, :gate_not_open}
  def seal_for_admit(_), do: {:error, :unauthorized_caller}

  @doc "Constant-time check that `mac` seals `attrs`."
  @spec valid?(map(), term()) :: boolean()
  def valid?(attrs, mac) when is_map(attrs) and is_binary(mac) do
    case Owner.canonical_admit(attrs) do
      {:ok, payload} -> verify_with_retry(payload, mac)
      {:error, _} -> false
    end
  end

  def valid?(_, _), do: false

  defp seal_with_retry(attrs, gate_verdict) do
    AshPPlan.VSM.Supervisor.ensure_started()

    try do
      Owner.seal_admit(attrs, gate_verdict)
    catch
      # owner restarted between ensure and call; one retry against the fresh owner
      :exit, {:noproc, _} ->
        AshPPlan.VSM.Supervisor.ensure_started()
        Owner.seal_admit(attrs, gate_verdict)
    end
  end

  defp verify_with_retry(payload, mac) do
    if is_binary(payload) and is_binary(mac) and byte_size(mac) == 64 do
      AshPPlan.VSM.Supervisor.ensure_started()

      try do
        Owner.verify(payload, mac)
      catch
        # owner restarted between ensure and call; one retry against the fresh owner
        :exit, {:noproc, _} ->
          AshPPlan.VSM.Supervisor.ensure_started()
          Owner.verify(payload, mac)
      end
    else
      false
    end
  end
end

defmodule AshPPlan.VSM.Supervisor do
  @moduledoc """
  Supervises VSM runtime processes (currently the algedonic mint key owner).

  Hosts may mount `{AshPPlan.VSM.Supervisor, []}` in their own tree. The library has no
  application module, so `ensure_started/0` lazily starts it (unlinked from the caller) when
  nothing has mounted it; an already-running instance is reused.
  """

  use Supervisor

  alias AshPPlan.VSM.AlgedonicInterrupt.Mint.Owner

  @spec start_link(keyword()) :: Supervisor.on_start()
  def start_link(opts \\ []), do: Supervisor.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts), do: Supervisor.init([Owner], strategy: :one_for_one)

  @doc "Ensures the supervisor (and so the key owner) is running."
  @spec ensure_started() :: :ok
  def ensure_started do
    case Process.whereis(Owner) do
      pid when is_pid(pid) ->
        :ok

      nil ->
        parent = self()
        ref = make_ref()

        {starter, mref} =
          spawn_monitor(fn ->
            res =
              case start_link() do
                {:ok, pid} ->
                  Process.unlink(pid)
                  :ok

                {:error, {:already_started, _}} ->
                  wait_for_owner(System.monotonic_time(:millisecond) + 1_000)

                {:error, reason} ->
                  {:error, reason}
              end

            send(parent, {ref, res})
          end)

        receive do
          {^ref, res} ->
            Process.demonitor(mref, [:flush])

            case res do
              :ok ->
                :ok

              {:error, reason} ->
                raise "AshPPlan.VSM.Supervisor failed to start: #{inspect(reason)}"
            end

          {:DOWN, ^mref, :process, ^starter, reason} ->
            raise "AshPPlan.VSM.Supervisor starter exited: #{inspect(reason)}"
        after
          5_000 ->
            Process.exit(starter, :kill)
            Process.demonitor(mref, [:flush])
            raise "AshPPlan.VSM.Supervisor failed to start within 5000ms"
        end
    end
  end

  defp wait_for_owner(deadline_ms) do
    case Process.whereis(Owner) do
      pid when is_pid(pid) ->
        :ok

      nil ->
        if System.monotonic_time(:millisecond) >= deadline_ms do
          {:error, :owner_unavailable}
        else
          receive do
          after
            5 -> :ok
          end

          wait_for_owner(deadline_ms)
        end
    end
  end
end

defmodule AshPPlan.VSM.Reactors.HomeostaticCycle do
  @moduledoc """
  verify_actors -> attenuate -> bargain -> execute_s1 -> audit_s3_star.

  Callers must supply explicit `:s3_actor` and `:s3_star_actor` context keys
  (for example, `Reactor.run(HomeostaticCycle, inputs, %{s3_actor: s3, s3_star_actor: s3_star})`).
  Missing or empty actor context fails closed with `{:error, :missing_actor}` before any
  resource mutation or S1 execution. Wrong-role actors fail closed with
  `{:error, {:invalid_actor_role, key, role}}`, and an `:s3_star_actor` claiming a ceiling other
  than `:construct` fails closed with `{:error, {:invalid_actor_ceiling, :s3_star_actor, ceiling}}`.
  S3 (`Attenuate`, `Bargain`, `ExecuteS1.compensate/4`) uses only `:s3_actor`; S3* (`Audit`) uses
  only `:s3_star_actor`.

  `Attenuate` verifies the target `ViableSystem` exists and is `:dark_nominal` before mutating.
  `Bargain` verifies the upstream `VarietyChannel`. `ExecuteS1` enforces a `%ResourceBargain{}`
  bound to `system_id` with status `:granted` and an unexpired integer `expires_at_monotonic`.
  Attenuate and Bargain define `undo/4` (destroy their record on downstream failure). The S1 step's
  `compensate/4` moves `:dark_nominal`/`:attenuating` systems to `:quarantined_dark` (idempotent if
  already `:quarantined_dark`, explicit error from `:t0_lit`; no interrupt created). The S1 work is
  data: `s1_mfa` is `{module, function, args}` returning `{:ok, term}` or `{:error, reason}`
  (never a closure).
  The MFA must be listed in `config :ash_pplan, :s1_allowed_mfas` (default `[]`); anything else
  returns `{:error, {:s1_not_allowed, m, f, arity}}` without being invoked.
  """
  use Reactor

  alias AshPPlan.VSM.{
    ResourceBargain,
    SporadicAudit,
    VarietyChannel,
    ViableSystem
  }

  input :system_id
  input :s1_mfa

  step :verify_actors, __MODULE__.VerifyActors

  step :attenuate, __MODULE__.Attenuate do
    argument :system_id, input(:system_id)
    wait_for :verify_actors
  end

  step :bargain, __MODULE__.Bargain do
    argument :system_id, input(:system_id)
    argument :channel, result(:attenuate)
  end

  step :execute_s1, __MODULE__.ExecuteS1 do
    argument :system_id, input(:system_id)
    argument :s1_mfa, input(:s1_mfa)
    argument :bargain, result(:bargain)
  end

  step :audit_s3_star, __MODULE__.Audit do
    argument :system_id, input(:system_id)
    argument :s1, result(:execute_s1)
  end

  return :audit_s3_star

  @doc false
  def hash(term),
    do:
      :crypto.hash(:sha512, :erlang.term_to_binary(term, [:deterministic]))
      |> Base.encode16(case: :lower)

  @doc false
  def require_actor(ctx, key) when is_map(ctx) and key in [:s3_actor, :s3_star_actor] do
    expected_role = if key == :s3_actor, do: :s3, else: :s3_star

    case Map.get(ctx, key) do
      %{role: ^expected_role} = actor ->
        if key == :s3_star_actor and is_map_key(actor, :ceiling) and actor.ceiling != :construct do
          {:error, {:invalid_actor_ceiling, key, actor.ceiling}}
        else
          {:ok, actor}
        end

      actor when is_map(actor) and map_size(actor) > 0 ->
        {:error, {:invalid_actor_role, key, Map.get(actor, :role)}}

      _ ->
        {:error, :missing_actor}
    end
  end

  def require_actor(_ctx, _key), do: {:error, :missing_actor}

  defmodule VerifyActors do
    @moduledoc false
    use Reactor.Step
    alias AshPPlan.VSM.Reactors.HomeostaticCycle

    @impl true
    def run(_args, ctx, _opts) do
      with {:ok, _s3_actor} <- HomeostaticCycle.require_actor(ctx, :s3_actor),
           {:ok, _s3_star_actor} <- HomeostaticCycle.require_actor(ctx, :s3_star_actor) do
        {:ok, :actors_verified}
      end
    end
  end

  defmodule Attenuate do
    @moduledoc false
    use Reactor.Step
    alias AshPPlan.VSM.Reactors.HomeostaticCycle

    @impl true
    def run(%{system_id: id}, ctx, _opts) do
      with {:ok, actor} <- HomeostaticCycle.require_actor(ctx, :s3_actor),
           :ok <- validate_system_id(id),
           {:ok, sys} <- Ash.get(ViableSystem, id, actor: actor),
           :ok <- require_dark_nominal(sys) do
        VarietyChannel
        |> Ash.create(
          %{
            direction: :attenuate,
            source_layer: "environment",
            target_layer: "s1:" <> to_string(id),
            shacl_gate_ref: "urn:ash_pplan:shape:variety-gate",
            aimd_window: 8,
            structural_hash: HomeostaticCycle.hash(id)
          },
          actor: actor
        )
      end
    end

    defp validate_system_id(id) when is_binary(id) and byte_size(id) > 0, do: :ok
    defp validate_system_id(_), do: {:error, :invalid_system_id}

    defp require_dark_nominal(%{state: :dark_nominal}), do: :ok
    defp require_dark_nominal(%{state: state}), do: {:error, {:system_not_dark_nominal, state}}

    @impl true
    def undo(channel, _args, ctx, _opts) do
      with {:ok, actor} <- HomeostaticCycle.require_actor(ctx, :s3_actor) do
        case Ash.destroy(channel, actor: actor) do
          :ok -> :ok
          {:ok, _} -> :ok
          {:error, e} -> {:error, e}
        end
      end
    end
  end

  defmodule Bargain do
    @moduledoc false
    use Reactor.Step
    alias AshPPlan.VSM.Reactors.HomeostaticCycle

    @impl true
    def run(%{system_id: id} = args, ctx, _opts) do
      with {:ok, actor} <- HomeostaticCycle.require_actor(ctx, :s3_actor),
           :ok <- validate_channel(Map.get(args, :channel)),
           {:ok, open} <-
             Ash.create(
               ResourceBargain,
               %{
                 viable_system_id: id,
                 odrl_policy_uri: "urn:ash_pplan:policy:s3-default",
                 compute_ceiling: 100,
                 token_budget: 10_000,
                 expires_at_monotonic: System.monotonic_time(:millisecond) + 60_000
               },
               actor: actor
             ),
           {:ok, granted} <- Ash.update(open, %{}, action: :grant, actor: actor) do
        {:ok, granted}
      end
    end

    defp validate_channel(%VarietyChannel{direction: :attenuate}), do: :ok
    defp validate_channel(_), do: {:error, :invalid_channel}

    @impl true
    def undo(bargain, _args, ctx, _opts) do
      with {:ok, actor} <- HomeostaticCycle.require_actor(ctx, :s3_actor) do
        case Ash.destroy(bargain, actor: actor) do
          :ok -> :ok
          {:ok, _} -> :ok
          {:error, e} -> {:error, e}
        end
      end
    end
  end

  defmodule ExecuteS1 do
    @moduledoc false
    use Reactor.Step
    alias AshPPlan.VSM.Reactors.HomeostaticCycle

    @impl true
    def run(%{s1_mfa: {m, f, a} = mfa, bargain: bargain} = args, _ctx, _opts)
        when is_atom(m) and is_atom(f) and is_list(a) do
      case bargain do
        %ResourceBargain{} ->
          cond do
            not Map.has_key?(args, :system_id) ->
              {:error, :missing_system_id}

            not is_binary(args.system_id) or byte_size(args.system_id) == 0 ->
              {:error, :invalid_system_id}

            bargain.viable_system_id != args.system_id ->
              {:error, {:bargain_system_mismatch, bargain.viable_system_id, args.system_id}}

            bargain.status != :granted ->
              {:error, {:bargain_not_granted, bargain.status}}

            not is_integer(bargain.expires_at_monotonic) ->
              {:error, :invalid_bargain_expiry}

            System.monotonic_time(:millisecond) >= bargain.expires_at_monotonic ->
              {:error, :bargain_expired}

            mfa in Application.get_env(:ash_pplan, :s1_allowed_mfas, []) ->
              apply(m, f, a)

            true ->
              {:error, {:s1_not_allowed, m, f, length(a)}}
          end

        _ ->
          {:error, :invalid_bargain}
      end
    end

    def run(%{s1_mfa: other}, _ctx, _opts), do: {:error, {:invalid_s1_mfa, other}}

    @impl true
    def compensate(reason, %{system_id: id}, ctx, _opts) do
      # Dark Cockpit: faults never notify S5; quarantine silently.
      with {:ok, actor} <- HomeostaticCycle.require_actor(ctx, :s3_actor) do
        with {:ok, sys} <- Ash.get(ViableSystem, id, actor: actor),
             :ok <- quarantine_system(sys, actor) do
          :ok
        else
          {:error, err} -> {:error, {:quarantine_transition_failed, reason, err}}
          err -> {:error, {:quarantine_transition_failed, reason, err}}
        end
      end
    end

    defp quarantine_system(%{state: :quarantined_dark}, _actor), do: :ok

    defp quarantine_system(%{state: :dark_nominal} = sys, actor) do
      with {:ok, att} <- Ash.update(sys, %{}, action: :attenuate, actor: actor),
           {:ok, _} <- Ash.update(att, %{}, action: :quarantine, actor: actor) do
        :ok
      end
    end

    defp quarantine_system(%{state: :attenuating} = sys, actor) do
      with {:ok, _} <- Ash.update(sys, %{}, action: :quarantine, actor: actor) do
        :ok
      end
    end

    defp quarantine_system(%{state: state}, _actor),
      do: {:error, {:cannot_quarantine_from_state, state}}
  end

  defmodule Audit do
    @moduledoc false
    use Reactor.Step
    alias AshPPlan.VSM.Reactors.HomeostaticCycle

    @impl true
    def run(%{system_id: id, s1: s1}, ctx, _opts) do
      with {:ok, actor} <- HomeostaticCycle.require_actor(ctx, :s3_star_actor) do
        wafer = HomeostaticCycle.hash({id, s1})

        SporadicAudit
        |> Ash.create(
          %{
            target_system_id: id,
            verifier_wafer_hash: wafer,
            receipt_hash: HomeostaticCycle.hash({:audit, wafer})
          },
          actor: actor
        )
      end
    end
  end
end
