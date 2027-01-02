defmodule Doppelgang.Rules do
  @moduledoc """
  What a player may do right now (`decision/1`) and what happens when they
  do it (`apply/2`). `apply/2` assumes the action is one of the decision's
  options; `Doppelgang.act/2` checks that before calling it.
  """

  alias Doppelgang.{
    Activation,
    Card,
    Casting,
    Characteristics,
    Combat,
    Companion,
    Copy,
    Decision,
    Mana,
    Resolution,
    State,
    Target,
    Triggers,
    Turn
  }

  # A player who has already mulliganed 7 times keeps an empty hand whatever
  # they do, so mulliganing again changes nothing; stopping here keeps a
  # player who always mulligans from looping forever.
  @max_mulligans 7
  @loop_limit 2000

  @doc """
  The decision the game waits for. 723.1: one of a player who is controlled is made by the player
  who controls them (`Decision.by`), who sees what that player sees.
  """
  @spec decision(State.t()) :: Decision.t() | nil
  def decision(%State{} = s) do
    case {asked(s), s.controlled} do
      {nil, _} ->
        nil

      # "You control your opponents while they're searching their libraries." (And then what they
      # find may be for you.)
      {%{kind: :search, player: p, context: context} = decision, _}
      when not is_map_key(context, :player) or context.player == p ->
        for_another = State.searching_for(s, p)
        by = State.searching_for(s, p, :controls_searches) || controller_of(s, p)
        context = if for_another, do: Map.put(context, :for, for_another), else: context
        %{decision | by: by, context: context}

      {decision, controlled} when controlled == %{} ->
        decision

      {%{player: p} = decision, _} when is_map_key(s.controlled, p) ->
        %{decision | by: controller_of(s, p)}

      {decision, _} ->
        decision
    end
  end

  defp controller_of(s, p), do: with({by, _} <- Map.get(s.controlled, p), do: by)

  defp asked(%State{result: result}) when result != nil, do: nil

  defp asked(%State{loop_offer: %{player: p}}),
    do: %Decision{
      player: p,
      kind: :loop,
      options: for(n <- Doppelgang.Loop.iterations(), do: {:loop, n})
    }

  defp asked(%State{pending: {:play_or_draw, p}}),
    do: %Decision{player: p, kind: :play_or_draw, options: [:play, :draw]}

  defp asked(%State{pending: {:companion, [p | _]}} = s),
    do: %Decision{
      player: p,
      kind: :companion,
      options: for(o <- companions(s, p), do: {:reveal_companion, o.id}) ++ [:no_companion],
      context: %{cards: companions(s, p)}
    }

  defp asked(%State{pending: {:mulligan, [p | _], _}} = s) do
    options =
      if State.player(s, p).mulligans < @max_mulligans, do: [:keep, :mulligan], else: [:keep]

    %Decision{player: p, kind: :mulligan, options: options}
  end

  defp asked(%State{pending: {:opening_hand, [p | _]}} = s),
    do: %Decision{
      player: p,
      kind: :opening_hand,
      options: [:decline | for(id <- beginners(s, p), do: {:begin, id})]
    }

  # 103.6a: "If you do, exile a card from your hand."
  defp asked(%State{pending: {:opening_exile, p, _queue}} = s),
    do: %Decision{
      player: p,
      kind: :discard,
      options: for(o <- State.hand(s, p), do: {:discard, o.id})
    }

  defp asked(%State{pending: {:bottom, p, _left, _continuation}} = s),
    do: %Decision{
      player: p,
      kind: :bottom,
      options: for(o <- State.hand(s, p), do: {:bottom, o.id})
    }

  defp asked(%State{pending: {:discard, p}} = s),
    do: %Decision{
      player: p,
      kind: :discard,
      options: for(o <- State.hand(s, p), do: {:discard, o.id})
    }

  defp asked(%State{pending: {:casting, _, _, _, _}} = s), do: Casting.decision(s)
  defp asked(%State{pending: {:announcing, _, _, _, _}} = s), do: Casting.decision(s)
  defp asked(%State{pending: {:foretelling, _, _, _, _}} = s), do: Casting.decision(s)
  defp asked(%State{pending: {:resolving, _, _, _}} = s), do: Resolution.decision(s)
  defp asked(%State{pending: {:trigger_targets, _, _, _, _}} = s), do: Triggers.decision(s)
  defp asked(%State{pending: {:trigger_divide, _, _, _, _, _}} = s), do: Triggers.decision(s)
  defp asked(%State{pending: {:trigger_modes, _, _, _, _}} = s), do: Triggers.decision(s)
  defp asked(%State{pending: {:order_triggers, _, _, _}} = s), do: Triggers.decision(s)

  defp asked(%State{pending: {kind, _, _}} = s)
       when kind in [:declare_attackers, :declare_blockers],
       do: Combat.decision(s)

  defp asked(%State{pending: {:assign_combat_damage, _, _, _}} = s), do: Combat.decision(s)
  defp asked(%State{pending: {:exert_attackers, _, _, _, _}} = s), do: Combat.decision(s)

  # 702.52a: the active player's draw in the draw step, which a card with dredge may
  # replace.
  defp asked(%State{pending: {:dredge, p, ids, _left}}), do: dredge_decision(p, ids)

  # 707.9: what it enters as a copy of, any creature (but itself) or nothing.
  defp asked(%State{pending: {:enter_as_copy, p, id, _}} = s) do
    %{of: requirement} = choice = State.permanent(s, id).copy_choice
    seen = Map.get(choice, :seen, [])

    %Decision{
      player: p,
      kind: :enter_as_copy,
      options:
        for(
          o <- s.battlefield,
          o.id != id and o.id not in seen,
          not entered_together?(o, State.permanent(s, id)),
          Target.matches?(s, o, requirement, p, id),
          do: {:copy, o.id}
        ) ++
          for(
            {:card, card} <- copyable_cards(s, requirement, p),
            card not in seen,
            do: {:copy, card}
          ) ++
          [:no_copy],
      context: %{permanent: id}
    }
  end

  # 303.4f: anything it could enchant (nothing is targeted), or if there's nothing any more, none.
  defp asked(%State{pending: {:choose_host, p, id, _}} = s) do
    hosts = for host <- State.enchantable(s, State.permanent(s, id).card, p), do: {:host, host}
    aura = State.permanent(s, id)

    hosts =
      Enum.reject(hosts, fn
        {:host, {:permanent, host}} ->
          host == id or entered_together?(State.permanent(s, host), aura)

        _ ->
          false
      end)

    options = if hosts == [], do: [:no_host], else: hosts
    %Decision{player: p, kind: :choose_host, options: options, context: %{permanent: id}}
  end

  defp asked(%State{pending: {:choose_colour, p, id, _}} = s),
    do: %Decision{
      player: p,
      kind: :colour,
      options: for(c <- ~w(W U B R G)a, {:not, c} != choose_colour(s, id), do: {:colour, c}),
      context: %{permanent: id}
    }

  # 614.12: a basic land type.
  defp asked(%State{pending: {:choose_type, p, id, :basic_land, _}}),
    do: %Decision{
      player: p,
      kind: :land_type,
      options: for(t <- Card.basic_land_types(), do: {:land_type, t}),
      context: %{permanent: id}
    }

  # 614.12: any creature type (205.3m) that a creature card in the game has.
  # "Choose Elemental, Elf, ..., or Treefolk".
  defp asked(%State{pending: {:choose_type, p, id, {:one_of, types}, _}}) do
    %Decision{
      player: p,
      kind: :creature_type,
      options: for(t <- types, do: {:creature_type, t}),
      context: %{permanent: id}
    }
  end

  defp asked(%State{pending: {:choose_type, p, id, _}} = s),
    do: %Decision{
      player: p,
      kind: :creature_type,
      options: for(t <- creature_types(s, p), do: {:creature_type, t}),
      context: %{permanent: id}
    }

  # 502.3: whether it stays tapped (first, if it's what an effect of its own lasts for), or which
  # one of several untaps.
  defp asked(%State{pending: {:untap_step, p, {:stay, id}, _}} = s) do
    lasting? = Enum.any?(s.effects, &(Map.get(&1, :until) == {:while_tapped, id}))
    options = [{:untap, [id]}, {:stay_tapped, id}]

    %Decision{
      player: p,
      kind: :untap_step,
      options: if(lasting?, do: Enum.reverse(options), else: options)
    }
  end

  defp asked(%State{pending: {:untap_step, p, {:one, ids}, _}}),
    do: %Decision{player: p, kind: :untap_step, options: for(id <- ids, do: {:untap, [id]})}

  # What's chosen for a permanent as it enters (614.12): a card type, another permanent, or what
  # it enters with.
  defp asked(%State{pending: {:as_enters, what, p, id, _}} = s) do
    {kind, options} = as_enters(s, what, p, State.permanent(s, id))
    %Decision{player: p, kind: kind, options: options, context: %{permanent: id}}
  end

  defp asked(%State{pending: {:legend_rule, p, ids, _}}),
    do: %Decision{
      player: p,
      kind: :legend_rule,
      options: for(id <- ids, do: {:keep, id}),
      context: %{permanents: ids}
    }

  defp asked(%State{pending: {:pay_life_or_tap, p, id, _}} = s),
    do: %Decision{
      player: p,
      kind: :pay_life_or_tap,
      options:
        case State.permanent(s, id).pay_life_or_tap do
          # 701.4a: what's beheld, on the battlefield or in the hand.
          {kind, _} = behold when kind in [:behold, :reveal] ->
            for(i <- Casting.beholdable(s, p, behold), do: {:behold, i}) ++ [:decline]

          n ->
            [{:pay_life, n}, :decline]
        end,
      context: %{permanent: id}
    }

  # 702.94a.
  defp asked(%State{pending: {:reveal_miracle, p, id, _}}),
    do: %Decision{
      player: p,
      kind: :reveal_miracle,
      options: [:reveal, :decline],
      context: %{card: id}
    }

  # "You may discard a land card instead": which, or not at all.
  defp asked(%State{pending: {:enters_for, p, id, _}} = s) do
    ids = Casting.cost_candidates(s, p, State.permanent(s, id).enters_for, nil)

    %Decision{
      player: p,
      kind: :enters_for,
      options: for(card <- ids, do: {:discard, card}) ++ [:decline],
      context: %{permanent: id}
    }
  end

  # 702.61a: while a spell with split second is on the stack, players can't cast spells or
  # activate abilities that aren't mana abilities.
  defp asked(%State{priority: p} = s) when p != nil do
    options =
      if split_second?(s) or silent_combat?(s),
        do: [:pass | mana_abilities(s, p)] ++ Casting.foretell_options(s, p),
        else:
          [:pass | land_plays(s, p) ++ Casting.options(s, p) ++ mana_abilities(s, p)] ++
            Activation.options(s, p) ++
            Casting.foretell_options(s, p) ++ Casting.companion_options(s, p)

    options =
      if s.impossible == [],
        do: options,
        else:
          Enum.reject(
            options,
            &(is_tuple(&1) and elem(&1, 1) in s.impossible and &1 not in mana_abilities(s, p))
          )

    %Decision{player: p, kind: :priority, options: options}
  end

  defp as_enters(_s, :card_type, _p, _o),
    do:
      {:card_type,
       for(
         t <- ~w(creature artifact enchantment instant sorcery planeswalker land battle)a,
         do: {:card_type, t}
       )}

  # 201.3, 614.12: a name, a number, odd or even, or a card type but one, for what's said of "the
  # chosen" one.
  defp as_enters(s, {:choose, kind}, p, o),
    do: {:choose_kind, for(choice <- choices(s, kind, p, o), do: {:choose, choice})}

  # 614.12b: an anchor word.
  defp as_enters(_s, :anchor, _p, %{card: %{choose_type: {:anchor, words}}}),
    do: {:anchor_word, for(word <- words, do: {:anchor, word})}

  defp as_enters(s, :permanent, p, o) do
    chosen =
      for other <- s.battlefield,
          Target.matches?(s, other, o.card.choose_permanent, p, o.id),
          other.entered_moment == nil or other.entered_moment != o.entered_moment,
          do: {:choose, other.id}

    {:choose_permanent, if(chosen == [], do: [:no_choice], else: chosen)}
  end

  # 702.82: any number of what may be devoured, one at a time (what entered with it isn't there yet).
  defp as_enters(_s, :with, _p, %{enters_choices: [%{tribute: n} | _]}),
    do: {:enter_with, [{:enter_with, [{:tribute, n}]}, {:enter_with, []}]}

  defp as_enters(_s, :with, _p, %{enters_choices: [:read_ahead | _]} = o) do
    last = Enum.max(for %{when: {:chapter, n}} <- o.card.triggers, do: n)
    {:enter_with, for(n <- 1..last, do: {:enter_with, [{:lore, n}]})}
  end

  defp as_enters(s, :with, p, %{enters_choices: [%{devour: n, of: of} | _]} = o) do
    food =
      for other <- s.battlefield,
          Target.matches?(s, other, of, p, o.id),
          not entered_together?(other, o),
          do: {:enter_with, [{:devour, n, other.id}]}

    {:enter_with, [{:enter_with, []} | food]}
  end

  # Up to X creature cards of their graveyard, one at a time.
  defp as_enters(s, :with, p, %{enters_choices: [%{exiling: type} = choice | _]} = o) do
    left = (o.x || 0) - Map.get(choice, :done, 0)

    cards =
      if left > 0,
        do:
          for(
            card <- State.player(s, p).graveyard,
            type in card.card.types,
            do: {:enter_with, [{:exiling, choice, card.id}]}
          ),
        else: []

    {:enter_with, [{:enter_with, []} | cards]}
  end

  # "It becomes your choice of ..." (the values chosen are copiable, 707.2).
  defp as_enters(_s, :with, _p, %{enters_choices: [%{becomes: ways} | _]}),
    do: {:enter_with, for(way <- ways, do: {:enter_with, [{:becoming, way}]})}

  # 508.4: what it attacks.
  defp as_enters(s, :with, p, %{enters_choices: [:attacked | _]}) do
    defender = State.next_player(s, p)

    permanents =
      Doppelgang.Combat.planeswalkers(s, defender) ++ Doppelgang.Combat.battles(s, defender)

    {:enter_with,
     [
       {:enter_with, []}
       | for(id <- permanents, do: {:enter_with, [{:attacking, id}]})
     ]}
  end

  # 122.1: so many different ones.
  defp as_enters(_s, :with, _p, %{enters_choices: [%{n: n, of: of} | _]}),
    do: {:enter_with, for(chosen <- combinations(of, n), do: {:enter_with, chosen})}

  defp choices(s, {:name, kind, :look_at_hand}, p, o), do: choices(s, {:name, kind}, p, o)

  defp choices(s, {:name, kind}, p, o) do
    case Resolution.card_names(s, p, kind) do
      [] -> [o.card.name]
      names -> names
    end
  end

  # (From the middle: what most spells cost comes before what few do.)
  defp choices(_s, {:number, least, most}, _p, _o),
    do: Enum.sort_by(least..most, &{abs(&1 - (least + 2)), &1})

  defp choices(_s, :parity, _p, _o), do: [:even, :odd]

  # An opponent first.
  defp choices(s, :player, p, _o), do: Enum.sort_by(s.order, &(&1 == p))

  defp choices(_s, {:card_type, but, _look}, _p, _o),
    do:
      ~w(instant sorcery artifact enchantment planeswalker land battle creature)a
      |> List.delete(but)

  defp combinations(_of, 0), do: [[]]
  defp combinations([], _n), do: []

  defp combinations([one | rest], n),
    do: for(more <- combinations(rest, n - 1), do: [one | more]) ++ combinations(rest, n)

  # "Any creature card in a graveyard".
  # 707.6, 303.4f: a permanent entering at the same moment isn't there to choose yet.
  defp entered_together?(a, b),
    do: a.entered_moment != nil and a.entered_moment == b.entered_moment

  defp copyable_cards(s, requirement, p) when is_tuple(requirement) do
    if elem(requirement, 0) in [:card_in_a_graveyard, :card_in_your_graveyard],
      do: Target.candidates(s, requirement, p, nil),
      else: []
  end

  defp copyable_cards(_s, _requirement, _p), do: []

  defp split_second?(s),
    do:
      Enum.any?(
        s.stack,
        &(&1.ability == nil and Characteristics.spell_has?(s, &1, :split_second))
      )

  @combat [:beginning_of_combat, :declare_attackers, :declare_blockers] ++
            [:first_strike_damage, :combat_damage, :end_of_combat]

  # "During combat, players can't cast spells or activate abilities that aren't mana abilities."
  defp silent_combat?(s),
    do: s.step in @combat and Characteristics.saying(s, :silent_combat) != []

  # "They can't play cards from their hand."
  defp lands_in_hand(s, p) do
    if Enum.any?(s.effects, &match?(%{plays_no_hand: true, player: ^p}, &1)),
      do: [],
      else: State.hand(s, p)
  end

  # 305.2, 505.6b, 116.2a: playing a land is a special action the active player may take
  # when they have priority in a main phase with an empty stack, once per turn.
  # A land in exile it may play counts as its land play too (305.2).
  # 305.2: more with "you may play an additional land on each of your turns", and from the
  # graveyard with "you may play lands from your graveyard".
  defp land_plays(s, p), do: s |> land_plays_said(p) |> unbarred(s)

  defp land_plays_said(s, p) do
    if s.step in [:main1, :main2] and s.stack == [] and land_play?(s, p),
      do:
        for(o <- lands_in_hand(s, p), Card.land?(o.card), do: {:play_land, o.id}) ++
          for(o <- lands_in_hand(s, p), o.card.modal_face, do: {:play_land_back, o.id}) ++
          for(
            {o, _} <- Casting.in_their_hands(s, p),
            land = Casting.land_play(o, :play_land),
            do: land
          ) ++
          Casting.exiled_lands(s, p) ++
          for(
            {o, _} <- Casting.milled(s, p, :land),
            land = Casting.land_play(o, :play_graveyard_land),
            do: land
          ) ++
          graveyard_lands(s, p) ++
          library_top_land(s, p),
      else: []
  end

  # "Players can't play [nonbasic] lands" (305.1, 101.2): the plays left.
  defp unbarred(plays, s) do
    barring =
      for o <- Characteristics.saying(s, :player_has),
          {:everyone, {:cant_play_lands, filters}} <- o.card.player_has,
          do: filters

    if barring == [] do
      plays
    else
      Enum.reject(plays, fn {_kind, id} ->
        {q, zone} = State.locate(s, id)
        %{card: card} = Enum.find(Map.fetch!(State.player(s, q), zone), &(&1.id == id))
        Enum.any?(barring, &Enum.all?(&1, fn f -> Doppelgang.Target.card_holds?(card, f) end))
      end)
    end
  end

  @doc """
  305.2: whether `p` has a land play left: it's their turn, and they have played fewer lands
  than they may (one, and one more for each effect that says so).
  """
  def land_play?(s, p) do
    allowed =
      1 +
        Enum.sum(
          for o <- Characteristics.saying(s, :extra_land_plays) do
            case o.card.extra_land_plays do
              {:everyone, n} -> n
              n -> if o.controller == p, do: n, else: 0
            end
          end
        ) +
        Enum.sum(for %{extra_land_plays: n, player: ^p} <- s.effects, do: n)

    p == s.active and State.player(s, p).lands_played < allowed
  end

  # What a permanent lets its controller play lands from there with: any (`true`), or such as fit.
  defp land_let?(s, p, field, card) do
    Enum.any?(Characteristics.saying(s, field), fn o ->
      o.controller == p and
        case Map.fetch!(o.card, field) do
          filters when is_list(filters) ->
            Enum.all?(filters, &Doppelgang.Target.card_holds?(card, &1))

          _ ->
            true
        end
    end)
  end

  defp graveyard_lands(s, p) do
    any? = any_graveyard_land?(s, p) or Casting.land_permission(s, p) != nil

    if any? or says?(s, p, :lands_from_graveyard),
      do:
        for(
          o <- State.player(s, p).graveyard,
          any? or land_let?(s, p, :lands_from_graveyard, o.card),
          play = Casting.land_play(o, :play_graveyard_land),
          do: play
        ),
      # "You may play that card this turn": of a land milled.
      else:
        mayhem_lands(s, p) ++
          for(
            %{graveyard_cast: {:card, id}, player: ^p, land: true} <- s.effects,
            o <- State.player(s, p).graveyard,
            o.id == id,
            play = Casting.land_play(o, :play_graveyard_land),
            do: play
          )
  end

  # 702.187: a land with mayhem, the turn it was discarded.
  defp mayhem_lands(s, p) do
    for o <- State.player(s, p).graveyard,
        o.card.mayhem != nil and Card.land?(o.card),
        Enum.member?(State.this_turn(s), {:discard, p, o.card.name, o.id}),
        do: {:play_graveyard_land, o.id}
  end

  defp any_graveyard_land?(s, p) do
    Enum.any?(s.effects, fn
      %{graveyard_cast: :any, player: ^p} -> true
      %{lands_from_graveyard: true, player: ^p} -> true
      _ -> false
    end)
  end

  defp says?(s, p, field),
    do:
      Enum.any?(Characteristics.saying(s, field), &(&1.controller == p)) or
        (field == :lands_from_library_top and Casting.plays_top(s, p) != nil)

  # "You may play lands from the top of your library".
  defp library_top_land(s, p) do
    with true <- says?(s, p, :lands_from_library_top),
         [top | _] <- State.player(s, p).library,
         true <-
           Casting.plays_top(s, p) != nil or
             land_let?(s, p, :lands_from_library_top, top.card),
         play when play != nil <- Casting.land_play(top, :play_library_land) do
      [play]
    else
      _ -> []
    end
  end

  # 605.3a: a player may activate a mana ability whenever they have priority.
  defp mana_abilities(s, p),
    do:
      for({id, i, _} <- Mana.sources(s, p), do: {:activate, id, i}) ++
        Mana.choice_activations(s, p)

  @spec apply(State.t(), Decision.action()) :: State.t()
  def apply(%State{pending: {:play_or_draw, p}} = s, choice) do
    first = if choice == :play, do: p, else: State.next_player(s, p)
    order = Enum.drop_while(s.order, &(&1 != first)) ++ Enum.take_while(s.order, &(&1 != first))

    s = %{s | order: order} |> State.event({:play_or_draw, p, choice})
    reveal_companions(s, order)
  end

  def apply(%State{pending: {:companion, [_ | rest]}} = s, :no_companion),
    do: reveal_companions(s, rest)

  def apply(%State{pending: {:companion, [p | rest]}} = s, {:reveal_companion, id}) do
    {[object], others} = Enum.split_with(State.player(s, p).sideboard, &(&1.id == id))

    s
    |> State.update_player(p, &%{&1 | companion: [object], sideboard: others})
    |> State.event({:companion, p, object.card.name})
    |> reveal_companions(rest)
  end

  def apply(%State{pending: {:mulligan, [p | rest], mulliganed}} = s, :keep) do
    n = min(State.player(s, p).mulligans, 7)
    s = State.event(s, {:keep, p, 7 - n})

    # 103.5c (London mulligan): on keeping, put one card on the bottom per mulligan taken.
    if n > 0,
      do: %{s | pending: {:bottom, p, n, {rest, mulliganed}}},
      else: next_mulligan(s, rest, mulliganed)
  end

  def apply(%State{pending: {:mulligan, [p | rest], mulliganed}} = s, :mulligan) do
    s
    |> State.update_player(p, &%{&1 | mulligans: &1.mulligans + 1})
    |> State.event({:mulligan, p})
    |> next_mulligan(rest, mulliganed ++ [p])
  end

  def apply(%State{pending: {:opening_hand, [_ | rest]}} = s, :decline),
    do: opening_hands(%{s | pending: nil}, rest)

  def apply(%State{pending: {:opening_hand, [p | rest]}} = s, {:begin, id}) do
    revealed = Enum.find(State.hand(s, p), &(&1.id == id))
    begin(%{s | pending: nil}, [p | rest], revealed, revealed.card.begins_on_battlefield)
  end

  def apply(%State{pending: {:opening_exile, p, queue}} = s, {:discard, card}) do
    {exiled, s} = State.move(%{s | pending: nil}, p, :hand, card, :exile)
    s |> State.event({:exile_from_hand, p, exiled.card.name}) |> opening_hands(queue)
  end

  def apply(%State{pending: {:bottom, p, left, {rest, mulliganed}}} = s, {:bottom, id}) do
    {_, s} = State.move(s, p, :hand, id, :library, :bottom)
    s = State.event(s, {:bottom, p})

    if left > 1,
      do: %{s | pending: {:bottom, p, left - 1, {rest, mulliganed}}},
      else: next_mulligan(s, rest, mulliganed)
  end

  def apply(%State{pending: {:discard, p}} = s, {:discard, id}) do
    {_object, s} = State.discard(s, p, id)

    if length(State.hand(s, p)) > State.max_hand_size(s, p), do: s, else: Turn.finish_cleanup(s)
  end

  def apply(%State{pending: {:casting, _, _, _, _}} = s, {kind, _} = action)
      when kind in [
             :target,
             :pay,
             :delve,
             :sacrifice,
             :tap,
             :discard,
             :exile,
             :divide,
             :phyrexian,
             :convoke,
             :return,
             :choose,
             :remove_counters,
             :remove_counter
           ],
      do: Casting.apply(s, action)

  def apply(%State{pending: {:casting, _, _, _, _}} = s, {:convoke, _, _} = action),
    do: Casting.apply(s, action)

  def apply(%State{pending: {:casting, _, _, _, _}} = s, :no_target),
    do: Casting.apply(s, :no_target)

  def apply(%State{pending: {:casting, _, _, _, _}} = s, :done), do: Casting.apply(s, :done)

  def apply(%State{pending: {:announcing, _, _, _, _}} = s, action),
    do: Casting.apply(s, action)

  def apply(%State{pending: {:foretelling, _, _, _, _}} = s, action), do: Casting.apply(s, action)

  def apply(%State{pending: {:resolving, _, _, _}} = s, action),
    do: s |> Resolution.answer(action) |> after_resolution()

  def apply(%State{pending: {:trigger_targets, _, _, _, _}} = s, action),
    do: Triggers.apply(s, action)

  def apply(%State{pending: {:trigger_divide, _, _, _, _, _}} = s, action),
    do: Triggers.apply(s, action)

  def apply(%State{pending: {:trigger_modes, _, _, _, _}} = s, action),
    do: Triggers.apply(s, action)

  def apply(%State{pending: {:order_triggers, _, _, _}} = s, action),
    do: Triggers.apply(s, action)

  def apply(%State{pending: {kind, _, _}} = s, action)
      when kind in [:declare_attackers, :declare_blockers],
      do: Combat.apply(s, action)

  def apply(%State{pending: {:assign_combat_damage, _, _, _}} = s, action),
    do: Combat.apply(s, action)

  def apply(%State{pending: {:exert_attackers, _, _, _, _}} = s, action),
    do: Combat.apply(s, action)

  def apply(%State{pending: {:dredge, p, _, left}} = s, choice) do
    %{s | pending: nil} |> draw_or_dredge(p, choice) |> Turn.draw_step(p, left - 1)
  end

  def apply(%State{pending: {:enter_as_copy, p, id, next}} = s, choice) do
    object = State.permanent(s, id)
    s = State.update_permanent(%{s | pending: nil}, id, &%{&1 | copy_choice: nil})

    case choice do
      {:copy, copied} ->
        choice = object.copy_choice

        original =
          State.permanent(s, copied) ||
            Enum.find_value(s.order, fn q ->
              Enum.find(State.player(s, q).graveyard, &(&1.id == copied))
            end)

        card = Copy.become(object, original.card, Copy.exceptions(choice.except, object))

        # 707.5: "as it enters" and "enters with" abilities of what it copies apply to it, a
        # choice of what to copy too (never the same one again: it would go on for ever).
        copy = %{object | card: card}
        again = card.enters_as_copy
        seen = [copied | Map.get(choice, :seen, [])]

        s
        |> State.update_permanent(id, fn o ->
          %{
            o
            | card: card,
              counters:
                Map.merge(
                  State.entering_counters(s, copy),
                  if(choice[:same_counters], do: original.counters, else: %{}),
                  fn _kind, a, b -> a + b end
                ),
              tapped:
                (o.tapped or Map.get(choice, :tapped, false) or
                   State.enters_tapped?(s, p, card) or
                   State.others_enter_tapped?(s, copy)) and
                  not State.others_enter_untapped?(s, copy),
              enters_choices: State.enters_choices(s, copy),
              pay_life_or_tap: State.pay_life_or_tap(card),
              # "Until end of turn."
              copy_until: choice[:until],
              prepared: card.enters_prepared,
              echo: card.echo != nil,
              copy_choice: again && Map.put(again, :seen, seen)
          }
        end)
        |> State.event({:enter_as_copy, p, id, card.name})
        |> then_about(choice[:then], object, copied)
        |> Turn.give_priority(next)

      :no_copy ->
        Turn.give_priority(s, next)
    end
  end

  def apply(%State{pending: {:choose_host, p, id, next}} = s, choice) do
    host =
      case choice do
        {:host, {:permanent, host}} -> host
        {:host, other} -> other
        :no_host -> nil
      end

    %{s | pending: nil}
    |> State.update_permanent(id, &%{&1 | choose_host: false, attached_to: host})
    |> State.event({:choose_host, p, id, host})
    |> Turn.give_priority(next)
  end

  def apply(%State{pending: {:choose_colour, p, id, next}} = s, {:colour, colour}) do
    %{s | pending: nil}
    |> State.update_permanent(id, &%{&1 | colour: colour})
    |> State.event({:choose_colour, p, id, colour})
    |> Turn.give_priority(next)
  end

  def apply(%State{pending: {:choose_type, p, id, :basic_land, next}} = s, {:land_type, type}) do
    %{s | pending: nil}
    |> State.update_permanent(id, &%{&1 | chosen_type: type})
    |> State.event({:choose_type, p, id, type})
    |> Turn.give_priority(next)
  end

  # 614.12: the type is chosen as it enters, so it enters with the counters it counts: one for
  # each creature its controller controls of that type (614.1c).
  def apply(
        %State{pending: {:choose_type, p, id, {:one_of, _}, next}} = s,
        {:creature_type, _} = choice
      ),
      do: __MODULE__.apply(%{s | pending: {:choose_type, p, id, next}}, choice)

  def apply(%State{pending: {:choose_type, p, id, next}} = s, {:creature_type, type}) do
    o = State.permanent(s, id)

    counters =
      case o.card.chosen_type_counters do
        nil ->
          %{}

        kind ->
          n =
            Enum.count(
              s.battlefield,
              &(&1.controller == o.controller and Characteristics.creature?(s, &1) and
                  type in &1.card.subtypes)
            )

          if n == 0, do: %{}, else: %{kind => n}
      end

    %{s | pending: nil}
    |> State.update_permanent(id, fn o ->
      %{o | chosen_type: type, counters: Map.merge(o.counters, counters)}
    end)
    |> State.event({:choose_type, p, id, type})
    |> Turn.give_priority(next)
  end

  def apply(%State{pending: {:as_enters, what, p, id, next}} = s, choice) do
    s = %{s | pending: nil}

    s =
      case choice do
        {kind, type} when kind in [:card_type, :anchor] ->
          State.update_permanent(s, id, &%{&1 | chosen_type: type})

        # What it chose, as the filter it is for a card or spell (`Target`, `:chosen`).
        {:choose, chosen} when is_tuple(what) ->
          State.update_permanent(s, id, &%{&1 | chosen_type: chosen_filter(what, chosen)})

        {:choose, other} ->
          State.update_permanent(s, id, &%{&1 | chosen_permanent: other})

        :no_choice ->
          State.update_permanent(s, id, &%{&1 | chosen_permanent: :none})

        {:enter_with, chosen} ->
          # (Another may be devoured until it's none.)
          s =
            if match?([{kind, _, _}] when kind in [:devour, :exiling], chosen),
              do: s,
              else: State.update_permanent(s, id, &%{&1 | enters_choices: tl(&1.enters_choices)})

          Enum.reduce(chosen, s, &enter_with(&2, id, &1))
      end

    s |> State.event({:as_enters, p, id, choice}) |> Turn.give_priority(next)
  end

  def apply(%State{pending: {:untap_step, _p, {:stay, id}, kept}} = s, choice) do
    kept = [{:asked, id} | kept]
    kept = if match?({:stay_tapped, _}, choice), do: [id | kept], else: kept
    Turn.untap_step(%{s | pending: nil}, kept)
  end

  def apply(%State{pending: {:untap_step, _p, {:one, ids}, kept}} = s, {:untap, [id]}),
    do: Turn.untap_step(%{s | pending: nil}, (ids -- [id]) ++ kept)

  # 704.5j: the rest aren't destroyed or sacrificed; they're put into the graveyard.
  def apply(%State{pending: {:legend_rule, p, ids, next}} = s, {:keep, kept}) do
    s = State.event(%{s | pending: nil}, {:legend_rule, p, kept})

    ids
    |> List.delete(kept)
    |> Enum.reduce(s, fn id, s ->
      s |> State.leave_battlefield(State.permanent(s, id), :graveyard) |> elem(1)
    end)
    |> Turn.give_priority(next)
  end

  def apply(%State{pending: {:pay_life_or_tap, p, id, next}} = s, action) do
    s = %{s | pending: nil}

    s =
      case action do
        {:pay_life, n} ->
          Doppelgang.Events.apply(s, {:pay_life, p, n})

        {:behold, beheld} ->
          case Enum.find(State.hand(s, p), &(&1.id == beheld)) do
            nil -> s
            o -> State.event(s, {:reveal_in_hand, p, o.card.name})
          end

        :decline ->
          tapped? = not State.others_enter_untapped?(s, State.permanent(s, id))
          State.update_permanent(s, id, &%{&1 | tapped: tapped?})
      end

    s
    |> State.update_permanent(id, &%{&1 | pay_life_or_tap: nil})
    |> Turn.give_priority(next)
  end

  def apply(%State{pending: {:reveal_miracle, p, id, next}} = s, choice) do
    s = %{s | pending: nil}
    card = Enum.find(State.hand(s, p), &(&1.id == id)).card
    s = if choice == :reveal, do: State.event(s, {:miracle, p, card.name, id}), else: s
    Turn.give_priority(s, next)
  end

  def apply(%State{pending: {:enters_for, p, id, next}} = s, action) do
    s = %{s | pending: nil}

    s =
      case action do
        {:discard, card} ->
          {_, s} = State.discard(s, p, card)
          State.update_permanent(s, id, &%{&1 | enters_for: nil})

        :decline ->
          State.not_entered(s, id)
      end

    Turn.give_priority(s, next)
  end

  # 117.4: when all players pass in succession, the top of the stack resolves and the
  # active player receives priority (117.3b); with an empty stack the step ends (500.2).
  # Otherwise the next player in turn order receives priority (117.3d).
  def apply(%State{priority: p} = s, :pass) do
    s = %{s | passed: MapSet.put(s.passed, p)}

    cond do
      MapSet.size(s.passed) < length(s.order) ->
        Turn.give_priority(s, State.next_player(s, p))

      s.stack == [] ->
        Turn.end_step(s)

      s.loop_resolutions >= @loop_limit ->
        draw_by_loop(s)

      true ->
        %{s | loop_resolutions: s.loop_resolutions + 1}
        |> Resolution.resolve_top()
        |> after_resolution()
    end
  end

  def apply(%State{} = s, {:cast, id}), do: Casting.start(s, id)
  def apply(%State{} = s, {:activate_in_hand, id, i}), do: Activation.start_in_hand(s, id, i)
  def apply(%State{} = s, {:flashback, id}), do: Casting.start_flashback(s, id)
  def apply(%State{} = s, {:cast_with, id, method}), do: Casting.start_with(s, id, method)
  def apply(%State{} = s, {:foretell, id}), do: Casting.start_foretell(s, id, :foretell)
  def apply(%State{} = s, {:plot, id}), do: Casting.start_foretell(s, id, :plot)
  def apply(%State{} = s, {:suspend, id}), do: Casting.start_foretell(s, id, :suspend)
  def apply(%State{} = s, {:turn_face_up, id}), do: Casting.start_foretell(s, id, {:face_up, nil})

  def apply(%State{} = s, {:turn_face_up, id, x}),
    do: Casting.start_foretell(s, id, {:face_up, x})

  def apply(%State{} = s, {:unlock_door, id, name}),
    do: Casting.start_foretell(s, id, {:unlock_door, name})

  def apply(%State{} = s, {:take_companion, id}), do: Casting.start_foretell(s, id, :companion)

  def apply(%State{} = s, {:activate_in_exile, id, i}), do: Activation.start_in_exile(s, id, i)

  def apply(%State{} = s, {:activate_in_graveyard, id, i}),
    do: Activation.start_in_graveyard(s, id, i)

  # 117.3c: after taking a special action, the player receives priority again.
  def apply(%State{priority: p} = s, {kind, id})
      when kind in [
             :play_land,
             :play_land_back,
             :play_exiled_land,
             :play_graveyard_land,
             :play_library_land
           ] do
    {owner, from} = State.locate(s, id)

    # 712.2: a modal double-faced card's land face up.
    face =
      if kind == :play_land_back,
        do:
          s
          |> State.player(owner)
          |> Map.fetch!(from)
          |> Enum.find(&(&1.id == id))
          |> then(&Card.get(&1.card.modal_face))

    # "Each land played this way enters tapped."
    tapped? =
      from == :exile and
        Enum.any?(State.player(s, owner).exile, &(&1.id == id and &1.played_tapped))

    # 108.3: a land in another player's exile played with a permission stays theirs.
    {owner, s} =
      case from do
        :exile ->
          exiled = Enum.find(State.player(s, owner).exile, &(&1.id == id))
          {owner, State.permission_used(s, exiled)}

        # (108.3: from another's hand or graveyard too.)
        zone when zone in [:hand, :graveyard] ->
          {owner, s}

        _ ->
          {p, s}
      end

    milled =
      from == :graveyard and not any_graveyard_land?(s, p) and
        Enum.find_value(Casting.milled(s, p, :land), fn {o, by} -> o.id == id && by end)

    s = if milled, do: Casting.milled_used(s, milled, :land), else: s

    # A permission used once a turn, if no other lets them play it from there.
    by =
      if not is_integer(milled) and from == :graveyard and not any_graveyard_land?(s, p),
        do: Casting.land_permission(s, p)

    {object, s} = State.move(s, owner, from, id, :battlefield, :top, face)
    s = if by, do: Casting.land_permitted(s, by.id, object.id), else: s
    s = if tapped?, do: State.update_permanent(s, object.id, &%{&1 | tapped: true}), else: s

    s =
      if owner == p,
        do: s,
        else: State.update_permanent(s, object.id, &%{&1 | controller: p})

    s
    |> State.update_player(p, &%{&1 | lands_played: &1.lands_played + 1})
    |> State.event({:play_land, p, object.card.name, object.id})
    |> reset_passes()
    |> Turn.give_priority(p)
  end

  # 605.3b, 117.3c: a mana ability resolves at once, and its player receives priority again:
  # state-based actions are checked (its cost or its damage may have been the last of their
  # life) and abilities that triggered go on the stack (117.5). While casting a spell, mana
  # abilities are how the cost gets paid (601.2g).
  def apply(%State{priority: p} = s, {:activate, id, index, chosen}),
    do: s |> Mana.activate(p, id, index, chosen) |> after_mana(p)

  def apply(%State{priority: p} = s, :life_for_mana),
    do: s |> Mana.life_for_mana(p) |> after_mana(p)

  def apply(%State{priority: p} = s, {:activate, id, index}) do
    object = State.permanent(s, id)

    case Enum.at(Characteristics.abilities(s, object), index) do
      %{kind: :mana} -> s |> Mana.activate(p, id, index) |> after_mana(p)
      %{kind: :activated} -> Activation.start(s, id, index)
    end
  end

  # 117.3c, 117.5: with nothing being cast, the player receives priority again, and what the
  # ability's cost triggered goes on the stack.
  defp after_mana(%{pending: nil} = s, p), do: s |> reset_passes() |> Turn.give_priority(p)
  defp after_mana(s, _p), do: reset_passes(s)

  # 603.12: "When you do, exile that card": what was copied.
  # 614.1c: a counter is one it enters with (`State.counters_put/4`), not one put on it later;
  # 702.136a: "it gains haste", for as long as it's there.
  defp enter_with(s, id, {:devour, n, food}) do
    food = State.permanent(s, food)
    s |> State.sacrifice(food.controller, food) |> enter_with(id, {:counter, :p1p1, n})
  end

  # "It enters with three +1/+1 counters on it for each creature card exiled this way" (linked, 607.2a).
  defp enter_with(s, id, {:exiling, choice, card}) do
    p = State.permanent(s, id).controller
    {exiled, s} = State.move(s, p, :graveyard, card, :exile)
    choice = Map.update(choice, :done, 1, &(&1 + 1))

    s
    |> State.event({:exile_from_graveyard, p, exiled.card.name})
    |> State.link_exile(id, p, exiled.id, false)
    |> State.update_permanent(id, &%{&1 | enters_choices: [choice | tl(&1.enters_choices)]})
    |> enter_with(id, {:counter, choice.counter, choice.each})
  end

  defp enter_with(s, id, {:becoming, way}),
    do:
      State.update_permanent(s, id, fn o ->
        %{o | card: %{Copy.excepting(o.card, way) | original: o.card.original || o.card}}
      end)

  defp enter_with(s, id, {:attacking, what}),
    do: %{s | attack_targets: Map.put(s.attack_targets, id, what)}

  defp enter_with(s, id, {:counter, kind}), do: enter_with(s, id, {:counter, kind, 1})

  defp enter_with(s, _id, {:counter, _kind, 0}), do: s

  # 702.104a: the counters an opponent chose to put on it, and that they did.
  defp enter_with(s, id, {:tribute, n}) do
    s
    |> enter_with(id, {:counter, :p1p1, n})
    |> State.update_permanent(id, &%{&1 | paid: Map.put(&1.paid, :tribute, 1)})
  end

  # 702.155a: the chapter a Saga with read ahead starts from.
  defp enter_with(s, id, {:lore, n}),
    do: State.update_permanent(s, id, &%{&1 | counters: Map.put(&1.counters, :lore, n)})

  defp enter_with(s, id, {:counter, kind, n}) do
    n = State.counters_put(s, State.permanent(s, id), kind, n)

    State.update_permanent(
      s,
      id,
      &%{&1 | counters: Map.update(&1.counters, kind, n, fn k -> k + n end)}
    )
  end

  defp enter_with(s, id, {:keyword, keyword}),
    do: State.add_effect(s, id, %{keywords: [keyword], until: :indefinite})

  # "Choose a color other than blue": `{:not, :U}`.
  defp choose_colour(s, id) do
    with %{card: card} <- State.permanent(s, id), do: card.choose_colour
  end

  defp chosen_filter({:choose, {:name, _}}, name), do: {:named, name}
  defp chosen_filter({:choose, {:name, _, :look_at_hand}}, name), do: {:named, name}
  defp chosen_filter({:choose, :player}, p), do: {:player, p}
  defp chosen_filter({:choose, {:number, _, _}}, n), do: {:mana_value, n}
  defp chosen_filter({:choose, :parity}, :odd), do: :odd_mana_value
  defp chosen_filter({:choose, :parity}, :even), do: :even_mana_value
  defp chosen_filter({:choose, {:card_type, _, _}}, type), do: type

  defp then_about(s, nil, _object, _copied), do: s

  defp then_about(s, trigger, object, copied) do
    trigger = Map.put(trigger, :subject, copied)
    State.event(s, {:reflexive, object.controller, object.id, object.card.name, trigger})
  end

  # What `p` can see: the battlefield, graveyards, and their own hand and library.
  def creature_types(s, p) do
    visible =
      s.battlefield ++
        Enum.flat_map(s.order, &State.player(s, &1).graveyard) ++
        State.hand(s, p) ++ State.player(s, p).library

    # (A changeling, which is all of them, says nothing of which to name.)
    typed = Enum.filter(visible, &(Card.creature?(&1.card) and length(&1.card.subtypes) < 20))

    case for(o <- typed, t <- o.card.subtypes, uniq: true, do: t) do
      [] -> all_creature_types()
      types -> types
    end
  end

  # Any creature type may be named, so a game with no creature in sight still has a choice.
  defp all_creature_types do
    case :persistent_term.get({__MODULE__, :creature_types}, nil) do
      nil ->
        types =
          for name <- Card.core(),
              card = Card.get(name),
              Card.creature?(card),
              t <- card.subtypes,
              uniq: true,
              do: t

        :persistent_term.put({__MODULE__, :creature_types}, types)
        types

      types ->
        types
    end
  end

  # 117.3b: once a spell has resolved, the active player receives priority. A spell
  # that's waiting on a choice hasn't finished resolving yet.
  defp after_resolution(%State{pending: nil} = s),
    do: s |> reset_passes() |> Turn.give_priority(s.active)

  defp after_resolution(s), do: s

  @doc "103.2b on: a game whose starting player is known and whose libraries are shuffled, up to its first decision."
  def open(%State{} = s), do: reveal_companions(s, s.order)

  # 103.2b, 702.139a: in turn order, each player with a card outside the game whose companion
  # condition their starting deck (now their library) meets may reveal one.
  defp reveal_companions(s, [p | rest]) do
    if companions(s, p) == [],
      do: reveal_companions(s, rest),
      else: %{s | pending: {:companion, [p | rest]}}
  end

  # 103.4: each player draws a hand of seven; 103.5: then mulligans, in turn order.
  defp reveal_companions(s, []) do
    s = Enum.reduce(s.order, s, &State.draw_n(&2, &1, 7))
    %{s | pending: {:mulligan, s.order, []}}
  end

  defp companions(s, p) do
    %{sideboard: sideboard, library: library} = State.player(s, p)

    for %{card: %{companion: condition}} = o when condition != nil <- sideboard,
        Companion.met?(condition, Enum.map(library, & &1.card), s.minimum_deck),
        do: o
  end

  defp next_mulligan(s, [], []), do: opening_hands(s, s.order)

  # 103.5: everyone who mulliganed shuffles their hand into their library and draws
  # seven, then they declare again in turn order.
  defp next_mulligan(s, [], mulliganed) do
    s =
      Enum.reduce(mulliganed, s, fn p, s ->
        s |> State.hand_into_library(p) |> State.shuffle_library(p) |> State.draw_n(p, 7)
      end)

    %{s | pending: {:mulligan, mulliganed, []}}
  end

  defp next_mulligan(s, rest, mulliganed), do: %{s | pending: {:mulligan, rest, mulliganed}}

  # 103.6: in turn order, each player may put cards that begin the game on the battlefield
  # from their opening hand onto it; then the first turn begins.
  defp opening_hands(s, [p | rest]) do
    if beginners(s, p) == [],
      do: opening_hands(s, rest),
      else: %{s | pending: {:opening_hand, [p | rest]}}
  end

  # 727.5: what the effect that restarted the game does after that comes just before the first turn.
  defp opening_hands(%State{restarted: %{}} = s, []),
    do: %{s | pending: nil} |> Resolution.continue() |> after_resolution()

  defp opening_hands(s, []), do: Turn.begin_turn(%{s | pending: nil}, hd(s.order))

  # 103.6b: a card revealed from the opening hand, whose ability triggers later.
  defp begin(s, [p | _] = queue, %{id: id, card: card}, %{reveals: trigger}) do
    s
    |> State.event({:reveal, p, card.name, :hand})
    |> State.event({:revealed_opening, p, id})
    |> State.add_effect(nil, %{
      delayed: Map.put(trigger, :since, s.event_count),
      player: p,
      source: id,
      card: card,
      group: id,
      until: trigger.until
    })
    |> opening_hands(queue)
  end

  defp begin(s, [p | rest], %{id: id}, how) do
    with_ = if is_map(how), do: [counters: how.counters], else: []
    {_, s} = State.put_onto_battlefield(s, p, :hand, id, with_)

    if is_map(how) and State.hand(s, p) != [],
      do: %{s | pending: {:opening_exile, p, [p | rest]}},
      else: opening_hands(s, [p | rest])
  end

  # (One revealed once, `reveals`, isn't again.)
  # (103.1: the starting player is the first in turn order. "And you're not the starting player".)
  defp beginners(s, p) do
    for %{card: %{begins_on_battlefield: how}} = o when how != false <- State.hand(s, p),
        how == true or is_map_key(how, :reveals) or p != hd(s.order),
        {:revealed_opening, p, o.id} not in s.events,
        do: o.id
  end

  # 104.4b: a game that would last forever (mandatory triggers feeding each other while
  # everyone only passes) is a draw. More than `@loop_limit` resolutions with no player doing
  # anything but passing is taken as such a loop (`Doppelgang.act/2` resets the count).
  def draw_by_loop(s),
    do: %{s | priority: nil, result: %{winner: nil, losers: %{}, turn: s.turn, loop: true}}

  # 500.2: "in succession" means with no other action in between.
  defp reset_passes(s), do: %{s | passed: MapSet.new()}

  @doc "702.52a: whether to dredge one of these cards instead of drawing."
  def dredge_decision(p, ids),
    do: %Decision{player: p, kind: :dredge, options: [:draw | for(id <- ids, do: {:dredge, id})]}

  @doc "Draws, or dredges the card chosen instead."
  def draw_or_dredge(s, p, :draw), do: State.draw(s, p)
  def draw_or_dredge(s, p, {:dredge, id}), do: State.dredge(s, p, id)
end
