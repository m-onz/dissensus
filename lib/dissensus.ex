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

  alias Dissensus.{Oracle, Fleet, Corpus, Client, Replay, ChainMonitor}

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

  @doc "Replay the corpus against current clients (regression check). See `Dissensus.Replay`."
  def replay(opts \\ []), do: Replay.summary(opts)

  @doc "Export the corpus as native-fuzzer seed files under data/seeds/."
  def export_seeds(opts \\ []), do: Replay.export_seeds(opts)

  @doc "Paths of recorded finding files."
  def findings do
    dir = Path.join(Application.get_env(:dissensus, :data_dir, "data"), "findings")

    case File.ls(dir) do
      {:ok, files} -> Enum.map(files, &Path.join(dir, &1))
      {:error, _} -> []
    end
  end
end
