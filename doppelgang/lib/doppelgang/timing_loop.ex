defmodule Doppelgang.TimingLoop do
  @moduledoc """
  When to take which card (`Doppelgang.PickTiming`), learned from nothing but how drafts ended: `learn/4` moves each type's
  network towards the picks of the drafts that went well for it (`Doppelgang.WholeDeck` plays them), other types' drafts
  counting a little too, as when a card comes back is the same for all. `trial/5` tells how sets of networks do.
  """

  alias Doppelgang.WholeDeck

  alias Doppelgang.{
    CardNet,
    CardRows,
    DeckImprove,
    Personality,
    PickTiming,
    Pod,
    StageLoop,
    Trophy,
    Workers
  }

  @others 0.25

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

  @doc """
  Each type's network moved by what drafts that went better than usual for their type did and those that went worse
  didn't (`Doppelgang.WholeDeck.advantage/1`), the type's own counting most. One draft table in five is held out: a
  network that doesn't tell good from bad drafts better there stays as it was. Then the part of each that reads single cards
  (`Doppelgang.CardNet`) learns the same, from the picks whose packs are still known by name. Options: `:place` and `:ratings` (`%{id => card worths}`) for it,
  `:workers`.
  """
  def learn(nets, drafts, seed \\ 1, opts \\ []) do
    better = WholeDeck.advantage(drafts)
    {held, taught} = Enum.split_with(drafts, &WholeDeck.held?(&1.pod))
    data = fn drafts -> drafts |> Enum.flat_map(& &1.picks) |> PickTiming.data() end

    if Enum.all?([held, taught], fn of -> Enum.any?(of, &(&1.picks != [])) end) do
      {seen, unseen} = {data.(taught), data.(held)}

      weights = fn drafts, id ->
        for d <- drafts,
            w = better.(d) * if(d.id == id, do: 1.0, else: @others),
            _ <- d.picks,
            do: w
      end

      fitted =
        Map.new(nets, fn {id, net} ->
          {id,
           PickTiming.fit(net, seen, weights.(taught, id),
             seed: seed,
             epochs: 6,
             held: {unseen, weights.(held, id)}
           )}
        end)

      {taught, held} = {sights(taught), sights(held)}

      nets
      |> Map.keys()
      |> Workers.map(Keyword.get(opts, :workers, 1), fn id ->
        {id, cards(id, nets[id], fitted[id], better, {taught, held}, [seed: seed] ++ opts)}
      end)
      |> Map.new()
    else
      nets
    end
  end

  # Every pick with what its seat saw: `[{draft, pick, row, packs seen before}]`.
  defp sights(drafts) do
    for %{rows: _} = d <- drafts,
        packs = Enum.map(d.rows, & &1.pack),
        {pick, i} <- at(d),
        do: {d, pick, Enum.at(d.rows, i), Enum.take(packs, i)}
  end

  # Which pick of the draft each of its lessons is of: every one with a choice, or of a saved draft every third of these
  # (`Doppelgang.SavedDrafts.write/4`). None if they don't fit together.
  defp at(%{picks: picks, rows: rows} = d) do
    all = for {%{pack: [_, _ | _]}, i} <- Enum.with_index(rows), do: i
    some = for {i, k} <- Enum.with_index(all), rem(k + Map.get(d, :seat, 0), 3) == 0, do: i

    same? = fn places ->
      length(places) == length(picks) and
        Enum.all?(Enum.zip(picks, places), fn {{_, _, label}, i} ->
          row = Enum.at(rows, i)
          Enum.at(row.pack, label) == row.label
        end)
    end

    Enum.zip(picks, Enum.find([all, some], [], same?))
  end

  defp cards(id, old, new, better, {taught, held}, opts) do
    old = CardNet.at(old, opts[:place], Map.get(opts[:ratings] || %{}, id))
    about = CardNet.about(old)

    cases = fn sights ->
      for {d, {_, _, label} = pick, row, seen} <- sights do
        weight = better.(d) * if(d.id == id, do: 1.0, else: @others)

        see = fn ->
          seen
          |> CardRows.sight(row.pool, row.pack, row.pick + length(row.pack))
          |> CardRows.pick(about)
        end

        %{pick: pick, see: see, target: &CardNet.moved(&1, label, weight), weight: 1.0}
      end
    end

    {net, _} =
      CardNet.learn(
        old,
        CardNet.at(new, opts[:place], Map.get(opts[:ratings] || %{}, id)),
        {cases.(taught), cases.(held)},
        fn net, rows -> PickTiming.plain_scores(net, Enum.map(rows, & &1.pick)) end,
        :taken,
        by: PickTiming.sharpness(),
        seed: opts[:seed]
      )

    CardNet.bare(net)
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
end
