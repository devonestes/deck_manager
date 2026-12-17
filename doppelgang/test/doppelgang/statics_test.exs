defmodule Doppelgang.StaticsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, Combat, State}

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp pt(s, id), do: Characteristics.power_toughness(s, State.permanent(s, id))
  defp has?(s, id, keyword), do: Characteristics.has?(s, State.permanent(s, id), keyword)

  defp graveyard(s, p, names) do
    cards =
      for {name, i} <- Enum.with_index(names),
          do: %Doppelgang.Object{
            id: 10_000 + i,
            card: Doppelgang.Card.get(name),
            owner: p,
            controller: p
          }

    State.update_player(s, p, &%{&1 | graveyard: cards ++ &1.graveyard})
  end

  describe "static abilities with conditions (604.1)" do
    test "threshold: Werebear gets +3/+3 with seven or more cards in its controller's graveyard" do
      {s, first, second} = start()
      {bear, s} = put(s, first, "Werebear")
      assert pt(s, bear) == {1, 1}
      s = graveyard(s, second, List.duplicate("Plains", 7))
      assert pt(s, bear) == {1, 1}
      s = graveyard(s, first, List.duplicate("Plains", 6))
      assert pt(s, bear) == {1, 1}
      s = graveyard(s, first, ["Plains"])
      assert pt(s, bear) == {4, 4}
    end

    test "Crash of Rhino Beetles gets +10/+10 while its controller has ten lands" do
      {s, first, _} = start()
      {crash, s} = put(s, first, "Crash of Rhino Beetles")
      s = lands(s, first, "Forest", 9)
      assert pt(s, crash) == {5, 5}
      s = lands(s, first, "Forest", 1)
      assert pt(s, crash) == {15, 15}
    end

    test "Spelleater Wolverine has double strike with three instants and sorceries in the yard" do
      {s, first, _} = start()
      {wolverine, s} = put(s, first, "Spelleater Wolverine")
      s = graveyard(s, first, ["Lightning Bolt", "Grizzly Bears", "Counterspell"])
      refute has?(s, wolverine, :double_strike)
      s = graveyard(s, first, ["Tragic Slip"])
      assert has?(s, wolverine, :double_strike)
    end

    test "Ainok Bond-Kin: creatures you control with a +1/+1 counter have first strike; outlast" do
      {s, first, second} = start()
      {ainok, s} = put(s, first, "Ainok Bond-Kin")
      {bears, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 1})
      {theirs, s} = put(s, second, "Grizzly Bears", counters: %{p1p1: 1})
      assert has?(s, bears, :first_strike)
      refute has?(s, theirs, :first_strike)
      refute has?(s, ainok, :first_strike)

      s = lands(s, first, "Plains", 2) |> main(first)
      s = s |> act!({:activate, ainok, 0}) |> pay() |> resolve()
      assert State.permanent(s, ainok).tapped
      assert pt(s, ainok) == {3, 2} and has?(s, ainok, :first_strike)
    end

    test "outlast only as a sorcery" do
      {s, first, _} = start()
      {ainok, s} = put(s, first, "Ainok Bond-Kin")
      s = lands(s, first, "Plains", 2)
      s = pass_until(s, at(1, :upkeep))
      refute Enum.any?(options(s), &match?({:activate, ^ainok, _}, &1))
    end

    test "Inspiring Paladin has first strike, and gives it to creatures with counters, on its controller's turn" do
      {s, first, second} = start()
      {paladin, s} = put(s, first, "Inspiring Paladin")
      {bears, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 1})
      assert s.active == first
      assert has?(s, paladin, :first_strike) and has?(s, bears, :first_strike)
      s = pass_until(s, at(2, :upkeep))
      assert s.active == second
      refute has?(s, paladin, :first_strike) or has?(s, bears, :first_strike)
    end

    test "Temperamental Oozewagg: modified creatures you control have trample" do
      {s, first, _} = start()
      {_ooze, s} = put(s, first, "Temperamental Oozewagg")
      {bears, s} = put(s, first, "Grizzly Bears")
      {other, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 1})
      refute has?(s, bears, :trample)
      assert has?(s, other, :trample)
      {_, s} = put(s, first, "Barbed Batterfist", attached_to: bears)
      assert has?(s, bears, :trample)
    end

    test "Gnarlid Colony enters with two +1/+1 counters if kicked, and gives them trample" do
      {s, first, _} = start()
      s = lands(s, first, "Forest", 5)
      {colony, s} = give(s, first, "Gnarlid Colony")
      s = s |> main(first) |> act!({:cast, colony}) |> act!(:kick) |> pay() |> resolve()
      [colony] = for o <- s.battlefield, o.card.name == "Gnarlid Colony", do: o.id
      assert pt(s, colony) == {4, 4} and has?(s, colony, :trample)

      {s, first, _} = start()
      s = lands(s, first, "Forest", 5)
      {colony, s} = give(s, first, "Gnarlid Colony")
      s = s |> main(first) |> act!({:cast, colony}) |> act!(:no_kick) |> pay() |> resolve()
      [colony] = for o <- s.battlefield, o.card.name == "Gnarlid Colony", do: o.id
      assert pt(s, colony) == {2, 2} and not has?(s, colony, :trample)
    end
  end

  describe "-1/-1 counters and removing counters" do
    test "Brambleback Brute enters with two -1/-1 counters; +1/+1 counters annihilate them (704.5q)" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 5)
      {brute, s} = give(s, first, "Brambleback Brute")
      {bears, s} = put(s, second, "Grizzly Bears")
      s = s |> main(first) |> cast(brute) |> resolve()
      [brute] = for o <- s.battlefield, o.card.name == "Brambleback Brute", do: o.id
      assert State.permanent(s, brute).counters == %{m1m1: 2}
      assert pt(s, brute) == {2, 3}

      # Remove a counter: target creature can't block this turn.
      s = s |> act!({:activate, brute, 0}) |> act!({:target, {:permanent, bears}}) |> pay()
      s = resolve(s)
      assert State.permanent(s, brute).counters == %{m1m1: 1}
      assert has?(s, bears, :cant_block)

      s = State.update_permanent(s, brute, &%{&1 | counters: %{m1m1: 1, p1p1: 2}})
      s = s |> act!(:pass) |> act!(:pass)
      assert State.permanent(s, brute).counters == %{p1p1: 1}
    end

    test "a cost of removing a counter can't be paid without one" do
      {s, first, _} = start()
      {strider, s} = put(s, first, "Furnace Strider")
      s = main(s, first)
      refute Enum.any?(options(s), &match?({:activate, ^strider, _}, &1))
      s = State.update_permanent(s, strider, &%{&1 | counters: %{oil: 1}})

      s =
        s |> act!({:activate, strider, 0}) |> act!({:target, {:permanent, strider}}) |> resolve()

      assert has?(s, strider, :haste) and State.permanent(s, strider).counters == %{}
    end
  end

  describe "conditions about this turn" do
    test "morbid: Tragic Slip gives -13/-13 only if a creature died this turn" do
      {s, first, second} = start()
      s = lands(s, first, "Swamp", 1)
      {crash, s} = put(s, second, "Crash of Rhino Beetles")
      {slip, s} = give(s, first, "Tragic Slip")
      s = s |> main(first) |> cast(slip, [{:permanent, crash}]) |> resolve()
      assert pt(s, crash) == {4, 4}

      {s, first, second} = start()
      s = lands(s, first, "Mountain", 1) |> lands(first, "Swamp", 1)
      {crash, s} = put(s, second, "Crash of Rhino Beetles")
      {bears, s} = put(s, second, "Grizzly Bears")
      {bolt, s} = give(s, first, "Lightning Bolt")
      {slip, s} = give(s, first, "Tragic Slip")
      s = s |> main(first) |> cast(bolt, [{:permanent, bears}]) |> resolve()
      s = s |> cast(slip, [{:permanent, crash}]) |> resolve()
      refute on_battlefield?(s, crash)
    end

    test "morbid: Brimstone Volley deals 5 instead of 3 if a creature died this turn" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 3)
      {volley, s} = give(s, first, "Brimstone Volley")
      s = s |> main(first) |> cast(volley, [{:player, second}]) |> resolve()
      assert life(s, second) == 17

      {s, first, second} = start()
      s = lands(s, first, "Mountain", 4)
      {bears, s} = put(s, second, "Grizzly Bears")
      {bolt, s} = give(s, first, "Lightning Bolt")
      {volley, s} = give(s, first, "Brimstone Volley")
      s = s |> main(first) |> cast(bolt, [{:permanent, bears}]) |> resolve()
      s = s |> cast(volley, [{:player, second}]) |> resolve()
      assert life(s, second) == 15
    end

    test "raid: Mardu Skullhunter makes the opponent discard only if its controller attacked" do
      {s, first, second} = start()
      s = lands(s, first, "Swamp", 2)
      {hunter, s} = give(s, first, "Mardu Skullhunter")
      {_, s} = give(s, second, "Lightning Bolt")
      s = s |> main(first) |> cast(hunter) |> resolve()
      assert s.stack == [] and s.pending == nil
      assert length(State.hand(s, second)) == 8

      assert State.permanent(
               s,
               hd(for o <- s.battlefield, o.card.name == "Mardu Skullhunter", do: o.id)
             ).tapped

      {s, first, second} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      s = lands(s, first, "Swamp", 2)
      s = s |> to_attacks() |> attack([bears]) |> finish_combat()
      s = pass_until(s, &(&1.step == :main2 and &1.priority == first))
      {hunter, s} = give(s, first, "Mardu Skullhunter")
      hand = length(State.hand(s, second))
      s = s |> cast(hunter) |> resolve() |> resolve()
      assert decision(s).kind == :target
      s = s |> act!({:target, {:player, second}}) |> resolve()
      s = act!(s, hd(options(s)))
      assert length(State.hand(s, second)) == hand - 1
    end

    test "Cindering Cutthroat enters with a +1/+1 counter if an opponent lost life this turn" do
      {s, first, second} = start()
      s = lands(s, first, "Swamp", 3) |> lands(first, "Mountain", 1)
      {cutthroat, s} = give(s, first, "Cindering Cutthroat")
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> main(first) |> cast(cutthroat) |> resolve()
      [c1] = for o <- s.battlefield, o.card.name == "Cindering Cutthroat", do: o.id
      assert State.permanent(s, c1).counters == %{}

      {cutthroat, s} = give(s, first, "Cindering Cutthroat")
      s = State.update_player(s, first, &%{&1 | hand: &1.hand})
      s = s |> cast(bolt, [{:player, second}]) |> resolve()
      s = lands(s, first, "Swamp", 3) |> cast(cutthroat) |> resolve()
      [c2] = for o <- s.battlefield, o.card.name == "Cindering Cutthroat", o.id != c1, do: o.id
      assert State.permanent(s, c2).counters == %{p1p1: 1}
    end

    test "Sulfurous Blast deals 3 to each creature and player in its caster's main phase, else 2" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 4)
      {crash, s} = put(s, second, "Inspiring Paladin")
      {blast, s} = give(s, first, "Sulfurous Blast")
      s = s |> main(first) |> cast(blast) |> resolve()
      assert life(s, first) == 17 and life(s, second) == 17
      refute on_battlefield?(s, crash)

      {s, first, second} = start()
      s = lands(s, first, "Mountain", 4)
      {paladin, s} = put(s, second, "Inspiring Paladin")
      {blast, s} = give(s, first, "Sulfurous Blast")
      s = pass_until(s, at(1, :beginning_of_combat)) |> cast(blast) |> resolve()
      assert life(s, first) == 18 and life(s, second) == 18
      assert on_battlefield?(s, paladin)
    end

    test "Vampire Lacerator: its controller loses 1 life unless an opponent has 10 or less" do
      {s, _first, second} = start()
      {_vampire, s} = put(s, second, "Vampire Lacerator")
      s = s |> pass_until(at(2, :draw))
      assert life(s, second) == 19

      {s, _first, second} = start()
      {_vampire, s} = put(s, second, "Vampire Lacerator")
      s = State.update_player(s, first_player(s), &%{&1 | life: 10})
      s = s |> pass_until(at(2, :draw))
      assert life(s, second) == 20
    end
  end

  describe "evasion and blocking restrictions" do
    test "Escape Tunnel: a creature with power 2 or less can't be blocked this turn" do
      {s, first, second} = start()
      {tunnel, s} = put(s, first, "Escape Tunnel")
      {bears, s} = put(s, first, "Grizzly Bears")
      {blocker, s} = put(s, second, "Grizzly Bears")
      s = s |> main(first) |> act!({:activate, tunnel, 1}) |> act!({:target, {:permanent, bears}})
      s = resolve(s)
      refute Combat.can_block?(s, State.permanent(s, blocker), State.permanent(s, bears))
      assert "Escape Tunnel" in graveyard(s, first)
    end

    test "Gingerbrute can't be blocked except by creatures with haste" do
      {s, first, second} = start()
      s = lands(s, first, "Plains", 1)
      {brute, s} = put(s, first, "Gingerbrute")
      {bears, s} = put(s, second, "Grizzly Bears")
      {hasty, s} = put(s, second, "Gingerbrute")
      s = s |> main(first) |> act!({:activate, brute, 0}) |> pay() |> resolve()
      refute Combat.can_block?(s, State.permanent(s, bears), State.permanent(s, brute))
      assert Combat.can_block?(s, State.permanent(s, hasty), State.permanent(s, brute))
    end

    test "Frenzied Goblin: pay {R} as it attacks and the target can't block" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 1)
      {goblin, s} = put(s, first, "Frenzied Goblin")
      {bears, s} = put(s, second, "Grizzly Bears")
      s = s |> to_attacks() |> act!({:attack, goblin}) |> act!(:done)
      s = act!(s, {:target, {:permanent, bears}})
      s = s |> act!(:pass) |> act!(:pass)
      assert %{kind: :may, context: %{action: [{:pay_mana, _}]}} = decision(s)
      s = pay_may(s)
      s = pass_until(s, &(&1.step == :declare_blockers or &1.step == :combat_damage))
      assert has?(s, bears, :cant_block)
      assert s.blocks == []
    end

    test "Desert only during the end of combat step" do
      {s, first, second} = start()
      {desert, s} = put(s, second, "Desert")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> to_attacks() |> attack([bears])
      s = if decision(s).kind == :block, do: act!(s, :done), else: s
      refute Enum.any?(options(s), &match?({:activate, ^desert, 1}, &1))
      s = pass_until(s, &(&1.step == :end_of_combat and &1.priority == second))
      s = s |> act!({:activate, desert, 1}) |> act!({:target, {:permanent, bears}}) |> resolve()
      assert State.permanent(s, bears).damage == 1
    end
  end

  defp first_player(s), do: hd(s.order)

  defp pay_may(s) do
    case decision(s).kind do
      :may -> s |> act!(:yes) |> pay_may()
      :pay -> s |> act!(hd(options(s))) |> pay_may()
      _ -> s
    end
  end
end
