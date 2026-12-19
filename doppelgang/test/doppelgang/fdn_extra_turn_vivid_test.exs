defmodule Doppelgang.FdnExtraTurnVividTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  defp main(s), do: pass_until(s, at(1, :main1))

  describe "extra turns (500.7)" do
    test "Temporal Manipulation: its caster takes another turn right after this one" do
      {s, first, second} = start()
      s = lands(s, first, "Island", 5)
      {card, s} = give(s, first, "Temporal Manipulation")
      s = main(s) |> cast(card) |> resolve()
      assert s.extra_turns == [first]

      s = pass_until(s, &(&1.turn == 2 and &1.step == :upkeep))
      assert s.active == first
      assert s.extra_turns == []

      # The regular order goes on from the player whose turn it was.
      s = pass_until(s, &(&1.turn == 3 and &1.step == :upkeep))
      assert s.active == second
    end

    test "'take two extra turns after this one' is two turns in a row" do
      {:ok, attrs, _} =
        Doppelgang.Oracle.parse("Test Spell {1}\nSorcery\nTake two extra turns after this one.")

      {s, first, second} = start()
      {id, s} = give(s, first, "Plains")
      card = struct!(Doppelgang.Card, attrs)

      s =
        State.update_player(s, first, fn p ->
          %{p | hand: Enum.map(p.hand, &if(&1.id == id, do: %{&1 | card: card}, else: &1))}
        end)

      s = lands(s, first, "Plains", 1)
      s = main(s) |> cast(id) |> resolve()
      assert s.extra_turns == [first, first]

      s = pass_until(s, &(&1.turn == 3 and &1.step == :upkeep))
      assert s.active == first
      s = pass_until(s, &(&1.turn == 4 and &1.step == :upkeep))
      assert s.active == second
    end
  end

  describe "Vivid mana (106.1b)" do
    test "Bloom Tender adds a mana of each colour among permanents its controller controls" do
      {s, first, second} = start()
      {tender, s} = put(s, first, "Bloom Tender")
      {_, s} = put(s, first, "Raging Goblin")
      {_, s} = put(s, second, "Serra Angel")
      s = main(s)
      s = act!(s, {:activate, tender, 0})
      assert %{G: 1, R: 1} == State.player(s, first).mana
    end
  end

  describe "searching for a card with mana value X or less" do
    test "Fiend Artisan sacrifices another creature and finds a creature card of X or less" do
      deck = List.duplicate("Plains", 50) ++ ["Grizzly Bears", "Serra Angel"]

      {s, first, _} =
        start([deck ++ List.duplicate("Plains", 8), deck ++ List.duplicate("Plains", 8)])

      {artisan, s} = put(s, first, "Fiend Artisan")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> lands(first, "Forest", 3) |> main()

      s = act!(s, {:activate, artisan, 0}) |> act!({:x, 2})
      s = s |> act!({:sacrifice, bears}) |> pay() |> resolve()

      library = State.player(s, first).library
      found = for {:search, id} <- options(s), o <- library, o.id == id, do: o.card.name
      assert found == ["Grizzly Bears"]
    end
  end
end
