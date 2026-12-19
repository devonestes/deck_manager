defmodule Doppelgang.SeventeenLands.Types do
  @moduledoc """
  The deck types top players build, found in `Doppelgang.SeventeenLands` data: decks are
  grouped by their two main colours, then each pair's decks are clustered by card content
  (spherical k-means on the decks' normalised card counts, in Nx, with the number of types per
  pair, 1 to 3, chosen by silhouette). A type is named by its colour pair and the themes and
  roles (`Doppelgang.Archetypes.features/1`) its cards over-represent against all top decks,
  and keeps a card table:

      %{name, incl, copies, gih_wr, gih_games, with_wr, without_wr, picked, picked_n}

  the share of the type's decks with the card and its mean copies, the win rate of games with
  the card in hand (opening hand or drawn), the deck win rate with and without it, and the mean
  pick number (1 to 42) at which top drafters of the type took it, over `picked_n` picks.

  Data from 17lands.com, CC BY 4.0.
  """

  alias Doppelgang.{Archetypes, Card}
  alias Doppelgang.SeventeenLands, as: SL

  @max_sample 4000
  @min_cluster 0.12
  @min_silhouette 0.06
  @colour_order ~w(W U B R G)

  @doc """
  The types of the top decks in `data` (`%{names, decks}` as written by `load`), with `drafts`
  (`%{names, drafts}` of the picks, or nil) for the as-picked rates. Options: `:min_win_rate`
  (0.6), `:min_games` (50), `:max_types` (3). Returns `%{decks, other, pairs, types}`.
  """
  def analyse(%{names: names, decks: decks}, drafts \\ nil, opts \\ []) do
    rate = Keyword.get(opts, :min_win_rate, 0.6)
    games = Keyword.get(opts, :min_games, 50.0)
    max_types = Keyword.get(opts, :max_types, 3)
    names = List.to_tuple(names)

    top = for d <- decks, SL.top?(d, rate, games), do: prepare(d, names)
    {two, other} = Enum.split_with(top, &(String.length(&1.colours) == 2))
    base = theme_means(top)

    by_pair = Enum.group_by(two, &sort_pair(&1.colours))
    pair_data = Map.new(by_pair, fn {pair, ds} -> {pair, cluster(ds, max_types)} end)

    types =
      for {pair, {groups, _stats}} <- Enum.sort(pair_data),
          {group, i} <- Enum.with_index(groups, 1) do
        build_type(pair, i, group, by_pair[pair], top, base, length(groups))
      end

    types = add_picks(types, top, drafts)

    %{
      decks: length(top),
      other: length(other),
      pairs:
        Map.new(pair_data, fn {pair, {groups, stats}} ->
          {pair,
           Map.merge(stats, %{
             decks: length(by_pair[pair]),
             splash: rate(by_pair[pair], &(&1.splash != "")),
             themes: by_pair[pair] |> theme_means() |> theme_lift(base) |> Enum.take(8),
             types: length(groups)
           })}
        end),
      types: types
    }
  end

  defp sort_pair(colours) do
    colours
    |> String.graphemes()
    |> Enum.sort_by(&Enum.find_index(@colour_order, fn c -> c == &1 end))
    |> Enum.join()
  end

  defp prepare(d, names) do
    cards = SL.decode_deck(d, names)

    gih =
      Map.new(d.gih, fn {i, g, w} -> {SL.card_name(elem(names, i)), {g, w}} end)

    %{
      id: d.draft_id,
      colours: d.colours,
      splash: d.splash,
      games: d.games,
      wins: d.wins,
      cards: Map.drop(cards, ~w(Plains Island Swamp Mountain Forest)),
      gih: gih
    }
  end

  defp rate(decks, fun), do: Enum.count(decks, fun) / max(length(decks), 1)

  # --- Clustering -------------------------------------------------------------------------

  @doc """
  Splits decks (`%{cards: %{name => count}}`) into 1 to `max_types` groups: `{groups, stats}`
  with `stats` holding each tried k's silhouette.
  """
  def cluster(decks, max_types \\ 3) do
    if length(decks) < 100 or max_types < 2 do
      {[decks], %{silhouettes: %{}}}
    else
      sample =
        decks |> Enum.sort_by(& &1.id) |> Enum.take_every(max(div(length(decks), @max_sample), 1))

      vocab = decks |> Enum.flat_map(&Map.keys(&1.cards)) |> Enum.uniq() |> Enum.sort()
      x = vectors(sample, vocab)

      tried =
        for k <- 2..max_types do
          {labels, _} = kmeans(x, k)
          {k, labels, silhouette(x, labels, k)}
        end

      sizes_ok = fn labels, k ->
        counts = Enum.frequencies(labels)
        Enum.all?(0..(k - 1), &(Map.get(counts, &1, 0) / length(labels) >= @min_cluster))
      end

      good =
        for {k, labels, s} <- tried,
            s >= @min_silhouette,
            sizes_ok.(labels, k),
            do: {k, labels, s}

      stats = %{silhouettes: Map.new(tried, fn {k, _, s} -> {k, Float.round(s, 3)} end)}

      case Enum.sort_by(good, fn {k, _, s} -> {-(s - 0.01 * k), k} end) do
        [] ->
          {[decks], stats}

        [{k, labels, _} | _] ->
          centroids = centroids(x, labels, k)
          {assign_all(decks, vocab, centroids, k), stats}
      end
    end
  end

  defp vectors(decks, vocab) do
    index = vocab |> Enum.with_index() |> Map.new()
    width = length(vocab)

    rows =
      for d <- decks do
        row = :array.new(width, default: 0.0)

        row =
          Enum.reduce(d.cards, row, fn {name, n}, r ->
            :array.set(Map.fetch!(index, name), n * 1.0, r)
          end)

        :array.to_list(row)
      end

    rows |> Nx.tensor(type: :f32) |> normalise()
  end

  defp normalise(x) do
    norm =
      x |> Nx.multiply(x) |> Nx.sum(axes: [1], keep_axes: true) |> Nx.sqrt() |> Nx.max(1.0e-6)

    Nx.divide(x, norm)
  end

  # Spherical k-means: the best of a few seeded starts.
  defp kmeans(x, k) do
    for seed <- 1..4 do
      key = Nx.Random.key(seed)
      c = init_centroids(x, k, key)
      lloyd(x, c, k, 25)
    end
    |> Enum.max_by(fn {_, score} -> score end)
  end

  defp init_centroids(x, k, key) do
    {n, _} = Nx.shape(x)
    {first, key} = Nx.Random.randint(key, 0, n)
    first = Nx.to_number(first)
    pick = fn t -> x[t] end

    {chosen, _} =
      Enum.reduce(2..k, {[first], key}, fn _, {chosen, key} ->
        c = chosen |> Enum.map(pick) |> Nx.stack()

        d =
          Nx.subtract(1.0, x |> Nx.dot(Nx.transpose(c)) |> Nx.reduce_max(axes: [1]))
          |> Nx.max(0.0)

        p = Nx.divide(d, Nx.add(Nx.sum(d), 1.0e-9))
        {i, key} = Nx.Random.choice(key, Nx.iota({n}), p, samples: 1)
        {chosen ++ [Nx.to_number(i[0])], key}
      end)

    chosen |> Enum.map(pick) |> Nx.stack()
  end

  defp lloyd(x, c, k, 0), do: finish(x, c, k)

  defp lloyd(x, c, k, steps) do
    labels = x |> Nx.dot(Nx.transpose(c)) |> Nx.argmax(axis: 1)
    lloyd(x, centroids(x, Nx.to_flat_list(labels), k, c), k, steps - 1)
  end

  defp finish(x, c, _k) do
    sims = Nx.dot(x, Nx.transpose(c))

    {sims |> Nx.argmax(axis: 1) |> Nx.to_flat_list(),
     sims |> Nx.reduce_max(axes: [1]) |> Nx.mean() |> Nx.to_number()}
  end

  defp centroids(x, labels, k, previous \\ nil) do
    labels = if is_list(labels), do: Nx.tensor(labels), else: labels
    m = Nx.equal(Nx.new_axis(labels, 1), Nx.iota({1, k})) |> Nx.as_type(:f32)
    sums = m |> Nx.transpose() |> Nx.dot(x)
    empty = Nx.sum(m, axes: [0]) |> Nx.equal(0) |> Nx.new_axis(1)
    fresh = normalise(sums)
    if previous, do: Nx.select(Nx.broadcast(empty, Nx.shape(fresh)), previous, fresh), else: fresh
  end

  defp silhouette(x, labels, k) do
    n = length(labels)
    m = Nx.equal(Nx.new_axis(Nx.tensor(labels), 1), Nx.iota({1, k})) |> Nx.as_type(:f32)
    d = Nx.subtract(1.0, Nx.dot(x, Nx.transpose(x)))
    sums = Nx.dot(d, m)
    counts = Nx.sum(m, axes: [0])
    own_count = Nx.sum(Nx.multiply(m, counts), axes: [1])
    own_sum = Nx.sum(Nx.multiply(m, sums), axes: [1])
    a = Nx.divide(own_sum, Nx.max(Nx.subtract(own_count, 1), 1))
    means = Nx.divide(sums, Nx.max(counts, 1))
    b = means |> Nx.add(Nx.multiply(m, 1.0e9)) |> Nx.reduce_min(axes: [1])
    s = Nx.divide(Nx.subtract(b, a), Nx.max(Nx.max(a, b), 1.0e-9))
    s |> Nx.sum() |> Nx.divide(n) |> Nx.to_number()
  end

  defp assign_all(decks, vocab, centroids, k) do
    labels =
      decks
      |> vectors(vocab)
      |> Nx.dot(Nx.transpose(centroids))
      |> Nx.argmax(axis: 1)
      |> Nx.to_flat_list()

    decks
    |> Enum.zip(labels)
    |> Enum.group_by(&elem(&1, 1), &elem(&1, 0))
    |> then(fn groups -> for i <- 0..(k - 1), Map.has_key?(groups, i), do: groups[i] end)
    |> Enum.sort_by(&(-length(&1)))
  end

  # --- Types ------------------------------------------------------------------------------

  defp build_type(pair, i, group, pair_decks, all, base, k) do
    inc = inclusion(group)
    baseline = if k > 1, do: inclusion(pair_decks), else: inclusion(all)
    total_games = group |> Enum.map(& &1.games) |> Enum.sum()
    wins = group |> Enum.map(& &1.wins) |> Enum.sum()

    themes = theme_lift(theme_means(group), base)

    signature =
      inc
      |> Enum.filter(fn {_, p} -> p >= 0.2 end)
      |> Enum.sort_by(fn {name, p} -> {-(p - Map.get(baseline, name, 0.0)), name} end)
      |> Enum.take(8)
      |> Enum.map(&elem(&1, 0))

    gih = gih_table(group)
    {with_wr, without_wr} = with_without(group, inc)

    cards =
      for {name, p} <- Enum.sort_by(inc, fn {n, p} -> {-p, n} end), p >= 0.02 do
        {g, w} = Map.get(gih, name, {0, 0})
        {wg, ww} = Map.get(with_wr, name, {0, 0})
        {og, ow} = Map.get(without_wr, name, {0, 0})

        %{
          name: name,
          incl: Float.round(p, 3),
          copies:
            Float.round(
              Enum.sum(for d <- group, do: Map.get(d.cards, name, 0)) /
                max(round(p * length(group)), 1),
              2
            ),
          gih_wr: ratio(w, g),
          gih_games: g,
          with_wr: ratio(ww, wg),
          without_wr: if(og >= 200, do: ratio(ow, og)),
          picked: nil,
          picked_n: 0
        }
      end

    %{
      id: "#{pair}-#{i}",
      pair: pair,
      name: "#{pair}: " <> theme_label(themes),
      decks: length(group),
      share: Float.round(length(group) / length(pair_decks), 3),
      win_rate: ratio(wins, total_games),
      splash: Float.round(rate(group, &(&1.splash != "")), 3),
      themes: Enum.take(themes, 4),
      signature: signature,
      cards: cards,
      centroid: centroid_map(group)
    }
  end

  defp ratio(_, 0), do: nil
  defp ratio(a, b), do: Float.round(a / b, 4)

  defp inclusion(decks) do
    n = max(length(decks), 1)

    for d <- decks, {name, _} <- d.cards, reduce: %{} do
      acc -> Map.update(acc, name, 1, &(&1 + 1))
    end
    |> Map.new(fn {name, c} -> {name, c / n} end)
  end

  defp centroid_map(group) do
    n = length(group)

    for d <- group, {name, c} <- d.cards, reduce: %{} do
      acc -> Map.update(acc, name, c, &(&1 + c))
    end
    |> Map.new(fn {name, c} -> {name, Float.round(c / n, 3)} end)
  end

  defp gih_table(group) do
    for d <- group, {name, {g, w}} <- d.gih, reduce: %{} do
      acc -> Map.update(acc, name, {g, w}, fn {a, b} -> {a + g, b + w} end)
    end
  end

  # Deck win rate (games, wins) of decks with and without each card.
  defp with_without(group, inc) do
    total_g = group |> Enum.map(& &1.games) |> Enum.sum()
    total_w = group |> Enum.map(& &1.wins) |> Enum.sum()

    with_wr =
      for d <- group, {name, _} <- d.cards, reduce: %{} do
        acc ->
          Map.update(acc, name, {d.games, d.wins}, fn {a, b} -> {a + d.games, b + d.wins} end)
      end

    without = Map.new(inc, fn {name, _} -> {name, nil} end)

    without_wr =
      Map.new(without, fn {name, _} ->
        {wg, ww} = Map.get(with_wr, name, {0, 0})
        {name, {total_g - wg, total_w - ww}}
      end)

    {with_wr, without_wr}
  end

  # --- Themes and roles -------------------------------------------------------------------

  @doc "A card's strength per theme and role: `%{feature => 0..1}` (best face), `%{}` if unknown."
  def feature_map(name) do
    if Card.card?(name) and not Card.land?(Card.get(name)) do
      %{faces: faces} = Archetypes.features(Card.get(name))

      for f <- faces,
          {k, v} <- Enum.concat([f.payoff, f.enabler, f.roles]),
          reduce: %{} do
        acc -> Map.update(acc, k, v, &max(&1, v))
      end
    else
      %{}
    end
  end

  # Mean over decks of the summed feature strength of their cards.
  defp theme_means(decks) do
    n = max(length(decks), 1)

    features =
      decks
      |> Enum.flat_map(&Map.keys(&1.cards))
      |> Enum.uniq()
      |> Map.new(&{&1, feature_map(&1)})

    for d <- decks, {name, c} <- d.cards, {f, v} <- features[name], reduce: %{} do
      acc -> Map.update(acc, f, c * v, &(&1 + c * v))
    end
    |> Map.new(fn {f, s} -> {f, s / n} end)
  end

  defp theme_lift(means, base) do
    means
    |> Enum.map(fn {f, s} ->
      b = Map.get(base, f, 0.0)
      {f, Float.round((s - b) / (b + 0.5), 3)}
    end)
    |> Enum.filter(fn {_, l} -> l > 0 end)
    |> Enum.sort_by(fn {f, l} -> {-l, f} end)
  end

  defp theme_label([]), do: "generic"

  defp theme_label(themes),
    do: themes |> Enum.take(2) |> Enum.map_join("/", fn {f, _} -> Atom.to_string(f) end)

  # --- Picks ------------------------------------------------------------------------------

  defp add_picks(types, _top, nil), do: types

  defp add_picks(types, top, %{names: names, drafts: drafts}) do
    names = List.to_tuple(names)
    by_id = Map.new(top, fn d -> {d.id, d} end)

    sums =
      for draft <- drafts, deck = by_id[draft.draft_id], deck != nil, reduce: %{} do
        acc ->
          pair = sort_pair(deck.colours)
          type = assign(types, pair, deck.cards)

          Enum.reduce(draft.picks, acc, fn {pack, pick, _, chosen}, a ->
            Map.update(
              a,
              {type, SL.card_name(elem(names, chosen))},
              {pack * 14 + pick + 1, 1},
              fn {s, c} -> {s + pack * 14 + pick + 1, c + 1} end
            )
          end)
      end

    for t <- types do
      cards =
        for c <- t.cards do
          case sums[{t.id, c.name}] do
            nil -> c
            {s, n} -> %{c | picked: Float.round(s / n, 2), picked_n: n}
          end
        end

      %{t | cards: cards}
    end
  end

  @doc """
  The id of the type (of the pair's, from `types`) whose card centroid is closest, by cosine,
  to a deck's `cards` (`%{name => count}`); nil if the pair has no types.
  """
  def assign(types, pair, cards) do
    case Enum.filter(types, &(&1.pair == pair)) do
      [] -> nil
      [only] -> only.id
      options -> Enum.max_by(options, &cosine(&1.centroid, cards)).id
    end
  end

  defp cosine(a, b) do
    dot = for {k, v} <- b, reduce: 0.0, do: (acc -> acc + v * Map.get(a, k, 0.0))
    na = :math.sqrt(Enum.sum(for {_, v} <- a, do: v * v))
    nb = :math.sqrt(Enum.sum(for {_, v} <- b, do: v * v))
    dot / max(na * nb, 1.0e-9)
  end

  # --- Output -----------------------------------------------------------------------------

  @doc "The types as text: a header per type, then its cards by inclusion."
  def format(%{types: types, pairs: pairs} = result, cards \\ 40) do
    head =
      "top decks #{result.decks} (two-colour #{result.decks - result.other}, other #{result.other})\n\n"

    body =
      for t <- types do
        info = pairs[t.pair]

        lines =
          for c <- Enum.take(t.cards, cards) do
            "  #{c.name}: incl #{pct(c.incl)}, gih #{pct(c.gih_wr)}, with/without #{pct(c.with_wr)}/#{pct(c.without_wr)}, picked #{c.picked || "-"} (#{c.picked_n})"
          end

        """
        == #{t.name} [#{t.id}] decks #{t.decks} (#{pct(t.share)} of #{t.pair}), win rate #{pct(t.win_rate)}, splash #{pct(t.splash)}, pair silhouettes #{inspect(info.silhouettes)}
        themes: #{Enum.map_join(t.themes, ", ", fn {f, l} -> "#{f} #{l}" end)}
        signature: #{Enum.join(t.signature, "; ")}
        #{Enum.join(lines, "\n")}
        """
      end

    head <> Enum.join(body, "\n")
  end

  defp pct(nil), do: "-"
  defp pct(x), do: "#{Float.round(x * 100, 1)}%"
end
