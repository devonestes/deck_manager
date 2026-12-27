defmodule Doppelgang.WholeDeck do
  @moduledoc """
  Every network of a deck is a part of one system: this trains all of them, for all decks of an environment, from the
  same games, and judges, keeps or takes back each deck as a whole.

    * `practice/4`: drafts in which every seat is steered into another type and is somebody
      (`Doppelgang.Personality`), every deck is built a little differently, and all decks of a pod play each other. One
      set of drafts and games teaches every part of every deck in it. In every second draft the types are curious
      (`curious/1`): they take and play what they know least about.
    * `learn/4`: from them what each card is worth to each type, by the cards its players saw (`Doppelgang.SeenFit`),
      each type's picks and pick timing (draft), the choice of the deck's cards and
      the deck judge (build), opening hands, the judge of positions and the ranking of options (play), and the router
      that says which deck a seat is heading for. Each part goes on from what it was, at the epoch that predicts games it
      hasn't seen best, so none gets worse at what it does; whether the deck got better is for `compare/4`.
    * `compare/4`: the decks as they were and as they are now, in the same seats of the same drafts among the same other
      people. A deck stays new unless it is clearly worse, and then all of it goes back.
  """

  alias Doppelgang.{
    BuildStudent,
    Card,
    CardModel,
    DeckFit,
    DeckImprove,
    DeckNets,
    DraftLoop,
    DraftRouter,
    HandModel,
    Judgement,
    ManaFit,
    Personality,
    PickTiming,
    Pod,
    SeenFit,
    StageLoop,
    TimingLoop,
    Trophy,
    Value,
    Worth
  }

  alias Doppelgang.Agents.Student

  # How a deck is built in practice: each card's worth moved a little, so that builds differ and the better ones show.
  @build_noise 0.6
  @teach 0.03
  # Fewer check drafts than this can't show a deck to be worse.
  @enough 10

  ## Practice

  @doc "Plays `pods` practice drafts (seeds from `base`). A list of pods."
  def practice(cfg, bots, pods, base, eager \\ nil) do
    Student.init_table()
    Student.drain()
    builder = noisy(bots.builder)

    # In every second draft the bots are curious about the cards they have seen little of (and eager for some, if any
    # are): a card that is never played can never show what it is worth.
    wondering = curious(eager || bots)
    trying = {wondering, noisy(wondering.builder)}

    pmap(1..pods, cfg, {{bots, builder}, trying}, fn {usual, trying}, k ->
      {bots, builder} = if rem(k, 2) == 0, do: trying, else: usual
      seed = base + k
      seats = DeckImprove.seats(bots, seed)
      drafters = Map.new(seats, fn {i, id} -> {i, DeckImprove.steered(bots, id)} end)
      drafts = Pod.draft(bots.ctx, seed, drafters)
      builders = Map.new(seats, fn {i, id} -> {i, DeckImprove.own(builder, id)} end)
      decks = Pod.decks(bots.ctx, drafts, builders)

      games =
        for a <- 0..7, b <- (a + 1)..7//1, seats[a] != seats[b] do
          game(bots, {a, seats[a], decks[a]}, {b, seats[b], decks[b]}, seed * 100 + a * 8 + b)
        end
        |> Enum.reject(&is_nil/1)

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
    end)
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
          explore_hand: 0.05,
          explore_keep: 0.2,
          teach_rate: @teach,
          teach_as: {id, div(seed, 100)}
        )
      end

    decks = Enum.map(sides, &elem(&1, 2))
    set = to_string(bots.ctx.name)

    case Trophy.record(decks, options, seed, set) do
      nil ->
        nil

      %{winner: winner, hands: hands, positions: positions, shown: shown} ->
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
          positions: for({{_, id, _}, p} <- Enum.with_index(sides), do: {id, positions[p]})
        }
    end
  end

  ## Learning

  @doc """
  All parts of all types learned from `pods` (`practice/4`), `free` drafts more for the router. Returns
  `%{decks: %{id => %{draft:, build:, play:}}, router:, notes: %{id => text}}`, for each stage the entry's networks.
  """
  def learn(cfg, bots, pods, turn) do
    taught =
      Enum.group_by(Student.drain(), fn {{{id, _}, _}, _, _} -> id end, fn {{{_, pod}, piece}, x,
                                                                            v} ->
        {piece, x, v, held?(pod)}
      end)

    drafts = Enum.flat_map(pods, fn pod -> Enum.map(pod.seats, &Map.put(&1, :pod, pod.seed)) end)
    timings = Map.new(bots.ids, &{&1, bots.drafter.deck_nets.entries[&1].timing})
    timings = TimingLoop.learn(timings, drafts, turn)

    # What cards are worth, first, to all types at once: every game says something of each side's cards, and what a
    # card did in one deck says something of it in another. The other parts read it.
    played = for p <- pods, g <- p.games, g.won != nil, do: g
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
        {:ok, mana, i} -> {mana, "#{r3(i.before)} -> #{r3(i.after)}"}
        {:skip, _} -> {mana, "as it was"}
      end

    blend = (judges |> Map.values() |> hd())[:blend]
    blend = Judgement.weigh(blend, judges, mana, played, workers: cfg.workers)

    mana_note =
      if blend,
        do: "#{mana_note}, the judge's word #{r3(blend.trust)}, cards #{r3(blend.weight)}",
        else: "#{mana_note}, too few games to weigh it"

    {hands, hand_notes} = hands(cfg, bots, played, cards)
    judges = judges(judges, cards, mana, blend, played, turn)

    decks =
      Map.new(bots.ids, fn id ->
        {id,
         deck(
           %{bots: bots, turn: turn, judge: judges[id], mana_note: mana_note},
           id,
           pods,
           Enum.filter(drafts, &(&1.id == id)),
           taught[id] || [],
           timings[id],
           {cards[id], cards_note},
           {hands[id], hand_notes[id]}
         )}
      end)

    {router, note} = router(cfg, bots, turn)

    %{
      decks: Map.new(decks, fn {id, {parts, _}} -> {id, parts} end),
      notes: Map.new(decks, fn {id, {_, note}} -> {id, note} end),
      router: router,
      router_note: note
    }
  end

  defp deck(
         %{bots: bots, turn: turn, judge: {judge, judge_note}, mana_note: mana_note},
         id,
         pods,
         drafts,
         taught,
         timing,
         {cards, cards_note},
         {hand, hand_note}
       ) do
    draft = bots.drafter.deck_nets.entries[id]
    build = bots.builder.deck_nets.entries[id]
    play = bots.play.entries[id]
    games = for p <- pods, g <- p.games, id in g.ids, g.won != nil, do: Map.put(g, :pod, p.seed)
    own = for g <- games, {^id, deck} <- Enum.zip(g.ids, g.decks), do: deck

    ratings = DeckNets.ratings(cards)

    # A draft's result is mostly luck, and practice drafts and builds stray on purpose: to imitate those that ended well
    # would be to learn their straying. What they did more than those that ended badly is what counts.
    better = advantage(drafts)

    picks = for d <- drafts, row <- d.rows, do: {d.pod, Map.put(row, :weight, better.(d))}

    {he, tr} = split(picks)

    {pick, pick_note} =
      part(DeckFit.pick(bots.ctx.cards, draft.pick, tr, he, seed: turn), draft.pick)

    # Which of its pool's cards the decks that won played, and those that lost didn't.
    builds =
      for d <- drafts,
          {x, in?, pod} <- build_rows(d, ratings, bots.ctx.values),
          do: {d.pod, {x, in?, pod, better.(d)}}

    {he, tr} = split(builds)

    {student, student_note} =
      part(DeckFit.student(build.student, tr, he, seed: turn), build.student)

    # What it has now seen decks do, it may be asked about.
    judge = Doppelgang.Builder.learned(judge, own)

    {value, value_note} =
      value(play.value, for(g <- games, {^id, pack} <- g.positions, do: {g.pod, pack}))

    # Judged on games it doesn't learn from, like every other part: a game's many choices all know how it ended.
    options = Student.train(taught, 200, play.value[:student] || %{})
    value = Map.put(value, :student, Map.merge(play.value[:student] || %{}, options))

    note =
      "#{length(drafts)} drafts, #{length(games)} games, #{length(Enum.uniq(own))} decks; card values #{cards_note}, " <>
        "picks #{pick_note}, building #{student_note}, deck judge #{judge_note}, mana #{mana_note}, hands #{hand_note}, " <>
        "positions #{value_note}, options #{options_note(play.value[:student] || %{}, options, taught)}"

    {%{
       draft: %{card_value: cards, pick: pick, timing: timing},
       build: %{card_value: cards, student: student, deck_value: judge},
       play: %{card_value: cards, value: value, hand_value: hand}
     }, note}
  end

  # The deck judges fitted on all games, with what mana is worth and how much their word counts beside it
  # (`Doppelgang.Judgement`): `%{type => {judge, note}}`.
  defp judges(judges, cards, mana, blend, games, turn) do
    ratings = Map.new(cards, fn {id, model} -> {id, DeckNets.ratings(model)} end)

    judges
    |> Map.new(fn {id, judge} ->
      judge = Map.merge(judge, %{mana: mana[id], blend: blend})
      {id, Doppelgang.DeckModel.with_ratings(judge, ratings[id])}
    end)
    |> DeckFit.deck_values(for(g <- games, do: Map.put(g, :pod, div(g.seed, 100))), seed: turn)
  end

  # How many games after a mulligan are asked what they had imagined one to be worth.
  @asked 600

  # The opening hands of all types: what a hand is worth depends on what it holds and on its deck, which a network reads,
  # so each type's learns from everybody's first; from its own alone (a thousand a turn) it came to be too sure of what
  # sets hands apart. Then from its own, for what is only true of it. Then what each imagines of a mulligan is held against all games after one. `{models, notes}` by type.
  defp hands(cfg, bots, games, cards) do
    rows = for g <- games, {id, x, won} <- g.hands, do: {id, held?(div(g.seed, 100)), {x, won}}
    train = for {_, false, row} <- rows, do: row

    {models, notes} =
      bots.ids
      |> Enum.map(fn id ->
        was = HandModel.widen(bots.play.entries[id].hand_value)
        {held, own} = {for({^id, true, x} <- rows, do: x), for({^id, false, x} <- rows, do: x)}
        {hand, all_note} = part(DeckFit.hands(was, train, held), was)
        {hand, own_note} = part(DeckFit.hands(hand, own, held), hand)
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

  defp quick_note(%{quick_worths: %{}}, i), do: " (quick games hold #{r3(i.quick)})"
  defp quick_note(_cfg, _i), do: ""

  # What each kind of choice gained on the games held out.
  defp options_note(old, new, rows) do
    held = rows |> Enum.filter(&elem(&1, 3)) |> Enum.group_by(&elem(&1, 0))

    moved =
      for {piece, net} <- Enum.sort_by(new, &elem(&1, 0)),
          old[piece] != nil and net != old[piece],
          h = held[piece] do
        "#{piece} #{r3(Student.loss(old[piece], h))} -> #{r3(Student.loss(net, h))}"
      end

    "#{length(rows)} labels, " <>
      if(moved == [], do: "as they were", else: Enum.join(moved, ", "))
  end

  @luck 0.35

  @doc "How much better or worse than usual for its type a draft of `drafts` went, -1 to 1: on average 0."
  def advantage(drafts) do
    usual =
      drafts
      |> Enum.group_by(& &1.id, & &1.rate)
      |> Map.new(fn {id, rates} -> {id, mean(rates)} end)

    fn d -> ((d.rate - usual[d.id]) / @luck) |> max(-1.0) |> min(1.0) end
  end

  defp part({:ok, net, i}, _old), do: {net, "#{r3(i.before)} -> #{r3(i.after)}"}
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
        {{x, n > 0, d.pod}, Map.put(left, card.name, max(n - 1, 0))}
      end)

    rows
  end

  defp value(net, packs), do: positions(net, packs)

  # How much of a position's target is what the next position was taught, the rest what the network made of it.
  @smooth 0.5
  # How many times the usual penalty the weights of inputs that read hidden cards get.
  @hidden_times 10
  # Fits over other draws of the same games, averaged.
  @fits 5

  @doc """
  The judge of positions `net` taught by `packs`, `[{practice draft, one player's positions of a game}]`: `{network,
  note}`, the network as it was unless the new one predicts the results of the drafts held out better.

  A game's result is one bit, shared by all its positions, and a deck has some hundred games a turn for a network
  of hundreds of inputs: fitted to results alone it either doesn't move or learns the games by heart, and what it
  makes of a single card in hand is mostly chance. So it is taught smoothed targets (`Doppelgang.Value.smoothed/3`),
  believes inputs that read hidden cards less (`Doppelgang.Value.hidden_penalty/2`), and is the average of fits over
  other draws of the same games (`Doppelgang.Value.average/1`). `way: :results` is the way before: one fit to the
  results.
  """
  def positions(net, packs, opts \\ []) do
    {he, tr} = split(packs)
    held = Value.join(he)
    rows = Enum.sum(Enum.map(tr, & &1.n))

    if rows < 100 or held.n < 20 do
      {net, "as they were"}
    else
      kept = Map.take(net, [:names, :picks, :columns, :archetype, :student])

      new =
        case Keyword.get(opts, :way, :smoothed) do
          :results ->
            Value.train(Value.join(tr),
              model: :mlp,
              start: net,
              epochs: 20,
              rate: 0.0005,
              validation: held
            )

          :smoothed ->
            penalty = Value.hidden_penalty(Value.width(held), @hidden_times)

            for k <- 1..@fits do
              tr
              |> again(k)
              |> Value.smoothed(net, @smooth)
              |> Value.train(
                model: :mlp,
                start: net,
                epochs: 40,
                rate: 0.001,
                validation: held,
                decay_inputs: penalty,
                seed: k
              )
            end
            |> Value.average()
        end
        |> Map.merge(kept)

      loss = fn n -> Value.evaluate(n, held).log_loss end
      {before, now} = {loss.(net), loss.(new)}
      if now < before, do: {new, "#{r3(before)} -> #{r3(now)}"}, else: {net, "as they were"}
    end
  end

  # As many of `games` drawn with replacement, the same for the same `k`.
  defp again(games, k) do
    all = List.to_tuple(games)
    n = tuple_size(all)
    rng = :rand.seed_s(:exsss, {k, n, 17})

    {drawn, _} =
      Enum.map_reduce(1..n, rng, fn _, rng ->
        {i, rng} = :rand.uniform_s(n, rng)
        {elem(all, i - 1), rng}
      end)

    drawn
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
  def router(cfg, bots, turn, opts \\ []) do
    nets = bots.drafter.deck_nets
    cards_total = 3 * bots.ctx.pack_size

    rows =
      pmap(1..cfg.router_pods//1, cfg, bots, fn bots, k ->
        drafts =
          Pod.draft(bots.ctx, 60_000_000 + turn * 1000 + k, Map.new(0..7, &{&1, bots.drafter}))

        decks = Pod.decks(bots.ctx, drafts, Map.new(0..7, &{&1, bots.builder}))
        names = &Enum.map(&1, fn c -> c.name end)

        for %{seat: i} = d <- drafts,
            row <-
              DraftRouter.rows(nets.table, Enum.map(d.packs, names), names.(d.picks), decks[i],
                cards_total: cards_total
              ),
            do: row
      end)

    start = nets.router || DraftRouter.load(cfg.env)
    {router, report} = DraftRouter.fine_tune(start, rows, [seed: turn] ++ opts)

    case report do
      %{kept: :new} -> {router, "#{r3(report.old_logloss)} -> #{r3(report.new_logloss)}"}
      _ -> {router, "as it was"}
    end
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
    rows =
      pmap(1..pods//1, cfg, {old, new}, fn {old, new}, k ->
        seed = base + k
        seats = DeckImprove.seats(old, seed)
        mine = Enum.filter(0..7, &(rem(&1, 2) == rem(k, 2)))
        play = &points(old, new, seats, mine, seed, &1, &2)
        was = play.(nil, mine)
        for i <- mine, do: %{pod: seed, id: seats[i], old: was[i], new: play.(i, [i])[i]}
      end)
      |> Enum.concat()

    if rows == [], do: raise("no check draft worked, see #{cfg.home}/crashes")

    verdicts(rows)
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

  @doc "Saves `parts` (`learn/4`) as type `id`'s networks at every stage in the folders `dirs`, how it drafted until now as an earlier version."
  def save(dirs, id, parts, result) do
    for {stage, dir} <- dirs do
      base = DeckNets.dir(dir)
      entry = DeckNets.entry(base, id)
      if stage == :draft, do: DeckNets.remember(base, id, entry)

      meta =
        Doppelgang.DeckLoop.promoted(
          Map.merge(%{gen: 0, promotions: []}, entry.meta),
          "the whole deck",
          %{
            mean: 0.5 + result.gain / 2,
            low: 0.5 + (result.gain - result.half) / 2,
            pairs: result.pods
          }
        )

      DeckNets.put_entry(
        base,
        id,
        entry
        |> Map.take([:params, :value])
        |> Map.merge(parts[stage])
        |> Map.put(:meta, Map.delete(meta, :tried))
      )
    end

    :ok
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
