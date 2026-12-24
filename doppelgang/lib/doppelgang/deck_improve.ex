defmodule Doppelgang.DeckImprove do
  @moduledoc """
  Improves the decks of an environment one at a time, always the worst one next, for as long as it
  is given (`mix doppelgang.improve <env>`). It goes on from an environment whose deck types have
  their networks (`mix doppelgang.train <env> --bootstrap`, `Doppelgang.DeckSet`).

  Each turn:

    1. `measure/3`: whole drafts in which every seat is steered into another deck type and every
       pair of decks plays, so the decks are judged against each other as they are now;
    2. the worst type is improved with all others left as they are. One that was just worked on
       rests a while (longer when it gained nothing), so one hopeless deck doesn't take all the time;
    3. back to 1.

  A type is improved in the order that worked for the first one, blue-green in On a Stick:

    * which cards win in it is found by playing whole decks of its colours against a fixed field
      (`Doppelgang.DeckSearch`), which corrects its card values;
    * its player learns on the best of those decks: judging a play through the opponent's
      next turn, opening hands, and a value network carried on from its own games;
    * real drafts decide (`check/4`): the same pods with the type as it was, with only its new player,
      and with everything new. The new networks stay unless they are clearly worse (`choose/1`):
      what they learned may be too little to measure yet and grow in later turns. So that many
      small losses can't add up unseen, they are held against the type's last proven networks too
      (its anchor). A type is only ever compared with itself.

  Everything is in `data/train/<env>/improve/`: `state.etf` (a stopped run goes on where it was),
  `field.etf` (the fixed field: decks drafted before the first turn), `games/<id>.etf` (a type's search
  games, which its next turn learns from too), `anchors/<id>.etf`, `tried/<id>-<turn>.etf` (what each turn
  made, kept or not) and `log.md`, a line for each turn.
  """

  alias Doppelgang.{
    Builder,
    CardModel,
    Champion,
    CrashLog,
    DeckFit,
    DeckNets,
    DeckSearch,
    DeckSet
  }

  alias Doppelgang.{
    Drafter,
    Personality,
    Pod,
    Practice,
    StageLoop,
    TrainCycle,
    TrainEnv,
    Trophy,
    Value
  }

  @games_a_deck 6

  @doc """
  Runs turns until `hours` have passed or `decks` types had a turn. Options: `dir` (default
  `data/train/<env>`), `hours` (3), `decks`, `only` (colour pairs, `["WU", "UR"]`: the others are measured but have no
  turns), `workers` (one for each core), `scale` (1.0, of all the numbers of games),
  `measure_pods` (100), `check_pods` (90), `publish` (true: each improvement goes to the table's
  folders), `say`, `clock` (seconds). Returns the state.
  """
  def run(env, opts \\ []) do
    cfg = config(env, opts)
    File.mkdir_p!(Path.join(cfg.home, "games"))
    Application.put_env(:doppelgang, :crash_dir, Path.join(cfg.home, "crashes"))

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

    state = read(cfg, "state.etf") || %{turn: 0, types: %{}, history: []}
    cfg = Map.put(cfg, :field, field(cfg))

    say(
      cfg,
      "\n## #{cfg.name}, #{DateTime.utc_now() |> DateTime.truncate(:second)}: improving the worst deck, #{cfg.hours} hours"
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
      workers: Keyword.get(opts, :workers, Doppelgang.Workers.default()),
      scale: scale,
      field_pods: sized.(40, 2),
      measure_pods: Keyword.get(opts, :measure_pods, sized.(100, 2)),
      check_pods: Keyword.get(opts, :check_pods, sized.(90, 2)),
      selfplay: sized.(3000, 20),
      hand_games: sized.(600, 20),
      test_games: sized.(500, 6),
      publish: Keyword.get(opts, :publish, true),
      say: Keyword.get(opts, :say, &IO.puts/1),
      clock: Keyword.get(opts, :clock, fn -> System.monotonic_time(:second) end)
    }
  end

  defp loop(cfg, state, deadline, first) do
    started = cfg.clock.()

    if started >= deadline or (cfg.decks && state.turn - first >= cfg.decks) do
      say(cfg, "stopped after #{state.turn - first} turns: #{standing_line(state)}")
      state
    else
      state = %{state | turn: state.turn + 1}
      bots = bots(cfg)
      rates = measure(cfg, bots, 60_000 * state.turn)
      state = Map.put(state, :standing, rates)
      say(cfg, "\n### Turn #{state.turn}\n\n#{table(rates, bots)}")
      id = worst(state, only(rates, bots, cfg.only))
      write(cfg, "state.etf", state)

      # A turn that couldn't be finished would only cost its time.
      if deadline - cfg.clock.() < Map.get(state, :seconds, 0) * 0.8 do
        say(cfg, "no time for another deck: #{standing_line(state)}")
        state
      else
        begun = cfg.clock.()
        before = Enum.find(rates, &(&1.id == id))
        say(cfg, "worst: #{label(bots, id)} (#{pc(before.rate)} +-#{pc(before.half)})")
        outcome = guarded(cfg, fn -> improve(cfg, bots, id, state.turn) end)
        state = note(state, id, outcome, cfg.clock.() - begun)
        write(cfg, "state.etf", state)
        loop(cfg, state, deadline, first)
      end
    end
  end

  # Whatever breaks is recorded and costs the type its turn, not the run.
  defp guarded(cfg, fun) do
    fun.()
  rescue
    e ->
      CrashLog.record(:crash, e, __STACKTRACE__, %{stage: :improve, env: cfg.env})
      say(cfg, "FAILED, recorded in crashes/: #{Exception.message(e) |> String.slice(0, 200)}")
      %{kept: :failed, gain: 0.0}
  end

  @doc """
  The type to work on: the lowest win rate among those that aren't resting. A type rests one turn
  after a gain and three after none, whether or not its new networks stayed (`state.types`: `%{id => %{rest_until: turn}}`).
  """
  def worst(state, rates) do
    awake = Enum.reject(rates, &((get_in(state.types, [&1.id, :rest_until]) || 0) >= state.turn))
    (if(awake == [], do: rates, else: awake) |> Enum.min_by(&{&1.rate, &1.id})).id
  end

  # The types of the colour pairs asked for (all without any).
  defp only(rates, _bots, []), do: rates

  defp only(rates, bots, pairs) do
    case Enum.filter(rates, &(colour_key(bots.play.entries[&1.id].meta.colours) in pairs)) do
      [] -> raise ArgumentError, "no deck of the colours #{inspect(pairs)} was measured"
      some -> some
    end
  end

  # "WU", "uw" and `[:u, :w]` are the same pair.
  defp colour_key(colours) when is_list(colours), do: colours |> Enum.join() |> colour_key()
  defp colour_key(text), do: text |> String.upcase() |> String.graphemes() |> Enum.sort()

  @doc "`state` with the outcome of a type's turn, which took `seconds`."
  def note(state, id, outcome, seconds) do
    gained? = outcome.kept in [:player, :all] and outcome.gain > 0
    rest = if gained?, do: 1, else: 3
    was = Map.get(state.types, id, %{turns: 0, gains: 0})

    now = %{
      turns: was.turns + 1,
      gains: was.gains + if(gained?, do: 1, else: 0),
      rest_until: state.turn + rest
    }

    line =
      outcome
      |> Map.take([:kept, :gain, :half, :old, :new])
      |> Map.merge(%{id: id, turn: state.turn})

    longest = max(Map.get(state, :seconds, 0), seconds)

    %{state | types: Map.put(state.types, id, now), history: state.history ++ [line]}
    |> Map.put(:seconds, longest)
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

  ## Measuring

  @doc """
  Every type's win rate in whole drafts of these bots, each seat steered into another type, every other seat drafting as
  its type does now and the rest as anybody (`Doppelgang.Personality`), playing each other once: `[%{id:, rate:, half:, drafts:}]`, the worst first.
  """
  def measure(cfg, bots, base) do
    pmap(1..cfg.measure_pods, cfg, fn k ->
      seed = base + k
      seats = seats(bots, seed)
      # Every other seat is measured, drafting as its type does now; the rest are anybody.
      measured? = &(rem(&1 + seed, 2) == 0)

      drafters =
        Map.new(seats, fn {i, id} ->
          drafter = steered(bots, id)
          {i, if(measured?.(i), do: Personality.exact(drafter), else: drafter)}
        end)

      drafts = Pod.draft(bots.ctx, seed, drafters)
      decks = Pod.decks(bots.ctx, drafts, Map.new(0..7, &{&1, bots.builder}))
      players = Map.new(seats, fn {i, id} -> {i, player(bots.shared, bots.play.entries[id])} end)

      for a <- 0..7,
          b <- (a + 1)..7//1,
          seats[a] != seats[b],
          measured?.(a) or measured?.(b) do
        game = seed * 100 + a * 8 + b

        points =
          decks[a]
          |> Trophy.play(players[a], decks[b], players[b], game, rem(game, 2))
          |> Trophy.points()

        for {i, p} <- [{a, points}, {b, 1.0 - points}], measured?.(i), do: {seats[i], seed, p}
      end
    end)
    |> List.flatten()
    |> tap(&if(&1 == [], do: raise("no measuring draft worked, see #{cfg.home}/crashes")))
    |> Enum.group_by(&elem(&1, 0))
    |> Enum.map(fn {id, games} ->
      # A deck's games hang together, so a draft counts as one.
      drafts =
        for {_, gs} <- Enum.group_by(games, &elem(&1, 1)), do: mean(Enum.map(gs, &elem(&1, 2)))

      %{id: id, rate: mean(drafts), half: half(drafts), drafts: length(drafts)}
    end)
    |> Enum.sort_by(&{&1.rate, &1.id})
  end

  # Which type each seat of a pod is steered into. With fewer types than seats some are there twice.
  @doc false
  def seats(bots, seed) do
    :rand.seed(:exsss, {seed, 5, 5})

    bots.ids
    |> Enum.shuffle()
    |> Stream.cycle()
    |> Enum.take(8)
    |> Enum.with_index()
    |> Map.new(fn {id, i} -> {i, id} end)
  end

  ## Improving one type

  defp improve(cfg, bots, id, turn) do
    old = %{
      cards: bots.builder.deck_nets.entries[id].card_value,
      play: bots.play.entries[id]
    }

    colours = bots.play.entries[id].meta[:colours] || []
    {found, cards} = learn_cards(cfg, bots, id, old, colours, turn)
    {play, what} = learn_play(cfg, bots, old.play, found.decks, turn)
    new = %{cards: cards, play: play}
    write(cfg, Path.join("tried", "#{id}-#{turn}.etf"), new)
    anchor = read(cfg, Path.join("anchors", id <> ".etf"))
    r = check(cfg, bots, id, {old, new, anchor}, 5_000_000 + turn * 10_000)

    say(
      cfg,
      "real drafts (#{r.pods}): as it was #{pc(r.old)}, new player #{pc(r.player)}, all new #{pc(r.all)}" <>
        if(anchor, do: ", last proven #{pc(r.anchor)}", else: "") <>
        "; #{%{old: "clearly worse, not kept", player: "the new player kept", all: "everything kept", anchor: "back to the last proven"}[r.kept]}, " <>
        "#{signed(r.gain)} +-#{pc(r.half)}"
    )

    now =
      case r.kept do
        :all -> new
        :player -> %{new | cards: old.cards}
        :anchor -> anchor
        :old -> old
      end

    what = if r.kept == :anchor, do: "back to the last proven", else: what
    if r.kept != :old, do: install(cfg, bots, id, r, now, what)

    # The first turn's anchor is what the type began with, unless what it made is proven better.
    if r.proven or anchor == nil do
      write(cfg, Path.join("anchors", id <> ".etf"), if(r.proven, do: now, else: old))
    end

    %{kept: r.kept, gain: r.gain, half: r.half, old: r.old, new: r[r.kept]}
  end

  # What wins in decks of these colours, as corrections of the type's card values.
  defp learn_cards(cfg, bots, id, old, colours, turn) do
    {spells, _} = DeckSearch.cards(cfg.env, colours)
    names = Enum.map(spells, & &1.name)

    worth =
      names |> Enum.zip(old.cards |> CardModel.predict(spells) |> Nx.to_flat_list()) |> Map.new()

    middle = mean(Map.values(worth))
    prior = Map.new(worth, fn {n, v} -> {n, v - middle} end)
    mine = player(bots.shared, old.play)

    task = %{
      env: cfg.env,
      colours: colours,
      prior: prior,
      field: cfg.field,
      spells: bots.builder.deck_nets.entries[id].params[:spells] || 23,
      play: fn deck, opponent, seed -> versus(deck, mine, opponent, bots.shared, seed) end
    }

    file = Path.join("games", id <> ".etf")

    found =
      DeckSearch.run(task,
        workers: cfg.workers,
        scale: cfg.scale,
        seed: turn,
        past: read(cfg, file) || [],
        say: &say(cfg, &1)
      )

    write(cfg, file, Enum.take(found.games, -12_000) |> Enum.map(&%{&1 | deck: nil, round: 0}))
    moved = fn n -> Map.get(found.worth, n, prior[n]) - prior[n] end
    offsets = Map.new(names, &{&1, Map.get(old.cards.offsets, &1, 0.0) + moved.(&1)})
    best = names |> Enum.sort_by(&(-Map.get(found.worth, &1, 0.0))) |> Enum.take(8)

    say(
      cfg,
      "best list \"#{found.idea}\": #{pc(found.rate)} over #{found.played} games; " <>
        "card values: loss #{r4(found.before)} -> #{r4(found.after)}; best #{Enum.join(best, ", ")}"
    )

    {found, %{old.cards | offsets: offsets}}
  end

  # The type's player taught on half of the search's best decks and tried on the other half.
  defp learn_play(cfg, bots, old, decks, turn) do
    {learn, test} = decks |> Enum.split(max(div(length(decks), 2), 1))
    test = if test == [], do: learn, else: test
    field = Tuple.to_list(cfg.field)
    learn = Enum.take(learn, 320)
    skilled = %{old | params: Champion.skilled(old.params)}

    {hands, hands_line} =
      case DeckFit.hand_value(
             old.hand_value,
             learn,
             field,
             player(bots.shared, skilled),
             cfg.hand_games,
             workers: cfg.workers,
             seed: 900 + turn,
             opponent_agent: bots.shared
           ) do
        {:ok, net, i} ->
          {%{skilled | hand_value: net}, "opening hands #{r4(i.before)} -> #{r4(i.after)}"}

        {:skip, _} ->
          {skilled, "opening hands unchanged"}
      end

    {valued, value_line} = learn_value(cfg, bots, hands, learn, field, turn)
    tries = [old: old, hands: hands] ++ if(valued, do: [value: valued], else: [])
    test = List.to_tuple(test)

    rows =
      pmap(1..cfg.test_games, cfg, fn i ->
        seed = 7_000_000 + turn * 10_000 + i
        :rand.seed(:exsss, {seed, 4, 4})
        deck = elem(test, :rand.uniform(tuple_size(test)) - 1)
        opponent = elem(cfg.field, :rand.uniform(tuple_size(cfg.field)) - 1)

        for {k, e} <- tries,
            do: {k, versus(deck, player(bots.shared, e), opponent, bots.shared, seed)}
      end)
      |> List.flatten()
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Map.new(fn {k, ps} -> {k, mean(ps)} end)

    # The search's decks say which of the new players goes to the real drafts.
    best = tries |> Keyword.delete(:old) |> Enum.max_by(fn {k, _} -> rows[k] end) |> elem(0)

    say(
      cfg,
      "player: #{hands_line}, #{value_line}; on its best lists #{Enum.map_join(tries, ", ", fn {k, _} -> "#{%{old: "as it was", hands: "new hands", value: "own value network too"}[k]} #{pc(rows[k])}" end)}"
    )

    {tries[best], if(best == :value, do: "player and value network", else: "player")}
  end

  defp learn_value(cfg, bots, entry, learn, field, turn) do
    net = entry.value

    named = fn tag, decks ->
      for {d, i} <- Enum.with_index(decks), do: %{id: "#{tag}#{i}", cards: d}
    end

    mine = named.("m", learn)
    agent = Keyword.merge(player(bots.shared, entry), perturb: 0.15, explore_hand: 0.1)

    data =
      Trophy.selfplay(
        %{trophy: %{train: mine ++ mine ++ named.("f", field), eval: []}},
        agent,
        cfg.selfplay,
        workers: cfg.workers,
        seed: 70_000 + turn,
        # A network that reads which type a deck is needs that in the positions it learns from.
        archetype: net[:archetype]
      )

    width = length(Value.names())

    cut = fn pack ->
      if Map.has_key?(net, :archetype), do: pack, else: Value.slice(pack, width)
    end

    [train, held, test] = for k <- [:train, :held, :test], do: cut.(data[k])

    if train.n < 100 or held.n == 0 or test.n == 0 do
      {nil, "value network unchanged"}
    else
      new =
        train
        |> Value.restrict(net)
        |> Value.train(
          model: :mlp,
          start: net,
          epochs: 30,
          rate: 0.0005,
          validation: Value.restrict(held, net)
        )
        |> Map.merge(Map.take(net, [:names, :picks, :columns, :archetype, :student]))

      loss = fn n -> r4(Value.evaluate(n, test).log_loss) end
      {%{entry | value: new}, "value network #{loss.(net)} -> #{loss.(new)}"}
    end
  end

  @doc """
  The type in real drafts, in the same pods and against the same decks: as it was (`old`), its old
  decks with the new player (`player`), and drafted, built and played anew (`all`), and as it last was
  proven (`anchor`, may be nil). The other seats draft as they like. Returns the win rates, which
  one stays (`kept`, `choose/1`), its gain on `old` with the 95% half width, and whether it is
  `proven`: clearly better than the anchor (than `old` without one).
  """
  def check(cfg, bots, id, {old, new, anchor}, base) do
    fresh = with_cards(bots, id, new.cards)
    # Each plays by what cards are worth to it.
    now = Map.put(new.play, :ratings, DeckNets.ratings(new.cards))
    players = {player(bots.shared, old.play), player(bots.shared, now)}

    proven =
      if anchor, do: {with_cards(bots, id, anchor.cards), player(bots.shared, anchor.play)}

    rows =
      pmap(1..cfg.check_pods, cfg, fn k ->
        seed = base + k
        seat = rem(k, 8)
        table = Map.new(0..7, &{&1, bots.drafter})

        draft = fn b ->
          Pod.draft(bots.ctx, seed, Map.put(table, seat, Personality.exact(steered(b, id))))
        end

        one = draft.(bots)
        decks = Pod.decks(bots.ctx, one, Map.new(0..7, &{&1, bots.builder}))

        anew = fn b ->
          mine = draft.(b) |> Enum.find(&(&1.seat == seat))
          Pod.decks(bots.ctx, [mine], %{seat => b.builder})[seat]
        end

        fourth =
          case proven do
            nil -> []
            {b, me} -> [{:anchor, anew.(b), me}]
          end

        rivals = for t <- 1..@games_a_deck, do: {rem(seat + 1 + rem(t, 7), 8), seed * 10 + t}

        for {arm, deck, me} <-
              [
                {:old, decks[seat], elem(players, 0)},
                {:player, decks[seat], elem(players, 1)},
                {:all, anew.(fresh), elem(players, 1)}
              ] ++ fourth,
            into: %{} do
          {arm,
           mean(
             for {o, s} <- rivals, do: versus(deck, me, decks[o], field_player(bots, decks[o]), s)
           )}
        end
      end)

    arms = [:old, :player, :all] ++ if(proven, do: [:anchor], else: [])
    rate = Map.new(arms, fn arm -> {arm, mean(Enum.map(rows, & &1[arm]))} end)
    kept = choose(rows)
    gains = Enum.map(rows, &(&1[kept] - &1.old))

    Map.merge(rate, %{
      kept: kept,
      gain: mean(gains),
      half: half(gains),
      pods: length(rows),
      proven: worse?(rows, if(proven, do: :anchor, else: :old), kept)
    })
  end

  @doc """
  Which networks stay, from the win rates of the same pods (`[%{old:, player:, all:, anchor:}]`, the
  anchor only if there is one): the new ones, unless they are clearly worse than the old ones or
  the anchor (the whole 95% interval of the difference below zero). Everything new goes before the
  new player alone, unless that is clearly better. With neither: the old ones, or the anchor if they
  have become clearly worse than it.
  """
  def choose(rows) do
    anchor? = match?([%{anchor: _} | _], rows)

    sound? = fn arm ->
      not worse?(rows, arm, :old) and not (anchor? and worse?(rows, arm, :anchor))
    end

    cond do
      rows == [] -> :old
      sound?.(:all) and not (sound?.(:player) and worse?(rows, :all, :player)) -> :all
      sound?.(:player) -> :player
      anchor? and worse?(rows, :old, :anchor) -> :anchor
      true -> :old
    end
  end

  # Whether `a` is clearly worse than `b`.
  defp worse?(rows, a, b) do
    gaps = Enum.map(rows, &(&1[a] - &1[b]))
    mean(gaps) + half(gaps) < 0
  end

  # Whoever drafted a deck plays it with its type's networks.
  defp field_player(bots, deck) do
    case DeckNets.route(bots.play, deck) do
      {id, _} -> player(bots.shared, bots.play.entries[id])
      nil -> bots.shared
    end
  end

  # The bots with other card values for one type, in the draft and the build.
  defp with_cards(bots, id, cards) do
    ratings = DeckNets.ratings(cards)

    swap =
      &update_in(&1.deck_nets.entries[id], fn e ->
        Map.merge(e, %{card_value: cards, ratings: ratings})
      end)

    worth = &Map.merge(&1, %{card_value: cards, ratings: ratings})

    %{
      bots
      | drafter: swap.(bots.drafter),
        builder: swap.(bots.builder),
        play: update_in(bots.play.entries[id], worth)
    }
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

  defp install(cfg, bots, id, r, new, what) do
    cards? = r.kept in [:all, :anchor]
    what = if r.kept == :all, do: "card values, " <> what, else: what

    for stage <- [:draft, :build, :play] do
      base = DeckNets.dir(cfg.dirs[stage])
      entry = DeckNets.entry(base, id)

      if stage == :play or cards? do
        meta =
          Doppelgang.DeckLoop.promoted(Map.merge(%{gen: 0, promotions: []}, entry.meta), what, %{
            mean: 0.5 + r.gain / 2,
            low: 0.5 + (r.gain - r.half) / 2,
            pairs: r.pods
          })

        changes =
          if stage == :play,
            do: Map.take(new.play, [:params, :value, :hand_value]),
            else: %{}

        # What cards are worth in the deck, at every stage alike.
        changes = if cards?, do: Map.put(changes, :card_value, new.cards), else: changes

        if stage == :draft, do: DeckNets.remember(base, id, entry)

        DeckNets.put_entry(
          base,
          id,
          entry
          |> Map.take([:params, :value])
          |> Map.merge(changes)
          |> Map.put(:meta, Map.delete(meta, :tried))
        )
      end
    end

    if cfg.publish do
      TrainCycle.publish_decks(cfg.dirs.draft, TrainEnv.dir(cfg.env, :draft))
      TrainCycle.publish_decks(cfg.dirs.build, TrainEnv.dir(cfg.env, :build))
      TrainCycle.publish_decks(cfg.dirs.play, Champion.dir(cfg.env))
    end

    say(cfg, "#{label(bots, id)} has its new networks")
  end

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

  defp standing_line(state) do
    done = Enum.map_join(state.history, "; ", fn h -> "#{h.id} #{h.kept} #{signed(h.gain)}" end)
    if done == "", do: "no deck had a turn", else: done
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
    if File.exists?(path), do: path |> File.read!() |> :erlang.binary_to_term()
  end

  # Written beside and moved into place, so a run stopped at any moment leaves a whole file.
  defp write(cfg, file, term) do
    path = Path.join(cfg.home, file)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path <> ".new", :erlang.term_to_binary(term, [:compressed]))
    File.rename!(path <> ".new", path)
  end
end
