defmodule Doppelgang.Seating do
  @moduledoc """
  Which deck sits where in the drafts of a training turn, in any environment.

  Decks that share a colour take each other's cards, so how a deck does depends on who else sits at the table: in Foundations every
  colour shared with a neighbour cost a deck about three points. Dealt deck by deck, a colour for which more decks were
  found would be crowded for that alone, and its decks would look weak beside the others. So a seat goes to a set of
  colours first, and then to one of the decks that have it, the one that sat least.

  Sets of colours sit equally often as long as every colour is wanted equally then, as with all ten pairs. Where it isn't
  (a pair without a deck, decks of three colours that mostly share one), those of the crowded colours sit less often and
  the others more (`shares/1`): a deck wants a seat's cards in equal parts of each of its colours.
  """

  # A set of colours sits at least half and at most twice as often as if all sat equally: each deck needs its games.
  @most 2.0
  @rounds 200

  # Drafts whose seeds are of the same thousand are dealt together, as the drafts of a training turn are.
  @block 1000

  @doc """
  The seats of the draft `seed`, `%{seat => id}`, among `decks` (`[%{id:, colours:}]`): always the same for a seed. Seeds that
  follow each other in the same thousand are one deal (`deal/4`), in which every deck gets its turn.
  """
  def seats(decks, seed) do
    k = Integer.mod(seed, @block)
    decks |> deal(k + 1, seed - k) |> List.last()
  end

  @doc """
  The seats of `drafts` drafts in a row, `[%{seat => id}]`. No two decks of a draft have the same colours, unless there
  are fewer sets of colours than seats: then each is there once before any is twice. `sat` (`%{id => seats}`) is how often decks sat before.
  """
  def deal(decks, drafts, seed, sat \\ %{}) do
    rng = :rand.seed_s(:exsss, {seed, 11, 13})

    ids =
      decks |> Enum.group_by(&key/1, & &1.id) |> Map.new(fn {k, ids} -> {k, Enum.sort(ids)} end)

    shares = ids |> Map.keys() |> shares()
    # How many seats each set of colours is still owed.
    owed = Map.new(shares, fn {k, _} -> {k, 0.0} end)

    {plans, _} =
      Enum.map_reduce(1..drafts//1, {owed, sat, rng}, fn _, {owed, sat, rng} ->
        owed = Map.new(owed, fn {k, x} -> {k, x + 8 * shares[k]} end)

        {keys, {owed, _, rng}} =
          Enum.map_reduce(1..8, {owed, %{}, rng}, fn _, {owed, here, rng} ->
            {k, rng} =
              first(Map.keys(owed), &{Map.get(here, &1, 0), -Float.round(owed[&1], 6)}, rng)

            {k, {Map.update!(owed, k, &(&1 - 1)), Map.update(here, k, 1, &(&1 + 1)), rng}}
          end)

        {chosen, {sat, rng}} =
          Enum.map_reduce(keys, {sat, rng}, fn k, {sat, rng} ->
            {id, rng} = first(ids[k], &Map.get(sat, &1, 0), rng)
            {id, {Map.update(sat, id, 1, &(&1 + 1)), rng}}
          end)

        {order, rng} = shuffle(chosen, rng)
        {order |> Enum.with_index() |> Map.new(fn {id, i} -> {i, id} end), {owed, sat, rng}}
      end)

    plans
  end

  @doc """
  How often each of `sets` (sorted lists of colours) is to sit, `%{set => share}`, all together 1: equally, but for what it takes
  that no colour is wanted more than another (`load/1`).
  """
  def shares(sets) do
    even = 1.0 / max(length(sets), 1)
    # (Nobody sits twice in a draft while there are enough sets for all seats.)
    most = if length(sets) >= 8, do: min(even * @most, 1 / 8), else: even * @most
    balance(Map.new(sets, &{&1, even}), {even / @most, most}, @rounds)
  end

  @doc "How much each colour is wanted when sets of colours sit as often as `shares` says: `%{colour => share}`."
  def load(shares) do
    for {set, share} <- shares, c <- set, reduce: %{} do
      acc -> Map.update(acc, c, share / length(set), &(&1 + share / length(set)))
    end
  end

  defp balance(shares, _bounds, 0), do: shares

  defp balance(shares, {least, most} = bounds, rounds) do
    load = load(shares)
    level = Enum.sum(Map.values(load)) / max(map_size(load), 1)

    next =
      Map.new(shares, fn {set, share} ->
        crowded = for(c <- set, do: :math.log(load[c] / level)) |> Enum.sum()
        by = :math.exp(-0.5 * crowded / max(length(set), 1))
        {set, (share * by) |> max(least) |> min(most)}
      end)

    total = next |> Map.values() |> Enum.sum()
    balance(Map.new(next, fn {set, x} -> {set, x / total} end), bounds, rounds - 1)
  end

  defp key(%{colours: colours}), do: Enum.sort(colours || [])

  # The one of `list` with the least `by`, any of them when they are equal.
  defp first(list, by, rng) do
    {shuffled, rng} = shuffle(list, rng)
    {Enum.min_by(shuffled, by), rng}
  end

  defp shuffle(list, rng) do
    {keyed, rng} =
      Enum.map_reduce(list, rng, fn x, rng ->
        {r, rng} = :rand.uniform_s(rng)
        {{r, x}, rng}
      end)

    {keyed |> Enum.sort() |> Enum.map(&elem(&1, 1)), rng}
  end
end
