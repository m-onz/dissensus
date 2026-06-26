defmodule Dissensus.Normalizer do
  @moduledoc """
  Turn a raw `Dissensus.RPC.response()` into a *canonical comparable term*.

  This is the intellectual core of the whole tool. Two clients that genuinely
  agree must produce equal canonical terms; spurious formatting differences must
  be erased; but real semantic disagreement must survive. Get this wrong in one
  direction and you drown in false positives; wrong in the other and you mask
  the bug you're hunting.

  Design choices:

    * **Hex is case-insensitive.** `0xABCD` and `0xabcd` are the same value, so
      all hex strings are lower-cased (recursively, inside maps/lists).

    * **Errors are classified, not compared verbatim.** Clients phrase the same
      failure completely differently ("execution reverted" vs "VM execution
      error: reverted"). In `:semantic` mode (default) an error collapses to a
      coarse *class* so that "both reverted" counts as agreement. Crucially,
      *unrecognised* errors keep their message (`{:other, msg}`) so a novel
      error path surfaces for human review instead of being silently merged.

    * **`:strict` mode** keeps the error `code` + a down-cased message, for when
      you want to audit even error-formatting divergence.

    * **Transport errors are passed through untouched** — the oracle, not the
      normalizer, decides they don't count as divergence.
  """

  alias Dissensus.RPC

  @type canonical ::
          {:ok, term()}
          | {:error, term()}
          | {:transport, term()}

  # For these methods the consensus-observable fact is only "did the EVM produce
  # a value?". *Why* it failed (revert / precompile error / invalid input) is not
  # observable on-chain and is phrased differently by every client, so in
  # :semantic mode every error collapses to a single class — otherwise two
  # clients that both correctly reject an input look like they disagree.
  @call_methods ~w(eth_call eth_estimateGas eth_createAccessList)

  @spec normalize(String.t(), RPC.response(), keyword()) :: canonical()
  def normalize(method, response, opts \\ [])

  # eth_sendRawTransaction: the signal is accept-vs-reject, not the tx hash.
  # Clients share a mempool via gossip, so a tx submitted to one may already be
  # known to the other — that's still "accepted", not a disagreement. Genuine
  # validation divergence (one accepts, one rejects) survives this.
  def normalize("eth_sendRawTransaction", {:ok, _hash}, _opts), do: {:ok, :accepted}

  def normalize("eth_sendRawTransaction", {:rpc_error, error}, _opts) do
    msg = Map.get(error, "message", "")

    if contains_any?(String.downcase(msg), ["already known", "alreadyknown", "already imported", "known transaction"]) do
      {:ok, :accepted}
    else
      {:error, {:rejected, classify_message(msg)}}
    end
  end

  def normalize(method, {:ok, result}, _opts), do: {:ok, normalize_ok(method, result)}

  def normalize(method, {:rpc_error, error}, opts),
    do: {:error, error_class(method, error, Keyword.get(opts, :mode, :semantic))}

  def normalize(_method, {:transport_error, reason}, _opts), do: {:transport, reason}

  # Deprecated/optional fields that clients legitimately disagree on but which
  # carry no consensus meaning. Dropped before comparison so they don't drown out
  # real divergences. This drop-list is where per-method normalization tuning
  # lives — extend it as new formatting-only differences surface.
  @dropped_fields %{
    "eth_getBlockByNumber" => ~w(totalDifficulty),
    "eth_getBlockByHash" => ~w(totalDifficulty)
  }

  defp drop_fields(map, method) when is_map(map),
    do: Map.drop(map, Map.get(@dropped_fields, method, []))

  defp drop_fields(other, _method), do: other

  # engine_newPayload*: the consensus-relevant verdict is `status` (+ which block
  # is the latest valid one). `validationError` is a free-form per-client string
  # — noise — so it's dropped. A status disagreement on the same payload is a
  # chain-split bug.
  defp normalize_ok("engine_newPayload" <> _, result) when is_map(result) do
    %{"status" => result["status"], "latestValidHash" => canonicalize(result["latestValidHash"])}
  end

  defp normalize_ok(method, result), do: result |> drop_fields(method) |> canonicalize()

  # --- value canonicalization -------------------------------------------------

  defp canonicalize("0x" <> _ = hex), do: String.downcase(hex)
  defp canonicalize(s) when is_binary(s), do: s

  defp canonicalize(map) when is_map(map) do
    Map.new(map, fn {k, v} -> {k, canonicalize(v)} end)
  end

  defp canonicalize(list) when is_list(list), do: Enum.map(list, &canonicalize/1)
  defp canonicalize(other), do: other

  # --- error classification ---------------------------------------------------

  defp error_class(_method, error, :strict) do
    code = Map.get(error, "code")
    msg = error |> Map.get("message", "") |> String.downcase()
    {code, msg}
  end

  # eth_call & friends: any failure is just "no value produced".
  defp error_class(method, _error, :semantic) when method in @call_methods, do: :call_failed

  defp error_class(_method, error, :semantic) do
    error |> Map.get("message", "") |> classify_message()
  end

  defp classify_message(msg) do
    m = String.downcase(msg)

    cond do
      contains_any?(m, ["revert"]) -> :execution_reverted
      contains_any?(m, ["insufficient funds", "insufficient balance"]) -> :insufficient_funds
      contains_any?(m, ["nonce"]) -> :nonce_error
      contains_any?(m, ["intrinsic gas", "gas limit", "out of gas", "exceeds block gas"]) -> :gas_error
      contains_any?(m, ["rlp", "decode", "malformed", "invalid", "cannot unmarshal"]) -> :invalid_input
      contains_any?(m, ["not found", "unknown block", "missing", "header not found"]) -> :not_found
      contains_any?(m, ["method not", "not supported", "does not exist"]) -> :unsupported_method
      # Unknown error: keep the message so it cannot be silently merged with a
      # different unknown error — divergence in this bucket is worth a look.
      true -> {:other, msg}
    end
  end

  defp contains_any?(haystack, needles), do: Enum.any?(needles, &String.contains?(haystack, &1))
end
