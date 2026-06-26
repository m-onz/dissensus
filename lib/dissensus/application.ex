defmodule Dissensus.Application do
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      # The corpus owns the DETS table; start it before anything that writes.
      Dissensus.Corpus,
      # The fuzzing fleet starts empty — call Dissensus.start/2 once a devnet is up.
      Dissensus.Fleet,
      # The chain-split monitor starts inactive — call Dissensus.watch_chain/1.
      Dissensus.ChainMonitor
    ]

    opts = [strategy: :one_for_one, name: Dissensus.Supervisor]
    Supervisor.start_link(children, opts)
  end
end
