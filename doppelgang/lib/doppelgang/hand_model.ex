defmodule Doppelgang.HandModel do
  @moduledoc """
  What an opening hand is worth: a small network's chance of winning with it, given the deck it
  comes from, how many cards it has and who plays first. It learns that from games
  (`Doppelgang.HandPractice`), so nothing here says which hands are good.

  It reads what cards are, never their names (`features/3`): the hand's lands, the
  colours they make, the chance that each spell can be cast by turns 1 to 4 (from the hand's
  lands and what the rest of the deck still draws), what the spells do and are worth, and the same
  of the deck as a whole. The agent knows all of that: its own hand and its own decklist. Its part (`Doppelgang.CardNet`) reads each card
  of the hand, of the deck and of the opponent's decklist by itself, and the cards put back.

    * `mulligan?/2` compares keeping (the hand's value, with the best cards put back) with the
      value of going one card down: the network averaged over random hands of the deck,
      each of them kept or mulliganed in turn (`mulligan_value/3`). What it imagines of a mulligan is held against how
      games after one went (`sent_back/2`).
    * `bottom/3` puts back the cards that leave the hand with the highest value.

  The agent option `hand_model:` (`Doppelgang.Agents.Rules`) uses both; without it the agent keeps
  its rule. A model is `%{kind: :hand, nets: [Doppelgang.Value.MLP]}`, the mean of its nets being
  its answer; `fit/2` trains it with Nx and `value/2` evaluates it in plain Elixir.
  """

  alias Doppelgang.{Card, CardNet, CardRows, NetSizes, Odds, Synergy, Traits, Worth}
  alias Doppelgang.Value.MLP

  @turns 1..4
  @interaction [:counter, :burn, :removal, :discard, :tap]
  # Below this many cards a hand is kept whatever it is.
  @floor 4
  @samples 48

  @names ["cards", "on the play"] ++
           Enum.map(0..6, &"#{&1} lands") ++
           Enum.map(@turns, &"spells castable by turn #{&1}") ++
           Enum.map(@turns, &"plays on curve turn #{&1}") ++
           [
             "worth castable by turn 2",
             "worth castable by turn 4",
             "2 lands by turn 2",
             "3 lands by turn 3",
             "4 lands by turn 4",
             "tapped lands",
             "deck colours made",
             "spells the lands' colours pay",
             "cheap spells",
             "expensive spells",
             "creatures",
             "interaction",
             "card draw",
             "flash and instants",
             "mana makers",
             "mean cost",
             "worth over the deck's",
             "deck: lands",
             "deck: mean cost",
             "deck: cheap",
             "deck: creatures",
             "deck: interaction",
             "deck: flash and instants",
             "deck: worth",
             "deck: colours",
             "deck: scarcest colour"
           ] ++
           Enum.map(Traits.names(), &"hand: #{&1}") ++
           [
             "best worth",
             "second best worth",
             "worst worth",
             "worth stuck in hand",
             "removal castable by turn 3",
             "creature castable by turn 2",
             "creature castable by turn 3",
             "missing colour drawn by turn 4",
             "third land by turn 3",
             "mana spent in four turns",
             "extra legendary copies",
             "equipment without a creature",
             "extra copies",
             "same type",
             "colours of the spells",
             "colours made",
             "spells with one missing colour",
             "ways back: sweepers and card draw",
             "deck: worth spread",
             "deck: mana makers",
             "deck: card draw",
             "deck: play by turn 2",
             "their deck: lands",
             "their deck: mean cost",
             "their deck: cheap",
             "their deck: creatures",
             "their deck: interaction",
             "their deck: flash and instants",
             "their deck: worth",
             "their deck: colours",
             "their deck: scarcest colour",
             "their mulligans"
           ] ++
           Enum.map(Synergy.group_names(), &"together: #{&1}") ++
           [
             "turns to the first play",
             "turns to the first creature or answer",
             "plan against a fast deck",
             "plan against a slow deck",
             "castable with one more land",
             "castable with one land fewer",
             "best card cast by turn 6",
             "dead against their deck",
             "answers for their fast cards",
             "best card is a bomb",
             "worth cast by turn 6 over the usual hand",
             "how hands like this did"
           ]

  @doc "The names of the network's inputs, in `features/3`'s order."
  def names, do: @names

  ## The deck

  @doc """
  What `features/3` needs of a deck (card names), worked out once: what each card costs, makes and
  does, and the deck's averages. Options: `ratings:`, what its cards are worth in it, by its own card values (without
  them every card is an ordinary one); `against:`, the opponent's decklist and `against_ratings:` its values
  (decklists are open); `their_mulligans:`; `they:`, what the opponent has said of their hand so far (`:kept`, `:open`, `:again`).
  """
  def deck(names, opts \\ []) do
    deck = one_deck(names, Worth.table(opts[:ratings]))

    theirs =
      case opts[:against] do
        nil -> List.duplicate(0.0, length(deck.summary))
        against -> one_deck(against, Worth.table(opts[:against_ratings])).summary
      end

    Map.merge(deck, %{
      theirs: theirs,
      their_mulligans: Keyword.get(opts, :their_mulligans, 0),
      environment: opts[:environment],
      they: opts[:they],
      sides: {opts[:ratings], opts[:against], opts[:against_ratings]}
    })
  end

  @doc "What `seen/3` needs of a deck alone, without what `features/3` does: options as for `deck/2`."
  def sides(names, opts) do
    %{
      names: names,
      size: length(names),
      environment: opts[:environment],
      their_mulligans: Keyword.get(opts, :their_mulligans, 0),
      they: opts[:they],
      sides: {opts[:ratings], opts[:against], opts[:against_ratings]}
    }
  end

  defp one_deck(names, worths) do
    counts = Enum.frequencies(names)
    cards = Map.new(counts, fn {name, _} -> {name, card(Card.get(name), worths)} end)
    all = Enum.map(names, &cards[&1])
    {lands, spells} = Enum.split_with(all, & &1.land)

    colours =
      for c <- [:W, :U, :B, :R, :G],
          Enum.any?(spells, fn s -> Enum.any?(s.symbols, &(&1 == [c])) end),
          do: c

    makes = fn c -> Enum.count(lands, &makes?(&1, c)) end
    sources = Map.new([:W, :U, :B, :R, :G, :C], &{&1, makes.(&1)})
    cards = Map.new(cards, fn {name, c} -> {name, Map.put(c, :needs, needs(c, sources))} end)
    n = max(length(spells), 1)
    share = fn key -> Enum.count(spells, & &1[key]) / n end
    mean = fn key -> Enum.sum(Enum.map(spells, & &1[key])) / n end

    %{
      names: names,
      worths: worths,
      plays: Enum.count(spells, & &1.cheap),
      extra: [
        spread(Enum.map(spells, & &1.worth)),
        share.(:mana),
        share.(:draw),
        Odds.at_least(1, max(length(names), 1), Enum.count(spells, & &1.cheap), 8)
      ],
      cards: cards,
      size: length(names),
      lands: length(lands),
      sources: sources,
      colours: colours,
      worth: mean.(:worth),
      summary: [
        length(lands) / max(length(names), 1),
        mean.(:mv),
        share.(:cheap),
        share.(:creature),
        share.(:interaction),
        share.(:instant),
        mean.(:worth),
        length(colours),
        if(colours == [],
          do: 1.0,
          else: Enum.min(Enum.map(colours, &sources[&1])) / max(length(lands), 1)
        )
      ]
    }
  end

  # What a card is worth in its own deck, on the ratings' scale; without values an ordinary card's.
  @ordinary 1.4
  defp worth(_card, nil), do: @ordinary
  defp worth(card, worths), do: worths.mean + Worth.over(worths, card.name)

  defp spread([]), do: 0.0

  defp spread(xs) do
    mean = Enum.sum(xs) / length(xs)
    :math.sqrt(Enum.sum(Enum.map(xs, &((&1 - mean) ** 2))) / length(xs))
  end

  defp card(card, worths) do
    traits = Traits.of(card)
    does = Card.does(card)
    land = Card.land?(card)
    mv = if land, do: 0, else: Card.mana_value(card)

    %{
      land: land,
      mv: mv,
      symbols: if(land, do: [], else: symbols(card)),
      makes: if(land, do: Card.land_colours(card), else: []),
      tapped: land and (card.text || "") =~ ~r/enters tapped(?! unless)/i,
      name: card.name,
      vector: Traits.vector(card),
      traits: traits,
      worth: if(land, do: 0.0, else: worth(card, worths)),
      cheap: not land and mv <= 2,
      creature: Card.creature?(card),
      interaction: Enum.any?(does, &(&1 in @interaction)),
      draw: :draw in does,
      instant: Card.instant?(card) or :flash in card.keywords,
      mana: not land and Enum.any?(card.abilities, &(&1.kind == :mana))
    }
  end

  # The coloured symbols of a cost, each as the colours that pay it: a hybrid symbol has two,
  # and one that life or generic mana can pay for none at all.
  defp symbols(card) do
    Enum.flat_map(card.mana_cost || [], fn
      n when is_integer(n) -> []
      :X -> []
      {:phyrexian, _} -> []
      {:hybrid, a, b} -> if is_integer(a) or is_integer(b), do: [], else: [[a, b]]
      c when is_atom(c) -> [[c]]
      _ -> []
    end)
  end

  # `[{colour, how many}]`: a hybrid symbol is paid with the colour the deck makes most.
  defp needs(card, sources) do
    card.symbols
    |> Enum.map(fn cs -> Enum.max_by(cs, &Map.get(sources, &1, 0)) end)
    |> Enum.frequencies()
    |> Map.to_list()
  end

  defp makes?(land, c), do: c in land.makes or (:any in land.makes and c != :C)

  ## The hand

  @doc """
  The network's inputs (`names/0`) for a hand of card names (those kept: after a mulligan,
  without the cards put back) of `deck` (`deck/1`); `on_play?` is whether its player goes first.
  """
  def features(deck, hand, on_play?) do
    cards = Enum.map(hand, &(deck.cards[&1] || card_needs(&1, deck)))
    {lands, spells} = Enum.split_with(cards, & &1.land)
    n = length(cards)
    l = length(lands)
    s = length(spells)
    rest = max(deck.size - n, 1)
    rest_lands = max(deck.lands - l, 0)
    draws = if on_play?, do: -1, else: 0

    land_p = fn k, t -> Odds.at_least(k - l, rest, rest_lands, max(t + draws, 0)) end
    in_hand = Map.new(deck.sources, fn {c, _} -> {c, Enum.count(lands, &makes?(&1, c))} end)

    land_table = for t <- @turns, k <- 0..t, into: %{}, do: {{k, t}, land_p.(k, t)}

    colour_p = fn {c, k}, t ->
      have = Map.get(in_hand, c, 0)

      if have >= k,
        do: 1.0,
        else:
          Odds.at_least(
            k - have,
            rest,
            max(Map.get(deck.sources, c, 0) - have, 0),
            max(t + draws, 0)
          )
    end

    # The chance that each spell can be cast by each turn.
    chances =
      for spell <- spells do
        {spell,
         for t <- @turns do
           if spell.mv > t,
             do: 0.0,
             else: Enum.reduce(spell.needs, land_table[{spell.mv, t}], &(&2 * colour_p.(&1, t)))
         end}
      end

    by_turn = for i <- 0..3, do: sum(chances, fn {_, ps} -> Enum.at(ps, i) end)

    on_curve =
      for t <- @turns do
        for({spell, ps} <- chances, spell.mv in [t, t - 1], do: Enum.at(ps, t - 1))
        |> Enum.max(fn -> 0.0 end)
      end

    worth = fn i -> sum(chances, fn {spell, ps} -> spell.worth * Enum.at(ps, i) end) end

    paid =
      Enum.count(spells, fn spell ->
        Enum.all?(spell.needs, fn {c, k} -> Map.get(in_hand, c, 0) >= k end)
      end)

    count = fn key -> Enum.count(spells, & &1[key]) end

    [n / 7, flag(on_play?)] ++
      Enum.map(0..6, &flag(l == &1 or (&1 == 6 and l > 6))) ++
      by_turn ++
      on_curve ++
      [
        worth.(1),
        worth.(3),
        land_table[{2, 2}],
        land_table[{3, 3}],
        land_table[{4, 4}],
        Enum.count(lands, & &1.tapped),
        Enum.count(deck.colours, &(in_hand[&1] > 0)) / max(length(deck.colours), 1),
        if(s == 0, do: 1.0, else: paid / s),
        count.(:cheap),
        Enum.count(spells, &(&1.mv >= 5)),
        count.(:creature),
        count.(:interaction),
        count.(:draw),
        count.(:instant),
        count.(:mana),
        if(s == 0, do: 0.0, else: sum(spells, & &1.mv) / s),
        sum(spells, &(&1.worth - deck.worth))
      ] ++
      deck.summary ++
      more(deck, cards, lands, spells, chances, {in_hand, land_table, colour_p, on_play?})
  end

  # What the hand holds of everything, what its cards are worth, and the matchup.
  defp more(deck, cards, lands, spells, chances, {in_hand, land_table, colour_p, on_play?}) do
    worths = spells |> Enum.map(&(&1.worth - deck.worth)) |> Enum.sort(:desc)

    by = fn turn, keep? ->
      for({c, ps} <- chances, keep?.(c), do: Enum.at(ps, turn - 1)) |> Enum.max(fn -> 0.0 end)
    end

    missing = fn c ->
      for {colour, k} <- c.needs, Map.get(in_hand, colour, 0) < k, do: {colour, k}
    end

    needed = spells |> Enum.flat_map(missing) |> Enum.uniq()
    names = Enum.map(cards, & &1.name)
    copies = spells |> Enum.frequencies_by(& &1.name) |> Map.values()
    legends = for %{traits: %{legendary: true}} = c <- spells, do: c.name
    creatures = Enum.count(spells, & &1.creature)
    types = spells |> Enum.flat_map(& &1.traits.subtypes) |> Enum.frequencies() |> Map.values()
    worn = Enum.count(spells, &(&1.traits.equipment or &1.traits.aura))
    makes = Enum.count(in_hand, fn {_, n} -> n > 0 end)

    # What the first four turns' mana could be spent on, the dearest play first.
    {spent, _} =
      Enum.reduce(1..4, {0.0, Enum.sort_by(chances, fn {c, _} -> -c.mv end)}, fn t,
                                                                                 {spent, left} ->
        case Enum.find(left, fn {c, _} -> c.mv in 1..t end) do
          nil -> {spent, left}
          {c, ps} = play -> {spent + c.mv * Enum.at(ps, t - 1), List.delete(left, play)}
        end
      end)

    total = cards |> Enum.map(& &1.vector) |> sum_rows()

    total ++
      [
        Enum.at(worths, 0, 0.0),
        Enum.at(worths, 1, 0.0),
        List.last(worths) || 0.0,
        sum(chances, fn {c, ps} -> (c.worth - deck.worth) * (1.0 - Enum.at(ps, 3)) end),
        by.(3, & &1.traits.removal),
        by.(2, & &1.creature),
        by.(3, & &1.creature),
        needed |> Enum.map(&colour_p.(&1, 4)) |> Enum.min(fn -> 1.0 end),
        land_table[{3, 3}],
        spent,
        length(legends) - length(Enum.uniq(legends)),
        if(creatures == 0, do: worn, else: 0),
        length(names) - length(lands) - length(copies),
        Enum.max(types, fn -> 0 end),
        spells |> Enum.flat_map(& &1.traits.colours) |> Enum.uniq() |> length(),
        makes,
        Enum.count(spells, &(length(missing.(&1)) == 1)),
        Enum.count(spells, &(&1.traits.sweeps or &1.traits.draws))
      ] ++
      deck.extra ++
      deck.theirs ++
      [deck.their_mulligans * 1.0] ++
      Synergy.group(Enum.map(spells, & &1.name)) ++
      plan(deck, lands, spells, chances, alike(cards, on_play?))
  end

  # How the hand would play out, against their deck as well (its summary: lands, cost, cheap, creatures, interaction, ...).
  defp plan(deck, lands, spells, chances, shape) do
    [_, their_cost, their_cheap, their_creatures | _] = deck.theirs
    l = length(lands)

    first = fn keep? ->
      Enum.find(1..5, 5, fn t ->
        Enum.any?(spells, &(&1.mv in 1..t and keep?.(&1))) and t <= l + 1
      end)
    end

    fast = if deck.theirs == [], do: 0.0, else: max(3.0 - their_cost, 0.0) + their_cheap

    early =
      chances
      |> Enum.map(fn {c, ps} ->
        if(c.traits.creature or c.interaction, do: Enum.at(ps, 2), else: 0.0)
      end)
      |> Enum.sum()

    late =
      spells
      |> Enum.map(
        &if(&1.mv >= 4 or &1.draw, do: max(&1.worth - deck.worth, 0.0) + 0.5, else: 0.0)
      )
      |> Enum.sum()

    by = fn k -> Enum.count(spells, &(&1.mv <= k)) end
    n = max(length(spells), 1)
    best = Enum.max_by(spells, & &1.worth, fn -> nil end)
    rest = max(deck.size - 7, 1)
    six = fn mv -> Odds.at_least(mv - l, rest, max(deck.lands - l, 0), 6) end

    dead =
      Enum.count(
        spells,
        &(&1.traits.removal and &1.traits.hits_creature and their_creatures < 0.35 and
            not &1.creature)
      )

    [
      first.(fn _ -> true end) / 5,
      first.(&(&1.creature or &1.interaction)) / 5,
      early * fast / 3,
      late * max(their_cost - 2.5, 0.0),
      by.(l + 1) / n,
      by.(l - 1) / n,
      if(best, do: six.(best.mv), else: 0.0),
      dead / 3,
      Enum.count(spells, &(&1.interaction and &1.cheap)) * their_cheap,
      if(best && best.worth - deck.worth > 1.5, do: 1.0, else: 0.0),
      sum(spells, &((&1.worth - deck.worth) * six.(&1.mv))),
      Doppelgang.CardStats.hand(deck.environment, Doppelgang.CardStats.like(shape))
    ]
    |> Enum.map(&(&1 * 1.0))
  end

  @doc "What `Doppelgang.CardStats.like/1` compares hands by, of a hand of card names."
  def shape(names, first?), do: names |> Enum.map(&Traits.of(Card.get_any(&1))) |> counted(first?)

  defp alike(cards, first?), do: cards |> Enum.map(& &1.traits) |> counted(first?)

  defp counted(traits, first?) do
    spells = Enum.reject(traits, & &1.land)

    %{
      lands: length(traits) - length(spells),
      cheap: Enum.count(spells, &(&1.mv <= 2)),
      threes: Enum.count(spells, &(&1.mv == 3)),
      cards: length(traits),
      first: first?
    }
  end

  defp sum_rows([]), do: List.duplicate(0.0, length(Traits.names()))
  defp sum_rows(rows), do: Enum.zip_with(rows, &Enum.sum/1)

  # A card the deck doesn't list.
  defp card_needs(name, deck) do
    c = name |> Card.get_any() |> card(deck.worths)
    Map.put(c, :needs, needs(c, deck.sources))
  end

  defp sum(list, fun), do: Enum.reduce(list, 0.0, &(&2 + fun.(&1)))
  defp flag(true), do: 1.0
  defp flag(false), do: 0.0

  ## Decisions

  @doc """
  The examples of `Doppelgang.CardNet` for `hands` (`[{names kept, names put back}]`) of `deck` (`deck/1`).
  """
  def seen(%{sides: {ratings, against, against_ratings}} = deck, hands, on_play?) do
    about = CardRows.about(deck.environment, ratings)

    theirs =
      if against,
        do: [CardRows.theirs(against, CardRows.about(deck.environment, against_ratings))],
        else: []

    there = fn kept, back ->
      %{
        first: on_play?,
        deck: deck.size,
        mulligans: deck.their_mulligans,
        kept: deck[:they],
        like: Doppelgang.CardStats.like(shape(kept, on_play?)),
        back: back
      }
    end

    {[CardRows.deck(deck.names, about) | theirs],
     for({kept, back} <- hands, do: CardRows.hand(kept, about, there.(kept, back)))}
  end

  @doc "The chance `model` gives of winning with each of `hands` (`seen/3`), what its part says included."
  def values(model, deck, hands, on_play?) do
    plain =
      for {kept, _} <- hands,
          do: value(model, if(CardNet.raw?(model), do: [], else: features(deck, kept, on_play?)))

    if CardNet.on?(model) do
      Enum.zip_with(plain, CardNet.says(model, seen(deck, hands, on_play?)), fn p, more ->
        sigmoid(logit(p) + more)
      end)
    else
      plain
    end
  end

  @doc "The model's chance of winning with these inputs (`features/3`), without what its part says."
  def value(%{raw: true}, _features), do: 0.5

  def value(%{nets: nets} = model, features) do
    said = Enum.reduce(nets, 0.0, &(&2 + MLP.predict(&1, features))) / length(nets)

    case model[:scale] do
      nil -> said
      {a, b} -> sigmoid(a + b * logit(said))
    end
  end

  @doc "As `value/2`, in log-odds."
  def plain(model, features), do: model |> value(features) |> logit()

  defp logit(p), do: :math.log(max(p, 1.0e-6) / max(1.0 - p, 1.0e-6))
  defp sigmoid(z), do: 1.0 / (1.0 + :math.exp(-z))

  # What earlier turns showed counts so much less each turn; and a type's own games after a mulligan are few: so many
  # have to say something else than all types' before it counts half.
  @keep 0.7
  @own_doubt 300.0

  @doc """
  `models` (`%{type => model}`) knowing what going down a card turned out to be worth: `sent` are `[{type, imagined, won}]`,
  for games after a mulligan what the model, without what it knew of this (`back`), imagines a mulligan to be worth
  (`mulligan_value/5`) and how the game ended. To imagine it the best of many uncertain hands is taken, which is too much
  by as much as they are uncertain. By how much is learned by all types together, going on from what they knew, and by
  each type what its own games show beyond that.
  """
  def sent_back(models, []), do: models

  def sent_back(models, sent) do
    {off, known} = (models |> Map.values() |> hd())[:sent] || {0.0, 0.0}
    known = known * @keep
    {off, sure} = shift(Enum.map(sent, fn {_, p, y} -> {p, y} end), off, known + 0.01)
    own = Enum.group_by(sent, &elem(&1, 0), fn {_, p, y} -> {p, y} end)

    Map.new(models, fn {id, model} ->
      {back, _} = shift(own[id] || [], off, @own_doubt * 0.25)
      {id, Map.merge(model, %{back: back, sent: {off, sure}})}
    end)
  end

  # By how much, in log-odds, chances (`[{said, won}]`) have to move to say what happened, pulled to `from` by what that
  # rests on (`known`); and what it rests on now.
  defp shift(rows, from, known) do
    data = for {p, y} <- rows, do: {logit(p), y}

    Enum.reduce(1..12, {from, known}, fn _, {off, _} ->
      {slope, bend} =
        Enum.reduce(data, {-known * (off - from), known}, fn {z, y}, {slope, bend} ->
          p = sigmoid(z + off)
          {slope + y - p, bend + p * (1.0 - p)}
        end)

      {off + slope / bend, bend}
    end)
  end

  @doc """
  `{value, cards to put back}` of `hand` (names) cut down to `size` cards: the cut the model
  likes best.
  """
  def best(model, deck, hand, size, on_play?) do
    cuts = hand |> cuts(length(hand) - size) |> Enum.uniq_by(&Enum.sort/1)

    model
    |> values(deck, Enum.map(cuts, &{hand -- &1, &1}), on_play?)
    |> Enum.zip(cuts)
    |> Enum.max_by(&elem(&1, 0))
  end

  defp cuts(_hand, k) when k <= 0, do: [[]]
  defp cuts([], _k), do: []
  defp cuts([x | rest], k), do: Enum.map(cuts(rest, k - 1), &[x | &1]) ++ cuts(rest, k)

  @doc """
  What taking a mulligan down to `size` cards is worth: the mean, over random sevens of the deck
  (shuffled by a seed of the deck's own, so the answer is always the same), of the better of keeping
  the best `size` cards and going down one more (as far as 5: what comes after hardly counts).
  Options: `samples:` (default #{@samples}).
  """
  def mulligan_value(model, deck, size, on_play?, opts \\ []) do
    # There are three times as many ways to go down to 5, and it counts for less.
    samples = Keyword.get(opts, :samples, @samples)
    samples = if size > 5, do: samples, else: max(div(samples, 3), 1)
    rng = :rand.seed_s(:exsss, {:erlang.phash2(Enum.sort(deck.names)), size, 17})

    next =
      if size > 5, do: mulligan_value(model, deck, size - 1, on_play?, opts), else: 0.0

    names = List.to_tuple(deck.names)

    {total, _} =
      Enum.reduce(1..samples, {0.0, rng}, fn _, {acc, rng} ->
        {hand, rng} = deal(names, min(7, tuple_size(names)), rng, [])
        {v, _} = best(model, deck, hand, min(size, length(hand)), on_play?)
        {acc + max(v, next), rng}
      end)

    case model[:back] do
      nil -> total / samples
      back -> sigmoid(logit(total / samples) + back)
    end
  end

  defp deal(_names, 0, rng, taken), do: {Enum.map(taken, &elem(&1, 1)), rng}

  defp deal(names, k, rng, taken) do
    {i, rng} = :rand.uniform_s(tuple_size(names), rng)

    if List.keymember?(taken, i, 0),
      do: deal(names, k, rng, taken),
      else: deal(names, k - 1, rng, [{i, elem(names, i - 1)} | taken])
  end

  @doc """
  Whether to mulligan: `offer` is `%{hand: names, size: cards it would keep, on_play:}`. Options:
  `margin:` (default 0.01), how much more a mulligan has to be worth, and `samples:`.
  """
  def mulligan?(model, deck, %{hand: hand, size: size, on_play: on_play?}, opts \\ []) do
    if size <= @floor do
      false
    else
      {keep, _} = best(model, deck, hand, size, on_play?)

      keep + Keyword.get(opts, :margin, 0.01) <
        mulligan_value(model, deck, size - 1, on_play?, opts)
    end
  end

  @doc "The cards (names) of `hand` to put back so that `size` are left."
  def bottom(model, deck, hand, size, on_play?),
    do: model |> best(deck, hand, size, on_play?) |> elem(1)

  ## Training

  @doc """
  Fits a model on `rows` and `held` (`[{features, won}]`, `won` a chance or 0/1), `held` choosing
  the epoch. Options: `:nets` (how many differently seeded networks to average, default 3),
  `:hidden`, `:epochs` (40), `:batch` (512), `:rate`, `:decay`, `:seed`, `:start` (a model to go
  on from; each
  net keeps its own standardising).
  """
  def fit(rows, held, opts \\ []) do
    {x, y} = tensors(rows)
    validation = if held == [], do: nil, else: tensors(held)
    start = Keyword.get(opts, :start)
    count = if start, do: length(start.nets), else: Keyword.get(opts, :nets, 3)

    nets =
      for i <- 0..(count - 1) do
        MLP.fit(x, y,
          hidden: Keyword.get(opts, :hidden, NetSizes.units(:hand)),
          epochs: Keyword.get(opts, :epochs, 40),
          batch: Keyword.get(opts, :batch, 512),
          rate: Keyword.get(opts, :rate, 0.001),
          decay: Keyword.get(opts, :decay, [1.0, 10.0]),
          seed: Keyword.get(opts, :seed, 1) + i,
          start: start && Enum.at(start.nets, i),
          validation: validation
        )
      end

    # What it knows of mulligans (`sent_back/2`) goes on with it. A correction of what the networks it started from said
    # of hands (`scale`, of models saved with one) doesn't: these say what hands did.
    Map.merge(%{kind: :hand, nets: nets}, Map.take(start || %{}, [:back, :sent, :cards, :raw]))
  end

  defp tensors(rows) do
    {Nx.tensor(Enum.map(rows, &elem(&1, 0)), type: :f32),
     Nx.tensor(Enum.map(rows, &(elem(&1, 1) * 1.0)), type: :f32)}
  end

  @doc "Mean log loss of `model` (or of a constant chance) on `rows` (`[{features, won}]`)."
  def log_loss(_model, []), do: 0.0

  def log_loss(model, rows) do
    sum(rows, fn {x, y} ->
      p = if is_number(model), do: model, else: value(model, x)
      p = p |> min(1 - 1.0e-6) |> max(1.0e-6)
      -(y * :math.log(p) + (1 - y) * :math.log(1 - p))
    end) / length(rows)
  end

  @doc "Saves a model."
  def save(model, path) do
    Doppelgang.Net.write(path, model)
  end

  @doc "`model` reading all of `names/0`, valuing every hand as it did (`Doppelgang.Widen`)."
  def widen(%{nets: nets} = model) do
    nets =
      for net <- nets do
        net
        |> Map.put(:names, Doppelgang.Widen.names(net, @names))
        |> Doppelgang.Widen.lists(@names, NetSizes.units(:hand))
      end

    %{model | nets: nets}
  end

  @doc "Loads a model saved with `save/2`."
  def load(path), do: Doppelgang.Net.read!(path)
end
