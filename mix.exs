defmodule Dissensus.MixProject do
  use Mix.Project

  def project do
    [
      app: :dissensus,
      version: "0.1.0",
      elixir: "~> 1.19",
      start_permanent: Mix.env() == :prod,
      deps: deps()
    ]
  end

  # Run "mix help compile.app" to learn about applications.
  def application do
    [
      extra_applications: [:logger],
      mod: {Dissensus.Application, []}
    ]
  end

  # Run "mix help deps" to learn about dependencies.
  defp deps do
    [
      # Req pulls in Finch (HTTP/2 pooling) + Jason — the RPC transport.
      {:req, "~> 0.5"},
      # Transaction signing surface: keccak-256, secp256k1 (recoverable ECDSA),
      # and RLP. The first two ship precompiled NIFs (rustler_precompiled), so no
      # Rust toolchain is needed; ex_rlp is pure Elixir.
      {:ex_keccak, "~> 0.7"},
      {:ex_secp256k1, "~> 0.7"},
      {:ex_rlp, "~> 0.6"}
    ]
  end
end
