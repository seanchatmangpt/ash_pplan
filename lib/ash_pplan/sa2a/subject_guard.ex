defmodule AshPPlan.SA2A.SubjectGuard do
  @moduledoc """
  Exact caller-subject preservation for owner-side SA2A planner candidates.
  """

  alias AshPPlan.SA2A.Refusal

  # a subject is an identity term: an atom or binary. Numbers, tuples, pids,
  # refs, fns and other garbage are refused, never admitted as identity.
  def fetch(%{subject: subject})
      when is_atom(subject) and not is_nil(subject) and not is_boolean(subject),
      do: {:ok, subject}

  def fetch(%{subject: subject}) when is_binary(subject) do
    if String.trim(subject) != "",
      do: {:ok, subject},
      else: {:error, Refusal.new(:missing_subject)}
  end

  def fetch(_), do: {:error, Refusal.new(:missing_subject)}

  def preserve(subject, %{subject: subject} = candidate), do: {:ok, candidate}

  def preserve(subject, candidate) when is_map(candidate),
    do:
      {:error,
       Refusal.new(:planner_refused, {:subject_drift, subject, Map.get(candidate, :subject)})}

  # Totality: a non-map candidate is not a carrier of any subject at all — it is
  # refused with the same typed code as a missing subject, never a
  # FunctionClauseError.
  def preserve(_subject, _candidate), do: {:error, Refusal.new(:missing_subject)}
end
