defmodule Dissensus.Payload do
  @moduledoc """
  Build Engine API `ExecutionPayload`s by **replaying** real blocks, and corrupt
  them for mutation testing.

  Replay-and-mutate is the practical way to drive `engine_newPayload`: building a
  *valid* payload from scratch means reimplementing block production, but a block
  the chain already produced is valid by construction. Replaying a known block
  yields VALID across all clients (the baseline); mutating a field then asks
  whether every client *rejects* the now-inconsistent block the same way. A
  client that says VALID where the others say INVALID (or vice-versa) on the same
  payload is the literal chain-split mechanism.

  Targets `engine_newPayloadV4` (Prague/Electra) — params:
  `[executionPayload, expectedBlobVersionedHashes, parentBeaconBlockRoot, executionRequests]`.
  Replay is cleanest for blocks with no blob txs and no execution requests
  (`expectedBlobVersionedHashes` / `executionRequests` = `[]`), which covers the
  common case; blocks with blobs need their versioned hashes extracted (todo).
  """

  alias Dissensus.{Client, RPC}

  @method "engine_newPayloadV4"

  # Fields safe to corrupt for mutation testing.
  @mutable_hashes ~w(stateRoot receiptsRoot prevRandao parentHash feeRecipient logsBloom blockHash)
  @mutable_nums ~w(gasLimit gasUsed timestamp baseFeePerGas blobGasUsed excessBlobGas)

  def method, do: @method

  @doc "The newPayloadV4 params for block at `height`, fetched from `client`."
  @spec fetch(Client.t(), non_neg_integer()) :: {:ok, map(), list()} | :error
  def fetch(%Client{} = client, height) do
    tag = "0x" <> Integer.to_string(height, 16)

    case RPC.call(client, "eth_getBlockByNumber", [tag, false]) do
      {:ok, block} when is_map(block) ->
        case fetch_raw_txs(client, block["transactions"]) do
          {:ok, raws} -> {:ok, block, params_for(block, raws)}
          # Couldn't faithfully reconstruct this block's txs — don't pretend we
          # did (a non-faithful payload yields a spurious INVALID/divergence).
          :error -> :error
        end

      _ ->
        :error
    end
  end

  @doc """
  Find a recent *empty* block (no txs) within `lookback` of head — the cleanest
  VALID replay baseline. Returns `{:ok, block, params}` or `:error`.
  """
  @spec recent_empty(Client.t(), pos_integer()) :: {:ok, map(), list()} | :error
  def recent_empty(%Client{} = client, lookback \\ 256) do
    with {:ok, "0x" <> hex} <- RPC.call(client, "eth_blockNumber", []) do
      head = String.to_integer(hex, 16)
      lo = max(head - lookback, 0)

      # Light scan: just check tx-count via the cheap block fetch; an empty block
      # needs no raw-tx round-trips, so only build params once we hit one.
      Enum.find_value(head..lo//-1, :error, fn n ->
        tag = "0x" <> Integer.to_string(n, 16)

        case RPC.call(client, "eth_getBlockByNumber", [tag, false]) do
          {:ok, %{"transactions" => []} = b} -> {:ok, b, params_for(b, [])}
          _ -> nil
        end
      end)
    else
      _ -> :error
    end
  end

  @doc """
  A replayable recent block: prefers a recent *empty* block (cleanest), else
  falls back to the block `lag` behind head (reconstructed with its raw txs).
  A known canonical block replays to VALID as long as its txs reconstruct
  faithfully, which `eth_getRawTransactionByHash` ensures.
  """
  @spec recent_replayable(Client.t(), pos_integer()) :: {:ok, map(), list()} | :error
  def recent_replayable(%Client{} = client, lookback \\ 256) do
    case recent_empty(client, lookback) do
      {:ok, _, _} = ok ->
        ok

      :error ->
        # No empty block in range. Fall back to a recent block, but scan a small
        # window for one whose txs fully reconstruct (fetch/2 returns :error if
        # any raw tx can't be fetched) rather than trusting a single height.
        with {:ok, "0x" <> hex} <- RPC.call(client, "eth_blockNumber", []) do
          head = String.to_integer(hex, 16)

          Enum.find_value((head - 2)..max(head - 12, 0)//-1, :error, fn n ->
            case fetch(client, n) do
              {:ok, _, _} = ok -> ok
              :error -> nil
            end
          end)
        else
          _ -> :error
        end
    end
  end

  @doc "Build the ExecutionPayload map from a block result and its raw tx list."
  @spec to_payload(map(), [String.t()]) :: map()
  def to_payload(block, raw_txs) do
    %{
      "parentHash" => block["parentHash"],
      "feeRecipient" => block["miner"],
      "stateRoot" => block["stateRoot"],
      "receiptsRoot" => block["receiptsRoot"],
      "logsBloom" => block["logsBloom"],
      "prevRandao" => block["mixHash"],
      "blockNumber" => block["number"],
      "gasLimit" => block["gasLimit"],
      "gasUsed" => block["gasUsed"],
      "timestamp" => block["timestamp"],
      "extraData" => block["extraData"],
      "baseFeePerGas" => block["baseFeePerGas"],
      "blockHash" => block["hash"],
      "transactions" => raw_txs,
      "withdrawals" => block["withdrawals"] || [],
      "blobGasUsed" => block["blobGasUsed"],
      "excessBlobGas" => block["excessBlobGas"]
    }
  end

  @doc "Full newPayloadV4 params list for a block."
  def params_for(block, raw_txs) do
    [to_payload(block, raw_txs), [], block["parentBeaconBlockRoot"], []]
  end

  @doc """
  Corrupt one field of the payload in `params`, returning `{new_params, field}`.
  Leaves `blockHash` consistent with nothing — so this primarily exercises the
  block-hash/field-integrity checks (every client should reject; the question is
  whether they agree on the verdict).
  """
  @spec mutate(list()) :: {list(), String.t() | nil}
  def mutate([payload | rest]) do
    {field, mutated} =
      (@mutable_hashes ++ @mutable_nums)
      |> Enum.shuffle()
      |> Enum.filter(&Map.has_key?(payload, &1))
      |> effective_corruption(payload)

    {[mutated | rest], field}
  end

  # Try the present fields in random order until one actually changes the payload,
  # so a mutation is never a silent no-op (a field whose value isn't a corruptible
  # hex/number would otherwise leave the payload — and thus the verdict —
  # identical to the VALID baseline). Only fields the payload actually has are
  # considered, so `mutate/1` is safe on hand-built/fork-specific payloads that
  # omit e.g. the blob-gas fields; if none of them are present, `{nil, payload}`.
  defp effective_corruption([], payload), do: {nil, payload}

  defp effective_corruption([field | tail], payload) do
    mutated = Map.update!(payload, field, &corrupt(field, &1))

    cond do
      mutated != payload -> {field, mutated}
      tail == [] -> {field, mutated}
      true -> effective_corruption(tail, payload)
    end
  end

  # --- corruption -------------------------------------------------------------

  defp corrupt(field, val) when field in @mutable_nums, do: bump(val)
  defp corrupt(_field, "0x" <> _ = hex), do: flip_hex(hex)
  defp corrupt(_field, other), do: other

  defp bump("0x" <> hex) do
    n = if hex == "", do: 0, else: String.to_integer(hex, 16)
    "0x" <> Integer.to_string(n + 1, 16)
  end

  defp bump(other), do: other

  defp flip_hex("0x" <> h) do
    case Base.decode16(h, case: :mixed) do
      {:ok, <<>>} -> "0x01"
      {:ok, bytes} ->
        i = :rand.uniform(byte_size(bytes)) - 1
        <<pre::binary-size(i), b, post::binary>> = bytes
        "0x" <> Base.encode16(<<pre::binary, Bitwise.bxor(b, 1)::8, post::binary>>, case: :lower)

      :error ->
        "0x00"
    end
  end

  # All-or-nothing: a faithful payload needs every raw tx exactly. If any can't
  # be fetched, fail the whole block rather than substitute a placeholder that
  # would make the replay diverge for setup reasons, not consensus reasons.
  @spec fetch_raw_txs(Client.t(), [String.t()]) :: {:ok, [String.t()]} | :error
  defp fetch_raw_txs(_client, []), do: {:ok, []}

  defp fetch_raw_txs(client, hashes) when is_list(hashes) do
    result =
      Enum.reduce_while(hashes, [], fn h, acc ->
        case RPC.call(client, "eth_getRawTransactionByHash", [h]) do
          {:ok, raw} when is_binary(raw) -> {:cont, [raw | acc]}
          _ -> {:halt, :error}
        end
      end)

    case result do
      :error -> :error
      acc -> {:ok, Enum.reverse(acc)}
    end
  end
end
