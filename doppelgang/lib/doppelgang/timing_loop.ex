defmodule Doppelgang.TimingLoop do
  @moduledoc """
  When to take which card (`Doppelgang.PickTiming`), learned from nothing but how drafts ended: `learn/4` moves each type's
  network towards the picks of the drafts that went well for it (`Doppelgang.WholeDeck` plays them), other types' drafts
  counting a little too, as when a card comes back is the same for all. `trial/5` tells how sets of networks do.
  """

  alias Doppelgang.{
    DeckImprove,
    Personality,
    PickTiming,
    Pod,
    StageLoop,
    Trophy
  }

  @others 0.25
  @sharpness 0.15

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
