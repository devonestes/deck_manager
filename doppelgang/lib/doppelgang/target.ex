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
    * `{:permanent, filters}`: a permanent, with every filter holding; most
      say which types (`{:types, [:artifact, :enchantment]}`)
    * `:player`, `:opponent`
    * `:spell`: a spell on the stack (113.7, 701.6: not an ability);
      `{:spell, filters}`, with `{:types, types}` (one of those card types)
      or `{:not_type, type}` ("noncreature spell")
    * `:spell_or_ability`: a spell or an ability on the stack, `{:spell, id}` too
    * `:creature_card_in_your_graveyard`, `{:card_in_your_graveyard, types}`,
      `{:card_in_your_graveyard, types, filters}` (filters as for a permanent
      that make sense for a card, such as `{:max_mana_value, 3}`), and
      `{:card_in_a_graveyard, types}`: a card in any player's graveyard (types
      `:any` for any card); `types` may include `:permanent` (a permanent card,
      110.4)
    * `{:up_to, requirement}`: "up to one target ..." (601.2c): the
      caster may choose no target for it; it's then nil

  Filters on a permanent, as printed on cards ("target nonblack creature"):

    * `{:types, types}`: it has one of these card types
    * `{:types_or_token, types}`: it has one of these card types or is a token
    * `{:colours, colours}`: it's one of these colours ("blue or black")

    * `{:not_colour, colour}`: "non[colour]" (105.2), such as `{:not_colour, :B}`
    * `{:not_type, type}`: "nonartifact"
    * `{:not_supertype, supertype}`: "nonlegendary"
    * `{:max_total_power_toughness, n}`: total power and toughness n or less
    * `{:controller, :you}` or `{:controller, :opponent}`: "you control" or
      "an opponent controls", from the point of view of the spell's or
      ability's controller (109.5)
    * `:another`: not the ability's own source ("another target creature")
    * `:attacking_or_blocking`, `:attacking`, `:blocking`
    * `:tapped`, `:untapped`
    * `{:max_power, n}`, `{:max_mana_value, n}`: "with power n or less";
      `{:mana_value, n}`: "with mana value X", `n` being `:x` until X is chosen
    * `{:without, keyword}`: "without flying"
    * `{:subtype, subtype}`: "target Forest" is `{:subtype, :forest}`
    * `:modified`: with counters on it, equipped or enchanted by an Aura its
      controller controls (700.9)

  702.11b: a creature with hexproof can't be the target of spells or
  abilities its controller's opponents control.
  """

  alias Doppelgang.{Card, Characteristics}

  @doc """
  What `caster` could choose for `requirement`. `casting` is the id of the
  spell or ability on the stack the target is for, if it's there yet: 115.5,
  a spell can't target itself, and `:another` means not the ability's source.
  """
  # "Any number of targets" (601.2d): each is chosen as for the requirement.
  def candidates(game, {:any_number, requirement, _n}, caster, casting),
    do: candidates(game, requirement, caster, casting)

  def candidates(game, :any, caster, casting),
    do: for(p <- game.order, do: {:player, p}) ++ candidates(game, :creature, caster, casting)

  def candidates(game, :player, _caster, _casting), do: for(p <- game.order, do: {:player, p})

  def candidates(game, :opponent, caster, _casting),
    do: for(p <- game.order, p != caster, do: {:player, p})

  # "Target spell or ability": anything on the stack but itself (mana abilities never are).
  def candidates(game, :spell_or_ability, _caster, casting),
    do: for(o <- game.stack, o.id != casting, do: {:spell, o.id})

  # 113.7, 701.6: abilities on the stack aren't spells.
  def candidates(game, :spell, caster, casting),
    do: candidates(game, {:spell, []}, caster, casting)

  def candidates(game, {:spell, filters}, _caster, casting) do
    for spell <- game.stack,
        spell.id != casting,
        spell.ability == nil,
        Enum.all?(filters, fn
          {:types, types} -> Enum.any?(types, &(&1 in spell.card.types))
          {:not_type, type} -> type not in spell.card.types
        end),
        do: {:spell, spell.id}
  end

  def candidates(game, :creature_card_in_your_graveyard, caster, casting),
    do: candidates(game, {:card_in_your_graveyard, [:creature]}, caster, casting)

  def candidates(game, {:card_in_your_graveyard, types}, caster, casting),
    do: candidates(game, {:card_in_your_graveyard, types, []}, caster, casting)

  def candidates(game, {:card_in_your_graveyard, types, filters}, caster, _casting) do
    for o <- game.players[caster].graveyard,
        card_type?(o.card, types),
        Enum.all?(filters, &card_holds?(o.card, &1)),
        do: {:card, o.id}
  end

  def candidates(game, {:card_in_a_graveyard, types}, _caster, _casting) do
    for p <- game.order,
        o <- game.players[p].graveyard,
        card_type?(o.card, types),
        do: {:card, o.id}
  end

  def candidates(game, {:up_to, requirement}, caster, casting),
    do: candidates(game, requirement, caster, casting)

  def candidates(game, requirement, caster, casting) do
    source = source(game, casting)

    for o <- game.battlefield,
        permanent?(game, o, requirement, caster, source),
        do: {:permanent, o.id}
  end

  @doc """
  Whether `object` is a permanent `caster` could target with this
  requirement, for a spell or ability whose source is `source` (an id or nil).
  """
  def permanent?(game, object, {:up_to, requirement}, caster, source),
    do: permanent?(game, object, requirement, caster, source)

  def permanent?(game, object, requirement, caster, source),
    do: targetable?(game, object, caster) and matches?(game, object, requirement, caster, source)

  @doc """
  Whether a permanent fits a requirement, targeted or not ("the number of
  Goblins on the battlefield"), from `controller`'s point of view.
  """
  def matches?(game, object, requirement, controller, source \\ nil)

  # Each of several targets ("X target ...", "any number of targets", "up to one target")
  # has the one requirement.
  def matches?(game, object, {kind, requirement}, controller, source)
      when kind in [:x_times, :divided, :up_to],
      do: matches?(game, object, requirement, controller, source)

  def matches?(game, object, {:any_number, requirement, _n}, controller, source),
    do: matches?(game, object, requirement, controller, source)

  def matches?(game, object, requirement, controller, source) do
    filters =
      case requirement do
        r when r in [:any, :creature] -> [{:types, [:creature]}]
        {:creature, filters} -> [{:types, [:creature]} | filters]
        {:permanent, filters} -> filters
        # Players, spells, cards in graveyards: no permanent.
        _ -> nil
      end

    filters != nil and Enum.all?(filters, &holds?(game, object, &1, controller, source))
  end

  @doc "Whether a requirement is for an optional target (\"up to one target ...\")."
  def optional?({:up_to, _}), do: true
  def optional?(_requirement), do: false

  # 110.4: a permanent card is an artifact, creature, enchantment, land (or planeswalker,
  # battle) card.
  defp card_type?(_card, :any), do: true

  defp card_type?(card, types),
    do: Enum.any?(types, &(&1 in card.types or (&1 == :permanent and Card.permanent?(card))))

  defp card_holds?(card, {:max_mana_value, n}), do: Card.mana_value(card) <= n

  @doc "Whether `object` is a creature `caster` could target this way (see `permanent?/5`)."
  def creature?(game, object, requirement, caster, source),
    do: Card.creature?(object.card) and permanent?(game, object, requirement, caster, source)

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

  def legal?(game, _object, _requirement, {:card, id}),
    do: Enum.any?(game.order, fn p -> Enum.any?(game.players[p].graveyard, &(&1.id == id)) end)

  def legal?(game, object, requirement, {:permanent, id}) do
    case Enum.find(game.battlefield, &(&1.id == id)) do
      nil -> false
      permanent -> permanent?(game, permanent, requirement, object.controller, source(object))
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

  # "X target creature cards", damage divided among any number of targets: every target
  # has the one requirement.
  def requirement(%{ability: nil, card: card} = spell, index) do
    case Card.targets(card) do
      [{kind, r}] when kind in [:x_times, :divided] -> r
      targets -> targets |> Enum.at(index) |> with_x(spell.x || 0)
    end
  end

  @doc "A requirement with X (`{:mana_value, :x}`, \"with mana value X\") as `n`."
  def with_x({kind, filters}, n)
      when kind in [:permanent, :creature, :spell] and is_list(filters),
      do: {kind, Enum.map(filters, &if(&1 == {:mana_value, :x}, do: {:mana_value, n}, else: &1))}

  def with_x(requirement, _n), do: requirement

  defp holds?(_game, o, {:colours, colours}, _caster, _source),
    do: Enum.any?(Card.colours(o.card), &(&1 in colours))

  defp holds?(_game, o, {:types, types}, _caster, _source),
    do: Enum.any?(types, &(&1 in o.card.types))

  # "An artifact, enchantment, or token" (702.166a).
  defp holds?(_game, o, {:types_or_token, types}, _caster, _source),
    do: o.token or Enum.any?(types, &(&1 in o.card.types))

  defp holds?(_game, o, {:subtype, subtype}, _caster, _source), do: subtype in o.card.subtypes

  defp holds?(game, o, {:max_power, n}, _caster, _source),
    do: Card.creature?(o.card) and Characteristics.power(game, o) <= n

  defp holds?(_game, o, {:max_mana_value, n}, _caster, _source),
    do: Card.mana_value(o.card) <= n

  # Before X is chosen, any mana value might do.
  defp holds?(_game, _o, {:mana_value, :x}, _caster, _source), do: true
  defp holds?(_game, o, {:mana_value, n}, _caster, _source), do: Card.mana_value(o.card) == n

  defp holds?(game, o, {:without, keyword}, _caster, _source),
    do: not Characteristics.has?(game, o, keyword)

  defp holds?(_game, o, :untapped, _caster, _source), do: not o.tapped

  # 700.9: modified, with a counter on it, equipped, or enchanted by an Aura its controller
  # controls.
  defp holds?(game, o, :modified, _caster, _source) do
    Enum.any?(o.counters, fn {_, n} -> n > 0 end) or
      Enum.any?(game.battlefield, fn a ->
        a.attached_to == o.id and
          (:equipment in a.card.subtypes or
             (:aura in a.card.subtypes and a.controller == o.controller))
      end)
  end

  defp holds?(game, o, :attacking, _caster, _source), do: o.id in game.attackers

  defp holds?(game, o, :blocking, _caster, _source),
    do: Enum.any?(game.blocks, fn {b, _} -> b == o.id end)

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
