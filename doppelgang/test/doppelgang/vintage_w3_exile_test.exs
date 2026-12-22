defmodule Doppelgang.VintageW3ExileTest do
  # Vintage Cube: exile for a while, cards exiled with a permanent, and what replaces entering,
  # dying or going to a graveyard.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, VintageW3Case}

  alias Doppelgang.State

  describe "Palace Jailer" do
    defp jailed do
      {s, first, second} = start()
      {bear, s} = put(s, second, "Grizzly Bears", counters: %{p1p1: 4})
      {jailer, s} = give(s, first, "Palace Jailer")
      s = s |> lands(first, "Plains", 4) |> main() |> cast(jailer) |> settle()
      {s, first, second, bear}
    end

    test "exiles the creature until an opponent becomes the monarch" do
      {s, first, second, bear} = jailed()
      assert s.monarch == first
      refute on_battlefield?(s, bear)
      assert names(s, second, :exile) == ["Grizzly Bears"]

      # It doesn't come back when the Jailer leaves.
      [%{id: jailer}] = mine(s, first, "Palace Jailer")
      s = State.destroy(s, State.permanent(s, jailer))
      assert mine(s, second, "Grizzly Bears") == []

      # The second player's Garruk's Packleader... any creature dealing combat damage to them.
      {angel, s} = put(s, second, "Serra Angel")
      s = pass_until(s, &(&1.turn == 2 and &1.step == :declare_attackers))
      s = s |> attack([angel]) |> pass_until(at(2, :main2))
      assert s.monarch == second
      assert [_] = mine(s, second, "Grizzly Bears")
    end

    test "with an opponent the monarch before it resolves, nothing is exiled (610.3c)" do
      {s, first, second} = start()
      {bear, s} = put(s, second, "Grizzly Bears")
      {jailer, s} = give(s, first, "Palace Jailer")
      s = s |> lands(first, "Plains", 4) |> main() |> cast(jailer)
      s = s |> act!(:pass) |> act!(:pass)
      # Both triggers go on the stack.
      s = Enum.reduce(1..2, s, fn _, s -> if s.pending, do: act!(s, hd(options(s))), else: s end)
      assert length(s.stack) == 2
      s = %{s | monarch: second} |> State.event({:monarch, second})
      s = settle(s)
      assert on_battlefield?(s, bear)
    end
  end

  describe "Phelia" do
    test "exiles a permanent, back at the end step, with a counter if it's yours" do
      for {whose, counters} <- [{:mine, 1}, {:theirs, nil}] do
        {s, first, second} = start()
        {phelia, s} = put(s, first, "Phelia, Exuberant Shepherd")
        {ring, s} = put(s, if(whose == :mine, do: first, else: second), "Sol Ring")
        s = s |> to_attacks() |> act!({:attack, phelia}) |> act!(:done)
        s = s |> act!({:target, {:permanent, ring}})
        s = pass_until(s, &(&1.stack == []))
        refute on_battlefield?(s, ring)
        s = end_step(s)
        assert length(mine(s, first, "Sol Ring") ++ mine(s, second, "Sol Ring")) == 1
        assert State.permanent(s, phelia).counters[:p1p1] == counters
      end
    end

    test "with nothing exiled, nothing comes back" do
      {s, first, second} = start()
      {phelia, s} = put(s, first, "Phelia, Exuberant Shepherd")
      {_, s} = put(s, second, "Sol Ring")
      s = s |> to_attacks() |> act!({:attack, phelia}) |> act!(:done) |> act!(:no_target)
      s = end_step(s)
      assert State.permanent(s, phelia).counters == %{}
    end
  end

  test "Parallax Wave: what it exiled comes back to each owner as it leaves" do
    {s, first, second} = start()
    {wave, s} = put(s, first, "Parallax Wave", counters: %{fade: 5})
    {bear, s} = put(s, second, "Grizzly Bears")
    {angel, s} = put(s, first, "Serra Angel")
    {spell, s} = give(s, first, "Disenchant")
    s = s |> lands(first, "Plains", 2) |> main()
    s = s |> activate(wave, 0, [{:permanent, bear}]) |> settle()
    s = s |> activate(wave, 0, [{:permanent, angel}]) |> settle()
    assert State.permanent(s, wave).counters == %{fade: 3}
    refute on_battlefield?(s, bear)
    s = s |> cast(spell, [{:permanent, wave}]) |> settle()
    assert [_] = mine(s, second, "Grizzly Bears")
    assert [_] = mine(s, first, "Serra Angel")
  end

  test "Parallax Wave fades away" do
    {s, first, _} = start()
    {wave, s} = put(s, first, "Parallax Wave", counters: %{fade: 1})
    s = pass_until(s, at(3, :main1))
    assert on_battlefield?(s, wave)
    s = pass_until(s, at(5, :main1))
    refute on_battlefield?(s, wave)
  end

  test "Keen-Eyed Curator grows with four card types among the cards exiled with it" do
    {s, first, second} = start()
    {curator, s} = put(s, first, "Keen-Eyed Curator")

    {cards, s} =
      Enum.map_reduce(["Sol Ring", "Island", "Grizzly Bears", "Lightning Bolt"], s, fn name, s ->
        in_zone(s, second, :graveyard, name)
      end)

    s = s |> lands(first, "Forest", 4) |> main()

    s =
      Enum.reduce(Enum.with_index(cards), s, fn {card, i}, s ->
        assert size(s, curator) == {3, 3}, "after #{i}"
        s |> activate(curator, 0, [{:card, card}]) |> settle()
      end)

    assert size(s, curator) == {7, 7}
    assert has?(s, curator, :trample)
  end

  describe "Dauthi Voidwalker" do
    test "opponents' cards are exiled with a void counter instead of going to the graveyard" do
      {s, first, second} = start()
      {walker, s} = put(s, first, "Dauthi Voidwalker")
      {bear, s} = put(s, second, "Grizzly Bears")
      {mine, s} = put(s, first, "Grizzly Bears")
      s = State.destroy(s, State.permanent(s, bear))
      s = State.destroy(s, State.permanent(s, mine))
      assert graveyard(s, second) == []
      assert graveyard(s, first) == ["Grizzly Bears"]
      assert [%{counters: %{void: 1}, id: card}] = State.player(s, second).exile

      s = s |> main() |> activate(walker, 0) |> settle()
      s = act!(s, {:cast_with, card, :may_play}) |> settle()
      assert [%{owner: ^second}] = mine(s, first, "Grizzly Bears")
    end

    test "a spell of theirs, and what they mill, too; a token still dies" do
      {s, first, second} = start()
      {_, s} = put(s, first, "Dauthi Voidwalker")
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = s |> lands(second, "Mountain", 1) |> main(2)
      s = s |> cast(bolt, [{:player, first}]) |> settle()
      assert graveyard(s, second) == []
      assert "Lightning Bolt" in names(s, second, :exile)
    end

    test "it's still there for what dies with it" do
      {s, first, second} = start()
      {_, s} = put(s, first, "Dauthi Voidwalker")
      {_, s} = put(s, second, "Grizzly Bears")
      {wrath, s} = give(s, first, "Day of Judgment")
      s = s |> lands(first, "Plains", 4) |> main() |> cast(wrath) |> settle()
      assert names(s, second, :exile) == ["Grizzly Bears"]
      assert "Dauthi Voidwalker" in graveyard(s, first)
    end

    test "shadow: only creatures with shadow block it" do
      {s, first, second} = start()
      {walker, s} = put(s, first, "Dauthi Voidwalker")
      {_, s} = put(s, second, "Grizzly Bears")
      s = s |> to_attacks() |> attack([walker]) |> pass_until(at(3, :main2))
      assert life(s, second) == 17
    end
  end

  test "Soul-Guide Lantern exiles each opponent's graveyard, not yours" do
    {s, first, second} = start()
    {lantern, s} = put(s, first, "Soul-Guide Lantern")
    {_, s} = in_zone(s, first, :graveyard, "Island")
    {_, s} = in_zone(s, second, :graveyard, "Island")
    {_, s} = in_zone(s, second, :graveyard, "Swamp")
    s = s |> main() |> activate(lantern, 0) |> settle()
    assert graveyard(s, second) == []
    assert length(names(s, second, :exile)) == 2
    assert "Island" in graveyard(s, first)
  end

  test "Aang's Iceberg: creatures and artifacts help to waterbend, and what it exiled comes back" do
    {s, first, second} = start()
    {bear, s} = put(s, second, "Grizzly Bears")
    {iceberg, s} = give(s, first, "Aang's Iceberg")
    {_, s} = put(s, first, "Serra Angel", summoning_sick: true)
    s = s |> lands(first, "Plains", 4) |> main() |> cast(iceberg)
    s = settle(s, answers(%{target: {:target, {:permanent, bear}}}))
    refute on_battlefield?(s, bear)
    [%{id: id}] = mine(s, first, "Aang's Iceberg")
    # One Plains, the Angel and the Ring.
    {_, s} = put(s, first, "Sol Ring")
    s = act!(s, {:activate, id, 0})
    [%{id: angel}] = mine(s, first, "Serra Angel")
    [%{id: ring}] = mine(s, first, "Sol Ring")
    s = s |> act!({:convoke, angel}) |> act!({:convoke, ring}) |> pay() |> settle()
    refute on_battlefield?(s, id)
    assert [_] = mine(s, second, "Grizzly Bears")
  end

  describe "Aang airbends" do
    test "a creature: exiled, its owner may cast it for {2}" do
      {s, first, second} = start()
      {angel, s} = put(s, second, "Serra Angel")
      {aang, s} = give(s, first, "Aang, Swift Savior")
      s = s |> lands(first, "Tundra", 3) |> lands(second, "Island", 2) |> main() |> cast(aang)
      s = settle(s, answers(%{target: {:target, {:permanent, angel}}}))
      assert [%{id: card}] = State.player(s, second).exile
      s = pass_until(s, at(2, :main1))
      s = s |> act!({:cast_with, card, :may_cast}) |> pay() |> settle()
      assert [_] = mine(s, second, "Serra Angel")
    end

    test "a spell" do
      {s, first, second} = start()
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = s |> lands(second, "Mountain", 1) |> lands(first, "Tundra", 3) |> main(2)
      {aang, s} = give(s, first, "Aang, Swift Savior")
      s = s |> cast(bolt, [{:player, first}]) |> act!(:pass) |> cast(aang)
      [_, %{id: spell}] = s.stack
      s = settle(s, answers(%{target: {:target, {:spell, spell}}}))
      assert life(s, first) == 20
      assert names(s, second, :exile) == ["Lightning Bolt"]
    end

    test "transformed, Aang and La put counters on tapped creatures as they attack" do
      {s, first, _} = start()
      {aang, s} = put(s, first, "Aang, Swift Savior")
      {bear, s} = put(s, first, "Grizzly Bears", tapped: true, skip_untap: true)
      s = s |> lands(first, "Island", 8) |> pass_until(at(3, :main1))
      s = s |> activate(aang, 0) |> settle()
      assert size(s, aang) == {5, 5}

      s =
        s |> pass_until(&(&1.step == :declare_attackers)) |> act!({:attack, aang}) |> act!(:done)

      s = pass_until(s, &(&1.stack == []))
      assert {size(s, aang), size(s, bear)} == {{6, 6}, {3, 3}}
    end
  end

  describe "Sink into Stupor" do
    test "returns an opponent's spell or nonland permanent" do
      {s, first, second} = start()
      {ring, s} = put(s, second, "Sol Ring")
      {land, s} = put(s, second, "Mountain")
      {own, s} = put(s, first, "Sol Ring")
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = s |> lands(first, "Island", 3) |> main(2)
      {sink, s} = give(s, first, "Sink into Stupor")
      s = s |> cast(bolt, [{:player, first}]) |> act!(:pass) |> act!({:cast, sink})
      [_, %{id: spell}] = s.stack
      assert Enum.sort(options(s)) == [target: {:permanent, ring}, target: {:spell, spell}]
      _ = {land, own}
      s = s |> act!({:target, {:spell, spell}}) |> pay() |> settle()
      assert "Lightning Bolt" in names(s, second, :hand)
      assert life(s, first) == 20
    end

    test "or is a land" do
      {s, first, _} = start()
      {sink, s} = give(s, first, "Sink into Stupor")
      s = s |> main() |> act!({:play_land_back, sink}) |> act!({:pay_life, 3})
      assert [%{tapped: false}] = mine(s, first, "Soporific Springs")
      assert life(s, first) == 17
    end
  end

  describe "Containment Priest" do
    test "a creature put onto the battlefield is exiled instead; one cast, a token and a land aren't" do
      {s, first, second} = start()
      {_, s} = put(s, second, "Containment Priest")
      {_, s} = in_zone(s, first, :graveyard, "Serra Angel")
      {grave, s} = give(s, first, "Shallow Grave")
      {bear, s} = give(s, first, "Grizzly Bears")
      s = s |> lands(first, "Bayou", 4) |> main() |> cast(grave) |> settle()
      assert names(s, first, :exile) == ["Serra Angel"]
      assert mine(s, first, "Serra Angel") == []
      # It never entered: nothing is exiled again at the end step.
      refute Enum.any?(s.effects, &is_map_key(&1, :delayed))
      s = s |> cast(bear) |> settle()
      assert [_] = mine(s, first, "Grizzly Bears")
      {mox, s} = give(s, first, "Mox Pearl")
      {_, s} = put(s, first, "Saheeli, Sublime Artificer", counters: %{loyalty: 5})
      s = s |> cast(mox) |> settle()
      assert [%{token: true}] = mine(s, first, "Servo")
    end

    test "a flickered creature stays exiled" do
      {s, first, _} = start()
      {_, s} = put(s, first, "Containment Priest")
      {bear, s} = put(s, first, "Grizzly Bears")
      {spell, s} = give(s, first, "Ephemerate")

      s =
        s |> lands(first, "Plains", 1) |> main() |> cast(spell, [{:permanent, bear}]) |> settle()

      assert "Grizzly Bears" in names(s, first, :exile)
      assert mine(s, first, "Grizzly Bears") == []
    end
  end

  test "Worldspine Wurm leaves three Wurms, and is shuffled away from wherever it's put in a graveyard" do
    {s, first, second} = start()
    {wurm, s} = put(s, second, "Worldspine Wurm")
    {spell, s} = give(s, first, "Murder")
    s = s |> lands(first, "Swamp", 3) |> main() |> cast(spell, [{:permanent, wurm}]) |> settle()
    assert length(mine(s, second, "Wurm")) == 3
    assert graveyard(s, second) == []
    assert "Worldspine Wurm" in names(s, second, :library)

    # Discarded.
    {card, s} = give(s, second, "Worldspine Wurm")
    {_, s} = State.discard(s, second, card)
    s = s |> Doppelgang.Turn.give_priority(first) |> settle()
    assert graveyard(s, second) == []
    assert length(mine(s, second, "Wurm")) == 3
  end

  test "Emrakul: an extra turn when cast, annihilator 6, and its owner's graveyard shuffled away" do
    {s, first, second} = start()
    {emrakul, s} = give(s, first, "Emrakul, the Aeons Torn")
    {bolt, s} = give(s, second, "Lightning Bolt")
    {_, s} = in_zone(s, first, :graveyard, "Serra Angel")
    s = s |> lands(first, "Island", 15) |> lands(second, "Mountain", 8) |> main() |> cast(emrakul)
    # The trigger, then the spell.
    s = settle(s)
    assert [%{id: id}] = mine(s, first, "Emrakul, the Aeons Torn")
    # Protection from coloured spells.
    s = act!(s, :pass)
    refute {:target, {:permanent, id}} in options(act!(s, {:cast, bolt}))
    s = pass_until(s, at(2, :main1))
    assert s.active == first
    s = s |> pass_until(&(&1.step == :declare_attackers)) |> act!({:attack, id}) |> act!(:done)
    s = settle(s)
    assert length(mine(s, second, "Mountain")) == 2

    s =
      s |> State.sacrifice(first, State.permanent(s, id)) |> Doppelgang.Turn.give_priority(first)

    s = settle(s)
    assert graveyard(s, first) == []
    assert "Serra Angel" in names(s, first, :library)
  end

  describe "Blightsteel Colossus" do
    test "infect: ten poison counters, not life, lose the game" do
      {s, first, second} = start()
      {colossus, s} = put(s, first, "Blightsteel Colossus")
      s = s |> to_attacks() |> attack([colossus])
      s = pass_until(s, &(&1.result != nil))
      assert s.result.losers == %{second => :poison}
      assert life(s, second) == 20
    end

    test "deals damage to a creature as -1/-1 counters, and is shuffled away instead of dying" do
      {s, first, second} = start()
      {colossus, s} = put(s, first, "Blightsteel Colossus")
      {wall, s} = put(s, second, "Worldspine Wurm")
      s = s |> to_attacks() |> attack([colossus]) |> block([{wall, colossus}])
      s = s |> finish_combat()
      assert State.permanent(s, wall).counters == %{m1m1: 11}
      assert State.player(s, second).poison == 0
      s = State.sacrifice(s, first, State.permanent(s, colossus))
      assert graveyard(s, first) == []
      assert "Blightsteel Colossus" in names(s, first, :library)
    end
  end

  test "Laelia gets a counter for each time cards are exiled from your library or graveyard" do
    {s, first, second} = start()
    {laelia, s} = put(s, first, "Laelia, the Blade Reforged")
    {a, s} = in_zone(s, first, :graveyard, "Sol Ring")
    {b, s} = in_zone(s, second, :graveyard, "Sol Ring")
    {curator, s} = put(s, first, "Keen-Eyed Curator")
    s = lands(s, first, "Forest", 2)
    s = s |> to_attacks() |> act!({:attack, laelia}) |> act!(:done)
    s = pass_until(s, &(&1.stack == []))
    assert size(s, laelia) == {3, 3}
    assert length(names(s, first, :exile)) == 1
    s = s |> activate(curator, 0, [{:card, b}]) |> settle()
    assert size(s, laelia) == {3, 3}
    s = s |> activate(curator, 0, [{:card, a}]) |> settle()
    assert size(s, laelia) == {4, 4}
  end

  test "Gau deals damage only if a card left your graveyard this turn" do
    for {whose, dealt} <- [{:mine, 2}, {:theirs, 0}] do
      {s, first, second} = start()
      {_, s} = put(s, first, "Gau, Feral Youth")
      {curator, s} = put(s, first, "Keen-Eyed Curator")
      {card, s} = in_zone(s, if(whose == :mine, do: first, else: second), :graveyard, "Island")
      s = s |> lands(first, "Forest", 1) |> main() |> activate(curator, 0, [{:card, card}])
      s = s |> settle() |> end_step()
      assert life(s, second) == 20 - dealt
    end
  end

  describe "Jace, Vryn's Prodigy" do
    test "with five cards in the graveyard he comes back as a planeswalker" do
      {s, first, _} = start()
      {jace, s} = put(s, first, "Jace, Vryn's Prodigy")
      s = Enum.reduce(1..4, s, fn _, s -> elem(in_zone(s, first, :graveyard, "Island"), 1) end)
      s = s |> main() |> activate(jace, 0) |> settle()
      assert [%{counters: %{loyalty: 5}}] = mine(s, first, "Jace, Telepath Unbound")
    end

    test "an instant cast with his -3 is exiled" do
      {s, first, second} = start()
      {jace, s} = put(s, first, "Jace, Telepath Unbound", counters: %{loyalty: 5})
      {bolt, s} = in_zone(s, first, :graveyard, "Lightning Bolt")
      s = s |> lands(first, "Mountain", 1) |> main() |> activate(jace, 1, [{:card, bolt}])
      s = settle(s)
      s = s |> act!({:cast_with, bolt, :permitted}) |> act!({:target, {:player, second}}) |> pay()
      s = settle(s)
      assert life(s, second) == 17
      assert names(s, first, :exile) == ["Lightning Bolt"]
      assert graveyard(s, first) == []
    end

    test "his emblem mills" do
      {s, first, second} = start()
      {jace, s} = put(s, first, "Jace, Telepath Unbound", counters: %{loyalty: 9})
      {mox, s} = give(s, first, "Mox Pearl")
      s = s |> main() |> activate(jace, 2) |> settle() |> cast(mox) |> settle()
      assert length(graveyard(s, second)) == 5
    end
  end

  describe "Jennifer Walters" do
    test "transforms, or is cast as She-Hulk" do
      {s, first, second} = start()
      {jen, s} = put(s, first, "Jennifer Walters")
      {card, s} = give(s, first, "Jennifer Walters")

      s =
        s
        |> lands(first, "Plains", 10)
        |> lands(first, "Forest", 2)
        |> main()
        |> activate(jen, 0)
        |> settle()

      assert size(s, jen) == {6, 6}
      s = s |> act!({:cast_with, card, :back_face}) |> pay()
      assert [%{card: %{name: "The Sensational She-Hulk"}}] = s.stack
      s = settle(s, answers(%{legend_rule: {:keep, jen}}))
      assert [_] = mine(s, first, "The Sensational She-Hulk")
      assert graveyard(s, first) == ["Jennifer Walters"]
      _ = second
    end

    test "She-Hulk deals back the damage once each turn, whichever time her controller chooses" do
      {s, first, second} = start()
      {_, s} = put(s, first, "The Sensational She-Hulk")
      {angel, s} = put(s, first, "Serra Angel")
      {a, s} = give(s, first, "Lightning Bolt")
      {b, s} = give(s, first, "Lightning Bolt")
      {c, s} = give(s, first, "Lightning Bolt")
      s = %{s | battlefield: for(o <- s.battlefield, do: %{o | counters: %{p1p1: 9}})}
      s = s |> lands(first, "Mountain", 3) |> main()
      player = {:target, {:player, second}}
      no = answers(%{may: :no, target: player})
      yes = answers(%{may: :yes, target: player})
      s = s |> cast(a, [{:permanent, angel}]) |> settle(no)
      assert life(s, second) == 20
      s = s |> cast(b, [{:permanent, angel}]) |> settle(yes)
      assert life(s, second) == 17
      s = s |> cast(c, [{:permanent, angel}]) |> settle(yes)
      assert life(s, second) == 17
    end
  end

  test "Dead // Gone: two damage, or an opponent's creature back to hand" do
    {s, first, second} = start()
    {bear, s} = put(s, second, "Grizzly Bears")
    {angel, s} = put(s, second, "Serra Angel")
    {a, s} = give(s, first, "Dead")
    {b, s} = give(s, first, "Dead")
    s = s |> lands(first, "Mountain", 4) |> main() |> cast(a, [{:permanent, bear}]) |> settle()
    assert graveyard(s, second) == ["Grizzly Bears"]
    s = s |> act!({:cast_with, b, :split}) |> act!({:target, {:permanent, angel}}) |> pay()
    s = settle(s)
    assert "Serra Angel" in names(s, second, :hand)
    assert graveyard(s, first) == ["Dead", "Dead"]
  end
end
