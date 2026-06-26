defmodule Dissensus.Worker do
  @moduledoc """
  One fuzzing loop. Each tick it picks an input, runs it through the oracle, and
  on a real divergence: minimizes it to the smallest still-diverging form,
  records a finding, banks it in the corpus, and enqueues *mutated neighbours* to
  explore next (divergences cluster).

  Input selection each tick:
    1. a queued mutant (exploit a recent find's neighbourhood), else
    2. with `:corpus_prob`, a mutated draw from the corpus (re-explore old finds), else
    3. a fresh generated input.

  Each worker is its own process under `Dissensus.Fleet`; a crash inside one
  iteration is caught and counted, and the supervisor restarts anything worse.
  """

  use GenServer
  require Logger

  alias Dissensus.{Generator, Oracle, Findings, Corpus, Mutator, Minimizer}

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  @doc "Snapshot this worker's counters."
  def stats(pid), do: GenServer.call(pid, :stats)

  @impl true
  def init(opts) do
    state = %{
      id: Keyword.get(opts, :id, 0),
      strategy: Keyword.get(opts, :strategy, :mixed),
      mode: Keyword.get(opts, :mode, :semantic),
      interval: Keyword.get(opts, :interval, 250),
      minimize: Keyword.get(opts, :minimize, true),
      mutate: Keyword.get(opts, :mutate, true),
      corpus_prob: Keyword.get(opts, :corpus_prob, 0.1),
      fanout: Keyword.get(opts, :fanout, 4),
      queue: [],
      runs: 0,
      finds: 0,
      errors: 0
    }

    schedule(0)
    {:ok, state}
  end

  @impl true
  def handle_info(:tick, state) do
    state =
      try do
        run_once(state)
      rescue
        e ->
          Logger.error("worker #{state.id} iteration error: #{Exception.message(e)}")
          %{state | runs: state.runs + 1, errors: state.errors + 1}
      end

    schedule(state.interval)
    {:noreply, state}
  end

  @impl true
  def handle_call(:stats, _from, state) do
    stats = state |> Map.take([:id, :strategy, :runs, :finds, :errors]) |> Map.put(:queued, length(state.queue))
    {:reply, stats, state}
  end

  defp run_once(state) do
    {tc, state} = next_input(state)
    result = Oracle.compare(tc.method, tc.params, mode: state.mode)

    if divergent?(result) do
      record_find(tc, result, state)
    else
      %{state | runs: state.runs + 1}
    end
  end

  defp record_find(tc, result, state) do
    tc = maybe_minimize(tc, state)
    # Re-run on the (possibly minimized) input so the recorded finding matches it.
    result = if tc.strategy == :minimized, do: Oracle.compare(tc.method, tc.params, mode: state.mode), else: result

    Findings.record(result, tc)
    Corpus.add(tc)

    mutants = if state.mutate, do: Mutator.mutate(tc, state.fanout), else: []
    %{state | queue: state.queue ++ mutants, finds: state.finds + 1, runs: state.runs + 1}
  end

  # --- input selection --------------------------------------------------------

  defp next_input(%{queue: [next | rest]} = state), do: {next, %{state | queue: rest}}

  defp next_input(state) do
    if state.mutate and :rand.uniform() < state.corpus_prob do
      case Corpus.random() do
        nil -> {Generator.generate(state.strategy), state}
        seed -> {Mutator.mutate(seed, 1) |> hd(), state}
      end
    else
      {Generator.generate(state.strategy), state}
    end
  end

  # --- helpers ----------------------------------------------------------------

  defp maybe_minimize(tc, %{minimize: true} = state) do
    Minimizer.minimize(tc, fn t -> divergent?(Oracle.compare(t.method, t.params, mode: state.mode)) end)
  end

  defp maybe_minimize(tc, _state), do: tc

  # A divergence only counts if >= 2 clients actually participated.
  defp divergent?(%Oracle{} = r), do: r.divergent? and length(r.participated) >= 2

  defp schedule(ms), do: Process.send_after(self(), :tick, ms)
end
