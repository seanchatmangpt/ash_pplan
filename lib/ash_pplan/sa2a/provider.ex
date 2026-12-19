defmodule AshPPlan.SA2A.Capability do
  @moduledoc """
  Planner capabilities exposed to the SA2A thin waist.

  These are construction capabilities only. They carry neither runtime
  authority nor DO standing.
  """

  @supported [:fond, :powl]

  def supported, do: @supported
  def supports?(formalism), do: formalism in @supported

  def descriptor(formalism) when formalism in @supported do
    %{
      formalism: formalism,
      authority: :none,
      standing: :candidate,
      select: true,
      construct: true,
      do: false
    }
  end
end

defmodule AshPPlan.SA2A.PolicyCandidate do
  @moduledoc """
  Owner-side SA2A candidate manufacture over AshPPlan's admitted FOND and
  P-PLAN primitives. No execution or authority is performed here.
  """

  alias AshPPlan.SA2A.{Refusal, SubjectGuard}

  def fond(request, opts \\ []) do
    # hostile opts (nil, binaries, maps) are normalized so Keyword.get/3 never raises
    opts = if is_list(opts), do: opts, else: []

    with {:ok, subject} <- SubjectGuard.fetch(request),
         {:ok, domain} <- fetch(request, :domain, :missing_domain),
         {:ok, initial} <- fetch(request, :initial, :missing_initial),
         {:ok, selected} <-
           AshPPlan.select_policy(domain, initial, Keyword.get(opts, :policy_opts, [])) do
      candidate = %{
        subject: subject,
        formalism: :fond,
        authority: :none,
        standing: :candidate,
        mode: selected.mode,
        policy: selected.policy,
        validation: selected.validation,
        planner_subject: selected.subject,
        attempts: Map.get(selected, :attempts, [])
      }

      SubjectGuard.preserve(subject, candidate)
    else
      {:error, %{code: _} = refusal} -> {:error, refusal}
      {:error, reason} -> {:error, Refusal.new(:planner_refused, reason)}
    end
  end

  def powl(request, _opts \\ []) do
    with {:ok, subject} <- SubjectGuard.fetch(request),
         {:ok, plan_iri} <- fetch_binary(request, :plan_iri, :missing_plan_iri),
         %{} = plan <- AshPPlan.plan(plan_iri) do
      SubjectGuard.preserve(subject, %{
        subject: subject,
        formalism: :powl,
        authority: :none,
        standing: :candidate,
        plan_iri: plan_iri,
        plan: plan
      })
    else
      nil -> {:error, Refusal.new(:plan_not_found, Map.get(request, :plan_iri))}
      {:error, %{code: _} = refusal} -> {:error, refusal}
    end
  end

  defp fetch_binary(map, key, code) do
    with {:ok, value} <- fetch(map, key, code) do
      if is_binary(value), do: {:ok, value}, else: {:error, Refusal.new(code, value)}
    end
  end

  defp fetch(map, key, code) do
    case Map.fetch(map, key) do
      {:ok, value} when not is_nil(value) -> {:ok, value}
      _ -> {:error, Refusal.new(code)}
    end
  end
end

defmodule AshPPlan.SA2A.Provider do
  @moduledoc """
  Owner-side provider surface consumed by AshA2A.Replan.Port.AshPPlan.

  The adapter constructs planner candidates only. It never executes Reactor,
  resumes continuations, schedules jobs, or grants authority.

  Exports `supports?/1` and `propose/2`. `propose/2` returns either
  `{:ok, candidate}` with `authority: :none` and `standing: :candidate`, or
  `{:error, %{code: code, detail: detail, authority: :none}}` where `code` is
  one of the closed `AshPPlan.SA2A.Refusal.codes/0`. Consumer-side
  consequence-kernel refusal codes are not owned here.

  `propose/2` is total: hostile requests, unknown formalisms and garbage
  opts always return a refusal with a closed code; they never raise.
  """

  alias AshPPlan.SA2A.{Capability, PolicyCandidate, Refusal}

  def supports?(formalism), do: Capability.supports?(formalism)

  def propose(%{formalism: :fond} = request, opts),
    do: valid_opts(opts, request, &PolicyCandidate.fond/2)

  def propose(%{formalism: :powl} = request, opts),
    do: valid_opts(opts, request, &PolicyCandidate.powl/2)

  def propose(%{formalism: formalism}, _opts),
    do: {:error, Refusal.new(:unsupported_formalism, formalism)}

  def propose(_request, _opts),
    do: {:error, Refusal.new(:unsupported_formalism, nil)}

  defp valid_opts(opts, request, fun) when is_list(opts) do
    if Keyword.keyword?(opts) do
      fun.(request, opts)
    else
      {:error, Refusal.new(:planner_refused, {:invalid_opts, opts})}
    end
  end

  defp valid_opts(opts, _request, _fun),
    do: {:error, Refusal.new(:planner_refused, {:invalid_opts, opts})}
end
