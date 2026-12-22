defmodule AshPPlan.MarketplaceSim.TTL do
  @moduledoc false

  @ttl_path Path.expand("../lifecycle_plan.ttl", __DIR__)
  @glaw "/Users/sac/.local/bin/glaw"

  def graph, do: @ttl_path
  def text, do: File.read!(@ttl_path)

  def solutions!(ttl_path, qs) when is_binary(ttl_path) do
    prefixes = ~S(
      PREFIX rdfs: <http://www.w3.org/2000/01/rdf-schema#>
      PREFIX prov: <http://www.w3.org/ns/prov#>
      PREFIX p-plan: <http://purl.org/net/p-plan#>
      PREFIX gcp: <https://cloud.google.com/marketplace/ontology/v1#>
    )

    case System.cmd(System.get_env("GLAW_BIN", @glaw), [
           "rdf",
           "query",
           "--input",
           ttl_path,
           "--dialect",
           "turtle",
           "--query",
           prefixes <> qs,
           "--format",
           "json"
         ]) do
      {out, 0} ->
        %{"ok" => true, "variables" => vars, "rows" => rows} = Jason.decode!(out)

        Enum.map(rows, fn row ->
          vars
          |> Enum.zip(row)
          |> Map.new(fn
            {k, %{"value" => v}} -> {k, v}
            {k, v} -> {k, v}
          end)
        end)

      {out, code} ->
        {:error, {:glaw_exit, code, out}}
    end
  end

  def list_prop(graph, iri, prop) do
    solutions!(graph, "SELECT ?x WHERE { <#{iri}> #{prop} ?x }")
    |> Enum.map(&local_name(&1["x"]))
  end

  def local_name(iri), do: iri |> to_string() |> String.split("#") |> List.last()
end

