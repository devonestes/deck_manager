defmodule Doppelgang.Agents.HoldTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.Agents.{Consider, Hold, Rules}

  @bears List.duplicate("Grizzly Bears", 40)

  # A value model that reads one input only.
  defp only(name, weight) do
    i = Enum.find_index(Doppelgang.Value.names(), &(&1 == name))
    %{columns: [i], mean: [0.0], sd: [1.0], weights: [0.0, weight]}
  end

  defp my_main(s, me),
    do:
      pass_until(
        s,
        &(&1.turn == 3 and &1.step == :main1 and &1.stack == [] and decision(&1).player == me)
      )

  # Its third turn's first main phase: two Islands, a counter spell for creatures and a creature of two mana in a
  # hand of cards it can't cast; the opponent has two Forests and a hand of creatures to cast with them.
  defp counter_or_creature do
    {s, me, them} = start([@bears, @bears])
    s = my_main(s, me)
    s = s |> lands(me, "Island", 2) |> lands(them, "Forest", 2)
    {scatter, s} = give(s, me, "Essence Scatter")
    {mystic, s} = give(s, me, "Mischievous Mystic")
    mine = ["Essence Scatter", "Mischievous Mystic", "Island", "Island" | @bears]
    {s, me, them, scatter, mystic, mine, ["Forest", "Forest" | @bears]}
  end

  test "what can be held is what may be cast in the opponent's turn and the lands could pay for" do
    {s, me, them, scatter, _mystic, _, _} = counter_or_creature()
    assert Hold.options(Doppelgang.view(s, me)) == [{:hold, {:cast, scatter}}]
    # Not in the opponent's own view of this turn, and not what costs more than there is mana.
    assert Hold.options(Doppelgang.view(s, them)) == []
    {pie, s} = give(s, me, "Bake into a Pie")
    refute {:hold, {:cast, pie}} in Hold.options(Doppelgang.view(s, me))
  end

  test "a held card stops the play that is the card itself or needs its mana, and no other" do
    {s, me, _them, scatter, mystic, _, _} = counter_or_creature()
    view = Doppelgang.view(s, me)
    course = {:hold, {:cast, scatter}}
    assert Hold.stops?(view, course, {:cast, scatter})
    assert Hold.stops?(view, course, {:cast, mystic})
    refute Hold.stops?(view, course, :pass)
    refute Hold.stops?(Doppelgang.view(lands(s, me, "Island", 2), me), course, {:cast, mystic})
  end

  test "a seat that holds a card doesn't use it or its mana before the opponent's turn" do
    {s, me, _them, scatter, mystic, mine, theirs} = counter_or_creature()
    view = Doppelgang.view(s, me)
    hold = Hold.held(view, {:hold, {:cast, scatter}})
    assert %{player: ^me, turn: 3, mana: 2} = hold
    seat = &Rules.init(me, [deck: mine, opponent_deck: theirs] ++ &1)

    assert {{:cast, ^mystic}, _} = Rules.choose(view, decision(s), seat.([]))
    assert {:pass, _} = Rules.choose(view, decision(s), seat.(holding: hold))

    # With mana to spare, the rest of the turn is played as ever.
    s = lands(s, me, "Island", 2)
    view = Doppelgang.view(s, me)
    assert {{:cast, ^mystic}, _} = Rules.choose(view, decision(s), seat.(holding: hold))
  end

  test "what is held is free once the opponent puts something on the stack or declares attackers" do
    hold = %{player: 0, turn: 3, option: {:cast, 7}, mana: 2}
    view = &%{turn: &1, step: &2, stack: &3, player: 0}
    refute Hold.free?(view.(3, :main2, []), hold)
    refute Hold.free?(view.(4, :main1, []), hold)
    assert Hold.free?(view.(4, :main1, [%{controller: 1}]), hold)
    assert Hold.free?(view.(4, :declare_attackers, []), hold)
    assert Hold.free?(view.(4, :end, []), hold)
    assert Hold.free?(view.(5, :upkeep, []), hold)
  end

  test "keeping the counter spell and its mana is weighed against tapping out, and chosen when it is worth more" do
    {s, me, _them, scatter, mystic, mine, theirs} = counter_or_creature()
    view = Doppelgang.view(s, me)
    # To this network only the opponent's creatures count: the fewer the better.
    model = only("their creatures", -1.0)

    config =
      &Rules.init(
        me,
        [
          deck: mine,
          opponent_deck: theirs,
          learn: true,
          play_horizon: :their_turn,
          consider_model: model
        ] ++ &1
      )

    [{_, tapped_out}, {_, kept}] =
      Consider.score(
        view,
        config.([]),
        [[{:cast, mystic}], [{:hold, {:cast, scatter}}]],
        :their_turn
      )

    # Their creature resolves when the mana is gone, and is countered when it was kept.
    assert kept > tapped_out + 0.1

    assert {:pass, _} = Rules.choose(view, decision(s), config.(consider_holds: true))

    # Only the very card the rules would cast, or no such course at all (the default): the creature is cast.
    assert {{:cast, ^mystic}, _} = Rules.choose(view, decision(s), config.(consider_holds: :card))
    assert {{:cast, ^mystic}, _} = Rules.choose(view, decision(s), config.([]))
  end

  test "a course that holds a card no longer in hand can't be imagined" do
    {s, me, _them, _scatter, _mystic, mine, theirs} = counter_or_creature()
    config = Rules.init(me, deck: mine, opponent_deck: theirs, learn: true)

    assert [{_, nil}] =
             Consider.score(Doppelgang.view(s, me), config, [[{:hold, {:cast, -1}}]], :their_turn)
  end

  test "the moments to weigh a play: in answer to the opponent; before its own main phase only what the rules would do" do
    assert :stack in Rules.init(0, []).consider_steps
    refute :upkeep in Rules.init(0, []).consider_steps
    steps = [:upkeep, :draw, :stack, :main1, :main2]
    view = &%{stack: &3, step: &1, active: &2, player: 0}
    refute Consider.window?(view.(:upkeep, 0, []), steps)
    assert Consider.early?(view.(:upkeep, 0, []), steps)
    assert Consider.early?(view.(:draw, 0, []), steps)
    refute Consider.early?(view.(:upkeep, 1, []), steps)
    refute Consider.early?(view.(:main1, 0, []), steps)
    refute Consider.early?(view.(:draw, 0, []), steps -- [:draw])
    assert Consider.window?(view.(:main1, 1, [%{controller: 1}]), steps)
    refute Consider.window?(view.(:main1, 1, [%{controller: 0}]), steps)
    refute Consider.window?(view.(:main1, 1, [%{controller: 1}]), steps -- [:stack])
  end

  test "in its upkeep the rules' play is weighed against keeping the card; nothing else is looked for" do
    {s, me, _them, scatter, _mystic, mine, theirs} = counter_or_creature()

    # The same table in its upkeep (the stack empty, the player to act), with a creature it could cast there.
    {mystic, s} = give(%{s | step: :upkeep}, me, "Elementalist Adept")
    mine = ["Elementalist Adept" | mine]
    view = Doppelgang.view(s, me)
    steps = [:upkeep, :draw, :main1, :main2]
    assert Consider.early?(view, steps)
    model = only("their creatures", -1.0)

    config =
      &Rules.init(
        me,
        &1 ++
          [
            deck: mine,
            opponent_deck: theirs,
            learn: true,
            play_horizon: :their_turn,
            consider_model: model,
            consider_steps: steps,
            consider_holds: true
          ]
      )

    options = [{:cast, mystic}, :pass]
    # The rules would pass: nothing is weighed, whatever a lookahead would make of the creature.
    assert Doppelgang.Agents.Learn.priority(view, options, :pass, config.([])) == :pass

    # The rules would cast: keeping the counter spell's mana is worth more to this network, so the cast waits.
    assert Doppelgang.Agents.Learn.priority(view, options, {:cast, mystic}, config.([])) ==
             {:hold, {:cast, scatter}}

    assert Doppelgang.Agents.Learn.priority(
             view,
             options,
             {:cast, mystic},
             config.(consider_holds: false, consider_steps: [:main1], wait_for_window: false)
           ) == {:cast, mystic}
  end
end
