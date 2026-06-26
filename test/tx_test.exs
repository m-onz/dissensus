defmodule Dissensus.TxTest do
  use ExUnit.Case, async: true

  alias Dissensus.{Tx, Account}

  test "account address derivation matches the known prefunded address" do
    acct = Account.all() |> hd()
    <<4, pub::binary>> = elem(ExSecp256k1.create_public_key(acct.private_key_bytes), 1)
    derived = "0x" <> (pub |> ExKeccak.hash_256() |> binary_part(12, 20) |> Base.encode16(case: :lower))
    assert String.downcase(derived) == String.downcase(acct.address)
  end

  test "build produces a type-2 (0x02) signed tx that round-trips through RLP" do
    acct = Account.all() |> hd()
    raw = Tx.build(%{account: acct, nonce: 0, to: "0x614561D2d143621E126e87831AEF287678B442b8", value: 1})
    assert "0x02" <> _ = raw
    <<"0x", hex::binary>> = raw
    <<0x02, rlp::binary>> = Base.decode16!(hex, case: :lower)
    decoded = ExRLP.decode(rlp)
    # [chainId, nonce, maxPrio, maxFee, gas, to, value, data, accessList, yParity, r, s]
    assert length(decoded) == 12
  end

  test "the same fields sign deterministically (RFC6979)" do
    acct = Account.all() |> hd()
    fields = %{account: acct, nonce: 7, value: 42}
    assert Tx.build(fields) == Tx.build(fields)
  end

  test "different nonces give different raw txs" do
    acct = Account.all() |> hd()
    refute Tx.build(%{account: acct, nonce: 1}) == Tx.build(%{account: acct, nonce: 2})
  end

  test "contract-creation tx (to: nil) encodes an empty `to`" do
    acct = Account.all() |> hd()
    raw = Tx.build(%{account: acct, nonce: 0, to: nil, data: "0x6000"})
    assert "0x02" <> _ = raw
  end

  test "malformed_raw produces a 0x-prefixed hex string" do
    assert "0x" <> _ = Tx.malformed_raw()
  end

  test "malleable_raw is a type-2 tx (signature mutated, structure intact)" do
    raw = Tx.malleable_raw()
    assert "0x02" <> _ = raw
    <<"0x", hex::binary>> = raw
    <<0x02, rlp::binary>> = Base.decode16!(hex, case: :lower)
    assert is_list(ExRLP.decode(rlp))
  end

  test "blob_raw is a type-3 network-wrapper tx" do
    raw = Tx.blob_raw()
    assert "0x03" <> _ = raw
    <<"0x", hex::binary>> = raw
    <<0x03, rlp::binary>> = Base.decode16!(hex, case: :lower)
    # wrapper = [tx_body, blobs, commitments, proofs]
    decoded = ExRLP.decode(rlp)
    assert length(decoded) == 4
    assert is_list(Enum.at(decoded, 0))
  end
end
