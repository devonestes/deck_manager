defmodule Doppelgang.TriggersTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, State}

  defp ready(card, lands) do
    {s, first, second} = start()
    s = Enum.reduce(lands, s, fn {name, n}, s -> lands(s, first, name, n) end)
    {id, s} = give(s, first, card)
    {pass_until(s, at(1, :main1)), first, second, id}
  end

  # Casts a permanent spell and passes until it resolves; its abilities may then trigger.
  defp cast_and_resolve(s, id), do: s |> cast(id) |> act!(:pass) |> act!(:pass)

  defp hand_size(s, p), do: length(State.hand(s, p))

  test "an enters ability goes on the stack once the creature is there, then resolves (603.6a)" do
    {s, first, _, visionary} = ready("Elvish Visionary", [{"Forest", 2}])
    before = hand_size(s, first)
    s = cast_and_resolve(s, visionary)
    assert [%{ability: %{}, card: %{name: "Elvish Visionary"}}] = s.stack
    assert s.priority == first
    s = resolve(s)
    assert hand_size(s, first) == before
  end

  test "Flametongue Kavu's ability must target a creature: its own if it's the only one" do
    {s, first, second, kavu} = ready("Flametongue Kavu", [{"Mountain", 4}])
    {bears, s} = put(s, second, "Grizzly Bears")
    s = cast_and_resolve(s, kavu)
    assert decision(s).kind == :target and decision(s).player == first
    s = s |> act!({:target, {:permanent, bears}}) |> resolve()
    refute on_battlefield?(s, bears)

    {s, _, _, kavu} = ready("Flametongue Kavu", [{"Mountain", 4}])
    s = cast_and_resolve(s, kavu)
    [{:target, {:permanent, own}}] = options(s)
    s = s |> act!({:target, {:permanent, own}}) |> resolve()
    refute on_battlefield?(s, own)
  end

  test "a dies ability triggers from the graveyard, looking back in time (603.10a)" do
    {s, first, second, bolt} = ready("Lightning Bolt", [{"Mountain", 1}])
    {traveler, s} = put(s, second, "Doomed Traveler")
    s = s |> cast(bolt, [{:permanent, traveler}]) |> resolve()
    [spirit] = for o <- s.battlefield, o.card.name == "Spirit", do: o
    assert spirit.controller == second and spirit.token
    assert Characteristics.has?(s, spirit, :flying)
    assert s.priority == first
  end

  test "Perilous Myr's controller chooses its target when it dies" do
    {s, _, second, bolt} = ready("Lightning Bolt", [{"Mountain", 1}])
    {myr, s} = put(s, second, "Perilous Myr")
    s = s |> cast(bolt, [{:permanent, myr}]) |> act!(:pass) |> act!(:pass)
    assert decision(s).player == second and decision(s).kind == :target
  end

  test "battle cry: the other attacking creatures get +1/+0 (702.91)" do
    {s, first, _} = start()
    {paladin, s} = put(s, first, "Accorder Paladin")
    {bears, s} = put(s, first, "Grizzly Bears")
    s = to_attacks(s) |> act!({:attack, paladin}) |> act!({:attack, bears}) |> act!(:done)
    s = resolve(s)
    assert Characteristics.power(s, State.permanent(s, bears)) == 3
    assert Characteristics.power(s, State.permanent(s, paladin)) == 3
  end

  test "an upkeep ability triggers at the beginning of its controller's upkeep only (503.1)" do
    {s, first, second} = start()
    {_arena, s} = put(s, first, "Phyrexian Arena")
    s = pass_until(s, &(&1.turn == 2 and &1.step == :upkeep and &1.priority != nil))
    assert s.stack == []
    before = hand_size(s, first)
    s = pass_until(s, &(&1.turn == 3 and &1.step == :upkeep and &1.priority != nil))
    assert [%{ability: %{}}] = s.stack
    s = resolve(s)
    assert hand_size(s, first) == before + 1
    assert life(s, first) == 19
    assert life(s, second) == 20
  end

  describe "targets" do
    test "Gravedigger returns a creature card from its controller's graveyard" do
      {s, first, _, digger} = ready("Gravedigger", [{"Swamp", 4}])
      {bears, s} = give(s, first, "Grizzly Bears")
      {_, s} = State.move(s, first, :hand, bears, :graveyard)
      s = cast_and_resolve(s, digger)
      [{:target, {:card, card}}] = options(s)
      s = s |> act!({:target, {:card, card}}) |> resolve()
      assert %{kind: :may} = decision(s)
      s = act!(s, :yes)
      assert Enum.any?(State.hand(s, first), &(&1.card.name == "Grizzly Bears"))
      assert State.player(s, first).graveyard == []
    end

    test "with no legal target the ability is removed from the stack (603.3d)" do
      {s, _, _, digger} = ready("Gravedigger", [{"Swamp", 4}])
      s = cast_and_resolve(s, digger)
      assert s.stack == []
      assert Enum.any?(s.events, &match?({:removed, "Gravedigger", _}, &1))
    end

    test "Counterspell can't target an ability" do
      {s, first, second, visionary} = ready("Elvish Visionary", [{"Forest", 2}])
      s = lands(s, second, "Island", 2)
      {counter, s} = give(s, second, "Counterspell")
      s = cast_and_resolve(s, visionary)
      s = act!(s, :pass)
      assert s.priority == second
      refute {:cast, counter} in options(s)
      assert s.active == first
    end
  end

  test "the active player's abilities go on the stack first, so the other player's resolve first (603.3b)" do
    {s, first, second} = start()
    {mine, s} = put(s, first, "Doomed Traveler")
    {theirs, s} = put(s, second, "Doomed Traveler")
    s = to_attacks(s) |> attack([mine]) |> block([{theirs, mine}])
    s = pass_until(s, &(length(&1.stack) == 2 or &1.step == :main2))
    assert [%{controller: ^second}, %{controller: ^first}] = s.stack
  end
end
