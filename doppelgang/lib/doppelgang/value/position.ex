defmodule Doppelgang.Value.Position do
  @moduledoc """
  What the position network reads beyond the counts of `Doppelgang.Value.features/2`: for each side what its cards
  are worth in its own deck, the race, the combat to come, the mana to come, what keeps giving, what is left to draw and
  to answer with, and what both decks are made of (decklists are open). Everything describes; what matters, and how much,
  is the network's to learn.

  `side_names/0` for each side ("my ...", "their ..."), then `shared_names/0`, in `features/2`'s order. Add names at the
  END of a list and `Doppelgang.Value.widen/2` gives every network the new inputs.
  """

  alias Doppelgang.{Card, Characteristics, State, Synergy, Traits, Worth}
  alias Doppelgang.Agents.Ready

  @side_keys ~w(
    board_worth best_worth second_worth hand_worth hand_best_worth hand_castable_worth hand_stuck_worth
    graveyard_worth library_worth library_best_worth
    biggest_value average_power small_creatures big_creatures tough_creatures fliers reachers haste_creatures
    vigilant_creatures defenders double_strikers warded unblockable token_power counters_on_board modified
    legendaries same_type artifacts enchantments equipment equipped auras vehicles planeswalkers
    lands_next mana_next mana_rocks_and_dorks tapped_lands land_drop_left colours_open colours_missing
    hand_off_colour hand_too_dear hand_two_spells dearest_castable mana_played land_chance_next spell_chance_next
    attack_through attack_air attack_all clock_ground clock_air safe_attackers bad_attackers good_blockers
    ready_blockers swing_back lethal_now lethal_next lifelink_ready attackers_now
    draw_engines token_engines damage_engines life_engines growth_engines removal_engines anthems sacrifice_outlets
    activated_open
    graveyard_usable graveyard_recursion recursion_in_hand graveyard_size
    answers_creature answers_artifact answers_enchantment answers_walker answers_left sweepers_left counters_left
    answers_for_best fast_answers_open tricks_open flash_open counterspell_open
    library_left_threats library_left_draw library_left_lands turns_to_deck
    poison experience monarch_mine blessing ring speed cant_lose untouchable extra_turns mulligans
    stack_mine tokens_total
    deck_mana_value deck_creatures deck_removal deck_counterspells deck_sweepers deck_tricks deck_draw deck_fast
    deck_fliers deck_lands deck_worth_spread
  )a

  # Keyword abilities of a side's creatures, printed or granted (`Characteristics.keywords/2`): how many have
  # each, where no older input counts them, and their power together.
  @board_keywords ~w(flying first_strike double_strike deathtouch haste hexproof indestructible lifelink menace reach
                     trample vigilance defender prowess ward shroud protection unblockable infect toxic shadow
                     cant_block cant_attack doesnt_untap attacks_each_combat exalted fear intimidate skulk landwalk
                     horsemanship)a
  @counted_before ~w(flying reach haste vigilance defender double_strike unblockable)a
  @keyword_counts for k <- @board_keywords, k not in @counted_before, do: {k, :"with_#{k}"}
  @keyword_powers for k <- @board_keywords, do: {k, :"power_with_#{k}"}
  # What a side's permanents mean (`Doppelgang.Terms`, by `Traits.meanings/0`): how many tax, cheapen, copy, let
  # cards be played from elsewhere, force combat, go through stages, have a drawback, ...
  @meanings for m <- Traits.meanings(), do: {m, :"board_#{m}"}
  # How far the staged ones are, what waits in exile, what can be used once and wasn't yet, and how much is taxed.
  @stage_keys ~w(saga_chapters class_levels level_counters exile_playable exile_suspended exile_size once_unused
                 exhaust_unused tax_amount discount_amount toxic_total)a
  # What isn't a creature but can make itself one for a turn (a Vehicle to crew, 702.122; a land that animates):
  # how many, their power, how many of them the side's untapped creatures could crew now, and the power those have.
  @dormant_keys ~w(dormant_fighters dormant_power dormant_crewable crew_power_open)a
  # What a side's planeswalkers have to give (606): the loyalty on them together and on the one with most, how
  # many could still use an ability this turn (the side's own turn, none used yet, 606.3), how many can pay the
  # dearest of their abilities, and the opposing power that could attack them next (506.3).
  @walker_keys ~w(loyalty loyalty_most walkers_unused walkers_at_their_last loyalty_under_attack)a
  @more_keys Enum.map(@keyword_counts, &elem(&1, 1)) ++
               Enum.map(@keyword_powers, &elem(&1, 1)) ++
               Enum.map(@meanings, &elem(&1, 1)) ++ @stage_keys ++ @dormant_keys ++ @walker_keys
  @side Enum.map(@side_keys ++ @more_keys, &Atom.to_string/1)
  @no_keywords List.duplicate(0.0, length(@keyword_counts) + length(@keyword_powers))
  @no_meanings List.duplicate(0.0, length(@meanings))

  @shared [
    "upkeep or draw",
    "first main",
    "combat",
    "blocks declared",
    "second main",
    "end step",
    "stack size",
    "attackers",
    "blockers",
    "I went first",
    "turns left",
    "race",
    "race in the air",
    "worth on board difference",
    "worth in hand difference",
    "worth left difference",
    "my answers × their best",
    "their answers × my best",
    "my engines - theirs",
    "cards difference",
    "mana next difference",
    "swing back is lethal",
    "my blockers - their attackers"
  ]

  # What is to come if nothing changes, for each side, then for both.
  @ahead [
    "turns left to live",
    "gain a turn",
    "draws that win",
    "draws that save",
    "damage that can be stopped",
    "creatures that can't fight",
    "lost to a sweeper",
    "best card left to draw",
    "answers to their best left card",
    "best next play",
    "reach outside combat",
    "life lost lately",
    "spells cast lately",
    "unspent mana lately",
    "damage to creatures lately",
    "chump blocks before death",
    "plays not made",
    "tricks open",
    "cards held for long",
    "share of hand held for long"
  ]
  @both [
    "board is stuck",
    "who wins if stuck",
    "sweeper balance",
    "life lost lately difference",
    "gain a turn difference",
    "draws that win difference"
  ]
  # How far a side's permanents are on the way to what they have with more counters or levels (`Doppelgang.Steps.side/1`).
  # (Last of all: what was saved before they came is filled up with zeros.)
  @steps ["steps reached", "steps ahead", "steps missing", "steps on the way", "steps counters"]

  def side_names, do: @side
  def shared_names, do: @shared

  def names,
    do:
      Enum.map(@side, &"my #{&1}") ++
        Enum.map(@side, &"their #{&1}") ++
        @shared ++
        Enum.map(Synergy.group_names(), &"my board together: #{&1}") ++
        Enum.map(Synergy.group_names(), &"their board together: #{&1}") ++
        Enum.map(Synergy.group_names(), &"my board and hand together: #{&1}") ++
        Enum.map(@ahead, &"my #{&1}") ++
        Enum.map(@ahead, &"their #{&1}") ++
        @both ++
        Enum.map(@steps, &"my #{&1}") ++ Enum.map(@steps, &"their #{&1}")

  @doc "The inputs (`names/0`) of the position in `state`, from `me`'s side."
  def features(%State{} = state, me) do
    them = State.next_player(state, me)
    boards = Map.new([me, them], &{&1, board(state, &1)})
    mine = side(state, me, boards[me], boards[them])
    theirs = side(state, them, boards[them], boards[me])
    on = fn p -> for o <- boards[p].others, do: o.card end
    held = for o <- State.player(state, me).hand, not Card.land?(o.card), do: o.card
    here = on.(me)

    list(mine) ++
      list(theirs) ++
      Enum.map(shared(state, me, mine, theirs), &number/1) ++
      Synergy.group(here) ++
      Synergy.group(on.(them)) ++
      Synergy.group(here ++ held) ++
      to_come(state, {me, boards[me], mine}, {them, boards[them], theirs}) ++
      steps(boards[me]) ++ steps(boards[them])
  end

  defp list(side), do: Enum.map(@side_keys, &number(Map.fetch!(side, &1))) ++ side.more

  defp steps(b), do: Enum.map(Doppelgang.Steps.side(b.traits ++ b.land_traits), &number/1)

  defp number(true), do: 1.0
  defp number(false), do: 0.0
  defp number(nil), do: 0.0
  defp number(n), do: n * 1.0

  ## A side's permanents, looked at once

  defp board(s, p) do
    own = Enum.filter(s.battlefield, &(&1.controller == p))
    {lands, others} = Enum.split_with(own, &Card.land?(&1.card))

    creatures =
      for o <- own, Characteristics.creature?(s, o) do
        {power, toughness} = Characteristics.power_toughness(s, o)
        keywords = Characteristics.keywords(s, o)
        damage = max(power || 0, 0) * if(:double_strike in keywords, do: 2, else: 1)

        %{
          o: o,
          power: max(power || 0, 0),
          toughness: toughness || 0,
          left: (toughness || 0) - (Map.get(o, :damage) || 0),
          keywords: keywords,
          damage: damage,
          ready:
            not o.tapped and (not o.summoning_sick or :haste in keywords) and
              :defender not in keywords,
          untapped: not o.tapped,
          flying: :flying in keywords,
          worth: Worth.of(s, o.owner, o.card.name)
        }
      end

    %{
      own: own,
      lands: lands,
      others: others,
      creatures: creatures,
      traits: Enum.map(others, &{&1, Traits.of(&1.card)}),
      # Lands that do more than make mana are read for what they mean too.
      land_traits: for(o <- lands, :basic not in o.card.supertypes, do: {o, Traits.of(o.card)})
    }
  end

  ## One side

  defp side(s, p, b, foe) do
    player = State.player(s, p)
    q = State.next_player(s, p)
    worth = fn o -> Worth.of(s, p, o.card.name) end
    hand = Enum.map(player.hand, &{&1, Traits.of(&1.card), worth.(&1)})
    {hand_lands, spells} = Enum.split_with(hand, fn {_, t, _} -> t.land end)
    library = Enum.map(player.library, &{Traits.of(&1.card), worth.(&1)})
    left = max(length(library), 1)
    traits = Enum.map(b.traits, &elem(&1, 1))
    count = fn list, key -> Enum.count(list, & &1[key]) end

    untapped = Enum.reject(b.lands, & &1.tapped)
    sources = Enum.map(b.lands, &land_colours/1)
    colours = sources |> List.flatten() |> Enum.uniq()
    makers = Enum.count(traits, & &1.ramps)
    mana = length(b.lands) + makers
    drop? = player.lands_played == 0
    next = mana + if(hand_lands != [], do: 1, else: 0)
    payable? = fn t -> t.colours -- colours == [] end
    {castable, stuck} = Enum.split_with(spells, fn {_, t, _} -> t.mv <= next and payable?.(t) end)
    now = length(untapped)

    open = fn key ->
      Enum.count(spells, fn {_, t, _} -> t[key] and t.mv <= now and payable?.(t) end)
    end

    costs = spells |> Enum.map(fn {_, t, _} -> t.mv end) |> Enum.sort()

    worths = b.others |> Enum.map(&Worth.of(s, &1.owner, &1.card.name)) |> Enum.sort(:desc)
    hand_worths = Enum.map(spells, &elem(&1, 2))
    c = b.creatures
    combat = combat(c, foe.creatures)
    back = combat(foe.creatures, c)
    buried = Enum.map(player.graveyard, &{Traits.of(&1.card), worth.(&1)})
    reach = fn key -> Enum.count(spells, fn {_, t, _} -> t[key] end) end
    ahead = fn key -> Enum.count(library, fn {t, _} -> t[key] end) end
    answers = reach.(:removal) + ahead.(:removal)
    has = fn k -> Enum.count(c, &(k in &1.keywords)) end
    life = State.player(s, q).life
    air = combat.air

    deck =
      Enum.map(hand, fn {_, t, w} -> {t, w} end) ++
        library ++ buried ++ Enum.map(b.traits, fn {o, t} -> {t, worth.(o)} end)

    deck_spells = Enum.reject(deck, fn {t, _} -> t.land end)

    share = fn key ->
      Enum.count(deck_spells, fn {t, _} -> t[key] end) / max(length(deck_spells), 1)
    end

    types = c |> Enum.flat_map(& &1.o.card.subtypes) |> Enum.frequencies() |> Map.values()

    %{
      board_worth: sum(worths),
      best_worth: Enum.at(worths, 0, 0.0),
      second_worth: Enum.at(worths, 1, 0.0),
      hand_worth: sum(hand_worths),
      hand_best_worth: Enum.max(hand_worths, fn -> 0.0 end),
      hand_castable_worth: sum(Enum.map(castable, &elem(&1, 2))),
      hand_stuck_worth: sum(Enum.map(stuck, &elem(&1, 2))),
      graveyard_worth: sum(Enum.map(buried, &elem(&1, 1))) |> cap(20),
      library_worth: sum(Enum.map(library, &elem(&1, 1))) / left,
      library_best_worth: library |> Enum.map(&elem(&1, 1)) |> Enum.max(fn -> 0.0 end),
      biggest_value: c |> Enum.map(&(&1.damage + &1.toughness / 2)) |> Enum.max(fn -> 0 end),
      average_power: sum(Enum.map(c, & &1.power)) / max(length(c), 1),
      small_creatures: Enum.count(c, &(&1.power <= 1)),
      big_creatures: Enum.count(c, &(&1.power >= 4)),
      tough_creatures: Enum.count(c, &(&1.toughness >= 4)),
      fliers: has.(:flying),
      reachers: has.(:reach),
      haste_creatures: has.(:haste),
      vigilant_creatures: has.(:vigilance),
      defenders: has.(:defender),
      double_strikers: has.(:double_strike),
      warded: Enum.count(traits, & &1.protected),
      unblockable: has.(:unblockable),
      token_power: c |> Enum.filter(& &1.o.token) |> Enum.map(& &1.power) |> sum(),
      counters_on_board:
        b.others
        |> Enum.flat_map(&Map.values(&1.counters))
        |> Enum.filter(&is_number/1)
        |> sum()
        |> cap(30),
      modified: modified(s, c),
      legendaries: count.(traits, :legendary),
      same_type: Enum.max(types, fn -> 0 end),
      artifacts: count.(traits, :artifact),
      enchantments: count.(traits, :enchantment),
      equipment: count.(traits, :equipment),
      equipped: Enum.count(b.traits, fn {o, t} -> t.equipment and o.attached_to != nil end),
      auras: count.(traits, :aura),
      vehicles: count.(traits, :vehicle),
      planeswalkers: count.(traits, :planeswalker),
      lands_next: length(b.lands) + if(hand_lands != [] and drop?, do: 1, else: 0),
      mana_next: next,
      mana_rocks_and_dorks: makers,
      tapped_lands: length(b.lands) - now,
      land_drop_left: drop? and hand_lands != [],
      colours_open: untapped |> Enum.flat_map(&land_colours/1) |> Enum.uniq() |> length(),
      colours_missing:
        spells
        |> Enum.flat_map(fn {_, t, _} -> t.colours -- colours end)
        |> Enum.uniq()
        |> length(),
      hand_off_colour: Enum.count(spells, fn {_, t, _} -> not payable?.(t) end),
      hand_too_dear: Enum.count(spells, fn {_, t, _} -> t.mv > next end),
      hand_two_spells: match?([a, b | _] when a + b <= next, costs),
      dearest_castable: castable |> Enum.map(fn {_, t, _} -> t.mv end) |> Enum.max(fn -> 0 end),
      mana_played: sum(Enum.map(traits, & &1.mv)) + sum(Enum.map(buried, fn {t, _} -> t.mv end)),
      land_chance_next: ahead.(:land) / left,
      spell_chance_next: Enum.count(library, fn {t, _} -> not t.land and t.mv <= next end) / left,
      attack_through: combat.through,
      attack_air: air,
      attack_all: combat.all,
      clock_ground: clock(life, combat.through),
      clock_air: clock(life, air),
      safe_attackers: combat.safe,
      bad_attackers: combat.bad,
      good_blockers: back.stopped,
      ready_blockers: Enum.count(c, & &1.untapped),
      swing_back: back.all,
      lethal_now: combat.through >= life,
      lethal_next: combat.all >= life,
      lifelink_ready:
        c
        |> Enum.filter(&(&1.ready and :lifelink in &1.keywords))
        |> Enum.map(& &1.damage)
        |> sum(),
      attackers_now: Enum.count(s.attackers, fn id -> Enum.any?(c, &(&1.o.id == id)) end),
      draw_engines: count.(traits, :draws_again),
      token_engines: count.(traits, :makes_tokens_again),
      damage_engines: count.(traits, :damage_again),
      life_engines: count.(traits, :gains_again),
      growth_engines: count.(traits, :grows_again),
      removal_engines: count.(traits, :removes_again),
      anthems: count.(traits, :static),
      sacrifice_outlets: count.(traits, :sacrifices),
      activated_open: if(now > 0, do: sum(Enum.map(traits, & &1.activated)), else: 0),
      graveyard_usable: Enum.count(buried, fn {t, _} -> t.from_graveyard end),
      graveyard_recursion: Enum.count(traits, & &1.digs),
      recursion_in_hand: reach.(:digs),
      graveyard_size: length(buried),
      answers_creature: reach.(:hits_creature),
      answers_artifact: reach.(:hits_artifact),
      answers_enchantment: reach.(:hits_enchantment),
      answers_walker: reach.(:hits_walker),
      answers_left: answers,
      sweepers_left: reach.(:sweeps) + ahead.(:sweeps),
      counters_left: reach.(:counterspell) + ahead.(:counterspell),
      answers_for_best: min(answers, 5) * best_worth(foe),
      fast_answers_open: open.(:fast_removal),
      tricks_open: open.(:trick),
      flash_open: open.(:fast),
      counterspell_open: open.(:counterspell),
      library_left_threats: ahead.(:creature),
      library_left_draw: ahead.(:draws),
      library_left_lands: ahead.(:land),
      turns_to_deck: min(length(player.library), 20),
      poison: player.poison,
      experience: player.experience,
      monarch_mine: s.monarch == p,
      blessing: player.blessing,
      ring: player.ring,
      speed: player.speed || 0,
      cant_lose: State.player_has?(s, p, :cant_lose),
      untouchable: State.protected_player?(s, p),
      extra_turns: Enum.count(s.extra_turns, &(&1 == p)),
      mulligans: player.mulligans,
      stack_mine: Enum.count(s.stack, &(&1.controller == p)),
      tokens_total: Enum.count(b.others, & &1.token),
      deck_mana_value:
        sum(Enum.map(deck_spells, fn {t, _} -> t.mv end)) / max(length(deck_spells), 1),
      deck_creatures: share.(:creature),
      deck_removal: share.(:removal),
      deck_counterspells: share.(:counterspell),
      deck_sweepers: share.(:sweeps),
      deck_tricks: share.(:trick),
      deck_draw: share.(:draws),
      deck_fast: share.(:fast),
      deck_fliers: share.(:flier),
      deck_lands: Enum.count(deck, fn {t, _} -> t.land end) / max(length(deck), 1),
      deck_worth_spread: spread(Enum.map(deck_spells, &elem(&1, 1)))
    }
    |> then(&Map.put(&1, :more, more(s, player, b)))
  end

  # The inputs added after the first ones (`@more_keys`, in that order): all from what lies open (the
  # battlefield, exile, counters).
  defp more(s, player, b) do
    keywords =
      Enum.reduce(b.creatures, %{}, fn c, acc ->
        heads = Enum.map(c.keywords, &if(is_tuple(&1), do: elem(&1, 0), else: &1))
        heads = if c.o.card.ward, do: [:ward | heads], else: heads

        Enum.reduce(Enum.uniq(heads), acc, fn k, acc ->
          case acc do
            %{^k => {n, power}} -> %{acc | k => {n + 1, power + c.power}}
            _ -> Map.put(acc, k, {1, c.power})
          end
        end)
      end)

    permanents = b.traits ++ b.land_traits

    means =
      Enum.reduce(permanents, %{}, fn {_, t}, acc ->
        Enum.reduce(t.means, acc, fn m, acc -> Map.update(acc, m, 1, &(&1 + 1)) end)
      end)

    marked = for %{counters: counters} <- b.others, counters != %{}, do: counters

    counters = fn kind ->
      sum(for %{^kind => n} <- marked, is_integer(n), do: n)
    end

    stages = [
      # @stage_keys, in order.
      counters.(:lore),
      sum(for o <- b.own, o.class_level > 1, do: o.class_level - 1),
      counters.(:level),
      Enum.count(player.exile, &(&1.may_cast != nil)),
      Enum.count(player.exile, &(is_integer(&1.counters[:time]) and &1.counters[:time] > 0)),
      cap(length(player.exile), 30),
      sum(
        for {o, %{once: [_ | _] = once}} <- permanents,
            a <- once,
            {:once, o.id, a} not in s.activated,
            do: 1
      ),
      sum(
        for {o, %{exhaust: [_ | _] = lines}} <- permanents,
            line <- lines,
            {o.id, line} not in s.exhausted,
            do: 1
      ),
      sum(for {_, t} <- permanents, do: t.taxing),
      sum(for {_, t} <- permanents, do: t.cheapening),
      sum(for c <- b.creatures, {:toxic, n} <- c.keywords, is_integer(n), do: n)
    ]

    with_keywords =
      if keywords == %{} do
        @no_keywords
      else
        Enum.map(@keyword_counts, fn {k, _} ->
          case keywords do
            %{^k => {n, _}} -> n * 1.0
            _ -> 0.0
          end
        end) ++
          Enum.map(@keyword_powers, fn {k, _} ->
            case keywords do
              %{^k => {_, power}} -> power * 1.0
              _ -> 0.0
            end
          end)
      end

    meant =
      if means == %{} do
        @no_meanings
      else
        Enum.map(@meanings, fn {m, _} ->
          case means do
            %{^m => n} -> n * 1.0
            _ -> 0.0
          end
        end)
      end

    with_keywords ++
      meant ++ Enum.map(stages, &number/1) ++ dormant(s, b) ++ walkers(s, player, b)
  end

  # @walker_keys, in order.
  defp walkers(s, player, b) do
    walkers = for o <- b.others, :planeswalker in o.card.types, do: o

    if walkers == [] do
      [0.0, 0.0, 0.0, 0.0, 0.0]
    else
      loyalty = fn o -> max(Map.get(o.counters, :loyalty, 0), 0) end
      mine? = s.active == player.id
      unused = Enum.count(walkers, &(mine? and {:loyalty, &1.id} not in s.activated))

      last =
        Enum.count(walkers, fn o ->
          costs =
            for %{loyalty: true, cost: cost} <- Characteristics.abilities(s, o),
                {:remove_counters, :loyalty, n} <- cost,
                is_integer(n),
                do: n

          costs != [] and loyalty.(o) >= Enum.max(costs)
        end)

      foe = State.next_player(s, player.id)

      threat =
        sum(
          for o <- s.battlefield,
              o.controller == foe,
              Characteristics.creature?(s, o),
              not Characteristics.has?(s, o, :defender),
              do: max(Characteristics.power(s, o) || 0, 0)
        )

      total = sum(Enum.map(walkers, loyalty))

      [
        cap(total, 30) * 1.0,
        (walkers |> Enum.map(loyalty) |> Enum.max()) * 1.0,
        unused * 1.0,
        last * 1.0,
        min(threat, total) * 1.0
      ]
    end
  end

  # @dormant_keys, in order.
  defp dormant(s, b) do
    open = sum(for c <- b.creatures, c.untapped, do: c.power)

    fighters =
      for o <- b.own,
          :basic not in o.card.supertypes,
          ability <- Enum.take(Ready.dormant(s, o), 1),
          do: {elem(Ready.size(s, o, ability), 0), Ready.crew(ability)}

    [
      length(fighters) * 1.0,
      sum(for {power, _} <- fighters, do: max(power, 0)) * 1.0,
      Enum.count(fighters, fn {_, crew} -> crew <= open end) * 1.0,
      open * 1.0
    ]
  end

  defp best_worth(b),
    do: b.creatures |> Enum.map(&max(&1.worth + &1.damage / 2, 0.0)) |> Enum.max(fn -> 0.0 end)

  defp modified(s, creatures), do: Enum.count(creatures, &Characteristics.modified?(s, &1.o))

  defp land_colours(o) do
    for %{kind: :mana, add: add} <- Card.abilities(o.card),
        key <- Map.keys(add),
        c <- Doppelgang.Mana.colours_of(key),
        uniq: true,
        do: c
  end

  # What `attackers` could do to a side with `defenders`, simply: each blocker stops one attacker it can
  # block, the hardest hitters first; fliers only by fliers and reach.
  defp combat(attackers, defenders) do
    ready = Enum.filter(attackers, & &1.ready)
    blockers = Enum.filter(defenders, & &1.untapped)
    sky = Enum.count(blockers, &(&1.flying or :reach in &1.keywords))
    hits = fn list -> list |> Enum.map(& &1.damage) |> Enum.sort(:desc) end
    {fliers, ground} = Enum.split_with(ready, &(&1.flying or :unblockable in &1.keywords))
    air = fliers |> hits.() |> Enum.drop(sky) |> sum()
    through = air + (ground |> hits.() |> Enum.drop(length(blockers)) |> sum())

    judged =
      for a <- ready do
        can = Enum.filter(blockers, &(not a.flying or &1.flying or :reach in &1.keywords))
        dies? = Enum.any?(can, &kills?(&1, a))
        {dies?, Enum.any?(can, &(kills?(&1, a) and not kills?(a, &1)))}
      end

    %{
      air: air,
      through: through,
      all:
        attackers |> Enum.reject(&(:defender in &1.keywords)) |> Enum.map(& &1.damage) |> sum(),
      safe: Enum.count(judged, fn {dies?, _} -> not dies? end),
      bad: Enum.count(judged, fn {_, free?} -> free? end),
      stopped: Enum.count(judged, fn {_, free?} -> free? end)
    }
  end

  defp kills?(a, b),
    do:
      :indestructible not in b.keywords and a.power > 0 and
        (a.power >= b.left or :deathtouch in a.keywords)

  defp clock(life, damage), do: min(max(life, 0) / max(damage, 0.5), 20.0)

  ## What is to come

  defp to_come(s, {_, _, mine} = me, {_, _, theirs} = them) do
    past = lately(s)
    a = ahead(s, me, them, past)
    b = ahead(s, them, me, past)
    [live, gain, outs | _] = a
    [_, their_gain, their_outs | _] = b

    engines =
      mine.library_worth - theirs.library_worth + (mine.turns_to_deck - theirs.turns_to_deck) / 10

    stuck = if mine.safe_attackers == 0 and theirs.safe_attackers == 0, do: 1.0, else: 0.0

    (a ++
       b ++
       [
         stuck,
         stuck * (engines + gain - their_gain),
         Enum.at(b, 6) - Enum.at(a, 6),
         Enum.at(b, 11) - Enum.at(a, 11),
         gain - their_gain,
         outs - their_outs + 0.0 * live
       ])
    |> Enum.map(&number/1)
  end

  defp ahead(s, {p, b, x}, {q, foe, y}, past) do
    player = State.player(s, p)
    enemy = State.player(s, q)
    library = Enum.map(player.library, &{Traits.of(&1.card), Worth.of(s, p, &1.card.name)})
    n = max(length(library), 1)
    castable = fn t -> t.mv <= x.mana_next end
    face = fn t -> if t.burns_face, do: 3, else: 0 end
    pressure = max(y.attack_through, 0)

    hand =
      for o <- player.hand,
          t = Traits.of(o.card),
          not t.land,
          do: {t, Worth.of(s, p, o.card.name)}

    threat? = y.attack_all >= player.life

    # A draw wins if with it this turn's or the next attack is enough; it saves if it can stop, sweep or block.
    wins =
      Enum.count(library, fn {t, _} ->
        castable.(t) and
          x.attack_through + face.(t) + if(t.trick or t.bounces or t.removal, do: 2, else: 0) >=
            enemy.life
      end)

    saves =
      if threat?,
        do:
          Enum.count(library, fn {t, _} ->
            castable.(t) and
              (t.sweeps or t.fast_removal or t.removal or (t.creature and t.toughness >= 3))
          end),
        else: 0

    best_left = library |> Enum.map(&elem(&1, 1)) |> Enum.max(fn -> 0.0 end)

    their_best =
      enemy.library
      |> Enum.map(&{Traits.of(&1.card), Worth.of(s, q, &1.card.name)})
      |> Enum.max_by(&elem(&1, 1), fn -> nil end)

    answers =
      case their_best do
        nil ->
          0

        {t, _} ->
          Enum.count(hand ++ library, fn {a, _} ->
            a.counterspell or a.sweeps or
              (a.removal and
                 ((t.creature and a.hits_creature) or (t.artifact and a.hits_artifact) or
                    (t.enchantment and a.hits_enchantment) or (t.planeswalker and a.hits_walker)))
          end)
      end

    engines =
      x.draw_engines + x.token_engines + x.damage_engines + x.growth_engines + x.removal_engines +
        x.life_engines / 2

    lost = Map.get(past, {:lost, p}, 0)
    cast = Map.get(past, {:cast, p}, 0)
    bodies = Enum.map(b.creatures, &(&1.power + &1.toughness / 2 + 0.0))

    [
      min(max(player.life, 0) / max(pressure, 0.5), 20.0),
      engines + x.library_worth + x.mana_next / 6,
      wins / n,
      saves / n,
      Enum.sum(
        for c <- foe.creatures |> Enum.sort_by(&(-&1.damage)) |> Enum.take(x.ready_blockers),
            do: c.damage
      ),
      Enum.count(b.creatures, fn c ->
        foe.creatures != [] and Enum.all?(foe.creatures, &(kills?(&1, c) and not kills?(c, &1)))
      end),
      Enum.sum(bodies),
      best_left,
      answers / 5,
      hand
      |> Enum.filter(fn {t, _} -> castable.(t) end)
      |> Enum.map(&elem(&1, 1))
      |> Enum.max(fn -> 0.0 end),
      Enum.sum(Enum.map(hand, fn {t, _} -> if castable.(t), do: face.(t), else: 0 end)) +
        2 * x.damage_engines,
      lost,
      cast,
      max(x.mana_next * 2 - Map.get(past, {:mana, p}, 0), 0) / 5,
      Map.get(past, {:hurt, p}, 0) / 5,
      min(x.ready_blockers, 10) / 5,
      # Cards of this hand its player could have cast with the mana they left: a guess at a hand full of them is an
      # unlikely one, and in a real one they are kept for something.
      Enum.count(hand, fn {t, _} -> not t.fast and t.mv > 0 and t.mv <= untapped(b) end),
      Enum.count(hand, fn {t, _} -> t.fast and t.mv <= untapped(b) end),
      # Cards kept through the last turns: what isn't played is a trick, an answer, or too dear.
      max(length(player.hand) - Map.get(past, {:drew, p}, 0), 0),
      max(length(player.hand) - Map.get(past, {:drew, p}, 0), 0) / max(length(player.hand), 1)
    ]
  end

  defp untapped(b), do: Enum.count(b.lands, &(not &1.tapped))

  # What happened in the last two turns, from the log everybody sees.
  defp lately(s) do
    s.events
    |> Enum.reduce_while({0, %{}}, fn
      {:turn, _, _}, {turns, acc} ->
        if turns >= 2, do: {:halt, {turns, acc}}, else: {:cont, {turns + 1, acc}}

      {:damage_to_player, _, _, p, n}, {t, acc} when is_integer(n) ->
        {:cont, {t, Map.update(acc, {:lost, p}, n, &(&1 + n))}}

      {:draw, p}, {t, acc} ->
        {:cont, {t, Map.update(acc, {:drew, p}, 1, &(&1 + 1))}}

      {:cast, p, name, _}, {t, acc} ->
        {:cont,
         {t,
          acc
          |> Map.update({:cast, p}, 1, &(&1 + 1))
          |> Map.update({:mana, p}, cost(name), &(&1 + cost(name)))}}

      {:damage_to_permanent, _, _, _, p, n}, {t, acc} when is_integer(n) ->
        {:cont, {t, Map.update(acc, {:hurt, p}, n, &(&1 + n))}}

      _, acc ->
        {:cont, acc}
    end)
    |> elem(1)
  end

  defp cost(name),
    do: if(is_binary(name) and Card.card?(name), do: Traits.of(Card.get(name)).mv, else: 0)

  ## Both sides

  defp shared(s, me, mine, theirs) do
    engines = fn x ->
      x.draw_engines + x.token_engines + x.damage_engines + x.life_engines + x.growth_engines +
        x.removal_engines
    end

    mana = fn x -> x.mana_next end

    [
      s.step in [:untap, :upkeep, :draw],
      s.step == :main1,
      s.step in [:beginning_of_combat, :declare_attackers],
      s.step in [:declare_blockers, :first_strike_damage, :combat_damage, :end_of_combat],
      s.step == :main2,
      s.step in [:end, :cleanup],
      length(s.stack),
      length(s.attackers),
      length(s.blocks),
      hd(s.order) == me,
      max(s.most_turns - s.turn, 0) / 10,
      theirs.clock_ground - mine.clock_ground,
      theirs.clock_air - mine.clock_air,
      mine.board_worth - theirs.board_worth,
      mine.hand_worth - theirs.hand_worth,
      mine.library_worth - theirs.library_worth,
      mine.answers_for_best,
      theirs.answers_for_best,
      engines.(mine) - engines.(theirs),
      length(State.player(s, me).hand) - length(State.player(s, State.next_player(s, me)).hand),
      mana.(mine) - mana.(theirs),
      mine.swing_back >= State.player(s, me).life,
      mine.ready_blockers - theirs.safe_attackers
    ]
  end

  defp sum([]), do: 0.0
  defp sum(xs), do: Enum.sum(xs)
  defp cap(x, most), do: min(x, most)

  defp spread([]), do: 0.0

  defp spread(xs) do
    m = Enum.sum(xs) / length(xs)
    :math.sqrt(Enum.sum(Enum.map(xs, &((&1 - m) ** 2))) / length(xs))
  end
end
