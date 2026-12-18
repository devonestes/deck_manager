defmodule DoppelgangWeb.DraftSession do
  @moduledoc """
  A booster draft with the player in seat 0 and seven bots, one pick at a time. Bots pick
  exactly as in `Doppelgang.Draft.run/2` (rating, colour fit, signals off by default).

  In the cubes of `@network_cubes` the bots rate cards with the card-value network
  (`Doppelgang.CardModel`, the project's saved one) rather than `Doppelgang.Rating`: in
  mixed On a Stick pods its seats beat seats with the ratings 67.8% of 3,200 games (scale
  5.0), while in pauper the ratings, tuned card by card over 24 rounds, still win.
  """

  alias Doppelgang.{CardModel, Cube, Deckbuilder, Draft, Rating}

  @network_cubes [:on_a_stick]
  @network_scale 5.0

  @seats 8
  @rounds 3
  @pack_size 15
  @noise 0.25

  defstruct [:values, :shares, :rng, :packs, :pools, :reads, :round, :rest, :seed, cube: :pauper]

  @doc """
  A new draft of `cube` (`Doppelgang.Cube.cubes/0`). A cube whose cards are still being
  added to the engine is drafted from the cards it can play, repeated to fill the packs.
  """
  def new(seed, cube \\ :pauper) do
    cards = Cube.cards(cube)
    values = values(cards, cube)
    rng = :rand.seed_s(:exsss, {seed, 81, 1993})
    {shuffled, rng} = shuffle(fill(cards), rng)

    [first | rest] =
      shuffled
      |> Enum.take(@seats * @rounds * @pack_size)
      |> Enum.chunk_every(@pack_size)
      |> Enum.chunk_every(@seats)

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
      cube: cube
    }
  end

  # The bots' ratings: in its cubes, the card-value network's, fine-tuned for the cube if
  # there's a model for it (`CardModel.saved/1`), if one is saved.
  defp values(cards, cube) do
    case cube in @network_cubes and CardModel.saved(Atom.to_string(cube)) do
      model when is_map(model) -> CardModel.values(model, cards, scale: @network_scale)
      _ -> Rating.values(cards)
    end
  end

  @doc "How many of the cube's cards the engine can play, and how many it has."
  def ready(cube), do: {length(Cube.cards(cube)), length(Cube.names(cube))}

  defp fill(cards) do
    needed = @seats * @rounds * @pack_size
    if length(cards) >= needed, do: cards, else: cards |> Stream.cycle() |> Enum.take(needed)
  end

  def done?(%__MODULE__{packs: packs, rest: rest}),
    do: rest == [] and Enum.all?(packs, &(&1 == []))

  @doc "The pack in front of the player."
  def pack(%__MODULE__{packs: [mine | _]}), do: mine

  @doc "The player's picks, in pick order."
  def picks(%__MODULE__{pools: pools}), do: Enum.reverse(pools[0])

  def pick_number(s), do: @pack_size - length(pack(s)) + 1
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
          read = Draft.read(s.reads[seat], pack, s.values, s.shares, @pack_size)
          opts = [openness: Draft.openness(read)]
          {card, rng} = Draft.pick(pack, s.pools[seat], s.values, @noise, s.rng, opts)

          {List.delete(pack, card),
           %{
             s
             | rng: rng,
               pools: Map.update!(s.pools, seat, &[card | &1]),
               reads: Map.put(s.reads, seat, read)
           }}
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

  @doc "Each bot's built deck, with its seat."
  def bot_decks(%__MODULE__{} = s) do
    for seat <- 1..(@seats - 1) do
      {seat, Deckbuilder.build(Enum.reverse(s.pools[seat]), s.values)}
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
