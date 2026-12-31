defmodule Doppelgang.Activation do
  @moduledoc """
  Activated abilities other than mana abilities (602).

  An activated ability is `%{kind: :activated, cost: [part], targets:
  [requirement], effects: [effect]}` in a card's `abilities`. Cost parts:
  `:tap` ({T}), `:sacrifice` (sacrifice this permanent), `{:life, n}` (pay
  n life, 119.4), `:discard_hand` (discard the whole hand), `{:remove_counters, kind, n}` (from the permanent itself;
  kind `:any` for "a counter"), `{:put_counters, kind, n}` (on it: a loyalty
  ability's +N, 606.4), `{:remove_counter_a, kind, requirement}` (one
  counter from one of theirs that fits, a choice: "remove two +1/+1 counters
  from among artifacts you control" is two) and `{:mana, symbols}`. `step` limits it to
  one step ("Activate only during the end of combat step"). Effects are as for spells (`Doppelgang.Card`); `:source` as
  the target index means the ability's source itself ("this creature gets
  +1/+1").

  Activating follows casting (602.2, which follows 601.2): the
  `{:activate, permanent_id, ability_index}` priority action puts the
  ability on the stack (602.2a), its targets are chosen (602.2b, kind
  `:target`), then its costs are paid (602.2h): {T} and sacrifice right
  away, then mana one symbol at a time (kind `:pay`), as for a spell. Then
  the player receives priority again.

  302.6: a creature's {T} abilities can be activated only once its
  controller has controlled it continuously since their most recent turn
  began, unless it has haste (702.10b). Mana abilities follow the same rule
  (`Doppelgang.Mana`).
  """

  alias Doppelgang.{Card, Casting, Characteristics, Condition, Mana, Object, State, Target}

  @doc """
  Activated abilities `p` may activate now: `{:activate, permanent_id,
  index}` for a permanent's, `{:activate_in_hand, card_id, index}` for one
  that works from the hand (cycling, 702.29a), of `Card.hand_abilities`,
  and `{:activate_in_graveyard, card_id, index}` for one of
  `Card.graveyard_abilities`.
  """
  def options(%State{} = s, p), do: if(Mana.silenced?(s, p), do: [], else: able(s, p))

  defp able(s, p) do
    changed = Characteristics.abilities_changed(s)

    on_battlefield =
      for o <- s.battlefield,
          o.controller == p or o.card.others_activate,
          abilities =
            if(changed != [] and o.id in changed,
              do: Characteristics.abilities(s, o),
              else: o.card.abilities
            ),
          {%{kind: :activated} = ability, i} <- Enum.with_index(abilities),
          by?(ability, o.controller == p),
          not restricted?(s, o),
          activatable?(s, p, o, ability),
          do: {:activate, o.id, i}

    in_hand =
      for o <- State.hand(s, p),
          {ability, i} <- Enum.with_index(Characteristics.hand_abilities(s, o)),
          activatable?(s, p, o, ability),
          do: {:activate_in_hand, o.id, i}

    in_graveyard =
      for o <- State.player(s, p).graveyard,
          {ability, i} <- Enum.with_index(graveyard_abilities(s, p, o)),
          activatable?(s, p, o, ability),
          do: {:activate_in_graveyard, o.id, i}

    # 113.6: abilities a card was given to have in exile (`Object.exile_abilities`).
    in_exile =
      for o <- State.player(s, p).exile,
          o.exile_abilities != [],
          {ability, i} <- Enum.with_index(o.exile_abilities),
          activatable?(s, p, o, ability),
          do: {:activate_in_exile, o.id, i}

    on_battlefield ++ of_others(s, p) ++ in_hand ++ in_graveyard ++ in_exile
  end

  # 602.2: "Any player may activate this ability." (`anyone: true`)
  defp of_others(s, p) do
    for o <- s.battlefield,
        o.controller != p,
        {%{kind: :activated, anyone: true} = ability, i} <- Enum.with_index(o.card.abilities),
        not restricted?(s, o),
        activatable?(s, p, o, ability),
        do: {:activate, o.id, i}
  end

  # 602.2: its controller's to activate, unless it says "any player may" or "only your opponents may".
  defp by?(ability, controls?) do
    case Map.get(ability, :activated_by) do
      nil -> controls?
      :anyone -> true
      :opponents -> not controls?
    end
  end

  # 602.5: "Activated abilities of sources with the chosen name can't be activated unless they're
  # mana abilities" (`player_has: {:chosen_abilities, :never}`), or how much more they cost.
  defp chosen_abilities(s, o) do
    for q <- Characteristics.saying(s, :player_has),
        {:chosen_abilities, more} <- q.card.player_has,
        match?({:named, name} when name == o.card.name, q.chosen_type),
        do: more
  end

  @doc """
  The activated abilities a card in `p`'s graveyard has there: its own, and those `p`'s permanents
  give it (702.97: scavenge, for its mana cost; one with none can't be paid for, 118.6).
  """
  def graveyard_abilities(game, p, %Object{card: card} = o) do
    given =
      for q <- Characteristics.saying(game, :graveyard_scavenge),
          q.controller == p,
          card.mana_cost != [],
          {:card, o.id} in Target.candidates(game, q.card.graveyard_scavenge, p, nil, nil) do
        %{
          kind: :activated,
          cost: [{:mana, card.mana_cost}, :exile_from_graveyard],
          targets: [:creature],
          effects: [{:put_counters, :p1p1, :card_power, 0}],
          sorcery: true
        }
      end

    # "Gains embalm until end of turn."
    gained =
      for %{in_graveyard: id, abilities: abilities} <- game.effects, id == o.id, do: abilities

    card.graveyard_abilities ++ given ++ List.flatten(gained)
  end

  # "Its activated abilities can't be activated [unless they're mana abilities]."
  defp restricted?(s, o),
    do: o.id in Mana.restricted(s, [:cant_activate, :cant_activate_nonmana])

  defp activatable?(s, p, o, ability) do
    # Its {T} or sacrifice is paid before its mana (`Casting.continue/5`), so a mana
    # ability of its own can't help pay.
    except =
      if Enum.any?(ability.cost, &(&1 in [:tap, :sacrifice, :return_self, :exile_self])), do: o.id

    cost = s |> effective_cost(p, o, ability) |> at_best_target(s, p, o, for_less(s, p, ability))
    s = paying(s, p, o, cost, Map.get(ability, :equip, false))

    :never not in chosen_abilities(s, o) and
      (not Map.get(ability, :sorcery, false) or Casting.sorcery_speed?(s, p) or
         instant_equip?(s, p, ability) or instant_loyalty?(s, p, o, ability)) and
      in_step?(s, Map.get(ability, :step)) and
      not Mana.used_up?(s, o, ability) and
      not (Map.get(ability, :loyalty, false) and loyalty_used?(s, o.id)) and
      not Mana.exhausted?(s, o, ability) and
      (not Map.get(ability, :boast, false) or attacked_this_turn?(s, o.id)) and
      Condition.holds?(s, Map.get(ability, :condition), p, o) and
      Enum.all?(cost, fn part ->
        # Life is paid before mana: sources that cost life have what's left.
        s = if match?({:mana, _}, part), do: Casting.less_life(s, p, cost), else: s
        payable?(s, p, o, least_x(part, ability), except, ability)
      end) and
      choices_leave_mana?(s, p, o, cost) and
      if (x_targets?(ability) and x_cost?(cost)) or Casting.x_choice?(cost) do
        # 601.2c: some X it could pay for has the targets it asks for.
        object = on_stack(p, o, %{ability | cost: cost})
        Casting.ability_x_values(s, p, object, mana(cost), Casting.cost_choices_of(cost)) != []
      else
        Enum.all?(
          ability.targets,
          &(Target.optional?(&1) or Casting.candidates(s, &1, p, {:source, o.id}, o.card) != [])
        ) and Casting.enough?(s, p, ability.targets, {:source, o.id}, o.card) and
          Target.relatable?(s, ability.targets, p, {:source, o.id}, o.card)
      end
  end

  defp mana(cost), do: for({:mana, symbols} <- cost, symbol <- symbols, do: symbol)

  # Whether X is chosen for the cost ({X} in it, or "−X").
  defp x_cost?(cost),
    do:
      :X in mana(cost) or
        Enum.any?(cost, &match?({:remove_counters, _, n} when n in [:x, :all], &1)) or
        Casting.x_choice?(cost) or {:discard_x} in cost or
        Enum.any?(cost, &(&1 in [{:life_x}, {:energy, :x}] or Casting.x_many?(&1)))

  # Whether what it targets depends on X ("X target cards", "mana value X or less").
  defp x_targets?(%{targets: targets}),
    do: Enum.any?(targets, &(match?({:x_times, _}, &1) or Target.with_x(&1, 0) != &1))

  # 106.6: mana that may be spent only on abilities of such a source counts towards its cost.
  defp paying(s, p, o, cost, equip?) do
    if Enum.any?(cost, &match?({:mana, _}, &1)),
      do:
        Mana.spending(s, %Object{
          id: nil,
          card: o.card,
          owner: p,
          controller: p,
          ability: %{source: o.id, equip: equip?}
        }),
      else: s
  end

  # A permanent of the player's gives a card ability to activate its equip abilities when
  # they could cast an instant, on their turn.
  defp instant_equip?(s, p, ability) do
    Map.get(ability, :equip, false) and s.active == p and
      Enum.any?(Characteristics.saying(s, :equip_at_instant), &(&1.controller == p))
  end

  defp instant_loyalty?(s, p, o, ability) do
    Map.get(ability, :loyalty, false) and
      ((o.card.loyalty_at_instant != nil and
          Condition.holds?(s, o.card.loyalty_at_instant, p, o)) or
         Enum.any?(s.effects, fn
           %{loyalty_at_instant: requirement, player: ^p} ->
             Target.matches?(s, o, requirement, p, nil)

           _ ->
             false
         end))
  end

  # 602.5b: "Activate only during [a step]", or during combat: any step of that phase (506.1).
  @combat [:beginning_of_combat, :declare_attackers, :declare_blockers] ++
            [:first_strike_damage, :combat_damage, :end_of_combat]
  defp in_step?(_s, nil), do: true
  defp in_step?(s, :combat), do: s.step in @combat
  defp in_step?(s, step), do: s.step == step

  @doc """
  601.2f: the generic mana an ability costs less for its targets ("This ability costs {1} less
  to activate for each +1/+1 counter on the creature it targets", `target_reductions` of the
  ability: `[{n, counter kind}]`), known once they're chosen.
  """
  def target_reduction(s, reductions, targets) do
    Enum.sum(
      for {n, kind} <- reductions,
          {:permanent, id} <- targets,
          o = State.permanent(s, id),
          o != nil,
          do: n * reduced_by(s, o, kind)
    )
  end

  defp reduced_by(_s, %{id: id}, {:is, that}), do: if(that == id, do: 1, else: 0)
  # "For each color of the creature it targets".
  defp reduced_by(s, o, :colours), do: length(Characteristics.colours(s, o))
  defp reduced_by(_s, o, kind), do: Map.get(o.counters, kind, 0)

  # "Equip abilities you activate that target ~ cost {2} less": what each such creature of theirs
  # takes off (`{:is, id}`).
  defp for_less(s, p, %{equip: true} = ability) do
    case for q <- Characteristics.saying(s, :equipped_for_less),
             q.controller == p,
             do: {q.card.equipped_for_less, {:is, q.id}} do
      [] -> ability
      less -> Map.update(ability, :target_reductions, less, &(&1 ++ less))
    end
  end

  defp for_less(_s, _p, ability), do: ability

  # What it costs with the target that makes it cost least, till one is chosen.
  defp at_best_target(cost, s, p, o, %{target_reductions: reductions, targets: [requirement]}) do
    most =
      for t <- s.battlefield,
          Target.matches?(s, t, requirement, p, o.id),
          reduce: 0,
          do: (most -> max(most, target_reduction(s, reductions, [{:permanent, t.id}])))

    Enum.map(cost, fn
      {:mana, mana} ->
        mana = Casting.less(mana, most)
        {:mana, if(mana == [], do: [0], else: mana)}

      part ->
        part
    end)
  end

  defp at_best_target(cost, _s, _p, _o, _ability), do: cost

  # 118.9: the first equip ability a player activates each of their turns costs {0} when a
  # permanent of theirs says so.
  defp effective_cost(s, p, o, ability) do
    if Map.get(ability, :equip, false) and {:equip, p} not in s.activated and
         Enum.any?(
           Characteristics.saying(s, :first_equip_free),
           &(&1.controller == p and (s.active == p or &1.card.first_equip_free == :any_turn))
         ),
       do: [{:mana, [0]}],
       else: reduced(s, p, o, ability).cost
  end

  @doc """
  602.2b, 601.2f: the ability of `o` with its mana cost as it is for `p`: less for each of what
  it says itself ("This ability costs {1} less to activate for each legendary creature you
  control"), and less by permanents of theirs (`Card.ability_cost_reductions`), which leave at
  least one mana.
  """
  def reduced(s, p, o, ability) do
    ability = s |> powered_up(o, ability) |> dearer(s, o)

    if Enum.any?(ability.cost, &match?({:mana, _}, &1)) do
      case {cost_changers(s), ability} do
        {[], ability} when not is_map_key(ability, :cost_reductions) -> ability
        {changers, ability} -> reduced(s, p, o, ability, changers)
      end
    else
      ability
    end
  end

  # 601.2f: increases before reductions.
  defp dearer(ability, s, o) do
    case Enum.sum(for(n <- chosen_abilities(s, o), is_integer(n), do: n)) do
      0 ->
        ability

      n ->
        {mana, other} = Enum.split_with(ability.cost, &match?({:mana, _}, &1))
        symbols = for {:mana, symbols} <- mana, symbol <- symbols, do: symbol
        %{ability | cost: [{:mana, Mana.add_generic(symbols, n)} | other]}
    end
  end

  # Power-up: its cost is less by the permanent's mana cost if it entered this turn (118.7: a
  # coloured symbol takes off one like it, or else generic mana).
  defp powered_up(s, %{entered: turn} = o, %{power_up: true} = ability) when turn == s.turn do
    cost =
      Enum.map(ability.cost, fn
        {:mana, mana} ->
          {generic, symbols} = Enum.split_with(o.card.mana_cost, &is_integer/1)

          {mana, left} =
            Enum.reduce(symbols, {mana, 0}, fn symbol, {mana, left} ->
              if symbol in mana, do: {List.delete(mana, symbol), left}, else: {mana, left + 1}
            end)

          mana = Casting.less(mana, Enum.sum(generic) + left)
          {:mana, if(mana == [], do: [0], else: mana)}

        part ->
          part
      end)

    %{ability | cost: cost}
  end

  defp powered_up(_s, _o, ability), do: ability

  # The permanents that change what abilities cost.
  defp cost_changers(s) do
    case {Characteristics.saying(s, :ability_cost_reductions),
          Characteristics.saying(s, :any_colour_for)} do
      {reducing, []} -> reducing
      {reducing, any_colour} -> Enum.uniq(reducing ++ any_colour)
    end
  end

  defp reduced(s, p, o, ability, changers) do
    ability = less(s, p, o, ability, changers)

    any_colour? =
      Enum.any?(changers, fn q ->
        q.card.any_colour_for != nil and q.controller == p and on_battlefield?(s, o) and
          Target.matches?(s, o, q.card.any_colour_for, p, q.id)
      end)

    if any_colour?, do: %{ability | cost: Enum.map(ability.cost, &any_colour/1)}, else: ability
  end

  # 609.4b: a coloured symbol is paid with any one mana; {C} still takes colourless mana.
  defp any_colour({:mana, mana}),
    do: {:mana, Enum.map(mana, &if(is_integer(&1) or &1 in [:C, :X], do: &1, else: any_mana(&1)))}

  defp any_colour(cost), do: cost

  defp any_mana(less) when elem(less, 0) == :less, do: less
  defp any_mana(_symbol), do: 1

  defp less(s, p, o, ability, changers) do
    own =
      for {n, amount} <- Map.get(ability, :cost_reductions, []) do
        # "For each page counter on ~".
        case amount do
          {:source_counters, kind} -> {n * counters(o, kind), {:if, nil}}
          # "This ability costs {X} less to activate, where X is this creature's power."
          :source_power -> {n * max(Characteristics.power(s, o), 0), {:if, nil}}
          amount -> {n, amount}
        end
      end

    others =
      for q <- changers,
          q.controller == p,
          %{of: of, mana: mana?} = reduction <- q.card.ability_cost_reductions,
          # "Where X is ~'s power".
          reduction =
            if(reduction.n == :source_power,
              do: %{reduction | n: max(Characteristics.power(s, q), 0)},
              else: reduction
            ),
          mana? or ability.kind != :mana,
          not is_map_key(reduction, :first_each_turn) or {:artifact, p} not in s.activated,
          of == :you or (of == :ninjutsu and {:ninjutsu} in Map.get(ability, :effects, [])) or
            (of == :own_equip and q.id == o.id and Map.get(ability, :equip, false)) or
            (match?({:exhaust, _}, of) and exhaust?(ability) and on_battlefield?(s, o) and
               Doppelgang.Target.matches?(s, o, elem(of, 1), p, q.id)) or
            (match?({:power_up, _}, of) and Map.get(ability, :power_up, false) and
               on_battlefield?(s, o) and
               Doppelgang.Target.matches?(s, o, elem(of, 1), p, q.id)) or
            (is_tuple(of) and elem(of, 0) not in [:power_up, :exhaust] and on_battlefield?(s, o) and
               Doppelgang.Target.matches?(s, o, of, p, q.id)),
          do: reduction

    if own == [] and others == [],
      do: ability,
      else: %{ability | cost: Enum.map(ability.cost, &reduced_part(s, p, &1, own, others))}
  end

  defp exhaust?(ability),
    do: Map.has_key?(ability, :exhaust) and not Map.get(ability, :power_up, false)

  defp on_battlefield?(s, o), do: State.permanent(s, o.id) != nil

  defp reduced_part(s, p, {:mana, mana}, own, others) do
    n = Enum.sum(for {n, amount} <- own, is_integer(n), do: n * Casting.reduction(s, p, amount))

    # (What there's none of in the cost comes off its generic mana, 118.7c.)
    {mana, n} =
      for {symbol, amount} <- own,
          is_atom(symbol),
          _ <- 1..Casting.reduction(s, p, amount)//1,
          reduce: {mana, n} do
        {mana, n} ->
          if symbol in mana, do: {List.delete(mana, symbol), n}, else: {mana, n + 1}
      end

    mana =
      Enum.reduce(others, Casting.less(mana, n), fn %{n: n, least: least}, mana ->
        # With X, how much there is to take it off is known once X is (`Casting.with_x/3`).
        if :X in mana,
          do: mana ++ [{:less, n, least}],
          else: Casting.less_down_to(mana, n, least)
      end)

    {:mana, if(mana == [], do: [0], else: mana)}
  end

  defp reduced_part(_s, _p, cost, _own, _others), do: cost

  # A permanent sacrificed or tapped for a cost can't also make the mana for it (as
  # `Casting.can_pay?/6` checks while it's paid): with "{2}{B}, Sacrifice another creature",
  # some other creature must leave {2}{B} payable.
  # With "Sacrifice five Treasures" (five costs alike), five must be there to choose.
  defp choices_leave_mana?(s, p, o, cost) do
    mana = for {:mana, symbols} <- cost, symbol <- Casting.with_x(symbols, 0), do: symbol
    # Nor can the source, tapped for its own {T}.
    s = if :tap in cost, do: State.update_permanent(s, o.id, &%{&1 | tapped: true}), else: s
    Casting.can_pay?(s, p, Enum.filter(cost, &Casting.choice_cost?/1), o.id, o.id, mana)
  end

  # 702.142a: boast works only if the creature attacked (was declared as an attacker) this
  # turn.
  defp attacked_this_turn?(s, id) do
    s.events
    |> Enum.take_while(&(not match?({:turn, _, _}, &1)))
    |> Enum.any?(fn
      {:attack, _p, attackers} -> Enum.any?(attackers, &(elem(&1, 0) == id))
      _ -> false
    end)
  end

  # A cost of the permanent that granted the ability ("{T}, Tap Fishing Pole"): payable if it
  # is by that permanent, still on the battlefield.
  defp payable?(s, p, _o, {:granter, cost}, except, ability) do
    case ability |> Map.get(:from) |> then(&(&1 && State.permanent(s, &1))) do
      nil -> false
      # 701.21a: a player can't sacrifice a permanent they don't control.
      %{controller: other} when cost == :sacrifice and other != p -> false
      granter -> payable?(s, p, granter, cost, except)
    end
  end

  # 702.51a: untapped creatures can pay a convoke ability's mana (its `convoke` lists what may
  # be tapped, as `Casting.convoked/5`).
  defp payable?(s, p, _o, {:mana, symbols}, except, %{convoke: kinds}) when is_list(kinds) do
    # (Not one that's to be tapped or to leave for the cost besides.)
    helped = if except, do: State.update_permanent(s, except, &%{&1 | tapped: true}), else: s
    cost = Casting.convoked(helped, p, Casting.with_x(symbols, 0), false, kinds)
    Mana.affordable?(s, p, cost, except)
  end

  # 702.167b: "four or more" of something: so many at least, the mana still payable.
  defp payable?(s, p, o, {:exile_x, r}, _except, %{x_min: n, cost: cost}) when n > 1 do
    s = if :tap in cost, do: State.update_permanent(s, o.id, &%{&1 | tapped: true}), else: s
    Casting.can_pay?(s, p, List.duplicate({:exile_a, r}, n), o.id, o.id, mana(cost))
  end

  defp payable?(s, p, o, cost, except, _ability), do: payable?(s, p, o, cost, except)

  defp payable?(s, _p, o, :tap, _except), do: not o.tapped and not sick?(s, o)
  # 107.6, 302.6.
  defp payable?(s, _p, o, :untap_self, _except), do: o.tapped and not sick?(s, o)
  defp payable?(_s, _p, o, :tap_self, _except), do: not o.tapped

  defp payable?(s, _p, o, :sacrifice, _except),
    do: not Characteristics.has?(s, o, :cant_be_sacrificed)

  # 701.59a: enough in their graveyard.
  defp payable?(s, p, _o, {:evidence, n}, _except),
    do:
      Enum.sum(for o <- State.player(s, p).graveyard, do: Doppelgang.Card.mana_value(o.card)) >= n

  defp payable?(_s, _p, _o, :discard, _except), do: true
  defp payable?(_s, _p, _o, :discard_hand, _except), do: true
  defp payable?(s, p, _o, {:discard_random, n}, _except), do: length(State.hand(s, p)) >= n
  defp payable?(_s, _p, _o, :exert, _except), do: true
  defp payable?(_s, _p, _o, :exile_from_graveyard, _except), do: true
  defp payable?(_s, _p, _o, :bottom_from_graveyard, _except), do: true
  defp payable?(_s, _p, _o, :exile_from_hand, _except), do: true
  defp payable?(_s, _p, _o, {:discard_x}, _except), do: true
  # (X may be 0; "one or more", `x_min`, is seen to as X is chosen.)
  defp payable?(_s, _p, _o, {kind, _}, _except)
       when kind in [:tap_x, :sacrifice_many, :sacrifice_x, :exile_x],
       do: true

  # 119.4: X may be 0.
  defp payable?(_s, _p, _o, {:life_x}, _except), do: true
  defp payable?(_s, _p, _o, :exile_self, _except), do: true
  defp payable?(_s, _p, _o, :return_self, _except), do: true

  # 107.3: X may be 0.
  defp payable?(_s, _p, _o, {:remove_counters, _kind, n}, _except) when n in [:x, :all],
    do: true

  defp payable?(_s, _p, o, {:remove_counters, kind, n}, _except),
    do: counters(o, kind) >= n

  defp payable?(_s, _p, _o, {:put_counters, _kind, _n}, _except), do: true

  defp payable?(s, p, o, {kind, _} = cost, _except)
       when kind in [:sacrifice_a, :tap_a, :discard_a, :exile_a, :return_a, :choose_a],
       do: Casting.can_pay?(s, p, [cost], o.id, o.id)

  defp payable?(s, p, o, {:exile_symbols, _, _} = cost, _except),
    do: Casting.can_pay?(s, p, [cost], o.id, o.id)

  defp payable?(s, p, o, {:remove_counter_a, _, _} = cost, _except),
    do: Casting.can_pay?(s, p, [cost], o.id, o.id)

  defp payable?(s, p, o, {:tap_a, _} = cost, _except),
    do: Casting.can_sacrifice?(s, p, [cost], o.id)

  # 701.59a: collecting evidence.
  defp payable?(s, p, o, {:evidence, n}, _except) do
    others = Enum.reject(State.player(s, p).graveyard, &(&1.id == o.id))
    others |> Enum.map(&Card.mana_value(&1.card)) |> Enum.sum() >= n
  end

  # 702.122a: crew N, untapped creatures with total power N or more, besides itself.
  defp payable?(s, p, o, {:crew, n}, _except),
    do: Casting.crew_power(s, p, o.id) >= n

  defp payable?(s, p, o, {:exile_worth, _} = cost, _except),
    do: Casting.can_pay?(s, p, [cost], o.id, o.id)

  # 701.3d: only what is attached can be unattached.
  defp payable?(_s, _p, o, :unattach, _except), do: o.attached_to != nil

  # 107.3: with {X} in the cost, X may be 0.
  defp payable?(s, p, _o, {:mana, symbols}, except),
    do: Mana.affordable?(s, p, Casting.with_x(symbols, 0), except)

  # 701.17b: a player can't mill more cards than are in their library.
  defp payable?(s, p, _o, :mill, _except), do: State.player(s, p).library != []

  # 119.4: a player can pay life only if their life total is at least the payment.
  defp payable?(s, p, _o, {:life, n}, _except), do: State.can_pay_life?(s, p, n)
  # 701.57: that the cost paid with it is foraging.
  defp payable?(_s, _p, _o, {:forages}, _except), do: true
  defp payable?(s, p, _o, {:reveal_one, filters}, _except), do: revealed(s, p, filters) != nil

  # 122.1f. (X may be 0.)
  defp payable?(_s, _p, _o, {:energy, :x}, _except), do: true
  defp payable?(s, p, _o, {:energy, n}, _except), do: State.player(s, p).energy >= n

  # 107.3: "X can't be 0": the cost with X at its least.
  defp least_x({:mana, symbols}, %{x_min: n}), do: {:mana, Casting.with_x(symbols, n)}
  defp least_x(cost, _ability), do: cost

  defp counters(o, :any), do: o.counters |> Map.values() |> Enum.sum()
  defp counters(o, kind), do: Map.get(o.counters, kind, 0)

  @doc "701.9b: `p` discards `n` cards at random."
  def discard_random(s, p, n) do
    Enum.reduce(1..n//1, s, fn _, s ->
      case State.hand(s, p) do
        [] ->
          s

        hand ->
          {i, rng} = :rand.uniform_s(length(hand), s.rng)
          %{s | rng: rng} |> State.discard(p, Enum.at(hand, i - 1).id) |> elem(1)
      end
    end)
  end

  @doc "302.6: a summoning-sick creature without haste can't pay {T}."
  def sick?(game, o),
    do:
      o.summoning_sick and Characteristics.creature?(game, o) and
        not Characteristics.has?(game, o, :haste) and
        not Doppelgang.State.player_has?(game, o.controller, :abilities_haste)

  # 606.3: once a turn, and as many times more as an effect says.
  defp loyalty_used?(s, id) do
    {:loyalty, id} in s.activated and
      Enum.count(s.activated, &(&1 == {:loyalty, id})) >
        Enum.count(s.activated, &(&1 == {:loyalty_more, id}))
  end

  @doc "602.2a: the ability goes on the stack; then targets and costs, as for a spell."
  def start(%State{priority: p} = s, id, index) do
    source = State.permanent(s, id)
    ability = Enum.at(Characteristics.abilities(s, source), index)
    # 606.3: one loyalty ability of a permanent each turn, whichever it is.
    loyalty = if Map.get(ability, :loyalty, false), do: [{:loyalty, id}], else: []
    equip = if Map.get(ability, :equip, false), do: [{:equip, p}], else: []
    ability = for_less(s, p, ability)
    cost = effective_cost(s, p, source, ability)
    s = s |> Mana.used(id, index, ability) |> Mana.exhaust(id, ability)
    s = %{s | activated: equip ++ loyalty ++ s.activated}
    ability = %{ability | cost: cost}

    put_on_stack(s, p, source, ability)
  end

  @doc "An ability of a card in `p`'s hand (cycling), as `start/3`."
  def start_in_hand(%State{priority: p} = s, id, index) do
    source = Enum.find(State.hand(s, p), &(&1.id == id))
    ability = Enum.at(Characteristics.hand_abilities(s, source), index)
    put_on_stack(s, p, source, reduced(s, p, source, ability))
  end

  @doc "An ability of a card `p` owns in exile, as `start/3`."
  def start_in_exile(%State{priority: p} = s, id, index) do
    source = Enum.find(State.player(s, p).exile, &(&1.id == id))
    ability = Enum.at(source.exile_abilities, index)
    put_on_stack(s, p, source, reduced(s, p, source, ability))
  end

  @doc "An ability of a card in `p`'s graveyard, as `start/3`."
  def start_in_graveyard(%State{priority: p} = s, id, index) do
    source = Enum.find(State.player(s, p).graveyard, &(&1.id == id))
    ability = Enum.at(graveyard_abilities(s, p, source), index)
    put_on_stack(s, p, source, reduced(s, p, source, ability))
  end

  defp put_on_stack(s, p, source, ability) do
    mana = mana(ability.cost)
    object = %{on_stack(p, source, ability) | id: s.next_id}

    s =
      %{s | stack: [object | s.stack], next_id: s.next_id + 1, priority: p}
      |> State.event({:activate, p, source.card.name, object.id})
      |> then(
        &if(:waterbend in (Map.get(ability, :convoke) || []),
          do: State.event(&1, {:bend, :waterbend, p}),
          else: &1
        )
      )
      # 700.2b: a modal ability's mode is chosen as it's activated (each is an ability here).
      |> then(
        &if(Map.get(ability, :modal), do: State.event(&1, {:modes, p, object.id, [0]}), else: &1)
      )
      |> then(fn s ->
        if object.ability.loyalty,
          do: State.event(s, {:loyalty_ability, object.id}),
          else: s
      end)
      # 702.177: known of it for the rest of the turn ("if you've activated an exhaust ability").
      |> then(
        &if(object.ability.exhaust,
          do: State.event(&1, {:exhaust_ability, object.id}),
          else: &1
        )
      )

    # 602.2b, 601.2b: the value of X is announced first.
    if x_cost?(ability.cost),
      do: Casting.announce_x(s, p, object.id, mana, Casting.cost_choices_of(ability.cost)),
      else:
        Casting.continue(
          s,
          p,
          object.id,
          Casting.in_order(
            (ability.targets
             |> Enum.map(&Casting.with_worth(s, p, source, &1))
             |> Casting.divided_targets()) ++ Casting.shared(ability.effects),
            Casting.cost_choices_of(ability.cost)
          ),
          mana
        )
  end

  defp revealed(s, p, filters) do
    Enum.find(State.hand(s, p), fn o -> Enum.all?(filters, &Target.card_holds?(o.card, &1)) end)
  end

  @doc "Whether `p` can pay the cost besides mana for which a face-down permanent turns face up (702.37e)."
  def face_up?(s, p, %{card: %{original: %Card{morph_cost: cost}}} = o) when cost != nil,
    do: activatable?(s, p, o, face_up_ability(cost))

  def face_up?(_s, _p, _o), do: false

  @doc "Has `p` pay that cost, as an ability's is; it's turned face up at once (`Casting.continue/5`)."
  def start_face_up(s, p, o) do
    ability = face_up_ability(o.card.original.morph_cost)
    object = on_stack(p, o, ability)
    object = %{object | id: s.next_id, ability: Map.put(object.ability, :face_up, true)}
    s = %{s | stack: [object | s.stack], next_id: s.next_id + 1, priority: p}
    Casting.continue(s, p, object.id, Casting.cost_choices_of(ability.cost), mana(ability.cost))
  end

  defp face_up_ability(cost),
    do: %{kind: :activated, cost: cost, targets: [], effects: [{:turn_face_up, :source}]}

  # The ability as an object on the stack (602.2a), without its id yet.
  defp on_stack(p, source, ability) do
    other =
      Enum.reject(
        ability.cost,
        &(match?({:mana, _}, &1) or Casting.choice_cost?(&1))
      )

    %Object{
      id: nil,
      card: source.card,
      owner: p,
      controller: p,
      ability: %{
        source: source.id,
        craft: Map.get(ability, :craft, false),
        effects: ability.effects,
        targets: ability.targets,
        costs: other,
        cycling: Map.get(ability, :cycling, false),
        from: Map.get(ability, :from),
        x_colour: Map.get(ability, :x_colour),
        x_min: Map.get(ability, :x_min, 0),
        convoke: Map.get(ability, :convoke),
        # 606: the cost of a loyalty ability, for "whenever you activate a loyalty ability".
        loyalty: if(Map.get(ability, :loyalty, false), do: other),
        # 702.122a: a Vehicle's crew ability (a Mount's saddle has the same cost).
        crew:
          Enum.any?(ability.cost, &match?({:crew, _}, &1)) and {:saddle} not in ability.effects,
        uncopyable: Map.get(ability, :uncopyable, false),
        # 702.177a (a power-up ability is another thing).
        exhaust: Map.has_key?(ability, :exhaust) and not Map.get(ability, :power_up, false),
        power_up: Map.get(ability, :power_up, false),
        equip: Map.get(ability, :equip, false),
        target_reductions: Map.get(ability, :target_reductions, [])
      }
    }
  end

  @doc """
  602.2h: pays the costs that aren't mana (tapping or sacrificing the
  source) once targets are chosen. A no-op for spells.
  """
  def pay_other_costs(%State{} = s, id) do
    case Enum.find(s.stack, &(&1.id == id)) do
      %Object{ability: %{costs: [_ | _] = costs, source: source}} = object ->
        s = Enum.reduce(costs, s, &pay(&2, &1, source, object))
        State.update_spell(s, id, &%{&1 | ability: %{&1.ability | costs: []}})

      _ ->
        s
    end
  end

  defp pay(s, {:reveal_one, filters}, _source, %{controller: p}),
    do: State.event(s, {:reveal_in_hand, p, revealed(s, p, filters).card.name})

  defp pay(s, :tap, source, _ability), do: State.tap(s, source)

  defp pay(s, :untap_self, source, _ability) do
    s
    |> State.update_permanent(source, &Doppelgang.Turn.untap_permanent/1)
    |> State.event({:untap, source})
    |> State.event({:becomes_untapped, source})
  end

  defp pay(s, :tap_self, source, _ability), do: State.tap(s, source)

  # 702.151: "Unattach this".
  defp pay(s, :unattach, source, _ability),
    do: State.update_permanent(s, source, &%{&1 | attached_to: nil})

  # A cost of the permanent that granted the ability: paid by that permanent.
  defp pay(s, {:granter, cost}, _source, ability), do: pay(s, cost, ability.ability.from, ability)

  # 119.4: paying life is losing that much.
  defp pay(s, {:life, n}, _source, ability) do
    p = ability.controller
    Doppelgang.Events.apply(s, {:pay_life, p, n})
  end

  defp pay(s, {:forages}, _source, ability), do: State.event(s, {:forages, ability.controller})
  defp pay(s, {:energy, :x}, source, ability), do: pay(s, {:energy, ability.x}, source, ability)
  defp pay(s, {:energy, n}, _source, ability), do: State.pay_energy(s, ability.controller, n)

  defp pay(s, {:life_x}, _source, %{x: 0}), do: s
  defp pay(s, {:life_x}, source, %{x: n} = ability), do: pay(s, {:life, n}, source, ability)

  # 701.17a: to sacrifice a permanent, its controller moves it to its owner's graveyard.
  defp pay(s, :sacrifice, source, ability),
    do: State.sacrifice(s, ability.controller, State.permanent(s, source))

  # Removing counters of a kind from the source. ("Remove a counter", of any kind, is a
  # choice its controller makes: `Doppelgang.Casting`.)
  # (All of them: X is how many there are, `Casting.ability_x_values/5`.)
  # (One paid by the permanent that granted the ability: no X was asked for.)
  defp pay(s, {:remove_counters, kind, :all}, source, %{x: nil}) do
    case State.permanent(s, source) do
      %{counters: %{^kind => n}} when n > 0 -> remove_counters(s, source, kind, n)
      _ -> s
    end
  end

  defp pay(s, {:remove_counters, kind, how}, source, %{x: n}) when how in [:x, :all],
    do: if(n > 0, do: remove_counters(s, source, kind, n), else: s)

  defp pay(s, {:remove_counters, kind, n}, source, _ability),
    do: remove_counters(s, source, kind, n)

  # 606.4: a loyalty ability's "+N" cost puts N loyalty counters on its permanent.
  defp pay(s, {:put_counters, kind, n}, source, ability) do
    case State.permanent(s, source) do
      nil ->
        s

      o ->
        n = State.counters_put(s, o, kind, n, true)

        s
        |> State.update_permanent(source, fn o ->
          %{o | counters: Map.update(o.counters, kind, n, &(&1 + n))}
        end)
        |> State.event({:counters, source, kind, n, ability.controller})
    end
  end

  # 702.167a: craft exiles the permanent; the ability's source is the exiled card from then on,
  # for it to return.
  defp pay(s, :exile_self, source, ability) do
    {exiled, s} = State.leave_battlefield(s, State.permanent(s, source), :exile)
    State.update_spell(s, ability.id, &%{&1 | ability: %{&1.ability | source: exiled.id}})
  end

  # "Return ~ to its owner's hand" as a cost.
  defp pay(s, :return_self, source, _ability),
    do: s |> State.leave_battlefield(State.permanent(s, source), :hand) |> elem(1)

  # The ability goes on with the card in exile as its source.
  defp pay(s, :exile_from_hand, source, ability) do
    p = ability.controller
    {card, s} = State.move(s, p, :hand, source, :exile)

    s
    |> State.event({:exile_from_hand, p, card.card.name})
    |> State.update_spell(ability.id, &%{&1 | ability: %{&1.ability | source: card.id}})
  end

  defp pay(s, :bottom_from_graveyard, source, ability) do
    {card, s} = State.move(s, ability.controller, :graveyard, source, :library, :bottom)
    State.event(s, {:put_on_library, ability.controller, card.card.name})
  end

  defp pay(s, :exile_from_graveyard, source, ability) do
    p = ability.controller
    {card, s} = State.move(s, p, :graveyard, source, :exile)
    State.event(s, {:exile_from_graveyard, p, card.card.name})
  end

  # 702.29a: cycling discards the card; 702.29d: that's cycling it, which can trigger
  # "when you cycle this card" (`Doppelgang.Triggers`).
  defp pay(s, :discard, source, ability) do
    p = ability.controller
    {card, s} = State.discard(s, p, source)
    if ability.ability.cycling, do: State.event(s, {:cycle, p, card.card.name, card.id}), else: s
  end

  # Discarding the whole hand as a cost.
  defp pay(s, {:discard_random, n}, _source, ability),
    do: discard_random(s, ability.controller, n)

  defp pay(s, :discard_hand, _source, ability), do: State.discard_hand(s, ability.controller)

  # 701.17a: milling a card puts the top card of the library into the graveyard.
  defp pay(s, :mill, _source, ability) do
    p = ability.controller
    [top | _] = State.player(s, p).library
    {moved, s} = State.move(s, p, :library, top.id, :graveyard)
    State.event(s, {:mill, p, moved.card.name})
  end

  # 701.43a: "Exert ~".
  defp pay(s, :exert, source, _ability), do: State.exert(s, source)

  @doc "Removes `n` counters of `kind` from permanent `source`, as a cost."
  def remove_counters(s, source, kind, n) do
    s
    |> State.update_permanent(source, fn o ->
      left = Map.fetch!(o.counters, kind) - n
      counters = if left > 0, do: %{o.counters | kind => left}, else: Map.delete(o.counters, kind)
      # 702.176a: with its last time counter gone, an impended permanent is a creature again.
      if o.card.impended and not Map.has_key?(counters, :time),
        do: %{o | counters: counters, card: Doppelgang.Card.as_it_was(o.card)},
        else: %{o | counters: counters}
    end)
    |> State.event({:remove_counters, source, kind, n})
  end
end
