import Config

# Parse a `name=url,name=url` client spec (shared by :clients and :engine_clients).
# A malformed entry raises with the offending text rather than an opaque
# MatchError, so a typo in the env var is obvious at boot.
parse_clients = fn var, csv ->
  csv
  |> String.split(",", trim: true)
  |> Enum.map(fn pair ->
    case String.split(pair, "=", parts: 2) do
      [name, url] ->
        atom = name |> String.trim() |> String.to_atom()
        %{name: atom, el_type: atom, rpc_url: String.trim(url)}

      _ ->
        raise "#{var}: malformed entry #{inspect(pair)} (expected name=url)"
    end
  end)
end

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
      parse_clients.("DISSENSUS_CLIENTS", csv)
  end

# Majority voting needs 3+ clients; with 2 a divergence is an unbreakable tie
# (majority: nil, both suspect). Make the degraded mode visible instead of
# silent. Quiet in :test, where the 2-client fallback is expected.
if config_env() != :test and length(clients) < 3 do
  IO.puts(
    :stderr,
    "[dissensus] only #{length(clients)} client(s) configured; majority voting needs 3 " <>
      "(a 2-client divergence is an unbreakable tie)."
  )
end

config :dissensus, clients: clients

# Devnet chain id, used when signing transactions. The Kurtosis ethereum-package
# default is 3151908; override with DISSENSUS_CHAIN_ID if you change it.
config :dissensus,
  chain_id: System.get_env("DISSENSUS_CHAIN_ID", "3151908") |> String.to_integer()

# Engine API (authrpc) endpoints — same client names as :clients but the engine
# ports — plus the shared JWT secret. Populated by `scripts/ports.sh`:
#   export DISSENSUS_ENGINE_CLIENTS="geth=http://127.0.0.1:32795,reth=http://127.0.0.1:32800"
#   export DISSENSUS_JWT_SECRET="0xdc49...bca1b"
engine_clients =
  case System.get_env("DISSENSUS_ENGINE_CLIENTS") do
    nil -> []
    csv -> parse_clients.("DISSENSUS_ENGINE_CLIENTS", csv)
  end

config :dissensus, engine_clients: engine_clients

jwt_secret =
  case System.get_env("DISSENSUS_JWT_SECRET") do
    nil -> nil
    hex -> hex |> String.replace_prefix("0x", "") |> Base.decode16!(case: :mixed)
  end

config :dissensus, jwt_secret: jwt_secret
