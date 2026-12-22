defmodule Doppelgang.VintageW1ExiledTest do
  # Cards exiled from a library (or left on top of it), then played or cast.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.CardsInZones

  alias Doppelgang.State

  defp exiled(s, p, name), do: Enum.find(State.player(s, p).exile, &(&1.card.name == name))

  describe "Black Widow, Super Spy" do
    setup do
      {s, first, second} = start()
      {widow, s} = put(s, first, "Black Widow, Super Spy")
      s = lands(s, first, "Island", 2)
      {_, s} = library(s, second, ["Forest", "Forest", "Forest", "Grizzly Bears", "Sol Ring"])
      s = s |> to_attacks() |> attack([widow])
      s = pass_until(s, &(&1.pending != nil and elem(&1.pending, 0) == :resolving))
      %{s: s, widow: widow, first: first, second: second}
    end

    test "a counter, and then the card can't be cast", c do
      s = act!(c.s, :yes)
      assert State.permanent(s, c.widow).counters == %{p1p1: 1}
      # (The second player drew one Forest.)
      assert Enum.sort(names(s, c.second, :exile)) == ["Forest", "Forest", "Grizzly Bears"]
      s = pass_until(s, at(3, :main2))
      refute Enum.any?(options(s), &match?({:cast_with, _, _}, &1))
    end

    test "or no counter, and it may be cast this turn with mana of any type", c do
      s = c.s |> act!(:no) |> pass_until(at(3, :main2))
      bears = exiled(s, c.second, "Grizzly Bears")
      s = s |> act!({:cast_with, bears.id, :may_cast}) |> pay() |> resolve()
      assert [%{owner: owner}] = mine(s, c.first, "Grizzly Bears")
      assert owner == c.second
    end
  end

  test "Headliner Scarlett: no blocks by one player, and the top card each upkeep" do
    {s, first, second} = start()
    s = lands(s, first, "Mountain", 4)
    {bears, s} = put(s, second, "Grizzly Bears")
    {_, s} = put(s, first, "Headliner Scarlett")
    {_, s} = library(s, first, ["Forest", "Sol Ring", "Mox Jet"])
    s = pass_until(s, at(3, :main1))
    land = exiled(s, first, "Forest")
    assert {:play_exiled_land, land.id} in options(s)
    {scarlett, s} = give(s, first, "Headliner Scarlett")
    s = s |> cast(scarlett) |> resolve()
    s = act!(s, List.last(options(s)))
    s = s |> act!({:target, {:player, second}}) |> resolve()
    assert Doppelgang.Characteristics.has?(s, State.permanent(s, bears), :cant_block)
  end

  test "Escape to the Wilds: five cards until the end of your next turn, and a land more" do
    {s, first, _} = start()
    s = s |> lands(first, "Taiga", 5)

    {_, s} =
      library(s, first, [
        "Forest",
        "Mountain",
        "Sol Ring",
        "Mox Jet",
        "Grizzly Bears" | List.duplicate("Plains", 9)
      ])

    {escape, s} = give(s, first, "Escape to the Wilds")
    s = s |> main() |> cast(escape) |> resolve()
    s = s |> act!({:play_exiled_land, exiled(s, first, "Forest").id})
    s = s |> act!({:play_exiled_land, exiled(s, first, "Mountain").id})
    refute Enum.any?(options(s), &match?({:play_land, _}, &1))
    jet = exiled(s, first, "Mox Jet")
    assert {:cast_with, jet.id, :may_play} in options(s)
    s = pass_until(s, at(3, :main1))
    assert {:cast_with, jet.id, :may_play} in options(s)
    s = pass_until(s, at(5, :main1))
    refute {:cast_with, jet.id, :may_play} in options(s)
  end

  describe "Shelldock Isle" do
    defp isle(hidden, library) do
      {s, first, second} = start()

      {_, s} =
        library(s, first, [hidden, "Plains", "Plains", "Plains" | List.duplicate("Plains", 60)])

      {isle, s} = give(s, first, "Shelldock Isle")
      s = s |> main() |> act!({:play_land, isle}) |> resolve()
      hide = Enum.find(decision(s).context.cards, &(&1.card.name == hidden)).id
      s = act!(s, {:take, [hide]})
      s = lands(s, first, "Island", 1)
      s = pass_until(s, at(4, :end))
      {_, s} = library(s, second, List.duplicate("Plains", library))
      [isle] = mine(s, first, "Shelldock Isle")
      s = s |> act!(:pass)
      {s |> act!({:activate, isle.id, 1}) |> pay() |> resolve(), first}
    end

    test "with a library of twenty or fewer, the card is played free as it resolves" do
      {s, first} = isle("Archon of Cruelty", 20)
      s = act!(s, :yes)
      assert [%{card: %{name: "Archon of Cruelty"}}] = s.stack
      s = resolve(s)
      assert [_] = mine(s, first, "Archon of Cruelty")
    end

    test "not with more cards, nor a land outside their own turn" do
      {s, _} = isle("Archon of Cruelty", 21)
      assert s.stack == [] and s.pending == nil
      {s, _} = isle("Tundra", 20)
      assert s.stack == [] and s.pending == nil
    end
  end

  describe "Bolas's Citadel" do
    setup do
      {s, first, second} = start()
      {citadel, s} = put(s, first, "Bolas's Citadel")
      %{s: s, citadel: citadel, first: first, second: second}
    end

    test "lands and spells from the top, for life instead of mana", c do
      {[forest, bears | _], s} =
        library(c.s, c.first, ["Forest", "Grizzly Bears", "Archon of Cruelty"])

      s = s |> main() |> act!({:play_library_land, forest})
      s = act!(s, {:cast_with, bears, :library_top})
      assert life(s, c.first) == 18
      s = resolve(s)
      assert [_] = mine(s, c.first, "Grizzly Bears")
      # Eight life for the next.
      s = State.update_player(s, c.first, &%{&1 | life: 7})
      refute Enum.any?(options(s), &match?({:cast_with, _, _}, &1))
    end

    test "ten nonland permanents for ten life", c do
      s = Enum.reduce(1..9, c.s, fn _, s -> s |> put(c.first, "Ornithopter") |> elem(1) end)
      refute {:activate, c.citadel, 0} in options(main(c.s))
      s = s |> main() |> act!({:activate, c.citadel, 0})
      s = Enum.reduce(1..10, s, fn _, s -> act!(s, hd(options(s))) end)
      s = resolve(s)
      assert life(s, c.second) == 10
      assert mine(s, c.first, "Ornithopter") == [] and mine(s, c.first, "Bolas's Citadel") == []
    end
  end
end
