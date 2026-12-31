defmodule Doppelgang.Card do
  @moduledoc """
  A card's rules: its types, mana cost and abilities. Cards are written as
  their oracle text in `priv/cards.txt`, which `Doppelgang.Oracle` reads at
  compile time; a card it can't read stops the build. Asking for a card
  that isn't there raises.

  Mana costs are lists of symbols: a colour (`:W`, `:U`, `:B`, `:R`, `:G`),
  `:C` for colourless mana ({C}, 107.4c) or an integer for generic mana,
  so {2}{R} is `[2, :R]`; `{:hybrid, a, b}` is a hybrid symbol (107.4e;
  `{:hybrid, 2, :G}` is {2/G}, paid with {G} or {2})
  and `{:phyrexian, colour}` a Phyrexian one, paid with that colour or 2
  life (107.4f; `{:phyrexian, {:hybrid, a, b}}` is {G/U/P}, with either colour or 2 life);
  `:X` is {X} (107.3), chosen as it's cast and then
  paid as generic mana (`x_colour` on an ability: "spend only black mana on
  X"). Amounts in effects may be `{:amount, expression}` (`:x`, the chosen
  X; `{:count, requirement}`, permanents; `{:devotion, colour}`;
  `{:plus, n, expression}`; `{:times, n, expression}`; `:source_power`;
  `{:source_counters, kind | :any}`), worked out as it resolves.

  `abilities` are activated abilities (602): mana abilities (`kind: :mana`,
  605, `add` saying how much of each colour, `%{W: 1, U: 1}` for {W}{U};
  `condition`, a `Doppelgang.Condition` it can be activated only while it
  holds, 602.5b) and others (`kind: :activated`, see `Doppelgang.Activation`).
  `hand_abilities` are activated abilities that work only while the card is
  in its owner's hand, as cycling (702.29) does: their cost includes
  `:discard` (discarding the card), and cycling ones have `cycling: true`.
  `graveyard_abilities` work only from its owner's graveyard; their cost
  includes `:exile_from_graveyard`. `graveyard_triggers` are triggered
  abilities that work only there, because they return the card from it
  (113.6k: Bloodghast, Squee). An ability with `sorcery: true` can be
  activated only when its controller could cast a sorcery (602.5d); one
  with `once: true` only once each turn (602.5b).
  `ward` is the cost of its ward ability (702.21), if it has one: mana, or
  `{:action, action}` for another cost, a `{:may, ...}` action of the
  player whose spell or ability targets it (`[{:discard_one, :any}]`,
  `[{:sacrifice_one, requirement}]`).
  `plot` is its plot cost (702.170), mana; `madness` its madness cost
  (702.35), mana (discarded, it's exiled instead and may be cast for it).
  `prevents`: its static prevention effects (615.1a), each `%{damage: :any |
  :combat | :noncombat, to: requirement}` ("Prevent all noncombat damage that
  would be dealt to other creatures you control", `Doppelgang.Damage`).

  `cda: %{power: amount, toughness: amount}` (either may be missing): a
  characteristic-defining ability (604.3) setting a "*" power or toughness to an
  amount, as for an effect's X (`Doppelgang.Characteristics`).
  `opponents_cant_cast: {during, requirement}`: its controller's opponents can't cast
  spells that meet the requirement (`:spell`, or `{:spell, [{:max_mana_value, n}]}`), during
  its controller's turn (`:your_turn`) or at all (`:always`).
  `kicker` is its kicker cost (702.33), mana; `entwine` a modal spell's
  entwine cost (702.42), for which all its modes are chosen; `additional_costs` are costs
  to cast it besides its mana cost (601.2b), such as `{:sacrifice_a,
  requirement}`; `additional_either` is a list of alternatives, one of which (its costs,
  mana among them) its caster chooses to pay too ("sacrifice a creature or pay {3}{B}"; with
  an empty alternative, "you may sacrifice an artifact", the condition `{:paid, :additional}`
  holding if it was paid). `additional_each`, `%{cost: part, less: n}`, is a cost its caster may
  pay any number of times, each making the spell cost {n} less ("you may exile any number of
  green cards from your hand. This spell costs {2} less to cast for each card exiled this way").
  An ability's cost may also include `{:sacrifice_a,
  requirement}` ("Sacrifice a creature", "Sacrifice another creature").
  Other optional additional costs (601.2b): `buyback` (702.27, mana: if
  paid, the spell returns to its owner's hand as it resolves), `bargain`
  (702.166, true: sacrificing an artifact, enchantment or token),
  `replicate` (702.56, mana, paid any number of times: a copy of the spell
  for each) and `escalate` (702.120, paid for each mode chosen beyond
  the first).
  `waterbend` is `%{mana: cost, tap: requirement}`, an optional additional cost of generic
  mana for which permanents that meet `tap` may be tapped instead, one for each {1}; or
  `%{mana: cost, keep: n}`, one that must be paid (it's among `additional_costs`), n generic
  mana of the spell's own cost being no part of it.
  Conditional effects are `{:if, condition, effects, otherwise}` (below):
  "If this spell was kicked, it deals 4 damage instead" has the damage it
  would deal otherwise as `otherwise`. Conditions: `:kicked` (702.33d),
  `:bargained`, `:gifted` (702.174).
  `flashback` is the cost (as for abilities: mana and life) for which the
  card can be cast from its owner's graveyard (702.34).
  601.2f: `cost_reductions` make it cost less, `{n, amount}` being {n}
  less for each of `amount` (`{:graveyard_cards, types}`, `:attacked_with`
  creatures this turn, `{:count, requirement}` for affinity 702.41,
  `{:total_power, requirement}`, `{:greatest_power, requirement}`, `{:if, condition}` once, a
  `Doppelgang.Condition` ("if a creature died this turn", "if you control a Wizard"),
  `{:if_targets, requirement}` once if one of its targets meets the requirement ("if it
  targets a tapped creature": known only once targets are chosen, 601.2c); `spell_costs` on a permanent
  is what it makes spells cost, each `%{who: :you | :opponents, of: spell filters | :chosen_type,
  n: n, per: amount | nil, first: boolean, from: nil | {:in, zones} | {:not, zone},
  mana: nil | coloured symbols, targets: nil | :each | requirement}`: spells `of` that kind cast
  by its controller or their opponents cost {n} more, or less if n is negative ("Instant and
  sorcery spells you cast cost {1} less", "Noncreature spells your opponents cast cost {1}
  more"), for each of `per`, only the `first` each turn, cast `from` those zones or not from
  that one, `mana` being coloured symbols taken off instead ("cost {R}{G} less"), and
  `targets` for each target or once if one of the targets meets a requirement or is the
  permanent itself (`:self`), when it may be `life` instead of mana ("cost an additional 3 life
  to cast") (`Doppelgang.TargetCost`).
  305.2: `extra_land_plays` on a permanent lets its controller play that many
  more lands each of their turns, `lands_from_graveyard` lets them play
  lands from their graveyard and `lands_from_library_top` from the top of
  their library, which `top_revealed` has them play with revealed (401.5) and `looks_at_top` lets
  them look at; `cast_from_top` lists the spells they may cast from the top of their
  library, each as `{spell filters, costs besides its own}`. `while` has the condition under which
  the card says what it does in one of these fields ("as long as ~ is attached to a creature, you
  may play lands ...", `Doppelgang.Characteristics.saying/2`). `graveyard_retrace`, `{:your_turn |
  :always, requirement}`, gives the
  cards in its controller's graveyard that fit it retrace, during their turn or always
  (702.81a: Six).

  `echo` is its echo cost (702.30): mana paid at its controller's first
  upkeep with it, or it's sacrificed.

  Casting from other zones: `escape` (702.138) is a cost for which it may
  be cast from its owner's graveyard, and `escapes_with` the counters it
  then enters with; with `retrace` (702.81) it may be cast from the
  graveyard by also discarding a land card; with `rebound` (702.88), cast
  from the hand, it's exiled as it resolves and may be cast again from
  exile at its owner's next upkeep; `foretell` (702.143) is the cost for
  which it may be cast once foretold. Conditions on how it was cast:
  `:cast_from_graveyard`, `:not_cast_from_hand`.
  `alternative_costs` (118.9) are other costs it may be cast for from
  the hand, each `%{kind: kind, cost: [part], condition: condition}`:
  kinds `:evoke` (702.74), `:spectacle` (702.137, condition
  `:opponent_lost_life`), `:blitz` (702.152), `:warp` (702.185),
  `:cleave` (702.148) and `:overload` (702.96), which change its text (`text_changed`:
  `%{kind => spell}`, `cast_as/2`),
  `:impending` (702.176, see `impended/1`) and
  `:alternative` ("you may sacrifice two Mountains rather than pay this
  spell's mana cost"; condition nil or `{:control, requirement}`).

  `flash_for` lists the spells its controller may cast as though they had
  flash (601.3e, 702.8d), each `{:type, type}`, `{:subtype, subtype}` or
  `{:coloured, colour, type}` ("green creature spells") or `:any` ("spells").

  `cast_only` limits when it may be cast (601.3): `{:before, step}` ("Cast this spell only
  before the combat damage step", before the first combat damage step), `{:during, step}`.

  `free_casts` lists the zones its controller may cast spells from without paying
  their mana costs (118.9, 601.2f), `[:hand]` for "you may cast spells from your hand
  without paying their mana costs" (`{:cast_with, card_id, :free}`).

  `graveyard_to_library` is "if ~ would be put into a graveyard from anywhere, reveal it
  and shuffle it into its owner's library instead" (614.1a, `Doppelgang.State.move/7`).

  `uncast_exiled` is "if a nontoken creature would enter and it wasn't cast, exile it
  instead" (614.1a), of a permanent, for every such card (`Doppelgang.State.move/7`).

  `begins_on_battlefield` is "if this card is in your opening hand, you may begin
  the game with it on the battlefield" (103.6a, `Doppelgang.Rules`).

  `player_has` lists what its controller has while it's on the battlefield
  (113.6): `{:life_for_spells, colour, spell filters}` ("As an additional cost to cast green
  permanent spells, you may pay 2 life. Those spells cost {G} less to cast if you paid life this
  way", `Doppelgang.Mana.for_life/3`), `:hexproof` (702.11, "you have hexproof"), `:no_max_hand_size`
  (402.2), `:cant_lose` ("you can't lose the game", 104.3b) and
  `:opponents_cant_win` ("your opponents can't win the game", 104.2a),
  `:cant_discard_by_opponents` and `:cant_sacrifice_by_opponents` ("spells and abilities
  your opponents control can't cause you to discard cards or sacrifice permanents")
  (`Doppelgang.State.player_has?/3`). `{:host, flag}` is one it gives what it's attached to
  ("equipped creature has "You can't lose the game""), whose controller has it.

  Multi-face cards: a card's other face is a card of its own, got by its
  name, whose `whole` is the card's name (`whole/1`). `spell_face` is
  `{kind, name}` for a spell face: an Adventure (715, `:adventure`) or an
  Omen (`:omen`), which may be cast from the hand instead of the card, or
  the spell of a card that `enters_prepared` or becomes prepared
  (`:prepare`), of which a copy may be cast while the permanent is prepared. `back` names the back face
  of a transforming double-faced card (712). `modal_face` names the land
  face of a modal double-faced card (712.2), which its owner may play from
  their hand instead as their land play (`{:play_land_back, id}`); anywhere
  but the battlefield the card has only its front face's characteristics
  (712.8a).

  A modal spell (700.2) has `spell.modes`, each `%{targets: [index],
  effects: [...]}`, and `spell.choose`, how many modes may be chosen (1, or
  2 for "choose one or both"; `{:exactly, k}` for "choose two"; `{:repeated, k}` for "choose
  k. You may choose the same mode more than once", with `k` copies of each mode, one after
  another in `modes`; `{:if, condition, n, m}` for n if the condition holds as it's cast and
  m if not, `Casting.mode_choices/3`), or `:spree` (702.172: one or more, each
  with an additional cost, the mode's `cost`) or `:tiered` (702.183: one, with its cost). Target indices count across all the modes;
  `spell.targets` and `spell.effects` are all of them, in printed order.

  Auras and Equipment (303.4, 301.5): `enchant` is an Aura's enchant
  ability (702.5), a target requirement, which is also its target as a
  spell (303.4a). `static` is what an Aura or Equipment does to the
  permanent it's attached to (604.2): `%{power: n, toughness: n,
  keywords: [...]}`, where keywords may also be restrictions,
  `:cant_attack`, `:cant_block`, `:cant_activate` (its activated
  abilities), `:cant_activate_nonmana` and `:cant_turn_face_up`. Equip is an activated ability
  whose effect is `{:attach, target}` (702.6); living weapon (702.92) is an
  enters trigger, `[{:create_tokens, 1, "Phyrexian Germ"}, {:attach_to_token}]`.

  Creatures have `power` and `toughness`; a creature spell has no effects,
  it becomes a permanent when it resolves (608.3). `keywords` are the
  keyword abilities printed on a card (702), such as `:flying`; see
  `Doppelgang.Characteristics` for what each does.

  `triggers` are its triggered abilities (603), each
  `%{when: event, targets: [requirement], effects: [effect]}` with effects
  as for spells below, plus `{:pump_attackers, power, toughness, :others}`
  (battle cry, 702.91). `when` is a time (`:your_upkeep`, "at the beginning
  of your upkeep", 503.1; `:upkeep`, `:end_step`, `{:chapter, n}`, ...) or
  an event `{event, subject, opts}`, such as `{:enters, :self, %{}}` ("when
  this enters", 603.6a) or `{:dies, {:creature, [{:controller, :you}]}, %{}}`
  ("whenever a creature you control dies"): see `Doppelgang.Oracle.Trigger`.
  Targets may also be `:creature_card_in_your_graveyard`.

  `enters_with` is counters a permanent enters with (614.1c), such as
  `%{p1p1: 3}` (or `{:amount, :x}`, X as cast; `{:amount, :mana_spent}`, the
  mana spent to cast it), and `enters_tapped` whether it enters tapped (614.1c):
  `true`, or `{:unless_other, :at_least | :at_most, n, land_type}` ("unless
  you control three or more other Swamps"; `:land` for any land: "two or
  fewer other lands"), `:unless_your_turn`, `{:unless, condition}` ("unless
  you control a Swamp", `Doppelgang.Condition`), or `{:unless_pay_life, n}` ("as this land enters, you
  may pay 2 life. If you don't, it enters tapped": `Object.pay_life_or_tap`). `choose_colour` says a colour is chosen as it enters
  (614.12, `Object.colour`); `choose_type` a creature type (`true`) or a basic land type
  (`:basic_land`; `Object.chosen_type`), and
  `chosen_type_counters` the kind of counter it enters with for each creature its controller
  controls of that type. `mana_extra` lists what its triggered mana abilities add
  (605.1b), each `%{tapped: tapped, add: add}`: `:attached` for an Aura's "whenever
  enchanted land is tapped for mana, its controller adds an additional ...", or a
  requirement for "whenever you tap a Forest for mana, add an additional {G}"; `add` is
  mana as for an ability, `:chosen` for the colour chosen (`Doppelgang.Mana`), or `{:times, n}`
  for "it produces three times as much of that mana instead" (614.1a).
  `enters_with_if` lists `{condition, counters}` it enters with
  only if the condition holds (`Doppelgang.Condition`: "if it was kicked").
  `others_enter_tapped` lists requirements: while it's on the battlefield,
  other permanents that meet one (from its controller's point of view)
  enter tapped (614.1c: "creatures your opponents control enter tapped").
  `others_enter_with` lists `{requirement, counters}`: while it's on the
  battlefield, other permanents that meet the `Doppelgang.Target`
  requirement (from its controller's point of view) enter with those
  counters too (614.1c: "each other creature you control enters with an
  additional +1/+1 counter on it").

  `replacements` are replacement effects on events (`Doppelgang.Events`, 614): `%{event: :gain_life, whose: :you, change: {:plus, 1}}`,
  `%{event: :destroy, of: :attached, instead: effects}` (`Doppelgang.State.destroy/2`),
  "If you would gain life, you gain that much life plus 1 instead";
  `{:times, 2}` for "twice that much".

  `statics` are its static abilities that affect objects (604.2), each
  `%{affects: :self | {:yours, filter}, condition: condition, power: n,
  toughness: n, keywords: [...]}`: "this creature gets +3/+3 as long as
  there are seven or more cards in your graveyard" affects `:self`; "each
  creature you control with a +1/+1 counter on it has first strike"
  affects `{:yours, {:counter, :p1p1}}`; "modified creatures you control"
  `{:yours, :modified}`; "creatures you control", "other artifact creatures
  you control", "other tapped creatures you control" and "other Wolves and
  Werewolves you control" `{:your_creatures, filters}`, filters being
  `:another`, `:tapped`, `:untapped`, `:attacking`, `{:type, type}`, `{:with, keyword}`
  (printed keywords) and `{:subtypes, subtypes}`; "creatures your opponents control" `{:their_creatures,
  filters}`; "creatures", whoever controls them, `{:all_creatures, filters}`. `cant_have`: keywords the affected objects can't have or gain
  ("lose trample and can't have or gain trample"); `per_namesake: true`: times the other
  creatures its controller controls with the same name as the one that gets it;
  `keywords_of: {:exiled_with_source, keywords}`: those keywords that cards exiled with it have;
  `abilities_of: {:exiled_with_source, type}`:
  the activated abilities of the cards of that type its source exiled. The condition
  (`Doppelgang.Condition`, nil for none) is its
  controller's; see `Doppelgang.Characteristics`.

  A trigger may have a `condition`, an intervening "if" clause (603.4):
  it triggers only if the condition holds, and does nothing as it resolves
  unless it still does.

  `{:if, condition, effects, otherwise}`: the effects if the condition
  holds as it resolves, else the others ("deals 5 damage instead if a
  creature died this turn").

  An instant or sorcery's effect is `%{targets: [requirement], effects: [effect]}`.
  Target requirements are described in `Doppelgang.Target`. Effects, applied in
  order, where `target` is the index of one of the spell's targets and
  `who` is either such an index, `:you` (the spell's controller) or
  `:each_opponent` (not targeted):

    * `{:damage, amount, target}` (120)
    * `{:counter, target}` (701.6), `{:counter_unless_pays, cost, target}`:
      unless the spell's controller pays the cost (118.12). A last field, `:exile`,
      `:hand` or `:library_top`, is where the countered spell goes instead of its
      owner's graveyard (614.1a)
    * `{:reveal_hand, target}`: that player reveals their hand
    * `{:choose_from_hand, target, kind, action}` (`:noncreature_nonland` or
      `:nonland`, or either with `{kind, {:max_mana_value, n}}`, or `{:or_graveyard, kind}` for
      "or a card from their graveyard"; `:discard` or `:exile`): the spell's controller chooses such a
      card from that player's hand, and they discard or exile it (exiled, it's linked to the
      ability's source, 607.2a); `{:exile_until, i}` for exiling it, or the creature target `i`
      (nil for none) instead, until the source leaves the battlefield (610.3)
    * `{:discard, n, who}`: that player discards `n` cards of their choice (701.9),
      or as many as they choose between `min` and `max` for `n` `{min, max}`
    * `{:discard_hand, who}`: that player discards their hand (701.9a)
    * `{:draw, n, who}` (121), `{:gain_life, n, who}`, `{:lose_life, n, who}` (119);
      `who` may be `:each_player` for a draw (in APNAP order, 101.4)
    * `{:pump, power, toughness, target}`: the creature gets +power/+toughness
      until end of turn (611.2, layer 7c)
    * `{:grant, keywords, target}`: it gains those keywords until end of turn
    * `{:put_counters, :p1p1, n, target}`: +1/+1 counters on it (122)
    * `{:adapt, n}`: n +1/+1 counters on its source, if it has none (701.46);
      `{:monstrosity, n}`: if it isn't monstrous, which it then is (701.31)
    * `{:must_attack, target}`: it attacks the opponent this combat if able (508.1d)
    * `{:get_experience, n, who}`: experience counters (122.1)
    * `{:player_protection, :everything, :end_of_turn | :your_next_turn, who}`: the player has
      protection from everything (702.16j) until then
    * `{:look_at_card, :library | :hand, who}`: its controller alone sees the top card of
      that player's library, or a card at random from their hand (`State.seen`)
    * `{:controllers_this_way, events, effects}`: "for each creature exiled this way, its
      controller ...": the effects once for each object one of the events happened to since
      the spell or ability began to resolve, done by whoever controlled it
    * `{:untap, target}` (701.26b)
    * `{:fight, target, target}` (701.14)
    * `{:may, who, action, if_done, if_not}`: an optional action, "you may
      [action]. If you do, [if_done]. If you don't, [if_not]" (608.2c-d;
      603.5 in a triggered ability). `who` (`:you`, its controller) chooses as it resolves,
      and may choose to only if the action can be done; `if_done` happens
      only if it was, `if_not` otherwise. The action is a list of effects,
      or one cost: `{:pay_mana, cost}` (paid a step at a time, as when
      casting; extort, 702.101), `{:pay_energy, n}` (107.14), `{:pay_life,
      n}` (119.4: only with that much life; "tap ~ unless you pay 1 life" is
      paying it or not), `{:sacrifice_one, requirement}` (one they control
      that fits, of their choice; `{:leaving, cost, requirement}` for one without which the
      mana paid with it can still be paid), or `{:remove_counters, kind, n, target}`
      (only with n of them). With `who` `:opponent`, "any opponent may
      [action]. If they do, ...": chosen and done by the opponent (with two
      players, the one opponent); with `who` a target's index, "target
      opponent may have you draw three cards. If the player doesn't, ...",
      or `:event_player`, "that player may draw an additional card": that
      player chooses
    * `{:each_chosen, {min, max}, requirement, actions}`: "tap X untapped Myr
      you control", "sacrifice any number of other creatures": the player
      chooses between min and max permanents that fit as it resolves, X
      becomes how many, and `actions` (their target `:each`) are done to each
    * `{:enters_with_counters, kind, n, target}` (614.1c): "that creature
      enters with an additional +1/+1 counter on it", of a spell (the one a
      cast trigger is about); other effects on a permanent spell apply to the
      permanent it becomes too; `n` may be `{:entering, count}`, counted as it
      enters ("for each Dog and/or Wolf you control")
    * `{:put_source_counters, target}`: "put ~'s counters on that creature",
      each counter on the source, or on it as it last existed (608.2h)
    * `{:attach_to, target}`: an action of `{:each_chosen, ...}`, attaching
      the Equipment chosen to the target (701.3a, 301.5c)
    * `{:countered_source, requirement, actions}`: "if an ability of an
      artifact or creature is countered this way, that permanent ...": the
      actions (their target `:each`) on the source of the ability this one
      countered, if it fits
    * `{:emblem, triggers, statics}` (114): the player gets an emblem with these
      triggered and static abilities, in the command zone for the rest of the game
    * `{:become_monarch}` (724)
    * `{:exile_until, target}`: exiled until its source leaves the
      battlefield (610.3); `{:return_exiled}`: what its source exiled comes back
    * `{:exile_top, n, who, :linked}`: exiled and linked to its source (607.2a);
    * `{:mill, n, who}` (701.13), `{:add_mana, mana}` (`{:add_mana, mana, :x}`: that many times, X), `{:untap_lands, n}`
    * `{:each, requirement, actions}`: `actions`, effects on one object with
      `:each` as their target, done to every permanent that fits the
      requirement (`Doppelgang.Target`, "other" being other than the source;
      `{:controller, {:target, i}}` the player chosen for target i), or
      every player for `:player` (`:opponent`), or all of several kinds for
      `{:any_of, requirements}`; which ones is worked out once as it resolves
      (608.2c, 611.2c), and damage is dealt to all of them at once (120.3):
      "destroy all non-Giant creatures" is `{:each, {:creature,
      [{:not_subtype, :giant}]}, [{:destroy, :each}]}`, "creatures you control
      get +1/+0 and gain first strike until end of turn" `{:each, {:creature,
      [{:controller, :you}]}, [{:pump, 1, 0, :each}, {:grant, [:first_strike],
      :each}]}`, "~ deals 2 damage to each creature and each player"
      `{:each, {:any_of, [:creature, :player]}, [{:damage, 2, :each}]}`
    * `{:each, {:card_in_a_graveyard | :card_in_your_graveyard, types, filters},
      actions}`: the same for the cards of those graveyards ("return all creature
      cards with mana value 2 or less from your graveyard to the battlefield" is
      `[{:return_to_battlefield, :each}]`)
    * `{:dealt_by, what}`: the source of the damage of the effect that follows is `what`
      (`:granter`, `:subject`, `:attached` or a target's index), not the ability's own source
    * `{:at_once, n}`: the `n` damage effects that follow are one instruction, dealt all at
      once (120.3)
    * `{:restart_game, filters}` (727, `Doppelgang.Restart`): the cards the ability's source exiled that fit stay in
      exile (nil: none), and what follows is done just before the new game's first turn
    * `{:end_turn}` (723.1): the stack is exiled, and the turn goes to cleanup
    * `{:keep_total_power, n}`: each player keeps creatures of total power n or less and sacrifices
      the others; `{:skip_combats, i}`: a player's next turn has no combat phase;
      `{:next_combat_only, requirement}`: who may attack in the turn's next combat phase;
      `{:next_flash, filters}`: the next such card cast this turn has flash;
      `{:prevent_combat_damage, requirement}`: that such creatures would deal this turn;
      `{:flicker_away, i}`: exiled and returned under an opponent's control
    * `{:keep_one_of_each, types, who, lands?}`: each player (`:each_player`) or
      opponent (`:each_opponent`) chooses one permanent of each type and sacrifices
      the rest (nonland permanents, unless `lands?`)
    * `{:pump, {:amount, {:power, i}}, 0, i}`: doubling a target's power
    * `{:double_counters, :each, i}`: doubling every kind of counter on it
    * `{:grant, [:exile_if_dies], i}`: exiled instead of dying this turn (614.1a);
      `{:exile_dying}`: so is any creature that would die this turn
    * `{:may_play_exiled, n, until, {:chosen, what}, pay, who}`: only the one card
      its controller chooses of the last `n` exiled
    * `{:create_tokens, n, token, {:controller_of, i}}`: under the control of the
      controller of the `i`th target, as it last existed (400.7)
    * `{:remove_counters, kind, n, target}`: removes up to n counters of a
      kind (122.8)
    * `{:skip_untap, target}`: it doesn't untap during its controller's next
      untap step; `{:put_counters, :stun, 1, target}`: a stun counter (122.1d)
    * `{:unpreventable}`: damage can't be prevented this turn (615.12)
    * `{:next_spell_costs_less, n, who}`: the next spell the player casts this turn costs
      {n} less to cast (601.2f)
    * `{:damage_changed, {:times, 2}, who, :your_next_turn}` (614.1a): "until your next turn,
      if a source would deal damage to that player or a permanent that player controls, it
      deals double that damage instead"
    * `{:spells_cost_more, n, who}`: spells the player casts this turn cost
      {n} more (601.2f; `Doppelgang.Casting.reduced/4`)
    * `{:becomes_plotted}`: the card just exiled becomes plotted (702.170d)
    * `{:graveyard_adventure, it}`: the card may be cast from its owner's
      graveyard as its Adventure until the end of their next turn (715.3)
    * `{:cast_card, :discarded, :free}`: its controller casts the card they just
      discarded, from their graveyard, without paying its mana cost (608.2g)
    * `{:change_target_to_source, i}`: target spell's single target becomes
      this ability's source, if that's legal (115.7)
    * `{:must, action, then, otherwise}`: the action, and `otherwise` if it's impossible ("if
      you can't", "if they can't")
    * `{:by, who, effect}`: an effect another player carries out, `:you` in it being them
    * `{:distribute, kind, n, requirement}`: that many counters shared among the permanents that
      fit, as it resolves
    * `{:each_token, effect}`: an effect on `:each` of the tokens it just created
    * `{:owners_control}`: each player gains control of all permanents they own
    * `{:next_enter_with, requirement, counters}`: the next time one or more of these enter this
      turn, each enters with those counters
    * `{:opponents_cant_cast, requirement, :your_next_turn}`: opponents can't cast such spells
      until its controller's next turn
    * `{:put_from_among, kinds, {min, max, {:total_mana_value, n}}, to}`: with that total or less
    * `{:cast_among, which, n, pay}`: up to `n` spells cast as it resolves (608.2g) from among
      `which`: `:this_way` exiled, `{:in_exile, filters}` or `{:zones, zones}` of theirs; `pay`
      may limit them, `{:fits, filters, pay}` and together `{:total_mana_value, n, pay}`
    * `{:become, %{until: :you_control_source}, i}`: for as long as its controller controls the
      source (611.2b)
    * `{:exiled_to_hand}`: the cards its source exiled (`{:exile_top, n, who, :linked}`) and
      the card this spell exiled go to their owners' hands if still in exile
    * `{:may_play_from_graveyard}`: this turn they may play lands and cast spells from their
      graveyard; `{:exile_instead_of_graveyard}`: this turn a card that would be put into
      their graveyard is exiled instead
    * `{:reveal_top_to_hand}`: they reveal the top card of their library and put it into
      their hand; `{:repeat_may, effects, n}`: the effects, then again as often as their
      controller chooses, at most `n` passes
    * `{:exchange_control, i, j}`: the objects targeted (spells or permanents) swap
      controllers (701.12); `{:choose_new_targets, i}`: the controller of the spell
      targeted may choose its targets again (115.7c)
    * `{:change_target, i}`: target spell or ability's single target becomes
      another legal one, chosen by this one's controller (115.7a)
    * `{:additional_combat}`: after this phase, there is an additional
      combat phase (500.8, `Doppelgang.State` `extra_combats`)
    * `{:shuffle_library, :you}`: shuffles their library (701.24)
    * `{:process, effects}`: `:again` among them is all of it once more ("draw a card and repeat
      this process"); `{:one_of_targets, indices, effect}`: on the one its controller chooses of
      those targets; `{:pay_any_life, effects}`: as much life as they like, X how much
    * `{:by, who, {:may, :you, action, then, otherwise}}`: that player's choice, and what follows
      is done by them ("its controller may pay 1 life. If they do, they draw a card")
    * `{:bites, requirement, i}`: each permanent that fits deals damage equal to its power to the
      target; `{:bite_each_other, i}`: the target does to each other creature. A `{:bite, i, j,
      how}` may be `:twice`, or `:itself` too
    * `{:sacrifice_half, :up | :down, requirement, who}`; `{:set_life, n, who}` (119.5);
      `{:firebend, n}` (702.189): that much {R}, not lost before the end of combat; `{:bent, kind}`:
      that its controller did a bending action (701.65-67), for what triggers on it;
      `{:keep_mana, mana}`: not lost as steps end this turn; `{:has_this_turn, flag}`: a
      `player_has` for the turn; `{:attach_between, i, j}` and `{:attach_one, what, host}`
    * `{:owner_cant_cast_namesakes, i, :your_next_turn}`, `{:opponents_cant_cast, r, :this_turn}`
    * `{:enter_transformed, counters}`: the resolving spell, with its other face up;
      `{:return_as_aura, characteristics}`: the card that died, as an Aura
    * `{:grant_while_exiled, abilities, i}`: until the source is cast from exile;
      `{:unattach_when_lost, i}`; `{:remember_chosen, i}` (`Object.chosen_permanent`)
    * conditions of effects: `{:target_fits, tense, i | :subject, filters}`, `{:left_for, i, zone}`,
      `{:event_now, kind}` (it happened as this resolved)
    * `{:bottom_from_hand, {min, max}, :you}`: they put that many cards of their choice
      from their hand on the bottom of their library; X is how many
    * `{:shuffle_into_library, target}`: into its owner's library, which is
      then shuffled (701.24)
    * `{:prepare, target}`: it becomes prepared, if it has a spell face to
      copy (`enters_prepared`)
    * `{:blink, target}`: exile it, then return it to the battlefield under
      its owner's control, as a new object (400.7); with a list of targets, all of them
      exiled before any returns; `{:blink, target, %{counters: %{kind => n}}}` with those on it
    * `{:unattach, target}` (701.3d): an Equipment comes off what it's attached to
    * `{:change_counters, target}`: for each kind of counter on it, its controller chooses to
      put another of that kind on it or remove one
    * `{:return_cards, :exiled_as_cost, how}`: the cards exiled to pay for the ability, but not
      its source, to the battlefield under their owners' control
    * `{:destroy, target}` (701.8), `{:exile, target}` (701.13),
      `{:return_to_hand, target}`: to its owner's hand
    * `{:return_chosen, requirement}`: its controller chooses a permanent
      they control that fits the requirement (as for targets) as it
      resolves and returns it to its owner's hand (bouncelands, Kor Skyfisher)
    * `{:tap, target}` (701.26)
    * `{:gain_life_equal_to, :power | :toughness, target}`: the creature's controller gains
      life equal to its power or toughness
    * `{:put_on_library, target, :top | :bottom | {:from_top, n}}` (401.4, 401.7)
    * `{:create_tokens, n, token}` (111): `token` names one of `tokens/0`;
      `{:create_tokens, n, token, who}`: under another player's control
      ("each player creates a Lander token", `who` as for `:draw`);
    `{:create_attacking_tokens, n, token}`: tapped and attacking (506.3);
      `{:create_tapped_tokens, n, token}`: they enter the battlefield tapped
    * `{:scry, n, who}` (701.22), `{:surveil, n, who}` (701.25)
    * `{:get_energy, n, who}`: that player gets n energy counters (122.1f)
    * `{:pay_any_energy, effect}`: "you may pay any amount of {E}": its
      controller chooses how much, and `effect` happens with `:paid` in it
      standing for that amount, as in `{:damage, :paid, 0}`
    * `{:search_land, %{types: land_types, basic: basic?}, to}`: its
      controller searches their library for a land card with one of those
      land types (or any land, with `types: :any`), basic if `basic?`,
      puts it `to` `:battlefield`, `:battlefield_tapped` or `:hand`, then
      shuffles (701.19: fetch lands, landscapes, landcycling)

  Lands: the basics, the ten original dual lands (two basic land types
  each, so two mana abilities, 305.6) and the ten fetch lands.

  Tokens (111) are described by the effects that create them, as in
  "create a 1/1 white Soldier creature token"; `token/1` gives one by name.
  """

  @fields [
    :name,
    # The oracle text it was read from, rules lines only (all faces'): what
    # `Doppelgang.Rating` reads. Nothing in the rules uses it.
    :text,
    supertypes: [],
    types: [],
    subtypes: [],
    mana_cost: [],
    abilities: [],
    spell: nil,
    power: nil,
    toughness: nil,
    keywords: [],
    triggers: [],
    colours: nil,
    enters_with: %{},
    enters_tapped: false,
    hand_abilities: [],
    graveyard_abilities: [],
    graveyard_triggers: [],
    flashback: nil,
    # 702.180: harmonize, a cost it may be cast from its owner's graveyard for, less the power of an
    # untapped creature tapped for it; then it's exiled.
    harmonize: nil,
    # Its beam me up cost, `[{:mana, cost}]`: it may be cast from the graveyard for that and a
    # creature its caster returns to its owner's hand, and is exiled then, as with flashback.
    beam_up: nil,
    # "Each card in your graveyard has beam me up ... ~ can't be beamed up to cast a spell this
    # way": instants and sorceries, for their mana costs, during its controller's main phase.
    graveyard_beam: false,
    aftermath: false,
    enchant: nil,
    static: nil,
    ward: nil,
    kicker: nil,
    # 702.33b: "Kicker [cost 1] and/or [cost 2]" (`Object.paid` `:kickers` says which was paid).
    second_kicker: nil,
    # 702.33c: a kicker cost paid any number of times (`Object.paid`).
    multikicker: nil,
    # "X can't be 0": the least X may be (107.3).
    x_min: 0,
    entwine: nil,
    additional_costs: [],
    additional_either: nil,
    additional_each: nil,
    buyback: nil,
    bargain: false,
    gift: false,
    replicate: nil,
    sacrifice_copies: nil,
    escalate: nil,
    alternative_costs: [],
    text_changed: %{},
    escape: nil,
    # Mayhem: an alternative cost to cast it from the graveyard the turn it was discarded.
    mayhem: nil,
    escapes_with: %{},
    retrace: false,
    rebound: false,
    # 702.62: suspend, `{time_counters, cost}`: exiled from the hand for its cost with that many
    # time counters, cast free as the last is removed at upkeeps.
    suspend: nil,
    foretell: nil,
    choose_colour: false,
    choose_type: false,
    chosen_type_counters: nil,
    mana_extra: [],
    statics: [],
    enters_with_if: [],
    others_enter_with: [],
    others_enter_tapped: [],
    # "Lands you control enter untapped": requirements, as for `others_enter_tapped`.
    others_enter_untapped: [],
    # What its controller chooses for it to enter with (614.1c, 702.136a riot): `%{n: n, of:
    # [{:counter, kind} | {:keyword, keyword}]}`, `n` different ones; and what other permanents
    # do, `{requirement, choice}` each ("nontoken creatures you control have riot").
    enters_choosing: nil,
    others_enter_choosing: [],
    # 603.2: "Artifacts and creatures entering the battlefield don't cause abilities to
    # trigger": what enters without being seen to, a requirement each.
    entering_silent: [],
    # "As ~ enters, choose another creature you control": a requirement (`Object.chosen_permanent`).
    choose_permanent: nil,
    # 113.6: what the spells its controller controls are, `{`Target.spell?/3` filters, keyword}`:
    # "Creature spells you control can't be countered", "... have split second".
    spells_are: [],
    # 508.1c: "Creatures named ... can't attack you or planeswalkers you control": requirements.
    attackers_barred: [],
    # 509.1b: "Creatures with flying can't block creatures you control": requirements.
    blockers_barred: [],
    # "Each power-up ability of permanents you control can be activated an additional time."
    power_up_again: false,
    # Paradigm: exiled as it resolves; copies of it may be cast at each of its caster's first main
    # phases from then on.
    paradigm: false,
    # "During combat, players can't cast spells or activate abilities that aren't mana abilities."
    silent_combat: false,
    # 101.2: "Each player can't cast more than one noncreature spell each turn.": `{n, spell
    # filters}` each.
    cast_limit: [],
    # 702.177a: "During your turn, as long as you haven't activated an exhaust ability this turn, you
    # may activate exhaust abilities as though they haven't been activated."
    exhaust_again: false,
    # 702.179d: the condition its permission to be cast from the graveyard (`from_graveyard_with`)
    # has ("Max speed — You may cast this card from your graveyard").
    from_graveyard_if: nil,
    # 402.2: "Your maximum hand size is five."
    max_hand_size: nil,
    # "Each opponent's maximum hand size is equal to seven minus [an amount]": `{7, amount}`.
    opponents_hand_size: nil,
    # 118.9: costs its controller may cast spells for rather than their mana costs: `%{cost: [part],
    # of: spell filters, from: zone | nil, once: only once each turn, flash: as though it had flash}`
    # each (`Doppelgang.Casting`, the way `{:cast_for, permanent, cost, flash}`).
    cast_for: [],
    # (Of `cast_for`: `during: :your_turn | :first_of_their_turn`, `who: :everyone` for every player,
    # and from no zone but `from`.)
    # Keywords cards of its controller's have by which they're cast another way: `%{of: card filters,
    # zone: :hand | :graveyard, kind: :warp | :sneak | :web_slinging | :emerge | :flashback | :miracle,
    # cost: [part] | {:mana_cost, parts}, for its mana cost and these besides, during: nil | :your_turn |
    # :declare_blockers}` each (`Doppelgang.Casting`, the way `{:given, kind, cost}`).
    ways_given: [],
    # 613.1b: "You control enchanted creature" (`Doppelgang.State.host_control/1`).
    controls_host: false,
    # 502.3: "Untap all green and/or blue creatures you control during each other player's untap
    # step": requirements.
    untapping: [],
    # 702.33a: its `additional_either` is a kicker, and paying it kicks the spell
    # (`true`), or is teamwork's (`:teamwork`), which does the same but isn't called kicked.
    additional_kicks: false,
    # Effects that happen as a permanent transforms into this face ("As this creature
    # transforms into ~, you get an emblem with ...").
    as_transforms: [],
    cost_reductions: [],
    # 601.2f: what a permanent makes spells cost: `%{who: :you | :opponents (who casts them),
    # of: spell filters (`Target.spell?/4`), n: generic mana more (less below 0), per: an
    # amount it's for each of, as its controller counts it (`Casting.reduction/3`) or nil,
    # first: only the first such spell they cast each turn}` each ("Noncreature spells your
    # opponents cast cost {1} more to cast", "Each spell you cast that's red or green costs {1}
    # less to cast", "The first legendary creature spell you cast each turn costs {2} less").
    spell_costs: [],
    # 101.2: "Spells you cast with mana value 5 or greater can't be countered": the spell
    # filters of its controller's spells that can't be.
    spells_uncounterable: [],
    # 602.2b: "Activated abilities of artifacts you control cost {1} less to activate. This
    # effect can't reduce the mana in that cost to less than one mana": `%{of: requirement |
    # :you (abilities they activate), mana: whether mana abilities too, n: 1, least: 1}` each;
    # `first_each_turn: true` for only the first ability of an artifact they activate each turn.
    ability_cost_reductions: [],
    # 113.6: "Each creature card in your hand has ninjutsu {2}{U}{B}": `%{of: `Target.card_holds?/2`
    # filters, abilities: hand abilities}` (`Characteristics.hand_abilities/2`).
    hand_cards_have: [],
    # 603.2d: "If a creature attacking causes a triggered ability of a permanent you control to
    # trigger, that ability triggers an additional time": `:attacks`, the event that causes it,
    # or `{:enters, requirement}` of what entered.
    triggers_again: nil,
    # 609.4b: "You may spend mana as though it were mana of any color to activate abilities of
    # creatures you control": whose abilities, a requirement.
    any_colour_for: nil,
    # "Each opponent can cast spells only any time they could cast a sorcery."
    opponents_cast_as_sorcery: false,
    # 601.2f: "spells your opponents cast from graveyards or from exile cost {2} more to
    # cast": `%{n: 2, who: :opponents | :you, from: [zone] | nil}`.
    # What the spells of its controller (`who: :you`) or of their opponents (`:opponents`) cost
    # more, or less (`n` below 0), for each target (`Doppelgang.TargetCost`):
    # `[%{who: who, n: n}]`.
    # 113.6: "enchantment spells you cast from your hand have cascade": `%{types: [type] | :any,
    # from: :hand | nil, triggers: [trigger]}`, the triggers of a keyword the spells have.
    spells_have: nil,
    extra_land_plays: 0,
    lands_from_graveyard: false,
    lands_from_library_top: false,
    # "You may cast artifact spells and colorless spells from the top of your library", "You may
    # cast spells from the top of your library by sacrificing a nonland permanent in addition
    # to paying their other costs": `{`Doppelgang.Target.spell?/3` filters, extra costs}`, a
    # spell meeting any one.
    cast_from_top: nil,
    # "During your turn, you may activate equip abilities any time you could cast an instant."
    equip_at_instant: false,
    # "As long as ~ entered this turn, you may activate ~'s loyalty abilities any time you could
    # cast an instant": while this condition holds.
    loyalty_at_instant: nil,
    # "You may pay {0} rather than pay the equip cost of the first equip ability you activate
    # during each of your turns."
    first_equip_free: false,
    # "Equip abilities you activate that target ~ cost {2} less to activate": how much less.
    equipped_for_less: nil,
    # "You may look at the top card of your library any time."
    looks_at_top: false,
    while: %{},
    top_revealed: false,
    graveyard_retrace: nil,
    graveyard_dredge: nil,
    # "Each nonland card in your graveyard has escape. The escape cost is equal to the card's
    # mana cost plus exile three other cards from your graveyard": `%{of: requirement, extra:
    # costs}`.
    graveyard_escape: nil,
    # "Each creature card in your graveyard has scavenge": the requirement of those that have it,
    # for their mana cost (702.97).
    graveyard_scavenge: nil,
    # 701.43d: "You may exert ~ as it attacks."
    may_exert: false,
    # 702.37: its morph cost, mana.
    morph: nil,
    # 601.2f: what it costs more for each target beyond the first, mana.
    strive: [],
    # 702.168: whether that's disguise (face down, it has ward {2}).
    disguise: false,
    # "This cost is reduced by {1} for each ...": that amount.
    morph_less: nil,
    # 614.1e: the counters it gets as it's turned face up, as `enters_with`.
    turned_up_with: %{},
    echo: nil,
    # 209.1: a planeswalker's printed loyalty (it enters with that many loyalty counters,
    # `enters_with`, 306.5b).
    loyalty: nil,
    defense: nil,
    spell_face: nil,
    back: nil,
    modal_face: nil,
    whole: nil,
    enters_prepared: false,
    bestow: nil,
    bestowed: false,
    opponents_cant_cast: nil,
    impending: nil,
    impended: false,
    retyped: false,
    replacements: [],
    flash_for: [],
    # "You may cast ~ as though it had flash if ...": the condition.
    flash_if: nil,
    cast_only: nil,
    # The `{:as_cast, amount | condition}` in its spell ("each modified creature you controlled
    # as you cast this spell"), worked out once it's cast (`Object.as_cast`).
    as_cast: [],
    player_has: [],
    graveyard_to_library: false,
    free_casts: [],
    begins_on_battlefield: false,
    cda: nil,
    prevents: [],
    plot: nil,
    # "Plotting cards from your hand costs {2} less."
    plot_for_less: nil,
    # "The top card of your library has plot. The plot cost is equal to its mana cost."
    plots_from_top: false,
    madness: nil,
    # "If ~ would enter, you may discard a land card instead. If you do, put ~ onto the
    # battlefield. If you don't, put it into its owner's graveyard" (614.1a, 614.12a): the
    # cost, `{:discard_a, filter}`, for which it enters (`Object.enters_for`).
    enters_unless: nil,
    # 708.2: a face-down permanent, a 2/2 creature with no other characteristics, whose card
    # is its `original` (`face_down/1`).
    face_down: false,
    # 707: the card a copy was before it became one (`Doppelgang.Copy`).
    original: nil,
    enters_as_copy: nil,
    offspring: nil,
    squad: nil,
    waterbend: nil,
    prototype: nil,
    prototyped: false,
    # 702.52: dredge N.
    dredge: nil,
    # 702.151: has reconfigure; while attached it isn't a creature (`reconfigured/2`).
    reconfigure: false,
    reconfigured: false,
    # What it was before it was attached, impended or bestowed took a type from it, which
    # isn't copiable (`as_it_was/1`).
    was: nil,
    # 601.3: the costs it may also be cast for from its owner's graveyard: `:normal` ("you
    # may cast this card from your graveyard"), or an alternative cost ("... using its warp
    # ability").
    from_graveyard_with: [],
    # The additional costs of casting it from its owner's graveyard that way ("by removing six
    # counters from among creatures you control").
    from_graveyard_costs: [],
    # "You may cast this card from exile", its owner, for its costs.
    cast_from_exile: false,
    # "Once during each of your turns, you may cast a permanent spell with mana value 2 or
    # less from your graveyard": `%{type: type, max: mana_value, once: :turn}`, a permission
    # its controller uses once a turn (`Object.permission_used`); "a permanent spell of each
    # permanent type" has `max: nil, once: :each_type`, used once for each type.
    graveyard_casting: nil,
    # `lands: true`: it lets them play a land from there instead too; `gains`: the abilities
    # what's played or cast with it gets.
    # "During your turn, you may play cards you don't own with stash counters on them from
    # exile, and mana of any type can be spent to cast those spells": its controller may play
    # such cards, `%{counter: kind, not_owned: true, pay: :any_type | :mana_cost}`.
    # `%{linked: true, pay: pay}`: "you may cast the exiled card", the one its ability exiled.
    exile_casting: nil,
    # 202.3c: a melded permanent's mana value, the total of its front faces' (it has no
    # mana cost); nil for any other card, whose mana value is its mana cost's.
    mana_value: nil,
    # 702.140a: its mutate cost (mana), an alternative cost (`:mutate`) that makes it a
    # mutating creature spell (`mutating`, `cast_as/2`) targeting a non-Human creature with
    # the same owner.
    mutate: nil,
    mutating: false,
    # 614.1a: "If a nontoken creature would enter and it wasn't cast, exile it instead."
    uncast_exiled: false,
    # 614.1a: "If a creature dealt damage this turn by a source you controlled would die, exile
    # it instead": what's exiled, a requirement each (`Doppelgang.State.leave_battlefield/4`).
    dying_exiled: [],
    # 614.1a: "If a card would be put into an opponent's graveyard from anywhere, instead exile
    # it with a void counter on it": `%{whose: :opponent | :any, counters: counters}`.
    graveyard_exiled: nil,
    # 614.1a, 615.1: damage to its controller (`to: :you`) or to itself (`:self`) is prevented, and
    # `n` counters (`:damage`: as many as the damage) of the kind are put on it.
    damage_to_counters: nil,
    # "As long as ~ isn't on the battlefield, it's a 1/1 Insect creature in addition to its
    # other types": `%{types: types, subtypes: subtypes, power: p, toughness: t}` it has
    # anywhere else (`off_battlefield/1`), and whether it has them now.
    elsewhere: nil,
    is_elsewhere: false,
    # 702.94: its miracle cost, mana.
    miracle: nil,
    # 702.47: `%{onto: subtype, cost: mana, text: its rules text}`.
    splice: nil,
    # "You may cast ~ as though it had flash. If you cast it any time a sorcery couldn't have
    # been cast", it's sacrificed at the next cleanup step.
    flash_then_sacrificed: false,
    # 712.3: its `back` face may be cast from the hand instead of it, for its own cost.
    back_castable: false,
    # 709: this is a split card's first half alone, on the stack (`half/1`).
    halved: false,
    # 709.5: a Room permanent's unlocked doors, by the names of its halves (`room/2`).
    doors: nil,
    # 702.139a: a companion's condition on the deck of the player who may start the game with it
    # outside the game (`Doppelgang.Oracle.Companion`, `Doppelgang.Companion`).
    companion: nil,
    # Colours it has besides its own while something makes everything a colour
    # (`Doppelgang.State.repaint/1`).
    painted: [],
    # The creature types it has besides while it's not on the battlefield (`Doppelgang.State.retype/1`),
    # among its subtypes.
    typed: []
  ]

  defstruct @fields

  @type t :: %__MODULE__{}
  @type ability ::
          %{kind: :mana, cost: [:tap], add: %{atom => pos_integer}}
          | %{kind: :activated, cost: list, targets: list, effects: list}

  # Every card, read from its oracle text at compile time (`Doppelgang.Oracle`):
  # `priv/cards.txt` and the files in `priv/cards/` (one per cube or batch of cards, so work
  # on different cards doesn't touch the same file). A new file there needs
  # `mix compile --force`.
  # The last files' tokens are the ones renamed when two are called the same (`Oracle.merge/3`),
  # so a set added later doesn't rename an older one's.
  card_files = [
    Path.expand("../../priv/cards.txt", __DIR__)
    | Path.expand("../../priv/cards/*.txt", __DIR__)
      |> Path.wildcard()
      |> Enum.sort_by(fn file ->
        name = Path.basename(file)
        # (`set_foundations` was there before them.)
        name = String.replace_prefix(name, "set_foundations", "foundations")
        later = Enum.find_index(["neo_", "next_", "set_"], &String.starts_with?(name, &1))
        {if(later, do: later + 1, else: 0), file}
      end)
  ]

  for file <- card_files, do: @external_resource(file)

  %{cards: cards, tokens: tokens, faces: faces} =
    card_files
    |> Enum.map(&{Doppelgang.Oracle.read!(&1), String.starts_with?(Path.basename(&1), "set_")})
    |> then(fn [{first, _} | rest] ->
      Enum.reduce(rest, first, fn {read, set?}, acc ->
        Doppelgang.Oracle.merge(acc, read, set?)
      end)
    end)
    |> Doppelgang.Oracle.merge(Doppelgang.Oracle.dungeon(), true)

  {%{triggers: rooms}, cards} = Map.pop!(cards, Doppelgang.Dungeon.name())
  @rooms Map.new(rooms, fn %{when: {:room, room}} = trigger -> {room, trigger} end)

  @tokens tokens
  @ring Doppelgang.Oracle.ring()

  @doc "309.4c: the triggered ability of a room of `Doppelgang.Dungeon`."
  def room_ability(room), do: Map.fetch!(@rooms, room)

  @doc "The triggered abilities of the Ring's emblem, in the order it gains them (701.54c)."
  def ring, do: @ring

  # Built into structs here rather than on every `get/1`: the engine looks cards up a lot
  # (every guessed library in the agents' checks), and struct!/2 costs more than the lookup.
  defaults =
    @fields
    |> Enum.map(fn
      {k, v} -> {k, v}
      k -> {k, nil}
    end)
    |> Map.new()
    |> Map.put(:__struct__, __MODULE__)

  build = fn attrs ->
    case Map.keys(attrs) -- Map.keys(defaults) do
      # A card as it is in a deck, hand or graveyard: `off_battlefield/1`.
      [] ->
        card = Map.merge(defaults, attrs)

        case card.elsewhere do
          nil ->
            card

          there ->
            %{
              card
              | types: card.types ++ there.types,
                subtypes: card.subtypes ++ there.subtypes,
                power: there.power,
                toughness: there.toughness,
                is_elsewhere: true
            }
        end

      keys ->
        raise ArgumentError, "unknown card fields #{inspect(keys)}"
    end
  end

  @built Map.new(cards, fn {name, attrs} -> {name, build.(attrs)} end)

  @faces Map.new(faces, fn {name, attrs} -> {name, build.(attrs)} end)

  # 305.6: the colour of mana each basic land type gives.
  @basic_land_mana %{plains: :W, island: :U, swamp: :B, mountain: :R, forest: :G}

  @doc "Tokens effects can create, by name."
  def tokens, do: Map.keys(@tokens)

  @doc "A token's characteristics."
  def token(name), do: struct!(__MODULE__, Map.put(Map.fetch!(@tokens, name), :name, name))

  # 702.140a: "target non-Human creature with the same owner as this spell".
  @mutate_target {:creature, [{:not_subtype, :human}, {:owner, :you}]}

  # What a merged permanent's top card doesn't take from the cards under it: its
  # characteristics (721.2a) and what only a card on its own has.
  @not_merged [:name, :text, :supertypes, :types, :subtypes, :mana_cost, :power, :toughness] ++
                [:colours, :spell, :whole, :back, :modal_face, :spell_face, :original] ++
                [:mana_value, :cda, :enchant, :static, :enters_with, :enters_tapped] ++
                [:mutating, :bestowed, :prototyped, :impended, :reconfigured, :retyped, :was]

  @doc """
  721.2a: a merged permanent's card, the top card's characteristics with every ability of
  the cards under it (keywords, abilities, triggered and static abilities; a lasting
  quality any of them has).
  """
  def merged(%__MODULE__{} = top, under) do
    Enum.reduce(under, top, fn card, merged ->
      card
      |> Map.from_struct()
      |> Map.drop(@not_merged)
      |> Enum.reduce(merged, fn {field, value}, merged ->
        Map.update!(merged, field, &merge_field(&1, value))
      end)
    end)
  end

  # Two of the same ability are two abilities (two draws for two "whenever ... draw a card").
  defp merge_field(a, b) when is_list(a) and is_list(b), do: a ++ b
  defp merge_field(a, b) when is_boolean(a) and is_boolean(b), do: a or b
  defp merge_field(a, b) when is_integer(a) and is_integer(b), do: a + b
  defp merge_field(nil, b), do: b
  defp merge_field(a, _b), do: a

  @doc "The rules for the card with this name."
  @spec get(String.t()) :: t
  def get(name) do
    case @built do
      %{^name => card} ->
        card

      _ ->
        case @faces do
          %{^name => card} -> card
          _ -> raise ArgumentError, "the engine has no rules for #{inspect(name)} yet"
        end
    end
  end

  @doc """
  The card a face is part of (715.4, 712.8a: outside the battlefield and the stack, a card
  has only its first face's characteristics): the card itself if it's a whole card.
  """
  def whole(%__MODULE__{whole: nil} = card), do: card
  def whole(%__MODULE__{whole: name}), do: get(name)

  @doc """
  The other face of a double-faced card. A permanent that's a copy of one turns over to the copied
  card's other face (707.8a) and is still the card it really is.
  """
  def other_face(%__MODULE__{} = card), do: %{turned(card) | original: card.original}

  defp turned(%__MODULE__{back: back}) when back != nil, do: get_any(back)
  defp turned(card), do: whole(card)

  @doc "Names of every card the engine can play."
  def known, do: Map.keys(@built)

  @doc "Whether a name is a card's, a face's or a token's (`get_any/1` gives it)."
  def known?(name),
    do: Map.has_key?(@built, name) or Map.has_key?(@faces, name) or Map.has_key?(@tokens, name)

  @doc "Whether a name is one face of a card with several (its spell face, back face)."
  def face?(name), do: Map.has_key?(@faces, name)

  @doc "Whether a name is a card's (tokens aren't cards, 111.1)."
  def card?(name), do: Map.has_key?(@built, name)

  @doc "205.2a: how many card types there are among these objects' cards."
  def types_among(objects),
    do: objects |> Enum.flat_map(& &1.card.types) |> Enum.uniq() |> length()

  def land?(%__MODULE__{types: types}), do: :land in types

  def creature?(%__MODULE__{types: types}), do: :creature in types
  def artifact?(%__MODULE__{types: types}), do: :artifact in types
  def enchantment?(%__MODULE__{types: types}), do: :enchantment in types
  def instant?(%__MODULE__{types: types}), do: :instant in types
  def sorcery?(%__MODULE__{types: types}), do: :sorcery in types

  @doc "110.4: lands, creatures, artifacts, enchantments, planeswalkers and battles are permanents."
  def permanent?(%__MODULE__{types: types}),
    do:
      Enum.any?(
        types,
        &(&1 in [:land, :creature, :artifact, :enchantment, :planeswalker, :battle])
      )

  @doc """
  602.1: whether the card has an activated ability, a mana ability (605.1a), a loyalty ability
  (606.1) or one that works from the hand or the graveyard among them. Only its own front
  face's count (712.8a), as it is in a deck.
  """
  def activated_ability?(%__MODULE__{} = card),
    do:
      Enum.any?(
        card.abilities ++ card.hand_abilities ++ card.graveyard_abilities,
        &(&1.kind in [:activated, :mana])
      )

  @doc "107.4: how many mana symbols of `colour` its mana cost has, a hybrid one being of each of its colours."
  def symbols_of(%__MODULE__{mana_cost: cost}, colour), do: Enum.count(cost, &of?(&1, colour))

  defp of?(symbol, colour) when is_tuple(symbol),
    do: symbol |> Tuple.to_list() |> Enum.any?(&of?(&1, colour))

  defp of?(symbol, colour), do: symbol == colour

  @doc """
  Whether the same mana symbol is in the card's mana cost more than once, {X} and a hybrid
  symbol like any other; a split card's mana cost is both halves' (709.4b).
  """
  def repeated_mana_symbol?(%__MODULE__{mana_cost: cost, spell_face: face, halved: halved?}) do
    other =
      case face do
        {:split, name} when not halved? -> get(name).mana_cost
        _ -> []
      end

    (cost ++ other) |> Enum.frequencies() |> Enum.any?(fn {_, n} -> n > 1 end)
  end

  @doc "A name's card, or token or emblem if it's one's (for objects known only by name)."
  def get_any(name) do
    cond do
      Map.has_key?(@tokens, name) -> token(name)
      # 114.3: an emblem has no characteristics but its abilities; it's a colourless source.
      String.ends_with?(name, " emblem") -> %__MODULE__{name: name, colours: []}
      true -> get(name)
    end
  end

  @doc "What `get_any/1` knows a card by: its name, or itself if it's no card or token (an emblem)."
  def reference(%__MODULE__{name: name} = card),
    do: if(Map.has_key?(@tokens, name) or Map.has_key?(@built, name), do: name, else: card)

  @doc "The target requirements of a spell, if it has any."
  # 303.4a: an Aura spell targets what it will enchant.
  def targets(%__MODULE__{enchant: enchant}) when enchant != nil, do: [enchant]
  def targets(%__MODULE__{mutating: true}), do: [@mutate_target]
  def targets(%__MODULE__{spell: nil}), do: []
  def targets(%__MODULE__{spell: spell}), do: spell.targets

  @doc """
  702.33d: the target requirements of a spell that is, or isn't, kicked (or one whose gift
  was promised, 702.174): it may have others then.
  """
  def targets(%__MODULE__{spell: %{kicked_targets: targets}}, true), do: targets
  def targets(card, _kicked?), do: targets(card)

  @doc """
  700.2: the sets of modes the caster of a modal spell may choose, as lists
  of mode indices in printed order (every single mode, and for "choose one
  or both", both; for spree, any one or more). Nil for a spell that isn't
  modal.
  """
  def mode_choices(%__MODULE__{spell: %{modes: modes, choose: :spree}}) do
    for chosen <- subsets(Enum.to_list(0..(length(modes) - 1))), chosen != [], do: chosen
  end

  # "Choose up to five {P} worth of modes. You may choose the same mode more than once.": as many of
  # each kind of mode (the first so many of its copies) as come to no more than that.
  def mode_choices(%__MODULE__{spell: %{modes: modes, choose: {:worth, most}}}) do
    modes
    |> Enum.with_index()
    |> Enum.chunk_by(fn {mode, _} -> mode.kind end)
    |> Enum.reduce([{[], 0}], fn [{%{worth: worth}, _} | _] = copies, chosen ->
      for {indices, spent} <- chosen,
          n <- 0..div(most - spent, worth)//1,
          do: {indices ++ for({_, i} <- Enum.take(copies, n), do: i), spent + n * worth}
    end)
    |> Enum.map(&elem(&1, 0))
    |> Enum.reject(&(&1 == []))
  end

  # 702.183a: tiered, one of them.
  def mode_choices(%__MODULE__{spell: %{modes: modes, choose: :tiered}}),
    do: for(i <- 0..(length(modes) - 1), do: [i])

  def mode_choices(%__MODULE__{spell: %{modes: modes, choose: {:exactly, k}}}),
    do:
      for(
        chosen <- subsets(Enum.to_list(0..(length(modes) - 1))),
        length(chosen) == k,
        do: chosen
      )

  # Each way to choose `k` with repeats: how many times each mode, the first so many of its
  # copies.
  def mode_choices(%__MODULE__{spell: %{modes: modes, choose: {:repeated, k}}}) do
    kinds = div(length(modes), k)
    for times <- compositions(kinds, k), do: Enum.sort(first_copies(times, k))
  end

  def mode_choices(%__MODULE__{spell: %{modes: modes, choose: max}}) when is_integer(max) do
    for chosen <- subsets(Enum.to_list(0..(length(modes) - 1))),
        chosen != [] and length(chosen) <= max,
        do: chosen
  end

  def mode_choices(%__MODULE__{}), do: nil

  defp first_copies(times, k),
    do: for({n, mode} <- Enum.with_index(times), i <- 0..(n - 1)//1, do: mode * k + i)

  # The ways to make `total` of `n` numbers, 0 or more each.
  defp compositions(1, total), do: [[total]]

  defp compositions(n, total),
    do: for(first <- total..0//-1, rest <- compositions(n - 1, total - first), do: [first | rest])

  # Subsets in printed order, smallest first.
  defp subsets([]), do: [[]]

  defp subsets([x | rest]),
    do: Enum.sort_by(subsets(rest) ++ for(t <- subsets(rest), do: [x | t]), &{length(&1), &1})

  @doc """
  What a card is for, judged by what it does rather than its name: `:land`,
  `:creature`, `:counter` (counters a spell), `:burn` (deals damage),
  `:removal` (destroys, exiles, bounces or shrinks a creature), `:discard`
  (makes a player discard), `:pump` (makes a creature bigger or better),
  `:draw`, `:tokens`, `:lifegain`, `:tap` or `:other`.
  """
  def role(%__MODULE__{} = card) do
    cond do
      land?(card) -> :land
      creature?(card) -> :creature
      card.enchant != nil -> aura_role(on_host(card))
      card.spell == nil -> :other
      true -> spell_role(unconditional(card.spell.effects))
    end
  end

  @doc """
  Everything a card does, in `role/1`'s terms but all of them: what its spell
  does (every mode), what an Aura does, and what its triggered and activated
  abilities do (not its mana abilities), instructions inside others ("you
  may ...", "if ...", "for each ...") included. A creature that destroys a
  creature as it enters is `:removal`; one with "{1}: +1/+0" is `:pump`. Never
  `:land`, `:creature` or `:other`; a vanilla creature does `[]`.
  """
  def does(%__MODULE__{} = card) do
    spell =
      case card.spell do
        nil -> []
        spell -> [spell.effects | Enum.map(Map.get(spell, :modes) || [], & &1.effects)]
      end

    abilities =
      for(t <- card.triggers, do: Map.get(t, :effects, [])) ++
        for(%{kind: :activated} = a <- card.abilities, do: Map.get(a, :effects, []))

    aura = if card.enchant != nil, do: [aura_role(on_host(card))], else: []

    (spell ++ abilities)
    |> Enum.flat_map(&instructions/1)
    |> Enum.map(&spell_role([&1]))
    |> Kernel.++(aura)
    |> Enum.reject(&(&1 == :other))
    |> Enum.uniq()
  end

  # Destroying, exiling or bouncing something other than itself ("return this card to its
  # owner's hand" isn't removal), shrinking a creature or putting -1/-1 counters on it.
  defp removal?({kind, what})
       when kind in [
              :destroy,
              :exile,
              :return_to_hand,
              :exile_until,
              :top_or_bottom,
              :shuffle_into_library
            ],
       do: what not in [:source, :source_card, :self]

  # "Each player sacrifices a creature."
  defp removal?({:sacrifice_each, _, _}), do: true

  defp removal?({:pump, _, t, _}) when is_integer(t) and t < 0, do: true
  defp removal?({:put_counters, :m1m1, _, _}), do: true
  # "Target opponent exiles a creature they control."
  defp removal?({:by, _, {:each_chosen, _, _, [{:exile, :each}]}}), do: true
  defp removal?(_), do: false

  # Every instruction in a list, and those inside them.
  defp instructions(effects) when is_list(effects) do
    Enum.flat_map(effects, fn
      effect when is_tuple(effect) and tuple_size(effect) > 0 and is_atom(elem(effect, 0)) ->
        inside =
          effect |> Tuple.to_list() |> Enum.filter(&is_list/1) |> Enum.flat_map(&instructions/1)

        [effect | inside]

      _ ->
        []
    end)
  end

  defp spell_role(effects) do
    # What's done to a token just created is part of making it.
    effects = Enum.reject(effects, &(elem(&1, tuple_size(&1) - 1) == :token))
    kinds = Enum.map(effects, &elem(&1, 0))

    cond do
      :counter in kinds or :counter_unless_pays in kinds -> :counter
      :damage in kinds -> :burn
      Enum.any?(effects, &match?({:pay_any_energy, {:damage, _, _}}, &1)) -> :burn
      Enum.any?(effects, &removal?/1) -> :removal
      Enum.any?(kinds, &(&1 in [:choose_from_hand, :discard])) -> :discard
      Enum.any?(kinds, &(&1 in [:pump, :grant, :put_counters, :distribute])) -> :pump
      Enum.any?(kinds, &(&1 in [:tap, :detain, :skip_untap])) -> :tap
      :draw in kinds -> :draw
      :create_tokens in kinds or :create_tapped_tokens in kinds -> :tokens
      :gain_life in kinds -> :lifegain
      true -> :other
    end
  end

  @doc "The colour of mana each basic land type makes (305.6)."
  def land_type_colour(type), do: Map.get(@basic_land_mana, type)

  @doc "The basic land types (305.6)."
  def basic_land_types, do: Map.keys(@basic_land_mana)

  @doc """
  The colours of mana a land could give its controller: from its mana
  abilities, or for a fetch land, those of the land types it finds.
  """
  def land_colours(%__MODULE__{abilities: abilities}) do
    for ability <- abilities, colour <- ability_colours(ability), uniq: true, do: colour
  end

  defp ability_colours(%{kind: :mana, add: add}),
    do: Enum.flat_map(Map.keys(add), &Doppelgang.Mana.colours_of/1)

  defp ability_colours(%{effects: effects}) do
    for {:search_land, %{types: types}, _to} <- effects,
        types != :any,
        type <- types,
        do: land_type_colour(type)
  end

  @doc """
  Whether a permanent searches for a land: an ability on the battlefield
  that does (fetch lands, landscapes, Sakura-Tribe Elder).
  """
  def fetch?(%__MODULE__{abilities: abilities}),
    do:
      Enum.any?(abilities, fn a ->
        Enum.any?(Map.get(a, :effects, []), &match?({:search_land, _, _}, &1))
      end)

  @doc """
  The card with these creature types besides its own, if it's a creature card, in place of those it was
  given so before (613.1d).
  """
  def typed(%__MODULE__{typed: []} = card, []), do: card

  def typed(%__MODULE__{} = card, types) do
    own = card.subtypes -- card.typed
    given = if :creature in card.types, do: types -- own, else: []
    %{card | subtypes: own ++ given, typed: given}
  end

  @doc """
  A card's colours (105.2, 202.2): those of the coloured mana symbols in its cost ({C} is
  colourless),
  or for a token, the colours the effect that made it gave it (111.4).
  """
  def colours(%__MODULE__{painted: [_ | _] = painted} = card),
    do: Enum.uniq(colours(%{card | painted: []}) ++ painted)

  def colours(%__MODULE__{colours: nil, mana_cost: cost}) do
    cost
    |> Enum.flat_map(fn
      {:hybrid, a, b} -> [a, b]
      {:phyrexian, {:hybrid, a, b}} -> [a, b]
      {:phyrexian, c} -> [c]
      symbol -> [symbol]
    end)
    |> Enum.filter(&(is_atom(&1) and &1 not in [:C, :X]))
    |> Enum.uniq()
  end

  def colours(%__MODULE__{colours: colours}), do: colours

  @doc """
  The colours of mana in a cost, one entry per coloured symbol; a hybrid
  symbol counts as its first colour (for estimates of what a hand needs).
  """
  def coloured_symbols(%__MODULE__{mana_cost: cost}) do
    for symbol <- cost, not is_integer(symbol), symbol != :X do
      case symbol do
        {:hybrid, a, b} -> if is_integer(a), do: b, else: a
        {:phyrexian, {:hybrid, a, _}} -> a
        {:phyrexian, c} -> c
        colour -> colour
      end
    end
  end

  @doc "Whether mana of only these colours could pay the card's coloured symbols."
  def castable_with?(%__MODULE__{mana_cost: cost}, colours) do
    Enum.all?(cost, fn
      n when is_integer(n) -> true
      :X -> true
      {:hybrid, a, b} -> a in colours or b in colours
      {:phyrexian, _} -> true
      colour -> colour in colours
    end)
  end

  defp unconditional([]), do: []

  defp unconditional([{:if, _condition, then, otherwise} | rest]),
    do: then ++ otherwise ++ unconditional(rest)

  # "Creatures you control get +2/+2": what is done to each.
  defp unconditional([effect | rest] = effects) do
    case {team_boost(effect), unconditional(rest)} do
      {nil, ^rest} -> effects
      {nil, rest} -> [effect | rest]
      {inner, rest} -> inner ++ rest
    end
  end

  defp team_boost({:each, {_kind, [{:controller, :you} | _]}, inner}) when is_list(inner),
    do: if(Enum.any?(inner, &(elem(&1, 0) in [:pump, :grant, :put_counters])), do: inner)

  defp team_boost(_), do: nil

  # An Aura that makes what it enchants worse is removal: it shrinks it, sets it to a small
  # base size, strips its abilities or card types, or stops it attacking, blocking, untapping
  # or using abilities. One that helps is a pump.
  # What it does to what it enchants, or does while a condition holds ("as long as enchanted
  # permanent is a creature, it gets +2/+1").
  defp on_host(%{static: nil, statics: statics}),
    do: Enum.find(statics, &(&1.affects == :attached))

  defp on_host(%{static: static}), do: static

  defp aura_role(nil), do: :other

  defp aura_role(static) do
    stops = [:cant_attack, :cant_block, :cant_activate, :cant_activate_nonmana, :doesnt_untap]

    harmful? =
      Map.get(static, :power, 0) < 0 or Map.get(static, :toughness, 0) < 0 or
        Map.get(static, :loses_abilities, false) or small_base?(Map.get(static, :base)) or
        (Map.has_key?(static, :set_types) and :creature not in static.set_types) or
        Enum.any?(Map.get(static, :keywords, []), &(&1 in stops))

    if harmful?, do: :removal, else: :pump
  end

  defp small_base?({power, toughness}), do: power + toughness <= 4
  defp small_base?(_), do: false

  @doc """
  702.103b: a card cast for its bestow cost is an Aura enchantment spell
  with enchant creature, not a creature spell (and stays an Aura on the
  battlefield while attached, 702.103f). `bestowed` marks it; once it's
  anywhere else, or unattached, it's the printed card again
  (`Doppelgang.State.move/6`, `Doppelgang.Turn`).
  """
  def bestowed(%__MODULE__{} = card),
    do: %{
      card
      | types: [:enchantment],
        subtypes: [:aura],
        enchant: :creature,
        bestowed: true,
        was: was(card)
    }

  # 205.1a: without the card type it hasn't its subtypes either.
  defp not_a_creature(card),
    do: %{
      card
      | types: card.types -- [:creature],
        subtypes: Enum.reject(card.subtypes, &Doppelgang.Oracle.Words.creature_type?/1),
        was: was(card)
    }

  defp was(card), do: card.was || Map.take(card, [:types, :subtypes, :enchant])

  @doc "The card with the types bestow, impending or reconfigure took from it."
  def as_it_was(%__MODULE__{was: nil} = card), do: card

  def as_it_was(%__MODULE__{was: was} = card),
    do:
      card
      |> Map.merge(was)
      |> Map.merge(%{was: nil, bestowed: false, impended: false, reconfigured: false})

  @doc """
  The card as it is on the battlefield: without what it is only "as long as it isn't on the
  battlefield" (`elsewhere`). `Doppelgang.State.move/7` keeps a card right for its zone.
  """
  def on_battlefield(%__MODULE__{is_elsewhere: true, elsewhere: there} = card),
    do: %{
      card
      | types: card.types -- there.types,
        subtypes: card.subtypes -- there.subtypes,
        power: nil,
        toughness: nil,
        is_elsewhere: false
    }

  def on_battlefield(card), do: card

  @doc "The card as it is anywhere but on the battlefield, see `on_battlefield/1`."
  def off_battlefield(%__MODULE__{elsewhere: %{} = there, is_elsewhere: false} = card),
    do: %{
      card
      | types: card.types ++ there.types,
        subtypes: card.subtypes ++ there.subtypes,
        power: there.power,
        toughness: there.toughness,
        is_elsewhere: true
    }

  def off_battlefield(card), do: card

  @doc """
  The card as a spell cast this way: bestowed (`bestowed/1`), prototyped
  (`prototyped/1`), mutating (702.140a), or as it is.
  """
  def cast_as(card, :bestow), do: bestowed(card)
  def cast_as(card, :prototype), do: prototyped(card)
  def cast_as(card, :mutate), do: %{card | mutating: true}
  # 702.37c: cast face down, a 2/2 creature spell with nothing else to it.
  # (702.168a: one with disguise has ward {2}.)
  def cast_as(%{disguise: true} = card, :morph), do: %{face_down(card) | ward: [2]}
  def cast_as(card, :morph), do: face_down(card)

  def cast_as(%{text_changed: changed} = card, kind) when is_map_key(changed, kind),
    do: %{card | spell: changed[kind]}

  def cast_as(%{spell_face: {:split, _}} = card, _method), do: half(card)
  def cast_as(card, _method), do: card

  @doc """
  709.3b: the first half of a split card, as a spell: only its own mana value and colours.
  `halved` marks it; anywhere else it's the whole card again (`Doppelgang.State.move/7`).
  """
  def half(%__MODULE__{} = card),
    do: %{on_battlefield(card) | elsewhere: nil, mana_value: nil, colours: nil, halved: true}

  @doc """
  709.5: the Room permanent `card` (its card, or it as it is now) is with these doors unlocked,
  named as its halves are: the abilities, mana cost and colours of the unlocked halves, together,
  and nothing of the locked ones. (Its name stays the first half's.)
  """
  def room(%__MODULE__{} = card, doors) do
    %{spell_face: {:split, second}} = printed = get(card.name)
    halves = for half <- [half(printed), get_any(second)], half.name in doors, do: half
    blank = %__MODULE__{}

    locked = %{
      blank
      | name: printed.name,
        types: printed.types,
        subtypes: printed.subtypes,
        supertypes: printed.supertypes,
        spell_face: printed.spell_face,
        text: printed.text,
        mana_cost: [],
        halved: true,
        doors: doors
    }

    kept =
      [:__struct__, :name, :types, :subtypes, :supertypes, :spell_face, :text, :halved] ++
        [:doors, :whole, :mana_value, :colours]

    for half <- halves,
        {key, value} <- Map.from_struct(half),
        key not in kept,
        value != Map.fetch!(blank, key),
        reduce: locked do
      room ->
        Map.update!(room, key, fn
          there when is_list(there) and is_list(value) -> there ++ value
          _ -> value
        end)
    end
  end

  @doc "The halves of a Room permanent still locked, as cards."
  def locked_doors(%__MODULE__{doors: nil}), do: []

  def locked_doors(%__MODULE__{name: name, spell_face: {:split, second}, doors: doors}),
    do: for(half <- [half(get(name)), get_any(second)], half.name not in doors, do: half)

  @doc """
  702.160a, 718.3b: a card cast prototyped has its prototype's mana cost,
  power and toughness, and the colours of that mana cost; it keeps its
  other characteristics. `prototyped` marks it; it's the printed card again
  anywhere but on the stack and the battlefield (718.4), and its copiable
  values are the prototyped ones (718.3c).
  """
  def prototyped(%__MODULE__{prototype: %{cost: cost, power: p, toughness: t}} = card),
    do: %{card | mana_cost: cost, power: p, toughness: t, colours: nil, prototyped: true}

  @doc """
  708.2a: the card as a face-down permanent, a 2/2 creature with no name, mana cost, colour,
  subtypes or abilities. The card it is is kept as `original`: it's that again as it's turned
  face up (708.8) or leaves the battlefield.
  """
  def face_down(%__MODULE__{} = card),
    do: %{token("Face-down creature") | original: card, face_down: true}

  @doc "Whether a permanent logged by this name is a face-down one."
  def face_down_name?(name), do: name == "Face-down creature"

  @doc "406.3: what a player sees of a card exiled face down that they may not look at."
  def unknown, do: %__MODULE__{name: "Face-down card", face_down: true}

  @doc """
  702.151b: an Equipment with reconfigure isn't a creature while it's
  attached to a creature; `reconfigured` marks it. Unattached, it's a
  creature again.
  """
  def reconfigured(%__MODULE__{reconfigure: false} = card, _attached?), do: card

  def reconfigured(%__MODULE__{} = card, true),
    do: %{not_a_creature(card) | reconfigured: true}

  def reconfigured(%__MODULE__{reconfigured: true} = card, false),
    do: as_it_was(card)

  def reconfigured(card, false), do: card

  @doc """
  702.176a: a permanent cast for its impending cost (`impending` is its
  number of time counters) isn't a creature as long as it has a time
  counter on it. `impended` marks it; with its last time counter removed,
  or anywhere else, it's the printed card again (`Doppelgang.State.move/6`,
  `Doppelgang.Activation.remove_counters/4`).
  """
  def impended(%__MODULE__{} = card),
    do: %{not_a_creature(card) | impended: true}

  @doc """
  205.1b: a card returned to the battlefield as a permanent of other card
  types ("it's an enchantment"): those types, its subtypes of them only
  (205.3d), and no power or toughness unless it's still a creature. `retyped`
  marks it; anywhere else it's the printed card again (`Doppelgang.State.move/6`).
  """
  def retyped(%__MODULE__{} = card, types) do
    creature? = :creature in types

    subtypes =
      if creature?,
        do: card.subtypes,
        else: Enum.reject(card.subtypes, &Doppelgang.Oracle.Words.creature_type?/1)

    %{
      card
      | types: types,
        subtypes: subtypes,
        power: if(creature?, do: card.power),
        toughness: if(creature?, do: card.toughness),
        retyped: true
    }
  end

  @doc "301.5, 303.4: an Aura or Equipment, which attaches to another permanent."
  def attachment?(%__MODULE__{subtypes: subtypes}),
    do: :aura in subtypes or :equipment in subtypes

  @doc "The card with nothing its text says (613.1f), only its characteristics."
  def without_abilities(%__MODULE__{} = card) do
    kept =
      ~w(name text supertypes types subtypes mana_cost power toughness loyalty defense colours
         mana_value back whole original painted typed)a

    struct!(__MODULE__, Map.take(card, kept))
  end

  @doc """
  Mana value (202.3): the total amount of mana in the cost, X counting 0
  (202.3e: everywhere but on the stack; see `mana_value/2`).
  """
  def mana_value(%__MODULE__{mana_value: n}) when is_integer(n), do: n

  def mana_value(%__MODULE__{mana_cost: cost}),
    do: cost |> Enum.map(&symbol_value/1) |> Enum.sum()

  @doc "202.3e: the mana value of a spell on the stack, X being the value chosen for it."
  def mana_value(%__MODULE__{mana_cost: cost} = card, x),
    do: mana_value(card) + Enum.count(cost, &(&1 == :X)) * (x || 0)

  defp symbol_value(n) when is_integer(n), do: n
  defp symbol_value(:X), do: 0
  # 202.3f: a monocolored hybrid symbol, its largest component.
  defp symbol_value({:hybrid, n, _c}) when is_integer(n), do: n
  defp symbol_value(_symbol), do: 1

  @doc """
  All abilities, intrinsic ones from basic land types first. Cards from
  `get/1` already include them.
  """
  @spec abilities(t) :: [ability]
  def abilities(%__MODULE__{abilities: abilities}), do: abilities
end
