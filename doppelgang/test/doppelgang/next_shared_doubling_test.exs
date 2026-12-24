defmodule Doppelgang.NextSharedDoublingTest do
  # 701.10a-b: doubling a creature's power, or its power and toughness, until end of turn.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.State

  test "Roar of Endless Song's third chapter: each creature you control, power and toughness" do
    {s, a, b} = table()
    {saga, s} = put(s, a, "Roar of Endless Song", counters: %{lore: 2})
    {bears, s} = put(s, a, "Grizzly Bears", counters: %{p1p1: 1})
    {theirs, s} = put(s, b, "Grizzly Bears")
    assert saga
    # The lore counter after its controller's next draw step.
    s = s |> pass_until(at(3, :main1)) |> finish()
    assert size(s, bears) == {6, 6}
    assert size(s, theirs) == {2, 2}
    # Until end of turn.
    s = pass_until(s, at(4, :main1))
    assert size(s, bears) == {3, 3}
  end

  test "Dragonclaw Strike: doubled, then it fights" do
    {s, a, b} = table()
    s = lands(s, a, "Forest", 6)
    {bears, s} = put(s, a, "Grizzly Bears")
    {wurm, s} = put(s, b, "Colossal Dreadmaw")
    {strike, s} = give(s, a, "Dragonclaw Strike")
    s = s |> cast(strike, [{:permanent, bears}, {:permanent, wurm}]) |> finish()
    # A 4/4 that has taken 6 from a 6/6 it dealt 4 to.
    refute on_battlefield?(s, bears)
    assert State.permanent(s, wurm).damage == 4
  end

  test "Tifa Lockhart: her power, for each land that enters" do
    {s, a, _} = table()
    {tifa, s} = put(s, a, "Tifa Lockhart")
    {forest, s} = give(s, a, "Forest")
    s = s |> act!({:play_land, forest}) |> finish()
    assert size(s, tifa) == {2, 2}
  end
end
