defmodule Dissensus.Engine do
  @moduledoc """
  JWT-authenticated client for the Engine API (the `authrpc` port), plus a
  differential `compare/3` over it.

  This is the **direct consensus path**: `engine_newPayload*` is how a block's
  validity is decided. Feeding the *same* execution payload to every client and
  comparing their `status` verdict (VALID / INVALID / SYNCING / ACCEPTED) tests
  exactly the question a chain split turns on — "do all clients agree this block
  is valid?" — without going through block production or the public RPC surface.

  `call/4` mirrors `Dissensus.RPC.call/4`'s tagged return so it drops straight
  into `Dissensus.Oracle` as an injected `:rpc_fun`.
  """

  alias Dissensus.{Client, JWT, Oracle}

  @doc "The configured engine endpoints (authrpc URLs)."
  @spec clients() :: [Client.t()]
  def clients do
    :dissensus
    |> Application.get_env(:engine_clients, [])
    |> Enum.map(fn %{name: n, el_type: e, rpc_url: u} -> %Client{name: n, el_type: e, rpc_url: u} end)
  end

  @doc "A single authenticated Engine API call. Same 3-way return as `Dissensus.RPC.call/4`."
  @spec call(Client.t(), String.t(), list(), keyword()) :: Dissensus.RPC.response()
  def call(%Client{} = client, method, params, opts \\ []) do
    timeout = Keyword.get(opts, :timeout, 6_000)
    token = JWT.token(secret())

    req =
      Req.new(
        url: client.rpc_url,
        json: %{jsonrpc: "2.0", id: 1, method: method, params: params},
        headers: [{"authorization", "Bearer " <> token}],
        receive_timeout: timeout,
        retry: false,
        decode_json: [keys: :strings]
      )

    case Req.post(req) do
      {:ok, %{status: 200, body: %{"result" => result}}} -> {:ok, result}
      {:ok, %{status: 200, body: %{"error" => error}}} -> {:rpc_error, error}
      {:ok, %{status: status, body: body}} -> {:transport_error, {:http_status, status, body}}
      {:error, reason} -> {:transport_error, reason}
    end
  end

  @doc """
  Differential compare over the engine endpoints (uses `call/4` as the rpc_fun).

  Validates the JWT secret *before* fanning out, so a missing secret is a clean
  `{:error, :missing_jwt_secret}` in the caller rather than an exit raised inside
  each async Oracle task.
  """
  @spec compare(String.t(), list(), keyword()) :: Oracle.t() | {:error, :missing_jwt_secret}
  def compare(method, params, opts \\ []) do
    case Application.get_env(:dissensus, :jwt_secret) do
      nil -> {:error, :missing_jwt_secret}
      _secret -> Oracle.compare(method, params, Keyword.merge([clients: clients(), rpc_fun: &call/4], opts))
    end
  end

  # By the time a task calls this, compare/3 has already verified the secret is
  # present; the raise is a defensive backstop for direct callers of call/4.
  defp secret do
    Application.get_env(:dissensus, :jwt_secret) ||
      raise "DISSENSUS_JWT_SECRET not set — the Engine API needs the devnet's jwtsecret"
  end
end
