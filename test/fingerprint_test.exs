defmodule Dissensus.FingerprintTest do
  use ExUnit.Case, async: true

  alias Dissensus.{Oracle, Client, Fingerprint}

  defp clients(names), do: Enum.map(names, &%Client{name: &1, el_type: &1, rpc_url: "http://x"})
  defp result(method, names, fun), do: Oracle.compare(method, [], clients: clients(names), rpc_fun: fun)

  test "same disagreement shape with different concrete values is the same class" do
    # The whole point: a bug found by many mutated inputs collapses to one class.
    f1 = fn c, _, _, _ -> if c.name == :a, do: {:ok, "0x1"}, else: {:ok, "0x2"} end
    f2 = fn c, _, _, _ -> if c.name == :a, do: {:ok, "0xdead"}, else: {:ok, "0xbeef"} end

    assert Fingerprint.fingerprint(result("eth_getStorageAt", [:a, :b], f1)) ==
             Fingerprint.fingerprint(result("eth_getStorageAt", [:a, :b], f2))
  end

  test "an ok-vs-error split is a different class from an ok-vs-ok split" do
    ok_ok = fn c, _, _, _ -> if c.name == :a, do: {:ok, "0x1"}, else: {:ok, "0x2"} end

    ok_err = fn c, _, _, _ ->
      if c.name == :a, do: {:ok, "0x1"}, else: {:rpc_error, %{"message" => "execution reverted"}}
    end

    assert Fingerprint.fingerprint(result("eth_call", [:a, :b], ok_ok)) !=
             Fingerprint.fingerprint(result("eth_call", [:a, :b], ok_err))
  end

  test "different methods are different classes" do
    fun = fn c, _, _, _ -> if c.name == :a, do: {:ok, "0x1"}, else: {:ok, "0x2"} end

    assert Fingerprint.fingerprint(result("eth_call", [:a, :b], fun)) !=
             Fingerprint.fingerprint(result("eth_getBalance", [:a, :b], fun))
  end

  test "which client is the odd one out distinguishes the class" do
    odd_a = fn c, _, _, _ -> if c.name == :a, do: {:ok, "0x2"}, else: {:ok, "0x1"} end
    odd_b = fn c, _, _, _ -> if c.name == :b, do: {:ok, "0x2"}, else: {:ok, "0x1"} end

    assert Fingerprint.fingerprint(result("eth_getBalance", [:a, :b, :c], odd_a)) !=
             Fingerprint.fingerprint(result("eth_getBalance", [:a, :b, :c], odd_b))
  end

  test "a timeout-DoS split is its own class, distinct from a value disagreement" do
    dos = fn c, _, _, _ ->
      if c.name == :a, do: {:transport_error, %Req.TransportError{reason: :timeout}}, else: {:ok, "0x1"}
    end

    value = fn c, _, _, _ -> if c.name == :a, do: {:ok, "0x9"}, else: {:ok, "0x1"} end

    assert Fingerprint.fingerprint(result("eth_call", [:a, :b], dos)) !=
             Fingerprint.fingerprint(result("eth_call", [:a, :b], value))
  end
end
