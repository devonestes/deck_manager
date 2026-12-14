defmodule Doppelgang.Characteristics do
  @moduledoc """
  An object's characteristics as the game sees them now (109.3): its
  power, toughness and keyword abilities. Every rule that asks "how big
  is this creature?" or "does it have flying?" asks here rather than
  reading the printed card, so effects that change them apply everywhere.

  Each function takes the game state or a player's view, since both hold
  the battlefield and the effects that apply to it.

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
  """

  alias Doppelgang.Object

  @doc "Power (208.3)."
  def power(_game, %Object{card: card}), do: card.power

  @doc "Toughness (208.3)."
  def toughness(_game, %Object{card: card}), do: card.toughness

  @doc "The keyword abilities the object has."
  def keywords(_game, %Object{card: card}), do: card.keywords

  def has?(game, %Object{} = object, keyword), do: keyword in keywords(game, object)
end
