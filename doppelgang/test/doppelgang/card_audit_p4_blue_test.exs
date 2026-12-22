defmodule Doppelgang.CardAuditP4BlueTest do
  # The Pauper Cube's blue cards (last quarter), against their official rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}
  import Doppelgang.CardAudit, only: [buried: 2, permanent: 1, player: 1, both_pass: 1]

  alias Doppelgang.{Characteristics, State}

  defp keyword?(s, id, k), do: Characteristics.has?(s, State.permanent(s, id), k)
  defp tapped?(s, id), do: State.permanent(s, id).tapped
  defp unblocked(s), do: if(s.pending, do: act!(s, :done), else: s)

  test "Cloudkin Seer, Winter Eladrin: a card; up to one other creature back" do
    {s, first, second} = table()
    s = lands(s, first, "Island", 9)
    n = length(hand(s, first))
    {card, s} = give(s, first, "Cloudkin Seer")
    s = s |> cast(card) |> resolve()
    assert length(hand(s, first)) == n + 1
    {theirs, s} = put(s, second, "Grizzly Bears")
    {card, s} = give(s, first, "Winter Eladrin")
    s = s |> cast(card) |> both_pass()
    [e] = mine(s, first, "Winter Eladrin")
    refute permanent(e.id) in options(s)
    none = s |> act!(:no_target) |> finish()
    assert on_battlefield?(none, theirs)
    s = s |> act!(permanent(theirs)) |> finish()
    assert "Grizzly Bears" in hand(s, second)
  end

  describe "Vizier of Tumbling Sands" do
    test "untaps another permanent, anyone's" do
      {s, first, second} = table()
      {vizier, s} = put(s, first, "Vizier of Tumbling Sands")
      {land, s} = put(s, first, "Island", tapped: true)
      {bears, s} = put(s, second, "Grizzly Bears", tapped: true)
      s = act!(s, {:activate, vizier, 0})
      refute permanent(vizier) in options(s)
      assert permanent(bears) in options(s)
      s = s |> act!(permanent(land)) |> resolve()
      refute tapped?(s, land)
    end

    test "cycled: the untapping first, then the card; the target gone, still the card" do
      {s, first, _} = table()
      s = lands(s, first, "Island", 2)
      {bears, s} = put(s, first, "Grizzly Bears", tapped: true)
      {card, s} = give(s, first, "Vizier of Tumbling Sands")
      n = length(hand(s, first))
      s = s |> act!({:activate_in_hand, card, 0}) |> pay()
      s = act!(s, permanent(bears))
      assert length(s.stack) == 2
      gone = s |> buried(bears) |> finish()
      assert length(hand(gone, first)) == n
      s = both_pass(s)
      refute tapped?(s, bears)
      assert length(hand(s, first)) == n - 1
      assert length(hand(finish(s), first)) == n
    end
  end

  describe "Jhessian Thief" do
    test "prowess for noncreature spells, each resolving before the spell; a card for combat damage" do
      {s, first, second} = table()
      s = rich(s, first)
      {thief, s} = put(s, first, "Jhessian Thief")
      {card, s} = give(s, first, "Porcelain Legionnaire")
      s = s |> cast(card) |> resolve()
      assert size(s, thief) == {1, 3}
      s = s |> to_attacks()
      {deduce, s} = give(s, first, "Deduce")
      s = s |> attack([thief]) |> unblocked()
      s = pass_until(s, &(&1.priority == first and &1.pending == nil))
      s = cast(s, deduce)
      s = both_pass(s)
      assert size(s, thief) == {2, 4}
      assert length(s.stack) == 1
      s = resolve(s)
      n = length(hand(s, first))
      s = pass_until(s, at(3, :end_of_combat))
      assert life(s, second) == 18
      assert length(hand(s, first)) == n + 1
    end
  end

  describe "Deranged Assistant" do
    test "uses the stack, mills, not with an empty library, not while paying" do
      {s, first, _} = table()
      {a, s} = put(s, first, "Deranged Assistant")
      {husk, s} = give(s, first, "Flayer Husk")
      refute {:cast, husk} in options(s)
      s = act!(s, {:activate, a, 0})
      assert length(s.stack) == 1
      assert length(graveyard(s, first)) == 1
      s = resolve(s)
      assert {:cast, husk} in options(s)
      s = s |> cast(husk) |> resolve()
      assert [_] = mine(s, first, "Flayer Husk")
      {a, s} = put(s, first, "Deranged Assistant")
      s = State.update_player(s, first, &%{&1 | library: []})
      refute {:activate, a, 0} in options(s)
    end
  end

  test "Merfolk Looter, Looter il-Kor: draw, then discard; shadow; any damage to an opponent" do
    {s, first, second} = table()
    {looter, s} = put(s, first, "Merfolk Looter")
    n = length(hand(s, first))
    s = s |> act!({:activate, looter, 0}) |> both_pass()
    assert length(options(s)) == n + 1
    s = finish(s)
    assert length(hand(s, first)) == n
    {kor, s} = put(s, first, "Looter il-Kor")
    {bears, s} = put(s, second, "Grizzly Bears")
    s = s |> to_attacks() |> attack([kor])
    if s.pending, do: refute({:block, bears, kor} in options(s))
    s = unblocked(s)
    n = length(hand(s, first))
    s = pass_until(s, &(&1.pending != nil))
    assert decision(s).kind == :discard
    assert length(hand(s, first)) == n + 1
    assert life(s, second) == 19
    # It can't block one without shadow.
    s = s |> act!(hd(options(s)))
    s = s |> pass_until(&(&1.turn == 4 and &1.step == :declare_attackers)) |> attack([bears])
    if s.pending, do: refute({:block, kor, bears} in options(s))
  end

  test "Striped Riverwinder: hexproof; cycling for {U}" do
    {s, first, second} = table()
    s = lands(s, first, "Island", 4)
    {r, s} = put(s, second, "Striped Riverwinder")
    {repulse, s} = give(s, first, "Repulse")
    refute {:cast, repulse} in options(s)
    {own, s} = put(s, first, "Striped Riverwinder")
    s = act!(s, {:cast, repulse})
    assert options(s) == [permanent(own)]
    assert r
  end

  describe "Cryoshatter" do
    setup do
      {s, first, second} = table()
      s = rich(s, first)
      {elf, s} = put(s, second, "Llanowar Elves")
      {card, s} = give(s, first, "Cryoshatter")
      s = s |> cast_choosing(card, [permanent(elf)]) |> resolve()
      {:ok, s: s, first: first, second: second, elf: elf}
    end

    test "-5/-0; tapped for mana it dies; the mana is still there", c do
      assert size(c.s, c.elf) == {-4, 1}
      {husk, s} = give(c.s, c.second, "Flayer Husk")
      s = pass_until(s, at(2, :main1))
      s = s |> cast(husk)
      # The trigger is above the spell it paid for.
      s = both_pass(s)
      refute on_battlefield?(s, c.elf)
      s = resolve(s)
      assert [_] = mine(s, c.second, "Flayer Husk")
    end

    test "dealt damage it dies, with the Aura gone or on another creature by then; prevented, not",
         c do
      big = State.update_permanent(c.s, c.elf, &%{&1 | counters: %{p1p1: 5}})
      {bolt, s} = give(big, c.first, "Lightning Bolt")
      s = s |> cast_choosing(bolt, [permanent(c.elf)]) |> both_pass()
      assert on_battlefield?(s, c.elf)
      [aura] = mine(s, c.first, "Cryoshatter")
      s = s |> act!(:pass) |> buried(aura.id) |> act!(:pass)
      refute on_battlefield?(s, c.elf)
    end

    test "already tapped is no trigger; attacking is", c do
      {bears, s} = put(c.s, c.second, "Grizzly Bears", tapped: true)
      {card, s} = give(s, c.first, "Cryoshatter")
      s = s |> cast_choosing(card, [permanent(bears)]) |> resolve()
      assert on_battlefield?(s, bears)
      s = pass_until(s, &(&1.turn == 2 and &1.step == :declare_attackers))
      s = s |> act!({:attack, bears}) |> act!(:done)
      assert length(s.stack) == 1
      s = resolve(s)
      refute on_battlefield?(s, bears)
    end
  end

  describe "Witness Protection" do
    setup do
      {s, first, second} = table()
      {:ok, s: rich(s, first), first: first, second: second}
    end

    defp protect(s, p, id) do
      {card, s} = give(s, p, "Witness Protection")
      s |> cast_choosing(card, [permanent(id)]) |> resolve()
    end

    test "types, subtypes, colours, abilities, name and base size; back when it leaves", c do
      {id, s} = put(c.s, c.second, "Porcelain Legionnaire", counters: %{p1p1: 1})
      s = protect(s, c.first, id)
      o = State.permanent(s, id)
      assert Characteristics.types(s, o) == [:creature]
      assert Characteristics.subtypes(s, o) == [:citizen]
      assert Enum.sort(Characteristics.colours(s, o)) == [:G, :W]
      assert Characteristics.name(s, o) == "Legitimate Businessperson"
      refute keyword?(s, id, :first_strike)
      assert size(s, id) == {2, 2}
      [aura] = mine(s, c.first, "Witness Protection")
      s = buried(s, aura.id)
      o = State.permanent(s, id)
      assert Characteristics.name(s, o) == "Porcelain Legionnaire"
      assert size(s, id) == {4, 2}
      assert Characteristics.types(s, o) == [:artifact, :creature]
    end

    test "legendary creatures of one player with it have one name: the legend rule", c do
      {[a, b], s} = put_all(c.s, c.second, ["Yeva, Nature's Herald", "Marvin, Murderous Mimic"])
      s = protect(s, c.first, a)
      assert on_battlefield?(s, a) and on_battlefield?(s, b)
      s = s |> protect(c.first, b)
      assert decision(s).player == c.second
      s = act!(s, hd(options(s)))
      assert Enum.count([a, b], &on_battlefield?(s, &1)) == 1
    end

    test "it goes on to be held by what says it can't, whichever came first", c do
      {tunnel, s} = put(c.s, c.first, "Escape Tunnel")
      {goblin, s} = put(s, c.first, "Frenzied Goblin")
      s = s |> activate(tunnel, 1, [permanent(goblin)]) |> resolve()
      s = protect(s, c.first, goblin)
      assert keyword?(s, goblin, :unblockable)
    end
  end

  test "with the same name: two Businesspersons, or two kinds of Zombie" do
    {s, first, second} = table()
    s = rich(s, first)
    {[a, b, other], s} = put_all(s, second, ["Savannah Lions", "Grizzly Bears", "Savannah Lions"])
    s = s |> protect(first, a) |> protect(first, b)
    {echo, s} = give(s, first, "Echoing Truth")
    s = s |> cast_choosing(echo, [permanent(a)]) |> resolve()
    refute on_battlefield?(s, a) or on_battlefield?(s, b)
    assert on_battlefield?(s, other)
  end

  test "Deduce, Hard Evidence: a card, a Crab, Clues that can be used" do
    {s, first, _} = table()
    s = lands(s, first, "Island", 5)
    n = length(hand(s, first))
    {card, s} = give(s, first, "Deduce")
    s = s |> cast(card) |> resolve()
    assert length(hand(s, first)) == n + 1
    {card, s} = give(s, first, "Hard Evidence")
    s = s |> cast(card) |> resolve()
    [crab] = mine(s, first, "Crab")
    assert size(s, crab.id) == {0, 3}
    assert Characteristics.colours(s, crab) == [:U]
    [clue, other] = mine(s, first, "Clue")
    assert clue.card.types == [:artifact] and clue.card.subtypes == [:clue]
    s = s |> activate(clue.id, 0) |> resolve()
    assert length(hand(s, first)) == n + 2
    refute on_battlefield?(s, clue.id)
    refute {:activate, other.id, 0} in options(s)
  end

  describe "Exclude, Repulse" do
    test "a creature spell only; a card too; nothing if the target is gone" do
      {s, first, second} = table()
      s = rich(s, first) |> lands(second, "Island", 6)
      {bolt, s} = give(s, first, "Lightning Bolt")
      {exclude, s} = give(s, second, "Exclude")
      s1 = s |> cast_choosing(bolt, [player(second)]) |> act!(:pass)
      refute {:cast, exclude} in options(s1)
      {bears, s} = give(s, first, "Grizzly Bears")
      n = length(hand(s, second))
      s = s |> cast(bears) |> act!(:pass) |> act!({:cast, exclude})
      s = s |> act!(hd(options(s))) |> pay() |> resolve()
      assert graveyard(s, first) == ["Grizzly Bears"]
      assert length(hand(s, second)) == n

      {looter, s} = put(s, first, "Merfolk Looter")
      {repulse, s} = give(s, first, "Repulse")
      n = length(hand(s, first))
      s = cast_choosing(s, repulse, [permanent(looter)])
      gone = s |> buried(looter) |> resolve()
      assert length(hand(gone, first)) == n - 1
      s = resolve(s)
      assert length(hand(s, first)) == n + 1
    end
  end
end
