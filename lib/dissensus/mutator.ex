defmodule Dissensus.Mutator do
  @moduledoc """
  Turns the random generator into something closer to a fuzzer by exploiting
  *locality*: divergences cluster, so when one input diverges, the inputs *near*
  it are unusually likely to diverge too. `mutate/2` produces neighbours of a
  test case by perturbing the hex-string leaves of its params (byte flips,
  grow/shrink by a byte, zero, max), leaving the method and structure intact.

  This is the corpus-feedback loop the original generator lacked: a find seeds
  the next round of inputs instead of every input being independent noise.
  """

  alias Dissensus.TestCase

  @doc "Produce `n` mutated neighbours of `tc` (tagged strategy `:mutant`)."
  @spec mutate(TestCase.t(), pos_integer()) :: [TestCase.t()]
  def mutate(%TestCase{} = tc, n \\ 4) do
    for _ <- 1..n do
      %TestCase{
        id: System.unique_integer([:positive, :monotonic]),
        strategy: :mutant,
        method: tc.method,
        params: mutate_term(tc.params)
      }
    end
  end

  # Walk the term, mutating each hex leaf with low probability so usually only
  # one or two fields change per neighbour (large simultaneous changes destroy
  # the structure that made the parent interesting).
  defp mutate_term(list) when is_list(list), do: Enum.map(list, &mutate_term/1)
  defp mutate_term(map) when is_map(map), do: Map.new(map, fn {k, v} -> {k, mutate_term(v)} end)

  defp mutate_term("0x" <> _ = hex) do
    if :rand.uniform() < 0.34, do: mutate_hex(hex), else: hex
  end

  defp mutate_term(other), do: other

  defp mutate_hex("0x" <> h) do
    bytes = decode(h)

    mutated =
      case Enum.random([:flip, :grow, :shrink, :zero, :max]) do
        :flip -> flip_byte(bytes)
        :grow -> bytes <> :rand.bytes(1)
        :shrink -> if byte_size(bytes) > 0, do: binary_part(bytes, 0, byte_size(bytes) - 1), else: bytes
        :zero -> <<0::size(byte_size(bytes) * 8)>>
        :max -> <<-1::size(max(byte_size(bytes), 1) * 8)>>
      end

    "0x" <> Base.encode16(mutated, case: :lower)
  end

  defp flip_byte(<<>>), do: :rand.bytes(1)

  defp flip_byte(bytes) do
    i = :rand.uniform(byte_size(bytes)) - 1
    bit = Bitwise.bsl(1, :rand.uniform(8) - 1)
    <<pre::binary-size(i), b, post::binary>> = bytes
    <<pre::binary, Bitwise.bxor(b, bit)::8, post::binary>>
  end

  defp decode(h) do
    case Base.decode16(h, case: :mixed) do
      {:ok, b} -> b
      # odd-length / non-hex (e.g. an empty "0x"): nothing to flip.
      :error -> <<>>
    end
  end
end
