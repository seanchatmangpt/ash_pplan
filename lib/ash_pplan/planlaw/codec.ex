defmodule AshPPlan.Planlaw.Codec do
  @moduledoc """
  Pure-Elixir Ring-0/Ring-1 binary wire codec for `planlaw_wasm.wasm`.

  Implements:
  - `planlaw-slice-v1` request/response envelopes (`<<opcode::16-little, len::32-little, payload::binary>>`)
  - `PLAWAOD1` columnar framing with 352-byte `CTRT0001` Merkle + `sha512_32` trailer
  - `planlaw_seal` receipt request/response binary codec
  - Complete 32-opcode registry (`0x0301..=0x0320`) matching `planlaw-abi`
  - Canonical `G_HEX` refusal code mapping (`0xE301`, `0xE501..=0xE514`, `0xE605`, `0xE8xx`, `0xE9xx`)

  100% pure Elixir (`FMAM_POPCORN=1` safe), zero JSON, zero ambient wall clock.
  """

  import Bitwise

  @protocol_id "planlaw-slice-v1"
  @aod_magic "PLAWAOD1"
  @trailer_magic "CTRT0001"
  @ni_sha512_prefix "ni:///sha-512;"

  @schema_domain <<"planlaw-aod-schema-v1", 0>>
  @merkle_page_domain <<"planlaw-aod-page-v1", 0>>
  @merkle_node_domain <<"planlaw-aod-node-v1", 0>>
  @empty_merkle_domain <<"planlaw-aod-empty-merkle-v1", 0>>

  @abi_version 1
  @header_bytes 64
  @dir_entry_bytes 32
  @trailer_bytes 352
  @min_frame_bytes 416
  @max_dir_count 65_536
  @max_frame_bytes 1 <<< 30

  @pqc_col_id 0xFFFF_FFFE
  @refusal_witness_col_id 0xFFFF_FFF0
  @sig_scheme_unsealed 0
  @sig_scheme_mldsa87 0x0408

  @flag_response 1 <<< 0
  @flag_refusal 1 <<< 1
  @flag_has_pqc 1 <<< 2

  @opcode_entries [
    {0x0301, :solve_classical_satisficing, "SolveClassicalSatisficing",
     "planlaw_classical::ehc_gbfs"},
    {0x0302, :solve_classical_optimal, "SolveClassicalOptimal", "planlaw_classical::astar_lmcut"},
    {0x0303, :solve_width_novelty, "SolveWidthNovelty", "planlaw_width::iw_bfws"},
    {0x0304, :solve_htn_progression, "SolveHtnProgression", "planlaw_htn::csr_progression"},
    {0x0305, :solve_fond_strong_cyclic, "SolveFondStrongCyclic", "planlaw_fond::and_star_cyclic"},
    {0x0306, :solve_chronicle_stn, "SolveChronicleStn", "planlaw_chronicle::stn_farkas"},
    {0x0307, :eval_derived_datalog, "EvalDerivedDatalog", "planlaw_datalog::purrdf_seminaive"},
    {0x0308, :solve_epistemic_rollout, "SolveEpistemicRollout", "planlaw_epistemic::lrtdp_mcts"},
    {0x0309, :solve_minimax_lp, "SolveMinimaxLp", "planlaw_lp::simplex_saddle_i64"},
    {0x030A, :clear_stable_matching, "ClearStableMatching",
     "planlaw_clearing::gale_shapley_roth"},
    {0x030B, :clear_vcg_combinatorial, "ClearVcgCombinatorial",
     "planlaw_clearing::vcg_clarke_pivot"},
    {0x030C, :verify_ocel_conformance, "VerifyOcelConformance",
     "planlaw_ocel::powl_token_replay"},
    {0x030D, :clear_core_auction, "ClearCoreAuction", "planlaw_clearing::core_auction"},
    {0x030E, :dispatch_work_orders, "DispatchWorkOrders", "planlaw_clearing::dispatch_mcf"},
    {0x030F, :dispatch_auto_dfcm, "DispatchAutoDfcm", "planlaw_abi::structural_router"},
    {0x0310, :solve_correlated_equilibrium, "SolveCorrelatedEquilibrium",
     "planlaw_lp::ce_simplex"},
    {0x0311, :revenue_myerson_auction, "RevenueMyersonAuction", "planlaw_lp::myerson_ironed"},
    {0x0312, :align_ocel_optimal, "AlignOcelOptimal", "planlaw_ocel::align_dijkstra"},
    {0x0313, :detect_drift_spc, "DetectDriftSpc", "planlaw_ocel::drift_spc"},
    {0x0314, :replay_object_centric, "ReplayObjectCentric", "planlaw_ocel::objcentric_flatten"},
    {0x0315, :admit_powl_legacy, "AdmitPowlLegacy", "planlaw_powl::admit_legacy"},
    {0x0316, :check_powl_hitl_sese, "CheckPowlHitlSese", "planlaw_powl::check_sese"},
    {0x0317, :admit_semantic_shapes, "AdmitSemanticShapes", "planlaw_admit::admit"},
    {0x0318, :verify_witness_cert, "VerifyWitnessCert", "planlaw_cert::verify_witness"},
    {0x0319, :constructive_escalate, "ConstructiveEscalate",
     "planlaw_escalation::escalate_witness"},
    {0x031A, :social_choice_moulin, "SocialChoiceMoulin", "planlaw_clearing::moulin_median"},
    {0x031B, :clear_federated_admm, "ClearFederatedAdmm", "planlaw_admm::federated_clear"},
    {0x031C, :replan_ortact_hdrtp, "ReplanOrtactHdrtp", "planlaw_hdrtp::replan_ortact"},
    {0x031D, :clear_syndicate_escrow, "ClearSyndicateEscrow", "planlaw_escrow::net_syndicate"},
    {0x031E, :solve_fond_htn_acyclic, "SolveFondHtnAcyclic", "planlaw_fond::method_fond_acyclic"},
    {0x031F, :solve_fond_htn_cyclic, "SolveFondHtnCyclic", "planlaw_fond::method_fond_cyclic"},
    {0x0320, :solve_classical_incremental_lmcut, "SolveClassicalIncrementalLmcut",
     "planlaw_classical::lmcut_incremental"}
  ]

  @opcodes Enum.map(@opcode_entries, &elem(&1, 0))

  @opcode_by_code Map.new(@opcode_entries, fn {code, name, variant, auth} ->
                    hex =
                      "0x" <>
                        (code
                         |> Integer.to_string(16)
                         |> String.upcase()
                         |> String.pad_leading(4, "0"))

                    {code,
                     %{code: code, hex: hex, name: name, rust_variant: variant, authority: auth}}
                  end)

  @opcode_by_name Map.new(@opcode_entries, fn {code, name, _variant, _auth} -> {name, code} end)

  @refusal_entries [
    {0xE101, :err_wire_grammar_invalid},
    {0xE201, :err_dflss_lease_expired_or_replayed},
    {0xE20D, :err_hfp2_reasoner_timeout},
    {0xE210, :err_kingman_utilization_ceiling_exceeded},
    {0xE301, :ontology_hygiene},
    {0xE302, :shacl_closed_world_violation},
    {0xE304, :ring0_forbidden_dependency},
    {0xE409, :g_quarantine_promotion_refused},
    {0xE501, :ungrounded_fact},
    {0xE502, :bad_slice},
    {0xE503, :bad_opcode},
    {0xE504, :ordering_cycle},
    {0xE505, :unstratified_negation},
    {0xE506, :host_source_missing},
    {0xE507, :arena_ceiling},
    {0xE508, :budget_exhausted},
    {0xE509, :unsat_goal},
    {0xE50A, :no_strong_cyclic_policy},
    {0xE50B, :negative_temporal_cycle},
    {0xE50C, :belief_collapse},
    {0xE50D, :infeasible_reserve_band},
    {0xE50E, :no_matching_solver_signature},
    {0xE50F, :reserved},
    {0xE510, :invalid_preference_rank},
    {0xE511, :superadditive_overflow},
    {0xE512, :trace_deviation},
    {0xE513, :cohomological_support_obstruction},
    {0xE514, :safety_barrier_collapse},
    {0xE52D, :fond_not_strong_cyclic},
    {0xE52E, :cyclic_choice},
    # active P28-SIL target of reserved_no_emit alias 0xE549 (VAULT_ISOLATION_ANONYMITY_FIREWALL)
    {0xE597, :anonymity_zero_egress_breach},
    {0xE550, :weekend_blackout},
    {0xE605, :proof_absent},
    {0xE607, :err_pccfv2_768b_conservation_mismatch},
    {0xE620, :heuristic_upward_commit_forbidden},
    {0xE801, :unanchored_internal_syntax},
    {0xE811, :seal_tamper},
    {0xE812, :vacuous_or_unconverged_ifr},
    {0xE817, :build_budget},
    {0xE820, :crypto_downgrade_or_sig_invalid},
    {0xE821, :nss_prohibited_algorithm},
    {0xE822, :non_hsm_lms_signing},
    {0xE823, :standalone_lattice_prohibited},
    {0xE824, :crypto_profile_mismatch},
    {0xE830, :htn_unsatisfiable},
    {0xE833, :non_separable_unsound},
    {0xE834, :missing_saga_compensator},
    {0xE835, :tau_state_leak},
    {0xE864, :popcorn_js_run_or_guard_forbidden},
    {0xE880, :blank_node_forbidden},
    {0xE881, :private_http_iri_forbidden},
    {0xE882, :digest_mismatch},
    {0xE88F, :loop_horizon_exceeded},
    {0xE890, :powl_non_separable_or_cyclic},
    {0xE891, :saga_incomplete_or_dual_pivot},
    {0xE894, :process_evidence_unaligned},
    {0xE895, :ambient_clock_forbidden},
    {0xE896, :a2a_mcp_idempotency_conflict},
    {0xE897, :missing_pre_tau_forward_receipt},
    {0xE898, :powl2_non_frontier_binding},
    {0xE906, :branch_sync_violation},
    {0xE908, :heuristic_as_proof_forbidden},
    {0xE909, :escort_weight_non_positive},
    {0xE90C, :loop_variant_horizon_exceeded},
    {0xE90D, :wasm_soak_page_growth},
    {0xEB10, :blackboard_alignment}
  ]

  @refusal_names Map.new(@refusal_entries)

  @foreign_do_not_emit_codes MapSet.new([0xE605 | Enum.to_list(0xE501..0xE514)])
  @reserved_no_emit_codes MapSet.new([0xE906, 0xE908, 0xE909])
  @unregistered_codes MapSet.new([0xE90C, 0xE90D])

  @refusal_atoms Map.new(@refusal_entries, fn {code, _name} ->
                   hex =
                     "0x" <>
                       (code
                        |> Integer.to_string(16)
                        |> String.upcase()
                        |> String.pad_leading(4, "0"))

                   {code, String.to_atom(hex)}
                 end)

  @refusal_atom_by_hex Map.new(@refusal_atoms, fn {code, atom} ->
                         hex =
                           "0x" <>
                             (code
                              |> Integer.to_string(16)
                              |> String.upcase()
                              |> String.pad_leading(4, "0"))

                         {hex, atom}
                       end)

  @phys_to_code %{
    bitmap: 1,
    u32: 2,
    i64: 3,
    u64: 4,
    csr_offsets: 5,
    fixed_bitset: 6,
    bytes_blob: 7
  }

  @code_to_phys %{
    1 => :bitmap,
    2 => :u32,
    3 => :i64,
    4 => :u64,
    5 => :csr_offsets,
    6 => :fixed_bitset,
    7 => :bytes_blob
  }

  @phys_schema_names %{
    bitmap: "Bitmap",
    u32: "U32",
    i64: "I64",
    u64: "U64",
    csr_offsets: "CsrOffsets",
    fixed_bitset: "FixedBitset",
    bytes_blob: "BytesBlob"
  }

  @classical_rows [
    {1, :u32, 0},
    {10, :fixed_bitset, 0},
    {11, :fixed_bitset, 0},
    {12, :fixed_bitset, 0},
    {13, :i64, 0},
    {14, :u64, 0},
    {15, :u64, 0},
    {100, :u32, 0},
    {101, :i64, 0}
  ]

  @htn_rows [
    {1, :u32, 0},
    {10, :fixed_bitset, 0},
    {11, :fixed_bitset, 0},
    {12, :fixed_bitset, 0},
    {28, :fixed_bitset, 0},
    {13, :i64, 0},
    {14, :u64, 0},
    {15, :u64, 0},
    {20, :u32, 0},
    {21, :u32, 0},
    {22, :u32, 0},
    {23, :csr_offsets, 0},
    {24, :u32, 0},
    {25, :csr_offsets, 0},
    {26, :u32, 0},
    {27, :u32, 0},
    {29, :u32, 0},
    {100, :u32, 0},
    {101, :i64, 0}
  ]

  @fond_rows [
    {1, :u32, 0},
    {30, :bitmap, 0},
    {31, :csr_offsets, 0},
    {32, :u32, 0},
    {33, :csr_offsets, 0},
    {34, :u32, 0},
    {100, :u32, 0},
    {101, :u32, 0}
  ]

  @stn_rows [
    {1, :u32, 0},
    {40, :u32, 0},
    {41, :u32, 0},
    {42, :i64, 0},
    {100, :i64, 0},
    {101, :u32, 0},
    {102, :u32, 0},
    {103, :u32, 0},
    {104, :u32, 0},
    {105, :i64, 0},
    {106, :i64, 0}
  ]

  @datalog_rows [
    {1, :u32, 0},
    {50, :u32, 0},
    {51, :u32, 0},
    {52, :csr_offsets, 0},
    {53, :u32, 0},
    {54, :u32, 0},
    {55, :csr_offsets, 0},
    {56, :u32, 0},
    {57, :csr_offsets, 0},
    {58, :u32, 0},
    {59, :bitmap, 0},
    {60, :csr_offsets, 0},
    {61, :u32, 0},
    {100, :csr_offsets, 0},
    {101, :u32, 0},
    {102, :u32, 0}
  ]

  @epistemic_rows [
    {1, :u32, 0},
    {2, :i64, 0},
    {70, :i64, 0},
    {71, :bitmap, 0},
    {72, :csr_offsets, 0},
    {73, :i64, 0},
    {74, :u32, 0},
    {75, :i64, 0},
    {100, :u32, 0},
    {101, :i64, 0},
    {102, :i64, 0}
  ]

  @lp_rows [
    {1, :u32, 0},
    {80, :csr_offsets, 0},
    {81, :u32, 0},
    {82, :i64, 0},
    {83, :i64, 0},
    {84, :i64, 0},
    {100, :u32, 0},
    {101, :i64, 0},
    {102, :i64, 0},
    {103, :i64, 0},
    {104, :i64, 0},
    {105, :i64, 0}
  ]

  @matching_rows [
    {1, :u32, 0},
    {90, :u32, 0},
    {91, :u32, 0},
    {92, :u32, 0},
    {93, :u32, 0},
    {100, :u32, 0},
    {101, :u32, 0}
  ]

  @vcg_rows [
    {1, :u32, 0},
    {95, :u32, 0},
    {96, :u64, 0},
    {97, :i64, 0},
    {100, :i64, 0},
    {101, :u32, 0},
    {102, :i64, 0}
  ]

  @ocel_rows [
    {1, :u32, 0},
    {110, :csr_offsets, 0},
    {111, :u32, 0},
    {112, :csr_offsets, 0},
    {113, :u32, 0},
    {114, :u32, 0},
    {115, :u32, 0},
    {116, :bitmap, 0},
    {117, :csr_offsets, 0},
    {118, :u32, 0},
    {119, :bytes_blob, 0},
    {100, :u32, 0},
    {101, :u32, 0},
    {102, :u32, 0},
    {103, :u32, 0},
    {104, :u32, 0},
    {105, :u32, 0},
    {106, :u32, 0}
  ]

  @auto_rows [
    {1, :u32, 0},
    {120, :bytes_blob, 0},
    {100, :u32, 0},
    {121, :bytes_blob, 0}
  ]

  @wave5_rows [
    {1, :bytes_blob, 0},
    {2, :bytes_blob, 0}
  ]

  @schema_tables %{
    0x0301 => @classical_rows,
    0x0302 => @classical_rows,
    0x0303 => @classical_rows,
    0x0304 => @htn_rows,
    0x0305 => @fond_rows,
    0x0306 => @stn_rows,
    0x0307 => @datalog_rows,
    0x0308 => @epistemic_rows,
    0x0309 => @lp_rows,
    0x030A => @matching_rows,
    0x030B => @vcg_rows,
    0x030C => @ocel_rows,
    0x030D => @wave5_rows,
    0x030E => @wave5_rows,
    0x030F => @auto_rows,
    0x0310 => @wave5_rows,
    0x0311 => @wave5_rows,
    0x0312 => @wave5_rows,
    0x0313 => @wave5_rows,
    0x0314 => @wave5_rows,
    0x0315 => @wave5_rows,
    0x0316 => @wave5_rows,
    0x0317 => @wave5_rows,
    0x0318 => @wave5_rows,
    0x0319 => @wave5_rows,
    0x031A => @wave5_rows,
    0x031B => @wave5_rows,
    0x031C => @wave5_rows,
    0x031D => @wave5_rows,
    0x031E => @wave5_rows,
    0x031F => @wave5_rows,
    0x0320 => @wave5_rows
  }

  @type g_hex_refusal :: %{
          required(:code) => atom(),
          required(:code_int) => non_neg_integer(),
          required(:hex) => String.t(),
          required(:name) => atom(),
          required(:reason) => atom(),
          required(:graph) => String.t(),
          required(:delta_e) => 0,
          required(:delta_s) => [],
          optional(atom()) => term()
        }

  @type opcode_info :: %{
          code: 0x0301..0x0320,
          hex: String.t(),
          name: atom(),
          rust_variant: String.t(),
          authority: String.t()
        }

  @type seal_receipt :: %{
          digest: <<_::256>>,
          sig_alg: String.t(),
          signature: binary(),
          canonical_nquads: String.t(),
          standing: :alive | :unverified
        }

  @doc "Wire protocol identifier (`\"planlaw-slice-v1\"`)."
  @spec protocol_id() :: String.t()
  def protocol_id, do: @protocol_id

  @doc "AoD frame magic (`\"PLAWAOD1\"`)."
  @spec aod_magic() :: binary()
  def aod_magic, do: @aod_magic

  @doc "AoD trailer magic (`\"CTRT0001\"`)."
  @spec trailer_magic() :: binary()
  def trailer_magic, do: @trailer_magic

  @doc "Reserved PQC signature column id (`0xFFFF_FFFE`)."
  @spec pqc_col_id() :: non_neg_integer()
  def pqc_col_id, do: @pqc_col_id

  @doc "Reserved refusal witness column id (`0xFFFF_FFF0`)."
  @spec refusal_witness_col_id() :: non_neg_integer()
  def refusal_witness_col_id, do: @refusal_witness_col_id

  @doc "All 32 pinned capability opcodes (`0x0301..=0x0320`)."
  @spec opcodes() :: [0x0301..0x0320]
  def opcodes, do: @opcodes

  @doc "Registry map of all 32 opcodes keyed by integer code."
  @spec opcode_registry() :: %{optional(0x0301..0x0320) => opcode_info()}
  def opcode_registry, do: @opcode_by_code

  @doc "Return true when `opcode` (integer or atom) is in `0x0301..=0x0320`."
  @spec valid_opcode?(non_neg_integer() | atom()) :: boolean()
  def valid_opcode?(code) when is_integer(code), do: Map.has_key?(@opcode_by_code, code)
  def valid_opcode?(name) when is_atom(name), do: Map.has_key?(@opcode_by_name, name)
  def valid_opcode?(_), do: false

  @doc "Resolve integer `0x0301..=0x0320` or atom name to `{:ok, u16}` or refusal `0xE503`."
  @spec resolve_opcode(non_neg_integer() | atom()) ::
          {:ok, 0x0301..0x0320} | {:error, g_hex_refusal()}
  def resolve_opcode(code) when is_integer(code) do
    if Map.has_key?(@opcode_by_code, code),
      do: {:ok, code},
      else: {:error, refusal_map(0xE503, %{opcode: code})}
  end

  def resolve_opcode(name) when is_atom(name) do
    case Map.fetch(@opcode_by_name, name) do
      {:ok, code} -> {:ok, code}
      :error -> {:error, refusal_map(0xE503, %{opcode: name})}
    end
  end

  def resolve_opcode(other), do: {:error, refusal_map(0xE503, %{opcode: other})}

  @doc "Return full opcode metadata for integer or atom."
  @spec opcode_info(non_neg_integer() | atom()) ::
          {:ok, opcode_info()} | {:error, g_hex_refusal()}
  def opcode_info(op) do
    with {:ok, code} <- resolve_opcode(op) do
      {:ok, Map.fetch!(@opcode_by_code, code)}
    end
  end

  @doc "Canonical `G_HEX` refusal table keyed by integer status code."
  @spec refusal_names() :: %{non_neg_integer() => atom()}
  def refusal_names, do: @refusal_names

  @doc "Look up refusal name atom for integer code."
  @spec refusal_name(non_neg_integer()) :: atom()
  def refusal_name(code) when is_integer(code), do: Map.get(@refusal_names, code, :unknown)

  @doc """
  Return the `refusal_registry.toml` standing classification for an integer refusal code.

  - `:active` for active codes (including `0xE597`, the active target of `reserved_no_emit`
    alias `0xE549`, and `0xEB10`, registered as active `REFUSAL_BAD_PREFIX`)
  - `:foreign_do_not_emit` for `0xE605` and `0xE501..0xE514`
  - `:reserved_no_emit` for `0xE906`, `0xE908`, `0xE909`
  - `:unregistered` for `0xE90C`, `0xE90D` (preserved for legacy `planlaw` decode compatibility)
  - `:unknown` for unmapped codes
  """
  @spec registry_status(non_neg_integer()) ::
          :active | :foreign_do_not_emit | :reserved_no_emit | :unregistered | :unknown
  def registry_status(code) when is_integer(code) do
    cond do
      MapSet.member?(@foreign_do_not_emit_codes, code) -> :foreign_do_not_emit
      MapSet.member?(@reserved_no_emit_codes, code) -> :reserved_no_emit
      MapSet.member?(@unregistered_codes, code) -> :unregistered
      Map.has_key?(@refusal_names, code) -> :active
      true -> :unknown
    end
  end

  def registry_status(_), do: :unknown

  @doc """
  Return `{:ok, owner_code}` for a deprecated `reserved_no_emit` code (`0xE906` -> `0xE80C`,
  `0xE908` -> `0xE802`, `0xE909` -> `0xE826`), or `:none` otherwise.
  """
  @spec canonical_owner(non_neg_integer()) :: {:ok, non_neg_integer()} | :none
  def canonical_owner(0xE906), do: {:ok, 0xE80C}
  def canonical_owner(0xE908), do: {:ok, 0xE802}
  def canonical_owner(0xE909), do: {:ok, 0xE826}
  def canonical_owner(_code), do: :none

  @doc "Return `true` iff `registry_status(code) == :active`."
  @spec active_hook_code?(non_neg_integer()) :: boolean()
  def active_hook_code?(code), do: registry_status(code) == :active

  @doc "Format an integer or atom refusal code into canonical `G_HEX` atom (e.g. `:\"0xE502\"`)."
  @spec to_g_hex(non_neg_integer() | atom() | String.t()) :: atom()
  def to_g_hex(code) when is_integer(code) and code >= 0 and code <= 0xFFFF do
    Map.get(@refusal_atoms, code, :unknown_code)
  end

  def to_g_hex(atom) when is_atom(atom) do
    case Atom.to_string(atom) do
      "0x" <> _ = s -> Map.get(@refusal_atom_by_hex, normalize_hex_str(s), atom)
      _ -> atom
    end
  end

  def to_g_hex(str) when is_binary(str) do
    Map.get(@refusal_atom_by_hex, normalize_hex_str(str), :unknown_code)
  end

  @doc "Format integer refusal code into uppercase hex string `\"0xE502\"`."
  @spec g_hex_string(0..0xFFFF) :: String.t()
  def g_hex_string(code) when is_integer(code) and code >= 0 and code <= 0xFFFF do
    "0x" <> (code |> Integer.to_string(16) |> String.upcase() |> String.pad_leading(4, "0"))
  end

  @doc "Build a canonical fail-closed `G_HEX` refusal map with `delta_e: 0` and `delta_s: []`."
  @spec refusal_map(0..0xFFFF | atom(), map()) :: g_hex_refusal()
  def refusal_map(code_or_atom, extra \\ %{})

  def refusal_map(code, extra) when is_integer(code) and code in 0..0xFFFF and is_map(extra) do
    name = refusal_name(code)
    hex = g_hex_string(code)

    safe_extra = Map.drop(extra, [:code, :code_int, :hex, :graph, :delta_e, :delta_s])

    Map.merge(
      %{
        code: Map.get(@refusal_atoms, code, :unknown_code),
        code_int: code,
        hex: hex,
        name: name,
        reason: name,
        graph: "G_HEX",
        delta_e: 0,
        delta_s: []
      },
      safe_extra
    )
  end

  def refusal_map(atom, extra) when is_atom(atom) and is_map(extra) do
    case parse_hex_code(Atom.to_string(atom)) do
      {:ok, code_int} ->
        refusal_map(code_int, extra)

      :error ->
        safe_extra = Map.drop(extra, [:code, :code_int, :hex, :graph, :delta_e, :delta_s])

        %{
          code: atom,
          code_int: 0xE502,
          hex: "0xE502",
          name: atom,
          reason: atom,
          graph: "G_HEX",
          delta_e: 0,
          delta_s: []
        }
        |> Map.merge(safe_extra)
    end
  end

  @doc "Wrap `refusal_map/2` in `{:error, refusal}`."
  @spec refuse(0..0xFFFF | atom(), map()) :: {:error, g_hex_refusal()}
  def refuse(code, extra \\ %{}), do: {:error, refusal_map(code, extra)}

  # ---------------------------------------------------------------------------
  # planlaw-slice-v1 envelope codec
  # ---------------------------------------------------------------------------

  @doc "Encode a `planlaw-slice-v1` request envelope (`<<opcode::16-little, len::32-little, payload::binary>>`)."
  @spec encode_request(0..0xFFFF | atom(), binary()) :: binary()
  def encode_request(opcode, payload)
      when is_integer(opcode) and opcode in 0..0xFFFF and is_binary(payload) do
    <<opcode::unsigned-little-16, byte_size(payload)::unsigned-little-32, payload::binary>>
  end

  def encode_request(opcode, payload) when is_atom(opcode) and is_binary(payload) do
    case resolve_opcode(opcode) do
      {:ok, code} ->
        encode_request(code, payload)

      {:error, err} ->
        raise ArgumentError, "unknown planlaw opcode #{inspect(opcode)}: #{inspect(err)}"
    end
  end

  @doc "Decode a `planlaw-slice-v1` request envelope."
  @spec decode_request(binary()) :: {:ok, 0..0xFFFF, binary()} | {:error, g_hex_refusal()}
  def decode_request(
        <<op::unsigned-little-16, len::unsigned-little-32, payload::binary-size(len)>>
      ) do
    {:ok, op, payload}
  end

  def decode_request(<<_op::unsigned-little-16, _len::unsigned-little-32, _rest::binary>>) do
    refuse(0xE502, %{detail: :length_mismatch})
  end

  def decode_request(_), do: refuse(0xE502, %{detail: :short_header})

  @doc "Encode a `planlaw-slice-v1` response envelope."
  @spec encode_response(0..0xFFFF, binary()) :: binary()
  def encode_response(status, payload)
      when is_integer(status) and status in 0..0xFFFF and is_binary(payload) do
    <<status::unsigned-little-16, byte_size(payload)::unsigned-little-32, payload::binary>>
  end

  @doc "Decode a `planlaw-slice-v1` response envelope (`status == 0` -> `{:ok, payload}`, else `G_HEX` refusal)."
  @spec decode_response(binary()) :: {:ok, binary()} | {:error, g_hex_refusal()}
  def decode_response(
        <<0::unsigned-little-16, len::unsigned-little-32, payload::binary-size(len)>>
      ) do
    {:ok, payload}
  end

  def decode_response(
        <<status::unsigned-little-16, len::unsigned-little-32, payload::binary-size(len)>>
      ) do
    case payload do
      <<>> ->
        refuse(status)

      <<detail_code::unsigned-little-32, word_a::unsigned-little-64, word_b::unsigned-little-64>>
      when detail_code == status ->
        refuse(status, %{witness_a: word_a, witness_b: word_b})

      _ ->
        refuse(0xE502, %{detail: :invalid_refusal_payload, raw_status: status})
    end
  end

  def decode_response(<<_status::unsigned-little-16, _len::unsigned-little-32, _rest::binary>>) do
    refuse(0xE502, %{detail: :length_mismatch})
  end

  def decode_response(_), do: refuse(0xE502, %{detail: :short_header})

  # ---------------------------------------------------------------------------
  # planlaw_seal binary codec
  # ---------------------------------------------------------------------------

  @doc """
  Encode a `planlaw_seal` request binary from a map or keyword list.

  Required: `:subject` (binary). Optional: `:domain_nquads`, `:steps`, `:cost`,
  `:holder`, `:ceiling`, `:expiry_tick`, `:sequence`, `:prev_digest`.

  Genesis seal requests omit `:prev_digest` (the fixed 32-byte wire slot is
  encoded as zero bytes). Explicitly passing `prev_digest: <<0::256>>` is
  rejected with `{:error, :zero_prev_digest}`.
  """
  @spec encode_seal_request(map() | keyword()) ::
          {:ok, binary()} | {:error, :zero_prev_digest | g_hex_refusal()}
  def encode_seal_request(params) when is_list(params),
    do: params |> Map.new() |> encode_seal_request()

  def encode_seal_request(%{subject: subject} = params) when is_binary(subject) do
    with {:ok, prev_digest} <- seal_prev_digest(params) do
      domain = Map.get(params, :domain_nquads, "")
      steps = Map.get(params, :steps, [])
      cost = Map.get(params, :cost, 0)
      holder = Map.get(params, :holder, 0)
      ceiling = Map.get(params, :ceiling, 0)
      expiry_tick = Map.get(params, :expiry_tick, 0)
      sequence = Map.get(params, :sequence, 0)

      if is_binary(domain) and is_list(steps) and
           is_integer(cost) and cost in -0x8000_0000_0000_0000..0x7FFF_FFFF_FFFF_FFFF and
           is_integer(holder) and holder in 0..0xFFFFFFFF and
           is_integer(ceiling) and ceiling in -0x8000_0000_0000_0000..0x7FFF_FFFF_FFFF_FFFF and
           is_integer(expiry_tick) and expiry_tick in 0..0xFFFF_FFFF_FFFF_FFFF and
           is_integer(sequence) and sequence in 0..0xFFFF_FFFF_FFFF_FFFF and
           is_binary(prev_digest) and byte_size(prev_digest) == 32 and
           Enum.all?(steps, &(is_integer(&1) and &1 >= 0 and &1 <= 0xFFFFFFFF)) do
        steps_bin = IO.iodata_to_binary(for s <- steps, do: <<s::unsigned-little-32>>)

        {:ok,
         <<
           byte_size(subject)::unsigned-little-32,
           subject::binary,
           byte_size(domain)::unsigned-little-32,
           domain::binary,
           length(steps)::unsigned-little-32,
           steps_bin::binary,
           cost::signed-little-64,
           holder::unsigned-little-32,
           ceiling::signed-little-64,
           expiry_tick::unsigned-little-64,
           sequence::unsigned-little-64,
           prev_digest::binary-size(32)
         >>}
      else
        refuse(0xE502, %{detail: :invalid_seal_request})
      end
    end
  end

  def encode_seal_request(_), do: refuse(0xE502, %{detail: :invalid_seal_request})

  defp seal_prev_digest(params) do
    case Map.fetch(params, :prev_digest) do
      {:ok, <<0::256>>} -> {:error, :zero_prev_digest}
      {:ok, prev_digest} -> {:ok, prev_digest}
      # Genesis seal requests omit :prev_digest; the fixed 32-byte wire slot carries zero bytes.
      :error -> {:ok, <<0::256>>}
    end
  end

  @doc "Decode a `planlaw_seal` response envelope into a typed receipt map."
  @spec decode_seal_response(binary()) :: {:ok, seal_receipt()} | {:error, g_hex_refusal()}
  def decode_seal_response(envelope) when is_binary(envelope) do
    with {:ok, payload} <- decode_response(envelope) do
      case payload do
        <<
          digest::binary-size(32),
          alg_len::unsigned-little-32,
          sig_alg::binary-size(alg_len),
          sig_len::unsigned-little-32,
          signature::binary-size(sig_len),
          canon_len::unsigned-little-32,
          canonical_nquads::binary-size(canon_len),
          standing_byte::8
        >> ->
          case standing_byte do
            1 ->
              {:ok,
               %{
                 digest: digest,
                 sig_alg: sig_alg,
                 signature: signature,
                 canonical_nquads: canonical_nquads,
                 standing: :alive
               }}

            0 ->
              {:ok,
               %{
                 digest: digest,
                 sig_alg: sig_alg,
                 signature: signature,
                 canonical_nquads: canonical_nquads,
                 standing: :unverified
               }}

            _ ->
              refuse(0xE502, %{detail: :invalid_standing_byte})
          end

        _ ->
          refuse(0xE502, %{detail: :invalid_seal_payload})
      end
    end
  end

  def decode_seal_response(_), do: refuse(0xE502, %{detail: :invalid_seal_payload})

  # ---------------------------------------------------------------------------
  # PLAWAOD1 / CTRT0001 columnar framing & schema pins
  # ---------------------------------------------------------------------------

  @doc "Column schema table `{col_id, phys_type, aux_stride}` for `opcode` (`0x0301..=0x0320`)."
  @spec schema_table(non_neg_integer()) :: {:ok, [tuple()]} | {:error, g_hex_refusal()}
  def schema_table(opcode) do
    case Map.fetch(@schema_tables, opcode) do
      {:ok, rows} -> {:ok, rows}
      :error -> refuse(0xE503, %{opcode: opcode})
    end
  end

  @doc "Canonical schema text matching `SchemaPins::schema_text` in Rust."
  @spec schema_text(non_neg_integer()) :: {:ok, String.t()} | {:error, g_hex_refusal()}
  def schema_text(opcode) do
    with {:ok, rows} <- schema_table(opcode) do
      op_hex = opcode |> Integer.to_string(16) |> String.downcase() |> String.pad_leading(4, "0")

      text =
        rows
        |> Enum.map(fn {id, phys, aux} ->
          id_hex = id |> Integer.to_string(16) |> String.downcase() |> String.pad_leading(8, "0")
          "#{op_hex}:#{id_hex}:#{Map.fetch!(@phys_schema_names, phys)}:#{aux}"
        end)
        |> Enum.sort()
        |> Enum.map_join("", &(&1 <> "\n"))

      {:ok, text}
    end
  end

  @doc "Compute the pinned 32-byte `SchemaPins::ontology_hash` (`sha512_32`) for `opcode`."
  @spec ontology_hash(non_neg_integer()) :: {:ok, <<_::256>>} | {:error, g_hex_refusal()}
  def ontology_hash(opcode) do
    with {:ok, text} <- schema_text(opcode) do
      {:ok, sha512_32(@schema_domain <> text)}
    end
  end

  @doc "Verify `hash` matches the pinned canonical schema hash for `opcode`."
  @spec verify_ontology_hash(non_neg_integer(), binary()) :: :ok | {:error, g_hex_refusal()}
  def verify_ontology_hash(opcode, <<_::binary-size(32)>> = hash) do
    case ontology_hash(opcode) do
      {:ok, ^hash} -> :ok
      {:ok, _other} -> refuse(0xE501, %{reason: :ontology_hash_mismatch, opcode: opcode})
      {:error, _} = err -> err
    end
  end

  def verify_ontology_hash(_opcode, _hash), do: refuse(0xE502, %{detail: :invalid_ontology_hash})

  @doc """
  Encode a `PLAWAOD1` frame with 64-byte-aligned directory/pages and a sealed
  352-byte `CTRT0001` trailer (`payload_digest`, `merkle_page_root`, `trailer_seal_digest`).
  """
  @spec encode_aod(0..0xFFFF | atom(), binary(), list(), keyword()) ::
          {:ok, binary()} | {:error, g_hex_refusal()}
  def encode_aod(opcode, ontology_hash, columns, opts \\ [])

  def encode_aod(opcode_or_atom, <<_::binary-size(32)>> = onto_hash, columns, opts)
      when is_list(columns) and is_list(opts) do
    with {:ok, opcode} <- resolve_opcode(opcode_or_atom) do
      dir_count = length(columns)

      if dir_count > @max_dir_count do
        refuse(0xE507, %{dir_count: dir_count})
      else
        with {:ok, encoded_cols} <- encode_columns(columns),
             :ok <- check_unique_col_ids(encoded_cols),
             {:ok, flags, trailer_opts} <-
               apply_pqc_metadata(
                 build_flags(opts),
                 Keyword.get(opts, :trailer, %{}),
                 encoded_cols
               ) do
          dir_end = @header_bytes + dir_count * @dir_entry_bytes
          pages_start = align64(dir_end)
          dir_pad = :binary.copy(<<0>>, pages_start - dir_end)

          {dir_iodata, page_iodata, trailer_start} = layout_columns(encoded_cols, pages_start)
          total_byte_len = trailer_start + @trailer_bytes

          if total_byte_len > @max_frame_bytes do
            refuse(0xE507, %{total_byte_len: total_byte_len})
          else
            header = <<
              @aod_magic::binary,
              @abi_version::unsigned-little-16,
              opcode::unsigned-little-16,
              flags::unsigned-little-32,
              dir_count::unsigned-little-32,
              0::unsigned-little-32,
              total_byte_len::unsigned-little-64,
              onto_hash::binary-size(32)
            >>

            prefix = IO.iodata_to_binary([header, dir_iodata, dir_pad, page_iodata])
            payload_digest = sha512_32(prefix)
            merkle_root = compute_merkle_page_root(encoded_cols)

            try do
              trailer =
                encode_trailer(
                  payload_digest,
                  Map.put(trailer_opts, :merkle_page_root, merkle_root)
                )

              {:ok, prefix <> trailer}
            rescue
              e in ArgumentError ->
                refuse(0xE502, %{detail: :invalid_trailer_field, error: Exception.message(e)})
            end
          end
        end
      end
    end
  end

  def encode_aod(_opcode, _hash, _columns, _opts),
    do: refuse(0xE502, %{detail: :invalid_aod_args})

  @doc """
  Decode and validate a `PLAWAOD1` frame.

  Options:
  - `:verify_integrity` (default `true`)
  - `:verify_ontology` (default `false`)
  - `:require_pqc` (default `false`; if `true`, unsealed frames refuse with `0xE605`)
  """
  @spec decode_aod(binary(), keyword()) :: {:ok, map()} | {:error, g_hex_refusal()}
  def decode_aod(bin, opts \\ [])

  def decode_aod(bin, opts) when is_binary(bin) and is_list(opts) do
    len = byte_size(bin)

    cond do
      len < @min_frame_bytes ->
        refuse(0xE502, %{detail: :frame_too_short, byte_size: len})

      len > @max_frame_bytes ->
        refuse(0xE507, %{detail: :frame_too_large, byte_size: len})

      true ->
        decode_checked_aod(
          bin,
          len,
          Keyword.get(opts, :verify_integrity, true),
          Keyword.get(opts, :verify_ontology, false),
          Keyword.get(opts, :require_pqc, false)
        )
    end
  end

  def decode_aod(_bin, _opts), do: refuse(0xE502, %{detail: :not_binary})

  @doc "Decode an AoD response frame; refusal frames become `{:error, g_hex_refusal()}`."
  @spec decode_aod_response(binary(), keyword()) :: {:ok, map()} | {:error, g_hex_refusal()}
  def decode_aod_response(bytes, opts \\ []) when is_binary(bytes) and is_list(opts) do
    case decode_aod(bytes, opts) do
      {:ok, %{header: %{refusal?: true, refusal_code: code}}} ->
        refuse(code)

      {:ok, %{header: %{response?: true}} = frame} ->
        {:ok, frame}

      {:ok, _} ->
        refuse(0xE502, %{detail: :not_a_response})

      {:error, _} = err ->
        err
    end
  end

  @doc "Verify `PLAWAOD1` frame integrity (`CTRT0001` trailer + `sha512_32` + `merkle_page_root`)."
  @spec verify_aod_integrity(binary(), keyword()) :: :ok | {:error, g_hex_refusal()}
  def verify_aod_integrity(bin, opts \\ []) when is_binary(bin) and is_list(opts) do
    case decode_aod(bin, Keyword.put(opts, :verify_integrity, true)) do
      {:ok, _} -> :ok
      {:error, _} = err -> err
    end
  end

  @doc "Verify an AoD frame carries a PQC signature column (`0xE605` on unsealed frame)."
  @spec verify_aod_sealed(binary()) :: :ok | {:error, g_hex_refusal()}
  def verify_aod_sealed(bin) when is_binary(bin) do
    verify_aod_integrity(bin, require_pqc: true)
  end

  @doc "Compute canonical `merkle_page_root` over non-PQC columns using `sha512_32`."
  @spec compute_merkle_page_root([map()]) :: <<_::256>>
  def compute_merkle_page_root(cols) when is_list(cols) do
    leaves =
      cols
      |> Enum.reject(&(&1.col_id == @pqc_col_id))
      |> Enum.sort_by(& &1.col_id)
      |> Enum.map(fn col ->
        page_digest = sha512_32(col.data)

        sha512_32(<<
          @merkle_page_domain::binary,
          col.col_id::unsigned-little-32,
          col.phys_code::unsigned-little-16,
          col.aux_stride::unsigned-little-16,
          col.logical_count::unsigned-little-64,
          page_digest::binary-size(32)
        >>)
      end)

    reduce_merkle_tree(leaves)
  end

  @doc "Compute 32-byte truncated SHA-512 (`sha512_32`) matching `planlaw_receipt::sha512_32`."
  @spec sha512_32(binary()) :: <<_::256>>
  def sha512_32(data) when is_binary(data) do
    :crypto.hash(:sha512, data) |> binary_part(0, 32)
  end

  @doc "Compute 86-char unpadded Base64url `ni:///sha-512;` URI of `bytes`."
  @spec ni_sha512(binary()) :: String.t()
  def ni_sha512(bytes) when is_binary(bytes) do
    @ni_sha512_prefix <> Base.url_encode64(:crypto.hash(:sha512, bytes), padding: false)
  end

  # ---------------------------------------------------------------------------
  # Private helpers
  # ---------------------------------------------------------------------------

  defp normalize_hex_str("0x" <> rest), do: "0x" <> String.upcase(rest)
  defp normalize_hex_str("0X" <> rest), do: "0x" <> String.upcase(rest)
  defp normalize_hex_str(other), do: other

  defp parse_hex_code("0x" <> hex), do: parse_hex_int(hex)
  defp parse_hex_code("0X" <> hex), do: parse_hex_int(hex)
  defp parse_hex_code(_), do: :error

  defp parse_hex_int(hex) do
    case Integer.parse(hex, 16) do
      {n, ""} when n in 0..0xFFFF -> {:ok, n}
      _ -> :error
    end
  end

  defp reduce_merkle_tree([]), do: sha512_32(@empty_merkle_domain)
  defp reduce_merkle_tree([root]), do: root

  defp reduce_merkle_tree(level) do
    level
    |> Enum.chunk_every(2)
    |> Enum.map(fn
      [left, right] -> sha512_32(@merkle_node_domain <> left <> right)
      [left] -> sha512_32(@merkle_node_domain <> left <> left)
    end)
    |> reduce_merkle_tree()
  end

  defp phys_type_code(code) when code in 1..7, do: {:ok, code}
  defp phys_type_code(atom) when is_atom(atom), do: Map.fetch(@phys_to_code, atom)
  defp phys_type_code(_), do: :error

  defp phys_type_name(code), do: Map.fetch(@code_to_phys, code)

  defp encode_columns(specs) do
    Enum.reduce_while(specs, {:ok, []}, fn spec, {:ok, acc} ->
      case encode_column(spec) do
        {:ok, col} -> {:cont, {:ok, [col | acc]}}
        {:error, _} = err -> {:halt, err}
      end
    end)
    |> case do
      {:ok, cols} -> {:ok, Enum.reverse(cols)}
      err -> err
    end
  end

  defp encode_column({col_id, :fixed_bitset, words_per_row, rows, words})
       when is_integer(col_id) and col_id in 0..0xFFFFFFFF and
              is_integer(words_per_row) and words_per_row > 0 and words_per_row <= 0xFFFF and
              is_integer(rows) and rows >= 0 and is_list(words) do
    if length(words) != words_per_row * rows or
         not Enum.all?(words, &(is_integer(&1) and &1 in 0..0xFFFF_FFFF_FFFF_FFFF)) do
      refuse(0xE502, %{detail: :invalid_bitset_length})
    else
      data = IO.iodata_to_binary(for w <- words, do: <<w::unsigned-little-64>>)

      {:ok,
       %{
         col_id: col_id,
         phys_code: 6,
         aux_stride: words_per_row,
         logical_count: rows,
         byte_len: byte_size(data),
         data: data
       }}
    end
  end

  defp encode_column({col_id, phys, value}) when is_integer(col_id) and col_id in 0..0xFFFFFFFF do
    case phys_type_code(phys) do
      {:ok, phys_code} -> encode_typed_value(col_id, phys_code, value)
      :error -> refuse(0xE502, %{detail: :unknown_phys_type})
    end
  end

  defp encode_column(%{col_id: col_id, phys_type: phys} = map)
       when is_integer(col_id) and col_id in 0..0xFFFFFFFF do
    case phys_type_code(phys) do
      {:ok, phys_code} ->
        cond do
          Map.has_key?(map, :data) and is_binary(map.data) ->
            aux_stride = Map.get(map, :aux_stride, 0)
            logical_count = Map.get(map, :logical_count, byte_size(map.data))

            if is_integer(aux_stride) and aux_stride in 0..0xFFFF and
                 is_integer(logical_count) and logical_count >= 0 do
              {:ok,
               %{
                 col_id: col_id,
                 phys_code: phys_code,
                 aux_stride: aux_stride,
                 logical_count: logical_count,
                 byte_len: byte_size(map.data),
                 data: map.data
               }}
            else
              refuse(0xE502, %{detail: :invalid_column_metadata})
            end

          Map.has_key?(map, :value) ->
            encode_typed_value(col_id, phys_code, map.value)

          true ->
            refuse(0xE502, %{detail: :missing_column_data})
        end

      :error ->
        refuse(0xE502, %{detail: :unknown_phys_type})
    end
  end

  defp encode_column(_), do: refuse(0xE502, %{detail: :invalid_column_spec})

  defp encode_typed_value(col_id, 1, bits) when is_list(bits) do
    if Enum.all?(bits, &(&1 in [true, false, 0, 1])) do
      n = length(bits)
      n_words = div(n + 63, 64)

      words =
        bits
        |> Enum.chunk_every(64, 64, List.duplicate(false, 64))
        |> Enum.take(n_words)
        |> Enum.map(fn chunk ->
          chunk
          |> Enum.with_index()
          |> Enum.reduce(0, fn {bit, idx}, acc ->
            if bit in [true, 1], do: bor(acc, bsl(1, idx)), else: acc
          end)
        end)

      data = IO.iodata_to_binary(for w <- words, do: <<w::unsigned-little-64>>)

      {:ok,
       %{
         col_id: col_id,
         phys_code: 1,
         aux_stride: 0,
         logical_count: n,
         byte_len: byte_size(data),
         data: data
       }}
    else
      refuse(0xE502, %{detail: :invalid_bitmap_values})
    end
  end

  defp encode_typed_value(col_id, code, vals) when code in [2, 5] and is_list(vals) do
    n = length(vals)

    if Enum.all?(vals, &(is_integer(&1) and &1 >= 0 and &1 <= 0xFFFFFFFF)) do
      raw = IO.iodata_to_binary(for v <- vals, do: <<v::unsigned-little-32>>)
      pad_len = if rem(n, 2) == 1, do: 4, else: 0
      data = raw <> :binary.copy(<<0>>, pad_len)

      {:ok,
       %{
         col_id: col_id,
         phys_code: code,
         aux_stride: 0,
         logical_count: n,
         byte_len: byte_size(data),
         data: data
       }}
    else
      refuse(0xE502, %{detail: :u32_out_of_range})
    end
  end

  defp encode_typed_value(col_id, 3, vals) when is_list(vals) do
    n = length(vals)

    if Enum.all?(
         vals,
         &(is_integer(&1) and &1 >= -0x8000000000000000 and &1 <= 0x7FFFFFFFFFFFFFFF)
       ) do
      data = IO.iodata_to_binary(for v <- vals, do: <<v::signed-little-64>>)

      {:ok,
       %{
         col_id: col_id,
         phys_code: 3,
         aux_stride: 0,
         logical_count: n,
         byte_len: byte_size(data),
         data: data
       }}
    else
      refuse(0xE502, %{detail: :i64_out_of_range})
    end
  end

  defp encode_typed_value(col_id, 4, vals) when is_list(vals) do
    n = length(vals)

    if Enum.all?(vals, &(is_integer(&1) and &1 >= 0 and &1 <= 0xFFFFFFFFFFFFFFFF)) do
      data = IO.iodata_to_binary(for v <- vals, do: <<v::unsigned-little-64>>)

      {:ok,
       %{
         col_id: col_id,
         phys_code: 4,
         aux_stride: 0,
         logical_count: n,
         byte_len: byte_size(data),
         data: data
       }}
    else
      refuse(0xE502, %{detail: :u64_out_of_range})
    end
  end

  defp encode_typed_value(col_id, 6, {words_per_row, rows, words}),
    do: encode_column({col_id, :fixed_bitset, words_per_row, rows, words})

  defp encode_typed_value(col_id, 7, bin) when is_binary(bin) do
    n = byte_size(bin)

    {:ok,
     %{col_id: col_id, phys_code: 7, aux_stride: 0, logical_count: n, byte_len: n, data: bin}}
  end

  defp encode_typed_value(_col_id, _code, _val),
    do: refuse(0xE502, %{detail: :invalid_column_value})

  defp check_unique_col_ids(cols) do
    ids = Enum.map(cols, & &1.col_id)

    if length(ids) == length(Enum.uniq(ids)) do
      :ok
    else
      refuse(0xE502, %{detail: :duplicate_column_id})
    end
  end

  defp build_flags(opts) do
    base = Keyword.get(opts, :flags, 0)
    base = if Keyword.get(opts, :response, false), do: bor(base, @flag_response), else: base

    case Keyword.get(opts, :refusal) do
      code when is_integer(code) and code in 0..0xFFFF ->
        bor(base, bor(bor(@flag_response, @flag_refusal), bsl(code, 16)))

      _ ->
        base
    end
  end

  defp apply_pqc_metadata(flags, trailer_opts, cols) do
    case Enum.find(cols, :__missing__, &(&1.col_id == @pqc_col_id)) do
      %{
        phys_code: 7,
        data:
          <<pk_len::unsigned-little-32, pk::binary-size(pk_len), sig_len::unsigned-little-32,
            sig::binary-size(sig_len)>>
      }
      when byte_size(pk) > 0 and byte_size(sig) > 0 ->
        scheme =
          case Map.get(trailer_opts, :sig_scheme, @sig_scheme_unsealed) do
            @sig_scheme_unsealed -> @sig_scheme_mldsa87
            other -> other
          end

        updated =
          trailer_opts
          |> Map.put(:pubkey_digest, sha512_32(pk))
          |> Map.put(:sig_digest, sha512_32(sig))
          |> Map.put(:sig_page_col_id, @pqc_col_id)
          |> Map.put(:sig_scheme, scheme)

        {:ok, bor(flags, @flag_has_pqc), updated}

      %{} ->
        refuse(0xE502, %{detail: :malformed_pqc_column})

      :__missing__ ->
        {:ok, flags, trailer_opts}
    end
  end

  defp layout_columns(cols, pages_start) do
    {dir_rev, page_rev, cursor} =
      Enum.reduce(cols, {[], [], pages_start}, fn col, {d_acc, p_acc, off} ->
        span = align64(col.byte_len)
        pad = :binary.copy(<<0>>, span - col.byte_len)

        entry = <<
          col.col_id::unsigned-little-32,
          col.phys_code::unsigned-little-16,
          col.aux_stride::unsigned-little-16,
          off::unsigned-little-64,
          col.byte_len::unsigned-little-64,
          col.logical_count::unsigned-little-64
        >>

        {[entry | d_acc], [pad, col.data | p_acc], off + span}
      end)

    {Enum.reverse(dir_rev), Enum.reverse(page_rev), cursor}
  end

  defp encode_trailer(payload_digest, t) when is_map(t) do
    rdfc12 = pad_or_get32(t, :rdfc12_digest)
    lease_id = pad_or_get32(t, :lease_id_digest)
    lease_epoch = check_optional_pos_u64!(t, :lease_epoch, 0)
    fuel_budget = Map.get(t, :fuel_budget, 0)
    fuel_burned = Map.get(t, :fuel_burned, 0)
    subject = pad_or_get32(t, :subject_digest)
    pubkey = pad_or_get32(t, :pubkey_digest)
    sig = pad_or_get32(t, :sig_digest)
    sig_scheme = Map.get(t, :sig_scheme, 0)
    sig_page_col_id = Map.get(t, :sig_page_col_id, 0)
    prev_receipt = pad_or_get32(t, :prev_receipt_digest)
    merkle_page_root = pad_or_get32(t, :merkle_page_root)
    host_seed = Map.get(t, :host_seed, 0)
    host_ts = Map.get(t, :host_timestamp_ns, 0)
    standing = Map.get(t, :standing_code, 0)

    body320 = <<
      @trailer_magic::binary,
      payload_digest::binary-size(32),
      rdfc12::binary-size(32),
      lease_id::binary-size(32),
      check_u64!(lease_epoch, :lease_epoch)::unsigned-little-64,
      check_u64!(fuel_budget, :fuel_budget)::unsigned-little-64,
      check_u64!(fuel_burned, :fuel_burned)::unsigned-little-64,
      subject::binary-size(32),
      pubkey::binary-size(32),
      sig::binary-size(32),
      check_u32!(sig_scheme, :sig_scheme)::unsigned-little-32,
      check_u32!(sig_page_col_id, :sig_page_col_id)::unsigned-little-32,
      prev_receipt::binary-size(32),
      merkle_page_root::binary-size(32),
      check_u64!(host_seed, :host_seed)::unsigned-little-64,
      check_u64!(host_ts, :host_timestamp_ns)::unsigned-little-64,
      check_u64!(standing, :standing_code)::unsigned-little-64
    >>

    seal = sha512_32(payload_digest <> body320)
    body320 <> seal
  end

  defp check_u32!(v, _key) when is_integer(v) and v in 0..0xFFFFFFFF, do: v

  defp check_u32!(v, key),
    do: raise(ArgumentError, "invalid u32 for #{inspect(key)}: #{inspect(v)}")

  defp check_u64!(v, _key) when is_integer(v) and v in 0..0xFFFF_FFFF_FFFF_FFFF, do: v

  defp check_u64!(v, key),
    do: raise(ArgumentError, "invalid u64 for #{inspect(key)}: #{inspect(v)}")

  defp check_optional_pos_u64!(map, key, default) do
    case Map.fetch(map, key) do
      :error ->
        default

      {:ok, v} when is_integer(v) and v in 1..0xFFFF_FFFF_FFFF_FFFF ->
        v

      {:ok, bad} ->
        raise ArgumentError, "invalid positive u64 for #{inspect(key)}: #{inspect(bad)}"
    end
  end

  defp pad_or_get32(map, key) do
    case Map.get(map, key) do
      nil -> <<0::256>>
      <<_::binary-size(32)>> = b -> b
      bad -> raise ArgumentError, "invalid 32-byte digest for #{inspect(key)}: #{inspect(bad)}"
    end
  end

  defp decode_checked_aod(
         <<
           @aod_magic,
           @abi_version::unsigned-little-16,
           opcode::unsigned-little-16,
           flags::unsigned-little-32,
           dir_count::unsigned-little-32,
           0::unsigned-little-32,
           total_byte_len::unsigned-little-64,
           onto_hash::binary-size(32),
           _rest::binary
         >> = bin,
         len,
         verify_integrity?,
         verify_ontology?,
         require_pqc?
       ) do
    cond do
      dir_count > @max_dir_count or total_byte_len > @max_frame_bytes ->
        refuse(0xE507, %{dir_count: dir_count, total_byte_len: total_byte_len})

      total_byte_len != len ->
        refuse(0xE502, %{detail: :total_len_mismatch})

      true ->
        trailer_start = len - @trailer_bytes
        dir_end = @header_bytes + dir_count * @dir_entry_bytes
        pages_start = align64(dir_end)

        if rem(trailer_start, 64) != 0 or pages_start > trailer_start or
             not all_zero?(bin, dir_end, pages_start) do
          refuse(0xE502, %{detail: :misaligned_aod_layout})
        else
          header = %{
            abi_version: @abi_version,
            opcode: opcode,
            flags: flags,
            dir_count: dir_count,
            total_byte_len: total_byte_len,
            ontology_hash: onto_hash,
            response?: band(flags, @flag_response) != 0,
            refusal?: band(flags, @flag_refusal) != 0,
            has_pqc?: band(flags, @flag_has_pqc) != 0,
            refusal_code: bsr(flags, 16)
          }

          with :ok <- maybe_require_pqc(header, require_pqc?),
               :ok <- maybe_verify_ontology(opcode, onto_hash, verify_ontology?),
               {:ok, entries} <- parse_dir_entries(bin, dir_count),
               :ok <- check_unique_col_ids(entries),
               :ok <- validate_pages_layout(bin, entries, pages_start, trailer_start),
               {:ok, trailer, raw_trailer320} <- parse_trailer(bin, trailer_start),
               {:ok, columns} <- decode_columns(bin, entries),
               :ok <-
                 maybe_verify_integrity(
                   bin,
                   trailer_start,
                   header,
                   trailer,
                   raw_trailer320,
                   columns,
                   verify_integrity?
                 ) do
            {:ok, %{header: header, columns: columns, trailer: trailer}}
          end
        end
    end
  end

  defp decode_checked_aod(_bin, _len, _vi, _vo, _rp),
    do: refuse(0xE502, %{detail: :invalid_aod_header})

  defp maybe_require_pqc(_header, false), do: :ok
  defp maybe_require_pqc(%{has_pqc?: true}, true), do: :ok
  defp maybe_require_pqc(%{response?: true, refusal?: true}, true), do: :ok
  defp maybe_require_pqc(_header, true), do: refuse(0xE605, %{detail: :pqc_proof_absent})

  defp maybe_verify_ontology(_opcode, _hash, false), do: :ok
  defp maybe_verify_ontology(opcode, hash, true), do: verify_ontology_hash(opcode, hash)

  defp parse_dir_entries(_bin, 0), do: {:ok, []}

  defp parse_dir_entries(bin, count) do
    Enum.reduce_while(0..(count - 1), {:ok, []}, fn idx, {:ok, acc} ->
      off = @header_bytes + idx * @dir_entry_bytes

      <<
        col_id::unsigned-little-32,
        phys_code::unsigned-little-16,
        aux_stride::unsigned-little-16,
        byte_offset::unsigned-little-64,
        byte_len::unsigned-little-64,
        logical_count::unsigned-little-64
      >> = :binary.part(bin, off, @dir_entry_bytes)

      case phys_type_name(phys_code) do
        {:ok, phys_type} ->
          entry = %{
            col_id: col_id,
            phys_type: phys_type,
            phys_code: phys_code,
            aux_stride: aux_stride,
            byte_offset: byte_offset,
            byte_len: byte_len,
            logical_count: logical_count
          }

          {:cont, {:ok, [entry | acc]}}

        :error ->
          {:halt, refuse(0xE502, %{detail: :unknown_phys_code, phys_code: phys_code})}
      end
    end)
    |> case do
      {:ok, list} -> {:ok, Enum.reverse(list)}
      err -> err
    end
  end

  defp validate_pages_layout(bin, entries, pages_start, trailer_start) do
    sorted = Enum.sort_by(entries, &{&1.byte_offset, &1.byte_len})

    result =
      Enum.reduce_while(sorted, {:ok, pages_start}, fn e, {:ok, cursor} ->
        off = e.byte_offset
        blen = e.byte_len
        span = align64(blen)
        end_off = off + span
        data_end = off + blen

        if off < cursor or rem(off, 64) != 0 or end_off > trailer_start or
             not all_zero?(bin, cursor, off) or not all_zero?(bin, data_end, end_off) do
          {:halt, refuse(0xE502, %{detail: :invalid_page_layout, col_id: e.col_id})}
        else
          {:cont, {:ok, end_off}}
        end
      end)

    with {:ok, final_cursor} <- result do
      if all_zero?(bin, final_cursor, trailer_start) do
        :ok
      else
        refuse(0xE502, %{detail: :non_zero_trailing_padding})
      end
    end
  end

  defp parse_trailer(bin, trailer_start) do
    t_bin = :binary.part(bin, trailer_start, @trailer_bytes)

    case t_bin do
      <<
        @trailer_magic,
        payload_digest::binary-size(32),
        rdfc12_digest::binary-size(32),
        lease_id_digest::binary-size(32),
        lease_epoch::unsigned-little-64,
        fuel_budget::unsigned-little-64,
        fuel_burned::unsigned-little-64,
        subject_digest::binary-size(32),
        pubkey_digest::binary-size(32),
        sig_digest::binary-size(32),
        sig_scheme::unsigned-little-32,
        sig_page_col_id::unsigned-little-32,
        prev_receipt_digest::binary-size(32),
        merkle_page_root::binary-size(32),
        host_seed::unsigned-little-64,
        host_timestamp_ns::unsigned-little-64,
        standing_code::unsigned-little-64,
        trailer_seal_digest::binary-size(32)
      >> ->
        trailer = %{
          payload_digest: payload_digest,
          rdfc12_digest: rdfc12_digest,
          lease_id_digest: lease_id_digest,
          lease_epoch: lease_epoch,
          fuel_budget: fuel_budget,
          fuel_burned: fuel_burned,
          subject_digest: subject_digest,
          pubkey_digest: pubkey_digest,
          sig_digest: sig_digest,
          sig_scheme: sig_scheme,
          sig_page_col_id: sig_page_col_id,
          prev_receipt_digest: prev_receipt_digest,
          merkle_page_root: merkle_page_root,
          host_seed: host_seed,
          host_timestamp_ns: host_timestamp_ns,
          standing_code: standing_code,
          trailer_seal_digest: trailer_seal_digest
        }

        {:ok, trailer, :binary.part(t_bin, 0, 320)}

      _ ->
        refuse(0xE502, %{detail: :invalid_trailer})
    end
  end

  defp maybe_verify_integrity(_bin, _ts, _hdr, _trailer, _raw320, _cols, false), do: :ok

  defp maybe_verify_integrity(bin, trailer_start, header, trailer, raw320, columns, true) do
    payload_digest = sha512_32(:binary.part(bin, 0, trailer_start))
    seal_digest = sha512_32(trailer.payload_digest <> raw320)
    merkle_root = compute_merkle_page_root(columns)
    has_pqc_col? = Enum.any?(columns, &(&1.col_id == @pqc_col_id))

    with :ok <- check_nonzero32(trailer.payload_digest),
         :ok <- check_nonzero32(trailer.merkle_page_root),
         :ok <- check_nonzero32(trailer.trailer_seal_digest),
         :ok <- check_fuel_bounds(trailer),
         :ok <- check_eq(payload_digest, trailer.payload_digest),
         :ok <- check_eq(seal_digest, trailer.trailer_seal_digest),
         :ok <- check_eq(merkle_root, trailer.merkle_page_root),
         :ok <- check_eq(header.has_pqc?, has_pqc_col?) do
      if header.has_pqc? do
        verify_pqc_page(trailer, columns)
      else
        verify_unsealed_pqc_slots(trailer)
      end
    end
  end

  defp check_fuel_bounds(%{fuel_burned: burned, fuel_budget: budget}) when burned <= budget,
    do: :ok

  defp check_fuel_bounds(%{fuel_burned: burned, fuel_budget: budget}),
    do: refuse(0xE502, %{detail: :fuel_budget_exceeded, fuel_burned: burned, fuel_budget: budget})

  defp check_nonzero32(<<0::256>>), do: refuse(0xE502, %{detail: :zero_digest})
  defp check_nonzero32(<<_::binary-size(32)>>), do: :ok
  defp check_nonzero32(_), do: refuse(0xE502, %{detail: :invalid_digest})

  defp check_eq(a, a), do: :ok
  defp check_eq(_, _), do: refuse(0xE811, %{detail: :aod_trailer_seal_mismatch})

  defp verify_unsealed_pqc_slots(%{
         sig_scheme: @sig_scheme_unsealed,
         pubkey_digest: <<0::256>>,
         sig_digest: <<0::256>>
       }),
       do: :ok

  defp verify_unsealed_pqc_slots(_trailer),
    do: refuse(0xE502, %{detail: :invalid_unsealed_pqc_slots})

  defp verify_pqc_page(
         %{sig_scheme: @sig_scheme_mldsa87, sig_page_col_id: @pqc_col_id} = trailer,
         columns
       ) do
    case Enum.find(columns, &(&1.col_id == @pqc_col_id and &1.phys_type == :bytes_blob)) do
      %{
        data:
          <<pk_len::unsigned-little-32, pk::binary-size(pk_len), sig_len::unsigned-little-32,
            sig::binary-size(sig_len)>>
      }
      when byte_size(pk) > 0 and byte_size(sig) > 0 ->
        if sha512_32(pk) == trailer.pubkey_digest and sha512_32(sig) == trailer.sig_digest do
          :ok
        else
          refuse(0xE811, %{detail: :pqc_page_digest_mismatch})
        end

      _ ->
        refuse(0xE502, %{detail: :malformed_pqc_page})
    end
  end

  defp verify_pqc_page(_trailer, _columns), do: refuse(0xE502, %{detail: :invalid_pqc_scheme})

  defp decode_columns(bin, entries) do
    Enum.reduce_while(entries, {:ok, []}, fn e, {:ok, acc} ->
      data = :binary.part(bin, e.byte_offset, e.byte_len)

      case decode_column_values(e.phys_type, e.aux_stride, e.logical_count, data) do
        {:ok, values} -> {:cont, {:ok, [Map.merge(e, %{data: data, values: values}) | acc]}}
        {:error, _} = err -> {:halt, err}
      end
    end)
    |> case do
      {:ok, cols} -> {:ok, Enum.reverse(cols)}
      err -> err
    end
  end

  defp decode_column_values(:bitmap, _aux, nbits, data) do
    min_bytes = div(nbits + 63, 64) * 8
    max_bytes = align64(min_bytes)
    actual = byte_size(data)

    if actual < min_bytes or actual > max_bytes do
      refuse(0xE502, %{detail: :invalid_bitmap_size})
    else
      bits =
        if nbits == 0 do
          []
        else
          for i <- 0..(nbits - 1) do
            byte = :binary.at(data, div(i, 8))
            band(bsr(byte, rem(i, 8)), 1) == 1
          end
        end

      {:ok, bits}
    end
  end

  defp decode_column_values(phys, _aux, count, data) when phys in [:u32, :csr_offsets] do
    exact = count * 4
    padded = div(count + 1, 2) * 8
    actual = byte_size(data)

    if actual != exact and actual != padded do
      refuse(0xE502, %{detail: :invalid_u32_column_size})
    else
      vals = for <<v::unsigned-little-32 <- :binary.part(data, 0, exact)>>, do: v
      {:ok, vals}
    end
  end

  defp decode_column_values(:i64, _aux, count, data) do
    if byte_size(data) != count * 8 do
      refuse(0xE502, %{detail: :invalid_i64_column_size})
    else
      {:ok, for(<<v::signed-little-64 <- data>>, do: v)}
    end
  end

  defp decode_column_values(:u64, _aux, count, data) do
    if byte_size(data) != count * 8 do
      refuse(0xE502, %{detail: :invalid_u64_column_size})
    else
      {:ok, for(<<v::unsigned-little-64 <- data>>, do: v)}
    end
  end

  defp decode_column_values(:fixed_bitset, aux_stride, rows, data) do
    if aux_stride == 0 or byte_size(data) != rows * aux_stride * 8 do
      refuse(0xE502, %{detail: :invalid_fixed_bitset_size})
    else
      words = for <<w::unsigned-little-64 <- data>>, do: w
      {:ok, if(rows == 0, do: [], else: Enum.chunk_every(words, aux_stride))}
    end
  end

  defp decode_column_values(:bytes_blob, _aux, count, data) do
    if byte_size(data) != count do
      refuse(0xE502, %{detail: :invalid_bytes_blob_size})
    else
      {:ok, data}
    end
  end

  defp align64(n), do: band(n + 63, bnot(63))

  defp all_zero?(_bin, from, to) when from >= to, do: true

  defp all_zero?(bin, from, to) do
    len = to - from
    :binary.part(bin, from, len) == :binary.copy(<<0>>, len)
  end
end
