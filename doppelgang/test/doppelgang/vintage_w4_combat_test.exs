defmodule Doppelgang.VintageW4CombatTest do
  # Vintage Cube cards about combat, damage and keywords: exalted, backup, dash, monstrosity,
  # boast, protection of a player, attacking tokens, the monarch, experience counters.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}

  alias Doppelgang.{Combat, Damage, State}

  defp permanent(id), do: {:target, {:permanent, id}}
  defp player(p), do: {:target, {:player, p}}
  defp attacking(s), do: pass_until(s, &(&1.step == :declare_attackers))
  defp enters(s, p, name), do: s |> mine(p, name) |> List.last() |> Map.fetch!(:id)

  # Declares attackers, stopping with whatever triggered on the stack.
  defp attack_with(s, ids), do: Enum.reduce(ids, s, &act!(&2, {:attack, &1})) |> act!(:done)

  test "exalted: a creature attacking alone, once for each" do
    {s, first, _} = table()

    {[a, b, bears], s} =
      put_all(s, first, ["Noble Hierarch", "Ignoble Hierarch", "Grizzly Bears"])

    s = attacking(s)
    assert s |> attack_with([bears]) |> finish() |> size(bears) == {4, 4}
    assert s |> attack_with([bears, a]) |> finish() |> size(bears) == {2, 2}
    assert length(Doppelgang.Characteristics.abilities(s, State.permanent(s, b))) == 3
  end

  describe "backup" do
    test "another creature gets the counter and the abilities until end of turn" do
      {s, first, _} = table()
      s = rich(s, first)
      {bears, s} = put(s, first, "Grizzly Bears")
      {ring, s} = in_graveyard(s, first, "Sol Ring")
      {elves, s} = in_graveyard(s, first, "Serra Angel")
      {dragon, s} = give(s, first, "Guardian Scalelord")
      s = s |> cast(dragon) |> act!(:pass) |> act!(:pass) |> act!(permanent(bears)) |> resolve()
      assert size(s, bears) == {3, 3} and has?(s, bears, :flying)
      s = s |> attacking() |> attack_with([bears])
      # Mana value 3 or less: its power.
      assert {:target, {:card, ring}} in options(s)
      refute {:target, {:card, elves}} in options(s)
      s = s |> act!({:target, {:card, ring}}) |> resolve()
      assert [_] = mine(s, first, "Sol Ring")
      s = pass_until(s, &(&1.turn == 2))
      refute has?(s, bears, :flying)
      assert size(s, bears) == {3, 3}
    end

    test "on itself, only the counter; dash returns it at the end step" do
      {s, first, second} = table()
      s = rich(s, first)
      {champion, s} = give(s, first, "Death-Greeter's Champion")
      s = s |> cast_with(champion, :dash) |> act!(:pass) |> act!(:pass)
      id = enters(s, first, "Death-Greeter's Champion")
      s = s |> act!(permanent(id)) |> resolve()
      assert size(s, id) == {3, 2} and has?(s, id, :haste)
      s = s |> attacking() |> attack([id]) |> finish_combat()
      assert life(s, second) == 14
      s = pass_until(s, &(State.permanent(&1, id) == nil))
      assert s.step == :end and s.turn == 1
      assert "Death-Greeter's Champion" in hand(s, first)
    end
  end

  test "Alpha Deathclaw: destroys as it enters and as it becomes monstrous, once" do
    {s, first, second} = table()
    s = rich(s, first, 9)
    {[a, b], s} = put_all(s, second, ["Grizzly Bears", "Sol Ring"])
    {claw, s} = give(s, first, "Alpha Deathclaw")
    s = s |> cast(claw) |> act!(:pass) |> act!(:pass) |> act!(permanent(a)) |> resolve()
    refute on_battlefield?(s, a)
    id = enters(s, first, "Alpha Deathclaw")
    s = s |> activate(id, 0) |> act!(:pass) |> act!(:pass) |> act!(permanent(b)) |> resolve()
    refute on_battlefield?(s, b)
    assert size(s, id) == {10, 10}
    s = s |> activate(id, 0) |> resolve()
    assert size(s, id) == {10, 10}
  end

  test "Broadside Bombardiers: boast, 2 plus the sacrificed permanent's mana value" do
    {s, first, second} = table()
    {goblins, s} = put(s, first, "Broadside Bombardiers")
    {[ring, bears], s} = put_all(s, first, ["Grim Monolith", "Grizzly Bears"])
    refute {:activate, goblins, 0} in options(s)
    s = s |> attacking() |> attack_with([goblins])
    s = s |> act!({:activate, goblins, 0}) |> act!(player(second))
    assert Enum.sort(options(s)) == Enum.sort([{:sacrifice, ring}, {:sacrifice, bears}])
    s = s |> act!({:sacrifice, ring}) |> resolve()
    assert life(s, second) == 16
    refute {:activate, goblins, 0} in options(s)
  end

  describe "Soul-Scar Mage: -1/-1 counters instead of noncombat damage" do
    test "to an opponent's creature; not to a player, yours or in combat" do
      {s, first, second} = table()
      {mage, s} = put(s, first, "Soul-Scar Mage")
      {[wall, mine], s} = {[nil, nil], s}
      _ = {wall, mine}
      {theirs, s} = put(s, second, "Serra Angel")
      {own, s} = put(s, first, "Serra Angel")
      source = State.permanent(s, mage)
      s = Damage.deal(s, source, {:permanent, theirs}, 2, :damage)
      assert counters(s, theirs, :m1m1) == 2 and State.permanent(s, theirs).damage == 0
      assert size(s, theirs) == {2, 2}
      s = Damage.deal(s, source, {:permanent, own}, 2, :damage)
      assert counters(s, own, :m1m1) == 0 and State.permanent(s, own).damage == 2
      s = Damage.deal(s, source, {:permanent, theirs}, 1, :combat_damage)
      assert State.permanent(s, theirs).damage == 1
      s = Damage.deal(s, State.permanent(s, theirs), {:permanent, mage}, 1, :damage)
      assert State.permanent(s, mage).damage == 1
      assert s |> Damage.deal(source, {:player, second}, 3, :damage) |> life(second) == 17
    end
  end

  describe "Questing Beast" do
    test "combat damage can't be prevented; that much to a planeswalker" do
      {s, first, second} = table()
      {[beast, bears], s} = put_all(s, first, ["Questing Beast", "Grizzly Bears"])
      {teferi, s} = put(s, second, "Teferi, Hero of Dominaria", counters: %{loyalty: 6})
      {small, s} = put(s, second, "Grizzly Bears")
      refute Combat.can_block?(s, State.permanent(s, small), State.permanent(s, beast))
      # The opponent has protection from everything.
      s = State.add_effect(s, nil, %{player_protection: :everything, player: second})
      noncombat = Damage.deal(s, State.permanent(s, bears), {:player, second}, 3, :damage)
      assert life(noncombat, second) == 20

      s = s |> attacking() |> attack([beast, bears])
      s = if s.pending, do: act!(s, :done), else: s
      s = s |> pass_until(&(&1.pending != nil)) |> act!(permanent(teferi)) |> resolve()
      assert life(s, second) == 14
      assert counters(s, teferi, :loyalty) == 2
    end
  end

  describe "Screaming Nemesis" do
    test "that much damage to any other target; a player can't gain life any more" do
      {s, first, second} = table()
      s = rich(s, first)
      {nemesis, s} = put(s, first, "Screaming Nemesis")
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> cast(bolt, [{:permanent, nemesis}]) |> act!(:pass) |> act!(:pass)
      refute permanent(nemesis) in options(s)
      s = s |> act!(player(second)) |> resolve()
      assert life(s, second) == 17 and not on_battlefield?(s, nemesis)
      s = Doppelgang.Events.apply(s, {:gain_life, second, 5})
      assert life(s, second) == 17
      assert s |> Doppelgang.Events.apply({:gain_life, first, 5}) |> life(first) == 25
    end
  end

  test "Giver of Runes: protection from colourless or a colour" do
    {s, first, second} = table()
    {giver, s} = put(s, first, "Giver of Runes")
    {bears, s} = put(s, first, "Grizzly Bears")
    {ballista, s} = put(s, second, "Walking Ballista", counters: %{p1p1: 2})
    s = s |> act!({:activate, giver, 0})
    refute permanent(giver) in options(s)
    s = s |> act!(permanent(bears)) |> act!(:pass) |> act!(:pass)
    assert length(options(s)) == 6
    s = act!(s, Enum.find(options(s), &(inspect(&1) =~ "colourless")))
    s = Damage.deal(s, State.permanent(s, ballista), {:permanent, bears}, 3, :damage)
    assert State.permanent(s, bears).damage == 0
  end

  describe "The One Ring" do
    test "protection from everything until your next turn, if you cast it" do
      {s, first, second} = table()
      s = s |> rich(first) |> rich(second)
      {ring, s} = give(s, first, "The One Ring")
      s = s |> cast(ring) |> finish()
      {bolt, _} = give(s, second, "Lightning Bolt")
      {own, s} = give(s, first, "Lightning Bolt")
      # Not even your own spells can target you.
      refute player(first) in options(act!(s, {:cast, own}))
      {bears, s} = put(s, second, "Grizzly Bears")
      s = s |> pass_until(&(&1.turn == 2 and &1.step == :declare_attackers)) |> attack([bears])
      s = finish_combat(s)
      assert life(s, first) == 20
      _ = bolt
      s = pass_until(s, &(&1.turn == 3 and &1.step == :main1))
      refute State.protected_player?(s, first)

      id = enters(s, first, "The One Ring")
      before = length(hand(s, first))
      s = s |> activate(id, 0) |> resolve()
      assert length(hand(s, first)) == before + 1
      s = s |> pass_until(&(&1.turn == 5 and &1.step == :main1))
      assert life(s, first) == 19
      before = length(hand(s, first))
      assert length(hand(s |> activate(id, 0) |> resolve(), first)) == before + 2
    end

    test "not cast, no protection" do
      {s, first, _} = table()
      {_, s} = put(s, first, "The One Ring")
      refute State.protected_player?(s, first)
    end
  end

  describe "attacking tokens" do
    test "Adeline: as big as your team, a token that may attack a planeswalker" do
      {s, first, second} = table()
      {[adeline, _], s} = put_all(s, first, ["Adeline, Resplendent Cathar", "Grizzly Bears"])
      assert size(s, adeline) == {2, 4}
      {dack, s} = put(s, second, "Dack Fayden", counters: %{loyalty: 1})
      s = s |> attacking() |> attack_with([adeline]) |> act!(:pass) |> act!(:pass)
      assert options(s) == [{:attack_player, second}, {:attack_permanent, dack}]
      s = act!(s, {:attack_permanent, dack})
      [human] = mine(s, first, "Human")
      assert human.tapped and human.id in s.attackers
      assert Combat.attacked(s, human.id) == {:permanent, dack}
      s = finish_combat(s)
      refute on_battlefield?(s, dack)
      assert life(s, second) == 17
    end

    test "doubled tokens all attack" do
      {s, first, second} = table()

      {adeline, s} = put(s, first, "Adeline, Resplendent Cathar")
      {_, s} = put(s, first, "Elspeth, Storm Slayer", counters: %{loyalty: 5})

      s = s |> attacking() |> attack_with([adeline]) |> resolve()
      assert length(s.attackers) == 3
      assert s |> finish_combat() |> life(second) == 15
    end

    test "Gut: another creature or an artifact, even itself if it's one" do
      {s, first, _} = table()

      {[gut, bears, ring], s} =
        put_all(s, first, ["Gut, True Soul Zealot", "Grizzly Bears", "Sol Ring"])

      s = s |> attacking() |> attack_with([bears]) |> act!(:pass) |> act!(:pass) |> act!(:yes)
      assert Enum.sort(options(s)) == Enum.sort([{:sacrifice, bears}, {:sacrifice, ring}])
      s = s |> act!({:sacrifice, ring}) |> resolve()
      [skeleton] = mine(s, first, "Skeleton")
      assert skeleton.id in s.attackers and has?(s, skeleton.id, :menace)
      assert on_battlefield?(s, gut)
    end

    test "Otharri: a Rebel for each experience counter, kept when it's gone" do
      {s, first, second} = table()
      s = rich(s, first)
      {id, s} = put(s, first, "Otharri, Suns' Glory")
      s = s |> attacking() |> attack_with([id]) |> resolve()
      assert length(mine(s, first, "Rebel")) == 1
      assert s |> finish_combat() |> life(second) == 15
      s = pass_until(s, &(&1.turn == 3 and &1.step == :declare_attackers))
      s = s |> attack_with([id]) |> resolve()
      assert State.player(s, first).experience == 2
      assert length(mine(s, first, "Rebel")) == 3

      {_, s} = State.leave_battlefield(s, State.permanent(s, id), :graveyard)
      [card] = for o <- State.player(s, first).graveyard, o.card.name =~ "Otharri", do: o.id
      s = pass_until(s, &(&1.turn == 4))
      rebel = Enum.find(mine(s, first, "Rebel"), &(not &1.tapped))

      s =
        if rebel,
          do: s,
          else: State.update_permanent(s, enters(s, first, "Rebel"), &%{&1 | tapped: false})

      s = pass_until(s, &(&1.priority == first))
      s = act!(s, {:activate_in_graveyard, card, 0})
      s = act!(s, hd(options(s))) |> pay() |> resolve()
      assert [%{tapped: true}] = mine(s, first, "Otharri, Suns' Glory")
    end
  end

  describe "the monarch" do
    test "Okoye: that creature attacking the monarch gains double strike and trample" do
      {s, first, second} = table()
      {[_, bears], s} = put_all(s, first, ["Okoye, Mighty and Adored", "Grizzly Bears"])
      s = pass_until(s, &(&1.step == :beginning_of_combat and &1.pending != nil))
      s = s |> act!(permanent(bears)) |> resolve()
      assert size(s, bears) == {3, 3}

      # Nobody is the monarch, or you are.
      no = s |> attacking() |> attack_with([bears])
      assert no.stack == []
      s = %{s | monarch: second}
      s = s |> attacking() |> attack_with([bears]) |> resolve()
      assert has?(s, bears, :double_strike) and has?(s, bears, :trample)
      s = finish_combat(s)
      assert life(s, second) == 14
      assert s.monarch == first
    end

    test "Forth Eorlingas!: X Knights, and the monarch for any damage they or others deal" do
      {s, first, second} = table()
      s = rich(s, first)
      {bears, s} = put(s, first, "Grizzly Bears")
      {spell, s} = give(s, first, "Forth Eorlingas!")
      s = s |> cast_choosing(spell, [{:x, 3}]) |> resolve()
      assert length(mine(s, first, "Human Knight")) == 3
      s = s |> attacking() |> attack([bears]) |> finish_combat()
      assert life(s, second) == 18 and s.monarch == first
    end

    test "Ginger: a Gingerbrute at each upkeep while you're the monarch" do
      {s, first, second} = table()
      s = rich(s, first)
      {ginger, s} = give(s, first, "Ginger, Queen of Sweets")
      s = s |> cast(ginger) |> finish()
      assert s.monarch == first
      s = pass_until(s, &(&1.turn == 2 and &1.step == :main1))
      [brute] = mine(s, first, "Gingerbrute")
      assert brute.card.mana_cost == [1] and size(s, brute.id) == {1, 1}
      s = %{s | monarch: second}
      s = pass_until(s, &(&1.turn == 3 and &1.step == :main1))
      assert length(mine(s, first, "Gingerbrute")) == 1
    end
  end

  test "Ursine Monstrosity attacks if able, bigger for each card type in your graveyard" do
    {s, first, _} = table()
    {bear, s} = put(s, first, "Ursine Monstrosity")
    {_, s} = on_top(s, first, "Dryad Arbor")
    s = pass_until(s, &(&1.step == :declare_attackers and &1.pending != nil))
    # Land and creature.
    assert size(s, bear) == {5, 5} and has?(s, bear, :indestructible)
    assert decision(s).context.declared == [bear]
    s = act!(s, :done)
    assert s.attackers == [bear]
    s = pass_until(s, &(&1.step == :main2))
    refute has?(s, bear, :attacks_each_combat)
  end

  test "Generous Plunderer: Treasures for both, damage for theirs" do
    {s, first, second} = table()
    {id, s} = put(s, first, "Generous Plunderer")
    {_, s} = put_all(s, second, ["Sol Ring", "Expedition Map"])
    {_, s} = put(s, first, "Sol Ring")
    s = pass_until(s, &(&1.turn == 3 and &1.pending != nil))
    s = s |> act!(:yes) |> finish()
    assert [_] = mine(s, first, "Treasure")
    assert [%{tapped: true}] = mine(s, second, "Treasure")
    s = s |> attacking() |> attack_with([id]) |> resolve()
    assert life(s, second) == 17
  end

  test "Glimmer Lens: the equipped creature and another attack" do
    {s, first, _} = table()
    s = rich(s, first)
    {lens, s} = give(s, first, "Glimmer Lens")
    s = s |> cast(lens) |> finish()
    [rebel] = mine(s, first, "Rebel")
    assert State.permanent(s, enters(s, first, "Glimmer Lens")).attached_to == rebel.id
    {[a, b], s} = put_all(s, first, ["Grizzly Bears", "Grizzly Bears"])
    s = pass_until(s, &(&1.turn == 3 and &1.step == :declare_attackers))
    before = length(hand(s, first))
    drawn = fn ids -> length(s |> attack_with(ids) |> finish() |> hand(first)) - before end
    assert drawn.([rebel.id, a]) == 1
    assert drawn.([rebel.id]) == 0
    assert drawn.([a, b]) == 0
  end

  test "Kaito enters attacking what the returned creature attacked" do
    {s, first, second} = table()
    s = rich(s, first)
    {bears, s} = put(s, first, "Grizzly Bears")
    {dack, s} = put(s, second, "Dack Fayden", counters: %{loyalty: 3})
    {kaito, s} = give(s, first, "Kaito, Bane of Nightmares")
    s = s |> attacking() |> act!({:attack, bears, dack}) |> act!(:done)
    s = pass_until(s, &(&1.step == :declare_blockers and &1.priority == first))
    s = s |> act!({:activate_in_hand, kaito, 0}) |> act!({:return, bears}) |> pay() |> resolve()
    s = finish_combat(s)
    refute on_battlefield?(s, dack)
    assert life(s, second) == 20
  end
end
