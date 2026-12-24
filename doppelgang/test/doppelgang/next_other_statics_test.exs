defmodule Doppelgang.NextOtherStaticsTest do
  # What permanents say about the game: how others enter, what spells are, who may do what.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp perm(id), do: {:permanent, id}
  defp the(s, p, name), do: hd(mine(s, p, name)).id
  defp tapped?(s, id), do: State.permanent(s, id).tapped
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp mana_needed(s), do: decision(s).context.cost

  describe "how permanents enter" do
    test "Root Maze: artifacts and lands enter tapped, whoever's; The Wandering Minstrel: yours don't" do
      {s, a, b} = table()
      {_, s} = put(s, b, "Root Maze")
      {land, s} = give(s, a, "Forest")
      played = act!(s, {:play_land, land})
      assert tapped?(played, the(played, a, "Forest"))

      {_, s} = put(s, a, "The Wandering Minstrel")
      played = act!(s, {:play_land, land})
      refute tapped?(played, the(played, a, "Forest"))

      {tapland, s} = give(s, a, "Field of the Dead")
      played = act!(s, {:play_land, tapland})
      refute tapped?(played, the(played, a, "Field of the Dead"))
    end

    test "Eddymurk Crab enters tapped only if it's not your turn; Tonberry with a stun counter" do
      {s, a, b} = table()
      {s, _} = {rich(s, a, 3), nil}
      s = rich(s, b, 3)
      {crab, s} = give(s, a, "Eddymurk Crab")
      s1 = s |> cast(crab) |> resolve()
      refute tapped?(s1, the(s1, a, "Eddymurk Crab"))

      {crab, s} = give(s, b, "Eddymurk Crab")
      s = act!(s, :pass)
      s2 = s |> cast(crab) |> act!(:pass) |> act!(:pass)
      assert tapped?(s2, the(s2, b, "Eddymurk Crab"))

      {s, a, _} = table()
      s = rich(s, a)
      {t, s} = give(s, a, "Tonberry")
      s = s |> cast(t) |> resolve()
      t = the(s, a, "Tonberry")
      assert tapped?(s, t)
      assert counters(s, t, :stun) == 1
    end

    test "Grimdancer: two different counters, its controller's choice" do
      {s, a, _} = table()
      s = rich(s, a)
      {g, s} = give(s, a, "Grimdancer")
      s = s |> cast(g) |> resolve()
      assert %{kind: :enter_with, options: options} = decision(s)
      assert length(options) == 3
      s = act!(s, {:enter_with, [{:counter, :menace}, {:counter, :lifelink}]})
      g = the(s, a, "Grimdancer")
      assert has?(s, g, :menace) and has?(s, g, :lifelink)
      refute has?(s, g, :deathtouch)
    end

    test "Rhythm of the Wild: riot for nontoken creatures, a counter or haste" do
      {s, a, _} = table()
      s = rich(s, a)
      {_, s} = put(s, a, "Rhythm of the Wild")
      {bear, s} = give(s, a, "Grizzly Bears")
      s = s |> cast(bear) |> resolve()
      assert decision(s).kind == :enter_with

      big = act!(s, {:enter_with, [{:counter, :p1p1}]})
      assert size(big, the(big, a, "Grizzly Bears")) == {3, 3}

      fast = act!(s, {:enter_with, [{:keyword, :haste}]})
      bear = the(fast, a, "Grizzly Bears")
      assert has?(fast, bear, :haste)
      # For good, not until end of turn.
      later = pass_until(fast, at(3, :main1))
      assert has?(later, bear, :haste)
    end

    test "Karn, Argent Defender: creatures and artifacts entering trigger nothing" do
      for {karn?, drawn} <- [{false, 1}, {true, 0}] do
        {s, a, b} = table()
        s = rich(s, a)
        s = if karn?, do: s |> put(b, "Karn, Argent Defender") |> elem(1), else: s
        {_, s} = put(s, a, "Tribute to the World Tree")
        {bear, s} = give(s, a, "Grizzly Bears")
        {elf, s} = give(s, a, "Elvish Visionary")
        before = length(hand(s, a))
        s = s |> cast(elf) |> finish() |> cast(bear) |> finish()
        assert length(hand(s, a)) == before - 2 + drawn
        # Of power 2: two counters.
        assert counters(s, the(s, a, "Grizzly Bears"), :p1p1) == 2 * drawn
      end
    end

    test "Dauntless Bodyguard protects the creature chosen as it entered" do
      {s, a, _} = table()
      s = rich(s, a)
      {one, s} = put(s, a, "Grizzly Bears")
      {two, s} = put(s, a, "Grizzly Bears")
      {guard, s} = give(s, a, "Dauntless Bodyguard")
      s = s |> cast(guard) |> resolve()
      assert %{kind: :choose_permanent, options: options} = decision(s)
      assert Enum.sort(options) == Enum.sort([{:choose, one}, {:choose, two}])
      s = act!(s, {:choose, two})
      s = s |> activate(the(s, a, "Dauntless Bodyguard"), 0) |> resolve()
      assert has?(s, two, :indestructible)
      refute has?(s, one, :indestructible)
    end

    test "Umori, the Collector: spells of the type chosen cost less" do
      {s, a, _} = table()
      s = rich(s, a)
      {umori, s} = give(s, a, "Umori, the Collector")
      s = s |> cast(umori) |> resolve()
      assert decision(s).kind == :card_type
      s = act!(s, {:card_type, :artifact})
      {purse, s} = give(s, a, "Noble's Purse")
      assert s |> act!({:cast, purse}) |> mana_needed() == [1]
      {bear, s} = give(s, a, "Grizzly Bears")
      assert s |> act!({:cast, bear}) |> mana_needed() == [1, :G]
    end
  end

  describe "what spells are and cost" do
    test "creature spells you control can't be countered" do
      {s, a, b} = table()
      s = rich(s, a)
      s = lands(s, b, "Island", 6)
      {_, s} = put(s, a, "Surrak Dragonclaw")
      {bear, s} = give(s, a, "Grizzly Bears")
      {counter, s} = give(s, b, "Counterspell")
      s = cast(s, bear)
      [%{id: spell}] = s.stack
      s = s |> act!(:pass) |> cast(counter, [{:spell, spell}]) |> resolve()
      assert length(mine(s, a, "Grizzly Bears")) == 1

      {bolt, s} = give(s, a, "Lightning Bolt")
      {counter, s} = give(s, b, "Counterspell")
      s = cast(s, bolt, [{:player, b}])
      [%{id: spell}] = s.stack
      s = s |> act!(:pass) |> cast(counter, [{:spell, spell}]) |> resolve()
      assert life(s, b) == 20
    end

    test "Samut, Tyrant of Naktamun: nobody answers an instant or sorcery" do
      {s, a, b} = table()
      s = rich(s, a)
      s = rich(s, b)
      {_, s} = put(s, a, "Samut, Tyrant of Naktamun")
      {bolt, s} = give(s, a, "Lightning Bolt")
      {mine, s} = give(s, b, "Lightning Bolt")
      s = s |> cast(bolt, [{:player, b}]) |> act!(:pass)
      refute {:cast, mine} in options(s)
      {bear, s} = give(s |> resolve(), a, "Grizzly Bears")
      s = s |> cast(bear) |> act!(:pass)
      assert {:cast, mine} in options(s)
    end

    test "costs less: noncreature, Aura and Equipment, white; Bard Class takes only {R}{G}" do
      {s, a, _} = table()
      s = rich(s, a)
      {_, s} = put(s, a, "Danitha Capashen, Paragon")
      {bone, s} = give(s, a, "Bonesplitter")
      # {1}, less {1}: nothing to pay.
      assert s |> act!({:cast, bone}) |> decision() |> Map.get(:kind) != :pay
      {purse, s} = give(s, a, "Noble's Purse")
      assert s |> act!({:cast, purse}) |> mana_needed() == [2]

      {s, a, _} = table()
      s = rich(s, a)
      {bard, s} = put(s, a, "Bard Class")
      {surrak, s} = give(s, a, "Surrak Dragonclaw")

      assert s |> act!({:cast, surrak}) |> mana_needed() |> Enum.sort() ==
               Enum.sort([2, :G, :U, :R])

      s = State.update_permanent(s, bard, &%{&1 | class_level: 2})
      assert s |> act!({:cast, surrak}) |> mana_needed() |> Enum.sort() == Enum.sort([2, :U])
      # And it enters with one more +1/+1 counter.
      s = s |> cast(surrak) |> resolve()
      assert size(s, the(s, a, "Surrak Dragonclaw")) == {7, 7}
      {bear, s} = give(s, a, "Grizzly Bears")
      s = s |> cast(bear) |> resolve()
      assert size(s, the(s, a, "Grizzly Bears")) == {2, 2}
    end
  end

  describe "control" do
    test "Control Magic: its controller's until it leaves" do
      {s, a, b} = table()
      s = rich(s, a)
      {bear, s} = put(s, b, "Grizzly Bears")
      {magic, s} = give(s, a, "Control Magic")
      s = s |> cast(magic, [perm(bear)]) |> resolve()
      assert State.permanent(s, bear).controller == a
      assert State.permanent(s, bear).summoning_sick

      {_, s} =
        State.leave_battlefield(s, State.permanent(s, the(s, a, "Control Magic")), :graveyard)

      assert State.permanent(s, bear).controller == b
    end

    test "a later effect takes it from the Aura's controller for its time" do
      {s, a, b} = table()
      s = rich(s, a)
      {bear, s} = put(s, a, "Grizzly Bears")
      {_, s} = put(s, b, "Control Magic", attached_to: bear)
      s = State.host_control(s)
      assert State.permanent(s, bear).controller == b
      {act, s} = give(s, a, "Involuntary Employment")
      s = s |> cast(act, [perm(bear)]) |> resolve()
      assert State.permanent(s, bear).controller == a
      s = pass_until(s, at(2, :main1))
      assert State.permanent(s, bear).controller == b
    end
  end

  describe "combat" do
    test "Goblin Rabblemaster: the other Goblins have to attack" do
      {s, a, _} = start()
      {_, s} = put(s, a, "Goblin Rabblemaster")
      {goblin, s} = put(s, a, "Raging Goblin")
      {bear, s} = put(s, a, "Grizzly Bears")
      s = to_attacks(s)
      declared = decision(s).context.declared
      assert goblin in declared
      refute bear in declared
    end

    test "Zurgo Bellstriker can't block the strong; Tetsuko's small creatures can't be blocked" do
      {s, a, b} = start()
      {zurgo, s} = put(s, b, "Zurgo Bellstriker")
      {bear, s} = put(s, a, "Grizzly Bears")
      {goblin, s} = put(s, a, "Raging Goblin")
      s = to_attacks(s)
      s = attack(s, [bear, goblin])
      assert {:block, zurgo, goblin} in options(s)
      refute {:block, zurgo, bear} in options(s)

      {s, a, b} = start()
      {_, s} = put(s, b, "Grizzly Bears")
      {_, s} = put(s, a, "Tetsuko Umezawa, Fugitive")
      {elf, s} = put(s, a, "Llanowar Elves")
      {bear, s} = put(s, a, "Grizzly Bears")
      assert has?(s, elf, :unblockable)
      refute has?(s, bear, :unblockable)
    end

    test "Meltstrider's Resolve: at most one blocker" do
      {s, a, b} = start()
      {bear, s} = put(s, a, "Grizzly Bears")
      {_, s} = put(s, a, "Meltstrider's Resolve", attached_to: bear)
      {one, s} = put(s, b, "Grizzly Bears")
      {two, s} = put(s, b, "Grizzly Bears")
      s = s |> to_attacks() |> attack([bear])
      s = act!(s, {:block, one, bear})
      refute {:block, two, bear} in options(s)
    end

    test "Yuriko, Blade of the Mighty: in combat nobody casts anything" do
      {s, a, b} = start()
      s = State.update_player(s, b, &%{&1 | hand: []})
      s = rich(s, b)
      {_, s} = put(s, a, "Yuriko, Blade of the Mighty")
      {bear, s} = put(s, a, "Grizzly Bears")
      {bolt, s} = give(s, b, "Lightning Bolt")
      s = to_attacks(s)
      s = s |> act!({:attack, bear}) |> act!(:done)
      s = pass_until(s, &(&1.priority == b))
      refute {:cast, bolt} in options(s)
      # Its ability: the creature attacking a player alone has double strike.
      s = pass_until(s, &(&1.step == :declare_blockers and &1.stack == []))
      assert has?(s, bear, :double_strike)
      s = pass_until(s, &(&1.step == :main2 and &1.priority == b))
      assert {:cast, bolt} in options(s)
    end

    test "Breaker of Creation: hexproof from coloured sources only" do
      {s, a, b} = table()
      s = rich(s, a)
      {it, s} = put(s, b, "Breaker of Creation")
      {bolt, s} = give(s, a, "Lightning Bolt")
      s = act!(s, {:cast, bolt})
      refute {:target, perm(it)} in options(s)
      assert {:target, {:player, b}} in options(s)
    end
  end

  describe "statics by requirement" do
    test "Murkfiend Liege: green and blue creatures, both for one that's both, and untapping" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Murkfiend Liege")
      {bear, s} = put(s, a, "Grizzly Bears", tapped: true)
      {goblin, s} = put(s, a, "Raging Goblin", tapped: true)
      assert size(s, bear) == {3, 3}
      assert size(s, goblin) == {1, 1}
      s = pass_until(s, at(2, :upkeep))
      refute tapped?(s, bear)
      assert tapped?(s, goblin)
    end

    test "Hero of the Dunes, Kaheera and Gallia" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Hero of the Dunes")
      {bear, s} = put(s, a, "Grizzly Bears")
      {theirs, s} = put(s, b, "Grizzly Bears")
      {big, s} = put(s, a, "Ghalta, Primal Hunger")
      assert size(s, bear) == {3, 2}
      assert size(s, theirs) == {2, 2}
      assert size(s, big) == {12, 12}

      {_, s} = put(s, a, "Kaheera, the Orphanguard")
      assert size(s, big) == {13, 13}
      assert has?(s, big, :vigilance)
      assert size(s, bear) == {3, 2}

      {_, s} = put(s, a, "Gallia, the Merrymaker")
      refute has?(s, bear, :haste)
      s = State.update_permanent(s, bear, &%{&1 | counters: %{p1p1: 1}})
      assert has?(s, bear, :haste)
    end

    test "A Realm Reborn: every other permanent taps for mana" do
      {s, a, _} = table()
      {realm, s} = put(s, a, "A Realm Reborn")
      {bear, s} = put(s, a, "Grizzly Bears")
      assert Enum.any?(options(s), &match?({:activate, ^bear, _}, &1))
      refute Enum.any?(options(s), &match?({:activate, ^realm, _}, &1))
    end

    test "Purphoros is a creature only with devotion five" do
      {s, a, _} = table()
      {god, s} = put(s, a, "Purphoros, God of the Forge")
      refute Characteristics.creature?(s, State.permanent(s, god))
      assert :enchantment in Characteristics.types(s, State.permanent(s, god))
      {_, s} = put(s, a, "Goblin Rabblemaster")
      {_, s} = put(s, a, "Rite of the Raging Storm")
      refute Characteristics.creature?(s, State.permanent(s, god))
      {_, s} = put(s, a, "Terrapact Intimidator")
      assert Characteristics.creature?(s, State.permanent(s, god))
      assert size(s, god) == {6, 5}
    end
  end

  describe "a player's own rules" do
    test "The Lunar Whale: once it has attacked, the top card may be played" do
      {s, a, _} = start()
      {whale, s} = put(s, a, "The Lunar Whale")
      {bear, s} = put(s, a, "Grizzly Bears")
      s = s |> pass_until(at(3, :main1)) |> rich(a)
      {top, s} = on_top(s, a, "Prompto Argentum")
      top? = &(is_tuple(&1) and top in Tuple.to_list(&1))
      refute Enum.any?(options(s), top?)
      crew = Enum.find(options(s), &match?({:activate, ^whale, _}, &1))
      s = s |> act!(crew) |> act!({:tap, bear}) |> resolve()
      s = pass_until(s, &(&1.step == :declare_attackers and &1.pending != nil))
      s = s |> attack([whale]) |> pass_until(at(3, :main2))
      assert Enum.any?(options(s), top?)
    end

    test "Necrodominance: no draw, five cards, and what would go to the graveyard is exiled" do
      {s, a, _} = start()
      s = rich(s, a)
      {_, s} = put(s, a, "Necrodominance")
      {bolt, s} = give(s, a, "Lightning Bolt")
      s = pass_until(s, at(1, :main1))
      s = s |> cast(bolt, [{:player, a}]) |> resolve()
      assert "Lightning Bolt" in exiled(s, a)
      assert graveyard(s, a) == []

      # Its end step: any amount of life, and that many cards.
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :pay_life_amount))
      before = length(hand(s, a))
      s = s |> act!({:life, 3}) |> resolve()
      assert life(s, a) == 14
      assert length(hand(s, a)) == before + 3
      s = pass_until(s, at(2, :upkeep))
      assert length(hand(s, a)) == 5
      s = pass_until(s, at(3, :main1))
      assert length(hand(s, a)) == 5
    end

    test "Azusa: three lands a turn" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Azusa, Lost but Seeking")
      {[l1, l2, l3, l4], s} = Enum.map_reduce(1..4, s, fn _, s -> give(s, a, "Forest") end)
      s = s |> act!({:play_land, l1}) |> act!({:play_land, l2}) |> act!({:play_land, l3})
      refute {:play_land, l4} in options(s)
    end

    test "The Darkness Crystal: their creatures are exiled and it gains life; not yours" do
      if Doppelgang.Card.known?("The Darkness Crystal") do
        {s, a, b} = table()
        s = rich(s, a)
        {_, s} = put(s, a, "The Darkness Crystal")
        {theirs, s} = put(s, b, "Grizzly Bears")
        {mine, s} = put(s, a, "Grizzly Bears")
        {bolt, s} = give(s, a, "Lightning Bolt")
        {again, s} = give(s, a, "Lightning Bolt")
        s = s |> cast(bolt, [perm(theirs)]) |> resolve()
        assert exiled(s, b) == ["Grizzly Bears"]
        assert life(s, a) == 22
        s = s |> cast(again, [perm(mine)]) |> resolve()
        assert "Grizzly Bears" in graveyard(s, a)
        assert life(s, a) == 22
      end
    end

    test "The Earth Crystal doubles +1/+1 counters; The Wind Crystal life" do
      {s, a, _} = table()
      s = rich(s, a)
      {_, s} = put(s, a, "The Earth Crystal")
      {_, s} = put(s, a, "The Wind Crystal")
      {bear, s} = put(s, a, "Grizzly Bears")
      s = State.add_counters(s, bear, :p1p1, 1, a)
      assert counters(s, bear, :p1p1) == 2
      s = Doppelgang.Events.apply(s, {:gain_life, a, 3})
      assert life(s, a) == 26
    end

    test "Kinnan: one more mana of a type the permanent made" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Kinnan, Bonder Prodigy")
      {elf, s} = put(s, a, "Llanowar Elves")
      s = lands(s, a, "Forest", 1)
      s = act!(s, {:activate, elf, 0})
      assert State.player(s, a).mana == %{G: 2}
      s = act!(s, {:activate, the(s, a, "Forest"), 0})
      assert State.player(s, a).mana == %{G: 3}
    end

    test "Vayne's Treachery: a kicker that isn't mana kicks the spell" do
      {s, a, b} = table()
      s = rich(s, a)
      {big, s} = put(s, b, "Surrak Dragonclaw")
      {fodder, s} = put(s, a, "Grizzly Bears")
      {v, s} = give(s, a, "Vayne's Treachery")
      s = act!(s, {:cast, v})
      assert [{:additional, 0}, {:additional, 1}] = options(s)

      kicked = s |> act!({:additional, 0}) |> act!({:target, perm(big)})
      kicked = kicked |> act!({:sacrifice, fodder}) |> pay()
      assert hd(kicked.stack).kicked
      refute on_battlefield?(resolve(kicked), big)

      plain = s |> act!({:additional, 1}) |> act!({:target, perm(big)}) |> pay() |> resolve()
      assert size(plain, big) == {4, 4}
    end

    test "Emrakul's ward: three permanents" do
      if Doppelgang.Card.known?("Emrakul, the Exigent Doom") do
        {s, a, b} = table()
        s = rich(s, a)
        {emrakul, s} = put(s, b, "Emrakul, the Exigent Doom")
        {swords, s} = give(s, a, "Swords to Plowshares")
        s = s |> cast(swords, [perm(emrakul)]) |> act!(:pass) |> act!(:pass)
        assert decision(s).kind == :may
        assert s |> act!(:no) |> resolve() |> on_battlefield?(emrakul)
        count = fn s -> Enum.count(s.battlefield, &(&1.controller == a)) end
        yes = s |> act!(:yes) |> finish()
        refute on_battlefield?(yes, emrakul)
        assert count.(yes) == count.(s) - 3
      end
    end
  end

  describe "Ruric Thar, Magecrusher" do
    test "hexproof until it deals combat damage" do
      {s, a, b} = start()
      {thar, s} = put(s, a, "Ruric Thar, Magecrusher")
      assert has?(s, thar, :hexproof)
      s = s |> to_attacks() |> attack([thar]) |> finish_combat()
      assert life(s, b) == 13
      refute has?(s, thar, :hexproof)
    end
  end
end
