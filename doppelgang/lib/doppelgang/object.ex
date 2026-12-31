defmodule Doppelgang.Object do
  @moduledoc """
  A card in a zone. Rule 400.7: a card that changes zones becomes a new
  object, so it gets a new id each time it moves. `targets` is set while the
  object is a spell on the stack (601.2c). On the battlefield, `damage` is
  the damage marked on it (120.3e), `deathtouched` says some of that came
  from a source with deathtouch (702.2b), and `summoning_sick` says its
  controller hasn't controlled it continuously since their most recent turn
  began (302.6). `counters` counts counters on it by kind, such as
  `%{p1p1: 2}` (122), and `counters_at` when each kind was last put on
  after it entered (a timestamp, `Doppelgang.State.timestamp/1`; for a
  keyword counter's ability, 613.7). `token` marks a token (111): it ceases to exist once
  it leaves the battlefield (704.5d). `unearthed` says it was returned by unearth
  (702.84a): it has haste, and is exiled if it would leave the battlefield.
  `kicked` says it was cast with its kicker (702.33d; a
  permanent spell keeps it on the battlefield); `cast` that a permanent was a spell
  that resolved ("if you cast it"; a copy of a spell wasn't cast, 707.10). `skip_untap` says it doesn't untap during its
  controller's next untap step. `modes` are the modes chosen for a
  modal spell (700.2a); a target of a mode not chosen is nil, as is an "up to"
  target left out (601.2c). `sacrifice_at` is `:end` or `:end_of_combat` when a delayed
  triggered ability will sacrifice it at the beginning of the next end step (mobilize) or at
  end of combat (decayed, 603.7). In exile, `return_at` is `{:end, player}` when a delayed
  triggered ability `player` controls returns it to the battlefield at the beginning of the
  next end step. `attached_to` is the id of the
  permanent an Aura or Equipment is attached to (301.5, 303.4), or `{:player, p}` for
  an Aura on a player; `attached_at` is when it became attached, if that wasn't as it entered
  (a timestamp, 613.7e).

  On the stack, `ability` marks a triggered ability rather than a spell
  (113.7): `%{source: id, effects: [...]}`, and `card` is its source's
  card. Abilities aren't spells or cards: nothing that counts cards or
  targets spells sees them. `flashback` marks a spell cast with flashback:
  it's exiled whenever it would leave the stack (702.34a).

  How a spell was cast (601.2): `cast_from` is the zone it was cast from
  (`:hand`, `:graveyard`, `:exile`), `cast_with` the alternative way or
  cost it was cast with, if any (`:flashback`, `:evoke`, `:escape`, ...;
  see `Doppelgang.Casting`), which a permanent spell keeps on the
  battlefield. `spent` counts the mana of each colour spent to cast it (601.2h; "if {W}{W}
  was spent to cast it"), which a permanent spell keeps too. `x` is the value chosen for X (107.3), for a spell or an
  activated ability; a permanent keeps it. `buyback` and `bargained` say
  those optional costs were paid (702.27, 702.166), `replicated` how many
  times replicate was (702.56). `copy` marks a copy of a
  spell (707.10): not a card, it ceases to exist when it leaves the stack.
  `chosen` is what was chosen for a cost such as Monstrous Emergence's
  ("choose a creature you control or reveal a creature card").
  `entered` is the turn a permanent entered the battlefield (as a new
  object, 400.7; a change of control doesn't change it), nil elsewhere.
  `protector` is the player who protects a battle (310.8): the opponent its controller
  chose as it entered (the engine's games have two players). Only that player's opponents
  attack it (508.1b).
  `echo` marks a permanent with echo whose echo cost is yet to be paid
  (702.30a).
  `division` is how a spell divides its damage among its targets, in
  order (601.2d).
  `target_reduced` is set once the reductions that depend on a spell's
  targets (`{:if_targets, requirement}`, `Doppelgang.Card`) are taken off
  its cost (601.2f, after the targets are chosen, 601.2c).
  `may_cast` is `{method, turn}` on a card in exile its owner may cast
  after that turn (a warped card, 702.185c: method `:from_exile`; a
  foretold one, `:foretold`), or play (`:may_play`: cast, or play as their
  land play) or cast (`:may_cast`) until the end of that turn ("exile the
  top card of your library; you may play it this turn"), for as long as
  it remains exiled (`:exiled`), or `{:lore, saga_id}`
  for during any turn a lore counter was put on that Saga. It ends as the
  card leaves exile (400.7). `cast_by` is the player the permission is
  for, when it isn't the card's owner (108.3: the card stays its owner's);
  `pay` how it's paid for when cast with that permission: `:mana_cost`,
  `:any_type` (mana of any type can be spent to cast it, 609.4b), `:any_colour` (mana can be
  spent as though it were of any colour), `:free`
  (without paying its mana cost), `:free_transformed` (so, as its back face, 712.14a),
  `{:then_exile, types, pay}` (that way, the spell exiled if it would be put into a graveyard,
  one of those types or `:any`) or `:life` (life equal to its mana value
  rather than its mana cost). `colour` is the colour chosen for a permanent
  as it entered ("As this enters, choose a color", 614.12). An Adventure
  card exiled as its Adventure resolved has `may_cast: {:on_adventure,
  turn}`: its owner may cast it (its creature) later (715.4). A card in a
  graveyard with `may_cast: {:adventure, turn}` may be cast as its
  Adventure until the end of that turn (715.3).

  `became` says it became a copy of something on the battlefield: it didn't enter as that, so
  nothing is chosen for it "as it enters" (614.12).

  Multi-face cards: an Adventure or Omen spell on the stack has its spell
  face as its `card` (715.3b), and a transformed permanent its back face
  (712.8e); a card that moves to another zone is its whole card again
  (`Doppelgang.Card.whole/1`). `prepared` marks a permanent that's
  prepared: while it is, its controller may cast a copy of its spell face.
  `saddled`: a Mount saddled this turn (702.171b). `copy_choice` is set on a
  permanent that just entered and may enter as a copy (707.9, `Card.enters_as_copy`)
  until its controller has chosen what it copies. `entered_moment` is the moment
  (`Doppelgang.State`) a card was put onto the battlefield: what enters at the same moment
  wasn't there yet for it to copy or enchant.

  A permanent represented by more than one card or token (a melded permanent, 712.4c; a
  merged one, 721.2) has them in `merged`, top first, each `%{card: card, token:
  boolean}` (its whole card); its `card` is its characteristics: the melded face, or the top
  component's card with every other component's abilities (721.2a). When it leaves the
  battlefield each card goes to the new zone as an object of its own (712.4c, 721.3).
  """

  defstruct [
    :id,
    :card,
    :owner,
    :controller,
    :protector,
    tapped: false,
    # (Of a card in exile: "each land played this way enters tapped".)
    played_tapped: false,
    targets: [],
    damage: 0,
    deathtouched: false,
    summoning_sick: false,
    # How often another player has gained control of it: "for as long as you control ~" ends
    # for good as someone else does (611.2b).
    control_changes: 0,
    counters: %{},
    counters_at: %{},
    token: false,
    ability: nil,
    flashback: false,
    attached_to: nil,
    attached_at: nil,
    class_level: 1,
    modes: nil,
    skip_untap: false,
    kicked: false,
    # How many Phyrexian mana symbols of its cost were paid for with life (702.150a).
    phyrexian_life: 0,
    # The colours of the mana 2 life was paid for as an additional cost of the spell ("you may
    # pay 2 life. Those spells cost {G} less to cast if you paid life this way"), once each.
    life_reduced: [],
    spent: %{},
    # How much of the mana spent to cast it creatures made.
    creature_mana: 0,
    cast: false,
    unearthed: false,
    x: nil,
    cast_from: nil,
    cast_with: nil,
    buyback: false,
    bargained: false,
    gifted: false,
    replicated: 0,
    copy: false,
    chosen: nil,
    # What a spell's text asks of the game "as you cast this spell" (`Card.as_cast`), each fact
    # with its answer once the spell was cast (601.2i). A copy of it wasn't cast.
    as_cast: %{},
    sacrificed_power: nil,
    sacrificed_mana_value: nil,
    sacrificed_subtypes: [],
    # 702.49c: what the creature returned for ninjutsu was attacking (`attack_targets`).
    returned_attacking: nil,
    # 701.31b.
    monstrous: false,
    # 702.112b.
    renowned: false,
    # 702.169b: a Case that's solved.
    solved: false,
    # 701.60: whether it's suspected.
    suspected: false,
    # Whether only its controller knows its `chosen_type`.
    secret: false,
    sacrifice_at: nil,
    return_at: nil,
    division: nil,
    target_reduced: false,
    may_cast: nil,
    cast_by: nil,
    pay: :mana_cost,
    # 614.1a: a spell that's exiled if it would be put into a graveyard ("if a spell cast this
    # way would be put into your graveyard, exile it instead").
    then_exile: false,
    # As a spell: the most its mana value may be, X counted, by the permission it's cast with
    # (601.3e).
    max_mana_value: nil,
    # 406.3: the players who may look at a card exiled face down; nil for one everybody sees.
    seers: nil,
    # "You may play one of those cards", "up to two of those cards": the cards of one such
    # permission share this, `{group, n}`, n being how many may still be played with it
    # (`State.permission_used/2`).
    one_of: nil,
    colour: nil,
    chosen_type: nil,
    # The permanent chosen as it entered (`Card.choose_permanent`): its id, `:none` if there was
    # none.
    chosen_permanent: nil,
    # What its controller has yet to choose for it to enter with (`Card.enters_choosing`).
    enters_choices: [],
    # Whether it has dealt combat damage since it entered (400.7).
    dealt_combat_damage: false,
    dealt_damage: false,
    pay_life_or_tap: nil,
    # What it enters for (`Card.enters_unless`), until its controller has paid it or not.
    enters_for: nil,
    prepared: false,
    # 702.95: the id of the creature it's paired with (soulbond).
    paired_with: nil,
    # A card in exile that has gained suspend (702.62).
    suspended: false,
    # The activated abilities a card in exile was given for as long as it stays there.
    exile_abilities: [],
    # The turn a card in hand was drawn on.
    drawn: nil,
    # How much of the mana spent to cast it Treasures made.
    treasure_mana: 0,
    # Mana spent to cast it whose source some card asks about: `{source id, its subtypes}` each.
    mana_from: [],
    # `{turn, used}`: what its permission to cast a spell from the graveyard
    # (`Card.graveyard_casting`) was used for on that turn.
    permission_used: nil,
    echo: false,
    entered: nil,
    moved: nil,
    moved_from: nil,
    saddled: false,
    copy_choice: nil,
    entered_moment: nil,
    # 303.4f: an Aura that entered without being cast, whose controller has yet to choose what it
    # enchants.
    choose_host: false,
    # What put it onto the battlefield: the spell, or the source of the ability, that did.
    put_by: nil,
    paid: %{},
    # 702.66a: the types of each card exiled from the graveyard to pay for it (delve).
    delved: [],
    # 702.47: the ids of the cards spliced onto it as it was cast.
    spliced: [],
    copy_until: nil,
    became: false,
    # The card it was before a copy effect with a duration, which it is again when that ends.
    copied_over: nil,
    merged: nil
  ]

  @type t :: %__MODULE__{}

  @doc """
  The permanent once `p` has gained control of it: summoning sick (302.6), and its echo due
  (702.30a, "if this came under your control since the beginning of your last upkeep").
  """
  def controlled_by(%__MODULE__{} = o, p) do
    %{
      o
      | controller: p,
        summoning_sick: true,
        echo: o.card.echo != nil,
        control_changes: o.control_changes + 1
    }
  end

  @doc """
  The names of the cards an object is (not a token's, 111.1): a melded or merged
  permanent's cards, or a face's whole card; for a permanent that has become a copy of
  something else (707.2), the card it really is.
  """
  def card_names(%__MODULE__{merged: [_ | _] = merged}),
    do: for(%{token: false, card: card} <- merged, do: card_name(card))

  def card_names(%__MODULE__{token: true}), do: []
  def card_names(%__MODULE__{card: card}), do: [card_name(card)]

  # The card it really is: under any copy effect, and the whole card of a face.
  defp card_name(card) do
    card = card.original || card
    card.whole || card.name
  end

  @doc """
  What a stack object does when it resolves: an ability's or a spell's
  effects; for a modal spell, those of the modes chosen, in printed order
  (700.2).
  """
  def effects(%__MODULE__{ability: %{effects: effects}}), do: effects

  def effects(%__MODULE__{modes: modes, card: %{spell: %{modes: all}}}) when modes != nil,
    do: Enum.flat_map(modes, &Enum.at(all, &1).effects)

  def effects(%__MODULE__{card: %{spell: %{effects: effects}}}), do: effects
  def effects(%__MODULE__{}), do: []
end
