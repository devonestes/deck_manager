defmodule Doppelgang.OnAStickAdventuresTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  test "Chop Down: only a creature with power 4 or greater can be targeted" do
    {s, first, second} = start()
    {bears, s} = put(s, second, "Grizzly Bears")
    {dreadmaw, s} = put(s, second, "Colossal Dreadmaw")
    {killer, s} = give(s, first, "Giant Killer")
    s = s |> lands(first, "Plains", 3) |> main(first)
    s = act!(s, {:cast_with, killer, :adventure})
    assert {:target, {:permanent, dreadmaw}} in options(s)
    refute {:target, {:permanent, bears}} in options(s)
    s = s |> act!({:target, {:permanent, dreadmaw}}) |> pay() |> resolve()
    refute on_battlefield?(s, dreadmaw)
  end

  test "Cast Off destroys every creature that isn't a Giant (701.8a)" do
    {s, first, second} = start()
    {bears, s} = put(s, second, "Grizzly Bears")
    {mine, s} = put(s, first, "Grizzly Bears")
    {giant, s} = put(s, first, "Realm-Cloaked Giant")
    {card, s} = give(s, first, "Realm-Cloaked Giant")
    s = s |> lands(first, "Plains", 5) |> main(first)
    s = s |> act!({:cast_with, card, :adventure}) |> pay() |> resolve()
    refute on_battlefield?(s, bears)
    refute on_battlefield?(s, mine)
    assert on_battlefield?(s, giant)
  end
end
