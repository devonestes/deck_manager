defmodule Doppelgang.AlternativeCostsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, State}

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp named(s, name), do: Enum.find(s.battlefield, &(&1.card.name == name))

  describe "evoke (702.74)" do
    test "an evoked Mulldrifter draws two and is sacrificed" do
      {s, first, _} = start()
      s = lands(s, first, "Island", 3)
      {drifter, s} = give(s, first, "Mulldrifter")
      s = main(s, first)
      refute {:cast, drifter} in options(s)
      assert {:cast_with, drifter, :evoke} in options(s)
      hand = length(State.hand(s, first))
      s = s |> act!({:cast_with, drifter, :evoke}) |> pay() |> resolve()
      # Its enters ability and evoke's sacrifice trigger together: its controller orders
      # them (603.3b). The sacrifice first, so it resolves last.
      assert %{kind: :order_triggers, options: [_, _] = options} = decision(s)
      sacrifice = Enum.find(options, fn {:trigger_first, i} -> i == 1 end) || hd(options)
      s = s |> act!(sacrifice) |> resolve()
      assert "Mulldrifter" in graveyard(s, first)
      assert length(State.hand(s, first)) == hand - 1 + 2
    end

    test "cast normally it stays" do
      {s, first, _} = start()
      s = lands(s, first, "Island", 5)
      {drifter, s} = give(s, first, "Mulldrifter")
      s = s |> main(first) |> act!({:cast, drifter}) |> pay() |> resolve() |> resolve()
      assert named(s, "Mulldrifter")
    end
  end

  describe "spectacle (702.137)" do
    test "Skewer the Critics for {R} only once an opponent lost life this turn" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 1)
      {skewer, s} = give(s, first, "Skewer the Critics")
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = main(s, first)
      refute {:cast_with, skewer, :spectacle} in options(s)
      s = s |> act!({:cast, bolt}) |> act!({:target, {:player, second}}) |> pay() |> resolve()
      s = lands(s, first, "Mountain", 1)
      assert {:cast_with, skewer, :spectacle} in options(s)
      s = s |> act!({:cast_with, skewer, :spectacle}) |> act!({:target, {:player, second}})
      s = s |> pay() |> resolve()
      assert life(s, second) == 14
    end
  end

  describe "blitz (702.152)" do
    test "a blitzed Mayhem Patrol has haste, is sacrificed at end of turn and draws a card" do
      {s, first, _} = start()
      s = lands(s, first, "Mountain", 2)
      {patrol, s} = give(s, first, "Mayhem Patrol")
      s = s |> main(first) |> act!({:cast_with, patrol, :blitz}) |> pay() |> resolve()
      o = named(s, "Mayhem Patrol")
      assert o.cast_with == :blitz and Characteristics.has?(s, o, :haste)
      hand = length(State.hand(s, first))
      s = pass_until(s, &(&1.step == :end and &1.stack != []))
      s = pass_until(s, &(&1.stack == [] and &1.priority != nil))
      refute named(s, "Mayhem Patrol")
      assert "Mayhem Patrol" in graveyard(s, first)
      assert length(State.hand(s, first)) == hand + 1
    end
  end

  describe "warp (702.185)" do
    test "Starbreach Whale is exiled at the end step and can be cast from exile later" do
      {s, first, _} = start()
      s = lands(s, first, "Island", 5)
      {whale, s} = give(s, first, "Starbreach Whale")
      s = s |> main(first) |> act!({:cast_with, whale, :warp}) |> pay() |> resolve()
      assert decision(s).kind == :surveil
      s = act!(s, hd(options(s)))
      assert named(s, "Starbreach Whale")
      s = pass_until(s, &(&1.step == :end and &1.stack != []))
      s = s |> act!(:pass) |> act!(:pass)
      refute named(s, "Starbreach Whale")
      [exiled] = State.player(s, first).exile
      assert exiled.may_cast == {:from_exile, 1}
      refute Enum.any?(options(s), &match?({:cast_with, _, :from_exile}, &1))
      s = pass_until(s, &(&1.turn == 3 and &1.step == :main1))
      assert {:cast_with, exiled.id, :from_exile} in options(s)
      s = s |> act!({:cast_with, exiled.id, :from_exile}) |> pay() |> resolve()
      assert named(s, "Starbreach Whale").cast_with == :from_exile
    end

    test "Plasma Bolt deals 3 once a spell was warped this turn" do
      {s, first, second} = start()
      s = lands(s, first, "Island", 2)
      s = lands(s, first, "Mountain", 1)
      {whale, s} = give(s, first, "Starbreach Whale")
      {bolt, s} = give(s, first, "Plasma Bolt")
      s = s |> main(first) |> act!({:cast_with, whale, :warp}) |> pay() |> resolve()
      s = act!(s, hd(options(s)))
      s = s |> act!({:cast, bolt}) |> act!({:target, {:player, second}}) |> pay() |> resolve()
      assert life(s, second) == 17
    end

    test "Plasma Bolt deals 2 otherwise" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 1)
      {bolt, s} = give(s, first, "Plasma Bolt")
      s = s |> main(first) |> act!({:cast, bolt}) |> act!({:target, {:player, second}})
      s = s |> pay() |> resolve()
      assert life(s, second) == 18
    end
  end

  describe "alternative costs (118.9)" do
    test "Fireblast sacrificing two Mountains" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 2)
      {blast, s} = give(s, first, "Fireblast")
      s = main(s, first)
      refute {:cast, blast} in options(s)
      s = s |> act!({:cast_with, blast, :alternative}) |> act!({:target, {:player, second}})
      assert %{kind: :sacrifice} = decision(s)
      s = act!(s, hd(options(s)))
      s = act!(s, hd(options(s)))
      assert Enum.count(s.battlefield, &(&1.controller == first)) == 0
      s = resolve(s)
      assert life(s, second) == 16
    end

    test "Snuff Out for 4 life only with a Swamp" do
      {s, first, second} = start()
      {bears, s} = put(s, second, "Grizzly Bears")
      {snuff, s} = give(s, first, "Snuff Out")
      s = main(s, first)
      refute {:cast_with, snuff, :alternative} in options(s)
      {_swamp, s} = put(s, first, "Swamp", tapped: true)
      s = s |> act!({:cast_with, snuff, :alternative}) |> act!({:target, {:permanent, bears}})
      s = resolve(s)
      assert life(s, first) == 16
      refute on_battlefield?(s, bears)
    end
  end
end
