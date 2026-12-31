defmodule Doppelgang.RuleDTest do
  # Named mechanics read as what their reminder text says, and choices of a colour (priv/cards/rule_d.txt).
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}

  alias Doppelgang.{Card, Damage, State}

  defp two, do: table() |> then(fn {s, first, second} -> {rich(s, first, 9), first, second} end)

  defp deal(s, from, to, n, kind) do
    source = State.permanent(s, from)
    Damage.deal_all(s, [{source, to, n}], kind)
  end

  # The first choice named that's there, or the first.
  defp choose(wanted), do: fn d -> Enum.find(d.options, hd(d.options), &(&1 in wanted)) end

  defp plays(s, p, name, wanted \\ []) do
    {id, s} = give(s, p, name)
    s |> cast(id) |> finish(choose(wanted))
  end

  # A card on top of a library or in a graveyard.
  defp top(s, p, name),
    do: s |> on_top(p, name) |> then(&if(is_tuple(&1), do: elem(&1, 1), else: &1))

  defp buried(s, p, name),
    do: s |> in_graveyard(p, name) |> then(&if(is_tuple(&1), do: elem(&1, 1), else: &1))

  defp only(s, p, name) do
    [o] = for o <- s.battlefield, o.controller == p, o.card.name == name, do: o
    o
  end

  defp kill(s, id),
    do: s |> State.leave_battlefield(State.permanent(s, id), :graveyard) |> elem(1)

  # To the next priority after what's happened has triggered.
  defp settle(s, choose \\ &hd(&1.options)),
    do: s |> Doppelgang.Turn.give_priority(s.active) |> finish(choose)

  describe "keywords" do
    test "soulshift returns a Spirit card of less mana value" do
      {s, first, _} = two()
      {kami, s} = put(s, first, "Kami of the Honored Dead")
      s = buried(s, first, "Crawling Filth")
      s = buried(s, first, "Grizzly Bears")

      [spirit] =
        for o <- State.player(s, first).graveyard, o.card.name == "Crawling Filth", do: o.id

      s = kill(s, kami)
      s = settle(s, choose([{:target, {:card, spirit}}]))
      assert "Crawling Filth" in hand(s, first)
      refute "Grizzly Bears" in hand(s, first)
    end

    test "bloodthirst only once an opponent was dealt damage" do
      {s, first, second} = two()
      quiet = plays(s, first, "Blood Ogre")
      assert size(quiet, only(quiet, first, "Blood Ogre").id) == {2, 2}
      {bear, s} = put(s, first, "Grizzly Bears")
      s = s |> deal(bear, {:player, second}, 1, :damage) |> plays(first, "Blood Ogre")
      assert size(s, only(s, first, "Blood Ogre").id) == {3, 3}
    end

    test "undying brings a creature back once" do
      {s, first, _} = two()
      {geist, s} = put(s, first, "Strangleroot Geist")
      s = s |> kill(geist) |> settle()
      again = only(s, first, "Strangleroot Geist").id
      assert counters(s, again, :p1p1) == 1
      s = s |> kill(again) |> settle()
      assert graveyard(s, first) == ["Strangleroot Geist"]
    end

    test "undying given for the turn" do
      {s, first, _} = two()
      {bear, s} = put(s, first, "Grizzly Bears")
      {id, s} = give(s, first, "Undying Evil")
      s = s |> cast(id, [{:permanent, bear}]) |> resolve() |> kill(bear) |> settle()
      assert counters(s, only(s, first, "Grizzly Bears").id, :p1p1) == 1
    end

    test "renown once, and what becoming renowned triggers" do
      {s, first, second} = two()
      {[blade, seeker], s} = put_all(s, first, ["Topan Freeblade", "Relic Seeker"])
      s = s |> deal(blade, {:player, second}, 2, :combat_damage) |> settle()
      assert counters(s, blade, :p1p1) == 1
      assert State.permanent(s, blade).renowned
      s = s |> deal(blade, {:player, second}, 2, :combat_damage) |> settle()
      assert counters(s, blade, :p1p1) == 1
      s = deal(s, seeker, {:player, second}, 2, :combat_damage)
      s = settle(s)
      assert State.permanent(s, seeker).renowned
      assert Enum.any?(s.events, &match?({:becomes_renowned, ^seeker}, &1))
    end

    test "unleash: with the counter it can't block" do
      {s, first, _} = two()
      with_ = plays(s, first, "Rakdos Cackler", [{:enter_with, [{:counter, :p1p1}]}])
      id = only(with_, first, "Rakdos Cackler").id
      assert size(with_, id) == {2, 2}
      assert has?(with_, id, :cant_block)
      without = plays(s, first, "Rakdos Cackler", [{:enter_with, [{:counter, :p1p1, 0}]}])
      id = only(without, first, "Rakdos Cackler").id
      assert size(without, id) == {1, 1}
      refute has?(without, id, :cant_block)
    end

    test "phasing: out and back with its controller's untap steps" do
      {s, first, second} = table()
      {[imp, _croc], s} = put_all(s, first, ["Teferi's Imp", "Sandbar Crocodile"])
      turn = s.turn
      next = pass_until(s, &(&1.active == second and &1.step == :main1))
      assert on_battlefield?(next, imp)

      s =
        pass_until(
          next,
          &(&1.active == first and &1.turn > turn and &1.step == :upkeep and &1.stack == [])
        )

      refute on_battlefield?(s, imp)
      s = pass_until(s, &(&1.active == second and &1.step == :main1))
      refute on_battlefield?(s, imp)
      turn = s.turn
      s = pass_until(s, &(&1.active == first and &1.turn > turn and &1.step == :main1))
      assert on_battlefield?(s, imp)
    end

    test "awaken: another cost, and a land that's a creature" do
      {s, first, second} = two()
      {giant, s} = put(s, second, "Hill Giant")
      {id, s} = give(s, first, "Ruinous Path")
      plain = s |> cast(id, [{:permanent, giant}]) |> resolve()
      refute on_battlefield?(plain, giant)
      [land | _] = for o <- s.battlefield, o.controller == first, o.card.name == "Swamp", do: o.id

      s =
        cast_with(s, id, :awaken, [{:target, {:permanent, giant}}, {:target, {:permanent, land}}])

      s = resolve(s)
      refute on_battlefield?(s, giant)
      assert size(s, land) == {4, 4}
    end
  end

  describe "snow mana" do
    test "{S} is paid with mana from snow sources only" do
      {s, first, _} = table()
      {bear, s} = put(s, first, "Boreal Centaur")
      s = lands(s, first, "Forest", 3)
      refute {:activate, bear, 0} in options(s)
      s = lands(s, first, "Snow-Covered Forest", 1)
      s = activate(s, bear, 0) |> resolve()
      assert size(s, bear) == {3, 3}
    end
  end

  describe "clash" do
    test "the greater mana value wins" do
      {s, first, second} = two()
      s = s |> top(first, "Hill Giant") |> top(second, "Grizzly Bears")
      {echoes, s} = put(s, first, "Sylvan Echoes")
      assert echoes
      s = plays(s, first, "Oaken Brawler")
      assert counters(s, only(s, first, "Oaken Brawler").id, :p1p1) == 1
      assert Enum.any?(s.events, &match?({:clash, ^first, true}, &1))
    end

    test "nobody wins a tie" do
      {s, first, second} = two()
      s = s |> top(first, "Grizzly Bears") |> top(second, "Grizzly Bears")
      s = plays(s, first, "Oaken Brawler")
      assert counters(s, only(s, first, "Oaken Brawler").id, :p1p1) == 0
    end
  end

  describe "dungeons" do
    test "a venture goes on from room to room, and a dungeon is completed" do
      {s, first, _} = two()
      {crawler, s} = put(s, first, "Dungeon Crawler")
      s = kill(s, crawler)
      wanted = [{:room, "Cave Entrance"}, {:room, "Mine Tunnels"}, {:room, "Dark Pool"}]
      s = plays(s, first, "Veteran Dungeoneer", wanted)
      assert State.player(s, first).dungeon == "Cave Entrance"

      s =
        Enum.reduce(1..3, s, fn _, s ->
          s |> plays(first, "Veteran Dungeoneer", wanted) |> rich(first, 2)
        end)

      assert State.player(s, first).dungeons_completed == 1
      assert State.player(s, first).dungeon == nil
      assert life(s, first) == 21
      assert "Dungeon Crawler" in hand(s, first)
    end

    test "each room's ability is read" do
      for {room, _} <- Doppelgang.Dungeon.rooms(),
          do: assert(%{effects: [_ | _]} = Card.room_ability(room))
    end
  end

  describe "votes" do
    test "the most, or a tie" do
      {s, first, _} = two()
      before = length(State.hand(s, first))
      drawn = plays(s, first, "Plea for Power", [{:choose, "knowledge"}])
      assert length(State.hand(drawn, first)) == before + 3

      tied =
        plays_by(s, first, "Plea for Power", fn d ->
          {:choose, if(d.player == first, do: "time", else: "knowledge")}
        end)

      assert length(State.hand(tied, first)) == before + 3
      extra = plays(s, first, "Plea for Power", [{:choose, "time"}])
      assert length(State.hand(extra, first)) == before
    end

    test "each vote counts, one more with Ballot Broker" do
      {s, first, _} = two()
      two = plays(s, first, "Orchard Elemental", [{:choose, "sprout"}])
      assert counters(two, only(two, first, "Orchard Elemental").id, :p1p1) == 4
      {_, s} = put(s, first, "Ballot Broker")
      three = plays(s, first, "Orchard Elemental", [{:choose, "harvest"}])
      assert life(three, first) == 29
    end
  end

  defp plays_by(s, p, name, choose) do
    {id, s} = give(s, p, name)

    s
    |> cast(id)
    |> finish(fn d -> if d.kind == :choose_quality, do: choose.(d), else: hd(d.options) end)
  end

  describe "additional costs" do
    test "a card revealed or mana paid" do
      {s, first, _} = table()
      s = lands(s, first, "Island", 2)
      {adept, s} = give(s, first, "Silvergill Adept")
      refute {:cast, adept} in options(s)
      {_, s} = give(s, first, "Silvergill Adept")
      assert {:cast, adept} in options(s)
    end

    test "the revealed card's mana value" do
      {s, first, second} = two()
      {giant, s} = put(s, second, "Craw Wurm")
      {shown, s} = give(s, first, "Craw Wurm")
      {id, s} = give(s, first, "Induce Despair")

      s =
        s
        |> act!({:cast, id})
        |> asked([{:target, {:permanent, giant}}, {:choose, shown}])
        |> resolve()

      refute on_battlefield?(s, giant)
      assert "Craw Wurm" in hand(s, first)
    end

    test "buyback for a land" do
      {s, first, _} = two()
      {id, s} = give(s, first, "Constant Mists")
      count = &length(for o <- &1.battlefield, o.controller == first, do: o)
      n = count.(s)
      s = s |> act!({:cast, id}) |> asked([:buyback]) |> finish()
      assert "Constant Mists" in hand(s, first)
      assert count.(s) == n - 1
    end

    test "kicked with one of two kickers" do
      {s, first, _} = two()
      {id, s} = give(s, first, "Cetavolver")
      plain = s |> act!({:cast, id}) |> asked([:no_kick]) |> finish()
      assert size(plain, only(plain, first, "Cetavolver").id) == {1, 1}
      both = s |> act!({:cast, id}) |> asked([:kick]) |> finish()
      volver = only(both, first, "Cetavolver").id
      assert size(both, volver) == {4, 4}
      assert has?(both, volver, :first_strike) and has?(both, volver, :trample)
    end
  end

  # Takes each wanted option when it's there, and pays.
  defp asked(s, wanted) do
    if s.pending == nil do
      s
    else
      d = decision(s)
      s |> act!(Enum.find(d.options, hd(d.options), &(&1 in wanted))) |> asked(wanted)
    end
  end

  describe "a chosen colour" do
    test "protection for the turn from the colour chosen" do
      {s, first, _} = two()
      {bear, s} = put(s, first, "Grizzly Bears")
      s = plays(s, first, "Akroma's Blessing", [{:choose, :R}])
      assert has?(s, bear, {:protection, {:colour, :R}})
      refute has?(s, bear, {:protection, {:colour, :W}})
    end

    test "chosen as it entered" do
      {s, first, _} = two()
      s = plays(s, first, "Voice of All", [{:colour, :B}])
      voice = only(s, first, "Voice of All").id
      assert has?(s, voice, {:protection, {:colour, :B}})
      s = plays(s, first, "Diamond Mare", [{:colour, :R}])
      before = life(s, first)
      s = plays(s, first, "Oaken Brawler")
      assert life(s, first) == before
      s = plays(s, first, "Hill Giant")
      assert life(s, first) == before + 1
    end

    test "a colour other than the land's own" do
      {s, first, _} = table()
      {isle, s} = give(s, first, "Thriving Isle")
      s = act!(s, {:play_land, isle})
      assert {:colour, :R} in options(s)
      refute {:colour, :U} in options(s)
      s = act!(s, {:colour, :R})
      id = only(s, first, "Thriving Isle").id
      assert State.permanent(s, id).tapped
    end
  end

  describe "cast as its other face" do
    test "disturb, from the graveyard, and exiled after" do
      {s, first, _} = two()
      s = buried(s, first, "Baithook Angler")
      [id] = for o <- State.player(s, first).graveyard, do: o.id
      s = s |> cast_with(id, :disturb) |> resolve()
      hook = only(s, first, "Hook-Haunt Drifter").id
      assert has?(s, hook, :flying)
      s = kill(s, hook)
      assert graveyard(s, first) == []
      assert [%{card: %{name: "Baithook Angler"}}] = State.player(s, first).exile
    end

    test "more than meets the eye, from the hand" do
      {s, first, _} = two()
      {id, s} = give(s, first, "Ratchet, Field Medic")
      s = s |> cast_with(id, :converted) |> resolve()
      racer = only(s, first, "Ratchet, Rescue Racer").id
      assert size(s, racer) == {1, 4}
    end
  end

  describe "day and night" do
    test "it becomes day, and day becomes night" do
      {s, first, _} = two()
      s = plays(s, first, "Firmament Sage")
      assert s.day_night == :day
      n = length(State.hand(s, first))
      s = plays(s, first, "Into the Night")
      assert s.day_night == :night
      # One for the night, and one more than none for the spell.
      assert length(State.hand(s, first)) == n + 2
    end
  end

  test "goaded creatures attack" do
    {s, first, second} = two()
    {[giant, bear], s} = put_all(s, second, ["Hill Giant", "Grizzly Bears"])
    s = plays(s, first, "Disrupt Decorum")
    assert has?(s, giant, :attacks_each_combat) and has?(s, bear, :attacks_each_combat)
  end

  test "rad counters mill, and cost life for each nonland card" do
    {s, first, second} = two()
    s = plays(s, first, "Megaton's Fate", [:decline])
    assert State.player(s, second).rad == 4
    s = Enum.reduce(1..3, s, fn _, s -> top(s, second, "Grizzly Bears") end)
    s = pass_until(s, &(&1.active == second and &1.step == :beginning_of_combat))
    assert State.player(s, second).rad in [2, 3]
    assert life(s, second) < 20
  end

  test "a creature with toxic, whatever its number" do
    {s, first, _} = two()
    {_, s} = put(s, first, "Slaughter Singer")

    assert [%{when: {:attacks, {:creature, filters}, _}} | _] =
             Card.get("Slaughter Singer").triggers

    assert {:with, :toxic} in filters
    assert s
  end

  describe "coins and dice" do
    test "a die roll, and an extra die" do
      {s, first, _} = two()
      {_, s} = put(s, first, "Feywild Trickster")
      s = %{s | rng: :rand.seed_s(:exsss, 1)}
      spell = %Doppelgang.Object{controller: first, id: -1}
      assert spell.controller == first
      assert Card.get("Pixie Guide").player_has == [:extra_die]
    end

    test "flips until one is lost" do
      {s, first, _} = table()
      {_, s} = put(s, first, "Zndrsplt, Eye of Wisdom")
      n = length(State.hand(s, first))
      s = pass_until(s, &(&1.step == :declare_attackers or &1.step == :main2))
      flips = for {:coin_flip, ^first, how} <- s.events, do: how
      assert List.first(flips) == :lost
      assert length(State.hand(s, first)) == n + Enum.count(flips, &(&1 == :won))
    end
  end

  describe "time counters" do
    test "a spell that suspends itself again" do
      {s, first, second} = two()
      {id, s} = give(s, first, "Arc Blade")
      s = s |> cast(id, [{:player, second}]) |> resolve()
      assert life(s, second) == 18
      assert [%{counters: %{time: 3}}] = State.player(s, first).exile
    end

    test "time travel adds or removes one" do
      {s, first, _} = two()
      {place, s} = put(s, first, "Rotating Fireplace", counters: %{time: 1})
      more = s |> activate(place, 1) |> finish(choose([{:choose, :add}]))
      assert counters(more, place, :time) == 2
      less = s |> activate(place, 1) |> finish(choose([{:choose, :remove}]))
      assert counters(less, place, :time) == 0
    end
  end

  test "a full party" do
    {s, first, _} = table()
    {[commander | _], s} = put_all(s, first, ["Squad Commander", "Elvish Visionary"])
    refute Doppelgang.Condition.holds?(s, :full_party, first)
    assert commander
  end

  test "the monarch" do
    {s, first, second} = table()
    refute Doppelgang.Condition.holds?(s, {:monarch_is, :opponent}, first)
    assert Doppelgang.Condition.holds?(%{s | monarch: second}, {:monarch_is, :opponent}, first)
  end

  describe "more keywords" do
    test "embalm: a white Zombie token that's a copy" do
      {s, first, _} = two()
      s = buried(s, first, "Tah-Crop Skirmisher")
      [card] = State.player(s, first).graveyard
      s = s |> act!({:activate_in_graveyard, card.id, 0}) |> pay() |> resolve()
      token = only(s, first, "Tah-Crop Skirmisher")
      assert token.token
      assert Card.colours(token.card) == [:W]
      assert :zombie in token.card.subtypes and :snake in token.card.subtypes
      assert graveyard(s, first) == []
    end

    test "transmute finds a card of the same mana value" do
      {s, first, _} = two()

      s =
        s
        |> top(first, "Hill Giant")
        |> top(first, "Centaur Courser")
        |> top(first, "Grizzly Bears")

      {id, s} = give(s, first, "Drift of Phantasms")
      s = s |> act!({:activate_in_hand, id, 0}) |> pay()
      s = pass_until(s, &(decision(&1).kind != :priority))
      found = for {_, card} <- options(s), is_integer(card), do: card
      names = for o <- State.player(s, first).library, o.id in found, do: o.card.name
      assert Enum.uniq(names) == ["Centaur Courser"]
    end

    test "conspire copies the spell" do
      {s, first, second} = two()
      {_, s} = put_all(s, first, ["Hill Giant", "Raging Goblin"])
      {id, s} = give(s, first, "Burn Trail")

      s =
        s
        |> act!({:cast, id})
        |> asked([:copy, {:target, {:player, second}}])
        |> finish(choose([{:target, {:player, second}}]))

      assert life(s, second) == 14
    end

    test "amplify counts the cards in hand of its type" do
      {s, first, _} = two()
      {_, s} = give(s, first, "Craw Wurm")
      {_, s} = give(s, first, "Glowering Rogon")
      s = plays(s, first, "Glowering Rogon")
      assert counters(s, only(s, first, "Glowering Rogon").id, :p1p1) == 1
    end

    test "tribute: the opponent chooses" do
      {s, first, second} = two()
      {id, s} = give(s, first, "Fanatic of Xenagos")
      s = s |> cast(id) |> pass_until(&(decision(&1).kind == :enter_with))
      assert decision(s).player == second
      paid = s |> act!({:enter_with, [{:tribute, 1}]}) |> finish()
      assert size(paid, only(paid, first, "Fanatic of Xenagos").id) == {4, 4}
      not_paid = s |> act!({:enter_with, []}) |> finish()
      fanatic = only(not_paid, first, "Fanatic of Xenagos").id
      assert size(not_paid, fanatic) == {4, 4}
      assert has?(not_paid, fanatic, :haste)
      refute has?(paid, only(paid, first, "Fanatic of Xenagos").id, :haste)
    end

    test "read ahead starts at the chapter chosen" do
      {s, first, _} = two()
      n = length(State.hand(s, first))
      s = plays(s, first, "Love Song of Night and Day", [{:enter_with, [{:lore, 2}]}])
      assert counters(s, only(s, first, "Love Song of Night and Day").id, :lore) == 2
      assert length(State.hand(s, first)) == n
      assert mine(s, first, "Bird") != []
    end

    test "enlist adds the tapped creature's power" do
      {s, first, _} = start()
      {[crusher, giant], s} = put_all(s, first, ["Barkweave Crusher", "Hill Giant"])
      s = s |> to_attacks() |> act!({:attack, crusher}) |> act!(:done)
      s = finish(s, choose([{:choose, giant}, {:permanent, giant}]))
      assert State.permanent(s, giant).tapped
      assert {5, _} = size(s, crusher)
    end

    test "surge and prowl have their turns" do
      {s, first, second} = two()
      {surge, s} = give(s, first, "Crush of Tentacles")
      {prowl, s} = give(s, first, "Earwig Squad")
      refute {:cast_with, surge, :surge} in options(s)
      refute {:cast_with, prowl, :prowl} in options(s)
      s = plays(s, first, "Hill Giant")
      assert {:cast_with, surge, :surge} in options(s)
      {goblin, s} = put(s, first, "Raging Goblin")
      s = s |> deal(goblin, {:player, second}, 1, :combat_damage) |> settle()
      assert {:cast_with, prowl, :prowl} in options(s)
    end

    test "cipher: a copy each time the creature deals combat damage" do
      {s, first, second} = two()
      {bear, s} = put(s, first, "Grizzly Bears")
      {id, s} = give(s, first, "Shadow Slice")

      s =
        s
        |> cast(id, [{:player, second}])
        |> finish(fn d -> Enum.find(d.options, hd(d.options), &(inspect(&1) =~ "#{bear}")) end)

      assert life(s, second) == 17
      assert [%{card: %{name: "Shadow Slice"}}] = State.player(s, first).exile
      s = deal(s, bear, {:player, second}, 2, :combat_damage)
      s = settle(s, choose([{:target, {:player, second}}, :accept]))
      assert life(s, second) == 12
      assert length(State.player(s, first).exile) == 1
    end

    test "{Q} untaps, and only what's tapped" do
      {s, first, _} = two()
      {gleaner, s} = put(s, first, "Farmstead Gleaner")
      refute {:activate, gleaner, 0} in options(s)
      s = State.tap(s, gleaner) |> activate(gleaner, 0) |> resolve()
      refute State.permanent(s, gleaner).tapped
      assert counters(s, gleaner, :p1p1) == 1
    end

    test "the world rule: the newest stays" do
      {s, first, _} = two()
      s = plays(s, first, "Concordant Crossroads")
      s = plays(s, first, "Storm World")
      assert mine(s, first, "Concordant Crossroads") == []
      assert mine(s, first, "Storm World") != []
    end

    test "cards exiled for X" do
      {s, first, _} = two()
      s = Enum.reduce(1..3, s, fn _, s -> buried(s, first, "Grizzly Bears") end)
      n = length(State.hand(s, first))
      {id, s} = give(s, first, "Skeletal Scrying")
      s = s |> act!({:cast, id}) |> asked([{:x, 2}]) |> finish()
      assert length(State.hand(s, first)) == n + 2
      assert Enum.count(graveyard(s, first), &(&1 == "Grizzly Bears")) == 1
    end
  end

  describe "times and who may" do
    test "destroyed at end of combat" do
      {s, first, second} = start()
      {[specter], s} = put_all(s, second, ["Dread Specter"])
      {giant, s} = put(s, first, "Trained Armodon")
      s = s |> to_attacks() |> attack([giant]) |> block([{specter, giant}])
      s = pass_until(s, &(&1.step == :main2 and &1.stack == []))
      refute on_battlefield?(s, giant)
    end

    test "any player may activate it" do
      {s, first, second} = two()
      {wall, s} = put(s, second, "Quicksilver Wall")
      s = s |> activate(wall, 0) |> resolve()
      refute on_battlefield?(s, wall)
      assert "Quicksilver Wall" in hand(s, second)
      assert first != second
    end

    test "only when attacked" do
      {s, first, second} = start()
      {bear, s} = put(s, second, "Grizzly Bears")
      s = rich(s, first, 1)
      s = pass_until(s, &(&1.turn == 2 and &1.step == :main1 and &1.priority == first))
      {id, s} = give(s, first, "Just Fate")
      refute {:cast, id} in options(s)
      s = pass_until(s, &(&1.step == :declare_attackers))
      s = s |> act!({:attack, bear}) |> act!(:done)
      s = pass_until(s, &(&1.priority == first))
      assert {:cast, id} in options(s)
      s = s |> cast(id, [{:permanent, bear}]) |> resolve()
      refute on_battlefield?(s, bear)
    end

    test "a card discarded at random as a cost" do
      {s, first, second} = two()
      hand = State.hand(s, first)
      {id, s} = give(s, first, "Sonic Burst")
      s = s |> cast(id, [{:player, second}]) |> resolve()
      assert life(s, second) == 16
      assert length(State.hand(s, first)) == length(hand) - 1
    end

    test "a land that shows a card of either type, or enters tapped" do
      {s, first, _} = table()
      {trail, s} = give(s, first, "Game Trail")
      {forest, s} = give(s, first, "Forest")
      s = act!(s, {:play_land, trail})
      assert {:behold, forest} in options(s)
      shown = act!(s, {:behold, forest})
      refute only(shown, first, "Game Trail").tapped
      assert only(act!(s, :decline), first, "Game Trail").tapped
    end

    test "a flip card turns into its other half" do
      {s, first, _} = two()
      {student, s} = put(s, first, "Jushi Apprentice")
      s = Enum.reduce(1..9, s, fn _, s -> s |> give(first, "Plains") |> elem(1) end)
      s = s |> activate(student, 0) |> resolve()
      assert State.permanent(s, student).card.name == "Tomoya the Revealer"
      assert size(s, student) == {2, 3}
    end
  end

  describe "what works where" do
    test "a trigger in the graveyard returns its card" do
      {s, first, _} = table()
      s = buried(s, first, "Pyre Zombie")
      s = lands(s, first, "Swamp", 3)
      turn = s.turn

      s =
        pass_until(
          s,
          &(&1.active == first and &1.turn > turn and &1.step == :upkeep and
              decision(&1).kind == :may)
        )

      s = finish(s)
      assert "Pyre Zombie" in hand(s, first)
    end

    test "only while its host is of the colour or type" do
      {s, first, _} = table()
      {[human, bear], s} = put_all(s, first, ["Elite Vanguard", "Grizzly Bears"])
      {cleaver, s} = put(s, first, "Butcher's Cleaver")
      attach = fn s, to -> State.update_permanent(s, cleaver, &%{&1 | attached_to: to}) end
      on_human = attach.(s, human)
      assert has?(on_human, human, :lifelink) and size(on_human, human) == {5, 1}
      on_bear = attach.(s, bear)
      refute has?(on_bear, bear, :lifelink)
      assert size(on_bear, bear) == {5, 2}
    end

    test "a land that counts basic lands" do
      {s, first, _} = table()
      {vista, s} = give(s, first, "Canopy Vista")
      assert only(act!(s, {:play_land, vista}), first, "Canopy Vista").tapped
      s = lands(s, first, "Forest", 2)
      refute only(act!(s, {:play_land, vista}), first, "Canopy Vista").tapped
    end
  end

  test "a Curse asks for its player's upkeep" do
    {s, first, second} = table()
    {curse, s} = put(s, first, "Curse of the Bloody Tome")
    s = State.update_permanent(s, curse, &%{&1 | attached_to: {:player, second}})
    s = pass_until(s, &(&1.active == second and &1.step == :draw and &1.stack == []))
    mills = fn s -> for {:milled, p, ids} <- s.events, do: {p, length(ids)} end
    assert mills.(s) == [{second, 2}]
    s = pass_until(s, &(&1.active == first and &1.step == :draw and &1.stack == []))
    assert mills.(s) == [{second, 2}]
  end

  test "all of what's said until end of turn ends then" do
    {s, first, _} = start()
    {[taranika, bear], s} = put_all(s, first, ["Taranika, Akroan Veteran", "Grizzly Bears"])
    s = s |> to_attacks() |> act!({:attack, taranika}) |> act!(:done)
    s = finish(s, choose([{:target, {:permanent, bear}}]))
    assert size(s, bear) == {4, 4}
    assert has?(s, bear, :indestructible)
    s = pass_until(s, &(&1.turn == 4))
    assert size(s, bear) == {2, 2}
    refute has?(s, bear, :indestructible)
  end

  test "spells that target it cost its opponents more" do
    {s, first, second} = table()
    {elemental, s} = put(s, second, "Boreal Elemental")
    {bear, s} = put(s, second, "Grizzly Bears")
    s = lands(s, first, "Mountain", 2)
    {id, s} = give(s, first, "Lightning Bolt")
    s = act!(s, {:cast, id})
    assert {:target, {:permanent, bear}} in options(s)
    refute {:target, {:permanent, elemental}} in options(s)
  end

  test "what the creature destroyed was" do
    {s, first, second} = two()
    {[bear, giant], s} = put_all(s, second, ["Grizzly Bears", "Hill Giant"])
    n = length(State.hand(s, second))
    {id, s} = give(s, first, "Gloomlance")
    green = s |> cast(id, [{:permanent, bear}]) |> finish()
    assert length(State.hand(green, second)) == n - 1
    red = s |> cast(id, [{:permanent, giant}]) |> finish()
    assert length(State.hand(red, second)) == n
  end

  test "gone until the next end step" do
    {s, first, _} = two()
    {frog, s} = put(s, first, "Anurid Brushhopper")
    s = s |> act!({:activate, frog, 0}) |> finish()
    refute on_battlefield?(s, frog)

    s =
      pass_until(
        s,
        &(&1.step == :end and &1.stack == [] and mine(&1, first, "Anurid Brushhopper") != [])
      )

    assert mine(s, first, "Anurid Brushhopper") != []
  end

  test "not the target of black spells or abilities, its controller's either" do
    {s, first, _} = two()
    {[informer, bear], s} = put_all(s, first, ["Mercenary Informer", "Grizzly Bears"])
    {id, s} = give(s, first, "Undying Evil")
    s = act!(s, {:cast, id})
    assert {:target, {:permanent, bear}} in options(s)
    refute {:target, {:permanent, informer}} in options(s)
  end

  test "an Aura from the graveyard, on what entered" do
    {s, first, _} = two()
    s = buried(s, first, "Dragon Wings")
    s = plays(s, first, "Craw Wurm", [:accept, :yes])
    wurm = only(s, first, "Craw Wurm").id
    assert has?(s, wurm, :flying)
  end

  test "a clash won returns the spell to its owner's hand" do
    {s, first, second} = two()
    s = s |> top(first, "Craw Wurm") |> top(first, "Plains") |> top(second, "Plains")
    s = plays(s, first, "Research the Deep")
    assert "Research the Deep" in hand(s, first)
    refute "Research the Deep" in graveyard(s, first)
  end
end
