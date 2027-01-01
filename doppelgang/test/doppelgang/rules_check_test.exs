defmodule Doppelgang.RulesCheckTest do
  # Faults found when the rules added with the cards of every set were compared with the
  # comprehensive rules.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.State

  # Casts what's in hand or activates, taking `picks` in their order where they're options.
  defp go(s, picks \\ []) do
    cond do
      s.pending == nil and s.stack == [] ->
        s

      s.pending == nil ->
        s |> act!(:pass) |> go(picks)

      true ->
        options = options(s)
        pick = Enum.find(picks, hd(options), &(&1 in options))
        s |> act!(pick) |> go(List.delete(picks, pick))
    end
  end

  defp play(s, p, name, picks \\ []) do
    {id, s} = give(s, p, name)
    s |> act!({:cast, id}) |> go(picks)
  end

  # 702.51a
  describe "convoke finds a way to pay whenever there is one" do
    # Two Mountains and a creature that's red and green: it has to pay for {G}.
    test "with creatures of several colours" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Fallaji Wayfarer", tapped: true)
      s = lands(s, a, "Mountain", 2)
      {emissary, s} = put(s, a, "Burning-Tree Emissary")
      {radha, s} = give(s, a, "Radha, Heart of Keld")
      assert {:cast, radha} in options(s)
      s = act!(s, {:cast, radha}) |> go()
      assert State.permanent(s, emissary).tapped
      assert mine(s, a, "Radha, Heart of Keld") != []
    end

    test "with creatures that make mana of another colour than their own" do
      {s, a, _} = table()
      # The Pilgrim makes {W} only, and is green.
      {_, s} = put_all(s, a, ["Avacyn's Pilgrim", "Savannah Lions"])
      {id, s} = give(s, a, "Sprout Swarm")
      assert {:cast, id} in options(s)
      s = act!(s, {:cast, id}) |> go([:no_buyback])
      assert Enum.any?(s.battlefield, & &1.token)
    end

    test "for X too" do
      {s, a, _} = table()
      s = lands(s, a, "Forest", 3)
      {_, s} = put_all(s, a, ["Grizzly Bears", "Grizzly Bears"])
      {id, s} = give(s, a, "Chord of Calling")
      assert {:x, 2} in options(act!(s, {:cast, id}))
      refute {:x, 3} in options(act!(s, {:cast, id}))
    end
  end

  # 701.30c: a card revealed to clash and put back wasn't scried.
  test "clashing isn't scrying" do
    {s, a, _} = table()
    s = rich(s, a)
    {adept, s} = put(s, a, "Flamespeaker Adept")
    s = play(s, a, "Adder-Staff Boggart")
    assert Enum.any?(s.events, &match?({:clash, ^a, _}, &1))
    assert size(s, adept) == {2, 3}
    refute Enum.any?(s.events, &match?({:scry, _, _, _}, &1))
  end

  # 119.9
  test "gaining or losing 0 life is no event" do
    {s, a, b} = table()
    s = Doppelgang.Events.apply(s, {:lose_life, b, 0})
    s = Doppelgang.Events.apply(s, {:gain_life, a, 0})
    s = Doppelgang.Events.apply(s, {:lose_life, a, -2})
    assert {life(s, a), life(s, b)} == {20, 20}
    refute Enum.any?(s.events, &(elem(&1, 0) in [:gain_life, :lose_life]))
  end

  # 119.3
  test "life lost to damage that's doubled as it's lost is all life lost this turn" do
    {s, a, b} = table()
    s = rich(s, a)
    {_, s} = put(s, a, "Bloodletter of Aclazotz")
    s = play(s, a, "Lightning Bolt", [{:target, {:player, b}}])
    assert life(s, b) == 14
    assert State.life_lost(s, b) == 6
  end

  # 202.3e
  test "a permanent's mana value has 0 for X, a spell's the number chosen" do
    {s, a, b} = table()
    s = s |> rich(a) |> rich(b)
    {hydra, s} = put(s, b, "Hooded Hydra", x: 4, counters: %{p1p1: 4})
    s = play(s, a, "Deliver from Chaos", [{:target, {:permanent, hydra}}])
    assert length(Enum.filter(s.battlefield, & &1.token)) == 2
  end

  describe "damage shields" do
    # 615.1, 120.4: all a source deals at once is one time it deals damage.
    test "\"the next time that creature would deal damage\" is all it deals at once" do
      {s, a, b} = start()
      s = rich(s, b)
      {trampler, s} = put(s, a, "Colossal Dreadmaw")
      {bears, s} = put(s, b, "Grizzly Bears")
      s = s |> to_attacks() |> attack([trampler]) |> block([{bears, trampler}])
      {strike, s} = give(s, b, "Awe Strike")
      s = if {:cast, strike} in options(s), do: s, else: act!(s, :pass)
      before = life(s, b)
      s = s |> cast(strike, [{:permanent, trampler}]) |> resolve() |> finish_combat()
      assert on_battlefield?(s, bears)
      assert life(s, b) == before + 6
    end

    test "\"the next time it would deal combat damage, it deals double\" is over then" do
      {s, a, b} = start()
      {bears, s} = put(s, a, "Grizzly Bears")
      bears_did = [{:permanent, bears}]

      shield = %{
        damage: :combat,
        amount: :all,
        once: true,
        to: nil,
        by: bears_did,
        instead: nil,
        then: [],
        change: {:times, 2}
      }

      s = State.add_effect(s, nil, %{damage_shield: shield, player: a, by: nil})
      hit = fn s -> {State.permanent(s, bears), {:player, b}, 2} end
      s = Doppelgang.Damage.deal_all(s, [hit.(s)], :combat_damage)
      assert life(s, b) == 16
      s = Doppelgang.Damage.deal_all(s, [hit.(s)], :combat_damage)
      assert life(s, b) == 14
    end

    # 616.1: the player it's dealt to orders what changes it.
    test "what prevents some comes before what doubles the rest" do
      {s, a, b} = table()
      s = rich(s, a)
      {_, s} = put(s, a, "Fiendish Duo")
      {_, s} = put(s, b, "Sphere of Law")
      s = play(s, a, "Lightning Bolt", [{:target, {:player, b}}])
      assert life(s, b) == 18
    end

    # 608.2h: a creature that's gone dealt its ability's damage as what it last was.
    test "\"by creatures\" is also by one sacrificed for its ability" do
      {s, a, b} = table()
      {istvan, s} = put(s, b, "Uncle Istvan")
      {fanatic, s} = put(s, a, "Mogg Fanatic")
      s = s |> act!({:activate, fanatic, 0}) |> go([{:target, {:permanent, istvan}}])
      assert State.permanent(s, istvan).damage == 0
    end
  end

  # 616.1: the affected player doubles first, then adds.
  test "damage is doubled before more is added" do
    {s, a, b} = table()
    s = rich(s, a)
    {_, s} = put_all(s, a, ["Furnace of Rath", "Torbran, Thane of Red Fell"])
    s = play(s, a, "Lightning Bolt", [{:target, {:player, b}}])
    assert life(s, b) == 12
  end

  test "\"their total power\" of those that attacked" do
    {s, a, _} = start()
    {king, s} = put(s, a, "Witch-king, Sky Scourge")
    s = s |> to_attacks() |> act!({:attack, king}) |> act!(:done) |> resolve()
    assert length(State.player(s, a).exile) == 5
  end

  describe "protection from the chosen color doesn't remove" do
    test "the Aura that gives it" do
      for name <- ["Flickering Ward", "Cho-Manno's Blessing", "Pentarch Ward"] do
        {s, a, _} = table()
        s = rich(s, a)
        {bears, s} = put(s, a, "Grizzly Bears")
        {strength, s} = put(s, a, "Holy Strength", attached_to: bears)
        s = play(s, a, name, [{:target, {:permanent, bears}}, {:colour, :W}])
        assert has?(s, bears, {:protection, {:colour, :W}})
        assert mine(s, a, name) != []
        refute on_battlefield?(s, strength)
      end
    end

    test "its controller's Auras and Equipment (Benevolent Blessing)" do
      {s, a, b} = table()
      s = rich(s, a)
      {bears, s} = put(s, a, "Grizzly Bears")
      {own, s} = put(s, a, "Holy Strength", attached_to: bears)
      {theirs, s} = put(s, b, "Pacifism", attached_to: bears)

      s =
        play(s, a, "Benevolent Blessing", [{:target, {:permanent, bears}}, {:colour, :W}])

      assert has?(s, bears, {:protection, {:colour, :W}})
      assert mine(s, a, "Benevolent Blessing") != []
      assert on_battlefield?(s, own)
      refute on_battlefield?(s, theirs)
    end
  end

  describe "\"it\" and \"its\" are never the player targeted or the spell itself" do
    test "renowned, of the creature targeted (Enshrouding Mist)" do
      {s, a, _} = table()
      s = rich(s, a)
      {one, s} = put(s, a, "Goblin Glory Chaser", renowned: true, tapped: true)
      {other, s} = put(s, a, "Goblin Glory Chaser", tapped: true)
      s = play(s, a, "Enshrouding Mist", [{:target, {:permanent, one}}])
      s = play(s, a, "Enshrouding Mist", [{:target, {:permanent, other}}])
      refute State.permanent(s, one).tapped
      assert State.permanent(s, other).tapped
    end

    test "its power, of the creature the target sacrificed (Consume)" do
      {s, a, b} = table()
      s = rich(s, a)
      {giant, s} = put(s, b, "Hill Giant")
      {_, s} = put(s, b, "Ornithopter")
      {id, s} = give(s, a, "Consecrate")
      s = s |> act!({:cast_with, id, :split}) |> go([{:target, {:player, b}}])
      refute on_battlefield?(s, giant)
      assert life(s, a) == 23
    end

    test "its power, of what died or left (Dying Wish, Ukkima)" do
      {s, a, b} = table()
      s = rich(s, a)
      {giant, s} = put(s, a, "Hill Giant")
      {_, s} = put(s, a, "Dying Wish", attached_to: giant)
      s = play(s, a, "Murder", [{:target, {:permanent, giant}}, {:target, {:player, b}}])
      assert {life(s, a), life(s, b)} == {23, 17}
      s = rich(s, a)
      {ukkima, s} = put(s, a, "Ukkima, Stalking Shadow")
      s = play(s, a, "Murder", [{:target, {:permanent, ukkima}}, {:target, {:player, b}}])
      assert {life(s, a), life(s, b)} == {25, 15}
    end
  end

  # 601.2d
  test "counters distributed among fewer targets than there may be" do
    {s, a, _} = table()
    s = rich(s, a)
    {[bears, giant], s} = put_all(s, a, ["Grizzly Bears", "Hill Giant"])
    picks = [{:target, {:permanent, bears}}, {:target, {:permanent, giant}}, :no_target]
    s = play(s, a, "Defend the Celestus", picks ++ [{:divide, 2}])
    assert {counters(s, bears, :p1p1), counters(s, giant, :p1p1)} == {2, 1}

    {myojin, s} =
      put(s, a, "Myojin of Towering Might", counters: %{indestructible: 1})

    s = s |> act!({:activate, myojin, 0}) |> go(picks ++ [{:divide, 5}])
    added = for id <- [bears, giant, myojin], do: counters(s, id, :p1p1)
    assert Enum.sum(added) == 3 + 8
  end

  test "a card with a number in its name is known by it" do
    assert Doppelgang.Card.get("Guan Yu's 1,000-Li March").types == [:sorcery]
  end

  test "target opponent gains control of it: of the creature that says so (Goblin Cadets)" do
    {s, a, b} = start()
    {goblin, s} = put(s, a, "Goblin Cadets")
    {giant, s} = put(s, b, "Hill Giant")
    s = s |> to_attacks() |> attack([goblin]) |> block([{giant, goblin}])
    s = go(s, [{:target, {:player, b}}])
    assert State.permanent(s, goblin).controller == b
    refute goblin in s.attackers
  end

  test "a spell put into its owner's library second from the top (Commit)" do
    {s, a, _} = table()
    s = rich(s, a)
    {angel, s} = give(s, a, "Serra Angel")
    {commit, s} = give(s, a, "Commit")
    s = s |> act!({:cast, angel}) |> pay()
    target = {:target, {:spell, hd(s.stack).id}}
    s = s |> act!({:cast, commit}) |> go([target])
    assert Enum.at(State.player(s, a).library, 1).card.name == "Serra Angel"
  end
end
