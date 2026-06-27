defmodule Dissensus do
  @moduledoc """
  Differential testing harness for Ethereum execution clients.

  *Dissensus* fans an identical JSON-RPC request out to every configured client
  at once, normalizes the answers, and flags any disagreement — the signal that
  points at a consensus-divergence or DoS bug. The clients run as Docker
  containers in a local Kurtosis devnet; this app is the orchestration and
  differential-oracle layer on top.

  ## Quick start (from `iex -S mix`)

      iex> Dissensus.clients()          # what we're pointed at
      iex> Dissensus.probe()            # one-shot: do they agree on the head block?
      iex> Dissensus.compare("eth_call", [%{"to" => "0x...05", "data" => "0x..."}, "latest"])
      iex> Dissensus.start(6)           # launch a 6-worker read-only fuzz fleet
      iex> Dissensus.start(4, strategy: :tx)  # a transaction-validation fleet
      iex> Dissensus.stats()            # per-worker runs/finds
      iex> Dissensus.findings()         # paths of recorded divergences
      iex> Dissensus.replay()           # re-check the corpus after a client upgrade
      iex> Dissensus.export_seeds()     # dump corpus as native-fuzzer seeds
      iex> Dissensus.stop()             # halt the fleet
  """

  alias Dissensus.{Oracle, Fleet, Corpus, Client, Replay, ChainMonitor, Engine, Payload, Findings, TestCase}

  @doc "The configured clients."
  defdelegate clients, to: Client, as: :all

  @doc "Run one differential comparison. See `Dissensus.Oracle.compare/3`."
  defdelegate compare(method, params, opts \\ []), to: Oracle

  @doc "One-shot sanity probe: do clients agree on the current head block number?"
  def probe, do: compare("eth_blockNumber", [])

  @doc "Start `n` fuzzing workers (default 4). Opts forwarded to each worker."
  def start(n \\ 4, opts \\ []), do: Fleet.start_workers(n, opts)

  @doc "Stop the whole fleet."
  def stop, do: Fleet.stop_all()

  @doc "Aggregate fleet stats."
  def stats, do: Fleet.stats()

  @doc "Banked divergence-triggering inputs."
  def corpus, do: Corpus.all()

  @doc "Start the chain-split monitor (watches block hash/state-root agreement by height)."
  def watch_chain(opts \\ []), do: ChainMonitor.watch(opts)

  @doc "Stop the chain-split monitor."
  def unwatch_chain, do: ChainMonitor.unwatch()

  @doc "Chain-split monitor status/counters."
  def chain_status, do: ChainMonitor.status()

  @doc "The configured Engine API (authrpc) endpoints."
  def engine_clients, do: Engine.clients()

  @doc """
  Replay a recent *empty* block through `engine_newPayloadV4` on every client and
  compare verdicts — the VALID baseline. Returns the `Oracle` result.
  """
  def replay_payload(opts \\ []) do
    [rpc | _] = Client.all()

    case Payload.recent_replayable(rpc, Keyword.get(opts, :lookback, 256)) do
      {:ok, _block, params} -> Engine.compare(Payload.method(), params)
      :error -> {:error, :no_replayable_block}
    end
  end

  @doc """
  Replay a recent block as the baseline, then feed `count` mutated payloads to
  every client's Engine API and report whether they agree on the verdict.

  **Aborts before any mutation/recording unless the baseline is trustworthy** —
  at least 2 participating clients, no divergence, and a VALID verdict from all
  of them. Otherwise a setup/replay failure (an unfaithful payload, a down node)
  could be persisted as a false "chain-split" finding. Returns
  `{:error, {:bad_baseline, reason, verdict}}` in that case.

  A divergence on a *mutated* payload is a real block-validity disagreement — the
  chain-split bug class — and is recorded as a finding.
  """
  def engine_fuzz(opts \\ []) do
    count = Keyword.get(opts, :count, 20)
    lookback = Keyword.get(opts, :lookback, 256)
    [rpc | _] = Client.all()

    with {:ok, block, params} <- Payload.recent_replayable(rpc, lookback),
         %Oracle{} = baseline <- Engine.compare(Payload.method(), params),
         :ok <- baseline_ok(baseline) do
      results =
        for _ <- 1..count do
          {mutated, field} = Payload.mutate(params)
          r = Engine.compare(Payload.method(), mutated)

          if match?(%Oracle{}, r) and r.divergent? and length(r.participated) >= 2 do
            Findings.record(r, %TestCase{strategy: :engine_mutation, method: Payload.method(), params: mutated})
          end

          {field, r}
        end

      %{
        base_height: block["number"],
        base_verdict: verdict(baseline),
        mutations: count,
        divergent: Enum.count(results, &recorded_divergence?/1),
        by_field: results |> Enum.filter(&recorded_divergence?/1) |> Enum.frequencies_by(&elem(&1, 0))
      }
    else
      :error -> {:error, :no_replayable_block}
      {:error, _} = err -> err
    end
  end

  # A baseline is only trustworthy if enough clients answered, they agree, and
  # the verdict is VALID — i.e. the replay genuinely reproduced a valid block.
  defp baseline_ok(%Oracle{} = b) do
    cond do
      length(b.participated) < 2 -> {:error, {:bad_baseline, :too_few_participants, verdict(b)}}
      b.divergent? -> {:error, {:bad_baseline, :divergent, verdict(b)}}
      not Enum.all?(Map.values(b.normalized), &match?({:ok, %{"status" => "VALID"}}, &1)) ->
        {:error, {:bad_baseline, :not_all_valid, verdict(b)}}

      true ->
        :ok
    end
  end

  defp recorded_divergence?({_field, %Oracle{} = r}), do: r.divergent? and length(r.participated) >= 2
  defp recorded_divergence?(_), do: false

  defp verdict(%Oracle{normalized: n}),
    do: n |> Map.values() |> Enum.map(fn {:ok, %{"status" => s}} -> s; o -> o end) |> Enum.uniq()

  @doc "Replay the corpus against current clients (regression check). See `Dissensus.Replay`."
  def replay(opts \\ []), do: Replay.summary(opts)

  @doc "Export the corpus as native-fuzzer seed files under data/seeds/."
  def export_seeds(opts \\ []), do: Replay.export_seeds(opts)

  @doc "Paths of recorded finding bundles (one directory per divergence)."
  def findings do
    dir = Path.join(Application.get_env(:dissensus, :data_dir, "data"), "findings")

    case File.ls(dir) do
      {:ok, files} -> Enum.map(files, &Path.join(dir, &1))
      {:error, _} -> []
    end
  end
end
