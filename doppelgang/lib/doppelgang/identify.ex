defmodule Doppelgang.Identify do
  @moduledoc """
  The pure parts of deck identification (`Doppelgang.IdentifyLoop`), the same for every
  environment: what a deck is (`niche/1`), the archive of the best deck of each kind
  (MAP-Elites), the candidate decks to probe (`seed_candidates/2`, `mutate/4`, `weights/2`), the
  bandit that spreads probes (`pick_arms/4`), how an archetype set keeps its identities
  across refits (`match/3`) and each archetype's and colour's strength (`strengthen/3`,
  `colour_strength/1`).

  A *niche* is a deck's colours, game plan and main theme (`Doppelgang.Archetypes.profile/1`),
  e.g. `"WU/tempo/etb"`. A *descriptor* is a candidate deck as card-text attributes:
  `%{id, colours, themes, plan, seeds, origin}`. It becomes a lean (`weights/2`, points per
  card) that pushes a probe seat's picks that way.
  """

  alias Doppelgang.{Archetypes, Card, Companion}

  @colours [:W, :U, :B, :R, :G]
  @min_colour_cards 5
  @prior_games 14.0

  ## Cards

  @doc """
  The attributes of each non-land card of `cards` the identification reads: `%{name, colours,
  vec (themes and roles), payoff, enabler, pips}`.
  """
  def infos(cards) do
    cards
    |> Enum.reject(&Card.land?/1)
    |> Enum.uniq_by(& &1.name)
    |> Enum.map(fn card ->
      faces = Archetypes.features(card).faces

      merge = fn key ->
        Enum.reduce(faces, %{}, &Map.merge(&2, &1[key], fn _, a, b -> max(a, b) end))
      end

      %{
        name: card.name,
        colours: Enum.filter(@colours, &(&1 in Card.colours(card))),
        vec: Archetypes.card_vector(card),
        payoff: merge.(:payoff),
        enabler: merge.(:enabler),
        pips: pips(card)
      }
    end)
  end

  defp pips(card),
    do:
      for(
        s <- card.mana_cost,
        is_atom(s),
        s in @colours,
        reduce: %{},
        do: (acc -> Map.update(acc, s, 1, &(&1 + 1)))
      )

  ## Niches

  @doc """
  A deck's (40 card names) niche: `%{colours: "WU", plan:, theme:, key: "WU/tempo/etb"}`. A
  colour counts when at least #{@min_colour_cards} spells are in it.
  """
  def niche(names) do
    spells = names |> Companion.starting() |> Enum.map(&Card.get/1) |> Enum.reject(&Card.land?/1)
    counts = spells |> Enum.flat_map(&Card.colours/1) |> Enum.frequencies()

    colours =
      case for(c <- @colours, Map.get(counts, c, 0) >= @min_colour_cards, do: c) do
        [] -> counts |> Enum.max_by(&elem(&1, 1), fn -> {nil, 0} end) |> elem(0) |> List.wrap()
        list -> list
      end

    profile = Archetypes.profile(spells)
    {plan, _} = hd(profile.plan)

    theme =
      case profile.themes do
        [{t, x} | _] when x >= 0.08 -> t
        _ -> :none
      end

    label = Enum.map_join(colours, &Atom.to_string/1)
    %{colours: label, plan: plan, theme: theme, key: "#{label}/#{plan}/#{theme}"}
  end

  ## Archive

  @doc "An empty archive: the elite deck of each niche and how often each was visited."
  def archive_new, do: %{elites: %{}, visits: %{}}

  @doc """
  Adds deck entries (`%{niche: key, cards:, wins:, games:}`): each niche keeps its best deck by
  smoothed win share (`(wins + 1) / (games + 2)`), among decks with at least `min_games`,
  however weak the niche is against the others.
  """
  def archive_add(archive, entries, min_games \\ 4) do
    Enum.reduce(entries, archive, fn e, acc ->
      acc = update_in(acc.visits[e.niche], &((&1 || 0) + 1))
      s = share(e)

      cond do
        e.games < min_games ->
          acc

        match?(%{share: old} when old >= s, acc.elites[e.niche]) ->
          acc

        true ->
          put_in(acc.elites[e.niche], %{share: s, cards: e.cards, wins: e.wins, games: e.games})
      end
    end)
  end

  @doc "Smoothed win share of an entry with `wins` points in `games` games."
  def share(%{wins: w, games: g}), do: (w + 1.0) / (g + 2.0)

  @doc "The niches whose elite has at least `threshold` share."
  def strong_niches(archive, threshold \\ 0.55),
    do: for({k, %{share: s}} <- archive.elites, s >= threshold, do: k) |> Enum.sort()

  ## Candidates

  @doc """
  The first candidates for `infos` (`infos/1`) and `cards`, from card text alone: each colour
  pair's top themes and plan and its best cards (`Doppelgang.Archetypes.analyse/1`, origin
  `:pair`), each colour's strongest themes among its own cards (`:theme`), and build-arounds
  (`:build_around`): a card with three or more pips of one colour (a mono-colour deck), and a
  card whose payoff for a theme is strong where enough cards in its colours enable that theme.
  """
  def seed_candidates(infos, cards) do
    pairs =
      for {{a, b}, %{themes: themes, plan: plan, fits: fits}} <- Archetypes.analyse(cards) do
        descriptor(%{
          colours: [a, b],
          themes: for({t, s} <- Enum.take(themes, 2), s > 0.08, do: t),
          plan: elem(hd(plan), 0),
          seeds: fits |> Enum.take(4) |> Enum.map(&elem(&1, 0)),
          origin: :pair
        })
      end

    mono =
      for c <- @colours, {t, mass} <- mono_themes(infos, c), mass >= 3.0 do
        descriptor(%{colours: [c], themes: [t], plan: nil, seeds: [], origin: :theme})
      end

    heavy =
      for i <- infos, {c, n} <- i.pips, n >= 3 do
        descriptor(%{
          colours: [c],
          themes:
            i.vec.themes
            |> Enum.sort_by(fn {t, x} -> {-x, t} end)
            |> Enum.take(1)
            |> Enum.map(&elem(&1, 0)),
          plan: nil,
          seeds: [i.name],
          origin: :build_around
        })
      end

    payoffs =
      for i <- infos,
          {t, x} <- i.payoff,
          x >= 0.7,
          colours = i.colours,
          colours != [] and length(colours) <= 2,
          supporters(infos, colours, t) >= 6 do
        descriptor(%{
          colours: colours,
          themes: [t],
          plan: nil,
          seeds: [i.name],
          origin: :build_around
        })
      end

    (pairs ++
       mono ++
       Enum.take(Enum.sort_by(heavy, & &1.id), 4) ++ Enum.take(Enum.sort_by(payoffs, & &1.id), 6))
    |> Enum.uniq_by(& &1.id)
  end

  # Each theme's mass among a colour's own (mono and colourless) cards, best two.
  defp mono_themes(infos, c) do
    infos
    |> Enum.filter(&(&1.colours in [[], [c]]))
    |> Enum.flat_map(fn i ->
      w = if i.colours == [], do: 0.2, else: 1.0
      for {t, x} <- i.vec.themes, do: {t, w * x}
    end)
    |> Enum.reduce(%{}, fn {t, x}, acc -> Map.update(acc, t, x, &(&1 + x)) end)
    |> Enum.sort_by(fn {t, m} -> {-m, t} end)
    |> Enum.take(2)
  end

  defp supporters(infos, colours, theme),
    do:
      Enum.count(
        infos,
        &(Enum.all?(&1.colours, fn c -> c in colours end) and
            Map.get(&1.enabler, theme, 0.0) >= 0.5)
      )

  @doc "A descriptor from `%{colours, themes, plan, seeds, origin}`, with its `id`."
  def descriptor(%{colours: colours} = d) do
    colours = Enum.filter(@colours, &(&1 in colours))
    d = %{d | colours: colours, themes: Enum.sort(d.themes)}

    id =
      Enum.join(
        [
          Enum.map_join(colours, &Atom.to_string/1),
          Enum.join(d.themes, "+"),
          d.plan || "-",
          List.first(d.seeds) || "-"
        ],
        "|"
      )

    Map.put(d, :id, id)
  end

  @doc """
  Points per card of `infos` that lean a drafter towards the descriptor: off-colour cards lose
  1.5 a colour; the others gain 1.5 times the share of its themes they have, their fit to its
  game plan, and 1.5 for a seed card.
  """
  def weights(desc, infos) do
    for i <- infos, into: %{} do
      off = Enum.count(i.colours, &(&1 not in desc.colours))

      theme =
        case desc.themes do
          [] ->
            0.0

          ts ->
            min(1.0, Enum.sum(for t <- ts, do: Map.get(i.vec.themes, t, 0.0)) / length(ts) * 1.5)
        end

      bonus =
        if off > 0,
          do: -1.5 * off,
          else:
            1.5 * theme + plan_fit(i.vec.roles, desc.plan) +
              if(i.name in desc.seeds, do: 1.5, else: 0.0)

      {i.name, bonus}
    end
  end

  defp plan_fit(_roles, nil), do: 0.0

  defp plan_fit(roles, plan) do
    table = Archetypes.plan_roles(plan)
    norm = table |> Map.values() |> Enum.map(&abs/1) |> Enum.sum()
    Enum.sum(for {r, w} <- table, do: w * Map.get(roles, r, 0.0)) / norm * 2.0
  end

  @doc """
  A changed copy of `desc` (origin `:mutation`): shift a colour, add or drop a theme, change
  the game plan, keep one of its themes (a split) or take the themes of another descriptor of
  `others` in the same colours (a merge). `infos` say which themes its colours have. Repeatable by `seed`.
  """
  def mutate(desc, others, infos, seed) do
    rng = :rand.seed_s(:exsss, {seed, 29, 31})
    {op, rng} = pick(rng, [:shift, :add_theme, :drop_theme, :plan, :split, :merge])
    {desc2, _} = apply_op(op, desc, others, infos, rng)

    descriptor(%{
      desc2
      | seeds: desc2.seeds,
        origin: :mutation
    })
  end

  defp apply_op(:shift, d, _, _, rng) do
    {pair, rng} =
      if length(d.colours) == 1 and elem(:rand.uniform_s(rng), 0) < 0.5 do
        {add, rng} = pick(rng, @colours -- d.colours)
        {d.colours ++ [add], rng}
      else
        {out, rng} = pick(rng, d.colours)
        {add, rng} = pick(rng, @colours -- d.colours)
        {(d.colours -- [out]) ++ [add], rng}
      end

    {%{d | colours: pair, seeds: []}, rng}
  end

  defp apply_op(:add_theme, d, _, infos, rng) do
    pool = Archetypes.themes() -- d.themes

    mass = fn t ->
      Enum.sum(
        for i <- infos,
            Enum.all?(i.colours, &(&1 in d.colours)),
            do: Map.get(i.vec.themes, t, 0.0)
      )
    end

    ranked = pool |> Enum.sort_by(&{-mass.(&1), &1}) |> Enum.take(6)
    {t, rng} = pick(rng, ranked)
    {%{d | themes: Enum.take([t | d.themes], 3)}, rng}
  end

  defp apply_op(:drop_theme, %{themes: [_, _ | _]} = d, _, _, rng) do
    {t, rng} = pick(rng, d.themes)
    {%{d | themes: d.themes -- [t]}, rng}
  end

  defp apply_op(:drop_theme, d, others, infos, rng),
    do: apply_op(:add_theme, d, others, infos, rng)

  defp apply_op(:plan, d, _, _, rng) do
    {p, rng} = pick(rng, Archetypes.plans() -- [d.plan])
    {%{d | plan: p}, rng}
  end

  defp apply_op(:split, %{themes: [_, _ | _]} = d, _, _, rng) do
    {t, rng} = pick(rng, d.themes)
    {%{d | themes: [t]}, rng}
  end

  defp apply_op(:split, d, others, infos, rng), do: apply_op(:merge, d, others, infos, rng)

  defp apply_op(:merge, d, others, infos, rng) do
    twins = Enum.filter(others, &(&1.id != d.id and &1.colours == d.colours))

    case twins do
      [] ->
        apply_op(:plan, d, others, infos, rng)

      _ ->
        {o, rng} = pick(rng, twins)

        {%{
           d
           | themes: Enum.take(Enum.uniq(d.themes ++ o.themes), 3),
             seeds: Enum.uniq(d.seeds ++ o.seeds)
         }, rng}
    end
  end

  defp pick(rng, list) do
    {i, rng} = :rand.uniform_s(length(list), rng)
    {Enum.at(list, i - 1), rng}
  end

  ## Bandit

  @doc """
  `count` distinct arms of `ids` by UCB1 on `stats` (`%{id => %{n:, sum:}}`, the arm's probes
  and their summed shares): unvisited arms first, then the mean plus `c` times
  `sqrt(ln(total) / n)`. Each pick counts as a visit at the arm's own mean, so the picks of one
  pod spread over arms. Ties break by `seed`.
  """
  def pick_arms(stats, ids, count, seed, c \\ 0.6),
    do: stats |> take_arms(ids, count, seed, c) |> elem(0)

  @doc """
  `pods` lists of `per_pod` arms for one generation: `pick_arms/5` pod after pod, each pod's
  picks counting as visits for the next, so the pods of a generation do not all probe the
  same few arms.
  """
  def plan_arms(stats, ids, pods, per_pod, seed, c \\ 0.6) do
    {plan, _} =
      Enum.map_reduce(1..pods//1, stats, fn i, st ->
        take_arms(st, ids, per_pod, seed * 1000 + i, c)
      end)

    plan
  end

  defp take_arms(stats, ids, count, seed, c) do
    total = Enum.sum(for id <- ids, do: Map.get(stats, id, %{n: 0}).n) + 1

    {chosen, stats} =
      Enum.reduce(1..min(count, length(ids))//1, {[], stats}, fn _, {chosen, st} ->
        best =
          (ids -- chosen)
          |> Enum.max_by(fn id ->
            s = Map.get(st, id, %{n: 0, sum: 0.0})

            score =
              if s.n == 0,
                do: 1.0e6,
                else: s.sum / s.n + c * :math.sqrt(:math.log(total + length(chosen)) / s.n)

            {score, :erlang.phash2({id, seed})}
          end)

        s = Map.get(st, best, %{n: 0, sum: 0.0})
        mean = if s.n == 0, do: 0.5, else: s.sum / s.n
        {[best | chosen], Map.put(st, best, %{n: s.n + 1, sum: s.sum + mean})}
      end)

    {Enum.reverse(chosen), stats}
  end

  ## Identity

  @doc """
  Matches an old archetype set to a new one by how alike their cards are. `old` and `new` are
  lists of signature vectors over the same cards (`signature/2`); the cosine of the centred
  vectors decides, greedily from the best pair, and a pair needs at least `min_sim`.

  Returns `%{pairs: [{old, new}], new: [new], split: [new], merged: [old], dropped: [old]}`
  (indexes): `split` are new archetypes whose best old one went to another new one, `merged` old
  ones whose best new one was taken by another old one, and `dropped` the rest.
  """
  def match(old, new, min_sim \\ 0.45) do
    sims =
      for {o, i} <- Enum.with_index(old), {n, j} <- Enum.with_index(new), do: {cosine(o, n), i, j}

    {pairs, _, _} =
      sims
      |> Enum.sort_by(fn {s, i, j} -> {-s, i, j} end)
      |> Enum.reduce({[], MapSet.new(), MapSet.new()}, fn {s, i, j}, {acc, uo, un} ->
        if s >= min_sim and not MapSet.member?(uo, i) and not MapSet.member?(un, j),
          do: {[{i, j} | acc], MapSet.put(uo, i), MapSet.put(un, j)},
          else: {acc, uo, un}
      end)

    free_old = Enum.to_list(0..(length(old) - 1)//1) -- Enum.map(pairs, &elem(&1, 0))
    free_new = Enum.to_list(0..(length(new) - 1)//1) -- Enum.map(pairs, &elem(&1, 1))
    old_t = List.to_tuple(old)
    new_t = List.to_tuple(new)

    merged = Enum.filter(free_old, fn i -> sim_best(elem(old_t, i), new) >= min_sim end)
    split = Enum.filter(free_new, fn j -> sim_best(elem(new_t, j), old) >= min_sim end)

    %{
      pairs: Enum.sort(pairs),
      new: free_new -- split,
      split: split,
      merged: merged,
      dropped: free_old -- merged
    }
  end

  defp sim_best(_v, []), do: -1.0
  defp sim_best(v, others), do: others |> Enum.map(&cosine(v, &1)) |> Enum.max()

  @doc "The cosine of two vectors after subtracting each one's mean (0 if either is flat)."
  def cosine(a, b) do
    ma = Enum.sum(a) / max(length(a), 1)
    mb = Enum.sum(b) / max(length(b), 1)
    ca = Enum.map(a, &(&1 - ma))
    cb = Enum.map(b, &(&1 - mb))
    na = :math.sqrt(Enum.sum(Enum.map(ca, &(&1 * &1))))
    nb = :math.sqrt(Enum.sum(Enum.map(cb, &(&1 * &1))))

    if na < 1.0e-9 or nb < 1.0e-9,
      do: 0.0,
      else: Enum.sum(Enum.zip_with(ca, cb, &(&1 * &2))) / (na * nb)
  end

  @doc "Archetype `j`'s signature over `names`: its probability for each card given `fits` (`ArchetypeModel.fits/2`)."
  def signature(fits, names, j), do: for(n <- names, do: (fits[n] && Enum.at(fits[n], j)) || 0.0)

  ## Strength

  @doc """
  Adds `:strength` to each archetype (`ArchetypeModel.archetypes/1` entries with `win_rate` and
  `share`): the win rate against the field shrunk towards 50% by #{@prior_games} games' worth,
  less 50%, with `:strength_low`/`:strength_high` (95%) and `:games`, the games behind it
  (`share` of `decks` decks of `games_per_deck` games). A win rate that is not a number counts as 50%.
  """
  def strengthen(archetypes, decks, games_per_deck \\ 7) do
    for a <- archetypes do
      rate =
        if is_number(Map.get(a, :win_rate)) and a.win_rate == a.win_rate,
          do: a.win_rate,
          else: 0.5

      games = max(Map.get(a, :share, 0.0) * decks * games_per_deck, 0.0)
      p = (rate * games + 0.5 * @prior_games) / (games + @prior_games)
      half = 1.96 * :math.sqrt(p * (1 - p) / (games + @prior_games))

      a
      |> Map.put(:strength, p - 0.5)
      |> Map.put(:strength_low, p - 0.5 - half)
      |> Map.put(:strength_high, p - 0.5 + half)
      |> Map.put(:games, games)
    end
  end

  @doc """
  Each colour's strength from the archetypes' (`:strength`, `:share`, `:colours`, the share of
  its decks in each colour letter): the mean strength of archetypes weighted by share and
  colour share, `%{"W" => 0.03, ...}`.
  """
  def colour_strength(archetypes) do
    for c <- ~w(W U B R G), into: %{} do
      weights =
        for a <- archetypes,
            do: {Map.get(a, :share, 0.0) * (a.colours[c] || 0.0), Map.get(a, :strength, 0.0)}

      total = weights |> Enum.map(&elem(&1, 0)) |> Enum.sum()
      {c, if(total > 0, do: Enum.sum(for {w, s} <- weights, do: w * s) / total, else: 0.0)}
    end
  end
end
