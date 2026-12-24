defmodule Doppelgang.NextSharedFinalTest do
  # Single rules of the cards of the shared list that were left for last.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.State

  describe "The Ozolith: counters of what left, moved on (122.5, 603.10a)" do
    test "takes the counters a creature had as it left, and moves all of them onto a creature" do
      {s, a, _} = table()
      s = lands(s, a, "Mountain", 1)
      {ozolith, s} = put(s, a, "The Ozolith")
      {bears, s} = put(s, a, "Elvish Mystic", counters: %{p1p1: 1, flying: 1})
      {plain, s} = put(s, a, "Grizzly Bears")
      {elk, s} = put(s, a, "Elvish Mystic")
      {shock, s} = give(s, a, "Shock")
      {bolt, s} = give(s, a, "Shock")
      s = s |> cast(shock, [{:permanent, plain}]) |> finish()
      # One that had no counters gives none (603.4).
      assert State.permanent(s, ozolith).counters == %{}
      s = lands(s, a, "Mountain", 1)
      s = s |> cast(bolt, [{:permanent, bears}]) |> finish()
      assert counters(s, ozolith, :p1p1) == 1 and counters(s, ozolith, :flying) == 1

      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :target))
      s = s |> act!({:target, {:permanent, elk}})
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :may))
      s = s |> act!(:yes)
      assert State.permanent(s, ozolith).counters == %{}
      assert counters(s, elk, :p1p1) == 1 and counters(s, elk, :flying) == 1
      assert size(s, elk) == {2, 2}
    end
  end

  test "Murktide Regent: a counter for each instant and sorcery card delved away (702.66a)" do
    {s, a, _} = table()
    s = lands(s, a, "Island", 2)
    {regent, s} = give(s, a, "Murktide Regent")

    {cards, s} =
      Enum.map_reduce(
        ["Shock", "Divination", "Grizzly Bears", "Grizzly Bears", "Elvish Mystic", "Shock"],
        s,
        &in_graveyard(&2, a, &1)
      )

    s = act!(s, {:cast, regent})
    s = Enum.reduce(Enum.take(cards, 5), s, &act!(&2, {:delve, &1}))
    s = s |> pay() |> resolve()
    assert graveyard(s, a) == ["Shock"]
    regent = Enum.find(s.battlefield, &(&1.card.name == "Murktide Regent")).id
    assert counters(s, regent, :p1p1) == 2 and size(s, regent) == {5, 5}
  end

  describe "Raubahn, Bull of Ala Mhigo" do
    test "ward costs life equal to its power as the ability resolves (702.21a)" do
      {s, a, b} = table()
      s = lands(s, b, "Mountain", 1)
      {raubahn, s} = put(s, a, "Raubahn, Bull of Ala Mhigo", counters: %{p1p1: 1})
      {shock, s} = give(s, b, "Shock")
      s = s |> act!(:pass) |> cast(shock, [{:permanent, raubahn}])
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :may))
      declined = s |> act!(:no) |> finish()
      assert life(declined, b) == 20 and State.permanent(declined, raubahn).damage == 0
      paid = s |> act!(:yes) |> finish()
      assert life(paid, b) == 17 and State.permanent(paid, raubahn).damage == 2
    end

    test "attaches up to one Equipment to an attacking creature as it attacks (701.3a)" do
      {s, a, _} = table()
      {raubahn, s} = put(s, a, "Raubahn, Bull of Ala Mhigo")
      {axe, s} = put(s, a, "Bonesplitter")
      s = s |> to_attacks() |> attack([raubahn])
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :target))
      none = s |> act!(:no_target) |> act!({:target, {:permanent, raubahn}}) |> resolve()
      assert State.permanent(none, axe).attached_to == nil

      s = s |> act!({:target, {:permanent, axe}}) |> act!({:target, {:permanent, raubahn}})
      s = resolve(s)
      assert State.permanent(s, axe).attached_to == raubahn and size(s, raubahn) == {4, 2}
    end
  end

  test "Enlightened Confidant: a surveilled card costing no more than the life gained comes to hand" do
    for {top, kept?} <- [{"Murktide Regent", true}, {"Walking Skyscraper", false}] do
      {s, a, _} = table()
      s = lands(s, a, "Plains", 4)
      {_, s} = put(s, a, "Enlightened Confidant")
      {mercy, s} = give(s, a, "Angel's Mercy")
      {_, s} = on_top(s, a, top)
      s = s |> cast(mercy) |> resolve()
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :surveil))
      s = act!(s, Enum.find(decision(s).options, &match?({:surveil, [], [_]}, &1)))
      s = pass_until(s, &(&1.step != :end))
      assert top in hand(s, a) == kept?
      assert top in graveyard(s, a) == not kept?
    end
  end
end
