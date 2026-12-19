defmodule Doppelgang.SeventeenLands.Compare do
  @moduledoc """
  Compares what `Doppelgang.Archetypes` finds in a card list with what top players' decks
  (`Doppelgang.SeventeenLands.Types`) show, per colour pair: the pair's top themes, and the
  ranking of its cards (the finder's fit against the share of the pair's top decks that play
  the card, as a Spearman rank correlation).

  Data from 17lands.com, CC BY 4.0.
  """

  alias Doppelgang.Archetypes

  @doc """
  Per pair (`"UB"`): `%{theme_top?, theme_overlap, rho_all, rho_fit, top_overlap, finder_only,
  data_only, finder_themes, data_themes}`. `result` is `Types.analyse/3`'s, `finder` is
  `Archetypes.analyse/1`'s on the cards.
  """
  def compare(result, finder) do
    themes = Archetypes.themes()

    for {a, b} = pair <- Archetypes.pairs(), into: %{} do
      key = "#{a}#{b}"
      types = Enum.filter(result.types, &(&1.pair == key))
      incl = pair_inclusion(types)
      %{themes: ft, fits: fits} = finder[pair]
      fit = Map.new(fits, fn {name, f, _, _, _} -> {name, f} end)

      finder_themes = ft |> Enum.map(&elem(&1, 0)) |> Enum.take(4)

      data_themes =
        result.pairs[key].themes
        |> Enum.map(&elem(&1, 0))
        |> Enum.filter(&(&1 in themes))
        |> Enum.take(4)

      names = Enum.uniq(Map.keys(fit) ++ Map.keys(incl))
      names = Enum.filter(names, &(Map.has_key?(fit, &1) or Map.has_key?(incl, &1)))
      all = Enum.map(names, &{Map.get(fit, &1, 0.0), Map.get(incl, &1, 0.0)})
      both = for n <- names, Map.has_key?(fit, n), do: {fit[n], Map.get(incl, n, 0.0)}

      top = fn map -> map |> Enum.sort_by(fn {n, v} -> {-v, n} end) |> Enum.map(&elem(&1, 0)) end
      f_top = top.(fit)
      d_top = top.(incl)
      f20 = Enum.take(f_top, 20)
      d20 = Enum.take(d_top, 20)

      {key,
       %{
         finder_themes: finder_themes,
         data_themes: data_themes,
         theme_top?: hd(finder_themes) in data_themes,
         theme_overlap: length(finder_themes -- finder_themes -- data_themes),
         rho_all: spearman(all),
         rho_fit: spearman(both),
         top_overlap: length(f20 -- f20 -- d20),
         finder_only: Enum.take(f20 -- Enum.take(d_top, 40), 6),
         data_only: Enum.take(Enum.take(d_top, 20) -- Enum.take(f_top, 40), 6)
       }}
    end
  end

  # The share of the pair's top decks with each card, over all its types.
  defp pair_inclusion(types) do
    total = types |> Enum.map(& &1.decks) |> Enum.sum() |> max(1)

    for t <- types, c <- t.cards, reduce: %{} do
      acc -> Map.update(acc, c.name, c.incl * t.decks / total, &(&1 + c.incl * t.decks / total))
    end
  end

  @doc "Spearman's rank correlation of `[{x, y}]` (average ranks for ties); nil if undefined."
  def spearman(pairs) when length(pairs) < 3, do: nil

  def spearman(pairs) do
    rx = ranks(Enum.map(pairs, &elem(&1, 0)))
    ry = ranks(Enum.map(pairs, &elem(&1, 1)))
    n = length(pairs)
    mx = Enum.sum(rx) / n
    my = Enum.sum(ry) / n
    cov = Enum.zip_with(rx, ry, &((&1 - mx) * (&2 - my))) |> Enum.sum()
    vx = rx |> Enum.map(&((&1 - mx) ** 2)) |> Enum.sum()
    vy = ry |> Enum.map(&((&1 - my) ** 2)) |> Enum.sum()
    if vx == 0 or vy == 0, do: nil, else: Float.round(cov / :math.sqrt(vx * vy), 3)
  end

  defp ranks(values) do
    sorted = values |> Enum.with_index() |> Enum.sort_by(&elem(&1, 0))

    ranked =
      sorted
      |> Enum.with_index(1)
      |> Enum.chunk_by(fn {{v, _}, _} -> v end)
      |> Enum.flat_map(fn group ->
        avg = group |> Enum.map(&elem(&1, 1)) |> Enum.sum() |> Kernel./(length(group))
        for {{_, i}, _} <- group, do: {i, avg}
      end)

    ranked |> Enum.sort() |> Enum.map(&elem(&1, 1))
  end

  @doc "The comparison as text, a block per pair."
  def format(comparison) do
    for {pair, c} <- Enum.sort(comparison) do
      """
      == #{pair}: top theme #{if c.theme_top?, do: "match", else: "differs"}, top-4 overlap #{c.theme_overlap}/4, rho all #{c.rho_all}, rho within finder's cards #{c.rho_fit}, top-20 overlap #{c.top_overlap}
      finder themes: #{Enum.join(c.finder_themes, ", ")}; data themes: #{Enum.join(c.data_themes, ", ")}
      finder top, not in data top 40: #{Enum.join(c.finder_only, "; ")}
      data top, not in finder top 40: #{Enum.join(c.data_only, "; ")}
      """
    end
    |> Enum.join("\n")
  end
end
