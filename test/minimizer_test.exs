defmodule Dissensus.MinimizerTest do
  use ExUnit.Case, async: true

  alias Dissensus.{Minimizer, TestCase}

  test "shrinks a hex payload when divergence always holds" do
    tc = %TestCase{method: "eth_call", params: ["0x" <> String.duplicate("ab", 64)]}
    # predicate: always diverges -> minimizer should shrink to the smallest form
    min = Minimizer.minimize(tc, fn _ -> true end)
    [payload] = min.params
    assert byte_size(payload) < byte_size(hd(tc.params))
  end

  test "keeps the input if no reduction preserves divergence" do
    tc = %TestCase{method: "eth_call", params: ["0xabcd"]}
    # predicate: only the exact original diverges
    min = Minimizer.minimize(tc, fn t -> t.params == ["0xabcd"] end)
    assert min.params == ["0xabcd"]
  end

  test "drops optional map keys when divergence survives" do
    tc = %TestCase{method: "eth_getLogs", params: [%{"fromBlock" => "0x0", "address" => "0xabcd"}]}
    min = Minimizer.minimize(tc, fn _ -> true end)
    [filter] = min.params
    assert map_size(filter) < 2
  end

  test "never touches eth_sendRawTransaction (signature would break)" do
    tc = %TestCase{method: "eth_sendRawTransaction", params: ["0x02abcdef"]}
    assert Minimizer.minimize(tc, fn _ -> true end) == tc
  end
end
