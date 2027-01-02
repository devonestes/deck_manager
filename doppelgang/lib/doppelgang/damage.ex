defmodule Doppelgang.Damage do
  @moduledoc """
  Dealing damage (120), from combat or from a spell or ability.

    * 120.3a: damage dealt to a player makes them lose that much life.
    * 120.3c: damage dealt to a planeswalker removes that many loyalty
      counters from it.
    * 120.3h: damage dealt to a battle removes that many defense counters
      from it.
    * 120.3e: damage dealt to a creature is marked on it; state-based
      actions destroy it once the damage reaches its toughness (704.5g).
    * 702.2b: damage from a source with deathtouch to a creature marks it,
      and state-based actions destroy it however much damage it was (704.5h).
    * 702.15b: damage dealt by a source with lifelink also makes the
      source's controller gain that much life.
    * 615: prevented damage isn't dealt at all; protection (702.16e)
      prevents damage from sources with its quality.
    * 614.1b: damage redirected to a permanent with `:takes_your_damage`
      ("all damage that would be dealt to you and other permanents you
      control is dealt to this creature instead") is dealt to it.

  `source` is the object dealing the damage: a permanent in combat, or the
  spell on the stack. The event is `{kind, source_name, target, amount}`,
  where `kind` is `:combat_damage` or `:damage`.
  """

  alias Doppelgang.{Characteristics, State, Target}

  @doc "One source deals `amount` damage to one target (see `deal_all/3`)."
  def deal(s, source, target, amount, kind), do: deal_all(s, [{source, target, amount}], kind)

  @doc """
  Damage dealt all at once (120.3; 510.2 in combat; "to each creature and
  each player", a fight, damage divided among targets): `dealt` is a list of
  `{source, target, amount}`. Each is marked or lost as life; then each
  source's lifelink and "whenever this deals damage" see the total it
  dealt, once, as one event.

  Phantom Nomad: "If damage would be dealt to this creature, prevent that
  damage. Remove a +1/+1 counter from it." However many sources it comes
  from at once, that's one counter (only for damage nothing else prevents:
  616.1, its controller applies the other prevention first, so as not to
  lose the counter).
  """
  def deal_all(s, dealt, kind) do
    {s, done, phantoms} =
      dealt
      |> Enum.filter(fn {_source, _target, amount} -> amount > 0 end)
      |> Enum.map(fn {source, target, amount} -> {source, redirected(s, target), amount} end)
      |> shielded(s, kind)
      |> then(fn {deals, s} ->
        Enum.reduce(deals, {s, [], []}, fn {source, target, amount}, {s, done, phantoms} ->
          source = dealer(s, source)

          permanent =
            case target do
              {:permanent, id} -> State.permanent(s, id)
              _ -> nil
            end

          cond do
            guard = preventable?(s, source, kind) && guard(s, source, target, permanent) ->
              s = State.event(s, {:prevented, source.card.name, target, amount})
              {guarded(s, guard, source, amount), done, phantoms}

            prevented?(s, source, target, permanent, kind) ->
              {State.event(s, {:prevented, source.card.name, target, amount}), done, phantoms}

            permanent != nil and Characteristics.has?(s, permanent, :phantom) and
                preventable?(s, source, kind) ->
              s = State.event(s, {:prevented, source.card.name, target, amount})
              {s, done, [permanent.id | phantoms]}

            # "Prevent that damage and put [so many counters] on ~" (`Card.damage_to_counters`).
            (keeper = counters_instead_of(s, target, permanent)) != nil and
                preventable?(s, source, kind) ->
              %{n: n, kind: counter} = keeper.card.damage_to_counters
              s = State.event(s, {:prevented, source.card.name, target, amount})
              n = if n == :damage, do: amount, else: n
              {State.add_counters(s, keeper.id, counter, n, keeper.controller), done, phantoms}

            # 122.1c: a shield counter: "if damage would be dealt to this permanent, prevent that
            # damage and remove a shield counter from this permanent".
            permanent != nil and Map.get(permanent.counters, :shield, 0) > 0 and
                preventable?(s, source, kind) ->
              s = State.event(s, {:prevented, source.card.name, target, amount})
              {s, done, [{:shield, permanent.id} | phantoms]}

            # "Prevent that damage and each opponent mills that many cards": unless it can't
            # be prevented (615.12).
            mills_instead?(s, source, target) and preventable?(s, source, kind) ->
              {:player, p} = target

              s =
                s
                |> State.event({:prevented, source.card.name, target, amount})
                |> State.mill(p, amount)

              {s, done, phantoms}

            # 614.1a: "put that many -1/-1 counters on that creature instead": no damage is dealt.
            counters = permanent && counters_instead(s, source, permanent, kind) ->
              {State.add_counters(s, permanent.id, counters, amount, source.controller), done,
               phantoms}

            true ->
              # 614.1a: damage not prevented may be changed ("deals double that damage").
              amount = replaced(s, source, target, amount, kind)
              excess = excess(s, source, permanent, amount)

              s =
                s
                |> mark(source, target, amount, kind)
                |> State.event(damage_event(s, source, target, amount, kind))
                |> excess_event(source, target, excess)
                |> lone_target(source, target, amount)
                |> to_player(source, target, amount, kind)

              # "If damage would be dealt to this creature, prevent that damage": it can't be,
              # but the counter goes all the same (615.12).
              phantom? = permanent != nil and Characteristics.has?(s, permanent, :phantom)

              {s, [{source, amount} | done],
               if(phantom?, do: [permanent.id | phantoms], else: phantoms)}
          end
        end)
      end)

    s = phantoms |> Enum.uniq() |> Enum.reduce(s, &counter_off(&2, &1))
    {back, s} = Map.get_and_update!(s, :dealt_back, &{&1, []})
    s = if back == [], do: s, else: deal_all(s, back, :damage)

    done
    |> Enum.reverse()
    |> Enum.group_by(fn {source, _} -> source_id(source) end)
    |> Enum.sort_by(fn {_, [{source, _} | _]} -> source_id(source) end)
    |> Enum.reduce(s, fn {id, [{source, _} | _] = each}, s ->
      total = each |> Enum.map(&elem(&1, 1)) |> Enum.sum()

      s
      |> dealt_in_combat(id, kind)
      |> lifelink(source, total)
      # "Whenever enchanted creature deals damage" sees `{:deals_damage, ...}`.
      |> State.event({:deals_damage, id, total, kind})
      |> State.event({:source_dealt, source.controller, id})
    end)
  end

  # 615.1, 614.9: what the shields there are (`{:shield, _}` in `Doppelgang.Resolution`, `%{shield: _}` in a
  # card's `prevents`) leave of what's dealt at once: each stops some or all of it once, or has it dealt to
  # something else, whose own shields count then. ("The next time" it would deal damage is all of what it
  # deals at once, to however many.)
  defp shielded(deals, s, kind) do
    if Enum.any?(s.effects, &is_map_key(&1, :damage_shield)) or
         Characteristics.saying(s, :prevents) != [] do
      {deals, {s, _}} =
        Enum.flat_map_reduce(deals, {s, []}, fn {source, _, _} = deal, {before, over} ->
          id = source_id(dealer(before, source))
          again = for {^id, effect} <- over, do: effect
          {left, s} = shield_deal(before, deal, kind, {[], again})

          ended =
            for %{damage_shield: %{once: true}} = e <- before.effects,
                e not in s.effects,
                do: {id, e}

          {left, {s, ended ++ over}}
        end)

      {deals, s}
    else
      {deals, s}
    end
  end

  defp shield_deal(s, {_source, _target, amount}, _kind, _used) when amount <= 0, do: {[], s}

  defp shield_deal(s, {source, target, amount} = deal, kind, {used, again}) do
    from = dealer(s, source)

    permanent =
      case target do
        {:permanent, id} -> State.permanent(s, id)
        _ -> nil
      end

    # (What's prevented anyway uses none up.)
    found =
      if not prevented?(s, from, target, permanent, kind) do
        preventable? = preventable?(s, from, kind)

        Enum.find(shields(s, again), fn {key, shield, p, by} ->
          key not in used and
            (shield.instead != nil or is_map_key(shield, :change) or preventable?) and
            shield.damage in [:any, if(kind == :combat_damage, do: :combat, else: :noncombat)] and
            shielding?(s, shield, from, target, permanent, p, by)
        end)
      end

    case found do
      nil ->
        {[deal], s}

      {key, %{change: change} = shield, _p, _by} ->
        changed =
          case change do
            {:times, n} -> amount * n
            {:plus, n} -> max(amount + n, 0)
            :half -> div(amount, 2)
          end

        s = if shield.once, do: shield_used(s, key, shield, changed), else: s
        shield_deal(s, {source, target, changed}, kind, {[key | used], again})

      {key, shield, p, by} ->
        stopped =
          case shield.amount do
            :all -> amount
            :half_up -> div(amount + 1, 2)
            :half_down -> div(amount, 2)
            {:all_but, n} -> max(amount - n, 0)
            n -> min(n, amount)
          end

        used = {[key | used], again}
        s = shield_used(s, key, shield, stopped)

        {moved, s} =
          cond do
            stopped == 0 ->
              {[], s}

            shield.instead == nil ->
              s = State.event(s, {:prevented, from.card.name, target, stopped})

              {[],
               Enum.reduce(shield.then, s, &prevented_then(&2, &1, from, target, stopped, p, by))}

            true ->
              case shield_instead(s, shield.instead, from, permanent) do
                nil -> {[{source, target, stopped}], s}
                to -> shield_deal(s, {source, to, stopped}, kind, used)
              end
          end

        {left, s} = shield_deal(s, {source, target, amount - stopped}, kind, used)
        {moved ++ left, s}
    end
  end

  # Those that stop everything come first, so that the others aren't used up for nothing, and those that
  # have more dealt last, when there's least left of it (616.1).
  defp shields(s, again) do
    turn =
      for %{damage_shield: shield} = e <- again ++ s.effects, do: {e, shield, e.player, e.by}

    lasting =
      for o <- Characteristics.saying(s, :prevents),
          {%{shield: shield}, i} <- Enum.with_index(o.card.prevents),
          Doppelgang.Condition.holds?(s, Map.get(shield, :while), o.controller, o),
          do: {{o.id, i}, shield_of(s, shield, o), o.controller, o}

    Enum.sort_by(turn ++ lasting, fn {_, shield, _, _} ->
      {more(shield), shield.amount != :all, shield.once, shield.instead != nil}
    end)
  end

  defp more(%{change: {:plus, n}}) when n > 0, do: 2
  defp more(%{change: {:times, _}}), do: 1
  defp more(_shield), do: 0

  defp shield_amount(s, {:all_but, n}, o), do: {:all_but, shield_amount(s, n, o)}

  defp shield_amount(s, {:amount, amount}, o),
    do: Doppelgang.Resolution.amount_for(s, o.controller, o, amount)

  defp shield_amount(_s, n, _o), do: n

  defp shield_of(s, shield, o) do
    %{
      shield
      | to: shield_side(shield.to, o),
        by: shield_side(shield.by, o),
        instead: shield_side(shield.instead, o),
        amount: shield_amount(s, shield.amount, o)
    }
  end

  defp shield_side({both, side}, o), do: {both, shield_side(side, o)}

  defp shield_side(sides, o) when is_list(sides) do
    Enum.flat_map(sides, fn
      :you ->
        [{:player, o.controller}]

      :source ->
        [{:permanent, o.id}]

      :attached ->
        [{:permanent, o.attached_to}]

      chosen when chosen in [:chosen_colour, :chosen_type] ->
        chosen(chosen, o)

      {:source, %{of: kinds} = from} ->
        [{:source, %{from | of: Enum.map(kinds, &kinds_of(&1, o))}}]

      other ->
        [other]
    end)
  end

  defp shield_side(side, _o), do: side

  @doc "The colour or creature type chosen for an object as what a shield says, or nothing."
  def chosen(:chosen_colour, %{colour: colour}) when colour != nil,
    do: [{:quality, {:colour, colour}}]

  def chosen(:chosen_type, %{chosen_type: type}) when is_atom(type) and type != nil,
    do: [{:all, {:creature, [subtype: type]}}]

  def chosen(_what, _object), do: []

  defp kinds_of(kinds, o) do
    Enum.flat_map(kinds, fn
      :chosen_colour -> for {:quality, quality} <- chosen(:chosen_colour, o), do: quality
      kind -> [kind]
    end)
  end

  # 615.7: "the next 3 damage" is less by what it stopped, "the next time" is over.
  defp shield_used(s, %{damage_shield: _} = effect, shield, stopped) do
    left = if is_integer(shield.amount), do: shield.amount - stopped, else: shield.amount
    at = Enum.find_index(s.effects, &(&1 == effect))

    effects =
      cond do
        # (Over already, by what the same source deals at the same time.)
        at == nil -> s.effects
        shield.once or left == 0 -> List.delete_at(s.effects, at)
        true -> List.replace_at(s.effects, at, put_in(effect.damage_shield.amount, left))
      end

    %{s | effects: effects}
  end

  defp shield_used(s, _key, _shield, _stopped), do: s

  # "To and dealt by that creature" is either.
  defp shielding?(s, %{to: {:or_by, sides}}, from, target, permanent, p, by),
    do: dealt_to?(s, target, permanent, sides, p, by) or deals?(s, from, sides, p, by)

  defp shielding?(s, shield, from, target, permanent, p, by),
    do: dealt_to?(s, target, permanent, shield.to, p, by) and deals?(s, from, shield.by, p, by)

  defp dealt_to?(_s, _target, _permanent, nil, _p, _by), do: true

  defp dealt_to?(s, target, permanent, sides, p, by) do
    Enum.any?(sides, fn
      :players -> elem(target, 0) == :player
      :opponents -> elem(target, 0) == :player and target != {:player, p}
      {:all, what} -> permanent != nil and Target.matches?(s, permanent, what, p, shield_id(by))
      side -> side == target
    end)
  end

  @doc "Whether a source is one of those a shield says (`nil`: any); `p` is the shield's controller."
  def deals?(_s, _source, nil, _p, _by), do: true

  def deals?(s, source, sides, p, by) do
    Enum.any?(sides, fn
      {:quality, quality} ->
        Characteristics.has_quality?(s, source, quality)

      :theirs ->
        source.controller != p

      # (Each list one of which it has to be.)
      {:source, %{other: other?, of: kinds, spell: spell?, whose: whose}} ->
        (whose == nil or whose == :yours == (source.controller == p)) and
          not (other? and source_id(source) == shield_id(by)) and
          (not spell? or
             (source.ability == nil and Enum.any?(s.stack, &(&1.id == source.id)))) and
          Enum.all?(kinds, fn kinds ->
            Enum.any?(kinds, &Characteristics.has_quality?(s, source, &1))
          end)

      {:all, what} ->
        source.ability == nil and
          (State.permanent(s, source.id) != nil or is_map_key(s.last_known, source.id)) and
          Target.matches?(s, source, what, p, shield_id(by))

      {kind, id} when kind in [:permanent, :spell] ->
        source_id(source) == id

      _ ->
        false
    end)
  end

  defp shield_id(nil), do: nil
  defp shield_id(by), do: source_id(by)

  # Where it's dealt instead, if that's still there (614.9: if not, nothing changes).
  defp shield_instead(s, instead, from, permanent \\ nil)

  defp shield_instead(_s, :target_controller, _from, permanent),
    do: permanent && {:player, permanent.controller}

  defp shield_instead(s, instead, from, _permanent) do
    case shield_whom(s, instead, from) do
      {:permanent, id} = to -> if State.permanent(s, id), do: to
      to -> to
    end
  end

  defp shield_whom(_s, :source_controller, from), do: {:player, from.controller}
  defp shield_whom(_s, :source, from), do: {:permanent, source_id(from)}
  defp shield_whom(_s, [to | _], _from), do: to

  # (`{:amount, :x}` in it is what was prevented.)
  defp prevented_then(s, {:do, effects}, _from, _target, n, _p, by),
    do: Doppelgang.Resolution.instead(s, {put_amount(effects, n), by})

  defp prevented_then(s, {:from, quality, then}, from, target, n, p, by) do
    if Characteristics.has_quality?(s, from, quality),
      do: prevented_then(s, then, from, target, n, p, by),
      else: s
  end

  defp prevented_then(s, :gain_life, _from, _target, n, p, _by),
    do: Doppelgang.Events.apply(s, {:gain_life, p, n})

  defp prevented_then(s, {:deal, to}, from, _target, n, _p, by) do
    case shield_instead(s, to, from) do
      nil -> s
      to -> %{s | dealt_back: s.dealt_back ++ [{by, to, n}]}
    end
  end

  defp prevented_then(s, {:counters_off, kind, on}, _from, target, n, _p, by) do
    with {:permanent, id} <- shield_on(on, target, by), %{} = o <- State.permanent(s, id) do
      n = min(n, Map.get(o.counters, kind, 0))
      if n > 0, do: Doppelgang.Activation.remove_counters(s, id, kind, n), else: s
    else
      _ -> s
    end
  end

  defp prevented_then(s, {:counters, kind, on}, _from, target, n, p, by) do
    case shield_on(on, target, by) do
      {:permanent, id} ->
        if State.permanent(s, id), do: State.add_counters(s, id, kind, n, p), else: s

      _ ->
        s
    end
  end

  defp put_amount({:amount, :x}, n), do: n
  defp put_amount(terms, n) when is_list(terms), do: Enum.map(terms, &put_amount(&1, n))

  defp put_amount(term, n) when is_tuple(term),
    do: term |> Tuple.to_list() |> put_amount(n) |> List.to_tuple()

  defp put_amount(term, _n), do: term

  defp shield_on(:damaged, target, _by), do: target
  defp shield_on([:source], _target, by), do: {:permanent, source_id(by)}
  defp shield_on([on], _target, _by), do: on

  # 615.7: what's in the way of damage to a player from the source they chose, or from any source an
  # opponent controls (to their planeswalkers too): the effect (`Resolution`, `guard_from`), or nil.
  defp guard(s, source, target, permanent) do
    Enum.find(s.effects, fn
      %{guard_from: :opponents, player: p} ->
        source.controller != p and
          (target == {:player, p} or
             (permanent != nil and permanent.controller == p and
                :planeswalker in Characteristics.types(s, permanent)))

      # "Prevent all damage that would be dealt to you and creatures you control this turn by creatures."
      %{guard_from: :creatures, player: p} ->
        source.ability == nil and Characteristics.creature?(s, source) and
          (target == {:player, p} or
             (permanent != nil and permanent.controller == p and
                Characteristics.creature?(s, permanent)))

      %{guard_from: id, player: p} ->
        target == {:player, p} and source_id(source) == id

      _ ->
        false
    end)
  end

  # What it does with the damage prevented: deals it back as soon as what's dealt at once is
  # (`State.dealt_back`), or as a reflexive ability does (603.12).
  defp guarded(s, %{guard_from: :opponents, by: by}, source, amount) do
    creature = State.permanent(s, source.id)

    to =
      if source.ability == nil and creature != nil and Characteristics.creature?(s, creature),
        do: {:permanent, source.id},
        else: {:player, source.controller}

    %{s | dealt_back: s.dealt_back ++ [{by, to, amount}]}
  end

  defp guarded(s, %{guard_from: :creatures}, _source, _amount), do: s

  defp guarded(s, %{by: by, then: then} = guard, source, amount) do
    s = %{s | effects: List.delete(s.effects, guard)}

    case then do
      {:at_once, _} ->
        %{s | dealt_back: s.dealt_back ++ [{by, {:player, source.controller}, amount}]}

      {:reflexive, _} ->
        effects = [{:damage, amount, {:player, source.controller}}, {:draw, amount, :you}]
        trigger = %{targets: [], effects: effects}
        State.event(s, {:reflexive, by.controller, by.id, by.card.name, trigger})
    end
  end

  # Whether it has dealt damage, and combat damage, since it entered.
  defp dealt_in_combat(s, id, kind) do
    combat? = kind == :combat_damage

    case State.permanent(s, id) do
      %{dealt_damage: true, dealt_combat_damage: before} when before or not combat? ->
        s

      nil ->
        s

      _ ->
        State.update_permanent(
          s,
          id,
          &%{&1 | dealt_damage: true, dealt_combat_damage: &1.dealt_combat_damage or combat?}
        )
    end
  end

  # The kind of counters a permanent of the source's controller has them put instead.
  defp counters_instead(s, source, permanent, kind) do
    Enum.find_value(Characteristics.saying(s, :replacements), fn o ->
      o.controller == source.controller &&
        Enum.find_value(o.card.replacements, fn
          %{event: :damage, counters: counters, damage: damage, affects: requirement} ->
            (damage == :any or kind != :combat_damage) &&
              Target.matches?(s, permanent, requirement, o.controller, o.id) && counters

          _ ->
            nil
        end)
    end)
  end

  # The controller of what damage is dealt to is who replacement effects on it ask about.
  defp replaced(s, source, target, amount, kind) do
    to =
      case target do
        {:player, p} -> p
        {:permanent, id} -> State.permanent(s, id) && State.permanent(s, id).controller
        _ -> nil
      end

    Doppelgang.Events.replace(s, :damage, to, amount,
      by: source.controller,
      source: source,
      kind: if(kind == :combat_damage, do: :combat, else: :noncombat),
      to: elem(target, 0)
    )
  end

  # 614.1a, 615.1: whether a permanent of the source's controller has damage it would deal to
  # an opponent prevented, that player milling as many cards instead.
  defp mills_instead?(s, source, {:player, p}) do
    p != source.controller and
      Enum.any?(Characteristics.saying(s, :replacements), fn o ->
        o.controller == source.controller and
          Enum.any?(o.card.replacements, &match?(%{event: :damage_to_player, instead: :mill}, &1))
      end)
  end

  defp mills_instead?(_s, _source, _target), do: false

  # 614.1b: "All damage that would be dealt to you and other permanents you control is
  # dealt to this creature instead" (`:takes_your_damage`); with several, the first.
  defp redirected(s, target) do
    controller =
      case target do
        {:player, p} -> p
        {:permanent, id} -> State.permanent(s, id) && State.permanent(s, id).controller
        _ -> nil
      end

    taker =
      controller != nil &&
        Enum.find(s.battlefield, fn o ->
          o.controller == controller and target != {:permanent, o.id} and
            Characteristics.has?(s, o, :takes_your_damage)
        end)

    if taker, do: {:permanent, taker.id}, else: to_host(s, target)
  end

  # "All damage that would be dealt to you is dealt to enchanted creature instead."
  defp to_host(s, {:player, p} = target) do
    Enum.find_value(Characteristics.saying(s, :player_has), target, fn o ->
      if o.controller == p and :damage_to_host in o.card.player_has and
           State.permanent(s, o.attached_to) != nil,
         do: {:permanent, o.attached_to}
    end)
  end

  defp to_host(_s, target), do: target

  # The permanent that turns damage to `target` into counters on itself, if one does.
  defp counters_instead_of(s, target, permanent) do
    Enum.find(Characteristics.saying(s, :damage_to_counters), fn o ->
      case {o.card.damage_to_counters.to, target} do
        {:you, {:player, p}} -> o.controller == p
        {:self, _} -> permanent != nil and permanent.id == o.id
        _ -> false
      end
    end)
  end

  @doc "Removes a +1/+1 counter from a permanent, if it has one."
  def remove_p1p1(s, id) do
    State.update_permanent(s, id, fn o ->
      case o.counters do
        %{p1p1: 1} -> %{o | counters: Map.delete(o.counters, :p1p1)}
        %{p1p1: n} -> %{o | counters: %{o.counters | p1p1: n - 1}}
        _ -> o
      end
    end)
  end

  defp counter_off(s, {:shield, id}), do: Doppelgang.Activation.remove_counters(s, id, :shield, 1)
  defp counter_off(s, id), do: remove_p1p1(s, id)

  # 615: prevented damage isn't dealt. 702.16e: protection prevents damage from sources
  # with its quality. "Prevent all combat damage that would be dealt to and dealt by this
  # creature" (`:no_combat_damage`), "that would be dealt to this creature"
  # (`:no_combat_damage_to`). "Prevent all damage that sources of the color of your
  # choice would deal this turn": an effect with no object, `%{prevent: quality}`.
  # 702.16e: nor is any dealt to a player with protection from everything.
  defp prevented?(s, source, target, permanent, kind) do
    preventable?(s, source, kind) and
      (prevented_by_effect?(s, source, permanent, kind) or
         with(
           {:player, p} <- target,
           do:
             State.player_has?(s, p, :no_damage_to) or
               State.protected_player?(s, p, source && Map.get(source, :controller)),
           else: (_ -> false)
         ))
  end

  # (`:no_damage_to`, `Doppelgang.State.player_has?/3`.)
  # 615.12: unless damage can't be prevented this turn, or it's combat damage of a creature
  # whose controller's can't be.
  defp preventable?(s, source, kind) do
    not Enum.any?(
      s.effects,
      &(&1.object == nil and
          (Map.get(&1, :unpreventable, false) or
             (is_map_key(&1, :unpreventable_by) and &1.unpreventable_by == source_id(source))))
    ) and
      not (Characteristics.saying(s, :player_has) != [] and
             State.player_has?(s, source.controller, :damage_unpreventable)) and
      not (kind == :combat_damage and
             (State.player_has?(s, source.controller, :combat_damage_unpreventable) or
                Enum.any?(s.order, &State.player_has?(s, &1, :combat_unpreventable))))
  end

  defp prevented_by_effect?(s, source, permanent, kind) do
    (permanent != nil and Characteristics.protected_from?(s, permanent, source)) or
      (source != nil and Characteristics.has?(s, source, :deals_no_damage)) or
      (kind == :combat_damage and combat_prevented?(s, source)) or
      (kind == :combat_damage and
         (Characteristics.has?(s, source, :no_combat_damage) or
            (permanent != nil and
               (Characteristics.has?(s, permanent, :no_combat_damage) or
                  Characteristics.has?(s, permanent, :no_combat_damage_to))))) or
      (permanent != nil and Characteristics.has?(s, permanent, :no_damage_to)) or
      Enum.any?(s.effects, fn e ->
        e.object == nil and Characteristics.has_quality?(s, source, Map.get(e, :prevent))
      end) or
      (permanent != nil and statically_prevented?(s, permanent, kind))
  end

  # "Prevent all combat damage that would be dealt this turn by non-Spider creatures."
  defp combat_prevented?(s, source) do
    Enum.any?(s.effects, fn
      %{prevent_combat_by: which} ->
        Doppelgang.Target.matches?(s, source, which, source.controller)

      _ ->
        false
    end)
  end

  # 615.1a: a static prevention effect of a permanent, "Prevent all noncombat damage that
  # would be dealt to other creatures you control" (`prevents` in its card).
  defp statically_prevented?(s, permanent, kind) do
    Enum.any?(Characteristics.saying(s, :prevents), fn o ->
      Enum.any?(o.card.prevents, fn
        %{damage: damage, to: requirement} ->
          damage in [:any, if(kind == :combat_damage, do: :combat, else: :noncombat)] and
            if(requirement == :self,
              do: permanent.id == o.id,
              else: Target.matches?(s, permanent, requirement, o.controller, o.id)
            )

        %{shield: _} ->
          false
      end)
    end)
  end

  # Combat damage to a player: "whenever this deals combat damage to a player" sees this
  # event, and so does the monarch's (724.2, `Doppelgang.Triggers`).
  defp to_player(s, source, {:player, p}, amount, :combat_damage),
    do: State.event(s, {:combat_damage_to_player, source.controller, source.id, p, amount})

  # Noncombat damage a permanent or spell deals to a player ("whenever this deals damage to
  # an opponent").
  defp to_player(s, %{ability: nil} = source, {:player, p}, amount, _kind),
    do: State.event(s, {:damage_to_player, source.controller, source.id, p, amount})

  # 506.3: and to a planeswalker ("deals combat damage to a player or planeswalker").
  defp to_player(s, source, {:permanent, id}, amount, kind) do
    case State.permanent(s, id) do
      %{} = o when kind == :combat_damage or source.ability == nil ->
        if :planeswalker in Characteristics.types(s, o) do
          event =
            if kind == :combat_damage,
              do: :combat_damage_to_planeswalker,
              else: :damage_to_planeswalker

          State.event(s, {event, source.controller, source.id, id, amount})
        else
          s
        end

      _ ->
        s
    end
  end

  defp to_player(s, _source, _target, _amount, _kind), do: s

  # 113.7, 609.7: the source of an ability's damage is the object it came from: the
  # permanent as it is now (its lifelink, deathtouch and colours), or as it last existed
  # on the battlefield if it has left. (Or another object that the ability says deals it.)
  defp dealer(s, %{ability: %{dealer: id} = from} = ability) when id != nil do
    source = %{from | source: id} |> Map.delete(:dealer)
    dealer(s, %{ability | ability: source})
  end

  defp dealer(s, %{ability: %{source: id}} = ability) do
    case State.permanent(s, id) do
      %{} = o ->
        o

      nil ->
        case s.last_known do
          %{^id => %{object: o}} -> o
          _ -> ability
        end
    end
  end

  defp dealer(_s, source), do: source

  # 120.4a: damage dealt to a creature beyond what's lethal for it, or that its source's
  # deathtouch makes lethal (702.2c). The event `{:excess_damage, source id, target, n}`
  # follows the damage event.
  @doc "What `amount` of damage from a spell or ability would be beyond what's lethal for a permanent."
  def excess_of(s, source, target, amount), do: excess(s, dealer(s, source), target, amount)

  defp excess(s, source, %{} = target, amount) do
    if Characteristics.creature?(s, target) do
      lethal =
        if Characteristics.has?(s, source, :deathtouch),
          do: 1,
          else: max(Characteristics.toughness(s, target) - target.damage, 0)

      max(amount - lethal, 0)
    else
      # 120.10: to a planeswalker, beyond its loyalty.
      if :planeswalker in Characteristics.types(s, target),
        do: max(amount - Map.get(target.counters, :loyalty, 0), 0),
        else: 0
    end
  end

  defp excess(_s, _source, nil, _amount), do: 0

  defp excess_event(s, _source, _target, 0), do: s

  defp excess_event(s, source, target, n),
    do: State.event(s, {:excess_damage, source_id(source), target, n})

  defp source_id(%{ability: %{source: id}}), do: id
  defp source_id(source), do: source.id

  # 702.90b: damage from a source with infect gives a player that many poison counters rather
  # than making them lose life, so its event isn't life lost.
  defp damage_event(s, source, {:player, p} = target, amount, kind) do
    if infects?(s, source, p),
      do: {:infect_damage, source.card.name, target, amount, kind},
      else: {kind, source.card.name, target, amount}
  end

  defp damage_event(_s, source, target, amount, kind),
    do: {kind, source.card.name, target, amount}

  # An instant or sorcery spell that targets a single creature dealing damage to it.
  defp lone_target(
         s,
         %{ability: nil, targets: targets, card: %{types: types}} = source,
         target,
         n
       ) do
    lone? =
      match?({:permanent, _}, target) and Enum.reject(targets || [], &is_nil/1) == [target] and
        Enum.any?(types, &(&1 in [:instant, :sorcery])) and
        Characteristics.creature?(s, State.permanent(s, elem(target, 1)))

    if lone?, do: State.event(s, {:spell_damage, source.controller, n}), else: s
  end

  defp lone_target(s, _source, _target, _n), do: s

  # 702.90b, or as though it had infect.
  defp infects?(s, source, p),
    do: Characteristics.has?(s, source, :infect) or State.player_has?(s, p, :damaged_as_infect)

  defp mark(s, source, {:player, p}, amount, kind) do
    # 702.164c: combat damage from a source with toxic also gives the player poison counters, its
    # total toxic value (702.164b: the sum of its toxic abilities' numbers).
    toxic =
      if kind == :combat_damage,
        do: Enum.sum(for {:toxic, n} <- Characteristics.keywords(s, source), do: n),
        else: 0

    s = if toxic > 0, do: State.poison(s, p, toxic, source.controller), else: s

    if infects?(s, source, p),
      do: State.poison(s, p, amount, source.controller),
      else: Doppelgang.Events.apply(s, {:damage_life, p, amount})
  end

  # "Whenever this creature is dealt damage" sees `{:dealt_damage, ...}`, even if the
  # damage destroys it; "whenever a source an opponent controls deals damage to a
  # permanent you control", `{:damage_to_permanent, ...}`.
  # 120.3c: damage dealt to a planeswalker removes that many loyalty counters from it;
  # 120.3e: damage dealt to a creature is marked on it (to a planeswalker creature, both).
  defp mark(s, source, {:permanent, id}, amount, kind) do
    deathtouch = Characteristics.has?(s, source, :deathtouch)
    target = State.permanent(s, id)
    planeswalker? = :planeswalker in Characteristics.types(s, target)
    battle? = :battle in Characteristics.types(s, target)

    s =
      cond do
        planeswalker? -> lose_counters(s, target, :loyalty, amount)
        battle? -> lose_counters(s, target, :defense, amount)
        true -> s
      end

    s =
      if Characteristics.has?(s, target, :heals_other_damage),
        do: State.update_permanent(s, id, &%{&1 | damage: 0}),
        else: s

    s =
      cond do
        (planeswalker? or battle?) and not Characteristics.creature?(s, target) ->
          s

        # 702.90c, 702.80a: from a source with infect or wither, that many -1/-1 counters instead.
        Characteristics.has?(s, source, :infect) or Characteristics.has?(s, source, :wither) ->
          n = State.counters_put(s, target, :m1m1, amount, false, source.controller)

          s
          |> State.update_permanent(id, fn o ->
            %{
              o
              | counters: Map.update(o.counters, :m1m1, n, &(&1 + n)),
                deathtouched: o.deathtouched or deathtouch
            }
          end)
          |> State.event({:counters, id, :m1m1, n, source.controller})

        true ->
          State.update_permanent(s, id, fn o ->
            %{o | damage: o.damage + amount, deathtouched: o.deathtouched or deathtouch}
          end)
      end

    s
    |> State.event({:dealt_damage, target.controller, target.card.name, id, amount, kind})
    |> State.event(
      {:damage_to_permanent, source.controller, source_id(source), id, target.controller, amount}
    )
  end

  defp lose_counters(s, target, kind, amount) do
    case min(Map.get(target.counters, kind, 0), amount) do
      0 ->
        s

      n ->
        s
        |> State.update_permanent(target.id, fn o ->
          left = Map.fetch!(o.counters, kind) - n

          %{
            o
            | counters:
                if(left > 0,
                  do: Map.put(o.counters, kind, left),
                  else: Map.delete(o.counters, kind)
                )
          }
        end)
        |> State.event({:remove_counters, target.id, kind, n})
    end
  end

  defp lifelink(s, source, amount) do
    # (A spell has it too if a permanent says so of such spells.)
    given? =
      Characteristics.saying(s, :spells_are) != [] and
        Enum.any?(s.stack, &(&1.id == source.id and &1.ability == nil)) and
        Characteristics.spell_has?(s, source, :lifelink)

    if given? or Characteristics.has?(s, source, :lifelink) do
      Doppelgang.Events.apply(s, {:gain_life, source.controller, amount})
    else
      s
    end
  end
end
