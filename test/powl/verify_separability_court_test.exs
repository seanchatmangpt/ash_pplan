defmodule AshPPlan.POWL.VerifySeparabilityCourtSteps do
  @moduledoc false

  defmodule Noop do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(_args, _ctx, _opts), do: {:ok, :done}
  end

  defmodule Child do
    @moduledoc false
    use Reactor
    step :inner, AshPPlan.POWL.VerifySeparabilityCourtSteps.Noop
  end

  defmodule PowlChild do
    @moduledoc false
    use Reactor, extensions: [Ash.Reactor, AshPPlan.POWL.Extension]

    powl do
      kind :partial_order
    end

    step :inner, AshPPlan.POWL.VerifySeparabilityCourtSteps.Noop
  end
end

defmodule AshPPlan.POWL.VerifySeparabilityCourtTest do
  @moduledoc """
  Court for `AshPPlan.POWL.Verifiers.VerifySeparability`, driven through the real
  Spark compile path: every case compiles a real `use Reactor` module carrying
  `AshPPlan.POWL.Extension` via `Code.compile_string/1`. `GenerateModel` re-runs the
  verifier in the transformer phase, so a violation is a raised compile error.

  Each kind (`:partial_order`, `:choice_graph`, `:loop`) has a compiling control and
  falsifiers that differ from it by one violated property. Message assertions are
  anchored on node names (not single letters) taken from the verifier's own format
  strings. A multi-fault module per kind asserts the exact violation count parsed
  from the combined error header (`count: 1` means no combined header).
  """

  use ExUnit.Case, async: true

  # Every case compiles a real Spark/Reactor module (0.2-0.6s each); module names
  # are unique per call so the file is async-safe, but the cost belongs to the
  # slow tier.
  @moduletag :slow

  alias AshPPlan.POWL.VerifySeparabilityCourtSteps, as: S

  defp compile_reactor(body) do
    mod = Module.concat(__MODULE__, "R#{System.unique_integer([:positive])}")

    Code.compile_string("""
    defmodule #{inspect(mod)} do
      use Reactor, extensions: [Ash.Reactor, AshPPlan.POWL.Extension]
      #{body}
    end
    """)

    mod
  end

  # Returns {:raised, message} | {:ok, module}.
  defp attempt(body) do
    ExUnit.CaptureIO.capture_io(:stderr, fn ->
      send(self(), {:result, do_attempt(body)})
    end)

    receive do
      {:result, result} -> result
    end
  end

  # Only a verifier refusal is a refusal: a `Spark.Error.DslError` whose module is the
  # reactor under test (the verifier stamps `cfg.module`), or a compile error that
  # carries the POWL verifier text. Any other exception (syntax error, undefined
  # function, wrong DSL option) propagates and fails the test loudly.
  defp do_attempt(body) do
    {:ok, compile_reactor(body)}
  rescue
    e in Spark.Error.DslError ->
      if String.starts_with?(inspect(e.module), inspect(__MODULE__)) do
        {:raised, Exception.message(e)}
      else
        reraise e, __STACKTRACE__
      end

    e in CompileError ->
      if Exception.message(e) =~ "POWL 2.0 separability verification failed" do
        {:raised, Exception.message(e)}
      else
        reraise e, __STACKTRACE__
      end
  end

  defp compiles!(body) do
    assert {:ok, mod} = attempt(body), "control should compile: #{body}"
    mod
  end

  # `count:` is the exact number of violations (1 when the error has no combined header).
  defp refused!(body, fragments, opts \\ []) do
    assert {:raised, msg} = attempt(body), "expected compile refusal for: #{body}"

    for fragment <- List.wrap(fragments) do
      assert msg =~ fragment, "message #{inspect(msg)} lacks #{inspect(fragment)}"
    end

    case Keyword.fetch(opts, :count) do
      {:ok, n} -> assert violation_count(msg) == n, "violation count in #{inspect(msg)}"
      :error -> :ok
    end

    msg
  end

  defp violation_count(msg) do
    case Regex.run(~r/failed \((\d+) violation\(s\)\)/, msg) do
      [_, n] -> String.to_integer(n)
      nil -> 1
    end
  end

  defp steps(names) do
    Enum.map_join(names, "\n", fn n -> "step :#{n}, #{inspect(S.Noop)}" end)
  end

  # ---------------------------------------------------------------------------
  # :partial_order
  # ---------------------------------------------------------------------------

  describe ":partial_order" do
    @po_steps [:fetch_invoice, :approve_invoice, :archive_invoice]

    defp po(edges, step_names \\ @po_steps) do
      """
      powl do
        kind :partial_order
        #{edges}
      end

      #{steps(step_names)}
      """
    end

    test "control: acyclic chain compiles" do
      compiles!(
        po("""
        edge :fetch_invoice, :approve_invoice
        edge :approve_invoice, :archive_invoice
        """)
      )
    end

    test "cycle is refused and the path names every node on it" do
      refused!(
        po("""
        edge :fetch_invoice, :approve_invoice
        edge :approve_invoice, :archive_invoice
        edge :archive_invoice, :fetch_invoice
        """),
        [
          "must be strictly acyclic",
          "cycle detected: :approve_invoice -> :archive_invoice -> :fetch_invoice -> :approve_invoice"
        ]
      )
    end

    test "self-loop is refused naming the node" do
      refused!(
        po("""
        edge :fetch_invoice, :approve_invoice
        edge :approve_invoice, :approve_invoice
        """),
        "Partial Order self-loop `:approve_invoice -> :approve_invoice` violates irreflexivity"
      )
    end

    test "duplicate edge is refused naming both endpoints" do
      refused!(
        po("""
        edge :fetch_invoice, :approve_invoice
        edge :fetch_invoice, :approve_invoice
        """),
        "Duplicate Partial Order edge `:fetch_invoice -> :approve_invoice`"
      )
    end

    test "edge to an undeclared step is refused naming the ghost" do
      refused!(
        po("""
        edge :fetch_invoice, :ghost_step
        """),
        "Partial Order edge `:fetch_invoice -> :ghost_step` references an undeclared step"
      )
    end

    test "start sentinel in an edge is refused" do
      refused!(
        po("""
        edge :start, :fetch_invoice
        """),
        [
          "sentinels `:start` / `:end` are forbidden in `:partial_order` edges",
          "`:start -> :fetch_invoice`"
        ]
      )
    end

    test "direct start -> end is refused as a sentinel edge" do
      refused!(
        po("""
        edge :start, :end
        """),
        "forbidden in `:partial_order` edges (`:start -> :end`)"
      )
    end

    test "multi-fault module reports exactly three violations" do
      refused!(
        po("""
        edge :fetch_invoice, :fetch_invoice
        edge :fetch_invoice, :approve_invoice
        edge :fetch_invoice, :approve_invoice
        edge :approve_invoice, :ghost_step
        """),
        [
          "separability verification failed",
          "self-loop `:fetch_invoice -> :fetch_invoice`",
          "Duplicate Partial Order edge `:fetch_invoice -> :approve_invoice`",
          "`:approve_invoice -> :ghost_step` references an undeclared step"
        ],
        count: 3
      )
    end

    defp po_with_args(fetch_arg, approve_arg) do
      """
      powl do
        kind :partial_order
      end

      step :fetch_invoice, #{inspect(S.Noop)} do
        #{fetch_arg}
      end

      step :approve_invoice, #{inspect(S.Noop)} do
        #{approve_arg}
      end
      """
    end

    test "control: acyclic data dependency via result(...) compiles" do
      compiles!(po_with_args("", "argument :upstream, result(:fetch_invoice)"))
    end

    test "data-dependency cycle via argument result(...) is refused with the cycle path" do
      refused!(
        po_with_args(
          "argument :upstream, result(:approve_invoice)",
          "argument :upstream, result(:fetch_invoice)"
        ),
        "cycle detected: :approve_invoice -> :fetch_invoice -> :approve_invoice",
        count: 1
      )
    end

    test "self-dependency via result(...) is refused naming the step" do
      refused!(
        po_with_args("argument :me, result(:fetch_invoice)", ""),
        "Step `:fetch_invoice` depends on itself, violating Partial Order irreflexivity",
        count: 1
      )
    end

    test "dependency on an undeclared upstream step is refused naming the ghost" do
      refused!(
        po_with_args("argument :up, result(:ghost_step)", ""),
        "Step `:fetch_invoice` references undeclared upstream step `:ghost_step`",
        count: 1
      )
    end

    test "control: transition over a declared step compiles" do
      compiles!(po("transition :fetch_invoice, label: :tau"))
    end

    test "transition over an undeclared step is refused naming it" do
      refused!(
        po("transition :ghost_step, label: :tau"),
        "POWL transition `:ghost_step` does not match any declared step",
        count: 1
      )
    end

    defp po_async(allow_async_line, step_opts) do
      """
      powl do
        kind :partial_order
        #{allow_async_line}
      end

      step :fetch_invoice, #{inspect(S.Noop)}#{step_opts}
      step :approve_invoice, #{inspect(S.Noop)}#{step_opts}
      """
    end

    test "control: allow_async? false with every step async?: false compiles" do
      compiles!(po_async("allow_async? false", ", async?: false"))
    end

    test "control: allow_async? true admits default async steps" do
      compiles!(po_async("allow_async? true", ""))
    end

    test "allow_async? false with async steps is refused once per step" do
      msg =
        refused!(
          po_async("allow_async? false", ""),
          [
            "Step `:fetch_invoice` must set `async?: false` when `powl.allow_async?` is `false`",
            "Step `:approve_invoice` must set `async?: false` when `powl.allow_async?` is `false`"
          ],
          count: 2
        )

      assert msg =~ "separability verification failed"
    end

    test "control: composing a valid POWL child compiles" do
      compiles!("""
      powl do
        kind :partial_order
      end

      compose :sub_flow, #{inspect(S.PowlChild)}
      """)
    end

    # UNVERIFIED falsifier: a composed child with violations cannot be materialised, because
    # the child's own compile runs the same verifier and raises. The only way to reach
    # `verify_child_reactor`'s refusal is a child module that compiled without the
    # verifier, which this court deliberately does not fabricate. Pin the premise instead:
    test "a violating POWL child is refused at its own compile (compose refusal unreachable)" do
      refused!(
        """
        powl do
          kind :choice_graph
        end

        #{steps([:only_step])}
        """,
        "requires explicit `edge` declarations connecting `:start` to `:end`",
        count: 1
      )
    end
  end

  # ---------------------------------------------------------------------------
  # :choice_graph
  # ---------------------------------------------------------------------------

  describe ":choice_graph" do
    @cg_steps [:screen_order, :price_order]

    defp cg(edges, step_names \\ @cg_steps) do
      """
      powl do
        kind :choice_graph
        #{edges}
      end

      #{steps(step_names)}
      """
    end

    test "control: start -> screen -> price -> end compiles" do
      compiles!(
        cg("""
        edge :start, :screen_order
        edge :screen_order, :price_order
        edge :price_order, :end
        """)
      )
    end

    test "control: two guarded branches to end compile" do
      compiles!(
        cg("""
        edge :start, :screen_order
        edge :screen_order, :price_order, guard: :ok
        edge :screen_order, :end, guard: :reject
        edge :price_order, :end
        """)
      )
    end

    test "cycle is refused and the path names the cyclic nodes" do
      refused!(
        cg(
          """
          edge :start, :screen_order
          edge :screen_order, :price_order
          edge :price_order, :screen_order
          edge :price_order, :ship_order
          edge :ship_order, :end
          """,
          @cg_steps ++ [:ship_order]
        ),
        [
          "must be strictly acyclic",
          "cycle detected: :price_order -> :screen_order -> :price_order",
          "kind :loop"
        ]
      )
    end

    test "self-loop is refused naming the node" do
      refused!(
        cg("""
        edge :start, :screen_order
        edge :screen_order, :price_order
        edge :price_order, :price_order
        edge :price_order, :end
        """),
        "Choice Graph self-loop `:price_order -> :price_order`"
      )
    end

    test "duplicate edge is refused naming both endpoints" do
      refused!(
        cg("""
        edge :start, :screen_order
        edge :screen_order, :price_order
        edge :screen_order, :price_order
        edge :price_order, :end
        """),
        "Duplicate Choice Graph edge `:screen_order -> :price_order`"
      )
    end

    test "edge to an undeclared node is refused naming it" do
      refused!(
        cg("""
        edge :start, :screen_order
        edge :screen_order, :vanished_node
        edge :screen_order, :price_order
        edge :price_order, :end
        """),
        "Choice Graph edge `:screen_order -> :vanished_node` references an undeclared node"
      )
    end

    test "incoming edge to start sentinel is refused" do
      refused!(
        cg("""
        edge :start, :screen_order
        edge :price_order, :start
        edge :screen_order, :price_order
        edge :price_order, :end
        """),
        "start sentinel `:start` cannot have incoming edges (`:price_order -> :start`)"
      )
    end

    test "outgoing edge from end sentinel is refused" do
      refused!(
        cg("""
        edge :start, :screen_order
        edge :screen_order, :price_order
        edge :price_order, :end
        edge :end, :price_order
        """),
        "end sentinel `:end` cannot have outgoing edges (`:end -> :price_order`)"
      )
    end

    test "direct start -> end is refused" do
      refused!(
        cg("""
        edge :start, :screen_order
        edge :screen_order, :price_order
        edge :price_order, :end
        edge :start, :end
        """),
        "Direct edge `:start -> :end` is forbidden in POWL 2.0 Choice Graphs"
      )
    end

    test "step named like a sentinel is refused" do
      refused!(
        cg(
          """
          edge :start, :screen_order
          edge :screen_order, :end
          """,
          [:screen_order, :start]
        ),
        "Step name `:start` collides with `:choice_graph` sentinel node"
      )
    end

    test "choice_graph with steps but no edges is refused" do
      refused!(
        cg(""),
        "requires explicit `edge` declarations connecting `:start` to `:end`"
      )
    end

    test "unreachable node is refused and listed" do
      refused!(
        cg(
          """
          edge :start, :screen_order
          edge :screen_order, :end
          edge :orphan_step, :end
          """,
          [:screen_order, :orphan_step]
        ),
        "unreachable from `:start`: [:orphan_step]"
      )
    end

    test "deadlock node with no path to end is refused and listed" do
      refused!(
        cg(
          """
          edge :start, :screen_order
          edge :screen_order, :end
          edge :screen_order, :dead_end_step
          """,
          [:screen_order, :dead_end_step]
        ),
        "deadlock/sink node(s) with no path to `:end`: [:dead_end_step]"
      )
    end

    test "multi-fault module reports exactly six violations" do
      refused!(
        cg("""
        edge :start, :screen_order
        edge :screen_order, :price_order
        edge :start, :end
        edge :price_order, :price_order
        edge :screen_order, :vanished_node
        """),
        [
          "separability verification failed",
          "Direct edge `:start -> :end`",
          "self-loop `:price_order -> :price_order`",
          "`:screen_order -> :vanished_node` references an undeclared node",
          "end sentinel `:end` has no incoming edge; no branch can complete.",
          "unreachable from `:start`: [:end]",
          "no path to `:end`: [:start, :screen_order, :price_order]"
        ],
        count: 6
      )
    end

    test "start_node equal to end_node is refused (no edges, so exactly two violations)" do
      refused!(
        """
        powl do
          kind :choice_graph
          start_node :hub
          end_node :hub
        end

        #{steps(@cg_steps)}
        """,
        [
          "`start_node` and `end_node` must be distinct in `:choice_graph`",
          "requires explicit `edge` declarations connecting `:hub` to `:hub`"
        ],
        count: 2
      )
    end

    # Depends on the concurrent verifier lane: parallel choice edges between one pair of
    # nodes with different guards must be refused.
    test "control: single guarded edge per pair compiles" do
      compiles!(
        cg("""
        edge :start, :screen_order
        edge :screen_order, :price_order, guard: :ok
        edge :price_order, :end
        edge :screen_order, :end, guard: :reject
        """)
      )
    end

    test "parallel differently-guarded edges between the same pair are refused [needs verifier lane]" do
      refused!(
        cg("""
        edge :start, :screen_order
        edge :screen_order, :price_order, guard: :ok
        edge :screen_order, :price_order, guard: :reject
        edge :price_order, :end
        """),
        "Duplicate Choice Graph edge `:screen_order -> :price_order`",
        count: 1
      )
    end

    defp nested_switch(extra_powl, extra_steps) do
      """
      powl do
        kind :choice_graph
        edge :start, :route
        edge :route, :end
        #{extra_powl}
      end

      input :flag

      switch :route do
        on input(:flag)

        matches? &is_nil/1 do
          step :on_match, #{inspect(S.Noop)}
        end

        default do
          step :on_default, #{inspect(S.Noop)}
        end

        allow_async? false
      end

      #{extra_steps}
      """
    end

    # Depends on the concurrent verifier lane (nested steps join the declared set).
    test "control: transition over a step nested in a switch compiles [needs verifier lane]" do
      compiles!(nested_switch("transition :on_match, label: :tau", ""))
    end

    test "transition over an undeclared name is still refused beside nested steps" do
      refused!(
        nested_switch("transition :ghost_step, label: :tau", ""),
        "POWL transition `:ghost_step` does not match any declared step",
        count: 1
      )
    end

    test "top-level step duplicating a nested step name is refused [needs verifier lane]" do
      refused!(
        nested_switch("", "step :on_match, #{inspect(S.Noop)}"),
        ["`:on_match`", "declared 2 times"]
      )
    end

    @route_switch """
    input :flag

    switch :route do
      on input(:flag)

      matches? &is_nil/1 do
        step :on_match, #{inspect(S.Noop)}
      end

      DEFAULT_BLOCK
      ALLOW_ASYNC
    end
    """

    defp route_switch(opts) do
      default =
        if opts[:default?] do
          "default do\n step :on_default, #{inspect(S.Noop)}\n end"
        else
          ""
        end

      allow = if opts[:sync?], do: "allow_async? false", else: ""

      """
      powl do
        kind :choice_graph
        edge :start, :route
        edge :route, :end
      end

      #{@route_switch |> String.replace("DEFAULT_BLOCK", default) |> String.replace("ALLOW_ASYNC", allow)}
      """
    end

    test "control: synchronous switch with a default branch compiles" do
      compiles!(route_switch(default?: true, sync?: true))
    end

    test "switch without a default branch is refused naming the switch" do
      refused!(
        route_switch(default?: false, sync?: true),
        "Choice Graph switch `:route` must declare a non-empty `default` branch"
      )
    end

    test "switch without allow_async? false is refused naming the switch" do
      refused!(
        route_switch(default?: true, sync?: false),
        "exclusive routing requires `allow_async? false` on switch `:route`"
      )
    end
  end

  # ---------------------------------------------------------------------------
  # :loop
  # ---------------------------------------------------------------------------

  describe ":loop" do
    @loop_steps [:try_charge, :repair_charge]

    defp loop(powl_body, step_names \\ @loop_steps) do
      """
      powl do
        kind :loop
        #{powl_body}
      end

      #{steps(step_names)}
      """
    end

    test "control: do/redo with forward and back edges compiles" do
      compiles!(
        loop("""
        do_branch :try_charge
        redo_branch :repair_charge
        edge :try_charge, :repair_charge
        edge :repair_charge, :try_charge
        """)
      )
    end

    test "control: do_branch with tau redo and no edges compiles" do
      compiles!(
        loop(
          """
          do_branch :try_charge
          redo_branch :tau
          """,
          [:try_charge]
        )
      )
    end

    test "loop with neither do_branch nor recurse is refused" do
      refused!(
        loop(""),
        "`:loop` must declare `do_branch` or include a Reactor `recurse` step"
      )
    end

    test "do_branch naming an undeclared step is refused" do
      refused!(
        loop("do_branch :missing_body", [:try_charge]),
        "`do_branch` `:missing_body` does not match any declared step"
      )
    end

    test "redo_branch equal to do_branch is refused" do
      refused!(
        loop("""
        do_branch :try_charge
        redo_branch :try_charge
        """),
        "`redo_branch` (`:try_charge`) must be distinct from `do_branch`"
      )
    end

    test "redo_branch naming an undeclared step is refused" do
      refused!(
        loop(
          """
          do_branch :try_charge
          redo_branch :missing_redo
          edge :try_charge, :missing_redo
          edge :missing_redo, :try_charge
          """,
          [:try_charge]
        ),
        "`redo_branch` `:missing_redo` does not match any declared step"
      )
    end

    test "real redo_branch without edges is refused naming both directions" do
      refused!(
        loop("""
        do_branch :try_charge
        redo_branch :repair_charge
        """),
        [
          "forward edge `:try_charge -> :repair_charge`",
          "back edge `:repair_charge -> :try_charge`"
        ]
      )
    end

    test "self-loop is refused naming the node" do
      refused!(
        loop("""
        do_branch :try_charge
        redo_branch :repair_charge
        edge :try_charge, :repair_charge
        edge :repair_charge, :try_charge
        edge :repair_charge, :repair_charge
        """),
        "Unstructured self-loop `:repair_charge -> :repair_charge` is forbidden inside `:loop`"
      )
    end

    test "edge to an undeclared step is refused naming it" do
      refused!(
        loop("""
        do_branch :try_charge
        redo_branch :repair_charge
        edge :try_charge, :repair_charge
        edge :repair_charge, :try_charge
        edge :try_charge, :ghost_step
        """),
        "Loop edge `:try_charge -> :ghost_step` references an undeclared step"
      )
    end

    test "cycle outside the redo -> do back edge is refused" do
      refused!(
        loop(
          """
          do_branch :try_charge
          redo_branch :repair_charge
          edge :try_charge, :repair_charge
          edge :repair_charge, :try_charge
          edge :try_charge, :audit_charge
          edge :audit_charge, :try_charge
          """,
          @loop_steps ++ [:audit_charge]
        ),
        [
          "unstructured cycle outside `(redo_branch -> do_branch)`",
          ":audit_charge -> :try_charge -> :audit_charge"
        ]
      )
    end

    # Exactly four with the current verifier. NEEDS verifier lane review: `:try_charge` is
    # neither do nor redo branch here, so a stray-loop-step refusal would raise this to 5.
    test "multi-fault module reports exactly four violations" do
      refused!(
        loop(
          """
          do_branch :missing_body
          redo_branch :missing_redo
          edge :try_charge, :try_charge
          edge :try_charge, :ghost_step
          """,
          [:try_charge]
        ),
        [
          "separability verification failed",
          "`do_branch` `:missing_body` does not match any declared step",
          "`redo_branch` `:missing_redo` does not match any declared step",
          "Unstructured self-loop `:try_charge -> :try_charge`",
          "Loop edge `:try_charge -> :ghost_step` references an undeclared step"
        ],
        count: 4
      )
    end

    # --- depend on the concurrent verifier lane ---

    test "loop with only the back edge (missing do -> redo) is refused [needs verifier lane]" do
      refused!(
        loop("""
        do_branch :try_charge
        redo_branch :repair_charge
        edge :repair_charge, :try_charge
        """),
        [
          "forward edge `:try_charge -> :repair_charge` and a back edge `:repair_charge -> :try_charge` (missing: forward)."
        ],
        count: 1
      )
    end

    test "loop with only the forward edge (missing redo -> do) is refused [needs verifier lane]" do
      refused!(
        loop("""
        do_branch :try_charge
        redo_branch :repair_charge
        edge :try_charge, :repair_charge
        """),
        [
          "forward edge `:try_charge -> :repair_charge` and a back edge `:repair_charge -> :try_charge` (missing: back)."
        ],
        count: 1
      )
    end

    test "loop with a stray step that is neither do nor redo is refused [needs verifier lane]" do
      refused!(
        loop(
          """
          do_branch :try_charge
          redo_branch :repair_charge
          edge :try_charge, :repair_charge
          edge :repair_charge, :try_charge
          """,
          @loop_steps ++ [:stray_step]
        ),
        "Loop stray step `:stray_step` lies outside the do/redo subtrees (`:try_charge` / `:repair_charge`)",
        count: 1
      )
    end

    defp recurse_loop(recurse_body) do
      """
      powl do
        kind :loop
      end

      recurse :poll_status, #{inspect(S.Child)} do
        #{recurse_body}
      end
      """
    end

    test "control: recurse with exit_condition and positive max_iterations compiles" do
      compiles!(
        recurse_loop("""
        exit_condition &is_nil/1
        max_iterations 5
        """)
      )
    end

    test "recurse without an iteration bound is refused naming the step" do
      refused!(
        recurse_loop("exit_condition &is_nil/1"),
        "Loop `recurse` step `:poll_status` must define a positive integer `max_iterations` bound",
        count: 1
      )
    end

    test "recurse without an exit_condition is refused naming the step" do
      refused!(
        recurse_loop("max_iterations 5"),
        "Loop `recurse` step `:poll_status` must define an `exit_condition`",
        count: 1
      )
    end

    test "recurse with neither exit_condition nor max_iterations reports both" do
      refused!(
        recurse_loop(""),
        [
          "Loop `recurse` step `:poll_status` must define an `exit_condition`",
          "Loop `recurse` step `:poll_status` must define a positive integer `max_iterations` bound"
        ],
        count: 2
      )
    end
  end

  # ---------------------------------------------------------------------------
  # cross-kind
  # ---------------------------------------------------------------------------

  describe "cross-kind" do
    test "top-level recurse is refused in :partial_order and :choice_graph" do
      for kind <- [:partial_order, :choice_graph] do
        refused!(
          """
          powl do
            kind #{inspect(kind)}
          end

          recurse :poll_status, #{inspect(S.Child)} do
            exit_condition &is_nil/1
            max_iterations 5
          end
          """,
          "Top-level `recurse` step `:poll_status` cannot appear directly in `#{inspect(kind)}`"
        )
      end
    end

    test "duplicate step names are refused naming the step" do
      refused!(
        """
        powl do
          kind :partial_order
        end

        #{steps([:fetch_invoice, :fetch_invoice])}
        """,
        "Step name `:fetch_invoice` is declared 2 times"
      )
    end
  end
end
