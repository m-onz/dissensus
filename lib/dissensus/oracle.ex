defmodule Dissensus.Oracle do
  @moduledoc """
  The differential oracle: fire one identical request at every configured
  client concurrently, normalize the responses, and report whether they agree.

  This is the BEAM playing to its strengths — N independent RPC calls fanned out
  with `Task.async_stream`, each isolated, with a hard per-batch timeout.

  ## Liveness vs. input-induced failure (the DoS signal)

  Not every non-answer is the same, and the distinction is the whole point of
  DoS hunting:

    * **Node down** — connection refused / host unreachable. The node isn't
      participating at all; it is *excluded* and never counts as divergence.
    * **Input-induced failure** — the node was up, its peers answered this exact
      input, but *it* timed out, was killed, or returned a 5xx. That is a
      potential crash / denial-of-service and counts as a participating outcome
      (`{:no_response, …}`), so it diverges from the peers that answered.

  Per-client latency is captured too: "client A takes 50× longer on this input"
  is a soft-DoS signal you can mine from `:latencies`.

  A result is `divergent?` when participating clients fall into >1 normalized
  group; `majority`/`suspects` break the tie when there are 3+ clients.
  """

  alias Dissensus.{Client, RPC, Normalizer}

  defstruct [
    :method,
    :params,
    :raw,
    :normalized,
    :groups,
    :divergent?,
    :participated,
    :excluded,
    :majority,
    :suspects,
    :latencies
  ]

  @type outcome :: Normalizer.canonical() | {:no_response, term()}

  @type t :: %__MODULE__{
          method: String.t(),
          params: list(),
          raw: %{atom() => RPC.response()},
          normalized: %{atom() => outcome()},
          groups: %{outcome() => [atom()]},
          divergent?: boolean(),
          participated: [atom()],
          excluded: [atom()],
          majority: [atom()] | nil,
          suspects: [atom()],
          latencies: %{atom() => non_neg_integer()}
        }

  # Transport reasons that mean "the node is down", not "this input broke it".
  @down_reasons [:econnrefused, :closed, :nxdomain, :ehostunreach, :ehostdown, :enetunreach, :econnreset]

  @doc """
  Compare `method`/`params` across clients.

  Options: `:clients`, `:timeout` (per-batch ms, default 6000), `:mode`
  (`:semantic` | `:strict`), `:rpc_fun` (injectable for tests).
  """
  @spec compare(String.t(), list(), keyword()) :: t()
  def compare(method, params, opts \\ []) do
    clients = Keyword.get(opts, :clients, Client.all())
    # Floor the batch timeout so the per-client RPC timeout (batch - 500) stays
    # comfortably positive; a too-small caller value would otherwise make the
    # inner timeout zero/negative and produce bogus transport behavior.
    timeout = opts |> Keyword.get(:timeout, 6_000) |> max(1_000)
    rpc_timeout = timeout - 500
    mode = Keyword.get(opts, :mode, :semantic)
    rpc_fun = Keyword.get(opts, :rpc_fun, &RPC.call/4)

    # ordered: true so we can zip results back to the client that produced them —
    # we need to know *which* client a kill/timeout belongs to.
    results =
      clients
      |> Task.async_stream(
        fn c ->
          t0 = System.monotonic_time(:millisecond)
          resp = rpc_fun.(c, method, params, timeout: rpc_timeout)
          {resp, System.monotonic_time(:millisecond) - t0}
        end,
        timeout: timeout,
        on_timeout: :kill_task,
        ordered: true
      )
      |> Enum.zip(clients)
      |> Enum.map(fn
        {{:ok, {resp, ms}}, c} -> {c.name, resp, ms}
        # Killed by the batch timeout: the node was up (its peers answered) but
        # this input hung it past the deadline — an input-induced DoS outcome.
        {{:exit, :timeout}, c} -> {c.name, {:no_response, :killed}, timeout}
        # The task itself crashed (rpc_fun raised — a harness/transport fault, not
        # a client verdict). Don't manufacture a divergence from our own bug.
        {{:exit, reason}, c} -> {c.name, {:harness_error, reason}, timeout}
      end)

    classified = Enum.map(results, fn {name, resp, ms} -> {name, classify(resp, method, mode), ms} end)

    {down, live} = Enum.split_with(classified, fn {_n, c, _ms} -> c == :down end)

    normalized = Map.new(live, fn {name, {:participate, canon}, _ms} -> {name, canon} end)
    groups = Enum.group_by(normalized, fn {_n, c} -> c end, fn {n, _} -> n end)
    {majority, suspects} = vote(groups)

    %__MODULE__{
      method: method,
      params: params,
      raw: Map.new(results, fn {n, resp, _ms} -> {n, resp} end),
      normalized: normalized,
      groups: groups,
      divergent?: map_size(groups) > 1,
      participated: Enum.map(live, fn {n, _, _} -> n end),
      excluded: Enum.map(down, fn {n, _, _} -> n end),
      majority: majority,
      suspects: suspects,
      latencies: Map.new(results, fn {n, _resp, ms} -> {n, ms} end)
    }
  end

  # --- liveness classification ------------------------------------------------

  # Node up but this input hung it -> participating DoS outcome.
  defp classify({:no_response, :killed}, _method, _mode), do: {:participate, {:no_response, :timeout}}

  # Our own task crashed on this input (rpc_fun raised — not a client verdict).
  # Exclude it like a non-participating node rather than inventing a divergence.
  defp classify({:harness_error, _reason}, _method, _mode), do: :down

  defp classify({:transport_error, %{reason: :timeout}}, _method, _mode),
    do: {:participate, {:no_response, :timeout}}

  defp classify({:transport_error, %{reason: reason}}, _method, _mode) when reason in @down_reasons,
    do: :down

  # Node responded with a server error to this specific input -> DoS-ish.
  defp classify({:transport_error, {:http_status, status, _body}}, _method, _mode),
    do: {:participate, {:no_response, {:http, status}}}

  # Unknown transport failure: conservatively treat as "down" (don't manufacture
  # divergence from an ambiguous network error).
  defp classify({:transport_error, _other}, _method, _mode), do: :down

  defp classify(resp, method, mode), do: {:participate, Normalizer.normalize(method, resp, mode: mode)}

  # --- majority vote ----------------------------------------------------------

  defp vote(groups) when map_size(groups) <= 1, do: {nil, []}

  defp vote(groups) do
    ranked = groups |> Map.values() |> Enum.sort_by(&length/1, :desc)
    [top | rest] = ranked
    runner_up = rest |> List.first([]) |> length()

    if length(top) > runner_up do
      {top, List.flatten(rest)}
    else
      {nil, List.flatten(ranked)}
    end
  end
end
