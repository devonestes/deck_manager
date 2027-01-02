defmodule Doppelgang.Agents.Student do
  @moduledoc """
  Small networks that like some options of a choice better than others, from cheap inputs of the position and the
  option (`features/3`): one for each kind of choice that is asked often, one for all others.

  They learn from `Doppelgang.Agents.Lessons` (`train/3`, `Doppelgang.PlayFit`) how much better an option is than the
  average of its decision, and `Doppelgang.Agents.Learn` adds what they like to what the lookahead says (`likings/5`). Where
  a network has shown on decisions it hadn't seen that it chooses better than the bot did, it leads (`leads/3`): its
  favourite is where that choice starts, with no costs made by hand on top.
  """

  alias Doppelgang.{
    Card,
    Characteristics,
    NetSizes,
    ObjectNet,
    Objects,
    Steps,
    Synergy,
    Traits,
    Worth
  }

  alias Doppelgang.Agents.{Facts, Lessons, Option, Ready}
  alias Doppelgang.Value.MLP

  # The least gain on held-out choices that counts as one (log loss).
  @gain 0.0005
  # On few it must be more: a game's choices end alike, whatever they were worth.
  @luck 2.0

  @pieces [:priority, :target, :discard, :spell, :block, :choice, :attack]
  @names ~w(known mine cost power toughness creature spell land other tapped prior pass turn my_life their_life hand
            lands my_creatures their_creatures my_turn late_step) ++
           Enum.map(Traits.names(), &"option: #{&1}") ++
           ~w(worth worth_over_hand worth_over_board best_in_hand best_on_their_board cost_over_open open_after
              open_mana others_castable_after others_castable colours_ok can_wait their_open their_hand
              their_instants their_counterspells their_tricks their_removal my_power their_power my_ready their_ready
              power_over_their_life power_over_my_life biggest_mine biggest_theirs damage_on_it counters_on_it
              worn_by_it is_token is_attacking is_blocking summoning_sick enchanted_or_equipped same_name_in_play
              graveyard_mine graveyard_theirs stack_theirs stack_mine main_one main_two their_turn combat
              legend_in_play cheapest_other lands_in_hand land_drop_left removal_in_hand
              better_target_for_removal activated_option from_graveyard_option artifacts_mine enchantments_mine
              tokens_mine) ++
           Enum.map(Synergy.fit_names(), &"with my board: #{&1}") ++
           Enum.map(Synergy.fit_names(), &"with my hand: #{&1}") ++
           Enum.map(Synergy.key_names(), &"holds its board together: #{&1}") ++
           ~w(reply_removal reply_fast reply_open best_next_turn best_next_worth two_plays_next order_with_hand
              into_a_sweeper creatures_committed forces_an_answer answers_they_have opens_the_attack blockers_gone
              damage_in_two_turns cards_left_after empties_hand keep_for_their_turn keep_for_bigger
              behind_on_board ahead_on_board life_in_danger kills_the_option bomb_option bomb_target usual_with_card
              stuck_usually wastes_mana uses_all_mana last_card) ++
           ~w(is_search is_x is_may is_mode is_copy is_sacrifice is_look is_other yes no amount amount_left
              option_place options_there would_be_land lands_wanted copies_held copies_in_play
              this_kind_has_won nothing_has_won over_doing_nothing) ++
           Enum.map(Traits.keywords(), &"option has: #{&1}") ++
           ~w(readies_it ready_already ready_power ready_toughness ready_cost ready_taps_power
              ready_taps_fighters ready_can_fight before_attackers before_blocks) ++
           ~w(number second_number all_numbers names_objects more_objects more_worth more_mana_value more_lands
              more_power more_mine more_theirs away_objects away_worth away_mana_value away_lands
              at_me at_them on_the_stack modes_taken asked_worth asked_mana_value asked_is_creature
              asked_is_removal asked_draws power_needed power_named power_short power_over named_could_fight
              is_tap_cost is_payment is_order is_damage is_divided) ++
           ~w(is_attack is_block pieces against_power against_toughness risks_the_swing_back thrown_away could_wait
              spends_an_answer idle costs_nothing) ++ Steps.names() ++ Facts.names()

  @no_keywords List.duplicate(0.0, length(Traits.keywords()))

  @doc "The names of the inputs, in `features/3`'s order. New ones go at the end."
  def names, do: @names

  # Prices people put on plays, what they called a bomb or a big creature, and what they thought is to be done about it.
  @formulas ~w(better_target_for_removal into_a_sweeper forces_an_answer answers_they_have opens_the_attack
               keep_for_bigger bomb_option bomb_target lands_wanted risks_the_swing_back thrown_away could_wait
               spends_an_answer idle costs_nothing)
  @formula_places for {name, i} <- Enum.with_index(@names), name in @formulas, do: i

  @doc "The inputs that are formulas of people's: a new network doesn't read them (`train/3`), one from before goes on."
  def formula_names, do: @formulas

  @doc """
  The objects of an option besides its inputs (`Doppelgang.Objects`): `{those of the position, those of the option}`. `asker` is
  `Doppelgang.Steps.asker/1`'s answer, for who asks it once for many options.
  """
  def objects(view, choice),
    do: {Objects.position(view, view.player), Objects.option(view, choice)}

  @doc """
  The networks by kind of choice, each kind there is (`#{inspect(@pieces)}`) and reading all of `names/0`: those of
  `student` as they were, a missing one that finds all options alike.
  """
  def widen(student) do
    known =
      for {piece, net} <- student || %{}, net != nil, into: %{} do
        named = Map.put(net, :names, Doppelgang.Widen.names(net, @names))

        {piece,
         named
         |> Doppelgang.Widen.lists(@names, NetSizes.units(piece))
         |> ObjectNet.widen(:option)}
      end

    @pieces
    |> Map.new(
      &{&1, @names |> Doppelgang.Widen.fresh(NetSizes.units(&1)) |> ObjectNet.widen(:option)}
    )
    |> Map.merge(known)
  end

  @doc "The student's chance of winning for `choice`, or nil without a student for `piece`."
  def predict(%{student: %{} = student}, piece, view, choice, prior?) do
    case Map.get(student, piece) do
      nil ->
        nil

      model ->
        MLP.predict(
          model,
          features(view, choice, prior?),
          seen(model, view, board(model, view), choice)
        )
    end
  end

  def predict(_model, _piece, _view, _choice, _prior?), do: nil

  # The rows of objects `model` reads, nil if it reads none: the position's are the same for all options of a choice.
  # (Asked for each option by itself too: the last position's are kept.)
  defp board(model, view) do
    if ObjectNet.on?(model) do
      case Process.get({__MODULE__, :board}) do
        {^view, board} ->
          board

        _ ->
          board = {Objects.position(view, view.player), Steps.asker(view)}
          Process.put({__MODULE__, :board}, {view, board})
          board
      end
    end
  end

  defp seen(_model, _view, nil, _choice), do: nil

  defp seen(_model, view, {board, asker}, choice),
    do: board ++ Objects.option(view, choice, asker)

  @doc "What decides how likely `option` is to be looked into: how much its network likes it by itself, about 0.5; 0.5 without one."
  def liking(model, piece, view, option) do
    case predict(model, piece, view, option, false) do
      nil -> 0.5
      p -> if model.student[piece][:centred], do: 0.5 + (p - 0.5) / Lessons.scale(), else: p
    end
  end

  # Kinds of choice the networks came to be asked about later.
  @later_kinds [:tap_cost, :pay, :pay_unless, :order_triggers, :order_top, :order_bottom] ++
                 [:assign_damage, :divide, :attack, :block]

  @doc """
  Whether what the network for `piece` likes counts in choices of this `kind`: always in those it has had from the
  beginning, in the later ones only once it leads them. What it says of a kind it hasn't shown to know is noise.
  """
  def counts?(model, piece, kind),
    do: kind not in @later_kinds or leads(model, piece, kind) != nil

  @doc """
  Features of the position and an option: what the option's card or permanent is (mana value,
  size, type, whose), whether it is the rules' choice, and the position's turn, life, hand,
  lands and creatures; then what the card does and is worth in its deck, the mana, the hand and both boards
  (`names/0`).
  """
  def features(view, {:plan, pieces}, prior?),
    do: plan(view, pieces, prior?, &features(view, &1, false))

  def features(view, choice, prior?) do
    obj = object(view, choice)
    me = view.player
    opp = Enum.find(view.order, &(&1 != me))

    own = fn o -> o.controller == me end

    creatures = fn p ->
      Enum.count(view.battlefield, &(&1.controller == p and Card.creature?(&1.card)))
    end

    desc =
      case obj do
        nil ->
          List.duplicate(0.0, 10)

        o ->
          c = o.card

          [
            1.0,
            if(own.(o), do: 1.0, else: 0.0),
            Card.mana_value(c) / 6,
            (Characteristics.power(view, o) || 0) / 6,
            (Characteristics.toughness(view, o) || 0) / 6,
            b(Card.creature?(c)),
            b(Card.instant?(c) or Card.sorcery?(c)),
            b(Card.land?(c)),
            b(Card.artifact?(c) or Card.enchantment?(c)),
            b(Map.get(o, :tapped, false))
          ]
      end

    desc ++
      [
        b(prior?),
        b(choice in [:pass, :done]),
        view.turn / 10,
        view.players[me].life / 20,
        view.players[opp].life / 20,
        length(view.hand) / 7,
        Enum.count(view.battlefield, &(&1.controller == me and Card.land?(&1.card))) / 8,
        creatures.(me) / 6,
        creatures.(opp) / 6,
        b(view.active == me),
        b(view.step in [:declare_blockers, :end])
      ] ++ more(view, choice, obj, me, opp)
  end

  @costs ~w(risks_the_swing_back thrown_away could_wait spends_an_answer idle costs_nothing)
  @free List.duplicate(0, length(@costs))
  @prior_at Enum.find_index(@names, &(&1 == "prior"))
  @pieces_at Enum.find_index(@names, &(&1 == "pieces"))
  @costs_at Enum.find_index(@names, &(&1 == hd(@costs)))

  # An attack or blocks as a whole: the mean of its pieces' inputs (`inputs`, as of any option), how many there are, and
  # what the whole would cost.
  defp plan(view, pieces, prior?, inputs) do
    n = length(pieces)

    mean =
      if n == 0,
        do: inputs.(:done),
        else: pieces |> Enum.map(inputs) |> Enum.zip_with(&(Enum.sum(&1) / n))

    costs = Enum.map(costs(view, {:plan, pieces}), &number/1)
    {whole, rest} = Enum.split(mean, @costs_at)
    {before, [_ | between]} = Enum.split(whole, @pieces_at)

    List.replace_at(before, @prior_at, b(prior?)) ++
      [n / 5 | between] ++
      costs ++
      (rest |> Enum.drop(length(costs)) |> Enum.drop(-Facts.fights())) ++
      if(Map.get(Map.get(view, :asked, %{}), :kind) == :block,
        do: Facts.fight(view, pieces),
        else: List.duplicate(0.0, Facts.fights())
      )
  end

  # What the costs made by hand measure of an option (`@costs`), where somebody put a function for it into the view.
  defp costs(%{costs: costs}, option), do: costs.(option)
  defp costs(_view, _option), do: @free

  @doc """
  How much better than the average of `options` the network for `piece` likes each, `[{option, liking}]` on the scale
  the lookahead's values are compared on; `[]` without such a network. `prior` is the rules' proposal.
  """
  def likings(model, piece, view, options, prior) do
    net = if is_map(model), do: get_in(model, [:student, piece])

    if net == nil or options == [] do
      []
    else
      scale = if net[:centred], do: 1 / Lessons.scale(), else: 1.0
      # (The pieces that plans share are looked at once.)
      known = for {:plan, pieces} <- options, piece <- [:done | pieces], uniq: true, do: piece
      known = Map.new(known, &{&1, features(view, &1, false)})
      board = board(net, view)

      says =
        for o <- options do
          x =
            case o do
              {:plan, pieces} -> plan(view, pieces, o == prior, &known[&1])
              _ -> features(view, o, o == prior)
            end

          MLP.predict(net, x, seen(net, view, board, o))
        end

      mean = Enum.sum(says) / length(says)
      for {o, p} <- Enum.zip(options, says), do: {o, scale * (p - mean)}
    end
  end

  @doc "How the network for `piece` leads choices of `kind`, `%{weight:, gap:}`, or nil if it doesn't."
  def leads(%{student: %{} = student}, piece, kind) do
    case student do
      %{^piece => %{leads: %{^kind => how}}} -> how
      _ -> nil
    end
  end

  def leads(_model, _piece, _kind), do: nil

  # The keyword abilities of the option's card: as printed, or as its permanent has them now (702; granted
  # ones too, none if it lost its abilities).
  defp has(_view, nil, _traits, _on?), do: @no_keywords
  defp has(_view, _obj, traits, false), do: traits.keyword_flags

  defp has(view, %{card: card} = obj, traits, true) do
    case Characteristics.keywords(view, obj) do
      now when now == card.keywords -> traits.keyword_flags
      now -> Traits.keyword_flags(if(card.ward, do: [:ward | now], else: now))
    end
  end

  defp more(view, choice, obj, me, opp) do
    traits = obj && Traits.of(obj.card)

    bodies = fn p ->
      for o <- view.battlefield, o.controller == p, Card.creature?(o.card), do: o
    end

    {mine, theirs} = {bodies.(me), bodies.(opp)}
    power = fn o -> max(Characteristics.power(view, o) || 0, 0) end
    powers = fn list -> Enum.map(list, power) end
    {my_powers, their_powers} = {powers.(mine), powers.(theirs)}
    ready = fn list -> Enum.count(list, &(not &1.tapped and not &1.summoning_sick)) end

    open = fn p ->
      Enum.count(
        view.battlefield,
        &(&1.controller == p and Card.land?(&1.card) and not &1.tapped)
      )
    end

    {mana, theirs_open} = {open.(me), open.(opp)}
    worth = fn o -> Worth.of(view, o.owner, o.card.name) end
    hand = for o <- view.hand, not Card.land?(o.card), do: {o, Traits.of(o.card)}
    others = for {o, t} <- hand, obj == nil or o.id != obj.id, do: t
    cost = if traits, do: traits.mv, else: 0
    board = for o <- view.battlefield, o.controller == opp, not Card.land?(o.card), do: worth.(o)
    hand_worths = for {o, _} <- hand, do: worth.(o)
    w = if obj, do: worth.(obj), else: 0.0
    deck = deck_traits(view, opp)
    on? = obj != nil and Enum.any?(view.battlefield, &(&1.id == obj.id))
    count = fn list, keep? -> Enum.count(list, keep?) end

    of_mine = fn key ->
      count.(view.battlefield, &(&1.controller == me and Traits.of(&1.card)[key] == true))
    end

    in_hand = fn key -> count.(others, & &1[key]) end

    if(traits, do: traits.vector, else: List.duplicate(0.0, length(Traits.names()))) ++
      Enum.map(
        [
          w,
          w - average(hand_worths),
          w - average(board),
          Enum.max(hand_worths, fn -> 0.0 end),
          Enum.max(board, fn -> 0.0 end),
          cost - mana,
          max(mana - cost, 0),
          mana,
          count.(others, &(&1.mv <= mana - cost)),
          count.(others, &(&1.mv <= mana)),
          traits != nil and traits.colours -- colours(view, me) == [],
          traits != nil and traits.fast,
          theirs_open,
          view.players[opp].hand / 7,
          deck.fast,
          deck.counterspell * min(theirs_open, 3),
          deck.trick * min(theirs_open, 3),
          deck.removal,
          Enum.sum(my_powers),
          Enum.sum(their_powers),
          ready.(mine),
          ready.(theirs),
          Enum.sum(my_powers) / max(view.players[opp].life, 1),
          Enum.sum(their_powers) / max(view.players[me].life, 1),
          Enum.max(my_powers, fn -> 0 end),
          Enum.max(their_powers, fn -> 0 end),
          if(on?, do: obj.damage, else: 0),
          if(on?,
            do: obj.counters |> Map.values() |> Enum.filter(&is_number/1) |> Enum.sum(),
            else: 0
          ),
          if(on?, do: count.(view.battlefield, &(&1.attached_to == obj.id)), else: 0),
          on? and obj.token,
          on? and obj.id in view.attackers,
          on? and Enum.any?(view.blocks, &(elem(&1, 0) == obj.id)),
          on? and obj.summoning_sick,
          on? and obj.attached_to != nil,
          if(obj, do: count.(view.battlefield, &(&1.card.name == obj.card.name)), else: 0),
          length(view.players[me].graveyard) / 5,
          length(view.players[opp].graveyard) / 5,
          count.(view.stack, &(&1.controller == opp)),
          count.(view.stack, &(&1.controller == me)),
          view.step == :main1,
          view.step == :main2,
          view.active == opp,
          view.step in [:beginning_of_combat, :declare_attackers, :declare_blockers],
          traits != nil and traits.legendary and
            Enum.any?(view.battlefield, &(&1.controller == me and &1.card.name == obj.card.name)),
          others |> Enum.map(& &1.mv) |> Enum.min(fn -> 0 end),
          count.(view.hand, &Card.land?(&1.card)),
          view.lands_played == 0,
          in_hand.(:removal),
          traits != nil and traits.removal and
            theirs != [] and Enum.max(their_powers) >= 4,
          match?({:activate, _, _}, choice),
          match?({:flashback, _}, choice),
          of_mine.(:artifact),
          of_mine.(:enchantment),
          count.(view.battlefield, &(&1.controller == me and &1.token))
        ],
        &number/1
      ) ++
      together(view, obj, on?, hand) ++
      follows(view, {obj, traits}, on?, {me, opp}, hand, deck, {mine, theirs}) ++
      kind(view, choice, {obj, traits}, me) ++
      has(view, obj, traits, on?) ++
      ready(view, choice, me) ++
      whole(view, choice) ++
      Steps.inputs(view, choice, if(on?, do: obj)) ++ Facts.inputs(view, choice, obj)
  end

  # An option that readies its own permanent for combat (crew, saddle, a land that becomes a creature,
  # `Doppelgang.Agents.Ready`): whether it still changes anything, the size it fights with, the crew cost, the power
  # tapped for it and how much of that could have fought itself, and whether it can still attack or block this
  # turn. For every option: whether attackers (its own turn) or blocks (the opponent's) are still to be declared.
  defp ready(view, choice, me) do
    mine? = view.active == me

    steps = [
      mine? and view.step in [:upkeep, :draw, :main1, :beginning_of_combat],
      not mine? and
        view.step in [:upkeep, :draw, :main1, :beginning_of_combat, :declare_attackers]
    ]

    own =
      case Ready.ability(view, choice) do
        nil ->
          List.duplicate(0.0, 8)

        {source, ability} ->
          fresh? = Ready.fresh?(view, source, ability)
          {power, toughness} = Ready.size(view, source, ability)
          paid = Ready.payers(view, source, ability)

          strength = fn list ->
            Enum.sum(for o <- list, do: max(Characteristics.power(view, o) || 0, 0))
          end

          fighters = Enum.filter(paid, &(not mine? or not &1.summoning_sick))

          [
            b(fresh?),
            b(not fresh?),
            power / 6,
            toughness / 6,
            Ready.crew(ability) / 6,
            strength.(paid) / 6,
            strength.(fighters) / 6,
            b(Ready.use?(view, source))
          ]
      end

    own ++ Enum.map(steps, &b/1)
  end

  # The whole of an option, where the inputs above know only the first object it names: its numbers, the other objects
  # (the rest of what is taken or kept, and what is sent away), whom it is aimed at, and what asks for the choice
  # (`view.asked`: the decision's kind and context).
  defp whole(view, choice) do
    me = view.player
    groups = Option.groups(choice)
    {first, rest} = Enum.split(List.first(groups) || [], 1)
    see = fn ids -> for id <- ids, o = Option.find(view, id), do: o end
    {more, away} = {see.(rest), see.(groups |> Enum.drop(1) |> Enum.concat())}
    named = see.(first) ++ more
    sum = fn list, of -> list |> Enum.map(of) |> Enum.sum() end
    worth = &Worth.of(view, &1.owner, &1.card.name)
    value = &Card.mana_value(&1.card)
    lands = fn list -> Enum.count(list, &Card.land?(&1.card)) end
    power = &max(Characteristics.power(view, &1) || 0, 0)
    toughness = &max(Characteristics.toughness(view, &1) || 0, 0)

    numbers = Option.numbers(choice)
    modes = if match?({:modes, _}, choice), do: length(numbers), else: 0
    at = Option.player(choice)

    asked = Map.get(view, :asked, %{})
    asker = Option.find(view, asked[:spell] || asked[:ability] || asked[:source])
    does = asker && Traits.of(asker.card)
    need = with n when is_integer(n) <- asked[:crew], do: n, else: (_ -> 0)
    strength = sum.(named, power)
    kind = asked[:kind]

    Enum.map(
      [
        Enum.at(numbers, 0, 0) / 10,
        Enum.at(numbers, 1, 0) / 10,
        Enum.sum(numbers) / 10,
        named != [],
        length(more) / 3,
        sum.(more, worth),
        sum.(more, value) / 6,
        lands.(more) / 3,
        sum.(more, power) / 6,
        Enum.count(named, &(&1.controller == me)) / 3,
        Enum.count(named, &(&1.controller not in [me, nil])) / 3,
        length(away) / 3,
        sum.(away, worth),
        sum.(away, value) / 6,
        lands.(away) / 3,
        at == me,
        at != nil and at != me,
        match?({:target, {:spell, _}}, choice),
        modes / 3,
        if(asker, do: worth.(asker), else: 0.0),
        if(asker, do: value.(asker) / 6, else: 0.0),
        does != nil and does.creature,
        does != nil and does.removal,
        does != nil and does.draws,
        need / 6,
        if(need > 0, do: strength / 6, else: 0.0),
        max(need - strength, 0) / 6,
        if(need > 0, do: max(strength - need, 0) / 6, else: 0.0),
        kind == :tap_cost and Enum.any?(named, &(not &1.summoning_sick and not &1.tapped)),
        kind == :tap_cost,
        kind in [:pay, :pay_unless, :mana],
        kind in [:order_triggers, :order_top, :order_bottom, :scry, :surveil],
        kind == :assign_damage,
        kind == :divide or Map.has_key?(asked, :divided),
        kind == :attack,
        kind == :block,
        0,
        if(kind in [:attack, :block], do: sum.(away, power) / 6, else: 0),
        if(kind in [:attack, :block], do: sum.(away, toughness) / 6, else: 0)
        | if(kind in [:attack, :block], do: @free, else: costs(view, choice))
      ],
      &number/1
    )
  end

  # What the option's card adds to our board and hand, and how much of its own side's synergy hangs on it: which
  # piece of an opponent's combination to answer, which of ours to protect.
  defp together(view, obj, on?, hand) do
    cards = fn p ->
      for o <- view.battlefield,
          o.controller == p,
          obj == nil or o.id != obj.id,
          not Card.land?(o.card),
          do: o.card
    end

    held = for {o, _} <- hand, obj == nil or o.id != obj.id, do: o.card
    none = &List.duplicate(0.0, length(&1))

    if obj == nil do
      none.(Synergy.fit_names()) ++ none.(Synergy.fit_names()) ++ none.(Synergy.key_names())
    else
      own = cards.(obj.controller || view.player)
      key = if on?, do: Synergy.key(obj.card, [obj.card | own]), else: none.(Synergy.key_names())
      Synergy.fit(obj.card, cards.(view.player)) ++ Synergy.fit(obj.card, held) ++ key
    end
  end

  # What kind of choice it is (`view.deciding`, for those of `Doppelgang.Agents.Learn.other/4`), and the option in it.
  defp kind(view, choice, {obj, traits}, me) do
    kind = Map.get(view, :deciding)

    kinds = [
      search: [:search],
      x: [:choose_x, :pay_times, :pay_energy_amount],
      may: [:may, :kicker, :exploit, :explore],
      mode: [:choose_modes, :choose_kind],
      copy: [:enter_as_copy, :choose_host],
      sacrifice: [:sacrifice, :sacrifice_pile, :exile_cost, :keep],
      look: [:dig, :graveyard_take, :choose_from_hand, :top_or_bottom]
    ]

    flags = for {_, of} <- kinds, do: kind in of
    n = with {_, n} when is_integer(n) and n < 100 <- choice, do: n, else: (_ -> nil)
    lands = Enum.count(view.battlefield, &(&1.controller == me and Card.land?(&1.card)))

    open =
      Enum.count(
        view.battlefield,
        &(&1.controller == me and Card.land?(&1.card) and not &1.tapped)
      )

    name = obj && obj.card.name
    # How often plays of this kind were a winner's at this stage, and how often holding back was.
    env = Map.get(view, :environment)

    won =
      Doppelgang.CardStats.play(
        env,
        Doppelgang.CardStats.kind(traits, view.turn)
      )

    idle = Doppelgang.CardStats.play(env, Doppelgang.CardStats.kind(nil, view.turn))

    (flags ++
       [
         kind != nil and not Enum.any?(flags),
         choice == :yes,
         choice in [:no, :decline, :fail_to_find],
         if(n && kind in kinds[:x], do: min(n, 20) / 10, else: 0),
         if(n && kind in kinds[:x], do: max(open - n, 0) / 5, else: 0),
         0,
         length(Map.get(view, :shown, [])) / 10,
         obj != nil and Card.land?(obj.card),
         max(5 - lands, 0) / 5,
         if(name, do: Enum.count(view.hand, &(&1.card.name == name)), else: 0),
         if(name,
           do: Enum.count(view.battlefield, &(&1.controller == me and &1.card.name == name)),
           else: 0
         ),
         won,
         idle,
         won - idle
       ])
    |> Enum.map(&number/1)
  end

  # What follows the option: what the opponent could do about it, what is left for the next turn, what it opens, and
  # whether it had better wait.
  defp follows(view, {obj, t}, on?, {me, opp}, hand, deck, {mine, theirs}) do
    others = for {o, x} <- hand, obj == nil or o.id != obj.id, do: {o, x}

    open = fn p ->
      Enum.count(
        view.battlefield,
        &(&1.controller == p and Card.land?(&1.card) and not &1.tapped)
      )
    end

    lands = Enum.count(view.battlefield, &(&1.controller == me and Card.land?(&1.card)))
    more = if Enum.any?(view.hand, &Card.land?(&1.card)), do: 1, else: 0

    next =
      for {o, x} <- others, x.mv <= lands + more, do: {x, Worth.of(view, o.owner, o.card.name)}

    costs = next |> Enum.map(fn {x, _} -> x.mv end) |> Enum.sort()
    power = &max(Characteristics.power(view, &1) || 0, 0)
    {mana, theirs_open} = {open.(me), open.(opp)}
    cost = if t && not on?, do: t.mv, else: 0
    body? = t != nil and t.creature and not on?
    worth = if obj, do: Worth.of(view, obj.owner, obj.card.name), else: 0.0
    blockers = Enum.count(theirs, &(not &1.tapped))
    clears? = t != nil and (t.removal or t.sweeps or t.bounces) and not on?
    big = theirs |> Enum.map(power) |> Enum.max(fn -> 0 end)
    ours = Enum.sum(Enum.map(mine, power))
    enemy = Enum.sum(Enum.map(theirs, power))

    shown =
      Map.get(Doppelgang.CardStats.get(Map.get(view, :environment)), obj && obj.card.name, %{})

    alone? =
      t != nil and (t.planeswalker or t.finisher >= 0.5 or t.damage_again or t.makes_tokens_again)

    [
      deck.removal * min(theirs_open, 4),
      deck.fast * min(theirs_open, 4),
      theirs_open > 0 and view.active == me,
      next |> Enum.map(fn {x, _} -> x.mv end) |> Enum.max(fn -> 0 end),
      next |> Enum.map(&elem(&1, 1)) |> Enum.max(fn -> 0.0 end),
      match?([a, b | _] when a + b <= lands + more, costs),
      if(obj && not on?,
        do:
          Synergy.fit(obj.card, for({o, _} <- others, do: o.card)) |> Enum.take(2) |> Enum.sum(),
        else: 0.0
      ),
      if(body?, do: Map.get(deck, :sweeps, 0.0) * length(mine), else: 0.0),
      if(body?, do: length(mine) + 1, else: length(mine)) / 5,
      alone? or (t != nil and t.creature and t.power >= 4),
      if(alone?, do: deck.removal, else: 0.0),
      clears? and blockers <= 1 and mine != [],
      if(clears?, do: 1 / max(blockers, 1), else: 0.0),
      if(t && t.creature, do: t.power * if(:haste in obj.card.keywords, do: 2, else: 1), else: 0) /
        5,
      max(length(view.hand) - if(on?, do: 0, else: 1), 0) / 7,
      length(view.hand) <= 1 and not on?,
      t != nil and t.fast and view.active == me and not on?,
      t != nil and t.removal and not on? and big <= 2,
      max(enemy - ours, 0) / 10,
      max(ours - enemy, 0) / 10,
      enemy >= view.players[me].life,
      on? and obj.controller == opp and power.(obj) >= big,
      not on? and worth > 1.5,
      on? and worth > 1.5,
      Map.get(shown, :drawn, 0.0),
      Map.get(shown, :stuck, 0.0),
      max(mana - cost, 0) / 5,
      cost > 0 and cost == mana,
      length(view.hand) == 1 and not on?
    ]
    |> Enum.map(&number/1)
  end

  defp number(true), do: 1.0
  defp number(false), do: 0.0
  defp number(n), do: n * 1.0
  defp average([]), do: 0.0
  defp average(xs), do: Enum.sum(xs) / length(xs)

  defp colours(view, p) do
    for o <- view.battlefield,
        o.controller == p,
        Card.land?(o.card),
        c <- Card.land_colours(o.card),
        uniq: true,
        do: c
  end

  # What the opponent's deck has that can answer a play, as shares of its spells (decklists are open: its cards
  # are the ones their deck has values for, else those seen).
  defp deck_traits(view, p) do
    names =
      case Map.get(view, :worths, %{})[p] do
        %{deck: [_ | _] = names} -> names
        _ -> for o <- view.players[p].graveyard, do: o.card.name
      end

    key = {__MODULE__, :deck, names}

    case Process.get(key) do
      nil ->
        traits =
          for n <- names, Card.card?(n), c = Card.get(n), not Card.land?(c), do: Traits.of(c)

        share = fn key -> Enum.count(traits, & &1[key]) / max(length(traits), 1) end
        found = Map.new([:fast, :counterspell, :trick, :removal, :sweeps], &{&1, share.(&1)})
        Process.put(key, found)
        found

      found ->
        found
    end
  end

  defp b(true), do: 1.0
  defp b(_), do: 0.0

  defp object(view, choice), do: Option.object(view, choice)

  @doc """
  One network per kind of choice from `rows`, `{piece, features, value}` or `{piece, features, value, held}`, those kinds
  with at least `min` rows: `%{piece => model}`, each going on from its network in `start` if there is one. Rows that are
  `held` out (whole games: all choices of a game know how it ended) choose the epoch, the beginning among them: what is no
  better on games it hasn't seen stays as it was.
  """
  def train(rows, min \\ 400, start \\ %{}) do
    for {piece, group} <- Enum.group_by(rows, &elem(&1, 0)),
        length(group) >= min,
        {held, taught} = Enum.split_with(group, &(tuple_size(&1) == 4 and elem(&1, 3))),
        # (All held out: nothing to learn from.)
        taught != [],
        into: %{} do
      # Without any held out a random tenth is (`MLP.fit/3`).
      validation = if length(held) >= 20, do: [validation: tensors(held)], else: []

      opts =
        if start[piece],
          do: [start: start[piece], rate: 0.0003],
          else: [rate: 0.001, unread: @formula_places]

      held_blobs = if validation != [], do: blobs(held)
      opts = [objects: {blobs(taught), held_blobs, :option}] ++ opts

      net =
        if start[piece] != nil and held != [] and validation == [] do
          start[piece]
        else
          {x, y} = tensors(taught)

          net =
            MLP.fit(
              x,
              y,
              [hidden: NetSizes.units(piece), decay: [1.0, 10.0], batch: 512] ++
                validation ++ opts
            )

          # No better by more than chance could make it: as it was.
          if start[piece] != nil and validation != [] and
               loss(net, held) > loss(start[piece], held) - max(@gain, @luck / length(held)),
             do: start[piece],
             else: net
        end

      {piece, net}
    end
  end

  @doc "The mean log loss of `net` on `rows` (`train/3`)."
  def loss(_net, []), do: 0.0

  def loss(net, rows) do
    {x, y} = tensors(rows)
    z = Doppelgang.Net.score(net, [Nx.to_binary(x)], 0, blobs(rows))

    losses =
      for {<<z::float-32-native>>, y} <-
            Enum.zip(for(<<z::binary-4 <- z>>, do: z), Nx.to_flat_list(y)) do
        max(z, 0.0) - z * y + :math.log(1 + :math.exp(-abs(z)))
      end

    Enum.sum(losses) / max(length(losses), 1)
  end

  # The objects of every row, none for those from before they were kept.
  defp blobs(rows), do: for(row <- rows, do: Lessons.blobs(elem(row, 1)))

  # Features as a list, or packed as 32-bit floats: many turns' labels take a tenth of the memory so.
  defp tensors(rows) do
    rows = for row <- rows, do: put_elem(row, 1, Lessons.plain(elem(row, 1)))

    x =
      if is_binary(elem(hd(rows), 1)),
        do:
          rows
          |> Enum.map(&elem(&1, 1))
          |> IO.iodata_to_binary()
          |> Nx.from_binary(:f32)
          |> Nx.reshape({length(rows), :auto}),
        else: Nx.tensor(Enum.map(rows, &elem(&1, 1)), type: :f32)

    {x, Nx.tensor(Enum.map(rows, &elem(&1, 2)), type: :f32)}
  end
end
