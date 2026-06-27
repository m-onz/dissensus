defmodule Dissensus.FindingsTest do
  use ExUnit.Case, async: false

  alias Dissensus.{Oracle, Client, Findings, TestCase}

  defp clients(names), do: Enum.map(names, &%Client{name: &1, el_type: &1, rpc_url: "http://x"})

  test "record/3 writes a self-contained, replayable finding bundle" do
    fun = fn c, _, _, _ -> if c.name == :a, do: {:ok, "0x1"}, else: {:ok, "0x2"} end
    r = Oracle.compare("eth_getStorageAt", ["0xabc", "0x0", "0x1"], clients: clients([:a, :b]), rpc_fun: fun)
    tc = %TestCase{strategy: :storage, method: r.method, params: r.params}

    dir = Findings.record(r, tc, fingerprint: 12_345, novel: true)
    on_exit(fn -> File.rm_rf!(dir) end)

    assert File.dir?(dir)

    for f <- ~w(README.md case.json divergence.json responses.json clients.json metadata.json replay.exs) do
      assert File.exists?(Path.join(dir, f)), "bundle is missing #{f}"
    end

    case_json = dir |> Path.join("case.json") |> File.read!() |> Jason.decode!()
    assert case_json["method"] == "eth_getStorageAt"
    assert case_json["strategy"] == "storage"
    assert case_json["params"] == ["0xabc", "0x0", "0x1"]

    meta = dir |> Path.join("metadata.json") |> File.read!() |> Jason.decode!()
    assert meta["fingerprint"] == 12_345
    assert meta["novel"] == true

    divergence = dir |> Path.join("divergence.json") |> File.read!() |> Jason.decode!()
    assert divergence["fingerprint"] == 12_345
    assert Enum.sort(divergence["suspects"]) == ["a", "b"]

    # The replay script targets the public-RPC oracle for a non-engine method.
    assert dir |> Path.join("replay.exs") |> File.read!() =~ "Dissensus.Oracle.compare"
  end
end
