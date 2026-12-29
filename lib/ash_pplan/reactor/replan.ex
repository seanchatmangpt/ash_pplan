defmodule AshPPlan.Reactor.Replan do
  @moduledoc """
  Pure-Elixir live replanning & exploit-seal facade delegating to `AshPPlan.Planlaw.Engine`:

  - `0x031C` (`planlaw_hdrtp::replan_ortact`): hyperdimensional live replanning with
    sheaf support verification (`0xE513`), discrete control barrier function (`0xE514`),
    Dark Cockpit HOTL signaling, and zero-touch causal-cone isolation.
  - `0x0319..=0x031D` exploit seal family:
    - `0x0319` (`planlaw_escalation::escalate_witness`)
    - `0x031A` (`planlaw_clearing::moulin_median`)
    - `0x031B` (`planlaw_admm::federated_clear`)
    - `0x031C` (`planlaw_hdrtp::replan_ortact`)
    - `0x031D` (`planlaw_escrow::net_syndicate`)

  Enforces `G_VAULT` non-disclosure (`0xE597` `ANONYMITY_ZERO_EGRESS_BREACH`, alias of reserved `0xE549`), sealed FIPS 180-4 `ni:///sha-512;`
  receipt chaining (`SHA-512-CHAIN-PHASE0`, `ga_eligible: false`), and `Clock`
  hermeticity (zero ambient wall-clock calls).

  100% pure Elixir (`FMAM_POPCORN=1` compatible, zero native NIF/WASM host calls).
  """

  import Bitwise

  alias AshPPlan.Planlaw.Codec
  alias AshPPlan.POWL.Verifiers.VerifyPowl2ActionBinding
  alias AshPPlan.Reactor.Durable.Clock

  @exploit_opcodes [0x0319, 0x031A, 0x031B, 0x031C, 0x031D]
  @opcode_escalate 0x0319
  @opcode_moulin 0x031A
  @opcode_admm 0x031B
  @opcode_replan 0x031C
  @opcode_escrow 0x031D

  @doc "Return the closed list of `0x0319..=0x031D` exploit-seal opcodes."
  @spec exploit_opcodes() :: [0x0319..0x031D]
  def exploit_opcodes, do: @exploit_opcodes

  @doc """
  Execute live HDRTP replanning via `AshPPlan.Planlaw.Engine` opcode `0x031C`
  and emit a sealed `SHA-512-CHAIN-PHASE0` exploit receipt.

  Verifies zero-touch causal-cone isolation: nodes outside `affected_mask` remain
  unchanged in the returned `states`.
  """
  @spec replan(map(), keyword()) :: {:ok, map()} | {:error, map()}
  def replan(spec, opts \\ []) when is_map(spec) and is_list(opts) do
    exploit_seal(@opcode_replan, spec, opts)
  end

  @doc """
  Execute and seal any opcode in the `0x0319..=0x031D` exploit-seal family.

  Refuses opcodes outside `0x0319..=0x031D` with `0xE503`, `G_VAULT` contamination
  with `0xE597` (`ANONYMITY_ZERO_EGRESS_BREACH`, alias of reserved `0xE549`), and kernel refusals (`0xE513`, `0xE514`, `0xE50D`, `0xE511`, ...)
  fail-closed with `delta_e = 0`.
  """
  @spec exploit_seal(non_neg_integer(), map(), keyword()) :: {:ok, map()} | {:error, map()}
  def exploit_seal(opcode, spec, opts \\ []) when is_map(spec) and is_list(opts) do
    with :ok <- check_exploit_opcode(opcode),
         :ok <- check_no_vault_leak(spec),
         {:ok, payload} <- encode_exploit_payload(opcode, spec),
         {:ok, resp_bin} <- call_engine(opcode, payload, opts),
         {:ok, decoded} <- decode_exploit_response(opcode, spec, resp_bin) do
      receipt = seal_exploit_receipt(opcode, payload, decoded, opts)
      {:ok, %{opcode: opcode, outcome: decoded, seal: receipt}}
    end
  end

  @doc "Encode a `0x031C` HDRTP live-replanning request payload."
  @spec encode_replan_payload(map()) :: {:ok, binary()} | {:error, map()}
  def encode_replan_payload(%{supported_from: supported_from}) when is_list(supported_from) do
    n = length(supported_from)

    if n == 0 or n > 64 do
      refuse(if(n > 64, do: 0xE507, else: 0xE502), %{n_nodes: n})
    else
      {:ok,
       IO.iodata_to_binary([
         <<n::unsigned-little-32>>,
         for(x <- supported_from, do: <<x::unsigned-little-32>>)
       ])}
    end
  end

  def encode_replan_payload(%{states: states} = spec) when is_list(states) do
    n_nodes = Map.get(spec, :n_nodes, length(states))
    edges = Map.get(spec, :edges, [])
    affected_mask = Map.get(spec, :affected_mask, 0)
    safety_h = Map.get(spec, :safety_h, 1_000)
    gamma_cbf_bps = Map.get(spec, :gamma_cbf_bps, 2_500)
    best_delta_h = Map.get(spec, :best_delta_h, 0)

    cond do
      n_nodes <= 0 or length(states) != n_nodes ->
        refuse(0xE502, %{detail: :invalid_replan_nodes, n_nodes: n_nodes})

      n_nodes > 64 ->
        refuse(0xE507, %{detail: :max_nodes_exceeded, n_nodes: n_nodes})

      not is_integer(gamma_cbf_bps) or gamma_cbf_bps < 0 or gamma_cbf_bps > 10_000 ->
        refuse(0xE502, %{detail: :invalid_gamma_cbf_bps, gamma_cbf_bps: gamma_cbf_bps})

      not u64?(affected_mask) ->
        refuse(0xE502, %{detail: :invalid_affected_mask, affected_mask: affected_mask})

      not i64?(safety_h) or not i64?(best_delta_h) ->
        refuse(0xE502, %{detail: :invalid_replan_scalars})

      not Enum.all?(states, &u32?/1) ->
        refuse(0xE502, %{detail: :invalid_replan_state_values})

      not Enum.all?(edges, fn {s, d} -> u32?(s) and u32?(d) end) ->
        refuse(0xE502, %{detail: :invalid_replan_edge_values})

      true ->
        bin =
          IO.iodata_to_binary([
            <<
              n_nodes::unsigned-little-32,
              length(edges)::unsigned-little-32,
              affected_mask::unsigned-little-64,
              safety_h::signed-little-64,
              gamma_cbf_bps::signed-little-64,
              best_delta_h::signed-little-64
            >>,
            for({s, d} <- edges, do: <<s::unsigned-little-32, d::unsigned-little-32>>),
            for(st <- states, do: <<st::unsigned-little-32>>)
          ])

        {:ok, bin}
    end
  end

  def encode_replan_payload(_), do: refuse(0xE502, %{detail: :invalid_replan_spec})

  @doc "Decode a `0x031C` HDRTP response payload and verify causal-cone isolation."
  @spec decode_replan_response(binary(), map()) :: {:ok, map()} | {:error, map()}
  def decode_replan_response(<<n::unsigned-little-32>>, %{supported_from: _}) do
    {:ok, %{mode: :support_only, n_nodes: n}}
  end

  def decode_replan_response(
        <<hotl::8, mutated_count::unsigned-little-32, n_nodes::unsigned-little-32, rest::binary>>,
        spec
      )
      when byte_size(rest) == n_nodes * 4 + 4 do
    states_bytes = n_nodes * 4
    <<states_bin::binary-size(^states_bytes), hamming_dist::unsigned-little-32>> = rest
    new_states = for <<st::unsigned-little-32 <- states_bin>>, do: st

    with :ok <- verify_causal_cone_isolation(spec, new_states) do
      {:ok,
       %{
         mode: :full,
         hotl_required: hotl != 0,
         mutated_count: mutated_count,
         n_nodes: n_nodes,
         states: new_states,
         hamming_dist: hamming_dist,
         causal_cone_isolated?: true
       }}
    end
  end

  def decode_replan_response(_, _), do: refuse(0xE502, %{detail: :invalid_replan_response})

  # --- Private: Exploit-Seal Family Encoders & Decoders (0x0319..=0x031D) ---

  defp check_exploit_opcode(op) when op in @exploit_opcodes, do: :ok

  defp check_exploit_opcode(op),
    do: refuse(0xE503, %{reason_detail: :outside_exploit_seal_range, opcode: op})

  defp check_no_vault_leak(spec) do
    case VerifyPowl2ActionBinding.verify_binding(spec) do
      {:ok, _} -> :ok
      {:error, code, msg} -> refuse(code, %{message: msg})
    end
  end

  defp u8?(v), do: is_integer(v) and v in 0..0xFF
  defp u32?(v), do: is_integer(v) and v in 0..0xFFFF_FFFF
  defp u64?(v), do: is_integer(v) and v in 0..0xFFFF_FFFF_FFFF_FFFF
  defp i64?(v), do: is_integer(v) and v in -0x8000_0000_0000_0000..0x7FFF_FFFF_FFFF_FFFF

  defp encode_exploit_payload(@opcode_escalate, %{tag: tag, words: words})
       when is_integer(tag) and is_list(words) do
    if u32?(tag) and Enum.all?(words, &u32?/1) do
      {:ok,
       IO.iodata_to_binary([
         <<tag::unsigned-little-32, length(words)::unsigned-little-32>>,
         for(w <- words, do: <<w::unsigned-little-32>>)
       ])}
    else
      refuse(0xE502, %{detail: :invalid_escalate_bounds})
    end
  end

  defp encode_exploit_payload(@opcode_moulin, %{
         n_voters: nv,
         n_alt: na,
         preferences: prefs,
         phantoms: phantoms
       })
       when is_integer(nv) and is_integer(na) and is_list(prefs) and is_list(phantoms) do
    if u32?(nv) and u32?(na) and Enum.all?(prefs, &u32?/1) and Enum.all?(phantoms, &u32?/1) do
      {:ok,
       IO.iodata_to_binary([
         <<nv::unsigned-little-32, na::unsigned-little-32>>,
         for(p <- prefs, do: <<p::unsigned-little-32>>),
         for(ph <- phantoms, do: <<ph::unsigned-little-32>>)
       ])}
    else
      refuse(0xE502, %{detail: :invalid_moulin_bounds})
    end
  end

  defp encode_exploit_payload(
         @opcode_admm,
         %{
           rho_bps: rho_bps,
           cap_l: cap_l,
           x: x,
           lambda: lambda
         } = spec
       )
       when is_integer(rho_bps) and is_integer(cap_l) and is_list(x) and is_list(lambda) and
              length(x) == length(lambda) do
    n_markets = Map.get(spec, :n_markets, length(x))
    prev_lyapunov = Map.get(spec, :prev_lyapunov, -1)

    if u32?(n_markets) and n_markets == length(x) and i64?(rho_bps) and i64?(cap_l) and
         i64?(prev_lyapunov) and Enum.all?(x, &i64?/1) and Enum.all?(lambda, &i64?/1) do
      {:ok,
       IO.iodata_to_binary([
         <<n_markets::unsigned-little-32, rho_bps::signed-little-64, cap_l::signed-little-64,
           prev_lyapunov::signed-little-64>>,
         for(xi <- x, do: <<xi::signed-little-64>>),
         for(li <- lambda, do: <<li::signed-little-64>>)
       ])}
    else
      refuse(0xE502, %{detail: :invalid_admm_bounds})
    end
  end

  defp encode_exploit_payload(@opcode_replan, spec), do: encode_replan_payload(spec)

  defp encode_exploit_payload(@opcode_escrow, %{
         tai_voting_bps: tai,
         p28_sil_veto: veto,
         instrument_tag: instr,
         powl_quorum_mask: q_mask,
         required_quorum_mask: req_mask,
         n_parties: n_parties,
         obligations: obligations
       })
       when is_integer(tai) and is_integer(veto) and is_integer(instr) and is_integer(q_mask) and
              is_integer(req_mask) and is_integer(n_parties) and is_list(obligations) do
    if u32?(tai) and u8?(veto) and u8?(instr) and u64?(q_mask) and u64?(req_mask) and
         u32?(n_parties) and
         Enum.all?(obligations, fn
           {from, to, amt} -> u32?(from) and u32?(to) and i64?(amt)
           _ -> false
         end) do
      {:ok,
       IO.iodata_to_binary([
         <<
           tai::unsigned-little-32,
           veto::unsigned-8,
           instr::unsigned-8,
           q_mask::unsigned-little-64,
           req_mask::unsigned-little-64,
           n_parties::unsigned-little-32,
           length(obligations)::unsigned-little-32
         >>,
         for(
           {from, to, amt} <- obligations,
           do: <<from::unsigned-little-32, to::unsigned-little-32, amt::signed-little-64>>
         )
       ])}
    else
      refuse(0xE502, %{detail: :invalid_escrow_bounds})
    end
  end

  defp encode_exploit_payload(op, _),
    do: refuse(0xE502, %{detail: :invalid_exploit_payload, opcode: op})

  defp decode_exploit_response(
         @opcode_escalate,
         _spec,
         <<target_op::unsigned-little-16, n::unsigned-little-32, tag::unsigned-little-32,
           rest::binary>>
       )
       when byte_size(rest) == n * 4 do
    cut_words = for <<w::unsigned-little-32 <- rest>>, do: w
    {:ok, %{target_opcode: target_op, tag: tag, cut_words: cut_words}}
  end

  defp decode_exploit_response(
         @opcode_moulin,
         _spec,
         <<median::unsigned-little-32, nv::unsigned-little-32, rest::binary>>
       )
       when byte_size(rest) == nv * 4 do
    peaks = for <<p::unsigned-little-32 <- rest>>, do: p
    {:ok, %{median: median, n_voters: nv, voter_peaks: peaks}}
  end

  defp decode_exploit_response(
         @opcode_admm,
         _spec,
         <<consensus_z::signed-little-64, new_lyapunov::signed-little-64,
           n_markets::unsigned-little-32, rest::binary>>
       )
       when byte_size(rest) == n_markets * 16 do
    half = n_markets * 8
    <<x_bin::binary-size(^half), l_bin::binary-size(^half)>> = rest
    x_next = for <<x::signed-little-64 <- x_bin>>, do: x
    lambda_next = for <<l::signed-little-64 <- l_bin>>, do: l

    {:ok,
     %{
       consensus_z: consensus_z,
       new_lyapunov: new_lyapunov,
       n_markets: n_markets,
       x_next: x_next,
       lambda_next: lambda_next
     }}
  end

  defp decode_exploit_response(@opcode_replan, spec, bin), do: decode_replan_response(bin, spec)

  defp decode_exploit_response(
         @opcode_escrow,
         _spec,
         <<n_parties::unsigned-little-32, rest::binary>>
       )
       when byte_size(rest) >= n_parties * 8 + 4 do
    bal_bytes = n_parties * 8
    <<bal_bin::binary-size(^bal_bytes), n_transfers::unsigned-little-32, t_bin::binary>> = rest

    if byte_size(t_bin) == n_transfers * 16 do
      balances = for <<b::signed-little-64 <- bal_bin>>, do: b

      transfers =
        for <<from::unsigned-little-32, to::unsigned-little-32, amt::signed-little-64 <- t_bin>>,
          do: {from, to, amt}

      {:ok, %{n_parties: n_parties, net_balances: balances, transfers: transfers}}
    else
      refuse(0xE502, %{detail: :invalid_escrow_transfers})
    end
  end

  defp decode_exploit_response(op, _spec, _bin),
    do: refuse(0xE502, %{detail: :invalid_exploit_response, opcode: op})

  defp verify_causal_cone_isolation(%{states: old_states} = spec, new_states)
       when is_list(old_states) and is_list(new_states) do
    if length(old_states) != length(new_states) do
      refuse(0xE512, %{
        detail: :causal_cone_length_mismatch,
        expected: length(old_states),
        got: length(new_states)
      })
    else
      mask = Map.get(spec, :affected_mask, 0)

      violated =
        old_states
        |> Enum.zip(new_states)
        |> Enum.with_index()
        |> Enum.find(:not_found, fn {{old_s, new_s}, idx} ->
          (mask >>> idx &&& 1) == 0 and old_s != new_s
        end)

      case violated do
        :not_found ->
          :ok

        {{old_s, new_s}, idx} ->
          refuse(0xE512, %{detail: :causal_cone_violation, node: idx, old: old_s, new: new_s})
      end
    end
  end

  defp verify_causal_cone_isolation(_, _),
    do: refuse(0xE502, %{detail: :missing_causal_cone_baseline})

  defp seal_exploit_receipt(opcode, payload, decoded, opts) do
    now = Clock.now()
    prev = Keyword.get(opts, :prev_digest_ni) || ni_sha512("genesis")
    req_digest = ni_sha512(payload)
    out_digest = ni_sha512(:erlang.term_to_binary(decoded, [:deterministic]))

    body = %{
      opcode: opcode,
      receipt_phase: "SHA-512-CHAIN-PHASE0",
      ga_eligible: false,
      prior_digest_ni: prev,
      request_digest_ni: req_digest,
      outcome_digest_ni: out_digest,
      sealed_at: now
    }

    seal_digest = ni_sha512(:erlang.term_to_binary(body, [:deterministic]))
    Map.put(body, :seal_digest_ni, seal_digest)
  end

  defp ni_sha512(bytes) when is_binary(bytes) do
    "ni:///sha-512;" <> Base.url_encode64(:crypto.hash(:sha512, bytes), padding: false)
  end

  defp call_engine(opcode, payload, opts) do
    engine = Keyword.get(opts, :engine, AshPPlan.Planlaw.Engine)

    if Code.ensure_loaded?(engine) do
      engine_opts = Keyword.drop(opts, [:engine, :prev_digest_ni])

      if function_exported?(engine, :available?, 1) and apply(engine, :available?, [engine_opts]) do
        apply(engine, :call_slice, [opcode, payload, engine_opts])
      else
        refuse(0xE605, %{reason: :engine_unavailable, opcode: opcode})
      end
    else
      refuse(0xE605, %{reason: :engine_not_loaded, opcode: opcode})
    end
  end

  defp refuse(code, extra), do: Codec.refuse(code, extra)
