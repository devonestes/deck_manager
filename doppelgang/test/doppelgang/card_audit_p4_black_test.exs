defmodule Doppelgang.CardAuditP4BlackTest do
  # The Pauper Cube's black cards (last quarter), against their official rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}
  import Doppelgang.CardAudit, only: [buried: 2, permanent: 1, player: 1, both_pass: 1]

  alias Doppelgang.{Characteristics, State}

  defp keyword?(s, id, k), do: Characteristics.has?(s, State.permanent(s, id), k)
  defp grave_id(s, p, n), do: Enum.find(State.player(s, p).graveyard, &(&1.card.name == n)).id
  defp empty_hand(s, p), do: State.update_player(s, p, &%{&1 | hand: []})

  defp zombies(s, p),
    do: for(o <- s.battlefield, o.controller == p, o.token, o.card.subtypes == [:zombie], do: o)

  test "Grim Bauble: -2/-2 on an opponent's creature; surveil 2" do
    {s, first, second} = table()
    s = lands(s, first, "Swamp", 4)
    {own, s} = put(s, first, "Grizzly Bears")
    {theirs, s} = put(s, second, "Grizzly Bears")
    {card, s} = give(s, first, "Grim Bauble")
    s = s |> cast(card) |> both_pass()
    assert options(s) == [permanent(theirs)] or not on_battlefield?(s, theirs) or s.stack != []
    s = finish(s)
    refute on_battlefield?(s, theirs)
    assert on_battlefield?(s, own)
    [b] = mine(s, first, "Grim Bauble")
    s = activate(s, b.id, 0)
    refute on_battlefield?(s, b.id)
    s = both_pass(s)
    assert decision(s).kind == :surveil
  end

  describe "Iron Apprentice" do
    test "all its counters, as it last was; nothing without counters" do
      {s, first, second} = table()
      {[a, bears], s} = put_all(s, first, ["Iron Apprentice", "Grizzly Bears"])
      {theirs, s} = put(s, second, "Grizzly Bears")
      s = State.update_permanent(s, a, &%{&1 | counters: %{p1p1: 3, m0m1: 1, charge: 1}})
      died = s |> buried(a) |> act!(:pass)
      refute permanent(theirs) in options(died)
      died = died |> act!(permanent(bears)) |> finish()
      assert State.permanent(died, bears).counters == %{p1p1: 3, m0m1: 1, charge: 1}

      {[a, _], s} = put_all(s, first, ["Iron Apprentice", "Grizzly Bears"])
      s = State.update_permanent(s, a, &%{&1 | counters: %{}})
      assert (s |> buried(a) |> act!(:pass)).stack == []
    end

    test "enters with one; -1/-1 on it takes it and gives the +1/+1 counter" do
      {s, first, _} = table()
      s = lands(s, first, "Swamp", 1)
      {bears, s} = put(s, first, "Grizzly Bears")
      {card, s} = give(s, first, "Iron Apprentice")
      s = s |> cast(card) |> resolve()
      [a] = mine(s, first, "Iron Apprentice")
      assert size(s, a.id) == {1, 1}
      s = lands(s, first, "Swamp", 1)
      {slip, s} = give(s, first, "Tragic Slip")
      s = s |> cast_choosing(slip, [permanent(a.id)]) |> both_pass()
      s = if s.pending, do: act!(s, permanent(bears)), else: s
      s = finish(s)
      assert counters(s, bears, :p1p1) == 1
    end
  end

  describe "Snarling Gorehound" do
    setup do
      {s, first, second} = table()
      {hound, s} = put(s, first, "Snarling Gorehound")
      {:ok, s: rich(s, first), first: first, second: second, hound: hound}
    end

    test "power as it entered, counters and bonuses included; tokens too; yours only, not itself",
         c do
      for {name, kind} <- [
            {"Grizzly Bears", :surveil},
            {"Porcelain Legionnaire", nil},
            {"Flayer Husk", :surveil}
          ] do
        {card, s} = give(c.s, c.first, name)
        s = s |> cast(card) |> resolve()
        assert (s.pending && decision(s).kind) == kind, name
      end

      {card, s} = give(c.s, c.first, "Nyxborn Hydra")
      s = act!(s, {:cast, card})
      big = s |> act!({:x, 3}) |> pay() |> resolve()
      assert big.pending == nil
      small = s |> act!({:x, 2}) |> pay() |> resolve()
      assert decision(small).kind == :surveil
      # Its own entering, a 1/1.
      {card, s} = give(c.s, c.first, "Snarling Gorehound")
      s = s |> cast(card) |> both_pass()
      assert length(s.stack) == 1
    end

    test "growing after it triggered changes nothing", c do
      {card, s} = give(c.s, c.first, "Grizzly Bears")
      s = s |> cast(card) |> both_pass()
      [bears] = mine(s, c.first, "Grizzly Bears")
      s = State.update_permanent(s, bears.id, &%{&1 | counters: %{p1p1: 5}})
      assert decision(resolve(s)).kind == :surveil
    end
  end

  test "Unwilling Ingredient: exiled for a card and 1 life, at instant speed" do
    {s, first, _} = table()
    s = lands(s, first, "Swamp", 3)
    {frog, s} = in_graveyard(s, first, "Unwilling Ingredient")
    s = pass_until(s, at(1, :end))
    n = length(hand(s, first))
    s = s |> act!({:activate_in_graveyard, frog, 0}) |> pay()
    assert graveyard(s, first) == []
    s = resolve(s)
    assert {length(hand(s, first)), life(s, first)} == {n + 1, 19}
  end

  describe "Scurrilous Sentry" do
    test "connives: a counter for a nonland card only" do
      {s, first, _} = table()
      s = s |> lands(first, "Swamp", 4) |> empty_hand(first)
      {_, s} = give(s, first, "Lightning Bolt")
      {card, s} = give(s, first, "Scurrilous Sentry")
      s = s |> cast(card) |> both_pass() |> both_pass()
      [sentry] = mine(s, first, "Scurrilous Sentry")
      assert length(options(s)) == 2

      sizes =
        for o <- options(s) do
          d = act!(s, o)
          {graveyard(d, first), size(d, sentry.id)}
        end

      assert Enum.sort(sizes) == [{["Lightning Bolt"], {3, 4}}, {["Plains"], {2, 3}}]
      gone = s |> buried(sentry.id)
      assert gone |> act!(hd(options(gone))) |> finish() |> hand(first) |> length() == 1
    end

    test "attacking too; dead in response it still connives" do
      {s, first, _} = table()
      {sentry, s} = put(s, first, "Scurrilous Sentry")
      s = s |> to_attacks() |> act!({:attack, sentry}) |> act!(:done)
      n = length(hand(s, first))
      s = s |> buried(sentry) |> both_pass()
      assert decision(s).kind == :discard
      assert length(options(s)) == n + 1
    end
  end

  describe "Dimir Guildmage" do
    test "either player; sorcery timing; the discarder chooses" do
      {s, first, second} = table()
      s = lands(s, first, "Underground Sea", 4)
      {mage, s} = put(s, first, "Dimir Guildmage")
      n = length(hand(s, second))
      drawn = s |> activate(mage, 0, [player(second)]) |> resolve()
      assert length(hand(drawn, second)) == n + 1
      s = s |> activate(mage, 1, [player(second)]) |> resolve()
      assert decision(s).player == second
      assert length(finish(s) |> hand(second)) == n - 1

      {mage, s} =
        {mage, s |> finish() |> lands(first, "Underground Sea", 4) |> pass_until(at(1, :end))}

      refute {:activate, mage, 0} in options(s)
    end

    test "castable with either colour" do
      for land <- ["Swamp", "Island"] do
        {s, first, _} = table()
        s = lands(s, first, land, 2)
        {card, s} = give(s, first, "Dimir Guildmage")
        assert [_] = s |> cast(card) |> resolve() |> mine(first, "Dimir Guildmage")
      end
    end
  end

  test "Chitin Gravestalker: an artifact creature counts once, others not; never less than {B}; cycling" do
    {s, first, second} = table()
    s = lands(s, first, "Swamp", 3)
    {card, s} = give(s, first, "Chitin Gravestalker")
    grave = fn s, p, names -> Enum.reduce(names, s, &elem(in_graveyard(&2, p, &1), 1)) end
    s = grave.(s, second, List.duplicate("Grizzly Bears", 5))
    s = grave.(s, first, ["Porcelain Legionnaire", "Flayer Husk", "Lightning Bolt", "Swamp"])
    refute {:cast, card} in options(s)
    s3 = grave.(s, first, ["Grizzly Bears"])
    assert {:cast, card} in options(s3)
    s9 = grave.(s, first, List.duplicate("Grizzly Bears", 9)) |> cast(card)
    assert Enum.count(s9.battlefield, & &1.tapped) == 1
    n = length(hand(s, first))
    s = s |> act!({:activate_in_hand, card, 0}) |> pay() |> resolve()
    assert length(hand(s, first)) == n
    assert Enum.count(s.battlefield, & &1.tapped) == 2
  end

  describe "Okiba-Gang Shinobi" do
    test "ninjutsu: tapped, attacking, unblocked; two cards, all if fewer" do
      for cards <- [3, 1] do
        {s, first, second} = table()
        s = lands(s, first, "Swamp", 4)
        {bears, s} = put(s, first, "Grizzly Bears")
        s = to_attacks(s)
        {ninja, s} = give(s, first, "Okiba-Gang Shinobi")
        s = attack(s, [bears])
        s = if s.pending, do: act!(s, :done), else: s
        s = pass_until(s, &(&1.priority == first and &1.pending == nil))
        assert s.step == :declare_blockers

        s = act!(s, {:activate_in_hand, ninja, 0})
        s = s |> act!(hd(options(s))) |> pay()
        assert "Grizzly Bears" in hand(s, first)
        s = both_pass(s)
        [o] = mine(s, first, "Okiba-Gang Shinobi")
        assert o.tapped and o.id in s.attackers
        s = empty_hand(s, second)
        s = Enum.reduce(1..cards, s, fn _, s -> s |> give(second, "Swamp") |> elem(1) end)
        s = pass_until(s, &(&1.step == :combat_damage))
        assert life(s, second) == 17
        s = s |> finish()
        assert length(hand(s, second)) == max(cards - 2, 0)
      end
    end
  end

  test "Liliana's Specter, Vampire Sovereign: the opponent chooses; 3 life each way" do
    {s, first, second} = table()
    s = lands(s, first, "Swamp", 8)
    {card, s} = give(s, first, "Liliana's Specter")
    n = length(hand(s, second))
    s = s |> cast(card) |> resolve()
    assert decision(s).player == second
    s = finish(s)
    assert length(hand(s, second)) == n - 1
    {card, s} = give(s, first, "Vampire Sovereign")
    s = s |> cast(card) |> finish()
    assert {life(s, first), life(s, second)} == {23, 17}
  end

  test "Carrier Thrall: a colourless 1/1 Scion whose mana doesn't use the stack" do
    {s, first, _} = table()
    {t, s} = put(s, first, "Carrier Thrall")
    s = s |> buried(t) |> act!(:pass) |> resolve()
    [scion] = mine(s, first, "Eldrazi Scion")
    assert size(s, scion.id) == {1, 1}
    assert Characteristics.colours(s, scion) == []
    assert Enum.sort(scion.card.subtypes) == [:eldrazi, :scion]
    {husk, s} = give(s, first, "Flayer Husk")
    s = s |> pass_until(at(1, :main2)) |> cast(husk) |> resolve()
    assert mine(s, first, "Eldrazi Scion") == []
    assert [_] = mine(s, first, "Flayer Husk")
  end

  describe "Nested Shambler" do
    test "as many tapped Squirrels as its power as it last was" do
      for {counters, n} <- [{%{}, 1}, {%{p1p1: 2}, 3}, {%{m1m1: 1}, 0}] do
        {s, first, _} = table()
        {z, s} = put(s, first, "Nested Shambler", counters: counters)
        s = s |> buried(z) |> act!(:pass) |> resolve()
        squirrels = mine(s, first, "Squirrel")
        assert length(squirrels) == n

        for q <- squirrels do
          assert q.tapped and size(s, q.id) == {1, 1}
          assert Characteristics.colours(s, q) == [:G]
        end
      end
    end

    test "power below 0 as it died: none; pumped, more" do
      {s, first, _} = table()
      s = rich(s, first)
      {z, s} = put(s, first, "Nested Shambler")
      {rally, s} = give(s, first, "Rally the Peasants")
      s = s |> cast(rally) |> resolve() |> buried(z) |> act!(:pass) |> resolve()
      assert length(mine(s, first, "Squirrel")) == 3
    end
  end

  describe "Diregraf Horde" do
    test "two decayed Zombies, then up to two cards exiled from any graveyards" do
      {s, first, second} = table()
      s = lands(s, first, "Swamp", 5)
      {_, s} = in_graveyard(s, first, "Lightning Bolt")
      {_, s} = in_graveyard(s, second, "Swamp")
      {card, s} = give(s, first, "Diregraf Horde")
      s = s |> cast(card) |> both_pass()
      assert s.pending == nil
      s = both_pass(s)
      zombies = zombies(s, first)
      assert length(zombies) == 2
      for z <- zombies, do: assert(size(s, z.id) == {2, 2} and keyword?(s, z.id, :decayed))
      assert decision(s).kind == :target
      assert length(options(s)) == 3
      none = s |> act!(:no_target)
      none = if none.pending, do: act!(none, :no_target), else: none
      none = finish(none)
      assert length(graveyard(none, first)) == 1
      s = finish(s)
      assert graveyard(s, first) == [] and graveyard(s, second) == []
    end

    test "decayed: can't block; sacrificed at end of combat, even if it lost decayed" do
      {s, first, second} = table()
      s = lands(s, first, "Swamp", 5)
      {card, s} = give(s, first, "Diregraf Horde")
      s = s |> cast(card) |> finish()
      [a, b] = zombies(s, first)
      {bears, s} = put(s, second, "Grizzly Bears")
      s = pass_until(s, &(&1.turn == 2 and &1.step == :declare_attackers))
      s = attack(s, [bears])
      for o <- options(s), match?({:block, _, _}, o), do: refute(elem(o, 1) in [a.id, b.id])
      s = act!(s, :done)
      s = pass_until(s, &(&1.turn == 3 and &1.step == :declare_attackers))
      s = attack(s, [a.id])
      s = lands(s, second, "Island", 1)
      s = if s.pending, do: act!(s, :done), else: s
      s = pass_until(s, at(3, :main2))
      refute on_battlefield?(s, a.id)
      assert on_battlefield?(s, b.id)
    end
  end

  test "Mire Triton, Thorn of the Black Rose: two milled, 2 life; the monarch" do
    {s, first, _} = table()
    s = lands(s, first, "Swamp", 6)
    {card, s} = give(s, first, "Mire Triton")
    s = s |> cast(card) |> resolve()
    assert {length(graveyard(s, first)), life(s, first)} == {2, 22}
    {card, s} = give(s, first, "Thorn of the Black Rose")
    s = s |> cast(card) |> resolve()
    assert s.monarch == first
    [t] = mine(s, first, "Thorn of the Black Rose")
    assert keyword?(s, t.id, :deathtouch) and size(s, t.id) == {1, 3}
  end

  describe "Pestilence" do
    test "each activation 1 damage to each creature and player" do
      {s, first, second} = table()
      s = lands(s, first, "Swamp", 2)
      {p, s} = put(s, first, "Pestilence")

      {[a, b], s} =
        {[], s} |> then(fn _ -> put_all(s, first, ["Grizzly Bears", "Elite Vanguard"]) end)

      s = s |> activate(p, 0) |> resolve()
      assert {life(s, first), life(s, second)} == {19, 19}
      refute on_battlefield?(s, b)
      s = s |> activate(p, 0) |> resolve()
      refute on_battlefield?(s, a)
      # Each end step, the opponent's too.
      assert on_battlefield?(s, p)
      s = pass_until(s, at(2, :main1))
      refute on_battlefield?(s, p)
    end

    test "a creature there as the end step begins keeps it; one there as it resolves too" do
      {s, first, second} = table()
      s = lands(s, first, "Swamp", 1)
      {p, s} = put(s, first, "Pestilence")
      {v, s} = put(s, second, "Elite Vanguard")
      s = pass_until(s, at(1, :end))
      assert s.stack == []
      s = s |> activate(p, 0) |> resolve()
      refute on_battlefield?(s, v)
      s = pass_until(s, at(2, :upkeep))
      assert on_battlefield?(s, p)
      s = pass_until(s, at(2, :end))
      assert length(s.stack) == 1
      {_, s} = put(s, second, "Grizzly Bears")
      s = resolve(s)
      assert on_battlefield?(s, p)
    end
  end

  test "Cast Down: not a legendary creature, though it lost its name" do
    {s, first, second} = table()
    s = rich(s, first)
    {yeva, s} = put(s, second, "Yeva, Nature's Herald")
    {bears, s} = put(s, second, "Grizzly Bears")
    {aura, s} = give(s, first, "Witness Protection")
    s = s |> cast_choosing(aura, [permanent(yeva)]) |> resolve()
    {card, s} = give(s, first, "Cast Down")
    s = act!(s, {:cast, card})
    assert options(s) == [permanent(bears)]
    s = s |> act!(permanent(bears)) |> pay() |> resolve()
    refute on_battlefield?(s, bears)
  end

  describe "Tragic Slip" do
    test "-1/-1, or -13/-13 once any creature died this turn, as it resolves" do
      {s, first, second} = table()
      s = lands(s, first, "Swamp", 1)
      {big, s} = put(s, second, "Ulamog's Crusher")
      {token, s} = put(s, first, "Grizzly Bears")
      {slip, s} = give(s, first, "Tragic Slip")
      s = cast_choosing(s, slip, [permanent(big)])
      small = resolve(s)
      assert size(small, big) == {7, 7}
      s = s |> buried(token) |> finish()
      refute on_battlefield?(s, big)
      # Not a noncreature.
      {husk, s2} = put(small, first, "Flayer Husk")
      {slip, s2} = s2 |> buried(husk) |> lands(first, "Swamp", 1) |> give(first, "Tragic Slip")
      s2 = s2 |> cast_choosing(slip, [permanent(big)]) |> finish()
      assert size(s2, big) == {6, 6}
    end
  end

  describe "Vendetta" do
    test "life for the toughness as it was; regeneration doesn't save; indestructible still costs" do
      {s, first, second} = table()
      s = lands(s, first, "Swamp", 1) |> lands(second, "Forest", 1)
      {boa, s} = put(s, second, "River Boa", counters: %{p1p1: 2})
      {black, s} = put(s, second, "Thorn of the Black Rose")
      {card, s} = give(s, first, "Vendetta")
      s = act!(s, {:cast, card})
      refute permanent(black) in options(s)
      s = s |> act!(permanent(boa)) |> pay() |> act!(:pass) |> activate(boa, 0) |> both_pass()
      gone = s |> buried(boa) |> finish()
      assert life(gone, first) == 20
      s = finish(s)
      refute on_battlefield?(s, boa)
      assert life(s, first) == 17
    end
  end

  describe "Death Denied" do
    test "X creature cards of yours, no more than there are; one gone, the rest still" do
      {s, first, second} = table()
      s = lands(s, first, "Swamp", 6)

      s =
        Enum.reduce(
          ["Grizzly Bears", "River Boa", "Swamp"],
          s,
          &elem(in_graveyard(&2, first, &1), 1)
        )

      {_, s} = in_graveyard(s, second, "Savannah Lions")
      {card, s} = give(s, first, "Death Denied")
      s = act!(s, {:cast, card})
      refute {:x, 3} in options(s)
      s = act!(s, {:x, 2})
      s = Enum.reduce(1..2, s, fn _, s -> act!(s, hd(options(s))) end) |> pay()
      bears = grave_id(s, first, "Grizzly Bears")
      both = resolve(s)
      assert ["Grizzly Bears", "River Boa"] -- hand(both, first) == []
      {_, s} = State.move(s, first, :graveyard, bears, :exile)
      s = resolve(s)
      assert "River Boa" in hand(s, first)
      refute "Grizzly Bears" in hand(s, first)
    end
  end

  test "Arms of Hadar: the targeted player's creatures, as it resolves" do
    {s, first, second} = table()
    s = lands(s, first, "Swamp", 4)
    {own, s} = put(s, first, "Grizzly Bears")
    {theirs, s} = put(s, second, "Wall of Roots")
    {card, s} = give(s, first, "Arms of Hadar")
    s = act!(s, {:cast, card})
    assert player(first) in options(s)
    s = s |> act!(player(second)) |> pay() |> resolve()
    assert size(s, theirs) == {-2, 3}
    assert size(s, own) == {2, 2}
  end

  describe "Raven's Crime" do
    test "retrace: again and again for a land each, sorcery timing; back in the graveyard" do
      {s, first, second} = table()
      s = s |> lands(first, "Swamp", 3) |> empty_hand(first)
      {_, s} = give(s, first, "Lightning Bolt")
      {_, s} = in_graveyard(s, first, "Raven's Crime")

      crime = fn s ->
        Enum.find(
          options(s),
          &(is_tuple(&1) and grave_id(s, first, "Raven's Crime") in Tuple.to_list(&1))
        )
      end

      assert crime.(s) == nil
      {_, s} = give(s, first, "Swamp")
      {_, s} = give(s, first, "Forest")
      n = length(hand(s, second))

      s =
        Enum.reduce(1..2, s, fn _, s ->
          s = act!(s, crime.(s))
          s |> choose_through(second)
        end)

      assert length(hand(s, second)) == n - 2
      assert hand(s, first) == ["Lightning Bolt"]
      assert Enum.sort(graveyard(s, first)) == ["Forest", "Raven's Crime", "Swamp"]
      {_, s} = give(s, first, "Swamp")
      assert crime.(pass_until(s, at(1, :end))) == nil
    end

    defp choose_through(s, second) do
      cond do
        s.pending == nil and s.stack == [] -> s
        s.pending == nil -> s |> act!(:pass) |> choose_through(second)
        player(second) in options(s) -> s |> act!(player(second)) |> choose_through(second)
        true -> s |> act!(hd(options(s))) |> choose_through(second)
      end
    end
  end
end
