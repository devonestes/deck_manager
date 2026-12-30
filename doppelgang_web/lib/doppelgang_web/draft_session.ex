defmodule DoppelgangWeb.DraftSession do
  @moduledoc """
  A booster draft with the player in seat 0 and seven bots, one pick at a time. Bots pick
  exactly as in `Doppelgang.Draft.run/2` (rating, colour fit, signals off by default), or,
  where the environment has one, with the draft loop's champion (`DoppelgangWeb.Bots.drafter/1`)
  or the archetype drafter (`DoppelgangWeb.Bots.selector/1`).

  The environment is a cube or a retail set (`Doppelgang.Environment`): a set's packs are
  boosters as collated (`Doppelgang.CardSet`), so its packs are 14 cards. The bots' ratings
  are `Doppelgang.Environment.values/2`.
  """

  alias Doppelgang.{Builder, CardSet, Deckbuilder, Draft, Drafter, Environment}
  alias Doppelgang.ArchetypePick.Selector
  alias DoppelgangWeb.Bots

  @seats 8
  @rounds 3
  @noise 0.25

  defstruct [
    :values,
    :shares,
    :rng,
    :packs,
    :pools,
    :reads,
    :round,
    :rest,
    :seed,
    selectors: %{},
    seen: %{},
    cube: :pauper,
    pack_size: 15
  ]

  @doc """
  A new draft of `cube` (an environment, `Doppelgang.Environment.all/0`). A cube whose cards
  are still being added to the engine is drafted from the cards it can play, repeated to
  fill the packs; a set from boosters of the cards it can play.
  """
  def new(seed, cube \\ :pauper) do
    source = Environment.source(cube)
    cards = Environment.cards(source)
    values = Environment.values(cube, cards)
    rng = :rand.seed_s(:exsss, {seed, 81, 1993})
    {packs, pack_size, rng} = deal(source, rng)
    [first | rest] = packs

    %__MODULE__{
      seed: seed,
      values: values,
      shares: Draft.shares(cards, values),
      rng: rng,
      packs: first,
      rest: rest,
      pools: Map.new(0..(@seats - 1), &{&1, []}),
      reads: Map.new(0..(@seats - 1), &{&1, %{}}),
      round: 0,
      cube: cube,
      pack_size: pack_size
    }
  end

  defp deal(%CardSet{} = set, rng) do
    {packs, rng} = CardSet.packs(set, @seats * @rounds, rng)
    {Enum.chunk_every(packs, @seats), CardSet.pack_size(set), rng}
  end

  defp deal(cards, rng) do
    {shuffled, rng} = shuffle(cards, rng)

    packs =
      shuffled
      |> Enum.take(@seats * @rounds * 15)
      |> Enum.chunk_every(15)
      |> Enum.chunk_every(@seats)

    {packs, 15, rng}
  end

  @doc """
  Loads the networks of every environment that has them, one after the other, so that nobody waits for them at the first
  pick: a pick and the bots' decks of a small draft each. What goes wrong is told and leaves the rest alone.
  """
  def warm do
    for env <- Environment.all(), Environment.other_versions(env) != [] do
      try do
        Doppelgang.Versions.start(env)
      rescue
        e -> IO.puts(:stderr, "#{env} got no networks: #{Exception.message(e)}")
      end
    end

    for env <- Environment.all(),
        Doppelgang.TrainEnv.dir(env, :draft) |> Path.join("decks") |> File.dir?() do
      try do
        env |> then(&new(1, &1)) |> take(0) |> bot_decks()
      rescue
        e -> IO.puts(:stderr, "#{env} isn't warm: #{Exception.message(e)}")
      end
    end

    :ok
  end

  @doc "How many of the environment's cards the engine can play, and how many it has."
  def ready(cube), do: Environment.ready(cube)

  def done?(%__MODULE__{packs: packs, rest: rest}),
    do: rest == [] and Enum.all?(packs, &(&1 == []))

  @doc "The pack in front of the player."
  def pack(%__MODULE__{packs: [mine | _]}), do: mine

  @doc "The player's picks, in pick order."
  def picks(%__MODULE__{pools: pools}), do: Enum.reverse(pools[0])

  def pick_number(s), do: s.pack_size - length(pack(s)) + 1
  def round(s), do: s.round + 1

  @doc "The player takes the card at `index` of their pack; every bot picks; packs pass."
  def take(%__MODULE__{} = s, index) do
    {held, s} =
      s.packs
      |> Enum.with_index()
      |> Enum.map_reduce(s, fn
        {pack, 0}, s ->
          card = Enum.at(pack, index)
          {List.delete_at(pack, index), %{s | pools: Map.update!(s.pools, 0, &[card | &1])}}

        {pack, seat}, s ->
          bot_pick(s, seat, pack, Bots.person(s.cube, s.seed, seat) || Bots.selector(s.cube))
      end)

    direction = if rem(s.round, 2) == 0, do: 1, else: -1
    s = %{s | packs: pass(held, direction)}

    case s do
      %{packs: packs, rest: [next | rest]} when hd(packs) == [] ->
        %{s | packs: next, rest: rest, round: s.round + 1}

      s ->
        s
    end
  end

  defp bot_pick(s, seat, pack, %{kind: :heuristic} = drafter) do
    read = Draft.read(s.reads[seat], pack, s.values, s.shares, s.pack_size)
    # `Map.get`: a draft saved before there was a `seen` has none.
    all_seen = Map.get(s, :seen, %{})
    seen = Map.get(all_seen, seat, [])
    ctx = %{values: s.values, pack_size: s.pack_size, seen: seen}
    {card, rng} = Drafter.pick(drafter, pack, s.pools[seat], ctx, read, s.rng)

    {List.delete(pack, card),
     %{
       s
       | rng: rng,
         pools: Map.update!(s.pools, seat, &[card | &1]),
         reads: Map.put(s.reads, seat, read)
     }
     |> Map.put(:seen, Map.put(all_seen, seat, seen ++ [Enum.map(pack, & &1.name)]))}
  end

  # A bot's pick with the archetype drafter: its state is kept without the pool's sum (a
  # tensor), which the next pick adds again from the pool.
  defp bot_pick(s, seat, pack, %{} = system) do
    state = Map.get(s, :selectors, %{})[seat] || Selector.new_state(system)

    {card, state, rng, _} =
      Selector.pick(system, state, pack, s.pools[seat], s.pack_size, @noise, s.rng)

    state = %{state | sum: nil, n: 0, seen: 0}

    {List.delete(pack, card),
     %{
       s
       | rng: rng,
         pools: Map.update!(s.pools, seat, &[card | &1]),
         selectors: Map.put(Map.get(s, :selectors, %{}), seat, state)
     }}
  end

  defp bot_pick(s, seat, pack, nil) do
    read = Draft.read(s.reads[seat], pack, s.values, s.shares, s.pack_size)
    opts = [openness: Draft.openness(read)]
    {card, rng} = Draft.pick(pack, s.pools[seat], s.values, @noise, s.rng, opts)

    {List.delete(pack, card),
     %{
       s
       | rng: rng,
         pools: Map.update!(s.pools, seat, &[card | &1]),
         reads: Map.put(s.reads, seat, read)
     }}
  end

  @doc "Each bot's built deck, with its seat."
  def bot_decks(%__MODULE__{} = s) do
    for seat <- 1..(@seats - 1), do: {seat, build(s, Enum.reverse(s.pools[seat]))}
  end

  @doc """
  The best deck of `pool` with `companion` (a card of it), or nil if the pool has none that
  meets its condition.
  """
  def build_for(%__MODULE__{} = s, pool, companion) do
    others = Enum.reject(pool, &(&1.companion != nil and &1.name != companion.name))

    case Deckbuilder.build(others, s.values, companions: :always) do
      %{companion: _} = deck -> deck
      _ -> nil
    end
  end

  @doc """
  The deck the bots' builder makes of `pool` in this draft's cube: the build loop's champion,
  else the deck builder with the cube's options. The player's suggested deck comes from here
  too, so it's built the way the bots build theirs.
  """
  def build(%__MODULE__{} = s, pool) do
    case Bots.builder(s.cube) do
      nil -> Deckbuilder.build(pool, s.values, Bots.build_opts(s.cube))
      builder -> Builder.deck(builder, pool, s.values)
    end
  end

  # Passing left means seat i receives the pack seat i-1 just held.
  defp pass(packs, 1), do: [List.last(packs) | Enum.drop(packs, -1)]
  defp pass([first | rest], -1), do: rest ++ [first]

  defp shuffle(list, rng) do
    {keyed, rng} =
      Enum.map_reduce(list, rng, fn x, rng ->
        {r, rng} = :rand.uniform_s(rng)
        {{r, x}, rng}
      end)

    {keyed |> Enum.sort_by(&elem(&1, 0)) |> Enum.map(&elem(&1, 1)), rng}
  end
end
