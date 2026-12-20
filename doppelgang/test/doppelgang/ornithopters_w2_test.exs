defmodule Doppelgang.OrnithoptersW2Test do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  describe "improvise (702.126)" do
    test "tapping artifacts pays generic mana, never a coloured symbol" do
      {s, first, _} = start()
      s = lands(s, first, "Island", 2)
      {engineer, s} = give(s, first, "Reverse Engineer")
      {b1, s} = put(s, first, "Grim Bauble")
      {b2, s} = put(s, first, "Grim Bauble")
      {b3, s} = put(s, first, "Grim Bauble")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> main(first) |> act!({:cast, engineer})
      assert {:convoke, b1} in options(s)
      refute {:convoke, bears} in options(s)
      s = s |> act!({:convoke, b1}) |> act!({:convoke, b2}) |> act!({:convoke, b3})
      assert State.permanent(s, b1).tapped
      assert %{context: %{cost: [:U, :U]}} = decision(s)
    end
  end
end
