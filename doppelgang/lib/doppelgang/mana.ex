defmodule Doppelgang.Mana do
  @moduledoc """
  Mana pools and costs. A pool is a map of colour to amount; a cost is a
  list of symbols (see `Doppelgang.Card`).

  `:any` in a pool is mana of any colour whose colour hasn't been chosen
  yet, from Fertile Ground ("adds an additional one mana of any color",
  106.12a). The rules have its colour chosen as it's added; here it's
  chosen as it's spent. That allows exactly the same plays: nothing in
  these cards looks at the colour of mana in a pool before it's spent
  (Opus only counts how much was spent), and the pool empties at the end
  of each step either way. Revisit if such a card is added.
  """

  alias Doppelgang.{Activation, Card, Casting, Characteristics, Condition, State, Target}

  @colours ~w(W U B R G)a

  def add(pool, mana), do: Map.merge(pool, mana, fn _, a, b -> a + b end)

  @doc "Which mana in the pool could pay part of this cost."
  def payable_colours(pool, cost) do
    for {colour, n} <- pool, n > 0, Enum.any?(cost, &pays?(colour, &1)), do: colour
  end

  defp pays?(_colour, n) when is_integer(n), do: true
  # 107.4e: {2/G} is paid with {G}, or any mana pays part of {2}.
  defp pays?(_colour, {:hybrid, n, _}) when is_integer(n), do: true
  defp pays?(:any, {:hybrid, _, _}), do: true
  defp pays?(:any, symbol), do: symbol in @colours
  defp pays?(colour, {:hybrid, a, b}), do: colour in [a, b]
  defp pays?(colour, {:phyrexian, c}), do: colour == c
  defp pays?(colour, symbol), do: colour == symbol

  @doc """
  Pays one mana of `colour` from the pool: a symbol of that colour if the
  cost has one, else a hybrid symbol with that colour (107.4e), otherwise
  one generic. Returns `{pool, cost}`.
  """
  def pay(pool, cost, colour) do
    pool = Map.update!(pool, colour, &(&1 - 1))
    pool = if pool[colour] == 0, do: Map.delete(pool, colour), else: pool

    cost =
      cond do
        colour == :any ->
          pay_any(pool, cost)

        colour in cost ->
          List.delete(cost, colour)

        hybrid = Enum.find(cost, &(is_tuple(&1) and of_colour?(colour, &1))) ->
          List.delete(cost, hybrid)

        Enum.any?(cost, &is_integer/1) ->
          i = Enum.find_index(cost, &is_integer/1)
          n = Enum.at(cost, i)
          if n == 1, do: List.delete_at(cost, i), else: List.replace_at(cost, i, n - 1)

        # {2/G} paid with other mana is {2}: one of it paid.
        true ->
          i = Enum.find_index(cost, &match?({:hybrid, n, _} when is_integer(n), &1))
          List.replace_at(cost, i, elem(Enum.at(cost, i), 1) - 1)
      end

    {pool, cost}
  end

  defp of_colour?(colour, {:hybrid, a, b}), do: colour in [a, b]
  defp of_colour?(colour, {:phyrexian, c}), do: colour == c

  # Mana of any colour pays a coloured symbol nothing else in the pool can, else a hybrid
  # one, else generic, else any coloured symbol.
  defp pay_any(pool, cost) do
    coloured = Enum.filter(cost, &(&1 in @colours))

    symbol =
      Enum.find(coloured, &(Map.get(pool, &1, 0) == 0)) ||
        Enum.find(cost, &is_tuple/1) ||
        if(Enum.any?(cost, &is_integer/1), do: :generic, else: hd(coloured))

    case symbol do
      :generic -> reduce_generic(cost, 1)
      symbol -> List.delete(cost, symbol)
    end
  end

  @doc """
  Pays a mana cost entirely from the pool: each coloured symbol with its
  colour, then generic with colourless first, then the colours `needed`
  (what else is still to be paid: a filter land's {1} while casting) needs
  least, the colour there is most of first. Returns the pool left, or nil
  if it can't.
  """
  def spend(pool, cost, needed \\ []) do
    # {2/G}: {G} if there's green, else {2}.
    cost =
      Enum.map(cost, fn
        {:hybrid, n, c} when is_integer(n) -> if Map.get(pool, c, 0) > 0, do: c, else: n
        symbol -> symbol
      end)

    {generic, symbols} = Enum.split_with(cost, &is_integer/1)

    symbols
    |> Enum.sort_by(&is_tuple/1)
    |> Enum.reduce(pool, &spend_symbol/2)
    |> spend_generic(Enum.sum(generic), needed)
  end

  defp spend_symbol(_symbol, nil), do: nil

  defp spend_symbol({:hybrid, a, b}, pool),
    do: take(pool, a) || take(pool, b) || take(pool, :any)

  defp spend_symbol(colour, pool),
    do: take(pool, colour) || (colour in @colours && take(pool, :any)) || nil

  defp spend_generic(nil, _n, _needed), do: nil
  defp spend_generic(pool, 0, _needed), do: pool

  defp spend_generic(pool, n, needed) do
    colour =
      cond do
        Map.get(pool, :C, 0) > 0 ->
          :C

        pool |> Map.delete(:any) |> Enum.any?(fn {_, k} -> k > 0 end) ->
          pool
          |> Map.delete(:any)
          |> Enum.filter(fn {_, k} -> k > 0 end)
          |> Enum.max_by(fn {colour, k} -> k - Enum.count(needed, &pays?(colour, &1)) end)
          |> elem(0)

        Map.get(pool, :any, 0) > 0 ->
          :any

        true ->
          nil
      end

    if colour, do: spend_generic(take(pool, colour), n - 1, needed), else: nil
  end

  defp take(pool, colour) do
    case Map.get(pool, colour, 0) do
      0 -> nil
      1 -> Map.delete(pool, colour)
      n -> Map.put(pool, colour, n - 1)
    end
  end

  @doc "601.2f: a cost with `n` more generic mana (added to its generic part, if it has one)."
  def add_generic(cost, n) do
    case Enum.find_index(cost, &is_integer/1) do
      nil -> [n | cost]
      i -> List.update_at(cost, i, &(&1 + n))
    end
  end

  @doc """
  609.4b: a cost paid spending mana as though it were mana of any type:
  each symbol is paid with one mana of any type, as generic mana is (X
  stays X).
  """
  def any_type(cost) do
    {xs, symbols} = Enum.split_with(cost, &(&1 == :X))
    n = symbols |> Enum.map(&if(is_integer(&1), do: &1, else: 1)) |> Enum.sum()
    if n == 0, do: xs, else: xs ++ [n]
  end

  @doc "The cost with `n` of its generic mana taken off (as far as it has any)."
  def reduce_generic(cost, 0), do: cost

  def reduce_generic(cost, n) do
    case Enum.find_index(cost, &is_integer/1) do
      nil ->
        cost

      i ->
        m = Enum.at(cost, i)
        cost = if m <= n, do: List.delete_at(cost, i), else: List.replace_at(cost, i, m - n)
        reduce_generic(cost, max(n - m, 0))
    end
  end

  @doc """
  The permanents an attached Aura stops activating abilities: one of these
  restrictions (`Doppelgang.Card`) is among its static abilities.
  """
  def restricted(%State{battlefield: battlefield} = s, restrictions) do
    from_auras =
      for a <- battlefield,
          a.attached_to != nil,
          a.card.static != nil,
          Enum.any?(restrictions, &(&1 in a.card.static.keywords)),
          do: a.attached_to

    from_auras ++ restricted_by_effects(s, restrictions)
  end

  # And effects from resolution (detain, 701.35a).
  defp restricted_by_effects(%{effects: effects}, restrictions) do
    for e <- effects,
        Enum.any?(restrictions, &(&1 in Map.get(e, :keywords, []))),
        do: e.object
  end

  @doc """
  The mana abilities of a permanent as they are now, `{ability_index, ability}`,
  with `add` what each would add: "for each Elf on the battlefield" counted,
  "one mana of the chosen color" only for the colour chosen (614.12), and on
  a land, what Auras on it add whenever it's tapped for mana (605.1b,
  106.12a: a triggered mana ability, which resolves at once).
  """
  def abilities(%State{} = s, object) do
    {_restricted, extras} = attached(s)
    abilities(s, object, extras, Characteristics.abilities_changed(s))
  end

  # Its abilities as layers make them (613.1f: it may have lost them, or an Equipment may
  # grant one) for `changed` permanents, else its printed ones.
  defp abilities(s, object, extras, changed) do
    extras = Map.get(extras, object.id, [])

    printed =
      if changed != [] and object.id in changed,
        do: Characteristics.abilities(s, object),
        else: Card.abilities(object.card)

    abilities(s, object, printed, 0, extras)
  end

  defp abilities(_s, _object, [], _i, _extras), do: []

  defp abilities(s, object, [%{kind: :mana} = ability | rest], i, extras) do
    rest = abilities(s, object, rest, i + 1, extras)

    case effective(s, object, ability, extras) do
      nil -> rest
      ability -> [{i, ability} | rest]
    end
  end

  defp abilities(s, object, [_ | rest], i, extras), do: abilities(s, object, rest, i + 1, extras)

  # The ability with what it would add now, or nil if it wouldn't add anything.
  defp effective(_s, _object, ability, [])
       when not is_map_key(ability, :per) and not is_map_key(ability, :chosen),
       do: ability

  defp effective(_s, object, %{chosen: colour}, _extras) when colour != object.colour, do: nil

  defp effective(s, object, ability, extras) do
    extras = if Card.land?(object.card), do: extras, else: []

    case produced(s, object, ability, extras) do
      add when add == %{} -> nil
      add -> %{ability | add: add}
    end
  end

  defp produced(s, object, ability, extras) do
    add =
      case Map.get(ability, :per) do
        nil ->
          ability.add

        {:subtype, type} ->
          n = Enum.count(s.battlefield, &(type in &1.card.subtypes))
          for {colour, k} <- ability.add, n > 0, into: %{}, do: {colour, k * n}

        # 106.1b: one mana of each colour among the permanents that meet the requirement.
        {:colours_among, requirement} ->
          among =
            for o <- s.battlefield,
                Target.matches?(s, o, requirement, object.controller),
                c <- Characteristics.colours(s, o),
                uniq: true,
                do: c

          for c <- among, into: %{}, do: {c, 1}

        # "Add {G} for each creature you control".
        {:count, requirement} ->
          requirement = of_chosen_type(requirement, object)
          n = Enum.count(s.battlefield, &Target.matches?(s, &1, requirement, object.controller))
          for {colour, k} <- ability.add, n > 0, into: %{}, do: {colour, k * n}
      end

    if :tap in ability.cost, do: Enum.reduce(extras, add, &add(&2, &1)), else: add
  end

  # "Of the chosen type": the type the source chose as it entered.
  defp of_chosen_type({kind, filters}, object) when is_list(filters),
    do: {kind, chosen_type(filters, object)}

  defp of_chosen_type(requirement, _object), do: requirement

  # From what's attached to permanents, in one pass: those whose abilities can't be
  # activated (`restricted/2`), and what Auras add to the lands they're on, by land.
  defp attached(%{battlefield: battlefield}) do
    case Process.get(:mana_attached) do
      {^battlefield, value} ->
        value

      _ ->
        value = compute_attached(battlefield)
        Process.put(:mana_attached, {battlefield, value})
        value
    end
  end

  defp compute_attached(battlefield) do
    for a <- battlefield, a.attached_to != nil, reduce: {[], %{}} do
      {restricted, extras} ->
        restricted =
          if a.card.static != nil and :cant_activate in a.card.static.keywords,
            do: [a.attached_to | restricted],
            else: restricted

        extras =
          case a.card.mana_extra do
            nil ->
              extras

            kind ->
              Map.update(
                extras,
                a.attached_to,
                [extra(kind, a.colour)],
                &[extra(kind, a.colour) | &1]
              )
          end

        {restricted, extras}
    end
  end

  defp extra(:G, _colour), do: %{G: 1}
  defp extra(:any, _colour), do: %{any: 1}
  defp extra(:chosen, nil), do: %{}
  defp extra(:chosen, colour), do: %{colour => 1}

  @doc """
  Mana abilities `p` could activate now: `{permanent_id, ability_index, ability}`
  (see `abilities/2`). 302.6: not a {T} ability of a creature while it's
  summoning sick (unless it has haste); one that only sacrifices it (an
  Eldrazi Spawn) is fine. One with a mana cost (a filter: "{1}, {T}: Add one
  mana of any color") only with that mana in the pool.
  """
  def sources(%State{} = s, p),
    do: memo(:sources, s, p, fn -> sources(s, p, State.player(s, p).mana) end)

  # With a nil pool, mana costs are left out of account (for planning, `units/2`).
  defp sources(s, p, pool) do
    for {_, _, ability} = source <- all_sources(s, p, pool),
        not Enum.any?(ability.cost, &Casting.choice_cost?/1),
        do: source
  end

  @doc """
  Mana abilities of `p` whose cost needs a choice (sacrificing or tapping a permanent),
  as `{:activate, permanent_id, index, chosen}` actions, one for each permanent that could
  pay. They're left out of `sources/2`, so planning and paying for spells don't spend
  permanents on mana unasked.
  """
  def choice_activations(%State{} = s, p) do
    for {id, i, ability} <- all_sources(s, p, State.player(s, p).mana),
        Enum.any?(ability.cost, &Casting.choice_cost?/1),
        chosen <- choices(s, p, id, ability.cost),
        do: {:activate, id, i, chosen}
  end

  defp choices(s, p, id, cost) do
    cost
    |> Enum.filter(&Casting.choice_cost?/1)
    |> Enum.reduce([[]], fn part, acc ->
      for chosen <- acc,
          c <- Casting.cost_candidates(s, p, part, id),
          c not in chosen,
          do: chosen ++ [c]
    end)
  end

  defp all_sources(s, p, pool) do
    {restricted, extras} = attached(s)
    restricted = restricted ++ restricted_by_effects(s, [:cant_activate])
    changed = Characteristics.abilities_changed(s)

    for object <- s.battlefield,
        object.controller == p,
        object.id not in restricted,
        {i, ability} <- abilities(s, object, extras, changed),
        payable_costs?(s, p, object, ability.cost, pool),
        not (is_map_key(ability, :once_each_turn) and {object.id, i} in s.activated),
        Condition.holds?(s, Map.get(ability, :condition), p, object),
        {object.id, Map.get(ability, :exhaust)} not in s.exhausted,
        spendable?(s, object, ability),
        do: {object.id, i, ability}
  end

  # 106.6: "Spend this mana only to cast an Angel spell": offered only while paying for a
  # spell that fits (`State.spending_on`), its mana then spent as any other. (Mana that may
  # be spent on an ability, `{:ability_of, _}`, isn't tracked: only spells are paid for here.)
  defp spendable?(%{spending_on: nil}, _object, %{spend_only: _}), do: false

  defp spendable?(%{spending_on: spell}, object, %{spend_only: restrictions}) do
    Enum.any?(restrictions, fn
      {:spell, filters} -> Target.spell?(spell, chosen_type(filters, object), spell.controller)
      _ -> false
    end)
  end

  defp spendable?(_s, _object, _ability), do: true

  # "Of the chosen type": what the source chose as it entered (`Object.chosen_type`).
  defp chosen_type(filters, object) do
    Enum.map(filters, fn
      :chosen_type -> {:subtypes, List.wrap(object.chosen_type)}
      filter -> filter
    end)
  end

  defp payable_costs?(_s, _p, _object, [], _pool), do: true

  defp payable_costs?(s, p, object, [cost | rest], pool),
    do: cost_payable?(s, p, object, cost, pool) and payable_costs?(s, p, object, rest, pool)

  defp cost_payable?(s, _p, object, :tap, _pool),
    do: not object.tapped and not Activation.sick?(s, object)

  # 701.13b: a player can't mill more cards than are in their library.
  defp cost_payable?(s, p, _object, :mill, _pool), do: State.player(s, p).library != []

  defp cost_payable?(_s, _p, object, {:remove_counter, kind}, _pool),
    do: Map.get(object.counters, kind, 0) > 0

  # 119.4: a player can pay life only if their life total is at least the payment. Planning
  # (no pool) doesn't count on paying the last of it.
  defp cost_payable?(s, p, _object, {:life, n}, pool),
    do: State.player(s, p).life > n or (pool != nil and State.player(s, p).life == n)

  defp cost_payable?(s, p, object, cost, _pool)
       when is_tuple(cost) and elem(cost, 0) in [:sacrifice_a, :tap_a],
       do: Casting.cost_candidates(s, p, cost, object.id) != []

  defp cost_payable?(_s, _p, _object, {:mana, _cost}, nil), do: true
  defp cost_payable?(_s, _p, _object, {:mana, cost}, pool), do: spend(pool, cost) != nil
  defp cost_payable?(_s, _p, _object, _cost, _pool), do: true

  @doc """
  605.3a: `p` activates the mana ability `index` of permanent `id`: pays its
  cost and adds its mana to their pool, then does whatever else it does
  ("You gain 1 life").
  """
  def activate(%State{} = s, p, id, index, chosen \\ []) do
    object = State.permanent(s, id)
    {^index, ability} = List.keyfind(abilities(s, object), index, 0)
    s = %{s | activated: [{id, index} | s.activated]}
    s = exhaust(s, id, ability)

    {s, []} =
      Enum.reduce(ability.cost, {s, chosen}, fn
        cost, {s, [pick | rest]}
        when is_tuple(cost) and elem(cost, 0) in [:sacrifice_a, :tap_a] ->
          {pay_choice(s, p, cost, pick), rest}

        cost, {s, chosen} ->
          {pay_cost(s, p, id, cost), chosen}
      end)

    s
    |> State.update_player(p, &%{&1 | mana: add(&1.mana, ability.add)})
    |> State.event({:add_mana, p, object.card.name, ability.add})
    |> also(p, id, ability)
  end

  @doc "702.177a: records that an exhaust ability of permanent `id` has been activated."
  def exhaust(s, id, %{exhaust: line}), do: %{s | exhausted: [{id, line} | s.exhausted]}
  def exhaust(s, _id, _ability), do: s

  defp pay_cost(s, _p, id, :tap), do: State.tap(s, id)

  # 701.17a: sacrificing it moves it to its owner's graveyard.
  defp pay_cost(s, p, id, :sacrifice), do: State.sacrifice(s, p, State.permanent(s, id))

  # 701.13a: milling a card puts the top card of the library into the graveyard.
  defp pay_cost(s, p, _id, :mill) do
    [top | _] = State.player(s, p).library
    {moved, s} = State.move(s, p, :library, top.id, :graveyard)

    s
    |> State.update_player(p, &%{&1 | known_top: max(&1.known_top - 1, 0)})
    |> State.event({:mill, p, moved.card.name})
  end

  defp pay_cost(s, p, _id, {:life, n}), do: Doppelgang.Events.apply(s, {:pay_life, p, n})

  defp pay_cost(s, p, _id, {:mana, cost}),
    do: State.update_player(s, p, &%{&1 | mana: spend(&1.mana, cost, being_paid(s))})

  defp pay_cost(s, _p, id, {:put_counter, kind}),
    do:
      State.update_permanent(
        s,
        id,
        &%{&1 | counters: Map.update(&1.counters, kind, 1, fn n -> n + 1 end)}
      )

  defp pay_cost(s, _p, id, {:remove_counter, kind}),
    do:
      State.update_permanent(
        s,
        id,
        &%{&1 | counters: Map.update!(&1.counters, kind, fn n -> n - 1 end)}
      )

  # 701.17a: sacrificing a permanent as a cost; tapping an untapped permanent as a cost.
  defp pay_choice(s, p, {:sacrifice_a, _}, id), do: State.sacrifice(s, p, State.permanent(s, id))
  defp pay_choice(s, _p, {:tap_a, _}, id), do: s |> State.tap(id) |> State.event({:tap, id})

  defp also(s, p, id, ability) do
    s =
      case Map.get(ability, :damage_self) do
        nil -> s
        n -> Doppelgang.Damage.deal(s, State.permanent(s, id), {:player, p}, n, :damage)
      end

    s =
      case Map.get(ability, :gain_life) do
        nil ->
          s

        n ->
          Doppelgang.Events.apply(s, {:gain_life, p, n})
      end

    # "Put a nest counter on this creature."
    s =
      case Map.get(ability, :put_counter) do
        nil ->
          s

        kind ->
          s
          |> State.update_permanent(
            id,
            &%{&1 | counters: Map.update(&1.counters, kind, 1, fn n -> n + 1 end)}
          )
          |> State.event({:counters, id, kind, 1, p})
      end

    # "If there are no depletion counters on this land, sacrifice it."
    with kind when kind != nil <- Map.get(ability, :sacrifice_without),
         %{} = object <- State.permanent(s, id),
         0 <- Map.get(object.counters, kind, 0) do
      State.sacrifice(s, p, object)
    else
      _ -> s
    end
  end

  @doc """
  The next steps `p` could take towards paying `cost` (601.2g–h): spending
  a mana from their pool, `{:pay, colour}`, or activating a mana ability,
  `{:activate, permanent_id, index}`. Only steps that leave the rest
  payable are offered: tapping a dual land for the wrong colour could
  otherwise strand a cost halfway paid (the rules would let a player try
  and then undo it all, 728; offering only what works skips that).
  `reduce` is what can pay the cost besides mana (delve), applied to what's
  left before checking it.
  """
  def payment_options(%State{} = s, p, cost, reduce \\ & &1) do
    pool = State.player(s, p).mana
    units = units(s, p)

    pay =
      for colour <- payable_colours(pool, cost),
          {pool, cost} = pay(pool, cost, colour),
          payable?(pool, units, reduce.(cost)),
          do: {:pay, colour}

    activate =
      for {source, i, ability} <- sources(s, p),
          rest = units_after(s, p, units, source, life_cost(ability)),
          payable?(add(spend_for(pool, ability, cost), ability.add), rest, reduce.(cost)),
          do: {:activate, source, i}

    pay ++ activate
  end

  # The units left once the source is used: with life paid for it, there is less of it for the
  # sources that cost life too.
  defp units_after(_s, _p, units, source, 0), do: Enum.reject(units, &(elem(&1, 0) == source))

  defp units_after(s, p, _units, source, life) do
    s
    |> State.put_battlefield(Enum.reject(s.battlefield, &(&1.id == source)))
    |> State.update_player(p, &%{&1 | life: &1.life - life})
    |> compute_units(p)
  end

  defp life_cost(ability), do: Enum.sum(for {:life, n} <- ability.cost, do: n)

  defp spend_for(pool, ability, needed) do
    case for({:mana, cost} <- ability.cost, do: cost) do
      [] -> pool
      [cost] -> spend(pool, cost, needed)
    end
  end

  @doc """
  Whether `p` could pay `cost` from their pool plus their untapped mana
  sources, other than `except` (a permanent, or a list of them, that taps or is sacrificed
  for the same ability, so can't also make mana for it).
  """
  def affordable?(%State{} = s, p, cost, except \\ nil) do
    pool = State.player(s, p).mana
    except = List.wrap(except)

    # Without `except`, and so without what it adds to other sources (an Aura on a land
    # sacrificed for bargain).
    units =
      if except == [],
        do: units(s, p),
        else: units(State.put_battlefield(s, Enum.reject(s.battlefield, &(&1.id in except))), p)

    payable?(pool, units, cost) or phyrexian_with_life?(s, p, pool, units, cost)
  end

  # 107.4f: Phyrexian symbols paid with 2 life each (the first so many of them, all
  # alike in the costs there are).
  defp phyrexian_with_life?(s, p, pool, units, cost) do
    phyrexian = for {:phyrexian, _} = symbol <- cost, do: symbol
    life = State.player(s, p).life

    # The life paid is gone before the sources are tapped: those that cost life need what's left.
    Enum.any?(1..length(phyrexian)//1, fn k ->
      life >= 2 * k and
        payable?(
          pool,
          units_with_life(s, p, units, life - 2 * k),
          cost -- Enum.take(phyrexian, k)
        )
    end)
  end

  defp units_with_life(s, p, units, life) do
    if life == State.player(s, p).life,
      do: units,
      else: units(State.update_player(s, p, &%{&1 | life: life}), p)
  end

  @doc """
  `p`'s untapped mana sources as `{permanent_id, colours}`: each unit can
  make one mana of any one of those colours. A dual land has two mana
  abilities (305.6) but tapping for one uses up the other, so it's one
  unit. A source with one ability that makes more than one mana, such as a
  bounceland's {W}{U}, is a unit for each mana, all with its id.
  """
  def units(%State{} = s, p), do: memo(:units, s, p, fn -> compute_units(s, p) end)

  # Both are pure in the state, and a decision asks them again and again of the same state
  # (every card in hand, every cost): the last answer is kept in the process, found again by
  # comparing states, which is quick when they share their parts.
  defp memo(name, s, p, fun) do
    case Process.get(name) do
      {^p, ^s, value} ->
        value

      _ ->
        value = fun.()
        Process.put(name, {p, s, value})
        value
    end
  end

  defp compute_units(s, p) do
    s
    |> sources(p, nil)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 2))
    |> within_life(State.player(s, p).life - 1)
    |> Enum.flat_map(fn {id, abilities} ->
      {filters, plain} =
        Enum.split_with(abilities, fn a -> Enum.any?(a.cost, &match?({:mana, _}, &1)) end)

      plain = plain_units(id, plain)

      # A filter ({1}, {T}: Add one mana of any color) makes mana of its colours from
      # mana paid into it: `payable?/3` tries it both ways. Only with one plain unit or
      # none for the same {T}.
      case {filters, plain} do
        {[], plain} ->
          plain

        {[%{cost: cost} | _], [] = plain} ->
          [{id, [], {:filter, mana_of(cost), colours(filters)}} | plain]

        {[%{cost: cost} | _], [{^id, colours}]} ->
          [{id, colours, {:filter, mana_of(cost), colours(filters)}}]

        {_, plain} ->
          plain
      end
    end)
  end

  # 119.4: abilities that cost life, only of as many sources as the life pays for together
  # (first those that make nothing without it).
  defp within_life(sources, life) do
    costly =
      for {id, abilities} <- sources,
          n = abilities |> Enum.map(&life_cost/1) |> Enum.max(),
          n > 0,
          do: {Enum.any?(abilities, &(life_cost(&1) == 0)), id, n}

    {_, over} =
      Enum.reduce(Enum.sort(costly), {life, []}, fn {_, id, n}, {life, over} ->
        if n <= life, do: {life - n, over}, else: {life, [id | over]}
      end)

    if over == [],
      do: sources,
      else:
        for(
          {id, abilities} <- sources,
          abilities =
            if(id in over, do: Enum.filter(abilities, &(life_cost(&1) == 0)), else: abilities),
          abilities != [],
          do: {id, abilities}
        )
  end

  defp mana_of(cost), do: Enum.find_value(cost, fn c -> match?({:mana, _}, c) && elem(c, 1) end)

  defp colours(abilities),
    do:
      abilities
      |> Enum.flat_map(&Map.keys(&1.add))
      |> Enum.flat_map(&unit_colours/1)
      |> Enum.uniq()

  defp unit_colours(:any), do: @colours
  defp unit_colours(colour), do: [colour]

  defp plain_units(_id, []), do: []

  defp plain_units(id, [%{add: add}]),
    do: for({colour, n} <- add, _ <- 1..n, do: {id, unit_colours(colour)})

  # A choice of abilities (a dual land): what they all add, then one unit of any of the
  # colours of the rest.
  defp plain_units(id, abilities) do
    adds = Enum.map(abilities, & &1.add)

    common =
      Enum.reduce(adds, fn add, acc ->
        for {c, n} <- acc, m = min(n, Map.get(add, c, 0)), m > 0, into: %{}, do: {c, m}
      end)

    rest =
      for add <- adds, do: Map.keys(Map.filter(add, fn {c, n} -> n > Map.get(common, c, 0) end))

    common_units = plain_units(id, [%{add: common}])

    if Enum.all?(rest, &(&1 != [])),
      do:
        common_units ++
          [{id, rest |> List.flatten() |> Enum.flat_map(&unit_colours/1) |> Enum.uniq()}],
      else: common_units
  end

  @doc """
  Whether `cost` can be paid from `pool` plus `units` (see `units/2`).
  Each coloured symbol needs its own mana of that colour; generic symbols
  take whatever is left.
  """
  def payable?(pool, units, cost) when not is_map_key(pool, :any) do
    case Enum.split_with(units, &(tuple_size(&1) == 3)) do
      {[], units} -> payable_hybrid?(pool, units, cost)
      {filters, units} -> payable_filtered?(pool, units, cost, filters)
    end
  end

  def payable?(pool, units, cost) do
    {any, pool} = Map.pop(pool, :any)
    payable?(pool, List.duplicate({:pool, @colours}, any) ++ units, cost)
  end

  # Each filter is either its plain unit or makes one mana of its colours, its own cost
  # added to what's to be paid.
  defp payable_filtered?(pool, units, cost, []), do: payable_hybrid?(pool, units, cost)

  defp payable_filtered?(pool, units, cost, [{id, plain, {:filter, extra, out}} | rest]) do
    plain = if plain == [], do: [], else: [{id, plain}]

    payable_filtered?(pool, plain ++ units, cost, rest) or
      payable_filtered?(pool, [{id, out} | units], cost ++ extra, rest)
  end

  defp payable_hybrid?(pool, units, cost) do
    case Enum.split_with(cost, &is_tuple/1) do
      {[], cost} ->
        payable_plain?(pool, units, cost)

      # 107.4e: each hybrid symbol is paid with one of its colours: payable if some choice is.
      {[{:hybrid, a, b} | hybrids], rest} ->
        payable_hybrid?(pool, units, [a | hybrids ++ rest]) or
          payable_hybrid?(pool, units, [b | hybrids ++ rest])

      # 107.4f: with mana, a Phyrexian symbol is one of its colour (`affordable?/4` also
      # considers paying life).
      {[{:phyrexian, c} | others], rest} ->
        payable_hybrid?(pool, units, [c | others ++ rest])
    end
  end

  defp payable_plain?(pool, units, cost) do
    {coloured, generic} = Enum.split_with(cost, &is_atom/1)
    {fixed, flexible} = Enum.split_with(units, &match?({_, [_]}, &1))

    counts =
      Enum.reduce(fixed, pool, fn {_, [c]}, counts -> Map.update(counts, c, 1, &(&1 + 1)) end)

    # A coloured symbol takes mana that can only be that colour where there is some: that
    # mana could otherwise only pay generic, which any mana can, so it's never worse.
    {missing, left} =
      Enum.reduce(coloured, {[], counts}, fn c, {missing, counts} ->
        if Map.get(counts, c, 0) > 0,
          do: {missing, Map.update!(counts, c, &(&1 - 1))},
          else: {[c | missing], counts}
      end)

    flexible = Enum.map(flexible, &elem(&1, 1))

    Enum.sum(Map.values(left)) + length(flexible) - length(missing) >= Enum.sum(generic) and
      assign(missing, flexible)
  end

  # Each colour still missing from a different source that can make it.
  defp assign([], _units), do: true

  defp assign([c | rest], units) do
    units
    |> Enum.with_index()
    |> Enum.any?(fn {colours, i} -> c in colours and assign(rest, List.delete_at(units, i)) end)
  end

  # The mana cost being paid (casting a spell or activating an ability), if any.
  defp being_paid(%State{pending: {:casting, _, _, [], cost}}), do: cost
  defp being_paid(_s), do: []
end
