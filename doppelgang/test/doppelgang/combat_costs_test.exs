defmodule Doppelgang.CombatCostsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Characteristics, Object, State}

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp named(s, name), do: Enum.find(s.battlefield, &(&1.card.name == name))
  defp hand(s, p), do: for(o <- State.hand(s, p), do: o.card.name)

  defp bury(s, p, name) do
    object = %Object{id: s.next_id, card: Card.get(name), owner: p, controller: p}
    s = State.update_player(s, p, &%{&1 | graveyard: [object | &1.graveyard]})
    {object.id, %{s | next_id: s.next_id + 1}}
  end

  # To the declare blockers step of turn 3 with `attacker` unblocked, the attacker's
  # controller to act.
  defp unblocked(s, attacker, p) do
    s = s |> to_attacks() |> attack([attacker])
    s = if decision(s).kind == :block, do: block(s, []), else: s
    pass_until(s, &(&1.step == :declare_blockers and &1.priority == p))
  end

  describe "activate only once each turn (602.5b)" do
    test "Putrid Leech pumps once a turn" do
      {s, first, _} = start()
      {leech, s} = put(s, first, "Putrid Leech")
      s = main(s, first)
      s = s |> act!({:activate, leech, 0}) |> resolve()
      assert Characteristics.power(s, State.permanent(s, leech)) == 4
      assert life(s, first) == 18
      refute {:activate, leech, 0} in options(s)
    end
  end

  describe "convoke (702.51)" do
    test "Triplicate Spirits tapping white creatures for {W} and others for {1}" do
      {s, first, _} = start()
      s = lands(s, first, "Plains", 2)
      {spirits, s} = give(s, first, "Triplicate Spirits")

      ids =
        for _ <- 1..4,
            reduce: {[], s},
            do: ({ids, s} ->
                   put(s, first, "Grizzly Bears") |> then(fn {id, s} -> {[id | ids], s} end))

      {_bears, s} = ids
      s = main(s, first)
      assert {:cast, spirits} in options(s)
      s = act!(s, {:cast, spirits})
      assert Enum.any?(options(s), &match?({:convoke, _}, &1))
      s = pay_all(s) |> resolve()
      assert Enum.count(s.battlefield, &(&1.card.name =~ "Spirit")) == 3
      assert Enum.all?(s.battlefield, &(&1.tapped or &1.card.name =~ "Spirit"))
    end

    test "a creature tapped for convoke becomes tapped, and pays a {W} rather than {1}" do
      {s, first, _} = start()
      s = lands(s, first, "Plains", 5)
      {spirits, s} = give(s, first, "Triplicate Spirits")
      {lions, s} = put(s, first, "Savannah Lions")
      s = s |> main(first) |> act!({:cast, spirits}) |> act!({:convoke, lions})
      assert {:becomes_tapped, lions} in s.events
      assert %{context: %{cost: [4, :W]}} = decision(s)
    end

    test "a creature of two colours the cost both has chooses which symbol it pays" do
      {s, first, _} = start()
      s = lands(s, first, "Forest", 1)
      {swarm, s} = give(s, first, "Sprout Swarm")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = State.add_effect(s, bears, %{colours: [:G, :W]})
      s = s |> main(first) |> act!({:cast, swarm})
      # Sprout Swarm costs {1}{G}: green pays {G} (never {1}, which is worse).
      assert {:convoke, bears} in options(s)
      s = act!(s, {:convoke, bears})
      assert %{context: %{cost: [1]}} = decision(s)
    end

    test "with two coloured symbols it can pay, the player picks one" do
      {s, first, _} = start()
      # A land for whichever of the two is left.
      s = s |> lands(first, "Forest", 1) |> lands(first, "Plains", 1)
      {swarm, s} = give(s, first, "Sprout Swarm")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = State.add_effect(s, bears, %{colours: [:G, :W]})
      s = s |> main(first) |> act!({:cast, swarm})
      # As if the cost were {G}{W}.
      s = %{s | pending: put_elem(s.pending, 4, [:G, :W])}
      assert {:convoke, bears, :G} in options(s) and {:convoke, bears, :W} in options(s)
      s = act!(s, {:convoke, bears, :W})
      assert %{context: %{cost: [:G]}} = decision(s)
    end
  end

  defp pay_all(s) do
    case decision(s) do
      %{kind: :pay, options: options} ->
        pay_all(act!(s, Enum.find(options, &match?({:activate, _, _}, &1)) || hd(options)))

      _ ->
        s
    end
  end

  describe "echo (702.30)" do
    test "Mogg War Marshal is sacrificed at the next upkeep unless its echo is paid" do
      {s, first, _} = start()
      s = lands(s, first, "Mountain", 2)
      {marshal, s} = give(s, first, "Mogg War Marshal")
      s = s |> main(first) |> cast(marshal) |> resolve() |> resolve()
      assert Enum.count(s.battlefield, &(&1.card.name == "Goblin")) == 1
      s = pass_until(s, &(&1.turn == 3 and &1.step == :upkeep and &1.stack != []))
      s = s |> act!(:pass) |> act!(:pass)
      assert %{kind: :pay_unless} = decision(s)
      s = act!(s, :decline)
      s = resolve(s)
      refute named(s, "Mogg War Marshal")
      # The dies trigger made another Goblin.
      assert Enum.count(s.battlefield, &(&1.card.name == "Goblin")) == 2
    end

    test "once paid, echo isn't due again" do
      {s, first, _} = start()
      s = lands(s, first, "Mountain", 2)
      {marshal, s} = give(s, first, "Mogg War Marshal")
      s = s |> main(first) |> cast(marshal) |> resolve() |> resolve()
      s = pass_until(s, &(&1.turn == 3 and &1.step == :upkeep and &1.stack != []))
      s = s |> act!(:pass) |> act!(:pass) |> pay()
      assert named(s, "Mogg War Marshal")
      refute named(s, "Mogg War Marshal").echo
    end
  end

  describe "ninjutsu (702.49) and sneak" do
    test "Ninja of the Deep Hours swaps in for an unblocked attacker" do
      {s, first, second} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      s = lands(s, first, "Island", 2)
      s = unblocked(s, bears, first)
      {ninja, s} = give(s, first, "Ninja of the Deep Hours")
      assert {:activate_in_hand, ninja, 0} in options(s)
      s = act!(s, {:activate_in_hand, ninja, 0})
      assert %{kind: :return_cost, options: [{:return, ^bears}]} = decision(s)
      s = s |> act!({:return, bears}) |> pay() |> resolve()
      assert "Grizzly Bears" in hand(s, first)
      ninja = named(s, "Ninja of the Deep Hours")
      assert ninja.tapped and ninja.id in s.attackers
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :may))
      assert life(s, second) == 18
      cards = length(State.hand(s, first))
      s = act!(s, :yes)
      assert length(State.hand(s, first)) == cards + 1
    end

    test "ninjutsu can't be paid with mana from the attacker it returns" do
      {s, first, _} = start()
      {scion, s} = put(s, first, "Grizzly Bears")
      scion_card = Card.token("Eldrazi Scion")
      s = State.update_permanent(s, scion, &%{&1 | token: true, card: scion_card})
      s = lands(s, first, "Island", 1)
      s = unblocked(s, scion, first)
      {ninja, s} = give(s, first, "Ninja of the Deep Hours")
      # {1}{U}: the Island and the Scion's {C}, but the Scion is the one to return.
      refute {:activate_in_hand, ninja, 0} in options(s)

      s = lands(s, first, "Island", 1)
      assert {:activate_in_hand, ninja, 0} in options(s)
    end

    test "with two unblocked attackers, ninjutsu returns only one that leaves its mana" do
      {s, first, _} = start()
      {scion, s} = put(s, first, "Grizzly Bears")
      {lions, s} = put(s, first, "Savannah Lions")
      scion_card = Card.token("Eldrazi Scion")
      s = State.update_permanent(s, scion, &%{&1 | token: true, card: scion_card})
      s = lands(s, first, "Island", 1)
      s = s |> to_attacks() |> attack([scion, lions])
      s = if decision(s).kind == :block, do: block(s, []), else: s
      s = pass_until(s, &(&1.step == :declare_blockers and &1.priority == first))
      {ninja, s} = give(s, first, "Ninja of the Deep Hours")
      s = act!(s, {:activate_in_hand, ninja, 0})
      # The Scion's {C} and the Island pay {1}{U} only if the Lions go back.
      assert %{kind: :return_cost, options: [{:return, ^lions}]} = decision(s)
    end

    test "Moon-Circuit Hacker doesn't discard on the turn it entered" do
      {s, first, _} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      s = lands(s, first, "Island", 1)
      s = unblocked(s, bears, first)
      {hacker, s} = give(s, first, "Moon-Circuit Hacker")

      s =
        s |> act!({:activate_in_hand, hacker, 0}) |> act!({:return, bears}) |> pay() |> resolve()

      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :may))
      cards = length(State.hand(s, first))
      s = act!(s, :yes)
      assert length(State.hand(s, first)) == cards + 1
      assert graveyard(s, first) == []
    end

    test "Moon-Circuit Hacker reads the turn it entered, not summoning sickness (400.7)" do
      {s, first, _} = start()
      # Entered this turn but able to attack (as with haste): no discard.
      {hacker, s} = put(s, first, "Moon-Circuit Hacker", entered: s.turn)
      s = s |> unblocked(hacker, first) |> pass_until(&(&1.pending != nil))
      cards = length(State.hand(s, first))
      s = act!(s, :yes)
      assert length(State.hand(s, first)) == cards + 1
      assert graveyard(s, first) == []
    end

    test "Moon-Circuit Hacker that entered on an earlier turn discards" do
      {s, first, _} = start()
      {hacker, s} = put(s, first, "Moon-Circuit Hacker", entered: s.turn - 1)
      s = s |> unblocked(hacker, first) |> pass_until(&(&1.pending != nil))
      s = act!(s, :yes)
      s = act!(s, hd(options(s)))
      assert length(graveyard(s, first)) == 1
    end

    test "Moon-Circuit Hacker gone before its trigger resolves uses the turn it entered" do
      {s, first, _} = start()
      {hacker, s} = put(s, first, "Moon-Circuit Hacker", entered: s.turn)
      s = s |> unblocked(hacker, first) |> pass_until(&(&1.stack != []))
      {_card, s} = State.leave_battlefield(s, State.permanent(s, hacker), :graveyard)
      s = pass_until(s, &(&1.pending != nil))
      cards = length(State.hand(s, first))
      s = act!(s, :yes)
      assert length(State.hand(s, first)) == cards + 1
      assert graveyard(s, first) == ["Moon-Circuit Hacker"]
    end

    test "ninjutsu isn't offered before blockers are declared" do
      {s, first, _} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      s = lands(s, first, "Island", 2)
      {ninja, s} = give(s, first, "Ninja of the Deep Hours")
      s = s |> to_attacks() |> act!({:attack, bears}) |> act!(:done)
      refute {:activate_in_hand, ninja, 0} in options(s)
    end

    test "Oroku Saki is cast with sneak, entering tapped and attacking" do
      {s, first, second} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      s = lands(s, first, "Swamp", 2)
      s = unblocked(s, bears, first)
      {saki, s} = give(s, first, "Oroku Saki, Shredder Rising")
      assert {:cast_with, saki, :sneak} in options(s)
      refute {:cast, saki} in options(s)
      s = act!(s, {:cast_with, saki, :sneak})
      s = s |> act!({:return, bears}) |> pay() |> resolve()
      saki = named(s, "Oroku Saki, Shredder Rising")
      assert saki.tapped and saki.id in s.attackers
      s = finish_combat(s) |> resolve()
      assert life(s, second) == 17
    end
  end

  describe "other costs and targets" do
    test "Mirrorshell Crab's channel counters an ability" do
      {s, first, second} = start()
      {fanatic, s} = put(s, first, "Mogg Fanatic")
      {crab, s} = give(s, second, "Mirrorshell Crab")
      s = lands(s, second, "Island", 3)
      s = main(s, first)
      s = act!(s, {:activate, fanatic, 0})
      s = s |> act!({:target, {:player, second}})
      [ability] = s.stack
      s = act!(s, :pass)
      s = act!(s, {:activate_in_hand, crab, 0})
      s = s |> act!({:target, {:spell, ability.id}}) |> pay() |> resolve()
      assert life(s, second) == 20
    end

    test "Monstrous Emergence deals damage equal to a revealed creature card's power" do
      {s, first, second} = start()
      s = lands(s, first, "Forest", 2)
      {emergence, s} = give(s, first, "Monstrous Emergence")
      {tusker, s} = give(s, first, "Krosan Tusker")
      {troll, s} = put(s, second, "Grizzly Bears", counters: %{p1p1: 3})
      s = s |> main(first) |> act!({:cast, emergence}) |> act!({:target, {:permanent, troll}})
      assert %{kind: :choose_cost} = decision(s)
      refute {:choose, emergence} in options(s)
      s = s |> act!({:choose, tusker}) |> pay() |> resolve()
      refute on_battlefield?(s, troll)
    end

    test "Tethmos High Priest returns a creature card with mana value 2 or less" do
      {s, first, _} = start()
      {priest, s} = put(s, first, "Tethmos High Priest")
      {bears, s} = bury(s, first, "Grizzly Bears")
      {_, s} = bury(s, first, "Mulldrifter")
      s = lands(s, first, "Forest", 1)
      {growth, s} = give(s, first, "Giant Growth")
      s = s |> main(first) |> cast(growth, [{:permanent, priest}])
      assert %{kind: :target, options: [{:target, {:card, ^bears}}]} = decision(s)
      s = s |> act!({:target, {:card, bears}}) |> resolve()
      assert named(s, "Grizzly Bears")
    end
  end
end
