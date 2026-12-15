defmodule Doppelgang.RegenerateTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, State}

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp named(s, name), do: for(o <- s.battlefield, o.card.name == name, do: o)

  describe "regeneration (701.19)" do
    test "River Boa regenerates: tapped, damage removed, instead of destroyed" do
      {s, first, second} = start()
      s = lands(s, first, "Forest", 1) |> lands(second, "Mountain", 1)
      {boa, s} = put(s, first, "River Boa")
      s = main(s, first)
      s = s |> act!({:activate, boa, 0}) |> pay() |> resolve()
      s = Doppelgang.Damage.deal(s, State.permanent(s, boa), {:permanent, boa}, 1, :damage)
      s = s |> act!(:pass) |> act!(:pass)
      boa_o = State.permanent(s, boa)
      assert boa_o != nil and boa_o.tapped and boa_o.damage == 0

      # The shield is used up: the next lethal damage destroys it.
      s = State.update_permanent(s, boa, &%{&1 | damage: 1})
      s = s |> act!(:pass) |> act!(:pass)
      refute on_battlefield?(s, boa)
    end

    test "Vendetta: can't be regenerated, and its caster loses life equal to its toughness" do
      {s, first, second} = start()
      s = lands(s, first, "Swamp", 1) |> lands(second, "Forest", 1)
      {boa, s} = put(s, second, "River Boa")
      s = %{s | effects: [%{object: boa, shield: :regenerate}]}
      {vendetta, s} = give(s, first, "Vendetta")
      s = s |> main(first) |> cast(vendetta, [{:permanent, boa}]) |> resolve()
      refute on_battlefield?(s, boa)
      assert life(s, first) == 19
    end

    test "islandwalk: unblockable while the defending player controls an Island" do
      {s, first, second} = start()
      {boa, s} = put(s, first, "River Boa")
      {bears, s} = put(s, second, "Grizzly Bears")
      assert Doppelgang.Combat.can_block?(s, State.permanent(s, bears), State.permanent(s, boa))
      s = lands(s, second, "Island", 1)
      refute Doppelgang.Combat.can_block?(s, State.permanent(s, bears), State.permanent(s, boa))
    end

    test "a regenerated blocker is removed from combat; the attacker stays blocked" do
      {s, first, second} = start()
      s = lands(s, second, "Forest", 1)
      {bears, s} = put(s, first, "Grizzly Bears")
      {boa, s} = put(s, second, "River Boa")
      s = s |> to_attacks() |> attack([bears]) |> block([{boa, bears}])
      s = s |> act!(:pass) |> act!({:activate, boa, 0}) |> pay() |> resolve()
      s = finish_combat(s)
      assert State.permanent(s, boa).tapped
      assert life(s, second) == 20
    end
  end

  describe "returning to the battlefield" do
    test "persist: Putrid Goblin returns once with a -1/-1 counter" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 2)
      {goblin, s} = put(s, second, "Putrid Goblin")
      {bolt, s} = give(s, first, "Lightning Bolt")
      {bolt2, s} = give(s, first, "Lightning Bolt")
      s = s |> main(first) |> cast(bolt, [{:permanent, goblin}]) |> resolve() |> resolve()
      [back] = named(s, "Putrid Goblin")
      assert back.counters == %{m1m1: 1}
      assert Characteristics.power_toughness(s, back) == {1, 1}

      s = s |> cast(bolt2, [{:permanent, back.id}]) |> resolve() |> resolve()
      assert named(s, "Putrid Goblin") == []
      assert "Putrid Goblin" in graveyard(s, second)
    end

    test "Undying Malice: the creature comes back tapped with a +1/+1 counter" do
      {s, first, _} = start()
      s = lands(s, first, "Swamp", 1) |> lands(first, "Mountain", 1)
      {bears, s} = put(s, first, "Grizzly Bears")
      {malice, s} = give(s, first, "Undying Malice")
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> main(first) |> cast(malice, [{:permanent, bears}]) |> resolve()
      s = s |> cast(bolt, [{:permanent, bears}]) |> resolve() |> resolve()
      [back] = named(s, "Grizzly Bears")
      assert back.tapped and back.counters == %{p1p1: 1}
    end

    test "Ferocity of the Hunt returns the enchanted creature tapped; Rancor returns to hand" do
      {s, first, _} = start()
      s = lands(s, first, "Mountain", 2)
      {bears, s} = put(s, first, "Grizzly Bears")
      {_ferocity, s} = put(s, first, "Ferocity of the Hunt", attached_to: bears)
      {_rancor, s} = put(s, first, "Rancor", attached_to: bears)
      assert Characteristics.power_toughness(s, State.permanent(s, bears)) == {5, 2}
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> main(first) |> cast(bolt, [{:permanent, bears}]) |> resolve()
      # The two Auras' abilities trigger together; their controller orders them (603.3b).
      assert %{kind: :order_triggers} = decision(s)
      s = s |> act!(hd(options(s))) |> resolve()
      [back] = named(s, "Grizzly Bears")
      assert back.tapped
      assert Enum.any?(State.hand(s, first), &(&1.card.name == "Rancor"))
      assert "Ferocity of the Hunt" in graveyard(s, first)
    end
  end

  describe "prevention (615)" do
    test "Phantom Nomad prevents damage to it and loses a +1/+1 counter" do
      {s, first, _} = start()
      s = lands(s, first, "Plains", 2) |> lands(first, "Mountain", 1)
      {nomad, s} = give(s, first, "Phantom Nomad")
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> main(first) |> cast(nomad) |> resolve()
      [nomad] = named(s, "Phantom Nomad")
      s = s |> cast(bolt, [{:permanent, nomad.id}]) |> resolve()
      assert State.permanent(s, nomad.id).counters == %{p1p1: 1}
      assert State.permanent(s, nomad.id).damage == 0
    end

    test "Phantom Nomad keeps its counter when other prevention stops the damage first (616.1)" do
      {s, first, second} = start()
      {nomad, s} = put(s, first, "Phantom Nomad", counters: %{p1p1: 2})
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = %{s | effects: s.effects ++ [%{object: nil, prevent: {:colour, :R}}]}
      bolt = Enum.find(State.hand(s, second), &(&1.id == bolt))
      s = Doppelgang.Damage.deal(s, bolt, {:permanent, nomad}, 3, :damage)
      assert State.permanent(s, nomad).counters == %{p1p1: 2}
    end

    test "Phantom Tiger loses one counter for damage from two blockers at once" do
      {s, first, second} = start()
      {tiger, s} = put(s, first, "Phantom Tiger", counters: %{p1p1: 2})
      {a, s} = put(s, second, "Grizzly Bears")
      {b, s} = put(s, second, "Grizzly Bears")
      s = s |> to_attacks() |> attack([tiger]) |> block([{a, tiger}, {b, tiger}])
      s = finish_combat(s)
      assert State.permanent(s, tiger).counters == %{p1p1: 1}
    end

    test "Prismatic Strands prevents damage from sources of the chosen colour; flashback taps a white creature" do
      {s, first, second} = start()
      s = lands(s, first, "Plains", 3) |> lands(second, "Mountain", 1)
      {strands, s} = give(s, first, "Prismatic Strands")
      s = s |> main(first) |> cast(strands) |> act!(:pass) |> act!(:pass)
      s = act!(s, {:choose, {:colour, :R}})
      {goblin, s} = put(s, second, "Frenzied Goblin")
      s = Doppelgang.Damage.deal(s, State.permanent(s, goblin), {:player, first}, 1, :damage)
      assert life(s, first) == 20

      # From the graveyard, by tapping an untapped white creature.
      refute Enum.any?(options(s), &match?({:flashback, _}, &1))
      {paladin, s} = put(s, first, "Inspiring Paladin")

      [card] =
        State.player(s, first).graveyard |> Enum.filter(&(&1.card.name == "Prismatic Strands"))

      s = s |> act!({:flashback, card.id})
      assert decision(s).kind == :tap_cost
      s = s |> act!({:tap, paladin})
      assert State.permanent(s, paladin).tapped
    end
  end
end
