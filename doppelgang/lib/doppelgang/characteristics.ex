defmodule Doppelgang.Characteristics do
  @moduledoc """
  An object's characteristics as the game sees them now (109.3): its
  power, toughness, types, colours and abilities. Every rule that asks "how
  big is this creature?" or "does it have flying?" asks here rather than
  reading the printed card, so effects that change them apply everywhere.

  Each function takes the game state or a player's view, since both hold
  the battlefield and the effects that apply to it.

  Layers (613): the effects that apply to an object (`effects_on/2`) are
  applied layer by layer: types and subtypes in layer 4, colours in 5,
  abilities in 6 (granted keywords and triggered abilities, and "loses all
  abilities"), base power and toughness in 7b, then +1/+1 and -1/-1
  counters and effects that modify power and toughness in 7c (613.4c). In
  each layer effects apply in timestamp order.

  Keyword abilities (702) and where the engine applies them:

    * `:flying` (702.9) and `:reach` (702.17): a creature with flying can
      only be blocked by creatures with flying or reach (`Doppelgang.Combat`)
    * `:menace` (702.110): can't be blocked except by two or more creatures
    * `:defender` (702.3): can't attack
    * `:vigilance` (702.20): attacking doesn't cause it to tap
    * `:haste` (702.10): can attack and use {T} abilities while summoning sick
    * `:first_strike` (702.7) and `:double_strike` (702.4): deal combat
      damage in an extra, earlier combat damage step (510.4)
    * `:trample` (702.19): excess combat damage can go to the player
    * `:deathtouch` (702.2): any damage it deals to a creature is lethal
      (704.5h, `Doppelgang.Damage`)
    * `:lifelink` (702.15): damage it deals also gains its controller life
    * `:indestructible` (702.12): isn't destroyed by lethal damage,
      deathtouch or destroy effects
    * `:hexproof` (702.11): can't be the target of spells or abilities its
      controller's opponents control (`Doppelgang.Casting`)
    * `:flash` (702.8): may be cast any time its controller could cast an
      instant
    * `:delve` (702.66): cards exiled from its caster's graveyard pay for
      generic mana (`Doppelgang.Casting`)
    * `{:landwalk, type}` (702.14): can't be blocked while the defending
      player controls a land of that type ("islandwalk")

  Restrictions are kept with the keywords: `:cant_attack`, `:cant_block`,
  `:cant_crew` (`Doppelgang.Casting.crew_power/3`),
  `:unblockable`, `{:only_blocked_by, keyword}` ("can't be blocked except
  by creatures with haste", `Doppelgang.Combat`), `:cant_activate` and
  `:cant_activate_nonmana` (`Doppelgang.Activation`, `Doppelgang.Mana`).
  """

  alias Doppelgang.{Card, Condition, Object}
  alias Doppelgang.Oracle.Words

  @doc "Domain (207.2c): how many basic land types there are among the lands `p` controls."
  def domain(game, p) do
    lands = for o <- game.battlefield, o.controller == p, :land in types(game, o), do: o
    Enum.count(~w(plains island swamp mountain forest)a, &any_subtype?(game, lands, &1))
  end

  defp any_subtype?(game, objects, subtype),
    do: Enum.any?(objects, &(subtype in subtypes(game, &1)))

  @doc "Power (208.3)."
  def power(game, %Object{} = o), do: elem(power_toughness(game, o), 0)

  @doc "Toughness (208.3)."
  def toughness(game, %Object{} = o), do: elem(power_toughness(game, o), 1)

  # 122.1b: a keyword counter gives the permanent that keyword.
  @keyword_counters [
    :flying,
    :first_strike,
    :double_strike,
    :deathtouch,
    :haste,
    :hexproof,
    :indestructible,
    :lifelink,
    :menace,
    :reach,
    :trample,
    :vigilance
  ]

  @doc """
  Base power and toughness (208.4): the printed values, or what a
  characteristic-defining ability or an effect setting them made them (7a,
  7b), before counters and modifying effects.
  """
  def base_power_toughness(game, %Object{card: card} = o),
    do: base(game, o, effects_on(game, o), cda(game, o, {card.power || 0, card.toughness || 0}))

  @doc """
  The printed power and toughness of an object in any zone, a "*" as its
  characteristic-defining ability sets it (208.2a, 604.3).
  """
  def printed_power_toughness(game, %Object{card: card} = o),
    do: cda(game, o, {card.power || 0, card.toughness || 0})

  @doc """
  Power and toughness (613.4): the printed values, or the last base values
  an effect set (7b), then +1/+1 and -1/-1 counters and the effects that
  modify them (7c).
  """
  def power_toughness(game, %Object{card: card} = o) do
    effects = effects_on(game, o)
    printed = cda(game, o, {card.power || 0, card.toughness || 0})
    {power, toughness} = base(game, o, effects, printed)
    counters = Map.get(o.counters, :p1p1, 0) - Map.get(o.counters, :m1m1, 0)
    # A -0/-1 counter (122.1a).
    toughness = toughness - Map.get(o.counters, :m0m1, 0)
    {power, toughness} = sized_counters(o.counters, power, toughness)

    {power, toughness} =
      Enum.reduce(effects, {power + counters, toughness + counters}, fn e, {p, t} ->
        {p + Map.get(e, :power, 0), t + Map.get(e, :toughness, 0)}
      end)

    power = power + honed(game, o)

    # 613.4d: layer 7d, once for each effect that switches them.
    if Enum.count(effects, &Map.get(&1, :switch_pt, false)) |> rem(2) == 1,
      do: {toughness, power},
      else: {power, toughness}
  end

  # "Each hone counter on an Equipment grants +1/+0 to equipped creature."
  # One of any other size, `{:pt, power, toughness}`.
  defp sized_counters(counters, power, toughness) when counters == %{}, do: {power, toughness}

  defp sized_counters(counters, power, toughness) do
    Enum.reduce(counters, {power, toughness}, fn
      {{:pt, p, t}, n}, {power, toughness} -> {power + p * n, toughness + t * n}
      _, size -> size
    end)
  end

  defp honed(game, %{id: id}) do
    honed =
      answered(game, :honed, nil, fn ->
        for %{attached_to: at, counters: %{hone: n}, card: card} when at != nil <-
              game.battlefield,
            :equipment in card.subtypes,
            do: {at, n}
      end)

    for {^id, n} <- honed, reduce: 0, do: (sum -> sum + n)
  end

  # 613.4a: a characteristic-defining ability sets power (and toughness) first, in layer
  # 7a. It counts permanents by the types layer 4 makes them (`layer4/2`).
  defp cda(_game, %Object{card: %{cda: nil}}, printed), do: printed

  defp cda(game, %Object{card: %{cda: %{} = cda}} = o, {power, toughness}) do
    amount = fn which, printed ->
      case cda do
        %{^which => amount} -> cda_amount(game, o, amount)
        _ -> printed
      end
    end

    {amount.(:power, power), amount.(:toughness, toughness)}
  end

  defp cda_amount(game, o, {:tally, amount}),
    do: Doppelgang.Tally.count(only(game, &changes_types?/1), o, amount)

  defp cda_amount(game, o, {:plus, n, amount}), do: n + cda_amount(game, o, amount)

  defp cda_amount(game, o, {:card_types_among, :graveyard}),
    do: Doppelgang.State.graveyard_card_types(game, [o.controller])

  defp cda_amount(game, _o, {:card_types_among, :all_graveyards}),
    do: Doppelgang.State.graveyard_card_types(game, game.order)

  defp cda_amount(game, o, {:graveyard_cards, types}),
    do: Doppelgang.State.graveyard_count(game, [o.controller], types)

  defp cda_amount(game, o, {:exile_cards, types}),
    do: Doppelgang.State.exile_count(game, o.controller, types)

  defp cda_amount(game, o, {:exile_and_graveyard_cards, types}),
    do: Doppelgang.State.exile_and_graveyard_count(game, o.controller, types)

  defp cda_amount(game, o, {:colours_among, {:permanent, [{:controller, :you}]}}),
    do: colours_among(game, o.controller)

  defp cda_amount(game, o, {:basic_land_types, :you}), do: domain(game, o.controller)

  # "The greatest mana value among permanents you control" (202.3), its own among them.
  defp cda_amount(game, o, {:greatest_mana_value, {:permanent, [{:controller, :you}]}}) do
    for p <- game.battlefield, p.controller == o.controller, reduce: 0 do
      most -> max(most, Doppelgang.Target.mana_value(game, p))
    end
  end

  # "The number of noncreature, nonland cards in your graveyard".
  # "... among artifacts you control".
  defp cda_amount(
         game,
         o,
         {:greatest_mana_value, {:permanent, [{:types, types}, {:controller, :you}]}}
       ) do
    changes = type_changes(game)

    for p <- game.battlefield,
        p.controller == o.controller,
        kind?(layer4(changes, p), types),
        reduce: 0 do
      most -> max(most, Doppelgang.Target.mana_value(game, p))
    end
  end

  defp cda_amount(game, o, {:graveyard_matching, filters}) do
    Enum.count(game.players[o.controller].graveyard, fn card ->
      Enum.all?(filters, &Doppelgang.Target.card_holds?(card.card, &1))
    end)
  end

  # "The number of +1/+1 counters on lands you control" (only the layer of types is asked).
  defp cda_amount(
         game,
         o,
         {:counters_among, kind, {:permanent, [{:types, types}, {:controller, :you}]}}
       ) do
    changes = type_changes(game)

    Enum.sum(
      for p <- game.battlefield,
          p.controller == o.controller,
          kind?(layer4(changes, p), types),
          do: Map.get(p.counters, kind, 0)
    )
  end

  # (Only events are asked, 121.1.)
  defp cda_amount(game, o, :drawn_this_turn),
    do: Enum.count(Doppelgang.State.this_turn(game), &(&1 == {:draw, o.controller}))

  # 702.167c: of the cards used to craft it, linked to it as those it exiled are.
  defp cda_amount(game, o, :exiled_total_power) do
    Enum.sum(for c <- Doppelgang.Target.exiled_with(game, o.id), do: max(c.card.power || 0, 0))
  end

  defp cda_amount(game, o, :exiled_colours) do
    game
    |> Doppelgang.Target.exiled_with(o.id)
    |> Enum.flat_map(&Card.colours(&1.card))
    |> Enum.uniq()
    |> length()
  end

  # "The number of creatures you control that are Fungi and/or Saprolings" (only types are asked).
  defp cda_amount(game, o, {:controlled_kinds, subtypes}) do
    changes = type_changes(game)

    Enum.count(game.battlefield, fn p ->
      p.controller == o.controller and kind?(layer4(changes, p), [:creature]) and
        Enum.any?(subtypes, &(&1 in subtypes(game, p)))
    end)
  end

  # 607.2a.
  defp cda_amount(game, o, :cards_exiled_with_source),
    do: length(Doppelgang.Target.exiled_with(game, o.id))

  defp cda_amount(game, o, {:count, {:creature, [{:controller, :you}]}}),
    do: count_kind(game, :creature, &(&1.controller == o.controller))

  defp cda_amount(game, o, {:count, {:creature, [{:supertype, super}, {:controller, :you}]}}),
    do:
      count_kind(
        game,
        :creature,
        &(&1.controller == o.controller and super in supertypes(game, &1))
      )

  defp cda_amount(game, o, {:count, {:permanent, [{:subtype, subtype}, {:controller, :you}]}}),
    do: count_kind(game, {:subtype, subtype}, &(&1.controller == o.controller))

  # (A player's view has only the size of an opponent's hand.)
  defp cda_amount(game, _o, {:all_graveyard_cards, types}) do
    game.order
    |> Enum.flat_map(&game.players[&1].graveyard)
    |> Enum.count(fn c -> Enum.any?(types, &(&1 in c.card.types)) end)
  end

  defp cda_amount(game, o, {:count, {:permanent, [{:not_type, type}, {:controller, :you}]}}) do
    changes = type_changes(game)

    Enum.count(
      game.battlefield,
      &(&1.controller == o.controller and type not in elem(layer4(changes, &1), 0))
    )
  end

  defp cda_amount(game, o, {:hand_cards, :any}) do
    case game.players[o.controller].hand do
      n when is_integer(n) -> n
      cards -> length(cards)
    end
  end

  # 700.5: devotion, each coloured symbol (hybrid ones too) in the mana costs of permanents
  # its controller controls.
  defp cda_amount(game, o, {:devotion, colour}), do: devotion(game, o.controller, colour)

  defp cda_amount(game, o, {:opponents_graveyard_cards, types}),
    do:
      Doppelgang.State.graveyard_count(
        game,
        Enum.reject(game.order, &(&1 == o.controller)),
        types
      )

  defp cda_amount(game, o, {:count, {:permanent, [{:types, types}, {:controller, :you}]}}),
    do: count_kind(game, types, &(&1.controller == o.controller))

  # "Artifact creatures you control": creatures of one of these types.
  defp cda_amount(game, o, {:count, {:creature, [{:types, types}, {:controller, :you}]}}) do
    changes = type_changes(game)

    Enum.count(game.battlefield, fn p ->
      p.controller == o.controller and
        (
          is = layer4(changes, p)
          kind?(is, :creature) and kind?(is, types)
        )
    end)
  end

  # 201.2: differently named lands, by their own names.
  defp cda_amount(
         game,
         o,
         {:different_names, {:permanent, [{:types, types}, {:controller, :you}]}}
       ) do
    changes = type_changes(game)

    for(
      p <- game.battlefield,
      p.controller == o.controller,
      kind?(layer4(changes, p), types),
      name = printed_name(p),
      uniq: true,
      do: name
    )
    |> length()
  end

  @doc "700.5: the mana symbols of `colour` among the mana costs of permanents `player` controls."
  def devotion(game, player, colour) do
    for p <- game.battlefield,
        p.controller == player,
        symbol <- p.card.mana_cost,
        symbol_of?(symbol, colour),
        reduce: 0,
        do: (n -> n + 1)
  end

  defp symbol_of?(symbol, {a, b}), do: symbol_of?(symbol, a) or symbol_of?(symbol, b)

  defp symbol_of?(symbol, colour),
    do: symbol == colour or (is_tuple(symbol) and colour in Tuple.to_list(symbol))

  defp base(game, o, effects, printed) do
    Enum.reduce(effects, printed, fn
      # "~'s base power is equal to the number of cards in your hand", as it is at any time.
      %{base_power: amount}, {_, t} ->
        {cda_amount(game, o, amount), t}

      # ("Base toughness 1": the other as it was.)
      %{base: {nil, t}}, {p, _} ->
        {p, t}

      %{base: {p, nil}}, {_, t} ->
        {p, t}

      # 202.3: "each equal to its mana value".
      %{base: {:mana_value, :mana_value}}, _ ->
        List.to_tuple(List.duplicate(Doppelgang.Target.mana_value(game, o), 2))

      %{base: base}, _ ->
        base

      _, acc ->
        acc
    end)
  end

  @doc """
  The keyword abilities the object has (layer 6): printed ones, unless an
  effect took its abilities away, and any granted.
  """
  def keywords(game, %Object{card: card} = o) do
    effects = effects_on(game, o)
    # 702.84a: an unearthed permanent has haste; 702.152a, 702.109a: so does a blitzed or
    # dashed one.
    printed =
      if o.unearthed or o.cast_with in [:blitz, :dash],
        do: [:haste | card.keywords],
        else: card.keywords

    # 122.1b: a keyword counter gives the permanent that keyword, from when it was put on
    # (as it entered, or `counters_at`).
    counters =
      if o.counters == %{},
        do: [],
        else:
          for(
            {k, n} <- o.counters,
            n > 0,
            k in @keyword_counters,
            do: %{keywords: [k], timestamp: Map.get(o.counters_at, k, o.id)}
          )

    case {effects, counters} do
      {[], []} ->
        printed

      _ ->
        # "Can't have or gain trample": not even from an effect that would grant it later.
        cant_have = banned(effects)
        keywords = effects |> Enum.concat(counters) |> layer6(printed, :keywords)
        # 702.164b: each toxic ability counts; other keywords once.
        {toxic, keywords} = Enum.split_with(keywords, &match?({:toxic, _}, &1))
        keywords = Enum.uniq(keywords) ++ toxic
        keywords -- cant_have
    end
  end

  def has?(game, %Object{} = object, keyword), do: keyword in keywords(game, object)

  @doc "The keywords something says the object can't have or gain."
  def cant_have(game, %Object{} = object), do: game |> effects_on(object) |> banned()

  defp banned(effects), do: Enum.flat_map(effects, &Map.get(&1, :cant_have, []))

  @doc """
  Its triggered abilities (603): printed ones, unless it lost them, and
  any an effect gave it ("enchanted creature has 'At the beginning of your
  upkeep, you lose 1 life'").
  """
  def triggers(game, %Object{card: card} = o) do
    case effects_on(game, o) do
      [] ->
        card.triggers

      effects ->
        layer6(effects, card.triggers, :triggers)
    end
    |> then(
      &if(is_map_key(o.counters, :exalted), do: &1 ++ exalted(o.counters.exalted), else: &1)
    )
  end

  # 122.1b, 702.83b: an exalted counter gives it exalted, each an ability of its own.
  @exalted %{
    when: {:attacks, {:creature, [{:controller, :you}]}, %{alone: true}},
    targets: [],
    effects: [{:pump, 1, 1, :subject}]
  }
  defp exalted(n), do: List.duplicate(@exalted, max(n, 0))

  @doc """
  Its activated abilities, mana abilities included: printed ones unless it
  lost them (613.1f), then any an effect gave it ("equipped creature has
  '{T}, Unattach this: ...'", each with `from`, the permanent giving it).
  """
  def abilities(game, %Object{card: card} = o) do
    own =
      case effects_on(game, o) do
        [] -> Card.abilities(card)
        effects -> layer6(granted_abilities(effects), Card.abilities(card), :abilities)
      end

    if :others_activated_abilities in card.keywords and
         has?(game, o, :others_activated_abilities),
       do: own ++ others_activated(game, o),
       else: own
  end

  @doc """
  The activated abilities of a card in its owner's hand that work there: its own
  (`Card.hand_abilities`), then those permanents of its owner's give it.
  """
  def hand_abilities(game, %Object{card: card, owner: p}) do
    given =
      for q <- saying(game, :hand_cards_have),
          q.controller == p,
          %{of: filters, abilities: abilities} <- q.card.hand_cards_have,
          Enum.all?(filters, &Doppelgang.Target.card_holds?(card, &1)),
          ability <- abilities,
          do: ability

    card.hand_abilities ++ given
  end

  # "Has all activated abilities of creatures you control that don't have the same name as
  # this creature" (layer 6): theirs as they have them now (one with this ability too, only
  # its own, so this doesn't go round).
  defp others_activated(game, o) do
    for c <- game.battlefield,
        c.controller == o.controller,
        type_creature?(game, c),
        name(game, c) != name(game, o),
        a <-
          if(:others_activated_abilities in c.card.keywords,
            do: Card.abilities(c.card),
            else: abilities(game, c)
          ),
        do: a
  end

  defp granted_abilities(effects) do
    for e <- effects do
      case Map.get(e, :abilities) do
        nil -> e
        abilities -> %{e | abilities: Enum.map(abilities, &Map.put(&1, :from, Map.get(e, :from)))}
      end
    end
  end

  @doc """
  The ids of permanents whose activated abilities may not be their printed
  ones: an effect takes them away or grants more. Others' are `Card.abilities/1`.
  """
  def abilities_changed(%{effects: effects, battlefield: battlefield} = game) do
    # The last answer is kept in the process: states a step apart mostly share both.
    key = {effects, battlefield, Map.get(game, :layered, true)}

    case Process.get(:abilities_changed) do
      {^key, value} ->
        value

      _ ->
        value = compute_abilities_changed(game)
        Process.put(:abilities_changed, {key, value})
        value
    end
  end

  defp compute_abilities_changed(%{effects: effects, battlefield: battlefield} = game) do
    from_effects =
      for e <- effects,
          Map.has_key?(e, :loses_abilities) or Map.has_key?(e, :abilities),
          # 114.4: an emblem's ("Mountains you control have "{T}: ..."") is of all it affects.
          id <-
            if(is_map_key(e, :emblem),
              do: for(o <- battlefield, emblem_affects?(game, e, o), do: o.id),
              else: [e.object]
            ),
          do: id

    others =
      for %{card: %{keywords: keywords}} = o <- battlefield,
          :others_activated_abilities in keywords,
          do: o.id

    sources = static_sources(game)

    if Map.get(game, :layered, true) and sources != [],
      do: changed_by_attached(game, sources, battlefield) ++ from_effects ++ others,
      else: from_effects ++ others
  end

  defp changed_by_attached(game, sources, battlefield) do
    attached =
      for %{card: %{static: static}} = a <- sources,
          static != nil,
          a.attached_to != nil,
          Map.has_key?(static, :loses_abilities) or Map.has_key?(static, :abilities),
          do: a.attached_to

    # An Aura's conditional one ("as long as enchanted permanent is a creature, it has ...").
    attached =
      attached ++
        for(
          %{attached_to: host, card: %{statics: [_ | _] = statics}} when host != nil <- sources,
          Enum.any?(
            statics,
            &(&1.affects == :attached and
                (is_map_key(&1, :abilities) or is_map_key(&1, :loses_abilities)))
          ),
          do: host
        )

    # Its own static abilities that give it abilities (a leveler's striations, 711.2a).
    own =
      for %{card: %{statics: [_ | _] = statics}} = a <- sources,
          Enum.any?(
            statics,
            &(&1.affects == :self and
                (Map.has_key?(&1, :abilities) or is_map_key(&1, :land_type) or
                   is_map_key(&1, :loses_abilities)))
          ),
          do: a.id

    # Others' that give abilities to a kind of permanent ("Planeswalkers you control have
    # ..."), or take them away ("all creatures lose all abilities").
    given =
      for %{card: %{statics: [_ | _] = statics}} = a <- sources,
          %{affects: {_kind, _} = affects} = static <- statics,
          Map.has_key?(static, :abilities) or Map.has_key?(static, :loses_abilities),
          o <- battlefield,
          affects?(game, a, affects, o),
          do: o.id

    # Those given what cards in exile have.
    of_cards =
      for %{card: %{statics: [_ | _] = statics}} = a <- sources,
          %{abilities_of: _, affects: affects} <- statics,
          o <- battlefield,
          affects?(game, a, affects, o),
          do: o.id

    attached ++ own ++ given ++ of_cards
  end

  @doc """
  702.95: whether it's paired with another creature: both on the battlefield, both creatures under
  one player's control, each paired with the other.
  """
  def paired?(_game, %Object{paired_with: nil}), do: false

  def paired?(game, %Object{paired_with: other} = o) do
    case Enum.find(game.battlefield, &(&1.id == other)) do
      %{paired_with: id, controller: p} = o2 when id == o.id and p == o.controller ->
        type_creature?(game, o) and type_creature?(game, o2)

      _ ->
        false
    end
  end

  @doc """
  701.54a: whether the object is its controller's Ring-bearer (chosen by
  them, so not once another player controls it).
  """
  def ring_bearer?(game, %Object{id: id, controller: p}) do
    case game.players do
      %{^p => %{ring_bearer: ^id}} -> true
      _ -> false
    end
  end

  @doc """
  Its supertypes (205.4): printed, and legendary for a Ring-bearer (the
  Ring's first ability, "Your Ring-bearer is legendary").
  """
  def supertypes(game, %Object{card: card} = o) do
    # (What gives supertypes alone is asked: what says something of legendary creatures would ask
    # this again.)
    given =
      for e <- effects_on(only(game, &is_map_key(&1, :add_supertypes)), o),
          s <- Map.get(e, :add_supertypes, []),
          do: s

    ring = if ring_bearer?(game, o), do: [:legendary], else: []

    if given == [] and ring == [],
      do: card.supertypes,
      else: Enum.uniq(card.supertypes ++ given ++ ring)
  end

  @doc """
  Its name (201.2), as effects set it. A token is known here by more than its name where two
  different ones share it ("Zombie 2/2", `Doppelgang.Oracle.merge/3`): that isn't part of it.
  """
  def name(game, %Object{} = o) do
    game
    |> effects_on(o)
    |> Enum.reduce(printed_name(o), &Map.get(&1, :name, &2))
  end

  # (A static ability may ask for it thousands of times a decision: each name is worked out once a process.)
  defp printed_name(%Object{token: true, card: %{name: name}}) when is_binary(name) do
    case Process.get({:token_name, name}) do
      nil ->
        printed = String.replace(name, ~r/ (?:-?\d+\/-?\d+\b.*|with [:{].*|\d{5,})$/, "")
        Process.put({:token_name, name}, printed)
        printed

      printed ->
        printed
    end
  end

  defp printed_name(%Object{card: %{name: name}}), do: name

  @doc "Its card types (205.2a), as effects in layer 4 change them."
  def types(%{conditioning: true} = game, %Object{} = o),
    do: elem(layer4(type_changes(game), o), 0)

  def types(game, %Object{card: card} = o), do: apply_types(effects_on(game, o), card.types)

  defp apply_types(effects, types) do
    Enum.reduce(effects, types, fn e, types ->
      case e do
        %{set_types: set} -> set
        %{add_types: add} -> Enum.uniq(types ++ add)
        %{remove_types: removed} -> types -- removed
        _ -> types
      end
    end)
  end

  @doc """
  Whether it's a creature now (205.1b: an effect can make it one, layer 4).
  """
  def creature?(game, o), do: type_creature?(game, o)

  @doc "Its subtypes (205.3), as effects in layer 4 change them."
  def subtypes(%{conditioning: true} = game, %Object{} = o),
    do: elem(layer4(type_changes(game), o), 1)

  def subtypes(game, %Object{card: card} = o),
    do: apply_subtypes(effects_on(game, o), card.subtypes)

  defp apply_subtypes(effects, subtypes) do
    Enum.reduce(effects, subtypes, fn e, subtypes ->
      case e do
        # 205.1a: it keeps the subtypes of the card types it still has ("is a colorless land").
        %{set_types: types, set_subtypes: []} ->
          Enum.filter(subtypes, &(Words.subtype_of(&1) in types))

        # 205.1a: with its card types set too, only the new subtypes remain.
        %{set_types: _, set_subtypes: set} ->
          set

        # 205.1b: new subtypes replace those of the same set (creature types, land types).
        %{set_subtypes: set} ->
          Words.replace_subtypes(subtypes, set)

        %{add_subtypes: add} ->
          Enum.uniq(subtypes ++ add)

        # 702.73a: every creature type, as a changeling has.
        %{all_creature_types: true} ->
          Enum.uniq(subtypes ++ Words.creature_types())

        # "Loses all creature types".
        %{no_creature_types: true} ->
          Enum.reject(subtypes, &(Words.subtype_of(&1) == :creature))

        # 305.7: "Every land type in addition to its other types".
        %{all_land_types: true} ->
          Enum.uniq(subtypes ++ Words.land_types())

        # "Loses all land types".
        %{no_land_types: true} ->
          Enum.reject(subtypes, &(Words.subtype_of(&1) == :land))

        _ ->
          subtypes
      end
    end)
  end

  @doc """
  105.2: how many colours there are among the permanents of `p`. A static ability may count them
  for the power it gives (layer 7c), so only what sets colours (layer 5) is asked here: asking
  for every effect would ask for that one again, for ever.
  """
  def colours_among(game, p) do
    game = only(game, &sets_colours?/1)

    for(o <- game.battlefield, o.controller == p, c <- colours(game, o), uniq: true, do: c)
    |> length()
  end

  # The game with no effects and static abilities but those `does?` is true of, one layer's.
  defp only(game, does?) do
    sources =
      for a <- static_sources(game),
          static = [a.card.static] |> Enum.filter(&(&1 && does?.(&1))) |> List.first(),
          statics = Enum.filter(a.card.statics, does?),
          static != nil or statics != [],
          do: %{a | card: %{a.card | static: static, statics: statics}}

    game
    |> Map.put(:effects, Enum.filter(game.effects, does?))
    |> Map.put(:statics, sources)
  end

  # (`:everything`: what paints everything in the colour chosen, `paints/1`.)
  defp sets_colours?(%{affects: :everything}), do: true

  defp sets_colours?(static),
    do: is_map_key(static, :colours) or is_map_key(static, :add_colours)

  @doc "Its colours (105.2), as effects in layer 5 set them."
  def colours(game, %Object{card: card} = o) do
    effects =
      case Map.get(game, :paint, []) do
        [] -> effects_on(game, o)
        _ -> Enum.sort_by(effects_on(game, o) ++ paints(game), &Map.get(&1, :timestamp, 0))
      end

    Enum.reduce(effects, Card.colours(%{card | painted: []}), fn
      %{colours: colours}, _ -> colours
      %{add_colours: add}, acc -> Enum.uniq(acc ++ add)
      _, acc -> acc
    end)
  end

  @doc """
  The colours everything is in addition to its own (`Doppelgang.State.repaint/1`): those chosen
  for permanents that say so, unless they've lost their abilities.
  """
  def paint(game), do: game |> paints() |> Enum.flat_map(& &1.add_colours) |> Enum.uniq()

  # As effects in layer 5, each from when its permanent entered (613.7a): one that sets a
  # permanent's colours later replaces the added one. (Its permanent losing its abilities, in
  # layer 6, is too late to stop it: 613.6.)
  defp paints(game) do
    for %{colour: colour, card: %{statics: [_ | _] = statics}} = o when colour != nil <-
          static_sources(game),
        Enum.any?(statics, &(&1.affects == :everything)),
        do: %{add_colours: [colour], timestamp: o.id}
  end

  @doc """
  702.16: whether `object` has protection from `source` (an object, or a
  card for a spell or ability not yet on the stack): from a colour
  (`{:protection, {:colour, :W}}`), from artifacts (`{:protection,
  :artifacts}`), from monocolored (`{:protection, :monocolored}`) or from a
  creature type (`{:protection, {:subtype, :human}}`), from a card type
  (`{:protection, {:type, :instant}}`) or from everything (`{:protection,
  :everything}`).
  """
  # 702.16k: from a player ("each of your opponents"): from what that player controls.
  def protected_from?(game, %Object{} = object, source) do
    qualities = for {:protection, q} <- keywords(game, object), do: q

    has_any_quality?(game, source, qualities) or
      (:opponents in qualities and match?(%Object{}, source) and
         source.controller != object.controller) or
      (:chosen_player in qualities and match?(%Object{}, source) and
         object.chosen_type == {:player, source.controller}) or
      (:spells in qualities and spell?(game, source)) or
      (:cast_this_turn in qualities and cast_this_turn?(game, source)) or
      (:coloured_spells in qualities and spell?(game, source) and
         elem(qualities(game, source), 0) != [])
  end

  # An object on the stack that isn't an ability.
  defp spell?(game, %Object{id: id, ability: nil}), do: Enum.any?(game.stack, &(&1.id == id))
  defp spell?(_game, _source), do: false

  # "Permanents that were cast this turn": what's on the battlefield since then.
  defp cast_this_turn?(game, %Object{cast: true, entered: turn, id: id}),
    do: turn == game.turn and Enum.any?(game.battlefield, &(&1.id == id))

  defp cast_this_turn?(_game, _source), do: false

  @doc """
  702.11d: whether `object` has hexproof from a quality `source` has
  (`{:hexproof_from, {:type, :instant}}`: "hexproof from instants"), so a
  spell or ability of it can't target `object` if it's controlled by an
  opponent (the caller checks that).
  """
  def hexproof_from?(game, %Object{} = object, source),
    do: has_any_quality?(game, source, hexproof_from(game, object))

  @doc """
  101.2: "~ can't be the target of black spells or abilities from black sources", whoever controls them
  (`{:untargetable_by, :both | :spells, quality}`, printed on the card).
  """
  def untargetable_by?(game, %Object{card: card}, source, spell?) do
    case for {:untargetable_by, what, q} <- card.keywords, what == :both or spell?, do: q do
      [] -> false
      qualities -> has_any_quality?(game, source, qualities)
    end
  end

  defp hexproof_from(game, object) do
    for {:hexproof_from, q} <- keywords(game, object),
        q <- if(q == :own_colours, do: own_colours(game, object), else: [q]),
        do: q
  end

  defp own_colours(game, object), do: for(c <- colours(game, object), do: {:colour, c})

  defp has_any_quality?(_game, _source, []), do: false

  defp has_any_quality?(game, source, qualities) do
    {colours, types} = qualities(game, source)
    subtypes = subtypes_of(game, source)

    Enum.any?(qualities, fn
      {:not, {:subtype, subtype}} -> subtype not in subtypes
      {:subtype, subtype} -> subtype in subtypes
      quality -> quality?(quality, colours, types)
    end)
  end

  @doc "Whether a source has a quality protection or prevention can name."
  def has_quality?(_game, nil, _quality), do: false
  def has_quality?(_game, _source, nil), do: false

  # "Can't be blocked by tokens."
  def has_quality?(_game, %Object{token: token?}, :tokens), do: token?
  # 201.2, 708.2a: only a face-down one has no name here.
  def has_quality?(_game, %Object{} = o, :nameless), do: o.card.face_down

  # "Can't be blocked by creatures with defender."
  def has_quality?(game, %Object{} = source, {:keyword, keyword}), do: has?(game, source, keyword)

  def has_quality?(game, source, quality), do: has_any_quality?(game, source, [quality])

  defp subtypes_of(_game, %Card{} = card), do: card.subtypes

  defp subtypes_of(game, %Object{} = o) do
    if Enum.any?(game.battlefield, &(&1.id == o.id)),
      do: subtypes(game, o),
      else: o.card.subtypes
  end

  defp subtypes_of(_game, _source), do: []

  defp qualities(_game, %Card{} = card), do: {Card.colours(card), card.types}

  defp qualities(game, %Object{} = o) do
    if Enum.any?(game.battlefield, &(&1.id == o.id)),
      do: {colours(game, o), types(game, o)},
      else: qualities(game, o.card)
  end

  # "Nongreen spells".
  defp quality?({:not, quality}, colours, types), do: not quality?(quality, colours, types)
  defp quality?({:colour, colour}, colours, _types), do: colour in colours
  defp quality?(:artifacts, _colours, types), do: :artifact in types
  # 702.11e: "hexproof from each color": anything that's one or more of them.
  defp quality?(:coloured, colours, _types), do: colours != []
  defp quality?(:monocolored, colours, _types), do: length(colours) == 1
  defp quality?(:multicoloured, colours, _types), do: length(colours) > 1
  defp quality?(:colourless, colours, _types), do: colours == []
  # 702.16a: "protection from spells that are one or more colors": `protected_from?/3` and
  # `Doppelgang.Target` know whether the source is a spell.
  defp quality?(kind, _colours, _types)
       when kind in [:coloured_spells, :spells, :cast_this_turn, :abilities],
       do: false

  # Who controls the source, which isn't a characteristic of it: `protected_from?/3`.
  defp quality?(kind, _colours, _types) when kind in [:opponents, :chosen_player], do: false
  # 702.16j: protection from everything.
  defp quality?(:everything, _colours, _types), do: true
  defp quality?({:type, type}, _colours, types), do: type in types

  @doc """
  613.1f: whether an effect took away all its abilities ("loses all
  abilities"); abilities gained later still apply (see `layer6/3`).
  """
  def abilities_lost?(game, %Object{} = o), do: lost?(effects_on(game, o))

  defp lost?(effects), do: Enum.any?(effects, &Map.get(&1, :loses_abilities, false))

  # Layer 6 (613.1f) in timestamp order (613.7): `printed` abilities, then each effect's
  # `key` ones; "loses all abilities" takes away every ability it has at that point,
  # printed or gained, and later gains still apply.
  # 613.1f only concerns abilities: what an effect says of the object ("can't attack or
  # block") isn't one, and stays.
  defp layer6(effects, printed, key) do
    if lost?(effects) or Enum.any?(effects, &Map.has_key?(&1, :loses_keywords)) do
      effects
      |> Enum.sort_by(&Map.get(&1, :timestamp, 0))
      |> Enum.reduce(printed, fn e, acc ->
        cond do
          # What the same effect gives it, after taking the rest away (613.1f).
          Map.get(e, :loses_abilities, false) -> Map.get(e, key, [])
          # "Loses defender": that keyword, then what it gains.
          key == :keywords -> (acc -- Map.get(e, :loses_keywords, [])) ++ Map.get(e, key, [])
          true -> acc ++ given(e, key)
        end
      end)
      |> then(
        &if key == :keywords,
          do: Enum.uniq(&1 ++ Enum.flat_map(effects, fn e -> said(e) end)),
          else: &1
      )
    else
      printed ++ Enum.flat_map(effects, &given(&1, key))
    end
  end

  # What an effect says the object can't or must do, unless it's an ability it gives it
  # ("gains "This creature can't be blocked."", `quoted`).
  defp said(%{quoted: true}), do: []
  defp said(e), do: Enum.filter(Map.get(e, :keywords, []), &restriction?/1)

  @restrictions [
    :cant_attack,
    :cant_block,
    :cant_activate,
    :cant_activate_nonmana,
    :cant_be_regenerated,
    :unblockable,
    :must_attack,
    :must_be_blocked,
    :lure,
    :attacks_each_combat,
    :doesnt_untap,
    :cant_untap,
    :no_combat_damage,
    :no_combat_damage_to,
    :exile_if_dies,
    :cant_be_attacked,
    :cant_crew,
    :extra_block,
    :zero_loyalty_stays,
    :assigns_greater_toughness,
    :assigns_toughness,
    :stations_toughness,
    :not_blocked_by_weaker,
    :cant_be_sacrificed,
    :crews_by_toughness,
    :attacks_that_player,
    :attacks_despite_defender,
    :cant_be_blocked_by,
    :cant_be_blocked_by_power,
    :cant_block_quality,
    :min_blockers,
    :only_blocked_by
  ]
  @restriction_kinds [
    :cant_be_blocked_by,
    :cant_be_blocked_by_power,
    :cant_block_quality,
    :max_blockers,
    :min_blockers
  ]

  defp restriction?(keyword) when is_tuple(keyword), do: elem(keyword, 0) in @restriction_kinds
  defp restriction?(keyword), do: keyword in @restrictions

  # What an effect gives under `key`; a triggered ability remembers the permanent that gave it
  # ("put a counter on ¤").
  defp given(%{from: from} = e, :triggers),
    do: for(t <- Map.get(e, :triggers, []), do: Map.put_new(t, :from, from))

  defp given(e, key), do: Map.get(e, key, [])

  @doc """
  The continuous effects that apply to an object, in the order they apply:
  static abilities of permanents (604.2) — an Aura's or Equipment's on what
  it's attached to, and those that affect objects ("creatures you control
  with a +1/+1 counter on them have first strike") while their conditions
  hold — then effects from resolved spells and abilities (611.2), in
  timestamp order. Each is a map with any of `power`, `toughness` (7c),
  `base` (`{power, toughness}`, 7b), `keywords` and `triggers` (abilities
  it gains, 6), `loses_abilities` (6), `loses_keywords` (6, in timestamp
  order), `cant_have` (keywords it can't have or gain, whatever the
  timestamp, 6), `colours` and `add_colours` (5), `add_types`,
  `set_types`, `add_subtypes` and `set_subtypes` (4).

  Within each layer they apply in timestamp order (613.7): a static
  ability's is when its permanent entered the battlefield, which its id
  records (400.7: ids only grow, and a permanent that enters is a new
  object); a resolved effect's is when it began, on the same scale
  (`State.add_effect/3`).
  """
  # `layered: false` (see `Doppelgang.State.put_battlefield/2`) says no permanent has a
  # static ability, so there's no need to look; a view or state without it looks.
  def effects_on(%{effects: [], layered: false}, %Object{}), do: []

  # (Asked by nearly every other question about a permanent, and a decision asks those over and over of a board that
  # stays the same.)
  def effects_on(game, %Object{} = o),
    do: answered(game, o.id, o, fn -> find_effects_on(game, o) end)

  defp find_effects_on(%{effects: []} = game, o), do: statics_on(game, o)

  defp find_effects_on(%{effects: effects} = game, o) do
    resolved = resolved_on(effects, game, o)

    case statics_on(game, o) do
      [] -> resolved
      statics -> Enum.sort_by(statics ++ resolved, &Map.get(&1, :timestamp, 0))
    end
  end

  # (These few are asked for by every question about every permanent, mostly to find nothing:
  # plain recursion takes half the time of comprehensions.)
  defp resolved_on([], _game, _o), do: []

  defp resolved_on([e | rest], game, o) do
    cond do
      e.object != o.id and not emblem_affects?(game, e, o) -> resolved_on(rest, game, o)
      is_map_key(e, :per_permanent) -> [per_card(e, game, o) | resolved_on(rest, game, o)]
      true -> [e | resolved_on(rest, game, o)]
    end
  end

  @doc "Whether any of these permanents has a static ability (most of the time, none does)."
  def layered?([]), do: false
  def layered?([%{card: %{static: nil, statics: []}} | rest]), do: layered?(rest)
  def layered?(_), do: true

  defp statics_on(game, o) do
    case statics_of(static_sources(game), game, o) do
      [] -> []
      statics -> without_older_land_types(statics)
    end
  end

  defp statics_of([], _game, _o), do: []
  defp statics_of([a | rest], game, o), do: statics(game, a, o, statics_of(rest, game, o))

  # 305.7: what sets its land type takes away the types it was given before that, and their
  # mana abilities.
  defp without_older_land_types(statics) do
    case for(%{land_type: :chosen, timestamp: t} <- statics, do: t) do
      [] ->
        statics

      times ->
        since = Enum.max(times)
        Enum.reject(statics, &(is_map_key(&1, :land_type) and &1.timestamp < since))
    end
  end

  @doc """
  The permanents with a static ability (`card.static` or `card.statics`): `game.statics` when
  the state keeps it (`Doppelgang.State.put_battlefield/2`), else found in the battlefield.
  """
  def static_sources(%{statics: sources}) when is_list(sources), do: sources

  def static_sources(%{battlefield: battlefield}), do: static_sources(battlefield)

  def static_sources(battlefield) when is_list(battlefield) do
    for %{card: card} = a <- battlefield, card.static != nil or card.statics != [], do: a
  end

  # 613.4b: "has base power and toughness X/X, where X is your life total": its controller's.
  defp base_amount(%{base_amount: :life_total} = static, game, a) do
    life = game.players[a.controller].life
    Map.put(static, :base, {life, life})
  end

  # "... each equal to the number of creatures you control".
  defp base_amount(%{base_amount: {:count, requirement}} = static, game, a) do
    n = count_kind(game, elem(requirement, 0), &(&1.controller == a.controller))
    Map.put(static, :base, {n, n})
  end

  defp base_amount(static, _game, _a), do: static

  # "Gets +1/+1 for each +1/+1 counter on this Aura".
  defp per_counter(%{per_counter: kind} = static, a) do
    n = Map.get(a.counters, kind, 0)
    %{static | power: static.power * n, toughness: static.toughness * n}
  end

  defp per_counter(static, _a), do: static

  # "Gets +1/+1 for each creature card in your graveyard", "gets -1/-1 for each card in your
  # hand": times the cards in that zone of the source's controller ("in all graveyards":
  # every player's). A player's view has
  # only the size of an opponent's hand. "For each other artifact you control": times its
  # controller's permanents that are one now (`layer4/2`).
  defp per_card(%{per_card: {:tally, amount}} = static, game, a) do
    n = Doppelgang.Tally.count(only(game, &changes_types?/1), a, amount)
    %{static | power: static.power * n, toughness: static.toughness * n}
  end

  defp per_card(%{per_card: {:all_graveyards, types}} = static, game, _a) do
    n =
      for {_, player} <- game.players,
          o <- player.graveyard,
          types == :any or Enum.any?(types, &(&1 in o.card.types)),
          reduce: 0,
          do: (n -> n + 1)

    %{static | power: static.power * n, toughness: static.toughness * n}
  end

  # (208.2a: a power that's no number yet, of a card that defines it, counts 0 here.)
  defp per_card(%{per_card: :greatest_power_in_graveyards} = static, game, _a) do
    n =
      for {_, player} <- game.players,
          %{card: %{types: types} = card} = o <- player.graveyard,
          :creature in types,
          reduce: 0,
          do: (n -> max(n, elem(cda(game, o, {card.power || 0, card.toughness || 0}), 0)))

    %{static | power: static.power * n, toughness: static.toughness * n}
  end

  defp per_card(%{per_card: {:graveyards_of, k}} = static, game, _a) do
    n = Doppelgang.State.graveyards_of(game, k)
    %{static | power: static.power * n, toughness: static.toughness * n}
  end

  defp per_card(%{per_card: {:graveyard_matching, filters}} = static, game, a) do
    n =
      Enum.count(game.players[a.controller].graveyard, fn o ->
        Enum.all?(filters, &Doppelgang.Target.card_holds?(o.card, &1))
      end)

    %{static | power: static.power * n, toughness: static.toughness * n}
  end

  defp per_card(%{per_card: {zone, types}} = static, game, a) do
    n =
      case Map.fetch!(game.players[a.controller], zone) do
        n when is_integer(n) ->
          n

        cards ->
          Enum.count(cards, &(types == :any or Enum.any?(types, fn t -> t in &1.card.types end)))
      end

    # "For every seven cards": one for each whole seven.
    n = div(n, Map.get(static, :per_every, 1))

    %{static | power: static.power * n, toughness: static.toughness * n}
  end

  # "Where X is your speed", "your life total".
  defp per_card(%{per_player: stat} = static, game, a) do
    n = Map.get(game.players[a.controller], stat) || 0
    %{static | power: static.power * n, toughness: static.toughness * n}
  end

  # "Where X is the greatest mana value among other artifacts you control" (202.3: asked of what
  # changes types alone, as asking for every effect would ask for this one again).
  defp per_card(%{per_greatest_value: requirement} = static, game, a) do
    game = only(game, &changes_types?/1)

    n =
      for o <- game.battlefield,
          Doppelgang.Target.matches?(game, o, requirement, a.controller, a.id),
          reduce: 0,
          do: (most -> max(most, Doppelgang.Target.mana_value(game, o)))

    %{static | power: static.power * n, toughness: static.toughness * n}
  end

  # "For each Aura and Equipment attached to ~", of what others get.
  defp per_card(%{per_permanent: {:attached_to_source, subtypes}} = static, game, a) do
    n =
      Enum.count(
        game.battlefield,
        &(&1.attached_to == a.id and Enum.any?(subtypes, fn t -> t in &1.card.subtypes end))
      )

    %{static | power: static.power * n, toughness: static.toughness * n}
  end

  defp per_card(%{per_permanent: {type, whose}} = static, game, a) do
    n =
      count_kind(
        game,
        type,
        &(&1.controller == a.controller and (whose == :all or &1.id != a.id))
      )

    %{static | power: static.power * n, toughness: static.toughness * n}
  end

  # "For each creature that entered the battlefield under your control this turn".
  defp per_card(%{per_happened: events} = static, game, a) do
    # Whether what entered was a creature is asked of what changes types alone (layer 4): asking
    # for every effect would ask for this one again, for ever.
    n = Doppelgang.Triggers.happened(only(game, &changes_types?/1), events, a.controller, a.id)
    %{static | power: static.power * n, toughness: static.toughness * n}
  end

  # "For each color among permanents you control".
  defp per_card(%{per_permanent: {:colours, :all, :any}} = static, game, a) do
    n = colours_among(game, a.controller)
    %{static | power: static.power * n, toughness: static.toughness * n}
  end

  # "For each color among Allies you control" (only the layers of types and of colours are asked).
  defp per_card(%{per_permanent: {:colours, :any, {:subtype, _} = kind}} = static, game, a) do
    changes = type_changes(game)
    coloured = only(game, &sets_colours?/1)

    n =
      for(
        o <- game.battlefield,
        o.controller == a.controller and kind?(layer4(changes, o), kind),
        colour <- colours(coloured, o),
        uniq: true,
        do: colour
      )
      |> length()

    %{static | power: static.power * n, toughness: static.toughness * n}
  end

  # "For each color among other legendary permanents you control", by their own colours.
  defp per_card(%{per_permanent: {:colours, :other, filter}} = static, game, a) do
    n =
      for(
        o <- game.battlefield,
        o.controller == a.controller and o.id != a.id and filter?(game, filter, o),
        colour <- Card.colours(o.card),
        uniq: true,
        do: colour
      )
      |> length()

    %{static | power: static.power * n, toughness: static.toughness * n}
  end

  # "For each other modified creature you control": those of the type that have a filter too.
  defp per_card(%{per_permanent: {type, whose, filter}} = static, game, a) do
    n =
      count_kind(
        game,
        type,
        &(&1.controller == a.controller and (whose == :all or &1.id != a.id) and
            filter?(game, filter, &1))
      )

    %{static | power: static.power * n, toughness: static.toughness * n}
  end

  # "For each other creature on the battlefield named ~" (201.2, by what they're printed as or copy).
  defp per_card(%{per_named_alike: true} = static, game, a) do
    name = printed_name(a)

    n =
      count_kind(
        game,
        :creature,
        &(&1.id != a.id and not &1.card.face_down and printed_name(&1) == name)
      )

    %{static | power: static.power * n, toughness: static.toughness * n}
  end

  defp per_card(static, _game, _a), do: static

  # "Gets +1/+1 for each Aura and Equipment attached to it": times what's attached to the
  # permanent it gets it.
  # 105.2: "for each of its colors" (613: layer 5 is before this one).
  defp per_attached(%{per_attached: :colours} = static, game, o) do
    n = length(colours(only(game, &sets_colours?/1), o))
    %{static | power: static.power * n, toughness: static.toughness * n}
  end

  # "For each +1/+1 counter on it."
  defp per_attached(%{per_attached: {:counters, kind}} = static, _game, o) do
    n =
      if kind == :any,
        do: o.counters |> Map.values() |> Enum.sum(),
        else: Map.get(o.counters, kind, 0)

    %{static | power: static.power * n, toughness: static.toughness * n}
  end

  defp per_attached(%{per_attached: subtypes} = static, game, o) do
    n =
      Enum.count(
        game.battlefield,
        &(&1.attached_to == o.id and Enum.any?(subtypes, fn t -> t in &1.card.subtypes end))
      )

    %{static | power: static.power * n, toughness: static.toughness * n}
  end

  defp per_attached(static, _game, _o), do: static

  # "Gets +1/+1 for each of its creature types, to a maximum of 10" (205.3m; only the layer of
  # types is asked).
  defp per_creature_type(%{per_creature_type: most} = static, game, o) do
    {_types, subtypes} = layer4(type_changes(game), o)
    n = min(Enum.count(subtypes, &Doppelgang.Oracle.Words.creature_type?/1), most)
    %{static | power: static.power * n, toughness: static.toughness * n}
  end

  defp per_creature_type(static, _game, _o), do: static

  # "Each nontoken creature you control gets +1/+1 for each other creature you control with the
  # same name as that creature". 708.2a: a face-down creature has no name.
  defp per_namesake(%{per_namesake: true} = static, game, a, o) do
    n =
      if o.card.face_down do
        0
      else
        name_of = names(game)
        name = name_of.(o)

        # (Names first: hardly any match, and what is a creature is the dearer question.)
        Enum.count(
          game.battlefield,
          &(&1.id != o.id and &1.controller == a.controller and not &1.card.face_down and
              name_of.(&1) == name and type_creature?(game, &1))
        )
      end

    %{static | power: static.power * n, toughness: static.toughness * n}
  end

  defp per_namesake(static, _game, _a, _o), do: static

  # Names as a static ability sees them that asks for names: only those that give names are asked for them, or they
  # would ask each other forever. Mostly nothing gives any, and what's printed is the name.
  defp names(game) do
    naming =
      for %{card: %{static: static, statics: statics}} = a <- static_sources(game),
          Enum.any?([static | statics], &names?/1),
          do: a

    if naming == [] and not Enum.any?(game.effects, &names?/1) do
      &printed_name/1
    else
      named = Map.merge(game, %{statics: naming, layered: naming != []})
      &name(named, &1)
    end
  end

  defp names?(effect), do: is_map(effect) and is_map_key(effect, :name)

  # 607.2a: "As long as a card exiled with ~ has flying, equipped creature has flying. The same
  # is true for ... hexproof, ... protection": the keywords of those kinds the cards have, any
  # hexproof (702.11d) or protection ability among them.
  defp keywords_of(%{keywords_of: {:exiled_with_source, kinds}} = static, game, a) do
    keywords =
      for o <- Doppelgang.Target.exiled_with(game, a.id),
          k <- o.card.keywords,
          keyword_kind(k) in kinds,
          uniq: true,
          do: k

    %{static | keywords: static.keywords ++ keywords}
  end

  defp keywords_of(static, _game, _a), do: static

  defp keyword_kind({:protection, _}), do: :protection
  defp keyword_kind({:hexproof_from, _}), do: :hexproof
  defp keyword_kind(keyword), do: keyword

  # 305.6: a basic land type gives a land its mana ability, one it has already if it's of that
  # type by its card.
  # The type it was given as it entered ("~ is the chosen type"): that and no other (305.7).
  defp new_land_types(%{land_type: :chosen} = static, %{chosen_type: type}) do
    case Card.land_type_colour(type) do
      nil ->
        static

      colour ->
        mana = %{kind: :mana, cost: [:tap], add: %{colour => 1}}
        Map.merge(static, %{set_subtypes: [type], abilities: [mana]})
    end
  end

  # 205.1b: "~ is the chosen type in addition to its other types", a creature type chosen as it
  # entered.
  defp new_land_types(%{creature_type: :chosen} = static, %{chosen_type: type})
       when is_atom(type) and type != nil,
       do: Map.put(static, :add_subtypes, [type])

  defp new_land_types(%{land_type: type, abilities: _} = static, o) do
    if type in o.card.subtypes, do: %{static | abilities: []}, else: static
  end

  defp new_land_types(static, _o), do: static

  # (The type chosen is the one `a`, whose static ability it is, has chosen, for others too.)
  defp land_types(static, a, o) do
    case static do
      %{creature_type: :chosen} -> new_land_types(static, a)
      %{land_type: :chosen} -> new_land_types(static, a)
      _ -> new_land_types(static, o)
    end
  end

  defp chosen_land_type(%{land_type: :chosen} = static, a), do: new_land_types(static, a)
  defp chosen_land_type(%{creature_type: :chosen} = static, a), do: new_land_types(static, a)
  defp chosen_land_type(static, _a), do: static

  # How many permanents of a kind there are of those that `counts?`, by the types layer 4 makes
  # them.
  defp count_kind(game, kind, counts?) do
    changes = type_changes(game)
    Enum.count(game.battlefield, &(counts?.(&1) and kind?(layer4(changes, &1), kind)))
  end

  # "For each Forest you control" is a subtype, "for each artifact" a card type.
  defp kind?({_types, subtypes}, {:subtype, subtype}), do: subtype in subtypes
  defp kind?(is, {:or, kinds}), do: Enum.any?(kinds, &kind?(is, &1))
  defp kind?({types, _subtypes}, kinds) when is_list(kinds), do: Enum.any?(kinds, &(&1 in types))
  defp kind?({types, _subtypes}, type), do: type in types

  # The static abilities of `a` that apply to `o`, before those of others: an Aura's or
  # Equipment's on what it's attached to (while its condition, if any, holds), and those of its
  # own.
  defp statics(game, %Object{card: card} = a, o, others) do
    others =
      if card.statics == [], do: others, else: own_statics(card.statics, game, a, o, others)

    case card.static do
      %{} = static when a.attached_to == o.id ->
        if condition_holds?(game, Map.get(static, :condition), a.controller, o) and
             not static_lost?(game, a, static),
           do: [applied(static, game, a, o) | others],
           else: others

      _ ->
        others
    end
  end

  defp own_statics([], _game, _a, _o, others), do: others

  defp own_statics([static | rest], game, a, o, others) do
    others = own_statics(rest, game, a, o, others)

    if affects?(game, a, static.affects, o) and
         condition_holds?(
           game,
           static.condition,
           a.controller,
           if(static.affects == :attached and not of_host?(static.condition), do: o, else: a)
         ) and not static_lost?(game, a, static),
       do: [static |> applied(game, a, o) |> land_types(a, o) |> abilities_of(game, a) | others],
       else: others
  end

  # What an Aura or Equipment says of its host by being attached to it, not of itself.
  defp of_host?({:not, condition}), do: of_host?(condition)
  defp of_host?({:attached_to, _}), do: true
  defp of_host?(_condition), do: false

  # "As long as you control an artifact, ~ has menace" asks what the permanents are, which asks
  # what static abilities apply to them: to tell whether one does, types are those of layer 4
  # (613.1d, before what it gives), and the other abilities that ask about permanents are left
  # out, or they would ask each other forever.
  defp condition_holds?(_game, nil, _player, _object), do: true

  defp condition_holds?(%{conditioning: true} = game, condition, player, object),
    do: not asks_permanents?(condition) and Condition.holds?(game, condition, player, object)

  defp condition_holds?(game, condition, player, object) do
    game = if asks_permanents?(condition), do: Map.put(game, :conditioning, true), else: game
    Condition.holds?(game, condition, player, object)
  end

  # Whether a condition names permanents by a requirement (`{:control, {:permanent, filters}}`).
  # (Or of the permanent itself: "~ can't be blocked as long as its power is 1 or less".)
  defp asks_permanents?({:source_is, {:fits, _}}), do: true

  # What happened this turn is told by looking at every event of it, those that ask what the
  # permanents they're about are (damage to a creature) among them.
  defp asks_permanents?({kind, _, _}) when kind in [:happened, :last_turn], do: true

  defp asks_permanents?({kind, filters})
       when kind in [:permanent, :creature] and is_list(filters),
       do: true

  defp asks_permanents?(condition) when is_tuple(condition),
    do: condition |> Tuple.to_list() |> Enum.any?(&asks_permanents?/1)

  defp asks_permanents?(conditions) when is_list(conditions),
    do: Enum.any?(conditions, &asks_permanents?/1)

  defp asks_permanents?(_condition), do: false

  # The same for each of several counts, together.
  defp applied(%{several: statics} = said, game, a, o) do
    counted = for static <- statics, do: applied(static, game, a, o)
    sum = fn key -> counted |> Enum.map(&Map.get(&1, key, 0)) |> Enum.sum() end

    said
    |> Map.delete(:several)
    |> Map.merge(hd(counted))
    |> Map.merge(%{power: sum.(:power), toughness: sum.(:toughness)})
  end

  defp applied(static, game, a, o) do
    static
    |> per_counter(a)
    |> per_card(game, a)
    |> chosen_colours(a)
    |> chosen_protection(a)
    |> per_attached(game, o)
    |> per_creature_type(game, o)
    |> per_namesake(game, a, o)
    |> base_amount(game, a)
    |> keywords_of(game, a)
    |> their_sources(a)
    |> Map.merge(%{from: a.id, timestamp: since(a)})
  end

  # 109.5: "enchanted creature can't be the target of spells or abilities your opponents control":
  # the opponents of who controls the permanent that says so, whoever's creature it is.
  defp their_sources(%{keywords: [_ | _] = keywords} = static, a) do
    %{
      static
      | keywords:
          Enum.map(keywords, fn
            {:not_targeted_by, %{theirs: true} = what} ->
              {:not_targeted_by, %{what | theirs: {:not, a.controller}}}

            keyword ->
              keyword
          end)
    }
  end

  defp their_sources(static, _a), do: static

  # 105.3: "enchanted land is the chosen color", the one chosen as it entered.
  defp chosen_colours(%{colours: :chosen} = static, %{colour: nil}),
    do: Map.delete(static, :colours)

  defp chosen_colours(%{colours: :chosen} = static, %{colour: c}), do: %{static | colours: [c]}

  # 702.16: "has protection from the chosen color".
  defp chosen_colours(%{keywords: [_ | _] = keywords} = static, a) do
    if {:protection, {:colour, :chosen}} in keywords do
      others = keywords -- [{:protection, {:colour, :chosen}}]
      chosen = if a.colour, do: [{:protection, {:colour, a.colour}}], else: []
      %{static | keywords: chosen ++ others}
    else
      static
    end
  end

  defp chosen_colours(static, _a), do: static

  # "Protection from the chosen color".
  defp chosen_protection(%{protection_from: :chosen} = static, %{colour: c}) when c != nil,
    do:
      Map.update(
        static,
        :keywords,
        [{:protection, {:colour, c}}],
        &[{:protection, {:colour, c}} | &1]
      )

  defp chosen_protection(static, _a), do: static

  # 613.7a, 613.7e: when what a permanent's static abilities do has its timestamp from: as it
  # entered, or became attached.
  defp since(%{attached_at: nil, id: id}), do: id
  defp since(%{attached_at: at}), do: at

  # 607.2a: "have all activated abilities of all creature cards exiled with ~": of the cards
  # it exiled that are still in exile, in the order they were, so that each keeps its place
  # among the permanent's abilities (its index says whether it was activated this turn).
  defp abilities_of(%{abilities_of: {:exiled_with_source, type}} = static, game, a) do
    ids = for {_owner, id} <- Map.get(game.exiled_by, a.id, %{cards: []}).cards, do: id

    cards =
      for {_, player} <- game.players,
          o <- player.exile,
          o.id in ids and (type in [:any, :once_each_turn] or type in o.card.types),
          do: o

    abilities = cards |> Enum.sort_by(& &1.id) |> Enum.flat_map(&Card.abilities(&1.card))

    abilities =
      if type == :once_each_turn,
        do: Enum.map(abilities, &Map.put(&1, :once_each_turn, true)),
        else: abilities

    Map.put(static, :abilities, abilities)
  end

  # "All activated abilities of all Elf cards in your graveyard."
  defp abilities_of(%{abilities_of: {:your_graveyard, filters}} = static, game, a) do
    abilities =
      for o <- game.players[a.controller].graveyard,
          Enum.all?(filters, &Doppelgang.Target.card_holds?(o.card, &1)),
          ability <- Card.abilities(o.card),
          do: ability

    Map.put(static, :abilities, abilities)
  end

  # "All activated and triggered abilities of the last chosen card", while it's still in exile.
  defp abilities_of(%{abilities_of: :chosen_card} = static, game, %{chosen_type: {:card, id}}) do
    card =
      Enum.find_value(game.players, fn {_, player} ->
        Enum.find_value(player.exile, &(&1.id == id && &1.card))
      end)

    if card,
      do: Map.merge(static, %{abilities: Card.abilities(card), triggers: card.triggers}),
      else: static
  end

  defp abilities_of(static, _game, _a), do: static

  # 114.4: an emblem's static ability affects what its player controls, now or later.
  # (What such an emblem gives isn't seen in what it's given to, as `affects?/4` has it of permanents.)
  defp emblem_affects?(game, %{emblem: %{controller: p, affects: {:matching, _} = affects}}, o) do
    matching? = &match?(%{emblem: %{affects: {:matching, _}}}, &1)
    game = %{game | effects: Enum.reject(game.effects, matching?)}
    affects?(game, %{controller: p, id: nil}, affects, o)
  end

  defp emblem_affects?(game, %{emblem: %{controller: p, affects: affects}}, o),
    do: affects?(game, %{id: nil, controller: p, attached_to: nil}, affects, o)

  defp emblem_affects?(_game, _effect, _o), do: false

  defp affects?(_game, a, :self, o), do: a.id == o.id
  defp affects?(_game, a, :attached, o), do: a.attached_to == o.id
  # 702.95: a soulbond creature and the one it's paired with.
  defp affects?(_game, a, :pair, o), do: a.id == o.id or a.paired_with == o.id
  # Every card, spell and permanent (`paint/1`).
  defp affects?(_game, _a, :everything, _o), do: false
  # (`Doppelgang.State.repaint/1`.)
  defp affects?(_game, _a, :creatures_elsewhere, _o), do: false

  # "Planeswalkers you control have ...": by printed card type.
  defp affects?(_game, a, {:your_type, type}, o),
    do: o.controller == a.controller and type in o.card.types

  # "Each land is a Swamp in addition to its other land types": whoever controls it.
  defp affects?(_game, _a, {:all_type, type}, o), do: type in o.card.types

  # "Vehicles you control have menace": by printed subtype.
  defp affects?(_game, a, {:your_subtype, subtype}, o),
    do: o.controller == a.controller and subtype in o.card.subtypes

  # "Other artifact creatures you control get +1/+0", "other Wolves and Werewolves you
  # control": by printed types and subtypes (as `{:your_subtype, _}`), so that this doesn't
  # ask what statics make something. Creature types are on creatures and kindred cards
  # (205.3m), so a lord of a creature type affects its permanents, creatures or not.
  defp affects?(game, a, {:your_creatures, filters}, o),
    do:
      o.controller == a.controller and
        (List.keymember?(filters, :subtypes, 0) or type_creature?(game, o)) and
        Enum.all?(filters, &creature_filter?(game, a, &1, o))

  defp affects?(game, a, {:all_creatures, filters}, o),
    do:
      (List.keymember?(filters, :subtypes, 0) or type_creature?(game, o)) and
        Enum.all?(filters, &creature_filter?(game, a, &1, o))

  defp affects?(game, a, {:their_creatures, filters}, o),
    do:
      o.controller != a.controller and
        (List.keymember?(filters, :subtypes, 0) or type_creature?(game, o)) and
        Enum.all?(filters, &creature_filter?(game, a, &1, o))

  # "Other green creatures you control": what meets a requirement. Static abilities that ask so
  # themselves aren't asked, since that would ask this again.
  defp affects?(game, a, {:matching, requirement}, o),
    do: Doppelgang.Target.matches?(without_matchers(game), o, requirement, a.controller, a.id)

  defp affects?(game, a, {:your_permanents, filter}, o),
    do: o.controller == a.controller and filter?(game, filter, o)

  defp affects?(game, a, {:yours, filter}, o),
    do: o.controller == a.controller and type_creature?(game, o) and filter?(game, filter, o)

  @doc """
  613.8: whether something's a creature (layer 4) decides whether "creatures
  you control" abilities and an Aura's "as long as enchanted permanent is a
  creature" (layer 7) apply to it, so this looks only at what can change types:
  resolved effects, an Aura's static ability and its own (a Spacecraft's
  station), in timestamp order, never at what a static that depends on it would say.
  """
  def type_creature?(%{effects: [], layered: false}, %Object{card: card}),
    do: Card.creature?(card)

  def type_creature?(game, %Object{} = o),
    do: :creature in elem(layer4(type_changes(game), o), 0)

  @doc "The permanents that are creatures (`type_creature?/2`), found at once."
  def creatures(%{battlefield: battlefield} = game) do
    case type_changes(game) do
      changes when changes == %{} ->
        for %{card: %{types: types}} = o <- battlefield, :creature in types, do: o

      changes ->
        for %{card: card} = o <- battlefield,
            :creature in elem(Map.get(changes, o.id, {card.types, nil}), 0),
            do: o
    end
  end

  # Its card types and subtypes in layer 4, with the game's `type_changes/1`.
  defp layer4(changes, %{card: card} = o),
    do: Map.get(changes, o.id, {card.types, card.subtypes})

  # The permanents something changes the types of, asked about every permanent for every mana
  # ability that counts creatures: finding it anew each time took seconds for a decision on a
  # board of 150. The last answer is kept in the process, as in `Mana`.
  defp type_changes(%{conditioning: true} = game),
    do: game |> Map.delete(:conditioning) |> type_changes()

  defp type_changes(%{effects: [], layered: false}), do: %{}

  defp type_changes(%{types_changed: false, effects: effects} = game) do
    # Without a static ability that may ask about the whole game, it's all in these two.
    if Enum.any?(effects, &changes_types?/1),
      do:
        remembered(:effects_type_changes, {game.battlefield, effects}, fn ->
          compute_type_changes(game)
        end),
      else: %{}
  end

  defp type_changes(game),
    do: answered(game, :type_changes, nil, fn -> compute_type_changes(game) end)

  defp compute_type_changes(%{effects: effects} = game) do
    resolved = Enum.filter(effects, &changes_types?/1)

    statics =
      for %{card: card} = a <- static_sources(game),
          static <- [card.static && Map.put(card.static, :affects, :attached) | card.statics],
          static = chosen_land_type(static, a),
          changes_types?(static),
          do: {a, static}

    if resolved == [] and statics == [] do
      %{}
    else
      for %{card: card} = o <- game.battlefield,
          statics != [] or Enum.any?(resolved, &(&1.object == o.id)),
          changes = type_changes_on(game, resolved, statics, o),
          changes != [],
          into: %{},
          do: {o.id, {apply_types(changes, card.types), apply_subtypes(changes, card.subtypes)}}
    end
  end

  @doc "Whether one of these permanents (`static_sources/1`) changes what types something has."
  def types_changed?(sources) do
    Enum.any?(sources, fn %{card: card} ->
      changes_types?(card.static) or
        Enum.any?(card.statics, &(is_map_key(&1, :land_type) or changes_types?(&1)))
    end)
  end

  # In timestamp order, those that apply to `o`. A static ability whose condition is what's a
  # creature isn't asked, since that would ask this again.
  # 613.8: one that applies to "creatures you control" depends on whatever decides, in this
  # layer, whether `o` is one, so it waits for the last of those and applies just after it
  # (613.8b), to what's a creature by then: also by another static ability (an Aura's, its own).
  defp type_changes_on(game, resolved, statics, o) do
    resolved = Enum.filter(resolved, &(&1.object == o.id))

    statics =
      for {a, static} <- statics,
          changes_types_of?(a, static.affects, o),
          Map.get(static, :condition) != :creature,
          changes_now?(game, Map.get(static, :condition), a.controller, o),
          do: Map.put(static, :timestamp, since(a))

    # 613.8: "all Swamps are creatures" applies to what the others make a Swamp: after them.
    {by_subtype, statics} = Enum.split_with(statics, &(subtype_asked(&1.affects) != nil))
    changes = type_changes_by(statics, resolved, o)

    case by_subtype do
      [] ->
        changes

      _ ->
        Enum.reduce(Enum.sort_by(by_subtype, & &1.timestamp), changes, fn static, changes ->
          if subtype_asked(static.affects) in apply_subtypes(changes, o.card.subtypes),
            do: changes ++ [static],
            else: changes
        end)
    end
  end

  defp subtype_asked({:matching, {:permanent, filters}}) when is_list(filters),
    do: Enum.find_value(filters, &with({:subtype, subtype} <- &1, do: subtype, else: (_ -> nil)))

  defp subtype_asked({:matching, {:creature, filters}}) when is_list(filters),
    do: subtype_asked({:matching, {:permanent, filters}})

  defp subtype_asked(_affects), do: nil

  defp type_changes_by(statics, resolved, o) do
    case statics do
      [] ->
        resolved

      _ ->
        kinds = [:your_creatures, :all_creatures, :their_creatures]

        {dependent, others} =
          Enum.split_with(statics, &(is_tuple(&1.affects) and elem(&1.affects, 0) in kinds))

        dependent
        |> Enum.sort_by(& &1.timestamp)
        |> Enum.reduce(
          Enum.sort_by(others ++ resolved, &Map.get(&1, :timestamp, 0)),
          &after_dependencies(&1, &2, o.card.types)
        )
    end
  end

  # `static`, for creatures, put where it applies among `effects`: at its timestamp, or just
  # after the last later effect that makes `o` a creature or no creature. Left out if `o` is
  # no creature there.
  defp after_dependencies(static, effects, types) do
    {_, steps} =
      Enum.reduce(effects, {types, []}, fn e, {types, steps} ->
        now = apply_types([e], types)
        {now, [{e, :creature in now, :creature in now != :creature in types} | steps]}
      end)

    steps = Enum.reverse(steps)

    late = fn {e, _, decides?} ->
      decides? and Map.get(e, :timestamp, 0) > static.timestamp
    end

    before =
      case Enum.find_index(Enum.reverse(steps), late) do
        nil ->
          Enum.count(steps, fn {e, _, _} -> Map.get(e, :timestamp, 0) <= static.timestamp end)

        i ->
          length(steps) - i
      end

    creature? =
      case before do
        0 -> :creature in types
        n -> steps |> Enum.at(n - 1) |> elem(1)
      end

    if creature?, do: List.insert_at(effects, before, static), else: effects
  end

  # What changes types while a condition about permanents holds ("as long as you control an
  # artifact, ~ is a creature") goes by the types they have by themselves.
  defp changes_now?(game, condition, player, object) do
    game =
      if asks_permanents?(condition),
        do: Map.merge(game, %{effects: [], statics: [], layered: false}),
        else: game

    Condition.holds?(game, condition, player, object)
  end

  defp changes_types?(nil), do: false
  defp changes_types?(%{set_types: _}), do: true
  defp changes_types?(%{add_types: _}), do: true
  defp changes_types?(%{remove_types: _}), do: true
  defp changes_types?(%{set_subtypes: _}), do: true
  defp changes_types?(%{add_subtypes: _}), do: true
  defp changes_types?(%{no_creature_types: _}), do: true
  defp changes_types?(%{no_land_types: _}), do: true
  defp changes_types?(%{all_land_types: _}), do: true
  defp changes_types?(%{all_creature_types: _}), do: true
  defp changes_types?(_), do: false

  # "Nontoken creatures you control are Forest lands": whether it's a creature is asked where
  # the ability applies (`after_dependencies/3`).
  defp changes_types_of?(a, {:your_creatures, filters}, o) do
    a.controller == o.controller and
      Enum.all?(filters, fn
        :nontoken -> not o.token
        # "Vehicle creatures you control": by what's printed, as below.
        {:subtypes, subtypes} -> Enum.any?(subtypes, &(&1 in o.card.subtypes))
        _ -> false
      end)
  end

  # "All creatures", "creatures your opponents control".
  defp changes_types_of?(a, {:all_creatures, filters}, o),
    do: changes_types_of?(%{a | controller: o.controller}, {:your_creatures, filters}, o)

  defp changes_types_of?(a, {:their_creatures, filters}, o),
    do:
      a.controller != o.controller and
        changes_types_of?(a, {:all_creatures, filters}, o)

  defp changes_types_of?(a, {kind, {:counter, counter}}, o)
       when kind in [:yours, :your_permanents],
       do: a.controller == o.controller and Map.get(o.counters, counter, 0) > 0

  defp changes_types_of?(a, :attached, o), do: a.attached_to == o.id
  defp changes_types_of?(a, :self, o), do: a.id == o.id
  defp changes_types_of?(_a, {:all_type, type}, o), do: type in o.card.types

  # "Nontoken artifacts you control are lands", "nonbasic lands are Mountains": by what's printed,
  # as asking for the types an effect gives would ask this again.
  defp changes_types_of?(a, {:matching, {:permanent, filters}}, o) do
    Enum.all?(filters, fn
      {:types, types} -> Enum.any?(types, &(&1 in o.card.types))
      {:controller, whose} -> whose == :you == (a.controller == o.controller)
      # (By the types the others make it, `type_changes_on/4`.)
      {:subtype, _} -> true
      {:not_type, type} -> type not in o.card.types
      {:supertype, supertype} -> supertype in o.card.supertypes
      {:not_supertype, supertype} -> supertype not in o.card.supertypes
      :nontoken -> not o.token
      :another -> a.id != o.id
      :host_of_source -> a.attached_to == o.id
      _ -> false
    end)
  end

  defp changes_types_of?(_a, _affects, _o), do: false

  defp creature_filter?(_game, a, :another, o), do: a.id != o.id
  # 614.12: the type or colour the source chose as it entered.
  defp creature_filter?(game, a, :chosen_type, o),
    do:
      a.chosen_type in o.card.subtypes or a.chosen_type in elem(layer4(type_changes(game), o), 1)

  defp creature_filter?(_game, a, :chosen_colour, o), do: a.colour in Card.colours(o.card)
  defp creature_filter?(_game, _a, :tapped, o), do: o.tapped
  defp creature_filter?(_game, _a, :untapped, o), do: not o.tapped
  defp creature_filter?(game, _a, :attacking, o), do: o.id in game.attackers
  defp creature_filter?(game, _a, :equipped, o), do: equipped?(game, o)

  # 303.4: with an Aura on it, or one of the source's controller's.
  defp creature_filter?(game, _a, :enchanted, o),
    do: Enum.any?(game.battlefield, &(&1.attached_to == o.id and :aura in &1.card.subtypes))

  defp creature_filter?(game, a, {:enchanted_by, :you}, o) do
    Enum.any?(
      game.battlefield,
      &(&1.attached_to == o.id and &1.controller == a.controller and :aura in &1.card.subtypes)
    )
  end

  defp creature_filter?(game, _a, :modified, o), do: modified?(game, o)
  defp creature_filter?(_game, _a, :token, o), do: o.token
  defp creature_filter?(_game, _a, :nontoken, o), do: not o.token
  defp creature_filter?(game, _a, {:supertype, s}, o), do: s in supertypes(game, o)
  # By the types layer 4 makes it: a card an effect made an artifact is one.
  defp creature_filter?(game, _a, {:type, type}, o),
    do: type in o.card.types or type in elem(layer4(type_changes(game), o), 0)

  # "Creatures you control with flying": its keywords now, printed or gained (613.8). Static
  # abilities that ask this themselves aren't asked, since that would ask this again.
  defp creature_filter?(game, _a, {:with, keyword}, o),
    do: has?(without_keyword_askers(game), o, keyword)

  defp creature_filter?(game, _a, {:subtypes, subtypes}, o),
    do: Enum.any?(subtypes, &(&1 in elem(layer4(type_changes(game), o), 1)))

  defp without_keyword_askers(game) do
    sources = static_sources(game)

    statics =
      remembered(:without_keyword_askers, sources, fn ->
        for %{card: card} = a <- sources do
          %{a | card: %{card | statics: Enum.reject(card.statics, &asks_keyword?/1)}}
        end
      end)

    Map.put(game, :statics, statics)
  end

  defp without_matchers(game) do
    sources = static_sources(game)

    statics =
      remembered(:without_matchers, sources, fn ->
        for %{card: card} = a <- sources do
          statics = Enum.reject(card.statics, &match?(%{affects: {:matching, _}}, &1))
          %{a | card: %{card | statics: statics}}
        end
      end)

    Map.put(game, :statics, statics)
  end

  defp asks_keyword?(%{affects: {_, filters}}) when is_list(filters),
    do: List.keymember?(filters, :with, 0)

  defp asks_keyword?(_), do: false

  defp filter?(_game, nil, _o), do: true
  defp filter?(_game, {:counter, :any}, o), do: map_size(o.counters) > 0
  defp filter?(_game, {:counter, kind}, o), do: Map.get(o.counters, kind, 0) > 0

  defp filter?(_game, {:supertype, supertype}, o), do: supertype in o.card.supertypes
  defp filter?(game, :modified, o), do: modified?(game, o)
  defp filter?(_game, :token, o), do: o.token
  defp filter?(game, :equipped, o), do: equipped?(game, o)

  @doc """
  700.9: a modified permanent has a counter on it, is equipped (whoever controls the
  Equipment), or is enchanted by an Aura its controller controls.
  """
  def modified?(game, %Object{} = o) do
    Enum.any?(o.counters, fn {_, n} -> n > 0 end) or
      modified_by?(game.battlefield, o.id, o.controller)
  end

  @doc "301.5: whether an Equipment is attached to the permanent."
  def equipped?(game, %Object{id: id}),
    do: Enum.any?(game.battlefield, &(&1.attached_to == id and :equipment in &1.card.subtypes))

  # Asked of every creature again and again: a plain walk is several times faster than `Enum.any?/2`.
  defp modified_by?([%{attached_to: id} = a | rest], id, controller) do
    :equipment in a.card.subtypes or
      (a.controller == controller and Card.attachment?(a.card)) or
      modified_by?(rest, id, controller)
  end

  defp modified_by?([_ | rest], id, controller), do: modified_by?(rest, id, controller)
  defp modified_by?([], _id, _controller), do: false

  @doc """
  613.1f: the battlefield, the permanents that lost all abilities without the ones their cards
  give them: for what a card says other than in `static`, `statics`, `triggers`, `abilities`
  and `keywords` ("your opponents can't cast spells during your turn").
  """
  def in_force(%{battlefield: battlefield, effects: [], layered: false}), do: battlefield

  def in_force(%{battlefield: battlefield, effects: [], abilities_taken: false}),
    do: battlefield

  def in_force(%{battlefield: battlefield} = game) do
    if abilities_taken_now?(game) do
      key = {battlefield, game.effects}

      remembered(:in_force, key, fn ->
        for o <- battlefield,
            do:
              if(source_lost?(game, o), do: %{o | card: Card.without_abilities(o.card)}, else: o)
      end)
    else
      battlefield
    end
  end

  # What a card may say that's asked about in `saying/2`.
  @sayings ~w(ways_given ability_cost_reductions any_colour_for attackers_barred blockers_barred cast_from_top cast_for choose_colour choose_type
              controls_host entering_silent max_hand_size opponents_hand_size others_enter_choosing
              others_enter_untapped silent_combat cast_limit exhaust_again spells_are untapping
              dying_exiled power_up_again damage_to_counters
              equip_at_instant exile_casting extra_land_plays face_down first_equip_free flash_for
              free_casts graveyard_casting graveyard_dredge graveyard_escape graveyard_exiled graveyard_retrace graveyard_scavenge
              hand_cards_have lands_from_graveyard lands_from_library_top looks_at_top plot_for_less plots_from_top mana_extra
              opponents_cant_cast opponents_cast_as_sorcery others_enter_tapped others_enter_with
              player_has prevents replacements spell_costs
              spells_have spells_uncounterable
              top_revealed graveyard_beam equipped_for_less triggers_again uncast_exiled)a
  @silent Map.take(%Card{}, @sayings)

  @doc """
  Whether a spell on the stack has `keyword` (`:cant_be_countered`, `:split_second`): its own, or
  as a permanent of its controller's says ("creature spells you control can't be countered").
  """
  def spell_has?(game, %Object{} = spell, keyword) do
    # (114.4: an emblem's.)
    # "The next spell you cast this turn has improvise."
    keyword in spell.card.keywords or
      Enum.any?(game.players[spell.controller].has, fn
        {:spells_are, {filters, ^keyword}} ->
          Doppelgang.Target.spell?(spell, filters, spell.controller, game)

        _ ->
          false
      end) or
      Enum.any?(game.effects, fn
        %{next_spell_has: ^keyword, player: p} -> p == spell.controller
        _ -> false
      end) or
      (keyword == :cant_be_countered and
         Enum.any?(saying(game, :player_has), fn o ->
           Enum.any?(o.card.player_has, fn
             {:everyone, {:spells_uncountered, filters}} ->
               Doppelgang.Target.spell?(spell, filters, spell.controller, game)

             _ ->
               false
           end)
         end)) or
      Enum.any?(saying(game, :spells_are), fn o ->
        o.controller == spell.controller and
          Enum.any?(o.card.spells_are, fn {filters, k} ->
            k == keyword and Doppelgang.Target.spell?(spell, filters, spell.controller, game)
          end)
      end)
  end

  @doc """
  The most of these permanents that have a creature type in common ("the greatest number of
  creatures you control that have a creature type in common").
  """
  def most_sharing_type(game, permanents) do
    permanents
    |> Enum.flat_map(fn o ->
      o
      |> then(&subtypes(game, &1))
      |> Enum.uniq()
      |> Enum.filter(&Doppelgang.Oracle.Words.creature_type?/1)
    end)
    |> Enum.frequencies()
    |> Map.values()
    |> Enum.max(fn -> 0 end)
  end

  @doc """
  The permanents whose card says something in this field of `Doppelgang.Card` (`in_force/1`). What
  permanents let players do is asked again and again for each decision, mostly of a board with
  none that says anything about it: the answers for the last board are kept in the process.
  """
  def saying(game, field) do
    # What it says only while a condition holds (`Card.while`).
    case said(game, field) do
      [] ->
        []

      saying ->
        Enum.filter(saying, fn o ->
          case o.card.while do
            %{^field => condition} -> Condition.holds?(game, condition, o.controller, o)
            _ -> true
          end
        end)
    end
  end

  defp said(%{speaking: []}, _field), do: []

  defp said(game, field) do
    battlefield = in_force(game)

    known =
      case Process.get(:saying) do
        {^battlefield, known} -> known
        _ -> %{}
      end

    case known do
      %{^field => saying} ->
        saying

      _ ->
        # (One not among `@sayings` raises.)
        silent = Map.fetch!(@silent, field)
        speaking = Map.get(known, :speaking) || speakers(game, battlefield)
        saying = Enum.filter(speaking, &(Map.fetch!(&1.card, field) != silent))
        known = Map.merge(known, %{:speaking => speaking, field => saying})
        Process.put(:saying, {battlefield, known})
        saying
    end
  end

  @doc "The permanents that may have something to say, whether or not they've lost their abilities."
  def speakers(%{speaking: []}), do: []

  def speakers(%{battlefield: battlefield} = game),
    do: remembered(:speakers, battlefield, fn -> speakers(game, battlefield) end)

  defp speakers(%{speaking: ids}, battlefield) when is_list(ids),
    do: Enum.filter(battlefield, &(&1.id in ids))

  defp speakers(_game, battlefield), do: Enum.filter(battlefield, &speaks?(&1.card))

  @doc """
  The ids of the permanents whose card says something asked about in `saying/2`, has a state
  trigger (603.8), a mana ability with a rider (106.6) or a face to cast while it's prepared.
  """
  def speaking(battlefield), do: for(o <- battlefield, speaks?(o.card), do: o.id)

  defp speaks?(card) do
    not silent?(card) or match?({:prepare, _}, card.spell_face) or
      Enum.any?(card.triggers, &match?(%{when: {:state, _}}, &1)) or rider?(card)
  end

  @doc "106.6: whether a card has a mana ability whose mana may be spent on some things only, or does more."
  def rider?(%{abilities: abilities}),
    do: Enum.any?(abilities, &(is_map_key(&1, :spend_only) or is_map_key(&1, :rider)))

  # Whether it says none of these: all at once.
  defp silent?(unquote({:%{}, [], Map.to_list(@silent)})), do: true
  defp silent?(_card), do: false

  # The answer to question `key` (about the object `about`) in this game, kept in the process for the last @games games
  # asked about: more than one, as a question may ask others of the game without some of its static abilities
  # (`without_matchers/1`), each in turn with those of the whole game.
  @games 4
  @answers {__MODULE__, :answers}
  defp answered(game, key, about, fun) do
    games = Process.get(@answers, [])

    case answer(games, game, key) do
      {^about, value} ->
        value

      _ ->
        value = fun.()
        # (Finding it may have asked, and kept, others.)
        {answers, others} = answers(Process.get(@answers, []), game, [])
        answers = Map.put(answers, key, {about, value})
        Process.put(@answers, [{game, answers} | Enum.take(others, @games - 1)])
        value
    end
  end

  defp answer([{game, answers} | _], game, key), do: Map.get(answers, key)
  defp answer([_ | rest], game, key), do: answer(rest, game, key)
  defp answer([], _game, _key), do: nil

  defp answers([{game, answers} | rest], game, seen), do: {answers, Enum.reverse(seen, rest)}
  defp answers([other | rest], game, seen), do: answers(rest, game, [other | seen])
  defp answers([], _game, seen), do: {%{}, Enum.reverse(seen)}

  # The value for this key, if that's what was asked last; else it's worked out.
  defp remembered(name, key, fun) do
    case Process.get(name) do
      {^key, value} ->
        value

      _ ->
        value = fun.()
        Process.put(name, {key, value})
        value
    end
  end

  @doc "Whether one of these permanents (`static_sources/1`) takes another's abilities away."
  def abilities_taken?(sources),
    do: Enum.any?(sources, &match?(%{card: %{static: %{loses_abilities: true}}}, &1))

  # Only Auras and effects from resolution take abilities away (`State.put_battlefield/2` keeps
  # whether an Aura does).
  defp abilities_taken_now?(%{effects: effects} = game) do
    by_permanent? =
      case game do
        %{abilities_taken: false} -> false
        _ -> abilities_taken?(static_sources(game))
      end

    by_permanent? or Enum.any?(effects, &is_map_key(&1, :loses_abilities))
  end

  # A permanent that lost its abilities has no static abilities either, so this doesn't look at
  # statics.
  # 613.6: an effect that starts to apply before abilities are taken away (layer 6) goes on
  # applying: one that changes types (layer 4) or colours (layer 5), and whatever else it does.
  @before_layer6 [
                   :set_types,
                   :add_types,
                   :set_subtypes,
                   :add_subtypes,
                   :all_creature_types,
                   :no_creature_types,
                   :no_land_types,
                   :all_land_types
                 ] ++
                   [:land_type, :colours, :add_colours]

  defp static_lost?(game, a, static),
    do: source_lost?(game, a) and not Enum.any?(@before_layer6, &is_map_key(static, &1))

  defp source_lost?(%{effects: [], abilities_taken: false}, _a), do: false

  defp source_lost?(game, a) do
    abilities_taken_now?(game) and
      (Enum.any?(static_sources(game), fn b ->
         b.attached_to == a.id and match?(%{loses_abilities: true}, b.card.static)
       end) or
         Enum.any?(game.effects, &(&1.object == a.id and Map.get(&1, :loses_abilities, false))))
  end
end
