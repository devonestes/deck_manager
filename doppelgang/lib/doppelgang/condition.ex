defmodule Doppelgang.Condition do
  @moduledoc """
  Conditions that rules text checks: "as long as you control ten or more
  lands" (a static ability that applies only while it's true, 604.1),
  "if a creature died this turn" (morbid), "if you attacked this turn"
  (raid, an intervening "if" clause, 603.4). Each is checked for a player
  (the controller of the ability) and, when it's about an object, that
  object; the game may be the state or a player's view.

    * `{:lands_at_least, n}`: they control n or more lands;
      `{:creatures_at_least, n}`: n or more creatures;
      `{:different_powers_at_least, n}`: creatures with n different powers;
      `{:attacked_with_at_least, n}`: n or more creatures were declared as attackers this turn;
      `{:graveyard_card_types_at_least, n}`: n or more card types among the
      cards in their graveyard (delirium)
    * `{:on_battlefield_at_least, n, requirement}`: n or more permanents that meet the
      requirement are on the battlefield, whoever controls them
    * `{:control, requirement}`: they control a permanent that meets the
      requirement (`Doppelgang.Target`); `{:control_at_least, n, requirement}`:
      n or more; `{:opponent_controls, requirement}`: an opponent controls one,
      `{:opponent_controls, n, requirement}` n or more;
      `{:own_and_control, requirements}`: they own and control a different permanent
      for each requirement, `:self` being the object itself (`owned_and_controlled/4`)
    * `{:graveyard_at_least, n, types}`: n or more cards in their graveyard,
      of those card types (`:any` for any card)
    * `:your_turn`: it's their turn ("during your turn")
    * `{:hand_exactly, n}`: they have exactly n cards in hand
    * `{:your_turn_at_most, n}`: it's their turn, one of their first n of the game
    * `:first_spell_this_game`: they haven't cast a spell this game
    * `:monarch`: they're the monarch (724); `:initiative`: they have the initiative (725);
      `:completed_dungeon`: they've completed a dungeon (309.7)
    * `:blessing`: they have the city's blessing (702.131); `{:player_has, flag}`: something else
      for the rest of the game (`:enduring_story`, of storied)
    * `:creature`: the object is a creature
    * `{:source_subtype, subtype}`: the object (the source) has that subtype now
    * `:controlled_by_you`: they control the object
    * `:enchanting_yours`: the object (an Aura) enchants a permanent they control
    * `{:counters_at_least, kind, n}`: the object has n or more of those counters
      (`:any`: of any kinds, together)
    * `:max_speed`: the player's speed is 4 (702.179d)
    * `{:counters_between, kind, n, m}`: from n to m of them (`m` may be
      `:infinity`)
    * `{:class_level_between, n, m}`: the Class is at level n to m (`m` may be `:infinity`)
    * `:cast`: the object (a permanent) was cast ("if you cast it");
    * `:kicked`: the object (a permanent spell) was kicked (702.33d);
    * `{:paid, kind}`: its optional additional cost `kind` was paid as it
      was cast ("if its offspring cost was paid", 702.175a), or it was cast
      for its alternative cost `kind` ("if ~'s sneak cost was paid", 702.190a);
    * `{:attached_to, requirement}`: the object is attached to a permanent
      that meets the requirement;
      `{:x_at_least, n}`: its X was n or more
    * `{:is_subtype, subtype}`: the permanent that left the battlefield had
      that creature type
    * `:was_creature`: the permanent that left the battlefield was a
      creature as it last existed
    * `{:subject_counters_at_least, kind, n}`: what the resolving triggered ability triggered on has
      n or more of those counters
    * `{:subject_power_at_least, n}`: the creature the resolving triggered
      ability is about had power n or greater, as it last existed
    * `:subject_greatest_power`: the creature the resolving triggered ability is about has
      the greatest power among creatures on the battlefield, or is tied for it
    * `{:happened, events, n}`: one of these events (`when:` terms of
      `Doppelgang.Oracle.Trigger`) happened n times or more this turn ("a
      creature died this turn", morbid; "you attacked this turn", raid; "a
      nonland permanent left the battlefield this turn", void)
    * `:warped_this_turn` (a spell was cast for its warp cost),
      `:descended_this_turn` (701.58b)
    * `{:opponent_life_at_most, n}`: an opponent has n or less life; `{:life_at_most, n}`: they do
    * `:exiled_share_type`: the cards the object exiled all have some card type in common
    * `:begun_extra_turn`: they have begun an extra turn this game
    * `{:life_above_starting, n}`: their life total is n or more greater than their
      starting life total (103.4; "greater than" is 1 or more)
    * `:life_at_most_half_starting`: their life total is half their starting life total or
      less
    * `{:counters_parity, kind, :even | :odd}`: the object has an even (or odd) number of
      those counters (`:any`: of all kinds together)
    * `:first_combat_phase`, `:first_end_step`: it's (or was) the first of the turn, there
      having been no other
    * `:cast_in_your_main_phase`: the spell was cast during its controller's
      main phase (the object is the spell)
    * `{:opponent_lost_life_at_least, n}`: an opponent lost n or more life this turn
    * `{:source_is, state}`: the source is `:tapped`, `:untapped`, `:saddled`, `:modified`
      (700.9), `:attacking`, a `:creature`, a `:token`, `:on_battlefield`, or `:attacked` (it attacked this
      turn), has a counter of a kind (`{:counter, kind}`), or fits filters (`{:fits, filters}`)
    * `{:as_cast, condition}`: the condition held once the spell (the object) had been cast
    * `{:exiled_card_types_at_least, n}`: n or more card types among the cards exiled with the
      object
    * `{:hand_between, n, m}`: they have n to m cards in hand (`m` may be `:infinity`);
      `{:library_between, whose, n, m}`: there are in their library (`:you`), or in some
      player's (`:any`)
    * `{:amount_at_least, a, b}`: one amount is another or more, for the effects of a spell or
      ability resolving (`Doppelgang.Resolution`)
    * `{:last_turn, events, n}`: as `:happened`, in the turn before this one;
      `{:player_cast_last_turn, n}`: one player cast n or more spells then
    * `{:devotion_at_least, colour, n}` (700.5), `{:different_names_at_least, n, requirement}`
    * `{:attacking_power_at_least, n}` (pack tactics), `{:attacking_you_at_least, n}`: creatures
      attacking the player and their planeswalkers now
    * `{:mana_spent_at_least, n}`, `{:creature_mana_spent, n}`: on the spell that triggered the
      ability
    * `{:not, condition}`, `{:any_of, conditions}` (one of them holds), `{:all_of,
      conditions}` (all of them do)

  What happened "this turn" is read from the game's events since the turn
  began.
  """

  alias Doppelgang.{Card, Characteristics, State, Target}

  @doc "Whether `condition` holds for `player` (and `object`, if it's about one)."
  def holds?(game, condition, player, object \\ nil)

  def holds?(_game, nil, _player, _object), do: true
  def holds?(game, {:not, c}, player, object), do: not holds?(game, c, player, object)

  def holds?(game, {:any_of, cs}, player, object),
    do: Enum.any?(cs, &holds?(game, &1, player, object))

  def holds?(game, {:all_of, cs}, player, object),
    do: Enum.all?(cs, &holds?(game, &1, player, object))

  def holds?(game, {:lands_at_least, n}, player, _object),
    do: Enum.count(game.battlefield, &(&1.controller == player and Card.land?(&1.card))) >= n

  # Every card the object exiled has one card type at least (none exiled: nothing to differ).
  def holds?(game, :exiled_share_type, _player, object) do
    game
    |> Target.exiled_with(source(object))
    |> Enum.map(& &1.card.types)
    |> Enum.reduce(nil, fn
      types, nil -> types
      types, shared -> Enum.filter(shared, &(&1 in types))
    end) != []
  end

  # An extra turn (500.7) follows one of the same player's.
  def holds?(game, :begun_extra_turn, player, _object),
    do: Enum.any?(State.this_game(game), &(&1 == {:extra_turn, player}))

  # Delirium: card types (205.2a) among the cards, not the number of cards.
  # 120.4: the noncombat damage dealt this turn by sources of a colour the player controlled.
  def holds?(game, {:sources_dealt_at_least, colour, n}, player, _object) do
    dealt =
      for {:deals_damage, id, amount, :damage} <- this_turn(game),
          %{controller: ^player, card: card} <- [
            Enum.find(game.battlefield ++ game.stack, &(&1.id == id)) ||
              get_in(game.last_known, [id, :object])
          ],
          colour in Card.colours(card),
          do: amount

    Enum.sum(dealt) >= n
  end

  # 110.4a, 205.2a: of the types a permanent can have.
  def holds?(game, {:graveyard_permanent_types_at_least, n}, player, _object) do
    types = Enum.flat_map(game.players[player].graveyard, & &1.card.types)

    types
    |> Enum.uniq()
    |> Enum.count(&(&1 in [:artifact, :battle, :creature, :enchantment, :land, :planeswalker])) >=
      n
  end

  def holds?(game, {:others_and_in_graveyard, subtype, n}, player, object) do
    there =
      Enum.count(game.battlefield, fn o ->
        o.controller == player and (object == nil or o.id != source(object)) and
          subtype in Characteristics.subtypes(game, o)
      end)

    there + Enum.count(game.players[player].graveyard, &(subtype in &1.card.subtypes)) >= n
  end

  def holds?(game, {:graveyard_card_types_at_least, n}, player, _object),
    do: Card.types_among(game.players[player].graveyard) >= n

  # Card types among the cards the object exiled (607.2a).
  def holds?(game, {:exiled_card_types_at_least, n}, _player, object) do
    types = game |> Target.exiled_with(object && object.id) |> Enum.flat_map(& &1.card.types)
    length(Enum.uniq(types)) >= n
  end

  def holds?(game, {:control_prime, requirement}, player, object) do
    n =
      Enum.count(
        game.battlefield,
        &(&1.controller == player and
            Target.matches?(game, &1, requirement, player, source(object)))
      )

    n > 1 and Enum.all?(2..n//1, &(&1 == n or rem(n, &1) != 0))
  end

  def holds?(game, {:exiled_with_at_least, n}, _player, object),
    do: length(Target.exiled_with(game, source(object))) >= n

  # 709.5: of the unlocked doors of a player's Rooms, or the different names among them (each door
  # has the name of its half).
  def holds?(game, {:unlocked_doors_at_least, n, which}, player, _object) do
    doors = unlocked_doors(game, player)
    length(if which == :names, do: Enum.uniq(doors), else: doors) >= n
  end

  def holds?(game, {:total_power_at_least, n}, player, _object) do
    game.battlefield
    |> Enum.filter(&(&1.controller == player and Characteristics.creature?(game, &1)))
    |> Enum.map(&Characteristics.power(game, &1))
    |> Enum.sum() >= n
  end

  def holds?(game, {:different_powers_at_least, n}, player, _object) do
    game.battlefield
    |> Enum.filter(&(&1.controller == player and Characteristics.creature?(game, &1)))
    |> Enum.map(&Characteristics.power(game, &1))
    |> Enum.uniq()
    |> length() >= n
  end

  def holds?(game, {:attacked_with_at_least, n}, player, _object) do
    game
    |> Doppelgang.State.this_turn()
    |> Enum.map(fn
      {:attack, ^player, attackers} -> length(attackers)
      _ -> 0
    end)
    |> Enum.sum() >= n
  end

  # 613.8: counted by what makes things creatures, as for "creatures you control" statics.
  def holds?(game, {:creatures_at_least, n}, player, _object),
    do:
      Enum.count(
        game.battlefield,
        &(&1.controller == player and Characteristics.type_creature?(game, &1))
      ) >= n

  def holds?(game, {:graveyard_at_least, n, types}, player, _object) do
    Enum.count(
      game.players[player].graveyard,
      &(types == :any or Enum.any?(types, fn t -> t in &1.card.types end))
    ) >= n
  end

  def holds?(game, {:hand_between, n, m}, player, _object),
    do: between?(cards(game.players[player].hand), n, m)

  def holds?(game, {:library_between, :you, n, m}, player, _object),
    do: between?(cards(game.players[player].library), n, m)

  def holds?(game, {:library_between, :any, n, m}, _player, _object),
    do: Enum.any?(game.order, &between?(cards(game.players[&1].library), n, m))

  def holds?(game, :your_turn, player, _object), do: game.active == player

  def holds?(game, {:hand_exactly, n}, player, _object) do
    # In a player's view the opponent's hand is its size.
    case game.players[player].hand do
      hand when is_list(hand) -> length(hand) == n
      size -> size == n
    end
  end

  def holds?(game, {:your_turn_at_most, n}, player, _object),
    do:
      game.active == player and
        Enum.count(State.this_game(game), &match?({:turn, _, ^player}, &1)) <= n

  # The spells cast so far (601.2i: one being cast isn't among them yet).
  # Of a spell itself: it's the first they cast.
  def holds?(game, :first_spell_this_game, player, %{ability: nil, id: id, cast_from: zone})
      when zone != nil do
    first = for {:cast, ^player, _, cast} <- State.this_game(game), reduce: nil, do: (_ -> cast)
    first == id
  end

  def holds?(game, :first_spell_this_game, player, _object),
    do: not Enum.any?(State.this_game(game), &match?({:cast, ^player, _, _}, &1))

  def holds?(game, :monarch, player, _object), do: game.monarch == player
  def holds?(game, :initiative, player, _object), do: game.initiative == player

  def holds?(game, :completed_dungeon, player, _object),
    do: game.players[player].dungeons_completed > 0

  def holds?(game, {:player_has, flag}, player, _object),
    do: flag in game.players[player].has

  def holds?(game, :blessing, player, _object),
    do: Doppelgang.State.player(game, player).blessing

  def holds?(game, :no_creatures, _player, _object),
    do: not Enum.any?(game.battlefield, &Characteristics.creature?(game, &1))

  # The creature the triggered ability resolving is about, as it last existed (608.2h).
  def holds?(game, {:subject_power_at_least, n}, _player, %{ability: %{subject: id}})
      when id != nil do
    power =
      case game.last_known do
        %{^id => %{power_toughness: {power, _}}} ->
          power

        _ ->
          case Enum.find(game.battlefield, &(&1.id == id)) do
            nil -> 0
            o -> Characteristics.power(game, o)
          end
      end

    power >= n
  end

  def holds?(_game, {:subject_power_at_least, _}, _player, _object), do: false

  # "If it has (had) a +1/+1 counter on it", of the same: as it last existed, if it has left.
  def holds?(game, {:subject_counters_at_least, kind, n}, player, %{ability: %{subject: id}})
      when is_integer(id) do
    case State.permanent(game, id) || get_in(game.last_known, [id, :object]) do
      nil -> false
      o -> holds?(game, {:counters_at_least, kind, n}, player, o)
    end
  end

  def holds?(_game, {:subject_counters_at_least, _, _}, _player, _object), do: false

  # 603.10a: the permanent that left, as it last existed.
  def holds?(game, :was_creature, _player, object),
    do: object != nil and Characteristics.creature?(game, object)

  # 205.3: a creature type, of the permanent that left as it last existed.
  def holds?(game, {:is_subtype, subtype}, _player, object),
    do: object != nil and subtype in Characteristics.subtypes(game, object)

  # "Before attackers are declared" (this turn: in its first combat phase, if there are more).
  def holds?(game, {:in_steps, steps}, _player, _object), do: game.step in steps
  def holds?(game, :attackers_declared, _player, _object), do: game.attackers != []

  def holds?(game, :before_attackers, _player, _object),
    do:
      game.step in [:untap, :upkeep, :draw, :main1, :beginning_of_combat] and
        not Enum.any?(Doppelgang.State.this_turn(game), &match?({:step, :declare_attackers}, &1))

  # "You control the creature with the greatest power or tied for the greatest power."
  def holds?(game, :greatest_power, player, _object) do
    powers =
      for o <- game.battlefield,
          Characteristics.creature?(game, o),
          do: {o.controller, Characteristics.power(game, o)}

    case powers do
      [] -> false
      _ -> Enum.member?(powers, {player, powers |> Enum.map(&elem(&1, 1)) |> Enum.max()})
    end
  end

  # "It has the greatest power or is tied for greatest power among creatures on the
  # battlefield": the creature the triggered ability is about.
  def holds?(game, :subject_greatest_power, _player, %{ability: %{subject: id}})
      when id != nil do
    case Enum.find(game.battlefield, &(&1.id == id)) do
      nil ->
        false

      subject ->
        power = Characteristics.power(game, subject)

        game.battlefield
        |> Enum.filter(&Characteristics.creature?(game, &1))
        |> Enum.all?(&(Characteristics.power(game, &1) <= power))
    end
  end

  def holds?(_game, :subject_greatest_power, _player, _object), do: false

  def holds?(_game, :had_counters, _player, object),
    do: object != nil and Enum.any?(object.counters, fn {_, n} -> n > 0 end)

  # 509.1g: a creature declared as a blocker is blocking until it's removed from combat.
  def holds?(game, :blocking, _player, object),
    do: object != nil and Enum.any?(game.blocks, &(elem(&1, 0) == object.id))

  # The mana spent to cast the spell that triggered the ability (`Doppelgang.Triggers`).
  def holds?(_game, {:mana_spent_at_least, n}, _player, %{ability: %{amount: spent}})
      when is_integer(spent),
      do: spent >= n

  def holds?(_game, {:mana_spent_at_least, _n}, _player, _object), do: false

  # "If you control an Eldrazi", "another Elf", one that isn't the source.
  def holds?(game, {:control, requirement}, player, object),
    do:
      Enum.any?(
        game.battlefield,
        &(&1.controller == player and
            Target.matches?(game, &1, requirement, player, source(object)))
      )

  def holds?(game, {:own_and_control, requirements}, player, object),
    do: owned_and_controlled(game, requirements, player, object) != nil

  # "If there are thirteen or more creatures on the battlefield": whoever controls them.
  def holds?(game, {:on_battlefield_at_least, n, requirement}, player, object),
    do:
      Enum.count(
        game.battlefield,
        &Target.matches?(game, &1, requirement, player, source(object))
      ) >= n

  # "If you control three or more artifacts".
  def holds?(game, {:control_at_least, n, requirement}, player, object),
    do:
      Enum.count(
        game.battlefield,
        &(&1.controller == player and
            Target.matches?(game, &1, requirement, player, source(object)))
      ) >= n

  # "As long as an opponent controls an Island".
  def holds?(game, {:opponent_controls, requirement}, player, object),
    do:
      Enum.any?(
        game.battlefield,
        &(&1.controller != player and
            Target.matches?(game, &1, requirement, player, source(object)))
      )

  def holds?(game, {:opponent_controls, n, requirement}, player, object),
    do:
      Enum.count(
        game.battlefield,
        &(&1.controller != player and
            Target.matches?(game, &1, requirement, player, source(object)))
      ) >= n

  def holds?(game, {:controls_more, requirement}, player, object) do
    other = Enum.find(game.order, &(&1 != player))
    holds?(game, {:opponent_controls_more, requirement}, other, object)
  end

  def holds?(game, {:opponent_controls_more, requirement}, player, object) do
    fits =
      Enum.filter(
        game.battlefield,
        &Target.matches?(game, &1, requirement, player, source(object))
      )

    mine = Enum.count(fits, &(&1.controller == player))
    length(fits) - mine > mine
  end

  def holds?(game, :opponent_has_more_cards, player, _object),
    do:
      Enum.any?(
        game.order,
        &(&1 != player and cards(game.players[&1].hand) > cards(game.players[player].hand))
      )

  def holds?(game, {:life_gained_at_least, n}, player, _object),
    do: Doppelgang.State.life_gained(game, player) >= n

  # 406: any card, from anywhere.
  def holds?(game, :card_exiled_this_turn, _player, _object),
    do:
      Enum.any?(this_turn(game), fn
        {:to_exile, _, _, _, _} -> true
        {:leaves, _, _, _, :exile} -> true
        {:exiled_card, _, _} -> true
        _ -> false
      end)

  def holds?(game, {:total_toughness_at_least, n}, player, _object) do
    total =
      for o <- game.battlefield,
          o.controller == player,
          Characteristics.creature?(game, o),
          reduce: 0,
          do: (sum -> sum + Characteristics.toughness(game, o))

    total >= n
  end

  # Permanents they control that have the same name as one another, n or more.
  def holds?(game, {:control_same_name, n, requirement}, player, object) do
    names =
      for o <- game.battlefield,
          o.controller == player,
          Target.matches?(game, o, requirement, player, source(object)),
          do: Characteristics.name(game, o)

    names |> Enum.frequencies() |> Enum.any?(fn {_, k} -> k >= n end)
  end

  # Layer 4 only (`Characteristics.type_creature?/2`): this conditions an Aura's static
  # ability, which is itself among the effects `Characteristics.creature?/2` applies.
  def holds?(game, :creature, _player, object), do: Characteristics.type_creature?(game, object)
  def holds?(_game, :controlled_by_you, player, object), do: object.controller == player

  def holds?(game, :enchanting_yours, player, aura) do
    Enum.any?(game.battlefield, &(&1.id == aura.attached_to and &1.controller == player))
  end

  # "It has an even number of counters on it" (zero is even).
  def holds?(_game, {:counters_parity, kind, parity}, _player, object) do
    n =
      case kind do
        :any -> object |> counters() |> Map.values() |> Enum.sum()
        kind -> object |> counters() |> Map.get(kind, 0)
      end

    rem(n, 2) == if(parity == :even, do: 0, else: 1)
  end

  def holds?(_game, {:counters_at_least, :any, n}, _player, object),
    do: object |> counters() |> Map.values() |> Enum.sum() >= n

  def holds?(_game, {:counters_at_least, kind, n}, _player, object),
    do: object |> counters() |> Map.get(kind, 0) >= n

  # 702.179d: "max speed": its controller's speed is 4.
  def holds?(game, :max_speed, player, _object),
    do: Map.get(game.players[player], :speed) == 4

  def holds?(_game, {:counters_between, kind, n, m}, _player, object) do
    count = object |> counters() |> Map.get(kind, 0)
    count >= n and (m == :infinity or count <= m)
  end

  # 716.2a: a Class's level, "N or more" (m `:infinity`) or between them.
  def holds?(_game, {:class_level_between, n, m}, _player, object) do
    level = object.class_level
    level >= n and (m == :infinity or level <= m)
  end

  # 702.33b: with that one of its kickers. (A spell on the stack, or the permanent it became.)
  def holds?(_game, {:kicked_with, cost}, _player, object),
    do: object != nil and cost in Map.get(object.paid, :kickers, [])

  def holds?(_game, :kicked, _player, object), do: object != nil and object.kicked
  # 702.174: the gift was promised as it was cast.
  def holds?(_game, :gifted, _player, object), do: object != nil and object.gifted

  def holds?(game, :opponent_has_more_life, player, _object) do
    life = game.players[player].life
    Enum.any?(game.players, fn {p, o} -> p != player and o.life > life end)
  end

  def holds?(game, {:opponent_hand_at_most, n}, player, _object),
    do: Enum.any?(game.players, fn {p, o} -> p != player and cards(o.hand) <= n end)

  def holds?(_game, {:paid, :additional}, _player, object),
    # (`:returned_value` is what was returned for it, no cost of its own.)
    do: Enum.any?(object.paid, fn {kind, n} -> kind != :returned_value and n > 0 end)

  def holds?(_game, {:paid, kind}, _player, object),
    do: Map.get(object.paid, kind, 0) > 0 or Map.get(object, :cast_with) == kind

  # Of an ability: its source's.
  def holds?(game, {:attached_to, _} = condition, player, %{ability: %{source: id}}) do
    case Enum.find(game.battlefield, &(&1.id == id)) do
      nil -> false
      source -> holds?(game, condition, player, source)
    end
  end

  def holds?(game, {:attached_to, requirement}, player, object) do
    case object.attached_to && Enum.find(game.battlefield, &(&1.id == object.attached_to)) do
      nil -> false
      attached -> Target.matches?(game, attached, requirement, player, object.id)
    end
  end

  def holds?(_game, {:mana_spent_of, colour, n}, _player, object),
    do: object != nil and Doppelgang.Mana.spent_of(object.spent, colour) >= n

  def holds?(_game, :cast, _player, object), do: object != nil and object.cast

  # "It has dealt 10 or more damage to that player this turn": the source to an opponent, with
  # two players the one.
  def holds?(_game, {:dealt_to_opponent, _n}, _player, nil), do: false

  def holds?(game, {:dealt_to_opponent, n}, player, object) do
    dealt =
      for {kind, _controller, id, q, dealt} <- this_turn(game),
          kind in [:damage_to_player, :combat_damage_to_player],
          id == object.id and q != player,
          do: dealt

    Enum.sum(dealt) >= n
  end

  # Events of `Doppelgang.Oracle.Trigger` that happened this turn, n times or more ("a
  # creature died this turn", "you've cast two or more spells this turn").
  def holds?(game, {:happened, whens, n}, player, object),
    do: Doppelgang.Triggers.happened(game, whens, player, object) >= n

  # The same of the turn before this one.
  def holds?(game, {:last_turn, whens, n}, player, object),
    do: Doppelgang.Triggers.happened(game, whens, player, object, last_turn(game)) >= n

  def holds?(game, {:player_cast_last_turn, n}, _player, _object) do
    casts = for {:cast, p, _, _} <- last_turn(game), do: p
    casts |> Enum.frequencies() |> Enum.any?(fn {_, k} -> k >= n end)
  end

  # 700.5: the mana symbols of that colour among the costs of permanents they control.
  def holds?(game, {:devotion_at_least, colour, n}, player, _object),
    do: Characteristics.devotion(game, player, colour) >= n

  def holds?(game, {:different_names_at_least, n, requirement}, player, object),
    do: different_names(game, yours(requirement), player, object) >= n

  # Pack tactics: the total power of the creatures attacking.
  def holds?(game, {:attacking_power_at_least, n}, player, _object) do
    Enum.sum(
      for o <- game.battlefield,
          o.id in game.attackers and o.controller == player,
          do: Characteristics.power(game, o)
    ) >= n
  end

  # 505.1a: their precombat or postcombat main phase.
  def holds?(game, :your_main_phase, player, _object),
    do: game.active == player and game.step in [:main1, :main2]

  # "While it has a -1/-1 counter on it", of what an ability triggers on.
  def holds?(_game, {:it, :now, {:counter, kind}}, _player, object),
    do: object != nil and Map.get(object.counters, kind, 0) > 0

  # "There is an Elf card in your graveyard."
  def holds?(game, {:graveyard_has, n, filters}, player, _object) do
    Enum.count(game.players[player].graveyard, fn o ->
      Enum.all?(filters, &Doppelgang.Target.card_holds?(o.card, &1))
    end) >= n
  end

  # 506.1: in the combat phase.
  def holds?(game, :in_combat, _player, _object),
    do:
      game.step in [
        :beginning_of_combat,
        :declare_attackers,
        :declare_blockers,
        :first_strike_damage,
        :combat_damage,
        :end_of_combat
      ]

  # "During your first, second, or third turns of the game": theirs, counted from the turns begun.
  def holds?(game, {:own_turn_at_most, n}, player, _object),
    do:
      game.active == player and
        Enum.count(State.this_game(game), &match?({:turn, _, ^player}, &1)) <= n

  # "An opponent has four or more cards in hand."
  def holds?(game, {:opponent_hand_at_least, n}, player, _object),
    do: Enum.any?(game.order, &(&1 != player and cards(game.players[&1].hand) >= n))

  # "A graveyard has twenty or more cards in it."
  def holds?(game, {:some_graveyard_at_least, n}, _player, _object),
    do: Enum.any?(game.players, fn {_, p} -> length(p.graveyard) >= n end)

  # 106.4: "you have six or more unspent mana".
  def holds?(game, {:unspent_mana_at_least, n}, player, _object),
    do: game.players[player].mana |> Map.values() |> Enum.sum() >= n

  # "There are five colors among permanents you control" (105.2).
  def holds?(game, {:colours_among_at_least, n}, player, _object),
    do: Characteristics.colours_among(game, player) >= n

  # The attackers of that player and their planeswalkers (506.4a: still attacking).
  def holds?(game, {:attacking_you_at_least, n}, player, _object) do
    Enum.count(game.attackers, fn id ->
      case Map.get(game.attack_targets, id) do
        nil ->
          Enum.any?(game.battlefield, &(&1.id == id and &1.controller != player))

        target ->
          Enum.any?(
            game.battlefield,
            &(&1.id == target and &1.controller == player and :planeswalker in &1.card.types)
          )
      end
    end) >= n
  end

  # "Three or more mana from creatures was spent to cast it": the spell the ability triggered on.
  def holds?(game, {:creature_mana_spent, n}, _player, %{ability: %{subject: id}}) do
    spell =
      Enum.find(game.stack, &(&1.id == id)) ||
        with(%{^id => %{object: o}} <- game.last_known, do: o, else: (_ -> nil))

    spell != nil and spell.creature_mana >= n
  end

  # "They entered or were cast from a graveyard".
  def holds?(game, :subject_from_graveyard, _player, %{ability: %{subject: id}}) do
    case Enum.find(game.battlefield, &(&1.id == id)) do
      nil -> false
      o -> o.cast_from == :graveyard or o.moved_from == :graveyard
    end
  end

  # "One or more of them entered from exile or was cast from exile".
  def holds?(game, {:subjects_from, zone}, _player, %{ability: ability}) do
    ids = [Map.get(ability, :subject) | Map.get(ability, :subjects) || []]
    Enum.any?(game.battlefield, &(&1.id in ids and zone in [&1.cast_from, &1.moved_from]))
  end

  # "It entered from your graveyard or you cast it from your graveyard".
  def holds?(
        game,
        {:subject_from_graveyard, :yours},
        player,
        %{ability: %{subject: id}} = ability
      ) do
    match?(%{owner: ^player}, Enum.find(game.battlefield, &(&1.id == id))) and
      holds?(game, :subject_from_graveyard, player, ability)
  end

  # 106.7: a land they control could produce mana of that type: one of its mana abilities would
  # make it, whatever that costs. (Not one that asks the same of other lands, 106.7b: two of them
  # would ask each other for ever.)
  def holds?(game, {:lands_could_produce, colour}, player, object),
    do:
      holds?(
        game,
        {:could_produce, {:permanent, [types: [:land], controller: :you]}, colour},
        player,
        object
      )

  # The same of whatever fits ("a Gate you control", "a land an opponent controls").
  def holds?(game, {:could_produce, requirement, colour}, player, _object) do
    Enum.any?(game.battlefield, fn o ->
      Doppelgang.Target.matches?(game, o, requirement, player, nil) and
        Enum.any?(Doppelgang.Characteristics.abilities(game, o), fn
          %{condition: {asks, _}} when asks == :lands_could_produce ->
            false

          %{condition: {:could_produce, _, _}} ->
            false

          %{kind: :mana, chosen: chosen} ->
            chosen == colour and o.colour == colour

          %{kind: :mana, add: add} ->
            Enum.any?(add, fn {key, _} -> colour in Doppelgang.Mana.colours_of(key) end)

          _ ->
            false
        end)
    end)
  end

  # "The amount of mana spent to cast it was less than its mana value" (601.2h, 202.3b).
  def holds?(game, :underpaid, _player, %{ability: %{subject: id}}) do
    spell =
      Enum.find(game.stack, &(&1.id == id)) ||
        with(%{^id => %{object: o}} <- game.last_known, do: o, else: (_ -> nil))

    spell != nil and
      spell.spent |> Map.values() |> Enum.sum() < Card.mana_value(spell.card, spell.x || 0)
  end

  def holds?(game, {:treasure_mana_spent, n}, _player, %{ability: %{subject: id}}) do
    spell =
      Enum.find(game.stack, &(&1.id == id)) ||
        with(%{^id => %{object: o}} <- game.last_known, do: o, else: (_ -> nil))

    spell != nil and spell.treasure_mana >= n
  end

  # Of the spell or ability itself, as it resolves.
  def holds?(_game, {:treasure_mana_spent, n}, _player, %{treasure_mana: spent}), do: spent >= n
  def holds?(_game, {:treasure_mana_spent, _n}, _player, _object), do: false
  def holds?(_game, {:creature_mana_spent, _n}, _player, _object), do: false

  # The X its spell was cast with (107.3), "if X is 5 or more" (ravenous).
  def holds?(_game, {:x_at_least, n}, _player, object), do: object != nil and (object.x || 0) >= n

  # 122.1f: poison counters an opponent has (corrupted).
  def holds?(game, {:poison_at_least, :opponent, n}, player, _object),
    do: Enum.any?(game.order, &(&1 != player and game.players[&1].poison >= n))

  def holds?(game, {:life_at_most, n}, player, _object), do: game.players[player].life <= n

  def holds?(game, {:opponent_graveyard_at_least, n}, player, _object),
    do: Enum.any?(game.order, &(&1 != player and length(game.players[&1].graveyard) >= n))

  def holds?(game, :most_cards_in_hand, player, _object) do
    size = &cards(game.players[&1].hand)
    Enum.all?(game.order, &(&1 == player or size.(&1) < size.(player)))
  end

  def holds?(game, {:graveyard_mana_values_at_least, n}, player, _object) do
    values = for o <- game.players[player].graveyard, uniq: true, do: Card.mana_value(o.card)
    length(values) >= n
  end

  def holds?(game, {:opponents_at_least, n}, _player, _object), do: length(game.order) > n

  def holds?(game, {:opponent_life_at_most, n}, player, _object),
    do: Enum.any?(game.order, &(&1 != player and game.players[&1].life <= n))

  def holds?(game, {:life_above_starting, n}, player, _object),
    do: game.players[player].life >= Doppelgang.Player.starting_life() + n

  def holds?(game, {:counters_among_at_least, kind, n, requirement}, player, _object) do
    counters =
      for o <- game.battlefield,
          Target.matches?(game, o, requirement, player),
          do: Map.get(o.counters, kind, 0)

    Enum.sum(counters) >= n
  end

  # "If a player was dealt 6 or more combat damage this turn": any player, all together.
  def holds?(game, {:player_dealt_combat_damage, n}, _player, _object) do
    dealt = for {:combat_damage, _, {:player, p}, k} <- this_turn(game), do: {p, k}

    dealt
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.any?(fn {_, amounts} -> Enum.sum(amounts) >= n end)
  end

  # 103.4: half the starting life total or less.
  def holds?(game, :life_at_most_half_starting, player, _object),
    do: game.players[player].life * 2 <= Doppelgang.Player.starting_life()

  def holds?(game, :warped_this_turn, _player, _object),
    do: Enum.any?(this_turn(game), &match?({:cast_with, _, _, :warp}, &1))

  # "You have the most life or are tied for most life"; with two players, an opponent (the
  # one attacked) has.
  def holds?(game, {:most_life, who}, player, _object) do
    most = game.order |> Enum.map(&game.players[&1].life) |> Enum.max()

    case who do
      :you -> game.players[player].life == most
      :opponent -> Enum.any?(game.order, &(&1 != player and game.players[&1].life == most))
    end
  end

  # Of the source: "~ doesn't have defender", "~ is blue".
  def holds?(game, {:source_has, keyword}, _player, %Doppelgang.Object{} = o),
    do: Characteristics.has?(game, o, keyword)

  def holds?(game, {:source_colour, c}, _player, %Doppelgang.Object{} = o),
    do: c in Characteristics.colours(game, o)

  def holds?(game, {:source_subtype, s}, _player, %Doppelgang.Object{} = o),
    do: s in Characteristics.subtypes(game, o)

  def holds?(game, {:source_is, {:fits, filters}}, player, %Doppelgang.Object{id: id} = o) do
    gone? = Doppelgang.State.permanent(game, id) == nil

    # 608.2h: one that's gone had the power it last had.
    {powers, filters} =
      case gone? && Map.get(game, :last_known, %{}) do
        %{^id => %{power_toughness: {power, _}}} ->
          {limits, filters} =
            Enum.split_with(filters, &match?({k, _} when k in [:min_power, :max_power], &1))

          {for({k, n} <- limits, do: if(k == :min_power, do: power >= n, else: power <= n)),
           filters}

        _ ->
          {[], filters}
      end

    Enum.all?(powers) and Target.matches?(game, o, {:permanent, filters}, player, o.id)
  end

  # "If it was cast from your graveyard."
  def holds?(_game, {:source_is, {:cast_from, zone}}, player, %Doppelgang.Object{} = o),
    do: o.cast_from == zone and o.owner == player

  def holds?(_game, {:source_is, :tapped}, _player, %Doppelgang.Object{} = o), do: o.tapped
  def holds?(_game, {:source_is, :untapped}, _player, %Doppelgang.Object{} = o), do: not o.tapped
  def holds?(_game, {:source_is, :monstrous}, _player, %Doppelgang.Object{} = o), do: o.monstrous
  def holds?(_game, {:source_is, :saddled}, _player, %Doppelgang.Object{} = o), do: o.saddled
  # "You own a card in exile that has an Adventure."
  def holds?(game, {:owns_in_exile, filters}, player, _object) do
    Enum.any?(
      game.players[player].exile,
      &(&1.seers == nil and Enum.all?(filters, fn f -> Target.card_holds?(&1.card, f) end))
    )
  end

  # "Three or more sources you controlled dealt damage this turn."
  def holds?(game, {:sources_dealt_at_least, n}, player, _object) do
    sources = for {:source_dealt, ^player, id} <- this_turn(game), uniq: true, do: id
    length(sources) >= n
  end

  def holds?(_game, {:source_is, :solved}, _player, %Doppelgang.Object{} = o), do: o.solved
  def holds?(_game, {:source_is, :renowned}, _player, %Doppelgang.Object{} = o), do: o.renowned

  # 724.
  def holds?(game, {:monarch_is, :nobody}, _player, _object), do: game.monarch == nil

  def holds?(game, {:monarch_is, :opponent}, player, _object),
    do: game.monarch not in [nil, player]

  def holds?(game, {:step_in, steps}, _player, _object), do: game.step in steps

  # 508.6: "if you've been attacked this step".
  def holds?(game, :attacked_this_step, player, _object),
    do: game.step == :declare_attackers and game.active != player and game.attackers != []

  def holds?(game, :more_cards_in_hand, player, _object) do
    hand = cards(game.players[player].hand)
    Enum.all?(game.players, fn {p, o} -> p == player or cards(o.hand) < hand end)
  end

  def holds?(game, :more_life, player, _object),
    do:
      Enum.any?(game.players, fn {p, o} -> p != player and o.life < game.players[player].life end)

  # 700.8d: a creature in your party of each of the four types.
  def holds?(game, :full_party, player, _object), do: Doppelgang.Tally.party(game, player) >= 4
  def holds?(game, {:day_night, now}, _player, _object), do: game.day_night == now
  def holds?(_game, {:source_is, :suspected}, _player, %Doppelgang.Object{} = o), do: o.suspected

  # 702.179: how a player's speed compares, none being less than 1.
  def holds?(game, :opponent_is_faster, player, _object) do
    speed = &(Map.get(game.players[&1], :speed) || 0)
    Enum.all?(game.order, &(&1 == player or speed.(&1) > speed.(player)))
  end

  def holds?(game, :opponent_max_speed, player, _object),
    do: Enum.any?(game.order, &(&1 != player and Map.get(game.players[&1], :speed) == 4))

  # 406: "seven or more cards in exile", whoever owns them.
  def holds?(game, {:exile_at_least, n}, _player, _object),
    do: Enum.sum(for p <- game.order, do: length(game.players[p].exile)) >= n

  # 508.1: a creature of each kind attacked this combat ("a Pirate and a Vehicle attacked ...").
  def holds?(game, {:attacking_each, requirements}, player, object) do
    attackers = for id <- game.attackers, o = Doppelgang.State.permanent(game, id), do: o

    Enum.all?(requirements, fn requirement ->
      Enum.any?(attackers, &Target.matches?(game, &1, requirement, player, source(object)))
    end)
  end

  # 513: "during your end step".
  def holds?(game, :end_step, _player, _object), do: game.step == :end

  # 120.1: since it entered (400.7), damage of any kind.
  def holds?(_game, {:source_is, :dealt_damage}, _player, %Doppelgang.Object{} = o),
    do: o.dealt_damage

  # 614.12b: the anchor word chosen as it entered.
  def holds?(_game, {:source_is, {:chosen, word}}, _player, %Doppelgang.Object{} = o),
    do: o.chosen_type == word

  # 122.1: how many kinds of counters are on the permanents that meet the requirement.
  def holds?(game, {:counter_kinds_at_least, n, requirement}, player, object) do
    kinds =
      for o <- game.battlefield,
          o.counters != %{},
          Target.matches?(game, o, requirement, player, source(object)),
          {kind, k} <- o.counters,
          k > 0,
          uniq: true,
          do: kind

    length(kinds) >= n
  end

  def holds?(_game, {:source_is, :dealt_combat_damage}, _player, %Doppelgang.Object{} = o),
    do: o.dealt_combat_damage

  def holds?(game, {:source_is, :paired}, _player, %Doppelgang.Object{} = o),
    do: Characteristics.paired?(game, o)

  def holds?(game, {:source_is, :unpaired}, _player, %Doppelgang.Object{} = o),
    do: not Characteristics.paired?(game, o)

  # "If its toughness is 3 or less".
  def holds?(game, {:source_is, {:max_toughness, n}}, _player, %Doppelgang.Object{} = o),
    do: Characteristics.toughness(game, o) <= n

  def holds?(_game, {:source_is, :prepared}, _player, %Doppelgang.Object{} = o), do: o.prepared

  # 506.4: as it is now ("if it's attacking").
  def holds?(game, {:source_is, :attacking}, _player, %Doppelgang.Object{} = o),
    do: o.id in game.attackers

  def holds?(game, {:source_is, :modified}, _player, %Doppelgang.Object{} = o),
    do: Characteristics.modified?(game, o)

  def holds?(_game, {:source_is, {:counter, kind}}, _player, %Doppelgang.Object{} = o),
    do: Map.get(o.counters, kind, 0) > 0

  # A copy of the spell wasn't cast (`Object.as_cast`).
  def holds?(_game, {:as_cast, _} = fact, _player, spell),
    do: spell != nil and Map.get(spell.as_cast, fact, false)

  def holds?(game, {:source_is, :creature}, _player, %Doppelgang.Object{} = o),
    do: Characteristics.creature?(game, o)

  # As it is now, not as it last existed.
  def holds?(game, {:source_is, :on_battlefield}, _player, %Doppelgang.Object{} = o),
    do: Enum.any?(game.battlefield, &(&1.id == o.id))

  def holds?(game, {:source_is, :entered_this_turn}, _player, %Doppelgang.Object{} = o),
    do: o.entered == game.turn

  def holds?(_game, {:source_is, :token}, _player, %Doppelgang.Object{} = o), do: o.token

  def holds?(game, {:source_is, :attacked}, _player, %Doppelgang.Object{} = o),
    do:
      Enum.any?(this_turn(game), fn
        {:attack, _, attackers} -> List.keymember?(attackers, o.id, 0)
        _ -> false
      end)

  # A source that has left the battlefield, with nothing known of it any more, is none of
  # these (603.4: the condition is checked again as the ability resolves).
  def holds?(_game, {kind, _}, _player, nil)
      when kind in [:source_has, :source_colour, :source_is, :source_subtype],
      do: false

  # Of a permanent as it enters: "if you didn't cast it from your hand".
  def holds?(_game, :subject_not_cast_from_hand, _player, object),
    do: object == nil or object.cast_from != :hand

  def holds?(_game, :bargained, _player, object), do: object != nil and object.bargained

  def holds?(game, :first_end_step, _player, _object),
    do: Enum.count(this_turn(game), &(&1 == {:step, :end})) == 1

  def holds?(game, :first_combat_phase, _player, _object),
    do: Enum.count(this_turn(game), &(&1 == {:step, :beginning_of_combat})) == 1

  # 701.58b: a permanent card was put into the player's graveyard from anywhere (descend).
  def holds?(game, :descended_this_turn, player, _object) do
    Enum.any?(this_turn(game), fn
      {:graveyard_card, :enter, ^player, _from, name, _id} -> Card.permanent?(Card.get_any(name))
      _ -> false
    end)
  end

  def holds?(game, {:opponent_lost_life_at_least, n}, player, _object) do
    game
    |> this_turn()
    |> Enum.flat_map(&life_lost(&1, player))
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.any?(fn {_, amounts} -> Enum.sum(amounts) >= n end)
  end

  # "You've paid or lost four or more {E} this turn".
  def holds?(game, {:energy_paid_at_least, n}, player, _object) do
    paid = for {:energy, ^player, k} when k < 0 <- this_turn(game), do: -k
    Enum.sum(paid) >= n
  end

  # 603.4, 106.3: what was spent to cast the spell: mana of a colour (or colourless), or none at all.
  def holds?(game, {:colour_spent_on, colour}, player, object),
    do: Enum.any?(spent_on(game, player, object), &(&1 == colour))

  # (What a permanent spell cost, its permanent remembers.)
  def holds?(_game, :nothing_spent_on, _player, %{ability: nil, cast: true, spent: spent}),
    do: Enum.sum(Map.values(spent)) == 0

  def holds?(game, :nothing_spent_on, player, object), do: spent_on(game, player, object) == []

  # 505.1: a main phase; "your" main phase is during your turn.
  def holds?(game, :cast_in_your_main_phase, player, spell) do
    step =
      game.events
      |> Enum.drop_while(&(not match?({:cast, _, _, id} when id == spell.id, &1)))
      |> Enum.find_value(fn
        {:step, step} -> step
        _ -> nil
      end)

    game.active == player and step in [:main1, :main2]
  end

  # A player's view (`Doppelgang.View`) has only how many cards there are in a zone it can't see.
  @doc "709.5: the unlocked doors of the Rooms `player` controls, by name."
  def unlocked_doors(game, player),
    do:
      for(
        %{controller: ^player, card: %{doors: [_ | _] = doors}} <- game.battlefield,
        door <- doors,
        do: door
      )

  # (An ability's source may be gone without anything known of it, a turn later.)
  defp counters(nil), do: %{}
  defp counters(object), do: object.counters

  @doc "The life opponents of `player` have lost this turn, together."
  def opponents_lost_life(game, player),
    do:
      game
      |> this_turn()
      |> Enum.flat_map(&life_lost(&1, player))
      |> Enum.map(&elem(&1, 1))
      |> Enum.sum()

  # The mana paid for the spell since it was cast.
  defp spent_on(game, _player, object) do
    id =
      case object do
        %{ability: %{subject: id}} when id != nil -> id
        %{ability: %{source: id}} -> id
        %{id: id} -> id
        nil -> nil
      end

    paid = Enum.take_while(game.events, &(not match?({:cast, _, _, ^id}, &1)))

    case Enum.find(game.events, &match?({:cast, _, _, ^id}, &1)) do
      {:cast, caster, _, _} -> for {:pay, ^caster, colour} <- paid, do: colour
      nil -> []
    end
  end

  defp cards(n) when is_integer(n), do: n
  defp cards(zone), do: length(zone)

  defp between?(count, n, m), do: count >= n and (m == :infinity or count <= m)

  # The life an opponent of `player` lost in an event, as `[{opponent, amount}]`.
  defp life_lost(event, player) do
    case event do
      {kind, p, n}
      when kind in [:lose_life, :pay_life, :more_life_lost] and p != player and n > 0 ->
        [{p, n}]

      {kind, _source, {:player, p}, n} when kind in [:damage, :combat_damage] and p != player ->
        [{p, n}]

      _ ->
        []
    end
  end

  # The events since the current turn began, newest first.
  # The events of the turn before this one, newest first.
  defp last_turn(game) do
    case Enum.drop_while(State.this_game(game), &(not match?({:turn, _, _}, &1))) do
      [_ | before] -> Enum.take_while(before, &(not match?({:turn, _, _}, &1)))
      [] -> []
    end
  end

  defp this_turn(game), do: Enum.take_while(game.events, &(not match?({:turn, _, _}, &1)))

  @doc """
  For `{:own_and_control, requirements}`: a different permanent `player` both owns and
  controls for each requirement, in order (`:self`: `source`, if it's still on the
  battlefield), or nil if there's no such set. 701.42a: "them" of a meld ability.
  """
  def owned_and_controlled(game, requirements, player, source) do
    yours = Enum.filter(game.battlefield, &(&1.owner == player and &1.controller == player))
    assign(game, requirements, yours, player, source)
  end

  defp assign(_game, [], _yours, _player, _source), do: []

  defp assign(game, [requirement | rest], yours, player, source) do
    yours
    |> Enum.filter(fn o ->
      if requirement == :self,
        do: source != nil and o.id == source.id,
        else: Target.matches?(game, o, requirement, player)
    end)
    |> Enum.find_value(fn o ->
      case assign(game, rest, List.delete(yours, o), player, source) do
        nil -> nil
        others -> [o | others]
      end
    end)
  end

  # The permanent whose ability it is: of an ability on the stack, its source.
  defp yours({kind, filters}), do: {kind, [{:controller, :you} | filters]}
  defp yours(kind), do: {kind, [{:controller, :you}]}

  @doc "201.2: how many different names the permanents that meet the requirement have."
  def different_names(game, requirement, player, object \\ nil) do
    # A permanent with no name shares none.
    game.battlefield
    |> Enum.filter(&Target.matches?(game, &1, requirement, player, source(object)))
    |> Enum.map(&Characteristics.name(game, &1))
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> length()
  end

  @doc "205.3m: how many creature types there are among the permanents that meet the requirement."
  def creature_types_among(game, requirement, player, object \\ nil) do
    game.battlefield
    |> Enum.filter(&Target.matches?(game, &1, requirement, player, source(object)))
    |> Enum.flat_map(&Characteristics.subtypes(game, &1))
    |> Enum.uniq()
    |> Enum.count(&Doppelgang.Oracle.Words.creature_type?/1)
  end

  # 201.2: a permanent with no name shares none.
  defp source(%{ability: %{source: id}}), do: id
  defp source(%{id: id}), do: id
  defp source(_object), do: nil
end
