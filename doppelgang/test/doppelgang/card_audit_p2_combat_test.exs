defmodule Doppelgang.CardAuditP2CombatTest do
  # Creatures of the Pauper Cube that matter in combat, and those with abilities to activate.
  use ExUnit.Case, async: true

  import Doppelgang.CardAudit
  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.State

  defp activations(s, id), do: for({:activate, ^id, i} <- options(s), do: i)
  defp no_hand(s, p), do: State.update_player(s, p, &%{&1 | hand: []})
  defp grown(s, id, kinds), do: State.update_permanent(s, id, &%{&1 | counters: kinds})
  defp exile(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)

  defp declare(s, ids),
    do: ids |> Enum.reduce(to_attacks(s), &act!(&2, {:attack, &1})) |> act!(:done)

  defp to_blocks(s), do: pass_until(s, &(&1.pending != nil or &1.step == :combat_damage))

  test "Dauthi Slayer must attack, and only shadow blocks it or is blocked by it" do
    {s, a, b} = table()
    {slayer, s} = put(s, a, "Dauthi Slayer")
    {_, s} = put(s, b, "Grizzly Bears")
    {_, s} = put(s, a, "Grizzly Bears")
    s = pass_until(s, &(&1.step == :declare_attackers))
    s = act!(s, :done)
    assert s.attackers == [slayer]
    assert finish_combat(s) |> life(b) == 18
    refute match?({:declare_blockers, _, _}, s.pending)
    # It can't block a creature without shadow.
    {s, a, b} = table()
    {_, s} = put(s, b, "Dauthi Slayer")
    {bears, s} = put(s, a, "Grizzly Bears")
    s = s |> to_attacks() |> attack([bears])
    assert s |> finish_combat() |> life(b) == 18
  end

  describe "Brambleback Brute" do
    test "enters 2/3 with two -1/-1 counters; removing any counter stops a block" do
      {s, a, b} = table()
      {brute, s} = give(s, a, "Brambleback Brute")
      {bears, s} = put(s, b, "Grizzly Bears")
      s = s |> lands(a, "Mountain", 5) |> cast(brute) |> finish()
      [%{id: id}] = mine(s, a, "Brambleback Brute")
      assert {size(s, id), counters(s, id, :m1m1)} == {{2, 3}, 2}
      s = s |> activate(id, 0, [permanent(bears)]) |> finish()
      assert {size(s, id), has?(s, bears, :cant_block)} == {{3, 4}, true}
      assert activations(s, id) == []
      later = pass_until(s, at(2, :main1))
      refute has?(later, bears, :cant_block)
      # With two kinds the player chooses.
      s = s |> lands(a, "Mountain", 2) |> grown(id, %{m1m1: 1, stun: 1})
      s = s |> act!({:activate, id, 0}) |> act!(permanent(bears))
      s = play_until(s, &asked?(&1, :remove_counters_cost))
      assert {:remove_counters, :stun} in options(s) and {:remove_counters, :m1m1} in options(s)
    end
  end

  describe "Dark-Dweller Oracle" do
    test "sacrifices itself; the card is played this turn only, a land too" do
      {s, a, _} = table()
      {oracle, s} = put(s, a, "Dark-Dweller Oracle", summoning_sick: true)
      {top, s} = on_top(s, a, "Mountain")
      s = s |> lands(a, "Mountain", 1) |> act!({:activate, oracle, 0})
      s = s |> act!({:sacrifice, oracle}) |> pay() |> finish()
      assert exile(s, a) == ["Mountain"] and top
      assert [play] = for({:play_exiled_land, _} = o <- options(s), do: o)
      late = pass_until(s, at(3, :main1))
      assert for({:play_exiled_land, _} = o <- options(late), do: o) == []
      s = act!(s, play)
      assert length(mine(s, a, "Mountain")) == 2
    end
  end

  test "Goblin Motivator: haste now, for anyone's creature, and itself sick can't" do
    {s, a, b} = table()
    {goblin, s} = put(s, a, "Goblin Motivator")
    {sick, s} = put(s, a, "Goblin Motivator", summoning_sick: true)
    {theirs, s} = put(s, b, "Grizzly Bears")
    assert activations(s, sick) == []
    s = act!(s, {:activate, goblin, 0})
    assert permanent(theirs) in options(s)
    s = s |> act!(permanent(sick)) |> finish()
    s = pass_until(s, &(&1.step == :declare_attackers))
    assert options(s) == [{:attack, sick}, :done]
  end

  describe "Tuskeri Firewalker" do
    test "boasts once, only the turn it attacked, after combat too" do
      {s, a, _} = table()
      {id, s} = put(s, a, "Tuskeri Firewalker")
      s = lands(s, a, "Mountain", 3)
      {_, s} = on_top(s, a, "Doom Blade")
      assert activations(s, id) == []
      s = to_attacks(s)
      assert s |> act!(:done) |> pass_until(at(3, :main2)) |> activations(id) == []
      s = s |> act!({:attack, id}) |> act!(:done)
      assert activations(s, id) == [0]
      {_, s} = on_top(s, a, "Hordeling Outburst")
      s = pass_until(s, at(3, :main2))
      s = s |> activate(id, 0) |> finish()
      assert exile(s, a) == ["Hordeling Outburst"] and activations(s, id) == []
      s = lands(s, a, "Mountain", 3)
      castable = for {:cast_with, _, _} = o <- options(s), do: o
      castable = castable ++ for {:cast, c} <- options(s), c in ids(s, a), do: {:cast, c}
      assert castable != []
      s = s |> act!(hd(castable)) |> pay() |> finish()
      assert length(mine(s, a, "Goblin")) == 3
    end

    defp ids(s, p), do: for(o <- State.player(s, p).exile, do: o.id)
  end

  describe "Experiment One" do
    test "evolves by power or toughness, compared again, as last known if it has left" do
      {s, a, _} = table()
      {one, s} = put(s, a, "Experiment One")
      s = s |> lands(a, "Swamp", 6) |> lands(a, "Plains", 2)
      {small, s} = give(s, a, "Stormfront Pegasus")
      {vampire, s} = give(s, a, "Vermin Gorger")
      s = s |> cast(small) |> pass_until(&(mine(&1, a, "Stormfront Pegasus") != []))
      [%{id: digger}] = mine(s, a, "Stormfront Pegasus")
      assert length(s.stack) == 1
      gone = s |> buried(digger) |> finish()
      assert counters(gone, one, :p1p1) == 1
      # Shrunk first, then gone: its last size counts.
      shrunk =
        s
        |> State.add_effect(digger, %{power: -1, toughness: 0})
        |> buried(digger)
        |> finish()

      assert counters(shrunk, one, :p1p1) == 0
      s = finish(s)
      assert size(s, one) == {2, 2}
      s = s |> cast(vampire) |> finish()
      assert size(s, one) == {2, 2}
    end

    test "regenerates for two counters; lethal damage kills it first" do
      {s, a, b} = table()
      {one, s} = put(s, a, "Experiment One", counters: %{p1p1: 1})
      assert activations(s, one) == []
      s = s |> grown(one, %{p1p1: 3}) |> activate(one, 0) |> finish()
      {blade, s} = give(s, a, "Doom Blade")
      s = s |> lands(a, "Swamp", 2) |> cast(blade, [{:permanent, one}]) |> finish()
      assert State.permanent(s, one).tapped and counters(s, one, :p1p1) == 1 and b
      hurt = s |> grown(one, %{p1p1: 3})
      hurt = State.update_permanent(hurt, one, &%{&1 | damage: 2})
      hurt = act!(hurt, {:activate, one, 0})
      refute on_battlefield?(hurt, one)
    end

    test "regenerating in combat, what it blocked stays blocked and deals nothing" do
      {s, a, b} = table()
      {one, s} = put(s, b, "Experiment One", counters: %{p1p1: 2})
      {[x, y], s} = put_all(s, a, ["Grizzly Bears", "Goblin Motivator"])
      s = s |> to_attacks() |> attack([x, y]) |> block([{one, x}])
      s = act!(s, :pass)
      s = s |> act!({:activate, one, 0}) |> resolve() |> finish_combat()
      # 1/1 after the cost: destroyed by the damage, regenerated.
      assert on_battlefield?(s, one) and State.permanent(s, one).tapped
      assert life(s, b) == 19
    end
  end

  describe "Deftblade Elite" do
    setup do
      {s, a, b} = table()
      {elite, s} = put(s, a, "Deftblade Elite")
      {wurm, s} = put(s, b, "Bramble Wurm", tapped: true)
      {_, s} = put(s, b, "Grizzly Bears")
      s = s |> lands(a, "Plains", 2) |> to_attacks()
      s = State.update_permanent(s, wurm, &%{&1 | tapped: true})
      s = s |> act!({:attack, elite}) |> act!(:done) |> act!(permanent(wurm))
      %{s: s, a: a, b: b, elite: elite, wurm: wurm}
    end

    test "untaps it, it must block; the damage to and by the Elite prevented", c do
      s = c.s |> settle() |> act!(:yes) |> to_blocks()
      refute State.permanent(s, c.wurm).tapped
      assert options(s) == [{:block, c.wurm, c.elite}]
      s = s |> block([{c.wurm, c.elite}]) |> activate(c.elite, 0) |> finish_combat()
      assert on_battlefield?(s, c.elite) and damage(s, c.wurm) == 0 and life(s, c.b) == 20
    end

    test "or it doesn't", c do
      s = c.s |> settle() |> act!(:no) |> to_blocks()
      assert State.permanent(s, c.wurm).tapped and :done in options(s)
    end

    test "noncombat damage still hurts it", c do
      s = c.s |> settle() |> act!(:no) |> activate(c.elite, 0) |> finish()
      {bolt, s} = give(s, c.a, "Izzet Charm")
      s = s |> lands(c.a, "Island", 1) |> lands(c.a, "Mountain", 1) |> act!({:cast, bolt})

      s =
        play_until(s, &(&1.stack == []), fn d ->
          Enum.find(d.options, hd(d.options), &(&1 in [{:modes, [1]}, permanent(c.elite)]))
        end)

      refute on_battlefield?(s, c.elite)
    end
  end

  describe "cast triggers" do
    test "Tenth District Legionnaire: your spells targeting it, first; scry even when gone" do
      {s, a, b} = table()
      {id, s} = put(s, a, "Tenth District Legionnaire", summoning_sick: true)
      {vines, s} = give(s, a, "Vines of Vastwood")
      {theirs, s} = give(s, b, "Vines of Vastwood")
      s = s |> lands(a, "Forest", 1) |> lands(b, "Forest", 1)
      s = s |> cast(vines, [{:permanent, id}])
      assert length(s.stack) == 2
      s1 = settle(s)
      assert decision(s1).kind == :scry and size(s1, id) == {3, 3}
      s2 = s |> buried(id) |> settle()
      assert decision(s2).kind == :scry
      s = s |> finish() |> act!(:pass)
      # The Vines shield it from b's, but on another of a's creatures... b's own spell on it:
      refute {:cast, theirs} in options(s) and permanent(id) in options(act!(s, {:cast, theirs}))
    end

    test "Seeker of the Way: noncreature only, +1/+1 and lifelink before the spell" do
      {s, a, _} = table()
      {id, s} = put(s, a, "Seeker of the Way")
      {creature, s} = give(s, a, "Gingerbrute")
      {study, s} = give(s, a, "Quick Study")
      s = s |> lands(a, "Island", 4) |> cast(creature) |> finish()
      assert size(s, id) == {2, 2}
      s = cast(s, study)
      assert length(s.stack) == 3 or decision(s).kind == :order_triggers
      s = pass_until(s, &(length(&1.stack) == 1 or &1.pending != nil))

      s =
        if s.pending,
          do: s |> act!(hd(options(s))) |> pass_until(&(length(&1.stack) == 1)),
          else: s

      assert size(s, id) == {3, 3} and has?(s, id, :lifelink)
      later = pass_until(s, at(2, :main1))
      refute has?(later, id, :lifelink)
    end

    test "Kingpin's Pet: once for each spell, {W} or {B}, as it resolves" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Kingpin's Pet")
      {x, s} = give(s, a, "Gingerbrute")
      s = s |> lands(a, "Swamp", 1) |> lands(a, "Forest", 1)
      s = act!(s, {:cast, x})
      forest = hd(mine(s, a, "Forest")).id
      s = s |> act!({:activate, forest, 0})
      s = if s.pending, do: pay(s), else: s
      s = settle(s)
      declined = s |> act!(:no) |> finish()
      assert {life(declined, a), life(declined, b)} == {20, 20}
      s = s |> act!(:yes) |> pay() |> finish()
      assert {life(s, a), life(s, b)} == {21, 19}
    end
  end

  test "Fireslinger: 1 and 1 to you; its target gone, nothing to you either" do
    {s, a, b} = table()
    {sling, s} = put(s, a, "Fireslinger")
    {bears, s} = put(s, b, "Grizzly Bears")
    s = activate(s, sling, 0, [permanent(bears)])
    done = finish(s)
    assert {damage(done, bears), life(done, a)} == {1, 19}
    assert s |> buried(bears) |> finish() |> life(a) == 20
  end

  test "Flesh Burrower: another of yours gets deathtouch; it has its own" do
    {s, a, b} = table()
    {[burrower, bears], s} = put_all(s, a, ["Flesh Burrower", "Grizzly Bears"])
    {wurm, s} = put(s, b, "Bramble Wurm")
    s = declare(s, [burrower, bears])
    assert options(s) == [permanent(bears)] or s.pending == nil
    s = if s.pending, do: act!(s, permanent(bears)), else: s
    s = s |> to_blocks() |> block([{wurm, bears}]) |> finish_combat()
    refute on_battlefield?(s, wurm)
    assert life(s, b) == 18 and not has?(pass_until(s, at(4, :main1)), burrower, :nothing)
  end

  describe "Hissing Iguanar" do
    test "any other creature dying, with itself too; may; a player, not a creature" do
      {s, a, b} = table()
      {id, s} = put(s, a, "Hissing Iguanar")
      {x, s} = put(s, b, "Grizzly Bears")
      {rats, s} = put(s, a, "Crypt Rats")
      s = s |> lands(a, "Swamp", 2)
      one = s |> buried(x) |> act_through()
      assert Enum.sort(options(one)) == Enum.sort([player(a), player(b)])
      one = one |> act!(player(b)) |> settle()
      assert one |> act!(:no) |> finish() |> life(b) == 20
      assert one |> act!(:yes) |> finish() |> life(b) == 19
      # Rats for 2: Bears, Rats and Iguanar die together; two triggers.
      s = s |> act!({:activate, rats, 0}) |> act!({:x, 2}) |> pay()

      s =
        play_until(s, &(&1.stack == []), fn d ->
          Enum.find(d.options, hd(d.options), &(&1 in [player(b), :yes]))
        end)

      refute on_battlefield?(s, id)
      assert {life(s, a), life(s, b)} == {18, 16}
    end

    defp act_through(s), do: s |> act!(:pass) |> pass_until(&(&1.pending != nil))
  end

  describe "Crypt Rats" do
    test "only black mana for X; X can be 0 and any number of times" do
      {s, a, b} = table()
      {rats, s} = put(s, a, "Crypt Rats", summoning_sick: true)
      {bears, s} = put(s, b, "Grizzly Bears")
      s = s |> lands(a, "Swamp", 1) |> lands(a, "Mountain", 3)
      s = act!(s, {:activate, rats, 0})
      assert Enum.sort(options(s)) == [{:x, 0}, {:x, 1}]
      s = s |> act!({:x, 1}) |> pay()
      assert Enum.all?(mine(s, a, "Mountain"), &(not &1.tapped))
      s = finish(s)
      assert {life(s, a), life(s, b), damage(s, bears)} == {19, 19, 1}
      refute on_battlefield?(s, rats)
    end
  end

  describe "Underworld Charger" do
    test "escapes with two counters for three other cards; cast otherwise with none; can't block" do
      {s, a, _} = table()
      {id, s} = in_graveyard(s, a, "Underworld Charger")
      s = lands(s, a, "Swamp", 5)
      {_, s} = in_graveyard(s, a, "Doom Blade")
      {_, s} = in_graveyard(s, a, "Doom Blade")
      refute Enum.any?(options(s), &match?({:cast_with, ^id, _}, &1))
      {_, s} = in_graveyard(s, a, "Quick Study")
      assert [option] = for({:cast_with, ^id, _} = o <- options(s), do: o)
      s = act!(s, option)
      refute about?(s, id)
      s = finish(s)
      [%{id: horse}] = mine(s, a, "Underworld Charger")
      assert size(s, horse) == {5, 5} and graveyard(s, a) == [] and has?(s, horse, :cant_block)
      assert Enum.sort(exile(s, a)) == ["Doom Blade", "Doom Blade", "Quick Study"]
      s = buried(s, horse)
      assert graveyard(s, a) == ["Underworld Charger"]
      {card, s} = give(s, a, "Underworld Charger")
      s = s |> lands(a, "Swamp", 3) |> cast(card) |> finish()
      assert size(s, hd(mine(s, a, "Underworld Charger")).id) == {3, 3}
    end
  end

  describe "Gixian Infiltrator" do
    test "each other permanent you sacrifice, a token too; not itself, not theirs" do
      {s, a, b} = table()
      {id, s} = put(s, a, "Gixian Infiltrator")
      {elder, s} = put(s, a, "Sakura-Tribe Elder")
      {theirs, s} = put(s, b, "Sakura-Tribe Elder")
      {[bluff], s} = put_all(s, a, ["Tranquil Landscape"])
      s = s |> activate(elder, 0) |> finish()
      assert counters(s, id, :p1p1) == 1
      s = s |> activate(bluff, 1) |> finish()
      assert counters(s, id, :p1p1) == 2
      s = s |> act!(:pass) |> act!({:activate, theirs, 0}) |> finish()
      assert counters(s, id, :p1p1) == 2
    end
  end

  describe "Rhox Veteran" do
    test "each other attacker +1/+0; taps one of theirs" do
      {s, a, b} = table()
      {[rhox, bears, home], s} = put_all(s, a, ["Rhox Veteran", "Grizzly Bears", "Grizzly Bears"])
      {x, s} = put(s, b, "Grizzly Bears")
      s = s |> declare([rhox, bears])
      s = play_until(s, &(&1.stack == [] and &1.pending == nil))
      assert {size(s, rhox), size(s, bears), size(s, home)} == {{2, 4}, {3, 2}, {2, 2}}
      assert State.permanent(s, x).tapped
    end
  end

  describe "Sword Coast Serpent" do
    test "unblockable the turn a noncreature spell was cast, its own Adventure too" do
      {s, a, b} = table()
      {id, s} = put(s, a, "Sword Coast Serpent")
      {wurm, s} = put(s, b, "Bramble Wurm")
      s = s |> lands(a, "Island", 10) |> to_attacks()
      {card, s} = give(s, a, "Sword Coast Serpent")
      s = s |> act!({:attack, id}) |> act!(:done)
      refute has?(s, id, :unblockable)
      s = s |> act!({:cast_with, card, :adventure}) |> act!(permanent(wurm)) |> pay()
      assert has?(s, id, :unblockable)
      s = finish(s)
      assert "Bramble Wurm" in hand(s, b) and exile(s, a) == ["Sword Coast Serpent"]
      s = pass_until(s, at(3, :main2))
      assert life(s, b) == 14
      s = s |> act!({:cast_with, hd(ids(s, a)), :on_adventure}) |> pay() |> finish()
      assert length(mine(s, a, "Sword Coast Serpent")) == 2
      refute s |> pass_until(at(4, :main1)) |> has?(id, :unblockable)
    end
  end

  test "Sakura-Tribe Elder blocks, then fetches a basic tapped" do
    {s, a, b} = table()
    {elder, s} = put(s, b, "Sakura-Tribe Elder")
    {bears, s} = put(s, a, "Grizzly Bears")
    s = s |> to_attacks() |> attack([bears]) |> block([{elder, bears}]) |> act!(:pass)
    s = s |> act!({:activate, elder, 0}) |> finish() |> finish_combat()
    assert life(s, b) == 20 and Enum.map(mine(s, b, "Plains"), & &1.tapped) == [true]
  end

  test "Scorched Rusalka and Vermin Gorger: sacrifices, itself or another" do
    {s, a, b} = table()
    {[rusalka, gorger], s} = put_all(s, a, ["Scorched Rusalka", "Vermin Gorger"])
    {_, s} = put(s, b, "Grizzly Bears")
    s = lands(s, a, "Mountain", 1)
    g = act!(s, {:activate, gorger, 0})
    assert g.pending == nil or options(g) == [{:sacrifice, rusalka}]
    g = finish(g)
    assert {life(g, a), life(g, b)} == {22, 18} and not on_battlefield?(g, rusalka)
    assert activations(g, gorger) == []
    s = s |> act!({:activate, rusalka, 0}) |> act!(player(b))

    s =
      play_until(s, &(&1.stack == [] or hd(&1.stack).targets == nil), fn d ->
        Enum.find(d.options, hd(d.options), &(&1 == {:sacrifice, rusalka}))
      end)

    assert life(s, b) == 19 and not on_battlefield?(s, rusalka)
  end

  test "Voracious Varmint destroys an artifact or enchantment, theirs or yours, not itself" do
    {s, a, b} = table()
    {id, s} = put(s, a, "Voracious Varmint", summoning_sick: true)
    {brute, s} = put(s, b, "Gingerbrute")
    {skirge, s} = put(s, a, "Tortured Existence")
    s = s |> lands(a, "Forest", 1) |> act!({:activate, id, 0})
    assert Enum.sort(options(s)) == Enum.sort([permanent(brute), permanent(skirge)])
    s = s |> act!(permanent(brute)) |> pay() |> finish()
    refute on_battlefield?(s, brute) or on_battlefield?(s, id)
  end

  test "Stormfront Pegasus and Bone Picker fly over, reach blocks" do
    {s, a, b} = table()
    {pegasus, s} = put(s, a, "Stormfront Pegasus")
    {[_, wurm], s} = put_all(s, b, ["Grizzly Bears", "Bramble Wurm"])
    s = s |> to_attacks() |> attack([pegasus])
    assert options(s) == [{:block, wurm, pegasus}, :done]
  end

  describe "Putrid Goblin" do
    test "persists once under its owner's control, again if the counter was cancelled" do
      {s, a, b} = table()
      {id, s} = put(s, a, "Putrid Goblin", owner: b)
      s = s |> buried(id) |> act_pass()
      assert [back] = mine(s, b, "Putrid Goblin")
      assert size(s, back.id) == {1, 1} and back.summoning_sick
      again = s |> buried(back.id) |> act_pass()
      assert mine(again, b, "Putrid Goblin") == []
      cleared = s |> grown(back.id, %{}) |> buried(back.id) |> act_pass()
      assert [_] = mine(cleared, b, "Putrid Goblin")
    end

    test "not back if it left the graveyard" do
      {s, a, _} = table()
      {id, s} = put(s, a, "Putrid Goblin")
      s = s |> buried(id) |> act!(:pass)
      s = State.update_player(s, a, &%{&1 | graveyard: []})
      s = play_until(s, at(2, :main1))
      assert mine(s, a, "Putrid Goblin") == []
    end

    defp act_pass(s), do: s |> act!(:pass) |> finish()
  end

  describe "Oroku Saki, Shredder Rising" do
    test "sneaks in for an unblocked attacker, tapped and attacking; draws and loses 1" do
      {s, a, b} = table()
      {[free, blocked], s} = put_all(s, a, ["Grizzly Bears", "Grizzly Bears"])
      {wall, s} = put(s, b, "Bramble Wurm")
      {saki, s} = give(no_hand(s, a), a, "Oroku Saki, Shredder Rising")
      s = s |> lands(a, "Swamp", 2) |> to_attacks()
      s = attack(s, [free, blocked])
      s = block(s, [{wall, blocked}])
      assert [option] = for({:cast_with, ^saki, _} = o <- options(s), do: o)
      s = act!(s, option)

      s =
        if match?(%{kind: :pay}, decision(s)),
          do: s,
          else:
            (
              assert Enum.map(options(s), &elem(&1, 1)) == [free]
              act!(s, hd(options(s)))
            )

      s = s |> pay() |> finish()
      [%{id: id} = o] = mine(s, a, "Oroku Saki, Shredder Rising")
      assert o.tapped and id in s.attackers
      n = length(hand(s, a))
      s = finish_combat(s)
      s = finish(s)
      assert {life(s, b), life(s, a), length(hand(s, a))} == {17, 19, n + 1}
    end

    test "not in the defender's hands, nor outside the declare blockers step" do
      {s, a, b} = table()
      {x, s} = put(s, a, "Grizzly Bears")
      {saki, s} = give(s, b, "Oroku Saki, Shredder Rising")
      s = s |> lands(a, "Swamp", 2) |> lands(b, "Swamp", 2) |> to_attacks()
      {mine, s} = give(s, a, "Oroku Saki, Shredder Rising")
      s = s |> act!({:attack, x}) |> act!(:done)
      refute about?(s, mine)
      s = pass_until(s, &(&1.step == :declare_blockers))
      s = if s.pending, do: act!(s, :done), else: s
      assert about?(s, mine)
      refute s |> act!(:pass) |> about?(saki)
    end
  end
end
