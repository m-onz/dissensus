defmodule Dissensus.TestCase do
  @moduledoc """
  A single generated input: a JSON-RPC `method` + `params`, tagged with the
  strategy that produced it. The `{method, params}` pair fully reproduces the
  case, so it doubles as the corpus key — no separate seed bookkeeping needed.
  """

  @enforce_keys [:method, :params]
  defstruct [:id, :strategy, :method, :params]

  @type t :: %__MODULE__{
          id: integer() | nil,
          strategy: atom() | nil,
          method: String.t(),
          params: list()
        }
end
