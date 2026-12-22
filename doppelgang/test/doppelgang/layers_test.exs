defmodule Doppelgang.LayersTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Characteristics, Object, State}

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp o(s, id), do: State.permanent(s, id)
  defp pt(s, id), do: Characteristics.power_toughness(s, o(s, id))

  describe "losing abilities and base power and toughness (613.1f, 613.4b)" do
    test "Unable to Scream: a 0/2 Toy artifact creature with no abilities; counters still count" do
      {s, first, second} = start()
      {boa, s} = put(s, second, "River Boa", counters: %{p1p1: 1})
      {_aura, s} = put(s, first, "Unable to Scream", attached_to: boa)
      boa_o = o(s, boa)
      assert pt(s, boa) == {1, 3}
      # Only what the Aura itself says of the creature, which isn't an ability.
      assert Characteristics.keywords(s, boa_o) == [:cant_turn_face_up]
      assert Characteristics.abilities(s, boa_o) == []
      assert :artifact in Characteristics.types(s, boa_o)
      assert :creature in Characteristics.types(s, boa_o)
      assert :toy in Characteristics.subtypes(s, boa_o)
    end

    test "abilities gained before the Aura are lost; those gained after it apply (613.7)" do
      {s, first, second} = start()
      {angel, s} = put(s, second, "Serra Angel")
      s = State.add_effect(s, angel, %{keywords: [:lifelink]})
      {_aura, s} = put(s, first, "Unable to Scream", attached_to: angel)
      assert Characteristics.keywords(s, o(s, angel)) == [:cant_turn_face_up]
      s = State.add_effect(s, angel, %{keywords: [:haste]})
      assert Characteristics.keywords(s, o(s, angel)) == [:cant_turn_face_up, :haste]
    end

    test "a trample counter put on after the Aura gives trample; one put on before doesn't" do
      {s, first, second} = start()
      {boa, s} = put(s, second, "River Boa", counters: %{trample: 1})
      {_aura, s} = put(s, first, "Unable to Scream", attached_to: boa)
      refute Characteristics.has?(s, o(s, boa), :trample)

      # Champion of Dusan's renew, from the graveyard: a +1/+1 counter and a trample counter.
      champion = %Object{
        id: s.next_id,
        card: Card.get("Champion of Dusan"),
        owner: second,
        controller: second
      }

      s = %{s | next_id: s.next_id + 1}
      s = State.update_player(s, second, &%{&1 | graveyard: [champion]})
      {bears, s} = put(s, second, "Grizzly Bears")
      {_aura, s} = put(s, first, "Unable to Scream", attached_to: bears)
      s = s |> lands(second, "Forest", 2) |> pass_until(at(2, :main1))

      s =
        s
        |> act!({:activate_in_graveyard, champion.id, 0})
        |> act!({:target, {:permanent, bears}})

      s = s |> pay() |> resolve()
      assert o(s, bears).counters == %{p1p1: 1, trample: 1}
      assert Characteristics.has?(s, o(s, bears), :trample)
    end

    test "Witness Protection: a green and white 1/1 Citizen, and its static abilities are gone" do
      {s, first, second} = start()
      {bear, s} = put(s, second, "Werebear")
      plains = %Object{id: 9000, card: Card.get("Plains"), owner: second, controller: second}
      s = State.update_player(s, second, &%{&1 | graveyard: List.duplicate(plains, 7)})
      assert pt(s, bear) == {4, 4}
      {_aura, s} = put(s, first, "Witness Protection", attached_to: bear)
      assert pt(s, bear) == {1, 1}
      assert Characteristics.colours(s, o(s, bear)) == [:G, :W]
      assert Characteristics.subtypes(s, o(s, bear)) == [:citizen]
      assert Characteristics.abilities(s, o(s, bear)) == []
    end

    test "Clawing Torment: -1/-1 and can't block on a creature; its controller loses life each upkeep" do
      {s, first, second} = start()
      {bears, s} = put(s, second, "Grizzly Bears")
      {_aura, s} = put(s, first, "Clawing Torment", attached_to: bears)
      assert pt(s, bears) == {1, 1}
      assert Characteristics.has?(s, o(s, bears), :cant_block)
      s = pass_until(s, at(2, :draw))
      assert life(s, second) == 19 and life(s, first) == 20
    end
  end

  describe "becoming a creature (613.1d)" do
    test "Guardian Idol becomes a 2/2 Golem artifact creature until end of turn" do
      {s, first, _} = start()
      {idol, s} = put(s, first, "Guardian Idol")
      s = lands(s, first, "Plains", 2) |> main(first)
      refute Characteristics.creature?(s, o(s, idol))
      s = s |> act!({:activate, idol, 1}) |> pay() |> resolve()
      assert Characteristics.creature?(s, o(s, idol))
      assert pt(s, idol) == {2, 2}
      assert idol in Enum.map(State.creatures(s, first), & &1.id)
      s = pass_until(s, at(2, :upkeep))
      refute Characteristics.creature?(s, o(s, idol))
    end

    test "Bogardan Dragonheart becomes a 4/4 Dragon with flying and haste" do
      {s, first, _} = start()
      {heart, s} = put(s, first, "Bogardan Dragonheart")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = main(s, first)
      s = s |> act!({:activate, heart, 0}) |> act!({:sacrifice, bears}) |> resolve()
      heart_o = o(s, heart)
      assert pt(s, heart) == {4, 4}
      assert Characteristics.subtypes(s, heart_o) == [:dragon]

      assert Characteristics.has?(s, heart_o, :flying) and
               Characteristics.has?(s, heart_o, :haste)
    end

    test "crew: Renegade Freighter becomes a creature by tapping creatures with power 2 or more" do
      {s, first, _} = start()
      {freighter, s} = put(s, first, "Renegade Freighter")
      {elf, s} = put(s, first, "Frenzied Goblin")
      s = main(s, first)
      refute Enum.any?(options(s), &match?({:activate, ^freighter, _}, &1))
      # 702.122: a creature that came under its control this turn can crew.
      {goblin, s} = put(s, first, "Grizzly Bears", summoning_sick: true)
      assert {:activate, freighter, 0} in options(s)
      s = s |> act!({:activate, freighter, 0})
      assert decision(s).kind == :tap_cost
      s = act!(s, {:tap, elf})
      assert decision(s).kind == :tap_cost
      s = s |> act!({:tap, goblin}) |> resolve()
      assert Characteristics.creature?(s, o(s, freighter))
      assert o(s, elf).tapped and o(s, goblin).tapped
    end

    test "station: charge counters equal to the tapped creature's power; at 7+ a flying creature" do
      {s, first, _} = start()
      {ship, s} = put(s, first, "Pinnacle Kill-Ship")
      {crash, s} = put(s, first, "Crash of Rhino Beetles")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = main(s, first)
      s = s |> act!({:activate, ship, 0}) |> act!({:tap, crash}) |> resolve()
      assert o(s, ship).counters == %{charge: 5}
      refute Characteristics.creature?(s, o(s, ship))
      s = State.update_permanent(s, crash, &%{&1 | tapped: false})
      s = s |> act!({:activate, ship, 0}) |> act!({:tap, bears}) |> resolve()
      assert Characteristics.creature?(s, o(s, ship))
      assert Characteristics.has?(s, o(s, ship), :flying)
    end

    test "Pinnacle Kill-Ship's enters ability: up to one target, so it may have none" do
      {s, first, second} = start()
      s = lands(s, first, "Plains", 7)
      {bears, s} = put(s, second, "Grizzly Bears")
      {ship, s} = give(s, first, "Pinnacle Kill-Ship")
      s = s |> main(first) |> cast(ship) |> resolve()
      assert :no_target in options(s)
      s = s |> act!(:no_target) |> resolve()
      assert on_battlefield?(s, bears) and s.stack == []

      {s, first, second} = start()
      s = lands(s, first, "Plains", 7)
      {bears, s} = put(s, second, "Grizzly Bears")
      {ship, s} = give(s, first, "Pinnacle Kill-Ship")
      s = s |> main(first) |> cast(ship) |> resolve()
      s = s |> act!({:target, {:permanent, bears}}) |> resolve()
      refute on_battlefield?(s, bears)
    end

    test "with no creature to target, it goes on the stack with none" do
      {s, first, _} = start()
      s = lands(s, first, "Plains", 7)
      {ship, s} = give(s, first, "Pinnacle Kill-Ship")
      s = s |> main(first) |> cast(ship) |> resolve()
      assert s.stack == [] and decision(s).kind == :priority
    end
  end

  describe "control and duration" do
    test "Wrangle: control until end of turn, untapped with haste, then it goes back" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 2)
      {bears, s} = put(s, second, "Grizzly Bears", tapped: true)
      {wrangle, s} = give(s, first, "Wrangle")
      s = s |> main(first) |> cast(wrangle, [{:permanent, bears}]) |> resolve()
      bears_o = o(s, bears)
      assert bears_o.controller == first and not bears_o.tapped
      assert Characteristics.has?(s, bears_o, :haste)
      s = pass_until(s, at(2, :upkeep))
      assert o(s, bears).controller == second
    end

    test "detain: until its controller's next turn, it can't attack or block or use abilities" do
      {s, first, second} = start()
      s = lands(s, first, "Plains", 2) |> lands(first, "Island", 1)
      {boa, s} = put(s, second, "River Boa")
      {knight, s} = give(s, first, "Lyev Skyknight")
      s = s |> main(first) |> cast(knight) |> resolve()
      s = s |> act!({:target, {:permanent, boa}}) |> resolve()
      assert Characteristics.has?(s, o(s, boa), :cant_attack)
      s = pass_until(s, at(2, :main1))
      assert Characteristics.has?(s, o(s, boa), :cant_attack)
      s = pass_until(s, at(3, :upkeep))
      refute Characteristics.has?(s, o(s, boa), :cant_attack)
    end

    test "Weakstone's Subjugation: pay {3} to tap it; it doesn't untap" do
      {s, first, second} = start()
      s = lands(s, first, "Island", 4)
      {bears, s} = put(s, second, "Grizzly Bears")
      {aura, s} = give(s, first, "Weakstone's Subjugation")
      s = s |> main(first) |> cast(aura, [{:permanent, bears}]) |> resolve() |> resolve()
      assert %{kind: :may, context: %{action: [{:pay_mana, _}]}} = decision(s)
      s = pay_may(s) |> resolve()
      assert o(s, bears).tapped
      s = pass_until(s, at(2, :main1))
      assert o(s, bears).tapped
    end

    test "Leonin Bola gives '{T}, Unattach: tap target creature'" do
      {s, first, second} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      {bola, s} = put(s, first, "Leonin Bola", attached_to: bears)
      {theirs, s} = put(s, second, "Grizzly Bears")
      s = main(s, first)
      [index] = for {:activate, ^bears, i} <- options(s), do: i

      s =
        s |> act!({:activate, bears, index}) |> act!({:target, {:permanent, theirs}}) |> resolve()

      assert o(s, theirs).tapped and o(s, bears).tapped
      assert o(s, bola).attached_to == nil
    end

    test "Dog Umbra: umbra armor saves its controller's creature; on an opponent's, it can't attack" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 1)
      {bears, s} = put(s, first, "Grizzly Bears")
      {umbra, s} = put(s, first, "Dog Umbra", attached_to: bears)
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> main(first) |> cast(bolt, [{:permanent, bears}]) |> resolve()
      assert on_battlefield?(s, bears) and o(s, bears).damage == 0
      refute on_battlefield?(s, umbra)

      {theirs, s} = put(s, second, "Grizzly Bears")
      {_umbra, s} = put(s, first, "Dog Umbra", attached_to: theirs)
      assert Characteristics.has?(s, o(s, theirs), :cant_attack)
    end

    test "Greatsword of Tyr: a counter on the attacker and tap up to one of the defender's creatures" do
      {s, first, second} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      {_sword, s} = put(s, first, "Greatsword of Tyr", attached_to: bears)
      {theirs, s} = put(s, second, "Grizzly Bears")
      s = s |> to_attacks() |> act!({:attack, bears}) |> act!(:done)
      assert :no_target in options(s)
      s = s |> act!({:target, {:permanent, theirs}}) |> resolve()
      assert o(s, bears).counters == %{p1p1: 1}
      assert o(s, theirs).tapped
    end
  end

  defp pay_may(s) do
    case decision(s).kind do
      :may -> s |> act!(:yes) |> pay_may()
      :pay -> s |> act!(hd(options(s))) |> pay_may()
      _ -> s
    end
  end
end
