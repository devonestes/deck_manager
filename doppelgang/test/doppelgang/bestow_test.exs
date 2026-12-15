defmodule Doppelgang.BestowTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, State}

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp o(s, id), do: State.permanent(s, id)
  defp pt(s, id), do: Characteristics.power_toughness(s, o(s, id))
  defp hydra(s), do: Enum.find(s.battlefield, &(&1.card.name == "Nyxborn Hydra"))

  test "Nyxborn Hydra cast normally is a creature with X +1/+1 counters" do
    {s, first, _} = start()
    {card, s} = give(s, first, "Nyxborn Hydra")
    s = s |> lands(first, "Forest", 3) |> main(first)
    s = s |> act!({:cast, card}) |> act!({:x, 2}) |> pay() |> resolve()
    h = hydra(s)
    assert Characteristics.creature?(s, h)
    assert pt(s, h.id) == {2, 3}
  end

  describe "bestow (702.103)" do
    test "a bestowed spell is an Aura spell, not a creature spell: prowess triggers (702.103b)" do
      {s, first, _} = start()
      {swiftspear, s} = put(s, first, "Monastery Swiftspear")
      {card, s} = give(s, first, "Nyxborn Hydra")
      s = s |> lands(first, "Forest", 4) |> main(first)
      s = s |> act!({:cast_with, card, :bestow}) |> act!({:x, 2})
      s = s |> act!({:target, {:permanent, swiftspear}}) |> pay()
      assert Enum.any?(s.stack, &match?(%{card: %{name: "Monastery Swiftspear"}}, &1))
    end

    test "cast for its bestow cost it's an Aura giving +1/+1 per counter, reach and trample" do
      {s, first, _} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      {card, s} = give(s, first, "Nyxborn Hydra")
      s = s |> lands(first, "Forest", 4) |> main(first)
      assert {:cast_with, card, :bestow} in options(s)
      s = s |> act!({:cast_with, card, :bestow}) |> act!({:x, 2})
      s = s |> act!({:target, {:permanent, bears}}) |> pay()
      [spell] = s.stack
      refute Doppelgang.Card.creature?(spell.card)
      s = resolve(s)
      h = hydra(s)
      refute Characteristics.creature?(s, h)
      assert h.attached_to == bears
      assert h.counters == %{p1p1: 2}
      assert pt(s, bears) == {4, 4}
      assert Characteristics.has?(s, o(s, bears), :trample)
      assert Characteristics.has?(s, o(s, bears), :reach)
    end

    test "when the creature leaves, the Aura becomes an enchantment creature (702.103f)" do
      {s, first, _} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      {card, s} = give(s, first, "Nyxborn Hydra")
      s = s |> lands(first, "Forest", 4) |> main(first)
      s = s |> act!({:cast_with, card, :bestow}) |> act!({:x, 2})
      s = s |> act!({:target, {:permanent, bears}}) |> pay() |> resolve()
      {_, s} = State.leave_battlefield(s, o(s, bears), :graveyard)
      # State-based actions (704.5m) are checked as a player would receive priority.
      s = Doppelgang.Turn.give_priority(s, first)
      h = hydra(s)
      assert Characteristics.creature?(s, h)
      assert h.attached_to == nil
      assert pt(s, h.id) == {2, 3}
    end

    test "with its target gone, the bestowed spell resolves as a creature (702.103e)" do
      {s, first, second} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      {card, s} = give(s, first, "Nyxborn Hydra")
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = s |> lands(first, "Forest", 4) |> lands(second, "Mountain", 1) |> main(first)
      s = s |> act!({:cast_with, card, :bestow}) |> act!({:x, 2})
      s = s |> act!({:target, {:permanent, bears}}) |> pay()
      s = s |> act!(:pass) |> act!({:cast, bolt}) |> act!({:target, {:permanent, bears}}) |> pay()
      s = resolve(s)
      refute on_battlefield?(s, bears)
      h = hydra(s)
      assert Characteristics.creature?(s, h)
      assert h.counters == %{p1p1: 2}
    end

    test "a bestowed Hydra that dies is the Hydra card in the graveyard" do
      {s, first, _} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      {card, s} = give(s, first, "Nyxborn Hydra")
      s = s |> lands(first, "Forest", 4) |> main(first)
      s = s |> act!({:cast_with, card, :bestow}) |> act!({:x, 2})
      s = s |> act!({:target, {:permanent, bears}}) |> pay() |> resolve()
      {_, s} = State.leave_battlefield(s, hydra(s), :graveyard)
      [dead] = State.player(s, first).graveyard |> Enum.filter(&(&1.card.name == "Nyxborn Hydra"))
      assert Doppelgang.Card.creature?(dead.card)
    end
  end
end
