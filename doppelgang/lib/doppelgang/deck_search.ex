defmodule Doppelgang.DeckSearch do
  @moduledoc """
  Finds out by playing which cards win in one deck type, without drafting: whole decks of the
  type's colours are put together from the cube, play a fixed field, and what each card added to
  the results moves the belief about it (`Doppelgang.DeckImprove` uses it to teach a type its card
  values).

  The search starts from what the type's card values say now. Several ideas compete: decks around
  each theme the cards' texts offer (`Doppelgang.Identify.infos/1`), fast ones, big ones and a free
  choice. In each round every idea still in plays more games than in the last, the decks are drawn
  by the beliefs so far with less and less chance (as in Thompson sampling), and the best ideas go
  on. A cube that has a card many times (100 Ornithopter) offers every copy, so how many a deck
  plays is found out too.

  The beliefs are a penalised logistic model of the games (`fit/3`): each card's worth in all of the
  type's decks, how good each opponent is, and each idea's own difference. How far the games may
  move a card from where it started is what predicts games left out best. Of a card a deck plays
  several of, each copy can be worth less than the one before (`bends`): with one worth for all of
  them, decks with too many copies would speak against the first ones too.
  """

  alias Doppelgang.{Card, Cube, Deckbuilder, Environment, Identify}

  # `{games an idea, ideas that go on}` of each round, and how unsure a belief is at least.
  @rounds [{120, 5}, {250, 3}, {500, 1}, {2000, 1}]
  @floors [0.12, 0.10, 0.07, 0.04]
  @lift 0.12
  @pulls [100.0, 300.0, 1000.0, 3000.0, 10_000.0]

  @doc "The cards of `env` a deck of `colours` can play, one of each name: `{spells, lands}`."
  def cards(env, colours) do
    {lands, spells} =
      env
      |> Environment.source()
      |> Environment.cards()
      |> Enum.uniq_by(& &1.name)
      |> Enum.split_with(&Cube.land?/1)

    fixing = min(length(colours), 2)

    {Enum.filter(spells, &(Card.colours(&1) -- colours == [])),
     Enum.filter(
       lands,
       &(fixing > 1 and Enum.count(Cube.colours(&1), fn c -> c in colours end) >= fixing)
     )}
  end

  @doc "How many copies of each card of `env` there are, at most `most` (a deck's spells)."
  def copies(env, most) do
    env
    |> Environment.source()
    |> Environment.cards()
    |> Enum.frequencies_by(& &1.name)
    |> Map.new(fn {n, k} -> {n, min(k, most)} end)
  end

  @doc """
  The ideas for decks of `spells`: `%{name => {payoffs, enablers}}` (card names), a theme with at
  least two payoffs and nine cards in all, and `"fast"`, `"big"` and `"free"`.
  """
  def ideas(spells) do
    infos = Identify.infos(spells)
    cost = Map.new(spells, &{&1.name, Card.mana_value(&1)})
    of = fn keep? -> for {n, v} <- cost, keep?.(v), do: n end

    for theme <- infos |> Enum.flat_map(&Map.keys(&1.payoff)) |> Enum.uniq(),
        payoffs = for(i <- infos, Map.get(i.payoff, theme, 0) > 0, do: i.name),
        enablers = for(i <- infos, Map.get(i.enabler, theme, 0) > 0, do: i.name) -- payoffs,
        length(payoffs) >= 2,
        length(payoffs) + length(enablers) >= 9,
        into: %{} do
      {to_string(theme), {payoffs, enablers}}
    end
    |> Map.merge(%{
      "fast" => {of.(&(&1 <= 2)), of.(&(&1 == 3))},
      "big" => {of.(&(&1 >= 5)), of.(&(&1 == 4))},
      "free" => {[], []}
    })
  end

  @doc """
  Searches for the type's best cards. `task`: `env`, `colours`, `prior` (`%{spell name => worth}` in
  log-odds, the type's values now), `field` (a tuple of opponents' decks), `spells` (how many a deck
  plays) and `play` (`fn deck, opponent, seed -> points`). Options: `workers`, `scale` (of the games),
  `seed`, `ideas` (more of them than `ideas/1` finds), `past` (games of earlier searches, as `:games` returned them), `say`, `open?` (`fn -> boolean`:
  whether to start another round).

  Returns `%{idea:, worth: %{name => worth}, games:, rate:, before:, after:, decks:}`: the winning idea and
  what its decks make of each card, all the games, its win rate against the field, the held-out losses
  without and with the learned values, and the decks of its last round.
  """
  def run(task, opts \\ []) do
    {spells, lands} = cards(task.env, task.colours)
    names = spells |> Enum.map(& &1.name) |> Enum.sort()
    ideas = Map.merge(ideas(spells), Keyword.get(opts, :ideas, %{}))
    state = %{ideas: ideas, beliefs: %{}, games: Keyword.get(opts, :past, []), left: nil}

    ctx = %{
      names: names,
      lands: Enum.map(lands, & &1.name),
      copies: copies(task.env, task.spells),
      task: task
    }

    scale = Keyword.get(opts, :scale, 1.0)
    say = Keyword.get(opts, :say, fn _ -> :ok end)
    open? = Keyword.get(opts, :open?, fn -> true end)

    @rounds
    |> Enum.zip(@floors)
    |> Enum.with_index(1)
    |> Enum.reduce_while(
      Map.merge(state, %{left: Map.keys(state.ideas), fit: nil, bends: %{}, round: 0}),
      fn
        {{{games, keep}, floor}, round}, s ->
          if round > 1 and not open?.() do
            {:halt, s}
          else
            n = max(round(games * scale), 4)
            new = play(ctx, s, round, n, floor, opts)
            games = s.games ++ new
            fit = fit(games, names, task.prior, tuple_size(task.field))
            standing = standing(new)
            left = standing |> Enum.map(&elem(&1, 0)) |> Enum.take(keep)

            say.(
              "    round #{round}, #{length(new)} games: " <>
                Enum.map_join(Enum.take(standing, 4), ", ", fn {i, r, k} ->
                  "#{i} #{pc(r)} (#{k})"
                end)
            )

            {:cont,
             %{
               s
               | games: games,
                 fit: fit,
                 beliefs: fit.beliefs,
                 bends: fit.bends,
                 left: left,
                 round: round
             }}
          end
      end
    )
    |> finish(task)
  end

  defp finish(s, _task) do
    [idea | _] = s.left
    mine = Enum.filter(s.games, &(&1.idea == idea and &1.round == s.round))

    # A card played several times: what its copies were worth on average.
    worth =
      Map.new(s.fit.beliefs[idea], fn {n, {m, _sd}} ->
        {n, m + Map.get(s.bends, n, 0.0) * max(copies_played(mine, n) - 1, 0) / 2}
      end)

    rate = Enum.sum(Enum.map(mine, & &1.points)) / max(length(mine), 1)

    %{
      idea: idea,
      worth: worth,
      bends: s.bends,
      games: s.games,
      rate: rate,
      played: length(mine),
      before: s.fit.before,
      after: s.fit.after,
      decks: mine |> Enum.map(& &1.deck) |> Enum.uniq()
    }
  end

  # How many copies of the card the decks with it play.
  defp copies_played(games, name) do
    counts = for g <- games, k = Enum.count(g.spells, &(&1 == name)), k > 0, do: k
    Enum.sum(counts) / max(length(counts), 1)
  end

  # Every idea's games of a round side by side, so that a slow game holds up nothing.
  defp play(ctx, s, round, n, floor, opts) do
    seed0 = Keyword.get(opts, :seed, 1)
    pairs = for idea <- s.left, i <- 1..n, do: {idea, i}

    # What the games read (all decks' networks are in `task.play`) is shared: each would copy it into its process, and
    # ten of them then need more memory than the machine has.
    key = {__MODULE__, make_ref()}
    :persistent_term.put(key, {ctx, Map.drop(s, [:games, :fit])})

    try do
      games(
        pairs,
        key,
        {seed0, round, floor},
        Keyword.get(opts, :workers, Doppelgang.Workers.default())
      )
    after
      :persistent_term.erase(key)
    end
  end

  defp games(pairs, key, {seed0, round, floor}, workers) do
    pairs
    |> Task.async_stream(
      fn {idea, i} ->
        {ctx, s} = :persistent_term.get(key)
        seed = :erlang.phash2({seed0, idea, round}, 200_000) * 10_000 + i
        :rand.seed(:exsss, {seed, 5, 1})
        spells = draw(ctx, s, idea, round, floor)
        lands = Enum.take_random(ctx.lands, 4)
        opponent = :rand.uniform(tuple_size(ctx.task.field)) - 1
        deck = deck(spells, lands, ctx.task.colours)
        points = ctx.task.play.(deck, elem(ctx.task.field, opponent), seed)

        %{
          idea: idea,
          round: round,
          spells: spells,
          deck: deck,
          opponent: opponent,
          points: points
        }
      end,
      max_concurrency: workers,
      timeout: :infinity,
      ordered: false
    )
    |> Enum.map(fn {:ok, g} -> g end)
  end

  @doc "The deck of `spells` (names, repeated for copies) with what fits of `lands` and basic lands."
  def deck(spells, lands, colours) do
    pool = Enum.map(spells ++ lands, &Card.get/1)
    values = Map.new(pool, &{&1.name, 2.0})

    pool
    |> Deckbuilder.build(values,
      spells: length(spells),
      min_creatures: 0,
      max_colours: max(length(colours), 1)
    )
    |> Deckbuilder.decklist()
  end

  # The cards of one deck of `idea`: the best by the beliefs, each copy with its own chance.
  # The first two rounds see to it that an idea is tried: some payoffs and enough cards for them.
  defp draw(ctx, s, idea, round, floor) do
    {payoffs, enablers} = s.ideas[idea]
    belief = Map.get(s.beliefs, idea, %{})
    lift = if round <= 2, do: @lift, else: 0.0

    order =
      for n <- ctx.names, copy <- 1..Map.get(ctx.copies, n, 1) do
        {mean, sd} =
          case belief[n] do
            nil -> {Map.get(ctx.task.prior, n, 0.0), 0.12}
            {m, sd} -> {m, max(sd, floor)}
          end

        mean = mean + Map.get(s.bends, n, 0.0) * (copy - 1)
        extra = if n in payoffs, do: lift, else: if(n in enablers, do: lift / 2, else: 0.0)
        {mean + sd * :rand.normal() + extra, n}
      end
      |> Enum.sort(:desc)
      |> Enum.map(&elem(&1, 1))

    must =
      if round <= 2 and payoffs != [] do
        first = order |> Enum.filter(&(&1 in payoffs)) |> Enum.take(4)
        rest = Enum.filter(order -- first, &(&1 in payoffs or &1 in enablers))
        first ++ Enum.take(rest, max(9 - length(first), 0))
      else
        []
      end

    must ++ Enum.take(order -- must, ctx.task.spells - length(must))
  end

  # `[{idea, win rate, games}]` of a round, the best first.
  defp standing(games) do
    games
    |> Enum.group_by(& &1.idea, & &1.points)
    |> Enum.map(fn {idea, ps} -> {idea, Enum.sum(ps) / length(ps), length(ps)} end)
    |> Enum.sort_by(&{-elem(&1, 1), elem(&1, 0)})
  end

  ## Learning

  @most_games 12_000
  # Pairs of copies are counted by the ten, so that their number is of the size of the others.
  @pair 10

  @doc """
  What the games say of the cards `names`, starting from `prior`:
  `%{beliefs: %{idea => %{name => {worth, sd}}}, bends: %{name => change}, before:, after:}`: the
  worth of a card's first copy, how much each further one is worth less, and the losses on games left out with
  the prior worth and with the learned one (draws are left out; the newest #{@most_games} games count).
  """
  def fit(games, names, prior, opponents) do
    games = games |> Enum.filter(&(&1.points in [0.0, 1.0])) |> Enum.take(-@most_games)
    index = names |> Enum.with_index() |> Map.new()
    p = length(names)

    # The cards decks have several copies of, and with them what the pairs of copies add.
    several = for n <- names, Enum.any?(games, &several?(&1.spells, n)), do: n
    size = p + length(several) + opponents + 1
    start = Enum.map(names, &Map.get(prior, &1, 0.0))
    f64 = &Nx.tensor(&1, type: :f64)

    x =
      for g <- games, into: <<>> do
        counts = Enum.frequencies(g.spells) |> Map.new(fn {n, k} -> {index[n], k} end)

        cards =
          for i <- 0..(p - 1), into: <<>>, do: <<Map.get(counts, i, 0) * 1.0::float-64-native>>

        field =
          for o <- 0..(opponents - 1),
              into: <<>>,
              do: <<if(o == g.opponent, do: 1.0, else: 0.0)::float-64-native>>

        pairs =
          for n <- several, k = Map.get(counts, index[n], 0), into: <<>> do
            <<k * (k - 1) / 2 / @pair::float-64-native>>
          end

        cards <> pairs <> field <> <<1.0::float-64-native>>
      end
      |> Nx.from_binary(:f64)
      |> Nx.reshape({length(games), size})

    y = f64.(Enum.map(games, & &1.points))
    offset = f64.(for g <- games, do: Enum.sum(for n <- g.spells, do: Map.get(prior, n, 0.0)))

    penalty = fn card ->
      f64.(
        List.duplicate(card, p) ++
          List.duplicate(8.0, length(several) + opponents) ++ [1.0e-3]
      )
    end

    fold = f64.(for i <- 1..length(games), do: rem(:erlang.phash2({i, :fold}), 3))

    # What the prior alone predicts of the games left out (the opponents learned all the same).
    left_out = fn pull ->
      misses =
        beside(0..2, fn k ->
          test = Nx.as_type(Nx.equal(fold, k), :f64)
          b = solve(x, y, offset, penalty.(pull), Nx.subtract(1.0, test))
          Nx.to_number(misses(x, y, offset, b, test))
        end)

      Enum.sum(misses) / max(length(games), 1)
    end

    before = left_out.(1.0e9)
    {after_, pull} = @pulls |> beside(&{left_out.(&1), &1}) |> Enum.min()

    ones = Nx.broadcast(Nx.tensor(1.0, type: :f64), {length(games)})
    all = solve(x, y, offset, penalty.(pull), ones)
    base = Nx.add(offset, Nx.dot(x, all))
    shared = all |> Nx.to_flat_list() |> Enum.take(p)
    # An idea's own difference: the opponents are settled, and it is held three times as tight.
    own =
      f64.(
        List.duplicate(3 * pull, p) ++
          List.duplicate(1.0e9, length(several) + opponents) ++ [1.0e-2]
      )

    # Never worth more than the one before: what else speaks for many copies is the first's worth.
    bends =
      several
      |> Enum.zip(all |> Nx.to_flat_list() |> Enum.drop(p))
      |> Map.new(fn {n, b} -> {n, min(b / @pair, 0.0)} end)

    beliefs =
      games
      |> Enum.map(& &1.idea)
      |> Enum.uniq()
      |> beside(fn idea ->
        mask = f64.(for g <- games, do: if(g.idea == idea, do: 1.0, else: 0.0))
        d = solve(x, y, base, own, mask)
        sds = x |> spread(base, d, own, mask) |> Nx.to_flat_list() |> Enum.take(p)
        moved = d |> Nx.to_flat_list() |> Enum.take(p)

        {idea,
         [names, start, shared, moved, sds]
         |> Enum.zip_with(fn [n, s, a, m, sd] -> {n, {s + a + m, sd}} end)
         |> Map.new()}
      end)
      |> Map.new()

    %{beliefs: beliefs, bends: bends, before: before, after: after_, pull: pull}
  end

  defp several?(spells, name), do: Enum.count(spells, &(&1 == name)) > 1

  # Newton's method on the penalised logistic loss of the games `mask` leaves in. Where nearly all
  # games are foreseen to go one way a whole step goes much too far, so of several lengths the one
  # with the least loss is taken (none at all, if every other is worse or no number).
  defp solve(x, y, offset, penalty, mask) do
    zero = Nx.broadcast(Nx.tensor(0.0, type: :f64), {Nx.axis_size(x, 1)})

    # Once it doesn't move any more it is there.
    Enum.reduce_while(1..12, zero, fn _, b ->
      now = newton(x, y, offset, penalty, mask, b)
      moved = now |> Nx.subtract(b) |> Nx.abs() |> Nx.reduce_max() |> Nx.to_number()
      {if(is_number(moved) and moved < 1.0e-8, do: :halt, else: :cont), now}
    end)
  end

  # The same sum for several things at once, a few on their own cores, in their order.
  defp beside(items, fun) do
    items
    |> Task.async_stream(fun, max_concurrency: 4, timeout: :infinity)
    |> Enum.map(fn {:ok, r} -> r end)
  end

  import Nx.Defn

  defn newton(x, y, offset, penalty, mask, b) do
    p = Nx.sigmoid(offset + Nx.dot(x, b))
    slope = Nx.dot(Nx.transpose(x), mask * (y - p)) - penalty * b
    chol = Nx.LinAlg.cholesky(hessian(x, p, penalty, mask))
    half = Nx.LinAlg.triangular_solve(chol, slope, lower: true)
    step = Nx.LinAlg.triangular_solve(Nx.transpose(chol), half, lower: false)

    # Ever shorter, and none: a column each.
    lengths =
      Nx.tensor([1.0, 0.5, 0.25, 0.1, 0.03, 0.01, 1.0e-3, 1.0e-4, 1.0e-5, 0.0], type: :f64)

    usable = Nx.select(Nx.is_nan(step) or Nx.is_infinity(step), 0.0, step)
    tries = Nx.new_axis(b, 1) + Nx.new_axis(usable, 1) * lengths
    margin = Nx.new_axis(offset, 1) + Nx.dot(x, tries)
    # log(1 + e^m) - y m, without overflow.
    miss = Nx.max(margin, 0.0) + Nx.log1p(Nx.exp(-Nx.abs(margin))) - Nx.new_axis(y, 1) * margin

    loss =
      Nx.sum(Nx.new_axis(mask, 1) * miss, axes: [0]) +
        0.5 * Nx.sum(Nx.new_axis(penalty, 1) * tries * tries, axes: [0])

    Nx.take(tries, Nx.argmin(loss), axis: 1)
  end

  defn misses(x, y, offset, b, mask) do
    p = (offset + Nx.dot(x, b)) |> Nx.sigmoid() |> Nx.clip(1.0e-9, 1.0 - 1.0e-9)
    -Nx.sum(mask * (y * Nx.log(p) + (1.0 - y) * Nx.log(1.0 - p)))
  end

  # The standard deviation of each number: the root of the inverse Hessian's diagonal.
  defn spread(x, offset, b, penalty, mask) do
    p = Nx.sigmoid(offset + Nx.dot(x, b))
    chol = Nx.LinAlg.cholesky(hessian(x, p, penalty, mask))
    half = Nx.LinAlg.triangular_solve(chol, Nx.eye(Nx.axis_size(x, 1), type: :f64), lower: true)
    Nx.sqrt(Nx.sum(half * half, axes: [0]))
  end

  defnp hessian(x, p, penalty, mask) do
    w = mask * p * (1.0 - p)
    Nx.dot(Nx.transpose(x), x * Nx.new_axis(w, 1)) + Nx.make_diagonal(penalty)
  end

  defp pc(x), do: "#{Float.round(100.0 * x, 1)}%"
end
