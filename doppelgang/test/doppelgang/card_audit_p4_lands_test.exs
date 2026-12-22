defmodule Doppelgang.CardAuditP4LandsTest do
  # The Pauper Cube's lands (last quarter), against their official rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}
  import Doppelgang.CardAudit, only: [permanent: 1, both_pass: 1]

  alias Doppelgang.{Characteristics, State}

  defp tapped?(s, id), do: State.permanent(s, id).tapped
  defp keyword?(s, id, k), do: Characteristics.has?(s, State.permanent(s, id), k)

  defp play(s, p, name) do
    {id, s} = give(s, p, name)
    s = act!(s, {:play_land, id})
    [land | _] = Enum.reverse(mine(s, p, name))
    {land.id, s}
  end

  test "the landscapes: a basic of three types, tapped; {C}; cycling for all three colours" do
    for {name, yes, no, colours} <- [
          {"Bountiful Landscape", ["Forest", "Island", "Mountain"],
           ["Plains", "Swamp", "Tropical Island"], ["Forest", "Island", "Mountain"]},
          {"Shattered Landscape", ["Mountain", "Plains", "Swamp"],
           ["Forest", "Island", "Plateau"], ["Mountain", "Plains", "Swamp"]}
        ] do
      {s, first, _} = table()
      s = State.update_player(s, first, &%{&1 | library: []})
      s = Enum.reduce(yes ++ no, s, &elem(on_top(&2, first, &1), 1))
      {land, s} = play(s, first, name)
      refute tapped?(s, land)
      {husk, s1} = give(s, first, "Flayer Husk")
      assert {:cast, husk} in options(s1)
      s = act!(s, {:activate, land, 1})
      refute on_battlefield?(s, land)
      s = both_pass(s)

      found =
        for {:search, id} <- options(s),
            do: Enum.find(State.player(s, first).library, &(&1.id == id)).card.name

      assert Enum.sort(found) == yes
      s = s |> act!(hd(options(s))) |> finish()
      assert [%{tapped: true}] = Enum.filter(s.battlefield, &(&1.card.name in yes))
      {card, s} = give(s, first, name)
      s = lands(s, first, hd(colours), 2)
      refute {:activate_in_hand, card, 0} in options(s)
      s = Enum.reduce(colours, s, &lands(&2, first, &1, 1))
      assert {:activate_in_hand, card, 0} in options(s)
    end
  end

  describe "Escape Tunnel" do
    test "any basic, tapped" do
      {s, first, _} = table()
      {t, s} = put(s, first, "Escape Tunnel")
      s = s |> activate(t, 0) |> both_pass()
      s = s |> act!(hd(options(s))) |> finish()
      assert [%{tapped: true}] = mine(s, first, "Plains")
    end

    test "power 2 or less as it's chosen and as it resolves; growing later changes nothing" do
      {s, first, second} = table()
      {t, s} = put(s, first, "Escape Tunnel")
      {[bears, big], s} = put_all(s, first, ["Grizzly Bears", "Phantom Tiger"])
      s = State.update_permanent(s, big, &%{&1 | counters: %{p1p1: 2}})
      {blocker, s} = put(s, second, "Grizzly Bears")
      s = pass_until(s, at(3, :main1))
      s = act!(s, {:activate, t, 1})
      refute permanent(big) in options(s)
      s = act!(s, permanent(bears))
      grow = &State.update_permanent(&1, bears, fn o -> %{o | counters: %{p1p1: 1}} end)
      refute s |> grow.() |> resolve() |> keyword?(bears, :unblockable)
      s = s |> resolve() |> grow.()

      s =
        pass_until(s, &(&1.step == :declare_attackers and &1.pending != nil))
        |> attack([bears, big])

      assert {:block, blocker, big} in options(s)
      refute {:block, blocker, bears} in options(s)
    end
  end

  describe "Golgari Rot Farm, Izzet Boilerworks" do
    test "tapped; a land of yours back, itself if there's no other; both colours at once" do
      for {name, cost} <- [
            {"Golgari Rot Farm", "River Boa"},
            {"Izzet Boilerworks", "Merfolk Looter"}
          ] do
        {s, first, second} = table()
        {_, s} = put(s, second, "Forest")
        {_, alone} = play(s, first, name)
        assert length(alone.stack) == 1
        alone = finish(alone)
        assert name in hand(alone, first)
        {swamp, s} = put(s, first, "Swamp", tapped: true)
        {farm, s} = play(s, first, name)
        assert tapped?(s, farm)
        s = both_pass(s)
        assert length(options(s)) == 2
        s = act!(s, Enum.find(options(s), &(inspect(&1) =~ "#{swamp}")))
        assert on_battlefield?(s, farm)
        refute on_battlefield?(s, swamp)
        s = pass_until(s, at(3, :main1))

        if name == "Golgari Rot Farm" do
          {card, s} = give(s, first, "Winding Way")
          assert {:cast, card} in options(s)
        else
          {card, s} = give(s, first, cost)
          assert {:cast, card} in options(s)
        end
      end
    end
  end

  test "the two-colour lands: tapped, one of two colours, and their surveil or scry" do
    for {name, n, kind, colours} <- [
          {"Ominous Asylum", 4, :surveil, [:B, :R]},
          {"Quandrix Campus", 4, :scry, [:G, :U]},
          {"Spectacle Summit", 4, :surveil, [:R, :U]},
          {"University Campus", 4, :surveil, [:U, :W]},
          {"Scoured Barrens", 0, nil, [:B, :W]}
        ] do
      {s, first, _} = table()
      {land, s} = play(s, first, name)
      assert tapped?(s, land)
      s = finish(s)
      assert life(s, first) == if(name == "Scoured Barrens", do: 21, else: 20)
      o = State.permanent(s, land)
      made = for %{kind: :mana, add: add} <- Characteristics.abilities(s, o), do: Map.keys(add)
      assert Enum.sort(List.flatten(made)) == colours

      if kind do
        s = pass_until(s, at(3, :main1))
        i = Enum.find_index(Characteristics.abilities(s, o), &(&1.kind == :activated))
        s = lands(s, first, "Volcanic Island", n - 1)
        refute {:activate, land, i} in options(s)
        s = lands(s, first, "Volcanic Island", 1)
        s = s |> activate(land, i) |> both_pass()
        assert decision(s).kind == kind
        assert tapped?(s, land)
      end
    end
  end

  test "Tocasia's Dig Site: untapped, {C}, surveil 1 for {3}" do
    {s, first, _} = table()
    {land, s} = play(s, first, "Tocasia's Dig Site")
    refute tapped?(s, land)
    s = lands(s, first, "Plains", 3)
    s = s |> activate(land, 1) |> both_pass()
    assert decision(s).kind == :surveil
  end

  test "Conduit Pylons: surveil as it enters; {C}, or {1} for any colour; can't pay for itself" do
    {s, first, _} = table()
    {land, s} = play(s, first, "Conduit Pylons")
    s = both_pass(s)
    assert decision(s).kind == :surveil
    s = finish(s)
    assert :desert in State.permanent(s, land).card.subtypes

    for name <- ["Unwilling Ingredient", "Savannah Lions", "Frenzied Goblin"] do
      {card, s} = give(s, first, name)
      refute {:cast, card} in options(s)
      s = lands(s, first, "Island", 1)
      assert {:cast, card} in options(s)
      s = s |> cast(card) |> resolve()
      assert [_] = mine(s, first, name)
    end
  end

  test "Basilisk Gate: X as it resolves, itself a Gate; sorcery timing" do
    {s, first, second} = table()
    s = lands(s, first, "Plains", 2)
    {gate, s} = put(s, first, "Basilisk Gate")
    {_, s} = put(s, second, "Basilisk Gate")
    {bears, s} = put(s, first, "Grizzly Bears")
    s = activate(s, gate, 1, [permanent(bears)])
    one = resolve(s)
    assert size(one, bears) == {3, 3}
    {other, s} = put(s, first, "Basilisk Gate")
    s = resolve(s)
    assert size(s, bears) == {4, 4}
    # Not counted again later.
    {_, s} = put(s, first, "Basilisk Gate")
    assert size(s, bears) == {4, 4}
    s = lands(s, first, "Plains", 2)
    assert {:activate, other, 1} in options(s)
    refute {:activate, other, 1} in options(pass_until(s, at(1, :end)))
    s = pass_until(s, at(2, :upkeep))
    assert size(s, bears) == {2, 2}
  end
end
