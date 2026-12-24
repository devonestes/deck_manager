defmodule Doppelgang.NextSharedNamedTokensTest do
  # Tokens with names and quoted abilities (111.4), land creature tokens (305.6), and mana a
  # tapped token adds again (106.12a).
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp tokens(s, p), do: for(o <- s.battlefield, o.controller == p, o.token, do: o)

  test "Kwia Vigorbloom: a Lotus when you gain life, once each turn" do
    {s, a, _} = table()
    {_, s} = put_all(s, a, ["Kwia Vigorbloom", "Koth of the Homestead", "Koth of the Homestead"])
    {forest, s} = give(s, a, "Forest")
    s = s |> act!({:play_land, forest}) |> finish()
    assert [lotus] = tokens(s, a)
    assert lotus.card.name == "Lotus" and lotus.card.types == [:artifact]
    adds = for %{add: add} <- Characteristics.abilities(s, lotus), do: add
    assert %{G: 3} in adds and length(adds) == 5
  end

  test "Roxanne, Starfall Savant: a tapped Meteorite that deals 2; artifact tokens' mana again" do
    {s, a, b} = table()
    s = rich(s, a, 1)
    {roxanne, s} = give(s, a, "Roxanne, Starfall Savant")
    s = cast(s, roxanne)
    s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :target))
    s = s |> act!({:target, {:player, b}}) |> finish()
    assert life(s, b) == 18
    assert [%{tapped: true, card: %{name: "Meteorite"}} = rock] = tokens(s, a)
    # All five lands are tapped: the Meteorite alone pays {1}{G}.
    s = State.update_permanent(s, rock.id, &%{&1 | tapped: false})
    {bears, s} = give(s, a, "Grizzly Bears")
    assert {:cast, bears} in options(s)
    s = s |> cast(bears) |> finish()
    assert [_] = mine(s, a, "Grizzly Bears")
  end

  test "Roxanne, Starfall Savant: another Meteorite as she attacks" do
    {s, a, b} = table()
    {roxanne, s} = put(s, a, "Roxanne, Starfall Savant")
    s = s |> to_attacks() |> attack([roxanne])
    assert decision(s).kind == :target
    s = s |> act!({:target, {:player, b}}) |> finish()
    assert life(s, b) == 18
    assert [%{tapped: true, card: %{name: "Meteorite"}}] = tokens(s, a)
  end

  test "Verdant Kraken: a 3/3 Forest Tentacle land creature in each player's upkeep" do
    {s, a, _} = table()
    {_, s} = put(s, a, "Verdant Kraken")
    s = pass_until(s, at(2, :draw))
    assert [tentacle] = tokens(s, a)
    assert tentacle.card.types == [:land, :creature] and size(s, tentacle.id) == {3, 3}
    assert [%{add: %{G: 1}}] = Characteristics.abilities(s, tentacle)
  end
end
