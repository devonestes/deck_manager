defmodule Doppelgang.OnAStickR3RestBTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Oracle, State}
  alias Doppelgang.Oracle.Quantity

  defp parse!(text) do
    {:ok, card, tokens} = Oracle.parse(text)
    {card, tokens}
  end

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp hand_size(s, p), do: length(State.player(s, p).hand)

  describe "abilities that trigger only once each turn" do
    test "the sentence marks the triggered ability" do
      {card, _} =
        parse!("""
        Test Vampire {2}{W}
        Creature — Vampire 2/3
        Whenever one or more other creatures you control with power 2 or less enter, draw a card. This ability triggers only once each turn.
        """)

      assert [
               %{
                 when:
                   {:enters, {:creature, [:another, {:controller, :you}, {:max_power, 2}]},
                    %{batch: true}},
                 effects: [{:draw, 1, :you}],
                 once_each_turn: true
               }
             ] = card.triggers
    end

    test "Welcoming Vampire draws for the first creature with power 2 or less, not the second" do
      {s, first, _second} = start()
      s = lands(s, first, "Forest", 4)
      {_vampire, s} = put(s, first, "Welcoming Vampire")
      {elves, s} = give(s, first, "Llanowar Elves")
      {bears, s} = give(s, first, "Grizzly Bears")
      s = main(s, first)
      before = hand_size(s, first)
      s = s |> cast(elves) |> resolve() |> resolve()
      assert hand_size(s, first) == before
      s = s |> cast(bears) |> resolve() |> resolve()
      assert hand_size(s, first) == before - 1
    end
  end

  describe "Teysa, Opulent Oligarch" do
    test "investigating for each opponent who lost life this turn creates that many Clues" do
      assert Quantity.each("for each opponent who lost life this turn") ==
               {:ok, {:if, :opponent_lost_life_this_turn, 1}}

      {card, _} =
        parse!("""
        Test Advisor {1}{W}{B}
        Creature — Human Advisor 2/3
        At the beginning of your end step, investigate for each opponent who lost life this turn.
        """)

      assert [
               %{
                 effects: [
                   {:create_tokens, {:amount, {:if, :opponent_lost_life_this_turn, 1}}, "Clue"}
                 ]
               }
             ] =
               card.triggers
    end

    test "investigates for each opponent who lost life this turn" do
      {s, first, second} = start()
      {_teysa, s} = put(s, first, "Teysa, Opulent Oligarch")
      s = pass_until(s, at(1, :main1))
      s = State.update_player(s, second, &%{&1 | life: 19})
      s = State.event(s, {:lose_life, second, 1})
      s = s |> pass_until(&(&1.step == :end and &1.stack != [])) |> resolve()
      assert [_clue] = Enum.filter(s.battlefield, &(&1.card.name == "Clue"))
    end

    test "no Clue when no opponent lost life" do
      {s, first, _second} = start()
      {_teysa, s} = put(s, first, "Teysa, Opulent Oligarch")
      s = pass_until(s, &(&1.step == :end and (&1.stack != [] or &1.priority != nil)))
      s = resolve(s)
      assert [] = Enum.filter(s.battlefield, &(&1.card.name == "Clue"))
    end

    test "a Spirit for the first Clue put into a graveyard each turn, not the second" do
      {s, first, _second} = start()
      s = lands(s, first, "Plains", 4)
      {_teysa, s} = put(s, first, "Teysa, Opulent Oligarch")
      {clue, s} = put(s, first, "Plains", card: Card.get_any("Clue"))
      {clue2, s} = put(s, first, "Plains", card: Card.get_any("Clue"))
      s = pass_until(s, at(1, :main1))
      s = s |> act!({:activate, clue, 0}) |> pay() |> resolve() |> resolve()
      s = s |> act!({:activate, clue2, 0}) |> pay() |> resolve() |> resolve()
      assert [_spirit] = Enum.filter(s.battlefield, &(:spirit in &1.card.subtypes))
    end
  end
end
