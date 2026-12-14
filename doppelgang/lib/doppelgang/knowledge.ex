defmodule Doppelgang.Knowledge do
  @moduledoc """
  Card counting from one player's view: what another player's hidden cards
  (hand and library) could be, given their decklist. Every card of theirs
  that has been seen (graveyard, battlefield, stack) is taken out of the
  decklist; the rest are hidden.

  It assumes their hand is a random draw from those hidden cards. That
  ignores what their choices give away (holding up mana, not countering)
  and which cards they put on the bottom after a mulligan.
  """

  alias Doppelgang.Card

  @doc "Hidden cards of player `p`, as name => count, from their decklist."
  @spec unseen(map, non_neg_integer, [String.t()]) :: %{String.t() => non_neg_integer}
  def unseen(view, p, deck) do
    seen =
      view.players[p].graveyard ++
        Enum.filter(view.battlefield ++ view.stack, &(&1.owner == p))

    seen
    |> Enum.map(& &1.card.name)
    |> Enum.reduce(Enum.frequencies(deck), fn name, counts ->
      Map.update(counts, name, 0, &max(&1 - 1, 0))
    end)
    |> Map.reject(fn {_, n} -> n == 0 end)
  end

  @doc """
  The chance player `p` holds at least `at_least` cards that `match?` (a
  function of the `Doppelgang.Card`) in hand.
  """
  def chance_in_hand(view, p, deck, match?, at_least \\ 1) do
    {hidden, matching, hand} = counts(view, p, deck, match?)

    at_least..min(hand, matching)//1
    |> Enum.map(&hypergeometric(hidden, matching, hand, &1))
    |> Enum.sum()
  end

  @doc "How many cards that `match?` player `p` holds, on average."
  def expected_in_hand(view, p, deck, match?) do
    {hidden, matching, hand} = counts(view, p, deck, match?)
    if hidden == 0, do: 0.0, else: hand * matching / hidden
  end

  defp counts(view, p, deck, match?) do
    hidden = view.players[p].hand + view.players[p].library

    matching =
      for {name, n} <- unseen(view, p, deck),
          match?.(Card.get(name)),
          reduce: 0,
          do: (sum -> sum + n)

    {hidden, min(matching, hidden), view.players[p].hand}
  end

  @doc """
  How many lands player `p` is holding, as a probability distribution
  (`%{count => probability}`), read from the public log. It assumes they
  play a land whenever they can, and that each card they draw is a land
  with the chance their unseen cards give.

    * a draw adds a land with that chance;
    * playing a land means they held at least one, and now one fewer;
    * finishing their first main phase without playing one means they hold
      none;
    * discarding or bottoming takes away a land with the chance it was one;
    * a mulligan starts over.
  """
  def lands_in_hand(view, p, deck) do
    land_names =
      for name <- Enum.uniq(deck), Card.land?(Card.get(name)), into: MapSet.new(), do: name

    lands_in_deck = Enum.count(deck, &(&1 in land_names))

    start = %{
      dist: %{0 => 1.0},
      hand: 0,
      active: nil,
      played: false,
      lands_seen: 0,
      cards_seen: 0
    }

    view.events
    |> Enum.reverse()
    |> Enum.reduce(start, &track(&1, &2, p, land_names, lands_in_deck, length(deck)))
    |> Map.fetch!(:dist)
  end

  defp track({:turn, _, next}, t, p, _, _, _) do
    t = if t.active == p and not t.played, do: %{t | dist: %{0 => 1.0}}, else: t
    %{t | active: next, played: false}
  end

  defp track({:step, step}, t, p, _, _, _)
       when step in [:beginning_of_combat, :main2, :end] do
    if t.active == p and not t.played, do: %{t | dist: %{0 => 1.0}}, else: t
  end

  defp track({:mulligan, p}, t, p, _, _, _), do: %{t | dist: %{0 => 1.0}, hand: 0}

  defp track({:draw, p}, t, p, _, lands_in_deck, deck_size) do
    expected = Enum.sum(for {k, w} <- t.dist, do: k * w)
    library = deck_size - t.cards_seen - t.hand

    chance =
      if library > 0, do: max(lands_in_deck - t.lands_seen - expected, 0) / library, else: 0.0

    dist = shift(t.dist, fn k, w -> [{k + 1, w * chance}, {k, w * (1 - chance)}] end)
    %{t | dist: dist, hand: t.hand + 1}
  end

  defp track({:play_land, p, _, _}, t, p, _, _, _) do
    dist = t.dist |> Map.delete(0) |> shift(fn k, w -> [{k - 1, w}] end)
    dist = if dist == %{}, do: %{0 => 1.0}, else: dist

    %{
      t
      | dist: dist,
        hand: t.hand - 1,
        played: true,
        lands_seen: t.lands_seen + 1,
        cards_seen: t.cards_seen + 1
    }
  end

  defp track({:discard, p, name}, t, p, land_names, _, _) do
    t = %{t | hand: t.hand - 1, cards_seen: t.cards_seen + 1}

    if name in land_names do
      dist = t.dist |> Map.delete(0) |> shift(fn k, w -> [{k - 1, w}] end)
      %{t | dist: if(dist == %{}, do: %{0 => 1.0}, else: dist), lands_seen: t.lands_seen + 1}
    else
      t
    end
  end

  # A card put on the bottom is a land with the chance a random card of the hand is.
  defp track({:bottom, p}, t, p, _, _, _) do
    h = t.hand
    dist = shift(t.dist, fn k, w -> [{k - 1, w * k / h}, {k, w * (h - k) / h}] end)
    %{t | dist: dist, hand: h - 1}
  end

  defp track({:cast, p, _, _}, t, p, _, _, _),
    do: %{t | hand: t.hand - 1, cards_seen: t.cards_seen + 1}

  defp track(_event, t, _, _, _, _), do: t

  # Moves probability mass and renormalises.
  defp shift(dist, fun) do
    moved =
      Enum.reduce(dist, %{}, fn {k, w}, acc ->
        Enum.reduce(fun.(k, w), acc, fn {k, w}, acc -> Map.update(acc, k, w, &(&1 + w)) end)
      end)
      |> Map.reject(fn {_, w} -> w <= 0 end)

    total = Enum.sum(Map.values(moved))
    if total > 0, do: Map.new(moved, fn {k, w} -> {k, w / total} end), else: %{0 => 1.0}
  end

  @doc "P(exactly k of the `matching` cards among `drawn` from `total`)."
  def hypergeometric(total, matching, drawn, k) do
    if k > matching or drawn - k > total - matching,
      do: 0.0,
      else: binomial(matching, k) * binomial(total - matching, drawn - k) / binomial(total, drawn)
  end

  defp binomial(n, k) when k < 0 or k > n, do: 0.0

  defp binomial(n, k),
    do: Enum.reduce(1..min(k, n - k)//1, 1.0, fn i, acc -> acc * (n - min(k, n - k) + i) / i end)
end
