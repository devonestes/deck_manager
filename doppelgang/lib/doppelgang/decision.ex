defmodule Doppelgang.Decision do
  @moduledoc """
  A choice the game is waiting on: who makes it, what kind it is, and every
  legal option. Exactly one option must be passed back to `Doppelgang.act/2`.

  `by` is the player who makes it for `player`, whom they control (723.1), nil for one's own.

  `context` says what the choice is for, where that isn't in the player's
  view: while casting, `%{spell: spell_id, requirement: requirement}` for
  `:target` and `%{spell: spell_id, cost: cost_left}` for `:pay`.

  Kinds and their options:

    * `:play_or_draw` (103.1): `:play` or `:draw`
    * `:mulligan` (103.5): `:keep` or `:mulligan`
    * `:opening_hand` (103.6): `{:begin, card_id}` to begin the game with that card
      on the battlefield, or `:decline`
    * `:bottom` (103.5c, London mulligan): `{:bottom, card_id}`, one card at a time
    * `:priority` (117): `:pass`, `{:play_land, card_id}`, `{:cast, card_id}`,
      `{:flashback, card_id}` (from the graveyard), `{:cast_with, card_id,
      method}` (another way to cast it, `Doppelgang.Casting`: among them
      `:adventure` and `:omen` for a card's spell face, `:on_adventure` for
      the card in exile afterwards, and `:prepared` with a permanent's id for
      a copy of its spell), `{:activate, permanent_id,
      ability_index}`, `{:activate_in_hand, card_id, ability_index}`
      (cycling) or `{:activate_in_graveyard, card_id, ability_index}`;
      `{:play_land_back, card_id}` for a modal double-faced card's land face,
      `{:play_exiled_land, card_id}` for a land in exile its player may play,
      `{:play_library_land, card_id}` for the top card of their library,
      `{:play_graveyard_land, card_id}` for one in their graveyard, `{:unlock_door,
      permanent_id, half}` for a locked door of a Room (709.5e), `{:suspend, card_id}`
      for exiling a card with suspend from the hand for its suspend cost
    * `:target` (601.2c), while casting: `{:target, {:player, player}}`,
      `{:target, {:permanent, creature_id}}` or `{:target, {:spell, spell_id}}`;
      also new targets for a copy of a spell (707.10c), the first option
      keeping the old one
    * `:order_triggers` (603.3b): `{:trigger_first, index}`, which of the
      player's triggered abilities goes on the stack next (so resolves after
      the ones put on later); context `%{triggers: card_names}`
    * `:pay` (601.2g–h), while casting: `{:pay, colour}` from the pool, or
      `{:activate, permanent_id, ability_index}` to make mana
    * `:attack` (508.1): `{:attack, creature_id}` (attacking the defending
      player) or `{:attack, creature_id, planeswalker_id}` (506.3) one at a
      time, then `:done`; context `%{declared: ids}`
    * `:block` (509.1): `{:block, blocker_id, attacker_id}` one at a time, then
      `:done`; context `%{blocks: [{blocker_id, attacker_id}]}`
    * `:assign_damage` (510.1c): `{:assign, [{blocker_id, amount}]}`, dividing an
      attacker's damage among its blockers; context `%{attacker: id}`
    * `:choose_from_hand` (Duress, while it resolves): `{:choose, card_id}`;
      context `%{player: whose_hand, revealed: [objects], to: :discard | :exile}`
    * `:keep` (Cataclysmic Gearhulk, one of each type): `{:keep, permanent_id}`; of any number with
      a total power, also `:no_more`
    * `:discard` (514.1, hand size): `{:discard, card_id}`, one card at a time
    * `:search` (a search of the library resolving, or of several of a player's zones, `player`
      and `zones` in the context saying whose and where each card is): `{:search, card_id}` or `:fail_to_find`;
      context `%{found: [objects]}`, one of each matching card in the library (and `kept`, the
      ids chosen before, for a search for several that must be found)
    * `:pay_unless` ("counter target spell unless its controller pays"):
      `:decline`, or `{:pay, colour}` and `{:activate, permanent_id, index}`
      as for `:pay`; context `%{cost: cost_left}`. `:pay` likewise, without
      `:decline`, for a payment chosen as a spell or ability resolves
    * `:may` (an optional action as a spell or ability resolves, "you may
      ...", see `Doppelgang.Card`'s `{:may, who, action, if_done, if_not}`):
      `:yes` or `:no`, offered only if the action can be done; context
      `%{action: action, effects: action ++ if_done, otherwise: if_not, source: stack_id}`.
      Having said yes to sacrificing, the player chooses which (`:sacrifice`,
      context `%{requirement: r}`); to paying mana, pays it (`:pay`)
    * `:pay_times` ("you may pay {1}{U} any number of times", having said
      yes): `{:times, k}`, most first; context `%{cost: cost}`
    * `:choose_each` ("tap X untapped Myr you control", "sacrifice any number
      of other creatures", as it resolves): `{:choose, permanent_id}` one at a
      time, then `:done`; context `%{chosen: ids, requirement: r}`
    * `:choose_each` with `left` in its context, counters shared out ("distribute four +1/+1 counters among any number
      of creatures target player controls", as it resolves): `{:choose, permanent_id}` for each
      counter in turn, the same one as often as they like; context `%{left: n}`
      besides, how many are left
    * `:kicker` (a spell with kicker being cast, 702.33): `:kick` or
      `:no_kick`; offered only if it could pay both
    * `:buyback` (702.27): `:buyback` or `:no_buyback`; `:bargain`
      (702.166): `:bargain` or `:no_bargain`; `:gift` (702.174): `:gift` or
      `:no_gift`; `:replicate` (702.56):
      `{:replicate, times}`, most first; `:offspring` (702.175): `{:offspring,
      1}` (pay) or `{:offspring, 0}`; `:squad` (702.157): `{:squad, times}`,
      most first; `:sacrifice_copies` (601.2b): `{:sacrifice_copies, n}`, most first,
      sacrificing `n` creatures for `n` copies; `:waterbend`: `{:waterbend, k}`, k permanents
      tapped (most first) or `:no_waterbend`. Each offered only if it could pay.
    * `:change_counter` ("for each kind of counter on target permanent, put another counter of
      that kind on it or remove one from it", one kind at a time): `{:put_counter, kind}` or
      `{:remove_counters, kind}`; context `%{permanent: id}`
    * `:exert_attacker` (508.1g, "you may exert this creature as it attacks"): `:exert` or
      `:decline`; context `%{attacker: id, declared: ids}`
    * `:damage_one_of` ("to that player or a planeswalker that player controls"): `{:target,
      {:player, p}}` or `{:target, {:permanent, id}}`; context `%{damage: n}`
    * `:remove_a_counter` ("remove up to three counters from target creature", one at a time):
      `{:remove_counters, kind}`, or `:done`; context `%{permanent: id, left: n}`
    * `:choose_x` (107.3a, a spell or ability with X in its cost): `{:x, n}`,
      most first, each one it could pay for (and choose targets for)
    * `:target` for "any number of targets" (601.2c) also offers `:done`
      once one is chosen; `:divide` (601.2d, dividing damage among them):
      `{:divide, n}` for the next target in turn, at least 1 each; context
      `%{spell: id, target: target}`
    * `:remove_counters_cost` ("remove a counter from this creature"):
      `{:remove_counters, kind}`; context `%{spell: id, n: n}`
    * `:remove_counter_cost` (a counter from among permanents, "Remove two
      +1/+1 counters from among creatures you control", one at a time):
      `{:remove_counter, permanent_id}`
    * `:sacrifice` (paying a cost of sacrificing a permanent, 601.2h):
      `{:sacrifice, permanent_id}`; context `%{spell: stack_id, requirement: r}`
    * `:tap_cost` (paying a cost of tapping an untapped creature you
      control): `{:tap, permanent_id}`; context as for `:sacrifice`
    * `:dig` (looking at the top cards of a library): `{:take, card_ids}`,
      the cards put into the hand, or where `into` says (`{:exile, counters}`: with those
      counters); context `%{cards: looked_at, into: into, owner: player}`
    * `:untap_lands` ("untap up to five lands", with more than five of
      yours tapped): `{:untap, land_ids}`, one option for each set that
      differs by name; context `%{lands: tapped_ids, n: n}`
    * `:order_bottom` ("the rest on the bottom of your library in any
      order"): `{:bottom_order, card_ids}`, top to bottom, one option for
      each order that differs by name; context `%{cards: card_ids}`
    * `:order_top` ("put them back in any order", cards looked at on top of the library):
      `{:top_order, card_ids}`, top first, one option for each order that differs by name;
      context `%{cards: cards}`
    * `:give_card` ("an opponent chooses one of them. Put that card into your hand"), for the
      opponent: `{:give, card_id}`; context `%{player: whose, cards: cards}`; and for either
      player taking revealed cards in turns (`to: :hand | :library_bottom`, where it goes)
    * `:permanent_piles` ("separate all permanents target player controls into two piles"):
      `{:pile, permanent_id}`, the next for the first pile, or `:done`, the rest being the
      other; context `%{player: p, pile: ids, left: ids}`; then `:sacrifice_pile`, for that
      player: `:first` or `:second`; context `%{first: ids, second: ids}`
    * `:cast_among` ("you may cast any number of spells from among the nonland cards exiled this
      way without paying their mana costs", as it resolves): `{:choose, card_id}` to cast that
      one, `{:cast_with, card_id, {basis, way}}` to cast it another way
      (`Doppelgang.Casting.options/2`), or `:done`; context `%{cards: cards, pay: pay}`
    * `:choose_to_cast` ("cast a spell from your graveyard", as it resolves, or a card that can
      be cast in several ways): as `:cast_among`, without `:done`; context `%{cards: ids}`
    * `:additional_cost` (a spell with "sacrifice a creature or pay {3}{B}" as an additional
      cost being cast, 601.2b): `{:additional, i}`, the `i`th of
      `Doppelgang.Casting.alternatives/4`: of its `additional_either`, or how many times
      it pays its `additional_each`
    * `:choose_modes` (a modal spell being cast, or a modal triggered ability
      put on the stack with context `%{ability: id}`, 700.2): `{:modes, [index]}`,
      the modes in printed order; context `%{spell: spell_id}`
    * `:choose_attacked` (a creature put onto the battlefield attacking, 508.4):
      `{:attack_player, player}` or `{:attack_permanent, id}`; context `%{attacker: id}`
    * `:mutate` (a mutating creature spell resolving, 702.140c): `:over` or `:under`
      the permanent it merges with; context `%{spell: spell_id, permanent: id}`
    * `:top_or_bottom` ("the owner of target attacking creature puts it on
      their choice of the top or bottom of their library"): `:top`,
      `:bottom` or `{:from_top, n}` (the nth from the top), for the owner; context `%{permanent: id}`
    * `:choose_quality` ("the color of your choice", as a spell or ability
      resolves): `{:choose, quality}`, `{:colour, colour}` or `:artifacts`;
      context `%{effect: effect}`, with `:chosen` standing for the choice
    * `:return_to_hand` (a bounceland's trigger resolving): `{:choose,
      land_id}`, a land of theirs to return to hand; context `%{source: id}`
    * `:colour` ("as this enters, choose a color", 614.12): `{:colour,
      colour}`; context `%{permanent: id}`
    * `:creature_type` ("as this enters, choose a creature type", 614.12): `{:creature_type,
      type}`; context `%{permanent: id}`
    * `:land_type` ("as this enters, choose a basic land type", 614.12): `{:land_type, type}`;
      context `%{permanent: id}`
    * `:card_type` ("as this enters, choose a card type"): `{:card_type, type}`;
      `:choose_permanent` ("as this enters, choose another creature you control"): `{:choose, id}`,
      or `:no_choice` with none; `:enter_with` (riot, "with your choice of two different counters
      from among ..."): `{:enter_with, [{:counter, kind} | {:keyword, keyword}]}`; context
      `%{permanent: id}`
    * `:pay_life_amount` ("you may pay any amount of life"): `{:life, k}`, from 0
    * `:choose_host` (an Aura that entered without being cast, 303.4f): `{:host, host}`, what
      it's attached to, as a target is written (`{:permanent, id}`), or `:no_host` if there's
      nothing; context `%{permanent: id}`
    * `:splice` (702.47, casting an Arcane spell): `{:splice, card_id}`, a card in hand to add
      the text of, or `:no_splice`
    * `:dredge` (a draw a card with dredge in its owner's graveyard may
      replace, 702.52a): `:draw`, or `{:dredge, id}` to mill and return that
      card instead
    * `:enter_as_copy` ("you may have this creature enter as a copy of any
      creature on the battlefield", 707.9): `{:copy, id}` for each it may
      copy, or `:no_copy`; context `%{permanent: id}`
    * `:pay_life_or_tap` ("as this land enters, you may pay 2 life. If you
      don't, it enters tapped", 614.12): `{:pay_life, n}` or `:decline`;
      context `%{permanent: id}`
    * `:reveal_miracle` (702.94a, a card with miracle just drawn, the turn's first): `:reveal`,
      which lets them cast it for its miracle cost, or `:decline`; context `%{card: id}`
    * `:separate_piles` ("separate them into a face-down pile and a face-up pile"): `{:pile,
      card_ids}`, the cards of the face-up pile; context `%{cards: cards}`. Then `:choose_pile`,
      for an opponent: `:face_up` or `:face_down`, the pile that goes to the hand (the other to
      the graveyard); context `%{face_up: cards, face_down_count: n}`
    * `:graveyard_take` (a card from the graveyard, from among those milled
      or any that fits): `{:take, []}` or `{:take, [card_id]}`; context
      `%{cards: cards}`
    * `:choose_kind` ("choose creature or land", "choose a nonland card name": a name in
      their library): `{:choose, kind}`
    * `:put_from_hand` (a card of a type from the hand onto the battlefield): `{:put,
      card_id}`
    * `:put_back` (a card from the hand on top of the library, once per
      card): `{:put_back, card_id}`
    * `:tap_or_untap` (701.26): `:tap` or `:untap`; context `%{target: id}`
    * `:vote` (701.38, each player in turn): `{:vote, card_id}`; context
      `%{votes: %{card_id => n}}`
    * `:legend_rule` (704.5j, two or more legendary permanents of theirs
      with the same name): `{:keep, id}`, the one that stays; context
      `%{permanents: ids}`
  """

  defstruct [:player, :kind, :by, options: [], context: %{}]

  @type action :: atom | tuple
  @type t :: %__MODULE__{player: non_neg_integer, kind: atom, options: [action], context: map}
end
