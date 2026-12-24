defmodule Doppelgang.NextSharedConditionsTest do
  # Conditions on a permanent's own counters (none, fewer than, so many, even or odd) and on
  # a life total against the starting one.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.State

  defp bolt(s, a, target) do
    s = lands(s, a, "Mountain", 1)
    {bolt, s} = give(s, a, "Lightning Bolt")
    s |> cast(bolt, [target]) |> finish()
  end

  # The same player's next declare attackers step.
  defp again(s), do: pass_until(s, &(&1.turn == 5 and &1.step == :declare_attackers))

  test "Thing in the Ice: transforms once it has no ice counters on it" do
    {s, a, b} = table()
    {thing, s} = put(s, a, "Thing in the Ice", counters: %{ice: 2})
    {bears, s} = put(s, b, "Grizzly Bears")
    s = bolt(s, a, {:player, b})
    assert counters(s, thing, :ice) == 1
    assert State.permanent(s, thing).card.name == "Thing in the Ice"
    s = bolt(s, a, {:player, b})
    assert State.permanent(s, thing).card.name == "Awoken Horror"
    # Its transforming returns every creature that's no Horror.
    refute on_battlefield?(s, bears)
  end

  test "Sab-Sunen: attacks and blocks only with an even number of counters; draws on an odd one" do
    {plain, a, _} = table()
    cards = length(State.hand(to_attacks(plain), a))

    # Its controller's next first main phase puts a counter on it. The first one it has:
    # two cards, and no attack.
    {god, s} = put(plain, a, "Sab-Sunen, Luxa Embodied")
    s = to_attacks(s)
    assert counters(s, god, :p1p1) == 1
    refute {:attack, god} in options(s)
    assert length(State.hand(s, a)) == cards + 2

    # The second: no card, and it can attack.
    {god, s} = put(plain, a, "Sab-Sunen, Luxa Embodied", counters: %{p1p1: 1})
    s = to_attacks(s)
    assert counters(s, god, :p1p1) == 2
    assert {:attack, god} in options(s)
    assert length(State.hand(s, a)) == cards
  end

  test "Runaway Steam-Kin: a counter for a red spell while it has fewer than three" do
    {s, a, b} = table()
    {kin, s} = put(s, a, "Runaway Steam-Kin", counters: %{p1p1: 2})
    s = bolt(s, a, {:player, b})
    assert counters(s, kin, :p1p1) == 3

    # With three, none (the spell paid for from the pool, not with its counters).
    {bolt, s} = give(s, a, "Lightning Bolt")
    s = State.update_player(s, a, &%{&1 | mana: Doppelgang.Mana.add(&1.mana, %{R: 1})})
    s = s |> cast(bolt, [{:player, b}]) |> finish()
    assert life(s, b) == 14
    assert counters(s, kin, :p1p1) == 3
  end

  test "Strixhaven Stadium: the tenth point counter is the game" do
    {s, a, b} = table()
    {stadium, s} = put(s, a, "Strixhaven Stadium", counters: %{point: 8})
    {bears, s} = put(s, a, "Grizzly Bears")
    s = s |> to_attacks() |> attack([bears]) |> finish_combat()
    assert counters(s, stadium, :point) == 9
    assert s.result == nil
    s = s |> again() |> attack([bears]) |> finish_combat()
    assert %{winner: ^a, losers: %{^b => :effect}} = s.result
  end

  test "Cecil: loses life for the damage he deals, and transforms at half the starting life" do
    {s, a, b} = table()
    {cecil, s} = put(s, a, "Cecil, Dark Knight")
    s = s |> to_attacks() |> attack([cecil]) |> finish_combat()
    assert life(s, a) == 18 and life(s, b) == 18
    assert State.permanent(s, cecil).card.name == "Cecil, Dark Knight"

    s = State.update_player(s, a, &%{&1 | life: 12})
    s = s |> again() |> attack([cecil]) |> finish_combat()
    assert life(s, a) == 10
    o = State.permanent(s, cecil)
    assert o.card.name == "Cecil, Redeemed Paladin"
    refute o.tapped
  end

  test "Smoldering Egg: ember counters for the mana spent, a Dragon at seven" do
    {s, a, b} = table()
    {egg, s} = put(s, a, "Smoldering Egg", counters: %{ember: 3})
    s = bolt(s, a, {:player, b})
    assert counters(s, egg, :ember) == 4
    s = lands(s, a, "Island", 3)
    {div, s} = give(s, a, "Divination")
    s = s |> cast(div) |> finish()
    o = State.permanent(s, egg)
    assert o.card.name == "Ashmouth Dragon"
    assert Map.get(o.counters, :ember, 0) == 0
  end
end
