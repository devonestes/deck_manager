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
    * `{:discard, player, {min, max}, kind, k}`: the player discards a card
      of their choice (of type `kind`, or `:any`), `{:discard, card_id}`,
      between `min` and `max` of them (`:done` once `min` are; `n` exactly
      is `{n, n}`), `k` discarded so far: with a choice of how many, that
      becomes the spell's X (for "then draw that many cards")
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
    * `{:must, action, if_done}` ("remove a counter from ~. If you do, ..."): the action is
      done if it can be, and then `if_done`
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
    * `{:collect_evidence, player, left}`: collecting evidence (701.59a), a
      card from their graveyard at a time, `{:exile, card_id}` (decision kind
      `:collect_evidence`), until the mana value exiled reaches `left`
    * `{:remove_counter_each, player, kind, n, requirement, chosen}`: the
      player removes a `kind` counter from each of `n` more they control that
      fit, one at a time, `{:remove_counter, id}` (decision kind
      `:remove_counter`)
    * `{:retarget, player, copy_id, indices, then}` (707.10c): the
      controller of a copy of a spell chooses its targets again, one index
      at a time, keeping the old one or picking another (kind `:target`;
      an index `{:change, i}` must become another), then the effects `then`
      happen
    * `{:search, player, filter, to}` (`{:search_land, filter, to}` for lands,
      `{:search_card, groups, to}` for cards meeting every requirement of one of
      the `groups`; `to` is `:hand`, `:graveyard`, `:battlefield` or
      `:battlefield_tapped`): the player picks a card the filter allows from their library,
      `{:search, card_id}`,
      or `:fail_to_find` (701.23b: they needn't find a card of a stated quality even if it's
      there).
      Decision kind `:search`; its context's `found` lists one card of each
      name that matches (copies of a card are interchangeable).
    * `{:each_card, [{player, min, max}], {zone, kinds, action}, [{player, card_id}]}`: each
      player in turn chooses cards of theirs (kinds `:discard`, `:put_from_hand`,
      `:graveyard_take`), then the action is done to all of them at once
    * `{:order_bottom, player, card_ids}` and `{:order_top, player, card_ids}`: the order cards
      looked at go on the bottom of the library in, or back on top (`{:bottom_order, ids}`,
      `{:top_order, ids}`)
    * `{:separate_piles, player, card_ids}` and `{:choose_pile, opponent, player, face_up_ids,
      face_down_ids}` (Curator of Destinies): kinds `:separate_piles` (`{:pile, face_up_ids}`)
      and `:choose_pile` (`:face_up` or `:face_down`, the pile that goes to the hand)
    * `{:graveyard_take, player, card_ids, filter}`, `{:choose_kind, player,
      kinds, then}`, `{:put_from_hand, player, {type, max_mana_value}, tapped}`, `{:put_back, player,
      n, _}`, `{:tap_or_untap, player, permanent_id, _}` and `{:vote, voters,
      ids, votes, action}`: see `Doppelgang.Decision` for their kinds.
  """

  alias Doppelgang.{
    Card,
    Casting,
    Characteristics,
    Combat,
    Condition,
    Copy,
    Damage,
    Decision,
    Draws,
    Mana,
    Object,
    State,
    Target,
    Triggers,
    Turn
  }

  # How many orders of the cards put on the bottom are offered, and up to how many cards looked
  # at by a scry or surveil are arranged in every way (more are checked by `arranged?/3`).
  @max_orders 120
  @max_arranged 6

  def resolve_top(%State{stack: [spell | _]} = s) do
    cond do
      # 608.2b: an ability whose targets are all illegal doesn't resolve either.
      spell.ability != nil and targeted?(spell) and not any_legal_target?(s, spell) ->
        fizzle(s, spell)

      # 603.4: an intervening "if" clause is checked again as the ability resolves.
      spell.ability != nil and
          not Triggers.condition_holds?(s, Map.put(spell.ability, :controller, spell.controller)) ->
        s |> State.event({:resolve_ability, spell.card.name, spell.id}) |> finish(spell)

      spell.ability != nil ->
        # "If this is the fourth time this ability has resolved this turn": counted here.
        s = %{s | activated: [resolved_key(spell) | s.activated]}

        crewed = spell.ability |> Map.get(:crew, false) && spell.ability.source

        s
        |> State.event({:resolve_ability, spell.card.name, spell.id})
        # 702.122e: "becomes crewed".
        |> then(
          &if(crewed && State.permanent(&1, crewed),
            do: State.event(&1, {:becomes_crewed, crewed}),
            else: &1
          )
        )
        |> run(spell, spell.ability.effects)

      # 702.103e: a bestowed Aura spell whose target is illegal becomes a creature spell
      # and resolves as one.
      spell.card.bestowed and not any_legal_target?(s, spell) ->
        s
        |> State.update_spell(spell.id, &%{&1 | card: Card.as_it_was(&1.card), targets: []})
        |> resolve_top()

      # 702.140b: a mutating creature spell whose target is illegal stops being one, and
      # resolves as a creature spell.
      spell.card.mutating and not any_legal_target?(s, spell) ->
        s
        |> State.update_spell(spell.id, &%{&1 | card: Card.get_any(spell.card.name), targets: []})
        |> resolve_top()

      # 702.140c: one whose target is legal merges with it, its controller choosing over or
      # under (`apply/2`).
      spell.card.mutating ->
        [{:permanent, target}] = spell.targets

        %{
          s
          | pending: {:resolving, spell.id, {:mutate, spell.controller, target}, []},
            priority: nil
        }

      # 608.3b: an Aura spell whose target is illegal doesn't resolve.
      spell.card.enchant != nil and not any_legal_target?(s, spell) ->
        fizzle(s, spell)

      Card.permanent?(spell.card) ->
        s = State.event(s, {:resolve, spell.card.name, spell.id})
        {object, s} = State.move(s, spell.controller, :stack, spell.id, :battlefield)
        controller = State.entering_controller(s, object.card, spell.controller)

        {object, s} =
          if controller == spell.controller,
            do: {object, s},
            else:
              {%{object | controller: controller},
               State.update_permanent(s, object.id, &Object.controlled_by(&1, controller))}

        # 614.1c: "enters with counters" puts them on as it enters, before anything sees it;
        # so do effects on the spell ("that creature enters with an additional +1/+1
        # counter"), and other effects on the spell apply to the permanent it becomes.
        {s, extra} = State.spell_effects_to_permanent(s, spell.id, object.id)

        # 702.138c: "escapes with" counters, if it was cast with escape.
        extra =
          if spell.cast_with == :escape,
            do: Map.merge(extra, object.card.escapes_with, fn _, a, b -> a + b end),
            else: extra

        counters = State.entering_counters(s, object, extra)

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

        # 702.62a: a creature cast from suspend has haste: it isn't summoning sick.
        s =
          if spell.cast_with == :suspended and Card.creature?(object.card),
            do: State.update_permanent(s, object.id, &%{&1 | summoning_sick: false}),
            else: s

        # 607.2a: what the spell exiled as it was cast, its permanent did.
        s =
          case Map.pop(s.exiled_by, spell.id) do
            {nil, _} -> s
            {cards, others} -> %{s | exiled_by: Map.put(others, object.id, cards)}
          end

        # Sneak: it enters tapped and attacking (506.3: it wasn't declared as an attacker).
        s =
          if spell.cast_with == :sneak,
            do: enter_attacking(s, object.id, spell.returned_attacking),
            else: s

        # 303.4f: an Aura spell enters attached to its target.
        s =
          case spell.targets do
            [{:permanent, id}] when spell.card.enchant != nil ->
              State.update_permanent(s, object.id, &%{&1 | attached_to: id})

            # A card in a graveyard, or a player.
            [{:card, _} = card] when spell.card.enchant != nil ->
              State.update_permanent(s, object.id, &%{&1 | attached_to: card})

            [{:player, p}] when spell.card.enchant != nil ->
              State.update_permanent(s, object.id, &%{&1 | attached_to: {:player, p}})

            _ ->
              s
          end

        s = State.event(s, {:enters, controller, object.card.name, object.id})

        # 701.3b: it becomes attached as it enters so.
        s =
          case State.permanent(s, object.id) do
            %{attached_to: id} when is_integer(id) ->
              State.event(s, {:becomes_attached, object.id, id})

            _ ->
              s
          end

        # 709.5f: that door is unlocked as it enters.
        case State.permanent(s, object.id) do
          %{card: %{doors: [door]}} ->
            State.event(s, {:unlock_door, spell.controller, object.id, door})

          _ ->
            s
        end

      targeted?(spell) and not any_legal_target?(s, spell) ->
        # 608.2b: a spell whose targets have all become illegal doesn't resolve.
        fizzle(s, spell)

      true ->
        s
        |> State.event({:resolve, spell.card.name, spell.id})
        # 702.174: the gift is given as it resolves.
        |> then(&if(spell.gifted, do: State.event(&1, {:gives_gift, spell.controller}), else: &1))
        # 702.131b: ascend of an instant or sorcery, before what it says.
        |> then(
          &if(:ascend in spell.card.keywords, do: Turn.blessed(&1, spell.controller), else: &1)
        )
        |> run(spell, Object.effects(spell))
    end
  end

  @doc "727.5: the rest of the ability that restarted the game (`State.restarted`), once its opening hands are settled."
  def continue(%State{restarted: %{spell: spell, effects: effects}} = s) do
    # (Nobody has a turn yet, but the one about to begin is that player's.)
    run(%{s | stack: [spell], active: hd(s.order)}, spell, effects)
  end

  def decision(%State{pending: {:resolving, _id, {kind, p, n}, _}} = s)
      when kind in [:scry, :surveil] do
    cards = s |> State.player(p) |> Map.fetch!(:library) |> Enum.take(n)
    %Decision{player: p, kind: kind, options: arrangements(kind, cards), context: %{cards: cards}}
  end

  # 701.30c: as for a scry, which it isn't.
  def decision(%State{pending: {:resolving, id, {:clashing, p}, rest}} = s),
    do: decision(%{s | pending: {:resolving, id, {:scry, p, 1}, rest}})

  # 508.4: what a creature put onto the battlefield attacking attacks.
  def decision(%State{pending: {:resolving, _id, {:choose_attacked, p, [attacker | _]}, _}} = s) do
    defender = State.next_player(s, p)
    permanents = Combat.planeswalkers(s, defender) ++ Combat.battles(s, defender)

    %Decision{
      player: p,
      kind: :choose_attacked,
      options: [
        {:attack_player, defender} | for(id <- permanents, do: {:attack_permanent, id})
      ],
      context: %{attacker: attacker}
    }
  end

  # 119.4: as much life as they have.
  def decision(%State{pending: {:resolving, id, {:pay_any_life, p, effects}, _}} = s) do
    %Decision{
      player: p,
      kind: :pay_life_amount,
      options: for(k <- 0..max(State.player(s, p).life, 0), do: {:life, k}),
      context: %{effects: effects, spell: id}
    }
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

  def decision(%State{pending: {:resolving, _id, {:opponent_picks, q, p, ids, _kind}, _}} = s) do
    %Decision{
      player: q,
      kind: :give_card,
      options: for(id <- ids, do: {:give, id}),
      context: %{player: p, cards: for(o <- State.player(s, p).library, o.id in ids, do: o)}
    }
  end

  # The revealed cards taken in turns: who takes the next and where it goes.
  def decision(%State{pending: {:resolving, _id, {:picks, p, ids, [{who, to} | _]}, _}} = s) do
    %Decision{
      player: if(who == :you, do: p, else: who_else(s, p)),
      kind: :give_card,
      options: for(id <- ids, do: {:give, id}),
      context: %{
        player: p,
        to: to,
        cards: for(o <- State.player(s, p).library, o.id in ids, do: o)
      }
    }
  end

  # One more card to keep, copies of a card being alike.
  def decision(%State{pending: {:resolving, _id, {:search_keep, p, _n, kept}, _}} = s) do
    player = State.player(s, p)

    found =
      (player.library ++ player.graveyard)
      |> Enum.reject(&(&1.id in kept))
      |> Enum.uniq_by(& &1.card.name)

    %Decision{
      player: p,
      kind: :search,
      options: for(o <- found, do: {:search, o.id}),
      context: %{found: found, kept: kept}
    }
  end

  # One more card of that name, those in one zone being alike, or no more.
  def decision(%State{pending: {:resolving, _id, {:search_namesakes, p, q, name, zones}, _}} = s) do
    found = s |> namesakes(q, name, zones) |> Enum.uniq_by(&elem(&1, 0))

    %Decision{
      player: p,
      kind: :search,
      options: for({_, o} <- found, do: {:search, o.id}) ++ [:fail_to_find],
      context: %{
        found: Enum.map(found, &elem(&1, 1)),
        zones: Map.new(found, &{elem(&1, 1).id, elem(&1, 0)}),
        player: q
      }
    }
  end

  # A spell to cast from among the cards exiled, or no more.
  def decision(%State{pending: {:resolving, id, {:cast_among, p, which, n, pay}, _}} = s) do
    choices = castable_among(s, Enum.find(s.stack, &(&1.id == id)), p, which, pay)
    ids = choices |> Enum.map(&elem(&1, 1)) |> Enum.uniq()

    %Decision{
      player: p,
      kind: :cast_among,
      # (What's been paid for it must be cast.)
      options: if(match?({:must, _}, n), do: choices, else: choices ++ [:done]),
      context: %{
        cards:
          for(
            q <- s.order,
            o <- castable_zones(State.player(s, q)),
            o.id in ids,
            do: o
          ),
        pay: pay
      }
    }
  end

  # One more permanent for the first pile, in the order they're in, or no more.
  def decision(%State{pending: {:resolving, _id, {:permanent_piles, q, p, pile, left}, _}}) do
    %Decision{
      player: q,
      kind: :permanent_piles,
      options: for(id <- left, do: {:pile, id}) ++ [:done],
      context: %{player: p, pile: pile, left: left}
    }
  end

  def decision(%State{pending: {:resolving, _id, {:sacrifice_one_pile, p, first, second}, _}}) do
    %Decision{
      player: p,
      kind: :sacrifice_pile,
      options: [:first, :second],
      context: %{first: first, second: second}
    }
  end

  # A card of the next player's, for what happens to each player's at once: the same kinds of
  # decision as for one player's.
  def decision(%State{pending: {:resolving, _id, {:each_card, queue, what, chosen}, _}} = s) do
    [{p, min, max} | _] = queue
    {zone, kinds, action} = what
    cards = cards_to_choose(s, p, zone, kinds, action, chosen)
    done = if min <= 0, do: [:done], else: []

    case {action, zone} do
      {:discard, _} ->
        %Decision{
          player: p,
          kind: :discard,
          options: for(o <- cards, do: {:discard, o.id}) ++ done,
          context: %{left: max}
        }

      {:exile, zone} ->
        %Decision{
          player: p,
          kind: if(zone == :hand, do: :exile_from_hand, else: :exile_from_graveyard),
          options: for(o <- cards, do: {:exile, o.id}) ++ done
        }

      {:reveal, :hand} ->
        %Decision{
          player: p,
          kind: :reveal_from_hand,
          options: for(o <- cards, do: {:reveal, o.id}) ++ done
        }

      {action, :hand} when action in [:battlefield, :manifest, :cloak] ->
        %Decision{
          player: p,
          kind: :put_from_hand,
          options: for(o <- cards, do: {:put, o.id}) ++ done
        }

      {:battlefield, _} ->
        %Decision{
          player: p,
          kind: :graveyard_take,
          options: for(o <- cards, do: {:take, [o.id]}) ++ done,
          context: %{cards: cards, to: :battlefield}
        }
    end
  end

  def decision(
        %State{pending: {:resolving, _id, {:keep_one, [{p, type} | _], kept, scope}, _}} = s
      ) do
    %Decision{
      player: p,
      kind: :keep,
      options:
        for(
          o <- keepable(s, p, type, scope),
          o.id not in kept or is_atom(type),
          do: {:keep, o.id}
        ) ++
          if(match?({:total_power, _}, type), do: [:no_more], else: []),
      context: %{type: type, kept: kept}
    }
  end

  # "You may cast an artifact, instant, or sorcery spell from your graveyard": which card.
  # A spell to cast: which card, or of one card, which way to cast it.
  def decision(%State{pending: {:resolving, _id, {:choose_to_cast, p, choices, _pay}, _}}) do
    %Decision{
      player: p,
      kind: :choose_to_cast,
      options: choices,
      context: %{cards: choices |> Enum.map(&elem(&1, 1)) |> Enum.uniq()}
    }
  end

  def decision(%State{pending: {:resolving, _id, {:choose_exiled, p, ids, _}, _}}) do
    %Decision{
      player: p,
      kind: :choose_exiled,
      options: for({_owner, id} <- ids, do: {:choose, id}),
      context: %{cards: ids}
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

  # "Put them back in any order".
  def decision(%State{pending: {:resolving, _id, {:order_top, p, ids}, _}} = s) do
    %Decision{
      player: p,
      kind: :order_top,
      options: for(order <- bottom_orders(s, p, ids), do: {:top_order, order}),
      context: %{cards: for(o <- State.player(s, p).library, o.id in ids, do: o)}
    }
  end

  def decision(
        %State{pending: {:resolving, _id, {:dig, p, owner, ids, filter, take, {into, _to}}, _}} =
          s
      ) do
    cards = for o <- State.player(s, owner).library, o.id in ids, do: o
    matching = for o <- cards, dig_match?(o.card, filter), do: o.id

    # How many may be taken, `{min, max}`: "one of them", "a creature card from among
    # them" (up to one), "any number of".
    {min, max} = take

    options = for subset <- selections(matching, min, max), do: {:take, subset}

    %Decision{
      player: p,
      kind: :dig,
      options: options,
      context: %{cards: cards, into: into, owner: owner}
    }
  end

  def decision(%State{pending: {:resolving, _id, {:explore, p, card}, _}} = s) do
    top = s |> State.player(p) |> Map.fetch!(:library) |> hd()
    ^card = top.id
    %Decision{player: p, kind: :explore, options: [:keep, :graveyard], context: %{card: top}}
  end

  def decision(
        %State{pending: {:resolving, id, {:choose_each, p, count, r, chosen, actions}, _}} = s
      ) do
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
      context: %{chosen: chosen, requirement: r, actions: actions}
    }
  end

  def decision(%State{pending: {:resolving, _id, {:pay_times, p, cost, _, limit}, _}} = s) do
    most = max(Enum.find_index(1..100, &(not Mana.affordable?(s, p, times(cost, &1)))) || 100, 1)

    most = if match?({:most, _}, limit), do: min(most, elem(limit, 1)), else: most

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

  def decision(%State{pending: {:resolving, _id, {:change_counters, p, o, [kind | _]}, _}}) do
    %Decision{
      player: p,
      kind: :change_counter,
      options: [{:put_counter, kind}, {:remove_counters, kind}],
      context: %{permanent: o}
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

  def decision(%State{pending: {:resolving, id, {:mutate, p, permanent}, _}}),
    do: %Decision{
      player: p,
      kind: :mutate,
      options: [:over, :under],
      context: %{spell: id, permanent: permanent}
    }

  def decision(%State{pending: {:resolving, _id, {:top_or_bottom, p, permanent, where}, _}}),
    do: %Decision{
      player: p,
      kind: :top_or_bottom,
      options: where,
      context: %{permanent: permanent}
    }

  # 702.52a: dredge instead of drawing, or draw.
  def decision(%State{pending: {:resolving, _id, {:dredge, p, ids, _n}, _}}),
    do: Doppelgang.Rules.dredge_decision(p, ids)

  # The cards for the face-up pile (the rest face down), any subset.
  def decision(%State{pending: {:resolving, _id, {:manifest, p, ids}, _}} = s) do
    %Decision{
      player: p,
      kind: :manifest,
      options: for(id <- ids, do: {:manifest, id}),
      context: %{cards: Enum.take(State.player(s, p).library, length(ids))}
    }
  end

  def decision(%State{pending: {:resolving, _id, {:separate_piles, p, ids}, _}} = s) do
    cards = for o <- State.player(s, p).library, o.id in ids, do: o

    %Decision{
      player: p,
      kind: :separate_piles,
      options: for(subset <- subsets(ids), do: {:pile, subset}),
      context: %{cards: cards}
    }
  end

  def decision(
        %State{pending: {:resolving, id, {:separate_piles, p, ids, by, :found}, rest}} = s
      ),
      do: decision(%{s | pending: {:resolving, id, {:separate_piles, p, ids, by}, rest}})

  def decision(
        %State{pending: {:resolving, id, {:choose_pile, q, p, up, down, :found}, rest}} = s
      ),
      do:
        decision(%{s | pending: {:resolving, id, {:choose_pile, q, p, up, down, :revealed}, rest}})

  # Piles of revealed cards, separated by `by` (the cards' owner or their opponent).
  def decision(%State{pending: {:resolving, _id, {:separate_piles, p, ids, by}, _}} = s) do
    cards = for o <- State.player(s, p).library, o.id in ids, do: o

    %Decision{
      player: by,
      kind: :separate_piles,
      options: for(subset <- subsets(ids), do: {:pile, subset}),
      context: %{cards: cards}
    }
  end

  # The choice between two piles all can see (the first is `:face_up`, the other `:face_down`).
  def decision(
        %State{pending: {:resolving, _id, {:choose_pile, q, p, up, down, :revealed}, _}} = s
      ) do
    library = State.player(s, p).library
    other = for o <- library, o.id in down, do: o

    %Decision{
      player: q,
      kind: :choose_pile,
      options: [:face_up, :face_down],
      context: %{
        face_up: for(o <- library, o.id in up, do: o),
        face_down: other,
        face_down_count: length(other)
      }
    }
  end

  # An opponent's choice of the face-up or the face-down pile, to go to the hand.
  def decision(%State{pending: {:resolving, _id, {:choose_pile, q, p, up, down}, _}} = s) do
    library = State.player(s, p).library

    %Decision{
      player: q,
      kind: :choose_pile,
      options: [:face_up, :face_down],
      context: %{
        face_up: for(o <- library, o.id in up, do: o),
        face_down_count: length(down)
      }
    }
  end

  # How many may be taken, `{min, max}` (no more than there are), and where they go.
  # A counter to put on one of the permanents, each as often as they like.
  def decision(%State{pending: {:resolving, id, {:distribute, p, kind, n, r, chosen}, _}} = s) do
    spell = Enum.find(s.stack, &(&1.id == id))

    %Decision{
      player: p,
      kind: :choose_each,
      options: for(o <- choosable(s, spell, p, r), do: {:choose, o.id}),
      context: %{
        chosen: chosen,
        requirement: r,
        actions: [{:put_counters, kind, 1, :each}],
        left: n - length(chosen)
      }
    }
  end

  def decision(%State{pending: {:resolving, _id, {:graveyard_take, p, ids, {count, to}}, _}} = s) do
    {min, max, total} =
      case count do
        {min, max, {:total_mana_value, n}} -> {min, max, n}
        {min, max, different} when is_atom(different) -> {min, max, nil}
        {min, max} -> {min, max, nil}
      end

    cards =
      for q <- s.order,
          zone <- [:graveyard, :library, :exile, :hand],
          o <- Map.fetch!(State.player(s, q), zone),
          o.id in ids,
          do: o

    # 201.2: "with different names": one of each.
    cards =
      if match?({_, _, :different_names}, count),
        do: Enum.uniq_by(cards, & &1.card.name),
        else: cards

    min = min(min, length(cards))

    values = Map.new(cards, &{&1.id, Card.mana_value(&1.card)})

    options =
      for subset <- selections(Enum.map(cards, & &1.id), min, max),
          total == nil or Enum.sum(Enum.map(subset, &values[&1])) <= total,
          not match?({_, _, :different_powers}, count) or powers_differ?(cards, subset),
          do: {:take, subset}

    %Decision{
      player: p,
      kind: :graveyard_take,
      options: Enum.sort_by(options, fn {:take, ids} -> length(ids) end),
      context: %{cards: cards, to: to}
    }
  end

  # 701.54a: a creature they control as their Ring-bearer (the same one again, if they like).
  def decision(%State{pending: {:resolving, _id, {:choose_room, p, rooms}, _}}),
    do: %Decision{player: p, kind: :choose_room, options: for(room <- rooms, do: {:room, room})}

  def decision(%State{pending: {:resolving, _id, {:ring_bearer, p}, _}} = s) do
    options =
      for o <- s.battlefield,
          o.controller == p and Characteristics.creature?(s, o),
          do: {:ring_bearer, o.id}

    %Decision{player: p, kind: :ring_bearer, options: options}
  end

  def decision(%State{pending: {:resolving, _id, {:choose_kind, p, :creature_type, _}, _}} = s),
    do: %Decision{
      player: p,
      kind: :choose_kind,
      options: for(t <- Doppelgang.Rules.creature_types(s, p), do: {:choose, t})
    }

  # A card name: the nonland cards in their own library (a player knows their deck list); the
  # name of no card, if there are none.
  #
  # "Choose a card name", to look for an opponent's cards of that name: one seen of that opponent, or
  # of a card the player has themselves (what's hidden isn't told by what may be chosen).
  def decision(
        %State{pending: {:resolving, _id, {:choose_kind, p, {:card_names, :any}, _}, _}} = s
      ) do
    names =
      for o <- nameable(s, p), :basic not in o.card.supertypes, uniq: true, do: o.card.name

    names = Enum.sort(names)
    %Decision{player: p, kind: :choose_kind, options: for(n <- names, do: {:choose, n})}
  end

  # "Choose a land card name", for what the card says of it from now on.
  def decision(
        %State{pending: {:resolving, _id, {:choose_kind, p, {:card_names, :land}, _}, _}} = s
      ),
      do: %Decision{
        player: p,
        kind: :choose_kind,
        options: for(n <- card_names(s, p, :land), do: {:choose, n})
      }

  # (A name to search another player's cards for: of those known, theirs first.)
  def decision(
        %State{
          pending:
            {:resolving, _id, {:choose_kind, p, {:card_names, :nonland}, {:exile_named, _, _}}, _}
        } = s
      ) do
    names = for n <- card_names(s, p, :nonland), do: {:choose, n}
    %Decision{player: p, kind: :choose_kind, options: names}
  end

  def decision(
        %State{pending: {:resolving, _id, {:choose_kind, p, {:card_names, :nonland}, _}, _}} = s
      ) do
    names =
      for o <- State.player(s, p).library, not Card.land?(o.card), uniq: true, do: o.card.name

    %Decision{
      player: p,
      kind: :choose_kind,
      options: for(n <- Enum.sort(names), do: {:choose, n})
    }
  end

  def decision(%State{pending: {:resolving, _id, {:choose_kind, p, kinds, _}, _}}),
    do: %Decision{player: p, kind: :choose_kind, options: for(k <- kinds, do: {:choose, k})}

  def decision(%State{pending: {:resolving, _id, {:damage_one_of, p, targets, n}, _}}),
    do: %Decision{
      player: p,
      kind: :damage_one_of,
      options: for(t <- targets, do: {:target, t}),
      context: %{damage: n}
    }

  # "Remove up to three counters from ...": a kind on it, or no more.
  def decision(%State{pending: {:resolving, _id, {:remove_a_counter, p, o, n}, _}} = s) do
    counters = State.permanent(s, o).counters

    %Decision{
      player: p,
      kind: :remove_a_counter,
      options: for({kind, k} <- counters, k > 0, do: {:remove_counters, kind}) ++ [:done],
      context: %{permanent: o, left: n}
    }
  end

  def decision(%State{pending: {:resolving, _id, {:exile_from_hand, p, filters}, _}} = s) do
    %Decision{
      player: p,
      kind: :exile_from_hand,
      options: for(id <- exilable(s, p, filters), do: {:exile, id})
    }
  end

  def decision(%State{pending: {:resolving, _id, {:put_from_hand, p, filter, _}, _}} = s) do
    %Decision{
      player: p,
      kind: :put_from_hand,
      options: for(o <- State.hand(s, p), puttable?(o.card, filter), do: {:put, o.id})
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

  def decision(%State{pending: {:resolving, _id, {:vote, [p | _], ids, votes, _action}, _}}),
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

  def decision(%State{pending: {:resolving, _id, {:discard, p, {min, max}, kind, _}, _}} = s) do
    %Decision{
      player: p,
      kind: :discard,
      options:
        for(o <- discardable(s, p, kind), do: {:discard, o.id}) ++
          if(min == 0, do: [:done], else: []),
      context: %{left: max}
    }
  end

  def decision(
        %State{pending: {:resolving, _id, {:choose_from_hand, chooser, p, kind, to}, _}} = s
      ) do
    # A creature that may be chosen instead of a card is with them.
    creature =
      with {:exile_until, id} when id != nil <- to, do: [State.permanent(s, id)], else: (_ -> [])

    # (Of the cards revealed, if not the whole hand.)
    shown = with {:ids, ids} <- kind, do: ids, else: (_ -> nil)
    hand = for(o <- State.hand(s, p), shown == nil or o.id in shown, do: o) ++ creature
    graveyard = or_graveyard(s, p, kind)

    %Decision{
      player: chooser,
      kind: :choose_from_hand,
      options: for(o <- choosable(hand, kind) ++ graveyard, do: {:choose, o.id}),
      context: %{
        player: p,
        revealed: hand ++ graveyard,
        graveyard: Enum.map(graveyard, & &1.id),
        to: to
      }
    }
  end

  # The cards they reveal, one at a time.
  def decision(%State{pending: {:resolving, _id, {:reveal_some, p, _n, chosen}, _}} = s) do
    %Decision{
      player: p,
      kind: :discard,
      options: for(o <- State.hand(s, p), o.id not in chosen, do: {:discard, o.id}),
      context: %{reveal: true}
    }
  end

  def decision(%State{pending: {:resolving, id, {:return_chosen, p, requirement}, _}} = s) do
    %{ability: ability} = spell = Enum.find(s.stack, &(&1.id == id))

    %Decision{
      player: p,
      kind: :return_to_hand,
      options: for(o <- returnable(s, spell, p, requirement), do: {:choose, o.id}),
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
  def decision(%State{pending: {:resolving, id, {:may, p, action, then, otherwise}, _}}) do
    %Decision{
      player: p,
      kind: :may,
      options: [:yes, :no],
      context: %{action: action, effects: action ++ then, otherwise: otherwise, source: id}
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

  # 701.59a: collecting evidence, a card from their graveyard at a time until the mana
  # value exiled reaches what's `left`.
  def decision(%State{pending: {:resolving, _, {:collect_evidence, p, left}, _}} = s),
    do: evidence_choice(s, p, left, nil)

  def decision(%State{pending: {:resolving, id, {:collect_evidence, p, left, :other}, _}} = s),
    do: evidence_choice(s, p, left, Enum.find(s.stack, &(&1.id == id)).ability.source)

  # Any amount, `sum` so far.
  def decision(%State{pending: {:resolving, _, {:evidence_x, p, sum}, _}} = s) do
    d = evidence_choice(s, p, 0, nil)
    if sum > 0, do: %{d | options: d.options ++ [:done]}, else: d
  end

  # "Remove a +1/+1 counter from each of two creatures you control": one at a time.
  def decision(
        %State{pending: {:resolving, id, {:remove_counter_each, p, kind, _, r, chosen}, _}} = s
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))

    %Decision{
      player: p,
      kind: :remove_counter,
      options: for(o <- with_counter(s, spell, p, kind, r, chosen), do: {:remove_counter, o.id}),
      context: %{counter: kind}
    }
  end

  # A payment the player has chosen to make (`:pay`), or may decline. Waterbending
  # (701.67), tapping an untapped artifact or creature pays for {1} of the generic mana.
  def decision(%State{pending: {:resolving, _, {:pay_or, kind, p, cost, _, _}, _}} = s) do
    decline = if kind in [:pay, {:pay, :waterbend}], do: [], else: [:decline]

    {kind, help} =
      case kind do
        {kind, :waterbend} ->
          ids = if Enum.any?(cost, &is_integer/1), do: waterbenders(s, p), else: []
          {kind, Enum.map(ids, &{:waterbend, &1})}

        kind ->
          {kind, []}
      end

    reduce = &Mana.reduce_generic(&1, length(help))

    %Decision{
      player: p,
      kind: kind,
      options:
        decline ++
          Mana.payment_options(s, p, cost, reduce) ++ Mana.life_steps(s, p, cost, reduce) ++ help,
      context: %{cost: cost}
    }
  end

  # 707.10c: the controller of a copy may choose new targets for it, one at a time.
  def decision(%State{pending: {:resolving, _id, {:retarget, p, copy, [i | _], _}, _}} = s) do
    {must?, i} = retarget_index(i)
    object = Enum.find(s.stack, &(&1.id == copy))
    requirement = Target.requirement(object, i)
    current = Enum.at(object.targets, i)

    others =
      for t <- Target.candidates(s, requirement, p, copy),
          t != current,
          Target.legal?(s, object, requirement, t),
          do: {:target, t}

    %Decision{
      player: p,
      kind: :target,
      options: if(must?, do: others, else: [{:target, current} | others]),
      context: %{spell: copy, requirement: requirement}
    }
  end

  # What's found to be offered (`{:offer, offer}`): one card more, of another name, or no more.
  def decision(%State{pending: {:resolving, _id, {:offer_find, p, offer, found}, _}} = s) do
    cards = s |> offerable(p, offer, found) |> Enum.uniq_by(& &1.card.name)
    where = for zone <- offer.zones, o <- Map.fetch!(State.player(s, p), zone), do: {o.id, zone}

    %Decision{
      player: p,
      kind: :search,
      options: for(o <- cards, do: {:search, o.id}) ++ [:fail_to_find],
      context: %{found: cards, zones: Map.new(where), player: p}
    }
  end

  # "Each player chooses up to one permanent ... from among permanents your opponents control."
  def decision(%State{pending: {:resolving, _id, {:player_picks, [p | _], ids, _, actions}, _}}),
    do: %Decision{
      player: p,
      kind: :choose_each,
      options: for(id <- ids, do: {:choose, id}) ++ [:done],
      context: %{
        chosen: [],
        requirement: {:permanent, [{:ids, ids}]},
        actions: actions,
        each_player: true
      }
    }

  # 701.38: a vote for one of the words.
  def decision(%State{pending: {:resolving, _id, {:voting, [p | _], words, _, votes}, _}}),
    do: %Decision{
      player: p,
      kind: :choose_quality,
      options: for(word <- words, do: {:choose, word}),
      context: %{effect: {:votes, votes}}
    }

  # "Choose a creature card exiled with ~."
  def decision(%State{pending: {:resolving, _id, {:choose_linked, p, cards}, _}} = s) do
    cards =
      for {q, id} <- cards, o <- State.player(s, q).exile, o.id == id, do: o

    %Decision{
      player: p,
      kind: :choose_exiled,
      options: for(o <- cards, do: {:choose, o.id}),
      context: %{cards: cards}
    }
  end

  # The opponent's choice among them.
  def decision(
        %State{pending: {:resolving, _id, {:offer_choose, q, p, offer, found, chosen}, _}} = s
      ) do
    cards =
      for zone <- [:exile | offer.zones],
          o <- Map.fetch!(State.player(s, p), zone),
          o.id in found and o.id not in chosen,
          do: o

    %Decision{
      player: q,
      kind: :give_card,
      options: for(o <- cards, do: {:give, o.id}),
      context: %{player: p, cards: cards, to: offer.chosen}
    }
  end

  # "Starting with you, each player may pay any amount of life. Repeat this process until no one pays."
  def decision(%State{pending: {:resolving, id, {:life_rounds, [p | _], _, _, _}, _}} = s),
    do: %Decision{
      player: p,
      kind: :pay_life_amount,
      options:
        for(k <- 0..max(State.player(s, p).life, 0), State.can_pay_life?(s, p, k), do: {:life, k}),
      context: %{effects: [], spell: id}
    }

  # "For each of those colors, you may exile a card of that color from among the revealed cards."
  def decision(
        %State{pending: {:resolving, _id, {:exile_of_colour, p, [colour | _], ids}, _}} = s
      ) do
    cards = of_colour(s, p, ids, colour)

    %Decision{
      player: p,
      kind: :exile_of_colour,
      options: for(o <- cards, do: {:choose, o.id}) ++ [:done],
      context: %{colour: colour, cards: cards}
    }
  end

  def decision(%State{pending: {:resolving, _id, {:discarded_to, p, card}, _}}),
    do: %Decision{
      player: p,
      kind: :discarded_to,
      options: [:library_top, :graveyard],
      context: %{card: card}
    }

  # 609.7a: the source chosen for a shield: a permanent, or a spell or what an ability on the stack is
  # of; what an opponent has coming first.
  def decision(%State{pending: {:resolving, _id, {:choose_source, p, then}, _}} = s),
    do: %Decision{
      player: p,
      kind: :choose_source,
      options: for(id <- shield_sources(s, p, then), do: {:choose, id})
    }

  # "For each of those cards, pay 4 life or put the card on top of your library."
  def decision(%State{pending: {:resolving, _id, {:keep_drawn, p, _n, life, done}, _}} = s) do
    cards = for o <- drawn_now(s, p), o.id not in done, do: o
    pay = if State.can_pay_life?(s, p, life), do: for(o <- cards, do: {:pay_for, o.id}), else: []

    %Decision{
      player: p,
      kind: :keep_drawn,
      options: for(o <- Enum.sort_by(cards, & &1.id), do: {:put_back, o.id}) ++ pay,
      context: %{life: life, cards: cards}
    }
  end

  # Another player's library searched (701.23): `p` looks through `q`'s.
  def decision(%State{pending: {:resolving, _id, {:search_other, p, q, groups, _to}, _}} = s) do
    found = s |> searchable(q, groups) |> Enum.uniq_by(& &1.card.name)

    %Decision{
      player: p,
      kind: :search,
      options: for(o <- found, do: {:search, o.id}) ++ [:fail_to_find],
      context: %{found: found, zones: Map.new(found, &{&1.id, :library}), player: q}
    }
  end

  def decision(%State{pending: {:resolving, _id, {:search, p, filter, to}, _}} = s) do
    already = with {:tops, _, ids} <- to, do: ids, else: (_ -> [])

    found =
      for(o <- searchable(s, p, filter), o.id not in already, do: o)
      |> Enum.uniq_by(& &1.card.name)

    # 701.23d: searching simply for a card, with no quality said, it must be found.
    must? =
      filter == [[]] and found != [] and not match?({:any, _}, to) and
        not match?({:tops, _, _}, to) and
        not match?({:up_to, _, _}, to)

    %Decision{
      player: p,
      kind: :search,
      options: Enum.map(found, &{:search, &1.id}) ++ if(must?, do: [], else: [:fail_to_find]),
      context: %{found: found}
    }
  end

  @doc """
  Goes on with what the player chose. 614.1a: "While an opponent is searching their library, they exile
  each card they find. You may play those cards for as long as they remain exiled, and you may spend mana
  as though it were mana of any color to cast them.": what's found there is then found no more.
  """
  def answer(
        %State{pending: {:resolving, id, {kind, p, _, _} = search, rest}} = s,
        {:search, card}
      )
      when kind in [:search, :offer_find] do
    with q when q != nil <- State.searching_for(s, p),
         true <- Enum.any?(State.player(s, p).library, &(&1.id == card)) do
      {exiled, s} = State.move(s, p, :library, card, :exile)

      s =
        s
        |> State.event({:search_to_exile, p, exiled.card.name})
        |> State.event({:exiled_card, p, exiled.id})
        |> State.may_play(q, exiled.id, :exiled, :play, :any_colour)

      go_on = fn search -> %{s | pending: {:resolving, id, search, rest}} end

      case search do
        {:offer_find, p, %{count: {least, most}} = offer, found} ->
          offer = %{offer | count: {max(least - 1, 0), most - 1}}
          spell = Enum.find(s.stack, &(&1.id == id))
          run(%{s | pending: nil}, spell, [{:offer_more, p, offer, found} | rest])

        {:search, p, filter, {:up_to, n, to}} when is_integer(n) and n > 1 ->
          go_on.({:search, p, filter, {:up_to, n - 1, to}})

        {:search, _p, _filter, {:any, _to}} ->
          go_on.(search)

        # One more to find, for another place.
        {:search, p, filter, _to} when rest != [] ->
          case hd(rest) do
            {_, ^filter, _} ->
              spell = Enum.find(s.stack, &(&1.id == id))
              %{s | pending: nil} |> State.shuffle_library(p) |> run(spell, rest)

            _ ->
              search |> go_on.() |> __MODULE__.apply(:fail_to_find)
          end

        _ ->
          search |> go_on.() |> __MODULE__.apply(:fail_to_find)
      end
    else
      _ -> __MODULE__.apply(s, {:search, card})
    end
  end

  def answer(s, choice), do: __MODULE__.apply(s, choice)

  def apply(
        %State{pending: {:resolving, id, {:search_namesakes, p, q, name, zones}, rest}} = s,
        choice
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))
    s = %{s | pending: nil}

    case choice do
      {:search, card} ->
        {_, zone} = State.locate(s, card)
        {exiled, s} = State.move(s, q, zone, card, :exile)

        exile = %{
          graveyard: :exile_from_graveyard,
          hand: :exile_from_hand,
          library: :search_to_exile
        }

        s =
          s
          |> State.event({exile[zone], q, exiled.card.name})
          |> State.event({:exiled_card, q, exiled.id})

        case search_namesakes(s, p, q, name, zones) do
          {:choice, more, s} -> %{s | pending: {:resolving, id, more, rest}, priority: nil}
          s -> run(s, spell, rest)
        end

      :fail_to_find ->
        s |> State.shuffle_library(q) |> run(spell, rest)
    end
  end

  def apply(%State{pending: {:resolving, id, {:offer_find, p, offer, found}, rest}} = s, choice) do
    spell = Enum.find(s.stack, &(&1.id == id))
    s = %{s | pending: nil}

    case choice do
      {:search, card} -> run(s, spell, [{:offer_more, p, offer, found ++ [card]} | rest])
      :fail_to_find -> run(s, spell, [{:offered, p, offer, found} | rest])
    end
  end

  def apply(
        %State{
          pending: {:resolving, id, {:player_picks, [_ | queue], ids, picked, actions}, rest}
        } =
          s,
        choice
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))
    picked = with {:choose, id} <- choice, do: Enum.uniq([id | picked]), else: (_ -> picked)
    run(%{s | pending: nil}, spell, [{:picking, queue, ids, picked, actions} | rest])
  end

  def apply(
        %State{pending: {:resolving, id, {:voting, [p | queue], words, then, votes}, rest}} = s,
        {:choose, word}
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))
    s = State.event(%{s | pending: nil}, {:choose_kind, p, word})
    run(s, spell, [{:voting, queue, words, then, [{word, p} | votes]} | rest])
  end

  def apply(%State{pending: {:resolving, id, {:choose_linked, _p, _}, rest}} = s, {:choose, card}) do
    spell = Enum.find(s.stack, &(&1.id == id))

    %{s | pending: nil}
    |> State.update_permanent(spell.ability.source, &%{&1 | chosen_type: {:card, card}})
    |> run(spell, rest)
  end

  def apply(
        %State{pending: {:resolving, id, {:offer_choose, _q, p, offer, found, chosen}, rest}} = s,
        {:give, card}
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))
    choose = {:offer_choosing, p, offer, found, [card | chosen]}
    run(%{s | pending: nil}, spell, [choose | rest])
  end

  def apply(
        %State{pending: {:resolving, id, {:life_rounds, [p | queue], round, paid, token}, rest}} =
          s,
        {:life, k}
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))
    s = %{s | pending: nil}
    s = if k > 0, do: Doppelgang.Events.apply(s, {:pay_life, p, k}), else: s
    paid = Map.update(paid, p, k, &(&1 + k))
    run(s, spell, [{:life_round, queue, round + k, paid, token} | rest])
  end

  def apply(
        %State{pending: {:resolving, id, {:exile_of_colour, p, [_ | colours], ids}, rest}} = s,
        choice
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))
    s = %{s | pending: nil}

    {s, ids} =
      case choice do
        {:choose, card} ->
          {exiled, s} = State.move(s, p, :library, card, :exile)

          s =
            s
            |> State.event({:exile_top, p, exiled.card.name})
            |> State.event({:exiled_card, p, exiled.id})

          {s, List.delete(ids, card)}

        :done ->
          {s, ids}
      end

    run(s, spell, [{:exile_of_colours, colours, ids} | rest])
  end

  def apply(%State{pending: {:resolving, id, {:discarded_to, p, card}, rest}} = s, choice) do
    s = %{s | pending: nil}

    s =
      if choice == :graveyard do
        {o, s} = State.move(s, p, :library, card, :graveyard)
        # (It goes there from the hand.)
        [{:graveyard_card, :enter, ^p, :library, name, new} | earlier] = s.events
        s = %{s | events: [{:graveyard_card, :enter, p, :hand, name, new} | earlier]}
        State.update_card(s, o.id, &%{&1 | moved_from: :hand})
      else
        s
      end

    run(s, Enum.find(s.stack, &(&1.id == id)), rest)
  end

  def apply(%State{pending: {:resolving, id, {:choose_source, p, then}, rest}} = s, {:choose, o}) do
    spell = Enum.find(s.stack, &(&1.id == id))

    effect =
      case then do
        {:shield, shield} ->
          %{damage_shield: %{shield | by: [{:permanent, o}]}, player: p, by: spell}

        _ ->
          %{guard_from: o, player: p, by: spell, then: then}
      end

    %{s | pending: nil}
    |> State.add_effect(nil, effect)
    |> State.event({:choose_source, p, o})
    |> run(spell, rest)
  end

  def apply(
        %State{pending: {:resolving, id, {:keep_drawn, p, n, life, done}, rest}} = s,
        {choice, card}
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))
    s = %{s | pending: nil}

    s =
      case choice do
        :pay_for ->
          Doppelgang.Events.apply(s, {:pay_life, p, life})

        :put_back ->
          {_, s} = State.move(s, p, :hand, card, :library, :top)

          s
          |> State.update_player(p, &%{&1 | known_top: &1.known_top + 1})
          |> State.event({:put_back, p})
      end

    run(s, spell, [{:keep_drawn, n - 1, life, [card | done]} | rest])
  end

  def apply(
        %State{pending: {:resolving, id, {:search_other, p, q, _groups, to}, rest}} = s,
        choice
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))
    s = %{s | pending: nil}

    s =
      case {choice, to} do
        {:fail_to_find, _} ->
          s

        {{:search, card}, :graveyard} ->
          {moved, s} = State.move(s, q, :library, card, :graveyard)
          State.event(s, {:search_to_graveyard, q, moved.card.name})

        {{:search, card}, :exile} ->
          {exiled, s} = State.move(s, q, :library, card, :exile)

          s
          |> State.event({:search_to_exile, q, exiled.card.name})
          |> State.event({:exiled_card, q, exiled.id})

        # 110.2a: under the searching player's control.
        {{:search, card}, :battlefield} ->
          s |> State.put_onto_battlefield(q, :library, card, controller: p) |> elem(1)
      end

    s |> State.shuffle_library(q) |> run(spell, rest)
  end

  # "Shuffle and put those cards on top in any order" (`{:tops, how many are left, those found}`):
  # they stay in the library until it's shuffled, the first found on top.
  def apply(
        %State{pending: {:resolving, id, {:search, p, filter, {:tops, n, ids}}, rest}} = s,
        choice
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))
    s = %{s | pending: nil}
    ids = with({:search, card} <- choice, do: ids ++ [card], else: (_ -> ids))
    n = if n == :any, do: n, else: n - 1

    if choice == :fail_to_find or n == 0 do
      ids
      |> Enum.reverse()
      |> Enum.reduce(State.shuffle_library(s, p), &put_on_top(&2, p, &1))
      |> run(spell, rest)
    else
      kind = if is_map(filter), do: :search_land, else: :search_card
      run(s, spell, [their_search(spell, p, {kind, filter, {:tops, n, ids}}) | rest])
    end
  end

  # 701.19a, 305.6: a land put onto the battlefield isn't played, so it isn't the turn's
  # land drop; one put into the hand is revealed. Then the library is shuffled.
  def apply(
        %State{pending: {:resolving, id, {:search, p, filter, to}, rest}} = s,
        {:search, card}
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))
    s = %{s | pending: nil}
    found = Enum.find(State.player(s, p).library, &(&1.id == card))
    rest = differently_named(rest, found)
    filter = differently(filter, found)

    s =
      case one_of(to) do
        :hand ->
          {land, s} = State.move(s, p, :library, card, :hand)
          State.event(s, {:search_to_hand, p, land.card.name})

        :graveyard ->
          {card, s} = State.move(s, p, :library, card, :graveyard)
          State.event(s, {:search_to_graveyard, p, card.card.name})

        :exile ->
          {exiled, s} = State.move(s, p, :library, card, :exile)

          s =
            s
            |> State.event({:search_to_exile, p, exiled.card.name})
            |> State.event({:exiled_card, p, exiled.id})

          # 607.2a: "the exiled card" of what the ability is of.
          case spell.ability do
            %{source: source} when source != nil ->
              State.link_exile(s, source, p, exiled.id, false)

            _ ->
              s
          end

        # "Onto the battlefield with seven charge counters on it."
        {:battlefield_with, counters} ->
          how = entering(spell, %{counters: counters})
          s |> State.put_onto_battlefield(p, :library, card, how) |> elem(1)

        # "Put it onto the battlefield if its mana value is 2 or less. Otherwise, put it into your
        # hand.", having revealed it.
        {:battlefield_if, filter, :hand, :tapped} ->
          s = State.event(s, {:reveal, p, found.card.name, :library})

          if Enum.all?(filter, &Target.card_holds?(found.card, &1)) do
            s |> State.put_onto_battlefield(p, :library, card, tapped: true) |> elem(1)
          else
            {moved, s} = State.move(s, p, :library, card, :hand)
            State.event(s, {:search_to_hand, p, moved.card.name})
          end

        {:battlefield_if, filter, :hand} ->
          s = State.event(s, {:reveal, p, found.card.name, :library})

          if Target.card_holds?(found.card, filter) do
            s |> State.put_onto_battlefield(p, :library, card, []) |> elem(1)
          else
            {moved, s} = State.move(s, p, :library, card, :hand)
            State.event(s, {:search_to_hand, p, moved.card.name})
          end

        # It stays in the library until the shuffle.
        :library_top ->
          s

        :hand_or_graveyard ->
          State.event(s, {:reveal, p, found.card.name, :library})

        # "Onto the battlefield attached to ~": one that can't be attached to it stays in the
        # library (303.4i).
        {:battlefield_attached, where} ->
          host =
            with(id when id != nil <- attached_host(spell, where), do: State.permanent(s, id))

          found = Enum.find(State.player(s, p).library, &(&1.id == card))

          if host && attachable?(s, found.card, host, p),
            do:
              s
              |> State.put_onto_battlefield(p, :library, card,
                attached: true,
                with: &%{&1 | attached_to: host.id}
              )
              |> elem(1),
            else: s

        # It's cast from the library, once shuffled (so a card that can't be cast stays in it).
        :cast_free ->
          s

        _ ->
          s
          |> State.put_onto_battlefield(
            p,
            :library,
            card,
            case one_of(to) do
              # "Tapped with a stun counter on it".
              {:battlefield, how} -> entering(spell, how)
              where -> [tapped: where == :battlefield_tapped]
            end
          )
          |> elem(1)
      end

    # "Shuffle and put that card on top": it goes on top after the shuffle (701.19a).
    case to do
      # Any number of cards: another, until the player stops (`:fail_to_find`, which shuffles).
      # Up to so many: another, while there are any left to find.
      {:up_to, n, where} when n > 1 ->
        kind = if is_map(filter), do: :search_land, else: :search_card
        run(s, spell, [their_search(spell, p, {kind, filter, {:up_to, n - 1, where}}) | rest])

      {:any, _} ->
        kind = if is_map(filter), do: :search_land, else: :search_card
        run(s, spell, [their_search(spell, p, {kind, filter, to}) | rest])

      :library_top ->
        s |> State.shuffle_library(p) |> put_on_top(p, card) |> run(spell, rest)

      # (Which of the two makes no difference to the shuffling.)
      :hand_or_graveyard ->
        put = {:choose_quality, [:hand, :graveyard], {:found_put, card, :chosen}}
        s |> State.shuffle_library(p) |> run(spell, [their_search(spell, p, put) | rest])

      :cast_free ->
        run(State.shuffle_library(s, p), spell, [{:cast_card, {:card, card}, :free} | rest])

      _ ->
        run(State.shuffle_library(s, p), spell, rest)
    end
  end

  def apply(
        %State{pending: {:resolving, id, {:choose_attacked, p, [attacker | more]}, rest}} = s,
        choice
      ) do
    s =
      case choice do
        {:attack_permanent, walker} ->
          %{s | attack_targets: Map.put(s.attack_targets, attacker, walker)}

        {:attack_player, _} ->
          s
      end

    if more == [],
      do: run(%{s | pending: nil}, Enum.find(s.stack, &(&1.id == id)), rest),
      else: %{s | pending: {:resolving, id, {:choose_attacked, p, more}, rest}}
  end

  # 701.22a: the rest of the library stays between the cards kept on top and those on the
  # bottom.
  def apply(%State{pending: {:resolving, id, {:scry, p, n}, rest}} = s, {:scry, top, bottom}) do
    spell = Enum.find(s.stack, &(&1.id == id))

    %{s | pending: nil}
    |> put_back(p, n, top, bottom)
    |> State.event({:scry, p, length(top), length(bottom)})
    |> run(spell, rest)
  end

  # 701.30c: each puts the card they revealed back, or on the bottom.
  def apply(%State{pending: {:resolving, id, {:clashing, p}, rest}} = s, {:scry, top, bottom}) do
    spell = Enum.find(s.stack, &(&1.id == id))
    %{s | pending: nil} |> put_back(p, 1, top, bottom) |> run(spell, rest)
  end

  # 701.25a: cards put into the graveyard are seen by everyone there.
  def apply(%State{pending: {:resolving, id, {:surveil, p, n}, rest}} = s, {:surveil, top, gone}) do
    spell = Enum.find(s.stack, &(&1.id == id))

    s =
      State.update_player(%{s | pending: nil}, p, fn player ->
        {looked, others} = Enum.split(player.library, n)
        # The cards that go are counted out as they do (`State.move/6`).
        known = length(looked) + max(player.known_top - n, 0)
        %{player | library: pick(looked, top) ++ pick(looked, gone) ++ others, known_top: known}
      end)

    names = for o <- State.player(s, p).library, o.id in gone, do: o.card.name

    gone
    |> Enum.reduce(s, fn card, s -> s |> State.move(p, :library, card, :graveyard) |> elem(1) end)
    |> State.event({:surveil, p, length(top), names})
    |> run(spell, rest)
  end

  def apply(
        %State{pending: {:resolving, id, {:pay_any_life, p, effects}, rest}} = s,
        {:life, k}
      ) do
    s = %{s | pending: nil}

    if k == 0 do
      run(s, Enum.find(s.stack, &(&1.id == id)), rest)
    else
      s |> Doppelgang.Events.apply({:pay_life, p, k}) |> run_chosen(id, k, effects ++ rest)
    end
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

  # "Up to two basic Forest cards, put one onto the battlefield tapped and the other into your
  # hand" is a search for each: the first one found is the one, so with none there's no other.
  def apply(%State{pending: {:resolving, id, {:search, p, filter, _}, rest}} = s, :fail_to_find) do
    spell = Enum.find(s.stack, &(&1.id == id))
    rest = Enum.drop_while(rest, &match?({_, ^filter, _}, &1))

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
        %State{pending: {:resolving, id, {:opponent_picks, _q, p, ids, kind}, rest}} = s,
        {:give, card}
      ) do
    %{s | pending: nil}
    |> picked(p, card, List.delete(ids, card), kind)
    |> run(Enum.find(s.stack, &(&1.id == id)), rest)
  end

  def apply(
        %State{pending: {:resolving, id, {:picks, p, ids, [{_who, to} | steps]}, rest}} = s,
        {:give, card}
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))

    case %{s | pending: nil} |> pick(p, card, to) |> picks(p, List.delete(ids, card), steps) do
      {:choice, choice, s} -> %{s | pending: {:resolving, id, choice, rest}}
      s -> run(s, spell, rest)
    end
  end

  def apply(
        %State{pending: {:resolving, id, {:search_keep, p, n, kept}, rest}} = s,
        {:search, card}
      ) do
    kept = [card | kept]

    if length(kept) < n,
      do: %{s | pending: {:resolving, id, {:search_keep, p, n, kept}, rest}},
      else:
        %{s | pending: nil}
        |> keep_only(p, kept)
        |> run(Enum.find(s.stack, &(&1.id == id)), rest)
  end

  def apply(
        %State{pending: {:resolving, id, {:cast_among, p, which, n, pay}, rest}} = s,
        choice
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))
    s = %{s | pending: nil}

    case choice do
      :done ->
        run(s, spell, rest)

      chosen ->
        left =
          case n do
            :any -> :any
            {:must, 1} -> 0
            n -> n - 1
          end

        pay_next = less_total(s, spell, p, which, pay, chosen)
        more = if left == 0, do: [], else: [{:cast_among, which, left, pay_next}]
        run(s, spell, [cast_chosen(chosen, pay)] ++ more ++ rest)
    end
  end

  def apply(
        %State{pending: {:resolving, id, {:permanent_piles, q, p, pile, left}, rest}} = s,
        choice
      ) do
    case choice do
      {:pile, o} ->
        left = left |> Enum.drop_while(&(&1 != o)) |> tl()
        s = %{s | pending: {:resolving, id, {:permanent_piles, q, p, pile ++ [o], left}, rest}}
        if left == [], do: __MODULE__.apply(s, :done), else: s

      :done ->
        other = for o <- s.battlefield, o.controller == p, o.id not in pile, do: o.id
        %{s | pending: {:resolving, id, {:sacrifice_one_pile, p, pile, other}, rest}}
    end
  end

  def apply(
        %State{pending: {:resolving, id, {:sacrifice_one_pile, p, first, second}, rest}} = s,
        pile
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))

    if(pile == :first, do: first, else: second)
    |> Enum.reduce(%{s | pending: nil}, &State.sacrifice(&2, p, State.permanent(&2, &1)))
    |> run(spell, rest)
  end

  def apply(%State{pending: {:resolving, id, {:choose_room, p, _}, rest}} = s, {:room, room}) do
    spell = Enum.find(s.stack, &(&1.id == id))
    %{s | pending: nil} |> enter_room(p, room) |> run(spell, rest)
  end

  def apply(
        %State{
          pending: {:resolving, id, {:each_card, [{p, min, max} | queue], what, chosen}, rest}
        } =
          s,
        choice
      ) do
    {queue, chosen} =
      case choice do
        :done -> {queue, chosen}
        {:take, [card]} -> {[{p, min - 1, max - 1} | queue], chosen ++ [{p, card}]}
        {_, card} -> {[{p, min - 1, max - 1} | queue], chosen ++ [{p, card}]}
      end

    case next_card(%{s | pending: nil}, queue, what, chosen) do
      {:choice, choice} -> %{s | pending: {:resolving, id, choice, rest}}
      s -> run(s, Enum.find(s.stack, &(&1.id == id)), rest)
    end
  end

  def apply(
        %State{pending: {:resolving, id, {:keep_one, [now | queue], kept, scope}, rest}} = s,
        choice
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))

    {queue, kept} =
      case {choice, now} do
        # "Any number of creatures they control with total power 4 or less": as much is left.
        {{:keep, o}, {p, {:total_power, left}}} ->
          left = left - max(Characteristics.power(s, State.permanent(s, o)), 0)
          {[{p, {:total_power, left}} | queue], [o | kept]}

        {{:keep, o}, _} ->
          {queue, [o | kept]}

        {:no_more, _} ->
          {queue, kept}
      end

    case next_keep(%{s | pending: nil}, queue, kept, scope) do
      {:choice, choice} -> %{s | pending: {:resolving, id, choice, rest}}
      s -> run(s, spell, rest)
    end
  end

  def apply(
        %State{pending: {:resolving, id, {:choose_to_cast, _, _, pay}, rest}} = s,
        chosen
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))
    run(%{s | pending: nil}, spell, [cast_chosen(chosen, pay) | rest])
  end

  def apply(
        %State{pending: {:resolving, id, {:choose_exiled, p, ids, permission}, rest}} = s,
        {:choose, card}
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))
    chosen = List.keyfind(ids, card, 1)
    s = choose_exiled(%{s | pending: nil}, spell, p, chosen, permission)
    run(s, spell, rest)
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
        %State{pending: {:resolving, id, {:dig, chooser, p, ids, filter, _, {into, to}}, rest}} =
          s,
        {:take, taken}
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))
    others = ids -- taken

    s =
      State.update_player(%{s | pending: nil}, p, fn player ->
        {looked, library} = Enum.split_with(player.library, &(&1.id in ids))
        %{player | library: looked ++ library}
      end)

    names = for o <- State.player(s, p).library, o.id in taken, do: o.card.name
    # "Exile one of them face down with a hatching counter on it."
    {into, counters} =
      with({:exile, counters} <- into, do: {:exile, counters}, else: (_ -> {into, %{}}))

    s =
      Enum.reduce(taken, s, fn c, s ->
        {moved, s} =
          if into in [:library, :library_bottom, :battlefield, :cloak],
            do: {nil, s},
            else: State.move(s, p, :library, c, into)

        case into do
          # 607.2a: linked to the permanent whose ability exiled it ("the exiled card").
          :exile ->
            s = State.event(s, {:exiled_card, p, moved.id})

            s =
              if counters == %{},
                do: s,
                else: State.update_card(s, moved.id, &%{&1 | counters: counters})

            case spell && spell.ability do
              %{source: source} -> State.link_exile(s, source, p, moved.id, false)
              _ -> s
            end

          # 701.58a.
          :cloak ->
            manifest(s, p, c, :cloak)

          # Put back on top: it stays where it is, before the rest of the library.
          :library ->
            s

          :library_bottom ->
            to_bottom(s, p, [c])

          # 401.2: put onto the battlefield with the counters it enters with.
          :battlefield ->
            s |> State.put_onto_battlefield(p, :library, c) |> elem(1)

          _ ->
            s
        end
      end)

    s =
      case to do
        :graveyard ->
          Enum.reduce(others, s, fn c, s ->
            s |> State.move(p, :library, c, :graveyard) |> elem(1)
          end)

        :exile ->
          Enum.reduce(others, s, fn c, s ->
            {exiled, s} = State.move(s, p, :library, c, :exile)
            State.event(s, {:exile_top, p, exiled.card.name})
          end)

        :bottom_random ->
          {others, rng} = shuffled(others, s.rng)
          to_bottom(%{s | rng: rng}, p, others)

        # What's left stays where it is.
        to when to in [:bottom, :library] ->
          s
      end

    # Kept on top, it's known to the player who looked.
    s =
      if into == :library and chooser == p,
        do: State.update_player(s, p, &%{&1 | known_top: max(&1.known_top, length(taken))}),
        else: s

    # Put into the hand for all to see, if it had to be a kind of card.
    s =
      if into == :hand and filter,
        do: Enum.reduce(names, s, &State.event(&2, {:reveal, p, &1, :hand})),
        else: s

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

  def apply(
        %State{pending: {:resolving, id, {:order_top, p, ids}, rest}} = s,
        {:top_order, order}
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))
    true = Enum.sort(order) == Enum.sort(ids)

    %{s | pending: nil}
    |> State.update_player(p, fn player ->
      {top, library} = Enum.split_with(player.library, &(&1.id in ids))
      %{player | library: pick(top, order) ++ library}
    end)
    |> run(spell, rest)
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
        # Done by whoever chose ("each player sacrifices half the creatures they control").
        chooser = spell = Enum.find(s.stack, &(&1.id == id))
        chooser = %{chooser | controller: p}

        s =
          for o <- chosen, action <- actions, reduce: s do
            s ->
              cond do
                State.permanent(s, o) ->
                  # (A copy that enters attacking: the player, where there's a choice of what.)
                  case apply_effect(s, action, chooser, {:permanent, o}) do
                    {:choice, {:choose_attacked, _, _}, s} -> s
                    s -> s
                  end

                State.locate(s, o) != nil ->
                  apply_effect(s, action, chooser, {:card, o})

                true ->
                  s
              end
          end

        run(s, spell, rest)
    end
  end

  def apply(
        %State{pending: {:resolving, id, {:distribute, p, kind, n, r, chosen}, rest}} = s,
        {:choose, o}
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))
    s = %{s | pending: nil}

    case distributed(s, p, kind, n, r, choosable(s, spell, p, r), chosen ++ [o]) do
      {:choice, choice} -> %{s | pending: {:resolving, id, choice, rest}}
      s -> run(s, spell, rest)
    end
  end

  def apply(
        %State{pending: {:resolving, id, {:change_counters, p, o, [kind | kinds]}, rest}} = s,
        choice
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))
    s = %{s | pending: nil}

    s =
      case choice do
        {:put_counter, ^kind} -> add_counters(s, o, kind, 1)
        {:remove_counters, ^kind} -> Doppelgang.Activation.remove_counters(s, o, kind, 1)
      end

    if kinds == [],
      do: run(s, spell, rest),
      else: %{s | pending: {:resolving, id, {:change_counters, p, o, kinds}, rest}}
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
              s = if State.player(s, q).poison > 0, do: State.poison(s, q, 1, p), else: s

              for {kind, event} <- [energy: :energy, experience: :experience],
                  Map.fetch!(State.player(s, q), kind) > 0,
                  reduce: s do
                s ->
                  s
                  |> State.update_player(q, &Map.update!(&1, kind, fn n -> n + 1 end))
                  |> State.event({event, q, 1})
              end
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
        :token -> endured(s, spell, p, n, token)
      end

    run(s, spell, rest)
  end

  def apply(%State{pending: {:resolving, id, {:dredge, p, _, n}, rest}} = s, choice) do
    spell = Enum.find(s.stack, &(&1.id == id))
    s = Doppelgang.Rules.draw_or_dredge(%{s | pending: nil}, p, choice)

    case draws(s, p, n - 1) do
      {:choice, choice, s} -> %{s | pending: {:resolving, id, choice, rest}, priority: nil}
      s -> run(s, spell, rest)
    end
  end

  def apply(%State{pending: {:resolving, id, {:damage_one_of, _, _, n}, rest}} = s, {:target, to}) do
    spell = Enum.find(s.stack, &(&1.id == id))
    run(%{s | pending: nil}, spell, [{:damage, n, to} | rest])
  end

  def apply(%State{pending: {:resolving, id, {:remove_a_counter, _p, o, n}, rest}} = s, choice) do
    spell = Enum.find(s.stack, &(&1.id == id))
    s = %{s | pending: nil}

    case choice do
      :done ->
        run(s, spell, rest)

      {:remove_counters, kind} ->
        s = Doppelgang.Activation.remove_counters(s, o, kind, 1)
        run(s, spell, [{:remove_any_counters, n - 1, {:permanent, o}} | rest])
    end
  end

  def apply(
        %State{pending: {:resolving, id, {:manifest, p, ids}, rest}} = s,
        {:manifest, chosen}
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))
    s = manifest(%{s | pending: nil}, p, chosen, :manifest)

    {milled, s} =
      ids
      |> List.delete(chosen)
      |> Enum.map_reduce(s, &State.move(&2, p, :library, &1, :graveyard))

    s
    |> State.event({:manifests_dread, p, Enum.find_value(milled, & &1.id)})
    |> run(spell, rest)
  end

  def apply(
        %State{pending: {:resolving, id, {:separate_piles, p, ids}, rest}} = s,
        {:pile, up}
      ) do
    q = Enum.find(s.order, &(&1 != p))
    choice = {:choose_pile, q, p, up, ids -- up}
    %{s | pending: {:resolving, id, choice, rest}}
  end

  def apply(
        %State{pending: {:resolving, id, {:separate_piles, p, ids, _by, :found}, rest}} = s,
        {:pile, up}
      ),
      do: %{s | pending: {:resolving, id, {:choose_pile, p, p, up, ids -- up, :found}, rest}}

  def apply(
        %State{pending: {:resolving, id, {:choose_pile, _q, p, up, down, :found}, rest}} = s,
        pile
      ) do
    {found, left} = if pile == :face_up, do: {up, down}, else: {down, up}
    spell = Enum.find(s.stack, &(&1.id == id))
    %{s | pending: nil} |> State.event({:revealed_sorted, p, found, left}) |> run(spell, rest)
  end

  def apply(
        %State{pending: {:resolving, id, {:separate_piles, p, ids, by}, rest}} = s,
        {:pile, up}
      ) do
    q = Enum.find(s.order, &(&1 != by))
    %{s | pending: {:resolving, id, {:choose_pile, q, p, up, ids -- up, :revealed}, rest}}
  end

  def apply(
        %State{pending: {:resolving, id, {:choose_pile, q, p, up, down, :revealed}, rest}} = s,
        pile
      ),
      do:
        piles_put(
          %{s | pending: {:resolving, id, {:choose_pile, q, p, up, down}, rest}},
          pile,
          true
        )

  def apply(%State{pending: {:resolving, _, {:choose_pile, _, _, _, _}, _}} = s, pile),
    do: piles_put(s, pile, pile == :face_up)

  # A card taken from the graveyard (from among those milled, or any that fits).
  def apply(
        %State{pending: {:resolving, id, {:graveyard_take, p, _, {_, to}}, rest}} = s,
        {:take, taken}
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))

    s =
      Enum.reduce(taken, %{s | pending: nil}, fn card, s ->
        # From whichever graveyard (or exile, or library, looked at) it's in, its owner's, to
        # its owner's hand or onto the battlefield under `p`'s control.
        {owner, zone} = State.locate(s, card)

        # "Put all land cards revealed this way onto the battlefield tapped and all creature
        # cards into your hand."
        to =
          with :lands_tapped_or_hand <- to do
            cards = State.player(s, owner).library
            land? = Enum.any?(cards, &(&1.id == card and Card.land?(&1.card)))
            if land?, do: :battlefield_tapped, else: :hand_revealed
          end

        case to do
          # On the bottom of the library it was looked at in: no longer one of "them".
          :bottom ->
            left = for o <- them(s, owner), o.id != card, do: o.id
            s |> to_bottom(owner, [card]) |> State.event({:looked_at, owner, left})

          :graveyard ->
            {moved, s} = State.move(s, owner, zone, card, :graveyard)
            State.event(s, {:moved_card, moved.card.name})

          # 401.2: revealed as it's put there.
          :hand_revealed ->
            {object, s} = State.move(s, owner, zone, card, :hand)
            State.event(s, {:reveal, owner, object.card.name, :hand})

          :hand ->
            {object, s} = State.move(s, owner, zone, card, :hand)

            if zone == :graveyard,
              do: State.event(s, {:return_from_graveyard, owner, object.card.name}),
              else: s

          # 607.2a: the card is linked to the ability's source, for "the exiled card".
          :exile ->
            {object, s} = State.move(s, owner, zone, card, :exile)

            s =
              s
              |> State.event(
                {if(zone == :graveyard, do: :exile_from_graveyard, else: :exile_top), owner,
                 object.card.name}
              )
              |> State.event({:exiled_card, owner, object.id})

            case spell.ability do
              %{source: source} -> State.link_exile(s, source, owner, object.id, false)
              _ -> s
            end

          # 401.4: on top of its owner's library.
          {:library, position} ->
            {object, s} = State.move(s, owner, zone, card, :library, position)
            State.event(s, {:put_on_library, owner, object.card.name})

          # `{:battlefield, how}`: tapped, with counters (`entering/2`), or attacking.
          to ->
            how =
              case to do
                :battlefield -> %{}
                :battlefield_tapped -> %{tapped: true}
                :attacking -> %{tapped: true, attacking: true}
                {:battlefield, how} -> how
              end

            controller = if how[:owner], do: owner, else: p

            {entered, s} =
              State.put_onto_battlefield(s, owner, zone, card, [
                {:controller, controller} | entering(spell, how)
              ])

            # 508.4: "tapped and attacking" (the player, where there's a choice).
            if entered != nil and Map.get(how, :attacking, false),
              do: with({:choice, _, s} <- attack_with(s, p, [entered.id]), do: s),
              else: s
        end
      end)

    s |> State.event({:took, p, length(taken)}) |> run(spell, rest)
  end

  def apply(
        %State{pending: {:resolving, id, {:ring_bearer, p}, rest}} = s,
        {:ring_bearer, chosen}
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))

    %{s | pending: nil}
    |> State.update_player(p, &%{&1 | ring_bearer: chosen})
    |> State.event({:ring_bearer, p, chosen})
    |> run(spell, rest)
  end

  def apply(
        %State{pending: {:resolving, id, {:choose_kind, p, _, then}, rest}} = s,
        {:choose, kind}
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))

    %{s | pending: nil}
    |> State.event({:choose_kind, p, kind})
    |> run(spell, [chosen(then, kind) | rest])
  end

  # 702.140c-d: the mutating spell's card goes over or under the permanent, which mutates.
  def apply(%State{pending: {:resolving, id, {:mutate, _p, permanent}, _}} = s, where)
      when where in [:over, :under] do
    spell = Enum.find(s.stack, &(&1.id == id))

    %{s | pending: nil, stack: Enum.reject(s.stack, &(&1.id == id))}
    |> State.event({:resolve, spell.card.name, id})
    |> State.merge(permanent, Card.get_any(spell.card.name), spell.copy, where)
    |> State.event({:mutates, permanent})
  end

  def apply(%State{pending: {:resolving, id, {:top_or_bottom, p, permanent, _}, rest}} = s, where) do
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

        {:card, card} ->
          s |> State.move(p, :graveyard, card, :library, where) |> elem(1)

        _ ->
          s |> State.leave_battlefield(State.permanent(s, permanent), :library, where) |> elem(1)
      end

    s
    |> State.event({:top_or_bottom, p, where})
    |> run(spell, rest)
  end

  # 607.2a: the card is linked to the ability's source, for "the exiled card".
  def apply(
        %State{pending: {:resolving, id, {:exile_from_hand, p, _}, rest}} = s,
        {:exile, card}
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))
    {exiled, s} = State.move(%{s | pending: nil}, p, :hand, card, :exile)

    s =
      s
      |> State.event({:exile_from_hand, p, exiled.card.name})
      |> State.event({:exiled_card, p, exiled.id})

    s =
      if spell.ability,
        do: State.link_exile(s, spell.ability.source, p, exiled.id, false),
        else: s

    run(s, spell, rest)
  end

  def apply(
        %State{pending: {:resolving, id, {:put_from_hand, p, _, tapped}, rest}} = s,
        {:put, card}
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))
    %{types: types, mana_cost: mana_cost} = Enum.find(State.hand(s, p), &(&1.id == card)).card

    # 508.4: "it enters tapped and attacking", if it's a card of that type.
    attacking? = match?({:attacking_if, _}, tapped) and elem(tapped, 1) in types
    first = s.next_id

    # 614.1c: "if its mana cost contains {X}, it enters with a number of +1/+1 counters on it
    # equal to the number of lands you control".
    counters =
      case tapped do
        {:counters_if_x, kind, n} when n > 0 -> if :X in mana_cost, do: %{kind => n}, else: %{}
        %{counters: counters} -> counters
        _ -> %{}
      end

    s =
      %{s | pending: nil}
      |> State.put_onto_battlefield(p, :hand, card,
        tapped: tapped == true or attacking?,
        counters: counters
      )
      |> elem(1)

    entered = for o <- s.battlefield, o.id >= first, :creature in o.card.types, do: o.id

    case if(attacking? and entered != [], do: attack_with(s, p, entered), else: s) do
      {:choice, choice, s} -> %{s | pending: {:resolving, id, choice, rest}, priority: nil}
      s -> run(s, spell, rest)
    end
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

  # 701.38a: each player votes in turn; the cards or permanents with the most votes or tied
  # for most are returned to hand, or whatever the action says.
  def apply(
        %State{pending: {:resolving, id, {:vote, [p | voters], ids, votes, action}, rest}} = s,
        {:vote, card}
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))
    votes = Map.update(votes, card, 1, &(&1 + 1))
    s = State.event(%{s | pending: nil}, {:vote, p, card})

    case voters do
      [_ | _] ->
        %{s | pending: {:resolving, id, {:vote, voters, ids, votes, action}, rest}}

      [] ->
        most = votes |> Map.values() |> Enum.max()

        votes
        |> Enum.filter(fn {_card, n} -> n == most end)
        |> Enum.reduce(s, fn {card, _}, s ->
          voted = if State.permanent(s, card), do: {:permanent, card}, else: {:card, card}
          apply_effect(s, action, spell, voted)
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

        # 702.110b: nothing exploits a creature if the one with exploit has left already.
        {:sacrifice, o} ->
          sacrificed = State.sacrifice(s, p, State.permanent(s, o))

          if State.permanent(s, source),
            do: State.event(sacrificed, {:exploit, p, source, name}),
            else: sacrificed
      end

    run(s, spell, rest)
  end

  def apply(
        %State{pending: {:resolving, id, {:discard, p, {min, max}, kind, k}, rest}} = s,
        choice
      ) do
    s = %{s | pending: nil}

    case choice do
      {:discard, card} ->
        s = put_away(s, p, card, kind)
        left = {:discard, p, {max(min - 1, 0), max - 1}, kind, k + 1}

        if max > 1 and discardable(s, p, kind) != [],
          do: %{s | pending: {:resolving, id, left, rest}},
          else: done_discarding(s, id, min == max, k + 1, rest)

      :done when min == 0 ->
        done_discarding(s, id, min == max, k, rest)
    end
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

      :life_for_mana ->
        Mana.life_for_mana(s, p)

      {:waterbend, id} ->
        cost = Mana.reduce_generic(cost, 1)
        s = s |> State.tap(id) |> State.event({:tap, id})

        if cost == [],
          do: run(%{s | pending: nil}, spell, paid ++ rest),
          else: %{s | pending: {:resolving, sid, {:pay_or, kind, p, cost, paid, declined}, rest}}

      {:pay, colour} ->
        {pool, cost} = Mana.pay(State.player(s, p).mana, cost, colour)
        s = s |> State.update_player(p, &%{&1 | mana: pool}) |> State.event({:pay, p, colour})

        if cost == [],
          do: run(%{s | pending: nil}, spell, paid ++ rest),
          else: %{s | pending: {:resolving, sid, {:pay_or, kind, p, cost, paid, declined}, rest}}

      # 107.4f, 119.4: 2 life for a symbol that may be paid so (`Mana.life_steps/4`).
      {:phyrexian, _} = symbol ->
        {cost, _} = Mana.less_for_life(s, p, cost, symbol)
        s = Doppelgang.Events.apply(s, {:pay_life, p, 2})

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
    {_must, i} = retarget_index(i)
    changed = Enum.find(s.stack, &(&1.id == copy))

    s =
      State.update_spell(
        %{s | pending: nil},
        copy,
        &%{&1 | targets: List.replace_at(&1.targets, i, target)}
      )

    # 115.7, 707.10c: what a copy targets, or a changed target, becomes the target now.
    s =
      if changed.copy or Enum.at(changed.targets, i) != target,
        do: State.event(s, {:new_target, changed.controller, copy, target}),
        else: s

    if more == [],
      do: run(s, spell, left ++ rest),
      else: %{s | pending: {:resolving, id, {:retarget, p, copy, more, left}, rest}}
  end

  def apply(
        %State{pending: {:resolving, id, {:reveal_some, p, {n, action}, chosen}, rest}} = s,
        {:discard, card}
      ) do
    chosen = [card | chosen]
    chooser = Enum.find(s.stack, &(&1.id == id)).controller

    choice =
      if length(chosen) == n,
        do: {:choose_from_hand, chooser, p, {:ids, chosen}, action},
        else: {:reveal_some, p, {n, action}, chosen}

    %{s | pending: {:resolving, id, choice, rest}}
  end

  def apply(
        %State{pending: {:resolving, id, {:choose_from_hand, _, p, _, action}, rest}} = s,
        {:choose, card}
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))

    s =
      case action do
        # 610.3: until the source leaves (it's still there: see `apply_effect/4`).
        {:exile_until, _} ->
          s = %{s | pending: nil}

          if State.permanent(s, card) do
            apply_effect(s, {:exile_until, nil}, spell, {:permanent, card})
          else
            {exiled, s} = State.move(s, p, :hand, card, :exile)

            s
            |> State.event({:exile_from_hand, p, exiled.card.name})
            |> State.event({:exiled_card, p, exiled.id})
            |> State.link_exile(spell.ability.source, p, exiled.id, true)
          end

        :discard ->
          discard(%{s | pending: nil}, p, card)

        # Revealed as it goes there.
        :library_bottom ->
          object = Enum.find(State.hand(s, p), &(&1.id == card))
          s = State.event(%{s | pending: nil}, {:reveal, p, object.card.name, :hand})
          {moved, s} = State.move(s, p, :hand, card, :library)
          to_bottom(s, p, [moved.id])

        :exile ->
          # "Or a card from their graveyard".
          zone = if Enum.any?(State.hand(s, p), &(&1.id == card)), do: :hand, else: :graveyard
          {exiled, s} = State.move(%{s | pending: nil}, p, zone, card, :exile)
          kind = if zone == :hand, do: :exile_from_hand, else: :exile_from_graveyard

          s =
            s
            |> State.event({kind, p, exiled.card.name})
            |> State.event({:exiled_card, p, exiled.id})

          # 607.2a: "the exiled card" of the ability's source.
          case spell.ability do
            %{source: source} when source != nil ->
              State.link_exile(s, source, p, exiled.id, false)

            _ ->
              s
          end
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

  # "Up to three times".
  def apply(
        %State{pending: {:resolving, id, {:may, p, [{:pay_mana_times, cost, n}], then, _}, rest}} =
          s,
        :yes
      ),
      do: %{s | pending: {:resolving, id, {:pay_times, p, cost, then, {:most, n}}, rest}}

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
    rest = sacrificed(rest, s, object)
    %{s | pending: nil} |> State.sacrifice(p, object) |> run(spell, rest)
  end

  def apply(%State{pending: {:resolving, id, {:evidence_x, p, sum}, rest}} = s, choice) do
    spell = Enum.find(s.stack, &(&1.id == id))
    s = %{s | pending: nil}

    case choice do
      :done ->
        s
        |> State.update_spell(id, &%{&1 | x: sum})
        |> State.event({:collects_evidence, p})
        |> run(%{spell | x: sum}, rest)

      {:exile, c} ->
        card = Enum.find(State.player(s, p).graveyard, &(&1.id == c))
        {_, s} = State.move(s, p, :graveyard, c, :exile)
        sum = sum + Card.mana_value(card.card)
        s = %{s | pending: {:resolving, id, {:evidence_x, p, sum}, rest}}
        # (With no more cards there's no more to choose.)
        if decision(s).options in [[], [:done]], do: __MODULE__.apply(s, :done), else: s
    end
  end

  def apply(
        %State{pending: {:resolving, id, collecting, rest}} = s,
        {:exile, c}
      )
      when elem(collecting, 0) == :collect_evidence do
    p = elem(collecting, 1)
    left = elem(collecting, 2)
    spell = Enum.find(s.stack, &(&1.id == id))
    card = Enum.find(State.player(s, p).graveyard, &(&1.id == c))
    {_, s} = State.move(%{s | pending: nil}, p, :graveyard, c, :exile)
    left = left - Card.mana_value(card.card)

    if left > 0,
      do: %{s | pending: {:resolving, id, put_elem(collecting, 2, left), rest}},
      else: s |> State.event({:collects_evidence, p}) |> run(spell, rest)
  end

  def apply(
        %State{pending: {:resolving, id, {:remove_counter_each, p, kind, n, r, chosen}, rest}} =
          s,
        {:remove_counter, o}
      ) do
    spell = Enum.find(s.stack, &(&1.id == id))
    s = Doppelgang.Activation.remove_counters(%{s | pending: nil}, o, kind, 1)

    if n > 1,
      do: %{
        s
        | pending: {:resolving, id, {:remove_counter_each, p, kind, n - 1, r, [o | chosen]}, rest}
      },
      else: run(s, spell, rest)
  end

  # Where each of any number of cards searched for goes.
  defp one_of({:any, to}), do: to
  defp one_of({:up_to, _n, to}), do: to
  defp one_of(to), do: to

  # "X is that creature's power", "if the sacrificed creature was a Hamster": what's done after,
  # with the sacrificed permanent's characteristics as it last existed.
  defp sacrificed({:amount, :sacrificed_power}, s, o), do: max(Characteristics.power(s, o), 0)

  # (By itself or in a sum, "1 plus the sacrificed creature's mana value".)
  defp sacrificed(:sacrificed_mana_value, s, o), do: Target.mana_value(s, o)

  defp sacrificed({:if, {:sacrificed_was, filter}, then, otherwise}, s, o) do
    held = if Target.matches?(s, o, {:permanent, [filter]}, o.controller), do: :kept, else: :never
    {:if, held, sacrificed(then, s, o), sacrificed(otherwise, s, o)}
  end

  defp sacrificed(t, s, o) when is_tuple(t),
    do: t |> Tuple.to_list() |> sacrificed(s, o) |> List.to_tuple()

  defp sacrificed(list, s, o) when is_list(list), do: Enum.map(list, &sacrificed(&1, s, o))

  defp sacrificed(map, s, o) when is_map(map) and not is_struct(map),
    do: Map.new(map, fn {k, v} -> {k, sacrificed(v, s, o)} end)

  defp sacrificed(term, _s, _o), do: term

  defp chosen(:chosen, quality), do: quality

  # "Creatures of the chosen type", the creature type chosen as it resolves.
  defp chosen(:chosen_type, quality), do: {:subtypes, [quality]}

  defp chosen(t, quality) when is_tuple(t),
    do: t |> Tuple.to_list() |> chosen(quality) |> List.to_tuple()

  defp chosen(l, quality) when is_list(l), do: Enum.map(l, &chosen(&1, quality))

  defp chosen(m, quality) when is_map(m) and not is_struct(m),
    do: Map.new(m, fn {k, v} -> {k, chosen(v, quality)} end)

  defp chosen(x, _quality), do: x

  # Conditions as a spell or ability resolves: "if this spell was kicked" (702.33d), "if it
  # was bargained" (702.166b), and the game's (`Doppelgang.Condition`).
  # The ability of a kicked permanent sees its source's kicker, as it last existed if it
  # has left (608.2h).
  defp beaten?(_s, nil), do: true

  defp beaten?(s, o) do
    not Characteristics.has?(s, o, :indestructible) and
      (o.deathtouched or o.damage >= Characteristics.toughness(s, o))
  end

  defp holds?(s, %{ability: %{source: source}}, :kicked) do
    case known(s, source) do
      %{kicked: kicked} -> kicked
      nil -> false
    end
  end

  # Of a permanent, whether its spell was bargained (702.166c).
  defp holds?(s, %{ability: %{source: source}}, :bargained),
    do: match?(%{bargained: true}, known(s, source))

  defp holds?(s, spell, {:amount_at_least, a, b}),
    do: amounts(s, spell, a) >= amounts(s, spell, b)

  defp holds?(_s, spell, :kicked), do: spell.kicked

  # 702.33b: of the spell itself, whose ability triggered as it was cast.
  defp holds?(s, %{ability: %{source: source}} = spell, {:kicked_with, _} = condition) do
    source = Enum.find(s.stack, &(&1.id == source)) || known(s, source)
    Condition.holds?(s, condition, spell.controller, source)
  end

  defp holds?(_s, spell, :bargained), do: spell.bargained
  # (Of a permanent's ability: of its source, as it last existed.)
  defp holds?(s, %{ability: %{source: source}}, :gifted),
    do: match?(%{gifted: true}, known(s, source))

  defp holds?(_s, spell, :gifted), do: spell.gifted
  defp holds?(_s, spell, :cast_from_graveyard), do: spell.cast_from == :graveyard

  # Known when what it's a condition for was put off (`sacrificed/3`).
  defp holds?(_s, _spell, :kept), do: true
  defp holds?(_s, _spell, :never), do: false

  defp holds?(s, spell, {:not, condition}), do: not holds?(s, spell, condition)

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
  defp holds?(_s, spell, :cast_from_exile), do: spell.cast_from == :exile

  # "If it's a land card": the card this ability put into a graveyard.
  defp holds?(s, spell, {:moved_is, kind}) do
    Enum.find_value(events_of(s, spell), false, fn
      {:moved_card, name} -> card_kind?(Card.get_any(name), kind)
      _ -> nil
    end)
  end

  # "If it's a creature": the target, as it is now; "if it's a Saga", the token just
  # created.
  defp holds?(s, spell, {:target_is, which, type}) do
    target =
      case which do
        :token ->
          Enum.find_value(s.events, fn
            {:create_token, _, _, id} -> id
            _ -> nil
          end)

        :attached ->
          spell.ability && attached_to(s, spell.ability.source)

        :entered ->
          with %{id: id} <- entered(s, spell), do: id

        i ->
          case Enum.at(spell.targets, i) do
            {:permanent, id} -> id
            # A card returned from a graveyard: the card it was there.
            {:card, id} -> {:card, id}
            _ -> nil
          end
      end

    object =
      case target do
        {:card, id} -> get_in(s.last_known, [id, :object])
        id when is_integer(id) -> State.permanent(s, id)
        _ -> nil
      end

    case object do
      %Object{} = o ->
        case type do
          {:colour, colour} -> colour in Characteristics.colours(s, o)
          {:subtype, subtype} -> subtype in Characteristics.subtypes(s, o)
          types when is_list(types) -> types -- Characteristics.types(s, o) == []
          type -> type in Characteristics.types(s, o)
        end

      _ ->
        false
    end
  end

  # "If target player has exactly 10 life": the player targeted, as the spell resolves.
  # "If you control a Villain with greater mana value than that creature", a target.
  defp holds?(s, spell, {:control_more_mana_value, requirement, i}) do
    with {:permanent, id} <- Enum.at(spell.targets, i),
         %{} = target <- State.permanent(s, id) do
      value = Target.mana_value(s, target)
      source = spell.ability && spell.ability.source

      Enum.any?(
        s.battlefield,
        &(&1.controller == spell.controller and Target.mana_value(s, &1) > value and
            Target.matches?(s, &1, requirement, spell.controller, source))
      )
    else
      _ -> false
    end
  end

  # "If it's an artifact card": the card being looked at.
  # Of the cards revealed as it resolves (`{:reveal_cards, ...}`), one there is such a card.
  defp holds?(s, spell, {:revealed_is, filters}) do
    shown = revealed_cards(s, spell, :found) ++ revealed_from_hand(s, spell)

    Enum.any?(shown, fn {_, o} ->
      Enum.all?(filters, &Target.card_holds?(o.card, &1))
    end)
  end

  defp holds?(s, spell, {:looked_is, type}) do
    case State.player(s, spell.controller).library do
      [%{card: card} | _] -> type in card.types
      [] -> false
    end
  end

  # What this effect put onto the battlefield entered under its controller's control.
  defp holds?(s, spell, :entered_yours),
    do: match?(%{controller: p} when p == spell.controller, entered(s, spell))

  # 122.1f: the poison counters the controller of a target has (a spell's, as it's countered).
  defp holds?(s, spell, {:poison_at_least, {:controller_of, i}, n}) do
    controller =
      case Enum.at(spell.targets, i) do
        {:spell, id} -> Enum.find_value(s.stack, &(&1.id == id && &1.controller))
        {:permanent, id} -> with %{controller: p} <- State.permanent(s, id), do: p
        _ -> nil
      end

    controller != nil and State.player(s, controller).poison >= n
  end

  # "If no other creature has greater power": than the creature targeted.
  defp holds?(s, spell, {:target_greatest_power, i}) do
    with {:permanent, id} <- Enum.at(spell.targets, i),
         %{} = target <- State.permanent(s, id) do
      power = Characteristics.power(s, target)
      Enum.all?(Characteristics.creatures(s), &(Characteristics.power(s, &1) <= power))
    else
      _ -> false
    end
  end

  # "If they lost life this turn": the player targeted.
  defp holds?(s, spell, {:lost_life, i}) do
    case Enum.at(spell.targets, i) do
      {:player, p} -> State.lost_life?(s, p)
      _ -> false
    end
  end

  defp holds?(s, spell, {:life_is, i, n}) do
    case Enum.at(spell.targets, i) do
      {:player, p} -> State.player(s, p).life == n
      _ -> false
    end
  end

  # "If it was attacking": the object the ability triggered on, as it last existed (608.2h).
  defp holds?(s, spell, :was_attacking) do
    id = spell.ability && Map.get(spell.ability, :subject)

    case {State.permanent(s, id), s.last_known} do
      {nil, %{^id => %{attacking: attacking}}} -> attacking
      _ -> id in s.attackers
    end
  end

  # "If it was an artifact": the target, as it last existed on the battlefield (608.2h).
  # 701.30d: "if you win", the clash it just had.
  defp holds?(s, spell, {:clash, :won}) do
    Enum.find_value(events_of(s, spell), fn
      {:clash, _, won?} -> {won?}
      _ -> nil
    end) == {true}
  end

  # 705.2: "if you lose the flip", the one it just flipped.
  defp holds?(s, spell, {:flip, result}) do
    Enum.find_value(events_of(s, spell), fn
      {:coin_flip, _, flip} -> {flip}
      _ -> nil
    end) == {result}
  end

  # "If its mana value is less than or equal to ...", of a target, or of what this spell or
  # ability put onto the battlefield.
  defp holds?(s, spell, {:mana_value_at_most, :entered, amount}) do
    case entered(s, spell) do
      %Object{} = o -> Target.mana_value(s, o) <= amount(s, spell, amount)
      _ -> false
    end
  end

  defp holds?(s, spell, {:mana_value_at_most, i, amount}),
    do: amount(s, spell, {:mana_value, i}) <= amount(s, spell, amount)

  defp holds?(s, spell, {:target_was, i, type}) do
    with {kind, id} when kind in [:permanent, :card] <- Enum.at(spell.targets, i),
         %Object{} = o <- known(s, id),
         do: type_was?(Characteristics.types(s, o), type),
         else: (_ -> false)
  end

  # "If it has mana value 2 or less" (`:now`), "if you controlled that permanent" (`:was`, as
  # it last existed, 608.2h): the target fits.
  # (Or the object that triggered the ability, `i` being `:subject`: a permanent or a spell.)
  defp holds?(s, spell, {:target_fits, tense, i, filter}) do
    source = spell.ability && spell.ability.source
    filters = List.wrap(filter)

    id =
      case i do
        :subject ->
          spell.ability && Map.get(spell.ability, :subject)

        :entered ->
          with %{id: id} <- entered(s, spell), do: id

        i ->
          with(
            {kind, id} when kind in [:permanent, :card, :spell] <- Enum.at(spell.targets, i),
            do: id
          )
      end

    on_stack = Enum.find(s.stack, &(&1.id == id and &1.ability == nil))

    case on_stack || (is_integer(id) && (known(s, id) || card_anywhere(s, id))) do
      %Object{} = o when on_stack != nil ->
        Target.spell?(o, filters, spell.controller, s)

      %Object{} = o ->
        # 506.4: whether it was attacking is known of it as it left.
        was = if tense == :was and State.permanent(s, id) == nil, do: s.last_known[id]

        Enum.all?(filters, fn
          :attacking when was != nil -> was.attacking
          filter -> Target.matches?(s, o, {:permanent, [filter]}, spell.controller, source)
        end)

      _ ->
        false
    end
  end

  # "If a permanent was returned this way": the target left the battlefield for a hand.
  defp holds?(s, spell, {:left_for, i, zone}) do
    case Enum.at(spell.targets, i) do
      {:permanent, id} -> Enum.any?(s.events, &match?({:leaves, _, _, ^id, ^zone}, &1))
      _ -> false
    end
  end

  # "If a player is dealt damage this way": the target is a player, dealt some.
  defp holds?(s, spell, {:player_damaged, i}) do
    target = Enum.at(spell.targets, i)
    match?({:player, _}, target) and damaged_now?(s, spell, target)
  end

  # "A creature dealt damage this way": the target was dealt some, not all of it prevented.
  defp holds?(s, spell, {:damaged, i}), do: damaged_now?(s, spell, Enum.at(spell.targets, i))

  # "If a creature is destroyed this way": the target was (701.8).
  defp holds?(s, spell, {:resolved_times, n}),
    do: Enum.count(s.activated, &(&1 == resolved_key(spell))) == n

  defp holds?(s, spell, {:destroyed, i}) do
    case Enum.at(spell.targets, i) do
      {:permanent, id} -> Enum.any?(s.events, &(&1 == {:destroyed, id}))
      _ -> false
    end
  end

  # "If they do": something of this kind happened as the spell or ability resolved.
  defp holds?(s, spell, :put_from_hand_this_way),
    do: Enum.any?(events_of(s, spell), &match?({:put_from_hand, _, _}, &1))

  # "Wins the fight": the other creature is dealt lethal damage in it, and this one isn't
  # (704.5g-h, as seen just after the damage).
  defp holds?(s, spell, {:won_fight, i, j}) do
    [mine, other] = for k <- [i, j], do: Enum.at(spell.targets, k)
    beaten? = fn {:permanent, id} -> beaten?(s, State.permanent(s, id)) end

    Enum.any?(events_of(s, spell), &(elem(&1, 0) == :dealt_damage)) and beaten?.(other) and
      not beaten?.(mine)
  end

  defp holds?(s, spell, {:top_card_fits, filters}) do
    case State.player(s, spell.controller).library do
      [top | _] -> fits_card?(top, filters)
      [] -> false
    end
  end

  # "If you put a Cave onto the battlefield this way."
  defp holds?(s, spell, {:entered_this_way, filters}) do
    Enum.any?(this_way(s, spell), fn
      {kind, _p, name, _id} when kind in [:put_onto_battlefield, :enters] ->
        Enum.all?(filters, &Target.card_holds?(Card.get_any(name), &1))

      _ ->
        false
    end)
  end

  defp holds?(s, spell, {:event_now, kind}),
    do: Enum.any?(events_of(s, spell), &(elem(&1, 0) == kind))

  # "If the exiled card is a land card": the card this spell or ability exiled.
  defp holds?(s, spell, {:exiled_is, type}) do
    case exiled_now(s, spell) do
      {owner, id} ->
        Enum.any?(State.player(s, owner).exile, &(&1.id == id and card_kind?(&1.card, type)))

      nil ->
        false
    end
  end

  # 706.3: the die rolled.
  defp holds?(_s, spell, {:result_between, n, m}), do: (spell.x || 0) in n..m//1

  # 701.4a: an Elf to behold there, that they control or have in hand (it's shown, no more).
  # Of what was sacrificed to cast the spell.
  defp holds?(_s, spell, {:cost_sacrificed_was, {:subtype, subtype}}),
    do: subtype in spell.sacrificed_subtypes

  # 122.6: counters of the kind put on n different permanents since it began to resolve.
  defp holds?(s, spell, {:put_on_this_way, kind, n}) do
    put = for {:counters, id, ^kind, k, _} <- this_way(s, spell), k > 0, uniq: true, do: id
    length(put) >= n
  end

  defp holds?(s, spell, {:can_behold, subtype}),
    do: Casting.beholdable(s, spell.controller, {:behold, subtype}) != []

  # "If you sacrificed a Klingon this way", to pay for the ability: the first thing sacrificed
  # after it was activated.
  defp holds?(s, spell, {:sacrificed_as_cost, requirement}) do
    case s.last_known[sacrificed_for(s, spell)] do
      %{object: o} -> Target.matches?(s, o, requirement, spell.controller)
      _ -> false
    end
  end

  # Whether something it put onto the battlefield, or made, is one of these.
  defp holds?(s, spell, {:made_fits, {kind, [{:ids, :entered} | filters]}}) do
    ids =
      for event <- events_of(s, spell),
          elem(event, 0) in [:put_onto_battlefield, :create_token],
          do: elem(event, tuple_size(event) - 1)

    Enum.any?(
      s.battlefield,
      &(&1.id in ids and Target.matches?(s, &1, {kind, filters}, spell.controller))
    )
  end

  # "If the card's mana value is 1 or less": the one it exiled.
  defp holds?(s, spell, {:exiled_this_way_at_most, n}) do
    case cards_exiled_this_way(s, spell, :any) do
      [%{card: card} | _] -> Card.mana_value(card) <= n
      [] -> false
    end
  end

  defp holds?(s, spell, {:happened_this_way, events, n}),
    do: amount(s, spell, {:this_way, events}) >= n

  defp holds?(s, spell, {:all_of, conditions}), do: Enum.all?(conditions, &holds?(s, spell, &1))

  # "If you control a Squirrel or returned a Squirrel card to your hand this way": either,
  # one of which is about what this spell or ability did.
  defp holds?(s, spell, {:any_of, conditions}), do: Enum.any?(conditions, &holds?(s, spell, &1))

  # "If you put a Town card into your hand this way".
  defp holds?(s, spell, {:put_this_way, :hand, []}),
    do:
      match?({:took, _, n} when n > 0, Enum.find(s.events, &match?({:took, _, _}, &1))) or
        Enum.any?(events_of(s, spell), &match?({:search_to_hand, _, _}, &1))

  defp holds?(s, spell, {:put_this_way, :hand, filters}) do
    Enum.any?(events_of(s, spell), fn
      {:return_from_graveyard, _, name} ->
        Enum.all?(filters, &Target.card_holds?(Card.get_any(name), &1))

      _ ->
        false
    end)
  end

  defp holds?(s, spell, {:put_this_way, :graveyard, filters}),
    do: put_in_graveyard(s, spell, filters) != nil

  # "If at least one creature card was exiled this way".
  defp holds?(s, spell, {:milled_any, kind}),
    do: Enum.any?(milled_cards(s, spell), &card_kind?(&1.card, kind))

  defp holds?(s, spell, {:exiled_any, {:not, type}}) do
    Enum.any?(exiled_since(s, spell), fn {owner, id} ->
      Enum.any?(State.player(s, owner).exile, &(&1.id == id and type not in &1.card.types))
    end)
  end

  defp holds?(s, spell, {:exiled_any, type}) do
    Enum.any?(exiled_since(s, spell), fn {owner, id} ->
      Enum.any?(State.player(s, owner).exile, &(&1.id == id and type in &1.card.types))
    end)
  end

  # "If you control a white permanent other than that creature or ~."
  defp holds?(s, spell, {:control, {:permanent, [:another, {:not_target, _} = other | filters]}}) do
    others = {:permanent, [:another, amounts(s, spell, other) | filters]}
    holds?(s, spell, {:control, others})
  end

  # "If another creature died this turn": another than the target.
  defp holds?(
         s,
         spell,
         {:happened, [{event, {kind, [{:not_target, _} = but | filters]}, opts}], n}
       ) do
    others = {kind, [amounts(s, spell, but) | filters]}
    Condition.holds?(s, {:happened, [{event, others, opts}], n}, spell.controller, spell)
  end

  # Of what this effect put onto the battlefield, as it is.
  defp holds?(s, spell, {:entered_fits, filters}) do
    case entered(s, spell) do
      %Object{} = o -> Target.matches?(s, o, {:permanent, filters}, spell.controller)
      _ -> false
    end
  end

  # "If it's the first instant spell, the first sorcery spell, or ... you've cast this turn": the spell
  # that triggered the ability is of one of these kinds, and the first of it.
  defp holds?(s, spell, {:first_cast_of, _} = condition),
    do:
      Triggers.condition_holds?(
        s,
        Map.merge(spell.ability, %{condition: condition, controller: spell.controller})
      )

  # "If the discarded card wasn't a land card": the first card its caster discarded after they
  # began to cast it (601.2h: as they paid its costs).
  defp holds?(s, spell, {:discarded_to_cast, filters}) do
    s.events
    |> Enum.take_while(&(not match?({:cast, _, _, id} when id == spell.id, &1)))
    |> Enum.reverse()
    |> Enum.find_value(false, fn
      {:discard, p, name, _} when p == spell.controller -> {:it, name}
      _ -> nil
    end)
    |> case do
      {:it, name} -> Enum.all?(filters, &Target.card_holds?(Card.get_any(name), &1))
      _ -> false
    end
  end

  # "If two nonland cards that share a color were milled this way": some colour (or card
  # type) is shared by `n` or more of the cards milled since the latest pass.
  defp holds?(s, spell, {:milled_share, n, filter, attribute}) do
    cards =
      s
      |> milled_since(spell)
      |> Enum.map(& &1.card)
      |> Enum.filter(&milled_filter?(&1, filter))

    attributes =
      case attribute do
        :colour -> Enum.flat_map(cards, &Enum.uniq(Card.colours(&1)))
        :card_type -> Enum.flat_map(cards, &Enum.uniq(&1.types))
      end

    attributes |> Enum.frequencies() |> Enum.any?(fn {_, count} -> count >= n end)
  end

  # Morbid and other conditions on the game (`Doppelgang.Condition`).
  # "If there are four or more chorus counters on ~", "if this creature's sneak cost was
  # paid": an ability's source, as it last existed if it has left (608.2h).
  defp holds?(s, %{ability: %{source: source}} = spell, condition)
       when is_integer(source) and is_tuple(condition) do
    if source_condition?(condition),
      do: source_holds?(s, spell, source, condition),
      else: Condition.holds?(s, condition, spell.controller, spell)
  end

  # "If it's renowned", "if its power is 4 or greater" in an instant or sorcery: the permanent it
  # targets first, as the spell itself is no such thing.
  defp holds?(s, %{ability: nil, card: %{types: types}} = spell, {:source_is, state} = condition)
       when is_tuple(state) or state in [:renowned, :monstrous, :suspected, :attacked] do
    target =
      Enum.find_value(spell.targets, &with({:permanent, id} <- &1, do: id, else: (_ -> nil)))

    if Enum.any?(types, &(&1 in [:instant, :sorcery])) and target != nil and
         not match?({:cast_from, _}, state),
       do: source_holds?(s, spell, target, condition),
       else: Condition.holds?(s, condition, spell.controller, spell)
  end

  defp holds?(s, spell, condition),
    do: Condition.holds?(s, condition, spell.controller, spell)

  defp source_condition?({:not, condition}), do: source_condition?(condition)
  defp source_condition?(condition) when is_atom(condition), do: false

  defp source_condition?(condition),
    do:
      elem(condition, 0) in [
        :counters_at_least,
        :counters_parity,
        :paid,
        :source_subtype,
        :source_is,
        :class_level_between
      ]

  defp source_holds?(s, spell, source, condition) do
    case known(s, source) do
      nil -> false
      object -> Condition.holds?(s, condition, spell.controller, object)
    end
  end

  # A permanent, or as it last existed on the battlefield if it has left (608.2h).
  # The cards in `p`'s hand they may discard: any, or a card of that type ("discard a
  # creature card").
  defp turns_face_up?(s, %{card: %{face_down: true, original: %Card{} = card}} = o),
    do:
      not Enum.any?(card.types, &(&1 in [:instant, :sorcery])) and
        Doppelgang.Casting.may_turn_face_up?(s, o)

  defp turns_face_up?(_s, _object), do: false

  # The card an ability's source became as it left the battlefield (400.7).
  defp source_card(s, source) do
    case s.last_known[source] do
      %{id: id} -> id
      _ -> source
    end
  end

  defp evidence_choice(s, p, left, source) do
    but = source && source_card(s, source)

    %Decision{
      player: p,
      kind: :collect_evidence,
      options: for(c <- State.player(s, p).graveyard, c.id != but, do: {:exile, c.id}),
      context: %{left: left}
    }
  end

  defp discardable(s, p, {:library_bottom, kind}), do: discardable(s, p, kind)
  defp discardable(s, p, :any), do: State.hand(s, p)
  defp discardable(s, p, kind), do: Enum.filter(State.hand(s, p), &card_kind?(&1.card, kind))

  # A card of that type (and mana value at most `max`) to put from the hand.
  defp puttable?(card, {type, max}),
    do: card_kind?(card, type) and (max == nil or Card.mana_value(card) <= max)

  defp type_was?(types, :permanent),
    do: Enum.any?(types, &(&1 in [:artifact, :creature, :enchantment, :land, :planeswalker]))

  defp type_was?(types, type), do: type in types

  # A card in some zone other than the battlefield and the stack.
  defp card_anywhere(s, id) do
    with {owner, zone} when zone in [:graveyard, :exile, :hand] <- State.locate(s, id),
         do: Enum.find(Map.fetch!(State.player(s, owner), zone), &(&1.id == id)),
         else: (_ -> nil)
  end

  defp known(s, id) do
    State.permanent(s, id) ||
      case s.last_known do
        %{^id => %{object: o}} -> o
        _ -> nil
      end
  end

  # 614.1a: "If an effect causes you to discard a card, discard it, but you may put it on top of your
  # library instead of into your graveyard": asked before anything else happens (`discard/3`).
  defp run(%{on_top_for_now: [{p, card} | more]} = s, spell, rest) do
    choice = {:discarded_to, p, card}
    s = %{s | on_top_for_now: more}
    %{s | pending: {:resolving, spell.id, choice, rest}, priority: nil}
  end

  # A spell that cast a card as its last act has left the stack already (`{:cast_card, ...}`).
  defp run(s, spell, []) do
    s = if s.hiding, do: %{s | hiding: nil}, else: s
    if Enum.any?(s.stack, &(&1.id == spell.id)), do: finish(s, spell), else: s
  end

  # "... If you do, draw a card and repeat this process" (`{:process, effects}`, `:again` in them
  # being all of it once more): what it does uses something up each time (a card in hand).
  # "..., then .... If the exiled card is a land card, repeat this process" (`{:repeat,
  # condition, effects}`): the effects, then again if the condition holds of that pass. A
  # pass begins with `{:repeat, id}`: "the exiled card" is one exiled since.
  # What's done before going again, if anything, is `first` ("put a loyalty counter on ~ and
  # repeat this process").
  defp run(s, spell, [{:process, effects} | rest]) do
    s = State.event(s, {:repeat, spell.id})
    run(s, spell, again(effects, {:process, effects}) ++ rest)
  end

  # "Its controller may pay 1 life. If they do, they draw a card": that player's to choose, and what
  # follows is theirs.
  defp run(s, spell, [{:by, who, {:may, :you, action, then, otherwise}} | rest]) do
    case who(s, spell, who) do
      nil ->
        run(s, spell, rest)

      p ->
        theirs = fn effects -> for effect <- effects, do: {:by, {:player, p}, effect} end
        run(s, spell, [{:may, {:player, p}, action, theirs.(then), theirs.(otherwise)} | rest])
    end
  end

  # "Put a stun counter on one of them": the one of those targets, still legal (608.2b), that the
  # controller chooses.
  defp run(s, spell, [{:one_of_targets, indices, effect} | rest]) do
    ids =
      for i <- indices,
          {:permanent, id} = target <- [Enum.at(spell.targets, i)],
          legal_target?(s, spell, i, target),
          do: id

    case ids do
      [] ->
        run(s, spell, rest)

      ids ->
        chosen = {:each_chosen, {1, 1}, {:permanent, [{:ids, ids}]}, [effect]}
        run(s, spell, [chosen | rest])
    end
  end

  defp run(s, spell, [{:repeat, condition, effects} | rest]),
    do: run(s, spell, [{:repeat, condition, effects, []} | rest])

  defp run(s, spell, [{:repeat, condition, effects, first} | rest]) do
    s = State.event(s, {:repeat, spell.id})
    run(s, spell, effects ++ [{:repeat_check, condition, effects, first} | rest])
  end

  # "You may repeat this process any number of times" (`{:repeat_may, effects, n}`): the
  # effects, then their controller's choice to go again, at most `n` passes more.
  defp run(s, spell, [{:repeat_may, effects, n} | rest]) do
    again =
      if n > 1,
        do: [{:may, :you, [], [{:repeat_may, effects, n - 1}], []}],
        else: []

    run(s, spell, effects ++ again ++ rest)
  end

  defp run(s, spell, [{:repeat_check, condition, effects, first} | rest]) do
    if holds?(s, spell, condition),
      do: run(s, spell, first ++ [{:repeat, condition, effects, first} | rest]),
      else: run(s, spell, rest)
  end

  # 727: the game restarts (`Doppelgang.Restart`); the instructions after this one are followed once the
  # new game's opening hands are settled, as the last thing before its first turn (727.5, `continue/1`).
  defp run(s, spell, [{:restart_game, leaving} | rest]) do
    kept =
      for {owner, id} <-
            get_in(s.exiled_by, [spell.ability && spell.ability.source, :cards]) || [],
          leaving != nil,
          %{card: card} <- [in_exile(s, owner, id)],
          Enum.all?(leaving, &Target.card_holds?(card, &1)),
          do: {owner, id}

    Doppelgang.Restart.game(s, spell, kept, rest)
  end

  # 723.1: "end the turn": every spell and ability on the stack is exiled (a copy or ability
  # simply ceases to exist), the rest of the instructions aren't followed, and the turn
  # goes to its cleanup step (`Doppelgang.Turn.end_the_turn/1`).
  defp run(s, _spell, [{:end_turn} | _rest]) do
    s =
      Enum.reduce(s.stack, s, fn object, s ->
        if object.ability != nil or object.copy,
          do: %{s | stack: Enum.reject(s.stack, &(&1.id == object.id))},
          else: s |> State.move(object.owner, :stack, object.id, :exile) |> elem(1)
      end)

    Turn.end_the_turn(s)
  end

  # "~ deals 4 damage to any target and 3 damage to each of up to two other targets": the
  # `n` damage effects that follow are one instruction, dealt all at once (120.3), so its
  # source's lifelink sees the total (702.15b).
  defp run(s, spell, [{:at_once, n} | rest]) do
    s = %{s | moment: s.moment + 1}
    {instruction, rest} = Enum.split(rest, n)
    dealt = Enum.flat_map(instruction, &dealt(s, spell, amounts(s, spell, &1)))
    run(Damage.deal_all(s, dealt, :damage), spell, rest)
  end

  # "Return up to two target creatures to their owners' hands": all at once, so each sees the others
  # go with it (603.10a).
  defp run(s, spell, [{verb, i}, {verb, j} | _] = effects)
       when verb in [:destroy, :exile, :return_to_hand] and is_integer(i) and is_integer(j) do
    {together, rest} = Enum.split_while(effects, &match?({^verb, k} when is_integer(k), &1))

    together
    |> Enum.reduce(%{s | moment: s.moment + 1}, &effect(&2, &1, spell))
    |> run(spell, rest)
  end

  # 120.1, 609.7: "Ninja's Kunai deals 3 damage to any target", of an ability it grants, or "it
  # deals 1 damage", of what triggered the ability: that object is the source of the damage of
  # the effect that follows, as it last existed if it has left (`Doppelgang.Damage`).
  defp run(s, spell, [{:dealt_by, what}, effect | rest]) do
    dealer =
      case what do
        :granter -> Map.get(spell.ability, :from)
        :subject -> spell.ability.subject
        :attached -> attached_to(s, spell.ability.source)
        i -> with {:permanent, id} <- Enum.at(spell.targets, i), do: id
      end

    # (A spell's targets are still its own.)
    ability =
      spell.ability ||
        %{
          source: spell.id,
          targets: for({_, i} <- Enum.with_index(spell.targets), do: Target.requirement(spell, i))
        }

    by = %{spell | ability: Map.put(ability, :dealer, dealer)}
    s = %{s | moment: s.moment + 1}
    s |> effect(amounts(s, spell, effect), by) |> run(spell, rest)
  end

  # "Mill three cards. When you do, ...": not if the library has fewer (701.17b).
  defp run(s, spell, [{:mill, n, :you} = mill, {:reflexive, _} = when_done | rest])
       when is_integer(n) do
    milled? = length(State.player(s, spell.controller).library) >= n
    s |> effect(mill, spell) |> run(spell, if(milled?, do: [when_done | rest], else: rest))
  end

  # "Proliferate X times".
  defp run(s, spell, [{:times, _, effects} = times | rest]) do
    {:times, n, _} = amounts(s, spell, times)
    run(s, spell, List.flatten(List.duplicate(effects, max(n, 0))) ++ rest)
  end

  # 701.30a-d: each player reveals the top card of their library, then puts it back or on the bottom
  # (`{:clash, :put_back, who}`). The one who clashes wins if their card's mana value is the greater.
  defp run(s, spell, [{:clash} | rest]) do
    p = spell.controller

    value = fn q ->
      case State.player(s, q).library do
        [o | _] -> Card.mana_value(o.card)
        [] -> -1
      end
    end

    won? = Enum.all?(s.order, &(&1 == p or value.(&1) < value.(p)))

    s =
      Enum.reduce(s.order, s, fn q, s ->
        case State.player(s, q).library do
          [o | _] -> State.event(s, {:reveal, q, o.card.name, :library})
          [] -> s
        end
      end)

    s
    |> State.event({:clash, p, won?})
    |> run(spell, [{:clash, :put_back, :you}, {:clash, :put_back, :each_opponent} | rest])
  end

  # "Flip a coin until you lose a flip": X is how many were won.
  defp run(s, spell, [{:flip_until_lost} | rest]) do
    {won, s} = flip_until_lost(s, spell, 0)
    run_chosen(s, spell.id, won, rest)
  end

  # 706.2: roll a die; the result is the instruction's X ("where X is the result").
  defp run(s, spell, [{:roll, sides} | rest]) do
    # 706.6: "roll that many dice plus one and ignore the lowest roll", for each that says so.
    more =
      for o <- Characteristics.saying(s, :player_has),
          o.controller == spell.controller,
          :extra_die <- o.card.player_has,
          do: 1

    {results, rng} =
      Enum.map_reduce([1 | more], s.rng, fn _, rng -> :rand.uniform_s(sides, rng) end)

    result = Enum.max(results)
    s = State.event(%{s | rng: rng}, {:roll, spell.controller, sides, result})
    run_chosen(s, spell.id, result, rest)
  end

  defp run(s, spell, [{:if, condition, then, otherwise} | rest]) do
    s = Turn.ascend(s)

    effects =
      if holds?(s, spell, condition), do: then, else: otherwise

    run(s, spell, effects ++ rest)
  end

  # "If you didn't put a card into your hand this way, ...": after looking at cards and
  # taking any number of them.

  # "You may [action]. If you do, ... If you don't, ...": its controller's choice, if the
  # action can be done (608.2c-d); if it can't, it isn't done.
  # "Any opponent may ..." (`who` `:opponent`): with two players, the opponent's choice, and
  # they do it.
  defp run(s, spell, [{:may, who, action, then, otherwise} | rest]) do
    s = %{s | moment: s.moment + 1}

    p = who(s, spell, who)

    # What it costs is worked out now ("pay an amount of {E} equal to its mana value").
    if p == nil,
      do: run(s, spell, rest),
      else: may(s, spell, {:may, p, amounts(s, spell, action), then, otherwise}, rest)
  end

  # "Counter that spell or ability": what the ability is about is then the one that targets, if it's still
  # there.
  defp run(s, spell, [{:of_targeting, effects} | rest]) do
    # (`Doppelgang.Triggers` says which.)
    id = Map.get(spell.ability, :targeting)

    if Enum.any?(s.stack, &(&1.id == id)) do
      s = State.update_spell(s, spell.id, &%{&1 | ability: Map.put(&1.ability, :subject, id)})
      spell = Enum.find(s.stack, spell, &(&1.id == spell.id))
      run(s, spell, effects ++ rest)
    else
      run(s, spell, rest)
    end
  end

  # "Remove a bait counter from this Equipment. If you do, ...": what's required is done if
  # it can be (608.2c), and what follows only if it was.
  defp run(s, spell, [{:must, action, then} | rest]) do
    if possible?(s, spell, spell.controller, action),
      do: perform(s, spell, spell.controller, action, then ++ rest),
      else: run(s, spell, rest)
  end

  # "... If you can't, draw a card" (`{:must, action, then, otherwise}`).
  defp run(s, spell, [{:must, action, then, otherwise} | rest]) do
    if possible?(s, spell, spell.controller, action),
      do: perform(s, spell, spell.controller, action, then ++ rest),
      else: run(s, spell, otherwise ++ rest)
  end

  # The action a player chose among several (`{:one_of, actions}`).
  defp run(s, spell, [{:perform, p, action} | rest]), do: perform(s, spell, p, [action], rest)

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

  # 608.2g: a card cast while something resolves is cast then, and what's left of the
  # instructions is followed once it has been (`resume/1`); it's on the stack above what is
  # resolving. (As the last instruction, what resolves leaves the stack first, which comes to
  # the same.)
  defp run(s, spell, [{:cast_card, which, pay} | rest])
       when not (is_tuple(which) and
                   elem(which, 0) in [
                     :from_graveyard,
                     :from_hand,
                     :from_library_top,
                     :exiled_with_source,
                     :from_their_graveyard
                   ]) do
    target = if is_integer(which), do: Enum.at(spell.targets, which)

    case castable_card(s, spell, which, pay, target) do
      nil ->
        run(s, spell, rest)

      {id, [method]} ->
        s = if rest == [], do: s, else: %{s | resume: {spell.id, rest}}
        s = cast_card(%{s | moment: s.moment + 1}, spell, id, method, pay)
        if s.resume != nil and s.pending == nil, do: resume(s), else: s

      # 118.9, 715.3: its caster chooses how to cast it.
      {id, methods} ->
        choices = for method <- methods, do: cast_choice(id, method)
        choice = {:choose_to_cast, spell.controller, choices, pay}
        %{s | pending: {:resolving, spell.id, choice, rest}, priority: nil}
    end
  end

  # The colour of mana is chosen as it's added, before what comes next ("Add two mana in any
  # combination of colors. Draw a card."). With nothing to come, it's left for when it's spent
  # (`Doppelgang.Mana`), which comes to the same.
  defp run(s, spell, [{:add_mana, %{any: n}} | [_ | _] = rest]) do
    one = {:choose_quality, [:W, :U, :B, :R, :G], {:add_mana_of, :chosen, 1}}
    run(s, spell, List.duplicate(one, n) ++ rest)
  end

  defp run(s, spell, [effect | rest]) do
    # Each instruction happens at its own moment (`Doppelgang.State`). The city's blessing
    # comes the moment there are ten permanents (702.131c), between instructions too.
    s = Turn.ascend(%{s | moment: s.moment + 1})

    case asking_of_tokens(s, spell, effect) do
      # 608.2: nobody has priority while a spell resolves.
      {:choice, choice} -> %{s | pending: {:resolving, spell.id, choice, rest}, priority: nil}
      # A choice partway through an effect, after what it has done so far.
      {:choice, choice, s} -> %{s | pending: {:resolving, spell.id, choice, rest}, priority: nil}
      # Instructions to follow in its place, one at a time.
      {:then, effects} -> run(s, spell, effects ++ rest)
      {:then, effects, s} -> run(s, spell, effects ++ rest)
      # The effect counted something, which is the spell's X from here on.
      {:counted, s} -> run(s, Enum.find(s.stack, spell, &(&1.id == spell.id)), rest)
      s -> run(s, spell, if(won?(s), do: [], else: rest))
    end
  end

  # 614.1a: "The first time you would create one or more tokens each turn, you may instead create that
  # many tokens that are copies of equipped creature." (`player_has: :tokens_copy_host`): with such a
  # permanent an effect is tried first, and where it turns out to create tokens (`create_tokens/7`
  # throws), that's asked before it's done again with the answer.
  defp asking_of_tokens(s, spell, {:token_choice, _} = effect), do: effect(s, effect, spell)

  defp asking_of_tokens(s, spell, effect) do
    if s.token_choice == nil and Characteristics.saying(s, :player_has) != [] and
         Enum.any?(s.order, &State.player_has?(s, &1, :tokens_copy_host)) do
      try do
        done_as_said(%{s | token_choice: :ask}, spell, effect)
      catch
        {:ask_tokens, p, source} ->
          after_it = [effect, {:token_choice, nil}]
          copies = [{:token_choice, {:copies, source}} | after_it]
          {:choice, {:may, p, [], copies, [{:token_choice, :plain} | after_it]}, s}
      end
      |> then(fn
        %State{} = s -> %{s | token_choice: nil}
        {kind, s} when is_struct(s, State) -> {kind, %{s | token_choice: nil}}
        {kind, x, %State{token_choice: :ask} = s} -> {kind, x, %{s | token_choice: nil}}
        other -> other
      end)
    else
      done_as_said(s, spell, effect)
    end
  end

  defp done_as_said(s, spell, effect), do: effect(s, amounts(s, spell, effect), spell)

  # The first permanent of `p`'s that has the tokens they create for the first time this turn be copies
  # of what it's attached to, if it's on something.
  defp tokens_copied(s, p) do
    first? = not Enum.any?(State.this_turn(s), &match?({:create_token, ^p, _, _}, &1))

    first? &&
      Enum.find(Characteristics.saying(s, :player_has), fn o ->
        o.controller == p and :tokens_copy_host in o.card.player_has and
          State.permanent(s, o.attached_to) != nil
      end)
  end

  # What a damage effect would deal, to each it's dealt to (608.2b: not an illegal target).
  defp dealt(s, spell, {:damage, n, i}) when is_integer(i) do
    target = Enum.at(spell.targets, i)
    if target != nil and legal_target?(s, spell, i, target), do: [{spell, target, n}], else: []
  end

  defp dealt(s, spell, {:damage, n, :each_opponent}),
    do: for(p <- s.order, p != spell.controller, do: {spell, {:player, p}, n})

  defp dealt(s, spell, {:damage, n, who}) do
    p = who(s, spell, who)
    if p, do: [{spell, {:player, p}, n}], else: []
  end

  defp dealt(s, spell, {:each, requirement, [{:damage, n, :each}]}),
    do: for(o <- each_object(s, with_targets(requirement, spell, s), spell), do: {spell, o, n})

  # Casting a card while an effect resolves (608.2g): a target card, the card just exiled, or a
  # given one; `:free` without paying its mana cost (`:free_transformed` as its other face),
  # `:any_type` spending mana as though it were mana of any type (609.4b), else `:mana_cost`
  # (`pay_as/1`). With nothing to follow it, the effect leaves the stack first (a spell goes to
  # its owner's graveyard as it does), then the card is cast, whoever owns it (108.3); the
  # caster then gets priority.
  defp cast_card(s, spell, id, method, pay) do
    s = if s.resume, do: s, else: finish(s, spell)
    # Its caster activates mana abilities as they pay (601.2g), as a player with priority would.
    s = %{s | pending: nil, priority: spell.controller}

    # How it's paid for, where that isn't as its method says, and what becomes of it.
    pay = said_of_card(pay)

    pays_so? = pay in [:any_type, :free_transformed] or match?({:then_exile, _, _}, pay)
    s = if pays_so?, do: State.update_card(s, id, &%{&1 | pay: pay}), else: s
    Casting.cast_by_effect(s, spell.controller, id, method)
  end

  # What a card cast by an effect has to be: `{:max_mana_value, n, pay}`, `{:fits, filters, pay}`
  # (`Doppelgang.Target.spell?/3`), and of all those cast together `{:total_mana_value, n, pay}`.
  @pay_limits [:max_mana_value, :total_mana_value, :fits]

  defp said_of_card({:way, _method, pay}), do: said_of_card(pay)
  defp said_of_card({kind, _, pay}) when kind in @pay_limits, do: said_of_card(pay)
  defp said_of_card({:then_exile, types, pay}), do: {:then_exile, types, said_of_card(pay)}
  defp said_of_card(pay), do: pay

  @doc """
  Goes on with what a spell or ability was doing when it had a player cast a card (608.2g),
  now that the card has been cast. Nobody has had priority meanwhile.
  """
  def resume(%State{resume: {id, rest}} = s) do
    s = %{s | resume: nil, priority: nil}

    case Enum.find(s.stack, &(&1.id == id)) do
      nil -> s
      spell -> run(s, spell, rest)
    end
  end

  defp won?(s), do: Enum.any?(s.order, &State.player(s, &1).won)

  # The player `who` names: `:you`, `:opponent`, the one the event was about, one targeted, or
  # the controller of something. Nil if there's none.
  defp their_own({kind, filters}) when is_list(filters),
    do: {kind, Enum.uniq([{:controller, :you} | filters])}

  defp their_own(kind), do: {kind, [{:controller, :you}]}

  defp again(:again, process), do: process
  defp again(l, process) when is_list(l), do: Enum.map(l, &again(&1, process))

  defp again(t, process) when is_tuple(t),
    do: t |> Tuple.to_list() |> again(process) |> List.to_tuple()

  defp again(term, _process), do: term

  defp who(s, spell, who) do
    case who do
      {:player, p} ->
        p

      :you ->
        spell.controller

      who when who in [:opponent, :each_opponent] ->
        Enum.find(s.order, &(&1 != spell.controller))

      :event_player ->
        spell.ability.player

      # "Each of that player's opponents": with two players, the other one.
      :event_players_opponent ->
        Enum.find(s.order, &(&1 != spell.ability.player))

      :subject_controller ->
        controller_of(s, spell.ability.subject)

      i when is_integer(i) ->
        with {:player, q} <- Enum.at(spell.targets, i), do: q, else: (_ -> nil)

      # 108.3: the owner of a target.
      {:owner_of, i} ->
        with {:permanent, id} <- Enum.at(spell.targets, i),
             %{owner: p} <- known(s, id),
             do: p,
             else: (_ -> nil)

      # The controller of a target (as it last existed, 400.7), "that creature's controller".
      {:controller_of, i} ->
        with {kind, id} when kind in [:permanent, :spell] <- Enum.at(spell.targets, i),
             do: controller_of(s, id),
             else: (_ -> nil)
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

  defp possible?(s, spell, p, {:one_of, actions}),
    do: Enum.any?(actions, &possible?(s, spell, p, &1))

  defp possible?(s, spell, p, actions) when is_list(actions),
    do: Enum.all?(actions, &possible?(s, spell, p, &1))

  defp possible?(_s, _spell, _p, {:pay_mana, :none}), do: false

  defp possible?(s, spell, p, {:pay_mana, {kind, _, _, _} = cost}) when kind == :plus_for_each,
    do: Mana.affordable?(s, p, unless_cost(s, spell, cost))

  defp possible?(s, spell, p, {:pay_mana, {:for_each, _, _} = cost}),
    do: Mana.affordable?(s, p, unless_cost(s, spell, cost))

  defp possible?(s, _spell, p, {:pay_mana, cost}), do: Mana.affordable?(s, p, cost)

  # 701.67: with artifacts and creatures to tap for its generic mana.
  defp possible?(s, _spell, p, {:pay_waterbend, cost}),
    do: Mana.affordable?(s, p, Mana.reduce_generic(cost, length(waterbenders(s, p))))

  defp possible?(s, _spell, p, {:pay_mana_times, cost}), do: Mana.affordable?(s, p, cost)
  defp possible?(s, _spell, p, {:pay_mana_times, cost, _n}), do: Mana.affordable?(s, p, cost)
  defp possible?(s, _spell, p, {:pay_energy, n}), do: State.player(s, p).energy >= n
  defp possible?(s, _spell, p, {:pay_life, n}), do: State.can_pay_life?(s, p, n)
  defp possible?(_s, _spell, _p, {:take_poison, _n}), do: true
  defp possible?(s, spell, p, {:sacrifice_one, r}), do: sacrificeable_one(s, spell, p, r) != []
  defp possible?(s, _spell, p, {:discard_one, kind}), do: discardable(s, p, kind) != []

  # 701.59a: only with that much mana value in their graveyard.
  defp possible?(s, _spell, p, {:behold, subtype}),
    do: Casting.beholdable(s, p, {:behold, subtype}) != []

  defp possible?(s, _spell, p, {:discard_at_random, n}), do: length(State.hand(s, p)) >= n

  defp possible?(s, _spell, p, {:collect_evidence, :x}),
    do: Enum.any?(State.player(s, p).graveyard, &(Card.mana_value(&1.card) > 0))

  defp possible?(s, spell, p, {:collect_evidence, n, :other}) do
    source = spell.ability.source
    others = for o <- State.player(s, p).graveyard, o.id != source_card(s, source), do: o
    Enum.sum(Enum.map(others, &Card.mana_value(&1.card))) >= n
  end

  defp possible?(s, spell, _p, {:put_exiled_this_way, types}),
    do: cards_exiled_this_way(s, spell, types) != []

  defp possible?(s, _spell, p, {:collect_evidence, n}),
    do: State.player(s, p).graveyard |> Enum.map(&Card.mana_value(&1.card)) |> Enum.sum() >= n

  defp possible?(s, spell, p, {:remove_counter_each, kind, n, r}),
    do: length(with_counter(s, spell, p, kind, r, [])) >= n

  defp possible?(s, spell, p, {:each_chosen, {min, _}, r, _}),
    do: length(choosable(s, spell, p, r)) >= min

  # "Do this only once each turn."
  defp possible?(s, spell, _p, {:only_once, what}),
    do: {:done, spell.ability.source, what} not in s.activated

  # 701.21a: only a permanent they control.
  defp possible?(s, spell, p, {:sacrifice, which}) when which in [:source, :subject],
    do: match?(%{controller: ^p}, State.permanent(s, Map.get(spell.ability || %{}, which)))

  defp possible?(s, spell, _p, {:remove_counters, kind, n, i}) when is_integer(n) do
    permanent =
      case {i, Enum.at(spell.targets, if(is_integer(i), do: i, else: -1))} do
        {:source, _} -> State.permanent(s, spell.ability.source)
        {i, {:permanent, id}} when is_integer(i) -> State.permanent(s, id)
        _ -> nil
      end

    permanent != nil and Map.get(permanent.counters, kind, 0) >= n
  end

  # "If you don't put the card into your hand, you may put it into your graveyard": only a
  # card looked at that's still there.
  defp possible?(s, _spell, p, {:put_rest, _to}), do: them(s, p) != []

  # "You may exile this spell and four cards named ~ from your graveyard": only with so many.
  defp possible?(s, spell, p, {:exile_with_namesakes, n}),
    do: spell.ability == nil and length(namesakes(s, spell, p)) >= n

  # "You may put a land card from among them into your hand": only if one was milled.
  defp possible?(s, _spell, p, {:put_from_among, kinds, _count, _to}),
    do: from_among(s, p, kinds) != []

  defp possible?(s, spell, p, {:forage}), do: forages(s, spell, p) != []

  # 708.8, 701.40g: a permanent card, face down; an instant or sorcery card stays so.
  defp possible?(s, spell, _p, {:turn_face_up, :source}) do
    case State.permanent(s, spell.ability.source) do
      %{} = o -> turns_face_up?(s, o)
      nil -> false
    end
  end

  defp possible?(s, spell, _p, {:turn_face_up, i}) do
    with {:permanent, id} <- Enum.at(spell.targets, i),
         %{} = o <- State.permanent(s, id) do
      turns_face_up?(s, o)
    else
      _ -> false
    end
  end

  defp possible?(s, spell, p, {:put_chosen, requirement, count, _to}) do
    least = with {n, _} when is_integer(n) <- count, do: max(n, 1), else: (_ -> 1)
    length(chosen_cards(s, spell, p, requirement)) >= least
  end

  # "Exile the top creature card of your graveyard": only if there's one.
  defp possible?(s, spell, p, {:each, {zone, types, [:topmost]}, _})
       when zone == :card_in_your_graveyard,
       do: chosen_cards(s, spell, p, {zone, types}) != []

  defp possible?(s, spell, p, {:return_chosen, requirement}),
    do: returnable(s, spell, p, requirement) != []

  # "You may put a creature card from your hand onto the battlefield": only with one there.
  defp possible?(s, _spell, p, {:put_from_hand, type, max, _tapped})
       when max == nil or is_integer(max),
       do: Enum.any?(State.hand(s, p), &puttable?(&1.card, {type, max}))

  # "You may discard a card. When you do, ...": only with a card to discard.
  defp possible?(s, spell, p, {:exile_source_card}),
    do: Enum.any?(State.player(s, p).graveyard, &(&1.id == spell.ability.source))

  defp possible?(s, spell, p, {:cast_among, which, _, pay}),
    do: castable_among(s, spell, p, which, pay) != []

  # (118.12: whoever does it, all of it.)
  defp possible?(s, spell, p, {kind, n, who})
       when kind in [:discard, :discard_random] and is_integer(n),
       do: not does?(s, spell, p, who) or length(State.hand(s, p)) >= n

  # "You may choose a nonland card from it": only if there's one.
  # (610.3c: "until ~ leaves", only while it's there.)
  defp possible?(s, spell, _p, {:choose_from_hand, i, kind, action}) do
    here? =
      not match?({:exile_until, _}, action) or State.permanent(s, spell.ability.source) != nil

    case Enum.at(spell.targets, i) do
      {:player, q} ->
        here? and
          (choosable(State.hand(s, q), kind) != [] or or_graveyard(s, q, kind) != [] or
             chosen_creature(s, spell, action) != nil)

      _ ->
        false
    end
  end

  defp possible?(s, spell, _p, {:cast_card, {from, filters}, pay})
       when from in [
              :from_graveyard,
              :from_hand,
              :from_library_top,
              :exiled_with_source,
              :from_their_graveyard
            ],
       do: castable_from(s, spell, from, filters, pay) != []

  defp possible?(s, spell, _p, {:cast_card, which, pay}) do
    target =
      if is_integer(which), do: Enum.at(spell.targets, which)

    castable_card(s, spell, which, pay, target) != nil
  end

  defp possible?(s, spell, p, {:play_exiled, pay}), do: playable_exiled(s, spell, p, pay) != nil

  defp possible?(s, _spell, p, {:exile_from_hand, filters}), do: exilable(s, p, filters) != []

  defp possible?(s, _spell, p, {:reveal_from_hand, filters}),
    do: Enum.any?(State.hand(s, p), &fits_card?(&1, filters))

  # (All of them, if it's theirs to do; another player made to sacrifice does what they can.)
  defp possible?(s, spell, p, {:sacrifice_n, n, kind, who}) do
    q = who(s, spell, who)
    least = if(q == p and is_integer(n), do: n, else: 1)
    q != nil and length(sacrificeable(s, q, but_host(s, spell, kind))) >= least
  end

  defp possible?(s, spell, _p, {:remove_counter_of_choice, :source}) do
    case State.permanent(s, spell.ability.source) do
      %{counters: counters} -> Enum.any?(counters, fn {_, n} -> n > 0 end)
      nil -> false
    end
  end

  defp possible?(_s, _spell, _p, _effect), do: true

  defp does?(_s, _spell, _p, :each_player), do: false
  defp does?(s, spell, p, who), do: who(s, spell, who) == p

  # How a card an effect has them cast is paid for, within what else is said of it: what becomes
  # of the spell (`{:then_exile, types, pay}`), the most its mana value may be
  # (`{:max_mana_value, n, pay}`, with the others cast `{:total_mana_value, n, pay}`), what it has
  # to be (`{:fits, filters, pay}`), and the way chosen to cast it (`{:way, method, pay}`).
  defp pay_as({:then_exile, _types, pay}), do: pay_as(pay)
  defp pay_as({kind, _, pay}) when kind in @pay_limits, do: pay_as(pay)
  defp pay_as({:way, _method, pay}), do: pay_as(pay)
  defp pay_as(pay), do: pay

  # What lets them cast it (`Casting.options/2`): `:free` without paying its mana cost,
  # `:madness` for its madness cost (702.35a), otherwise for its mana cost.
  defp cast_basis(pay) do
    case pay_as(pay) do
      basis when basis in [:free, :madness, :suspended, :miracle] -> basis
      :free_transformed -> :free
      _ -> :by_effect
    end
  end

  # The ways `p` could cast `card` so now, or the one chosen; only those that `fits?`.
  defp cast_methods(s, p, card, pay, fits? \\ fn _ -> true end)
  defp cast_methods(_s, _p, _card, {:way, method, _pay}, _fits?), do: [method]

  defp cast_methods(s, p, card, {:then_exile, _types, pay}, fits?),
    do: cast_methods(s, p, card, pay, fits?)

  defp cast_methods(s, p, card, {kind, n, pay}, fits?)
       when kind in [:max_mana_value, :total_mana_value],
       do: cast_methods(s, p, card, pay, &(Card.mana_value(&1.card) <= n and fits?.(&1)))

  defp cast_methods(s, p, card, {:fits, filters, pay}, fits?),
    do: cast_methods(s, p, card, pay, &(Target.spell?(&1, filters, p) and fits?.(&1)))

  defp cast_methods(s, p, card, pay, fits?) do
    # (What's resolving has left the stack by the time the spell's targets are chosen.)
    s = %{s | stack: Enum.reject(s.stack, &(&1.id == resolving(s)))}
    card = %{card | pay: if(pay_as(pay) == :any_type, do: :any_type, else: :mana_cost)}

    case Casting.methods(s, p, card, cast_basis(pay), fits?) do
      # 712.14a: transformed, it's cast as that face and no other.
      methods when pay == :free_transformed -> Enum.filter(methods, &is_atom/1)
      methods -> methods
    end
  end

  # The last spell or ability to begin to resolve.
  defp resolving(s) do
    Enum.find_value(s.events, fn
      {kind, _name, id} when kind in [:resolve, :resolve_ability] -> id
      _ -> nil
    end)
  end

  # A way to cast a card as an option: `{:choose, id}` for the card as it is, and the others as
  # `{:cast_with, id, method}`, as when a player casts one of their own accord.
  defp cast_choice(id, basis) when is_atom(basis), do: {:choose, id}
  defp cast_choice(id, method), do: {:cast_with, id, method}

  defp cast_chosen({:choose, id}, pay),
    do: {:cast_card, {:card, id}, {:way, cast_basis(pay), pay}}

  defp cast_chosen({:cast_with, id, method}, pay),
    do: {:cast_card, {:card, id}, {:way, method, pay}}

  defp exilable(s, p, filters) do
    for o <- State.hand(s, p), Enum.all?(filters, &Target.card_holds?(o.card, &1)), do: o.id
  end

  # The ways to cast spells with these qualities from their graveyard its controller has now
  # ("a spell", not "a card": what counts is the spell it would be).
  # The next of the revealed cards to take: the last one left needs no choosing.
  defp picks(s, _p, [], _steps), do: s
  defp picks(s, _p, _ids, []), do: s
  defp picks(s, p, [one], [{_who, to} | steps]), do: s |> pick(p, one, to) |> picks(p, [], steps)
  defp picks(s, p, ids, steps), do: {:choice, {:picks, p, ids, steps}, s}

  defp pick(s, p, card, :hand), do: s |> State.move(p, :library, card, :hand) |> elem(1)

  defp pick(s, p, card, :library_bottom),
    do: s |> State.move(p, :library, card, :library, :bottom) |> elem(1)

  defp castable_from(s, spell, :from_their_graveyard, filters, pay),
    do: castable_from_theirs(s, spell, filters, pay)

  defp castable_from(s, spell, from, filters, pay) do
    p = spell.controller
    filters = Enum.flat_map(filters, &than_subject(s, spell, &1))

    cards =
      case from do
        :from_hand -> State.hand(s, p)
        :from_library_top -> Enum.take(State.player(s, p).library, 1)
        # 607.2a: "from among cards you own exiled with ~".
        :exiled_with_source -> for(id <- exiled_with(s, spell), o = in_exile(s, p, id), do: o)
        :from_graveyard -> State.player(s, p).graveyard
      end

    # "A spell", not "a card": what counts is the spell it would be.
    for o <- cards,
        method <- cast_methods(s, p, o, pay, &Target.spell?(&1, filters, p)),
        do: cast_choice(o.id, method)
  end

  # Each opponent's.
  defp castable_from_theirs(s, spell, filters, pay) do
    p = spell.controller

    for q <- s.order,
        q != p,
        o <- State.player(s, q).graveyard,
        method <- cast_methods(s, p, o, pay, &Target.spell?(&1, filters, p)),
        do: cast_choice(o.id, method)
  end

  defp exiled_with(s, spell) do
    source = spell.ability && spell.ability.source
    for {_owner, id} <- get_in(s.exiled_by, [source, :cards]) || [], do: id
  end

  defp in_exile(s, p, id), do: Enum.find(State.player(s, p).exile, &(&1.id == id))

  # "With lesser mana value", "that shares a card type with it": than and with the spell that
  # triggered the ability, as it is or last was (608.2h). None, if it's not known.
  defp than_subject(s, spell, {:max_mana_value, {:amount, amount}}),
    do: [{:max_mana_value, amount(s, spell, amount)}]

  defp than_subject(s, spell, filter)
       when filter in [:lesser_than_subject, :shares_type_with_subject] do
    id = spell.ability && Map.get(spell.ability, :subject)

    subject =
      Enum.find(s.stack, &(&1.id == id)) || State.permanent(s, id) ||
        get_in(s.last_known, [id, :object])

    case {filter, subject} do
      {_, nil} -> [{:max_mana_value, -1}]
      {:lesser_than_subject, o} -> [{:max_mana_value, Card.mana_value(o.card, o.x || 0) - 1}]
      {:shares_type_with_subject, o} -> [{:types, o.card.types}]
    end
  end

  defp than_subject(_s, _spell, filter), do: [filter]

  # The card `{:cast_card, which, pay}` casts and how its controller could cast it so now, `{id,
  # methods}`, if they can at all.
  defp castable_card(s, spell, which, pay, target) do
    id =
      case {which, target} do
        {{:card, id}, _} ->
          id

        {{:face, id, _}, _} ->
          id

        {i, {:card, id}} when is_integer(i) ->
          id

        {i, {:card, _owner, id}} when is_integer(i) ->
          id

        {:exiled, _} ->
          with {_owner, id} <- exiled_now(s, spell), do: id

        # "Cast the discarded card": the card its controller discarded last this turn, if
        # it's still in their graveyard (400.7).
        {:discarded, _} ->
          p = spell.controller

          with id when id != nil <-
                 Enum.find_value(
                   State.this_turn(s),
                   &(match?({:discard, ^p, _, _}, &1) && elem(&1, 3))
                 ),
               {^p, :graveyard} <- State.locate(s, id),
               do: id,
               else: (_ -> nil)

        _ ->
          nil
      end

    with {owner, zone} <- id && State.locate(s, id),
         card = Enum.find(Map.fetch!(State.player(s, owner), zone), &(&1.id == id)),
         [_ | _] = methods <- cast_methods(s, spell.controller, card, pay) do
      {id, methods}
    else
      _ -> nil
    end
  end

  # The pile chosen to the hand, the other to the graveyard.
  defp piles_put(
         %State{pending: {:resolving, id, {:choose_pile, _q, p, up, down}, rest}} = s,
         pile,
         seen?
       ) do
    spell = Enum.find(s.stack, &(&1.id == id))
    {hand, graveyard} = if pile == :face_up, do: {up, down}, else: {down, up}

    s =
      Enum.reduce(hand, %{s | pending: nil}, fn card, s ->
        {moved, s} = State.move(s, p, :library, card, :hand)
        # Seen by all in the face-up pile, and by nobody else in the other.
        if seen?, do: State.event(s, {:reveal, p, moved.card.name, :hand}), else: s
      end)

    s =
      Enum.reduce(graveyard, s, fn card, s ->
        {moved, s} = State.move(s, p, :library, card, :graveyard)
        State.event(s, {:mill, p, moved.card.name})
      end)

    s |> State.update_player(p, &%{&1 | known_top: 0}) |> run(spell, rest)
  end

  defp chosen_cards(s, spell, p, requirement) do
    source = spell.ability && {:source, spell.ability.source}

    # "If you sacrificed a creature this way, return another permanent card from your
    # graveyard": another than the cards what was sacrificed this way became (400.7).
    sacrificed = sacrificed_cards(s, spell, requirement)

    # "A creature card put into a graveyard this way": of what the spell put there, by the cards it
    # became (400.7).
    {requirement, among} =
      case requirement do
        # "One of those cards": the spell's targets.
        {zone, types, [:among_targets | filters]} ->
          {{zone, types, filters}, for({:card, id} <- spell.targets, do: id)}

        {zone, types, filters} when is_list(filters) ->
          if :put_there_this_way in filters do
            put =
              for {:dies, _, _, id} <- this_way(s, spell),
                  %{zone: :graveyard, id: card} <- [s.last_known[id]],
                  do: card

            {{zone, types, filters -- [:put_there_this_way]}, put}
          else
            {requirement, :any}
          end

        _ ->
          {requirement, :any}
      end

    for {:card, id} <- Target.candidates(s, requirement, p, source),
        id not in sacrificed,
        among == :any or id in among,
        do: id
  end

  defp sacrificed_cards(s, spell, {_, _, [_ | _] = filters}) do
    for :another <- filters,
        {:sacrifice, _, _, id} <- events_of(s, spell),
        %{zone: :graveyard, id: card} <- [s.last_known[id]],
        do: card
  end

  defp sacrificed_cards(_s, _spell, _requirement), do: []

  # The cards of `kinds` among "them": those just milled (`{:milled, p, ids}`) still in the
  # graveyard, or looked at (`{:looked_at, p, ids}`) still on top of the library.
  defp namesakes(s, spell, p),
    do: for(o <- State.player(s, p).graveyard, o.card.name == spell.card.name, do: o)

  # "Other than enchanted creature": what the ability's source is attached to.
  defp but_host(s, spell, {kind, filters}) when is_list(filters) do
    host = spell.ability && attached_to(s, spell.ability.source)
    source = spell.ability && spell.ability.source

    {kind,
     Enum.map(filters, fn
       :not_host -> {:not_ids, List.wrap(host)}
       :another -> {:not_ids, List.wrap(source)}
       filter -> filter
     end)}
  end

  defp but_host(_s, _spell, kind), do: kind

  # Under its owner's control, or the controller's of the effect (`control: :you`); `gains`, what it
  # is from then on.
  defp return_with(s, owner, id, _spell, %{to: :hand}),
    do: s |> State.move(owner, :exile, id, :hand) |> elem(1)

  defp return_with(s, owner, id, spell, how) do
    controller = if how[:control] == :you, do: spell.controller, else: owner
    {o, s} = returned_to_battlefield(s, controller, id, entering(spell, how))
    if o != nil and how[:gains], do: State.add_effect(s, o.id, how.gains), else: s
  end

  defp forages(s, spell, p) do
    food = {:permanent, [{:subtype, :food}, {:controller, :you}]}
    source = spell.ability && spell.ability.source
    food? = Enum.any?(s.battlefield, &Target.matches?(s, &1, food, p, source))
    cards? = length(State.player(s, p).graveyard) >= 3
    for {way, true} <- [cards: cards?, food: food?], do: way
  end

  defp forage(:food) do
    food = {:permanent, [{:subtype, :food}, {:controller, :you}]}
    [{:each_chosen, {1, 1}, food, [{:sacrifice, :each}]}, {:foraged}]
  end

  defp forage(:cards),
    do: [{:put_chosen, {:card_in_your_graveyard, :any}, {3, 3}, :exile}, {:foraged}]

  # "With different powers": no two of them alike.
  defp powers_differ?(cards, ids) do
    powers = for o <- cards, o.id in ids, do: o.card.power || 0
    powers == Enum.uniq(powers)
  end

  defp from_among(s, p, kinds) do
    for o <- them(s, p), Enum.any?(kinds, &card_kind?(o.card, &1)), do: o.id
  end

  # (Those milled just now, whoever milled them: "each player mills four cards. Put a creature
  # card from among the milled cards onto the battlefield under your control".)
  defp them(s, p) do
    case Enum.find(s.events, &(match?({:milled, _, _}, &1) or match?({:looked_at, ^p, _}, &1))) do
      {:milled, _, _} ->
        ids =
          s.events
          |> Enum.drop_while(&(not match?({:milled, _, _}, &1)))
          |> Enum.take_while(&(elem(&1, 0) in [:milled, :mill]))
          |> Enum.flat_map(fn
            {:milled, _, ids} -> ids
            _ -> []
          end)

        for q <- s.order, o <- State.player(s, q).graveyard, o.id in ids, do: o

      {:looked_at, _, ids} ->
        for o <- State.player(s, p).library, o.id in ids, do: o

      nil ->
        []
    end
  end

  # Doing the optional action `p` chose to, then `next`: paying (a step at a time, as when
  # casting), sacrificing one of their choice, or the effects.
  defp perform(s, spell, p, [{:only_once, what} | action], next) do
    s = %{s | activated: [{:done, spell.ability.source, what} | s.activated]}
    perform(s, spell, p, action, next)
  end

  defp perform(s, spell, p, [{:pay_mana, {:for_each, _, _} = cost}], next),
    do: perform(s, spell, p, [{:pay_mana, unless_cost(s, spell, cost)}], next)

  defp perform(s, spell, p, [{:pay_waterbend, cost}], next) do
    s = State.event(s, {:bend, :waterbend, p})
    %{s | pending: {:resolving, spell.id, {:pay_or, {:pay, :waterbend}, p, cost, [], []}, next}}
  end

  defp perform(s, spell, p, [{:pay_mana, {:plus_for_each, _, _, _} = cost}], next),
    do: perform(s, spell, p, [{:pay_mana, unless_cost(s, spell, cost)}], next)

  # Nothing to pay ({0}).
  defp perform(s, spell, _p, [{:pay_mana, []}], next), do: run(s, spell, next)

  defp perform(s, spell, p, [{:pay_mana, cost}], next),
    do: %{s | pending: {:resolving, spell.id, {:pay_or, :pay, p, cost, [], []}, next}}

  defp perform(s, spell, p, [{:pay_energy, n}], next),
    do: s |> pay_energy(p, n) |> run(spell, next)

  defp perform(s, spell, p, [{:pay_life, n}], next),
    do: s |> apply_effect({:pay_life, n}, spell, {:player, p}) |> run(spell, next)

  defp perform(s, spell, p, [{:discard_one, kind}], next),
    do: %{s | pending: {:resolving, spell.id, {:discard, p, {1, 1}, kind, 0}, next}}

  defp perform(s, spell, p, [{:sacrifice_one, requirement}], next),
    do: %{s | pending: {:resolving, spell.id, {:sacrifice_one, p, requirement}, next}}

  # "Pay {1} and sacrifice an artifact": both, one after the other.
  defp perform(s, spell, p, [{:sacrifice_one, {:leaving, _, _}} = sacrifice, pay], next),
    do: perform(s, spell, p, [sacrifice], [{:perform, p, pay} | next])

  # "Pay {4} and exile eight cards from your graveyard": both, one after the other.
  defp perform(s, spell, p, [{kind, _, _, _} = chosen, {:pay_mana, _} = pay], next)
       when kind in [:each_chosen, :put_chosen],
       do: perform(s, spell, p, [chosen], [{:perform, p, pay} | next])

  # "Sacrifices a nonland permanent or discards a card": whichever can be done, the player's
  # choice if both can.
  defp perform(s, spell, p, [{:one_of, actions}], next) do
    case Enum.filter(actions, &possible?(s, spell, p, &1)) do
      [action] ->
        perform(s, spell, p, [action], next)

      possible ->
        choice = {:choose_quality, p, possible, {:perform, p, :chosen}}
        %{s | pending: {:resolving, spell.id, choice, next}}
    end
  end

  defp perform(s, spell, p, [{:collect_evidence, :x}], next),
    do: %{s | pending: {:resolving, spell.id, {:evidence_x, p, 0}, next}}

  defp perform(s, spell, p, [{:collect_evidence, n, :other}], next),
    do: %{s | pending: {:resolving, spell.id, {:collect_evidence, p, n, :other}, next}}

  defp perform(s, spell, p, [{:collect_evidence, n}], next),
    do: %{s | pending: {:resolving, spell.id, {:collect_evidence, p, n}, next}}

  defp perform(s, spell, p, [{:remove_counter_each, kind, n, requirement}], next) do
    choice = {:remove_counter_each, p, kind, n, requirement, []}
    %{s | pending: {:resolving, spell.id, choice, next}}
  end

  defp perform(s, spell, p, [{:each_chosen, count, r, actions}], next),
    do: %{s | pending: {:resolving, spell.id, {:choose_each, p, count, r, [], actions}, next}}

  # 122.1f: "Get five poison counters", of the player who may.
  defp perform(s, spell, p, [{:take_poison, n}], next),
    do: s |> State.poison(p, n, spell.controller) |> run(spell, next)

  # 701.9b: "Discard a card at random", of the player who may.
  defp perform(s, spell, p, [{:pay_life, _} = life, {:pay_mana, _} = mana], next),
    do: perform(s, spell, p, [life], [{:perform, p, mana} | next])

  defp perform(s, spell, p, [{:discard_at_random, n}], next),
    do: s |> apply_effect({:discard_random, n, nil}, spell, {:player, p}) |> run(spell, next)

  defp perform(s, spell, _p, action, next), do: run(s, spell, action ++ next)

  # Their permanents that fit, with a `kind` counter, not yet chosen.
  defp with_counter(s, spell, p, kind, requirement, chosen) do
    for o <- sacrificeable_one(s, spell, p, requirement),
        Map.get(o.counters, kind, 0) > 0,
        o.id not in chosen,
        do: o
  end

  # The permanents that fit, from the side of `p`, the player choosing, or the cards of a
  # graveyard that do.
  defp choosable(s, spell, p, :creature_card_in_your_graveyard),
    do: choosable(s, spell, p, {:card_in_your_graveyard, [:creature]})

  defp choosable(s, spell, p, requirement)
       when elem(requirement, 0) in [:card_in_your_graveyard, :card_in_a_graveyard] do
    ids = chosen_cards(s, spell, p, requirement)
    for q <- s.order, o <- State.player(s, q).graveyard, o.id in ids, do: o
  end

  defp choosable(s, spell, p, {zone, types, filters})
       when zone in [:card_in_exile, :card_exiled_with_source] do
    filters = for f <- filters, do: if(match?({:ids, _}, f), do: amounts(s, spell, f), else: f)
    source = {:source, spell.ability && spell.ability.source}
    ids = for {:card, id} <- Target.candidates(s, {zone, types, filters}, p, source), do: id
    for q <- s.order, o <- State.player(s, q).exile, o.id in ids, do: o
  end

  defp choosable(s, spell, p, requirement) do
    source = spell.ability && spell.ability.source
    requirement = with_targets(requirement, spell, s)
    for o <- s.battlefield, Target.matches?(s, o, requirement, p, source), do: o
  end

  # One whose sacrifice leaves the mana payable that's to be paid with it.
  defp sacrificeable_one(s, spell, p, {:leaving, cost, requirement}),
    do:
      Enum.filter(
        sacrificeable_one(s, spell, p, requirement),
        &Mana.affordable?(s, p, cost, &1.id)
      )

  defp sacrificeable_one(s, spell, p, requirement) do
    source = spell.ability && spell.ability.source

    for o <- s.battlefield,
        o.controller == p,
        Target.matches?(s, o, requirement, p, source),
        not Characteristics.has?(s, o, :cant_be_sacrificed),
        do: o
  end

  @doc "An amount as an ability of `source` (a permanent, or nil) controlled by `p` has it now."
  def amount_for(s, p, source, amount) do
    ability = %{source: source && source.id, subject: nil, amount: nil}
    card = if source, do: source.card, else: %Card{}
    object = %Object{id: nil, card: card, owner: p, controller: p, ability: ability}
    amount(s, object, amount)
  end

  defp life_lost_by({kind, p, n}, you)
       when kind in [:lose_life, :pay_life, :more_life_lost] and p != you,
       do: n

  defp life_lost_by({kind, _name, {:player, p}, n}, you)
       when kind in [:damage, :combat_damage] and p != you,
       do: n

  defp life_lost_by(_event, _you), do: 0

  @doc "An amount as the ability on the stack `object` has it now."
  def ability_amount(s, object, amount), do: amount(s, object, amount)

  @doc "What `p` would find an `{:as_cast, amount | condition}` to be now (`Object.as_cast`)."
  def fact(s, p, {:as_cast, {:control, _} = condition}), do: Condition.holds?(s, condition, p)
  def fact(s, p, {:as_cast, amount}), do: amount_for(s, p, nil, amount)

  # Amounts worked out as it resolves (see `Doppelgang.Card`): X, counts, devotion; X in a
  # cost ("unless its controller pays {X}").
  # 107.1b: an amount less than 0 is 0, except in doubling a power.
  defp amounts(s, spell, {:pump, {:amount, {:power, i} = power}, 0, i}),
    do: {:pump, amount(s, spell, power), 0, i}

  defp amounts(_s, spell, {:amount, :x}), do: spell.x || 0

  # "A creature card with lesser power": less than the source's, as it is or last was.
  defp amounts(s, spell, {type, :lesser_power}) do
    id = spell.ability && spell.ability.source

    power =
      case id && (State.permanent(s, id) || get_in(s.last_known, [id, :object])) do
        %Object{} = o ->
          if State.permanent(s, id), do: Characteristics.power(s, o), else: o.card.power

        nil ->
          nil
      end

    {type, [{:max_power, if(is_integer(power), do: power - 1, else: -1)}]}
  end

  defp amounts(s, spell, {:amount, amount}) do
    case amount(s, spell, amount) do
      n when is_integer(n) and n < 0 -> 0
      n -> n
    end
  end

  # A reflexive one's X is what's happened by now, and so is "the exiled card's mana value".
  defp amounts(s, spell, {:reflexive, trigger}) do
    trigger = as_made(s, spell, trigger)

    case trigger do
      %{x: x} -> {:reflexive, %{trigger | x: amounts(s, spell, x)}}
      _ -> {:reflexive, trigger}
    end
  end

  # "Other than that creature", a target.
  defp amounts(_s, spell, {:not_target, i}) do
    case Enum.at(spell.targets, i) do
      {:permanent, id} -> {:not_ids, [id]}
      _ -> {:not_ids, []}
    end
  end

  # "Onto the battlefield with X additional +1/+1 counters on it".
  defp amounts(s, spell, {:return_to_battlefield, i, %{counters: %{} = counters} = how}) do
    counters =
      for {kind, n} <- counters,
          into: %{},
          do: {kind, if(match?({:amount, _}, n), do: amounts(s, spell, n), else: n)}

    {:return_to_battlefield, i, %{how | counters: counters}}
  end

  defp amounts(s, spell, {:battlefield, %{counters: %{} = counters} = how}),
    do:
      {:battlefield,
       %{how | counters: Map.new(counters, fn {kind, n} -> {kind, amounts(s, spell, n)} end)}}

  # "Creatures tapped this way".
  defp amounts(s, spell, {:ids, :tapped}),
    do: {:ids, for({:becomes_tapped, id} <- events_of(s, spell), do: id)}

  # "One of them": what this effect put onto the battlefield, for a reflexive ability.
  # "One of the other creatures": those the event that triggered the ability happened to.
  defp amounts(_s, spell, {:ids, :targets}),
    do: {:ids, for({:permanent, id} <- spell.targets, do: id)}

  defp amounts(_s, spell, {:ids, :subjects}),
    do: {:ids, Enum.uniq(List.wrap(spell.ability[:subject]) ++ (spell.ability[:subjects] || []))}

  # What players chose (`:pick_some`), and all but that.
  defp amounts(s, spell, {kind, :picked}) when kind in [:ids, :not_ids],
    do: {kind, for({:picked, id} <- events_of(s, spell), do: id)}

  defp amounts(s, spell, {:ids, :entered}),
    do: {:ids, for({:put_onto_battlefield, _, _, id} <- events_of(s, spell), do: id)}

  # "Destroy all other creatures": other than the tokens it has created.
  defp amounts(s, spell, {:not_ids, :created}),
    do: {:not_ids, for({:create_token, _, _, id} <- events_of(s, spell), do: id)}

  # 205.2a: "that shares a card type with the chosen card", a target in a graveyard.
  defp amounts(s, spell, {:shares_card_type, i}) do
    types =
      with {:card, id} <- Enum.at(spell.targets, i),
           {owner, zone} <- State.locate(s, id),
           %{card: card} <- Enum.find(Map.fetch!(State.player(s, owner), zone), &(&1.id == id)) do
        card.types
      else
        _ -> []
      end

    {:types, types}
  end

  # Kinship: "if it shares a creature type with ~", the source, as it is or last was.
  defp amounts(s, spell, {:shares_creature_type, :source}) do
    case known(s, spell.ability && spell.ability.source) do
      nil ->
        {:subtypes, []}

      o ->
        {:subtypes,
         Enum.filter(Characteristics.subtypes(s, o), &Doppelgang.Oracle.Words.creature_type?/1)}
    end
  end

  # 201.2: "with a different name than each Aura you control".
  defp amounts(s, spell, {:name_unlike, requirement}),
    do: {:not_named, for(o <- every(s, requirement, spell), do: Characteristics.name(s, o))}

  # A delayed triggered ability's amounts are worked out when it resolves, but for those
  # said of what made it ("that spell's mana value").
  # (Of what has just been exiled, that's the subject: nothing it was before.)
  defp amounts(s, spell, {:delayed, trigger, :exiled}),
    do: {:delayed, as_made(s, spell, trigger), :exiled}

  defp amounts(s, spell, {:delayed, trigger, what}),
    do: {:delayed, s |> as_made(spell, trigger) |> card_now(s, spell), what}

  # "All creatures with mana value X or less".
  defp amounts(_s, spell, {kind, :x})
       when kind in [:mana_value, :max_mana_value, :min_mana_value, :max_toughness],
       do: {kind, spell.x || 0}

  # What follows a choice is worked out once the choice is made.
  defp amounts(_s, _spell, {:choose_kind, _kinds, _then} = effect), do: effect
  defp amounts(_s, _spell, {:choose_quality, _qualities, _then} = effect), do: effect
  defp amounts(_s, _spell, {:pay_any_life, _then} = effect), do: effect
  defp amounts(_s, _spell, effect) when elem(effect, 0) == :pair_chosen, do: effect
  defp amounts(s, spell, {:minus, amount}), do: -amounts(s, spell, amount)

  # "Its mana cost reduced by {2}": of what this effect put onto the battlefield (107.3: X is
  # 0), generic mana only (118.7a).
  defp amounts(s, spell, {:mana_cost_of, :entered, less}) do
    case entered(s, spell) do
      nil -> []
      %{card: card} -> card.mana_cost |> Casting.with_x(0) |> Mana.reduce_generic(less)
    end
  end

  # 118.6: what has no mana cost, that can't be paid (`:none`).
  defp amounts(s, spell, {:mana_cost_of, of, less}) do
    id =
      case of do
        :source ->
          spell.ability && spell.ability.source

        :subject ->
          spell.ability && spell.ability.subject

        i when is_integer(i) ->
          with({_, id} <- Enum.at(spell.targets, i), do: id, else: (_ -> nil))

        _ ->
          nil
      end

    case known(s, id) do
      %{card: %{mana_cost: [_ | _] = cost}} ->
        cost |> Casting.with_x(0) |> Mana.reduce_generic(less)

      _ ->
        :none
    end
  end

  # "If the revealed card is the chosen type": the one chosen as the spell was cast.
  defp amounts(_s, spell, :type_beheld), do: {:subtype, spell.chosen_type}

  defp amounts(s, spell, tuple) when is_tuple(tuple),
    do: tuple |> Tuple.to_list() |> Enum.map(&amounts(s, spell, &1)) |> List.to_tuple()

  defp amounts(s, spell, list) when is_list(list) do
    list = Enum.map(list, &amounts(s, spell, &1))
    if :X in list, do: Casting.with_x(list, spell.x || 0), else: list
  end

  defp amounts(_s, _spell, term), do: term

  # "When this dies, return it to the battlefield with one fewer counter on it at the beginning
  # of the next end step": which card that is, and what it had, is known as it dies, and what
  # was on the battlefield is forgotten by a later turn.
  defp card_now(%{when: {:beginning, _, _}, effects: effects} = trigger, s, spell) do
    effects =
      Enum.map(effects, fn
        {:return_card, which, opts} when which in [:source_card, :subject_card] ->
          id = if which == :source_card, do: spell.ability.source, else: spell.ability.subject

          case s.last_known do
            %{^id => %{id: card, zone: zone}} ->
              opts = %{opts | counters: returned_counters(s, card, opts.counters)}
              {:return_card, {:card, card, zone}, opts}

            _ ->
              {:return_card, which, opts}
          end

        effect ->
          effect
      end)

    %{trigger | effects: effects}
  end

  defp card_now(trigger, _s, _spell), do: trigger

  defp as_made(s, spell, {:amount, {:now, _} = amount}), do: amount(s, spell, amount)
  defp as_made(s, spell, {:ids, :entered} = entered), do: amounts(s, spell, entered)

  # The cards exiled to pay for the ability that makes this one.
  defp as_made(s, spell, {:attach_tokens, :created, i}),
    do: {:attach_tokens, just_created(s, spell), i}

  defp as_made(_s, spell, {:return_cards, :exiled_as_cost, how}),
    do: {:return_cards, Map.get(spell.ability, :exiled_as_cost, []), how}

  defp as_made(s, spell, tuple) when is_tuple(tuple),
    do: tuple |> Tuple.to_list() |> Enum.map(&as_made(s, spell, &1)) |> List.to_tuple()

  defp as_made(s, spell, list) when is_list(list), do: Enum.map(list, &as_made(s, spell, &1))

  defp as_made(s, spell, %{} = map) when not is_struct(map),
    do: Map.new(map, fn {k, v} -> {k, as_made(s, spell, v)} end)

  defp as_made(_s, _spell, term), do: term

  # `n` counters shared out, `chosen` the permanent each of them goes on so far; with only one
  # there, all of them.
  defp distributed(s, _p, kind, n, _r, [one], chosen),
    do: distribute(s, kind, chosen ++ List.duplicate(one.id, n - length(chosen)))

  defp distributed(s, _p, kind, n, _r, _among, chosen) when length(chosen) == n,
    do: distribute(s, kind, chosen)

  defp distributed(_s, p, kind, n, r, _among, chosen),
    do: {:choice, {:distribute, p, kind, n, r, chosen}}

  defp distribute(s, kind, chosen) do
    for id <- Enum.uniq(chosen), reduce: s do
      s -> add_counters(s, id, kind, Enum.count(chosen, &(&1 == id)))
    end
  end

  # An effect on `:each`, on the permanent `id`.
  defp on_permanent(:each, id), do: {:permanent, id}

  defp on_permanent(t, id) when is_tuple(t),
    do: t |> Tuple.to_list() |> Enum.map(&on_permanent(&1, id)) |> List.to_tuple()

  defp on_permanent(term, _id), do: term

  # `{:change, i}`: the target must become another one.
  defp retarget_index({:change, i}), do: {true, i}
  defp retarget_index(i), do: {false, i}

  # How many were chosen is the spell's X ("then draw that many cards").
  defp run_chosen(s, id, n, rest) do
    s = State.update_spell(s, id, &%{&1 | x: n})
    run(s, Enum.find(s.stack, &(&1.id == id)), rest)
  end

  # A card put onto the battlefield from the graveyard or exile it's in, under `controller`'s
  # control (its owner's if nil), with the options of `State.put_onto_battlefield/5`.
  defp return_to_battlefield(s, controller, id, opts \\ []),
    do: s |> returned_to_battlefield(controller, id, opts) |> elem(1)

  # The options of `State.put_onto_battlefield/5` for how an effect says something enters. The
  # permanent remembers what put it there (`Object.put_by`).
  defp entering(spell, how) do
    source = (spell.ability && spell.ability.source) || spell.id

    [
      tapped: how[:tapped] == true,
      counters: how[:counters] || %{},
      with: &%{&1 | put_by: source}
    ]
  end

  # The same, with the permanent it became (nil if it didn't).
  defp returned_to_battlefield(s, controller, id, opts) do
    {owner, zone} = State.locate(s, id)
    State.put_onto_battlefield(s, owner, zone, id, [{:controller, controller || owner} | opts])
  end

  # 303.4i, 301.5e: whether the card, put onto the battlefield by `p`, could be attached to
  # `host`; one that couldn't stays where it is.
  defp attachable?(s, card, host, p) do
    if :aura in card.subtypes,
      do: {:permanent, host.id} in State.enchantable(s, card, p),
      else:
        Characteristics.creature?(s, host) and not Characteristics.protected_from?(s, host, card)
  end

  # 301.5c: an Equipment that's a creature can't equip; nothing is attached to itself.
  defp can_attach?(s, a, host) do
    subtypes = Characteristics.subtypes(s, a)

    a.id != host.id and Enum.any?([:aura, :equipment], &(&1 in subtypes)) and
      not (:equipment in subtypes and Characteristics.creature?(s, a)) and
      attachable?(s, a.card, host, a.controller)
  end

  # What an "unless pays" effect asks for, as a mana cost: the symbols once, for each of
  # something, or that much generic mana.
  # "{2} plus an additional {1} for each Faerie you control".
  defp unless_cost(s, spell, {:plus_for_each, mana, each, count}),
    do: times_cost(mana ++ times_cost(each, amount(s, spell, count)), 1)

  defp unless_cost(s, spell, {:for_each, mana, {:amount, n}}),
    do: times_cost(mana, amount(s, spell, n))

  defp unless_cost(s, spell, {:for_each, mana, count}),
    do: times_cost(mana, amount(s, spell, count))

  defp unless_cost(_s, _spell, n) when is_integer(n), do: times_cost([1], n)
  defp unless_cost(_s, _spell, cost), do: cost

  defp times_cost(mana, n) do
    {generic, rest} = Enum.split_with(List.flatten(List.duplicate(mana, n)), &is_integer/1)

    case Enum.sum(generic) do
      0 -> rest
      total -> [total | rest]
    end
  end

  defp amount(_s, _spell, n) when is_integer(n), do: n
  defp amount(_s, spell, :x), do: spell.x || 0

  # Of the cards revealed from libraries as it resolves, those that fit, wherever they are now.
  defp amount(s, spell, {:revealed_this_way, filters}) do
    s
    |> events_of(spell)
    |> Enum.count(fn
      {:reveal, _p, name, :library} when is_binary(name) ->
        Enum.all?(filters, &Target.card_holds?(Card.get_any(name), &1))

      _ ->
        false
    end)
  end

  defp amount(s, spell, {:this_way, :revealed}),
    do: s |> events_of(spell) |> Enum.count(&match?({:reveal_in_hand, _, _}, &1))

  # 701.47: the power of the Army the latest amassing put its counters on.
  defp amount(s, spell, :amassed_power) do
    with {:amassed, army} <- Enum.find(events_of(s, spell), &match?({:amassed, _}, &1)),
         %{} = o <- State.permanent(s, army) do
      Characteristics.power(s, o)
    else
      _ -> 0
    end
  end

  defp amount(s, spell, {:happened_count, events}),
    do: Doppelgang.Triggers.happened(s, events, spell.controller, nil)

  # 601.2d: a target's share of what was divided among the targets.
  defp amount(_s, spell, {:divided, _n, i}), do: Enum.at(spell.division || [], i) || 0

  # "That much": the damage that triggered the ability.
  defp amount(_s, spell, :event), do: (spell.ability && Map.get(spell.ability, :amount)) || 0

  # 702.157a: times the source's squad cost was paid, as it last existed if it's gone.
  defp amount(s, spell, {:basic_land_types, :you}),
    do: Characteristics.domain(s, spell.controller)

  defp amount(s, spell, {:times_paid, kind}) do
    # (702.33d: of a spell that says it itself, how often it was kicked.)
    id = spell.ability && spell.ability.source

    case if(id, do: State.permanent(s, id) || get_in(s.last_known, [id, :object]), else: spell) do
      %Object{} = o -> State.times_paid(o, kind)
      nil -> 0
    end
  end

  # Of the card revealed as a cost, wherever it went since.
  defp amount(s, spell, :chosen_mana_value) do
    with {:card, id, _} <- spell.chosen,
         %{card: card} <-
           Enum.find_value(s.players, fn {_, player} ->
             Enum.find(
               player.hand ++ player.graveyard ++ player.exile ++ player.library,
               &(&1.id == id)
             )
           end) do
      Card.mana_value(card)
    else
      # (Revealed as the spell or ability resolves, not to pay for it.)
      _ -> amount(s, spell, {:measure, :mana_value, :revealed})
    end
  end

  defp amount(s, spell, :chosen_power) do
    case spell.chosen do
      # 608.2h: gone, as it last was.
      {:permanent, id, power} ->
        case {State.permanent(s, id), s.last_known} do
          {%{} = o, _} -> Characteristics.power(s, o)
          {nil, %{^id => %{power_toughness: {last, _}}}} -> last
          {nil, _} -> power
        end

      {:card, _id, power} ->
        power

      nil ->
        0
    end
  end

  # This resolution is counted already (`resolve_top/1`).
  defp amount(s, spell, :resolved_times),
    do: Enum.count(s.activated, &(&1 == resolved_key(spell)))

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
  defp amount(_s, %Object{ability: nil} = spell, {:colours_spent, :it}),
    do: State.colours_spent(spell)

  defp amount(s, spell, {:colours_spent, :it}) do
    # (Of a spell resolving, itself.)
    id =
      if spell.ability,
        do: Map.get(spell.ability, :subject) || spell.ability.source,
        else: spell.id

    case Enum.find(s.stack, &(&1.id == id)) || State.permanent(s, id) do
      nil -> 0
      o -> State.colours_spent(o)
    end
  end

  defp amount(s, spell, {:if, condition, n}),
    do: if(Condition.holds?(s, condition, spell.controller), do: n, else: 0)

  defp amount(s, spell, {:plus, n, amount}), do: max(n + amount(s, spell, amount), 0)
  defp amount(s, spell, {:times, n, amount}), do: n * amount(s, spell, amount)

  # 607.2: the cards the ability that made this delayed one exiled, that are in exile still.
  defp amount(s, spell, :those_still_exiled) do
    those = Map.get(spell.ability, :those, [])
    Enum.sum(for p <- s.order, do: Enum.count(State.player(s, p).exile, &(&1.id in those)))
  end

  defp amount(s, spell, :put_back_this_way),
    do: Enum.count(this_way(s, spell), &match?({:graveyard_card, :enter, _, :exile, _, _}, &1))

  defp amount(s, spell, :manifested_this_way),
    do: Enum.count(this_way(s, spell), &match?({:manifested, _}, &1))

  defp amount(s, spell, {:half, way, amount}) do
    n = max(amount(s, spell, amount), 0)
    if way == :up, do: div(n + 1, 2), else: div(n, 2)
  end

  defp amount(s, spell, {:hand_cards, :any}), do: length(State.hand(s, spell.controller))

  # "The number of cards in your hand".
  defp amount(s, spell, {:hand_cards, types}) do
    Enum.count(
      State.hand(s, spell.controller),
      &(types == :any or Enum.any?(types, fn t -> t in &1.card.types end))
    )
  end

  defp amount(s, spell, :unlocked_doors),
    do: length(Condition.unlocked_doors(s, spell.controller))

  defp amount(s, spell, :planeswalker_types) do
    for(
      o <- s.battlefield,
      o.controller == spell.controller,
      :planeswalker in Characteristics.types(s, o),
      type <- Characteristics.subtypes(s, o),
      Doppelgang.Oracle.Words.subtype_kind(type) == :planeswalker,
      do: type
    )
    |> Enum.uniq()
    |> length()
  end

  # 306.5c: the loyalty of a target, as it is or last existed (608.2h).
  defp amount(s, spell, {:loyalty, i}) do
    with {:permanent, id} <- Enum.at(spell.targets, i),
         %Object{counters: counters} <- known(s, id),
         do: Map.get(counters, :loyalty, 0),
         else: (_ -> 0)
  end

  # The card discarded last since the spell or ability began to resolve.
  defp amount(s, spell, :discarded_mana_value) do
    Enum.find_value(this_way(s, spell), 0, fn
      {:discard, _p, name, _id} -> Card.mana_value(Card.get_any(name))
      _ -> nil
    end)
  end

  # The cards in a target player's library.
  defp amount(s, spell, {:library_of, i}) do
    case Enum.at(spell.targets, i) do
      {:player, p} -> length(State.player(s, p).library)
      _ -> 0
    end
  end

  # The cards put into a target player's graveyard from their library this turn, wherever
  # they are now.
  defp amount(s, spell, {:from_library_this_turn, i}) do
    case Enum.at(spell.targets, i) do
      {:player, p} ->
        s
        |> State.this_turn()
        |> Enum.count(&match?({:graveyard_card, :enter, ^p, :library, _, _}, &1))

      _ ->
        0
    end
  end

  # The cards in a target player's graveyard.
  defp amount(s, spell, {:graveyard_of, i}) do
    case Enum.at(spell.targets, i) do
      {:player, p} -> length(State.player(s, p).graveyard)
      _ -> 0
    end
  end

  defp amount(s, spell, {:sum, a, b}), do: amount(s, spell, a) + amount(s, spell, b)
  defp amount(s, spell, {:per, n, amount}), do: div(amount(s, spell, amount), n)

  # 122.1f: the poison counters its controller's opponents have.
  defp amount(s, spell, :opponents_poison),
    do: Enum.sum(for p <- s.order, p != spell.controller, do: State.player(s, p).poison)

  # 601.2h: the mana spent to cast the spell that triggered the ability, or the source itself
  # (the spell, or the permanent it became).
  defp amount(s, spell, {:mana_spent, whose}) do
    id =
      case {whose, spell.ability} do
        {i, _} when is_integer(i) -> with({_, id} <- Enum.at(spell.targets, i), do: id)
        {:self, nil} -> spell.id
        {:self, ability} -> ability.source
        {:subject, nil} -> nil
        {:subject, ability} -> ability.subject
      end

    object =
      if(id == spell.id, do: spell) || Enum.find(s.stack, &(&1.id == id)) ||
        State.permanent(s, id) || get_in(s.last_known, [id, :object])

    case object do
      %Object{spent: spent} -> spent |> Map.values() |> Enum.sum()
      _ -> 0
    end
  end

  # The greatest mana value among the cards in its controller's graveyard, or among those it
  # discarded as the spell or ability resolved (0 for none).
  defp amount(s, spell, {:greatest_card_mana_value, :graveyard}) do
    for c <- State.player(s, spell.controller).graveyard,
        reduce: 0,
        do: (n -> max(n, Card.mana_value(c.card)))
  end

  defp amount(s, spell, {:greatest_card_mana_value, :discarded_this_way}) do
    for {:discard, p, name, _} <- this_way(s, spell),
        p == spell.controller,
        reduce: 0,
        do: (n -> max(n, Card.mana_value(Card.get_any(name))))
  end

  # 202.3: the total mana value of the permanents that meet a requirement.
  defp amount(s, spell, {:total_mana_value, requirement}) do
    source = spell.ability && spell.ability.source

    for o <- s.battlefield,
        Target.matches?(s, o, requirement, spell.controller, source),
        reduce: 0,
        do: (n -> n + Target.mana_value(s, o))
  end

  # 105.1: how many colours there are among the permanents that meet a requirement.
  defp amount(s, spell, {:colours_among, requirement}) do
    source = spell.ability && spell.ability.source

    s.battlefield
    |> Enum.filter(&Target.matches?(s, &1, requirement, spell.controller, source))
    |> Enum.flat_map(&Characteristics.colours(s, &1))
    |> Enum.uniq()
    |> length()
  end

  # 509.1h: the creatures blocking the creature that triggered the ability.
  defp amount(s, spell, :blocking_subject) do
    subject = spell.ability && spell.ability.subject
    Enum.count(s.blocks, fn {_blocker, attacker} -> attacker == subject end)
  end

  defp amount(s, spell, {:greatest_toughness, _} = amount),
    do: Casting.reduction(s, spell.controller, amount)

  defp amount(s, spell, :speed), do: State.player(s, spell.controller).speed || 0

  defp amount(s, spell, {:exile_cards, types}),
    do: State.exile_count(s, spell.controller, types)

  # The cards of those types its controller owns in exile and in their graveyard.
  defp amount(s, spell, {:exile_and_graveyard_cards, types}),
    do: State.exile_and_graveyard_count(s, spell.controller, types)

  defp amount(s, spell, :library_cards),
    do: length(State.player(s, spell.controller).library)

  # "The number of creature cards in your graveyard".
  defp amount(s, spell, {:graveyard_matching, filters}),
    do: Casting.reduction(s, spell.controller, {:graveyard_matching, filters})

  defp amount(s, spell, {:graveyard_cards, types}),
    do:
      Enum.count(
        State.player(s, spell.controller).graveyard,
        &(types == :any or Enum.any?(types, fn t -> t in &1.card.types end))
      )

  defp amount(s, _spell, {:all_graveyard_cards, types}),
    do:
      Enum.sum(
        for p <- s.order,
            do:
              Enum.count(
                State.player(s, p).graveyard,
                &(types == :any or Enum.any?(types, fn t -> t in &1.card.types end))
              )
      )

  defp amount(s, spell, {:card_types_among, :graveyard}),
    do: State.graveyard_card_types(s, [spell.controller])

  defp amount(s, spell, {:card_types_among, :discarded_this_way}) do
    s.events
    |> Enum.take_while(
      &(not match?({k, _, id} when k in [:resolve, :resolve_ability] and id == spell.id, &1))
    )
    |> Enum.flat_map(fn
      {:discard, p, name, _} when p == spell.controller -> [%{card: Card.get_any(name)}]
      _ -> []
    end)
    |> Card.types_among()
  end

  defp amount(s, _spell, {:card_types_among, :all_graveyards}),
    do: State.graveyard_card_types(s, s.order)

  defp amount(s, spell, {:opponents_graveyard_cards, types}),
    do: State.graveyard_count(s, Enum.reject(s.order, &(&1 == spell.controller)), types)

  defp amount(s, spell, {:different_mana_values, requirement}) do
    source = spell.ability && spell.ability.source

    s.battlefield
    |> Enum.filter(&Target.matches?(s, &1, requirement, spell.controller, source))
    |> Enum.map(&Card.mana_value(&1.card))
    |> Enum.uniq()
    |> length()
  end

  # 119.3: the life the opponent (with two players) has lost this turn.
  defp amount(s, spell, :opponent_life_lost) do
    for event <- State.this_turn(s), reduce: 0 do
      n -> n + life_lost_by(event, spell.controller)
    end
  end

  # 700.2: how many modes were chosen for the spell the ability triggered on.
  defp amount(s, spell, :modes_chosen) do
    subject = spell.ability && spell.ability.subject
    chosen = Enum.find_value(s.stack, &(&1.id == subject && &1.modes))
    length(chosen || [])
  end

  defp amount(s, _spell, {:graveyards_of, n}), do: State.graveyards_of(s, n)

  defp amount(s, spell, {:different_names, requirement}),
    do: Condition.different_names(s, requirement, spell.controller, spell)

  defp amount(s, spell, {:creature_types_among, requirement}),
    do: Condition.creature_types_among(s, requirement, spell.controller, spell)

  # 120.4a: the excess of the latest damage this spell or ability dealt to a creature.
  defp amount(s, spell, :returned_this_way),
    do: Enum.count(s.events, &(&1 == {:returned_to_hand, spell.id, spell.controller}))

  defp amount(s, spell, {:exiled_cards_this_way, types}),
    do: s |> cards_exiled_this_way(spell, types) |> length()

  # "The number of creatures attacking you": the player, not a planeswalker (506.3a).
  defp amount(s, spell, :attacking_you) do
    Enum.count(s.attackers, fn id ->
      not is_map_key(s.attack_targets, id) and
        match?(%{controller: c} when c != spell.controller, State.permanent(s, id))
    end)
  end

  defp amount(s, spell, :greatest_graveyard_power) do
    for %{card: card} <- State.player(s, spell.controller).graveyard,
        Card.creature?(card),
        is_integer(card.power),
        reduce: 0,
        do: (n -> max(n, card.power))
  end

  # Of what was dealt to a target, by whatever dealt it ("fights ... If the creature the opponent
  # controls is dealt excess damage this way").
  defp amount(s, spell, {:excess_damage_to, i}) do
    with {:permanent, id} <- Enum.at(spell.targets, i) do
      s
      |> events_of(spell)
      |> Enum.find_value(0, fn
        {:excess_damage, _source, {:permanent, ^id}, n} -> n
        _ -> nil
      end)
    else
      _ -> 0
    end
  end

  defp amount(s, spell, {:most_sharing_type, requirement}) do
    source = spell.ability && spell.ability.source

    Characteristics.most_sharing_type(
      s,
      Enum.filter(s.battlefield, &Target.matches?(s, &1, requirement, spell.controller, source))
    )
  end

  defp amount(s, spell, {:counters_among, kind, requirement}) do
    source = spell.ability && spell.ability.source

    Enum.sum(
      for o <- s.battlefield,
          Target.matches?(s, o, requirement, spell.controller, source),
          do:
            if(kind == :any,
              do: Enum.sum(Map.values(o.counters)),
              else: Map.get(o.counters, kind, 0)
            )
    )
  end

  defp amount(s, spell, :excess_damage) do
    id = (spell.ability && spell.ability.source) || spell.id

    Enum.find_value(s.events, 0, fn
      {:excess_damage, ^id, _target, n} -> n
      _ -> nil
    end)
  end

  # The spells of those types cast earlier this turn than the one that triggered the ability.
  defp amount(s, spell, {:spells_cast_before, types}) do
    subject = spell.ability && Map.get(spell.ability, :subject)

    s.events
    |> Enum.drop_while(&(not match?({:cast, _, _, ^subject}, &1)))
    |> Enum.drop(1)
    |> Enum.take_while(&(not match?({:turn, _, _}, &1)))
    |> Enum.count(fn
      {:cast, _, _, _} when types == :any ->
        true

      {:cast, p, name, _} when p == spell.controller ->
        Enum.any?(types, &(&1 in Card.get_any(name).types))

      _ ->
        false
    end)
  end

  # The counters of a kind on the object the ability triggered on, as it last existed.
  defp amount(s, spell, {:subject_counters, kind}) do
    case known(s, spell.ability.subject) do
      %{counters: counters} when kind == :any -> counters |> Map.values() |> Enum.sum()
      %{counters: counters} -> Map.get(counters, kind, 0)
      _ -> 0
    end
  end

  # 105.1: the card types among the spells they've cast this turn.
  defp amount(s, spell, :card_types_cast_this_turn) do
    events = [{:cast, {:spell, [{:controller, :you}]}, %{}}]

    s
    |> Triggers.happened_to(events, spell.controller, nil, nil)
    |> Enum.flat_map(& &1.card.types)
    |> Enum.uniq()
    |> length()
  end

  # The cards from the top of their library down to the `n`th of a kind; all if there are fewer.
  defp amount(s, spell, {:cards_until, kind, n}) do
    left = amount(s, spell, n)
    library = State.player(s, spell.controller).library

    if left <= 0 do
      0
    else
      Enum.reduce_while(library, {0, left}, fn o, {seen, left} ->
        left = if card_kind?(o.card, kind), do: left - 1, else: left
        if left == 0, do: {:halt, {seen + 1, 0}}, else: {:cont, {seen + 1, left}}
      end)
      |> elem(0)
    end
  end

  # The difference between a creature's power and toughness, as it is or last existed.
  defp amount(s, spell, {:pt_difference, :subject}) do
    id = spell.ability.subject

    case {State.permanent(s, id), s.last_known} do
      {%{} = o, _} -> abs(Characteristics.power(s, o) - Characteristics.toughness(s, o))
      {nil, %{^id => %{power_toughness: {power, toughness}}}} -> abs(power - toughness)
      _ -> 0
    end
  end

  # The spells and abilities this countered.
  defp amount(s, spell, :countered_now),
    do: Enum.count(this_way(s, spell), &match?({:counter, _, _, _}, &1))

  # The permanents among its targets that aren't there any more ("returned to its owner's hand
  # this way"): it does nothing else to them.
  defp amount(s, spell, :returned_now),
    do: Enum.count(spell.targets, &(match?({:permanent, _}, &1) and gone?(s, &1)))

  # The life of another player ("that player loses half their life").
  # The amount as it is for another player: "the number of cards in that player's hand".
  defp amount(s, spell, {:as_player, who, amount}) do
    case who(s, spell, who) do
      nil -> 0
      p -> amount(s, %{spell | controller: p}, amount)
    end
  end

  # 208.1, 202.3, 122.1: a measure of something, as it is or as it last existed (608.2h);
  # 107.1b: never less than 0.
  defp amount(s, spell, {:measure, measure, of}) do
    case measured(s, spell, of) do
      nil -> 0
      object -> max(measure(s, object, measure), 0)
    end
  end

  # How much the spell or ability did so far.
  defp amount(s, spell, {:total_this_way, what}) do
    Enum.sum(
      for event <- this_way(s, spell) do
        case {what, event} do
          {:damage, {kind, _, _, n}} when kind in [:damage, :combat_damage] -> n
          {:damage, {:infect_damage, _, _, n, _}} -> n
          {:life_lost, {:lose_life, _, n}} -> n
          {:life_gained, {:gain_life, _, n}} -> n
          _ -> 0
        end
      end
    )
  end

  # "The greatest number of cards a player discarded this way."
  defp amount(s, spell, {:most_this_way, kind}) do
    for({^kind, p, _, _} <- this_way(s, spell), do: p)
    |> Enum.frequencies()
    |> Map.values()
    |> Enum.max(fn -> 0 end)
  end

  # What it was done to, of these qualities as a card.
  defp amount(s, spell, {:done_this_way, what, filters}),
    do: length(done_this_way(s, spell, what, filters))

  # Their total power, the greatest mana value among them.
  defp amount(s, spell, {:measured_this_way, how, measure, {:done_this_way, what, filters}}) do
    measures = for o <- done_this_way(s, spell, what, filters), do: measure(s, o, measure)
    if how == :total, do: max(Enum.sum(measures), 0), else: Enum.max([0 | measures])
  end

  defp amount(s, spell, {:different_powers, requirement}) do
    for(
      o <- s.battlefield,
      Target.matches?(s, o, requirement, spell.controller, spell.ability && spell.ability.source),
      uniq: true,
      do: Characteristics.power(s, o)
    )
    |> length()
  end

  defp amount(s, spell, {:max, a, b}), do: max(amount(s, spell, a), amount(s, spell, b))
  defp amount(s, spell, :energy), do: State.player(s, spell.controller).energy

  defp amount(s, spell, :tokens_created) do
    p = spell.controller
    Enum.count(State.this_turn(s), &match?({:create_token, ^p, _, _}, &1))
  end

  defp amount(s, spell, {:different_card_values, types}) do
    for(
      o <- State.player(s, spell.controller).graveyard,
      types == :any or Enum.any?(types, &(&1 in o.card.types)),
      uniq: true,
      do: Card.mana_value(o.card)
    )
    |> length()
  end

  defp amount(s, spell, {:total_toughness, requirement}),
    do: Casting.reduction(s, spell.controller, {:total_toughness, requirement})

  defp amount(s, spell, {:party, :you}), do: Doppelgang.Tally.party(s, spell.controller)

  # "The damage dealt to you this turn."
  defp amount(s, spell, :damage_taken) do
    you = {:player, spell.controller}

    Enum.sum(
      for event <- State.this_turn(s) do
        case event do
          {kind, _, ^you, n} when kind in [:damage, :combat_damage] -> n
          {:infect_damage, _, ^you, n, _} -> n
          _ -> 0
        end
      end
    )
  end

  defp amount(s, spell, {:life_of, who}) do
    case who(s, spell, who) do
      nil -> 0
      p -> State.player(s, p).life
    end
  end

  defp amount(s, spell, :life_total), do: State.player(s, spell.controller).life
  defp amount(s, spell, :life_gained), do: State.life_gained(s, spell.controller)

  defp amount(s, spell, {:total_power, requirement}) do
    source = spell.ability && spell.ability.source

    for o <- s.battlefield,
        Target.matches?(s, o, requirement, spell.controller, source),
        reduce: 0,
        do: (n -> n + Characteristics.power(s, o))
  end

  defp amount(s, spell, {:sharing_type, requirement}) do
    source = spell.ability && spell.ability.source
    subject = spell.ability && spell.ability.subject

    case State.permanent(s, subject) do
      nil ->
        0

      it ->
        types = creature_types(s, it)

        Enum.count(s.battlefield, fn o ->
          o.id != it.id and Target.matches?(s, o, requirement, spell.controller, source) and
            Enum.any?(creature_types(s, o), &(&1 in types))
        end)
    end
  end

  defp amount(s, spell, {:greatest_power, requirement}) do
    source = spell.ability && spell.ability.source

    for o <- s.battlefield,
        Target.matches?(s, o, requirement, spell.controller, source),
        reduce: 0,
        do: (n -> max(n, Characteristics.power(s, o)))
  end

  defp amount(s, spell, {:greatest_mana_value, requirement}) do
    source = spell.ability && spell.ability.source

    for o <- s.battlefield,
        Target.matches?(s, o, requirement, spell.controller, source),
        reduce: 0,
        do: (n -> max(n, Target.mana_value(s, o)))
  end

  # The spells the player the ability is about has cast this turn that fit.
  defp amount(s, spell, {:spells_cast_by, :event_player, filters}) do
    p = Map.get(spell.ability || %{}, :player)
    if p, do: Doppelgang.Triggers.happened(s, [{:cast, {:spell, filters}, %{}}], p, nil), else: 0
  end

  # 607.2a.
  # 106.3: what's asked of a permanent spell's mana, its permanent remembers.
  defp amount(s, spell, {:mana_from, subtype}) do
    o = if spell.ability, do: known(s, spell.ability.source), else: spell
    if o, do: Enum.count(o.mana_from, fn {_, subtypes} -> subtype in subtypes end), else: 0
  end

  # 701.58b: a permanent card put into their graveyard, from anywhere, each time.
  defp amount(s, spell, :times_descended) do
    p = spell.controller

    Enum.count(State.this_turn(s), fn
      {:graveyard_card, :enter, ^p, _from, name, _id} -> Card.permanent?(Card.get_any(name))
      _ -> false
    end)
  end

  defp amount(s, spell, :power_of_subjects) do
    Enum.sum(
      for id <- Map.get(spell.ability, :subjects, []) do
        case {State.permanent(s, id), s.last_known[id]} do
          {%{} = o, _} -> max(Characteristics.power(s, o), 0)
          {nil, %{power_toughness: {power, _}}} -> max(power, 0)
          _ -> 0
        end
      end
    )
  end

  # 702.167c: of the cards used to craft the source.
  defp amount(s, spell, :exiled_total_mana_value) do
    cards = Target.exiled_with(s, spell.ability && spell.ability.source)
    Enum.sum(for c <- cards, do: Card.mana_value(c.card))
  end

  defp amount(s, spell, {:at_least, n, q}), do: max(n, amount(s, spell, q))

  # Of the last surveil for so many, those that stayed on top of the library.
  defp amount(s, spell, {:surveilled_on_top, _n}) do
    Enum.find_value(this_way(s, spell), 0, fn
      {:surveil, p, top, _} when p == spell.controller -> top
      _ -> nil
    end)
  end

  defp amount(s, spell, :cards_exiled_with_source),
    do: length(Target.exiled_with(s, spell.ability && spell.ability.source))

  # 205.2a: of the card types, those the permanents that fit have among them.
  defp amount(s, spell, {:card_types_among, {_, _} = requirement}) do
    source = spell.ability && spell.ability.source

    s.battlefield
    |> Enum.filter(&Target.matches?(s, &1, requirement, spell.controller, source))
    |> Enum.flat_map(&Characteristics.types(s, &1))
    |> Enum.uniq()
    |> length()
  end

  defp amount(s, spell, {:occurrences, events}),
    do:
      Doppelgang.Triggers.happened(
        s,
        events,
        spell.controller,
        spell.ability && spell.ability.source
      )

  defp amount(s, spell, {:removed_this_way, kind}),
    do: Enum.sum(for {:remove_counters, _, ^kind, n} <- this_way(s, spell), do: n)

  defp amount(s, spell, {:this_way, events}),
    do:
      Triggers.happened(
        s,
        events,
        spell.controller,
        spell.ability && spell.ability.source,
        this_way(s, spell)
      )

  defp amount(_s, spell, {:as_cast, _} = fact), do: Map.get(spell.as_cast, fact, 0)

  defp amount(s, spell, {:count, requirement}),
    do:
      Enum.count(
        s.battlefield,
        &Target.matches?(
          s,
          &1,
          requirement,
          spell.controller,
          spell.ability && spell.ability.source
        )
      )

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

  defp amount(s, spell, {:now, amount}), do: amount(s, spell, amount)

  # The mana value of the spell or permanent that triggered the ability, as it is or last existed.
  defp amount(s, spell, {:mana_value, :subject}) do
    id = spell.ability && spell.ability.subject

    case Enum.find(s.stack, &(&1.id == id)) do
      nil ->
        object = State.permanent(s, id) || get_in(s.last_known, [id, :object])
        # 202.3e: a spell that has left the stack still had its X there.
        cond do
          object == nil ->
            0

          is_map_key(s.last_known, id) and not Card.permanent?(object.card) ->
            Card.mana_value(object.card, object.x || 0)

          true ->
            Card.mana_value(object.card)
        end

      object ->
        Card.mana_value(object.card, object.x || 0)
    end
  end

  # The mana value of a target, a spell or a permanent, as it is or last existed (608.2h).
  defp amount(s, spell, {:mana_value, i}) when is_integer(i) do
    with {_, id} <- Enum.at(spell.targets, i),
         found when found != nil <- found(s, id) do
      found |> as_found() |> worth()
    else
      _ -> 0
    end
  end

  defp amount(_s, spell, :cost_sacrificed_power), do: max(spell.sacrificed_power || 0, 0)
  defp amount(_s, spell, :cost_sacrificed_mana_value), do: spell.sacrificed_mana_value || 0

  defp amount(s, %{ability: %{source: id}}, :times_mutated),
    do: Enum.count(State.this_game(s), &(&1 == {:mutates, id}))

  defp amount(s, spell, :experience), do: State.player(s, spell.controller).experience

  # "If that player has more cards in hand than you, ... equal to the difference."
  defp amount(s, spell, :fewer_cards_in_hand) do
    [theirs] = for p <- s.order, p != spell.controller, do: length(State.hand(s, p))
    max(theirs - length(State.hand(s, spell.controller)), 0)
  end

  defp amount(s, spell, {:difference, a, b}), do: abs(amount(s, spell, a) - amount(s, spell, b))

  # A target's power, as it is now (0 if it has left the battlefield); the triggering
  # object's, as it last existed if it has left.
  defp amount(s, spell, {:power, :subject}) do
    id = spell.ability && spell.ability.subject

    case {State.permanent(s, id), s.last_known} do
      {%{} = o, _} -> Characteristics.power(s, o)
      {nil, %{^id => %{power_toughness: {power, _}}}} -> power
      _ -> 0
    end
  end

  # "The amount of {E} paid this way".
  defp amount(s, spell, :energy_paid) do
    Enum.sum(
      for {:energy, p, n} when n < 0 and p == spell.controller <- events_of(s, spell), do: -n
    )
  end

  # 105.2: how many colours a target is, or was as it last existed.
  defp amount(s, spell, {:colours_of, :subject}) do
    id = spell.ability && Map.get(spell.ability, :subject)

    case Enum.find(s.stack, &(&1.id == id)) || known(s, id) do
      nil -> 0
      %{card: card} -> length(Card.colours(card))
    end
  end

  defp amount(s, spell, {:colours_of, i}) do
    with {:permanent, id} <- Enum.at(spell.targets, i),
         %Object{} = o <- State.permanent(s, id) || get_in(s.last_known, [id, :object]) do
      length(Characteristics.colours(s, o))
    else
      _ -> 0
    end
  end

  defp amount(s, spell, {:power, i}) do
    case Enum.at(spell.targets, i) do
      {:permanent, id} ->
        # 608.2h: or as it last existed ("its controller amasses X, where X is its power").
        case {State.permanent(s, id), s.last_known} do
          {%{} = o, _} -> Characteristics.power(s, o)
          {nil, %{^id => %{power_toughness: {power, _}}}} -> max(power, 0)
          _ -> 0
        end

      _ ->
        0
    end
  end

  # 608.2h: a target's (or the source's) toughness, or as it last existed on the battlefield.
  defp amount(s, spell, {:toughness, which}) do
    id =
      case which do
        w when w in [:source, :source_card] -> spell.ability && spell.ability.source
        :subject -> spell.ability && spell.ability.subject
        # "Its toughness", of what was sacrificed for the ability.
        :it -> sacrificed_for(s, spell)
        i -> with {:permanent, id} <- Enum.at(spell.targets, i), do: id, else: (_ -> nil)
      end

    case {State.permanent(s, id), s.last_known} do
      {%{} = o, _} -> Characteristics.toughness(s, o)
      {nil, %{^id => %{power_toughness: {_, toughness}}}} -> toughness
      _ -> 0
    end
  end

  defp amount(s, _spell, :revealed_mana_value),
    do:
      Enum.find_value(s.events, 0, fn
        {:revealed_top, _p, n} -> n
        _ -> nil
      end)

  # 607.2a: the mana value of the card the source's ability exiled.
  defp amount(s, spell, :exiled_mana_value) do
    with {owner, id} <- exiled(s, spell),
         %Object{card: card} <- Enum.find(State.player(s, owner).exile, &(&1.id == id)) do
      Card.mana_value(card)
    else
      _ -> 0
    end
  end

  # The card this spell or ability exiled last.
  defp amount(s, spell, :exiled_this_way_mana_value) do
    with {owner, id} <- exiled_now(s, spell),
         %Object{card: card} <- Enum.find(State.player(s, owner).exile, &(&1.id == id)) do
      Card.mana_value(card)
    else
      _ -> 0
    end
  end

  # "The mana value of that card", the one it returned from a graveyard.
  # 303.4d, 301.5a: the Auras and Equipment on what the ability triggered on.
  defp amount(s, spell, {:attached_to_subject, requirement}) do
    Enum.count(
      s.battlefield,
      &(&1.attached_to == spell.ability.subject and
          Target.matches?(s, &1, requirement, spell.controller))
    )
  end

  # (To a hand, or to the battlefield.)
  defp amount(s, spell, :returned_mana_value) do
    to_hand =
      Enum.find_value(events_of(s, spell), fn
        {:return_from_graveyard, _owner, name} -> Card.mana_value(Card.get_any(name))
        _ -> nil
      end)

    case to_hand || entered(s, spell) do
      n when is_integer(n) -> n
      %{card: card} -> Card.mana_value(card)
      nil -> 0
    end
  end

  defp amount(s, spell, :put_into_graveyard_this_way) do
    p = spell.controller
    Enum.count(events_of(s, spell), &match?({:mill, ^p, _name}, &1))
  end

  defp amount(s, spell, :shuffled_in_this_way) do
    Enum.find_value(events_of(s, spell), 0, fn
      {:shuffled_in, _p, n} -> n
      _ -> nil
    end)
  end

  defp amount(s, spell, :returned_power) do
    Enum.find_value(events_of(s, spell), 0, fn
      {:return_from_graveyard, _owner, name} ->
        case Card.get_any(name).power do
          n when is_integer(n) -> max(n, 0)
          _ -> 0
        end

      _ ->
        nil
    end)
  end

  # The permanent exiled by this spell or ability, as it last existed on the battlefield: a
  # copy's or a token's, not the card's in exile.
  defp amount(s, spell, :exiled_permanent_mana_value) do
    Enum.find_value(events_of(s, spell), 0, fn
      {:leaves, _owner, _name, id, :exile} -> Card.mana_value(s.last_known[id].object.card)
      _ -> nil
    end)
  end

  # 608.2h: the source's power, or as it last existed on the battlefield.
  defp amount(s, spell, :source_mana_value) do
    source = spell.ability && spell.ability.source

    case State.permanent(s, source) || get_in(s.last_known, [source, :object]) do
      %Object{card: card} -> Card.mana_value(card)
      nil -> Card.mana_value(spell.card)
    end
  end

  # The cards the instruction before milled: as many `{:mill, ...}` events as the latest
  # `{:milled, player, ids}` names.
  defp amount(s, _spell, :milled_mana_value) do
    case Enum.drop_while(s.events, &(not match?({:milled, _, _}, &1))) do
      [{:milled, _, ids} | earlier] ->
        for({:mill, _, name} <- earlier, do: Card.mana_value(Card.get_any(name)))
        |> Enum.take(length(ids))
        |> Enum.sum()

      _ ->
        0
    end
  end

  defp amount(s, spell, {:power_of_two, n}), do: Integer.pow(2, amount(s, spell, n))

  defp amount(s, spell, {:target_hand_cards, i}) do
    case Enum.at(spell.targets, i) do
      {:player, p} -> length(State.hand(s, p))
      _ -> 0
    end
  end

  defp amount(s, spell, :namesakes_in_graveyards) do
    for {_, player} <- s.players, o <- player.graveyard, reduce: 0 do
      n -> if o.card.name == spell.card.name, do: n + 1, else: n
    end
  end

  defp amount(s, spell, :namesakes_in_graveyard),
    do:
      Enum.count(State.player(s, spell.controller).graveyard, &(&1.card.name == spell.card.name))

  # X of the spell that triggered the ability.
  # What left the battlefield as this destroyed it, wherever it went instead (614.1a).
  # The cards put into the graveyard of the player the source is on this turn.
  defp amount(s, spell, :into_host_graveyard) do
    with %{attached_to: {:player, p}} <- known(s, spell.ability.source) do
      s |> State.this_turn() |> Enum.count(&match?({:graveyard_card, :enter, ^p, _, _, _}, &1))
    else
      _ -> 0
    end
  end

  # 119.3, 119.4: from damage, loss or payment.
  defp amount(s, spell, :life_lost), do: State.life_lost(s, spell.controller)

  defp amount(s, spell, :damage_to_source) do
    source = spell.ability.source
    Enum.sum(for {:dealt_damage, _, _, ^source, n, _} <- State.this_turn(s), do: n)
  end

  # (Of those anyone may look at: a card face down has no mana value, 406.3.)
  defp amount(s, spell, :own_exile_mana_value) do
    Enum.sum(
      for q <- s.order,
          o <- State.player(s, q).exile,
          o.owner == spell.controller and not o.token and o.seers == nil,
          do: Card.mana_value(o.card)
    )
  end

  # "The total number of creatures those players control": of the players targeted.
  defp amount(s, spell, :creatures_of_target_players) do
    players = for {:player, p} <- spell.targets, uniq: true, do: p
    Enum.count(s.battlefield, &(&1.controller in players and Characteristics.creature?(s, &1)))
  end

  # "Their total power": of the creatures sacrificed since it began to resolve, as they last were, or
  # of those the ability is about ("whenever you attack with one or more Wraiths").
  defp amount(s, spell, :sacrificed_this_way_power) do
    powers =
      for {:sacrifice, _, _, id} <- this_way(s, spell),
          %{power_toughness: {power, _}} when power != nil <- [s.last_known[id]],
          do: power

    if powers == [] and spell.ability != nil and Map.get(spell.ability, :subjects, []) != [],
      do: amount(s, spell, :power_of_subjects),
      else: max(Enum.sum(powers), 0)
  end

  defp amount(s, spell, :exiled_from_hand_this_way),
    do: length(exiled_cards(s, spell, {:this_way_from, :hand}))

  defp amount(s, spell, :control_gained_this_way),
    do: Enum.count(this_way(s, spell), &match?({:gain_control, _, _}, &1))

  # 105.2: the pairs of colours there are among their permanents of exactly two.
  defp amount(s, spell, :colour_pairs) do
    pairs =
      for o <- s.battlefield,
          o.controller == spell.controller,
          [_, _] = pair <- [Enum.sort(Characteristics.colours(s, o))],
          uniq: true,
          do: pair

    length(pairs)
  end

  # `:namesake`: named as the spell is.
  defp amount(s, spell, {:own_exile_and_graveyard, filters}) do
    p = State.player(s, spell.controller)
    exiled = for q <- s.order, o <- State.player(s, q).exile, o.owner == spell.controller, do: o

    filters =
      Enum.map(filters, fn {:any_of, groups} ->
        {:any_of,
         for(
           g <- groups,
           do: Enum.map(g, &if(&1 == :namesake, do: {:named, spell.card.name}, else: &1))
         )}
      end)

    # (406.3: face down in exile, a card has no name or type.)
    Enum.count(p.graveyard ++ Enum.filter(exiled, &(&1.seers == nil)), fn o ->
      not o.token and Enum.all?(filters, &Target.card_holds?(o.card, &1))
    end)
  end

  defp amount(s, spell, :destroyed_this_way) do
    Enum.count(
      this_way(s, spell),
      &(match?({:dies, _, _, _}, &1) or match?({:leaves, _, _, _, _}, &1))
    )
  end

  # What was paid for X of the ability's source, as it entered or as it was.
  defp amount(s, spell, :source_x) do
    o = known(s, spell.ability.source)
    (o && o.x) || 0
  end

  defp amount(s, spell, {:symbols_of_subject, colour}) do
    id = spell.ability.subject
    o = Enum.find(s.stack, &(&1.id == id)) || known(s, id)
    if o, do: Card.symbols_of(o.card, colour), else: 0
  end

  defp amount(s, spell, :subject_x) do
    id = spell.ability && Map.get(spell.ability, :subject)

    case Enum.find(s.stack, &(&1.id == id)) || get_in(s.last_known, [id, :object]) do
      %{x: x} when is_integer(x) -> x
      _ -> 0
    end
  end

  defp amount(s, spell, :source_toughness) do
    source = spell.ability && spell.ability.source

    case {State.permanent(s, source), s.last_known} do
      {%{} = o, _} -> Characteristics.toughness(s, o)
      {nil, %{^source => %{power_toughness: {_, toughness}}}} -> toughness
      {nil, _} -> spell.card.toughness || 0
    end
  end

  defp amount(s, spell, :source_power) do
    source = spell.ability && spell.ability.source

    case {State.permanent(s, source), s.last_known} do
      {%{} = o, _} -> Characteristics.power(s, o)
      {nil, %{^source => %{power_toughness: {power, _}}}} -> power
      {nil, _} -> spell.card.power || 0
    end
  end

  # What's counted all the time can be counted once too.
  defp amount(s, spell, amount) do
    source = spell.ability && State.permanent(s, spell.ability.source)

    if Doppelgang.Tally.counts?(amount),
      do: Doppelgang.Tally.count(s, source || spell, amount),
      else: raise(ArgumentError, "no such amount: #{inspect(amount)}")
  end

  # What `{:measure, _, of}` is of: an object where it is, or as it last existed on the
  # battlefield (`{:last, known}`), or just a card (a name in the events); nil for none.
  defp measured(s, spell, :source),
    do: (spell.ability && found(s, spell.ability.source)) || spell

  defp measured(s, spell, :subject), do: spell.ability && found(s, spell.ability.subject)

  defp measured(s, spell, :attached) do
    case spell.ability && attached_to(s, spell.ability.source) do
      id when is_integer(id) -> found(s, id)
      _ -> nil
    end
  end

  defp measured(s, spell, i) when is_integer(i) do
    case Enum.at(spell.targets, i) do
      {kind, id} when kind in [:permanent, :spell, :card] -> found(s, id)
      _ -> nil
    end
  end

  # (As it resolves, or else as a cost.)
  defp measured(s, spell, :sacrificed), do: found(s, done(s, spell, :sacrifice))
  defp measured(s, spell, :discarded), do: found(s, done(s, spell, :discard))

  defp measured(s, spell, :exiled) do
    with {_owner, id} <- exiled_now(s, spell) || exiled_to_pay(s, spell) || exiled(s, spell),
         do: found(s, id)
  end

  defp measured(s, spell, of) when of in [:returned, :milled, :revealed] do
    Enum.find_value(events_of(s, spell), fn
      {:return_from_graveyard, _owner, name} when of == :returned -> only_card(name)
      {:mill, _owner, name} when of == :milled -> only_card(name)
      {:reveal, _owner, name, _to} when of == :revealed -> only_card(name)
      _ -> nil
    end)
  end

  # As they are, or as they last were on the battlefield.
  defp done_this_way(s, spell, what, filters) do
    done =
      for event <- this_way(s, spell) do
        case {what, event} do
          {:sacrificed, {:sacrifice, _, _, id}} -> found(s, id)
          {:destroyed, {:leaves, _, _, id, _}} -> found(s, id)
          {:destroyed, {:dies, _, _, id}} -> found(s, id)
          {:exiled_from_play, {:leaves, _, _, id, :exile}} -> found(s, id)
          {:tapped, {:tap, id}} -> found(s, id)
          {:discarded, {:discard, _, _, id}} -> found(s, id)
          {:exiled, {:exiled_card, _, id}} -> found(s, id)
          {:milled, {:mill, _, name}} -> only_card(name)
          _ -> nil
        end
      end

    Enum.filter(done, fn
      nil -> false
      {:last, %{object: o}} -> done_to?(o, filters, spell)
      o -> done_to?(o, filters, spell)
    end)
  end

  defp done_to?(o, filters, spell) do
    Enum.all?(filters, fn
      :theirs -> o.controller == spell.controller
      :nontoken -> not o.token
      filter -> Target.card_holds?(o.card, filter)
    end)
  end

  defp only_card(name), do: %Object{id: nil, card: Card.get_any(name)}

  defp done(s, spell, kind) do
    Enum.find_value(events_of(s, spell), fn
      {^kind, _, _, id} -> id
      _ -> nil
    end) || paid(s, spell, kind)
  end

  defp exiled_to_pay(s, spell) do
    Enum.find_value(since_announced(s, spell) || [], fn
      {:exiled_card, owner, id} -> {owner, id}
      _ -> nil
    end)
  end

  # What was sacrificed or discarded first to pay for the spell or ability; of a triggered
  # ability, what was last.
  defp paid(s, spell, kind) do
    Enum.find_value(since_announced(s, spell) || State.this_turn(s), fn
      {^kind, p, _, id} when p == spell.controller -> id
      _ -> nil
    end)
  end

  # What has happened since the spell or activated ability was announced, first things first: its
  # costs are paid from then on (601.2h). What was paid for a spell was for its copies too (707.10).
  defp since_announced(s, spell) do
    made? = fn
      {said, _, _, id} when said in [:cast, :activate] and id == spell.id -> true
      {:cast, _, name, _} when spell.copy -> name == spell.card.name
      _ -> false
    end

    case Enum.split_while(s.events, &(not made?.(&1))) do
      {_, []} -> nil
      {since, _} -> Enum.reverse(since)
    end
  end

  defp found(_s, nil), do: nil

  defp found(s, id) do
    State.permanent(s, id) || last(s.last_known[id]) || Enum.find(s.stack, &(&1.id == id)) ||
      Enum.find_value(s.players, fn {_, p} ->
        Enum.find(p.graveyard ++ p.exile ++ p.hand, &(&1.id == id))
      end)
  end

  defp as_found({:last, %{object: o}}), do: o
  defp as_found(o), do: o

  # 202.3e: X counts for what is, or last was, on the stack.
  defp worth(%{entered: nil} = o), do: Card.mana_value(o.card, o.x)
  defp worth(o), do: Card.mana_value(o.card)

  defp last(nil), do: nil
  defp last(%{power_toughness: _} = known), do: {:last, known}
  defp last(%{object: o}), do: o

  defp measure(_s, {:last, %{power_toughness: {n, _}}}, :power), do: n || 0
  defp measure(_s, {:last, %{power_toughness: {_, n}}}, :toughness), do: n || 0
  defp measure(_s, {:last, _}, kind) when kind in [:power, :toughness], do: 0
  defp measure(_s, {:last, %{object: o}}, :mana_value), do: Card.mana_value(o.card)
  defp measure(s, {:last, %{object: o}}, kind), do: measure(s, o, kind)

  # 202.3e: with X as chosen for a spell, and 0 for a permanent.
  defp measure(s, o, :mana_value) do
    if State.permanent(s, o.id), do: Card.mana_value(o.card), else: Card.mana_value(o.card, o.x)
  end

  # 201.2: the cards in graveyards of the same name.
  defp measure(s, {:last, %{object: o}}, :namesakes), do: measure(s, o, :namesakes)

  defp measure(s, o, :namesakes) do
    for {_, player} <- s.players,
        card <- player.graveyard,
        card.card.name == o.card.name,
        reduce: 0 do
      n -> n + 1
    end
  end

  defp measure(s, o, :colours), do: length(Characteristics.colours(s, o))

  defp measure(_s, o, {:counters, :any}), do: o.counters |> Map.values() |> Enum.sum()
  defp measure(_s, o, {:counters, kind}), do: Map.get(o.counters, kind, 0)

  defp measure(s, o, kind) do
    if State.permanent(s, o.id) do
      if kind == :power, do: Characteristics.power(s, o), else: Characteristics.toughness(s, o)
    else
      case Map.get(o.card, kind) do
        n when is_integer(n) -> n
        _ -> 0
      end
    end
  end

  # 701.40a: a card of `p`'s library put onto the battlefield face down, a 2/2 creature; 701.58a:
  # cloaked, one with ward {2}. (It may be exiled instead.)
  # (`by`: who controls it, if not its owner.)
  defp manifest(s, p, id, how, zone \\ :library, by \\ nil) do
    cards = Map.fetch!(State.player(s, p), zone)
    card = Card.face_down(Enum.find(cards, &(&1.id == id)).card)
    card = if how == :cloak, do: %{card | ward: [2]}, else: card
    {manifested, s} = State.move(s, p, zone, id, :battlefield, :top, card)

    s =
      if by in [nil, p] or State.permanent(s, manifested.id) == nil,
        do: s,
        else: State.update_permanent(s, manifested.id, &Object.controlled_by(&1, by))

    if State.permanent(s, manifested.id),
      do: State.event(s, {:put_onto_battlefield, p, manifested.card.name, manifested.id}),
      else: s
  end

  # Whether the target was dealt damage since the spell or ability began to resolve.
  defp damaged_now?(s, spell, target) do
    Enum.any?(this_way(s, spell), fn
      {kind, _, ^target, n} when kind in [:damage, :combat_damage] -> n > 0
      {:infect_damage, _, ^target, n, _} -> n > 0
      _ -> false
    end)
  end

  # "Up to two ... cards with different names": what's still to be searched for has another name.
  # (Another than each found so far: the requirement stays, for the cards after it.)
  defp differently(groups, found) when is_list(groups) do
    for group <- groups do
      Enum.flat_map(group, fn
        :different_names -> [:different_names, {:not_named, [found.card.name]}]
        f -> [f]
      end)
    end
  end

  defp differently(filter, _found), do: filter

  defp differently_named(effects, found) do
    for effect <- effects do
      case effect do
        {:search_card, groups, to} ->
          {:search_card, differently(groups, found), to}

        effect ->
          effect
      end
    end
  end

  # The card that fits, just put into its controller's graveyard and still there.
  # (`:anyones`: whoever's graveyard it is.)
  defp put_in_graveyard(s, spell, filters) do
    p = spell.controller
    anyones? = :anyones in filters
    filters = List.delete(filters, :anyones)

    # An amount is what it is as the effect asks (608.2h).
    filters =
      Enum.map(filters, fn
        {:max_mana_value, {:amount, q}} -> {:max_mana_value, amount(s, spell, q)}
        filter -> filter
      end)

    Enum.find_value(events_of(s, spell), fn
      {:graveyard_card, :enter, q, _from, name, id} when q == p or anyones? ->
        if Enum.any?(State.player(s, q).graveyard, &(&1.id == id)) and
             Enum.all?(filters, &Target.card_holds?(Card.get_any(name), &1)),
           do: id

      _ ->
        nil
    end)
  end

  # The events since the spell or ability began to resolve, newest first.
  defp this_way(s, spell) do
    Enum.take_while(
      s.events,
      &(not match?(
          {kind, _, id} when kind in [:resolve, :resolve_ability] and id == spell.id,
          &1
        ))
    )
  end

  # 608.2b: a spell that doesn't resolve goes to its owner's graveyard (or to exile, 702.34a):
  # what happens "as it resolves" (an Adventure's exile, 715.3d, an Omen's shuffle, buyback,
  # rebound) doesn't.
  defp fizzle(s, spell) do
    s = State.event(s, {:fizzle, spell.card.name, spell.id})

    if spell.ability != nil or spell.copy do
      finish(s, spell)
    else
      spell = Enum.find(s.stack, spell, &(&1.id == spell.id))
      {_, s} = State.move(s, spell.owner, :stack, spell.id, off_stack(spell))
      s
    end
  end

  # An ability that has resolved just leaves the stack (it's not a card), and so does a copy
  # of a spell (707.10a: it ceases to exist).
  defp finish(s, %Object{} = object) when object.ability != nil or object.copy,
    do: %{s | stack: Enum.reject(s.stack, &(&1.id == object.id))}

  # 608.2n: an instant or sorcery goes to its owner's graveyard as the last step of resolving
  # (702.34a: to exile, if cast with flashback; 702.27a: to its owner's hand, with buyback).
  defp finish(s, spell) do
    case Enum.find(s.stack, &(&1.id == spell.id)) do
      nil -> s
      # As it is on the stack now: it may have said it's exiled.
      %{then_exile: exiled?} -> finish_spell(s, %{spell | then_exile: exiled?})
    end
  end

  defp finish_spell(s, spell) do
    to = if spell.buyback and not spell.flashback, do: :hand, else: off_stack(spell)
    # Where it goes itself comes before "if it would be put into a graveyard, exile it".
    itself? =
      to in [:graveyard, :library_bottom] or
        (spell.then_exile in [true, :plotted] and not spell.flashback)

    cond do
      # 715.4: an Adventure that resolves is exiled instead, and the player who cast it may
      # cast the card (its creature) from exile later.
      spell.cast_with == :adventure and itself? ->
        {exiled, s} = State.move(s, spell.owner, :stack, spell.id, :exile)
        by = if spell.controller != spell.owner, do: spell.controller

        s =
          State.update_card(
            s,
            exiled.id,
            &%{&1 | may_cast: {:on_adventure, s.turn}, cast_by: by}
          )

        State.event(s, {:on_adventure, spell.owner, exiled.card.name})

      # An Omen that resolves is shuffled into its owner's library instead.
      spell.cast_with == :omen and itself? ->
        {_, s} = State.move(s, spell.owner, :stack, spell.id, :library)
        s |> State.shuffle_library(spell.owner) |> State.event({:omen, spell.owner})

      true ->
        finish_card(s, spell, to)
    end
  end

  # Paradigm: a resolved spell is exiled, and the first with its name is remembered. (A copy
  # ceases to exist.)
  defp finish_card(s, %{card: %{paradigm: true}} = spell, to) when to == :graveyard do
    key = {:paradigm, spell.controller, spell.card.name}
    s = if key in s.events, do: s, else: State.event(s, key)

    if spell.copy,
      do: finish_card(s, %{spell | card: %{spell.card | paradigm: false}}, to),
      else: elem(State.move(s, spell.owner, :stack, spell.id, :exile), 1)
  end

  # "If that spell would be put into a graveyard, put it on the bottom of its owner's library instead."
  defp finish_card(s, spell, :library_bottom),
    do: s |> State.move(spell.owner, :stack, spell.id, :library, :bottom) |> elem(1)

  defp finish_card(s, spell, to) do
    # 702.88a: rebound, cast from the hand, exiles it instead, to be cast at the next upkeep.
    if spell.card.rebound and spell.cast_from == :hand and to == :graveyard do
      {exiled, s} = State.move(s, spell.owner, :stack, spell.id, :exile)
      State.may_cast(s, spell.owner, exiled.id, {:rebound, s.turn})
    else
      {moved, s} = State.move(s, spell.owner, :stack, spell.id, to)

      # "Exile that card with a dream counter on it."
      s =
        case spell.then_exile do
          {:suspended, n} when to != :hand and not spell.copy ->
            State.update_card(s, moved.id, &%{&1 | counters: %{time: n}, suspended: true})

          {:counter, kind} when to != :hand ->
            State.update_card(s, moved.id, &%{&1 | counters: Map.put(&1.counters, kind, 1)})

          # 702.170d.
          :plotted when to != :hand and not spell.copy ->
            s
            |> State.may_cast(spell.owner, moved.id, {:plotted, s.turn})
            |> State.event({:plotted, spell.owner, moved.id})

          _ ->
            s
        end

      if to == :hand, do: State.event(s, {:buyback, spell.owner, spell.card.name}), else: s
    end
  end

  # Tapped and attacking (506.3: never declared, so "whenever this attacks" doesn't
  # trigger); unblocked, as blockers have been declared (509.1h).
  # 702.49c: what the creature returned for it was attacking.
  defp enter_attacking(s, id, attacked) do
    s = State.update_permanent(s, id, &%{&1 | tapped: true})
    s = %{s | attackers: s.attackers ++ [id]}
    if attacked, do: %{s | attack_targets: Map.put(s.attack_targets, id, attacked)}, else: s
  end

  defp off_stack(%Object{flashback: true}), do: :exile
  defp off_stack(%Object{then_exile: how}) when how in [true, :plotted], do: :exile
  defp off_stack(%Object{then_exile: {:suspended, _}}), do: :exile
  defp off_stack(%Object{then_exile: :library_bottom}), do: :library_bottom
  defp off_stack(%Object{cast_with: :aftermath}), do: :exile
  defp off_stack(_spell), do: :graveyard

  # 701.12a: two objects swap controllers (a spell's or a permanent's); if either target is
  # no longer legal, nothing is exchanged (701.12b). A permanent's new controller hasn't
  # controlled it since their turn began (302.6).
  defp effect(s, {:exchange_control, i, j}, spell) do
    # ("Exchange control of ~ and target ...": the ability's source, if it's still there.)
    targets =
      for k <- [i, j] do
        if k == :source,
          do: {{:permanent, spell.ability.source}, k},
          else: {Enum.at(spell.targets, k), k}
      end

    legal? = fn
      {{:permanent, id}, :source} -> State.permanent(s, id) != nil
      {t, k} -> t != nil and legal_target?(s, spell, k, t)
    end

    if Enum.all?(targets, legal?) do
      [a, b] = for {t, _} <- targets, do: {t, controller_of(s, elem(t, 1))}
      s |> give_control(a, elem(b, 1)) |> give_control(b, elem(a, 1))
    else
      s
    end
  end

  # 115.7c: the controller of a spell chooses its targets again (keeping the old ones is
  # allowed).
  # 603.7: about a spell that has left the stack ("add an amount of {C} equal to the amount of
  # mana spent to cast that spell at the beginning of your next main phase"): its amounts are
  # worked out now, from the spell as it was.
  defp effect(s, {:delayed, trigger, i} = delayed, spell) when is_integer(i) do
    case Enum.at(spell.targets, i) do
      {:spell, id} ->
        about = %{spell | ability: %{subject: id, source: spell.id}}
        trigger = %{trigger | effects: amounts(s, about, trigger.effects)}
        delayed(s, [Map.put(trigger, :subject, id)], spell.controller, spell.id, spell.card)

      _ ->
        targeted_effect(s, delayed, spell)
    end
  end

  # 115.7d: of the spell that triggered the ability, by the ability's controller.
  defp effect(s, {:choose_new_targets, :subject}, spell) do
    with %{targets: targets, id: id} <- Enum.find(s.stack, &(&1.id == spell.ability.subject)),
         [_ | _] = indices <- for({t, k} <- Enum.with_index(targets), t != nil, do: k) do
      {:choice, {:retarget, spell.controller, id, indices, []}, s}
    else
      _ -> s
    end
  end

  defp effect(s, {:choose_new_targets, i}, spell) do
    with {:spell, id} <- Enum.at(spell.targets, i),
         %{controller: p} = object <- Enum.find(s.stack, &(&1.id == id)),
         [_ | _] = indices <- for({t, k} <- Enum.with_index(object.targets), t != nil, do: k) do
      {:choice, {:retarget, p, id, indices, []}, s}
    else
      _ -> s
    end
  end

  # 701.14a-b: each deals damage equal to its power to the other; if either is no longer a
  # legal target, neither deals damage.
  # 122.8: a counter of a kind on one target its controller chooses, moved onto the other.
  defp effect(s, {:move_one_counter, i, j}, spell) do
    with [{:permanent, from}, {:permanent, to}] <-
           for(k <- [i, j], do: Enum.at(spell.targets, k)),
         false <- Enum.any?([from, to], &gone?(s, {:permanent, &1})) do
      case for {kind, n} <- State.permanent(s, from).counters, n > 0, do: kind do
        [] ->
          s

        kinds ->
          {:then, [{:choose_quality, Enum.sort(kinds), {:counter_moved, :chosen, i, j}}], s}
      end
    else
      _ -> s
    end
  end

  # 701.3: these attached to that, each that could be (303.4, 301.5); or one to another its controller chooses.
  defp effect(s, {:attach_these, what, host}, spell) do
    these =
      case what do
        {:all, requirement} -> every(s, requirement, spell)
        {:permanent, id} -> List.wrap(State.permanent(s, id))
        what -> List.wrap(fight_target(s, spell, what))
      end

    case host do
      {:chosen, requirement} ->
        hosts = every(s, requirement, spell)

        choices =
          for a <- these,
              pairs =
                for(h <- hosts, a.attached_to != h.id, can_attach?(s, a, h), do: {a.id, h.id}),
              pairs != [],
              do: {:choose_quality, pairs, {:attach_pair, :chosen}}

        {:then, choices, s}

      host ->
        case fight_target(s, spell, host) do
          nil ->
            s

          host ->
            for a <- these, a.attached_to != host.id, can_attach?(s, a, host), reduce: s do
              s -> s |> State.set_attached(a.id, host.id) |> State.event({:attach, a.id, host.id})
            end
        end
    end
  end

  # 122.5: counters moved from one permanent, or from each of several, onto another: one whose kind is
  # chosen if there are several, all, or as many of each as its controller likes.
  defp effect(s, {:transfer_counters, how, kind, from, to}, spell) do
    with %Object{id: to} <- fight_target(s, spell, to) do
      from =
        case from do
          {:all, requirement} -> every(s, requirement, spell)
          from -> List.wrap(fight_target(s, spell, from))
        end

      there =
        for o <- from,
            o.id != to,
            {k, n} <- Enum.sort(o.counters),
            n > 0 and kind in [:any, k],
            do: {o.id, k, n}

      case {how, there} do
        {_, []} ->
          s

        {:all, there} ->
          Enum.reduce(there, s, fn {id, k, n}, s -> move_counters(s, id, k, n, to) end)

        {:any, there} ->
          choices =
            for {id, k, n} <- there,
                do:
                  {:choose_quality, Enum.to_list(n..0//-1),
                   {:counters_moved, {id, k}, :chosen, to}}

          {:then, choices, s}

        {n, [{id, k, there}]} ->
          move_counters(s, id, k, min(n, there), to)

        {n, there} ->
          which = for {id, k, _} <- there, do: {id, k}
          {:then, [{:choose_quality, which, {:counters_moved, :chosen, n, to}}], s}
      end
    else
      _ -> s
    end
  end

  defp effect(s, {:counters_moved, {id, kind}, n, to}, _spell),
    do: move_counters(s, id, kind, n, to)

  # 607.2a: the cards its source exiled that are still there, or those of a kind.
  defp effect(s, {:exiled_with_to, filters, to}, spell) do
    source = spell.ability && spell.ability.source

    cards =
      for {owner, id} <- Map.get(s.exiled_by, source, %{cards: []}).cards,
          o <- State.player(s, owner).exile,
          o.id == id and Enum.all?(filters, &Target.card_holds?(o.card, &1)),
          do: {owner, id}

    for {owner, id} <- cards, reduce: s do
      s ->
        case to do
          {:battlefield, whose} ->
            p = if whose == :you, do: spell.controller, else: owner
            return_to_battlefield(s, p, id, [])

          zone ->
            s |> State.move(owner, :exile, id, zone) |> elem(1)
        end
    end
  end

  # 707.12: "exile target card ... Copy it. You may cast the copy without paying its mana cost.":
  # of the card wherever it is now, or as it last was.
  defp effect(_s, {:cast_copies, from, pay}, spell),
    do: {:then, for(i <- from..(length(spell.targets) - 1)//1, do: {:cast_copy, i, pay})}

  defp effect(s, {:cast_copy, i}, spell), do: effect(s, {:cast_copy, i, :free}, spell)

  defp effect(s, {:cast_copy, i, pay}, spell) do
    # (`:exiled`: the card its source exiled.)
    with {_, id} <- if(i == :exiled, do: exiled(s, spell), else: Enum.at(spell.targets, i)),
         %Object{card: card} <- known(s, id) || card_anywhere(s, id) do
      apply_effect(s, {:cast_paradigm, card.name, pay}, spell, nil)
    else
      _ -> s
    end
  end

  defp effect(s, {:counter_moved, kind, i, j}, spell) do
    [{:permanent, from}, {:permanent, to}] = for k <- [i, j], do: Enum.at(spell.targets, k)
    s |> Doppelgang.Activation.remove_counters(from, kind, 1) |> add_counters(to, kind, 1)
  end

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
  # What isn't a target (the ability's source or subject) deals it even if it has left, with
  # the power it last had (608.2h); what's dealt it may be a player ("any target").
  # "... to each of X target creatures": to all of them at once (120.3).
  defp effect(s, {:bite, i, {:each_from, j}, nil}, spell) do
    case fight_target(s, spell, i) do
      nil ->
        s

      biter ->
        power = Characteristics.power(s, biter)

        dealt =
          for {target, k} <- spell.targets |> Enum.with_index() |> Enum.drop(j),
              target != nil and legal_target?(s, spell, k, target),
              do: {biter, target, power}

        Damage.deal_all(s, dealt, :damage)
    end
  end

  # What died deals it, as it last existed (608.2h).
  defp effect(s, {:bite, :subject_card, j, excess}, spell),
    do: effect(s, {:bite, :subject, j, excess}, spell)

  defp effect(s, {:bite, i, j, excess}, spell) do
    biter =
      with id when id != nil <- not_targeted(spell, i),
           nil <- State.permanent(s, id),
           %{^id => %{object: o, power_toughness: {power, _}}} <- s.last_known do
        {o, power}
      else
        _ -> if a = fight_target(s, spell, i), do: {a, Characteristics.power(s, a)}
      end

    bitten =
      if j in [:source, :subject],
        do: with(%{id: id} <- fight_target(s, spell, j), do: {:permanent, id}),
        else:
          with(
            t when t != nil <- Enum.at(spell.targets, j),
            do: legal_target?(s, spell, j, t) && t
          )

    case {biter, bitten} do
      {{a, power}, {:permanent, id}} when excess in [:trample_excess, :excess] ->
        b = State.permanent(s, id)

        {to_creature, to_player} =
          if excess == :excess or Characteristics.has?(s, a, :trample) do
            lethal = Combat.lethal_damage(s, a, b)
            {min(power, lethal), max(power - lethal, 0)}
          else
            {power, 0}
          end

        dealt = [{a, {:permanent, id}, to_creature}, {a, {:player, b.controller}, to_player}]
        Damage.deal_all(s, dealt, :damage)

      # "... and X damage to itself", at once.
      {{a, power}, {_, _} = target} when excess == :itself ->
        Damage.deal_all(s, [{a, target, power}, {a, {:permanent, a.id}, power}], :damage)

      {{a, power}, {_, _} = target} ->
        Damage.deal(s, a, target, if(excess == :twice, do: 2 * power, else: power), :damage)

      _ ->
        s
    end
  end

  # Endure: with the permanent gone, only the token can be made.
  defp effect(s, {:endure, {:amount, _} = n, what, token}, spell),
    do: effect(s, {:endure, max(amounts(s, spell, n), 0), what, token}, spell)

  # Another one's: the creature that triggered the ability.
  defp effect(s, {:endure, n, :subject, token}, spell) do
    case State.permanent(s, spell.ability.subject) do
      %{id: id, controller: p} -> {:choice, {:endure, p, id, n, token}}
      nil -> endure_gone(s, spell, n, token)
    end
  end

  # (An X/X one is as big as the amount is now.)
  defp effect(s, {:endure, n, :source, token}, spell) do
    source = spell.ability.source
    p = spell.controller

    if State.permanent(s, source),
      do: {:choice, {:endure, p, source, n, token}},
      else: endure_gone(s, spell, n, token)
  end

  # "Exile two target ..., then return those cards": those still legal, together.
  defp effect(s, {kind, targets}, spell) when kind in [:blink, :flicker] and is_list(targets) do
    ids =
      for i <- targets,
          {:permanent, id} = target <- [Enum.at(spell.targets, i)],
          legal_target?(s, spell, i, target),
          do: id

    exile_and_return(s, kind, spell, ids)
  end

  # 701.50c: the ability's source or the permanent it's about still connives if it has left,
  # for the player who last controlled it.
  defp effect(s, {:connive, n, i} = connive, spell) do
    with id when id != nil <- not_targeted(spell, i),
         nil <- State.permanent(s, id),
         %{^id => %{object: o}} <- s.last_known do
      connive(s, o.controller, id, n)
    else
      _ -> targeted_effect(s, connive, spell)
    end
  end

  # What a player does as if the effect were theirs ("that player may copy this spell").
  defp effect(s, {:by, who, effect}, spell) do
    case who(s, spell, who) do
      nil -> s
      p -> effect(s, effect, %{spell | controller: p})
    end
  end

  # One player's part of an instruction for each player.
  defp effect(s, {:as_player, p, effect}, spell), do: apply_effect(s, effect, spell, {:player, p})

  # An instruction the controller of a target (as it last existed, 400.7) carries out.
  defp effect(s, {:as_controller_of, i, effect}, spell) do
    case with({_, id} <- Enum.at(spell.targets, i), do: controller_of(s, id)) do
      nil -> s
      p -> apply_effect(s, effect, spell, {:player, p})
    end
  end

  # 701.12: the player the instruction is about (`:you` or the one the triggering event was
  # by) takes control of what it names.
  defp effect(s, {:take_control, who, what}, spell) do
    case who do
      :you ->
        effect(s, {:take_control, what}, spell)

      :event_player ->
        effect(s, {:take_control, what}, %{spell | controller: spell.ability.player})

      # "Exile target artifact. If you do, its controller gains control of ~": as it last existed.
      {:controller_of, i} ->
        case with({_, id} <- Enum.at(spell.targets, i), do: controller_of(s, id)) do
          nil -> s
          p -> effect(s, {:take_control, what}, %{spell | controller: p})
        end

      # "Target opponent gains control of ~", of what isn't a target.
      i when is_integer(i) and not is_integer(what) ->
        with {:player, p} = player <- Enum.at(spell.targets, i),
             true <- legal_target?(s, spell, i, player) do
          effect(s, {:take_control, what}, %{spell | controller: p})
        else
          _ -> s
        end

      # A targeted player: "target opponent gains control of another target permanent".
      i when is_integer(i) ->
        # (The permanent is legal from the side of the ability's controller, 608.2b.)
        with {:player, p} = player <- Enum.at(spell.targets, i),
             true <- legal_target?(s, spell, i, player),
             {:permanent, _} = target <- Enum.at(spell.targets, what),
             true <- legal_target?(s, spell, what, target) do
          apply_effect(s, {:take_control, what}, %{spell | controller: p}, target)
        else
          _ -> s
        end

      :each_opponent ->
        p = Enum.find(s.order, &(&1 != spell.controller))
        effect(s, {:take_control, what}, %{spell | controller: p})
    end
  end

  # "For each creature exiled this way, its controller ...": the effects, done by the
  # controller of each permanent one of the events happened to since the spell or ability
  # began to resolve, as it last existed (608.2h).
  defp effect(s, {:controllers_this_way, events, effects}, spell) do
    source = spell.ability && spell.ability.source
    objects = Triggers.happened_to(s, events, spell.controller, source, this_way(s, spell))
    {:then, for(o <- objects, effect <- effects, do: {:as_player, o.controller, effect})}
  end

  # 607.2a: done by the owner of the card the source's ability exiled, if it did.
  defp effect(s, {:as_exiled_owner, effect}, spell) do
    case exiled(s, spell) do
      {owner, _id} -> {:then, [{:as_player, owner, effect}]}
      nil -> s
    end
  end

  # The opponent chooses one of two targets (608.2b: those still legal): the first effect happens to
  # it, and the second to the other.
  defp effect(s, {:they_choose, indices, one, other}, spell) do
    case for(i <- indices, legal_target?(s, spell, i, Enum.at(spell.targets, i)), do: i) do
      [] ->
        s

      [i] ->
        {:then, [put_elem(one, tuple_size(one) - 1, i)]}

      legal ->
        chosen = {:they_chose, :chosen, legal, one, other}
        {:choice, {:choose_quality, who_else(s, spell.controller), legal, chosen}}
    end
  end

  defp effect(_s, {:they_chose, i, legal, one, other}, _spell) do
    [j] = List.delete(legal, i)
    {:then, [put_elem(one, tuple_size(one) - 1, i), put_elem(other, tuple_size(other) - 1, j)]}
  end

  defp effect(s, effect, spell), do: targeted_effect(s, effect, spell)

  defp targeted_effect(s, effect, spell) do
    case target_index(effect) do
      :you ->
        apply_effect(s, effect, spell, {:player, spell.controller})

      # 607.2a: the owner of the card the source's ability exiled, if it did.
      :exiled_owner ->
        case exiled(s, spell) do
          {owner, _id} -> apply_effect(s, effect, spell, {:player, owner})
          nil -> s
        end

      # "Its controller creates ...": the controller of a target, a permanent or spell, as it
      # last existed (400.7).
      {:controller_of, i} ->
        case with({_, id} <- Enum.at(spell.targets, i), do: controller_of(s, id)) do
          nil -> s
          p -> apply_effect(s, effect, spell, {:player, p})
        end

      # "Exile ~", "shuffle ~ into its owner's library" in a spell's own text: the spell
      # itself, as it resolves.
      :source when spell.ability == nil ->
        apply_effect(s, effect, spell, {:spell, spell.id})

      # "This creature": the ability's source, if it's still on the battlefield.
      :source ->
        id = spell.ability.source

        cond do
          State.permanent(s, id) || done_when_gone?(effect) ->
            apply_effect(s, effect, spell, {:permanent, id})

          # "When you cast this spell, ... it gains ...": the spell, and the permanent it becomes.
          elem(effect, 0) == :become and Enum.any?(s.stack, &(&1.id == id)) ->
            apply_effect(s, effect, spell, {:spell, id})

          # "If this card is in your graveyard, exile this card": the ability works from there (113.6).
          elem(effect, 0) == :exile and match?({_, :graveyard}, State.locate(s, id)) ->
            apply_effect(s, effect, spell, {:card, id})

          true ->
            s
        end

      # The permanent a triggered ability is about ("when enchanted creature is dealt
      # damage, destroy it"), if it's still on the battlefield; or the spell ("whenever you
      # cast a creature spell, that creature ..."), if it's still on the stack.
      :subject ->
        id = spell.ability.subject

        cond do
          State.permanent(s, id) -> apply_effect(s, effect, spell, {:permanent, id})
          Enum.any?(s.stack, &(&1.id == id)) -> apply_effect(s, effect, spell, {:spell, id})
          done_when_gone?(effect) -> apply_effect(s, effect, spell, {:permanent, id})
          true -> s
        end

      # "Those creatures": the permanents a triggered ability is about, those still on the
      # battlefield.
      :subjects ->
        for id <- spell.ability.subjects, reduce: s do
          s ->
            cond do
              State.permanent(s, id) ->
                apply_effect(s, effect, spell, {:permanent, id})

              # (Cards put into a graveyard, those still there.)
              elem(effect, 0) == :return_card and graveyard_owner(s, id) != nil ->
                apply_effect(s, effect, spell, {:card, id})

              true ->
                s
            end
        end

      # The permanent that granted the ability ("Put a bait counter on Fishing Pole"), if it's
      # still on the battlefield.
      :granter ->
        from = spell.ability && (Map.get(spell.ability, :from) || spell.ability.source)

        if from && State.permanent(s, from),
          do: apply_effect(s, effect, spell, {:permanent, from}),
          else: s

      # What the ability's source (an Aura or Equipment) is attached to, or was as it left the
      # battlefield (608.2h): a permanent, or a card in a graveyard (303.4).
      :attached ->
        case attached_to(s, spell.ability.source) do
          {:card, id} ->
            if graveyard_owner(s, id), do: apply_effect(s, effect, spell, {:card, id}), else: s

          id when is_integer(id) ->
            if State.permanent(s, id),
              do: apply_effect(s, effect, spell, {:permanent, id}),
              else: s

          _ ->
            s
        end

      nil ->
        apply_effect(s, effect, spell, nil)

      # The permanent chosen as the source entered (`Object.chosen_permanent`), if it's still there.
      :chosen_permanent ->
        source = known(s, spell.ability.source)
        chosen = source && source.chosen_permanent

        if is_integer(chosen) and State.permanent(s, chosen) != nil,
          do: apply_effect(s, effect, spell, {:permanent, chosen}),
          else: s

      # The token this ability just created ("create a token that's a copy of ... It gains
      # haste"), if it's still on the battlefield; each of them if a replacement effect made
      # it several.
      :token ->
        for id <- just_created(s, spell), State.permanent(s, id), reduce: s do
          s -> apply_effect(s, effect, spell, {:permanent, id})
        end

      # The permanent this effect just put onto the battlefield ("return target creature card
      # from your graveyard to the battlefield. It gains ..."), if it's still there (400.7);
      # nothing if it put none there.
      :entered ->
        case entered(s, spell) do
          nil -> s
          %{id: id} -> apply_effect(s, effect, spell, {:permanent, id})
        end

      # 506.3: the player or planeswalker the source or the trigger's subject attacks ("deals
      # 1 damage to the player or planeswalker that creature is attacking"); nothing if it
      # attacks a planeswalker that has left the battlefield (506.4).
      {:attacked, which} ->
        attacker = if which == :source, do: spell.ability.source, else: spell.ability.subject

        case s.attack_targets do
          %{^attacker => walker} ->
            if State.permanent(s, walker),
              do: apply_effect(s, effect, spell, {:permanent, walker}),
              else: s

          _ ->
            opponent = Enum.find(s.order, &(&1 != spell.controller))
            apply_effect(s, effect, spell, {:player, opponent})
        end

      # The card this spell or ability just exiled, if it did.
      :exiled ->
        case exiled_now(s, spell) do
          {owner, id} -> apply_effect(s, effect, spell, {:card, owner, id})
          nil -> s
        end

      # The controller of the object that triggered the ability, as it last existed.
      :subject_controller ->
        case controller_of(s, spell.ability.subject) do
          nil -> s
          p -> apply_effect(s, effect, spell, {:player, p})
        end

      # The player the triggering event was by ("that spell's controller").
      :event_player ->
        case spell.ability do
          %{player: p} when p != nil -> apply_effect(s, effect, spell, {:player, p})
          _ -> s
        end

      who when who == :event_players_opponent or (is_tuple(who) and elem(who, 0) == :owner_of) ->
        case who(s, spell, who) do
          nil -> s
          p -> apply_effect(s, effect, spell, {:player, p})
        end

      # "Put that card into your hand": one an instruction before put into the graveyard.
      {:put_in_graveyard, filters} ->
        case put_in_graveyard(s, spell, filters) do
          nil -> s
          id -> apply_effect(s, effect, spell, {:card, id})
        end

      # A given player.
      {:player, p} ->
        apply_effect(s, effect, spell, {:player, p})

      # A given permanent, if it's still there.
      {:permanent, id} ->
        if State.permanent(s, id),
          do: apply_effect(s, effect, spell, {:permanent, id}),
          else: s

      # A given card, if it's still where it was (400.7).
      {:card, id, zone} ->
        case State.locate(s, id) do
          {owner, ^zone} -> apply_effect(s, effect, spell, {:card, owner, id})
          _ -> s
        end

      # The card a leaves-the-battlefield ability's source (or the creature its source
      # enchanted) became in its owner's graveyard, if it's still there (400.7).
      which when which in [:source_card, :subject_card] ->
        id = if which == :source_card, do: spell.ability.source, else: spell.ability.subject

        case s.last_known do
          # "When it dies or is exiled, return it to the battlefield" (earthbend): from exile
          # too.
          %{^id => %{zone: :exile, id: card, object: %{owner: owner}}}
          when elem(effect, 0) in [:return_card, :put_on_library] ->
            if Enum.any?(State.player(s, owner).exile, &(&1.id == card)),
              do: apply_effect(s, effect, spell, {:card, owner, card}),
              else: s

          %{^id => %{zone: :graveyard, id: card, object: %{owner: owner}}} ->
            if Enum.any?(State.player(s, owner).graveyard, &(&1.id == card)),
              do: apply_effect(s, effect, spell, {:card, owner, card}),
              else: s

          # A card that went to the graveyard from elsewhere (discarded), if it's still there.
          _ ->
            # Or the card this ability's maker exiled, still in exile.
            case State.locate(s, id) do
              {owner, :graveyard} ->
                apply_effect(s, effect, spell, {:card, owner, id})

              {owner, :exile} when elem(effect, 0) == :return_card ->
                apply_effect(s, effect, spell, {:card, owner, id})

              _ ->
                s
            end
        end

      # "Each player who controls a permanent named [this card]" (Bonder's Ornament).
      :each_controlling_same_name ->
        s.order
        |> Enum.filter(fn p ->
          Enum.any?(
            s.battlefield,
            &(&1.controller == p and Characteristics.name(s, &1) == spell.card.name)
          )
        end)
        |> Enum.reduce(s, &apply_effect(&2, effect, spell, {:player, &1}))

      # "Each player" draws: in APNAP order (101.4), one player's instruction after
      # another, so a choice one of them makes partway (a dredge replacing a draw, 702.52a)
      # leaves the others' still to come.
      :each_player ->
        {before, from_active} = Enum.split_while(s.order, &(&1 != s.active))
        {:then, for(p <- from_active ++ before, do: {:as_player, p, effect})}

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
              do: {spell, target, Enum.at(spell.division, k - i)}

        Damage.deal_all(s, dealt, :damage)

      # 601.2d: counters distributed, as divided.
      {:each_from, i} when elem(effect, 0) == :put_counters_divided ->
        for {{:permanent, id} = target, k} <- Enum.with_index(spell.targets),
            k >= i,
            n = Enum.at(spell.division || [], k - i) || 0,
            n > 0 and legal_target?(s, spell, k, target),
            reduce: s do
          s -> add_counters(s, id, elem(effect, 1), n)
        end

      {:each_from, i} when elem(effect, 0) == :damage ->
        dealt =
          for {target, k} <- spell.targets |> Enum.with_index() |> Enum.drop(i),
              target != nil and legal_target?(s, spell, k, target),
              do: {spell, target, elem(effect, 1)}

        Damage.deal_all(s, dealt, :damage)

      {:each_from, i} ->
        spell.targets
        |> Enum.with_index()
        |> Enum.drop(i)
        |> Enum.reduce(s, fn {target, k}, s ->
          effect = each_target(effect, i, k)

          # An "up to" target left unchosen is nil.
          if target != nil and legal_target?(s, spell, k, target),
            do: apply_effect(s, effect, spell, target),
            else: s
        end)

      index ->
        target = Enum.at(spell.targets, index)

        # 608.2b: the effect does nothing to a target that has become illegal (or that
        # wasn't chosen: an "up to" target, or one of a mode not chosen).
        if target != nil and
             (legal_target?(s, spell, index, target) or
                control_changed_this_way?(s, spell, target)),
           do: apply_effect(s, effect, spell, player_of(s, effect, target)),
           else: s
    end
  end

  # 608.2b: whether a target is legal is seen as the spell or ability starts to resolve: a
  # "creature an opponent controls" it has since gained control of is still its target ("gain
  # control of target creature an opponent controls. Untap it.").
  defp control_changed_this_way?(s, spell, {:permanent, id}),
    do: Enum.any?(this_way(s, spell), &match?({:control_from, _, _, ^id}, &1))

  defp control_changed_this_way?(_s, _spell, _target), do: false

  # "That player or that planeswalker's controller": what a player does, with a planeswalker
  # targeted, its controller does.
  @player_effects [:discard, :draw, :discard_hand, :reveal_hand, :lose_life, :gain_life, :mill] ++
                    [:lose_game]
  defp player_of(s, effect, {:permanent, id} = target) do
    case State.permanent(s, id) do
      %{controller: p} when elem(effect, 0) in @player_effects -> {:player, p}
      _ -> target
    end
  end

  defp player_of(_s, _effect, target), do: target

  # Which of the spell's targets an effect works on: an index, `:you` (its controller,
  # not targeted) or nil (no one in particular).
  # The effect of one target of an "each from" effect: the `{:each_from, i}` slot, wherever
  # the effect keeps its target, names target `k`.
  defp each_target(effect, i, k) do
    effect
    |> Tuple.to_list()
    |> Enum.map(fn
      {:each_from, ^i} -> k
      x -> x
    end)
    |> List.to_tuple()
  end

  # 701.44c, 701.50c: a creature that has left the battlefield still explores or connives:
  # its controller, as it last existed, does the rest.
  # And a token is a copy of one as it last existed, later on (707.2).
  defp done_when_gone?({:delayed, %{effects: [{:create_copies, _, :source, _, _}]}, _}), do: true
  defp done_when_gone?(effect), do: elem(effect, 0) in [:connive, :explore]

  defp target_index({:damage, _amount, i}), do: i
  defp target_index({:each, _requirement, _actions}), do: nil
  defp target_index({:end_turn}), do: nil
  defp target_index({:restart_game, _leaving}), do: nil
  defp target_index({:owners_control}), do: nil
  defp target_index({:next_enter_with, _requirement, _counters}), do: nil
  defp target_index({:another_counter, i}), do: i
  defp target_index({:remove_all_counters, i}), do: i
  defp target_index({:return_source_attached, i}), do: i
  defp target_index({:grant_while_source, _keywords, i}), do: i
  defp target_index({:return_discarded, _kind, _how}), do: :you
  defp target_index({:attach_to_army}), do: :source
  defp target_index({:attach_tokens, _ids, i}), do: i
  defp target_index({:put_random, _from, _kind, _to}), do: :you
  defp target_index({:nobody_casts}), do: nil
  defp target_index({:match_power_toughness, i}), do: i
  defp target_index({:has_until_next_turn, _flag}), do: :you
  defp target_index({:counters_changed, _change}), do: :you
  defp target_index({:attach_token_to_source}), do: :source
  defp target_index({:opponents_cant_cast, _requirement, _until}), do: nil
  defp target_index({:distribute, _kind, _n, _requirement}), do: nil
  defp target_index({:each_token, _effect}), do: nil
  defp target_index({:flip_coin}), do: nil
  defp target_index({:clash}), do: nil
  defp target_index({:clash, :put_back, who}), do: who
  defp target_index({:enlist}), do: :source
  defp target_index({:enlisted, which}), do: which
  defp target_index({:encode, which}), do: which
  defp target_index({:exile_self_suspended, _n}), do: nil
  defp target_index({:flip_until_lost}), do: nil
  defp target_index({:rad}), do: :you
  defp target_index({:get_rad, _n, who}), do: who
  defp target_index({:becomes_day, _now}), do: nil
  defp target_index({:venture_dungeon}), do: :you
  defp target_index({:time_travel}), do: :you
  defp target_index({:time_counter, _how, _id}), do: :you
  defp target_index({:renown, _n}), do: :source
  defp target_index({:become_monarch, who}), do: who
  defp target_index({:exiling_face_down, _who}), do: nil
  defp target_index({:rest_exiled, _kind, _to}), do: :you
  defp target_index({:cast_with_flash, _kinds, _until}), do: nil
  defp target_index({:counter, i}), do: i
  defp target_index({:counter, i, _to}), do: i
  defp target_index({:counter_unless_pays, _cost, i}), do: i
  defp target_index({:counter_unless_pays, _cost, i, _to}), do: i
  defp target_index({:countered, _spell_id}), do: nil
  defp target_index({:countered, _spell_id, _to}), do: nil
  defp target_index({:reveal_hand, i}), do: i
  defp target_index({:look_at_card, _zone, who}), do: who
  defp target_index({:graveyard_to_bottom, who}), do: who
  defp target_index({:shuffle_library, who}), do: who
  defp target_index({:damage_changed, _change, who, _until}), do: who
  defp target_index({:exile_with_namesakes, _n}), do: nil
  defp target_index({:bottom_from_hand, _n, who}), do: who
  defp target_index({:graveyard_to_library, who}), do: who
  defp target_index({:player_has, _flag, who}), do: who
  defp target_index({:choose_from_hand, i, _filter, _action}), do: i
  defp target_index({:discard, _n, who}), do: who
  defp target_index({:draw, _n, who}), do: who
  defp target_index({:win_game, who}), do: who
  defp target_index({:extra_turns, _n, who}), do: who
  defp target_index({:discard_hand, who}), do: who
  defp target_index({:discard_random, _n, who}), do: who
  defp target_index({:remove_counter_of_choice, i}), do: i
  defp target_index({:add_mana_of, _colour, _n, :kept}), do: :you
  defp target_index({:next_spell_costs_less, _n, who, _filters}), do: who
  defp target_index({:zones_to_library, _zones, who}), do: who
  defp target_index({:graveyard_to_library, who, _kind}), do: who
  defp target_index({:exile_zone, _zone, who}), do: who
  defp target_index({:each_card, _who, _zone, _kinds, _count, _action}), do: nil
  defp target_index({:down_to_fewest, _what}), do: nil
  defp target_index({:vote_for, _requirement, _action}), do: nil
  defp target_index({:exile_random, _zone, who}), do: who
  defp target_index({:search_keep, _n}), do: :you
  defp target_index({:opponent_picks, _kind}), do: :you
  defp target_index({:picks, _steps}), do: :you
  defp target_index({:get_poison, _n, who}), do: who
  defp target_index({:exile_top_until, _kind, who}), do: who
  defp target_index({:control_player, who, _span}), do: who
  defp target_index({:share_keywords, _kinds}), do: nil
  defp target_index({:counters_of_keywords, _kinds, i}), do: i
  defp target_index({:become_if, _requirement, _changes, i}), do: i
  defp target_index({:source_chooses, _name}), do: nil
  defp target_index({:next_spell_free, _filters}), do: nil
  defp target_index({:shield, _shield}), do: nil
  defp target_index({:shield_divided, _targets, _shield}), do: nil
  defp target_index({:turn_face_down, what}), do: what
  defp target_index({:damage_spill, _n, i}), do: i
  defp target_index({:unpreventable_by_this}), do: nil
  defp target_index({:cant_block_it, who, _whom}), do: who
  defp target_index({:shield_from_chosen, _then}), do: nil
  defp target_index({:shield_from_opponents_sources}), do: nil
  defp target_index({:copy_spell_gaining, i, _gained}), do: i
  defp target_index({:copy_gains, _gained}), do: nil
  defp target_index({:halve, _what, who}), do: who
  defp target_index({:flip_coins, _n}), do: nil
  defp target_index({:skip_turns, _n, who}), do: who
  defp target_index({:exile_lesser_to_cast, _filters}), do: :you
  defp target_index({:keep_drawn, _n, _life}), do: :you
  defp target_index({:keep_drawn, _n, _life, _done}), do: :you
  defp target_index({:found_put, _card, _to}), do: :you
  defp target_index({:each_player_chooses, _requirement, _actions}), do: nil
  defp target_index({:player_cant_activate, i}), do: i
  defp target_index({:those_to_graveyard, _those}), do: nil
  defp target_index({:manifest_from_hands, _indices, _n}), do: nil
  defp target_index({:copy_attached, i}), do: i
  defp target_index({:create_card_token, _name}), do: nil
  defp target_index({:remove_a_counter, i}), do: i
  defp target_index({:less_of, _kind, who}), do: who
  defp target_index({:cast_top_if_equal}), do: nil
  defp target_index({:turn_exiled_up, _then}), do: nil
  defp target_index({:copy_all_yours}), do: nil
  defp target_index({:energy_or_sacrifice, i}), do: i
  defp target_index({:plays_from_hand, i}), do: i
  defp target_index({:exile_spell_suspended, _n}), do: nil
  defp target_index({:grant_embalm, i}), do: i
  defp target_index({:top_taken, _who, _whose, _until, _pay}), do: nil
  defp target_index({:votes, _words, _then}), do: nil
  defp target_index({:voting, _queue, _words, _then, _votes}), do: nil
  defp target_index({:graveyard_casting, _permission}), do: nil
  defp target_index({:picking, _queue, _ids, _picked, _actions}), do: nil
  defp target_index({:choose_exiled_card, _types}), do: nil
  defp target_index({:copy_for_each_other}), do: nil
  defp target_index({:copy_except, _exceptions}), do: nil
  defp target_index({:play_from_top, _extra}), do: nil
  defp target_index({:everyone_attacks}), do: nil
  defp target_index({:reveal_for_each_other, _i, _j}), do: nil
  defp target_index({:gains_other_abilities, i}), do: i
  defp target_index({:halves_of, _i, _n}), do: nil
  defp target_index({:exiled_enters_tapped}), do: nil
  defp target_index({:extra_step, _step}), do: nil
  defp target_index({:offer, _offer}), do: nil
  defp target_index({:offer_more, _p, _offer, _found}), do: nil
  defp target_index({:offered, _p, _offer, _found}), do: nil
  defp target_index({:offer_choosing, _p, _offer, _found, _chosen}), do: nil
  defp target_index({:life_rounds, _token}), do: nil
  defp target_index({:life_round, _queue, _round, _paid, _token}), do: nil
  defp target_index({:reveal_for_colours, _requirement}), do: nil
  defp target_index({:exile_of_colours, _colours, _ids}), do: nil
  defp target_index({:pair_chosen, _requirement, _then}), do: nil
  defp target_index({:remember_pair, i}), do: i
  defp target_index({:pair_chosen, _then}), do: nil
  defp target_index({:token_choice, _choice}), do: nil
  defp target_index({:reveal_some_choose, _n, i, _action}), do: i
  defp target_index({:cease_all, _ids}), do: nil
  defp target_index({:card_copies, _which, _times, _n, _pay}), do: nil
  defp target_index({:exiled_gains, _abilities}), do: nil
  defp target_index({:gains_text, _said, i}), do: i
  defp target_index({:player_cant_attack, who}), do: who
  defp target_index({:search_other, who, _groups, _to}), do: who
  defp target_index({:attach_targets, _from, _i, _then}), do: nil
  defp target_index({:reflexive_about, _trigger, _i}), do: nil
  defp target_index({:cast_among, _which, _n, _pay}), do: :you
  defp target_index({:play_exiled, _pay}), do: :you
  defp target_index({:extra_land_plays, _n, who}), do: who
  defp target_index({:sacrifice_pile, who}), do: who
  defp target_index({:lose_game, who}), do: who
  defp target_index({:empower, _name, _n}), do: :you
  defp target_index({:gain_life, _n, who}), do: who
  defp target_index({:lose_life, _n, who}), do: who
  defp target_index({:pump, _power, _toughness, i}), do: i
  defp target_index({:double, _stats, i}), do: i
  defp target_index({:grant, _keywords, i}), do: i
  defp target_index({:put_counters, _kind, _n, i}), do: i
  defp target_index({:set_class_level, _n, i}), do: i
  defp target_index({:train}), do: :source
  defp target_index({:saddle}), do: :source
  defp target_index({:become_saddled, i}), do: i
  defp target_index({:gain_control, i, :while_source}), do: i
  defp target_index({:gain_control, i, :while_source_tapped}), do: i
  defp target_index({:exchange_life_with, _stat, who}), do: who
  defp target_index({:owners_control, _requirement}), do: nil
  defp target_index({:exchange_zones, _a, _b}), do: :you
  defp target_index({:gain_control, i, :while_attached}), do: i
  defp target_index({:additional_combats, _n}), do: nil
  defp target_index({:put_all_wanted, _put}), do: :you
  defp target_index({:exile_named, _name, i}), do: i
  defp target_index({:reduce_speed, _n, who}), do: who
  defp target_index({:destroy, i}), do: i
  defp target_index({:exile, i}), do: i
  defp target_index({:return_to_hand, i}), do: i
  defp target_index({:return_chosen, _requirement}), do: :you
  defp target_index({:tap, i}), do: i
  defp target_index({:gain_life_equal_to, _stat, i}), do: i
  defp target_index({:create_tokens, _n, _token}), do: :you
  defp target_index({:create_tokens, _n, _token, who}), do: who
  defp target_index({:create_tapped_tokens, _n, _token}), do: :you
  defp target_index({:pump_attackers, _power, _toughness, _which}), do: nil
  defp target_index({:delayed, _trigger, what}), do: what
  defp target_index({:double_counters, _kind, i}), do: i
  defp target_index({:pay_life, _n}), do: :you
  defp target_index({:move_counters, i}), do: i
  defp target_index({:move_all_counters, _, i}), do: i
  defp target_index({:provoke, i}), do: i
  defp target_index({:earthbend, _n, i}), do: i
  defp target_index({:adapt, _n}), do: :source
  defp target_index({:monstrosity, _n}), do: :source
  defp target_index({:must_attack, what}), do: what
  defp target_index({:get_experience, _n, who}), do: who
  defp target_index({:player_protection, _quality, _until, who}), do: who
  defp target_index({:create_tapped_tokens, _n, _token, who}), do: who
  defp target_index({:untap, i}), do: i
  defp target_index({:attach, i}), do: i
  defp target_index({:unattach, i}), do: i
  defp target_index({:change_counters, i}), do: i
  defp target_index({:return_cards, _cards, _how}), do: nil
  defp target_index({:blink, i}), do: i
  defp target_index({:flicker_away, i}), do: i
  defp target_index({:blink, i, _how}), do: i
  defp target_index({:flicker, i}), do: i
  defp target_index({:flicker, i, _how}), do: i
  defp target_index({:blink_at_end, i}), do: i
  defp target_index({:blink_at_end, i, _how}), do: i
  defp target_index({:exiled_to_hand, _kind}), do: :you
  defp target_index({:then_exile_subject, _kind}), do: nil
  defp target_index({:sacrifice_unlike, i}), do: i
  defp target_index({:repeated, _n, _effect}), do: nil
  defp target_index({:spells_gain, _keywords}), do: nil
  defp target_index({:counter_all, _who}), do: nil
  defp target_index({:milled_to_hand, _filters, who}), do: who
  defp target_index({:championed}), do: :you
  defp target_index({:add_mana_of, _colour, _n, {:only, _only}}), do: :you
  defp target_index({:return_from_exile, _id, _tapped?}), do: nil
  defp target_index({:skip_untap, i}), do: i
  defp target_index({:prepare, i}), do: i
  defp target_index({:shuffle_into_library, i}), do: i
  defp target_index({:exile_until, i}), do: i
  defp target_index({:return_exiled}), do: nil
  defp target_index({:return_exiled, :hand}), do: nil
  defp target_index({:mill, _n, who}), do: who
  defp target_index({:add_mana, _mana}), do: :you
  defp target_index({:add_mana, _mana, _times}), do: :you
  defp target_index({:add_mana_of, _colour, _n}), do: :you
  defp target_index({:add_mana_of, _colour, _n, {:for, who}}), do: who
  defp target_index({:untap_lands, _n}), do: :you
  defp target_index({:remove_counters, _kind, _n, i}), do: i
  defp target_index({:take_control, i}), do: i
  defp target_index({:ward, _cost, _id}), do: nil
  defp target_index({:unprepare, i}), do: i
  defp target_index({:reveal_looked}), do: :you
  defp target_index({:enter_transformed, _counters}), do: nil
  defp target_index({:attach_one, _what, _host}), do: nil
  defp target_index({:attach_pair, _pair}), do: nil
  defp target_index({:unattach_when_lost, i}), do: i
  defp target_index({:may_play_outvalued}), do: nil
  defp target_index({:remember_chosen, i}), do: i
  defp target_index({:grant_while_exiled, _abilities, i}), do: i
  defp target_index({:may_cast_source_from_exile}), do: nil
  defp target_index({:return_as_aura, _becomes}), do: :source_card
  defp target_index({:attach_between, i, _j}), do: i
  defp target_index({:has_this_turn, _flag}), do: :you
  defp target_index({:firebend, _n}), do: :you
  defp target_index({:bent, _kind}), do: :you
  defp target_index({:exchange_life, i}), do: i
  defp target_index({:prevent_combat_damage, _by}), do: nil
  defp target_index({:move_counter, _kind, i}), do: i
  defp target_index({:redraw_hand, who}), do: who
  defp target_index({:next_flash, _filters}), do: :you
  defp target_index({:keep_total_power, _n}), do: nil
  defp target_index({:skip_combats, i}), do: i
  defp target_index({:skip_next, _step, who}), do: who
  defp target_index({:next_combat_only, _requirement}), do: nil
  defp target_index({:owner_cant_cast_namesakes, _i, _until}), do: nil
  defp target_index({:set_life, _n, who}), do: who
  defp target_index({:keep_mana, _mana}), do: :you
  defp target_index({:set_base_power, _n, i}), do: i
  defp target_index({:sacrifice_half, _round, _requirement, who}), do: who
  defp target_index({:pay_any_life, _effects}), do: :you
  defp target_index({:bites, _requirement, i}), do: i
  defp target_index({:bites, _requirement, i, _n}), do: i
  defp target_index({:bite_each_other, i}), do: i
  defp target_index({:become_monarch}), do: :you
  defp target_index({:take_initiative}), do: :you
  defp target_index({:venture}), do: :you
  defp target_index({:remove_from_combat, what}), do: what
  defp target_index({:may_cast_milled}), do: :you
  defp target_index({:more_loyalty, _n, what}), do: what
  defp target_index({:damage_creature_or_player, _n}), do: :you
  defp target_index({:shuffle_under_looked}), do: :you
  defp target_index({:attack_costs, _n}), do: :you
  defp target_index({:attack_costs, _n, :walkers}), do: :you
  defp target_index({:become_solved, what}), do: what
  defp target_index({:suspect, what}), do: what
  defp target_index({:loses_printed, what}), do: what
  defp target_index({:reflexive_of, _who, _trigger}), do: nil
  defp target_index({:as_enchanted_player, _effect}), do: nil
  defp target_index({:bites_together, _from, _to}), do: nil
  defp target_index({:give_control, _who, _from}), do: nil
  defp target_index({:exiled_target_to, what, _to}), do: what
  defp target_index({:shield_from_creatures}), do: nil
  defp target_index({:put_counters_divided, _kind, what}), do: what
  defp target_index({:manifest_top_of, _how, who}), do: who
  defp target_index({:choose_secretly, _kind}), do: nil
  defp target_index({:collect_evidence, _n}), do: :you
  defp target_index({:collect_evidence, _n, _other}), do: :you
  defp target_index({:as_each_with_most, _requirement, _effect}), do: nil
  defp target_index({:each_card_now, _requirement, _effect}), do: nil
  defp target_index({:exile_linked, what}), do: what
  defp target_index({:cloak_pile, _requirement}), do: :you
  defp target_index({:cloak_pile}), do: :you
  defp target_index({:put_exiled_this_way, _types}), do: :you
  defp target_index({:must_block, what, _attacker}), do: what
  defp target_index({:unsuspect, what}), do: what
  defp target_index({:attach_to_token}), do: :source
  defp target_index({:attach_subject, i}), do: i
  defp target_index({:attach_target, i}), do: i
  defp target_index({:search_land, _filter, _to}), do: :you
  defp target_index({:search_card, _filter, _to}), do: :you
  defp target_index({:put_from_among, _kinds, _count, _to}), do: :you
  defp target_index({:put_chosen, _requirement, _count, _to}), do: :you
  defp target_index({:search_zones, _take, _search}), do: :you
  defp target_index({:put_in_graveyard, i}), do: i
  defp target_index({:behold, _subtype}), do: :you

  defp target_index({:look_top, _n}), do: :you
  defp target_index({:look_top, _n, :revealed}), do: :you
  defp target_index({:separate_piles, _n}), do: :you
  defp target_index({:separate_piles, _n, _by}), do: :you
  defp target_index({:manifest_dread}), do: :you
  defp target_index({:manifest_top, _how}), do: :you
  defp target_index({:put_rest, _to}), do: :you
  defp target_index({:choose_kind, _kinds, _then}), do: :you
  defp target_index({:tempt}), do: :you
  defp target_index({:reveal_take_all, _n, _kind}), do: :you
  defp target_index({:reveal_cards, _how, who}), do: who
  defp target_index({:revealed_put, _which, _to}), do: nil
  defp target_index({:reveal_until, _kind}), do: :you
  defp target_index({:reveal_until, _kind, _to, who}), do: who
  defp target_index({:reveal_top_land}), do: :you
  defp target_index({:look_top_may_reveal, _filters, _effects}), do: :you
  defp target_index({:reveal_top_card}), do: :you
  defp target_index({:reveal_top_if, _type, _to, who}), do: who
  defp target_index({:reveal_top_land, :tapped, :draw}), do: :you
  defp target_index({:exiled_to_hand}), do: :you
  defp target_index({:may_play_from_graveyard}), do: :you
  defp target_index({:may_play_from_graveyard, :spells}), do: :you
  defp target_index({:may_play_milled}), do: :you
  defp target_index({:exile_instead_of_graveyard}), do: :you
  defp target_index({:exile_dying}), do: :you
  defp target_index({:reveal_top_to_hand}), do: :you
  defp target_index({:repeat_may, _, _}), do: nil
  defp target_index({:graveyard_take, _types}), do: :you
  defp target_index({:return_then_discard, i}), do: i
  defp target_index({:transform}), do: :source
  defp target_index({:transform, what}), do: what
  defp target_index({:remove_one_counter, i}), do: i
  defp target_index({:remove_time_counter}), do: :source
  defp target_index({:exile_return_transformed}), do: nil
  defp target_index({:meld, _name}), do: nil
  defp target_index({:exile_return_transformed, :owner}), do: nil
  defp target_index({:return_transformed}), do: nil
  defp target_index({:at_random, _requirement, _actions}), do: :you
  defp target_index({:incubate, _n}), do: :you
  defp target_index({:return_source_to_battlefield, _tapped, _counters}), do: nil
  defp target_index({:return_source_to_battlefield, _tapped, _counters, _how}), do: nil
  defp target_index({:return_source_to_hand}), do: nil
  defp target_index({:tap_or_untap, i}), do: i
  defp target_index({:exile_graveyard, i}), do: i
  defp target_index({:vote_return, _types}), do: :you
  defp target_index({:chain_copy, _i, _cost}), do: nil
  defp target_index({:copy_for, _id, _p}), do: nil
  defp target_index({:choice, _choice}), do: nil
  defp target_index({:put_from_hand, _type, _max, _tapped}), do: :you
  defp target_index({:exile_from_hand, _filters}), do: :you
  defp target_index({:put_back, _n}), do: :you
  defp target_index({:get_energy, _n, who}), do: who
  defp target_index({:pay_any_energy, _effect}), do: nil
  defp target_index({:set_x, _n}), do: nil
  defp target_index({:pay_energy, _n}), do: :you
  defp target_index({:next_spell_has, _keyword}), do: nil
  defp target_index({:exile_source_card}), do: nil
  defp target_index({:player_cant_cast, _requirement, i}), do: i
  defp target_index({:scry, _n, who}), do: who
  defp target_index({:unearth}), do: nil
  defp target_index({:sacrifice_n, _n, _kind, who}), do: who
  defp target_index({:sacrifice_each, _n, _kind}), do: nil
  defp target_index({:keep_one_of_each, _types, _who, _lands}), do: nil
  defp target_index({:connive, _n, i}), do: i
  defp target_index({:dig, _n, _filter, _take, _into, _to, who}), do: who
  defp target_index({:surveil, _n, who}), do: who
  defp target_index({:regenerate, i}), do: i
  defp target_index({:become, _changes, i}), do: i
  defp target_index({:gain_control, i}), do: i
  defp target_index({:gain_control, i, :next_turn_end}), do: i
  defp target_index({:reveal_some_choose, _n, who}), do: who
  defp target_index({:exchange_control, _, _}), do: nil
  defp target_index({:choose_new_targets, _}), do: nil
  defp target_index({:gain_control_while, i}), do: i
  defp target_index({:detain, i}), do: i
  defp target_index({:station}), do: :source
  defp target_index({:prevent_from, _quality}), do: nil
  defp target_index({:unpreventable}), do: nil
  defp target_index({:spells_cost_less, _filters, _n}), do: :you
  defp target_index({:spells_cost_less, _filters, _n, _until}), do: :you
  defp target_index({:lose_player_counters, who}), do: who
  defp target_index({:harness}), do: :source
  defp target_index({:no_power_up_next_turn}), do: nil
  defp target_index({:attach_entered_to_source}), do: nil
  defp target_index({:another_counter_of_each, i}), do: i
  defp target_index({:owner_puts_top_permanent, _i}), do: nil
  defp target_index({:exile_hand, who}), do: who
  defp target_index({:move_x_counters, _kind, _n, i}), do: i
  defp target_index({:discard_hand, who, :counted}), do: who
  defp target_index({:take_discarded, _type, _to}), do: nil
  defp target_index({:cast_paradigm, _name}), do: nil
  defp target_index({:cease, _id}), do: nil
  defp target_index({:additional_combat}), do: nil
  defp target_index({:additional_combat, :main}), do: nil
  defp target_index({:change_target_to_source, i}), do: i
  defp target_index({:change_target, i}), do: i
  defp target_index({:graveyard_adventure, it}), do: it
  defp target_index({:spells_cost_more, _n, who}), do: who
  defp target_index({:spells_cost_more, _n, who, _until}), do: who
  defp target_index({:next_spell_costs_less, _n, who}), do: who
  defp target_index({:next_spell_uncounterable, who}), do: who
  defp target_index({:mana_extra, _extra}), do: :you
  defp target_index({:loyalty_at_instant, _requirement}), do: :you
  defp target_index({:remove_any_counters, _n, what}), do: what
  defp target_index({:damage_player_or_walker, _n}), do: :you
  defp target_index({:pair, which}), do: which
  defp target_index({:exile_suspended, which, _n}), do: which
  defp target_index({:create_role, _name, i}), do: i
  defp target_index({:gives_gift}), do: :you
  defp target_index({:forage}), do: :you
  defp target_index({:forage, _way}), do: :you
  defp target_index({:foraged}), do: :you
  defp target_index({:turn_door, _how, i}), do: i
  defp target_index({:turn_face_up, i}), do: i
  defp target_index({:exile_but_bottom, _n, who}), do: who
  defp target_index({:return_card, which, _opts}), do: which
  defp target_index({:top_or_bottom, i}), do: i
  defp target_index({:top_or_bottom, _where, i}), do: i
  defp target_index({:lose_life_equal, _quality, i}), do: i
  defp target_index({:grant_abilities, _abilities, i}), do: i
  defp target_index({:choose_quality, _qualities, _effect}), do: :you
  defp target_index({:shield_from_opponents, i}), do: i
  defp target_index({:remove_counter_or_sacrifice, _kind}), do: :source
  defp target_index({:amass, _type, _n, _token}), do: :you
  defp target_index({:explore, i}), do: i
  defp target_index({:endure, _n, i, _token}), do: i
  defp target_index({:proliferate}), do: :you
  defp target_index({:proliferate_once}), do: :you
  defp target_index({:pick_some, _count, _requirement, who}), do: who
  defp target_index({:pick_rest, _requirement, _actions, _whose}), do: nil
  defp target_index({:revealed_pick, _filters}), do: :you
  defp target_index({:revealed_piles, _by}), do: :you
  defp target_index({:each_chosen, _count, _requirement, _actions}), do: nil
  defp target_index({:each_chosen, _count, _requirement, _actions, who}), do: who
  defp target_index({:enters_with_counters, _kind, _n, i}), do: i
  defp target_index({:put_source_counters, i}), do: i
  defp target_index({:emblem, _triggers, _statics}), do: :you
  defp target_index({:phase_out, i}), do: i
  defp target_index({:countered_source, _requirement, _actions}), do: nil
  defp target_index({:reflexive, _trigger}), do: nil
  defp target_index({:mobilize, _n, _token}), do: :you
  defp target_index({:create_attacking_tokens, _n, _token}), do: :you
  defp target_index({:create_copies, _n, _what, _except, _to}), do: :you
  defp target_index({:sacrifice, i}), do: i
  defp target_index({:sacrifice_at, _when, what}), do: what
  defp target_index({:become_copy, _what, _except, _until, i}), do: i
  defp target_index({:exploit}), do: :you
  defp target_index({:exile_top, _n, who}), do: who
  defp target_index({:exile_top, _n, who, :linked}), do: who
  defp target_index({:until_your_next_turn, effect}), do: target_index(effect)
  defp target_index({:may_cast_from_graveyard, _type}), do: :you
  defp target_index({:may_cast_from_graveyard, _type, _pay}), do: :you
  defp target_index({:may_play_exiled, _n, _until, _what, _pay, _who}), do: :you
  defp target_index({:becomes_plotted}), do: :you
  defp target_index({:put_on_library, i, _position}), do: i
  defp target_index({:copy_spell, {:target, i}, _n}), do: i
  defp target_index({:copy_spell, _id, _n}), do: nil
  defp target_index({:exile_namesakes, _i, _zones}), do: nil
  defp target_index({:return_to_battlefield, i}), do: i
  defp target_index({:return_to_battlefield, i, _how}), do: i
  defp target_index({:put_source_from_hand}), do: nil
  defp target_index({:trade, _permanent, _card}), do: nil
  defp target_index({:enchant_put, _becomes_aura}), do: :source
  defp target_index({:delayed_about, _trigger, i}), do: i
  defp target_index({:sacrifice_by_controller, i}), do: i
  defp target_index({:as_others_than_controller_of, _i, _effect}), do: nil
  defp target_index({:attach_entered, i}), do: i
  defp target_index({:exile_until, i, _events}), do: i
  defp target_index({:as_each, _who, _effect}), do: nil
  defp target_index({:each_as, _who, _effects}), do: nil
  defp target_index({:return_to_battlefield_attached, i}), do: i
  defp target_index({:rebound}), do: nil
  defp target_index({:suspend_tick}), do: nil
  defp target_index({:echo, _cost}), do: :source
  defp target_index({:ninjutsu}), do: nil
  defp target_index({:cast_card, i, _pay}) when is_integer(i), do: i
  defp target_index({:cast_card, _which, _pay}), do: nil
  defp target_index({:cascade}), do: :you
  defp target_index({:cascade, _, _}), do: :you
  defp target_index({:ripple, _n}), do: :you
  defp target_index({:bottom_random, _ids}), do: :you
  defp target_index({:madness, _id}), do: :you
  defp target_index({:exiled_to_graveyard, _id}), do: :you
  defp target_index({:exiled_to_bottom, _id}), do: :you
  defp target_index({:discover, _n}), do: :you
  defp target_index({:extra_end_step}), do: nil
  defp target_index({:discovered_to_hand, _id}), do: :you
  defp target_index({:warp_exile, i}), do: i
  defp target_index({:may_cast_from_graveyard_card, i}), do: i
  defp target_index({:may_cast_from_graveyard_card, i, _pay}), do: i
  defp target_index({:exile_with_counter, which, _kind}), do: which
  defp target_index({:grant_flashback, i}), do: i
  defp target_index({:grant_flashback, _cost, i}), do: i
  defp target_index({:look_top_may_reveal, _filters, _effects, _otherwise}), do: :you
  defp target_index({:top_to, _where}), do: :you
  defp target_index({:exchange_graveyards, _type}), do: nil
  defp target_index({:treasures_for_discovered, _n}), do: :you
  defp target_index({:reveal_from_hand, _filters}), do: :you
  defp target_index({:as_owner_of, _i, _effect}), do: nil
  defp target_index({:kept, i}), do: i
  defp target_index({:attacker_takes, i}), do: i
  defp target_index({:become_source_copy_of, i}), do: i
  defp target_index({:exile_dying, _whose}), do: :you
  defp target_index({:gives_rebound}), do: nil
  defp target_index({:explore_after, _id}), do: nil
  defp target_index({:put_random_exiled, _to}), do: :you
  defp target_index({:play_exiled_not_hand}), do: nil
  defp target_index({:noncombat_damage_plus, _n}), do: :you
  defp target_index({:copy_each_subject, _to}), do: :you
  defp target_index({:grant_harmonize, i}), do: i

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
  # "Until your next turn" (611.2b): until its controller's.
  defp apply_effect(s, {:become, changes, _}, _spell, {:spell, id}),
    do: State.add_effect(s, id, changes)

  defp apply_effect(s, {:become, changes, _}, spell, {:permanent, id}) do
    source = spell.ability && spell.ability.source

    changes =
      if base = changes[:base], do: %{changes | base: amounts(s, spell, base)}, else: changes

    case changes do
      # 611.2b: for as long as the source remains on the battlefield; if it has already
      # left, the effect does nothing.
      %{until: :source_leaves} ->
        if State.permanent(s, source),
          do: become(s, spell, id, %{changes | until: {:leaves, source}}),
          else: s

      # "For as long as you control ~" (`State.event/2` ends it if another player gains control).
      %{until: :you_control_source} ->
        if match?(%{controller: p} when p == spell.controller, State.permanent(s, source)),
          do:
            become(
              s,
              spell,
              id,
              Map.merge(changes, %{until: {:leaves, source}, controlled_by: spell.controller})
            ),
          else: s

      %{until: :your_next_turn} ->
        become(s, spell, id, %{changes | until: {:next_turn, spell.controller}})

      # "For as long as ~ remains tapped" (`State.event/2` ends it).
      %{until: :while_tapped} ->
        if match?(%{tapped: true}, State.permanent(s, source)),
          do: become(s, spell, id, %{changes | until: {:while_tapped, source}}),
          else: s

      # The object itself.
      %{until: :while_itself_tapped} ->
        if match?(%{tapped: true}, State.permanent(s, id)),
          do: become(s, spell, id, %{changes | until: {:while_tapped, id}}),
          else: s

      # "For as long as it has a flood counter on it" (`State.event/2` ends it).
      %{until: {:while_counter, kind}} ->
        if Map.get(State.permanent(s, id).counters, kind, 0) > 0,
          do: become(s, spell, id, changes),
          else: s

      _ ->
        become(s, spell, id, changes)
    end
  end

  # "For as long as you control ~" (611.2b): it ends as that is another's or gone.
  defp apply_effect(s, {:gain_control, _, :while_source}, spell, {:permanent, id}) do
    source = spell.ability.source
    p = spell.controller

    if match?(%{controller: ^p}, State.permanent(s, source)),
      do: gain_control(s, spell, id, %{until: {:leaves, source}, controlled_by: p}),
      else: s
  end

  # "For as long as that Aura is attached to it": what the triggering event attached.
  defp apply_effect(s, {:gain_control, _, :while_attached}, spell, {:permanent, id}) do
    aura = Map.get(spell.ability, :attached)

    if match?(%{attached_to: ^id}, State.permanent(s, aura)),
      do: gain_control(s, spell, id, %{until: {:while_attached, aura}}),
      else: s
  end

  # "For as long as you control ~ and ~ remains tapped."
  defp apply_effect(s, {:gain_control, _, :while_source_tapped}, spell, {:permanent, id}) do
    source = spell.ability.source
    p = spell.controller

    if match?(%{controller: ^p, tapped: true}, State.permanent(s, source)),
      do: gain_control(s, spell, id, %{until: {:while_tapped, source}, controlled_by: p}),
      else: s
  end

  # 613.1b: control until end of turn (`Doppelgang.Turn.finish_cleanup/1` gives it back).
  # 302.6: its new controller hasn't controlled it since their turn began.
  defp apply_effect(s, {:gain_control, _, :next_turn_end}, spell, {:permanent, id}) do
    turn = State.next_turn_of(s, spell.controller)
    gain_control(s, spell, id, %{until: {:end_of_turn, turn}})
  end

  # They choose which to reveal; one of those is chosen for them to discard.
  defp apply_effect(s, {:reveal_some_choose, n, i}, spell, player),
    do: apply_effect(s, {:reveal_some_choose, n, i, :discard}, spell, player)

  defp apply_effect(s, {:reveal_some_choose, n, _, action}, spell, {:player, p}) do
    hand = for o <- State.hand(s, p), do: o.id

    cond do
      hand == [] or n <= 0 or
          (action == :discard and shielded?(s, spell, p, :cant_discard_by_opponents)) ->
        s

      length(hand) <= n ->
        {:choice, {:choose_from_hand, spell.controller, p, {:ids, hand}, action}}

      true ->
        {:choice, {:reveal_some, p, {n, action}, []}}
    end
  end

  defp apply_effect(s, {:gain_control, _}, spell, {:permanent, id}),
    do: gain_control(s, spell, id, %{})

  # "Gain control of target spell": its controller from then on, also of the permanent it
  # becomes (110.2a).
  defp apply_effect(s, {:take_control, _}, spell, {:spell, id}),
    do: State.update_spell(s, id, &%{&1 | controller: spell.controller})

  # (Of each of several.)
  defp apply_effect(s, {:take_control, :you, :each}, spell, {:permanent, _} = target),
    do: apply_effect(s, {:take_control, :each}, spell, target)

  # 701.12: control with no end, to the spell's controller.
  defp apply_effect(s, {:take_control, _}, spell, {:permanent, id}) do
    from = State.permanent(s, id).controller

    if from == spell.controller,
      do: s,
      else:
        s
        |> State.update_permanent(id, &Object.controlled_by(&1, spell.controller))
        |> State.event({:gain_control, spell.controller, id})
        |> State.event({:control_from, from, spell.controller, id})
  end

  # The same of some of them.
  defp apply_effect(s, {:owners_control, requirement}, spell, nil) do
    theirs = for o <- every(s, requirement, spell), o.controller != o.owner, do: o
    ids = Enum.map(theirs, & &1.id)
    s = %{s | effects: Enum.reject(s.effects, &(is_map_key(&1, :control) and &1.object in ids))}
    Enum.reduce(theirs, s, &give_control(&2, {{:permanent, &1.id}, nil}, &1.owner))
  end

  # 108.3: "Each player gains control of all permanents they own", for good: whatever gave
  # control of them for a time has nothing to give back.
  defp apply_effect(s, {:owners_control}, _spell, nil) do
    theirs = for o <- s.battlefield, o.controller != o.owner, do: o
    ids = Enum.map(theirs, & &1.id)
    s = %{s | effects: Enum.reject(s.effects, &(is_map_key(&1, :control) and &1.object in ids))}
    Enum.reduce(theirs, s, &give_control(&2, {{:permanent, &1.id}, nil}, &1.owner))
  end

  # 614.1c: `Doppelgang.State.entering_counters/3`, until the end of the turn.
  defp apply_effect(s, {:next_enter_with, requirement, counters}, spell, nil) do
    State.add_effect(s, nil, %{
      next_enter_with: {requirement, counters},
      entered: nil,
      player: spell.controller
    })
  end

  # 101.2: `Doppelgang.Casting`.
  defp apply_effect(s, {:opponents_cant_cast, requirement, :this_turn}, spell, nil),
    do: State.add_effect(s, nil, %{opponents_cant_cast: requirement, player: spell.controller})

  defp apply_effect(s, {:opponents_cant_cast, requirement, :your_next_turn}, spell, nil) do
    p = spell.controller

    State.add_effect(s, nil, %{
      opponents_cant_cast: requirement,
      player: p,
      until: {:next_turn, p}
    })
  end

  # "Distribute four +1/+1 counters among any number of creatures target player controls": which
  # is chosen as it resolves, a counter at a time, and they're all put there at once.
  # (608.2b: none if the player is an illegal target by now.)
  defp apply_effect(s, {:distribute, kind, n, requirement}, spell, nil) do
    legal? =
      case requirement do
        {_, filters} ->
          Enum.all?(filters, fn
            {:controller, {:target, i}} -> legal_target?(s, spell, i, Enum.at(spell.targets, i))
            _ -> true
          end)
      end

    requirement = with_targets(requirement, spell, s)

    case choosable(s, spell, spell.controller, requirement) do
      [_ | _] = among when legal? ->
        distributed(s, spell.controller, kind, n, requirement, among, [])

      _ ->
        s
    end
  end

  # "For each of them, put your choice of ...": the tokens it just created, one after another.
  defp apply_effect(s, {:each_token, effect}, spell, nil) do
    {:then, for(id <- just_created(s, spell), do: on_permanent(effect, id))}
  end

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

  # 615.12: no damage can be prevented this turn.
  # 601.2f: until the end of the turn (514.2).
  # Each such effect is for the next spell, one of them or several (`Doppelgang.Casting`).
  defp apply_effect(s, {:next_spell_costs_less, n, _}, _spell, {:player, p}),
    do: State.add_effect(s, nil, %{player: p, next_spell_costs_less: n})

  # Only of a spell that fits, by an amount worked out as it's cast (`Casting.reduction/3`).
  defp apply_effect(s, {:next_spell_costs_less, n, _, filters}, _spell, {:player, p}),
    do: State.add_effect(s, nil, %{player: p, next_spell_costs_less: {n, filters}})

  # 101.2: the next spell they cast this turn can't be countered (`Doppelgang.Casting`).
  defp apply_effect(s, {:next_spell_uncounterable, _}, _spell, {:player, p}),
    do: State.add_effect(s, nil, %{player: p, next_spell_uncounterable: true})

  # 605.1b: a triggered mana ability of theirs until end of turn (`Doppelgang.Mana`).
  defp apply_effect(s, {:mana_extra, extra}, _spell, {:player, p}),
    do: State.add_effect(s, nil, %{player: p, mana_extra: extra})

  # 606.3: their loyalty abilities of permanents that fit, any time they could cast an instant
  # until end of turn (`Doppelgang.Activation`).
  defp apply_effect(s, {:loyalty_at_instant, requirement}, _spell, {:player, p}),
    do: State.add_effect(s, nil, %{player: p, loyalty_at_instant: requirement})

  # 702.95a: the ability's source paired with the creature, if both still can be.
  defp apply_effect(s, {:pair, _}, spell, {:permanent, id}) do
    with %Object{} = source <- State.permanent(s, spell.ability.source),
         %Object{} = other <- State.permanent(s, id),
         true <- source.id != id and source.controller == other.controller,
         false <- Characteristics.paired?(s, source) or Characteristics.paired?(s, other) do
      s
      |> State.update_permanent(source.id, &%{&1 | paired_with: id})
      |> State.update_permanent(id, &%{&1 | paired_with: source.id})
      |> State.event({:pair, source.id, id})
    else
      _ -> s
    end
  end

  # 702.62: "exile it with three time counters on it and it gains suspend".
  defp apply_effect(s, {:exile_suspended, _, n}, _spell, {:card, owner, id}) do
    {card, s} = State.move(s, owner, :graveyard, id, :exile)

    s
    |> State.update_card(card.id, &%{&1 | counters: %{time: n}, suspended: true})
    |> State.event({:exile_from_graveyard, owner, card.card.name})
  end

  # 111.1, 303.7: a Role token attached to the creature, if it can be.
  defp apply_effect(s, {:create_role, name, _}, spell, {:permanent, id}) do
    first = s.next_id
    s = create_tokens(s, spell.controller, 1, name, false, spell)

    for token <- created(s, first), reduce: s do
      s ->
        s
        |> State.update_permanent(token, &%{&1 | choose_host: false})
        |> State.set_attached(token, id)
    end
  end

  # 702.174: a permanent's gift is given by an ability of it.
  defp apply_effect(s, {:gives_gift}, _spell, {:player, p}), do: State.event(s, {:gives_gift, p})

  # 701.57a: to forage is to exile three cards from one's graveyard or to sacrifice a Food.
  defp apply_effect(s, {:forage}, spell, {:player, p}) do
    case forages(s, spell, p) do
      [] -> s
      [way] -> {:then, forage(way)}
      ways -> {:then, [{:choose_quality, ways, {:forage, :chosen}}]}
    end
  end

  defp apply_effect(_s, {:forage, way}, _spell, {:player, _}), do: {:then, forage(way)}
  defp apply_effect(s, {:foraged}, _spell, {:player, p}), do: State.event(s, {:forages, p})

  # 709.5: a door of the Room unlocked (`:unlock`), or locked or unlocked (`:either`), the one the
  # controller of the effect chooses if there are several it could be.
  defp apply_effect(s, {:turn_door, how, _}, spell, {:permanent, id})
       when how in [:unlock, :either] do
    card = State.permanent(s, id).card
    unlock = for half <- Card.locked_doors(card), do: {:unlock, half.name}
    lock = if how == :either, do: for(name <- card.doors || [], do: {:lock, name}), else: []

    case unlock ++ lock do
      [] -> s
      [one] -> apply_effect(s, {:turn_door, one, id}, spell, {:permanent, id})
      doors -> {:then, [{:choose_quality, doors, {:turn_door, :chosen, {:permanent, id}}}]}
    end
  end

  defp apply_effect(s, {:turn_door, {how, name}, _}, spell, {:permanent, id}) do
    doors = State.permanent(s, id).card.doors
    doors = if how == :unlock, do: [name | doors], else: List.delete(doors, name)
    s = State.update_permanent(s, id, &%{&1 | card: Card.room(&1.card, doors)})
    if how == :unlock, do: State.event(s, {:unlock_door, spell.controller, id, name}), else: s
  end

  # 708.8.
  defp apply_effect(s, {:turn_face_up, _}, spell, {:permanent, id}) do
    if turns_face_up?(s, State.permanent(s, id)),
      do: State.turn_face_up(s, spell.controller, id),
      else: s
  end

  defp apply_effect(s, {:exile_but_bottom, but, _}, spell, {:player, p}) do
    n = length(State.player(s, p).library) - but
    if n > 0, do: apply_effect(s, {:exile_top, n, p}, spell, {:player, p}), else: s
  end

  # Damage to an opponent or a planeswalker they control, chosen by the ability's controller.
  defp apply_effect(s, {:damage_player_or_walker, n}, _spell, {:player, p}) do
    q = Enum.find(s.order, &(&1 != p))
    walkers = for id <- Combat.planeswalkers(s, q), do: {:permanent, id}

    if walkers == [],
      do: {:choice, {:damage_one_of, p, [{:player, q}], n}},
      else: {:choice, {:damage_one_of, p, [{:player, q} | walkers], n}}
  end

  # 122.8: up to `n` counters of any kinds, one at a time, its controller choosing the kind.
  defp apply_effect(s, {:remove_any_counters, n, _}, spell, {:permanent, id}) do
    if n > 0 and Enum.any?(State.permanent(s, id).counters, fn {_, k} -> k > 0 end),
      do: {:choice, {:remove_a_counter, spell.controller, id, n}},
      else: s
  end

  # 614.1a: damage any source would deal to the player or a permanent they control is changed
  # (doubled), until its controller's next turn (`Doppelgang.Events.replace/5`).
  defp apply_effect(s, {:damage_changed, change, _, :your_next_turn}, spell, {:player, p}) do
    effect = %{object: nil, damage_to: p, change: change, until: {:next_turn, spell.controller}}
    %{s | effects: s.effects ++ [effect]}
  end

  defp apply_effect(s, {:spells_cost_more, n, _}, _spell, {:player, p}),
    do: %{s | effects: s.effects ++ [%{object: nil, player: p, spells_cost_more: n}]}

  # Until its controller's next turn (`Doppelgang.Turn` ends it).
  defp apply_effect(s, {:spells_cost_more, n, _, :your_next_turn}, spell, {:player, p}) do
    effect = %{object: nil, player: p, spells_cost_more: n, until: {:next_turn, spell.controller}}
    %{s | effects: s.effects ++ [effect]}
  end

  # 115.7: changing a target spell's one target to this ability's source, if that's a legal
  # target for it (otherwise it stays). It becomes the target of that spell.
  defp apply_effect(s, {:change_target_to_source, _}, spell, {:spell, id}) do
    target = Enum.find(s.stack, &(&1.id == id))
    new = {:permanent, spell.ability.source}

    case Enum.find_index(target.targets, &(&1 != nil)) do
      k when is_integer(k) ->
        if Enum.at(target.targets, k) != new and State.permanent(s, spell.ability.source) != nil and
             Target.legal?(s, target, Target.requirement(target, k), new),
           do:
             s
             |> State.update_spell(id, &%{&1 | targets: List.replace_at(&1.targets, k, new)})
             |> State.event({:target, target.controller, id, new}),
           else: s

      nil ->
        s
    end
  end

  # 115.7a: its single target changes to another legal one, chosen by the controller of
  # this spell or ability (if there is another).
  defp apply_effect(s, {:change_target, _}, spell, {:spell, id}) do
    target = Enum.find(s.stack, &(&1.id == id))
    k = target && Enum.find_index(target.targets, &(&1 != nil))

    if k != nil and
         Enum.any?(
           Target.candidates(s, Target.requirement(target, k), spell.controller, id),
           &(&1 != Enum.at(target.targets, k) and
               Target.legal?(s, target, Target.requirement(target, k), &1))
         ),
       do: {:choice, {:retarget, spell.controller, id, [{:change, k}], []}, s},
       else: s
  end

  # 500.11: `Turn` skips it.
  defp apply_effect(s, {:skip_next, step, _who}, _spell, {:player, p}),
    do: State.add_effect(s, nil, %{skips: {p, step}, until: :skipped})

  # 500.11: their next turn has no combat phase (`Turn`).
  defp apply_effect(s, {:skip_combats, _}, _spell, {:player, p}),
    do:
      State.add_effect(s, nil, %{skip_combat_of: p, since: s.turn, until: {:combats_skipped, p}})

  # 508.1c: who may attack in the next combat phase of this turn (`Turn.end_combat/1`).
  defp apply_effect(s, {:next_combat_only, requirement}, _spell, nil),
    do: State.add_effect(s, nil, %{next_combat_only: requirement})

  defp apply_effect(s, {:additional_combat}, _spell, nil),
    do: %{s | extra_combats: s.extra_combats + 1}

  # "After this main phase, there are two additional combat phases."
  defp apply_effect(s, {:additional_combats, n}, _spell, nil) do
    if s.step == :main2,
      do: %{s | late_combats: s.late_combats + n},
      else: %{s | extra_combats: s.extra_combats + n}
  end

  defp apply_effect(s, {:additional_combat, :main}, _spell, nil),
    do: %{s | extra_main_combats: s.extra_main_combats + 1}

  defp apply_effect(s, {:spells_cost_less, filters, n, :your_next_turn}, _spell, {:player, p}) do
    less = %{player: p, spells_cost_less: {filters, n}, until: {:next_turn, p}}
    State.add_effect(s, nil, less)
  end

  defp apply_effect(s, {:spells_cost_less, filters, n}, _spell, {:player, p}),
    do: %{s | effects: s.effects ++ [%{object: nil, player: p, spells_cost_less: {filters, n}}]}

  defp apply_effect(s, {:lose_player_counters, _}, _spell, {:player, p}),
    do: State.update_player(s, p, &%{&1 | poison: 0, energy: 0, experience: 0})

  defp apply_effect(s, {:harness}, _spell, {:permanent, id}),
    do: State.update_permanent(s, id, &%{&1 | paid: Map.put(&1.paid, :harnessed, 1)})

  defp apply_effect(s, {:no_power_up_next_turn}, _spell, nil),
    do: %{
      s
      | effects:
          s.effects ++
            [%{object: nil, no_power_up: s.turn + 1, until: {:end_of_turn, s.turn + 1}}]
    }

  defp apply_effect(s, {:attach_entered_to_source}, spell, nil) do
    source = spell.ability && State.permanent(s, spell.ability.source)

    with %{} = equipment <- entered(s, spell),
         %{} <- source,
         true <- :equipment in Characteristics.subtypes(s, equipment),
         true <- attachable?(s, equipment.card, source, equipment.controller) do
      s
      |> State.set_attached(equipment.id, source.id)
      |> State.event({:attach, equipment.id, source.id})
    else
      _ -> s
    end
  end

  defp apply_effect(s, {:another_counter_of_each, _}, _spell, {:permanent, id}) do
    for {kind, n} when n > 0 <- State.permanent(s, id).counters, reduce: s do
      s -> add_counters(s, id, kind, 1)
    end
  end

  defp apply_effect(s, {:another_counter_of_each, _}, _spell, {:player, p}) do
    more = fn n -> if n > 0, do: n + 1, else: n end

    State.update_player(
      s,
      p,
      &%{
        &1
        | poison: more.(&1.poison),
          energy: more.(&1.energy),
          experience: more.(&1.experience)
      }
    )
  end

  # The owner of a target, as it last existed, reveals their top card, and puts it onto the
  # battlefield if it's a permanent card.
  defp apply_effect(s, {:owner_puts_top_permanent, i}, spell, nil) do
    with {:permanent, id} <- Enum.at(spell.targets, i),
         %{owner: owner} <- known(s, id),
         [top | _] <- State.player(s, owner).library do
      if card_kind?(top.card, :permanent),
        do:
          s
          |> State.event({:reveal, owner, top.card.name, :battlefield})
          |> State.put_onto_battlefield(owner, :library, top.id, controller: owner)
          |> elem(1),
        else: State.event(s, {:reveal, owner, top.card.name, :library})
    else
      _ -> s
    end
  end

  # How many were exiled is X.
  defp apply_effect(s, {:exile_hand, _}, spell, {:player, p}) do
    hand = State.hand(s, p)

    hand
    |> Enum.reduce(s, fn card, s ->
      {exiled, s} = State.move(s, p, :hand, card.id, :exile)
      State.event(s, {:exiled_card, p, exiled.id})
    end)
    |> State.update_spell(spell.id, &%{&1 | x: length(hand)})
    |> then(&{:counted, &1})
  end

  # As many as there are, if fewer (122.5).
  defp apply_effect(s, {:move_x_counters, kind, n, _}, spell, {:permanent, id}) do
    with %{counters: %{^kind => there}} <- State.permanent(s, spell.ability.source),
         n when n > 0 <- min(there, n) do
      s
      |> Doppelgang.Activation.remove_counters(spell.ability.source, kind, n)
      |> add_counters(id, kind, n)
    else
      _ -> s
    end
  end

  # "Up to one land card discarded this way", from whichever graveyard it went to.
  defp apply_effect(s, {:take_discarded, type, to}, spell, nil) do
    ids =
      for {:discard, _p, name, id} <- events_of(s, spell),
          card_kind?(Card.get_any(name), type),
          do: id

    ids = for q <- s.order, o <- State.player(s, q).graveyard, o.id in ids, do: o.id
    if ids == [], do: s, else: {:choice, {:graveyard_take, spell.controller, ids, {{0, 1}, to}}}
  end

  defp apply_effect(s, {:cease, id}, spell, nil),
    do:
      State.update_player(s, spell.controller, fn player ->
        %{player | exile: Enum.reject(player.exile, &(&1.id == id))}
      end)

  # 723.1: from when their next turn, or combat phase, begins until it ends (`State.controlled`).
  defp apply_effect(s, {:control_player, _, span}, spell, {:player, q}),
    do:
      State.add_effect(s, nil, %{
        control_next: span,
        player: q,
        by: spell.controller,
        until: :triggered
      })

  # "Creatures you control gain flying until end of turn if a creature you control has flying. The
  # same is true for ..., landwalk, protection, ...": each of those there are now.
  defp apply_effect(s, {:share_keywords, kinds}, spell, nil) do
    mine = State.creatures(s, spell.controller)

    shared =
      for o <- mine,
          keyword <- Characteristics.keywords(s, o),
          if(is_tuple(keyword), do: elem(keyword, 0), else: keyword) in kinds,
          uniq: true,
          do: keyword

    if shared == [],
      do: s,
      else: Enum.reduce(mine, s, &State.add_effect(&2, &1.id, %{keywords: shared}))
  end

  # "If that creature has haste and ~ doesn't, put a haste counter on ~. Do the same for ...".
  defp apply_effect(s, {:counters_of_keywords, kinds, _}, spell, {:permanent, id}) do
    source = spell.ability.source

    Enum.reduce(kinds, s, fn kind, s ->
      with %{} = own <- State.permanent(s, source),
           true <- Characteristics.has?(s, State.permanent(s, id), kind),
           false <- Characteristics.has?(s, own, kind) do
        add_counters(s, source, kind, 1)
      else
        _ -> s
      end
    end)
  end

  # "If the token isn't a creature, it becomes ...".
  defp apply_effect(s, {:become_if, requirement, changes, i}, spell, {:permanent, id}) do
    if Target.matches?(s, State.permanent(s, id), requirement, spell.controller),
      do: apply_effect(s, {:become, changes, i}, spell, {:permanent, id}),
      else: s
  end

  # What its source chose, as an effect has it choose (`Object.chosen_type`).
  defp apply_effect(s, {:source_chooses, name}, spell, nil),
    do:
      State.update_permanent(s, spell.ability.source, fn o ->
        %{o | chosen_type: {:named, name}}
      end)

  # 118.9: "The next red or green creature spell you cast this turn can be cast without paying its
  # mana cost." (`Doppelgang.Casting`, as a permanent's `cast_for`).
  defp apply_effect(s, {:next_spell_free, filters}, spell, nil),
    do: State.add_effect(s, nil, %{next_spell_free: filters, player: spell.controller})

  # A card found in the library goes there.
  defp apply_effect(s, {:found_put, card, to}, _spell, {:player, p}) do
    {o, s} = State.move(s, p, :library, card, to)

    State.event(
      s,
      {if(to == :hand, do: :search_to_hand, else: :search_to_graveyard), p, o.card.name}
    )
  end

  # "Search your library for up to four ... cards with different names ... An opponent chooses two of
  # those cards. Put the chosen cards ... and the rest ...": `%{zones:, of: groups, count: {min, max},
  # choose: n, chosen: to, rest: to}`.
  defp apply_effect(s, {:offer, offer}, spell, nil) do
    p = spell.controller
    offer = %{offer | of: search_x(offer.of, spell.x)}
    s = if :library in offer.zones, do: State.event(s, {:searches, p}), else: s
    {:then, [{:offer_more, p, offer, []}], s}
  end

  defp apply_effect(s, {:offer_more, p, %{count: {_, most}} = offer, found}, _spell, nil) do
    if length(found) >= most or offerable(s, p, offer, found) == [],
      do: {:then, [{:offered, p, offer, found}]},
      else: {:choice, {:offer_find, p, offer, found}}
  end

  # (With fewer than the "exactly four" it asks for, nothing is found.)
  defp apply_effect(s, {:offered, p, %{count: {least, _}} = offer, found}, _spell, nil) do
    found = if length(found) >= least, do: found, else: []

    s =
      for zone <- offer.zones,
          o <- Map.fetch!(State.player(s, p), zone),
          o.id in found,
          reduce: s,
          do: (s -> State.event(s, {:reveal, p, o.card.name, zone}))

    # "... and exile them".
    {found, s} =
      if offer.rest == :cast_free do
        Enum.map_reduce(found, s, fn id, s ->
          {o, s} = State.move(s, p, :library, id, :exile)
          s = State.event(s, {:search_to_exile, p, o.card.name})
          {o.id, State.event(s, {:exiled_card, p, o.id})}
        end)
      else
        {found, s}
      end

    {:then, [{:offer_choosing, p, offer, found, []}], s}
  end

  defp apply_effect(s, {:offer_choosing, p, offer, found, chosen}, _spell, nil) do
    if length(chosen) < min(offer.choose, length(found)) do
      {:choice, {:offer_choose, who_else(s, p), p, offer, found, chosen}}
    else
      rest = found -- chosen
      s = Enum.reduce(chosen, s, &offered_to(&2, p, &1, offer.chosen))
      s = Enum.reduce(rest, s, &offered_to(&2, p, &1, offer.rest))
      s = if :library in offer.zones, do: State.shuffle_library(s, p), else: s

      if offer.rest == :cast_free,
        do: {:then, [{:cast_among, {:ids, rest}, :any, :free}], s},
        else: s
    end
  end

  # "If any of those cards remain exiled, put them into your graveyard."
  defp apply_effect(s, {:those_to_graveyard, _}, spell, nil) do
    those = Map.get(spell.ability, :those, [])

    for p <- s.order, o <- State.player(s, p).exile, o.id in those, reduce: s do
      s -> s |> State.move(p, :exile, o.id, :graveyard) |> elem(1)
    end
  end

  # 701.34a.
  defp apply_effect(s, {:manifest_from_hands, indices, n}, spell, nil) do
    queue =
      for i <- indices,
          {:player, p} = target <- [Enum.at(spell.targets, i)],
          legal_target?(s, spell, i, target),
          k = min(n, length(State.hand(s, p))),
          k > 0,
          do: {p, k, k}

    queue = Enum.sort_by(queue, fn {p, _, _} -> Enum.find_index(apnap(s), &(&1 == p)) end)
    next_card(s, queue, {:hand, [:any], :manifest}, [])
  end

  # A token that's a copy of each nontoken permanent attached to it, attached to it too (303.4i: one that
  # can't be is put into the graveyard as state-based actions are checked, an Aura).
  defp apply_effect(s, {:copy_attached, _}, spell, {:permanent, id}) do
    for %{attached_to: ^id, token: false, card: card} <- s.battlefield, reduce: s do
      s ->
        copy = Copy.of(card, [])
        first = s.next_id
        s = create_tokens(s, spell.controller, 1, copy.name, false, spell, copy)

        for token <- created(s, first), reduce: s do
          s ->
            s
            |> State.update_permanent(token, &%{&1 | choose_host: false})
            |> State.set_attached(token, id)
        end
    end
  end

  # 111.10: a token that's a copy of the card of that name.
  defp apply_effect(s, {:create_card_token, name}, spell, nil) do
    card = Copy.of(Card.get(name), [])
    create_tokens(s, spell.controller, 1, name, false, spell, card)
  end

  # A counter of a kind chosen among those it has, or the player has (122.1).
  defp apply_effect(s, {:remove_a_counter, i}, _spell, {:permanent, id}) do
    case for {kind, n} <- State.permanent(s, id).counters, n > 0, do: kind do
      [] -> s
      [kind] -> Doppelgang.Activation.remove_counters(s, id, kind, 1)
      kinds -> {:then, [{:choose_quality, Enum.sort(kinds), {:remove_counters, :chosen, 1, i}}]}
    end
  end

  defp apply_effect(s, {:remove_a_counter, _}, _spell, {:player, p}) do
    player = State.player(s, p)

    case for kind <- [:poison, :energy, :experience], Map.fetch!(player, kind) > 0, do: kind do
      [] -> s
      [kind] -> State.update_player(s, p, &Map.update!(&1, kind, fn n -> n - 1 end))
      kinds -> {:then, [{:choose_quality, kinds, {:less_of, :chosen, {:player, p}}}]}
    end
  end

  defp apply_effect(s, {:less_of, kind, _}, _spell, {:player, p}),
    do: State.update_player(s, p, &Map.update!(&1, kind, fn n -> max(n - 1, 0) end))

  # The top card, just revealed, may be cast without paying its mana cost if it's a spell with the mana
  # value of the one that triggered the ability.
  defp apply_effect(s, {:cast_top_if_equal}, spell, nil) do
    id = spell.ability.subject

    case {State.player(s, spell.controller).library,
          Enum.find(s.stack, &(&1.id == id)) || known(s, id)} do
      {[_ | _], %Object{} = subject} ->
        n = Target.mana_value(s, subject)
        cast = {:cast_card, {:from_library_top, [{:mana_value, n}]}, :free}
        {:then, [{:may, {:player, spell.controller}, [cast], [], []}]}

      _ ->
        s
    end
  end

  # 406.3: the card exiled with it is face up from now on, and its owner loses life for it if it's of a kind.
  defp apply_effect(s, {:turn_exiled_up, then}, spell, nil) do
    for {:exiled_card, owner, id} <- exiled_cards(s, spell, :linked), reduce: s do
      s ->
        case Enum.find(State.player(s, owner).exile, &(&1.id == id)) do
          nil ->
            s

          %{card: card} ->
            s =
              s
              |> State.update_card(id, &%{&1 | seers: nil})
              |> State.event({:reveal, owner, card.name, :exile})

            n = Card.mana_value(card)

            if Enum.any?(then, fn {type, _} -> type in card.types end) and n > 0,
              do: Doppelgang.Events.apply(s, {:lose_life, spell.controller, n}),
              else: s
        end
    end
  end

  # 707.10: every spell of theirs, and then every other ability of theirs on the stack.
  defp apply_effect(s, {:copy_all_yours}, spell, nil) do
    mine = for o <- s.stack, o.controller == spell.controller, o.id != spell.id, do: o
    {spells, abilities} = mine |> Enum.reverse() |> Enum.split_with(&(&1.ability == nil))
    {:then, for(o <- spells ++ abilities, do: {:copy_spell, o.id, 1})}
  end

  # "Sacrifice that creature unless you pay an amount of {E} equal to its mana value."
  defp apply_effect(s, {:energy_or_sacrifice, _}, spell, {:permanent, id}) do
    n = Target.mana_value(s, State.permanent(s, id))
    sacrifice = [{:sacrifice, {:permanent, id}}]
    {:then, [{:may, {:player, spell.controller}, [{:pay_energy, n}], [], sacrifice}]}
  end

  # 101.2, 402.3: they can't activate abilities this turn; another may play what's in their hand, which is
  # revealed (`Doppelgang.Casting.in_their_hands/2`).
  defp apply_effect(s, {:player_cant_activate, _}, _spell, {:player, p}),
    do: State.add_effect(s, nil, %{cant_activate: true, player: p})

  defp apply_effect(s, {:plays_from_hand, _}, spell, {:player, q}) do
    s
    |> State.look_at_hand(spell.controller, q)
    |> State.add_effect(nil, %{plays_from_hand: q, player: spell.controller, hand_revealed: q})
  end

  # 702.62: "Exile ~ with three time counters on it", of a spell that has suspend.
  defp apply_effect(s, {:exile_self_suspended, n}, spell, nil),
    do: State.update_spell(s, spell.id, &%{&1 | then_exile: {:suspended, n}})

  # 702.62c: the spell, exiled as if it had been suspended, with so many counters.
  defp apply_effect(s, {:exile_spell_suspended, n}, spell, nil) do
    case Enum.find(s.stack, &(&1.id == spell.ability.subject)) do
      %{ability: nil, copy: false, owner: owner, id: id} ->
        {exiled, s} = State.move(s, owner, :stack, id, :exile)

        s
        |> State.update_card(exiled.id, &%{&1 | counters: %{time: n}, suspended: true})
        |> State.event({:exiled_card, owner, exiled.id})

      %{ability: nil, id: id} ->
        %{s | stack: Enum.reject(s.stack, &(&1.id == id))}

      _ ->
        s
    end
  end

  # 702.128a: "[Cost], Exile this card from your graveyard: Create a token that's a copy of this card,
  # except it's white, it has no mana cost, and it's a Zombie in addition to its other types. Activate only
  # as a sorcery.", the card's mana cost here (118.6: with none it can't be paid).
  defp apply_effect(s, {:grant_embalm, _}, _spell, {:card, id}) do
    card = card_anywhere(s, id).card
    except = [{:no_mana_cost}, {:colours, [:W]}, {:add_subtypes, [:zombie]}]

    embalm = %{
      kind: :activated,
      cost: [{:mana, card.mana_cost}, :exile_from_graveyard],
      targets: [],
      effects: [{:create_copies, 1, :this_card, except, nil}],
      sorcery: true
    }

    if card.mana_cost == [],
      do: s,
      else: State.add_effect(s, nil, %{in_graveyard: id, abilities: [embalm]})
  end

  # The top card of a player's library, exiled face down by another, who may look at it and play it.
  defp apply_effect(s, {:top_taken, who, whose, until, pay}, spell, nil) do
    p = who(s, spell, who)
    q = who(s, spell, whose)

    case q && State.player(s, q).library do
      [top | _] when p != nil ->
        {exiled, s} = State.move(s, q, :library, top.id, :exile)

        s
        |> State.face_down(exiled.id, [p])
        |> State.event({:exiled_card, q, exiled.id})
        |> State.may_play(p, exiled.id, until, :play, pay)

      _ ->
        s
    end
  end

  # 701.38: each player votes, in turn order from the effect's controller; then what each vote does, one
  # word's after the other's. `:voter` is who voted.
  defp apply_effect(s, {:votes, words, then}, spell, nil),
    do: {:then, [{:voting, voters(s, spell.controller), words, then, []}]}

  defp apply_effect(_s, {:voting, [], _words, then, votes}, _spell, nil) do
    votes = Enum.reverse(votes)

    {:then,
     Enum.flat_map(then, fn
       # "If time gets more votes [or the vote is tied], ..." (701.38).
       {{:most, word, tied?}, effects} ->
         {own, others} = Enum.split_with(votes, fn {w, _} -> w == word end)

         most =
           others |> Enum.frequencies_by(&elem(&1, 0)) |> Map.values() |> Enum.max(fn -> 0 end)

         if length(own) > most or (tied? and length(own) == most), do: effects, else: []

       {word, effects} ->
         for {^word, p} <- votes, effect <- effects, do: chosen_as(effect, :voter, {:player, p})
     end)}
  end

  defp apply_effect(_s, {:voting, queue, words, then, votes}, _spell, nil),
    do: {:choice, {:voting, queue, words, then, votes}}

  # `Doppelgang.Casting`: "Until end of turn, you may cast creature spells from your graveyard ...".
  defp apply_effect(s, {:graveyard_casting, permission}, spell, nil),
    do: State.add_effect(s, nil, %{graveyard_casting: permission, player: spell.controller})

  # Each player in turn chooses up to one of them, and then the actions are done to all of them at once.
  defp apply_effect(s, {:each_player_chooses, requirement, actions}, spell, nil) do
    ids = for o <- every(s, requirement, spell), do: o.id
    {:then, [{:picking, from(s, spell.controller), ids, [], actions}]}
  end

  defp apply_effect(_s, {:picking, queue, ids, picked, actions}, _spell, nil)
       when queue == [] or ids == [] do
    if picked == [],
      do: {:then, []},
      else: {:then, [{:each, {:permanent, [{:ids, Enum.reverse(picked)}]}, actions}]}
  end

  defp apply_effect(_s, {:picking, queue, ids, picked, actions}, _spell, nil),
    do: {:choice, {:player_picks, queue, ids, picked, actions}}

  defp apply_effect(s, {:choose_exiled_card, types}, spell, nil) do
    cards =
      for {:exiled_card, q, id} <- exiled_cards(s, spell, :linked),
          o <- State.player(s, q).exile,
          o.id == id and Enum.any?(types, &(&1 in o.card.types)),
          do: {q, id}

    if cards == [] or State.permanent(s, spell.ability.source) == nil,
      do: s,
      else: {:choice, {:choose_linked, spell.controller, cards}}
  end

  # 707.10, 707.10c: a copy for each other creature that player controls that the spell could target,
  # each with one of them as its target.
  defp apply_effect(s, {:copy_for_each_other}, spell, nil) do
    id = spell.ability.subject

    with %{controller: p, targets: targets} = original <-
           Enum.find(s.stack, &(&1.id == id)) || known(s, id),
         false <- :uncopyable in original.card.keywords,
         i when i != nil <- Enum.find_index(targets, &(&1 != nil)) do
      requirement = Target.requirement(original, i)

      others =
        for {:permanent, other} = target <-
              Target.candidates(s, requirement, p, id, original.card),
            target not in targets,
            %{controller: ^p} = o <- [State.permanent(s, other)],
            Characteristics.creature?(s, o),
            do: target

      Enum.reduce(others, s, fn target, s ->
        copy = %{
          original
          | id: s.next_id,
            copy: true,
            controller: p,
            cast_from: nil,
            as_cast: %{},
            targets: Enum.map(targets, &if(&1 != nil, do: target))
        }

        %{s | stack: [copy | s.stack], next_id: s.next_id + 1}
        |> State.event({:copy, p, copy.card.name, copy.id})
        |> State.event({:new_target, p, copy.id, target})
      end)
    else
      _ -> s
    end
  end

  # 707.9: the copy just made, but for what's said of it.
  defp apply_effect(s, {:copy_except, exceptions}, spell, nil) do
    case Enum.find(this_way(s, spell), &match?({:copy, _, _, _}, &1)) do
      {:copy, _, _, id} ->
        State.update_spell(s, id, &%{&1 | card: Copy.excepting(&1.card, exceptions)})

      nil ->
        s
    end
  end

  # 401.5, 118.9: `Doppelgang.Casting.plays_top/2`.
  defp apply_effect(s, {:play_from_top, extra}, spell, nil),
    do: State.add_effect(s, nil, %{plays_top: extra, player: spell.controller})

  # 508.1d: `Doppelgang.Combat`.
  defp apply_effect(s, {:everyone_attacks}, spell, nil) do
    p = spell.controller
    State.add_effect(s, nil, %{everyone_attacks: p, until: {:next_turn, p}})
  end

  # Each reveals the top card of their library, loses life equal to the mana value of the other's, and
  # puts their own into their hand.
  defp apply_effect(s, {:reveal_for_each_other, i, j}, spell, nil) do
    players =
      for k <- [i, j],
          {:player, p} = target <- [Enum.at(spell.targets, k)],
          legal_target?(s, spell, k, target),
          do: p

    tops = for p <- players, do: {p, List.first(State.player(s, p).library)}

    s =
      for {p, %{card: card}} <- tops,
          reduce: s,
          do: (s -> State.event(s, {:reveal, p, card.name, :library}))

    s =
      for {p, _} <- tops,
          {q, %{card: card}} <- tops,
          q != p,
          n = Card.mana_value(card),
          n > 0,
          reduce: s,
          do: (s -> Doppelgang.Events.apply(s, {:lose_life, p, n}))

    for {p, %{id: id}} <- tops, reduce: s do
      s ->
        {moved, s} = State.move(s, p, :library, id, :hand)
        State.event(s, {:search_to_hand, p, moved.card.name})
    end
  end

  # 613.1f: from now on it has what this card says besides this ability.
  defp apply_effect(s, {:gains_other_abilities, _}, spell, {:permanent, id}),
    do: State.update_permanent(s, id, &Copy.gaining(&1, Copy.other_abilities(spell.card)))

  # The tokens its controller gets for a creature that died this way: copies of it, with half its power
  # and toughness as it last existed, rounded up.
  defp apply_effect(s, {:halves_of, i, n}, spell, nil) do
    with {:permanent, id} <- Enum.at(spell.targets, i),
         true <- Enum.any?(this_way(s, spell), &match?({:dies, _, _, ^id}, &1)),
         %{object: %{controller: p}, power_toughness: {power, toughness}} <- s.last_known[id] do
      half = fn n -> Integer.floor_div(n + 1, 2) end
      except = [{:pt, half.(power), half.(toughness)}]
      {:then, [{:by, {:player, p}, {:create_copies, n, {:object, id}, except, nil}}]}
    else
      _ -> s
    end
  end

  # "Each land played this way enters tapped."
  defp apply_effect(s, {:exiled_enters_tapped}, spell, nil) do
    for {:exiled_card, _q, id} <- exiled_cards(s, spell, :this_way), reduce: s do
      s -> State.update_card(s, id, &%{&1 | played_tapped: true})
    end
  end

  # 500.8.
  defp apply_effect(s, {:extra_step, :upkeep}, _spell, nil),
    do: %{s | extra_upkeeps: s.extra_upkeeps + 1}

  # 500.8: once this phase is over.
  defp apply_effect(s, {:extra_step, :upkeep_after_phase}, _spell, nil),
    do: %{s | later_upkeeps: s.later_upkeeps + 1}

  defp apply_effect(s, {:extra_step, :beginning}, _spell, nil),
    do: %{s | extra_beginnings: s.extra_beginnings + 1}

  # Life paid in turn until a round  # Life paid in turn until a round in which nobody pays any; then as many tokens each.
  defp apply_effect(s, {:life_rounds, token}, spell, nil),
    do: {:then, [{:life_round, from(s, spell.controller), 0, %{}, token}]}

  defp apply_effect(_s, {:life_round, [], 0, paid, token}, _spell, nil),
    do: {:then, for({p, n} <- paid, n > 0, do: {:create_tokens, n, token, {:player, p}})}

  defp apply_effect(s, {:life_round, [], _paid_now, paid, token}, spell, nil),
    do: {:then, [{:life_round, from(s, spell.controller), 0, paid, token}]}

  defp apply_effect(_s, {:life_round, queue, round, paid, token}, _spell, nil),
    do: {:choice, {:life_rounds, queue, round, paid, token}}

  # "Reveal cards from the top of your library until you reveal X nonland cards, where X is the number of
  # colors among permanents you control. For each of those colors, you may exile a card of that color
  # from among the revealed cards. Then shuffle."
  defp apply_effect(s, {:reveal_for_colours, requirement}, spell, nil) do
    p = spell.controller

    colours =
      for o <- every(s, requirement, spell), c <- Characteristics.colours(s, o), uniq: true, do: c

    {revealed, _} =
      Enum.reduce_while(State.player(s, p).library, {[], length(colours)}, fn
        _o, {revealed, 0} ->
          {:halt, {revealed, 0}}

        o, {revealed, n} ->
          {:cont, {[o | revealed], if(Card.land?(o.card), do: n, else: n - 1)}}
      end)

    revealed = Enum.reverse(revealed)

    s = Enum.reduce(revealed, s, &State.event(&2, {:reveal, p, &1.card.name, :library}))

    ids = for o <- revealed, do: o.id
    {:then, [{:exile_of_colours, Enum.sort(colours), ids}, {:shuffle_library, :you}], s}
  end

  defp apply_effect(s, {:exile_of_colours, [], _ids}, _spell, nil), do: s

  defp apply_effect(s, {:exile_of_colours, [colour | more] = colours, ids}, spell, nil) do
    p = spell.controller

    if of_colour(s, p, ids, colour) == [],
      do: {:then, [{:exile_of_colours, more, ids}]},
      else: {:choice, {:exile_of_colour, p, colours, ids}}
  end

  # "Choose exactly two creatures you control. ... where X is the difference between the chosen
  # creatures' powers": two of them, and then the effects, `:each_chosen` being each of the two. (Not
  # both, if there aren't two.)
  defp apply_effect(s, {:pair_chosen, requirement, then}, spell, nil) do
    if length(choosable(s, spell, spell.controller, requirement)) < 2,
      do: s,
      else:
        {:then,
         [{:each_chosen, {2, 2}, requirement, [{:remember_pair, :each}]}, {:pair_chosen, then}]}
  end

  defp apply_effect(s, {:remember_pair, _}, spell, {:permanent, id}),
    do: State.event(s, {:one_of_pair, spell.id, id})

  defp apply_effect(s, {:pair_chosen, then}, spell, nil) do
    ids = Enum.take(for({:one_of_pair, _, id} <- this_way(s, spell), do: id), 2)
    [a, b] = for id <- ids, do: Characteristics.power(s, State.permanent(s, id))

    then =
      Enum.flat_map(then, fn effect ->
        if elem(effect, tuple_size(effect) - 1) == :each_chosen,
          do: for(id <- ids, do: put_elem(effect, tuple_size(effect) - 1, {:permanent, id})),
          else: [effect]
      end)

    s = State.update_spell(s, spell.id, &%{&1 | x: abs(a - b)})
    {:then, [{:set_x, abs(a - b)} | then], s}
  end

  # What the tokens made next are (`create_tokens/7`).
  defp apply_effect(s, {:token_choice, choice}, _spell, nil), do: %{s | token_choice: choice}

  # 615.7, 609.7: the next damage a source of its controller's choice would deal them this turn is
  # prevented, and then ... (`Doppelgang.Damage`).
  defp apply_effect(s, {:shield_from_chosen, then}, spell, nil) do
    if sources(s, spell.controller) == [],
      do: s,
      else: {:choice, {:choose_source, spell.controller, then}}
  end

  defp apply_effect(s, {:shield, %{to: [:each]} = shield}, spell, {_, _} = object),
    do: apply_effect(s, {:shield, %{shield | to: [object]}}, spell, nil)

  # 708.2, 708.5: a 2/2 creature without a name, or already one. (A token of no card stays as it is.)
  defp apply_effect(s, {:turn_face_down, _}, _spell, {:permanent, id}) do
    o = State.permanent(s, id)

    if o.card.face_down,
      do: s,
      else: State.update_permanent(s, id, &%{&1 | card: Card.face_down(&1.card)})
  end

  # 601.2d: a shield for each target, as divided.
  defp apply_effect(s, {:shield_divided, {:each_from, i}, shield}, spell, nil) do
    for {target, k} <- spell.targets |> Enum.with_index() |> Enum.drop(i), reduce: s do
      s ->
        n = Enum.at(spell.division || [], k - i) || 0

        if n > 0 and target != nil and legal_target?(s, spell, k, target),
          do: apply_effect(s, {:shield, %{shield | to: [target], amount: n}}, spell, nil),
          else: s
    end
  end

  # 120.4a, 120.10: "Excess damage is dealt to that creature's controller instead."
  defp apply_effect(s, {:damage_spill, n, _}, spell, {:permanent, id} = target) do
    n = amount(s, spell, n)
    o = State.permanent(s, id)
    excess = Damage.excess_of(s, spell, o, n)

    dealt = [{spell, target, n - excess}, {spell, {:player, o.controller}, excess}]
    Damage.deal_all(s, for({_, _, n} = deal <- dealt, n > 0, do: deal), :damage)
  end

  # 615.12: what this spell or ability deals from now on can't be prevented.
  defp apply_effect(s, {:unpreventable_by_this}, spell, nil) do
    id = if spell.ability, do: spell.ability.source, else: spell.id
    State.add_effect(s, nil, %{unpreventable_by: id})
  end

  # 509.1b: "Target creature can't block ~ this turn."
  defp apply_effect(s, {:cant_block_it, _who, whom}, spell, {:permanent, id}) do
    ids = for {:permanent, id} <- shield_side(s, spell, [whom]), do: id
    keywords = [{:cant_block_these, {:creature, [{:ids, ids}]}}]
    if ids == [], do: s, else: State.add_effect(s, id, %{keywords: keywords})
  end

  # 615.1, 614.9: a shield for the rest of the turn (`Doppelgang.Damage`), with what it's about as it is now:
  # nothing if none of that is there any more. A source chosen for it is asked for (609.7).
  defp apply_effect(s, {:shield, shield}, spell, nil) do
    amount =
      case shield.amount do
        :all -> :all
        half when half in [:half_up, :half_down] -> half
        {:all_but, n} -> {:all_but, amount(s, spell, n)}
        {:amount, n} -> amount(s, spell, n)
        n -> n
      end

    then =
      for t <- shield.then do
        case t do
          {:from, quality, {:deal, to}} -> {:from, quality, {:deal, shield_side(s, spell, to)}}
          {:deal, to} -> {:deal, shield_side(s, spell, to)}
          {:counters, kind, on} -> {:counters, kind, shield_side(s, spell, on)}
          t -> t
        end
      end

    [to, by, instead] =
      for side <- [shield.to, shield.by, shield.instead], do: shield_side(s, spell, side)

    ready = %{shield | amount: amount, then: then, to: to, by: by, instead: instead}

    cond do
      amount == 0 or [] in [to, by, instead] ->
        s

      match?({:chosen, _}, by) ->
        p = spell.controller

        if shield_sources(s, p, {:shield, ready}) == [],
          do: s,
          else: {:choice, {:choose_source, p, {:shield, ready}}}

      true ->
        State.add_effect(s, nil, %{damage_shield: ready, player: spell.controller, by: spell})
    end
  end

  # "Prevent all damage that would be dealt to you and planeswalkers you control this turn by sources
  # you don't control", and turned back.
  defp apply_effect(s, {:shield_from_opponents_sources}, spell, nil),
    do: State.add_effect(s, nil, %{guard_from: :opponents, player: spell.controller, by: spell})

  # 707.10f: what the copy just made has, and the token it becomes.
  defp apply_effect(s, {:copy_spell_gaining, i, gained}, _spell, target) when target != nil,
    do: {:then, [{:copy_spell, {:target, i}, 1}, {:copy_gains, gained}], s}

  defp apply_effect(s, {:copy_gains, gained}, spell, nil) do
    case Enum.find(this_way(s, spell), &match?({:copy, _, _, _}, &1)) do
      {:copy, _, _, id} -> State.add_effect(s, id, gained)
      nil -> s
    end
  end

  # "Half their life", "half the cards in their hand", "half the permanents they control", rounded down.
  defp apply_effect(s, {:halve, what, _}, _spell, {:player, p}) do
    case what do
      :life ->
        life = div(max(State.player(s, p).life, 0), 2)
        if life > 0, do: Doppelgang.Events.apply(s, {:lose_life, p, life}), else: s

      :hand ->
        case div(length(State.hand(s, p)), 2) do
          0 -> s
          n -> {:choice, {:discard, p, {n, n}, :any, 0}}
        end

      :permanents ->
        case div(Enum.count(s.battlefield, &(&1.controller == p)), 2) do
          0 -> s
          n -> {:then, [{:sacrifice_n, n, :permanent, {:player, p}}]}
        end
    end
  end

  # 705: so many coins; how many came up heads is X from here on.
  defp apply_effect(s, {:flip_coins, n}, spell, nil) do
    s = Enum.reduce(1..n//1, s, fn _, s -> apply_effect(s, {:flip_coin}, spell, nil) end)
    flips = Enum.take(for({:coin_flip, _, flip} <- this_way(s, spell), do: flip), n)

    {:counted,
     State.update_spell(s, spell.id, &%{&1 | x: Enum.count(flips, fn f -> f == :won end)})}
  end

  # 500.11: `Doppelgang.Turn`.
  defp apply_effect(s, {:skip_turns, n, _}, _spell, {:player, p}),
    do:
      Enum.reduce(1..n//1, s, fn _, s ->
        State.add_effect(s, nil, %{skip_turn: true, player: p, until: :triggered})
      end)

  # "Exile cards from the top of your library until you exile an instant or sorcery card with lesser
  # mana value. Until end of turn, you may cast that card without paying its mana cost. Put each other
  # card exiled this way on the bottom of your library in a random order."
  defp apply_effect(s, {:exile_lesser_to_cast, filters}, spell, {:player, p}) do
    id = spell.ability.subject
    than = Enum.find(s.stack, &(&1.id == id)) || known(s, id)
    n = if than, do: Target.mana_value(s, than), else: 0

    {passed, found} =
      Enum.split_while(State.player(s, p).library, fn o ->
        Card.mana_value(o.card) >= n or not Enum.all?(filters, &Target.card_holds?(o.card, &1))
      end)

    {passed, rng} = shuffled(Enum.map(passed, & &1.id), s.rng)

    s =
      %{s | rng: rng} |> to_bottom(p, passed) |> State.event({:cascade, p, length(passed)})

    case found do
      [] ->
        s

      [card | _] ->
        {exiled, s} = State.move(s, p, :library, card.id, :exile)

        s
        |> State.event({:exile_top, p, exiled.card.name})
        |> State.event({:exiled_card, p, exiled.id})
        |> State.may_play(p, exiled.id, s.turn, :cast, :free)
    end
  end

  defp apply_effect(s, {:keep_drawn, n, life}, spell, player),
    do: apply_effect(s, {:keep_drawn, n, life, []}, spell, player)

  defp apply_effect(s, {:keep_drawn, 0, _life, _done}, _spell, _player), do: s

  defp apply_effect(s, {:keep_drawn, n, life, done}, _spell, {:player, p}) do
    if Enum.all?(drawn_now(s, p), &(&1.id in done)),
      do: s,
      else: {:choice, {:keep_drawn, p, n, life, done}}
  end

  # 704.5e: a copy of a card that isn't on the stack or the battlefield ceases to exist.
  defp apply_effect(s, {:cease_all, ids}, spell, nil) do
    State.update_player(s, spell.controller, fn player ->
      %{player | exile: Enum.reject(player.exile, &(&1.id in ids))}
    end)
  end

  # 707.12: "Copy that card X times. You may cast the copies without paying their mana costs.":
  # up to `n` of them.
  defp apply_effect(s, {:card_copies, which, times, n, pay}, spell, nil) do
    {ids, s} = copy_cards(s, spell.controller, copied_cards(s, spell, which), times)
    {:then, [{:cast_among, {:ids, ids}, n, pay}, {:cease_all, ids}], s}
  end

  # 113.6: the card just exiled has these abilities while it's there.
  defp apply_effect(s, {:exiled_gains, abilities}, spell, nil) do
    case exiled_now(s, spell) do
      {_owner, id} -> State.update_card(s, id, &%{&1 | exile_abilities: abilities})
      nil -> s
    end
  end

  # What it gains that isn't of objects ("you may play lands from your graveyard"): its card says
  # it from now on, though a copy of it doesn't (707.2).
  defp apply_effect(s, {:gains_text, said, _}, _spell, {:permanent, id}),
    do: State.update_permanent(s, id, &Copy.gaining(&1, said))

  # 508.1c: "they can't attack this turn".
  defp apply_effect(s, {:player_cant_attack, _}, _spell, {:player, p}),
    do: State.add_effect(s, nil, %{attacks_barred: p})

  # Another player's library is searched by the effect's controller.
  defp apply_effect(s, {:search_other, _, groups, to}, spell, {:player, q}) do
    p = spell.controller
    s = State.event(s, {:searches, p})

    if searchable(s, q, groups) == [],
      do: State.shuffle_library(s, q),
      else: {:choice, {:search_other, p, q, groups, to}, s}
  end

  # 701.3: each of the targets from `from` on attached to target `i`; `then` if one was.
  defp apply_effect(s, {:attach_targets, from, i, then}, spell, nil) do
    legal? = fn k -> legal_target?(s, spell, k, Enum.at(spell.targets, k)) end

    equipment =
      for {{:permanent, id}, k} <- spell.targets |> Enum.with_index() |> Enum.drop(from),
          legal?.(k),
          do: id

    host =
      case i do
        :subject -> with %{id: id} <- State.permanent(s, spell.ability.subject), do: id
        i -> with {:permanent, id} <- Enum.at(spell.targets, i), true <- legal?.(i), do: id
      end

    if is_integer(host) do
      attached =
        for id <- equipment,
            o = State.permanent(s, id),
            o.attached_to != host and
              attachable?(s, o.card, State.permanent(s, host), o.controller),
            do: id

      s =
        Enum.reduce(attached, s, fn id, s ->
          s |> State.set_attached(id, host) |> State.event({:attach, id, host})
        end)

      if attached == [], do: s, else: {:then, then, s}
    else
      s
    end
  end

  # 603.12, of a reflexive ability about a target of this one ("that creature deals damage ...").
  # (Of what was just put onto the battlefield: "return target creature card ... . When you do, it
  # fights ...".)
  defp apply_effect(s, {:reflexive_about, trigger, :entered}, spell, nil) do
    case entered(s, spell) do
      %{id: id} ->
        source = if spell.ability, do: spell.ability.source, else: spell.id
        trigger = Map.put(trigger, :subject, id)
        State.event(s, {:reflexive, spell.controller, source, spell.card.name, trigger})

      nil ->
        s
    end
  end

  defp apply_effect(s, {:reflexive_about, trigger, i}, spell, nil) do
    {_, id} = Enum.at(spell.targets, i)
    source = if spell.ability, do: spell.ability.source, else: spell.id
    trigger = Map.put(trigger, :subject, id)
    State.event(s, {:reflexive, spell.controller, source, spell.card.name, trigger})
  end

  # Paradigm: a copy of the exiled spell's card, cast from exile without paying its mana cost.
  # (What isn't cast ceases to exist, 704.5e.)
  defp apply_effect(s, {:cast_paradigm, name}, spell, nil),
    do: apply_effect(s, {:cast_paradigm, name, :free}, spell, nil)

  defp apply_effect(s, {:cast_paradigm, name, pay}, spell, nil) do
    p = spell.controller
    copy = %Object{id: s.next_id, card: Card.get(name), owner: p, controller: p, copy: true}
    s = State.update_player(s, p, &%{&1 | exile: [copy | &1.exile]})
    gone = [{:cease, copy.id}]
    may = {:may, :you, [{:cast_card, {:card, copy.id}, pay}], [], gone}
    {:then, [may], %{s | next_id: s.next_id + 1}}
  end

  defp apply_effect(s, {:unpreventable}, spell, nil) do
    %{s | effects: s.effects ++ [%{object: nil, unpreventable: true}]}
    |> State.event({:unpreventable, spell.controller})
  end

  # 615: a prevention effect until end of turn on damage from sources with the quality.
  defp apply_effect(s, {:prevent_from, quality}, spell, nil) do
    %{s | effects: s.effects ++ [%{object: nil, prevent: quality}]}
    |> State.event({:prevent_from, spell.controller, quality})
  end

  # 110.2a: under the control of the player told to return it, unless it says "under its owner's
  # control".
  defp apply_effect(s, {:return_card, _, opts}, spell, {:card, owner, id}) do
    types = Map.get(opts, :set_types)
    controller = if opts[:control] == :you, do: spell.controller, else: owner

    {o, s} =
      if opts[:transformed] do
        back_face_up(s, controller, id, opts)
      else
        returned_to_battlefield(s, controller, id,
          tapped: opts.tapped,
          counters: returned_counters(s, id, opts.counters),
          with:
            &cond do
              types -> %{&1 | card: Card.retyped(&1.card, types)}
              opts[:face_down] -> %{&1 | card: Card.face_down(&1.card)}
              true -> &1
            end
        )
      end

    s = if o != nil and opts[:gains], do: State.add_effect(s, o.id, opts.gains), else: s
    if o != nil and opts[:attacking], do: attack_with(s, spell.controller, [o.id]), else: s
  end

  # A card targeted in a graveyard.
  defp apply_effect(s, {:return_card, _, opts}, spell, {:card, id}) do
    owner = graveyard_owner(s, id)
    apply_effect(s, {:return_card, :target, opts}, spell, {:card, owner, id})
  end

  # Its owner chooses.
  defp apply_effect(s, {:top_or_bottom, i}, spell, target),
    do: apply_effect(s, {:top_or_bottom, [:top, :bottom], i}, spell, target)

  # In one of those places of the library (`:top`, `:bottom`, or `{:from_top, n}`).
  defp apply_effect(s, {:top_or_bottom, where, _}, _spell, {:permanent, id}),
    do: {:choice, {:top_or_bottom, State.permanent(s, id).owner, id, where}}

  defp apply_effect(s, {:top_or_bottom, where, _}, _spell, {:spell, id}),
    do: {:choice, {:top_or_bottom, Enum.find(s.stack, &(&1.id == id)).owner, {:spell, id}, where}}

  # A card in a graveyard: its owner's choice.
  defp apply_effect(s, {:top_or_bottom, where, _}, _spell, {:card, id}) do
    case State.locate(s, id) do
      {owner, :graveyard} -> {:choice, {:top_or_bottom, owner, {:card, id}, where}}
      _ -> s
    end
  end

  # The card that was just put into a graveyard ("when this dies, put it on the bottom of its
  # owner's library").
  defp apply_effect(s, {:put_on_library, _, position}, _spell, {:card, owner, id}) do
    zone =
      if Enum.any?(State.player(s, owner).exile, &(&1.id == id)), do: :exile, else: :graveyard

    {card, s} = State.move(s, owner, zone, id, :library, position)
    State.event(s, {:put_on_library, owner, card.card.name})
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

  defp apply_effect(s, {:grant_abilities, abilities, _}, spell, {:permanent, id}) do
    whens = for t <- Map.get(abilities, :triggers, []), do: t.when

    s
    |> State.add_effect(id, Map.put(abilities, :quoted, true))
    |> State.event({:grant, spell.card.name, id, whens})
  end

  # 702.11b: a player with hexproof until end of turn. Other keywords: players have none
  # to gain ("a creature dealt damage this way", a player).
  defp apply_effect(s, {:grant, keywords, _}, _spell, {:player, p}) do
    if :hexproof in keywords, do: State.event(s, {:player_hexproof, p}), else: s
  end

  defp apply_effect(s, {:counter, _}, spell, {:spell, id}), do: counter(s, spell, id)

  # 406.1: "exile target spell": not countered (a spell that can't be countered is exiled
  # all the same); a copy or an ability ceases to exist (707.10a).
  defp apply_effect(s, {:exile, _}, %{id: id, copy: false}, {:spell, id}),
    # A spell that exiles itself as it resolves stays on the stack until it's done, then goes
    # to exile.
    do: State.update_spell(s, id, &%{&1 | then_exile: true})

  defp apply_effect(s, {:exile, _}, _spell, {:spell, id}),
    do: leave_stack(s, Enum.find(s.stack, &(&1.id == id)), :exile)

  # "Return target spell to its owner's hand": not countered either.
  defp apply_effect(s, {:return_to_hand, _}, spell, {:spell, id}) do
    object = Enum.find(s.stack, &(&1.id == id))
    s |> leave_stack(object, :hand) |> returned_to_hand(spell, object)
  end

  # 701.5: a spell put into its owner's library isn't countered: "second from the top".
  defp apply_effect(s, {:put_on_library, _, {:from_top, _} = where}, _spell, {:spell, id}) do
    %{owner: owner} = Enum.find(s.stack, &(&1.id == id))
    s |> State.move(owner, :stack, id, :library, where) |> elem(1)
  end

  # "You may put it on the bottom of its owner's library".
  defp apply_effect(s, {:put_on_library, _, where}, _spell, {:spell, id})
       when where in [:top, :bottom] do
    object = Enum.find(s.stack, &(&1.id == id))
    leave_stack(s, object, if(where == :top, do: :library_top, else: :library_bottom))
  end

  # 614.1a: "If that spell is countered this way, exile it instead of putting it into its
  # owner's graveyard", or `:hand` or `:library_top`.
  defp apply_effect(s, {:counter, _, to}, spell, {:spell, id}), do: counter(s, spell, id, to)

  # 614.1c: "that creature enters with an additional +1/+1 counter on it": as the spell
  # resolves and it enters (see `resolve_top/1`).
  # "... for each Dog and/or Wolf you control": those its controller has as it enters.
  defp apply_effect(s, {:enters_with_counters, kind, {:entering, q}, _}, spell, {:spell, id}),
    do: State.add_effect(s, id, %{enters_with: %{kind => {{:amount, q}, spell.controller}}})

  # Said of what the same effect has just put onto the battlefield: it had them as it entered.
  defp apply_effect(s, {:enters_with_counters, kind, n, i}, spell, {:permanent, id}),
    do: apply_effect(s, {:put_counters, kind, n, i}, spell, {:permanent, id})

  defp apply_effect(s, {:enters_with_counters, kind, n, _}, _spell, {:spell, id}),
    do: if(n > 0, do: State.add_effect(s, id, %{enters_with: %{kind => n}}), else: s)

  # 118.12: "unless [a player] pays": that player chooses whether to pay, if they can.
  defp apply_effect(s, {:counter_unless_pays, cost, i}, spell, on),
    do: apply_effect(s, {:counter_unless_pays, cost, i, nil}, spell, on)

  defp apply_effect(s, {:counter_unless_pays, cost, _, to}, spell, {:spell, id}) do
    p = Enum.find(s.stack, &(&1.id == id)).controller

    case unless_cost(s, spell, cost) do
      [] ->
        s

      cost ->
        if Mana.affordable?(s, p, cost),
          do: {:choice, {:pay_or, :pay_unless, p, cost, [], [{:countered, id, to}]}},
          else: counter(s, spell, id, to)
    end
  end

  defp apply_effect(s, {:countered, id}, spell, nil), do: counter(s, spell, id)
  defp apply_effect(s, {:countered, id, to}, spell, nil), do: counter(s, spell, id, to)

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

  # "Each opponent attacking that player does the same": the effect for each opponent of the
  # controller who is attacking the player the source Aura is attached to.
  defp apply_effect(s, {:as_each, :attackers_of_enchanted, effect}, spell, nil) do
    # 608.2h: gone, the Aura is attached as it last was.
    source = spell.ability.source
    aura = State.permanent(s, source) || get_in(s.last_known, [source, :object])
    host = with %{attached_to: {:player, host}} <- aura, do: host

    # A player who controls a creature attacking that player, not a planeswalker of theirs.
    attacks? = fn id ->
      not is_map_key(s.attack_targets, id) and State.permanent(s, id) != nil
    end

    attacking =
      for q <- s.order,
          q != spell.controller,
          q == s.active,
          host in State.defenders(s, q),
          Enum.any?(s.attackers, attacks?),
          do: q

    Enum.reduce(attacking, s, &apply_effect(&2, effect, spell, {:player, &1}))
  end

  # Each card from the graveyard into the library, which is then shuffled.
  defp apply_effect(s, {:graveyard_to_library, who}, spell, {:player, p}),
    do: apply_effect(s, {:zones_to_library, [:graveyard], who}, spell, {:player, p})

  # 113.6: for the rest of the game.
  defp apply_effect(s, {:player_has, flag, _}, _spell, {:player, p}),
    do: State.update_player(s, p, &%{&1 | has: Enum.uniq([flag | &1.has])})

  # The top card of the library, or one of the hand at random, shown to the ability's
  # controller only (`State.seen`).
  defp apply_effect(s, {:look_at_card, zone, _}, spell, {:player, p}) do
    case Map.fetch!(State.player(s, p), zone) do
      [] ->
        s

      [top | _] = cards ->
        {card, s} =
          if zone == :library do
            {top, s}
          else
            {i, rng} = :rand.uniform_s(length(cards), s.rng)
            {Enum.at(cards, i - 1), %{s | rng: rng}}
          end

        looker = spell.controller
        seen = [{p, zone, card.card.name} | Map.get(s.seen, looker, [])]
        State.event(%{s | seen: Map.put(s.seen, looker, seen)}, {:look, looker, p, zone})
    end
  end

  # A revealed hand is shown to every player.
  defp apply_effect(s, {:reveal_hand, _}, _spell, {:player, p}) do
    names = s |> State.hand(p) |> Enum.map(& &1.card.name) |> Enum.sort()
    State.event(s, {:reveal, p, names})
  end

  # 701.9b: a player told to discard chooses the cards; with an empty hand nothing happens.
  # "Discard up to two cards": as many as they choose, up to two.
  # 113.6: "can't cause you to discard cards" (`shielded?/4`): nothing happens.
  defp apply_effect(s, {:discard, {min, max}, _}, spell, {:player, p}) do
    max = if max == :any, do: length(State.hand(s, p)), else: max

    cond do
      shielded?(s, spell, p, :cant_discard_by_opponents) -> s
      State.hand(s, p) == [] -> State.update_spell(s, spell.id, &%{&1 | x: 0})
      true -> {:choice, {:discard, p, {min, max}, :any, 0}}
    end
  end

  # "Put any number of cards from your hand on the bottom of your library": the player
  # chooses which, as for a discard, and how many is X for what follows.
  defp apply_effect(s, {:bottom_from_hand, {min, max}, _}, spell, {:player, p}) do
    max = if max == :any, do: length(State.hand(s, p)), else: max

    if State.hand(s, p) == [],
      do: State.update_spell(s, spell.id, &%{&1 | x: 0}),
      else: {:choice, {:discard, p, {min, max}, {:library_bottom, :any}, 0}}
  end

  defp apply_effect(s, {:discard, n, _}, spell, {:player, p}) do
    cond do
      shielded?(s, spell, p, :cant_discard_by_opponents) -> s
      State.hand(s, p) == [] -> s
      true -> {:choice, {:discard, p, {n, n}, :any, 0}}
    end
  end

  defp apply_effect(s, {:draw, n, _}, _spell, {:player, p}),
    do: draws(s, p, Draws.number(s, p, n))

  # 104.2b: the game ends as soon as an effect says a player wins (`run/3` stops there), if
  # nothing says they can't.
  defp apply_effect(s, {:win_game, _}, _spell, {:player, p}) do
    if State.cant_win?(s, p),
      do: s,
      else: s |> State.update_player(p, &%{&1 | won: true}) |> State.event({:wins, p})
  end

  # 500.7: each extra turn is taken immediately after this one; the most recently
  # created is taken first, so the new turns go on the front of the list.
  defp apply_effect(s, {:extra_turns, n, _}, _spell, {:player, p}),
    do: %{s | extra_turns: List.duplicate(p, n) ++ s.extra_turns}

  # How many were discarded is X ("then draw that many").
  defp apply_effect(s, {:discard_hand, who, :counted}, spell, {:player, p}) do
    n = length(State.hand(s, p))
    s = apply_effect(s, {:discard_hand, who}, spell, {:player, p})
    {:counted, State.update_spell(s, spell.id, &%{&1 | x: n - length(State.hand(s, p))})}
  end

  defp apply_effect(s, {:discard_hand, _}, spell, {:player, p}) do
    if shielded?(s, spell, p, :cant_discard_by_opponents),
      do: s,
      else: State.hand(s, p) |> Enum.reduce(s, &discard(&2, p, &1.id))
  end

  # 701.9b: at random, one after another.
  defp apply_effect(s, {:discard_random, n, _}, spell, {:player, p}) do
    if shielded?(s, spell, p, :cant_discard_by_opponents) do
      s
    else
      {ids, rng} = shuffled(for(o <- State.hand(s, p), do: o.id), s.rng)
      ids |> Enum.take(n) |> Enum.reduce(%{s | rng: rng}, &discard(&2, p, &1))
    end
  end

  # 101.4: each player chooses their cards in turn order (what's chosen from a hand isn't
  # shown), then it happens to all of them at once: `:discard`, or `:battlefield`.
  # (`who` may be `:you`, or the player who is the target of that index.)
  defp apply_effect(s, {:each_card, who, zone, kinds, {min, max}, action}, spell, nil) do
    chosen? =
      case who do
        :each_player ->
          fn _ -> true end

        :each_opponent ->
          &(&1 != spell.controller)

        :you ->
          &(&1 == spell.controller)

        i when is_integer(i) ->
          target = Enum.at(spell.targets, i)
          legal? = target != nil and legal_target?(s, spell, i, target)
          &(legal? and target == {:player, &1})
      end

    queue =
      for p <- apnap(s),
          chosen?.(p),
          action != :discard or not shielded?(s, spell, p, :cant_discard_by_opponents),
          do: {p, min, max}

    next_card(s, queue, {zone, kinds, action}, [])
  end

  # Balance: each player keeps as many as the player with the fewest has, of permanents that
  # fit, or of cards in hand (`:hand`).
  defp apply_effect(s, {:down_to_fewest, :hand}, spell, nil) do
    fewest = s.order |> Enum.map(&length(State.hand(s, &1))) |> Enum.min()

    queue =
      for p <- apnap(s),
          n = length(State.hand(s, p)) - fewest,
          n > 0 and not shielded?(s, spell, p, :cant_discard_by_opponents),
          do: {p, n, n}

    next_card(s, queue, {:hand, [:any], :discard}, [])
  end

  defp apply_effect(s, {:down_to_fewest, requirement}, spell, nil) do
    counts = Map.new(s.order, &{&1, length(sacrificeable(s, &1, requirement))})
    fewest = counts |> Map.values() |> Enum.min()

    queue =
      for p <- apnap(s),
          counts[p] > fewest and not shielded?(s, spell, p, :cant_sacrifice_by_opponents),
          do: {p, counts[p] - fewest}

    next_sacrifice(s, queue, requirement, [])
  end

  # Every card of those zones into its owner's library, which is then shuffled.
  defp apply_effect(s, {:zones_to_library, zones, _}, _spell, {:player, p}) do
    cards = for(zone <- zones, o <- Map.fetch!(State.player(s, p), zone), do: {zone, o.id})

    cards
    |> Enum.reduce(s, fn {zone, id}, s -> s |> State.move(p, zone, id, :library) |> elem(1) end)
    |> State.shuffle_library(p)
    |> State.event({:zones_to_library, p, zones})
    |> State.event({:shuffled_in, p, length(cards)})
  end

  # "All nonland cards from your graveyard": only those of the kind.
  defp apply_effect(s, {:graveyard_to_library, _who, kind}, _spell, {:player, p}) do
    ids = for o <- State.player(s, p).graveyard, card_kind?(o.card, kind), do: o.id

    ids
    |> Enum.reduce(s, fn id, s -> s |> State.move(p, :graveyard, id, :library) |> elem(1) end)
    |> State.shuffle_library(p)
    |> State.event({:shuffled_in, p, length(ids)})
  end

  # Every card in a hand or library, exiled; linked to the ability's source (607.2a).
  defp apply_effect(s, {:exile_zone, zone, _}, spell, {:player, p}) do
    cards = Map.fetch!(State.player(s, p), zone)
    s = if zone == :library, do: State.update_player(s, p, &%{&1 | known_top: 0}), else: s

    cards
    |> Enum.reduce(s, fn o, s ->
      {exiled, s} = State.move(s, p, zone, o.id, :exile)
      s = State.event(s, {:exiled_card, p, exiled.id})

      if spell.ability,
        do: State.link_exile(s, spell.ability.source, p, exiled.id, false),
        else: s
    end)
    |> State.event({:exile_zone, p, zone, length(cards)})
  end

  # 701.38a: each player votes, starting with the controller, for one of the permanents that
  # fit (from the controller's side); the action is done to each with the most votes.
  defp apply_effect(s, {:vote_for, requirement, action}, spell, nil) do
    p = spell.controller

    case for(o <- choosable(s, spell, p, requirement), do: o.id) do
      [] -> s
      ids -> {:choice, {:vote, [p | Enum.reject(s.order, &(&1 == p))], ids, %{}, action}}
    end
  end

  # The controller puts that player's permanents into two piles, one permanent at a time, and
  # the player chooses the pile they sacrifice.
  defp apply_effect(s, {:sacrifice_pile, _}, spell, {:player, p}) do
    ids = for o <- s.battlefield, o.controller == p, do: o.id

    cond do
      ids == [] -> s
      shielded?(s, spell, p, :cant_sacrifice_by_opponents) -> s
      true -> {:choice, {:permanent_piles, spell.controller, p, [], ids}}
    end
  end

  # Empower N: N loyalty counters on a token of the named planeswalker type the player
  # controls, created first if they control none.
  defp apply_effect(s, {:empower, name, n}, spell, {:player, p}) do
    subtypes = Card.token(name).subtypes

    find = fn s ->
      Enum.find(s.battlefield, fn o ->
        o.controller == p and o.token and :planeswalker in Characteristics.types(s, o) and
          Enum.any?(subtypes, &(&1 in Characteristics.subtypes(s, o)))
      end)
    end

    {s, token} =
      case find.(s) do
        nil ->
          s = create_tokens(s, p, 1, name, false, spell)
          {s, find.(s)}

        token ->
          {s, token}
      end

    if n > 0, do: add_counters(s, token.id, :loyalty, n), else: s
  end

  # 104.3e: an effect says the player loses the game (carried out with the state-based
  # actions, `Doppelgang.Turn`).
  defp apply_effect(s, {:lose_game, _}, _spell, {:player, p}),
    do: State.update_player(s, p, &%{&1 | lost: true})

  # 119.3: life gained or lost changes the life total.
  defp apply_effect(s, {:gain_life, n, _}, _spell, {:player, p}) do
    Doppelgang.Events.apply(s, {:gain_life, p, n})
  end

  defp apply_effect(s, {:lose_life, n, _}, _spell, {:player, p}) do
    Doppelgang.Events.apply(s, {:lose_life, p, n})
  end

  defp apply_effect(s, {:pump, power, toughness, _}, spell, {:permanent, id}) do
    s
    |> State.add_effect(id, %{power: power, toughness: toughness})
    |> State.event({:pump, spell.card.name, id, power, toughness})
  end

  # 701.10a-b: doubling a creature's power (and toughness): it gets +X/+Y, what they are as
  # this resolves (less than 0 too: -X/-0 then, 701.10c).
  defp apply_effect(s, {:double, stats, _}, spell, {:permanent, id}) do
    o = State.permanent(s, id)
    power = if :power in stats, do: Characteristics.power(s, o), else: 0
    toughness = if :toughness in stats, do: Characteristics.toughness(s, o), else: 0
    apply_effect(s, {:pump, power, toughness, nil}, spell, {:permanent, id})
  end

  # A creature spell that gains a keyword has it as the permanent it becomes (see
  # `resolve_top/1`).
  defp apply_effect(s, {:grant, keywords, _}, _spell, {:spell, id}),
    do: State.add_effect(s, id, %{keywords: keywords})

  defp apply_effect(s, {:grant, keywords, _}, spell, {:permanent, id}) do
    # 608.2b: whether a target is legal is seen once, before what the spell or ability itself makes
    # of it ("gains protection from creatures ... . It explores": `Target.legal?/4`).
    changes =
      if Enum.any?(keywords, &match?({:protection, _}, &1)),
        do: %{keywords: keywords, by_spell: spell.id},
        else: %{keywords: keywords}

    s
    |> State.add_effect(id, changes)
    |> State.event({:grant, spell.card.name, id, keywords})
  end

  # 701.17a: the player chooses which of their permanents to sacrifice; with fewer than
  # asked for, they sacrifice them all.
  # 101.4: "each player sacrifices": the active player chooses first, then each other player
  # in turn order, knowing what was chosen before; then all of them are sacrificed at once.
  # Each player in turn order (101.4) chooses one nonland permanent of each type to keep;
  # then each sacrifices the rest at once.
  # `who`: `:each_player` or `:each_opponent`; `lands?`: lands are among what they choose from
  # and what's sacrificed.
  defp apply_effect(s, {:keep_total_power, n}, spell, nil),
    do:
      apply_effect(
        s,
        {:keep_one_of_each, [{:total_power, n}], :each_player, :creatures},
        spell,
        nil
      )

  defp apply_effect(s, {:keep_one_of_each, types, who, lands?}, spell, nil) do
    players =
      for p <- s.order,
          who == :each_player or p != spell.controller,
          not shielded?(s, spell, p, :cant_sacrifice_by_opponents),
          do: p

    queue = for p <- players, type <- types, do: {p, type}

    case next_keep(s, queue, [], {players, lands?}) do
      {:choice, choice} -> {:choice, choice}
      s -> s
    end
  end

  defp apply_effect(s, {:sacrifice_each, n, kind}, spell, nil) do
    {after_active, before} = Enum.split_while(s.order, &(&1 != s.active))

    queue =
      for p <- before ++ after_active,
          not shielded?(s, spell, p, :cant_sacrifice_by_opponents),
          do: {p, n}

    next_sacrifice(s, queue, kind, [])
  end

  defp apply_effect(s, {:sacrifice_n, n, kind, _}, spell, {:player, p}) do
    if shielded?(s, spell, p, :cant_sacrifice_by_opponents),
      do: s,
      else: sacrifice_choice(s, p, n, but_host(s, spell, kind))
  end

  # 702.84a: unearth returns the card from its owner's graveyard, if it's still there.
  defp apply_effect(s, {:unearth}, spell, nil) do
    p = spell.controller
    id = spell.ability.source

    if Enum.any?(State.player(s, p).graveyard, &(&1.id == id)) do
      return_to_battlefield(s, p, id, with: &%{&1 | unearthed: true})
    else
      s
    end
  end

  defp apply_effect(s, {:connive, n, _}, _spell, {:permanent, id}),
    do: connive(s, controller_of(s, id), id, n)

  # Looking at the top cards of a library: the player chooses what to take.
  defp apply_effect(s, {:dig, n, filter, take, into, to, _}, spell, {:player, owner}) do
    # "With mana value less than or equal to the number of lands you control": worked out now.
    filter =
      case filter do
        %{max_mana_value: {:amount, amount}} ->
          %{filter | max_mana_value: amount(s, spell, amount)}

        _ ->
          filter
      end

    case Enum.take(State.player(s, owner).library, n) do
      [] ->
        State.event(s, {:took, spell.controller, 0})

      looked ->
        ids = Enum.map(looked, & &1.id)
        # "With mana value X or less": the spell's X.
        filter =
          case filter do
            %{max_mana_value: :x} -> %{filter | max_mana_value: spell.x || 0}
            _ -> filter
          end

        {:choice, {:dig, spell.controller, owner, ids, filter, take, {into, to}}}
    end
  end

  # Scavenge: as many counters as the card's power (it's in exile by now, 702.97a).
  defp apply_effect(s, {:put_counters, kind, :card_power, i}, spell, target),
    do: apply_effect(s, {:put_counters, kind, spell.card.power, i}, spell, target)

  # "Equal to the difference": its power above its base power (208.4).
  defp apply_effect(s, {:put_counters, kind, :power_above_base, i}, spell, {:permanent, id}) do
    o = State.permanent(s, id)
    n = Characteristics.power(s, o) - elem(Characteristics.base_power_toughness(s, o), 0)
    if n > 0, do: apply_effect(s, {:put_counters, kind, n, i}, spell, {:permanent, id}), else: s
  end

  defp apply_effect(s, {:put_counters, kind, n, _}, _spell, {:permanent, id}),
    do: add_counters(s, id, kind, n)

  # 716.2: a Class gains its next level.
  defp apply_effect(s, {:set_class_level, n, _}, _spell, {:permanent, id}) do
    s |> State.update_permanent(id, &%{&1 | class_level: n}) |> State.event({:class_level, id, n})
  end

  # 701.10e: doubling the counters of a kind on a permanent puts that many more on it.
  # "Each kind of counter" on it: every kind it has.
  defp apply_effect(s, {:double_counters, :each, _} = effect, spell, {:permanent, id}) do
    for {kind, _} <- State.permanent(s, id).counters, reduce: s do
      s -> apply_effect(s, put_elem(effect, 1, kind), spell, {:permanent, id})
    end
  end

  defp apply_effect(s, {:double_counters, kind, _}, _spell, {:permanent, id}) do
    case Map.get(State.permanent(s, id).counters, kind, 0) do
      0 -> s
      n -> add_counters(s, id, kind, n)
    end
  end

  # 702.171b: saddled until end of turn (`Doppelgang.Turn` clears it in the cleanup step).
  # 702.171b: "it becomes saddled until end of turn".
  defp apply_effect(s, {:become_saddled, _}, spell, {:permanent, _} = target),
    do: apply_effect(s, {:saddle}, spell, target)

  # 702.179: a player's speed is reduced, but not below 1.
  defp apply_effect(s, {:reduce_speed, n, _}, _spell, {:player, p}) do
    case State.player(s, p).speed do
      speed when is_integer(speed) and speed > 1 ->
        State.update_player(s, p, &%{&1 | speed: max(speed - n, 1)})

      _ ->
        s
    end
  end

  defp apply_effect(s, {:saddle}, _spell, {:permanent, id}),
    do: s |> State.update_permanent(id, &%{&1 | saddled: true}) |> State.event({:saddled, id})

  # 702.149a, 702.149d: training puts a +1/+1 counter on it, and so it trains.
  defp apply_effect(s, {:train}, _spell, {:permanent, id}),
    do: s |> add_counters(id, :p1p1, 1) |> State.event({:trains, id})

  # 701.47a: amass, onto an Army creature its controller controls (chosen, if there are
  # several), else a new 0/0 Army token; the Army becomes the amassing subtype too.
  defp apply_effect(s, {:amass, type, n, token}, spell, {:player, p}) do
    armies =
      for o <- s.battlefield,
          o.controller == p,
          :army in Characteristics.subtypes(s, o),
          Characteristics.creature?(s, o),
          do: o.id

    case armies do
      [] ->
        s = apply_effect(s, {:create_tokens, 1, token}, spell, {:player, p})
        apply_effect(s, {:amass_onto, type, n}, spell, {:permanent, List.last(s.battlefield).id})

      [army] ->
        apply_effect(s, {:amass_onto, type, n}, spell, {:permanent, army})

      _ ->
        army = {:creature, [subtype: :army, controller: :you]}
        {:choice, {:choose_each, p, {1, 1}, army, [], [{:amass_onto, type, n}]}}
    end
  end

  defp apply_effect(s, {:amass_onto, type, n}, _spell, {:permanent, army}) do
    s
    |> State.update_permanent(army, fn o ->
      %{o | card: %{o.card | subtypes: Enum.uniq(o.card.subtypes ++ [type])}}
    end)
    |> State.event({:amassed, army})
    |> then(&if(n > 0, do: add_counters(&1, army, :p1p1, n), else: &1))
  end

  # 701.44a: the creature's controller reveals the top card of their library: a land goes
  # to their hand; otherwise the creature gets a +1/+1 counter and they choose whether the
  # card stays on top or goes to the graveyard. An empty library reveals nothing, which is
  # not a land.
  # 614.1a: "instead you scry 1, then that creature explores".
  defp apply_effect(s, {:explore, i}, spell, {:permanent, id} = target) when i != :scried do
    p = controller_of(s, id)

    if State.player_has?(s, p, :scries_before_exploring),
      do: {:then, [{:as_player, p, {:scry, 1, :you}}, {:explore_after, id}]},
      else: apply_effect(s, {:explore, :scried}, spell, target)
  end

  defp apply_effect(s, {:explore_after, id}, spell, nil),
    do: apply_effect(s, {:explore, :scried}, spell, {:permanent, id})

  defp apply_effect(s, {:explore, :scried}, _spell, {:permanent, id}) do
    p = controller_of(s, id)
    counter = &if(State.permanent(&1, id), do: add_counters(&1, id, :p1p1, 1), else: &1)

    case State.player(s, p).library do
      [] ->
        counter.(s)

      [top | _] ->
        s =
          s
          |> State.event({:reveal_top, p, top.card.name})
          |> State.event({:explored, id, if(Card.land?(top.card), do: :land, else: :nonland)})

        if Card.land?(top.card) do
          {land, s} = State.move(s, p, :library, top.id, :hand)

          s
          |> State.event({:to_hand, p, land.card.name})
        else
          {:choice, {:explore, p, top.id}, counter.(s)}
        end
    end
  end

  # 701.27a: proliferate, choosing permanents and players that have counters.
  # 614.1a: "If you would proliferate, proliferate twice instead": one after the other.
  defp apply_effect(s, {:proliferate}, _spell, {:player, p}) do
    case Doppelgang.Events.replace(s, :proliferate, p, 1) do
      1 -> apply_effect(s, {:proliferate_once}, nil, {:player, p})
      n -> {:then, List.duplicate({:proliferate_once}, n), s}
    end
  end

  defp apply_effect(s, {:proliferate_once}, _spell, {:player, p}) do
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

  # Of one of the targets, "that creature", if it's still there.
  defp apply_effect(s, {:reflexive_of, i, trigger}, spell, nil) do
    case Enum.at(spell.targets, i) do
      {:permanent, id} ->
        apply_effect(s, {:reflexive, Map.put(trigger, :subject, id)}, spell, nil)

      _ ->
        s
    end
  end

  # One whose X is an amount triggers only if that isn't none.
  defp apply_effect(s, {:reflexive, %{x: x} = trigger}, spell, nil) do
    if x > 0,
      do: apply_effect(s, {:reflexive, Map.delete(trigger, :x)}, %{spell | x: x}, nil),
      else: s
  end

  defp apply_effect(s, {:reflexive, trigger}, spell, nil) do
    source = if spell.ability, do: spell.ability.source, else: spell.id
    subject = spell.ability && Map.get(spell.ability, :subject)
    trigger = if subject, do: Map.put(trigger, :subject, subject), else: trigger
    # Its X is the one that triggered it: "that many" counters, "up to that many" targets.
    x = spell.x || 0

    trigger = %{
      trigger
      | targets:
          Enum.flat_map(trigger.targets, fn
            {:x_times, r} -> List.duplicate(r, x)
            # "Target ... card with mana value X": the X just paid (107.3).
            r -> [Target.with_x(r, x)]
          end),
        effects: with_x(trigger.effects, x)
    }

    # "Choose up to that many": known now.
    trigger =
      case trigger do
        %{choose: {least, {:amount, :x}}} -> %{trigger | choose: {least, x}}
        _ -> trigger
      end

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

  # "That creature's controller sacrifices it."
  defp apply_effect(s, {:sacrifice_by_controller, _}, _spell, {:permanent, id}) do
    o = State.permanent(s, id)
    State.sacrifice(s, o.controller, o)
  end

  # From now on it's an Aura that enchants only a creature it puts onto the battlefield. (Its
  # own card again anywhere else, as a copy is.)
  defp apply_effect(s, {:enchant_put, _}, _spell, {:permanent, id}) do
    State.update_permanent(s, id, fn %{card: card} = o ->
      enchant = {:creature, [:put_by_source]}
      subtypes = Enum.uniq(card.subtypes ++ [:aura])
      original = card.original || card
      %{o | card: %{card | enchant: enchant, subtypes: subtypes, original: original}}
    end)
  end

  # 603.7: a delayed triggered ability, "sacrifice it at end of combat" (decayed).
  # 707.2, 611.2: it becomes a copy of an object (as it last existed, if it's gone), for as
  # long as the effect lasts (`Object.copy_until`).
  defp apply_effect(s, {:become_copy, what, except, until, _}, spell, {:permanent, id}) do
    # 611.2b: for as long as a source that's gone already remains: not at all.
    gone? =
      (until == :source_leaves and State.permanent(s, spell.ability.source) == nil) or
        (until == :while_attached and
           not match?(%{attached_to: ^id}, State.permanent(s, spell.ability.source)))

    case if(gone?, do: nil, else: copied(s, spell, what)) do
      nil ->
        s

      card ->
        until =
          case until do
            :your_next_turn -> {:next_turn, spell.controller}
            :source_leaves -> {:leaves, spell.ability.source}
            :while_attached -> {:while_attached, spell.ability.source}
            until -> until
          end

        State.update_permanent(s, id, fn o ->
          except = Copy.exceptions(except, o, resolving_ability(s, o, spell))

          # An effect with no end replaces whatever it was a copy of till now.
          before =
            cond do
              until == nil -> nil
              o.copy_until != nil -> o.copied_over
              true -> o.card
            end

          %{
            o
            | card: Copy.become(o, card, except),
              copy_until: until,
              copied_over: before,
              became: true
          }
        end)
    end
  end

  # "Each player other than its controller creates ...", in turn order.
  defp apply_effect(s, {:as_others_than_controller_of, i, effect}, spell, nil) do
    controller = with({_, id} <- Enum.at(spell.targets, i), do: controller_of(s, id))
    {before, from_active} = Enum.split_while(s.order, &(&1 != s.active))
    players = Enum.reject(from_active ++ before, &(&1 == controller))
    {:then, for(p <- players, do: {:as_player, p, effect})}
  end

  defp apply_effect(s, {:sacrifice_at, at, _what}, _spell, {:permanent, id}),
    do: State.update_permanent(s, id, &%{&1 | sacrifice_at: at})

  # "You may cast target Zombie creature card from your graveyard this turn": that card, once.
  # With `{:then_exile, ...}`, the spell is exiled if it would be put into a graveyard.
  defp apply_effect(s, {:may_cast_from_graveyard_card, i}, spell, target),
    do: apply_effect(s, {:may_cast_from_graveyard_card, i, :mana_cost}, spell, target)

  defp apply_effect(s, {:may_cast_from_graveyard_card, _, pay}, spell, {:card, id}) do
    effect = %{graveyard_cast: {:card, id}, player: spell.controller, pay: pay}
    State.add_effect(s, nil, effect)
  end

  # 608.2n: the spell that triggered the ability is exiled as it resolves, with a counter on it.
  defp apply_effect(s, {:then_exile_subject, kind}, spell, nil),
    do:
      State.update_spell(
        s,
        spell.ability.subject,
        &%{&1 | then_exile: if(kind == :plotted, do: :plotted, else: {:counter, kind})}
      )

  # "Each player sacrifices all other creatures they control that don't share a creature type with
  # the chosen creature they control."
  defp apply_effect(s, {:sacrifice_unlike, _}, _spell, {:permanent, id}) do
    chosen = State.permanent(s, id)
    creature_types = &Enum.filter(&1, fn t -> Doppelgang.Oracle.Words.creature_type?(t) end)
    types = creature_types.(Characteristics.subtypes(s, chosen))

    for o <- State.creatures(s, chosen.controller),
        o.id != id,
        not Enum.any?(Characteristics.subtypes(s, o), &(&1 in types)),
        reduce: s,
        do: (s -> State.sacrifice(s, chosen.controller, o))
  end

  # The same thing, so many times.
  # 101.4: each in turn order does it, as "you" of it.
  defp apply_effect(s, {:each_as, who, effects}, spell, nil) do
    players = if who == :each_player, do: apnap(s), else: apnap(s) -- [spell.controller]
    {:then, for(p <- players, effect <- effects, do: as_player(p, effect))}
  end

  defp apply_effect(s, {:repeated, n, effect}, spell, nil),
    do: {:then, List.duplicate(effect, max(amounts(s, spell, n), 0))}

  # "Those spells gain wither": the spell that triggered the ability and the copies of it.
  defp apply_effect(s, {:spells_gain, keywords}, spell, nil) do
    subject = spell.ability.subject
    copies = for {:copy, _, _, id} <- this_way(s, spell), do: id

    for id <- [subject | copies], Enum.any?(s.stack, &(&1.id == id)), reduce: s do
      s -> State.add_effect(s, id, %{keywords: keywords})
    end
  end

  # Only those of a kind that this exiled ("otherwise, put it into your hand").
  defp apply_effect(s, {:exiled_to_hand, kind}, spell, {:player, _p}) do
    for {:exiled_card, owner, id} <- exiled_cards(s, spell, {:this_way, kind}), reduce: s do
      s -> s |> State.move(owner, :exile, id, :hand) |> elem(1)
    end
  end

  # 701.6: every spell and ability an opponent controls, but those that can't be countered.
  defp apply_effect(s, {:counter_all, _}, spell, nil) do
    for o <- s.stack, o.controller != spell.controller, reduce: s do
      s -> counter(s, spell, o.id)
    end
  end

  # "Puts each Goblin card milled this way into their hand": those still in the graveyard.
  defp apply_effect(s, {:milled_to_hand, filters, _}, spell, {:player, p}) do
    milled = for {:milled, ^p, ids} <- this_way(s, spell), id <- ids, do: id

    for o <- State.player(s, p).graveyard,
        o.id in milled,
        Enum.all?(filters, &Target.card_holds?(o.card, &1)),
        reduce: s,
        do: (s -> s |> State.move(p, :graveyard, o.id, :hand) |> elem(1))
  end

  # 702.72c: "when a [object] is championed with this creature".
  defp apply_effect(s, {:championed}, spell, {:player, _p}),
    do: State.event(s, {:championed, spell.ability.source})

  # The cards its source exiled (607.2a) and the card this spell just exiled go to their
  # owners' hands, those still in exile (not cast).
  defp apply_effect(s, {:exiled_to_hand}, spell, {:player, _p}) do
    source = spell.ability && spell.ability.source

    linked =
      case s.exiled_by do
        %{^source => %{cards: cards}} when source != nil -> cards
        _ -> []
      end

    s =
      if source != nil and Map.has_key?(s.exiled_by, source),
        do: %{s | exiled_by: Map.delete(s.exiled_by, source)},
        else: s

    (linked ++ exiled_since(s, spell))
    |> Enum.uniq()
    |> Enum.reduce(s, fn {owner, id}, s ->
      if Enum.any?(State.player(s, owner).exile, &(&1.id == id)),
        do: s |> State.move(owner, :exile, id, :hand) |> elem(1),
        else: s
    end)
  end

  # 601.3e, 305.2: any card in their graveyard may be played or cast, as often as they like,
  # this turn (`%{graveyard_cast: :any}`, see `Doppelgang.Casting` and `Doppelgang.Rules`).
  # The cards just milled, this turn: a land too.
  defp apply_effect(s, {:may_play_milled}, spell, {:player, p}) do
    for %{id: id} <- milled_since(s, spell), reduce: s do
      s ->
        effect = %{graveyard_cast: {:card, id}, player: p, pay: :mana_cost, land: true}
        State.add_effect(s, nil, effect)
    end
  end

  defp apply_effect(s, {:may_play_from_graveyard}, _spell, {:player, p}),
    do: State.add_effect(s, nil, %{graveyard_cast: :any, player: p})

  # Spells, not lands.
  defp apply_effect(s, {:may_play_from_graveyard, :spells}, _spell, {:player, p}),
    do: State.add_effect(s, nil, %{graveyard_cast: :any_spell, player: p})

  # 614.1a: until end of turn, a card that would be put into their graveyard is exiled
  # instead (`State.move/7`).
  # 614.1a: "If a creature would die this turn, exile it instead": any creature, one that
  # enters later too (`State.leave_battlefield/4`).
  defp apply_effect(s, {:exile_dying}, _spell, {:player, _}),
    do: State.add_effect(s, nil, %{exile_dying: true})

  defp apply_effect(s, {:exile_instead_of_graveyard}, _spell, {:player, p}),
    do: State.add_effect(s, nil, %{exile_instead_of_graveyard: p})

  # 702.34a: it may be cast from the graveyard for its flashback cost this turn.
  defp apply_effect(s, {:grant_flashback, _}, _spell, {:card, id}),
    do: State.add_effect(s, nil, %{flashback_granted: id})

  # For another cost than its mana cost: the card has that flashback cost until end of turn
  # (`Doppelgang.Turn.finish_cleanup/1`).
  defp apply_effect(s, {:grant_flashback, cost, _}, _spell, {:card, id}) do
    s
    |> State.update_card(id, &%{&1 | card: %{&1.card | flashback: [{:mana, cost}]}})
    |> State.add_effect(nil, %{flashback_given: id})
  end

  # The top card of the library (looked at, or revealed) goes somewhere else.
  defp apply_effect(s, {:top_to, where}, _spell, {:player, p}) do
    case {State.player(s, p).library, where} do
      {[], _} ->
        s

      {[top | rest], :bottom} ->
        State.update_player(s, p, &%{&1 | library: rest ++ [top], known_top: 0})

      {[top | _], :hand} ->
        {card, s} = State.move(s, p, :library, top.id, :hand)
        State.event(s, {:to_hand, p, card.card.name})

      {[top | _], :graveyard} ->
        s |> State.move(p, :library, top.id, :graveyard) |> elem(1)
    end
  end

  # 701.21, 101.4: each player's other creatures are sacrificed, all at once, and then the creature
  # cards that were in the graveyards before come onto the battlefield, all at once.
  defp apply_effect(s, {:exchange_graveyards, type}, spell, nil) do
    source = spell.ability && spell.ability.source

    waiting =
      for p <- s.order, o <- State.player(s, p).graveyard, type in o.card.types, do: {p, o.id}

    s =
      for p <- s.order, o <- State.creatures(s, p), o.id != source, reduce: s do
        s -> State.sacrifice(s, o.controller, o)
      end

    for {p, id} <- waiting,
        Enum.any?(State.player(s, p).graveyard, &(&1.id == id)),
        reduce: s do
      s -> return_to_battlefield(s, p, id, [])
    end
  end

  # 701.57: the last card discovered, exiled as it was found: "... less than 10, create a number of
  # tapped Treasure tokens equal to the difference."
  defp apply_effect(s, {:treasures_for_discovered, n}, spell, player) do
    case Enum.find(this_way(s, spell), &match?({:discovered, _, _, _}, &1)) do
      {:discovered, _, _, value} when value < n ->
        apply_effect(s, {:create_tapped_tokens, n - value, "Treasure"}, spell, player)

      _ ->
        s
    end
  end

  # A card that fits, shown: the first there is.
  defp apply_effect(s, {:reveal_from_hand, filters}, _spell, {:player, p}) do
    case Enum.find(State.hand(s, p), &fits_card?(&1, filters)) do
      nil -> s
      o -> State.event(s, {:reveal, p, [o.card.name]})
    end
  end

  # By the owner of a target, as it last existed.
  defp apply_effect(s, {:as_owner_of, i, effect}, spell, nil) do
    with {:permanent, id} <- Enum.at(spell.targets, i),
         %{owner: owner} <- State.permanent(s, id) || get_in(s.last_known, [id, :object]) do
      # (The ability is theirs from here on: what's cast is cast by them.)
      spell = %{spell | controller: owner}
      s = State.update_spell(s, spell.id, &%{&1 | controller: owner})
      apply_effect(s, effect, spell, {:player, owner})
    else
      _ -> s
    end
  end

  # Chosen, for what follows to leave out ("destroy all creatures except creatures chosen this way").
  defp apply_effect(s, {:kept, _}, _spell, {:permanent, id}), do: State.event(s, {:kept, id})

  # 508.1: whoever is attacking: with two players, the other one.
  defp apply_effect(s, {:attacker_takes, _}, spell, {:permanent, id}) do
    p = Enum.find(s.order, &(&1 != spell.controller))
    gain_control(s, %{spell | controller: p}, id, %{until: :indefinite})
  end

  defp apply_effect(s, {:become_source_copy_of, _}, spell, {:permanent, id}) do
    source = spell.ability.source

    if State.permanent(s, source),
      do:
        apply_effect(
          s,
          {:become_copy, {:object, id}, [], :end_of_turn, :source},
          spell,
          {:permanent, source}
        ),
      else: s
  end

  defp apply_effect(s, {:exile_dying, :opponents}, _spell, {:player, p}),
    do: State.add_effect(s, nil, %{exile_dying: {:opponents_of, p}})

  # 702.88a: the spell the ability is about, if it's still on the stack.
  defp apply_effect(s, {:gives_rebound}, spell, nil) do
    State.update_spell(s, spell.ability.subject, &%{&1 | card: %{&1.card | rebound: true}})
  end

  # 607.2a: one of the cards the source exiled, at random.
  defp apply_effect(s, {:put_random_exiled, to}, spell, {:player, p}) do
    case Target.exiled_with(s, spell.ability && spell.ability.source) do
      [] ->
        s

      cards ->
        {i, rng} = :rand.uniform_s(length(cards), s.rng)
        %{id: id, owner: owner} = Enum.at(cards, i - 1)
        how = entering(spell, %{tapped: to == :battlefield_tapped}) ++ [controller: p]
        {_, s} = State.put_onto_battlefield(%{s | rng: rng}, owner, :exile, id, how)
        s
    end
  end

  # "Until your next turn, players may play cards they exiled this way, and they can't play cards
  # from their hand." (101.2.)
  defp apply_effect(s, {:play_exiled_not_hand}, spell, nil) do
    until = {:next_turn, spell.controller}

    s =
      for {:exiled_card, owner, id} <- exiled_cards(s, spell, :this_way), reduce: s do
        s -> State.may_play(s, owner, id, until, :play)
      end

    for p <- s.order, reduce: s do
      s -> State.add_effect(s, nil, %{plays_no_hand: true, player: p, until: until})
    end
  end

  # 614.1a: of what its controller's sources deal this turn (`Doppelgang.Events`).
  defp apply_effect(s, {:noncombat_damage_plus, n}, _spell, {:player, p}),
    do: State.add_effect(s, nil, %{noncombat_damage: {:plus, n}, player: p})

  # 603.2c, 707.2: a copy of each permanent the ability is about, as it last existed.
  defp apply_effect(s, {:copy_each_subject, to}, spell, player) do
    for id <- Map.get(spell.ability, :subjects, []), reduce: s do
      s -> apply_effect(s, {:create_copies, 1, {:object, id}, [], to}, spell, player)
    end
  end

  # 702.180a: or for its harmonize cost.
  defp apply_effect(s, {:grant_harmonize, _}, _spell, {:card, id}),
    do: State.add_effect(s, nil, %{harmonize_granted: id})

  # "You may cast a creature spell from your graveyard this turn" (601.3e): one spell, this
  # turn (the effect ends at cleanup with the others, 514.2).
  defp apply_effect(s, {:may_cast_from_graveyard, type}, spell, target),
    do: apply_effect(s, {:may_cast_from_graveyard, type, :mana_cost}, spell, target)

  defp apply_effect(s, {:may_cast_from_graveyard, type, pay}, _spell, {:player, p}),
    do: State.add_effect(s, nil, %{graveyard_cast: type, player: p, pay: pay})

  # 607.2a: the cards exiled are linked to the permanent whose ability exiled them.
  defp apply_effect(s, {:exile_top, n, who, :linked}, spell, {:player, p}) do
    before = Enum.map(State.player(s, p).exile, & &1.id)
    s = apply_effect(s, {:exile_top, n, who}, spell, {:player, p})

    for o <- State.player(s, p).exile, o.id not in before, reduce: s do
      s -> State.link_exile(s, spell.ability.source, p, o.id, false)
    end
  end

  # 701.23: the library and graveyard searched for `n` cards (any, so they're found if there are
  # that many); the rest is exiled, and the cards found are what's left of the library.
  defp apply_effect(s, {:search_keep, n}, _spell, {:player, p}) do
    s = State.event(s, {:searches, p})
    player = State.player(s, p)
    ids = Enum.map(player.library ++ player.graveyard, & &1.id)

    if length(ids) <= n,
      do: keep_only(s, p, ids),
      else: {:choice, {:search_keep, p, n, []}, s}
  end

  # The cards revealed, taken one at a time by who each step says, to where it says.
  defp apply_effect(s, {:picks, steps}, _spell, {:player, p}),
    do: picks(s, p, Enum.map(them(s, p), & &1.id), steps)

  # An opponent chooses one of the cards revealed, for their hand; the others are exiled with a
  # counter on them.
  defp apply_effect(s, {:opponent_picks, kind}, _spell, {:player, p}) do
    case them(s, p) do
      [] -> s
      [one] -> picked(s, p, one.id, [], kind)
      cards -> {:choice, {:opponent_picks, who_else(s, p), p, Enum.map(cards, & &1.id), kind}}
    end
  end

  # 728.1: rad counters; as their first main phase begins, a player with some mills that many
  # cards, and for each nonland card milled this way loses 1 life and a rad counter.
  defp apply_effect(s, {:get_rad, n, _}, _spell, {:player, p}),
    do: State.update_player(s, p, &%{&1 | rad: &1.rad + max(n, 0)})

  defp apply_effect(s, {:rad}, spell, {:player, p} = target) do
    s = State.mill(s, p, State.player(s, p).rad)
    [{:milled, _, ids} | _] = Enum.filter(s.events, &match?({:milled, ^p, _}, &1))

    lost =
      Enum.count(State.player(s, p).graveyard, &(&1.id in ids and :land not in &1.card.types))

    s = State.update_player(s, p, &%{&1 | rad: max(&1.rad - lost, 0)})
    if lost == 0, do: s, else: apply_effect(s, {:lose_life, lost, :you}, spell, target)
  end

  # 122.1f: a player gets poison counters.
  defp apply_effect(s, {:get_poison, n, _}, spell, {:player, p}),
    do: State.poison(s, p, n, spell.controller)

  # A card at random from a hand or graveyard.
  defp apply_effect(s, {:exile_random, zone, _}, _spell, {:player, p}) do
    {ids, rng} = shuffled(for(o <- Map.fetch!(State.player(s, p), zone), do: o.id), s.rng)

    case ids do
      [] ->
        s

      [id | _] ->
        {exiled, s} = State.move(%{s | rng: rng}, p, zone, id, :exile)
        kind = if zone == :hand, do: :exile_from_hand, else: :exile_from_graveyard

        s
        |> State.event({kind, p, exiled.card.name})
        |> State.event({:exiled_card, p, exiled.id})
    end
  end

  # One card after another until one is of the kind; all of them if none is.
  # Until the cards exiled have total mana value `n` or greater.
  defp apply_effect(s, {:exile_top_until, {:total_mana_value, n}, who}, spell, {:player, p}) do
    {count, _} =
      Enum.reduce_while(State.player(s, p).library, {0, 0}, fn o, {count, total} ->
        total = total + Card.mana_value(o.card)
        if total >= n, do: {:halt, {count + 1, total}}, else: {:cont, {count + 1, total}}
      end)

    apply_effect(s, {:exile_top, count, who}, spell, {:player, p})
  end

  defp apply_effect(s, {:exile_top_until, kind, who}, spell, {:player, p}) do
    library = State.player(s, p).library
    misses = Enum.take_while(library, &(not card_kind?(&1.card, kind)))
    n = length(misses) + 1

    # 607.2a: linked to the permanent whose ability exiled them.
    if spell.ability && spell.ability.source,
      do: apply_effect(s, {:exile_top, n, who, :linked}, spell, {:player, p}),
      else: apply_effect(s, {:exile_top, n, who}, spell, {:player, p})
  end

  # 608.2g: casting spells from among cards this spell or ability exiled, one at a time, for as
  # long as there's one they could cast, up to `n`.
  defp apply_effect(_s, {:cast_among, _which, 0, _pay}, _spell, {:player, _p}), do: {:then, []}

  # "With mana value less than or equal to that damage": the amount as it is now.
  defp apply_effect(
         s,
         {:cast_among, which, n, {:max_mana_value, {:amount, most}, pay}},
         spell,
         to
       ),
       do:
         apply_effect(
           s,
           {:cast_among, which, n, {:max_mana_value, amount(s, spell, most), pay}},
           spell,
           to
         )

  defp apply_effect(s, {:cast_among, which, n, pay}, spell, {:player, p}) do
    case castable_among(s, spell, p, which, pay) do
      [] -> s
      _ -> {:choice, {:cast_among, p, which, n, pay}}
    end
  end

  # The card the source exiled, played as this resolves: cast (601.3e), or put onto the
  # battlefield as a land play if it's a land and they have one (305.2).
  defp apply_effect(s, {:play_exiled, pay}, spell, {:player, p}) do
    case playable_exiled(s, spell, p, pay) do
      nil ->
        s

      {:cast, id} ->
        {:then, [{:cast_card, {:card, id}, pay}]}

      {:land, owner, id} ->
        {o, s} = State.move(s, owner, :exile, id, :battlefield)

        s
        |> State.update_permanent(
          o.id,
          &%{&1 | controller: p, counters: State.entering_counters(s, %{o | controller: p})}
        )
        |> State.update_player(p, &%{&1 | lands_played: &1.lands_played + 1})
        |> State.event({:play_land, p, o.card.name, o.id})
    end
  end

  # 305.2: for the rest of the turn.
  defp apply_effect(s, {:extra_land_plays, n, _}, _spell, {:player, p}),
    do: State.add_effect(s, nil, %{extra_land_plays: n, player: p})

  # "Exile the top two cards of your library": face up, so everyone sees them.
  defp apply_effect(s, {:exile_top, n, _who}, _spell, {:player, p}) do
    s
    |> State.player(p)
    |> Map.fetch!(:library)
    |> Enum.take(n)
    |> Enum.reduce(s, fn card, s ->
      {exiled, s} = State.move(s, p, :library, card.id, :exile)

      s
      |> State.event({:exile_top, p, exiled.card.name})
      |> State.event({:exiled_card, p, exiled.id})
    end)
  end

  # "Exile a permanent card from your graveyard at random", "return a creature card at
  # random from your graveyard to your hand": one of the cards that fit, at random.
  defp apply_effect(s, {:at_random, requirement, actions}, spell, {:player, p}) do
    case Target.candidates(s, requirement, p, nil) do
      [] ->
        s

      cards ->
        {k, rng} = :rand.uniform_s(length(cards), s.rng)
        card = Enum.at(cards, k - 1)
        Enum.reduce(actions, %{s | rng: rng}, &apply_effect(&2, &1, spell, card))
    end
  end

  # Only the card chosen as it resolves: the player picks one of the cards just exiled.
  defp apply_effect(
         s,
         {:may_play_exiled, n, until, {:chosen, what}, pay, who},
         spell,
         {:player, p}
       ) do
    ids =
      case n do
        # Any card in exile that fits.
        {:in_exile, filters} ->
          for q <- s.order,
              {:owner, :opponent} not in filters or q != p,
              {:owner, :you} not in filters or q == p,
              o <- State.player(s, q).exile,
              Enum.all?(filters, fn
                {:counter, kind} -> Map.get(o.counters, kind, 0) > 0
                _ -> true
              end),
              do: {q, o.id}

        n ->
          for {:exiled_card, owner, id} <- exiled_cards(s, spell, n),
              Enum.any?(State.player(s, owner).exile, &(&1.id == id)),
              do: {owner, id}
      end

    case ids do
      [] -> s
      [one] -> choose_exiled(s, spell, p, one, {until, what, pay, who})
      _ -> {:choice, {:choose_exiled, p, ids, {until, what, pay, who}}}
    end
  end

  # 601.3e, 305.2: "You may play that card this turn", "until the end of your next turn",
  # "until your next end step", "for as long as it remains exiled": the last `n` cards
  # exiled (`{:exiled_card, owner, id}`), if they're still in exile, by the controller of
  # the effect (whoever owns them, 108.3); with `:any_type`, spending mana of any type
  # (609.4b).
  # A Saga's "during any turn you put a lore counter on ~" (`:lore_turns`): this turn and
  # each later one it gets a lore counter.
  # "Its owner may cast it" (`who` `:owner`): the permission is the card's owner's.
  # "By waterbending {X} rather than paying its mana cost, where X is its mana value" (701.67): that cost
  # instead, with what waterbending taps to pay it.
  defp apply_effect(s, {:may_play_exiled, n, said, what, :waterbend, who}, spell, {:player, p}) do
    for {:exiled_card, _, id} = one <- exiled_cards(s, spell, n), reduce: s do
      s ->
        s =
          State.update_card(s, id, fn %{card: card} = o ->
            %{o | card: %{card | waterbend: %{keep: 0}, original: card.original || card}}
          end)

        %{card: card} = Enum.find(State.player(s, elem(one, 1)).exile, &(&1.id == id))
        pay = {:instead, [Card.mana_value(card)]}
        may_play(s, spell, p, [one], {said, what, pay, who})
    end
  end

  defp apply_effect(s, {:may_play_exiled, n, said, what, pay, who}, spell, {:player, p}),
    do: may_play(s, spell, p, exiled_cards(s, spell, n), {said, what, pay, who})

  # "Search that player's graveyard, hand, and library for any number of cards with the same name
  # as that card and exile them": found one after another until the effect's controller stops,
  # who sees the whole hand; then the library is shuffled.
  defp apply_effect(s, {:exile_namesakes, which, zones}, spell, nil) do
    named =
      if which == :exiled_this_way do
        with [o | _] <- cards_exiled_this_way(s, spell, :any), do: {o.owner, o.card.name}
      else
        with {kind, id} when kind in [:card, :permanent, :spell] <- Enum.at(spell.targets, which),
             do: namesake_of(s, id)
      end

    with {q, name} when is_binary(name) <- named do
      if :hand in zones and State.hand(s, q) != [] do
        names = s |> State.hand(q) |> Enum.map(& &1.card.name) |> Enum.sort()
        search_namesakes(State.event(s, {:reveal, q, names}), spell.controller, q, name, zones)
      else
        search_namesakes(s, spell.controller, q, name, zones)
      end
    else
      _ -> s
    end
  end

  # "Search target opponent's graveyard, hand, and library for up to four cards with that name and
  # exile them."
  defp apply_effect(s, {:exile_named, name, _}, spell, {:player, q}) do
    names = s |> State.hand(q) |> Enum.map(& &1.card.name) |> Enum.sort()
    s = if names == [], do: s, else: State.event(s, {:reveal, q, names})
    search_namesakes(s, spell.controller, q, name, [:graveyard, :hand, :library])
  end

  # 702.170d: "it becomes plotted": the card just exiled, if it's still in exile, may be
  # cast by its owner as a sorcery on a later turn without paying its mana cost.
  defp apply_effect(s, {:becomes_plotted}, _spell, {:player, _p}) do
    case Enum.find(s.events, &match?({:exiled_card, _, _}, &1)) do
      {:exiled_card, owner, id} ->
        if Enum.any?(State.player(s, owner).exile, &(&1.id == id)),
          do:
            s
            |> State.may_cast(owner, id, {:plotted, s.turn})
            |> State.event({:plotted, owner, id}),
          else: s

      nil ->
        s
    end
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
  # 702.145b: one with daybound or nightbound doesn't.
  # (Of a card with another face; one without can't transform, 701.28d.)
  defp apply_effect(s, {:transform, _}, spell, {:permanent, id}) do
    if State.permanent(s, id).card.back,
      do: apply_effect(s, {:transform}, spell, {:permanent, id}),
      else: s
  end

  # "Remove a counter from a creature you control". (Which kind comes off one with several isn't
  # asked: its most numerous.)
  defp apply_effect(s, {:remove_one_counter, _}, _spell, {:permanent, id}) do
    case Enum.max_by(State.permanent(s, id).counters, &elem(&1, 1), fn -> nil end) do
      {kind, n} when n > 0 -> Doppelgang.Activation.remove_counters(s, id, kind, 1)
      _ -> s
    end
  end

  defp apply_effect(s, {:transform}, spell, {:permanent, id}) do
    since = spell.ability && Map.get(spell.ability, :since)

    if Doppelgang.DayNight.bound?(State.permanent(s, id).card) or
         (since && Enum.member?(Enum.take(s.events, s.event_count - since), {:transform, id})) do
      s
    else
      s =
        s
        |> State.update_permanent(id, &%{&1 | card: Card.other_face(&1.card)})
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

  # 701.42a: "exile them, then meld them into Brisela, Voice of Nightmares", "them" being the
  # permanents the ability's intervening "if" clause names. 701.42c: only two cards, one of
  # them the melded face's front, meld; anything else stays in exile.
  defp apply_effect(s, {:meld, name}, spell, nil) do
    p = spell.controller
    {:own_and_control, requirements} = spell.ability.condition
    source = State.permanent(s, spell.ability.source)

    case Condition.owned_and_controlled(s, requirements, p, source) do
      nil ->
        s

      them ->
        {exiled, s} = Enum.map_reduce(them, s, &State.leave_battlefield(&2, &1, :exile))
        face = Card.get(name)
        {fronts, others} = Enum.split_with(exiled, &(&1.card.name == face.whole))

        exiled? = fn o -> Enum.any?(State.player(s, o.owner).exile, &(&1.id == o.id)) end

        if length(exiled) == 2 and length(fronts) == 1 and
             Enum.all?(exiled, &(exiled?.(&1) and not &1.token)) do
          ids = Enum.map(fronts ++ others, & &1.id)

          case State.meld(s, hd(exiled).owner, ids, face, p) do
            {nil, s} -> s
            {o, s} -> State.event(s, {:put_onto_battlefield, p, name, o.id})
          end
        else
          s
        end
    end
  end

  # 702.167a: craft, returning the card exiled as a cost (the ability's source now) to the
  # battlefield transformed under its owner's control.
  defp apply_effect(s, {:return_transformed}, spell, nil) do
    id = spell.ability.source
    exiled = Enum.flat_map(s.order, &State.player(s, &1).exile)

    case Enum.find(exiled, &(&1.id == id)) do
      nil ->
        s

      # 702.167c: the cards used to craft it are linked to it.
      card ->
        next = s.next_id
        s = enter_transformed(s, card, card.owner)
        cards = Map.get(spell.ability, :exiled_as_cost, [])
        new = Enum.find(s.battlefield, &(&1.id >= next and &1.owner == card.owner))

        if new == nil or cards == [],
          do: s,
          else: %{s | exiled_by: Map.put(s.exiled_by, new.id, %{cards: cards, until: false})}
    end
  end

  # Dinrova Horror: the permanent's owner (to whose hand it went) discards.
  defp apply_effect(s, {:return_then_discard, i}, spell, {:permanent, id}) do
    owner = State.permanent(s, id).owner
    s = apply_effect(s, {:return_to_hand, i}, spell, {:permanent, id})

    if State.hand(s, owner) == [] or shielded?(s, spell, owner, :cant_discard_by_opponents),
      do: s,
      else: {:choice, {:discard, owner, {1, 1}, :any, 0}, s}
  end

  # Retrofitted Transmogrant: the card itself, from its owner's graveyard (if it's still
  # there), with counters (614.1c).
  defp apply_effect(s, {:return_source_to_battlefield, tapped, counters}, spell, nil) do
    p = spell.controller
    id = spell.ability.source

    if Enum.any?(State.player(s, p).graveyard, &(&1.id == id)) do
      return_to_battlefield(s, p, id, tapped: tapped, counters: counters)
    else
      s
    end
  end

  # 508.4: tapped and attacking.
  defp apply_effect(s, {:return_source_to_battlefield, tapped, counters, :attacking}, spell, nil) do
    p = spell.controller
    id = spell.ability.source

    if Enum.any?(State.player(s, p).graveyard, &(&1.id == id)) do
      {o, s} = returned_to_battlefield(s, p, id, tapped: tapped, counters: counters)
      if o == nil, do: s, else: attack_with(s, p, [o.id])
    else
      s
    end
  end

  # 712.14a: "... to the battlefield transformed": with its back face up, if it has one
  # (712.14b: a card that isn't double-faced stays where it is).
  defp apply_effect(
         s,
         {:return_source_to_battlefield, tapped, counters, :transformed},
         spell,
         nil
       ) do
    p = spell.controller
    id = spell.ability.source

    case Enum.find(State.player(s, p).graveyard, &(&1.id == id)) do
      %{card: %{back: back} = card} when back != nil ->
        return_to_battlefield(s, p, id,
          tapped: tapped,
          counters: counters,
          face: Card.other_face(card),
          with: &%{&1 | prepared: false}
        )

      _ ->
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

  # 406.2: a player's graveyard exiled, card by card, each a new object in exile (400.7:
  # without a permission to cast it from the graveyard).
  defp apply_effect(s, {:exile_graveyard, _}, _spell, {:player, p}) do
    graveyard = State.player(s, p).graveyard

    graveyard
    |> Enum.reverse()
    |> Enum.reduce(s, fn o, s ->
      {card, s} = State.move(s, p, :graveyard, o.id, :exile)
      State.event(s, {:exiled_card, p, card.id})
    end)
    |> State.event({:exile_graveyard, p, length(graveyard)})
  end

  # 701.38a: voting, starting with the controller (two players: they, then their
  # opponent).
  defp apply_effect(s, {:vote_return, types}, _spell, {:player, p}) do
    case for(o <- State.player(s, p).graveyard, Enum.any?(types, &(&1 in o.card.types)), do: o.id) do
      [] ->
        s

      ids ->
        {:choice,
         {:vote, [p | Enum.reject(s.order, &(&1 == p))], ids, %{}, {:return_to_hand, :each}}}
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

  # 701.54a-c: the Ring tempts a player: their emblem (made the first time) gains its next
  # ability, and they choose a creature they control, if any, as their Ring-bearer.
  defp apply_effect(s, {:tempt}, _spell, {:player, p}) do
    level = State.player(s, p).ring
    s = State.update_player(s, p, &%{&1 | ring: min(level + 1, 4)})

    s =
      case Enum.at(Card.ring(), level - 1) do
        trigger when level in 1..3 ->
          delayed(s, [Map.put(trigger, :until, :game)], p, nil, %Card{name: "The Ring"})

        _ ->
          s
      end

    s = State.event(s, {:tempted, p})

    if Enum.any?(s.battlefield, &(&1.controller == p and Characteristics.creature?(s, &1))),
      do: {:choice, {:ring_bearer, p}, s},
      else: s
  end

  defp apply_effect(s, {:choose_kind, :creature_type, then}, _spell, {:player, p}) do
    if Doppelgang.Rules.creature_types(s, p) == [],
      do: s,
      else: {:choice, {:choose_kind, p, :creature_type, then}}
  end

  defp apply_effect(s, {:choose_kind, {:card_names, :any} = kinds, then}, _spell, {:player, p}) do
    if Enum.all?(nameable(s, p), &(:basic in &1.card.supertypes)),
      do: s,
      else: {:choice, {:choose_kind, p, kinds, then}}
  end

  defp apply_effect(s, {:choose_kind, {:card_names, :land} = kinds, then}, _spell, {:player, p}) do
    if card_names(s, p, :land) == [],
      do: s,
      else: {:choice, {:choose_kind, p, kinds, then}}
  end

  defp apply_effect(
         s,
         {:choose_kind, {:card_names, :nonland} = kinds, {:exile_named, _, _} = then},
         _spell,
         {:player, p}
       ) do
    if card_names(s, p, :nonland) == [],
      do: s,
      else: {:choice, {:choose_kind, p, kinds, then}}
  end

  defp apply_effect(s, {:choose_kind, {:card_names, _} = kinds, then}, spell, {:player, p}) do
    if Enum.all?(State.player(s, p).library, &Card.land?(&1.card)),
      do: apply_effect(s, put_elem(then, 2, ""), spell, {:player, p}),
      else: {:choice, {:choose_kind, p, kinds, then}}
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
      |> State.event({:reveal, p, moved.card.name, to})
    end)
  end

  # Revealed until one of the kind: it goes into the hand, the rest to the bottom in a
  # random order. With none, every card is revealed and they all go to the bottom.
  defp apply_effect(s, {:reveal_until, kind}, spell, player),
    do: apply_effect(s, {:reveal_until, kind, {:hand, :bottom_random}, :you}, spell, player)

  # "You may cast that card without paying its mana cost. Put all revealed cards not cast this
  # way on the bottom": cast as this resolves (608.2g), or it goes with the rest.
  defp apply_effect(
         s,
         {:reveal_until, kind, {:cast_free, :bottom_random}, _who},
         _spell,
         {:player, p}
       ) do
    {misses, found} =
      Enum.split_while(State.player(s, p).library, &(not card_kind?(&1.card, kind)))

    found = for o <- Enum.take(found, 1), do: o.id
    revealed = for(o <- misses, do: o.id) ++ found

    {:then, [{:cast_among, {:revealed, found}, 1, :free}, {:bottom_random, revealed}],
     State.event(s, {:reveal_until, p, length(misses)})}
  end

  # "Until you reveal two land cards": that many of them.
  defp apply_effect(s, {:reveal_until, kind, {to, :bottom_random, n}, _who}, spell, {:player, p}) do
    {revealed, found} =
      Enum.reduce_while(State.player(s, p).library, {[], []}, fn o, {revealed, found} ->
        found = if card_kind?(o.card, kind), do: found ++ [o.id], else: found
        {if(length(found) == n, do: :halt, else: :cont), {[o.id | revealed], found}}
      end)

    s =
      for id <- found, reduce: State.event(s, {:reveal_until, p, length(revealed)}) do
        s ->
          card = Enum.find(State.player(s, p).library, &(&1.id == id))
          s = State.event(s, {:reveal, p, card.card.name, :battlefield})
          how = entering(spell, %{tapped: to == :battlefield_tapped})
          s |> State.put_onto_battlefield(p, :library, id, how) |> elem(1)
      end

    {:then, [{:bottom_random, revealed -- found}], s}
  end

  # (Or onto the battlefield, tapped or not.)
  defp apply_effect(s, {:reveal_until, kind, {to, :bottom_random}, _who}, spell, {:player, p}) do
    kind = sharing_type(s, spell, kind)
    library = State.player(s, p).library
    {misses, found} = Enum.split_while(library, &(not card_kind?(&1.card, kind)))

    # "If its mana value is less than or equal to ..., put it onto the battlefield. Otherwise, ...".
    to =
      case {to, found} do
        {{:within, most, yes, no}, [card | _]} ->
          if Card.mana_value(card.card) <= amounts(s, spell, most), do: yes, else: no

        _ ->
          to
      end

    s =
      case found do
        [card | _] when to == :hand ->
          {moved, s} = State.move(s, p, :library, card.id, :hand)
          State.event(s, {:reveal, p, moved.card.name, :hand})

        [card | _] when to == :battlefield ->
          act_on_cards(s, :library, :battlefield, [{p, card.id}])

        [card | _] when to == :battlefield_tapped ->
          s = State.event(s, {:reveal, p, card.card.name, :battlefield})

          s
          |> State.put_onto_battlefield(p, :library, card.id, entering(spell, %{tapped: true}))
          |> elem(1)

        [card | _] when to == :battlefield_attacking ->
          s = State.event(s, {:reveal, p, card.card.name, :battlefield})
          how = entering(spell, %{tapped: true})
          {o, s} = State.put_onto_battlefield(s, p, :library, card.id, how)
          # (Which player or planeswalker it attacks, with a choice of them: the player.)
          with {:choice, _, s} <- if(o, do: attack_with(s, p, [o.id]), else: s), do: s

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

  # 701.20: cards of a library revealed, `{:top, n}` or `{:until, kind, n}` of that kind are (or the library
  # is out of cards), which stay there (`:revealed_cards`: those found and the rest) until they're put
  # somewhere (`{:revealed_put, which, to}`).
  defp apply_effect(s, {:reveal_cards, :random_in_hand, _who}, _spell, {:player, p}) do
    {cards, rng} = shuffled(State.hand(s, p), s.rng)

    case cards do
      [] ->
        State.event(s, {:revealed_top, p, 0})

      [o | _] ->
        %{s | rng: rng}
        |> State.event({:reveal, p, o.card.name, :hand})
        |> State.event({:revealed_top, p, Card.mana_value(o.card)})
        |> State.event({:revealed_from_hand, p, o.id})
    end
  end

  defp apply_effect(s, {:reveal_cards, how, _who}, _spell, {:player, p}) do
    library = State.player(s, p).library

    {found, rest} =
      case how do
        {:top, n} ->
          {Enum.take(library, n), []}

        {:until, kind, n} ->
          Enum.reduce_while(library, {[], []}, fn o, {found, rest} ->
            cond do
              not card_kind?(o.card, kind) -> {:cont, {found, [o | rest]}}
              length(found) + 1 == n -> {:halt, {[o | found], rest}}
              true -> {:cont, {[o | found], rest}}
            end
          end)
      end

    shown = for o <- library, o in found or o in rest, do: o
    value = with([o | _] <- found, do: Card.mana_value(o.card), else: (_ -> 0))
    s = Enum.reduce(shown, s, &State.event(&2, {:reveal, p, &1.card.name, :library}))

    # (Everyone has seen them, on top until they're moved or the library is shuffled.)
    s
    |> State.update_player(p, &%{&1 | known_top: max(&1.known_top, length(shown))})
    |> State.event({:revealed_top, p, value})
    |> State.event({:revealed_cards, p, for(o <- found, do: o.id), for(o <- rest, do: o.id)})
  end

  defp apply_effect(s, {:revealed_put, :rest, :shuffle}, spell, nil) do
    for({:revealed_cards, p, _, _} <- events_of(s, spell), do: p)
    |> Enum.uniq()
    |> Enum.reduce(s, &State.shuffle_library(&2, &1))
  end

  defp apply_effect(s, {:revealed_put, which, to}, spell, nil) do
    cards = revealed_cards(s, spell, which)

    {controller, to} =
      case to do
        {:yours, to} -> {spell.controller, to}
        to -> {nil, to}
      end

    case to do
      bottom when bottom in [:bottom, :bottom_random] ->
        Enum.reduce(Enum.uniq(for {p, _} <- cards, do: p), s, fn p, s ->
          ids = for {^p, o} <- cards, do: o.id
          {ids, rng} = if bottom == :bottom_random, do: shuffled(ids, s.rng), else: {ids, s.rng}
          to_bottom(%{s | rng: rng}, p, ids)
        end)

      zone when zone in [:hand, :graveyard, :exile] ->
        Enum.reduce(cards, s, fn {p, o}, s ->
          {moved, s} = State.move(s, p, :library, o.id, zone)

          case zone do
            :exile ->
              s
              |> State.event({:exile_top, p, moved.card.name})
              |> State.event({:exiled_card, p, moved.id})

            _ ->
              s
          end
        end)

      battlefield ->
        how = entering(spell, %{tapped: battlefield != :battlefield})

        {entered, s} =
          Enum.flat_map_reduce(cards, s, fn {p, o}, s ->
            {o, s} =
              State.put_onto_battlefield(s, p, :library, o.id, [
                {:controller, controller || p} | how
              ])

            {if(o, do: [o.id], else: []), s}
          end)

        if battlefield == :battlefield_attacking,
          do: attack_with(s, spell.controller, entered),
          else: s
    end
  end

  # 701.20: revealed until one of the kind, all of the revealed cards (the one of the kind
  # too) put into the graveyard.
  defp apply_effect(s, {:reveal_until, kind, :all_to_graveyard, _who}, _spell, {:player, p}) do
    library = State.player(s, p).library
    {misses, found} = Enum.split_while(library, &(not card_kind?(&1.card, kind)))
    revealed = misses ++ Enum.take(found, 1)

    Enum.reduce(revealed, State.update_player(s, p, &%{&1 | known_top: 0}), fn card, s ->
      {moved, s} = State.move(s, p, :library, card.id, :graveyard)
      State.event(s, {:reveal, p, moved.card.name, :graveyard})
    end)
  end

  # The one of the kind onto the battlefield, the others into the graveyard.
  defp apply_effect(
         s,
         {:reveal_until, kind, {:battlefield, :graveyard}, _who},
         _spell,
         {:player, p}
       ) do
    library = State.player(s, p).library
    {misses, found} = Enum.split_while(library, &(not card_kind?(&1.card, kind)))

    s =
      Enum.reduce(misses, State.update_player(s, p, &%{&1 | known_top: 0}), fn card, s ->
        {moved, s} = State.move(s, p, :library, card.id, :graveyard)
        State.event(s, {:reveal, p, moved.card.name, :graveyard})
      end)

    case found do
      [] -> s
      [card | _] -> act_on_cards(s, :library, :battlefield, [{p, card.id}])
    end
  end

  # The top card revealed and put into the hand; its mana value is what "its mana value"
  # means after it (`:revealed_mana_value`, 0 with no card).
  defp apply_effect(s, {:reveal_top_to_hand}, _spell, {:player, p}) do
    case State.player(s, p).library do
      [] ->
        State.event(s, {:revealed_top, p, 0})

      [top | _] ->
        {moved, s} = State.move(s, p, :library, top.id, :hand)

        s
        |> State.event({:reveal, p, moved.card.name, :hand})
        |> State.event({:revealed_top, p, Card.mana_value(moved.card)})
    end
  end

  # The top card looked at, which its player may reveal: revealing a card of the kind has
  # the effects (one of another kind is left unrevealed, as revealing it does nothing).
  defp apply_effect(s, {:look_top_may_reveal, filters, effects}, spell, player),
    do: apply_effect(s, {:look_top_may_reveal, filters, effects, []}, spell, player)

  # (`otherwise`: what's done if it isn't revealed.)
  defp apply_effect(s, {:look_top_may_reveal, filters, effects, otherwise}, _spell, {:player, p}) do
    case State.player(s, p).library do
      [top | _] ->
        s = State.update_player(s, p, &%{&1 | known_top: max(&1.known_top, 1)})

        if Enum.all?(filters, &Target.card_holds?(top.card, &1)),
          do: {:choice, {:may, p, [{:reveal_top_card} | effects], [], otherwise}, s},
          else: {:then, otherwise, s}

      [] ->
        s
    end
  end

  defp apply_effect(s, {:reveal_top_card}, _spell, {:player, p}) do
    case State.player(s, p).library do
      [top | _] -> State.event(s, {:reveal, p, top.card.name, :library})
      [] -> s
    end
  end

  # The top card of a player's library, revealed: into their hand if it's of the type, and
  # still on top (which everyone knows now) if it isn't.
  defp apply_effect(s, {:reveal_top_if, type, :hand, _}, _spell, {:player, p}) do
    case State.player(s, p).library do
      [] ->
        s

      [top | _] ->
        if type in top.card.types do
          {moved, s} = State.move(s, p, :library, top.id, :hand)
          State.event(s, {:reveal, p, moved.card.name, :hand})
        else
          State.event(s, {:reveal, p, top.card.name, :library})
        end
    end
  end

  # Coiling Oracle: the top card, revealed; a land onto the battlefield, else into the hand.
  defp apply_effect(s, {:reveal_top_land}, _spell, {:player, p}) do
    case State.player(s, p).library do
      [] ->
        s

      [top | _] ->
        if Card.land?(top.card) do
          s |> State.put_onto_battlefield(p, :library, top.id) |> elem(1)
        else
          {moved, s} = State.move(s, p, :library, top.id, :hand)
          State.event(s, {:reveal, p, moved.card.name, :hand})
        end
    end
  end

  # A land onto the battlefield tapped; otherwise its controller draws a card (that one).
  defp apply_effect(s, {:reveal_top_land, :tapped, :draw}, spell, {:player, p}) do
    case State.player(s, p).library do
      [] ->
        apply_effect(s, {:draw, 1, :you}, spell, {:player, p})

      [top | _] ->
        s = State.event(s, {:reveal, p, top.card.name, :library})

        if Card.land?(top.card) do
          s
          |> State.put_onto_battlefield(p, :library, top.id, entering(spell, %{tapped: true}))
          |> elem(1)
        else
          apply_effect(s, {:draw, 1, :you}, spell, {:player, p})
        end
    end
  end

  # "With lesser power": less than the source's (`amounts/3`).
  defp apply_effect(s, {:put_from_hand, {_, :lesser_power} = kind, max, tapped}, spell, player),
    do: apply_effect(s, {:put_from_hand, amounts(s, spell, kind), max, tapped}, spell, player)

  defp apply_effect(s, {:put_from_hand, type, max, tapped}, _spell, {:player, p}) do
    if Enum.any?(State.hand(s, p), &puttable?(&1.card, {type, max})),
      do: {:choice, {:put_from_hand, p, {type, max}, tapped}},
      else: s
  end

  # "Exile a nonartifact, nonland card from your hand": one of their choice.
  defp apply_effect(s, {:exile_from_hand, filters}, _spell, {:player, p}) do
    if exilable(s, p, filters) == [], do: s, else: {:choice, {:exile_from_hand, p, filters}}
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
  defp apply_effect(s, {:destroy, _}, spell, {:permanent, id}) do
    s = State.destroy(s, State.permanent(s, id))

    if State.permanent(s, id),
      do: s,
      else:
        s |> State.event({:destroyed, id}) |> State.event({:destroyed_by, spell.controller, id})
  end

  # An ability of a permanent that exiles a card: the card is linked to it (607.2a), for
  # "return the exiled card".
  defp apply_effect(s, {:exile, _}, spell, {:permanent, id}) do
    object = State.permanent(s, id)
    {exiled, s} = State.leave_battlefield(s, object, :exile)

    # A card (a token ceases to exist, 704.5d) exiled for "that card" after it.
    s =
      if exiled && not object.token,
        do: State.event(s, {:exiled_card, object.owner, exiled.id}),
        else: s

    case spell.ability do
      %{source: ^id} -> s
      %{source: source} -> State.link_exile(s, source, object.owner, exiled.id, false)
      nil -> s
    end
  end

  defp apply_effect(s, {:return_to_hand, _}, spell, {:permanent, id}) do
    object = State.permanent(s, id)
    {_, s} = State.leave_battlefield(s, object, :hand)
    if s.last_known[id].zone == :hand, do: returned_to_hand(s, spell, object), else: s
  end

  defp apply_effect(s, {:return_to_hand, _}, spell, {:card, id}) do
    case graveyard_owner(s, id) do
      # "Or exiled card with flashback you own": a card targeted in exile.
      nil ->
        p = Enum.find(s.order, fn p -> Enum.any?(State.player(s, p).exile, &(&1.id == id)) end)
        {card, s} = State.move(s, p, :exile, id, :hand)
        State.event(s, {:return_from_exile, p, card.card.name})

      p ->
        object = Enum.find(State.player(s, p).graveyard, &(&1.id == id))
        {card, s} = State.move(s, p, :graveyard, id, :hand)
        s = %{s | last_known: Map.put(s.last_known, id, %{object: object})}

        s
        |> State.event({:return_from_graveyard, p, card.card.name})
        |> returned_to_hand(spell, object)
    end
  end

  # Its owner knows the card on top now.
  # 701.4a: a permanent of theirs if there is one, and else a card from their hand, shown.
  defp apply_effect(s, {:behold, subtype}, _spell, {:player, p}) do
    with [id | _] <- Casting.beholdable(s, p, {:behold, subtype}),
         %{card: card} <- Enum.find(State.hand(s, p), &(&1.id == id)) do
      State.event(s, {:reveal_in_hand, p, card.name})
    else
      _ -> s
    end
  end

  # "Put any number of permanent cards from your hand onto the battlefield."
  defp apply_effect(s, {:put_all_wanted, put}, _spell, {:player, p}) do
    if not possible?(s, nil, p, put),
      do: s,
      else: {:choice, {:may, p, [put], [{:put_all_wanted, put}], []}, s}
  end

  # 404.3: a card in exile put into its owner's graveyard.
  defp apply_effect(s, {:put_in_graveyard, _}, _spell, {:card, id}) do
    case exile_owner(s, id) do
      nil -> s
      p -> s |> State.move(p, :exile, id, :graveyard) |> elem(1)
    end
  end

  defp apply_effect(s, {:put_on_library, _, position} = effect, spell, {:card, id}) do
    case exile_owner(s, id) do
      nil -> graveyard_to_library(s, id, position)
      p -> apply_effect(s, effect, spell, {:card, p, id})
    end
  end

  # 401.4: a permanent put into its owner's library goes where the effect says; a token
  # ceases to exist (111.8).
  defp apply_effect(s, {:put_on_library, _, position}, _spell, {:permanent, id}),
    do: s |> State.leave_battlefield(State.permanent(s, id), :library, position) |> elem(1)

  defp apply_effect(s, {:exile, _}, spell, {:card, id}) do
    p = graveyard_owner(s, id)
    object = Enum.find(State.player(s, p).graveyard, &(&1.id == id))
    {card, s} = State.move(s, p, :graveyard, id, :exile)

    s =
      s
      |> State.event({:exile_from_graveyard, p, card.card.name})
      |> State.event({:exiled_card, p, card.id})

    # 608.2h: as it last existed in the graveyard ("if it was a permanent card").
    s = %{s | last_known: Map.put(s.last_known, id, %{object: object})}

    # Linked to the permanent whose ability exiled it (607.2a), as from the battlefield.
    case spell && spell.ability do
      %{source: source} -> State.link_exile(s, source, p, card.id, false)
      _ -> s
    end
  end

  defp apply_effect(s, {:exile, i}, spell, {:card, _owner, id}),
    do: apply_effect(s, {:exile, i}, spell, {:card, id})

  # 122.1: exiled from a graveyard with a counter on it.
  defp apply_effect(s, {:exile_with_counter, which, kind}, spell, card)
       when elem(card, 0) == :card do
    s = apply_effect(s, {:exile, which}, spell, card)
    {:exiled_card, _, exiled} = Enum.find(s.events, &match?({:exiled_card, _, _}, &1))
    State.update_card(s, exiled, &%{&1 | counters: Map.put(&1.counters, kind, 1)})
  end

  # 702.91a (battle cry): each other attacking creature gets +power/+toughness.
  defp apply_effect(s, {:pump_attackers, power, toughness, :others}, spell, nil) do
    source = spell.ability && spell.ability.source

    for id <- s.attackers, id != source, State.permanent(s, id) != nil, reduce: s do
      s -> State.add_effect(s, id, %{power: power, toughness: toughness})
    end
  end

  # 702.39a: provoke, "untap and block it if able" (509.1c, `Doppelgang.Combat`), this
  # combat: the effect ends with it (`Doppelgang.Turn`).
  defp apply_effect(s, {:provoke, i}, spell, {:permanent, id}) do
    s
    |> apply_effect({:untap, i}, spell, {:permanent, id})
    |> State.add_effect(id, %{must_block: spell.ability.source})
  end

  # 119.4: paying life is losing that much.
  defp apply_effect(s, {:pay_life, n}, _spell, {:player, p}) do
    Doppelgang.Events.apply(s, {:pay_life, p, n})
  end

  # "Put those counters on target creature": the counters the object the ability is about
  # (what left, or the source itself) had as it last existed (603.10a).
  defp apply_effect(s, {:move_counters, _}, spell, {:permanent, id}) do
    from = Map.get(spell.ability, :subject) || spell.ability.source

    case s.last_known do
      %{^from => %{object: %{counters: counters}}} ->
        Enum.reduce(counters, s, fn {kind, n}, s -> add_counters(s, id, kind, n) end)

      _ ->
        s
    end
  end

  # 122.5: moving a counter takes it off one object and puts it on another; nothing moves
  # from or onto an object that is gone.
  defp apply_effect(s, {:move_all_counters, :source, _}, spell, {:permanent, id}) do
    with %{counters: counters} <- State.permanent(s, spell.ability.source),
         %{} <- State.permanent(s, id) do
      Enum.reduce(counters, s, fn {kind, n}, s ->
        s
        |> Doppelgang.Activation.remove_counters(spell.ability.source, kind, n)
        |> add_counters(id, kind, n)
      end)
    else
      _ -> s
    end
  end

  # The counters of one kind on a target; how many were moved is X.
  defp apply_effect(s, {:move_all_counters, {kind, from}, _}, spell, {:permanent, id}) do
    n =
      with {:permanent, from} <- Enum.at(spell.targets, from),
           %{counters: %{^kind => n}} <- State.permanent(s, from) do
        n
      else
        _ -> 0
      end

    s = State.update_spell(s, spell.id, &%{&1 | x: n})

    if n > 0 do
      {:permanent, from} = Enum.at(spell.targets, from)
      s = s |> Doppelgang.Activation.remove_counters(from, kind, n) |> add_counters(id, kind, n)
      {:counted, s}
    else
      {:counted, s}
    end
  end

  # 603.7c: a delayed triggered ability a resolving spell creates, for the rest of the turn
  # ("whenever a nontoken creature you control dies this turn", `Doppelgang.Triggers`).
  # Its source is the resolving spell, or the permanent whose ability created it.
  #
  # 603.7b: one with no stated duration ("at the beginning of the next upkeep") triggers
  # only the next time its event happens, then is gone, whenever that is (`once: true,
  # until: :triggered`); "when you next ... this turn" only once, this turn (603.7c).
  # One for what "it" is ("sacrifice it at the beginning of the next end step") has it as
  # its source.
  # What the ability that made it was about stays the subject ("return that card").
  defp apply_effect(s, {:delayed, trigger, _}, spell, {:player, p}) do
    # "Those cards", later: the ones it exiled (607.2).
    trigger =
      if mentions?(trigger.effects, :those_still_exiled),
        do: Map.put(trigger, :those, for({_, id} <- exiled_since(s, spell), do: id)),
        else: trigger

    delayed(
      s,
      [Map.put(trigger, :subject, spell.ability && Map.get(spell.ability, :subject))],
      p,
      (spell.ability && spell.ability.source) || spell.id,
      spell.card
    )
  end

  # About a card in exile ("at the beginning of the next end step, return that card").
  defp apply_effect(s, {:delayed, trigger, _}, spell, {:card, _owner, id}) do
    source = (spell.ability && spell.ability.source) || spell.id

    delayed(
      s,
      [Map.put(trigger, :subject, id)],
      spell.controller,
      source,
      spell.card
    )
  end

  defp apply_effect(s, {:delayed, trigger, _}, spell, {:permanent, id}) do
    o = State.permanent(s, id) || s.last_known[id].object
    delayed(s, [trigger], spell.controller, id, o.card)
  end

  # One whose event is its source's, about something else ("when ~ leaves the battlefield, that
  # creature's controller sacrifices it").
  defp apply_effect(s, {:delayed_about, trigger, _}, spell, {:permanent, id}) do
    trigger = Map.put(trigger, :about, id)
    delayed(s, [trigger], spell.controller, spell.ability.source, spell.card)
  end

  # Earthbend N (a keyword action), "target land you control becomes a 0/0 creature with haste that's
  # still a land. Put N +1/+1 counters on it. When it dies or is exiled, return it to the
  # battlefield tapped." For as long as it's on the battlefield (611.2: no duration), and
  # the delayed triggered ability once (603.7b), for the first of the two events.
  defp apply_effect(s, {:earthbend, n, _}, spell, {:permanent, id}) do
    land = State.permanent(s, id)
    return = [{:return_card, :subject_card, %{tapped: true, counters: %{}, control: :you}}]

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
    |> add_counters(id, :p1p1, max(amount(s, spell, n), 0))
    |> delayed(whens, spell.controller, id, land.card)
    |> State.event({:become, spell.card.name, id})
    |> State.event({:bend, :earthbend, spell.controller})
  end

  # 701.46a: adapt N, if it has no +1/+1 counters.
  # 701.31a: if it isn't monstrous, N +1/+1 counters, and it becomes monstrous.
  # (701.37c: its other abilities may refer to the X of that.)
  defp apply_effect(s, {:monstrosity, n}, spell, {:permanent, id}) do
    if State.permanent(s, id).monstrous do
      s
    else
      s
      |> add_counters(id, :p1p1, n)
      |> State.update_permanent(id, &%{&1 | monstrous: true, x: spell.x || &1.x})
      |> State.event({:becomes_monstrous, id})
    end
  end

  # 508.1d: "attacks that player this combat if able".
  defp apply_effect(s, {:must_attack, _}, _spell, {:permanent, id}),
    do: State.add_effect(s, id, %{keywords: [:attacks_that_player], until: :end_of_combat})

  defp apply_effect(s, {:get_experience, n, _}, _spell, {:player, p}),
    do:
      s
      |> State.update_player(p, &%{&1 | experience: &1.experience + n})
      |> State.event({:experience, p, n})

  # 702.16: a player's protection.
  defp apply_effect(s, {:player_protection, quality, duration, _}, _spell, {:player, p}) do
    until = if duration == :your_next_turn, do: {:next_turn, p}
    changes = %{player_protection: quality, player: p}
    State.add_effect(s, nil, if(until, do: Map.put(changes, :until, until), else: changes))
  end

  defp apply_effect(s, {:adapt, n}, spell, {:permanent, id}) do
    if Map.get(State.permanent(s, id).counters, :p1p1, 0) > 0,
      do: s,
      else: apply_effect(s, {:put_counters, :p1p1, n, :source}, spell, {:permanent, id})
  end

  # Exiled now, and back at the beginning of the next end step (603.7) under its owner's
  # control, as a new object (400.7); a token ceases to exist in exile (704.5d).
  defp apply_effect(s, {:blink_at_end, i}, spell, target),
    do: apply_effect(s, {:blink_at_end, i, nil}, spell, target)

  defp apply_effect(s, {:blink_at_end, _, how}, spell, {:permanent, id}) do
    object = State.permanent(s, id)
    at = if how, do: {:end, spell.controller, how}, else: {:end, spell.controller}
    {exiled, s} = State.leave_battlefield(s, object, :exile)

    State.update_player(s, exiled.owner, fn player ->
      exile =
        for o <- player.exile,
            do: if(o.id == exiled.id, do: %{o | return_at: at}, else: o)

      %{player | exile: exile}
    end)
  end

  # The delayed ability's card, if it's still in exile (400.7).
  defp apply_effect(s, {:return_from_exile, id, tapped?}, _spell, nil) do
    case Enum.find(s.order, fn p -> Enum.any?(State.player(s, p).exile, &(&1.id == id)) end) do
      nil ->
        s

      owner ->
        # (How: tapped, or with counters.)
        with = if is_map(tapped?), do: [counters: tapped?.counters], else: [tapped: tapped?]
        return_to_battlefield(s, owner, id, with)
    end
  end

  # "... with a +1/+1 counter on it".
  defp apply_effect(s, {:blink, _, how}, spell, {:permanent, id}),
    do:
      exile_and_return(s, :blink, spell, [id],
        counters: how.counters,
        tapped: Map.get(how, :tapped, false)
      )

  # "... tapped under your control".
  defp apply_effect(s, {:flicker, _, how}, spell, {:permanent, id}),
    do: exile_and_return(s, :flicker, spell, [id], tapped: how.tapped, attack: how[:attacking])

  defp apply_effect(s, {kind, _}, spell, {:permanent, id}) when kind in [:blink, :flicker],
    do: exile_and_return(s, kind, spell, [id])

  defp apply_effect(s, {:flicker_away, _}, spell, {:permanent, id}),
    do: exile_and_return(s, :flicker_away, spell, [id])

  # 701.3a: attaching an Equipment (its source) to the target. 701.3b: it can't be attached
  # to something it couldn't be, and if it's already attached there, nothing happens.
  defp apply_effect(s, {:attach, _}, spell, {:permanent, id}) do
    source = State.permanent(s, spell.ability.source)

    # 301.5: an Equipment only to a creature, which nothing has checked yet if it isn't a target
    # ("attach ~ to it").
    if source == nil or source.attached_to == id or source.id == id or
         (:aura not in source.card.subtypes and
            not attachable?(s, source.card, State.permanent(s, id), source.controller)),
       do: s,
       else:
         s
         |> State.set_attached(source.id, id)
         |> State.event({:attach, source.id, id})
  end

  # 701.3a: attaching the permanent a trigger is about (an Equipment that entered) to the
  # target, if it's still on the battlefield.
  # 701.3: the target (an Equipment) attaches to the ability's source, if it's a creature.
  defp apply_effect(s, {:attach_target, _}, spell, {:permanent, equipment}) do
    source = spell.ability && State.permanent(s, spell.ability.source)

    if source != nil and Characteristics.creature?(s, source),
      do:
        s
        |> State.set_attached(equipment, source.id)
        |> State.event({:attach, equipment, source.id}),
      else: s
  end

  defp apply_effect(s, {:attach_subject, _}, spell, {:permanent, id}) do
    subject = State.permanent(s, spell.ability.subject)

    if subject == nil or subject.attached_to == id,
      do: s,
      else:
        s
        |> State.set_attached(subject.id, id)
        |> State.event({:attach, subject.id, id})
  end

  # "... then attach it to that creature": what this effect put onto the battlefield.
  defp apply_effect(s, {:attach_entered, _}, spell, {:permanent, id}) do
    case entered(s, spell) do
      nil -> s
      o -> s |> State.set_attached(o.id, id) |> State.event({:attach, o.id, id})
    end
  end

  # 701.3d: reconfigure's "unattach this permanent" (702.151a), "if it's an Equipment,
  # unattach it".
  defp apply_effect(s, {:unattach, _}, _spell, {:permanent, id}),
    do: State.set_attached(s, id, nil)

  # 122.1, 122.8: "for each kind of counter on it, put another counter of that kind on it or
  # remove one from it": its controller's choice for each kind.
  defp apply_effect(s, {:change_counters, _}, spell, {:permanent, id}) do
    case for {kind, n} <- State.permanent(s, id).counters, n > 0, do: kind do
      [] -> s
      kinds -> {:choice, {:change_counters, spell.controller, id, Enum.sort(kinds)}}
    end
  end

  # "All permanent cards exiled this way."
  defp apply_effect(s, {:return_cards, {way, _} = which, how}, spell, nil)
       when way in [:this_way, :this_way_from] do
    cards = for {:exiled_card, owner, id} <- exiled_cards(s, spell, which), do: {owner, id}
    apply_effect(s, {:return_cards, cards, how}, spell, nil)
  end

  # 607.2a: "each creature card exiled with ~".
  defp apply_effect(s, {:return_cards, {:exiled_with_source, types}, how}, spell, nil) do
    cards =
      for {owner, id} <- get_in(s.exiled_by, [spell.ability.source, :cards]) || [],
          %{card: card} <- [in_exile(s, owner, id)],
          types == :any or Enum.any?(types, &card_kind?(card, &1)),
          do: {owner, id}

    apply_effect(s, {:return_cards, cards, how}, spell, nil)
  end

  # The cards (`{owner, id}`) still in exile, to the battlefield under their owners' control.
  defp apply_effect(s, {:return_cards, cards, how}, spell, nil) when is_list(cards) do
    for {owner, id} <- cards,
        Enum.any?(State.player(s, owner).exile, &(&1.id == id)),
        reduce: s,
        do: (s -> return_with(s, owner, id, spell, how))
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

  defp apply_effect(s, {:emblem, triggers, statics}, spell, {:player, p}) do
    source = (spell.ability && spell.ability.source) || spell.id
    emblem(s, p, %{id: source, card: spell.card}, triggers, statics)
  end

  defp apply_effect(s, {:phase_out, _}, _spell, {:permanent, id}), do: State.phase_out(s, id)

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

  # To what this ability put onto the battlefield; if that's nothing, what has entered is the
  # ability's own source ("when ~ enters, ... attach an Equipment you control to ~").
  defp apply_effect(s, {:attach_to, :entered}, spell, {:permanent, equipment}) do
    with %{id: id} = o <- entered(s, spell) || State.permanent(s, spell.ability.source),
         true <- attachable?(s, State.permanent(s, equipment).card, o, spell.controller) do
      s |> State.set_attached(equipment, id) |> State.event({:attach, equipment, id})
    else
      _ -> s
    end
  end

  # "Create a token. You may attach an Equipment you control to it."
  defp apply_effect(s, {:attach_to, :token}, spell, {:permanent, equipment}) do
    with {:create_token, _, _, id} <-
           Enum.find(events_of(s, spell), &match?({:create_token, _, _, _}, &1)),
         %{} = o <- State.permanent(s, id),
         true <- attachable?(s, State.permanent(s, equipment).card, o, spell.controller) do
      s |> State.set_attached(equipment, id) |> State.event({:attach, equipment, id})
    else
      _ -> s
    end
  end

  defp apply_effect(s, {:attach_these, :each, host}, spell, {:permanent, _} = this),
    do: effect(s, {:attach_these, this, host}, spell)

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
             |> State.set_attached(equipment, id)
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
            |> State.set_attached(source, id)
            |> State.event({:attach, source, id}),
          else: s

      nil ->
        s
    end
  end

  # 701.26b: to untap a permanent, return it to upright.
  defp apply_effect(s, {:untap, _}, _spell, {:permanent, id}) do
    tapped? = match?(%{tapped: true}, State.permanent(s, id))
    s = s |> State.update_permanent(id, &Turn.untap_permanent/1) |> State.event({:untap, id})

    if tapped? and not State.permanent(s, id).tapped,
      do: State.event(s, {:becomes_untapped, id}),
      else: s
  end

  # 610.3: exiled until one of `events` happens; 610.3c: if one has since the ability was put on
  # the stack, nothing happens.
  defp apply_effect(s, {:exile_until, _, events}, spell, {:permanent, id}) do
    p = spell.controller
    since = Enum.take(s.events, s.event_count - spell.ability.since)

    if Triggers.happened(s, events, p, nil, since) > 0 do
      s
    else
      object = State.permanent(s, id)
      {exiled, s} = State.leave_battlefield(s, object, :exile)
      # Known by the ability, not its source: that may exile other cards for another while.
      State.link_exile(s, {:until, spell.id}, object.owner, exiled.id, {:event, events, p})
    end
  end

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

  defp apply_effect(s, {:return_exiled, :hand}, spell, nil),
    do: State.return_exiled(s, spell.ability.source, false, :hand)

  # 701.13a: mill, the top cards into the graveyard.
  # The cards milled are logged (`{:milled, player, ids}`) for "from among them".
  defp apply_effect(s, {:mill, n, _}, _spell, {:player, p}),
    # 614.1a: "they mill twice that many cards instead".
    do: State.mill(s, p, Doppelgang.Events.replace(s, :mill, p, n))

  # "Then put a creature card from among them onto the battlefield": from the cards just
  # milled that are still in the graveyard, as many as `count` allows.
  # Separating the top `n` cards into two piles, an opponent choosing which goes to hand
  # (the other to the graveyard): the controller chooses the cards of the face-up pile first
  # (`:separate_piles`), then the opponent the pile (`:choose_pile`).
  # 701.62a: of the top two cards, the one chosen is manifested, the other milled away. (With
  # one card, that one is.)
  defp apply_effect(s, {:manifest_dread}, _spell, {:player, p}) do
    case Enum.map(Enum.take(State.player(s, p).library, 2), & &1.id) do
      [] -> s
      ids -> {:choice, {:manifest, p, ids}}
    end
  end

  # 701.40a, 701.58a: "manifest" or "cloak the top card of your library".
  defp apply_effect(s, {:manifest_top, how}, _spell, {:player, p}) do
    case State.player(s, p).library do
      [] -> s
      [%{id: id} | _] -> manifest(s, p, id, how)
    end
  end

  # Of that player's library, under the control of whoever's effect it is.
  defp apply_effect(s, {:manifest_top_of, how, _}, spell, {:player, q}) do
    case State.player(s, q).library do
      [] -> s
      [%{id: id} | _] -> manifest(s, q, id, how, :library, spell.controller)
    end
  end

  # Piles all can see, separated by the cards' owner or by their opponent; the other chooses.
  defp apply_effect(s, {:separate_piles, n, by}, _spell, {:player, p}) do
    ids = s |> State.player(p) |> Map.fetch!(:library) |> Enum.take(n) |> Enum.map(& &1.id)
    by = if by == :you, do: p, else: Enum.find(s.order, &(&1 != p))
    if ids == [], do: s, else: {:choice, {:separate_piles, p, ids, by}}
  end

  defp apply_effect(s, {:separate_piles, n}, _spell, {:player, p}) do
    ids = s |> State.player(p) |> Map.fetch!(:library) |> Enum.take(n) |> Enum.map(& &1.id)
    if ids == [], do: s, else: {:choice, {:separate_piles, p, ids}}
  end

  # "Look at the top five cards of your library": what's done with them follows.
  defp apply_effect(s, {:look_top, n}, _spell, {:player, p}) do
    ids = s |> State.player(p) |> Map.fetch!(:library) |> Enum.take(n) |> Enum.map(& &1.id)

    s
    |> State.update_player(p, &%{&1 | known_top: max(&1.known_top, length(ids))})
    |> State.event({:looked_at, p, ids})
  end

  # Revealed, every player sees them (701.20).
  defp apply_effect(s, {:look_top, n, :revealed}, spell, {:player, p}) do
    names = for o <- Enum.take(State.player(s, p).library, n), do: o.card.name

    s
    |> State.event({:reveal_top_cards, p, names})
    |> apply_effect({:look_top, n}, spell, {:player, p})
  end

  # "Put the rest on the bottom of your library in a random order": the cards looked at
  # still there.
  defp apply_effect(s, {:put_rest, to}, _spell, {:player, p}) do
    ids = for o <- them(s, p), do: o.id

    case to do
      :bottom_random ->
        {ids, rng} = shuffled(ids, s.rng)
        to_bottom(%{s | rng: rng}, p, ids)

      # In any order: the player chooses it, if there's more than one.
      to when to in [:top, :bottom] ->
        case bottom_orders(s, p, ids) do
          [order] when to == :bottom -> to_bottom(s, p, order)
          [_] -> s
          _ -> {:choice, {if(to == :top, do: :order_top, else: :order_bottom), p, ids}, s}
        end

      to ->
        Enum.reduce(ids, s, fn id, s ->
          s |> State.move(p, :library, id, to) |> elem(1)
        end)
    end
  end

  # "Put a land card from a graveyard onto the battlefield tapped under your control": any
  # that fits, chosen as it resolves (608.2c).
  defp apply_effect(s, {:put_chosen, requirement, count, to}, spell, {:player, p}) do
    case chosen_cards(s, spell, p, requirement) do
      [] -> State.event(s, {:took, p, 0})
      ids -> {:choice, {:graveyard_take, p, ids, {count, to}}}
    end
  end

  # `{min, max, {:total_mana_value, n}}`: with total mana value n or less.
  # "Exile this spell and four cards named ~ from your graveyard": the spell goes to exile
  # once it has resolved (as one that exiles itself does), the cards now. Cards of one name
  # are alike: the first so many.
  defp apply_effect(s, {:exile_with_namesakes, n}, spell, nil) do
    p = spell.controller

    case Enum.take(namesakes(s, spell, p), n) do
      cards when length(cards) == n and spell.ability == nil ->
        s = State.update_spell(s, spell.id, &%{&1 | then_exile: true})

        for card <- cards, reduce: s do
          s ->
            {object, s} = State.move(s, p, :graveyard, card.id, :exile)

            s
            |> State.event({:exile_from_graveyard, p, object.card.name})
            |> State.event({:exiled_card, p, object.id})
        end

      _ ->
        s
    end
  end

  # "Put each creature card milled this way onto the battlefield": no choice.
  # "A card of the chosen type": the one the source's controller chose as it entered.
  defp apply_effect(s, {:put_from_among, [:chosen_type], count, to}, spell, player) do
    type = with %{chosen_type: type} <- known(s, spell.ability.source), do: type
    apply_effect(s, {:put_from_among, [{:subtype, type}], count, to}, spell, player)
  end

  defp apply_effect(s, {:put_from_among, kinds, :all, :hand}, _spell, {:player, p}) do
    for card <- from_among(s, p, kinds), reduce: s do
      s ->
        {owner, zone} = State.locate(s, card)
        {card, s} = State.move(s, owner, zone, card, :hand)

        if zone == :graveyard,
          do: State.event(s, {:return_from_graveyard, owner, card.card.name}),
          else: s
    end
  end

  defp apply_effect(s, {:put_from_among, kinds, :all, to}, spell, {:player, p})
       when to in [:battlefield, :battlefield_tapped] do
    how = if to == :battlefield, do: %{}, else: %{tapped: true}

    for card <- from_among(s, p, kinds), reduce: s do
      s ->
        {owner, zone} = State.locate(s, card)

        {_, s} =
          State.put_onto_battlefield(s, owner, zone, card, [
            {:controller, p} | entering(spell, how)
          ])

        s
    end
  end

  defp apply_effect(s, {:put_from_among, kinds, count, to}, _spell, {:player, p}) do
    case from_among(s, p, kinds) do
      [] -> State.event(s, {:took, p, 0})
      ids -> {:choice, {:graveyard_take, p, ids, {count, to}}}
    end
  end

  defp apply_effect(s, {:add_mana_of, colour, n}, spell, target),
    do: apply_effect(s, {:add_mana, %{colour => n}}, spell, target)

  # 106.6: to be spent only on some things.
  defp apply_effect(s, {:add_mana_of, colour, n, {:only, only}}, spell, target),
    do: apply_effect(s, {:add_mana, %{{:rider, colour, %{only: only}} => n}}, spell, target)

  # "They add {C} for each counter on it."
  defp apply_effect(s, {:add_mana_of, colour, n, {:for, _who}}, spell, target),
    do: apply_effect(s, {:add_mana, %{colour => n}}, spell, target)

  # "Until end of turn, you don't lose this mana as steps and phases end."
  defp apply_effect(s, {:add_mana_of, colour, n, :kept}, spell, {:player, _} = target) do
    s
    |> apply_effect({:add_mana, %{colour => n}}, spell, target)
    |> apply_effect({:keep_mana, %{colour => n}}, spell, target)
  end

  defp apply_effect(s, {:add_mana, mana}, spell, {:player, p}) do
    s
    |> State.update_player(p, &%{&1 | mana: Mana.add(&1.mana, mana)})
    |> State.event({:add_mana, p, spell.card.name, mana})
  end

  # 705.1-2: its controller flips a coin, which they win or lose.
  # 406.3: what this spell or ability exiles from now on is face down (`State.hidden/3`).
  defp apply_effect(s, {:exiling_face_down, who}, spell, nil) do
    seers =
      case who do
        :you -> [spell.controller]
        :nobody -> []
        :owner -> :owner
        {:only, who} -> [who(s, spell, who)]
      end

    %{s | hiding: seers}
  end

  defp apply_effect(s, {:flip_coin}, spell, nil) do
    {k, rng} = :rand.uniform_s(2, s.rng)

    # "Instead flip two coins and ignore one": the one lost, if one is won.
    {k, rng} =
      if k == 2 and State.player_has?(s, spell.controller, :extra_coin),
        do: :rand.uniform_s(2, rng),
        else: {k, rng}

    # 614.1a: the first ones of the turn come up heads (`:first_flips_won`).
    p = spell.controller

    sure? =
      State.player_has?(s, p, :first_flips_won) and
        not Enum.any?(State.this_turn(s), &match?({:coin_flip, ^p, _}, &1))

    flip = if k == 1 or sure?, do: :won, else: :lost
    State.event(%{s | rng: rng}, {:coin_flip, spell.controller, flip})
  end

  # 601.3e: "Until your next turn, you may cast sorcery spells as though they had flash."
  defp apply_effect(s, {:cast_with_flash, kinds, :this_turn}, spell, nil),
    do: State.add_effect(s, nil, %{flash_for: kinds, player: spell.controller})

  defp apply_effect(s, {:cast_with_flash, kinds, :your_next_turn}, spell, nil) do
    p = spell.controller
    State.add_effect(s, nil, %{flash_for: kinds, player: p, until: {:next_turn, p}})
  end

  defp apply_effect(s, {:add_mana, _mana, 0}, _spell, _player), do: s

  defp apply_effect(s, {:add_mana, mana, times}, spell, player) do
    apply_effect(
      s,
      {:add_mana, Map.new(mana, fn {kind, n} -> {kind, n * times} end)},
      spell,
      player
    )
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

  # 122.8: one counter, of a kind its controller chooses if there are several.
  defp apply_effect(s, {:remove_counter_of_choice, _}, spell, {:permanent, id}) do
    case for {kind, n} <- State.permanent(s, id).counters, n > 0, do: kind do
      [] ->
        s

      [kind] ->
        Doppelgang.Activation.remove_counters(s, id, kind, 1)

      kinds ->
        remove = {:remove_counters, :chosen, 1, {:permanent, id}}
        {:choice, {:choose_quality, spell.controller, kinds, remove}}
    end
  end

  defp apply_effect(s, {:remove_counters, kind, n, _}, _spell, {:permanent, id}) do
    there = Map.get(State.permanent(s, id).counters, kind, 0)
    n = if n == :all, do: there, else: min(n, there)
    if n > 0, do: Doppelgang.Activation.remove_counters(s, id, kind, n), else: s
  end

  # 702.21a: ward counters the spell or ability unless its controller pays: a cost that
  # isn't mana is an action they may take ("discard a card").
  defp apply_effect(s, {:ward, {:action, action}, id}, spell, nil) do
    case Enum.find(s.stack, &(&1.id == id)) do
      nil ->
        s

      target ->
        # An amount of life is what it is as the ability resolves (608.2h).
        action =
          Enum.map(action, fn
            {:pay_life, {:amount, q}} -> {:pay_life, amount(s, spell, q)}
            other -> other
          end)

        if possible?(s, spell, target.controller, action),
          do: {:choice, {:may, target.controller, action, [], [{:countered, id}]}},
          else: counter(s, spell, id)
    end
  end

  # 701.67: "Ward—Waterbend {4}": its controller may tap their untapped artifacts and
  # creatures to help pay, each for {1} (`{:pay_or, {:pay_unless, :waterbend}, ...}`).
  defp apply_effect(s, {:ward, {:waterbend, cost}, id}, spell, nil) do
    case Enum.find(s.stack, &(&1.id == id)) do
      nil ->
        s

      target ->
        p = target.controller
        helpers = length(waterbenders(s, p))

        if Mana.affordable?(s, p, Mana.reduce_generic(cost, helpers)),
          do: {:choice, {:pay_or, {:pay_unless, :waterbend}, p, cost, [], [{:countered, id}]}},
          else: counter(s, spell, id)
    end
  end

  defp apply_effect(s, {:ward, cost, id}, spell, nil) do
    case Enum.find(s.stack, &(&1.id == id)) do
      nil -> s
      target -> apply_effect(s, {:counter_unless_pays, cost, nil}, spell, {:spell, target.id})
    end
  end

  defp apply_effect(s, {:skip_untap, _}, _spell, {:permanent, id}),
    do: State.update_permanent(s, id, &%{&1 | skip_untap: true})

  # 701.24: into its owner's library, then shuffled (a token ceases to exist, 111.8).
  defp apply_effect(s, {:shuffle_library, _}, _spell, {:player, p}),
    do: State.shuffle_library(s, p)

  defp apply_effect(s, {:shuffle_into_library, _} = effect, _spell, {:card, id}),
    do: apply_effect(s, effect, nil, {:card, graveyard_owner(s, id), id})

  defp apply_effect(s, {:shuffle_into_library, _}, _spell, {:card, owner, id}) do
    {_, s} = State.move(s, owner, :graveyard, id, :library)
    State.shuffle_library(s, owner)
  end

  defp apply_effect(s, {:shuffle_into_library, _}, _spell, {:spell, id}) do
    object = Enum.find(s.stack, &(&1.id == id))
    s |> leave_stack(object, :library) |> State.shuffle_library(object.owner)
  end

  defp apply_effect(s, {:shuffle_into_library, _}, _spell, {:permanent, id}) do
    o = State.permanent(s, id)
    {_, s} = State.leave_battlefield(s, o, :library)
    State.shuffle_library(s, o.owner)
  end

  # Only a permanent with a spell face to copy can be prepared.
  defp apply_effect(s, {:prepare, _}, _spell, {:permanent, id}) do
    case State.permanent(s, id) do
      %{card: %{spell_face: {:prepare, _}}} ->
        State.update_permanent(s, id, &%{&1 | prepared: true})

      _ ->
        s
    end
  end

  # 701.3a: one target attached to the other, if both are still legal and it can be.
  defp apply_effect(s, {:attach_between, _, j}, spell, {:permanent, id}) do
    with {:permanent, host} = target <- Enum.at(spell.targets, j),
         true <- legal_target?(s, spell, j, target) and host != id do
      s |> State.set_attached(id, host) |> State.event({:attach, id, host})
    else
      _ -> s
    end
  end

  # 712.14a: the resolving spell is exiled, and its card enters with its other face up.
  defp apply_effect(s, {:enter_transformed, counters}, spell, nil) do
    if Enum.any?(s.stack, &(&1.id == spell.id)) and not spell.copy and spell.card.back != nil do
      face = Card.other_face(spell.card)
      {exiled, s} = State.move(s, spell.owner, :stack, spell.id, :exile)

      s
      |> State.put_onto_battlefield(spell.owner, :exile, exiled.id,
        face: face,
        counters: counters
      )
      |> elem(1)
    else
      s
    end
  end

  # 701.3a: one of these permanents attached to one of those, their controller's choice of both.
  defp apply_effect(s, {:attach_one, what, host}, spell, nil) do
    pairs =
      for a <- every(s, what, spell),
          b <- every(s, host, spell),
          a.id != b.id,
          do: {a.id, b.id}

    if pairs == [],
      do: s,
      else: {:choice, {:choose_quality, spell.controller, pairs, {:attach_pair, :chosen}}}
  end

  defp apply_effect(s, {:attach_pair, {id, host}}, _spell, nil),
    do: s |> State.set_attached(id, host) |> State.event({:attach, id, host})

  defp apply_effect(s, {:unattach_when_lost, _}, spell, {:permanent, id}),
    do: State.add_effect(s, id, %{lost_by: {spell.controller, s.turn}, until: :indefinite})

  # The cards each player's library lost to exile: the controller may play their own, and each other
  # with lesser mana value than it.
  defp apply_effect(s, {:may_play_outvalued}, spell, nil) do
    p = spell.controller
    exiled = exiled_since(s, spell)

    value = fn {owner, id} ->
      Enum.find_value(State.player(s, owner).exile, &(&1.id == id && Card.mana_value(&1.card)))
    end

    {own, others} = Enum.split_with(exiled, fn {owner, _} -> owner == p end)

    with [mine | _] <- own, most when most != nil <- value.(mine) do
      for {_, id} = card <- own ++ others,
          n = value.(card),
          card in own or n < most,
          reduce: s do
        s -> State.may_play(s, p, id, s.turn, :play, :free)
      end
    else
      _ -> s
    end
  end

  defp apply_effect(s, {:remember_chosen, _}, spell, {:permanent, id}) do
    if State.permanent(s, spell.ability.source),
      do: State.update_permanent(s, spell.ability.source, &%{&1 | chosen_permanent: id}),
      else: s
  end

  # The ability's source is the card its cost exiled.
  defp apply_effect(s, {:grant_while_exiled, abilities, _}, spell, {:permanent, id}) do
    if match?({_, :exile}, State.locate(s, spell.ability.source)),
      do:
        State.add_effect(
          s,
          id,
          Map.merge(abilities, %{quoted: true, until: {:cast_from_exile, spell.ability.source}})
        ),
      else: s
  end

  defp apply_effect(s, {:may_cast_source_from_exile}, spell, nil) do
    case State.locate(s, spell.ability.source) do
      {_owner, :exile} ->
        State.may_play(s, spell.controller, spell.ability.source, :exiled, :cast)

      _ ->
        s
    end
  end

  # "It's an Aura enchantment with ...": what it is on the battlefield; its printed card again
  # anywhere else (`Card.retyped`).
  defp apply_effect(s, {:return_as_aura, becomes}, _spell, {:card, owner, id}) do
    card = Enum.find(State.player(s, owner).graveyard, &(&1.id == id)).card

    aura =
      Map.merge(
        %{
          card
          | power: nil,
            toughness: nil,
            keywords: [],
            abilities: [],
            triggers: [],
            statics: []
        },
        becomes
      )

    s
    |> State.put_onto_battlefield(owner, :graveyard, id,
      face: aura,
      with: &%{&1 | card: %{&1.card | retyped: true}}
    )
    |> elem(1)
  end

  # 701.16a: the cards looked at are shown to all.
  defp apply_effect(s, {:reveal_looked}, _spell, {:player, p}),
    do: Enum.reduce(them(s, p), s, &State.event(&2, {:reveal, p, &1.card.name, :library}))

  defp apply_effect(s, {:remove_all_counters, _}, _spell, {:permanent, id}) do
    for {kind, n} <- State.permanent(s, id).counters, n > 0, reduce: s do
      s -> Doppelgang.Activation.remove_counters(s, id, kind, n)
    end
  end

  # 611.2b: nothing if the source has left by now.
  defp apply_effect(s, {:grant_while_source, keywords, _}, spell, {:permanent, id}) do
    source = spell.ability && spell.ability.source

    if State.permanent(s, source),
      do: State.add_effect(s, id, %{keywords: keywords, until: {:leaves, source}}),
      else: s
  end

  # 303.4i: an Aura card that can't be attached to it stays in the graveyard.
  defp apply_effect(s, {:return_source_attached, _}, spell, {:permanent, id}) do
    p = spell.controller
    source = spell.ability.source
    card = Enum.find(State.player(s, p).graveyard, &(&1.id == source))

    if card != nil and attachable?(s, card.card, State.permanent(s, id), p),
      do: return_to_battlefield(s, p, source, attached: true, with: &%{&1 | attached_to: id}),
      else: s
  end

  # "Put it from your graveyard onto the battlefield tapped": the card just discarded, if it's a
  # land.
  defp apply_effect(s, {:return_discarded, kind, how}, spell, {:player, p}) do
    with {:discard, ^p, _, id} <-
           Enum.find(events_of(s, spell), &match?({:discard, ^p, _, _}, &1)),
         %{card: card} <- Enum.find(State.player(s, p).graveyard, &(&1.id == id)),
         true <- kind in card.types do
      return_to_battlefield(s, p, id, entering(spell, how))
    else
      _ -> s
    end
  end

  # 701.47: the Army the latest amassing put its counters on.
  defp apply_effect(s, {:attach_to_army}, spell, {:permanent, source}) do
    with {:amassed, army} <- Enum.find(events_of(s, spell), &match?({:amassed, _}, &1)),
         %{} <- State.permanent(s, army) do
      s |> State.set_attached(source, army) |> State.event({:attach, source, army})
    else
      _ -> s
    end
  end

  # "When you do, attach it to target creature you control": the token, known as the reflexive
  # ability is made (`as_made/3`).
  defp apply_effect(s, {:attach_tokens, ids, _}, _spell, {:permanent, id}) do
    for token <- ids, State.permanent(s, token) != nil, reduce: s do
      s -> s |> State.set_attached(token, id) |> State.event({:attach, token, id})
    end
  end

  # "Put a random creature card from among them onto the battlefield."
  defp apply_effect(s, {:put_random, _from, kind, to}, spell, {:player, p}) do
    case from_among(s, p, [kind]) do
      [] ->
        s

      ids ->
        {i, rng} = :rand.uniform_s(length(ids), s.rng)
        how = entering(spell, %{tapped: to == :battlefield_tapped})
        id = Enum.at(ids, i - 1)
        {_, s} = State.put_onto_battlefield(%{s | rng: rng}, p, :library, id, how)
        s
    end
  end

  # "Players can't cast spells this turn."
  defp apply_effect(s, {:nobody_casts}, _spell, nil) do
    for p <- s.order, reduce: s do
      s -> State.add_effect(s, nil, %{opponents_cant_cast: :spell, player: p})
    end
  end

  # "Its base power and toughness become equal to ~'s until end of turn."
  defp apply_effect(s, {:match_power_toughness, _}, spell, {:permanent, id}) do
    source = State.permanent(s, spell.ability.source) || s.last_known[spell.ability.source].object
    base = Characteristics.power_toughness(s, source)
    State.add_effect(s, id, %{base: base})
  end

  # "You have no maximum hand size until your next turn."
  defp apply_effect(s, {:has_until_next_turn, flag}, _spell, {:player, p}),
    do: State.add_effect(s, nil, %{player_flag: flag, player: p, until: {:next_turn, p}})

  # 614.1a: "until end of turn, if one or more counters would be put on a permanent you control,
  # that many plus one ... instead" (`Doppelgang.Events.replace/5`).
  defp apply_effect(s, {:counters_changed, change}, _spell, {:player, p}),
    do: State.add_effect(s, nil, %{counters_changed: change, player: p})

  # "Choose a counter on it. Put another counter of that kind on it."
  defp apply_effect(s, {:another_counter, i}, _spell, {:permanent, id}) do
    case for {kind, n} <- State.permanent(s, id).counters, n > 0, do: kind do
      [] -> s
      kinds -> {:then, [{:choose_quality, Enum.sort(kinds), {:put_counters, :chosen, 1, i}}]}
    end
  end

  defp apply_effect(s, {:attach_token_to_source}, spell, {:permanent, source}) do
    case just_created(s, spell) do
      [id | _] -> s |> State.set_attached(id, source) |> State.event({:attach, id, source})
      [] -> s
    end
  end

  defp apply_effect(s, {:has_this_turn, flag}, _spell, {:player, p}),
    do: State.add_effect(s, nil, %{player_flag: flag, player: p})

  # With two players, those who aren't the owner's opponents are the owner.
  # (The creature has left by now: as it last existed, 608.2h.)
  defp apply_effect(s, {:owner_cant_cast_namesakes, i, :your_next_turn}, spell, nil) do
    target = Enum.at(spell.targets, i)
    o = with({:permanent, id} <- target, do: known(s, id))
    other = o && Enum.find(s.order, &(&1 != o.owner))

    case o && target_name(s, target) do
      name when is_binary(name) ->
        State.add_effect(s, nil, %{
          opponents_cant_cast: {:spell, [{:named, name}]},
          player: other,
          until: {:next_turn, spell.controller}
        })

      _ ->
        s
    end
  end

  # 119.5: the player gains or loses what makes the difference.
  defp apply_effect(s, {:set_life, n, _}, _spell, {:player, p}) do
    case n - State.player(s, p).life do
      0 -> s
      more when more > 0 -> Doppelgang.Events.apply(s, {:gain_life, p, more})
      less -> Doppelgang.Events.apply(s, {:lose_life, p, -less})
    end
  end

  # 119.7: each player's life total becomes the other's (gaining or losing the difference, if both
  # can); how much the ability's controller lost is X.
  defp apply_effect(s, {:exchange_life, i}, spell, {:player, q}) do
    p = spell.controller
    {mine, theirs} = {State.player(s, p).life, State.player(s, q).life}
    s = apply_effect(s, {:set_life, theirs, i}, spell, {:player, p})
    s = apply_effect(s, {:set_life, mine, i}, spell, {:player, q})
    lost = max(mine - State.player(s, p).life, 0)
    {:counted, State.update_spell(s, spell.id, &%{&1 | x: lost})}
  end

  # 701.12g: the life total becomes the creature's power or toughness, which becomes what the life total was
  # (its base, 613.4b, with no end); nothing if the creature is gone.
  defp apply_effect(s, {:exchange_life_with, stat, i}, spell, {:player, q}) do
    case State.permanent(s, spell.ability.source) do
      nil ->
        s

      o ->
        life = State.player(s, q).life
        n = apply(Characteristics, stat, [s, o])
        base = if stat == :power, do: {life, nil}, else: {nil, life}

        s
        |> apply_effect({:set_life, n, i}, spell, {:player, q})
        |> State.add_effect(o.id, %{base: base, until: :indefinite})
    end
  end

  # 701.12: all the cards of one zone go to the other, and those there to the first, at once.
  defp apply_effect(s, {:exchange_zones, a, b}, _spell, {:player, p}) do
    ids = fn zone -> for o <- Map.fetch!(State.player(s, p), zone), do: o.id end

    move = fn ids, from, to, s ->
      Enum.reduce(ids, s, &elem(State.move(&2, p, from, &1, to), 1))
    end

    {in_a, in_b} = {ids.(a), ids.(b)}
    s = move.(in_a, a, b, s)
    move.(in_b, b, a, s)
  end

  # 615.1a, 615.6: for the rest of the turn, by whatever such creatures there are then.
  defp apply_effect(s, {:prevent_combat_damage, by}, _spell, nil),
    do: State.add_effect(s, nil, %{prevent_combat_by: by})

  # 122.5: if there's one to move.
  defp apply_effect(s, {:move_counter, kind, _}, spell, {:permanent, id}) do
    source = spell.ability.source

    case State.permanent(s, source) do
      %{counters: %{^kind => n}} when n > 0 and source != id ->
        s |> Doppelgang.Activation.remove_counters(source, kind, 1) |> add_counters(id, kind, 1)

      _ ->
        s
    end
  end

  # "Each player shuffles the cards from their hand into their library, then draws that many cards."
  defp apply_effect(s, {:redraw_hand, _}, spell, {:player, p} = player) do
    n = length(State.hand(s, p))

    s
    |> apply_effect({:zones_to_library, [:hand], :you}, spell, player)
    |> apply_effect({:draw, n, :you}, spell, player)
  end

  # 601.3e: the next card of a kind it plays this turn has flash (`Casting`).
  defp apply_effect(s, {:next_flash, filters}, _spell, {:player, p}),
    do: State.add_effect(s, nil, %{flash_for: [{:next, filters}], player: p})

  # 702.189a: firebending N, "add N {R}. Until end of combat, you don't lose this mana as steps
  # and phases end."
  defp apply_effect(s, {:firebend, n}, spell, {:player, p} = target) do
    mana = %{R: max(amount(s, spell, n), 0)}

    s
    |> apply_effect({:add_mana, mana}, spell, target)
    |> State.update_player(p, &%{&1 | combat_mana: Mana.add(&1.combat_mana, mana)})
    |> State.event({:bend, :firebend, p})
  end

  # What its controller has just done ("whenever you airbend").
  defp apply_effect(s, {:bent, kind}, _spell, {:player, p}), do: State.event(s, {:bend, kind, p})

  defp apply_effect(s, {:keep_mana, mana}, _spell, {:player, p}),
    do: State.update_player(s, p, &%{&1 | kept_mana: Mana.add(&1.kept_mana, mana)})

  # 613.4b: its base toughness stays what it is.
  defp apply_effect(s, {:set_base_power, n, _}, spell, {:permanent, id}) do
    {_, toughness} = Characteristics.base_power_toughness(s, State.permanent(s, id))
    become(s, spell, id, %{base: {n, toughness}})
  end

  # Each in turn chooses, then all of it is sacrificed at once (101.4).
  defp apply_effect(s, {:sacrifice_half, round, requirement, _}, spell, {:player, p}) do
    theirs = Enum.count(sacrificeable_one(s, spell, p, requirement))
    n = if round == :up, do: div(theirs + 1, 2), else: div(theirs, 2)

    if n == 0,
      do: s,
      else:
        {:choice, {:choose_each, p, {n, n}, their_own(requirement), [], [{:sacrifice, :each}]}}
  end

  # "You may pay any amount of life. If you do, ... that many": X is how much.
  defp apply_effect(_s, {:pay_any_life, effects}, _spell, {:player, p}),
    do: {:choice, {:pay_any_life, p, effects}}

  defp apply_effect(s, {:unprepare, _}, _spell, {:permanent, id}),
    do: State.update_permanent(s, id, &%{&1 | prepared: false})

  # Each permanent that fits deals damage equal to its power, all at once (120.3).
  defp apply_effect(s, {:bites, requirement, _}, spell, target) do
    dealt = for o <- every(s, requirement, spell), do: {o, target, Characteristics.power(s, o)}
    Damage.deal_all(s, dealt, :damage)
  end

  # Or that much damage each.
  defp apply_effect(s, {:bites, requirement, _, n}, spell, target),
    do: Damage.deal_all(s, for(o <- every(s, requirement, spell), do: {o, target, n}), :damage)

  defp apply_effect(s, {:bite_each_other, _}, _spell, {:permanent, id}) do
    o = State.permanent(s, id)
    n = Characteristics.power(s, o)

    dealt =
      for other <- Characteristics.creatures(s),
          other.id != id,
          do: {o, {:permanent, other.id}, n}

    Damage.deal_all(s, dealt, :damage)
  end

  # 725.1, 725.4: a player who has it already takes it again, too.
  defp apply_effect(s, {:take_initiative}, _spell, {:player, p}),
    do: %{s | initiative: p} |> State.event({:initiative, p})

  # 701.49: into the next room of the dungeon, which its player chooses if there are two; from
  # the last room the dungeon is completed, and another begun.
  defp apply_effect(s, {:venture}, _spell, {:player, p}), do: venture(s, p, :undercity)
  defp apply_effect(s, {:venture_dungeon}, _spell, {:player, p}), do: venture(s, p, :any)

  # 701.56a: "for each suspended card you own and each permanent you control with a time counter on
  # it, you may add or remove a time counter".
  defp apply_effect(s, {:time_travel}, _spell, {:player, p}) do
    timed? = &(Map.get(&1.counters, :time, 0) > 0)

    suspended =
      for o <- State.player(s, p).exile,
          timed?.(o),
          o.card.suspend != nil or o.suspended,
          do: o.id

    permanents = for o <- s.battlefield, o.controller == p, timed?.(o), do: o.id

    {:then,
     for(
       id <- suspended ++ permanents,
       do: {:choose_quality, [:remove, :add, :leave], {:time_counter, :chosen, id}}
     ), s}
  end

  defp apply_effect(s, {:time_counter, :leave, _id}, _spell, {:player, _}), do: s

  defp apply_effect(s, {:time_counter, how, id}, spell, {:player, p}) do
    case {how, State.permanent(s, id)} do
      {:remove, nil} ->
        time_passes(s, p, id)

      {:remove, _} ->
        apply_effect(s, {:remove_counters, :time, 1, id}, spell, {:permanent, id})

      {:add, nil} ->
        State.update_card(
          s,
          id,
          &%{&1 | counters: Map.update(&1.counters, :time, 1, fn n -> n + 1 end)}
        )

      {:add, _} ->
        add_counters(s, id, :time, 1)
    end
  end

  # One of the cards just milled, this turn (`Casting.milled/3`).
  defp apply_effect(s, {:may_cast_milled}, spell, {:player, p}) do
    ids = for o <- milled_since(s, spell), do: o.id
    State.add_effect(s, nil, %{milled_cast: ids, player: p})
  end

  # 506.4.
  defp apply_effect(s, {:remove_from_combat, _}, _spell, {:permanent, id}),
    do: State.remove_from_combat(s, id)

  defp apply_effect(s, {:more_loyalty, n, _}, _spell, {:permanent, id}),
    do: %{s | activated: List.duplicate({:loyalty_more, id}, n) ++ s.activated}

  # Any creature or player, chosen by its controller: opponents and theirs first.
  defp apply_effect(s, {:damage_creature_or_player, n}, _spell, {:player, p}) do
    creatures = for o <- Characteristics.creatures(s), do: {o.controller, {:permanent, o.id}}
    all = for(q <- s.order, do: {q, {:player, q}}) ++ creatures
    {own, theirs} = Enum.split_with(all, fn {q, _} -> q == p end)
    {:choice, {:damage_one_of, p, for({_, target} <- theirs ++ own, do: target), n}}
  end

  # The cards looked at stay on top, the library under them shuffled.
  defp apply_effect(s, {:shuffle_under_looked}, _spell, {:player, p}) do
    looked = them(s, p)
    rest = State.player(s, p).library -- looked

    s
    |> State.update_player(p, &%{&1 | library: rest})
    |> State.shuffle_library(p)
    |> State.update_player(p, &%{&1 | library: looked ++ &1.library, known_top: length(looked)})
  end

  defp apply_effect(s, {:attack_costs, n, :walkers}, _spell, {:player, p}) do
    effect = %{attack_costs: n, walkers: true, player: p, until: {:next_turn, p}}
    State.add_effect(s, nil, effect)
  end

  defp apply_effect(s, {:attack_costs, n}, _spell, {:player, p}) do
    State.add_effect(s, nil, %{attack_costs: n, player: p, until: {:next_turn, p}})
  end

  # A creature type its controller alone knows until it's revealed (`Doppelgang.View`).
  defp apply_effect(s, {:choose_secretly, kind}, spell, nil),
    do:
      State.update_permanent(s, spell.ability.source, &%{&1 | chosen_type: [kind], secret: true})

  # 701.59a. `:other`: the ability's source isn't evidence; `:x`: any amount, X from then on.
  defp apply_effect(_s, {:collect_evidence, n}, _spell, {:player, p}),
    do: {:choice, {:collect_evidence, p, n}}

  defp apply_effect(_s, {:collect_evidence, n, :other}, _spell, {:player, p}),
    do: {:choice, {:collect_evidence, p, n, :other}}

  # Each player who controls the most of these.
  defp apply_effect(s, {:as_each_with_most, {kind, filters}, effect}, _spell, nil) do
    count = fn p ->
      Enum.count(
        s.battlefield,
        &Target.matches?(s, &1, {kind, [{:controller, :you} | filters]}, p)
      )
    end

    most = s.order |> Enum.map(count) |> Enum.max()
    {:then, for(p <- apnap(s), count.(p) == most, do: {:as_player, p, effect})}
  end

  # 707.2: the source, or a target, is a copy of that card.
  defp apply_effect(s, {:becomes_card, which, except, until}, spell, {:card, id}) do
    becoming =
      case which do
        :source -> spell.ability.source
        i -> with {:permanent, id} <- Enum.at(spell.targets, i), do: id
      end

    with {owner, zone} <- State.locate(s, id),
         %{} = card <- Enum.find(Map.fetch!(State.player(s, owner), zone), &(&1.id == id)),
         %{} = o <- State.permanent(s, becoming) do
      before = if o.copy_until != nil, do: o.copied_over, else: o.card

      State.update_permanent(s, o.id, fn o ->
        except = Copy.exceptions(except, o, resolving_ability(s, o, spell))

        %{
          o
          | card: Copy.become(o, card.card, except),
            copy_until: until,
            copied_over: before,
            became: true
        }
      end)
    else
      _ -> s
    end
  end

  # What's done of each such card there is now.
  defp apply_effect(s, {:each_card_now, requirement, effect}, spell, nil) do
    for {:card, id} <- Target.candidates(s, requirement, spell.controller, nil), reduce: s do
      s -> apply_effect(s, effect, spell, {:card, id})
    end
  end

  # 607.2a: exiled for as long as the source's other ability says ("return the exiled cards").
  defp apply_effect(s, {:exile_linked, _}, spell, target) do
    seen = length(s.events)
    s = apply_effect(s, {:exile, 0}, spell, target)

    for {:exiled_card, owner, id} <- Enum.take(s.events, length(s.events) - seen),
        spell.ability != nil,
        {owner, id} not in (get_in(s.exiled_by, [spell.ability.source, :cards]) || []),
        reduce: s do
      s -> State.link_exile(s, spell.ability.source, owner, id, false)
    end
  end

  # 701.58a: creatures of theirs exiled in a face-down pile, and cloaked again: which is which only
  # they know.
  defp apply_effect(s, {:cloak_pile, requirement}, _spell, {:player, _p}),
    do: {:then, [{:each_chosen, {0, :any}, requirement, [{:into_pile, :each}]}, {:cloak_pile}], s}

  defp apply_effect(s, {:into_pile, _}, _spell, {:permanent, id}) do
    owner = State.permanent(s, id).owner
    {card, s} = State.leave_battlefield(s, State.permanent(s, id), :exile)
    if card.token, do: s, else: State.event(s, {:into_pile, owner, card.id})
  end

  defp apply_effect(s, {:cloak_pile}, spell, {:player, p}) do
    pile =
      for {:into_pile, owner, id} <- events_of(s, spell),
          o = in_exile(s, owner, id),
          o != nil,
          do: {owner, id}

    {pile, rng} = shuffled(pile, s.rng)

    for {owner, id} <- pile, reduce: %{s | rng: rng} do
      s -> manifest(s, owner, id, :cloak, :exile, p)
    end
  end

  # "You may put a creature card exiled this way onto the battlefield."
  defp apply_effect(s, {:put_exiled_this_way, types}, spell, {:player, p}) do
    case for o <- cards_exiled_this_way(s, spell, types), do: o.id do
      [] -> s
      ids -> {:choice, {:graveyard_take, p, ids, {{1, 1}, :battlefield}}}
    end
  end

  # The creatures targeted from the `from`th on deal damage equal to their power to that target, all
  # at once (120.3).
  defp apply_effect(s, {:bites_together, from, to}, spell, nil) do
    with {:permanent, _} = victim <- Enum.at(spell.targets, to),
         true <- legal_target?(s, spell, to, victim) do
      dealt =
        for {{:permanent, id} = target, i} <- Enum.with_index(spell.targets),
            i >= from,
            legal_target?(s, spell, i, target),
            uniq: true,
            do:
              {State.permanent(s, id), victim,
               max(Characteristics.power(s, State.permanent(s, id)), 0)}

      Damage.deal_all(s, dealt, :damage)
    else
      _ -> s
    end
  end

  # 701.12: control of the targets from the `from`th on, to that target player.
  defp apply_effect(s, {:give_control, i, from}, spell, nil) do
    {:player, p} = Enum.at(spell.targets, i)

    for {{:permanent, id} = target, k} <- Enum.with_index(spell.targets),
        k >= from,
        legal_target?(s, spell, k, target),
        reduce: s do
      s -> apply_effect(s, {:take_control, k}, %{spell | controller: p}, {:permanent, id})
    end
  end

  # A card targeted in exile, to its owner's hand or the bottom of their library.
  defp apply_effect(s, {:exiled_target_to, _, to}, _spell, {:card, id}) do
    case State.locate(s, id) do
      {owner, :exile} when to == :hand -> s |> State.move(owner, :exile, id, :hand) |> elem(1)
      {owner, :exile} -> s |> State.move(owner, :exile, id, :library, :bottom) |> elem(1)
      _ -> s
    end
  end

  defp apply_effect(s, {:exiled_target_to, i, to}, spell, {:card, _owner, id}),
    do: apply_effect(s, {:exiled_target_to, i, to}, spell, {:card, id})

  # 615: whatever creatures would deal to them and their creatures.
  defp apply_effect(s, {:shield_from_creatures}, spell, nil),
    do: State.add_effect(s, nil, %{guard_from: :creatures, player: spell.controller})

  # "Loses all other abilities", for good: those it has now.
  defp apply_effect(s, {:loses_printed, _}, _spell, {:permanent, id}) do
    State.update_permanent(s, id, fn %{card: card} = o ->
      %{o | card: %{Card.without_abilities(card) | original: card.original || card}}
    end)
  end

  # The player an Aura is on, or was as it last existed.
  defp apply_effect(s, {:as_enchanted_player, effect}, spell, nil) do
    case known(s, spell.ability.source) do
      %{attached_to: {:player, p}} -> {:then, [{:as_player, p, effect}]}
      _ -> s
    end
  end

  # 509.1c: "blocks that creature this combat if able".
  defp apply_effect(s, {:must_block, _, :subject}, spell, {:permanent, id}),
    do: State.add_effect(s, id, %{must_block: spell.ability.subject})

  defp apply_effect(s, {:must_block, _, whom}, spell, {:permanent, id}) do
    for {:permanent, attacker} <- shield_side(s, spell, [whom]), reduce: s do
      s -> State.add_effect(s, id, %{must_block: attacker})
    end
  end

  # 701.60.
  defp apply_effect(s, {:suspect, _}, _spell, {:permanent, id}), do: State.suspect(s, id)
  defp apply_effect(s, {:unsuspect, _}, _spell, {:permanent, id}), do: State.unsuspect(s, id)

  # 702.169b: a Case that's solved stays solved.
  defp apply_effect(s, {:become_solved, _}, _spell, {:permanent, id}),
    do: s |> State.update_permanent(id, &%{&1 | solved: true}) |> State.event({:solved, id})

  # 702.99a-c: the card is exiled as the spell leaves the stack, and for as long as it's there the
  # creature has "whenever this creature deals combat damage to a player, you may cast a copy of the
  # encoded card without paying its mana cost". (A copy of the spell has no card.)
  defp apply_effect(s, {:encode, _}, %{copy: true}, _creature), do: s

  defp apply_effect(s, {:encode, _}, spell, {:permanent, id}) do
    trigger = %{
      when: {:deals_damage, :self, %{damage: :combat, to: :player}},
      targets: [],
      effects: [{:cast_paradigm, spell.card.name}]
    }

    s
    |> State.update_spell(spell.id, &%{&1 | then_exile: true})
    |> State.add_effect(id, %{triggers: [trigger], until: :indefinite})
  end

  # 702.154a: as it attacks, a nonattacking creature that could be tapped for a cost, tapped to add
  # its power to the attacker's.
  defp apply_effect(s, {:enlist}, _spell, {:permanent, id}) do
    ids =
      for o <- Characteristics.creatures(s),
          o.controller == State.permanent(s, id).controller,
          o.id != id and not o.tapped and o.id not in s.attackers,
          not Doppelgang.Activation.sick?(s, o),
          do: o.id

    if ids == [],
      do: s,
      else: {:then, [{:each_chosen, {0, 1}, {:creature, [{:ids, ids}]}, [{:enlisted, :each}]}], s}
  end

  defp apply_effect(s, {:enlisted, _}, spell, {:permanent, id}) do
    power = Characteristics.power(s, State.permanent(s, id))
    s = State.tap(s, id)
    source = spell.ability.source

    if State.permanent(s, source),
      do: apply_effect(s, {:pump, power, 0, :source}, spell, {:permanent, source}),
      else: s
  end

  # 702.112a: if it isn't renowned, N +1/+1 counters, and it becomes renowned.
  defp apply_effect(s, {:renown, n}, _spell, {:permanent, id}) do
    if State.permanent(s, id).renowned do
      s
    else
      s
      |> add_counters(id, :p1p1, n)
      |> State.update_permanent(id, &%{&1 | renowned: true})
      |> State.event({:becomes_renowned, id})
    end
  end

  # 731.1.
  defp apply_effect(s, {:becomes_day, now}, _spell, nil), do: Doppelgang.DayNight.set(s, now)

  defp apply_effect(s, {:become_monarch, _}, spell, target),
    do: apply_effect(s, {:become_monarch}, spell, target)

  # 724.1, 724.3: a player who becomes the monarch takes it from whoever was.
  defp apply_effect(s, {:become_monarch}, _spell, {:player, p}),
    do: %{s | monarch: p} |> State.event({:monarch, p})

  # 701.26a: to tap a permanent, turn it sideways.
  defp apply_effect(s, {:tap, _}, spell, {:permanent, id}) do
    by? = match?(%{tapped: false}, State.permanent(s, id))
    s = s |> State.tap(id) |> State.event({:tap, id})
    if by?, do: State.event(s, {:tapped_by, spell.controller, id}), else: s
  end

  defp apply_effect(s, {:gain_life_equal_to, stat, _}, _spell, {:permanent, id}) do
    object = State.permanent(s, id)
    n = max(apply(Characteristics, stat, [s, object]), 0)

    Doppelgang.Events.apply(s, {:gain_life, object.controller, n})
  end

  # "Destroy all creatures", "untap all lands you control", "put a +1/+1 counter on each
  # other creature you control", "creatures you control get +1/+1 and gain trample until
  # end of turn", "~ deals 2 damage to each creature and each player": `actions` (effects
  # on one object, their target `:each`) on every object that fits the requirement. Which
  # objects is worked out once, as it resolves (608.2c, 611.2c: not those that come
  # later); damage is dealt to all of them at once (120.3), the rest done to each in turn
  # within the one instruction (608.2c; 101.4 for choices, which these don't need).
  # 611.2c: "creatures target player controls can't block this turn" changes no creature's
  # characteristics, so it's a rule for the turn: those that come later can't block either.
  defp apply_effect(s, {:each, requirement, [{:grant, [:cant_block], :each}]}, spell, nil) do
    State.add_effect(s, nil, %{
      cant_block: with_targets(requirement, spell, s),
      player: spell.controller
    })
  end

  defp apply_effect(s, {:each, requirement, actions}, spell, nil) do
    objects = each_object(s, with_targets(requirement, spell, s), spell)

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

              {:card, _} ->
                apply_effect(s, action, spell, object)
            end
        end
    end
  end

  # 707.2: tokens that are copies of an object, as it is now or as it last existed on the
  # battlefield (608.2h); none if it was never there or a target was illegal.
  # `:each`: of each permanent the actions are done to ("for each token you control that
  # entered this turn, create a token that's a copy of it").
  # "For each creature card in your graveyard, create a token that's a copy of it."
  defp apply_effect(s, {:create_copies, n, :each, except, _to}, spell, {:card, id}) do
    with {owner, zone} <- State.locate(s, id),
         %{card: card} <- Enum.find(Map.fetch!(State.player(s, owner), zone), &(&1.id == id)) do
      copy = Copy.of(card, except)
      create_tokens(s, spell.controller, n, copy.name, false, spell, copy)
    else
      _ -> s
    end
  end

  defp apply_effect(s, {:create_copies, n, :each, except, to}, spell, {:permanent, id}),
    do:
      apply_effect(
        s,
        {:create_copies, n, {:object, id}, except, to},
        spell,
        {:player, spell.controller}
      )

  # "Copies of each of X target permanents": of each target from the `i`th on.
  defp apply_effect(s, {:create_copies, n, {:each_from, i}, except, to}, spell, player) do
    spell.targets
    |> Enum.with_index()
    |> Enum.drop(i)
    |> Enum.reduce(s, fn {target, k}, s ->
      if target != nil and legal_target?(s, spell, k, target),
        do: apply_effect(s, {:create_copies, n, k, except, to}, spell, player),
        else: s
    end)
  end

  # "For each creature card exiled this way, create a token that's a copy of it."
  defp apply_effect(
         s,
         {:create_copies, n, {:each_exiled, types}, except, to},
         spell,
         {:player, p}
       ) do
    for card <- cards_exiled_this_way(s, spell, types), reduce: s do
      s ->
        copy = Copy.of(card.card, except)
        create_tokens(s, p, n, copy.name, to != nil, spell, copy)
    end
  end

  defp apply_effect(s, {:create_copies, n, what, except, to}, spell, {:player, p}) do
    case copied(s, spell, what) do
      nil ->
        s

      card ->
        copy = Copy.of(card, except)
        first = s.next_id
        s = create_tokens(s, p, n, copy.name, to != nil, spell, copy)
        if to == :attacking, do: attack_with(s, p, created(s, first)), else: s
    end
  end

  # "Tap X untapped Myr you control", "sacrifice any number of other creatures": the
  # controller chooses which as it resolves (608.2c), then they're acted on.
  # Another player's choice ("target opponent exiles a creature they control").
  defp apply_effect(s, {:each_chosen, count, requirement, actions}, spell, {:player, p}) do
    if choosable(s, spell, p, requirement) == [],
      do: s,
      else: {:choice, {:choose_each, p, count, requirement, [], actions}}
  end

  defp apply_effect(s, {:each_chosen, count, requirement, actions}, spell, nil) do
    if choosable(s, spell, spell.controller, requirement) == [],
      do: State.update_spell(s, spell.id, &%{&1 | x: 0}),
      else: {:choice, {:choose_each, spell.controller, count, requirement, [], actions}}
  end

  # Another player's choice, among what's theirs.
  defp apply_effect(s, {:each_chosen, count, requirement, actions, _who}, spell, {:player, p}) do
    if choosable(s, spell, p, requirement) == [],
      do: s,
      else: {:choice, {:choose_each, p, count, requirement, [], actions}}
  end

  # 608.2d: what a player chooses is marked for what's done next, with it or with the rest: as many as they
  # have, if that's fewer.
  defp apply_effect(s, {:pick_some, {least, _} = count, requirement, _who}, spell, {:player, p}) do
    case choosable(s, spell, p, requirement) do
      there when length(there) <= least ->
        Enum.reduce(there, s, &State.event(&2, {:picked, &1.id}))

      _ ->
        {:choice, {:choose_each, p, count, requirement, [], [{:pick, :each}]}}
    end
  end

  defp apply_effect(s, {:pick, _}, _spell, {:permanent, id}), do: State.event(s, {:picked, id})
  defp apply_effect(s, {:pick, _}, _spell, {:card, id}), do: State.event(s, {:picked, id})

  defp apply_effect(s, {:pick_rest, requirement, actions, whose}, spell, nil) do
    {:ids, picked} = amounts(s, spell, {:ids, :picked})

    left =
      for who <- whose,
          p = who(s, spell, who),
          do: {p, for(o <- choosable(s, spell, p, requirement), o.id not in picked, do: o.id)}

    case actions do
      # 701.21a: each sacrifices their own.
      [{:sacrifice, :each} = action] ->
        for {p, ids} <- left, id <- ids, reduce: s do
          s -> apply_effect(s, action, %{spell | controller: p}, {:permanent, id})
        end

      _ ->
        ids = {:ids, Enum.flat_map(left, &elem(&1, 1))}

        rest =
          if elem(requirement, 0) == :card_in_your_graveyard,
            do: {:card_in_a_graveyard, :any, [ids]},
            else: {:permanent, [ids]}

        {:then, [{:each, rest, actions}], s}
    end
  end

  # An opponent chooses one of the cards revealed (`{:revealed_put, ...}` then says where it and the others go).
  defp apply_effect(s, {:revealed_pick, filters}, spell, {:player, p}) do
    ids = for {_, o} <- revealed_cards(s, spell, :all), do: o.id

    fitting =
      for {_, o} <- revealed_cards(s, spell, :all),
          Enum.all?(filters, &Target.card_holds?(o.card, &1)),
          do: o.id

    case fitting do
      [] -> State.event(s, {:revealed_sorted, p, [], ids})
      [one] -> picked(s, p, one, [], {:found, ids})
      fitting -> {:choice, {:opponent_picks, who_else(s, p), p, fitting, {:found, ids}}}
    end
  end

  # An opponent separates them into two piles, and their owner chooses one.
  defp apply_effect(s, {:revealed_piles, :opponent}, spell, {:player, p}) do
    case for {_, o} <- revealed_cards(s, spell, :all), do: o.id do
      [] -> s
      ids -> {:choice, {:separate_piles, p, ids, who_else(s, p), :found}}
    end
  end

  # 701.53a: incubate N, an Incubator token with N +1/+1 counters on it.
  defp apply_effect(s, {:incubate, n}, spell, {:player, p}) do
    first = s.next_id
    s = create_tokens(s, p, 1, "Incubator", false, spell)
    Enum.reduce(created(s, first), s, &add_counters(&2, &1, :p1p1, n))
  end

  # 111.1: tokens are created on the battlefield under the spell controller's control.
  defp apply_effect(s, {:create_tokens, n, name}, spell, {:player, p}),
    do: create_tokens(s, p, n, name, false, spell)

  defp apply_effect(s, {:create_tokens, n, name, _who}, spell, {:player, p}),
    do: create_tokens(s, p, n, name, false, spell)

  # "Create X tapped tokens": they enter the battlefield tapped.
  defp apply_effect(s, {:create_tapped_tokens, n, name, _who}, spell, {:player, p}),
    do: create_tokens(s, p, n, name, true, spell)

  defp apply_effect(s, {:create_tapped_tokens, n, name}, spell, {:player, p}),
    do: create_tokens(s, p, n, name, true, spell)

  defp apply_effect(s, {:get_energy, n, _}, _spell, {:player, p}) do
    n = more_energy(s, p, n)
    s |> State.update_player(p, &%{&1 | energy: &1.energy + n}) |> State.event({:energy, p, n})
  end

  defp apply_effect(s, {:next_spell_has, keyword}, spell, nil),
    do: State.add_effect(s, nil, %{next_spell_has: keyword, player: spell.controller})

  # The card the ability is of, from its owner's graveyard, if it's still there.
  defp apply_effect(s, {:exile_source_card}, spell, nil) do
    p = spell.controller
    id = spell.ability.source

    if Enum.any?(State.player(s, p).graveyard, &(&1.id == id)),
      do: s |> State.move(p, :graveyard, id, :exile) |> elem(1),
      else: s
  end

  # What X is from here on in this spell or ability.
  defp apply_effect(s, {:set_x, n}, spell, nil),
    do: {:counted, State.update_spell(s, spell.id, &%{&1 | x: n})}

  # 107.14: with another cost, one after the other.
  defp apply_effect(s, {:pay_energy, n}, _spell, {:player, p}), do: pay_energy(s, p, n)

  # 101.2: one player, this turn (the effect is of the other's, whose opponents can't).
  defp apply_effect(s, {:player_cant_cast, requirement, _}, _spell, {:player, p}),
    do:
      State.add_effect(s, nil, %{
        opponents_cant_cast: requirement,
        player: State.next_player(s, p)
      })

  defp apply_effect(_s, {:pay_any_energy, effect}, spell, nil),
    do: {:choice, {:pay_any_energy, spell.controller, effect}}

  # A card put onto the battlefield from whichever graveyard (or exile) it's in, under the
  # control of the spell's or ability's controller. It enters with its counters (614.1c; X is
  # 0, 107.3). `how` (`Doppelgang.Oracle.Effect`'s `onto`): tapped, with counters, or under its
  # owner's control (400.3).
  defp apply_effect(s, {:return_to_battlefield, i}, spell, card),
    do: apply_effect(s, {:return_to_battlefield, i, %{}}, spell, card)

  defp apply_effect(s, {:return_to_battlefield, i, how}, spell, {:card, _owner, id}),
    do: apply_effect(s, {:return_to_battlefield, i, how}, spell, {:card, id})

  defp apply_effect(s, {:return_to_battlefield, _, how}, spell, {:card, id}) do
    p = if how[:owner], do: nil, else: spell.controller

    # 508.4: "tapped and attacking".
    if how[:attacking] do
      case returned_to_battlefield(s, p, id, entering(spell, how)) do
        {nil, s} -> s
        {o, s} -> attack_with(s, o.controller, [o.id])
      end
    else
      return_to_battlefield(s, p, id, entering(spell, how))
    end
  end

  # A player sacrifices one target and returns the other from their graveyard, at once, if both
  # are still legal (608.2b).
  defp apply_effect(s, {:trade, i, j}, spell, nil) do
    [{:permanent, id}, {:card, card}] =
      targets = [Enum.at(spell.targets, i), Enum.at(spell.targets, j)]

    if Enum.all?(Enum.zip(targets, [i, j]), fn {t, k} -> legal_target?(s, spell, k, t) end) and
         State.permanent(s, id).controller == graveyard_owner(s, card) do
      o = State.permanent(s, id)
      s |> State.sacrifice(o.controller, o) |> return_to_battlefield(o.controller, card)
    else
      s
    end
  end

  # "{4}: Put ~ from your hand onto the battlefield", if it's still there.
  defp apply_effect(s, {:put_source_from_hand}, spell, nil) do
    p = spell.controller
    id = spell.ability.source

    if Enum.any?(State.hand(s, p), &(&1.id == id)),
      do: s |> State.put_onto_battlefield(p, :hand, id) |> elem(1),
      else: s
  end

  # The same, attached to what the ability's source (an Aura) is attached to.
  defp apply_effect(s, {:return_to_battlefield_attached, _}, spell, {:card, id}) do
    source = spell.ability.source

    # What the source is attached to, or was as it left the battlefield (608.2h).
    aura =
      State.permanent(s, source) || with(%{object: object} <- s.last_known[source], do: object)

    host = aura && State.permanent(s, aura.attached_to)
    {owner, zone} = State.locate(s, id)
    card = Enum.find(Map.fetch!(State.player(s, owner), zone), &(&1.id == id)).card

    if host && attachable?(s, card, host, spell.controller),
      do:
        return_to_battlefield(s, spell.controller, id,
          attached: true,
          with: &%{&1 | attached_to: host.id}
        ),
      else: s
  end

  # 702.49a: ninjutsu puts the card onto the battlefield from its owner's hand, tapped and
  # attacking, if it's still there.
  defp apply_effect(s, {:ninjutsu}, spell, nil) do
    p = spell.controller
    id = spell.ability.source

    if Enum.any?(State.hand(s, p), &(&1.id == id)) do
      case State.put_onto_battlefield(s, p, :hand, id, tapped: true) do
        {nil, s} -> s
        {o, s} -> enter_attacking(s, o.id, spell.returned_attacking)
      end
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

  # 702.62a: a time counter off the suspended card; with the last gone, its owner may cast it
  # without paying its mana cost (it has haste if it's a creature).
  defp apply_effect(s, {:suspend_tick}, spell, nil) do
    time_passes(s, spell.controller, spell.ability.source)
  end

  # 715.3: its owner may cast the card as its Adventure from their graveyard, until the end
  # of their next turn (`may_cast: {:adventure, turn}`).
  defp apply_effect(s, {:graveyard_adventure, _}, _spell, {:card, owner, id}) do
    turn = State.next_turn_of(s, owner)

    State.update_player(s, owner, fn player ->
      graveyard =
        for o <- player.graveyard,
            do: if(o.id == id, do: %{o | may_cast: {:adventure, turn}}, else: o)

      %{player | graveyard: graveyard}
    end)
  end

  # 702.35a: madness, "when this card is exiled this way, its owner may cast it by paying
  # [cost] rather than paying its mana cost. If that player doesn't, they put this card
  # into their graveyard."
  defp apply_effect(s, {:madness, id}, spell, {:player, p}) do
    case Enum.find(State.player(s, p).exile, &(&1.id == id)) do
      nil ->
        s

      card ->
        if cast_methods(s, p, card, :madness) != [],
          do:
            {:choice,
             {:may, p, [{:cast_card, {:card, id}, :madness}], [], [{:exiled_to_graveyard, id}]}},
          else: apply_effect(s, {:exiled_to_graveyard, id}, spell, {:player, p})
    end
  end

  defp apply_effect(s, {:exiled_to_graveyard, id}, _spell, {:player, p}) do
    case Enum.find(State.player(s, p).exile, &(&1.id == id)) do
      nil -> s
      _ -> s |> State.move(p, :exile, id, :graveyard) |> elem(1)
    end
  end

  # 702.85a: cascade, "exile cards from the top of your library until you exile a nonland
  # card whose mana value is less than this spell's mana value. You may cast that card
  # without paying its mana cost [...]. Then put all cards exiled this way that weren't cast
  # on the bottom of your library in a random order." The cards passed over go to the
  # bottom at once (nothing sees them in exile); the one found goes under them if it isn't
  # cast.
  defp apply_effect(s, {:cascade}, spell, {:player, p}) do
    n = Card.mana_value(spell.card)
    cascade(s, spell, p, [not_type: :land], n, {:max_mana_value, n - 1, :free})
  end

  # The same of a card of a kind with lesser mana value than the spell that was cast ("until
  # you exile a legendary nonland card with lesser mana value. You may cast that card without
  # paying its mana cost. Put the rest on the bottom of your library in a random order").
  defp apply_effect(s, {:cascade, filters, than}, spell, {:player, p}),
    do: cascade(s, spell, p, filters, amount(s, spell, than), :free)

  # 702.60a: reveal the top N cards; any number of spells with the same name as the one that
  # has ripple may be cast free from among them, and the rest go on the bottom in a random
  # order.
  defp apply_effect(s, {:ripple, n}, spell, {:player, p}) do
    top = Enum.take(State.player(s, p).library, n)
    ids = for o <- top, do: o.id
    same = for o <- top, o.card.name == spell.card.name, not Card.land?(o.card), do: o.id

    {:then, [{:cast_among, {:revealed, same}, :any, :free}, {:bottom_random, ids}],
     State.event(s, {:ripple, p, length(top)})}
  end

  # Those of the cards `ids` still in the library, on its bottom in a random order.
  defp apply_effect(s, {:bottom_random, ids}, _spell, {:player, p}) do
    {ids, rng} = shuffled(for(o <- State.player(s, p).library, o.id in ids, do: o.id), s.rng)
    to_bottom(%{s | rng: rng}, p, ids)
  end

  # Those of the cards exiled as it resolves that are still in exile, each to its owner's zone.
  defp apply_effect(s, {:rest_exiled, kind, to}, spell, {:player, _p}) do
    cards =
      for {:exiled_card, owner, id} <- exiled_cards(s, spell, {:this_way, kind}), do: {owner, id}

    {cards, rng} = if to == :bottom_random, do: shuffled(cards, s.rng), else: {cards, s.rng}

    Enum.reduce(cards, %{s | rng: rng}, fn {owner, id}, s ->
      moved =
        case to do
          :bottom_random -> State.move(s, owner, :exile, id, :library, :bottom)
          to -> State.move(s, owner, :exile, id, to)
        end

      elem(moved, 1)
    end)
  end

  defp apply_effect(s, {:exiled_to_bottom, id}, _spell, {:player, p}) do
    case Enum.find(State.player(s, p).exile, &(&1.id == id)) do
      nil -> s
      _ -> s |> State.move(p, :exile, id, :library, :bottom) |> elem(1)
    end
  end

  # One of the cards in their graveyard, of their choice.
  defp apply_effect(s, {:cast_card, {from, filters}, pay}, spell, _target)
       when from in [
              :from_graveyard,
              :from_hand,
              :from_library_top,
              :exiled_with_source,
              :from_their_graveyard
            ] do
    case castable_from(s, spell, from, filters, pay) do
      [] -> s
      choices -> {:choice, {:choose_to_cast, spell.controller, choices, pay}}
    end
  end

  # (Within another instruction.)
  defp apply_effect(s, {:cast_card, which, pay}, spell, target) do
    case castable_card(s, spell, which, pay, target) do
      nil -> s
      {id, _methods} -> {:then, [{:cast_card, {:card, id}, pay}]}
    end
  end

  # 701.57a: discover N: exile cards from the top of the library until a nonland card with
  # mana value N or less; cast it without paying its mana cost or put it into the hand; the
  # rest go on the bottom in a random order.
  defp apply_effect(s, {:discover, n}, spell, {:player, p}) do
    {found, exiled, s} = discover_exile(s, p, n, [])
    {exiled, rng} = shuffled(exiled, s.rng)

    s =
      Enum.reduce(exiled, %{s | rng: rng}, fn id, s ->
        s |> State.move(p, :exile, id, :library, :bottom) |> elem(1)
      end)
      |> State.event({:discover, p, n})

    s =
      if found do
        card = Enum.find(State.player(s, p).exile, &(&1.id == found))
        State.event(s, {:discovered, p, found, Card.mana_value(card.card)})
      else
        s
      end

    case found do
      nil ->
        s

      id ->
        cast = {:cast_card, {:card, id}, {:max_mana_value, n, :free}}

        if possible?(s, spell, p, cast),
          do: {:choice, {:may, p, [cast], [], [{:discovered_to_hand, id}]}, s},
          else: s |> State.move(p, :exile, id, :hand) |> elem(1)
    end
  end

  # 500.8: another end step after this one.
  defp apply_effect(s, {:extra_end_step}, _spell, nil),
    do: %{s | extra_end_steps: s.extra_end_steps + 1}

  defp apply_effect(s, {:discovered_to_hand, id}, _spell, {:player, p}),
    do: s |> State.move(p, :exile, id, :hand) |> elem(1)

  # 702.185a: a warped permanent is exiled at the beginning of the next end step; 702.185c:
  # its owner may cast the card from exile after this turn.
  defp apply_effect(s, {:warp_exile, _}, _spell, {:permanent, id}) do
    {exiled, s} = State.leave_battlefield(s, State.permanent(s, id), :exile)
    State.may_cast(s, exiled.owner, exiled.id, {:from_exile, s.turn})
  end

  # 707.10: a copy of the spell or ability on the stack, controlled by the ability's controller, with
  # the same targets, modes and choices made casting it, which they may change (707.10c).
  # If the spell has already left the stack, nothing is copied (its last known information
  # isn't kept).
  defp apply_effect(s, {:copy_spell, {:target, _}, n}, spell, {:spell, id}),
    do: apply_effect(s, {:copy_spell, id, n}, spell, nil)

  # "Copy this spell", of the ability it triggered as it was cast.
  defp apply_effect(s, {:copy_spell, :source, n}, spell, nil),
    do: apply_effect(s, {:copy_spell, spell.ability && spell.ability.source, n}, spell, nil)

  # "Copy it": the spell that triggered the ability.
  defp apply_effect(s, {:copy_spell, :subject, n}, spell, nil),
    do:
      apply_effect(
        s,
        {:copy_spell, spell.ability && Map.get(spell.ability, :subject), n},
        spell,
        nil
      )

  defp apply_effect(s, {:copy_spell, _id, 0}, _spell, nil), do: s

  defp apply_effect(s, {:copy_spell, :this, n}, spell, nil),
    do: apply_effect(s, {:copy_spell, spell.id, n}, spell, nil)

  # (608.2h: one that has left the stack as it was there.)
  defp apply_effect(s, {:copy_spell, id, n}, spell, nil) do
    case Enum.find(s.stack, &(&1.id == id)) || get_in(s.last_known, [id, :object]) do
      nil ->
        s

      # "This ability can't be copied."
      %{ability: %{uncopyable: true}} ->
        s

      original ->
        copied_spell(s, original, n, spell)
    end
  end

  # 701.22b, 701.25b: with fewer cards in the library, the player looks at all of them.
  defp apply_effect(s, {kind, n, _}, _spell, {:player, p}) when kind in [:scry, :surveil] do
    case min(n, length(State.player(s, p).library)) do
      0 -> s
      n -> {:choice, {kind, p, n}}
    end
  end

  defp apply_effect(s, {:clash, :put_back, _}, _spell, {:player, p}),
    do: if(State.player(s, p).library == [], do: s, else: {:choice, {:clashing, p}})

  defp apply_effect(s, {:return_chosen, requirement}, spell, {:player, p}) do
    if returnable(s, spell, p, requirement) == [],
      do: s,
      else: {:choice, {:return_chosen, p, requirement}}
  end

  # "Search your library and/or graveyard": with a card of the kind in the graveyard, they may
  # take one of those (and leave the library be); otherwise they search the library.
  defp apply_effect(
         s,
         {:search_zones, {:put_chosen, {zone, types, filters}, count, to}, search},
         spell,
         {:player, p}
       ) do
    [filters] = search_x([filters], spell.x)
    take = {:put_chosen, {zone, types, filters}, count, to}

    if chosen_cards(s, spell, p, {zone, types, filters}) == [],
      do: {:then, [search]},
      else: {:choice, {:may, p, [take], [], [search]}, s}
  end

  # With no such land in the library there's nothing to find, but it's still shuffled.
  defp apply_effect(s, {kind, filter, to}, spell, {:player, p})
       when kind in [:search_land, :search_card] do
    filter =
      filter |> named_self(spell.card.name) |> named_as_target(spell, s) |> search_x(spell.x)

    s = State.event(s, {:searches, p})

    # "Up to X" with X = 0 (107.3): the library is searched and shuffled, nothing is found.
    none? = match?({:up_to, n, _} when is_integer(n) and n <= 0, to)

    left =
      with {:tops, _, ids} <- to,
           do: for(o <- searchable(s, p, filter), o.id not in ids, do: o),
           else: (_ -> searchable(s, p, filter))

    cond do
      # With no more to find, those found go on top.
      left == [] and match?({:tops, _, [_ | _]}, to) ->
        {:tops, _, ids} = to
        Enum.reduce(Enum.reverse(ids), State.shuffle_library(s, p), &put_on_top(&2, p, &1))

      none? or left == [] ->
        State.shuffle_library(s, p)

      true ->
        {:choice, {:search, p, filter, to}, s}
    end
  end

  # With nothing of the kind in their hand there's nothing to choose.
  # "A nonland card from their hand or the chosen creature": the target, if it's legal.
  defp apply_effect(
         s,
         {:choose_from_hand, _, kind, {:exile_until, _} = action},
         spell,
         {:player, p}
       ) do
    creature = chosen_creature(s, spell, action)

    if choosable(State.hand(s, p), kind) == [] and creature == nil,
      do: s,
      else: {:choice, {:choose_from_hand, spell.controller, p, kind, {:exile_until, creature}}}
  end

  defp apply_effect(s, {:choose_from_hand, _, kind, action}, spell, {:player, p}) do
    if (choosable(State.hand(s, p), kind) == [] and or_graveyard(s, p, kind) == []) or
         (action == :discard and shielded?(s, spell, p, :cant_discard_by_opponents)),
       do: s,
       else: {:choice, {:choose_from_hand, spell.controller, p, kind, action}}
  end

  # "A creature card that shares a creature type with it": the types the trigger's subject
  # had as it last existed.
  defp sharing_type(s, spell, {type, [{:shares_type_with, :subject}]}) do
    id = spell.ability && Map.get(spell.ability, :subject)

    subtypes =
      case id && (State.permanent(s, id) || get_in(s.last_known, [id, :object])) do
        %{card: card} -> card.subtypes
        _ -> []
      end

    {type, [{:subtypes, subtypes}]}
  end

  defp sharing_type(_s, _spell, kind), do: kind

  defp card_kind?(card, :permanent),
    do:
      Enum.any?(
        card.types,
        &(&1 in [:artifact, :creature, :enchantment, :land, :planeswalker, :battle])
      )

  defp card_kind?(_card, :any), do: true
  defp card_kind?(card, :nonland), do: not Card.land?(card)
  defp card_kind?(card, {:fits, filters}), do: Enum.all?(filters, &Target.card_holds?(card, &1))
  defp card_kind?(card, {:any_of, kinds}), do: Enum.any?(kinds, &card_kind?(card, &1))
  defp card_kind?(card, name) when is_binary(name), do: card.name == name
  defp card_kind?(card, {:subtype, subtype}), do: subtype in card.subtypes
  defp card_kind?(card, {:coloured, colour}), do: colour in Card.colours(card)
  # "a non-Avatar creature card".
  defp card_kind?(card, {type, {:not_subtype, subtype}}),
    do: type in card.types and subtype not in card.subtypes

  # "A creature card with mana value 4 or less".
  defp card_kind?(card, {type, limits}) when is_list(limits),
    do: card_kind?(card, type) and Enum.all?(limits, &Doppelgang.Target.card_holds?(card, &1))

  defp card_kind?(card, type), do: type in card.types

  # The turn a permission lasts until the end of, for `p`.
  defp exile_return_transformed(s, spell, whose) do
    case State.permanent(s, spell.ability.source) do
      nil ->
        s

      o ->
        {exiled, s} = State.leave_battlefield(s, o, :exile)
        enter_transformed(s, exiled, whose.(o))
    end
  end

  # 701.28d: a card that has no other face (a creature that was a copy of one that does, or
  # had its ability) can't enter transformed, and stays where it is.
  # 712.14a-b: a card in a graveyard, to the battlefield with its back face up, if it has one.
  defp back_face_up(s, p, id, opts) do
    with {owner, :graveyard} <- State.locate(s, id),
         %{card: %{back: back} = card} when back != nil <-
           Enum.find(State.player(s, owner).graveyard, &(&1.id == id)) do
      returned_to_battlefield(s, p, id,
        tapped: opts.tapped,
        counters: opts.counters,
        face: Card.other_face(card),
        with: &%{&1 | prepared: false}
      )
    else
      _ -> {nil, s}
    end
  end

  defp enter_transformed(s, %{card: %{back: nil}}, _p), do: s
  # 111.8: a token that has left the battlefield can't come back.
  defp enter_transformed(s, %{token: true}, _p), do: s

  defp enter_transformed(s, card, p) do
    s
    |> State.put_onto_battlefield(card.owner, :exile, card.id,
      controller: p,
      face: Card.other_face(card.card),
      with: &%{&1 | prepared: false}
    )
    |> elem(1)
  end

  # The activated ability of `o` that's resolving, as it's written ("except it has this ability").
  defp resolving_ability(s, o, %{ability: %{effects: effects}}),
    do:
      Enum.find(
        Characteristics.abilities(s, o) ++ Characteristics.triggers(s, o),
        &(Map.get(&1, :effects) == effects)
      )

  defp resolving_ability(_s, _o, _spell), do: nil

  # The card this spell or ability exiled ("exile a permanent card from your graveyard at
  # random, then create a token that's a copy of that card"), as it is in exile.
  # Eternalize: the card whose ability it is, whatever has become of it since.
  defp copied(_s, spell, :this_card), do: spell.card

  # The card this exiled, to pay for it too; what its source exiled before, where it exiles nothing
  # itself ("a token that's a copy of the exiled card", 607.2a).
  defp copied(s, spell, :exiled) do
    linked? = match?(%{effects: [{:create_copies, _, :exiled, _, _} | _]}, spell.ability)

    case exiled_now(s, spell) || exiled_to_pay(s, spell) || (linked? && exiled(s, spell)) || nil do
      {owner, id} -> Enum.find_value(State.player(s, owner).exile, &(&1.id == id && &1.card))
      nil -> nil
    end
  end

  # A target card still in a graveyard; or one exiled before ("exile target creature card
  # from a graveyard. Create a token that's a copy of it"): the card it became in exile
  # (400.7).
  defp copied(s, spell, i) when is_integer(i) do
    case Enum.at(spell.targets, i) do
      {:card, id} ->
        # (Or a target in exile, "target creature card exiled with ~".)
        Enum.find_value(s.order, copied(s, spell, :exiled), fn p ->
          %{graveyard: graveyard, exile: exile} = State.player(s, p)
          Enum.find_value(graveyard ++ exile, &(&1.id == id && &1.card))
        end)

      _ ->
        copied_object(s, spell, i)
    end
  end

  # The spell the ability is about, on the stack or as it was there.
  defp copied(s, spell, :subject_spell) do
    id = spell.ability && Map.get(spell.ability, :subject)

    with %{card: card} <-
           Enum.find(s.stack, &(&1.id == id)) || get_in(s.last_known, [id, :object]),
         do: card
  end

  # "A copy of one of them", of what entered from a graveyard.
  defp copied(s, spell, :one_from_graveyard) do
    ids = [Map.get(spell.ability, :subject) | Map.get(spell.ability, :subjects, [])]

    Enum.find_value(ids, fn id ->
      o = id && known(s, id)
      if o != nil and :graveyard in [o.moved_from, o.cast_from], do: o.card
    end)
  end

  # "A copy of a card exiled with ~": of those still in exile, the last (607.2a).
  defp copied(s, spell, {:exiled_with_source, _}) do
    s
    |> exiled_cards(spell, :linked)
    |> Enum.reverse()
    |> Enum.find_value(fn {:exiled_card, owner, id} ->
      Enum.find_value(State.player(s, owner).exile, &(&1.id == id && &1.card))
    end)
  end

  defp copied(s, spell, what), do: copied_object(s, spell, what)

  defp copied_object(s, spell, what) do
    id =
      case what do
        :source -> spell.ability && spell.ability.source
        # The permanent a card in a graveyard was, as it last existed ("when this dies, create a
        # token that's a copy of it").
        :source_card -> spell.ability && spell.ability.source
        :subject_card -> spell.ability && spell.ability.subject
        :granter -> spell.ability && spell.ability.from
        :subject -> spell.ability && spell.ability.subject
        :attached -> spell.ability && attached_to(s, spell.ability.source)
        :cost_sacrificed -> sacrificed_for(s, spell)
        :entered -> with %{id: id} <- entered(s, spell), do: id
        {:object, id} -> id
        i when is_integer(i) -> copied_target(s, spell, i)
      end

    case id && (State.permanent(s, id) || get_in(s.last_known, [id, :object])) do
      %Object{card: card} -> card
      nil -> nil
    end
  end

  # The cards revealed as it resolves that are still in that library: the last ones `:found`, `:rest` or
  # `:all`, each with the player whose it is.
  defp revealed_cards(s, spell, which) do
    events = events_of(s, spell)
    # (As someone has sorted them since.)
    sorted = Enum.find(events, &match?({:revealed_sorted, _, _, _}, &1))
    events = if sorted, do: [put_elem(sorted, 0, :revealed_cards)], else: Enum.reverse(events)

    for {:revealed_cards, p, found, rest} <- events,
        ids = %{found: found, rest: rest, all: found ++ rest}[which],
        o <- State.player(s, p).library,
        o.id in ids,
        do: {p, o}
  end

  defp as_player(p, {:may, _who, first, then, otherwise}) do
    [first, then, otherwise] =
      for e <- [first, then, otherwise], do: Enum.map(e, &as_player(p, &1))

    {:may, {:player, p}, first, then, otherwise}
  end

  defp as_player(p, effect), do: {:as_player, p, effect}

  # What was revealed at random from a hand and is there still.
  defp revealed_from_hand(s, spell) do
    for {:revealed_from_hand, p, id} <- events_of(s, spell),
        o <- State.hand(s, p),
        o.id == id,
        do: {p, o}
  end

  # The last card exiled since this spell or ability began to resolve (or its latest pass
  # of "repeat this process"): `{owner, id}`.
  defp exiled_now(s, spell), do: s |> exiled_since(spell) |> List.first()

  # Every card exiled since then, the last first.
  defp exiled_since(s, spell) do
    for {:exiled_card, owner, id} <- events_of(s, spell), do: {owner, id}
  end

  # Those of these types that are still in exile (a token isn't a card, 111.6).
  defp cards_exiled_this_way(s, spell, types) do
    for {owner, id} <- Enum.reverse(exiled_since(s, spell)),
        o = Enum.find(State.player(s, owner).exile, &(&1.id == id)),
        o != nil and not o.token and
          (types == :any or Enum.any?(types, &(&1 in o.card.types))),
        do: o
  end

  # The cards milled since then, still in their owners' graveyards.
  defp milled_since(s, spell) do
    for {:milled, owner, ids} <- events_of(s, spell),
        o <- State.player(s, owner).graveyard,
        o.id in ids,
        do: o
  end

  # Every card milled since then, wherever it is now (614.1a: exiled instead, say).
  defp milled_cards(s, spell) do
    for {:mill, _owner, name} <- events_of(s, spell), do: %{card: Card.get_any(name)}
  end

  # What has happened since the spell or ability began to resolve (or its latest pass of
  # "repeat this process"), newest first.
  defp events_of(s, spell) do
    Enum.take_while(s.events, fn
      {kind, _, id} when kind in [:resolve_ability, :resolve] -> id != spell.id
      {:repeat, id} -> id != spell.id
      _ -> true
    end)
  end

  # The tokens its last instruction to create any created, all at once.
  defp just_created(s, spell) do
    s
    |> events_of(spell)
    |> Enum.drop_while(&(not match?({:create_token, _, _, _}, &1)))
    |> case do
      [] ->
        []

      [{_, p, name, _} | _] = events ->
        # Copies of several targets are created together, whatever their names.
        several? =
          Enum.any?(
            List.wrap(spell.card.spell && Map.get(spell.card.spell, :effects)),
            &match?(
              {:create_copies, _, {each, _}, _, _} when each in [:each_from, :each_exiled],
              &1
            )
          )

        events
        |> Enum.take_while(&match?({:create_token, ^p, n, _} when n == name or several?, &1))
        |> Enum.map(&elem(&1, 3))
        |> Enum.reverse()
    end
  end

  # The permanent it put onto the battlefield last, if it's still there.
  defp entered(s, spell) do
    Enum.find_value(events_of(s, spell), fn
      {:put_onto_battlefield, _, _, id} -> {State.permanent(s, id)}
      _ -> nil
    end)
    |> then(&(&1 && elem(&1, 0)))
  end

  defp milled_filter?(_card, nil), do: true
  defp milled_filter?(card, {:not, type}), do: type not in card.types
  defp milled_filter?(card, type), do: type in card.types

  defp attached_to(s, id) do
    case State.permanent(s, id) || get_in(s.last_known, [id, :object]) do
      %Object{attached_to: attached} -> attached
      nil -> nil
    end
  end

  # A target still on the battlefield must still be legal; one this ability moved ("exile
  # target creature ... copies of it") is copied as it last existed.
  defp copied_target(s, spell, i) do
    case Enum.at(spell.targets, i) do
      {:permanent, id} = target ->
        cond do
          State.permanent(s, id) -> if legal_target?(s, spell, i, target), do: id
          Map.has_key?(s.last_known, id) -> id
          true -> nil
        end

      _ ->
        nil
    end
  end

  @doc """
  What a permanent says happens instead of something else (614.1a), `{effects, source}`:
  done at once by its controller, without using the stack. The grammar only reads effects
  that ask nothing of anyone here.
  """
  def instead(s, {effects, %Object{} = source}) do
    Enum.reduce(effects, s, &effect(&2, amounts(&2, source, &1), source))
  end

  # Draws one at a time: before each, a card with dredge may replace it (702.52a).
  defp draws(s, _p, n) when n <= 0, do: s

  defp draws(s, p, n) do
    case State.dredgeable(s, p) do
      [] -> draws(State.draw(s, p), p, n - 1)
      ids -> {:choice, {:dredge, p, ids, n}, s}
    end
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

  defp fits_card?(%{card: card}, filters), do: Enum.all?(filters, &Target.card_holds?(card, &1))

  # The last `n` cards exiled (`{:exiled_card, owner, id}`), or with `:linked` those the
  # ability's source exiled (607.2a), still in exile.
  defp exiled_cards(s, spell, :linked) do
    source = spell.ability && spell.ability.source

    case s.exiled_by do
      %{^source => %{cards: cards}} ->
        for {owner, id} <- cards, do: {:exiled_card, owner, id}

      # A spell links nothing to it: the cards it exiled as it resolves.
      _ when source == nil ->
        for {owner, id} <- exiled_since(s, spell), do: {:exiled_card, owner, id}

      _ ->
        []
    end
  end

  # Those this spell or ability exiled as it resolves, or those of a kind among them.
  defp exiled_cards(s, spell, :this_way),
    do: for({owner, id} <- exiled_since(s, spell), do: {:exiled_card, owner, id})

  # Those of them that came from that zone.
  defp exiled_cards(s, spell, {:this_way_from, zone}) do
    for {:exiled_card, owner, id} = exiled <- exiled_cards(s, spell, :this_way),
        Enum.any?(State.player(s, owner).exile, &(&1.id == id and &1.moved_from == zone)),
        do: exiled
  end

  defp exiled_cards(s, spell, {:linked, kind}) do
    for {:exiled_card, owner, id} = exiled <- exiled_cards(s, spell, :linked),
        Enum.any?(State.player(s, owner).exile, &(&1.id == id and card_kind?(&1.card, kind))),
        do: exiled
  end

  defp exiled_cards(s, spell, {:this_way, kind}) do
    for {:exiled_card, owner, id} = exiled <- exiled_cards(s, spell, :this_way),
        Enum.any?(State.player(s, owner).exile, &(&1.id == id and card_kind?(&1.card, kind))),
        do: exiled
  end

  defp exiled_cards(s, spell, n), do: s |> exiled_cards(spell, :this_way) |> Enum.take(n)

  # The first permanent sacrificed to pay for the ability.
  defp sacrificed_for(s, spell) do
    Enum.find_value(since_announced(s, spell) || State.this_turn(s), fn
      {:sacrifice, _, _, id} -> if is_map_key(s.last_known, id), do: id
      _ -> nil
    end)
  end

  defp who_else(s, p), do: Enum.find(s.order, &(&1 != p))

  # How long "for as long as you control ~" is, from now; never if it's over already.
  defp while_controlled(s, spell, p) do
    source = spell.ability && spell.ability.source

    case State.permanent(s, source) do
      %{controller: ^p, control_changes: n} -> {:while_controlled, source, p, n}
      _ -> {:while_controlled, nil, p, 0}
    end
  end

  # The search goes on while there's a card of that name left in one of the zones.
  # The cards on the table, in graveyards and in exile, and `p`'s own.
  defp nameable(s, p) do
    zones =
      for q <- s.order, zone <- [:graveyard, :exile], do: Map.fetch!(State.player(s, q), zone)

    up =
      for zone <- [s.battlefield | zones],
          o <- zone,
          not o.token,
          not o.card.face_down,
          o.seers == nil,
          do: o

    up ++ State.hand(s, p) ++ State.player(s, p).library
  end

  @doc """
  The card names `p` may choose (201.3), of a `kind` (`:any`, `:nonland`, `:land`): those of cards
  they know of, the ones most seen of their opponents' first.
  """
  def card_names(s, p, kind) do
    known =
      for o <- nameable(s, p),
          kind == :any or kind == :land == Card.land?(o.card),
          :basic not in o.card.supertypes,
          do: {o.card.name, o.owner != p}

    known
    |> Enum.frequencies()
    |> Enum.sort_by(fn {{name, theirs?}, n} -> {not theirs?, -n, name} end)
    |> Enum.map(fn {{name, _}, _} -> name end)
    |> Enum.uniq()
  end

  # Of what the spell or ability moved, as it was; or of a card where it is.
  defp namesake_of(s, id) do
    with nil <- s.last_known[id],
         {owner, zone} when zone in [:graveyard, :exile] <- State.locate(s, id),
         %{card: %{name: name}} <-
           Enum.find(Map.fetch!(State.player(s, owner), zone), &(&1.id == id)) do
      {owner, name}
    else
      %{object: %{owner: q, card: %{name: name}}} -> {q, name}
      _ -> nil
    end
  end

  defp search_namesakes(s, p, q, name, zones) do
    if namesakes(s, q, name, zones) == [],
      do: State.shuffle_library(s, q),
      else: {:choice, {:search_namesakes, p, q, name, zones}, s}
  end

  defp namesakes(s, q, name, zones) do
    for zone <- zones,
        o <- Map.fetch!(State.player(s, q), zone),
        o.card.name == name,
        do: {zone, o}
  end

  defp picked(s, p, card, _others, {:found, ids}),
    do: State.event(s, {:revealed_sorted, p, [card], List.delete(ids, card)})

  defp picked(s, p, card, others, kind) do
    {_, s} = State.move(s, p, :library, card, :hand)

    others
    |> Enum.reduce(s, fn id, s ->
      {exiled, s} = State.move(s, p, :library, id, :exile)

      s
      |> State.update_card(exiled.id, &%{&1 | counters: %{kind => 1}})
      |> State.event({:exile_top, p, exiled.card.name})
      |> State.event({:exiled_card, p, exiled.id})
    end)
  end

  # Everything but the cards `ids` of `p`'s library and graveyard exiled, and those on top of
  # the library, looked at.
  defp keep_only(s, p, ids) do
    s =
      for zone <- [:library, :graveyard],
          o <- Map.fetch!(State.player(s, p), zone),
          o.id not in ids,
          reduce: State.update_player(s, p, &%{&1 | known_top: 0}) do
        s -> s |> State.move(p, zone, o.id, :exile) |> elem(1)
      end

    s =
      for o <- State.player(s, p).graveyard, reduce: s do
        s -> s |> State.move(p, :graveyard, o.id, :library) |> elem(1)
      end

    kept = for o <- State.player(s, p).library, do: o.id

    s
    |> State.update_player(p, &%{&1 | known_top: length(kept)})
    |> State.event({:looked_at, p, kept})
  end

  # Cards copied, `times` each, into `p`'s exile, to be cast from there (707.12): their ids.
  defp copy_cards(s, p, cards, times) do
    Enum.flat_map_reduce(for(card <- cards, _ <- 1..times//1, do: card), s, fn card, s ->
      card = card |> Copy.original() |> Card.whole()
      copy = %Object{id: s.next_id, card: card, owner: p, controller: p, copy: true}
      s = State.update_player(s, p, &%{&1 | exile: &1.exile ++ [copy]})
      {[copy.id], %{s | next_id: s.next_id + 1}}
    end)
  end

  # The cards an effect copies: a target, the card of the ability's source, or those exiled this
  # way.
  defp copied_cards(s, spell, which) do
    ids =
      case which do
        i when is_integer(i) ->
          for {_, id} <- [Enum.at(spell.targets, i)], do: id

        {:each_from, i} ->
          for {_, id} <- Enum.drop(spell.targets, i), do: id

        :source_card ->
          [spell.ability.source]

        # "Copy those exiled cards", exiled for the ability.
        :exiled_as_cost ->
          for {_owner, id} <- Map.get(spell.ability, :exiled_as_cost, []), do: id

        :this_way ->
          for {_owner, id} <- Enum.reverse(exiled_since(s, spell)), do: id
      end

    for id <- ids, o = known(s, id) || card_anywhere(s, id), do: o.card
  end

  # The ways to cast cards exiled this way that `p` has now, or cards revealed from their
  # library, for `pay`.
  defp castable_among(s, _spell, p, {:revealed, ids}, pay) do
    for card <- State.player(s, p).library,
        card.id in ids,
        method <- cast_methods(s, p, card, pay),
        do: cast_choice(card.id, method)
  end

  # "You may cast that card": of the cards revealed as it resolves, the one found.
  defp castable_among(s, spell, p, :revealed_found, pay) do
    for {_q, card} <- revealed_cards(s, spell, :found),
        method <- cast_methods(s, p, card, pay),
        do: cast_choice(card.id, method)
  end

  # "From among them": of the cards looked at.
  defp castable_among(s, spell, p, :looked_at, pay),
    do: castable_among(s, spell, p, {:revealed, for(o <- them(s, p), do: o.id)}, pay)

  # Copies of cards, those not cast yet.
  defp castable_among(s, _spell, p, {:ids, ids}, pay) do
    for card <- State.player(s, p).exile,
        card.id in ids,
        method <- cast_methods(s, p, card, pay),
        do: cast_choice(card.id, method)
  end

  defp castable_among(s, _spell, p, {:in_exile, filters}, pay) do
    for {:card, id} <- Target.candidates(s, {:card_in_exile, :any, filters}, p, nil),
        {owner, :exile} = State.locate(s, id),
        card <- State.player(s, owner).exile,
        card.id == id,
        method <- cast_methods(s, p, card, pay),
        do: cast_choice(id, method)
  end

  defp castable_among(s, _spell, p, {:zones, zones}, pay) do
    for zone <- zones,
        card <- Map.fetch!(State.player(s, p), zone),
        method <- cast_methods(s, p, card, pay),
        do: cast_choice(card.id, method)
  end

  # Cards milled just now, wherever they went ("from among them"), and those in an opponent's hand or
  # graveyard.
  defp castable_among(s, _spell, p, :milled, pay) do
    for card <- them(s, p),
        method <- cast_methods(s, p, card, pay),
        do: cast_choice(card.id, method)
  end

  defp castable_among(s, _spell, p, {:theirs, zone}, pay) do
    for q <- s.order,
        q != p,
        card <- Map.fetch!(State.player(s, q), zone),
        method <- cast_methods(s, p, card, pay),
        do: cast_choice(card.id, method)
  end

  defp castable_among(s, spell, p, which, pay) do
    for {:exiled_card, owner, id} <- exiled_cards(s, spell, which),
        card <- State.player(s, owner).exile,
        card.id == id,
        method <- cast_methods(s, p, card, pay),
        do: cast_choice(id, method)
  end

  defp castable_zones(player),
    do: player.exile ++ player.library ++ player.graveyard ++ player.hand

  # "With total mana value 6 or less": what's left for the next once `chosen` is cast, whose mana
  # value is the least it could be cast for.
  defp less_total(s, spell, p, which, pay, chosen) do
    case total_limit(pay) do
      nil ->
        pay

      n ->
        value = &(chosen in castable_among(s, spell, p, which, with_total(pay, &1)))
        with_total(pay, n - Enum.find(0..n, n, value))
    end
  end

  defp total_limit({:total_mana_value, n, _pay}), do: n
  defp total_limit({_, _, pay}), do: total_limit(pay)
  defp total_limit(_pay), do: nil

  defp with_total({:total_mana_value, _, pay}, n), do: {:total_mana_value, n, pay}
  defp with_total({kind, what, pay}, n), do: {kind, what, with_total(pay, n)}

  defp playable_exiled(s, spell, p, pay) do
    s
    |> exiled_cards(spell, :linked)
    |> Enum.find_value(fn {:exiled_card, owner, id} ->
      card = Enum.find(State.player(s, owner).exile, &(&1.id == id))

      cond do
        card == nil -> nil
        Card.land?(card.card) -> if Doppelgang.Rules.land_play?(s, p), do: {:land, owner, id}
        cast_methods(s, p, card, pay) != [] -> {:cast, id}
        true -> nil
      end
    end)
  end

  # The card (`{owner, id}`) the ability's source exiled (607.2a), if any.
  defp exiled(s, spell) do
    source = spell.ability && spell.ability.source

    case s.exiled_by do
      %{^source => %{cards: [card | _]}} ->
        card

      # A spell has no source to link what it exiled to: the card exiled last.
      _ when spell.ability == nil ->
        Enum.find_value(s.events, fn
          {:exiled_card, owner, id} -> {owner, id}
          _ -> nil
        end)

      _ ->
        nil
    end
  end

  # `card`: a copy's (707.2), else the named token's.
  defp create_tokens(s, p, n, name, tapped, spell, card \\ nil) do
    card = card || Card.token(name)

    source = s.token_choice == :ask && n > 0 && tokens_copied(s, p)
    if source, do: throw({:ask_tokens, p, source.id})

    {name, card, s} =
      with {:copies, by} <- s.token_choice,
           %{controller: ^p, attached_to: host} <- State.permanent(s, by),
           %{card: copied} <- State.permanent(s, host) do
        {copied.name, Copy.of(copied, []), %{s | token_choice: :plain}}
      else
        _ -> {name, card, s}
      end

    changes = token_changes(s, p)

    # 614.1a: "that many 5/5 red Dragon creature tokens with flying are created instead", of
    # tokens of a card type.
    {name, card} =
      Enum.find_value(changes, {name, card}, fn
        %{become: {:create_tokens, 1, other}, of: type} ->
          type in card.types && {other, Card.token(other)}

        %{become: {:create_tokens, 1, other}} ->
          {other, Card.token(other)}

        _ ->
          nil
      end)

    s = do_create_tokens(s, p, n, name, tapped, spell, card)

    # "Those tokens plus a 1/1 green Frog creature token are created instead": one more, as
    # part of the same event.
    if n > 0 do
      for %{also: {:create_tokens, 1, other}} <- changes, reduce: s do
        s -> do_create_tokens(s, p, 1, other, false, spell, Card.token(other))
      end
    else
      s
    end
  end

  # What `p`'s permanents have created instead of the tokens they'd create.
  defp token_changes(s, p) do
    for o <- Characteristics.saying(s, :replacements),
        o.controller == p,
        %{event: :create_tokens} = replacement <- o.card.replacements,
        is_map_key(replacement, :also) or is_map_key(replacement, :become),
        do: replacement
  end

  defp do_create_tokens(s, p, n, name, tapped, spell, card) do
    # "An X/X ... token": its power and toughness worked out as it's created.
    n = Doppelgang.Events.replace(s, :create_tokens, p, n, types: card.types)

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
        echo: card.echo != nil,
        # 303.4f: a copy of an Aura.
        choose_host: :aura in card.subtypes,
        entered: s.turn,
        entered_moment: s.moment
      }

      # 614.12: what has it enter tapped, untapped, with counters or with a choice applies to a
      # token too.
      token = %{
        token
        | counters: State.entering_counters(s, token),
          tapped:
            (tapped or State.enters_tapped?(s, p, card) or State.others_enter_tapped?(s, token)) and
              not State.others_enter_untapped?(s, token),
          pay_life_or_tap: State.pay_life_or_tap(card),
          enters_for: card.enters_unless,
          enters_choices: State.enters_choices(s, token),
          copy_choice: card.enters_as_copy,
          prepared: card.enters_prepared
      }

      %{State.put_battlefield(s, s.battlefield ++ [token]) | next_id: s.next_id + 1}
      |> State.event({:create_token, p, name, token.id})
    end)
  end

  # Creatures that leave the total power of those kept no more than it may be.
  defp keepable(s, p, {:total_power, left}, _scope) do
    for o <- State.creatures(s, p), Characteristics.power(s, o) <= left, do: o
  end

  # One permanent may be kept for several of its types.
  defp keepable(s, p, type, {_players, lands?}) do
    for o <- s.battlefield,
        o.controller == p,
        lands? or not Card.land?(o.card),
        type in Characteristics.types(s, o),
        do: o
  end

  # The next player with a permanent of the next type chooses one to keep; once all have,
  # the permanents not kept (nonland ones, unless lands are among them) of the players
  # choosing are sacrificed at once.
  defp next_keep(s, [], kept, {players, lands?}) do
    for(
      o <- s.battlefield,
      o.controller in players,
      if(lands? == :creatures,
        do: Characteristics.creature?(s, o),
        else: lands? or not Card.land?(o.card)
      ),
      o.id not in kept,
      do: o
    )
    |> Enum.reduce(s, fn o, s -> State.sacrifice(s, o.controller, o) end)
  end

  defp next_keep(s, [{p, type} | queue] = all, kept, scope) do
    left = Enum.reject(keepable(s, p, type, scope), &(is_tuple(type) and &1.id in kept))

    case left do
      [] -> next_keep(s, queue, kept, scope)
      _ -> {:choice, {:keep_one, all, kept, scope}}
    end
  end

  # The players in turn order, the active player first (101.4).
  defp apnap(s) do
    {before, from_active} = Enum.split_while(s.order, &(&1 != s.active))
    from_active ++ before
  end

  # The players in turn order, `p` first.
  defp from(s, p) do
    {before, after_} = Enum.split_while(s.order, &(&1 != p))
    after_ ++ before
  end

  # 702.62a: a time counter off a suspended card; without the last one its owner may cast it.
  defp time_passes(s, p, id) do
    case Enum.find(State.player(s, p).exile, &(&1.id == id)) do
      %{counters: %{time: n}} when n > 0 ->
        s = State.update_card(s, id, &%{&1 | counters: if(n > 1, do: %{time: n - 1}, else: %{})})
        s = State.event(s, {:remove_counters, id, :time, 1})

        if n > 1,
          do: s,
          else: {:choice, {:may, p, [{:cast_card, {:card, id}, :suspended}], [], []}, s}

      _ ->
        s
    end
  end

  # `n` cards from the top of a library: some on top again, the others on the bottom.
  defp put_back(s, p, n, top, bottom) do
    State.update_player(s, p, fn player ->
      {looked, others} = Enum.split(player.library, n)
      library = pick(looked, top) ++ others ++ pick(looked, bottom)
      %{player | library: library, known_top: length(top) + max(player.known_top - n, 0)}
    end)
  end

  defp flip_until_lost(s, spell, won) do
    s = apply_effect(s, {:flip_coin}, spell, nil)

    if won < 100 and holds?(s, spell, {:flip, :won}),
      do: flip_until_lost(s, spell, won + 1),
      else: {won, s}
  end

  # 701.38d: who votes, some more than once.
  defp voters(s, p) do
    Enum.flat_map(from(s, p), fn q ->
      more =
        for o <- Characteristics.saying(s, :player_has),
            o.controller == q,
            :extra_vote <- o.card.player_has,
            do: q

      [q | more]
    end)
  end

  defp venture(s, p, into) do
    room = State.player(s, p).dungeon
    s = if Doppelgang.Dungeon.last?(room), do: State.complete_dungeon(s, p), else: s

    case Doppelgang.Dungeon.onwards(room, into) do
      [room] -> enter_room(s, p, room)
      rooms -> {:choice, {:choose_room, p, rooms}}
    end
  end

  # 309.4c: moving the venture marker into a room triggers its ability (`Doppelgang.Triggers`).
  defp enter_room(s, p, room),
    do: s |> State.update_player(p, &%{&1 | dungeon: room}) |> State.event({:room, p, room})

  # The next player with a card left to choose (`{player, at least, at most}`) chooses one;
  # once all have, the action is done to all of them at once.
  defp next_card(s, [], {zone, _kinds, action}, chosen), do: act_on_cards(s, zone, action, chosen)

  defp next_card(s, [{_p, _min, 0} | queue], what, chosen), do: next_card(s, queue, what, chosen)

  defp next_card(s, [{p, _, _} | rest] = queue, {zone, kinds, action} = what, chosen) do
    if cards_to_choose(s, p, zone, kinds, action, chosen) == [],
      do: next_card(s, rest, what, chosen),
      else: {:choice, {:each_card, queue, what, chosen}}
  end

  defp cards_to_choose(s, p, zone, kinds, action, chosen) do
    for o <- Map.fetch!(State.player(s, p), zone),
        Enum.any?(kinds, &card_kind?(o.card, &1)),
        {p, o.id} not in chosen,
        action != :battlefield or can_enter?(s, p, o),
        do: o
  end

  # 303.4g: an Aura with nothing it could enchant stays where it is.
  defp can_enter?(s, p, %{card: %{enchant: enchant} = card}) when enchant != nil,
    do: State.enchantable(s, card, p) != []

  defp can_enter?(_s, _p, _o), do: true

  # 701.16a: revealed, and still in hand.
  defp act_on_cards(s, :hand, :reveal, chosen) do
    for {p, id} <- chosen, o = Enum.find(State.hand(s, p), &(&1.id == id)), reduce: s do
      s -> State.event(s, {:reveal_in_hand, p, o.card.name})
    end
  end

  defp act_on_cards(s, zone, :exile, chosen) do
    kind = if zone == :hand, do: :exile_from_hand, else: :exile_from_graveyard
    by = resolving(s)
    ability = Enum.find_value(s.stack, &(&1.id == by && &1.ability))

    for {p, id} <- chosen, reduce: s do
      s ->
        {card, s} = State.move(s, p, zone, id, :exile)

        s =
          s
          |> State.event({kind, p, card.card.name})
          |> State.event({:exiled_card, p, card.id})

        # 607.2a: exiled with the ability's source.
        if ability,
          do: State.link_exile(s, ability.source, p, card.id, false),
          else: s
    end
  end

  # 701.34a: manifested from there.
  defp act_on_cards(s, zone, how, chosen) when how in [:manifest, :cloak],
    do:
      Enum.reduce(chosen, s, fn {p, id}, s ->
        s |> manifest(p, id, how, zone) |> State.event({:manifested, p})
      end)

  defp act_on_cards(s, _zone, :discard, chosen),
    do: Enum.reduce(chosen, s, fn {p, id}, s -> discard(s, p, id) end)

  defp act_on_cards(s, zone, :battlefield, chosen) do
    Enum.reduce(chosen, s, fn {p, id}, s ->
      {o, s} = State.put_onto_battlefield(s, p, zone, id)

      if zone == :hand and o != nil,
        do: State.event(s, {:put_from_hand, p, o.card.name}),
        else: s
    end)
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
    do: Enum.reduce(ids, s, &apply_effect(&2, {:untap, :each}, nil, {:permanent, &1}))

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
      # Those known on top aren't there any more.
      gone = player.library |> Enum.take(player.known_top) |> Enum.count(&(&1.id in order))
      library = library ++ Enum.map(order, &by_id[&1])
      %{player | library: library, known_top: player.known_top - gone}
    end)
  end

  # The orders of cards in `p`'s library that differ by name (copies of a card are
  # interchangeable), as lists of ids.
  defp bottom_orders(s, p, ids) do
    names = Map.new(for o <- State.player(s, p).library, o.id in ids, do: {o.id, o.card.name})

    ids
    |> distinct_orders(names)
    |> Enum.take(@max_orders)
  end

  # The orders of `ids` that differ by `names`, lazily (n cards have n! orders, which a deck
  # looking at ten cards at once can't enumerate).
  defp distinct_orders([], _names), do: [[]]

  defp distinct_orders(ids, names) do
    ids
    |> Enum.uniq_by(&names[&1])
    |> Stream.flat_map(fn id ->
      ids |> List.delete(id) |> distinct_orders(names) |> Stream.map(&[id | &1])
    end)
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
  # "With one fewer revival counter on it": one less than the permanent had as it last
  # existed (608.2h), none if that's unknown.
  defp returned_counters(s, id, counters) do
    for {kind, n} <- counters, n = returned_count(s, id, kind, n), n > 0, into: %{}, do: {kind, n}
  end

  defp returned_count(s, id, kind, {:fewer, n}) do
    Enum.find_value(s.last_known, 0, fn
      {_, %{id: ^id, object: object}} -> Map.get(object.counters, kind, 0) - n
      _ -> nil
    end)
  end

  defp returned_count(_s, _id, _kind, n), do: n

  defp delayed(s, triggers, p, source, name) do
    group = s.next_id

    # "On your next turn" (`later`): after this one.
    triggers =
      for t <- triggers do
        case t do
          %{when: {event, step, %{later: true} = opts}} ->
            %{t | when: {event, step, opts |> Map.delete(:later) |> Map.put(:after, s.turn)}}

          _ ->
            t
        end
      end

    Enum.reduce(triggers, %{s | next_id: s.next_id + 1}, fn trigger, s ->
      {until, trigger} = Map.pop(trigger, :until)

      until =
        case until do
          :your_next_turn -> {:next_turn, p}
          :next_turn_end -> {:end_of_turn, State.next_turn_of(s, p)}
          until -> until
        end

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

  # 701.67: the permanents a player could tap to help pay a waterbend cost.
  defp waterbenders(s, p) do
    for o <- s.battlefield,
        o.controller == p and not o.tapped,
        Enum.any?(Characteristics.types(s, o), &(&1 in [:artifact, :creature])),
        do: o.id
  end

  defp endure_gone(s, spell, n, token),
    do: endured(s, spell, spell.controller, n, token)

  # A Spirit of that size: none for 0 (701.63b).
  defp endured(s, _spell, _p, 0, _token), do: s

  defp endured(s, spell, p, _n, token),
    do: apply_effect(s, {:create_tokens, 1, token}, spell, {:player, p})

  # Whose exile a card is in, or nil.
  defp exile_owner(s, id),
    do: Enum.find(s.order, fn p -> Enum.any?(State.player(s, p).exile, &(&1.id == id)) end)

  defp graveyard_to_library(s, id, position) do
    p = graveyard_owner(s, id)
    {card, s} = State.move(s, p, :graveyard, id, :library, position)

    s
    |> then(
      &if(position == :top,
        do: State.update_player(&1, p, fn pl -> %{pl | known_top: pl.known_top + 1} end),
        else: &1
      )
    )
    |> State.event({:put_on_library, p, card.card.name})
  end

  defp graveyard_owner(s, id),
    do: Enum.find(s.order, fn p -> Enum.any?(State.player(s, p).graveyard, &(&1.id == id)) end)

  defp attacking_tokens(s, n, token, spell, p, sacrifice_at) do
    first = s.next_id
    s = apply_effect(s, {:create_tokens, n, token}, spell, {:player, p})
    made = created(s, first)

    s =
      Enum.reduce(made, s, fn id, s ->
        State.update_permanent(s, id, &%{&1 | tapped: true, sacrifice_at: sacrifice_at})
      end)

    attack_with(s, p, made)
  end

  # The tokens created since `first` was the next id (more than asked for, with a replacement
  # effect on how many).
  defp created(s, first), do: for(o <- s.battlefield, o.token and o.id >= first, do: o.id)

  # 508.4: creatures put onto the battlefield attacking during combat: their controller chooses
  # what each attacks, when there's more than the player to attack.
  defp attack_with(s, p, ids) do
    defender = State.next_player(s, p)

    cond do
      ids == [] or p != s.active or
          s.step not in [
            :declare_attackers,
            :declare_blockers,
            :first_strike_damage,
            :combat_damage
          ] ->
        s

      Combat.planeswalkers(s, defender) ++ Combat.battles(s, defender) == [] ->
        %{s | attackers: s.attackers ++ ids}

      true ->
        {:choice, {:choose_attacked, p, ids}, %{s | attackers: s.attackers ++ ids}}
    end
  end

  # The permanents on the battlefield that fit a requirement, "other" meaning other than the
  # ability's source.
  # The objects `{:each, requirement, actions}` acts on: permanents that fit, or players.
  defp each_object(s, {:any_of, requirements}, spell),
    do: requirements |> Enum.flat_map(&each_object(s, &1, spell)) |> Enum.uniq()

  defp each_object(s, :player, _spell), do: for(p <- s.order, do: {:player, p})

  defp each_object(s, :opponent, spell),
    do: for(p <- s.order, p != spell.controller, do: {:player, p})

  # 400.1: "all creature cards from all graveyards": the cards of a graveyard zone.
  defp each_object(s, {zone, _types, _filters} = requirement, spell)
       when zone in [:card_in_a_graveyard, :card_in_your_graveyard],
       do:
         Doppelgang.Target.candidates(s, requirement, spell.controller, nil, nil) --
           for(id <- sacrificed_cards(s, spell, requirement), do: {:card, id})

  # 607.2a: "each card exiled with ~".
  defp each_object(
         s,
         {:card_exiled_with_source, _, _} = requirement,
         %{ability: %{source: id}} = spell
       ),
       do: Target.candidates(s, requirement, spell.controller, {:source, id}, nil)

  defp each_object(s, {zone, types}, spell)
       when zone in [:card_in_a_graveyard, :card_in_your_graveyard],
       do: each_object(s, {zone, types, []}, spell)

  defp each_object(s, requirement, spell),
    do: for(o <- every(s, requirement, spell), do: {:permanent, o.id})

  # "Creatures target player controls": the player chosen for that target.
  defp with_targets({:any_of, requirements}, spell, s),
    do: {:any_of, Enum.map(requirements, &with_targets(&1, spell, s))}

  defp with_targets({kind, filters}, spell, s) when is_list(filters),
    do: {kind, target_filters(filters, spell, s)}

  defp with_targets({zone, types, filters}, spell, s) when is_list(filters),
    do: {zone, types, target_filters(filters, spell, s)}

  defp with_targets(requirement, _spell, _s), do: requirement

  defp target_filters(filters, spell, s) do
    Enum.map(filters, fn
      {:shares_colour, {:target, i}} ->
        with {:permanent, id} <- Enum.at(spell.targets, i), %{} = o <- known(s, id) do
          {:colours, Characteristics.colours(s, o)}
        else
          _ -> {:colours, []}
        end

      {:combat_with, how, {:target, i}} ->
        {:combat_with, how, Enum.at(spell.targets, i)}

      {:combat_with, how, :subject} ->
        {:combat_with, how, {:permanent, spell.ability && spell.ability.subject}}

      {who, {:target, i}} when who in [:controller, :owner, :attached_to] ->
        # ("That player or that planeswalker's controller".)
        case Enum.at(spell.targets, i) do
          {:permanent, id} when who == :controller -> {who, {:player, controller_of(s, id)}}
          target -> {who, target}
        end

      {:attached_to, :subject} ->
        {:attached_to, {:permanent, spell.ability && spell.ability.subject}}

      {:not_ids, [{:target, i}]} ->
        {:not_ids, for({:permanent, id} <- [Enum.at(spell.targets, i)], do: id)}

      {:named, {:target, i}} ->
        {:named, target_name(s, Enum.at(spell.targets, i))}

      {:named, :subject} ->
        {:named, subject_name(s, spell)}

      # The permanent that gave the ability being resolved.
      {:not_ids, [:kept]} ->
        {:not_ids, for({:kept, id} <- this_way(s, spell), do: id)}

      {:not_ids, [:granter]} ->
        {:not_ids, List.wrap(spell.ability && Map.get(spell.ability, :from))}

      # 509.1h: the attackers it was declared as a blocker of this combat, though it's gone.
      {:blocked_by, {:target, i}} ->
        blocks =
          Enum.find_value(s.events, [], fn e -> match?({:block, _, _}, e) && elem(e, 2) end)

        {:ids, for({b, a} <- blocks, {:permanent, b} == Enum.at(spell.targets, i), do: a)}

      filter ->
        filter
    end)
  end

  # The name of the spell an ability triggered for, while it's on the stack.
  defp subject_name(s, spell) do
    id = spell.ability && Map.get(spell.ability, :subject)

    case Enum.find(s.stack, &(&1.id == id)) do
      nil -> nil
      object -> object.card.name
    end
  end

  # The name of a targeted permanent (as it last existed, if it has left) or card. A face-down
  # one has none (708.2a): `{:only, id}`.
  defp target_name(s, {:permanent, id}) do
    case State.permanent(s, id) do
      nil -> get_in(s.last_known, [id, :name])
      %{card: %{face_down: true}} -> {:only, id}
      permanent -> Characteristics.name(s, permanent)
    end
  end

  defp target_name(s, {:card, id}) do
    found = for p <- s.order, o <- State.player(s, p).graveyard, o.id == id, do: o.card.name
    List.first(found)
  end

  defp target_name(_s, _target), do: nil

  defp every(s, requirement, spell) do
    source = spell.ability && spell.ability.source
    for o <- s.battlefield, Target.matches?(s, o, requirement, spell.controller, source), do: o
  end

  defp move_counters(s, from, kind, n, to) do
    there =
      with(%{counters: counters} <- State.permanent(s, from), do: Map.get(counters, kind, 0))

    if is_integer(there) and min(n, there) > 0 and State.permanent(s, to) != nil,
      do:
        s
        |> Doppelgang.Activation.remove_counters(from, kind, min(n, there))
        |> add_counters(to, kind, min(n, there)),
      else: s
  end

  defp give_control(s, {{:spell, id}, _}, p),
    do: State.update_spell(s, id, &%{&1 | controller: p})

  defp give_control(s, {{:permanent, id}, _}, p) do
    from = State.permanent(s, id).controller

    if from == p do
      s
    else
      s
      |> State.update_permanent(id, &Object.controlled_by(&1, p))
      |> State.event({:gain_control, p, id})
      |> State.event({:control_from, from, p, id})
    end
  end

  defp gain_control(s, spell, id, duration) do
    o = State.permanent(s, id)

    if o.controller == spell.controller do
      s
    else
      %{s | effects: s.effects ++ [Map.merge(%{object: id, control: o.controller}, duration)]}
      |> State.update_permanent(id, &Object.controlled_by(&1, spell.controller))
      |> State.event({:gain_control, spell.controller, id})
      |> State.event({:control_from, o.controller, spell.controller, id})
    end
  end

  defp become(s, spell, id, changes) do
    # A static ability it gains about itself ("this creature gets +1/+1 for each artifact you
    # control") is an effect on it that lasts as long.
    {statics, changes} = Map.pop(changes, :statics, [])
    changes = land_abilities(changes, State.permanent(s, id))

    Enum.reduce(statics, State.add_effect(s, id, changes), fn static, s ->
      gained =
        static |> Map.drop([:affects, :condition]) |> Map.merge(Map.take(changes, [:until]))

      State.add_effect(s, id, gained)
    end)
    |> State.event({:become, spell.card.name, id})
  end

  # 305.7: a basic land type it gains in addition to its others gives it that type's mana ability.
  defp land_abilities(%{add_subtypes: added} = changes, %{card: card}) do
    mana =
      for type <- added,
          type not in card.subtypes,
          colour = Card.land_type_colour(type),
          do: %{kind: :mana, cost: [:tap], add: %{colour => 1}}

    if mana == [], do: changes, else: Map.update(changes, :abilities, mana, &(&1 ++ mana))
  end

  # 305.7: a land type that replaces the others takes the abilities away, and brings its own.
  defp land_abilities(%{set_subtypes: [type]} = changes, %{card: %{types: types}})
       when not is_map_key(changes, :set_types) do
    case :land in types && Card.land_type_colour(type) do
      colour when colour in [nil, false] ->
        changes

      colour ->
        mana = %{kind: :mana, cost: [:tap], add: %{colour => 1}}

        changes
        |> Map.put(:loses_abilities, true)
        |> Map.update(:abilities, [mana], &[mana | &1])
    end
  end

  defp land_abilities(changes, _object), do: changes

  # Exiled, then back as new objects (400.7) under their owners' control (or, flickered,
  # under the control of the spell's controller): they enter again.
  defp exile_and_return(s, kind, spell, ids, opts \\ []) do
    {exiled, s} =
      Enum.flat_map_reduce(ids, s, fn id, s ->
        object = State.permanent(s, id)
        {card, s} = State.leave_battlefield(s, object, :exile)
        # 111.8: a token that has left the battlefield can't come back.
        {if(card.token, do: [], else: [{object.owner, card.id}]), s}
      end)

    {attack?, opts} = Keyword.pop(opts, :attack)

    {back, s} =
      Enum.flat_map_reduce(exiled, s, fn {owner, id}, s ->
        controller =
          case kind do
            :flicker -> spell.controller
            # "Under an opponent's control": with two players, the one there is.
            :flicker_away -> State.next_player(s, spell.controller)
            _ -> owner
          end

        {o, s} = returned_to_battlefield(s, controller, id, opts)
        {if(o, do: [o.id], else: []), s}
      end)

    # 508.4: tapped and attacking.
    if attack?, do: attack_with(s, spell.controller, back), else: s
  end

  # 701.50a: to connive N, its controller draws N cards, then discards N cards; a +1/+1
  # counter on it for each nonland card discarded.
  defp connive(s, p, id, n) do
    # 614.1a: "instead you draw a card, then that creature connives", for each that says so.
    before = State.count_player_has(s, p, :draws_before_conniving)
    s = if before > 0, do: State.draw_n(s, p, Draws.number(s, p, before)), else: s
    s = s |> State.draw_n(p, Draws.number(s, p, n)) |> State.event({:connive, p, id})

    if n == 0 or State.hand(s, p) == [],
      do: s,
      else: {:choice, {:connive, p, id, n, 0}, s}
  end

  # The +1/+1 counters for the nonland cards discarded conniving.
  defp connived(s, creature, nonland) do
    if nonland > 0 and State.permanent(s, creature),
      do: add_counters(s, creature, :p1p1, nonland),
      else: s
  end

  defp add_counters(s, id, kind, n), do: State.add_counters(s, id, kind, n, putter(s, id))

  # 122.6a: who puts counters: the controller of the spell or ability resolving (608.2:
  # the top of the stack), else the permanent's controller.
  defp putter(s, id) do
    case s.stack do
      [top | _] -> top.controller
      [] -> State.permanent(s, id).controller
    end
  end

  # 122.1f: a player gets poison counters.

  # What proliferate can choose: permanents with counters, players with energy counters.
  defp proliferable(s) do
    for(o <- s.battlefield, Enum.any?(o.counters, fn {_, n} -> n > 0 end), do: {:permanent, o.id}) ++
      for p <- s.order,
          player = State.player(s, p),
          player.energy > 0 or player.experience > 0 or player.poison > 0,
          do: {:player, p}
  end

  # 701.6a: a countered spell is removed from the stack and put into its owner's graveyard.
  # 701.6b: a countered ability is removed from the stack.
  # 400.7: who controlled an object that has left the battlefield or the stack, or still
  # does.
  defp controller_of(s, id) do
    object =
      State.permanent(s, id) || Enum.find(s.stack, &(&1.id == id)) ||
        get_in(s.last_known, [id, :object])

    object && object.controller
  end

  defp gone?(s, {:permanent, id}), do: State.permanent(s, id) == nil

  # For "each card returned to your hand this way": a token or a copy isn't a card.
  defp returned_to_hand(s, _spell, %{token: true}), do: s
  defp returned_to_hand(s, _spell, %{copy: true}), do: s

  defp returned_to_hand(s, spell, object),
    do: State.event(s, {:returned_to_hand, spell.id, object.owner})

  defp counter(s, spell, id, to \\ nil) do
    countered = Enum.find(s.stack, &(&1.id == id))
    s = %{s | last_known: Map.put(s.last_known, id, %{object: countered})}

    # On its card, or given it by the mana spent to cast it (106.6).
    protected? =
      Characteristics.spell_has?(s, countered, :cant_be_countered) or
        Enum.any?(
          s.effects,
          &(&1[:object] == id and :cant_be_countered in Map.get(&1, :keywords, []))
        )

    # 101.2: or its controller's permanents say spells like it can't be, or any permanent that no
    # spell or ability can.
    nothing? =
      Characteristics.saying(s, :player_has) != [] and
        State.player_has?(s, countered.controller, :nothing_countered)

    protected? =
      protected? or nothing? or
        Enum.any?(Characteristics.saying(s, :spells_uncounterable), fn o ->
          o.controller == countered.controller and
            Enum.any?(
              o.card.spells_uncounterable,
              &Target.spell?(countered, &1, countered.controller, s)
            )
        end)

    # "Spells you control can't be countered this turn."
    protected? =
      protected? or
        Enum.any?(
          s.effects,
          &match?(
            %{player_flag: :spells_uncountered, player: p} when p == countered.controller,
            &1
          )
        )

    if nothing? or (countered.ability == nil and protected?),
      do: s,
      else: do_counter(s, spell, countered, id, to)
  end

  defp do_counter(s, spell, countered, id, to) do
    to = if to == :battlefield, do: {:battlefield, spell.controller}, else: to || :graveyard
    s = leave_stack(s, countered, to)
    s = State.event(s, {:counter, spell.card.name, countered.card.name, id})

    if countered.ability,
      do: State.event(s, {:countered_ability, id, countered.ability.source}),
      else: s
  end

  # A spell or ability leaves the stack for another zone without resolving: a copy or an
  # ability ceases to exist (707.10a), and a spell cast with flashback is exiled wherever
  # else it would go (702.34a).
  defp leave_stack(s, %Object{ability: ability, copy: copy, id: id}, _to)
       when ability != nil or copy,
       do: %{s | stack: Enum.reject(s.stack, &(&1.id == id))}

  # "Put that card onto the battlefield under your control instead."
  defp leave_stack(s, %Object{owner: owner, id: id}, {:battlefield, p}) do
    {card, s} = State.move(s, owner, :stack, id, :exile)
    s |> State.put_onto_battlefield(owner, :exile, card.id, controller: p) |> elem(1)
  end

  defp leave_stack(s, %Object{owner: owner, id: id} = spell, to) do
    # "If it would be put into your graveyard, exile it instead" is about the graveyard only.
    then = to == :graveyard && spell.then_exile

    to =
      case off_stack(%{spell | then_exile: then}) do
        :graveyard -> to
        instead -> instead
      end

    case to do
      :library_bottom ->
        s |> State.move(owner, :stack, id, :library, :bottom) |> elem(1)

      :exile ->
        {exiled, s} = State.move(s, owner, :stack, id, :exile)
        State.event(s, {:exiled_card, owner, exiled.id})

      # Its owner knows the card on top now.
      :library_top ->
        s
        |> State.move(owner, :stack, id, :library, :top)
        |> elem(1)
        |> State.update_player(owner, &%{&1 | known_top: &1.known_top + 1})

      to ->
        s |> State.move(owner, :stack, id, to) |> elem(1)
    end
  end

  # Not targeted, so hexproof doesn't matter; it's always their own anyway.
  defp returnable(s, spell, p, requirement) do
    source = spell.ability && spell.ability.source

    for o <- s.battlefield,
        o.controller == p,
        Target.matches?(s, o, requirement, p, source),
        do: o
  end

  # "A card named ~": named as the source is.
  defp named_self(groups, name) when is_list(groups),
    do:
      for(
        group <- groups,
        do: for(f <- group, do: if(f == {:named, :self}, do: {:named, name}, else: f))
      )

  defp named_self(filter, _name), do: filter

  # "A card with the same name as that creature".
  defp named_as_target(groups, spell, s) when is_list(groups),
    do: Enum.map(groups, &target_filters(&1, spell, s))

  defp named_as_target(filter, _spell, _s), do: filter

  # What may be the source of damage to come: what's on the stack, then permanents, `p`'s opponents'
  # before their own, those attacking first.
  defp shield_sources(s, p, {:shield, %{by: {:chosen, what}}}) when what != nil do
    for id <- sources(s, p),
        o = State.permanent(s, id) || Enum.find(s.stack, &(&1.id == id)),
        Damage.deals?(s, o, [what], p, nil),
        do: id
  end

  defp shield_sources(s, p, _then), do: sources(s, p)

  # Who and what a shield is about, as `Doppelgang.Damage` compares them.
  # (What was chosen as the source entered.)
  defp shield_side(s, spell, {:chosen, :chosen_colour}) do
    case shield_side(s, spell, [:chosen_colour]) do
      [one] -> {:chosen, one}
      [] -> []
    end
  end

  defp shield_side(s, spell, {both, side}) when both in [:or_to, :or_by] do
    case shield_side(s, spell, side) do
      [] -> []
      side -> {both, side}
    end
  end

  defp shield_side(s, spell, sides) when is_list(sides) do
    source = if spell.ability, do: spell.ability.source, else: spell.id

    Enum.flat_map(sides, fn
      :you ->
        [{:player, spell.controller}]

      :source ->
        [{:permanent, source}]

      :subject ->
        for id when id != nil <- [spell.ability && spell.ability.subject], do: {:permanent, id}

      :attached ->
        for id when is_integer(id) <- [attached_to(s, source)], do: {:permanent, id}

      chosen when chosen in [:chosen_colour, :chosen_type] ->
        Damage.chosen(chosen, known(s, source))

      {:all, requirement} ->
        [{:all, with_targets(requirement, spell, s)}]

      {:each, indices} ->
        Enum.flat_map(indices, &shield_target(s, spell, &1))

      {:each_from, i} ->
        spell.targets
        |> Enum.with_index()
        |> Enum.drop(i)
        |> Enum.flat_map(fn {_, k} -> shield_target(s, spell, k) end)

      i when is_integer(i) ->
        shield_target(s, spell, i)

      other ->
        [other]
    end)
  end

  defp shield_side(_s, _spell, side), do: side

  defp shield_target(s, spell, i) do
    target = Enum.at(spell.targets, i)
    if target != nil and legal_target?(s, spell, i, target), do: [target], else: []
  end

  defp sources(s, p) do
    on_stack =
      for o <- s.stack, do: {if(o.ability, do: o.ability.source, else: o.id), o.controller}

    permanents =
      s.battlefield
      |> Enum.sort_by(&{&1.id not in s.attackers, not Characteristics.creature?(s, &1), &1.id})
      |> Enum.map(&{&1.id, &1.controller})

    {theirs, own} = Enum.split_with(on_stack ++ permanents, fn {_, q} -> q != p end)
    for({id, _} <- theirs ++ own, id != nil, do: id) |> Enum.uniq()
  end

  defp may_play(s, spell, p, cards, {said, what, pay, who}) do
    until =
      case said do
        :this_turn -> s.turn
        :next_turn -> State.next_turn_of(s, p)
        :next_end_step -> {:end_step, State.next_end_step_turn(s, p)}
        :next_upkeep -> {:before_turn, State.next_turn_of(s, p)}
        :in_next_turn -> {:in_turn, State.next_turn_of(s, p)}
        :next_combat -> {:combat_of, State.next_turn_of(s, p)}
        :exiled -> :exiled
        {:while, condition} -> {:while, condition, p}
        :while_controlled -> while_controlled(s, spell, p)
        :while_controlled_on_your_turn -> {:turn_of, p, while_controlled(s, spell, p)}
        :until_another -> :until_another
        :lore_turns -> {:lore, spell.ability.source}
      end

    cards
    |> Enum.reduce(s, fn {:exiled_card, owner, id}, s ->
      if Enum.any?(State.player(s, owner).exile, &(&1.id == id)),
        do:
          State.may_play(
            s,
            case who do
              :owner -> owner
              i when is_integer(i) -> who(s, spell, i)
              _ -> p
            end,
            id,
            case until do
              :until_another -> {:until_another, spell.ability.source, id}
              # "Its owner may play it until the end of their next turn".
              _ when who == :owner and said == :next_turn -> State.next_turn_of(s, owner)
              until -> until
            end,
            case what do
              {:one_of, what} -> {:some_of, 1, what, spell.id}
              {:up_to, n, what} -> {:some_of, n, what, spell.id}
              what -> what
            end,
            pay
          ),
        else: s
    end)
  end

  # The effect with `value` for the atom `name`, wherever it's said.
  defp chosen_as(name, name, value), do: value

  defp chosen_as(t, name, value) when is_tuple(t),
    do: t |> Tuple.to_list() |> chosen_as(name, value) |> List.to_tuple()

  defp chosen_as(l, name, value) when is_list(l), do: Enum.map(l, &chosen_as(&1, name, value))
  defp chosen_as(x, _name, _value), do: x

  # The cards that may be found for an offer besides those `found`: each of another name (201.2).
  defp offerable(s, p, offer, found) do
    cards = for zone <- offer.zones, o <- Map.fetch!(State.player(s, p), zone), do: o
    # (`differ`: what no two of them may have alike, their names unless it's said.)
    said =
      case Map.get(offer, :differ, :name) do
        nil -> & &1.id
        field -> &Map.fetch!(&1.card, field)
      end

    known = for o <- cards, o.id in found, do: said.(o)
    for o <- cards, said.(o) not in known, search_match?(o.card, offer.of), do: o
  end

  defp of_colour(s, p, ids, colour),
    do: for(o <- State.player(s, p).library, o.id in ids, colour in Card.colours(o.card), do: o)

  # Where each of the cards offered goes, from wherever it is.
  defp offered_to(s, p, id, :library) do
    case State.locate(s, id) do
      {_, :library} -> s
      {q, zone} -> s |> State.move(q, zone, id, :library) |> elem(1)
      # From outside the game.
      nil -> s |> State.move(p, :sideboard, id, :library) |> elem(1)
    end
  end

  defp offered_to(s, p, id, to) when to in [:hand, :graveyard] do
    zone = with {_, zone} <- State.locate(s, id), do: zone
    {o, s} = State.move(s, p, zone || :sideboard, id, to)
    event = if to == :hand, do: :search_to_hand, else: :search_to_graveyard
    State.event(s, {event, p, o.card.name})
  end

  defp offered_to(s, p, id, :battlefield) do
    {_, zone} = State.locate(s, id)
    s |> State.put_onto_battlefield(p, zone, id, []) |> elem(1)
  end

  defp offered_to(s, p, id, :battlefield_tapped),
    do: s |> State.put_onto_battlefield(p, :library, id, tapped: true) |> elem(1)

  defp offered_to(s, _p, _id, stays) when stays in [:sideboard, :cast_free], do: s

  # The cards in `p`'s hand drawn this turn.
  defp drawn_now(s, p), do: for(o <- State.hand(s, p), o.drawn == s.turn, do: o)

  # The search goes on by the player who began it ("that player may search their library for ...").
  # What an Aura or Equipment found is put onto the battlefield attached to: the source, what the
  # ability is about, or a target.
  defp attached_host(spell, :source), do: spell.ability.source
  defp attached_host(spell, :subject), do: spell.ability.subject

  defp attached_host(spell, i) when is_integer(i),
    do: with({:permanent, id} <- Enum.at(spell.targets, i), do: id, else: (_ -> nil))

  defp their_search(%{controller: p}, p, search), do: search
  defp their_search(_spell, p, search), do: {:as_player, p, search}

  # "~ can't be copied."
  defp copied_spell(s, original, n, spell) do
    if :uncopyable in original.card.keywords and original.ability == nil,
      do: s,
      else: do_copy_spell(s, original, n, spell)
  end

  defp do_copy_spell(s, %{id: id} = original, n, spell) do
    p = spell.controller

    copy = %{
      original
      | id: s.next_id,
        copy: true,
        controller: p,
        cast_from: nil,
        as_cast: %{}
    }

    s = %{s | stack: [copy | s.stack], next_id: s.next_id + 1}
    s = State.event(s, {:copy, p, copy.card.name, copy.id})
    left = [{:copy_spell, id, n - 1}]

    case for({t, i} <- Enum.with_index(copy.targets), t != nil, do: i) do
      [] -> apply_effect(s, {:copy_spell, id, n - 1}, spell, nil)
      indices -> {:choice, {:retarget, p, copy.id, indices, left}, s}
    end
  end

  # "With mana value X or less": the X of the spell or ability that searches.
  defp search_x(groups, x) when is_list(groups),
    do:
      for(
        group <- groups,
        do:
          for(
            f <- group,
            do: if(f == {:max_mana_value, :x}, do: {:max_mana_value, x || 0}, else: f)
          )
      )

  defp search_x(filter, _x), do: filter

  # Cards in `p`'s library the search allows.
  defp searchable(s, p, filter),
    do: for(o <- State.player(s, p).library, search_match?(o.card, filter), do: o)

  # A card meeting every requirement of any one of the groups (`Doppelgang.Target.card_holds?/2`).
  defp search_match?(card, groups) when is_list(groups),
    do:
      Enum.any?(groups, fn group -> Enum.all?(group, &Doppelgang.Target.card_holds?(card, &1)) end)

  defp search_match?(card, %{types: types, basic: basic?}) do
    Card.land?(card) and (types == :any or Enum.any?(card.subtypes, &(&1 in types))) and
      (not basic? or :basic in card.supertypes)
  end

  # 614.1a: "you get that many plus one {E} instead", for each permanent that says so.
  defp more_energy(_s, _p, 0), do: 0

  defp more_energy(s, p, n) do
    for %{controller: ^p, card: %{replacements: said}} <- s.battlefield,
        %{event: :energy, change: {:plus, k}} <- said,
        reduce: n,
        do: (n -> n + k)
  end

  defp pay_energy(s, p, n), do: State.pay_energy(s, p, n)

  # Every way to arrange the looked-at cards: which go away (to the bottom or the
  # graveyard), and the order of those kept on top and, for scry, of those on the bottom.
  defp arrangements(kind, cards) do
    ids = Enum.map(cards, & &1.id)

    if length(ids) <= @max_arranged do
      for away <- subsets(ids),
          top <- permutations(ids -- away),
          bottom <- if(kind == :scry, do: permutations(away), else: [away]),
          do: {kind, top, bottom}
    else
      # Too many to list (`Doppelgang.act/2` checks these by `arranged?/3` instead): the ones
      # that keep every card on top, and those that send one away.
      for away <- [[] | Enum.map(ids, &[&1])],
          top <- Enum.take(permutations_of(ids -- away), @max_orders),
          do: {kind, top, away}
    end
  end

  defp permutations_of(ids), do: distinct_orders(ids, Map.new(ids, &{&1, &1}))

  @doc """
  Whether `action` arranges the `cards` looked at by a scry or surveil: each card in exactly one
  of the two lists.
  """
  def arranged?(cards, top, bottom),
    do: Enum.sort(Enum.map(cards, & &1.id)) == Enum.sort(top ++ bottom)

  defp subsets([]), do: [[]]
  defp subsets([x | rest]), do: for(s <- subsets(rest), t <- [s, [x | s]], do: t)

  # Every way to take between `min` and `max` (or `:any`) of `ids`, fewest first. Listing them
  # all grows as the binomial of the pool, so a big pool gets a bounded set instead: the
  # smallest and the largest legal sizes, with every one of the smallest size and the first
  # cards in order for the sizes between.
  @max_selections 512
  defp selections(ids, min, max) do
    n = length(ids)
    min = min(min, n)
    max = if max == :any, do: n, else: min(max, n)

    sizes = if min <= max, do: Enum.to_list(min..max//1), else: []

    if selection_count(n, sizes, 0) <= @max_selections do
      for size <- sizes, set <- combinations(ids, size), do: set
    else
      edge = Enum.uniq([min, max])

      listed =
        for size <- edge,
            selection_count(n, [size], 0) <= @max_selections,
            set <- combinations(ids, size),
            do: set

      prefixes = for size <- sizes, do: Enum.take(ids, size)
      singles = if min <= 1 and max >= 1, do: Enum.map(ids, &[&1]), else: []
      Enum.uniq(listed ++ singles ++ prefixes)
    end
  end

  defp selection_count(_n, [], total), do: total

  defp selection_count(_n, _sizes, total) when total > @max_selections, do: total

  defp selection_count(n, [size | sizes], total),
    do: selection_count(n, sizes, total + binomial(n, size))

  defp binomial(n, k),
    do: Enum.reduce(1..max(k, 1)//1, 1, fn i, acc -> div(acc * (n - k + i), i) end)

  defp combinations(_ids, 0), do: [[]]
  defp combinations([], _size), do: []

  defp combinations([x | rest], size),
    do: for(t <- combinations(rest, size - 1), do: [x | t]) ++ combinations(rest, size)

  defp permutations([]), do: [[]]
  defp permutations(xs), do: for(x <- xs, rest <- permutations(xs -- [x]), do: [x | rest])

  # The objects with these ids, in this order.
  # The permission of a may_play_exiled for the one card chosen.
  defp choose_exiled(s, _spell, p, {owner, id}, {until, what, pay, who}) do
    until =
      case until do
        :this_turn -> s.turn
        :next_turn -> State.next_turn_of(s, p)
        :next_end_step -> {:end_step, State.next_end_step_turn(s, p)}
        :exiled -> :exiled
      end

    State.may_play(s, if(who == :owner, do: owner, else: p), id, until, what, pay)
  end

  defp put_on_top(s, p, id) do
    State.update_player(s, p, fn player ->
      {card, others} = Enum.split_with(player.library, &(&1.id == id))
      known? = Enum.any?(Enum.take(player.library, player.known_top), &(&1.id == id))
      known = if known?, do: player.known_top, else: player.known_top + 1
      %{player | library: card ++ others, known_top: known}
    end)
  end

  defp pick(objects, ids), do: Enum.map(ids, fn id -> Enum.find(objects, &(&1.id == id)) end)

  defp choosable(hand, :noncreature_nonland),
    do: Enum.reject(hand, &(Card.creature?(&1.card) or Card.land?(&1.card)))

  defp choosable(hand, :any), do: hand
  defp choosable(hand, {:ids, ids}), do: Enum.filter(hand, &(&1.id in ids))
  defp choosable(hand, :nonland), do: Enum.reject(hand, &Card.land?(&1.card))

  defp choosable(hand, {:types, types}),
    do: Enum.filter(hand, fn o -> Enum.any?(types, &(&1 in o.card.types)) end)

  # "A nonland card from it or a card from their graveyard": the cards of the hand.
  defp choosable(hand, {:or_graveyard, kind}), do: choosable(hand, kind)

  defp choosable(hand, {kind, {:max_mana_value, n}}),
    do: Enum.filter(choosable(hand, kind), &(Card.mana_value(&1.card) <= n))

  defp or_graveyard(s, p, {:or_graveyard, _}), do: State.player(s, p).graveyard
  defp or_graveyard(_s, _p, _kind), do: []

  # Discarding moves a card from its owner's hand to their graveyard.
  defp sacrificeable(s, p, kind) do
    for o <- s.battlefield,
        o.controller == p,
        sacrificeable?(s, o, kind),
        not Characteristics.has?(s, o, :cant_be_sacrificed),
        do: o
  end

  defp sacrificeable?(_s, _o, :permanent), do: true
  defp sacrificeable?(s, o, :creature), do: Characteristics.creature?(s, o)

  defp sacrificeable?(s, o, :nontoken_creature),
    do: Characteristics.creature?(s, o) and not o.token

  defp sacrificeable?(_s, o, :nontoken_permanent), do: not o.token

  # "A creature with the greatest power among creatures they control": ties all qualify.
  defp sacrificeable?(s, o, {:greatest_power, :creature}) do
    mine =
      for c <- s.battlefield, c.controller == o.controller, Characteristics.creature?(s, c), do: c

    Characteristics.creature?(s, o) and
      Enum.all?(mine, &(Characteristics.power(s, &1) <= Characteristics.power(s, o)))
  end

  # "A creature or land": a requirement (`Doppelgang.Target`).
  defp sacrificeable?(s, o, requirement), do: Target.matches?(s, o, requirement, o.controller)

  defp dig_match?(_card, nil), do: true

  defp dig_match?(card, %{type: {:none_of, types}}),
    do: not Enum.any?(types, &(&1 in card.types))

  defp dig_match?(card, %{type: type, max_power: power} = filter) do
    kind? =
      Enum.any?(List.wrap(type), fn
        :land -> Card.land?(card)
        :creature -> Card.creature?(card)
        :permanent -> not Card.instant?(card) and not Card.sorcery?(card)
        other -> other in card.types
      end)

    limit = Map.get(filter, :max_mana_value)

    kind? and (power == nil or (Card.creature?(card) and card.power <= power)) and
      (limit == nil or Card.mana_value(card) <= limit)
  end

  # With a choice of how many, that many becomes the spell's X.
  defp done_discarding(s, id, true, _k, rest),
    do: run(s, Enum.find(s.stack, &(&1.id == id)), rest)

  defp done_discarding(s, id, false, k, rest), do: run_chosen(s, id, k, rest)

  defp discard(s, p, id) do
    card = Enum.find(State.hand(s, p), &(&1.id == id))

    if State.player_has?(s, p, :discards_to_library_top) and
         State.discarded_to(s, p, card) == :graveyard do
      {o, s} = State.move(s, p, :hand, id, :library, :top)

      s
      |> State.update_player(p, &%{&1 | known_top: &1.known_top + 1})
      |> State.event({:discard, p, o.card.name, o.id})
      |> Map.update!(:on_top_for_now, &(&1 ++ [{p, o.id}]))
    else
      s |> State.discard(p, id) |> elem(1)
    end
  end

  # A card chosen from the hand goes to the graveyard, or to the bottom of the library.
  defp put_away(s, p, id, {:library_bottom, _}) do
    {moved, s} = State.move(s, p, :hand, id, :library)
    to_bottom(s, p, [moved.id])
  end

  defp put_away(s, p, id, _kind), do: discard(s, p, id)

  # A player whose permanents say spells and abilities of their opponents can't make them
  # discard (`:cant_discard_by_opponents`) or sacrifice (`:cant_sacrifice_by_opponents`).
  defp shielded?(s, spell, p, flag), do: spell.controller != p and State.player_has?(s, p, flag)

  defp sacrifice_choice(s, p, n, kind) do
    case sacrificeable(s, p, kind) do
      [] -> s
      _ -> {:choice, {:sacrifice_n, p, n, kind}}
    end
  end

  defp as_transforming(s, {:emblem, triggers, statics}, _spell, o),
    do: emblem(s, o.controller, o, triggers, statics)

  # 114.1, 114.4: an emblem in its owner's command zone, its triggered abilities working
  # from there for the rest of the game (kept as abilities waiting for their events).
  # Its static abilities are effects on what they affect for the rest of the game, ones
  # that apply to later permanents too (`Doppelgang.Characteristics.effects_on/2`).
  # 114.3: it has no characteristics but its abilities, so it's a colourless source.
  # (Its static abilities say what they affect once: `Characteristics.affects?/4`.)
  defp emblem(s, p, o, triggers, statics) do
    card = o.card.name <> " emblem"
    s = delayed(s, Enum.map(triggers, &Map.put(&1, :until, :game)), p, nil, card)

    for static <- statics, reduce: s do
      # What the player has ("You have no maximum hand size"), or cards in their graveyard do.
      s when is_map_key(static, :player_has) ->
        State.update_player(s, p, &%{&1 | has: Enum.uniq(static.player_has ++ &1.has)})

      # "You may play lands and cast permanent spells from your graveyard."
      s when is_map_key(static, :graveyard_casting) ->
        State.add_effect(s, nil, Map.merge(static, %{player: p, until: :game}))

      s when is_map_key(static, :spells_are) ->
        has = for said <- static.spells_are, do: {:spells_are, said}
        State.update_player(s, p, &%{&1 | has: Enum.uniq(has ++ &1.has)})

      s when is_map_key(static, :graveyard_retrace) ->
        State.add_effect(s, nil, Map.merge(static, %{player: p, until: :game}))

      s ->
        changes =
          static
          |> Map.drop([:condition, :affects])
          |> Map.merge(%{emblem: %{controller: p, affects: static.affects}, until: :game})

        State.add_effect(s, nil, changes)
    end
  end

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

  # Not a target: the ability's source, or what it's about ("that creature deals damage
  # equal to its power to target creature").
  # The id of the target that may be exiled instead of a card from the hand.
  defp chosen_creature(s, spell, {:exile_until, i}) when i != nil do
    with {:permanent, id} = target <- Enum.at(spell.targets, i),
         true <- legal_target?(s, spell, i, target),
         do: id,
         else: (_ -> nil)
  end

  defp chosen_creature(_s, _spell, _action), do: nil

  defp not_targeted(%{ability: %{source: id}}, :source), do: id
  defp not_targeted(%{ability: %{subject: id}}, :subject), do: id
  defp not_targeted(_spell, _index), do: nil

  # What the Aura that's the source is on ("enchanted creature fights ...").
  defp fight_target(s, spell, :attached) do
    with id when is_integer(id) <- attached_to(s, spell.ability.source),
         do: State.permanent(s, id),
         else: (_ -> nil)
  end

  defp fight_target(s, spell, :source), do: State.permanent(s, spell.ability.source)
  defp fight_target(s, spell, :subject), do: State.permanent(s, spell.ability.subject)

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

  defp creature_types(s, o),
    do: Enum.filter(Characteristics.subtypes(s, o), &Doppelgang.Oracle.Words.creature_type?/1)

  defp cascade(s, spell, p, filters, n, pay) do
    {passed, found} =
      Enum.split_while(State.player(s, p).library, fn o ->
        Card.mana_value(o.card) >= n or
          not Enum.all?(filters, &Doppelgang.Target.card_holds?(o.card, &1))
      end)

    {passed, rng} = shuffled(Enum.map(passed, & &1.id), s.rng)

    s =
      %{s | rng: rng}
      |> to_bottom(p, passed)
      |> State.event({:cascade, p, length(passed)})

    case found do
      [] ->
        s

      [card | _] ->
        {exiled, s} = State.move(s, p, :library, card.id, :exile)
        s = State.event(s, {:exile_top, p, exiled.card.name})

        if cast_methods(s, p, exiled, pay) != [],
          do:
            {:choice,
             {:may, p, [{:cast_card, {:card, exiled.id}, pay}], [],
              [{:exiled_to_bottom, exiled.id}]}, s},
          else: apply_effect(s, {:exiled_to_bottom, exiled.id}, spell, {:player, p})
    end
  end

  # Whether a term is anywhere in an effect's.
  defp mentions?(term, term), do: true
  defp mentions?(list, term) when is_list(list), do: Enum.any?(list, &mentions?(&1, term))

  defp mentions?(tuple, term) when is_tuple(tuple),
    do: tuple |> Tuple.to_list() |> mentions?(term)

  defp mentions?(map, term) when is_map(map) and not is_struct(map),
    do: map |> Map.values() |> mentions?(term)

  defp mentions?(_, _term), do: false
end
