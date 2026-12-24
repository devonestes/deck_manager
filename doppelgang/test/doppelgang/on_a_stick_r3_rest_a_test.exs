defmodule Doppelgang.OnAStickR3RestATest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  defp hand_size(s, p), do: length(State.hand(s, p))
  defp named(s, name), do: for(o <- s.battlefield, o.card.name == name, do: o)

  defp put_text(s, p, text) do
    {:ok, attrs, _} = Doppelgang.Oracle.parse(text)

    object = %Doppelgang.Object{
      id: s.next_id,
      card: struct!(Doppelgang.Card, attrs),
      owner: p,
      controller: p
    }

    {object.id, %{State.put_battlefield(s, s.battlefield ++ [object]) | next_id: s.next_id + 1}}
  end

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  describe "Ivora, Insatiable Heir" do
    test "a Blood token as it enters and whenever it deals combat damage to a player" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 2)
      {ivora, s} = give(s, first, "Ivora, Insatiable Heir")
      s = main(s, first)
      s = s |> cast(ivora) |> resolve() |> resolve()
      assert [%{controller: ^first}] = named(s, "Blood")
      [%{id: ivora}] = named(s, "Ivora, Insatiable Heir")

      s = s |> to_attacks() |> attack([ivora]) |> finish_combat() |> resolve()
      assert life(s, second) == 19
      assert length(named(s, "Blood")) == 2
    end
  end

  describe "Emeritus of Abundance" do
    test "becomes prepared as it attacks with eight or more lands, so Regrowth can be cast" do
      {s, first, _second} = start()
      s = lands(s, first, "Forest", 8)
      {emeritus, s} = put(s, first, "Emeritus of Abundance")
      refute State.permanent(s, emeritus).prepared
      s = s |> to_attacks() |> attack([emeritus]) |> resolve()
      assert State.permanent(s, emeritus).prepared
    end

    test "not with seven" do
      {s, first, _second} = start()
      s = lands(s, first, "Forest", 7)
      {emeritus, s} = put(s, first, "Emeritus of Abundance")
      s = s |> to_attacks() |> attack([emeritus]) |> resolve()
      refute State.permanent(s, emeritus).prepared
    end
  end

  test "Edge Rover: each player creates a Lander token as it dies" do
    {s, first, second} = start()
    s = lands(s, first, "Mountain", 1)
    {rover, s} = put(s, first, "Edge Rover")
    {bolt, s} = give(s, first, "Lightning Bolt")
    s = main(s, first)
    s = s |> cast(bolt, [{:permanent, rover}]) |> resolve() |> resolve()
    landers = named(s, "Lander")
    assert Enum.sort(Enum.map(landers, & &1.controller)) == Enum.sort([first, second])
  end

  describe "Kutzil, Malamet Exemplar" do
    test "draws when a creature with power greater than its base power deals combat damage" do
      {s, first, _second} = start()
      {_kutzil, s} = put(s, first, "Kutzil, Malamet Exemplar")
      {bears, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 1})
      s = to_attacks(s)
      before = hand_size(s, first)
      s = s |> attack([bears]) |> finish_combat() |> resolve()
      assert hand_size(s, first) == before + 1
    end

    test "not for one at its base power" do
      {s, first, _second} = start()
      {_kutzil, s} = put(s, first, "Kutzil, Malamet Exemplar")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = to_attacks(s)
      before = hand_size(s, first)
      s = s |> attack([bears]) |> finish_combat() |> resolve()
      assert hand_size(s, first) == before
    end
  end

  describe "Magda, Brazen Outlaw" do
    test "a Treasure whenever a Dwarf you control becomes tapped" do
      {s, first, _second} = start()
      {magda, s} = put(s, first, "Magda, Brazen Outlaw")
      s = s |> to_attacks() |> attack([magda]) |> resolve()
      assert [%{controller: ^first}] = named(s, "Treasure")
    end

    test "sacrifices five Treasures to search for an artifact or Dragon card" do
      deck = List.duplicate("Mountain", 59) ++ ["Riling Dawnbreaker"]
      {s, first, _second} = start([deck, deck])
      {magda, s} = put(s, first, "Magda, Brazen Outlaw")

      s =
        Enum.reduce(1..5, s, fn _, s ->
          object = %Doppelgang.Object{
            id: s.next_id,
            card: Doppelgang.Card.token("Treasure"),
            owner: first,
            controller: first,
            token: true
          }

          %{State.put_battlefield(s, s.battlefield ++ [object]) | next_id: s.next_id + 1}
        end)

      s = main(s, first)
      [treasure | _] = named(s, "Treasure")
      four = State.put_battlefield(s, Enum.reject(s.battlefield, &(&1.id == treasure.id)))
      refute {:activate, magda, 0} in options(four)
      s = act!(s, {:activate, magda, 0})
      s = Enum.reduce(1..5, s, fn _, s -> act!(s, hd(options(s))) end)
      s = s |> pay() |> resolve()
      s = if decision(s).kind == :search, do: act!(s, hd(options(s))), else: s
      assert named(s, "Treasure") == []
      assert [_] = named(s, "Riling Dawnbreaker")
    end
  end

  test "Anim Pakal: a counter, then that many tapped and attacking Gnomes" do
    {s, first, second} = start()
    {pakal, s} = put(s, first, "Anim Pakal, Thousandth Moon")
    {bears, s} = put(s, first, "Grizzly Bears")
    s = s |> to_attacks() |> attack([bears]) |> resolve()
    assert State.permanent(s, pakal).counters[:p1p1] == 1
    gnomes = named(s, "Gnome")
    assert [%{tapped: true, id: gnome}] = gnomes
    assert gnome in s.attackers
    s = s |> finish_combat()
    assert life(s, second) == 20 - 2 - 1
  end

  test "Anim Pakal: not when only Gnomes attack" do
    {s, first, _second} = start()
    {pakal, s} = put(s, first, "Anim Pakal, Thousandth Moon")
    {gnome, s} = put(s, first, "Anim Pakal, Thousandth Moon")

    s =
      State.update_permanent(
        s,
        gnome,
        &%{&1 | card: %{&1.card | subtypes: [:gnome], supertypes: []}}
      )

    s = s |> to_attacks() |> attack([gnome]) |> resolve()
    assert State.permanent(s, pakal).counters[:p1p1] in [nil, 0]
  end

  test "Ezio: first strike and an Assassin with two or more counters of any kinds" do
    {s, first, _second} = start()
    {ezio, s} = put(s, first, "Ezio, Brash Novice")
    o = State.permanent(s, ezio)
    refute Doppelgang.Characteristics.has?(s, o, :first_strike)
    s = State.update_permanent(s, ezio, &%{&1 | counters: %{p1p1: 1, stun: 1}})
    o = State.permanent(s, ezio)
    assert Doppelgang.Characteristics.has?(s, o, :first_strike)
    assert :assassin in Doppelgang.Characteristics.subtypes(s, o)
    assert :human in Doppelgang.Characteristics.subtypes(s, o)
  end

  test "Fear of Being Hunted must be blocked if able" do
    {s, first, second} = start()
    {fear, s} = put(s, first, "Fear of Being Hunted")
    {bears, s} = put(s, first, "Grizzly Bears")
    {elves, s} = put(s, second, "Llanowar Elves")
    s = s |> to_attacks() |> attack([fear, bears])
    assert %{player: ^second, kind: :block} = decision(s)
    assert options(s) == [{:block, elves, fear}]
    s = act!(s, {:block, elves, fear})
    assert :done in options(s)
  end

  test "Faerie Mastermind: draws when an opponent draws their second card each turn" do
    {s, first, second} = start()
    s = lands(s, first, "Island", 4)
    {mastermind, s} = put(s, first, "Faerie Mastermind")
    s = pass_until(s, &(&1.turn == 2 and &1.step == :main1 and &1.priority == first))
    before = {hand_size(s, first), hand_size(s, second)}
    s = s |> act!({:activate, mastermind, 0}) |> pay() |> resolve() |> resolve()
    # Each player draws one; the opponent's is their second this turn, so one more for us.
    assert {hand_size(s, first), hand_size(s, second)} ==
             {elem(before, 0) + 2, elem(before, 1) + 1}

    # Not for the opponent's third.
    s = lands(s, first, "Island", 4) |> act!(:pass)
    s = s |> act!({:activate, mastermind, 0}) |> pay() |> resolve() |> resolve()
    assert hand_size(s, first) == elem(before, 0) + 3
  end

  test "Archetype of Aggression: yours have trample; the opponent's can't have or gain it" do
    {s, first, second} = start()
    {_archetype, s} = put(s, first, "Archetype of Aggression")
    {bears, s} = put(s, first, "Grizzly Bears")
    {elves, s} = put(s, second, "Llanowar Elves")
    has? = fn s, id -> Doppelgang.Characteristics.has?(s, State.permanent(s, id), :trample) end
    assert has?.(s, bears)
    refute has?.(s, elves)

    s = State.add_effect(s, elves, %{keywords: [:trample]})
    refute has?.(s, elves)

    # The opponent's Archetype takes it from ours.
    {_theirs, s} = put(s, second, "Archetype of Aggression")
    refute has?.(s, bears)
  end

  test "Floodpits Drowner: stuns, then shuffles itself and the stunned creature away" do
    {s, first, second} = start()
    s = lands(s, first, "Island", 4)
    {drowner, s} = give(s, first, "Floodpits Drowner")
    {bears, s} = put(s, second, "Grizzly Bears")
    s = main(s, first)
    s = s |> cast(drowner) |> resolve()
    s = s |> act!({:target, {:permanent, bears}}) |> resolve()
    assert State.permanent(s, bears).tapped
    assert State.permanent(s, bears).counters[:stun] == 1
    [%{id: drowner}] = named(s, "Floodpits Drowner")
    s = State.update_permanent(s, drowner, &%{&1 | summoning_sick: false})
    library = length(State.player(s, second).library)
    s = s |> act!({:activate, drowner, 0}) |> act!({:target, {:permanent, bears}}) |> pay()
    s = resolve(s)
    refute on_battlefield?(s, bears) or on_battlefield?(s, drowner)
    assert length(State.player(s, second).library) == library + 1
    assert "Floodpits Drowner" in Enum.map(State.player(s, first).library, & &1.card.name)
  end

  describe "Anax, Hardened in the Forge" do
    test "a Satyr that can't block when a creature with power 3 or less dies" do
      {s, first, _second} = start()
      s = lands(s, first, "Mountain", 1)
      {_anax, s} = put(s, first, "Anax, Hardened in the Forge")
      {bears, s} = put(s, first, "Grizzly Bears")
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = main(s, first)
      s = s |> cast(bolt, [{:permanent, bears}]) |> resolve() |> resolve()
      assert [satyr] = named(s, "Satyr")
      assert :cant_block in satyr.card.keywords
    end

    test "two when it dies with power 4 or greater (its devotion counting itself)" do
      {s, first, _second} = start()
      s = lands(s, first, "Mountain", 1)
      {anax, s} = put(s, first, "Anax, Hardened in the Forge")

      {_, s} =
        put(s, first, "Anax, Hardened in the Forge",
          card: %{Doppelgang.Card.get("Grizzly Bears") | mana_cost: [:R, :R]}
        )

      assert Doppelgang.Characteristics.power(s, State.permanent(s, anax)) == 4
      s = State.update_permanent(s, anax, &%{&1 | damage: 2})
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = main(s, first)
      s = s |> cast(bolt, [{:permanent, anax}]) |> resolve() |> resolve()
      refute on_battlefield?(s, anax)
      assert length(named(s, "Satyr")) == 2
    end
  end

  describe "Elegy Acolyte" do
    test "void: a Robot at your end step if a nonland permanent left the battlefield" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 1)
      {_acolyte, s} = put(s, first, "Elegy Acolyte")
      {elves, s} = put(s, second, "Llanowar Elves")
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = main(s, first)
      s = s |> cast(bolt, [{:permanent, elves}]) |> resolve()
      s = pass_until(s, &(&1.turn == 2))
      assert [%{controller: ^first}] = named(s, "Robot")
    end

    test "no Robot otherwise" do
      {s, first, _second} = start()
      {_acolyte, s} = put(s, first, "Elegy Acolyte")
      s = pass_until(s, &(&1.turn == 2))
      assert named(s, "Robot") == []
    end
  end

  describe "Bonecrusher Giant" do
    test "deals 2 damage to the controller of a spell that targets it" do
      {s, first, second} = start()
      s = lands(s, second, "Mountain", 1)
      {giant, s} = put(s, first, "Bonecrusher Giant")
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = pass_until(s, &(&1.turn == 1 and &1.step == :main1 and &1.priority == second))
      s = s |> cast(bolt, [{:permanent, giant}])
      s = resolve(s)
      assert life(s, second) == 18
      assert life(s, first) == 20
    end

    test "its own controller, if it's theirs" do
      {s, first, _second} = start()
      s = lands(s, first, "Mountain", 1)
      {giant, s} = put(s, first, "Bonecrusher Giant")
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = main(s, first)
      s = s |> cast(bolt, [{:permanent, giant}]) |> resolve()
      assert life(s, first) == 18
    end

    test "Stomp: damage can't be prevented this turn" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 2)
      {giant, s} = give(s, first, "Bonecrusher Giant")

      {phantom, s} =
        put_text(s, second, """
        Phantom Test {2}{G}
        Creature — Spirit 0/0
        If damage would be dealt to this creature, prevent that damage. Remove a +1/+1 counter from this creature.
        """)

      s = State.update_permanent(s, phantom, &%{&1 | counters: %{p1p1: 2}})
      s = main(s, first)
      s = s |> act!({:cast_with, giant, :adventure}) |> act!({:target, {:permanent, phantom}})
      s = s |> pay() |> resolve()
      refute on_battlefield?(s, phantom)
    end
  end

  test "Lita: each mode only once a turn, then the ability is removed" do
    {s, first, _second} = start()
    s = lands(s, first, "Forest", 8)
    {lita, s} = put(s, first, "Lita, Little Orphan Amphibian")
    bears = for _ <- 1..4, do: nil

    {ids, s} =
      Enum.map_reduce(bears, s, fn _, s ->
        {id, s} = give(s, first, "Grizzly Bears")
        {id, s}
      end)

    s = main(s, first)
    [a, b, c, d] = ids

    s = s |> cast(a) |> resolve()

    assert %{kind: :choose_modes, options: [{:modes, [0]}, {:modes, [1]}, {:modes, [2]}]} =
             decision(s)

    s = s |> act!({:modes, [0]}) |> resolve()
    assert State.permanent(s, lita).counters[:p1p1] == 1

    s = s |> cast(b) |> resolve()
    assert options(s) == [{:modes, [1]}, {:modes, [2]}]
    s = s |> act!({:modes, [1]}) |> resolve()
    assert [_] = named(s, "Food")

    s = s |> cast(c) |> resolve()
    assert options(s) == [{:modes, [2]}]
    s = s |> act!({:modes, [2]}) |> resolve()
    s = if decision(s).kind == :scry, do: act!(s, hd(options(s))), else: s

    s = s |> cast(d) |> resolve()
    refute decision(s).kind == :choose_modes
    assert State.permanent(s, lita).counters[:p1p1] == 1
  end

  describe "Fear of Burning Alive" do
    defp bury(s, p, name) do
      object = %Doppelgang.Object{
        id: s.next_id,
        card: Doppelgang.Card.get(name),
        owner: p,
        controller: p
      }

      s = State.update_player(s, p, &%{&1 | graveyard: [object | &1.graveyard]})
      %{s | next_id: s.next_id + 1}
    end

    test "with delirium, a spell's noncombat damage to an opponent is dealt again to their creature" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 1)
      {_fear, s} = put(s, first, "Fear of Burning Alive")
      {hulk, s} = put(s, second, "Grizzly Bears")

      s =
        Enum.reduce(
          ["Grizzly Bears", "Lightning Bolt", "Mountain", "Mind Stone"],
          s,
          &bury(&2, first, &1)
        )

      {bolt, s} = give(s, first, "Lightning Bolt")
      s = main(s, first)
      s = s |> cast(bolt, [{:player, second}]) |> resolve()
      s = if decision(s).kind == :target, do: act!(s, {:target, {:permanent, hulk}}), else: s
      s = resolve(s)
      assert life(s, second) == 17
      refute on_battlefield?(s, hulk)
    end

    test "not without delirium" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 1)
      {_fear, s} = put(s, first, "Fear of Burning Alive")
      {bears, s} = put(s, second, "Grizzly Bears")
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = main(s, first)
      s = s |> cast(bolt, [{:player, second}]) |> resolve() |> resolve()
      assert on_battlefield?(s, bears)
    end
  end

  test "Flitterwing Nuisance: this turn, a card whenever a creature you control deals combat damage to a player" do
    {s, first, _second} = start()
    s = lands(s, first, "Island", 3)
    {nuisance, s} = put(s, first, "Flitterwing Nuisance", counters: %{m1m1: 1})
    {bears, s} = put(s, first, "Grizzly Bears")
    s = pass_until(s, at(3, :main1))
    s = act!(s, {:activate, nuisance, 0})
    s = if decision(s).kind == :remove_counters, do: act!(s, hd(options(s))), else: s
    s = s |> pay() |> resolve()
    assert State.permanent(s, nuisance).counters[:m1m1] in [nil, 0]
    s = pass_until(s, &(&1.step == :declare_attackers))
    before = hand_size(s, first)
    s = s |> attack([bears, nuisance]) |> finish_combat() |> resolve()
    assert hand_size(s, first) == before + 2
  end

  describe "Enduring Courage" do
    test "another creature entering gets +2/+0 and haste until end of turn" do
      {s, first, _second} = start()
      s = lands(s, first, "Forest", 2)
      {_courage, s} = put(s, first, "Enduring Courage")
      {bears, s} = give(s, first, "Grizzly Bears")
      s = main(s, first)
      s = s |> cast(bears) |> resolve() |> resolve()
      [o] = named(s, "Grizzly Bears")
      assert Doppelgang.Characteristics.power(s, o) == 4
      assert Doppelgang.Characteristics.has?(s, o, :haste)
    end

    test "dies, and comes back as an enchantment that isn't a creature, for good" do
      {s, first, _second} = start()
      s = lands(s, first, "Mountain", 1)
      {courage, s} = put(s, first, "Enduring Courage")
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = main(s, first)
      s = s |> cast(bolt, [{:permanent, courage}]) |> resolve() |> resolve()
      assert [o] = named(s, "Enduring Courage")
      refute Doppelgang.Characteristics.creature?(s, o)
      assert Doppelgang.Characteristics.types(s, o) == [:enchantment]
      # Not a creature, it has no creature types: not a Dog, not a Glimmer (205.1a, 205.3m).
      assert Doppelgang.Characteristics.subtypes(s, o) == []
      s = pass_until(s, &(&1.turn == 2))
      [o] = named(s, "Enduring Courage")
      refute Doppelgang.Characteristics.creature?(s, o)
    end
  end

  describe "Conclave Mentor" do
    test "one more +1/+1 counter on your creatures, also as they enter; not on theirs" do
      {s, first, second} = start()
      s = lands(s, first, "Forest", 4)
      {mentor, s} = put(s, first, "Conclave Mentor")
      {bears, s} = put(s, first, "Grizzly Bears")
      {theirs, s} = put(s, second, "Grizzly Bears")
      {growth, s} = give(s, first, "Battlegrowth")
      {other, s} = give(s, first, "Battlegrowth")
      {apprentice, s} = give(s, first, "Iron Apprentice")
      s = main(s, first)

      s = s |> cast(growth, [{:permanent, bears}]) |> resolve()
      assert State.permanent(s, bears).counters[:p1p1] == 2

      s = s |> cast(other, [{:permanent, theirs}]) |> resolve()
      assert State.permanent(s, theirs).counters[:p1p1] == 1

      s = s |> cast(apprentice) |> resolve()
      [o] = named(s, "Iron Apprentice")
      assert o.counters[:p1p1] == 2
      assert Doppelgang.Characteristics.power(s, State.permanent(s, mentor)) == 2
    end

    test "dies: you gain life equal to its power as it last existed" do
      {s, first, _second} = start()
      s = lands(s, first, "Mountain", 2)
      {mentor, s} = put(s, first, "Conclave Mentor", counters: %{p1p1: 1})
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = main(s, first)
      before = life(s, first)
      s = s |> cast(bolt, [{:permanent, mentor}]) |> resolve()
      s = resolve(s)
      refute on_battlefield?(s, mentor)
      assert life(s, first) == before + 3
    end
  end

  describe "Fear of Missing Out" do
    defp bury_four(s, p) do
      Enum.reduce(["Grizzly Bears", "Lightning Bolt", "Mountain", "Mind Stone"], s, fn name, s ->
        object = %Doppelgang.Object{
          id: s.next_id,
          card: Doppelgang.Card.get(name),
          owner: p,
          controller: p
        }

        s = State.update_player(s, p, &%{&1 | graveyard: [object | &1.graveyard]})
        %{s | next_id: s.next_id + 1}
      end)
    end

    test "with delirium, its first attack each turn untaps a creature and adds a combat" do
      {s, first, second} = start()
      {fomo, s} = put(s, first, "Fear of Missing Out")
      s = bury_four(s, first)
      s = pass_until(s, &(&1.turn == 3 and &1.step == :declare_attackers and &1.pending != nil))
      before = life(s, second)
      s = s |> attack([fomo])
      assert decision(s).kind == :target
      s = s |> act!({:target, {:permanent, fomo}}) |> resolve()
      refute State.permanent(s, fomo).tapped
      s = finish_combat(s)
      assert life(s, second) == before - 2

      # The additional combat phase, then the second main phase.
      s = pass_until(s, &(&1.step == :declare_attackers and &1.pending != nil))
      assert s.step == :declare_attackers and s.turn == 3
      s = s |> attack([fomo])
      refute decision(s).kind == :target
      s = finish_combat(s)
      assert life(s, second) == before - 4
      s = pass_until(s, &(&1.step != :end_of_combat))
      assert s.step == :main2
    end

    test "without delirium, nothing" do
      {s, first, _second} = start()
      {fomo, s} = put(s, first, "Fear of Missing Out")
      s = pass_until(s, &(&1.turn == 3 and &1.step == :declare_attackers and &1.pending != nil))
      s = s |> attack([fomo])
      refute decision(s).kind == :target
      s = s |> finish_combat() |> pass_until(&(&1.step != :end_of_combat))
      assert s.step == :main2
    end
  end

  describe "Azure Beastbinder" do
    alias Doppelgang.Characteristics

    test "attacking, a creature of theirs loses all abilities and is 2/2 until your next turn" do
      {s, first, second} = start()
      {binder, s} = put(s, first, "Azure Beastbinder")
      {angel, s} = put(s, second, "Serra Angel")
      s = pass_until(s, &(&1.turn == 3 and &1.step == :declare_attackers and &1.pending != nil))
      s = s |> attack([binder])
      assert {:target, {:permanent, angel}} in options(s)
      s = s |> act!({:target, {:permanent, angel}}) |> resolve()
      o = State.permanent(s, angel)
      refute Characteristics.has?(s, o, :flying)
      assert Characteristics.power_toughness(s, o) == {2, 2}

      s = pass_until(s, &(&1.turn == 4 and &1.step == :main1))
      o = State.permanent(s, angel)
      refute Characteristics.has?(s, o, :flying)
      assert Characteristics.power_toughness(s, o) == {2, 2}

      s = pass_until(s, &(&1.turn == 5 and &1.step == :upkeep))
      o = State.permanent(s, angel)
      assert Characteristics.has?(s, o, :flying)
      assert Characteristics.power_toughness(s, o) == {4, 4}
    end

    test "an artifact loses its abilities but keeps no power" do
      {s, first, second} = start()
      {binder, s} = put(s, first, "Azure Beastbinder")
      {stone, s} = put(s, second, "Mind Stone")
      s = pass_until(s, &(&1.turn == 3 and &1.step == :declare_attackers and &1.pending != nil))
      s = s |> attack([binder]) |> act!({:target, {:permanent, stone}}) |> resolve()
      o = State.permanent(s, stone)
      refute Characteristics.creature?(s, o)
      assert Characteristics.abilities(s, o) == []
    end

    test "can't be blocked by creatures with power 2 or greater" do
      {s, first, second} = start()
      {binder, s} = put(s, first, "Azure Beastbinder")
      {bears, s} = put(s, second, "Grizzly Bears")
      {elf, s} = put(s, second, "Llanowar Elves")
      s = pass_until(s, &(&1.turn == 3 and &1.step == :declare_attackers and &1.pending != nil))
      s = s |> attack([binder])
      s = if decision(s).kind == :target, do: act!(s, :no_target) |> resolve(), else: s
      s = pass_until(s, &(&1.step == :main2 or decision(&1).kind == :block))
      assert {:block, elf, binder} in options(s)
      refute {:block, bears, binder} in options(s)
    end
  end

  describe "Aerial Extortionist" do
    test "exiles a nonland permanent its owner may cast while it's exiled; their cast draws you a card" do
      {s, first, second} = start()
      s = lands(s, first, "Plains", 5)
      s = lands(s, second, "Forest", 2)
      {bears, s} = put(s, second, "Grizzly Bears")
      {bird, s} = give(s, first, "Aerial Extortionist")
      s = main(s, first)
      s = s |> cast(bird) |> resolve()
      assert {:target, {:permanent, bears}} in options(s)
      s = s |> act!({:target, {:permanent, bears}}) |> resolve()
      refute on_battlefield?(s, bears)
      [exiled] = State.player(s, second).exile
      assert exiled.may_cast == {:may_cast, :exiled}

      # Two turns on, its owner casts it from exile, and Extortionist's controller draws.
      s = pass_until(s, at(4, :main1))
      assert {:cast_with, exiled.id, :may_cast} in options(s)
      before = hand_size(s, first)
      s = s |> act!({:cast_with, exiled.id, :may_cast}) |> pay() |> resolve()
      assert [_] = named(s, "Grizzly Bears")
      assert hand_size(s, first) == before + 1
    end

    test "a spell cast from hand draws nothing" do
      {s, first, second} = start()
      s = lands(s, second, "Forest", 2)
      {_bird, s} = put(s, first, "Aerial Extortionist")
      {bears, s} = give(s, second, "Grizzly Bears")
      s = pass_until(s, at(2, :main1))
      before = hand_size(s, first)
      s = s |> act!({:cast, bears}) |> pay() |> resolve()
      assert hand_size(s, first) == before
    end
  end

  describe "Ancient Adamantoise" do
    test "damage to you and your other permanents is dealt to it, and stays marked" do
      {s, first, second} = start()
      s = lands(s, second, "Mountain", 2)
      {turtle, s} = put(s, first, "Ancient Adamantoise")
      {bears, s} = put(s, first, "Grizzly Bears")
      {bolt, s} = give(s, second, "Lightning Bolt")
      {other, s} = give(s, second, "Lightning Bolt")
      s = pass_until(s, at(2, :main1))
      before = life(s, first)

      s = s |> act!({:cast, bolt}) |> act!({:target, {:player, first}}) |> pay() |> resolve()
      s = s |> act!({:cast, other}) |> act!({:target, {:permanent, bears}}) |> pay() |> resolve()
      assert life(s, first) == before
      assert on_battlefield?(s, bears)
      assert State.permanent(s, turtle).damage == 6

      s = pass_until(s, at(3, :upkeep))
      assert State.permanent(s, turtle).damage == 6
    end

    test "dies: exiled, and ten tapped Treasures" do
      {s, first, _second} = start()
      {turtle, s} = put(s, first, "Ancient Adamantoise")
      s = State.update_permanent(s, turtle, &%{&1 | damage: 20})
      s = pass_until(s, &(&1.stack != [] or &1.pending != nil))
      s = resolve(s)
      refute on_battlefield?(s, turtle)
      assert [%{card: %{name: "Ancient Adamantoise"}}] = State.player(s, first).exile
      treasures = named(s, "Treasure")
      assert length(treasures) == 10
      assert Enum.all?(treasures, & &1.tapped)
    end
  end

  describe "Combustible Gearhulk" do
    # Enters with Lightning Bolt, Grizzly Bears and Serra Angel on top of its controller's
    # library (mana values 1, 2 and 5); the opponent's choice waiting.
    defp gearhulk_enters do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 6)
      {hulk, s} = give(s, first, "Combustible Gearhulk")
      s = main(s, first)

      top =
        for {name, i} <- Enum.with_index(["Lightning Bolt", "Grizzly Bears", "Serra Angel"]) do
          %Doppelgang.Object{
            id: 1000 + i,
            card: Doppelgang.Card.get(name),
            owner: first,
            controller: first
          }
        end

      s = State.update_player(s, first, &%{&1 | library: top ++ &1.library})
      s = s |> cast(hulk) |> resolve()
      s = if decision(s).kind == :target, do: act!(s, {:target, {:player, second}}), else: s
      s = resolve(s)
      assert %{kind: :may, player: ^second} = decision(s)
      {s, first, second}
    end

    test "the opponent may have you draw three cards" do
      {s, first, second} = gearhulk_enters()
      before = hand_size(s, first)
      s = s |> act!(:yes) |> resolve()
      assert hand_size(s, first) == before + 3
      assert graveyard(s, first) == []
      assert life(s, second) == 20
    end

    test "if they don't, you mill three and it deals damage equal to their total mana value" do
      {s, first, second} = gearhulk_enters()
      before = hand_size(s, first)
      s = s |> act!(:no) |> resolve()
      assert hand_size(s, first) == before
      assert length(graveyard(s, first)) == 3
      assert life(s, second) == 20 - 8
    end
  end

  describe "Dyadrine, Synthesis Amalgam" do
    test "enters with a +1/+1 counter for each mana spent to cast it" do
      {s, first, _second} = start()
      s = lands(s, first, "Forest", 3)
      s = lands(s, first, "Plains", 2)
      {dyadrine, s} = give(s, first, "Dyadrine, Synthesis Amalgam")
      s = main(s, first)
      s = s |> act!({:cast, dyadrine}) |> act!({:x, 3}) |> pay() |> resolve()
      [o] = named(s, "Dyadrine, Synthesis Amalgam")
      assert o.counters[:p1p1] == 5
    end

    test "attacking, you may remove a counter from each of two creatures: a card and a Robot" do
      {s, first, _second} = start()
      {dyadrine, s} = put(s, first, "Dyadrine, Synthesis Amalgam", counters: %{p1p1: 3})
      {bears, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 1})
      s = pass_until(s, &(&1.turn == 3 and &1.step == :declare_attackers and &1.pending != nil))
      before = hand_size(s, first)
      s = s |> attack([dyadrine])
      assert decision(s).kind == :may
      s = act!(s, :yes)
      assert %{kind: :remove_counter, options: options} = decision(s)

      assert Enum.sort(options) ==
               Enum.sort([{:remove_counter, dyadrine}, {:remove_counter, bears}])

      s = act!(s, {:remove_counter, bears})
      assert options(s) == [{:remove_counter, dyadrine}]
      s = s |> act!({:remove_counter, dyadrine}) |> resolve()
      assert State.permanent(s, dyadrine).counters[:p1p1] == 2
      assert State.permanent(s, bears).counters[:p1p1] in [nil, 0]
      assert hand_size(s, first) == before + 1
      assert [_] = named(s, "Robot")
    end

    test "with one creature with a counter, there's nothing to choose" do
      {s, first, _second} = start()
      {dyadrine, s} = put(s, first, "Dyadrine, Synthesis Amalgam", counters: %{p1p1: 3})
      {_bears, s} = put(s, first, "Grizzly Bears")
      s = pass_until(s, &(&1.turn == 3 and &1.step == :declare_attackers and &1.pending != nil))
      before = hand_size(s, first)
      s = s |> attack([dyadrine]) |> resolve()
      refute decision(s).kind == :may
      assert hand_size(s, first) == before
      assert named(s, "Robot") == []
    end
  end

  describe "Iron Spider, Stark Upgrade" do
    test "{T}: a +1/+1 counter on each artifact creature you control" do
      {s, first, second} = start()
      {spider, s} = put(s, first, "Iron Spider, Stark Upgrade")
      {apprentice, s} = put(s, first, "Iron Apprentice", counters: %{p1p1: 1})
      {bears, s} = put(s, first, "Grizzly Bears")
      {theirs, s} = put(s, second, "Iron Apprentice", counters: %{p1p1: 1})
      s = main(s, first)
      s = s |> act!({:activate, spider, 0}) |> resolve()
      assert State.permanent(s, spider).counters[:p1p1] == 1
      assert State.permanent(s, apprentice).counters[:p1p1] == 2
      assert State.permanent(s, bears).counters == %{}
      assert State.permanent(s, theirs).counters[:p1p1] == 1
    end

    test "removing two +1/+1 counters from among your artifacts draws a card" do
      {s, first, _second} = start()
      s = lands(s, first, "Plains", 2)
      {spider, s} = put(s, first, "Iron Spider, Stark Upgrade", counters: %{p1p1: 1})
      {apprentice, s} = put(s, first, "Iron Apprentice", counters: %{p1p1: 2})
      s = main(s, first)
      before = hand_size(s, first)
      assert {:activate, spider, 1} in options(s)
      s = act!(s, {:activate, spider, 1})
      assert %{kind: :remove_counter_cost, options: options} = decision(s)

      assert Enum.sort(options) ==
               Enum.sort([{:remove_counter, spider}, {:remove_counter, apprentice}])

      s = act!(s, {:remove_counter, apprentice})
      s = s |> act!({:remove_counter, apprentice}) |> pay() |> resolve()
      assert hand_size(s, first) == before + 1
      # A 0/0 with no counters left.
      refute on_battlefield?(s, apprentice)
      assert State.permanent(s, spider).counters[:p1p1] == 1
    end

    test "not with only one counter among them" do
      {s, first, _second} = start()
      s = lands(s, first, "Plains", 2)
      {spider, s} = put(s, first, "Iron Spider, Stark Upgrade", counters: %{p1p1: 1})
      {_bears, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 2})
      s = main(s, first)
      refute {:activate, spider, 1} in options(s)
    end
  end

  describe "Fury" do
    test "entering, 4 damage divided as you choose among any number of target creatures" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 5)
      {angel, s} = put(s, second, "Serra Angel")
      {bears, s} = put(s, second, "Grizzly Bears")
      {elf, s} = put(s, second, "Llanowar Elves")
      {fury, s} = give(s, first, "Fury")
      s = main(s, first)
      s = s |> cast(fury) |> resolve()
      assert %{kind: :target, options: options} = decision(s)
      assert {:target, {:permanent, angel}} in options
      refute :done in options
      s = act!(s, {:target, {:permanent, bears}})
      assert :done in options(s)
      refute {:target, {:permanent, bears}} in options(s)
      s = s |> act!({:target, {:permanent, elf}}) |> act!(:done)
      assert %{kind: :divide, options: [{:divide, 1}, {:divide, 2}, {:divide, 3}]} = decision(s)
      s = s |> act!({:divide, 3}) |> resolve()
      refute on_battlefield?(s, bears)
      refute on_battlefield?(s, elf)
      assert on_battlefield?(s, angel)
    end

    test "one target gets all 4" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 5)
      {angel, s} = put(s, second, "Serra Angel")
      {fury, s} = give(s, first, "Fury")
      s = main(s, first)
      s = s |> cast(fury) |> resolve()
      s = s |> act!({:target, {:permanent, angel}}) |> act!(:done) |> resolve()
      refute on_battlefield?(s, angel)
    end
  end

  describe "Academy Loremaster" do
    # The Loremaster's choice in that turn's draw step (declining it in earlier ones).
    defp to_draw_step(s, turn) do
      s = pass_until(s, &(decision(&1).kind == :may))

      if s.turn == turn and s.step == :draw,
        do: s,
        else: s |> act!(:no) |> to_draw_step(turn)
    end

    test "each player may draw an additional card in their draw step; their spells then cost {2} more" do
      {s, first, second} = start()
      s = lands(s, second, "Forest", 3)
      {_loremaster, s} = put(s, first, "Academy Loremaster")
      {bears, s} = give(s, second, "Grizzly Bears")
      s = to_draw_step(s, 2)
      assert decision(s).player == second
      before = hand_size(s, second)
      s = s |> act!(:yes) |> resolve()
      assert hand_size(s, second) == before + 1
      s = pass_until(s, at(2, :main1))
      # {1}{G} plus {2}: three lands aren't enough... with four they would be.
      refute {:cast, bears} in options(s)
      s = lands(s, second, "Forest", 1)
      assert {:cast, bears} in options(s)
    end

    test "declining costs nothing more, and the Loremaster's controller is asked in their own draw step" do
      {s, first, second} = start()
      s = lands(s, second, "Forest", 2)
      {_loremaster, s} = put(s, first, "Academy Loremaster")
      {bears, s} = give(s, second, "Grizzly Bears")
      s = to_draw_step(s, 2)
      before = hand_size(s, second)
      s = s |> act!(:no) |> resolve()
      assert hand_size(s, second) == before
      s = pass_until(s, at(2, :main1))
      assert {:cast, bears} in options(s)
      s = to_draw_step(s, 3)
      assert decision(s).player == first
    end
  end

  describe "Marvin, Murderous Mimic" do
    test "has the activated abilities of your other creatures, and activates them itself" do
      {s, first, second} = start()
      {marvin, s} = put(s, first, "Marvin, Murderous Mimic")
      {spider, s} = put(s, first, "Iron Spider, Stark Upgrade")
      {_elves, s} = put(s, first, "Llanowar Elves")
      {_theirs, s} = put(s, second, "Llanowar Elves")
      s = main(s, first)
      abilities = Doppelgang.Characteristics.abilities(s, State.permanent(s, marvin))
      # Iron Spider's two and Llanowar Elves' mana ability; not the opponent's.
      assert length(abilities) == 3
      assert {:activate, marvin, 0} in options(s)
      s = s |> act!({:activate, marvin, 0}) |> resolve()
      assert State.permanent(s, marvin).tapped
      refute State.permanent(s, spider).tapped
      assert State.permanent(s, marvin).counters[:p1p1] == 1
      assert State.permanent(s, spider).counters[:p1p1] == 1
    end

    test "not those of a creature with its name" do
      {s, first, _second} = start()
      {marvin, s} = put(s, first, "Marvin, Murderous Mimic")
      {_other, s} = put(s, first, "Marvin, Murderous Mimic")
      # Looked at before state-based actions: the legend rule (704.5j) would keep only one.
      assert Doppelgang.Characteristics.abilities(s, State.permanent(s, marvin)) == []
    end
  end

  describe "Izoni, Center of the Web" do
    defp in_graveyard(s, p, name) do
      object = %Doppelgang.Object{
        id: s.next_id,
        card: Doppelgang.Card.get(name),
        owner: p,
        controller: p
      }

      s = State.update_player(s, p, &%{&1 | graveyard: [object | &1.graveyard]})
      {object.id, %{s | next_id: s.next_id + 1}}
    end

    test "entering, may collect evidence 4 (exiling cards until total mana value 4) for two Spiders" do
      {s, first, _second} = start()
      {izoni, s} = give(s, first, "Izoni, Center of the Web")
      s = s |> lands(first, "Swamp", 3) |> lands(first, "Forest", 3)
      {bolt, s} = in_graveyard(s, first, "Lightning Bolt")
      {angel, s} = in_graveyard(s, first, "Serra Angel")
      {bears, s} = in_graveyard(s, first, "Grizzly Bears")
      s = main(s, first)
      s = s |> cast(izoni) |> resolve()
      assert %{kind: :may} = decision(s)
      s = act!(s, :yes)
      assert %{kind: :collect_evidence, options: options} = decision(s)
      assert length(options) == 3
      # Bears (2) and Bolt (1) aren't 4 yet; Angel (5) is.
      s = s |> act!({:exile, bears}) |> act!({:exile, bolt})
      assert %{kind: :collect_evidence, options: [{:exile, ^angel}]} = decision(s)
      s = s |> act!({:exile, angel}) |> resolve()
      assert length(named(s, "Spider 2/1")) == 2
      assert graveyard(s, first) == []
    end

    test "can't collect evidence without enough mana value in the graveyard" do
      {s, first, _second} = start()
      {izoni, s} = give(s, first, "Izoni, Center of the Web")
      s = s |> lands(first, "Swamp", 3) |> lands(first, "Forest", 3)
      {_bolt, s} = in_graveyard(s, first, "Lightning Bolt")
      s = main(s, first)
      s = s |> cast(izoni) |> resolve()
      refute decision(s).kind == :may
      assert named(s, "Spider") == []
    end

    test "sacrifice four tokens (not nontoken creatures): surveil 2, draw two, gain 2" do
      {s, first, _second} = start()
      {izoni, s} = put(s, first, "Izoni, Center of the Web")
      {ids, s} = Enum.map_reduce(1..4, s, fn _, s -> put(s, first, "Grizzly Bears") end)
      s = main(s, first)
      refute Enum.any?(options(s), &match?({:activate, ^izoni, _}, &1))
      s = Enum.reduce(ids, s, fn id, s -> State.update_permanent(s, id, &%{&1 | token: true}) end)
      assert {:activate, izoni, 0} in options(s)
      life = life(s, first)
      s = act!(s, {:activate, izoni, 0})

      s =
        Enum.reduce_while(1..10, s, fn _, s ->
          case decision(s) do
            %{kind: :priority} -> {:halt, s}
            %{options: [option | _]} -> {:cont, act!(s, option)}
          end
        end)

      s = resolve(s)

      s =
        Enum.reduce_while(1..10, s, fn _, s ->
          case decision(s) do
            %{kind: :priority} -> {:halt, s}
            %{options: [option | _]} -> {:cont, act!(s, option)}
          end
        end)

      assert named(s, "Grizzly Bears") == []
      assert life(s, first) == life + 2
    end
  end

  describe "Hogaak, Arisen Necropolis" do
    defp hogaak_graveyard(s, p, names) do
      Enum.reduce(names, s, fn name, s ->
        object = %Doppelgang.Object{
          id: s.next_id,
          card: Doppelgang.Card.get(name),
          owner: p,
          controller: p
        }

        s = State.update_player(s, p, &%{&1 | graveyard: [object | &1.graveyard]})
        %{s | next_id: s.next_id + 1}
      end)
    end

    test "can't be cast with mana; convoke and delve pay, from the graveyard too" do
      {s, first, _second} = start()
      s = lands(s, first, "Forest", 10)
      {hogaak, s} = give(s, first, "Hogaak, Arisen Necropolis")
      s = main(s, first)
      refute {:cast, hogaak} in options(s)

      # Two green creatures for {B/G}{B/G}, five cards to delve for {5}.
      {_, s} = put(s, first, "Grizzly Bears")
      {_, s} = put(s, first, "Llanowar Elves")
      s = hogaak_graveyard(s, first, List.duplicate("Lightning Bolt", 4))
      refute {:cast, hogaak} in options(s)
      s = hogaak_graveyard(s, first, ["Lightning Bolt"])
      assert {:cast, hogaak} in options(s)

      s = act!(s, {:cast, hogaak})
      assert %{kind: :pay, options: options} = decision(s)
      refute Enum.any?(options, &match?({:tap, _}, &1))
      refute Enum.any?(options, &match?({:mana, _}, &1))

      s =
        Enum.reduce_while(1..20, s, fn _, s ->
          case decision(s) do
            %{kind: :pay, options: [option | _]} -> {:cont, act!(s, option)}
            _ -> {:halt, s}
          end
        end)

      s = resolve(s)
      assert [_] = named(s, "Hogaak, Arisen Necropolis")
      assert length(State.player(s, first).exile) == 5

      assert Enum.all?(
               s.battlefield,
               &(&1.card.name =~ "Forest" or &1.tapped or &1.card.name =~ "Hogaak")
             )
    end

    test "cast from its owner's graveyard, which then has one card fewer to delve" do
      {s, first, _second} = start()
      {_, s} = put(s, first, "Grizzly Bears")
      {_, s} = put(s, first, "Llanowar Elves")

      s =
        hogaak_graveyard(s, first, [
          "Hogaak, Arisen Necropolis" | List.duplicate("Lightning Bolt", 4)
        ])

      [hogaak] = for o <- State.player(s, first).graveyard, o.card.name =~ "Hogaak", do: o.id
      s = main(s, first)
      refute {:cast_with, hogaak, :from_graveyard} in options(s)
      s = hogaak_graveyard(s, first, ["Lightning Bolt"])
      assert {:cast_with, hogaak, :from_graveyard} in options(s)
    end
  end

  describe "Hydroelectric Specimen" do
    test "flashed in, it may change the target of a spell with a single target to itself" do
      {s, first, second} = start()
      s = s |> lands(first, "Mountain", 1) |> lands(second, "Island", 3)
      {bolt, s} = give(s, first, "Lightning Bolt")
      {specimen, s} = give(s, second, "Hydroelectric Specimen")
      s = main(s, first)
      s = s |> cast(bolt, [{:player, second}]) |> act!(:pass)
      assert decision(s).player == second
      s = s |> cast(specimen) |> act!(:pass) |> act!(:pass)
      assert %{kind: :target, options: [{:target, {:spell, _}}]} = decision(s)
      s = s |> act!(hd(options(s))) |> resolve()
      assert %{kind: :may} = decision(s)
      s = s |> act!(:yes) |> resolve()
      assert life(s, second) == 20
      assert [%{damage: 3}] = named(s, "Hydroelectric Specimen")
    end

    test "a target it couldn't be stays" do
      {s, first, second} = start()
      s = s |> lands(first, "Mountain", 1) |> lands(second, "Island", 3)
      {_, s} = put(s, second, "Serra Angel")
      {bolt, s} = give(s, first, "Lightning Bolt")
      {specimen, s} = give(s, second, "Hydroelectric Specimen")
      s = main(s, first)
      s = s |> cast(bolt, [{:player, second}]) |> act!(:pass)
      s = s |> cast(specimen) |> act!(:pass) |> act!(:pass)
      [spell] = for o <- s.stack, o.card.name == "Lightning Bolt", do: o.id
      # Hexproof for the test: Bolt can't target it.
      [id] = for o <- s.battlefield, o.card.name == "Hydroelectric Specimen", do: o.id
      s = State.update_permanent(s, id, &%{&1 | card: %{&1.card | keywords: [:hexproof]}})
      s = s |> act!({:target, {:spell, spell}}) |> resolve()
      s = if decision(s).kind == :may, do: act!(s, :yes), else: s
      s = resolve(s)
      assert life(s, second) == 17
    end
  end

  describe "Malcolm, Alluring Scoundrel" do
    defp malcolm_hits(chorus) do
      {s, first, second} = start()
      {malcolm, s} = put(s, first, "Malcolm, Alluring Scoundrel")
      s = State.update_permanent(s, malcolm, &%{&1 | counters: %{chorus: chorus}})
      s = to_attacks(s)
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> attack([malcolm]) |> pass_until(&(decision(&1).kind == :discard))
      s = act!(s, {:discard, bolt})
      {s, first, second, malcolm}
    end

    test "with four chorus counters, it may cast the discarded card without paying its mana cost" do
      {s, _first, second, malcolm} = malcolm_hits(3)
      assert State.permanent(s, malcolm).counters.chorus == 4
      assert %{kind: :may} = decision(s)
      s = act!(s, :yes)
      assert %{kind: :target} = decision(s)
      s = s |> act!({:target, {:player, second}}) |> pay() |> resolve()
      assert life(s, second) == 20 - 2 - 3
    end

    test "with fewer, the discarded card stays" do
      {s, first, second, malcolm} = malcolm_hits(1)
      assert State.permanent(s, malcolm).counters.chorus == 2
      refute decision(s).kind == :may
      assert "Lightning Bolt" in graveyard(s, first)
      assert life(s, second) == 18
    end
  end

  describe "Hildibrand Manderville" do
    test "creature tokens you control get +1/+1; dying, it may be cast from the graveyard as its Adventure" do
      {s, first, second} = start()
      s = s |> lands(first, "Swamp", 3) |> lands(second, "Mountain", 1)
      {hildibrand, s} = put(s, first, "Hildibrand Manderville")
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = main(s, first)
      s = s |> act!(:pass) |> cast(bolt, [{:permanent, hildibrand}]) |> resolve()
      s = resolve(s)
      assert "Hildibrand Manderville" in graveyard(s, first)
      [card] = for o <- State.player(s, first).graveyard, do: o.id
      assert {:cast_with, card, :adventure} in options(s)
      s = s |> act!({:cast_with, card, :adventure}) |> pay() |> resolve()
      assert [zombie] = named(s, "Zombie")
      assert graveyard(s, first) == []
      # On an adventure: the creature may be cast from exile later.
      assert [%{may_cast: {:on_adventure, _}}] = State.player(s, first).exile
      assert zombie.token
    end

    test "the permission ends after its owner's next turn" do
      {s, first, second} = start()
      s = s |> lands(second, "Mountain", 1)
      {hildibrand, s} = put(s, first, "Hildibrand Manderville")
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = main(s, first)
      s = s |> act!(:pass) |> cast(bolt, [{:permanent, hildibrand}]) |> resolve() |> resolve()
      [card] = for o <- State.player(s, first).graveyard, do: o.id
      s = pass_until(s, at(3, :main1))
      s = lands(s, first, "Swamp", 3)
      assert {:cast_with, card, :adventure} in options(s)
      s = pass_until(s, at(5, :main1))
      refute {:cast_with, card, :adventure} in options(s)
    end

    test "exiled from the graveyard, it's a new object without the permission (400.7)" do
      {s, first, second} = start()
      s = s |> lands(first, "Swamp", 6) |> lands(second, "Mountain", 1)
      {hildibrand, s} = put(s, first, "Hildibrand Manderville")
      {bolt, s} = give(s, second, "Lightning Bolt")
      {trawler, s} = give(s, first, "Boggart Trawler")
      s = main(s, first)
      s = s |> act!(:pass) |> cast(bolt, [{:permanent, hildibrand}]) |> resolve() |> resolve()
      [card] = for o <- State.player(s, first).graveyard, do: o.id
      s = s |> cast(trawler) |> resolve()
      s = s |> act!({:target, {:player, first}}) |> resolve()
      assert graveyard(s, first) == []
      assert [%{id: exiled, may_cast: nil}] = State.player(s, first).exile
      refute exiled == card
      refute Enum.any?(options(s), &match?({:cast_with, _, :adventure}, &1))
    end

    test "creature tokens get +1/+1" do
      {s, first, _second} = start()
      {_hildibrand, s} = put(s, first, "Hildibrand Manderville")
      {bears, s} = put(s, first, "Grizzly Bears")
      {token, s} = put(s, first, "Grizzly Bears")
      s = State.update_permanent(s, token, &%{&1 | token: true})
      assert Doppelgang.Characteristics.power(s, State.permanent(s, bears)) == 2
      assert Doppelgang.Characteristics.power(s, State.permanent(s, token)) == 3
    end
  end
end
