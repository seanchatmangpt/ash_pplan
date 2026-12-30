defmodule AshPPlan.Hooks.Pipeline do
  @moduledoc """
  Unified Ring 1 Knowledge Hook pipeline: register, evaluate, dispatch.

  Ring 0 (`graphlaw`, `planlaw`) owns the decidable verdict. The caller passes the observed
  Ring 0 verdict as `candidate.ring0_verdict` (`:admit | :partial | :refuse`); this module
  never upgrades it. Ring 1 can only add refusals (seal drift, replay window, queue overrun,
  profile mix, missing/invalid 768 B `PccfV2` receipt, blocked hook mode).

  `evaluate/3` returns a three-valued `{verdict, detail}`. `dispatch/3` routes the verdict
  through the hook's registered enforcement mode. Neither mutates state: actuation stays
  behind an authorized Ash action (SELECT / CONSTRUCT / DO fence).

  Refusal codes (see `docs/knowledge_hook_orchestration_prd_ard.md` section 4):
  `0xE301` non-canonical IRI, `0xE304` undeclared Ring 0 engine, `0xE409` quarantine read,
  `0xE20D` tick/CONSTRUCT8 bound, `0xE210` queue bound, `0xE201` replay window, `0xE607`
  receipt, `0xE811` manifest drift, `0xE820`/`0xE824` profile isolation, `0xE812` vacuous
  witness (registry `VACUOUS_TEST`; `0xE605` is planlaw-owned `foreign_do_not_emit`).
  """

  alias AshPPlan.Hooks.{Enforcement, Manifest, PccfV2Gate, Quarantine}

  @max_ticks 8
  @max_queue_bytes 1_048_576
  # Closed IRI allowlist: the six trust-graph IRIs declared in
  # `priv/ontology/knowledge_hooks.ttl` (`G_TBOX` .. `G_QUARANTINE`). Exact binary
  # equality only; any other IRI refuses `0xE301`. Substring bans and prefix
  # concatenation are removed: they were defeatable by homoglyphs and by
  # `"urn:uuid:" <> "http://evil"`.
  @allowed_hook_iris [
    "urn:oid:1.3.6.1.4.1.0.20.40.10",
    "urn:oid:1.3.6.1.4.1.0.20.40.11",
    "urn:oid:1.3.6.1.4.1.0.20.40.12",
    "urn:oid:1.3.6.1.4.1.0.20.40.13",
    "urn:oid:1.3.6.1.4.1.0.20.40.14",
    "urn:oid:1.3.6.1.4.1.0.20.40.15"
  ]
  # Closed Ring 0 engine allowlist: `ring0_sensors` verbatim from the sealed manifest
  # `priv/manifests/hook_dispatch.toml`. Exact binary equality only; any other engine
  # (any DuckDB spelling or homoglyph included) refuses `0xE304`.
  @ring0_engines [
    "ASK",
    "SELECT-Threshold",
    "SHACL-AllConform",
    "DELTA",
    "THRESHOLD",
    "COUNT",
    "WINDOW"
  ]
  # Closed renderer allowlist. Values normalize (atom -> binary, case-folded, trimmed) to an
  # exact binary match; any renderer outside the native semantic-HTML set refuses
  # `:normative_gpu_ui_forbidden` (webgpu, webgl, gpu_canvas, unknown); non-atom/binary
  # renderers refuse `:malformed_renderer`.
  @allowed_renderers ["semantic_html", "opfs_html"]
  @literal_markers ["~h\"", "~h'", "<script", "<div", "<style", "<button", "<span"]
  @html_tag ~r/<\/?[a-z][^>]*>/i
  @statutory_floor_px 24
  @house_floor_px 48

  @type verdict :: :admit | :partial | :refuse

  @doc """
  Register (validate) a hook definition.

  Required keys: `:id`, `:iri`, `:tier` (`:ring0 | :ring1`), `:engines` (strings), `:mode`,
  `:inputs` (graph atoms, non-empty), `:ticks`. Optional `:ui` (`:literals`, `:renderer`,
  `:targets`).
  """
  @spec register_hook(map()) :: {:ok, map()} | {:error, term()}
  def register_hook(%{inputs: []}), do: {:error, :empty_hooks}

  def register_hook(
        %{
          id: id,
          iri: iri,
          tier: tier,
          engines: engines,
          mode: mode,
          inputs: inputs,
          ticks: ticks
        } = hook
      )
      when is_binary(id) and byte_size(id) > 0 and is_binary(iri) and tier in [:ring0, :ring1] and
             is_list(engines) and is_list(inputs) and is_integer(ticks) do
    with :ok <- check_iri(iri),
         :ok <- check_engines(tier, engines),
         :ok <- Quarantine.admission_inputs(inputs),
         :ok <- check_ticks(ticks),
         :ok <- check_mode(mode),
         {:ok, warnings} <- check_ui(Map.get(hook, :ui, %{})) do
      {:ok, Map.put(hook, :warnings, warnings)}
    end
  end

  def register_hook(_), do: {:error, :malformed_hook}

  @doc """
  Evaluate `candidate` for `hook`.

  Candidate keys: `:epoch`, `:queue_bytes`, `:ring0_verdict`, `:profile`, `:primitives`,
  `:receipt` (768 B envelope, required for `:admit`). Options: `:last_epoch` (caller-owned
  non-negative integer; omission or any other value refuses `0xE201`), `:manifest_path`,
  `:verify_manifest` (must stay `true`; any other value refuses
  `:manifest_verification_required`).
  """
  @spec evaluate(map(), map(), keyword()) :: {verdict(), map()}
  def evaluate(hook, candidate, opts \\ []) when is_map(hook) and is_map(candidate) do
    last_epoch = Keyword.get(opts, :last_epoch, -1)

    with :ok <- manifest(opts),
         :ok <- check_epoch(candidate, last_epoch),
         :ok <- check_gamma_ep(candidate),
         :ok <- check_queue(candidate),
         :ok <- check_profile(candidate),
         {:ok, verdict} <- ring0(candidate),
         :ok <- check_receipt(verdict, hook, candidate) do
      {verdict, %{hook: Map.get(hook, :id), epoch: candidate.epoch}}
    else
      {:error, code} -> {:refuse, %{hook: Map.get(hook, :id), code: code}}
    end
  end

  # Fail-closed explore hold: `:gamma_ep` and `:req_gamma` must be non-negative integers and
  # `:explore` a boolean when present (omission means `0` / `false`). Any malformed value
  # refuses `0xE550`, and explore intent (`explore: true` or `req_gamma > 0`) refuses while
  # `gamma_ep == 0`.
  defp check_gamma_ep(cand) do
    gamma = Map.get(cand, :gamma_ep, 0)
    # an explicit `req_gamma: nil` means "no explore request" (same as omission)
    req = Map.get(cand, :req_gamma, 0)
    req = if is_nil(req), do: 0, else: req
    explore = Map.get(cand, :explore, false)

    cond do
      not (is_integer(gamma) and gamma >= 0) -> {:error, 0xE550}
      not (is_integer(req) and req >= 0) -> {:error, 0xE550}
      not is_boolean(explore) -> {:error, 0xE550}
      gamma == 0 and (req > 0 or explore) -> {:error, 0xE550}
      true -> :ok
    end
  end

  @doc """
  Evaluate then enforce.

  Ring 1 refusals (`{:refuse, %{code: _}}`) short-circuit unchanged without running enforcement.
  On `:admit`, `:block` refuses with `%{hook: _, epoch: _, reason: :blocked_by_hook_mode}`,
  `:repair` enforces `candidate.delta` (at most 8 triples), and `:annotate`, `:saga_rollback`,
  and `:quarantine` route through `Enforcement.enforce/2`. On Ring 0 `:partial` or `:refuse`
  outcomes without `:code`, `:repair` refuses (`:repair_requires_admit`) while `:block`,
  `:annotate`, `:saga_rollback`, and `:quarantine` route through `Enforcement.enforce/2`.

  Every enforced `{:ok, out}` outcome across `:admit`, `:partial`, and Ring 0 `:refuse`
  returns `{verdict, detail |> then(&Map.merge(out, &1)) |> Map.put(:enforcement, out)}`,
  preserving `:hook` and `:epoch` from `detail` alongside top-level `:mode`, `:delta`,
  `:mutated`, mode-specific keys from `out`, and `:enforcement` (`out`). Enforcement-boundary
  refusals return `{:refuse, Map.put(detail, :enforcement_error, reason)}` (except `:admit`
  with `:block`, which returns `reason: :blocked_by_hook_mode`).
  """
  @spec dispatch(map(), map(), keyword()) :: {verdict(), map()}
  def dispatch(hook, candidate, opts \\ []) do
    case evaluate(hook, candidate, opts) do
      {:admit, detail} ->
        admit_enforcement(hook, candidate, detail)

      {:refuse, %{code: _} = detail} ->
        {:refuse, detail}

      {verdict, detail} ->
        case Map.get(hook, :mode) do
          :repair ->
            {:refuse, Map.put(detail, :enforcement_error, :repair_requires_admit)}

          mode when mode in [:block, :annotate, :saga_rollback, :quarantine] ->
            case enforce_with_keyword_opts(mode, candidate) do
              {:ok, out} -> enforced_outcome(verdict, detail, out)
              {:error, code} -> {:refuse, Map.put(detail, :enforcement_error, code)}
            end

          _mode ->
            {:refuse, Map.put(detail, :enforcement_error, :unknown_mode)}
        end
    end
  end

  @doc """
  Anti-vacuity gate (`0xE812` `VACUOUS_TEST`): a witness is valid only if the positive gate exited `0`, the
  paired Red Witness exited non-zero with zero state mutation, and collaborators are real.
  """
  @spec check_witness(map()) :: :ok | {:error, 0xE812}
  def check_witness(%{positive_exit: 0, red_exit: red, mutated: false, collaborators: :real})
      when is_integer(red) and red != 0,
      do: :ok

  def check_witness(_), do: {:error, 0xE812}

  @doc """
  Seed material that a `:admit` receipt must be sealed over: it binds the receipt to
  `(hook id, epoch, verdict)`, so a self-sealed or replayed envelope for another hook, epoch
  or verdict is refused instead of laundering a caller-supplied `ring0_verdict`.
  """
  @spec verdict_seed(binary(), non_neg_integer(), verdict()) :: binary()
  def verdict_seed(hook_id, epoch, verdict)
      when is_binary(hook_id) and is_integer(epoch) and epoch >= 0 and
             verdict in [:admit, :partial, :refuse] do
    IO.iodata_to_binary([
      "ash_pplan/ring0/v1",
      0,
      hook_id,
      0,
      Integer.to_string(epoch),
      0,
      Atom.to_string(verdict)
    ])
  end

  @doc "SHA-512 digest of `verdict_seed/3` (the `expected_seed_digest` for `PccfV2Gate.verify/2`)."
  @spec verdict_seed_digest(binary(), non_neg_integer(), verdict()) :: binary()
  def verdict_seed_digest(hook_id, epoch, verdict),
    do: :crypto.hash(:sha512, verdict_seed(hook_id, epoch, verdict))

  # On :admit the registered mode governs (pinned at dispatch/3): :repair applies the
  # bounded CONSTRUCT8 delta; :annotate/:saga_rollback/:quarantine route through their
  # Enforcement paths; :block refuses with no delta and no mutation.
  defp admit_enforcement(hook, candidate, detail) do
    case Map.get(hook, :mode) do
      :repair ->
        case Map.fetch(candidate, :delta) do
          :error ->
            # strict contract: a repair-mode admit carries an explicit bounded delta
            {:refuse, Map.put(detail, :enforcement_error, :missing_delta)}

          {:ok, delta} ->
            case Enforcement.enforce(:repair, triples: delta) do
              {:ok, out} -> enforced_outcome(:admit, detail, out)
              {:error, code} -> {:refuse, Map.put(detail, :enforcement_error, code)}
            end
        end

      :block ->
        # construction is not actuation: block yields a refusal payload, never a mutation
        {:refuse, %{hook: detail.hook, epoch: detail.epoch, reason: :blocked_by_hook_mode}}

      mode when mode in [:annotate, :saga_rollback, :quarantine] ->
        case enforce_with_keyword_opts(mode, candidate) do
          {:ok, out} -> enforced_outcome(:admit, detail, out)
          {:error, code} -> {:refuse, Map.put(detail, :enforcement_error, code)}
        end

      _mode ->
        {:refuse, Map.put(detail, :enforcement_error, :unknown_mode)}
    end
  end

  defp enforced_outcome(verdict, detail, out) do
    {verdict, detail |> then(&Map.merge(out, &1)) |> Map.put(:enforcement, out)}
  end

  defp enforce_with_keyword_opts(mode, candidate) do
    enforcement = Map.get(candidate, :enforcement, [])

    if Keyword.keyword?(enforcement) do
      Enforcement.enforce(mode, enforcement)
    else
      {:error, :malformed_enforcement}
    end
  end

  # -- registration checks ---------------------------------------------------

  defp check_iri(iri) do
    if iri in @allowed_hook_iris, do: :ok, else: {:error, 0xE301}
  end

  defp check_engines(:ring0, engines) do
    cond do
      engines == [] -> {:error, 0xE304}
      not Enum.all?(engines, &is_binary/1) -> {:error, :malformed_hook}
      Enum.any?(engines, &(&1 not in @ring0_engines)) -> {:error, 0xE304}
      true -> :ok
    end
  end

  defp check_engines(:ring1, engines) do
    if engines != [] and Enum.all?(engines, &(is_binary(&1) and byte_size(&1) > 0)),
      do: :ok,
      else: {:error, :malformed_hook}
  end

  defp check_ticks(t) when t >= 0 and t <= @max_ticks, do: :ok
  defp check_ticks(_), do: {:error, 0xE20D}

  defp check_mode(mode) do
    if mode in Enforcement.modes(), do: :ok, else: {:error, :unknown_mode}
  end

  defp check_ui(ui) when is_map(ui) do
    literals = Map.get(ui, :literals, [])
    targets = Map.get(ui, :targets, [])

    with :ok <- check_literals(literals),
         :ok <- check_targets(targets),
         :ok <- check_renderer(Map.get(ui, :renderer)) do
      cond do
        Enum.any?(literals, &literal?/1) ->
          {:error, :str_literal_forbidden}

        Enum.any?(targets, fn {w, h} -> min(w, h) < @statutory_floor_px end) ->
          {:error, :target_below_statutory_floor}

        true ->
          below_house = Enum.any?(targets, fn {w, h} -> min(w, h) < @house_floor_px end)
          {:ok, if(below_house, do: [:below_house_floor_48px], else: [])}
      end
    end
  end

  defp check_ui(_), do: {:error, :malformed_hook}

  defp check_literals(literals) do
    if Enum.all?(literals, &is_binary/1), do: :ok, else: {:error, :non_binary_literal}
  end

  defp check_targets(targets) do
    if Enum.all?(targets, &target?/1), do: :ok, else: {:error, :malformed_target}
  end

  defp target?({w, h}) when is_integer(w) and is_integer(h), do: true
  defp target?(_), do: false

  defp check_renderer(nil), do: :ok

  defp check_renderer(r) when is_atom(r), do: check_renderer(Atom.to_string(r))

  defp check_renderer(r) when is_binary(r) do
    normalized = r |> String.trim() |> String.downcase()

    if normalized in @allowed_renderers,
      do: :ok,
      else: {:error, :normative_gpu_ui_forbidden}
  end

  defp check_renderer(_), do: {:error, :malformed_renderer}

  defp literal?(s) do
    folded = String.downcase(s)
    Enum.any?(@literal_markers, &String.contains?(folded, &1)) or Regex.match?(@html_tag, s)
  end

  # -- evaluation checks -----------------------------------------------------

  defp manifest(opts) do
    if Keyword.get(opts, :verify_manifest, true) === true do
      case Manifest.verify(Keyword.take(opts, [:manifest_path, :root])) do
        {:ok, _} -> :ok
        {:error, code} -> {:error, code}
      end
    else
      {:error, :manifest_verification_required}
    end
  end

  defp check_epoch(%{epoch: e}, last)
       when is_integer(e) and is_integer(last) and last >= 0 and e > last,
       do: :ok

  defp check_epoch(_, _), do: {:error, 0xE201}

  defp check_queue(%{queue_bytes: q}) when is_integer(q) and q >= 0 and q <= @max_queue_bytes,
    do: :ok

  defp check_queue(_), do: {:error, 0xE210}

  defp check_profile(%{profile: p, primitives: prims}) when is_list(prims) do
    with :ok <- PccfV2Gate.check_mix(List.wrap(p)) do
      PccfV2Gate.check_profile(hd(List.wrap(p)), prims)
    end
  end

  defp check_profile(_), do: {:error, 0xE820}

  defp ring0(%{ring0_verdict: v}) when v in [:admit, :partial, :refuse], do: {:ok, v}
  defp ring0(_), do: {:error, 0xE812}

  defp check_receipt(:admit, %{id: id}, %{receipt: r, epoch: epoch})
       when is_binary(id) and is_integer(epoch) and epoch >= 0 do
    case PccfV2Gate.verify(r, verdict_seed_digest(id, epoch, :admit)) do
      {:ok, _} -> :ok
      {:error, code} -> {:error, code}
    end
  end

  defp check_receipt(:admit, _, _), do: {:error, 0xE607}
  defp check_receipt(_, _, _), do: :ok
end
