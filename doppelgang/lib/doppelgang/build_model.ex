defmodule Doppelgang.BuildModel do
  @moduledoc """
  Deckbuilding that knows each archetype of a format
  (`Doppelgang.ArchetypeModel`), learned from what top 17Lands drafters built.

  A network (`Doppelgang.BuildModel.Net`) gives P(card is in the maindeck | card, pool,
  archetype): shared layers over the card's mechanics and the pool's composition, with
  output weights of its own per archetype. Per archetype it also keeps what its human decks
  looked like (`targets/2`): creatures, curve, lands, splash rate, colour pairs.

  `build/4` chooses the archetype (the top few by the pool's mixture, kept by how much of the
  model's probability the deck holds), then colours (a pair, or a pair with a splash where
  that archetype splashes) and ~23 non-land cards by the model under the archetype's creature
  and curve limits, then fixing lands and basics by pips. It returns the map
  `Doppelgang.Deckbuilder.build/3` does (plus `:archetype`).

      model = Doppelgang.BuildModel.load("fdn")
      Doppelgang.Deckbuilder.build(pool, values, archetype_model: model)

  `mix doppelgang.build_model train FDN` trains and saves the model.
  """

  alias Doppelgang.{ArchetypeModel, Card, Cube, Deckbuilder}
  alias Doppelgang.BuildModel.{Features, Net}

  @colours [:W, :U, :B, :R, :G]
  @basics %{W: "Plains", U: "Island", B: "Swamp", R: "Mountain", G: "Forest"}

  defstruct [:set, :params, :targets, :am]

  @doc "The path of a set's saved model."
  def path(set), do: Path.join([:code.priv_dir(:doppelgang), "build_models", "#{set}.etf"])

  @doc "A model from trained `params` and per-archetype `targets` (see `targets/2`)."
  def new(set, am, params, targets),
    do: %__MODULE__{set: set, am: am, params: params, targets: targets}

  @doc "Saves the model (its archetype model is saved apart and loaded again by `load/1`)."
  def save(%__MODULE__{} = model, path \\ nil) do
    path = path || path(model.set)
    File.mkdir_p!(Path.dirname(path))

    blob = %{
      set: model.set,
      params:
        Map.new(model.params, fn {k, t} -> {k, {Nx.shape(t), Nx.type(t), Nx.to_binary(t)}} end),
      targets: model.targets
    }

    File.write!(path, :erlang.term_to_binary(blob))
    path
  end

  @doc "Loads a saved model by set name (`\"fdn\"`) or path, with its archetype model."
  def load(name_or_path) do
    path = if String.contains?(name_or_path, "/"), do: name_or_path, else: path(name_or_path)
    blob = path |> File.read!() |> :erlang.binary_to_term()

    params =
      Map.new(blob.params, fn {k, {shape, type, bin}} ->
        {k, bin |> Nx.from_binary(type) |> Nx.reshape(shape)}
      end)

    new(blob.set, ArchetypeModel.load(blob.set), params, blob.targets)
  end

  ## Training

  @doc """
  Trains on `rows` (`Doppelgang.BuildModel.Data.dataset/3`, the rows not held out are used)
  with card `values`. Options as `Doppelgang.BuildModel.Net.train/3`.
  """
  def train(set, %ArchetypeModel{} = am, rows, values, opts \\ []) do
    rows = Enum.reject(rows, & &1.held)
    infos = Features.infos(am, rows |> Enum.flat_map(&Map.keys(&1.pool)), values)
    names = infos |> Map.keys() |> Enum.sort()
    tindex = names |> Enum.with_index() |> Map.new()

    samples =
      rows
      |> Task.async_stream(&samples(&1, am, infos, tindex),
        max_concurrency: 3,
        timeout: :infinity,
        ordered: false
      )
      |> Enum.flat_map(fn {:ok, s} -> s end)

    data = %{
      table: Nx.tensor(Enum.map(names, &infos[&1].mech), type: :f32),
      tidx: Nx.tensor(Enum.map(samples, &elem(&1, 0)), type: :s32),
      s: Nx.tensor(Enum.map(samples, &elem(&1, 1)), type: :f32),
      a: Nx.tensor(Enum.map(samples, &elem(&1, 2)), type: :s32),
      y: Nx.tensor(Enum.map(samples, &elem(&1, 3)), type: :f32)
    }

    params = Net.train(data, am.k, opts)
    new(set, am, params, targets(rows, am))
  end

  defp samples(row, am, infos, tindex) do
    pool = Features.pool(infos, row.pool)
    {_, items} = pool
    mix = ArchetypeModel.pool_mixture(am, row.pool)
    pair = Features.pair_colours(Enum.at(am.archetypes, row.arch).pair)
    scalars = Features.rows(pool, row.arch, pair, Enum.at(mix, row.arch))

    for {{info, j}, s} <- Enum.zip(items, scalars) do
      {tindex[info.name], s, row.arch,
       if(Map.get(row.deck, info.name, 0) >= j, do: 1.0, else: 0.0)}
    end
  end

  @doc """
  What the human decks of each archetype looked like: `%{archetype => %{n, creatures: {mean,
  sd}, lands: mean (all lands), duals: mean nonbasic lands, buckets: [{mean, sd}] (cards of
  mana value up to 2, 3, 4, 5+), splash_rate, splash_cards: mean cards of the splash colour
  in a splashing deck, pairs: %{"WB" => share}}}`. Archetypes with under 30 decks use all.
  """
  def targets(rows, %ArchetypeModel{} = am) do
    stats = Enum.map(rows, &deck_stats/1)
    all = summarise(Enum.zip(rows, stats))
    by = Enum.group_by(Enum.zip(rows, stats), fn {r, _} -> r.arch end)

    Map.new(0..(am.k - 1), fn a ->
      pairs = Map.get(by, a, [])
      {a, if(length(pairs) >= 30, do: summarise(pairs), else: all)}
    end)
  end

  defp deck_stats(row) do
    {lands, spells} = Enum.split_with(row.deck, fn {name, _} -> Cube.land?(Card.get(name)) end)
    spell_cards = Enum.map(spells, fn {name, n} -> {Card.get(name), n} end)

    main =
      row.colours |> String.graphemes() |> Enum.map(&Features.pair_colours/1) |> List.flatten()

    count = fn pred -> for({c, n} <- spell_cards, pred.(c), do: n) |> Enum.sum() end

    %{
      creatures: count.(&Cube.creature?/1),
      spells: count.(fn _ -> true end),
      buckets: for(b <- 0..3, do: count.(&(Features.bucket_of(Card.mana_value(&1)) == b))),
      duals: lands |> Enum.map(&elem(&1, 1)) |> Enum.sum(),
      splash_cards: count.(fn c -> Enum.any?(Card.colours(c), &(&1 not in main)) end),
      splash: row.splash != "",
      pair: row.colours |> String.graphemes() |> Enum.sort() |> Enum.join()
    }
  end

  defp summarise(pairs) do
    stats = Enum.map(pairs, &elem(&1, 1))
    n = max(length(stats), 1)
    mean = fn f -> Enum.sum(Enum.map(stats, f)) / n end

    ms = fn f ->
      m = mean.(f)
      {m, :math.sqrt(Enum.sum(Enum.map(stats, fn s -> (f.(s) - m) ** 2 end)) / n)}
    end

    splashing = Enum.filter(stats, & &1.splash)

    %{
      n: length(stats),
      creatures: ms.(& &1.creatures),
      lands: mean.(&(40 - &1.spells)),
      duals: mean.(& &1.duals),
      buckets: for(b <- 0..3, do: ms.(&Enum.at(&1.buckets, b))),
      splash_rate: length(splashing) / n,
      splash_cards:
        if(splashing == [],
          do: 2.0,
          else: Enum.sum(Enum.map(splashing, & &1.splash_cards)) / length(splashing)
        ),
      pairs: stats |> Enum.frequencies_by(& &1.pair) |> Map.new(fn {p, c} -> {p, c / n} end)
    }
  end

  ## Probabilities

  @doc """
  P(in the maindeck) of each item (one copy of a non-land card) of `pool` (a `%{name => count}`
  map or list of names) for archetype `a`: `[{name, copy, p}]`. `values` are the card ratings.
  """
  def probabilities(%__MODULE__{} = model, pool, a, values) do
    counts = if is_map(pool), do: pool, else: Enum.frequencies(pool)
    infos = Features.infos(model.am, Map.keys(counts), values)
    ctx = Features.pool(infos, counts)
    mix = ArchetypeModel.pool_mixture(model.am, counts)
    item_probabilities(model, ctx, a, Enum.at(mix, a))
  end

  defp item_probabilities(_model, {_, []}, _a, _mix), do: []

  defp item_probabilities(model, {_, items} = ctx, a, mix_a) do
    pair = Features.pair_colours(Enum.at(model.am.archetypes, a).pair)
    s = Nx.tensor(Features.rows(ctx, a, pair, mix_a), type: :f32)
    mech = Nx.tensor(Enum.map(items, fn {i, _} -> i.mech end), type: :f32)
    ids = Nx.broadcast(Nx.tensor(a, type: :s32), {length(items)})
    ps = Net.probabilities(model.params, mech, s, ids)
    for {{info, j}, p} <- Enum.zip(items, ps), do: {info, j, p}
  end

  ## Building

  @doc """
  Builds a deck from `pool` (`Doppelgang.Card`s) with `values` (the card ratings the model
  reads as a feature). Options: `:tries` (3) archetypes to build and compare, `:archetype`
  to build that archetype only.
  """
  def build(%__MODULE__{} = model, pool, values, opts \\ []) do
    {spell_pool, land_pool} = Enum.split_with(pool, &(not Cube.land?(&1)))
    counts = spell_pool |> Enum.map(& &1.name) |> Enum.frequencies()
    infos = Features.infos(model.am, Map.keys(counts), values)
    ctx = Features.pool(infos, counts)
    mix = ArchetypeModel.pool_mixture(model.am, counts)

    candidates =
      case opts[:archetype] do
        nil ->
          mix
          |> Enum.with_index()
          |> Enum.sort_by(&elem(&1, 0), :desc)
          |> Enum.take(Keyword.get(opts, :tries, 3))

        a ->
          [{Enum.at(mix, a), a}]
      end

    candidates
    |> Enum.map(fn {m, a} -> build_for(model, ctx, land_pool, a, m) end)
    |> Enum.max_by(& &1.score)
    |> Map.delete(:score)
  end

  defp build_for(model, ctx, land_pool, a, mix_a) do
    t = model.targets[a]
    items = item_probabilities(model, ctx, a, mix_a)
    n_lands = t.lands |> round() |> max(16) |> min(17)
    n_spells = 40 - n_lands

    best =
      items
      |> colour_sets(t)
      |> Enum.map(fn {main, splash} ->
        {spells, score} = choose(items, main, splash, t, n_spells)
        bonus = 3.0 * Map.get(t.pairs, main |> Enum.sort() |> Enum.join(), 0.0)
        {score + bonus - if(splash == nil, do: 0.0, else: 0.8), main, splash, spells}
      end)
      |> Enum.max_by(&elem(&1, 0))

    {score, main, splash, spells} = best

    deck =
      mana(
        spells,
        main,
        splash,
        land_pool,
        t,
        n_lands,
        Map.new(items, fn {i, _, p} -> {i.name, p} end)
      )

    Map.merge(deck, %{archetype: a, score: score + 3.0 * mix_a})
  end

  # Colour sets to try: every pair and every single colour, and each pair with a splash colour
  # where the archetype's decks splash.
  defp colour_sets(_items, t) do
    pairs = for(a <- @colours, b <- @colours, a < b, do: [a, b]) ++ Enum.map(@colours, &[&1])
    plain = Enum.map(pairs, &{&1, nil})

    if t.splash_rate >= 0.1 do
      plain ++ for(p <- pairs, length(p) == 2, c <- @colours -- p, do: {p, c})
    else
      plain
    end
  end

  # The best `n` items playable in `main` (with up to a few single-pip cards of `splash`),
  # greedily by probability under the archetype's creature and curve limits, then repaired
  # towards its minimum creatures and cheap cards. `{items, summed probability}`.
  defp choose(items, main, splash, t, n) do
    ok = [splash | main]

    playable =
      items
      |> Enum.filter(fn {i, _, _} -> Enum.all?(i.colours, &(&1 in ok)) end)
      |> Enum.reject(fn {i, _, _} -> splash && splash_pips(i, splash) > 1 end)
      |> Enum.sort_by(fn {_, _, p} -> -p end)

    splash_max = t.splash_cards |> round() |> max(1) |> min(4)
    {cmin, cmax} = limits(t.creatures)
    caps = for {m, sd} <- t.buckets, do: ceil(m + 1.5 * sd)
    [cheap_min | _] = for {m, sd} <- t.buckets, do: floor(m - sd)

    state = %{chosen: [], creatures: 0, splash: 0, buckets: %{}}

    state =
      Enum.reduce(playable, state, fn item, st ->
        if length(st.chosen) < n and fits?(item, st, splash, splash_max, cmax, caps),
          do: add(st, item, splash),
          else: st
      end)

    chosen =
      repair(state.chosen, playable, n, cmin, max(cheap_min, 0), splash, splash_max, cmax, caps)

    chosen = chosen ++ Enum.take(Enum.reject(playable, &(&1 in chosen)), n - length(chosen))
    {chosen, chosen |> Enum.map(&elem(&1, 2)) |> Enum.sum()}
  end

  defp limits({m, sd}), do: {max(floor(m - sd), 0), ceil(m + 1.5 * sd)}

  defp splash_pips(info, splash), do: Enum.count(info.card.mana_cost, &(&1 == splash))

  defp splashy?(info, splash), do: splash != nil and splash in info.colours

  defp bucket({i, _, _}), do: Features.bucket_of(i.mv)

  defp fits?({i, _, _} = item, st, splash, splash_max, cmax, caps) do
    (not splashy?(i, splash) or st.splash < splash_max) and
      (not i.creature or st.creatures < cmax) and
      Map.get(st.buckets, bucket(item), 0) < Enum.at(caps, bucket(item))
  end

  defp add(st, {i, _, _} = item, splash) do
    %{
      st
      | chosen: st.chosen ++ [item],
        creatures: st.creatures + if(i.creature, do: 1, else: 0),
        splash: st.splash + if(splashy?(i, splash), do: 1, else: 0),
        buckets: Map.update(st.buckets, bucket(item), 1, &(&1 + 1))
    }
  end

  # Swap the weakest chosen card that is not needed for the best unchosen card that is,
  # until the minimum creatures and cheap cards are met or nothing can be swapped.
  defp repair(chosen, playable, n, cmin, cheap_min, splash, splash_max, cmax, caps) do
    creatures = Enum.count(chosen, fn {i, _, _} -> i.creature end)
    cheap = Enum.count(chosen, &(bucket(&1) == 0))

    need =
      cond do
        creatures < cmin -> fn {i, _, _} -> i.creature end
        cheap < cheap_min -> fn item -> bucket(item) == 0 end
        true -> nil
      end

    with true <- need != nil and length(chosen) <= n,
         pick when pick != nil <-
           Enum.find(playable, fn item -> item not in chosen and need.(item) end),
         out when out != nil <-
           chosen
           |> Enum.reject(need)
           |> Enum.sort_by(&elem(&1, 2))
           |> Enum.find(fn item -> keeps_minimums?(chosen, item, cmin, cheap_min) end),
         true <- splash_ok?(chosen -- [out], pick, splash, splash_max) do
      repair(
        List.delete(chosen, out) ++ [pick],
        playable,
        n,
        cmin,
        cheap_min,
        splash,
        splash_max,
        cmax,
        caps
      )
    else
      _ -> chosen
    end
  end

  defp keeps_minimums?(chosen, out, cmin, cheap_min) do
    rest = chosen -- [out]
    creatures = fn list -> Enum.count(list, fn {i, _, _} -> i.creature end) end
    cheap = fn list -> Enum.count(list, &(bucket(&1) == 0)) end

    creatures.(rest) >= min(cmin, creatures.(chosen)) and
      cheap.(rest) >= min(cheap_min, cheap.(chosen))
  end

  defp splash_ok?(rest, {i, _, _}, splash, splash_max) do
    not splashy?(i, splash) or
      Enum.count(rest, fn {o, _, _} -> splashy?(o, splash) end) < splash_max
  end

  ## Mana

  defp mana(chosen, main, splash, land_pool, t, n_lands, p_by_name) do
    spells = Enum.map(chosen, &elem(&1, 0).card)
    used = Enum.filter(@colours, fn c -> c in main or c == splash end)
    used = Enum.filter(used, fn c -> Enum.any?(spells, &(c in Card.colours(&1))) end)
    used = if used == [], do: main, else: used

    duals =
      land_pool
      |> Enum.map(fn l -> {l, Enum.count(Cube.fixing(l), &(&1 in used))} end)
      |> Enum.filter(fn {l, o} -> o >= 2 and length(Cube.fixing(l)) < 5 end)
      |> Enum.sort_by(fn {_, o} -> -o end)
      |> Enum.take(t.duals |> round() |> max(0) |> min(4))
      |> Enum.map(&elem(&1, 0))

    land_sources = Enum.flat_map(duals, fn l -> Enum.filter(Cube.fixing(l), &(&1 in used)) end)
    fixed = Map.new(used, fn c -> {c, Enum.count(land_sources, &(&1 == c)) * 1.0} end)
    basics_n = n_lands - length(duals)

    # A splash colour gets three sources however few basics its cards would earn.
    reserve =
      if splash in used do
        need = max(3 - round(fixed[splash]), 0)
        min(need, basics_n)
      else
        0
      end

    values = Map.new(p_by_name, fn {name, p} -> {name, p * 5.0} end)
    fixed2 = if reserve > 0, do: Map.update!(fixed, splash, &(&1 + reserve)), else: fixed
    basics = Deckbuilder.allocate_basics(basics_n - reserve, spells, fixed2, values)
    basics = if reserve > 0, do: Map.update!(basics, splash, &(&1 + reserve)), else: basics

    %{
      colours: used,
      spells: spells,
      lands: duals,
      basics:
        basics
        |> Enum.reject(fn {_, n} -> n == 0 end)
        |> Map.new(fn {c, n} -> {@basics[c], n} end)
    }
  end
end
