defmodule AshPPlan.Reactor.Adapters.ReactorReq do
  @moduledoc """
  Adapter for HTTP operations via `reactor_req`.

  Every verb entry carries one shared network policy (`policy/0`): a socket
  receive timeout, no redirect following, and a response-body size cap
  (`max_body_bytes`). The policy is data in the step options. Note that
  `Reactor.Req.Step` itself only reads `:fun` from step options and takes Req
  options from step *arguments*, so enforcement at run time goes through
  `apply_policy/1`, which rewrites an argument keyword list.
  """
  @behaviour AshPPlan.Reactor.Adapter

  @policy [receive_timeout: 15_000, redirect: false, max_redirects: 0, max_body_bytes: 1_048_576]

  @verbs %{
    network_get: :get,
    network_post: :post,
    network_put: :put,
    network_patch: :patch,
    network_delete: :delete,
    network_head: :head,
    remote_read: :get
  }

  @table Map.new(@verbs, fn {op, fun} -> {op, {Reactor.Req.Step, [{:fun, fun} | @policy]}} end)

  @doc "The shared network policy applied to every verb entry."
  @spec policy() :: keyword()
  def policy, do: @policy

  @doc """
  Enforce the policy on Req arguments: timeout clamped to the policy ceiling,
  redirects disabled, and a body-size-capping `:into` collector. A response
  that exceeds the cap is truncated at the cap and marked with
  `Req.Response` private key `:ash_pplan_body_truncated`.
  """
  @spec apply_policy(keyword()) :: keyword()
  def apply_policy(arguments, policy \\ @policy) do
    ceiling = Keyword.fetch!(policy, :receive_timeout)
    cap = Keyword.fetch!(policy, :max_body_bytes)
    timeout = min(Keyword.get(arguments, :receive_timeout) || ceiling, ceiling)

    arguments
    |> Keyword.merge(
      receive_timeout: timeout,
      redirect: false,
      max_redirects: Keyword.fetch!(policy, :max_redirects),
      into: capped_into(cap)
    )
  end

  defp capped_into(cap) do
    fn {:data, data}, {req, resp} ->
      have = IO.iodata_length(resp.body || "")

      if have + byte_size(data) > cap do
        keep = binary_part(data, 0, max(cap - have, 0))

        {:halt,
         {req,
          %{resp | body: IO.iodata_to_binary([resp.body || "", keep])}
          |> Req.Response.put_private(:ash_pplan_body_truncated, true)}}
      else
        {:cont, {req, %{resp | body: IO.iodata_to_binary([resp.body || "", data])}}}
      end
    end
  end

  @impl true
  def id, do: :reactor_req
  @impl true
  def available?, do: Code.ensure_loaded?(Reactor.Req.Step)
  @impl true
  def ops, do: Map.keys(@table)
  @impl true
  def step(op, options), do: AshPPlan.Reactor.Adapter.resolve(__MODULE__, @table, op, options)
end
