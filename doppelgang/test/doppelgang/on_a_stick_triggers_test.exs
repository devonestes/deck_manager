defmodule Doppelgang.OnAStickTriggersTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Object, State}

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp counters(s, id), do: State.permanent(s, id).counters

  defp bury(s, p, name) do
    object = %Object{id: s.next_id, card: Card.get(name), owner: p, controller: p}
    s = State.update_player(s, p, &%{&1 | graveyard: [object | &1.graveyard]})
    {object.id, %{s | next_id: s.next_id + 1}}
  end

  describe "removing counters (122.8)" do
    test "Guiding Hydra: may remove a +1/+1 counter; if it does, counters on the others" do
      {s, first, second} = start()
      {hydra, s} = put(s, first, "Guiding Hydra", counters: %{p1p1: 2})
      {bears, s} = put(s, first, "Grizzly Bears")
      {elves, s} = put(s, second, "Llanowar Elves")
      s = pass_until(s, &(&1.step == :beginning_of_combat and &1.stack != []))
      s = s |> act!(:pass) |> act!(:pass)
      assert %{kind: :may} = decision(s)
      s = act!(s, :yes)
      assert counters(s, hydra) == %{p1p1: 1}
      assert counters(s, bears) == %{p1p1: 1}
      assert counters(s, elves) == %{}
    end
  end

  describe "more trigger events" do
    test "another artifact you control enters (Machinesmith Automaton)" do
      {s, first, second} = start()
      s = lands(s, first, "Plains", 2)
      {automaton, s} = put(s, first, "Machinesmith Automaton")
      {myr, s} = give(s, first, "Perilous Myr")
      {bears, s} = give(s, first, "Grizzly Bears")
      {_theirs, s} = put(s, second, "Llanowar Elves")
      s = s |> main(first) |> cast(myr) |> resolve()
      assert counters(s, automaton) == %{p1p1: 1}
      # A creature that isn't an artifact doesn't count.
      s = s |> State.update_player(first, &%{&1 | lands_played: 0})
      s = lands(s, first, "Forest", 2)
      s = s |> cast(bears) |> resolve()
      assert counters(s, automaton) == %{p1p1: 1}
    end

    test "whenever you draw a card (Data, New Life): each card, the draw step's too" do
      {s, first, second} = start()
      {data, s} = put(s, second, "Data, New Life")
      # The second player's first draw step.
      s = pass_until(s, &(&1.turn == 2 and &1.step == :main1 and &1.stack == []))
      assert counters(s, data) == %{p1p1: 1}
      _ = first
    end

    test "you cycle or discard another card (Archfiend of Ifnir): once for a cycled card" do
      {s, first, second} = start()
      s = lands(s, first, "Island", 2)
      {_archfiend, s} = put(s, first, "Archfiend of Ifnir")
      {elves, s} = put(s, second, "Llanowar Elves")
      {bears, s} = put(s, second, "Grizzly Bears")
      {mine, s} = put(s, first, "Grizzly Bears")
      {miscalculation, s} = give(s, first, "Miscalculation")
      s = main(s, first)
      s = s |> act!({:activate_in_hand, miscalculation, 0}) |> pay() |> resolve()
      refute on_battlefield?(s, elves)
      assert counters(s, bears) == %{m1m1: 1}
      assert counters(s, mine) == %{}
    end

    test "landfall: whenever a land you control enters, not the opponent's" do
      {:ok, attrs, _} =
        Doppelgang.Oracle.parse("""
        Landfall Test {G}
        Creature — Elf 1/1
        Landfall — Whenever a land you control enters, you gain 1 life.
        """)

      {s, first, second} = start()
      card = struct!(Card, attrs)
      object = %Object{id: s.next_id, card: card, owner: first, controller: first}
      s = %{State.put_battlefield(s, s.battlefield ++ [object]) | next_id: s.next_id + 1}
      {forest, s} = give(s, first, "Forest")
      s = s |> pass_until(at(1, :main1)) |> act!({:play_land, forest}) |> resolve()
      assert life(s, first) == 21
      {theirs, s} = give(s, second, "Forest")
      s = s |> pass_until(&(&1.turn == 2 and &1.step == :main1 and &1.stack == []))
      s = s |> act!({:play_land, theirs}) |> resolve()
      assert life(s, first) == 21
    end

    test "you cast a spell during an opponent's turn (Brineborn Cutthroat)" do
      {s, first, second} = start()
      s = lands(s, second, "Mountain", 1)
      {cutthroat, s} = put(s, second, "Brineborn Cutthroat")
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = pass_until(s, at(1, :main1))
      # The first player passes; the second casts in the first player's turn.
      s = s |> act!(:pass)
      s = s |> cast(bolt, [{:player, first}]) |> resolve()
      assert counters(s, cutthroat) == %{p1p1: 1}
    end
  end

  describe "activation and target restrictions" do
    test "activate only if you attacked this turn (Bloodsoaked Champion, 602.5b)" do
      {s, first, _second} = start()
      {champion, s} = bury(s, first, "Bloodsoaked Champion")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> lands(first, "Swamp", 2) |> pass_until(&(&1.turn == 3 and &1.step == :main1))
      assert {:activate_in_graveyard, champion, 0} not in options(s)
      s = s |> pass_until(&(&1.turn == 3 and &1.step == :declare_attackers))
      s = s |> act!({:attack, bears}) |> act!(:done)
      s = s |> pass_until(&(&1.turn == 3 and &1.step == :main2 and &1.priority == first))
      s = s |> act!({:activate_in_graveyard, champion, 0}) |> pay() |> resolve()
      [returned] = for o <- s.battlefield, o.card.name == "Bloodsoaked Champion", do: o
      # "Return this card to the battlefield": untapped.
      refute returned.tapped
    end

    test "counter target spell an opponent controls unless they pay (Hope-Ender Coatl)" do
      {s, first, second} = start()
      s = s |> lands(first, "Forest", 2) |> lands(second, "Island", 3)
      {bears, s} = give(s, first, "Grizzly Bears")
      {coatl, s} = give(s, second, "Hope-Ender Coatl")
      s = s |> pass_until(at(1, :main1)) |> State.update_player(first, &%{&1 | lands_played: 1})
      s = s |> cast(bears) |> act!(:pass) |> act!({:cast, coatl}) |> pay()
      # The trigger's target: only the opponent's spell, not the Coatl itself.
      [spell] = for o <- s.stack, o.card.name == "Grizzly Bears", do: o.id
      assert options(s) == [{:target, {:spell, spell}}]
      s = s |> act!({:target, {:spell, spell}}) |> act!(:pass) |> act!(:pass)
      # The first player has no mana left: countered (118.12).
      assert "Grizzly Bears" in graveyard(s, first)
    end
  end

  describe "amounts and costs" do
    test "Krenko: a counter first, then as many Goblins as its power then" do
      {s, first, _second} = start()
      {krenko, s} = put(s, first, "Krenko, Tin Street Kingpin")
      s = s |> to_attacks() |> act!({:attack, krenko}) |> act!(:done) |> resolve()
      goblins = for o <- s.battlefield, o.card.name =~ "Goblin", o.id != krenko, do: o
      assert length(goblins) == 2
    end

    test "creature spells you cast cost {1} less (Honest Rutstein)" do
      {s, first, _second} = start()
      {_rutstein, s} = put(s, first, "Honest Rutstein")
      s = lands(s, first, "Forest", 1)
      {bears, s} = give(s, first, "Grizzly Bears")
      s = main(s, first)
      assert {:cast, bears} in options(s)
      s = s |> cast(bears) |> resolve()
      assert Enum.any?(s.battlefield, &(&1.card.name == "Grizzly Bears"))
    end
  end

  describe "attack triggers with amounts" do
    test "Arabella: X is the number of creatures you control with power 2 or less" do
      {s, first, second} = start()
      {arabella, s} = put(s, first, "Arabella, Abandoned Doll")
      {_bears, s} = put(s, first, "Grizzly Bears")
      {_angel, s} = put(s, first, "Serra Angel")
      s = s |> to_attacks() |> act!({:attack, arabella}) |> act!(:done) |> resolve()
      assert life(s, second) == 20 - 2
      assert life(s, first) == 20 + 2
    end

    test "Kurn: X is the number of opponents you attacked this turn (one)" do
      {s, first, _second} = start()
      {kurn, s} = put(s, first, "Kurn, Son of Mogh")
      s = s |> to_attacks()
      hand = length(State.hand(s, first))
      s = s |> act!({:attack, kurn}) |> act!(:done) |> resolve()
      assert length(State.hand(s, first)) == hand + 1
      assert life(s, first) == 19
    end

    test "Captain Lannery Storm: +1/+0 whenever you sacrifice a Treasure" do
      {s, first, _second} = start()
      {storm, s} = put(s, first, "Captain Lannery Storm")
      s = s |> to_attacks() |> act!({:attack, storm}) |> act!(:done) |> resolve()
      [treasure] = for o <- s.battlefield, o.card.name == "Treasure", do: o.id
      [ability | _] = for {:activate, ^treasure, _} = a <- options(s), do: a
      s = s |> act!(ability)
      s = if decision(s).kind == :choose_colour, do: act!(s, hd(options(s))), else: s
      # A mana ability's trigger waits until a player next receives priority (603.3).
      s = s |> act!(:pass) |> resolve()
      o = State.permanent(s, storm)
      assert Doppelgang.Characteristics.power(s, o) == 3
    end
  end

  describe "ravenous (702.156)" do
    defp ravenous(x) do
      {s, first, _second} = start()
      s = lands(s, first, "Plains", x + 2)
      {rabbit, s} = give(s, first, "Jacked Rabbit")
      s = main(s, first)
      hand = length(State.hand(s, first))
      s = s |> act!({:cast, rabbit}) |> act!({:x, x}) |> pay() |> resolve()
      [o] = for o <- s.battlefield, o.card.name == "Jacked Rabbit", do: o
      {o.counters, length(State.hand(s, first)) - (hand - 1)}
    end

    test "X +1/+1 counters, and a card if X is 5 or more" do
      assert ravenous(4) == {%{p1p1: 4}, 0}
      assert ravenous(5) == {%{p1p1: 5}, 1}
    end
  end

  describe "exhaust (702.177)" do
    test "Loot: each exhaust ability once; three mana of one colour, any colour once" do
      {s, first, _second} = start()
      {forest, s} = put(s, first, "Forest")
      {island, s} = put(s, first, "Island")
      {loot, s} = put(s, first, "Loot, the Pathfinder")
      s = main(s, first)
      loot_abilities = fn s -> for {:activate, ^loot, i} <- options(s), do: i end
      # The draw ({U} can come from the Island).
      assert loot_abilities.(s) == [5]
      # With {G} in the pool: the five colours of the mana ability.
      s = act!(s, {:activate, forest, 0})
      assert loot_abilities.(s) == [0, 1, 2, 3, 4, 5]
      s = act!(s, {:activate, loot, 4})
      assert State.player(s, first).mana == %{G: 3}
      # One colour exhausts the ability: no colour of it is offered again.
      s = State.update_permanent(s, loot, &%{&1 | tapped: false})
      s = s |> State.update_player(first, &%{&1 | mana: %{G: 1}})
      assert loot_abilities.(s) == [5]
      s = s |> act!({:activate, loot, 5}) |> pay() |> resolve()
      s = State.update_permanent(s, loot, &%{&1 | tapped: false})
      s = State.update_permanent(s, island, &%{&1 | tapped: false})
      assert loot_abilities.(s) == []
    end
  end

  describe "the player dealt combat damage" do
    test "Mistblade Shinobi: may return target creature that player controls" do
      {s, first, second} = start()
      {shinobi, s} = put(s, first, "Mistblade Shinobi")
      {_mine, s} = put(s, first, "Grizzly Bears")
      {elves, s} = put(s, second, "Llanowar Elves")
      s = s |> to_attacks() |> attack([shinobi]) |> block([])
      s = pass_until(s, &(decision(&1).kind == :target))
      # Only the opponent's creature can be chosen.
      assert options(s) == [{:target, {:permanent, elves}}]
      s = s |> act!({:target, {:permanent, elves}}) |> act!(:pass) |> act!(:pass)
      assert %{kind: :may, player: ^first} = decision(s)
      s = act!(s, :yes)
      refute on_battlefield?(s, elves)
      assert Enum.any?(State.hand(s, second), &(&1.card.name == "Llanowar Elves"))
    end
  end

  describe "from the graveyard" do
    test "Aftermath Analyst: all land cards back, tapped; not other cards" do
      {s, first, _second} = start()
      s = lands(s, first, "Forest", 4)
      {analyst, s} = put(s, first, "Aftermath Analyst")
      {_, s} = bury(s, first, "Island")
      {_, s} = bury(s, first, "Swamp")
      {_, s} = bury(s, first, "Grizzly Bears")
      s = main(s, first)
      s = s |> act!({:activate, analyst, 0}) |> pay() |> resolve()
      back = for o <- s.battlefield, o.card.name in ["Island", "Swamp"], do: o
      assert length(back) == 2 and Enum.all?(back, & &1.tapped)
      assert "Grizzly Bears" in graveyard(s, first)
      assert "Aftermath Analyst" in graveyard(s, first)
    end
  end

  describe "if you cast it" do
    test "Crystalline Entity cast: destroy all nonartifact creatures" do
      {s, first, second} = start()
      s = lands(s, first, "Plains", 8)
      {entity, s} = give(s, first, "Crystalline Entity")
      {bears, s} = put(s, first, "Grizzly Bears")
      {elves, s} = put(s, second, "Llanowar Elves")
      {myr, s} = put(s, second, "Perilous Myr")
      s = s |> main(first) |> cast(entity) |> resolve()
      refute on_battlefield?(s, bears)
      refute on_battlefield?(s, elves)
      assert on_battlefield?(s, myr)
      assert Enum.any?(s.battlefield, &(&1.card.name == "Crystalline Entity"))
    end

    test "Crystalline Entity returned from the graveyard wasn't cast: nothing" do
      {s, first, second} = start()
      s = lands(s, first, "Swamp", 4)
      {entity, s} = bury(s, first, "Crystalline Entity")
      {dread, s} = give(s, first, "Dread Return")
      {elves, s} = put(s, second, "Llanowar Elves")
      s = s |> main(first) |> cast(dread, [{:card, entity}]) |> resolve()
      assert Enum.any?(s.battlefield, &(&1.card.name == "Crystalline Entity"))
      assert on_battlefield?(s, elves)
    end
  end

  describe "land plays (305.2)" do
    test "Icetill Explorer: an additional land, from the graveyard too; landfall mills" do
      {s, first, _second} = start()
      {_explorer, s} = put(s, first, "Icetill Explorer")
      {forest, s} = give(s, first, "Forest")
      {island, s} = bury(s, first, "Island")
      s = pass_until(s, at(1, :main1))
      assert {:play_land, forest} in options(s)
      assert {:play_graveyard_land, island} in options(s)
      library = length(State.player(s, first).library)
      s = s |> act!({:play_land, forest}) |> resolve()
      s = s |> act!({:play_graveyard_land, island}) |> resolve()
      assert Enum.any?(s.battlefield, &(&1.card.name == "Forest"))
      assert Enum.any?(s.battlefield, &(&1.card.name == "Island"))
      # Two land plays used: no third.
      refute Enum.any?(options(s), &match?({:play_land, _}, &1))
      refute Enum.any?(options(s), &match?({:play_graveyard_land, _}, &1))
      # Landfall: a card milled for each land.
      assert length(State.player(s, first).library) == library - 2
    end
  end
end
