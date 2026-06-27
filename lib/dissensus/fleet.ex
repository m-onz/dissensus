defmodule Dissensus.Fleet do
  @moduledoc """
  Dynamic supervisor for the fuzzing fleet. Workers are started on demand and
  restarted on crash (`:one_for_one`), so a long research run survives transient
  faults without losing the rest of the fleet.
  """

  use DynamicSupervisor

  alias Dissensus.Worker

  def start_link(_opts), do: DynamicSupervisor.start_link(__MODULE__, :ok, name: __MODULE__)

  @impl true
  def init(:ok), do: DynamicSupervisor.init(strategy: :one_for_one)

  @doc """
  Start `n` workers. Per-worker opts (`:strategy`, `:mode`, `:interval`) are
  forwarded; each worker also gets a sequential `:id`. `n <= 0` starts none and
  returns `[]` (rather than `1..n` counting *down* and starting one worker).
  """
  @spec start_workers(integer(), keyword()) :: [DynamicSupervisor.on_start_child()]
  def start_workers(n, opts \\ [])

  def start_workers(n, _opts) when is_integer(n) and n <= 0, do: []

  def start_workers(n, opts) when is_integer(n) do
    for i <- 1..n do
      DynamicSupervisor.start_child(__MODULE__, {Worker, Keyword.put(opts, :id, i)})
    end
  end

  @doc "Terminate every running worker."
  def stop_all do
    for {_, pid, _, _} <- DynamicSupervisor.which_children(__MODULE__) do
      DynamicSupervisor.terminate_child(__MODULE__, pid)
    end

    :ok
  end

  @doc "How many workers are currently running."
  def size, do: DynamicSupervisor.count_children(__MODULE__).active

  @doc "Aggregate per-worker stats."
  def stats do
    for {_, pid, _, _} <- DynamicSupervisor.which_children(__MODULE__),
        is_pid(pid),
        do: Worker.stats(pid)
  end
end
