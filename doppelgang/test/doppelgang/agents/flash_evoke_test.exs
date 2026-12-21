defmodule Doppelgang.Agents.FlashEvokeTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State
  alias Doppelgang.Agents.Rules

  defp choice(s, opts \\ []) do
    decision = decision(s)
    view = Doppelgang.view(s, decision.player)
    {action, _} = Rules.choose(view, decision, Rules.init(decision.player, opts))
    assert action in decision.options
    action
  end

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  describe "evoke" do
    test "taken when the enters trigger kills more than the two cards are worth" do
      {s, first, second} = start()
      {_, s} = put(s, second, "Grizzly Bears")
      {_, s} = put(s, second, "Grizzly Bears")
      {fury, s} = give(s, first, "Fury")
      {_, s} = give(s, first, "Lightning Bolt")
      s = main(s, first)

      assert choice(s, enable: [:evoke]) == {:cast_with, fury, :evoke}
      refute choice(s, disable: [:evoke]) == {:cast_with, fury, :evoke}
    end

    test "not taken against one small creature" do
      {s, first, second} = start()
      {_, s} = put(s, second, "Savannah Lions")
      {fury, s} = give(s, first, "Fury")
      {_, s} = give(s, first, "Lightning Bolt")
      s = main(s, first)

      refute choice(s, enable: [:evoke]) == {:cast_with, fury, :evoke}
    end

    test "weighing divided damage copes with a planeswalker at 0 loyalty" do
      {s, first, second} = start()
      {_, s} = put(s, second, "Grizzly Bears")
      {vraska, s} = put(s, second, "Vraska, Golgari Queen")
      {_, s} = give(s, first, "Fury")
      {_, s} = give(s, first, "Lightning Bolt")
      s = main(s, first)
      s = State.update_permanent(s, vraska, &%{&1 | counters: Map.put(&1.counters, :loyalty, 0)})

      assert choice(s, enable: [:evoke])
    end
  end

  describe "flash creatures that counter" do
    test "cast in response to a creature spell, as a counterspell is" do
      {s, first, second} = start()
      s = lands(s, first, "Plains", 5)
      s = lands(s, second, "Island", 2)
      s = lands(s, second, "Forest", 2)
      {angel, s} = give(s, first, "Serra Angel")
      {snake, s} = give(s, second, "Mystic Snake")
      s = main(s, first)
      s = cast(s, angel)
      s = act!(s, :pass)

      assert decision(s).player == second
      assert choice(s) == {:cast, snake}
    end
  end
end
