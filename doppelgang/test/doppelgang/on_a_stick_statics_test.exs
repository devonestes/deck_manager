defmodule Doppelgang.OnAStickStaticsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, State}

  defp pt(s, id), do: Characteristics.power_toughness(s, State.permanent(s, id))
  defp has?(s, id, keyword), do: Characteristics.has?(s, State.permanent(s, id), keyword)
  defp hand_size(s, p), do: length(State.hand(s, p))

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp names(s, p),
    do: for(o <- s.battlefield, o.controller == p, do: o.card.name)

  defp graveyard_cards(s, p, names) do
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

  describe "\"other ... you control\" static abilities" do
    test "Nightpack Ambusher: other Wolves you control get +1/+1, not itself or others' Wolves" do
      {s, first, second} = start()
      {one, s} = put(s, first, "Nightpack Ambusher")
      assert pt(s, one) == {4, 4}
      {two, s} = put(s, first, "Nightpack Ambusher")
      {bears, s} = put(s, first, "Grizzly Bears")
      {theirs, s} = put(s, second, "Nightpack Ambusher")
      assert pt(s, one) == {5, 5} and pt(s, two) == {5, 5}
      assert pt(s, bears) == {2, 2}
      assert pt(s, theirs) == {4, 4}
    end

    test "The Wandering Rescuer: other tapped creatures you control have hexproof" do
      {s, first, second} = start()
      {rescuer, s} = put(s, first, "The Wandering Rescuer", tapped: true)
      {tapped, s} = put(s, first, "Grizzly Bears", tapped: true)
      {untapped, s} = put(s, first, "Grizzly Bears")
      {theirs, s} = put(s, second, "Grizzly Bears", tapped: true)
      assert has?(s, tapped, :hexproof)
      refute has?(s, untapped, :hexproof)
      refute has?(s, rescuer, :hexproof)
      refute has?(s, theirs, :hexproof)
    end
  end

  describe "conditions" do
    test "Stoic Sphinx has hexproof until its controller casts a spell this turn" do
      {s, first, second} = start()
      {sphinx, s} = put(s, first, "Stoic Sphinx")
      assert has?(s, sphinx, :hexproof)
      opponent_cast = %{s | events: [{:cast, second, "Lightning Bolt", 999} | s.events]}
      assert has?(opponent_cast, sphinx, :hexproof)
      cast = %{s | events: [{:cast, first, "Lightning Bolt", 999} | s.events]}
      refute has?(cast, sphinx, :hexproof)
    end

    test "delirium: Wildfire Wickerfolk with four card types among cards in the graveyard" do
      {s, first, second} = start()
      {wickerfolk, s} = put(s, first, "Wildfire Wickerfolk")
      s = graveyard_cards(s, first, ["Plains", "Grizzly Bears", "Lightning Bolt", "Counterspell"])
      s = graveyard_cards(s, second, ["Duress"])
      assert pt(s, wickerfolk) == {3, 2} and not has?(s, wickerfolk, :trample)
      s = graveyard_cards(s, first, ["Duress"])
      assert pt(s, wickerfolk) == {4, 3} and has?(s, wickerfolk, :trample)
    end

    test "Ophiomancer makes a Snake each upkeep, only while its controller has none" do
      {s, first, _second} = start()
      {_ophiomancer, s} = put(s, first, "Ophiomancer")
      s = pass_until(s, at(2, :draw))
      assert Enum.count(names(s, first), &(&1 =~ "Snake")) == 1
      s = pass_until(s, at(3, :draw))
      assert Enum.count(names(s, first), &(&1 =~ "Snake")) == 1
    end

    test "Sygg draws at an end step only if an opponent lost 3 or more life that turn" do
      {s, first, second} = start()
      {_sygg, s} = put(s, first, "Sygg, River Cutthroat")
      s = pass_until(s, at(1, :main1))
      before = hand_size(s, first)
      offered? = &(decision(&1).kind == :may)
      until_end = &pass_until(&1, fn s -> offered?.(s) or s.turn == 2 end)
      two = %{s | events: [{:lose_life, second, 2} | s.events]}
      refute two |> until_end.() |> offered?.()

      three = %{two | events: [{:lose_life, second, 1} | two.events]} |> until_end.()
      assert offered?.(three)
      assert three |> act!(:yes) |> resolve() |> hand_size(first) == before + 1
    end
  end

  describe "\"for each\" static abilities" do
    test "Wight of the Reliquary gets +1/+1 for each creature card in its controller's graveyard" do
      {s, first, second} = start()
      {wight, s} = put(s, first, "Wight of the Reliquary")
      s = graveyard_cards(s, first, ["Plains", "Lightning Bolt"])
      s = graveyard_cards(s, second, ["Grizzly Bears"])
      assert pt(s, wight) == {2, 2}
      s = graveyard_cards(s, first, ["Grizzly Bears", "Nightpack Ambusher"])
      assert pt(s, wight) == {4, 4}
      view = Doppelgang.View.for_player(s, second)
      assert Characteristics.power_toughness(view, State.permanent(s, wight)) == {4, 4}
    end
  end

  describe "effects on every player or creature" do
    test "Night Incarnate: all creatures get -3/-3 when it leaves the battlefield" do
      {s, first, second} = start()
      s = lands(s, first, "Swamp", 4)
      {incarnate, s} = give(s, first, "Night Incarnate")
      {bears, s} = put(s, second, "Grizzly Bears")
      {wurm, s} = put(s, second, "Grizzly Bears", counters: %{p1p1: 3})
      {mine, s} = put(s, first, "Grizzly Bears")
      s = s |> main(first) |> act!({:cast_with, incarnate, :evoke}) |> pay() |> resolve()
      s = pass_until(s, &(&1.stack == [] and &1.pending == nil))
      refute on_battlefield?(s, bears) or on_battlefield?(s, mine)
      assert pt(s, wurm) == {2, 2}
      assert "Night Incarnate" in graveyard(s, first)
    end

    test "Ox of Agonas discards its controller's hand, then draws three" do
      {s, first, _} = start()
      s = lands(s, first, "Mountain", 5)
      {ox, s} = give(s, first, "Ox of Agonas")
      {_bolt, s} = give(s, first, "Lightning Bolt")
      s = main(s, first)
      others = hand_size(s, first) - 1
      s = s |> act!({:cast, ox}) |> pay() |> resolve() |> resolve()
      assert hand_size(s, first) == 3
      assert "Lightning Bolt" in graveyard(s, first)
      assert length(graveyard(s, first)) == others
    end

    test "Scrawling Crawler: each player draws; an opponent loses 1 life for each card they draw" do
      {s, first, second} = start()
      {_crawler, s} = put(s, first, "Scrawling Crawler")
      s = pass_until(s, at(2, :main1))
      # Their own draw step's draw.
      assert life(s, second) == 19 and life(s, first) == 20
      s = pass_until(s, &(&1.turn == 3 and &1.step == :draw))
      # Seven each after turn 2's cleanup; then both draw at its upkeep, and it draws for
      # the turn.
      assert hand_size(s, first) == 9 and hand_size(s, second) == 8
      assert life(s, second) == 18 and life(s, first) == 20
    end
  end

  describe "keywords and target words" do
    test "Shriekmaw: fear, and its enters ability targets a nonartifact, nonblack creature" do
      {s, first, second} = start()
      {shriekmaw, s} = put(s, first, "Shriekmaw")
      attacker = State.permanent(s, shriekmaw)
      {bears, s} = put(s, second, "Grizzly Bears")
      {myr, s} = put(s, second, "Darksteel Myr")
      {black, s} = put(s, second, "Vampire Nighthawk")
      refute Doppelgang.Combat.can_block?(s, State.permanent(s, bears), attacker)
      assert Doppelgang.Combat.can_block?(s, State.permanent(s, myr), attacker)
      assert Doppelgang.Combat.can_block?(s, State.permanent(s, black), attacker)

      s = lands(s, first, "Swamp", 5)
      {card, s} = give(s, first, "Shriekmaw")
      s = s |> main(first) |> act!({:cast, card}) |> pay() |> resolve()
      assert {:target, {:permanent, bears}} in options(s)
      refute {:target, {:permanent, myr}} in options(s)
      refute {:target, {:permanent, black}} in options(s)
    end

    test "Restoration Angel blinks a non-Angel creature its controller controls" do
      {s, first, second} = start()
      {angel, s} = put(s, first, "Restoration Angel")
      {bears, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 2})
      {theirs, s} = put(s, second, "Grizzly Bears")
      s = lands(s, first, "Plains", 4)
      {card, s} = give(s, first, "Restoration Angel")
      s = s |> main(first) |> act!({:cast, card}) |> pay() |> resolve()
      assert {:target, {:permanent, bears}} in options(s)
      refute {:target, {:permanent, angel}} in options(s)
      refute {:target, {:permanent, theirs}} in options(s)
      s = s |> act!({:target, {:permanent, bears}}) |> resolve()
      s = if decision(s).kind == :may, do: s |> act!(:yes) |> resolve(), else: s
      refute on_battlefield?(s, bears)

      blinked =
        Enum.find(s.battlefield, &(&1.card.name == "Grizzly Bears" and &1.controller == first))

      assert blinked.counters == %{} or Map.get(blinked.counters, :p1p1, 0) == 0
    end
  end

  test "ward last in a line of keywords" do
    {:ok, card, _} =
      Doppelgang.Oracle.parse("""
      Test Kraken {2}{U}{U}
      Creature — Kraken 6/6
      Trample, ward {2}
      """)

    assert card.keywords == [:trample] and card.ward == [2]
  end

  describe "landfall and counters on each" do
    test "Steel Overseer puts a +1/+1 counter on each artifact creature its controller controls" do
      {s, first, second} = start()
      {overseer, s} = put(s, first, "Steel Overseer")
      {myr, s} = put(s, first, "Darksteel Myr")
      {bears, s} = put(s, first, "Grizzly Bears")
      {theirs, s} = put(s, second, "Darksteel Myr")
      s = s |> main(first) |> act!({:activate, overseer, 0}) |> pay() |> resolve()
      assert pt(s, overseer) == {2, 2} and pt(s, myr) == {1, 2}
      assert pt(s, bears) == {2, 2} and pt(s, theirs) == {0, 1}
    end

    test "Tatyova: a land its controller plays gains 1 life and draws a card" do
      {s, first, _second} = start()
      {_tatyova, s} = put(s, first, "Tatyova, Benthic Druid")
      {forest, s} = give(s, first, "Forest")
      s = s |> pass_until(at(1, :main1))
      hand = hand_size(s, first)
      s = s |> act!({:play_land, forest}) |> resolve()
      assert life(s, first) == 21 and hand_size(s, first) == hand
    end

    test "Tatyova doesn't see an opponent's land" do
      {s, first, second} = start()
      {_tatyova, s} = put(s, second, "Tatyova, Benthic Druid")
      {forest, s} = give(s, first, "Forest")
      s = s |> pass_until(at(1, :main1)) |> act!({:play_land, forest}) |> resolve()
      assert life(s, second) == 20 and s.stack == []
    end
  end

  describe "restrictions and combat damage" do
    test "Patchwork Beastie can't attack or block without delirium" do
      {s, first, _second} = start()
      {beastie, s} = put(s, first, "Patchwork Beastie")
      assert has?(s, beastie, :cant_attack) and has?(s, beastie, :cant_block)
      s = graveyard_cards(s, first, ["Plains", "Grizzly Bears", "Lightning Bolt", "Duress"])
      refute has?(s, beastie, :cant_attack) or has?(s, beastie, :cant_block)
    end

    test "Research Thief draws for each artifact creature that deals combat damage to a player" do
      {s, first, second} = start()
      {thief, s} = put(s, first, "Research Thief")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> to_attacks() |> attack([thief, bears])
      hand = hand_size(s, first)
      s = s |> finish_combat() |> resolve()
      assert life(s, second) == 15
      assert hand_size(s, first) == hand + 1
    end
  end

  describe "can't be blocked except by three or more creatures (509.1b)" do
    test "two creatures can't block Troll of Khazad-dûm" do
      {s, first, second} = start()
      {troll, s} = put(s, first, "Troll of Khazad-dûm")
      {_a, s} = put(s, second, "Grizzly Bears")
      {_b, s} = put(s, second, "Grizzly Bears")
      s = s |> to_attacks() |> attack([troll])
      refute decision(s).kind == :block and options(s) != [:done]
      assert s |> finish_combat() |> life(second) == 14
    end

    test "once one creature blocks it, two more must" do
      {s, first, second} = start()
      {troll, s} = put(s, first, "Troll of Khazad-dûm")
      {a, s} = put(s, second, "Grizzly Bears")
      {b, s} = put(s, second, "Grizzly Bears")
      {c, s} = put(s, second, "Grizzly Bears")
      s = s |> to_attacks() |> attack([troll]) |> act!({:block, a, troll})
      refute :done in options(s)
      s = act!(s, {:block, b, troll})
      assert options(s) == [{:block, c, troll}]
      s = s |> act!({:block, c, troll})
      assert :done in options(s)
    end
  end

  test "Yeva: green creature spells as though they had flash (702.8d)" do
    {s, first, second} = start()
    s = lands(s, second, "Forest", 2) |> lands(second, "Swamp", 3)
    {bears, s} = give(s, second, "Grizzly Bears")
    {nighthawk, s} = give(s, second, "Vampire Nighthawk")
    s = pass_until(s, &(&1.step == :main1 and &1.priority == second))
    assert s.active == first
    refute {:cast, bears} in options(s)
    {_yeva, s} = put(s, second, "Yeva, Nature's Herald")
    assert {:cast, bears} in options(s)
    refute {:cast, nighthawk} in options(s)
  end

  describe "one or more creatures dealing combat damage" do
    defp treasures(s, p), do: Enum.count(names(s, p), &(&1 =~ "Treasure"))

    test "Professional Face-Breaker makes one Treasure for all the creatures that connect" do
      {s, first, second} = start()
      {breaker, s} = put(s, first, "Professional Face-Breaker")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> to_attacks() |> attack([breaker, bears]) |> finish_combat() |> resolve()
      assert life(s, second) == 16
      assert treasures(s, first) == 1
    end

    test "Prosperous Thief counts only Ninjas and Rogues" do
      {s, first, _second} = start()
      {_thief, s} = put(s, first, "Prosperous Thief")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> to_attacks() |> attack([bears]) |> finish_combat() |> resolve()
      assert treasures(s, first) == 0

      {s, first, _second} = start()
      {thief, s} = put(s, first, "Prosperous Thief")
      s = s |> to_attacks() |> attack([thief]) |> finish_combat() |> resolve()
      assert treasures(s, first) == 1
    end
  end

  describe "Twitching Doll" do
    test "its mana ability puts a nest counter on it" do
      {s, first, _second} = start()
      {doll, s} = put(s, first, "Twitching Doll")
      s = s |> main(first) |> act!({:activate, doll, 4})
      assert State.permanent(s, doll).counters == %{nest: 1}
      assert State.player(s, first).mana[:G] == 1
    end

    test "sacrificed, it makes a Spider for each counter it had (608.2h)" do
      {s, first, _second} = start()
      {doll, s} = put(s, first, "Twitching Doll", counters: %{nest: 3})
      s = s |> main(first) |> act!({:activate, doll, 5}) |> pay() |> resolve()
      refute on_battlefield?(s, doll)
      assert Enum.count(names(s, first), &(&1 =~ "Spider")) == 3
    end
  end

  test "Voice of Victory: opponents can't cast spells during its controller's turn" do
    {s, first, second} = start()
    {_voice, s} = put(s, first, "Voice of Victory")
    s = lands(s, second, "Mountain", 1)
    {bolt, s} = give(s, second, "Lightning Bolt")
    s = pass_until(s, &(&1.step == :main1 and &1.priority == second))
    assert s.active == first
    refute {:cast, bolt} in options(s)
    s = pass_until(s, &(&1.turn == 2 and &1.priority == second))
    assert {:cast, bolt} in options(s)
  end
end