defmodule AshPPlan.MarketplaceSim.LifecycleLive do
  @moduledoc """
  GCP Marketplace P-Plan lifecycle explorer, adapted from a single-file PETAL
  app into a real tested LiveView over `test/support/marketplace_sim/lifecycle_plan.ttl`.

  Steps, variables, agents and organizations are extracted from the TTL with
  RDF.Turtle + SPARQL at compile time. The prose layer (step summaries, risk
  notes, avatar descriptions, domain grouping) is not in the TTL; it is kept
  as module attributes keyed by IRI local name, mirroring the original app.

  Chart choice: burn-down curves are rendered as a server-side inline SVG
  polyline (12-point linear model) — no Chart.js / external CDN, so the view
  is fully hermetic under LiveViewTest.
  """

  use Phoenix.LiveView

  attr(:rest, :global)
  slot(:inner_block, required: true)

  defp card(assigns) do
    ~H"""
    <div class="rounded-lg border bg-white p-4 shadow-sm" {@rest}>
      {render_slot(@inner_block)}
    </div>
    """
  end

  attr(:color, :string, default: "gray")
  attr(:size, :string, default: "md")
  attr(:rest, :global)
  slot(:inner_block, required: true)

  defp badge(assigns) do
    ~H"""
    <span
      class={["inline-block rounded px-2 py-0.5 font-medium", @size == "xs" && "text-xs", "badge-#{@color}"]}
      {@rest}
    >
      {render_slot(@inner_block)}
    </span>
    """
  end

  @graph AshPPlan.MarketplaceSim.TTL.graph()
  @ttl_text AshPPlan.MarketplaceSim.TTL.text()

  # -- static extraction -------------------------------------------------------

  @steps (for sol <-
                AshPPlan.MarketplaceSim.TTL.solutions!(
                  @graph,
                  "SELECT ?step ?label WHERE { ?step a p-plan:Step ; rdfs:label ?label }"
                ),
              %{"step" => step_iri, "label" => label} = sol do
            id = AshPPlan.MarketplaceSim.TTL.local_name(step_iri)

            inputs = AshPPlan.MarketplaceSim.TTL.list_prop(@graph, step_iri, "p-plan:hasInputVar")

            outputs =
              AshPPlan.MarketplaceSim.TTL.list_prop(@graph, step_iri, "p-plan:hasOutputVar")

            agents =
              AshPPlan.MarketplaceSim.TTL.list_prop(@graph, step_iri, "prov:wasAssociatedWith")

            preceded_by =
              AshPPlan.MarketplaceSim.TTL.list_prop(@graph, step_iri, "p-plan:isPrecededBy")

            %{
              id: id,
              label: to_string(label),
              inputs: inputs,
              outputs: outputs,
              agents: agents,
              preceded_by: preceded_by
            }
          end)

  @variables AshPPlan.MarketplaceSim.TTL.solutions!(
               @graph,
               "SELECT ?var ?label WHERE { ?var a p-plan:Variable ; rdfs:label ?label }"
             )
             |> Enum.map(fn %{"var" => var, "label" => label} ->
               {AshPPlan.MarketplaceSim.TTL.local_name(var), to_string(label)}
             end)
             |> Enum.into(%{})

  @domains %{
    "ElenaVance" => "ISV",
    "MarcusThorne" => "ISV",
    "SarahChen" => "Enterprise",
    "DavidRoss" => "Enterprise",
    "TariqAlMansoor" => "Enterprise",
    "RachelAdams" => "Hyperscaler",
    "KenjiSato" => "Hyperscaler",
    "LiamSterling" => "Reseller"
  }

  @agents AshPPlan.MarketplaceSim.TTL.solutions!(
            @graph,
            "SELECT ?agent ?label ?title ?org WHERE {
                ?agent a prov:Agent, prov:Person ;
                       rdfs:label ?label ;
                       gcp:roleTitle ?title ;
                       gcp:memberOfOrganization ?org .
              }"
          )
          |> Enum.map(fn %{"agent" => agent, "label" => label, "title" => title, "org" => org} ->
            id = AshPPlan.MarketplaceSim.TTL.local_name(agent)

            %{
              id: id,
              name: to_string(label),
              title: to_string(title),
              org: AshPPlan.MarketplaceSim.TTL.local_name(org),
              domain: @domains[id]
            }
          end)
          |> Enum.sort_by(& &1.id)

  @orgs AshPPlan.MarketplaceSim.TTL.solutions!(
          @graph,
          "SELECT ?org ?label WHERE { ?org a prov:Agent, prov:Organization ; rdfs:label ?label }"
        )
        |> Enum.map(fn %{"org" => org, "label" => label} ->
          {AshPPlan.MarketplaceSim.TTL.local_name(org), to_string(label)}
        end)
        |> Enum.into(%{})

  # Prose layer from the original single-file app, keyed by step local name.
  @step_prose %{
    "Step1_EnrollAndVerifySupplier" => %{
      summary:
        "Supplier enrolls in the Google Cloud Partner Network, signs MVA terms and completes legal/tax verification to unlock Producer Portal access.",
      risk:
        "MVA (Minimum Viable Agreement) risk: enrollment and MVA terms must complete before any listing work starts; an unsigned MVA stalls every downstream phase."
    },
    "Step2_PublishSaaSListing" => %{
      summary:
        "Technical integration is validated and the SaaS listing is published, minting the Procurement API service account and public catalog entry.",
      risk:
        "Hosting prerequisite: primary-infrastructure hosting on GCP must be certified, or listing publication is rejected at technical review."
    },
    "Step3_StructurePrivateOffer" => %{
      summary:
        "ISV and customer negotiate discount, CUD schedule and payment milestones; the sealed offer payload and secure acceptance URI are published.",
      risk:
        "MCPO bridging: multi-cloud private offers must be structured through the marketplace offer pipeline; a malformed payload breaks the acceptance deep link."
    },
    "Step4_AuthorizeAndAcceptOffer" => %{
      summary:
        "The enterprise binds a target billing account and accepts the offer through Cloud Console, creating the GCP order instance and commercial contract state.",
      risk:
        "Billing-admin-only acceptance: only a Billing Account Administrator of the target account can accept; procurement users without that IAM role fail at the portal."
    },
    "Step5_ProvisionEntitlementAndLinkAccount" => %{
      summary:
        "Entitlement activation is driven from the Pub/Sub trigger and the customer's Google identity is linked to a provisioned ISV tenant account.",
      risk:
        "Pub/sub-vs-redirect race: the signup-token redirect and the ENTITLEMENT_ACTIVATION_REQUESTED message may arrive out of order — the safeguard is to only approve the linked account AFTER the entitlement is formally approved (accounts:approve before entitlements:approve ordering)."
    },
    "Step6_MeterTelemetryUsage" => %{
      summary:
        "Consumption telemetry is aggregated and ingested through Service Control, producing validated usage batches ready for drawdown.",
      risk:
        "Idempotency: telemetry ingestion must be idempotent — duplicate Pub/Sub deliveries must not double-count usage records."
    },
    "Step7_ExecuteCommitmentDrawdown" => %{
      summary:
        "Committed spend is cleared against the enterprise commitment pool and consolidated invoices with ISV software line items are generated.",
      risk:
        "Qualifying purchases only: drawdown debits only marketplace-eligible line items from the commitment pool; non-qualifying charges do not reduce the pool."
    },
    "Step8_DisburseNetSettlement" => %{
      summary:
        "The financial clearinghouse reconciles the invoice, applies hyperscaler fees and disburses the net remittance wire to the ISV.",
      risk:
        "ERP reconciliation: disbursement must reconcile against the ISV ERP ledger; unapplied postpay credits surface here as reconciliation breaks."
    }
  }

  @avatar_prose %{
    "ElenaVance" =>
      "Owns alliance strategy; drives the MVA and champions the deal from ISV side.",
    "MarcusThorne" =>
      "Architects the integration; owns Procurement API, Pub/Sub and entitlement wiring.",
    "SarahChen" => "Runs enterprise sourcing; binds the billing account and executes acceptance.",
    "DavidRoss" => "FinOps authority; approves commitment capacity and governs drawdown pacing.",
    "TariqAlMansoor" =>
      "Billing Account Administrator; the only role that can accept the private offer.",
    "RachelAdams" =>
      "Field sales co-sell director; registers the opportunity and defends discount structure.",
    "KenjiSato" =>
      "Partner engineering reviewer; validates integration and hosting certification.",
    "LiamSterling" =>
      "Reseller channel lead; structures the hyperscaler deal through StrataCloud."
  }

  @domains_ui ["All", "ISV", "Enterprise", "Hyperscaler", "Reseller"]

  def steps, do: @steps
  def variables, do: @variables
  def agents, do: @agents
  def orgs, do: @orgs
  def ttl_text, do: @ttl_text

  # -- FinOps simulator (server-side math) -------------------------------------

  @doc """
  FinOps commitment-pool simulator.

  organic_burn = pool * rate; unused = max(0, pool - organic);
  post = min(pool, organic + deal); remaining = max(0, pool - post);
  gain = (deal / pool) * 100 rounded to 1 decimal. 12-month linear curves.
  """
  def simulate(pool, deal, rate_pct) do
    rate = rate_pct / 100

    organic = trunc(pool * rate)
    unused = max(0, pool - organic)
    post = min(pool, trunc(organic + deal))
    remaining = max(0, pool - post)
    gain = Float.round(deal / pool * 100, 1)

    # 12-month linear burn: remaining pool declines linearly to `remaining`.
    curve =
      Enum.map(0..12, fn m ->
        remaining + (pool - remaining) * (12 - m) / 12
      end)

    %{
      organic_burn: organic,
      unused_pool: unused,
      post_deal_pool: post,
      remaining_pool: remaining,
      gain_pct: gain,
      curve: curve
    }
  end

  @impl true
  def mount(_params, _session, socket) do
    sim = simulate(5_000_000, 400_000, 70)

    socket =
      socket
      |> assign(:active_domain, "All")
      |> assign(:active_step_id, "Step1_EnrollAndVerifySupplier")
      |> assign(:commit_pool, 5_000_000)
      |> assign(:deal_size, 400_000)
      |> assign(:organic_rate, 70)
      |> assign(:ontology_search, @ttl_text)
      |> assign(:steps, @steps)
      |> assign(:variables, @variables)
      |> assign(:agents, @agents)
      |> assign(:step_prose, @step_prose)
      |> assign(:avatar_prose, @avatar_prose)
      |> assign(:domains_ui, @domains_ui)
      |> assign(:sim, sim)

    {:ok, socket}
  end

  @impl true
  def handle_event("filter_avatars", %{"domain" => domain}, socket) do
    {:noreply, assign(socket, :active_domain, domain)}
  end

  def handle_event("select_step", %{"id" => id}, socket) do
    if Enum.any?(@steps, &(&1.id == id)) do
      {:noreply, assign(socket, :active_step_id, id)}
    else
      {:noreply, socket}
    end
  end

  # Server-side bounds for the simulator inputs. The HTML min/max attributes
  # on the range inputs are client-only and never trusted.
  @pool_bounds {1_000_000, 20_000_000}
  @deal_bounds {50_000, 5_000_000}
  @rate_bounds {0, 100}

  def handle_event("update_simulator", %{"sim" => params}, socket)
      when is_map(params) do
    pool = clamp_int(params["commit_pool"], @pool_bounds, 5_000_000)
    deal = clamp_int(params["deal_size"], @deal_bounds, 400_000)
    rate = clamp_int(params["organic_rate"], @rate_bounds, 70)

    {:noreply,
     socket
     |> assign(:commit_pool, pool)
     |> assign(:deal_size, deal)
     |> assign(:organic_rate, rate)
     |> assign(:sim, simulate(pool, deal, rate))}
  end

  def handle_event("search_ontology", %{"q" => q}, socket) when q in [nil, ""] do
    {:noreply, assign(socket, :ontology_search, @ttl_text)}
  end

  def handle_event("search_ontology", %{"q" => q}, socket) when is_binary(q) do
    needle = q |> String.slice(0, 200) |> String.downcase()

    filtered =
      @ttl_text
      |> String.split("\n")
      |> Enum.filter(fn line ->
        String.starts_with?(String.downcase(line), "@prefix") or
          String.contains?(String.downcase(line), needle)
      end)
      |> Enum.join("\n")

    {:noreply, assign(socket, :ontology_search, filtered)}
  end

  # Refuse any unrecognised event or malformed payload without raising.
  def handle_event(_event, _params, socket), do: {:noreply, socket}

  # Strict server-side parse + clamp: rejects non-numeric tails ("12abc"
  # previously truncated to 12), clamps out-of-range values (0, negatives and
  # 1.0e15 previously produced ArithmeticError on the pool division).
  def clamp_int(nil, _bounds, default), do: default

  def clamp_int(value, bounds, default) when is_binary(value) do
    value
    |> String.trim()
    |> parse_whole()
    |> case do
      {:ok, n} -> clamp_int(n, bounds, default)
      :error -> default
    end
  end

  def clamp_int(value, {min, max}, _default) when is_integer(value),
    do: value |> max(min) |> min(max)

  def clamp_int(_value, _bounds, default), do: default

  defp parse_whole(binary) do
    case Integer.parse(binary) do
      {n, ""} ->
        {:ok, n}

      _ ->
        case Float.parse(binary) do
          {f, ""} -> {:ok, trunc(f)}
          _ -> :error
        end
    end
  end

  # -- render ------------------------------------------------------------------

  @impl true
  def render(assigns) do
    ~H"""
    <div class="mx-auto max-w-6xl p-6 space-y-8">
      <section id="hero">
        <h1 class="text-2xl font-bold">GCP Marketplace Lifecycle Explorer</h1>
        <div class="mt-4 grid grid-cols-3 gap-4">
          <div class="rounded-lg bg-slate-100 p-4" data-kpi="steps">
            <div class="text-3xl font-bold">{length(@steps)}</div>
            <div class="text-sm text-slate-600">p-plan Steps</div>
          </div>
          <div class="rounded-lg bg-slate-100 p-4" data-kpi="variables">
            <div class="text-3xl font-bold">{map_size(@variables)}</div>
            <div class="text-sm text-slate-600">p-plan Variables</div>
          </div>
          <div class="rounded-lg bg-slate-100 p-4" data-kpi="agents">
            <div class="text-3xl font-bold">{length(@agents)}</div>
            <div class="text-sm text-slate-600">Agents</div>
          </div>
        </div>
      </section>

      <section id="avatars">
        <h2 class="text-lg font-semibold mb-2">Stakeholder Avatars</h2>
        <div class="flex gap-2 mb-4">
          <.domain_button :for={domain <- @domains_ui} domain={domain} active={@active_domain} />
        </div>
        <div class="grid grid-cols-4 gap-4">
          <.card :for={agent <- visible_agents(@active_domain)} data-avatar={agent.id}>
            <div class="font-semibold">{agent.name}</div>
            <.badge color="info" size="xs" data-domain={agent.domain}>{agent.domain}</.badge>
            <div class="text-sm mt-2">{agent.title}</div>
            <div class="text-xs text-slate-600 mt-2">{@avatar_prose[agent.id]}</div>
          </.card>
        </div>
      </section>

      <section id="steps">
        <h2 class="text-lg font-semibold mb-2">Lifecycle Steps</h2>
        <div class="flex flex-wrap gap-2 mb-4">
          <button
            :for={step <- @steps}
            phx-click="select_step"
            phx-value-id={step.id}
            class={
              "rounded px-3 py-1 text-sm " <>
                if step.id == @active_step_id, do: "bg-blue-600 text-white", else: "bg-slate-200"
            }
            data-step-button={step.id}
          >
            {step.label}
          </button>
        </div>
        <.step_card step={active_step(@active_step_id)} prose={@step_prose} variables={@variables} />
      </section>

      <section id="simulator">
        <h2 class="text-lg font-semibold mb-2">FinOps Commitment Simulator</h2>
        <.form
          id="sim"
          for={%{}}
          phx-change="update_simulator"
          class="grid grid-cols-3 gap-6 rounded-lg border p-4"
        >
          <label>
            Commit Pool: {@commit_pool}
            <input
              type="range"
              name="sim[commit_pool]"
              min="1000000"
              max="20000000"
              step="100000"
              value={@commit_pool}
            />
          </label>
          <label>
            Deal Size: {@deal_size}
            <input
              type="range"
              name="sim[deal_size]"
              min="50000"
              max="5000000"
              step="50000"
              value={@deal_size}
            />
          </label>
          <label>
            Organic Rate %: {@organic_rate}
            <input
              type="range"
              name="sim[organic_rate]"
              min="0"
              max="100"
              step="5"
              value={@organic_rate}
            />
          </label>
        </.form>
        <div class="mt-4 grid grid-cols-4 gap-4">
          <div class="rounded bg-slate-100 p-3" data-kpi="gain">
            <div class="text-2xl font-bold">{@sim.gain_pct}%</div>
            <div class="text-xs text-slate-600">Pool Gain</div>
          </div>
          <div class="rounded bg-slate-100 p-3" data-kpi="organic">
            <div class="text-2xl font-bold">{@sim.organic_burn}</div>
            <div class="text-xs text-slate-600">Organic Burn</div>
          </div>
          <div class="rounded bg-slate-100 p-3" data-kpi="remaining">
            <div class="text-2xl font-bold">{@sim.remaining_pool}</div>
            <div class="text-xs text-slate-600">Remaining Pool</div>
          </div>
          <div class="rounded bg-slate-100 p-3" data-kpi="post-deal">
            <div class="text-2xl font-bold">{@sim.post_deal_pool}</div>
            <div class="text-xs text-slate-600">Post-Deal Pool</div>
          </div>
        </div>
        <div class="mt-4" data-burndown>
          <svg viewBox="0 0 240 100" width="480" height="200" role="img" aria-label="Burn-down curve">
            <polyline
              points={polyline_points(@sim.curve, 240, 100)}
              fill="none"
              stroke="#2563eb"
              stroke-width="2"
            />
          </svg>
        </div>
      </section>

      <section id="turtle">
        <h2 class="text-lg font-semibold mb-2">Lifecycle Ontology (Turtle)</h2>
        <.form id="turtle-search" for={%{}} phx-change="search_ontology" class="mb-2">
          <input type="text" name="q" placeholder="Filter turtle lines…" />
        </.form>
        <pre
          id="turtle-viewer"
          class="max-h-96 overflow-auto rounded bg-slate-900 p-4 text-xs text-slate-100"
        >{@ontology_search}</pre>
      </section>
    </div>
    """
  end

  defp domain_button(assigns) do
    ~H"""
    <button
      phx-click="filter_avatars"
      phx-value-domain={@domain}
      class={
        "rounded px-3 py-1 text-sm " <>
          if @domain == @active, do: "bg-indigo-600 text-white", else: "bg-slate-200"
      }
      data-domain-filter={@domain}
    >
      {@domain}
    </button>
    """
  end

  defp step_card(assigns) do
    ~H"""
    <.card data-step-card={@step.id}>
      <h3 class="font-semibold">{@step.label}</h3>
      <.badge color="success" size="xs">ontology-backed step</.badge>
      <p class="text-sm mt-1">{@prose[@step.id].summary}</p>
      <p class="text-sm mt-2 text-amber-700" data-risk>{@prose[@step.id].risk}</p>
      <div class="mt-3 grid grid-cols-2 gap-4 text-sm">
        <div>
          <div class="font-medium">Inputs</div>
          <ul data-inputs>
            <li :for={input <- @step.inputs} data-input={input}>{@variables[input]}</li>
          </ul>
        </div>
        <div>
          <div class="font-medium">Outputs</div>
          <ul data-outputs>
            <li :for={output <- @step.outputs} data-output={output}>{@variables[output]}</li>
          </ul>
        </div>
        <div>
          <div class="font-medium">Agents</div>
          <ul data-agents>
            <li :for={agent <- @step.agents}>{agent}</li>
          </ul>
        </div>
      </div>
    </.card>
    """
  end

  defp visible_agents("All"), do: @agents
  defp visible_agents(domain), do: Enum.filter(@agents, &(&1.domain == domain))

  defp active_step(id), do: Enum.find(@steps, &(&1.id == id))

  defp polyline_points(curve, w, h) do
    max = Enum.max(curve)
    min = Enum.min(curve)
    span = max - min

    curve
    |> Enum.with_index()
    |> Enum.map(fn {v, i} ->
      x = i / (length(curve) - 1) * w
      y = if span == 0, do: h / 2, else: (max - v) / span * h
      :erlang.float_to_binary(x, decimals: 1) <> "," <> :erlang.float_to_binary(y, decimals: 1)
    end)
    |> Enum.join(" ")
  end
