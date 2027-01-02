defmodule Doppelgang.Mana do
  @moduledoc """
  Mana pools and costs. A pool is a map of colour to amount; a cost is a
  list of symbols (see `Doppelgang.Card`).

  `:any` in a pool is mana of any colour whose colour hasn't been chosen
  yet, from Fertile Ground ("adds an additional one mana of any color",
  106.12a), and `{:either, [colour]}` mana of one of those ("two mana in any
  combination of {U} and/or {R}"). The rules have its colour chosen as it's
  added; here it's chosen as it's spent. That allows exactly the same plays:
  nothing looks at the colour of mana in a pool before it's spent, and the
  pool empties at the end of each step either way. What looks at the colours
  spent (converge, `colours_spent/1`) takes the choice that serves the caster.

  `{:rider, key, rider}` is mana with something attached (106.6), `key` being
  any of the above and `rider` a map: `only: [restriction]` ("Spend this mana
  only to cast an Angel spell"), `not_on: restriction` ("This mana can't be
  spent to cast nonartifact spells"), each `{:spell, filters}` or
  `{:ability_of, filters}`, and `then: {filters, keyword}`, what a spell with
  those qualities it's spent on gets ("that spell can't be countered", "it
  gains haste until end of turn", `Doppelgang.Casting`), or `{:enters_with, counters}` for a
  permanent spell; and `no_generic: true` ("This mana can't be spent to pay generic mana costs").
  """

  alias Doppelgang.{Activation, Card, Casting, Characteristics, Condition, State, Target}

  @colours ~w(W U B R G)a

  def add(pool, mana), do: Map.merge(pool, mana, fn _, a, b -> a + b end)

  @doc "The mana itself, without what's attached to it (`{:rider, key, rider}`)."
  def base({:rider, key, _rider}), do: key
  def base(key), do: key

  @doc "The colours (and `:C`) mana in a pool, or that an ability adds, may be."
  # 107.4h: mana from a snow source, which {S} is paid with.
  def colours_of({:rider, key, %{snow: true}}), do: colours_of(key) ++ [:S]
  def colours_of({:rider, key, _rider}), do: colours_of(key)
  def colours_of(:any), do: @colours
  def colours_of({:either, colours}), do: colours
  def colours_of(colour), do: [colour]

  @doc "Which mana in the pool could pay part of this cost, what's restricted to it first."
  def payable_colours(pool, cost) do
    for({key, n} <- pool, n > 0, Enum.any?(cost, &pays?(key, &1)), do: key)
    |> Enum.sort_by(&(not match?({:rider, _, _}, &1)))
  end

  # "This mana can't be spent to pay generic mana costs."
  defp pays?({:rider, key, %{no_generic: true}}, symbol) do
    case symbol do
      n when is_integer(n) -> false
      {:hybrid, n, colour} when is_integer(n) -> colour in colours_of(key)
      _ -> pays?(key, symbol)
    end
  end

  defp pays?(_key, n) when is_integer(n), do: true
  # 107.4e: {2/G} is paid with {G}, or any mana pays part of {2}.
  defp pays?(_key, {:hybrid, n, _}) when is_integer(n), do: true
  defp pays?(key, {:hybrid, a, b}), do: Enum.any?(colours_of(key), &(&1 in [a, b]))
  defp pays?(key, {:phyrexian, symbol}), do: pays?(key, symbol)
  defp pays?(key, symbol), do: symbol in colours_of(key)

  @doc """
  Pays one mana (`key`) from the pool: a symbol of its colour if the
  cost has one, else a hybrid symbol with that colour (107.4e), otherwise
  one generic. Returns `{pool, cost}`.
  """
  def pay(pool, cost, key) do
    pool = take(pool, key)

    cost =
      case colours_of(key) do
        [colour] -> pay_colour(cost, colour)
        colours -> pay_either(pool, cost, colours)
      end

    {pool, cost}
  end

  defp pay_colour(cost, colour) do
    cond do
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
  end

  defp of_colour?(colour, {:hybrid, a, b}), do: colour in [a, b]
  defp of_colour?(colour, {:phyrexian, {:hybrid, a, b}}), do: colour in [a, b]
  defp of_colour?(colour, {:phyrexian, c}), do: colour == c

  # Mana of any of several colours pays a coloured symbol nothing else in the pool can, else
  # a hybrid one, else generic, else any coloured symbol of those.
  defp pay_either(pool, cost, colours) do
    coloured = Enum.filter(cost, &(&1 in colours))

    symbol =
      Enum.find(coloured, fn c -> not Enum.any?(pool, fn {k, _} -> base(k) == c end) end) ||
        Enum.find(cost, fn symbol ->
          is_tuple(symbol) and Enum.any?(colours, &of_colour?(&1, symbol))
        end)

    cond do
      symbol != nil -> List.delete(cost, symbol)
      Enum.any?(cost, &is_integer/1) -> reduce_generic(cost, 1)
      coloured != [] -> List.delete(cost, hd(coloured))
      true -> pay_colour(cost, :C)
    end
  end

  @doc """
  106.6: the mana in `p`'s pool that may be spent on what's being paid for
  (`State.spending_on`: a spell or an ability on the stack; nil for anything else).
  """
  def usable_pool(s, p) do
    pool = State.player(s, p).mana

    if pool != %{} and Enum.any?(pool, &match?({{:rider, _, _}, _}, &1)),
      do: Map.filter(pool, fn {key, _} -> usable?(s, p, key) end),
      else: pool
  end

  defp usable?(s, p, {:rider, _, %{only: only}}), do: Enum.any?(only, &spending?(s, p, &1))
  defp usable?(s, p, {:rider, _, %{not_on: not_on}}), do: not spending?(s, p, not_on)
  defp usable?(_s, _p, _key), do: true

  defp spending?(%{spending_on: nil}, _p, _restriction), do: false

  defp spending?(%{spending_on: spell}, p, {:spell, filters}),
    do: spell.ability == nil and Target.spell?(spell, filters, p)

  # 709.5e, 708.8: a special action (`special/3`).
  defp spending?(%{spending_on: object}, _p, {:action, action}),
    do: match?(%{action: ^action}, object.ability)

  defp spending?(%{spending_on: %{ability: %{action: _}}}, _p, _restriction), do: false

  # 702.6a: an equip ability.
  defp spending?(%{spending_on: object}, _p, {:ability_of, [:equip]}),
    do: object.ability != nil and Map.get(object.ability, :equip, false)

  # "Only on costs that contain {X}": of an ability, that has an X chosen for it.
  defp spending?(%{spending_on: object}, _p, {:ability_of, [:x_cost]}),
    do: object.ability != nil and object.x != nil

  # An ability of a source with those qualities (on the battlefield, or a card elsewhere).
  defp spending?(%{spending_on: object} = s, p, {:ability_of, filters}) do
    source = object.ability && State.permanent(s, object.ability.source)

    cond do
      object.ability == nil -> false
      source != nil -> Target.matches?(s, source, {:permanent, filters}, p)
      true -> Enum.all?(filters, &Target.card_holds?(object.card, &1))
    end
  end

  @doc """
  The state as `object` (a spell or an ability) is paid for: with `spending_on`, if any mana
  there is or could be made says what it may be spent on.
  """
  def spending(%State{} = s, object) do
    cares? =
      Characteristics.abilities_changed(s) != [] or elem(attached(s), 3) or
        Enum.any?(s.players, fn {_, player} ->
          Enum.any?(player.mana, &match?({{:rider, _, _}, _}, &1))
        end) or
        Enum.any?(Characteristics.saying(s, :player_has), fn o ->
          Enum.any?(o.card.player_has, &match?({:life_for_spells, _, _}, &1))
        end)

    %{s | spending_on: if(cares?, do: object)}
  end

  @doc """
  The state as the special action `action` (116.2) with permanent `o` is paid for: `:unlock_door` or
  `:face_up`.
  """
  def special(s, o, action),
    do: spending(s, %Doppelgang.Object{o | ability: %{action: action, source: o.id}})

  @doc "What spending this mana (`key`) on `spell` gives the spell, a keyword, or nil."
  def rider_gives({:rider, _, %{then: {filters, keyword}}}, %{ability: nil} = spell),
    do: if(Target.spell?(spell, filters, spell.controller), do: keyword)

  def rider_gives(_key, _spell), do: nil

  @doc """
  How many colours of mana were spent (`spent`: `Doppelgang.Object`), mana of any or of either colour
  being of the colour that adds one, if it can.
  """
  def colours_spent(spent) do
    {plain, either} =
      Enum.split_with(for({key, n} <- spent, n > 0, do: {colours_of(key) -- [:S], n}), fn {cs, _} ->
        match?([_], cs)
      end)

    plain = for {[c], _} <- plain, c in @colours, uniq: true, do: c
    either |> Enum.flat_map(fn {cs, n} -> List.duplicate(cs, n) end) |> most_colours(plain)
  end

  @doc "What `key` counts as spent for: its colour, the one it paid for if it could be several."
  def spent_as(key, cost, left) do
    case {colours_of(key), cost -- left} do
      {[_], _} -> base(key)
      {colours, [symbol]} -> if symbol in (colours -- [:S]), do: symbol, else: base(key)
      _ -> base(key)
    end
  end

  defp most_colours([], colours), do: length(colours)

  defp most_colours([either | rest], colours) do
    case either -- colours do
      [] -> most_colours(rest, colours)
      new -> new |> Enum.map(&most_colours(rest, [&1 | colours])) |> Enum.max()
    end
  end

  @doc "The most mana of `colour` that could be among what was spent."
  def spent_of(spent, colour),
    do: Enum.sum(for {key, n} <- spent, colour in colours_of(key), do: n)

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
        {:hybrid, n, c} when is_integer(n) -> if take_colour(pool, c), do: c, else: n
        symbol -> symbol
      end)

    {generic, symbols} = Enum.split_with(cost, &is_integer/1)

    symbols
    |> Enum.sort_by(&is_tuple/1)
    |> Enum.reduce(pool, &spend_symbol/2)
    |> spend_generic(Enum.sum(generic), needed)
  end

  defp spend_symbol(_symbol, nil), do: nil

  defp spend_symbol({:hybrid, a, b}, pool), do: take_colour(pool, a) || take_colour(pool, b)
  defp spend_symbol({:phyrexian, symbol}, pool), do: spend_symbol(symbol, pool)
  defp spend_symbol(colour, pool), do: take_colour(pool, colour)

  defp spend_generic(nil, _n, _needed), do: nil
  defp spend_generic(pool, 0, _needed), do: pool
  defp spend_generic(pool, _n, _needed) when pool == %{}, do: nil

  defp spend_generic(pool, n, needed) do
    case Enum.filter(pool, fn {key, _} -> pays?(key, 1) end) do
      [] ->
        nil

      usable ->
        {key, _} =
          Enum.min_by(usable, fn {key, k} ->
            {base(key) != :C, length(colours_of(key)), Enum.count(needed, &pays?(key, &1)) - k}
          end)

        spend_generic(take(pool, key), n - 1, needed)
    end
  end

  # One mana of that colour, from what can be the fewest colours.
  defp take_colour(pool, colour) do
    case Enum.filter(Map.keys(pool), &(colour in colours_of(&1))) do
      [] -> nil
      keys -> take(pool, Enum.min_by(keys, &length(colours_of(&1))))
    end
  end

  defp take(pool, key) do
    case Map.get(pool, key, 0) do
      0 -> nil
      1 -> Map.delete(pool, key)
      n -> Map.put(pool, key, n - 1)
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
    {xs, symbols} = Enum.split_with(cost, &(&1 == :X or (is_tuple(&1) and elem(&1, 0) == :less)))
    n = symbols |> Enum.map(&if(is_integer(&1), do: &1, else: 1)) |> Enum.sum()
    if n == 0, do: xs, else: xs ++ [n]
  end

  @doc """
  609.4b: a cost paid spending mana as though it were mana of any colour: a coloured symbol
  takes any one mana, {C} still colourless mana.
  """
  def any_colour(cost) do
    {coloured, rest} = Enum.split_with(cost, &coloured_symbol?/1)
    if coloured == [], do: cost, else: add_generic(rest, length(coloured))
  end

  defp coloured_symbol?(symbol) when is_tuple(symbol), do: elem(symbol, 0) != :less
  defp coloured_symbol?(symbol), do: symbol in [:W, :U, :B, :R, :G]

  @doc """
  609.4b: `cost` with colorless mana spent on it as though it were mana of any color: each coloured symbol
  takes {C} too.
  """
  def colourless_as_any(cost) do
    Enum.map(cost, &if(&1 in [:W, :U, :B, :R, :G], do: {:hybrid, :C, &1}, else: &1))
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

    from_auras ++ restricted_by_effects(s, restrictions) ++ restricted_by_name(s, restrictions)
  end

  # "Activated abilities of sources with the chosen name can't be activated", mana abilities among
  # them (`player_has: {:chosen_abilities, :no_mana}`).
  defp restricted_by_name(s, restrictions) do
    names =
      if :cant_activate in restrictions,
        do:
          for(
            q <- Characteristics.saying(s, :player_has),
            {:chosen_abilities, :no_mana} <- q.card.player_has,
            {:named, name} <- [q.chosen_type],
            do: name
          ),
        else: []

    if names == [], do: [], else: for(o <- s.battlefield, o.card.name in names, do: o.id)
  end

  # And effects from resolution (detain, 701.35a), and what other permanents say of them
  # ("Activated abilities of artifacts, creatures, and planeswalkers can't be activated.").
  defp restricted_by_effects(%{effects: effects} = s, restrictions) do
    from_effects =
      for e <- effects,
          Enum.any?(restrictions, &(&1 in Map.get(e, :keywords, []))),
          do: e.object

    said? =
      Enum.any?(s.battlefield, fn o ->
        Enum.any?(o.card.statics, fn static ->
          Enum.any?(restrictions, &(&1 in Map.get(static, :keywords, [])))
        end)
      end)

    if said?,
      do:
        from_effects ++
          for(
            o <- s.battlefield,
            Enum.any?(restrictions, &Characteristics.has?(s, o, &1)),
            do: o.id
          ),
      else: from_effects
  end

  @doc """
  The mana abilities of a permanent as they are now, `{ability_index, ability}`,
  with `add` what each would add: "for each Elf on the battlefield" counted,
  "one mana of the chosen color" only for the colour chosen (614.12), and on
  a land, what Auras on it add whenever it's tapped for mana (605.1b,
  106.12a: a triggered mana ability, which resolves at once).
  """
  def abilities(%State{} = s, object) do
    abilities(s, object, attached(s), Characteristics.abilities_changed(s))
  end

  # Its abilities as layers make them (613.1f: it may have lost them, or an Equipment may
  # grant one) for `changed` permanents, else its printed ones.
  defp abilities(s, object, {_restricted, extras, triggered, _rider?}, changed) do
    # "Whenever you tap a Forest for mana, add an additional {G}" (605.1b), of a permanent of
    # the same player's.
    extras =
      Map.get(extras, object.id, []) ++
        for {p, requirement, add} <- triggered,
            p == object.controller,
            Target.matches?(s, object, requirement, p),
            do: add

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
      ability -> [{i, Activation.reduced(s, object.controller, object, ability)} | rest]
    end
  end

  defp abilities(s, object, [_ | rest], i, extras), do: abilities(s, object, rest, i + 1, extras)

  # The ability with what it would add now, or nil if it wouldn't add anything.
  defp effective(_s, _object, ability, [])
       when not is_map_key(ability, :per) and not is_map_key(ability, :chosen) and
              not is_map_key(ability, :exiled_colour),
       do: ability

  defp effective(_s, object, %{chosen: colour}, _extras) when colour != object.colour, do: nil

  defp effective(s, object, ability, extras) do
    # "One mana of any of the exiled card's colors" (607.2a).
    if Map.get(ability, :exiled_colour) in [nil | exiled_colours(s, object, ability)],
      do: with_produced(s, object, ability, extras)
  end

  defp exiled_colours(s, object, %{exiled_colour: _}) do
    ids = for {_owner, id} <- Map.get(s.exiled_by, object.id, %{cards: []}).cards, do: id

    for p <- s.order,
        card <- State.player(s, p).exile,
        card.id in ids,
        colour <- Card.colours(card.card),
        uniq: true,
        do: colour
  end

  defp exiled_colours(_s, _object, _ability), do: []

  defp with_produced(s, object, ability, extras) do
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

        # 404.2: cards in its controller's graveyard.
        {:graveyard_cards, types} ->
          n =
            Enum.count(State.player(s, object.controller).graveyard, fn card ->
              Enum.any?(card.card.types, &(&1 in types))
            end)

          for {colour, k} <- ability.add, n > 0, into: %{}, do: {colour, k * n}

        # 702.167c: each colour of the cards used to craft it.
        :exiled_colours ->
          s
          |> Target.exiled_with(object.id)
          |> Enum.flat_map(&Card.colours(&1.card))
          |> Map.new(&{&1, 1})

        {:creature_types_among, requirement} ->
          n = Doppelgang.Condition.creature_types_among(s, requirement, object.controller)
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

          n =
            Enum.count(
              s.battlefield,
              &Target.matches?(s, &1, requirement, object.controller, object.id)
            )

          for {colour, k} <- ability.add, n > 0, into: %{}, do: {colour, k * n}

        # "One mana of that color for each different power among creatures you control".
        {:different_powers, requirement} ->
          powers =
            for o <- s.battlefield,
                Target.matches?(s, o, requirement, object.controller),
                uniq: true,
                do: Characteristics.power(s, o)

          times(ability.add, length(powers))

        # "Add {C} for each charge counter on ~".
        {:source_counters, kind} ->
          times(ability.add, Map.get(object.counters, kind, 0))

        # "... the greatest power among creatures you control", "the greatest number of creatures you
        # control that have a creature type in common".
        {kind, requirement} when kind in [:greatest_power, :most_sharing_type] ->
          among =
            for o <- s.battlefield, Target.matches?(s, o, requirement, object.controller), do: o

          n =
            if kind == :greatest_power,
              do: among |> Enum.map(&Characteristics.power(s, &1)) |> Enum.max(fn -> 0 end),
              else: Characteristics.most_sharing_type(s, among)

          times(ability.add, n)

        # "Add {C}{C} for each card revealed this way": all of them that may be (more mana is never
        # worse: what's left of it is lost at no cost).
        {:revealed, filters} ->
          times(ability.add, length(in_hand(s, object.controller, filters)))

        # Any other amount.
        {:amount, amount} ->
          times(
            ability.add,
            Doppelgang.Resolution.amount_for(s, object.controller, object, amount)
          )

        # "Add X mana ..., where X is ~'s power."
        :source_power ->
          times(ability.add, Characteristics.power(s, object))
      end

    if :tap in ability.cost do
      # 614.1a: "it produces three times as much of that mana instead", of what the permanent
      # itself makes; what a triggered mana ability adds besides (605.1b) isn't its mana.
      {multiples, extras} = Enum.split_with(extras, &match?({:times, _}, &1))
      add = Enum.reduce(multiples, add, fn {:times, n}, add -> times(add, n) end)
      Enum.reduce(extras, add, &extra_mana(&2, &1, add))
    else
      add
    end
  end

  # "Add one mana of any type that permanent produced": of the mana the ability itself makes.
  defp extra_mana(total, :produced, made) when map_size(made) > 0 do
    case made |> Map.keys() |> Enum.flat_map(&colours_of/1) |> Enum.uniq() do
      [type] -> add(total, %{type => 1})
      @colours -> add(total, %{any: 1})
      types -> add(total, %{{:either, types} => 1})
    end
  end

  defp extra_mana(total, :produced, _made), do: total

  # "Whenever you tap a land for {C}, add an additional {C}."
  defp extra_mana(total, {:made, more}, made),
    do:
      if(Enum.all?(more, fn {key, _} -> is_map_key(made, key) end),
        do: add(total, more),
        else: total
      )

  defp extra_mana(total, more, _made), do: add(total, more)

  defp times(add, n), do: for({key, k} <- add, n > 0, into: %{}, do: {key, k * n})

  # (Not the card that's about to be cast with the mana: it's on the stack by then.)
  defp in_hand(s, p, filters) do
    cards =
      for o <- State.hand(s, p), Enum.all?(filters, &Target.card_holds?(o.card, &1)), do: o

    case s.spending_on do
      %{ability: nil, id: id, card: %{name: name}} ->
        if Enum.any?(s.stack, &(&1.id == id)) or
             match?({kind, _, _, _, _} when kind in [:announcing, :casting], s.pending),
           do: cards,
           else: List.delete(cards, Enum.find(cards, &(&1.card.name == name)))

      _ ->
        cards
    end
  end

  # "Of the chosen type": the type the source chose as it entered.
  defp of_chosen_type({kind, filters}, object) when is_list(filters),
    do: {kind, chosen_type(filters, object)}

  defp of_chosen_type(requirement, _object), do: requirement

  # From the permanents on the battlefield, in one pass: those whose abilities can't be
  # activated (`restricted/2`); what Auras add to the lands they're on, by land; what else
  # is added whenever a player taps some permanents for mana, `{player, requirement, add}`;
  # whether some mana ability's mana has anything attached to it (106.6).
  defp attached(game) do
    battlefield = Characteristics.in_force(game)

    case Process.get(:mana_attached) do
      {^battlefield, value} ->
        value

      _ ->
        value = compute_attached(game, battlefield)
        Process.put(:mana_attached, {battlefield, value})
        value
    end
  end

  defp compute_attached(game, battlefield) do
    {restricted, extras} =
      for a <- battlefield, a.attached_to != nil, reduce: {[], %{}} do
        {restricted, extras} ->
          restricted =
            if a.card.static != nil and :cant_activate in a.card.static.keywords,
              do: [a.attached_to | restricted],
              else: restricted

          extras =
            for %{tapped: :attached, add: add} <- List.wrap(a.card.mana_extra), reduce: extras do
              extras ->
                add = extra(add, a.colour)
                Map.update(extras, a.attached_to, [add], &[add | &1])
            end

          {restricted, extras}
      end

    triggered =
      for o <- Characteristics.saying(game, :mana_extra),
          %{tapped: requirement, add: add} = extra when requirement != :attached <-
            List.wrap(o.card.mana_extra),
          p <- if(extra[:whose] == :any, do: game.order, else: [o.controller]),
          do: {p, requirement, add}

    # "Until end of turn, whenever you tap a Mountain for mana, add an additional {R}."
    triggered =
      triggered ++
        for %{mana_extra: %{tapped: requirement, add: add}, player: p} <- game.effects,
            do: {p, requirement, add}

    rider? = Enum.any?(Characteristics.speakers(game), &Characteristics.rider?(&1.card))

    {restricted, extras, triggered, rider?}
  end

  defp extra(:chosen, nil), do: %{}
  defp extra(:chosen, colour), do: %{colour => 1}
  defp extra(add, _colour), do: add

  @doc """
  Mana abilities `p` could activate now: `{permanent_id, ability_index, ability}`
  (see `abilities/2`). 302.6: not a {T} ability of a creature while it's
  summoning sick (unless it has haste); one that only sacrifices it (an
  Eldrazi Spawn) is fine. One with a mana cost (a filter: "{1}, {T}: Add one
  mana of any color") only with that mana in the pool.
  """
  def sources(%State{} = s, p) do
    if silenced?(s, p),
      do: [],
      else: memo(:sources, s, p, fn -> sources(s, p, pool_for_abilities(s, p)) end)
  end

  @doc "101.2: whether `p` can't activate abilities this turn (mana abilities among them)."
  def silenced?(s, p), do: Enum.any?(s.effects, &match?(%{cant_activate: true, player: ^p}, &1))

  # The pool as far as it can pay for a mana ability (which is no spell, 106.6).
  defp pool_for_abilities(s, p), do: usable_pool(%{s | spending_on: nil}, p)

  # 605.3a: "Activate only as an instant" isn't while casting a spell or activating an ability.
  defp set_apart?(ability),
    do: is_map_key(ability, :instant) or Enum.any?(ability.cost, &Casting.choice_cost?/1)

  # With a nil pool, mana costs are left out of account (for planning, `units/2`).
  defp sources(s, p, pool) do
    for {_, _, ability} = source <- all_sources(s, p, pool),
        not set_apart?(ability),
        do: source
  end

  @doc """
  Mana abilities of `p` whose cost needs a choice (sacrificing or tapping a permanent), or
  that can be activated only with priority ("Activate only as an instant"),
  as `{:activate, permanent_id, index, chosen}` actions, one for each permanent that could
  pay. They're left out of `sources/2`, so planning and paying for spells don't spend
  permanents on mana unasked.
  """
  def choice_activations(%State{} = s, p) do
    for {id, i, ability} <- all_sources(s, p, pool_for_abilities(s, p)),
        not silenced?(s, p),
        set_apart?(ability),
        chosen <- choices(s, p, id, ability.cost),
        do: {:activate, id, i, chosen}
  end

  # What the costs can be paid with: in whatever order, if they're the same ("tap two untapped
  # tokens you control"), and once for those of which none is another (two fresh Rabbit tokens, two
  # cards of a name in a graveyard).
  defp choices(s, p, id, cost) do
    cost
    |> Enum.filter(&Casting.choice_cost?/1)
    |> Enum.chunk_by(& &1)
    |> Enum.reduce([[]], fn [part | _] = same, acc ->
      candidates = Casting.cost_candidates(s, p, part, id)
      for chosen <- acc, more <- some(candidates -- chosen, length(same)), do: chosen ++ more
    end)
    |> Enum.uniq_by(fn chosen -> Enum.map(chosen, &alike(s, p, &1)) end)
  end

  # Every `n` of a list, in its order.
  defp some(_list, 0), do: [[]]
  defp some([], _n), do: []
  defp some([c | rest], n), do: for(more <- some(rest, n - 1), do: [c | more]) ++ some(rest, n)

  defp alike(s, p, id) do
    case State.permanent(s, id) do
      %{token: true, counters: counters} = o when counters == %{} ->
        if id in s.attackers or Enum.any?(s.blocks, &(elem(&1, 0) == id)) or
             Enum.any?(s.effects, &(&1.object == id)) or
             Enum.any?(s.battlefield, &(&1.attached_to == id)),
           do: id,
           else: {o.card, o.damage, o.summoning_sick}

      nil ->
        Enum.find_value(State.player(s, p).graveyard, id, fn o ->
          o.id == id && o.card.name
        end)

      _ ->
        id
    end
  end

  defp all_sources(s, p, pool) do
    {by_auras, _, _, _} = attached = attached(s)

    restricted =
      by_auras ++
        restricted_by_effects(s, [:cant_activate]) ++ restricted_by_name(s, [:cant_activate])

    changed = Characteristics.abilities_changed(s)

    for object <- s.battlefield,
        object.controller == p,
        object.id not in restricted,
        {i, ability} <- abilities(s, object, attached, changed),
        payable_costs?(s, p, object, ability.cost, pool),
        not used_up?(s, object, ability),
        Condition.holds?(s, Map.get(ability, :condition), p, object),
        not exhausted?(s, object, ability),
        spendable?(s, object, ability),
        do: {object.id, i, ability}
  end

  # 106.6: "Spend this mana only to cast an Angel spell": offered only while paying for
  # something that fits (`State.spending_on`); what's left of it is good only for more of it.
  defp spendable?(%{spending_on: nil}, _object, %{spend_only: _}), do: false

  defp spendable?(s, object, ability) do
    case rider(object, ability) do
      nil -> true
      rider -> usable?(s, object.controller, {:rider, :C, rider})
    end
  end

  # What's attached to the mana the ability adds.
  defp rider(object, ability) do
    rider =
      case ability do
        %{spend_only: restrictions} ->
          only = for {kind, filters} <- restrictions, do: {kind, chosen_type(filters, object)}
          Map.put(Map.get(ability, :rider, %{}), :only, only)

        _ ->
          Map.get(ability, :rider, %{})
      end

    rider = if :snow in object.card.supertypes, do: Map.put(rider, :snow, true), else: rider
    if rider != %{}, do: rider
  end

  defp with_rider(add, nil), do: add
  defp with_rider(add, rider), do: Map.new(add, fn {key, n} -> {{:rider, key, rider}, n} end)

  defp chosen_type(action, _object) when is_atom(action), do: action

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

  defp cost_payable?(_s, _p, object, {:remove_counters, kind, n}, _pool),
    do: Map.get(object.counters, kind, 0) >= n

  defp cost_payable?(s, p, _object, {:energy, n}, _pool), do: State.player(s, p).energy >= n

  # 119.4: a player can pay life only if their life total is at least the payment. Planning
  # (no pool) doesn't count on paying the last of it.
  defp cost_payable?(s, p, _object, {:life, n}, pool),
    do:
      State.can_pay_life?(s, p, n) and
        (State.player(s, p).life > n or (pool != nil and State.player(s, p).life == n))

  defp cost_payable?(s, p, object, cost, _pool)
       when is_tuple(cost) and elem(cost, 0) in [:sacrifice_a, :tap_a, :exile_a],
       do: Casting.cost_candidates(s, p, cost, object.id) != []

  # "Reveal any number of cards with {X} in their mana cost in your hand": there's one to reveal.
  defp cost_payable?(s, p, _object, {:reveal_all, filters}, _pool),
    do: in_hand(s, p, filters) != []

  # 701.21a: "You can't sacrifice Treasure tokens."
  defp cost_payable?(s, _p, object, :sacrifice, _pool),
    do: not Characteristics.has?(s, object, :cant_be_sacrificed)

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
    s = s |> used(id, index, ability) |> exhaust(id, ability)

    s =
      if is_map_key(ability, :exhaust) and not Map.get(ability, :power_up, false),
        do: State.event(s, {:exhaust_mana, p}),
        else: s

    add = with_rider(ability.add, rider(object, ability))

    {s, []} =
      Enum.reduce(ability.cost, {s, chosen}, fn
        cost, {s, [pick | rest]}
        when is_tuple(cost) and elem(cost, 0) in [:sacrifice_a, :tap_a, :exile_a] ->
          {pay_choice(s, p, cost, pick), rest}

        cost, {s, chosen} ->
          {pay_cost(s, p, id, cost), chosen}
      end)

    s
    |> State.update_player(p, &%{&1 | mana: add(&1.mana, add)})
    |> State.update_player(
      p,
      &if(object.card.types != [] and Characteristics.creature?(s, object),
        do: %{&1 | creature_mana: add(&1.creature_mana, add)},
        else: &1
      )
    )
    |> State.update_player(
      p,
      &if(:treasure in object.card.subtypes,
        do: %{&1 | treasure_mana: add(&1.treasure_mana, add)},
        else: &1
      )
    )
    |> State.update_player(p, &known_mana(&1, object, add))
    |> State.event({:add_mana, p, object.card.name, ability.add})
    |> also(p, id, ability)
    |> delayed(p, object, ability)
  end

  # 106.3: mana from a Cave, or from a permanent that asks what its own mana was spent on.
  defp known_mana(player, object, add) do
    if :cave in object.card.subtypes or
         Enum.any?(object.card.triggers, &match?(%{when: {_, _, %{mana_from: _}}}, &1)) do
      from = {object.id, object.card.subtypes}
      more = for {colour, n} <- add, is_integer(n), _ <- 1..n//1, do: {colour, from}
      %{player | known_mana: player.known_mana ++ more}
    else
      player
    end
  end

  @doc "\"Any time you could activate a mana ability, you may pay 1 life. If you do, add {C}.\""
  def life_for_mana(%State{} = s, p) do
    s
    |> Doppelgang.Events.apply({:pay_life, p, 1})
    |> State.update_player(p, &%{&1 | mana: add(&1.mana, %{C: 1})})
    |> State.event({:add_mana, p, "life", %{C: 1}})
  end

  # 603.7c: the delayed triggered ability a mana ability makes ("when you next cast an instant
  # or sorcery spell this turn, copy that spell").
  defp delayed(s, p, object, %{delayed: trigger}) do
    {until, trigger} = Map.pop(trigger, :until)

    State.add_effect(%{s | next_id: s.next_id + 1}, nil, %{
      delayed: Map.put(trigger, :since, s.event_count),
      player: p,
      source: object.id,
      card: object.card,
      group: s.next_id,
      until: until
    })
  end

  defp delayed(s, _p, _object, _ability), do: s

  @doc """
  106.4, 500.4: mana empties from every pool as a step or phase ends, but for mana that its player
  doesn't lose this turn (`kept_mana`, as long as it's unspent) or before the end of combat
  (`combat_mana`). "If you would lose unspent mana, that mana becomes red instead" (614.1a, the
  flag `{:lost_mana_becomes, :R}`), and "you don't lose unspent red mana as steps and phases end"
  is that of red mana alone (`{:keeps_mana, :R}`).
  """
  def empty_pools(s) do
    combat? =
      s.step in [:beginning_of_combat, :declare_attackers, :declare_blockers, :combat_damage]

    Enum.reduce(s.order, s, fn p, s ->
      player = State.player(s, p)

      if player.mana == %{} and player.kept_mana == %{} and player.combat_mana == %{} do
        s
      else
        kept = left_of(player.kept_mana, player.mana)
        combat = if combat?, do: left_of(player.combat_mana, less_mana(player.mana, kept))
        mana = add(kept, combat || %{})
        lost = less_mana(player.mana, mana)
        mana = add(mana, not_lost(s, p, lost))

        State.update_player(
          s,
          p,
          &%{
            &1
            | mana: mana,
              kept_mana: kept,
              combat_mana: combat || %{},
              creature_mana: %{},
              treasure_mana: %{},
              known_mana: []
          }
        )
      end
    end)
  end

  # As much of `some` as there still is in the pool.
  defp left_of(some, pool) do
    for {key, n} <- some, k = min(n, Map.get(pool, key, 0)), k > 0, into: %{}, do: {key, k}
  end

  defp less_mana(pool, some) do
    for {key, n} <- pool, k = n - Map.get(some, key, 0), k > 0, into: %{}, do: {key, k}
  end

  defp not_lost(_s, _p, lost) when lost == %{}, do: %{}

  defp not_lost(s, p, lost) do
    cond do
      colour = Enum.find(@colours, &State.player_has?(s, p, {:lost_mana_becomes, &1})) ->
        %{colour => lost |> Map.values() |> Enum.sum()}

      true ->
        Map.filter(lost, fn {key, _} -> State.player_has?(s, p, {:keeps_mana, base(key)}) end)
    end
  end

  @doc """
  Records that an ability of permanent `id` has been activated; one that says "activate only
  once each turn" as itself, not by its place among the permanent's abilities, which changes
  as it gains and loses others.
  """
  def used(s, id, index, ability) do
    once =
      if Map.get(ability, :once_each_turn, false),
        do: [{:once, id, as_printed(ability)}],
        else: []

    %{s | activated: artifact_used(s, id) ++ once ++ [{id, index} | s.activated]}
  end

  # "Add one mana of any color" is one ability, whichever colour it's used for.
  defp as_printed(ability), do: Map.drop(ability, [:add, :chosen])

  # "The first activated ability of an artifact you activate each turn": that there was one.
  defp artifact_used(s, id) do
    with %{controller: p} = o <- State.permanent(s, id),
         true <- {:artifact, p} not in s.activated,
         true <- :artifact in Characteristics.types(s, o) do
      [{:artifact, p}]
    else
      _ -> []
    end
  end

  @doc "Whether \"activate only once each turn\" stops it: each such ability it has gives one."
  def used_up?(s, object, %{once_each_turn: true} = ability) do
    case Enum.count(s.activated, &(&1 == {:once, object.id, as_printed(ability)})) do
      0 ->
        false

      n ->
        n >=
          Enum.count(Characteristics.abilities(s, object), &(&1 == ability)) *
            times(s, object, ability)
    end
  end

  def used_up?(_s, _object, _ability), do: false

  # 702.142: "Creatures you control can boast twice during each of your turns rather than once."
  defp times(_s, _object, %{times: n}), do: n

  defp times(s, object, ability) do
    if Map.get(ability, :boast, false) and State.player_has?(s, object.controller, :boast_twice),
      do: 2,
      else: 1
  end

  @doc """
  702.177a: whether an ability that can be activated only once has been, or as many times more
  as its controller's permanents say (of a power-up ability). An effect may stop power-up
  abilities for a turn.
  """
  def exhausted?(s, o, %{exhaust: line} = ability) do
    used = Enum.count(s.exhausted, &(&1 == {o.id, line}))

    if Map.get(ability, :power_up, false),
      do:
        Enum.any?(s.effects, &(Map.get(&1, :no_power_up) == s.turn)) or
          (used > 0 and
             used >
               Enum.count(
                 Characteristics.saying(s, :power_up_again),
                 &(&1.controller == o.controller)
               )),
      else: used > 0 and not refueled?(s, o.controller)
  end

  def exhausted?(_s, _o, _ability), do: false

  # "During your turn, as long as you haven't activated an exhaust ability this turn, you may
  # activate exhaust abilities as though they haven't been activated." (`Card.exhaust_again`)
  defp refueled?(s, p) do
    s.active == p and
      Enum.any?(Characteristics.saying(s, :exhaust_again), &(&1.controller == p)) and
      not Doppelgang.Condition.holds?(
        s,
        {:happened, [{:activate, :you, %{ability: :exhaust}}], 1},
        p
      )
  end

  @doc "702.177a: records that an exhaust ability of permanent `id` has been activated."
  def exhaust(s, id, %{exhaust: line}), do: %{s | exhausted: [{id, line} | s.exhausted]}
  def exhaust(s, _id, _ability), do: s

  defp pay_cost(s, _p, id, :tap), do: State.tap(s, id)

  # 701.17a: sacrificing it moves it to its owner's graveyard.
  defp pay_cost(s, p, id, :sacrifice), do: State.sacrifice(s, p, State.permanent(s, id))

  # 406: exiling it, as a cost.
  defp pay_cost(s, _p, id, :exile_self),
    do: s |> State.leave_battlefield(State.permanent(s, id), :exile) |> elem(1)

  defp pay_cost(s, p, _id, {:forages}), do: State.event(s, {:forages, p})
  defp pay_cost(s, p, _id, {:energy, n}), do: State.pay_energy(s, p, n)
  defp pay_cost(s, p, _id, {:life, n}), do: Doppelgang.Events.apply(s, {:pay_life, p, n})

  # 106.6: a mana ability's own cost isn't a spell's.
  defp pay_cost(s, p, _id, {:mana, cost}) do
    pool = State.player(s, p).mana
    mana = spend_on_ability(s, p, pool, cost, being_paid(s))
    s = State.update_player(s, p, &%{&1 | mana: mana})

    # (700.14: mana spent on a mana ability counts towards what's expended too.)
    for {colour, n} <- pool, _ <- 1..(n - Map.get(mana, colour, 0))//1, reduce: s do
      s -> State.event(s, {:pay_for_mana, p, colour})
    end
  end

  # 701.43a: exerted, it won't untap during its controller's next untap step.
  defp pay_cost(s, _p, id, :exert), do: State.exert(s, id)

  defp pay_cost(s, p, _id, {:reveal_all, filters}),
    do:
      Enum.reduce(in_hand(s, p, filters), s, &State.event(&2, {:reveal_in_hand, p, &1.card.name}))

  defp pay_cost(s, p, _id, :discard_hand), do: State.discard_hand(s, p)

  defp pay_cost(s, _p, id, {:put_counter, kind}),
    do:
      State.update_permanent(
        s,
        id,
        &%{&1 | counters: Map.update(&1.counters, kind, 1, fn n -> n + 1 end)}
      )

  defp pay_cost(s, _p, id, {:remove_counters, kind, n}),
    do: Activation.remove_counters(s, id, kind, n)

  # 701.17a: sacrificing a permanent as a cost; tapping an untapped permanent as a cost.
  defp pay_choice(s, p, {:sacrifice_a, _}, id), do: State.sacrifice(s, p, State.permanent(s, id))
  defp pay_choice(s, _p, {:tap_a, _}, id), do: s |> State.tap(id) |> State.event({:tap, id})

  # A permanent, or a card from the graveyard or hand, exiled as a cost.
  defp pay_choice(s, p, {:exile_a, _}, id) do
    case State.permanent(s, id) do
      nil ->
        {^p, zone} = State.locate(s, id)
        s |> State.move(p, zone, id, :exile) |> elem(1)

      object ->
        s |> State.leave_battlefield(object, :exile) |> elem(1)
    end
  end

  defp also(s, p, id, ability) do
    s = if Map.get(ability, :draws), do: State.draw(s, p), else: s

    s =
      if Map.get(ability, :skip_untap, false),
        do: State.update_permanent(s, id, &%{&1 | skip_untap: true}),
        else: s

    s =
      case Map.get(ability, :reflexive) do
        nil -> s
        trigger -> State.event(s, {:reflexive, p, id, State.permanent(s, id).card.name, trigger})
      end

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

    # "Each opponent gains 1 life."
    s =
      case Map.get(ability, :opponents_gain_life) do
        nil ->
          s

        n ->
          for q <- s.order, q != p, reduce: s do
            s -> Doppelgang.Events.apply(s, {:gain_life, q, n})
          end
      end

    # 105.3: "this creature becomes that color until end of turn".
    s =
      case ability do
        %{takes_colour: true, add: add} ->
          colours = for {c, n} <- add, n > 0, c in ~w(W U B R G)a, do: c
          State.add_effect(s, id, %{colours: colours, keywords: []})

        _ ->
          s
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

    # "Remove a time counter from this land."
    s =
      with kind when kind != nil <- Map.get(ability, :take_counter),
           %{counters: %{^kind => n}} when n > 0 <- State.permanent(s, id) do
        Doppelgang.Activation.remove_counters(s, id, kind, 1)
      else
        _ -> s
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
  The next steps `p` could take towards paying `cost` (601.2g–h; `:life_for_mana` is paying 1 life for
  {C}, where something lets them): spending
  a mana from their pool, `{:pay, colour}`, or activating a mana ability,
  `{:activate, permanent_id, index}`. Only steps that leave the rest
  payable are offered: tapping a dual land for the wrong colour could
  otherwise strand a cost halfway paid (the rules would let a player try
  and then undo it all, 728; offering only what works skips that).
  `reduce` is what can pay the cost besides mana (delve), applied to what's
  left before checking it.
  """
  def payment_options(%State{} = s, p, cost, reduce \\ & &1) do
    pool = usable_pool(s, p)
    units = units(s, p)

    pay =
      for colour <- payable_colours(pool, cost),
          {pool, cost} = pay(pool, cost, colour),
          payable?(pool, units, reduce.(cost)),
          do: {:pay, colour}

    activate =
      for {source, i, ability} <- sources(s, p),
          with_rider = &with_rider(&1.add, rider(State.permanent(s, source), &1)),
          rest = units_after(s, p, units, source, i, ability),
          payable?(
            add(spend_for(s, p, pool, ability, cost), with_rider.(ability)),
            rest,
            reduce.(cost)
          ),
          do: {:activate, source, i}

    # One of the units life makes (`life_units/2`).
    life =
      if {:life, [:C]} in units and
           payable?(add(pool, %{C: 1}), List.delete(units, {:life, [:C]}), reduce.(cost)),
         do: [:life_for_mana],
         else: []

    pay ++ activate ++ life
  end

  # The units left once the ability is used: a permanent tapped or sacrificed for it, all its
  # abilities needing that, has no more; else what the state has after its cost.
  defp units_after(s, p, units, source, i, %{cost: cost} = ability) do
    if life_cost(ability) == 0 and exclusive?(ability) and
         Enum.all?(sources(s, p), fn {id, _, a} -> id != source or exclusive?(a) end) do
      Enum.reject(units, &(elem(&1, 0) == source))
    else
      s = used(s, source, i, ability)

      if(:sacrifice in cost or :exile_self in cost,
        do: State.without(s, [source]),
        else: State.update_permanent(s, source, &used(&1, cost))
      )
      |> State.update_player(p, &%{&1 | life: &1.life - life_cost(ability)})
      |> compute_units(p)
    end
  end

  defp used(object, cost) do
    Enum.reduce(cost, object, fn
      :tap, o ->
        %{o | tapped: true}

      {:remove_counters, kind, n}, o ->
        %{o | counters: Map.update!(o.counters, kind, &(&1 - n))}

      _, o ->
        o
    end)
  end

  # Using it taps or sacrifices its permanent.
  defp exclusive?(ability),
    do: :tap in ability.cost or :sacrifice in ability.cost or :exile_self in ability.cost

  defp life_cost(ability), do: Enum.sum(for {:life, n} <- ability.cost, do: n)

  defp spend_for(s, p, pool, ability, needed) do
    case for({:mana, cost} <- ability.cost, do: cost) do
      [] -> pool
      [cost] -> spend_on_ability(s, p, pool, cost, needed)
    end
  end

  defp spend_on_ability(s, p, pool, cost, needed) do
    {usable, kept} = Map.split(pool, Map.keys(pool_for_abilities(s, p)))
    Map.merge(kept, spend(usable, cost, needed))
  end

  @doc """
  Whether `p` could pay `cost` from their pool plus their untapped mana
  sources, other than `except` (a permanent, or a list of them, that taps or is sacrificed
  for the same ability, so can't also make mana for it).
  """
  def affordable?(%State{} = s, p, cost, except \\ nil) do
    pool = usable_pool(s, p)
    except = List.wrap(except)

    # Without `except`, and so without what it adds to other sources (an Aura on a land
    # sacrificed for bargain).
    units =
      if except == [],
        do: units(s, p),
        else: units(State.without(s, except), p)

    cost = for_life(s, p, cost)
    payable?(pool, units, cost) or phyrexian_with_life?(s, p, pool, units, cost)
  end

  @doc """
  "For each {B} in a cost, you may pay 2 life rather than pay that mana" (a permanent's
  `player_has: {:life_for, colour}`): `cost` for `p`, with each such symbol one that 2 life
  pays as well, as a Phyrexian one is (107.4f). A hybrid symbol of the colour too: paid with
  it, it's that mana.
  """
  def for_life(%State{} = s, p, cost) when is_list(cost) do
    cost = once_for_life(s, p, cost)

    case for %{controller: ^p, card: card} <- Characteristics.saying(s, :player_has),
             {:life_for, c} <- card.player_has,
             do: c do
      [] ->
        cost

      colours ->
        Enum.map(cost, fn
          {:hybrid, a, b} = symbol when is_atom(a) and is_atom(b) ->
            if a in colours or b in colours, do: {:phyrexian, symbol}, else: symbol

          symbol ->
            if symbol in colours, do: {:phyrexian, symbol}, else: symbol
        end)
    end
  end

  def for_life(_s, _p, cost), do: cost

  # 601.2b, 601.2f: "As an additional cost to cast green permanent spells, you may pay 2 life.
  # Those spells cost {G} less to cast if you paid life this way. This effect reduces only the
  # amount of green mana you pay" (`player_has: {:life_for_spells, colour, filters}`): one
  # symbol of the colour in the cost of such a spell (`State.spending_on`) is one that 2 life
  # pays as well, once for each permanent that says it (`Object.life_reduced` counts those paid).
  defp once_for_life(%State{spending_on: %{ability: nil} = spell} = s, p, cost) do
    colours =
      for %{controller: ^p, card: card} <- Characteristics.saying(s, :player_has),
          {:life_for_spells, c, filters} <- card.player_has,
          Target.spell?(spell, filters, p, s),
          do: c

    Enum.reduce(colours -- spell.life_reduced, cost, fn c, cost ->
      index =
        Enum.find_index(cost, &(&1 == c)) ||
          Enum.find_index(cost, fn
            {:hybrid, a, b} -> c in [a, b]
            _ -> false
          end)

      if index, do: List.update_at(cost, index, &{:phyrexian, &1}), else: cost
    end)
  end

  defp once_for_life(_s, _p, cost), do: cost

  @doc "The colour of the symbol `p` pays 2 life for by such an effect on the spell paid for, or nil."
  def once_for_life_colour(%State{} = s, p, cost, {:phyrexian, plain}) do
    marked = once_for_life(s, p, cost)

    if plain in cost and {:phyrexian, plain} in marked do
      case plain do
        {:hybrid, a, b} ->
          spell = s.spending_on

          Enum.find([a, b], fn c ->
            Enum.any?(Characteristics.saying(s, :player_has), fn o ->
              o.controller == p and
                Enum.any?(o.card.player_has, &match?({:life_for_spells, ^c, _}, &1)) and
                c not in spell.life_reduced
            end)
          end)

        c ->
          c
      end
    end
  end

  @doc """
  107.4f, 119.4: the symbols of `cost` `p` may pay 2 life for, as `{:phyrexian, symbol}`: each
  kind once, if they have the life and what's left (after `reduce`) could still be paid.
  """
  def life_steps(%State{} = s, p, cost, reduce \\ & &1) do
    cost = for_life(s, p, cost)
    paid = State.update_player(s, p, &%{&1 | life: &1.life - 2})

    for {:phyrexian, _} = symbol <- Enum.uniq(cost),
        State.can_pay_life?(s, p, 2),
        affordable?(paid, p, reduce.(List.delete(cost, symbol))),
        do: symbol
  end

  @doc """
  `cost` without the symbol `p` pays 2 life for (`life_steps/4`), and whether that was a
  Phyrexian symbol (702.150a counts those): mana that only `for_life/3` lets life pay for goes
  first, which is never worse for the player.
  """
  def less_for_life(%State{} = s, p, cost, {:phyrexian, plain} = symbol) do
    if plain in cost and symbol in for_life(s, p, cost),
      do: {List.delete(cost, plain), false},
      else: {List.delete(cost, symbol), true}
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
  bounceland's {W}{U}, is a unit for each mana, all with its id. One with a choice of
  several mana at once ("three mana of any one color") is `{permanent_id, colours,
  {:one_of, ways}}`, each way the colours of its mana.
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

  defp compute_units(s, p),
    do: s |> permanents_units(p) |> with_helping(s) |> Kernel.++(life_units(s, p))

  # What may be tapped to pay rather than for mana (`State.helping`) is a unit too, if it makes no
  # mana; if it makes one, that one may be of its colours as well.
  defp with_helping(units, %{helping: []}), do: units

  defp with_helping(units, s) do
    for {id, colours, :only} = help <- s.helping,
        match?(%{tapped: false}, State.permanent(s, id)),
        reduce: units do
      units ->
        case Enum.split_with(units, &(elem(&1, 0) == id)) do
          {[], others} ->
            [help | others]

          {[{_, made}], others} ->
            # (`:tapped` is for none of its own.)
            [{id, Enum.uniq(made ++ tl(colours))} | others]

          _ ->
            units
        end
    end
  end

  # "You may pay 1 life. If you do, add {C}" (`State.player_has?/3` `:life_for_mana`), as often as
  # leaves them alive, whatever life their permanents' mana costs.
  defp life_units(s, p) do
    if State.player_has?(s, p, :life_for_mana) do
      costs = for {_, _, ability} <- sources(s, p), do: life_cost(ability)
      List.duplicate({:life, [:C]}, max(State.player(s, p).life - 1 - Enum.sum(costs), 0))
    else
      []
    end
  end

  defp permanents_units(s, p) do
    units = tapped_units(s, p)

    # 107.4h: what a snow permanent makes pays {S} too.
    case for o <- s.battlefield, o.controller == p, :snow in o.card.supertypes, do: o.id do
      [] -> units
      snow -> Enum.map(units, &if(elem(&1, 0) in snow, do: snow_unit(&1), else: &1))
    end
  end

  defp snow_unit({id, colours}), do: {id, colours ++ [:S]}

  defp snow_unit({id, colours, {:one_of, ways}}),
    do: {id, colours ++ [:S], {:one_of, for(way <- ways, do: for(cs <- way, do: cs ++ [:S]))}}

  defp snow_unit({_id, [], _} = filter), do: filter
  defp snow_unit({id, colours, more}), do: {id, colours ++ [:S], more}
  defp snow_unit(unit), do: unit

  defp tapped_units(s, p) do
    s
    |> sources(p, nil)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 2))
    |> within_life(State.player(s, p).life - 1)
    |> Enum.flat_map(fn {id, abilities} ->
      case Enum.split_with(abilities, &exclusive?/1) do
        {tapping, []} ->
          source_units(id, tapping)

        # "Remove a charge counter from ~: Add one mana of any color": as often as the cost
        # can be paid, whether or not it's tapped for another.
        {tapping, free} ->
          object = State.permanent(s, id)

          source_units(id, tapping) ++
            for {_cost, alternatives} <- Enum.group_by(free, & &1.cost),
                _ <- 1..uses(object, hd(alternatives)),
                unit <- source_units(id, alternatives),
                do: unit
      end
    end)
  end

  # How many times a cost without {T} or a sacrifice can be paid (a cautious 1 for one that
  # isn't counters).
  defp uses(object, ability) do
    case for {:remove_counters, kind, n} <- ability.cost, do: div(object.counters[kind], n) do
      [] -> 1
      times -> if Map.get(ability, :once_each_turn, false), do: 1, else: Enum.min(times)
    end
  end

  # What one use of a permanent makes: one of these abilities.
  defp source_units(id, abilities) do
    {filters, plain} =
      Enum.split_with(abilities, fn a -> Enum.any?(a.cost, &match?({:mana, _}, &1)) end)

    # "{X}, {T}: Add X mana": here only as its first, for {1}.
    filters = Enum.filter(filters, &(&1.cost == hd(filters).cost))

    # Mana with a restriction can't pay for a filter (`payable?/3`).
    mark =
      &if(Enum.any?(plain, fn a -> restricted?(a) end), do: Tuple.append(&1, :only), else: &1)

    # A unit that can't pay generic mana has `:coloured` among its colours (`payable_plain?/3`).
    coloured? = Enum.any?(plain, &match?(%{rider: %{no_generic: true}}, &1))
    plain = plain_units(id, plain)

    plain =
      if coloured?,
        do: for({id, colours} <- plain, do: {id, colours ++ [:coloured]}),
        else: plain

    # A filter ({1}, {T}: Add one mana of any color) makes mana of its colours from
    # mana paid into it: `payable?/3` tries it both ways. Only with one plain unit or
    # none for the same {T}.
    case {filters, plain} do
      {[], plain} ->
        Enum.map(plain, mark)

      {[%{cost: cost} | _], []} ->
        [{id, [], {:filter, mana_of(cost), made(filters)}}]

      {[%{cost: cost} | _], [{^id, colours}]} ->
        [{id, colours, {:filter, mana_of(cost), made(filters)}}]

      {_, plain} ->
        Enum.map(plain, mark)
    end
  end

  defp restricted?(%{spend_only: _}), do: true
  defp restricted?(%{rider: %{not_on: _}}), do: true
  defp restricted?(%{rider: %{no_generic: true}}), do: true
  defp restricted?(_ability), do: false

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

  # The ways a filter's mana may come out: the colours each may be.
  defp made(abilities) do
    {choices, plain} =
      Enum.split_with(plain_units(nil, abilities), &match?({_, _, {:one_of, _}}, &1))

    plain = Enum.map(plain, &elem(&1, 1))

    case choices do
      [] -> [plain]
      [{_, _, {:one_of, ways}}] -> Enum.map(ways, &(&1 ++ plain))
    end
  end

  defp plain_units(_id, []), do: []

  defp plain_units(id, [%{add: add}]),
    do: for({colour, n} <- add, _ <- 1..n, do: {id, colours_of(colour)})

  # A choice of abilities (a dual land): what they all add, then one unit of any of the
  # colours of the rest; where the rest is more than one mana ("add three mana of any one
  # color"), one of the ways (`{:one_of, ways}`).
  defp plain_units(id, abilities) do
    adds = Enum.map(abilities, & &1.add)

    common =
      Enum.reduce(adds, fn add, acc ->
        for {c, n} <- acc, m = min(n, Map.get(add, c, 0)), m > 0, into: %{}, do: {c, m}
      end)

    rest =
      for add <- adds do
        for {c, n} <- add, _ <- 1..(n - Map.get(common, c, 0))//1, do: colours_of(c)
      end

    common_units = plain_units(id, [%{add: common}])

    cond do
      Enum.all?(rest, &(&1 == [])) ->
        common_units

      Enum.all?(rest, &match?([_], &1)) ->
        common_units ++ [{id, rest |> Enum.concat() |> Enum.concat() |> Enum.uniq()}]

      true ->
        colours = rest |> Enum.concat() |> Enum.concat() |> Enum.uniq()
        common_units ++ [{id, colours, {:one_of, Enum.uniq(rest)}}]
    end
  end

  @doc "How many mana these `units/2` make at most."
  def most(units) do
    Enum.sum(
      for unit <- units do
        case unit do
          {_, _, {:one_of, ways}} -> ways |> Enum.map(&length/1) |> Enum.max()
          {_, _, {:one_of, ways}, :only} -> ways |> Enum.map(&length/1) |> Enum.max()
          {_, plain, {:filter, extra, out}} -> max(min(length(plain), 1), gained(extra, out))
          _ -> 1
        end
      end
    )
  end

  # What a filter makes more than it costs ("{G}, {T}: Add three mana of any one color").
  defp gained(extra, out) do
    cost = Enum.sum(for symbol <- extra, do: if(is_integer(symbol), do: symbol, else: 1))
    (out |> Enum.map(&length/1) |> Enum.max()) - cost
  end

  @doc """
  Whether `cost` can be paid from `pool` plus `units` (see `units/2`).
  Each coloured symbol needs its own mana of that colour; generic symbols
  take whatever is left.
  """
  def payable?(pool, units, cost) do
    # Mostly there's none in the pool, and each source makes one mana, of these colours or those.
    if pool == %{} and Enum.all?(units, &match?({_, _}, &1)),
      do: payable_hybrid?(pool, units, cost),
      else: payable_choice?(pool, units, cost)
  end

  defp payable_choice?(pool, units, cost) do
    case Enum.split_with(units, &one_of?/1) do
      {[], units} ->
        payable_units?(pool, units, cost)

      {[choice | others], units} ->
        choice
        |> ways(units, cost)
        |> Enum.any?(&payable?(pool, &1 ++ others ++ units, cost))
    end
  end

  defp one_of?({_, _, {:one_of, _}}), do: true
  defp one_of?({_, _, {:one_of, _}, :only}), do: true
  defp one_of?(_unit), do: false

  # The ways a source's mana may come out, as units; one of those alike for this cost.
  defp ways(choice, units, cost) do
    needed =
      Enum.flat_map(
        cost ++ for({_, _, {:filter, extra, _}} <- units, symbol <- extra, do: symbol),
        &if(is_tuple(&1), do: Tuple.to_list(&1), else: [&1])
      )

    {_, _, {:one_of, ways}} =
      plain = if tuple_size(choice) == 4, do: Tuple.delete_at(choice, 3), else: choice

    ways
    |> Enum.uniq_by(fn way -> Enum.map(way, &Enum.filter(&1, fn c -> c in needed end)) end)
    |> Enum.map(fn way ->
      for colours <- way,
          do:
            if(plain == choice,
              do: {elem(choice, 0), colours},
              else: {elem(choice, 0), colours, :only}
            )
    end)
  end

  defp payable_units?(pool, units, cost) do
    # Mana that may be of several colours is a unit of its own.
    {either, pool} =
      Enum.reduce(pool, {[], %{}}, fn {key, n}, {either, pool} ->
        case {key, colours_of(key)} do
          {{:rider, _, rider}, colours}
          when is_map_key(rider, :only) or is_map_key(rider, :not_on) ->
            {List.duplicate({:pool, colours, :only}, n) ++ either, pool}

          {{:rider, _, %{no_generic: true}}, colours} ->
            {List.duplicate({:pool, colours ++ [:coloured]}, n) ++ either, pool}

          {_, [colour]} ->
            {either, Map.update(pool, colour, n, &(&1 + n))}

          {_, colours} ->
            {List.duplicate({:pool, colours}, n) ++ either, pool}
        end
      end)

    {filters, units} = Enum.split_with(either ++ units, &match?({_, _, {:filter, _, _}}, &1))

    if filters == [] do
      payable_hybrid?(pool, Enum.map(units, &{elem(&1, 0), elem(&1, 1)}), cost)
    else
      # Mana that can't pay for the filters pays what it can of the rest first.
      {only, units} = Enum.split_with(units, &(tuple_size(&1) == 3))
      only = Enum.sort_by(only, fn {_, colours, _} -> length(colours) end)
      cost = Enum.reduce(only, cost, fn {_, colours, _}, cost -> pay_what(cost, colours) end)
      payable_filtered?(pool, units, cost, filters, [])
    end
  end

  defp pay_what(cost, colours) do
    cond do
      symbol = Enum.find(cost, &(&1 in colours)) -> List.delete(cost, symbol)
      :coloured not in colours and Enum.any?(cost, &is_integer/1) -> reduce_generic(cost, 1)
      true -> cost
    end
  end

  # Each filter is either its plain unit or makes its mana, its own cost added to what's to be
  # paid: `used`, `{cost, mana made}` of those that do.
  defp payable_filtered?(pool, units, cost, [], used) do
    {extras, made} = Enum.unzip(used)

    payable_hybrid?(pool, Enum.concat(made) ++ units, cost ++ Enum.concat(extras)) and
      in_some_order?(from_pool(pool) ++ units, used, cost)
  end

  defp payable_filtered?(pool, units, cost, [{id, plain, {:filter, extra, out}} | rest], used) do
    plain = if plain == [], do: [], else: [{id, plain}]

    payable_filtered?(pool, plain ++ units, cost, rest, used) or
      Enum.any?(out, fn way ->
        made = Enum.map(way, &{id, &1})
        payable_filtered?(pool, units, cost, rest, [{extra, made} | used])
      end)
  end

  # What a filter makes can't pay for itself: one after the other, each is paid for with mana
  # there is without it, which is gone then, and what's left at the end pays the cost. So
  # {2}, {T}: "add three mana of one color" with two other lands doesn't pay {R}{W}{B}.
  defp in_some_order?(units, [], cost), do: payable_hybrid?(%{}, units, cost)

  defp in_some_order?(units, used, cost) do
    Enum.any?(used, fn {extra, made} = filter ->
      units
      |> left_after(symbols(extra))
      |> Enum.any?(&in_some_order?(made ++ &1, List.delete(used, filter), cost))
    end)
  end

  defp from_pool(pool), do: for({colour, n} <- pool, _ <- 1..n//1, do: {:pool, [colour]})

  # The coloured symbols first, which fewer units can pay.
  defp symbols(cost) do
    {generic, coloured} = Enum.split_with(cost, &is_integer/1)
    coloured ++ List.duplicate(1, Enum.sum(generic))
  end

  # What may be left of `units` once `symbols` are paid, one of those alike.
  defp left_after(units, symbols) do
    Enum.reduce(symbols, [units], fn symbol, lefts ->
      for(
        left <- lefts,
        {_, colours} = unit <- Enum.uniq_by(left, &Enum.sort(elem(&1, 1))),
        if(is_integer(symbol),
          do: :coloured not in colours,
          else: Enum.any?(colours, &pays?(&1, symbol))
        ),
        do: List.delete(left, unit)
      )
      |> Enum.uniq_by(fn left -> left |> Enum.map(&Enum.sort(elem(&1, 1))) |> Enum.sort() end)
    end)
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

    # What can't pay generic mana pays what it can of the rest first.
    {only_coloured, flexible} = Enum.split_with(flexible, fn {_, cs} -> :coloured in cs end)

    coloured =
      Enum.reduce(only_coloured, coloured, fn {_, cs}, left ->
        List.delete(left, Enum.find(left, &(&1 in cs)))
      end)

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

  # Each colour still missing from a different source that can make it: possible exactly when,
  # for every set of these colours, at least as many sources make one of them as there are symbols
  # of them (Hall's theorem). Trying out which source pays what takes forever with a dozen
  # sources of any colour and a cost they just can't pay.
  defp assign([], _units), do: true

  defp assign(missing, units) do
    missing
    |> Enum.frequencies()
    |> Enum.reduce([{[], 0}], fn {c, n}, sets ->
      sets ++ for {colours, needed} <- sets, do: {[c | colours], needed + n}
    end)
    |> Enum.all?(fn {colours, needed} ->
      needed == 0 or Enum.count(units, fn unit -> Enum.any?(colours, &(&1 in unit)) end) >= needed
    end)
  end

  # The mana cost being paid (casting a spell, activating an ability or a special action), if any.
  defp being_paid(%State{pending: {:casting, _, _, [], cost}}), do: cost
  defp being_paid(%State{pending: {:foretelling, _, _, cost, _}}), do: cost
  defp being_paid(%State{pending: {:resolving, _, {:pay_or, _, _, cost, _, _}, _}}), do: cost
  defp being_paid(_s), do: []
end
