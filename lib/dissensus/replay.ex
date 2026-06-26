defmodule Dissensus.Replay do
  @moduledoc """
  The coordination/replay half of the white-box bridge.

  Two jobs:

    * **Regression replay** — re-run every banked corpus input against the
      *current* clients. After you upgrade Geth or Reth, this tells you which
      previously-found divergences are now resolved and which still reproduce.

    * **Seed export** — dump the corpus into a directory of seed files a native,
      coverage-guided fuzzer can ingest as a starting corpus:
        - `eth_sendRawTransaction` cases → the raw tx *bytes* (`seeds/tx/*.bin`),
          directly consumable by a Go (`FuzzDecodeTx`) or Rust (`cargo fuzz`)
          transaction-decoder harness.
        - everything else → the `{method, params}` as JSON (`seeds/rpc/*.json`).

  This is where Dissensus stops being black-box: the divergences it finds over
  the RPC boundary become the seed corpus for in-process fuzzing of one client's
  own code, with Dissensus still owning discovery, replay and triage.
  """

  alias Dissensus.{Corpus, Oracle}

  @type replayed :: %{case: Dissensus.TestCase.t(), still_divergent?: boolean(), result: Oracle.t()}

  @doc "Replay every corpus case against the current clients."
  @spec run(keyword()) :: [replayed()]
  def run(opts \\ []) do
    Corpus.all()
    |> Enum.map(fn tc ->
      r = Oracle.compare(tc.method, tc.params, opts)
      %{case: tc, still_divergent?: r.divergent? and length(r.participated) >= 2, result: r}
    end)
  end

  @doc "Replay and summarize: how many corpus cases still diverge."
  @spec summary(keyword()) :: map()
  def summary(opts \\ []) do
    replayed = run(opts)
    still = Enum.filter(replayed, & &1.still_divergent?)

    %{
      total: length(replayed),
      still_divergent: length(still),
      resolved: length(replayed) - length(still),
      still_divergent_cases: Enum.map(still, & &1.case)
    }
  end

  @doc """
  Export the corpus as native-fuzzer seed files under `<data_dir>/seeds/`.
  Returns the number of files written.
  """
  @spec export_seeds(keyword()) :: non_neg_integer()
  def export_seeds(opts \\ []) do
    base = Keyword.get(opts, :dir, Path.join(data_dir(), "seeds"))
    tx_dir = Path.join(base, "tx")
    rpc_dir = Path.join(base, "rpc")
    File.mkdir_p!(tx_dir)
    File.mkdir_p!(rpc_dir)

    Corpus.all()
    |> Enum.map(&export_one(&1, tx_dir, rpc_dir))
    |> Enum.count(& &1)
  end

  defp export_one(%{method: "eth_sendRawTransaction", params: [raw | _]} = _tc, tx_dir, _rpc_dir)
       when is_binary(raw) do
    with "0x" <> hex <- raw,
         {:ok, bytes} <- Base.decode16(hex, case: :mixed) do
      name = bytes |> ExKeccak.hash_256() |> Base.encode16(case: :lower) |> binary_part(0, 16)
      File.write!(Path.join(tx_dir, name <> ".bin"), bytes)
      true
    else
      _ -> false
    end
  end

  defp export_one(tc, _tx_dir, rpc_dir) do
    payload = %{"method" => tc.method, "params" => tc.params}
    short = :erlang.phash2({tc.method, tc.params}) |> Integer.to_string(16)
    File.write!(Path.join(rpc_dir, "#{tc.method}-#{short}.json"), Jason.encode_to_iodata!(payload, pretty: true))
    true
  end

  defp data_dir, do: Application.get_env(:dissensus, :data_dir, "data")
end
