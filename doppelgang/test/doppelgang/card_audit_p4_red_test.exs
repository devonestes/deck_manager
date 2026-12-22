defmodule Doppelgang.CardAuditP4RedTest do
  # The Pauper Cube's red cards and red gold ones (last quarter), against their official rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}
  import Doppelgang.CardAudit, only: [buried: 2, permanent: 1, player: 1, both_pass: 1]

  alias Doppelgang.{Characteristics, State}

  defp keyword?(s, id, k), do: Characteristics.has?(s, State.permanent(s, id), k)
  defp own_priority(s, p), do: pass_until(s, &(&1.priority == p and &1.pending == nil))
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)

  describe "Molten Gatekeeper" do
    test "1 damage for another creature of yours, tokens too, not for itself or theirs" do
      {s, first, second} = table()
      s = rich(s, first)
      {card, s} = give(s, first, "Molten Gatekeeper")
      s = s |> cast(card) |> resolve()
      assert life(s, second) == 20
      {card, s} = give(s, first, "Beetleback Chief")
      s = s |> cast(card) |> finish()
      assert life(s, second) == 17
      assert length(mine(s, first, "Goblin")) == 2
      [g | _] = mine(s, first, "Goblin")
      assert size(s, g.id) == {1, 1} and Characteristics.colours(s, g) == [:R]
    end

    test "unearth: haste, exiled at the next end step or wherever it would go; sorcery timing" do
      {s, first, second} = table()
      s = lands(s, first, "Mountain", 1)
      {card, s} = in_graveyard(s, first, "Molten Gatekeeper")
      refute {:activate_in_graveyard, card, 0} in options(pass_until(s, at(1, :end)))
      s = s |> act!({:activate_in_graveyard, card, 0}) |> pay()
      gone = put_in(s.players[first].graveyard, [])
      assert gone |> resolve() |> mine(first, "Molten Gatekeeper") == []
      s = resolve(s)
      [g] = mine(s, first, "Molten Gatekeeper")
      assert keyword?(s, g.id, :haste)
      died = buried(s, g.id)
      assert graveyard(died, first) == [] and exiled(died, first) == ["Molten Gatekeeper"]
      s = pass_until(s, at(2, :upkeep))
      assert exiled(s, first) == ["Molten Gatekeeper"]
      assert second
    end
  end

  describe "Mayhem Patrol" do
    test "blitz: haste, a card when it dies, sacrificed at the end step; cast for its cost, none" do
      {s, first, second} = table()
      s = lands(s, first, "Mountain", 4)
      {bears, s} = put(s, first, "Grizzly Bears")
      {card, s} = give(s, first, "Mayhem Patrol")
      plain = s |> cast(card) |> resolve()
      [p] = mine(plain, first, "Mayhem Patrol")
      refute keyword?(plain, p.id, :haste)
      assert plain |> pass_until(at(2, :upkeep)) |> on_battlefield?(p.id)

      s =
        act!(s, Enum.find(options(s), &match?({:cast_with, ^card, _}, &1))) |> pay() |> resolve()

      [p] = mine(s, first, "Mayhem Patrol")
      assert keyword?(s, p.id, :haste) and keyword?(s, p.id, :menace)
      n = length(hand(s, first))
      dead = s |> buried(p.id) |> act!(:pass) |> resolve()
      assert length(hand(dead, first)) == n + 1
      s = pass_until(s, &(&1.step == :declare_attackers and &1.pending != nil))
      s = s |> act!({:attack, p.id}) |> act!(:done)
      assert permanent(bears) in options(s)
      s = s |> act!(permanent(p.id)) |> pass_until(at(1, :main2))
      assert life(s, second) == 18
      s = s |> pass_until(at(1, :end)) |> resolve()
      refute on_battlefield?(s, p.id)
      assert length(hand(s, first)) == n + 1
    end
  end

  describe "Frenzied Goblin" do
    test "{R} as it resolves, for one creature that can't block" do
      {s, first, second} = table()
      s = lands(s, first, "Mountain", 1)
      {goblin, s} = put(s, first, "Frenzied Goblin")
      {[a, b], s} = put_all(s, second, ["Grizzly Bears", "River Boa"])
      s = s |> to_attacks() |> act!({:attack, goblin}) |> act!(:done)
      s = s |> act!(permanent(a)) |> both_pass()
      assert decision(s).kind == :may
      no = s |> act!(:no)
      refute keyword?(no, a, :cant_block)
      s = s |> act!(:yes) |> pay()
      s = pass_until(s, &(&1.pending != nil))
      assert {:block, b, goblin} in options(s)
      refute {:block, a, goblin} in options(s)
    end

    test "no {R}, no question" do
      {s, first, second} = table()
      {goblin, s} = put(s, first, "Frenzied Goblin")
      {a, s} = put(s, second, "Grizzly Bears")
      s = s |> to_attacks() |> act!({:attack, goblin}) |> act!(:done)
      s = if s.pending, do: act!(s, permanent(a)), else: s
      s = both_pass(s)
      assert s.pending == nil or decision(s).kind == :block
      refute keyword?(s, a, :cant_block)
    end
  end

  describe "Goblin-town Flunkies" do
    test "a new black Goblin Army with the counter, or your Army grows and is a Goblin" do
      {s, first, _} = table()
      s = lands(s, first, "Mountain", 4)
      {card, s} = give(s, first, "Goblin-town Flunkies")
      s = s |> cast(card) |> resolve()
      [army] = mine(s, first, "Goblin Army")
      assert size(s, army.id) == {1, 1}
      assert Characteristics.colours(s, army) == [:B]
      assert Enum.sort(Characteristics.subtypes(s, army)) == [:army, :goblin]
      {card, s} = give(s, first, "Goblin-town Flunkies")
      s = s |> cast(card) |> resolve()
      assert [_] = mine(s, first, "Goblin Army")
      assert size(s, army.id) == {2, 2}
    end
  end

  test "Burning-Tree Emissary: {R}{G} from the stack, to spend this phase, castable with either colour" do
    {s, first, _} = table()
    s = lands(s, first, "Forest", 2)
    {card, s} = give(s, first, "Burning-Tree Emissary")
    {boa, s} = give(s, first, "River Boa")
    {bolt, s} = give(s, first, "Lightning Bolt")
    s = s |> cast(card) |> both_pass()
    assert length(s.stack) == 1
    refute {:cast, boa} in options(s)
    s = resolve(s)
    assert {:cast, boa} in options(s) and {:cast, bolt} in options(s)
    later = pass_until(s, at(1, :end))
    refute {:cast, bolt} in options(later)
    assert [_] = s |> cast(boa) |> resolve() |> mine(first, "River Boa")
  end

  describe "Bloodwater Entity" do
    test "may put an instant or sorcery on top; creatures with a spell side aren't one" do
      {s, first, second} = table()
      s = rich(s, first)
      {bolt, s} = in_graveyard(s, first, "Lightning Bolt")
      {omen, s} = in_graveyard(s, first, "Sagu Wildling")
      {theirs, s} = in_graveyard(s, second, "Lightning Bolt")
      {card, s} = give(s, first, "Bloodwater Entity")
      s = s |> cast(card) |> both_pass()
      ids = for o <- options(s), do: inspect(o)
      assert Enum.any?(ids, &(&1 =~ "#{bolt}"))
      refute Enum.any?(ids, &(&1 =~ "#{omen}" or &1 =~ "#{theirs}"))
      s = s |> act!(hd(options(s))) |> both_pass()
      no = act!(s, :no)
      assert "Lightning Bolt" in graveyard(no, first)
      s = act!(s, :yes)
      assert hd(State.player(s, first).library).card.name == "Lightning Bolt"
      [e] = mine(s, first, "Bloodwater Entity")
      {husk, s} = give(s, first, "Flayer Husk")
      s = s |> cast(husk) |> both_pass()
      assert size(s, e.id) == {3, 3}
    end
  end

  describe "Gnawing Crescendo" do
    test "those there get +2/+0; any nontoken creature of yours dying this turn is a Rat" do
      {s, first, second} = table()
      s = lands(s, first, "Mountain", 3)
      {[a, b], s} = put_all(s, first, ["Grizzly Bears", "Beetleback Chief"])
      {theirs, s} = put(s, second, "Grizzly Bears")
      {card, s} = give(s, first, "Gnawing Crescendo")
      s = s |> cast(card) |> resolve()
      assert size(s, a) == {4, 2} and size(s, theirs) == {2, 2}
      {later, s} = put(s, first, "Grizzly Bears")
      {token, s} = put(s, first, "Grizzly Bears", token: true)
      assert size(s, later) == {2, 2}

      s = Enum.reduce([a, later, token, theirs], s, &buried(&2, &1)) |> act!(:pass)
      s = finish(s)
      rats = mine(s, first, "Rat")
      assert length(rats) == 2

      for r <- rats,
          do: assert(keyword?(s, r.id, :cant_block) and Characteristics.colours(s, r) == [:B])

      s = pass_until(s, at(2, :main1))
      s = s |> buried(b) |> act!(:pass) |> finish()
      assert length(mine(s, first, "Rat")) == 2
    end
  end

  describe "Incinerate" do
    setup do
      {s, first, second} = table()

      s =
        lands(s, first, "Mountain", 4) |> lands(second, "Forest", 3) |> lands(second, "Plains", 3)

      {boa, s} = put(s, second, "River Boa")
      {:ok, s: s, first: first, second: second, boa: boa}
    end

    test "the creature dealt damage can't be regenerated", c do
      {card, s} = give(c.s, c.first, "Incinerate")
      s = s |> cast_choosing(card, [permanent(c.boa)]) |> act!(:pass)
      s = s |> activate(c.boa, 0) |> finish()
      refute on_battlefield?(s, c.boa)
      # Any other damage it does.
      {bolt, s} = c.s |> lands(c.first, "Mountain", 1) |> give(c.first, "Lightning Bolt")
      s = s |> cast_choosing(bolt, [permanent(c.boa)]) |> act!(:pass)
      s = s |> activate(c.boa, 0) |> finish()
      assert on_battlefield?(s, c.boa) and State.permanent(s, c.boa).tapped
    end

    test "all of its damage prevented, it can be regenerated", c do
      {card, s} = give(c.s, c.first, "Incinerate")
      {strands, s} = give(s, c.second, "Prismatic Strands")
      s = s |> cast_choosing(card, [permanent(c.boa)]) |> act!(:pass) |> cast(strands)
      s = s |> act!(:pass) |> act!(:pass)
      s = act!(s, Enum.find(options(s), &(inspect(&1) =~ ":R")))
      s = finish(s)
      refute keyword?(s, c.boa, :cant_be_regenerated)
    end

    test "a player too", c do
      {card, s} = give(c.s, c.first, "Incinerate")
      s = s |> cast_choosing(card, [player(c.second)]) |> resolve()
      assert life(s, c.second) == 17
    end
  end

  describe "Sulfurous Blast" do
    test "3 cast in your main phase, 2 otherwise, whenever it resolves" do
      {s, first, second} = table()
      s = lands(s, first, "Mountain", 4)
      {big, s} = put(s, second, "Wall of Roots")
      {card, s} = give(s, first, "Sulfurous Blast")
      main = s |> cast(card) |> resolve()
      assert {life(main, first), life(main, second)} == {17, 17}
      assert State.permanent(main, big).damage == 3
      s = pass_until(s, at(1, :end))
      s = s |> cast(card) |> resolve()
      assert {life(s, first), life(s, second)} == {18, 18}
    end

    test "2 in the opponent's main phase" do
      {s, first, second} = table()
      s = lands(s, first, "Mountain", 4)
      s = pass_until(s, at(2, :main1)) |> own_priority(first)
      {card, s} = give(s, first, "Sulfurous Blast")
      s = s |> cast(card) |> resolve()
      assert {life(s, first), life(s, second)} == {18, 18}
    end
  end

  describe "Blightning" do
    test "a player, or a planeswalker and its controller's cards, prevented or not" do
      {s, first, second} = table()
      s = rich(s, first)
      {jace, s} = put(s, second, "Chandra, Torch of Defiance", counters: %{loyalty: 4})
      {card, s} = give(s, first, "Blightning")
      n = length(hand(s, second))
      s = act!(s, {:cast, card})
      walker = s |> act!(permanent(jace)) |> pay() |> both_pass()
      assert decision(walker).player == second
      walker = finish(walker)
      assert State.permanent(walker, jace).counters.loyalty == 1
      assert length(hand(walker, second)) == n - 2
      assert life(walker, second) == 20
      s = s |> act!(player(second)) |> pay() |> finish()
      assert life(s, second) == 17 and length(hand(s, second)) == n - 2
    end

    test "a planeswalker it destroys still costs its controller two cards" do
      {s, first, second} = table()
      s = rich(s, first)
      {w, s} = put(s, second, "Chandra, Torch of Defiance", counters: %{loyalty: 2})
      {card, s} = give(s, first, "Blightning")
      n = length(hand(s, second))
      s = s |> cast_choosing(card, [permanent(w)]) |> finish()
      refute on_battlefield?(s, w)
      assert length(hand(s, second)) == n - 2
    end
  end

  describe "Rolling Thunder" do
    test "divided as cast; an illegal target's share is lost; X 0 no targets" do
      {s, first, second} = table()
      s = lands(s, first, "Mountain", 6)
      {[a, b], s} = put_all(s, second, ["Grizzly Bears", "Elite Vanguard"])
      {card, s} = give(s, first, "Rolling Thunder")
      s = act!(s, {:cast, card})
      zero = s |> act!({:x, 0}) |> pay()
      assert zero.pending == nil and length(zero.stack) == 1
      zero = resolve(zero)
      assert life(zero, second) == 20
      s = s |> act!({:x, 4})

      s =
        Enum.reduce([permanent(a), permanent(b), player(second)], s, &act!(&2, &1)) |> act!(:done)

      s = s |> act!({:divide, 2}) |> act!({:divide, 1}) |> pay()
      gone = s |> buried(a) |> resolve()
      assert life(gone, second) == 19
      refute on_battlefield?(gone, b)
      s = resolve(s)
      refute on_battlefield?(s, a) or on_battlefield?(s, b)
      assert life(s, second) == 19
    end
  end

  describe "Skewer the Critics" do
    test "{R} once an opponent lost life this turn, though they gained it back" do
      {s, first, second} = table()
      s = lands(s, first, "Mountain", 3)
      {bolt, s} = give(s, first, "Lightning Bolt")
      {card, s} = give(s, first, "Skewer the Critics")
      assert {:cast, card} in options(s)
      spectacle = fn s -> Enum.find(options(s), &match?({:cast_with, ^card, _}, &1)) end
      assert spectacle.(s) == nil
      own = s |> cast_choosing(bolt, [player(first)]) |> resolve()
      assert spectacle.(own) == nil
      s = s |> cast_choosing(bolt, [player(second)]) |> resolve()
      s = State.update_player(s, second, &%{&1 | life: 20})
      s = s |> act!(spectacle.(s)) |> act!(player(second)) |> pay()
      assert Enum.count(s.battlefield, & &1.tapped) == 2
      s = resolve(s)
      assert life(s, second) == 17
      {again, s} = give(s, first, "Skewer the Critics")
      s = pass_until(s, at(3, :main1))
      refute Enum.any?(options(s), &match?({:cast_with, ^again, _}, &1))
    end
  end
end
