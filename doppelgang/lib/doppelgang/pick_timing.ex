defmodule Doppelgang.PickTiming do
  @moduledoc """
  What a card is worth more or less at this very pick: a small network of a deck type's own, whose
  output is added to the type's card value (`Doppelgang.DeckNets.rate/3`), which is the same at every
  pick. A card nobody wants first can be welcome in the third pack of a deck that needs it, and a
  card everybody needs can wait if it tends to come back.

  It reads (`rows/5`) the card's worth against the rest of the pack and its general attributes, how
  many copies the pool holds and the pack has, how often and how late the seat has seen it in the
  packs passed to it, how the pool and the card reward each other's themes, where in the draft the
  pick is, and what the pool is made of. Only what the seat itself has looked at, and no names.

  Added to what it says is what its part says that reads every card by itself (`Doppelgang.CardNet`).

  A fresh network (`new/1`) adds nothing. `vary/3` gives a seat its own way of timing its picks for a
  whole draft; `fit/4` moves a network towards the drafts that went well (`Doppelgang.TimingLoop`).
  """

  import Nx.Defn

  alias Doppelgang.{Archetypes, Card, CardNet, CardRows, Cube, Net, PickModel, Synergy, Traits}

  @names ~w(worth cost cheap creature land colourless removal held here seen latest rewarded rewards
            pick pack1 pack2 pack3 progress creatures cheaps removals lands one)a ++
           ~w(rank_here gap_to_best gap_to_next better_here like_it_here still_to_come came_back wheels left_in_pack
              picks_left in_colours colours_off same_cost_held cheaper_held dearer_held playables playables_missing
              over_last_playable over_middle_playable held_copies_played rank_in_pool open_left open_right open_now
              passed_in_colour fixing_held settled second_colour colours_held key_card first_fresh
              same_role_held same_role_missing same_type_held equipment_held carriers_held)a ++
           Enum.map(Traits.names(), &:"card_#{&1}") ++
           Enum.map(Traits.names(), &:"pool_#{&1}") ++
           Enum.map(Synergy.fit_names(), &:"with_pool_#{&1}") ++
           ~w(set_worth set_top best_deck_worth best_deck_gap wins_alone set_answers off_pips fixing_for_it
              fixing_to_come castable_by_6 castable_by_8 castable_by_10 late_worth splashed_already bombs_held
              replaces_worth turning_worth denies_next gone_since gone_in_colours crowd_in_colours weakest_playable
              no_finisher no_early_plays fits_likely_pairs fits_second_deck sideboard_use copies_wanted
              best_passed_in_colour best_passed bomb_in_colours bomb_off_colour hybrid_or_free
              taken_at_usually strong_taken_at win_when_drawn win_when_late pick_mattered
              next_copy_worth stuck_usually)a
  @width length(@names)
  @max_pack 15
  @temperature 0.5

  @doc "The inputs' names, in order."
  def names, do: @names

  @doc "A network that adds nothing yet: its hidden units are drawn from `seed`, their weights are 0."
  def new(seed \\ 1) do
    units = units()
    zeros = Net.floats(List.duplicate(0.0, units))
    %{kind: :pick_timing, names: @names, w1: spread(units, seed), w2: zeros}
  end

  @doc "A network for an environment that begins from nothing: it reads the cards and what happened to them, not the inputs above."
  def raw, do: Map.put(new(), :raw, true)

  defp units, do: Doppelgang.NetSizes.units(:timing)

  # Random weights of `more` units, large enough for tanh to bend.
  @reach 3.4 / :math.sqrt(2)
  defp spread(more, seed) do
    more
    |> Net.spare(@width, seed)
    |> Net.list()
    |> Enum.map(&(&1 * @reach))
    |> Net.floats()
  end

  @doc "The network with its output weights moved at random by about `spread`: another way of timing picks."
  def vary(model, spread, seed) do
    rng = :rand.seed_s(:exsss, {seed, 29, 73})
    model = Net.pack(model)
    w2 = Net.list(model.w2)
    # (As far in all as the 24 units it once had were moved.)
    spread = spread * :math.sqrt(24 / max(length(w2), 24))

    {w2, _} =
      Enum.map_reduce(w2, rng, fn w, rng ->
        {x, rng} = :rand.normal_s(rng)
        {w + spread * x, rng}
      end)

    %{model | w2: Net.floats(w2)}
  end

  ## Inputs

  @doc """
  The inputs of each card of `pack` for a seat holding `pool`, which has looked at the packs `seen`
  before this one (cards or names, oldest first). `values` are the cards' ratings at this pick. `about`
  says what is known of the cards whatever is drafted (`Doppelgang.Draft.about/2`).
  """
  def rows(pack, pool, values, seen, pack_size, about \\ %{}) do
    worth = Enum.map(pack, &Map.get(values, &1.name, 0.0))
    middle = Enum.sum(worth) / max(length(worth), 1)
    held = Enum.frequencies_by(pool, & &1.name)
    here = Enum.frequencies_by(pack, & &1.name)
    taken = length(pool)
    round = min(div(taken, pack_size), 2)
    mine = Enum.map(pool, &traits/1)
    packs = for p <- seen, do: {MapSet.new(p, &name/1), pack_size - length(p)}
    count = max(length(packs), 1)
    {payoffs, enablers} = {themes(mine, :payoff), themes(mine, :enabler)}
    total = fn key -> Enum.sum(Enum.map(mine, & &1[key])) end
    seat = seat(pack, pool, worth, values, seen, pack_size)
    whole = whole(pool, about, seat)

    situation = [
      rem(taken, pack_size) / max(pack_size - 1, 1),
      flag(round == 0),
      flag(round == 1),
      flag(round == 2),
      taken / (3 * pack_size),
      total.(:creature) / 15,
      total.(:cheap) / 10,
      total.(:removal) / 5,
      total.(:land) / 10,
      1.0
    ]

    for {card, w} <- Enum.zip(pack, worth) do
      t = traits(card)
      met = for {names, at} <- packs, MapSet.member?(names, card.name), do: at

      [
        (w - middle) / 3,
        t.cost / 5,
        t.cheap,
        t.creature,
        t.land,
        t.colourless,
        t.removal,
        min(Map.get(held, card.name, 0), 15) / 5,
        here[card.name] / 4,
        length(met) / count,
        Enum.max(met, fn -> 0 end) / max(pack_size - 1, 1),
        min(dot(t.payoff, enablers) / 8, 2.0),
        min(dot(t.enabler, payoffs) / 8, 2.0)
        | situation
      ] ++
        more(card, w, seat) ++
        Traits.vector(card) ++ seat.whole ++ Synergy.fit(card, pool) ++ bomb(card, seat, whole)
    end
  end

  # The draft beyond the deck the seat is in: how good cards are in the set, what a splash would take, who is passed
  # what. Once for the whole pack.
  defp whole(pool, about, s) do
    set = about[:set] || %{}
    {mean, spread} = scale(set)
    z = fn name -> (Map.get(set, name, mean) - mean) / spread end
    playable = for {c, t, _} <- s.spells, t.colours -- s.main == [], do: {z.(c.name), t}

    order =
      s.spells
      |> Enum.flat_map(fn {_, t, _} -> t.colours end)
      |> Enum.frequencies()
      |> Enum.sort_by(&(-elem(&1, 1)))
      |> Enum.map(&elem(&1, 0))

    likely = order |> Enum.take(3) |> pairs()
    lands = for {c, %{land: true}, _} <- s.known, do: Card.land_colours(c)
    makers = for {c, %{land: false, ramps: true}, _} <- s.known, do: Card.land_colours(c)

    passed =
      for {names, took, round, _} <- s.looked,
          round == s.round,
          n <- names -- [took],
          Card.card?(n),
          do: {z.(n), Card.colours(Card.get(n))}

    fixing =
      for {names, _, _, 0} <- s.looked,
          n <- names,
          Card.card?(n),
          c = Card.get(n),
          Card.land?(c),
          length(Card.land_colours(c)) > 1,
          do: n

    # The same pack one time round the table earlier: what is gone from it.
    before = Enum.at(s.looked, length(pool) - 8)

    gone =
      case before do
        {names, _, round, at}
        when round == s.round and length(pool) >= 8 and at == s.pack_size - s.size - 8 ->
          names -- Enum.map(s.pack, fn {c, _} -> c.name end)

        _ ->
          []
      end

    %{
      z: z,
      ranked: Enum.map(set, fn {name, _} -> z.(name) end),
      best: about[:best] || %{},
      copies: about[:copies] || %{},
      place: about[:place],
      stats: Doppelgang.CardStats.get(about[:place]),
      playable: playable |> Enum.map(&elem(&1, 0)) |> Enum.sort(:desc),
      finishers: Enum.count(playable, fn {_, t} -> alone?(t) end),
      early: Enum.count(playable, fn {_, t} -> t.mv <= 2 end),
      bombs: Enum.count(s.spells, fn {c, _, _} -> z.(c.name) > 1.8 end),
      likely: likely,
      second: Enum.take(order, 1) ++ Enum.slice(order, 2, 1),
      lands: lands ++ makers,
      fixing_rate: length(fixing) / max(s.fresh, 1),
      passed: passed,
      gone: for(n <- gone, Card.card?(n), do: Card.colours(Card.get(n)))
    }
  end

  defp scale(set) when map_size(set) == 0, do: {0.0, 1.0}

  defp scale(set) do
    values = Map.values(set)
    n = length(values)
    mean = Enum.sum(values) / n
    {mean, max(:math.sqrt(Enum.sum(Enum.map(values, &((&1 - mean) ** 2))) / n), 1.0e-3)}
  end

  defp pairs(colours),
    do: for({a, i} <- Enum.with_index(colours), b <- Enum.drop(colours, i + 1), do: [a, b])

  # A card that can win a game nobody answers it in, by what it is.
  defp alone?(t),
    do:
      t.planeswalker or t.finisher >= 0.5 or (t.creature and t.power >= 5) or
        (t.creature and t.evasive and t.power >= 3) or t.makes_tokens_again or t.damage_again

  defp bomb(card, s, w) do
    t = Traits.of(card)
    z = w.z.(card.name)
    off = t.colours -- s.main
    symbols = Card.coloured_symbols(card)
    pips = Enum.count(symbols, &(List.wrap(&1) -- off != List.wrap(&1)))
    makes = Enum.count(w.lands, &(off != [] and off -- &1 == []))
    # A splash as decks are built: what makes the colour, and two or three basics for it.
    sources = makes + 2

    by = fn turn ->
      if off == [], do: 1.0, else: Doppelgang.Odds.at_least(pips, 40, sources, 6 + turn)
    end

    in_pair = fn pair -> if t.colours -- pair == [], do: 1, else: 0 end
    size = &max(length(&1), 1)
    shared = fn colours -> t.colours != [] and colours -- t.colours != colours end
    passed = for {x, colours} <- w.passed, shared.(colours), do: x
    # The cards the pool could play if one of its colours made way for the card's.
    with_new =
      for m <- s.main,
          do: Enum.count(s.spells, fn {_, o, _} -> o.colours -- [m | t.colours] == [] end)

    now = length(s.sorted)
    context = Doppelgang.CardModel.Context.named(w.place, card)
    seen = Map.get(w.stats, card.name, %{})
    bomb? = z > 1.8

    [
      z / 2,
      Enum.count(w.ranked, &(&1 < z)) / size.(w.ranked),
      Map.get(w.best, card.name, 0.0) / 3,
      (Map.get(w.best, card.name, 0.0) - z) / 3,
      flag(alone?(t)),
      context["among: answers_share"] || 0.0,
      pips / 3,
      makes / 5,
      min(w.fixing_rate * (2 - s.round) * 3, 10) / 10,
      by.(6),
      by.(8),
      by.(10),
      if(t.mv >= 5 or t.draws or t.x_cost, do: z / 2, else: 0.0),
      Enum.count(s.spells, fn {_, o, _} ->
        off != [] and off -- o.colours == [] and o.colours -- s.main != []
      end) / 5,
      w.bombs / 4,
      (z - Enum.at(w.playable, 22, -1.0)) / 3,
      (Enum.max(with_new, fn -> 0 end) - now) / 10,
      z / 2 * of_colours(s.flow.passed, t.colours),
      length(w.gone) / 8,
      Enum.count(w.gone, shared) / 8,
      1.0 -
        min(
          of_colours(if(rem(s.round, 2) == 0, do: s.flow.left, else: s.flow.right), s.main) * 2.5,
          1.0
        ),
      Enum.at(w.playable, min(22, max(length(w.playable) - 1, 0)), -1.0) / 2,
      flag(w.finishers == 0),
      max(4 - w.early, 0) / 4,
      Enum.sum(Enum.map(w.likely, in_pair)) / size.(w.likely),
      if(w.second == [], do: 0.0, else: in_pair.(w.second) * 1.0),
      flag(t.hits_artifact) * (context["among: artifacts_share"] || 0.0) +
        flag(t.hits_enchantment) * (context["among: enchantments_share"] || 0.0),
      if(t.legendary,
        do: -Enum.count(s.known, fn {c, _, _} -> c.name == card.name end) / 2,
        else: 0.0
      ),
      Enum.max(passed, fn -> -1.0 end) / 2,
      w.passed |> Enum.map(&elem(&1, 0)) |> Enum.max(fn -> -1.0 end) |> Kernel./(2),
      flag(bomb? and off == []),
      flag(bomb? and off != []),
      flag(t.cheaper or t.colours == []),
      Map.get(seen, :taken_at, 0.0),
      Map.get(seen, :strong_taken_at, 0.0),
      Map.get(seen, :drawn, 0.0),
      Map.get(seen, :late, 0.0),
      Map.get(seen, :mattered, 0.0),
      Map.get(w.copies, card.name, 0.0) *
        Enum.count(s.known, fn {c, _, _} -> c.name == card.name end),
      Map.get(seen, :stuck, 0.0)
    ]
    |> Enum.map(&(&1 * 1.0))
  end

  # What the pick is about beyond the single card, once for the whole pack.
  defp seat(pack, pool, worth, values, seen, pack_size) do
    known = for c <- pool, do: {c, Traits.of(c), Map.get(values, c.name, 0.0)}
    spells = Enum.reject(known, fn {_, t, _} -> t.land end)
    by_colour = for {_, t, _} <- spells, c <- t.colours, do: c
    order = by_colour |> Enum.frequencies() |> Enum.sort_by(&(-elem(&1, 1)))
    main = order |> Enum.take(2) |> Enum.map(&elem(&1, 0))
    playable = for {_, t, w} = k <- spells, t.colours -- main == [], do: {k, w}
    sorted = playable |> Enum.map(&elem(&1, 1)) |> Enum.sort(:desc)
    taken = length(pool)
    round = div(taken, pack_size)
    share = fn n -> if by_colour == [], do: 0.0, else: n / length(by_colour) end

    # Each earlier pack with the card taken from it and the round it was in; a neighbour's packs come from the left
    # in the first and third round, from the right in the second.
    looked =
      seen
      |> Enum.with_index()
      |> Enum.zip(Enum.reverse(pool))
      |> Enum.map(fn {{p, i}, took} ->
        {Enum.map(p, &name/1), took.name, div(i, pack_size), pack_size - length(p)}
      end)

    %{
      ranked: Enum.sort(worth, :desc),
      pack: Enum.map(pack, &{&1, Traits.of(&1)}),
      size: length(pack),
      left: 3 * pack_size - taken,
      round: round,
      pack_size: pack_size,
      looked: looked,
      fresh: Enum.count(looked, fn {_, _, _, at} -> at == 0 end),
      seen_names: looked |> Enum.flat_map(&elem(&1, 0)) |> Enum.frequencies(),
      fresh_names: for({p, _, _, 0} <- looked, n <- p, do: n) |> Enum.frequencies(),
      known: known,
      spells: spells,
      main: main,
      sorted: sorted,
      last: Enum.at(sorted, 22, 0.0),
      middle: Enum.at(sorted, div(length(sorted), 2), 0.0),
      settled: share.(order |> Enum.take(2) |> Enum.map(&elem(&1, 1)) |> Enum.sum()),
      second: share.(order |> Enum.at(1, {nil, 0}) |> elem(1)),
      colours: length(order),
      flow: flow(looked, values),
      whole: pool |> Traits.total() |> Enum.map(&(&1 / max(taken, 1)))
    }
  end

  # How much worth was left in each colour in the packs from the left, from the right and in this round, for packs
  # others had already picked from; and how much was passed on.
  defp flow(looked, values) do
    for {names, took, round, at} <- looked,
        n <- names,
        Card.card?(n),
        reduce: %{left: %{}, right: %{}, passed: %{}} do
      acc ->
        worth = max(Map.get(values, n, 0.0), 0.0)
        from = if rem(round, 2) == 0, do: :left, else: :right

        for c <- Card.colours(Card.get(n)), reduce: acc do
          acc ->
            acc = if at >= 3, do: update_in(acc, [from, c], &((&1 || 0.0) + worth)), else: acc
            if n == took, do: acc, else: update_in(acc, [:passed, c], &((&1 || 0.0) + worth))
        end
    end
  end

  defp more(card, w, s) do
    t = Traits.of(card)
    better = Enum.count(s.ranked, &(&1 > w))
    best = hd(s.ranked)
    next = Enum.at(s.ranked, better + 1, w)
    role = fn t -> {t.creature, t.removal, t.counterspell, t.equipment, t.draws} end
    like = Enum.count(s.pack, fn {_, o} -> not o.land and role.(o) == role.(t) end) - 1
    copies = Map.get(s.fresh_names, card.name, 0) / max(s.fresh, 1)
    fresh_left = (2 - s.round) * 8
    held = for {_, o, x} <- s.spells, role.(o) == role.(t), do: x
    cost = fn keep? -> Enum.count(s.spells, fn {_, o, _} -> keep?.(o.mv) end) end
    open = fn side -> of_colours(s.flow[side], t.colours) end
    types = t.subtypes

    # Of the times the card was in a pack late enough to have gone round, against those it was seen at all.
    late = Enum.count(s.looked, fn {p, _, _, at} -> at >= 8 and card.name in p end)
    met = Enum.count(s.looked, fn {p, _, _, _} -> card.name in p end)

    [
      better / max(s.size, 1),
      (best - w) / 3,
      (w - next) / 3,
      better / 8,
      like / 5,
      min(copies * fresh_left, 20) / 10,
      if(met == 0, do: 0.0, else: late / met),
      flag(s.size > 8 and better >= 8),
      s.size / s.pack_size,
      s.left / (3 * s.pack_size),
      flag(t.colours -- s.main == []),
      length(t.colours -- s.main),
      cost.(&(&1 == t.mv)) / 5,
      cost.(&(&1 < t.mv)) / 23,
      cost.(&(&1 > t.mv)) / 23,
      length(s.sorted) / 23,
      max(23 - length(s.sorted), 0) / max(s.left, 1),
      (w - s.last) / 3,
      (w - s.middle) / 3,
      Enum.count(s.known, fn {c, _, _} -> c.name == card.name end) / 5,
      Enum.count(s.sorted, &(&1 > w)) / 23,
      open.(:left),
      open.(:right),
      if(rem(s.round, 2) == 0, do: open.(:left), else: open.(:right)),
      open.(:passed),
      Enum.count(s.known, fn {_, o, _} -> o.land and o.fixes > 0 end) / 5,
      s.settled,
      s.second,
      s.colours / 5,
      flag(w - s.middle > 1.5),
      flag(s.size == s.pack_size),
      length(held) / 10,
      flag(held == []),
      Enum.count(s.spells, fn {_, o, _} ->
        types != [] and o.subtypes -- o.subtypes -- types != []
      end) / 10,
      Enum.count(s.spells, fn {_, o, _} -> o.equipment or o.aura end) / 5,
      Enum.count(s.spells, fn {_, o, _} -> o.creature end) / 15
    ]
    |> Enum.map(&(&1 * 1.0))
  end

  # A colour's share of what was seen, on average over the card's colours.
  defp of_colours(_flow, []), do: 0.0

  defp of_colours(flow, colours) do
    total = max(Enum.sum(Map.values(flow)), 1.0e-6)
    Enum.sum(for c <- colours, do: Map.get(flow, c, 0.0) / total) / length(colours)
  end

  defp name(%{name: name}), do: name
  defp name(name), do: name

  defp themes(traits, key),
    do: Enum.reduce(traits, %{}, fn t, acc -> Map.merge(acc, t[key], fn _, a, b -> a + b end) end)

  defp dot(a, b), do: Enum.reduce(a, 0.0, fn {k, x}, sum -> sum + x * Map.get(b, k, 0.0) end)

  # What the inputs need of a card, worked out once per card.
  defp traits(%Card{} = card) do
    key = {__MODULE__, card.name}

    with nil <- :persistent_term.get(key, nil) do
      land? = Card.land?(card)
      faces = if land?, do: [], else: Archetypes.features(card).faces

      best = fn part ->
        Enum.reduce(faces, %{}, &Map.merge(&2, &1[part], fn _, a, b -> max(a, b) end))
      end

      cost = if land?, do: 0, else: Card.mana_value(card)

      traits = %{
        cost: cost,
        cheap: flag(not land? and cost <= 2),
        creature: flag(:creature in card.types),
        land: flag(land?),
        colourless: flag(not land? and Cube.colours(card) == []),
        removal: min(Map.get(best.(:roles), :removal, 0.0) * 1.0, 1.0),
        payoff: best.(:payoff),
        enabler: best.(:enabler)
      }

      :persistent_term.put(key, traits)
      traits
    end
  end

  defp flag(true), do: 1.0
  defp flag(false), do: 0.0

  @doc "What `model` adds to each card's value, for the inputs of `rows/5`."
  def score(_model, []), do: []

  def score(%{raw: true}, rows), do: Enum.map(rows, fn _ -> 0.0 end)

  def score(model, rows) do
    packed_score(model, Net.floats(rows), length(rows))
  end

  defp packed_score(model, rows, count) do
    model = Net.pack(model)
    units = div(byte_size(model.w2), 4)
    net = {<<>>, <<>>, model.w1, <<>>, model.w2, <<>>, <<>>}
    Doppelgang.Native.run(rows, count, {@width, units, 1}, 1, 0.0, net)
  end

  @doc """
  What the types' networks `[{model, p}]` add together to the cards of `rows`, each by its share `p`. `look` gives what the seat
  sees (`Doppelgang.CardRows.sight/4`) to those that read single cards.
  """
  def added(models, rows, look \\ nil) do
    models
    |> Enum.map(fn {model, p} ->
      said = score(model, rows)

      said =
        if look != nil and CardNet.on?(model),
          do:
            Enum.zip_with(
              said,
              CardNet.says(model, CardRows.pick(look.(), CardNet.about(model))),
              &(&1 + &2)
            ),
          else: said

      Enum.map(said, &(&1 * p))
    end)
    |> Enum.zip_with(&Enum.sum/1)
  end

  ## Learning

  @doc """
  What a pick teaches (`%{rows:, base:, label:}`: the inputs of a pack's cards, their scores without this
  network, which was taken) in the compact form `data/1` puts together.
  """
  def pack(%{rows: rows, base: base, label: label}) do
    missing = @max_pack - length(rows)
    zeros = :binary.copy(<<0.0::float-32-native>>, missing * @width)
    never = :binary.copy(<<-1.0e6::float-32-native>>, missing)

    {IO.iodata_to_binary([for(row <- rows, x <- row, do: <<x::float-32-native>>), zeros]),
     IO.iodata_to_binary([for(x <- base, do: <<x::float-32-native>>), never]), label}
  end

  @doc "Packed picks (`pack/1`) as the tensors `fit/4` learns from."
  def data(picks) do
    n = length(picks)

    join = fn at ->
      picks |> Enum.map(&elem(&1, at)) |> IO.iodata_to_binary() |> Nx.from_binary(:f32)
    end

    {Nx.reshape(join.(0), {n, @max_pack, @width}), Nx.reshape(join.(1), {n, @max_pack}),
     Nx.tensor(Enum.map(picks, &elem(&1, 2)), type: :s64)}
  end

  @doc """
  `model` moved by the picks of `data` (`data/1`), each as much as its weight says (-1 to 1): towards what a good draft
  took, away from what a bad one did, otherwise staying with what it said before. Options: `:held` (`{data, weights}` that
  choose the epoch, the beginning among them), `:epochs` (20), `:rate` (0.0005), `:batch` (512), `:seed`.
  """
  def fit(model, data, weights, opts \\ [])

  # (Its part learns by itself, `Doppelgang.TimingLoop`.)
  def fit(%{raw: true} = model, _data, _weights, _opts), do: model

  def fit(model, data, weights, opts) do
    n = length(weights)
    epochs = Keyword.get(opts, :epochs, 20)
    batch = min(Keyword.get(opts, :batch, 512), n)
    rate = Keyword.get(opts, :rate, 0.0005)
    model = Net.pack(model)

    params = %{
      w1: model.w1 |> Nx.from_binary(:f32) |> Nx.reshape({:auto, @width}),
      w2: Nx.from_binary(model.w2, :f32)
    }

    start = params
    zeros = Map.new(params, fn {k, p} -> {k, Nx.broadcast(0.0, Nx.shape(p))} end)
    data = weighed(params, data, weights)

    judge =
      case opts[:held] do
        nil ->
          fn _ -> nil end

        {held, of} ->
          held = weighed(params, held, of)
          fn p -> Nx.to_number(nll(p, held)) end
      end

    :rand.seed(:exsss, {Keyword.get(opts, :seed, 1), 31, 79})

    {last, _, _, _, {best, loss}} =
      for _ <- 1..epochs//1, reduce: {params, zeros, zeros, 0, {params, judge.(params)}} do
        {p, m, v, t, best} ->
          {p, m, v, t} =
            0..(n - 1)
            |> Enum.shuffle()
            |> Enum.chunk_every(batch, batch, :discard)
            |> Enum.reduce({p, m, v, t}, fn ids, {p, m, v, t} ->
              {p, m, v} = step(p, m, v, start, data, Nx.tensor(ids), t + 1.0, rate)
              {p, m, v, t + 1}
            end)

          now = judge.(p)
          {p, m, v, t, if(now != nil and now < elem(best, 1), do: {p, now}, else: best)}
      end

    params = if loss == nil, do: last, else: best
    Net.rounded(%{model | w1: Nx.to_binary(params.w1), w2: Nx.to_binary(params.w2)})
  end

  @doc "How far `model` is from saying what `start`, moved by the picks of `data` as `fit/4` moves it, would say: what a fit makes smaller."
  def miss(model, start, data, weights) do
    [params, was] =
      for m <- [model, start] do
        m = Net.pack(m)
        w1 = m.w1 |> Nx.from_binary(:f32) |> Nx.reshape({:auto, @width})
        %{w1: w1, w2: Nx.from_binary(m.w2, :f32)}
      end

    Nx.to_number(nll(params, weighed(was, data, weights)))
  end

  # The picks with what to say of each pack, from what the network says of it now (`PickModel.moved/3`).
  defp weighed(params, {rows, base, label}, weights),
    do:
      {rows, base,
       PickModel.moved(chances(params, rows, base), label, Nx.tensor(weights, type: :f32))}

  defnp chances(params, rows, base) do
    z = scored(params, rows, base)
    e = Nx.exp(z - Nx.reduce_max(z, axes: [1], keep_axes: true))
    e / Nx.sum(e, axes: [1], keep_axes: true)
  end

  defnp scored(params, rows, base) do
    added = rows |> Nx.dot(Nx.transpose(params.w1)) |> Nx.tanh() |> Nx.dot(params.w2)
    (base + added) / @temperature
  end

  defnp nll(params, {rows, base, target}) do
    z = scored(params, rows, base)
    top = Nx.reduce_max(z, axes: [1], keep_axes: true)
    all = Nx.log(Nx.sum(Nx.exp(z - top), axes: [1], keep_axes: true)) + top
    Nx.mean(Nx.sum(target * (all - z), axes: [1]))
  end

  defnp step(params, m, v, start, {rows, base, target}, ids, t, rate) do
    batch = {Nx.take(rows, ids), Nx.take(base, ids), Nx.take(target, ids)}

    # Held loosely to where it began, so one round of drafts can't throw it far.
    grads =
      grad(params, fn p ->
        nll(p, batch) + 0.001 * (Nx.sum((p.w1 - start.w1) ** 2) + Nx.sum((p.w2 - start.w2) ** 2))
      end)

    PickModel.adam(params, grads, m, v, t, rate)
  end

  @doc "What `model` says without its part of picks (`pack/1`): of each pack the scores the cards had and what it adds, a list each."
  def plain_scores(model, picks) do
    for {rows, base, _} <- picks do
      base = for <<x::float-32-native <- base>>, x > -1.0e5, do: x
      count = length(base)

      added =
        if CardNet.raw?(model),
          do: List.duplicate(0.0, count),
          else: packed_score(model, binary_part(rows, 0, 4 * @width * count), count)

      Enum.zip_with(base, added, &(&1 + &2))
    end
  end

  @doc "What the scores are multiplied by to be log-odds."
  def sharpness, do: 1 / @temperature

  ## Files

  def save(model, path) do
    Net.write(path, CardNet.bare(model))
  end

  @doc "A saved network, reading today's inputs (`current/1`)."
  def load(path) do
    path |> Net.read!() |> current()
  end

  @doc """
  `model` in today's shape, saying what it said: reading today's inputs (`names/0`), each in its place, those it never
  read with weight 0, with as many hidden units as there are now.
  """
  def current(%{names: @names} = model) do
    model = Net.pack(model)
    more = units() - div(byte_size(model.w2), 4)

    if more <= 0,
      do: model,
      else: %{
        model
        | w1: model.w1 <> spread(more, 43),
          w2: model.w2 <> :binary.copy(<<0.0::float-32-native>>, more)
      }
  end

  def current(%{names: names} = model) do
    [] = names -- @names
    at = names |> Enum.with_index() |> Map.new()
    k = length(names)

    rows =
      for <<row::binary-size(k * 4) <- Net.floats(model.w1)>>,
          row = List.to_tuple(Net.list(row)) do
        for n <- @names, do: if(i = at[n], do: elem(row, i), else: 0.0)
      end

    current(%{model | names: @names, w1: Net.floats(rows)})
  end
end
