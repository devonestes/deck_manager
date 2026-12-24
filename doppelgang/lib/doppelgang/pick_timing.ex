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

  A fresh network (`new/1`) adds nothing. `vary/3` gives a seat its own way of timing its picks for a
  whole draft; `fit/4` moves a network towards the drafts that went well (`Doppelgang.TimingLoop`).
  """

  import Nx.Defn

  alias Doppelgang.{Archetypes, Card, Cube, PickModel, Synergy, Traits}

  @names ~w(worth cost cheap creature land colourless removal held here seen latest rewarded rewards
            pick pack1 pack2 pack3 progress creatures cheaps removals lands one)a ++
           ~w(rank_here gap_to_best gap_to_next better_here like_it_here still_to_come came_back wheels left_in_pack
              picks_left in_colours colours_off same_cost_held cheaper_held dearer_held playables playables_missing
              over_last_playable over_middle_playable held_copies_played rank_in_pool open_left open_right open_now
              passed_in_colour fixing_held settled second_colour colours_held key_card first_fresh
              same_role_held same_role_missing same_type_held equipment_held carriers_held)a ++
           Enum.map(Traits.names(), &:"card_#{&1}") ++
           Enum.map(Traits.names(), &:"pool_#{&1}") ++
           Enum.map(Synergy.fit_names(), &:"with_pool_#{&1}")
  @width length(@names)
  @hidden 24
  @max_pack 15
  @temperature 0.5

  @doc "The inputs' names, in order."
  def names, do: @names

  @doc "A network that adds nothing yet: its hidden units are drawn from `seed`, their weights are 0."
  def new(seed \\ 1) do
    rng = :rand.seed_s(:exsss, {seed, 23, 71})

    {w1, _} =
      Enum.map_reduce(1..@hidden, rng, fn _, rng ->
        Enum.map_reduce(1..@width, rng, fn _, rng ->
          {x, rng} = :rand.normal_s(rng)
          {3.4 / :math.sqrt(@width) * x, rng}
        end)
      end)

    %{kind: :pick_timing, names: @names, w1: w1, w2: List.duplicate(0.0, @hidden)}
  end

  @doc "The network with its output weights moved at random by about `spread`: another way of timing picks."
  def vary(model, spread, seed) do
    rng = :rand.seed_s(:exsss, {seed, 29, 73})

    {w2, _} =
      Enum.map_reduce(model.w2, rng, fn w, rng ->
        {x, rng} = :rand.normal_s(rng)
        {w + spread * x, rng}
      end)

    %{model | w2: w2}
  end

  ## Inputs

  @doc """
  The inputs of each card of `pack` for a seat holding `pool`, which has looked at the packs `seen`
  before this one (cards or names, oldest first). `values` are the cards' ratings at this pick.
  """
  def rows(pack, pool, values, seen, pack_size) do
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
      ] ++ more(card, w, seat) ++ Traits.vector(card) ++ seat.whole ++ Synergy.fit(card, pool)
    end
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
  def score(model, rows) do
    for x <- rows do
      model.w1
      |> Enum.zip_reduce(model.w2, 0.0, fn w, out, sum ->
        sum + out * :math.tanh(Enum.zip_reduce(w, x, 0.0, fn a, b, s -> s + a * b end))
      end)
    end
  end

  @doc "What the types' networks `[{model, p}]` add together to the cards of `rows`, each by its share `p`."
  def added(models, rows) do
    models
    |> Enum.map(fn {model, p} -> model |> score(rows) |> Enum.map(&(&1 * p)) end)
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
  `model` moved towards the picks of `data` (`data/1`), each as much as its weight says that drafter's
  way is worth following. Options: `:epochs` (20), `:rate` (0.003), `:batch` (512), `:seed`.
  """
  def fit(model, {rows, base, label}, weights, opts \\ []) do
    n = length(weights)
    epochs = Keyword.get(opts, :epochs, 20)
    batch = min(Keyword.get(opts, :batch, 512), n)
    rate = Keyword.get(opts, :rate, 0.003)
    params = %{w1: Nx.tensor(model.w1, type: :f32), w2: Nx.tensor(model.w2, type: :f32)}
    start = params
    zeros = Map.new(params, fn {k, p} -> {k, Nx.broadcast(0.0, Nx.shape(p))} end)
    data = {rows, base, label, Nx.tensor(weights, type: :f32)}
    :rand.seed(:exsss, {Keyword.get(opts, :seed, 1), 31, 79})

    {params, _, _, _} =
      for _ <- 1..epochs//1, reduce: {params, zeros, zeros, 0} do
        state ->
          0..(n - 1)
          |> Enum.shuffle()
          |> Enum.chunk_every(batch, batch, :discard)
          |> Enum.reduce(state, fn ids, {p, m, v, t} ->
            {p, m, v} = step(p, m, v, start, data, Nx.tensor(ids), t + 1.0, rate)
            {p, m, v, t + 1}
          end)
      end

    %{model | w1: Nx.to_list(params.w1), w2: Nx.to_list(params.w2)}
  end

  defnp nll(params, {rows, base, label, weight}) do
    added = rows |> Nx.dot(Nx.transpose(params.w1)) |> Nx.tanh() |> Nx.dot(params.w2)
    z = (base + added) / @temperature
    top = Nx.reduce_max(z, axes: [1], keep_axes: true)
    all = Nx.log(Nx.sum(Nx.exp(z - top), axes: [1])) + Nx.squeeze(top, axes: [1])
    took = z |> Nx.take_along_axis(Nx.new_axis(label, 1), axis: 1) |> Nx.squeeze(axes: [1])
    Nx.sum(weight * (all - took)) / Nx.sum(weight)
  end

  defnp step(params, m, v, start, {rows, base, label, weight}, ids, t, rate) do
    batch = {Nx.take(rows, ids), Nx.take(base, ids), Nx.take(label, ids), Nx.take(weight, ids)}

    # Held loosely to where it began, so one round of drafts can't throw it far.
    grads =
      grad(params, fn p ->
        nll(p, batch) + 0.001 * (Nx.sum((p.w1 - start.w1) ** 2) + Nx.sum((p.w2 - start.w2) ** 2))
      end)

    PickModel.adam(params, grads, m, v, t, rate)
  end

  ## Files

  def save(model, path) do
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, :erlang.term_to_binary(model, [:compressed]))
  end

  @doc "A saved network, reading today's inputs (`current/1`)."
  def load(path) do
    path |> File.read!() |> :erlang.binary_to_term() |> current()
  end

  @doc "`model` reading today's inputs (`names/0`), those it never read with weight 0 (new names go at the end)."
  def current(%{names: @names} = model), do: model

  def current(%{names: names} = model) do
    ^names = Enum.take(@names, length(names))
    more = List.duplicate(0.0, @width - length(names))
    %{model | names: @names, w1: Enum.map(model.w1, &(&1 ++ more))}
  end
end
