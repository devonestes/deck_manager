defmodule Doppelgang.AttachmentsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, State}

  defp size(s, id) do
    o = State.permanent(s, id)
    {Characteristics.power(s, o), Characteristics.toughness(s, o)}
  end

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp named(s, name), do: Enum.find(s.battlefield, &(&1.card.name == name))

  defp rules_choice(s) do
    decision = decision(s)
    view = Doppelgang.view(s, decision.player)
    rules = Doppelgang.Agents.Rules
    {action, _} = rules.choose(view, decision, rules.init(decision.player, []))
    action
  end

  describe "Equipment (301.5)" do
    test "Bonesplitter is equipped as a sorcery, and stays when its creature dies (704.5n)" do
      {s, first, second} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      s = lands(s, first, "Mountain", 2)
      {splitter, s} = give(s, first, "Bonesplitter")
      s = s |> main(first) |> cast(splitter) |> resolve()
      splitter = named(s, "Bonesplitter").id
      s = s |> act!({:activate, splitter, 0}) |> act!({:target, {:permanent, bears}}) |> pay()
      s = resolve(s)
      assert State.permanent(s, splitter).attached_to == bears
      assert size(s, bears) == {4, 2}

      s = s |> State.update_permanent(bears, &%{&1 | damage: 2}) |> act!(:pass)
      refute on_battlefield?(s, bears)
      assert State.permanent(s, splitter).attached_to == nil
      _ = second
    end

    test "equip isn't offered outside its controller's main phase with an empty stack" do
      {s, first, second} = start()
      {_bears, s} = put(s, first, "Grizzly Bears")
      {splitter, s} = put(s, first, "Bonesplitter")
      s = lands(s, first, "Mountain", 1)
      s = pass_until(s, &(&1.turn == 2 and &1.priority == first))
      refute {:activate, splitter, 0} in options(s)
      _ = second
    end

    test "living weapon makes a 0/0 Germ wearing the Equipment (702.92)" do
      {s, first, _} = start()
      s = lands(s, first, "Swamp", 1)
      {husk, s} = give(s, first, "Flayer Husk")
      s = s |> main(first) |> cast(husk) |> resolve() |> resolve()
      germ = named(s, "Phyrexian Germ")
      assert named(s, "Flayer Husk").attached_to == germ.id
      assert size(s, germ.id) == {1, 1}
    end

    test "Ancestral Blade makes a Soldier and attaches to it" do
      {s, first, _} = start()
      s = lands(s, first, "Plains", 2)
      {blade, s} = give(s, first, "Ancestral Blade")
      s = s |> main(first) |> cast(blade) |> resolve() |> resolve()
      soldier = named(s, "Soldier")
      assert named(s, "Ancestral Blade").attached_to == soldier.id
      assert size(s, soldier.id) == {2, 2}
    end
  end

  describe "Auras (303.4)" do
    test "Gift of Orzhova enters attached to its target; it goes when the creature does (704.5m)" do
      {s, first, second} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      s = lands(s, first, "Plains", 2) |> lands(first, "Swamp", 2)
      {gift, s} = give(s, first, "Gift of Orzhova")
      s = s |> main(first) |> cast(gift, [{:permanent, bears}]) |> resolve()
      assert named(s, "Gift of Orzhova").attached_to == bears
      assert size(s, bears) == {3, 3}
      assert Characteristics.has?(s, State.permanent(s, bears), :flying)

      s = s |> State.update_permanent(bears, &%{&1 | damage: 3}) |> act!(:pass)
      assert "Gift of Orzhova" in graveyard(s, first)
      _ = second
    end

    test "an Aura spell whose target is gone doesn't resolve (608.3b)" do
      {s, first, _} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      s = lands(s, first, "Plains", 2) |> lands(first, "Swamp", 2)
      {gift, s} = give(s, first, "Gift of Orzhova")
      s = s |> main(first) |> cast(gift, [{:permanent, bears}])
      {_, s} = State.leave_battlefield(s, State.permanent(s, bears), :graveyard)
      s = resolve(s)
      assert "Gift of Orzhova" in graveyard(s, first)
    end

    test "Faith's Fetters: the creature can't attack or block, and its owner's opponent gains 4" do
      {s, first, second} = start()
      {bears, s} = put(s, second, "Grizzly Bears")
      s = lands(s, first, "Plains", 4)
      {fetters, s} = give(s, first, "Faith's Fetters")
      s = s |> main(first) |> cast(fetters, [{:permanent, bears}]) |> resolve() |> resolve()
      assert life(s, first) == 24
      s = pass_until(s, &(&1.turn == 2 and &1.step == :declare_attackers))
      refute Enum.any?(options(s), &match?({:attack, ^bears}, &1))
    end

    test "Petrify stops a permanent's mana abilities too" do
      {s, first, second} = start()
      {stone, s} = put(s, second, "Mind Stone")
      s = lands(s, first, "Plains", 2)
      {petrify, s} = give(s, first, "Petrify")
      s = s |> main(first) |> cast(petrify, [{:permanent, stone}]) |> resolve()
      refute Enum.any?(Doppelgang.Mana.sources(s, second), &(elem(&1, 0) == stone))
    end

    test "Forced Adaptation puts a counter on the enchanted creature each upkeep" do
      {s, first, _} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      s = lands(s, first, "Forest", 1)
      {adaptation, s} = give(s, first, "Forced Adaptation")
      s = s |> main(first) |> cast(adaptation, [{:permanent, bears}]) |> resolve()
      s = pass_until(s, &(&1.turn == 3 and &1.step == :draw))
      assert State.permanent(s, bears).counters == %{p1p1: 1}
    end
  end

  describe "the rule-based agent" do
    test "casts Faith's Fetters on the opponent's best creature, and equips Bonesplitter" do
      {s, first, second} = start()
      {_bears, s} = put(s, second, "Grizzly Bears")
      {ogre, s} = put(s, second, "Serra Angel")
      {mine, s} = put(s, first, "Grizzly Bears")
      {splitter, s} = put(s, first, "Bonesplitter")
      s = lands(s, first, "Plains", 5)
      {fetters, s} = give(s, first, "Faith's Fetters")

      s =
        s
        |> main(first)
        |> State.update_player(
          first,
          &%{&1 | hand: [Enum.find(&1.hand, fn o -> o.id == fetters end)]}
        )

      assert rules_choice(s) == {:cast, fetters}
      s = act!(s, {:cast, fetters})
      assert rules_choice(s) == {:target, {:permanent, ogre}}
      s = s |> act!({:target, {:permanent, ogre}}) |> pay() |> resolve() |> resolve()
      assert rules_choice(s) == {:activate, splitter, 0}
      s = act!(s, {:activate, splitter, 0})
      assert rules_choice(s) == {:target, {:permanent, mine}}
    end
  end
end
