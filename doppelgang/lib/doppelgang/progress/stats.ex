defmodule Doppelgang.Progress.Stats do
  @moduledoc """
  The numbers behind the progress tables (`Doppelgang.Progress`): a win rate with a 95%
  interval, and the rule for calling a difference significant.

  A cell is built from clusters, `{points, games}` (a win is 1 point, a draw half), one per
  pod (or per deck for the games of one deck): the games of a pod share its drafts, so they
  are not independent. The standard error is the larger of the cluster (ratio estimator)
  error and the binomial error of an Agresti-Coull adjusted rate, so a cell with few clusters
  or a rate near 0 or 1 is not given a falsely narrow interval.

  A difference between two cells is significant when it exceeds 1.96 times the combined
  standard error and both cells have at least `@min_games` games; a cell against a fixed
  reference (such as 50%) is a cell with `se: 0.0`.
  """

  @z 1.96
  @min_games 10

  @doc "The cell of `clusters` (`[{points, games}]`): `%{p, se, lo, hi, n, k}`, or nil without games."
  def cell(clusters) do
    clusters = Enum.filter(clusters, fn {_, g} -> g > 0 end)
    n = clusters |> Enum.map(&elem(&1, 1)) |> Enum.sum()

    if n == 0 do
      nil
    else
      points = clusters |> Enum.map(&elem(&1, 0)) |> Enum.sum()
      p = points / n
      k = length(clusters)

      cluster_se =
        if k >= 2 do
          ss = Enum.sum(for {w, g} <- clusters, do: :math.pow(w - p * g, 2))
          :math.sqrt(ss * k / (k - 1)) / n
        else
          0.0
        end

      adj = (points + 2) / (n + 4)
      binomial_se = :math.sqrt(adj * (1 - adj) / (n + 4))
      se = max(cluster_se, binomial_se)
      %{p: p, se: se, lo: max(p - @z * se, 0.0), hi: min(p + @z * se, 1.0), n: n, k: k}
    end
  end

  @doc "A fixed reference value (no sampling error), such as the 50% of a match against itself."
  def fixed(p), do: %{p: p, se: 0.0, lo: p, hi: p, n: nil, k: 0}

  @doc "Whether cells `a` and `b` differ significantly (95%); false when either is missing or has too few games."
  def differs?(nil, _), do: false
  def differs?(_, nil), do: false

  def differs?(a, b) do
    enough?(a) and enough?(b) and
      abs(a.p - b.p) > @z * :math.sqrt(a.se * a.se + b.se * b.se)
  end

  defp enough?(%{n: nil}), do: true
  defp enough?(%{n: n}), do: n >= @min_games

  @doc "Whether the cell's interval excludes 50%."
  def off_even?(cell), do: differs?(cell, fixed(0.5))

  @doc "`+` or `-` for the direction of `a` relative to `b`."
  def sign(a, b), do: if(a.p >= b.p, do: :up, else: :down)

  @doc "A cell as `52.1% [48.0, 56.2] n=380`."
  def format(nil), do: "-"

  def format(%{n: nil, p: p}), do: "#{pct(p)} (reference)"

  def format(c),
    do: "#{pct(c.p)} [#{Float.round(c.lo * 100, 1)}, #{Float.round(c.hi * 100, 1)}] n=#{c.n}"

  @doc "A fraction as a percentage with one decimal."
  def pct(p), do: "#{Float.round(p * 100, 1)}%"
end
