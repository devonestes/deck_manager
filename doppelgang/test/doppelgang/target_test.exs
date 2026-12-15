defmodule Doppelgang.TargetTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, State}

  defp ready(card, lands) do
    {s, first, second} = start()
    s = Enum.reduce(lands, s, fn {name, n}, s -> lands(s, first, name, n) end)
    {id, s} = give(s, first, card)
    {pass_until(s, at(1, :main1)), first, second, id}
  end

  defp targets(s), do: for({:target, t} <- options(s), do: t)

  test "Doom Blade can't target a black creature, Sunlance a white one (105.2)" do
    {s, _, second, blade} = ready("Doom Blade", [{"Swamp", 2}])
    {rats, s} = put(s, second, "Typhoid Rats")
    {bears, s} = put(s, second, "Grizzly Bears")
    s = act!(s, {:cast, blade})
    assert {:permanent, bears} in targets(s)
    refute {:permanent, rats} in targets(s)

    {s, _, second, sunlance} = ready("Sunlance", [{"Plains", 1}])
    {lions, s} = put(s, second, "Savannah Lions")
    {bears, s} = put(s, second, "Grizzly Bears")
    s = act!(s, {:cast, sunlance})

    assert targets(s) |> Enum.filter(&match?({:permanent, _}, &1)) |> Enum.sort() ==
             Enum.sort([{:permanent, bears}] ++ own_creatures(s))

    refute {:permanent, lions} in targets(s)
  end

  test "Go for the Throat can't target an artifact creature" do
    {s, _, second, throat} = ready("Go for the Throat", [{"Swamp", 2}])
    {myr, s} = put(s, second, "Perilous Myr")
    {bears, s} = put(s, second, "Grizzly Bears")
    s = act!(s, {:cast, throat})
    assert targets(s) == [{:permanent, bears}]
    refute {:permanent, myr} in targets(s)
  end

  test "Cut Down needs total power and toughness 5 or less, checked again as it resolves (608.2b)" do
    {s, _first, second, cut} = ready("Cut Down", [{"Swamp", 1}])
    {bears, s} = put(s, second, "Grizzly Bears")
    {_angel, s} = put(s, second, "Serra Angel")
    s = act!(s, {:cast, cut})
    assert targets(s) == [{:permanent, bears}]

    # Giant Growth in response makes the Bears 5/5: Cut Down no longer has a legal target.
    {s, first, second, cut} = ready("Cut Down", [{"Swamp", 1}])
    {bears, s} = put(s, second, "Grizzly Bears")
    s = lands(s, second, "Forest", 1)
    {growth, s} = give(s, second, "Giant Growth")
    s = cast(s, cut, [{:permanent, bears}]) |> act!(:pass)
    assert s.priority == second
    s = s |> cast(growth, [{:permanent, bears}]) |> resolve()
    assert Characteristics.power(s, State.permanent(s, bears)) == 5
    s = resolve(s)
    assert on_battlefield?(s, bears)
    assert "Cut Down" in graveyard(s, first)
  end

  test "Snakeskin Veil targets only a creature its caster controls" do
    {s, first, second, veil} = ready("Snakeskin Veil", [{"Forest", 1}])
    {mine, s} = put(s, first, "Grizzly Bears")
    {_theirs, s} = put(s, second, "Grizzly Bears")
    s = act!(s, {:cast, veil})
    assert targets(s) == [{:permanent, mine}]
    s = s |> act!({:target, {:permanent, mine}}) |> pay() |> resolve()
    bears = State.permanent(s, mine)
    assert bears.counters == %{p1p1: 1}
    assert Characteristics.has?(s, bears, :hexproof)
  end

  test "Territorial Hammerskull taps a creature an opponent controls when it attacks" do
    {s, first, second} = start()
    {skull, s} = put(s, first, "Territorial Hammerskull")
    {_own, s} = put(s, first, "Wall of Wood")
    {bears, s} = put(s, second, "Grizzly Bears")
    s = to_attacks(s) |> act!({:attack, skull}) |> act!(:done)
    assert decision(s).kind == :target and targets(s) == [{:permanent, bears}]
    s = s |> act!({:target, {:permanent, bears}}) |> resolve()
    assert State.permanent(s, bears).tapped
  end

  test "Flesh Burrower gives another creature its controller controls deathtouch" do
    {s, first, second} = start()
    {burrower, s} = put(s, first, "Flesh Burrower")
    {bears, s} = put(s, first, "Grizzly Bears")
    {_theirs, s} = put(s, second, "Grizzly Bears")
    s = to_attacks(s) |> act!({:attack, burrower}) |> act!(:done)
    assert targets(s) == [{:permanent, bears}]
    s = s |> act!({:target, {:permanent, bears}}) |> resolve()
    assert Characteristics.has?(s, State.permanent(s, bears), :deathtouch)
  end

  test "an attack trigger with no legal target is removed from the stack (603.3d)" do
    {s, first, _} = start()
    {skull, s} = put(s, first, "Territorial Hammerskull")
    s = to_attacks(s) |> act!({:attack, skull}) |> act!(:done)
    assert s.stack == []
  end

  defp own_creatures(s),
    do:
      for(
        o <- s.battlefield,
        o.controller == s.active,
        o.card.types == [:creature],
        do: {:permanent, o.id}
      )
end
