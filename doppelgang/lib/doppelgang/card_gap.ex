defmodule Doppelgang.CardGap do
  @moduledoc """
  How much each card helps the player who has it, in human hands (17Lands) and in the bot's.

  For a card, over the games where it was in the deck, `gih` is the games (and wins) where it was
  in hand (the opening hand or drawn) and `nih` those where it was not seen. The card's lift is
  its win rate in hand minus its win rate not seen ("improvement when drawn", IWD), with a
  standard error from the two proportions. A card the bot plays worse than people do has a lower
  lift in its hands: `gap/2` is the bot's lift minus the human's, and groups of cards by what
  they are (`kinds/1`) show which kinds of card lose the most.

  A tally is `%{card => %{gih_n, gih_w, nih_n, nih_w}}`.
  """

  alias Doppelgang.{Card, Companion}

  @zero %{gih_n: 0, gih_w: 0, nih_n: 0, nih_w: 0}

  @doc "The empty tally entry."
  def zero, do: @zero

  @doc """
  A tally of human decks (the records of `Doppelgang.SeventeenLands.load_decks/1`, with `names`
  decoding their card indexes), basic lands left out. A deck with `games` games and `wins` wins,
  and for a card in it `{index, games_in_hand, wins_in_hand}`.
  """
  def human_tally(decks, names) do
    names = List.to_tuple(names)

    Enum.reduce(decks, %{}, fn d, tally ->
      gih = Map.new(d.gih, fn {i, n, w} -> {i, {n, w}} end)

      Enum.reduce(d.cards, tally, fn {i, _count}, tally ->
        name = Doppelgang.SeventeenLands.card_name(elem(names, i))

        if Doppelgang.SeventeenLands.basic?(name) do
          tally
        else
          {n, w} = Map.get(gih, i, {0, 0})
          add(tally, name, %{gih_n: n, gih_w: w, nih_n: d.games - n, nih_w: d.wins - w})
        end
      end)
    end)
  end

  @doc """
  The player tier of a deck record by its player's win-rate bucket, needing 50+ games: `:top`
  (0.60 and up), `:average` (0.50 up to 0.56), `:bad` (under 0.46), else nil.
  """
  def tier(%{win_rate: rate, n_games: games}) when is_number(rate) and is_number(games) do
    cond do
      games < 50 -> nil
      rate >= 0.6 - 1.0e-9 -> :top
      rate >= 0.5 - 1.0e-9 and rate < 0.56 - 1.0e-9 -> :average
      rate < 0.46 - 1.0e-9 -> :bad
      true -> nil
    end
  end

  def tier(_), do: nil

  @doc """
  Tallies of the decks of each player tier (`tier/1`): `%{top: tally, average: tally, bad:
  tally}`, with `%{tier => %{decks, games}}` as the second element.
  """
  def tier_tallies(decks, names) do
    by = Enum.group_by(decks, &tier/1)

    for t <- [:top, :average, :bad], reduce: {%{}, %{}} do
      {tallies, sizes} ->
        ds = Map.get(by, t, [])

        {Map.put(tallies, t, human_tally(ds, names)),
         Map.put(sizes, t, %{decks: length(ds), games: Enum.sum(Enum.map(ds, & &1.games))})}
    end
  end

  @doc """
  Compares an engine tally with each tier's. `tallies` is `%{tier => tally}`; cards need
  `min_games` in hand in the engine's tally (and `cards`, if given, restricts the set). Per tier:
  `%{cards, bot, human, mean_abs, corr}` (lifts weighted by the engine's games in hand; `corr`
  the unweighted correlation of per-card lifts), and per card `%{card, n, lift, tiers:
  %{tier => lift}, closest}`.
  """
  def tier_compare(tallies, engine, min_games, cards \\ nil) do
    rows =
      for {card, e} <- engine,
          e.gih_n >= min_games,
          cards == nil or card in cards,
          es = stats(e),
          es.lift != nil,
          lifts =
            for(
              {t, tally} <- tallies,
              h = tally[card],
              hs = stats(h),
              hs.lift != nil,
              into: %{},
              do: {t, hs.lift}
            ),
          map_size(lifts) == map_size(tallies) do
        closest = lifts |> Enum.min_by(fn {_, l} -> abs(l - es.lift) end) |> elem(0)
        %{card: card, n: e.gih_n, lift: es.lift, se: es.se, tiers: lifts, closest: closest}
      end

    per_tier =
      Map.new(Map.keys(tallies), fn t ->
        w = Enum.map(rows, & &1.n)
        total = max(Enum.sum(w), 1)

        wmean = fn f ->
          Enum.zip_with(rows, w, fn r, x -> f.(r) * x end) |> Enum.sum() |> Kernel./(total)
        end

        {t,
         %{
           cards: length(rows),
           bot: wmean.(& &1.lift),
           human: wmean.(& &1.tiers[t]),
           mean_abs: wmean.(&abs(&1.lift - &1.tiers[t])),
           corr: correlation(Enum.map(rows, & &1.lift), Enum.map(rows, & &1.tiers[t]))
         }}
      end)

    {per_tier, rows}
  end

  defp correlation(xs, ys) when length(xs) > 1 do
    n = length(xs)
    mx = Enum.sum(xs) / n
    my = Enum.sum(ys) / n
    cov = Enum.zip_with(xs, ys, &((&1 - mx) * (&2 - my))) |> Enum.sum()
    vx = xs |> Enum.map(&((&1 - mx) * (&1 - mx))) |> Enum.sum()
    vy = ys |> Enum.map(&((&1 - my) * (&1 - my))) |> Enum.sum()
    if vx > 0 and vy > 0, do: cov / :math.sqrt(vx * vy), else: nil
  end

  defp correlation(_, _), do: nil

  @doc """
  A tally of games between bots. A game is `%{decks: [deck0, deck1], seen: [names0, names1],
  winner: 0 | 1 | nil}`: a deck is a list of card names, `seen` the names of the cards each
  player had in hand at some point. Draws count as neither a win nor a loss for either (they
  add to the games).
  """
  def engine_tally(games) do
    Enum.reduce(games, %{}, fn g, tally ->
      Enum.reduce(0..1, tally, fn p, tally ->
        seen = MapSet.new(Enum.at(g.seen, p))
        won = if g.winner == p, do: 1, else: 0

        for name <- Enum.uniq(Enum.at(g.decks, p)),
            not Doppelgang.SeventeenLands.basic?(name),
            reduce: tally do
          tally ->
            if MapSet.member?(seen, name),
              do: add(tally, name, %{gih_n: 1, gih_w: won, nih_n: 0, nih_w: 0}),
              else: add(tally, name, %{gih_n: 0, gih_w: 0, nih_n: 1, nih_w: won})
        end
      end)
    end)
  end

  defp add(tally, name, x) do
    Map.update(tally, name, x, fn t -> Map.merge(t, x, fn _, a, b -> a + b end) end)
  end

  @doc """
  A card's statistics from its tally entry: `%{gih_n, gih_wr, nih_n, nih_wr, lift, se}`, win
  rates as fractions; `lift` and `se` are nil without games on both sides.
  """
  def stats(%{gih_n: n1, gih_w: w1, nih_n: n0, nih_w: w0}) do
    wr1 = if n1 > 0, do: w1 / n1
    wr0 = if n0 > 0, do: w0 / n0

    {lift, se} =
      if n1 > 0 and n0 > 0 do
        {wr1 - wr0, :math.sqrt(wr1 * (1 - wr1) / n1 + wr0 * (1 - wr0) / n0)}
      else
        {nil, nil}
      end

    %{gih_n: n1, gih_wr: wr1, nih_n: n0, nih_wr: wr0, lift: lift, se: se}
  end

  @doc """
  Per card in both tallies with at least `min_games` games in hand in the engine's: the engine's
  lift minus the human's, with a 95% half-width (`ci`):
  `%{card, human, engine, gap, ci}` (`human` and `engine` are `stats/1`), sorted by `gap`, the
  biggest shortfall first.
  """
  def gaps(human, engine, min_games \\ 200) do
    for {card, e} <- engine,
        h = human[card],
        e.gih_n >= min_games,
        es = stats(e),
        hs = stats(h),
        es.lift != nil and hs.lift != nil do
      %{
        card: card,
        human: hs,
        engine: es,
        gap: es.lift - hs.lift,
        ci: 1.96 * :math.sqrt(es.se * es.se + hs.se * hs.se)
      }
    end
    |> Enum.sort_by(& &1.gap)
  end

  @doc """
  The cards' gaps grouped by `kinds/1`: `%{kind => %{cards, gap, ci}}`, the mean gap weighted by
  the games in hand in the engine's games, with the interval of that mean treating cards as
  independent (they share games, so it is a little narrow).
  """
  def by_kind(gaps) do
    gaps
    |> Enum.flat_map(fn g -> for k <- kinds(g.card), do: {k, g} end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.new(fn {kind, gs} ->
      w = Enum.map(gs, & &1.engine.gih_n)
      total = Enum.sum(w)
      mean = Enum.zip_with(gs, w, fn g, x -> g.gap * x end) |> Enum.sum() |> Kernel./(total)

      var =
        Enum.zip_with(gs, w, fn g, x -> x * x * :math.pow(g.ci / 1.96, 2) end)
        |> Enum.sum()
        |> Kernel./(total * total)

      {kind, %{cards: length(gs), gap: mean, ci: 1.96 * :math.sqrt(var)}}
    end)
  end

  @doc """
  The mean gap over all the cards, weighted by games in hand in the engine's games: the part of
  the gap every card shares (games between bots differ from people's in length and in how often
  a card is seen), which a kind's gap is best read against.
  """
  def mean_gap([]), do: 0.0

  def mean_gap(gaps) do
    total = Enum.sum(Enum.map(gaps, & &1.engine.gih_n))
    Enum.sum(Enum.map(gaps, &(&1.gap * &1.engine.gih_n))) / total
  end

  @doc """
  What a card is, from its own attributes: its type (`"creature"`, `"instant"`, `"sorcery"`,
  `"aura"`, `"equipment"`, `"artifact"`, `"enchantment"`, `"planeswalker"`, `"land"`), what it
  does (`"does:removal"`, `"does:burn"`, ...: `Doppelgang.Card.does/1`), `"trick"` (an instant
  that pumps or grants), `"flash"`, its keywords (`"kw:flying"`), `"activated"` (an activated
  ability that is not a mana ability) and mana value (`"mv:1"` ... `"mv:5+"`, not lands).
  """
  def kinds(name) do
    card = Card.get(name)

    types =
      for {t, label} <- [
            creature: "creature",
            instant: "instant",
            sorcery: "sorcery",
            artifact: "artifact",
            enchantment: "enchantment",
            planeswalker: "planeswalker",
            land: "land"
          ],
          t in card.types,
          do: label

    types =
      types ++
        if(card.enchant != nil, do: ["aura"], else: []) ++
        if(:equipment in card.subtypes, do: ["equipment"], else: [])

    does = Card.does(card)

    does_kinds = for d <- does, do: "does:#{d}"

    trick =
      if :instant in card.types and :pump in does and :creature not in card.types,
        do: ["trick"],
        else: []

    keywords = for k <- card.keywords, do: "kw:#{keyword_name(k)}"
    flash = if "kw:flash" in keywords, do: ["flash"], else: []

    activated =
      if Enum.any?(card.abilities, &(&1.kind == :activated)), do: ["activated"], else: []

    mv =
      if :land in card.types do
        []
      else
        case Card.mana_value(card) do
          n when n >= 5 -> ["mv:5+"]
          n -> ["mv:#{n}"]
        end
      end

    Enum.uniq(types ++ does_kinds ++ trick ++ keywords ++ flash ++ activated ++ mv)
  end

  defp keyword_name(k) when is_atom(k), do: Atom.to_string(k)
  defp keyword_name(k) when is_tuple(k), do: k |> elem(0) |> keyword_name()
  defp keyword_name(k), do: inspect(k)

  @doc """
  The cards each player had seen by the end of a finished game: the cards of its deck no longer
  in its library, less those milled. `deck` is its list of names.
  """
  def seen(state, player, deck) do
    in_library =
      state.players[player].library |> Enum.map(& &1.card.name) |> Enum.frequencies()

    milled =
      state
      |> Doppelgang.events()
      |> Enum.flat_map(fn
        {:mill, ^player, name} -> [name]
        _ -> []
      end)
      |> Enum.frequencies()

    for {name, count} <- Enum.frequencies(Companion.starting(deck)),
        count - Map.get(in_library, name, 0) - Map.get(milled, name, 0) > 0,
        do: name
  end
end
