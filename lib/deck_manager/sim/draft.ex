defmodule DeckManager.Sim.Draft do
  @moduledoc """
  A simulated booster draft: `seats` bots each open a pack per round and pass
  (left, right, left), picking one card at a time until the packs are empty.

  Bots pick by `Rating` value plus color fit. Early picks take the best card;
  as a bot's pool grows it commits to its two strongest colors, stays open to a
  third color it has fixing for, and takes fixing lands that cover its colors.
  The deckbuilder then decides whether a splash (or more) is worth it. A little
  noise keeps drafts from repeating.

  Seats listed in `:model_seats` pick with the learned pick model instead
  (`DeckManager.Sim.Model`, which must be running), all of them in one batch
  per pick.

  Everything random runs off `:seed`, so a draft can be replayed exactly
  (given the same model).
  """

  alias DeckManager.Sim.{Cube, Model}

  @doc """
  Run one draft. Returns a list of seats, each `%{seat: i, picks: [card]}` with
  picks in pick order.

  Options: `:seed` (required), `:values` (`%{name => rating}`, required),
  `:seats` (8), `:rounds` (3), `:pack_size` (15), `:noise` (0.25),
  `:model_seats` (`[]`).
  """
  def run(cards, opts) do
    seats = Keyword.get(opts, :seats, 8)
    rounds = Keyword.get(opts, :rounds, 3)
    pack_size = Keyword.get(opts, :pack_size, 15)
    values = Keyword.fetch!(opts, :values)
    noise = Keyword.get(opts, :noise, 0.25)
    model_seats = Keyword.get(opts, :model_seats, [])

    :rand.seed(:exsss, {Keyword.fetch!(opts, :seed), 81, 1993})

    needed = seats * rounds * pack_size

    if length(cards) < needed do
      raise ArgumentError,
            "cube has #{length(cards)} cards; a #{seats}-seat draft needs #{needed}"
    end

    packs =
      cards
      |> Enum.shuffle()
      |> Enum.take(needed)
      |> Enum.chunk_every(pack_size)
      |> Enum.chunk_every(seats)

    pools = Map.new(0..(seats - 1), &{&1, []})

    pools =
      packs
      |> Enum.with_index()
      |> Enum.reduce(pools, fn {round_packs, round}, pools ->
        direction = if rem(round, 2) == 0, do: 1, else: -1
        draft_round(round_packs, pools, direction, values, noise, model_seats)
      end)

    Enum.map(0..(seats - 1), fn seat -> %{seat: seat, picks: Enum.reverse(pools[seat])} end)
  end

  # `packs` is indexed by the seat currently holding it. Pools are kept
  # newest-pick-first while drafting.
  defp draft_round(packs, pools, direction, values, noise, model_seats) do
    if Enum.all?(packs, &(&1 == [])) do
      pools
    else
      held = Enum.with_index(packs)
      model_picks = model_picks(held, pools, model_seats)

      {packs, pools} =
        Enum.map_reduce(held, pools, fn {pack, seat}, pools ->
          card = Map.get_lazy(model_picks, seat, fn -> pick(pack, pools[seat], values, noise) end)
          {List.delete(pack, card), Map.update!(pools, seat, &[card | &1])}
        end)

      draft_round(pass(packs, direction), pools, direction, values, noise, model_seats)
    end
  end

  defp model_picks(_held, _pools, []), do: %{}

  defp model_picks(held, pools, model_seats) do
    seats = Enum.filter(held, fn {pack, seat} -> seat in model_seats and pack != [] end)

    seats
    |> Enum.map(fn {pack, seat} -> {pack, pools[seat], length(pools[seat])} end)
    |> Model.picks()
    |> then(&Enum.zip(Enum.map(seats, fn {_, seat} -> seat end), &1))
    |> Map.new()
  end

  # Passing left means seat i receives the pack seat i-1 just held.
  defp pass(packs, 1), do: [List.last(packs) | Enum.drop(packs, -1)]
  defp pass([first | rest], -1), do: rest ++ [first]

  @doc """
  The card a bot with `pool` picks from `pack`.

  Fit to the bot's colors grows as its pool does: on-color cards get a bonus,
  cards in a color it has fixing for (two or more sources in the pool) a small
  penalty, and other off-color cards a big one. Lands are never penalized;
  they're worth more the more of the bot's colors they make.
  """
  def pick(pack, pool, values, noise \\ 0.0) do
    main = top_colors(pool, values)
    splash = splashable(pool, main)
    commit = pool |> length() |> Kernel.-(2) |> Kernel./(10) |> max(0.0) |> min(1.0)

    Enum.max_by(pack, fn card ->
      Map.get(values, card.name, 0.0) + fit(card, main, splash, commit) +
        noise * :rand.normal()
    end)
  end

  defp fit(card, main, splash, commit) do
    if Cube.land?(card) do
      overlap = Enum.count(Cube.fixing(card), &(&1 in main or &1 in splash))
      commit * 0.4 * min(overlap, 2)
    else
      colors = Cube.colors(card)
      off = Enum.reject(colors, &(&1 in main))

      cond do
        colors == [] -> 0.0
        off == [] -> commit * 1.0
        true -> -commit * Enum.sum(Enum.map(off, &if(&1 in splash, do: 0.4, else: 1.5)))
      end
    end
  end

  @doc "Colors outside `main` the pool has at least two fixing sources for."
  def splashable(pool, main) do
    pool
    |> Enum.flat_map(&Cube.fixing/1)
    |> Enum.frequencies()
    |> Enum.filter(fn {color, n} -> n >= 2 and color not in main end)
    |> Enum.map(&elem(&1, 0))
  end

  @doc "A pool's two strongest colors, by summed value of its spells (gold cards split theirs)."
  def top_colors(pool, values) do
    pool
    |> Enum.reject(&Cube.land?/1)
    |> Enum.flat_map(fn card ->
      colors = Cube.colors(card)
      share = Map.get(values, card.name, 0.0) / max(length(colors), 1)
      Enum.map(colors, &{&1, share})
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.map(fn {color, shares} -> {color, Enum.sum(shares)} end)
    |> Enum.sort_by(&elem(&1, 1), :desc)
    |> Enum.take(2)
    |> Enum.map(&elem(&1, 0))
  end
end
