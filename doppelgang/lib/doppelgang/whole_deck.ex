defmodule Doppelgang.WholeDeck do
  @moduledoc """
  Every network of a deck is a part of one system: this trains all of them, for all decks of an environment, from the
  same games, and judges, keeps or takes back each deck as a whole.

    * `practice/4`: drafts in which every seat is steered into another type and is somebody
      (`Doppelgang.Personality`), every deck is built a little differently, and all decks of a pod play each other. One
      set of drafts and games teaches every part of every deck in it. In every second draft the types are curious
      (`curious/1`): they take and play what they know least about, and in each game some cards of their decks are
      strangers (`strangers/4`), so that also a card that boosters rarely hold is seen.
    * `learn/4`: from them what each card is worth to each type, by the cards its players saw (`Doppelgang.SeenFit`),
      each type's picks and pick timing (draft), the choice of the deck's cards and
      the deck judge (build), opening hands, the judge of positions and the ranking of options (play, from all types' games
      first and those of the last turns too: `Doppelgang.PlayFit`), and the router that says which deck a seat is heading for. Each part goes on from what it was, at the epoch that predicts games it
      hasn't seen best, so none gets worse at what it does; whether the deck got better is for `compare/4`.
    * `compare/4`: the decks as they were and as they are now, in the same seats of the same drafts among the same other
      people. A deck stays new unless it is clearly worse, and then all of it goes back.
  """

  alias Doppelgang.{
    BuildStudent,
    Card,
    CardModel,
    CardNet,
    Companion,
    DeckChoice,
    DeckFit,
    DeckImprove,
    DeckNets,
    DeckSearch,
    DraftLoop,
    DraftRouter,
    Environment,
    HandModel,
    Judgement,
    ManaFit,
    Personality,
    PickModel,
    PickTiming,
    PlayFit,
    Pod,
    SeenFit,
    StageLoop,
    TimingLoop,
    Trophy,
    Worth
  }

  alias Doppelgang.Agents.Lessons

  # How a deck is built in practice: each card's worth moved a little, so that builds differ and the better ones show.
  @build_noise 0.6
  @teach 0.03
  # Decisions of every kind drawn by lot, so that there are games with what nobody would have done.
  @vary 0.03
  # Spells of a curious deck that are others in each game.
  @strangers 4
  # Fewer check drafts than this can't show a deck to be worse.
  @enough 10

  ## Practice

  @doc "Plays `pods` practice drafts (seeds from `base`). A list of pods."
  def practice(cfg, bots, pods, base, eager \\ nil) do
    Lessons.init_table()
    Lessons.drain()
    builder = noisy(bots.builder)

    # In every second draft the bots are curious about the cards they have seen little of (and eager for some, if any
    # are): a card that is never played can never show what it is worth.
    wondering = curious(eager || bots)
    trying = {wondering, noisy(wondering.builder), strange(bots)}

    pmap(1..pods, cfg, {{bots, builder, %{}}, trying}, fn {usual, trying}, k ->
      {bots, builder, strange} = if rem(k, 2) == 0, do: trying, else: usual
      seed = base + k
      seats = DeckImprove.seats(bots, seed)
      drafters = Map.new(seats, fn {i, id} -> {i, DeckImprove.steered(bots, id)} end)
      drafts = Pod.draft(bots.ctx, seed, drafters)
      builders = Map.new(seats, fn {i, id} -> {i, DeckImprove.own(builder, id)} end)
      decks = Pod.decks(bots.ctx, drafts, builders)

      games =
        for a <- 0..7, b <- (a + 1)..7//1, seats[a] != seats[b] do
          game = seed * 100 + a * 8 + b

          side =
            &{&1, seats[&1], strangers(decks[&1], strange[seats[&1]], @strangers, {game, &1})}

          game(bots, side.(a), side.(b), game)
        end
        |> Enum.reject(&is_nil/1)
        # A draft's positions are 10 MB, and a turn holds all its drafts: what nothing learns from goes at once.
        |> Enum.map(&%{&1 | positions: PlayFit.thinned(&1.positions)})

      lesson(bots, seed, seats, drafts, decks, games)
    end)
  end

  @doc """
  What the draft `seed` teaches, a pod of `practice/5`: who sat where (`seats`), the `drafts` and `decks` of the seats and
  their `games` (`game_lesson/5`).
  """
  def lesson(bots, seed, seats, drafts, decks, games) do
    points = games |> Enum.flat_map(& &1.points) |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    %{
      seed: seed,
      games: for(g <- games, do: Map.drop(g, [:points])),
      seats:
        for %{seat: i} = d <- drafts, points[i] != nil do
          %{
            id: seats[i],
            seat: i,
            rate: mean(points[i]),
            deck: decks[i],
            pool: Enum.map(d.picks, & &1.name),
            rows: DraftLoop.pick_rows(bots.ctx, d),
            picks: for(%{rows: [_, _ | _]} = p <- d.timing, do: PickTiming.pack(p))
          }
        end
    }
  end

  # In log-odds: about what lies between a middling card and a very good one.
  @eager 0.5

  @doc """
  `bots` whose types `ids` want the cards `what` names (`tried?/2`) more than they have learned to (`nil` without `what`):
  they draft and play them, so that there are games to learn their worth from. Practice only.
  """
  def eager(_bots, _ids, nil), do: nil

  def eager(bots, ids, what) do
    decks =
      for id <- ids, into: %{} do
        parts = parts(bots, id)
        cards = parts.draft.card_value

        offsets =
          Map.new(cards.offsets, fn {name, x} ->
            {name,
             if(Card.card?(name) and tried?(Card.get(name), what),
               do: x + @eager * CardModel.unit(cards),
               else: x
             )}
          end)

        {id,
         Map.new(parts, fn {stage, nets} ->
           {stage, %{nets | card_value: %{cards | offsets: offsets}}}
         end)}
      end

    with_decks(bots, decks)
  end

  # Games seen at which a card is half as interesting as one never seen.
  @few 10.0

  @doc """
  `bots` whose types think the more of a card the less they have seen of it in their games (`Doppelgang.SeenFit.known/2`):
  as much as an eager one of a card never seen, a little of one seen in a hundred games. So every card a deck could play
  gets its games, and the more the less is known of it. Practice only.
  """
  def curious(bots) do
    decks =
      for id <- bots.ids, into: %{} do
        parts = parts(bots, id)
        cards = parts.draft.card_value

        eager = @eager * CardModel.unit(cards)

        offsets =
          Map.new(cards.offsets, fn {name, x} ->
            if Card.card?(name) and not Card.land?(Card.get(name)),
              do: {name, x + eager * :math.sqrt(@few / (@few + SeenFit.known(cards, name)))},
              else: {name, x}
          end)

        {id,
         Map.new(parts, fn {stage, nets} ->
           {stage, %{nets | card_value: %{cards | offsets: offsets}}}
         end)}
      end

    with_decks(bots, decks)
  end

  @doc "For each type of `bots` what could stand in its decks, for `strangers/4`: `[{name, mana value, how little is known of it}]`."
  def strange(bots) do
    env = Environment.parse!(to_string(bots.ctx.name))

    Map.new(bots.ids, fn id ->
      cards = parts(bots, id).draft.card_value
      {spells, _} = DeckSearch.cards(env, bots.play.entries[id].meta[:colours] || [])

      {id,
       for(
         c <- spells,
         do: {c.name, min(Card.mana_value(c), 7), @few / (@few + SeenFit.known(cards, c.name))}
       )}
    end)
  end

  @doc """
  `deck` (names) with `count` of its spells changed for others of about their cost out of `spells`
  (`[{name, mana value, weight}]`), each as likely as its weight: the least known cards come most often, whether or not they
  were in the draft. Practice only, and fixed by `seed`; nil for `spells` changes nothing.
  """
  def strangers(deck, nil, _count, _seed), do: deck

  def strangers(deck, spells, count, seed) do
    # (A companion's condition must stay met.)
    if Companion.chosen(deck), do: deck, else: changed(deck, spells, count, seed)
  end

  defp changed(deck, spells, count, seed) do
    rng = :rand.seed_s(:exsss, :erlang.phash2({:strangers, seed}))

    places =
      for {n, i} <- Enum.with_index(deck), not Card.land?(Card.get(n)), do: {i, Card.get(n)}

    {keyed, rng} =
      Enum.map_reduce(places, rng, fn place, rng ->
        {x, rng} = :rand.uniform_s(rng)
        {{x, place}, rng}
      end)

    {deck, _} =
      keyed
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.take(count)
      |> Enum.reduce({deck, rng}, fn {_, {i, card}}, {deck, rng} ->
        cost = min(Card.mana_value(card), 7)
        near = for {n, c, w} <- spells, abs(c - cost) <= 1, n not in deck, do: {n, w}
        {name, rng} = weighed(near, rng)
        {if(name, do: List.replace_at(deck, i, name), else: deck), rng}
      end)

    deck
  end

  defp weighed([], rng), do: {nil, rng}

  defp weighed(choices, rng) do
    {x, rng} = :rand.uniform_s(rng)
    left = x * Enum.sum(Enum.map(choices, &elem(&1, 1)))

    name =
      Enum.reduce_while(choices, left, fn {name, w}, left ->
        if left <= w, do: {:halt, name}, else: {:cont, left - w}
      end)

    # (What rounding leaves over is the last one's.)
    {if(is_number(name), do: choices |> List.last() |> elem(0), else: name), rng}
  end

  @doc "Whether `card` is of the kind `what`: a subtype (\"vehicle\") or a trait (\"trait:removal\", `Doppelgang.Traits`)."
  def tried?(_card, nil), do: false

  def tried?(card, "trait:" <> trait) do
    Doppelgang.Traits.names()
    |> Enum.zip(Doppelgang.Traits.vector(card))
    |> Enum.any?(fn {n, x} -> to_string(n) == trait and x > 0 end)
  end

  def tried?(card, what), do: Enum.any?(card.subtypes, &(String.downcase(to_string(&1)) == what))

  defp noisy(builder) do
    entries =
      Map.new(builder.deck_nets.entries, fn {id, e} ->
        {id, %{e | params: Keyword.put(e.params, :card_noise, @build_noise)}}
      end)

    put_in(builder.deck_nets.entries, entries)
  end

  # One game with everything it teaches: who won, both opening hands, positions from both sides, and (in the
  # teacher's table) how a deeper look ranked options.
  defp game(bots, {a, id_a, deck_a}, {b, id_b, deck_b}, seed) do
    # Who begins must not depend on the seat.
    sides = [{a, id_a, deck_a}, {b, id_b, deck_b}]
    sides = if rem(:erlang.phash2(seed), 2) == 0, do: sides, else: Enum.reverse(sides)

    options =
      for {_, id, _} <- sides do
        bots.shared
        |> DeckImprove.player(bots.play.entries[id])
        |> Keyword.merge(
          perturb: 0.15,
          vary: @vary,
          explore_hand: 0.05,
          explore_keep: 0.2,
          teach_rate: @teach,
          teach_as: {id, div(seed, 100)}
        )
      end

    decks = Enum.map(sides, &elem(&1, 2))
    set = to_string(bots.ctx.name)

    case Trophy.record(decks, options, seed, set) do
      nil -> nil
      seen -> game_lesson(sides, options, seed, set, seen)
    end
  end

  @doc """
  What the game `seed` in environment `set` teaches: its `sides` (`[{seat, type id, deck}]`, the first playing first), their
  agents' `options` and what was `seen` of it (`Doppelgang.Trophy.record/4`).
  """
  def game_lesson(sides, options, seed, set, seen) do
    %{winner: winner, hands: hands, positions: positions, shown: shown} = seen
    decks = Enum.map(sides, &elem(&1, 2))
    ratings = for {o, deck} <- Enum.zip(options, decks), do: Worth.ratings([deck: deck] ++ o)
    won = fn p -> if winner == nil, do: 0.5, else: if(winner == p, do: 1.0, else: 0.0) end

    %{
      seed: seed,
      decks: decks,
      ids: Enum.map(sides, &elem(&1, 1)),
      won: winner,
      shown: shown,
      points: for({{seat, _, _}, p} <- Enum.with_index(sides), do: {seat, won.(p)}),
      hands:
        for {{_, id, deck}, p} <- Enum.with_index(sides), kept = hands[p] do
          other = 1 - p

          hand =
            HandModel.deck(deck,
              ratings: Enum.at(ratings, p),
              against: Enum.at(decks, other),
              against_ratings: Enum.at(ratings, other),
              their_mulligans: kept.their_mulligans,
              environment: set
            )

          {id, HandModel.features(hand, kept.cards, p == 0), won.(p)}
        end,
      # The same hands by their cards, in the same order.
      kept:
        for {_, p} <- Enum.with_index(sides), kept = hands[p] do
          Map.merge(
            %{side: p, back: []},
            Map.take(kept, [:cards, :back, :they, :their_mulligans])
          )
        end,
      positions: for({{_, id, _}, p} <- Enum.with_index(sides), do: {id, positions[p]})
    }
  end

  ## Learning

  @doc """
  All parts of all types learned from `pods` (`practice/4`), and from some free drafts more which deck to go for: the
  router and `Doppelgang.DeckChoice`. Returns `%{decks: %{id => %{draft:, build:, play:}}, router:, choice:, notes: %{id => text}}`, for each stage the entry's networks.

  `cfg.saved` (`Doppelgang.SavedDrafts.take/3`) are drafts of the finished bots, played to measure them. There the luck of
  the draw, the drafts and the positions teach as they do in practice, so card worths, mana, the deck judge, picks, their
  timing and the play networks learn from them too. Not the builder and the opening hands: those bots build only the deck
  and keep only the hands they already think best, so these drafts never show what the others would have done.
  """
  def learn(cfg, bots, pods, turn) do
    taught =
      Enum.group_by(Lessons.drain(), fn {{{id, _}, _}, _, _} -> id end, fn {{{_, pod}, piece}, x,
                                                                            v} ->
        {piece, x, v, pod}
      end)

    saved = Map.get(cfg, :saved) || %{pods: [], play: nil}
    own = Enum.flat_map(pods, fn pod -> Enum.map(pod.seats, &Map.put(&1, :pod, pod.seed)) end)

    drafts =
      own ++
        for(p <- saved.pods, s <- p.seats, do: Map.merge(s, %{pod: p.seed, saved: true}))

    timings = Map.new(bots.ids, &{&1, bots.drafter.deck_nets.entries[&1].timing})
    place = to_string(bots.ctx.name)
    drafted = bots.drafter.deck_nets.entries

    timings =
      TimingLoop.learn(timings, drafts, turn,
        place: place,
        ratings: Map.new(bots.ids, &{&1, drafted[&1][:ratings]}),
        workers: cfg.workers
      )

    # What cards are worth, first, to all types at once: every game says something of each side's cards, and what a
    # card did in one deck says something of it in another. The other parts read it.
    played = for p <- pods ++ saved.pods, g <- p.games, g.won != nil, do: g
    {he, tr} = Enum.split_with(played, &held?(div(&1.seed, 100)))
    was = Map.new(bots.ids, &{&1, bots.builder.deck_nets.entries[&1].card_value})

    {cards, cards_note} =
      case SeenFit.fit(was, tr, he, quick: Map.get(cfg, :quick_worths)) do
        {:ok, cards, i} -> {cards, "#{r3(i.before)} -> #{r3(i.after)}#{quick_note(cfg, i)}"}
        {:skip, _} -> {was, "as they were"}
      end

    # And what mana is worth, by the luck of the draw, with what the judges' word is worth beside it.
    judges = Map.new(bots.ids, &{&1, bots.builder.deck_nets.entries[&1].deck_value})
    mana = Map.new(judges, fn {id, judge} -> {id, judge[:mana] || ManaFit.new()} end)

    {mana, mana_note} =
      case ManaFit.fit(mana, tr, he) do
        {:ok, mana, i} ->
          {mana, "#{r3(i.before)} -> #{r3(i.after)}#{DeckFit.cards_note(i[:cards])}"}

        {:skip, _} ->
          {mana, "as it was"}
      end

    blend = (judges |> Map.values() |> hd())[:blend]
    blend = Judgement.weigh(blend, judges, mana, played, workers: cfg.workers)

    mana_note =
      if blend,
        do: "#{mana_note}, the judge's word #{r3(blend.trust)}, cards #{r3(blend.weight)}",
        else: "#{mana_note}, too few games to weigh it"

    {hands, hand_notes} = hands(cfg, bots, played, cards)
    judges = judges(judges, cards, mana, blend, played, turn, cfg.workers)

    # How a game stands and what a play is worth in it: from everybody's games first, those of the last turns too.
    new = play_games(pods, taught)

    played_by =
      PlayFit.learn(
        Map.new(bots.ids, &{&1, bots.play.entries[&1].value}),
        bots.shared[:consider_model],
        [new | Map.get(cfg, :play_games, [])] ++ List.wrap(saved.play),
        cfg.workers
      )

    begin = beginnings(bots, drafts, cards, turn)

    decks =
      Map.new(bots.ids, fn id ->
        {id,
         deck(
           %{bots: bots, turn: turn, judge: judges[id], mana_note: mana_note, begin: begin},
           id,
           pods ++ saved.pods,
           Enum.filter(drafts, &(&1.id == id)),
           {played_by.nets[id], played_by.notes[id]},
           timings[id],
           {cards[id], cards_note},
           {hands[id], hand_notes[id]}
         )}
      end)

    free = free(cfg, bots, turn, true)
    {router, note} = routed(cfg, bots, free, turn, [])
    {choice, choice_note} = choice(bots, drafts ++ Enum.flat_map(free, & &1.seats), turn)

    %{
      decks: Map.new(decks, fn {id, {parts, _}} -> {id, parts} end),
      notes: Map.new(decks, fn {id, {_, note}} -> {id, note} end),
      router: router,
      router_note: note,
      choice: choice,
      choice_note: choice_note,
      # What all types' play networks go on from the next time, and a type found later begins with; and the games to keep.
      play: played_by.common,
      play_note: played_by.note,
      play_games: new
    }
  end

  @doc "What the play networks learn from in `pods` and the options `taught` in them (`Doppelgang.PlayFit.keep/2`)."
  def play_games(pods, taught) do
    PlayFit.keep(
      for(p <- pods, g <- p.games, g.won != nil, do: {p.seed, g.positions}),
      taught
    )
  end

  defp deck(
         %{
           bots: bots,
           turn: turn,
           judge: {judge, judge_note},
           mana_note: mana_note,
           begin: begin
         },
         id,
         pods,
         drafts,
         {value, value_note},
         timing,
         {cards, cards_note},
         {hand, hand_note}
       ) do
    draft = bots.drafter.deck_nets.entries[id]
    build = bots.builder.deck_nets.entries[id]
    games = for p <- pods, g <- p.games, id in g.ids, g.won != nil, do: Map.put(g, :pod, p.seed)
    own = for g <- games, {^id, deck} <- Enum.zip(g.ids, g.decks), do: deck

    ratings = DeckNets.ratings(cards)
    place = to_string(bots.ctx.name)

    # A draft's result is mostly luck, and practice drafts and builds stray on purpose: to imitate those that ended well
    # would be to learn their straying. What they did more than those that ended badly is what counts.
    better = advantage(drafts)

    picks = pick_rows(drafts, better)

    {he, tr} = split(picks)

    {pick, pick_note} =
      bots.ctx.cards
      |> DeckFit.pick(draft.pick, tr, he,
        seed: turn,
        place: place,
        ratings: ratings,
        begin: begin.pick
      )
      |> part(draft.pick)

    # Which of its pool's cards the decks that won played, and those that lost didn't.
    pools = pools(drafts, ratings, bots.ctx.values, better)
    {held_pools, taught_pools} = split(pools)

    builds =
      for {pod, p} <- pools,
          {x, in?} <- Enum.zip(p.rows, p.in),
          do: {pod, {x, in?, pod, p.weight}}

    {he, tr} = split(builds)

    {student, student_note} =
      build.student
      |> DeckFit.student(tr, he,
        seed: turn,
        pools: {taught_pools, held_pools},
        place: place,
        ratings: ratings,
        begin: begin.student
      )
      |> part(build.student)

    # What it has now seen decks do, it may be asked about.
    judge = Doppelgang.Builder.learned(judge, own)

    note =
      "#{length(drafts)} drafts#{saved_note(drafts)}, #{length(games)} games, #{length(Enum.uniq(own))} decks; card values #{cards_note}, " <>
        "picks #{pick_note}, building #{student_note}, deck judge #{judge_note}, mana #{mana_note}, hands #{hand_note}, " <>
        value_note

    {%{
       draft: %{card_value: cards, pick: pick, timing: timing},
       build: %{card_value: cards, student: student, deck_value: judge},
       play: %{card_value: cards, value: value, hand_value: hand}
     }, note}
  end

  # Every pick of the drafts with the packs its seat had seen, `better` how much better than usual its draft went.
  defp pick_rows(drafts, better) do
    for d <- drafts,
        weight = better.(d),
        row <- DraftLoop.with_seen(d.rows),
        do: {d.pod, Map.put(row, :weight, weight)}
  end

  # The pools of the drafts as `Doppelgang.DeckFit.student/4` takes them.
  defp pools(drafts, ratings, values, better) do
    for d <- drafts, not saved?(d) do
      rows = build_rows(d, ratings, values)

      {d.pod,
       %{
         pool: d.pool,
         asked: Enum.map(rows, &elem(&1, 0)),
         rows: Enum.map(rows, &elem(&1, 1)),
         in: Enum.map(rows, &elem(&1, 2)),
         weight: better.(d)
       }}
    end
  end

  # What the parts of picks and building that read single cards begin with, for types whose own know nothing yet: what the
  # drafts of all types say, each beside what its own network says. A type's own few drafts go on from there.
  defp beginnings(bots, drafts, cards, turn) do
    better = advantage(drafts)
    place = to_string(bots.ctx.name)
    ratings = Map.new(cards, fn {id, model} -> {id, DeckNets.ratings(model)} end)
    own = Enum.group_by(drafts, & &1.id)
    nets = bots.drafter.deck_nets.entries
    builders = bots.builder.deck_nets.entries

    pick =
      if Enum.any?(bots.ids, &(nets[&1][:pick] && not CardNet.on?(nets[&1].pick))) do
        rows =
          for id <- bots.ids, net = nets[id][:pick] do
            net =
              net
              |> PickModel.with_cards(Enum.uniq_by(bots.ctx.cards, & &1.name))
              |> CardNet.at(place, ratings[id])

            for {pod, row} <- pick_rows(own[id] || [], better),
                c <- DeckFit.pick_cases([row], net),
                do: {pod, Map.put(c, :net, {id, net})}
          end
          |> Enum.concat()

        {he, tr} = split(rows)
        base = by_net(& &1.row, &PickModel.plain_scores/2)
        elem(CardNet.learn(%{}, %{}, {tr, he}, base, :taken, seed: turn), 0)
      end

    student =
      if Enum.any?(bots.ids, &(builders[&1][:student] && not CardNet.on?(builders[&1].student))) do
        rows =
          for id <- bots.ids, net = builders[id][:student] do
            net = CardNet.at(net, place, ratings[id])

            for {pod, pool} <- pools(own[id] || [], ratings[id], bots.ctx.values, better),
                c <- DeckFit.pool_cases([pool], net),
                do: {pod, Map.put(c, :net, {id, net})}
          end
          |> Enum.concat()

        {he, tr} = split(rows)

        base =
          by_net(& &1.rows, fn net, pools ->
            for rows <- pools, do: Enum.map(rows, &BuildStudent.plain(net, &1))
          end)

        elem(
          CardNet.learn(%{}, %{}, {tr, he}, base, :chance,
            batch: 16,
            least: 16,
            least_held: 4,
            seed: turn
          ),
          0
        )
      end

    %{pick: pick, student: student}
  end

  # What each case's own network says of it, in the order of the cases.
  defp by_net(of, says) do
    fn _, cases ->
      cases
      |> Enum.with_index()
      |> Enum.group_by(fn {c, _} -> elem(c.net, 0) end)
      |> Enum.flat_map(fn {_, [{%{net: {_, net}}, _} | _] = own} ->
        own
        |> Enum.map(fn {c, _} -> of.(c) end)
        |> then(&says.(net, &1))
        |> Enum.zip(Enum.map(own, &elem(&1, 1)))
      end)
      |> Enum.sort_by(&elem(&1, 1))
      |> Enum.map(&elem(&1, 0))
    end
  end

  defp saved?(draft), do: Map.get(draft, :saved, false)

  defp saved_note(drafts) do
    case Enum.count(drafts, &saved?/1) do
      0 -> ""
      n -> " (#{n} of them saved ones)"
    end
  end

  # The deck judges fitted on all games, with what mana is worth and how much their word counts beside it
  # (`Doppelgang.Judgement`): `%{type => {judge, note}}`.
  defp judges(judges, cards, mana, blend, games, turn, workers) do
    ratings = Map.new(cards, fn {id, model} -> {id, DeckNets.ratings(model)} end)

    judges
    |> Map.new(fn {id, judge} ->
      judge = Map.merge(judge, %{mana: mana[id], blend: blend})
      {id, Doppelgang.DeckModel.with_ratings(judge, ratings[id])}
    end)
    |> DeckFit.deck_values(for(g <- games, do: Map.put(g, :pod, div(g.seed, 100))),
      seed: turn,
      workers: workers
    )
  end

  # How many games after a mulligan are asked what they had imagined one to be worth.
  @asked 600

  # The opening hands of all types: what a hand is worth depends on what it holds and on its deck, which a network reads,
  # so each type's learns from everybody's first; from its own alone (a thousand a turn) it came to be too sure of what
  # sets hands apart. Then from its own, for what is only true of it. Then what each imagines of a mulligan is held against all games after one. `{models, notes}` by type.
  defp hands(cfg, bots, games, cards) do
    before = Map.new(bots.ids, &{&1, bots.play.entries[&1][:ratings]})
    place = to_string(bots.ctx.name)

    rows =
      for g <- games,
          {{id, x, won}, kept} <-
            Enum.zip(g.hands, Map.get(g, :kept) || Enum.map(g.hands, fn _ -> nil end)) do
        {id, held?(div(g.seed, 100)), {x, won}, kept && hand_seen(g, kept, before, place)}
      end

    train = for {_, false, row, _} <- rows, do: row
    shown = fn rows -> for {_, _, {x, won}, see} when see != nil <- rows, do: {see, x, won} end
    all = shown.(Enum.reject(rows, &elem(&1, 1)))

    {models, notes} =
      bots.ids
      |> Enum.map(fn id ->
        was = HandModel.widen(bots.play.entries[id].hand_value)
        mine = Enum.filter(rows, &(elem(&1, 0) == id))
        {held, own} = Enum.split_with(mine, &elem(&1, 1))
        {held_seen, own_seen} = {shown.(held), shown.(own)}
        {held, own} = {Enum.map(held, &elem(&1, 2)), Enum.map(own, &elem(&1, 2))}
        {hand, all_note} = part(DeckFit.hands(was, train, held, seen: {all, held_seen}), was)
        {hand, own_note} = part(DeckFit.hands(hand, own, held, seen: {own_seen, held_seen}), hand)
        {{id, hand}, {id, "#{all_note}, by its own #{own_note}"}}
      end)
      |> Enum.unzip()

    models = Map.new(models)
    ratings = Map.new(cards, fn {id, model} -> {id, DeckNets.ratings(model)} end)

    sent =
      for g <- games, {id, [size | _], won} <- g.hands, size < 0.99 do
        {id, Enum.find_index(g.ids, &(&1 == id)), g, won}
      end

    imagined =
      sent
      |> Enum.sort_by(fn {_, p, g, _} -> :erlang.phash2({g.seed, p}) end)
      |> Enum.take(@asked)
      |> pmap(cfg, {models, ratings, to_string(bots.ctx.name)}, fn {models, ratings, set},
                                                                   {id, p, g, _} ->
        hand =
          HandModel.deck(Enum.at(g.decks, p),
            ratings: ratings[id],
            against: Enum.at(g.decks, 1 - p),
            against_ratings: ratings[Enum.at(g.ids, 1 - p)],
            environment: set
          )

        {id, HandModel.mulligan_value(Map.delete(models[id], :back), hand, 6, p == 0)}
      end)
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    # Every game says how such games end; what was imagined of them is much the same for all of a type.
    sent = for {id, _, _, won} <- sent, own = imagined[id], do: {id, mean(own), won}

    {HandModel.sent_back(models, sent), Map.new(notes)}
  end

  # A hand as it was kept in the game `g`, for the part that reads its cards.
  defp hand_seen(g, kept, ratings, place) do
    other = 1 - kept.side

    sides =
      HandModel.sides(Enum.at(g.decks, kept.side),
        ratings: ratings[Enum.at(g.ids, kept.side)],
        against: Enum.at(g.decks, other),
        against_ratings: ratings[Enum.at(g.ids, other)],
        their_mulligans: kept.their_mulligans,
        they: kept[:they],
        environment: place
      )

    fn -> HandModel.seen(sides, [{kept.cards, kept.back}], kept.side == 0) end
  end

  defp quick_note(%{quick_worths: %{}}, i), do: " (quick games hold #{r3(i.quick)})"
  defp quick_note(_cfg, _i), do: ""

  @luck 0.35

  @doc """
  How much better or worse than usual for its type a draft of `drafts` went, -1 to 1: on average 0. What is usual among
  practice drafts isn't among saved ones, where nobody builds or plays badly on purpose: each kind has its own.
  """
  def advantage(drafts) do
    usual =
      drafts
      |> Enum.group_by(&{&1.id, saved?(&1)}, & &1.rate)
      |> Map.new(fn {id, rates} -> {id, mean(rates)} end)

    fn d -> ((d.rate - usual[{d.id, saved?(d)}]) / @luck) |> max(-1.0) |> min(1.0) end
  end

  defp part({:ok, net, %{train: nil, cards: {a, b}}}, _old),
    do: {net, "as they were, card by card #{r3(a)} -> #{r3(b)}"}

  defp part({:ok, net, i}, _old),
    do: {net, "#{r3(i.before)} -> #{r3(i.after)}#{DeckFit.cards_note(i[:cards])}"}

  defp part({:skip, _}, old), do: {old, "as they were"}

  defp split(rows) do
    {he, tr} = Enum.split_with(rows, fn {pod, _} -> held?(pod) end)
    {Enum.map(he, &elem(&1, 1)), Enum.map(tr, &elem(&1, 1))}
  end

  @doc "Whether the practice draft `pod` is kept out of the fits: one in five is, for all parts the same ones."
  def held?(pod), do: rem(:erlang.phash2(pod), 5) == 0

  defp build_rows(d, ratings, values) do
    left = Enum.frequencies(d.deck)

    {rows, _} =
      d.pool
      |> Enum.map(&Card.get/1)
      |> BuildStudent.rows(Map.merge(values, ratings || %{}))
      |> Enum.map_reduce(left, fn {card, x}, left ->
        n = Map.get(left, card.name, 0)
        {{card.name, x, n > 0}, Map.put(left, card.name, max(n - 1, 0))}
      end)

    rows
  end

  @doc "The decks of `pods` drafts in which every seat is steered into another type, nobody playing: `[{id, names}]`."
  def decks(cfg, bots, pods, base) do
    pmap(1..pods//1, cfg, bots, fn bots, k ->
      seats = DeckImprove.seats(bots, base + k)
      drafters = Map.new(seats, fn {i, id} -> {i, DeckImprove.steered(bots, id)} end)
      drafts = Pod.draft(bots.ctx, base + k, drafters)
      builders = Map.new(seats, fn {i, id} -> {i, DeckImprove.builder(bots, id)} end)
      decks = Pod.decks(bots.ctx, drafts, builders)
      for {i, id} <- seats, do: {id, decks[i]}
    end)
    |> Enum.concat()
  end

  @doc "The router after `cfg.router_pods` drafts in which nobody is steered, which show it how decks come about: `{router, note}`. `opts` as for `Doppelgang.DraftRouter.fine_tune/3`."
  def router(cfg, bots, turn, opts \\ []),
    do: routed(cfg, bots, free(cfg, bots, turn, false), turn, opts)

  defp routed(cfg, bots, free, turn, opts) do
    nets = bots.drafter.deck_nets
    start = nets.router || DraftRouter.load(cfg.env)

    {router, report} =
      DraftRouter.fine_tune(start, Enum.map(free, & &1.rows), [seed: turn] ++ opts)

    note =
      case report do
        %{kept: :new} -> "#{r3(report.old_logloss)} -> #{r3(report.new_logloss)}"
        _ -> "as it was"
      end

    if router do
      {router, cards} =
        DraftRouter.cards(
          start,
          router,
          Enum.map(free, & &1.looked),
          nets.table,
          bots.ctx.pack_size,
          seed: turn
        )

      {router, note <> DeckFit.cards_note(cards)}
    else
      {router, note}
    end
  end

  # Drafts in which nobody is steered, every seat drafting as at the table: `[%{rows:, seats:}]`, the router's rows and, when
  # they are `played?`, each seat's packs and picks with the type its deck became and the share of its games it won. So how
  # decks do is learned at tables as crowded as the bots' own choices make them, too.
  defp free(cfg, bots, turn, played?) do
    pmap(1..cfg.router_pods//1, cfg, bots, fn bots, k ->
      nets = bots.drafter.deck_nets
      seed = 60_000_000 + turn * 1000 + k
      drafts = Pod.draft(bots.ctx, seed, Map.new(0..7, &{&1, bots.drafter}))
      decks = Pod.decks(bots.ctx, drafts, Map.new(0..7, &{&1, bots.builder}))
      names = &Enum.map(&1, fn c -> c.name end)

      looked =
        for %{seat: i} = d <- drafts do
          {packs, picks} = {Enum.map(d.packs, names), names.(d.picks)}

          rows =
            DraftRouter.rows(nets.table, packs, picks, decks[i],
              cards_total: 3 * bots.ctx.pack_size
            )

          %{packs: packs, picks: picks, rows: rows}
        end

      %{
        rows: Enum.flat_map(looked, & &1.rows),
        looked: looked,
        seats: if(played?, do: free_seats(bots, drafts, decks, seed), else: [])
      }
    end)
  end

  # Each seat plays the two beside it: a deck's results are mostly luck, and other decks tell more than its further games.
  @beside 2

  defp free_seats(bots, drafts, decks, seed) do
    typed = %{bots.play | entries: Map.take(bots.play.entries, bots.ids)}
    ids = Map.new(decks, fn {i, deck} -> {i, typed |> DeckNets.route(deck) |> elem(0)} end)
    player = fn i -> DeckImprove.player(bots.shared, bots.play.entries[ids[i]]) end

    won =
      for a <- 0..7, reduce: %{} do
        won ->
          b = rem(a + 1, 8)
          game = seed * 100 + a
          first = rem(:erlang.phash2(game), 2)

          x =
            decks[a]
            |> Trophy.play(player.(a), decks[b], player.(b), game, first)
            |> Trophy.points()

          won |> Map.update(a, [x], &[x | &1]) |> Map.update(b, [1.0 - x], &[1.0 - x | &1])
      end

    for %{seat: i} = d <- drafts do
      %{
        id: ids[i],
        rate: mean(won[i]),
        games: @beside,
        rows: DraftLoop.pick_rows(bots.ctx, d)
      }
    end
  end

  # What decks come to (`Doppelgang.DeckChoice`), from the practice drafts, where every type sits as often, and the free ones.
  defp choice(bots, seats, turn) do
    nets = bots.drafter.deck_nets
    at = Map.new(nets.ids, fn {i, id} -> {id, i} end)
    table = DraftRouter.prepare(nets.table)

    # (What was never learned begins with the cards, not with what we work out for it.)
    old = nets[:choice] || DeckChoice.raw()

    taught =
      for s <- seats, j = at[s.id], s.rows != [] do
        {if(CardNet.raw?(old),
           do: DeckChoice.bare_rows(s),
           else: DeckChoice.rows(table, s, j, 3 * bots.ctx.pack_size)
         ), DeckChoice.looks(table, s, j, bots.ctx.pack_size)}
      end

    {new, note} = DeckChoice.learn(old, Enum.map(taught, &elem(&1, 0)))
    {new, cards} = DeckChoice.cards(old, new, taught, seed: turn)
    {new, note <> DeckFit.cards_note(cards)}
  end

  ## As a whole

  @doc "`bots` with the parts `decks` (`learn/4`) of some types in place, and the router if given."
  def with_decks(bots, decks, router \\ nil) do
    Enum.reduce(decks, bots, fn {id, parts}, bots ->
      ratings = DeckNets.ratings(parts.draft.card_value)

      put = fn nets, stage ->
        entry = Map.merge(nets.entries[id], Map.put(parts[stage], :ratings, ratings))
        %{nets | entries: Map.put(nets.entries, id, entry)}
      end

      %{
        bots
        | drafter: Map.update!(bots.drafter, :deck_nets, &put.(&1, :draft)),
          builder: Map.update!(bots.builder, :deck_nets, &put.(&1, :build)),
          play: put.(bots.play, :play)
      }
    end)
    |> then(&if(router, do: put_in(&1.drafter.deck_nets.router, router), else: &1))
  end

  @doc """
  Each deck of `new` bots against itself in `old`, ONE at a time: in each draft four seats are measured and four are
  anybody (`Doppelgang.Personality`), all in their old version. That draft is played once; then each measured seat in
  turn drafts, builds and plays in its new version, the seven others staying as they were. So a deck is never better or
  worse for what others learned, neither as opponents nor for the cards they take. Returns `%{new:, old:, gain:, half:,
  types: %{id => %{old:, new:, gain:, half:, pods:, worse:}}}`.
  """
  def compare(cfg, old, new, pods, base \\ 800_000_000) do
    rows = compared(cfg, old, new, 1..pods//1, base)
    if rows == [], do: raise("no check draft worked, see #{cfg.home}/crashes")
    verdicts(rows)
  end

  @doc "What `compare/5` plays, for its drafts `range`: `[%{pod:, id:, old:, new:}]`, a measured seat each."
  def compared(cfg, old, new, range, base \\ 800_000_000) do
    range
    |> pmap(cfg, {old, new}, fn {old, new}, k ->
      seed = base + k
      seats = DeckImprove.seats(old, seed)
      mine = Enum.filter(0..7, &(rem(&1, 2) == rem(k, 2)))
      play = &points(old, new, seats, mine, seed, &1, &2)
      was = play.(nil, mine)
      for i <- mine, do: %{pod: seed, id: seats[i], old: was[i], new: play.(i, [i])[i]}
    end)
    |> Enum.concat()
  end

  # The points of the seats `of` against all others, in the draft where seat `changed` (nobody: nil) is new and the rest
  # old.
  defp points(old, new, seats, mine, seed, changed, of) do
    bots = &if(&1 == changed, do: new, else: old)

    drafters =
      Map.new(seats, fn {i, id} ->
        steered = DeckImprove.steered(bots.(i), id)
        {i, if(i in mine, do: Personality.exact(steered), else: steered)}
      end)

    drafts = Pod.draft(old.ctx, seed, drafters)
    builders = Map.new(seats, fn {i, id} -> {i, DeckImprove.builder(bots.(i), id)} end)
    decks = Pod.decks(old.ctx, drafts, builders)
    player = fn i -> DeckImprove.player(bots.(i).shared, bots.(i).play.entries[seats[i]]) end

    games =
      for a <- of, b <- 0..7, a != b, uniq: true do
        {min(a, b), max(a, b)}
      end

    won =
      for {a, b} <- games, reduce: %{} do
        won ->
          game = seed * 100 + a * 8 + b
          # Who begins must not depend on the seat.
          first = rem(:erlang.phash2(game), 2)

          x =
            decks[a]
            |> Trophy.play(player.(a), decks[b], player.(b), game, first)
            |> Trophy.points()

          won |> Map.update(a, [x], &[x | &1]) |> Map.update(b, [1.0 - x], &[1.0 - x | &1])
      end

    Map.new(of, &{&1, mean(won[&1])})
  end

  @doc """
  What `compare/5` says of `rows`, `[%{id:, old:, new:}]`, a measured seat each. Seats of one draft (`pod:`) are no
  independent witnesses of how all decks did together: there a draft counts as one.
  """
  def verdicts(rows) do
    types =
      rows
      |> Enum.group_by(& &1.id)
      |> Map.new(fn {id, own} ->
        gains = Enum.map(own, &(&1.new - &1.old))
        {gain, half} = {mean(gains), half(gains)}

        {id,
         %{
           old: mean(Enum.map(own, & &1.old)),
           new: mean(Enum.map(own, & &1.new)),
           gain: gain,
           half: half,
           pods: length(own),
           worse: length(own) >= @enough and gain + half < 0
         }}
      end)

    gains =
      rows
      |> Enum.with_index()
      |> Enum.group_by(fn {row, i} -> Map.get(row, :pod, {:alone, i}) end, fn {row, _} ->
        row.new - row.old
      end)
      |> Enum.map(fn {_, gains} -> mean(gains) end)

    %{
      old: mean(Enum.map(rows, & &1.old)),
      new: mean(Enum.map(rows, & &1.new)),
      gain: mean(gains),
      half: half(gains),
      types: types
    }
  end

  @doc """
  `parts` (type `id`'s, `learn/4`) with the deck judge fitted again on the games of `pods`, for when what its cards are
  worth has changed since (a search, `Doppelgang.DeckImprove`): the judge reads card values, and one fitted on other
  values is wrong about every deck. `judges` are the other types' (`%{type => judge}`), by whose card values their decks
  in these games are read. `{parts, note}`.
  """
  def rejudge(id, parts, judges, pods, turn) do
    start =
      Doppelgang.DeckModel.with_ratings(
        parts.build.deck_value,
        DeckNets.ratings(parts.build.card_value)
      )

    games = for p <- pods, g <- p.games, do: Map.put(g, :pod, p.seed)
    {judge, note} = DeckFit.rejudge(id, Map.put(judges, id, start), games, seed: turn)
    {put_in(parts.build.deck_value, judge), note}
  end

  @doc "Type `id`'s networks at every stage as `bots` have them, in the form of `learn/4`."
  def parts(bots, id) do
    %{
      draft: Map.take(bots.drafter.deck_nets.entries[id], [:card_value, :pick, :timing]),
      build: Map.take(bots.builder.deck_nets.entries[id], [:card_value, :student, :deck_value]),
      play: Map.take(bots.play.entries[id], [:card_value, :value, :hand_value])
    }
  end

  @doc """
  Saves `parts` (`learn/4`) as type `id`'s networks at every stage in the folders `dirs`, how it drafted until now as an earlier
  version; `result` what a check said of them (`compare/5`), nil when there was none yet (`promote/4`).
  """
  def save(dirs, id, parts, result) do
    for {stage, dir} <- dirs do
      base = DeckNets.dir(dir)
      entry = DeckNets.entry(base, id)
      if stage == :draft, do: DeckNets.remember(base, id, entry)

      DeckNets.put_entry(
        base,
        id,
        entry
        |> Map.take([:params, :value])
        |> Map.merge(parts[stage])
        |> Map.put(:meta, meta(entry.meta, result))
      )
    end

    :ok
  end

  @doc "Notes with type `id`'s networks, as they are in the folders `dirs`, what a check said of them (`compare/5`)."
  def promote(dirs, id, result) do
    for {_, dir} <- dirs do
      base = DeckNets.dir(dir)
      was = DeckNets.entry(base, id)
      entry = was |> Map.take([:params, :value]) |> Map.put(:meta, meta(was.meta, result))
      DeckNets.put_entry(base, id, entry)
    end

    :ok
  end

  defp meta(meta, nil), do: meta && Map.delete(meta, :tried)

  defp meta(meta, result) do
    Map.merge(%{gen: 0, promotions: []}, meta || %{})
    |> Doppelgang.DeckLoop.promoted("the whole deck", %{
      mean: 0.5 + result.gain / 2,
      low: 0.5 + (result.gain - result.half) / 2,
      pairs: result.pods
    })
    |> Map.delete(:tried)
  end

  ## Small things

  # `fun` gets the bots `shared` (a tuple of whatever it needs) and an item. All decks' networks are some 100 MB:
  # they are put where every worker reads the same ones, not copied into each.
  defp pmap(items, cfg, shared, fun) do
    key = {__MODULE__, :shared}
    :persistent_term.put(key, shared)

    items
    |> StageLoop.pmap(cfg.workers, nil, %{stage: :whole_deck}, fn item ->
      fun.(:persistent_term.get(key), item)
    end)
    |> Enum.reject(&is_nil/1)
  after
    :persistent_term.erase({__MODULE__, :shared})
  end

  defp mean([]), do: 0.0
  defp mean(xs), do: Enum.sum(xs) / length(xs)

  defp half(xs) when length(xs) < 2, do: 1.0

  defp half(xs) do
    m = mean(xs)
    1.96 * :math.sqrt(Enum.sum(Enum.map(xs, &((&1 - m) ** 2))) / (length(xs) - 1) / length(xs))
  end

  defp r3(x), do: Float.round(x * 1.0, 3)
end
