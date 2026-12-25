defmodule Doppelgang.NextEnvGamesTest do
  # What games with the cards of the Peasant Cube, the Temur Cube, Reality Fracture and Final
  # Fantasy stopped on.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Audit, State}

  test "a spell with other targets for a promised gift, and no mana for it, can't be cast" do
    {s, a, _} = table()
    {cure, s} = give(s, a, "Dewdrop Cure")
    refute {:cast, cure} in options(s)
    s = lands(s, a, "Plains", 3)
    assert {:cast, cure} in options(s)
  end

  test "mana an effect has a player keep is no fault when a step ends with it (500.4)" do
    {s, a, _} = table()
    {_, s} = put(s, a, "Birgi, God of Storytelling")
    s = lands(s, a, "Mountain", 1)
    {bolt, s} = give(s, a, "Lightning Bolt")
    before = s |> cast(bolt, [{:player, a}]) |> finish()
    assert State.player(before, a).mana == %{R: 1}
    s = pass_until(before, at(1, :end))
    assert State.player(s, a).mana == %{R: 1}
    refute Enum.any?(Audit.check(Audit.start(before), before, s), &match?({:mana_kept, _}, &1))

    # Mana nothing keeps would be one.
    kept = State.update_player(s, a, &%{&1 | kept_mana: %{}})
    assert Enum.any?(Audit.check(Audit.start(before), before, kept), &match?({:mana_kept, _}, &1))
  end
end
