defmodule AshPPlan.MirrorSim.RunTest do
  use ExUnit.Case, async: true

  alias AshPPlan.MirrorSim.Run, as: Sim
  alias AshPPlan.MirrorSim.Server

  @deadline_ms 5_000

  setup_all do
    {:ok, _} = Application.ensure_all_started(:inets)
    {:ok, pid} = Server.start_link(port: 0)
    base = Server.base_url(pid)
    await_health!(base)
    {:ok, base: base}
  end

  defp await_health!(base) do
    deadline = System.monotonic_time(:millisecond) + @deadline_ms
    poll(deadline, fn -> match?({200, _}, get(base, "/health")) end, "health")
  end

  defp poll(deadline, fun, what) do
    cond do
      fun.() -> :ok
      System.monotonic_time(:millisecond) > deadline -> flunk("poll timed out: #{what}")
      true -> poll(deadline, fun, what)
    end
  end

  defp get(base, path) do
    {:ok, {{_, status, _}, _h, body}} =
      :httpc.request(:get, {String.to_charlist(base <> path), []}, [], body_format: :binary)

    {status, decode(body)}
  end

  defp post(base, path, payload) do
    {:ok, {{_, status, _}, _h, body}} =
      :httpc.request(
        :post,
        {String.to_charlist(base <> path), [], ~c"application/json", Jason.encode!(payload)},
        [],
        body_format: :binary
      )

    {status, decode(body)}
  end

  defp decode(body) do
    case Jason.decode(body) do
      {:ok, v} -> v
      _ -> body
    end
  end

  test "surfaces are listed by the router", %{base: base} do
    assert {200, %{"mounted" => mounted}} = get(base, "/surfaces")
    assert Enum.any?(mounted, &(&1["area"] == "run"))
    assert length(Sim.surfaces()) == 1
  end

  test "Action.Run refusals over the wire", %{base: base} do
    assert {422, %{"broken_term" => "missing_action_argument"}} =
             post(base, "/run/run", %{"arguments" => %{}})

    assert {422, %{"broken_term" => "plan_not_allowed"}} =
             post(base, "/run/run", %{
               "opts" => %{"plans" => ["urn:allowed"]},
               "arguments" => %{"plan_iri" => "urn:other"}
             })

    assert {422, %{"broken_term" => "handlers_argument_refused"}} =
             post(base, "/run/run", %{
               "opts" => %{"handlers" => true},
               "arguments" => %{"plan_iri" => "urn:p", "handlers" => %{"a" => "b"}}
             })

    assert {422, %{"broken_term" => "invalid_action_options"}} =
             post(base, "/run/run", %{"opts" => %{"plans" => [1]}})
  end

  test "malformed JSON is a 4xx refusal, not a 500", %{base: base} do
    {:ok, {{_, status, _}, _h, _body}} =
      :httpc.request(
        :post,
        {String.to_charlist(base <> "/run/run"), [], ~c"application/json", "{bad"},
        [],
        body_format: :binary
      )

    assert status in 400..499
  end
end
