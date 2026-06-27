defmodule Dissensus.Corpus do
  @moduledoc """
  Persistent store of *interesting* inputs — one representative test case per
  divergence **class**. Backed by DETS (on-disk Erlang term storage, no external
  service).

  Keyed by the behavioral `Dissensus.Fingerprint`, not `{method, params}`: a bug
  found by a thousand mutated inputs should occupy one corpus slot, not a
  thousand. Each entry counts how many inputs hit its class (`hits`), so a run can
  report new classes vs. repeats. `add/2` returns `:new` the first time a class is
  seen and `:known` thereafter.

  This is the seed bank: a representative is replayed deterministically after a
  client upgrade to check whether the bug class survived.
  """

  use GenServer
  require Logger

  alias Dissensus.TestCase

  @name __MODULE__
  @table :dissensus_corpus

  @type entry :: %{case: TestCase.t(), fingerprint: integer(), hits: non_neg_integer()}

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: @name)

  @doc """
  Record `tc` under its behavioral `fingerprint`. Returns `:new` if this is the
  first input of the class (and `tc` becomes its representative), `:known` if the
  class was already banked (the existing representative is kept; the hit counted).
  """
  @spec add(TestCase.t(), integer()) :: :new | :known
  def add(%TestCase{} = tc, fingerprint) when is_integer(fingerprint),
    do: GenServer.call(@name, {:add, tc, fingerprint})

  @doc "Is this behavioral `fingerprint` already banked?"
  @spec member?(integer()) :: boolean()
  def member?(fingerprint) when is_integer(fingerprint),
    do: GenServer.call(@name, {:member?, fingerprint})

  @doc "All stored representative test cases (one per class)."
  @spec all() :: [TestCase.t()]
  def all, do: GenServer.call(@name, :all)

  @doc "All stored entries, with fingerprint and hit count."
  @spec entries() :: [entry()]
  def entries, do: GenServer.call(@name, :entries)

  @doc "Number of stored classes."
  def count, do: GenServer.call(@name, :count)

  @doc "A random stored representative case, or nil if the corpus is empty."
  @spec random() :: TestCase.t() | nil
  def random, do: GenServer.call(@name, :random)

  # --- server -----------------------------------------------------------------

  @impl true
  def init(opts) do
    dir = Keyword.get(opts, :dir, Application.get_env(:dissensus, :data_dir, "data"))
    File.mkdir_p!(dir)
    path = dir |> Path.join("corpus.dets") |> String.to_charlist()
    {:ok, @table} = :dets.open_file(@table, file: path, type: :set)
    Logger.info("corpus open: #{:dets.info(@table, :size)} case(s) at #{path}")
    {:ok, %{table: @table}}
  end

  @impl true
  def handle_call({:add, %TestCase{} = tc, fp}, _from, %{table: t} = s) do
    reply =
      case :dets.lookup(t, fp) do
        [{^fp, entry}] ->
          :dets.insert(t, {fp, %{entry | hits: entry.hits + 1}})
          :known

        [] ->
          :dets.insert(t, {fp, %{case: tc, fingerprint: fp, hits: 1}})
          :new
      end

    {:reply, reply, s}
  end

  def handle_call({:member?, fp}, _from, %{table: t} = s),
    do: {:reply, :dets.member(t, fp), s}

  def handle_call(:all, _from, %{table: t} = s),
    do: {:reply, Enum.map(entries(t), & &1.case), s}

  def handle_call(:entries, _from, %{table: t} = s),
    do: {:reply, entries(t), s}

  def handle_call(:count, _from, %{table: t} = s),
    do: {:reply, :dets.info(t, :size), s}

  def handle_call(:random, _from, %{table: t} = s) do
    case entries(t) do
      [] -> {:reply, nil, s}
      es -> {:reply, Enum.random(es).case, s}
    end
  end

  # Fold the table into entry maps, tolerating any legacy `{key, %TestCase{}}`
  # rows from the old `{method, params}`-keyed schema.
  defp entries(t) do
    :dets.foldl(
      fn
        {fp, %{case: _} = entry}, acc -> [Map.put_new(entry, :fingerprint, fp) | acc]
        {_k, %TestCase{} = tc}, acc -> [%{case: tc, fingerprint: nil, hits: 1} | acc]
        _, acc -> acc
      end,
      [],
      t
    )
  end

  @impl true
  def terminate(_reason, %{table: t}), do: :dets.close(t)
end
