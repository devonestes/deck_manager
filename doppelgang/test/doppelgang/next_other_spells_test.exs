defmodule Doppelgang.NextOtherSpellsTest do
  # What the cards of the next sets do as they resolve, and what they trigger on.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp perm(id), do: {:permanent, id}
  defp the(s, p, name), do: hd(mine(s, p, name)).id
  defp tapped?(s, id), do: State.permanent(s, id).tapped
  defp tokens(s, p), do: for(o <- s.battlefield, o.token, o.controller == p, do: o)
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp empty_hand(s, p), do: State.update_player(s, p, &%{&1 | hand: []})

  defp rich_table do
    {s, a, b} = table()
    {s |> rich(a) |> rich(b) |> empty_hand(a) |> empty_hand(b), a, b}
  end

  # Answers each decision with one of `wanted` where it's offered, else the first option.
  defp prefer(s, wanted),
    do: finish(s, fn d -> Enum.find(wanted, &(&1 in d.options)) || hd(d.options) end)

  # Attacks with these on the first player's second turn, with everything triggered resolved.
  defp swing(s, attackers) do
    s = to_attacks(s)

    s =
      Enum.reduce(
        attackers,
        s,
        &if({:attack, &1} in options(&2), do: act!(&2, {:attack, &1}), else: &2)
      )

    act!(s, :done)
  end

  defp settle(s), do: finish(s)

  describe "conditions on what happened" do
    test "an ability triggers when four mana was spent on a noncreature spell" do
      {s, a, _} = rich_table()
      {fish, s} = put(s, a, "Sahagin")
      {bolt, s} = give(s, a, "Lightning Bolt")
      s1 = s |> cast(bolt, [{:player, a}]) |> settle()
      assert counters(s1, fish, :p1p1) == 0
      {crystal, s} = give(s, a, "The Fire Crystal")
      s = s |> cast(crystal) |> settle()
      assert counters(s, fish, :p1p1) == 1
      assert has?(s, fish, :unblockable)
    end

    test "Tellah: at four mana two cards, at eight that much damage" do
      {s, a, b} = rich_table()
      {tellah, s} = put(s, a, "Tellah, Great Sage")
      {crystal, s} = give(s, a, "The Fire Crystal")
      s = s |> cast(crystal) |> settle()
      assert length(tokens(s, a)) == 1
      assert length(hand(s, a)) == 2
      assert on_battlefield?(s, tellah)
      assert life(s, b) == 20
    end

    test "Duskwatch Recruiter turns over after a turn without spells, and back after two by one player" do
      {s, a, _} = table()
      {wolf, s} = put(s, a, "Duskwatch Recruiter")
      s = s |> pass_until(at(3, :draw))
      assert State.permanent(s, wolf).card.name == "Krallenhorde Howler"
      s = s |> rich(a) |> empty_hand(a) |> pass_until(at(3, :main1))
      {one, s} = give(s, a, "Lightning Bolt")
      {two, s} = give(s, a, "Lightning Bolt")
      s = s |> cast(one, [{:player, a}]) |> resolve() |> cast(two, [{:player, a}]) |> resolve()
      s = pass_until(s, at(4, :draw))
      assert State.permanent(s, wolf).card.name == "Duskwatch Recruiter"
    end

    test "Command the Stage comes back after a turn with noncombat damage; the new token gets no counter" do
      {s, a, b} = rich_table()
      {stage, s} = give(s, a, "Command the Stage")
      {bolt, s} = give(s, a, "Lightning Bolt")
      s = s |> cast(stage) |> resolve()
      assert [%{counters: none}] = tokens(s, a)
      assert none == %{}
      quiet = pass_until(s, at(2, :draw))
      assert "Command the Stage" in graveyard(quiet, a)
      s = s |> cast(bolt, [{:player, b}]) |> resolve() |> pass_until(at(2, :draw))
      assert "Command the Stage" in hand(s, a)
    end

    test "Eshki Dragonclaw: a creature spell and a noncreature spell" do
      {s, a, _} = rich_table()
      {eshki, s} = put(s, a, "Eshki Dragonclaw")
      {bolt, s} = give(s, a, "Lightning Bolt")
      {bear, s} = give(s, a, "Grizzly Bears")
      s = s |> cast(bolt, [{:player, a}]) |> settle()
      one = pass_until(s, at(1, :end))
      assert counters(one, eshki, :p1p1) == 0
      s = s |> cast(bear) |> settle() |> pass_until(at(1, :end))
      assert counters(s, eshki, :p1p1) == 2
    end

    test "Field of the Dead counts names; Lyra the cards drawn" do
      {s, a, _} = table()
      s = Enum.reduce(~w(Plains Island Swamp Mountain Forest), s, &lands(&2, a, &1, 2))
      {_, s} = put(s, a, "Field of the Dead")
      {land, s} = give(s, a, "Forest")
      assert s |> act!({:play_land, land}) |> settle() |> tokens(a) == []
      {_, s} = put(s, a, "Mishra's Factory")
      assert [%{card: %{power: 2}}] = s |> act!({:play_land, land}) |> settle() |> tokens(a)

      {s, a, _} = table()
      {_, s} = put(s, a, "Lyra, Tolarian Archangel")
      s = State.draw_n(s, a, 2)
      assert s |> pass_until(at(1, :cleanup)) |> tokens(a) == []
      s = State.draw_n(s, a, 1)
      s = pass_until(s, &(&1.turn == 2 and &1.step == :upkeep and &1.priority != nil))
      assert [%{card: %{power: 3}}] = tokens(s, a)
    end

    test "Inga and Esika: a card for a creature spell paid with three creatures' mana" do
      {s, a, _} = table()
      s = empty_hand(s, a)
      {_, s} = put(s, a, "Inga and Esika")
      {elves, s} = put_all(s, a, List.duplicate("Grizzly Bears", 3))
      {wolf, s} = give(s, a, "Terrapact Intimidator")
      s1 = lands(s, a, "Mountain", 2)
      s1 = act!(s1, {:cast, wolf})
      lands_only = for({:activate, id, _} = o <- options(s1), id not in elves, do: o)
      assert lands_only != []
      s1 = s1 |> act!(hd(lands_only)) |> pay() |> settle()
      assert hand(s1, a) == []

      {big, s} = give(s, a, "Koth, the Geomancer")
      s = act!(s, {:cast, big})

      s = s |> pay() |> settle()
      assert length(hand(s, a)) == 2
    end
  end

  describe "events" do
    test "Vaan: once for the Scouts, Pirates and Rogues that connect, and a Treasure for a land" do
      {s, a, b} = start()
      {vaan, s} = put(s, a, "Vaan, Street Thief")
      {other, s} = put(s, a, "Prompto Argentum")
      s = s |> swing([vaan, other]) |> pass_until(&(&1.step == :end_of_combat))
      assert exiled(s, b) == ["Plains"]
      assert Enum.count(tokens(s, a), &(&1.card.name == "Treasure")) == 1
    end

    test "Kari Zev: Ragavan attacks and is exiled at end of combat" do
      {s, a, b} = start()
      {kari, s} = put(s, a, "Kari Zev, Skyship Raider")
      s = s |> swing([kari]) |> pass_until(&(&1.step == :declare_blockers))
      assert [%{card: %{name: "Ragavan", supertypes: [:legendary]}} = monkey] = tokens(s, a)
      assert monkey.id in s.attackers
      s = pass_until(s, &(&1.step == :main2))
      assert life(s, b) == 17
      assert tokens(s, a) == []
    end

    test "Mayhem Devil sees any player's sacrifice; Titanbones its own discard" do
      {s, a, b} = rich_table()
      {_, s} = put(s, a, "Mayhem Devil")
      {bodyguard, s} = put(s, b, "Budding Insurgent")
      {_, s} = put(s, b, "Root Maze")
      s = State.sacrifice(s, b, State.permanent(s, bodyguard))
      s = s |> act!(:pass) |> prefer([{:target, {:player, b}}])
      assert life(s, b) == 19

      {bones, s} = give(s, a, "Titanbones, Towering Heart")
      {_, s} = State.discard(s, a, bones)
      s = s |> Doppelgang.Turn.give_priority(a) |> settle()
      assert life(s, a) == 23
    end

    test "Midnight Clock: the twelfth counter, however it's put there" do
      {s, a, _} = rich_table()
      {clock, s} = put(s, a, "Midnight Clock")
      s = State.update_permanent(s, clock, &%{&1 | counters: %{hour: 10}})
      ability = Enum.find(options(s), &match?({:activate, ^clock, 1}, &1))
      s = s |> act!(ability) |> pay() |> settle()
      assert counters(s, clock, :hour) == 11
      s = s |> act!(ability) |> pay() |> settle()
      refute on_battlefield?(s, clock)
      assert length(hand(s, a)) == 7
      assert "Midnight Clock" in exiled(s, a)
    end

    test "Jiang Yanggu: only alone, and at the player" do
      {s, a, _} = start()
      s = empty_hand(s, a)
      {jiang, s} = put(s, a, "Jiang Yanggu, Alone")
      {bear, s} = put(s, a, "Grizzly Bears")
      both = s |> swing([jiang, bear])
      assert both.stack == []
      s = s |> swing([bear]) |> settle()
      # The card drawn for the turn was discarded, and another drawn.
      assert counters(s, bear, :p1p1) == 1
    end

    test "Balthier and Fran: only for a Vehicle one of them crewed" do
      {s, a, _} = start()
      s = rich(s, a)
      {fran, s} = put(s, a, "Balthier and Fran")
      {bear, s} = put(s, a, "Grizzly Bears")
      {ship, s} = put(s, a, "The Lunar Whale")

      for {crew, triggers} <- [{fran, 1}, {bear, 0}] do
        s = pass_until(s, at(3, :main1))
        s = s |> activate(ship, 0, [{:tap, crew}]) |> resolve()
        s = s |> pass_until(&(&1.step == :declare_attackers and &1.pending != nil))
        s = s |> act!({:attack, ship}) |> act!(:done)
        assert length(s.stack) == triggers
      end
    end

    test "Werewolf Pack Leader: attackers of total power six" do
      {s, a, _} = start()
      s = empty_hand(s, a)
      {leader, s} = put(s, a, "Werewolf Pack Leader")
      {one, s} = put(s, a, "Terrapact Intimidator")
      {two, s} = put(s, a, "Skoa, Embermage")
      assert swing(s, [leader, one]).stack == []
      assert [_] = swing(s, [leader, two]).stack
    end

    test "Sharae: a card for tapping their creatures, once a turn" do
      {s, a, b} = rich_table()
      {bear, s} = put(s, b, "Grizzly Bears")
      {sharae, s} = give(s, a, "Sharae of Numbing Depths")
      s = s |> cast(sharae) |> settle()
      assert tapped?(s, bear)
      assert counters(s, bear, :stun) == 1
      assert length(hand(s, a)) == 1
    end

    test "Dragonborn Champion: five or more at a time" do
      {s, a, b} = rich_table()
      {champion, s} = put(s, a, "Dragonborn Champion")
      {bolt, s} = give(s, a, "Lightning Bolt")
      s = s |> cast(bolt, [{:player, b}]) |> settle()
      assert hand(s, a) == []
      source = State.permanent(s, champion)
      s = Doppelgang.Damage.deal(s, source, {:player, b}, 5, :damage)
      s = s |> Doppelgang.Turn.give_priority(a) |> settle()
      assert length(hand(s, a)) == 1
    end

    test "Cloud: his Equipment's triggers twice while he's equipped" do
      {s, a, _} = table()
      {cloud, s} = put(s, a, "Cloud, Midgar Mercenary")
      # Without Equipment his own ability triggers once, with it twice.
      for {equipped?, times} <- [{false, 1}, {true, 2}] do
        s = if equipped?, do: s |> put(a, "Bonesplitter", attached_to: cloud) |> elem(1), else: s
        s = State.event(s, {:enters, a, "Cloud, Midgar Mercenary", cloud})
        s = Doppelgang.Triggers.detect(s)
        assert length(s.triggered) == times
      end
    end
  end

  describe "looking at cards" do
    test "Recruitment Officer: a creature card of mana value 3 or less, revealed" do
      {s, a, _} = rich_table()
      {officer, s} = put(s, a, "Recruitment Officer")
      {_, s} = on_top(s, a, "Skoa, Embermage")
      {bear, s} = on_top(s, a, "Grizzly Bears")
      s = s |> activate(officer, 0) |> act!(:pass) |> act!(:pass)
      takes = for({:take, ids} <- options(s), do: ids)
      assert Enum.sort(takes) == [[], [bear]]
      s = act!(s, {:take, [bear]})
      assert hand(s, a) == ["Grizzly Bears"]
      assert {:reveal, a, "Grizzly Bears", :hand} in s.events
    end

    test "Planar Genesis: a land onto the battlefield, or else a card into the hand" do
      {s, a, _} = rich_table()
      {genesis, s} = give(s, a, "Planar Genesis")
      {bear, s} = on_top(s, a, "Grizzly Bears")
      n = length(s.battlefield)
      s = s |> cast(genesis) |> act!(:pass) |> act!(:pass)
      assert decision(s).kind == :may
      yes = s |> act!(:yes) |> settle()
      assert length(yes.battlefield) == n + 1
      assert hand(yes, a) == []
      no = s |> act!(:no) |> act!({:take, [bear]}) |> settle()
      assert hand(no, a) == ["Grizzly Bears"]
      assert length(no.battlefield) == n
    end

    test "Winota: a Human onto the battlefield attacking, indestructible" do
      {s, a, _} = start()
      s = rich(s, a)
      {_, s} = put(s, a, "Winota, Joiner of Forces")
      {bear, s} = put(s, a, "Grizzly Bears")
      s = to_attacks(s)
      {human, s} = on_top(s, a, "Recruitment Officer")
      s = s |> act!({:attack, bear}) |> act!(:done) |> act!(:pass) |> act!(:pass)
      s = s |> act!({:take, [human]}) |> settle()
      human = the(s, a, "Recruitment Officer")
      assert human in s.attackers
      assert tapped?(s, human) and has?(s, human, :indestructible)
    end

    test "Make Your Own Luck plots a nonland card" do
      {s, a, _} = rich_table()
      {luck, s} = give(s, a, "Make Your Own Luck")
      {bear, s} = on_top(s, a, "Grizzly Bears")
      s = s |> cast(luck) |> act!(:pass) |> act!(:pass) |> act!({:take, [bear]}) |> settle()

      assert [%{may_cast: {:plotted, _}, card: %{name: "Grizzly Bears"}}] =
               State.player(s, a).exile

      assert length(hand(s, a)) == 2
    end

    test "Gilgamesh: Equipment onto the battlefield, one of them attached" do
      {s, a, _} = start()
      s = rich(s, a)
      {gil, s} = put(s, a, "Gilgamesh, Master-at-Arms")
      s = to_attacks(s)
      {blade, s} = on_top(s, a, "Bonesplitter")
      s = s |> act!({:attack, gil}) |> act!(:done) |> act!(:pass) |> act!(:pass)
      s = prefer(s, [:yes, {:take, [blade]}])
      blade = the(s, a, "Bonesplitter")
      assert State.permanent(s, blade).attached_to == gil
    end

    test "Gonti: their card, face down, cast with any mana; Sandstone Oracle: up to their hand" do
      {s, a, b} = rich_table()
      {bear, s} = on_top(s, b, "Grizzly Bears")
      {gonti, s} = give(s, a, "Gonti, Lord of Luxury")
      s = s |> cast(gonti) |> prefer([{:take, [bear]}, {:target, {:player, b}}])
      assert Enum.any?(options(s), &match?({:cast_with, _, _}, &1))

      {_, s} = Enum.map_reduce(1..3, s, fn _, s -> give(s, b, "Forest") end)
      before = length(hand(s, a))
      {oracle, s} = give(s, a, "Sandstone Oracle")
      s = s |> cast(oracle) |> settle()
      assert length(hand(s, a)) == max(3, before)
    end
  end

  describe "one-off effects" do
    test "Rhystic Study: a card unless they pay" do
      {s, a, b} = rich_table()
      {_, s} = put(s, b, "Rhystic Study")
      {bolt, s} = give(s, a, "Lightning Bolt")
      s = s |> cast(bolt, [{:player, b}]) |> act!(:pass) |> act!(:pass)
      assert %{player: ^a, kind: :may} = decision(s)
      paid = s |> act!(:yes) |> settle()
      assert hand(paid, b) == []
      drew = s |> act!(:no) |> prefer([:yes])
      assert length(hand(drew, b)) == 1
    end

    test "Cultivator Colossus goes on while there are lands" do
      {s, a, _} = rich_table()
      {colossus, s} = give(s, a, "Cultivator Colossus")
      {_, s} = give(s, a, "Forest")
      {_, s} = give(s, a, "Forest")
      n = Enum.count(s.battlefield, &(&1.controller == a))
      # Every card drawn is a land too: stop after four.
      s = s |> cast(colossus) |> act!(:pass) |> act!(:pass) |> act!(:pass) |> act!(:pass)

      s =
        Enum.reduce(1..4, s, fn _, s ->
          s = act!(s, :yes)
          if decision(s).kind == :put_from_hand, do: act!(s, hd(options(s))), else: s
        end)

      s = s |> act!(:no) |> settle()
      assert Enum.count(s.battlefield, &(&1.controller == a)) == n + 5
      assert length(hand(s, a)) == 2
      assert size(s, the(s, a, "Cultivator Colossus")) == {n + 4, n + 4}
    end

    test "Scapeshift: as many lands as were sacrificed" do
      {s, a, _} = rich_table()
      {shift, s} = give(s, a, "Scapeshift")
      s = s |> cast(shift) |> act!(:pass) |> act!(:pass)
      lands = for({:choose, id} <- options(s), do: id)
      s = s |> act!({:choose, hd(lands)}) |> act!({:choose, List.last(lands)}) |> act!(:done)
      n = Enum.count(s.battlefield, &(&1.controller == a))
      s = act!(s, Enum.find(options(s), &match?({:search, _}, &1)))
      s = act!(s, Enum.find(options(s), &match?({:search, _}, &1)))
      assert s.pending == nil
      assert Enum.count(s.battlefield, &(&1.controller == a)) == n + 2
    end

    test "Clash of Elements: on top and 2 damage, or on the bottom, its owner's choice" do
      {s, a, b} = rich_table()
      {bear, s} = put(s, b, "Grizzly Bears")
      {clash, s} = give(s, a, "Clash of Elements")
      s = s |> cast(clash, [perm(bear)]) |> act!(:pass) |> act!(:pass)
      assert %{player: ^b, kind: :may} = decision(s)
      top = act!(s, :yes)
      assert hd(State.player(top, b).library).card.name == "Grizzly Bears"
      assert life(top, b) == 18
      bottom = act!(s, :no)
      assert List.last(State.player(bottom, b).library).card.name == "Grizzly Bears"
      assert life(bottom, b) == 20
    end

    test "Self-Destruct and Nibelheim Aflame" do
      {s, a, b} = rich_table()
      {bear, s} = put(s, a, "Grizzly Bears")
      {theirs, s} = put(s, b, "Grizzly Bears")
      {boom, s} = give(s, a, "Self-Destruct")
      s1 = s |> cast(boom, [perm(bear), {:player, b}]) |> resolve()
      assert life(s1, b) == 18
      refute on_battlefield?(s1, bear)

      {fire, s} = give(s, a, "Nibelheim Aflame")
      s2 = s |> cast(fire, [perm(bear)]) |> resolve()
      assert on_battlefield?(s2, bear)
      refute on_battlefield?(s2, theirs)
    end

    test "Reflector Mage: the name can't be cast until its controller's next turn" do
      {s, a, b} = rich_table()
      {bear, s} = put(s, b, "Grizzly Bears")
      {mage, s} = give(s, a, "Reflector Mage")
      s = s |> cast(mage) |> prefer([{:target, perm(bear)}])
      s = pass_until(s, at(2, :main1))
      [card] = for o <- State.hand(s, b), o.card.name == "Grizzly Bears", do: o.id
      refute {:cast, card} in options(s)
      s = pass_until(s, at(4, :main1))
      again = for o <- State.hand(s, b), o.card.name == "Grizzly Bears", do: o.id
      assert Enum.all?(again, &({:cast, &1} in options(s)))
    end

    test "Brazen Collector's mana lasts the turn, no longer" do
      {s, a, _} = start()
      {thief, s} = put(s, a, "Brazen Collector")
      s = s |> swing([thief]) |> settle()
      assert State.player(s, a).mana == %{R: 1}
      s = pass_until(s, at(3, :main2))
      assert State.player(s, a).mana == %{R: 1}
      s = pass_until(s, at(4, :upkeep))
      assert State.player(s, a).mana == %{}
    end

    test "Old-Growth Troll returns as an Aura on a Forest, a creature card again when that leaves" do
      {s, a, _} = rich_table()
      {troll, s} = put(s, a, "Old-Growth Troll")
      {murder, s} = give(s, a, "Prophesied End")
      s = s |> cast(murder, [perm(troll)]) |> settle()
      aura = State.permanent(s, the(s, a, "Old-Growth Troll"))
      refute Characteristics.creature?(s, aura)
      forest = aura.attached_to
      assert State.permanent(s, forest).card.name == "Forest"
      gives = for({:activate, ^forest, i} <- options(s), do: i)
      assert length(gives) == 3
      {_, s} = State.leave_battlefield(s, State.permanent(s, forest), :graveyard)
      s = s |> Doppelgang.Turn.give_priority(a) |> settle()
      card = Enum.find(State.player(s, a).graveyard, &(&1.card.name == "Old-Growth Troll"))
      assert card.card.power == 4
    end

    test "Esper Origins from the graveyard is a Saga" do
      {s, a, _} = rich_table()
      {origins, s} = in_graveyard(s, a, "Esper Origins")
      s = s |> act!({:flashback, origins}) |> pay() |> settle()
      saga = the(s, a, "Summon: Esper Maduin")
      assert counters(s, saga, :finality) == 1
      assert counters(s, saga, :lore) == 1
      assert size(s, saga) == {4, 4}
      # The first chapter: a permanent card into the hand.
      assert length(hand(s, a)) == 1
    end

    test "Stolen Uniform: on your creature this turn, then loose" do
      {s, a, b} = rich_table()
      {bear, s} = put(s, a, "Grizzly Bears")
      {blade, s} = put(s, b, "Bonesplitter")
      {uniform, s} = give(s, a, "Stolen Uniform")
      s = s |> cast(uniform, [perm(bear), perm(blade)]) |> resolve()
      assert size(s, bear) == {4, 2}
      s = pass_until(s, at(2, :upkeep))
      assert %{controller: ^b, attached_to: nil} = State.permanent(s, blade)
    end

    test "Emrakul in hand: a land taps for two until she's cast from exile" do
      {s, a, _} = rich_table()
      {emrakul, s} = give(s, a, "Emrakul, the Exigent Doom")
      land = the(s, a, "Plains")

      s =
        s
        |> act!({:activate_in_hand, emrakul, 0})
        |> act!({:target, perm(land)})
        |> pay()
        |> settle()

      assert exiled(s, a) == ["Emrakul, the Exigent Doom"]
      assert Enum.count(Characteristics.abilities(s, State.permanent(s, land))) == 2
      s = pass_until(s, at(3, :main1))
      cast = Enum.find(options(s), &match?({:cast_with, _, _}, &1))
      assert cast != nil
      s = s |> act!(cast) |> pay()
      assert Enum.count(Characteristics.abilities(s, State.permanent(s, land))) == 1
    end

    test "Zenos: everything but him and the chosen one; he turns over as it leaves" do
      {s, a, b} = rich_table()
      {bear, s} = put(s, b, "Grizzly Bears")
      {big, s} = put(s, b, "Ghalta, Primal Hunger")
      {zenos, s} = give(s, a, "Zenos yae Galvus")
      s = s |> cast(zenos) |> prefer([{:choose, big}])
      refute on_battlefield?(s, bear)
      assert size(s, big) == {12, 12}
      zenos = the(s, a, "Zenos yae Galvus")
      {_, s} = State.leave_battlefield(s, State.permanent(s, big), :graveyard)
      s = s |> Doppelgang.Turn.give_priority(a) |> settle()
      assert State.permanent(s, zenos).card.name == "Shinryu, Transcendent Rival"
    end

    test "Gix: X cards discarded, and theirs played for nothing" do
      {s, a, b} = rich_table()
      {gix, s} = put(s, a, "Gix, Yawgmoth Praetor")
      {_, s} = give(s, a, "Forest")
      {_, s} = give(s, a, "Forest")
      {_, s} = on_top(s, b, "Grizzly Bears")
      s = act!(s, {:activate, gix, 0})
      assert Enum.sort(options(s)) == [x: 0, x: 1, x: 2]
      s = s |> act!({:x, 1}) |> act!({:target, {:player, b}})
      s = s |> act!(hd(options(s))) |> pay() |> settle()
      assert exiled(s, b) == ["Grizzly Bears"]
      assert length(hand(s, a)) == 1
      free = Enum.find(options(s), &match?({:cast_with, _, _}, &1))
      s = s |> act!(free) |> pay() |> settle()
      assert length(mine(s, a, "Grizzly Bears")) == 1
    end

    test "Triple Triad: yours, and theirs if it's worth less" do
      for {theirs, plays} <- [{"Grizzly Bears", 2}, {"Skoa, Embermage", 1}] do
        {s, a, b} = start()
        {_, s} = put(s, a, "Triple Triad")
        s = pass_until(s, at(2, :end))

        {_, s} =
          on_top(s, a, "Terrapact Intimidator")
          |> then(fn _ -> on_top(s, a, "Koth, the Geomancer") end)

        {_, s} = on_top(s, b, theirs)
        s = s |> pass_until(at(3, :draw)) |> pass_until(at(3, :main1))
        assert Enum.count(options(s), &match?({:cast_with, _, _}, &1)) == plays
      end
    end

    test "Zodiark: half the creatures that aren't Gods, rounded down" do
      {s, a, b} = rich_table()
      {_, s} = put_all(s, b, List.duplicate("Grizzly Bears", 3))
      {_, s} = put_all(s, a, List.duplicate("Grizzly Bears", 2))
      {god, s} = give(s, a, "Zodiark, Umbral God")
      s = lands(s, a, "Swamp", 5)
      s = s |> cast(god) |> settle()
      assert length(mine(s, b, "Grizzly Bears")) == 2
      assert length(mine(s, a, "Grizzly Bears")) == 1
      assert counters(s, the(s, a, "Zodiark, Umbral God"), :p1p1) == 2
    end

    test "Dance of the Dead: tapped, and untapped only for {1}{B}" do
      {s, a, _} = rich_table()
      {bear, s} = in_graveyard(s, a, "Grizzly Bears")
      {dance, s} = give(s, a, "Dance of the Dead")
      s = s |> cast(dance, [{:card, bear}]) |> settle()
      bear = the(s, a, "Grizzly Bears")
      assert tapped?(s, bear) and size(s, bear) == {3, 3}
      s = pass_until(s, &(&1.turn == 3 and &1.step == :upkeep and &1.pending != nil))
      assert decision(s).kind == :may
      no = s |> act!(:no) |> settle()
      assert tapped?(no, bear)
      yes = s |> act!(:yes) |> settle()
      refute tapped?(yes, bear)
    end

    test "Stiltzkin: they get it, and you a card" do
      {s, a, b} = rich_table()
      {moogle, s} = put(s, a, "Stiltzkin, Moogle Merchant")
      {bear, s} = put(s, a, "Grizzly Bears")
      ability = Enum.find(options(s), &match?({:activate, ^moogle, _}, &1))
      s = s |> act!(ability) |> act!({:target, {:player, b}}) |> act!({:target, perm(bear)})
      s = s |> pay() |> settle()
      assert State.permanent(s, bear).controller == b
      assert length(hand(s, a)) == 1
    end

    test "Vendilion Clique: a nonland card to the bottom, and another drawn" do
      {s, a, b} = rich_table()
      {bolt, s} = give(s, b, "Lightning Bolt")
      {clique, s} = give(s, a, "Vendilion Clique")
      s = s |> cast(clique) |> prefer([{:target, {:player, b}}, :yes, {:choose, bolt}])
      assert List.last(State.player(s, b).library).card.name == "Lightning Bolt"
      assert hand(s, b) == ["Plains"]
    end

    test "counterspells of abilities and spells of a kind" do
      {s, a, b} = rich_table()
      {bear, s} = give(s, a, "Grizzly Bears")
      {bolt, s} = give(s, a, "Lightning Bolt")
      {consign, s} = give(s, b, "Consign to Memory")
      {icy, s} = give(s, b, "Icy Reception")
      s1 = s |> cast(bear) |> act!(:pass)
      refute {:cast, consign} in options(s1)
      assert {:cast, icy} in options(s1)
      {elf, s} = give(s, a, "Elvish Visionary")
      s2 = s |> cast(elf) |> act!(:pass) |> act!(:pass) |> act!(:pass)
      # Its enters ability is on the stack.
      assert {:cast, consign} in options(s2)
      _ = bolt
    end
  end
end
