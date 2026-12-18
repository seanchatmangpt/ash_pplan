defmodule AshPPlan.HPF.PQCDomains do
  @moduledoc """
  Finite data fixtures for the HPF kernel: hybrid post-quantum key rollout domains.

  Transition shape mirrors the autofde FOND payload: `state => action => [outcomes]`.
  Pure data; no processes.
  """

  @doc """
  Hybrid-key rollout with a retry cycle: `rotate_key` may land in `:migrated` or retry from
  `:hybrid_staged`. Strong-cyclic under `hybrid_rollout_policy/0`.
  """
  @spec hybrid_rollout() :: map()
  def hybrid_rollout do
    %{
      initial: :classical,
      goals: [:migrated],
      transitions: %{
        classical: %{provision_hybrid: [:hybrid_staged]},
        hybrid_staged: %{rotate_key: [:migrated, :hybrid_staged]}
      }
    }
  end

  @doc "The strong-cyclic policy for `hybrid_rollout/0`."
  @spec hybrid_rollout_policy() :: map()
  def hybrid_rollout_policy, do: %{classical: :provision_hybrid, hybrid_staged: :rotate_key}

  @doc "Same domain with the escape outcome removed: the retry cycle can never reach the goal."
  @spec retry_without_escape() :: map()
  def retry_without_escape do
    base = hybrid_rollout()

    %{
      base
      | transitions: %{
          base.transitions
          | hybrid_staged: %{rotate_key: [:hybrid_staged]}
        }
    }
  end

  @doc "Dead-end rollback domain: `rotate_key` can only brick the node (`0xE52D`)."
  @spec dead_end_rollback() :: map()
  def dead_end_rollback do
    %{
      initial: :classical,
      goals: [:migrated],
      transitions: %{
        classical: %{rotate_key: [:bricked]},
        bricked: %{}
      }
    }
  end

  @doc "HTN domain whose root task has no method and is not primitive (`0xE830`)."
  @spec methodless_htn() :: map()
  def methodless_htn do
    %{initial: [:classical], goal: [:migrated], primitives: %{}, methods: %{}}
  end

  @doc "HTN domain that decomposes `:rollout` into stage then rotate."
  @spec rollout_htn() :: map()
  def rollout_htn do
    %{
      initial: [:classical],
      goal: [:migrated],
      primitives: %{
        provision_hybrid: %{pre: [:classical], add: [:hybrid_staged], del: [:classical]},
        rotate_key: %{pre: [:hybrid_staged], add: [:migrated], del: [:hybrid_staged]}
      },
      methods: %{
        rollout: [%{name: :staged, pre: [:classical], subtasks: [:provision_hybrid, :rotate_key]}]
      }
    }
  end

  @doc "HTN domain whose method recurses on itself with unchanged state (cyclic decomposition)."
  @spec cyclic_htn() :: map()
  def cyclic_htn do
    %{
      initial: [:classical],
      goal: [:migrated],
      primitives: %{},
      methods: %{rollout: [%{name: :again, pre: [], subtasks: [:rollout]}]}
    }
  end

  @doc "A well-formed `AshPPlan.HPF.Pipeline.run/1` spec over `hybrid_rollout/0`."
  @spec rollout_spec() :: map()
  def rollout_spec do
    %{
      steps: [
        %{id: "provision", effect: :write, compensator: "deprovision"},
        %{id: "deprovision", effect: :write, compensator: "provision"},
        %{id: "gate", kind: :tau},
        %{
          id: "rotate",
          kind: :loop,
          effect: :write,
          compensator: "rollback_key",
          max_iterations: 3
        }
      ],
      order_edges: [{"provision", "gate"}, {"gate", "rotate"}],
      choice_edges: [],
      known_compensators: ["rollback_key"],
      leases: [
        %{
          lease_id: "lease-1",
          ticket_urn: "urn:sjira:ticket:hpf-rollout-1",
          holder: "hpf-kernel",
          acquired_iso: "2026-12-11T12:00:00-08:00",
          ttl_s: 600
        }
      ],
      htn: %{domain: rollout_htn(), root: :rollout},
      fond: %{
        domain: hybrid_rollout(),
        policy: hybrid_rollout_policy(),
        provenance: :verified
      },
      profile: :cnsa2_nss
    }
  end
end
