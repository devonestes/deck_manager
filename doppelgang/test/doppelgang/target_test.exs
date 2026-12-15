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

  describe "permanents, spells and cards of some types" do
    test "Exclude targets only a creature spell" do
      {s, first, second} = start()
      s = s |> lands(first, "Forest", 2) |> lands(second, "Island", 3)
      {bears, s} = give(s, first, "Grizzly Bears")
      {exclude, s} = give(s, second, "Exclude")
      s = s |> pass_until(at(1, :main1)) |> State.update_player(first, &%{&1 | lands_played: 1})
      s = s |> cast(bears) |> act!(:pass)
      s = act!(s, {:cast, exclude})
      [spell] = for o <- s.stack, o.card.name == "Grizzly Bears", do: o.id
      assert targets(s) == [{:spell, spell}]
    end

    test "Cathar Commando destroys an artifact, not a creature" do
      {s, first, second} = start()
      {commando, s} = put(s, first, "Cathar Commando")
      s = lands(s, first, "Plains", 1)
      {stone, s} = put(s, second, "Mind Stone")
      {_bears, s} = put(s, second, "Grizzly Bears")
      s = pass_until(s, at(1, :main1))
      s = act!(s, {:activate, commando, 0})
      assert targets(s) == [{:permanent, stone}]
      s = s |> act!({:target, {:permanent, stone}}) |> pay() |> resolve()
      refute on_battlefield?(s, stone)
      assert "Cathar Commando" in graveyard(s, first)
    end

    test "Archaeomancer returns an instant or sorcery card, not a creature card" do
      {s, first, _} = start()

      s =
        State.update_player(s, first, fn pl ->
          cards =
            for {name, i} <- Enum.with_index(["Lightning Bolt", "Grizzly Bears"]),
                do: %Doppelgang.Object{
                  id: 9000 + i,
                  card: Doppelgang.Card.get(name),
                  owner: first,
                  controller: first
                }

          %{pl | graveyard: cards}
        end)

      s = lands(s, first, "Island", 4)
      {mancer, s} = give(s, first, "Archaeomancer")
      s = s |> pass_until(at(1, :main1)) |> cast(mancer) |> resolve()
      assert targets(s) == [{:card, 9000}]
      s = s |> act!({:target, {:card, 9000}}) |> resolve()
      assert Enum.any?(State.hand(s, first), &(&1.card.name == "Lightning Bolt"))
    end

    test "Kor Skyfisher returns a permanent its controller chooses, Silver Drake only a white or blue creature" do
      {s, first, _} = start()
      s = lands(s, first, "Plains", 2)
      {bears, s} = put(s, first, "Grizzly Bears")
      {lions, s} = put(s, first, "Savannah Lions")
      {fisher, s} = give(s, first, "Kor Skyfisher")
      s = s |> pass_until(at(1, :main1)) |> cast(fisher) |> resolve() |> resolve()
      assert %{kind: :return_to_hand, options: options} = decision(s)
      assert {:choose, bears} in options and {:choose, lions} in options
      assert length(options) == 5

      {s, first, _} = start()
      s = s |> lands(first, "Plains", 3) |> lands(first, "Island", 2)
      {bears, s} = put(s, first, "Grizzly Bears")
      {lions, s} = put(s, first, "Savannah Lions")
      {drake, s} = give(s, first, "Silver Drake")
      s = s |> pass_until(at(1, :main1)) |> cast(drake) |> resolve() |> resolve()
      assert %{kind: :return_to_hand, options: options} = decision(s)
      assert {:choose, lions} in options
      refute {:choose, bears} in options
    end
  end
end
