defmodule Doppelgang.CardStats do
  @moduledoc """
  What drafts and games of an environment have shown of its cards, as numbers for the networks: at which pick a card is
  usually gone, how decks did that drew it, that drew it late, or that had it early in a draft. Collected by every
  training turn (`collect/2`, from `Doppelgang.WholeDeck.practice/4`), old turns fading, and kept beside the environment's
  champion networks. Before there is any, all of it is 0.

  Everything is centred: 0 is what is usual. A card seen little stays near 0.
  """

  @keep 0.7
  @doubt 20.0

  @doc "`%{name => %{taken_at:, strong_taken_at:, drawn:, late:, mattered:}}` at `place` (`{environment, _}`), `%{}` without any."
  def get(nil), do: %{}
  def get({environment, _}), do: get(environment)

  def get(environment) do
    key = {__MODULE__, to_string(environment)}

    case :persistent_term.get(key, nil) do
      nil ->
        file = file(environment)

        stats =
          if File.exists?(file),
            do: file |> File.read!() |> :erlang.binary_to_term() |> numbers(),
            else: %{}

        :persistent_term.put(key, stats)
        stats

      stats ->
        stats
    end
  end

  @doc "Where an environment's counts are kept."
  def file(environment, dir \\ nil),
    do: Path.join(dir || Doppelgang.TrainEnv.dir(environment, :draft), "card_stats.etf")

  @doc """
  The counts of a turn's `pods` (`Doppelgang.WholeDeck.practice/4`) added to `old` (`%{}` at first): for each card
  `[picks, sum of pick numbers, games drawn in, won, games drawn late in, won, drafts taken early in, won share, games lost
  with it, lost with it still in hand]`.
  """
  def collect(old, pods) do
    old = Map.new(old, fn {n, xs} -> {n, Enum.map(xs, &(&1 * @keep))} end)

    picks =
      for p <- pods, s <- p.seats, row <- s.rows do
        early = if row.pick <= 4, do: [1, s.rate], else: [0, 0]
        {row.label, [1, row.pick + 1, 0, 0, 0, 0 | early] ++ [0, 0]}
      end

    drawn =
      for p <- pods,
          g <- p.games,
          {side, names} <- Map.get(g, :drawn, %{}),
          {name, late?, held?} <- names,
          g.won != nil do
        won = if g.won == side, do: 1, else: 0
        late = if late?, do: 1, else: 0
        {name, [0, 0, 1, won, late, late * won, 0, 0, 1 - won, if(held?, do: 1 - won, else: 0)]}
      end

    Enum.reduce(picks ++ drawn, old, fn {name, xs}, acc ->
      Map.update(acc, name, xs, &Enum.zip_with(&1, xs, fn a, b -> a + b end))
    end)
  end

  def save(counts, environment, dir \\ nil) do
    path = file(environment, dir)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, :erlang.term_to_binary(counts, [:compressed]))
    :persistent_term.erase({__MODULE__, to_string(environment)})
    :ok
  end

  def load(environment, dir \\ nil) do
    path = file(environment, dir)
    if File.exists?(path), do: path |> File.read!() |> :erlang.binary_to_term(), else: %{}
  end

  @doc "The counts as centred numbers, those of rare cards drawn towards 0."
  def numbers(counts) when counts == %{}, do: %{}

  def numbers(counts) do
    at = usual(counts, 0, 1)
    won = usual(counts, 2, 3)
    late = usual(counts, 4, 5)
    early = usual(counts, 6, 7)
    stuck = usual(counts, 8, 9)
    # Strong cards: the best quarter of those drawn often enough, by how decks did with them.
    rates = for {name, xs} <- counts, do: {name, centred(xs, 2, 3, won)}

    top =
      rates |> Enum.map(&elem(&1, 1)) |> Enum.sort(:desc) |> Enum.at(div(length(rates), 4), 0.0)

    strong = for {name, r} <- rates, r >= top, r > 0, do: centred(counts[name], 0, 1, at) / 7
    strong_at = if strong == [], do: 0.0, else: Enum.sum(strong) / length(strong)

    Map.new(counts, fn {name, xs} ->
      {name,
       %{
         taken_at: centred(xs, 0, 1, at) / 7,
         strong_taken_at: strong_at,
         drawn: 5 * centred(xs, 2, 3, won),
         late: 5 * centred(xs, 4, 5, late),
         mattered: 5 * centred(xs, 6, 7, early),
         stuck: 5 * centred(xs, 8, 9, stuck)
       }}
    end)
  end

  defp usual(counts, n, sum) do
    {ns, sums} =
      Enum.reduce(counts, {0, 0}, fn {_, xs}, {a, b} ->
        {a + Enum.at(xs, n), b + Enum.at(xs, sum)}
      end)

    if ns > 0, do: sums / ns, else: 0.0
  end

  defp centred(xs, n, sum, usual) do
    n = Enum.at(xs, n)
    if n == 0, do: 0.0, else: (Enum.at(xs, sum) / n - usual) * n / (n + @doubt)
  end
end
