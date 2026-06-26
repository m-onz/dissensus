defmodule Dissensus.Corpus do
  @moduledoc """
  Persistent store of *interesting* inputs — the test cases that triggered a
  divergence. Backed by DETS (on-disk Erlang term storage, no external service),
  keyed by `{method, params}` so re-discovering the same case is a no-op.

  This is the seed bank: a found divergence is saved here so you can replay it
  deterministically after a client upgrade to check whether the bug survived.
  """

  use GenServer
  require Logger

  alias Dissensus.TestCase

  @name __MODULE__
  @table :dissensus_corpus

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: @name)

  @doc "Add a test case (or its `{method, params}`). Returns the corpus key."
  @spec add(TestCase.t()) :: {String.t(), list()}
  def add(%TestCase{} = tc), do: GenServer.call(@name, {:add, tc})

  @doc "Is this `{method, params}` key already in the corpus?"
  def member?({_method, _params} = key), do: GenServer.call(@name, {:member?, key})

  @doc "All stored test cases."
  @spec all() :: [TestCase.t()]
  def all, do: GenServer.call(@name, :all)

  @doc "Number of stored cases."
  def count, do: GenServer.call(@name, :count)

  @doc "A random stored case, or nil if the corpus is empty."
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
  def handle_call({:add, %TestCase{method: m, params: p} = tc}, _from, %{table: t} = s) do
    key = {m, p}
    :dets.insert(t, {key, tc})
    {:reply, key, s}
  end

  def handle_call({:member?, key}, _from, %{table: t} = s),
    do: {:reply, :dets.member(t, key), s}

  def handle_call(:all, _from, %{table: t} = s) do
    all = :dets.foldl(fn {_k, tc}, acc -> [tc | acc] end, [], t)
    {:reply, all, s}
  end

  def handle_call(:count, _from, %{table: t} = s),
    do: {:reply, :dets.info(t, :size), s}

  def handle_call(:random, _from, %{table: t} = s) do
    case :dets.foldl(fn {_k, tc}, acc -> [tc | acc] end, [], t) do
      [] -> {:reply, nil, s}
      all -> {:reply, Enum.random(all), s}
    end
  end

  @impl true
  def terminate(_reason, %{table: t}), do: :dets.close(t)
end
