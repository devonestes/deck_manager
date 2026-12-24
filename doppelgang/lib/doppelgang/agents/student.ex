defmodule Doppelgang.Agents.Student do
  @moduledoc """
  Expert iteration for the scored choices: a deeper search teaches small networks that rank
  options from cheap features.

  The teacher is `Doppelgang.Agents.Consider.score/4` with several guesses of the hidden cards
  (`teach_worlds:`, default 6) instead of one, run on a small share of the scored decisions
  of self-play (`teach_rate:`, default 0 = off; the rows go to the ETS table `table/0`, which
  the loop creates). Each row is a kind of choice (`:priority`, `:target`, `:discard`), cheap
  features of the position and the option (`features/4`), and the teacher's chance of winning
  after the option. `train/1` fits one small network per kind; the model keeps them under
  `:student`, and `Doppelgang.Agents.Learn` adds `student_weight:` times how much better the
  student thinks an option is than the average of the options to the search's value, so the
  student is the fast prior and the search the slow teacher.
  """

  alias Doppelgang.{Card, Characteristics, Synergy, Traits, Worth}
  alias Doppelgang.Value.MLP

  @table :doppelgang_teacher
  # Rows kept between drains: more than a generation uses, so a run that never drains stays bounded.
  @max_rows 3_000_000

  @pieces [:priority, :target, :discard, :spell, :block]
  @units 32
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
           Enum.map(Synergy.key_names(), &"holds its board together: #{&1}")

  @doc "The names of the inputs, in `features/3`'s order. New ones go at the end."
  def names, do: @names

  @doc """
  The networks by kind of choice, each kind there is (`#{inspect(@pieces)}`) and reading all of `names/0`: those of
  `student` as they were, a missing one that finds all options alike.
  """
  def widen(student) do
    fresh = Doppelgang.Widen.fresh(@names, @units)

    known =
      for {piece, net} <- student || %{}, net != nil, into: %{} do
        named = Map.put(net, :names, Enum.take(@names, length(net.mean)))
        {piece, named |> Doppelgang.Widen.lists(@names, @units) |> Map.delete(:names)}
      end

    Map.merge(Map.new(@pieces, &{&1, fresh}), known)
  end

  @doc "The ETS table teacher rows are written to."
  def table, do: @table

  @doc "Creates the table (public, named) if it is missing; returns it."
  def init_table do
    if :ets.whereis(@table) == :undefined,
      do: :ets.new(@table, [:named_table, :public, :bag, write_concurrency: true])

    @table
  end

  @doc "Whether this position's choice is one the teacher labels (a share `teach_rate` of them)."
  def teach?(view, config, salt) do
    rate = Map.get(config, :teach_rate, 0.0)

    rate > 0 and :ets.whereis(@table) != :undefined and
      :erlang.phash2({view.turn, view.next_id, salt, view.player}, 10_000) < rate * 10_000
  end

  @doc "Writes a teacher row per scored `{choice, value}`."
  def record(piece, view, scored, prior) do
    if :ets.info(@table, :size) < @max_rows do
      for {c, v} <- scored do
        :ets.insert(@table, {piece, features(view, c, c == prior), v})
      end
    end

    :ok
  end

  @doc "The student's chance of winning for `choice`, or nil without a student for `piece`."
  def predict(%{student: %{} = student}, piece, view, choice, prior?) do
    case Map.get(student, piece) do
      nil -> nil
      model -> MLP.predict(model, features(view, choice, prior?))
    end
  end

  def predict(_model, _piece, _view, _choice, _prior?), do: nil

  @doc """
  Features of the position and an option: what the option's card or permanent is (mana value,
  size, type, whose), whether it is the rules' choice, and the position's turn, life, hand,
  lands and creatures; then what the card does and is worth in its deck, the mana, the hand and both boards
  (`names/0`).
  """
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

    if(traits, do: Traits.vector(obj.card), else: List.duplicate(0.0, length(Traits.names()))) ++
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
      ) ++ together(view, obj, on?, hand)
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
        found = Map.new([:fast, :counterspell, :trick, :removal], &{&1, share.(&1)})
        Process.put(key, found)
        found

      found ->
        found
    end
  end

  defp b(true), do: 1.0
  defp b(_), do: 0.0

  defp object(view, choice) do
    id =
      case choice do
        {:target, {:permanent, id}} -> id
        {:discard, id} -> id
        {:cast, id} -> id
        {:flashback, id} -> id
        {:cast_with, id, _} -> id
        {:activate, id, _} -> id
        _ -> nil
      end

    id &&
      Enum.find(
        view.hand ++ view.battlefield ++ view.players[view.player].graveyard,
        &(&1.id == id)
      )
  end

  @doc """
  One network per kind of choice from `rows` (`[{piece, features, value}]`), those kinds with
  at least `min` rows: `%{piece => model}`, each going on from its network in `start` if there is one.
  """
  def train(rows, min \\ 400, start \\ %{}) do
    for {piece, group} <- Enum.group_by(rows, &elem(&1, 0)), length(group) >= min, into: %{} do
      x = Nx.tensor(Enum.map(group, &elem(&1, 1)), type: :f32)
      y = Nx.tensor(Enum.map(group, &elem(&1, 2)), type: :f32)

      opts =
        if start[piece], do: [start: start[piece], rate: 0.001, epochs: 12], else: [epochs: 25]

      {piece, MLP.fit(x, y, [hidden: @units, decay: 0.001] ++ opts)}
    end
  end

  @doc "Every row in the table, then the table emptied."
  def drain do
    rows = for {piece, f, v} <- :ets.tab2list(@table), do: {piece, f, v}
    :ets.delete_all_objects(@table)
    rows
  end
end