end

defmodule AshPPlan.Reactor.Adapter do
  @moduledoc """
  Behaviour for the only modules allowed to name Reactor implementation modules.

  An adapter maps an operation (`:file_write`) to `{step_module, step_options}`.
  Unknown operations and absent implementations yield a typed
  `{:error, %{reason: :unsupported, adapter: id, detail: term}}`; nothing here
  grants DO authority.
  """

  @callback id() :: atom()
  @callback available?() :: boolean()
  @callback ops() :: [atom()]
  @callback step(op :: atom(), options :: keyword()) ::
              {:ok, {module(), keyword()}} | {:error, map()}

  @doc "Shared step/2 body: table lookup, availability gate, option merge."
  @spec resolve(module(), %{atom() => {module(), keyword()}}, atom(), keyword()) ::
          {:ok, {module(), keyword()}} | {:error, map()}
  def resolve(adapter, table, op, options) do
    {available, options} = Keyword.pop(options, :available?)
    available = if is_nil(available), do: adapter.available?(), else: available

    cond do
      not available ->
        {:error,
         %{reason: :unsupported, adapter: adapter.id(), detail: :implementation_unavailable}}

      true ->
        case Map.fetch(table, op) do
          {:ok, {mod, base}} ->
            {:ok, {mod, Keyword.merge(base, options)}}

          :error ->
            {:error, %{reason: :unsupported, adapter: adapter.id(), detail: {:unknown_op, op}}}
        end
    end
  end
end
