defmodule Doppelgang.CardAuditP4CornersTest do
  # Corners of the rules the Pauper Cube's last quarter comes to.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}
  import Doppelgang.CardAudit, only: [buried: 2, permanent: 1, both_pass: 1]

  alias Doppelgang.{Card, Characteristics, Object, Oracle, State}

  defp keyword?(s, id, k), do: Characteristics.has?(s, State.permanent(s, id), k)

  defp protect(s, p, id) do
    {card, s} = give(s, p, "Witness Protection")
    s |> cast_choosing(card, [permanent(id)]) |> resolve()
  end

  test "blitzed, then without its abilities: no haste, no card, sacrificed all the same" do
    {s, first, _} = table()
    s = lands(s, first, "Volcanic Island", 3)
    {card, s} = give(s, first, "Mayhem Patrol")
    s = act!(s, Enum.find(options(s), &match?({:cast_with, ^card, _}, &1))) |> pay() |> resolve()
    [p] = mine(s, first, "Mayhem Patrol")
    s = protect(s, first, p.id)
    refute keyword?(s, p.id, :haste)
    dead = s |> buried(p.id) |> act!(:pass)
    assert dead.stack == []
    s = s |> pass_until(at(1, :end)) |> resolve()
    refute on_battlefield?(s, p.id)
  end

  test "unearthed, then without its abilities: exiled wherever it would go" do
    {s, first, _} = table()
    s = lands(s, first, "Volcanic Island", 2)
    {card, s} = in_graveyard(s, first, "Molten Gatekeeper")
    s = s |> act!({:activate_in_graveyard, card, 0}) |> pay() |> resolve()
    [g] = mine(s, first, "Molten Gatekeeper")
    s = protect(s, first, g.id)
    refute "Molten Gatekeeper" in graveyard(buried(s, g.id), first)
    s = pass_until(s, at(2, :upkeep))
    refute on_battlefield?(s, g.id)
    refute "Molten Gatekeeper" in graveyard(s, first)
  end

  test "Gnawing Crescendo: whose creature it is as it dies counts, not whose card" do
    {s, first, second} = table()
    s = lands(s, first, "Mountain", 3)
    {taken, s} = put(s, first, "Grizzly Bears")
    s = State.update_permanent(s, taken, &%{&1 | owner: second})
    {lent, s} = put(s, second, "Grizzly Bears")
    s = State.update_permanent(s, lent, &%{&1 | owner: first})
    {card, s} = give(s, first, "Gnawing Crescendo")
    s = s |> cast(card) |> resolve()
    s = s |> buried(taken) |> buried(lent) |> act!(:pass) |> finish()
    assert length(mine(s, first, "Rat")) == 1
  end

  test "Prismatic Strands: a permanent's ability has its colour, a colourless one none" do
    {s, first, second} = table()
    s = lands(s, first, "Plains", 3) |> lands(first, "Swamp", 1)
    {pest, s} = put(s, first, "Pestilence")
    {bears, s} = put(s, first, "Grizzly Bears")
    {card, s} = give(s, first, "Prismatic Strands")
    s = activate(s, pest, 0)
    s = s |> cast(card) |> both_pass()
    s = act!(s, Enum.find(options(s), &(inspect(&1) =~ ":B")))
    s = resolve(s)
    assert {life(s, first), life(s, second), State.permanent(s, bears).damage} == {20, 20, 0}
  end

  test "Cryoshatter: a new object isn't the creature that was tapped" do
    {s, first, second} = table()
    s = lands(s, first, "Tundra", 1) |> lands(second, "Plains", 2)
    {looter, s} = put(s, second, "Merfolk Looter")
    {card, s} = give(s, first, "Cryoshatter")
    s = s |> cast_choosing(card, [permanent(looter)]) |> resolve()
    s = pass_until(s, at(2, :main1))
    s = activate(s, looter, 0)
    # Its last ability is on top of what the tapping paid for.
    assert length(s.stack) == 2
    {blink, s} = give(s, second, "Momentary Blink")
    s = s |> cast_choosing(blink, [permanent(looter)]) |> finish()
    assert [_] = mine(s, second, "Merfolk Looter")
    assert "Cryoshatter" in graveyard(s, first)
  end

  test "Repulse on a token; Snakeskin Veil in response makes the target illegal, and no card" do
    {s, first, second} = table()
    s = lands(s, first, "Island", 3) |> lands(second, "Forest", 1)
    {bears, s} = put(s, second, "Grizzly Bears")
    {repulse, s} = give(s, first, "Repulse")
    {veil, s} = give(s, second, "Snakeskin Veil")
    s = s |> cast_choosing(repulse, [permanent(bears)]) |> act!(:pass)
    n = length(hand(s, first))
    s = s |> cast_choosing(veil, [permanent(bears)]) |> resolve()
    assert on_battlefield?(s, bears)
    assert length(hand(s, first)) == n
  end

  test "a creature gone before it explores: a land is still taken, a nonland may still go" do
    {s, first, _} = table()
    s = lands(s, first, "Forest", 3)
    text = "Test Scout {1}{G}\nCreature — Merfolk 2/1\nWhen this creature enters, it explores."
    {:ok, card, _} = Oracle.parse(text)
    card = struct!(Card, Map.drop(card, [:faces, :whole]))
    scout = %Object{id: s.next_id, card: card, owner: first, controller: first}
    s = State.update_player(s, first, &%{&1 | hand: [scout | &1.hand]})
    s = %{s | next_id: s.next_id + 1}
    {_, s} = on_top(s, first, "Lightning Bolt")
    {_, s} = on_top(s, first, "Island")
    s = s |> cast(scout.id) |> both_pass()
    [r] = mine(s, first, "Test Scout")
    s = buried(s, r.id)
    land = both_pass(s)
    assert "Island" in hand(land, first)
    {_, s} = on_top(s, first, "Lightning Bolt")
    s = both_pass(s)
    assert :graveyard in options(s)
    s = act!(s, :graveyard)
    assert "Lightning Bolt" in graveyard(s, first)
  end

  test "Cavern Harpy: a blue or black creature back, itself too; 1 life to save it, at 1 life too" do
    {s, first, second} = table()
    s = lands(s, first, "Underground Sea", 2)
    {looter, s} = put(s, first, "Merfolk Looter")
    {_, s} = put(s, first, "Grizzly Bears")
    {_, s} = put(s, second, "Merfolk Looter")
    {card, s} = give(s, first, "Cavern Harpy")
    s = s |> cast(card) |> both_pass()
    [h] = mine(s, first, "Cavern Harpy")
    s = both_pass(s)
    assert length(options(s)) == 2
    s = act!(s, Enum.find(options(s), &(inspect(&1) =~ "#{looter}")))
    assert "Merfolk Looter" in hand(s, first)
    s = State.update_player(s, first, &%{&1 | life: 1})
    dead = act!(s, {:activate, h.id, 0})
    assert life(dead, first) == 0
    s = State.update_player(s, first, &%{&1 | life: 5})
    s = act!(s, {:activate, h.id, 0})
    assert life(s, first) == 4
    # Activated again in response: the second does nothing.
    s = act!(s, {:activate, h.id, 0})
    s = resolve(s)
    assert life(s, first) == 3
    assert Enum.count(hand(s, first), &(&1 == "Cavern Harpy")) == 1
  end

  test "Striped Riverwinder: cycled for {U}" do
    {s, first, _} = table()
    s = lands(s, first, "Island", 1)
    {card, s} = give(s, first, "Striped Riverwinder")
    n = length(hand(s, first))
    s = s |> act!({:activate_in_hand, card, 0}) |> pay() |> resolve()
    assert length(hand(s, first)) == n
    assert graveyard(s, first) == ["Striped Riverwinder"]
  end
end
