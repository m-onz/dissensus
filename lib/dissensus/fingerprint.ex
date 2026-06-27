defmodule Dissensus.Fingerprint do
  @moduledoc """
  A *behavioral* fingerprint for a divergence — the identity of the bug **class**,
  not the input that happened to trip it.

  Keying the corpus on `{method, params}` (the old scheme) treats every distinct
  input as a distinct finding, so one real bug discovered by a thousand mutated
  inputs looks like a thousand findings. That drowns the signal a researcher
  actually needs: *did this run surface a new class of disagreement, or another
  instance of one I've already seen?*

  The fingerprint abstracts a result down to the **shape** of the disagreement:

    * the method,
    * the multiset of normalized-outcome *shapes* across the groups — concrete
      values are erased (two `eth_getStorageAt` results that disagree on the bytes
      are the same class regardless of *which* bytes), but the *kind* of outcome
      is kept (an ok-value split, an ok-vs-revert split, and a timeout-DoS split
      are three different classes), and
    * the suspect set (geth-is-the-odd-one-out is a different class from
      reth-is-the-odd-one-out).

  Two findings with the same fingerprint are the same class; the corpus keeps one
  representative per class and counts the rest as hits.
  """

  alias Dissensus.Oracle

  @doc "Behavioral class id for a divergence."
  @spec fingerprint(Oracle.t()) :: integer()
  def fingerprint(%Oracle{} = r), do: :erlang.phash2(describe(r))

  @doc "The structured class description the fingerprint hashes (for bundles/triage)."
  @spec describe(Oracle.t()) :: %{method: String.t(), shapes: list(), suspects: [atom()]}
  def describe(%Oracle{} = r) do
    %{
      method: r.method,
      shapes: r.groups |> Map.keys() |> Enum.map(&outcome_shape/1) |> Enum.sort(),
      suspects: Enum.sort(r.suspects)
    }
  end

  # Reduce a normalized outcome to its class-level shape. The *kind* of outcome
  # survives; the concrete value does not.
  defp outcome_shape({:ok, v}), do: {:ok, value_shape(v)}
  # An unrecognised error keeps its message in the normalizer (so it surfaces),
  # but at the class level a novel error is just "some other error".
  defp outcome_shape({:error, {:other, _msg}}), do: {:error, :other}
  defp outcome_shape({:error, class}), do: {:error, class}
  # A 500 is a DoS-ish outcome regardless of the exact status code.
  defp outcome_shape({:no_response, {:http, _status}}), do: {:no_response, :http}
  defp outcome_shape({:no_response, reason}), do: {:no_response, reason}
  defp outcome_shape({:transport, _}), do: :transport
  defp outcome_shape(other), do: other

  # The shape of a successful value: its structure, not its contents.
  defp value_shape(m) when is_map(m), do: {:map, m |> Map.keys() |> Enum.sort()}
  defp value_shape(l) when is_list(l), do: {:list, length(l)}
  defp value_shape(b) when is_binary(b), do: :scalar
  defp value_shape(other), do: other
end
