defmodule Doppelgang.OrnithoptersW2Test do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp cast_plain(s, id) do
    s = act!(s, {:cast, id})
    s = if decision(s).kind == :buyback, do: act!(s, :no_buyback), else: s
    pay(s)
  end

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

  describe "storm (702.40)" do
    test "casting it copies it for each spell cast before it this turn" do
      {s, first, _} = start()
      s = lands(s, first, "Mountain", 6)
      {bears, s} = put(s, first, "Grizzly Bears")
      {haze1, s} = give(s, first, "Haze of Rage")
      {haze2, s} = give(s, first, "Haze of Rage")
      s = s |> main(first) |> cast_plain(haze1) |> resolve() |> cast_plain(haze2)
      assert [%{card: %{name: "Haze of Rage"}} | _] = s.stack
      s = resolve(s)
      assert s.stack == []
      assert Doppelgang.Characteristics.power(s, State.permanent(s, bears)) == 5
    end

    test "the first spell of the turn has nothing to copy" do
      {s, first, _} = start()
      s = lands(s, first, "Mountain", 2)
      {haze, s} = give(s, first, "Haze of Rage")
      s = s |> main(first) |> cast_plain(haze)
      assert length(s.stack) == 1
    end
  end
end
