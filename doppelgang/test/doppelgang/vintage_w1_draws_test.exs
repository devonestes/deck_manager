defmodule Doppelgang.VintageW1DrawsTest do
  # Draws counted, limited and replaced (`Doppelgang.Draws`).
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.CardsInZones

  alias Doppelgang.State

  # The other player draws three at their opponent's expense, in `first`'s main phase.
  defp ancestral(s, first, target) do
    s = lands(s, first, "Island", 1)
    {recall, s} = give(s, first, "Ancestral Recall")
    s |> main() |> cast(recall, [{:player, target}])
  end

  describe "Hullbreacher" do
    test "each card an opponent would draw is a Treasure for its controller instead" do
      {s, first, second} = start()
      {_, s} = put(s, first, "Hullbreacher")
      before = count(s, second, :hand)
      s = s |> ancestral(first, second) |> finish()
      assert count(s, second, :hand) == before
      assert length(mine(s, first, "Treasure")) == 3
    end

    test "not the first card of their own draw step, nor its controller's draws" do
      {s, first, second} = start()
      {_, s} = put(s, first, "Hullbreacher")
      before = count(s, second, :hand)
      s = pass_until(s, at(2, :main1))
      assert count(s, second, :hand) == before + 1
      assert mine(s, first, "Treasure") == []

      {s, first, _} = start()
      {_, s} = put(s, first, "Hullbreacher")
      s = s |> ancestral(first, first) |> finish()
      assert mine(s, first, "Treasure") == []
    end

    test "a second card drawn in the draw step is replaced" do
      {s, first, second} = start()
      {_, s} = put(s, first, "Hullbreacher")
      s = lands(s, second, "Island", 1)
      {recall, s} = give(s, second, "Ancestral Recall")
      before = count(s, second, :hand) - 1
      s = s |> pass_until(&(at(2, :draw).(&1) and &1.priority == second))
      s = s |> cast(recall, [{:player, second}]) |> finish()
      assert count(s, second, :hand) == before + 1
      assert length(mine(s, first, "Treasure")) == 3
    end
  end

  describe "Orcish Bowmasters" do
    test "triggers as it enters and for each card an opponent draws but their draw step's" do
      {s, first, second} = start()
      {_, s} = put(s, first, "Orcish Bowmasters")
      s = s |> ancestral(first, second) |> resolve()
      s = finish(s, choices(target: {:target, {:player, second}}))
      assert life(s, second) == 17
      assert [army] = mine(s, first, "Orc Army")
      assert army.counters == %{p1p1: 3}
      s = pass_until(s, at(2, :main1))
      assert life(s, second) == 17
      assert s.stack == []
    end

    test "as it enters" do
      {s, first, second} = start()
      s = lands(s, first, "Swamp", 2)
      {bow, s} = give(s, first, "Orcish Bowmasters")
      s = s |> main() |> cast(bow) |> resolve()
      s = finish(s, choices(target: {:target, {:player, second}}))
      assert life(s, second) == 19
    end
  end

  describe "Quantum Riddler" do
    test "with one or fewer cards in hand, a draw is one more, whatever its number" do
      {s, first, _} = start()
      {_, s} = put(s, first, "Quantum Riddler")
      {_, s} = hand(s, first, [])
      s = s |> ancestral(first, first) |> finish()
      # The hand is empty as Ancestral Recall resolves.
      assert count(s, first, :hand) == 4
    end

    test "its own draw as it enters, and the draw step's; not with two cards in hand" do
      for {cards, drawn} <- [{0, 2}, {1, 2}, {2, 1}] do
        {s, first, second} = start()
        {_, s} = put(s, second, "Quantum Riddler")
        {_, s} = hand(s, second, List.duplicate("Plains", cards))
        s = pass_until(s, at(2, :main1))
        assert count(s, second, :hand) == cards + drawn
        assert first != second
      end
    end
  end

  describe "Narset, Parter of Veils" do
    test "an opponent draws one card each turn, and no more" do
      {s, first, second} = start()
      {_, s} = put(s, first, "Narset, Parter of Veils", counters: %{loyalty: 5})
      before = count(s, second, :hand)
      s = s |> ancestral(first, second) |> finish()
      assert count(s, second, :hand) == before + 1
      s = pass_until(s, at(2, :main1))
      assert count(s, second, :hand) == before + 2
    end

    test "a draw that can't happen isn't replaced (121.3), and she doesn't limit her controller" do
      {s, first, second} = start()
      {_, s} = put(s, first, "Narset, Parter of Veils", counters: %{loyalty: 5})
      {_, s} = put(s, first, "Hullbreacher")
      s = State.event(s, {:draw, second})
      s = s |> ancestral(first, second) |> finish()
      assert mine(s, first, "Treasure") == []

      {s, first, _} = start()
      {_, s} = put(s, first, "Narset, Parter of Veils", counters: %{loyalty: 5})
      before = count(s, first, :hand)
      s = s |> ancestral(first, first) |> finish()
      assert count(s, first, :hand) == before + 3
    end
  end

  describe "Jace, Wielder of Mysteries" do
    test "drawing with no cards in the library wins the game" do
      {s, first, _} = start()
      {_, s} = put(s, first, "Jace, Wielder of Mysteries", counters: %{loyalty: 4})
      {_, s} = library(s, first, ["Plains", "Plains"])
      s = s |> ancestral(first, first) |> finish()
      assert %{winner: ^first} = Doppelgang.result(s)
    end

    test "+1 mills and draws; -8 draws seven and wins with an empty library" do
      {s, first, second} = start()
      {jace, s} = put(s, first, "Jace, Wielder of Mysteries", counters: %{loyalty: 8})
      s = main(s)
      before = count(s, second, :library)
      up = s |> activate(jace, 0, [{:player, second}]) |> resolve()
      assert count(up, second, :library) == before - 2
      assert State.permanent(up, jace).counters.loyalty == 9
      {_, s} = library(s, first, List.duplicate("Plains", 7))
      s = s |> activate(jace, 1) |> resolve()
      assert %{winner: ^first} = Doppelgang.result(s)
    end

    test "nobody wins while an opponent can't lose" do
      {s, first, second} = start()
      {_, s} = put(s, first, "Jace, Wielder of Mysteries", counters: %{loyalty: 4})
      {_, s} = put(s, second, "Herald of Eternal Dawn")
      {_, s} = library(s, first, [])
      s = s |> ancestral(first, first) |> finish()
      assert Doppelgang.result(s) == nil
    end
  end

  test "Sheoldred: two life for each card you draw, an opponent loses two for each of theirs" do
    {s, first, second} = start()
    {_, s} = put(s, first, "Sheoldred, the Apocalypse")
    s = s |> ancestral(first, first) |> finish()
    assert life(s, first) == 26
    s = pass_until(s, at(2, :main1))
    assert life(s, second) == 18
  end
end
