defmodule Doppelgang.OnAStickR4QuickTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Object, State}

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  describe "Aven Interrupter" do
    test "exiles target spell, plotted; its owner pays {2} more to cast it from exile" do
      {s, first, second} = start()
      s = s |> lands(first, "Forest", 2) |> lands(second, "Plains", 3)
      {bears, s} = give(s, first, "Grizzly Bears")
      {aven, s} = give(s, second, "Aven Interrupter")
      s = s |> main(first) |> cast(bears) |> act!(:pass)
      s = cast(s, aven)
      s = s |> act!(:pass) |> act!(:pass)
      assert [{:target, {:spell, _}} = target] = options(s)
      s = s |> act!(target) |> resolve()

      assert [%{card: %{name: "Grizzly Bears"}, may_cast: {:plotted, 1}, id: bears}] =
               State.player(s, first).exile

      assert Enum.any?(s.battlefield, &(&1.card.name == "Aven Interrupter"))

      s = pass_until(s, at(3, :main1))
      assert {:cast_with, bears, :plotted} in options(s)
      s = s |> act!({:cast_with, bears, :plotted}) |> pay() |> resolve()
      assert Enum.any?(s.battlefield, &(&1.card.name == "Grizzly Bears"))
      # Free, but {2} more from exile: both Forests.
      assert Enum.count(s.battlefield, &(&1.controller == first and &1.tapped)) == 2
    end
  end

  defp stack_library(s, p, names) do
    {objects, next} =
      Enum.map_reduce(names, s.next_id, fn name, id ->
        {%Object{id: id, card: Card.get(name), owner: p, controller: p}, id + 1}
      end)

    s
    |> State.update_player(p, &%{&1 | library: objects ++ &1.library})
    |> Map.put(:next_id, next)
  end

  describe "Wildsear, Scouring Maw" do
    test "an enchantment spell cast from hand has cascade; a creature spell doesn't" do
      {s, first, _} = start()
      {_wildsear, s} = put(s, first, "Wildsear, Scouring Maw")
      s = s |> lands(first, "Swamp", 3) |> lands(first, "Forest", 2)
      s = stack_library(s, first, ["Forest", "Phyrexian Arena", "Grizzly Bears"])
      {arena, s} = give(s, first, "Phyrexian Arena")
      s = s |> main(first) |> cast(arena)
      assert [%{ability: %{}}, %{ability: nil}] = s.stack
      s = s |> act!(:pass) |> act!(:pass)
      assert %{kind: :may, context: %{action: [{:cast_card, _, :free}]}} = decision(s)
      s = s |> act!(:yes) |> pay() |> resolve()
      names = for o <- s.battlefield, o.controller == first, do: o.card.name
      assert "Grizzly Bears" in names and "Phyrexian Arena" in names

      # A creature spell from hand has no cascade.
      {bears, s} = give(s, first, "Grizzly Bears")
      s = s |> State.update_player(first, &%{&1 | lands_played: 1}) |> cast(bears)
      assert [%{ability: nil}] = s.stack
    end
  end
end
