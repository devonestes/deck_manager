defmodule Doppelgang.Characteristics do
  @moduledoc """
  An object's characteristics as the game sees them now (109.3): its
  power, toughness and keyword abilities. Every rule that asks "how big
  is this creature?" or "does it have flying?" asks here rather than
  reading the printed card, so effects that change them apply everywhere.

  Each function takes the game state or a player's view, since both hold
  the battlefield and the effects that apply to it.

  Layers (613), as far as the engine needs them: keyword abilities granted
  by effects are added in layer 6; power and toughness start from the
  printed values (7a, 7b have nothing yet), then +1/+1 counters and
  effects that modify them apply in layer 7c (613.4c), in timestamp order,
  though with only additions the order doesn't change the result.

  Keyword abilities (702) and where the engine applies them:

    * `:flying` (702.9) and `:reach` (702.17): a creature with flying can
      only be blocked by creatures with flying or reach (`Doppelgang.Combat`)
    * `:menace` (702.110): can't be blocked except by two or more creatures
    * `:defender` (702.3): can't attack
    * `:vigilance` (702.20): attacking doesn't cause it to tap
    * `:haste` (702.10): can attack and use {T} abilities while summoning sick
    * `:first_strike` (702.7) and `:double_strike` (702.4): deal combat
      damage in an extra, earlier combat damage step (510.4)
    * `:trample` (702.19): excess combat damage can go to the player
    * `:deathtouch` (702.2): any damage it deals to a creature is lethal
      (704.5h, `Doppelgang.Damage`)
    * `:lifelink` (702.15): damage it deals also gains its controller life
    * `:indestructible` (702.12): isn't destroyed by lethal damage,
      deathtouch or destroy effects
    * `:hexproof` (702.11): can't be the target of spells or abilities its
      controller's opponents control (`Doppelgang.Casting`)
    * `:flash` (702.8): may be cast any time its controller could cast an
      instant
    * `:delve` (702.66): cards exiled from its caster's graveyard pay for
      generic mana (`Doppelgang.Casting`)

  Restrictions from Auras and Equipment are kept with the keywords:
  `:cant_attack`, `:cant_block` (`Doppelgang.Combat`), `:cant_activate`
  and `:cant_activate_nonmana` (`Doppelgang.Activation`, `Doppelgang.Mana`).
  """

  alias Doppelgang.Object

  @doc "Power (208.3)."
  def power(game, %Object{card: card} = o),
    do: card.power + Map.get(o.counters, :p1p1, 0) + modify(game, o, :power)

  @doc "Toughness (208.3)."
  def toughness(game, %Object{card: card} = o),
    do:
      card.toughness + Map.get(o.counters, :p1p1, 0) - Map.get(o.counters, :m0m1, 0) +
        modify(game, o, :toughness)

  # 122.1b: a keyword counter gives the permanent that keyword.
  @keyword_counters [
    :flying,
    :first_strike,
    :double_strike,
    :deathtouch,
    :haste,
    :hexproof,
    :indestructible,
    :lifelink,
    :menace,
    :reach,
    :trample,
    :vigilance
  ]

  @doc "The keyword abilities the object has: printed ones and any granted (layer 6)."
  def keywords(game, %Object{card: card} = o) do
    # 702.84a: an unearthed permanent has haste; 702.152a: so does a blitzed one.
    own =
      if o.unearthed or o.cast_with == :blitz, do: [:haste | card.keywords], else: card.keywords

    own =
      if o.counters == %{},
        do: own,
        else: Enum.uniq(own ++ for({k, n} <- o.counters, n > 0, k in @keyword_counters, do: k))

    case effects_on(game, o) do
      [] -> own
      effects -> Enum.uniq(own ++ Enum.flat_map(effects, & &1.keywords))
    end
  end

  defp modify(game, o, key) do
    for effect <- effects_on(game, o), reduce: 0, do: (sum -> sum + Map.fetch!(effect, key))
  end

  # Effects until end of turn, and the static abilities of Auras and Equipment attached to
  # it (604.2).
  defp effects_on(%{effects: effects, battlefield: battlefield}, o) do
    attached =
      for a <- battlefield, a.attached_to == o.id, a.card.static != nil, do: a.card.static

    case effects do
      [] -> attached
      _ -> for(e <- effects, e.object == o.id, do: e) ++ attached
    end
  end

  def has?(game, %Object{} = object, keyword), do: keyword in keywords(game, object)
end
