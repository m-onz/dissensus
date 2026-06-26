defmodule Dissensus.MutatorTest do
  use ExUnit.Case, async: true

  alias Dissensus.{Mutator, TestCase}

  test "produces the requested number of neighbours, preserving method" do
    tc = %TestCase{strategy: :precompile, method: "eth_call",
                   params: [%{"to" => "0x05", "data" => "0xdeadbeef"}, "latest"]}
    mutants = Mutator.mutate(tc, 5)
    assert length(mutants) == 5
    assert Enum.all?(mutants, &(&1.method == "eth_call"))
    assert Enum.all?(mutants, &(&1.strategy == :mutant))
    assert Enum.all?(mutants, &is_list(&1.params))
  end

  test "mutation eventually changes the hex payload" do
    tc = %TestCase{method: "eth_call", params: ["0x" <> String.duplicate("ab", 16)]}
    # over many tries, at least one mutant should differ from the original
    changed? = Enum.any?(1..50, fn _ -> Mutator.mutate(tc, 1) |> hd() |> Map.get(:params) != tc.params end)
    assert changed?
  end

  test "handles empty hex without crashing" do
    tc = %TestCase{method: "eth_getBlockByNumber", params: ["0x", false]}
    assert [%TestCase{} | _] = Mutator.mutate(tc, 3)
  end
end
