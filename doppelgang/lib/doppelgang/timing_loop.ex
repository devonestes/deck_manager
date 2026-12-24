defmodule Doppelgang.TimingLoop do
  @moduledoc """
  Teaches the deck types of an environment when to take which card (`Doppelgang.PickTiming`,
  `mix doppelgang.timing <env>`), from nothing but how their drafts ended.

  A round:

    1. practice drafts in which every seat is steered into another type and is somebody (`Doppelgang.Personality`): it
       times its picks in its own way for the whole draft, from today's network, an earlier round's or an earlier
       version's, so that all sorts of habits meet: one seat grabs what another leaves for later;
    2. all decks of a pod play each other, each piloted by its type's player;
    3. each type's network learns the picks of the drafts by how well they ended compared with what the
       type usually wins. Other types' drafts count a little too: when a card comes back is the same for all.

  What the last round leaves is kept (`install/4`); `trial/5` can tell how it does beside the old networks. `data/train/<env>/timing/` has the networks of every round and `log.md`.
  """

  alias Doppelgang.{
    DeckImprove,
    DeckNets,
    Personality,
    PickTiming,
    Pod,
    StageLoop,
    TrainCycle,
    TrainEnv,
    Trophy
  }

  @others 0.25
  @sharpness 0.15

  @doc """
  Runs `rounds` (6) of `pods` (100) practice drafts each, then a check of `check_pods` (0: none).
  Options as well: `dir`, `workers` (one for each core), `spread` (0.6, how far a seat's way is from its type's network
  at first; it halves over the rounds), `publish` (true), `say`.
  """
  def run(env, opts \\ []) do
    base = DeckImprove.config(env, Keyword.take(opts, [:dir, :workers, :publish, :say]))
    home = Path.join(Path.dirname(base.home), "timing")
    File.mkdir_p!(home)
    cfg = Map.merge(base, %{home: home, pods: Keyword.get(opts, :pods, 100)})
    rounds = Keyword.get(opts, :rounds, 6)
    spread = Keyword.get(opts, :spread, 0.6)
    Application.put_env(:doppelgang, :crash_dir, Path.join(home, "crashes"))

    bots = DeckImprove.bots(cfg)
    old = Map.new(bots.ids, &{&1, bots.drafter.deck_nets.entries[&1][:timing]})
    first = Map.new(old, fn {id, net} -> {id, net || PickTiming.new()} end)
    stamp = System.os_time(:second)

    say(
      cfg,
      "\n## #{cfg.name}, #{DateTime.utc_now() |> DateTime.truncate(:second)}: when to take what"
    )

    {new, _, past} =
      Enum.reduce(1..rounds//1, {first, [], []}, fn round, {nets, before, past} ->
        wide = spread * :math.pow(0.5, (round - 1) / max(rounds - 1, 1))

        drafts =
          practice(cfg, bots, [nets | past], wide, rem(stamp, 1_000_000) * 1000 + round * 100_000)

        # The last round's drafts still say something, half as much.
        now = nets
        nets = learn(nets, drafts, before, round)

        File.write!(
          Path.join(home, "round-#{stamp}-#{round}.etf"),
          :erlang.term_to_binary(nets, [:compressed])
        )

        say(cfg, "round #{round}: #{length(drafts)} drafts, spread #{Float.round(wide, 2)}")
        {nets, drafts, [now | past]}
      end)

    # What the practice drafts taught stays; how it does at varied tables can be told.
    result =
      case Keyword.get(opts, :check_pods, 0) do
        0 ->
          nil

        pods ->
          trial(cfg, bots, [{"before", old}, {"now", new}], pods) |> tap(&say(cfg, table(&1)))
      end

    install(cfg, bots, new, past)
    say(cfg, "#{map_size(new)} decks have their new pick timing")
    %{networks: new, check: result}
  end

  ## Practice

  @doc false
  def practice(cfg, bots, [now | past], spread, base) do
    pmap(1..cfg.pods, cfg, fn k ->
      seed = base + k
      seats = DeckImprove.seats(bots, seed)

      drafters =
        Map.new(seats, fn {i, id} ->
          rounds = for nets <- past, do: %{ratings: nil, timing: nets[id]}
          {i, somebody(bots, id, now[id], rounds, {seed, i}, spread)}
        end)

      {drafts, decks} = pod(bots, seed, drafters)
      points = games(bots, seats, decks, seed, for(a <- 0..7, b <- (a + 1)..7//1, do: {a, b}))

      for %{seat: i, timing: picks} <- drafts,
          do: %{
            id: seats[i],
            rate: mean(points[i]),
            picks: for(%{rows: [_, _ | _]} = pick <- picks, do: PickTiming.pack(pick))
          }
    end)
    |> Enum.concat()
  end

  # Somebody (`Doppelgang.Personality`) steered into type `id`, who has its timing from now, an earlier round or an
  # earlier version.
  defp somebody(bots, id, timing, rounds, seed, spread) do
    bots
    |> with_entry(
      id,
      &Map.merge(&1, %{timing: timing, versions: rounds ++ (&1[:versions] || [])})
    )
    |> Personality.give(seed, timing: spread)
    |> Personality.exact()
  end

  # The drafter steered into type `id`, whose entry `change` alters.
  defp with_entry(bots, id, change),
    do: bots |> update_in([:drafter, :deck_nets, :entries, id], change) |> DeckImprove.steered(id)

  defp pod(bots, seed, drafters) do
    drafts = Pod.draft(bots.ctx, seed, drafters)
    {drafts, Pod.decks(bots.ctx, drafts, Map.new(0..7, &{&1, bots.builder}))}
  end

  # Each seat's points in the games of `pairs`.
  defp games(bots, seats, decks, seed, pairs) do
    players =
      Map.new(seats, fn {i, id} -> {i, DeckImprove.player(bots.shared, bots.play.entries[id])} end)

    for {a, b} <- pairs do
      game = seed * 100 + a * 8 + b
      # Who begins must not depend on the seat.
      first = rem(:erlang.phash2(game), 2)

      points =
        decks[a] |> Trophy.play(players[a], decks[b], players[b], game, first) |> Trophy.points()

      [{a, points}, {b, 1.0 - points}]
    end
    |> List.flatten()
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  ## Learning

  @doc "Each type's network moved towards the drafts that ended well for their type (`practice/5`)."
  def learn(nets, drafts, before \\ [], seed \\ 1) do
    all = weighed(drafts, 1.0) ++ weighed(before, 0.5)
    picks = for {d, _} <- all, pick <- d.picks, do: pick

    if picks == [] do
      nets
    else
      data = PickTiming.data(picks)

      Map.new(nets, fn {id, net} ->
        weights =
          for {d, w} <- all,
              share = if(d.id == id, do: w, else: w * @others),
              _ <- d.picks,
              do: share

        {id, PickTiming.fit(net, data, weights, seed: seed, epochs: 6)}
      end)
    end
  end

  # How much a draft is worth following: by its win rate against its type's mean, so that a strong type's
  # habits don't pass for good ones.
  defp weighed(drafts, share) do
    usual =
      drafts |> Enum.group_by(& &1.id, & &1.rate) |> Map.new(fn {id, r} -> {id, mean(r)} end)

    for d <- drafts, do: {d, share * :math.exp((d.rate - usual[d.id]) / @sharpness)}
  end

  ## The trial

  @doc """
  Several sets of networks (`arms`, `[{name, %{id => network or nil}}]`) in the same seat of the same drafts, the
  other seats being anybody (`Doppelgang.Personality`): each arm's deck plays the seven others of its draft. Returns
  `[%{name:, rate:, half:, pods:, types: %{id => rate}}]`, `half` being half the 95% interval.
  """
  def trial(cfg, bots, arms, pods, base \\ 900_000_000) do
    rows =
      pmap(1..pods, cfg, fn k ->
        seed = base + k
        seats = DeckImprove.seats(bots, seed)
        mine = rem(k, 8)
        others = Map.new(seats, fn {i, id} -> {i, DeckImprove.steered(bots, id)} end)
        pairs = for b <- 0..7, b != mine, do: {mine, b}

        for {name, nets} <- arms do
          me =
            bots
            |> with_entry(seats[mine], &Map.put(&1, :timing, nets[seats[mine]]))
            |> Personality.exact()

          {_, decks} = pod(bots, seed, Map.put(others, mine, me))
          {name, seats[mine], mean(games(bots, seats, decks, seed, pairs)[mine])}
        end
      end)
      |> List.flatten()

    if rows == [], do: raise("no trial draft worked, see #{cfg.home}/crashes")

    for {name, _} <- arms do
      own = for {^name, id, rate} <- rows, do: {id, rate}
      rates = Enum.map(own, &elem(&1, 1))

      types =
        own
        |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
        |> Map.new(fn {id, r} -> {id, mean(r)} end)

      %{name: name, rate: mean(rates), half: half(rates), pods: length(rates), types: types}
    end
  end

  @doc """
  Gives the types their networks `new` in the training folders and at the table. A type that had no part in the
  practice drafts (set aside, or of other colours) begins with a copy of the one whose colours are closest, as it has its
  say in a seat's first picks too.
  """
  def install(cfg, bots, new, rounds \\ []) do
    base = DeckNets.dir(cfg.dirs.draft)
    trained = for id <- Map.keys(new), do: {id, colours(bots, id)}

    for {id, _} <- bots.drafter.deck_nets.entries, trained != [] do
      entry = DeckNets.entry(base, id)
      begun? = entry[:timing] != nil and learned?(entry.timing)

      net =
        cond do
          net = new[id] -> net
          begun? -> nil
          true -> new[closest(colours(bots, id), trained)]
        end

      if net do
        # The way here stays as earlier versions: how it timed its picks before, and every other round.
        steps = for {nets, i} <- Enum.with_index(rounds), rem(i, 2) == 1, n = nets[id], do: n

        for timing <- Enum.reverse([entry[:timing] | steps] |> Enum.uniq()),
            timing != nil and learned?(timing),
            do: DeckNets.remember(base, id, %{entry | timing: timing})

        DeckNets.put_entry(
          base,
          id,
          entry |> Map.take([:params, :value]) |> Map.put(:timing, net)
        )
      end
    end

    if cfg.publish,
      do: TrainCycle.publish_decks(cfg.dirs.draft, TrainEnv.dir(cfg.env, :draft))
  end

  # A network that has learned nothing yet adds nothing.
  defp learned?(timing), do: Enum.any?(timing.w2, &(&1 != 0.0))

  defp colours(bots, id) do
    case bots.drafter.deck_nets.entries[id].meta do
      %{colours: [_ | _] = colours} -> colours
      meta -> DeckNets.label_colours(Map.get(meta, :label) || id)
    end
  end

  # Most colours in common, then fewest others.
  defp closest(colours, trained) do
    {id, _} =
      Enum.min_by(trained, fn {id, c} -> {length(colours -- c), length(c -- colours), id} end)

    id
  end

  @doc "A trial's outcome as text."
  def table(arms) do
    "| Networks | Win rate | Drafts |\n|---|---|---|\n" <>
      Enum.map_join(arms, "\n", &"| #{&1.name} | #{pc(&1.rate)} +-#{pc(&1.half)} | #{&1.pods} |") <>
      "\n"
  end

  defp pmap(range, cfg, fun),
    do: StageLoop.pmap(range, cfg.workers, nil, %{stage: :timing}, fun) |> Enum.reject(&is_nil/1)

  defp mean([]), do: 0.0
  defp mean(xs), do: Enum.sum(xs) / length(xs)

  defp half(xs) when length(xs) < 2, do: 1.0

  defp half(xs) do
    m = mean(xs)
    1.96 * :math.sqrt(Enum.sum(Enum.map(xs, &((&1 - m) ** 2))) / (length(xs) - 1) / length(xs))
  end

  defp pc(x), do: "#{Float.round(100.0 * x, 1)}%"

  defp say(cfg, text) do
    cfg.say.(text)
    File.write!(Path.join(cfg.home, "log.md"), text <> "\n", [:append])
  end
end
