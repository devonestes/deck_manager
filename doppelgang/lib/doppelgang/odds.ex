defmodule Doppelgang.Odds do
  @moduledoc "Chances of drawing: cards drawn without putting them back (hypergeometric)."

  @doc "The chance of at least `k` hits in `draws` cards from `n` of which `hits` are hits."
  def at_least(k, _n, _hits, _draws) when k <= 0, do: 1.0
  def at_least(k, _n, hits, draws) when k > draws or k > hits, do: 0.0

  def at_least(k, n, hits, draws) do
    draws = min(draws, n)

    if k > draws,
      do: 0.0,
      else: Enum.reduce(k..min(draws, hits), 0.0, &(&2 + exactly(&1, n, hits, draws)))
  end

  @doc "The chance of exactly `j` hits."
  def exactly(j, n, hits, draws) do
    if draws - j > n - hits,
      do: 0.0,
      else: choose(hits, j) * choose(n - hits, draws - j) / choose(n, draws)
  end

  defp choose(_n, 0), do: 1.0
  defp choose(n, k), do: Enum.reduce(1..k, 1.0, fn i, acc -> acc * (n - k + i) / i end)
end
