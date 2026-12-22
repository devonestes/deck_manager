defmodule Doppelgang.VintageW3ReanimationTest do
  # Vintage Cube: permanents put onto the battlefield from a hand or graveyard, for good or for a
  # while.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, VintageW3Case}

  alias Doppelgang.State

  # Takes the options that do something: yes, the first card.
  defp yes(d) do
    cond do
      :yes in d.options -> :yes
      put = Enum.find(d.options, &match?({:put, _}, &1)) -> put
      true -> hd(d.options)
    end
  end

  describe "a creature from the hand, with haste, sacrificed at the end step" do
    test "Sneak Attack" do
      {s, first, _} = start()
      {sneak, s} = put(s, first, "Sneak Attack")
      {angel, s} = give(s, first, "Serra Angel")
      s = s |> lands(first, "Mountain", 1) |> main() |> activate(sneak, 0) |> settle(&yes/1)
      assert [%{id: id}] = mine(s, first, "Serra Angel")
      assert has?(s, id, :haste)
      refute angel in Enum.map(State.hand(s, first), & &1.id)
      s = end_step(s)
      assert graveyard(s, first) == ["Serra Angel"]
    end

    test "declined, Sneak Attack does nothing to what's already there" do
      {s, first, _} = start()
      {sneak, s} = put(s, first, "Sneak Attack")
      {a, s} = give(s, first, "Serra Angel")
      {_, s} = give(s, first, "Grizzly Bears")
      s = s |> lands(first, "Mountain", 2) |> main() |> activate(sneak, 0)
      put_angel = fn d -> if d.kind == :put_from_hand, do: {:put, a}, else: yes(d) end
      s = settle(s, put_angel)
      s = s |> activate(sneak, 0) |> settle(answers(%{may: :no}))
      assert [%{id: angel}] = mine(s, first, "Serra Angel")
      assert length(Enum.filter(s.effects, &is_map_key(&1, :delayed))) == 1
      assert has?(s, angel, :haste)
    end

    test "Through the Breach" do
      {s, first, _} = start()
      {breach, s} = give(s, first, "Through the Breach")
      {_, s} = give(s, first, "Serra Angel")
      s = s |> lands(first, "Mountain", 5) |> main() |> cast(breach) |> settle(&yes/1)
      assert [%{id: id}] = mine(s, first, "Serra Angel")
      assert has?(s, id, :haste)
      assert mine(end_step(s), first, "Serra Angel") == []
    end
  end

  test "Through the Breach spliced onto an Arcane spell adds its text and stays in the hand (702.47)" do
    {s, first, _} = start()
    {one, s} = give(s, first, "Through the Breach")
    {two, s} = give(s, first, "Through the Breach")
    {_, s} = give(s, first, "Serra Angel")
    {_, s} = give(s, first, "Grizzly Bears")
    s = s |> lands(first, "Mountain", 9) |> main() |> act!({:cast, one})
    assert decision(s).kind == :splice
    s = s |> act!({:splice, two}) |> pay() |> settle(&yes/1)
    assert length(mine(s, first, "Serra Angel") ++ mine(s, first, "Grizzly Bears")) == 2
    assert two in Enum.map(State.hand(s, first), & &1.id)
    # The card in the graveyard is itself again.
    assert [card] = State.player(s, first).graveyard
    assert card.card.spell == Doppelgang.Card.get("Through the Breach").spell
    s = end_step(s)
    assert mine(s, first, "Serra Angel") ++ mine(s, first, "Grizzly Bears") == []
  end

  describe "Flash" do
    test "the creature stays if its cost less {2} is paid" do
      for {islands, plains, stays} <- [{2, 3, 1}, {2, 0, 0}] do
        {s, first, _} = start()
        {flash, s} = give(s, first, "Flash")
        {_, s} = give(s, first, "Serra Angel")
        s = lands(s, first, "Plains", plains)
        s = s |> lands(first, "Island", islands) |> main() |> act!({:cast, flash})
        # Its own cost with the Islands.
        s =
          Enum.reduce(mine(s, first, "Island"), s, fn o, s -> act!(s, {:activate, o.id, 0}) end)

        s = act!(s, {:pay, :U})
        s = if s.pending, do: act!(s, {:pay, :U}), else: s
        s = settle(s, &yes/1)
        assert length(mine(s, first, "Serra Angel")) == stays
        assert length(graveyard(s, first)) == 2 - stays
        # Serra Angel costs {3}{W}{W}, so {1}{W}{W}.
        assert Enum.count(mine(s, first, "Plains"), & &1.tapped) == plains
      end
    end
  end

  test "Stoneforge Mystic finds an Equipment, and puts one onto the battlefield" do
    {s, first, _} =
      start([["Umezawa's Jitte" | List.duplicate("Plains", 59)], List.duplicate("Plains", 60)])

    {_, s} = in_zone(s, first, :library, "Umezawa's Jitte")
    {mystic, s} = give(s, first, "Stoneforge Mystic")
    {other, s} = put(s, first, "Stoneforge Mystic")
    s = s |> lands(first, "Plains", 4) |> main() |> cast(mystic)

    find = fn d ->
      cond do
        d.kind == :may -> :yes
        d.kind == :search -> hd(d.options)
        true -> yes(d)
      end
    end

    s = settle(s, find)
    assert "Umezawa's Jitte" in names(s, first, :hand)
    s = s |> activate(other, 0) |> settle(&yes/1)
    assert [_] = mine(s, first, "Umezawa's Jitte")
  end

  describe "the top creature card of your graveyard, exiled at the next end step" do
    test "Shallow Grave takes the top creature card, not one beneath it" do
      {s, first, _} = start()
      {_, s} = in_zone(s, first, :graveyard, "Serra Angel")
      {_, s} = in_zone(s, first, :graveyard, "Grizzly Bears")
      {_, s} = in_zone(s, first, :graveyard, "Sol Ring")
      {grave, s} = give(s, first, "Shallow Grave")
      s = s |> lands(first, "Swamp", 2) |> main() |> cast(grave) |> settle()
      assert [%{id: bear}] = mine(s, first, "Grizzly Bears")
      assert has?(s, bear, :haste)
      s = end_step(s)
      assert names(s, first, :exile) == ["Grizzly Bears"]
      assert "Serra Angel" in graveyard(s, first)
    end

    test "with none there, nothing happens to a creature that came back earlier" do
      {s, first, _} = start()
      {_, s} = in_zone(s, first, :graveyard, "Grizzly Bears")
      {a, s} = give(s, first, "Shallow Grave")
      {b, s} = give(s, first, "Corpse Dance")
      s = s |> lands(first, "Swamp", 7) |> main() |> cast(a) |> settle()
      s = s |> act!({:cast, b}) |> act!(:buyback) |> pay() |> settle()
      assert "Corpse Dance" in names(s, first, :hand)
      assert length(Enum.filter(s.effects, &is_map_key(&1, :delayed))) == 1
    end
  end

  describe "Life // Death" do
    test "Life makes your lands 1/1 creatures that are still lands, this turn" do
      {s, first, second} = start()
      s = s |> lands(first, "Forest", 2) |> lands(second, "Forest", 1)
      {life, s} = give(s, first, "Life")
      s = s |> main() |> cast(life) |> settle()

      for o <- mine(s, first, "Forest") do
        assert types(s, o.id) == [:creature, :land]
        assert size(s, o.id) == {1, 1}
      end

      assert [%{id: theirs}] = mine(s, second, "Forest")
      assert types(s, theirs) == [:land]
      s = pass_until(s, at(2, :main1))
      assert Enum.all?(mine(s, first, "Forest"), &(types(s, &1.id) == [:land]))
    end

    test "Death returns a creature and costs its mana value in life" do
      {s, first, _} = start()
      {angel, s} = in_zone(s, first, :graveyard, "Serra Angel")
      {card, s} = give(s, first, "Life")
      s = s |> lands(first, "Swamp", 2) |> main() |> act!({:cast_with, card, :split})
      s = s |> act!({:target, {:card, angel}}) |> pay()
      # 709.3b: only the half cast is on the stack.
      assert [%{card: half}] = s.stack
      assert {Doppelgang.Card.mana_value(half), Doppelgang.Card.colours(half)} == {2, [:B]}
      s = settle(s)
      assert [_] = mine(s, first, "Serra Angel")
      assert life(s, first) == 15
      assert graveyard(s, first) == ["Life"]
    end

    test "it has both halves' mana value and colours anywhere else (709.4)" do
      card = Doppelgang.Card.get("Life")
      assert Doppelgang.Card.mana_value(card) == 3
      assert Enum.sort(Doppelgang.Card.colours(card)) == [:B, :G]
      half = Doppelgang.Card.half(card)
      assert {Doppelgang.Card.mana_value(half), Doppelgang.Card.colours(half)} == {1, [:G]}
    end
  end

  describe "Goblin Welder" do
    test "trades an artifact for one in the same player's graveyard" do
      {s, first, second} = start()
      {welder, s} = put(s, first, "Goblin Welder")
      {mox, s} = put(s, second, "Mox Pearl")
      {ring, s} = put(s, first, "Sol Ring")
      {colossus, s} = in_zone(s, second, :graveyard, "Wurmcoil Engine")
      s = s |> main() |> act!({:activate, welder, 0})
      # The first player's graveyard has no artifact card.
      refute {:target, {:permanent, ring}} in options(s)

      s =
        s |> act!({:target, {:permanent, mox}}) |> act!({:target, {:card, colossus}}) |> settle()

      assert [%{controller: ^second}] = mine(s, second, "Wurmcoil Engine")
      assert graveyard(s, second) == ["Mox Pearl"]
    end

    test "does nothing if one of them is gone" do
      {s, first, _} = start()
      {welder, s} = put(s, first, "Goblin Welder")
      {orb, s} = put(s, first, "Zuran Orb")
      {_, s} = put(s, first, "Island")
      {_, s} = in_zone(s, first, :graveyard, "Sol Ring")
      {lantern, s} = put(s, first, "Soul-Guide Lantern")
      {card, s} = in_zone(s, first, :graveyard, "Wurmcoil Engine")
      s = s |> main() |> activate(welder, 0, [{:permanent, lantern}, {:card, card}])
      _ = orb
      s = s |> activate(lantern, 0) |> settle()
      assert mine(s, first, "Wurmcoil Engine") == []
    end
  end

  describe "Metamorphosis Fanatic" do
    test "returns a creature with a lifelink counter" do
      {s, first, _} = start()
      {bear, s} = in_zone(s, first, :graveyard, "Grizzly Bears")
      {fanatic, s} = give(s, first, "Metamorphosis Fanatic")
      s = s |> lands(first, "Swamp", 6) |> main() |> cast(fanatic)
      s = settle(s, answers(%{target: {:target, {:card, bear}}}))
      assert [%{id: id, counters: %{lifelink: 1}}] = mine(s, first, "Grizzly Bears")
      assert has?(s, id, :lifelink)
    end

    test "may be cast for its miracle cost as the turn's first card drawn (702.94)" do
      {s, first, second} = start()
      {_, s} = in_zone(s, second, :library, "Metamorphosis Fanatic")
      s = lands(s, second, "Swamp", 2)
      s = pass_until(s, &(&1.turn == 2 and (&1.pending != nil or &1.step == :main1)))
      assert s.step == :draw
      # Its owner may keep to themselves that they drew it.
      assert Enum.all?(s.events, &("Metamorphosis Fanatic" not in Tuple.to_list(&1)))
      assert act!(s, :decline).stack == []
      s = act!(s, :reveal)
      s = s |> act!(:pass) |> act!(:pass)
      s = s |> act!(:yes) |> pay() |> settle()
      assert [_] = mine(s, second, "Metamorphosis Fanatic")
      _ = first
    end

    test "not as the second card drawn" do
      {s, _, second} = start()
      {_, s} = in_zone(s, second, :library, "Metamorphosis Fanatic")
      {_, s} = in_zone(s, second, :library, "Island")
      s = lands(s, second, "Swamp", 2)
      s = pass_until(s, &(&1.turn == 2 and &1.step == :upkeep and &1.priority != nil))
      s = s |> State.draw(second) |> pass_until(&(&1.step == :main1 or &1.stack != []))
      assert s.step == :main1
      assert "Metamorphosis Fanatic" in names(s, second, :hand)
    end
  end

  test "Recurring Nightmare: a creature and itself for one in your graveyard" do
    {s, first, _} = start()
    {nightmare, s} = put(s, first, "Recurring Nightmare")
    {bear, s} = put(s, first, "Grizzly Bears")
    {angel, s} = in_zone(s, first, :graveyard, "Serra Angel")
    s = s |> main() |> act!({:activate, nightmare, 0}) |> act!({:target, {:card, angel}})
    s = s |> act!({:sacrifice, bear}) |> settle()
    assert [_] = mine(s, first, "Serra Angel")
    assert graveyard(s, first) == ["Grizzly Bears"]
    assert "Recurring Nightmare" in names(s, first, :hand)
  end

  test "Emperor of Bones raises what it exiled, with a finality counter: it's exiled, not buried" do
    {s, first, second} = start()
    {emperor, s} = put(s, first, "Emperor of Bones")
    {angel, s} = in_zone(s, second, :graveyard, "Serra Angel")
    s = lands(s, first, "Swamp", 2)
    s = pass_until(s, &(&1.step == :beginning_of_combat and &1.pending != nil))
    s = s |> act!({:target, {:card, angel}}) |> settle()
    assert names(s, second, :exile) == ["Serra Angel"]
    s = s |> activate(emperor, 0) |> settle()
    assert size(s, emperor) == {4, 4}
    assert [%{id: id, counters: %{finality: 1}}] = mine(s, first, "Serra Angel")
    assert has?(s, id, :haste)
    s = end_step(s)
    assert mine(s, first, "Serra Angel") == []
    assert names(s, second, :exile) == ["Serra Angel"]
    assert graveyard(s, second) == []
  end

  test "Talon Gates of Madara comes from the hand for {4}, and phases a creature out" do
    {s, first, second} = start()
    {bear, s} = put(s, second, "Grizzly Bears")
    {gates, s} = give(s, first, "Talon Gates of Madara")
    s = s |> lands(first, "Island", 4) |> main() |> act!({:activate_in_hand, gates, 0}) |> pay()
    s = settle(s, answers(%{target: {:target, {:permanent, bear}}}))
    assert [_] = mine(s, first, "Talon Gates of Madara")
    refute on_battlefield?(s, bear)
    assert State.player(s, first).lands_played == 0
    s = pass_until(s, at(2, :main1))
    assert on_battlefield?(s, bear)
  end

  test "Sword of the Meek returns attached to a 1/1, not for another creature" do
    {s, first, _} = start()
    {_, s} = in_zone(s, first, :graveyard, "Sword of the Meek")
    {bear, s} = give(s, first, "Grizzly Bears")
    {nun, s} = give(s, first, "Mother of Runes")
    s = s |> lands(first, "Savannah", 3) |> main() |> cast(bear) |> settle(&yes/1)
    assert graveyard(s, first) == ["Sword of the Meek"]
    s = s |> cast(nun) |> settle(&yes/1)
    [%{id: id}] = mine(s, first, "Mother of Runes")
    assert [%{attached_to: ^id}] = mine(s, first, "Sword of the Meek")
    assert size(s, id) == {2, 3}
  end

  test "Wishclaw Talisman finds a card, then it's an opponent's; only on your turn" do
    {s, first, second} = start()
    {wish, s} = put(s, first, "Wishclaw Talisman", counters: %{wish: 3})
    {_, s} = in_zone(s, first, :library, "Black Lotus")
    s = s |> lands(first, "Swamp", 1) |> main() |> activate(wish, 0)

    lotus = fn d ->
      with :search <- d.kind,
           %{id: id} <- Enum.find(d.context.found, &(&1.card.name == "Black Lotus")),
           do: {:search, id},
           else: (_ -> hd(d.options))
    end

    s = settle(s, lotus)
    assert "Black Lotus" in names(s, first, :hand)
    assert [%{id: ^wish, counters: %{wish: 2}}] = mine(s, second, "Wishclaw Talisman")
    s = lands(s, second, "Swamp", 1)
    refute {:activate, wish, 0} in options(act!(s, :pass))
  end

  test "Night Nurse returns only a permanent card put into your graveyard this turn" do
    {s, first, _} = start()
    {_, s} = in_zone(s, first, :graveyard, "Serra Angel")
    {jitte, s} = put(s, first, "Zuran Orb")
    {land, s} = put(s, first, "Island")
    _ = jitte
    {nurse, s} = give(s, first, "Night Nurse, Healer of Heroes")
    s = s |> lands(first, "Plains", 2) |> main() |> activate(jitte, 0)
    s = if s.pending, do: act!(s, {:sacrifice, land}), else: s
    s = settle(s)
    s = s |> cast(nurse) |> act!(:pass) |> act!(:pass)
    assert [{:target, {:card, _}}] = options(s)
    s = settle(s)
    assert "Island" in names(s, first, :hand)
    assert graveyard(s, first) == ["Serra Angel"]
  end

  describe "Animate Dead" do
    defp animated(name) do
      {s, first, second} = start()
      {angel, s} = in_zone(s, second, :graveyard, "Serra Angel")
      {aura, s} = give(s, first, name)
      s = s |> lands(first, "Swamp", 4) |> main()
      s = act!(s, {:cast, aura})
      s = if decision(s).kind == :target, do: act!(s, {:target, {:card, angel}}), else: s
      s = s |> pay() |> settle(answers(%{target: {:target, {:card, angel}}}))
      {s, first, second}
    end

    test "puts the creature it enchanted in the graveyard onto the battlefield, -1/-0" do
      {s, first, second} = animated("Animate Dead")
      assert [%{id: angel, owner: ^second}] = mine(s, first, "Serra Angel")
      assert [%{attached_to: ^angel}] = mine(s, first, "Animate Dead")
      assert size(s, angel) == {3, 4}
    end

    test "when it leaves, the creature's controller sacrifices it" do
      {s, first, second} = animated("Animate Dead")
      [%{id: aura}] = mine(s, first, "Animate Dead")
      {spell, s} = give(s, first, "Disenchant")
      s = s |> lands(first, "Plains", 2) |> cast(spell, [{:permanent, aura}]) |> settle()
      assert mine(s, first, "Serra Angel") == []
      assert graveyard(s, second) == ["Serra Angel"]
      assert "Animate Dead" in graveyard(s, first)
    end

    test "it falls off a creature with protection from black, which is sacrificed" do
      {s, first, _} = start()
      card = %{Doppelgang.Card.get("Grizzly Bears") | keywords: [protection: {:colour, :B}]}
      {knight, s} = in_zone(s, first, :graveyard, "Grizzly Bears", card: card)
      {aura, s} = give(s, first, "Animate Dead")
      s = s |> lands(first, "Swamp", 2) |> main() |> cast(aura, [{:card, knight}]) |> settle()
      assert mine(s, first, "Grizzly Bears") == []
      assert Enum.sort(graveyard(s, first)) == ["Animate Dead", "Grizzly Bears"]
    end

    test "with its card gone from the graveyard it goes there itself" do
      {s, first, second} = start()
      {angel, s} = in_zone(s, second, :graveyard, "Serra Angel")
      {lantern, s} = put(s, first, "Soul-Guide Lantern")
      {aura, s} = give(s, first, "Animate Dead")
      s = s |> lands(first, "Swamp", 2) |> main() |> cast(aura, [{:card, angel}])
      s = s |> act!(:pass) |> act!(:pass)
      # On the battlefield, on the card, its ability on the stack.
      assert [%{attached_to: {:card, ^angel}}] = mine(s, first, "Animate Dead")
      s = s |> activate(lantern, 0) |> settle()
      assert "Animate Dead" in graveyard(s, first)
      assert mine(s, first, "Serra Angel") == []
    end

    test "Necromancy becomes an Aura as it enters, and stays when cast as a sorcery" do
      {s, first, _} = animated("Necromancy")
      assert [%{id: angel}] = mine(s, first, "Serra Angel")
      assert [%{id: aura, attached_to: ^angel}] = mine(s, first, "Necromancy")
      assert :aura in subtypes(s, aura)
      s = pass_until(s, at(2, :main1))
      assert [_] = mine(s, first, "Serra Angel")
    end

    test "Necromancy cast when a sorcery couldn't be is sacrificed at cleanup" do
      {s, first, _} = start()
      {angel, s} = in_zone(s, first, :graveyard, "Serra Angel")
      {spell, s} = give(s, first, "Necromancy")
      s = s |> lands(first, "Swamp", 3)
      s = pass_until(s, &(&1.step == :end and &1.priority == first))
      s = s |> cast(spell) |> settle(answers(%{target: {:target, {:card, angel}}}))
      assert [_] = mine(s, first, "Serra Angel")
      s = pass_until(s, at(2, :main1))
      assert mine(s, first, "Necromancy") == []
      assert Enum.sort(graveyard(s, first)) == ["Necromancy", "Serra Angel"]
    end
  end
end
