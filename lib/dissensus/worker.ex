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

  alias Dissensus.{Generator, Oracle, Findings, Corpus, Mutator, Minimizer, Fingerprint}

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
      classes: 0,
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
    stats = state |> Map.take([:id, :strategy, :runs, :finds, :classes, :errors]) |> Map.put(:queued, length(state.queue))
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
    # Skip the expensive work (minimize, bundle, neighbourhood explore) for a
    # class we've already banked — this is the noise-reduction the fingerprint
    # buys. A small race between workers can double-bundle a class; harmless.
    fp = Fingerprint.fingerprint(result)

    if Corpus.member?(fp) do
      Corpus.add(tc, fp)
      %{state | finds: state.finds + 1, runs: state.runs + 1}
    else
      record_novel(tc, result, state)
    end
  end

  defp record_novel(tc, result, state) do
    minimized = maybe_minimize(tc, state)

    # Re-run on the minimized input so the recorded finding matches it. The re-run
    # can flip non-divergent on a transient (head race, a hang clearing) — if it
    # does, fall back to the original (known-divergent) finding rather than
    # writing a single-group "finding" to disk.
    {tc, result} =
      if minimized.strategy == :minimized do
        rerun = Oracle.compare(minimized.method, minimized.params, mode: state.mode)
        pick_recorded({tc, result}, {minimized, rerun}, divergent?(rerun))
      else
        {tc, result}
      end

    fp = Fingerprint.fingerprint(result)
    novelty = Corpus.add(tc, fp)
    Findings.record(result, tc, fingerprint: fp, novel: novelty == :new)

    mutants = if state.mutate, do: Mutator.mutate(tc, state.fanout), else: []

    %{
      state
      | queue: state.queue ++ mutants,
        finds: state.finds + 1,
        classes: state.classes + (if novelty == :new, do: 1, else: 0),
        runs: state.runs + 1
    }
  end

  # Choose what to record after minimization. The minimized re-run can flip
  # non-divergent on a transient (head race, a hang clearing); keep it only when
  # it still diverges, otherwise fall back to the original (known-divergent)
  # finding so we never write a single-group "finding" to disk. Pure, so the
  # fallback rule is unit-tested without a devnet.
  @doc false
  def pick_recorded(_original, minimized, true), do: minimized
  def pick_recorded(original, _minimized, false), do: original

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
