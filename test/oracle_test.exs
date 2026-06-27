defmodule Dissensus.OracleTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Dissensus.{Oracle, Client}

  defp clients(names), do: Enum.map(names, &%Client{name: &1, el_type: &1, rpc_url: "http://x"})

  test "agreement is not divergence" do
    fun = fn _c, _m, _p, _o -> {:ok, "0x10"} end
    r = Oracle.compare("eth_blockNumber", [], clients: clients([:a, :b, :c]), rpc_fun: fun)
    refute r.divergent?
    assert map_size(r.groups) == 1
    assert Enum.sort(r.participated) == [:a, :b, :c]
  end

  test "different results are a divergence, grouped by value" do
    fun = fn c, _m, _p, _o -> if c.name == :a, do: {:ok, "0x1"}, else: {:ok, "0x2"} end
    r = Oracle.compare("eth_call", [], clients: clients([:a, :b, :c]), rpc_fun: fun)
    assert r.divergent?
    assert map_size(r.groups) == 2
    assert r.groups[{:ok, "0x1"}] == [:a]
    assert Enum.sort(r.groups[{:ok, "0x2"}]) == [:b, :c]
  end

  test "transport failures are excluded, not counted as divergence" do
    fun = fn c, _m, _p, _o ->
      if c.name == :down, do: {:transport_error, :econnrefused}, else: {:ok, "0x1"}
    end

    r = Oracle.compare("eth_call", [], clients: clients([:up, :down]), rpc_fun: fun)
    refute r.divergent?
    assert r.excluded == [:down]
    assert r.participated == [:up]
  end

  test "revert vs success is a real divergence" do
    fun = fn c, _m, _p, _o ->
      if c.name == :a, do: {:ok, "0x"}, else: {:rpc_error, %{"message" => "execution reverted"}}
    end

    r = Oracle.compare("eth_call", [], clients: clients([:a, :b]), rpc_fun: fun)
    assert r.divergent?
  end

  test "casing-only differences are NOT divergence (normalizer earns its keep)" do
    fun = fn c, _m, _p, _o -> if c.name == :a, do: {:ok, "0xABCD"}, else: {:ok, "0xabcd"} end
    r = Oracle.compare("eth_call", [], clients: clients([:a, :b]), rpc_fun: fun)
    refute r.divergent?
  end

  test "3 clients, 2 agree: majority wins, the odd one out is the suspect" do
    fun = fn c, _m, _p, _o -> if c.name == :odd, do: {:ok, "0x2"}, else: {:ok, "0x1"} end
    r = Oracle.compare("eth_getBalance", [], clients: clients([:a, :b, :odd]), rpc_fun: fun)
    assert r.divergent?
    assert Enum.sort(r.majority) == [:a, :b]
    assert r.suspects == [:odd]
  end

  test "2 clients diverging is an unbreakable tie: no majority, both suspect" do
    fun = fn c, _m, _p, _o -> if c.name == :a, do: {:ok, "0x1"}, else: {:ok, "0x2"} end
    r = Oracle.compare("eth_getBalance", [], clients: clients([:a, :b]), rpc_fun: fun)
    assert r.divergent?
    assert r.majority == nil
    assert Enum.sort(r.suspects) == [:a, :b]
  end

  test "agreement has no suspects" do
    fun = fn _c, _m, _p, _o -> {:ok, "0x1"} end
    r = Oracle.compare("eth_getBalance", [], clients: clients([:a, :b, :c]), rpc_fun: fun)
    assert r.majority == nil
    assert r.suspects == []
  end

  test "a node that is DOWN is excluded, not a divergence" do
    fun = fn c, _m, _p, _o ->
      if c.name == :down, do: {:transport_error, %Req.TransportError{reason: :econnrefused}}, else: {:ok, "0x1"}
    end

    r = Oracle.compare("eth_getBalance", [], clients: clients([:up1, :up2, :down]), rpc_fun: fun)
    refute r.divergent?
    assert r.excluded == [:down]
    assert Enum.sort(r.participated) == [:up1, :up2]
  end

  test "a node that TIMES OUT on an input peers answer is a DoS divergence" do
    fun = fn c, _m, _p, _o ->
      if c.name == :hang, do: {:transport_error, %Req.TransportError{reason: :timeout}}, else: {:ok, "0x1"}
    end

    r = Oracle.compare("eth_call", [], clients: clients([:a, :b, :hang]), rpc_fun: fun)
    assert r.divergent?
    assert r.suspects == [:hang]
    assert r.normalized[:hang] == {:no_response, :timeout}
  end

  test "a node returning a 5xx on an input peers handle is a divergence" do
    fun = fn c, _m, _p, _o ->
      if c.name == :err, do: {:transport_error, {:http_status, 500, "boom"}}, else: {:ok, "0x1"}
    end

    r = Oracle.compare("eth_call", [], clients: clients([:a, :b, :err]), rpc_fun: fun)
    assert r.divergent?
    assert r.suspects == [:err]
    assert r.normalized[:err] == {:no_response, {:http, 500}}
  end

  test "an rpc_fun that crashes on an input is excluded, not a divergence" do
    # A raised rpc_fun is a harness/transport fault, not a client verdict — it
    # must not be manufactured into a {:no_response, :timeout} DoS divergence.
    fun = fn c, _m, _p, _o ->
      if c.name == :boom, do: raise("kaboom"), else: {:ok, "0x1"}
    end

    # The crashing task logs an expected error report; capture it to keep output clean.
    {r, _log} =
      with_log(fn ->
        Oracle.compare("eth_call", [], clients: clients([:a, :b, :boom]), rpc_fun: fun)
      end)

    refute r.divergent?
    assert r.excluded == [:boom]
    assert Enum.sort(r.participated) == [:a, :b]
    refute Map.has_key?(r.normalized, :boom)
  end

  test "a genuine task timeout (slow input) still counts as a DoS divergence" do
    # Distinct from a crash: the task is killed by the batch deadline while peers
    # answer — that IS a participating no-response outcome.
    fun = fn c, _m, _p, _o ->
      if c.name == :slow, do: Process.sleep(:infinity), else: {:ok, "0x1"}
    end

    r = Oracle.compare("eth_call", [], clients: clients([:a, :b, :slow]), rpc_fun: fun, timeout: 1_000)
    assert r.divergent?
    assert r.suspects == [:slow]
    assert r.normalized[:slow] == {:no_response, :timeout}
  end

  test "too-small caller timeout is floored, not passed through as a non-positive rpc timeout" do
    # Regression: timeout: 100 would otherwise yield a per-client timeout of -400.
    parent = self()

    fun = fn _c, _m, _p, opts ->
      send(parent, {:rpc_timeout, Keyword.get(opts, :timeout)})
      {:ok, "0x1"}
    end

    Oracle.compare("eth_call", [], clients: clients([:a]), rpc_fun: fun, timeout: 100)
    assert_receive {:rpc_timeout, t}
    assert t > 0
  end

  test "all clients timing out together is agreement, not divergence" do
    fun = fn _c, _m, _p, _o -> {:transport_error, %Req.TransportError{reason: :timeout}} end
    r = Oracle.compare("debug_traceCall", [], clients: clients([:a, :b]), rpc_fun: fun)
    refute r.divergent?
  end

  test "latencies are captured per client" do
    fun = fn _c, _m, _p, _o -> {:ok, "0x1"} end
    r = Oracle.compare("eth_call", [], clients: clients([:a, :b]), rpc_fun: fun)
    assert Map.keys(r.latencies) |> Enum.sort() == [:a, :b]
    assert Enum.all?(Map.values(r.latencies), &is_integer/1)
  end
end
