defmodule Doppelgang.SetBlbCheckTest do
  # What was wrong when every card of Bloomburrow was read and played one by one.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Card, Object, State}

  # Plays on until nothing waits, taking `picks` as they're offered, else what's offered first.
  defp go(s, picks \\ []) do
    cond do
      s.pending == nil and s.stack == [] ->
        s

      s.pending == nil ->
        s |> act!(:pass) |> go(picks)

      decision(s).kind == :pay ->
        s |> pay() |> go(picks)

      true ->
        offered = options(s)
        pick = Enum.find(picks, &(&1 in offered))
        s |> act!(pick || hd(offered)) |> go(List.delete(picks, pick))
    end
  end

  defp play(s, p, name, picks) do
    {id, s} = give(s, p, name)
    s |> act!({:cast, id}) |> go(picks)
  end

  defp at_main do
    {s, a, b} = table()
    s = s |> rich(a, 6) |> rich(b, 3)
    {Enum.reduce([a, b], s, &few_cards(&2, &1)), a, b}
  end

  defp few_cards(s, p), do: State.update_player(s, p, &%{&1 | hand: Enum.take(&1.hand, 2)})
  defp cards(s, p), do: length(State.hand(s, p))

  defp token(s, p, name) do
    o = %Object{id: s.next_id, card: Card.token(name), owner: p, controller: p, token: true}
    {o.id, %{State.put_battlefield(s, s.battlefield ++ [o]) | next_id: s.next_id + 1}}
  end

  defp permanent(id), do: {:target, {:permanent, id}}

  defp offered(s, id),
    do: Enum.filter(options(s), &(is_tuple(&1) and tuple_size(&1) > 1 and elem(&1, 1) == id))

  test "\"another target creature card\" isn't the card itself (Bonebind Orator)" do
    {s, a, _} = at_main()
    {orator, s} = in_graveyard(s, a, "Bonebind Orator")
    assert offered(s, orator) == []
    {bears, s} = in_graveyard(s, a, "Grizzly Bears")
    assert [ability] = offered(s, orator)
    assert options(act!(s, ability)) == [{:target, {:card, bears}}]
  end

  test "nor what a creature became as it died (Carrion Thrash)" do
    {s, a, _} = at_main()
    {thrash, s} = put(s, a, "Carrion Thrash")
    s = play(s, a, "Murder", [permanent(thrash), :yes])
    assert "Carrion Thrash" in graveyard(s, a)
  end

  test "one mana of any colour once each turn, whichever it is (Three Tree Mascot)" do
    {s, a, _} = table()
    s = lands(s, a, "Plains", 2)
    {mascot, s} = put(s, a, "Three Tree Mascot")

    for plains <- mine(s, a, "Plains"), reduce: s do
      s -> act!(s, {:activate, plains.id, 0})
    end
    |> then(fn s ->
      assert length(offered(s, mascot)) == 5
      s = act!(s, {:activate, mascot, 3})
      assert State.player(s, a).mana == %{W: 1, R: 1}
      assert offered(s, mascot) == []
    end)
  end

  test "a land on top may go to the hand instead (Fecund Greenshell)" do
    for {top, pick, to} <- [
          {"Forest", :yes, :battlefield},
          {"Forest", :no, :hand},
          {"Shock", :no, :hand}
        ] do
      {s, a, _} = at_main()
      {_, s} = on_top(s, a, top)
      before = {length(mine(s, a, "Forest")), cards(s, a)}
      s = play(s, a, "Fecund Greenshell", [pick])
      after_it = {length(mine(s, a, "Forest")), cards(s, a)}
      {lands, hand} = before

      assert after_it == if(to == :hand, do: {lands, hand + 1}, else: {lands + 1, hand})
    end
  end

  test "red or green for each Raccoon, not all of one (Muerra)" do
    {s, a, _} = at_main()
    {_, s} = put(s, a, "Muerra, Trash Tactician")
    {_, s} = put(s, a, "Bakersbane Duo")
    s = s |> pass_until(&(&1.turn == 3 and &1.step == :main1 and &1.stack != [])) |> go()
    assert State.player(s, a).mana == %{{:either, [:R, :G]} => 2}
  end

  test "a token exiled doesn't come back, and isn't an Otter then (Splash Portal)" do
    {s, a, _} = at_main()
    {otter, s} = token(s, a, "Otter")
    {rat, s} = put(s, a, "Nightwhorl Hermit")
    before = cards(s, a)
    assert s |> play(a, "Splash Portal", [permanent(otter)]) |> cards(a) == before
    assert s |> play(a, "Splash Portal", [permanent(rat)]) |> cards(a) == before + 1
  end

  test "\"when you do\" only if three cards were milled (Wick's Patrol)" do
    for {n, alive?} <- [{2, true}, {3, false}] do
      {s, a, b} = at_main()
      {giant, s} = put(s, b, "Hill Giant")
      s = State.update_player(s, a, &%{&1 | library: []})
      s = Enum.reduce(1..n, s, fn _, s -> s |> on_top(a, "Hill Giant") |> elem(1) end)
      s = play(s, a, "Wick's Patrol", [permanent(giant)])
      assert on_battlefield?(s, giant) == alive?
    end
  end

  test "\"another creature you control\" isn't the one that says so (Mistbreath Elder)" do
    {s, a, _} = at_main()
    {elder, s} = put(s, a, "Mistbreath Elder")
    upkeep = &(&1.turn == 3 and &1.pending != nil)
    alone = pass_until(s, upkeep)
    assert options(alone) == [:yes, :no]
    assert alone |> go([:no]) |> size(elder) == {2, 2}

    {bears, s} = put(s, a, "Grizzly Bears")
    s = pass_until(s, upkeep)
    assert options(s) == [{:choose, bears}]
    assert s |> go() |> size(elder) == {3, 3}
  end

  test "the card discarded for it is cast (The Infamous Cruelclaw)" do
    {s, a, b} = start()
    s = s |> rich(a, 3) |> few_cards(a)
    {weasel, s} = put(s, a, "The Infamous Cruelclaw")
    s = pass_until(s, at(3, :main1))
    {shock, s} = on_top(s, a, "Shock")
    s = s |> pass_until(&(&1.step == :declare_attackers)) |> attack([weasel])
    s = pass_until(s, &(decision(&1).kind == :may))
    s = s |> act!(:yes) |> then(&act!(&1, hd(options(&1))))
    assert [{:choose, card}] = options(s)
    refute card == shock
    assert s |> act!({:choose, card}) |> go([{:target, {:player, b}}]) |> life(b) == 15
  end

  test "two returned at once see each other go (Dour Port-Mage)" do
    {s, a, _} = at_main()
    {[mage, bears], s} = put_all(s, a, ["Dour Port-Mage", "Grizzly Bears"])
    before = cards(s, a)
    s = play(s, a, "Calamitous Tide", [permanent(mage), permanent(bears)])
    # Both, two drawn and one discarded, and one for the Bears.
    assert cards(s, a) == before + 2 + 1 + 1
  end

  test "tapping the same tokens is one way to pay, in whatever order (Baylen)" do
    {s, a, _} = table()
    {baylen, s} = put(s, a, "Baylen, the Haymaker")
    mana = fn s -> Enum.count(options(s), &match?({:activate, ^baylen, _, _}, &1)) end
    {_, s} = token(s, a, "Rabbit")
    assert mana.(s) == 0
    {_, s} = token(s, a, "Rabbit")
    assert mana.(s) == 5
    {_, s} = token(s, a, "Rabbit")
    assert mana.(s) == 5
    {_, s} = token(s, a, "Otter")
    assert mana.(s) == 10
  end
end
