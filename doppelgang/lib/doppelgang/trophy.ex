defmodule Doppelgang.Trophy do
  @moduledoc """
  A test bed for how well the agent plays: human-built decks whose quality is known.

  `decks/2` gives a set's trophy decks (an event that reached 7 wins, built by a top player as
  `Doppelgang.SeventeenLands.top?/3` defines them, 40 cards the engine can play) and 0-2-win
  decks, each split into train and eval by the draft's id, from `data/17lands/<set>_decks.etf` (`dir:` another folder).
  An environment without such data finds its decks by self-play instead (`Doppelgang.Discovery`),
  cached in `data/discovered/<env>_trophy.etf`.

  Two measures, both on eval decks only, every pair of decks played twice (decks and seats
  swapped), so a pair's two games share the decks and cancel the advantage of going first:

    * `mirror/5`: a candidate agent against a reference on pairs of trophy decks. The result
      is the candidate's mean points per pair (win 1, draw 0.5) with a 95% interval across
      pairs; games that crash or time out count as draws and are tallied.
    * `gap/4`: the same agent on both sides, a trophy deck against a 0-2-win deck. A better
      player gets more from a better deck, so the trophy decks' score should rise as play
      improves.

  `selfplay/4` plays train decks against each other and records positions for training a
  value network, with the agent's choices perturbed (`Doppelgang.Agents.Perturb`) or, as the
  control, random casts, passes and attacks.
  """

  alias Doppelgang.{Card, CrashLog, Game, SeventeenLands, Value, Worth}
  alias Doppelgang.Agents.Rules

  @timeout 60_000
  # Long, since a game given up is a game lost to learning, and it's always the slow ones: with five minutes on a busy
  # machine the decks that play long games were hardly seen.
  @game_timeout 1_800_000

  ## Decks

  @doc """
  `%{trophy: %{train: [deck], eval: [deck]}, low: %{...}}`, a deck `%{id: draft id, cards:
  [names], wins:, games:}`. Cached in `data/17lands/<set>_trophy.etf`. Without 17lands data they
  are found by self-play, which takes many minutes, and kept in `data/discovered`; the tests read
  a fixed set instead (`config :doppelgang, discovered_dir:, trophy_dir:`).
  """
  def decks(set \\ "fdn", opts \\ []) do
    dir = Keyword.get(opts, :dir, dir(:trophy_dir, "data/17lands"))
    path = Path.join(dir, "#{set}_trophy.etf")

    found =
      Path.join(
        Keyword.get(opts, :discovered_dir, dir(:discovered_dir, "data/discovered")),
        "#{set}_trophy.etf"
      )

    rebuild? = Keyword.get(opts, :rebuild, false)

    human = Path.join(dir, "#{set}_decks.etf")

    cond do
      File.exists?(human) and File.exists?(path) and not rebuild? ->
        path |> File.read!() |> :erlang.binary_to_term()

      File.exists?(human) ->
        decks = build_decks(human, opts)
        File.write!(path, :erlang.term_to_binary(decks))
        decks

      File.exists?(found) and not rebuild? ->
        found |> File.read!() |> :erlang.binary_to_term()

      true ->
        decks = Doppelgang.Discovery.decks(set, opts)
        File.mkdir_p!(Path.dirname(found))
        File.write!(found, :erlang.term_to_binary(decks))
        decks
    end
  end

  defp dir(key, default), do: Application.get_env(:doppelgang, key, default)

  defp build_decks(source, opts) do
    blob = source |> File.read!() |> :erlang.binary_to_term()
    names = List.to_tuple(blob.names)
    min_rate = Keyword.get(opts, :min_rate, 0.6)
    min_games = Keyword.get(opts, :min_games, 50.0)

    playable =
      blob.decks
      |> Enum.filter(&(&1.build == 0))
      |> Enum.flat_map(fn d ->
        cards =
          d
          |> SeventeenLands.decode_deck(names)
          |> Enum.flat_map(fn {n, k} -> List.duplicate(n, k) end)

        if length(cards) == 40 and Enum.all?(cards, &Card.card?/1),
          do: [
            %{
              id: d.draft_id,
              cards: cards,
              wins: d.wins,
              games: d.games,
              top: top?(d, min_rate, min_games)
            }
          ],
          else: []
      end)

    trophy = Enum.filter(playable, &(&1.top and &1.wins >= 7))
    low = playable |> Enum.filter(&(&1.wins <= 2 and &1.games >= 3)) |> sample(length(trophy))

    %{trophy: split(trophy), low: split(low)}
  end

  defp top?(d, min_rate, min_games), do: SeventeenLands.top?(d, min_rate, min_games)

  # A fixed sample, by draft id.
  defp sample(decks, n), do: decks |> Enum.sort_by(&:erlang.phash2({&1.id, :low})) |> Enum.take(n)

  @doc "Decks as `%{train: [deck], eval: [deck]}`, split by deck id (at least two eval decks when there are that many)."
  def split(decks) do
    {eval, train} = Enum.split_with(decks, &(rem(:erlang.phash2({&1.id, :split}), 5) == 0))
    # A small collection still needs two eval decks to pair.
    {more, train} = Enum.split(train, max(2 - length(eval), 0))
    %{train: train, eval: eval ++ more}
  end

  ## Playing

  @doc "The agent module for agent options: the entity agent when they have `entity:`, else the rules."
  def module(opts),
    do: if(Keyword.has_key?(opts, :entity), do: Doppelgang.Entity.Agent, else: Rules)

  @doc """
  The result of `a` (a deck, with agent options) against `b`: `:win`, `:loss`, `:draw`,
  `:crash` or `:timeout`; `a` plays first when `first` is 0.
  """
  def play(deck_a, opts_a, deck_b, opts_b, seed, first) do
    {opts_a, opts_b} = {Worth.settle(opts_a, deck_a), Worth.settle(opts_b, deck_b)}

    {decks, agents, me} =
      if first == 0,
        do: {[deck_a, deck_b], [{module(opts_a), opts_a}, {module(opts_b), opts_b}], 0},
        else: {[deck_b, deck_a], [{module(opts_b), opts_b}, {module(opts_a), opts_a}], 1}

    context = %{
      deck_a: deck_a,
      opts_a: opts_a,
      deck_b: deck_b,
      opts_b: opts_b,
      seed: seed,
      first: first
    }

    run =
      guard(
        fn ->
          try do
            Game.play(decks, agents, seed: seed, first: 0, max_decisions: 20_000).result
          rescue
            e in Doppelgang.GameGuard.MemoryLimit ->
              CrashLog.record(:memory, e, __STACKTRACE__, context)
              :crash

            e ->
              CrashLog.record(:crash, e, __STACKTRACE__, context)
              :crash
          catch
            kind, reason ->
              CrashLog.record(:crash, {kind, reason}, __STACKTRACE__, context)
              :crash
          end
        end,
        @timeout,
        context
      )

    case run do
      {:ok, %{winner: ^me}} ->
        :win

      {:ok, %{winner: nil}} ->
        :draw

      {:ok, %{winner: _}} ->
        :loss

      {:ok, :crash} ->
        :crash

      stopped ->
        CrashLog.stopped(stopped, context)
        if stopped == :timeout, do: :timeout, else: :crash
    end
  end

  def points(:win), do: 1.0
  def points(:draw), do: 0.5
  def points(:loss), do: 0.0
  def points(_), do: 0.5

  @doc """
  `candidate` against `reference` (agent options) on `pairs` pairs of eval trophy decks:
  `%{mean:, low:, high:, pairs:, tally:}` (the interval is 95%, across pairs).
  """
  def mirror(decks, candidate, reference, pairs, opts \\ [])

  def mirror(%{trophy: %{eval: []}}, _candidate, _reference, _pairs, _opts), do: no_decks(:mirror)

  def mirror(decks, candidate, reference, pairs, opts) do
    eval = decks.trophy.eval
    seed = Keyword.get(opts, :seed, 1)

    jobs =
      for i <- 1..pairs do
        rng = :rand.seed_s(:exsss, {seed, i, 31})
        {a, b} = two(eval, rng)
        {i, a.cards, b.cards, seed * 10_000_000 + i}
      end

    results =
      run(jobs, opts, fn {_i, a, b, s} ->
        [
          play(a, with_seed(candidate, s, 0), b, with_seed(reference, s, 1), s, 0),
          play(b, with_seed(candidate, s, 2), a, with_seed(reference, s, 3), s, 1)
        ]
      end)

    summary(results)
  end

  @doc """
  The same agent (`agent` options) on both sides, an eval trophy deck against an eval 0-2-win
  deck, `pairs` pairs: the trophy decks' result as for `mirror/5`.
  """
  def gap(decks, agent, pairs, opts \\ [])

  def gap(%{trophy: %{eval: []}}, _agent, _pairs, _opts), do: no_decks(:gap)
  def gap(%{low: %{eval: []}}, _agent, _pairs, _opts), do: no_decks(:gap)

  def gap(decks, agent, pairs, opts) do
    seed = Keyword.get(opts, :seed, 1)

    jobs =
      for i <- 1..pairs do
        rng = :rand.seed_s(:exsss, {seed, i, 37})
        {t, rng} = pick(decks.trophy.eval, rng)
        {l, _} = pick(decks.low.eval, rng)
        {i, t.cards, l.cards, seed * 10_000_000 + i}
      end

    results =
      run(jobs, opts, fn {_i, t, l, s} ->
        [
          play(t, with_seed(agent, s, 0), l, with_seed(agent, s, 1), s, 0),
          play(l, with_seed(agent, s, 2), t, with_seed(agent, s, 3), s, 0) |> flip()
        ]
      end)

    summary(results)
  end

  defp flip(:win), do: :loss
  defp flip(:loss), do: :win
  defp flip(other), do: other

  defp with_seed(opts, seed, k), do: Keyword.put(opts, :perturb_seed, seed * 4 + k)

  defp run(jobs, opts, fun) do
    jobs
    |> Task.async_stream(fun,
      max_concurrency: Keyword.get(opts, :workers, Doppelgang.Workers.default()),
      timeout: :infinity
    )
    |> Enum.map(fn {:ok, r} -> r end)
  end

  @doc "Mean, 95% interval and result tally of pairs of results."
  def summary(results) do
    scores = for pair <- results, do: Enum.sum(Enum.map(pair, &points/1)) / length(pair)
    {mean, half} = interval(scores)
    tally = results |> List.flatten() |> Enum.frequencies()
    %{mean: mean, low: mean - half, high: mean + half, pairs: length(scores), tally: tally}
  end

  @doc "The mean of `scores` and the half-width of its 95% interval."
  def interval(scores) do
    n = length(scores)
    mean = Enum.sum(scores) / n
    var = Enum.sum(for s <- scores, do: (s - mean) * (s - mean)) / max(n - 1, 1)
    {mean, 1.96 * :math.sqrt(var / n)}
  end

  @doc "A one-line description of a result from `mirror/5` or `gap/4`."
  def describe(r) do
    "#{pct(r.mean)} [#{pct(r.low)}, #{pct(r.high)}] over #{r.pairs} pairs (#{2 * r.pairs} games), " <>
      "crashes #{Map.get(r.tally, :crash, 0)}, timeouts #{Map.get(r.tally, :timeout, 0)}"
  end

  defp pct(x), do: "#{Float.round(100 * x, 1)}%"

  # An evaluation with no decks to play can't say anything: no pairs, an interval spanning
  # everything, so nothing is promoted and nothing is ruled out.
  defp no_decks(what) do
    require Logger
    Logger.warning("Trophy.#{what}: no evaluation decks, nothing played")
    %{mean: 0.5, low: 0.0, high: 1.0, pairs: 0, tally: %{}}
  end

  # Two different decks, or the one there is against itself.
  defp two(list, rng) do
    {a, rng} = pick(list, rng)

    case List.delete(list, a) do
      [] ->
        {a, a}

      rest ->
        {b, _} = pick(rest, rng)
        {a, b}
    end
  end

  defp pick(list, rng) do
    {i, rng} = :rand.uniform_s(length(list), rng)
    {Enum.at(list, i - 1), rng}
  end

  ## Statistics of play

  @doc """
  `Doppelgang.Replay.Stats` tables (`%{0 => ..., :all => ...}`) of `games` games between random
  eval trophy decks, both seats the agent `agent`, recorded from one seat's side (alternating),
  to set beside top players' (`mix doppelgang.replay human fdn`).
  """
  def trace_stats(decks, agent, games, opts \\ []) do
    seed = Keyword.get(opts, :seed, 1)
    pool = decks.trophy.eval

    1..games
    |> Task.async_stream(
      fn i ->
        rng = :rand.seed_s(:exsss, {seed, i, 43})
        {a, b} = two(pool, rng)
        user = rem(i, 2)
        agents = [{Rules, agent}, {Rules, agent}]
        decks = [a.cards, b.cards]

        task =
          Task.async(fn ->
            try do
              Doppelgang.Replay.Trace.play(decks, agents,
                seed: seed * 10_000_000 + i,
                first: 0,
                max_decisions: 20_000,
                user: user
              )
            rescue
              _ -> nil
            end
          end)

        case Task.yield(task, @timeout) || Task.shutdown(task, :brutal_kill) do
          {:ok, %{result: %{winner: w}, segments: segments}} ->
            %{archetype: 0, won: w == user, on_play: user == 0, segments: segments}

          _ ->
            nil
        end
      end,
      max_concurrency: Keyword.get(opts, :workers, Doppelgang.Workers.default()),
      timeout: :infinity
    )
    |> Enum.flat_map(fn
      {:ok, nil} -> []
      {:ok, game} -> [game]
    end)
    |> Doppelgang.Replay.Stats.collect()
  end

  ## Self-play positions

  @doc """
  Plays `games` games between random trophy train decks, both seats with the agent options
  `agent`, and returns `%{train: pack, held: pack, test: pack}`, the packed positions (features
  at every 4th finished exchange, both sides, with who won; see `Doppelgang.Value.pack/1`) by
  fold of whole games.

  `random:` (default 0) is the share of casting/passing and attack decisions replaced by a
  random option, the `mix doppelgang.value` way of exploring; perturbation is the agent option
  `perturb:`.
  """
  def selfplay(decks, agent, games, opts \\ []) do
    seed0 = Keyword.get(opts, :seed, 1)
    random = Keyword.get(opts, :random, 0.0)
    pool = decks.trophy.train
    league = Keyword.get(opts, :league, [])
    share = Keyword.get(opts, :league_share, 0.25)
    archetype = Keyword.get(opts, :archetype)

    by_fold =
      1..games
      |> Task.async_stream(
        fn i ->
          rng = :rand.seed_s(:exsss, {seed0, i, 41})
          {a, rng} = pick(pool, rng)
          {b, _} = pick(pool, rng)
          seed = seed0 * 10_000_000 + i
          rival = rival(league, share, seed)

          {fold(i),
           timed(
             fn -> positions([a.cards, b.cards], seed, agent, random, rival, archetype) end,
             %{
               deck_a: a.cards,
               deck_b: b.cards,
               opts_a: agent,
               opts_b: rival || agent,
               seed: seed,
               first: 0
             }
           )}
        end,
        max_concurrency: Keyword.get(opts, :workers, Doppelgang.Workers.default()),
        timeout: :infinity
      )
      |> Enum.map(fn {:ok, r} -> r end)
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    Map.new([:train, :held, :test], fn k -> {k, Value.join(Map.get(by_fold, k, []))} end)
  end

  # A game that never ends is given up (no positions) after `@game_timeout`.
  defp timed(fun, context) do
    case guard(fun, @game_timeout) do
      {:ok, pack} ->
        pack

      other ->
        CrashLog.stopped(other, Map.put(context, :where, :selfplay))
        Value.pack([])
    end
  end

  # Runs `fun` in its own process under `Doppelgang.GameGuard`'s memory limit and `timeout` ms:
  # `{:ok, value}`, `:timeout`, `:memory`, or `{:exit, reason}`.
  @doc false
  def guard(fun, timeout, context \\ %{}),
    do: Doppelgang.GameGuard.run(fun, timeout: timeout, context: context)

  defp fold(i) do
    case rem(i, 10) do
      0 -> :test
      1 -> :held
      _ -> :train
    end
  end

  # The agent options of seat 1 in a league game (a past champion, `share` of the games), else
  # nil: it plays like seat 0.
  defp rival([], _share, _seed), do: nil

  defp rival(league, share, seed) do
    rng = :rand.seed_s(:exsss, {seed, 5, 43})
    {u, rng} = :rand.uniform_s(rng)
    {i, _} = :rand.uniform_s(length(league), rng)
    if u < share, do: Enum.at(league, i - 1)
  end

  defp positions(decks, seed, agent, random, rival, archetype) do
    state = Doppelgang.new(decks, seed: seed)

    agents =
      Map.new([0, 1], fn p ->
        opts =
          [
            deck: Enum.at(decks, p),
            opponent_deck: Enum.at(decks, 1 - p),
            perturb_seed: seed * 2 + p
          ] ++
            if(p == 1 and rival != nil, do: rival, else: agent)

        {p, {module(opts), module(opts).init(p, opts)}}
      end)

    state =
      Worth.put(state, [
        {0, [deck: hd(decks)] ++ agent},
        {1, [deck: List.last(decks)] ++ (rival || agent)}
      ])

    rng = :rand.seed_s(:exsss, {seed, 7, 11})
    {final, snapshots} = walk(state, agents, random, 0, rng, [])

    case Doppelgang.result(final).winner do
      nil -> Value.pack([])
      winner -> Value.pack(for {s, p} <- snapshots, do: row(archetype, s, p, p == winner))
    end
  rescue
    e ->
      Doppelgang.CrashLog.record(:crash, e, __STACKTRACE__, %{
        deck_a: Enum.at(decks, 0),
        deck_b: Enum.at(decks, 1),
        opts_a: agent,
        opts_b: rival || agent,
        seed: seed,
        first: 0,
        where: :selfplay
      })

      Value.pack([])
  end

  @doc """
  One game of `decks` (the first plays first) by agents with `options`, with what it teaches: `%{winner:, hands:
  %{player => %{cards:, back:, their_mulligans:}}, positions: %{player => pack}}`, the positions as `selfplay/4` takes them, one in
  eight finished exchanges, with the inputs of environment `set`. Nil if it crashed or took too long (recorded).
  """
  def record(decks, options, seed, set) do
    options = Enum.zip_with(options, decks, &Worth.settle/2)

    context = %{
      deck_a: hd(decks),
      deck_b: List.last(decks),
      opts_a: hd(options),
      opts_b: List.last(options),
      seed: seed,
      first: 0,
      set: set,
      where: :record
    }

    run = fn ->
      try do
        {state, agents, opening} = Doppelgang.HandPractice.opening(decks, options, seed)

        {final, snapshots} =
          walk(state, agents, 0.0, 0, :rand.seed_s(:exsss, {seed, 7, 11}), [], 8)

        winner = Doppelgang.result(final).winner

        Doppelgang.Agents.Lessons.judge(fn p ->
          if winner == nil, do: 0.5, else: if(winner == p, do: 1.0, else: 0.0)
        end)

        opening =
          Map.new(opening, fn {p, o} ->
            {p,
             %{
               kept: o.kept,
               sent: length(o.offers),
               back: Doppelgang.HandPractice.back(o),
               they: o[:they]
             }}
          end)

        teaches(final, snapshots, decks, opening, set)
      rescue
        e ->
          CrashLog.record(:crash, e, __STACKTRACE__, context)
          nil
      end
    end

    case guard(run, @game_timeout, context) do
      {:ok, result} ->
        result

      other ->
        CrashLog.stopped(other, context)
        nil
    end
  end

  @doc """
  What a game that ended as `final` teaches, as `record/4` gives it: `snapshots` are its positions (`moment/3`), `opening` each
  player's hand as kept (names), how many hands it was offered and the cards it put back, `%{player => %{kept:, sent:, back:}}`.
  """
  def teaches(final, snapshots, decks, opening, set) do
    winner = Doppelgang.result(final).winner

    %{
      winner: winner,
      shown:
        for p <- [0, 1], into: %{} do
          {p, shown(final, snapshots, Enum.at(decks, p), p, opening[p].kept, p == 0)}
        end,
      hands:
        for {p, %{kept: [_ | _] = kept}} <- opening, into: %{} do
          their_mulligans = max(min(opening[1 - p].sent, opening[p].sent) - 1, 0)
          back = Map.get(opening[p], :back, [])
          they = Map.get(opening[p], :they)
          {p, %{cards: kept, back: back, they: they, their_mulligans: their_mulligans}}
        end,
      positions:
        for p <- [0, 1], into: %{} do
          rows =
            if winner,
              do: for({s, ^p} <- snapshots, do: row(set, s, p, p == winner)),
              else: []

          {p, Value.pack(rows)}
        end
    }
  end

  # What a game showed of a player's cards, hand and plays (`Doppelgang.CardStats.collect/2`): `snapshots` are the
  # positions of the game, newest first.
  defp shown(final, snapshots, deck, p, kept, first?) do
    alias Doppelgang.{CardStats, State, Traits}
    player = State.player(final, p)
    names = fn zone -> Enum.map(zone, & &1.card.name) end
    held = names.(player.hand)
    seen = deck -- names.(player.library)
    twice = seen -- Enum.uniq(seen)
    died = for o <- player.graveyard, Card.permanent?(o.card), do: o.card.name

    # In what state of the game each card came to hand.
    {_, when_drawn} =
      snapshots
      |> Enum.reverse()
      |> Enum.reduce({MapSet.new(kept || []), %{}}, fn
        {s, ^p}, {known, acc} ->
          mine = State.player(s, p)
          lead = mine.life - State.player(s, State.next_player(s, p)).life
          fresh = for n <- names.(mine.hand), n not in known, uniq: true, do: n

          state =
            cond do
              lead <= -5 -> [:behind]
              lead >= 5 -> [:ahead]
              true -> []
            end

          {MapSet.union(known, MapSet.new(fresh)), Map.merge(acc, Map.new(fresh, &{&1, state}))}

        _, acc ->
          acc
      end)

    cards =
      for name <- Enum.uniq(seen) do
        {name,
         [:drawn, if(name in held, do: :held, else: :used)] ++
           if(name in (kept || []), do: [], else: [:late]) ++
           if(name in twice, do: [:second], else: []) ++
           if(name in died, do: [:died], else: []) ++ Map.get(when_drawn, name, [])}
      end

    plays =
      final.events
      |> Enum.reverse()
      |> Enum.reduce({0, []}, fn
        {:turn, _, _}, {turn, acc} ->
          {turn + 1, acc}

        {:cast, ^p, name, _}, {turn, acc} when is_binary(name) ->
          {turn,
           if(Card.card?(name),
             do: [CardStats.kind(Traits.of(Card.get(name)), turn) | acc],
             else: acc
           )}

        _, acc ->
          acc
      end)
      |> elem(1)

    %{
      cards: cards,
      # How many copies of each card came to hand or play, lands too: what the game was played with.
      seen: Enum.frequencies(seen),
      plays: Enum.uniq(plays),
      lands: Enum.count(deck, &Card.land?(Card.get(&1))),
      hand: kept && CardStats.like(Doppelgang.HandModel.shape(kept, first?))
    }
  end

  # A position to learn from: its inputs, who won, and every object in it.
  defp row(set, s, p, won?),
    do:
      {inputs(set, s, p), won?, s |> Doppelgang.Objects.position(p) |> Doppelgang.Objects.pack()}

  # Features, with the player's archetype mixture after them when `archetype` (a set) is given.
  defp inputs(nil, s, p), do: Value.features(s, p)
  defp inputs(set, s, p), do: Value.inputs(%{archetype: set}, s, p)

  @doc """
  The positions of a game to learn from so far, `{finished exchanges, [{state, player}]}` (`{0, []}` at first), after `state`,
  in which a player is to decide: of the positions in which an exchange is finished every `every`th is one.
  """
  def moment({n, acc}, state, every) do
    settled? = state.stack == [] and state.pending == nil and state.priority != nil
    n = if settled?, do: n + 1, else: n
    {n, if(settled? and rem(n, every) == 0, do: [{state, 0}, {state, 1} | acc], else: acc)}
  end

  defp walk(state, agents, random, n, rng, acc, every \\ 4) do
    case Doppelgang.decision(state) do
      nil ->
        {state, acc}

      decision ->
        {n, acc} = moment({n, acc}, state, every)
        view = Doppelgang.view(state, decision.player)
        {mod, st} = agents[decision.player]
        {action, st} = mod.choose(view, decision, st)
        agents = Map.put(agents, decision.player, {mod, st})
        {roll, rng} = :rand.uniform_s(rng)

        {action, rng} =
          case explorable(state, decision, action) do
            [_, _ | _] = options when roll < random ->
              {i, rng} = :rand.uniform_s(length(options), rng)
              {Enum.at(options, i - 1), rng}

            _ ->
              {action, rng}
          end

        {:ok, state} = Doppelgang.act(state, action)
        walk(state, agents, random, n, rng, acc, every)
    end
  end

  # Casting and passing at priority, unless the agent's choice is a land play or a fetch
  # land; attacking or not with each creature.
  defp explorable(state, %{kind: :priority, options: options}, action) do
    if land_action?(state, action),
      do: [],
      else: Enum.filter(options, &(&1 == :pass or match?({:cast, _}, &1)))
  end

  defp explorable(_state, %{kind: :attack, options: options}, _action), do: options
  defp explorable(_state, _decision, _action), do: []

  defp land_action?(_state, {kind, _}) when kind in [:play_land, :play_land_back], do: true

  defp land_action?(state, {:activate, id, _}) do
    case Doppelgang.State.permanent(state, id) do
      nil -> false
      o -> Card.land?(o.card)
    end
  end

  defp land_action?(_state, _action), do: false
end
