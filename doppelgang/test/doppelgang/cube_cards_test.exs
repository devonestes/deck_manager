defmodule Doppelgang.CubeCardsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, State}

  defp ready(card, lands) do
    {s, first, second} = start()
    s = Enum.reduce(lands, s, fn {name, n}, s -> lands(s, first, name, n) end)
    {id, s} = give(s, first, card)
    {pass_until(s, at(1, :main1)), first, second, id}
  end

  defp cast_and_resolve(s, id), do: s |> cast(id) |> act!(:pass) |> act!(:pass)

  test "Liliana's Specter: each opponent discards a card, untargeted" do
    {s, first, second, specter} = ready("Liliana's Specter", [{"Swamp", 3}])
    before = length(State.hand(s, second))
    s = cast_and_resolve(s, specter)
    assert [%{ability: %{targets: []}}] = s.stack
    s = act!(s, :pass) |> act!(:pass)
    assert Doppelgang.decision(s).kind == :discard and Doppelgang.decision(s).player == second
    s = act!(s, hd(options(s)))
    assert length(State.hand(s, second)) == before - 1
    assert s.priority == first
  end

  test "Faithful Watchdog enters with three +1/+1 counters (614.1c)" do
    {s, _first, _, dog} = ready("Faithful Watchdog", [{"Forest", 1}, {"Plains", 1}])
    s = cast_and_resolve(s, dog)
    [watchdog] = for o <- s.battlefield, o.card.name == "Faithful Watchdog", do: o
    assert watchdog.counters == %{p1p1: 3}
    assert Characteristics.power(s, watchdog) == 3 and Characteristics.toughness(s, watchdog) == 3
  end

  test "Guttersnipe deals 2 to each opponent when its controller casts an instant or sorcery" do
    {s, first, second, bolt} = ready("Lightning Bolt", [{"Mountain", 1}])
    {_snipe, s} = put(s, first, "Guttersnipe")
    s = cast(s, bolt, [{:player, second}])
    # The trigger goes on the stack above the Bolt and resolves first.
    assert [%{ability: %{}}, %{card: %{name: "Lightning Bolt"}}] = s.stack
    s = s |> resolve() |> resolve()
    assert life(s, second) == 20 - 2 - 3
  end

  test "Guttersnipe doesn't trigger on creature spells or the opponent's spells" do
    {s, first, _second, bears} = ready("Grizzly Bears", [{"Forest", 2}])
    {_snipe, s} = put(s, first, "Guttersnipe")
    s = cast(s, bears)
    assert [%{card: %{name: "Grizzly Bears"}}] = s.stack

    {s, first, second, _} = ready("Grizzly Bears", [{"Forest", 2}])
    {_snipe, s} = put(s, second, "Guttersnipe")
    {bolt, s} = give(s, first, "Lightning Bolt")
    s = lands(s, first, "Mountain", 1) |> cast(bolt, [{:player, second}])
    assert [%{card: %{name: "Lightning Bolt"}}] = s.stack
  end

  test "Murmuring Mystic makes a 1/1 flying Bird Illusion for each instant or sorcery" do
    {s, first, second, bolt} = ready("Lightning Bolt", [{"Mountain", 1}])
    {_mystic, s} = put(s, first, "Murmuring Mystic")
    s = s |> cast(bolt, [{:player, second}]) |> resolve()
    [bird] = for o <- s.battlefield, o.card.name == "Bird Illusion", do: o
    assert bird.controller == first and Characteristics.has?(s, bird, :flying)
  end
end
