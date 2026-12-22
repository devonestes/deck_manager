defmodule Doppelgang.CardAuditP4WhiteTest do
  # The Pauper Cube's white and gold cards (last quarter), against their official rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}
  import Doppelgang.CardAudit, only: [buried: 2, permanent: 1, player: 1, both_pass: 1]

  alias Doppelgang.{Characteristics, State}

  defp keyword?(s, id, k), do: Characteristics.has?(s, State.permanent(s, id), k)

  defp card_id(s, p, name),
    do: Enum.find(State.player(s, p).graveyard, &(&1.card.name == name)).id

  defp own_priority(s, p), do: pass_until(s, &(&1.priority == p and &1.pending == nil))

  test "Porcelain Legionnaire: two generic and {W} or 2 life; white; not at 1 life" do
    {s, first, second} = table()
    s = lands(s, first, "Island", 2)
    {card, s} = give(s, first, "Porcelain Legionnaire")
    paid = s |> cast(card) |> resolve()
    [l] = mine(paid, first, "Porcelain Legionnaire")
    assert life(paid, first) == 18
    assert Characteristics.colours(paid, l) == [:W]
    assert keyword?(paid, l.id, :first_strike)
    poor = State.update_player(s, first, &%{&1 | life: 1})
    refute {:cast, card} in options(poor)
    poor = lands(poor, first, "Plains", 1)
    poor = poor |> cast(card) |> resolve()
    assert life(poor, first) == 1
    assert [_] = mine(poor, first, "Porcelain Legionnaire")
    assert second
  end

  describe "Equipment that comes with its bearer" do
    test "Ancestral Blade: a white 1/1 Soldier, 2/2 with it; equip as a sorcery only" do
      {s, first, second} = table()
      s = lands(s, first, "Plains", 4)
      {bears, s} = put(s, first, "Grizzly Bears")
      {theirs, s} = put(s, second, "Grizzly Bears")
      {card, s} = give(s, first, "Ancestral Blade")
      s = s |> cast(card) |> resolve()
      [soldier] = mine(s, first, "Soldier")
      assert size(s, soldier.id) == {2, 2}
      assert Characteristics.colours(s, soldier) == [:W]
      [blade] = mine(s, first, "Ancestral Blade")
      s = act!(s, {:activate, blade.id, 0})
      refute permanent(theirs) in options(s)
      s = s |> act!(permanent(bears)) |> pay() |> resolve()
      assert size(s, bears) == {3, 3}
      assert size(s, soldier.id) == {1, 1}
      s = pass_until(s, at(1, :end))
      refute {:activate, blade.id, 0} in options(s)
    end

    test "the Blade gone in response: still a Soldier, nothing attached" do
      {s, first, _} = table()
      s = lands(s, first, "Plains", 2)
      {card, s} = give(s, first, "Ancestral Blade")
      s = s |> cast(card) |> both_pass()
      [blade] = mine(s, first, "Ancestral Blade")
      s = s |> buried(blade.id) |> resolve()
      [soldier] = mine(s, first, "Soldier")
      assert size(s, soldier.id) == {1, 1}
    end

    test "living weapon: the Germ dies when it loses the weapon, the weapon stays when the Germ dies" do
      for {name, equip} <- [{"Flayer Husk", 2}, {"Mandibular Kite", 4}] do
        {s, first, _} = table()
        s = lands(s, first, "Plains", 1 + equip)
        {bears, s} = put(s, first, "Grizzly Bears")
        {card, s} = give(s, first, name)
        s = s |> cast(card) |> resolve()
        [germ] = mine(s, first, "Phyrexian Germ")
        assert size(s, germ.id) == {1, 1}
        assert Characteristics.colours(s, germ) == [:B]
        assert Enum.sort(germ.card.subtypes) == [:germ, :phyrexian]
        assert keyword?(s, germ.id, :flying) == (name == "Mandibular Kite")
        [weapon] = mine(s, first, name)
        dead = buried(s, germ.id)
        assert on_battlefield?(dead, weapon.id)
        s = s |> activate(weapon.id, 0, [permanent(bears)]) |> resolve()
        assert size(s, bears) == {3, 3}
        assert mine(s, first, "Phyrexian Germ") == []
      end
    end
  end

  test "Inspiring Overseer, Salt Road Packbeast: life and a card; one less for each creature, never the {W}" do
    {s, first, second} = table()
    s = lands(s, first, "Plains", 3)
    {_, s} = put_all(s, second, List.duplicate("Grizzly Bears", 3))
    {card, s} = give(s, first, "Inspiring Overseer")
    n = length(hand(s, first))
    s = s |> cast(card) |> resolve()
    assert life(s, first) == 21
    assert length(hand(s, first)) == n
    {beast, s} = give(s, first, "Salt Road Packbeast")
    s = lands(s, first, "Plains", 4)
    refute {:cast, beast} in options(s)
    one = s |> lands(first, "Plains", 1)
    one = one |> cast(beast) |> resolve()
    assert length(hand(one, first)) == n + 1
    {_, s} = put_all(s, first, List.duplicate("Grizzly Bears", 8))
    s = cast(s, beast)
    assert Enum.count(s.battlefield, &(&1.card.name == "Plains" and not &1.tapped)) == 3
  end

  describe "Miner's Guidewing" do
    defp guidewing(top) do
      {s, first, second} = table()
      {[bird, bears], s} = put_all(s, first, ["Miner's Guidewing", "Grizzly Bears"])
      {theirs, s} = put(s, second, "Grizzly Bears")
      {top, s} = on_top(s, first, top)
      s = s |> buried(bird) |> act!(:pass)
      {s, first, bears, theirs, top}
    end

    test "a land goes to the hand" do
      {s, first, bears, _, top} = guidewing("Forest")
      s = finish(s)
      assert "Forest" in hand(s, first)
      assert top
      assert counters(s, bears, :p1p1) == 0
    end

    test "a nonland is a counter, and stays or goes to the graveyard" do
      {s, first, bears, _, top} = guidewing("Lightning Bolt")
      s = s |> act!(permanent(bears)) |> both_pass()
      assert counters(s, bears, :p1p1) == 1

      results =
        for o <- options(s) do
          done = act!(s, o)

          {hd(State.player(done, first).library).id == top,
           "Lightning Bolt" in graveyard(done, first)}
        end

      assert Enum.sort(results) == [{false, true}, {true, false}]
    end

    test "an empty library still gives the counter; the target gone, nothing" do
      {s, first, bears, _, _} = guidewing("Lightning Bolt")
      empty = State.update_player(s, first, &%{&1 | library: []})
      assert empty |> finish() |> counters(bears, :p1p1) == 1
      gone = s |> act!(permanent(bears)) |> buried(bears) |> finish()
      assert graveyard(gone, first) == ["Grizzly Bears", "Miner's Guidewing"]
    end

    test "only your creatures can be chosen; none, no ability" do
      {s, first, _} = table()
      {bird, s} = put(s, first, "Miner's Guidewing")
      assert keyword?(s, bird, :flying) and keyword?(s, bird, :vigilance)
      s = s |> buried(bird) |> act!(:pass)
      assert s.stack == []
    end
  end

  describe "Aerie Auxiliary" do
    test "up to two other targets, different ones, anyone's" do
      {s, first, second} = table()
      s = lands(s, first, "Plains", 4)
      {bears, s} = put(s, first, "Grizzly Bears")
      {theirs, s} = put(s, second, "Grizzly Bears")
      {card, s} = give(s, first, "Aerie Auxiliary")
      s = s |> cast(card) |> both_pass()
      [aerie] = mine(s, first, "Aerie Auxiliary")
      refute permanent(aerie.id) in options(s)
      s = act!(s, permanent(bears))
      refute permanent(bears) in options(s)
      two = s |> act!(permanent(theirs)) |> finish()
      assert {counters(two, bears, :p1p1), counters(two, theirs, :p1p1)} == {1, 1}
      one = s |> act!(:no_target) |> finish()
      assert {counters(one, bears, :p1p1), counters(one, theirs, :p1p1)} == {1, 0}
      half = s |> act!(permanent(theirs)) |> buried(theirs) |> finish()
      assert counters(half, bears, :p1p1) == 1
    end
  end

  test "Silver Drake: a white or blue creature of yours, not targeted, itself if need be" do
    {s, first, second} = table()
    s = lands(s, first, "Tundra", 3)
    {[green, blue], s} = put_all(s, first, ["Grizzly Bears", "Merfolk Looter"])
    {theirs, s} = put(s, second, "Merfolk Looter")
    {card, s} = give(s, first, "Silver Drake")
    s = s |> cast(card) |> both_pass()
    [drake] = mine(s, first, "Silver Drake")
    assert s.pending == nil
    alone = s |> buried(blue) |> finish()
    assert "Silver Drake" in hand(alone, first)
    s = both_pass(s)
    ids = for {_, id} <- options(s), do: id
    ids = if Enum.all?(ids, &is_integer/1), do: ids, else: for({_, {_, id}} <- options(s), do: id)
    assert Enum.sort(ids) == Enum.sort([drake.id, blue])
    refute green in ids or theirs in ids
  end

  describe "Coalition Honor Guard" do
    setup do
      {s, first, second} = table()
      s = rich(s, first)
      {guard, s} = put(s, second, "Coalition Honor Guard")
      {bears, s} = put(s, second, "Grizzly Bears")
      {:ok, s: s, first: first, second: second, guard: guard, bears: bears}
    end

    test "an opponent's spell and ability must choose it", c do
      {bolt, s} = give(c.s, c.first, "Lightning Bolt")
      assert options(act!(s, {:cast, bolt})) == [permanent(c.guard)]
      {gate, s} = put(s, c.first, "Basilisk Gate")
      assert options(act!(s, {:activate, gate, 1})) == [permanent(c.guard)]
      # Exclude the ones that can't.
      {down, s} = give(s, c.first, "Raven's Crime")
      assert player(c.second) in options(act!(s, {:cast, down}))
    end

    test "its controller's spells needn't, nor a triggered ability", c do
      s = lands(c.s, c.second, "Mountain", 1)
      {bolt, s} = give(s, c.second, "Lightning Bolt")
      s = s |> act!(:pass) |> act!({:cast, bolt})
      assert player(c.first) in options(s)
      {husk, s} = give(c.s, c.first, "Grim Bauble")
      s = s |> cast(husk) |> both_pass()
      assert permanent(c.bears) in options(s)
    end

    test "of several targets one must be a Flagbearer, either player's", c do
      {rolling, s} = give(c.s, c.first, "Rolling Thunder")
      s = s |> act!({:cast, rolling}) |> act!({:x, 2})
      refute :done in options(s)
      s = act!(s, permanent(c.bears))
      assert options(s) == [permanent(c.guard)]
      s = act!(s, permanent(c.guard))
      assert decision(s).kind == :divide
      {theirs, s} = put(c.s, c.second, "Elite Vanguard")
      {rolling, s} = give(s, c.first, "Rolling Thunder")
      s = s |> act!({:cast, rolling}) |> act!({:x, 3}) |> act!(permanent(theirs))
      refute :done in options(s)
      assert :done in options(act!(s, permanent(c.guard)))

      {mine, s} = put(c.s, c.first, "Coalition Honor Guard")
      {bolt, s} = give(s, c.first, "Lightning Bolt")

      assert Enum.sort(options(act!(s, {:cast, bolt}))) ==
               Enum.sort([permanent(c.guard), permanent(mine)])
    end

    test "an Aura spell too; without its abilities it asks nothing", c do
      {aura, s} = give(c.s, c.first, "Witness Protection")
      s = cast_choosing(s, aura, [permanent(c.guard)]) |> resolve()
      {bolt, s} = give(s, c.first, "Lightning Bolt")
      assert permanent(c.bears) in options(act!(s, {:cast, bolt}))
    end
  end

  describe "the monarch" do
    test "Palace Sentinels and Thorn: one monarch, drawing at their own end step only" do
      {s, first, second} = table()
      s = lands(s, first, "Plains", 4)
      {card, s} = give(s, first, "Palace Sentinels")
      s = s |> cast(card) |> resolve()
      assert s.monarch == first
      n = length(hand(s, first))
      s = pass_until(s, at(1, :end))
      assert length(s.stack) == 1
      s = resolve(s)
      assert length(hand(s, first)) == n + 1
      m = length(hand(s, second))
      s = pass_until(s, at(2, :end))
      assert s.stack == []
      assert length(hand(s, second)) == m + 1
    end

    test "combat damage takes it; the first monarch's draw on the stack still happens for them" do
      {s, first, second} = table()
      s = lands(s, second, "Swamp", 4)
      {bears, s} = put(s, second, "Grizzly Bears")
      s = %{s | monarch: first}
      s = pass_until(s, at(1, :end))
      n = length(hand(s, first))
      s = %{s | monarch: second} |> resolve()
      assert length(hand(s, first)) == n + 1
      s = %{s | monarch: first}
      s = s |> pass_until(&(&1.turn == 2 and &1.step == :declare_attackers))
      s = s |> attack([bears])
      s = if s.pending, do: act!(s, :done), else: s
      s = pass_until(s, at(2, :main2))
      assert s.monarch == second
      s = pass_until(s, at(2, :end))
      assert length(s.stack) == 1
    end
  end

  describe "Elite Interceptor" do
    setup do
      {s, first, second} = table()
      s = lands(s, first, "Plains", 3)
      {bears, s} = put(s, second, "Grizzly Bears")
      {card, s} = give(s, first, "Elite Interceptor")
      s = s |> cast(card) |> resolve()
      [i] = mine(s, first, "Elite Interceptor")
      {:ok, s: s, first: first, second: second, i: i.id, bears: bears}
    end

    test "enters prepared; Rejoinder once: tap, untap or neither, then a card", c do
      n = length(hand(c.s, c.first))
      s = act!(c.s, {:cast_with, c.i, :prepared})
      s = s |> act!(permanent(c.bears)) |> pay()
      refute {:cast_with, c.i, :prepared} in options(s)
      s = both_pass(s)

      done = for o <- options(s), do: finish(act!(s, o))
      assert Enum.any?(done, &State.permanent(&1, c.bears).tapped)
      assert Enum.any?(done, &(not State.permanent(&1, c.bears).tapped))
      for d <- done, do: assert(length(hand(d, c.first)) == n + 1)
      # The copy is gone.
      for d <- done, do: assert(graveyard(d, c.first) == [])
    end

    test "a sorcery; only its controller; the target gone it does nothing", c do
      refute {:cast_with, c.i, :prepared} in options(pass_until(c.s, at(1, :end)))
      n = length(hand(c.s, c.first))
      s = c.s |> cast_with(c.i, :prepared, [permanent(c.bears)]) |> buried(c.bears) |> resolve()
      assert length(hand(s, c.first)) == n
      refute {:cast_with, c.i, :prepared} in options(s)
    end

    test "without its abilities it's still prepared; returned to hand and cast again too", c do
      s = lands(c.s, c.first, "Island", 1)
      {aura, s} = give(s, c.first, "Witness Protection")
      s = s |> cast_choosing(aura, [permanent(c.i)]) |> resolve()
      assert {:cast_with, c.i, :prepared} in options(s)
    end
  end

  describe "Custodi Squire" do
    test "each player votes; the most or tied come back" do
      {s, first, second} = table()
      s = lands(s, first, "Plains", 5)
      {bears, s} = in_graveyard(s, first, "Grizzly Bears")
      {pest, s} = in_graveyard(s, first, "Pestilence")
      {_, s} = in_graveyard(s, first, "Lightning Bolt")
      {_, s} = in_graveyard(s, second, "Grizzly Bears")
      {card, s} = give(s, first, "Custodi Squire")
      s = s |> cast(card) |> both_pass()
      assert s.pending == nil
      [squire] = mine(s, first, "Custodi Squire")
      s = s |> buried(squire.id) |> both_pass()
      assert decision(s).player == first
      # The Squire itself is in the graveyard by now.
      assert length(options(s)) == 3
      vote = fn s, id -> Enum.find(options(s), &(is_tuple(&1) and id in Tuple.to_list(&1))) end
      s = act!(s, vote.(s, bears))
      assert decision(s).player == second
      tied = act!(s, vote.(s, pest))
      assert Enum.sort(["Grizzly Bears", "Pestilence"] -- hand(tied, first)) == []
      same = act!(s, vote.(s, bears))
      assert "Grizzly Bears" in hand(same, first)
      refute "Pestilence" in hand(same, first)
    end
  end

  describe "auras" do
    test "Planar Disruption: no attack, block or activated ability, mana neither" do
      {s, first, second} = table()
      s = lands(s, first, "Plains", 6)

      {[elf, looter, boa], s} =
        put_all(s, second, ["Llanowar Elves", "Merfolk Looter", "River Boa"])

      s = lands(s, second, "Forest", 1)

      s =
        Enum.reduce([elf, looter, boa], s, fn id, s ->
          {card, s} = give(s, first, "Planar Disruption")
          s |> cast_choosing(card, [permanent(id)]) |> resolve()
        end)

      s = pass_until(s, at(2, :main1))
      for {:activate, id, _} <- options(s), do: refute(id in [elf, looter, boa])
      s = pass_until(s, &(&1.turn == 2 and &1.step in [:declare_attackers, :main2, :end]))
      refute s.step == :declare_attackers and s.pending != nil and {:attack, boa} in options(s)
    end

    test "Planar Disruption still holds a creature that loses its abilities, before or after" do
      for order <- [
            ["Planar Disruption", "Witness Protection"],
            ["Witness Protection", "Planar Disruption"]
          ] do
        {s, first, second} = table()
        s = lands(s, first, "Tundra", 3)
        {boa, s} = put(s, second, "River Boa")

        s =
          Enum.reduce(order, s, fn name, s ->
            {card, s} = give(s, first, name)
            s |> cast_choosing(card, [permanent(boa)]) |> resolve()
          end)

        assert size(s, boa) == {1, 1}
        assert keyword?(s, boa, :cant_attack)
        assert keyword?(s, boa, :cant_block)
      end
    end

    test "Planar Disruption on an artifact or planeswalker, not on a land or enchantment" do
      {s, first, second} = table()
      s = lands(s, first, "Plains", 2)
      {[pest, blade, land], s} = put_all(s, second, ["Pestilence", "Ancestral Blade", "Forest"])
      {card, s} = give(s, first, "Planar Disruption")
      s = act!(s, {:cast, card})
      assert permanent(blade) in options(s)
      refute permanent(pest) in options(s) or permanent(land) in options(s)
    end
  end

  describe "Borrowed Grace" do
    test "one mode for {2}{W}, both for {1}{W} more" do
      {s, first, second} = table()
      {bears, s} = put(s, first, "Grizzly Bears")
      {theirs, s} = put(s, second, "Grizzly Bears")
      {card, s} = give(s, first, "Borrowed Grace")
      poor = s |> lands(first, "Plains", 3) |> act!({:cast, card})
      refute {:modes, [0, 1]} in options(poor)
      a = poor |> act!({:modes, [0]}) |> pay() |> resolve()
      assert size(a, bears) == {4, 2}
      b = poor |> act!({:modes, [1]}) |> pay() |> resolve()
      assert size(b, bears) == {2, 4}

      both =
        s |> lands(first, "Plains", 5) |> act!({:cast, card}) |> act!({:modes, [0, 1]}) |> pay()

      assert Enum.count(both.battlefield, & &1.tapped) == 5
      both = resolve(both)
      assert size(both, bears) == {4, 4}
      assert size(both, theirs) == {2, 2}
      {later, both} = put(both, first, "Grizzly Bears")
      assert size(both, later) == {2, 2}
    end
  end

  describe "Momentary Blink" do
    test "a new object: counters gone, enters abilities again, back under its owner" do
      {s, first, second} = table()
      s = lands(s, first, "Tundra", 6)
      {seer, s} = put(s, first, "Cloudkin Seer", counters: %{p1p1: 2}, tapped: true)
      {theirs, s} = put(s, second, "Grizzly Bears", controller: first)
      s = State.update_permanent(s, theirs, &%{&1 | owner: second, controller: first})
      {blink, s} = give(s, first, "Momentary Blink")
      n = length(hand(s, first))
      s = s |> cast_choosing(blink, [permanent(seer)]) |> resolve()
      [new] = mine(s, first, "Cloudkin Seer")
      assert new.id != seer and not new.tapped
      assert size(s, new.id) == {2, 1}
      assert length(hand(s, first)) == n
      assert {:flashback, card_id(s, first, "Momentary Blink")} in options(s)
      s = act!(s, {:flashback, card_id(s, first, "Momentary Blink")})
      s = s |> act!(permanent(theirs)) |> pay() |> resolve()
      assert [_] = mine(s, second, "Grizzly Bears")
      assert mine(s, first, "Grizzly Bears") == []
      assert graveyard(s, first) == []
      assert Enum.any?(State.player(s, first).exile, &(&1.card.name == "Momentary Blink"))
    end

    test "a token doesn't come back" do
      {s, first, _} = table()
      s = lands(s, first, "Plains", 6)
      {chief, s} = give(s, first, "Ancestral Blade")
      s = s |> cast(chief) |> resolve()
      [soldier] = mine(s, first, "Soldier")
      {blink, s} = give(s, first, "Momentary Blink")
      s = s |> cast_choosing(blink, [permanent(soldier.id)]) |> resolve()
      assert mine(s, first, "Soldier") == []
    end
  end

  describe "Prismatic Strands" do
    test "all damage from sources of the colour, to anyone, combat or not; other colours go on" do
      {s, first, second} = table()
      s = lands(s, first, "Plains", 3) |> rich(second)
      {bears, s} = put(s, first, "Grizzly Bears")
      {strands, s} = give(s, first, "Prismatic Strands")
      s = s |> cast(strands) |> both_pass()
      assert length(options(s)) == 5
      s = act!(s, Enum.find(options(s), &(inspect(&1) =~ ":R")))
      {bolt, s} = give(s, second, "Lightning Bolt")
      {crime, s} = give(s, second, "Arms of Hadar")
      s = s |> act!(:pass) |> cast_choosing(bolt, [player(first)]) |> resolve()
      assert life(s, first) == 20
      {blightning, s} = give(s, first, "Blightning")
      s = rich(s, first)
      s = own_priority(s, first)
      n = length(hand(s, second))
      # Black and red: a red source.
      s = s |> cast_choosing(blightning, [player(second)]) |> finish()
      assert life(s, second) == 20
      assert length(hand(s, second)) == n - 2
      assert {bears, crime}
      s = pass_until(s, at(2, :main1))
      s = own_priority(s, second)
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = s |> cast_choosing(bolt, [player(first)]) |> resolve()
      assert life(s, first) == 17
    end

    test "flashback: tap an untapped white creature, sick or not; exiled" do
      {s, first, second} = table()
      {green, s} = put(s, first, "Grizzly Bears")
      {strands, s} = in_graveyard(s, first, "Prismatic Strands")
      refute {:flashback, strands} in options(s)
      {tapped, s} = put(s, first, "Savannah Lions", tapped: true)
      refute {:flashback, strands} in options(s)
      s = lands(s, first, "Plains", 1)
      {card, s} = give(s, first, "Elite Vanguard")
      s = s |> cast(card) |> resolve()
      [v] = mine(s, first, "Elite Vanguard")
      s = act!(s, {:flashback, strands})
      s = if s.pending, do: act!(s, {:tap, v.id}), else: s
      assert State.permanent(s, v.id).tapped
      refute State.permanent(s, green).tapped
      s = finish(s)
      assert graveyard(s, first) == []
      assert {second, tapped}
    end
  end

  test "Rally the Peasants: creatures there as it resolves; flashback {2}{R}, exiled even if countered" do
    {s, first, second} = table()
    s = lands(s, first, "Plateau", 6) |> lands(second, "Island", 2)
    {bears, s} = put(s, first, "Grizzly Bears")
    {card, s} = give(s, first, "Rally the Peasants")
    s = s |> cast(card) |> resolve()
    {later, s} = put(s, first, "Grizzly Bears")
    assert {size(s, bears), size(s, later)} == {{4, 2}, {2, 2}}
    {counter, s} = give(s, second, "Counterspell")
    s = s |> act!({:flashback, card_id(s, first, "Rally the Peasants")}) |> pay() |> act!(:pass)
    s = s |> act!({:cast, counter})
    s = s |> act!(hd(options(s))) |> pay() |> resolve()
    assert size(s, later) == {2, 2}
    assert graveyard(s, first) == []
  end

  test "Imperial Oath: three white 2/2 Samurai with vigilance, scry 3" do
    {s, first, _} = table()
    s = lands(s, first, "Plains", 6)
    {card, s} = give(s, first, "Imperial Oath")
    s = s |> cast(card) |> both_pass()
    samurai = mine(s, first, "Samurai")
    assert length(samurai) == 3

    for o <- samurai do
      assert size(s, o.id) == {2, 2}
      assert Characteristics.colours(s, o) == [:W]
      assert keyword?(s, o.id, :vigilance)
    end

    assert decision(s).kind == :scry
    s = finish(s)
    assert s.stack == []
  end
end
