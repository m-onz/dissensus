defmodule Dissensus.Client do
  @moduledoc """
  An execution-layer client the oracle can talk to over JSON-RPC.

  The set of clients is configured (see `config/runtime.exs`) rather than
  hard-coded, because Kurtosis assigns RPC ports dynamically on each boot.
  """

  @enforce_keys [:name, :el_type, :rpc_url]
  defstruct [:name, :el_type, :rpc_url]

  @type t :: %__MODULE__{
          name: atom(),
          el_type: atom(),
          rpc_url: String.t()
        }

  @doc "All configured clients, as structs."
  @spec all() :: [t()]
  def all do
    :dissensus
    |> Application.get_env(:clients, [])
    |> Enum.map(&from_config/1)
  end

  defp from_config(%__MODULE__{} = c), do: c

  defp from_config(%{name: name, el_type: el, rpc_url: url}),
    do: %__MODULE__{name: name, el_type: el, rpc_url: url}
end
