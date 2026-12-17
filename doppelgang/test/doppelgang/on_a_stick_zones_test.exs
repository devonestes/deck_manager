defmodule Doppelgang.OnAStickZonesTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  defp hand_size(s, p), do: length(State.hand(s, p))

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  describe "Greasewrench Goblin: discard up to two cards, then draw that many" do
    defp exhaust(s, first) do
      {goblin, s} = put(s, first, "Greasewrench Goblin")
      s = s |> lands(first, "Mountain", 3) |> main(first)
      {goblin, s |> act!({:activate, goblin, 0}) |> pay() |> resolve()}
    end

    test "discarding two draws two" do
      {s, first, _} = start()
      {a, s} = give(s, first, "Lightning Bolt")
      {b, s} = give(s, first, "Shock")
      {_goblin, s} = exhaust(s, first)
      assert %{kind: :discard, options: options} = decision(s)
      assert :done in options
      size = hand_size(s, first)
      s = s |> act!({:discard, a}) |> act!({:discard, b})
      assert hand_size(s, first) == size
      assert "Lightning Bolt" in graveyard(s, first) and "Shock" in graveyard(s, first)
    end

    test "discarding one draws one; none draws none" do
      {s, first, _} = start()
      {a, s} = give(s, first, "Lightning Bolt")
      {_b, s} = give(s, first, "Shock")
      {goblin, s} = exhaust(s, first)
      size = hand_size(s, first)
      s = s |> act!({:discard, a}) |> act!(:done)
      assert hand_size(s, first) == size
      assert State.permanent(s, goblin).counters == %{p1p1: 1}

      {s, first, _} = start()
      {_a, s} = give(s, first, "Lightning Bolt")
      {_goblin, s} = exhaust(s, first)
      size = hand_size(s, first)
      s = act!(s, :done)
      assert hand_size(s, first) == size
    end
  end

  test "\"up to two cards\" is the Object grammar's count, not a new term" do
    {:ok, card, _} =
      Doppelgang.Oracle.parse("""
      Test {R}
      Sorcery
      Discard up to two cards, then draw that many cards.
      """)

    assert card.spell.effects == [{:discard, {0, 2}, :you}, {:draw, {:amount, :this_way}, :you}]
  end
end