end

defmodule AshPPlan.MarketplaceSim.DashboardLive do
  @moduledoc """
  Real-time ash_pplan fleet dashboard (Petal/LiveView) — every surface reads
  real ash_pplan state, nothing fabricated:

  1. Capability catalog: `AshPPlan.Workflow.CapabilityCatalog.all/0` plus the
     provider index (`AshPPlan.Test.Examples.ProviderIndex.modules/0`).
  2. Durable runs: a real `AshPPlan.Reactor.Durable.Store.Ets` store owned by
     the LiveView; run rows read through `Ets.list_runs/1` + `Ets.waiters/1`
     with tape length (`Ets.checkpoints/2`).
  3. Real-time event stream: `:telemetry.attach_many` on
     `AshPPlan.Reactor.Middleware.Observation.events/0` in mount/3; every step
     lifecycle event from REAL `Workflow.Runtime` runs lands here (last 50,
     newest first). Handler id is pid-scoped so multiple views don't collide;
     `terminate/2` detaches.
  4. Standing: the real durable standing tape — `Ets.standing/2` checkpoints
     (task_succeeded entries with snapshotted outputs) per run — surfaced in
     the run rows and the standing panel.
  5. FinOps panel + GCP lifecycle side nav (link to the explorer route).

  Form-to-run: the submit form starts a REAL durable `ontology_only` run
  (`AshPPlan.Examples.Runners.OntologyOnly.run_durable/2` on the dashboard's
  own store with the submitted run_id); the telemetry stream then shows that
  run's step events in real time. Anti-vacuity: with no runs the stream is
  empty — rows appear only from real executions.
  """

  use Phoenix.LiveView

  attr(:rest, :global)
  slot(:inner_block, required: true)

  defp card(assigns) do
    ~H"""
    <div class="rounded-lg border bg-white p-4 shadow-sm" {@rest}>
      {render_slot(@inner_block)}
    </div>
    """
  end

  attr(:color, :string, default: "gray")
  attr(:size, :string, default: "md")
  attr(:rest, :global)
  slot(:inner_block, required: true)

  defp badge(assigns) do
    ~H"""
    <span
      class={["inline-block rounded px-2 py-0.5 font-medium", @size == "xs" && "text-xs", "badge-#{@color}"]}
      {@rest}
    >
      {render_slot(@inner_block)}
    </span>
    """
  end

  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Reactor.Middleware.Observation
  alias AshPPlan.Reactor.Middleware.Telemetry
  alias AshPPlan.Workflow.Runtime

  @runner AshPPlan.Examples.Runners.OntologyOnly
  @events_kept 50
  @terminate_timeout_ms 1_000
  @max_runs 200

  # -- lifecycle ----------------------------------------------------------------

  @impl true
  def mount(_params, _session, socket) do
    # The static (disconnected) render must not start a store or attach
    # telemetry: only the connected LiveView process owns those resources.
    {store, watcher} =
      if connected?(socket) do
        {:ok, store} = Ets.start_link()
        {:ok, watcher} = start_telemetry_watcher(self())
        {store, watcher}
      else
        {nil, nil}
      end

    {:ok,
     socket
     |> assign(:store, store)
     |> assign(:telemetry_watcher, watcher)
     |> assign(:events, [])
     |> assign(:runs, [])
     |> assign(:durable_states, %{})
     |> assign(:run_order, [])
     |> assign(:active_run_id, nil)
     |> assign(:capabilities, AshPPlan.Workflow.CapabilityCatalog.all())
     |> assign(:providers, AshPPlan.Test.Examples.ProviderIndex.modules())
     |> assign(:sim, AshPPlan.MarketplaceSim.LifecycleLive.simulate(5_000_000, 400_000, 70))}
  end

  # Telemetry attach/detach is owned by a dedicated watcher process that
  # monitors the LiveView pid. terminate/2 is not guaranteed to run on a
  # crash/reconnect cycle, so cleanup is tied to the :DOWN monitor instead —
  # a crashed LiveView can no longer leak its telemetry handler.
  @doc false
  def start_telemetry_watcher(lv_pid) do
    handler = handler_id(lv_pid)

    # Unlinked spawn: the watcher must survive its owner's crash long enough
    # to detach — linking it here would reproduce the leak it exists to fix.
    parent = self()
    attach_ref = make_ref()

    watcher =
      spawn(fn ->
        ref = Process.monitor(lv_pid)

        :ok =
          :telemetry.attach_many(
            handler,
            Observation.events() ++ Telemetry.events(),
            &__MODULE__.relay/4,
            lv_pid
          )

        send(parent, {:attached, attach_ref})

        receive do
          {:DOWN, ^ref, :process, ^lv_pid, _reason} ->
            :telemetry.detach(handler)

          {:stop, _terminate_ref} ->
            Process.demonitor(ref, [:flush])
            :telemetry.detach(handler)
        end
      end)

    # Attach ack: no caller proceeds until the handler is live, so no early
    # event can be missed. Bounded; a watcher that died before attaching
    # surfaces as an error rather than a hang.
    mon = Process.monitor(watcher)

    receive do
      {:attached, ^attach_ref} ->
        Process.demonitor(mon, [:flush])
        {:ok, watcher}

      {:DOWN, ^mon, :process, ^watcher, reason} ->
        {:error, {:watcher_died, reason}}
    after
      @terminate_timeout_ms ->
        Process.demonitor(mon, [:flush])
        Process.exit(watcher, :kill)
        {:error, :attach_timeout}
    end
  end

  @impl true
  def terminate(_reason, socket) do
    if watcher = socket.assigns[:telemetry_watcher] do
      ref = Process.monitor(watcher)
      send(watcher, {:stop, ref})

      # Bounded: a wedged watcher must not deadlock the terminating LiveView.
      receive do
        {:DOWN, ^ref, :process, ^watcher, _} -> :ok
      after
        @terminate_timeout_ms ->
          Process.demonitor(ref, [:flush])
          :ok
      end
    end

    if store = socket.assigns[:store] do
      try do
        GenServer.stop(store, :normal)
      catch
        :exit, _ -> :ok
      end
    end

    :ok
  end

  # -- events -------------------------------------------------------------------

  @impl true
  def handle_event("start_run", %{"run" => %{"run_id" => run_id}}, socket)
      when is_binary(run_id) do
    run_id = String.trim(run_id)

    if run_id != "" and Regex.match?(~r/^[A-Za-z0-9_-]{1,64}$/, run_id) and
         socket.assigns.store != nil do
      start_run(socket, run_id)
    else
      {:noreply,
       put_flash(socket, :error, "Run ID must be 1-64 characters of letters, digits, _ or -.")}
    end
  end

  def handle_event("signal_confirm", %{"run_id" => run_id}, socket) when is_binary(run_id) do
    case Map.fetch(socket.assigns.durable_states, run_id) do
      :error ->
        {:noreply,
         socket
         |> put_flash(:error, "Unknown or expired run #{run_id}; refreshed the run ledger.")
         |> refresh()}

      {:ok, state} ->
        signal_confirm(socket, run_id, state)
    end
  end

  def handle_event(_event, _params, socket) do
    {:noreply, put_flash(socket, :error, "Malformed request ignored.")}
  end

  defp start_run(socket, run_id) do
    socket = assign(socket, :active_run_id, run_id)

    # REAL durable run through the durable engine over the dashboard's own ETS
    # store: parks on the `confirm` gate, emitting step telemetry en route.
    case @runner.run_durable(%{}, store: socket.assigns.store, run_id: run_id) do
      {:ok, state} ->
        {:noreply,
         socket
         |> track_run(run_id, state)
         |> refresh()}

      {:error, err} ->
        {:noreply,
         socket
         |> put_flash(
           :error,
           "Run #{run_id} failed to start: #{run_error_reason(err)}"
         )
         |> refresh()}
    end
  end

  # Oldest-first eviction keeps tracked runs and durable_states at @max_runs.
  defp track_run(socket, run_id, state) do
    order = Enum.reject(socket.assigns.run_order, &(&1 == run_id)) ++ [run_id]
    {evicted, kept} = Enum.split(order, max(length(order) - @max_runs, 0))

    socket
    |> assign(:run_order, kept)
    |> assign(
      :durable_states,
      socket.assigns.durable_states |> Map.put(run_id, state) |> Map.drop(evicted)
    )
  end

  defp signal_confirm(socket, run_id, state) do
    with {:ok, explained} <- Runtime.explain(state) do
      waiting = explained.durable.waiting_on

      case waiting do
        [wait] ->
          case @runner.resume(state, signal: {wait, %{approved: true}}) do
            {:ok, _resumed} ->
              {:noreply, refresh(socket)}

            other ->
              {:noreply,
               socket
               |> put_flash(:error, "Run #{run_id} resume refused: #{inspect(other)}")
               |> refresh()}
          end

        [] ->
          {:noreply, put_flash(socket, :error, "Run #{run_id} is not waiting on any gate.")}

        ambiguous ->
          {:noreply,
           put_flash(
             socket,
             :error,
             "Run #{run_id} waits on #{length(ambiguous)} gates; signal them individually."
           )}
      end
    else
      other ->
        {:noreply, put_flash(socket, :error, "Run #{run_id} explain refused: #{inspect(other)}")}
    end
  end

  # -- telemetry ----------------------------------------------------------------

  @doc false
  def relay(event_name, _measurements, metadata, pid) do
    send(pid, {__MODULE__, :telemetry, event_name, metadata})
  end

  @impl true
  def handle_info({__MODULE__, :telemetry, event_name, metadata}, socket) do
    with [phase | rest] <- Enum.reverse(event_name),
         [prefix | _] <- rest do
      # Explicit run_id attribution: only events carrying their own run_id
      # are tagged with it — unrelated traffic is never attributed to the
      # dashboard's active run.
      row = %{
        time: System.system_time(:millisecond),
        run_id: to_string(metadata[:run_id] || ""),
        task: to_string(metadata[:step] || metadata[:task] || ""),
        activity: to_string("#{prefix}.#{phase}")
      }

      socket =
        socket
        |> assign(:events, [row | socket.assigns.events] |> Enum.take(@events_kept))

      {:noreply, refresh(socket)}
    else
      # Malformed/short event names are skipped, never crashed on.
      _ -> {:noreply, socket}
    end
  end

  def handle_info(_other, socket), do: {:noreply, socket}

  # -- render -------------------------------------------------------------------

  @impl true
  def render(assigns) do
    ~H"""
    <div class="mx-auto max-w-6xl p-6 space-y-8">
      <div id="flashes">
        <div
          :for={{kind, msg} <- @flash}
          class="rounded p-3 mb-2 text-sm"
          data-flash-kind={kind}
        >
          {msg}
        </div>
      </div>
      <section id="dash-hero">
        <h1 class="text-2xl font-bold">ash_pplan Fleet Dashboard</h1>
        <div class="flex gap-2">
          <.link navigate="/" class="underline text-sm">Lifecycle Explorer</.link>
          <.link navigate="/dashboard" class="underline text-sm">Dashboard</.link>
        </div>
        <div class="mt-3 grid grid-cols-4 gap-4">
          <.card data-kpi="capabilities">
            <div class="text-3xl font-bold">{length(@capabilities)}</div>
            <div class="text-sm text-slate-600">Capabilities</div>
          </.card>
          <.card data-kpi="providers">
            <div class="text-3xl font-bold">{length(@providers)}</div>
            <div class="text-sm text-slate-600">Providers</div>
          </.card>
          <.card data-kpi="runs">
            <div class="text-3xl font-bold">{length(@runs)}</div>
            <div class="text-sm text-slate-600">Durable Runs</div>
          </.card>
          <.card data-kpi="events">
            <div class="text-3xl font-bold">{length(@events)}</div>
            <div class="text-sm text-slate-600">Live Step Events</div>
          </.card>
        </div>
      </section>

      <section id="form-to-run">
        <h2 class="text-lg font-semibold mb-2">Start a REAL durable run</h2>
        <.form
          id="start-run-form"
          for={%{}}
          phx-submit="start_run"
          class="flex items-end gap-4"
        >
          <label class="text-sm">
            Run ID
            <input type="text" name="run[run_id]" value="" placeholder="my-run-1" />
          </label>
          <button type="submit" class="pc-button pc-button--primary" data-action="start-run">
            Start durable run
          </button>
        </.form>
      </section>

      <section id="runs">
        <h2 class="text-lg font-semibold mb-2">Durable Runs (real ETS ledger)</h2>
        <div class="space-y-2" data-run-table>
          <div
            :for={run <- @runs}
            class="flex gap-4 items-center rounded border p-3 text-sm"
            data-run-row={run.run_id}
          >
            <span class="font-mono">{run.run_id}</span>
            <.badge color={
              cond do
                run.status == :completed -> "success"
                run.halted_on != nil -> "warning"
                true -> "danger"
              end
            } size="xs">
              {run.status}
            </.badge>
            <span class="text-slate-500">{run.plan}</span>
            <span>waiters: {run.waiter_count}</span>
            <span>tape: {run.tape_length}</span>
            <span :if={run.halted_on != nil}>halted on: {run.halted_on}</span>
            <button
              :if={run.halted_on != nil and run.waiter_count == 1}
              phx-click="signal_confirm"
              phx-value-run_id={run.run_id}
              class="pc-button pc-button--sm"
              data-action="signal-confirm"
            >
              signal + resume
            </button>
          </div>
        </div>
      </section>

      <section id="stream">
        <h2 class="text-lg font-semibold mb-2">Real-Time Step Events (newest first)</h2>
        <div class="space-y-1" data-event-stream>
          <div
            :for={event <- @events}
            class="flex gap-4 text-xs font-mono rounded bg-slate-100 p-2"
            data-event-row={event.run_id}
            data-activity={event.activity}
          >
            <span>{event.run_id}</span>
            <span>{event.task}</span>
            <span>{event.activity}</span>
          </div>
        </div>
      </section>

      <section id="standing">
        <h2 class="text-lg font-semibold mb-2">Standing Tape (real checkpoints)</h2>
        <.card data-standing-panel>
          <%= if @runs == [] do %>
            <div class="text-sm text-slate-500" data-standing-empty>no runs yet</div>
          <% else %>
            <div :for={run <- @runs} class="font-mono text-xs">
              <span data-standing-run={run.run_id}>{run.run_id}</span>:
              <span data-standing-labels>{Enum.join(run.standing, " | ")}</span>
            </div>
          <% end %>
        </.card>
      </section>

      <section id="catalog">
        <h2 class="text-lg font-semibold mb-2">Capability Catalog</h2>
        <div class="grid grid-cols-4 gap-2" data-capability-grid>
          <div
            :for={cap <- @capabilities}
            class="text-xs font-mono rounded border p-2"
            data-capability={cap.id}
          >
            {cap.id}
            <.badge color="gray" size="xs">{cap.family}</.badge>
          </div>
        </div>
      </section>

      <section id="finops">
        <h2 class="text-lg font-semibold mb-2">FinOps Commitment Panel</h2>
        <div class="grid grid-cols-4 gap-4 text-sm">
          <.card data-finops="gain">
            <div class="text-2xl font-bold">{@sim.gain_pct}%</div>
            <div class="text-xs text-slate-600">Pool Gain</div>
          </.card>
          <.card data-finops="organic">
            <div class="text-2xl font-bold">{@sim.organic_burn}</div>
            <div class="text-xs text-slate-600">Organic Burn</div>
          </.card>
          <.card data-finops="remaining">
            <div class="text-2xl font-bold">{@sim.remaining_pool}</div>
            <div class="text-xs text-slate-600">Remaining Pool</div>
          </.card>
          <.card data-finops="post-deal">
            <div class="text-2xl font-bold">{@sim.post_deal_pool}</div>
            <div class="text-xs text-slate-600">Post-Deal Pool</div>
          </.card>
        </div>
      </section>
    </div>
    """
  end

  defp refresh(%{assigns: %{store: nil}} = socket), do: socket

  defp refresh(socket) do
    store = socket.assigns.store
    tracked = MapSet.new(socket.assigns.run_order)

    runs =
      store
      |> Ets.list_runs()
      |> Enum.filter(&MapSet.member?(tracked, &1.id))
      |> Enum.map(fn run ->
        waiters = store |> Ets.waiters(run.id) |> List.wrap()
        _checkpoints = store |> Ets.checkpoints(run.id) |> List.wrap()

        standing = store |> Ets.standing(run.id) |> List.wrap()

        %{
          run_id: run.id,
          status: run.status,
          plan: run.plan_iri,
          halted_on: halted_on(waiters),
          waiter_count: length(waiters),
          tape_length: length(standing),
          standing: Enum.map(standing, &"#{&1.label}")
        }
      end)
      |> Enum.sort_by(& &1.run_id)

    assign(socket, :runs, runs)
  end

  defp run_error_reason(%{reason: reason}) when reason != nil, do: inspect(reason)
  defp run_error_reason(err), do: inspect(err)

  # nil when nothing is parked, else the first waiter's name (never `false`).
  defp halted_on([]), do: nil
  defp halted_on([first | _]), do: first.name

  defp handler_id(pid), do: "mp_dash_#{inspect(pid)}"
