defmodule Doppelgang.HandModel do
  @moduledoc """
  What an opening hand is worth: a small network's chance of winning with it, given the deck it
  comes from, how many cards it has and who plays first. It learns that from games
  (`Doppelgang.HandPractice`), so nothing here says which hands are good.

  It reads what cards are, never their names (`features/3`): the hand's lands, the
  colours they make, the chance that each spell can be cast by turns 1 to 4 (from the hand's
  lands and what the rest of the deck still draws), what the spells do and are worth, and the same
  of the deck as a whole. The agent knows all of that: its own hand and its own decklist.

    * `mulligan?/2` compares keeping (the hand's value, with the best cards put back) with the
      value of going one card down: the network averaged over random hands of the deck,
      each of them kept or mulliganed in turn (`mulligan_value/3`).
    * `bottom/3` puts back the cards that leave the hand with the highest value.

  The agent option `hand_model:` (`Doppelgang.Agents.Rules`) uses both; without it the agent keeps
  its rule. A model is `%{kind: :hand, nets: [Doppelgang.Value.MLP]}`, the mean of its nets being
  its answer; `fit/2` trains it with Nx and `value/2` evaluates it in plain Elixir.
  """

  alias Doppelgang.{Card, Rating}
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
           ]

  @doc "The names of the network's inputs, in `features/3`'s order."
  def names, do: @names

  ## The deck

  @doc """
  What `features/3` needs of a deck (card names), worked out once: what each card costs, makes and
  does, and the deck's averages.
  """
  def deck(names) do
    counts = Enum.frequencies(names)
    cards = Map.new(counts, fn {name, _} -> {name, card(Card.get(name))} end)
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

  defp card(card) do
    does = Card.does(card)
    land = Card.land?(card)
    mv = if land, do: 0, else: Card.mana_value(card)

    %{
      land: land,
      mv: mv,
      symbols: if(land, do: [], else: symbols(card)),
      makes: if(land, do: Card.land_colours(card), else: []),
      tapped: land and (card.text || "") =~ ~r/enters tapped(?! unless)/i,
      worth: if(land, do: 0.0, else: Rating.value(card)),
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
    cards = Enum.map(hand, &(deck.cards[&1] || card_needs(&1, deck.sources)))
    {lands, spells} = Enum.split_with(cards, & &1.land)
    n = length(cards)
    l = length(lands)
    s = length(spells)
    rest = max(deck.size - n, 1)
    rest_lands = max(deck.lands - l, 0)
    draws = if on_play?, do: -1, else: 0

    land_p = fn k, t -> at_least(k - l, rest, rest_lands, max(t + draws, 0)) end
    in_hand = Map.new(deck.sources, fn {c, _} -> {c, Enum.count(lands, &makes?(&1, c))} end)

    land_table = for t <- @turns, k <- 0..t, into: %{}, do: {{k, t}, land_p.(k, t)}

    colour_p = fn {c, k}, t ->
      have = Map.get(in_hand, c, 0)

      if have >= k,
        do: 1.0,
        else:
          at_least(k - have, rest, max(Map.get(deck.sources, c, 0) - have, 0), max(t + draws, 0))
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
      ] ++ deck.summary
  end

  # A card the deck doesn't list.
  defp card_needs(name, sources) do
    c = name |> Card.get_any() |> card()
    Map.put(c, :needs, needs(c, sources))
  end

  # The chance of at least `k` hits in `draws` cards from `n` of which `hits` are hits.
  defp at_least(k, _n, _hits, _draws) when k <= 0, do: 1.0
  defp at_least(k, _n, hits, draws) when k > draws or k > hits, do: 0.0

  defp at_least(k, n, hits, draws),
    do: Enum.reduce(k..min(draws, hits), 0.0, &(&2 + exactly(&1, n, hits, draws)))

  defp exactly(j, n, hits, draws) do
    if draws - j > n - hits,
      do: 0.0,
      else: choose(hits, j) * choose(n - hits, draws - j) / choose(n, draws)
  end

  defp choose(_n, 0), do: 1.0
  defp choose(n, k), do: Enum.reduce(1..k, 1.0, fn i, acc -> acc * (n - k + i) / i end)

  defp sum(list, fun), do: Enum.reduce(list, 0.0, &(&2 + fun.(&1)))
  defp flag(true), do: 1.0
  defp flag(false), do: 0.0

  ## Decisions

  @doc "The model's chance of winning with these inputs (`features/3`)."
  def value(%{nets: nets}, features),
    do: Enum.reduce(nets, 0.0, &(&2 + MLP.predict(&1, features))) / length(nets)

  @doc """
  `{value, cards to put back}` of `hand` (names) cut down to `size` cards: the cut the model
  likes best.
  """
  def best(model, deck, hand, size, on_play?) do
    hand
    |> cuts(length(hand) - size)
    |> Enum.uniq_by(&Enum.sort/1)
    |> Enum.map(fn cut -> {value(model, features(deck, hand -- cut, on_play?)), cut} end)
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

    total / samples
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
  `:hidden` (12), `:epochs` (40), `:batch` (512), `:rate`, `:decay`, `:seed`, `:start` (a model to go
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
          hidden: Keyword.get(opts, :hidden, 12),
          epochs: Keyword.get(opts, :epochs, 40),
          batch: Keyword.get(opts, :batch, 512),
          rate: Keyword.get(opts, :rate, 0.002),
          decay: Keyword.get(opts, :decay, 0.003),
          seed: Keyword.get(opts, :seed, 1) + i,
          start: start && Enum.at(start.nets, i),
          validation: validation
        )
      end

    %{kind: :hand, nets: nets}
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
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, :erlang.term_to_binary(model))
  end

  @doc "Loads a model saved with `save/2`."
  def load(path), do: path |> File.read!() |> :erlang.binary_to_term()
end
