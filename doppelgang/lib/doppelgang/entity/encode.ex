defmodule Doppelgang.Entity.Encode do
  @moduledoc """
  A decision as numbers a set network can read, without hand-picked aggregates and without
  card names: every object a player can see is a row, and each legal option is a row too.

  `position/3` gives, for a player's `Doppelgang.View` and a `Doppelgang.Decision`:

    * entities: one row per visible object, in this order: the player's hand, their
      permanents, the opponent's permanents, the stack, each graveyard (the most recent
      cards, compact), exile, the companions outside the game, the top cards of their library they know, and the objects the
      decision itself offers (a search's finds, a dig's cards). A row is the card's static
      features read from its parsed rules (`static/1`: types, colours, mana value, printed
      size, keywords, the mechanics `Doppelgang.Mechanics` finds in its terms, subtypes,
      how many abilities of each kind) followed by its state in the game (`state/…`:
      zone, controller, tapped, summoning sick, can attack or block now, current against
      printed power and toughness, keywords now, counters, damage, attachments, whether an
      effect is on it, whether it is named by a legal option, whether its mana value is
      affordable, on the stack whom it targets);
    * a global row: life, hand and library sizes, mana in the pool and from untapped
      sources by colour, the step, the turn, whose it is, the kind of decision, ...;
    * options: each legal option is its type (kind of decision, tag, and the atoms in it,
      hashed to one of `type_buckets/0` ids), up to three entities it names (indices into
      the rows above, 0 for none), and a few numbers (`extras/0`), the last one being
      whether the rules agent would choose it (`hint`).

  The opponent's hand is never in a view, so it cannot be in a row: only its size is in
  the global row. Nothing here reads a card's name except to cache its static features.
  """

  alias Doppelgang.{Card, Characteristics, Mechanics, Object}

  @types [:artifact, :creature, :enchantment, :instant, :land, :planeswalker, :sorcery, :battle]
  @keywords [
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
    :vigilance,
    :defender,
    :flash,
    :ward,
    :shroud,
    :fear,
    :intimidate,
    :prowess,
    :infect,
    :wither,
    :undying,
    :persist,
    :cycling
  ]
  @colours [:W, :U, :B, :R, :G]
  @zones [:battlefield, :hand, :stack, :graveyard, :exile, :choice, :library, :hidden]
  @mech_buckets 64
  @kw_hash 16
  @sub_buckets 16
  @step_buckets 16
  @kind_buckets 64
  @type_buckets 1024
  @max_entities 95
  @max_actions 96
  @extras 6

  @doc "Number of hashed ids an option's type is one of."
  def type_buckets, do: @type_buckets

  @doc "Numbers carried by each option besides its type and entities."
  def extras, do: @extras

  @doc "The most entities and options a position may have; beyond that the agent defers to the rules."
  def limits, do: {@max_entities, @max_actions}

  @static_size 8 + 1 + 7 + 1 + 3 + 1 + length(@keywords) + @kw_hash + @mech_buckets + @sub_buckets +
                 8

  @doc "Width of a card's static features."
  def static_size, do: @static_size

  @dynamic_size length(@zones) + 28 + length(@keywords) + @kw_hash

  @doc "Width of an entity row."
  def entity_size, do: @static_size + @dynamic_size

  @global_size 12 + 6 + 6 + 6 + @step_buckets + @kind_buckets + 8

  @doc "Width of the global row."
  def global_size, do: @global_size

  ## Cards

  @doc "A card's static features as a list of floats (`static_size/0`), cached by card name."
  def static(%Card{name: name} = card) do
    key = {__MODULE__, :static, name}

    case :persistent_term.get(key, nil) do
      nil ->
        features = compute_static(card)
        if is_binary(name), do: :persistent_term.put(key, features)
        features

      features ->
        features
    end
  end

  defp compute_static(card) do
    types = for t <- @types, do: flag(t in card.types)
    legendary = flag(:legendary in card.supertypes)
    colours = Card.colours(card)
    cols = for c <- @colours, do: flag(c in colours)
    mv = Card.mana_value(card)
    pt = is_integer(card.power) and is_integer(card.toughness)
    num = fn n -> if is_integer(n), do: clamp(n / 6), else: 0.0 end

    kws =
      Enum.map(@keywords, &flag(&1 in card.keywords)) ++
        hashed(card.keywords -- @keywords, @kw_hash)

    mech =
      try do
        card
        |> Mechanics.features()
        |> Enum.reject(fn {{k, _}, _} -> k in [:colour, :type, :mv] end)
        |> Enum.reduce(List.duplicate(0.0, @mech_buckets), fn {k, v}, acc ->
          i = :erlang.phash2(k, @mech_buckets)
          List.update_at(acc, i, &max(&1, v * 1.0))
        end)
      rescue
        _ -> List.duplicate(0.0, @mech_buckets)
      end

    mana = for(a <- card.abilities, a[:kind] == :mana, do: a)
    produced = mana |> Enum.flat_map(&Map.keys(&1.add)) |> Enum.uniq()
    activated = Enum.count(card.abilities, &(&1[:kind] != :mana))
    spell = card.spell

    effects =
      case spell do
        %{effects: e} when is_list(e) -> length(e)
        _ -> 0
      end

    targets =
      case spell do
        %{targets: [_ | _]} -> 1.0
        _ -> 0.0
      end

    types ++
      [legendary] ++
      cols ++
      [flag(colours == []), flag(length(colours) > 1)] ++
      [clamp(mv / 6), num.(card.power), num.(card.toughness), flag(pt)] ++
      [num.(card.loyalty)] ++
      kws ++
      mech ++
      hashed(card.subtypes, @sub_buckets) ++
      [
        clamp(activated / 3),
        clamp(length(card.triggers) / 3),
        clamp(length(card.statics) / 3),
        clamp(effects / 3),
        targets,
        flag(card.spell_face != nil or card.back != nil or card.modal_face != nil),
        flag(
          card.flashback != nil or card.kicker != nil or card.escape != nil or
            card.alternative_costs != []
        ),
        clamp(length(produced) / 3) + 0.0 * length(mana)
      ]
  end

  defp hashed(items, buckets) do
    set = MapSet.new(items, &:erlang.phash2(&1, buckets))
    for i <- 0..(buckets - 1), do: flag(MapSet.member?(set, i))
  end

  defp flag(true), do: 1.0
  defp flag(_), do: 0.0
  defp clamp(x), do: x |> max(-2.0) |> min(2.0) |> Kernel.*(1.0)

  ## A position

  @doc """
  The position of `decision` as seen in `view`: `%{n:, ids:, entities:, global:, a:, types:,
  refs:, extras:}` where `entities` is `n` rows of `entity_size/0` 32-bit floats (a binary),
  `global` one row, and the options (`a` of them, in the decision's order) are `types` (ids),
  `refs` (three entity indices each, 1-based, 0 for none) and `extras` (`extras/0` floats
  each, a binary). `hint` is the option the rules agent would choose (or nil).
  """
  def position(view, decision, hint \\ nil) do
    me = view.player
    opp = Enum.find(view.order, &(&1 != me))
    options = decision.options
    named = named_ids(options)
    mana = mana_available(view, me)

    attached =
      Enum.frequencies(for o <- view.battlefield, o.attached_to != nil, do: o.attached_to)

    lookup = Map.new(view.battlefield, &{&1.id, &1})

    ctx = %{
      view: view,
      me: me,
      named: named,
      attached: attached,
      avail: mana.total,
      lookup: lookup
    }

    mine_bf = Enum.filter(view.battlefield, &(&1.controller == me))
    their_bf = Enum.filter(view.battlefield, &(&1.controller != me))
    {mine_bf, their_bf} = {keep(mine_bf, named, 36), keep(their_bf, named, 30)}
    mine_gy = Enum.take(view.players[me].graveyard, 8)
    their_gy = Enum.take(view.players[opp].graveyard, 8)
    exile = Enum.take(view.players[me].exile, 4)
    their_exile = Enum.take(view.players[opp].exile, 3)

    groups = [
      {:hand, view.hand},
      {:battlefield, mine_bf},
      {:battlefield, their_bf},
      {:stack, view.stack},
      {:graveyard, mine_gy},
      {:graveyard, their_gy},
      {:exile, exile},
      {:exile, their_exile},
      # Outside the game (702.139a): in none of the zones a saved network knows.
      {:companion, view.players[me].companion},
      {:companion, view.players[opp].companion},
      {:library, view.library_top},
      {:choice, context_objects(decision.context)}
    ]

    {rows, _seen} =
      Enum.reduce(groups, {[], MapSet.new()}, fn {zone, objects}, {acc, seen} ->
        Enum.reduce(objects, {acc, seen}, fn
          %Object{id: id} = o, {acc, seen} ->
            if MapSet.member?(seen, {id, zone}) or length(acc) >= @max_entities,
              do: {acc, seen},
              else: {[{o, zone} | acc], MapSet.put(seen, {id, zone})}

          _, state ->
            state
        end)
      end)

    rows = Enum.reverse(rows)

    index =
      rows
      |> Enum.with_index(1)
      |> Enum.reduce(%{}, fn {{o, _}, i}, m -> Map.put_new(m, o.id, i) end)

    entities =
      for {o, zone} <- rows, into: <<>> do
        pack(static(o.card) ++ state(ctx, o, zone))
      end

    acts = Enum.map(options, &action(&1, index, me, hint))

    %{
      n: length(rows),
      ids: Enum.map(rows, fn {o, _} -> o.id end),
      entities: entities,
      global: pack(global(view, decision, me, opp, mana)),
      opp_hand: view.players[opp].hand,
      a: length(acts),
      types: Enum.map(acts, &elem(&1, 0)),
      refs: Enum.map(acts, &elem(&1, 1)),
      extras: for({_, _, x} <- acts, into: <<>>, do: pack(x))
    }
  end

  @doc "`position` with the rules' hint taken off every option (the first number of each)."
  def without_hint(%{extras: extras} = position) do
    width = @extras * 4

    stripped =
      for <<row::binary-size(width) <- extras>>, into: <<>> do
        <<_::binary-size(4), rest::binary>> = row
        <<0.0::float-32-native, rest::binary>>
      end

    %{position | extras: stripped}
  end

  @doc """
  `position` with a row for each card the opponent may hold (at most seven): the features a
  belief (`Doppelgang.Entity.Belief`) expects a card of their hand to have, a vector of
  `static_size/0` numbers, in a hidden-hand row. The opponent's real cards are never here.
  """
  def add_hidden(%{opp_hand: hand} = position, belief) do
    k = min(hand, 7)
    zone = for z <- @zones, do: flag(z == :hidden)
    dyn = zone ++ List.duplicate(0.0, @dynamic_size - length(@zones))
    row = pack(belief ++ dyn)
    %{position | entities: position.entities <> :binary.copy(row, k), n: position.n + k}
  end

  defp pack(list), do: for(x <- list, into: <<>>, do: <<x * 1.0::float-32-native>>)

  # Permanents an option names come first, so a cut keeps them.
  defp keep(objects, named, n) do
    {a, b} = Enum.split_with(objects, &MapSet.member?(named, &1.id))
    Enum.take(a ++ b, n)
  end

  defp context_objects(context) when is_map(context) do
    context
    |> Map.values()
    |> Enum.flat_map(fn
      %Object{} = o -> [o]
      list when is_list(list) -> Enum.filter(list, &match?(%Object{}, &1))
      _ -> []
    end)
  end

  defp context_objects(_), do: []

  ## Entity state

  defp state(ctx, %Object{} = o, zone) do
    %{view: view, me: me} = ctx
    card = o.card
    on_bf? = zone == :battlefield
    creature? = on_bf? and Characteristics.creature?(view, o)

    {power, toughness} =
      if on_bf? and creature?, do: Characteristics.power_toughness(view, o), else: {0, 0}

    printed_p = if is_integer(card.power), do: card.power, else: 0
    printed_t = if is_integer(card.toughness), do: card.toughness, else: 0
    kws = if on_bf?, do: Characteristics.keywords(view, o), else: card.keywords
    mods = on_bf? and Characteristics.effects_on(view, o) != []
    haste? = :haste in kws
    ready? = creature? and not o.tapped and (not o.summoning_sick or haste?)
    counters = o.counters || %{}
    p1p1 = Map.get(counters, :p1p1, 0)
    other = counters |> Map.drop([:p1p1]) |> Map.values() |> Enum.sum()
    attacking = o.id in List.wrap(view.attackers)

    blocking =
      Enum.any?(view.blocks, fn
        {b, _} -> b == o.id
        _ -> false
      end)

    blocked =
      Enum.any?(view.blocks, fn
        {_, a} -> a == o.id
        _ -> false
      end)

    att_mine =
      case o.attached_to && ctx.lookup[o.attached_to] do
        %Object{controller: c} -> flag(c == me)
        _ -> 0.0
      end

    {t_mine, t_theirs, _} = stack_targets(ctx, o)

    entered = if is_integer(o.entered), do: clamp((view.turn - o.entered) / 8), else: 0.0

    zone_flags = for z <- @zones, do: flag(z == zone)

    zone_flags ++
      [
        flag(o.controller == me),
        flag(o.owner == me),
        flag(o.tapped),
        flag(o.summoning_sick),
        flag(ready?),
        flag(ready? and zone == :battlefield and o.controller == me),
        flag(o.token),
        flag(attacking),
        flag(blocking),
        flag(blocked),
        clamp(o.damage / max(toughness, 1)),
        clamp(power / 6),
        clamp(toughness / 6),
        clamp((power - printed_p) / 4),
        clamp((toughness - printed_t) / 4),
        clamp(p1p1 / 4),
        clamp(other / 4),
        flag(o.attached_to != nil),
        clamp(Map.get(ctx.attached, o.id, 0) / 3),
        att_mine,
        flag(mods),
        flag(MapSet.member?(ctx.named, o.id)),
        flag(zone == :hand and Card.mana_value(card) <= ctx.avail),
        flag(o.ability != nil),
        clamp((o.x || 0) / 5),
        clamp(t_mine / 2),
        flag(t_theirs > 0),
        entered
      ] ++
      Enum.map(@keywords, &flag(&1 in kws)) ++
      hashed(kws -- @keywords, @kw_hash)
  end

  # Whom a spell or ability on the stack targets: (mine, theirs, count).
  defp stack_targets(%{view: view, me: me, lookup: lookup}, %Object{targets: targets}) do
    ids =
      targets
      |> List.wrap()
      |> Enum.flat_map(fn
        {:permanent, id} -> [{:permanent, id}]
        {:player, p} -> [{:player, p}]
        {:spell, id} -> [{:spell, id}]
        _ -> []
      end)

    mine =
      Enum.count(ids, fn
        {:player, p} -> p == me
        {:permanent, id} -> match?(%Object{controller: ^me}, lookup[id])
        {:spell, id} -> Enum.any?(view.stack, &(&1.id == id and &1.controller == me))
      end)

    {mine, length(ids) - mine, length(ids)}
  end

  ## Global

  defp mana_available(view, me) do
    pool = view.mana || %{}

    sources =
      for o <- view.battlefield,
          o.controller == me,
          not o.tapped,
          a <- o.card.abilities,
          a[:kind] == :mana,
          do: a.add

    by =
      for c <- @colours do
        Enum.count(sources, &Map.has_key?(&1, c)) + Map.get(pool, c, 0)
      end

    total = length(sources) + (pool |> Map.values() |> Enum.filter(&is_integer/1) |> Enum.sum())
    %{total: total, by: by, pool: for(c <- @colours ++ [:C], do: Map.get(pool, c, 0))}
  end

  defp global(view, decision, me, opp, mana) do
    mine = view.players[me]
    theirs = view.players[opp]

    creatures = fn p ->
      Enum.count(view.battlefield, &(&1.controller == p and Characteristics.creature?(view, &1)))
    end

    lands = fn p ->
      Enum.count(view.battlefield, &(&1.controller == p and Card.land?(&1.card)))
    end

    base = [
      clamp(mine.life / 20),
      clamp(theirs.life / 20),
      clamp(mine.hand / 7),
      clamp(theirs.hand / 7),
      clamp(mine.library / 40),
      clamp(theirs.library / 40),
      clamp(length(mine.graveyard) / 20),
      clamp(length(theirs.graveyard) / 20),
      clamp(view.turn / 20),
      flag(view.active == me),
      flag(view.priority == me),
      flag(view.stack == [])
    ]

    extra = [
      clamp(creatures.(me) / 8),
      clamp(creatures.(opp) / 8),
      clamp(lands.(me) / 8),
      clamp(lands.(opp) / 8),
      clamp((mine.lands_played || 0) / 2),
      clamp(length(List.wrap(view.attackers)) / 5)
    ]

    pools = Enum.map(mana.pool, &clamp(&1 / 5)) |> then(&Enum.take(&1, 6))
    unt = Enum.map(mana.by, &clamp(&1 / 5)) ++ [clamp(mana.total / 8)]

    base ++
      extra ++
      pools ++
      Enum.take(unt, 6) ++
      one_hot(view.step, @step_buckets) ++
      one_hot(decision.kind, @kind_buckets) ++
      [
        clamp((mine.energy || 0) / 5),
        clamp((theirs.energy || 0) / 5),
        flag(view.monarch == me),
        flag(view.monarch == opp),
        clamp(length(view.stack) / 5),
        clamp(length(view.blocks) / 5),
        clamp(mine.mulligans / 3),
        clamp(length(decision.options) / 20)
      ]
  end

  defp one_hot(x, n) do
    i = :erlang.phash2(x, n)
    for j <- 0..(n - 1), do: flag(i == j)
  end

  ## Options

  @id_tags [
    :play_land,
    :cast,
    :flashback,
    :play_land_back,
    :play_exiled_land,
    :play_library_land,
    :play_graveyard_land,
    :begin,
    :bottom,
    :attack,
    :block,
    :choose,
    :keep,
    :discard,
    :search,
    :take,
    :untap,
    :bottom_order,
    :pile,
    :give,
    :put,
    :put_back,
    :vote,
    :copy,
    :tap,
    :remove_counter,
    :sacrifice,
    :activate,
    :activate_in_hand,
    :activate_in_graveyard,
    :cast_with,
    :target,
    :assign,
    :dredge,
    :trigger_first_id,
    :reveal_companion,
    :take_companion
  ]

  # Ids an option names.
  defp named_ids(options) do
    options |> Enum.flat_map(&parse(&1).ids) |> MapSet.new()
  end

  # The kind of an option, the entity ids it names and the numbers it carries.
  defp parse(option) when is_atom(option), do: %{key: [option], ids: [], nums: [], me: nil}

  defp parse(option) when is_tuple(option) do
    [tag | rest] = Tuple.to_list(option)

    Enum.reduce(Enum.with_index(rest, 1), %{key: [tag], ids: [], nums: [], me: nil}, fn
      {e, i}, acc -> part(tag, i, e, acc)
    end)
    |> then(&%{&1 | ids: Enum.reverse(&1.ids), nums: Enum.reverse(&1.nums)})
  end

  defp parse(_), do: %{key: [:other], ids: [], nums: [], me: nil}

  defp part(_tag, _i, {:player, p}, acc), do: %{acc | key: [:player | acc.key], me: p}

  defp part(_tag, _i, {kind, id}, acc) when kind in [:permanent, :spell] and is_integer(id),
    do: %{acc | key: [kind | acc.key], ids: [id | acc.ids]}

  defp part(_tag, _i, e, acc) when is_atom(e) and e != nil, do: %{acc | key: [e | acc.key]}

  defp part(tag, i, e, acc) when is_integer(e) do
    if tag in @id_tags and (i == 1 or (i == 2 and tag in [:block, :attack])),
      do: %{acc | ids: [e | acc.ids]},
      else: %{acc | nums: [e | acc.nums]}
  end

  defp part(:modes, _i, list, acc) when is_list(list),
    do: %{acc | nums: Enum.reverse(Enum.filter(list, &is_integer/1)) ++ acc.nums}

  defp part(_tag, _i, list, acc) when is_list(list) do
    Enum.reduce(list, acc, fn
      id, a when is_integer(id) ->
        %{a | ids: [id | a.ids]}

      {id, n}, a when is_integer(id) and is_integer(n) ->
        %{a | ids: [id | a.ids], nums: [n | a.nums]}

      {k, id}, a when is_atom(k) and is_integer(id) ->
        %{a | key: [k | a.key], ids: [id | a.ids]}

      _, a ->
        a
    end)
  end

  defp part(_tag, _i, {k, id}, acc) when is_atom(k) and is_integer(id),
    do: %{acc | key: [k | acc.key], ids: [id | acc.ids]}

  # How a card is cast: `{basis, way}` (`Doppelgang.Casting.options/2`).
  defp part(:cast_with, _i, {basis, way}, acc) when is_atom(basis) and is_atom(way),
    do: %{acc | key: [way, basis | acc.key]}

  defp part(_tag, _i, _e, acc), do: acc

  defp action(option, index, me, hint) do
    %{key: key, ids: ids, nums: nums, me: who} = parse(option)
    type = :erlang.phash2(Enum.reverse(key), @type_buckets)

    refs =
      ids
      |> Enum.map(&Map.get(index, &1, 0))
      |> Enum.take(3)
      |> then(&(&1 ++ List.duplicate(0, 3 - length(&1))))

    first = List.first(nums)
    second = Enum.at(nums, 1)

    extras = [
      flag(hint != nil and option == hint),
      if(first, do: clamp(first / 10), else: 0.0),
      if(second, do: clamp(second / 10), else: 0.0),
      clamp((length(ids) + length(nums)) / 5),
      if(who == nil, do: 0.0, else: if(who == me, do: 1.0, else: -1.0)),
      flag(option == :done)
    ]

    {type, refs, extras}
  end
end
