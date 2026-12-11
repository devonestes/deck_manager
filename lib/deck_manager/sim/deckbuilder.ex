defmodule DeckManager.Sim.Deckbuilder do
  @moduledoc """
  Turns a drafted pool into a 40-card deck, in whatever colors the pool and its
  mana support: mono, two colors, a splash, or a five-color pile.

  Every color combination (1–5 colors) is tried. For each, the builder picks
  the best 23 playables (at least 13 creatures where possible), adds the pool's
  fixing lands for those colors, and spends basics wherever they make the most
  cards castable. A build's score is

      Σ card value × castability − a flat cost per color beyond two

  Castability follows Frank Karsten's numbers for 40-card decks: casting a
  one-mana card on curve wants ~9 sources of its color, a four-drop ~6, and
  each extra pip of the same color ~3 more. A card's value scales from 20%
  (no sources) to 100% (enough), so splashing a cheap card is expensive and
  splashing a late-game bomb off three or four sources is cheap — as in real
  Magic. Spells are re-chosen against castability, so a splash only happens
  when the cards it adds are worth what the mana costs. Nonland fixers (ramp
  that fetches basics, Treasure makers) count half a source.
  """

  alias DeckManager.Sim.Cube

  @colors ~w(W U B R G)
  @basics %{"W" => "Plains", "U" => "Island", "B" => "Swamp", "R" => "Mountain", "G" => "Forest"}
  @spells 23
  @min_creatures 13

  # How many nonbasic fixing lands to play, by number of colors.
  @max_fixing_lands %{1 => 0, 2 => 3, 3 => 6, 4 => 7, 5 => 8}

  # Flat inconsistency cost of colors beyond two (tapped lands, awkward
  # draws), in rating units.
  @color_cost %{1 => 0.0, 2 => 0.0, 3 => 1.0, 4 => 2.5, 5 => 4.5}

  @doc """
  Build a deck from `pool`. Returns
  `%{colors: [..], spells: [card], lands: [card], basics: %{"Island" => n}}`.
  """
  def build(pool, values) do
    {spells_pool, lands_pool} = Enum.split_with(pool, &(not Cube.land?(&1)))

    1..5
    |> Enum.flat_map(&combinations(@colors, &1))
    |> Enum.map(&candidate(&1, spells_pool, lands_pool, values))
    |> Enum.max_by(& &1.score)
    |> Map.drop([:score, :sources])
  end

  defp combinations(_, 0), do: [[]]
  defp combinations([], _), do: []

  defp combinations([h | t], k),
    do: Enum.map(combinations(t, k - 1), &[h | &1]) ++ combinations(t, k)

  # Choose spells by raw value, build the mana, then re-choose by castable
  # value a couple of times so spells and mana settle on each other.
  defp candidate(colors, spells_pool, lands_pool, values) do
    playable = Enum.filter(spells_pool, fn c -> Enum.all?(c.colors, &(&1 in colors)) end)
    first = mana(choose_spells(playable, values), colors, lands_pool, values)

    Enum.reduce(1..2, first, fn _, build ->
      castable = Map.new(playable, &{&1.name, castable_value(&1, build.sources, values)})
      mana(choose_spells(playable, castable), colors, lands_pool, values)
    end)
  end

  defp mana(spells, colors, lands_pool, values) do
    # Judge (and label) the colors the spells actually use, so {U,B,R} that
    # only plays blue and black cards is a two-color deck.
    used = Enum.filter(colors, fn c -> Enum.any?(spells, &(c in &1.colors)) end)
    used = if used == [], do: colors, else: used

    lands = fixing_lands(lands_pool, used, values)
    fixed = fixed_sources(spells, lands, used)
    basics = allocate_basics(40 - length(spells) - length(lands), spells, fixed, values)
    sources = Map.new(used, fn c -> {c, fixed[c] + basics[c]} end)
    value = spells |> Enum.map(&castable_value(&1, sources, values)) |> Enum.sum()

    %{
      colors: used,
      spells: spells,
      lands: lands,
      sources: sources,
      basics:
        basics
        |> Enum.reject(fn {_, n} -> n == 0 end)
        |> Map.new(fn {c, n} -> {@basics[c], n} end),
      score: value - @color_cost[length(used)]
    }
  end

  # Lands covering at least two of the deck's colors (or any color, once the
  # deck is three or more), most colors covered first.
  defp fixing_lands(lands, used, values) do
    lands
    |> Enum.map(fn land -> {land, Enum.count(Cube.fixing(land), &(&1 in used))} end)
    |> Enum.filter(fn {land, overlap} ->
      overlap >= 2 and (length(used) >= 3 or length(Cube.fixing(land)) < 5)
    end)
    |> Enum.sort_by(fn {land, overlap} -> {overlap, Map.get(values, land.name, 0.0)} end, :desc)
    |> Enum.take(@max_fixing_lands[length(used)])
    |> Enum.map(&elem(&1, 0))
  end

  defp fixed_sources(spells, lands, used) do
    land_sources = Enum.flat_map(lands, fn l -> Enum.filter(Cube.fixing(l), &(&1 in used)) end)
    spell_sources = Enum.flat_map(spells, fn s -> Enum.filter(Cube.fixing(s), &(&1 in used)) end)

    Map.new(used, fn c ->
      {c, Enum.count(land_sources, &(&1 == c)) + 0.5 * Enum.count(spell_sources, &(&1 == c))}
    end)
  end

  @doc """
  Spend `count` basics one at a time, each on the color that adds the most
  castable value (ties: the color with more mana symbols).
  """
  def allocate_basics(count, spells, fixed, values) do
    colors = Map.keys(fixed)
    weight = Map.new(colors, fn c -> {c, Enum.count(spells, &(c in &1.colors))} end)

    Enum.reduce(1..count//1, Map.new(colors, &{&1, 0}), fn _, basics ->
      total = fn basics ->
        sources = Map.new(colors, &{&1, fixed[&1] + basics[&1]})
        spells |> Enum.map(&castable_value(&1, sources, values)) |> Enum.sum()
      end

      color =
        Enum.max_by(colors, fn c ->
          {Float.round(total.(Map.update!(basics, c, &(&1 + 1))) * 1.0, 6), weight[c]}
        end)

      Map.update!(basics, color, &(&1 + 1))
    end)
  end

  @doc "A card's value scaled by how castable it is with `sources` (`%{color => n}`)."
  def castable_value(card, sources, values) do
    Map.get(values, card.name, 0.0) * (0.2 + 0.8 * castability(card, sources))
  end

  @doc """
  0.0–1.0: how well `sources` cover the card's colored pips, by Karsten's
  sources-needed-for-on-curve figures (40 cards). Hybrid pips use whichever of
  their colors has more sources.
  """
  def castability(card, sources) do
    cmc = trunc(card.cmc || 0)

    card.mana_cost
    |> symbols()
    |> Enum.map(fn options -> Enum.max_by(options, &Map.get(sources, &1, 0)) end)
    |> Enum.frequencies()
    |> Enum.map(fn {color, pips} ->
      needed = max(9 - max(cmc - 1, 0), 5) + 3 * (pips - 1)
      min(Map.get(sources, color, 0) / needed, 1.0)
    end)
    |> Enum.reduce(1.0, &(&1 * &2))
  end

  # The colored symbols of a mana cost, each as the colors that can pay it:
  # "{1}{U}{G/W}" -> [["U"], ["G", "W"]]. Generic symbols drop out; Phyrexian
  # ones count as their color (a conservative bot that pays mana, not life).
  defp symbols(nil), do: []

  defp symbols(cost) do
    cost
    |> String.split(" // ")
    |> hd()
    |> then(&Regex.scan(~r/\{([^}]+)\}/, &1, capture: :all_but_first))
    |> Enum.map(fn [symbol] -> symbol |> String.split("/") |> Enum.filter(&(&1 in @colors)) end)
    |> Enum.reject(&(&1 == []))
  end

  # Best 23 by value, then swap the weakest non-creatures for the best unused
  # creatures until the deck has enough bodies to block and attack with.
  defp choose_spells(playable, values) do
    sorted = Enum.sort_by(playable, &Map.get(values, &1.name, 0.0), :desc)
    {chosen, rest} = Enum.split(sorted, @spells)
    spare_creatures = Enum.filter(rest, &Cube.creature?/1)
    short = @min_creatures - Enum.count(chosen, &Cube.creature?/1)
    swaps = min(max(short, 0), length(spare_creatures))

    if swaps == 0 do
      chosen
    else
      drop =
        chosen
        |> Enum.reject(&Cube.creature?/1)
        |> Enum.sort_by(&Map.get(values, &1.name, 0.0))
        |> Enum.take(swaps)

      (chosen -- drop) ++ Enum.take(spare_creatures, swaps)
    end
  end

  @doc "Total cards in a built deck (should be 40)."
  def size(%{spells: s, lands: l, basics: b}), do: length(s) + length(l) + Enum.sum(Map.values(b))
end
