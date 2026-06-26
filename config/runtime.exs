import Config

# The execution-layer clients the oracle fans out to. Kurtosis assigns the RPC
# ports dynamically, so the canonical way to configure this at runtime is the
# DISSENSUS_CLIENTS env var, populated by `scripts/ports.sh`:
#
#     export DISSENSUS_CLIENTS="geth=http://127.0.0.1:32801,reth=http://127.0.0.1:32815"
#
# Falls back to a conventional local pair so the app boots even with no devnet.
clients =
  case System.get_env("DISSENSUS_CLIENTS") do
    nil ->
      [
        %{name: :geth, el_type: :geth, rpc_url: System.get_env("GETH_RPC", "http://127.0.0.1:8545")},
        %{name: :reth, el_type: :reth, rpc_url: System.get_env("RETH_RPC", "http://127.0.0.1:8546")}
      ]

    csv ->
      csv
      |> String.split(",", trim: true)
      |> Enum.map(fn pair ->
        [name, url] = String.split(pair, "=", parts: 2)
        atom = name |> String.trim() |> String.to_atom()
        %{name: atom, el_type: atom, rpc_url: String.trim(url)}
      end)
  end

config :dissensus, clients: clients

# Devnet chain id, used when signing transactions. The Kurtosis ethereum-package
# default is 3151908; override with DISSENSUS_CHAIN_ID if you change it.
config :dissensus,
  chain_id: System.get_env("DISSENSUS_CHAIN_ID", "3151908") |> String.to_integer()
