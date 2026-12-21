defmodule Doppelgang.Deckbuilder do
  @moduledoc """
  Turns a drafted pool into a 40-card deck, in whatever colours the pool and
  its mana support: mono, two colours, a splash, or a five-colour pile.

  Every colour combination (1–5 colours) is tried. For each, the builder
  picks the best 23 playables (at least 13 creatures where possible), adds
  the pool's fixing lands for those colours, and spends basics wherever they
  make the most cards castable. A build's score is

      Σ card value × castability − a flat cost per colour beyond two

  Castability follows Frank Karsten's numbers for 40-card decks: casting a
  one-mana card on curve wants ~9 sources of its colour, a four-drop ~6, and
  each extra pip of the same colour ~3 more. A card's value scales from 20%
  (no sources) to 100% (enough), so splashing a cheap card is expensive and
  splashing a late-game bomb off three or four sources is cheap, as in real
  Magic. Spells are re-chosen against castability, so a splash only happens
  when the cards it adds are worth what the mana costs. Nonland fixers (ramp
  that fetches basics, Treasure makers) count half a source.
  """

  alias Doppelgang.{Card, Cube, Fit, SynergyModel}

  @colours [:W, :U, :B, :R, :G]
  @basics %{W: "Plains", U: "Island", B: "Swamp", R: "Mountain", G: "Forest"}
  @spells 23
  @min_creatures 13

  # How many nonbasic fixing lands to play, by number of colours.
  @max_fixing_lands %{1 => 0, 2 => 3, 3 => 6, 4 => 7, 5 => 8}

  # Flat inconsistency cost of colours beyond two (tapped lands, awkward draws), in
  # rating units.
  @colour_cost %{1 => 0.0, 2 => 0.0, 3 => 1.0, 4 => 2.5, 5 => 4.5}

  @doc """
  Builds a deck from `pool` (`Doppelgang.Card`s). Returns `%{colours: [..],
  spells: [card], lands: [card], basics: %{"Island" => n}}`; `decklist/1`
  gives its card names.

  With `synergy:` (`%{vectors: %{name => vector}, scale: float}`, as
  `Doppelgang.Draft.run/2` takes it) spells are chosen one at a time, each the
  best by its value plus its synergy with those already chosen, and a deck's
  synergy (over each pair of its spells) counts towards its colours' score.

  With `deck_values:` (`%{kind => %{name => points}}`, from
  `Doppelgang.CardModel.deck_values/3`) a build of one colour or two is
  chosen and scored with the values corrected for its kind (the colour or the
  pair); builds of three colours or more use the plain `values`, their two main
  colours being known only once they are built.

  Tunable by the build loop (`Doppelgang.BuildLoop`): `spells:` (23), `min_creatures:` (13),
  `colour_cost:` (a multiplier on the cost of colours beyond two, 1.0) and `card_bonus:`
  (`%{name => points}` added to the card values) and `max_colours:` (5: the most colours a deck may use).
  """
  def build(pool, values, opts \\ []) do
    case opts[:archetype_model] do
      nil -> build_plain(pool, values, opts)
      model -> Doppelgang.BuildModel.build(model, pool, values, opts)
    end
  end

  defp build_plain(pool, values, opts) do
    cfg = %{
      spells: Keyword.get(opts, :spells, @spells),
      min_creatures: Keyword.get(opts, :min_creatures, @min_creatures),
      colour_scale: Keyword.get(opts, :colour_cost, 1.0)
    }

    max_colours = min(max(Keyword.get(opts, :max_colours) || 5, 1), 5)

    values =
      Enum.reduce(Keyword.get(opts, :card_bonus, %{}), values, fn {name, points}, acc ->
        Map.update(acc, name, points, &(&1 + points))
      end)

    synergy = opts[:synergy]
    deck_values = opts[:deck_values]
    {spells_pool, lands_pool} = Enum.split_with(pool, &(not Cube.land?(&1)))

    1..max_colours
    |> Enum.flat_map(&combinations(@colours, &1))
    |> Enum.map(
      &candidate(&1, spells_pool, lands_pool, corrected(values, deck_values, &1), synergy, cfg)
    )
    |> Enum.max_by(& &1.score)
    |> Map.drop([:score, :sources])
  end

  @doc "A built deck's 40 card names, as `Doppelgang.Game.play/3` takes a deck."
  def decklist(%{spells: spells, lands: lands, basics: basics}) do
    Enum.map(spells ++ lands, & &1.name) ++
      Enum.flat_map(Enum.sort(basics), fn {name, n} -> List.duplicate(name, n) end)
  end

  @doc "Total cards in a built deck (40)."
  def size(%{spells: s, lands: l, basics: b}), do: length(s) + length(l) + Enum.sum(Map.values(b))

  defp combinations(_, 0), do: [[]]
  defp combinations([], _), do: []

  defp combinations([h | t], k),
    do: Enum.map(combinations(t, k - 1), &[h | &1]) ++ combinations(t, k)

  # The values for a deck of `colours`: corrected for its kind when that's a colour or a pair.
  defp corrected(values, nil, _colours), do: values

  defp corrected(values, deck_values, colours) when length(colours) <= 2 do
    kind = Enum.map_join(colours, &to_string/1)

    Enum.reduce(Map.get(deck_values, kind, %{}), values, fn {name, points}, acc ->
      Map.update(acc, name, points, &(&1 + points))
    end)
  end

  defp corrected(values, _deck_values, _colours), do: values

  # Choose spells by raw value, build the mana, then re-choose by castable value a couple
  # of times so spells and mana settle on each other.
  defp candidate(colours, spells_pool, lands_pool, values, synergy, cfg) do
    playable = Enum.filter(spells_pool, fn c -> Enum.all?(Card.colours(c), &(&1 in colours)) end)
    usable = usable_values(values, playable, colours, cfg)

    first =
      mana(
        choose_spells(playable, usable, synergy, cfg),
        colours,
        lands_pool,
        usable,
        synergy,
        cfg
      )

    # Abilities are judged against the colours the deck turns out to use, not all it could.
    Enum.reduce(1..2, first, fn _, build ->
      usable = usable_values(values, playable, build.colours, cfg)
      castable = Map.new(playable, &{&1.name, castable_value(&1, build.sources, usable)})

      mana(
        choose_spells(playable, castable, synergy, cfg),
        colours,
        lands_pool,
        usable,
        synergy,
        cfg
      )
    end)
  end

  # The values as a deck of `colours` can use them (`Doppelgang.Fit`): abilities it can't pay
  # for are worth nothing, and a defender less, a lot less to a deck that is attacking.
  defp usable_values(values, playable, colours, cfg) do
    plain = Fit.adjust(values, playable, colours)

    best =
      playable |> Enum.sort_by(&Map.get(plain, &1.name, 0.0), :desc) |> Enum.take(cfg.spells)

    Fit.adjust(values, playable, colours, Fit.aggro?(best))
  end

  # The synergy over each pair of `spells`, ½(|Σv|² − Σ|v|²), scaled.
  defp synergy_of(_spells, nil), do: 0.0

  defp synergy_of(spells, %{vectors: vectors, scale: scale}) do
    sum = SynergyModel.sum(vectors, spells)

    squares =
      spells |> Enum.map(&SynergyModel.dot(vectors[&1.name], vectors[&1.name])) |> Enum.sum()

    scale * 0.5 * (SynergyModel.dot(sum, sum) - squares)
  end

  defp mana(spells, colours, lands_pool, values, synergy, cfg) do
    # Judge (and label) the colours the spells actually use, so {U,B,R} that only plays
    # blue and black cards is a two-colour deck.
    used = Enum.filter(colours, fn c -> Enum.any?(spells, &(c in Card.colours(&1))) end)
    used = if used == [], do: colours, else: used

    lands = fixing_lands(lands_pool, used, values)
    fixed = fixed_sources(spells, lands, used)
    basics = allocate_basics(40 - length(spells) - length(lands), spells, fixed, values)
    sources = Map.new(used, fn c -> {c, fixed[c] + basics[c]} end)
    value = spells |> Enum.map(&castable_value(&1, sources, values)) |> Enum.sum()

    %{
      colours: used,
      spells: spells,
      lands: lands,
      sources: sources,
      basics:
        basics
        |> Enum.reject(fn {_, n} -> n == 0 end)
        |> Map.new(fn {c, n} -> {@basics[c], n} end),
      score: value + synergy_of(spells, synergy) - @colour_cost[length(used)] * cfg.colour_scale
    }
  end

  # Lands covering at least two of the deck's colours (or any colour, once the deck is
  # three or more), most colours covered first.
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
  Spends `count` basics one at a time, each on the colour that adds the most
  castable value (ties: the colour with more cards).
  """
  def allocate_basics(count, spells, fixed, values) do
    colours = Map.keys(fixed)
    weight = Map.new(colours, fn c -> {c, Enum.count(spells, &(c in Card.colours(&1)))} end)

    Enum.reduce(1..count//1, Map.new(colours, &{&1, 0}), fn _, basics ->
      total = fn basics ->
        sources = Map.new(colours, &{&1, fixed[&1] + basics[&1]})
        spells |> Enum.map(&castable_value(&1, sources, values)) |> Enum.sum()
      end

      colour =
        Enum.max_by(colours, fn c ->
          {Float.round(total.(Map.update!(basics, c, &(&1 + 1))) * 1.0, 6), weight[c]}
        end)

      Map.update!(basics, colour, &(&1 + 1))
    end)
  end

  @doc "A card's value scaled by how castable it is with `sources` (`%{colour => n}`)."
  def castable_value(card, sources, values) do
    Map.get(values, card.name, 0.0) * (0.2 + 0.8 * castability(card, sources))
  end

  @doc """
  0.0–1.0: how well `sources` cover the card's coloured pips, by Karsten's
  sources-needed-for-on-curve figures (40 cards). Hybrid pips use whichever
  of their colours has more sources; Phyrexian ones count as their colour (a
  conservative bot that pays mana, not life).
  """
  def castability(%Card{} = card, sources) do
    mana_value = Card.mana_value(card)

    card.mana_cost
    |> Enum.map(&payable_with/1)
    |> Enum.reject(&(&1 == []))
    |> Enum.map(fn options -> Enum.max_by(options, &Map.get(sources, &1, 0)) end)
    |> Enum.frequencies()
    |> Enum.map(fn {colour, pips} ->
      needed = max(9 - max(mana_value - 1, 0), 5) + 3 * (pips - 1)
      min(Map.get(sources, colour, 0) / needed, 1.0)
    end)
    |> Enum.reduce(1.0, &(&1 * &2))
  end

  # The colours that can pay a mana symbol ([] for generic and colourless ones).
  defp payable_with(colour) when colour in @colours, do: [colour]
  defp payable_with({:hybrid, a, b}), do: Enum.filter([a, b], &(&1 in @colours))
  defp payable_with({:phyrexian, colour}), do: payable_with(colour)
  defp payable_with(_symbol), do: []

  defp best_spells(playable, values, nil, cfg) do
    playable |> Enum.sort_by(&Map.get(values, &1.name, 0.0), :desc) |> Enum.split(cfg.spells)
  end

  # One at a time, the best by value plus synergy with those chosen so far.
  defp best_spells(playable, values, %{vectors: vectors, scale: scale}, cfg) do
    Enum.reduce(1..min(cfg.spells, length(playable))//1, {[], playable}, fn _, {chosen, left} ->
      sum = SynergyModel.sum(vectors, chosen)

      best =
        Enum.max_by(left, fn card ->
          Map.get(values, card.name, 0.0) + scale * SynergyModel.dot(vectors[card.name], sum)
        end)

      {chosen ++ [best], List.delete(left, best)}
    end)
  end

  # Best 23 by value (and synergy), then swap the weakest noncreatures for the best unused creatures
  # until the deck has enough bodies to block and attack with.
  defp choose_spells(playable, values, synergy, cfg) do
    {chosen, rest} = best_spells(playable, values, synergy, cfg)
    spare_creatures = Enum.filter(rest, &Cube.creature?/1)
    short = cfg.min_creatures - Enum.count(chosen, &Cube.creature?/1)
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

  @doc """
  Improves a 40-card decklist (`names`) with `Doppelgang.DeckModel`: makes the swap that
  raises the deck's strength most, a card of `pool` (names, the drafter's picks) or a basic
  in for a card out, until none does. Kept near the deck it started from and the decks the
  model learned from: at most `max_swaps:` cards differ from `names` (default 3), the lands
  stay within one of the deck's own count and within `lands:` (default 15..18), and what
  comes in is of the deck's colours (its spells' colours; a land must make one of them).
  Unchecked, the search found what the model overrates: six swaps cut decks to 15 lands
  and added off-colour cards, and lost 44.8% of 4,104 games to the decks it started from.
  """
  def improve(names, pool, model, opts \\ []) do
    max_swaps = Keyword.get(opts, :max_swaps, 3)
    land? = fn name -> Card.land?(Card.get(name)) end
    original = names
    own = Enum.count(names, land?)
    range = Keyword.get(opts, :lands, 15..18)
    land_range = max(own - 1, range.first)..min(own + 1, range.last)//1

    colours =
      names |> Enum.reject(land?) |> Enum.flat_map(&Card.colours(Card.get(&1))) |> Enum.uniq()

    fits? = fn name ->
      card = Card.get(name)

      if Card.land?(card),
        do: Enum.any?(Cube.fixing(card), &(&1 in colours)),
        else: Enum.all?(Card.colours(card), &(&1 in colours))
    end

    basics = for {c, name} <- @basics, c in colours, do: name

    climb = fn climb, deck, strength ->
      spare = pool -- deck
      ins = Enum.uniq(Enum.filter(spare, fits?) ++ basics)
      outs = Enum.uniq(deck)
      lands = Enum.count(deck, land?)

      best =
        for out <- outs,
            into <- ins,
            into != out,
            (lands - flag(land?.(out)) + flag(land?.(into))) in land_range,
            candidate = [into | List.delete(deck, out)],
            length(original -- candidate) <= max_swaps,
            reduce: nil do
          best ->
            s = Doppelgang.DeckModel.strength(model, candidate)
            if s > strength and (best == nil or s > elem(best, 1)), do: {candidate, s}, else: best
        end

      case best do
        nil -> deck
        {deck, s} -> climb.(climb, deck, s)
      end
    end

    climb.(climb, names, Doppelgang.DeckModel.strength(model, names))
  end

  defp flag(true), do: 1
  defp flag(false), do: 0
end
