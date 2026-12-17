defmodule Doppelgang.OnAStickR4QuickTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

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
end
