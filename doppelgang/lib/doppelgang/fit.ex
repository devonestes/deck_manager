defmodule Doppelgang.Fit do
  @moduledoc """
  How much of a card's rating a deck can use. A card's rating (`Doppelgang.Rating`, the card
  network) counts everything on it; a deck only gets the part it can pay for and that serves its
  plan:

    * activated abilities whose costs need a colour the deck can't make are worth nothing, so a
      colourless creature whose abilities all cost {U} is just its body in a red-black deck;
    * a creature that can't attack (defender) is a poor fit for a deck that wants to, and a little
      worse than the same body everywhere else.

  Both are factors below 1 on the rating, never a ban: a defender with a real ability still gets
  played when the alternatives are worse.
  """

  alias Doppelgang.{Card, Cube}

  @colours [:W, :U, :B, :R, :G]
  # What a defender keeps of its rating in an ordinary deck, and in one built to attack.
  @defender 0.8
  @defender_aggro 0.45

  @doc """
  The fraction (0.0-1.0) of `card`'s rating a deck of `colours` can use. `aggro?` is whether the
  deck wants to attack (`aggro?/1`).
  """
  def factor(%Card{} = card, colours, aggro? \\ false) do
    if Cube.land?(card),
      do: 1.0,
      else: abilities_factor(card, colours) * body_factor(card, colours, aggro?)
  end

  @doc "`values` (`%{name => rating}`) of `cards` as a deck of `colours` can use them."
  def adjust(values, cards, colours, aggro? \\ false) do
    Enum.reduce(cards, values, fn card, acc ->
      case Map.fetch(acc, card.name) do
        {:ok, v} -> Map.put(acc, card.name, v * factor(card, colours, aggro?))
        :error -> acc
      end
    end)
  end

  @doc """
  Whether `spells` (the best cards of a deck) are an attacking deck: their creatures cost
  little on average and few of them can't attack.
  """
  def aggro?(spells) do
    creatures = Enum.filter(spells, &Cube.creature?/1)
    {defenders, attackers} = Enum.split_with(creatures, &defender?/1)

    length(attackers) >= 6 and length(defenders) <= 2 and
      Enum.sum(Enum.map(attackers, &Card.mana_value/1)) / length(attackers) <= 3.0
  end

  defp defender?(card), do: :defender in card.keywords

  # Each activated ability the deck can't pay for takes a share of the card; the body and
  # the other abilities are what's left.
  defp abilities_factor(card, colours) do
    abilities = Card.abilities(card)
    {activated, rest} = Enum.split_with(abilities, &(&1.kind == :activated))
    {usable, unusable} = Enum.split_with(activated, &payable?(&1, colours))

    kept = 1 + length(usable) + length(rest)
    kept / (kept + length(unusable))
  end

  defp payable?(%{cost: cost}, colours) do
    for({:mana, symbols} <- cost, symbol <- symbols, do: symbol)
    |> Enum.all?(fn
      symbol when symbol in @colours -> symbol in colours
      {:hybrid, a, b} -> a in colours or b in colours
      _ -> true
    end)
  end

  defp payable?(_ability, _colours), do: true

  defp body_factor(card, colours, aggro?) do
    cond do
      not defender?(card) -> 1.0
      unlocks_attacking?(card, colours) -> 1.0
      aggro? -> @defender_aggro
      true -> @defender
    end
  end

  defp unlocks_attacking?(card, colours) do
    for %{kind: :activated, effects: effects} = ability <- Card.abilities(card),
        payable?(ability, colours),
        {:become, %{loses_keywords: lost}, _} <- effects,
        :defender in lost,
        reduce: false,
        do: (_ -> true)
  end
end
