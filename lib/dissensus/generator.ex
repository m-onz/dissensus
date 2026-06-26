defmodule Dissensus.Generator do
  @moduledoc """
  Structured-but-adversarial JSON-RPC input generation.

  The strategies here target *read-only, no-account-needed* surfaces that are
  historically rich in cross-client divergence, so they work against a fresh
  devnet with no funded keys:

    * `:precompile`  — `eth_call` into the precompile addresses `0x01..0x0a`
      (ecrecover, sha256, ripemd160, identity, modexp, bn256 add/mul/pairing,
      blake2f, kzg point-eval) with edge-case-length calldata. modexp, the
      bn256 curve ops and blake2f have all produced real client bugs.

    * `:block_query` — `eth_getBlockByNumber` with boundary/garbage block tags
      (`0x`, huge numbers, `0xdeadbeef`, the named tags) — a parsing/error-path
      divergence surface.

    * `:storage`     — `eth_getStorageAt` at random addresses/slots.

  Everything is concrete data, so a `TestCase` is self-contained and replayable.
  """

  alias Dissensus.{TestCase, Tx}

  # Read-only strategies safe to run with no funded accounts. `:mixed` draws from
  # these. Transaction strategies (`:raw_tx`, `:malformed_tx`) are kept out of
  # the default mix because they mutate mempool state — opt into them explicitly
  # (e.g. `Dissensus.start(4, strategy: :raw_tx)`).
  @read_strategies [:precompile, :block_query, :storage, :access_list, :get_proof, :get_logs, :trace_call]
  @tx_strategies [:raw_tx, :malformed_tx, :malleable_tx, :blob_tx]

  @doc "Generate one test case. `:mixed` (default) picks a read-only strategy."
  @spec generate(atom()) :: TestCase.t()
  def generate(strategy \\ :mixed)

  def generate(:mixed), do: generate(Enum.random(@read_strategies))
  def generate(:tx), do: generate(Enum.random(@tx_strategies))
  def generate(:precompile), do: build(:precompile, precompile_call())
  def generate(:block_query), do: build(:block_query, block_query())
  def generate(:storage), do: build(:storage, storage_query())
  def generate(:access_list), do: build(:access_list, access_list())
  def generate(:get_proof), do: build(:get_proof, get_proof())
  def generate(:get_logs), do: build(:get_logs, get_logs())
  def generate(:trace_call), do: build(:trace_call, trace_call())
  def generate(:raw_tx), do: build(:raw_tx, {"eth_sendRawTransaction", [Tx.random_raw()]})
  def generate(:malformed_tx), do: build(:malformed_tx, {"eth_sendRawTransaction", [Tx.malformed_raw()]})
  def generate(:malleable_tx), do: build(:malleable_tx, {"eth_sendRawTransaction", [Tx.malleable_raw()]})
  def generate(:blob_tx), do: build(:blob_tx, {"eth_sendRawTransaction", [Tx.blob_raw()]})

  @doc "Read-only strategies (the `:mixed` pool)."
  def strategies, do: @read_strategies

  @doc "Transaction strategies (the `:tx` pool — mutate mempool state)."
  def tx_strategies, do: @tx_strategies

  defp build(strategy, {method, params}) do
    %TestCase{
      id: System.unique_integer([:positive, :monotonic]),
      strategy: strategy,
      method: method,
      params: params
    }
  end

  defp precompile_call do
    addr = Enum.random(1..10)
    to = "0x" <> String.pad_leading(hex(addr), 40, "0")
    data = random_hex(Enum.random([0, 1, 31, 32, 64, 96, 128, 192, 256, 1024]))
    {"eth_call", [%{"to" => to, "data" => data}, "latest"]}
  end

  defp block_query do
    # Deterministic targets only. The racy tags (`latest`/`pending`/`safe`/
    # `finalized`) are deliberately excluded: the two clients have slightly
    # different head views at the instant of the call, so those "disagree" for
    # timing reasons, not consensus reasons. `earliest` and low concrete heights
    # are stable once the chain is past genesis. The malformed tags (`0x`,
    # `0xdeadbeef`) exercise the error-parsing path — and *should* still agree,
    # so a divergence there is a genuine finding.
    tag = Enum.random(["earliest", "0x0", "0x1", "0x2", "0x3", "0x", "0xdeadbeef"])
    {"eth_getBlockByNumber", [tag, Enum.random([true, false])]}
  end

  defp storage_query do
    {"eth_getStorageAt", [random_hex(20), random_hex(32), stable_block()]}
  end

  defp access_list do
    {"eth_createAccessList",
     [%{"to" => random_hex(20), "data" => random_hex(Enum.random([0, 4, 36, 100]))}, stable_block()]}
  end

  defp get_proof do
    slots = for _ <- List.duplicate(nil, Enum.random(0..3)), do: random_hex(32)
    {"eth_getProof", [random_hex(20), slots, stable_block()]}
  end

  defp get_logs do
    # Bounded ranges only — an unbounded fromBlock:0/toBlock:latest range is a
    # DoS on the harness itself, not a useful differential.
    filter =
      %{"fromBlock" => "0x0", "toBlock" => stable_block()}
      |> maybe_put("address", random_hex(20))
      |> maybe_put("topics", [random_hex(32)])

    {"eth_getLogs", [filter]}
  end

  defp trace_call do
    # callTracer produces a normalized call tree both clients implement
    # consistently — far less format noise than the default struct logger.
    tx = %{"to" => random_hex(20), "data" => random_hex(Enum.random([0, 4, 36]))}
    {"debug_traceCall", [tx, stable_block(), %{"tracer" => "callTracer"}]}
  end

  # A deterministic, definitely-existing block — avoids head-race false positives
  # on state-dependent queries.
  defp stable_block, do: Enum.random(["earliest", "0x1", "0x2", "0x3"])

  defp maybe_put(map, key, value), do: if(Enum.random([true, false]), do: Map.put(map, key, value), else: map)

  defp hex(n), do: n |> Integer.to_string(16) |> String.downcase()

  defp random_hex(0), do: "0x"
  defp random_hex(n), do: "0x" <> (n |> :rand.bytes() |> Base.encode16(case: :lower))
end
