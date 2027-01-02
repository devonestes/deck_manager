defmodule Doppelgang.HandPractice do
  @moduledoc """
  Teaches mulligans from results: plays games in which hands are also kept and sent back against
  the agent's own judgement (`explore:`), notes every hand offered, what was done with it and who
  won, and fits a `Doppelgang.HandModel` to them (`train/3`). `compare/4` measures a model against
  the agent without it on the same decks, opponents and shuffles.
  """

  alias Doppelgang.{Card, CrashLog, Game, HandModel, Trophy}

  @timeout 60_000

  ## Games

  @doc """
  Plays `games` games, each a random deck of `decks` against a random one of `opponents` (lists of
  card names), taking turns to go first, and returns their records, one per player and game:

      %{side: :deck | :opponent, game: i, deck: index in its list, on_play: bool,
        offers: [{hand, size, :keep | :mulligan}], kept: hand, won: 0.0 | 0.5 | 1.0}

  `hand` are card names, `size` the number of cards a kept hand would have had. Options:
  `:agent` and `:opponent_agent` (agent options; the second defaults to the first), `:explore` (the
  chance that a mulligan decision is made at random, default 0.6), `:from` (the first game's number,
  default 1: other numbers are other games), `:seed`, `:workers` (default 3). Games that crash
  or run out of time are logged and left out.
  """
  def games(decks, opponents, games, opts \\ []) do
    {mine, theirs} = {List.to_tuple(decks), List.to_tuple(opponents)}
    agent = Keyword.get(opts, :agent, [])
    other = Keyword.get(opts, :opponent_agent, agent)
    explore = [explore_hand: Keyword.get(opts, :explore, 0.6)]
    from = Keyword.get(opts, :from, 1)
    seed0 = Keyword.get(opts, :seed, 1)

    from..(from + games - 1)//1
    |> each(opts, fn i ->
      {a, b, seed, first} = pairing(seed0, i, tuple_size(mine), tuple_size(theirs))

      sides = [
        {:deck, a, elem(mine, a), agent ++ explore},
        {:opponent, b, elem(theirs, b), other ++ explore}
      ]

      sides = if first == 0, do: sides, else: Enum.reverse(sides)

      case guarded(sides, seed, fn {state, seats} -> finish(state, seats) end) do
        {:ok, {opening, winner}} ->
          for {{side, d, _, _}, p} <- Enum.with_index(sides) do
            %{offers: offers, kept: kept} = opening[p]
            won = if winner == nil, do: 0.5, else: if(winner == p, do: 1.0, else: 0.0)
            {_, against, _, _} = Enum.at(sides, 1 - p)
            # What the other had sent back by the time this player kept.
            theirs = min(length(opening[1 - p].offers), length(offers)) - 1

            %{side: side, game: i, deck: d, on_play: p == 0, offers: offers, kept: kept, won: won}
            |> Map.merge(%{against: against, their_mulligans: max(theirs, 0)})
          end

        :failed ->
          []
      end
    end)
    |> Enum.concat()
  end

  # Which decks meet in game `i`, on which shuffle, and whether the first list's goes first.
  defp pairing(seed0, i, n, m) do
    rng = :rand.seed_s(:exsss, {seed0, i, 61})
    {a, rng} = :rand.uniform_s(n, rng)
    {b, _} = :rand.uniform_s(m, rng)
    {a - 1, b - 1, seed0 * 10_000_000 + i, rem(i, 2)}
  end

  defp each(range, opts, fun) do
    range
    |> Task.async_stream(fun,
      max_concurrency: Keyword.get(opts, :workers, Doppelgang.Workers.default()),
      timeout: :infinity,
      ordered: true
    )
    |> Enum.map(fn {:ok, r} -> r end)
  end

  # Deals, lets both decide on their hands, then hands `{state, seats}` to `rest` (nil: nothing):
  # `{:ok, {opening, what rest gave}}` or `:failed`.
  defp guarded([{_, _, deck_a, opts_a}, {_, _, deck_b, opts_b}], seed, rest) do
    context = %{
      deck_a: deck_a,
      deck_b: deck_b,
      opts_a: opts_a,
      opts_b: opts_b,
      seed: seed,
      first: 0,
      where: :hand_practice
    }

    run = fn ->
      try do
        {state, seats, opening} = opening([deck_a, deck_b], [opts_a, opts_b], seed)
        {opening, rest.({state, seats})}
      rescue
        e ->
          CrashLog.record(:crash, e, __STACKTRACE__, context)
          :failed
      end
    end

    case Trophy.guard(run, @timeout, context) do
      {:ok, :failed} ->
        :failed

      {:ok, result} ->
        {:ok, result}

      other ->
        CrashLog.stopped(other, context)
        :failed
    end
  end

  @doc """
  Deals and lets both agents decide on their opening hands: `{state, seats, opening}`, `seats` as
  `Doppelgang.Game.run/3` takes them and `opening` `%{player => %{offers:, kept:}}`. Player 0 goes first.
  """
  def opening([deck_a, deck_b], [opts_a, opts_b], seed) do
    state =
      [deck_a, deck_b]
      |> Doppelgang.new(seed: seed, first: 0)
      |> Doppelgang.Worth.put([{0, [deck: deck_a] ++ opts_a}, {1, [deck: deck_b] ++ opts_b}])

    seats =
      for {p, deck, their, opts} <- [{0, deck_a, deck_b, opts_a}, {1, deck_b, deck_a, opts_b}],
          into: %{} do
        opts =
          Keyword.merge(opts,
            deck: deck,
            opponent_deck: their,
            perturb_seed: seed * 4 + p
          )

        {p, {Trophy.module(opts), Trophy.module(opts).init(p, opts)}}
      end

    walk(state, seats, %{0 => %{offers: [], kept: nil}, 1 => %{offers: [], kept: nil}})
  end

  defp walk(state, seats, opening) do
    case state.pending do
      {:mulligan, _, _} -> decide(state, seats, opening)
      {:bottom, _, _, _} -> decide(state, seats, opening)
      _ -> {state, seats, opening}
    end
  end

  defp decide(state, seats, opening) do
    %{player: p, kind: kind} = decision = Doppelgang.decision(state)
    {module, agent} = seats[p]
    view = Doppelgang.view(state, p)
    {action, agent} = module.choose(view, decision, agent)
    {:ok, next} = Doppelgang.act(state, action)
    hand = Enum.map(view.hand, & &1.card.name)
    size = 7 - view.players[p].mulligans

    opening =
      case kind do
        :mulligan ->
          o = opening[p]
          kept = if action == :keep, do: hand
          offers = o.offers ++ [{hand, size, action}]
          Map.put(opening, p, %{offers: offers, kept: kept, they: they(view)})

        :bottom ->
          {:bottom, id} = action
          name = Enum.find(view.hand, &(&1.id == id)).card.name
          put_in(opening, [p, :kept], List.delete(opening[p].kept, name))

        _ ->
          opening
      end

    walk(next, Map.put(seats, p, {module, agent}), opening)
  end

  @doc "What the opponent of the player asked in `view` has said of their hand: `:kept`, `:again` (another one, please) or `:open`; nil when nobody is asked."
  def they(%{pending: {:mulligan, asked, again}} = view), do: they(view, asked, again)
  def they(%{pending: {:bottom, _, _, {asked, again}}} = view), do: they(view, asked, again)
  def they(_view), do: nil

  defp they(%{order: order, player: p}, asked, again) do
    them = Enum.find(order, &(&1 != p))

    cond do
      them in asked -> :open
      them in again -> :again
      true -> :kept
    end
  end

  @doc "The cards (names) put back from the hand a player kept (`opening/3`)."
  def back(%{kept: nil}), do: []

  def back(%{kept: kept, offers: offers}) do
    {hand, _, _} = List.last(offers)
    hand -- kept
  end

  defp finish(state, seats), do: Game.run(state, seats, max_decisions: 20_000).result.winner

  ## Training

  @doc """
  Plays `games:` games (`games/4`, whose options it takes) and fits a model:
  `%{model:, report:, records:}`. More options: `:records` (`[{records, decks, opponents}]` of earlier
  runs to learn from too), `:sides` (default `[:deck, :opponent]`: whose hands to learn from), and
  those of `Doppelgang.HandModel.fit/3`.

  The report is on hands of games held out of the fit (`:test`, one game in ten; another tenth
  chooses the epoch): `%{hands:, model:, constant:, rule:, deck:}`, the log losses of
  the model, of the mean win rate, of the same kind of network that reads only what the
  rule reads (the number of lands and the size of the hand), and of one that reads everything but
  the hand (the deck, its size and who goes first).
  """
  def train(decks, opponents, opts \\ []) do
    new = games(decks, opponents, Keyword.get(opts, :games, 1000), opts)
    runs = [{new, decks, opponents} | Keyword.get(opts, :records, [])]
    folds = runs |> Enum.map(fn {r, d, o} -> rows(r, d, o, opts) end) |> join()
    {model, report} = fit(folds, opts)
    %{model: model, report: report, records: new}
  end

  defp join(folds),
    do:
      Map.new([:train, :held, :test], fn k -> {k, Enum.flat_map(folds, &Map.get(&1, k, []))} end)

  @doc """
  Records as `%{train:, held:, test:}` rows for `Doppelgang.HandModel.fit/3`, by whole games. `agents:` are the agent
  options by side (`%{deck:, opponent:}`), which say what the cards are worth in each deck (`Doppelgang.Worth`). With `cards: true` a row is
  `{fn -> examples end, features, won}` (`Doppelgang.HandModel.seen/3`).
  """
  def rows(records, decks, opponents, opts \\ []) do
    sides = Keyword.get(opts, :sides, [:deck, :opponent])
    lists = %{deck: List.to_tuple(decks), opponent: List.to_tuple(opponents)}

    records
    |> Enum.filter(&(&1.side in sides and &1.kept != nil))
    |> Enum.group_by(&{&1.side, &1.deck})
    |> Task.async_stream(
      fn {{side, d}, records} ->
        names = elem(lists[side], d)
        other = if side == :deck, do: :opponent, else: :deck
        agents = Keyword.get(opts, :agents, %{})

        worth = fn side, names ->
          names && Doppelgang.Worth.ratings([deck: names] ++ Map.get(agents, side, []))
        end

        ratings = worth.(side, names)

        for {against, records} <- Enum.group_by(records, & &1[:against]), r <- records do
          theirs = against && elem(lists[other], against)

          deck =
            HandModel.deck(names,
              ratings: ratings,
              against: theirs,
              against_ratings: worth.(other, theirs),
              their_mulligans: r[:their_mulligans] || 0
            )

          x = HandModel.features(deck, r.kept, r.on_play)

          if opts[:cards] do
            sides = Map.take(deck, [:names, :size, :environment, :their_mulligans, :they, :sides])
            hand = {r.kept, back(r)}
            {fold(r.game), {fn -> HandModel.seen(sides, [hand], r.on_play) end, x, r.won}}
          else
            {fold(r.game), {x, r.won}}
          end
        end
      end,
      max_concurrency: Keyword.get(opts, :workers, Doppelgang.Workers.default()),
      timeout: :infinity
    )
    |> Enum.flat_map(fn {:ok, rows} -> rows end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  defp fold(i) do
    case rem(div(i, 2), 10) do
      0 -> :test
      1 -> :held
      _ -> :train
    end
  end

  @doc "Fits a model on `folds` (`rows/4`) and measures it: `{model, report}` (see `train/3`)."
  def fit(folds, opts \\ []) do
    train = Map.get(folds, :train, [])
    held = Map.get(folds, :held, [])
    test = Map.get(folds, :test, [])
    model = HandModel.fit(train, held, opts)

    only = fn keep? ->
      mask = Enum.map(HandModel.names(), keep?)
      cut = fn rows -> for {x, y} <- rows, do: {mask(x, mask), y} end
      net = HandModel.fit(cut.(train), cut.(held), Keyword.drop(opts, [:start, :rate, :epochs]))
      HandModel.log_loss(net, cut.(test))
    end

    mean = Enum.sum(Enum.map(train, &elem(&1, 1))) / max(length(train), 1)

    {model,
     %{
       hands: %{train: length(train), held: length(held), test: length(test)},
       model: HandModel.log_loss(model, test),
       constant: HandModel.log_loss(mean, test),
       rule: only.(&(&1 == "cards" or &1 =~ ~r/^\d lands$/)),
       deck: only.(&(&1 in ["cards", "on the play"] or String.starts_with?(&1, "deck:")))
     }}
  end

  defp mask(x, mask), do: for({v, true} <- Enum.zip(x, mask), do: v)

  ## Measuring

  @doc """
  `candidate` against `reference` (agent options that differ only in how they judge opening hands),
  each playing the same decks against the same opponents on the same shuffles. Both decide on their
  hands in every game; where they end up with the same start the rest is the same game, so it
  counts as no difference and is played only once.

  Returns `%{games:, differ:, reference:, candidate:, gain:, low:, high:, openings:}`: win rates, the mean
  difference with its 95% interval (paired by game), and the records (as `games/4`'s, `won` nil)
  of both sides' opening hands. Options: `:opponent_agent` (default `reference`), `:seed`,
  `:from`, `:workers`, `:shared` (default true; false skips the games without a difference, whose
  results only the two win rates need).
  """
  def compare({decks, opponents}, candidate, reference, games, opts \\ []) do
    {mine, theirs} = {List.to_tuple(decks), List.to_tuple(opponents)}
    other = Keyword.get(opts, :opponent_agent, reference)
    from = Keyword.get(opts, :from, 1)
    seed0 = Keyword.get(opts, :seed, 1)
    shared? = Keyword.get(opts, :shared, true)

    results =
      each(from..(from + games - 1)//1, opts, fn i ->
        {a, b, seed, first} = pairing(seed0, i, tuple_size(mine), tuple_size(theirs))
        {me, them} = {elem(mine, a), elem(theirs, b)}

        sides = fn opts ->
          pair = [{:deck, a, me, opts}, {:opponent, b, them, other}]
          if first == 0, do: pair, else: Enum.reverse(pair)
        end

        start = fn opts -> guarded(sides.(opts), seed, fn {state, _} -> state end) end
        play = fn opts -> guarded(sides.(opts), seed, fn {s, seats} -> finish(s, seats) end) end

        points = fn
          {:ok, {_, ^first}} -> 1.0
          {:ok, {_, nil}} -> 0.5
          {:ok, _} -> 0.0
          :failed -> 0.5
        end

        with {:ok, {o_ref, s_ref}} <- start.(reference),
             {:ok, {o_new, s_new}} <- start.(candidate) do
          record = &Map.merge(&1[first], %{deck: a, on_play: first == 0})
          openings = {record.(o_ref), record.(o_new)}

          cond do
            s_ref != s_new ->
              {points.(play.(reference)), points.(play.(candidate)), true, openings}

            shared? ->
              play.(reference) |> points.() |> then(&{&1, &1, false, openings})

            true ->
              {0.5, 0.5, false, openings}
          end
        else
          _ -> nil
        end
      end)
      |> Enum.reject(&is_nil/1)

    {gain, half} = results |> Enum.map(fn {r, c, _, _} -> c - r end) |> Trophy.interval()
    mean = fn k -> Enum.sum(Enum.map(results, &elem(&1, k))) / length(results) end

    %{
      games: length(results),
      differ: Enum.count(results, &elem(&1, 2)),
      reference: mean.(0),
      candidate: mean.(1),
      gain: gain,
      low: gain - half,
      high: gain + half,
      openings: %{
        reference: Enum.map(results, &elem(elem(&1, 3), 0)),
        candidate: Enum.map(results, &elem(elem(&1, 3), 1))
      }
    }
  end

  @doc """
  How often opening sevens were kept, `%{lands: %{number => {hands, kept share}}, colours: %{...}}`,
  from records with `offers` of the decks `decks`: by the number of lands, and, for hands of 2 to 5
  lands, by whether those make `:all`, `:some` or `:none` of the deck's colours.
  """
  def keep_rates(records, decks) do
    decks = List.to_tuple(decks)

    offers =
      for %{offers: [{hand, 7, action} | _], deck: d} <- records do
        lands = for n <- hand, c = Card.get(n), Card.land?(c), do: Card.land_colours(c)
        {length(lands), match(elem(decks, d), lands), action == :keep}
      end

    rate = fn rows, key ->
      rows
      |> Enum.group_by(key, &elem(&1, 2))
      |> Map.new(fn {k, kept} -> {k, {length(kept), Enum.count(kept, & &1) / length(kept)}} end)
    end

    %{
      lands: rate.(offers, &elem(&1, 0)),
      colours: offers |> Enum.filter(&(elem(&1, 0) in 2..5)) |> rate.(&elem(&1, 1))
    }
  end

  defp match(deck, lands) do
    colours = HandModel.deck(deck).colours
    made = List.flatten(lands)

    case Enum.count(colours, &(&1 in made or :any in made)) do
      n when n == length(colours) -> :all
      0 -> :none
      _ -> :some
    end
  end
end
