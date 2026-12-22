defmodule Doppelgang.CardAuditS2BlueTest do
  # Blue creatures of On a Stick, against their official text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp the(s, p, name), do: hd(mine(s, p, name)).id
  defp perm(id), do: {:target, {:permanent, id}}
  defp targets(s), do: for({:target, t} <- options(s), do: t)
  defp tokens(s, p), do: for(o <- s.battlefield, o.token, o.controller == p, do: o)
  defp no_hand(s, p), do: State.update_player(s, p, &%{&1 | hand: []})
  defp attacking(s, a, b), do: s |> to_attacks() |> no_hand(a) |> no_hand(b)
  defp vraska(s, p), do: put(s, p, "Vraska, Golgari Queen", counters: %{loyalty: 4})
  defp tapped?(s, id), do: State.permanent(s, id).tapped

  defp until_asked(s),
    do: if(s.pending || s.stack == [], do: s, else: s |> act!(:pass) |> until_asked())

  defp prefer(words), do: fn d -> Enum.find(words, hd(d.options), &(&1 in d.options)) end

  # To the attacking player's priority once blocks are (not) declared.
  defp to_blocks(s) do
    cond do
      s.step == :declare_blockers and s.priority == s.active -> s
      s.pending -> s |> act!(:done) |> to_blocks()
      true -> s |> act!(:pass) |> to_blocks()
    end
  end

  defp ninjutsu(s, card, returned) do
    s = act!(s, {:activate_in_hand, card, 0})
    way = Enum.find(options(s), &(is_tuple(&1) and elem(&1, tuple_size(&1) - 1) == returned))
    s = if way, do: act!(s, way), else: s
    s |> pay() |> then(&if(&1.pending, do: act!(&1, hd(options(&1))), else: &1))
  end

  describe "Academy Loremaster" do
    test "each player may draw at their draw step; then spells cost {2} more this turn" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Academy Loremaster")
      s = s |> no_hand(b) |> lands(b, "Mountain", 3)
      s = pass_until(s, &(&1.turn == 2 and &1.pending != nil))
      assert %{kind: :may, player: ^b} = decision(s)
      yes = s |> act!(:yes) |> resolve()
      no = s |> act!(:no) |> resolve()
      assert {length(hand(yes, b)), length(hand(no, b))} == {2, 1}

      for {s, castable?} <- [{yes, false}, {no, true}] do
        s = pass_until(s, at(2, :main1))
        {bolt, s} = give(s, b, "Lightning Bolt")
        assert {:cast, bolt} in options(s)
        {two, s} = give(s, b, "Goldhound")
        {ox, s} = give(s, b, "Anje's Ravager")
        assert {:cast, ox} in options(s) == castable?
        assert two
        # Next turn it's over.
        s = pass_until(s, &(&1.turn == 3 and &1.pending != nil))
        assert decision(s).player == a
        s = s |> act!(:no) |> resolve() |> act!(:pass)
        assert {:cast, bolt} in options(s) or bolt not in Enum.map(State.hand(s, b), & &1.id)
      end
    end

    test "a free spell costs {2} as well" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Academy Loremaster")
      s = no_hand(s, a)
      {terror, s} = give(s, a, "Stingerback Terror")
      s = s |> lands(a, "Mountain", 3) |> act!({:plot, terror}) |> pay()
      [%{id: id}] = State.player(s, a).exile
      s = pass_until(s, &(&1.turn == 2 and &1.pending != nil)) |> act!(:no)
      s = pass_until(s, &(&1.turn == 3 and &1.pending != nil)) |> act!(:yes) |> resolve()
      s = pass_until(s, at(3, :main1))
      assert {:cast_with, id, :plotted} in options(s)
      s = s |> act!({:cast_with, id, :plotted}) |> pay()
      assert Enum.count(mine(s, a, "Mountain"), & &1.tapped) == 2
    end
  end

  test "Brineborn Cutthroat: grows for your spells on an opponent's turn only, not itself" do
    {s, a, _} = table()
    s = no_hand(s, a)
    {cutthroat, s} = give(s, a, "Brineborn Cutthroat")
    {bolt, s} = give(s, a, "Lightning Bolt")
    {bolt2, s} = give(s, a, "Lightning Bolt")
    s = s |> lands(a, "Mountain", 2) |> lands(a, "Island", 2)
    s = s |> cast(bolt, [{:player, 0}]) |> resolve()
    s = pass_until(s, at(2, :main1)) |> act!(:pass) |> cast(cutthroat) |> resolve()
    id = the(s, a, "Brineborn Cutthroat")
    assert counters(s, id, :p1p1) == 0
    s = s |> act!(:pass) |> lands(a, "Mountain", 1) |> cast(bolt2, [{:player, 0}])
    assert length(s.stack) == 2
    s = resolve(s)
    assert counters(s, id, :p1p1) == 1
    s = pass_until(s, at(3, :main1))
    {ring, s} = give(s, a, "Sol Ring")
    s = s |> cast(ring) |> resolve()
    assert counters(s, id, :p1p1) == 1
  end

  describe "Flitterwing Nuisance" do
    test "enters with -1/-1; losing it draws for each creature's damage this turn" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Flitterwing Nuisance")
      s = s |> lands(a, "Island", 4) |> cast(card) |> resolve()
      nuisance = the(s, a, "Flitterwing Nuisance")
      assert size(s, nuisance) == {1, 1} and has?(s, nuisance, :flying)
      {bears, s} = put(s, a, "Grizzly Bears")
      {walker, s} = vraska(s, b)
      s = attacking(s, a, b)
      s = s |> act!({:attack, nuisance}) |> act!({:attack, bears, walker}) |> act!(:done)
      s = s |> activate(nuisance, 0) |> resolve()
      assert size(s, nuisance) == {2, 2}
      refute {:activate, nuisance, 0} in options(s)
      s = s |> finish_combat() |> finish()
      assert length(hand(s, a)) == 2 and life(s, b) == 18
      # Only this turn.
      s = pass_until(s, &(&1.turn == 5 and &1.step == :declare_attackers)) |> no_hand(a)

      s =
        s
        |> act!({:attack, bears})
        |> act!(:done)
        |> pass_until(
          &(&1.step in [:declare_blockers, :combat_damage, :main2] or &1.pending != nil)
        )

      s = if s.pending, do: act!(s, :done), else: s
      s = finish_combat(s)
      assert hand(s, a) == []
    end
  end

  describe "Hope-Ender Coatl" do
    test "colourless; as it's cast, counters unless {1} is paid, before it resolves" do
      {s, a, b} = table()
      {coatl, s} = give(s, b, "Hope-Ender Coatl")
      {bears, s} = give(s, a, "Grizzly Bears")
      s = s |> lands(b, "Island", 3) |> lands(a, "Forest", 3) |> cast(bears) |> act!(:pass)
      s = cast(s, coatl)

      assert Characteristics.colours(s, Enum.find(s.stack, &(&1.card.name == "Hope-Ender Coatl"))) ==
               []

      s = until_asked(s)
      s = if decision(s).kind == :target, do: s |> act!(hd(options(s))) |> until_asked(), else: s
      assert %{kind: :pay_unless, player: ^a} = decision(s)
      assert Enum.any?(s.stack, &(&1.card.name == "Hope-Ender Coatl" and &1.ability == nil))
      declined = s |> act!(:decline) |> resolve()

      assert "Grizzly Bears" in graveyard(declined, a) and
               length(mine(declined, b, "Hope-Ender Coatl")) == 1

      paid = s |> finish(fn d -> Enum.find(d.options, hd(d.options), &(&1 != :decline)) end)
      assert length(mine(paid, a, "Grizzly Bears")) == 1
      id = the(paid, b, "Hope-Ender Coatl")
      assert has?(paid, id, :flying) and size(paid, id) == {2, 2}
    end

    test "with nothing to counter it just resolves; not your own spell" do
      {s, a, _} = table()
      {coatl, s} = give(s, a, "Hope-Ender Coatl")
      {bears, s} = give(s, a, "Grizzly Bears")
      s = s |> lands(a, "Island", 3) |> lands(a, "Forest", 2) |> cast(bears) |> cast(coatl)
      assert s.pending == nil
      s = resolve(s)
      assert [_] = mine(s, a, "Hope-Ender Coatl")
      assert [_] = mine(s, a, "Grizzly Bears")
    end
  end

  describe "Jill, Shiva's Dominant" do
    test "returns up to one other nonland permanent" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Jill, Shiva's Dominant")
      {ring, s} = put(s, b, "Sol Ring")
      s = s |> lands(a, "Island", 3) |> cast(card) |> until_asked()
      assert targets(s) == [{:permanent, ring}] and :no_target in options(s)
      s = s |> act!(perm(ring)) |> resolve()
      assert "Sol Ring" in hand(s, b)
    end

    test "Shiva: unblockable twice, then lands tapped and Jill again with her trigger" do
      {s, a, b} = table()
      {jill, s} = put(s, a, "Jill, Shiva's Dominant")
      {bears, s} = put(s, a, "Grizzly Bears")
      {ring, s} = put(s, b, "Sol Ring")
      s = s |> lands(a, "Island", 5) |> lands(b, "Forest", 2)
      s = s |> activate(jill, 0) |> until_asked()
      shiva = the(s, a, "Shiva, Warden of Ice")
      o = State.permanent(s, shiva)
      assert size(s, shiva) == {4, 5} and counters(s, shiva, :lore) == 1 and not o.tapped
      assert :legendary in o.card.supertypes and Characteristics.colours(s, o) == [:U]
      s = s |> act!(perm(bears)) |> resolve()
      assert has?(s, bears, :unblockable)
      s = pass_until(s, &(&1.turn == 3 and &1.step == :main1 and &1.pending != nil))
      refute has?(s, bears, :unblockable)
      s = s |> act!(perm(shiva)) |> resolve()
      assert has?(s, shiva, :unblockable)
      s = pass_until(s, &(&1.turn == 5 and &1.step == :main1 and &1.stack != []))
      assert Enum.all?(mine(s, b, "Forest"), &(not &1.tapped))
      s = until_asked(s)
      assert Enum.all?(mine(s, b, "Forest"), & &1.tapped)
      assert mine(s, a, "Shiva, Warden of Ice") == []
      assert [_] = mine(s, a, "Jill, Shiva's Dominant")
      assert {:permanent, ring} in targets(s)
      s = s |> act!(perm(ring)) |> resolve()
      assert "Sol Ring" in hand(s, b)
    end

    test "stolen, she comes back to her owner; only as a sorcery" do
      {s, a, b} = table()
      {jill, s} = put(s, a, "Jill, Shiva's Dominant", owner: b)
      s = lands(s, a, "Island", 5)
      done = s |> activate(jill, 0) |> until_asked()
      assert [_] = mine(done, b, "Shiva, Warden of Ice")
      s = pass_until(s, at(1, :end))
      refute {:activate, jill, 0} in options(s)
    end
  end

  describe "ninjutsu" do
    test "Moon-Circuit Hacker: a card the turn it entered; later a card for a card" do
      {s, a, b} = table()
      {bears, s} = put(s, a, "Grizzly Bears")
      s = s |> lands(a, "Island", 1) |> attacking(a, b)
      {hacker, s} = give(s, a, "Moon-Circuit Hacker")
      s = s |> act!({:attack, bears}) |> act!(:done)
      refute {:activate_in_hand, hacker, 0} in options(s)
      s = s |> to_blocks() |> ninjutsu(hacker, bears) |> resolve()
      id = the(s, a, "Moon-Circuit Hacker")
      assert tapped?(s, id) and id in s.attackers and "Grizzly Bears" in hand(s, a)
      s = s |> pass_until(&(&1.pending != nil)) |> finish(prefer([:yes]))
      assert life(s, b) == 18 and length(hand(s, a)) == 2

      s =
        pass_until(s, &(&1.turn == 5 and &1.step == :declare_attackers))
        |> no_hand(a)
        |> no_hand(b)

      s =
        s |> act!({:attack, id}) |> act!(:done) |> to_blocks() |> pass_until(&(&1.pending != nil))

      no = s |> act!(:no) |> resolve()
      assert hand(no, a) == []
      yes = s |> act!(:yes) |> finish()
      assert hand(yes, a) == [] and length(graveyard(yes, a)) >= 1
    end

    test "Ninja of the Deep Hours: attacks what the returned creature did; a planeswalker, no card" do
      {s, a, b} = table()
      {bears, s} = put(s, a, "Grizzly Bears")
      {walker, s} = vraska(s, b)
      {blocker, s} = put(s, b, "Grizzly Bears")
      {blocked, s} = put(s, a, "Grizzly Bears")
      s = s |> lands(a, "Island", 2) |> attacking(a, b)
      {ninja, s} = give(s, a, "Ninja of the Deep Hours")
      s = s |> act!({:attack, bears, walker}) |> act!({:attack, blocked}) |> act!(:done)
      s = s |> pass_until(&(&1.pending != nil)) |> block([{blocker, blocked}])
      s = act!(s, {:activate_in_hand, ninja, 0})

      s =
        if s.pending && decision(s).kind != :pay do
          refute Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 1) == blocked))
          act!(s, hd(options(s)))
        else
          s
        end

      s = s |> pay() |> resolve() |> finish_combat() |> finish()
      assert counters(s, walker, :loyalty) == 2 and life(s, b) == 20
      assert hand(s, a) == ["Grizzly Bears"]
    end

    test "Prosperous Thief: one Treasure for all the Ninjas and Rogues that connect" do
      {s, a, b} = table()
      {thief, s} = put(s, a, "Prosperous Thief")
      {ninja, s} = put(s, a, "Ninja of the Deep Hours")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = attacking(s, a, b)

      only = fn s, ids ->
        s = ids |> Enum.reduce(s, &act!(&2, {:attack, &1})) |> act!(:done)

        s
        |> to_blocks()
        |> pass_until(&(&1.pending != nil or &1.step == :main2))
        |> finish()
        |> finish_combat()
      end

      assert [t] = tokens(only.(s, [thief, ninja, bears]), a)
      assert t.card.name == "Treasure"
      assert tokens(only.(s, [bears]), a) == []
      assert length(tokens(only.(s, [ninja]), a)) == 1
    end
  end

  describe "Reservoir Kraken" do
    setup do
      {s, a, b} = table()
      {kraken, s} = put(s, a, "Reservoir Kraken")
      {bears, s} = put(s, b, "Grizzly Bears")
      %{s: pass_until(s, at(1, :main1)), a: a, b: b, kraken: kraken, bears: bears}
    end

    test "each combat an opponent may tap a creature: it's tapped and makes a Fish", c do
      s = pass_until(c.s, &(&1.pending != nil))
      assert %{kind: :may, player: p} = decision(s)
      assert p == c.b and s.step == :beginning_of_combat
      no = s |> act!(:no) |> resolve()
      refute tapped?(no, c.kraken)
      yes = s |> act!(:yes) |> finish()
      assert tapped?(yes, c.kraken) and tapped?(yes, c.bears)
      assert [fish] = tokens(yes, c.a)
      assert size(yes, fish.id) == {1, 1} and has?(yes, fish.id, :unblockable)
      assert Characteristics.colours(yes, fish) == [:U]
      # The opponent's combat too.
      s = no |> pass_until(&(&1.turn == 2 and &1.pending != nil))
      assert s.step == :beginning_of_combat
    end

    test "tapped, nothing; with no untapped creature nothing is asked", c do
      s = State.update_permanent(c.s, c.kraken, &%{&1 | tapped: true})
      s = pass_until(s, at(1, :main2))
      assert tokens(s, c.a) == []
      s = State.update_permanent(c.s, c.bears, &%{&1 | tapped: true})
      s = pass_until(s, &(&1.step in [:declare_attackers, :main2]))
      assert not tapped?(s, c.kraken) and tokens(s, c.a) == []
    end
  end

  test "Serum Visionary: draws, then scries 2" do
    {s, a, _} = table()
    {card, s} = give(s, a, "Serum Visionary")
    n = length(hand(s, a))
    s = s |> lands(a, "Island", 3) |> cast(card) |> until_asked()
    assert length(hand(s, a)) == n and s.pending
    assert finish(s).pending == nil
  end

  describe "Siren Stormtamer" do
    test "counters a spell or ability aimed at you or your creature only" do
      {s, a, b} = table()
      {siren, s} = put(s, b, "Siren Stormtamer")
      {bears, s} = put(s, b, "Grizzly Bears")
      {own, s} = put(s, a, "Grizzly Bears")
      {bolt, s} = give(s, a, "Lightning Bolt")
      s = s |> lands(a, "Mountain", 1) |> lands(b, "Island", 1)
      s = act!(s, {:cast, bolt})

      for {target, ok?} <- [
            {{:permanent, bears}, true},
            {{:player, b}, true},
            {{:permanent, own}, false},
            {{:permanent, siren}, true}
          ] do
        t = s |> act!({:target, target}) |> pay() |> act!(:pass)
        assert {:activate, siren, 0} in options(t) == ok?

        if ok? do
          t = act!(t, {:activate, siren, 0})
          t = if t.pending && decision(t).kind == :target, do: act!(t, hd(options(t))), else: t
          t = t |> pay() |> resolve()
          assert life(t, b) == 20 and on_battlefield?(t, bears)
          assert graveyard(t, a) == ["Lightning Bolt"]
        end
      end
    end

    test "an ability" do
      {s, a, b} = table()
      {siren, s} = put(s, b, "Siren Stormtamer")
      {bears, s} = put(s, b, "Grizzly Bears")
      {hunter, s} = give(s, a, "Flametongue Kavu")
      s = s |> lands(a, "Mountain", 4) |> lands(b, "Island", 1) |> cast(hunter) |> until_asked()
      s = s |> act!(perm(bears)) |> act!(:pass) |> act!({:activate, siren, 0})
      s = if s.pending && decision(s).kind == :target, do: act!(s, hd(options(s))), else: s
      s = s |> pay() |> resolve()
      assert on_battlefield?(s, bears) and not on_battlefield?(s, siren)
      assert [_] = mine(s, a, "Flametongue Kavu")
    end
  end

  test "Stoic Sphinx: hexproof unless you've cast a spell this turn, itself among them" do
    {s, a, b} = table()
    {sphinx, s} = give(s, a, "Stoic Sphinx")
    s = s |> lands(a, "Island", 4) |> cast(sphinx) |> resolve()
    id = the(s, a, "Stoic Sphinx")
    refute has?(s, id, :hexproof)
    s = pass_until(s, at(2, :main1))
    assert has?(s, id, :hexproof)
    {bears, s} = give(s, b, "Sol Ring")
    s = s |> lands(b, "Island", 1) |> cast(bears) |> resolve()
    assert has?(s, id, :hexproof)
  end

  describe "The Unagi of Kyoshi Island" do
    test "two cards for the opponent's second of a turn, once" do
      {s, a, b} = table()
      {_, s} = put(s, a, "The Unagi of Kyoshi Island")
      s = pass_until(s, at(2, :main1))
      n = length(hand(s, a))
      {ox, s} = give(s, b, "Ox of Agonas")
      s = s |> rich(b) |> cast(ox) |> finish()
      assert length(hand(s, a)) == n + 2
    end

    test "ward: {4}, their creatures and artifacts helping" do
      {s, a, b} = table()
      {unagi, s} = put(s, a, "The Unagi of Kyoshi Island")
      s = pass_until(s, at(2, :main1)) |> no_hand(b)
      {blade, s} = give(s, b, "Doom Blade")
      s = s |> lands(b, "Swamp", 4)

      two =
        Enum.reduce(1..2, s, fn _, s ->
          s |> put(b, "Goldhound", summoning_sick: true) |> elem(1)
        end)

      kill = fn s ->
        s |> act!({:cast, blade}) |> act!(perm(unagi)) |> pay() |> until_asked()
      end

      # Two Swamps and nothing else: it's countered.
      done = s |> kill.() |> finish(prefer([:decline]))
      assert on_battlefield?(done, unagi)
      s = kill.(two)
      assert s.pending != nil

      s =
        finish(s, fn d ->
          Enum.find(d.options, &(&1 not in [:decline, :no, :no_waterbend])) || hd(d.options)
        end)

      refute on_battlefield?(s, unagi)
      assert Enum.all?(mine(s, b, "Goldhound"), & &1.tapped)
    end
  end
end
