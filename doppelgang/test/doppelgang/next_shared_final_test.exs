defmodule Doppelgang.NextSharedFinalTest do
  # Single rules of the cards of the shared list that were left for last.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.State

  describe "The Ozolith: counters of what left, moved on (122.5, 603.10a)" do
    test "takes the counters a creature had as it left, and moves all of them onto a creature" do
      {s, a, _} = table()
      s = lands(s, a, "Mountain", 1)
      {ozolith, s} = put(s, a, "The Ozolith")
      {bears, s} = put(s, a, "Elvish Mystic", counters: %{p1p1: 1, flying: 1})
      {plain, s} = put(s, a, "Grizzly Bears")
      {elk, s} = put(s, a, "Elvish Mystic")
      {shock, s} = give(s, a, "Shock")
      {bolt, s} = give(s, a, "Shock")
      s = s |> cast(shock, [{:permanent, plain}]) |> finish()
      # One that had no counters gives none (603.4).
      assert State.permanent(s, ozolith).counters == %{}
      s = lands(s, a, "Mountain", 1)
      s = s |> cast(bolt, [{:permanent, bears}]) |> finish()
      assert counters(s, ozolith, :p1p1) == 1 and counters(s, ozolith, :flying) == 1

      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :target))
      s = s |> act!({:target, {:permanent, elk}})
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :may))
      s = s |> act!(:yes)
      assert State.permanent(s, ozolith).counters == %{}
      assert counters(s, elk, :p1p1) == 1 and counters(s, elk, :flying) == 1
      assert size(s, elk) == {2, 2}
    end
  end

  test "Murktide Regent: a counter for each instant and sorcery card delved away (702.66a)" do
    {s, a, _} = table()
    s = lands(s, a, "Island", 2)
    {regent, s} = give(s, a, "Murktide Regent")

    {cards, s} =
      Enum.map_reduce(
        ["Shock", "Divination", "Grizzly Bears", "Grizzly Bears", "Elvish Mystic", "Shock"],
        s,
        &in_graveyard(&2, a, &1)
      )

    s = act!(s, {:cast, regent})
    s = Enum.reduce(Enum.take(cards, 5), s, &act!(&2, {:delve, &1}))
    s = s |> pay() |> resolve()
    assert graveyard(s, a) == ["Shock"]
    regent = Enum.find(s.battlefield, &(&1.card.name == "Murktide Regent")).id
    assert counters(s, regent, :p1p1) == 2 and size(s, regent) == {5, 5}
  end

  describe "Raubahn, Bull of Ala Mhigo" do
    test "ward costs life equal to its power as the ability resolves (702.21a)" do
      {s, a, b} = table()
      s = lands(s, b, "Mountain", 1)
      {raubahn, s} = put(s, a, "Raubahn, Bull of Ala Mhigo", counters: %{p1p1: 1})
      {shock, s} = give(s, b, "Shock")
      s = s |> act!(:pass) |> cast(shock, [{:permanent, raubahn}])
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :may))
      declined = s |> act!(:no) |> finish()
      assert life(declined, b) == 20 and State.permanent(declined, raubahn).damage == 0
      paid = s |> act!(:yes) |> finish()
      assert life(paid, b) == 17 and State.permanent(paid, raubahn).damage == 2
    end

    test "attaches up to one Equipment to an attacking creature as it attacks (701.3a)" do
      {s, a, _} = table()
      {raubahn, s} = put(s, a, "Raubahn, Bull of Ala Mhigo")
      {axe, s} = put(s, a, "Bonesplitter")
      s = s |> to_attacks() |> attack([raubahn])
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :target))
      none = s |> act!(:no_target) |> act!({:target, {:permanent, raubahn}}) |> resolve()
      assert State.permanent(none, axe).attached_to == nil

      s = s |> act!({:target, {:permanent, axe}}) |> act!({:target, {:permanent, raubahn}})
      s = resolve(s)
      assert State.permanent(s, axe).attached_to == raubahn and size(s, raubahn) == {4, 2}
    end
  end

  test "Enlightened Confidant: a surveilled card costing no more than the life gained comes to hand" do
    for {top, kept?} <- [{"Murktide Regent", true}, {"Walking Skyscraper", false}] do
      {s, a, _} = table()
      s = lands(s, a, "Plains", 4)
      {_, s} = put(s, a, "Enlightened Confidant")
      {mercy, s} = give(s, a, "Angel's Mercy")
      {_, s} = on_top(s, a, top)
      s = s |> cast(mercy) |> resolve()
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :surveil))
      s = act!(s, Enum.find(decision(s).options, &match?({:surveil, [], [_]}, &1)))
      s = pass_until(s, &(&1.step != :end))
      assert top in hand(s, a) == kept?
      assert top in graveyard(s, a) == not kept?
    end
  end

  describe "Ultimecia, Time Sorceress: mana and eight cards from the graveyard, both or neither" do
    defp at_end_step(cards) do
      {s, a, _} = table()
      s = rich(s, a)
      {ultimecia, s} = put(s, a, "Ultimecia, Time Sorceress")
      {_, s} = Enum.map_reduce(1..cards, s, fn _, s -> in_graveyard(s, a, "Shock") end)
      {pass_until(s, &(&1.step == :end and (&1.pending != nil or &1.stack == []))), a, ultimecia}
    end

    test "paid, it transforms and its controller takes an extra turn (712, 500.7)" do
      {s, a, ultimecia} = at_end_step(9)
      assert decision(s).kind == :may
      s = act!(s, :yes)
      turn = s.turn

      s = Enum.reduce(1..8, s, fn _, s -> act!(s, hd(decision(s).options)) end)
      s = s |> pay() |> finish()
      assert State.permanent(s, ultimecia).card.name == "Ultimecia, Omnipotent"
      assert length(State.player(s, a).exile) == 8 and graveyard(s, a) == ["Shock"]
      s = pass_until(s, &(&1.turn > turn))
      assert s.active == a
    end

    test "with seven cards there, it can't be done" do
      {s, _, ultimecia} = at_end_step(7)
      s = finish(s)
      assert State.permanent(s, ultimecia).card.name == "Ultimecia, Time Sorceress"
    end
  end

  describe "Najeela, the Blade-Blossom" do
    test "the attacking Warrior's controller makes a Warrior, tapped and attacking (508.4)" do
      {s, a, b} = table()
      # The opponent's Najeela: the token is the attacker's all the same.
      {_, s} = put(s, b, "Najeela, the Blade-Blossom")
      {mine, s} = put(s, a, "Najeela, the Blade-Blossom")
      s = s |> to_attacks() |> attack([mine])
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :may))
      assert decision(s).player in [a, b]
      s = act!(s, :yes)
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :may))
      s = act!(s, :yes)
      s = pass_until(s, &(&1.stack == [] and &1.pending != nil))
      tokens = for o <- s.battlefield, o.token, do: o
      assert length(tokens) == 2
      assert Enum.all?(tokens, &(&1.controller == a and &1.tapped and &1.id in s.attackers))
    end

    test "only during combat: attackers untap and there is another combat phase (506.1, 500.8)" do
      {s, a, _} = table()
      s = rich(s, a)
      {najeela, s} = put(s, a, "Najeela, the Blade-Blossom")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = pass_until(s, &(&1.turn == 3 and &1.step == :main1))
      refute {:activate, najeela, 0} in options(s)
      s = s |> to_attacks() |> act!({:attack, bears}) |> act!(:done)
      assert State.permanent(s, bears).tapped and {:activate, najeela, 0} in options(s)
      s = s |> act!({:activate, najeela, 0}) |> pay() |> resolve()
      refute State.permanent(s, bears).tapped
      assert Doppelgang.Characteristics.has?(s, State.permanent(s, bears), :lifelink)
      s = pass_until(s, &(&1.step in [:end_of_combat, :main2]))
      s = pass_until(s, &(&1.step != :end_of_combat))
      assert s.step == :beginning_of_combat and s.turn == 3
    end
  end

  test "Zidane, Tantalus Thief: a Treasure as the opponent gains control of the creature back" do
    {s, a, b} = table()
    s = rich(s, a)
    {bears, s} = put(s, b, "Grizzly Bears")
    {zidane, s} = give(s, a, "Zidane, Tantalus Thief")
    s = s |> cast(zidane) |> resolve()
    s = s |> act!({:target, {:permanent, bears}}) |> resolve()
    stolen = State.permanent(s, bears)
    assert stolen.controller == a and not stolen.tapped
    assert Doppelgang.Characteristics.has?(s, stolen, :haste)
    assert Doppelgang.Characteristics.has?(s, stolen, :lifelink)
    # Gaining control oneself is not an opponent gaining it.
    refute Enum.any?(s.battlefield, & &1.token)

    s = pass_until(s, &(&1.turn == 2))
    assert State.permanent(s, bears).controller == b
    assert [%{controller: ^a}] = for(o <- s.battlefield, o.token, do: o)
  end

  test "Plasm Capture: mana for the countered spell at the next first main phase (505.1)" do
    {s, a, _} = table()
    s = rich(s, a, 4)
    {bears, s} = give(s, a, "Grizzly Bears")
    {capture, s} = give(s, a, "Plasm Capture")
    s = cast(s, bears)
    s = s |> cast(capture, [{:spell, hd(s.stack).id}]) |> finish()
    assert graveyard(s, a) == ["Plasm Capture", "Grizzly Bears"]
    total = fn s -> State.player(s, a).mana |> Map.values() |> Enum.sum() end
    # Not this turn's second main phase, nor the opponent's turn.
    s = pass_until(s, &(&1.step == :main2))
    assert s.stack == [] and total.(s) == 0
    s = pass_until(s, &(&1.turn == 2 and &1.step == :main2))
    assert total.(s) == 0
    s = pass_until(s, &(&1.turn == 3 and &1.step == :main1 and &1.stack != []))
    s = finish(s)
    assert total.(s) == 2
  end

  test "Invert Polarity: the spell is its caster's with new targets, or countered (705, 115.7c)" do
    outcomes =
      for seed <- 1..12 do
        {s, a, b} = table()
        s = s |> lands(a, "Island", 2) |> lands(a, "Mountain", 1) |> lands(b, "Mountain", 1)
        {bears, s} = put(s, a, "Grizzly Bears")
        {shock, s} = give(s, b, "Shock")
        {invert, s} = give(s, a, "Invert Polarity")
        s = s |> act!(:pass) |> cast(shock, [{:permanent, bears}])
        s = %{s | rng: :rand.seed_s(:exsss, {seed, seed, seed})}
        s = s |> act!(:pass) |> cast(invert, [{:spell, hd(s.stack).id}])
        s = pass_until(s, &(&1.pending != nil or &1.stack == []))

        if s.stack == [] do
          # Lost: countered.
          assert State.permanent(s, bears) != nil and life(s, b) == 20
          assert "Shock" in graveyard(s, b)
          :lost
        else
          assert Enum.find(s.stack, &(&1.card.name == "Shock")).controller == a
          assert decision(s).kind == :may and decision(s).player == a
          s = act!(s, :yes)
          s = s |> act!({:target, {:player, b}}) |> finish()
          assert life(s, b) == 18 and State.permanent(s, bears) != nil
          assert "Shock" in graveyard(s, b)
          :won
        end
      end

    assert :won in outcomes and :lost in outcomes
  end

  test "Kain, Traitorous Dragoon: the damaged player takes it; cards, Treasures and life lost" do
    {s, a, b} = table()
    {kain, s} = put(s, a, "Kain, Traitorous Dragoon")
    s = to_attacks(s)
    assert Doppelgang.Characteristics.has?(s, State.permanent(s, kain), :flying)
    cards = length(State.hand(s, a))
    s = attack(s, [kain])
    s = if s.pending != nil and decision(s).kind == :block, do: act!(s, :done), else: s
    s = pass_until(s, &(&1.step == :main2 and &1.stack == []))
    assert State.permanent(s, kain).controller == b and life(s, b) == 18
    assert length(State.hand(s, a)) == cards + 2 and life(s, a) == 18
    treasures = for o <- s.battlefield, o.token, do: o
    assert length(treasures) == 2 and Enum.all?(treasures, &(&1.controller == a and &1.tapped))
    # Not its new controller's turn: no flying.
    refute Doppelgang.Characteristics.has?(s, State.permanent(s, kain), :flying)
  end

  test "Call of the Death-Dweller: a counter on either of the creatures returned, then another" do
    {s, a, _} = table()
    s = lands(s, a, "Swamp", 3)
    {bears, s} = in_graveyard(s, a, "Grizzly Bears")
    {mystic, s} = in_graveyard(s, a, "Elvish Mystic")
    {_, s} = in_graveyard(s, a, "Grizzly Bears")
    {call, s} = give(s, a, "Call of the Death-Dweller")
    s = act!(s, {:cast, call})
    s = act!(s, {:target, {:card, bears}})
    # 3 or less in total: not the other Bears with these.
    assert Enum.sort(options(s)) == Enum.sort([{:target, {:card, mystic}}, :no_target])
    s = s |> act!({:target, {:card, mystic}}) |> pay()
    s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :choose_each))

    [bears, mystic] =
      for name <- ["Grizzly Bears", "Elvish Mystic"],
          do: Enum.find(s.battlefield, &(&1.card.name == name)).id

    assert Enum.sort(options(s)) == Enum.sort([{:choose, bears}, {:choose, mystic}])
    s = act!(s, {:choose, mystic})
    s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :choose_each))
    s = s |> act!({:choose, bears}) |> finish()
    assert counters(s, mystic, :deathtouch) == 1 and counters(s, bears, :menace) == 1
    assert Doppelgang.Characteristics.has?(s, State.permanent(s, mystic), :deathtouch)
    assert Doppelgang.Characteristics.has?(s, State.permanent(s, bears), :menace)
    assert graveyard(s, a) == ["Call of the Death-Dweller", "Grizzly Bears"]
  end
end
