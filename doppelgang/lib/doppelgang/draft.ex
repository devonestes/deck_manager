defmodule Doppelgang.Draft do
  @moduledoc """
  A simulated booster draft: `seats` bots each open a pack per round and
  pass (left, right, left), picking one card at a time until the packs are
  empty.

  Bots pick by `Doppelgang.Rating` value plus colour fit. Early picks take
  the best card; as a bot's pool grows it commits to its two strongest
  colours, stays open to a third colour it has fixing for, and takes fixing
  lands that cover its colours. `Doppelgang.Deckbuilder` then decides
  whether a splash (or more) is worth it. A little noise keeps drafts from
  repeating.

  Everything random runs off `:seed` (its own random state, not the
  process's), so a draft can be replayed exactly.
  """

  alias Doppelgang.{Card, Cube}

  # With the learned ratings (Rating.values/1), whole pods drafting with 2.0 built decks that
  # beat pods with 1.0 54.1% ± 1.0 (2,560 games), and twice as many of them two colours.
  @commitment 2.0

  @doc """
  Runs one draft of `cards` (`Doppelgang.Card`s, one per copy, such as
  `Doppelgang.Cube.cards/0`). Returns a list of seats, each `%{seat: i,
  picks: [card]}` with picks in pick order.

  Options: `:seed` (required), `:values` (`%{name => rating}`, required),
  `:seat_values` (`%{seat => values}` for seats that rate cards their own
  way, to pit one set of ratings against another in the same draft),
  `:commitment` (how strongly bots keep to their colours: it scales the
  fit bonus and penalties of `pick/6`; default 2.0),
  `:seats` (8), `:rounds` (3), `:pack_size` (15), `:noise` (0.25).
  """
  def run(cards, opts) do
    seats = Keyword.get(opts, :seats, 8)
    rounds = Keyword.get(opts, :rounds, 3)
    pack_size = Keyword.get(opts, :pack_size, 15)
    default = Keyword.fetch!(opts, :values)
    seat_values = Keyword.get(opts, :seat_values, %{})
    commitment = Keyword.get(opts, :commitment, @commitment)

    values =
      Map.new(0..(seats - 1), fn seat ->
        {seat, {Map.get(seat_values, seat, default), commitment}}
      end)

    noise = Keyword.get(opts, :noise, 0.25)
    rng = :rand.seed_s(:exsss, {Keyword.fetch!(opts, :seed), 81, 1993})

    needed = seats * rounds * pack_size

    if length(cards) < needed do
      raise ArgumentError,
            "the cube has #{length(cards)} cards; a #{seats}-seat draft needs #{needed}"
    end

    {shuffled, rng} = shuffle(cards, rng)

    packs =
      shuffled
      |> Enum.take(needed)
      |> Enum.chunk_every(pack_size)
      |> Enum.chunk_every(seats)

    pools = Map.new(0..(seats - 1), &{&1, []})

    {pools, _rng} =
      packs
      |> Enum.with_index()
      |> Enum.reduce({pools, rng}, fn {round_packs, round}, {pools, rng} ->
        direction = if rem(round, 2) == 0, do: 1, else: -1
        draft_round(round_packs, pools, direction, values, noise, rng)
      end)

    Enum.map(0..(seats - 1), fn seat -> %{seat: seat, picks: Enum.reverse(pools[seat])} end)
  end

  # `packs` is indexed by the seat holding it, `values` by seat. Pools are kept newest pick
  # first while drafting.
  defp draft_round(packs, pools, direction, values, noise, rng) do
    if Enum.all?(packs, &(&1 == [])) do
      {pools, rng}
    else
      {{packs, pools}, rng} =
        packs
        |> Enum.with_index()
        |> Enum.reduce({{[], pools}, rng}, fn {pack, seat}, {{held, pools}, rng} ->
          {seat_values, commitment} = values[seat]
          {card, rng} = pick(pack, pools[seat], seat_values, noise, rng, commitment)
          {{[List.delete(pack, card) | held], Map.update!(pools, seat, &[card | &1])}, rng}
        end)

      draft_round(pass(Enum.reverse(packs), direction), pools, direction, values, noise, rng)
    end
  end

  # Passing left means seat i receives the pack seat i-1 just held.
  defp pass(packs, 1), do: [List.last(packs) | Enum.drop(packs, -1)]
  defp pass([first | rest], -1), do: rest ++ [first]

  @doc """
  The card a bot with `pool` picks from `pack`, and the random state after.

  Fit to the bot's colours grows as its pool does: on-colour cards get a
  bonus, cards in a colour it has fixing for (two or more sources in the
  pool) a small penalty, and other off-colour cards a big one. Lands are
  never penalized; they're worth more the more of the bot's colours they
  make.
  """
  def pick(pack, pool, values, noise, rng, commitment \\ @commitment) do
    main = top_colours(pool, values)
    splash = splashable(pool, main)

    commit =
      pool
      |> length()
      |> Kernel.-(2)
      |> Kernel./(10)
      |> max(0.0)
      |> min(1.0)
      |> Kernel.*(commitment)

    {scored, rng} =
      Enum.map_reduce(pack, rng, fn card, rng ->
        {r, rng} = :rand.normal_s(rng)

        {{Map.get(values, card.name, 0.0) + fit(card, main, splash, commit) + noise * r, card},
         rng}
      end)

    {scored |> Enum.max_by(&elem(&1, 0)) |> elem(1), rng}
  end

  defp fit(card, main, splash, commit) do
    if Cube.land?(card) do
      overlap = Enum.count(Cube.fixing(card), &(&1 in main or &1 in splash))
      commit * 0.4 * min(overlap, 2)
    else
      colours = Cube.colours(card)
      off = Enum.reject(colours, &(&1 in main))

      cond do
        colours == [] -> 0.0
        off == [] -> commit * 1.0
        true -> -commit * Enum.sum(Enum.map(off, &if(&1 in splash, do: 0.4, else: 1.5)))
      end
    end
  end

  @doc "Colours outside `main` the pool has at least two fixing sources for."
  def splashable(pool, main) do
    pool
    |> Enum.flat_map(&Cube.fixing/1)
    |> Enum.frequencies()
    |> Enum.filter(fn {colour, n} -> n >= 2 and colour not in main end)
    |> Enum.map(&elem(&1, 0))
  end

  @doc "A pool's two strongest colours, by summed value of its spells (gold cards split theirs)."
  def top_colours(pool, values) do
    pool
    |> Enum.reject(&Cube.land?/1)
    |> Enum.flat_map(fn %Card{} = card ->
      colours = Cube.colours(card)
      share = Map.get(values, card.name, 0.0) / max(length(colours), 1)
      Enum.map(colours, &{&1, share})
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.map(fn {colour, shares} -> {colour, Enum.sum(shares)} end)
    |> Enum.sort_by(&elem(&1, 1), :desc)
    |> Enum.take(2)
    |> Enum.map(&elem(&1, 0))
  end

  # A uniform shuffle drawn from `rng`: sort by a random key each.
  defp shuffle(list, rng) do
    {keyed, rng} =
      Enum.map_reduce(list, rng, fn x, rng ->
        {r, rng} = :rand.uniform_s(rng)
        {{r, x}, rng}
      end)

    {keyed |> Enum.sort_by(&elem(&1, 0)) |> Enum.map(&elem(&1, 1)), rng}
  end
end
