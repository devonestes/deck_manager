defmodule Doppelgang.Target do
  @moduledoc """
  Target requirements (115): what a spell or ability may target, checked
  as it's cast or put on the stack (601.2c, 603.3d) and again as it
  resolves (608.2b). The functions take the game state or a player's view
  (`Doppelgang.View`), so agents can ask what's legal the way the rules do.

  Requirements:

    * `:any`: a creature or a player (115.4; there are no planeswalkers or
      battles yet)
    * `:creature`, `{:creature, filters}`: a creature on the battlefield,
      with every filter below holding
    * `:tapped_creature`: `{:creature, [:tapped]}`
    * `:player`, `:opponent`
    * `:spell`: a spell on the stack (113.7, 701.6: not an ability)
    * `:creature_card_in_your_graveyard`

  Filters on a creature, as printed on cards ("target nonblack creature"):

    * `{:not_colour, colour}`: "non[colour]" (105.2), such as `{:not_colour, :B}`
    * `{:not_type, type}`: "nonartifact"
    * `{:not_supertype, supertype}`: "nonlegendary"
    * `{:max_total_power_toughness, n}`: total power and toughness n or less
    * `{:controller, :you}` or `{:controller, :opponent}`: "you control" or
      "an opponent controls", from the point of view of the spell's or
      ability's controller (109.5)
    * `:another`: not the ability's own source ("another target creature")
    * `:attacking_or_blocking`
    * `:tapped`

  702.11b: a creature with hexproof can't be the target of spells or
  abilities its controller's opponents control.
  """

  alias Doppelgang.{Card, Characteristics}

  @doc """
  What `caster` could choose for `requirement`. `casting` is the id of the
  spell or ability on the stack the target is for, if it's there yet: 115.5,
  a spell can't target itself, and `:another` means not the ability's source.
  """
  def candidates(game, :any, caster, casting),
    do: for(p <- game.order, do: {:player, p}) ++ candidates(game, :creature, caster, casting)

  def candidates(game, :player, _caster, _casting), do: for(p <- game.order, do: {:player, p})

  def candidates(game, :opponent, caster, _casting),
    do: for(p <- game.order, p != caster, do: {:player, p})

  # 113.7, 701.6: abilities on the stack aren't spells.
  def candidates(game, :spell, _caster, casting),
    do:
      for(spell <- game.stack, spell.id != casting, spell.ability == nil, do: {:spell, spell.id})

  def candidates(game, :creature_card_in_your_graveyard, caster, _casting) do
    for o <- game.players[caster].graveyard, Card.creature?(o.card), do: {:card, o.id}
  end

  def candidates(game, requirement, caster, casting) do
    source = source(game, casting)

    for o <- game.battlefield,
        creature?(game, o, requirement, caster, source),
        do: {:permanent, o.id}
  end

  @doc """
  Whether `object` is a creature `caster` could target with this
  requirement, for a spell or ability whose source is `source` (an id or nil).
  """
  def creature?(game, object, requirement, caster, source) do
    filters =
      case requirement do
        r when r in [:any, :creature] -> []
        :tapped_creature -> [:tapped]
        {:creature, filters} -> filters
      end

    Card.creature?(object.card) and targetable?(game, object, caster) and
      Enum.all?(filters, &holds?(game, object, &1, caster, source))
  end

  @doc """
  608.2b: whether a target chosen for `requirement` is still legal as the
  spell or ability (`object`, on the stack) resolves. A player who has left
  the game, a spell no longer on the stack, a card no longer in the
  graveyard, or a permanent that left the battlefield (400.7: if it came
  back it's a new object) or no longer fits the requirement is illegal.
  """
  def legal?(game, object, requirement, target)

  def legal?(game, _object, _requirement, {:player, p}), do: p in game.order
  def legal?(game, _object, _requirement, {:spell, id}), do: Enum.any?(game.stack, &(&1.id == id))

  def legal?(game, object, _requirement, {:card, id}),
    do: Enum.any?(game.players[object.controller].graveyard, &(&1.id == id))

  def legal?(game, object, requirement, {:permanent, id}) do
    case Enum.find(game.battlefield, &(&1.id == id)) do
      nil -> false
      permanent -> creature?(game, permanent, requirement, object.controller, source(object))
    end
  end

  @doc "702.11b: hexproof stops opponents' spells and abilities from targeting it."
  def targetable?(game, object, by),
    do: object.controller == by or not Characteristics.has?(game, object, :hexproof)

  @doc """
  The requirement for a stack object's `index`th target: from the spell's
  card, or for an ability, the requirements it was put on the stack with.
  """
  def requirement(%{ability: %{targets: targets}}, index), do: Enum.at(targets, index)
  def requirement(%{ability: nil, card: card}, index), do: Enum.at(Card.targets(card), index)

  defp holds?(_game, o, {:not_colour, colour}, _caster, _source),
    do: colour not in Card.colours(o.card)

  defp holds?(_game, o, {:not_type, type}, _caster, _source), do: type not in o.card.types

  defp holds?(_game, o, {:not_supertype, supertype}, _caster, _source),
    do: supertype not in o.card.supertypes

  defp holds?(game, o, {:max_total_power_toughness, n}, _caster, _source),
    do: Characteristics.power(game, o) + Characteristics.toughness(game, o) <= n

  defp holds?(_game, o, {:controller, :you}, caster, _source), do: o.controller == caster
  defp holds?(_game, o, {:controller, :opponent}, caster, _source), do: o.controller != caster
  defp holds?(_game, o, :another, _caster, source), do: o.id != source
  defp holds?(_game, o, :tapped, _caster, _source), do: o.tapped

  defp holds?(game, o, :attacking_or_blocking, _caster, _source),
    do: o.id in game.attackers or Enum.any?(game.blocks, fn {b, _} -> b == o.id end)

  # The permanent an ability on the stack comes from ("another" means not this one).
  defp source(%{ability: %{source: source}}), do: source
  defp source(_object), do: nil

  defp source(_game, nil), do: nil
  defp source(game, id), do: game.stack |> Enum.find(&(&1.id == id)) |> source()
end