end

defmodule AshPPlan.MarketplaceSim.ErrorView do
  @moduledoc false

  def render("500.html", _assigns), do: "Internal Server Error"
  def render("404.html", _assigns), do: "Not Found"
  def render(_, _assigns), do: "Error"
end

defmodule AshPPlan.MarketplaceSim.Router do
  @moduledoc false

  use Phoenix.Router
  import Phoenix.LiveView.Router

  pipeline :browser do
    plug(:accepts, ["html"])
    plug(:fetch_session)
    plug(:fetch_live_flash)
  end

  scope "/", AshPPlan.MarketplaceSim do
    pipe_through(:browser)

    live("/", LifecycleLive)
    live("/dashboard", DashboardLive)
  end
end

defmodule AshPPlan.MarketplaceSim.Endpoint do
  @moduledoc """
  Test-support endpoint for the marketplace-sim court, with a real serving mode.

  In tests: `server: false` (default — no inline server config, no Application
  env), Phoenix.LiveViewTest drives it through Phoenix.ConnTest.

  Serving mode: `bin/dashboard` boots it with `Application.put_env` setting
  `server: true` + bandit HTTP on `DASHBOARD_PORT` (default 4100). See
  `bin/dashboard_boot.exs`.

  AshAdmin branch decision ("strip for parts"): ash_pplan has exactly one Ash
  resource — `AshPPlan.Reactor.GenericActionBridge.Resource`, an internal test
  bridge declaring no user-facing domain (not in mix.exs, no Ash.Domain used as
  a user surface). Mounting AshAdmin over a synthetic bridge adds no admin
  surface, so this court takes the strip-for-parts branch: no AshAdmin mount,
  no AshPhoenix.Form — the dashboard runs real `Workflow.Runtime` runs through
  plain LiveView events instead.
  """

  use Phoenix.Endpoint,
    otp_app: :ash_pplan,
    secret_key_base: String.duplicate("a", 64),
    pubsub_server: AshPPlan.MarketplaceSim.PubSub,
    adapter: Bandit.PhoenixAdapter,
    render_errors: [view: AshPPlan.MarketplaceSim.ErrorView, accepts: ~w(html json)],
    live_view: [signing_salt: "mpsim2610"]

  plug(Plug.Session,
    store: :cookie,
    key: "mpsim_sid",
    signing_salt: "mpsim2610"
  )

  plug(AshPPlan.MarketplaceSim.Router)
end
