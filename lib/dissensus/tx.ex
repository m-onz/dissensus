defmodule Dissensus.Tx do
  @moduledoc """
  Build and sign EIP-1559 (type-2) transactions, and produce adversarial raw
  payloads for fuzzing the `eth_sendRawTransaction` validation path.

  Encoding (EIP-2718 / EIP-1559):

      unsigned = 0x02 || rlp([chainId, nonce, maxPrio, maxFee, gas, to, value, data, accessList])
      sighash  = keccak256(unsigned)
      (r, s, yParity) = secp256k1_sign(sighash, privkey)
      signed   = 0x02 || rlp([chainId, nonce, maxPrio, maxFee, gas, to, value, data, accessList, yParity, r, s])

  The raw hex of `signed` is what goes to `eth_sendRawTransaction`.

  Two flavours of fuzz input:

    * `random_raw/1` — a *validly signed* tx whose fields are pushed to
      boundaries (sub-intrinsic gas, zero fee, value > balance, huge nonce,
      contract-creation). These exercise the post-decode validation rules.
    * `malformed_raw/0` — bytes that should fail to *decode* (truncated, wrong
      type byte, corrupted signature). These exercise the decoder itself.

  Both clients should agree on accept/reject for every one of these. A
  disagreement is a transaction-validation divergence — exactly the bug class.
  """

  alias Dissensus.Account

  # secp256k1 group order, for high-s malleability construction.
  @secp256k1_n 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141

  @doc "Build the signed raw-tx hex string for the given fields."
  @spec build(map()) :: String.t()
  def build(fields) do
    account = Map.fetch!(fields, :account)
    chain_id = Map.get(fields, :chain_id, chain_id())

    tx = [
      uint(chain_id),
      uint(Map.get(fields, :nonce, 0)),
      uint(Map.get(fields, :max_priority_fee, 1)),
      uint(Map.get(fields, :max_fee, 100_000_000_000)),
      uint(Map.get(fields, :gas, 21_000)),
      addr(Map.get(fields, :to)),
      uint(Map.get(fields, :value, 0)),
      data(Map.get(fields, :data, "")),
      Map.get(fields, :access_list, [])
    ]

    sighash = ExKeccak.hash_256(<<0x02>> <> ExRLP.encode(tx))
    {:ok, {r, s, y_parity}} = ExSecp256k1.sign(sighash, account.private_key_bytes)

    signed = tx ++ [uint(y_parity), trim(r), trim(s)]
    "0x" <> Base.encode16(<<0x02>> <> ExRLP.encode(signed), case: :lower)
  end

  @doc """
  A validly-signed transaction with boundary-pushed fields. `nonce` is random in
  a small range (we don't track on-chain nonce, so most will be nonce-rejected —
  which is itself a fine accept/reject differential signal).
  """
  @spec random_raw(keyword()) :: String.t()
  def random_raw(opts \\ []) do
    build(%{
      account: Keyword.get_lazy(opts, :account, &Account.random/0),
      nonce: Enum.random([0, 0, 1, 2, 5, 0xFFFFFFFF, 0xFFFFFFFFFFFFFFFF]),
      max_priority_fee: Enum.random([0, 1, 1_000_000_000]),
      max_fee: Enum.random([0, 1, 100_000_000_000, 0xFFFFFFFFFFFFFFFFFFFF]),
      gas: Enum.random([0, 1, 20_999, 21_000, 100_000, 0xFFFFFFFFFF]),
      to: Enum.random([random_address(), random_address(), nil]),
      value: Enum.random([0, 1, 10_000_000_000_000_000, 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF]),
      data: random_hex(Enum.random([0, 4, 32, 256]))
    })
  end

  @doc "A payload designed to fail decoding (not just validation)."
  @spec malformed_raw() :: String.t()
  def malformed_raw do
    valid = random_raw()
    <<"0x", body::binary>> = valid
    bytes = Base.decode16!(body, case: :lower)

    mutated =
      case Enum.random(1..4) do
        # truncate
        1 -> binary_part(bytes, 0, max(div(byte_size(bytes), 2), 1))
        # wrong EIP-2718 type byte
        2 -> <<0x7F, binary_part(bytes, 1, byte_size(bytes) - 1)::binary>>
        # corrupt the trailing signature bytes
        3 -> binary_part(bytes, 0, byte_size(bytes) - 5) <> :rand.bytes(5)
        # random garbage with a plausible type byte
        4 -> <<0x02>> <> :rand.bytes(Enum.random([1, 8, 40]))
      end

    "0x" <> Base.encode16(mutated, case: :lower)
  end

  @doc """
  A type-2 tx whose signature is *valid bytes* but non-canonical or out of range
  — the signature-malleability surface (EIP-2 high-s, bad yParity, zero r/s).
  Spec-compliant clients must reject all of these; historically some didn't, and
  inconsistent handling is a consensus-divergence source. Built by signing
  normally then mutating the signature without re-signing.
  """
  @spec malleable_raw(keyword()) :: String.t()
  def malleable_raw(opts \\ []) do
    account = Keyword.get_lazy(opts, :account, &Account.random/0)

    tx = [
      uint(chain_id()),
      uint(Enum.random(0..5)),
      uint(1),
      uint(100_000_000_000),
      uint(21_000),
      addr(random_address()),
      uint(1),
      data(""),
      []
    ]

    sighash = ExKeccak.hash_256(<<0x02>> <> ExRLP.encode(tx))
    {:ok, {r, s, y}} = ExSecp256k1.sign(sighash, account.private_key_bytes)

    {yp, rr, ss} =
      case Enum.random([:high_s, :bad_yparity, :zero_r, :zero_s]) do
        # s' = N - s flips the curve point's parity; s' > N/2 must be rejected.
        :high_s -> {uint(1 - y), trim(r), uint(@secp256k1_n - :binary.decode_unsigned(s))}
        :bad_yparity -> {uint(Enum.random([2, 3])), trim(r), trim(s)}
        :zero_r -> {uint(y), uint(0), trim(s)}
        :zero_s -> {uint(y), trim(r), uint(0)}
      end

    signed = tx ++ [yp, rr, ss]
    "0x" <> Base.encode16(<<0x02>> <> ExRLP.encode(signed), case: :lower)
  end

  @doc """
  A type-3 (EIP-4844 blob) transaction in its network-wrapper form, with
  structural edge cases: blob/commitment/proof count mismatches, bad
  versioned-hash version bytes, and wrong blob sizes. This fuzzes the *decoder*
  and *structural blob validation* — the freshest, least-battle-tested tx
  surface. (It does not produce valid KZG commitments; KZG-verification fuzzing
  would need c-kzg + the trusted setup, a future addition.)
  """
  @spec blob_raw(keyword()) :: String.t()
  def blob_raw(opts \\ []) do
    account = Keyword.get_lazy(opts, :account, &Account.random/0)
    n_hashes = Enum.random([0, 1, 1, 2, 3, 6])
    hashes = for _ <- List.duplicate(nil, n_hashes), do: versioned_hash()

    body = [
      uint(chain_id()),
      uint(Enum.random(0..3)),
      uint(1),
      uint(100_000_000_000),
      uint(21_000),
      # blob txs forbid contract creation — `to` must be present
      addr(random_address()),
      uint(0),
      data(""),
      [],
      uint(Enum.random([0, 1, 1_000_000_000])),
      hashes
    ]

    sighash = ExKeccak.hash_256(<<0x03>> <> ExRLP.encode(body))
    {:ok, {r, s, y}} = ExSecp256k1.sign(sighash, account.private_key_bytes)
    signed_body = body ++ [uint(y), trim(r), trim(s)]

    # Network wrapper: counts deliberately (sometimes) mismatched against hashes.
    n_blobs = Enum.random([n_hashes, n_hashes, max(n_hashes - 1, 0), n_hashes + 1])
    blobs = for _ <- List.duplicate(nil, n_blobs), do: blob_bytes()
    commitments = for _ <- List.duplicate(nil, n_blobs), do: :rand.bytes(48)
    proofs = for _ <- List.duplicate(nil, n_blobs), do: :rand.bytes(48)

    wrapper = <<0x03>> <> ExRLP.encode([signed_body, blobs, commitments, proofs])
    "0x" <> Base.encode16(wrapper, case: :lower)
  end

  @doc "The configured devnet chain id."
  def chain_id, do: Application.get_env(:dissensus, :chain_id, 3_151_908)

  # 32-byte versioned hash; version byte usually 0x01 (valid), sometimes wrong.
  defp versioned_hash do
    ver = Enum.random([0x01, 0x01, 0x00, 0x02, :rand.uniform(255)])
    <<ver>> <> :rand.bytes(31)
  end

  # Blob payload: correct size (131072) occasionally, wrong-and-small mostly
  # (a wrong size must be rejected — and small keeps the harness cheap).
  defp blob_bytes do
    size = Enum.random([0, 1, 128, 4096, 4096, 131_072])
    :rand.bytes(size)
  end

  # --- RLP field encoders -----------------------------------------------------

  # Unsigned integers: minimal big-endian, 0 -> empty string (RLP convention).
  defp uint(0), do: ""
  defp uint(n) when is_integer(n) and n > 0, do: :binary.encode_unsigned(n)

  # `to`: 20 raw bytes, or empty string for contract creation.
  defp addr(nil), do: ""
  defp addr("0x" <> hex), do: Base.decode16!(hex, case: :mixed)

  defp data(""), do: ""
  defp data("0x"), do: ""
  defp data("0x" <> hex), do: Base.decode16!(hex, case: :mixed)
  defp data(bin) when is_binary(bin), do: bin

  # r/s come from the NIF as 32 bytes; RLP encodes them as integers (strip
  # leading zero bytes).
  defp trim(<<0, rest::binary>>), do: trim(rest)
  defp trim(bin), do: bin

  defp random_address, do: "0x" <> (20 |> :rand.bytes() |> Base.encode16(case: :lower))

  defp random_hex(0), do: "0x"
  defp random_hex(n), do: "0x" <> (n |> :rand.bytes() |> Base.encode16(case: :lower))
end
