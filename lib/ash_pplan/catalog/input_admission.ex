defmodule AshPPlan.Catalog.InputAdmission do
  @moduledoc """
  Runtime court that admits a step's bound inputs against typed variable laws.

  The generated catalog (`AshPPlan.Catalog.Plan`) carries bare input IRIs and
  `AshPPlan.Compiler` checks topology only. This module is the missing runtime
  half: given a `spec` describing each variable's laws, `admit/3` either returns
  `:ok` or a typed refusal listing every violated law. It is pure: no process
  state, no side effects, string patterns compiled once per call.

  ## Laws

    * `:required_missing` — `required: true` and the variable is absent
    * `:type` — value does not match `:integer | :string | :uuid | :boolean | :enum`
    * `:min` / `:max` — integer bounds, inclusive
    * `:min_length` — minimum string length (`String.length(v) >= min_length`)
    * `:pattern` — string does not match the regex (anchored strictly without trailing newline bypass)
    * `:enum` — value not in `values`
    * `:has_value` — value does not equal `has_value`
    * `:invalid_spec` — unknown `var_spec` key, invalid constraint/type, or missing/empty `:values` on `:enum`
    * `:ambiguous_key` — both string and atom keys are present for the same variable in `input`

  Input keys may be strings or atoms; spec keys are strings.

  ## Pattern guard

  Patterns over 256 bytes, or containing a nested quantifier such as `(a+)+`, `(a*)*`,
  `(?:ab+)+`, are refused as `:invalid_pattern`. Groups whose body begins with a
  delimiter that never recurs in the body (`([.][A-Za-z][A-Za-z0-9_]*)+`,
  `[a-z]+(-[a-z]+)*`) are linear and admitted. Matching runs under a 100ms deadline;
  a match that exceeds it (including because of scheduler load) is reported as
  `:invalid_spec`, not as a `:pattern` violation.

  ## Examples

      iex> spec = %{"count" => %{type: :integer, required: true, min: 1, max: 10}}
      iex> AshPPlan.Catalog.InputAdmission.admit("step", %{"count" => 5}, spec)
      :ok

      iex> spec = %{"count" => %{type: :integer, required: true, min: 1, max: 10}}
      iex> AshPPlan.Catalog.InputAdmission.admit("step", %{count: 11}, spec)
      {:error, {:input_refused, [%{var: "count", law: :max, got: 11}]}}

      iex> spec = %{"id" => %{type: :uuid, required: true}}
      iex> AshPPlan.Catalog.InputAdmission.admit("step", %{}, spec)
      {:error, {:input_refused, [%{var: "id", law: :required_missing, got: nil}]}}

      iex> spec = %{"id" => %{type: :uuid}}
      iex> AshPPlan.Catalog.InputAdmission.admit("step", %{"id" => "not-a-uuid"}, spec)
      {:error, {:input_refused, [%{var: "id", law: :type, got: "not-a-uuid"}]}}

      iex> spec = %{"ok" => %{type: :boolean}}
      iex> AshPPlan.Catalog.InputAdmission.admit("step", %{"ok" => "true"}, spec)
      :ok

      iex> spec = %{"mode" => %{type: :enum, values: ["fast", "slow"]}}
      iex> AshPPlan.Catalog.InputAdmission.admit("step", %{"mode" => "medium"}, spec)
      {:error, {:input_refused, [%{var: "mode", law: :enum, got: "medium"}]}}

      iex> spec = %{"code" => %{type: :string, pattern: "^[A-Z]{3}$"}}
      iex> AshPPlan.Catalog.InputAdmission.admit("step", %{"code" => "abc"}, spec)
      {:error, {:input_refused, [%{var: "code", law: :pattern, got: "abc"}]}}

      iex> spec = %{"kind" => %{type: :string, has_value: "intake"}}
      iex> AshPPlan.Catalog.InputAdmission.admit("step", %{"kind" => "intake"}, spec)
      :ok

  """

  defmodule Refused do
    @moduledoc "Raised by `AshPPlan.Catalog.InputAdmission.admit!/3` on refusal."
    defexception [:step_iri, :violations]

    @impl true
    def message(%{step_iri: step_iri, violations: violations}) do
      laws = Enum.map_join(violations, ", ", fn %{var: v, law: l} -> "#{v}:#{l}" end)
      "input refused for step #{step_iri}: #{laws}"
    end
  end

  @type var_type :: :integer | :string | :uuid | :boolean | :enum

  @type var_spec :: %{
          required(:type) => var_type(),
          optional(:required) => boolean(),
          optional(:min) => integer() | nil,
          optional(:max) => integer() | nil,
          optional(:min_length) => non_neg_integer() | nil,
          optional(:pattern) => Regex.t() | String.t() | nil,
          optional(:values) => [String.t()] | nil,
          optional(:has_value) => term() | nil
        }

  @type spec :: %{optional(String.t()) => var_spec()}

  @type law ::
          :required_missing
          | :type
          | :min
          | :max
          | :min_length
          | :pattern
          | :enum
          | :has_value
          | :invalid_spec
          | :ambiguous_key

  @type violation :: %{var: String.t(), law: law(), got: term()}

  @allowed_spec_keys [:type, :required, :min, :max, :min_length, :pattern, :values, :has_value]
  @allowed_types [:integer, :string, :uuid, :boolean, :enum]

  @uuid_pattern ~r/\A[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\z/

  @doc """
  Canonical 8-variable `WorkOrderLifecycle` input specification derived from
  `ontology.ttl` (`ap:InputVariable`) and `ontology/shapes.ttl`
  (`ap:WorkOrderInputPayloadShape`).
  """
  @spec work_order_input_spec() :: spec()
  def work_order_input_spec do
    %{
      "nte_cents" => %{type: :integer, required: true, min: 1},
      "quote_minutes" => %{type: :integer, required: false, min: 1},
      "trade" => %{type: :string, required: true, min_length: 1},
      "client_id" => %{type: :uuid, required: true},
      "provider_id" => %{type: :uuid, required: false},
      "site_id" => %{type: :uuid, required: false},
      "tenant_id" => %{type: :string, required: true, min_length: 1},
      "provenance" => %{
        type: :enum,
        required: true,
        values: ["real", "simulated", "stub", "pdf_ingest"]
      }
    }
  end

  @doc """
  Admits `input` for `step_iri` against `spec`.

  Returns `:ok` or `{:error, {:input_refused, violations}}`. Violations are
  ordered by spec variable name so the refusal is deterministic.

      iex> AshPPlan.Catalog.InputAdmission.admit("s", %{}, %{})
      :ok

      iex> spec = %{"n" => %{type: :integer, min: 0}}
      iex> AshPPlan.Catalog.InputAdmission.admit("s", %{"n" => "3"}, spec)
      {:error, {:input_refused, [%{var: "n", law: :type, got: "3"}]}}

  """
  @spec admit(String.t(), map(), spec()) :: :ok | {:error, {:input_refused, [violation()]}}
  def admit(step_iri, input, spec)
      when is_binary(step_iri) and is_map(input) and not is_struct(input) and is_map(spec) and
             not is_struct(spec) do
    violations =
      spec
      |> Enum.sort_by(fn {name, _} -> {is_binary(name), spec_key_label(name)} end)
      |> Enum.flat_map(fn {name, var_spec} -> admit_entry(name, input, var_spec) end)

    case violations do
      [] -> :ok
      violations -> {:error, {:input_refused, violations}}
    end
  end

  def admit(step_iri, _input, spec)
      when is_binary(step_iri) and (not is_map(spec) or is_struct(spec)) do
    {:error, {:input_refused, [violation("__spec__", :invalid_spec, spec)]}}
  end

  def admit(step_iri, input, spec)
      when is_binary(step_iri) and (not is_map(input) or is_struct(input)) and is_map(spec) and
             not is_struct(spec) do
    {:error, {:input_refused, [violation("__input__", :type, input)]}}
  end

  @doc """
  Like `admit/3` but raises `AshPPlan.Catalog.InputAdmission.Refused`.

      iex> AshPPlan.Catalog.InputAdmission.admit!("s", %{"n" => 1}, %{"n" => %{type: :integer}})
      :ok

      iex> try do
      ...>   AshPPlan.Catalog.InputAdmission.admit!("s", %{}, %{"n" => %{type: :integer, required: true}})
      ...> rescue
      ...>   e in AshPPlan.Catalog.InputAdmission.Refused -> e.violations
      ...> end
      [%{var: "n", law: :required_missing, got: nil}]

  """
  @spec admit!(String.t(), map(), spec()) :: :ok
  def admit!(step_iri, input, spec) do
    case admit(step_iri, input, spec) do
      :ok ->
        :ok

      {:error, {:input_refused, violations}} ->
        raise Refused, step_iri: step_iri, violations: violations
    end
  end

  # -- variable laws -------------------------------------------------------

  defp admit_entry(name, _input, _var_spec) when not is_binary(name) do
    [violation(spec_key_label(name), :invalid_spec, {:invalid_var_name, name})]
  end

  defp admit_entry(name, input, var_spec) do
    case validate_var_spec(var_spec) do
      :ok ->
        admit_var(name, fetch(input, name), var_spec)

      {:error, reason} ->
        [violation(name, :invalid_spec, reason)]
    end
  end

  defp spec_key_label(name) when is_binary(name), do: name
  defp spec_key_label(name) when is_atom(name), do: Atom.to_string(name)
  defp spec_key_label(name), do: inspect(name)

  defp validate_var_spec(var_spec) when not is_map(var_spec) or is_struct(var_spec),
    do: {:error, var_spec}

  defp validate_var_spec(var_spec) do
    unknown_keys = Map.keys(var_spec) -- @allowed_spec_keys

    cond do
      unknown_keys != [] ->
        {:error, {:unknown_keys, Enum.sort(unknown_keys)}}

      Map.get(var_spec, :type) not in @allowed_types ->
        {:error, {:invalid_type, Map.get(var_spec, :type)}}

      Map.has_key?(var_spec, :required) and not is_boolean(var_spec.required) ->
        {:error, {:invalid_required, var_spec.required}}

      Map.has_key?(var_spec, :min) and
          not (is_nil(var_spec.min) or is_integer(var_spec.min)) ->
        {:error, {:invalid_min, var_spec.min}}

      Map.has_key?(var_spec, :max) and
          not (is_nil(var_spec.max) or is_integer(var_spec.max)) ->
        {:error, {:invalid_max, var_spec.max}}

      Map.has_key?(var_spec, :min_length) and
          not (is_nil(var_spec.min_length) or
                   (is_integer(var_spec.min_length) and var_spec.min_length >= 0)) ->
        {:error, {:invalid_min_length, var_spec.min_length}}

      var_spec.type == :enum and not valid_enum_values?(Map.get(var_spec, :values)) ->
        {:error, {:invalid_enum_values, Map.get(var_spec, :values)}}

      Map.has_key?(var_spec, :values) and not is_nil(var_spec.values) and
          not valid_enum_values?(var_spec.values) ->
        {:error, {:invalid_enum_values, var_spec.values}}

      Map.has_key?(var_spec, :pattern) and not is_nil(var_spec.pattern) and
          not valid_pattern?(var_spec.pattern) ->
        {:error, {:invalid_pattern, var_spec.pattern}}

      true ->
        :ok
    end
  end

  defp valid_enum_values?(values),
    do: is_list(values) and values != [] and Enum.all?(values, &is_binary/1)

  defp valid_pattern?(pattern) do
    case compile_pattern(pattern) do
      {:ok, _re} -> true
      :error -> false
    end
  end

  defp admit_var(name, {:ambiguous, values}, _var_spec) do
    [violation(name, :ambiguous_key, values)]
  end

  defp admit_var(name, :absent, var_spec) do
    if Map.get(var_spec, :required, false),
      do: [violation(name, :required_missing, nil)],
      else: []
  end

  defp admit_var(name, {:present, value}, var_spec) do
    case type_ok?(Map.fetch!(var_spec, :type), value, var_spec) do
      false ->
        [violation(name, :type, value)]

      true ->
        value = normalize(Map.fetch!(var_spec, :type), value)

        [
          check_min(var_spec, value),
          check_max(var_spec, value),
          check_min_length(var_spec, value),
          check_pattern(var_spec, value),
          check_enum(var_spec, value),
          check_has_value(var_spec, value)
        ]
        |> Enum.flat_map(fn
          :ok -> []
          {:violation, law, got} -> [violation(name, law, got)]
        end)
    end
  end

  defp type_ok?(:integer, v, _), do: is_integer(v)
  defp type_ok?(:string, v, _), do: is_binary(v)

  defp type_ok?(:uuid, v, _),
    do: is_binary(v) and byte_size(v) == 36 and Regex.match?(@uuid_pattern, v)

  defp type_ok?(:boolean, v, _), do: v in [true, false, "true", "false"]

  defp type_ok?(:enum, v, _),
    do: is_binary(v) or (is_atom(v) and not is_nil(v) and not is_boolean(v))

  defp type_ok?(_, _, _), do: false

  defp normalize(:boolean, "true"), do: true
  defp normalize(:boolean, "false"), do: false
  defp normalize(:enum, v) when is_atom(v) and not is_nil(v), do: Atom.to_string(v)
  defp normalize(_, v), do: v

  defp check_min(%{min: min}, v) when is_integer(min) and is_integer(v) and v < min,
    do: {:violation, :min, v}

  defp check_min(_, _), do: :ok

  defp check_max(%{max: max}, v) when is_integer(max) and is_integer(v) and v > max,
    do: {:violation, :max, v}

  defp check_max(_, _), do: :ok

  defp check_min_length(%{min_length: min_len}, v)
       when is_integer(min_len) and min_len >= 0 and is_binary(v) do
    if String.length(v) >= min_len, do: :ok, else: {:violation, :min_length, v}
  end

  defp check_min_length(_, _), do: :ok

  defp check_pattern(%{pattern: pattern}, v) when not is_nil(pattern) and is_binary(v) do
    case compile_pattern(pattern) do
      {:ok, re} ->
        case bounded_match(re, v) do
          {:ok, true} -> :ok
          {:ok, false} -> {:violation, :pattern, v}
          :timeout -> {:violation, :invalid_spec, {:invalid_pattern, pattern}}
        end

      :error ->
        {:violation, :invalid_spec, {:invalid_pattern, pattern}}
    end
  end

  defp check_pattern(_, _), do: :ok

  defp check_enum(%{values: values}, v) when is_list(values) do
    if v in values, do: :ok, else: {:violation, :enum, v}
  end

  defp check_enum(_, _), do: :ok

  defp check_has_value(%{has_value: expected}, v) when not is_nil(expected) do
    if v == expected, do: :ok, else: {:violation, :has_value, v}
  end

  defp check_has_value(_, _), do: :ok

  @max_pattern_bytes 256
  @match_deadline_ms 100
  # Conservative ReDoS shape: a group whose body ends in a quantifier, itself quantified.
  # Captures the group body (without an optional `?:`). A match is refused unless the body
  # starts with a mandatory delimiter that never recurs in the rest of the body (see
  # `delimited_body?/1`), which keeps `([.][A-Za-z][A-Za-z0-9_]*)+` and `(-[a-z]+)*` linear.
  @nested_quantifier ~r/\((?:\?:)?((?:[^()\\]|\\.)*[+*](?:[^()\\]|\\.)*)\)[+*]/

  defp compile_pattern(%Regex{source: source, opts: opts}) do
    if safe_source?(source),
      do: compile_anchored(source, List.delete(opts, :multiline)),
      else: :error
  end

  defp compile_pattern(source) when is_binary(source) do
    if safe_source?(source), do: compile_anchored(source, []), else: :error
  end

  defp compile_pattern(_), do: :error

  defp safe_source?(source) do
    byte_size(source) <= @max_pattern_bytes and
      @nested_quantifier
      |> Regex.scan(source, capture: :all_but_first)
      |> Enum.all?(fn [body] -> delimited_body?(body) end)
  end

  # Body is safe only when it has no alternation, begins with a punctuation delimiter
  # (literal, escaped, or single-char bracket class), and that char never appears later.
  defp delimited_body?(body) do
    if String.contains?(body, "|") do
      false
    else
      case delimiter_split(body) do
        {d, rest} ->
          rest = Regex.replace(~r/[A-Za-z0-9]-[A-Za-z0-9]/, rest, "")
          not String.contains?(rest, d)

        :none ->
          false
      end
    end
  end

  @delim ~r/\A(?:\\([^A-Za-z0-9])|\[([^\]\\A-Za-z0-9^-])\]|([^A-Za-z0-9.\[\\^$|?*+{}()\s]))/

  defp delimiter_split(body) do
    case Regex.run(@delim, body) do
      [whole | caps] ->
        d = Enum.find(caps, &(&1 != ""))
        {d, binary_part(body, byte_size(whole), byte_size(body) - byte_size(whole))}

      nil ->
        :none
    end
  end

  defp bounded_match(re, v) do
    task = Task.async(fn -> Regex.match?(re, v) end)

    case Task.yield(task, @match_deadline_ms) || Task.shutdown(task, :brutal_kill) do
      {:ok, result} -> {:ok, result}
      _ -> :timeout
    end
  end

  defp compile_anchored(source, opts) do
    strict_opts = Enum.uniq([:dollar_endonly | opts])

    with {:ok, _raw} <- Regex.compile(source, strict_opts) do
      if :extended in strict_opts do
        compile_regex("\\A(?:#{source}\n)\\z", strict_opts)
      else
        case compile_regex("\\A(?:#{source})\\z", strict_opts) do
          {:ok, re} -> {:ok, re}
          :error -> compile_regex("\\A(?:#{source}\n)\\z", strict_opts)
        end
      end
    else
      {:error, _} -> :error
    end
  end

  defp compile_regex(pattern, opts) do
    case Regex.compile(pattern, opts) do
      {:ok, re} -> {:ok, re}
      {:error, _} -> :error
    end
  end

  defp violation(var, law, got), do: %{var: var, law: law, got: got}

  # -- key access (string or atom keys) --------------------------------------

  defp fetch(input, name) do
    has_string? = Map.has_key?(input, name)

    case existing_atom(name) do
      {:ok, atom_key} ->
        has_atom? = Map.has_key?(input, atom_key)

        cond do
          has_string? and has_atom? ->
            {:ambiguous, %{string: Map.fetch!(input, name), atom: Map.fetch!(input, atom_key)}}

          has_string? ->
            {:present, Map.fetch!(input, name)}

          has_atom? ->
            {:present, Map.fetch!(input, atom_key)}

          true ->
            :absent
        end

      :error ->
        if has_string?, do: {:present, Map.fetch!(input, name)}, else: :absent
    end
  end

  defp existing_atom(name) do
    # String.to_existing_atom avoids minting atoms from untrusted input.
    {:ok, String.to_existing_atom(name)}
  rescue
    ArgumentError -> :error
  end
end
