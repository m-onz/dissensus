defmodule Dissensus.Findings do
  @moduledoc """
  Persist a divergence to disk as pretty JSON, one file per finding, under
  `<data_dir>/findings/`. These are the artifacts you actually read: each one
  records the request, which clients landed in which group, and the raw
  per-client responses so you can reproduce and triage by hand.

  Terms that aren't JSON-native (the `{:ok, _}` / `{:error, class}` tuples) are
  rendered with `inspect/1` — these files are for human eyes, not re-parsing
  (the corpus is the machine-readable replay source).
  """

  require Logger

  alias Dissensus.{Oracle, TestCase}

  @spec record(Oracle.t(), TestCase.t() | nil) :: Path.t()
  def record(%Oracle{} = r, tc \\ nil) do
    dir = Path.join(data_dir(), "findings")
    File.mkdir_p!(dir)

    ts = DateTime.utc_now() |> DateTime.to_iso8601()
    short = :erlang.phash2({r.method, r.params}) |> Integer.to_string(16)
    file = Path.join(dir, "#{stamp(ts)}-#{r.method}-#{short}.json")

    payload = %{
      "recorded_at" => ts,
      "method" => r.method,
      "params" => r.params,
      "strategy" => tc && tc.strategy,
      "participated" => r.participated,
      "excluded" => r.excluded,
      "majority" => r.majority,
      "suspects" => r.suspects,
      "latencies_ms" => r.latencies,
      "groups" => encode_groups(r.groups),
      "raw" => encode_raw(r.raw)
    }

    File.write!(file, Jason.encode_to_iodata!(payload, pretty: true))

    Logger.warning(
      "DISSENSUS divergence: #{r.method} split #{inspect(Map.values(r.groups))} -> #{file}"
    )

    file
  end

  defp encode_groups(groups),
    do: Map.new(groups, fn {norm, names} -> {inspect(norm), names} end)

  defp encode_raw(raw),
    do:
      Map.new(raw, fn {name, resp} ->
        {name, inspect(resp, limit: :infinity, printable_limit: :infinity)}
      end)

  defp stamp(iso), do: String.replace(iso, ~r/[:.]/, "")

  defp data_dir, do: Application.get_env(:dissensus, :data_dir, "data")
end
