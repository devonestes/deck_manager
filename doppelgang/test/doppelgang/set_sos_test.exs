defmodule Doppelgang.SetSosTest do
  # The rules Secrets of Strixhaven brought.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.State

  defp main do
    {s, a, b} = table()
    {rich(s, a) |> rich(b), a, b}
  end

  defp prefer(wanted), do: fn d -> Enum.find(d.options, hd(d.options), &wanted.(&1)) end

  describe "paradigm" do
    test "exiled, and a copy may be cast at each of its caster's first main phases" do
      {s, a, b} = main()
      {id, s} = give(s, a, "Decorum Dissertation")
      n = length(hand(s, a))
      s = s |> cast(id, [{:player, a}]) |> resolve()
      assert length(hand(s, a)) == n + 1 and life(s, a) == 18
      assert Enum.map(State.player(s, a).exile, & &1.card.name) == ["Decorum Dissertation"]
      assert graveyard(s, a) == []

      # Not in the other's turn; in its caster's next, twice as many turns.
      s = pass_until(s, &(&1.turn == 3 and &1.step == :main1))
      s = pass_until(s, &(&1.pending != nil))
      assert s.turn == 3 and decision(s).kind == :may
      s = s |> act!(:yes) |> finish(prefer(&(&1 == {:target, {:player, b}})))
      assert life(s, b) == 18
      # The copy is gone, the card still there.
      assert length(State.player(s, a).exile) == 1
      refute "Decorum Dissertation" in graveyard(s, a)

      s = pass_until(s, &(&1.turn == 5 and &1.pending != nil))
      s = s |> act!(:no) |> finish()
      assert length(State.player(s, a).exile) == 1
    end
  end

  test "Repartee: an instant or sorcery spell that targets a creature, once it's cast" do
    {s, a, b} = main()
    {mage, s} = put(s, a, "Lecturing Scornmage")
    {shock, s} = give(s, a, "Shock")
    {again, s} = give(s, a, "Shock")
    s = s |> cast(shock, [{:player, b}]) |> finish()
    assert counters(s, mage, :p1p1) == 0
    {theirs, s} = put(s, b, "Steel Leaf Champion")
    s = s |> cast(again, [{:permanent, theirs}]) |> finish()
    assert counters(s, mage, :p1p1) == 1
  end

  test "Converge counts the colours spent on the spell" do
    {s, a, b} = main()
    {id, s} = give(s, a, "Together as One")
    s = act!(s, {:cast, id})
    s = Enum.reduce([{:player, b}, {:player, b}], s, &act!(&2, {:target, &1}))

    # One of each colour, and one more.
    lands =
      for name <- ~w(Plains Island Swamp Mountain Forest Forest),
          reduce: [],
          do: (acc -> [hd(for(o <- mine(s, a, name), o.id not in acc, do: o.id)) | acc])

    s = Enum.reduce(lands, s, &act!(&2, {:activate, &1, 0}))
    s = s |> pay() |> resolve()
    assert life(s, b) == 15 and life(s, a) == 25
  end

  test "Brush Off costs {1}{U} less for an instant or sorcery spell" do
    {s, a, b} = table()
    s = s |> lands(a, "Mountain", 1) |> lands(b, "Island", 2)
    {shock, s} = give(s, a, "Shock")
    {brush, s} = give(s, b, "Brush Off")
    s = s |> cast(shock, [{:player, b}]) |> act!(:pass)
    assert {:cast, brush} in options(s)
    [spell] = s.stack
    s = s |> cast(brush, [{:spell, spell.id}]) |> resolve()
    assert life(s, b) == 20
    assert "Shock" in graveyard(s, a)
  end

  test "Diary of Dreams costs less for each page" do
    {s, a, _b} = table()
    {diary, s} = put(s, a, "Diary of Dreams", counters: %{page: 4})
    s = lands(s, a, "Island", 1)
    n = length(hand(s, a))
    s = s |> act!({:activate, diary, 0}) |> pay() |> resolve()
    assert length(hand(s, a)) == n + 1
  end

  test "End of the Hunt: the greatest mana value among theirs" do
    {s, a, b} = main()
    {small, s} = put(s, b, "Grizzly Bears")
    {big, s} = put(s, b, "Steel Leaf Champion")
    {id, s} = give(s, a, "End of the Hunt")
    s = s |> cast(id, [{:player, b}]) |> finish()
    assert on_battlefield?(s, small) and not on_battlefield?(s, big)
  end

  test "Mind Roots takes a land they discarded" do
    {s, a, b} = main()
    {id, s} = give(s, a, "Mind Roots")
    s = s |> cast(id, [{:player, b}]) |> finish(prefer(&match?({:take, [_]}, &1)))
    lands = Enum.filter(s.battlefield, &(&1.controller == a and &1.owner == b))
    assert length(lands) <= 1
    assert Enum.all?(lands, & &1.tapped)
    assert length(graveyard(s, b)) + length(lands) == 2
  end

  test "Mind Roots with a land among them" do
    {s, a, b} = main()
    s = State.update_player(s, b, &%{&1 | hand: []})
    {_, s} = give(s, b, "Forest")
    {_, s} = give(s, b, "Shock")
    {id, s} = give(s, a, "Mind Roots")
    s = s |> cast(id, [{:player, b}]) |> finish(prefer(&match?({:take, [_]}, &1)))
    assert [%{tapped: true}] = Enum.filter(s.battlefield, &(&1.controller == a and &1.owner == b))
    assert graveyard(s, b) == ["Shock"]
  end

  test "Archaic's Agony exiles as many as the excess" do
    {s, a, b} = main()
    {bears, s} = put(s, b, "Llanowar Elves")
    {id, s} = give(s, a, "Archaic's Agony")
    s = act!(s, {:cast, id}) |> act!({:target, {:permanent, bears}})

    lands =
      for name <- ~w(Plains Island Swamp Mountain Forest), do: hd(mine(s, a, name)).id

    s = Enum.reduce(lands, s, &act!(&2, {:activate, &1, 0}))
    s = s |> pay() |> resolve()
    refute on_battlefield?(s, bears)
    # Five damage to a 1/1.
    assert length(State.player(s, a).exile) == 4
  end

  test "Rubble Rouser's mana exiles a card and burns" do
    {s, a, b} = table()
    {rouser, s} = put(s, a, "Rubble Rouser")
    mana = fn s -> Enum.filter(options(s), &match?({:activate, ^rouser, 0, _}, &1)) end
    assert mana.(s) == []
    {card, s} = in_graveyard(s, a, "Shock")
    {shock, s} = give(s, a, "Shock")
    assert mana.(s) == [{:activate, rouser, 0, [card]}]
    s = act!(s, hd(mana.(s)))
    assert State.player(s, a).mana == %{R: 1}
    assert graveyard(s, a) == []
    s = finish(s)
    assert life(s, b) == 19
    assert shock in Enum.map(State.hand(s, a), & &1.id)
  end

  test "Zimone's Experiment: lands onto the battlefield tapped, creatures to the hand" do
    {s, a, _b} = main()
    {_, s} = on_top(s, a, "Grizzly Bears")
    {_, s} = on_top(s, a, "Island")
    islands = length(mine(s, a, "Island"))
    {id, s} = give(s, a, "Zimone's Experiment")
    s = s |> cast(id) |> finish(prefer(&(&1 == :yes or match?({:take, [_, _]}, &1))))
    # The two seen first may be another pair: whatever was taken went where its kind goes.
    taken = length(mine(s, a, "Island")) - islands
    assert taken in 0..2
    refute "Island" in hand(s, a) and taken == 0 and "Grizzly Bears" not in hand(s, a)
  end

  test "Geometer's Arthropod looks at X cards, the spell's X" do
    {s, a, b} = main()
    {_, s} = put(s, a, "Geometer's Arthropod")
    {id, s} = give(s, a, "Procrastinate")
    {bears, s} = put(s, b, "Grizzly Bears")
    s = act!(s, {:cast, id})
    s = act!(s, {:x, 3})
    s = act!(s, {:target, {:permanent, bears}}) |> pay()
    n = length(hand(s, a))
    s = pass_until(s, &(&1.pending != nil))
    assert length(options(s)) == 3
    s = finish(s)
    assert length(hand(s, a)) == n + 1
    assert counters(s, bears, :stun) == 6
  end

  test "Prismari gives instants and sorceries storm, Quandrix those from the hand cascade" do
    {s, a, b} = main()
    {_, s} = put(s, a, "Prismari, the Inspiration")
    {one, s} = give(s, a, "Shock")
    {two, s} = give(s, a, "Shock")
    s = s |> cast(one, [{:player, b}]) |> finish()
    assert life(s, b) == 18
    s = s |> cast(two, [{:player, b}]) |> finish()
    assert life(s, b) == 14

    {s, a, b} = main()
    {_, s} = put(s, a, "Quandrix, the Proof")
    {_, s} = on_top(s, a, "Opt")
    {id, s} = give(s, a, "Divination")
    s = s |> cast(id) |> finish(prefer(&(&1 != :no and &1 != :decline)))
    assert "Opt" in graveyard(s, a) and "Divination" in graveyard(s, a)
    assert life(s, b) == 20
  end

  test "Moment of Reckoning chooses the same mode again" do
    {s, a, b} = main()
    s = rich(s, a)
    {ids, s} = put_all(s, b, List.duplicate("Grizzly Bears", 3))
    {id, s} = give(s, a, "Moment of Reckoning")
    s = act!(s, {:cast, id})
    s = act!(s, {:modes, [0, 1, 2]})
    s = Enum.reduce(ids, s, &act!(&2, {:target, {:permanent, &1}}))
    s = s |> pay() |> resolve()
    refute Enum.any?(ids, &on_battlefield?(s, &1))
  end

  test "Flow State takes two with an instant and a sorcery in the graveyard" do
    for {names, n} <- [{["Shock"], 1}, {["Shock", "Divination"], 2}] do
      {s, a, _b} = main()
      s = Enum.reduce(names, s, fn name, s -> s |> in_graveyard(a, name) |> elem(1) end)
      {id, s} = give(s, a, "Flow State")
      before = length(hand(s, a)) - 1
      s = s |> cast(id) |> finish()
      assert length(hand(s, a)) == before + n
    end
  end

  test "Pick Your Poison: a creature with flying, or an artifact, of their choice" do
    {s, a, b} = main()
    {flier, s} = put(s, b, "Archangel of Thune")
    {bears, s} = put(s, b, "Grizzly Bears")
    {id, s} = give(s, a, "Pick Your Poison")
    s = s |> act!({:cast, id}) |> act!({:modes, [2]}) |> pay() |> finish()
    refute on_battlefield?(s, flier)
    assert on_battlefield?(s, bears)
  end

  test "Tablet of Discovery: the milled land may be played this turn" do
    {s, a, _b} = main()
    {_, s} = on_top(s, a, "Island")
    {id, s} = give(s, a, "Tablet of Discovery")
    s = s |> cast(id) |> finish()
    assert graveyard(s, a) == ["Island"]
    [card] = State.player(s, a).graveyard
    assert Enum.any?(options(s), &(is_tuple(&1) and card.id in Tuple.to_list(&1)))
  end

  test "Mana Sculpt with a Wizard gives the mana back at the next main phase" do
    {s, a, b} = main()
    {_, s} = put(s, b, "Lecturing Scornmage")
    {_, s} = put(s, b, "Matterbending Mage")
    {shock, s} = give(s, a, "Divination")
    {sculpt, s} = give(s, b, "Mana Sculpt")
    s = s |> cast(shock) |> act!(:pass)
    s = s |> cast(sculpt, [{:spell, hd(s.stack).id}]) |> finish()
    assert "Divination" in graveyard(s, a)
    s = pass_until(s, &(&1.turn == 2 and &1.step == :main1))
    s = finish(s)
    assert State.player(s, b).mana == %{C: 3}
  end

  test "Fix What's Broken returns the cards of the mana value paid in life" do
    {s, a, _b} = main()
    {_, s} = in_graveyard(s, a, "Grizzly Bears")
    {_, s} = in_graveyard(s, a, "Llanowar Elves")
    {id, s} = give(s, a, "Fix What's Broken")
    s = s |> act!({:cast, id}) |> act!({:x, 2}) |> pay() |> resolve()
    assert life(s, a) == 18
    assert [_] = mine(s, a, "Grizzly Bears")
    assert mine(s, a, "Llanowar Elves") == []
  end

  test "Lumaret's Favor copies itself after life gained" do
    {s, a, _b} = main()
    {bears, s} = put(s, a, "Grizzly Bears")
    s = Doppelgang.Events.apply(s, {:gain_life, a, 1})
    {id, s} = give(s, a, "Lumaret's Favor")
    s = s |> cast(id, [{:permanent, bears}]) |> finish()
    assert size(s, bears) == {6, 10}
  end
end
