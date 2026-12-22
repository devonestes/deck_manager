defmodule Doppelgang.CountersTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Characteristics, Object, State}

  # Seven Plains to draw, then these on top of the library.
  defp start_with(top) do
    deck = List.duplicate("Plains", 7) ++ top ++ List.duplicate("Plains", 20)
    start([deck, deck])
  end

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp ready(card, lands, top \\ []) do
    {s, first, second} = start_with(top)
    s = Enum.reduce(lands, s, fn {name, n}, s -> lands(s, first, name, n) end)
    {id, s} = give(s, first, card)
    {main(s, first), first, second, id}
  end

  defp cast_and_resolve(s, id), do: s |> cast(id) |> act!(:pass) |> act!(:pass)

  defp bury(s, p, name) do
    object = %Object{id: s.next_id, card: Card.get(name), owner: p, controller: p}
    s = State.update_player(s, p, &%{&1 | graveyard: [object | &1.graveyard]})
    {object.id, %{s | next_id: s.next_id + 1}}
  end

  defp counters(s, id), do: State.permanent(s, id).counters
  defp named(s, name), do: for(o <- s.battlefield, o.card.name == name, do: o)
  defp names(s, p, zone), do: for(o <- Map.fetch!(State.player(s, p), zone), do: o.card.name)

  describe "up to N targets (601.2c)" do
    test "support 2: up to two other creatures, any of which may be left out" do
      {s, first, _, auxiliary} = ready("Aerie Auxiliary", [{"Plains", 4}])
      {bears, s} = put(s, first, "Grizzly Bears")
      {elves, s} = put(s, first, "Llanowar Elves")
      s = cast_and_resolve(s, auxiliary)
      # Not itself ("other"); the choice of none is offered too.
      assert options(s) == [
               {:target, {:permanent, bears}},
               {:target, {:permanent, elves}},
               :no_target
             ]

      s = act!(s, {:target, {:permanent, bears}})
      # The same creature isn't offered twice.
      assert options(s) == [{:target, {:permanent, elves}}, :no_target]
      s = s |> act!(:no_target) |> resolve()
      assert counters(s, bears) == %{p1p1: 1}
      assert counters(s, elves) == %{}
    end

    test "with no creature to choose the ability still resolves" do
      {s, first, _, auxiliary} = ready("Aerie Auxiliary", [{"Plains", 4}])
      s = cast_and_resolve(s, auxiliary)
      assert [%{ability: %{}, targets: [nil, nil]}] = s.stack
      s = resolve(s)
      assert s.stack == [] and s.priority == first
    end

    test "Cryogen Relic: a stun counter on up to one tapped creature; draws as it leaves" do
      {s, first, second} = start()
      s = lands(s, first, "Island", 2)
      {relic, s} = put(s, first, "Cryogen Relic")
      {bears, s} = put(s, second, "Grizzly Bears", tapped: true)
      {_elves, s} = put(s, second, "Llanowar Elves")
      s = pass_until(s, at(1, :main1))
      hand = length(State.hand(s, first))
      s = s |> act!({:activate, relic, 0})
      assert options(s) == [{:target, {:permanent, bears}}, :no_target]
      s = s |> act!({:target, {:permanent, bears}}) |> pay() |> resolve()
      assert counters(s, bears) == %{stun: 1}
      # Sacrificed: "when this artifact leaves the battlefield, draw a card".
      s = resolve(s)
      assert length(State.hand(s, first)) == hand + 1
    end
  end

  describe "amass (701.47)" do
    test "makes a 0/0 Army with the counters, then adds to it and its subtypes" do
      {s, first, second, flunkies} = ready("Goblin-town Flunkies", [{"Mountain", 2}])
      s = s |> cast_and_resolve(flunkies) |> resolve()
      [army] = named(s, "Goblin Army")
      assert army.token and army.counters == %{p1p1: 1}
      assert Characteristics.power(s, army) == 1

      {initiate, s} = put(s, first, "Grim Initiate")
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = lands(s, second, "Mountain", 1)
      s = s |> act!(:pass) |> act!({:cast, bolt}) |> act!({:target, {:permanent, initiate}})
      s = s |> pay() |> resolve() |> resolve()
      [army] = named(s, "Goblin Army")
      assert army.counters == %{p1p1: 2}
      assert :zombie in army.card.subtypes and :goblin in army.card.subtypes
    end
  end

  describe "explore (701.44)" do
    test "a land goes to the hand; anything else gives a counter and may go to the graveyard" do
      {s, first, _, bolt} = ready("Lightning Bolt", [{"Mountain", 1}], ["Forest"])
      {guidewing, s} = put(s, first, "Miner's Guidewing")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> cast(bolt, [{:permanent, guidewing}]) |> act!(:pass) |> act!(:pass)
      s = s |> act!({:target, {:permanent, bears}}) |> resolve()
      assert hd(names(s, first, :hand)) == "Forest"
      assert counters(s, bears) == %{}

      {s, first, _, bolt} = ready("Lightning Bolt", [{"Mountain", 1}], ["Serra Angel"])
      {guidewing, s} = put(s, first, "Miner's Guidewing")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> cast(bolt, [{:permanent, guidewing}]) |> act!(:pass) |> act!(:pass)
      s = s |> act!({:target, {:permanent, bears}}) |> resolve()
      assert %{kind: :explore, options: [:keep, :graveyard]} = decision(s)
      s = act!(s, :graveyard)
      assert counters(s, bears) == %{p1p1: 1}
      assert "Serra Angel" in names(s, first, :graveyard)
    end
  end

  describe "endure" do
    test "counters on it, or a Spirit token" do
      {s, _, _, guard} = ready("Fortress Kin-Guard", [{"Plains", 2}])
      s = s |> cast_and_resolve(guard) |> act!(:pass) |> act!(:pass)
      assert %{kind: :endure, options: [:counters, :token]} = decision(s)
      [kin_guard] = named(s, "Fortress Kin-Guard")
      s = act!(s, :counters)
      assert counters(s, kin_guard.id) == %{p1p1: 1}

      {s, _, _, guard} = ready("Fortress Kin-Guard", [{"Plains", 2}])
      s = s |> cast_and_resolve(guard) |> act!(:pass) |> act!(:pass) |> act!(:token)
      assert [%{token: true} = spirit] = named(s, "Spirit 1/1")
      assert Characteristics.power(s, spirit) == 1 and Card.colours(spirit.card) == [:W]
    end
  end

  describe "proliferate (701.27)" do
    test "enrage: dealt damage, it proliferates the permanents and players chosen" do
      {s, first, second, bolt} = ready("Lightning Bolt", [{"Mountain", 1}])
      {dino, s} = put(s, first, "Urban Daggertooth")
      {bears, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 1, stun: 1})
      {elves, s} = put(s, second, "Llanowar Elves", counters: %{p1p1: 1})
      s = State.update_player(s, first, &%{&1 | energy: 2})
      s = s |> cast(bolt, [{:permanent, dino}]) |> resolve()
      assert %{kind: :proliferate} = decision(s)

      assert options(s) == [
               {:proliferate, {:permanent, bears}},
               {:proliferate, {:permanent, elves}},
               {:proliferate, {:player, first}},
               :done
             ]

      s = s |> act!({:proliferate, {:permanent, bears}}) |> act!({:proliferate, {:player, first}})
      s = act!(s, :done)
      assert counters(s, bears) == %{p1p1: 2, stun: 2}
      assert counters(s, elves) == %{p1p1: 1}
      assert State.player(s, first).energy == 3
    end

    test "Contagious Vorrac proliferates only if it took no land" do
      top = ["Forest", "Serra Angel", "Grizzly Bears", "Island"]
      {s, first, _, vorrac} = ready("Contagious Vorrac", [{"Forest", 3}], top)
      {_bears, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 1})
      s = s |> cast_and_resolve(vorrac) |> act!(:pass) |> act!(:pass)
      forest = Enum.find(decision(s).context.cards, &(&1.card.name == "Forest"))
      s = act!(s, {:take, [forest.id]})
      assert s.stack == [] and s.pending == nil

      {s, first, _, vorrac} = ready("Contagious Vorrac", [{"Forest", 3}], top)
      {bears, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 1})
      s = s |> cast_and_resolve(vorrac) |> act!(:pass) |> act!(:pass) |> act!({:take, []})
      assert %{kind: :proliferate} = decision(s)
      s = s |> act!({:proliferate, {:permanent, bears}})
      assert counters(s, bears) == %{p1p1: 2}
    end
  end

  describe "entwine (702.42)" do
    test "paying the entwine cost chooses every mode" do
      {s, first, _, potential} = ready("Unbounded Potential", [{"Plains", 6}])
      {bears, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 1})
      s = act!(s, {:cast, potential})
      assert %{kind: :entwine} = decision(s)
      # The second "up to" target has nothing left to choose, so it's left out.
      s = s |> act!(:entwine) |> act!({:target, {:permanent, bears}})
      s = s |> pay() |> resolve()
      s = act!(s, {:proliferate, {:permanent, bears}})
      assert counters(s, bears) == %{p1p1: 3}
      assert State.player(s, first).mana == %{}
    end

    test "without enough mana there's no entwine choice" do
      {s, _, _, potential} = ready("Unbounded Potential", [{"Plains", 2}])
      s = act!(s, {:cast, potential})
      assert %{kind: :choose_modes} = decision(s)
    end
  end

  describe "counters put on a creature" do
    test "Basking Broodscale: adapting puts counters on it, so it may make a Spawn" do
      {s, first, _} = start()
      s = lands(s, first, "Forest", 2)
      {broodscale, s} = put(s, first, "Basking Broodscale")
      s = pass_until(s, at(1, :main1))
      s = s |> act!({:activate, broodscale, 0}) |> pay() |> resolve() |> resolve()
      assert %{kind: :may} = decision(s)
      s = act!(s, :yes)
      assert [_] = named(s, "Eldrazi Spawn")
    end

    test "Evolution Witness returns a permanent card when counters are put on it" do
      {s, first, _} = start()
      s = lands(s, first, "Forest", 2)
      {witness, s} = put(s, first, "Evolution Witness")
      {bears, s} = bury(s, first, "Grizzly Bears")
      {_bolt, s} = bury(s, first, "Lightning Bolt")
      s = pass_until(s, at(1, :main1))
      s = s |> act!({:activate, witness, 0}) |> pay() |> resolve()
      assert options(s) == [{:target, {:card, bears}}]
      s = s |> act!({:target, {:card, bears}}) |> resolve()
      assert "Grizzly Bears" in names(s, first, :hand)
    end

    test "Expanding Ooze can only target a modified creature (700.9)" do
      {s, first, _} = start()
      {ooze, s} = put(s, first, "Expanding Ooze")
      {_bears, s} = put(s, first, "Grizzly Bears")
      {elves, s} = put(s, first, "Llanowar Elves", counters: %{p1p1: 1})
      s = s |> to_attacks() |> act!({:attack, ooze}) |> act!(:done)
      assert options(s) == [{:target, {:permanent, elves}}]
    end
  end

  describe "abilities from the hand and graveyard" do
    test "scavenge: counters equal to the card's power, as a sorcery (702.97)" do
      {s, first, _} = start()
      s = lands(s, first, "Forest", 3) |> lands(first, "Swamp", 2)
      {mangler, s} = bury(s, first, "Dreg Mangler")
      {bears, s} = put(s, first, "Grizzly Bears")
      assert {:activate_in_graveyard, mangler, 0} not in options(s)
      s = pass_until(s, at(1, :main1))
      s = s |> act!({:activate_in_graveyard, mangler, 0}) |> act!({:target, {:permanent, bears}})
      s = s |> pay() |> resolve()
      assert counters(s, bears) == %{p1p1: 3}
      assert names(s, first, :exile) == ["Dreg Mangler"]
    end

    test "reinforce: discard it for counters, at instant speed (702.77)" do
      {s, first, _} = start()
      s = lands(s, first, "Forest", 2)
      {krushok, s} = give(s, first, "Bannerhide Krushok")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = pass_until(s, at(1, :upkeep))
      s = s |> act!({:activate_in_hand, krushok, 0}) |> act!({:target, {:permanent, bears}})
      s = s |> pay() |> resolve()
      assert counters(s, bears) == %{p1p1: 2}
      assert "Bannerhide Krushok" in names(s, first, :graveyard)
    end

    test "renew: a trample counter gives trample (122.1b)" do
      {s, first, _} = start()
      s = lands(s, first, "Forest", 2)
      {champion, s} = bury(s, first, "Champion of Dusan")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = pass_until(s, at(1, :main1))
      s = s |> act!({:activate_in_graveyard, champion, 0}) |> act!({:target, {:permanent, bears}})
      s = s |> pay() |> resolve()
      assert counters(s, bears) == %{p1p1: 1, trample: 1}
      assert Characteristics.has?(s, State.permanent(s, bears), :trample)
    end
  end

  describe "tokens that attack and leave" do
    test "mobilize: a tapped and attacking Warrior, sacrificed at the next end step" do
      {s, first, second} = start()
      {brigade, s} = put(s, first, "Shock Brigade")
      s = s |> to_attacks() |> act!({:attack, brigade}) |> act!(:done) |> resolve()
      [warrior] = named(s, "Warrior")
      assert warrior.tapped and warrior.id in s.attackers
      s = pass_until(s, &(&1.step == :combat_damage))
      s = finish_combat(s)
      assert life(s, second) == 20 - 1 - 1
      s = pass_until(s, &(&1.step == :end and &1.stack != []))
      s = resolve(s)
      assert named(s, "Warrior") == []
    end

    test "Diregraf Horde: decayed Zombies, and the reflexive trigger exiles graveyard cards" do
      {s, first, second, horde} = ready("Diregraf Horde", [{"Swamp", 5}])
      {angel, s} = bury(s, second, "Serra Angel")
      {bears, s} = bury(s, first, "Grizzly Bears")
      s = s |> cast_and_resolve(horde) |> act!(:pass) |> act!(:pass)
      zombies = named(s, "Zombie 2/2")
      assert length(zombies) == 2
      # "When you do": the reflexive ability goes on the stack, choosing its targets.
      assert %{kind: :target} = decision(s)
      s = s |> act!({:target, {:card, angel}}) |> act!({:target, {:card, bears}}) |> resolve()
      assert names(s, second, :exile) == ["Serra Angel"]
      assert names(s, first, :exile) == ["Grizzly Bears"]
    end

    test "decayed: can't block; sacrificed at end of combat after attacking (702.147)" do
      {s, first, second} = start()
      {zombie, s} = put(s, first, "Grizzly Bears")

      s = %{
        s
        | battlefield: Enum.map(s.battlefield, &if(&1.id == zombie, do: decay(&1), else: &1))
      }

      {attacker, s} = put(s, second, "Grizzly Bears")
      blocker = State.permanent(s, zombie)
      refute Doppelgang.Combat.can_block?(s, blocker, State.permanent(s, attacker))
      s = s |> to_attacks() |> act!({:attack, zombie}) |> act!(:done) |> resolve()
      s = pass_until(s, &(&1.step == :end_of_combat and &1.stack != []))
      s = resolve(s)
      refute on_battlefield?(s, zombie)
    end
  end

  defp decay(o),
    do: %{
      o
      | token: true,
        card: %{Card.token("Zombie 2/2") | name: "Zombie 2/2"}
    }

  describe "trigger conditions" do
    test "when you cast this spell: the spell itself triggers, even if it's countered" do
      {s, _, _, repurposer} = ready("Eldrazi Repurposer", [{"Forest", 3}])
      s = cast(s, repurposer)
      assert [%{ability: %{}}, %{card: %{name: "Eldrazi Repurposer"}}] = s.stack
      s = act!(s, :pass) |> act!(:pass)
      assert [_] = named(s, "Eldrazi Spawn")
    end

    test "Writhing Chrysalis grows when another Eldrazi is sacrificed" do
      {s, first, _} = start()
      {chrysalis, s} = put(s, first, "Writhing Chrysalis")
      {spawn, s} = put(s, first, "Plains")
      s = Doppelgang.State.put_battlefield(s, Enum.map(s.battlefield, &spawnify(&1, spawn)))
      s = pass_until(s, at(1, :main1))
      # 117.3c: after activating any ability, a mana ability too, the player receives priority,
      # and what triggered goes on the stack (603.3).
      s = act!(s, {:activate, spawn, 0})
      assert [%{ability: %{}}] = s.stack
      assert decision(s).player == first
      s = resolve(s)
      assert counters(s, chrysalis) == %{p1p1: 1}
    end

    test "Snarling Gorehound sees only creatures with power 2 or less" do
      {s, first, _} = start()
      s = lands(s, first, "Plains", 7)
      {_gorehound, s} = put(s, first, "Snarling Gorehound")
      {angel, s} = give(s, first, "Serra Angel")
      {bears, s} = give(s, first, "Doomed Traveler")
      s = main(s, first)
      s = s |> cast_and_resolve(angel)
      assert s.stack == []
      s = cast_and_resolve(s, bears)
      assert [%{ability: %{}}] = s.stack
    end

    test "Wary Farmer surveils at its end step only if another creature entered" do
      {s, first, _} = start()
      s = lands(s, first, "Forest", 2)
      {_farmer, s} = put(s, first, "Wary Farmer")
      s = pass_until(s, &(&1.turn == 1 and &1.step == :end))
      assert s.stack == []

      {s, first, _} = start()
      s = lands(s, first, "Forest", 2)
      {_farmer, s} = put(s, first, "Wary Farmer")
      {bears, s} = give(s, first, "Grizzly Bears")
      s = s |> main(first) |> cast_and_resolve(bears)
      s = pass_until(s, &(&1.turn == 1 and &1.step == :end))
      assert [%{ability: %{condition: {:happened, [{:enters, _, _}], 1}}}] = s.stack
    end

    test "exploit: sacrificing a creature triggers the exploit ability (702.110)" do
      {s, first, second, curator} = ready("Loathsome Curator", [{"Swamp", 5}])
      {bears, s} = put(s, first, "Grizzly Bears")
      {elves, s} = put(s, second, "Llanowar Elves")
      {_angel, s} = put(s, second, "Serra Angel")
      s = s |> cast_and_resolve(curator) |> act!(:pass) |> act!(:pass)
      assert %{kind: :exploit} = decision(s)
      s = act!(s, {:sacrifice, bears})
      # Only a creature it doesn't control with mana value 3 or less.
      assert options(s) == [{:target, {:permanent, elves}}]
      s = s |> act!({:target, {:permanent, elves}}) |> resolve()
      refute on_battlefield?(s, elves)
    end
  end

  defp spawnify(%{id: id} = o, id),
    do: %{o | token: true, card: %{Card.token("Eldrazi Spawn") | name: "Eldrazi Spawn"}}

  defp spawnify(o, _id), do: o

  describe "graveyards" do
    test "Pulse of Murasa returns a creature or land card from any graveyard to its owner" do
      {s, first, second, pulse} = ready("Pulse of Murasa", [{"Forest", 3}])
      {angel, s} = bury(s, second, "Serra Angel")
      {_bolt, s} = bury(s, first, "Lightning Bolt")
      s = act!(s, {:cast, pulse})
      assert options(s) == [{:target, {:card, angel}}]
      s = s |> act!({:target, {:card, angel}}) |> pay() |> resolve()
      assert "Serra Angel" in names(s, second, :hand)
      assert life(s, first) == 26
    end
  end
end
