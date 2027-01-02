defmodule Doppelgang.Objects do
  @moduledoc """
  Every object of a game one by one, as the networks read it: what its card says, what it is now after all effects, what
  it can do and still lacks for it, and what it can become. Each object is a row of facts, a fact a key (a term) and a
  number. No total, no formula, no card's name.

  A key is hashed to one of `width/0` places, so nothing here lists what there is: a field added to
  `Doppelgang.Object`, `Doppelgang.Player` or `Doppelgang.State`, or a term added to the parser, is read from the day it
  exists. What is *not* read is listed with its reason (`unread/0`), and `test/doppelgang/objects_test.exs` changes every field
  in turn to see whether a row changes.

  A row has two parts, both lists of `{place, number}` packed in 4 bytes each: the card's (`card/1`, worked out once
  a card) and the object's now. `position/2` gives all rows of a position, `option/4` those of an option besides: what it
  names, what it sends away, who asks, and the option itself. Every row belongs to a group (`groups/0`): a side and a zone.
  Players and the state have rows of their own.

  Only what the player may see is told apart: the cards of the opponent's library and the unknown ones of their hand
  are one pile (decklists are open), and so which of them is in their hand changes nothing.

  Rows for play are `{group, times, hash, card's part, part now}`; `pack/1` makes one binary of them to learn from, in which
  a card is its hash. `card_of/1` and `cards_in/1` give the cards' parts back.
  """

  alias Doppelgang.{Card, Characteristics, Knowledge, Object, State, Steps, Terms, Traits, Worth}
  alias Doppelgang.Agents.Option

  # Places for the state of things and, after them, for what cards say.
  @now 2048
  @width 8192
  # To be raised when the same facts come to have other keys: rows kept from before are then left out.
  @version 2

  @groups ~w(my_battlefield their_battlefield my_hand their_hand my_graveyard their_graveyard my_exile their_exile
             my_stack their_stack my_unseen their_unseen my_outside their_outside me them table
             named more away asker option)a
  @numbers @groups |> Enum.with_index() |> Map.new()
  # What a row counts for in its group's sum: about one over how many there are, so that sums are of one size.
  @scales [0.2, 0.2, 0.3, 0.5, 0.1, 0.1, 0.2, 0.2, 1.0, 1.0, 0.04, 0.04, 1.0, 1.0] ++
            [1.0, 1.0, 1.0, 1.0, 0.5, 0.5, 1.0, 1.0]
  @of_position 17

  def width, do: @width
  def version, do: @version
  @doc "The groups, in order; the first #{@of_position} are a position's."
  def groups, do: @groups
  def groups(:position), do: Enum.take(@groups, @of_position)
  def groups(:option), do: @groups
  @doc "What the rows of each group are multiplied by, in `groups/0`'s order."
  def scales, do: @scales

  ## What is left out, and why

  @object_unread %{
    id: "a number without meaning; what refers to it is read as the thing it is (relations)",
    card: "read as the card's part of the row",
    owner: "read as whose it is beside its controller's side",
    controller: "the row's group",
    targets: "read as relations",
    attached_to: "read as a relation",
    ability: "read term by term",
    counters_at: "the order of timestamps (613.7): its effect is in the characteristics",
    attached_at: "as counters_at",
    entered_moment: "a running number that only tells apart what came at once",
    copied_over: "the card it will be again: read as what it becomes",
    merged: "the cards under it: their abilities are in its card",
    one_of: "a running number of the permission; how many are left is read",
    spliced: "ids of cards; what they add is in the spell's effects"
  }
  @state_unread %{
    players: "rows of their own",
    battlefield: "rows of their own",
    stack: "rows of their own",
    effects: "read at the objects they are on; the others in the table's row",
    events: "what happened this turn and the last, by kind and side",
    last_known: "what left the battlefield this turn: in the events",
    phased_out: "rows of their own, outside",
    order: "who sits where, read as who began",
    rng: "random numbers",
    result: "the game is over",
    next_id: "a running number",
    moment: "a running number",
    event_count: "a running number",
    trigger_mark: "a running number",
    layered: "a cache",
    abilities_taken: "a cache",
    types_changed: "a cache",
    speaking: "a cache",
    statics: "a cache",
    retyped: "a cache",
    worths: "read for each object",
    environment: "a network belongs to one",
    minimum_deck: "a rule of the format",
    loop_log: "engine bookkeeping between two looks",
    loop_resolutions: "engine bookkeeping between two looks",
    seen: "read as cards known to be in a hand",
    helping: "engine bookkeeping within one action",
    spending_on: "engine bookkeeping within one action",
    casting_from: "engine bookkeeping within one action",
    token_choice: "engine bookkeeping within one action",
    dealt_back: "engine bookkeeping within one action",
    on_top_for_now: "engine bookkeeping within one action",
    hiding: "engine bookkeeping within one action",
    miracle: "asked at once: the choice names the card",
    exiled_by: "read at the permanent that exiled",
    restarted: "engine bookkeeping within one action",
    most_turns: "read as the turns left"
  }
  @player_unread %{
    id: "the row's group",
    library: "its size here, its cards as the unseen pile",
    hand: "its size here, its cards as rows",
    graveyard: "its size here, its cards as rows",
    exile: "its size here, its cards as rows",
    companion: "a row of its own",
    sideboard: "only what its owner may fetch matters, and the choice names it",
    brought_in: "names; the cards are rows",
    ring_bearer: "read at the creature",
    known_top: "its number, for its owner alone",
    known_mana: "the same mana by its source: the pool is read",
    won: "the game is over"
  }

  @doc "The fields no row reads as they are, `%{Object | State | Player => %{field => why}}`."
  def unread,
    do: %{Object => @object_unread, State => @state_unread, Doppelgang.Player => @player_unread}

  ## Facts

  # A list of `{key, number}` as a row's part: `from` and `size` say where its places are.
  defp row(facts, from, size) do
    for {key, n} <- facts, n != 0, into: <<>> do
      <<from + :erlang.phash2(key, size)::16-native, number(n)::float-16-native>>
    end
  end

  defp number(true), do: 1.0
  defp number(n) when n > 8, do: 8.0
  defp number(n) when n < -8, do: -8.0
  defp number(n), do: n * 1.0

  # A number as it is taken down: fives are about one.
  defp small(n), do: n / 5

  # Any value under `key`, whatever it is.
  defp facts(_key, value, acc) when value in [nil, %{}, []], do: acc
  defp facts(key, true, acc), do: [{key, 1} | acc]
  defp facts(key, false, acc), do: [{{key, :not}, 1} | acc]
  defp facts(key, 0, acc), do: [{{key, 0}, 1} | acc]
  defp facts(key, n, acc) when is_number(n), do: [{key, small(n)} | acc]
  defp facts(key, a, acc) when is_atom(a), do: [{{key, a}, 1} | acc]
  # A name says that there is one, and if it's a token's or a card's, what that is.
  defp facts(key, name, acc) when is_binary(name) do
    acc = [{{key, :named}, 1} | acc]
    if Card.known?(name), do: print({key, :one}, Card.get_any(name)) ++ acc, else: acc
  end

  defp facts(key, %Card{} = card, acc), do: print(key, card) ++ acc
  defp facts(key, %Object{card: card}, acc), do: print(key, card) ++ acc

  defp facts(key, %MapSet{} = set, acc), do: facts(key, MapSet.to_list(set), acc)

  defp facts(key, %{} = map, acc) do
    map
    |> plain()
    |> Enum.reduce(acc, fn
      {k, v}, acc when is_atom(k) -> facts({key, k}, v, acc)
      {k, v}, acc when is_tuple(k) -> facts({key, k}, v, acc)
      {_, v}, acc -> facts({key, :of}, v, acc)
    end)
  end

  defp facts(key, [_ | _] = list, acc) do
    if List.improper?(list),
      do: acc,
      else: Enum.reduce(list, [{{key, :many}, small(length(list))} | acc], &facts(key, &1, &2))
  end

  defp facts(key, tuple, acc) when is_tuple(tuple) do
    case Tuple.to_list(tuple) do
      [tag | rest] when is_atom(tag) ->
        acc = [{{key, tag}, 1} | acc]

        rest
        |> Enum.with_index()
        |> Enum.reduce(acc, fn {v, i}, acc -> facts({tag, i}, v, acc) end)

      parts ->
        parts
        |> Enum.with_index()
        |> Enum.reduce(acc, fn {v, i}, acc -> facts({key, i}, v, acc) end)
    end
  end

  defp facts(_key, _other, acc), do: acc

  defp plain(%_{} = struct), do: Map.from_struct(struct)
  defp plain(map), do: map

  ## What a card says

  # Text, names and what the engine keeps beside the rules; the other faces are read by what they are.
  @card_unread ~w(name text whole original was back spell_face modal_face face_down)a
  @default Map.from_struct(%Card{})

  @doc "The card's part of a row, with its hash: `{hash, part}`. Worked out once; no name goes into it."
  def card(%Card{name: name} = card) do
    kept = Process.get({__MODULE__, name}, [])

    case List.keyfind(kept, card, 0) do
      {_, hash, part} ->
        {hash, part}

      nil ->
        {hash, part} = found = card |> Map.put(:text, nil) |> looked_up(card)
        Process.put({__MODULE__, name}, Enum.take([{card, hash, part} | kept], 4))
        found
    end
  end

  defp looked_up(bare, card) do
    key = {__MODULE__, :card, :erlang.phash2(bare, 4_294_967_296), card.name}

    case :persistent_term.get(key, nil) do
      nil ->
        part = card |> card_facts() |> row(@now, @width - @now)
        hash = :erlang.phash2(part, 4_294_967_295) + 1
        remember(hash, part)
        :persistent_term.put(key, {hash, part})
        {hash, part}

      found ->
        found
    end
  end

  @doc "Facts that are no card's, `[{key, number}]`, as a row's part now: for rows made elsewhere (`Doppelgang.CardRows`)."
  def told(facts), do: row(facts, 0, @now)

  @doc "The facts a card's part is made of, `[{key, number}]`."
  def card_facts(%Card{} = card), do: own_facts(card) ++ other_faces(card)

  defp own_facts(card) do
    traits = Traits.of(card)

    # (What it fixes is looked up by name; its mana abilities say it.)
    named =
      for {name, n} <- Enum.zip(Traits.names(), traits.vector),
          n != 0 and name != "fixes",
          do: {{:is, name}, scaled(n)}

    terms = for {class, term} <- Terms.of(card), do: {{:uses, class, term}, 1}

    fields =
      for {field, value} <- Map.from_struct(card),
          field not in @card_unread,
          value != Map.fetch!(@default, field),
          reduce: [] do
        acc -> said(field, value, acc)
      end

    named ++
      print(:printed, card) ++
      for(c <- List.wrap(card.mana_cost), do: {{:pays, c}, 0.5}) ++
      terms ++ fields
  end

  defp scaled(1.0), do: 1
  defp scaled(n), do: small(n)

  # What every card shows at a glance, under `key`.
  defp print(key, card) do
    sizes =
      for {what, n} when is_integer(n) <- [
            power: card.power,
            toughness: card.toughness,
            loyalty: Map.get(card, :loyalty)
          ],
          do: {{key, what}, small(n)}

    sizes ++
      for(t <- List.wrap(card.types), do: {{key, :type, t}, 1}) ++
      for(t <- List.wrap(card.supertypes), do: {{key, :type, t}, 1}) ++
      for(t <- List.wrap(card.subtypes), do: {{key, :subtype, t}, 1}) ++
      for(c <- Card.colours(card), do: {{key, :colour, c}, 1}) ++
      for(k <- List.wrap(card.keywords), do: {{key, :keyword, head(k)}, 1})
  end

  # Another face says all that a card of its own would.
  defp other_faces(card) do
    for field <- [:back, :spell_face, :modal_face],
        face = face(Map.get(card, field)),
        {key, n} <- [
          {:there, 1},
          {:mana_value, small(Card.mana_value(face))}
          | own_facts(%{face | back: nil, spell_face: nil, modal_face: nil})
        ],
        do: {{{:face, field}, key}, n}
  end

  defp face({_, name}), do: face(name)

  defp face(name) when is_binary(name) do
    cond do
      Card.card?(name) or Card.face?(name) -> Card.get(name)
      Card.known?(name) -> Card.get_any(name)
      true -> nil
    end
  end

  defp face(_), do: nil

  defp head(k) when is_tuple(k), do: elem(k, 0)
  defp head(k), do: k

  # A parsed term: which term stands in which, with its numbers and words; of an ability also what starts or pays for
  # each thing it does.
  defp said(key, %Card{} = card, acc), do: print({key, :card}, card) ++ acc

  defp said(key, %{} = map, acc) when not is_struct(map) do
    acc =
      Enum.reduce(map, acc, fn {k, v}, acc -> if(k == :text, do: acc, else: said(k, v, acc)) end)

    does =
      for {:effect, term} <- Terms.instructions(List.wrap(map[:effects])), uniq: true, do: term

    starts = for k <- [:when, :cost, :condition, :if], h <- heads(map[k]), do: {k, h}
    links = for s <- starts, d <- does, do: {{:link, s, d}, 1}
    places = for d <- does, do: {{:under, key, d}, 1}
    links ++ places ++ acc
  end

  defp said(key, [_ | _] = list, acc) do
    if List.improper?(list), do: acc, else: Enum.reduce(list, acc, &said(key, &1, &2))
  end

  defp said(key, tuple, acc) when is_tuple(tuple) and tuple_size(tuple) > 0 do
    case Tuple.to_list(tuple) do
      [tag | rest] when is_atom(tag) ->
        rest
        |> Enum.with_index()
        |> Enum.reduce([{{:in, key, tag}, 1} | acc], fn {v, i}, acc -> said({tag, i}, v, acc) end)

      parts ->
        Enum.reduce(parts, acc, &said(key, &1, &2))
    end
  end

  defp said(key, value, acc), do: facts({:says, key}, value, acc)

  defp heads(nil), do: []
  defp heads(list) when is_list(list), do: list |> Enum.flat_map(&heads/1) |> Enum.uniq()
  defp heads(t) when is_tuple(t) and tuple_size(t) > 0 and is_atom(elem(t, 0)), do: [elem(t, 0)]
  defp heads(a) when is_atom(a), do: [a]
  defp heads(_), do: []

  ## Cards' parts by their hash

  defp remember(hash, part), do: :persistent_term.put({__MODULE__, :part, hash}, part)

  @doc "The card's part with this hash, or an empty one."
  def card_of(hash), do: :persistent_term.get({__MODULE__, :part, hash}, <<>>)

  @doc "The cards' parts packed rows (`pack/1`) speak of: `%{hash => part}`, to be kept with them in a file."
  def cards_in(packed),
    do: packed |> Doppelgang.Native.set_cards() |> Map.new(&{&1, card_of(&1)})

  @doc "Makes the cards' parts of a file (`cards_in/1`) known here."
  def know(cards) do
    for {hash, part} <- cards, card_of(hash) == <<>>, do: remember(hash, part)
    :ok
  end

  @doc "Rows as one binary: of each its group, how many there are, the card's hash and the part now."
  def pack(rows) do
    for {group, times, hash, _, now} <- rows, into: <<>> do
      <<group, times, div(byte_size(now), 4)::16-native, hash::32-native, now::binary>>
    end
  end

  ## A position

  @doc """
  The rows of the position `game` (a `Doppelgang.State` or a `Doppelgang.View`) as player `me` may see it.
  """
  def position(game, me) do
    ctx = context(game, me)
    board = for o <- game.battlefield, do: on_battlefield(ctx, o)
    stack = for o <- game.stack, do: on_stack(ctx, o)

    away =
      for {_, out} <- Map.get(game, :phased_out) || [],
          o <- out,
          do: elsewhere(ctx, :outside, o.controller, o)

    board ++
      stack ++
      away ++
      Enum.flat_map([me, ctx.them], &zones(ctx, &1)) ++
      [player(ctx, me), player(ctx, ctx.them), table(ctx)]
  end

  defp context(game, me) do
    them = Enum.find(Map.get(game, :order) || [0, 1], &(&1 != me))
    worth = Map.get(game, :worths, %{})

    %{
      game: game,
      me: me,
      them: them,
      worths: worth,
      lookup: Map.new(game.battlefield ++ game.stack, &{&1.id, &1}),
      said_of: game |> mentions() |> held(game, me),
      attached: Enum.group_by(Enum.filter(game.battlefield, & &1.attached_to), & &1.attached_to),
      aimed: aimed(game),
      effects: Enum.group_by(game.effects, &Map.get(&1, :object)),
      open: Map.new([me, them], &{&1, open(game, &1)}),
      main?: game.step in [:main1, :main2] and game.stack == [],
      began: if(game.order != [], do: hd(game.order))
    }
  end

  # What the lands and the like of `p` could pay now: how much, and each one's colours.
  defp open(game, p) do
    sources =
      for o <- game.battlefield,
          o.controller == p and not o.tapped,
          colours = makes(game, o),
          colours != [],
          do: colours

    pool = (game.players[p] || %{}) |> Map.get(:mana) |> Kernel.||(%{})

    floating =
      for {c, n} when is_integer(n) and n > 0 <- pool, do: List.duplicate(List.wrap(c), n)

    Enum.concat([sources | floating])
  end

  defp makes(game, o) do
    if o.summoning_sick and :creature in o.card.types and
         not Characteristics.has?(game, o, :haste) do
      []
    else
      for %{kind: :mana, add: %{} = add} <- o.card.abilities,
          c <- Map.keys(add),
          uniq: true,
          do: c
    end
  end

  @sides %{
    battlefield: {@numbers.my_battlefield, @numbers.their_battlefield},
    hand: {@numbers.my_hand, @numbers.their_hand},
    graveyard: {@numbers.my_graveyard, @numbers.their_graveyard},
    exile: {@numbers.my_exile, @numbers.their_exile},
    stack: {@numbers.my_stack, @numbers.their_stack},
    unseen: {@numbers.my_unseen, @numbers.their_unseen},
    outside: {@numbers.my_outside, @numbers.their_outside},
    player: {@numbers.me, @numbers.them}
  }
  defp group(%{me: me}, zone, p) do
    {mine, theirs} = Map.fetch!(@sides, zone)
    if p == me, do: mine, else: theirs
  end

  defp made(ctx, group, %{card: card, owner: owner}, now, times \\ 1) do
    {hash, part} = card(card)
    worth = Worth.over(ctx.worths[owner], card.name)

    now =
      if worth == 0,
        do: now,
        else: <<worth_at()::16-native, number(worth)::float-16-native, now::binary>>

    {group, times, hash, part, now}
  end

  @worth_at :erlang.phash2(:worth, @now)
  defp worth_at, do: @worth_at

  ## On the battlefield

  defp on_battlefield(ctx, o) do
    made(ctx, group(ctx, :battlefield, o.controller), o, now(ctx, o))
  end

  # Everything about a permanent now. (The fields by themselves are kept while the object is the same one.)
  defp now(ctx, o) do
    own =
      kept({:fields, o.id}, {o, ctx.game.turn, ctx.me}, fn -> row(fields(ctx, o), 0, @now) end)

    own <> row(standing(ctx, o), 0, @now)
  end

  defp kept(key, about, fun) do
    case Process.get({__MODULE__, key}) do
      {^about, value} ->
        value

      _ ->
        value = fun.()
        Process.put({__MODULE__, key}, {about, value})
        value
    end
  end

  # Turns are told as how long ago (or ahead) they are.
  @turns [:entered, :drawn, :moved]
  @object_default Map.from_struct(%Object{})
  @object_fields Map.keys(@object_default) -- Map.keys(@object_unread)

  # Every field of the object that isn't as it begins.
  defp fields(ctx, o) do
    base = if o.controller != o.owner and o.controller != nil, do: [{:anothers, 1}], else: []

    base =
      if match?({_, n} when is_integer(n), o.one_of),
        do: [{:one_of, small(elem(o.one_of, 1))} | base],
        else: base

    base = if o.merged, do: [{:merged, small(length(o.merged))} | base], else: base
    # (Its controller may look at what lies face down.)
    base =
      if o.card.face_down and o.controller == ctx.me,
        do: facts(:under, o.card.original, base),
        else: base

    base = if o.copied_over, do: facts(:was, o.copied_over, base), else: base

    Enum.reduce(@object_fields, base, fn field, acc ->
      case o do
        %{^field => value} ->
          if value == :erlang.map_get(field, @object_default),
            do: acc,
            else: field(ctx, o, field, value, acc)

        _ ->
          acc
      end
    end)
  end

  defp field(ctx, _o, field, turn, acc) when field in @turns and is_integer(turn) do
    ago = ctx.game.turn - turn
    [{{field, :ago}, small(ago)} | if(ago == 0, do: [{{field, :now}, 1} | acc], else: acc)]
  end

  defp field(ctx, _o, :may_cast, {how, turn}, acc) when is_integer(turn),
    do: [{{:may_cast, how}, 1}, {{:may_cast, :in}, small(turn - ctx.game.turn)} | acc]

  defp field(ctx, _o, :permission_used, {turn, used}, acc) when is_integer(turn),
    do: if(turn == ctx.game.turn, do: facts(:permission_used, used, acc), else: acc)

  # What was chosen in secret only its controller knows (`Doppelgang.View`).
  defp field(%{me: me}, %{secret: true, controller: p}, :chosen_type, _value, acc) when p != me,
    do: [{{:chosen_type, :secret}, 1} | acc]

  defp field(ctx, _o, field, id, acc)
       when field in [:chosen_permanent, :paired_with, :put_by] and is_integer(id),
       do: related(ctx, field, id, acc)

  defp field(ctx, _o, field, p, acc) when field in [:protector, :cast_by],
    do: [{{field, side(ctx, p)}, 1} | acc]

  defp field(ctx, _o, :seers, seers, acc),
    do: [{{:seers, if(ctx.me in seers, do: :me, else: :not_me)}, 1} | acc]

  defp field(_ctx, _o, field, value, acc), do: facts(field, value, acc)

  defp side(%{me: me}, me), do: :me
  defp side(_ctx, nil), do: :nobody
  defp side(_ctx, _p), do: :them

  # Another object this one has to do with: whose it is, what it is and how large.
  defp related(ctx, how, id, acc) do
    case ctx.lookup[id] do
      nil -> [{{how, :gone}, 1} | acc]
      o -> [{{how, side(ctx, o.controller)}, 1} | sized(ctx, how, o)] ++ acc
    end
  end

  defp sized(ctx, how, o) do
    types = for t <- o.card.types, do: {{how, :type, t}, 1}

    if Characteristics.creature?(ctx.game, o) do
      {power, toughness} = Characteristics.power_toughness(ctx.game, o)

      [{{how, :power}, small(power)}, {{how, :toughness}, small(toughness - o.damage)}] ++
        for(k <- Characteristics.keywords(ctx.game, o), do: {{how, :keyword, head(k)}, 1}) ++
        types
    else
      types
    end
  end

  # What the game makes of it: its characteristics after all effects, and what they'd be without those that end;
  # what is on it, aimed at it, in combat with it; what it can do now, and what it has at its next step.
  defp standing(ctx, %{card: card} = o) do
    game = ctx.game
    effects = Map.get(ctx.effects, o.id, [])
    creature? = Characteristics.creature?(game, o)
    sized? = creature? or card.power != nil
    keywords = Characteristics.keywords(game, o)
    types = Characteristics.types(game, o)

    size =
      if sized? do
        {power, toughness} = Characteristics.power_toughness(game, o)

        [
          {:power, small(power)},
          {:toughness, small(toughness)},
          {:left, small(toughness - o.damage)},
          {:grown_power, small(power - (card.power || 0))},
          {:grown_toughness, small(toughness - (card.toughness || 0))}
        ]
      else
        []
      end

    [
      size,
      for(k <- keywords, do: keyword(:has, k)),
      for(k <- card.keywords -- keywords, do: {{:lost, head(k)}, 1}),
      for(k <- keywords -- card.keywords, do: {{:given, head(k)}, 1}),
      if(types == card.types, do: [], else: for(t <- types, do: {{:type, t}, 1})),
      if(creature?, do: [{:creature, 1}], else: []),
      changed(game, o),
      Enum.reduce(effects, [], &effect/2),
      if(effects != [] and Enum.any?(effects, &(not is_map_key(&1, :until))),
        do: without(ctx, o, effects, sized?),
        else: []
      ),
      relations(ctx, o),
      Map.get(ctx.said_of, o.id, []),
      Map.get(ctx.aimed, o.id, []),
      able(ctx, o, creature?, keywords),
      ahead(ctx, o, keywords, types, sized?)
    ]
    |> Enum.concat()
  end

  defp keyword(how, {k, n}) when is_integer(n), do: {{how, k}, 1 + small(n)}
  defp keyword(how, k), do: {{how, head(k)}, 1}

  # Colours, subtypes and abilities that aren't its card's any more.
  defp changed(game, %{card: card} = o) do
    case Characteristics.effects_on(game, o) do
      [] ->
        []

      _ ->
        colours = Characteristics.colours(game, o)
        subtypes = Characteristics.subtypes(game, o)
        {own, abilities} = {Card.abilities(card), Characteristics.abilities(game, o)}
        triggers = Characteristics.triggers(game, o)

        if(colours == Card.colours(card), do: [], else: for(c <- colours, do: {{:colour, c}, 1})) ++
          if(subtypes == card.subtypes,
            do: [],
            else: for(t <- List.wrap(subtypes), is_atom(t), do: {{:subtype, t}, 1})
          ) ++
          Enum.reduce(abilities -- own, [], &given(:ability, &1, &2)) ++
          Enum.reduce(triggers -- card.triggers, [], &given(:trigger, &1, &2)) ++
          for(_ <- own -- abilities, do: {:lost_ability, 1}) ++
          for(_ <- card.triggers -- triggers, do: {:lost_trigger, 1})
    end
  end

  defp given(what, ability, acc) do
    acc = [{{:given, what}, 1} | acc]

    acc =
      for {:effect, t} <- Terms.instructions(List.wrap(ability[:effects])),
          reduce: acc,
          do: (acc -> [{{:given, t}, 1} | acc])

    for k <- [:when, :cost],
        h <- heads(ability[k]),
        reduce: acc,
        do: (acc -> [{{:given, k, h}, 1} | acc])
  end

  defp effect(e, acc) do
    acc = if is_map_key(e, :until), do: acc, else: [{{:effect, :ends_this_turn}, 1} | acc]

    e
    |> Map.drop([:object, :timestamp, :from, :source])
    |> Enum.reject(fn {_, v} -> v in [0, []] end)
    |> Enum.reduce(acc, fn {k, v}, acc -> facts({:effect, k}, v, acc) end)
  end

  # What is left of it once the turn is over.
  defp without(ctx, o, effects, sized?) do
    ending = Enum.reject(effects, &is_map_key(&1, :until))
    game = %{ctx.game | effects: ctx.game.effects -- ending}
    later = {:later, game, o}
    size = if sized?, do: sizes(:later, later), else: []
    size ++ for(k <- Characteristics.keywords(game, o), do: {{:later, head(k)}, 1})
  end

  defp sizes(key, {_, game, o}) do
    {power, toughness} = Characteristics.power_toughness(game, o)
    [{{key, :power}, small(power)}, {{key, :toughness}, small(toughness)}]
  end

  defp relations(ctx, o) do
    acc =
      case o.attached_to do
        nil -> []
        {:player, p} -> [{{:on_player, side(ctx, p)}, 1}]
        id -> related(ctx, :attached_to, id, [])
      end

    acc =
      for a <- Map.get(ctx.attached, o.id, []), reduce: acc do
        acc ->
          [{{:wears, side(ctx, a.controller)}, 1} | acc] ++
            for(t <- a.card.subtypes, do: {{:wears, t}, 1}) ++
            for({_, term} <- Terms.of(a.card), do: {{:wears, :term, term}, 1})
      end

    fights =
      for {blocker, attacker} <- ctx.game.blocks, reduce: acc do
        acc ->
          cond do
            blocker == o.id -> related(ctx, :blocks, attacker, acc)
            attacker == o.id -> related(ctx, :blocked_by, blocker, acc)
            true -> acc
          end
      end

    case o.id in ctx.game.attackers && ctx.game.attack_targets[o.id] do
      false -> fights
      id when is_integer(id) -> related(ctx, :attacks, id, [{:attacks, 1} | fights])
      _ -> [{:attacks, 1} | fights]
    end
  end

  # What it could do at once, and for each of its abilities what is missing.
  defp able(ctx, o, creature?, keywords) do
    haste? = :haste in keywords
    rested? = not o.summoning_sick or haste?

    fights =
      if creature? and not o.tapped do
        [
          {{:can, :block}, 1}
          | if(rested? and :defender not in keywords, do: [{{:can, :attack}, 1}], else: [])
        ]
      else
        []
      end

    o.card.abilities
    |> Enum.with_index()
    |> Enum.reduce(fights, fn
      {%{kind: :activated, cost: cost} = ability, i}, acc when is_list(cost) ->
        lacks =
          Enum.flat_map(cost, &lack(ctx, o, &1, rested? or not creature?)) ++
            used(ctx.game, o, ability, i) ++
            if(
              Map.get(ability, :sorcery, false) and
                not (ctx.main? and ctx.game.active == o.controller),
              do: [{{:lacks, :time}, 1}],
              else: []
            )

        does =
          for {:effect, t} <- Terms.instructions(List.wrap(ability[:effects])), uniq: true, do: t

        if lacks == [],
          do: [{{:can, :activate}, 1} | for(t <- does, do: {{:can, t}, 1})] ++ acc,
          else: lacks ++ for(t <- does, do: {{:cannot_yet, t}, 1}) ++ acc

      _, acc ->
        acc
    end)
  end

  defp lack(_ctx, %{tapped: true}, :tap, _rested?), do: [{{:lacks, :tap}, 1}]
  defp lack(_ctx, _o, :tap, false), do: [{{:lacks, :rest}, 1}]

  defp lack(ctx, o, {:mana, symbols}, _rested?) when is_list(symbols),
    do: unpaid(symbols, Map.get(ctx.open, o.controller, []))

  defp lack(_ctx, o, {:remove_counters, kind, n}, _rested?) when is_integer(n) do
    missing = n - Steps.have(o, kind)
    if missing > 0, do: [{{:lacks, :counters}, small(missing)}], else: []
  end

  defp lack(ctx, o, {:life, n}, _rested?) when is_integer(n) do
    life = Map.get(ctx.game.players[o.controller] || %{}, :life, 0)
    if life <= n, do: [{{:lacks, :life}, small(n - life + 1)}], else: []
  end

  defp lack(_ctx, _o, _part, _rested?), do: []

  # How much mana, and how many of its colours, the open sources don't give.
  defp unpaid(symbols, open) do
    needed =
      Enum.sum(Enum.map(symbols, &if(is_integer(&1), do: &1, else: if(&1 == :X, do: 0, else: 1))))

    colours = open |> Enum.concat() |> Enum.uniq()
    missing = needed - length(open)
    off = Enum.count(symbols, &(&1 in [:W, :U, :B, :R, :G] and &1 not in colours))

    if(missing > 0, do: [{{:lacks, :mana}, small(missing)}], else: []) ++
      if(off > 0, do: [{{:lacks, :colour}, small(off)}], else: [])
  end

  defp used(game, o, ability, i) do
    activated = game.activated

    again? =
      (Map.get(ability, :once_each_turn, false) == true and
         ({:once, o.id, ability} in activated or {o.id, i} in activated)) or
        (Map.get(ability, :loyalty, false) == true and {:loyalty, o.id} in activated)

    over? = Map.get(ability, :exhaust) != nil and {o.id, ability.exhaust} in game.exhausted

    if(again?, do: [{{:lacks, :turn}, 1}], else: []) ++
      if(over?, do: [{{:lacks, :ever}, 1}], else: [])
  end

  ## What it becomes

  # For each kind of counter (or levels) one of its abilities asks for: how far the next number is, and what it is and
  # does once it is there.
  defp ahead(ctx, o, keywords, types, sized?) do
    for step <- Traits.of(o.card).steps,
        fact <- step(ctx, o, step, {keywords, types, sized?}),
        do: fact
  end

  defp step(ctx, o, {kind, steps}, {keywords, types, sized?}) do
    have = Steps.have(o, kind)
    {behind, ahead} = Enum.split_with(steps, &(&1 <= have))

    stands = [
      {:steps_behind, length(behind)},
      {:steps_ahead, length(ahead)},
      {:step_has, small(have)}
    ]

    case ahead do
      [] ->
        stands

      [next | _] ->
        missing = next - have
        then = grown(o, kind, missing)
        game = swapped(ctx.game, then)
        gained = Characteristics.keywords(game, then) -- keywords
        new_types = Characteristics.types(game, then) -- types
        creature? = Characteristics.creature?(game, then)
        size = if sized? or creature?, do: sizes(:then, {:then, game, then}), else: []

        [
          {:step_missing, small(missing)},
          {{:step_at, min(missing, 10)}, 1}
          | stands
        ] ++
          size ++
          if(creature?, do: [{{:then, :creature}, 1}], else: []) ++
          for(k <- gained, do: {{:then, head(k)}, 1}) ++
          for(t <- new_types, do: {{:then, :type, t}, 1}) ++
          for(t <- unlocked(o.card, kind, next), do: {{:then, :does, t}, 1})
    end
  end

  defp grown(o, :class_level, n), do: %{o | class_level: o.class_level + n}
  defp grown(o, :any, n), do: %{o | counters: Map.update(o.counters, :p1p1, n, &(&1 + n))}
  defp grown(o, kind, n), do: %{o | counters: Map.update(o.counters, kind, n, &(&1 + n))}

  defp swapped(game, o) do
    put = fn list -> Enum.map(list, &if(&1.id == o.id, do: o, else: &1)) end
    game = %{game | battlefield: put.(game.battlefield)}
    if is_list(Map.get(game, :statics)), do: %{game | statics: put.(game.statics)}, else: game
  end

  # What the abilities that ask for `n` counters of `kind` do.
  defp unlocked(card, kind, n) do
    kept({:unlocked, card.name, kind, n}, card, fn ->
      for part <-
            [card.triggers, card.statics, List.wrap(card.static), Card.abilities(card)]
            |> Enum.concat(),
          {kind, n} in Steps.asked(part),
          term <- does(part),
          uniq: true,
          do: term
    end)
  end

  defp does(%{effects: effects}), do: for({_, t} <- Terms.instructions(effects), do: t)

  defp does(%{} = static),
    do: for({k, v} <- static, v not in [0, [], nil], k != :condition, do: k)

  defp does(_), do: []

  ## On the stack

  defp on_stack(ctx, o) do
    aims = Enum.reduce(aims(o), [], &aim(ctx, &1, &2))

    does =
      if o.ability,
        do:
          Enum.reduce(Map.drop(o.ability, [:source, :text]), [], fn {k, v}, acc ->
            facts({:ability, k}, v, acc)
          end),
        else:
          for(
            {:effect, t} <- Terms.instructions(List.wrap(Object.effects(o))),
            do: {{:does, t}, 1}
          )

    place = Enum.find_index(ctx.game.stack, &(&1.id == o.id))

    facts = [
      {:stacked, small(place)} | aims ++ does ++ fields(ctx, o) ++ Map.get(ctx.aimed, o.id, [])
    ]

    made(ctx, group(ctx, :stack, o.controller), o, row(facts, 0, @now))
  end

  defp aims(%{targets: targets}), do: targets |> List.wrap() |> List.flatten()

  defp aim(ctx, {:player, p}, acc), do: [{{:aims, :player, side(ctx, p)}, 1} | acc]
  defp aim(ctx, {_, id}, acc) when is_integer(id), do: related(ctx, :aims, id, acc)
  defp aim(_ctx, nil, acc), do: [{{:aims, :nothing}, 1} | acc]
  defp aim(_ctx, _other, acc), do: [{{:aims, :other}, 1} | acc]

  # What the stack aims at each object: `%{id => facts}`.
  defp aimed(%{stack: []}), do: %{}

  defp aimed(game) do
    for o <- game.stack, {_, id} when is_integer(id) <- aims(o), reduce: %{} do
      acc ->
        does =
          for {:effect, t} <- Terms.instructions(List.wrap(Object.effects(o))),
              do: {{:aimed_at, t}, 1}

        same? =
          with(
            %{controller: p} <- Enum.find(game.battlefield, &(&1.id == id)),
            do: p == o.controller
          )

        Map.update(acc, id, [{{:aimed_at, :by, same?}, 1} | does], &(&1 ++ does))
    end
  end

  ## Cards elsewhere

  defp zones(ctx, p) do
    player = ctx.game.players[p]
    view? = is_integer(player.library)
    hand = hand(ctx, p, player, view?)

    Enum.concat([
      hand,
      for(o <- player.graveyard, do: elsewhere(ctx, :graveyard, p, o)),
      for(o <- player.exile, do: elsewhere(ctx, :exile, p, shown(ctx, o))),
      for(o <- player.companion, do: elsewhere(ctx, :outside, p, o)),
      unseen(ctx, p, player, view?)
    ])
  end

  # 406.3: a card exiled face down that the player may not look at.
  defp shown(%{me: me}, %{seers: seers} = o) when is_list(seers),
    do: if(me in seers, do: o, else: %{o | card: Card.unknown()})

  defp shown(_ctx, o), do: o

  defp elsewhere(ctx, zone, p, o) do
    now = kept({zone, o.id}, {o, ctx.game.turn, ctx.me}, fn -> row(fields(ctx, o), 0, @now) end)
    now = if said = ctx.said_of[o.id], do: now <> row(said, 0, @now), else: now
    made(ctx, group(ctx, zone, p), o, now)
  end

  # The player's own hand with what each card still lacks to be played; of another's what is known to be in it.
  defp hand(%{me: me} = ctx, me, player, _view?) do
    hand = if is_list(player.hand), do: player.hand, else: ctx.game.hand
    open = ctx.open[me]

    for o <- hand do
      fields = kept({:hand, o.id}, {o, ctx.game.turn, me}, fn -> row(fields(ctx, o), 0, @now) end)

      lacks =
        if Card.land?(o.card),
          do: if(player.lands_played > 0, do: [{{:lacks, :land_drop}, 1}], else: []),
          else: unpaid(List.wrap(o.card.mana_cost), open)

      fast? = :instant in o.card.types or :flash in o.card.keywords

      time =
        if fast? or (ctx.main? and ctx.game.active == me), do: [], else: [{{:lacks, :time}, 1}]

      can = if lacks == [] and time == [], do: [{{:can, :play}, 1}], else: lacks ++ time
      said = Map.get(ctx.said_of, o.id, []) ++ Map.get(ctx.aimed, o.id, [])
      made(ctx, @numbers.my_hand, o, fields <> row(can ++ said, 0, @now))
    end
  end

  defp hand(ctx, p, _player, _view?), do: piled(ctx, :hand, p, known(ctx, p))

  # Names known to be in the hand of `p`: shown to all, or to this player alone.
  defp known(ctx, p) do
    kept({:known, p}, {ctx.game.events, seen(ctx)}, fn ->
      shown = Knowledge.known_in_hand(ctx.game, p)
      shown ++ (for({^p, :hand, name} <- seen(ctx), do: name) -- shown)
    end)
  end

  defp seen(%{game: game, me: me}) do
    case Map.get(game, :seen, []) do
      %{} = seen -> Map.get(seen, me, [])
      seen -> seen
    end
  end

  # What is left of a deck: the library, with the cards of another's hand nobody has seen.
  defp unseen(ctx, p, player, false) do
    cards = if p == ctx.me, do: player.library, else: player.hand ++ player.library
    known = if p == ctx.me, do: [], else: known(ctx, p)

    (cards ++ covered(ctx, p))
    |> Enum.reduce(%{}, fn o, acc ->
      Map.update(acc, o.card.name, {1, o.card}, fn {n, c} -> {n + 1, c} end)
    end)
    |> less(known)
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.map(fn {_, {n, card}} -> pile(ctx, :unseen, p, card, n) end)
  end

  defp unseen(ctx, p, _player, true) do
    case ctx.worths[p] do
      %{deck: [_ | _] = deck} ->
        known = if p == ctx.me, do: Enum.map(ctx.game.hand, & &1.card.name), else: known(ctx, p)
        names = ctx.game |> Knowledge.unseen(p, deck) |> names()
        piled(ctx, :unseen, p, names -- known)

      _ ->
        []
    end
  end

  # 708.5, 406.3: what lies face down and the player may not look at is one of the cards not seen, whichever.
  defp covered(ctx, p) do
    down =
      for %{card: %{face_down: true, original: %Card{} = card}, controller: q, owner: ^p} <-
            ctx.game.battlefield ++ ctx.game.stack,
          q != ctx.me,
          do: %{card: card}

    exiled =
      for %{seers: seers} = o when is_list(seers) <- ctx.game.players[p].exile,
          ctx.me not in seers,
          do: o

    down ++ exiled
  end

  defp names(%{} = counts), do: Enum.flat_map(counts, fn {name, n} -> List.duplicate(name, n) end)
  defp names(names), do: names

  defp less(counts, known) do
    Enum.reduce(known, counts, fn name, counts ->
      case counts do
        %{^name => {1, _}} -> Map.delete(counts, name)
        %{^name => {n, card}} -> %{counts | name => {n - 1, card}}
        _ -> counts
      end
    end)
  end

  defp piled(ctx, zone, p, names) do
    for {name, n} <- names |> Enum.frequencies() |> Enum.sort(), Card.known?(name) do
      # (A token can have a card's name.)
      card = if Card.card?(name), do: Card.get(name), else: Card.get_any(name)
      pile(ctx, zone, p, card, n)
    end
  end

  defp pile(ctx, zone, p, card, n),
    do: made(ctx, group(ctx, zone, p), %{card: card, owner: p}, <<>>, min(n, 255))

  ## Players and the table

  @player_default Map.from_struct(%Doppelgang.Player{})
  @player_fields Map.keys(@player_default) -- Map.keys(@player_unread)
  defp player(ctx, p) do
    player = ctx.game.players[p]

    sizes =
      for z <- [:hand, :library, :graveyard, :exile],
          do: {{:holds, z}, small(size(Map.get(player, z)))}

    top = if p == ctx.me, do: known_top(ctx.game, player), else: 0

    acc =
      [
        {{:holds, :known_top}, small(top)},
        {:open_mana, small(length(ctx.open[p] || []))},
        {:life, small(player.life)},
        {:life_low, max(1 - player.life / 10, 0)}
      ] ++ for(c <- Enum.uniq(Enum.concat(ctx.open[p] || [])), do: {{:open_colour, c}, 1})

    facts =
      for field <- @player_fields -- [:life],
          %{^field => value} <- [player],
          value != :erlang.map_get(field, @player_default),
          reduce: sizes ++ acc do
        acc ->
          if(field == :speed_turn,
            do: when_was(ctx, field, value, acc),
            else: facts({:player, field}, value, acc)
          )
      end

    {group(ctx, :player, p), 1, 0, <<>>, row(facts, 0, @now)}
  end

  defp when_was(ctx, field, turn, acc) when is_integer(turn),
    do: [{{field, :ago}, small(ctx.game.turn - turn)} | acc]

  defp when_was(_ctx, _field, _turn, acc), do: acc

  defp size(n) when is_integer(n), do: n
  defp size(list), do: length(list)
  defp known_top(%{library_top: top}, _player), do: length(top)
  defp known_top(_state, player), do: Map.get(player, :known_top, 0) || 0

  # Fields that say a player.
  @players [:active, :priority, :monarch, :initiative, :normal_turn]
  # Read where they belong (`mentions/1`, relations), and here only as how many.
  @counted [
    :attackers,
    :attack_targets,
    :blocks,
    :first_strikers,
    :activated,
    :exhausted,
    :impossible,
    :triggered
  ]
  @state_default Map.from_struct(%State{})
  @state_fields Map.keys(@state_default) --
                  (Map.keys(@state_unread) ++
                     @players ++
                     @counted ++ [:turn, :extra_turns, :passed, :pending, :resume, :controlled])

  defp table(ctx) do
    game = ctx.game

    acc =
      [
        {:turn, small(game.turn)},
        {:turns_left, max(Map.get(game, :most_turns, 120) - game.turn, 0) / 60},
        {{:began, side(ctx, ctx.began)}, 1},
        {{:phased_out, :many},
         small(Enum.sum(for {_, out} <- Map.get(game, :phased_out) || [], do: length(out)))}
      ] ++
        for(f <- @players, p = Map.get(game, f), do: {{f, side(ctx, p)}, 1}) ++
        for(
          f <- @counted,
          x = Map.get(game, f),
          n = Enum.count(x),
          n > 0,
          do: {{f, :many}, small(n)}
        ) ++
        for(p <- Map.get(game, :extra_turns) || [], do: {{:extra_turn, side(ctx, p)}, 1}) ++
        for(p <- Map.get(game, :passed) || [], do: {{:passed, side(ctx, p)}, 1}) ++
        for(
          {p, {by, how}} <- Map.get(game, :controlled) || %{},
          do: {{:controlled, side(ctx, p), side(ctx, by), how}, 1}
        ) ++
        for(h <- heads(Map.get(game, :pending)), do: {{:pending, h}, 1}) ++
        if(Map.get(game, :resume), do: [{:resume, 1}], else: []) ++
        lately(ctx)

    acc =
      for field <- @state_fields,
          %{^field => value} <- [game],
          value != :erlang.map_get(field, @state_default),
          reduce: acc do
        acc -> facts({:table, field}, value, acc)
      end

    # Effects on no object: on a player, or on all there are.
    loose = for {id, es} <- ctx.effects, not is_map_key(ctx.lookup, id), e <- es, do: e

    acc =
      Enum.reduce(loose, acc, fn e, acc ->
        whose = Map.get(e, :player) || Map.get(e, :controller) || Map.get(e, :controlled_by)
        e = Map.drop(e, [:player, :controller, :controlled_by])
        effect(e, [{{:effect, :of, side(ctx, whose)}, 1} | acc])
      end)

    {@numbers.table, 1, 0, <<>>, row(acc, 0, @now)}
  end

  # What happened this turn and the last one: how often each kind of thing did to or by either player.
  defp lately(ctx) do
    ctx.game.events
    |> Enum.reduce_while({0, %{}}, fn
      event, {1, acc} when elem(event, 0) == :turn ->
        {:halt, {2, acc}}

      event, {ago, acc} when elem(event, 0) == :turn ->
        {:cont, {ago + 1, acc}}

      event, {ago, acc} when tuple_size(event) > 1 ->
        p = elem(event, 1)
        who = if is_integer(p) and p in ctx.game.order, do: side(ctx, p), else: :other
        {:cont, {ago, Map.update(acc, {:lately, ago, elem(event, 0), who}, 0.2, &(&1 + 0.2))}}

      _, acc ->
        {:cont, acc}
    end)
    |> elem(1)
    |> Map.to_list()
  end

  # What the state says of single objects: every field that isn't a zone of its own is looked through for their ids.
  @looked_through Map.keys(@state_default) --
                    (Map.keys(Map.drop(@state_unread, [:exiled_by])) ++
                       @players ++
                       [
                         :turn,
                         :extra_turns,
                         :passed,
                         :controlled,
                         :attackers,
                         :attack_targets,
                         :blocks,
                         :began
                       ])
  defp mentions(game) do
    for field <- @looked_through,
        %{^field => value} when value not in [nil, [], %{}, 0, false] <- [game],
        {id, tag} <- ids(value, nil, []),
        reduce: %{} do
      acc -> Map.update(acc, id, [{{:state, field, tag}, 1}], &[{{:state, field, tag}, 1} | &1])
    end
    |> ring(game)
  end

  defp ring(acc, game) do
    for {_, %{ring_bearer: id}} when is_integer(id) <- game.players, reduce: acc do
      acc -> Map.update(acc, id, [{:ring_bearer, 1}], &[{:ring_bearer, 1} | &1])
    end
  end

  # 607.2a: a permanent and the cards it exiled: what it holds, and for how long.
  defp held(acc, game, me) do
    for {source, %{cards: cards} = how} <- Map.get(game, :exiled_by) || %{},
        {p, id} <- cards,
        reduce: acc do
      acc ->
        until = facts({:held, :until}, Map.get(how, :until), [])
        player = game.players[p] || %{}

        card = Enum.find(Map.get(player, :exile, []), &(&1.id == id))
        holds = if card, do: print(:holds, shown(%{me: me}, card).card), else: []

        acc
        |> Map.update(id, [{:held, 1} | until], &([{:held, 1} | until] ++ &1))
        |> Map.update(source, [{:holding, 1} | holds], &([{:holding, 1} | holds] ++ &1))
    end
  end

  # (An id is the first number of what it stands in: `{:once, id, ability}`, `{id, line}`.)
  defp ids(id, tag, acc) when is_integer(id), do: [{id, tag} | acc]
  defp ids(list, tag, acc) when is_list(list), do: Enum.reduce(list, acc, &ids(&1, tag, &2))

  defp ids(tuple, tag, acc) when is_tuple(tuple) do
    parts = Tuple.to_list(tuple)
    tag = Enum.find(parts, tag, &(is_atom(&1) and &1 not in [nil, true, false]))

    case Enum.find(parts, &is_integer/1) do
      nil -> acc
      id -> [{id, tag} | acc]
    end
  end

  defp ids(%{} = map, tag, acc) when not is_struct(map) do
    Enum.reduce(map, acc, fn
      {id, _}, acc when is_integer(id) -> [{id, tag} | acc]
      _, acc -> acc
    end)
  end

  defp ids(_other, _tag, acc), do: acc

  ## An option

  @doc """
  The rows of `option` besides the position's (`asker` as `Doppelgang.Steps.asker/1` gives it): what it names, what it sends
  away, who asks, and the option itself: its words and numbers, the ability it uses, the kind of choice.
  """
  def option(view, option, asker \\ nil) do
    ctx = kept(:context, view, fn -> context(view, view.player) end)
    {source, asking} = asker || Steps.asker(view)
    {named, away} = named(view, option)

    {first, more} =
      case option do
        {:plan, _} -> {named, []}
        _ -> Enum.split(named, 1)
      end

    asks =
      for o <- Enum.uniq_by(Enum.reject([source, asking], &is_nil/1), & &1.id),
          do: seen_as(ctx, :asker, {o, []})

    for(o <- first, do: seen_as(ctx, :named, o)) ++
      for(o <- more, do: seen_as(ctx, :more, o)) ++
      for(o <- away, do: seen_as(ctx, :away, o)) ++
      asks ++ [itself(view, option)]
  end

  defp named(view, {:plan, pieces}) do
    found =
      for piece <- pieces,
          is_tuple(piece),
          ids = Option.ids(piece),
          ids != [],
          o = Option.find(view, hd(ids)) do
        other = with [_, id | _] <- ids, do: Option.find(view, id), else: (_ -> nil)
        {o, meets(view, other)}
      end

    {found,
     for(
       piece <- pieces,
       [_, id | _] <- [Option.ids(piece)],
       o = Option.find(view, id),
       do: {o, []}
     )}
  end

  defp named(view, {:block, id, attacker}) do
    {blocker, other} = {Option.find(view, id), Option.find(view, attacker)}

    {if(blocker, do: [{blocker, meets(view, other)}], else: []),
     if(other, do: [{other, meets(view, blocker)}], else: [])}
  end

  defp named(view, option) do
    find = fn ids -> for id <- ids, o = Option.find(view, id), do: {o, []} end

    case Option.groups(option) do
      [] -> {for(o <- [Option.object(view, option)], o != nil, do: {o, []}), []}
      [first | rest] -> {find.(first), find.(Enum.concat(rest))}
    end
  end

  defp meets(_view, nil), do: []
  defp meets(view, o), do: sized(%{game: view}, :meets, o)

  defp seen_as(ctx, group, {o, more}) do
    zone =
      if Enum.any?(ctx.game.battlefield, &(&1.id == o.id)), do: :battlefield, else: :elsewhere

    now = if zone == :battlefield, do: now(ctx, o), else: row(fields(ctx, o), 0, @now)
    where = [{{:where, zone}, 1}, {{:whose, side(ctx, o.controller || o.owner)}, 1}]

    {_, times, hash, part, now} =
      made(ctx, @numbers[group], o, <<now::binary, row(where ++ more, 0, @now)::binary>>)

    {@numbers[group], times, hash, part, now}
  end

  @objects ~w(spell ability source permanent card object creature attacker blocker id player)a
  defp itself(view, option) do
    {tag, size} =
      case option do
        {:plan, pieces} -> {:plan, length(pieces)}
        _ when is_tuple(option) -> {elem(option, 0), length(Option.ids(option))}
        _ -> {option, 0}
      end

    asked = view |> Map.get(:asked, %{}) |> Map.drop(@objects)

    facts =
      [{{:option, tag}, 1}, {{:option, :names}, small(size)}] ++
        for(
          {n, i} <- Enum.with_index(Option.numbers(option)),
          do: {{:option, tag, i}, small(n) + 0.05}
        ) ++
        for(a <- words(option), do: {{:option, :word, a}, 1}) ++
        for(p <- [Option.player(option)], p != nil, do: {{:option, :player, p == view.player}, 1})

    facts = Enum.reduce(asked, facts, fn {k, v}, acc -> facts({:asked, k}, v, acc) end)
    {@numbers.option, 1, 0, <<>>, row(facts ++ ability(view, option), 0, @now)}
  end

  defp words({:plan, _}), do: []

  defp words(option) when is_tuple(option),
    do: option |> Tuple.to_list() |> tl() |> Enum.flat_map(&words(&1, 0))

  defp words(_option), do: []
  defp words(a, _) when is_atom(a), do: [a]

  defp words(t, n) when is_tuple(t) and n < 3,
    do: t |> Tuple.to_list() |> Enum.flat_map(&words(&1, n + 1))

  defp words(_, _), do: []

  # The ability an option uses, part by part: which of a permanent's it is.
  defp ability(view, {:activate, id, i}) do
    with %{} = o <- Enum.find(view.battlefield, &(&1.id == id)),
         %{} = ability <- Enum.at(Characteristics.abilities(view, o), i) do
      said(:uses, Map.delete(ability, :from), [])
    else
      _ -> []
    end
  end

  defp ability(view, {tag, id, i})
       when tag in [:activate_in_hand, :activate_in_graveyard, :activate_in_exile] and
              is_integer(i) do
    with %{card: card} = o <- Option.find(view, id),
         abilities = %{
           activate_in_hand: card.hand_abilities,
           activate_in_graveyard: card.graveyard_abilities,
           activate_in_exile: o.exile_abilities
         },
         %{} = ability <- Enum.at(abilities[tag], i) do
      said(:uses, ability, [])
    else
      _ -> []
    end
  end

  defp ability(_view, _option), do: []
end
