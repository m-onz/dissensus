defmodule Dissensus.NormalizerTest do
  use ExUnit.Case, async: true

  alias Dissensus.Normalizer

  test "lower-cases hex in ok results" do
    assert Normalizer.normalize("eth_call", {:ok, "0xABCD"}) == {:ok, "0xabcd"}
  end

  test "canonicalizes nested maps and lists recursively" do
    raw = {:ok, %{"hash" => "0xAB", "uncles" => ["0xCD", "0xEf"]}}
    assert Normalizer.normalize("eth_getBlockByNumber", raw) ==
             {:ok, %{"hash" => "0xab", "uncles" => ["0xcd", "0xef"]}}
  end

  test "revert errors collapse to one class regardless of wording" do
    a = Normalizer.normalize("eth_getBalance", {:rpc_error, %{"code" => 3, "message" => "execution reverted: x"}})
    b = Normalizer.normalize("eth_getBalance", {:rpc_error, %{"code" => -32000, "message" => "VM error: reverted"}})
    assert a == b
    assert a == {:error, :execution_reverted}
  end

  test "eth_call errors all collapse to :call_failed (reason isn't consensus-observable)" do
    revert = Normalizer.normalize("eth_call", {:rpc_error, %{"message" => "execution reverted"}})
    precompile = Normalizer.normalize("eth_call", {:rpc_error, %{"message" => "EVM error: PrecompileError"}})
    invalid = Normalizer.normalize("eth_call", {:rpc_error, %{"message" => "invalid input length"}})
    assert revert == {:error, :call_failed}
    assert revert == precompile
    assert revert == invalid
  end

  test "unknown errors keep their message so they cannot be silently merged" do
    a = Normalizer.normalize("x", {:rpc_error, %{"message" => "kaboom one"}})
    b = Normalizer.normalize("x", {:rpc_error, %{"message" => "kaboom two"}})
    assert a == {:error, {:other, "kaboom one"}}
    refute a == b
  end

  test "strict mode keeps error code and down-cased message" do
    r = Normalizer.normalize("x", {:rpc_error, %{"code" => -32000, "message" => "Nonce Too Low"}}, mode: :strict)
    assert r == {:error, {-32000, "nonce too low"}}
  end

  test "transport errors pass through untouched" do
    assert Normalizer.normalize("x", {:transport_error, :econnrefused}) == {:transport, :econnrefused}
  end

  test "eth_sendRawTransaction collapses to accept/reject" do
    accepted = Normalizer.normalize("eth_sendRawTransaction", {:ok, "0xabc"})
    known = Normalizer.normalize("eth_sendRawTransaction", {:rpc_error, %{"message" => "already known"}})
    reverted = Normalizer.normalize("eth_sendRawTransaction", {:rpc_error, %{"message" => "nonce too low"}})
    assert accepted == {:ok, :accepted}
    # gossip duplicate is still "accepted", not a disagreement
    assert known == {:ok, :accepted}
    assert reverted == {:error, {:rejected, :nonce_error}}
  end

  test "common error families are recognised" do
    classify = fn msg -> Normalizer.normalize("x", {:rpc_error, %{"message" => msg}}) end
    assert classify.("insufficient funds for gas") == {:error, :insufficient_funds}
    assert classify.("nonce too high") == {:error, :nonce_error}
    assert classify.("intrinsic gas too low") == {:error, :gas_error}
    assert classify.("rlp: input too short") == {:error, :invalid_input}
    assert classify.("header not found") == {:error, :not_found}
  end
end
