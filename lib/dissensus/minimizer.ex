defmodule Dissensus.Minimizer do
  @moduledoc """
  Shrinks a divergence-triggering input to its minimal form while it *still*
  diverges — delta-debugging for differential findings. A minimal repro is worth
  far more at triage time than the random input that happened to trip the bug:
  it isolates which field/byte actually matters.

  `minimize/3` takes the test case, a `diverges?` predicate (run the oracle and
  return a boolean), and applies shrink operations greedily — truncating hex
  data, dropping optional map keys, zeroing fields — keeping any reduction that
  preserves divergence, to a fixpoint.

  Not used for `eth_sendRawTransaction`: any edit invalidates the signature, so
  "shrinking" a signed tx just produces a different (decode-failing) input rather
  than a smaller version of the same bug.
  """

  alias Dissensus.TestCase

  @doc """
  Greedily reduce `tc` while `diverges?.(candidate)` stays true.
  `:passes` caps fixpoint iterations (default 3).
  """
  @spec minimize(TestCase.t(), (TestCase.t() -> boolean()), keyword()) :: TestCase.t()
  def minimize(tc, diverges?, opts \\ [])

  def minimize(%TestCase{method: "eth_sendRawTransaction"} = tc, _diverges?, _opts), do: tc

  def minimize(%TestCase{} = tc, diverges?, opts) do
    passes = Keyword.get(opts, :passes, 3)
    Enum.reduce(1..passes, tc, fn _, current -> one_pass(current, diverges?) end)
  end

  defp one_pass(tc, diverges?) do
    tc
    |> candidates()
    |> Enum.reduce(tc, fn candidate, best ->
      if candidate.params != best.params and diverges?.(candidate), do: candidate, else: best
    end)
  end

  # Generate reduced variants of the test case (one shrink applied each).
  defp candidates(%TestCase{params: params} = tc) do
    params
    |> shrinks()
    |> Enum.map(fn p -> %{tc | params: p, strategy: :minimized} end)
  end

  # Enumerate single-field reductions across the params term.
  defp shrinks(params) when is_list(params) do
    params
    |> Enum.with_index()
    |> Enum.flat_map(fn {elem, i} ->
      Enum.map(reduce_term(elem), fn reduced -> List.replace_at(params, i, reduced) end)
    end)
  end

  # Reductions for a single term.
  defp reduce_term("0x" <> h = hex) when byte_size(h) > 0 do
    reductions =
      [
        # halve the hex payload
        "0x" <> binary_part(h, 0, h |> byte_size() |> div(2)),
        # zero it
        "0x"
      ]

    Enum.uniq(reductions) -- [hex]
  end

  defp reduce_term(map) when is_map(map) do
    # drop each optional key in turn
    Enum.map(Map.keys(map), &Map.delete(map, &1))
  end

  defp reduce_term(_other), do: []
end
