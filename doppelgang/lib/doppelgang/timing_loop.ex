defmodule Doppelgang.TimingLoop do
  @moduledoc """
  Teaches the deck types of an environment when to take which card (`Doppelgang.PickTiming`,
  `mix doppelgang.timing <env>`), from nothing but how their drafts ended.

  A round:

    1. practice drafts in which every seat is steered into another type and times its picks in its
       own random way, the same for the whole draft (its type's network moved at random), so that all
       sorts of habits meet: one seat grabs what another leaves for later;
    2. all decks of a pod play each other, each piloted by its type's player;
    3. each type's network learns the picks of the drafts by how well they ended compared with what the
       type usually wins. Other types' drafts count a little too: when a card comes back is the same for all.

  What the last round leaves is kept (`install/3`); `check/4` can play it against the old networks in the same
  packs, to be told and nothing more. `data/train/<env>/timing/` has the networks of every round and `log.md`.
  """

  alias Doppelgang.{
    DeckImprove,
    DeckNets,
    PickTiming,
    Pod,
    StageLoop,
    TrainCycle,
    TrainEnv,
    Trophy
  }

  @others 0.25
  @sharpness 0.15
  # Fewer check pods than this can't show a type to be worse.
  @enough 10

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

    {new, _} =
      Enum.reduce(1..rounds//1, {first, []}, fn round, {nets, before} ->
        wide = spread * :math.pow(0.5, (round - 1) / max(rounds - 1, 1))
        drafts = practice(cfg, bots, nets, wide, rem(stamp, 1_000_000) * 1000 + round * 100_000)
        # The last round's drafts still say something, half as much.
        nets = learn(nets, drafts, before, round)

        File.write!(
          Path.join(home, "round-#{stamp}-#{round}.etf"),
          :erlang.term_to_binary(nets, [:compressed])
        )

        say(cfg, "round #{round}: #{length(drafts)} drafts, spread #{Float.round(wide, 2)}")
        {nets, drafts}
      end)

    # What the practice drafts taught stays. Against the old way of drafting it can be told how it does, but that
    # is no fair trial: drafters who wait find nothing left among those who don't.
    result =
      case Keyword.get(opts, :check_pods, 0) do
        0 -> nil
        pods -> check(cfg, bots, {old, new}, pods) |> tap(&say(cfg, table(bots, &1)))
      end

    install(cfg, bots, new)
    say(cfg, "#{map_size(new)} decks have their new pick timing")
    %{networks: new, check: result}
  end

  ## Practice

  @doc false
  def practice(cfg, bots, nets, spread, base) do
    pmap(1..cfg.pods, cfg, fn k ->
      seed = base + k
      seats = DeckImprove.seats(bots, seed)
      own = Map.new(seats, fn {i, id} -> {i, PickTiming.vary(nets[id], spread, seed * 8 + i)} end)
      {drafts, decks} = pod(bots, seed, seats, own)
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

  # A pod with seat `i` steered into the type `seats[i]` and timing its picks by `own[i]` (nil: by none).
  defp pod(bots, seed, seats, own) do
    drafters =
      Map.new(seats, fn {i, id} ->
        {i, DeckImprove.steered(put_in(bots.drafter.deck_nets.entries[id][:timing], own[i]), id)}
      end)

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

  ## The check

  @doc """
  `{old, new}` networks (`%{id => network}`) against each other: pods in which half the seats time their
  picks the new way and half the old way, the same packs again the other way round, new decks against old ones only.
  Returns `%{rate:, half:, types: %{id => %{gain:, half:, pods:, worse:}}}`: the share the new way won, and what
  each type gained by it.
  """
  def check(cfg, bots, {old, new}, pods) do
    rows =
      pmap(1..pods, cfg, fn k ->
        seed = 900_000_000 + k
        seats = DeckImprove.seats(bots, seed)

        [even, odd] =
          for side <- [0, 1] do
            own =
              Map.new(seats, fn {i, id} -> {i, if(rem(i, 2) == side, do: new, else: old)[id]} end)

            {_, decks} = pod(bots, seed, seats, own)
            games(bots, seats, decks, seed, for(a <- [0, 2, 4, 6], b <- [1, 3, 5, 7], do: {a, b}))
          end

        for {i, id} <- seats do
          {mine, other} = if rem(i, 2) == 0, do: {even, odd}, else: {odd, even}
          %{id: id, new: mean(mine[i]), old: mean(other[i])}
        end
      end)

    if rows == [], do: raise("no check draft worked, see #{cfg.home}/crashes")
    rates = for pod <- rows, do: mean(Enum.map(pod, & &1.new))

    # Between a type's two drafts its rivals changed ways too, so the difference is what it gained plus
    # what they did on average.
    rivals = mean(for pod <- rows, r <- pod, do: r.new - r.old) / 2

    types =
      rows
      |> Enum.concat()
      |> Enum.group_by(& &1.id, &(&1.new - &1.old - rivals))
      |> Map.new(fn {id, gains} ->
        {gain, half} = {mean(gains), half(gains)}

        {id,
         %{
           gain: gain,
           half: half,
           pods: length(gains),
           worse: length(gains) >= @enough and gain + half < 0
         }}
      end)

    %{rate: mean(rates), half: half(rates), pods: length(rows), types: types}
  end

  @doc """
  Gives the types their networks `new` in the training folders and at the table. A type that had no part in the
  practice drafts (set aside, or of other colours) begins with a copy of the one whose colours are closest, as it has its
  say in a seat's first picks too.
  """
  def install(cfg, bots, new) do
    base = DeckNets.dir(cfg.dirs.draft)
    trained = for id <- Map.keys(new), do: {id, colours(bots, id)}

    for {id, _} <- bots.drafter.deck_nets.entries, trained != [] do
      entry = DeckNets.entry(base, id)
      begun? = entry[:timing] != nil and Enum.any?(entry.timing.w2, &(&1 != 0.0))

      net =
        cond do
          net = new[id] -> net
          begun? -> nil
          true -> new[closest(colours(bots, id), trained)]
        end

      if net,
        do:
          DeckNets.put_entry(
            base,
            id,
            entry |> Map.take([:params, :value]) |> Map.put(:timing, net)
          )
    end

    if cfg.publish,
      do: TrainCycle.publish_decks(cfg.dirs.draft, TrainEnv.dir(cfg.env, :draft))
  end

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

  defp table(bots, r) do
    "new timing against the old: #{pc(r.rate)} +-#{pc(r.half)} (#{r.pods} pods, #{r.pods * 32} games)\n\n" <>
      "| Deck | Gain | Pods |\n|---|---|---|\n" <>
      (r.types
       |> Enum.sort_by(&(-elem(&1, 1).gain))
       |> Enum.map_join("\n", fn {id, t} ->
         "| #{DeckImprove.label(bots, id)} | #{pc(t.gain)} +-#{pc(t.half)}#{if t.worse, do: ", clearly worse"} | #{t.pods} |"
       end)) <> "\n"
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
