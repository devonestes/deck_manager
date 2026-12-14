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
