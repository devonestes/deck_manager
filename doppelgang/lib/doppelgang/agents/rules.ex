defmodule Doppelgang.Agents.Rules do
  @moduledoc """
  A hand-written agent. Cards are judged by what they do (`Doppelgang.Card.role/1`:
  a creature, a damage spell, a counter spell, a discard spell, a land of
  some colour), not by name, so the rules carry over to similar cards.

    * Play or draw: draws (option `play_or_draw:`). In the Bolt and
      Counterspell mirror, drawing won 54% against an otherwise identical
      agent that played.
    * Mulligan: keeps 2–5 lands in seven; keeps anything after two mulligans.
    * Bottom and discard: gets rid of whatever it has most of. Lands go first
      when it has more than 3 in 7 in hand, or 6 or more counting the
      battlefield.
    * Lands: plays one whenever it can, picking the colour its hand needs
      most (enough for two of each spell in it).
    * Mana: never taps a land except to pay for a spell, and then only the
      colour the cost asks for, keeping blue for last.
    * Its own turn: discard spells first, in the first main phase; then
      creatures, in the first main phase if none of its creatures can
      attack, otherwise after combat.
    * Discard spells: cast when the chance the opponent holds a noncreature,
      nonland card is at least 25%. Takes their burn if it has creatures to
      protect, otherwise their counter spells first.
    * Burn: at the opponent's face if the burn it can cast now is lethal;
      otherwise at their best creature (an attacking one first), and at
      their face only when they have none. A creature is burned when it
      attacks, in the opponent's end step, or whenever they can't counter
      it. Burn at the face is cast when the opponent can't counter it (they
      can't make UU, or card counting says they hold no counter spell);
      otherwise when the chance they hold one is at most `end_step_risk:` in
      their end step (default 1.0, always) or `bolt_risk:` at other times
      (default 0.0, never). Never on top of its own spell.
    * Counter spells: counters the opponent's spell on top of the stack if
      it targets one of its spells, or if it's burn aimed at it that would
      leave it at `counter_at:` life or less (default 6). With two or more
      counter spells it also counters any burn aimed at it or its creatures,
      any creature spell and any discard spell. With one, it counters a
      creature spell if the opponent already has at least as many creatures,
      and a discard spell if that would take something else.
    * Attacking: keeps back enough creatures to stop the opponent's
      creatures killing it next turn (attackers stay tapped through their
      turn), then attacks with the rest if the opponent has no untapped
      creatures, has fewer than it attacks with, or if it's ahead on life or
      on creatures, so trades are fine.
    * Blocking: when the attack would be lethal, would leave it at
      `block_at:` life or less (default 12), or when it has at least as many
      creatures as the attacker, blocks the biggest attackers one each with
      its cheapest creatures.
    * Dividing damage among blockers: kills as many of them as it can.
    * Card counting (`Doppelgang.Knowledge`) uses the opponent's decklist,
      which `Doppelgang.Game` passes in unless decklists are closed.
      `counting: false` turns it off: it then assumes the opponent always
      holds a counter spell.
  """

  @behaviour Doppelgang.Agent

  alias Doppelgang.{Card, Decision, Knowledge}

  @impl true
  def init(_player, opts) do
    %{
      play_or_draw: Keyword.get(opts, :play_or_draw, :draw),
      counter_at: Keyword.get(opts, :counter_at, 6),
      block_at: Keyword.get(opts, :block_at, 12),
      opponent_deck: Keyword.get(opts, :opponent_deck),
      counting: Keyword.get(opts, :counting, true),
      bolt_risk: Keyword.get(opts, :bolt_risk, 0.0),
      end_step_risk: Keyword.get(opts, :end_step_risk, 1.0)
    }
  end

  @impl true
  def choose(view, %Decision{} = decision, config), do: {decide(view, decision, config), config}

  defp decide(_view, %Decision{kind: :play_or_draw}, config), do: config.play_or_draw

  defp decide(view, %Decision{kind: :mulligan, options: options}, _config) do
    lands = Enum.count(view.hand, &Card.land?(&1.card))
    keep? = view.players[view.player].mulligans >= 2 or lands in 2..5
    if keep? or :mulligan not in options, do: :keep, else: :mulligan
  end

  defp decide(view, %Decision{kind: :bottom}, _config), do: {:bottom, excess(view).id}
  defp decide(view, %Decision{kind: :discard}, _config), do: {:discard, excess(view).id}

  defp decide(view, %Decision{kind: :target, options: options, context: context}, _config) do
    target =
      case context.requirement do
        :any ->
          # The spell being cast is on the stack now, not in hand: count it too.
          burn_target(view, 1)

        :spell ->
          spell =
            Enum.find(view.stack, &(&1.controller != view.player and &1.id != context.spell))

          spell && {:spell, spell.id}

        :opponent ->
          {:player, opponent(view)}
      end

    face = {:target, {:player, opponent(view)}}

    cond do
      {:target, target} in options -> {:target, target}
      face in options -> face
      true -> hd(options)
    end
  end

  defp decide(view, %Decision{kind: :pay, options: options, context: %{cost: cost}}, _config) do
    from_pool = for {:pay, colour} <- options, do: colour

    cond do
      colour = Enum.find(from_pool, &(&1 in cost)) -> {:pay, colour}
      from_pool != [] -> {:pay, hd(from_pool)}
      true -> tap_for(view, options, Enum.find(cost, &is_atom/1))
    end
  end

  defp decide(view, %Decision{kind: :priority, options: options}, config) do
    land_to_play(view, options) || counter_to_cast(view, options, config) ||
      burn_to_cast(view, options, config) || discard_to_cast(view, options, config) ||
      creature_to_cast(view, options) || :pass
  end

  defp decide(view, %Decision{kind: :attack, context: %{declared: declared}}, _config) do
    case Enum.find(attack_plan(view), &(&1 not in declared)) do
      nil -> :done
      id -> {:attack, id}
    end
  end

  defp decide(view, %Decision{kind: :block, options: options, context: %{blocks: blocks}}, config) do
    view
    |> block_plan(config)
    |> Enum.find(fn {b, a} = block -> {:block, b, a} in options and block not in blocks end)
    |> case do
      nil -> :done
      {blocker, attacker} -> {:block, blocker, attacker}
    end
  end

  defp decide(view, %Decision{kind: :assign_damage, options: options}, _config) do
    Enum.max_by(options, fn {:assign, split} ->
      Enum.count(split, fn {id, n} ->
        blocker = object(view.battlefield, id)
        n > 0 and n >= blocker.card.toughness - blocker.damage
      end)
    end)
  end

  defp decide(view, %Decision{kind: :choose_discard} = decision, _config) do
    order =
      if creatures?(view),
        do: [:burn, :counter, :discard, :other],
        else: [:counter, :burn, :discard, :other]

    Enum.min_by(decision.options, fn {:choose, id} ->
      card = object(decision.context.revealed, id).card
      Enum.find_index(order, &(&1 == Card.role(card))) || length(order)
    end)
  end

  ## Priority

  defp land_to_play(view, options) do
    lands = for {:play_land, id} <- options, do: object(view.hand, id)

    if lands != [] do
      deficit = colour_deficit(view)

      land =
        Enum.max_by(lands, fn land ->
          land |> colours() |> Enum.map(&Map.get(deficit, &1, 0)) |> Enum.max(fn -> 0 end)
        end)

      {:play_land, land.id}
    end
  end

  # How many more sources of each colour the hand wants: enough for two of each spell.
  defp colour_deficit(view) do
    sources = my_lands(view) |> Enum.flat_map(&colours/1) |> Enum.frequencies()

    view.hand
    |> Enum.reject(&Card.land?(&1.card))
    |> Enum.group_by(& &1.card.name)
    |> Enum.flat_map(fn {_, copies} ->
      copies |> Enum.take(2) |> Enum.flat_map(&Card.coloured_symbols(&1.card))
    end)
    |> Enum.frequencies()
    |> Map.new(fn {colour, n} -> {colour, n - Map.get(sources, colour, 0)} end)
  end

  defp counter_to_cast(view, options, config) do
    with [top | _] <- view.stack,
         true <- top.controller != view.player,
         true <- threat?(view, top, config),
         id when id != nil <- castable(view, options, :counter) do
      {:cast, id}
    else
      _ -> nil
    end
  end

  defp threat?(view, spell, config) do
    me = view.player
    mine = for s <- view.stack, s.controller == me, do: {:spell, s.id}
    my_creatures = for c <- creatures(view, me), do: {:permanent, c.id}
    counters = count(view.hand, :counter)

    targets_mine? = Enum.any?(spell.targets, &(&1 in mine))

    case Card.role(spell.card) do
      _ when targets_mine? ->
        true

      :burn ->
        damage =
          for {:damage, n, i} <- spell.card.spell.effects,
              Enum.at(spell.targets, i) == {:player, me},
              reduce: 0,
              do: (total -> total + n)

        at_my_creature? = Enum.any?(spell.targets, &(&1 in my_creatures))

        (damage > 0 and (view.players[me].life - damage <= config.counter_at or counters >= 2)) or
          (at_my_creature? and counters >= 2)

      :creature ->
        counters >= 2 or length(creatures(view, opponent(view))) >= length(my_creatures)

      :discard ->
        # Something other than the counter spell answering it that the discard could take.
        others = Enum.count(view.hand, &(not Card.creature?(&1.card) and not Card.land?(&1.card)))
        counters >= 2 or others >= 2

      _ ->
        false
    end
  end

  # The chance the opponent holds a counter spell, by card counting. Without their
  # decklist (or with `counting: false`) it assumes they do.
  defp counter_risk(view, config) do
    if knows_deck?(config),
      do:
        Knowledge.chance_in_hand(
          view,
          opponent(view),
          config.opponent_deck,
          &(Card.role(&1) == :counter)
        ),
      else: 1.0
  end

  defp knows_deck?(config), do: config.counting and config.opponent_deck != nil

  # Lethal at their face, else their best creature, else their face. `casting` is
  # burn already on its way (cast but still being targeted).
  defp burn_target(view, casting \\ 0) do
    opponent = opponent(view)

    cond do
      lethal?(view, casting) ->
        {:player, opponent}

      (theirs = creatures(view, opponent)) != [] ->
        best =
          Enum.max_by(theirs, fn c ->
            {if(c.id in view.attackers, do: 1, else: 0), c.card.power, c.card.toughness}
          end)

        {:permanent, best.id}

      true ->
        {:player, opponent}
    end
  end

  defp lethal?(view, casting \\ 0) do
    burn = count(view.hand, :burn)
    red = available(view, view.player, :R)
    view.players[opponent(view)].life <= 3 * min(burn + casting, red)
  end

  defp burn_to_cast(view, options, config) do
    on_top_of_mine? = match?([%{controller: c} | _] when c == view.player, view.stack)
    id = castable(view, options, :burn)

    if id && not on_top_of_mine? do
      opponent = opponent(view)

      risk =
        if available_untapped(view, opponent, :U) >= 2, do: counter_risk(view, config), else: 0.0

      their_end_step? = view.active == opponent and view.step == :end

      cast? =
        case burn_target(view) do
          {:permanent, creature} ->
            attacking? = view.active == opponent and creature in view.attackers
            attacking? or their_end_step? or risk == 0.0

          {:player, _} ->
            cond do
              lethal?(view) or risk == 0.0 -> true
              their_end_step? -> risk <= config.end_step_risk
              true -> risk <= config.bolt_risk
            end
        end

      if cast?, do: {:cast, id}
    end
  end

  defp discard_to_cast(view, options, config) do
    id = castable(view, options, :discard)
    opponent = opponent(view)

    if id && view.step == :main1 && view.players[opponent].hand > 0 do
      chance =
        if knows_deck?(config),
          do:
            Knowledge.chance_in_hand(view, opponent, config.opponent_deck, fn card ->
              not Card.creature?(card) and not Card.land?(card)
            end),
          else: 1.0

      if chance >= 0.25, do: {:cast, id}
    end
  end

  # Creatures go down before combat only if none of its creatures could attack.
  defp creature_to_cast(view, options) do
    id = castable(view, options, :creature)

    if id && (view.step == :main2 or (view.step == :main1 and can_attack(view) == [])),
      do: {:cast, id}
  end

  defp castable(view, options, role) do
    Enum.find_value(options, fn
      {:cast, id} -> if Card.role(object(view.hand, id).card) == role, do: id
      _ -> nil
    end)
  end

  ## Combat

  # Attacks with every creature not needed to block next turn, if attacking is worth it.
  defp attack_plan(view) do
    me = view.player
    opponent = opponent(view)
    attackers = can_attack(view)
    mine = creatures(view, me)
    theirs = creatures(view, opponent)
    their_blockers = Enum.reject(theirs, & &1.tapped)

    # Next turn all their creatures may attack. Each creature of ours that isn't
    # tapped from attacking can block one: keep back enough that the rest can't kill us.
    their_powers = theirs |> Enum.map(& &1.card.power) |> Enum.sort(:desc)
    staying = length(mine) - length(attackers)

    keep =
      Enum.find(0..length(attackers), length(attackers), fn kept ->
        their_powers |> Enum.drop(staying + kept) |> Enum.sum() < view.players[me].life
      end)

    attackers = Enum.drop(attackers, keep)

    worth_it? =
      their_blockers == [] or length(attackers) > length(their_blockers) or
        view.players[me].life > view.players[opponent].life or length(mine) > length(theirs)

    if worth_it?, do: attackers, else: []
  end

  defp block_plan(view, config) do
    me = view.player
    life = view.players[me].life

    attackers =
      view.attackers
      |> Enum.map(&object(view.battlefield, &1))
      |> Enum.reject(&is_nil/1)
      |> Enum.sort_by(& &1.card.power, :desc)

    incoming = attackers |> Enum.map(& &1.card.power) |> Enum.sum()

    blockers =
      creatures(view, me) |> Enum.reject(& &1.tapped) |> Enum.sort_by(&Card.mana_value(&1.card))

    block? =
      incoming >= life or life - incoming <= config.block_at or
        length(creatures(view, me)) >= length(creatures(view, opponent(view)))

    if block?,
      do: blockers |> Enum.zip(attackers) |> Enum.map(fn {b, a} -> {b.id, a.id} end),
      else: []
  end

  defp can_attack(view),
    do: for(c <- creatures(view, view.player), not c.tapped, not c.summoning_sick, do: c.id)

  ## Paying

  defp tap_for(view, options, colour) do
    lands =
      for {:activate, id, _} = option <- options,
          land = object(view.battlefield, id),
          do: {option, colours(land)}

    case Enum.find(lands, fn {_, colours} -> colour in colours end) do
      {option, _} ->
        option

      nil ->
        lands |> Enum.min_by(fn {_, colours} -> if :U in colours, do: 1, else: 0 end) |> elem(0)
    end
  end

  ## Cards

  # Whatever the hand has most of: lands if there are too many, else the most common spell.
  defp excess(view) do
    {lands, spells} = Enum.split_with(view.hand, &Card.land?(&1.card))
    lands_total = length(lands) + length(my_lands(view))

    if lands != [] and
         (lands_total >= 6 or length(lands) * 7 > 3 * length(view.hand) or spells == []),
       do: most_common(lands),
       else: most_common(spells)
  end

  defp most_common(cards),
    do: cards |> Enum.group_by(& &1.card.name) |> Map.values() |> Enum.max_by(&length/1) |> hd()

  defp count(objects, role), do: Enum.count(objects, &(Card.role(&1.card) == role))

  defp creatures?(view),
    do: creatures(view, view.player) != [] or count(view.hand, :creature) > 0

  defp creatures(view, p),
    do: for(o <- view.battlefield, o.controller == p, Card.creature?(o.card), do: o)

  defp colours(object),
    do:
      for(
        %{kind: :mana, add: add} <- Card.abilities(object.card),
        colour <- Map.keys(add),
        do: colour
      )

  defp my_lands(view), do: lands(view, view.player)

  defp lands(view, p),
    do: for(o <- view.battlefield, o.controller == p, Card.land?(o.card), do: o)

  defp available_untapped(view, p, colour),
    do: view |> lands(p) |> Enum.count(&(not &1.tapped and colour in colours(&1)))

  defp available(view, p, colour),
    do: available_untapped(view, p, colour) + Map.get(view.mana, colour, 0)

  defp object(objects, id), do: Enum.find(objects, &(&1.id == id))

  defp opponent(view), do: Enum.find(view.order, &(&1 != view.player))
end
