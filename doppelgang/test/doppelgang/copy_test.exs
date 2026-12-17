defmodule Doppelgang.CopyTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Characteristics, State}

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  # Resolves everything, putting triggers on the stack in the order offered.
  defp settle(s) do
    s = resolve(s)

    case s.pending && decision(s) do
      %{kind: :order_triggers, options: [first | _]} -> s |> act!(first) |> settle()
      _ -> s
    end
  end

  defp named(s, name), do: Enum.filter(s.battlefield, &(&1.card.name == name))

  describe "offspring (702.175a)" do
    test "paid, a 1/1 token copy enters, and is another creature entering" do
      {s, first, second} = start()
      {agate, s} = give(s, first, "Agate Instigator")
      s = lands(s, first, "Mountain", 4)
      s = main(s, first) |> act!({:cast, agate})
      assert %{kind: :offspring} = decision(s)
      s = s |> act!({:offspring, 1}) |> pay() |> resolve()

      assert [original, token] = named(s, "Agate Instigator")
      assert token.token and not original.token
      assert Characteristics.power_toughness(s, token) == {1, 1}
      assert Characteristics.power_toughness(s, original) == {1, 3}
      # The original's trigger sees the token enter; the token has the trigger too.
      assert life(s, second) == 19
    end

    test "not paid, no copy" do
      {s, first, _} = start()
      {agate, s} = give(s, first, "Agate Instigator")
      s = lands(s, first, "Mountain", 4)
      s = main(s, first) |> act!({:cast, agate}) |> act!({:offspring, 0}) |> pay() |> resolve()
      assert [_] = named(s, "Agate Instigator")
    end
  end

  describe "squad (702.157a)" do
    test "a copy for each time it was paid; the copies weren't cast, so make none" do
      {s, first, _} = start()
      {infiltrator, s} = give(s, first, "Sicarian Infiltrator")
      s = lands(s, first, "Island", 7)
      hand = length(State.hand(main(s, first), first))
      s = main(s, first) |> act!({:cast, infiltrator})
      assert %{kind: :squad, options: [{:squad, 2}, {:squad, 1}, {:squad, 0}]} = decision(s)
      s = s |> act!({:squad, 2}) |> pay() |> settle()
      assert [_, _, _] = named(s, "Sicarian Infiltrator")
      # Each drew a card as it entered.
      assert length(State.hand(s, first)) == hand - 1 + 3
    end
  end

  describe "prototype (702.160a, 718)" do
    test "cast prototyped it's a red 2/2 with mana value 5, and so are its copies" do
      {s, first, _} = start()
      {battalion, s} = give(s, first, "Skitterbeam Battalion")
      s = lands(s, first, "Mountain", 5)
      s = main(s, first)
      assert {:cast_with, battalion, :prototype} in options(s)
      s = s |> act!({:cast_with, battalion, :prototype}) |> pay() |> resolve()
      assert [_, _, _] = copies = named(s, "Skitterbeam Battalion")

      for o <- copies do
        assert Characteristics.power_toughness(s, o) == {2, 2}
        assert Card.mana_value(o.card) == 5
        assert Card.colours(o.card) == [:R]
      end
    end

    test "a prototyped permanent is the printed card again in its owner's graveyard" do
      {s, first, _} = start()
      {battalion, s} = give(s, first, "Skitterbeam Battalion")
      s = lands(s, first, "Mountain", 5)
      s = s |> main(first) |> act!({:cast_with, battalion, :prototype}) |> pay() |> resolve()
      [o | _] = named(s, "Skitterbeam Battalion")
      s = State.sacrifice(s, first, o)
      assert [%{card: %{power: 4, mana_cost: [9]}}] = State.player(s, first).graveyard
    end
  end
end
