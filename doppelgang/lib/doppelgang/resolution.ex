defmodule Doppelgang.Resolution do
  @moduledoc """
  Resolving the top object of the stack (608).

  A creature spell becomes a permanent (608.3). An instant or sorcery
  follows its effects in order (608.2c) and then goes to its owner's
  graveyard (608.2n). An effect that needs a choice, such as Duress's
  controller choosing the card to discard, pauses resolution with
  `{:resolving, spell_id, choice, effects_left}` pending until the choice is
  made; the spell stays on the stack meanwhile.

  Choices:

    * `{:choose_from_hand, chooser, player, kind, action}`, answered with `{:choose, card_id}`;
      the decision's context holds the revealed hand
    * `{:discard, player, n}`: the player discards a card of their choice,
      `{:discard, card_id}`, `n` times in all (decision kind `:discard`);
      `{:discard, player, {min, max}, k}`, between `min` and `max` of them
      (`:done` once `min` are), `k` discarded so far: how many becomes the
      spell's X (for "then draw that many cards")
    * `{:scry, player, n}` (701.22) and `{:surveil, player, n}` (701.25):
      the player looks at the top `n` cards of their library and answers
      `{:scry, top, bottom}` (card ids, top and bottom each in the order
      they'll lie, the first of `top` on top) or `{:surveil, top,
      graveyard}`. Every arrangement is an option; the decision's context
      holds the cards. Only that player learns what they were.
    * `{:pay_any_energy, player, effect}`: `{:energy, k}` pays k of their
      energy, from 0 up to all of it (decision kind `:pay_energy_amount`)
    * `{:return_chosen, player, requirement}` (a bounceland, Kor Skyfisher):
      the player returns a permanent they control that fits the requirement
      (see `Doppelgang.Target`) to its owner's hand, `{:choose, permanent_id}`
      (decision kind `:return_to_hand`; its context's `source` is the
      ability's source)
    * `{:pay_or, kind, player, cost, paid, declined}`: the player pays the
      cost a step at a time, as when casting (`{:pay, colour}`, `{:activate,
      id, index}`; only steps that leave the rest payable are offered), and
      then the `paid` effects happen; or `:decline`s, and the `declined`
      ones do. Decision kind `:pay_unless` ("counter target spell unless its
      controller pays {3}", 118.12: declining counters it), or `:pay` (no
      declining) for a payment the player chose to make
    * `{:may, player, action, if_done, if_not}` (608.2c-d, "you may ..."):
      `:yes`, and the action is done and then `if_done`, or `:no` and
      `if_not` (decision kind `:may`). Pending only if the action can be done.
    * `{:choose_each, player, {min, max}, requirement, chosen, actions}`:
      the player chooses permanents that fit one at a time, `{:choose, id}`,
      and `:done` once they've chosen at least `min` (decision kind
      `:choose_each`); the spell's X becomes how many, and the actions are
      done to each
    * `{:pay_times, player, cost, if_paid, if_not}`: having chosen to pay a cost
      any number of times, how many, `{:times, k}` (decision kind `:pay_times`;
      most first, as many as they can pay); X becomes k and they pay it
    * `{:sacrifice_one, player, requirement}`: the player sacrifices one
      they control that fits, `{:sacrifice, id}` (decision kind `:sacrifice`)
    * `{:retarget, player, copy_id, indices, then}` (707.10c): the
      controller of a copy of a spell chooses its targets again, one index
      at a time, keeping the old one or picking another (kind `:target`),
      then the effects `then` happen
    * `{:search, player, filter, to}` (`{:search_land, filter, to}`): the
      player picks a land card the filter allows from their library,
      `{:search, card_id}`,
      or `:fail_to_find` (701.19b: they needn't find it even if it's there).
      Decision kind `:search`; its context's `found` lists one card of each
      name that matches (copies of a card are interchangeable).
    * `{:graveyard_take, player, card_ids, filter}`, `{:choose_kind, player,
      kinds, then}`, `{:put_from_hand, player, type, _}`, `{:put_back, player,
      n, _}`, `{:tap_or_untap, player, permanent_id, _}` and `{:vote, voters,
      card_ids, votes}`: see `Doppelgang.Decision` for their kinds.
  """

  alias Doppelgang.{
    Card,
    Casting,
    Characteristics,
    Combat,
    Condition,
    Damage,
    Decision,
    Mana,
    Object,
    State,
    Target,
    Triggers,
    Turn
  }

  def resolve_top(%State{stack: [spell | _]} = s) do
    cond do
      # 608.2b: an ability whose targets are all illegal doesn't resolve either.
      spell.ability != nil and targeted?(spell) and not any_legal_target?(s, spell) ->
        s |> State.event({:fizzle, spell.card.name, spell.id}) |> finish(spell)

      # 603.4: an intervening "if" clause is checked again as the ability resolves.
      spell.ability != nil and
          not Triggers.condition_holds?(s, Map.put(spell.ability, :controller, spell.controller)) ->
        s |> State.event({:resolve_ability, spell.card.name, spell.id}) |> finish(spell)

      spell.ability != nil ->
        # "If this is the fourth time this ability has resolved this turn": counted here.
        s = %{s | activated: [resolved_key(spell) | s.activated]}

        s
        |> State.event({:resolve_ability, spell.card.name, spell.id})
        |> run(spell, spell.ability.effects)

      # 702.103e: a bestowed Aura spell whose target is illegal becomes a creature spell
      # and resolves as one.
      spell.card.bestowed and not any_legal_target?(s, spell) ->
        s
        |> State.update_spell(spell.id, &%{&1 | card: Card.get_any(spell.card.name), targets: []})
        |> resolve_top()

      # 608.3b: an Aura spell whose target is illegal doesn't resolve.
      spell.card.enchant != nil and not any_legal_target?(s, spell) ->
        s |> State.event({:fizzle, spell.card.name, spell.id}) |> finish(spell)

      Card.permanent?(spell.card) ->
        s = State.event(s, {:resolve, spell.card.name, spell.id})
        {object, s} = State.move(s, spell.controller, :stack, spell.id, :battlefield)
        # 614.1c: "enters with counters" puts them on as it enters, before anything sees it;
        # so do effects on the spell ("that creature enters with an additional +1/+1
        # counter"), and other effects on the spell apply to the permanent it becomes.
        {s, extra} = State.spell_effects_to_permanent(s, spell.id, object.id)

        counters =
          Map.merge(State.entering_counters(s, object), extra, fn _, a, b -> a + b end)

        # 702.138c: "escapes with" counters, if it was cast with escape.
        counters =
          if spell.cast_with == :escape,
            do: Map.merge(counters, object.card.escapes_with, fn _, a, b -> a + b end),
            else: counters

        s = State.update_permanent(s, object.id, &%{&1 | counters: counters})

        # 702.176a: cast for its impending cost, it enters with time counters and isn't a
        # creature while it has one.
        s =
          if spell.cast_with == :impending do
            State.update_permanent(s, object.id, fn o ->
              counters = Map.update(o.counters, :time, o.card.impending, &(&1 + o.card.impending))
              %{o | counters: counters, card: Card.impended(o.card)}
            end)
          else
            s
          end

        # Sneak: it enters tapped and attacking (506.3: it wasn't declared as an attacker).
        s =
          if spell.cast_with == :sneak,
            do: enter_attacking(s, object.id),
            else: s

        # 303.4f: an Aura spell enters attached to its target.
        s =
          case spell.targets do
            [{:permanent, id}] when spell.card.enchant != nil ->
              State.update_permanent(s, object.id, &%{&1 | attached_to: id})

            _ ->
              s
          end

        State.event(s, {:enters, spell.controller, object.card.name, object.id})

      targeted?(spell) and not any_legal_target?(s, spell) ->
        # 608.2b: a spell whose targets have all become illegal doesn't resolve.
        s |> State.event({:fizzle, spell.card.name, spell.id}) |> finish(spell)

      true ->
        s
        |> State.event({:resolve, spell.card.name, spell.id})
        |> run(spell, Object.effects(spell))
    end
  end

  def decision(%State{pending: {:resolving, _id, {kind, p, n}, _}} = s)
      when kind in [:scry, :surveil] do
    cards = s |> State.player(p) |> Map.fetch!(:library) |> Enum.take(n)
    %Decision{player: p, kind: kind, options: arrangements(kind, cards), context: %{cards: cards}}
  end

  def decision(%State{pending: {:resolving, id, {:pay_any_energy, p, effect}, _}} = s) do
    %Decision{
      player: p,
      kind: :pay_energy_amount,
      options: for(k <- 0..State.player(s, p).energy, do: {:energy, k}),
      context: %{effect: effect, spell: id}
    }
  end

  def decision(
        %State{pending: {:resolving, _id, {:sacrifice_each, [{p, n} | _], kind, chosen}, _}} = s
      ) do
    %Decision{
      player: p,
      kind: :sacrifice,
      options:
        for(
          o <- sacrificeable(s, p, kind),
          not List.keymember?(chosen, o.id, 1),
          do: {:sacrifice, o.id}
        ),
      context: %{left: n, kind: kind}
    }
  end

  def decision(%State{pending: {:resolving, _id, {:keep_one, [{p, type} | _], kept}, _}} = s) do
    %Decision{
      player: p,
      kind: :keep,
      options: for(o <- keepable(s, p, type, kept), do: {:keep, o.id}),
      context: %{type: type}
    }
  end

  def decision(%State{pending: {:resolving, _id, {:sacrifice_n, p, n, kind}, _}} = s) do
    %Decision{
      player: p,
      kind: :sacrifice,
      options: for(o <- sacrificeable(s, p, kind), do: {:sacrifice, o.id}),
      context: %{left: n, kind: kind}
    }
  end

  def decision(%State{pending: {:resolving, _id, {:connive, p, id, left, _nonland}, _}} = s) do
    %Decision{
      player: p,
      kind: :discard,
      options: for(o <- State.hand(s, p), do: {:discard, o.id}),
      context: %{left: left, connive: id}
    }
  end

  def decision(%State{pending: {:resolving, _id, {:untap_lands, p, lands, n}, _}} = s) do
    %Decision{
      player: p,
      kind: :untap_lands,
      options: for(ids <- land_choices(s, lands, n), do: {:untap, ids}),
      context: %{lands: lands, n: n}
    }
  end

  # "Put the rest on the bottom of your library in any order": each order that differs.
  def decision(%State{pending: {:resolving, _id, {:order_bottom, p, ids}, _}} = s) do
    %Decision{
      player: p,
      kind: :order_bottom,
      options: for(order <- bottom_orders(s, p, ids), do: {:bottom_order, order}),
      context: %{cards: ids}
    }
  end

  def decision(%State{pending: {:resolving, _id, {:dig, p, owner, ids, filter, take, _}, _}} = s) do
    cards = for o <- State.player(s, owner).library, o.id in ids, do: o
    matching = for o <- cards, dig_match?(o.card, filter), do: o.id

    # How many may be taken, `{min, max}`: "one of them", "a creature card from among
    # them" (up to one), "any number of".
    {min, max} = take

    options =
      for subset <- subsets(matching),
          length(subset) >= min,
          max == :any or length(subset) <= max,
          do: {:take, subset}

    %Decision{player: p, kind: :dig, options: options, context: %{cards: cards}}
  end

  def decision(%State{pending: {:resolving, _id, {:explore, p, card}, _}} = s) do
    top = s |> State.player(p) |> Map.fetch!(:library) |> hd()
    ^card = top.id
    %Decision{player: p, kind: :explore, options: [:keep, :graveyard], context: %{card: top}}
  end

  def decision(%State{pending: {:resolving, id, {:choose_each, p, count, r, chosen, _}, _}} = s) do
    spell = Enum.find(s.stack, &(&1.id == id))
    {min, max} = count
    more? = max == :any or length(chosen) < max
    done = if length(chosen) >= min, do: [:done], else: []

    options =
      for o <- choosable(s, spell, p, r), more?, o.id not in chosen, do: {:choose, o.id}

    %Decision{
      player: p,
      kind: :choose_each,
      options: options ++ done,
      context: %{chosen: chosen, requirement: r}
    }
  end

  def decision(%State{pending: {:resolving, _id, {:pay_times, p, cost, _, _}, _}} = s) do
    most = Enum.find(10..1//-1, 1, &Mana.affordable?(s, p, times(cost, &1)))

    %Decision{
      player: p,
      kind: :pay_times,
      options: for(k <- most..1//-1, do: {:times, k}),
      context: %{cost: cost}
    }
  end

  def decision(%State{pending: {:resolving, _id, {:proliferate, p, chosen}, _}} = s) do
    options = for x <- proliferable(s), x not in chosen, do: {:proliferate, x}

    %Decision{
      player: p,
      kind: :proliferate,
      options: options ++ [:done],
      context: %{chosen: chosen}
    }
  end

  def decision(%State{pending: {:resolving, _id, {:endure, p, id, n, _token}, _}}) do
    %Decision{
      player: p,
      kind: :endure,
      options: [:counters, :token],
      context: %{source: id, n: n}
    }
  end

  def decision(%State{pending: {:resolving, _id, {:top_or_bottom, p, permanent}, _}}),
    do: %Decision{
      player: p,
      kind: :top_or_bottom,
      options: [:top, :bottom],
      context: %{permanent: permanent}
    }

  # How many may be taken, `{min, max}` (no more than there are), and where they go.
  def decision(
        %State{pending: {:resolving, _id, {:graveyard_take, p, ids, {{min, max}, to}}, _}} = s
      ) do
    cards =
      for q <- s.order,
          zone <- [:graveyard, :library],
          o <- Map.fetch!(State.player(s, q), zone),
          o.id in ids,
          do: o

    min = min(min, length(cards))

    options =
      for subset <- subsets(Enum.map(cards, & &1.id)),
          length(subset) >= min,
          max == :any or length(subset) <= max,
          do: {:take, subset}

    %Decision{
      player: p,
      kind: :graveyard_take,
      options: Enum.sort_by(options, fn {:take, ids} -> length(ids) end),
      context: %{cards: cards, to: to}
    }
  end

  def decision(%State{pending: {:resolving, _id, {:choose_kind, p, kinds, _}, _}}),
    do: %Decision{player: p, kind: :choose_kind, options: for(k <- kinds, do: {:choose, k})}

  def decision(%State{pending: {:resolving, _id, {:put_from_hand, p, type, _}, _}} = s) do
    %Decision{
      player: p,
      kind: :put_from_hand,
      options: for(o <- State.hand(s, p), type in o.card.types, do: {:put, o.id})
    }
  end

  def decision(%State{pending: {:resolving, _id, {:put_back, p, _n, _}, _}} = s),
    do: %Decision{
      player: p,
      kind: :put_back,
      options: for(o <- State.hand(s, p), do: {:put_back, o.id})
    }

  def decision(%State{pending: {:resolving, _id, {:tap_or_untap, p, target, _}, _}}),
    do: %Decision{
      player: p,
      kind: :tap_or_untap,
      options: [:tap, :untap],
      context: %{target: target}
    }

  def decision(%State{pending: {:resolving, _id, {:vote, [p | _], ids, votes}, _}}),
    do: %Decision{
      player: p,
      kind: :vote,
      options: for(id <- ids, do: {:vote, id}),
      context: %{votes: votes}
    }

  def decision(%State{pending: {:resolving, _id, {:exploit, p, source, _name}, _}} = s) do
    options = for o <- State.creatures(s, p), do: {:sacrifice, o.id}

    %Decision{
      player: p,
      kind: :exploit,
      options: [:decline | options],
      context: %{source: source}
    }
  end

  def decision(%State{pending: {:resolving, _id, {:discard, p, {min, max}, _}, _}} = s) do
    %Decision{
      player: p,
      kind: :discard,
      options:
        for(o <- State.hand(s, p), do: {:discard, o.id}) ++ if(min == 0, do: [:done], else: []),
      context: %{left: max}
    }
  end

  def decision(%State{pending: {:resolving, _id, {:discard, p, n}, _}} = s) do
    %Decision{
      player: p,
      kind: :discard,
      options: for(o <- State.hand(s, p), do: {:discard, o.id}),
      context: %{left: n}
    }
  end

  def decision(
        %State{pending: {:resolving, _id, {:choose_from_hand, chooser, p, kind, _}, _}} = s
      ) do
    hand = State.hand(s, p)

    %Decision{
      player: chooser,
      kind: :choose_discard,
      options: for(o <- choosable(hand, kind), do: {:choose, o.id}),
      context: %{player: p, revealed: hand}
    }
  end

  def decision(%State{pending: {:resolving, id, {:return_chosen, p, requirement}, _}} = s) do
    ability = Enum.find(s.stack, &(&1.id == id)).ability

    %Decision{
      player: p,
      kind: :return_to_hand,
      options: for(o <- returnable(s, p, requirement), do: {:choose, o.id}),
      context: %{source: ability && ability.source}
    }
  end

  def decision(%State{pending: {:resolving, _id, {:choose_quality, p, qualities, effect}, _}}) do
    %Decision{
      player: p,
      kind: :choose_quality,
      options: for(q <- qualities, do: {:choose, q}),
      context: %{effect: effect}
    }
  end

  # 608.2c-d: an optional action, chosen only when it can be done.
  def decision(%State{pending: {:resolving, id, {:may, p, action, then, _otherwise}, _}}) do
    %Decision{
      player: p,
      kind: :may,
      options: [:yes, :no],
      context: %{action: action, effects: action ++ then, source: id}
    }
  end

  def decision(%State{pending: {:resolving, id, {:sacrifice_one, p, requirement}, _}} = s) do
    spell = Enum.find(s.stack, &(&1.id == id))

    %Decision{
      player: p,
      kind: :sacrifice,
      options: for(o <- sacrificeable_one(s, spell, p, requirement), do: {:sacrifice, o.id}),
      context: %{requirement: requirement}
    }
  end

  # A payment the player has chosen to make (`:pay`), or may decline.
  def decision(%State{pending: {:resolving, _, {:pay_or, kind, p, cost, _, _}, _}} = s) do
    decline = if kind == :pay, do: [], else: [:decline]

    %Decision{
      player: p,
      kind: kind,
      options: decline ++ Mana.payment_options(s, p, cost),
      context: %{cost: cost}
    }
  end

  # 707.10c: the controller of a copy may choose new targets for it, one at a time.
  def decision(%State{pending: {:resolving, _id, {:retarget, p, copy, [i | _], _}, _}} = s) do
    object = Enum.find(s.stack, &(&1.id == copy))
    requirement = Target.requirement(object, i)
    current = Enum.at(object.targets, i)
    others = for t <- Target.candidates(s, requirement, p, copy), t != current, do: {:target, t}

    %Decision{
      player: p,
      kind: :target,
      options: [{:target, current} | others],
      context: %{spell: copy, requirement: requirement}
    }
  end

  def decision(%State{pending: {:resolving, _id, {:search, p, filter, _to}, _}} = s) do
    found = s |> searchable(p, filter) |> Enum.uniq_by(& &1.card.name)

    %Decision{
      player: p,
      kind: :search,
      options: Enum.map(found, &{:search, &1.id}) ++ [:fail_to_find],
      context: %{found: found}
    }
  end

  # 701.19a, 305.6: a land put onto the battlefield isn't played, so it isn't the turn's
  # land drop; one put into the hand is revealed. Then the library is shuffled.
  def apply(%State{pending: {:resolving, id, {:search, p, _, to}, rest}} = s, {:search, card}) do
    spell = Enum.find(s.stack, &(&1.id == id))
    s = %{s | pending: nil}

    s =
      case to do
        :hand ->
          {land, s} = State.move(s, p, :library, card, :hand)
          State.event(s, {:search_to_hand, p, land.card.name})

        _ ->
          {land, s} = State.move(s, p, :library, card, :battlefield)

          s =
            if to == :battlefield_tapped,
              do: State.update_permanent(s, land.id, &%{&1 | tapped: true}),
              else: s

          State.event(s, {:put_onto_battlefield, p, land.card.name, land.id})
      end

    s |> State.shuffle_library(p) |> run(spell, rest)
  end

  # 701.22a: the rest of the library stays between the cards kept on top and those on the
  # bottom.
  def apply(%State{pending: {:resolving, id, {:scry, p, n}, rest}} = s, {:scry, top, bottom}) do
    spell = Enum.find(s.stack, &(&1.id == id))

    %{s | pending: nil}
    |> State.update_player(p, fn player ->
      {looked, others} = Enum.split(player.library, n)
      library = pick(looked, top) ++ others ++ pick(looked, bottom)
      %{player | library: library, known_top: length(top) + max(player.known_top - n, 0)}
    end)
    |> State.event({:scry, p, length(top), length(bottom)})
    |> run(spell, rest)
  end

  # 701.25a: cards put into the graveyard are seen by everyone there.
  def apply(%State{pending: {:resolving, id, {:surveil, p, n}, rest}} = s, {:surveil, top, gone}) do
    spell = Enum.find(s.stack, &(&1.id == id))

    s =
      State.update_player(%{s | pending: nil}, p, fn player ->
        {looked, others} = Enum.split(player.library, n)
        known = length(top) + max(player.known_top - n, 0)
        %{player | library: pick(looked, top) ++ pick(looked, gone) ++ others, known_top: known}
      end)

    names = for o <- State.player(s, p).library, o.id in gone, do: o.card.name

    gone
    |> Enum.reduce(s, fn card, s -> s |> State.move(p, :library, card, :graveyard) |> elem(1) end)
    |> State.event({:surveil, p, length(top), names})
    |> run(spell, rest)
  end

  def apply(
        %State{pending: {:resolving, id, {:pay_any_energy, p, effect}, rest}} = s,
        {:energy, k}
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))

    effect =
      effect |> Tuple.to_list() |> Enum.map(&if(&1 == :paid, do: k, else: &1)) |> List.to_tuple()

    %{s | pending: nil} |> pay_energy(p, k) |> run(spell, [effect | rest])
  end

  def apply(%State{pending: {:resolving, id, {:search, p, _, _}, rest}} = s, :fail_to_find) do
    spell = Enum.find(s.stack, &(&1.id == id))
    %{s | pending: nil} |> State.shuffle_library(p) |> run(spell, rest)
  end

  def apply(
        %State{pending: {:resolving, id, {:sacrifice_each, [{p, n} | queue], kind, chosen}, rest}} =
          s,
        {:sacrifice, o}
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))
    queue = if n > 1, do: [{p, n - 1} | queue], else: queue

    case next_sacrifice(%{s | pending: nil}, queue, kind, chosen ++ [{p, o}]) do
      {:choice, choice} -> %{s | pending: {:resolving, id, choice, rest}}
      s -> run(s, spell, rest)
    end
  end

  def apply(
        %State{pending: {:resolving, id, {:keep_one, [_ | queue], kept}, rest}} = s,
        {:keep, o}
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))

    case next_keep(%{s | pending: nil}, queue, [o | kept]) do
      {:choice, choice} -> %{s | pending: {:resolving, id, choice, rest}}
      s -> run(s, spell, rest)
    end
  end

  def apply(
        %State{pending: {:resolving, id, {:sacrifice_n, p, n, kind}, rest}} = s,
        {:sacrifice, o}
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))
    s = State.sacrifice(%{s | pending: nil}, p, State.permanent(s, o))

    if n > 1 and sacrificeable(s, p, kind) != [],
      do: %{s | pending: {:resolving, id, {:sacrifice_n, p, n - 1, kind}, rest}},
      else: run(s, spell, rest)
  end

  def apply(
        %State{pending: {:resolving, id, {:connive, p, creature, left, nonland}, rest}} = s,
        {:discard, card}
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))
    land? = Card.land?(Enum.find(State.hand(s, p), &(&1.id == card)).card)
    s = discard(%{s | pending: nil}, p, card)
    nonland = if land?, do: nonland, else: nonland + 1

    if left > 1 and State.hand(s, p) != [],
      do: %{s | pending: {:resolving, id, {:connive, p, creature, left - 1, nonland}, rest}},
      else: s |> connived(creature, nonland) |> run(spell, rest)
  end

  # Cards taken go to the hand (revealed if they had to be a kind of card), or to exile;
  # the rest go to the graveyard, or to the bottom of the library in a random order or in
  # any order the player chooses. From the library of `p` (whoever chose).
  def apply(
        %State{pending: {:resolving, id, {:dig, _chooser, p, ids, filter, _, {into, to}}, rest}} =
          s,
        {:take, taken}
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))
    others = ids -- taken

    s =
      State.update_player(%{s | pending: nil}, p, fn player ->
        {looked, library} = Enum.split_with(player.library, &(&1.id in ids))
        known = max(player.known_top - length(ids), 0)
        %{player | library: looked ++ library, known_top: known}
      end)

    names = for o <- State.player(s, p).library, o.id in taken, do: o.card.name

    s =
      Enum.reduce(taken, s, fn c, s ->
        {moved, s} = State.move(s, p, :library, c, into)
        if into == :exile, do: State.event(s, {:exiled_card, p, moved.id}), else: s
      end)

    s =
      case to do
        :graveyard ->
          Enum.reduce(others, s, fn c, s ->
            s |> State.move(p, :library, c, :graveyard) |> elem(1)
          end)

        :bottom_random ->
          {others, rng} = shuffled(others, s.rng)
          to_bottom(%{s | rng: rng}, p, others)

        :bottom ->
          s
      end

    s =
      s
      |> State.event({:dig, p, length(taken), if(filter, do: names, else: [])})
      |> State.event({:took, p, length(taken)})

    case bottom_orders(s, p, others) do
      [order] when to == :bottom -> s |> to_bottom(p, order) |> run(spell, rest)
      _ when to == :bottom -> %{s | pending: {:resolving, id, {:order_bottom, p, others}, rest}}
      _ -> run(s, spell, rest)
    end
  end

  def apply(
        %State{pending: {:resolving, id, {:untap_lands, _p, lands, n}, rest}} = s,
        {:untap, ids}
      ) do
    true = length(ids) <= n and Enum.all?(ids, &(&1 in lands))
    spell = Enum.find(s.stack, &(&1.id == id))
    %{s | pending: nil} |> untap_lands(ids) |> run(spell, rest)
  end

  def apply(
        %State{pending: {:resolving, id, {:order_bottom, p, ids}, rest}} = s,
        {:bottom_order, order}
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))
    true = Enum.sort(order) == Enum.sort(ids)
    %{s | pending: nil} |> to_bottom(p, order) |> run(spell, rest)
  end

  # 701.44a: the revealed card stays on top, or goes to the graveyard.
  def apply(%State{pending: {:resolving, id, {:explore, p, card}, rest}} = s, choice) do
    spell = Enum.find(s.stack, &(&1.id == id))
    s = %{s | pending: nil}

    s =
      case choice do
        :keep ->
          State.update_player(s, p, &%{&1 | known_top: max(&1.known_top, 1)})

        :graveyard ->
          {moved, s} = State.move(s, p, :library, card, :graveyard)

          s
          |> State.update_player(p, &%{&1 | known_top: max(&1.known_top - 1, 0)})
          |> State.event({:explore_graveyard, p, moved.card.name})
      end

    run(s, spell, rest)
  end

  # "Tap X untapped Myr you control": X is how many were chosen; then the actions are done
  # to each of them.
  def apply(
        %State{pending: {:resolving, id, {:choose_each, p, count, r, chosen, actions}, rest}} = s,
        choice
      ) do
    case choice do
      {:choose, o} ->
        s = %{
          s
          | pending: {:resolving, id, {:choose_each, p, count, r, chosen ++ [o], actions}, rest}
        }

        if decision(s).options == [:done], do: __MODULE__.apply(s, :done), else: s

      :done ->
        s = State.update_spell(%{s | pending: nil}, id, &%{&1 | x: length(chosen)})
        spell = Enum.find(s.stack, &(&1.id == id))

        s =
          for o <- chosen, action <- actions, reduce: s do
            s ->
              if State.permanent(s, o),
                do: apply_effect(s, action, spell, {:permanent, o}),
                else: s
          end

        run(s, spell, rest)
    end
  end

  # 701.27a: each permanent and player chosen gets another counter of each kind it has.
  def apply(%State{pending: {:resolving, id, {:proliferate, p, chosen}, rest}} = s, choice) do
    spell = Enum.find(s.stack, &(&1.id == id))

    case choice do
      {:proliferate, x} ->
        chosen = chosen ++ [x]
        s = %{s | pending: {:resolving, id, {:proliferate, p, chosen}, rest}}
        if decision(s).options == [:done], do: __MODULE__.apply(s, :done), else: s

      :done ->
        s =
          Enum.reduce(chosen, %{s | pending: nil}, fn
            {:permanent, o}, s ->
              for {kind, n} <- State.permanent(s, o).counters, n > 0, reduce: s do
                s -> add_counters(s, o, kind, 1)
              end

            {:player, q}, s ->
              s
              |> State.update_player(q, &%{&1 | energy: &1.energy + 1})
              |> State.event({:energy, q, 1})
          end)

        run(s, spell, rest)
    end
  end

  # Endure: N +1/+1 counters on the permanent, or an N/N Spirit token.
  def apply(%State{pending: {:resolving, id, {:endure, p, source, n, token}, rest}} = s, choice) do
    spell = Enum.find(s.stack, &(&1.id == id))
    s = %{s | pending: nil}

    s =
      case choice do
        :counters -> add_counters(s, source, :p1p1, n)
        :token -> apply_effect(s, {:create_tokens, 1, token}, spell, {:player, p})
      end

    run(s, spell, rest)
  end

  # A card taken from the graveyard (from among those milled, or any that fits).
  def apply(
        %State{pending: {:resolving, id, {:graveyard_take, p, _, {_, to}}, rest}} = s,
        {:take, taken}
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))

    s =
      Enum.reduce(taken, %{s | pending: nil}, fn card, s ->
        # From whichever graveyard (or library, looked at) it's in, its owner's, to its
        # owner's hand or onto the battlefield under `p`'s control.
        [{owner, zone} | _] =
          for q <- s.order,
              zone <- [:graveyard, :library],
              Enum.any?(Map.fetch!(State.player(s, q), zone), &(&1.id == card)),
              do: {q, zone}

        s =
          if zone == :library,
            do: State.update_player(s, owner, &%{&1 | known_top: max(&1.known_top - 1, 0)}),
            else: s

        case to do
          :hand ->
            {object, s} = State.move(s, owner, zone, card, :hand)

            if zone == :graveyard,
              do: State.event(s, {:return_from_graveyard, owner, object.card.name}),
              else: s

          to when to in [:battlefield, :battlefield_tapped] ->
            {o, s} = State.move(s, owner, zone, card, :battlefield)
            o = %{o | controller: p}

            s
            |> State.update_permanent(
              o.id,
              &%{
                &1
                | controller: p,
                  tapped: to == :battlefield_tapped,
                  counters: State.entering_counters(s, o)
              }
            )
            |> State.event({:put_onto_battlefield, p, o.card.name, o.id})
        end
      end)

    s |> State.event({:took, p, length(taken)}) |> run(spell, rest)
  end

  def apply(
        %State{pending: {:resolving, id, {:choose_kind, p, _, then}, rest}} = s,
        {:choose, kind}
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))

    then =
      then
      |> Tuple.to_list()
      |> Enum.map(&if(&1 == :chosen, do: kind, else: &1))
      |> List.to_tuple()

    %{s | pending: nil}
    |> State.event({:choose_kind, p, kind})
    |> run(spell, [then | rest])
  end

  def apply(%State{pending: {:resolving, id, {:top_or_bottom, p, permanent}, rest}} = s, where)
      when where in [:top, :bottom] do
    spell = Enum.find(s.stack, &(&1.id == id))
    s = %{s | pending: nil}

    s =
      case permanent do
        # A spell: its card goes to its owner's library (a copy ceases to exist, 707.10a).
        {:spell, sid} ->
          moved = Enum.find(s.stack, &(&1.id == sid))

          if moved.copy,
            do: %{s | stack: Enum.reject(s.stack, &(&1.id == sid))},
            else: s |> State.move(moved.owner, :stack, sid, :library, where) |> elem(1)

        _ ->
          s |> State.leave_battlefield(State.permanent(s, permanent), :library, where) |> elem(1)
      end

    s
    |> State.event({:top_or_bottom, p, where})
    |> run(spell, rest)
  end

  def apply(%State{pending: {:resolving, id, {:put_from_hand, p, _, _}, rest}} = s, {:put, card}) do
    spell = Enum.find(s.stack, &(&1.id == id))
    {object, s} = State.move(%{s | pending: nil}, p, :hand, card, :battlefield)

    s
    |> State.event({:put_onto_battlefield, p, object.card.name, object.id})
    |> run(spell, rest)
  end

  # Each card goes on top as it's chosen: the last chosen ends up on top. Its owner knows it.
  def apply(%State{pending: {:resolving, id, {:put_back, p, n, x}, rest}} = s, {:put_back, card}) do
    spell = Enum.find(s.stack, &(&1.id == id))
    {_, s} = State.move(%{s | pending: nil}, p, :hand, card, :library)

    s =
      s
      |> State.update_player(p, &%{&1 | known_top: &1.known_top + 1})
      |> State.event({:put_back, p})

    if n > 1 and State.hand(s, p) != [],
      do: %{s | pending: {:resolving, id, {:put_back, p, n - 1, x}, rest}},
      else: run(s, spell, rest)
  end

  # 701.26: the chosen one of tapping or untapping it.
  def apply(%State{pending: {:resolving, id, {:tap_or_untap, _p, target, _}, rest}} = s, choice)
      when choice in [:tap, :untap] do
    spell = Enum.find(s.stack, &(&1.id == id))
    s = apply_effect(%{s | pending: nil}, {choice, nil}, spell, {:permanent, target})
    run(s, spell, rest)
  end

  # 701.38a: each player votes in turn; the cards with the most votes or tied for most are
  # returned.
  def apply(
        %State{pending: {:resolving, id, {:vote, [p | voters], ids, votes}, rest}} = s,
        {:vote, card}
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))
    votes = Map.update(votes, card, 1, &(&1 + 1))
    s = State.event(%{s | pending: nil}, {:vote, p, card})

    case voters do
      [_ | _] ->
        %{s | pending: {:resolving, id, {:vote, voters, ids, votes}, rest}}

      [] ->
        most = votes |> Map.values() |> Enum.max()
        owner = spell.controller

        votes
        |> Enum.filter(fn {_card, n} -> n == most end)
        |> Enum.reduce(s, fn {card, _}, s ->
          {object, s} = State.move(s, owner, :graveyard, card, :hand)
          State.event(s, {:return_from_graveyard, owner, object.card.name})
        end)
        |> run(spell, rest)
    end
  end

  # 702.110b: "when this creature exploits a creature" triggers on the sacrifice, even of
  # itself.
  def apply(%State{pending: {:resolving, id, {:exploit, p, source, name}, rest}} = s, choice) do
    spell = Enum.find(s.stack, &(&1.id == id))
    s = %{s | pending: nil}

    s =
      case choice do
        :decline ->
          s

        {:sacrifice, o} ->
          s
          |> State.sacrifice(p, State.permanent(s, o))
          |> State.event({:exploit, p, source, name})
      end

    run(s, spell, rest)
  end

  def apply(
        %State{pending: {:resolving, id, {:discard, p, {min, max}, k}, rest}} = s,
        choice
      ) do
    s = %{s | pending: nil}

    case choice do
      {:discard, card} ->
        s = discard(s, p, card)
        up_to = {:discard, p, {max(min - 1, 0), max - 1}, k + 1}

        if max > 1 and State.hand(s, p) != [],
          do: %{s | pending: {:resolving, id, up_to, rest}},
          else: run_chosen(s, id, k + 1, rest)

      :done when min == 0 ->
        run_chosen(s, id, k, rest)
    end
  end

  def apply(%State{pending: {:resolving, id, {:discard, p, n}, rest}} = s, {:discard, card}) do
    spell = Enum.find(s.stack, &(&1.id == id))
    s = discard(%{s | pending: nil}, p, card)

    if n > 1 and State.hand(s, p) != [],
      do: %{s | pending: {:resolving, id, {:discard, p, n - 1}, rest}},
      else: run(s, spell, rest)
  end

  def apply(
        %State{pending: {:resolving, id, {:return_chosen, _, _}, rest}} = s,
        {:choose, permanent}
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))
    s = %{s | pending: nil}
    {_, s} = State.leave_battlefield(s, State.permanent(s, permanent), :hand)
    run(s, spell, rest)
  end

  def apply(
        %State{pending: {:resolving, sid, {:pay_or, kind, p, cost, paid, declined}, rest}} = s,
        choice
      ) do
    spell = Enum.find(s.stack, &(&1.id == sid))

    case choice do
      :decline ->
        run(%{s | pending: nil}, spell, declined ++ rest)

      {:activate, source, i} ->
        Mana.activate(s, p, source, i)

      {:pay, colour} ->
        {pool, cost} = Mana.pay(State.player(s, p).mana, cost, colour)
        s = s |> State.update_player(p, &%{&1 | mana: pool}) |> State.event({:pay, p, colour})

        if cost == [],
          do: run(%{s | pending: nil}, spell, paid ++ rest),
          else: %{s | pending: {:resolving, sid, {:pay_or, kind, p, cost, paid, declined}, rest}}
    end
  end

  def apply(
        %State{pending: {:resolving, id, {:choose_quality, _, _, effect}, rest}} = s,
        {:choose, quality}
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))
    s = State.event(%{s | pending: nil}, {:chose, spell.controller, quality})
    run(s, spell, [chosen(effect, quality) | rest])
  end

  def apply(
        %State{pending: {:resolving, id, {:retarget, p, copy, [i | more], left}, rest}} = s,
        {:target, target}
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))

    s =
      State.update_spell(
        %{s | pending: nil},
        copy,
        &%{&1 | targets: List.replace_at(&1.targets, i, target)}
      )

    if more == [],
      do: run(s, spell, left ++ rest),
      else: %{s | pending: {:resolving, id, {:retarget, p, copy, more, left}, rest}}
  end

  def apply(
        %State{pending: {:resolving, id, {:choose_from_hand, _, p, _, action}, rest}} = s,
        {:choose, card}
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))

    s =
      case action do
        :discard ->
          discard(%{s | pending: nil}, p, card)

        :exile ->
          {exiled, s} = State.move(%{s | pending: nil}, p, :hand, card, :exile)
          State.event(s, {:exile_from_hand, p, exiled.card.name})
      end

    run(s, spell, rest)
  end

  # "You may pay {1}{U} any number of times": how many.
  def apply(
        %State{
          pending: {:resolving, id, {:may, p, [{:pay_mana_times, cost}], then, otherwise}, rest}
        } =
          s,
        :yes
      ),
      do: %{s | pending: {:resolving, id, {:pay_times, p, cost, then, otherwise}, rest}}

  def apply(
        %State{pending: {:resolving, id, {:pay_times, p, cost, then, _}, rest}} = s,
        {:times, k}
      ) do
    s = State.update_spell(s, id, &%{&1 | x: k})
    %{s | pending: {:resolving, id, {:pay_or, :pay, p, times(cost, k), [], []}, then ++ rest}}
  end

  def apply(
        %State{pending: {:resolving, id, {:may, p, action, then, otherwise}, rest}} = s,
        answer
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))
    s = %{s | pending: nil}

    case answer do
      :yes -> perform(s, spell, p, action, then ++ rest)
      :no -> run(s, spell, otherwise ++ rest)
    end
  end

  def apply(
        %State{pending: {:resolving, id, {:sacrifice_one, p, _}, rest}} = s,
        {:sacrifice, o}
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))
    object = State.permanent(s, o)
    rest = sacrificed_power(rest, Characteristics.power(s, object))
    %{s | pending: nil} |> State.sacrifice(p, object) |> run(spell, rest)
  end

  # "X is that creature's power": the sacrificed creature's as it last existed.
  defp sacrificed_power({:amount, :sacrificed_power}, power), do: max(power, 0)

  defp sacrificed_power(t, power) when is_tuple(t),
    do: t |> Tuple.to_list() |> sacrificed_power(power) |> List.to_tuple()

  defp sacrificed_power(list, power) when is_list(list),
    do: Enum.map(list, &sacrificed_power(&1, power))

  defp sacrificed_power(term, _power), do: term

  defp chosen(:chosen, quality), do: quality

  defp chosen(t, quality) when is_tuple(t),
    do: t |> Tuple.to_list() |> chosen(quality) |> List.to_tuple()

  defp chosen(l, quality) when is_list(l), do: Enum.map(l, &chosen(&1, quality))
  defp chosen(x, _quality), do: x

  # Conditions as a spell or ability resolves: "if this spell was kicked" (702.33d), "if it
  # was bargained" (702.166b), and the game's (`Doppelgang.Condition`).
  # The ability of a kicked permanent sees its source's kicker, as it last existed if it
  # has left (608.2h).
  defp holds?(s, %{ability: %{source: source}}, :kicked) do
    case known(s, source) do
      %{kicked: kicked} -> kicked
      nil -> false
    end
  end

  defp holds?(_s, spell, :kicked), do: spell.kicked
  defp holds?(_s, spell, :bargained), do: spell.bargained
  defp holds?(_s, spell, :cast_from_graveyard), do: spell.cast_from == :graveyard

  # "Unless this creature entered this turn": the turn its source entered the battlefield
  # as a new object (400.7), so neither summoning sickness nor a change of control; if it
  # has left, as it last existed (608.2h, `last_known`).
  defp holds?(s, spell, :not_entered_this_turn) do
    case known(s, spell.ability.source) do
      %{entered: turn} -> turn != s.turn
      nil -> true
    end
  end

  defp holds?(_s, spell, :not_cast_from_hand), do: spell.cast_from != :hand

  # "If it was attacking": the object the ability triggered on, as it last existed (608.2h).
  defp holds?(s, spell, :was_attacking) do
    id = spell.ability && Map.get(spell.ability, :subject)

    case {State.permanent(s, id), s.last_known} do
      {nil, %{^id => %{attacking: attacking}}} -> attacking
      _ -> id in s.attackers
    end
  end

  # "If it was an artifact": the target, as it last existed on the battlefield (608.2h).
  defp holds?(s, spell, {:target_was, i, type}) do
    with {:permanent, id} <- Enum.at(spell.targets, i),
         %Object{} = o <- known(s, id),
         do: type in Characteristics.types(s, o),
         else: (_ -> false)
  end

  # "If this creature's sneak cost was paid": how the source was cast, as it last existed.
  defp holds?(s, spell, {:source_cast_with, how}) do
    case known(s, spell.ability && spell.ability.source) do
      %Object{cast_with: cast_with} -> cast_with == how
      nil -> false
    end
  end

  # "If a creature is destroyed this way": the target was (701.8).
  defp holds?(s, spell, {:resolved_times, n}),
    do: Enum.count(s.activated, &(&1 == resolved_key(spell))) == n

  defp holds?(s, spell, {:destroyed, i}) do
    case Enum.at(spell.targets, i) do
      {:permanent, id} -> Enum.any?(s.events, &(&1 == {:destroyed, id}))
      _ -> false
    end
  end

  # Morbid and other conditions on the game (`Doppelgang.Condition`).
  defp holds?(s, spell, condition) when condition != :void,
    do: Condition.holds?(s, condition, spell.controller, spell)

  # Void: "if a nonland permanent left the battlefield this turn or a spell was warped this
  # turn".
  defp holds?(s, _spell, :void) do
    s
    |> State.this_turn()
    |> Enum.any?(fn
      {:dies, _, name, _} -> not Card.land?(Card.get_any(name))
      {:leaves, _, name, _, _} -> not Card.land?(Card.get_any(name))
      {:cast_with, _, _, :warp} -> true
      _ -> false
    end)
  end

  # A permanent, or as it last existed on the battlefield if it has left (608.2h).
  defp known(s, id) do
    State.permanent(s, id) ||
      case s.last_known do
        %{^id => %{object: o}} -> o
        _ -> nil
      end
  end

  defp run(s, spell, []), do: finish(s, spell)

  defp run(s, spell, [{:if, condition, then, otherwise} | rest]) do
    effects =
      if holds?(s, spell, condition), do: then, else: otherwise

    run(s, spell, effects ++ rest)
  end

  # "If you didn't put a card into your hand this way, ...": after looking at cards and
  # taking any number of them.

  # "You may [action]. If you do, ... If you don't, ...": its controller's choice, if the
  # action can be done (608.2c-d); if it can't, it isn't done.
  defp run(s, spell, [{:may, action, then, otherwise} | rest]) do
    s = %{s | moment: s.moment + 1}
    choice = {:may, spell.controller, action, then, otherwise}
    may(s, spell, choice, rest)
  end

  # "Any opponent may ...": with two players, the opponent's choice, and they do it.
  defp run(s, spell, [{:may, :opponent, action, then, otherwise} | rest]) do
    s = %{s | moment: s.moment + 1}
    opponent = Enum.find(s.order, &(&1 != spell.controller))
    may(s, spell, {:may, opponent, action, then, otherwise}, rest)
  end

  defp run(s, spell, [{:if_none_taken, effects} | rest]) do
    case Enum.find(s.events, &match?({:took, _, _}, &1)) do
      {:took, _, 0} -> run(s, spell, effects ++ rest)
      _ -> run(s, spell, rest)
    end
  end

  # "Return up to one other target permanent ... If you do, ...": only with that target
  # chosen and still legal (608.2b).
  defp run(s, spell, [{:if_target, i, effects} | rest]) do
    target = Enum.at(spell.targets, i)

    if target != nil and legal_target?(s, spell, i, target),
      do: run(s, spell, effects ++ rest),
      else: run(s, spell, rest)
  end

  defp run(s, spell, [effect | rest]) do
    # Each instruction happens at its own moment (`Doppelgang.State`).
    s = %{s | moment: s.moment + 1}

    case effect(s, amounts(s, spell, effect), spell) do
      # 608.2: nobody has priority while a spell resolves.
      {:choice, choice} -> %{s | pending: {:resolving, spell.id, choice, rest}, priority: nil}
      # A choice partway through an effect, after what it has done so far.
      {:choice, choice, s} -> %{s | pending: {:resolving, spell.id, choice, rest}, priority: nil}
      s -> run(s, spell, rest)
    end
  end

  defp may(s, spell, {:may, p, action, _then, otherwise} = choice, rest) do
    if possible?(s, spell, p, action),
      do: %{s | pending: {:resolving, spell.id, choice, rest}, priority: nil},
      else: run(s, spell, otherwise ++ rest)
  end

  # Whether `p` can do an optional action, so may choose to (608.2c-d): pay the cost (119.4
  # for life, 107.14 for energy), sacrifice one that fits, remove the counters. Any other
  # effect can be chosen.
  defp possible?(s, spell, p, {:may, _p, action, _then, _otherwise}),
    do: possible?(s, spell, p, action)

  defp possible?(s, spell, p, actions) when is_list(actions),
    do: Enum.all?(actions, &possible?(s, spell, p, &1))

  defp possible?(s, _spell, p, {:pay_mana, cost}), do: Mana.affordable?(s, p, cost)
  defp possible?(s, _spell, p, {:pay_mana_times, cost}), do: Mana.affordable?(s, p, cost)
  defp possible?(s, _spell, p, {:pay_energy, n}), do: State.player(s, p).energy >= n
  defp possible?(s, _spell, p, {:pay_life, n}), do: State.player(s, p).life >= n
  defp possible?(s, spell, p, {:sacrifice_one, r}), do: sacrificeable_one(s, spell, p, r) != []

  defp possible?(s, spell, p, {:each_chosen, {min, _}, r, _}),
    do: length(choosable(s, spell, p, r)) >= min

  defp possible?(s, spell, _p, {:remove_counters, kind, n, i}) when is_integer(n) do
    permanent =
      case {i, Enum.at(spell.targets, if(is_integer(i), do: i, else: -1))} do
        {:source, _} -> State.permanent(s, spell.ability.source)
        {i, {:permanent, id}} when is_integer(i) -> State.permanent(s, id)
        _ -> nil
      end

    permanent != nil and Map.get(permanent.counters, kind, 0) >= n
  end

  # "You may put a land card from among them into your hand": only if one was milled.
  defp possible?(s, _spell, p, {:put_from_among, kinds, _count, _to}),
    do: from_among(s, p, kinds) != []

  defp possible?(s, _spell, p, {:put_chosen, requirement, _count, _to}),
    do: chosen_cards(s, p, requirement) != []

  # "You may discard a card. When you do, ...": only with a card to discard.
  defp possible?(s, _spell, p, {:discard, n, :you}) when is_integer(n),
    do: length(State.hand(s, p)) >= n

  # "You may choose a nonland card from it": only if there's one.
  defp possible?(s, spell, _p, {:choose_from_hand, i, kind, _action}) do
    case Enum.at(spell.targets, i) do
      {:player, q} -> choosable(State.hand(s, q), kind) != []
      _ -> false
    end
  end

  defp possible?(s, spell, _p, {:cast_card, which, pay}) do
    target =
      if is_integer(which), do: Enum.at(spell.targets, which)

    castable_card(s, spell, which, pay, target) != nil
  end

  defp possible?(_s, _spell, _p, _effect), do: true

  defp cast_method(:free), do: :free
  defp cast_method(_pay), do: :by_effect

  # The card `{:cast_card, which, pay}` casts, if its controller could cast it so now.
  defp castable_card(s, spell, which, pay, target) do
    id =
      case {which, target} do
        {{:card, id}, _} ->
          id

        {i, {:card, id}} when is_integer(i) ->
          id

        {i, {:card, _owner, id}} when is_integer(i) ->
          id

        {:exiled, _} ->
          Enum.find_value(s.events, &(match?({:exiled_card, _, _}, &1) && elem(&1, 2)))

        _ ->
          nil
      end

    with {owner, zone} <- id && State.locate(s, id),
         card = Enum.find(Map.fetch!(State.player(s, owner), zone), &(&1.id == id)),
         false <- Card.land?(card.card),
         card = %{card | any_type: pay == :any_type},
         true <- Casting.castable?(s, spell.controller, card, cast_method(pay)) do
      card
    else
      _ -> nil
    end
  end

  defp chosen_cards(s, p, requirement),
    do: for({:card, id} <- Doppelgang.Target.candidates(s, requirement, p, nil), do: id)

  # The cards of `kinds` among "them": those just milled (`{:milled, p, ids}`) still in the
  # graveyard, or looked at (`{:looked_at, p, ids}`) still on top of the library.
  defp from_among(s, p, kinds) do
    for o <- them(s, p), Enum.any?(kinds, &card_kind?(o.card, &1)), do: o.id
  end

  defp them(s, p) do
    case Enum.find(s.events, &match?({kind, ^p, _} when kind in [:milled, :looked_at], &1)) do
      {:milled, _, ids} -> for o <- State.player(s, p).graveyard, o.id in ids, do: o
      {:looked_at, _, ids} -> for o <- State.player(s, p).library, o.id in ids, do: o
      nil -> []
    end
  end

  # Doing the optional action `p` chose to, then `next`: paying (a step at a time, as when
  # casting), sacrificing one of their choice, or the effects.
  defp perform(s, spell, p, [{:pay_mana, cost}], next),
    do: %{s | pending: {:resolving, spell.id, {:pay_or, :pay, p, cost, [], []}, next}}

  defp perform(s, spell, p, [{:pay_energy, n}], next),
    do: s |> pay_energy(p, n) |> run(spell, next)

  defp perform(s, spell, p, [{:pay_life, n}], next),
    do: s |> apply_effect({:pay_life, n}, spell, {:player, p}) |> run(spell, next)

  defp perform(s, spell, p, [{:sacrifice_one, requirement}], next),
    do: %{s | pending: {:resolving, spell.id, {:sacrifice_one, p, requirement}, next}}

  defp perform(s, spell, p, [{:each_chosen, count, r, actions}], next),
    do: %{s | pending: {:resolving, spell.id, {:choose_each, p, count, r, [], actions}, next}}

  defp perform(s, spell, _p, action, next), do: run(s, spell, action ++ next)

  # The permanents that fit, from the side of `p`, the player choosing.
  defp choosable(s, spell, p, requirement) do
    source = spell.ability && spell.ability.source
    for o <- s.battlefield, Target.matches?(s, o, requirement, p, source), do: o
  end

  # "Another creature": other than the ability's source.
  defp sacrificeable_one(s, spell, p, requirement) do
    source = spell.ability && spell.ability.source

    for o <- s.battlefield,
        o.controller == p,
        Target.matches?(s, o, requirement, p, source),
        do: o
  end

  # Amounts worked out as it resolves (see `Doppelgang.Card`): X, counts, devotion; X in a
  # cost ("unless its controller pays {X}").
  defp amounts(s, spell, {:amount, amount}), do: amount(s, spell, amount)
  defp amounts(s, spell, {:minus, amount}), do: -amounts(s, spell, amount)

  defp amounts(s, spell, tuple) when is_tuple(tuple),
    do: tuple |> Tuple.to_list() |> Enum.map(&amounts(s, spell, &1)) |> List.to_tuple()

  defp amounts(s, spell, list) when is_list(list) do
    list = Enum.map(list, &amounts(s, spell, &1))
    if :X in list, do: Casting.with_x(list, spell.x || 0), else: list
  end

  defp amounts(_s, _spell, term), do: term

  # How many were chosen is the spell's X ("then draw that many cards").
  defp run_chosen(s, id, n, rest) do
    s = State.update_spell(s, id, &%{&1 | x: n})
    run(s, Enum.find(s.stack, &(&1.id == id)), rest)
  end

  defp amount(_s, spell, :x), do: spell.x || 0

  # 601.2d: a target's share of what was divided among the targets.
  defp amount(_s, spell, {:divided, _n, i}), do: Enum.at(spell.division || [], i) || 0

  # "That much": the damage that triggered the ability.
  defp amount(_s, spell, :event), do: (spell.ability && Map.get(spell.ability, :amount)) || 0

  defp amount(s, spell, :chosen_power) do
    case spell.chosen do
      {:permanent, id, power} ->
        case State.permanent(s, id) do
          %{} = o -> Characteristics.power(s, o)
          nil -> power
        end

      {:card, _id, power} ->
        power

      nil ->
        0
    end
  end

  # The counters of a kind (`:any` for every counter) on the ability's source, or on it as
  # it last existed (608.2h).
  defp amount(s, spell, {:source_counters, kind}) do
    source = spell.ability && spell.ability.source

    counters =
      case {State.permanent(s, source), s.last_known} do
        {%{} = o, _} -> o.counters
        {nil, %{^source => %{object: o}}} -> o.counters
        {nil, _} -> %{}
      end

    if kind == :any, do: counters |> Map.values() |> Enum.sum(), else: Map.get(counters, kind, 0)
  end

  # Converge: the colours of mana spent to cast the spell the ability is about, or its
  # source.
  defp amount(s, spell, {:colours_spent, :it}) do
    id = Map.get(spell.ability || %{}, :subject) || (spell.ability && spell.ability.source)

    case Enum.find(s.stack, &(&1.id == id)) || State.permanent(s, id) do
      nil -> 0
      o -> State.colours_spent(o)
    end
  end

  defp amount(s, spell, {:if, condition, n}),
    do: if(Condition.holds?(s, condition, spell.controller), do: n, else: 0)

  defp amount(s, spell, {:plus, n, amount}), do: n + amount(s, spell, amount)
  defp amount(s, spell, {:times, n, amount}), do: n * amount(s, spell, amount)

  # "The number of creature cards in your graveyard".
  defp amount(s, spell, {:graveyard_cards, types}),
    do:
      Enum.count(
        State.player(s, spell.controller).graveyard,
        &(types == :any or Enum.any?(types, fn t -> t in &1.card.types end))
      )

  defp amount(s, spell, {:count, requirement}),
    do: Enum.count(s.battlefield, &Target.matches?(s, &1, requirement, spell.controller))

  # 700.5: each {B} in the mana costs of permanents its controller controls (and each
  # hybrid symbol with black).
  defp amount(s, spell, {:devotion, colour}) do
    for o <- s.battlefield,
        o.controller == spell.controller,
        symbol <- o.card.mana_cost,
        symbol == colour or (is_tuple(symbol) and colour in Tuple.to_list(symbol)),
        reduce: 0,
        do: (n -> n + 1)
  end

  # 608.2h: a target's (or the source's) toughness, or as it last existed on the battlefield.
  defp amount(s, spell, {:toughness, which}) do
    id =
      case which do
        :source -> spell.ability && spell.ability.source
        i -> with {:permanent, id} <- Enum.at(spell.targets, i), do: id, else: (_ -> nil)
      end

    case {State.permanent(s, id), s.last_known} do
      {%{} = o, _} -> Characteristics.toughness(s, o)
      {nil, %{^id => %{power_toughness: {_, toughness}}}} -> toughness
      _ -> 0
    end
  end

  # 607.2a: the mana value of the card the source's ability exiled.
  defp amount(s, spell, :exiled_mana_value) do
    with {owner, id} <- exiled(s, spell),
         %Object{card: card} <- Enum.find(State.player(s, owner).exile, &(&1.id == id)) do
      Card.mana_value(card)
    else
      _ -> 0
    end
  end

  # 608.2h: the source's power, or as it last existed on the battlefield.
  defp amount(s, spell, :source_power) do
    source = spell.ability && spell.ability.source

    case {State.permanent(s, source), s.last_known} do
      {%{} = o, _} -> Characteristics.power(s, o)
      {nil, %{^source => %{power_toughness: {power, _}}}} -> power
      {nil, _} -> spell.card.power || 0
    end
  end

  # An ability that has resolved just leaves the stack (it's not a card), and so does a copy
  # of a spell (707.10a: it ceases to exist).
  defp finish(s, %Object{} = object) when object.ability != nil or object.copy,
    do: %{s | stack: Enum.reject(s.stack, &(&1.id == object.id))}

  # 608.2n: an instant or sorcery goes to its owner's graveyard as the last step of resolving
  # (702.34a: to exile, if cast with flashback; 702.27a: to its owner's hand, with buyback).
  defp finish(s, spell) do
    to = if spell.buyback and not spell.flashback, do: :hand, else: off_stack(spell)

    cond do
      # 715.4: an Adventure that resolves is exiled instead, and its owner may cast the card
      # (its creature) from exile later.
      spell.cast_with == :adventure and to == :graveyard ->
        {exiled, s} = State.move(s, spell.owner, :stack, spell.id, :exile)
        s = set_may_cast(s, exiled, {:on_adventure, s.turn})
        State.event(s, {:on_adventure, spell.owner, exiled.card.name})

      # An Omen that resolves is shuffled into its owner's library instead.
      spell.cast_with == :omen and to == :graveyard ->
        {_, s} = State.move(s, spell.owner, :stack, spell.id, :library)
        s |> State.shuffle_library(spell.owner) |> State.event({:omen, spell.owner})

      true ->
        finish_card(s, spell, to)
    end
  end

  defp set_may_cast(s, card, may_cast) do
    State.update_player(s, card.owner, fn player ->
      exile =
        for o <- player.exile, do: if(o.id == card.id, do: %{o | may_cast: may_cast}, else: o)

      %{player | exile: exile}
    end)
  end

  defp finish_card(s, spell, to) do
    # 702.88a: rebound, cast from the hand, exiles it instead, to be cast at the next upkeep.
    if spell.card.rebound and spell.cast_from == :hand and to == :graveyard do
      {exiled, s} = State.move(s, spell.owner, :stack, spell.id, :exile)
      State.may_cast(s, spell.owner, exiled.id, {:rebound, s.turn})
    else
      {_, s} = State.move(s, spell.owner, :stack, spell.id, to)
      if to == :hand, do: State.event(s, {:buyback, spell.owner, spell.card.name}), else: s
    end
  end

  # Tapped and attacking (506.3: never declared, so "whenever this attacks" doesn't
  # trigger); unblocked, as blockers have been declared (509.1h).
  defp enter_attacking(s, id) do
    s = State.update_permanent(s, id, &%{&1 | tapped: true})
    %{s | attackers: s.attackers ++ [id]}
  end

  defp off_stack(%Object{flashback: true}), do: :exile
  defp off_stack(_spell), do: :graveyard

  # 701.14a-b: each deals damage equal to its power to the other; if either is no longer a
  # legal target, neither deals damage.
  defp effect(s, {:fight, i, j}, spell) do
    [a, b] = for k <- [i, j], do: fight_target(s, spell, k)

    if a && b do
      # 701.14b: at the same time.
      Damage.deal_all(
        s,
        [
          {a, {:permanent, b.id}, Characteristics.power(s, a)},
          {b, {:permanent, a.id}, Characteristics.power(s, b)}
        ],
        :damage
      )
    else
      s
    end
  end

  # "Target creature you control deals damage equal to its power to target creature you
  # don't control": one-sided, so if either target is illegal no damage is dealt (608.2b).
  # Ram Through: "if the creature you control has trample, excess damage is dealt to that
  # creature's controller instead" (excess over lethal damage, as in 702.19b).
  defp effect(s, {:bite, i, j, excess}, spell) do
    [a, b] = for k <- [i, j], do: fight_target(s, spell, k)

    if a && b do
      power = Characteristics.power(s, a)

      {to_creature, to_player} =
        if excess == :trample_excess and Characteristics.has?(s, a, :trample) do
          lethal = Combat.lethal_damage(s, a, b)
          {min(power, lethal), max(power - lethal, 0)}
        else
          {power, 0}
        end

      Damage.deal_all(
        s,
        [{a, {:permanent, b.id}, to_creature}, {a, {:player, b.controller}, to_player}],
        :damage
      )
    else
      s
    end
  end

  # Endure: with the permanent gone, only the token can be made.
  defp effect(s, {:endure, n, :source, token}, spell) do
    source = spell.ability.source
    p = spell.controller

    if State.permanent(s, source),
      do: {:choice, {:endure, p, source, n, token}},
      else: apply_effect(s, {:create_tokens, 1, token}, spell, {:player, p})
  end

  defp effect(s, effect, spell) do
    case target_index(effect) do
      :you ->
        apply_effect(s, effect, spell, {:player, spell.controller})

      # 607.2a: the owner of the card the source's ability exiled, if it did.
      :exiled_owner ->
        case exiled(s, spell) do
          {owner, _id} -> apply_effect(s, effect, spell, {:player, owner})
          nil -> s
        end

      # "This creature": the ability's source, if it's still on the battlefield.
      :source ->
        if State.permanent(s, spell.ability.source),
          do: apply_effect(s, effect, spell, {:permanent, spell.ability.source}),
          else: s

      # The permanent a triggered ability is about ("when enchanted creature is dealt
      # damage, destroy it"), if it's still on the battlefield; or the spell ("whenever you
      # cast a creature spell, that creature ..."), if it's still on the stack.
      :subject ->
        id = spell.ability.subject

        cond do
          State.permanent(s, id) -> apply_effect(s, effect, spell, {:permanent, id})
          Enum.any?(s.stack, &(&1.id == id)) -> apply_effect(s, effect, spell, {:spell, id})
          true -> s
        end

      # What the ability's source (an Aura or Equipment) is attached to.
      :attached ->
        with %{attached_to: id} when id != nil <- State.permanent(s, spell.ability.source),
             %{} <- State.permanent(s, id) do
          apply_effect(s, effect, spell, {:permanent, id})
        else
          _ -> s
        end

      nil ->
        apply_effect(s, effect, spell, nil)

      # The card a leaves-the-battlefield ability's source (or the creature its source
      # enchanted) became in its owner's graveyard, if it's still there (400.7).
      which when which in [:source_card, :subject_card] ->
        id = if which == :source_card, do: spell.ability.source, else: spell.ability.subject

        case s.last_known do
          # "When it dies or is exiled, return it to the battlefield" (earthbend): from exile
          # too.
          %{^id => %{zone: :exile, id: card, object: %{owner: owner}}}
          when elem(effect, 0) == :return_card ->
            if Enum.any?(State.player(s, owner).exile, &(&1.id == card)),
              do: apply_effect(s, effect, spell, {:card, owner, card}),
              else: s

          %{^id => %{zone: :graveyard, id: card, object: %{owner: owner}}} ->
            if Enum.any?(State.player(s, owner).graveyard, &(&1.id == card)),
              do: apply_effect(s, effect, spell, {:card, owner, card}),
              else: s

          # A card that went to the graveyard from elsewhere (discarded), if it's still there.
          _ ->
            case graveyard_owner(s, id) do
              nil -> s
              owner -> apply_effect(s, effect, spell, {:card, owner, id})
            end
        end

      # "Each player who controls a permanent named [this card]" (Bonder's Ornament).
      :each_controlling_same_name ->
        s.order
        |> Enum.filter(fn p ->
          Enum.any?(s.battlefield, &(&1.controller == p and &1.card.name == spell.card.name))
        end)
        |> Enum.reduce(s, &apply_effect(&2, effect, spell, {:player, &1}))

      # "Each player" draws: in APNAP order (101.4). Only effects that need no choice read
      # "each player" this way.
      :each_player ->
        {before, from_active} = Enum.split_while(s.order, &(&1 != s.active))

        Enum.reduce(from_active ++ before, s, fn p, s ->
          %State{} = apply_effect(s, effect, spell, {:player, p})
        end)

      # "Each opponent", not targeted. The engine has two players, so a choice (a discard)
      # only ever comes from the one opponent.
      :each_opponent ->
        s.order
        |> Enum.reject(&(&1 == spell.controller))
        |> Enum.reduce_while(s, fn p, s ->
          case apply_effect(s, effect, spell, {:player, p}) do
            {:choice, _} = choice -> {:halt, choice}
            {:choice, _, _} = choice -> {:halt, choice}
            s -> {:cont, s}
          end
        end)

      # "X target creature cards", "divided among any number of targets": each target from
      # the `i`th on, damage as divided (601.2d).
      # Damage divided among targets is dealt to all of them at once (120.3).
      {:each_from, i} when elem(effect, 0) == :damage and elem(effect, 1) == :divided ->
        dealt =
          for {target, k} <- spell.targets |> Enum.with_index() |> Enum.drop(i),
              legal_target?(s, spell, k, target),
              do: {spell, target, Enum.at(spell.division, k)}

        Damage.deal_all(s, dealt, :damage)

      {:each_from, i} ->
        spell.targets
        |> Enum.with_index()
        |> Enum.drop(i)
        |> Enum.reduce(s, fn {target, k}, s ->
          effect =
            case effect do
              {:damage, :divided, _} -> {:damage, Enum.at(spell.division, k), k}
              _ -> put_elem(effect, tuple_size(effect) - 1, k)
            end

          # An "up to" target left unchosen is nil.
          if target != nil and legal_target?(s, spell, k, target),
            do: apply_effect(s, effect, spell, target),
            else: s
        end)

      index ->
        target = Enum.at(spell.targets, index)

        # 608.2b: the effect does nothing to a target that has become illegal (or that
        # wasn't chosen: an "up to" target, or one of a mode not chosen).
        if target != nil and legal_target?(s, spell, index, target),
          do: apply_effect(s, effect, spell, target),
          else: s
    end
  end

  # Which of the spell's targets an effect works on: an index, `:you` (its controller,
  # not targeted) or nil (no one in particular).
  defp target_index({:damage, _amount, i}), do: i
  defp target_index({:each, _requirement, _actions}), do: nil
  defp target_index({:counter, i}), do: i
  defp target_index({:counter, i, _to}), do: i
  defp target_index({:counter_unless_pays, _cost, i}), do: i
  defp target_index({:countered, _spell_id}), do: nil
  defp target_index({:reveal_hand, i}), do: i
  defp target_index({:graveyard_to_bottom, who}), do: who
  defp target_index({:choose_from_hand, i, _filter, _action}), do: i
  defp target_index({:discard, _n, who}), do: who
  defp target_index({:draw, _n, who}), do: who
  defp target_index({:discard_hand, who}), do: who
  defp target_index({:gain_life, _n, who}), do: who
  defp target_index({:lose_life, _n, who}), do: who
  defp target_index({:pump, _power, _toughness, i}), do: i
  defp target_index({:grant, _keywords, i}), do: i
  defp target_index({:put_counters, _kind, _n, i}), do: i
  defp target_index({:destroy, i}), do: i
  defp target_index({:exile, i}), do: i
  defp target_index({:return_to_hand, i}), do: i
  defp target_index({:return_chosen, _requirement}), do: :you
  defp target_index({:tap, i}), do: i
  defp target_index({:gain_life_equal_to_power, i}), do: i
  defp target_index({:create_tokens, _n, _token}), do: :you
  defp target_index({:create_tokens, _n, _token, who}), do: who
  defp target_index({:create_tapped_tokens, _n, _token}), do: :you
  defp target_index({:pump_attackers, _power, _toughness, _which}), do: nil
  defp target_index({:delayed, _trigger}), do: :you
  defp target_index({:pay_life, _n}), do: :you
  defp target_index({:move_counters, i}), do: i
  defp target_index({:provoke, i}), do: i
  defp target_index({:earthbend, _n, i}), do: i
  defp target_index({:adapt, _n}), do: :source
  defp target_index({:untap, i}), do: i
  defp target_index({:attach, i}), do: i
  defp target_index({:blink, i}), do: i
  defp target_index({:flicker, i}), do: i
  defp target_index({:blink_at_end, i}), do: i
  defp target_index({:return_from_exile, _id}), do: nil
  defp target_index({:skip_untap, i}), do: i
  defp target_index({:exile_until, i}), do: i
  defp target_index({:return_exiled}), do: nil
  defp target_index({:mill, _n, who}), do: who
  defp target_index({:add_mana, _mana}), do: :you
  defp target_index({:untap_lands, _n}), do: :you
  defp target_index({:return_all, _type, _tapped}), do: :you
  defp target_index({:remove_counters, _kind, _n, i}), do: i
  defp target_index({:ward, _cost, _id}), do: nil
  defp target_index({:become_monarch}), do: :you
  defp target_index({:attach_to_token}), do: :source
  defp target_index({:search_land, _filter, _to}), do: :you
  defp target_index({:search_card, _filter, _to}), do: :you
  defp target_index({:put_from_among, _kinds, _count, _to}), do: :you
  defp target_index({:put_chosen, _requirement, _count, _to}), do: :you
  defp target_index({:look_top, _n}), do: :you
  defp target_index({:put_rest, _to}), do: :you
  defp target_index({:choose_kind, _kinds, _then}), do: :you
  defp target_index({:reveal_take_all, _n, _kind}), do: :you
  defp target_index({:reveal_until, _kind}), do: :you
  defp target_index({:reveal_top_land}), do: :you
  defp target_index({:graveyard_take, _types}), do: :you
  defp target_index({:return_then_discard, i}), do: i
  defp target_index({:transform}), do: :source
  defp target_index({:remove_time_counter}), do: :source
  defp target_index({:exile_return_transformed}), do: nil
  defp target_index({:exile_return_transformed, :owner}), do: nil
  defp target_index({:return_transformed}), do: nil
  defp target_index({:return_random, _type}), do: :you
  defp target_index({:return_source_to_battlefield, _tapped, _counters}), do: nil
  defp target_index({:return_source_to_hand}), do: nil
  defp target_index({:tap_or_untap, i}), do: i
  defp target_index({:exile_graveyard, i}), do: i
  defp target_index({:vote_return, _types}), do: :you
  defp target_index({:chain_copy, _i, _cost}), do: nil
  defp target_index({:copy_for, _id, _p}), do: nil
  defp target_index({:choice, _choice}), do: nil
  defp target_index({:put_from_hand, _type}), do: :you
  defp target_index({:put_back, _n}), do: :you
  defp target_index({:get_energy, _n, who}), do: who
  defp target_index({:pay_any_energy, _effect}), do: nil
  defp target_index({:scry, _n, who}), do: who
  defp target_index({:unearth}), do: nil
  defp target_index({:sacrifice_n, _n, _kind, who}), do: who
  defp target_index({:sacrifice_each, _n, _kind}), do: nil
  defp target_index({:keep_one_of_each, _types}), do: nil
  defp target_index({:connive, _n, i}), do: i
  defp target_index({:dig, _n, _filter, _take, _into, _to, who}), do: who
  defp target_index({:surveil, _n, who}), do: who
  defp target_index({:regenerate, i}), do: i
  defp target_index({:become, _changes, i}), do: i
  defp target_index({:become_prepared, i}), do: i
  defp target_index({:gain_control, i}), do: i
  defp target_index({:gain_control_while, i}), do: i
  defp target_index({:detain, i}), do: i
  defp target_index({:station}), do: :source
  defp target_index({:prevent_from, _quality}), do: nil
  defp target_index({:return_card, which, _opts}), do: which
  defp target_index({:card_to_bottom, which}), do: which
  defp target_index({:top_or_bottom, i}), do: i
  defp target_index({:lose_life_equal, _quality, i}), do: i
  defp target_index({:grant_trigger, _trigger, i}), do: i
  defp target_index({:choose_quality, _qualities, _effect}), do: :you
  defp target_index({:shield_from_opponents, i}), do: i
  defp target_index({:remove_counter_or_sacrifice, _kind}), do: :source
  defp target_index({:amass, _type, _n, _token}), do: :you
  defp target_index({:explore, i}), do: i
  defp target_index({:endure, _n, i, _token}), do: i
  defp target_index({:proliferate}), do: :you
  defp target_index({:each_chosen, _count, _requirement, _actions}), do: nil
  defp target_index({:enters_with_counters, _kind, _n, i}), do: i
  defp target_index({:put_source_counters, i}), do: i
  defp target_index({:emblem, _triggers}), do: :you
  defp target_index({:phase_out, i}), do: i
  defp target_index({:countered_source, _requirement, _actions}), do: nil
  defp target_index({:lose_abilities, _duration, i}), do: i
  defp target_index({:reflexive, _trigger}), do: nil
  defp target_index({:mobilize, _n, _token}), do: :you
  defp target_index({:create_attacking_tokens, _n, _token}), do: :you
  defp target_index({:sacrifice, i}), do: i
  defp target_index({:sacrifice_at, _when}), do: :source
  defp target_index({:exploit}), do: :you
  defp target_index({:exile_top, _n}), do: :you
  defp target_index({:until_your_next_turn, effect}), do: target_index(effect)
  defp target_index({:may_cast_from_graveyard, _type}), do: :you
  defp target_index({:exile_random}), do: :you
  defp target_index({:may_play_exiled, _n, _until, _what, _pay}), do: :you
  defp target_index({:put_on_library, i}), do: i
  defp target_index({:copy_spell, _id, _n}), do: nil
  defp target_index({:return_to_battlefield, i}), do: i
  defp target_index({:rebound}), do: nil
  defp target_index({:echo, _cost}), do: :source
  defp target_index({:ninjutsu}), do: nil
  defp target_index({:cast_card, i, _pay}) when is_integer(i), do: i
  defp target_index({:cast_card, _which, _pay}), do: nil
  defp target_index({:discover, _n}), do: :you
  defp target_index({:extra_end_step}), do: nil
  defp target_index({:cast_discovered, _id}), do: :you
  defp target_index({:discovered_to_hand, _id}), do: :you
  defp target_index({:warp_exile, i}), do: i
  defp target_index({:double_counters, _kind, i}), do: i

  defp apply_effect(s, {:damage, amount, _}, spell, target),
    do: Damage.deal(s, spell, target, amount, :damage)

  defp apply_effect(_s, {:choose_quality, qualities, effect}, _spell, {:player, p}),
    do: {:choice, {:choose_quality, p, qualities, effect}}

  # "Can't be the target of spells or abilities your opponents control this turn."
  defp apply_effect(s, {:shield_from_opponents, _}, spell, {:permanent, id}) do
    keywords = [{:untargetable_by_opponents_of, spell.controller}]

    s
    |> State.add_effect(id, %{keywords: keywords})
    |> State.event({:grant, spell.card.name, id, keywords})
  end

  # 702.32a: fading, "remove a fade counter from it. If you can't, sacrifice it."
  defp apply_effect(s, {:remove_counter_or_sacrifice, kind}, _spell, {:permanent, id}) do
    o = State.permanent(s, id)

    case o.counters do
      %{^kind => n} when n > 1 ->
        State.update_permanent(s, id, &%{&1 | counters: %{&1.counters | kind => n - 1}})

      %{^kind => _} ->
        State.update_permanent(s, id, &%{&1 | counters: Map.delete(&1.counters, kind)})

      _ ->
        State.sacrifice(s, o.controller, o)
    end
  end

  # 205.1b, 613.1d: "becomes a 2/2 Golem artifact creature until end of turn".
  defp apply_effect(s, {:become_prepared, _}, _spell, {:permanent, id}),
    do: State.update_permanent(s, id, &%{&1 | prepared: true})

  defp apply_effect(s, {:become, changes, _}, spell, {:permanent, id}) do
    s
    |> State.add_effect(id, changes)
    |> State.event({:become, spell.card.name, id})
  end

  # 613.1b: control until end of turn (`Doppelgang.Turn.finish_cleanup/1` gives it back).
  # 302.6: its new controller hasn't controlled it since their turn began.
  defp apply_effect(s, {:gain_control, _}, spell, {:permanent, id}),
    do: gain_control(s, spell, id, %{})

  # 611.2b: for as long as the source remains on the battlefield (`State.leave_battlefield/4`
  # gives it back); if it has already left, the effect does nothing.
  defp apply_effect(s, {:gain_control_while, _}, spell, {:permanent, id}) do
    source = spell.ability && spell.ability.source

    if State.permanent(s, source),
      do: gain_control(s, spell, id, %{until: {:leaves, source}}),
      else: s
  end

  # "Until your next turn" (611.2b): the effects it makes end as that turn begins.
  defp apply_effect(s, {:until_your_next_turn, effect}, spell, target) do
    n = length(s.effects)
    s = apply_effect(s, effect, spell, target)
    {before, added} = Enum.split(s.effects, n)

    %{
      s
      | effects: before ++ for(e <- added, do: Map.put(e, :until, {:next_turn, spell.controller}))
    }
  end

  # 701.35a: detain, until its controller's next turn.
  defp apply_effect(s, {:detain, _}, spell, {:permanent, id}) do
    changes = %{
      keywords: [:cant_attack, :cant_block, :cant_activate],
      until: {:next_turn, spell.controller}
    }

    s |> State.add_effect(id, changes) |> State.event({:detain, spell.controller, id})
  end

  # 702.184a: station, charge counters equal to the tapped creature's power.
  defp apply_effect(s, {:station}, spell, {:permanent, _} = source) do
    case Map.get(spell.ability, :tapped_power, 0) do
      n when n > 0 -> apply_effect(s, {:put_counters, :charge, n, :source}, spell, source)
      _ -> s
    end
  end

  # 701.19a: a regeneration shield, used up the next time it would be destroyed this turn
  # (`State.destroy/2`).
  defp apply_effect(s, {:regenerate, _}, spell, {:permanent, id}) do
    %{s | effects: s.effects ++ [%{object: id, shield: :regenerate}]}
    |> State.event({:regeneration_shield, spell.card.name, id})
  end

  # 615: a prevention effect until end of turn on damage from sources with the quality.
  defp apply_effect(s, {:prevent_from, quality}, spell, nil) do
    %{s | effects: s.effects ++ [%{object: nil, prevent: quality}]}
    |> State.event({:prevent_from, spell.controller, quality})
  end

  defp apply_effect(s, {:return_card, _, opts}, _spell, {:card, owner, id}) do
    {^owner, zone} = State.locate(s, id)
    {o, s} = State.move(s, owner, zone, id, :battlefield)
    counters = Map.merge(State.entering_counters(s, o), opts.counters, fn _, a, b -> a + b end)

    s
    |> State.update_permanent(o.id, &%{&1 | counters: counters, tapped: opts.tapped})
    |> State.event({:put_onto_battlefield, owner, o.card.name, o.id})
  end

  # Its owner chooses.
  defp apply_effect(s, {:top_or_bottom, _}, _spell, {:permanent, id}),
    do: {:choice, {:top_or_bottom, State.permanent(s, id).owner, id}}

  defp apply_effect(s, {:top_or_bottom, _}, _spell, {:spell, id}),
    do: {:choice, {:top_or_bottom, Enum.find(s.stack, &(&1.id == id)).owner, {:spell, id}}}

  defp apply_effect(s, {:card_to_bottom, _}, _spell, {:card, owner, id}) do
    {card, s} = State.move(s, owner, :graveyard, id, :library, :bottom)
    State.event(s, {:put_on_bottom, owner, card.card.name})
  end

  defp apply_effect(s, {:return_to_hand, _}, _spell, {:card, owner, id}) do
    {card, s} = State.move(s, owner, :graveyard, id, :hand)
    State.event(s, {:return_from_graveyard, owner, card.card.name})
  end

  # "You lose life equal to that creature's toughness", "that card's mana value".
  defp apply_effect(s, {:lose_life_equal, :toughness, _}, spell, {:permanent, id}) do
    n = max(Characteristics.toughness(s, State.permanent(s, id)), 0)
    apply_effect(s, {:lose_life, n, :you}, spell, {:player, spell.controller})
  end

  defp apply_effect(s, {:lose_life_equal, :mana_value, _}, spell, {:card, id}) do
    owner = graveyard_owner(s, id)
    card = Enum.find(State.player(s, owner).graveyard, &(&1.id == id))
    n = Card.mana_value(card.card)
    apply_effect(s, {:lose_life, n, :you}, spell, {:player, spell.controller})
  end

  defp apply_effect(s, {:grant_trigger, trigger, _}, spell, {:permanent, id}) do
    s
    |> State.add_effect(id, %{triggers: [trigger]})
    |> State.event({:grant, spell.card.name, id, [trigger.when]})
  end

  # Players have no abilities to gain ("a creature dealt damage this way", a player).
  defp apply_effect(s, {:grant, _, _}, _spell, {:player, _}), do: s

  defp apply_effect(s, {:counter, _}, spell, {:spell, id}), do: counter(s, spell, id)

  # 614.1a: "If that spell is countered this way, exile it instead of putting it into its
  # owner's graveyard".
  defp apply_effect(s, {:counter, _, :exile}, spell, {:spell, id}),
    do: counter(s, spell, id, :exile)

  # 614.1c: "that creature enters with an additional +1/+1 counter on it": as the spell
  # resolves and it enters (see `resolve_top/1`).
  defp apply_effect(s, {:enters_with_counters, kind, n, _}, _spell, {:spell, id}),
    do: if(n > 0, do: State.add_effect(s, id, %{enters_with: %{kind => n}}), else: s)

  # 118.12: "unless [a player] pays": that player chooses whether to pay, if they can.
  defp apply_effect(s, {:counter_unless_pays, cost, _}, spell, {:spell, id}) do
    p = Enum.find(s.stack, &(&1.id == id)).controller

    if Mana.affordable?(s, p, cost),
      do: {:choice, {:pay_or, :pay_unless, p, cost, [], [{:countered, id}]}},
      else: counter(s, spell, id)
  end

  defp apply_effect(s, {:countered, id}, spell, nil), do: counter(s, spell, id)

  # Each card from the graveyard to the bottom of the library, in a random order.
  defp apply_effect(s, {:graveyard_to_bottom, _}, _spell, {:player, p}) do
    {keyed, rng} =
      Enum.map_reduce(State.player(s, p).graveyard, s.rng, fn o, rng ->
        {key, rng} = :rand.uniform_s(rng)
        {{key, o.id}, rng}
      end)

    keyed
    |> Enum.sort()
    |> Enum.reduce(%{s | rng: rng}, fn {_, id}, s ->
      s |> State.move(p, :graveyard, id, :library, :bottom) |> elem(1)
    end)
    |> State.event({:graveyard_to_bottom, p, length(keyed)})
  end

  # A revealed hand is shown to every player.
  defp apply_effect(s, {:reveal_hand, _}, _spell, {:player, p}) do
    names = s |> State.hand(p) |> Enum.map(& &1.card.name) |> Enum.sort()
    State.event(s, {:reveal, p, names})
  end

  # 701.9b: a player told to discard chooses the cards; with an empty hand nothing happens.
  # "Discard up to two cards": as many as they choose, up to two.
  defp apply_effect(s, {:discard, {min, max}, _}, spell, {:player, p}) do
    if State.hand(s, p) == [],
      do: State.update_spell(s, spell.id, &%{&1 | x: 0}),
      else: {:choice, {:discard, p, {min, max}, 0}}
  end

  defp apply_effect(s, {:discard, n, _}, _spell, {:player, p}) do
    if State.hand(s, p) == [], do: s, else: {:choice, {:discard, p, n}}
  end

  defp apply_effect(s, {:draw, n, _}, _spell, {:player, p}), do: State.draw_n(s, p, n)

  defp apply_effect(s, {:discard_hand, _}, _spell, {:player, p}) do
    State.hand(s, p) |> Enum.reduce(s, &discard(&2, p, &1.id))
  end

  # 119.3: life gained or lost changes the life total.
  defp apply_effect(s, {:gain_life, n, _}, _spell, {:player, p}) do
    s |> State.update_player(p, &%{&1 | life: &1.life + n}) |> State.event({:gain_life, p, n})
  end

  defp apply_effect(s, {:lose_life, n, _}, _spell, {:player, p}) do
    s |> State.update_player(p, &%{&1 | life: &1.life - n}) |> State.event({:lose_life, p, n})
  end

  defp apply_effect(s, {:pump, power, toughness, _}, spell, {:permanent, id}) do
    s
    |> State.add_effect(id, %{power: power, toughness: toughness})
    |> State.event({:pump, spell.card.name, id, power, toughness})
  end

  # A creature spell that gains a keyword has it as the permanent it becomes (see
  # `resolve_top/1`).
  defp apply_effect(s, {:grant, keywords, _}, _spell, {:spell, id}),
    do: State.add_effect(s, id, %{keywords: keywords})

  defp apply_effect(s, {:grant, keywords, _}, spell, {:permanent, id}) do
    s
    |> State.add_effect(id, %{keywords: keywords})
    |> State.event({:grant, spell.card.name, id, keywords})
  end

  # 701.17a: the player chooses which of their permanents to sacrifice; with fewer than
  # asked for, they sacrifice them all.
  # 101.4: "each player sacrifices": the active player chooses first, then each other player
  # in turn order, knowing what was chosen before; then all of them are sacrificed at once.
  # Each player in turn order (101.4) chooses one nonland permanent of each type to keep;
  # then each sacrifices the rest at once.
  defp apply_effect(s, {:keep_one_of_each, types}, _spell, nil) do
    queue = for p <- s.order, type <- types, do: {p, type}

    case next_keep(s, queue, []) do
      {:choice, choice} -> {:choice, choice}
      s -> s
    end
  end

  defp apply_effect(s, {:sacrifice_each, n, kind}, _spell, nil) do
    {after_active, before} = Enum.split_while(s.order, &(&1 != s.active))
    queue = for p <- before ++ after_active, do: {p, n}
    next_sacrifice(s, queue, kind, [])
  end

  defp apply_effect(s, {:sacrifice_n, n, kind, _}, _spell, {:player, p}) do
    case sacrificeable(s, p, kind) do
      [] -> s
      _ -> {:choice, {:sacrifice_n, p, n, kind}}
    end
  end

  # 702.84a: unearth returns the card from its owner's graveyard, if it's still there.
  defp apply_effect(s, {:unearth}, spell, nil) do
    p = spell.controller
    id = spell.ability.source

    if Enum.any?(State.player(s, p).graveyard, &(&1.id == id)) do
      {o, s} = State.move(s, p, :graveyard, id, :battlefield)

      s
      |> State.update_permanent(
        o.id,
        &%{&1 | unearthed: true, counters: State.entering_counters(s, o)}
      )
      |> State.event({:put_onto_battlefield, p, o.card.name, o.id})
    else
      s
    end
  end

  # 701.50a: to connive N, its controller draws N cards, then discards N cards; a +1/+1
  # counter on it for each nonland card discarded.
  defp apply_effect(s, {:connive, n, _}, _spell, {:permanent, id}) do
    p = State.permanent(s, id).controller
    s = s |> State.draw_n(p, n) |> State.event({:connive, p, id})

    if n == 0 or State.hand(s, p) == [],
      do: s,
      else: {:choice, {:connive, p, id, n, 0}, s}
  end

  # Looking at the top cards of a library: the player chooses what to take.
  defp apply_effect(s, {:dig, n, filter, take, into, to, _}, spell, {:player, owner}) do
    case Enum.take(State.player(s, owner).library, n) do
      [] ->
        s

      looked ->
        ids = Enum.map(looked, & &1.id)
        {:choice, {:dig, spell.controller, owner, ids, filter, take, {into, to}}}
    end
  end

  # Scavenge: as many counters as the card's power (it's in exile by now, 702.97a).
  defp apply_effect(s, {:put_counters, kind, :card_power, i}, spell, target),
    do: apply_effect(s, {:put_counters, kind, spell.card.power, i}, spell, target)

  # "Equal to the difference": its power above its base power (208.4).
  defp apply_effect(s, {:put_counters, kind, :power_above_base, i}, spell, {:permanent, id}) do
    o = State.permanent(s, id)
    n = Characteristics.power(s, o) - Characteristics.base_power(s, o)
    if n > 0, do: apply_effect(s, {:put_counters, kind, n, i}, spell, {:permanent, id}), else: s
  end

  defp apply_effect(s, {:put_counters, kind, n, _}, _spell, {:permanent, id}),
    do: add_counters(s, id, kind, n)

  # 701.10e: doubling the counters of a kind on a permanent puts that many more on it.
  defp apply_effect(s, {:double_counters, kind, _}, _spell, {:permanent, id}) do
    case Map.get(State.permanent(s, id).counters, kind, 0) do
      0 -> s
      n -> add_counters(s, id, kind, n)
    end
  end

  # 701.47a: amass, onto an Army its controller controls, else a new 0/0 Army token; the
  # Army becomes the amassing subtype too. (With more than one Army, the first.)
  defp apply_effect(s, {:amass, type, n, token}, spell, {:player, p}) do
    {army, s} =
      case Enum.find(s.battlefield, &(&1.controller == p and :army in &1.card.subtypes)) do
        nil ->
          s = apply_effect(s, {:create_tokens, 1, token}, spell, {:player, p})
          {List.last(s.battlefield).id, s}

        army ->
          {army.id, s}
      end

    s
    |> State.update_permanent(army, fn o ->
      %{o | card: %{o.card | subtypes: Enum.uniq(o.card.subtypes ++ [type])}}
    end)
    |> add_counters(army, :p1p1, n)
  end

  # 701.44a: the creature's controller reveals the top card of their library: a land goes
  # to their hand; otherwise the creature gets a +1/+1 counter and they choose whether the
  # card stays on top or goes to the graveyard. An empty library reveals nothing, which is
  # not a land.
  defp apply_effect(s, {:explore, _}, _spell, {:permanent, id}) do
    p = State.permanent(s, id).controller

    case State.player(s, p).library do
      [] ->
        add_counters(s, id, :p1p1, 1)

      [top | _] ->
        s = State.event(s, {:reveal_top, p, top.card.name})

        if Card.land?(top.card) do
          {land, s} = State.move(s, p, :library, top.id, :hand)

          s
          |> State.update_player(p, &%{&1 | known_top: max(&1.known_top - 1, 0)})
          |> State.event({:to_hand, p, land.card.name})
        else
          s = add_counters(s, id, :p1p1, 1)
          {:choice, {:explore, p, top.id}, s}
        end
    end
  end

  # 701.27a: proliferate, choosing permanents and players that have counters.
  defp apply_effect(s, {:proliferate}, _spell, {:player, p}) do
    if proliferable(s) == [], do: s, else: {:choice, {:proliferate, p, []}}
  end

  # 603.12: a reflexive triggered ability triggers now, and goes on the stack next time a
  # player would receive priority.
  # "When you discard a card this way": only if this spell or ability discarded one; the
  # ability's amount is that card's mana value.
  defp apply_effect(s, {:reflexive, %{on: :discard} = trigger}, spell, nil) do
    discarded =
      s.events
      |> Enum.take_while(
        &(not match?(
            {kind, _, id} when kind in [:resolve, :resolve_ability] and id == spell.id,
            &1
          ))
      )
      |> Enum.find_value(fn
        {:discard, p, name, _id} when p == spell.controller -> name
        _ -> nil
      end)

    if discarded do
      trigger =
        trigger |> Map.delete(:on) |> Map.put(:amount, Card.mana_value(Card.get_any(discarded)))

      apply_effect(s, {:reflexive, trigger}, spell, nil)
    else
      s
    end
  end

  defp apply_effect(s, {:reflexive, trigger}, spell, nil) do
    source = if spell.ability, do: spell.ability.source, else: spell.id
    # Its X is the one that triggered it: "that many" counters, "up to that many" targets.
    x = spell.x || 0

    trigger = %{
      trigger
      | targets:
          Enum.flat_map(trigger.targets, fn
            {:x_times, r} -> List.duplicate(r, x)
            r -> [r]
          end),
        effects: with_x(trigger.effects, x)
    }

    State.event(s, {:reflexive, spell.controller, source, spell.card.name, trigger})
  end

  # Mobilize: tokens put onto the battlefield attacking (506.3: they were never declared
  # as attackers, so "whenever this attacks" doesn't see them), sacrificed at the
  # beginning of the next end step.
  defp apply_effect(s, {:mobilize, n, token}, spell, {:player, p}),
    do: attacking_tokens(s, n, token, spell, p, :end)

  # 506.3: tokens that enter tapped and attacking (only during combat; otherwise just tapped).
  defp apply_effect(s, {:create_attacking_tokens, n, token}, spell, {:player, p}),
    do: attacking_tokens(s, n, token, spell, p, nil)

  # 701.17a: sacrificing it (a delayed triggered ability's "sacrifice it"; evoke, blitz):
  # only its controller can.
  defp apply_effect(s, {:sacrifice, _}, spell, {:permanent, id}) do
    object = State.permanent(s, id)
    s = State.update_permanent(s, id, &%{&1 | sacrifice_at: nil})

    if object.controller == spell.controller,
      do: State.sacrifice(s, spell.controller, object),
      else: s
  end

  # 603.7: a delayed triggered ability, "sacrifice it at end of combat" (decayed).
  defp apply_effect(s, {:sacrifice_at, at}, _spell, {:permanent, id}),
    do: State.update_permanent(s, id, &%{&1 | sacrifice_at: at})

  # "You may cast a creature spell from your graveyard this turn" (601.3e): one spell, this
  # turn (the effect ends at cleanup with the others, 514.2).
  defp apply_effect(s, {:may_cast_from_graveyard, type}, _spell, {:player, p}),
    do: State.add_effect(s, nil, %{graveyard_cast: type, player: p})

  # "Exile the top two cards of your library": face up, so everyone sees them.
  defp apply_effect(s, {:exile_top, n}, _spell, {:player, p}) do
    s
    |> State.player(p)
    |> Map.fetch!(:library)
    |> Enum.take(n)
    |> Enum.reduce(s, fn card, s ->
      {exiled, s} = State.move(s, p, :library, card.id, :exile)

      s
      |> State.update_player(p, &%{&1 | known_top: max(&1.known_top - 1, 0)})
      |> State.event({:exile_top, p, exiled.card.name})
      |> State.event({:exiled_card, p, exiled.id})
    end)
  end

  # "Exile a card at random from your graveyard".
  defp apply_effect(s, {:exile_random}, _spell, {:player, p}) do
    case State.player(s, p).graveyard do
      [] ->
        s

      cards ->
        {k, rng} = :rand.uniform_s(length(cards), s.rng)
        apply_effect(%{s | rng: rng}, {:exile, nil}, nil, {:card, Enum.at(cards, k - 1).id})
    end
  end

  # 601.3e, 305.2: "You may play that card this turn", "until the end of your next turn",
  # "until your next end step", "for as long as it remains exiled": the last `n` cards
  # exiled (`{:exiled_card, owner, id}`), if they're still in exile, by the controller of
  # the effect (whoever owns them, 108.3); with `:any_type`, spending mana of any type
  # (609.4b).
  # A Saga's "during any turn you put a lore counter on ~" (`:lore_turns`): this turn and
  # each later one it gets a lore counter.
  defp apply_effect(s, {:may_play_exiled, n, until, what, pay}, spell, {:player, p}) do
    until =
      case until do
        :this_turn -> s.turn
        :next_turn -> State.next_turn_of(s, p)
        :next_end_step -> {:end_step, State.next_end_step_turn(s, p)}
        :exiled -> :exiled
        :lore_turns -> {:lore, spell.ability.source}
      end

    s.events
    |> Enum.filter(&match?({:exiled_card, _, _}, &1))
    |> Enum.take(n)
    |> Enum.reduce(s, fn {:exiled_card, owner, id}, s ->
      if Enum.any?(State.player(s, owner).exile, &(&1.id == id)),
        do: State.may_play(s, p, id, until, what, pay == :any_type),
        else: s
    end)
  end

  # 702.176a: impending's "remove a time counter from it", if it still has one.
  defp apply_effect(s, {:remove_time_counter}, _spell, {:permanent, id}) do
    case State.permanent(s, id) do
      %{counters: %{time: n}} when n > 0 -> Doppelgang.Activation.remove_counters(s, id, :time, 1)
      _ -> s
    end
  end

  # 701.28a, 712.8: to transform a permanent, turn it over to its other face; it's the same
  # object.
  #
  # 701.28f: an ability of a permanent transforms it only if it hasn't transformed since the
  # ability was put on the stack (a delayed one: since it was created).
  defp apply_effect(s, {:transform}, spell, {:permanent, id}) do
    since = spell.ability && Map.get(spell.ability, :since)

    if since && Enum.member?(Enum.take(s.events, s.event_count - since), {:transform, id}) do
      s
    else
      s =
        s
        |> State.update_permanent(id, &%{&1 | card: other_face(&1.card)})
        |> State.event({:transform, id})

      # "As this creature transforms into ~, ...".
      case State.permanent(s, id).card.as_transforms do
        [] ->
          s

        effects ->
          Enum.reduce(effects, s, &as_transforming(&2, &1, spell, State.permanent(s, id)))
      end
    end
  end

  # "Exile this Saga, then return it to the battlefield transformed under your control"
  # (712.14a: it enters transformed), if it's still there.
  # "... under its owner's control" likewise.
  defp apply_effect(s, {:exile_return_transformed}, spell, nil),
    do: exile_return_transformed(s, spell, fn _ -> spell.controller end)

  defp apply_effect(s, {:exile_return_transformed, :owner}, spell, nil),
    do: exile_return_transformed(s, spell, & &1.owner)

  # 702.167a: craft, returning the card exiled as a cost (the ability's source now) to the
  # battlefield transformed under its owner's control.
  defp apply_effect(s, {:return_transformed}, spell, nil) do
    id = spell.ability.source

    case Enum.find(State.player(s, spell.controller).exile, &(&1.id == id)) do
      nil -> s
      card -> enter_transformed(s, card, card.owner)
    end
  end

  # Dinrova Horror: the permanent's owner (to whose hand it went) discards.
  defp apply_effect(s, {:return_then_discard, i}, spell, {:permanent, id}) do
    owner = State.permanent(s, id).owner
    s = apply_effect(s, {:return_to_hand, i}, spell, {:permanent, id})
    if State.hand(s, owner) == [], do: s, else: {:choice, {:discard, owner, 1}, s}
  end

  # Haunted Fengraf: one of the cards, at random.
  defp apply_effect(s, {:return_random, type}, _spell, {:player, p}) do
    case for(o <- State.player(s, p).graveyard, card_kind?(o.card, type), do: o) do
      [] ->
        s

      cards ->
        {k, rng} = :rand.uniform_s(length(cards), s.rng)
        {object, s} = State.move(%{s | rng: rng}, p, :graveyard, Enum.at(cards, k - 1).id, :hand)
        State.event(s, {:return_from_graveyard, p, object.card.name})
    end
  end

  # Retrofitted Transmogrant: the card itself, from its owner's graveyard (if it's still
  # there), with counters (614.1c).
  defp apply_effect(s, {:return_source_to_battlefield, tapped, counters}, spell, nil) do
    p = spell.controller
    id = spell.ability.source

    if Enum.any?(State.player(s, p).graveyard, &(&1.id == id)) do
      {o, s} = State.move(s, p, :graveyard, id, :battlefield)
      counters = Map.merge(State.entering_counters(s, o), counters, fn _k, a, b -> a + b end)
      counters = Map.reject(counters, fn {_k, n} -> n == 0 end)

      s
      |> State.update_permanent(o.id, &%{&1 | tapped: tapped or &1.tapped, counters: counters})
      |> State.event({:put_onto_battlefield, p, o.card.name, o.id})
    else
      s
    end
  end

  # Squee: the card itself, from its owner's graveyard to their hand (if it's still there).
  defp apply_effect(s, {:return_source_to_hand}, spell, nil) do
    p = spell.controller
    id = spell.ability.source

    if Enum.any?(State.player(s, p).graveyard, &(&1.id == id)) do
      {o, s} = State.move(s, p, :graveyard, id, :hand)
      State.event(s, {:return_from_graveyard, p, o.card.name})
    else
      s
    end
  end

  defp apply_effect(_s, {:tap_or_untap, _}, spell, {:permanent, id}),
    do: {:choice, {:tap_or_untap, spell.controller, id, nil}}

  # 406.2: a player's graveyard exiled, card by card.
  defp apply_effect(s, {:exile_graveyard, _}, _spell, {:player, p}) do
    graveyard = State.player(s, p).graveyard

    s
    |> State.update_player(p, &%{&1 | graveyard: [], exile: graveyard ++ &1.exile})
    |> State.event({:exile_graveyard, p, length(graveyard)})
  end

  # 701.38a: voting, starting with the controller (two players: they, then their
  # opponent).
  defp apply_effect(s, {:vote_return, types}, _spell, {:player, p}) do
    case for(o <- State.player(s, p).graveyard, Enum.any?(types, &(&1 in o.card.types)), do: o.id) do
      [] -> s
      ids -> {:choice, {:vote, [p | Enum.reject(s.order, &(&1 == p))], ids, %{}}}
    end
  end

  # Chain Lightning: the targeted player, or the targeted permanent's controller (as it last
  # existed on the battlefield if it has left, 608.2h), may pay {R}{R}; if they do, they may
  # copy the spell (and choose new targets for the copy, 707.10c).
  defp apply_effect(s, {:chain_copy, i, cost}, spell, nil) do
    p =
      case Enum.at(spell.targets, i) do
        {:player, p} -> p
        {:permanent, id} -> chain_player(s, id)
        _ -> nil
      end

    copy = {:may, p, [{:copy_for, spell.id, p}], [], []}
    choice = {:may, p, [{:pay_mana, cost}], [{:choice, copy}], []}
    if p != nil and possible?(s, spell, p, choice), do: {:choice, choice}, else: s
  end

  # A choice made by someone other than the controller, once it comes up.
  defp apply_effect(_s, {:choice, choice}, _spell, nil), do: {:choice, choice}

  defp apply_effect(s, {:copy_for, id, p}, spell, nil),
    do: apply_effect(s, {:copy_spell, id, 1}, %{spell | controller: p}, nil)

  defp apply_effect(s, {:graveyard_take, types}, _spell, {:player, p}) do
    case for(
           o <- State.player(s, p).graveyard,
           Enum.any?(types, &card_kind?(o.card, &1)),
           do: o.id
         ) do
      [] -> State.event(s, {:took, p, 0})
      ids -> {:choice, {:graveyard_take, p, ids, {{0, 1}, :hand}}}
    end
  end

  defp apply_effect(_s, {:choose_kind, kinds, then}, _spell, {:player, p}),
    do: {:choice, {:choose_kind, p, kinds, then}}

  # Revealed, so known to all; those of the chosen kind into the hand, the rest into the
  # graveyard.
  defp apply_effect(s, {:reveal_take_all, n, kind}, _spell, {:player, p}) do
    top = s |> State.player(p) |> Map.fetch!(:library) |> Enum.take(n)

    Enum.reduce(top, s, fn card, s ->
      to = if card_kind?(card.card, kind), do: :hand, else: :graveyard
      {moved, s} = State.move(s, p, :library, card.id, to)

      s
      |> State.update_player(p, &%{&1 | known_top: max(&1.known_top - 1, 0)})
      |> State.event({:reveal, p, moved.card.name, to})
    end)
  end

  # Revealed until one of the kind: it goes into the hand, the rest to the bottom in a
  # random order. With none, every card is revealed and they all go to the bottom.
  defp apply_effect(s, {:reveal_until, kind}, _spell, {:player, p}) do
    library = State.player(s, p).library
    {misses, found} = Enum.split_while(library, &(not card_kind?(&1.card, kind)))

    s =
      case found do
        [card | _] ->
          {moved, s} = State.move(s, p, :library, card.id, :hand)
          State.event(s, {:reveal, p, moved.card.name, :hand})

        [] ->
          s
      end

    {keyed, rng} =
      Enum.map_reduce(misses, s.rng, fn o, rng ->
        {key, rng} = :rand.uniform_s(rng)
        {{key, o}, rng}
      end)

    bottom = keyed |> Enum.sort_by(&elem(&1, 0)) |> Enum.map(&elem(&1, 1))
    ids = MapSet.new(misses, & &1.id)

    %{s | rng: rng}
    |> State.update_player(p, fn player ->
      %{player | library: Enum.reject(player.library, &(&1.id in ids)) ++ bottom, known_top: 0}
    end)
    |> State.event({:reveal_until, p, length(misses)})
  end

  # Coiling Oracle: the top card, revealed; a land onto the battlefield, else into the hand.
  defp apply_effect(s, {:reveal_top_land}, _spell, {:player, p}) do
    case State.player(s, p).library do
      [] ->
        s

      [top | _] ->
        to = if Card.land?(top.card), do: :battlefield, else: :hand
        {moved, s} = State.move(s, p, :library, top.id, to)
        s = State.update_player(s, p, &%{&1 | known_top: max(&1.known_top - 1, 0)})

        if to == :battlefield,
          do: State.event(s, {:put_onto_battlefield, p, moved.card.name, moved.id}),
          else: State.event(s, {:reveal, p, moved.card.name, :hand})
    end
  end

  defp apply_effect(s, {:put_from_hand, type}, _spell, {:player, p}) do
    if Enum.any?(State.hand(s, p), &(type in &1.card.types)),
      do: {:choice, {:put_from_hand, p, type, nil}},
      else: s
  end

  defp apply_effect(s, {:put_back, n}, _spell, {:player, p}) do
    if State.hand(s, p) == [], do: s, else: {:choice, {:put_back, p, n, nil}}
  end

  # 702.110a: exploit, "you may sacrifice a creature".
  defp apply_effect(s, {:exploit}, spell, {:player, p}) do
    if State.creatures(s, p) == [],
      do: s,
      else: {:choice, {:exploit, p, spell.ability.source, spell.card.name}}
  end

  # 701.8b: an indestructible permanent can't be destroyed (`State.destroy/2`).
  defp apply_effect(s, {:destroy, _}, _spell, {:permanent, id}) do
    s = State.destroy(s, State.permanent(s, id))
    if State.permanent(s, id), do: s, else: State.event(s, {:destroyed, id})
  end

  # An ability of a permanent that exiles a card: the card is linked to it (607.2a), for
  # "return the exiled card".
  defp apply_effect(s, {:exile, _}, spell, {:permanent, id}) do
    object = State.permanent(s, id)
    {exiled, s} = State.leave_battlefield(s, object, :exile)

    case spell.ability do
      %{source: ^id} -> s
      %{source: source} -> State.link_exile(s, source, object.owner, exiled.id, false)
      nil -> s
    end
  end

  defp apply_effect(s, {:return_to_hand, _}, _spell, {:permanent, id}),
    do: s |> State.leave_battlefield(State.permanent(s, id), :hand) |> elem(1)

  defp apply_effect(s, {:return_to_hand, _}, _spell, {:card, id}) do
    p = graveyard_owner(s, id)
    {card, s} = State.move(s, p, :graveyard, id, :hand)
    State.event(s, {:return_from_graveyard, p, card.card.name})
  end

  # Its owner knows the card on top now.
  defp apply_effect(s, {:put_on_library, _}, _spell, {:card, id}) do
    p = graveyard_owner(s, id)
    {card, s} = State.move(s, p, :graveyard, id, :library)

    s
    |> State.update_player(p, &%{&1 | known_top: &1.known_top + 1})
    |> State.event({:put_on_library, p, card.card.name})
  end

  defp apply_effect(s, {:exile, _}, _spell, {:card, id}) do
    p = graveyard_owner(s, id)
    {card, s} = State.move(s, p, :graveyard, id, :exile)

    s
    |> State.event({:exile_from_graveyard, p, card.card.name})
    |> State.event({:exiled_card, p, card.id})
  end

  defp apply_effect(s, {:exile, i}, spell, {:card, _owner, id}),
    do: apply_effect(s, {:exile, i}, spell, {:card, id})

  # 702.91a (battle cry): each other attacking creature gets +power/+toughness.
  defp apply_effect(s, {:pump_attackers, power, toughness, :others}, spell, nil) do
    source = spell.ability && spell.ability.source

    for id <- s.attackers, id != source, State.permanent(s, id) != nil, reduce: s do
      s -> State.add_effect(s, id, %{power: power, toughness: toughness})
    end
  end

  # 702.39a: provoke, "untap and block it if able" (509.1c, `Doppelgang.Combat`), this
  # combat: the effect ends with it (`Doppelgang.Turn`).
  defp apply_effect(s, {:provoke, _}, spell, {:permanent, id}) do
    s
    |> State.update_permanent(id, &Turn.untap_permanent/1)
    |> State.add_effect(id, %{must_block: spell.ability.source})
    |> State.event({:untap, id})
  end

  # 119.4: paying life is losing that much.
  defp apply_effect(s, {:pay_life, n}, _spell, {:player, p}) do
    s |> State.update_player(p, &%{&1 | life: &1.life - n}) |> State.event({:pay_life, p, n})
  end

  # "Put those counters on target creature": the counters the source had as it last
  # existed (603.10a).
  defp apply_effect(s, {:move_counters, _}, spell, {:permanent, id}) do
    source = spell.ability.source

    case s.last_known do
      %{^source => %{object: %{counters: counters}}} ->
        Enum.reduce(counters, s, fn {kind, n}, s -> add_counters(s, id, kind, n) end)

      _ ->
        s
    end
  end

  # 603.7c: a delayed triggered ability a resolving spell creates, for the rest of the turn
  # ("whenever a nontoken creature you control dies this turn", `Doppelgang.Triggers`).
  # Its source is the resolving spell, or the permanent whose ability created it.
  #
  # 603.7b: one with no stated duration ("at the beginning of the next upkeep") triggers
  # only the next time its event happens, then is gone, whenever that is (`once: true,
  # until: :triggered`); "when you next ... this turn" only once, this turn (603.7c).
  defp apply_effect(s, {:delayed, trigger}, spell, {:player, p}),
    do:
      delayed(
        s,
        [trigger],
        p,
        (spell.ability && spell.ability.source) || spell.id,
        spell.card.name
      )

  # Earthbend N (a keyword action), "target land you control becomes a 0/0 creature with haste that's
  # still a land. Put N +1/+1 counters on it. When it dies or is exiled, return it to the
  # battlefield tapped." For as long as it's on the battlefield (611.2: no duration), and
  # the delayed triggered ability once (603.7b), for the first of the two events.
  defp apply_effect(s, {:earthbend, n, _}, spell, {:permanent, id}) do
    land = State.permanent(s, id)
    return = [{:return_card, :subject_card, %{tapped: true, counters: %{}}}]

    whens =
      for event <- [:dies, :exiled],
          do: %{
            when: {event, :self, %{}},
            targets: [],
            effects: return,
            once: true,
            until: :triggered
          }

    s
    |> State.add_effect(id, %{
      add_types: [:creature],
      base: {0, 0},
      keywords: [:haste],
      until: :indefinite
    })
    |> add_counters(id, :p1p1, n)
    |> delayed(whens, spell.controller, id, land.card.name)
    |> State.event({:become, spell.card.name, id})
  end

  # 701.46a: adapt N, if it has no +1/+1 counters.
  defp apply_effect(s, {:adapt, n}, spell, {:permanent, id}) do
    if Map.get(State.permanent(s, id).counters, :p1p1, 0) > 0,
      do: s,
      else: apply_effect(s, {:put_counters, :p1p1, n, :source}, spell, {:permanent, id})
  end

  # Exiled now, and back at the beginning of the next end step (603.7) under its owner's
  # control, as a new object (400.7); a token ceases to exist in exile (704.5d).
  defp apply_effect(s, {:blink_at_end, _}, spell, {:permanent, id}) do
    object = State.permanent(s, id)
    {exiled, s} = State.leave_battlefield(s, object, :exile)

    State.update_player(s, exiled.owner, fn player ->
      exile =
        for o <- player.exile,
            do: if(o.id == exiled.id, do: %{o | return_at: {:end, spell.controller}}, else: o)

      %{player | exile: exile}
    end)
  end

  # The delayed ability's card, if it's still in exile (400.7).
  defp apply_effect(s, {:return_from_exile, id}, _spell, nil) do
    case Enum.find(s.order, fn p -> Enum.any?(State.player(s, p).exile, &(&1.id == id)) end) do
      nil ->
        s

      owner ->
        {back, s} = State.move(s, owner, :exile, id, :battlefield)

        s
        |> State.update_permanent(back.id, &%{&1 | counters: State.entering_counters(s, back)})
        |> State.event({:put_onto_battlefield, owner, back.card.name, back.id})
    end
  end

  # Exiled, then back as a new object (400.7) under its owner's control (or, flickered,
  # under the control of the spell's controller): it enters again.
  defp apply_effect(s, {kind, _}, spell, {:permanent, id}) when kind in [:blink, :flicker] do
    object = State.permanent(s, id)
    {exiled, s} = State.leave_battlefield(s, object, :exile)
    {back, s} = State.move(s, object.owner, :exile, exiled.id, :battlefield)

    {back, s} =
      if kind == :flicker and spell.controller != object.owner do
        s = State.update_permanent(s, back.id, &%{&1 | controller: spell.controller})
        {%{back | controller: spell.controller}, s}
      else
        {back, s}
      end

    s = State.update_permanent(s, back.id, &%{&1 | counters: State.entering_counters(s, back)})
    State.event(s, {:put_onto_battlefield, object.owner, back.card.name, back.id})
  end

  # 701.3a: attaching an Equipment (its source) to the target. 701.3b: it can't be attached
  # to something it couldn't be, and if it's already attached there, nothing happens.
  defp apply_effect(s, {:attach, _}, spell, {:permanent, id}) do
    source = State.permanent(s, spell.ability.source)

    if source == nil or source.attached_to == id,
      do: s,
      else:
        s
        |> State.update_permanent(source.id, &%{&1 | attached_to: id})
        |> State.event({:attach, source.id, id})
  end

  # "If an ability of an artifact, creature, or planeswalker is countered this way, that
  # permanent ...": the source of the ability this spell or ability countered, if it's on
  # the battlefield and fits.
  defp apply_effect(s, {:countered_source, requirement, actions}, spell, nil) do
    countered =
      s.events
      |> Enum.take_while(
        &(not match?({k, _, id} when k in [:resolve, :resolve_ability] and id == spell.id, &1))
      )
      |> Enum.find_value(fn
        {:countered_ability, _, source} -> source
        _ -> nil
      end)

    o = countered && State.permanent(s, countered)

    if o != nil and Target.matches?(s, o, requirement, spell.controller, nil) do
      for action <- actions, reduce: s do
        s -> apply_effect(s, action, spell, {:permanent, o.id})
      end
    else
      s
    end
  end

  defp apply_effect(s, {:emblem, triggers}, spell, {:player, p}) do
    source = (spell.ability && spell.ability.source) || spell.id
    emblem(s, p, %{id: source, card: spell.card}, triggers)
  end

  defp apply_effect(s, {:phase_out, _}, _spell, {:permanent, id}), do: State.phase_out(s, id)

  # 613.1f: it loses all abilities, until end of turn or for as long as the source remains
  # on the battlefield (611.2b: not at all if it has already left).
  defp apply_effect(s, {:lose_abilities, duration, _}, spell, {:permanent, id}) do
    source = spell.ability && spell.ability.source

    case duration do
      :end_of_turn ->
        State.add_effect(s, id, %{loses_abilities: true})

      :source_leaves ->
        if State.permanent(s, source),
          do: State.add_effect(s, id, %{loses_abilities: true, until: {:leaves, source}}),
          else: s
    end
  end

  # "Put ~'s counters on that creature": those on the source, or on it as it last existed
  # (608.2h).
  defp apply_effect(s, {:put_source_counters, _}, spell, {:permanent, id}) do
    source = spell.ability.source

    counters =
      case {State.permanent(s, source), s.last_known} do
        {%{} = o, _} -> o.counters
        {nil, %{^source => %{object: o}}} -> o.counters
        {nil, _} -> %{}
      end

    for {kind, n} <- counters, n > 0, reduce: s do
      s -> add_counters(s, id, kind, n)
    end
  end

  # 701.3a: attaching the chosen Equipment to the target (`{:each_chosen, ...}`), if it's
  # still a legal one; 301.5c: only to a creature.
  defp apply_effect(s, {:attach_to, i}, spell, {:permanent, equipment}) do
    case Enum.at(spell.targets, i) do
      {:permanent, id} = target ->
        o = State.permanent(s, id)

        if o != nil and legal_target?(s, spell, i, target) and Characteristics.creature?(s, o) and
             State.permanent(s, equipment).attached_to != id,
           do:
             s
             |> State.update_permanent(equipment, &%{&1 | attached_to: id})
             |> State.event({:attach, equipment, id}),
           else: s

      _ ->
        s
    end
  end

  # "Create a token, then attach this Equipment to it": the token this ability just made.
  defp apply_effect(s, {:attach_to_token}, _spell, {:permanent, source}) do
    case Enum.find(s.events, &match?({:create_token, _, _, _}, &1)) do
      {:create_token, _, _, id} ->
        if State.permanent(s, id),
          do:
            s
            |> State.update_permanent(source, &%{&1 | attached_to: id})
            |> State.event({:attach, source, id}),
          else: s

      nil ->
        s
    end
  end

  # 701.26b: to untap a permanent, return it to upright.
  defp apply_effect(s, {:untap, _}, _spell, {:permanent, id}),
    do: s |> State.update_permanent(id, &Turn.untap_permanent/1) |> State.event({:untap, id})

  # 610.3: exiled until the source leaves; 610.3c: if it has already left, nothing happens.
  defp apply_effect(s, {:exile_until, _}, spell, {:permanent, id}) do
    source = spell.ability && spell.ability.source

    if source && State.permanent(s, source) do
      object = State.permanent(s, id)
      {exiled, s} = State.leave_battlefield(s, object, :exile)
      State.link_exile(s, source, object.owner, exiled.id, true)
    else
      s
    end
  end

  defp apply_effect(s, {:return_exiled}, spell, nil),
    do: State.return_exiled(s, spell.ability.source, false)

  # 701.13a: mill, the top cards into the graveyard.
  # The cards milled are logged (`{:milled, player, ids}`) for "from among them".
  defp apply_effect(s, {:mill, n, _}, _spell, {:player, p}) do
    library = State.player(s, p).library

    {ids, s} =
      Enum.map_reduce(Enum.take(library, n), s, fn card, s ->
        {moved, s} = State.move(s, p, :library, card.id, :graveyard)
        {moved.id, State.event(s, {:mill, p, moved.card.name})}
      end)

    State.event(s, {:milled, p, ids})
  end

  # "Then put a creature card from among them onto the battlefield": from the cards just
  # milled that are still in the graveyard, as many as `count` allows.
  # "Look at the top five cards of your library": what's done with them follows.
  defp apply_effect(s, {:look_top, n}, _spell, {:player, p}) do
    ids = s |> State.player(p) |> Map.fetch!(:library) |> Enum.take(n) |> Enum.map(& &1.id)
    State.event(s, {:looked_at, p, ids})
  end

  # "Put the rest on the bottom of your library in a random order": the cards looked at
  # still there.
  defp apply_effect(s, {:put_rest, to}, _spell, {:player, p}) do
    ids = for o <- them(s, p), do: o.id

    case to do
      :bottom_random ->
        {ids, rng} = shuffled(ids, s.rng)
        to_bottom(%{s | rng: rng}, p, ids)

      to ->
        Enum.reduce(ids, s, fn id, s ->
          {_o, s} = State.move(s, p, :library, id, to)
          State.update_player(s, p, &%{&1 | known_top: max(&1.known_top - 1, 0)})
        end)
    end
  end

  # "Put a land card from a graveyard onto the battlefield tapped under your control": any
  # that fits, chosen as it resolves (608.2c).
  defp apply_effect(s, {:put_chosen, requirement, count, to}, _spell, {:player, p}) do
    case chosen_cards(s, p, requirement) do
      [] -> State.event(s, {:took, p, 0})
      ids -> {:choice, {:graveyard_take, p, ids, {count, to}}}
    end
  end

  defp apply_effect(s, {:put_from_among, kinds, count, to}, _spell, {:player, p}) do
    case from_among(s, p, kinds) do
      [] -> State.event(s, {:took, p, 0})
      ids -> {:choice, {:graveyard_take, p, ids, {count, to}}}
    end
  end

  defp apply_effect(s, {:add_mana, mana}, spell, {:player, p}) do
    s
    |> State.update_player(p, &%{&1 | mana: Mana.add(&1.mana, mana)})
    |> State.event({:add_mana, p, spell.card.name, mana})
  end

  # Untapping is never worse for its controller: its own tapped lands, as many as it may.
  # Peregrine Drake: "untap up to five lands". Untapping one of your own lands is never
  # worse than leaving it (nor an opponent's better), so: all of yours, if that's no more
  # than five; else the player chooses which five.
  defp apply_effect(s, {:untap_lands, n}, _spell, {:player, p}) do
    lands = for o <- s.battlefield, o.controller == p, o.tapped, Card.land?(o.card), do: o.id

    if length(lands) <= n,
      do: untap_lands(s, lands),
      else: {:choice, {:untap_lands, p, lands, n}}
  end

  defp apply_effect(s, {:remove_counters, kind, n, _}, _spell, {:permanent, id}) do
    n = min(n, Map.get(State.permanent(s, id).counters, kind, 0))
    if n > 0, do: Doppelgang.Activation.remove_counters(s, id, kind, n), else: s
  end

  # 702.21a: ward counters the spell or ability unless its controller pays.
  defp apply_effect(s, {:ward, cost, id}, spell, nil) do
    case Enum.find(s.stack, &(&1.id == id)) do
      nil -> s
      target -> apply_effect(s, {:counter_unless_pays, cost, nil}, spell, {:spell, target.id})
    end
  end

  defp apply_effect(s, {:skip_untap, _}, _spell, {:permanent, id}),
    do: State.update_permanent(s, id, &%{&1 | skip_untap: true})

  # 724.1, 724.3: a player who becomes the monarch takes it from whoever was.
  defp apply_effect(s, {:become_monarch}, _spell, {:player, p}),
    do: %{s | monarch: p} |> State.event({:monarch, p})

  # 701.26a: to tap a permanent, turn it sideways.
  defp apply_effect(s, {:tap, _}, _spell, {:permanent, id}),
    do: s |> State.tap(id) |> State.event({:tap, id})

  defp apply_effect(s, {:gain_life_equal_to_power, _}, _spell, {:permanent, id}) do
    object = State.permanent(s, id)
    n = max(Characteristics.power(s, object), 0)

    s
    |> State.update_player(object.controller, &%{&1 | life: &1.life + n})
    |> State.event({:gain_life, object.controller, n})
  end

  # "Destroy all creatures", "untap all lands you control", "put a +1/+1 counter on each
  # other creature you control", "creatures you control get +1/+1 and gain trample until
  # end of turn", "~ deals 2 damage to each creature and each player": `actions` (effects
  # on one object, their target `:each`) on every object that fits the requirement. Which
  # objects is worked out once, as it resolves (608.2c, 611.2c: not those that come
  # later); damage is dealt to all of them at once (120.3), the rest done to each in turn
  # within the one instruction (608.2c; 101.4 for choices, which these don't need).
  defp apply_effect(s, {:each, requirement, actions}, spell, nil) do
    objects = each_object(s, with_targets(requirement, spell), spell)

    case actions do
      [{:damage, n, :each}] ->
        Damage.deal_all(s, for(o <- objects, do: {spell, o, n}), :damage)

      _ ->
        for object <- objects, action <- actions, reduce: s do
          s ->
            case object do
              {:permanent, id} ->
                if State.permanent(s, id), do: apply_effect(s, action, spell, object), else: s

              {:player, _} ->
                apply_effect(s, action, spell, object)
            end
        end
    end
  end

  # "Tap X untapped Myr you control", "sacrifice any number of other creatures": the
  # controller chooses which as it resolves (608.2c), then they're acted on.
  defp apply_effect(s, {:each_chosen, count, requirement, actions}, spell, nil) do
    if choosable(s, spell, spell.controller, requirement) == [],
      do: State.update_spell(s, spell.id, &%{&1 | x: 0}),
      else: {:choice, {:choose_each, spell.controller, count, requirement, [], actions}}
  end

  # 111.1: tokens are created on the battlefield under the spell controller's control.
  defp apply_effect(s, {:create_tokens, n, name}, spell, {:player, p}),
    do: create_tokens(s, p, n, name, false, spell)

  defp apply_effect(s, {:create_tokens, n, name, _who}, spell, {:player, p}),
    do: create_tokens(s, p, n, name, false, spell)

  # "Create X tapped tokens": they enter the battlefield tapped.
  defp apply_effect(s, {:create_tapped_tokens, n, name}, spell, {:player, p}),
    do: create_tokens(s, p, n, name, true, spell)

  defp apply_effect(s, {:get_energy, n, _}, _spell, {:player, p}) do
    s |> State.update_player(p, &%{&1 | energy: &1.energy + n}) |> State.event({:energy, p, n})
  end

  defp apply_effect(_s, {:pay_any_energy, effect}, spell, nil),
    do: {:choice, {:pay_any_energy, spell.controller, effect}}

  # A card returned from its owner's graveyard to the battlefield, under the control of the
  # effect's controller (it's their graveyard). It enters with its counters (614.1c; X is
  # 0, 107.3).
  # From whichever graveyard it's in, under the control of the spell's or ability's
  # controller.
  defp apply_effect(s, {:return_to_battlefield, _}, spell, {:card, id}) do
    p = spell.controller

    owner =
      Enum.find(s.order, fn q -> Enum.any?(State.player(s, q).graveyard, &(&1.id == id)) end)

    {o, s} = State.move(s, owner, :graveyard, id, :battlefield)
    o = %{o | controller: p}

    s
    |> State.update_permanent(
      o.id,
      &%{&1 | controller: p, counters: State.entering_counters(s, o)}
    )
    |> State.event({:put_onto_battlefield, p, o.card.name, o.id})
  end

  # "Return all land cards from your graveyard to the battlefield tapped": at once.
  defp apply_effect(s, {:return_all, type, tapped}, _spell, {:player, p}) do
    cards = for o <- State.player(s, p).graveyard, type in o.card.types, do: o.id

    Enum.reduce(cards, s, fn id, s ->
      {o, s} = State.move(s, p, :graveyard, id, :battlefield)

      s
      |> State.update_permanent(o.id, &%{&1 | tapped: tapped or &1.tapped})
      |> State.update_permanent(o.id, &%{&1 | counters: State.entering_counters(s, o)})
      |> State.event({:put_onto_battlefield, p, o.card.name, o.id})
    end)
  end

  # 702.49a: ninjutsu puts the card onto the battlefield from its owner's hand, tapped and
  # attacking, if it's still there.
  defp apply_effect(s, {:ninjutsu}, spell, nil) do
    p = spell.controller
    id = spell.ability.source

    if Enum.any?(State.hand(s, p), &(&1.id == id)) do
      {o, s} = State.move(s, p, :hand, id, :battlefield)

      s
      |> enter_attacking(o.id)
      |> State.event({:put_onto_battlefield, p, o.card.name, o.id})
    else
      s
    end
  end

  # 702.30a: echo is paid once: whether or not it is, it isn't due again.
  defp apply_effect(s, {:echo, cost}, spell, {:permanent, id}) do
    s = State.update_permanent(s, id, &%{&1 | echo: false})
    p = spell.controller

    if Mana.affordable?(s, p, cost),
      do: {:choice, {:pay_or, :pay_unless, p, cost, [], [{:sacrifice, :source}]}, s},
      else: State.sacrifice(s, p, State.permanent(s, id))
  end

  # 702.88a: "you may cast this card from exile without paying its mana cost", if it's
  # still there; whether or not they do, it isn't rebound again.
  defp apply_effect(s, {:rebound}, spell, nil) do
    p = spell.controller
    id = spell.ability.source

    case Enum.find(State.player(s, p).exile, &(&1.id == id)) do
      %{may_cast: {:rebound, _}} ->
        s = State.may_cast(s, p, id, nil)
        {:choice, {:may, p, [{:cast_card, {:card, id}, :free}], [], []}, s}

      _ ->
        s
    end
  end

  # Casting a card while an effect resolves (608.2g), if it can be cast: a target card, the
  # card just exiled, or a given one; `:free` without paying its mana cost, `:any_type`
  # spending mana as though it were mana of any type (609.4b), else `:mana_cost`. The
  # effect leaves the stack first (casting it is its last instruction), then the card is
  # cast, whoever owns it (108.3); the caster then gets priority.
  defp apply_effect(s, {:cast_card, which, pay}, spell, target) do
    case castable_card(s, spell, which, pay, target) do
      nil ->
        s

      card ->
        # Its caster activates mana abilities as they pay (601.2g), as a player with priority
        # would.
        s = %{
          s
          | stack: Enum.reject(s.stack, &(&1.id == spell.id)),
            pending: nil,
            priority: spell.controller
        }

        s =
          if pay == :any_type, do: State.update_card(s, card.id, &%{&1 | any_type: true}), else: s

        Casting.cast_by_effect(s, spell.controller, card.id, cast_method(pay))
    end
  end

  # 701.57a: discover N: exile cards from the top of the library until a nonland card with
  # mana value N or less; cast it without paying its mana cost or put it into the hand; the
  # rest go on the bottom in a random order.
  defp apply_effect(s, {:discover, n}, _spell, {:player, p}) do
    {found, exiled, s} = discover_exile(s, p, n, [])
    {exiled, rng} = shuffled(exiled, s.rng)

    s =
      Enum.reduce(exiled, %{s | rng: rng}, fn id, s ->
        s |> State.move(p, :exile, id, :library, :bottom) |> elem(1)
      end)
      |> State.event({:discover, p, n})

    case found do
      nil ->
        s

      id ->
        card = Enum.find(State.player(s, p).exile, &(&1.id == id))

        if Casting.castable?(s, p, card, :without_paying),
          do: {:choice, {:may, p, [{:cast_discovered, id}], [], [{:discovered_to_hand, id}]}, s},
          else: s |> State.move(p, :exile, id, :hand) |> elem(1)
    end
  end

  # 500.8: another end step after this one.
  defp apply_effect(s, {:extra_end_step}, _spell, nil),
    do: %{s | extra_end_steps: s.extra_end_steps + 1}

  # As with rebound, the ability leaves the stack first, then the card is cast (608.2g).
  defp apply_effect(s, {:cast_discovered, id}, spell, {:player, p}) do
    s = %{s | stack: Enum.reject(s.stack, &(&1.id == spell.id)), pending: nil}
    Casting.cast_by_effect(s, p, id, :without_paying)
  end

  defp apply_effect(s, {:discovered_to_hand, id}, _spell, {:player, p}),
    do: s |> State.move(p, :exile, id, :hand) |> elem(1)

  # 702.185a: a warped permanent is exiled at the beginning of the next end step; 702.185c:
  # its owner may cast the card from exile after this turn.
  defp apply_effect(s, {:warp_exile, _}, _spell, {:permanent, id}) do
    {exiled, s} = State.leave_battlefield(s, State.permanent(s, id), :exile)
    State.may_cast(s, exiled.owner, exiled.id, {:from_exile, s.turn})
  end

  # 707.10: a copy of the spell on the stack, controlled by the ability's controller, with
  # the same targets, modes and choices made casting it, which they may change (707.10c).
  # If the spell has already left the stack, nothing is copied (its last known information
  # isn't kept).
  defp apply_effect(s, {:copy_spell, _id, 0}, _spell, nil), do: s

  defp apply_effect(s, {:copy_spell, id, n}, spell, nil) do
    case Enum.find(s.stack, &(&1.id == id)) do
      nil ->
        s

      original ->
        p = spell.controller
        copy = %{original | id: s.next_id, copy: true, controller: p, cast_from: nil}
        s = %{s | stack: [copy | s.stack], next_id: s.next_id + 1}
        s = State.event(s, {:copy, p, copy.card.name, copy.id})
        left = [{:copy_spell, id, n - 1}]

        case for({t, i} <- Enum.with_index(copy.targets), t != nil, do: i) do
          [] -> apply_effect(s, {:copy_spell, id, n - 1}, spell, nil)
          indices -> {:choice, {:retarget, p, copy.id, indices, left}, s}
        end
    end
  end

  # 701.22b, 701.25b: with fewer cards in the library, the player looks at all of them.
  defp apply_effect(s, {kind, n, _}, _spell, {:player, p}) when kind in [:scry, :surveil] do
    case min(n, length(State.player(s, p).library)) do
      0 -> s
      n -> {:choice, {kind, p, n}}
    end
  end

  defp apply_effect(s, {:return_chosen, requirement}, _spell, {:player, p}) do
    if returnable(s, p, requirement) == [],
      do: s,
      else: {:choice, {:return_chosen, p, requirement}}
  end

  # With no such land in the library there's nothing to find, but it's still shuffled.
  defp apply_effect(s, {kind, filter, to}, _spell, {:player, p})
       when kind in [:search_land, :search_card] do
    if searchable(s, p, filter) == [],
      do: State.shuffle_library(s, p),
      else: {:choice, {:search, p, filter, to}}
  end

  # With nothing of the kind in their hand there's nothing to choose.
  defp apply_effect(s, {:choose_from_hand, _, kind, action}, spell, {:player, p}) do
    if choosable(State.hand(s, p), kind) == [],
      do: s,
      else: {:choice, {:choose_from_hand, spell.controller, p, kind, action}}
  end

  defp card_kind?(card, :permanent),
    do:
      Enum.any?(
        card.types,
        &(&1 in [:artifact, :creature, :enchantment, :land, :planeswalker, :battle])
      )

  defp card_kind?(card, :nonland), do: not Card.land?(card)
  defp card_kind?(card, {:subtype, subtype}), do: subtype in card.subtypes
  # "a non-Avatar creature card".
  defp card_kind?(card, {type, {:not_subtype, subtype}}),
    do: type in card.types and subtype not in card.subtypes

  # "A creature card with mana value 4 or less".
  defp card_kind?(card, {type, limits}) when is_list(limits),
    do: card_kind?(card, type) and Enum.all?(limits, &Doppelgang.Target.card_holds?(card, &1))

  defp card_kind?(card, type), do: type in card.types

  defp other_face(%Card{back: back}) when back != nil, do: Card.get(back)
  defp other_face(card), do: Card.whole(card)

  defp exile_return_transformed(s, spell, whose) do
    case State.permanent(s, spell.ability.source) do
      nil ->
        s

      o ->
        {exiled, s} = State.leave_battlefield(s, o, :exile)
        enter_transformed(s, exiled, whose.(o))
    end
  end

  defp enter_transformed(s, card, p) do
    {o, s} = State.move(s, card.owner, :exile, card.id, :battlefield)
    back = other_face(o.card)
    counters = State.entering_counters(s, %{o | card: back, controller: p, x: nil})

    s
    |> State.update_permanent(
      o.id,
      &%{&1 | card: back, controller: p, counters: counters, prepared: false}
    )
    |> State.event({:put_onto_battlefield, p, back.name, o.id})
  end

  defp discover_exile(s, p, n, exiled) do
    case State.player(s, p).library do
      [] ->
        {nil, Enum.reverse(exiled), s}

      [top | _] ->
        {o, s} = State.move(s, p, :library, top.id, :exile)

        if not Card.land?(o.card) and Card.mana_value(o.card) <= n,
          do: {o.id, Enum.reverse(exiled), s},
          else: discover_exile(s, p, n, [o.id | exiled])
    end
  end

  # The card (`{owner, id}`) the ability's source exiled (607.2a), if any.
  defp exiled(s, spell) do
    source = spell.ability && spell.ability.source

    case s.exiled_by do
      %{^source => %{cards: [card | _]}} -> card
      _ -> nil
    end
  end

  defp create_tokens(s, p, n, name, tapped, spell) do
    # "An X/X ... token": its power and toughness worked out as it's created.
    card = Card.token(name)

    card =
      if is_integer(card.power) or spell == nil,
        do: card,
        else: %{
          card
          | power: amounts(s, spell, card.power),
            toughness: amounts(s, spell, card.toughness)
        }

    Enum.reduce(1..n//1, s, fn _, s ->
      token = %Object{
        id: s.next_id,
        card: card,
        owner: p,
        controller: p,
        token: true,
        tapped: tapped,
        summoning_sick: true,
        entered: s.turn
      }

      token = %{token | counters: State.entering_counters(s, token)}

      %{State.put_battlefield(s, s.battlefield ++ [token]) | next_id: s.next_id + 1}
      |> State.event({:create_token, p, name, token.id})
    end)
  end

  defp keepable(s, p, type, kept) do
    for o <- s.battlefield,
        o.controller == p,
        not Card.land?(o.card),
        type in Characteristics.types(s, o),
        o.id not in kept,
        do: o
  end

  # The next player with a permanent of the next type chooses one to keep; once all have,
  # the nonland permanents not kept are sacrificed at once.
  defp next_keep(s, [], kept) do
    for(o <- s.battlefield, not Card.land?(o.card), o.id not in kept, do: o)
    |> Enum.reduce(s, fn o, s -> State.sacrifice(s, o.controller, o) end)
  end

  defp next_keep(s, [{p, type} | queue] = all, kept) do
    case keepable(s, p, type, kept) do
      [] -> next_keep(s, queue, kept)
      _ -> {:choice, {:keep_one, all, kept}}
    end
  end

  # The next player with something left to sacrifice chooses; once nobody has, everything
  # chosen is sacrificed at once (one moment: they see each other die, 603.10a).
  defp next_sacrifice(s, [], _kind, chosen) do
    Enum.reduce(chosen, s, fn {p, id}, s -> State.sacrifice(s, p, State.permanent(s, id)) end)
  end

  defp next_sacrifice(s, [{p, _} | queue] = all, kind, chosen) do
    if Enum.any?(sacrificeable(s, p, kind), &(not List.keymember?(chosen, &1.id, 1))),
      do: {:choice, {:sacrifice_each, all, kind, chosen}},
      else: next_sacrifice(s, queue, kind, chosen)
  end

  defp untap_lands(s, ids),
    do:
      Enum.reduce(ids, s, fn id, s -> State.update_permanent(s, id, &Turn.untap_permanent/1) end)

  # Each set of `n` of these lands that differs by name (lands of a name are alike).
  defp land_choices(s, lands, n) do
    names = Map.new(lands, &{&1, State.permanent(s, &1).card.name})

    lands
    |> choose(n)
    |> Enum.uniq_by(fn ids -> ids |> Enum.map(&names[&1]) |> Enum.sort() end)
  end

  defp choose(_, 0), do: [[]]
  defp choose([], _), do: []
  defp choose([h | t], k), do: for(c <- choose(t, k - 1), do: [h | c]) ++ choose(t, k)

  # The cards `ids` of `p`'s library moved to its bottom, the first in `order` highest.
  defp to_bottom(s, _p, []), do: s

  defp to_bottom(s, p, order) do
    State.update_player(s, p, fn player ->
      {back, library} = Enum.split_with(player.library, &(&1.id in order))
      by_id = Map.new(back, &{&1.id, &1})
      %{player | library: library ++ Enum.map(order, &by_id[&1])}
    end)
  end

  # The orders of cards in `p`'s library that differ by name (copies of a card are
  # interchangeable), as lists of ids.
  defp bottom_orders(s, p, ids) do
    names = Map.new(for o <- State.player(s, p).library, o.id in ids, do: {o.id, o.card.name})

    ids
    |> permutations()
    |> Enum.uniq_by(fn order -> Enum.map(order, &names[&1]) end)
  end

  defp shuffled(list, rng) do
    {keyed, rng} =
      Enum.map_reduce(list, rng, fn x, rng ->
        {key, rng} = :rand.uniform_s(rng)
        {{key, x}, rng}
      end)

    {keyed |> Enum.sort_by(&elem(&1, 0)) |> Enum.map(&elem(&1, 1)), rng}
  end

  defp chain_player(s, id) do
    case {State.permanent(s, id), s.last_known} do
      {%{controller: p}, _} -> p
      {nil, %{^id => %{object: o}}} -> o.controller
      {nil, _} -> nil
    end
  end

  # Delayed triggered abilities (603.7) waiting in the state's effects, created now: `since`
  # (for 701.28f), and a `group` shared by those that are one ability with several events,
  # all gone once one of them triggers if it triggers only once (`once: true`, 603.7c). How
  # long it waits is the trigger's `until`: nil for this turn (514.2), `:triggered` for one
  # with no stated duration (603.7b), `:game` for an emblem's (114.4).
  defp delayed(s, triggers, p, source, name) do
    group = s.next_id

    Enum.reduce(triggers, %{s | next_id: s.next_id + 1}, fn trigger, s ->
      {until, trigger} = Map.pop(trigger, :until)

      State.add_effect(s, nil, %{
        delayed: Map.put(trigger, :since, s.event_count),
        player: p,
        source: source,
        card: name,
        group: group,
        until: until
      })
    end)
  end

  defp graveyard_owner(s, id),
    do: Enum.find(s.order, fn p -> Enum.any?(State.player(s, p).graveyard, &(&1.id == id)) end)

  defp attacking_tokens(s, n, token, spell, p, sacrifice_at) do
    s = apply_effect(s, {:create_tokens, n, token}, spell, {:player, p})
    made = s.battlefield |> Enum.take(-n) |> Enum.map(& &1.id)

    s =
      Enum.reduce(made, s, fn id, s ->
        State.update_permanent(s, id, &%{&1 | tapped: true, sacrifice_at: sacrifice_at})
      end)

    if s.step in [:declare_attackers, :declare_blockers, :first_strike_damage, :combat_damage],
      do: %{s | attackers: s.attackers ++ made},
      else: s
  end

  # The permanents on the battlefield that fit a requirement, "other" meaning other than the
  # ability's source.
  # The objects `{:each, requirement, actions}` acts on: permanents that fit, or players.
  defp each_object(s, {:any_of, requirements}, spell),
    do: Enum.flat_map(requirements, &each_object(s, &1, spell))

  defp each_object(s, :player, _spell), do: for(p <- s.order, do: {:player, p})

  defp each_object(s, :opponent, spell),
    do: for(p <- s.order, p != spell.controller, do: {:player, p})

  defp each_object(s, requirement, spell),
    do: for(o <- every(s, requirement, spell), do: {:permanent, o.id})

  # "Creatures target player controls": the player chosen for that target.
  defp with_targets({:any_of, requirements}, spell),
    do: {:any_of, Enum.map(requirements, &with_targets(&1, spell))}

  defp with_targets({kind, filters}, spell) when kind in [:creature, :permanent] do
    filters =
      Enum.map(filters, fn
        {:controller, {:target, i}} -> {:controller, Enum.at(spell.targets, i)}
        filter -> filter
      end)

    {kind, filters}
  end

  defp with_targets(requirement, _spell), do: requirement

  defp every(s, requirement, spell) do
    source = spell.ability && spell.ability.source
    for o <- s.battlefield, Target.matches?(s, o, requirement, spell.controller, source), do: o
  end

  defp gain_control(s, spell, id, duration) do
    o = State.permanent(s, id)

    if o.controller == spell.controller do
      s
    else
      %{s | effects: s.effects ++ [Map.merge(%{object: id, control: o.controller}, duration)]}
      |> State.update_permanent(id, &%{&1 | controller: spell.controller, summoning_sick: true})
      |> State.event({:gain_control, spell.controller, id})
    end
  end

  # 701.50a: the +1/+1 counters for the nonland cards discarded conniving.
  defp connived(s, creature, nonland) do
    if nonland > 0 and State.permanent(s, creature),
      do: add_counters(s, creature, :p1p1, nonland),
      else: s
  end

  # The time a counter was put on (613.7, for a keyword counter's ability).
  defp add_counters(s, id, kind, n) do
    now = State.timestamp(s)

    s
    |> State.update_permanent(id, fn o ->
      %{
        o
        | counters: Map.update(o.counters, kind, n, &(&1 + n)),
          counters_at: Map.put(o.counters_at, kind, now)
      }
    end)
    |> State.event({:counters, id, kind, n, putter(s, id)})
  end

  # 122.6a: who puts counters: the controller of the spell or ability resolving (608.2:
  # the top of the stack), else the permanent's controller.
  defp putter(s, id) do
    case s.stack do
      [top | _] -> top.controller
      [] -> State.permanent(s, id).controller
    end
  end

  # What proliferate can choose: permanents with counters, players with energy counters.
  defp proliferable(s) do
    for(o <- s.battlefield, Enum.any?(o.counters, fn {_, n} -> n > 0 end), do: {:permanent, o.id}) ++
      for p <- s.order, State.player(s, p).energy > 0, do: {:player, p}
  end

  # 701.6a: a countered spell is removed from the stack and put into its owner's graveyard.
  # 701.6b: a countered ability is removed from the stack.
  defp counter(s, spell, id, to \\ nil) do
    countered = Enum.find(s.stack, &(&1.id == id))

    s =
      cond do
        countered.ability != nil or countered.copy ->
          %{s | stack: Enum.reject(s.stack, &(&1.id == id))}

        to == :exile ->
          {exiled, s} = State.move(s, countered.owner, :stack, id, :exile)
          State.event(s, {:exiled_card, countered.owner, exiled.id})

        true ->
          s |> State.move(countered.owner, :stack, id, off_stack(countered)) |> elem(1)
      end

    s = State.event(s, {:counter, spell.card.name, countered.card.name, id})

    if countered.ability,
      do: State.event(s, {:countered_ability, id, countered.ability.source}),
      else: s
  end

  # Not targeted, so hexproof doesn't matter; it's always their own anyway.
  defp returnable(s, p, requirement),
    do:
      for(
        o <- s.battlefield,
        o.controller == p,
        Target.matches?(s, o, requirement, p, nil),
        do: o
      )

  # Cards in `p`'s library the search allows.
  defp searchable(s, p, filter),
    do: for(o <- State.player(s, p).library, search_match?(o.card, filter), do: o)

  defp search_match?(card, %{any: filters}), do: Enum.any?(filters, &search_match?(card, &1))
  defp search_match?(card, %{subtype: type}), do: type in card.subtypes

  defp search_match?(card, %{type: type} = filter),
    do: type in card.types and Card.mana_value(card) <= Map.get(filter, :max_mana_value, 99)

  defp search_match?(card, %{types: types, basic: basic?}) do
    Card.land?(card) and (types == :any or Enum.any?(card.subtypes, &(&1 in types))) and
      (not basic? or :basic in card.supertypes)
  end

  defp pay_energy(s, _p, 0), do: s

  defp pay_energy(s, p, n),
    do:
      s |> State.update_player(p, &%{&1 | energy: &1.energy - n}) |> State.event({:energy, p, -n})

  # Every way to arrange the looked-at cards: which go away (to the bottom or the
  # graveyard), and the order of those kept on top and, for scry, of those on the bottom.
  defp arrangements(kind, cards) do
    ids = Enum.map(cards, & &1.id)

    for away <- subsets(ids),
        top <- permutations(ids -- away),
        bottom <- if(kind == :scry, do: permutations(away), else: [away]),
        do: {kind, top, bottom}
  end

  defp subsets([]), do: [[]]
  defp subsets([x | rest]), do: for(s <- subsets(rest), t <- [s, [x | s]], do: t)

  defp permutations([]), do: [[]]
  defp permutations(xs), do: for(x <- xs, rest <- permutations(xs -- [x]), do: [x | rest])

  # The objects with these ids, in this order.
  defp pick(objects, ids), do: Enum.map(ids, fn id -> Enum.find(objects, &(&1.id == id)) end)

  defp choosable(hand, :noncreature_nonland),
    do: Enum.reject(hand, &(Card.creature?(&1.card) or Card.land?(&1.card)))

  defp choosable(hand, :nonland), do: Enum.reject(hand, &Card.land?(&1.card))

  # Discarding moves a card from its owner's hand to their graveyard.
  defp sacrificeable(s, p, kind) do
    for o <- s.battlefield, o.controller == p, sacrificeable?(s, o, kind), do: o
  end

  defp sacrificeable?(_s, _o, :permanent), do: true
  defp sacrificeable?(s, o, :creature), do: Characteristics.creature?(s, o)

  defp sacrificeable?(s, o, :nontoken_creature),
    do: Characteristics.creature?(s, o) and not o.token

  defp sacrificeable?(_s, o, :nontoken_permanent), do: not o.token

  # "A creature or land": a requirement (`Doppelgang.Target`).
  defp sacrificeable?(s, o, requirement), do: Target.matches?(s, o, requirement, o.controller)

  defp dig_match?(_card, nil), do: true

  defp dig_match?(card, %{type: type, max_power: power}) do
    kind? =
      case type do
        :land -> Card.land?(card)
        :creature -> Card.creature?(card)
        :permanent -> not Card.instant?(card) and not Card.sorcery?(card)
      end

    kind? and (power == nil or (Card.creature?(card) and card.power <= power))
  end

  defp discard(s, p, id) do
    {object, s} = State.move(s, p, :hand, id, :graveyard)
    State.event(s, {:discard, p, object.card.name, object.id})
  end

  defp as_transforming(s, {:emblem, triggers}, _spell, o),
    do: emblem(s, o.controller, o, triggers)

  # 114.1, 114.4: an emblem in its owner's command zone, its triggered abilities working
  # from there for the rest of the game (kept as abilities waiting for their events).
  defp emblem(s, p, o, triggers),
    do: delayed(s, Enum.map(triggers, &Map.put(&1, :until, :game)), p, o.id, o.card.name)

  defp with_x({:amount, :x}, x), do: x
  defp with_x(t, x) when is_tuple(t), do: t |> Tuple.to_list() |> with_x(x) |> List.to_tuple()
  defp with_x(l, x) when is_list(l), do: Enum.map(l, &with_x(&1, x))
  defp with_x(term, _x), do: term

  # A mana cost `k` times over.
  defp times(cost, k) do
    {generic, symbols} =
      cost |> List.duplicate(k) |> List.flatten() |> Enum.split_with(&is_integer/1)

    if Enum.sum(generic) > 0, do: [Enum.sum(generic) | symbols], else: symbols
  end

  # Which ability of which object resolved, for counting resolutions this turn.
  defp resolved_key(spell),
    do: {:resolved, spell.ability.source, Map.get(spell.ability, :trigger, spell.ability.effects)}

  # 608.2b, see `Doppelgang.Target.legal?/4`.
  defp legal_target?(s, spell, index, target),
    do: Target.legal?(s, spell, Target.requirement(spell, index), target)

  defp fight_target(s, spell, k) do
    target = Enum.at(spell.targets, k)

    case target do
      {:permanent, id} -> if legal_target?(s, spell, k, target), do: State.permanent(s, id)
      _ -> nil
    end
  end

  # 608.2b applies to a spell or ability with targets: one whose "up to" targets were all
  # left out has none.
  defp targeted?(spell), do: Enum.any?(spell.targets, &(&1 != nil))

  defp any_legal_target?(s, spell) do
    spell.targets
    |> Enum.with_index()
    |> Enum.any?(fn {target, index} ->
      target != nil and legal_target?(s, spell, index, target)
    end)
  end

  @doc "702.11b: see `Doppelgang.Target.targetable?/3`."
  defdelegate targetable?(game, object, by), to: Target
end
