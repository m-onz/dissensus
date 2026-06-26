defmodule Dissensus.JWT do
  @moduledoc """
  HS256 JWTs for the Engine API. The execution client's authenticated port
  (`authrpc`) requires every request to carry `Authorization: Bearer <jwt>`,
  where the JWT is signed with the shared `jwtsecret` and carries an `iat` claim
  within ±60s of the server clock.

  No dependency needed — HMAC-SHA256 is `:crypto.mac/4` and base64url is built in.
  """

  @doc "Mint a fresh token signed with `secret` (raw bytes). Extra `claims` are merged in."
  @spec token(binary(), map()) :: String.t()
  def token(secret, claims \\ %{}) when is_binary(secret) do
    header = encode(%{alg: "HS256", typ: "JWT"})
    payload = encode(Map.put_new(claims, :iat, System.system_time(:second)))
    signing_input = header <> "." <> payload
    signing_input <> "." <> b64(:crypto.mac(:hmac, :sha256, secret, signing_input))
  end

  defp encode(map), do: map |> Jason.encode!() |> b64()
  defp b64(bin), do: Base.url_encode64(bin, padding: false)
end
