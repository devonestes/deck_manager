defmodule Doppelgang.ImpendingTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, State}

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp overlord(s), do: Enum.find(s.battlefield, &(&1.card.name == "Overlord of the Mistmoors"))
  defp insects(s), do: Enum.count(s.battlefield, &(&1.card.name == "Insect 2/1"))

  defp impended(s, p) do
    {card, s} = give(s, p, "Overlord of the Mistmoors")
    s = s |> lands(p, "Plains", 4) |> main(p)
    assert {:cast_with, card, :impending} in options(s)
    s |> act!({:cast_with, card, :impending}) |> pay() |> resolve()
  end

  describe "impending (702.176)" do
    test "cast for its impending cost it enters with time counters and isn't a creature" do
      {s, first, _} = start()
      s = impended(s, first)
      o = overlord(s)
      assert o.counters == %{time: 4}
      refute Characteristics.creature?(s, o)
      assert :enchantment in Characteristics.types(s, o)
      # Its "whenever this permanent enters" ability still triggers.
      assert insects(s) == 2
    end

    test "a time counter is removed at the beginning of its controller's end step" do
      {s, first, _} = start()
      s = impended(s, first)
      s = pass_until(s, &(&1.step == :cleanup or &1.turn == 2))
      assert overlord(s).counters == %{time: 3}
      s = pass_until(s, &(&1.turn == 2 and &1.step == :cleanup))
      assert overlord(s).counters == %{time: 3}
    end

    test "with the last time counter removed it's a creature" do
      {s, first, _} = start()
      s = impended(s, first)
      s = State.update_permanent(s, overlord(s).id, &%{&1 | counters: %{time: 1}})
      s = pass_until(s, &(&1.turn == 2))
      o = overlord(s)
      assert o.counters == %{}
      assert Characteristics.creature?(s, o)
      assert Characteristics.power_toughness(s, o) == {6, 6}
    end

    test "anywhere else it's the printed card again" do
      {s, first, _} = start()
      s = impended(s, first)
      {_, s} = State.leave_battlefield(s, overlord(s), :graveyard)
      [card] = State.player(s, first).graveyard
      assert Doppelgang.Card.creature?(card.card)
    end

    test "cast normally it's a creature with no time counters" do
      {s, first, _} = start()
      {card, s} = give(s, first, "Overlord of the Mistmoors")
      s = s |> lands(first, "Plains", 7) |> main(first)
      s = s |> act!({:cast, card}) |> pay() |> resolve()
      o = overlord(s)
      assert o.counters == %{}
      assert Characteristics.creature?(s, o)
    end
  end

  test "Overlord of the Balemurk mills four, then may return a non-Avatar creature card" do
    decks = List.duplicate(List.duplicate("Grizzly Bears", 60), 2)
    {s, first, _} = start(decks)
    {card, s} = give(s, first, "Overlord of the Balemurk")
    # An Avatar creature card in the graveyard can't be returned.
    {avatar, s} = give(s, first, "Overlord of the Floodpits")
    {_, s} = State.move(s, first, :hand, avatar, :graveyard)
    s = s |> lands(first, "Swamp", 2) |> main(first)
    s = s |> act!({:cast_with, card, :impending}) |> pay() |> resolve()
    assert %{kind: :may} = decision(s)
    s = act!(s, :yes)
    assert %{kind: :graveyard_take, options: options} = decision(s)
    graveyard = State.player(s, first).graveyard
    assert length(graveyard) == 5
    [avatar] = for o <- graveyard, o.card.name == "Overlord of the Floodpits", do: o.id
    [bears | _] = for o <- graveyard, o.card.name == "Grizzly Bears", do: o.id
    assert {:take, [bears]} in options
    refute {:take, [avatar]} in options
    hand = length(State.hand(s, first))
    s = s |> act!({:take, [bears]}) |> resolve()
    assert length(State.hand(s, first)) == hand + 1
    assert length(State.player(s, first).graveyard) == 4
  end
end
