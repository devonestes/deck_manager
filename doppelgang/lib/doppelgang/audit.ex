defmodule Doppelgang.Audit do
  @moduledoc """
  What must hold of every game, whatever is played in it: the rules of the game's bookkeeping,
  checked after each action by `mix doppelgang.audit`.

  `start/1` remembers a game's cards; `check/3` compares the state before and after an action
  and gives the faults as `{kind, detail}`, none for a sound engine:

    * every card is in exactly one place, and stays its owner's (108.3, 400.3)
    * what a state keeps so it needn't be found again is what would be found
    * ids are unique, and what refers to an object refers to one that exists
    * a life total changes only by events that say so (119)
    * no count is negative
    * whenever a player has priority, no state-based action is waiting (704.3)
    * mana pools empty as a step ends (500.4)
    * "until end of turn" effects are gone in the next turn (514.2), control with them
    * a player's view holds nothing hidden from them (400.2)
    * a state is plain data: it survives being written and read

  `check_options/2` tries every option a decision offers.
  """

  alias Doppelgang.{Card, Characteristics, Copy, Object, State, View}

  @zones [:library, :hand, :graveyard, :exile, :companion, :sideboard]

  @type fault :: {atom, term}

  @doc "What to remember of a game as it begins: each player's cards."
  def start(%State{} = s), do: %{cards: cards(s)}

  @doc "The faults of the action that led from `before` to `s`."
  @spec check(map, State.t(), State.t()) :: [fault]
  def check(%{cards: cards}, before, s) do
    places(cards, s) ++
      kept(s) ++
      references(s) ++
      life(before, s) ++
      counts(s) ++
      state_based(s) ++
      mana(before, s) ++
      expired(before, s) ++
      hidden(s) ++
      data(s)
  end

  @doc """
  Takes each of `options` (some of the current decision's) from `s`, and gives those that
  raise or are refused.
  """
  def check_options(%State{} = s, options) do
    Enum.flat_map(options, fn option ->
      try do
        case Doppelgang.act(s, option) do
          {:ok, next} -> no_options(option, next)
          {:error, reason} -> [{:option_refused, {option, reason}}]
        end
      rescue
        e -> [{:option_raised, {option, told(e, __STACKTRACE__, s, option)}}]
      end
    end)
  end

  @doc """
  What was raised, by which function, with which arguments (but not the state and the objects), and the
  cards it's about: what resolves, or what the action names.
  """
  def told(e, stack, s, action) do
    about = for o <- Enum.take(s.stack, 1) ++ named(s, action), do: o.card.name

    args =
      case stack do
        [{_, _, args, _} | _] when is_list(args) ->
          for a <- args, not is_struct(a), do: inspect(a, limit: 60, width: 400)

        _ ->
          []
      end

    calls =
      for {m, f, a, at} <- Enum.take(stack, 5),
          do: "#{inspect(m)}.#{f}/#{if(is_list(a), do: length(a), else: a)}:#{at[:line]}"

    Enum.join(
      [
        e |> Exception.message() |> String.slice(0, 300),
        "  #{Enum.join(calls, " < ")}",
        "  args #{Enum.join(args, " | ")}",
        "  about #{inspect(about)}"
      ],
      "\n"
    )
  end

  defp named(s, action) when is_tuple(action),
    do: for({_, o} <- objects(s), o.id == elem(action, 1), do: o)

  defp named(_s, _action), do: []

  defp no_options(option, s) do
    case Doppelgang.decision(s) do
      %{options: []} = d -> [{:no_options, {option, d.kind, d.player}}]
      _ -> []
    end
  end

  ## Cards

  # Every card's owner and name, wherever it is.
  defp cards(s) do
    s
    |> objects()
    |> Enum.flat_map(fn {_, o} -> own_cards(o) end)
    |> Enum.frequencies()
  end

  defp own_cards(%Object{ability: ability}) when ability != nil, do: []
  defp own_cards(%Object{copy: true}), do: []

  defp own_cards(%Object{} = o),
    do: for(name <- Object.card_names(o), do: {o.owner, printed(name)})

  defp printed(name), do: Card.get(name) |> Card.whole() |> Map.fetch!(:name)

  @doc "Every object of the game with where it is: `{place, object}`."
  def objects(s) do
    zones =
      for p <- s.order,
          zone <- @zones,
          o <- Map.fetch!(State.player(s, p), zone),
          do: {{zone, p}, o}

    zones ++
      for(o <- s.battlefield, do: {:battlefield, o}) ++
      for({_, out} <- s.phased_out, o <- out, do: {:phased_out, o}) ++
      for(o <- s.stack, do: {:stack, o})
  end

  defp places(cards, s) do
    now = cards(s)

    moved =
      for {card, n} <- now, Map.get(cards, card, 0) < n, do: {:extra_card, {card, n}}

    gone = for {card, n} <- cards, Map.get(now, card, 0) < n, do: {:lost_card, {card, n}}

    strays =
      for p <- s.order,
          zone <- @zones,
          o <- Map.fetch!(State.player(s, p), zone),
          o.owner != p,
          do: {:in_anothers_zone, {o.card.name, zone, p}}

    ids = for {_, o} <- objects(s), do: o.id
    twice = for id <- Enum.uniq(ids -- Enum.uniq(ids)), do: {:id_twice, id}
    late = for id <- ids, id >= s.next_id, do: {:id_not_given, id}
    moved ++ gone ++ strays ++ twice ++ late
  end

  ## What's kept so it needn't be found again

  # `State.put_battlefield/2` keeps these as permanents change: found anew, they're the same.
  # (After a removal they may say there's more than there is, which is only slower.)
  defp kept(s) do
    now = State.put_battlefield(s, s.battlefield)
    simple = &Enum.map(&1 || [], fn o -> {o.id, o.card} end)

    for {key, right?} <- [
          statics: simple.(now.statics) -- simple.(s.statics) == [],
          speaking: now.speaking -- (s.speaking || now.speaking) == [],
          layered: s.layered or not now.layered,
          abilities_taken: s.abilities_taken or not now.abilities_taken,
          types_changed: s.types_changed or not now.types_changed
        ],
        not right?,
        do: {:kept_wrong, key}
  end

  ## References

  defp references(s) do
    ids = MapSet.new(s.battlefield, & &1.id)
    on? = &MapSet.member?(ids, &1)

    attached =
      for %{attached_to: host} = o <- s.battlefield,
          is_integer(host),
          s.priority != nil and s.pending == nil,
          not on?.(host),
          do: {:attached_to_nothing, {o.card.name, host}}

    twice =
      for id <- Enum.uniq(s.attackers -- Enum.uniq(s.attackers)), do: {:attacker_twice, id}

    fighting =
      for {b, _} <- s.blocks, b in s.attackers, do: {:blocker_attacks, b}

    controllers =
      for {_, o} <- objects(s), o.controller not in s.order, do: {:no_controller, o.card.name}

    counted =
      if s.event_count == length(s.events), do: [], else: [{:event_count, s.event_count}]

    turned =
      for %{priority: nil, pending: nil, result: nil, loop_offer: nil} <- [s],
          do: {:nobody_to_act, s.step}

    attached ++ twice ++ fighting ++ controllers ++ counted ++ turned
  end

  ## Life

  # 119: the events since `before`, against the change.
  defp life(before, s) do
    new = Enum.take(s.events, s.event_count - before.event_count)

    # 727: a new game starts at 20, whatever it was.
    for p <- s.order,
        not Enum.any?(new, &match?({:restart, _}, &1)),
        change = State.player(s, p).life - State.player(before, p).life,
        told = new |> Enum.map(&life_change(&1, p)) |> Enum.sum(),
        told != change,
        # ("Damage that would reduce your life total to less than 1 reduces it to 1 instead.")
        not (State.player_has?(before, p, :damage_leaves_one) and State.player(s, p).life == 1),
        do: {:life_unexplained, {p, change, told, Enum.uniq(for e <- new, do: elem(e, 0))}}
  end

  defp life_change({:gain_life, p, n}, p), do: n
  defp life_change({kind, p, n}, p) when kind in [:lose_life, :pay_life, :more_life_lost], do: -n

  defp life_change({kind, _, {:player, p}, n}, p) when kind in [:damage, :combat_damage],
    do: -n

  defp life_change(_event, _p), do: 0

  ## Counts

  defp counts(s) do
    objects =
      for {place, o} <- objects(s),
          {kind, n, least} <- [
            {:damage, o.damage, 0} | for({kind, n} <- o.counters, do: {kind, n, 1})
          ],
          not is_integer(n) or n < least,
          do: {:bad_count, {place, o.card.name, kind, n}}

    players =
      for p <- s.order,
          player = State.player(s, p),
          {kind, n} <-
            [{:energy, player.energy}, {:poison, player.poison}, {:known_top, player.known_top}] ++
              Map.to_list(player.mana),
          not is_integer(n) or n < 0,
          do: {:bad_count, {p, kind, n}}

    known =
      for p <- s.order,
          player = State.player(s, p),
          player.known_top > length(player.library),
          do: {:knows_too_much, {p, player.known_top, length(player.library)}}

    objects ++ players ++ known
  end

  ## State-based actions (704.5)

  defp state_based(%{priority: p, pending: pending}) when p == nil or pending != nil, do: []

  defp state_based(s) do
    permanents = Enum.flat_map(s.battlefield, &permanent(s, &1))

    tokens =
      for p <- s.order,
          zone <- @zones,
          o <- Map.fetch!(State.player(s, p), zone),
          o.token,
          do: {:token_elsewhere, {o.card.name, zone}}

    dead =
      for p <- s.order,
          player = State.player(s, p),
          (player.life <= 0 and not State.player_has?(s, p, :lives_at_zero)) or
            player.poison >= 10 or player.drew_from_empty,
          not State.player_has?(s, p, :cant_lose),
          not State.cant_win?(s, State.next_player(s, p)),
          do: {:still_playing, {p, player.life, player.poison, player.drew_from_empty}}

    legends =
      for {key, [_, _ | _]} <-
            Enum.group_by(
              for(
                o <- s.battlefield,
                :legendary in Characteristics.supertypes(s, o),
                State.legend_rule?(s, o),
                do: o
              ),
              &{&1.controller, &1.card.name}
            ),
          do: {:two_legends, key}

    waiting = if s.triggered == [], do: [], else: [{:triggers_waiting, length(s.triggered)}]
    permanents ++ tokens ++ dead ++ legends ++ waiting
  end

  defp permanent(s, o) do
    name = o.card.name
    types = Characteristics.types(s, o)
    subtypes = Characteristics.subtypes(s, o)

    creature =
      if Characteristics.creature?(s, o) do
        toughness = Characteristics.toughness(s, o)
        saved? = Characteristics.has?(s, o, :indestructible)

        cond do
          toughness <= 0 -> [{:no_toughness, {name, toughness}}]
          saved? -> []
          o.damage >= toughness -> [{:lethal_damage, {name, o.damage, toughness}}]
          o.deathtouched -> [{:deathtouched, name}]
          true -> []
        end
      else
        if o.id in s.attackers, do: [{:not_a_creature_attacks, name}], else: []
      end

    walker =
      if :planeswalker in types and Map.get(o.counters, :loyalty, 0) == 0 and
           not Characteristics.has?(s, o, :zero_loyalty_stays),
         do: [{:no_loyalty, name}],
         else: []

    aura =
      if :aura in subtypes and o.attached_to == nil, do: [{:loose_aura, name}], else: []

    faces =
      if Enum.any?(types, &(&1 in [:instant, :sorcery])),
        do: [{:spell_on_the_battlefield, name}],
        else: []

    chosen =
      if o.copy_choice != nil or o.choose_host or o.enters_for != nil or o.pay_life_or_tap != nil,
        do: [{:choice_forgotten, name}],
        else: []

    creature ++ walker ++ aura ++ faces ++ chosen
  end

  ## Mana

  # 500.4: mana made before the last step began is gone.
  defp mana(before, s) do
    since =
      s.events
      |> Enum.take(s.event_count - before.event_count)
      |> Enum.take_while(&(not match?({:step, _}, &1)))

    stepped? = length(since) < s.event_count - before.event_count
    made? = Enum.any?(since, &(elem(&1, 0) in [:add_mana, :resolve_ability, :resolve]))

    for p <- s.order,
        stepped? and not made?,
        player = State.player(s, p),
        # But for what an effect has them keep this turn (`kept_mana`) or this combat.
        kept = Doppelgang.Mana.add(player.kept_mana, player.combat_mana),
        mana = Map.filter(player.mana, fn {key, n} -> n > Map.get(kept, key, 0) end),
        not State.player_has?(s, p, {:lost_mana_becomes, :R}),
        # (As the step ended: what let them keep it may be gone by now.)
        not State.player_has?(before, p, {:keeps_mana, :R}),
        not State.player_has?(s, p, {:keeps_mana, :R}),
        mana != %{},
        do: {:mana_kept, {p, s.step, mana}}
  end

  ## Durations

  defp expired(%{turn: turn}, %{turn: turn}), do: []

  defp expired(before, s) do
    left =
      for e <- s.effects,
          e in before.effects,
          Map.get(e, :until) in [nil, :end_of_turn, :end_of_combat],
          not Map.has_key?(e, :delayed),
          do: {:effect_outlives_turn, e}

    controlled =
      for o <- s.battlefield,
          e <- before.effects,
          Map.has_key?(e, :control) and e.object == o.id and Map.get(e, :until) == nil,
          o.controller != e.control,
          was = State.permanent(before, o.id),
          was != nil and was.controller == o.controller,
          do: {:control_kept, {o.card.name, o.controller}}

    damaged =
      for o <- s.battlefield,
          o.damage > 0 and not Characteristics.has?(s, o, :keeps_damage),
          was = State.permanent(before, o.id),
          was != nil and was.damage > 0,
          s.step in [:untap, :upkeep],
          not Enum.any?(
            Enum.take(s.events, s.event_count - before.event_count),
            &match?({:dealt_damage, _, _, _, _, _}, &1)
          ),
          do: {:damage_stays, o.card.name}

    left ++ controlled ++ damaged
  end

  ## Hidden information

  # 400.2: libraries and hands are hidden, and so is what's face down (708.5, 406.3). What a
  # view holds is looked through for objects that its player may not see, and for what
  # another player's pending choice says of them.
  defp hidden(s), do: Enum.flat_map(s.order, &hidden(s, &1))

  defp hidden(s, p) do
    view = View.for_player(s, p)
    chooser = with %{player: q} <- Doppelgang.decision(s), do: q

    secret =
      for q <- s.order,
          player = State.player(s, q),
          o <-
            if(q == p,
              do: Enum.drop(player.library, top(s, p)),
              else:
                Enum.drop(player.library, revealed(s, q)) ++
                  if(State.hand_revealed?(s, q), do: [], else: player.hand) ++ player.sideboard
            ),
          into: MapSet.new(),
          do: o.id

    faces =
      for {_, o} <- objects(s),
          # (708.5; and one who may look at them.)
          o.card.face_down and o.controller != p and
            not State.player_has?(s, p, :sees_face_down),
          into: MapSet.new(),
          do: o.id

    shown =
      for {key, value} <- view,
          key != :events and not (key == :pending and chooser == p),
          o <- look(value, []),
          MapSet.member?(secret, o.id),
          do: {:hidden_card_seen, {key, o.card.name}}

    down =
      for {key, value} <- view,
          key != :events,
          o <- look(value, []),
          MapSet.member?(faces, o.id) and Copy.original(o.card).name != o.card.name,
          do: {:face_down_card_seen, {key, Copy.original(o.card).name}}

    named =
      if chooser in [nil, p],
        do: [],
        else:
          for(
            name <- names(view.pending, []) -- printed_in(view.pending, []),
            MapSet.member?(unseen(s, p), name),
            do: {:pending_names, {pending_kind(s), name}}
          )

    Enum.uniq(shown ++ down ++ named)
  end

  # 401.5: a card on top of a library played with it revealed is seen by all.
  defp revealed(s, p),
    do: Enum.count(s.battlefield, &top_shown?(&1, p)) |> min(1)

  # (`:everyone`: "players play with the top card of their libraries revealed".)
  defp top_shown?(%{card: %{top_revealed: :everyone}}, _p), do: true
  defp top_shown?(o, p), do: o.controller == p and o.card.top_revealed

  defp top(s, p) do
    known = State.player(s, p).known_top

    looks? =
      Enum.any?(
        s.battlefield,
        &(top_shown?(&1, p) or (&1.controller == p and &1.card.looks_at_top))
      ) or Doppelgang.Casting.plays_top(s, p) != nil

    if looks?, do: max(known, 1), else: known
  end

  # The names of cards that are only in zones hidden from `p`, but for one revealed for its
  # miracle this turn (702.94a), what everybody saw leave the battlefield or the stack, and a name
  # a player chose (201.4).
  defp unseen(s, p) do
    {hidden, public} =
      Enum.split_with(objects(s), fn {place, _} ->
        match?({:library, _}, place) or
          (zone(place) in [:hand, :sideboard] and elem(place, 1) != p)
      end)

    revealed =
      for({:miracle, _, name, _} <- State.this_turn(s), do: name) ++
        for({_, %{object: o}} <- s.last_known, do: o.card.name) ++
        for({:choose_kind, _, name} when is_binary(name) <- State.this_turn(s), do: name)

    MapSet.difference(
      MapSet.new(hidden, fn {_, o} -> o.card.name end),
      MapSet.new(revealed ++ Enum.map(public, fn {_, o} -> o.card.name end))
    )
  end

  defp zone({zone, _player}), do: zone
  defp zone(zone), do: zone

  defp pending_kind(%{pending: {:resolving, _, choice, _}}), do: {:resolving, elem(choice, 0)}
  defp pending_kind(%{pending: pending}), do: elem(pending, 0)

  # The objects anywhere in a term.
  defp look(%Object{} = o, acc), do: [o | look(o.ability, acc)]
  defp look(%Card{}, acc), do: acc
  defp look(%MapSet{}, acc), do: acc

  defp look(%{} = map, acc),
    do: Enum.reduce(map, acc, fn {k, v}, acc -> look(v, look(k, acc)) end)

  defp look([head | tail], acc), do: look(tail, look(head, acc))
  defp look(tuple, acc) when is_tuple(tuple), do: tuple |> Tuple.to_list() |> look(acc)
  defp look(_, acc), do: acc

  # The names a card's own text asks for ("search your library for a card named ...").
  defp printed_in({:named, name}, acc) when is_binary(name), do: [name | acc]
  defp printed_in([head | tail], acc), do: printed_in(tail, printed_in(head, acc))

  defp printed_in(tuple, acc) when is_tuple(tuple),
    do: tuple |> Tuple.to_list() |> printed_in(acc)

  defp printed_in(_, acc), do: acc

  # The names of cards anywhere in a term.
  defp names(%Card{name: name}, acc), do: [name | acc]
  defp names(name, acc) when is_binary(name), do: [name | acc]
  defp names(%MapSet{}, acc), do: acc
  defp names(%{} = map, acc), do: map |> Map.values() |> names(acc)
  defp names([head | tail], acc), do: names(tail, names(head, acc))
  defp names(tuple, acc) when is_tuple(tuple), do: tuple |> Tuple.to_list() |> names(acc)
  defp names(_, acc), do: acc

  ## Data

  defp data(s) do
    if rem(s.event_count, 10) == 0 and
         s != s |> :erlang.term_to_binary() |> :erlang.binary_to_term(),
       do: [{:not_data, nil}],
       else: []
  end
end
