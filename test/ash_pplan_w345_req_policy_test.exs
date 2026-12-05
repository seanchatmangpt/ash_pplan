defmodule AshPPlan.W345.ReqPolicyTest do
  use ExUnit.Case, async: true

  alias AshPPlan.Reactor.Adapters.ReactorReq

  defmodule Srv do
    @behaviour Plug
    import Plug.Conn

    def init(o), do: o

    def call(%{request_path: "/big"} = conn, _),
      do: send_resp(conn, 200, String.duplicate("x", 5_000))

    def call(%{request_path: "/small"} = conn, _), do: send_resp(conn, 200, "ok")

    def call(%{request_path: "/redir"} = conn, _),
      do: conn |> put_resp_header("location", "/small") |> send_resp(302, "")
  end

  setup do
    {:ok, pid} =
      Bandit.start_link(plug: Srv, port: 0, ip: :loopback, startup_log: false)

    {:ok, {_ip, port}} = ThousandIsland.listener_info(pid)
    {:ok, base: "http://127.0.0.1:#{port}"}
  end

  test "every verb entry carries the shared policy" do
    for op <- ReactorReq.ops() do
      assert {:ok, {Reactor.Req.Step, kw}} = ReactorReq.step(op, [])

      for {k, v} <- ReactorReq.policy(), do: assert(kw[k] == v, "#{op}/#{k}")
      assert is_atom(kw[:fun])
    end
  end

  test "apply_policy clamps timeout and disables redirects" do
    args = ReactorReq.apply_policy(receive_timeout: 600_000, url: "http://x")
    assert args[:receive_timeout] == 15_000
    assert args[:redirect] == false
    assert args[:max_redirects] == 0
    assert args[:url] == "http://x"
    assert ReactorReq.apply_policy([])[:receive_timeout] == 15_000
    assert ReactorReq.apply_policy(receive_timeout: 100)[:receive_timeout] == 100
  end

  test "oversized response is truncated at the cap", %{base: base} do
    policy = Keyword.put(ReactorReq.policy(), :max_body_bytes, 1_000)
    args = ReactorReq.apply_policy([url: base <> "/big", retry: false], policy)
    {:ok, resp} = Reactor.Req.Step.run(Map.new(args) |> Enum.to_list(), %{}, fun: :get)
    assert byte_size(resp.body) == 1_000
    assert resp.private[:ash_pplan_body_truncated] == true
  end

  test "small response passes untouched and redirect is not followed", %{base: base} do
    {:ok, ok} =
      Reactor.Req.Step.run(ReactorReq.apply_policy(url: base <> "/small", retry: false), %{},
        fun: :get
      )

    assert ok.status == 200 and ok.body == "ok"
    refute ok.private[:ash_pplan_body_truncated]

    {:ok, r} =
      Reactor.Req.Step.run(ReactorReq.apply_policy(url: base <> "/redir", retry: false), %{},
        fun: :get
      )

    assert r.status == 302
  end
end
