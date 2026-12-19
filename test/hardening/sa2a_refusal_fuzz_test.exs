defmodule AshPPlan.Test.Hardening.SA2ARefusalFuzzTest do
  @moduledoc """
  Consolidated refusal & replay fuzz court over the SA2A thin waist
  (`Provider`, `Replay`, `PolicyCandidate`, `Refusal`, `SubjectGuard`, `Capability`).

  Law: never raises on hostile input; returns `{:ok, candidate}` with
  `authority: :none, standing: :candidate` or `{:error, refusal}` with a closed
  `Refusal.codes/0` code and `authority: :none`.
  """

  use ExUnit.Case, async: true

  @moduletag :slow

  alias AshPPlan.FOND
  alias AshPPlan.SA2A.{Capability, PolicyCandidate, Provider, Refusal, Replay, SubjectGuard}

  @codes MapSet.new(Refusal.codes())
  @subject "ni:///sha-512;caller"
  @garbage_atoms [:bogus, :"with spaces", :PoWl, :FOND, :powlx]
  @deep_map Enum.reduce(1..200, %{leaf: :x}, fn _i, acc -> %{nested: acc} end)

  @hostile_terms [
    nil,
    0,
    -1,
    1.5,
    "",
    "x",
    String.duplicate("a", 100_000),
    <<0, 1, 2, 255>>,
    [],
    [1, 2, 3],
    %{},
    %{a: %{b: %{c: %{d: :e}}}},
    @deep_map,
    {:tuple, :with, :atoms},
    &String.length/1
  ]

  defp hostile_terms, do: [self(), make_ref() | @hostile_terms]

  defp non_subject_terms do
    Enum.reject(hostile_terms(), &(is_map(&1) or is_binary(&1) or is_atom(&1)))
  end

  defp domain do
    {:ok, d} = FOND.new(%{pending: %{attempt: [:pending, :done]}, done: %{}}, [:done])
    d
  end

  defp good_request(extra \\ []) do
    Map.merge(
      %{subject: @subject, formalism: :fond, domain: domain(), initial: :pending},
      Map.new(extra)
    )
  end

  defp good_candidate(request) do
    {:ok, c} = PolicyCandidate.fond(request, seed: {11, 29, 47})
    c
  end

  defp assert_sa2a_contract(result, context) do
    case result do
      {:ok, %{authority: :none, standing: :candidate} = candidate} ->
        if Map.has_key?(candidate, :replay_fingerprint) do
          assert "ni:///sha-512;" <> digest = candidate.replay_fingerprint
          assert byte_size(digest) == 86
        end

      {:error, %{authority: :none, code: code}} ->
        assert code in @codes, "open code #{inspect(code)} (#{context})"

      other ->
        flunk("off-contract #{context}: #{inspect(other, limit: 4)}")
    end
  end

  describe "Provider.propose/2" do
    test "unknown formalisms refuse as :unsupported_formalism; hostile terms and opts stay typed" do
      for formalism <- @garbage_atoms do
        res = Provider.propose(%{formalism: formalism}, [])
        assert_sa2a_contract(res, "formalism #{inspect(formalism)}")
        assert {:error, %{code: :unsupported_formalism}} = res
      end

      for term <- hostile_terms() do
        assert_sa2a_contract(Provider.propose(%{formalism: term}, []), "formalism term")

        assert_sa2a_contract(
          Provider.propose(%{subject: term, formalism: :fond}, []),
          "subject term"
        )

        assert_sa2a_contract(
          Provider.propose(%{formalism: :powl, subject: :s, plan_iri: term}, []),
          "powl plan_iri"
        )
      end

      assert_sa2a_contract(
        Provider.propose(
          %{formalism: :fond, subject: :s, domain: @deep_map, initial: @deep_map},
          []
        ),
        "deep maps"
      )

      assert_sa2a_contract(
        Provider.propose(
          %{formalism: :powl, subject: :s, plan_iri: String.duplicate("iri/", 10_000)},
          []
        ),
        "huge plan_iri"
      )

      req = %{formalism: :fond, subject: :s, domain: :nope, initial: :nope}

      for opts <- [nil, :garbage, %{}, [1, 2, 3], [{{:x, :y}, :z}], "kw"] do
        assert_sa2a_contract(Provider.propose(req, opts), "opts #{inspect(opts, limit: 2)}")
      end
    end
  end

  describe "Replay.fond/3 totality and happy path" do
    test "happy path admits with authority :none, standing :candidate, and sha-512 fingerprint" do
      req = good_request()
      cand = good_candidate(req)

      assert {:ok,
              %{
                subject: @subject,
                authority: :none,
                standing: :candidate,
                replay_fingerprint: "ni:///sha-512;" <> digest,
                bundle: %{native_verdict: :admitted}
              }} = Replay.fond(req, cand, seed: {11, 29, 47})

      assert byte_size(digest) == 86
    end

    test "hostile requests, candidates, and opts stay closed and typed" do
      d = domain()
      req = good_request()
      cand = good_candidate(req)

      for term <- hostile_terms() do
        assert_sa2a_contract(
          Replay.fond(%{subject: :s, domain: :d, initial: :i}, term, []),
          "candidate term"
        )

        assert_sa2a_contract(Replay.fond(term, %{subject: :s}, []), "request term")
      end

      bad_requests = [
        %{subject: @subject},
        %{subject: "", domain: d, initial: :pending},
        %{subject: :ok, domain: d, initial: :pending},
        %{subject: 42, domain: d, initial: :pending},
        %{subject: @subject, domain: nil, initial: :pending},
        %{subject: @subject, domain: d},
        %{subject: @subject, initial: :pending},
        %{subject: @subject, domain: d, initial: nil},
        %{subject: @subject, domain: d, initial: 42},
        %{subject: @subject, domain: d, initial: "pending"},
        %{subject: @subject, domain: d, initial: {:weird, :tuple}},
        %{subject: @subject, domain: d, initial: :unknown_state},
        %{subject: @subject, domain: :not_a_domain, initial: :pending},
        %{subject: @subject, domain: [], initial: :pending},
        %{
          subject: @subject,
          domain: %FOND{states: MapSet.new(), goals: MapSet.new(), transitions: %{}},
          initial: :pending
        },
        %{
          subject: @subject,
          domain: %FOND{states: MapSet.new([:pending]), goals: MapSet.new(), transitions: %{}},
          initial: :pending
        }
      ]

      for bad_req <- bad_requests do
        assert_sa2a_contract(Replay.fond(bad_req, cand, []), "bad request")
      end

      bad_candidates = [
        %{subject: nil},
        %{subject: @subject},
        %{subject: @subject, domain: d, initial: :pending},
        %{subject: @subject, policy: :garbage, mode: :strong_cyclic},
        %{subject: @subject, policy: nil, mode: :strong_cyclic},
        %{subject: @subject, policy: %{}, mode: nil},
        %{subject: @subject, policy: %{}, mode: {:bad, :mode}},
        %{subject: @subject, policy: %{}, mode: "strong"},
        %{subject: @subject, policy: %{}, mode: :strong_cyclic},
        %{subject: "ni:///sha-512;other", policy: :garbage, mode: :strong_cyclic},
        %FOND{states: %{}, transitions: %{}, goals: []}
      ]

      for bad_cand <- bad_candidates do
        assert_sa2a_contract(Replay.fond(req, bad_cand, []), "bad candidate")
      end

      bad_opts = [
        nil,
        42,
        :garbage,
        "opts",
        %{seed: 1},
        [:not_a_pair],
        [{:seed, 1}, :loose],
        [{"key", 1}],
        [seed: {11, 29, 47}, extra: :garbage],
        [seed: self()],
        [seed: {:garbage, fn -> :ok end}],
        [unknown_key: %MapSet{}]
      ]

      for opts <- bad_opts do
        assert_sa2a_contract(Replay.fond(req, cand, opts), "bad opts")
      end

      assert {:error, %{code: :planner_refused, authority: :none}} =
               Replay.fond(
                 %{subject: :s, domain: %{not: :a_fond}, initial: :i},
                 %{subject: :s, policy: :p, mode: :strong},
                 []
               )

      assert_sa2a_contract(
        Replay.fond(%{subject: :s, domain: :d, initial: :i}, %{subject: :other}, []),
        "mismatched subject"
      )
    end

    test "cross-product of garbage request x candidate x opts (including non-list opts) is total" do
      requests = [nil, 42, %{}, good_request(), good_request(initial: :nope)]

      candidates = [
        nil,
        %{},
        %{subject: @subject},
        good_candidate(good_request()),
        %{subject: @subject, policy: 0, mode: 0}
      ]

      for r <- requests, c <- candidates, o <- [[], :garbage, [seed: nil]] do
        assert_sa2a_contract(Replay.fond(r, c, o), "cross-product")
      end
    end
  end

  describe "Refusal, SubjectGuard, and Capability" do
    test "Refusal closed codes carry authority :none and guard rejects open codes" do
      for code <- Refusal.codes() do
        assert %{code: ^code, detail: nil, authority: :none} = Refusal.new(code)
      end

      for code <- [:nope, "fond", nil, 42] do
        assert_raise FunctionClauseError, fn -> Refusal.new(code) end
      end

      for term <- hostile_terms() do
        assert %{code: :planner_refused, authority: :none} = Refusal.new(:planner_refused, term)
      end
    end

    test "SubjectGuard refuses nil/garbage subjects, non-map requests, and drift" do
      assert {:error, %{code: :missing_subject, authority: :none}} =
               SubjectGuard.fetch(%{subject: nil})

      for term <- non_subject_terms() do
        assert {:error, %{code: :missing_subject, authority: :none}} =
                 SubjectGuard.fetch(%{subject: term})

        assert {:error, %{code: :missing_subject}} = SubjectGuard.fetch(term)
      end

      assert {:error, %{code: :planner_refused, authority: :none}} =
               SubjectGuard.preserve(:s, %{subject: :drifted})
    end

    test "Capability supports only closed formalisms with authority :none" do
      for term <- @garbage_atoms ++ Enum.take(hostile_terms(), 8) do
        refute Capability.supports?(term)
      end

      for formalism <- Capability.supported() do
        assert %{authority: :none, do: false} = Capability.descriptor(formalism)
      end

      assert_raise FunctionClauseError, fn -> Capability.descriptor(:bogus) end
    end
  end
end
