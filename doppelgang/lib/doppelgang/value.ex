defmodule Doppelgang.Value do
  @moduledoc """
  "How likely am I to win from here?" A small neural network
  (`Doppelgang.Value.MLP`; the saved model, `priv/value_model.etf`) or a
  logistic regression (`Doppelgang.Value.Logistic`; the earlier model,
  `priv/value_model_linear.etf`) over a full position, measured for both
  players: life, cards in hand by what they do
  (creatures, removal, burn, counter spells, discard, lands), lands and
  untapped lands, creatures on the battlefield (how many, their power and
  toughness as they are now, how many are untapped, what they're worth by
  their keywords, power the other side can't block, lifelink), permanents
  with abilities, their planeswalkers' loyalty, what's left in the library,
  what they could cast right now, and whether their burn and creatures add up
  to lethal; plus whose turn it is and the turn number.

  Removal that comes on creatures and other permanents (`Doppelgang.Card.does/1`:
  a creature that destroys a creature as it enters) is counted in hand and in
  the library too, apart from removal spells, so cubes whose removal comes on
  creatures don't look like cubes without any.

  Features describe what cards do, never which cards they are, so a model
  trained on some decks judges positions with any card the engine knows.

  It reads hidden cards, so it scores a position as it really is. A player
  who can't see the opponent's hand gets their chance of winning by
  averaging it over the hands the opponent might hold, weighted by how
  likely each is: that's what `Doppelgang.Agents.Exchange` does.

  It's trained on positions from finished games, each labelled with whether
  that player went on to win, so it estimates the chance of winning if both
  players keep playing the way the games were played.

  `features/2` describes a position, `train/2` fits a model, `predict/2`
  gives the chance of winning, and `save/2` and `load/1` keep a model on disk.
  """

  alias Doppelgang.{Card, Characteristics, ObjectNet, Objects, State}
  alias Doppelgang.Agents.Fight
  alias Doppelgang.Value.{Logistic, MLP, Position}

  # Each feature is measured for both players, "my" and "their" versions. They describe
  # what cards do (their role, keywords and abilities), not which cards they are, so a
  # model trained on some decks can judge positions with any cards the engine knows.
  @side [
    "life",
    "cards in hand",
    "creatures in hand",
    "removal in hand",
    "burn spells in hand",
    "counter spells in hand",
    "discard spells in hand",
    "lands in hand",
    "lands",
    "untapped lands",
    "creatures",
    "creature power",
    "creature toughness",
    "untapped creatures",
    "creature value",
    "evasive power",
    "lifelink power",
    "permanents with abilities",
    "planeswalker loyalty",
    "removal on permanents in hand",
    "removal on permanents left in library",
    "removal left in library",
    "creatures left in library",
    "cards left in library",
    "counter spells castable now",
    "removal castable now",
    "burn spells the opponent can't counter now",
    "burn in hand and creatures are lethal",
    "removal in hand with a creature to hit",
    "counter spells in hand × spells among the opponent's hidden cards"
  ]

  @counts Enum.map(@side, &"my #{&1}") ++ Enum.map(@side, &"their #{&1}") ++ ["my turn", "turn"]

  # More of what a position holds, for each side, too: tokens, counters, attachments, the graveyard, keywords in play,
  # what creatures are ready to attack, other permanents, energy, the monarch, and what
  # kinds of cards are in hand.
  @extra ~w(tokens p1p1_counters m1m1_counters attachments graveyard_creatures graveyard_cards
            flying_power deathtouch first_strike trample_power menace protected biggest_power
            biggest_toughness ready_power sick_creatures mana_creatures other_permanents energy
            monarch hand_pump hand_draw hand_tokens hand_lifegain hand_tap hand_other hand_auras
            hand_mana_value hand_castable activated_creatures)

  # Built from the others: differences, thresholds, interactions and clocks.
  @engineered [
    "life difference",
    "my life <= 5",
    "their life <= 5",
    "power difference",
    "creature value difference",
    "card difference",
    "my ready power when they have no untapped creature",
    "their ready power when I have no untapped creature",
    "my removal × their creature value",
    "their removal × my creature value",
    "my clock",
    "their clock",
    "clock difference",
    "my evasive power × turn",
    "lands × castable cards in hand"
  ]

  @names @counts ++
           Enum.map(@extra, &"my #{&1}") ++
           Enum.map(@extra, &"their #{&1}") ++ @engineered ++ Position.names()

  @doc "The names of the features, in order: counts, more of what each side has, what is built from them, and `Doppelgang.Value.Position`'s."
  def names, do: @names

  # Inputs that say which cards a side holds or has left to draw, not how many: the same table reads otherwise
  # with one card of a hand changed for another of its deck.
  @hidden_words [
    "in hand",
    "hand_",
    "in library",
    "library_",
    "castable",
    "can't counter",
    "spells among",
    "removal ×",
    "answers",
    "_open",
    "_left",
    " left",
    "recursion",
    "colours_missing",
    "chance_next",
    "hand together",
    "gain a turn",
    "draws that",
    "next play",
    "reach outside",
    "plays not made",
    "tricks open",
    "wins if stuck",
    "worth_spread",
    "sweeper"
  ]
  # What only counts cards, or is open on the table or in the decklists, though its name has such a word.
  @counted [
    "cards in hand",
    "cards left in library",
    "turns left",
    "turns left to live",
    "land_drop_left",
    "colours_open",
    "activated_open",
    "crew_power_open",
    "graveyard_recursion",
    "deck_sweepers"
  ]
  @hidden for name <- @names,
              String.contains?(name, @hidden_words),
              not Enum.any?(@counted, &(name in [&1, "my " <> &1, "their " <> &1])),
              do: name

  @doc """
  The names of the inputs that read which cards are in a hand or left in a library (their worth, what they do, what
  they could answer), and not only how many. A game says little about them: its result is one, and the hand is
  another at every draw. So what a network makes of them is believed less than the rest when it learns
  (`hidden_penalty/2`).
  """
  def hidden_names, do: @hidden

  @doc "For each of `width` inputs (the named ones first) how many times the usual penalty its weights get: `times` for `hidden_names/0`, 1 for the others."
  def hidden_penalty(width, times) do
    hidden = MapSet.new(@hidden)

    marks = for name <- @names, do: if(MapSet.member?(hidden, name), do: times * 1.0, else: 1.0)
    Enum.take(marks ++ List.duplicate(1.0, max(width - length(marks), 0)), width)
  end

  # What people weighed or drew a line in: values of creatures, what counts as small, guesses at what will happen.
  @formulas [
              "creature value",
              "biggest_value",
              "small_creatures",
              "big_creatures",
              "tough_creatures"
            ] ++
              [
                "answers_for_best",
                "gain a turn",
                "draws that win",
                "draws that save",
                "lost to a sweeper"
              ] ++
              ["reach outside combat"]
  @of_both ["my life <= 5", "their life <= 5", "creature value difference"] ++
             ["my removal × their creature value", "their removal × my creature value"] ++
             [
               "my answers × their best",
               "their answers × my best",
               "board is stuck",
               "who wins if stuck"
             ] ++
             ["sweeper balance", "gain a turn difference", "draws that win difference"]
  @formula_names for name <- @names,
                     name in @of_both or
                       Enum.any?(@formulas, &(name in ["my " <> &1, "their " <> &1])),
                     do: name
  @formula_places for {name, i} <- Enum.with_index(@names), name in @formula_names, do: i

  @doc """
  The inputs that are formulas of people's: what a creature is worth by its size and keywords, what counts as small, and the like. Networks from
  before they saw each object go on reading them; a new one doesn't (`train/2`).
  """
  def formula_names, do: @formula_names

  @doc "The features of the position in `state`, from player `me`'s side."
  @spec features(State.t(), non_neg_integer) :: [float]
  def features(%State{} = state, me), do: all_features(state, me) ++ Position.features(state, me)

  defp counts(state, me) do
    them = State.next_player(state, me)
    mine = side(state, me, them)
    theirs = side(state, them, me)

    # Burn that gets through what the other side could counter with the blue they have open.
    mine = Map.put(mine, :burn_through, max(mine.burn_now - theirs.counters_now, 0))
    theirs = Map.put(theirs, :burn_through, max(theirs.burn_now - mine.counters_now, 0))

    # What a card in hand is worth depends on what it has to answer: removal needs a
    # creature, counter spells need spells among the opponent's hidden cards.
    mine = Map.merge(mine, against(mine, theirs))
    theirs = Map.merge(theirs, against(theirs, mine))

    # Evasion counts only against what the other side could block with.
    mine = Map.put(mine, :evasive, evasive_power(state, mine.creature_objects, theirs))
    theirs = Map.put(theirs, :evasive, evasive_power(state, theirs.creature_objects, mine))

    mine = Map.put(mine, :lethal, mine.face_damage + mine.power >= theirs.life)
    theirs = Map.put(theirs, :lethal, theirs.face_damage + theirs.power >= mine.life)

    (values(mine) ++ values(theirs) ++ [if(state.active == me, do: 1, else: 0), state.turn])
    |> Enum.map(&(&1 * 1.0))
  end

  defp side(state, p, _opponent) do
    player = State.player(state, p)
    hand = roles(player.hand)
    library = roles(player.library)
    {lands, others} = state.battlefield |> Enum.filter(&(&1.controller == p)) |> split_lands()
    untapped = Enum.reject(lands, & &1.tapped)
    creatures = Enum.filter(others, &Card.creature?(&1.card))
    untapped_of = fn colour -> Enum.count(untapped, &(colour in colours(&1))) end
    power = creatures |> Enum.map(&max(Characteristics.power(state, &1), 0)) |> Enum.sum()
    burn = for o <- player.hand, Card.role(o.card) == :burn, do: o.card

    %{
      life: player.life,
      hand: hand,
      hand_size: length(player.hand),
      lands: length(lands),
      untapped_lands: length(untapped),
      creatures: length(creatures),
      creature_objects: creatures,
      power: power,
      toughness: creatures |> Enum.map(&Characteristics.toughness(state, &1)) |> Enum.sum(),
      untapped_creatures: Enum.count(creatures, &(not &1.tapped)),
      creature_value: creatures |> Enum.map(&Fight.value(state, &1)) |> Enum.sum(),
      lifelink:
        creatures
        |> Enum.filter(&Characteristics.has?(state, &1, :lifelink))
        |> Enum.map(&max(Characteristics.power(state, &1), 0))
        |> Enum.sum(),
      with_abilities: Enum.count(others, &abilities?(&1.card)),
      loyalty:
        others
        |> Enum.filter(&(:planeswalker in &1.card.types))
        |> Enum.map(&Map.get(&1.counters, :loyalty, 0))
        |> Enum.sum(),
      removal_on_permanents: removal_on_permanents(player.hand),
      removal_on_permanents_left: removal_on_permanents(player.library),
      library: library,
      library_size: length(player.library),
      hidden: roles(player.hand ++ player.library),
      counters_now: min(hand.counter, div(untapped_of.(:U), 2)),
      burn_now: min(length(burn), untapped_of.(:R)),
      removal_now: castable(removal(player.hand), untapped),
      face_damage: burn |> Enum.filter(&face?/1) |> Enum.map(&damage/1) |> Enum.sum()
    }
  end

  defp split_lands(objects), do: Enum.split_with(objects, &Card.land?(&1.card))

  defp abilities?(card),
    do: card.triggers != [] or Enum.any?(card.abilities, &(&1.kind == :activated))

  defp removal(hand), do: for(o <- hand, Card.role(o.card) in [:burn, :removal], do: o.card)

  # Creatures and other permanents that remove or burn something (as they enter, when they
  # attack, for a cost).
  defp removal_on_permanents(objects) do
    Enum.count(objects, fn o ->
      Card.role(o.card) not in [:burn, :removal] and
        Enum.any?(does(o.card), &(&1 in [:burn, :removal]))
    end)
  end

  # `Card.does/1` by name, worked out once: positions are measured very often.
  defp does(card) do
    key = {__MODULE__, :does, card.name}

    case :persistent_term.get(key, nil) do
      nil ->
        roles = Card.does(card)
        :persistent_term.put(key, roles)
        roles

      roles ->
        roles
    end
  end

  # How many of these spells the untapped lands could pay for, cheapest first, one colour
  # symbol at a time.
  defp castable(cards, untapped) do
    pool = untapped |> Enum.flat_map(&Enum.take(colours(&1), 1)) |> Enum.frequencies()

    cards
    |> Enum.sort_by(&Card.mana_value/1)
    |> Enum.reduce_while({0, pool, length(untapped)}, fn card, {n, pool, left} ->
      colours = Card.coloured_symbols(card)
      needed = Enum.frequencies(colours)
      cost = Card.mana_value(card)

      if cost <= left and Enum.all?(needed, fn {c, k} -> Map.get(pool, c, 0) >= k end) do
        pool = Enum.reduce(needed, pool, fn {c, k}, pool -> Map.update!(pool, c, &(&1 - k)) end)
        {:cont, {n + 1, pool, left - cost}}
      else
        {:halt, {n, pool, left}}
      end
    end)
    |> elem(0)
  end

  defp face?(card), do: Enum.any?(card.spell.targets, &(&1 in [:any, :player, :opponent]))
  defp damage(card), do: Enum.sum(for {:damage, n, _} <- card.spell.effects, is_integer(n), do: n)

  # Power the other side couldn't block: fliers when they have no untapped flier or
  # reach creature.
  defp evasive_power(state, creatures, other) do
    blockers = Enum.reject(other.creature_objects, & &1.tapped)

    can_block_fliers? =
      Enum.any?(blockers, fn b ->
        Characteristics.has?(state, b, :flying) or Characteristics.has?(state, b, :reach)
      end)

    creatures
    |> Enum.filter(fn c ->
      blockers == [] or (Characteristics.has?(state, c, :flying) and not can_block_fliers?)
    end)
    |> Enum.map(&max(Characteristics.power(state, &1), 0))
    |> Enum.sum()
  end

  defp against(side, opponent) do
    hidden = opponent.hidden
    total = max(Enum.sum(Map.values(hidden)), 1)
    spells = total - hidden.land
    removal = side.hand.burn + side.hand.removal

    %{
      removal_with_target: min(removal, opponent.creatures),
      counters_vs_spells: side.hand.counter * spells / total
    }
  end

  defp values(side) do
    [
      side.life,
      side.hand_size,
      side.hand.creature,
      side.hand.burn + side.hand.removal,
      side.hand.burn,
      side.hand.counter,
      side.hand.discard,
      side.hand.land,
      side.lands,
      side.untapped_lands,
      side.creatures,
      side.power,
      side.toughness,
      side.untapped_creatures,
      side.creature_value,
      side.evasive,
      side.lifelink,
      side.with_abilities,
      side.loyalty,
      side.removal_on_permanents,
      side.removal_on_permanents_left,
      side.library.burn + side.library.removal,
      side.library.creature,
      side.library_size,
      side.counters_now,
      side.removal_now,
      side.burn_through,
      if(side.lethal, do: 1, else: 0),
      side.removal_with_target,
      side.counters_vs_spells
    ]
  end

  @roles %{land: 0, creature: 0, counter: 0, burn: 0, removal: 0, discard: 0, other: 0}

  defp roles(objects) do
    objects
    |> Enum.map(
      &(&1.card
        |> Card.role()
        |> then(fn r -> if Map.has_key?(@roles, r), do: r, else: :other end))
    )
    |> Enum.frequencies()
    |> then(&Map.merge(@roles, &1))
  end

  defp colours(object),
    do:
      for(
        %{kind: :mana, add: add} <- Card.abilities(object.card),
        key <- Map.keys(add),
        c <- Doppelgang.Mana.colours_of(key),
        do: c
      )

  ## Candidate features

  # The counts, then more of what each side has, then what is built from them.
  defp all_features(%State{} = state, me) do
    them = State.next_player(state, me)
    base = counts(state, me)
    extra = Enum.map(extra(state, me) ++ extra(state, them), &(&1 * 1.0))

    named =
      Map.new(
        Enum.zip(
          @counts ++ Enum.map(@extra, &"my #{&1}") ++ Enum.map(@extra, &"their #{&1}"),
          base ++ extra
        )
      )

    base ++ extra ++ engineered(named)
  end

  @doc false
  def engineered(c) do
    clock = fn life, power -> min(life / max(power, 0.5), 20.0) end
    my_clock = clock.(c["their life"], c["my creature power"])
    their_clock = clock.(c["my life"], c["their creature power"])
    flag = fn bool -> if bool, do: 1.0, else: 0.0 end

    [
      c["my life"] - c["their life"],
      flag.(c["my life"] <= 5),
      flag.(c["their life"] <= 5),
      c["my creature power"] - c["their creature power"],
      c["my creature value"] - c["their creature value"],
      c["my cards in hand"] + c["my creatures"] -
        (c["their cards in hand"] + c["their creatures"]),
      c["my ready_power"] * flag.(c["their untapped creatures"] == 0),
      c["their ready_power"] * flag.(c["my untapped creatures"] == 0),
      c["my removal in hand"] * c["their creature value"],
      c["their removal in hand"] * c["my creature value"],
      my_clock,
      their_clock,
      their_clock - my_clock,
      c["my evasive power"] * c["turn"],
      c["my lands"] * c["my hand_castable"]
    ]
  end

  defp extra(s, p) do
    player = State.player(s, p)
    mine = Enum.filter(s.battlefield, &(&1.controller == p))
    creatures = Enum.filter(mine, &Characteristics.creature?(s, &1))
    ids = MapSet.new(creatures, & &1.id)
    has = fn o, k -> Characteristics.has?(s, o, k) end
    power = fn o -> max(Characteristics.power(s, o), 0) end
    sum = fn list, f -> list |> Enum.map(f) |> Enum.sum() end
    lands = Enum.count(mine, &Card.land?(&1.card))
    role = fn r -> Enum.count(player.hand, &(Card.role(&1.card) == r)) end
    mana? = fn o -> Enum.any?(Card.abilities(o.card), &(&1.kind == :mana)) end
    sick? = fn o -> o.summoning_sick and not has.(o, :haste) end

    [
      Enum.count(creatures, & &1.token),
      sum.(creatures, &Map.get(&1.counters, :p1p1, 0)),
      sum.(creatures, &Map.get(&1.counters, :m1m1, 0)),
      Enum.count(s.battlefield, &(&1.attached_to != nil and MapSet.member?(ids, &1.attached_to))),
      Enum.count(player.graveyard, &Card.creature?(&1.card)),
      length(player.graveyard),
      creatures |> Enum.filter(&has.(&1, :flying)) |> sum.(power),
      Enum.count(creatures, &has.(&1, :deathtouch)),
      Enum.count(creatures, &(has.(&1, :first_strike) or has.(&1, :double_strike))),
      creatures |> Enum.filter(&has.(&1, :trample)) |> sum.(power),
      Enum.count(creatures, &has.(&1, :menace)),
      Enum.count(creatures, &(has.(&1, :hexproof) or has.(&1, :indestructible))),
      creatures |> Enum.map(power) |> Enum.max(fn -> 0 end),
      creatures |> Enum.map(&Characteristics.toughness(s, &1)) |> Enum.max(fn -> 0 end),
      creatures |> Enum.reject(&(&1.tapped or sick?.(&1))) |> sum.(power),
      Enum.count(creatures, sick?),
      Enum.count(mine, &(not Card.land?(&1.card) and mana?.(&1))),
      Enum.count(
        mine,
        &(not Card.land?(&1.card) and not Characteristics.creature?(s, &1) and
            &1.attached_to == nil)
      ),
      player.energy,
      if(s.monarch == p, do: 1, else: 0),
      role.(:pump),
      role.(:draw),
      role.(:tokens),
      role.(:lifegain),
      role.(:tap),
      role.(:other),
      Enum.count(player.hand, &(&1.card.enchant != nil)),
      sum.(player.hand, &Card.mana_value(&1.card)),
      Enum.count(player.hand, &(not Card.land?(&1.card) and Card.mana_value(&1.card) <= lands)),
      Enum.count(creatures, fn o ->
        Enum.any?(Card.abilities(o.card), &(&1.kind == :activated))
      end)
    ]
  end

  ## Model

  @doc """
  The chance that `me` wins from `state`, by `model`: a model fitted on a
  chosen set of features (`:columns` of `all_names/0`), or one fitted on
  `features/2` alone.
  """
  def chance(%{kind: :mlp} = model, %State{} = state, me) do
    objects = if ObjectNet.on?(model), do: Objects.position(state, me)
    MLP.predict(model, inputs(model, state, me), objects)
  end

  def chance(model, %State{} = state, me), do: predict(model, inputs(model, state, me))

  @doc """
  The features of the position from `me`'s side that `model` takes, in its order (a model
  fitted on some of `features/2`, an older one, gets those by name).
  """
  def inputs(%{archetype: set} = model, %State{} = state, me),
    do: own(model, features(state, me)) ++ Doppelgang.Value.Archetype.mixture(set, state, me)

  def inputs(%{picks: picks}, %State{} = state, me) do
    all = List.to_tuple(features(state, me))
    Enum.map(picks, &elem(all, &1))
  end

  def inputs(%{columns: columns}, %State{} = state, me) do
    all = List.to_tuple(features(state, me))
    Enum.map(columns, &elem(all, &1))
  end

  def inputs(_model, %State{} = state, me), do: features(state, me)

  @count length(@names)

  # A network saved before an input was added (and not yet brought up to today's shape, `widen/2`) still gets each
  # of its inputs by name, wherever the new ones stand among them.
  defp own(%{names: names}, all) when length(names) != @count do
    picks =
      case Process.get({__MODULE__, :picks, length(names)}) do
        {^names, picks} ->
          picks

        _ ->
          index = @names |> Enum.with_index() |> Map.new()
          picks = Enum.map(names, &Map.fetch!(index, &1))
          Process.put({__MODULE__, :picks, length(names)}, {names, picks})
          picks
      end

    all = List.to_tuple(all)
    Enum.map(picks, &elem(all, &1))
  end

  defp own(_model, all), do: all

  @doc """
  The chance of winning, given a model and a position's features. A linear
  model (`kind: :linear`, fitted to how options change the chance rather
  than to outcomes) gives it directly; only its differences mean much.
  """
  def predict(%{kind: :mlp} = model, features), do: Doppelgang.Value.MLP.predict(model, features)

  def predict(model, features) do
    z =
      Enum.zip([features, model.mean, model.sd, tl(model.weights)])
      |> Enum.reduce(hd(model.weights), fn {x, m, s, w}, acc -> acc + w * (x - m) / s end)

    if Map.get(model, :kind) == :linear, do: z, else: sigmoid(z)
  end

  @doc """
  Fits a model to `rows` of `{features, won?}` (or `{features, chance}`):
  by L2-regularised logistic regression (`Doppelgang.Value.Logistic`,
  `lambda:` the penalty, default 1.0), or with `model: :mlp` a small neural
  network (`Doppelgang.Value.MLP`, which takes the other options).
  """
  def train(data, opts \\ []) do
    case Keyword.get(opts, :model, :logistic) do
      # (Also a list of packs, or `{packs, targets}`, `targets/3`: nothing is copied.)
      :mlp ->
        {x, y} = rows(data)
        held_data = Keyword.get(opts, :validation)

        opts =
          case Keyword.get(opts, :validation) do
            nil -> Keyword.delete(opts, :validation)
            [] -> Keyword.delete(opts, :validation)
            held -> Keyword.put(opts, :validation, rows(held))
          end

        held_blobs = if opts[:validation], do: blobs(held_data)
        new = if opts[:start], do: [], else: [unread: @formula_places]

        opts =
          new ++
            (opts
             |> Keyword.delete(:model)
             |> Keyword.put(:shares, length(@names))
             |> Keyword.put(:objects, {blobs(data), held_blobs, :position}))

        model = MLP.fit(x, y, opts)
        Map.put(model, :names, @names)

      :logistic ->
        {x, y} = tensors(data)
        lambda = Keyword.get(opts, :lambda, 1.0)
        type = Keyword.get(opts, :type, :f64)
        model = Logistic.fit(x, y, lambda: lambda, type: type)
        Map.merge(model, %{names: @names, lambda: lambda})
    end
  end

  @doc """
  Rows of `{features, won?}` packed as 32-bit floats: `%{x: binary, y: binary, n: rows}`,
  a sixth or so of the memory of the lists. `pack/1` packs, `join/1` puts packs together;
  `train/2` and `evaluate/2` take either. A row can have its objects with it (`{features, won?, Doppelgang.Objects.pack/1}`):
  `objects:` are those of every row then.
  """
  def pack(rows) do
    pack = %{
      x: for(row <- rows, f <- elem(row, 0), into: <<>>, do: <<f * 1.0::float-32-native>>),
      y: for(row <- rows, into: <<>>, do: <<outcome(elem(row, 1))::float-32-native>>),
      n: length(rows)
    }

    if Enum.any?(rows, &(tuple_size(&1) == 3)),
      do: Map.merge(pack, %{objects: Enum.map(rows, &elem(&1, 2)), facts: Objects.version()}),
      else: pack
  end

  @doc "The objects of every row of `data` (a pack, or several): none for rows from before they were kept."
  def blobs({packs, y}) when is_binary(y), do: blobs(packs)
  def blobs([%{x: _} | _] = packs), do: Enum.flat_map(packs, &blobs/1)

  def blobs(%{objects: objects, facts: facts, n: n}),
    do: if(facts == Objects.version(), do: objects, else: List.duplicate(<<>>, n))

  def blobs(%{n: n}), do: List.duplicate(<<>>, n)

  def blobs(rows) when is_list(rows),
    do: Enum.map(rows, &if(tuple_size(&1) == 3, do: elem(&1, 2), else: <<>>))

  @doc "The first `width` columns of every row of a pack (a pack with more inputs than a model takes)."
  def slice(%{n: 0} = pack, _width), do: pack

  def slice(%{x: x, n: n} = pack, width) do
    {t, _} = tensors(pack)
    _ = x

    x = t |> Nx.slice_along_axis(0, width, axis: 1) |> Nx.as_type(:f32) |> Nx.to_binary()
    pack |> Map.delete(:half) |> Map.merge(%{x: x, n: n})
  end

  @doc "The columns of `pack` as `model` takes them (an older net fitted on fewer of the features), by name."
  def restrict(%{n: 0} = pack, _model), do: pack

  def restrict(%{} = pack, model) do
    {t, _} = tensors(pack)
    x = t |> for_model_tensor(model) |> Nx.as_type(:f32) |> Nx.to_binary()
    pack |> Map.delete(:half) |> Map.put(:x, x)
  end

  defp for_model_tensor(x, %{names: names} = model) do
    if length(names) > Nx.axis_size(x, 1), do: x, else: for_model(model, x)
  end

  defp for_model_tensor(x, _model), do: x

  @doc """
  A pack whose rows were `names` as today's (`names/0`), 0 for the inputs that came since at the end; nil if other inputs
  changed. What a row has after the named ones (shares of deck types) stays behind them.
  """
  def filled(pack, @names), do: pack

  def filled(%{n: n} = pack, names) do
    cond do
      not List.starts_with?(@names, names) ->
        nil

      n == 0 ->
        pack

      true ->
        size = bytes(pack)
        {row, known} = {size * width(pack), size * length(names)}
        zeros = :binary.copy(<<0>>, size * (@count - length(names)))

        x =
          for <<old::binary-size(row) <- pack.x>>, into: <<>> do
            <<own::binary-size(known), more::binary>> = old
            <<own::binary, zeros::binary, more::binary>>
          end

        %{pack | x: x}
    end
  end

  @doc "How many columns a row of the pack has."
  def width(%{n: 0}), do: 0
  def width(%{x: x, n: n} = pack), do: div(byte_size(x), bytes(pack) * n)

  @doc "`pack` with its inputs as 16-bit floats: half the room, and networks learn as much from them."
  def halved(%{half: true} = pack), do: pack
  def halved(pack), do: Map.merge(pack, %{x: Doppelgang.Native.half_many(pack.x, 0), half: true})

  def join(packs) do
    full = Enum.filter(packs, &(&1.n > 0))
    halves = Enum.count(full, &(half(&1) == 1))
    # (All alike, or none can be told from another.)
    true = halves in [0, length(full)]
    kind = if halves > 0, do: %{half: true}, else: %{}

    kind =
      if Enum.any?(full, &is_map_key(&1, :objects)),
        do: Map.merge(kind, %{objects: blobs(full), facts: Objects.version()}),
        else: kind

    Map.merge(kind, %{
      x: IO.iodata_to_binary(Enum.map(packs, & &1.x)),
      y: IO.iodata_to_binary(Enum.map(packs, & &1.y)),
      n: Enum.sum(Enum.map(packs, & &1.n))
    })
  end

  @doc """
  The positions of `packs` (each one player's positions of one game, the latest first, as `Doppelgang.Trophy.record/4`
  gives them) as one pack with smoothed targets, TD(lambda): what a position is taught is `lambda` of what the
  next kept position of the game is taught and the rest what `model` makes of that position; the game's last is
  taught its result. A result is one bit for some fifty positions, and says the same of the first as of the last:
  the model's own view a little later says how the game stood, with less luck in it.
  """
  def smoothed(packs, model, lambda) do
    packs = Enum.filter(packs, &(&1.n > 0))
    joined = join(packs)
    if joined.n == 0, do: joined, else: %{joined | y: targets(packs, model, lambda)}
  end

  @doc "The targets of `smoothed/3` alone, for all rows of `packs` one after the other, a binary of floats."
  def targets(packs, model, lambda) do
    values =
      case packs do
        [%{x: _} = first | _] ->
          kind = half(first)

          if Doppelgang.Net.width(model) == width(first),
            do: Doppelgang.Net.score(model, Enum.map(packs, & &1.x), kind, blobs(packs)),
            else:
              packs
              |> join()
              |> tensors()
              |> elem(0)
              |> then(&for_model(model, &1))
              |> then(&Doppelgang.Net.score(model, [Nx.to_binary(&1)], 0, blobs(packs)))
      end

    {targets, _} =
      Enum.map_reduce(packs, values, fn %{n: n, y: <<result::float-32-native, _::binary>>},
                                        values ->
        <<own::binary-size(n * 4), values::binary>> = values
        own = for <<z::float-32-native <- own>>, do: sigmoid(z)

        {taught, _} =
          Enum.map_reduce(Enum.zip([nil | own], own), result, fn {later, _}, next ->
            target = if later == nil, do: result, else: (1 - lambda) * later + lambda * next
            {<<target::float-32-native>>, target}
          end)

        {taught, values}
      end)

    IO.iodata_to_binary(targets)
  end

  @doc """
  One network that is the average of `models`, weight by weight: fits that went on from the same network over
  other draws of the same games. What a single fit makes of a handful of games is left out of it.
  """
  def average([model]), do: model

  def average([first | _] = models) do
    n = length(models)
    models = Enum.map(models, &Doppelgang.Net.pack/1)
    k = byte_size(hd(models).w1)
    true = Enum.all?(models, &(byte_size(&1.w1) == k))

    mean = fn key ->
      [one | rest] = for m <- models, do: Nx.from_binary(m[key], :f32)
      rest |> Enum.reduce(one, &Nx.add/2) |> Nx.divide(n) |> Nx.as_type(:f32) |> Nx.to_binary()
    end

    first =
      if first[:objects], do: %{first | objects: ObjectNet.average(models)}, else: first

    Doppelgang.Net.rounded(%{
      Doppelgang.Net.pack(first)
      | w1: mean.(:w1),
        b1: mean.(:b1),
        w2: mean.(:w2),
        b2: Enum.sum(Enum.map(models, & &1.b2)) / n
    })
  end

  # Rows and answers as `Doppelgang.Value.MLP.fit/3` takes them; several packs need not be put together.
  defp rows(%{x: x, y: y} = pack), do: {{[x], half(pack)}, y}

  # (Packs taught something else than their results.)
  defp rows({packs, y}) when is_binary(y), do: {packs |> rows() |> elem(0), y}

  defp rows([%{x: _} = first | _] = packs) do
    kind = half(first)
    true = Enum.all?(packs, &(half(&1) == kind))
    {{Enum.map(packs, & &1.x), kind}, IO.iodata_to_binary(Enum.map(packs, & &1.y))}
  end

  defp rows(rows), do: tensors(rows)

  defp half(pack), do: if(Map.get(pack, :half, false), do: 1, else: 0)
  defp bytes(pack), do: 4 - 2 * half(pack)

  defp tensors(%{x: x, y: y, n: n} = pack) do
    k = if n == 0, do: 0, else: div(byte_size(x), bytes(pack) * n)
    type = if half(pack) == 1, do: :f16, else: :f32
    x = x |> Nx.from_binary(type) |> Nx.reshape({n, k}) |> Nx.as_type(:f32)
    {x, Nx.from_binary(y, :f32)}
  end

  defp tensors(rows) when is_list(rows) do
    y = Enum.map(rows, fn {_, won} -> outcome(won) end)
    {Nx.tensor(Enum.map(rows, &elem(&1, 0)), type: :f32), Nx.tensor(y, type: :f32)}
  end

  defp outcome(true), do: 1.0
  defp outcome(false), do: 0.0
  defp outcome(chance), do: chance * 1.0

  defp sigmoid(z) when z >= 0, do: 1 / (1 + :math.exp(-z))
  defp sigmoid(z), do: :math.exp(z) / (1 + :math.exp(z))

  ## Evaluation

  @doc """
  How well `model` predicts `rows`: log loss, Brier score, accuracy, the log
  loss of always predicting the average, and a calibration table of
  `{predicted, actual, count}` by tenths of predicted chance.
  """
  def evaluate(_model, %{n: 0}), do: score([])

  def evaluate(model, %{x: _} = packed) do
    {x, y} = tensors(packed)
    x = for_model(model, x)

    p =
      case model do
        %{kind: :mlp} -> MLP.predict_all(model, x, blobs(packed))
        _ -> Logistic.predict(model, x)
      end

    score(Enum.zip(Nx.to_flat_list(p), Nx.to_flat_list(y)))
  end

  def evaluate(model, rows) do
    score(
      for row <- rows, do: {predict(model, elem(row, 0)), if(elem(row, 1), do: 1.0, else: 0.0)}
    )
  end

  @doc """
  Rows of `features/2` (a tensor, one row a position) as `model` takes them:
  for a model fitted on some of them (an older one), its columns, found by name.
  """
  def for_model(%{names: @names}, x), do: x

  def for_model(%{names: names}, x) do
    index = @names |> Enum.with_index() |> Map.new()
    Nx.take(x, Nx.tensor(Enum.map(names, &Map.fetch!(index, &1))), axis: 1)
  end

  def for_model(_model, x), do: x

  # Nothing to judge by: chance level, so no model looks better than another.
  defp score([]) do
    %{
      log_loss: :math.log(2),
      baseline_log_loss: :math.log(2),
      brier: 0.25,
      accuracy: 0.5,
      calibration: []
    }
  end

  defp score(scored) do
    n = length(scored)
    base = Enum.sum(for {_, y} <- scored, do: y) / n
    clip = fn p -> min(max(p, 1.0e-9), 1 - 1.0e-9) end
    loss = fn p, y -> -(y * :math.log(clip.(p)) + (1 - y) * :math.log(1 - clip.(p))) end

    calibration =
      scored
      |> Enum.group_by(fn {p, _} -> min(trunc(p * 10), 9) end)
      |> Enum.sort()
      |> Enum.map(fn {_, group} ->
        m = length(group)
        {Enum.sum(for {p, _} <- group, do: p) / m, Enum.sum(for {_, y} <- group, do: y) / m, m}
      end)

    %{
      log_loss: Enum.sum(for {p, y} <- scored, do: loss.(p, y)) / n,
      baseline_log_loss: Enum.sum(for {_, y} <- scored, do: loss.(base, y)) / n,
      brier: Enum.sum(for {p, y} <- scored, do: (p - y) * (p - y)) / n,
      accuracy:
        Enum.count(scored, fn {p, y} -> (p >= 0.5 and y == 1.0) or (p < 0.5 and y == 0.0) end) / n,
      calibration: calibration
    }
  end

  @doc """
  Each feature's effect in log-odds per unit, and in life points: how much
  life one more of it is worth, judged against the weight on your own life.
  """
  def effects(%{kind: :mlp}), do: []

  def effects(model) do
    per_unit = Enum.zip_with([tl(model.weights), model.sd], fn [w, s] -> w / s end)
    life = hd(per_unit)
    Enum.zip_with([model.names, per_unit], fn [name, w] -> {name, w, w / life} end)
  end

  ## Shape

  @doc "How many hidden units every position network has."
  def units, do: Doppelgang.NetSizes.units(:position)

  @doc """
  `model` in today's shape for environment `set`, saying what it said (`Doppelgang.Widen`): it reads
  all of `names/0` and how much its deck is like each of the set's deck types
  (`Doppelgang.Value.Archetype`), with `units/0` hidden units. A model that isn't an `:mlp`, or was
  fitted on chosen columns, stays as it is.
  """
  def widen(%{kind: :mlp, columns: _} = model, _set), do: model

  def widen(%{kind: :mlp} = model, set) do
    types = Doppelgang.Value.Archetype.size(set)

    model
    |> Doppelgang.Widen.lists(@names, units())
    |> types(types)
    |> Map.put(:archetype, set)
    |> ObjectNet.widen(:position)
  end

  def widen(model, _set), do: model

  # The deck-type inputs behind the named ones. If the set has another number of types now, what was
  # learned about the old ones means nothing: they begin at 0 again.
  defp types(model, k) do
    count = length(@names)

    if Doppelgang.Net.width(model) == count + k do
      model
    else
      model = Doppelgang.Net.unpack(model)
      extend = fn row, fill -> Enum.take(row, count) ++ List.duplicate(fill, k) end

      Doppelgang.Net.pack(%{
        model
        | mean: extend.(model.mean, 1 / max(k, 1)),
          sd: extend.(model.sd, MLP.least_share_sd()),
          w1: Enum.map(model.w1, &extend.(&1, 0.0))
      })
    end
  end

  ## Storage

  @doc "Saves a model to the project's `priv/value_model.etf` (or `path`)."
  def save(model, path \\ "priv/value_model.etf") do
    Doppelgang.Net.write(path, model)
  end

  @doc """
  Loads the saved model (or the one at `path`). A model fitted on other
  features than today's `features/2` (an older one) gets those it was fitted
  on, found by name: `:picks` of `names/0`, or if it needs others, `:columns`
  of `all_names/0`.
  """
  def load(path \\ nil) do
    ((path && to_string(path)) || Path.join(:code.priv_dir(:doppelgang), "value_model.etf"))
    |> Doppelgang.Net.read!()
    |> columns()
    |> shares()
  end

  # Networks from before `MLP.least_share_sd/0` that read a deck's type (after the features).
  defp shares(%{archetype: _, kind: :mlp, sd: sd} = model) do
    {features, types} = sd |> Doppelgang.Net.list() |> Enum.split(length(model.names))

    %{
      model
      | sd: Doppelgang.Net.floats(features ++ Enum.map(types, &max(&1, MLP.least_share_sd())))
    }
  end

  defp shares(model), do: model

  defp columns(%{columns: _} = model), do: model
  defp columns(%{names: @names} = model), do: model

  defp columns(%{names: names} = model) do
    if Enum.all?(names, &(&1 in @names)) do
      index = @names |> Enum.with_index() |> Map.new()
      Map.put(model, :picks, Enum.map(names, &Map.fetch!(index, &1)))
    else
      index = @names |> Enum.with_index() |> Map.new()
      Map.put(model, :columns, Enum.map(names, &Map.fetch!(index, &1)))
    end
  end

  defp columns(model), do: model
end
