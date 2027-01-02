defmodule Doppelgang.Casting do
  @moduledoc """
  Casting a spell (601.2) as a series of decisions. Casting starts with a
  priority action, which puts the card on the stack (601.2a): `{:cast,
  card_id}` from the hand for its mana cost, `{:flashback, card_id}`
  from the graveyard for its flashback cost (702.34), or `{:cast_with,
  card_id, method}` another way, see `options/2`.

  Then, as 601.2b–h has it:

    1. Announcements (601.2b), pending `{:announcing, player, spell_id,
       {mana, costs}, steps}`, each step asked only if it's possible:
       kicker (702.33, kind `:kicker`, `:kick` or `:no_kick`), buyback
       (702.27, kind `:buyback`, `:buyback` or `:no_buyback`), bargain
       (702.166, kind `:bargain`, `:bargain` or `:no_bargain`), how many
       times to pay replicate (702.56, kind `:replicate`, `{:replicate,
       n}`), offspring (702.175, kind `:offspring`, `{:offspring, 1 | 0}`),
       how many times to pay squad (702.157, kind `:squad`, `{:squad, n}`),
       entwine (702.42, kind `:entwine`, `:entwine` choosing every
       mode, or `:no_entwine`), the modes of a modal spell (700.2, kind `:choose_modes`,
       `{:modes, [index]}`, with escalate or spree costs for them).
    2. Targets (601.2c, kind `:target`), only for the modes chosen. An "up
       to" target may be left out, `:no_target`.
    3. Costs other than mana that need a choice (601.2h), such as
       sacrificing a creature (kind `:sacrifice`, `{:sacrifice, id}`).
    4. Mana (601.2g–h, kind `:pay`): the caster may activate mana
       abilities, and spends mana from their pool one symbol at a time.
       With delve (702.66) they may instead exile a card from their
       graveyard for each generic mana left, `{:delve, card_id}`.

  Once every cost is paid the spell is cast and the caster receives
  priority (117.3c). Pending state from targets on:
  `{:casting, player, spell_id, left, mana}`, where `left` lists the
  target requirements and cost choices still to make (see `continue/5`).

  `costs` other than mana are cost parts as for abilities
  (`Doppelgang.Activation`): `{:sacrifice_a, requirement}` and `{:life, n}`.
  """

  alias Doppelgang.{
    Activation,
    Card,
    Characteristics,
    Companion,
    Condition,
    Decision,
    Mana,
    Object,
    State,
    Target,
    TargetCost,
    Turn
  }

  # The ways to cast a card that are another of its faces: those it may be cast as wherever it
  # may be cast, and the one that's cast only from a graveyard (702.127a).
  @other_faces [:adventure, :omen, :split, :back_face]
  # (702.146a: disturb, from a graveyard; 702.162a: more than meets the eye, from the hand.)
  @faces [:aftermath, :disturb, :converted | @other_faces]

  # The ways of casting that are flashback, or like it (702.34, 702.180).
  @flashbacks [:flashback, :granted_flashback, :granted_harmonize, :harmonize]
  @other_card {:cost, :exile, :other_card}
  @food {:permanent, [{:subtype, :food}, {:controller, :you}]}

  # 702.166a: "sacrifice an artifact, enchantment, or token".
  @bargain {:permanent, [{:types_or_token, [:artifact, :enchantment]}]}

  @doc """
  Cards `p` may start casting now. 117.1a: instants, and spells with
  flash (702.8a), whenever they have priority. 302.1, 307.1: creatures and
  sorceries only in a main phase of their own turn with an empty stack.
  601.2c and 601.2h: only if they can choose every target and pay.

  `{:cast_with, card_id, method}` says how a card is cast when that isn't from the hand for its
  mana cost. A `method` is what lets them cast it, how it's cast, or both:

    * what lets them, its *basis*: `:permitted`, `:from_graveyard`, `:retrace`, `:escape`,
      `:granted_escape`, `:mayhem`, `:granted_flashback` (its own flashback cost is
      `{:flashback, card_id}`) from the graveyard; `:library_top`; `:may_play`, `:may_cast`,
      `:exile_permission`, `:from_exile`, `:foretold`, `:plotted`, `:on_adventure` from exile;
      `:free` from the hand; and `:by_effect` (paying for it), `:free`, `:suspended`,
      `:madness` or `:miracle` as something resolves (`methods/5`);
    * how, its *way*: another of its faces (`:adventure`, `:omen`, `:split`, `:back_face`,
      `:aftermath`; `:prepared` for a copy), or the kind of one of its alternative costs
      (118.9; `:evoke`, `:warp`, `:overload`, `:bestow`, `:alternative`, ..., see
      `Doppelgang.Card`): a way alone is by the card's own leave, from the hand, or the zone the
      way itself says;
    * `{basis, way}`: that way, by that leave, wherever the card is.

  With a face, the spell is that face and nothing else (709.3b, 712.8, 715.3b): that has to be a
  spell the basis is for, and costs what the basis says. An alternative cost takes the place
  of the mana cost, so goes with a basis by which that's paid (118.9a); what the basis costs
  besides is still to be paid.
  """
  def options(%State{} = s, p) do
    if prohibited?(s, p), do: [], else: cast_options(s, p)
  end

  # "Your opponents can't cast spells during your turn" (101.2: a "can't" beats a "may").
  defp prohibited?(s, p), do: prohibited?(s, p, nil, 0)

  # "... spells with mana value 3 or less": `card` with X as `x` (nil: any spell at all).
  defp prohibited?(s, p, card, x, from \\ nil) do
    # "Your opponents can't cast spells with the same mana value as that spell until your next
    # turn."
    by_effect? =
      Enum.any?(s.effects, fn
        %{plays_no_hand: true, player: ^p} ->
          from == :hand

        %{opponents_cant_cast: requirement, player: q} ->
          q != p and prohibited_spell?(card, x, requirement, from)

        _ ->
          false
      end)

    by_effect? or attacked_warder?(s, p) or prohibited_by_permanent?(s, p, card, x, from) or
      limited?(s, p, card, x) or
      cant_cast?(s, p, card, x, from)
  end

  # "Each opponent who attacked you or a planeswalker you control this turn can't cast spells."
  defp attacked_warder?(s, p) do
    Enum.any?(Characteristics.saying(s, :player_has), fn o ->
      o.controller != p and :attackers_cant_cast in o.card.player_has and
        Enum.any?(State.this_turn(s), &match?({:attack, ^p, [_ | _]}, &1))
    end)
  end

  # 101.2: "You can't cast permanent spells." (`player_has: {:cant_cast, filters}`).
  defp cant_cast?(_s, _p, nil, _x, _from), do: false

  defp cant_cast?(s, p, card, x, from) do
    Enum.any?(Characteristics.saying(s, :player_has), fn o ->
      o.controller == p and
        Enum.any?(o.card.player_has, fn
          {:cant_cast, filters} -> prohibited_spell?(card, x, {:spell, filters}, from)
          _ -> false
        end)
    end) or everyone_barred?(s, p, card, x, from)
  end

  # "Players can't cast [such] spells [from graveyards] [during combat]", "players can cast spells
  # only during their own turns" (`player_has: {:everyone, {:cant_cast, filters}}`).
  defp everyone_barred?(s, p, card, x, from) do
    Enum.any?(Characteristics.saying(s, :player_has), fn o ->
      Enum.any?(o.card.player_has, fn
        {:everyone, {:cant_cast, filters}} ->
          {when?, what} = Enum.split_with(filters, &is_atom_of_time/1)

          Enum.all?(when?, &barred_now?(s, p, card, &1)) and
            prohibited_spell?(card, x, {:spell, what}, from)

        _ ->
          false
      end)
    end)
  end

  defp is_atom_of_time(filter), do: filter in [:not_own_turn, :in_combat, :named_as_permanent]

  defp barred_now?(s, p, _card, :not_own_turn), do: s.active != p

  defp barred_now?(s, _p, _card, :in_combat),
    do:
      s.step in [
        :beginning_of_combat,
        :declare_attackers,
        :declare_blockers,
        :first_strike_damage,
        :combat_damage,
        :end_of_combat
      ]

  # (Of a permanent that's no token.)
  defp barred_now?(s, _p, card, :named_as_permanent),
    do: Enum.any?(s.battlefield, &(not &1.token and &1.card.name == card.name))

  # 101.2: "Each player can't cast more than one noncreature spell each turn" (`Card.cast_limit`).
  defp limited?(_s, _p, nil, _x), do: false

  defp limited?(s, p, card, x) do
    # (The spell being cast, whose X is asked for, isn't one before it.)
    current =
      case s.pending do
        {kind, _, id, _, _} when kind in [:announcing, :casting] -> id
        _ -> nil
      end

    Enum.any?(Characteristics.saying(s, :cast_limit), fn %{card: %{cast_limit: limits}} ->
      Enum.any?(limits, fn {n, filters} ->
        prohibited_spell?(card, x, {:spell, filters}, nil) and
          Enum.count(State.this_turn(s), fn
            {:cast, ^p, name, id} when id != current ->
              Enum.all?(filters, &Target.card_holds?(Card.get_any(name), &1))

            _ ->
              false
          end) >= n
      end)
    end)
  end

  defp prohibited_by_permanent?(s, p, card, x, from) do
    Enum.any?(Characteristics.saying(s, :opponents_cant_cast), fn
      %{card: %{opponents_cant_cast: {during, requirement}}} = o ->
        o.controller != p and (during == :always or o.controller == s.active) and
          prohibited_spell?(card, x, requirement, from)

      _ ->
        false
    end)
  end

  defp prohibited_spell?(_card, _x, :spell, _from), do: true
  defp prohibited_spell?(nil, _x, _requirement, _from), do: false

  # `from`: the zone it would be cast from.
  defp prohibited_spell?(card, x, {:spell, filters}, from),
    do:
      Enum.all?(filters, fn
        :not_from_hand -> from not in [nil, :hand, :stack]
        {:from, zones} -> from in zones
        {:max_mana_value, n} -> Card.mana_value(card, x) <= n
        {:mana_value, n} -> Card.mana_value(card, x) == n
        filter -> Target.card_holds?(card, filter)
      end)

  # What it costs besides the spell's own cost to cast `object` from the top of their library,
  # by the first permanent that lets `p` (`Card.cast_from_top`: `{spell filters, extra costs}`
  # each); nil if none does.
  defp top_permission(s, p, object) do
    with nil <- top_permission_said(s, p, object),
         %{plays_top: extra} <- plays_top(s, p),
         do: {extra}
  end

  @doc """
  "Until end of turn, you may look at the top card of your library any time and you may play cards from
  the top of your library": the effect that says so of `p`, if any.
  """
  def plays_top(s, p), do: Enum.find(s.effects, &match?(%{plays_top: _, player: ^p}, &1))

  # "Creature spells of the chosen type": the type the permanent that says so has chosen.
  defp chosen(filters, permanent),
    do:
      Enum.map(filters, &if(&1 == :chosen_type, do: {:subtype, permanent.chosen_type}, else: &1))

  defp top_permission_said(s, p, object) do
    Enum.find_value(Characteristics.saying(s, :cast_from_top), fn permanent ->
      permanent.controller == p and
        Enum.find_value(permanent.card.cast_from_top || [], fn
          {filters, extra} ->
            if Doppelgang.Target.spell?(object, chosen(filters, permanent), p), do: {extra}

          # Once during each of their turns.
          {filters, extra, :once} ->
            if s.active == p and :top not in used(s, permanent) and
                 Doppelgang.Target.spell?(object, filters, p),
               do: {extra, permanent.id}

          {filters, extra, :once_each_turn} ->
            if :top not in used(s, permanent) and Doppelgang.Target.spell?(object, filters, p),
              do: {extra, permanent.id}

          # What's cast this way gains something ("that creature enters with ...").
          {filters, extra, {:gains, gains}} ->
            if Doppelgang.Target.spell?(object, filters, p), do: {extra, {:gains, gains}}
        end)
    end)
  end

  defp cast_options(s, p) do
    from_hand =
      for object <- State.hand(s, p),
          not Card.land?(object.card),
          timely?(s, p, object.card),
          castable?(s, p, object, :normal),
          do: {:cast, object.id}

    # 702.34a: with flashback, from the graveyard for its flashback cost.
    flashback =
      for object <- State.player(s, p).graveyard,
          object.card.flashback || flashback_granted?(s, object),
          timely?(s, p, object.card),
          castable?(s, p, object, :flashback),
          do: {:flashback, object.id}

    # 702.34a: a card with flashback that gains it too may be cast for either cost.
    flashback_gained =
      for object <- State.player(s, p).graveyard,
          object.card.flashback != nil,
          flashback_granted?(s, object),
          timely?(s, p, object.card),
          castable?(s, p, object, :granted_flashback),
          do: {:cast_with, object.id, :granted_flashback}

    # 702.180a: harmonize, gained by an effect.
    harmonized =
      for object <- State.player(s, p).graveyard,
          Enum.any?(s.effects, &(Map.get(&1, :harmonize_granted) == object.id)),
          timely?(s, p, object.card),
          castable?(s, p, object, :granted_harmonize),
          do: {:cast_with, object.id, :granted_harmonize}

    # 118.9: alternative costs, each a separate way to cast it.
    alternative =
      for object <- State.hand(s, p),
          kind <- alternative_ways(s, p, object.card) ++ granted_ways(s, p, object),
          # (702.37c: face down, a land card is a creature spell.)
          kind == :morph or not Card.land?(object.card),
          timely_way?(s, p, object.card, kind),
          castable?(s, p, object, kind),
          do: {:cast_with, object.id, kind}

    # 702.138a escape, 702.81a retrace: from the graveyard; and an alternative cost the card
    # says may be used from there ("cast this card from your graveyard using its warp
    # ability").
    retrace = granted_retrace(s, p)

    from_graveyard =
      for object <- State.player(s, p).graveyard,
          method <- graveyard_methods(s, p, object, retrace),
          timely?(s, p, object.card),
          castable?(s, p, object, method),
          do: {:cast_with, object.id, method}

    from_graveyard =
      from_graveyard ++
        if(Characteristics.saying(s, :ways_given) == [],
          do: [],
          else:
            for(
              object <- State.player(s, p).graveyard,
              way <- given_ways(s, p, object, :graveyard),
              timely_way?(s, p, object.card, way),
              castable?(s, p, object, way),
              do: {:cast_with, object.id, way}
            )
        )

    # A permanent lets its controller cast some spells from the top of their library
    # (`Card.cast_from_top`).
    from_top =
      for [object | _] <- [State.player(s, p).library],
          not Card.land?(object.card),
          top_permission(s, p, object) != nil,
          timely?(s, p, object.card),
          castable?(s, p, object, :library_top),
          do: {:cast_with, object.id, :library_top}

    # A permission to cast it from the graveyard other than its own (`permission/3`).
    permitted =
      for object <- State.player(s, p).graveyard,
          not Card.land?(object.card),
          permission(s, p, object) != nil,
          timely?(s, p, object.card),
          castable?(s, p, object, :permitted),
          do: {:cast_with, object.id, :permitted}

    # 702.185c: a warped card its owner may cast from exile on a later turn; 702.143a: a
    # foretold card, for its foretell cost; a card exiled by an effect that lets its owner
    # play or cast it until the end of a turn ("exile the top card of your library; you may
    # play it this turn"). (A rebound card is cast by its trigger.)
    # The card may be another player's (108.3), with a permission for `p` (`cast_by`).
    their_hand =
      for {object, _} <- in_their_hands(s, p) ++ milled(s, p, :spell),
          not Card.land?(object.card),
          timely?(s, p, object.card),
          castable?(s, p, object, :permitted),
          do: {:cast_with, object.id, :permitted}

    from_exile =
      for q <- s.order,
          object <- State.player(s, q).exile,
          (object.cast_by || object.owner) == p,
          {method, turn} <- [object.may_cast],
          method != :rebound,
          # 305.9: a land is played, never cast.
          not Card.land?(object.card),
          may_cast_now?(s, method, turn),
          method != :plotted or sorcery_speed?(s, p),
          timely?(s, p, object.card),
          castable?(s, p, object, method),
          do: {:cast_with, object.id, method}

    # "You may cast this card from exile."
    own_from_exile =
      for object <- State.player(s, p).exile,
          object.card.cast_from_exile,
          timely?(s, p, object.card),
          castable?(s, p, object, :from_exile),
          do: {:cast_with, object.id, :from_exile}

    # A permanent lets its controller cast cards from exile during their turn
    # (`Card.exile_casting`).
    from_exile_permitted =
      for q <- s.order,
          object <- State.player(s, q).exile,
          not Card.land?(object.card),
          permission = exile_permission(s, p, object),
          permission != nil,
          timely?(s, p, object.card) or
            (Map.get(permission, :flash, false) and not only_as_sorcery?(s, p)),
          castable?(
            s,
            p,
            %{object | pay: paid_as(s, p, object, :exile_permission)},
            :exile_permission
          ),
          do: {:cast_with, object.id, :exile_permission}

    # 715.3a: an Adventurer card's Adventure, cast from the hand instead of the card; an
    # Omen likewise; and from the graveyard while an effect allows it ("you may cast it
    # from your graveyard as an Adventure until the end of your next turn", `may_cast:
    # {:adventure, turn}`). With its spell face's characteristics (715.3b).
    from_graveyard_as =
      for %{may_cast: {kind, turn}} = object <- State.player(s, p).graveyard,
          s.turn <= turn,
          do: {object, kind}

    # 702.127a: an aftermath face is cast only from a graveyard (the card's owner's).
    aftermath =
      for object <- State.player(s, p).graveyard,
          {:aftermath, name} <- [object.card.spell_face],
          timely?(s, p, Card.get(name)),
          castable?(s, p, object, :aftermath),
          do: {:cast_with, object.id, :aftermath}

    faces =
      for {object, as} <- Enum.map(State.hand(s, p), &{&1, nil}) ++ from_graveyard_as,
          {kind, name} <- [object.card.spell_face],
          kind in [:adventure, :omen, :split],
          as in [nil, kind],
          timely?(s, p, Card.get(name)),
          castable?(s, p, object, kind),
          do: {:cast_with, object.id, kind}

    # 702.146a, 702.162a: cast as its back face, for the cost its front says.
    turned =
      for {objects, way} <- [
            {State.player(s, p).graveyard, :disturb},
            {State.hand(s, p), :converted}
          ],
          %{card: %{cast_back: ^way, back: name}} = object <- objects,
          timely?(s, p, Card.get(name)),
          castable?(s, p, object, way),
          do: {:cast_with, object.id, way}

    # 712.3: the back face of a double-faced card that can be cast either way.
    backs =
      for %{card: %{back_castable: true, back: name}} = object <- State.hand(s, p),
          timely?(s, p, Card.get(name)),
          castable?(s, p, object, :back_face),
          do: {:cast_with, object.id, :back_face}

    # A copy of the spell face of a prepared permanent its caster controls.
    prepared =
      for object <- Characteristics.speakers(s),
          object.prepared,
          object.controller == p,
          {:prepare, name} <- [object.card.spell_face],
          face = Card.get(name),
          timely?(s, p, face),
          castable?(s, p, %{object | card: face}, :normal),
          do: {:cast_with, object.id, :prepared}

    # 118.9, 601.2f: a permanent lets its controller cast spells from their hand for free.
    free =
      if free_from_hand?(s, p),
        do:
          for(
            object <- State.hand(s, p),
            not Card.land?(object.card),
            free_from_hand?(s, p, object),
            timely?(s, p, object.card),
            castable?(s, p, object, :free),
            do: {:cast_with, object.id, :free}
          ),
        else: []

    from_hand ++
      flashback ++
      flashback_gained ++
      harmonized ++
      free ++
      alternative ++
      from_graveyard ++
      permitted ++
      their_hand ++
      from_top ++
      from_exile ++
      (own_from_exile -- from_exile) ++
      from_exile_permitted ++
      other_ways(s, p) ++ faces ++ backs ++ turned ++ aftermath ++ prepared
  end

  # 118.9, 709.3, 712.3, 715.3: whatever lets them cast a card lets them cast it another way.
  defp other_ways(s, p) do
    for {object, bases} <- based(s, p),
        basis <- bases,
        {basis, way} = method <- ways(s, p, object, basis),
        object = %{object | pay: paid_as(s, p, object, basis)},
        card = face(object.card, way),
        permits?(s, p, %{object | card: Card.cast_as(card, way)}, basis),
        timely_way?(s, p, card, way) or flash_permitted?(s, p, object, basis),
        castable?(s, p, object, method),
        do: {:cast_with, object.id, method}
  end

  defp flash_permitted?(s, p, object, :exile_permission) do
    permission = exile_permission(s, p, object)
    permission != nil and Map.get(permission, :flash, false) and not only_as_sorcery?(s, p)
  end

  defp flash_permitted?(_s, _p, _object, _basis), do: false

  # The cards that have another way to be cast, and what lets `p` cast each where it is (whether
  # it's for such a spell is `permits?/4`'s to say).
  defp based(s, p) do
    player = State.player(s, p)

    granted? =
      Characteristics.saying(s, :cast_for) != [] or
        Enum.any?(s.effects, &match?(%{next_spell_free: _, player: ^p}, &1))

    granted? =
      granted? or Enum.any?(Characteristics.saying(s, :ways_given), &(&1.controller == p))

    others = fn cards -> Enum.filter(cards, &(granted? or other_way?(&1.card))) end

    hand =
      if free_from_hand?(s, p),
        do: for(o <- others.(player.hand), free_from_hand?(s, p, o), do: {o, [:free]}),
        else: []

    graveyard =
      with [_ | _] = cards <- others.(player.graveyard) do
        retrace = granted_retrace(s, p)
        for o <- cards, do: {o, graveyard_bases(s, p, o, retrace)}
      end

    top = for o <- others.(Enum.take(player.library, 1)), do: {o, [:library_top]}

    exile =
      for q <- s.order, o <- others.(State.player(s, q).exile), do: {o, exile_bases(s, p, o)}

    theirs =
      for {o, _} <- in_their_hands(s, p) ++ milled(s, p, :spell),
          others.([o]) != [],
          do: {o, [:permitted]}

    hand ++ graveyard ++ top ++ exile ++ theirs
  end

  defp other_way?(%{alternative_costs: [_ | _]}), do: true
  defp other_way?(%{spell_face: {kind, _}}) when kind in @other_faces, do: true
  defp other_way?(%{back_castable: back?}), do: back?

  defp graveyard_bases(s, p, object, retrace) do
    own = graveyard_methods(s, p, object, retrace)
    gained = if flashback_granted?(s, object), do: [:flashback], else: []

    gained ++
      [:permitted | Enum.filter(own, &(&1 in [:granted_escape, :retrace, :from_graveyard]))]
  end

  defp exile_bases(s, p, object) do
    played =
      with {basis, turn} when basis in [:may_play, :may_cast, :plotted] <- object.may_cast,
           true <- (object.cast_by || object.owner) == p,
           true <- may_cast_now?(s, basis, turn),
           true <- basis != :plotted or sorcery_speed?(s, p) do
        [basis]
      else
        _ -> []
      end

    if exile_permission(s, p, object), do: played ++ [:exile_permission], else: played
  end

  # Whether what lets them cast a card is for the spell it would be.
  defp permits?(s, p, object, :permitted), do: permission(s, p, object) != nil
  defp permits?(s, p, object, :library_top), do: top_permission(s, p, object) != nil
  defp permits?(_s, _p, _object, _basis), do: true

  # The other ways to cast `object` by `basis`, `{basis, way}` each.
  defp ways(s, p, %{card: card} = object, basis) do
    costs =
      if for_mana_cost?(s, p, object, basis),
        do: (alternative_ways(s, p, card) -- [:fuse]) ++ granted_ways(s, p, object),
        else: []

    for way <- costs ++ faces(card), do: {basis, way}
  end

  defp faces(%{spell_face: {kind, _}}) when kind in @other_faces, do: [kind]
  defp faces(%{back_castable: true}), do: [:back_face]
  defp faces(_card), do: []

  defp alternative_ways(s, p, card) do
    for %{kind: kind, condition: condition} <- card.alternative_costs,
        condition?(s, p, condition),
        do: kind
  end

  # 118.9: the costs permanents of `p`'s let them cast `object` for (`Card.cast_for`), a way each:
  # `{:cast_for, permanent_id, cost, flash?}`.
  defp granted_ways(s, p, object),
    do:
      permanents_ways(s, p, object) ++
        next_free_ways(s, p, object) ++ given_ways(s, p, object, :hand)

  # "Artifact cards in your hand have warp {2}{R}", "each creature spell you cast has emerge": the way
  # `{:given, kind, cost}` (`Card.ways_given`), of a card in that zone.
  defp given_ways(s, p, %{card: card} = object, zone) do
    for o <- Characteristics.saying(s, :ways_given),
        o.controller == p,
        %{zone: ^zone, kind: kind, cost: cost, during: during} = way <- o.card.ways_given,
        kind != :miracle,
        during != :your_turn or s.active == p,
        during != :declare_blockers or condition?(s, p, :declare_blockers),
        not Card.land?(card),
        Enum.all?(way.of, &Target.card_holds?(object.card, &1)),
        cost = given_cost(card, cost),
        uniq: true,
        do: {:given, kind, cost}
  end

  @doc "702.94a: the miracle cost `card` has in `p`'s hand, its own or one it's given, or nil."
  def miracle_cost(s, p, card), do: card.miracle || given_miracle(s, p, card)

  defp given_miracle(s, p, card) do
    Enum.find_value(Characteristics.saying(s, :ways_given), fn o ->
      Enum.find_value(o.card.ways_given, fn way ->
        if o.controller == p and way.kind == :miracle and
             Enum.all?(way.of, &Target.card_holds?(card, &1)),
           do: for({:mana, mana} <- way.cost, symbol <- mana, do: symbol)
      end)
    end)
  end

  # 118.6: a card with no mana cost can't be cast for it.
  defp given_cost(%{mana_cost: []}, {:mana_cost, _}), do: nil
  defp given_cost(card, {:mana_cost, parts}), do: [{:mana, card.mana_cost} | parts]
  defp given_cost(_card, cost), do: cost

  defp permanents_ways(s, p, %{card: card} = object) do
    for o <- Characteristics.saying(s, :cast_for),
        %{cost: cost, of: filters} = said <- o.card.cast_for,
        # "With mana value X or less, where X is the number of time counters on ~".
        filters =
          if(kind = said[:counters],
            do: [{:max_mana_value, Map.get(o.counters, kind, 0)} | filters],
            else: filters
          ),
        o.controller == p or said[:who] == :everyone,
        said[:during] != :your_turn or s.active == p,
        said[:during] != :first_of_their_turn or (s.active == p and none_cast?(s, p)),
        not Card.land?(card),
        said.from == nil or match?({_, zone} when zone == said.from, State.locate(s, object.id)),
        not said.once or :cast_for not in used(s, o),
        Target.spell?(%{object | controller: p}, filters, p),
        do: {:cast_for, o.id, cost, said.flash}
  end

  defp none_cast?(s, p), do: not Enum.any?(State.this_turn(s), &match?({:cast, ^p, _, _}, &1))

  # "The next red or green creature spell you cast this turn can be cast without paying its mana
  # cost": `{:cast_for, {:effect, timestamp}, [], false}`, an alternative cost of nothing (118.9).
  defp next_free_ways(s, p, object) do
    for %{next_spell_free: filters, player: ^p, timestamp: t} <- s.effects,
        not Card.land?(object.card),
        Target.spell?(%{object | controller: p}, filters, p),
        do: {:cast_for, {:effect, t}, [], false}
  end

  # Whether a card is cast for its mana cost by this basis: an alternative cost takes its place,
  # but not another one's, such as casting it for nothing (118.9a).
  defp for_mana_cost?(s, p, object, :library_top),
    do: is_list(basis_costs(s, p, object, :library_top))

  defp for_mana_cost?(_s, _p, object, basis) when basis in [:may_play, :may_cast],
    do:
      how_paid(object.pay) in [:mana_cost, :any_type, :any_colour, :colourless_as_any] or
        match?({:more, _}, how_paid(object.pay))

  defp for_mana_cost?(_s, _p, _object, basis),
    do: basis in [:permitted, :exile_permission, :retrace, :from_graveyard, :by_effect]

  # Sneak lets it be cast in the step it's for. 601.3b: what may be cast as though it had flash
  # is the spell it would be, an Aura with bestow (702.103b).
  defp timely_way?(s, p, card, way),
    do:
      ((way in [:sneak, :with_flash] or match?({:cast_for, _, _, true}, way) or
          match?({:given, :sneak, _}, way)) and
         not only_as_sorcery?(s, p)) or
        timely?(s, p, Card.cast_as(card, way))

  defp paid_as(s, p, object, :exile_permission), do: exile_permission(s, p, object).pay
  defp paid_as(_s, _p, object, _basis), do: object.pay

  defp free_from_hand?(s, p), do: free_from_hand(s, p) != []

  # "Spells with mana value less than or equal to the number of creatures you control": only
  # those (`{:hand, {:max_mana_value, amount}}`).
  defp free_from_hand?(s, p, object) do
    Enum.any?(free_from_hand(s, p), fn
      {_o, :hand} ->
        true

      # "You may cast Dragon spells without paying their mana costs."
      {_o, {:hand, {:spell, filters}}} ->
        Target.spell?(object, filters, p)

      {o, {:hand, {:max_mana_value, amount}}} ->
        Card.mana_value(object.card) <= Doppelgang.Resolution.amount_for(s, p, o, amount)
    end)
  end

  defp free_from_hand(s, p) do
    for o <- Characteristics.saying(s, :free_casts),
        o.controller == p,
        from <- o.card.free_casts,
        from == :hand or match?({:hand, _}, from),
        do: {o, from}
  end

  # `{basis, way}` of any method.
  defp parts({basis, way}), do: {basis, way}
  defp parts(way) when way in @faces, do: {nil, way}
  defp parts(basis), do: {basis, nil}

  @doc "The card with only the face it's cast as, by a way of casting it (or a method)."
  def face(card, {_basis, way}), do: face(card, way)
  def face(%{spell_face: {kind, name}}, kind) when kind in @faces, do: Card.get(name)

  def face(%{back: name}, way) when way in [:back_face, :disturb, :converted],
    do: Card.get(name)

  def face(card, _way), do: card

  @doc """
  The methods (`options/2`) by which `p` could cast `object` now as an effect has them cast it
  (608.2g) by `basis`: the card as it is, and its other faces and alternative costs. `fits?` is
  whether the effect is for such a spell, an object with the card as it's cast.
  """
  def methods(s, p, object, basis, fits? \\ fn _spell -> true end) do
    others = if basis in [:by_effect, :free, :suspended], do: ways(s, p, object, basis), else: []

    # 307.5, 101.2: not for a player who can cast spells only when they could cast a sorcery.
    if only_as_sorcery?(s, p),
      do: [],
      else:
        for(
          method <- [basis | others],
          card = face(object.card, method),
          not Card.land?(card),
          fits?.(%{object | card: cast_as(card, method), controller: p}),
          castable?(s, p, object, method),
          do: method
        )
  end

  defp cast_as(card, {_basis, way}), do: Card.cast_as(card, way)
  defp cast_as(card, _basis), do: card

  # 715.4: a card on an adventure may be cast from exile whenever it could be otherwise.
  defp may_cast_now?(_s, :on_adventure, _turn), do: true

  defp may_cast_now?(s, method, until) when method in [:may_play, :may_cast],
    do: State.open?(s, until)

  defp may_cast_now?(s, _method, turn), do: s.turn > turn

  @doc """
  Lands in exile `p` may play now (`{:play_exiled_land, card_id}`, 305.2: as
  their land play): cards exiled by an effect that lets them
  play it this turn or until the end of a later one (`may_cast:
  {:may_play, turn}`).
  """
  def exiled_lands(%State{} = s, p) do
    permitted =
      for q <- s.order,
          object <- State.player(s, q).exile,
          play = land_play(object, :play_exiled_land),
          exile_permission(s, p, object) != nil,
          do: play

    # (715.3d: a card exiled as its Adventure resolved may be played, if it's a land.)
    played =
      for q <- s.order,
          %{may_cast: {method, until}} = object <- State.player(s, q).exile,
          method in [:may_play, :on_adventure],
          (object.cast_by || object.owner) == p,
          method == :on_adventure or State.open?(s, until),
          play = land_play(object, :play_exiled_land),
          do: play

    Enum.uniq(played ++ permitted)
  end

  @doc """
  Playing a card as a land from where it is: `{kind, id}` for one whose front face is a land,
  `{:play_land_back, id}`, whatever the zone, for one whose back face is (712.2); else nil.
  """
  def land_play(%{card: card, id: id}, kind) do
    cond do
      Card.land?(card) -> {kind, id}
      card.modal_face != nil -> {:play_land_back, id}
      true -> nil
    end
  end

  # What a permanent of `p`'s lets them play from exile this turn ("during your turn, you may
  # play cards you don't own with stash counters on them from exile"): its
  # `Card.exile_casting`, if `object` is such a card.
  #
  # "You may cast the exiled card" (`linked`, 607.2a): the cards that permanent's ability exiled,
  # on any turn, when their kind may be cast (a land among them isn't played).
  # (Of those linked, `of` those card filters, `owned` by its controller, exiled `this_turn`, `during`
  # their turn, `once` each turn, with mana value `max` at most, as though with `flash`, and `lands`
  # played; `extra` what else casting it costs.)
  defp exile_permission(s, p, object) do
    Enum.find_value(Characteristics.saying(s, :exile_casting), fn o ->
      case o.card.exile_casting do
        # "Cards you own in exile with croak counters on them" (`linked: false`).
        %{linked: linked?} = permission ->
          if o.controller == p and
               if(linked?,
                 do: linked?(s, o, object),
                 else: Map.get(object.counters, permission.counter, 0) > 0
               ) and
               allowed?(s, p, o, object, permission),
             do: Map.put(permission, :by, o.id)

        %{counter: kind, not_owned: not_owned} = permission ->
          if s.active == p and o.controller == p and Map.get(object.counters, kind, 0) > 0 and
               (not not_owned or object.owner != p),
             do: permission

        _ ->
          nil
      end
    end)
  end

  defp linked?(s, o, object),
    do: Enum.any?(get_in(s.exiled_by, [o.id, :cards]) || [], fn {_, id} -> id == object.id end)

  defp allowed?(s, p, o, object, permission) do
    card = object.card

    (not Card.land?(card) or Map.get(permission, :lands, false)) and
      (permission[:during] != :your_turn or s.active == p) and
      (not Map.get(permission, :owned, false) or object.owner == p) and
      (not Map.get(permission, :this_turn, false) or object.moved == s.turn) and
      (not Map.get(permission, :once, false) or :exile not in used(s, o)) and
      Target.spell?(%{object | controller: p}, Map.get(permission, :of, []), p, s) and
      (permission[:max] == nil or
         Card.mana_value(card) <= Doppelgang.Resolution.amount_for(s, p, o, permission.max))
  end

  # Permissions to cast a spell from `p`'s graveyard other than the card's own, one spell
  # each: a permanent's of theirs, once during each of their turns ("once during each of
  # your turns, you may cast a permanent spell with mana value 2 or less from your
  # graveyard", unused this turn), and an effect's ("you may cast a creature spell from
  # your graveyard this turn", `%{graveyard_cast: type, player: p}` among the effects).
  defp permission(s, p, object) do
    cond do
      Enum.any?(in_their_hands(s, p), fn {o, _} -> o.id == object.id end) ->
        :their_hand

      by = Enum.find_value(milled(s, p, :spell), fn {o, by} -> o.id == object.id && by end) ->
        {:milled, by}

      true ->
        graveyard_permission(s, p, object)
    end
  end

  @doc """
  "During each of your turns, you may play a land and cast a spell from among cards in graveyards that were
  put there from libraries this turn" (`Card.player_has` `:plays_milled`): those cards, in any graveyard,
  with the permanent of `p`'s that lets them and hasn't yet this turn for this `use` (`:land`, `:spell`).
  """
  def milled(s, p, use), do: milled_by(s, p, use) ++ milled_for_one(s, p, use)

  # "Until end of turn, you may cast a spell from among those cards", of cards an effect milled
  # (`%{milled_cast: ids, player: p}`): one, and the effect is gone.
  defp milled_for_one(s, p, :spell) do
    for %{milled_cast: ids, player: ^p, timestamp: at} <- s.effects,
        {_, player} <- s.players,
        o <- player.graveyard,
        o.id in ids,
        not Card.land?(o.card),
        do: {o, {:effect, at}}
  end

  defp milled_for_one(_s, _p, _use), do: []

  defp milled_by(s, p, use) do
    with true <- s.active == p,
         by when by != nil <-
           Enum.find(Characteristics.saying(s, :player_has), fn o ->
             o.controller == p and :plays_milled in o.card.player_has and
               {:milled, use} not in used(s, o)
           end) do
      ids = for {:graveyard_card, :enter, _, :library, _, id} <- State.this_turn(s), do: id

      for {_, player} <- s.players, o <- player.graveyard, o.id in ids, do: {o, by.id}
    else
      _ -> []
    end
  end

  @doc "Notes that a permission of permanent `id` (`milled/3`) was used this turn."
  def milled_used(s, {:effect, at}, _use),
    do: %{
      s
      | effects: Enum.reject(s.effects, &(is_map_key(&1, :milled_cast) and &1.timestamp == at))
    }

  def milled_used(s, id, use), do: use_permission(s, id, {:milled, use})

  # "Until end of turn, you may cast creature spells from your graveyard by foraging in addition to paying
  # their other costs": an effect's permission, as a permanent's is (`Card.graveyard_casting`), if no other
  # lets them.
  defp graveyard_permission(s, p, object) do
    with nil <- given_permission(s, p, object) do
      Enum.find_value(s.effects, fn
        %{graveyard_casting: said, player: ^p} -> permits?(said, object.card) && {:said, said}
        _ -> nil
      end)
    end
  end

  @doc """
  "You may play lands and cast spells from that player's hand this turn": the cards in others' hands `p` may
  play, `{object, owner}` each.
  """
  def in_their_hands(s, p) do
    for %{plays_from_hand: q, player: ^p} <- s.effects, o <- State.hand(s, q), do: {o, q}
  end

  defp given_permission(s, p, %{card: card} = object) do
    case Enum.find_index(s.effects, &permits?(&1, p, object)) do
      nil ->
        Enum.find_value(permissions(s, p), fn o ->
          with true <- permits?(o.card.graveyard_casting, card),
               key when key != nil <- permission_key(o.card.graveyard_casting, card, used(s, o)) do
            {:permanent, o.id, key}
          else
            _ -> nil
          end
        end)

      i ->
        {:effect, i}
    end
  end

  # "Target instant or sorcery card in your graveyard gains flashback until end of turn."
  defp flashback_granted?(s, object),
    do: Enum.any?(s.effects, &(Map.get(&1, :flashback_granted) == object.id))

  defp permissions(s, p) do
    for o <- Characteristics.saying(s, :graveyard_casting),
        s.active == p or Map.get(o.card.graveyard_casting, :any_turn, false),
        o.controller == p,
        do: o
  end

  # What a permanent's permission was used for this turn (`Object.permission_used`).
  defp used(s, %{permission_used: {turn, used}}) when turn == s.turn, do: used
  defp used(_s, _o), do: []

  # What using the permission for `card` spends: `:any` for a permission used once each turn,
  # for one used once for each permanent type ("a permanent spell of each permanent type"),
  # the first of the card's permanent types not yet used (the choice among several isn't
  # offered); nil if there's none left.
  defp permission_key(%{once: nil}, _card, _used), do: :any
  defp permission_key(%{once: :turn}, _card, used), do: if(:any in used, do: nil, else: :any)

  defp permission_key(%{once: :each_type}, card, used),
    do:
      Enum.find(
        [:artifact, :creature, :enchantment, :planeswalker, :battle],
        &(&1 in card.types and &1 not in used)
      )

  # "You may cast target Zombie creature card from your graveyard this turn": that card.
  defp permits?(%{graveyard_cast: any, player: p}, p, _object) when any in [:any, :any_spell],
    do: true

  defp permits?(%{graveyard_cast: {:card, id}, player: p}, p, object), do: object.id == id
  defp permits?(%{graveyard_cast: type, player: p}, p, %{card: card}), do: type in card.types
  defp permits?(_effect, _p, _object), do: false

  defp permits?(%{type: type, max: max}, card),
    do:
      (type == :any or (is_list(type) and Enum.any?(type, &(&1 in card.types))) or
         (type == :permanent and Card.permanent?(card)) or type in card.types or
         type_fits?(type, card)) and
        Card.mana_value(card) <= max

  defp type_fits?({:fits, filters}, card), do: Enum.all?(filters, &Target.card_holds?(card, &1))
  defp type_fits?({:all, types}, card), do: Enum.all?(types, &(&1 in card.types))
  defp type_fits?(_type, _card), do: false

  defp graveyard_methods(s, p, %{card: card} = object, retrace) do
    retrace? = card.retrace or {:card, object.id} in retrace

    # Mayhem: if its owner discarded it this turn (the card in the graveyard is the one
    # discarded, 400.7).
    # ("Each nonland card in your graveyard has mayhem", for its mana cost.)
    mayhem? =
      (card.mayhem != nil or
         (Characteristics.saying(s, :player_has) != [] and not Card.land?(card) and
            State.player_has?(s, p, :graveyard_mayhem))) and
        Enum.member?(State.this_turn(s), {:discard, p, card.name, object.id})

    if(card.beam_up, do: [:beam_up], else: []) ++
      if(granted_beam(s, p, card), do: [:granted_beam_up], else: []) ++
      if(card.escape, do: [:escape], else: []) ++
      if(card.harmonize, do: [:harmonize], else: []) ++
      if(granted_escape(s, p, object), do: [:granted_escape], else: []) ++
      if(mayhem?, do: [:mayhem], else: []) ++
      if(retrace?, do: [:retrace], else: []) ++
      for(
        kind <- card.from_graveyard_with,
        card.from_graveyard_if == nil or Condition.holds?(s, card.from_graveyard_if, p),
        do: if(kind == :normal, do: :from_graveyard, else: kind)
      )
  end

  # The permanent of `p`'s that gives instants and sorceries in their graveyard beam me up
  # (`Card.graveyard_beam`), or nil.
  defp granted_beam(s, p, card) do
    if (Card.instant?(card) or Card.sorcery?(card)) and s.active == p and
         s.step in [:main1, :main2],
       do: Enum.find(Characteristics.saying(s, :graveyard_beam), &(&1.controller == p))
  end

  # What casting `object` with the escape a permanent of `p`'s gives it costs besides its mana
  # cost, or nil (`Card.graveyard_escape`).
  defp granted_escape(s, p, object) do
    Enum.find_value(Characteristics.saying(s, :graveyard_escape), fn o ->
      with true <- o.controller == p,
           %{of: requirement, extra: extra} <- o.card.graveyard_escape,
           true <- {:card, object.id} in Target.candidates(s, requirement, p, nil, nil) do
        extra
      else
        _ -> nil
      end
    end)
  end

  # 702.81a: Six, "During your turn, nonland permanent cards in your graveyard have retrace".
  defp granted_retrace(s, p) do
    granted =
      for(
        o <- Characteristics.saying(s, :graveyard_retrace),
        o.controller == p,
        do: o.card.graveyard_retrace
      ) ++
        for %{graveyard_retrace: retrace, player: ^p} <- s.effects, do: retrace

    for {during, requirement} <- granted,
        during == :always or s.active == p,
        card <- Target.candidates(s, requirement, p, nil, nil),
        do: card
  end

  @doc """
  Special actions that exile a card from the hand for a cost, to be cast
  on a later turn. 702.143a: foretelling (116.2h): during their turn, a
  player with priority may pay {2} and exile a card with foretell from
  their hand face down, `{:foretell, card_id}`. 702.170a: plotting
  (116.2k): as a sorcery, pay its plot cost and exile it face up, `{:plot,
  card_id}`; 702.170d: it may be cast as a sorcery on a later turn without
  paying its mana cost.
  """
  def foretell_options(%State{} = s, p) do
    # 702.62a: suspend, a special action whenever the card could be cast.
    suspend =
      for o <- State.hand(s, p),
          {_, cost} <- [o.card.suspend],
          timely?(s, p, o.card),
          Mana.affordable?(s, p, cost),
          do: {:suspend, o.id}

    # 116.2b, 701.34e: a manifested creature card is turned face up for its mana cost whenever
    # its controller has priority. (X is 0: nothing looks at it.)
    face_up =
      for o <- Characteristics.speakers(s),
          o.card.face_down,
          o.controller == p,
          {action, cost} <- face_up_ways(s, o),
          may_turn_face_up?(s, o),
          Mana.affordable?(Mana.special(s, o, :face_up), p, cost),
          uniq: true,
          do: action

    # (For a cost besides mana.)
    face_up =
      face_up ++
        for o <- Characteristics.speakers(s),
            o.card.face_down,
            o.controller == p,
            {:turn_face_up, o.id} not in face_up,
            may_turn_face_up?(s, o),
            Activation.face_up?(s, p, o),
            do: {:turn_face_up, o.id}

    suspend ++ face_up ++ foretell_options_on_turn(s, p)
  end

  @doc """
  702.139a, 116.2g: any time they could cast a sorcery, a player may pay {3} to put their
  companion from outside the game into their hand, `{:take_companion, card_id}`. Once: it
  isn't outside any more.
  """
  def companion_options(%State{} = s, p) do
    for o <- State.player(s, p).companion,
        sorcery_speed?(s, p),
        Mana.affordable?(s, p, Companion.cost()),
        do: {:take_companion, o.id}
  end

  @doc """
  Whether a face-down permanent can be turned face up at all ("can't be turned face up", itself or
  as an opponent says on their own turn).
  """
  def may_turn_face_up?(s, o),
    do:
      not Characteristics.has?(s, o, :cant_turn_face_up) and
        not (s.active != o.controller and
               State.player_has?(s, s.active, :others_stay_face_down))

  # The ways to turn a permanent face up, each with its cost: 702.37e, 702.168c: a card with morph or
  # disguise for that cost, and a creature card put there face down by an effect for its mana cost
  # too (701.40b, 701.58b). `{:turn_face_up, id, x}` with X in the cost.
  defp face_up_ways(s, %{id: id, card: %{original: %Card{} = card}} = o) do
    morph =
      with [_ | _] = cost <- card.morph do
        less = if card.morph_less, do: face_up_less(s, o, card.morph_less), else: 0
        cost = Mana.reduce_generic(cost, less)

        if :X in cost,
          do:
            for(
              x <- face_up_most(s, o, cost)..0//-1,
              do: {{:turn_face_up, id, x}, with_x(cost, x)}
            ),
          else: [{{:turn_face_up, id}, cost}]
      else
        _ -> []
      end

    # A creature card put there face down, for its mana cost too, if it has one (118.6).
    mana =
      if card.mana_cost != [] and Card.creature?(card) and not o.cast,
        do: [{{:turn_face_up, id}, with_x(card.mana_cost, 0)}],
        else: []

    morph ++ mana
  end

  defp face_up_ways(_s, _object), do: []

  defp face_up_less(s, o, {:amount, amount}),
    do: Doppelgang.Resolution.amount_for(s, o.controller, o, amount)

  # The largest X its controller could pay.
  defp face_up_most(s, o, cost) do
    s = Mana.special(s, o, :face_up)

    Enum.find(30..0//-1, 0, &Mana.affordable?(s, o.controller, with_x(cost, &1)))
  end

  # 601.2f: "Plotting cards from your hand costs {2} less.": generic mana only.
  defp plot_cost(s, p, cost) do
    less =
      Enum.sum(
        for o <- Characteristics.saying(s, :plot_for_less),
            o.controller == p,
            do: o.card.plot_for_less || 0
      )

    {cost, _} =
      Enum.map_reduce(cost, less, fn
        n, left when is_integer(n) -> {max(n - left, 0), max(left - n, 0)}
        symbol, left -> {symbol, left}
      end)

    Enum.reject(cost, &(&1 == 0))
  end

  defp foretell_options_on_turn(%State{} = s, p) do
    if s.active == p do
      foretell =
        for o <- State.hand(s, p),
            o.card.foretell,
            Mana.affordable?(s, p, [2]),
            do: {:foretell, o.id}

      plot =
        for o <- State.hand(s, p),
            o.card.plot,
            sorcery_speed?(s, p),
            Mana.affordable?(s, p, plot_cost(s, p, o.card.plot)),
            do: {:plot, o.id}

      # "The top card of your library has plot", for its mana cost.
      from_top =
        for [o | _] <- [State.player(s, p).library],
            not Card.land?(o.card),
            sorcery_speed?(s, p),
            Enum.any?(
              Characteristics.saying(s, :plots_from_top),
              &(&1.controller == p and &1.card.plots_from_top)
            ),
            not Enum.member?(o.card.mana_cost, :X),
            Mana.affordable?(s, p, o.card.mana_cost),
            do: {:plot, o.id}

      # 709.5e, 116.2: a locked door is unlocked for its mana cost, as a sorcery.
      unlock =
        for o <- rooms(s, p),
            half <- Card.locked_doors(o.card),
            Mana.affordable?(Mana.special(s, o, :unlock_door), p, unlock_cost(s, p, half)),
            do: {:unlock_door, o.id, half.name}

      foretell ++ plot ++ from_top ++ unlock
    else
      []
    end
  end

  defp rooms(s, p) do
    rooms = for o <- s.battlefield, o.card.doors != nil, o.controller == p, do: o
    if rooms != [] and sorcery_speed?(s, p), do: rooms, else: []
  end

  defp condition?(_s, _p, nil), do: true

  # Sneak: during its caster's declare blockers step, which also lets a creature be cast
  # then.
  defp condition?(s, p, :declare_blockers), do: s.step == :declare_blockers and s.active == p

  # 702.137a: spectacle, "if an opponent lost life this turn".
  defp condition?(s, p, :opponent_lost_life), do: State.opponent_lost_life?(s, p)

  defp condition?(s, p, condition), do: Condition.holds?(s, condition, p)

  # 601.2c: for a modal spell, some choice of modes whose targets can all be chosen and
  # whose costs (escalate, spree) can be paid.
  @doc "Whether `p` could choose every target and pay every cost to cast this card this way."
  # As another face, that's all it is: it costs what the basis says.
  def castable?(s, p, object, way) when way in @faces,
    do: castable?(s, p, %{object | card: face(object.card, way)}, :normal)

  def castable?(s, p, object, {basis, way}) when way in @faces,
    do: castable?(s, p, %{object | card: face(object.card, way)}, basis)

  # 601.2b: "sacrifice a creature or pay {3}{B}": castable if it is with either one (its mana
  # is added whatever the spell is cast for, `total_cost/6`).
  def castable?(s, p, %{card: %{additional_either: either, additional_each: each} = card} = o, m)
      when either != nil or each != nil do
    s
    |> alternatives(p, card, o.id)
    |> Enum.any?(fn alternative ->
      costs = card.additional_costs ++ alternative
      card = kicks(card, alternative != [])
      card = %{card | additional_either: nil, additional_each: nil, additional_costs: costs}
      castable?(s, p, %{o | card: card}, m)
    end)
  end

  # 702.119a: with some permanent to sacrifice that leaves the reduced cost payable.
  def castable?(s, p, %{card: card} = object, method)
      when method == :emerge or (is_tuple(method) and elem(method, 1) == :emerge) or
             (is_tuple(method) and is_tuple(elem(method, 1)) and
                elem(elem(method, 1), 0) == :given and elem(elem(method, 1), 1) == :emerge) do
    from = with {_, zone} <- State.locate(s, object.id), do: zone
    {mana, costs} = total_cost(s, p, object, method, from, basis_costs(s, p, object, method))

    can_pay?(s, p, costs, nil, object.id) and
      enough_targets?(s, p, Card.targets(card), nil, card) and
      Enum.any?(costs, fn
        {:emerge_a, r} -> emerged(s, p, r, nil, mana) != []
        _ -> false
      end)
  end

  # 118.6: a card with no mana cost can't be cast for it.
  def castable?(_s, _p, %{card: %{mana_cost: [], turned_cost: nil}}, method)
      when method in [:normal, :may_play, :may_cast, :by_effect, :permitted, :library_top] or
             method in [:exile_permission, :retrace, :from_graveyard, :granted_escape] or
             method in [:granted_flashback, :granted_harmonize, :granted_beam_up],
      do: false

  # Nor has it a flashback cost, given flashback by an effect.
  def castable?(_s, _p, %{card: %{mana_cost: [], flashback: nil}}, :flashback), do: false

  def castable?(s, p, %{card: card} = object, method) do
    besides = basis_costs(s, p, object, method)
    {basis, way} = parts(method)
    card = Card.cast_as(card, way || basis)

    from =
      case State.locate(s, object.id) do
        {_, zone} -> zone
        nil -> nil
      end

    s = if from == :exile, do: %{s | casting_from: :exile}, else: s

    # What lasts until it's cast from exile is over by then (601.2a).
    s = if from == :exile, do: State.cast_from_exile(s, object.id), else: s

    # 601.2a: a card cast from the graveyard is on the stack as its costs are paid (not
    # there to delve).
    graveyard = State.player(s, object.owner).graveyard

    s =
      if Enum.any?(graveyard, &(&1.id == object.id)),
        do:
          State.update_player(
            s,
            object.owner,
            &%{&1 | graveyard: Enum.reject(graveyard, fn o -> o.id == object.id end)}
          ),
        else: s

    {mana, costs} = total_cost(s, p, %{object | card: card}, method, from, besides)
    # 601.2f: as cheaply as it can be, with a target that makes it cost less.
    mana = taken_off(mana, cheapest_by_target(s, p, card))

    # 702.180a: with the best creature there is to tap (which then can't make mana for it).
    {s, mana} =
      if method in [:granted_harmonize, :harmonize] and not affordable?(s, p, card, mana) do
        helps = for id <- harmonizing(s, p), do: harmonized(s, id, mana)
        Enum.find(helps, {s, mana}, fn {s, mana} -> affordable?(s, p, card, mana) end)
      else
        {s, mana}
      end

    # Its costs in life are paid before its mana, so sources that cost life have what's left.
    after_life = less_life(s, p, costs)

    x? = :X in mana or x_costs?(costs)

    not (x? and prohibited?(s, p, card, 0, from) and not prohibited?(s, p, card, 0)) and
      (x? or not prohibited?(s, p, card, 0, from)) and
      helped_pay?(s, p, card, with_x_costs(costs, 0), object.id, with_x(mana, 0)) and
      beheld_spared?(s, p, object, costs, mana) and
      convoke_spared?(s, p, object, costs, mana) and
      case mode_choices(s, p, card) do
        nil ->
          if x?,
            do: x_values(s, p, card, nil, mana, :any) != [],
            # 107.3b: X is 0 for a spell cast without paying for it.
            else:
              (enough_targets?(s, p, x_targets(s, p, Card.targets(card), 0), nil, card) and
                 affordable?(after_life, p, card, mana)) or
                (kicked_targets?(s, p, card, nil) and
                   affordable?(
                     after_life,
                     p,
                     card,
                     # A promised gift's other targets come at no cost (702.174).
                     mana ++ with_x(card.kicker || [], card.x_min),
                     Card.targets(card, true)
                   ))

        choices ->
          Enum.any?(modes(s, p, card, nil, choices), fn chosen ->
            affordable?(
              after_life,
              p,
              card,
              mana ++ mode_cost(card, chosen),
              mode_targets(card, chosen)
            ) and
              can_pay?(s, p, costs ++ mode_other_costs(card, chosen), nil, object.id)
          end)
      end
  end

  # 601.2f: what casting `object` this way costs `p`, after reductions; 609.4b: with mana of
  # any type spendable on it, every mana symbol is one mana of any type (X stays X).
  # A permission to play it may say how it's paid for (`Object.pay`): without paying its
  # mana cost, or life equal to its mana value rather than its mana cost (118.9).
  defp total_cost(s, p, object, method, from, besides) do
    card = object.card
    {basis, way} = parts(method)
    pay = how_paid(Map.get(object, :pay, :mana_cost))

    {mana, other} =
      case pay do
        # 702.94a: the miracle cost a permanent gives cards in hand.
        _ when basis == :miracle and card.miracle == nil ->
          {given_miracle(s, p, card), card.additional_costs}

        _ when way != nil and way not in @faces ->
          costs(card, way)

        :free when basis in [:may_play, :may_cast, :exile_permission] ->
          costs(card, :free)

        :life when basis in [:may_play, :may_cast, :exile_permission] ->
          life_instead(card)

        # "Its owner may cast it for {2} rather than its mana cost" (118.9).
        {:instead, mana} when basis in [:may_play, :may_cast] ->
          {mana, card.additional_costs}

        _ when besides == :life_instead ->
          life_instead(card)

        _ ->
          costs(card, basis || way)
      end

    other = if is_list(besides), do: other ++ besides, else: other
    {extra, other} = split(other)
    costs = {mana ++ extra, other}

    # 601.2f: a permission's increase ("costs {2} more to cast") comes before reductions.
    costs =
      case {pay, costs} do
        {{:more, n}, {mana, other}} -> {Mana.add_generic(mana, n), other}
        _ -> costs
      end

    # (708.4: face down it's a creature spell and no more.)
    said = if method == :morph and not card.face_down, do: Card.cast_as(card, :morph), else: card
    {mana, costs} = reduced(s, p, said, costs, from)

    case pay do
      :any_type -> {Mana.any_type(mana), costs}
      :any_colour -> {Mana.any_colour(mana), costs}
      :colourless_as_any -> {Mana.colourless_as_any(mana), costs}
      _ -> {if(any_colour_for?(s, p, object), do: Mana.any_colour(mana), else: mana), costs}
    end
  end

  # "You may spend mana as though it were mana of any color to cast Case spells" (609.4b).
  defp any_colour_for?(s, p, object) do
    Enum.any?(Characteristics.saying(s, :player_has), fn o ->
      o.controller == p and
        Enum.any?(o.card.player_has, fn
          {:any_colour_for_spells, filters} ->
            Target.spell?(%{object | controller: p}, filters, p)

          _ ->
            false
        end)
    end)
  end

  # What casting it by this basis costs besides the cost it's cast for, or `:life_instead` of
  # that cost. It's asked while the card is still where it's cast from.
  defp basis_costs(s, p, object, method) do
    {basis, _way} = parts(method)

    case basis do
      :library_top -> s |> top_permission(p, object) |> top_costs()
      :granted_escape -> granted_escape(s, p, object) || []
      :beam_up -> [{:return_a, beamed()}]
      :granted_beam_up -> [{:return_a, beamed(granted_beam(s, p, object.card))}]
      # 702.81a: retrace, its mana cost and discarding a land card.
      :retrace -> [{:discard_a, :land}]
      :from_graveyard -> object.card.from_graveyard_costs
      # A permanent's permission that has an additional cost ("by paying 3 life").
      :permitted -> permitted_costs(s, p, object)
      :exile_permission -> permission_costs(exile_permission(s, p, object))
      _ -> []
    end
  end

  # What may be beamed up for a spell: a creature its caster controls, but not `except`.
  defp beamed(except \\ nil) do
    except = if except, do: [{:not_ids, [except.id]}], else: []
    {:creature, [{:controller, :you}, {:without, :cant_be_beamed} | except]}
  end

  defp top_costs(nil), do: nil
  defp top_costs(permission), do: elem(permission, 0)

  defp permission_costs(nil), do: []
  defp permission_costs(permission), do: Map.get(permission, :extra, [])

  defp permitted_costs(s, p, object) do
    case permission(s, p, object) do
      {:permanent, id, _key} -> Map.get(State.permanent(s, id).card.graveyard_casting, :extra, [])
      {:said, permission} -> Map.get(permission, :extra, [])
      _ -> []
    end
  end

  # What becomes of the spell aside (`Object.pay`).
  defp how_paid({:then_exile, _types, pay}), do: pay
  defp how_paid(pay), do: pay

  @doc """
  601.2f: the cost of a spell cast from the zone `from` after increases
  (effects on its caster this turn, and what permanents say spells cost,
  `spell_costs`) and reductions: the card's own (`cost_reductions`) and
  those permanents say. See `Doppelgang.Card`.
  """
  def reduced(s, p, card, {mana, costs}, from \\ nil) do
    # (Coloured mana it costs less is only ever for its targets, known later.)
    own =
      for {n, amount} <- card.cost_reductions, is_integer(n), do: n * reduction(s, p, amount)

    # What permanents make spells like this one cost (`Card.spell_costs`), but for its targets
    # (`Doppelgang.TargetCost`).
    changes =
      for o <- Characteristics.saying(s, :spell_costs),
          %{targets: nil} = change <- o.card.spell_costs,
          costs_for?(s, o, change, p, card, from),
          do: {o, change}

    generic =
      for {o, %{mana: nil} = change} <- changes,
          do: change.n * if(change.per, do: per_change(s, o, change.per), else: 1)

    # "Artifact spells you cast this turn cost {1} less to cast."
    generic =
      generic ++
        for %{player: ^p, spells_cost_less: {filters, n}} <- s.effects,
            Target.spell?(%Object{card: card, controller: p, owner: p}, filters, p, s),
            do: -n

    # Increases come first ("spells they cast this turn cost {2} more to cast", "spells
    # your opponents cast from graveyards or from exile cost {2} more to cast").
    more =
      Enum.sum(for %{player: ^p, spells_cost_more: n} <- s.effects, do: n) +
        Enum.sum(Enum.filter(generic, &(&1 > 0)))

    mana = if more > 0, do: Mana.add_generic(mana, more), else: mana

    # "Legendary spells you cast cost {R}{G} less to cast. This effect reduces only the amount
    # of colored mana you pay."
    # (118.7c: without that, what there's none of in the cost comes off its generic mana.)
    mana =
      for {_, %{mana: [_ | _] = less}} <- changes, reduce: mana do
        mana ->
          {generic, coloured} = Enum.split_with(less, &(&1 == :or_generic))
          left = mana -- coloured
          over = length(coloured) - (length(mana) - length(left))
          if generic == [], do: left, else: less(left, over)
      end

    # "The next spell you cast this turn costs {1} less to cast" (`next_spell_cast/2`).
    next =
      for %{player: ^p, next_spell_costs_less: less} <- s.effects,
          n = next_less(s, p, card, less),
          do: n

    n = Enum.sum(own) + Enum.sum(next) - Enum.sum(Enum.filter(generic, &(&1 < 0)))

    if adds_mana?(card),
      do: {less_of_total(mana, n), costs},
      else: {less(mana, n), costs}
  end

  # Whether a permanent's change to what spells cost (`Card.spell_costs`) is for `card`, cast by
  # `p` from the zone `from`: what's said of its caster, of the spell ("of the chosen type":
  # the type chosen for that permanent), of where it's cast from, and "the first each turn".
  defp costs_for?(s, source, change, p, card, from) do
    spell = %Object{card: card, owner: p, controller: p}

    (change.who == :everyone or change.who == :you == (source.controller == p)) and
      case change.of do
        :chosen_type ->
          source.chosen_type in card.types

        [:chosen] ->
          source.chosen_type != nil and Target.spell?(spell, [source.chosen_type], p, s)

        # A creature type.
        {:chosen_type, filters} ->
          source.chosen_type != nil and
            Target.spell?(spell, [{:subtypes, [source.chosen_type]} | filters], p, s)

        filters ->
          Target.spell?(spell, filters, p, s)
      end and
      case change.from do
        nil -> true
        {:in, zones} -> from in zones
        {:not, zone} -> from == nil or from != zone
      end and nth_this_turn?(s, p, change)
  end

  # 702.184a: a station ability on the stack, whose cost is being paid.
  defp station?(s, id),
    do: Enum.any?(s.stack, &(&1.id == id and match?(%{effects: [{:station}]}, &1.ability)))

  # "The first noncreature spell you cast each turn", "the second" (`first: 2`).
  defp nth_this_turn?(_s, _p, %{first: false}), do: true
  defp nth_this_turn?(s, p, %{first: true, of: of}), do: not cast_this_turn?(s, p, of)

  defp nth_this_turn?(s, p, %{first: n, of: of}) do
    Enum.count(State.this_turn(s), fn
      {:cast, ^p, name, id} ->
        spell = %Object{id: id, card: Card.get_any(name), owner: p, controller: p}
        Target.spell?(spell, of, p, s)

      _ ->
        false
    end) == n - 1
  end

  # "Where X is equipped creature's power": of what the permanent that says so is attached to.
  defp per_change(s, o, :host_power) do
    case State.permanent(s, o.attached_to) do
      nil -> 0
      host -> max(Characteristics.power(s, host), 0)
    end
  end

  # 702.179: "where X is your speed".
  defp per_change(s, o, :speed), do: State.player(s, o.controller).speed || 0
  defp per_change(s, o, :source_power), do: max(Characteristics.power(s, o), 0)
  defp per_change(_s, o, {:source_counters, kind}), do: Map.get(o.counters, kind, 0)
  defp per_change(s, o, per), do: reduction(s, o.controller, per)

  # Whether `p` has cast a spell with these filters this turn (one being cast isn't yet).
  # (Its name in what happened doesn't say that it was cast face down.)
  defp cast_this_turn?(s, p, [:face_down]) do
    s
    |> State.this_turn()
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.any?(&match?([{:cast, ^p, name, _}, {:cast_with, ^p, name, :morph}], &1))
  end

  defp cast_this_turn?(s, p, filters) do
    Enum.any?(State.this_turn(s), fn
      {:cast, ^p, name, _id} ->
        Target.spell?(%Object{card: Card.get_any(name), owner: p, controller: p}, filters, p, s)

      _ ->
        false
    end)
  end

  # Whether mana may be added to its cost as it's cast, for its caster's choices (601.2b).
  defp adds_mana?(card) do
    optional =
      [
        card.additional_either,
        card.additional_each,
        card.kicker,
        card.multikicker,
        card.buyback,
        card.replicate
      ] ++
        [card.offspring, card.squad, may_waterbend?(card), card.entwine, card.escalate]

    Enum.any?(optional) or match?(%{choose: c} when c in [:spree, :tiered], card.spell) or
      :arcane in card.subtypes
  end

  # Whether waterbending is an optional additional cost, rather than one to be paid (`keep`).
  defp may_waterbend?(card), do: is_map_key(card.waterbend || %{}, :tap)

  @doc """
  601.2f: a cost with {n} less generic mana. What can't be taken off before X is chosen is
  taken off X (`{:less, n}` in the cost until then, `with_x/3`).
  """
  def less(mana, n),
    do: if(:X in mana, do: less_of_total(mana, n), else: Mana.reduce_generic(mana, n))

  # 601.2f: what there's no generic mana for yet is taken off what's still to be added to the
  # cost, a kicker or X (`{:less, n}` until then).
  defp less_of_total(mana, n) do
    generic = Enum.sum(Enum.filter(mana, &is_integer/1))
    mana = Mana.reduce_generic(mana, n)
    if n > generic, do: mana ++ [{:less, n - generic}], else: mana
  end

  defp life_instead(card),
    do: {[], card.additional_costs ++ [{:life, Card.mana_value(card)}]}

  @doc "How many times a cost's reduction applies for `p` (`Card.cost_reductions`)."
  def reduction(s, p, {:graveyard_cards, types}),
    do:
      Enum.count(
        State.player(s, p).graveyard,
        &(types == :any or Enum.any?(types, fn t -> t in &1.card.types end))
      )

  def reduction(s, p, {:exile_and_graveyard_cards, types}),
    do: State.exile_and_graveyard_count(s, p, types)

  def reduction(s, p, :attacked_with),
    do:
      s
      |> State.this_turn()
      |> Enum.map(fn
        {:attack, ^p, attackers} -> length(attackers)
        _ -> 0
      end)
      |> Enum.sum()

  def reduction(s, p, {:graveyard_matching, filters}),
    do:
      Enum.count(State.player(s, p).graveyard, fn o ->
        Enum.all?(filters, &Target.card_holds?(o.card, &1))
      end)

  # 202.3: 0 with none.
  def reduction(s, p, {:greatest_mana_value, requirement}) do
    for o <- s.battlefield, Target.matches?(s, o, requirement, p), reduce: 0 do
      most -> max(most, Target.mana_value(s, o))
    end
  end

  def reduction(s, p, {:total_mana_value, requirement}) do
    for o <- s.battlefield, Target.matches?(s, o, requirement, p), reduce: 0 do
      total -> total + Target.mana_value(s, o)
    end
  end

  def reduction(s, p, {:devotion, colour}), do: Characteristics.devotion(s, p, colour)

  # 208.1: 0 with none.
  def reduction(s, p, {:greatest_toughness, requirement}) do
    for o <- s.battlefield, Target.matches?(s, o, requirement, p), reduce: 0 do
      most -> max(most, Characteristics.toughness(s, o))
    end
  end

  def reduction(s, p, {:colours_among, requirement}) do
    for(
      o <- s.battlefield,
      Target.matches?(s, o, requirement, p),
      c <- Characteristics.colours(s, o),
      uniq: true,
      do: c
    )
    |> length()
  end

  def reduction(s, p, {:different_names, requirement}),
    do: Condition.different_names(s, requirement, p)

  # Domain: the basic land types among the lands they control.
  def reduction(s, p, {:basic_land_types, :you}), do: Characteristics.domain(s, p)

  def reduction(s, p, {:count, requirement}),
    do: Enum.count(s.battlefield, &Target.matches?(s, &1, requirement, p))

  # "Costs {X} less, where X is the total power of creatures you control": a power less than 0
  # counts against the others'.
  def reduction(s, p, {:total_power, requirement}) do
    for o <- s.battlefield,
        Target.matches?(s, o, requirement, p),
        reduce: 0 do
      n -> n + Characteristics.power(s, o)
    end
    |> max(0)
  end

  def reduction(s, p, {:total_toughness, requirement}) do
    for(
      o <- s.battlefield,
      Target.matches?(s, o, requirement, p),
      do: Characteristics.toughness(s, o)
    )
    |> Enum.sum()
    |> max(0)
  end

  # "Costs {X} less, where X is the greatest power among creatures you control" (601.2f).
  def reduction(s, p, {:greatest_power, requirement}) do
    for o <- s.battlefield,
        Target.matches?(s, o, requirement, p),
        reduce: 0 do
      n -> max(n, Characteristics.power(s, o))
    end
  end

  # Not known until the targets are chosen (`target_reduction/3`).
  # "For each card you've drawn this turn".
  def reduction(s, p, {:occurrences, events}), do: Doppelgang.Triggers.happened(s, events, p, nil)

  # "For each 1 life your opponents have lost this turn."
  def reduction(s, p, :opponents_lost_life), do: Condition.opponents_lost_life(s, p)

  def reduction(_s, _p, {:if_targets, _requirement}), do: 0

  # Any other amount.
  def reduction(s, p, {:amount, amount}), do: Doppelgang.Resolution.amount_for(s, p, nil, amount)

  def reduction(s, p, {:if, condition}),
    do: if(Condition.holds?(s, condition, p), do: 1, else: 0)

  def reduction(s, p, amount), do: reduction(s, p, {:amount, amount})

  @doc """
  107.3: the values X may take as `card` is cast (`id` once it's on the
  stack): those `p` could pay for, with every target the value asks for
  ("X target creature cards", "with mana value X"). Up to 20.
  """
  def x_values(s, p, card, id, mana, how \\ :all, max \\ nil, chosen \\ nil) do
    # 601.2c: only the modes chosen have targets.
    chosen = chosen || (id && with(%{modes: modes} <- spell(s, id), do: modes))
    targets = if chosen, do: mode_targets(card, chosen), else: Card.targets(card)

    pool = s |> State.player(p) |> Map.fetch!(:mana) |> Map.values() |> Enum.sum()
    # Mana to be spent only on such a spell counts too (106.6).
    paying = Mana.spending(s, to_cast(s, p, card))
    # (What each target takes off, too, is known once they're counted below.)
    {_, per_target} = TargetCost.per_target(s, p)
    less = Enum.sum(for {:less, n} <- mana, do: n) + 20 * per_target
    helping = length(convokers(s, p, card_tap_kinds(s, p, card)))

    makes =
      pool + helping + Mana.most(Mana.units(paying, p)) + length(State.player(s, p).graveyard)

    most = min(makes + less, 20)

    most =
      cond do
        {:life_x} in card.additional_costs -> State.player(s, p).life
        x_costs?(card.additional_costs) -> 20
        true -> most
      end

    least = least_x(card, mana)

    possible? =
      &(not prohibited?(s, p, card, &1) and
          (max == nil or Card.mana_value(card, &1) <= max) and
          payable_x?(s, p, card, id, mana, &1) and
          affordable?(
            less_life(s, p, with_x_costs(card.additional_costs, &1)),
            p,
            card,
            with_x(mana, &1),
            x_targets(s, p, targets, &1)
          ) and
          enough_targets?(s, p, x_targets(s, p, targets, &1), id, card))

    # With `:any`, only whether there's one (the smallest).
    case how do
      :all -> Enum.filter(least..most//1, possible?)
      :any -> List.wrap(Enum.find(least..most//1, possible?))
    end
  end

  @doc "The state with the life these costs take paid, to see what mana could be made then."
  def less_life(s, p, costs) do
    case Enum.sum(for {:life, n} <- costs, do: n) do
      0 -> s
      n -> State.update_player(s, p, &%{&1 | life: &1.life - n})
    end
  end

  # "X can't be 0": only if X is to be paid.
  defp least_x(card, mana), do: if(:X in mana, do: card.x_min, else: 0)

  @doc "\"X damage divided ..., where X is ...\": how much there is to divide, as it's announced."
  def with_worth(s, p, source, {:divided, r, {:amount, amount}}) do
    amount = with {:as_cast, amount} <- amount, do: amount
    {:divided, r, Doppelgang.Resolution.amount_for(s, p, source, amount)}
  end

  def with_worth(_s, _p, _source, requirement), do: requirement

  @doc """
  601.2d: an ability's "divided as you choose among any number of targets" is chosen as a
  spell's is: up to that many targets (`{:any_number, requirement, n}`), then the division.
  """
  def divided_targets(requirements) do
    Enum.map(requirements, fn
      {:divided, _, :unattached_value} = divided -> divided
      {:divided, {:most, k, r}, amount} -> {:any_number, r, min(k, amount)}
      {:divided, r, amount} -> {:any_number, r, amount}
      r -> r
    end)
  end

  @doc "A cost with X as `n`: generic mana (or `n` of `colour`, \"spend only black mana on X\")."
  def with_x(cost, n, colour \\ nil) do
    if Enum.any?(cost, &(&1 == :X or (is_tuple(&1) and elem(&1, 0) == :less))),
      do: do_with_x(cost, n, colour),
      else: cost
  end

  defp do_with_x(cost, n, colour) do
    {less, cost} = Enum.split_with(cost, &(is_tuple(&1) and elem(&1, 0) == :less))

    cost =
      cost
      |> x_as(n, colour)
      |> Mana.reduce_generic(Enum.sum(for {:less, k} <- less, do: k))

    for {:less, k, least} <- less, reduce: cost do
      cost -> less_down_to(cost, k, least)
    end
  end

  @doc """
  A cost with `n` less generic mana, but "this effect can't reduce the mana in that cost to
  less than" `least` mana.
  """
  def less_down_to(cost, n, least) do
    total = cost |> Enum.map(&if(is_integer(&1), do: &1, else: 1)) |> Enum.sum()
    Mana.reduce_generic(cost, max(min(n, total - least), 0))
  end

  defp x_as(cost, n, colour) do
    Enum.flat_map(cost, fn
      :X when colour != nil -> List.duplicate(colour, n)
      :X when n == 0 -> []
      :X -> [n]
      symbol -> [symbol]
    end)
  end

  # 107.3b: "sacrifice X creatures" is a cost whose number is X (`{:sacrifice_x, requirement}`),
  # a sacrifice for each once X is chosen; so is "pay X life" (`{:life_x}`).
  defp x_costs?(costs) when is_list(costs),
    do:
      Enum.any?(
        costs,
        &(&1 in [{:life_x}, {:blight_x}] or
            match?({kind, _} when kind in [:sacrifice_x, :each_x], &1))
      )

  defp x_costs?(_costs), do: false

  @doc "107.3: whether X is chosen for what a cost choice names (\"an artifact with mana value X\")."
  def x_choice?(costs), do: Enum.any?(costs, &names_x?/1)

  @doc "Whether a cost part is X of something (`{:tap_x, requirement}`)."
  def x_many?(cost), do: match?({:x_of, _}, choice(cost))

  defp names_x?({:exile_worth, _}), do: true
  defp names_x?({:cost, :worth, {_, n, _}}), do: n == :x

  defp names_x?({_kind, {_, filters}}) when is_list(filters), do: {:mana_value, :x} in filters

  defp names_x?({:cost, _kind, {_, filters}}) when is_list(filters),
    do: {:mana_value, :x} in filters

  defp names_x?(_cost), do: false

  defp choice_with_x({:cost, :worth, {r, :x, none?}}, n), do: {:cost, :worth, {r, n, none?}}

  defp choice_with_x({:cost, kind, r} = choice, n),
    do: if(names_x?(choice), do: {:cost, kind, Target.with_x(r, n)}, else: choice)

  @doc """
  The values X may have, most first, for an ability of `source` with these cost `choices`, one of
  which names X (`x_choice?/1`): those something could be chosen for that leave it legal targets.
  """
  def x_choices(s, p, choices, targets, source) do
    case Enum.find(choices, &names_x?/1) do
      {:cost, :worth, {r, :x, _}} ->
        for n <- s |> worths(p, r, source.id) |> Enum.map(&elem(&1, 0)) |> Enum.uniq(),
            enough_targets?(s, p, x_targets(s, p, targets, n), {:source, source.id}, source.card),
            do: n

      named ->
        x_named(s, p, named, targets, source)
    end
    |> Enum.sort(:desc)
  end

  # How many of the permanents that fit are looked at together for a total mana value.
  @most_worth 9

  # Every set of one or more permanents of theirs that fit, as `{total mana value, ids}`: those that
  # are worth least as mana first.
  defp worths(s, p, r, source) do
    makers = for unit <- Mana.units(s, p), into: MapSet.new(), do: elem(unit, 0)

    s
    |> choosable(p, {:cost, :worth, {r, :x, true}}, source, nil)
    |> Enum.sort_by(&MapSet.member?(makers, &1))
    |> Enum.take(@most_worth)
    |> Enum.reduce([{0, []}], fn id, sets ->
      value = Target.mana_value(s, State.permanent(s, id))
      sets ++ for({n, ids} <- sets, do: {n + value, [id | ids]})
    end)
    |> tl()
  end

  defp x_named(s, p, named, targets, source) do
    for id <- choosable(s, p, named, source.id, nil),
        n = Target.mana_value(s, State.permanent(s, id)),
        enough_targets?(s, p, x_targets(s, p, targets, n), {:source, source.id}, source.card),
        uniq: true do
      n
    end
  end

  defp with_x_costs(costs, _n) when not is_list(costs), do: costs

  defp with_x_costs(costs, n) do
    Enum.flat_map(costs, fn
      {:sacrifice_x, r} -> List.duplicate({:sacrifice_a, r}, n)
      # "Exile X cards from your graveyard": one of a cost for each.
      {:each_x, cost} -> List.duplicate(cost, n)
      # 701.68: X -1/-1 counters on one creature of theirs (none, for 0).
      {:blight_x} when n == 0 -> []
      {:blight_x} -> [{:choose_a, {:put_counters, :m1m1, n, {:creature, [{:controller, :you}]}}}]
      {:life_x} -> [{:life, n}]
      cost -> [cost]
    end)
  end

  defp payable_x?(s, p, card, id, mana, n) do
    Enum.all?(card.additional_costs, fn
      # Without those that have to stay to make the mana for it.
      {:sacrifice_x, r} ->
        enough?(s, p, {:cost, :sacrifice, r}, n, nil, id, with_x(mana, n))

      {:each_x, cost} ->
        can_pay?(s, p, List.duplicate(cost, n), nil, id, with_x(mana, n))

      {:blight_x} ->
        n <= reduction(s, p, {:greatest_toughness, {:creature, [{:controller, :you}]}})

      # 119.4: with the other life it costs, no more than there is.
      {:life_x} ->
        State.player(s, p).life >= n

      _ ->
        true
    end)
  end

  # Target requirements once X is `n`: "X target creature cards" is `n` targets,
  # "with mana value X" is `n`; "any number of targets" (dividing damage, 601.2d) is up
  # to `n` (`{:any_number, requirement, n}`).
  defp x_targets(s, p, requirements, n) do
    requirements
    |> Enum.map(&with_worth(s, p, nil, &1))
    |> Enum.flat_map(fn
      {:x_times, r} -> List.duplicate(r, n)
      {:divided, r} -> [{:any_number, r, n}]
      {:divided, {:most, k, r}, amount} -> [{:any_number, r, min(k, amount)}]
      {:divided, r, amount} -> [{:any_number, r, amount}]
      r -> [Target.with_x(r, n)]
    end)
  end

  @doc """
  The mana and other costs of casting a card this way, before any
  optional costs: its mana cost, or for flashback (an alternative cost,
  118.9) the flashback cost; plus its additional costs (601.2b).
  """
  def costs(%{turned_cost: cost} = card, :normal) when cost != nil,
    do: {cost, card.additional_costs}

  def costs(card, :normal), do: {card.mana_cost, card.additional_costs}

  # 702.34a: a card that gains flashback ("the flashback cost is equal to that card's mana
  # cost") is cast for its mana cost.
  def costs(card, :flashback), do: alternative(card, card.flashback || [{:mana, card.mana_cost}])

  # 702.37c: {3}, whatever its own cost (the spell, face down, has none).
  def costs(_card, :morph), do: {[3], []}

  # 702.180a: a card that gains harmonize, for its mana cost.
  def costs(card, :granted_harmonize), do: alternative(card, [{:mana, card.mana_cost}])

  def costs(card, :harmonize), do: alternative(card, card.harmonize)

  def costs(card, :granted_flashback), do: alternative(card, [{:mana, card.mana_cost}])

  # For its mana cost: a warped card cast from exile; a card cast from the graveyard by its
  # own permission ("you may cast this card from your graveyard") or another's; "you may
  # play/cast that card"; a card an effect casts paying its mana cost.
  def costs(card, method)
      when method in [
             :from_exile,
             :from_graveyard,
             :library_top,
             :permitted,
             :may_play,
             :may_cast,
             :by_effect,
             :exile_permission,
             :granted_escape,
             :granted_beam_up,
             :retrace
           ],
      do: costs(card, :normal)

  # An Adventure, an Omen or a prepared spell (the card being its spell face), and a card
  # cast from exile after its Adventure: for its mana cost.
  def costs(card, method)
      when method in [
             :adventure,
             :omen,
             :split,
             :back_face,
             :aftermath,
             :disturb,
             :converted,
             :prepared,
             :on_adventure
           ],
      do: costs(card, :normal)

  # 702.138a: escape, an alternative cost from the graveyard.
  def costs(card, :escape), do: alternative(card, card.escape)
  def costs(card, :beam_up), do: alternative(card, card.beam_up)
  def costs(card, :mayhem), do: alternative(card, card.mayhem || [{:mana, card.mana_cost}])
  def costs(card, :foretold), do: {card.foretell, card.additional_costs}
  # 702.35a: madness, an alternative cost from exile.
  def costs(card, :madness), do: {card.madness, card.additional_costs}
  # 702.94a.
  def costs(card, :miracle), do: {card.miracle, card.additional_costs}
  # "Without paying its mana cost" (601.2f: its mana cost is no cost), as rebound (702.88a),
  # cascade (702.85a) and discover (701.57a) cast it, and a plotted card (702.170d).
  def costs(card, method) when method in [:free, :plotted, :suspended],
    do: {[], card.additional_costs}

  def costs(card, {:cast_for, _permanent, cost, _flash}), do: alternative(card, cost)
  def costs(card, {:given, _kind, cost}), do: alternative(card, cost)

  def costs(card, kind) do
    %{cost: cost} = Enum.find(card.alternative_costs, &(&1.kind == kind))
    alternative(card, cost)
  end

  defp alternative(card, cost) do
    {mana, other} = split(cost)
    {mana, other ++ card.additional_costs}
  end

  defp split(cost),
    do: {for({:mana, m} <- cost, x <- m, do: x), Enum.reject(cost, &match?({:mana, _}, &1))}

  # Enough different candidates for each requirement, as many as it's asked for ("up to"
  # targets needn't be chosen). Protection from the card counts (702.16b).
  defp enough_targets?(s, p, requirements, id, card) do
    enough?(s, p, requirements, id, card) and Target.relatable?(s, requirements, p, id, card)
  end

  # 702.33d: whether the targets a kicked spell has instead of its own could be chosen.
  # The answers (kicked, not kicked) that leave the spell the targets it then has.
  defp with_targets(s, p, %{card: card} = spell, more, plain) do
    kicked? = kicked_targets?(s, p, card, spell.id)

    cond do
      kicked? and not enough_targets?(s, p, Card.targets(card), spell.id, card) -> [more]
      not kicked? and match?(%{spell: %{kicked_targets: _}}, card) -> [plain]
      true -> [more, plain]
    end
  end

  defp kicked_targets?(s, p, %{spell: %{kicked_targets: targets}} = card, id),
    do: enough_targets?(s, p, targets, id, card)

  defp kicked_targets?(_s, _p, _card, _id), do: false

  @doc "Whether each of these requirements has a target of its own (601.2c), for what's `id` or `card`."
  def enough?(s, p, requirements, id, card) do
    # "Any number of target creatures" may be none (601.2c), beside other targets. (A spell with no
    # others isn't offered without any.)
    asked = Enum.reject(requirements, &match?({:any_number_of, _}, &1))

    if(asked == [], do: requirements, else: asked)
    |> Enum.reject(&Target.optional?/1)
    |> Enum.reject(&match?({:any_number, _, _}, &1))
    |> Enum.frequencies()
    |> Enum.all?(fn
      # Candidates with two different controllers (`Target`'s `{:related, :other_controller, ...}`).
      {{:related, :other_controller, _, requirement}, n} ->
        n == 1 and
          requirement
          |> then(&candidates(s, &1, p, id, card))
          |> Enum.map(fn {:permanent, o} -> State.permanent(s, o).controller end)
          |> Enum.uniq()
          |> length() >= 2

      {requirement, n} ->
        length(candidates(s, requirement, p, id, card)) >= n
    end)
  end

  @doc """
  `Card.mode_choices/1` for `p` casting `card` now: "Choose one. If you control a Wizard as
  you cast this spell, you may choose two instead."
  """
  def mode_choices(s, p, %{spell: %{choose: {:if, condition, n, m}} = spell} = card) do
    choose = if Condition.holds?(s, condition, p), do: n, else: m
    Card.mode_choices(%{card | spell: %{spell | choose: choose}})
  end

  def mode_choices(_s, _p, card), do: Card.mode_choices(card)

  # Whether paying the additional cost kicks it: whichever it is, or only the one of the ways
  # (`{:way, i}`, "if the modified creature was sacrificed").
  defp kicks?({:way, way}, i, _paid), do: i == way
  defp kicks?({:bargain, _way}, _i, _paid), do: false
  defp kicks?(kicks, _i, paid), do: kicks != false and paid == 1

  # 702.33d: the card with the targets and the choice of modes it has if its additional cost,
  # one that kicks it (`Card.additional_kicks`), is paid, or isn't.
  defp kicks(%{additional_kicks: kicks, spell: %{} = spell} = card, paid?) when kicks != false do
    spell =
      case {spell, paid?} do
        {%{kicked_targets: targets}, true} -> %{spell | targets: targets}
        _ -> spell
      end

    spell =
      case spell do
        %{choose: {:if, :kicked, n, m}} -> %{spell | choose: if(paid?, do: n, else: m)}
        _ -> spell
      end

    %{card | spell: Map.delete(spell, :kicked_targets)}
  end

  defp kicks(card, _paid?), do: card

  # Whether there are targets for it one way or the other.
  defp kicks_with_targets?(s, p, card, id, paid?) do
    card.additional_kicks == false or card.spell == nil or
      case kicks(card, paid?) do
        %{spell: %{modes: _}} = card -> modes(s, p, card, id, mode_choices(s, p, card)) != []
        card -> enough_targets?(s, p, x_targets(s, p, Card.targets(card), 0), id, card)
      end
  end

  # The choices of modes whose targets can all be chosen.
  defp modes(s, p, card, id, choices) do
    targets = Card.targets(card)

    Enum.filter(choices, fn chosen ->
      Enum.all?(chosen, fn m ->
        enough_targets?(
          s,
          p,
          Enum.map(Enum.at(card.spell.modes, m).targets, &Enum.at(targets, &1)),
          id,
          card
        )
      end)
    end)
  end

  @doc """
  701.4a: what `p` may choose to behold: the permanents they control with that subtype and the
  cards with it in their hand (but not `self`, the card being cast).
  """
  def beholdable(s, p, what, self \\ nil)

  # (Of cards in hand only: "you may reveal an Elf card from your hand".)
  def beholdable(s, p, {:reveal, filters}, self) do
    for o <- State.hand(s, p),
        o.id != self,
        Enum.any?(filters, &Target.card_holds?(o.card, &1)),
        do: o.id
  end

  # (Only revealed from the hand: any of these.)
  def beholdable(s, p, {:behold, {:reveal, subtypes}}, self) do
    for o <- State.hand(s, p),
        o.id != self,
        Enum.any?(subtypes, &(&1 in o.card.subtypes)),
        do: o.id
  end

  def beholdable(s, p, {:behold, subtype}, self) do
    for(
      o <- s.battlefield,
      o.controller == p,
      o.id != self,
      subtype in Characteristics.subtypes(s, o),
      do: o.id
    ) ++
      for o <- State.hand(s, p), o.id != self, subtype in o.card.subtypes, do: o.id
  end

  # The creature types of each creature `p` controls and each creature card in their hand.
  defp beholdable_creatures(s, p, self) do
    on_battlefield = for o <- State.creatures(s, p), do: Characteristics.subtypes(s, o)

    in_hand =
      for o <- State.hand(s, p), o.id != self, Card.creature?(o.card), do: o.card.subtypes

    for types <- on_battlefield ++ in_hand,
        type <- Enum.uniq(types),
        Doppelgang.Oracle.Words.creature_type?(type),
        do: type
  end

  @doc "Whether `p` could cast this card now: an instant or flash any time, else at sorcery speed."
  def timely?(s, p, card),
    do:
      (sorcery_speed?(s, p) or
         ((Card.instant?(card) or :flash in card.keywords or card.flash_then_sacrificed or
             flash_granted?(s, p, card)) and
            not only_as_sorcery?(s, p))) and cast_step?(s, card.cast_only) and
        cast_unless?(s, p, card.cast_only)

  # 101.2: "Each opponent can cast spells only any time they could cast a sorcery."
  defp only_as_sorcery?(s, p),
    do: Enum.any?(Characteristics.saying(s, :opponents_cast_as_sorcery), &(&1.controller != p))

  # 601.3, 506.6: "Cast this spell only before the combat damage step": any step of the turn
  # before the first combat damage step (510.4), in the first combat phase if there are more.
  # 601.3: "You can't cast this spell unless there are seven or more cards in your graveyard."
  defp cast_unless?(s, p, {:if, condition}), do: Doppelgang.Condition.holds?(s, condition, p)
  defp cast_unless?(_s, _p, _), do: true

  defp cast_step?(_s, {:if, _}), do: true
  defp cast_step?(_s, nil), do: true
  defp cast_step?(s, {:during, step}), do: s.step == step

  defp cast_step?(s, {:before, step}) do
    steps = Doppelgang.Turn.steps()
    limit = if step == :combat_damage, do: :first_strike_damage, else: step
    later = Enum.drop_while(steps, &(&1 != limit))

    s.step not in later and
      not Enum.any?(State.this_turn(s), &(match?({:step, _}, &1) and elem(&1, 1) in later))
  end

  # 702.8d, 601.3e: "you may cast green creature spells as though they had flash" (a
  # colour and a type), "you may cast sorcery spells and Dragon spells as though they had
  # flash" (types or subtypes).
  defp flash_granted?(s, p, card) do
    (card.flash_if != nil and Condition.holds?(s, card.flash_if, p)) or
      Enum.any?(
        Characteristics.saying(s, :flash_for),
        &(&1.controller == p and flash_for?(s, p, &1.card.flash_for, card))
      ) or
      Enum.any?(s.effects, fn
        %{flash_for: kinds, player: ^p} -> flash_for?(s, p, kinds, card)
        _ -> false
      end)
  end

  defp flash_for?(s, p, kinds, card) do
    Enum.any?(kinds, fn
      {:first_each_turn, type} ->
        type in card.types and not cast_this_turn?(s, p, [{:types, [type]}])

      :any ->
        true

      {:fits, filters} ->
        Enum.all?(filters, &Target.card_holds?(card, &1))

      {:type, type} ->
        type in card.types

      {:not_type, type} ->
        type not in card.types

      # The next one of this kind (`next_spell_cast/3`).
      {:next, filters} ->
        Enum.all?(filters, &Target.card_holds?(card, &1))

      {:subtype, subtype} ->
        subtype in card.subtypes

      {:coloured, colour, type} ->
        colour in Card.colours(card) and type in card.types
    end)
  end

  @doc "307.1: in a main phase of their own turn with an empty stack."
  def sorcery_speed?(s, p), do: p == s.active and s.step in [:main1, :main2] and s.stack == []

  @doc """
  Starts foretelling (`:foretell`) or plotting (`:plot`) a card: its cost is
  paid a step at a time (kind `:pay`), then it's exiled. The other special actions with a
  cost work the same way: suspending a card (`:suspend`), turning a permanent face up
  (`:face_up`), and putting a companion into the hand (`:companion`).
  """
  def start_foretell(%State{priority: p} = s, id, :foretell),
    do: %{s | pending: {:foretelling, p, id, [2], :foretell}}

  def start_foretell(%State{priority: p} = s, id, :companion),
    do: %{s | pending: {:foretelling, p, id, Companion.cost(), :companion}}

  def start_foretell(%State{priority: p} = s, id, :suspend) do
    {_, cost} = Enum.find(State.hand(s, p), &(&1.id == id)).card.suspend
    pay_foretell(%{s | pending: {:foretelling, p, id, cost, :suspend}})
  end

  def start_foretell(%State{priority: p} = s, id, :plot) do
    case Enum.find(State.hand(s, p), &(&1.id == id)) do
      %{card: card} ->
        pay_foretell(%{s | pending: {:foretelling, p, id, plot_cost(s, p, card.plot), :plot}})

      # (On top of the library, for its mana cost.)
      nil ->
        cost = hd(State.player(s, p).library).card.mana_cost
        pay_foretell(%{s | pending: {:foretelling, p, id, cost, :plot}})
    end
  end

  def start_foretell(%State{priority: p} = s, id, {:face_up, x}) do
    o = State.permanent(s, id)

    if Activation.face_up?(s, p, o),
      do: Activation.start_face_up(s, p, o),
      else: start_face_up(s, p, id, o, x)
  end

  def start_foretell(%State{priority: p} = s, id, {:unlock_door, name} = action) do
    half = Enum.find(Card.locked_doors(State.permanent(s, id).card), &(&1.name == name))
    pay_foretell(%{s | pending: {:foretelling, p, id, unlock_cost(s, p, half), action}})
  end

  defp start_face_up(s, p, id, o, x) do
    action = if x, do: {:turn_face_up, id, x}, else: {:turn_face_up, id}
    ways = for {^action, cost} <- face_up_ways(s, o), do: cost

    # (Either way it's the same: the one they can pay that takes the least mana.)
    cost =
      ways
      |> Enum.filter(&Mana.affordable?(Mana.special(s, o, :face_up), p, &1))
      |> Enum.min_by(fn cost ->
        cost |> Enum.map(&if(is_integer(&1), do: &1, else: 1)) |> Enum.sum()
      end)

    # (X is kept as the permanent's, for what it does as it's turned face up, 107.3.)
    s = if x, do: State.update_permanent(s, id, &%{&1 | x: x}), else: s
    pay_foretell(%{s | pending: {:foretelling, p, id, cost, :face_up}})
  end

  # "Unlock costs you pay cost {1} less."
  defp unlock_cost(s, p, half),
    do: Mana.reduce_generic(half.mana_cost, State.count_player_has(s, p, :unlocks_for_less))

  # 702.37b: turned face up for its megamorph cost, it has a +1/+1 counter.
  defp megamorphed(s, p, id) do
    if match?(%{card: %{megamorph: true}}, State.permanent(s, id)),
      do: State.add_counters(s, id, :p1p1, 1, p),
      else: s
  end

  # What the special action being paid for is, for mana that's only for that (106.6).
  defp paying_special(%State{pending: {:foretelling, _, id, _, action}} = s) do
    case {State.permanent(s, id), action} do
      {%{} = o, {:unlock_door, _}} -> Mana.special(s, o, :unlock_door)
      {%{} = o, :face_up} -> Mana.special(s, o, :face_up)
      _ -> s
    end
  end

  defp pay_foretell(%State{pending: {:foretelling, p, id, cost, {:unlock_door, name}}} = s) do
    if Enum.reject(cost, &(&1 == 0)) == [] do
      %{s | pending: nil}
      |> State.update_permanent(id, &%{&1 | card: Card.room(&1.card, [name | &1.card.doors])})
      |> State.event({:unlock_door, p, id, name})
      |> Map.put(:passed, MapSet.new())
      |> Turn.give_priority(p)
    else
      s
    end
  end

  # Once its cost is paid ({0} is nothing to pay, 118.5), the card is exiled.
  # 708.8: a face-down permanent has the characteristics of its card again.
  defp pay_foretell(%State{pending: {:foretelling, p, id, cost, :face_up}} = s) do
    if Enum.reject(cost, &(&1 == 0)) == [] do
      %{s | pending: nil}
      |> State.turn_face_up(p, id)
      |> megamorphed(p, id)
      |> Map.put(:passed, MapSet.new())
      |> Turn.give_priority(p)
    else
      s
    end
  end

  # 116.2g: it goes straight to the hand, a card of the game from now on.
  # 508.1h-j: attacking a player who says it costs mana (`Doppelgang.Combat`).
  defp pay_foretell(%State{pending: {:foretelling, p, _, cost, {:block, blocks}}} = s) do
    if Enum.reject(cost, &(&1 == 0)) == [],
      do: Doppelgang.Combat.blocks_paid(s, p, blocks),
      else: s
  end

  defp pay_foretell(%State{pending: {:foretelling, p, _, cost, {:attack, declared, exerted}}} = s) do
    if Enum.reject(cost, &(&1 == 0)) == [],
      do: Doppelgang.Combat.attack_paid(%{s | pending: nil, priority: nil}, p, declared, exerted),
      else: s
  end

  defp pay_foretell(%State{pending: {:foretelling, p, id, cost, :companion}} = s) do
    if Enum.reject(cost, &(&1 == 0)) == [] do
      {object, s} = State.move(%{s | pending: nil}, p, :companion, id, :hand)

      s
      |> State.update_player(p, &%{&1 | brought_in: [object.card.name | &1.brought_in]})
      |> State.event({:companion_to_hand, p, object.card.name, object.id})
      |> Map.put(:passed, MapSet.new())
      |> Turn.give_priority(p)
    else
      s
    end
  end

  defp pay_foretell(%State{pending: {:foretelling, p, id, cost, action}} = s) do
    if Enum.reject(cost, &(&1 == 0)) == [] do
      hand? = Enum.any?(State.hand(s, p), &(&1.id == id))
      zone = if hand?, do: :hand, else: :library
      {card, s} = State.move(%{s | pending: nil}, p, zone, id, :exile)

      # 702.62a: suspended with that many time counters, and not cast by permission.
      s =
        case action do
          :suspend ->
            {n, _} = card.card.suspend
            State.update_card(s, card.id, &%{&1 | counters: %{time: n}})

          _ ->
            State.may_cast(
              s,
              p,
              card.id,
              {if(action == :foretell, do: :foretold, else: :plotted), s.turn}
            )
        end

      # 702.143a, 406.3: foretold, it's exiled face down.
      s = if action == :foretell, do: State.face_down(s, card.id, [p]), else: s

      s
      |> then(&if(hand?, do: State.event(&1, {action, p, card.id}), else: &1))
      |> then(&if(action == :plot, do: State.event(&1, {:plotted, p, card.id}), else: &1))
      |> Map.put(:passed, MapSet.new())
      |> Turn.give_priority(p)
    else
      s
    end
  end

  ## Decisions

  # 115.1: "target creature of an opponent's choice": that player chooses, among what the caster may
  # target.
  def decision(%State{pending: {:casting, p, id, [{:by_opponent, r} | left], cost}} = s) do
    decision = decision(%{s | pending: {:casting, p, id, [r | left], cost}})
    %{decision | player: State.next_player(s, p)}
  end

  # 728.1: what can't be paid to its end is taken back (`:decline`).
  def decision(%State{pending: {:foretelling, p, id, cost, _}} = s) do
    paying = paying_special(s)
    options = Mana.payment_options(paying, p, cost) ++ Mana.life_steps(paying, p, cost)

    %Decision{
      player: p,
      kind: :pay,
      options: if(options == [], do: [:decline], else: options),
      context: %{foretell: id, cost: cost}
    }
  end

  def decision(%State{pending: {:announcing, p, id, costs, [step | _]}} = s) do
    spell = spell(s, id)
    {kind, options} = announcement(s, p, spell, costs, step)
    %Decision{player: p, kind: kind, options: options, context: %{spell: id}}
  end

  def decision(
        %State{pending: {:casting, p, id, [{:cost, :sacrifice, requirement} | _], cost}} = s
      ) do
    options = for o <- sacrificeable(s, p, requirement, id, cost), do: {:sacrifice, o}

    %Decision{
      player: p,
      kind: :sacrifice,
      options: options,
      context: %{spell: id, requirement: requirement}
    }
  end

  def decision(%State{pending: {:casting, p, id, [{:cost, :emerge, requirement} | _], cost}} = s) do
    %Decision{
      player: p,
      kind: :sacrifice,
      options: for(o <- emerged(s, p, requirement, nil, cost), do: {:sacrifice, o}),
      context: %{spell: id, requirement: requirement}
    }
  end

  def decision(%State{pending: {:casting, p, id, [{:cost, :crew, n} | _], _cost}} = s) do
    source = source_of(s, id)

    %Decision{
      player: p,
      kind: :tap_cost,
      options: for(o <- crew(s, p, source), do: {:tap, o.id}),
      context: %{spell: id, crew: n}
    }
  end

  def decision(%State{pending: {:casting, p, id, [{:cost, :teamwork, n} | _], cost}} = s) do
    %Decision{
      player: p,
      kind: :tap_cost,
      options: for(o <- team(s, p, n, cost), do: {:tap, o}),
      context: %{spell: id, crew: n}
    }
  end

  # "Remove a counter from this creature": the player chooses the kind.
  def decision(%State{pending: {:casting, p, id, [{:cost, :remove_counters, n} | _], _}} = s) do
    source = State.permanent(s, source_of(s, id))

    %Decision{
      player: p,
      kind: :remove_counters_cost,
      options: for({kind, m} <- Enum.sort(source.counters), m >= n, do: {:remove_counters, kind}),
      context: %{spell: id, n: n}
    }
  end

  # 701.59a: collecting evidence as a cost, a card at a time until their total mana value is
  # enough.
  def decision(%State{pending: {:casting, p, id, [{:cost, :evidence, n} | _], _cost}} = s) do
    %Decision{
      player: p,
      kind: :exile_cost,
      options: for(o <- State.player(s, p).graveyard, do: {:exile, o.id}),
      context: %{spell: id, evidence: n}
    }
  end

  # "Exile one or more other artifacts you control with total mana value X", one at a time: those that
  # with some of the others make up what's left of X, the mana still payable.
  def decision(%State{pending: {:casting, p, id, [{:cost, :worth, {r, n, none?}} | _], cost}} = s) do
    options =
      for {^n, ids} <- worths(s, p, r, source_of(s, id)),
          Mana.affordable?(s, p, cost, ids ++ List.wrap(own_cost(s, id))),
          o <- ids,
          uniq: true,
          do: {:exile, o}

    %Decision{
      player: p,
      kind: :exile_cost,
      options: if(n == 0 and not none?, do: [:done], else: []) ++ options,
      context: %{spell: id, worth: n}
    }
  end

  # Tapping, discarding, exiling or returning as a cost; tapping, exiling or returning a
  # permanent only if what's left pays the mana.
  def decision(%State{pending: {:casting, p, id, [{:cost, kind, _} = choice | _], cost}} = s)
      when kind in [:tap, :discard, :exile, :return, :choose, :remove_counter] do
    ids = s |> choosable(p, choice, source_of(s, id), nil) |> Enum.uniq()
    # With the mana that may be spent only on some things there for it (106.6).
    left = Mana.spending(s, spell(s, id))

    # The same choice may be made again after this one (tap three artifacts): those taken
    # afterwards can't make mana either.
    again = Enum.count(rest_of_choices(s, id), &(&1 == choice)) - 1
    # Those that leave the mana payable by themselves, as `enough?/7` counts them.
    others = if again > 1, do: Enum.filter(ids, &Mana.affordable?(left, p, cost, &1)), else: ids

    ids =
      if kind in [:tap, :exile, :return],
        do:
          Enum.filter(
            ids,
            &(no_mana_lost?(left, p, kind, &1, ids -- [&1], again) or
                payable_after?(left, p, cost, [&1 | own_cost(s, id)], others -- [&1], again) or
                (again == 0 and kind != :tap and spared?(s, p, spell(s, id).card, cost, &1)))
          ),
        else: ids

    ids =
      if match?({:cost, :choose, {:behold_exile, _}}, choice),
        do: Enum.filter(ids, &spared?(s, p, spell(s, id).card, cost, &1)),
        else: ids

    # A card from the hand only if what's left there pays the choices after this one.
    ids =
      case from_hand?(choice) && Enum.drop(rest_of_choices(s, id), 1) do
        [_ | _] = later ->
          Enum.filter(ids, &hand_pays?(s, p, later, source_of(s, id), nil, [&1]))

        _ ->
          ids
      end

    %Decision{
      player: p,
      kind: :"#{kind}_cost",
      options: for(o <- ids, do: {kind, o}),
      context: %{spell: id, cost: choice}
    }
  end

  # Exiling cards one at a time until there are enough card types among them, and then as
  # many more as the player likes.
  def decision(%State{pending: {:casting, p, id, [{:cost, :card_types, _} = choice | _], _}} = s) do
    {:cost, _, {n, types}} = choice
    options = for o <- choosable(s, p, choice, source_of(s, id), nil), do: {:exile, o}

    %Decision{
      player: p,
      kind: :exile_cost,
      options: options ++ if(length(types) >= n, do: [:done], else: []),
      context: %{spell: id, cost: choice}
    }
  end

  # The same of mana symbols among their costs.
  def decision(%State{pending: {:casting, p, id, [{:cost, :symbols, _} = choice | _], _}} = s) do
    {:cost, _, {_, wanted}} = choice
    options = for o <- choosable(s, p, choice, source_of(s, id), nil), do: {:exile, o}

    %Decision{
      player: p,
      kind: :exile_cost,
      options: if(wanted <= 0, do: [:done | options], else: options),
      context: %{spell: id, cost: choice}
    }
  end

  # 601.2c-d: "any number of targets", up to `n`, each different, or none.
  def decision(%State{pending: {:casting, p, id, [{:any_number, r, n} = req | later], cost}} = s) do
    spell = spell(s, id)
    among = Enum.drop(spell.targets, Target.divided_from(spell))
    options = for t <- candidates(s, r, p, id), t not in among, do: {:target, t}
    left = n - length(among)

    options =
      payable_targets(options ++ [:done], s, p, id, cost, r, [{:any_number, r, left - 1} | later])

    %Decision{
      player: p,
      kind: :target,
      options: flagbearers(s, p, id, options, later, left),
      context: %{spell: id, requirement: req}
    }
  end

  # 601.2c: "any number of target creatures": each different, as many as the caster likes.
  def decision(%State{pending: {:casting, p, id, [{:any_number_of, r} = req | later], cost}} = s) do
    spell = spell(s, id)

    options =
      for t <- candidates(s, r, p, id),
          t not in spell.targets,
          Doppelgang.Target.together?(s, r, spell.targets, t),
          do: {:target, t}

    options = payable_targets(options ++ [:done], s, p, id, cost, r, [req | later])

    %Decision{
      player: p,
      kind: :target,
      options: flagbearers(s, p, id, options, later, :any),
      context: %{spell: id, requirement: req}
    }
  end

  # 601.2d: dividing damage as it's cast, at least 1 to each target: how much the next
  # target gets (the last gets what's left).
  def decision(%State{pending: {:casting, p, id, [{:divide, left} | _], _}} = s) do
    spell = spell(s, id)
    from = Target.divided_from(spell)
    after_this = undivided(spell) - 1
    options = for n <- 1..(left - after_this)//1, do: {:divide, n}

    %Decision{
      player: p,
      kind: :divide,
      options: options,
      context: %{spell: id, target: Enum.at(spell.targets, from + length(spell.division))}
    }
  end

  # 601.2c: "two target creatures" are two different creatures: a target already chosen for
  # the same requirement isn't offered again.
  def decision(%State{pending: {:casting, p, id, [requirement | later], cost}} = s) do
    options =
      s
      |> target_options(p, id, requirement)
      |> payable_targets(s, p, id, cost, requirement, later)

    %Decision{
      player: p,
      kind: :target,
      options: flagbearers(s, p, id, options, later),
      context: %{spell: id, requirement: unwrap(requirement)}
    }
  end

  # Only steps that leave the rest of the cost payable (`Mana.payment_options/4`).
  def decision(%State{pending: {:casting, p, id, [], cost}} = s) do
    card = spell(s, id).card
    s = Mana.spending(s, spell(s, id))
    kinds = tap_kinds(s, spell(s, id), card)

    # "You can't spend mana to cast this spell."
    steps =
      if :no_mana_to_cast in card.keywords,
        do: [],
        else:
          s
          |> helping(p, kinds)
          |> Mana.payment_options(p, cost, &delved(s, p, card, &1, kinds))

    # 107.4f: 2 life for a Phyrexian symbol, if the rest could still be paid (with the life
    # left, for sources that cost life).
    paid = State.update_player(s, p, &%{&1 | life: &1.life - 2})

    # "For each {B} in a cost, you may pay 2 life rather than pay that mana" (`Mana.for_life/3`).
    for_life = Mana.for_life(s, p, cost)

    life =
      for {:phyrexian, c} = symbol <- Enum.uniq(for_life),
          State.player(s, p).life >= 2,
          affordable?(paid, p, card, List.delete(for_life, symbol), :chosen),
          do: {:phyrexian, c}

    # 702.51a: convoke, tapping a creature that can pay something; which symbol it pays,
    # when there's a choice. Tapped so, one that makes mana of its own makes none.
    convoke =
      if kinds != [],
        do:
          (for o <- convokers(s, p, kinds) do
             case payable_ways(s, p, card, cost, o, kinds) do
               [] -> []
               [_] -> [{:convoke, o.id}]
               ways -> for {symbol, _} <- ways, do: {:convoke, o.id, symbol}
             end
           end)
          |> Enum.concat(),
        else: []

    steps = steps ++ life ++ convoke

    delve =
      if Enum.any?(cost, &is_integer/1) and delves?(s, p, card),
        do: for(o <- State.player(s, p).graveyard, do: {:delve, o.id}),
        else: []

    %Decision{
      player: p,
      kind: :pay,
      options: steps ++ delve,
      context: %{spell: id, cost: cost}
    }
  end

  @doc """
  The choices for a target of the spell or ability `id` on the stack (601.2c):
  each candidate, but not one already chosen for the same requirement ("two
  target creatures" are two different creatures); for an "up to" target, also
  `:no_target`.
  """
  def target_options(s, p, id, requirement) do
    spell = spell(s, id)

    chosen = same_phrase_targets(spell, requirement)

    # Not one that leaves nothing for a later target chosen in relation to it.
    all =
      case spell do
        %{ability: %{targets: targets}} -> targets
        %{card: card} -> Card.targets(card)
        nil -> []
      end

    related? = Enum.any?(all, &match?({:related, _, _, _}, &1))
    i = if related?, do: length(spell.targets)

    options =
      for target <- candidates(s, requirement, p, id),
          target not in chosen,
          Target.together?(s, unwrap(requirement), chosen, target),
          not related? or Target.relatable?(s, all, p, id, nil, {i, target}),
          do: {:target, target}

    if Target.optional?(requirement), do: options ++ [:no_target], else: options
  end

  # The targets already chosen for the phrase being answered: the same requirement, and for a
  # modal spell the same mode (115.3: each "target" in a different mode is its own target, so
  # the one creature can be chosen for all of a spree spell's modes).
  defp same_phrase_targets(spell, requirement) do
    groups = mode_groups(spell)

    # The index being answered: the first target of a chosen mode not yet chosen.
    current =
      groups &&
        groups
        |> Map.keys()
        |> Enum.sort()
        |> Enum.find(fn i ->
          Map.get(groups, i) in spell.modes and Enum.at(spell.targets, i) == nil
        end)

    for {t, i} <- Enum.with_index(spell.targets),
        t != nil,
        unrelated(Target.requirement(spell, i)) == unrelated(requirement),
        current == nil or Map.get(groups, i) == Map.get(groups, current),
        do: t
  end

  # `%{target index => mode index}` of a modal spell on the stack, else nil.
  defp mode_groups(%{ability: nil, modes: [_ | _], card: %{spell: %{modes: modes}}})
       when is_list(modes) do
    for {mode, m} <- Enum.with_index(modes), i <- mode.targets, into: %{}, do: {i, m}
  end

  defp mode_groups(_spell), do: nil

  # A requirement without its relation to an earlier target (`{:related, ...}`), so that the
  # targets of the one phrase are different objects.
  defp unrelated({:up_to, requirement}), do: {:up_to, unrelated(requirement)}
  defp unrelated({:related, _relation, _i, requirement}), do: unrelated(requirement)
  defp unrelated(requirement), do: requirement

  defp unwrap({:up_to, requirement}), do: requirement
  defp unwrap(requirement), do: requirement

  # 601.2c: not kicked only if the spell has targets that way too.
  defp announcement(_s, _p, _spell, _costs, :second_kicker), do: {:kicker, [:kick, :no_kick]}

  defp announcement(s, p, spell, _costs, :kicker) do
    {:kicker, with_targets(s, p, spell, :kick, :no_kick)}
  end

  defp announcement(_s, _p, _spell, _costs, {:copy_for, _}), do: {:copy_for, [:copy, :no_copy]}

  # 601.2b: the alternatives (of `additional_either`, or how many times `additional_each` is
  # paid) whose costs could be paid on top.
  defp announcement(s, p, spell, {mana, costs}, :additional) do
    card = spell.card

    options =
      for {alternative, i} <- Enum.with_index(alternatives(s, p, card, spell.id)),
          {extra_mana, other} = split(alternative),
          affordable?(s, p, card, with_x(mana ++ extra_mana, 0)),
          helped_pay?(s, p, card, other ++ costs, spell.id, with_x(mana ++ extra_mana, 0)),
          kicks_with_targets?(s, p, card, spell.id, alternative != []),
          # With some X that it leaves targets for.
          :X not in mana or
            x_values(s, p, card, spell.id, mana ++ extra_mana, :any, spell.max_mana_value) != [],
          do: {:additional, i}

    {:additional_cost, options}
  end

  defp announcement(_s, _p, _spell, _costs, :offspring),
    do: {:offspring, [{:offspring, 1}, {:offspring, 0}]}

  # Most first.
  defp announcement(s, p, spell, {mana, _}, kind) when kind in [:squad, :multikicker] do
    n = max_times(s, p, spell.card, mana, Map.fetch!(spell.card, kind))
    {kind, for(k <- n..0//-1, do: {kind, k})}
  end

  # Most tapped first, the rest of it paid with mana.
  defp announcement(s, p, spell, {mana, costs}, :waterbend) do
    card = spell.card

    options =
      for k <- waterbend_amount(card)..0//-1,
          rest = mana ++ waterbend_mana(card, k),
          affordable?(s, p, card, with_x(rest, 0)),
          helped_pay?(s, p, card, waterbend_taps(card, k) ++ costs, spell.id, with_x(rest, 0)),
          do: {:waterbend, k}

    {:waterbend, options ++ [:no_waterbend]}
  end

  # Each creature that leaves the rest payable, and none if it needn't one.
  defp announcement(s, p, spell, {mana, _costs}, :harmonize) do
    options =
      for id <- harmonizing(s, p),
          {tapped, mana} = harmonized(s, id, mana),
          affordable?(tapped, p, spell.card, with_x(mana, 0)),
          do: {:harmonize, id}

    none = if affordable?(s, p, spell.card, with_x(mana, 0)), do: [:no_harmonize], else: []
    {:harmonize, options ++ none}
  end

  defp announcement(_s, _p, _spell, _costs, :buyback), do: {:buyback, [:buyback, :no_buyback]}
  defp announcement(_s, _p, _spell, _costs, :bargain), do: {:bargain, [:bargain, :no_bargain]}

  defp announcement(s, p, spell, _costs, :gift),
    do: {:gift, with_targets(s, p, spell, :gift, :no_gift)}

  defp announcement(_s, _p, _spell, _costs, :entwine), do: {:entwine, [:entwine, :no_entwine]}

  # Most first.
  defp announcement(s, p, %{card: %{replicate: {:energy, n}}}, _costs, :replicate),
    do: {:replicate, for(k <- div(State.player(s, p).energy, n)..0//-1, do: {:replicate, k})}

  defp announcement(s, p, spell, {mana, _}, :replicate) do
    n = max_times(s, p, spell.card, mana, spell.card.replicate)
    {:replicate, for(k <- n..0//-1, do: {:replicate, k})}
  end

  # Most first.
  defp announcement(s, p, spell, costs, :splice),
    do:
      {:splice,
       for(o <- spliceable(s, p, spell.card, spell.id, costs), do: {:splice, o.id}) ++
         [:no_splice]}

  defp announcement(s, p, spell, {mana, costs}, :sacrifice_copies) do
    requirement = spell.card.sacrifice_copies

    most =
      Enum.count(
        s.battlefield,
        &(&1.controller == p and Target.matches?(s, &1, requirement, p, nil))
      )

    n =
      Enum.find(
        most..0//-1,
        0,
        fn k ->
          sacrificed = List.duplicate({:sacrifice_a, requirement}, k)
          helped_pay?(s, p, spell.card, sacrificed ++ costs, spell.id, with_x(mana, 0))
        end
      )

    {:sacrifice_copies, for(k <- n..0//-1, do: {:sacrifice_copies, k})}
  end

  # 107.3a, 601.2b: the value of X, most first ("X can't be 0": down to 1).
  # What's tapped or sacrificed for the ability can't make mana for it as well.
  defp announcement(s, p, %{ability: %{}} = ability, {mana, {:choices, choices}}, :x) do
    least = Map.get(ability.ability, :x_min, 0)

    case ability_x_values(s, p, ability, mana, choices) do
      [] -> {:choose_x, [{:x, least}]}
      values -> {:choose_x, for(n <- values, do: {:x, n})}
    end
  end

  defp announcement(s, p, spell, {mana, _}, :x) do
    values = x_values(s, p, spell.card, spell.id, mana, :all, spell.max_mana_value)
    {:choose_x, for(n <- Enum.reverse(values), do: {:x, n})}
  end

  defp announcement(s, p, spell, {mana, costs}, :modes) do
    card = spell.card

    options =
      for chosen <- modes(s, p, card, spell.id, mode_choices(s, p, kicks(card, spell.kicked))),
          affordable?(s, p, card, mana ++ mode_cost(card, chosen), mode_targets(card, chosen)),
          :X not in mana or
            x_values(s, p, card, spell.id, mana, :any, spell.max_mana_value, chosen) != [],
          can_pay?(s, p, costs ++ mode_other_costs(card, chosen), nil, spell.id),
          do: {:modes, chosen}

    {:choose_modes, options}
  end

  @doc """
  601.2b: the additional costs one of which `p` pays as they cast `card` (`id`): those of
  `Card.additional_either`; for `Card.additional_each` none, one, two of its cost and so on,
  each making the spell cost less. (With both, each with each.)
  """
  def alternatives(s, p, card, id) do
    each =
      case card.additional_each do
        nil ->
          [[]]

        %{cost: part, less: n} ->
          for k <- 0..length(choosable(s, p, choice(part), nil, id)),
              do: if(k == 0, do: [], else: List.duplicate(part, k) ++ [{:mana, [{:less, k * n}]}])
      end

    for either <- card.additional_either || [[]], e <- each, do: either ++ e
  end

  @doc """
  107.3a: the values X may take for an ability (as it is on the stack, or would be), most first:
  those `p` could pay for that have the targets they ask for. `mana` and `choices` are its cost
  in mana and what else is chosen to pay it.
  """
  def ability_x_values(s, p, ability, mana, choices) do
    %{source: source, costs: costs, x_colour: colour} = ability.ability
    least = Map.get(ability.ability, :x_min, 0)
    counters = for {:remove_counters, kind, :x} <- costs, do: kind
    # "Remove all pain counters from this": that many.
    all = for {:remove_counters, kind, :all} <- costs, do: kind
    s = Mana.spending(s, ability)

    except =
      if Enum.any?(costs, &(&1 in [:tap, :sacrifice, :return_self, :exile_self])), do: source

    paying = less_life(s, p, costs)
    named = if x_choice?(choices), do: choices
    choices = Enum.frequencies(choices)

    payable? = fn n ->
      mana = with_x(mana, n, colour)

      Enum.all?(counters, &(Map.get(State.permanent(s, source).counters, &1, 0) >= n)) and
        Enum.all?(all, &(Map.get(State.permanent(s, source).counters, &1, 0) == n)) and
        Mana.affordable?(paying, p, mana, except) and
        ({:life_x} not in costs or State.player(paying, p).life >= n) and
        ({:energy, :x} not in costs or State.player(s, p).energy >= n) and
        Enum.all?(choices, fn
          {:discard_x, _} -> length(State.hand(s, p)) >= n
          {{:x_of, one}, _} -> enough?(paying, p, one, n, source, nil, mana)
          {choice, k} -> enough?(paying, p, choice_with_x(choice, n), k, source, nil, mana)
        end)
    end

    # "Sacrifice an artifact with mana value X": any there is, however large.
    possible =
      if named do
        object = %Object{id: source, card: ability.card}
        x_choices(s, p, named, ability.ability.targets, object)
      else
        there = for kind <- all, do: Map.get(State.permanent(s, source).counters, kind, 0)
        Enum.find(Enum.max([20 | there])..least//-1, least, payable?)..least//-1
      end

    # Those with as many targets as they ask for ("Untap X target lands").
    for n <- possible,
        payable?.(n),
        enough_targets?(
          s,
          p,
          x_targets(s, p, ability.ability.targets, n),
          {:source, ability.ability.source},
          ability.card
        ),
        do: n
  end

  defp waterbend_amount(card), do: card.waterbend.mana |> Enum.sum()

  defp waterbend_mana(card, k) do
    case waterbend_amount(card) - k do
      0 -> []
      n -> [n]
    end
  end

  defp waterbend_taps(card, k), do: List.duplicate({:tap_a, card.waterbend.tap}, k)

  # How many times (up to 20) `p` could pay `extra` on top of `mana`.
  defp max_times(s, p, card, mana, extra) do
    1..20
    |> Enum.take_while(fn k ->
      affordable?(s, p, card, mana ++ List.flatten(List.duplicate(extra, k)))
    end)
    |> length()
  end

  # 702.120a: escalate, paid for each mode beyond the first; 702.172a: spree, each mode's
  # own additional cost.
  defp mode_cost(%{spell: %{choose: choose, modes: modes}}, chosen)
       when choose in [:spree, :tiered],
       do: Enum.flat_map(chosen, &Enum.at(modes, &1).cost)

  defp mode_cost(%{escalate: escalate}, chosen) when escalate != nil,
    do: escalate |> escalate_cost() |> elem(0) |> times(length(chosen) - 1)

  defp mode_cost(_card, _chosen), do: []

  # What the modes chosen cost besides mana.
  defp mode_other_costs(%{spell: %{choose: c}}, _chosen) when c in [:spree, :tiered], do: []

  defp mode_other_costs(%{escalate: escalate}, chosen) when escalate != nil,
    do: escalate |> escalate_cost() |> elem(1) |> times(length(chosen) - 1)

  defp mode_other_costs(_card, _chosen), do: []

  # A cost of mana symbols, or `{:parts, cost}` with others, as `{mana, others}`.
  defp both_parts({:parts, cost}), do: split(cost)
  defp both_parts(mana), do: {mana, []}

  # Whether that can be paid in addition to what the spell costs so far.
  defp affordable_too?(s, p, card, id, {mana, costs}, more) do
    case both_parts(more) do
      {more, []} ->
        affordable?(s, p, card, with_x(mana ++ more, 0))

      {more, others} ->
        helped_pay?(s, p, card, others ++ costs, id, with_x(mana ++ more, 0))
    end
  end

  # `Card.escalate`: mana symbols, or a cost with other parts, as `{mana, others}`.
  defp escalate_cost(escalate) do
    if Enum.any?(escalate, &choice_cost?/1), do: split(escalate), else: {escalate, []}
  end

  defp times(cost, n), do: List.flatten(List.duplicate(cost, n))

  # "Behold a Kithkin and exile it": there's one the rest can be paid without (a permanent that's
  # exiled makes no mana, and convokes nothing).
  defp beheld_spared?(s, p, object, costs, mana) do
    case for({:choose_a, {:behold_exile, _} = r} <- costs, do: {:cost, :choose, r}) do
      [] ->
        true

      [c | _] ->
        Enum.any?(choosable(s, p, c, nil, object.id), &spared?(s, p, object.card, mana, &1))
    end
  end

  # A creature sacrificed for the spell can't be tapped for its mana (702.51a), too: whether there is
  # one, for each of the costs, that leaves the mana payable by the others.
  defp convoke_spared?(s, p, %{card: card} = object, costs, mana) do
    sacrifices = for {:sacrifice_a, r} <- costs, do: {:cost, :sacrifice, r}

    sacrifices == [] or card_tap_kinds(s, p, card) == [] or
      without_each?(s, p, object, sacrifices, mana)
  end

  defp without_each?(s, p, %{card: card}, [], mana), do: affordable?(s, p, card, mana)

  defp without_each?(s, p, object, [choice | rest], mana) do
    s
    |> choosable(p, choice, nil, object.id)
    |> Enum.any?(fn id ->
      left = State.put_battlefield(s, Enum.reject(s.battlefield, &(&1.id == id)))
      without_each?(left, p, object, rest, mana)
    end)
  end

  # Whether `cost` can be paid by `p` for `card` once the permanent `id` is gone (or any other card).
  defp spared?(s, p, card, cost, id) do
    case Enum.split_with(s.battlefield, &(&1.id == id)) do
      {[], _} -> true
      {_, others} -> affordable?(State.put_battlefield(s, others), p, card, cost, :chosen)
    end
  end

  # Whether `cost` can be paid: with mana once delve and convoke have paid what they could,
  # or, for a spell no mana can be spent to cast, by them alone (every creature convoking).
  # Until the targets are chosen (`:chosen`), with the best ones for what makes it cost more
  # or less for each target: those `targets` asks for, or what the card does.
  defp affordable?(s, p, card, cost, targets \\ nil) do
    cost = with_x(cost, 0)

    if targets == :chosen or TargetCost.none?(s, p) do
      payable?(s, p, card, cost)
    else
      id = casting_id(s, p, card)

      s
      |> target_lists(p, card, targets)
      |> Enum.any?(fn list ->
        # 119.4: life can be paid only by a player who has as much.
        TargetCost.life_at_best(s, p, card, id, list) <= State.player(s, p).life and
          payable?(s, p, card, TargetCost.at_best(s, p, card, id, cost, list))
      end)
    end
  end

  # What targets it may ask for, X being 0 till it's chosen.
  defp target_lists(s, p, _card, [_ | _] = targets), do: [x_targets(s, p, targets, 0)]
  defp target_lists(_s, _p, _card, []), do: [[]]

  defp target_lists(s, p, card, nil) do
    case mode_choices(s, p, card) do
      nil -> [x_targets(s, p, Card.targets(card), 0)]
      choices -> for chosen <- choices, do: mode_targets(card, chosen)
    end
  end

  defp mode_targets(card, chosen) do
    targets = Card.targets(card)
    for m <- chosen, i <- Enum.at(card.spell.modes, m).targets, do: Enum.at(targets, i)
  end

  # The spell being announced, on top of the stack.
  defp casting_id(s, p, card) do
    case s.stack do
      [%{ability: nil, controller: ^p, card: ^card, id: id} | _] -> id
      _ -> nil
    end
  end

  # A spell not on the stack yet, for what mana may be spent on it (106.6): from the hand if such
  # a card is there.
  defp to_cast(s, p, card) do
    names = [card.name, card.whole]
    from = if Enum.any?(State.hand(s, p), &(&1.card.name in names)), do: :hand, else: :elsewhere
    %Object{id: nil, card: card, owner: p, controller: p, cast_from: from}
  end

  defp payable?(s, p, card, cost) do
    s = Mana.spending(s, to_cast(s, p, card))
    left_payable?(s, p, card, cost, card_tap_kinds(s, p, card))
  end

  # Whether what's left of a cost being paid can be, `s` being the state as it's paid
  # (`Mana.spending/2`).
  defp left_payable?(s, p, card, left, kinds) do
    {s, left} = helped(s, p, card, left, kinds)
    left == [] or (:no_mana_to_cast not in card.keywords and Mana.affordable?(s, p, left))
  end

  # Whether these other costs can be paid, and the mana with what else may pay for it.
  defp helped_pay?(s, p, card, costs, id, mana) do
    {s, mana} = helped(s, p, card, mana, card_tap_kinds(s, p, card))
    can_pay?(s, p, costs, nil, id, mana)
  end

  # The state and the cost as mana pays it, with what else may pay: the creatures that convoke are
  # among its mana's sources (`State.helping`), unless no mana can be spent to cast the spell:
  # then nothing's left of a cost that they can pay without any.
  defp helped(s, p, card, cost, kinds) do
    cost = delved(s, p, card, cost, kinds)
    helping = helping(s, p, kinds)

    if :no_mana_to_cast in card.keywords,
      do: {s, if(Mana.payable?(%{}, helping.helping, cost), do: [], else: cost)},
      else: {helping, cost}
  end

  # 702.66a: with delve, each card in the graveyard can pay for one generic mana.
  # What's left of `cost` once delve and waterbend have paid what they could of what's generic.
  defp delved(s, p, card, cost, kinds) do
    cost =
      if delves?(s, p, card),
        do: Mana.reduce_generic(cost, length(State.player(s, p).graveyard)),
        else: cost

    waterbent(s, p, cost, kinds)
  end

  @doc """
  What's left of `cost` once the untapped artifacts and creatures that make no mana have paid what
  waterbend lets them (701.67), if it's among `kinds`.
  """
  def waterbent(s, p, cost, kinds) do
    case waterbend_keeps(kinds) do
      nil ->
        cost

      keep ->
        sources = for {id, _, _} <- Mana.sources(s, p), do: id
        others = Enum.count(convokers(s, p, kinds), &(&1.id not in sources))
        generic = Enum.sum(for n <- cost, is_integer(n), do: n)
        Mana.reduce_generic(cost, min(others, max(generic - keep, 0)))
    end
  end

  @doc """
  The state as a cost is paid that untapped creatures (702.51a) or artifacts (702.126a) may be
  tapped for, as `kinds` says: each of them, in `State.helping`, can pay for one mana of its
  colours or for a generic one.
  """
  def helping(s, _p, []), do: s

  def helping(s, p, kinds) do
    helping =
      if :convoke in kinds or :improvise in kinds,
        do:
          for(
            o <- convokers(s, p, kinds),
            do: {o.id, [:tapped | convoke_colours(s, o, kinds)], :only}
          ),
        else: []

    %{s | helping: helping}
  end

  defp convoke_colours(s, o, kinds) do
    if :convoke in kinds and Characteristics.creature?(s, o),
      do: Characteristics.colours(s, o),
      else: []
  end

  # The ways tapping it can pay for something and leave a rest that can still be paid (tapped so, it
  # makes no mana of its own).
  defp payable_ways(s, p, card, cost, o, kinds) do
    tapped = State.update_permanent(s, o.id, &%{&1 | tapped: true})

    for {_, left} = way <- convoke_ways(s, cost, o, kinds),
        left_payable?(tapped, p, card, left, kinds),
        do: way
  end

  # 702.51a: tapping the creature pays `symbol`.
  defp convoke(%State{pending: {:casting, p, id, [], cost}} = s, creature, symbol) do
    o = State.permanent(s, creature)

    {^symbol, left} =
      List.keyfind(
        convoke_ways(s, cost, o, tap_kinds(s, spell(s, id), spell(s, id).card)),
        symbol,
        0
      )

    s
    |> State.update_permanent(creature, &%{&1 | tapped: true})
    |> State.event({:becomes_tapped, creature})
    |> State.event({:convoke, p, o.card.name, creature})
    |> continue(p, id, [], left)
  end

  # What may be tapped to pay: for a spell its convoke and improvise (702.51, 702.126); for an
  # ability, convoke if it says so ("For each mana in this ability's activation cost, you may
  # tap an untapped creature you control rather than pay that mana").
  defp tap_kinds(s, %Object{ability: nil} = spell, card),
    do: card_tap_kinds(%{s | casting_from: spell.cast_from}, spell.controller, card)

  # Or waterbend (701.67: artifacts and creatures, each for {1}).
  defp tap_kinds(_s, %Object{ability: ability}, _card), do: Map.get(ability, :convoke) || []

  # (Its own, or what its controller's permanents give it: "Noncreature spells you cast have
  # improvise".)
  defp card_tap_kinds(s, p, card) do
    sayers = Characteristics.saying(s, :spells_are)

    kinds =
      Enum.filter([:convoke, :improvise], fn keyword ->
        keyword in card.keywords or
          (sayers != [] and
             Characteristics.spell_has?(
               s,
               %Object{card: card, controller: p, owner: p, cast_from: cast_from(s)},
               keyword
             ))
      end)

    # 701.67: "As an additional cost to cast this spell, waterbend {5}": what's generic of its
    # other costs is kept for mana.
    case card.waterbend do
      %{keep: keep} -> [{:waterbend, keep} | kinds]
      _ -> kinds
    end
  end

  # Where the spell is cast from that's being asked about (`State.casting_from`), or that's being cast.
  defp cast_from(%{casting_from: from}) when from != nil, do: from

  defp cast_from(%{pending: {kind, _p, id, _, _}} = s) when kind in [:casting, :announcing],
    do: with(%{cast_from: from} <- spell(s, id), do: from)

  defp cast_from(_s), do: nil

  # 702.66: its own, or "spells you cast have delve".
  defp delves?(s, p, card) do
    :delve in card.keywords or
      (Characteristics.saying(s, :spells_are) != [] and
         Characteristics.spell_has?(s, %Object{card: card, controller: p, owner: p}, :delve))
  end

  # 702.51a, 702.126a: untapped creatures `p` controls, which convoke may tap (summoning sick
  # or not), and untapped artifacts, which improvise may.
  defp convokers(s, p, kinds) do
    for o <- s.battlefield,
        o.controller == p,
        not o.tapped,
        convoke_kind(s, o, kinds) != nil,
        do: o
  end

  defp convoke_kind(s, o, kinds) do
    types = Characteristics.types(s, o)

    cond do
      :convoke in kinds and :creature in types -> :convoke
      :improvise in kinds and :artifact in types -> :improvise
      waterbend_keeps(kinds) != nil and (:artifact in types or :creature in types) -> :waterbend
      true -> nil
    end
  end

  # How much generic mana of the cost isn't of its waterbend cost (nil if nothing may be tapped
  # for that).
  defp waterbend_keeps(kinds) do
    Enum.find_value(kinds, fn
      :waterbend -> 0
      {:waterbend, keep} -> keep
      _ -> nil
    end)
  end

  # 702.51a: tapping a creature pays for {1} or one mana of one of its colours (a symbol of
  # that colour, or a hybrid symbol with it, 107.4e); 702.126a: tapping an artifact pays for
  # {1}. Each way, as `{symbol, cost_left}`. Paying a coloured symbol is never worse than
  # paying {1} (whatever pays the coloured one pays generic), so {1} is offered only when it
  # can pay nothing coloured.
  defp convoke_ways(s, cost, o, kinds) do
    colours = convoke_colours(s, o, kinds)

    coloured =
      for symbol <- Enum.uniq(cost),
          convoke_pays?(symbol, colours),
          do: {symbol, List.delete(cost, symbol)}

    generic = Enum.sum(for n <- cost, is_integer(n), do: n)
    kept = if convoke_kind(s, o, kinds) == :waterbend, do: waterbend_keeps(kinds), else: 0

    cond do
      coloured != [] -> coloured
      generic > kept -> [{1, Mana.reduce_generic(cost, 1)}]
      true -> []
    end
  end

  defp convoke_pays?({:hybrid, a, b}, colours), do: a in colours or b in colours
  defp convoke_pays?({:phyrexian, symbol}, colours), do: convoke_pays?(symbol, colours)
  defp convoke_pays?(symbol, colours), do: symbol in colours

  @doc """
  What could be chosen for a target requirement by `caster`. `casting` is
  the spell or ability being cast, if it's already on the stack (115.5: a
  spell can't target itself). See `Doppelgang.Target`.
  """
  defdelegate candidates(game, requirement, caster, casting, card \\ nil), to: Target

  # What `p` could sacrifice for emerge: what leaves the cost, less its mana value, payable.
  defp emerged(s, p, requirement, source, cost) do
    for o <- s.battlefield,
        o.controller == p,
        Target.matches?(s, o, requirement, p, source),
        Mana.affordable?(s, p, Mana.reduce_generic(cost, Card.mana_value(o.card)), o.id),
        do: o.id
  end

  # What `p` could sacrifice for this requirement, for the spell or ability `id`: leaving
  # the rest of the cost payable.
  defp sacrificeable(s, p, requirement, id, cost) do
    source = source_of(s, id)
    # With the mana that may be spent only on some things there for it (106.6).
    left = Mana.spending(s, spell(s, id))

    for o <- s.battlefield,
        o.controller == p,
        Target.matches?(s, o, requirement, p, source),
        not Characteristics.has?(s, o, :cant_be_sacrificed),
        Mana.affordable?(left, p, cost, [o.id | own_cost(s, id)]) or
          spared_by_convoke?(left, p, id, cost, o.id),
        do: o.id
  end

  # With creatures that can be tapped for the spell's mana (702.51a) besides this one.
  defp spared_by_convoke?(s, p, id, cost, taken) do
    case spell(s, id) do
      %{ability: nil, card: card} = spell ->
        tap_kinds(s, spell, card) != [] and spared?(s, p, card, cost, taken)

      _ ->
        false
    end
  end

  # The source of the ability `id`, if it's tapped, sacrificed or returned for it: paid once the
  # choices are made (`Doppelgang.Activation`), it makes none of the mana.
  defp own_cost(s, id) do
    case spell(s, id) do
      %{ability: %{source: source, costs: costs}} when is_list(costs) ->
        if Enum.any?(costs, &(&1 in [:tap, :sacrifice, :return_self, :exile_self])),
          do: [source],
          else: []

      _ ->
        []
    end
  end

  defp source_of(s, id) do
    case spell(s, id) do
      %{ability: %{source: source}} -> source
      _ -> nil
    end
  end

  defp spell(s, id), do: Enum.find(s.stack, &(&1.id == id))

  @doc """
  The choices costs other than mana add to activating or casting (601.2h),
  as entries of the list of choices left (see `continue/5`):
  `{:sacrifice_a, requirement}`, `{:tap_a, requirement}` ("tap an untapped
  creature you control"), `{:discard_a, filter}` ("discard a card",
  `:any` or `:land`) and `{:exile_a, :other_card}` ("exile another card
  from your graveyard"), `{:remove_counter_a, kind, requirement}` (a
  counter of that kind from one of the permanents, "Remove two +1/+1
  counters from among creatures you control" being two of them).
  """
  def cost_choices_of(costs), do: for(cost <- costs, choice = choice(cost), do: choice)

  @doc "Whether a cost part is paid with a choice (`cost_choices_of/1`)."
  def choice_cost?(cost), do: choice(cost) != nil

  defp choice({:sacrifice_a, r}), do: {:cost, :sacrifice, r}
  # 702.119a: what's sacrificed for emerge makes the mana cost less.
  defp choice({:emerge_a, r}), do: {:cost, :emerge, r}
  defp choice({:tap_a, r}), do: {:cost, :tap, r}
  defp choice({:crew, n}), do: {:cost, :crew, n}
  # Teamwork N: any number of creatures with total power N or more.
  defp choice({:teamwork, n}), do: {:cost, :teamwork, n}
  defp choice({:discard_a, filter}), do: {:cost, :discard, filter}
  # "Discard X cards": a card for each once X is chosen.
  defp choice({:discard_x}), do: :discard_x

  # "Tap X untapped artifacts you control", "Sacrifice one or more artifacts", "Exile X artifact cards
  # from your graveyard": X of a choice.
  defp choice({:tap_x, r}), do: {:x_of, {:cost, :tap, r}}
  defp choice({:sacrifice_many, r}), do: {:x_of, {:cost, :sacrifice, r}}
  defp choice({:exile_x, r}), do: {:x_of, {:cost, :exile, r}}
  defp choice({:exile_a, filter}), do: {:cost, :exile, filter}
  defp choice({:evidence, n}), do: {:cost, :evidence, n}
  defp choice({:exile_worth, r}), do: {:cost, :worth, {r, :x, true}}
  # The card types there must be, and those of the cards exiled so far.
  defp choice({:exile_card_types, n}), do: {:cost, :card_types, {n, []}}
  # How many mana symbols of a colour are still wanted among the costs of the cards exiled.
  defp choice({:exile_symbols, colour, n}), do: {:cost, :symbols, {colour, n}}
  defp choice({:return_a, r}), do: {:cost, :return, r}
  defp choice({:choose_a, r}), do: {:cost, :choose, r}
  defp choice({:remove_counters, :any, n}), do: {:cost, :remove_counters, n}
  defp choice({:remove_counter_a, kind, r}), do: {:cost, :remove_counter, {kind, r}}
  defp choice(_cost), do: nil

  # A spell's costs paid as it's cast (601.2h): those that need a choice, then life. Cards
  # exiled from the graveyard last, for what's discarded for another cost can be among them.
  defp cost_choices(costs) do
    {exiled, others} = costs |> cost_choices_of() |> Enum.split_with(&(&1 == @other_card))
    # (601.2h: in any order, so what's tapped first may still be sacrificed.)
    {tapped, others} = Enum.split_with(others, &match?({:cost, :tap, _}, &1))

    tapped ++
      others ++
      exiled ++
      for({kind, n} <- costs, kind in [:life, :energy, :discard_random], do: {:cost, kind, n}) ++
      for({:forages} <- costs, do: {:cost, :forages, nil})
  end

  @doc """
  The permanents `p` could sacrifice or tap to pay one cost part that is a choice (a mana
  ability's "Sacrifice a creature", "Tap an untapped creature you control"), by id.
  """
  def cost_candidates(s, p, cost, source) do
    {:cost, kind, _} = choice = choice(cost)
    true = kind in [:sacrifice, :tap, :discard, :exile]
    choosable(s, p, choice, source, nil)
  end

  @doc "Whether `p` has something to sacrifice for each of these costs."
  def can_sacrifice?(s, p, costs, source), do: can_pay?(s, p, costs, source)

  @doc """
  Whether `p` could pay these costs other than mana (`source` is the
  ability's source, if any; `self` the card being cast or activated, which
  can't pay for itself): enough different permanents to sacrifice or tap
  for each requirement, cards to discard or exile, and enough life (119.4).
  """
  def can_pay?(s, p, costs, source, self \\ nil, mana \\ []) do
    life = Enum.sum(for {:life, n} <- costs, do: n)

    choices = costs |> Enum.map(&choice/1) |> Enum.reject(&is_nil/1)

    energy = Enum.sum(for {:energy, n} <- costs, is_integer(n), do: n)

    # (119.4b: a player whose life total is below 0 pays 0 life all the same.)
    random = Enum.sum(for {:discard_random, n} <- costs, do: n)

    State.can_pay_life?(s, p, life) and State.player(s, p).energy >= energy and
      (random == 0 or Enum.count(State.hand(s, p), &(&1.id != self)) >= random) and
      hand_pays?(s, p, choices, source, self) and
      random_left?(s, p, costs, choices, self) and
      choices
      |> Enum.frequencies()
      |> Enum.all?(fn
        {@other_card, n} ->
          n = n - discarded(s, p, costs, self)
          n <= 0 or enough?(s, p, @other_card, n, source, self, mana)

        {choice, n} ->
          enough?(s, p, choice, n, source, self, mana)
      end)
  end

  # Whether there are cards to discard at random besides those discarded by choice.
  defp random_left?(s, p, costs, choices, self) do
    case Enum.sum(for {:discard_random, n} <- costs, do: n) do
      0 ->
        true

      n ->
        Enum.count(State.hand(s, p), &(&1.id != self)) >= n + Enum.count(choices, &from_hand?/1)
    end
  end

  # Whether the hand has a card of its own for each of the `choices` paid from it: one land
  # can't be discarded both for retrace and for the spell's own "discard a card".
  defp hand_pays?(s, p, choices, source, self, taken \\ []) do
    lists = for c <- choices, from_hand?(c), do: choosable(s, p, c, source, self) -- taken
    each_its_own?(Enum.sort_by(lists, &length/1))
  end

  defp from_hand?({:cost, :discard, _}), do: true
  defp from_hand?({:cost, :exile, {:hand, _}}), do: true
  defp from_hand?(_), do: false

  defp each_its_own?([]), do: true

  defp each_its_own?([ids | rest]),
    do: Enum.any?(ids, fn id -> each_its_own?(Enum.map(rest, &(&1 -- [id]))) end)

  # How many cards these costs put into the graveyard by discarding, whichever they are.
  defp discarded(s, p, costs, self) do
    kinds = for {:discard_a, _} = cost <- costs, do: choice(cost)

    if kinds != [] and
         Enum.all?(
           State.hand(s, p),
           &(&1.id == self or State.discarded_to(s, p, &1) == :graveyard)
         ),
       do: length(kinds),
       else: 0
  end

  # Each of the `n` choices is made of its own permanent, and what's left must still pay the
  # mana: the ones that matter least as mana sources are taken (greedily) after the first.
  defp enough?(s, p, {:cost, kind, _} = choice, n, source, self, mana)
       when kind in [:sacrifice, :tap, :exile, :return] and mana != [] and n > 1 do
    each = choosable(s, p, choice, source, self, mana)

    length(each) >= n and
      Enum.any?(each, &payable_after?(s, p, mana, [&1], Enum.uniq(each) -- [&1], n - 1))
  end

  defp enough?(s, p, {:cost, :teamwork, power}, _n, _source, _self, mana),
    do: team(s, p, power, mana) != []

  defp enough?(s, p, {:cost, :worth, {r, n, _}}, _n, source, _self, mana) do
    Enum.any?(worths(s, p, r, source), fn {total, ids} ->
      (n == :x or total == n) and (mana == [] or Mana.affordable?(s, p, mana, [source | ids]))
    end)
  end

  defp enough?(_s, _p, {:cost, :evidence, :targets}, _n, _source, _self, _mana), do: true

  defp enough?(s, p, {:cost, :evidence, total}, 1, _source, self, _mana) do
    others = Enum.reject(State.player(s, p).graveyard, &(&1.id == self))
    Enum.sum(Enum.map(others, &Card.mana_value(&1.card))) >= total
  end

  defp enough?(s, p, {:cost, :card_types, {types, []}}, _n, _source, self, _mana),
    do: s |> State.player(p) |> graveyard_without(self) |> Card.types_among() >= types

  defp enough?(s, p, {:cost, :symbols, {colour, wanted}} = choice, _n, source, self, _mana) do
    ids = choosable(s, p, choice, source, self)

    Enum.sum(
      for o <- State.player(s, p).graveyard, o.id in ids, do: Card.symbols_of(o.card, colour)
    ) >= wanted
  end

  defp enough?(s, p, choice, n, source, self, mana),
    do: length(choosable(s, p, choice, source, self, mana)) >= n

  # 607.2a: a permanent spell's card knows what was exiled to cast it ("if a card is exiled with ~").
  defp exiled_for(s, id, owner, card) do
    case Enum.find(s.stack, &(&1.id == id)) do
      %{ability: nil} -> State.link_exile(s, id, owner, card, false)
      _ -> s
    end
  end

  # The cards there: a token isn't one, in the moment before it ceases to exist (108.2b, 111.7).
  defp graveyard_without(player, id),
    do: Enum.reject(player.graveyard, &(&1.id == id or &1.token))

  # Cards exiled from anywhere but the battlefield take no mana along, however the rest is paid (a creature
  # spell with convoke), if there are `more` others like that for the choices after this one.
  defp no_mana_lost?(s, p, :exile, id, others, more) do
    makers = for unit <- Mana.units(s, p), into: MapSet.new(), do: elem(unit, 0)
    idle? = &(State.permanent(s, &1) == nil and not MapSet.member?(makers, &1))
    idle?.(id) and Enum.count(others, idle?) >= more
  end

  defp no_mana_lost?(_s, _p, _kind, _id, _others, _more), do: false

  # Whether `cost` can still be paid once `taken` are used up and `more` others of `others`
  # are too, the ones that make no mana first.
  defp payable_after?(s, p, cost, taken, others, 1),
    do: Enum.any?(others, &Mana.affordable?(s, p, cost, [&1 | taken]))

  defp payable_after?(s, p, cost, taken, others, more) do
    makers = for unit <- Mana.units(s, p), into: MapSet.new(), do: elem(unit, 0)
    rest = others |> Enum.sort_by(&MapSet.member?(makers, &1)) |> Enum.take(more)
    length(rest) == more and Mana.affordable?(s, p, cost, taken ++ rest)
  end

  # The untapped creatures one of which `p` could tap next towards a total power of `n`, with
  # others enough to reach it and `mana` still payable: those that make none are taken first.
  defp team(s, p, n, mana) do
    makers = for unit <- Mana.units(s, p), into: MapSet.new(), do: elem(unit, 0)

    able =
      for(o <- State.creatures(s, p), not o.tapped, do: {o.id, Characteristics.power(s, o)})
      |> Enum.sort_by(fn {id, power} -> {MapSet.member?(makers, id), -power} end)

    for {id, power} <- able,
        {taken, left} =
          Enum.reduce_while(able, {[id], n - max(power, 0)}, fn
            _, {_, left} = done when left <= 0 -> {:halt, done}
            {^id, _}, acc -> {:cont, acc}
            {other, more}, {taken, left} when more > 0 -> {:cont, {[other | taken], left - more}}
            _, acc -> {:cont, acc}
          end),
        left <= 0,
        mana == [] or Mana.affordable?(s, p, mana, taken),
        do: id
  end

  # The cost choices still to make, this one first.
  defp rest_of_choices(s, id) do
    case s.pending do
      {:casting, _, ^id, [_ | _] = costs, _} -> Enum.filter(costs, &match?({:cost, _, _}, &1))
      _ -> []
    end
  end

  # Permanents sacrificed, tapped, exiled or returned to hand for a cost can't also make mana
  # for it: only those that leave `mana` payable count. (With several, each is checked alone.)
  defp choosable(s, p, {:cost, kind, _} = choice, source, self, mana)
       when kind in [:sacrifice, :tap, :exile, :return] and mana != [],
       do: Enum.filter(choosable(s, p, choice, source, self), &Mana.affordable?(s, p, mana, &1))

  defp choosable(s, p, choice, source, self, _mana), do: choosable(s, p, choice, source, self)

  # What could pay one cost choice.
  defp choosable(s, p, {:cost, kind, r}, source, _self) when kind in [:sacrifice, :emerge],
    do:
      for(
        o <- s.battlefield,
        o.controller == p,
        Target.matches?(s, o, r, p, source),
        not Characteristics.has?(s, o, :cant_be_sacrificed),
        do: o.id
      )

  # Tapping an untapped creature as a cost isn't a {T} ability, so summoning sickness
  # doesn't matter (302.6).
  defp choosable(s, p, {:cost, :tap, r}, source, _self) do
    for o <- s.battlefield,
        o.controller == p,
        not o.tapped,
        Target.matches?(s, o, r, p, source),
        do: o.id
  end

  # "Remove two +1/+1 counters from among artifacts you control": each that fits, once for
  # each such counter on it (so two from one artifact is two choices).
  defp choosable(s, p, {:cost, :remove_counter, {kind, r}}, source, _self) do
    for o <- s.battlefield,
        o.controller == p,
        Target.matches?(s, o, r, p, source),
        _ <- 1..counters_of(o, kind)//1,
        do: o.id
  end

  # "Remove a counter from this": each kind it has (a choice of one, however many kinds).
  defp choosable(s, _p, {:cost, :remove_counters, n}, source, _self) do
    case State.permanent(s, source) do
      nil -> []
      o -> for {kind, m} <- o.counters, m >= n, do: kind
    end
  end

  defp choosable(s, p, {:cost, :crew, _power}, source, _self),
    do: for(o <- crew(s, p, source), do: o.id)

  defp choosable(s, p, :discard_x, _source, self),
    do: for(o <- State.hand(s, p), o.id != self, do: o.id)

  defp choosable(s, p, {:x_of, one}, source, self), do: choosable(s, p, one, source, self)

  defp choosable(s, p, {:cost, :discard, {:namesake_of, supertype}}, _source, self) do
    names =
      for o <- s.battlefield,
          o.controller == p,
          supertype in Characteristics.supertypes(s, o),
          do: Characteristics.name(s, o)

    for o <- State.hand(s, p),
        o.id != self,
        supertype in o.card.supertypes,
        o.card.name in names,
        do: o.id
  end

  # "Discard another card named ~", "discard a legendary card".
  defp choosable(s, p, {:cost, :discard, {kind, value}}, source, self) do
    filter =
      if value == :self,
        do: {kind, with(%{card: card} <- State.permanent(s, source), do: card.name)},
        else: {kind, value}

    for o <- State.hand(s, p), o.id != self, Target.card_holds?(o.card, filter), do: o.id
  end

  defp choosable(s, p, {:cost, :discard, filter}, _source, self) do
    for o <- State.hand(s, p),
        o.id != self,
        filter == :any or (filter == :land and Card.land?(o.card)) or
          (filter == :creature and Card.creature?(o.card)),
        do: o.id
  end

  defp choosable(s, p, {:cost, kind, filter}, _source, self)
       when {kind, filter} == {:exile, :other_card} or kind == :card_types,
       do: for(o <- s |> State.player(p) |> graveyard_without(self), do: o.id)

  # Another card with the name of the one whose cost it is.
  defp choosable(s, p, {:cost, :exile, {:other_card, :namesake}}, source, self) do
    graveyard = State.player(s, p).graveyard
    own = Enum.find(graveyard, &(&1.id in [self, source]))
    for o <- graveyard, own != nil, o.id != own.id, o.card.name == own.card.name, do: o.id
  end

  # "Exile another creature card from your graveyard".
  defp choosable(s, p, {:cost, :exile, {:other_card, types}}, _source, self) do
    for o <- s |> State.player(p) |> graveyard_without(self),
        types == [] or Enum.any?(types, &(&1 in o.card.types)),
        do: o.id
  end

  # "Exile a white card from your hand".
  defp choosable(s, p, {:cost, :exile, {:hand, colour}}, _source, self),
    do:
      for(
        o <- State.hand(s, p),
        o.id != self,
        colour == :any or colour in Card.colours(o.card),
        do: o.id
      )

  # 702.167a: craft with creature, "Exile a creature you control or a creature card from your
  # graveyard".
  defp choosable(s, p, {:cost, :exile, :creature_material}, _source, self),
    do:
      for(o <- State.creatures(s, p), o.id != self, do: o.id) ++
        for(
          o <- s |> State.player(p) |> graveyard_without(self),
          Card.creature?(o.card),
          do: o.id
        )

  # 702.167b: materials of a kind, permanents they control or cards in their graveyard.
  defp choosable(s, p, {:cost, :exile, {:material, filters}}, source, self),
    do:
      for(
        o <- s.battlefield,
        o.controller == p and o.id not in [self, source],
        Target.matches?(s, o, {:permanent, filters}, p, source),
        do: o.id
      ) ++
        for(
          o <- s |> State.player(p) |> graveyard_without(self),
          Enum.all?(filters, &Target.card_holds?(o.card, &1)),
          do: o.id
        )

  defp choosable(s, p, {:cost, :worth, {r, _, _}}, source, self),
    do: choosable(s, p, {:cost, :exile, r}, source, self)

  # "Exile four other artifact creatures and/or Vehicles you control".
  defp choosable(s, p, {:cost, :exile, requirement}, source, _self),
    do:
      for(
        o <- s.battlefield,
        o.controller == p,
        Target.matches?(s, o, requirement, p, source),
        do: o.id
      )

  # "Choose a creature you control or reveal a creature card from your hand" (not itself).
  # "Any number of black cards from your graveyard".
  defp choosable(s, p, {:cost, :symbols, {colour, _}}, _source, self),
    do:
      for(
        o <- s |> State.player(p) |> graveyard_without(self),
        colour in Card.colours(o.card),
        do: o.id
      )

  # "Choose a creature type and behold two creatures of that type": the types there are so many of.
  defp choosable(s, p, {:cost, :choose, {:behold_of_type, n}}, _source, self) do
    for {type, k} <- s |> beholdable_creatures(p, self) |> Enum.frequencies(), k >= n, do: type
  end

  # 701.57a: a way to forage: a Food to sacrifice, or three cards of their graveyard to exile.
  defp choosable(s, p, {:cost, :choose, {:forage}}, source, self) do
    foods =
      for o <- s.battlefield,
          o.controller == p and o.id != source,
          Target.matches?(s, o, @food, p, source),
          not Characteristics.has?(s, o, :cant_be_sacrificed),
          do: o.id

    others = Enum.count(State.player(s, p).graveyard, &(&1.id not in [self, source]))
    if others >= 3, do: foods ++ [:three_cards], else: foods
  end

  # What's attached to the ability's source.
  defp choosable(s, _p, {:cost, :choose, {:unattach, subtype}}, source, _self),
    do:
      for(
        o <- s.battlefield,
        source != nil and o.attached_to == source,
        subtype in Characteristics.subtypes(s, o),
        do: o.id
      )

  defp choosable(s, p, {:cost, :choose, :creature_or_creature_card}, _source, self) do
    creatures = for o <- State.creatures(s, p), do: o.id
    cards = for o <- State.hand(s, p), o.id != self, Card.creature?(o.card), do: o.id
    creatures ++ cards
  end

  # "Choose a creature you control or a warped creature card you own in exile" (702.185c).
  defp choosable(s, p, {:cost, :choose, :creature_or_warped_card}, _source, self) do
    creatures = for o <- State.creatures(s, p), do: o.id

    cards =
      for %{may_cast: {:from_exile, _}} = o <- State.player(s, p).exile,
          o.id != self,
          Card.creature?(o.card),
          do: o.id

    creatures ++ cards
  end

  # "Reveal a Kithkin card from your hand."
  defp choosable(s, p, {:cost, :choose, {:reveal, filters}}, _source, self) do
    for o <- State.hand(s, p),
        o.id != self,
        Enum.any?(filters, &Target.card_holds?(o.card, &1)),
        do: o.id
  end

  # 701.4a: "behold a Jace": a Jace they control, or a Jace card in their hand.
  defp choosable(s, p, {:cost, :choose, {:behold, _} = behold}, _source, self),
    do: beholdable(s, p, behold, self)

  # Another one, besides those beheld for the same cost already.
  defp choosable(s, p, {:cost, :choose, {:behold, subtype, already}}, _source, self),
    do: beholdable(s, p, {:behold, subtype}, self) -- already

  # "Behold a Kithkin and exile it".
  defp choosable(s, p, {:cost, :choose, {:behold_exile, subtype}}, _source, self),
    do: beholdable(s, p, {:behold, subtype}, self)

  # "Put two -1/-1 counters on a creature you control" (blight, 701.68a).
  defp choosable(s, p, {:cost, :choose, {:put_counters, _kind, _n, r}}, source, _self),
    do: for(o <- s.battlefield, Target.matches?(s, o, r, p, source), do: o.id)

  # 702.49a: "an unblocked attacker you control", once blockers are declared (509.1h: one
  # that was blocked stays blocked).
  defp choosable(s, p, {:cost, :return, :unblocked_attacker}, _source, _self) do
    blocked = for {_, a} <- s.blocks, do: a

    if s.step in [:declare_blockers, :first_strike_damage, :combat_damage, :end_of_combat],
      do:
        for(
          id <- s.attackers,
          id not in blocked,
          o = State.permanent(s, id),
          o != nil and o.controller == p,
          do: id
        ),
      else: []
  end

  # "Return a creature you control to its owner's hand".
  defp choosable(s, p, {:cost, :return, r}, source, _self),
    do: for(o <- s.battlefield, o.controller == p, Target.matches?(s, o, r, p, source), do: o.id)

  ## Starting to cast

  def start(%State{priority: p} = s, id), do: start(s, p, id, :normal)

  @doc "508.1h: `p` pays `n` for attacking with `declared`."
  def start_attack_cost(%State{} = s, p, n, declared, exerted),
    do: %{s | pending: {:foretelling, p, nil, [n], {:attack, declared, exerted}}, priority: p}

  @doc "509.1d: paying {n} for the blocks declared."
  def start_block_cost(%State{} = s, p, n, blocks),
    do: %{s | pending: {:foretelling, p, nil, [n], {:block, blocks}}, priority: p}

  @doc """
  702.34a: casting with flashback. The card goes from the graveyard to the
  stack and is paid for with its flashback cost.
  """
  def start_flashback(%State{priority: p} = s, id), do: start(s, p, id, :flashback)

  @doc "Casting a card another way (`{:cast_with, card_id, method}`), see `options/2`."
  def start_with(%State{priority: p} = s, id, method), do: start(s, p, id, method)

  @doc """
  Casting a card as part of an effect, wherever it is and whoever owns it
  (108.3), ignoring timing (608.2g): `:free` without paying its mana cost
  (rebound, 702.88a), `:by_effect` paying it, or another of its `methods/5`. The caster
  receives priority once it's cast.
  """
  def cast_by_effect(s, p, id, method), do: start(s, p, id, method)

  # 707.12: casting a copy of a prepared permanent's spell face, which unprepares it. The
  # copy is put on the stack, then cast as a card would be.
  defp start(s, p, id, :prepared) do
    {:prepare, name} = State.permanent(s, id).card.spell_face

    copy = %Object{
      id: s.next_id,
      card: Card.get(name),
      owner: p,
      controller: p,
      copy: true,
      cast_with: :prepared
    }

    %{s | stack: [copy | s.stack], next_id: s.next_id + 1}
    |> State.update_permanent(id, &%{&1 | prepared: false})
    |> State.event({:cast_with, p, copy.card.name, :prepared})
    |> State.event({:cast, p, copy.card.name, copy.id})
    |> next_spell_cast(p, copy.id)
    |> announce(p, copy.id, reduced(s, p, copy.card, costs(copy.card, :normal)), steps(copy.card))
  end

  defp start(s, p, id, method) do
    {owner, zone} = State.locate(s, id)
    object = Enum.find(Map.fetch!(State.player(s, owner), zone), &(&1.id == id))
    {basis, way} = parts(method)

    # "Once each turn": used by this.
    s =
      case way || basis do
        {:cast_for, by, _, _} when is_integer(by) -> use_permission(s, by, :cast_for)
        _ -> s
      end

    start_by(s, p, %{object | card: face(object.card, method)}, method, basis)
  end

  # What an effect takes off the cost of the next spell, or nil if it's not about this one.
  defp next_less(s, p, card, {amount, filters}) do
    if Enum.all?(filters, &Target.card_holds?(card, &1)), do: reduction(s, p, amount)
  end

  defp next_less(_s, _p, _card, n), do: n

  defp next_fits?(s, id, filters) do
    case spell(s, id) do
      nil -> false
      spell -> Enum.all?(filters, &Target.card_holds?(spell.card, &1))
    end
  end

  # What makes the next spell cost less is for this one, and no other after it.
  defp next_spell_cast(s, p, id) do
    {uncounterable, effects} =
      s.effects
      |> Enum.reject(fn
        # Not the one that waits for another kind of spell.
        %{player: ^p, next_spell_costs_less: {_, filters}} -> next_fits?(s, id, filters)
        %{player: ^p, next_spell_costs_less: _} -> true
        %{player: ^p, next_spell_free: filters} -> next_fits?(s, id, filters)
        %{player: ^p, next_spell_has: _} -> true
        %{player: ^p, flash_for: [{:next, filters}]} -> next_fits?(s, id, filters)
        _ -> false
      end)
      |> Enum.split_with(&match?(%{player: ^p, next_spell_uncounterable: _}, &1))

    s = %{s | effects: effects}

    if uncounterable == [],
      do: s,
      else: State.add_effect(s, id, %{keywords: [:cant_be_countered]})
  end

  # `object`: the card as the face it's cast as.
  defp start_by(s, p, object, method, :permitted) do
    case permission(s, p, %{object | card: cast_as(object.card, method)}) do
      {:effect, i} ->
        effect = Enum.at(s.effects, i)

        s =
          if effect.graveyard_cast in [:any, :any_spell],
            do: s,
            else: %{s | effects: List.delete_at(s.effects, i)}

        s
        |> State.update_card(object.id, &%{&1 | pay: Map.get(effect, :pay, :mana_cost)})
        |> start_cast(p, object, method)

      :their_hand ->
        start_cast(s, p, object, method)

      {:milled, by} ->
        s |> start_cast(p, object, method) |> milled_used(by, :spell)

      permitted ->
        permission =
          case permitted do
            {:said, permission} -> permission
            {:permanent, by, _key} -> State.permanent(s, by).card.graveyard_casting
          end

        # An effect's permission for one spell only.
        s =
          if match?({:said, %{once: :once}}, permitted) do
            used? = &(Map.get(&1, :graveyard_casting) == permission)
            %{s | effects: List.delete_at(s.effects, Enum.find_index(s.effects, used?))}
          else
            s
          end

        gains = Map.get(permission, :gains)
        counters = Map.get(permission, :counters, %{})

        # The spell is the next object there is. (It needn't be on top of the stack once it's
        # started: with nothing to choose or pay, what triggers on it is there already.)
        spell = s.next_id
        # "If a spell cast this way would be put into your graveyard, exile it instead."
        exiled = &%{&1 | pay: {:then_exile, :any, :mana_cost}}

        s =
          if Map.get(permission, :then_exile, false),
            do: State.update_card(s, object.id, exiled),
            else: s

        s = start_cast(s, p, object, method, permission.max)

        # (Used once what it costs is worked out.)
        s =
          case permitted do
            {:permanent, by, key} -> use_permission(s, by, key)
            _ -> s
          end

        # 614.1c: with these counters, the permanent it becomes.
        s = if counters == %{}, do: s, else: State.add_effect(s, spell, %{enters_with: counters})
        # 205.1b: "and is a Vampire in addition to its other types".
        types = Map.get(permission, :add_subtypes)
        more = %{add_subtypes: types, until: :indefinite}
        s = if types, do: State.add_effect(s, spell, more), else: s

        # What the spell gains, the permanent it becomes has (611.2c).
        if gains, do: gain(s, spell, gains), else: s
    end
  end

  # Mana of any type may be spent on a card cast by a permission that says so.
  defp start_by(s, p, object, method, :exile_permission) do
    permission = exile_permission(s, p, object)

    s = State.update_card(s, object.id, &%{&1 | pay: permission.pay})
    # (What it's cast for is worked out before the permission is used.)
    spell = s.next_id
    s = start_cast(s, p, object, method)
    counters = Map.get(permission, :counters)
    s = if counters, do: State.add_effect(s, spell, %{enters_with: counters}), else: s
    if Map.get(permission, :once, false), do: use_permission(s, permission.by, :exile), else: s
  end

  defp start_by(s, p, object, method, :library_top) do
    case top_permission(s, p, %{object | card: cast_as(object.card, method)}) do
      {_costs, {:gains, gains}} ->
        spell = s.next_id
        s = start_cast(s, p, object, method)
        if Card.creature?(object.card), do: gain(s, spell, gains), else: s

      {_costs, id} ->
        s |> start_cast(p, object, method) |> use_permission(id, :top)

      _ ->
        start_cast(s, p, object, method)
    end
  end

  defp start_by(s, p, object, method, _basis), do: start_cast(s, p, object, method)

  defp use_permission(s, id, key),
    do: State.update_permanent(s, id, &%{&1 | permission_used: {s.turn, [key | used(s, &1)]}})

  defp gain(s, id, abilities),
    do: State.add_effect(s, id, Map.put(abilities, :until, :indefinite))

  @doc """
  The permanent of `p`'s that lets them play a land from their graveyard this turn once
  ("once during each of your turns, you may play a land from your graveyard or cast ..."),
  or nil.
  """
  def land_permission(s, p),
    do:
      Enum.find(permissions(s, p), fn o ->
        Map.get(o.card.graveyard_casting, :lands, false) and :any not in used(s, o)
      end)

  @doc "Uses `land_permission/2` of permanent `by` for the land that is now permanent `id`."
  def land_permitted(s, by, id) do
    gains = Map.get(State.permanent(s, by).card.graveyard_casting, :gains)
    s = use_permission(s, by, :any)
    if gains, do: gain(s, id, gains), else: s
  end

  # The card leaves its owner's zone (a hand, graveyard or exile, 601.2a) and its caster
  # controls the spell.
  # `max`: the most mana value the spell may have by its permission (601.3e: with X as it's
  # chosen).
  defp start_cast(s, p, %{id: id, card: card} = shown, method, max \\ nil) do
    before = s
    besides = basis_costs(s, p, shown, method)
    {basis, way} = parts(method)
    {owner, zone} = State.locate(s, id)
    object = Enum.find(Map.fetch!(State.player(s, owner), zone), &(&1.id == id))
    {spell, s} = State.move(s, owner, zone, id, :stack)
    # Escape is escape, whatever gives it.
    cast_with =
      cast_as_kind(way) ||
        case basis do
          basis when is_tuple(basis) -> cast_as_kind(basis)
          :granted_escape -> :escape
          :granted_beam_up -> :beam_up
          basis -> basis
        end

    s =
      if zone == :exile and match?({m, _} when m in [:may_play, :may_cast], object.may_cast),
        do: State.permission_used(s, object),
        else: s

    # 715.3b: an Adventure (or an Omen) on the stack has only its spell face's
    # characteristics.
    spell = if way in @faces, do: %{spell | card: card}, else: spell

    then_exile? =
      case object.pay do
        {:then_exile, {:bottom, :any}, _} -> :library_bottom
        {:then_exile, :any, _} -> true
        {:then_exile, types, _} -> Enum.any?(types, &(&1 in spell.card.types))
        _ -> false
      end

    spell = %{spell | controller: p, then_exile: then_exile?, max_mana_value: max}

    # 701.67: what may be tapped to pay the waterbend cost it's cast for rather than its mana cost
    # (said of the card in exile).
    spell =
      if object.card.waterbend != spell.card.waterbend,
        do: %{
          spell
          | card: %{spell.card | waterbend: object.card.waterbend, original: spell.card}
        },
        else: spell

    # 712.14a: a card cast transformed (`Object.pay`) is its back face as a spell.
    spell =
      case {object.pay, spell.card.back} do
        {:free_transformed, back} when back != nil -> %{spell | card: Card.get_any(back)}
        _ -> spell
      end

    s =
      State.update_spell(s, spell.id, fn _ ->
        %{
          spell
          | cast_from: zone,
            cast_with: if(method != :normal, do: cast_with),
            flashback:
              basis in [:beam_up, :granted_beam_up | @flashbacks] or
                match?({:given, :flashback, _}, basis),
            card:
              spell.card
              |> Card.cast_as(way || basis)
              |> Map.put(:painted, s.paint)
              |> Card.typed(State.types_elsewhere(s, p)),
            sacrifice_at:
              if(spell.card.flash_then_sacrificed and not sorcery_speed?(before, p),
                do: :cleanup
              )
        }
      end)

    # For card counting: a card cast from somewhere other than the hand.
    s =
      cond do
        basis in @flashbacks ->
          State.event(s, {:flashback, p, spell.card.name})

        zone != :hand ->
          State.event(s, {:cast_from, p, spell.card.name, zone})

        true ->
          s
      end

    s =
      if method == :normal,
        do: s,
        else: State.event(s, {:cast_with, p, spell.card.name, cast_with})

    # The event first: with nothing to choose or pay, the announcing completes the casting,
    # and what triggers on it goes on the stack.
    s
    |> State.event({:cast, p, spell.card.name, spell.id})
    |> then(
      &if(match?(%{keep: _}, spell.card.waterbend),
        do: State.event(&1, {:bend, :waterbend, p}),
        else: &1
      )
    )
    |> next_spell_cast(p, spell.id)
    |> announce(
      p,
      spell.id,
      total_cost(s, p, %{spell | pay: object.pay}, method, zone, besides),
      if(method in [:granted_harmonize, :harmonize], do: [:harmonize], else: []) ++
        copy_steps(s, spell) ++ steps(spell.card)
    )
  end

  defp cast_as_kind({:cast_for, _, _, _}), do: :cast_for
  defp cast_as_kind({:given, kind, _cost}), do: kind
  defp cast_as_kind(way), do: way

  # 702.180a: "you may tap an untapped creature you control": those there are.
  defp harmonizing(s, p), do: for(o <- State.creatures(s, p), not o.tapped, do: o.id)

  # The game with the creature tapped for it, and the cost, less its power in generic mana.
  defp harmonized(s, id, mana) do
    n = max(Characteristics.power(s, State.permanent(s, id)), 0)

    # (What's over of it comes off X, once that's chosen.)
    generic = Enum.sum(for k <- mana, is_integer(k), do: k)
    over = if :X in mana and n > generic, do: [{:less, n - generic}], else: []
    {State.tap(s, id), less(mana, n) ++ over}
  end

  # 702.153a, 702.78a: casualty N and conspire, additional costs its caster may pay for a copy of the
  # spell (`{:copy_for, keyword}`), a step for each time it has one: its own, or given to it.
  defp copy_steps(s, spell) do
    given =
      for o <- Characteristics.saying(s, :spells_are),
          o.controller == spell.controller,
          {filters, keyword} <- o.card.spells_are,
          Target.spell?(spell, filters, spell.controller, s),
          do: keyword

    for keyword <- spell.card.keywords ++ given,
        keyword == :conspire or match?({:casualty, _}, keyword),
        do: {:copy_for, keyword}
  end

  defp copy_cost(_s, _spell, {:casualty, n}),
    do: [{:sacrifice_a, {:creature, [{:controller, :you}, {:min_power, n}]}}]

  # "Tap two untapped creatures you control that share a color with it."
  defp copy_cost(_s, spell, :conspire) do
    colours = Card.colours(spell.card)

    List.duplicate(
      {:tap_a, {:creature, [:untapped, {:controller, :you}, {:colours, colours}]}},
      2
    )
  end

  # 702.33d: kicked, and with which kicker.
  defp kicked(s, p, id, kicker) do
    s
    |> State.update_spell(id, fn spell ->
      %{spell | kicked: true, paid: Map.update(spell.paid, :kickers, [kicker], &[kicker | &1])}
    end)
    |> State.event({:kicked, p, id})
  end

  # 601.2b: the announcements this card could need, in order.
  defp steps(card) do
    [
      (card.additional_either || card.additional_each) && :additional,
      card.kicker && :kicker,
      card.second_kicker && :second_kicker,
      card.multikicker && :multikicker,
      card.buyback && :buyback,
      card.bargain && :bargain,
      card.gift && :gift,
      card.replicate && :replicate,
      card.sacrifice_copies && :sacrifice_copies,
      card.offspring && :offspring,
      card.squad && :squad,
      may_waterbend?(card) && :waterbend,
      card.entwine && :entwine,
      is_map(card.spell) && Map.has_key?(card.spell, :modes) && :modes,
      # Any Arcane spell could be spliced onto (702.47).
      :arcane in card.subtypes && card.spell != nil && :splice,
      :x
    ]
    |> Enum.filter(& &1)
  end

  @doc "602.2b: an activated ability with X in its cost: X is chosen before targets."
  def announce_x(s, p, id, mana, choices),
    do: %{s | pending: {:announcing, p, id, {mana, {:choices, choices}}, [:x]}}

  @doc """
  601.2c, 601.2h: what's chosen for an ability, its targets and then what its costs ask, but for an
  Equipment unattached for it, which comes first: what it's worth is divided among the targets.
  """
  def in_order(targets, choices) do
    {first, others} = Enum.split_with(choices, &match?({:cost, :choose, {:unattach, _}}, &1))
    first ++ targets ++ others
  end

  defp announce(s, p, id, {mana, {:choices, choices}}, []) do
    %{ability: ability, x: x} = spell(s, id)

    # With X known, the ability has as many targets as it says, each with a requirement of its
    # own (`Target.requirement/2`).
    targets =
      Enum.flat_map(ability.targets, fn
        {:x_times, r} -> List.duplicate(r, x || 0)
        r -> [Target.with_x(r, x || 0)]
      end)

    s
    |> State.update_spell(id, &%{&1 | ability: %{ability | targets: targets}})
    |> continue(
      p,
      id,
      in_order(
        targets |> Enum.map(&with_worth(s, p, source_of(s, id), &1)) |> divided_targets(),
        Enum.flat_map(choices, fn
          :discard_x -> List.duplicate({:cost, :discard, :any}, x || 0)
          {:x_of, one} -> List.duplicate(one, x || 0)
          choice -> [choice_with_x(choice, x || 0)]
        end)
      ),
      mana
    )
  end

  defp announce(s, p, id, {mana, costs}, []) do
    spell = spell(s, id)
    targets = Card.targets(spell.card, spell.kicked or spell.gifted or spell.bargained)

    requirements =
      case spell.modes do
        nil ->
          x_targets(s, p, targets, spell.x || 0)

        chosen ->
          wanted = Enum.flat_map(chosen, &Enum.at(spell.card.spell.modes, &1).targets)

          for {requirement, i} <- Enum.with_index(targets),
              do: if(i in wanted, do: requirement, else: :unchosen)
      end

    # Everything has been added to the cost: what's still to be taken off it is now.
    shared =
      if spell.modes == nil and spell.card.spell, do: shared(spell.card.spell.effects), else: []

    continue(s, p, id, requirements ++ shared ++ cost_choices(costs), with_x(mana, 0))
  end

  defp announce(s, p, id, {mana, costs}, [step | rest] = steps) do
    card = spell(s, id).card

    # With X as 0 until it's chosen.
    afford = &affordable?(s, p, card, with_x(mana ++ &1, 0))

    offer? =
      case step do
        :kicker ->
          afford.(with_x(card.kicker, card.x_min)) and
            (not is_map_key(card.spell || %{}, :kicked_targets) or
               kicked_targets?(s, p, card, id))

        :second_kicker ->
          afford.(card.second_kicker)

        :buyback ->
          affordable_too?(s, p, card, id, {mana, costs}, card.buyback)

        # (With what's sacrificed or tapped for it, the mana can still be paid.)
        {:copy_for, keyword} ->
          mana = with_x(mana, 0)
          copy_costs = copy_cost(s, spell(s, id), keyword)

          helped_pay?(s, p, card, copy_costs ++ costs, id, mana) and
            can_pay?(s, p, copy_costs, nil, id, mana)

        :additional ->
          true

        :gift ->
          true

        :bargain ->
          helped_pay?(s, p, card, [{:sacrifice_a, @bargain} | costs], nil, with_x(mana, 0))

        :replicate when is_tuple(card.replicate) ->
          State.player(s, p).energy >= elem(card.replicate, 1)

        :replicate ->
          afford.(card.replicate)

        :sacrifice_copies ->
          Enum.any?(
            s.battlefield,
            &(&1.controller == p and Target.matches?(s, &1, card.sacrifice_copies, p, nil))
          )

        kind when kind in [:offspring, :squad, :multikicker] ->
          afford.(Map.fetch!(card, kind))

        :waterbend ->
          true

        :harmonize ->
          harmonizing(s, p) != []

        # Only if it could also choose targets for every mode.
        :entwine ->
          entwinable?(s, p, card, id, {mana, costs})

        :modes ->
          true

        :splice ->
          spliceable(s, p, card, id, {mana, costs}) != []

        :x ->
          :X in mana or x_costs?(costs)
      end

    if offer?,
      do: %{s | pending: {:announcing, p, id, {mana, costs}, steps}},
      else: announce(s, p, id, {mana, costs}, rest)
  end

  # "5 damage divided as you choose among one, two, or three targets": more than as many as there
  # may be targets.
  defp divided_total(%{ability: ability, card: card}) do
    targets = if ability, do: ability.targets, else: Card.targets(card)

    Enum.find_value(targets, fn
      {:divided, {:most, _, _}, amount} when is_integer(amount) -> amount
      _ -> nil
    end)
  end

  # 702.47a: the cards in hand with splice onto one of the spell's subtypes, each once (702.47b),
  # whose cost can be paid and targets chosen too.
  defp spliceable(s, p, card, id, costs) do
    spliced = spell(s, id).spliced

    for %{card: %{splice: %{onto: onto, cost: cost, text: text}}} = o <- State.hand(s, p),
        onto in card.subtypes,
        o.id not in spliced,
        affordable_too?(s, p, card, id, costs, cost),
        with_text = %{card | spell: Doppelgang.Oracle.splice(card.spell, text)},
        enough_targets?(s, p, Card.targets(with_text), id, card),
        do: o
  end

  defp entwinable?(s, p, card, id, costs) do
    affordable_too?(s, p, card, id, costs, card.entwine) and
      modes(s, p, card, id, [all_modes(card)]) != []
  end

  defp all_modes(card), do: Enum.to_list(0..(length(card.spell.modes) - 1))

  ## Choices

  def apply(%State{pending: {:foretelling, p, _, _, _}} = s, {:activate, source, i}),
    do: Mana.activate(s, p, source, i)

  def apply(%State{pending: {:foretelling, p, _, _, _}} = s, :life_for_mana),
    do: Mana.life_for_mana(s, p)

  def apply(%State{pending: {:foretelling, p, id, cost, action}} = s, {:phyrexian, _} = symbol) do
    {cost, _} = Mana.less_for_life(paying_special(s), p, cost, symbol)

    s
    |> Doppelgang.Events.apply({:pay_life, p, 2})
    |> Map.put(:pending, {:foretelling, p, id, cost, action})
    |> pay_foretell()
  end

  def apply(%State{pending: {:foretelling, p, _, _, {:attack, _, _}}} = s, :decline),
    do: Doppelgang.Combat.attack_paid(%{s | pending: nil, priority: nil}, p, [], [])

  def apply(%State{pending: {:foretelling, p, _, _, {:block, _}}} = s, :decline),
    do: Doppelgang.Combat.blocks_paid(s, p, [])

  def apply(%State{pending: {:foretelling, p, _, _, _}} = s, :decline),
    do: Turn.give_priority(%{s | pending: nil}, p)

  # 702.143a: the card is exiled face down, and may be cast on a later turn for its
  # foretell cost. (Face down, only its owner should know what it is; the engine shows it
  # to everyone.)
  def apply(%State{pending: {:foretelling, p, id, cost, action}} = s, {:pay, colour}) do
    {pool, cost} = Mana.pay(State.player(s, p).mana, cost, colour)
    s = s |> State.update_player(p, &%{&1 | mana: pool}) |> State.event({:pay, p, colour})
    pay_foretell(%{s | pending: {:foretelling, p, id, cost, action}})
  end

  def apply(%State{pending: {:announcing, p, id, {mana, costs}, [step | rest]}} = s, choice) do
    card = spell(s, id).card

    {s, mana, costs} =
      case {step, choice} do
        # 702.33d: kicked, it costs its kicker too.
        {:kicker, :kick} ->
          s = kicked(s, p, id, card.kicker)
          {s, mana ++ card.kicker, costs}

        {:second_kicker, :kick} ->
          s = kicked(s, p, id, card.second_kicker)
          {s, mana ++ card.second_kicker, costs}

        {{:copy_for, keyword}, :copy} ->
          s =
            State.update_spell(s, id, fn spell ->
              %{spell | paid: Map.update(spell.paid, :copy_for, 1, &(&1 + 1))}
            end)

          {s, mana, copy_cost(s, spell(s, id), keyword) ++ costs}

        {:buyback, :buyback} ->
          {State.update_spell(s, id, &%{&1 | buyback: true}),
           mana ++ elem(both_parts(card.buyback), 0), elem(both_parts(card.buyback), 1) ++ costs}

        # 601.2b: the alternative chosen is paid in addition.
        {:additional, {:additional, i}} ->
          alternative = Enum.at(alternatives(s, p, card, id), i)
          {extra_mana, other} = split(alternative)
          paid = if alternative == [], do: 0, else: 1
          s = State.update_spell(s, id, &%{&1 | paid: Map.put(&1.paid, :additional, paid)})
          # 702.33d: a kicker cost that isn't mana.
          s =
            if kicks?(card.additional_kicks, i, paid),
              do: State.update_spell(s, id, &%{&1 | kicked: true}),
              else: s

          s =
            if match?({:bargain, ^i}, card.additional_kicks),
              do: State.update_spell(s, id, &%{&1 | bargained: true}),
              else: s

          s =
            if card.additional_kicks == true and paid == 1,
              do: State.event(s, {:kicked, p, id}),
              else: s

          {s, mana ++ extra_mana, other ++ costs}

        # 702.174a: promising the gift costs nothing; the opponent gets it as the spell resolves.
        {:gift, :gift} ->
          {State.update_spell(s, id, &%{&1 | gifted: true}), mana, costs}

        {:bargain, :bargain} ->
          s = State.update_spell(s, id, &%{&1 | bargained: true})
          {s, mana, [{:sacrifice_a, @bargain} | costs]}

        # 702.180a: the creature tapped takes its power off the generic mana.
        {:harmonize, {:harmonize, o}} ->
          {s, mana} = harmonized(s, o, mana)
          {State.event(s, {:tap, o}), mana, costs}

        # Waterbend: the mana not paid by tapping is paid as mana.
        {:waterbend, {:waterbend, k}} ->
          s =
            s
            |> State.update_spell(id, &%{&1 | paid: Map.put(&1.paid, :waterbend, 1)})
            |> State.event({:bend, :waterbend, p})

          {s, mana ++ waterbend_mana(card, k), waterbend_taps(card, k) ++ costs}

        # 702.175a offspring (once), 702.157a squad (any number of times): optional
        # additional costs.
        # 702.33c-d multikicker, kicked if it's paid at least once.
        {kind, {kind, n}} when kind in [:offspring, :squad, :multikicker] ->
          s = State.update_spell(s, id, &%{&1 | paid: Map.put(&1.paid, kind, n)})
          kicked? = kind == :multikicker and n > 0
          s = if kicked?, do: State.update_spell(s, id, &%{&1 | kicked: true}), else: s
          s = if kicked?, do: State.event(s, {:kicked, p, id}), else: s
          {s, mana ++ List.flatten(List.duplicate(Map.fetch!(card, kind), n)), costs}

        # Sacrificed as a cost, and a copy for each.
        {:sacrifice_copies, {:sacrifice_copies, n}} ->
          s = State.update_spell(s, id, &%{&1 | replicated: n})
          {s, mana, List.duplicate({:sacrifice_a, card.sacrifice_copies}, n) ++ costs}

        {:replicate, {:replicate, n}} ->
          s = State.update_spell(s, id, &%{&1 | replicated: n})

          case card.replicate do
            {:energy, e} -> {s, mana, if(n == 0, do: costs, else: costs ++ [{:energy, e * n}])}
            _ -> {s, mana ++ List.flatten(List.duplicate(card.replicate, n)), costs}
          end

        # 702.47b: the card's text is added to the spell's, and it stays in the hand.
        {:splice, {:splice, card_id}} ->
          %{card: %{splice: splice}} = Enum.find(State.hand(s, p), &(&1.id == card_id))

          s =
            s
            |> State.update_spell(id, fn o ->
              spell = Doppelgang.Oracle.splice(o.card.spell, splice.text)
              %{o | card: %{o.card | spell: spell}, spliced: [card_id | o.spliced]}
            end)
            |> State.event({:spliced, p, id, card_id})

          {more, others} = both_parts(splice.cost)
          {s, mana ++ more, others ++ costs}

        # 702.42b: entwined, every mode is chosen and the entwine cost is added.
        {:entwine, :entwine} ->
          chosen = all_modes(card)

          s =
            s
            |> State.update_spell(id, &%{&1 | modes: chosen})
            |> State.event({:entwined, p, id})
            |> State.event({:modes, p, id, chosen})

          {more, others} = both_parts(card.entwine)
          {s, mana ++ more, others ++ costs}

        # 700.2a: the chosen modes; targets are asked for only for those (the rest stay nil).
        {:modes, {:modes, chosen}} ->
          s =
            s
            |> State.update_spell(id, &%{&1 | modes: chosen})
            |> State.event({:modes, p, id, chosen})

          {s, mana ++ mode_cost(card, chosen), costs ++ mode_other_costs(card, chosen)}

        {:x, {:x, n}} ->
          colour =
            case spell(s, id) do
              %{ability: %{x_colour: colour}} -> colour
              _ -> nil
            end

          s = s |> State.update_spell(id, &%{&1 | x: n}) |> State.event({:x, p, id, n})
          {s, with_x(mana, n, colour), with_x_costs(costs, n)}

        {_, _declined} ->
          {s, mana, costs}
      end

    # Another card may be spliced onto it, too.
    rest = if match?({:splice, _}, choice), do: [:splice | rest], else: rest
    # Entwined, the modes are chosen already.
    rest = if {step, choice} == {:entwine, :entwine}, do: rest -- [:modes], else: rest
    announce(%{s | pending: nil}, p, id, {mana, costs}, rest)
  end

  # 701.17a: sacrificing a permanent as a cost.
  def apply(
        %State{pending: {:casting, p, id, [{:cost, :sacrifice, _} | rest], cost}} = s,
        {:sacrifice, target}
      ) do
    object = State.permanent(s, target)
    power = Characteristics.power(s, object)
    value = Target.mana_value(s, object)

    s
    |> State.sacrifice(p, object)
    |> State.update_spell(
      id,
      &%{
        &1
        | sacrificed_power: power,
          sacrificed_mana_value: value,
          sacrificed_subtypes: Characteristics.subtypes(s, object)
      }
    )
    |> continue(p, id, rest, cost)
  end

  def apply(
        %State{pending: {:casting, p, id, [{:cost, :emerge, _} | rest], cost}} = s,
        {:sacrifice, target}
      ) do
    object = State.permanent(s, target)
    cost = Mana.reduce_generic(cost, Card.mana_value(object.card))
    s |> State.sacrifice(p, object) |> continue(p, id, rest, cost)
  end

  # An ability remembers the tapped creature's power (station puts that many counters).
  def apply(%State{pending: {:casting, p, id, [{:cost, :tap, _} | rest], cost}} = s, {:tap, o}) do
    tapped = State.permanent(s, o)

    # (Of a creature that stations by its toughness, when that's more.)
    power =
      if station?(s, id) and Characteristics.has?(s, tapped, :stations_toughness),
        do: Characteristics.toughness(s, tapped),
        else: Characteristics.power(s, tapped)

    s
    |> State.tap(o)
    |> State.update_spell(id, fn
      %{ability: %{} = ability} = spell ->
        %{spell | ability: Map.put(ability, :tapped_power, power)}

      spell ->
        spell
    end)
    |> State.event({:tap, o})
    |> continue(p, id, rest, cost)
  end

  # 702.122a: crewing, a creature at a time until their total power is enough.
  def apply(
        %State{pending: {:casting, p, id, [{:cost, :crew, n} | rest], cost}} = s,
        {:tap, target}
      ) do
    left = n - crewing_power(s, State.permanent(s, target), source_of(s, id))
    rest = if left > 0, do: [{:cost, :crew, left} | rest], else: rest

    s
    |> State.tap(target)
    |> State.event({:crew, p, target})
    # 702.122c: which creature crewed what ("target creature that crewed it this turn").
    |> then(
      &if(vehicle?(s, source_of(s, id)),
        do: State.event(&1, {:crewed, target, source_of(s, id)}),
        # 702.171c: or saddled.
        else: State.event(&1, {:saddled, target, source_of(s, id)})
      )
    )
    |> continue(p, id, rest, cost)
  end

  def apply(
        %State{pending: {:casting, p, id, [{:cost, :teamwork, n} | rest], cost}} = s,
        {:tap, target}
      ) do
    left = n - max(Characteristics.power(s, State.permanent(s, target)), 0)
    rest = if left > 0, do: [{:cost, :teamwork, left} | rest], else: rest

    s
    |> State.tap(target)
    |> State.event({:teamwork, p, target})
    |> continue(p, id, rest, cost)
  end

  def apply(
        %State{pending: {:casting, p, id, [{:cost, :remove_counter, {kind, r}} | rest], cost}} =
          s,
        {:remove_counter, o}
      ) do
    # One action: what fits as it's paid does for all of it, though a Spacecraft with fewer
    # charge counters is no creature any more.
    fits = [
      {:ids,
       Enum.uniq(choosable(s, p, {:cost, :remove_counter, {kind, r}}, source_of(s, id), id))}
    ]

    rest =
      for c <- rest,
          do:
            if(c == {:cost, :remove_counter, {kind, r}},
              do: put_elem(c, 2, {kind, {:permanent, fits}}),
              else: c
            )

    s
    |> Doppelgang.Activation.remove_counters(o, counter_kind(s, o, kind), 1)
    |> continue(p, id, rest, cost)
  end

  def apply(
        %State{pending: {:casting, p, id, [{:cost, :remove_counters, n} | rest], cost}} = s,
        {:remove_counters, kind}
      ) do
    s
    |> Doppelgang.Activation.remove_counters(source_of(s, id), kind, n)
    |> continue(p, id, rest, cost)
  end

  def apply(
        %State{pending: {:casting, p, id, [{:cost, :discard, _} | rest], cost}} = s,
        {:discard, o}
      ) do
    {_card, s} = State.discard(s, p, o)
    continue(s, p, id, rest, cost)
  end

  # The type chosen, for what the spell says of "the chosen type"; then the creatures beheld.
  def apply(
        %State{
          pending: {:casting, p, id, [{:cost, :choose, {:behold_of_type, n}} | rest], cost}
        } = s,
        {:choose, type}
      ) do
    behold = List.duplicate({:cost, :choose, {:behold, type}}, n)

    s
    |> State.update_spell(id, &%{&1 | chosen_type: type})
    |> State.event({:choose_type, p, id, type})
    |> continue(p, id, behold ++ rest, cost)
  end

  # 701.57a.
  def apply(
        %State{pending: {:casting, p, id, [{:cost, :choose, {:forage}} | rest], cost}} = s,
        {:choose, way}
      ) do
    foraged = [{:cost, :forages, nil}]

    case way do
      :three_cards ->
        continue(s, p, id, List.duplicate(@other_card, 3) ++ foraged ++ rest, cost)

      food ->
        s
        |> State.sacrifice(p, State.permanent(s, food))
        |> continue(p, id, foraged ++ rest, cost)
    end
  end

  # 701.3d: "Unattach an Equipment from ~". It's chosen before the targets, as what it's worth may be
  # what's divided among them (601.2d).
  def apply(
        %State{
          pending: {:casting, p, id, [{:cost, :choose, {:unattach, _}} | rest], cost}
        } = s,
        {:choose, o}
      ) do
    value = Target.mana_value(s, State.permanent(s, o))

    worth =
      &if(match?({:divided, _, :unattached_value}, &1), do: put_elem(&1, 2, value), else: &1)

    rest =
      Enum.flat_map(rest, fn
        {:divided, _, :unattached_value} = divided -> divided_targets([worth.(divided)])
        choice -> [choice]
      end)

    s
    |> State.set_attached(o, nil)
    |> State.update_spell(id, fn %{ability: ability} = spell ->
      %{spell | ability: %{ability | targets: Enum.map(ability.targets, worth)}}
    end)
    |> continue(p, id, rest, cost)
  end

  # Counters put on the one chosen (blight, 701.68a).
  def apply(
        %State{
          pending: {:casting, p, id, [{:cost, :choose, {:put_counters, kind, n, _}} | rest], cost}
        } = s,
        {:choose, o}
      ),
      do: s |> State.add_counters(o, kind, n, p) |> continue(p, id, rest, cost)

  # "Behold a Kithkin and exile it": linked to what the spell becomes (607.2a).
  def apply(
        %State{
          pending: {:casting, p, id, [{:cost, :choose, {:behold_exile, _}} | rest], cost}
        } = s,
        {:choose, o}
      ) do
    {owner, exiled, s} =
      case State.permanent(s, o) do
        %{} = permanent ->
          {exiled, s} = State.leave_battlefield(s, permanent, :exile)
          {permanent.owner, exiled, s}

        nil ->
          {exiled, s} = State.move(s, p, :hand, o, :exile)
          {p, exiled, State.event(s, {:exile_from_hand, p, exiled.card.name})}
      end

    s
    |> State.link_exile(id, owner, exiled.id, false)
    |> State.event({:chose, p, id, o})
    |> continue(p, id, rest, cost)
  end

  # Kept as `{:permanent | :card, id, power}`: a revealed card's power, or a creature's
  # as it last was if it leaves before the spell resolves (608.2h).
  def apply(
        %State{pending: {:casting, p, id, [{:cost, :choose, _} | rest], cost}} = s,
        {:choose, o}
      ) do
    {chosen, s} =
      case State.permanent(s, o) do
        %{} = creature ->
          {{:permanent, o, Characteristics.power(s, creature)}, s}

        nil ->
          case Enum.find(State.hand(s, p), &(&1.id == o)) do
            %{card: card} ->
              {{:card, o, card.power}, State.event(s, {:reveal_in_hand, p, card.name})}

            nil ->
              %{card: card} = Enum.find(State.player(s, p).exile, &(&1.id == o))
              {{:card, o, card.power}, s}
          end
      end

    rest =
      for choice <- rest do
        case choice do
          {:cost, :choose, {:behold, subtype}} -> {:cost, :choose, {:behold, subtype, [o]}}
          {:cost, :choose, {:behold, subtype, b}} -> {:cost, :choose, {:behold, subtype, [o | b]}}
          _ -> choice
        end
      end

    s
    |> State.update_spell(id, &%{&1 | chosen: chosen})
    |> State.event({:chose, p, id, o})
    |> continue(p, id, rest, cost)
  end

  def apply(
        %State{pending: {:casting, p, id, [{:cost, :return, _} | rest], cost}} = s,
        {:return, o}
      ) do
    attacking = s.attack_targets[o]
    returned = State.permanent(s, o)
    {_, s} = State.leave_battlefield(s, returned, :hand)
    # (Its mana value, for what the spell becomes: "the mana value of the returned creature".)
    value = Target.mana_value(s, returned)

    s
    |> State.update_spell(
      id,
      &%{&1 | returned_attacking: attacking, paid: Map.put(&1.paid, :returned_value, value)}
    )
    |> continue(p, id, rest, cost)
  end

  def apply(
        %State{pending: {:casting, p, id, [{:cost, :evidence, n} | rest], cost}} = s,
        {:exile, o}
      ) do
    {card, s} = State.move(s, p, :graveyard, o, :exile)
    left = n - Card.mana_value(card.card)
    rest = if left > 0, do: [{:cost, :evidence, left} | rest], else: rest

    s = State.event(s, {:exile_from_graveyard, p, card.card.name})

    # 607.2a: exiled with the permanent whose ability it pays for.
    s =
      case Enum.find(s.stack, &(&1.id == id)) do
        %{ability: %{source: source}} when source != nil ->
          State.link_exile(s, source, p, card.id, false)

        _ ->
          s
      end

    s = if left > 0, do: s, else: State.event(s, {:collects_evidence, p})
    continue(s, p, id, rest, cost)
  end

  def apply(%State{pending: {:casting, p, id, [{:cost, :worth, _} | rest], cost}} = s, :done),
    do: continue(s, p, id, rest, cost)

  def apply(
        %State{pending: {:casting, p, id, [{:cost, :worth, {r, n, _}} | rest], cost}} = s,
        {:exile, o}
      ) do
    permanent = State.permanent(s, o)
    left = n - Target.mana_value(s, permanent)
    {_, s} = State.leave_battlefield(s, permanent, :exile)
    rest = if left > 0, do: [{:cost, :worth, {r, left, false}} | rest], else: rest
    continue(s, p, id, rest, cost)
  end

  def apply(
        %State{pending: {:casting, p, id, [{:cost, :exile, _} = choice | rest], cost}} = s,
        {:exile, o}
      ) do
    s =
      case {State.permanent(s, o), choice} do
        {nil, {:cost, :exile, {:hand, _}}} ->
          {card, s} = State.move(s, p, :hand, o, :exile)

          s
          |> State.event({:exile_from_hand, p, card.card.name})
          |> State.event({:exiled_card, p, card.id})

        {nil, _} ->
          {card, s} = State.move(s, p, :graveyard, o, :exile)

          s
          |> State.event({:exile_from_graveyard, p, card.card.name})
          |> State.event({:exiled_card, p, card.id})
          |> State.update_spell(id, fn
            %{ability: %{} = ability} = spell ->
              cards = Map.get(ability, :exiled_as_cost, []) ++ [{p, card.id}]
              %{spell | ability: Map.put(ability, :exiled_as_cost, cards)}

            spell ->
              spell
          end)
          |> exiled_for(id, p, card.id)

        # An ability knows the cards exiled for it ("return all cards exiled with ~").
        {permanent, _} ->
          {exiled, s} = State.leave_battlefield(s, permanent, :exile)
          s = State.event(s, {:exiled_card, permanent.owner, exiled.id})

          State.update_spell(s, id, fn
            %{ability: %{} = ability} = spell when not permanent.token ->
              cards = Map.get(ability, :exiled_as_cost, []) ++ [{permanent.owner, exiled.id}]
              %{spell | ability: Map.put(ability, :exiled_as_cost, cards)}

            spell ->
              spell
          end)
      end

    continue(s, p, id, rest, cost)
  end

  def apply(
        %State{pending: {:casting, p, id, [{:cost, :card_types, {n, types}} | rest], cost}} = s,
        choice
      ) do
    case choice do
      {:exile, o} ->
        {card, s} = State.move(s, p, :graveyard, o, :exile)
        types = Enum.uniq(types ++ card.card.types)

        s
        |> State.event({:exile_from_graveyard, p, card.card.name})
        |> continue(p, id, [{:cost, :card_types, {n, types}} | rest], cost)

      :done ->
        continue(s, p, id, rest, cost)
    end
  end

  def apply(
        %State{pending: {:casting, p, id, [{:cost, :symbols, {colour, n}} | rest], cost}} = s,
        choice
      ) do
    case choice do
      {:exile, o} ->
        {card, s} = State.move(s, p, :graveyard, o, :exile)
        left = {:cost, :symbols, {colour, n - Card.symbols_of(card.card, colour)}}

        s
        |> State.event({:exile_from_graveyard, p, card.card.name})
        |> State.update_spell(id, fn %{ability: %{} = ability} = spell ->
          cards = Map.get(ability, :exiled_as_cost, []) ++ [{p, card.id}]
          %{spell | ability: Map.put(ability, :exiled_as_cost, cards)}
        end)
        |> continue(p, id, [left | rest], cost)

      :done ->
        continue(s, p, id, rest, cost)
    end
  end

  def apply(%State{pending: {:casting, p, id, [_ | rest], cost}} = s, :no_target) do
    s
    |> State.update_spell(id, &%{&1 | targets: &1.targets ++ [nil]})
    |> continue(p, id, rest, cost)
  end

  def apply(%State{pending: {:casting, p, id, [{:any_number_of, _} | rest], cost}} = s, :done),
    do: continue(s, p, id, rest, cost)

  def apply(
        %State{pending: {:casting, p, id, [{:any_number_of, _} = req | rest], cost}} = s,
        {:target, target}
      ) do
    s
    |> State.update_spell(id, &%{&1 | targets: &1.targets ++ [target]})
    |> State.event({:target, p, id, target})
    |> continue(p, id, [req | rest], cost)
  end

  def apply(%State{pending: {:casting, p, id, [{:any_number, r, n} | rest], cost}} = s, choice) do
    s =
      case choice do
        {:target, target} ->
          s
          |> State.update_spell(id, &%{&1 | targets: &1.targets ++ [target]})
          |> State.event({:target, p, id, target})

        :done ->
          s
      end

    # (The targets damage is divided among come after the spell's others.)
    chosen = length(spell(s, id).targets) - Target.divided_from(spell(s, id))

    cond do
      choice != :done and chosen < n ->
        continue(s, p, id, [{:any_number, r, n} | rest], cost)

      chosen == 0 ->
        s |> State.update_spell(id, &%{&1 | division: []}) |> continue(p, id, rest, cost)

      # With one target, it gets all the damage.
      chosen == 1 ->
        division = [divided_total(spell(s, id)) || n]
        s |> State.update_spell(id, &%{&1 | division: division}) |> continue(p, id, rest, cost)

      true ->
        total = divided_total(spell(s, id)) || n

        s
        |> State.update_spell(id, &%{&1 | division: []})
        |> continue(p, id, [{:divide, total} | rest], cost)
    end
  end

  def apply(%State{pending: {:casting, p, id, [{:divide, left} | rest], cost}} = s, {:divide, n}) do
    s = State.update_spell(s, id, &divide(&1, [n]))

    if undivided(spell(s, id)) == 1,
      do:
        s
        |> State.update_spell(id, &divide(&1, [left - n]))
        |> continue(p, id, rest, cost),
      else: continue(s, p, id, [{:divide, left - n} | rest], cost)
  end

  def apply(%State{pending: {:casting, p, id, [_ | rest], cost}} = s, {:target, target}) do
    s
    |> State.update_spell(id, &%{&1 | targets: &1.targets ++ [target]})
    |> State.event({:target, p, id, target})
    |> continue(p, id, rest, cost)
  end

  def apply(%State{pending: {:casting, p, id, [], cost}} = s, {:pay, colour}) do
    {pool, left} = Mana.pay(State.player(s, p).mana, cost, colour)
    spent = Mana.spent_as(colour, cost, left)
    given = Mana.rider_gives(colour, spell(s, id))
    cost = left

    # Mana a creature made is spent first, where there's a choice of the same mana.
    by_creature = Map.get(State.player(s, p).creature_mana, colour, 0)

    s =
      if by_creature > 0 do
        s
        |> State.update_player(
          p,
          &%{&1 | creature_mana: Map.put(&1.creature_mana, colour, by_creature - 1)}
        )
        |> State.update_spell(id, &%{&1 | creature_mana: &1.creature_mana + 1})
      else
        s
      end

    # And so is mana whose source is asked about.
    s =
      case List.keytake(State.player(s, p).known_mana, colour, 0) do
        {{_, from}, left} ->
          s
          |> State.update_player(p, &%{&1 | known_mana: left})
          |> State.update_spell(id, &%{&1 | mana_from: [from | &1.mana_from]})

        nil ->
          s
      end

    # And so is what a Treasure made.
    by_treasure = Map.get(State.player(s, p).treasure_mana, colour, 0)

    s =
      if by_treasure > 0 do
        s
        |> State.update_player(
          p,
          &%{&1 | treasure_mana: Map.put(&1.treasure_mana, colour, by_treasure - 1)}
        )
        |> State.update_spell(id, &%{&1 | treasure_mana: &1.treasure_mana + 1})
      else
        s
      end

    s
    |> State.update_player(p, &%{&1 | mana: pool})
    |> State.update_spell(id, &%{&1 | spent: Map.update(&1.spent, spent, 1, fn n -> n + 1 end)})
    # 106.6: what the mana gives the spell ("that spell can't be countered").
    |> then(
      &case given do
        nil -> &1
        {:enters_with, counters} -> State.add_effect(&1, id, %{enters_with: counters})
        keyword -> State.add_effect(&1, id, %{keywords: [keyword]})
      end
    )
    |> State.event({:pay, p, colour})
    |> continue(p, id, [], cost)
  end

  def apply(%State{pending: {:casting, p, id, [], cost}} = s, {:convoke, creature}) do
    spell = spell(s, id)
    paying = Mana.spending(s, spell)
    kinds = tap_kinds(paying, spell, spell.card)
    o = State.permanent(paying, creature)
    [{symbol, _}] = payable_ways(paying, p, spell.card, cost, o, kinds)
    convoke(s, creature, symbol)
  end

  def apply(%State{pending: {:casting, _, _, [], _}} = s, {:convoke, creature, symbol}),
    do: convoke(s, creature, symbol)

  # 107.4f, 119.4: paying 2 life for a Phyrexian symbol, or for mana that life may pay for.
  def apply(%State{pending: {:casting, p, id, [], cost}} = s, {:phyrexian, _} = symbol) do
    paying = Mana.spending(s, spell(s, id))
    {left, phyrexian?} = Mana.less_for_life(paying, p, cost, symbol)
    once = Mana.once_for_life_colour(paying, p, cost, symbol)

    s
    |> Doppelgang.Events.apply({:pay_life, p, 2})
    # 702.150a: compleated counts the Phyrexian symbols.
    |> State.update_spell(
      id,
      &%{
        &1
        | phyrexian_life: &1.phyrexian_life + if(phyrexian?, do: 1, else: 0),
          life_reduced: if(once, do: [once | &1.life_reduced], else: &1.life_reduced)
      }
    )
    |> continue(p, id, [], left)
  end

  def apply(%State{pending: {:casting, p, id, [], cost}} = s, {:delve, card}) do
    {exiled, s} = State.move(s, p, :graveyard, card, :exile)

    s
    |> State.update_spell(id, &%{&1 | delved: [exiled.card.types | &1.delved]})
    |> State.event({:delve, p, exiled.card.name})
    |> continue(p, id, [], Mana.reduce_generic(cost, 1))
  end

  # "Collect evidence X, where X is the total mana value of the permanents ~ targets": no more than
  # there's evidence for.
  defp evident(options, s, p, id, later) do
    if {:cost, :evidence, :targets} in later do
      most = evidence(s, p, id)
      targets = spell(s, id).targets

      Enum.filter(options, fn
        {:target, t} -> targets_value(s, [t | targets]) <= most
        _ -> true
      end)
    else
      options
    end
  end

  defp evidence(s, p, id),
    do: Enum.sum(for o <- State.player(s, p).graveyard, o.id != id, do: Card.mana_value(o.card))

  defp targets_value(s, targets) do
    Enum.sum(
      for {:permanent, id} <- targets, o = State.permanent(s, id), do: Target.mana_value(s, o)
    )
  end

  # 601.2f-h: a spell that costs more or less for its targets can't be given one that leaves
  # its cost unpayable, whatever's chosen for those asked for after it (`later`).
  defp payable_targets(options, s, p, id, cost, asked, later) do
    options = evident(options, s, p, id, later)

    case spell(s, id) do
      %{target_reduced: false, ability: nil, card: card} = spell ->
        if TargetCost.none?(s, p) and card.strive == [] and
             not Enum.any?(card.cost_reductions, &if_targets?/1) do
          options
        else
          s = Mana.spending(s, spell)
          kinds = tap_kinds(s, spell, card)

          chosen =
            for {t, i} <- Enum.with_index(spell.targets),
                t != nil,
                do: {spell |> Target.requirement(i) |> unwrap() |> unrelated(), t}

          payable =
            Enum.filter(options, fn option ->
              {targets, rest} =
                case {option, later} do
                  {{:target, t}, _} -> {chosen ++ [{unrelated(unwrap(asked)), t}], later}
                  # No more of "any number of targets".
                  {:done, [_ | rest]} -> {chosen, rest}
                  {:no_target, _} -> {chosen, later}
                end

              life = TargetCost.life_at_best(s, p, card, id, rest, targets)
              cost = TargetCost.at_best(s, p, card, id, cost, rest, targets)
              targets = Enum.map(targets, &elem(&1, 1))
              less = target_reduction(s, p, card, targets)

              (life == 0 or life <= State.player(s, p).life) and
                left_payable?(s, p, card, taken_off(cost, less), kinds)
            end)

          if payable == [], do: options, else: payable
        end

      # An ability that costs less for its target.
      %{target_reduced: false, ability: %{target_reductions: [_ | _] = reductions}} = ability ->
        s = Mana.spending(s, ability)

        payable =
          Enum.filter(options, fn
            {:target, t} ->
              n = Activation.target_reduction(s, reductions, [t])
              left = Mana.reduce_generic(cost, n)
              left == [] or Mana.affordable?(s, p, left)

            _ ->
              true
          end)

        if payable == [], do: options, else: payable

      _ ->
        options
    end
  end

  defp if_targets?({_n, {:if_targets, _}}), do: true
  defp if_targets?(_reduction), do: false

  # 601.2f: costs that are more or less for the spell's targets, once they're chosen.
  defp reduce_for_targets(s, p, id, cost) do
    case Enum.find(s.stack, &(&1.id == id)) do
      %{target_reduced: false, ability: nil, card: card} = spell ->
        less = target_reduction(s, p, card, spell.targets)
        cost = TargetCost.with_targets(s, p, card, cost, spell.targets)
        s = State.update_spell(s, id, &%{&1 | target_reduced: true})

        s =
          case TargetCost.life(s, p, spell.targets) do
            0 -> s
            life -> Doppelgang.Events.apply(s, {:pay_life, p, life})
          end

        {s, taken_off(cost, less)}

      %{target_reduced: false, ability: %{target_reductions: [_ | _] = reductions}} = ability ->
        n = Activation.target_reduction(s, reductions, ability.targets)
        s = State.update_spell(s, id, &%{&1 | target_reduced: true})
        {s, if(n > 0, do: Mana.reduce_generic(cost, n), else: cost)}

      _ ->
        {s, cost}
    end
  end

  # The reduction if some target the spell could choose makes it cost less.
  # (One that makes it dearer counts only if any would.)
  defp cheapest_by_target(s, p, card) do
    for {n, {:if_targets, requirement}} <- card.cost_reductions,
        meets = &target_meets?(s, &1, requirement, p),
        Enum.any?(Card.targets(card), fn t ->
          candidates = candidates(s, t, p, nil, card)

          if is_integer(n) and n < 0,
            do: candidates != [] and Enum.all?(candidates, meets),
            else: Enum.any?(candidates, meets)
        end),
        do: n
  end

  # Generic mana and coloured symbols off a cost.
  defp taken_off(cost, []), do: cost

  defp taken_off(cost, reductions) do
    {generic, symbols} = Enum.split_with(reductions, &is_integer/1)
    Mana.reduce_generic(cost -- symbols, Enum.sum(generic))
  end

  # "Each modified creature you controlled as you cast this spell": as it is once it's cast,
  # its costs paid (601.2i).
  defp as_cast(s, p, id) do
    case Enum.find(s.stack, &(&1.id == id)) do
      %{ability: nil, card: %{as_cast: [_ | _] = facts}} ->
        State.update_spell(s, id, fn spell ->
          %{spell | as_cast: Map.new(facts, &{&1, Doppelgang.Resolution.fact(s, p, &1)})}
        end)

      _ ->
        s
    end
  end

  # Each of them, {n} for each `{n, {:if_targets, requirement}}` that one of the chosen
  # `targets` meets.
  defp target_reduction(s, p, card, targets) do
    for {n, {:if_targets, requirement}} <- card.cost_reductions,
        Enum.any?(targets, &target_meets?(s, &1, requirement, p)),
        do: n
  end

  defp target_meets?(s, {:spell, id}, {:spell, filters}, p) do
    case Enum.find(s.stack, &(&1.id == id)) do
      nil -> false
      spell -> Target.spell?(spell, filters, p, s)
    end
  end

  defp target_meets?(_s, _target, {:spell, _}, _p), do: false

  defp target_meets?(s, {:permanent, id}, requirement, p) do
    case State.permanent(s, id) do
      nil -> false
      o -> Target.matches?(s, o, requirement, p)
    end
  end

  defp target_meets?(_s, _target, _requirement, _p), do: false

  # Shares of the next targets, and none for those not chosen after them ("up to").
  defp divide(spell, shares) do
    division = (spell.division || []) ++ shares
    none = spell |> undecided(division) |> Enum.take_while(&is_nil/1) |> Enum.map(fn _ -> 0 end)
    %{spell | division: division ++ none}
  end

  # How many targets have no share yet.
  defp undivided(spell), do: spell |> undecided(spell.division) |> Enum.count(& &1)

  defp undecided(spell, division),
    do: Enum.drop(spell.targets, Target.divided_from(spell) + length(division))

  @doc """
  601.2d: "distribute two +1/+1 counters among one or two target creatures": what's divided among
  the targets once they're chosen, `[{:share, n}]`, or `[]`.
  """
  def shared(effects) do
    Enum.find_value(effects, [], fn
      {:put_counters, _kind, {:amount, {:divided, n, _}}, _} -> [{:share, n}]
      _ -> nil
    end)
  end

  @doc """
  Moves casting (or activating, see `Doppelgang.Activation`) on: the next
  target or cost choice, then the mana, then the player receives priority.
  `left` holds target requirements, `:unchosen` (a target of a mode not
  chosen), and costs: `{:cost, :sacrifice, requirement}` (a choice) and
  `{:cost, :life, n}` (paid at once, 119.4).
  """
  def continue(s, p, id, [], cost) do
    {s, cost} = reduce_for_targets(s, p, id, cost)
    # {0} is a cost of nothing to pay (118.5), though it's still a cost to meet.
    cost = Enum.reject(cost, &(&1 == 0))
    s = Activation.pay_other_costs(s, id)

    if cost == [] and match?([%{id: ^id, ability: %{face_up: true}} | _], s.stack) do
      # 116.2b: turning it face up doesn't use the stack; only its cost was paid there.
      [%{ability: %{source: source}} | stack] = s.stack
      s = %{s | stack: stack, pending: nil, passed: MapSet.new()}
      s = if State.permanent(s, source), do: State.turn_face_up(s, p, source), else: s
      Turn.give_priority(s, p)
    else
      paid(s, p, id, cost)
    end
  end

  # The targets are chosen: the mana is what it is with them, for the costs that must leave it
  # payable.
  def continue(s, p, id, [{:cost, :evidence, :targets} | costs], cost) do
    case targets_value(s, spell(s, id).targets) do
      0 -> s |> State.event({:collects_evidence, p}) |> continue(p, id, costs, cost)
      n -> continue(s, p, id, [{:cost, :evidence, n} | costs], cost)
    end
  end

  def continue(s, p, id, [{:cost, _, _} | _] = costs, cost) do
    {s, cost} = reduce_for_targets(s, p, id, cost)
    pay_cost(s, p, id, costs, cost)
  end

  # No target to divide among (X was 0): nothing to choose.
  def continue(s, p, id, [{:share, n} | rest], cost) do
    targets = spell(s, id).targets

    if Enum.count(targets, & &1) > 1 do
      s
      |> State.update_spell(id, &divide(&1, []))
      |> continue(p, id, [{:divide, n} | rest], cost)
    else
      # The one there is gets them all.
      division = for t <- targets, do: if(t, do: n, else: 0)
      s |> State.update_spell(id, &%{&1 | division: division}) |> continue(p, id, rest, cost)
    end
  end

  def continue(s, p, id, [{:any_number, _, 0} | rest], cost), do: continue(s, p, id, rest, cost)

  def continue(s, p, id, [:unchosen | rest], cost) do
    s
    |> State.update_spell(id, &%{&1 | targets: &1.targets ++ [nil]})
    |> continue(p, id, rest, cost)
  end

  # 601.2c: with every candidate chosen already, there are no more to choose.
  def continue(s, p, id, [{:any_number_of, r} | rest] = targets, cost) do
    chosen = spell(s, id).targets

    done? = &(&1 in chosen or not Doppelgang.Target.together?(s, r, chosen, &1))

    if Enum.all?(candidates(s, r, p, id), done?),
      do: continue(s, p, id, rest, cost),
      else: %{s | pending: {:casting, p, id, targets, cost}}
  end

  # 601.2c: an "up to" target with nothing to choose is left out.
  def continue(s, p, id, [{:up_to, _} = requirement | _] = targets, cost) do
    if target_options(s, p, id, requirement) == [:no_target],
      do: __MODULE__.apply(%{s | pending: {:casting, p, id, targets, cost}}, :no_target),
      else: %{s | pending: {:casting, p, id, targets, cost}}
  end

  def continue(s, p, id, targets, cost) do
    s = %{s | pending: {:casting, p, id, targets, cost}}

    if match?(%Decision{kind: :target, options: []}, decision(s)),
      do: impossible(s, p, id),
      else: s
  end

  defp paid(s, p, id, cost) do
    if cost == [] do
      s = as_cast(s, p, id)
      s = State.event(%{s | pending: nil, passed: MapSet.new()}, {:cast_complete, p, id})

      # 608.2g: cast while something resolves, which goes on from there.
      if s.resume do
        s = Doppelgang.Resolution.resume(s)
        if s.pending == nil, do: Turn.give_priority(s, s.active), else: s
      else
        Turn.give_priority(s, p)
      end
    else
      %{s | pending: {:casting, p, id, [], cost}}
    end
  end

  # 601.2e, 602.2b, 733.1: a target it needs isn't there, so it can't be cast or activated after all: the
  # game goes back to before it was (nothing has been paid yet: targets come before costs), and it isn't
  # offered again this turn (`State.impossible`). What may be cast is checked before it's offered, so this is
  # only for what that check doesn't foresee.
  defp impossible(s, p, id) do
    object = spell(s, id)

    {back, s} =
      if object.ability != nil or object.copy or object.cast_from in [nil, :stack] do
        source = object.ability && object.ability[:source]
        {source, %{s | stack: Enum.reject(s.stack, &(&1.id == id))}}
      else
        {card, s} = State.move(s, object.owner, :stack, id, object.cast_from)
        {card.id, s}
      end

    s =
      State.event(
        %{s | pending: nil, impossible: [back | s.impossible]},
        {:removed, object.card.name, id}
      )

    if s.resume do
      s = Doppelgang.Resolution.resume(s)
      if s.pending == nil, do: Turn.give_priority(s, s.active), else: s
    else
      Turn.give_priority(s, p)
    end
  end

  # 119.4: paying life is losing that much.
  defp pay_cost(s, p, id, [{:cost, :life, n} | rest], cost) do
    s
    |> Doppelgang.Events.apply({:pay_life, p, n})
    |> continue(p, id, rest, cost)
  end

  # 701.9b: "discard a card at random".
  defp pay_cost(s, p, id, [{:cost, :discard_random, n} | rest], cost),
    do: s |> State.discard_random(p, n) |> continue(p, id, rest, cost)

  # 701.57.
  defp pay_cost(s, p, id, [{:cost, :forages, _} | rest], cost),
    do: s |> State.event({:forages, p}) |> continue(p, id, rest, cost)

  # 122.1f.
  defp pay_cost(s, p, id, [{:cost, :energy, n} | rest], cost),
    do: s |> State.pay_energy(p, n) |> continue(p, id, rest, cost)

  # "Remove a counter" from a permanent with only one kind of counter: nothing to choose.
  defp pay_cost(s, p, id, [{:cost, :remove_counters, n} | rest], cost) do
    source = source_of(s, id)

    case for {kind, m} <- State.permanent(s, source).counters, m >= n, do: kind do
      [kind] -> s |> Activation.remove_counters(source, kind, n) |> continue(p, id, rest, cost)
      _ -> %{s | pending: {:casting, p, id, [{:cost, :remove_counters, n} | rest], cost}}
    end
  end

  # No card left to exile for its card types.
  defp pay_cost(s, p, id, [{:cost, kind, _} | rest] = left, cost)
       when kind in [:card_types, :symbols] do
    if State.player(s, p).graveyard == [],
      do: continue(s, p, id, rest, cost),
      else: %{s | pending: {:casting, p, id, left, cost}}
  end

  defp pay_cost(s, p, id, costs, cost), do: %{s | pending: {:casting, p, id, costs, cost}}

  @doc "702.122a: the total power of the untapped creatures `p` could crew `source` with."
  def crew_power(s, p, source),
    do: s |> crew(p, source) |> Enum.map(&crewing_power(s, &1, source)) |> Enum.sum()

  # Its power, or as though it were greater ("crews Vehicles as though its power were 2
  # greater": not for saddling a Mount, which costs the same).
  defp crewing_power(s, o, source) do
    keywords = Characteristics.keywords(s, o)
    # "Saddles Mounts and crews Vehicles as though its power were 2 greater": either.
    kinds = if vehicle?(s, source), do: [:crew_power], else: [:saddle_power]
    bonus = for {kind, n} <- keywords, kind in kinds, reduce: 0, do: (sum -> sum + n)

    # "... using its toughness rather than its power".
    power =
      if :crews_by_toughness in keywords,
        do: Characteristics.toughness(s, o),
        else: Characteristics.power(s, o)

    max(power + bonus, 0)
  end

  # "Remove six counters from among creatures you control": of any kind. (Which kind comes
  # off a creature with several isn't asked: its most numerous.)
  defp counters_of(o, :any), do: Enum.sum(Map.values(o.counters))
  defp counters_of(o, kind), do: Map.get(o.counters, kind, 0)

  defp counter_kind(s, id, :any) do
    {kind, _} = s |> State.permanent(id) |> Map.fetch!(:counters) |> Enum.max_by(&elem(&1, 1))
    kind
  end

  defp counter_kind(_s, _o, kind), do: kind

  # A creature that "can't crew Vehicles" may still saddle a Mount.
  defp crew(s, p, source) do
    for o <- State.creatures(s, p),
        not o.tapped,
        o.id != source,
        not Characteristics.has?(s, o, :cant_crew) or not vehicle?(s, source),
        do: o
  end

  defp vehicle?(s, id) do
    o = State.permanent(s, id)
    o != nil and :vehicle in Characteristics.subtypes(s, o)
  end

  # Coalition Honor Guard: while an opponent of a Flagbearer rule's controller chooses
  # targets for a spell or an activated ability, they must choose at least one Flagbearer
  # if able. Any target may be the one: a target is restricted to Flagbearers only when none
  # is chosen yet and no later target could be one. `left` is how many targets can still be
  # chosen for the one requirement ("any number of targets"): with more to come any may be
  # taken, but the choice can't end there.
  defp flagbearers(s, p, id, options, later, left \\ 1) do
    ruled? =
      Enum.any?(s.battlefield, &(&1.controller != p and Characteristics.has?(s, &1, :flagbearer)))

    spell = spell(s, id)

    if ruled? and not Enum.any?(spell.targets, &flagbearer?(s, &1)) do
      forced = Enum.filter(options, &match?({:target, t} when t != nil, &1))
      forced = Enum.filter(forced, &flagbearer?(s, elem(&1, 1)))

      cond do
        forced == [] or later_flagbearer?(s, p, id, later) -> options
        left == 1 -> forced
        true -> options -- [:done]
      end
    else
      options
    end
  end

  # Whether a later target requirement (not a cost or a division) could take a Flagbearer.
  defp later_flagbearer?(s, p, id, later) do
    Enum.any?(later, fn
      {:cost, _, _} -> false
      {:divide, _} -> false
      :unchosen -> false
      requirement -> Enum.any?(candidates(s, requirement, p, id), &flagbearer?(s, &1))
    end)
  end

  defp flagbearer?(s, {:permanent, id}) do
    case State.permanent(s, id) do
      nil -> false
      o -> :flagbearer in Characteristics.subtypes(s, o)
    end
  end

  defp flagbearer?(_s, _target), do: false
end
