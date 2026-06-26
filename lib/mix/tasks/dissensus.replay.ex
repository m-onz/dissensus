defmodule Mix.Tasks.Dissensus.Replay do
  @shortdoc "Replay the banked corpus against the current clients"
  @moduledoc """
  Re-run every divergence-triggering input in the corpus against the currently
  configured clients and report which still reproduce.

      DISSENSUS_CLIENTS="geth=...,reth=..." mix dissensus.replay

  Pass `--export` to also write native-fuzzer seed files under `data/seeds/`.
  """
  use Mix.Task

  @impl true
  def run(args) do
    {:ok, _} = Application.ensure_all_started(:dissensus)

    s = Dissensus.Replay.summary()
    Mix.shell().info("corpus replay: #{s.total} cases, #{s.resolved} resolved, #{s.still_divergent} still divergent")

    for tc <- s.still_divergent_cases do
      Mix.shell().info("  still diverges: #{tc.method} #{inspect(tc.params, limit: 3)}")
    end

    if "--export" in args do
      n = Dissensus.Replay.export_seeds()
      Mix.shell().info("exported #{n} seed file(s) to data/seeds/")
    end
  end
end
