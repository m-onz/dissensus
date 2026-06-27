defmodule Dissensus.Findings do
  @moduledoc """
  Persist a divergence as a self-contained **finding bundle** — a directory under
  `<data_dir>/findings/` holding everything needed to read, reproduce, and submit
  it. A single JSON blob isn't a credible bounty artifact; a bundle is.

  Each bundle directory contains:

    * `README.md`        — human triage summary: what diverged, who's suspect, how to replay.
    * `case.json`        — the replayable input (`strategy` / `method` / `params`).
    * `divergence.json`  — the structured split: groups, majority, suspects, latencies, fingerprint.
    * `responses.json`   — raw per-client responses (inspected; tuples aren't JSON-native).
    * `clients.json`     — the RPC + engine endpoints this run was pointed at.
    * `metadata.json`    — recorded_at, chain id, dissensus/Elixir/OTP versions, fingerprint, novelty.
    * `replay.exs`       — `mix run <dir>/replay.exs` re-runs this exact comparison.
    * `network.yaml`     — the devnet params (copied from `devnet/network_params.yaml` if present).

  Genesis isn't captured here (Dissensus has no handle on it); the README points
  at `kurtosis files download` so it can be attached by hand for a submission.
  """

  require Logger

  alias Dissensus.{Oracle, TestCase, Fingerprint, Client, Engine}

  @doc """
  Write a finding bundle for `r`. `opts` may carry `:fingerprint` (else computed)
  and `:novel` (whether this is the first sighting of the class). Returns the
  bundle directory path.
  """
  @spec record(Oracle.t(), TestCase.t() | nil, keyword()) :: Path.t()
  def record(%Oracle{} = r, tc \\ nil, opts \\ []) do
    fp = Keyword.get(opts, :fingerprint) || Fingerprint.fingerprint(r)
    novel = Keyword.get(opts, :novel)
    ts = DateTime.utc_now() |> DateTime.to_iso8601()

    dir = bundle_dir(r, ts)
    File.mkdir_p!(dir)

    write_json(dir, "case.json", %{
      "recorded_at" => ts,
      "strategy" => tc && tc.strategy,
      "method" => r.method,
      "params" => r.params
    })

    write_json(dir, "divergence.json", %{
      "fingerprint" => fp,
      "class" => describe_class(r),
      "participated" => r.participated,
      "excluded" => r.excluded,
      "majority" => r.majority,
      "suspects" => r.suspects,
      "latencies_ms" => r.latencies,
      "groups" => encode_groups(r.groups)
    })

    write_json(dir, "responses.json", encode_raw(r.raw))
    write_json(dir, "clients.json", encode_clients())
    write_json(dir, "metadata.json", metadata(ts, fp, novel))

    File.write!(Path.join(dir, "replay.exs"), replay_script(r, dir))
    File.write!(Path.join(dir, "README.md"), readme(r, tc, fp, novel, ts, dir))
    copy_network_params(dir)

    Logger.warning(
      "DISSENSUS divergence (#{novelty_word(novel)} class #{fp}): #{r.method} " <>
        "split #{inspect(Map.values(r.groups))} -> #{dir}"
    )

    dir
  end

  # --- bundle pieces ----------------------------------------------------------

  defp bundle_dir(r, ts) do
    short = :erlang.phash2({r.method, r.params}) |> Integer.to_string(16)
    Path.join([data_dir(), "findings", "#{stamp(ts)}-#{r.method}-#{short}"])
  end

  defp describe_class(r) do
    d = Fingerprint.describe(r)
    %{"method" => d.method, "shapes" => Enum.map(d.shapes, &inspect/1), "suspects" => d.suspects}
  end

  defp metadata(ts, fp, novel) do
    %{
      "recorded_at" => ts,
      "fingerprint" => fp,
      "novel" => novel,
      "chain_id" => Application.get_env(:dissensus, :chain_id),
      "dissensus_version" => version(),
      "elixir_version" => System.version(),
      "otp_release" => to_string(:erlang.system_info(:otp_release))
    }
  end

  defp encode_clients do
    %{
      "rpc" => Enum.map(Client.all(), &client_map/1),
      "engine" => Enum.map(Engine.clients(), &client_map/1)
    }
  end

  defp client_map(c), do: %{"name" => c.name, "el_type" => c.el_type, "rpc_url" => c.rpc_url}

  defp replay_script(r, dir) do
    method = inspect(r.method)
    params = inspect(r.params, limit: :infinity, printable_limit: :infinity)

    """
    # Replay this finding against the currently-configured clients:
    #
    #     mix run #{Path.basename(dir)}/replay.exs
    #
    # Point DISSENSUS_CLIENTS (and, for engine_* methods, DISSENSUS_ENGINE_CLIENTS
    # + DISSENSUS_JWT_SECRET) at your devnet first — e.g. eval "$(./scripts/ports.sh)".
    method = #{method}
    params = #{params}

    result =
      if String.starts_with?(method, "engine_"),
        do: Dissensus.Engine.compare(method, params),
        else: Dissensus.Oracle.compare(method, params)

    case result do
      %Dissensus.Oracle{} = r ->
        IO.puts("still divergent?: \#{r.divergent? and length(r.participated) >= 2}")
        IO.inspect(r.groups, label: "groups", limit: :infinity)
        IO.inspect(r.suspects, label: "suspects")

      other ->
        IO.inspect(other, label: "compare failed")
    end
    """
  end

  defp readme(r, tc, fp, novel, ts, dir) do
    groups =
      r.groups
      |> Enum.map(fn {outcome, names} -> "- `#{Enum.join(names, ", ")}` → `#{inspect(outcome)}`" end)
      |> Enum.join("\n")

    """
    # Dissensus finding — #{r.method}

    - **Recorded:** #{ts}
    - **Behavior class (fingerprint):** `#{fp}`#{novel_suffix(novel)}
    - **Strategy:** `#{tc && tc.strategy}`
    - **Suspect client(s):** #{format_list(r.suspects)}
    - **Majority (agreeing) set:** #{format_list(r.majority)}
    - **Participated:** #{format_list(r.participated)} · **Excluded (down):** #{format_list(r.excluded)}

    ## The disagreement

    Each line is one normalized-outcome group and the clients that produced it. A
    finding means there is more than one group among participating clients.

    #{groups}

    Per-client latency (ms): `#{inspect(r.latencies)}`

    ## Reproduce

    ```sh
    # from the project root, with the devnet wired up:
    mix run #{Path.relative_to(dir, File.cwd!())}/replay.exs
    ```

    The exact request is in `case.json`; raw per-client responses are in
    `responses.json`; the endpoints this run targeted are in `clients.json`.

    ## For a submission

    Attach the devnet genesis (not captured automatically):

    ```sh
    kurtosis files download dissensus el_cl_genesis_data ./genesis
    ```

    `network.yaml` (the devnet params, if present) records the fork schedule and
    client matrix this was found against.
    """
  end

  # --- helpers ----------------------------------------------------------------

  defp copy_network_params(dir) do
    src = Path.join([File.cwd!(), "devnet", "network_params.yaml"])
    if File.exists?(src), do: File.cp!(src, Path.join(dir, "network.yaml"))
  end

  defp encode_groups(groups),
    do: Map.new(groups, fn {norm, names} -> {inspect(norm), names} end)

  defp encode_raw(raw),
    do:
      Map.new(raw, fn {name, resp} ->
        {name, inspect(resp, limit: :infinity, printable_limit: :infinity)}
      end)

  defp write_json(dir, name, data),
    do: File.write!(Path.join(dir, name), Jason.encode_to_iodata!(data, pretty: true))

  defp version, do: :dissensus |> Application.spec(:vsn) |> to_string()

  defp novelty_word(true), do: "NEW"
  defp novelty_word(false), do: "known"
  defp novelty_word(_), do: "unscored"

  defp novel_suffix(true), do: " — **new class**"
  defp novel_suffix(false), do: " — repeat of a known class"
  defp novel_suffix(_), do: ""

  defp format_list(nil), do: "_none_"
  defp format_list([]), do: "_none_"
  defp format_list(names), do: names |> Enum.map(&"`#{&1}`") |> Enum.join(", ")

  defp stamp(iso), do: String.replace(iso, ~r/[:.]/, "")

  defp data_dir, do: Application.get_env(:dissensus, :data_dir, "data")
end
