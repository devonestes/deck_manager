defmodule Doppelgang.Worth do
  @moduledoc """
  What each card is worth in the deck it is in, by that deck's own card values (`Doppelgang.DeckNets`), for whatever
  judges a hand, a deck, a position or a play. There is no general rating of a card: the same card can be the best of
  one deck and a poor one in another.

  A game carries both decks' (`put/2`, `state.worths`), as decklists are open: what a card of the opponent's is worth
  is what it is worth in their deck. A card its deck has no value for is worth the deck's average, and a deck without
  values of its own tells nothing: every card in it is average.
  """

  alias Doppelgang.DeckNets

  @doc "`state` with what the cards of each player's deck are worth in it; `options` are the players' agent options by player, `deck:` included."
  def put(state, options) do
    # The environment is that of the network that judges positions (`Doppelgang.Value.widen/2`).
    environment =
      Enum.find_value(options, fn {_, opts} ->
        opts[:environment] ||
          with(%{archetype: set} <- opts[:consider_model], do: set, else: (_ -> nil))
      end)

    worths =
      Map.new(options, fn {p, opts} -> {p, with_deck(table(ratings(opts)), opts[:deck])} end)

    %{state | environment: environment, worths: worths}
  end

  # The decklist goes along: decklists are open.
  defp with_deck(nil, deck), do: if(deck, do: %{ratings: %{}, mean: 1.4, deck: deck})
  defp with_deck(table, deck), do: Map.put(table, :deck, deck)

  @doc "The deck's own ratings (`%{name => rating}`) agent options come with, or nil."
  def ratings(opts) do
    cond do
      ratings = opts[:card_worth] ->
        ratings

      # A player without a type of its own still has a deck of one (`worth_nets:`).
      opts[:worth_nets] && opts[:deck] ->
        case DeckNets.route(opts[:worth_nets], opts[:deck]) do
          {id, _} -> DeckNets.get(opts[:worth_nets]).entries[id][:ratings]
          nil -> nil
        end

      opts[:deck_nets] && opts[:deck] ->
        DeckNets.play_options(opts[:deck_nets], opts[:deck])[:card_worth]

      true ->
        nil
    end
  end

  @doc """
  Agent options for a game with `deck`: what its cards are worth found now, so that the networks of every type
  (`worth_nets:`) stay out of the game's own process, which would copy them all.
  """
  def settle(opts, deck) do
    case Keyword.pop(opts, :worth_nets) do
      {nil, opts} ->
        opts

      {_, own} ->
        if own[:card_worth],
          do: own,
          else: Keyword.put(own, :card_worth, ratings([deck: deck] ++ opts))
    end
  end

  @doc "`%{ratings:, mean:}` of a deck's ratings; nil without any."
  def table(ratings) when ratings in [nil, %{}], do: nil
  def table(ratings), do: %{ratings: ratings, mean: mean(Map.values(ratings))}

  @doc "What the card named `name` is worth to player `p`'s deck beyond its average card."
  def of(%{worths: worths}, p, name), do: over(worths[p], name)

  @doc "As `of/3`, for a `table/1`."
  def over(nil, _name), do: 0.0
  def over(%{ratings: ratings, mean: mean}, name), do: Map.get(ratings, name, mean) - mean

  defp mean(xs), do: Enum.sum(xs) / length(xs)
end
