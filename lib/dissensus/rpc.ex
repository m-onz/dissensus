defmodule Dissensus.RPC do
  @moduledoc """
  Minimal JSON-RPC 2.0 client over HTTP.

  The return type deliberately distinguishes the three outcomes the oracle
  reasons about differently:

    * `{:ok, result}`           — the JSON-RPC `result` payload
    * `{:rpc_error, error}`     — a JSON-RPC `error` object (`%{"code" => , "message" => }`)
    * `{:transport_error, why}` — the request never produced an application-layer
      answer (connection refused, timeout, non-200, malformed body). A transport
      error means *that client could not participate*, which is NOT the same as
      two clients disagreeing — the oracle excludes it rather than counting it
      as divergence.
  """

  alias Dissensus.Client

  @type response ::
          {:ok, term()}
          | {:rpc_error, map()}
          | {:transport_error, term()}

  @spec call(Client.t(), String.t(), list(), keyword()) :: response()
  def call(%Client{} = client, method, params, opts \\ []) do
    timeout = Keyword.get(opts, :timeout, 5_000)
    id = Keyword.get(opts, :id, 1)

    body = %{jsonrpc: "2.0", id: id, method: method, params: params}

    req =
      Req.new(
        url: client.rpc_url,
        json: body,
        receive_timeout: timeout,
        retry: false,
        # Decode JSON ourselves only via Req's default; keep raw on non-JSON.
        decode_json: [keys: :strings]
      )

    case Req.post(req) do
      {:ok, %{status: 200, body: %{"result" => result}}} ->
        {:ok, result}

      {:ok, %{status: 200, body: %{"error" => error}}} ->
        {:rpc_error, error}

      {:ok, %{status: status, body: body}} ->
        {:transport_error, {:http_status, status, body}}

      {:error, reason} ->
        {:transport_error, reason}
    end
  end
end
