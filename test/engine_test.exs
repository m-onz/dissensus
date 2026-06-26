defmodule Dissensus.EngineTest do
  use ExUnit.Case, async: true

  alias Dissensus.{JWT, Payload, Normalizer, Engine}

  test "compare returns a clean error (not an exit) when the JWT secret is unset" do
    # test env has no DISSENSUS_JWT_SECRET configured
    assert Engine.compare("engine_newPayloadV4", [%{}, [], "0x0", []]) == {:error, :missing_jwt_secret}
  end

  describe "JWT" do
    test "token has three base64url segments and verifies against the secret" do
      secret = :crypto.strong_rand_bytes(32)
      token = JWT.token(secret, %{iat: 1000})
      assert [h, p, s] = String.split(token, ".")
      expected = Base.url_encode64(:crypto.mac(:hmac, :sha256, secret, h <> "." <> p), padding: false)
      assert s == expected
    end

    test "payload carries the iat claim" do
      token = JWT.token(:crypto.strong_rand_bytes(32), %{iat: 4242})
      [_h, p, _s] = String.split(token, ".")
      assert {:ok, json} = Base.url_decode64(p, padding: false)
      assert %{"iat" => 4242} = Jason.decode!(json)
    end
  end

  describe "Payload" do
    defp block do
      %{
        "parentHash" => "0x" <> String.duplicate("11", 32),
        "miner" => "0x" <> String.duplicate("22", 20),
        "stateRoot" => "0x" <> String.duplicate("33", 32),
        "receiptsRoot" => "0x" <> String.duplicate("44", 32),
        "logsBloom" => "0x" <> String.duplicate("00", 256),
        "mixHash" => "0x" <> String.duplicate("55", 32),
        "number" => "0x5",
        "gasLimit" => "0x1c9c380",
        "gasUsed" => "0x0",
        "timestamp" => "0x64",
        "extraData" => "0x",
        "baseFeePerGas" => "0x7",
        "hash" => "0x" <> String.duplicate("66", 32),
        "withdrawals" => [],
        "blobGasUsed" => "0x0",
        "excessBlobGas" => "0x0",
        "parentBeaconBlockRoot" => "0x" <> String.duplicate("77", 32)
      }
    end

    test "to_payload maps block fields onto the ExecutionPayload shape" do
      p = Payload.to_payload(block(), [])
      assert p["feeRecipient"] == block()["miner"]
      assert p["prevRandao"] == block()["mixHash"]
      assert p["blockHash"] == block()["hash"]
      assert p["transactions"] == []
    end

    test "params_for builds the 4-element newPayloadV4 params" do
      assert [payload, [], beacon, []] = Payload.params_for(block(), [])
      assert is_map(payload)
      assert beacon == block()["parentBeaconBlockRoot"]
    end

    test "mutate changes exactly one field and names it" do
      params = Payload.params_for(block(), [])
      {[mutated | _], field} = Payload.mutate(params)
      [orig | _] = params
      assert mutated[field] != orig[field]
      others = Map.keys(orig) -- [field]
      assert Enum.all?(others, fn k -> mutated[k] == orig[k] end)
    end
  end

  describe "Normalizer (engine)" do
    test "reduces newPayload to status + latestValidHash, dropping validationError" do
      raw = {:ok, %{"status" => "INVALID", "latestValidHash" => "0xABC", "validationError" => "geth wording"}}
      assert {:ok, %{"status" => "INVALID", "latestValidHash" => "0xabc"}} =
               Normalizer.normalize("engine_newPayloadV4", raw)
    end

    test "same status with different validationError strings agree" do
      a = Normalizer.normalize("engine_newPayloadV4", {:ok, %{"status" => "INVALID", "latestValidHash" => nil, "validationError" => "foo"}})
      b = Normalizer.normalize("engine_newPayloadV4", {:ok, %{"status" => "INVALID", "latestValidHash" => nil, "validationError" => "bar"}})
      assert a == b
    end

    test "different statuses on the same payload diverge" do
      valid = Normalizer.normalize("engine_newPayloadV4", {:ok, %{"status" => "VALID", "latestValidHash" => "0x1"}})
      invalid = Normalizer.normalize("engine_newPayloadV4", {:ok, %{"status" => "INVALID", "latestValidHash" => nil}})
      refute valid == invalid
    end
  end
end
