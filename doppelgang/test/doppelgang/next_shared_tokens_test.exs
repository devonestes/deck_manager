defmodule Doppelgang.NextSharedTokensTest do
  # Tokens: several different ones from one instruction, one of two kinds, a predefined one
  # for the controller of what was destroyed.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.Characteristics
  alias Doppelgang.State

  defp tokens(s, p), do: for(o <- s.battlefield, o.controller == p, o.token, do: o)

  defp bolt(s, a, target) do
    s = lands(s, a, "Mountain", 1)
    {bolt, s} = give(s, a, "Lightning Bolt")
    s |> cast(bolt, [target]) |> finish()
  end

  test "Trostani's Summoner: a Knight, a Centaur and a Rhino" do
    {s, a, _} = table()
    s = s |> lands(a, "Forest", 6) |> lands(a, "Plains", 1)
    {summoner, s} = give(s, a, "Trostani's Summoner")
    s = s |> cast(summoner) |> finish()

    made =
      for o <- tokens(s, a) do
        {o.card.subtypes, Characteristics.power(s, o), Characteristics.toughness(s, o),
         o.card.keywords}
      end

    assert Enum.sort(made) ==
             Enum.sort([
               {[:knight], 2, 2, [:vigilance]},
               {[:centaur], 3, 3, []},
               {[:rhino], 4, 4, [:trample]}
             ])
  end

  test "Triplicate Titan dying: three Golems, one with each of its keywords" do
    {s, a, _} = table()
    {titan, s} = put(s, a, "Triplicate Titan", damage: 6)
    s = bolt(s, a, {:permanent, titan})
    made = tokens(s, a)
    assert length(made) == 3
    assert Enum.all?(made, &(&1.card.subtypes == [:golem] and :artifact in &1.card.types))

    assert made |> Enum.flat_map(& &1.card.keywords) |> Enum.sort() == [
             :flying,
             :trample,
             :vigilance
           ]
  end

  test "Tireless Provisioner: a Food or a Treasure, as its controller chooses" do
    {s, a, _} = table()
    {_, s} = put(s, a, "Tireless Provisioner")
    {forest, s} = give(s, a, "Forest")
    s = act!(s, {:play_land, forest})

    s =
      finish(s, fn d ->
        if d.kind == :choose_quality, do: {:choose, "Treasure"}, else: hd(d.options)
      end)

    assert [treasure] = tokens(s, a)
    assert treasure.card.subtypes == [:treasure]

    # The rules agent chooses one too.
    {s, a, _} = table()
    {_, s} = put(s, a, "Tireless Provisioner")
    {forest, s} = give(s, a, "Forest")
    s = s |> act!({:play_land, forest}) |> pass_until(&(decision(&1).kind == :choose_quality))
    agent = Doppelgang.Agents.Rules.init(a, deck: List.duplicate("Forest", 60))
    {choice, _} = Doppelgang.Agents.Rules.choose(Doppelgang.view(s, a), decision(s), agent)
    assert choice in options(s)
    assert [_] = s |> act!(choice) |> finish() |> tokens(a)
  end

  test "Vraska: with six lands, destroys a permanent; its controller creates a Treasure" do
    {s, a, b} = table()
    s = s |> lands(a, "Swamp", 5) |> lands(a, "Forest", 1)
    {bears, s} = put(s, b, "Grizzly Bears")
    {vraska, s} = give(s, a, "Vraska, the Cutting Glare")
    s = s |> act!({:cast, vraska}) |> pay() |> finish()
    refute on_battlefield?(s, bears)
    assert [treasure] = tokens(s, b)
    assert treasure.card.subtypes == [:treasure]
    assert tokens(s, a) == []
  end

  test "Cityscape Leveler attacking: destroys a nonland permanent for a tapped Powerstone" do
    {s, a, b} = table()
    {leveler, s} = put(s, a, "Cityscape Leveler")
    {bears, s} = put(s, b, "Grizzly Bears")
    s = s |> to_attacks() |> act!({:attack, leveler}) |> act!(:done)
    s = s |> act!({:target, {:permanent, bears}}) |> finish()
    refute on_battlefield?(s, bears)
    assert [stone] = tokens(s, b)
    assert stone.card.subtypes == [:powerstone] and stone.tapped
    # Its mana is for artifact spells and abilities, not other spells.
    assert [%{rider: %{not_on: {:spell, [not_type: :artifact]}}}] = stone.card.abilities
    assert State.permanent(s, leveler)
  end
end
