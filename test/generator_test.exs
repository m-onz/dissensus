defmodule Dissensus.GeneratorTest do
  use ExUnit.Case, async: true

  alias Dissensus.{Generator, TestCase}

  test "every strategy yields a well-formed test case" do
    all = [:precompile, :block_query, :storage, :access_list, :get_proof, :get_logs,
           :trace_call, :raw_tx, :malformed_tx, :malleable_tx, :blob_tx, :mixed, :tx]

    for s <- all do
      tc = Generator.generate(s)
      assert %TestCase{method: m, params: p} = tc
      assert is_binary(m)
      assert is_list(p)
      assert is_integer(tc.id)
    end
  end

  test "tx strategies target eth_sendRawTransaction with a hex payload" do
    for s <- [:raw_tx, :malformed_tx] do
      tc = Generator.generate(s)
      assert tc.method == "eth_sendRawTransaction"
      assert [raw] = tc.params
      assert "0x" <> _ = raw
    end
  end

  test "precompile strategy targets a precompile address 0x01..0x0a" do
    for _ <- 1..50 do
      tc = Generator.generate(:precompile)
      assert tc.method == "eth_call"
      [%{"to" => to, "data" => data}, "latest"] = tc.params
      assert to =~ ~r/^0x0{38}0[1-9a]$/
      assert data =~ ~r/^0x([0-9a-f]{2})*$/
    end
  end

  test "block_query produces a tag + verbosity boolean" do
    tc = Generator.generate(:block_query)
    assert tc.method == "eth_getBlockByNumber"
    assert [tag, verbose] = tc.params
    assert is_binary(tag)
    assert is_boolean(verbose)
  end
end
