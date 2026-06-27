defmodule Dissensus.CorpusTest do
  use ExUnit.Case, async: false

  alias Dissensus.{Corpus, TestCase}

  test "dedups by fingerprint: first input of a class is :new, repeats are :known" do
    fp = System.unique_integer([:positive])
    tc1 = %TestCase{strategy: :storage, method: "eth_getStorageAt", params: ["a"]}
    tc2 = %TestCase{strategy: :mutant, method: "eth_getStorageAt", params: ["b"]}

    refute Corpus.member?(fp)
    assert Corpus.add(tc1, fp) == :new
    assert Corpus.member?(fp)
    assert Corpus.add(tc2, fp) == :known

    entry = Corpus.entries() |> Enum.find(&(&1.fingerprint == fp))
    assert entry.hits == 2
    # The first input stays the class representative; later inputs only count.
    assert entry.case == tc1
    assert tc1 in Corpus.all()
  end
end
