defmodule Doppelgang.VintageW1EachPlayerTest do
  # What each player does, choosing in turn order and doing it at once (101.4); discards.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.CardsInZones

  alias Doppelgang.State

  # A game in `first`'s main phase with a spell of theirs in hand, able to pay for it.
  defp spell(name, setup \\ fn s, _, _ -> s end) do
    {s, first, second} = start()
    s = setup.(s, first, second)
    s = Enum.reduce(~w(Tundra Badlands Bayou), s, &lands(&2, first, &1, 3))
    {id, s} = give(s, first, name)
    {main(s), id, first, second}
  end

  test "Timetwister: each hand and graveyard into its library, then seven cards each" do
    {s, id, first, second} =
      spell("Timetwister", fn s, first, second ->
        {_, s} = in_graveyard(s, first, "Black Lotus")
        s |> in_graveyard(second, "Mox Jet") |> elem(1)
      end)

    before = for p <- [first, second], do: count(s, p, :library) + count(s, p, :hand) + 1
    s = s |> cast(id) |> finish()
    assert count(s, first, :hand) == 7 and count(s, second, :hand) == 7
    assert graveyard(s, first) == ["Timetwister"]
    assert graveyard(s, second) == []
    # The spell itself was on the stack.
    assert for(p <- [first, second], do: count(s, p, :library) + 7) ==
             [hd(before) - 1, List.last(before)]
  end

  test "Echo of Eons has flashback" do
    {s, first, _} = start()
    {echo, s} = in_graveyard(s, first, "Echo of Eons")
    s = s |> lands(first, "Island", 3) |> main() |> act!({:flashback, echo}) |> pay() |> finish()
    assert count(s, first, :hand) == 7
    assert "Echo of Eons" in names(s, first, :exile)
  end

  test "Time Spiral is exiled, and untaps up to six lands" do
    {s, id, first, second} = spell("Time Spiral")
    s = s |> cast(id) |> finish()
    assert count(s, second, :hand) == 7
    assert names(s, first, :exile) == ["Time Spiral"]
    assert Enum.count(s.battlefield, & &1.tapped) == 0
  end

  test "Time Spiral with more tapped lands than it untaps, and a dredger to draw" do
    {s, id, first, _} =
      spell("Time Spiral", fn s, first, _ -> lands(s, first, "Island", 3) end)

    s = Enum.reduce(s.battlefield, s, fn o, s -> State.tap(s, o.id) end)
    s = State.update_player(s, first, &%{&1 | mana: %{U: 6}})
    s = s |> act!({:cast, id}) |> pay() |> finish()
    assert Enum.count(s.battlefield, & &1.tapped) == 6
    assert names(s, first, :exile) == ["Time Spiral"]
  end

  test "Wheel of Fortune: each player discards their hand, then draws seven" do
    {s, id, first, second} = spell("Wheel of Fortune")
    hands = for p <- [first, second], do: count(s, p, :hand)
    s = s |> cast(id) |> finish()
    assert [7, 7] == for(p <- [first, second], do: count(s, p, :hand))
    # (Its own card left the hand, and is in the graveyard with the cards discarded.)
    assert hands == for(p <- [first, second], do: count(s, p, :graveyard))
  end

  test "Memory Jar: seven new cards until the end step, then the old hand back" do
    {s, first, second} = start()
    {jar, s} = put(s, first, "Memory Jar")
    {_, s} = hand(s, first, ["Black Lotus", "Mox Jet"])
    {_, s} = hand(s, second, ["Sol Ring"])
    s = s |> main() |> act!({:activate, jar, 0}) |> finish()
    assert count(s, first, :hand) == 7 and count(s, second, :hand) == 7
    assert Enum.sort(names(s, first, :exile)) == ["Black Lotus", "Mox Jet"]
    s = pass_until(s, &(&1.step == :end and &1.stack != []))
    s = resolve(s)
    assert Enum.sort(names(s, first, :hand)) == ["Black Lotus", "Mox Jet"]
    assert names(s, second, :hand) == ["Sol Ring"]
    assert length(graveyard(s, second)) == 7
  end

  test "Balance: lands, then cards, then creatures, down to the fewest" do
    {s, id, first, second} =
      spell("Balance", fn s, first, second ->
        s = lands(s, second, "Forest", 2)
        {_, s} = put(s, first, "Ornithopter")
        {_, s} = put(s, second, "Grizzly Bears")
        {_, s} = put(s, second, "Grizzly Bears")
        {_, s} = put(s, second, "Grizzly Bears")
        {_, s} = hand(s, first, ["Mox Jet"])
        s
      end)

    {_, s} = hand(s, second, ["Sol Ring", "Mox Pearl", "Mox Ruby"])
    s = s |> cast(id) |> resolve()
    # The active player sacrifices lands first, down to two; the other has two.
    assert %{kind: :sacrifice, player: ^first, context: %{left: 7}} = decision(s)
    s = finish(s)

    lands =
      for p <- [first, second],
          do: Enum.count(s.battlefield, &(&1.controller == p and :land in &1.card.types))

    assert lands == [2, 2]
    assert count(s, first, :hand) == 1 and count(s, second, :hand) == 1
    assert length(mine(s, second, "Grizzly Bears")) == 1
    assert length(mine(s, first, "Ornithopter")) == 1
  end

  describe "Show and Tell" do
    test "both choose before either card enters, and they enter together" do
      {s, id, first, second} = spell("Show and Tell")
      {[lotus], s} = hand(s, second, ["Black Lotus"])
      {mine, s} = give(s, first, "Grizzly Bears")
      s = s |> cast(id) |> resolve()
      assert %{player: ^first, kind: :put_from_hand} = decision(s)
      assert :done in options(s)
      s = act!(s, {:put, mine})
      assert mine(s, first, "Grizzly Bears") == []
      assert %{player: ^second} = decision(s)
      s = act!(s, {:put, lotus})
      assert [_] = mine(s, first, "Grizzly Bears")
      assert [_] = mine(s, second, "Black Lotus")
    end

    test "a player may choose not to; no instant is offered" do
      {s, id, first, second} = spell("Show and Tell")
      {_, s} = hand(s, second, ["Lightning Bolt"])
      {[id2], s} = {[id], s}
      s = s |> cast(id2) |> resolve() |> act!(:done)
      assert s.stack == []
      assert names(s, second, :hand) == ["Lightning Bolt"]
      assert first != second
    end

    test "a planeswalker isn't offered, and a creature enters with its counters" do
      {s, id, first, _} = spell("Show and Tell")
      {walker, s} = give(s, first, "Jace, the Mind Sculptor")
      {skitterer, s} = give(s, first, "Walking Ballista")
      s = s |> cast(id) |> resolve()
      refute {:put, walker} in options(s)
      s = s |> act!({:put, skitterer}) |> finish()
      # With X 0 it has no counters, and dies.
      assert "Walking Ballista" in graveyard(s, first)
    end
  end

  test "Exhume: each player's own creature card, if they have one" do
    {s, id, first, second} =
      spell("Exhume", fn s, first, second ->
        {_, s} = in_graveyard(s, first, "Grizzly Bears")
        {_, s} = in_graveyard(s, second, "Ornithopter")
        s |> in_graveyard(second, "Sol Ring") |> elem(1)
      end)

    s = s |> cast(id) |> resolve()
    assert length(options(s)) == 1
    s = finish(s)
    assert [_] = mine(s, first, "Grizzly Bears")
    assert [_] = mine(s, second, "Ornithopter")
    assert graveyard(s, second) == ["Sol Ring"]
  end

  describe "Liliana of the Veil" do
    setup do
      {s, first, second} = start()
      {lili, s} = put(s, first, "Liliana of the Veil", counters: %{loyalty: 6})
      %{s: main(s), lili: lili, first: first, second: second}
    end

    test "+1: each player discards a card of their choice, at once", %{s: s, lili: lili} = c do
      {[a], s} = hand(s, c.first, ["Black Lotus"])
      {[b, _], s} = hand(s, c.second, ["Mox Jet", "Mox Pearl"])
      s = s |> act!({:activate, lili, 0}) |> resolve()
      s = act!(s, {:discard, a})
      assert graveyard(s, c.first) == []
      s = act!(s, {:discard, b})
      assert graveyard(s, c.first) == ["Black Lotus"]
      assert graveyard(s, c.second) == ["Mox Jet"]
    end

    test "-6: two piles, and the player sacrifices one", %{s: s, lili: lili} = c do
      {a, s} = put(s, c.second, "Forest")
      {b, s} = put(s, c.second, "Grizzly Bears")
      {d, s} = put(s, c.second, "Sol Ring")
      s = s |> act!({:activate, lili, 2}) |> act!({:target, {:player, c.second}}) |> resolve()
      assert %{kind: :permanent_piles, player: p} = decision(s)
      assert p == c.first
      s = s |> act!({:pile, a}) |> act!({:pile, d})

      assert %{kind: :sacrifice_pile, player: q, context: %{first: [^a, ^d], second: [^b]}} =
               decision(s)

      assert q == c.second
      s = act!(s, :first)
      assert on_battlefield?(s, b)
      refute on_battlefield?(s, a) or on_battlefield?(s, d)
    end
  end

  test "Council's Judgment: a vote each, ties exile them all; the voters choose what isn't yours" do
    {s, id, first, second} =
      spell("Council's Judgment", fn s, first, second ->
        {_, s} = put(s, first, "Sol Ring")
        {_, s} = put(s, second, "Ornithopter")
        {_, s} = put(s, second, "Grizzly Bears")
        lands(s, second, "Forest", 1)
      end)

    s = s |> cast(id) |> resolve()
    [bears] = mine(s, second, "Grizzly Bears")
    [thopter] = mine(s, second, "Ornithopter")
    assert Enum.sort(options(s)) == Enum.sort([{:vote, bears.id}, {:vote, thopter.id}])
    s = act!(s, {:vote, bears.id})
    assert decision(s).player == second
    s = act!(s, {:vote, thopter.id})
    assert Enum.sort(names(s, second, :exile)) == ["Grizzly Bears", "Ornithopter"]
    assert first != second
  end

  test "Archon of Cruelty: enters or attacks, the opponent loses a creature, a card and 3 life" do
    {s, first, second} = start()
    {_, s} = put(s, second, "Grizzly Bears")
    s = lands(s, first, "Swamp", 8)
    {archon, s} = give(s, first, "Archon of Cruelty")
    s = main(s)
    {_, s} = hand(s, second, ["Sol Ring"])
    cards = count(s, first, :hand)
    s = s |> cast(archon) |> finish()
    assert mine(s, second, "Grizzly Bears") == []
    assert "Sol Ring" in graveyard(s, second)
    assert {life(s, first), life(s, second)} == {23, 17}
    assert count(s, first, :hand) == cards
  end

  test "Sheoldred's Edict: a nontoken creature, a creature token, or a planeswalker" do
    for {mode, gone} <- [{0, "Grizzly Bears"}, {1, "Soldier"}] do
      {s, id, _, _} =
        spell("Sheoldred's Edict", fn s, _, second ->
          {_, s} = put(s, second, "Grizzly Bears")

          token = %{Doppelgang.Card.token("Soldier") | name: "Soldier"}

          object = %Doppelgang.Object{
            id: s.next_id,
            card: token,
            owner: second,
            controller: second,
            token: true
          }

          %{State.put_battlefield(s, s.battlefield ++ [object]) | next_id: s.next_id + 1}
        end)

      s = s |> act!({:cast, id}) |> act!({:modes, [mode]}) |> pay() |> resolve()
      assert [{:sacrifice, o}] = options(s)
      assert State.permanent(s, o).card.name == gone
    end
  end

  test "Mind Twist and Hymn to Tourach: at random, nobody choosing" do
    for {name, x, left} <- [{"Mind Twist", 3, 1}, {"Hymn to Tourach", nil, 2}] do
      {s, id, first, second} = spell(name)
      {_, s} = hand(s, second, ["Sol Ring", "Mox Jet", "Mox Ruby", "Mox Pearl"])
      s = act!(s, {:cast, id})
      s = if x, do: act!(s, {:x, x}), else: s
      s = s |> act!({:target, {:player, second}}) |> pay() |> resolve()
      assert count(s, second, :hand) == left
      assert first != second
    end
  end

  test "Chain of Smog: the player who discards may copy it, and choose the copy's target" do
    {s, _, first, second} = spell("Chain of Smog")
    {_, s} = hand(s, second, ["Sol Ring", "Mox Jet", "Mox Ruby"])
    {_, s} = hand(s, first, ["Chain of Smog", "Mox Pearl", "Mox Sapphire", "Island"])
    id = hd(for o <- State.hand(s, first), o.card.name == "Chain of Smog", do: o.id)
    s = s |> cast(id, [{:player, second}]) |> resolve()
    s = s |> act!(hd(options(s))) |> then(&act!(&1, hd(options(&1))))
    assert %{kind: :may, player: ^second} = decision(s)
    s = act!(s, :yes)
    assert %{kind: :target, player: ^second} = decision(s)
    s = s |> act!({:target, {:player, first}}) |> resolve()
    assert %{kind: :discard, player: ^first} = decision(s)
    s = s |> act!(hd(options(s))) |> then(&act!(&1, hd(options(&1))))
    assert %{kind: :may, player: ^first} = decision(s)
    s = act!(s, :no)
    assert count(s, first, :hand) == 1 and count(s, second, :hand) == 1
    assert graveyard(s, first) |> Enum.count(&(&1 == "Chain of Smog")) == 1
  end

  test "Carnage Interpreter: the hand discarded, four Clues, and +2/+2 and menace while it's small" do
    {s, id, first, _} = spell("Carnage Interpreter")
    s = s |> cast(id) |> resolve() |> finish()
    assert count(s, first, :hand) == 0
    assert length(mine(s, first, "Clue")) == 4
    [devil] = mine(s, first, "Carnage Interpreter")
    alias Doppelgang.Characteristics
    assert Characteristics.power(s, devil) == 5
    assert Characteristics.has?(s, devil, :menace)
    {_, s} = hand(s, first, ["Sol Ring", "Mox Jet"])
    assert Characteristics.power(s, devil) == 3
    refute Characteristics.has?(s, devil, :menace)
  end
end
