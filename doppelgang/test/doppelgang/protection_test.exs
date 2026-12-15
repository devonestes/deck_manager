defmodule Doppelgang.ProtectionTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, Combat, State}

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp has?(s, id, keyword), do: Characteristics.has?(s, State.permanent(s, id), keyword)

  describe "protection (702.16)" do
    test "Gods Willing: protection from the colour chosen as it resolves, then scry 1" do
      {s, first, second} = start()
      s = lands(s, first, "Plains", 1) |> lands(second, "Mountain", 1)
      {bears, s} = put(s, first, "Grizzly Bears")
      {willing, s} = give(s, first, "Gods Willing")
      s = s |> main(first) |> cast(willing, [{:permanent, bears}]) |> act!(:pass) |> act!(:pass)
      assert %{kind: :choose_quality, options: options} = decision(s)
      assert length(options) == 5
      s = act!(s, {:choose, {:colour, :R}})
      assert decision(s).kind == :scry
      s = act!(s, hd(options(s)))
      assert has?(s, bears, {:protection, {:colour, :R}})

      # T: red spells can't target it; D: damage from red sources is prevented.
      bolt = Doppelgang.Card.get("Lightning Bolt")
      refute {:permanent, bears} in Doppelgang.Target.candidates(s, :any, second, nil, bolt)
      {goblin, s} = put(s, second, "Frenzied Goblin")
      s = Doppelgang.Damage.deal(s, State.permanent(s, goblin), {:permanent, bears}, 3, :damage)
      assert on_battlefield?(s, bears) and State.permanent(s, bears).damage == 0
    end

    test "damage from a source with the quality is prevented, and it can't block it" do
      {s, first, second} = start()
      {guardian, s} = put(s, first, "Guardian of the Guildpact")
      {bears, s} = put(s, second, "Grizzly Bears")
      {crash, s} = put(s, second, "Inspiring Paladin")
      {gold, s} = put(s, second, "Grizzly Bears")
      guardian_o = State.permanent(s, guardian)
      assert Characteristics.protected_from?(s, guardian_o, State.permanent(s, bears))
      s = State.update_permanent(s, gold, &%{&1 | card: %{&1.card | colours: [:G, :W]}})
      refute Characteristics.protected_from?(s, guardian_o, State.permanent(s, gold))

      # B: a monocolored creature can't block it; a multicoloured one can.
      refute Combat.can_block?(s, State.permanent(s, crash), guardian_o)
      assert Combat.can_block?(s, State.permanent(s, gold), guardian_o)

      s = Doppelgang.Damage.deal(s, State.permanent(s, bears), {:permanent, guardian}, 2, :damage)
      assert State.permanent(s, guardian).damage == 0
    end

    test "E: an Aura of the quality falls off (704.5m)" do
      {s, first, second} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      {aura, s} = put(s, second, "Forced Adaptation", attached_to: bears)
      s = s |> main(first)
      assert on_battlefield?(s, aura)
      s = State.add_effect(s, bears, %{keywords: [{:protection, {:colour, :G}}]})
      s = s |> act!(:pass) |> act!(:pass)
      refute on_battlefield?(s, aura)
      assert "Forced Adaptation" in graveyard(s, second)
    end
  end

  describe "hexproof from opponents and shroud" do
    test "Vines of Vastwood: opponents' spells can't target it; kicked, +4/+4" do
      {s, first, second} = start()
      s = lands(s, first, "Forest", 2)
      {bears, s} = put(s, first, "Grizzly Bears")
      {vines, s} = give(s, first, "Vines of Vastwood")
      s = s |> main(first) |> act!({:cast, vines}) |> act!(:kick)
      s = s |> act!({:target, {:permanent, bears}}) |> pay() |> resolve()
      assert Characteristics.power_toughness(s, State.permanent(s, bears)) == {6, 6}
      refute Doppelgang.Target.targetable?(s, State.permanent(s, bears), second)
      assert Doppelgang.Target.targetable?(s, State.permanent(s, bears), first)
    end

    test "shroud: nobody can target it, but its controller can still sacrifice it" do
      {s, first, _} = start()
      {blastoderm, s} = put(s, first, "Blastoderm")
      refute Doppelgang.Target.targetable?(s, State.permanent(s, blastoderm), first)
      s = lands(s, first, "Swamp", 1)
      {rites, s} = give(s, first, "Village Rites")
      s = main(s, first)
      assert {:cast, rites} in options(s)
    end

    test "fading: Blastoderm loses a fade counter each upkeep, and is sacrificed when it can't" do
      {s, first, _} = start()
      s = lands(s, first, "Forest", 4)
      {blastoderm, s} = give(s, first, "Blastoderm")
      s = s |> main(first) |> cast(blastoderm) |> resolve()
      [id] = for o <- s.battlefield, o.card.name == "Blastoderm", do: o.id
      assert State.permanent(s, id).counters == %{fade: 3}
      s = pass_until(s, at(3, :draw))
      assert State.permanent(s, id).counters == %{fade: 2}
      s = pass_until(s, at(7, :draw))
      assert State.permanent(s, id).counters == %{}
      s = pass_until(s, at(9, :draw))
      refute on_battlefield?(s, id)
    end
  end

  describe "Coalition Honor Guard" do
    test "an opponent's spell must target a Flagbearer if able" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 1)
      {guard, s} = put(s, second, "Coalition Honor Guard")
      {_bears, s} = put(s, second, "Grizzly Bears")
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> main(first) |> act!({:cast, bolt})
      assert options(s) == [{:target, {:permanent, guard}}]
    end

    test "with two targets, either may be the Flagbearer" do
      {s, first, second} = start()
      s = lands(s, first, "Swamp", 3)
      {guard, s} = put(s, second, "Coalition Honor Guard")
      {bears, s} = put(s, second, "Grizzly Bears")
      {ashes, s} = give(s, first, "Ashes to Ashes")
      s = s |> main(first) |> act!({:cast, ashes})
      assert {:target, {:permanent, bears}} in options(s)
      s = act!(s, {:target, {:permanent, bears}})
      # Now only the second target could be the Flagbearer: it must be.
      assert options(s) == [{:target, {:permanent, guard}}]
    end

    test "its controller's own spells aren't restricted" do
      {s, first, _} = start()
      s = lands(s, first, "Mountain", 1)
      {_guard, s} = put(s, first, "Coalition Honor Guard")
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> main(first) |> act!({:cast, bolt})
      assert length(options(s)) > 1
    end
  end
end
