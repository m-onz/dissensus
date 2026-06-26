defmodule Dissensus.ChainMonitor do
  @moduledoc """
  Watches the canonical chain for the bug that actually matters: a **chain
  split**. For each height (kept a few blocks behind the slowest client's head,
  so every client definitely has it), it asks all clients for the block and
  compares it. If two clients report a different `blockHash` / `stateRoot` /
  `receiptsRoot` for the *same height*, that is consensus divergence happening
  live on-chain — the highest-severity finding, and almost noise-free.

  This is a different loop from the input fuzzer: instead of probing the RPC
  surface, it confirms the clients agree on the chain they are building. It
  reuses `Oracle.compare/3` for the block fetch, so the same normalization
  (e.g. dropping the deprecated `totalDifficulty`) applies — a surviving
  divergence is a real hash/root mismatch.

  Starts inactive; call `Dissensus.watch_chain/1` to begin.
  """

  use GenServer
  require Logger

  alias Dissensus.{Client, RPC, Oracle, Findings}

  @name __MODULE__

  def start_link(_opts), do: GenServer.start_link(__MODULE__, :ok, name: @name)

  @doc "Begin watching. Opts: `:interval` ms (default 3000), `:lag` blocks behind head (default 2)."
  def watch(opts \\ []), do: GenServer.call(@name, {:watch, opts})

  @doc "Stop watching."
  def unwatch, do: GenServer.call(@name, :unwatch)

  @doc "Current monitor status and counters."
  def status, do: GenServer.call(@name, :status)

  @impl true
  def init(:ok) do
    {:ok, %{active: false, interval: 3_000, lag: 2, last_height: nil, checked: 0, agreed: 0, splits: 0}}
  end

  @impl true
  def handle_call({:watch, opts}, _from, state) do
    state = %{
      state
      | active: true,
        interval: Keyword.get(opts, :interval, state.interval),
        lag: Keyword.get(opts, :lag, state.lag)
    }

    send(self(), :tick)
    {:reply, :ok, state}
  end

  def handle_call(:unwatch, _from, state), do: {:reply, :ok, %{state | active: false}}

  def handle_call(:status, _from, state),
    do: {:reply, Map.take(state, [:active, :interval, :lag, :last_height, :checked, :agreed, :splits]), state}

  @impl true
  def handle_info(:tick, %{active: false} = state), do: {:noreply, state}

  def handle_info(:tick, state) do
    state = check(state)
    Process.send_after(self(), :tick, state.interval)
    {:noreply, state}
  end

  # --- core check -------------------------------------------------------------

  defp check(state) do
    case target_height(state.lag) do
      {:ok, height} when height != state.last_height ->
        compare_height(height, state)

      _ ->
        state
    end
  end

  # Heights behind the *minimum* head, so every client has the block.
  defp target_height(lag) do
    heads =
      Client.all()
      |> Enum.map(&head_number/1)
      |> Enum.reject(&is_nil/1)

    if length(heads) >= 2 do
      height = Enum.min(heads) - lag
      if height >= 0, do: {:ok, height}, else: :skip
    else
      :skip
    end
  end

  defp head_number(client) do
    case RPC.call(client, "eth_blockNumber", [], timeout: 2_000) do
      {:ok, "0x" <> _ = hex} -> hex |> String.replace_prefix("0x", "") |> String.to_integer(16)
      _ -> nil
    end
  end

  defp compare_height(height, state) do
    tag = "0x" <> Integer.to_string(height, 16)
    r = Oracle.compare("eth_getBlockByNumber", [tag, false], timeout: 4_000)

    cond do
      not (length(r.participated) >= 2) ->
        state

      r.divergent? ->
        Findings.record(r, %Dissensus.TestCase{strategy: :chain_split, method: r.method, params: r.params})

        Logger.error(
          "CHAIN SPLIT at height #{height}: groups=#{inspect(r.groups)} suspects=#{inspect(r.suspects)}"
        )

        %{state | last_height: height, checked: state.checked + 1, splits: state.splits + 1}

      true ->
        %{state | last_height: height, checked: state.checked + 1, agreed: state.agreed + 1}
    end
  end
end
