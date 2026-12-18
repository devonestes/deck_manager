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

  test "times are a step and whose turn: each opponent's upkeep, your first main phase (503.1, 505.1)" do
    {:ok, card, _} =
      Doppelgang.Oracle.parse("""
      Tolling Bell {2}
      Artifact
      At the beginning of each opponent's upkeep, that player loses 1 life.
      At the beginning of your precombat main phase, you gain 2 life.
      """)

    {s, first, second} = start()
    {_bell, s} = put(s, first, "Phyrexian Arena", card: struct!(Doppelgang.Card, card))
    s = pass_until(s, &(&1.turn == 1 and &1.step == :main1 and &1.priority != nil))
    assert [%{ability: %{}}] = s.stack
    s = resolve(s)
    assert {life(s, first), life(s, second)} == {22, 20}

    s = pass_until(s, &(&1.turn == 2 and &1.step == :upkeep and &1.priority != nil))
    assert [%{ability: %{}}] = s.stack
    s = resolve(s)
    assert {life(s, first), life(s, second)} == {22, 19}

    # Not in the opponent's main phase, nor in its controller's upkeep.
    s = pass_until(s, &(&1.turn == 3 and &1.step == :draw))
    assert {life(s, first), life(s, second)} == {22, 19}
  end

  test "casting the nth spell this turn, and a spell of a kind (603.2, 202.3)" do
    {:ok, card, _} =
      Doppelgang.Oracle.parse("""
      Spell Counter {2}
      Artifact
      Whenever you cast your second spell each turn, you gain 3 life.
      Whenever you cast a green creature spell with mana value 2 or greater, you gain 1 life.
      """)

    {s, first, _second} = start()
    {_counter, s} = put(s, first, "Phyrexian Arena", card: struct!(Doppelgang.Card, card))
    s = lands(s, first, "Forest", 4)
    {bears, s} = give(s, first, "Grizzly Bears")
    {more_bears, s} = give(s, first, "Grizzly Bears")
    s = pass_until(s, at(1, :main1))

    s = s |> cast(bears)
    assert [%{ability: %{}}, _bears] = s.stack
    s = resolve(s)
    assert life(s, first) == 21

    s = s |> cast(more_bears)
    assert %{kind: :order_triggers, options: [order | _]} = decision(s)
    s = act!(s, order)
    assert [%{ability: %{}}, %{ability: %{}}, _bears] = s.stack
    s = s |> resolve() |> resolve()
    assert life(s, first) == 25
  end

  test "gaining life, the first time each turn; an opponent losing life, damage too (119.9, 120.3a)" do
    {:ok, card, _} =
      Doppelgang.Oracle.parse("""
      Life Counter {2}
      Artifact
      Whenever you gain life for the first time each turn, draw a card.
      Whenever an opponent loses life, you gain 1 life.
      """)

    {s, first, second} = start()
    {_counter, s} = put(s, first, "Phyrexian Arena", card: struct!(Doppelgang.Card, card))
    s = lands(s, first, "Mountain", 2)
    {bolt, s} = give(s, first, "Lightning Bolt")
    {another, s} = give(s, first, "Lightning Bolt")
    s = pass_until(s, at(1, :main1))
    before = hand_size(s, first)

    # 3 damage: the opponent loses 3 life; the 1 life gained is the first this turn, and
    # draws a card (the Bolt cast, a card drawn).
    s = s |> cast(bolt, [{:player, second}]) |> resolve()
    assert {life(s, first), life(s, second)} == {21, 17}
    assert hand_size(s, first) == before

    # The second life gained this turn draws nothing.
    s = s |> cast(another, [{:player, second}]) |> resolve()
    assert {life(s, first), life(s, second)} == {22, 14}
    assert hand_size(s, first) == before - 1
  end

  test "a creature attacking alone, and attacking with two or more (506.5)" do
    {:ok, card, _} =
      Doppelgang.Oracle.parse("""
      War Drum {2}
      Artifact
      Whenever a creature you control attacks alone, you gain 2 life.
      Whenever you attack with two or more creatures, you gain 5 life.
      """)

    drum = struct!(Doppelgang.Card, card)

    {s, first, _} = start()
    {_drum, s} = put(s, first, "Phyrexian Arena", card: drum)
    {bears, s} = put(s, first, "Grizzly Bears")
    s = to_attacks(s) |> act!({:attack, bears}) |> act!(:done) |> resolve()
    assert life(s, first) == 22

    {s, first, _} = start()
    {_drum, s} = put(s, first, "Phyrexian Arena", card: drum)
    {bears, s} = put(s, first, "Grizzly Bears")
    {more_bears, s} = put(s, first, "Grizzly Bears")
    s = to_attacks(s) |> act!({:attack, bears}) |> act!({:attack, more_bears}) |> act!(:done)
    s = resolve(s)
    assert life(s, first) == 25
  end

  test "an event that happened this turn, so many times (603.4)" do
    {:ok, card, _} =
      Doppelgang.Oracle.parse("""
      Tally Stone {2}
      Artifact
      At the beginning of your end step, if you've cast two or more spells this turn, you gain 3 life.
      """)

    tally = struct!(Doppelgang.Card, card)

    play = fn spells ->
      {s, first, _} = start()
      {_tally, s} = put(s, first, "Phyrexian Arena", card: tally)
      s = lands(s, first, "Forest", 4)

      s =
        Enum.reduce(1..spells//1, pass_until(s, at(1, :main1)), fn _, s ->
          {bears, s} = give(s, first, "Grizzly Bears")
          s |> cast(bears) |> resolve()
        end)

      s = pass_until(s, &(&1.turn == 1 and &1.step == :end and &1.priority != nil)) |> resolve()
      life(s, first)
    end

    assert play.(1) == 20
    assert play.(2) == 23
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
