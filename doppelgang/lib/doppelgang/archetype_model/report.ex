defmodule Doppelgang.ArchetypeModel.Report do
  @moduledoc """
  Training, summarising and evaluating `Doppelgang.ArchetypeModel` on 17Lands decks.

  `run/2` trains a model on the decks of `%{names, decks}` (as `Doppelgang.SeventeenLands`
  writes them): by default on every deck outside the held-out 10% of drafts, each deck
  weighted by its wins and top players' decks counting double (`mode: :weighted`); `:all`
  weights decks equally and `:top` trains on top players' decks only.

  `summarise/5` gives, per archetype:

    * `colours` (share of its decks in each colour), `pair` (its main colours, a string) and
      `share` of decks
    * `mechanics`: the `Doppelgang.Mechanics` features its cards over-represent against all
      decks, `[{key, strength, lift}]`
    * `belongs`: cards with the highest lift (the archetype's probability of the card over
      the overall one), `[{name, lift, probability}]`, so commons and build-arounds both show
    * `success`: cards with the highest success contribution in the archetype,
      `[{name, contribution}]`
    * `pairs`: cards that appear together more often in the archetype's 7-win decks than in
      its other decks, `[{a, b, score, together_7win, together_other}]`
    * `win_rate`, `trophy_rate`: of the archetype's decks (weighted by membership)

  `evaluate/4` gives held-out log-likelihood per card against baselines, including the naive
  k-means types (`Doppelgang.SeventeenLands.Types`).
  """

  alias Doppelgang.ArchetypeModel
  alias Doppelgang.ArchetypeModel.{Data, Net}
  alias Doppelgang.SeventeenLands.Types

  @colour_letters ~w(W U B R G)
  @min_prob 0.004
  @eps 0.002

  @doc """
  Trains a model. Options: `:k` (20), `:mode` (`:weighted`), `:epochs` (30), `:seed`, and
  the options of `Doppelgang.ArchetypeModel.Net.train/5`. Returns `%{model, data, vocab,
  train_rows, held_rows, thetas}`.
  """
  def run(raw, opts \\ []) do
    vocab = Data.vocabulary(raw.names)
    d = Data.decks(raw, vocab)
    k = Keyword.get(opts, :k, 20)
    mode = Keyword.get(opts, :mode, :weighted)
    held = Nx.to_flat_list(d.held)
    top = Nx.to_flat_list(d.top)
    wins = Nx.to_flat_list(d.wins)
    top_t = List.to_tuple(top)

    train_rows = for {h, i} <- Enum.with_index(held), h == 0, do: i
    held_rows = for {h, i} <- Enum.with_index(held), h == 1, do: i

    train_rows =
      if mode == :top, do: Enum.filter(train_rows, &(elem(top_t, &1) == 1)), else: train_rows

    weight =
      cond do
        d.weights != nil ->
          d.weights

        true ->
          for {w, t} <- Enum.zip(wins, top),
              do: if(mode == :weighted, do: 0.5 + w / 7 + t, else: 1.0)
      end

    params =
      Net.train(
        vocab.matrix,
        d,
        train_rows,
        weight,
        opts |> Keyword.put_new(:epochs, 30) |> Keyword.put(:k, k)
      )

    thetas = thetas(params, vocab.matrix, d.ids)
    prior = thetas |> Nx.mean(axes: [0]) |> Nx.to_flat_list()

    archetypes =
      if Keyword.get(opts, :summarise, true) do
        summarise(params, vocab, d, thetas, prior)
        |> add_plays(Keyword.get(opts, :picks), d, vocab, thetas)
      else
        mass = Nx.sum(thetas, axes: [0])

        for {colour, j} <- Enum.with_index(colour_shares(thetas, d.colours, mass)),
            do: %{
              id: j,
              pair: pair_label(colour),
              colours: colour,
              share: Nx.to_number(mass[j]) / Nx.axis_size(thetas, 0)
            }
      end

    model =
      ArchetypeModel.new(Keyword.get(opts, :set, "fdn"), vocab, params, k, prior, archetypes)

    %{
      model: model,
      data: d,
      vocab: vocab,
      train_rows: train_rows,
      held_rows: held_rows,
      thetas: thetas
    }
  end

  @doc "The mixture `{n, k}` of every deck (the encoder sees the whole deck)."
  def thetas(params, f, ids) do
    n = Nx.axis_size(ids, 0)

    0..(n - 1)
    |> Enum.chunk_every(8192)
    |> Enum.map(fn rows ->
      chunk = Nx.slice_along_axis(ids, hd(rows), length(rows), axis: 0)
      mask = Nx.greater_equal(chunk, 0)
      Net.encode(params, f, Nx.max(chunk, 0), Nx.as_type(mask, :f32))
    end)
    |> Nx.concatenate()
  end

  # --- Plays when available ---------------------------------------------------------------

  @play_prior 5.0
  @play_min_pool 12

  # For drafters whose deck is mostly archetype k (`picks`: `%{names, drafts}` as
  # `Doppelgang.SeventeenLands.load_picks/2` writes), how often a card in their pool made the
  # maindeck: `[{name, smoothed rate, times in a pool}]`, smoothed towards the card's rate
  # over all those drafters and ranked by the rate's lower confidence bound.
  defp add_plays(archetypes, nil, _, _, _), do: archetypes

  defp add_plays(archetypes, %{names: names, drafts: drafts}, d, vocab, thetas) do
    index = vocab.cards |> Enum.with_index() |> Map.new()

    column =
      names
      |> Enum.map(&Map.get(index, Doppelgang.SeventeenLands.card_name(&1)))
      |> List.to_tuple()

    ids = d.ids |> Nx.to_list() |> List.to_tuple()
    games = d.games |> Nx.to_flat_list() |> List.to_tuple()
    best = Nx.argmax(thetas, axis: 1) |> Nx.to_flat_list() |> List.to_tuple()
    conf = Nx.reduce_max(thetas, axes: [1]) |> Nx.to_flat_list() |> List.to_tuple()

    row_of =
      d.draft_ids
      |> Enum.with_index()
      |> Enum.reduce(%{}, fn {id, i}, acc ->
        Map.update(acc, id, i, fn j -> if elem(games, i) > elem(games, j), do: i, else: j end)
      end)

    stats =
      for draft <- drafts, row = row_of[draft.draft_id], row != nil, elem(conf, row) >= 0.5 do
        pool =
          for {_, _, _, chosen} <- draft.picks,
              v = elem(column, chosen),
              v != nil,
              uniq: true,
              do: v

        deck = elem(ids, row) |> Enum.filter(&(&1 >= 0)) |> MapSet.new()
        {elem(best, row), for(v <- pool, do: {v, v in deck})}
      end

    global =
      Enum.reduce(stats, %{}, fn {_, cards}, acc ->
        Enum.reduce(cards, acc, fn {v, played}, a ->
          Map.update(a, v, {1, bool(played)}, fn {n, p} -> {n + 1, p + bool(played)} end)
        end)
      end)

    by_arch = Enum.group_by(stats, &elem(&1, 0), &elem(&1, 1))
    cards = List.to_tuple(vocab.cards)

    for a <- archetypes do
      per =
        by_arch
        |> Map.get(a.id, [])
        |> Enum.concat()
        |> Enum.reduce(%{}, fn {v, played}, acc ->
          Map.update(acc, v, {1, bool(played)}, fn {n, p} -> {n + 1, p + bool(played)} end)
        end)

      plays =
        for {v, {n, p}} <- per, n >= @play_min_pool do
          {gn, gp} = global[v]
          {elem(cards, v), (p + @play_prior * gp / gn) / (n + @play_prior), n}
        end

      # Ranked by a lower confidence bound, so a rate over many pools beats the same rate over few.
      bound = fn {_, r, n} -> r - :math.sqrt(r * (1 - r) / (n + @play_prior)) end
      Map.put(a, :plays, plays |> Enum.sort_by(&(-bound.(&1))) |> Enum.take(8))
    end
  end

  defp bool(true), do: 1
  defp bool(false), do: 0

  @doc """
  How peaked the decks' mixtures are: quantiles of each deck's top archetype weight (all
  decks, and top players' two-colour decks), and the share of top players' two-colour decks
  whose top archetype has weight at least 0.6 and the deck's colour pair. `rows` limits the
  decks (e.g. the held-out ones).
  """
  def dominance(%{model: model, data: d, thetas: thetas}, rows) do
    top = d.top |> Nx.to_flat_list() |> List.to_tuple()
    colours = List.to_tuple(d.colours)
    best = Nx.argmax(thetas, axis: 1) |> Nx.to_flat_list() |> List.to_tuple()
    conf = Nx.reduce_max(thetas, axes: [1]) |> Nx.to_flat_list() |> List.to_tuple()
    pairs = model.archetypes |> Map.new(&{&1.id, &1.pair})

    quant = fn list ->
      sorted = Enum.sort(list)
      n = length(sorted)
      for q <- [0.1, 0.25, 0.5, 0.75], do: {q, Enum.at(sorted, min(trunc(q * n), n - 1))}
    end

    two_top = for i <- rows, elem(top, i) == 1, pair_key(elem(colours, i)) != nil, do: i
    dominant = Enum.filter(two_top, &(elem(conf, &1) >= 0.6))
    matching = Enum.filter(dominant, &(pairs[elem(best, &1)] == pair_key(elem(colours, &1))))

    %{
      all_quantiles: quant.(for i <- rows, do: elem(conf, i)),
      top_pair_quantiles: quant.(for i <- two_top, do: elem(conf, i)),
      top_pair_decks: length(two_top),
      dominant_share: length(dominant) / max(length(two_top), 1),
      matching_share: length(matching) / max(length(two_top), 1)
    }
  end

  @doc """
  How alike two models' archetypes are: each archetype of `a` matched greedily to the most
  similar unused one of `b` (cosine of their card distributions); the mean similarity.
  """
  def similarity(params_a, params_b, f) do
    pa = Net.card_dist(params_a, f)
    pb = Net.card_dist(params_b, f)

    norm = fn p ->
      Nx.divide(p, Nx.sqrt(Nx.sum(Nx.multiply(p, p), axes: [1], keep_axes: true)))
    end

    sims = Nx.dot(norm.(pa), [1], norm.(pb), [1]) |> Nx.to_list()

    pairs =
      for {row, i} <- Enum.with_index(sims), {x, j} <- Enum.with_index(row), do: {x, i, j}

    {total, _, _} =
      pairs
      |> Enum.sort_by(&(-elem(&1, 0)))
      |> Enum.reduce({0.0, MapSet.new(), MapSet.new()}, fn {x, i, j}, {sum, ui, uj} ->
        if i in ui or j in uj,
          do: {sum, ui, uj},
          else: {sum + x, MapSet.put(ui, i), MapSet.put(uj, j)}
      end)

    total / length(sims)
  end

  # --- Summaries ----------------------------------------------------------------------

  @doc "Per-archetype summaries (see the moduledoc)."
  def summarise(params, vocab, d, thetas, prior) do
    k = length(prior)
    p = Net.card_dist(params, vocab.matrix)
    s = Net.success_table(params, vocab.matrix)
    pi = Nx.tensor(prior, type: :f32)
    overall = Nx.dot(pi, p)

    mass = Nx.sum(thetas, axes: [0])
    colours = colour_shares(thetas, d.colours, mass)

    games =
      Nx.to_flat_list(
        Nx.divide(Nx.dot(Nx.transpose(thetas), d.wins), Nx.dot(Nx.transpose(thetas), d.games))
      )

    trophy =
      Nx.to_flat_list(Nx.divide(Nx.dot(Nx.transpose(thetas), Nx.as_type(d.trophy, :f32)), mass))

    assigned = hard_assign(thetas)
    mech = mechanics(p, overall, vocab)

    for j <- 0..(k - 1) do
      pj = p[j]
      lift = Nx.divide(Nx.add(pj, 0.0), Nx.add(overall, 1.0e-6))

      belongs =
        ranked(vocab.cards, Nx.to_flat_list(pj), Nx.to_flat_list(lift), Nx.to_flat_list(s[j]))

      colour = Enum.at(colours, j)

      %{
        id: j,
        share: Nx.to_number(mass[j]) / Nx.axis_size(thetas, 0),
        colours: colour,
        pair: pair_label(colour),
        mechanics: Enum.at(mech, j),
        belongs: belongs.belongs,
        success: belongs.success,
        pairs: pair_table(j, assigned, d, vocab, belongs.top_cards),
        win_rate: Enum.at(games, j),
        trophy_rate: Enum.at(trophy, j)
      }
      |> name()
    end
  end

  defp colour_shares(thetas, colours, mass) do
    c =
      for deck <- colours,
          do: for(l <- @colour_letters, do: if(String.contains?(deck, l), do: 1.0, else: 0.0))

    share =
      Nx.divide(Nx.dot(Nx.transpose(thetas), Nx.tensor(c, type: :f32)), Nx.new_axis(mass, 1))

    for row <- Nx.to_list(share), do: Enum.zip(@colour_letters, row) |> Map.new()
  end

  defp pair_label(shares) do
    picked = for l <- @colour_letters, shares[l] >= 0.4, do: l

    case picked do
      [] -> shares |> Enum.sort_by(&(-elem(&1, 1))) |> Enum.take(2) |> Enum.map_join(&elem(&1, 0))
      list -> Enum.join(list)
    end
  end

  # Expected feature strength per drawn card, against all archetypes together.
  defp mechanics(p, overall, vocab) do
    f = vocab.matrix
    expected = Nx.dot(p, f)
    base = Nx.to_flat_list(Nx.dot(overall, f))
    keys = vocab.keys

    for row <- Nx.to_list(expected) do
      scored =
        for {x, b, key} <- Enum.zip([row, base, keys]),
            elem(key, 0) in [:mech, :theme, :role],
            x >= 0.03,
            do: {key, x, (x + @eps) / (b + @eps)}

      scored
      |> Enum.filter(&(elem(&1, 2) > 1.15))
      |> Enum.sort_by(fn {_, x, l} -> -x * :math.log(l) end)
      |> Enum.take(8)
    end
  end

  defp ranked(cards, probs, lifts, successes) do
    rows = Enum.zip([cards, probs, lifts, successes]) |> Enum.filter(&(elem(&1, 1) >= @min_prob))

    %{
      belongs:
        rows
        |> Enum.sort_by(&(-elem(&1, 2)))
        |> Enum.take(12)
        |> Enum.map(fn {n, p, l, _} -> {n, l, p} end),
      success:
        rows
        |> Enum.sort_by(&(-elem(&1, 3)))
        |> Enum.take(8)
        |> Enum.map(fn {n, _, _, s} -> {n, s} end),
      top_cards:
        Enum.zip([cards, probs])
        |> Enum.sort_by(&(-elem(&1, 1)))
        |> Enum.take(40)
        |> Enum.map(&elem(&1, 0))
    }
  end

  defp hard_assign(thetas) do
    best = Nx.argmax(thetas, axis: 1) |> Nx.to_flat_list()
    conf = Nx.reduce_max(thetas, axes: [1]) |> Nx.to_flat_list()
    for {b, c} <- Enum.zip(best, conf), do: if(c >= 0.5, do: b, else: nil)
  end

  # Pairs among the archetype's top cards that co-occur more (relative to their separate
  # rates) in its 7-win decks than in its others.
  defp pair_table(j, assigned, d, vocab, cand_cards) do
    rows = for {a, i} <- Enum.with_index(assigned), a == j, do: i
    trophy = d.trophy |> Nx.to_flat_list() |> List.to_tuple()
    {win_rows, other_rows} = Enum.split_with(rows, &(elem(trophy, &1) == 1))

    if length(win_rows) < 60 or length(other_rows) < 60 do
      []
    else
      index = vocab.cards |> Enum.with_index() |> Map.new()
      cand = Enum.map(cand_cards, &Map.fetch!(index, &1))
      {n7, c7} = cooccurrence(d.ids, win_rows, cand)
      {no, co} = cooccurrence(d.ids, other_rows, cand)
      names = List.to_tuple(cand_cards)
      c = length(cand)

      for a <- 0..(c - 2), b <- (a + 1)..(c - 1), reduce: [] do
        acc ->
          ab7 = c7[a][b] |> Nx.to_number()
          abo = co[a][b] |> Nx.to_number()

          if ab7 < 15 do
            acc
          else
            a7 = c7[a][a] |> Nx.to_number()
            b7 = c7[b][b] |> Nx.to_number()
            ao = co[a][a] |> Nx.to_number()
            bo = co[b][b] |> Nx.to_number()
            l7 = (ab7 + 0.5) * n7 / ((a7 + 0.5) * (b7 + 0.5))
            lo = (abo + 0.5) * no / ((ao + 0.5) * (bo + 0.5))
            [{elem(names, a), elem(names, b), :math.log(l7 / lo), ab7 / n7, abo / no} | acc]
          end
      end
      |> Enum.sort_by(&(-elem(&1, 2)))
      |> Enum.take(8)
    end
  end

  defp cooccurrence(ids, rows, cand) do
    cand_t = Nx.tensor(cand, type: :s32)
    c = length(cand)

    total =
      rows
      |> Enum.chunk_every(4000)
      |> Enum.reduce(Nx.broadcast(0.0, {c, c}), fn chunk, acc ->
        sub = Nx.take(ids, Nx.tensor(chunk, type: :s32))
        pres = Nx.any(Nx.equal(Nx.new_axis(sub, 2), Nx.reshape(cand_t, {1, 1, c})), axes: [1])
        pres = Nx.as_type(pres, :f32)
        Nx.add(acc, Nx.dot(Nx.transpose(pres), pres))
      end)

    {length(rows), total}
  end

  # A name from the colours and the two strongest mechanics.
  defp name(a) do
    words =
      a.mechanics
      |> Enum.map(fn {{_, m}, _, _} -> Atom.to_string(m) end)
      |> Enum.uniq()
      |> Enum.take(2)

    Map.put(a, :name, Enum.join([a.pair | words], " "))
  end

  # --- Evaluation -----------------------------------------------------------------------

  @doc """
  Held-out log-likelihood per card (`rows`: held-out deck indexes) of the model and
  baselines: the overall card frequencies (`unigram`), the frequencies within the deck's
  colour pair (`pair`), and the naive k-means types, each type's card frequencies with the
  best type of the deck's pair chosen knowing the deck (`kmeans`, fitted on top players'
  training decks only; two-colour decks only). The model reads each deck without
  knowing its colours. Returns a map of `%{name => {per_card_ll, decks}}` on all held-out
  decks (`:all`) and on the held-out top players' two-colour decks (`:top_pairs`).
  """
  def evaluate(result, opts \\ [])

  def evaluate(%{model: model, data: d, held_rows: held}, baselines: false) do
    ll = per_deck_model_ll(model, d, held)
    ids = d.ids |> Nx.to_list() |> List.to_tuple()
    tokens = Enum.sum(for i <- held, do: Enum.count(elem(ids, i), &(&1 >= 0)))
    %{all: %{model: {Enum.sum(Map.values(ll)) / tokens, length(held)}}}
  end

  def evaluate(%{model: model, data: d, train_rows: train, held_rows: held}, _opts) do
    cards = model.cards
    v = length(cards)
    deck_ids = d.ids |> Nx.to_list() |> List.to_tuple()
    colours = List.to_tuple(d.colours)

    counts = fn rows ->
      Enum.reduce(rows, :array.new(v, default: 0.0), fn i, acc ->
        deck_ids
        |> elem(i)
        |> Enum.filter(&(&1 >= 0))
        |> Enum.reduce(acc, fn t, a -> :array.set(t, :array.get(t, a) + 1.0, a) end)
      end)
      |> :array.to_list()
    end

    unigram = smooth(counts.(train), 0.5)
    ids_of = fn i -> Enum.filter(elem(deck_ids, i), &(&1 >= 0)) end
    pair_of = fn i -> pair_key(elem(colours, i)) end
    top = d.top |> Nx.to_flat_list() |> List.to_tuple()

    by_pair = Enum.group_by(train, pair_of)
    pair_dist = Map.new(by_pair, fn {pair, rows} -> {pair, smooth(counts.(rows), 0.5)} end)

    kmeans = kmeans_distributions(d, train, top, cards, pair_of)

    ll = fn dist, i -> ids_of.(i) |> Enum.map(&:math.log(Enum.at(dist, &1))) |> Enum.sum() end

    score = fn rows, fun ->
      {sum, n} =
        Enum.reduce(rows, {0.0, 0}, fn i, {s, n} ->
          {s + fun.(i), n + length(ids_of.(i))}
        end)

      {sum / max(n, 1), length(rows)}
    end

    model_ll = per_deck_model_ll(model, d, held)
    top_pairs = for i <- held, elem(top, i) == 1, pair_of.(i) != nil, do: i

    unigram_f = fn i -> ll.(unigram, i) end
    pair_f = fn i -> ll.(Map.get(pair_dist, pair_of.(i), unigram), i) end

    kmeans_f = fn i ->
      case Map.get(kmeans, pair_of.(i)) do
        nil -> pair_f.(i)
        dists -> dists |> Enum.map(&ll.(&1, i)) |> Enum.max()
      end
    end

    model_f = fn i -> Map.fetch!(model_ll, i) end

    for {set, rows} <- [all: held, top_pairs: top_pairs], into: %{} do
      {set,
       %{
         model: score.(rows, model_f),
         unigram: score.(rows, unigram_f),
         pair: score.(rows, pair_f),
         kmeans: score.(rows, kmeans_f)
       }}
    end
  end

  defp per_deck_model_ll(model, d, rows) do
    f = model.features
    ids = Data.take(d, rows).ids
    mask = Nx.broadcast(1.0, Nx.shape(ids))
    ll = Net.deck_ll(model.params, f, ids, mask) |> Nx.to_flat_list()
    Map.new(Enum.zip(rows, ll))
  end

  defp smooth(counts, alpha) do
    total = Enum.sum(counts) + alpha * length(counts)
    Enum.map(counts, &((&1 + alpha) / total))
  end

  defp pair_key(colours) do
    letters =
      colours
      |> String.graphemes()
      |> Enum.sort_by(&Enum.find_index(@colour_letters, fn c -> c == &1 end))

    if length(letters) == 2, do: Enum.join(letters), else: nil
  end

  # `%{pair => [card distribution per type]}` from clustering the training top decks.
  defp kmeans_distributions(d, train, top, cards, pair_of) do
    card_names = List.to_tuple(cards)
    ids = d.ids |> Nx.to_list() |> List.to_tuple()
    v = length(cards)

    prepared =
      for i <- train, elem(top, i) == 1, pair = pair_of.(i), pair != nil do
        counts =
          ids
          |> elem(i)
          |> Enum.filter(&(&1 >= 0))
          |> Enum.frequencies()
          |> Map.new(fn {t, n} -> {elem(card_names, t), n} end)

        %{id: Integer.to_string(i), colours: pair, cards: counts, pair: pair}
      end

    index = cards |> Enum.with_index() |> Map.new()

    prepared
    |> Enum.group_by(& &1.pair)
    |> Map.new(fn {pair, decks} ->
      {groups, _} = Types.cluster(decks, 3)

      dists =
        for group <- groups do
          counts = :array.new(v, default: 0.0)

          counts =
            for deck <- group, {name, n} <- deck.cards, reduce: counts do
              acc -> :array.set(index[name], :array.get(index[name], acc) + n, acc)
            end

          smooth(:array.to_list(counts), 0.5)
        end

      {pair, dists}
    end)
  end

  # --- Text -----------------------------------------------------------------------------

  @owner [
    {"UB", "graveyard and threshold, control",
     [{:mech, :threshold}, {:theme, :graveyard}, {:mech, :graveyard_count}, {:theme, :delirium}]},
    {"BR", "attacking, raid, aggressive",
     [{:mech, :raid}, {:theme, :attack}, {:mech, :attack_matters}, {:role, :aggressive}]},
    {"RG", "creatures with power 4 or greater",
     [{:mech, :power4}, {:mech, :big_body}, {:role, :finisher}]},
    {"UR", "spells", [{:mech, :spells_cast}, {:theme, :spells}, {:mech, :cast_any}]},
    {"BG", "morbid, creatures dying", [{:mech, :morbid}, {:theme, :dies}]},
    {"UG", "ramp, landfall", [{:role, :ramp}, {:mech, :landfall}, {:theme, :landfall}]}
  ]

  @doc "The owner's FDN archetype descriptions, `[{pair, text, expected mechanic keys}]`."
  def owner, do: @owner

  @doc """
  Per owner pair: the archetype with that colour profile whose mechanics best match, as
  `[{pair, text, archetype or nil, matched_keys, rank_of_first_match}]`.
  """
  def owner_check(archetypes) do
    for {pair, text, wanted} <- @owner do
      candidates = Enum.filter(archetypes, &(&1.pair == pair and &1.share >= 0.01))

      scored =
        for a <- candidates do
          keys = Enum.map(Enum.take(a.mechanics, 6), &elem(&1, 0))
          hits = Enum.filter(wanted, &(&1 in keys))
          rank = Enum.find_index(keys, &(&1 in wanted))
          {a, hits, rank}
        end

      case Enum.sort_by(scored, fn {a, hits, rank} -> {-length(hits), rank || 99, -a.share} end) do
        [{a, hits, rank} | _] -> {pair, text, a, hits, rank}
        [] -> {pair, text, nil, [], nil}
      end
    end
  end

  @doc "A compact text report of the archetypes."
  def format(archetypes) do
    for a <- Enum.sort_by(archetypes, &(-&1.share)) do
      mech =
        Enum.map_join(Enum.take(a.mechanics, 6), ", ", fn {{_, m}, x, l} ->
          "#{m} #{fmt(x)} x#{fmt(l)}"
        end)

      belongs =
        Enum.map_join(Enum.take(a.belongs, 10), "; ", fn {n, l, _} -> "#{n} x#{fmt(l)}" end)

      success = Enum.map_join(Enum.take(a.success, 6), "; ", fn {n, s} -> "#{n} #{sign(s)}" end)

      pairs =
        Enum.map_join(Enum.take(a.pairs, 5), "; ", fn {x, y, s, t, o} ->
          "#{x} + #{y} (+#{fmt(s)}, #{pct(t)} vs #{pct(o)})"
        end)

      plays =
        Enum.map_join(Map.get(a, :plays, []), "; ", fn {n, r, c} -> "#{n} #{pct(r)} (#{c})" end)

      colours = Enum.map_join(a.colours, " ", fn {c, s} -> "#{c}#{round(s * 100)}" end)

      """
      == ##{a.id} #{a.name} -- #{pct(a.share)} of decks, win rate #{pct(a.win_rate)}, trophy #{pct(a.trophy_rate)}
      colours: #{colours}
      mechanics: #{mech}
      plays when available: #{if plays == "", do: "-", else: plays}
      belongs (lift): #{belongs}
      success: #{success}
      7-win pairs: #{if pairs == "", do: "-", else: pairs}
      """
    end
    |> Enum.join("\n")
  end

  defp fmt(x), do: x |> Kernel.*(1.0) |> Float.round(2) |> to_string()
  defp sign(x), do: if(x >= 0, do: "+", else: "") <> fmt(x)
  defp pct(nil), do: "-"
  defp pct(x), do: "#{Float.round(x * 100, 1)}%"
end
