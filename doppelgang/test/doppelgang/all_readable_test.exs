defmodule Doppelgang.AllReadableTest do
  # Faults found by random games with the cards of `priv/cards/all_*.txt`, and lines that were read wrongly:
  # one test for each cause.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Card, Oracle, State}

  describe "read as printed, or not at all" do
    test "each player choosing one of their own: each picks among their own" do
      assert {:ok, %{spell: %{targets: [], effects: effects}}, _} =
               Oracle.parse(
                 "Test {U}\nInstant\nEach player returns a creature they control to its owner's hand."
               )

      own = {:creature, [controller: :you]}

      assert effects == [
               {:pick_some, {1, 1}, own, :you},
               {:pick_some, {1, 1}, own, :each_opponent},
               {:each, {:permanent, [ids: :picked]}, [return_to_hand: :each]}
             ]

      lands = {:card_in_your_graveyard, [:land], []}

      assert {:ok, %{spell: %{targets: [], effects: effects}}, _} =
               Oracle.parse(
                 "Test {U}\nSorcery\nEach player returns two land cards from their graveyard to the battlefield."
               )

      assert [{:pick_some, {2, 2}, ^lands, :you}, {:pick_some, {2, 2}, ^lands, :each_opponent}, _] =
               effects
    end

    test "a spell is not the permanent it speaks of" do
      text =
        "Test {B}\nSorcery\nPut a creature card from a graveyard onto the battlefield under your control. It gains haste until end of turn."

      assert {:error, "Test", _} = Oracle.parse(text)
    end

    test "mana for each of something isn't one mana" do
      text =
        "Test {G}\nEnchantment — Aura\nEnchant land\nWhenever enchanted land is tapped for mana, its controller adds an additional {G} for each Elf on the battlefield."

      assert {:error, "Test", _} = Oracle.parse(text)
    end

    test "a player who milled gains no abilities" do
      text =
        "Test {G}\nSorcery\nTarget player mills four cards. It gains flying until end of turn."

      assert {:error, "Test", _} = Oracle.parse(text)
    end

    test "the X of what a spell's controller must pay, and of a place in a library" do
      assert [{:counter_unless_pays, {:for_each, [1], {:amount, {:devotion, :U}}}, 0}] =
               Card.get("Thassa's Rebuff").spell.effects

      assert [{:counter_unless_pays, {:for_each, [1], {:amount, {:mana_value, 0}}}, 0}] =
               Card.get("Rethink").spell.effects

      assert [%{effects: [{:put_on_library, 0, {:from_top, {:amount, {:plus, 1, {:count, _}}}}}]}] =
               Card.get("Quarry Colossus").triggers
    end

    test "a Junk token is the predefined one (111.10)" do
      assert "Junk" in Card.tokens()
      assert [%{sorcery: true}] = Card.token("Junk").abilities
    end
  end

  describe "evasion" do
    for {name, can, cannot} <- [
          {"Farbog Revenant", "Raging Goblin", "Savannah Lions"},
          {"Bladetusk Boar", "Raging Goblin", "Savannah Lions"},
          {"Wei Elite Companions", "Shu Cavalry", "Savannah Lions"}
        ] do
      test "#{name}: blocked by #{can}, not by #{cannot}" do
        {s, me, you} = start()
        {attacker, s} = put(s, me, unquote(name))
        {can, s} = put(s, you, unquote(can))
        {cannot, s} = put(s, you, unquote(cannot))
        s = s |> to_attacks() |> attack([attacker])
        assert {:block, can, attacker} in options(s)
        refute {:block, cannot, attacker} in options(s)
      end
    end
  end

  describe "what is meant" do
    test "Time to Feed: the creature you control fights the one chosen first" do
      {s, me, you} = table()
      {theirs, s} = put(s, you, "Savannah Lions")
      {mine, s} = put(s, me, "Serra Angel")
      s = rich(s, me)
      {id, s} = give(s, me, "Time to Feed")
      s = s |> cast(id, [{:permanent, theirs}, {:permanent, mine}]) |> finish()

      refute on_battlefield?(s, theirs)
      assert on_battlefield?(s, mine)
      assert State.permanent(s, mine).damage > 0
      assert life(s, me) == 23
    end

    test "Ordeal of Purphoros: the counters of the enchanted creature, not its own" do
      {s, me, you} = start()
      {bear, s} = put(s, me, "Savannah Lions", counters: %{p1p1: 2})
      {_, s} = put(s, me, "Ordeal of Purphoros", attached_to: bear)
      s = to_attacks(s)
      s = s |> act!({:attack, bear}) |> act!(:done)

      s =
        finish(s, fn d ->
          Enum.find(d.options, &(&1 == {:target, {:player, you}})) || hd(d.options)
        end)

      assert counters(s, bear, :p1p1) == 3
      assert mine(s, me, "Ordeal of Purphoros") == []
      assert life(s, you) == 17
    end

    test "Mind Sludge: a card for each Swamp" do
      {s, me, you} = table()
      s = lands(s, me, "Swamp", 5)
      before = length(hand(s, you))
      {id, s} = give(s, me, "Mind Sludge")
      s = s |> cast(id, [{:player, you}]) |> finish()
      assert length(hand(s, you)) == max(before - 5, 0)
    end

    test "Wyleth: a card for each Aura and Equipment attached to it" do
      {s, me, _you} = start()
      {wyleth, s} = put(s, me, "Wyleth, Soul of Steel")
      {_, s} = put(s, me, "Avacyn's Collar", attached_to: wyleth)
      {_, s} = put(s, me, "Raven Wings", attached_to: wyleth)
      s = to_attacks(s)
      before = length(hand(s, me))
      s = s |> act!({:attack, wyleth}) |> act!(:done) |> finish()
      assert length(hand(s, me)) == before + 2
    end

    test "Invigorating Falls: creature cards in all graveyards" do
      {s, me, you} = table()
      {_, s} = in_graveyard(s, me, "Savannah Lions")
      {_, s} = in_graveyard(s, you, "Serra Angel")
      {_, s} = in_graveyard(s, you, "Shock")
      s = rich(s, me)
      {id, s} = give(s, me, "Invigorating Falls")
      s = s |> cast(id) |> finish()
      assert life(s, me) == 22
    end

    test "Necromantic Summons: two more counters with spell mastery" do
      {s, me, you} = table()
      {_, s} = in_graveyard(s, me, "Shock")
      {_, s} = in_graveyard(s, me, "Mind Sludge")
      {angel, s} = in_graveyard(s, you, "Serra Angel")
      s = rich(s, me)
      {id, s} = give(s, me, "Necromantic Summons")
      s = s |> cast(id, [{:card, angel}]) |> finish()
      assert [%{counters: %{p1p1: 2}}] = mine(s, me, "Serra Angel")
    end

    test "Paladin of Atonement: life for the toughness it died with" do
      {s, me, _you} = table()
      {paladin, s} = put(s, me, "Paladin of Atonement", counters: %{p1p1: 2})
      s = rich(s, me)
      {id, s} = give(s, me, "Murder")
      s = s |> cast(id, [{:permanent, paladin}]) |> finish()
      assert life(s, me) == 23
    end

    test "Grim Hireling: X Treasures sacrificed as it is activated" do
      {s, me, you} = table()
      {hireling, s} = put(s, me, "Grim Hireling")
      {angel, s} = put(s, you, "Serra Angel")
      s = lands(s, me, "Swamp", 1)
      s = Enum.reduce(1..4, s, fn _, s -> token(s, me, "Treasure") end)
      assert Enum.any?(options(s), &match?({:activate, ^hireling, _}, &1))
      {:activate, _, k} = Enum.find(options(s), &match?({:activate, ^hireling, _}, &1))
      s = act!(s, {:activate, hireling, k})

      s =
        finish(s, fn d ->
          Enum.find(d.options, &(&1 == {:target, {:permanent, angel}})) || hd(d.options)
        end)

      refute on_battlefield?(s, angel)
      assert mine(s, me, "Treasure") == []
    end

    test "Forensic Researcher: evidence is collected as it is activated" do
      {s, me, you} = table()
      {researcher, s} = put(s, me, "Forensic Researcher")
      {angel, s} = put(s, you, "Serra Angel")
      tap? = &match?({:activate, ^researcher, 1}, &1)
      refute Enum.any?(options(s), tap?)
      {_, s} = in_graveyard(s, me, "Serra Angel")
      s = s |> act!({:activate, researcher, 1}) |> finish()
      assert State.permanent(s, angel).tapped
      assert graveyard(s, me) == []
    end

    test "costs: devotion, total mana value and counters make a spell cheaper" do
      {s, me, _you} = table()
      {_, s} = put(s, me, "Wurmcoil Engine")
      {_, s} = put(s, me, "Animar, Soul of Elements", counters: %{p1p1: 3})
      s = lands(s, me, "Plains", 3)
      {angel, s} = give(s, me, "Serra Angel")
      refute {:cast, angel} in options(lands_away(s, me))
      assert {:cast, angel} in options(s)
      {titan, s} = give(s, me, "Marshmist Titan")
      refute {:cast, titan} in options(s)
      assert Doppelgang.Casting.reduction(s, me, {:devotion, :G}) == 1

      assert Doppelgang.Casting.reduction(
               s,
               me,
               {:total_mana_value, {:permanent, [types: [:artifact]]}}
             ) ==
               6
    end

    test "Otherworldly Journey: the creature exiled comes back with a counter" do
      {s, me, you} = table()
      {_, s} = put(s, you, "Serra Angel")
      [angel] = for o <- mine(s, you, "Serra Angel"), do: o.id
      s = rich(s, me)
      {id, s} = give(s, me, "Otherworldly Journey")
      s = s |> cast(id, [{:permanent, angel}]) |> finish()
      assert mine(s, you, "Serra Angel") == []
      s = pass_until(s, &(&1.turn == 2 and &1.step == :upkeep))
      assert [%{counters: %{p1p1: 1}}] = mine(s, you, "Serra Angel")
    end

    test "Realmwalker: creature spells of the chosen type from the top of the library" do
      {s, me, _you} = table()
      {_, s} = put(s, me, "Realmwalker", chosen_type: :angel)
      s = rich(s, me)
      {lions, there} = on_top(s, me, "Savannah Lions")
      refute Enum.any?(options(there), &(is_tuple(&1) and elem(&1, 1) == lions))
      {angel, there} = on_top(s, me, "Serra Angel")
      assert Enum.any?(options(there), &(is_tuple(&1) and elem(&1, 1) == angel))
    end

    test "Homing Lightning: each other creature with the target's name, once each" do
      {s, me, you} = table()
      {[a, b, other], s} = put_all(s, you, ["Serra Angel", "Serra Angel", "Wall of Omens"])
      s = rich(s, me)
      {id, s} = give(s, me, "Homing Lightning")
      s = cast(s, id, [{:permanent, a}])
      s = finish(s)
      refute on_battlefield?(s, a)
      refute on_battlefield?(s, b)
      assert State.permanent(s, other).damage == 0
    end

    test "Turn to Slag: the Equipment attached to the target" do
      {s, me, you} = table()
      {angel, s} = put(s, you, "Serra Angel")
      {worn, s} = put(s, you, "Raven Wings", attached_to: angel)
      {loose, s} = put(s, you, "Avacyn's Collar")
      s = rich(s, me)
      {id, s} = give(s, me, "Turn to Slag")
      s = s |> cast(id, [{:permanent, angel}]) |> finish()
      refute on_battlefield?(s, worn)
      assert on_battlefield?(s, loose)
    end

    test "Stalking Vengeance: what died deals its power" do
      {s, me, you} = table()
      {_, s} = put(s, me, "Stalking Vengeance")
      {angel, s} = put(s, me, "Serra Angel")
      s = rich(s, me)
      {id, s} = give(s, me, "Murder")
      s = cast(s, id, [{:permanent, angel}])

      s =
        finish(s, fn d ->
          Enum.find(d.options, &(&1 == {:target, {:player, you}})) || hd(d.options)
        end)

      assert life(s, you) == 16
    end

    test "Volcanic Vision: the mana value of the card it returned, to each creature" do
      {s, me, you} = table()
      {shock, s} = in_graveyard(s, me, "Mind Sludge")
      {angel, s} = put(s, you, "Serra Angel")
      s = rich(s, me)
      {id, s} = give(s, me, "Volcanic Vision")
      s = s |> cast(id, [{:card, shock}]) |> finish()
      refute on_battlefield?(s, angel)
    end

    test "When ~ dies, return this card to your hand: the card in the graveyard" do
      {s, me, _you} = table()
      {turtle, s} = put(s, me, "Michelangelo, On the Scene")
      s = rich(s, me)
      {id, s} = give(s, me, "Murder")
      s = s |> cast(id, [{:permanent, turtle}]) |> finish()
      assert "Michelangelo, On the Scene" in hand(s, me)
    end

    test "Ashmouth Hound: damage to the creature it blocks and to each that blocks it" do
      {s, me, you} = start()
      {hound, s} = put(s, me, "Ashmouth Hound")
      {wall, s} = put(s, you, "Wall of Omens")
      s = s |> to_attacks() |> attack([hound]) |> block([{wall, hound}]) |> finish()
      assert State.permanent(s, wall).damage == 1
      assert State.permanent(s, hound).damage == 0

      {s, me, you} = start()
      {dreadmaw, s} = put(s, me, "Colossal Dreadmaw")
      {hound, s} = put(s, you, "Ashmouth Hound")
      s = s |> to_attacks() |> attack([dreadmaw]) |> block([{hound, dreadmaw}]) |> finish()
      assert State.permanent(s, dreadmaw).damage == 1
    end

    test "Phyrexian Reaper destroys the green creature that blocks it, not itself" do
      {s, me, you} = start()
      {reaper, s} = put(s, me, "Phyrexian Reaper")
      {elves, s} = put(s, you, "Llanowar Elves")
      s = s |> to_attacks() |> attack([reaper]) |> block([{elves, reaper}]) |> finish()
      refute on_battlefield?(s, elves)
      assert on_battlefield?(s, reaper)
    end

    test "Momentous Fall: cards for the power and life for the toughness of what was sacrificed" do
      {s, me, _you} = table()
      {_, s} = put(s, me, "Wall of Omens")
      s = rich(s, me)
      {id, s} = give(s, me, "Momentous Fall")
      before = length(hand(s, me)) - 1
      s = cast(s, id)
      s = finish(s)
      assert length(hand(s, me)) == before
      assert life(s, me) == 24
    end

    test "Ionize: damage to the controller of the spell it counters" do
      {s, them, me} = table()
      s = s |> rich(them) |> rich(me)
      {angel, s} = give(s, them, "Serra Angel")
      {id, s} = give(s, me, "Ionize")
      s = s |> cast(angel) |> act!(:pass)
      s = s |> cast(id, [{:spell, hd(s.stack).id}]) |> finish()
      assert "Serra Angel" in graveyard(s, them)
      assert life(s, them) == 18
      assert life(s, me) == 20
    end

    test "Wooden Stake: the Vampire, not the creature that wears it" do
      {s, me, you} = start()
      {dreadmaw, s} = put(s, me, "Colossal Dreadmaw")
      {_, s} = put(s, me, "Wooden Stake", attached_to: dreadmaw)
      {wall, s} = put(s, you, "Wall of Omens")
      {vampire, s} = put(s, you, "Guul Draz Vampire")
      s = s |> to_attacks() |> attack([dreadmaw])
      s = s |> block([{wall, dreadmaw}, {vampire, dreadmaw}]) |> finish()
      assert on_battlefield?(s, dreadmaw)
      assert on_battlefield?(s, wall)
      refute on_battlefield?(s, vampire)
    end

    test "Murder Investigation and Sister Hospitaller: its power and its mana value are not their own" do
      {s, me, _you} = table()
      {angel, s} = put(s, me, "Serra Angel")
      {_, s} = put(s, me, "Murder Investigation", attached_to: angel)
      s = s |> rich(me) |> rich(me)
      {id, s} = give(s, me, "Murder")
      s = s |> cast(id, [{:permanent, angel}]) |> finish()
      assert Enum.count(s.battlefield, & &1.token) == 4

      {id, s} = give(s, me, "Sister Hospitaller")
      s = s |> cast(id) |> finish()
      assert [_] = mine(s, me, "Serra Angel")
      assert life(s, me) == 25
    end

    test "Declaration of Naught: a spell with the chosen name" do
      {s, them, me} = table()
      s = s |> rich(them) |> rich(me)
      {naught, s} = put(s, me, "Declaration of Naught", chosen_type: {:named, "Serra Angel"})
      {lions, s} = give(s, them, "Savannah Lions")
      {angel, s} = give(s, them, "Serra Angel")
      counters? = &match?({:activate, ^naught, _}, &1)

      first = s |> cast(lions) |> act!(:pass)
      refute Enum.any?(options(first), counters?)

      s = s |> cast(angel) |> act!(:pass)
      s = s |> activate(naught, 0, [{:target, {:spell, hd(s.stack).id}}]) |> finish()
      assert "Serra Angel" in graveyard(s, them)
    end

    test "Fabled Hero: the counter is its own, not the spell's" do
      {s, me, _you} = table()
      {hero, s} = put(s, me, "Fabled Hero")
      s = rich(s, me)
      {id, s} = give(s, me, "Gravitic Punch")
      s = act!(s, {:cast, id})
      s = act!(s, {:target, {:permanent, hero}})
      s = s |> act!(hd(options(s))) |> pay() |> finish()
      assert counters(s, hero, :p1p1) == 1
    end

    test "Lurebound Scarecrow: only while a permanent has the chosen color" do
      {s, me, _you} = table()
      {crow, s} = put(s, me, "Lurebound Scarecrow", colour: :W)
      {angel, s} = put(s, me, "Serra Angel")
      s = rich(s, me)
      {id, s} = give(s, me, "Murder")
      s = s |> cast(id, [{:permanent, angel}]) |> finish()
      refute on_battlefield?(s, crow)
    end

    test "Act of Authority: whose permanent it exiled gets it" do
      {s, me, you} = start()
      {_, s} = put(s, me, "Act of Authority")
      {ring, s} = put(s, you, "Sol Ring")
      s = pass_until(s, &(&1.turn == 3 and &1.step == :upkeep))

      s =
        finish(s, fn d ->
          Enum.find(d.options, &(&1 == {:target, {:permanent, ring}} or &1 == :yes)) ||
            hd(d.options)
        end)

      refute on_battlefield?(s, ring)
      assert [_] = mine(s, you, "Act of Authority")
    end
  end

  defp lands_away(s, p),
    do:
      State.put_battlefield(
        s,
        Enum.reject(s.battlefield, &(&1.controller == p and Card.land?(&1.card)))
      )

  defp token(s, p, name) do
    object = %Doppelgang.Object{
      id: s.next_id,
      card: Card.token(name),
      owner: p,
      controller: p,
      token: true
    }

    %{State.put_battlefield(s, s.battlefield ++ [object]) | next_id: s.next_id + 1}
  end
end
