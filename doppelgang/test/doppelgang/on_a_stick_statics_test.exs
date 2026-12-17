defmodule Doppelgang.OnAStickStaticsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, State}

  defp pt(s, id), do: Characteristics.power_toughness(s, State.permanent(s, id))
  defp has?(s, id, keyword), do: Characteristics.has?(s, State.permanent(s, id), keyword)
  defp hand_size(s, p), do: length(State.hand(s, p))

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
end
