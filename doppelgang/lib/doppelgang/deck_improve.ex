defmodule Doppelgang.DeckImprove do
  @moduledoc """
  Improves the decks of an environment for as long as it is given (`mix doppelgang.improve <env>`), all of them in every
  turn and every part of each, as one system (`Doppelgang.WholeDeck`). It goes on from an environment whose deck types
  have their networks (`mix doppelgang.train <env> --bootstrap`, `Doppelgang.DeckSet`).

  Each turn:

    1. practice drafts of all decks, the seats being all sorts of people, whose games teach every network of every deck;
    2. one deck (or several, `searches:`) gets more: which cards win in it is found by playing whole decks of its colours against
       a fixed field (`Doppelgang.DeckSearch`), and its deck judge learns the practice games again with what was found.
       Every deck gets its turn equally often, whatever it wins: with more for the weak ones all decks end up alike, and
       what the cards themselves make of a deck is no longer seen (Star Trek, 2 January 2027);
    3. each deck as it is now against as it was, alone among the others as they were, in the same seats of the same
       drafts. A deck stays as it is now, with everything, unless it is clearly worse; then all of it goes back. If all
       decks together are, only those stay that clearly gained. Every third check the decks are held
       against how they were when last proven better instead, so that small losses can't add up unseen.

  The check plays more games than all the rest of a turn. With `check_every:` some turns go without: their decks are kept as
  they are for the time being, and the next check holds the decks against how they were at the last one, so that a deck
  that got clearly worse goes back by all those turns. A run ends with a check, and nothing is published without one.

  After each practice what the deck types look like is worked out again from the decks they built
  (`Doppelgang.TypeTable`), and from there learn the router, which foretells what deck a seat ends in, and what each deck
  would come to (`Doppelgang.DeckChoice`), by which a seat that hasn't settled chooses.

  When asked to, every `hunt` turns, before the practice, it looks for decks nobody drafts yet (`Doppelgang.DeckHunt`) and gives at most
  two of them a place, with all the networks of the deck they come from; a deck that turns out clearly behind another
  of its colours, or the same deck, loses its place. The numbers of practice and check drafts are for ten decks and
  grow with their number, so each deck keeps its games and a turn takes longer: a tenth for each deck more.

  Everything is in `data/train/<env>/improve/`: `state.etf` (a stopped run goes on where it was), `field.etf` (the fixed
  field), `games/<id>.etf` (a type's search games, which its next search learns from too), `proven.etf` (the decks as last
  proven), `checked.etf` (the decks as last checked, while there are turns since), `play/<turn>.etf` (what the play networks learned from in the last turns),
  `tried/<turn>.etf` (what each turn made, kept or not) and `log.md`.
  """

  alias Doppelgang.{
    Builder,
    CardModel,
    CardStats,
    Champion,
    CrashLog,
    DeckChoice,
    DeckHunt,
    DeckNets,
    DeckSearch,
    DeckSet
  }

  alias Doppelgang.{
    Drafter,
    PlayFit,
    Pod,
    Practice,
    QuickGames,
    Seating,
    SavedDrafts,
    SeenFit,
    StageLoop,
    TrainCycle,
    TrainEnv,
    Trophy,
    TypeTable,
    Value,
    WholeDeck,
    Worth
  }

  @doc """
  Runs turns until `hours` have passed or `decks` turns were done. Options: `dir` (default
  `data/train/<env>`), `hours` (3), `decks`, `only` (colour pairs, `["WU", "UR"]`: only these get the search; all
  decks learn), `workers` (one for each core), `scale` (1.0, of all the numbers of games), `practice_pods` (100),
  `check_pods` (200), `check_every` (1: turns from one check of old against new to the next), `worse_by` (1.0: a deck goes back when it is worse by its whole interval, `back?/3`), `router_pods` (40), `quick_games` (0: none, `Doppelgang.QuickGames`), `also` (a folder of
  saved drafts to learn from too, `Doppelgang.SavedDrafts`), `hunt` (0: none; 5: a search for new decks every five turns), `search` (0.5, of a whole search's games), `searches` (1: how many decks get one, the worst first), `publish` (true: each improvement goes to the table's folders), `say`, `clock`
  (seconds). Returns the state.
  """
  def run(env, opts \\ []) do
    cfg = config(env, opts)
    File.mkdir_p!(Path.join(cfg.home, "games"))
    Application.put_env(:doppelgang, :crash_dir, Path.join(cfg.home, "crashes"))

    if cfg.also, do: SavedDrafts.check!(cfg.also, env)

    # A version of a cube that has never been trained goes on from what another version learned.
    with {:ok, other} <- Doppelgang.Versions.start(env),
         do: say(cfg, "#{env} starts from the networks of #{other}")

    if Doppelgang.Environment.other_versions(env) != [],
      do: Doppelgang.Versions.start_training(env, Path.dirname(cfg.home))

    for {stage, dir} <- cfg.dirs, DeckSet.ids(dir) == [] do
      raise ArgumentError,
            "#{env} has no deck types for #{stage}: run mix doppelgang.train #{env} --bootstrap first"
    end

    with %{added: added, aside: aside} when added != [] or aside != [] <-
           DeckSet.pairs(env, cfg.dirs),
         do:
           say(
             cfg,
             "one deck for each pair of colours: new #{Enum.join(added, ", ")}; set aside #{Enum.join(aside, ", ")}"
           )

    for {stage, dir} <- cfg.dirs, do: DeckSet.complete(env, stage, dir)
    for stage <- [:draft, :play], do: DeckSet.share_cards(cfg.dirs.build, cfg.dirs[stage])

    # The networks read what earlier turns showed.
    CardStats.save(CardStats.load(env, cfg.dirs.draft), env, cfg.dirs.draft)

    state = read(cfg, "state.etf") || %{turn: 0, types: %{}, history: []}
    cfg = Map.put(cfg, :field, field(cfg))

    say(
      cfg,
      "\n## #{cfg.name}, #{DateTime.utc_now() |> DateTime.truncate(:second)}: improving all decks, #{cfg.hours} hours"
    )

    loop(cfg, state, cfg.clock.() + round(cfg.hours * 3600), state.turn)
  end

  @doc false
  def config(env, opts) do
    dir = Keyword.get(opts, :dir, Path.join(["data", "train", Atom.to_string(env)]))
    scale = Keyword.get(opts, :scale, 1.0)
    sized = fn n, least -> max(round(n * scale), least) end

    %{
      env: env,
      name: Atom.to_string(env),
      home: Path.join(dir, "improve"),
      dirs: Map.new([:draft, :build, :play], &{&1, Path.join([dir, "#{&1}", "champion"])}),
      identify: Path.join([dir, "identify", "champion"]),
      hours: Keyword.get(opts, :hours, 3.0),
      decks: Keyword.get(opts, :decks),
      only: Enum.map(Keyword.get(opts, :only, []), &colour_key/1),
      try: Keyword.get(opts, :try),
      workers: Keyword.get(opts, :workers, Doppelgang.Workers.default()),
      scale: scale,
      # Practice teaches every deck, a search one: it gets the smaller part of a turn.
      search: Keyword.get(opts, :search, 0.5),
      field_pods: sized.(40, 2),
      practice_pods: Keyword.get(opts, :practice_pods, sized.(100, 2)),
      check_pods: Keyword.get(opts, :check_pods, sized.(200, 2)),
      searches: max(Keyword.get(opts, :searches, 1), 1),
      worse_by: Keyword.get(opts, :worse_by, 1.0),
      check_every: max(Keyword.get(opts, :check_every, 1), 1),
      quick_games: Keyword.get(opts, :quick_games, 0),
      router_pods: Keyword.get(opts, :router_pods, sized.(40, 2)),
      hunt: Keyword.get(opts, :hunt, 0),
      also: Keyword.get(opts, :also),
      publish: Keyword.get(opts, :publish, true),
      say: Keyword.get(opts, :say, &IO.puts/1),
      clock: Keyword.get(opts, :clock, fn -> System.monotonic_time(:second) end)
    }
  end

  defp loop(cfg, state, deadline, first) do
    state = if unchecked(cfg, state) >= cfg.check_every, do: checked(cfg, state), else: state
    started = cfg.clock.()

    cond do
      started >= deadline or (cfg.decks && state.turn - first >= cfg.decks) ->
        finish(cfg, state, "stopped after #{state.turn - first} turns")

      # A turn that couldn't be finished would only cost its time.
      state.turn > first and deadline - started < needed(cfg, state) * 0.8 ->
        finish(cfg, state, "no time for another turn")

      true ->
        state = %{state | turn: state.turn + 1}
        write(cfg, "state.etf", state)
        # (On its own: a turn that breaks afterwards must not have it all done again.)
        state = guarded(cfg, state, fn -> hunt(cfg, state) end)
        state = guarded(cfg, state, fn -> turn(cfg, state) end)
        state = Map.put(state, :turn_seconds, cfg.clock.() - started)
        write(cfg, "state.etf", state)
        loop(cfg, state, deadline, first)
    end
  end

  # Games in a practice draft, and in one of the check (`Doppelgang.WholeDeck.compare/5`).
  @practice_games 28
  @check_games 50

  @doc """
  How many seconds another turn needs, with the check that has to come after it: as long as they took the last time; a check
  there was none of yet as much longer than a turn as it plays more games.
  """
  def needed(cfg, state) do
    turn = Map.get(state, :turn_seconds, 0)
    more = cfg.check_pods * @check_games / max(cfg.practice_pods * @practice_games, 1)
    turn + (Map.get(state, :check_seconds) || turn * more)
  end

  # How many turns there were since the decks were last checked. (A turn that broke may have left some of its own.)
  defp unchecked(cfg, state) do
    left? = File.exists?(Path.join(cfg.home, "checked.etf"))
    max(Map.get(state, :unchecked, 0), if(left?, do: 1, else: 0))
  end

  # A run doesn't end on decks nobody has held against how they were.
  defp finish(cfg, state, why) do
    state = if unchecked(cfg, state) > 0, do: checked(cfg, state), else: state
    say(cfg, why)
    state
  end

  defp checked(cfg, state) do
    started = cfg.clock.()
    state = guarded(cfg, state, fn -> check(cfg, state) end)
    state = Map.put(state, :check_seconds, cfg.clock.() - started)
    write(cfg, "state.etf", state)
    state
  end

  # Whatever breaks is recorded and costs a turn, not the run.
  defp guarded(cfg, state, fun) do
    fun.()
  rescue
    e ->
      CrashLog.record(:crash, e, __STACKTRACE__, %{stage: :improve, env: cfg.env})
      say(cfg, "FAILED, recorded in crashes/: #{Exception.message(e) |> String.slice(0, 200)}")
      state
  end

  defp turn(cfg, state) do
    turn = state.turn
    bots = bots(cfg)
    eager = WholeDeck.eager(bots, for({id, true} <- wanted(cfg, bots), do: id), cfg.try)

    pods =
      WholeDeck.practice(
        cfg,
        bots,
        for_all(bots, cfg.practice_pods),
        100_000_000 + turn * 1000,
        eager
      )

    if pods == [], do: raise("no practice draft worked, see #{cfg.home}/crashes")
    rates = standing(pods)
    say(cfg, "\n### Turn #{turn}\n\npractice, #{length(pods)} drafts:\n\n#{table(rates, bots)}")

    cfg = quick(cfg, pods, turn)
    bots = reindexed(cfg, bots, pods, Map.new(rates, &{&1.id, &1.rate}))
    saved = saved(cfg, state, bots, length(pods))
    learning = Map.merge(cfg, %{play_games: play_games(cfg, turn), saved: saved})
    learned = WholeDeck.learn(learning, bots, pods, turn)
    keep_play_games(cfg, turn, learned.play_games)
    # From here on these drafts can't measure these bots any more, whatever becomes of the turn.
    if saved, do: SavedDrafts.mark(saved, cfg.home, turn)

    # What the turn learned from; what it says of win rates is of `pods` alone. (The packs seen in saved drafts are large,
    # and nothing below reads them.)
    lessons = pods ++ if(saved, do: Enum.map(saved.pods, &without_picks/1), else: [])

    # What the drafts and games showed, for the next ones to read: only now, as nothing may learn from its own result.
    champion = cfg.dirs.draft

    cfg.env
    |> CardStats.load(champion)
    |> CardStats.collect(lessons)
    |> CardStats.save(cfg.env, champion)

    for {id, note} <- Enum.sort(learned.notes), do: say(cfg, "- #{label(bots, id)}: #{note}")
    say(cfg, "- router: #{learned.router_note}")
    say(cfg, "- what decks come to: #{learned.choice_note}")
    say(cfg, "- play networks of all types together: #{learned.play_note}")

    judges = Map.new(learned.decks, fn {id, parts} -> {id, parts.build.deck_value} end)
    searched = next(state, only(rates, bots, cfg.only), cfg.searches)

    decks =
      Enum.reduce(searched, learned.decks, fn id, decks ->
        say(cfg, "\n#{label(bots, id)}, looking for its best cards")
        Map.update!(decks, id, &search(cfg, bots, id, &1, {lessons, judges}, turn))
      end)

    write(cfg, Path.join("tried", "#{turn}.etf"), decks)

    # How the decks were when last checked, for the next check: as they are before the first turn since.
    before = read(cfg, "checked.etf") || %{}
    parts = &WholeDeck.parts(bots, &1)
    # (A deck found since then is held against how it was found.)
    write(cfg, "checked.etf", Map.merge(Map.new(bots.ids, &{&1, parts.(&1)}), before))

    for {id, parts} <- decks, do: WholeDeck.save(cfg.dirs, id, parts, nil)
    DeckChoice.save(learned.choice, cfg.dirs.draft)
    DeckNets.put_router(DeckNets.dir(cfg.dirs.draft), learned.router)

    # The network of all types plays nothing itself, so nothing is checked: the next turn goes on from it.
    if learned.play, do: Value.save(learned.play, Path.join(cfg.dirs.play, "value.etf"))

    state
    |> Map.merge(%{standing: rates, unchecked: Map.get(state, :unchecked, 0) + 1})
    # (When the networks last changed, for what saved drafts still say of them.)
    # (A turn that broke counts in `turn`, not here.)
    |> Map.put(:finished, Map.get(state, :finished, length(Map.get(state, :ended, []))) + 1)
    |> Map.update(:ended, [now()], &Enum.take([now() | &1], 100))
    |> Map.update(:searched, by(searched, turn), &(&1 ++ by(searched, turn)))
    |> then(&weed(cfg, &1, bots, pods))
  end

  # The decks as they are now against how they were at the last check; those that do clearly worse go back to that.
  defp check(cfg, state) do
    turn = state.turn
    since = unchecked(cfg, state)
    now = bots(cfg)

    today = fn decks ->
      Map.new(decks, fn {id, parts} -> {id, DeckSet.today(cfg.env, parts)} end)
    end

    here = &Map.take(today.(&1 || %{}), now.ids)
    before = here.(read(cfg, "checked.etf"))

    # Every third check against the decks as they were last proven.
    proven = read(cfg, "proven.etf")
    checks = Map.get(state, :checks, turn - 1) + 1
    against = if proven != nil and rem(checks, 3) == 0, do: :proven, else: :before
    # (A deck found since then was never proven.)
    old = if against == :proven, do: Map.merge(before, here.(proven)), else: before
    was = WholeDeck.with_decks(now, old)

    # Other drafts each turn: the same ones again would come to favour what happens to do well in them.
    result =
      WholeDeck.compare(cfg, was, now, for_all(now, cfg.check_pods), 800_000_000 + turn * 1000)

    say(
      cfg,
      "\nas they were#{if against == :proven, do: " last proven"} against as they are now" <>
        "#{if since > 1, do: ", #{since} turns later"}:\n\n#{gains(result, now)}"
    )

    {back, stay} = Enum.split_with(Map.keys(old), &back?(result, &1, cfg.worse_by))
    for id <- back, do: WholeDeck.save(cfg.dirs, id, old[id], seen(result, id))
    for id <- stay, r = result.types[id], do: WholeDeck.promote(cfg.dirs, id, r)
    File.rm(Path.join(cfg.home, "checked.etf"))
    if cfg.publish, do: publish(cfg)

    better =
      for {id, r} <- result.types,
          r.gain - r.half > 0,
          id in stay,
          do: {id, WholeDeck.parts(now, id)}

    write(cfg, "proven.etf", Map.merge(proven || before, Map.new(better)))

    if back != [],
      do: say(cfg, "went back as a whole: #{Enum.map_join(back, ", ", &label(now, &1))}")

    state
    |> Map.get(:searched, [])
    |> Enum.reduce(state, fn {id, turn}, state ->
      r = seen(result, id)
      kept = if id in back, do: :old, else: :all
      note(state, id, %{kept: kept, gain: r.gain, half: r.half, old: r.old, new: r.new}, turn)
    end)
    |> Map.merge(%{unchecked: 0, searched: [], checks: checks})
  end

  defp now, do: System.os_time(:second)

  defp without_picks(pod), do: %{pod | seats: Enum.map(pod.seats, &%{&1 | picks: []})}

  defp saved(%{also: nil}, _state, _bots, _drafts), do: nil

  # The more turns have changed the networks since saved drafts were played, the fewer of them are taken.
  defp saved(cfg, state, bots, drafts) do
    saved =
      SavedDrafts.take(cfg.also, cfg.env,
        ids: bots.ids,
        home: cfg.home,
        drafts: drafts,
        ended: Map.get(state, :ended, [])
      )

    say(cfg, "saved drafts: #{saved.note}")
    saved
  end

  # The games of the turns before that the play networks learn from again (`Doppelgang.PlayFit`), the newest first.
  @play_turns 3

  defp play_games(cfg, turn) do
    for t <- (turn - 1)..(turn - @play_turns + 1)//-1,
        games = read(cfg, play_file(t)),
        do: PlayFit.known(games)
  end

  defp keep_play_games(cfg, turn, games) do
    File.mkdir_p!(Path.join(cfg.home, "play"))
    write(cfg, play_file(turn), games)
    File.rm(Path.join(cfg.home, play_file(turn - @play_turns + 1)))
  end

  defp play_file(turn), do: Path.join("play", "#{turn}.etf")

  # What the cards did in quick games of this turn's decks and of the last few turns' (`Doppelgang.QuickGames`), for the fit
  # of what they are worth. A stopped turn goes on with those it played.
  @quick_turns 3

  defp quick(%{quick_games: count} = cfg, pods, turn) when count > 0 do
    decks = for p <- pods, s <- p.seats, do: {s.id, s.deck}
    dir = &Path.join([cfg.home, "quick", to_string(&1)])
    File.rm_rf!(dir.(turn - @quick_turns))

    now =
      QuickGames.play(cfg.env, decks, count,
        workers: cfg.workers,
        seed: turn * 1_000_000,
        dir: dir.(turn)
      )

    before =
      for t <- (turn - @quick_turns + 1)..(turn - 1)//1, g <- QuickGames.saved(dir.(t)), do: g

    say(cfg, "quick games: #{length(now)} of this turn, #{length(before)} of the turns before")
    Map.put(cfg, :quick_worths, SeenFit.quick(now ++ before))
  end

  defp quick(cfg, _pods, _turn), do: cfg

  # `bots` whose index says what their types drafted in `pods`: only that changed on the disk since they were loaded.
  defp reindexed(cfg, bots, pods, won) do
    decks = for p <- pods, s <- p.seats, do: {s.id, s.deck}
    if TypeTable.refresh(cfg.env, cfg.dirs, decks, won), do: bots(cfg), else: bots
  end

  @doc """
  Has the index in `cfg.dirs` say what the types draft now, without any training: `pods` drafts of steered decks are
  counted, and the router learns to choose among them. For networks trained before the index was kept up to date
  (`mix doppelgang.reindex`). Returns what the router made of it.
  """
  def reindex(cfg, pods) do
    TypeTable.refresh(cfg.env, cfg.dirs)
    drafts = WholeDeck.decks(cfg, bots(cfg), pods, 200_000_000)
    TypeTable.refresh(cfg.env, cfg.dirs, drafts)
    # Its old choices were among other types: it has more to learn than in a turn.
    {router, note} = WholeDeck.router(cfg, bots(cfg), 1, epochs: 6, rate: 0.002)
    DeckNets.put_router(DeckNets.dir(cfg.dirs.draft), router)
    note
  end

  # So many drafts that each deck sits in as many as each of ten decks does in `n`.
  defp for_all(bots, n), do: ceil(n * max(length(bots.ids), 10) / 10)

  # Every `cfg.hunt` turns: decks nobody drafts yet.
  defp hunt(cfg, state) do
    if cfg.hunt > 0 and state.turn - Map.get(state, :hunted, 0) >= cfg.hunt do
      bots = bots(cfg)

      say(
        cfg,
        "\n### Turn #{state.turn}: looking for new decks beside the #{length(bots.ids)} known\n"
      )

      found = DeckHunt.run(cfg, bots, 300_000_000 + state.turn * 100_000, scale: cfg.scale)
      say(cfg, "\n" <> DeckHunt.describe(found, bots))
      DeckHunt.settle(cfg, bots, found, state.turn)
      Map.put(state, :hunted, state.turn)
    else
      state
    end
  end

  # How many turns of practice a deck is judged by.
  @recent 3

  defp weed(cfg, state, bots, pods) do
    seats = Enum.flat_map(pods, & &1.seats)
    now = Enum.group_by(seats, & &1.id, & &1.rate)
    was = Map.get(state, :recent, %{})
    recent = Map.new(bots.ids, &{&1, Enum.take([now[&1] || [] | was[&1] || []], @recent)})

    standing =
      Map.new(recent, fn {id, turns} ->
        rates = Enum.concat(turns)
        {id, %{rate: mean(rates), half: half(rates), drafts: length(rates)}}
      end)

    decks = Enum.group_by(seats, & &1.id, & &1.deck)
    gone = DeckHunt.weed(bots, standing, &DeckHunt.apart(decks[&1] || [], decks[&2] || []))
    DeckSet.set_aside(cfg.env, cfg.dirs, gone)

    if gone != [],
      do: say(cfg, "lost their place: #{Enum.map_join(gone, ", ", &label(bots, &1))}")

    Map.put(state, :recent, recent)
  end

  # Fewer check drafts than this can't show a deck to be worse.
  @enough 10

  # What a check says of a deck; one no draft happened to have gained nothing.
  defp seen(result, id),
    do: result.types[id] || %{gain: 0.0, half: 1.0, old: nil, new: nil, pods: 0, worse: false}

  @doc """
  Whether deck `id` goes back to how it was after a check (`Doppelgang.WholeDeck.compare/5`): it does worse by more than the
  share `by` of its interval (1.0: clearly worse; 0.43: more likely than not by four to one), or all decks together do
  clearly, each by too little to be seen, and it isn't one that clearly does better.
  """
  def back?(result, id, by \\ 1.0) do
    case result.types[id] do
      %{worse: true} -> true
      %{gain: gain, half: half} when gain - half > 0 -> false
      %{gain: gain, half: half, pods: pods} when pods >= @enough and gain + by * half < 0 -> true
      _ -> result.gain + result.half < 0
    end
  end

  defp publish(cfg) do
    TrainCycle.publish_decks(cfg.dirs.draft, TrainEnv.dir(cfg.env, :draft))
    TrainCycle.publish_decks(cfg.dirs.build, TrainEnv.dir(cfg.env, :build))
    TrainCycle.publish_decks(cfg.dirs.play, Champion.dir(cfg.env))
  end

  # How each type did in the practice drafts, the worst first; a deck's games hang together, so a draft counts as one.
  defp standing(pods) do
    pods
    |> Enum.flat_map(& &1.seats)
    |> Enum.group_by(& &1.id, & &1.rate)
    |> Enum.map(fn {id, rates} ->
      %{id: id, rate: mean(rates), half: half(rates), drafts: length(rates)}
    end)
    |> Enum.sort_by(&{&1.rate, &1.id})
  end

  @doc """
  The `count` types whose turn it is to have their cards searched: those that had it least often, then those that had it
  longest ago. What they win doesn't matter, so the time a deck was given says nothing of its strength.
  """
  def next(state, rates, count) do
    waiting = Map.get(state, :searched, [])

    had = fn id ->
      turns = for {^id, turn} <- waiting, do: turn
      was = Map.get(state.types, id, %{})

      {Map.get(was, :turns, 0) + length(turns), Enum.max(turns, fn -> Map.get(was, :last, 0) end),
       :erlang.phash2({id, state.turn})}
    end

    rates |> Enum.map(& &1.id) |> Enum.sort_by(had) |> Enum.take(count)
  end

  defp by(ids, turn), do: for(id <- ids, do: {id, turn})

  # The types of the colour pairs asked for (all without any).
  defp only(rates, _bots, []), do: rates

  defp only(rates, bots, pairs) do
    case Enum.filter(rates, &(colour_key(bots.play.entries[&1.id].meta.colours) in pairs)) do
      [] -> raise ArgumentError, "no deck of the colours #{inspect(pairs)} was measured"
      some -> some
    end
  end

  # Whether each type is of the colour pairs asked for (all are, if none were).
  defp wanted(cfg, bots) do
    for id <- bots.ids,
        do: {id, cfg.only == [] or colour_key(bots.play.entries[id].meta.colours) in cfg.only}
  end

  # "WU", "uw" and `[:u, :w]` are the same pair.
  defp colour_key(colours) when is_list(colours), do: colours |> Enum.join() |> colour_key()
  defp colour_key(text), do: text |> String.upcase() |> String.graphemes() |> Enum.sort()

  @doc "`state` with the outcome of the search a type had in `turn`, as the check after it found."
  def note(state, id, outcome, turn \\ nil) do
    turn = turn || state.turn
    gained? = outcome.kept == :all and outcome.gain > 0
    was = Map.get(state.types, id, %{turns: 0, gains: 0})

    now = %{
      turns: was.turns + 1,
      gains: was.gains + if(gained?, do: 1, else: 0),
      last: turn
    }

    line =
      outcome
      |> Map.take([:kept, :gain, :half, :old, :new])
      |> Map.merge(%{id: id, turn: turn})

    %{state | types: Map.put(state.types, id, now), history: state.history ++ [line]}
  end

  ## The bots as they are

  # Loaded afresh each turn. `play` is the shared player (the settings under a type's own).
  @doc false
  def bots(cfg) do
    for {_, dir} <- cfg.dirs, do: DeckNets.invalidate(DeckNets.dir(dir))
    drafter = Drafter.load(cfg.dirs.draft)
    builder = Builder.load(cfg.dirs.build)
    play = Champion.opts(cfg.name, cfg.dirs.play)
    draft = DeckNets.get(drafter.deck_nets)

    build = DeckNets.get(builder.deck_nets)
    own = DeckNets.get(play[:deck_nets])

    # The decks of two colours (`DeckSet.pairs/2`), with networks at every stage.
    ids =
      for id <- draft.entries |> Map.keys() |> Enum.sort(),
          draft.entries[id][:ratings] != nil and build.entries[id][:card_value] != nil,
          %{meta: %{colours: [_, _]}, value: v} when v != nil <- [own.entries[id]],
          do: id

    %{
      ctx: TrainEnv.new(cfg.env, champions: Map.put(cfg.dirs, :identify, cfg.identify)),
      drafter: %{drafter | deck_nets: draft},
      builder: %{builder | deck_nets: build},
      shared: play |> Keyword.delete(:deck_nets) |> Keyword.put(:worth_nets, own),
      play: own,
      ids: ids
    }
  end

  @doc false
  def label(bots, id), do: Map.get(bots.drafter.deck_nets.labels, id, id)

  # The options that play a deck as type `id`: the shared settings, then the type's own.
  @doc false
  def player(shared, entry) do
    own = entry.params |> Champion.skilled() |> Keyword.delete(:perturb)

    nets = [
      consider_model: entry.value,
      hand_model: entry.hand_value,
      card_worth: entry[:ratings]
    ]

    shared |> Keyword.merge(own) |> Keyword.merge(Enum.reject(nets, &(elem(&1, 1) == nil)))
  end

  @doc false
  def steered(bots, id), do: Practice.focus_drafter(bots.drafter, bots.drafter.deck_nets, id)

  # The builder of a deck drafted as type `id`: this type's networks, not those of another deck of the same colours.
  @doc false
  def builder(bots, id), do: own(bots.builder, id)

  @doc false
  def own(%{deck_nets: nets} = builder, id),
    do: %{builder | deck_nets: %{nets | entries: Map.take(nets.entries, [id])}}

  # The fixed field: decks these bots drafted before anything was improved, each seat steered into
  # another type as in `measure/3`. Left to themselves the bots of a new environment nearly all
  # draft the same deck, and a type would learn to beat only that one.
  defp field(cfg) do
    with nil <- read(cfg, "field.etf") do
      bots = bots(cfg)

      decks =
        pmap(1..cfg.field_pods, cfg, fn k ->
          drafters = Map.new(seats(bots, 40_000 + k), fn {i, id} -> {i, steered(bots, id)} end)
          drafts = Pod.draft(bots.ctx, 40_000 + k, drafters)
          Map.values(Pod.decks(bots.ctx, drafts, Map.new(0..7, &{&1, bots.builder})))
        end)
        |> Enum.concat()

      write(cfg, "field.etf", decks)
      decks
    end
    |> List.to_tuple()
  end

  # Which type each seat of the draft `seed` is steered into (`Doppelgang.Seating`).
  @doc false
  def seats(bots, seed) do
    bots.ids
    |> Enum.map(&%{id: &1, colours: bots.play.entries[&1].meta.colours})
    |> Seating.seats(seed)
  end

  ## More for one type

  # The share of a deck a player sees in a game.
  @shown 0.45

  # What wins in decks of these colours, as corrections of the type's card values, which all its parts then share.
  defp search(cfg, bots, id, parts, {pods, judges}, turn) do
    colours = bots.play.entries[id].meta[:colours] || []
    old = %{cards: parts.draft.card_value, play: Map.merge(bots.play.entries[id], parts.play)}
    {spells, _} = DeckSearch.cards(cfg.env, colours)
    names = Enum.map(spells, & &1.name)

    worth =
      names |> Enum.zip(old.cards |> CardModel.predict(spells) |> Nx.to_flat_list()) |> Map.new()

    middle = mean(Map.values(worth))
    prior = Map.new(worth, fn {n, v} -> {n, v - middle} end)
    mine = Keyword.delete(player(bots.shared, old.play), :worth_nets)

    # What the field's cards are worth in their decks, found once: the games then need no other deck's networks.
    shared = Keyword.delete(bots.shared, :worth_nets)
    field = cfg.field |> Tuple.to_list() |> Enum.uniq()
    worths = Map.new(field, &{&1, Worth.settle(bots.shared, &1)[:card_worth]})
    theirs = fn deck -> Keyword.put(shared, :card_worth, worths[deck]) end

    task = %{
      env: cfg.env,
      colours: colours,
      prior: prior,
      field: cfg.field,
      spells: bots.builder.deck_nets.entries[id].params[:spells] || 23,
      play: fn deck, opponent, seed -> versus(deck, mine, opponent, theirs.(opponent), seed) end
    }

    file = Path.join("games", id <> ".etf")
    # Cards on trial are an idea of their own, and games from before say nothing of them.
    tried = for c <- spells, WholeDeck.tried?(c, cfg.try), do: c.name

    past =
      Enum.reject(read(cfg, file) || [], fn g ->
        before_trial?(cfg, g) and Enum.any?(g.spells, &(&1 in tried))
      end)

    found =
      DeckSearch.run(task,
        workers: cfg.workers,
        scale: cfg.scale * cfg.search,
        seed: turn,
        past: past,
        ideas: if(tried == [], do: %{}, else: %{cfg.try => {tried, []}}),
        say: &say(cfg, &1)
      )

    now = &(&1 |> Map.merge(%{deck: nil, round: 0}) |> Map.put_new(:try, cfg.try))
    write(cfg, file, found.games |> Enum.take(-12_000) |> Enum.map(now))
    moved = fn n -> Map.get(found.worth, n, prior[n]) - prior[n] end
    offsets = Map.new(names, &{&1, Map.get(old.cards.offsets, &1, 0.0) + moved.(&1)})
    best = names |> Enum.sort_by(&(-Map.get(found.worth, &1, 0.0))) |> Enum.take(8)

    say(
      cfg,
      "best list \"#{found.idea}\": #{pc(found.rate)} over #{found.played} games; " <>
        "card values: loss #{r4(found.before)} -> #{r4(found.after)}; best #{Enum.join(best, ", ")}"
    )

    # The search's games count as games its cards were seen in (`Doppelgang.SeenFit.known/2`), each for the share of a
    # deck that a game shows: what was learned of a card here isn't given up for what is said of its kind.
    shown =
      found.games
      |> Enum.take(-found.played)
      |> Enum.flat_map(&Enum.uniq(&1.spells))
      |> Enum.frequencies()

    known =
      Map.new(old.cards.offsets, fn {n, _} ->
        {n, SeenFit.known(old.cards, n) + @shown * Map.get(shown, n, 0)}
      end)

    # (The search tries spells only; what is known of lands stays.)
    cards =
      old.cards
      |> Map.put(:known, known)
      |> Map.put(:offsets, Map.merge(old.cards.offsets, offsets))
      |> Map.put(:bends, Map.merge(Map.get(old.cards, :bends, %{}), Map.get(found, :bends, %{})))
      # (Its ratings as far apart as before, as after a fit.)
      |> CardModel.spread_as(old.cards, spells)

    # The judge was fitted on the card values of before the search: with others it has to learn its decks again.
    {parts, note} =
      parts
      |> Map.new(fn {stage, nets} -> {stage, %{nets | card_value: cards}} end)
      |> then(&WholeDeck.rejudge(id, &1, judges, pods, turn))

    say(cfg, "deck judge with the card values found: #{note}")
    parts
  end

  defp versus(deck, mine, opponent, theirs, seed),
    do:
      deck
      |> Trophy.play(
        Keyword.put(mine, :perturb_seed, seed * 4),
        opponent,
        Keyword.put(theirs, :perturb_seed, seed * 4 + 1),
        seed,
        rem(seed, 2)
      )
      |> Trophy.points()

  # Games of a search on trial for the same cards say so (`:try`).
  defp before_trial?(cfg, game), do: cfg.try != nil and Map.get(game, :try) != cfg.try

  ## Small things

  defp pmap(range, cfg, fun),
    do: StageLoop.pmap(range, cfg.workers, nil, %{stage: :improve}, fun) |> Enum.reject(&is_nil/1)

  defp mean([]), do: 0.0
  defp mean(xs), do: Enum.sum(xs) / length(xs)

  defp half(xs) when length(xs) < 2, do: 1.0

  defp half(xs) do
    m = mean(xs)
    1.96 * :math.sqrt(Enum.sum(Enum.map(xs, &((&1 - m) ** 2))) / (length(xs) - 1) / length(xs))
  end

  defp table(rates, bots) do
    "| Deck | Win rate | Drafts |\n|---|---|---|\n" <>
      Enum.map_join(Enum.reverse(rates), "\n", fn r ->
        "| #{label(bots, r.id)} | #{pc(r.rate)} +-#{pc(r.half)} | #{r.drafts} |"
      end) <> "\n"
  end

  defp gains(result, bots) do
    rows =
      result.types
      |> Enum.sort_by(&(-elem(&1, 1).gain))
      |> Enum.map_join("\n", fn {id, t} ->
        "| #{label(bots, id)} | #{pc(t.old)} | #{pc(t.new)} | #{signed(t.gain)} +-#{pc(t.half)}#{if t.worse, do: ", clearly worse"} | #{t.pods} |"
      end)

    "| Deck | Before | Now | Gain | Drafts |\n|---|---|---|---|---|\n#{rows}\n\n" <>
      "all decks #{pc(result.old)} -> #{pc(result.new)}, #{signed(result.gain)} +-#{pc(result.half)}\n"
  end

  defp pc(x), do: "#{Float.round(100.0 * x, 1)}%"
  defp signed(x), do: if(x >= 0, do: "+", else: "") <> "#{Float.round(100.0 * x, 1)} points"
  defp r4(x), do: Float.round(x * 1.0, 4)

  defp say(cfg, text) do
    cfg.say.(text)
    File.write!(Path.join(cfg.home, "log.md"), text <> "\n", [:append])
  end

  defp read(cfg, file) do
    path = Path.join(cfg.home, file)
    if File.exists?(path), do: Doppelgang.Net.read!(path)
  end

  # Written beside and moved into place, so a run stopped at any moment leaves a whole file.
  defp write(cfg, file, term) do
    path = Path.join(cfg.home, file)
    File.mkdir_p!(Path.dirname(path))
    Doppelgang.Net.write(path <> ".new", numbers(term))
    File.rename!(path <> ".new", path)
  end

  @doc false
  # Tensors with their numbers in them: EXLA's are only references into this VM's memory, worth nothing in a file.
  def numbers(%Nx.Tensor{} = t), do: Nx.backend_copy(t, Nx.BinaryBackend)
  def numbers(%_{} = struct), do: struct
  def numbers(%{} = map), do: Map.new(map, fn {k, v} -> {k, numbers(v)} end)

  def numbers([x | _] = list) when not is_number(x) and not is_binary(x),
    do: Enum.map(list, &numbers/1)

  def numbers(tuple) when is_tuple(tuple),
    do: tuple |> Tuple.to_list() |> Enum.map(&numbers/1) |> List.to_tuple()

  def numbers(other), do: other
end
