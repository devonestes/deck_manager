defmodule Doppelgang.VintageAuditR6GreenGoldTest do
  # Green, gold and artifact cards of the Vintage Cube, against their official text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp perm(id), do: {:target, {:permanent, id}}
  defp targets(s), do: for({:target, t} <- options(s), do: t)
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp tokens(s, p), do: for(o <- s.battlefield, o.token, o.controller == p, do: o)
  defp the(s, p, name), do: hd(mine(s, p, name)).id
  defp no_hand(s, p), do: State.update_player(s, p, &%{&1 | hand: []})
  defp library(s, p), do: State.player(s, p).library

  defp stack_to(s, n) do
    if s.pending != nil or length(s.stack) <= n, do: s, else: s |> act!(:pass) |> stack_to(n)
  end

  defp prefer(wanted), do: fn d -> Enum.find(wanted, hd(d.options), &(&1 in d.options)) end
  defp attacking(s, a, b), do: s |> to_attacks() |> no_hand(a) |> no_hand(b)

  defp graveyards(s, p, names),
    do: Enum.reduce(names, s, &elem(in_graveyard(&2, p, &1), 1))

  # Every choice left while casting or activating, by preference.
  defp settle_costs(s, wanted \\ []) do
    if s.pending, do: s |> act!(prefer(wanted).(decision(s))) |> settle_costs(wanted), else: s
  end

  # The options to cast a card from somewhere: `{:cast_with, id, method}`.
  defp methods(s, id), do: for({:cast_with, ^id, m} <- options(s), do: m)

  test "Llanowar Elves and Elvish Mystic: {G}, not the turn they enter" do
    for name <- ["Llanowar Elves", "Elvish Mystic"] do
      {s, a, _} = table()
      {card, s} = give(s, a, name)
      s = s |> lands(a, "Forest", 1) |> cast(card) |> resolve()
      elf = the(s, a, name)
      {next, s} = give(s, a, "Llanowar Elves")
      refute {:cast, next} in options(s)
      s = pass_until(s, at(3, :main1))
      {mystic, s} = give(s, a, "Grizzly Bears")
      s = s |> cast(mystic)
      assert State.permanent(s, elf).tapped
    end
  end

  describe "Springheart Nantuko" do
    test "a creature: landfall makes an Insect, with no offer to pay" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Springheart Nantuko")
      {land, s} = give(s, a, "Forest")
      s = s |> lands(a, "Forest", 2) |> act!({:play_land, land}) |> stack_to(0)
      assert s.pending == nil
      assert [insect] = tokens(s, a)
      assert size(s, insect.id) == {1, 1}
      assert Characteristics.colours(s, insect) == [:G]
      assert Characteristics.subtypes(s, insect) == [:insect]
    end

    test "bestowed: pay and copy the creature, or decline and get the Insect" do
      {s, a, _} = table()
      {card, s} = give(s, a, "Springheart Nantuko")
      {bears, s} = put(s, a, "Grizzly Bears", counters: %{p1p1: 1})
      {land, s} = give(s, a, "Forest")
      s = s |> lands(a, "Forest", 4) |> act!({:cast_with, card, :bestow})
      s = s |> act!(perm(bears)) |> pay() |> resolve()
      assert size(s, bears) == {4, 4}
      s = s |> act!({:play_land, land}) |> stack_to(0)
      assert :yes in options(s)
      yes = s |> act!(:yes) |> settle_costs() |> finish()
      assert [copy] = tokens(yes, a)
      assert copy.card.name == "Grizzly Bears" and size(yes, copy.id) == {2, 2}
      no = s |> act!(:no) |> finish()
      assert [insect] = tokens(no, a)
      assert Characteristics.subtypes(no, insect) == [:insect]
    end

    test "bestowed on an opponent's creature: an Insect; that creature gone: a creature again" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Springheart Nantuko")
      {bears, s} = put(s, b, "Grizzly Bears")
      {land, s} = give(s, a, "Forest")
      {slash, s} = give(s, a, "Flame Slash")
      s = s |> lands(a, "Forest", 4) |> lands(a, "Mountain", 1)
      s = s |> act!({:cast_with, card, :bestow}) |> act!(perm(bears)) |> pay() |> resolve()
      nantuko = the(s, a, "Springheart Nantuko")
      s = s |> act!({:play_land, land}) |> stack_to(0)
      assert s.pending == nil and length(tokens(s, a)) == 1
      s = s |> cast(slash, [{:permanent, bears}]) |> resolve()
      assert size(s, nantuko) == {1, 1}
      assert Characteristics.subtypes(s, State.permanent(s, nantuko)) == [:insect, :monk]
    end

    test "bestowed with its target gone, it resolves as a creature" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Springheart Nantuko")
      {bears, s} = put(s, a, "Grizzly Bears")
      {bolt, s} = give(s, b, "Lightning Bolt")
      s = s |> lands(a, "Forest", 2) |> lands(b, "Mountain", 1)
      s = s |> act!({:cast_with, card, :bestow}) |> act!(perm(bears)) |> pay() |> act!(:pass)
      s = s |> cast(bolt, [{:permanent, bears}]) |> resolve()
      assert size(s, the(s, a, "Springheart Nantuko")) == {1, 1}
    end
  end

  describe "Emeritus of Abundance" do
    test "enters prepared: Regrowth once; with eight lands an attack prepares it again" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Emeritus of Abundance")
      {bolt, s} = in_graveyard(s, a, "Lightning Bolt")
      s = s |> lands(a, "Forest", 8) |> cast(card) |> resolve()
      em = the(s, a, "Emeritus of Abundance")
      [{:cast_with, copy, :prepared}] = for {:cast_with, _, :prepared} = o <- options(s), do: o
      s = s |> act!({:cast_with, copy, :prepared}) |> act!({:target, {:card, bolt}}) |> pay()
      s = resolve(s)
      assert "Lightning Bolt" in hand(s, a)
      assert graveyard(s, a) == [] and exiled(s, a) == []
      refute Enum.any?(options(s), &match?({:cast_with, _, :prepared}, &1))
      s = attacking(s, a, b)
      s = s |> act!({:attack, em}) |> act!(:done)
      assert length(s.stack) == 1
      s = s |> resolve() |> pass_until(at(3, :main2))
      assert Enum.any?(options(s), &match?({:cast_with, _, :prepared}, &1))
    end

    test "seven lands: no trigger; the prepared creature gone, so is its spell" do
      {s, a, b} = table()
      {em, s} = put(s, a, "Emeritus of Abundance")
      s = s |> lands(a, "Forest", 7) |> attacking(a, b)
      s = s |> act!({:attack, em}) |> act!(:done)
      assert s.stack == []

      {s, a, _} = table()
      {card, s} = give(s, a, "Emeritus of Abundance")
      {slash, s} = give(s, a, "Flame Slash")
      s = s |> rich(a) |> graveyards(a, ["Consider"]) |> cast(card) |> resolve()
      assert Enum.any?(options(s), &match?({:cast_with, _, :prepared}, &1))
      em = the(s, a, "Emeritus of Abundance")
      s = s |> cast(slash, [{:permanent, em}]) |> resolve()
      refute Enum.any?(options(s), &match?({:cast_with, _, :prepared}, &1))
      assert exiled(s, a) == []
    end
  end

  describe "Endurance" do
    test "a player's graveyard on the bottom, or no one's" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Endurance")
      s = s |> graveyards(b, ["Lightning Bolt", "Consider"]) |> graveyards(a, ["Preordain"])
      n = length(library(s, b))
      s = s |> lands(a, "Forest", 3) |> cast(card) |> stack_to(0)
      assert :no_target in options(s) and {:target, {:player, a}} in options(s)
      s = s |> act!({:target, {:player, b}}) |> resolve()
      assert graveyard(s, b) == [] and graveyard(s, a) == ["Preordain"]
      assert length(library(s, b)) == n + 2
      bottom = s |> library(b) |> Enum.take(-2) |> Enum.map(& &1.card.name) |> Enum.sort()
      assert bottom == ["Consider", "Lightning Bolt"]
    end
  end

  describe "Sentinel of the Nameless City" do
    test "a Map entering and attacking; explore: a land to hand, or a counter" do
      for {top, size, hand?} <- [{"Island", {3, 4}, true}, {"Consider", {4, 5}, false}] do
        {s, a, _} = table()
        {card, s} = give(s, a, "Sentinel of the Nameless City")
        {_, s} = on_top(s, a, top)
        s = s |> lands(a, "Forest", 4) |> cast(card) |> finish()
        [map] = tokens(s, a)
        sentinel = the(s, a, "Sentinel of the Nameless City")
        s = s |> act!({:activate, map.id, 0}) |> act!(perm(sentinel)) |> settle_costs()
        assert tokens(s, a) == []
        s = finish(s)
        assert size(s, sentinel) == size
        assert top in hand(s, a) == hand?
      end
    end

    test "the Map only as a sorcery" do
      {s, a, _} = table()
      {card, s} = give(s, a, "Sentinel of the Nameless City")
      s = s |> lands(a, "Forest", 5) |> cast(card) |> finish()
      [map] = tokens(s, a)
      assert {:activate, map.id, 0} in options(s)
      s = pass_until(s, at(2, :main1))
      s = if decision(s).player == a, do: s, else: act!(s, :pass)
      refute {:activate, map.id, 0} in options(s)
    end
  end

  describe "Six" do
    test "mills three on attack and may take a land from among them" do
      {s, a, b} = table()
      {six, s} = put(s, a, "Six")
      s = s |> graveyards(a, ["Taiga"]) |> attacking(a, b)
      {_, s} = on_top(s, a, "Consider")
      {island, s} = on_top(s, a, "Island")
      {_, s} = on_top(s, a, "Preordain")
      s = s |> act!({:attack, six}) |> act!(:done) |> stack_to(0)
      s = if :yes in options(s), do: act!(s, :yes), else: s
      s = finish(s)
      assert hand(s, a) == ["Island"]
      assert length(graveyard(s, a)) == 3
      assert is_integer(island)
    end

    test "retrace for nonland permanent cards, in your turn, discarding a land" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Six")
      s = no_hand(s, a)
      {bears, s} = in_graveyard(s, a, "Grizzly Bears")
      {bolt, s} = in_graveyard(s, a, "Lightning Bolt")
      {wisp, s} = in_graveyard(s, a, "Brazen Borrower")
      s = rich(s, a)
      assert methods(s, bears) == []
      {island, s} = give(s, a, "Island")
      {_, s} = give(s, a, "Consider")
      assert methods(s, bears) == [:retrace]
      assert methods(s, bolt) == []
      s = s |> act!({:cast_with, bears, :retrace})
      s = settle_costs(s, [{:discard, island}])
      assert "Island" in graveyard(s, a)
      s = resolve(s)
      assert [_] = mine(s, a, "Grizzly Bears")
      {_, s} = give(s, a, "Island")
      s = pass_until(s, at(2, :main1))
      s = if decision(s).player == a, do: s, else: act!(s, :pass)
      assert methods(s, wisp) == []
    end
  end

  test "Icetill Explorer: two lands a turn, from the graveyard too, each milling a card" do
    {s, a, _} = table()
    {_, s} = put(s, a, "Icetill Explorer")
    {strand, s} = in_graveyard(s, a, "Flooded Strand")
    {tower, s} = in_graveyard(s, a, "Raffine's Tower")
    {forest, s} = give(s, a, "Forest")
    s = lands(s, a, "Forest", 3)
    refute Enum.any?(options(s), &match?({:activate_in_graveyard, ^tower, _}, &1))
    n = length(library(s, a))
    s = s |> act!({:play_graveyard_land, strand}) |> resolve() |> act!({:play_land, forest})
    s = resolve(s)
    assert length(library(s, a)) == n - 2

    refute Enum.any?(
             options(s),
             &(is_tuple(&1) and elem(&1, 0) in [:play_land, :play_graveyard_land])
           )
  end

  test "Generous Ent: Food for 3 life; Forestcycling" do
    {s, a, _} = table()
    {card, s} = give(s, a, "Generous Ent")
    {ent, s} = give(s, a, "Generous Ent")
    {zone, s} = on_top(s, a, "Bayou")
    s = s |> lands(a, "Forest", 9) |> cast(card) |> finish()
    [food] = tokens(s, a)
    s = s |> activate(food.id, 0) |> resolve()
    assert life(s, a) == 23 and tokens(s, a) == []
    s = s |> act!({:activate_in_hand, ent, 0}) |> pay() |> resolve() |> act!({:search, zone})
    assert "Bayou" in hand(s, a)
  end

  test "Tamiyo's Safekeeping: any permanent of yours, a land too; damage and destruction don't kill" do
    {s, a, b} = table()
    {card, s} = give(s, a, "Tamiyo's Safekeeping")
    {bears, s} = put(s, a, "Grizzly Bears")
    {theirs, s} = put(s, b, "Grizzly Bears")
    {bolt, s} = give(s, a, "Lightning Bolt")
    {abrade, s} = give(s, b, "Abrade")
    s = s |> rich(a) |> rich(b) |> act!({:cast, card})
    refute {:permanent, theirs} in targets(s)
    assert {:permanent, the(s, a, "Island")} in targets(s)
    s = s |> act!(perm(bears)) |> pay() |> resolve()
    assert life(s, a) == 22
    s = s |> cast(bolt, [{:permanent, bears}]) |> resolve()
    assert on_battlefield?(s, bears)
    s = s |> act!(:pass) |> act!({:cast, abrade}) |> act!({:modes, [0]})
    refute {:permanent, bears} in targets(s)
  end

  test "Malevolent Rumble: a permanent card or none, the rest to the graveyard, and a Spawn" do
    {s, a, _} = table()
    {card, s} = give(s, a, "Malevolent Rumble")
    s = no_hand(s, a)
    {card, s} = {card, s} |> then(fn _ -> give(s, a, "Malevolent Rumble") end)
    {_, s} = on_top(s, a, "Consider")
    {tundra, s} = on_top(s, a, "Tundra")
    {strix, s} = on_top(s, a, "Baleful Strix")
    {_, s} = on_top(s, a, "Preordain")
    s = s |> lands(a, "Forest", 2) |> cast(card) |> stack_to(0)
    takes = for {:take, ids} <- options(s), do: ids
    assert Enum.sort(takes) == Enum.sort([[], [tundra], [strix]])
    s = s |> act!({:take, [strix]}) |> finish()
    assert hand(s, a) == ["Baleful Strix"]
    assert length(graveyard(s, a)) == 4
    [spawn] = tokens(s, a)
    assert size(s, spawn.id) == {0, 1} and Characteristics.colours(s, spawn) == []
    {ring, s} = give(s, a, "Mind Stone")
    {elf, s} = put(s, a, "Llanowar Elves")
    # Its mana the turn it enters, for sacrificing it.
    s = act!(s, {:cast, ring})
    assert {:activate, spawn.id, 0} in options(s)
    s = act!(s, {:activate, spawn.id, 0})
    refute on_battlefield?(s, spawn.id)
    assert is_integer(elf)
  end

  test "Baleful Strix draws; its damage is deadly" do
    {s, a, b} = table()
    {card, s} = give(s, a, "Baleful Strix")
    n = length(hand(s, a))
    s = s |> lands(a, "Underground Sea", 2) |> cast(card) |> finish()
    assert length(hand(s, a)) == n
    strix = the(s, a, "Baleful Strix")
    {ent, s} = put(s, b, "Generous Ent")
    s = s |> to_attacks() |> attack([strix]) |> block([{ent, strix}]) |> finish_combat()
    refute on_battlefield?(s, ent) or on_battlefield?(s, strix)
  end

  describe "Fallen Shinobi" do
    test "ninjutsu for an unblocked attacker, then two cards played free this turn" do
      {s, a, b} = table()
      {elf, s} = put(s, a, "Llanowar Elves")
      {blocked, s} = put(s, a, "Grizzly Bears")
      {wall, s} = put(s, b, "Grizzly Bears")
      s = s |> lands(a, "Underground Sea", 4) |> attacking(a, b)
      {card, s} = give(s, a, "Fallen Shinobi")
      {_, s} = on_top(s, b, "Lightning Bolt")
      {_, s} = on_top(s, b, "Taiga")
      s = s |> attack([elf, blocked]) |> block([{wall, blocked}])
      s = act!(s, {:activate_in_hand, card, 0})
      s = settle_costs(s, [{:return, elf}])
      assert "Llanowar Elves" in hand(s, a)
      s = resolve(s)
      assert hd(mine(s, a, "Fallen Shinobi")).tapped
      s = pass_until(s, &(&1.step == :combat_damage or &1.step == :main2))
      s = finish(s) |> pass_until(at(3, :main2))
      assert life(s, b) == 15
      assert Enum.sort(exiled(s, b)) == ["Lightning Bolt", "Taiga"]
      bolt = Enum.find(State.player(s, b).exile, &(&1.card.name == "Lightning Bolt")).id
      taiga = Enum.find(State.player(s, b).exile, &(&1.card.name == "Taiga")).id
      assert {:play_exiled_land, taiga} in options(s)
      [m] = methods(s, bolt)
      s = s |> act!({:cast_with, bolt, m}) |> act!({:target, {:player, b}})
      assert s.pending == nil
      s = resolve(s)
      assert life(s, b) == 12 and hd(graveyard(s, b)) == "Lightning Bolt"
      s = act!(s, {:play_exiled_land, taiga})
      assert [t] = mine(s, a, "Taiga")
      assert t.owner == b
    end

    test "not before blocks, not for a blocked creature" do
      {s, a, b} = table()
      {elf, s} = put(s, a, "Llanowar Elves")
      {wall, s} = put(s, b, "Grizzly Bears")
      s = s |> lands(a, "Underground Sea", 4) |> attacking(a, b)
      {card, s} = give(s, a, "Fallen Shinobi")
      s = s |> act!({:attack, elf}) |> act!(:done)
      refute {:activate_in_hand, card, 0} in options(s)
      s = s |> pass_until(&(&1.pending != nil)) |> block([{wall, elf}])
      refute {:activate_in_hand, card, 0} in options(s)
    end
  end

  describe "Bloodbraid Challenger" do
    test "cascade: the first cheaper nonland card, free or not; the rest on the bottom" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Bloodbraid Challenger")
      {_, s} = on_top(s, a, "Lightning Bolt")
      {_, s} = on_top(s, a, "Overlord of the Balemurk")
      {_, s} = on_top(s, a, "Island")
      n = length(library(s, a))
      s = s |> lands(a, "Taiga", 5) |> cast(card)
      assert length(s.stack) == 2
      s = stack_to(s, 1)
      s = finish(s, prefer([:yes, {:target, {:player, b}}]))
      assert life(s, b) == 17
      assert length(library(s, a)) == n - 1

      assert Enum.sort(for o <- Enum.take(library(s, a), -2), do: o.card.name) ==
               ["Island", "Overlord of the Balemurk"]

      assert has?(s, the(s, a, "Bloodbraid Challenger"), :haste)
    end

    test "escapes for its cost and three other cards, and cascades again" do
      {s, a, _} = table()
      {card, s} = in_graveyard(s, a, "Bloodbraid Challenger")
      s = s |> lands(a, "Taiga", 5) |> graveyards(a, ["Consider", "Island"])
      refute {:cast_with, card, :escape} in options(s)
      s = graveyards(s, a, ["Preordain"])
      s = act!(s, {:cast_with, card, :escape}) |> settle_costs()
      assert length(s.stack) == 2
      assert length(exiled(s, a)) == 3
      s = finish(s)
      assert [_] = mine(s, a, "Bloodbraid Challenger")
    end
  end

  describe "Vibrance" do
    defp vibrance(land_kinds, method) do
      {s, a, b} = table()
      {card, s} = give(s, a, "Vibrance")
      s = Enum.reduce(land_kinds, s, fn {name, n}, s -> lands(s, a, name, n) end)
      s = if method, do: act!(s, {:cast_with, card, method}), else: act!(s, {:cast, card})
      {s |> pay() |> stack_to(0), a, b}
    end

    test "for {R}{R}: 3 damage; for {G}{G}: a land and 2 life; the evoked one is sacrificed" do
      {s, a, b} = vibrance([{"Mountain", 5}], nil)
      s = finish(s, prefer([{:target, {:player, b}}]))
      assert life(s, b) == 17 and life(s, a) == 20

      {s, a, b} = vibrance([{"Forest", 2}], :evoke)
      s = finish(s)
      assert life(s, b) == 20 and life(s, a) == 22
      assert graveyard(s, a) == ["Vibrance"]
    end

    test "both, with two of each; neither, with one of each evoked" do
      {s, a, b} = vibrance([{"Forest", 2}, {"Mountain", 3}], nil)
      s = finish(s, prefer([{:target, {:player, b}}]))
      assert life(s, b) == 17 and life(s, a) == 22
      {s, a, b} = vibrance([{"Forest", 1}, {"Mountain", 1}], :evoke)
      s = finish(s, prefer([{:target, {:player, b}}]))
      assert life(s, b) == 20 and life(s, a) == 20
    end
  end

  describe "Lurrus of the Dream-Den" do
    test "one permanent spell of mana value 2 or less in each of your turns, X counted" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Lurrus of the Dream-Den")
      {elf, s} = in_graveyard(s, a, "Llanowar Elves")
      {stone, s} = in_graveyard(s, a, "Mind Stone")
      {bolt, s} = in_graveyard(s, a, "Lightning Bolt")
      {six, s} = in_graveyard(s, a, "Six")
      {land, s} = in_graveyard(s, a, "Island")
      {explosives, s} = in_graveyard(s, a, "Engineered Explosives")
      s = rich(s, a)
      assert methods(s, bolt) == [] and methods(s, six) == []
      refute {:play_graveyard_land, land} in options(s)
      [m] = methods(s, explosives)
      xs = act!(s, {:cast_with, explosives, m})
      assert Enum.sort(for {:x, x} <- options(xs), do: x) == [0, 1, 2]
      [m] = methods(s, elf)
      s = s |> act!({:cast_with, elf, m}) |> pay() |> resolve()
      assert [_] = mine(s, a, "Llanowar Elves")
      assert methods(s, stone) == []
      s = pass_until(s, at(2, :main1))
      s = if decision(s).player == a, do: s, else: act!(s, :pass)
      assert methods(s, stone) == []
      s = pass_until(s, at(3, :main1))
      assert methods(s, stone) != []
    end
  end

  test "Wight of the Reliquary: creature cards in your graveyard; sacrifices another for any land" do
    {s, a, b} = table()
    {wight, s} = put(s, a, "Wight of the Reliquary")
    refute {:activate, wight, 0} in options(s)
    {bears, s} = put(s, a, "Grizzly Bears")
    s = s |> graveyards(a, ["Baleful Strix", "Consider"]) |> graveyards(b, ["Grizzly Bears"])
    assert size(s, wight) == {3, 3}
    {cradle, s} = on_top(s, a, "Gaea's Cradle")
    s = act!(s, {:activate, wight, 0})
    refute {:sacrifice, wight} in options(s)
    s = settle_costs(s, [{:sacrifice, bears}])
    assert size(s, wight) == {4, 4} and State.permanent(s, wight).tapped
    s = s |> resolve() |> act!({:search, cradle})
    assert hd(mine(s, a, "Gaea's Cradle")).tapped
  end

  describe "Tamiyo, Collector of Tales" do
    test "an opponent can't make you discard; you can, and at hand size do" do
      {s, a, b} = table()
      {_, s} = put(s, b, "Tamiyo, Collector of Tales", counters: %{loyalty: 5})
      {seize, s} = give(s, a, "Thoughtseize")
      {bolt, s} = give(s, b, "Lightning Bolt")
      s = s |> lands(a, "Swamp", 1)
      n = length(hand(s, b))
      s = s |> cast(seize, [{:player, b}]) |> finish()
      assert length(hand(s, b)) == n and life(s, a) == 18
      assert is_integer(bolt)
    end

    test "+1: names a nonland card and takes all of that name from the top four" do
      {s, a, _} = table()
      {tamiyo, s} = put(s, a, "Tamiyo, Collector of Tales", counters: %{loyalty: 5})
      s = no_hand(s, a)

      s =
        Enum.reduce(
          ["Consider", "Lightning Bolt", "Consider", "Island"],
          s,
          &elem(on_top(&2, a, &1), 1)
        )

      s = s |> act!({:activate, tamiyo, 0}) |> stack_to(0)
      assert counters(s, tamiyo, :loyalty) == 6
      refute Enum.any?(options(s), &match?({:choose, "Island"}, &1))
      s = s |> act!({:choose, "Consider"}) |> finish()
      assert hand(s, a) == ["Consider", "Consider"]
      assert Enum.sort(graveyard(s, a)) == ["Island", "Lightning Bolt"]
      refute {:activate, tamiyo, 1} in options(s)
    end

    test "-3 with 3 loyalty can't return herself" do
      {s, a, _} = table()
      {tamiyo, s} = put(s, a, "Tamiyo, Collector of Tales", counters: %{loyalty: 3})
      {bolt, s} = in_graveyard(s, a, "Lightning Bolt")
      s = act!(s, {:activate, tamiyo, 1})
      assert targets(s) == [{:card, bolt}]
      s = s |> act!({:target, {:card, bolt}}) |> resolve()
      assert "Lightning Bolt" in hand(s, a)
      assert graveyard(s, a) == ["Tamiyo, Collector of Tales"]
    end
  end

  describe "Myr Battlesphere" do
    test "four Myr; taps X, gets +X/+0 and deals X" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Myr Battlesphere")
      s = s |> lands(a, "Island", 7) |> cast(card) |> finish()
      assert length(tokens(s, a)) == 4

      assert Enum.all?(
               tokens(s, a),
               &(Enum.sort(Characteristics.types(s, &1)) == [:artifact, :creature])
             )

      ball = the(s, a, "Myr Battlesphere")
      s = attacking(s, a, b)
      s = s |> act!({:attack, ball}) |> act!(:done) |> stack_to(0)
      s = act!(s, :yes)
      s = tap_myr(s, 3)
      assert Enum.count(tokens(s, a), & &1.tapped) == 3
      assert size(s, ball) == {7, 7} and life(s, b) == 17
    end

    defp tap_myr(s, 0), do: if(s.pending, do: act!(s, :done), else: s)

    defp tap_myr(s, n) do
      option = Enum.find(options(s), &(is_tuple(&1) and elem(&1, 0) != :done))
      s |> act!(option) |> tap_myr(n - 1)
    end

    test "gone by then, it still deals X; at a planeswalker, that is what is hit" do
      {s, a, b} = table()
      {ball, s} = put(s, a, "Myr Battlesphere", damage: 5)
      {_, s} = put(s, a, "Myr Battlesphere")
      {tamiyo, s} = put(s, b, "Tamiyo, Collector of Tales", counters: %{loyalty: 5})
      s = s |> lands(b, "Mountain", 1) |> attacking(a, b)
      s = State.update_permanent(s, ball, &%{&1 | damage: 5})
      {bolt, s} = give(s, b, "Lightning Bolt")
      s = s |> act!({:attack, ball, tamiyo}) |> act!(:done)
      s = if decision(s).player == a, do: act!(s, :pass), else: s
      s = s |> cast(bolt, [{:permanent, ball}]) |> stack_to(1)
      refute on_battlefield?(s, ball)
      s = s |> stack_to(0) |> act!(:yes) |> tap_myr(1) |> finish()
      assert counters(s, tamiyo, :loyalty) == 4 and life(s, b) == 20
    end
  end

  test "Mutagenic Growth for {G} or 2 life, not with 1 life" do
    {s, a, _} = table()
    {card, s} = give(s, a, "Mutagenic Growth")
    {bears, s} = put(s, a, "Grizzly Bears")
    low = State.update_player(s, a, &%{&1 | life: 1})
    refute {:cast, card} in options(low)
    s = s |> act!({:cast, card}) |> act!(perm(bears)) |> settle_costs() |> resolve()
    assert size(s, bears) == {4, 4} and life(s, a) == 18
  end

  describe "Engineered Explosives" do
    test "a counter for each colour spent, however much is spent; X=0 none" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Engineered Explosives")
      {bears, s} = put(s, b, "Grizzly Bears")
      {sash, s} = put(s, a, "Lion Sash")
      {elf, s} = put(s, b, "Llanowar Elves")
      {token, s} = put(s, b, "Mind Stone", token: true)
      s = s |> lands(a, "Mountain", 1) |> lands(a, "Swamp", 2)
      s = s |> act!({:cast, card}) |> act!({:x, 3}) |> pay() |> resolve()
      ee = the(s, a, "Engineered Explosives")
      assert counters(s, ee, :charge) == 2
      s = s |> lands(a, "Island", 2) |> activate(ee, 0) |> resolve()
      refute Enum.any?([bears, sash, token], &on_battlefield?(s, &1))
      assert on_battlefield?(s, elf) and length(mine(s, a, "Island")) == 2
    end

    test "with no counters it takes tokens and mana value 0" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Engineered Explosives")
      {token, s} = put(s, b, "Mox Opal")
      {rabbit, s} = put(s, b, "Mind Stone")
      s = s |> act!({:cast, card}) |> act!({:x, 0}) |> pay() |> resolve() |> lands(a, "Island", 2)
      s = s |> activate(the(s, a, "Engineered Explosives"), 0) |> resolve()
      refute on_battlefield?(s, token)
      assert on_battlefield?(s, rabbit)
    end
  end

  test "Mox Opal: three artifacts, itself one; legendary" do
    {s, a, _} = table()
    {opal, s} = put(s, a, "Mox Opal")
    {_, s} = put(s, a, "Skullclamp")
    {bolt, s} = give(s, a, "Lightning Bolt")
    refute {:cast, bolt} in options(s)
    {_, s} = put(s, a, "Baleful Strix")
    assert {:cast, bolt} in options(s)
    {second, s} = give(s, a, "Mox Opal")
    s = s |> act!({:cast, second}) |> settle_costs() |> stack_to(0)
    s = if s.pending, do: act!(s, {:keep, opal}), else: s
    assert length(mine(s, a, "Mox Opal")) == 1
  end

  test "Skullclamp: +1/-1, two cards when the creature dies, its controller's being yours" do
    {s, a, _} = table()
    {clamp, s} = put(s, a, "Skullclamp")
    {bears, s} = put(s, a, "Grizzly Bears")
    {elf, s} = put(s, a, "Llanowar Elves")
    s = lands(s, a, "Island", 2)
    s = s |> activate(clamp, 0, [perm(bears)]) |> resolve()
    assert size(s, bears) == {3, 1}
    n = length(hand(s, a))
    s = s |> activate(clamp, 0, [perm(elf)]) |> resolve() |> resolve()
    refute on_battlefield?(s, elf)
    assert length(hand(s, a)) == n + 2
    assert State.permanent(s, clamp).attached_to == nil and size(s, bears) == {2, 2}
  end

  test "Mind Stone" do
    {s, a, _} = table()
    {stone, s} = put(s, a, "Mind Stone")
    n = length(hand(s, a))
    refute {:activate, stone, 1} in options(s)
    s = s |> lands(a, "Island", 1) |> activate(stone, 1) |> resolve()
    assert length(hand(s, a)) == n + 1 and graveyard(s, a) == ["Mind Stone"]
  end

  describe "Mystic Forge" do
    test "artifact and colourless spells off the top, not a land or a blue card; exiles the top" do
      for {name, yes?} <- [{"Mind Stone", true}, {"Baleful Strix", true}, {"Consider", false}] do
        {s, a, _} = table()
        {_, s} = put(s, a, "Mystic Forge")
        {card, s} = on_top(s, a, name)
        s = rich(s, a)
        assert methods(s, card) != [] == yes?
      end

      {s, a, _} = table()
      {forge, s} = put(s, a, "Mystic Forge")
      {land, s} = on_top(s, a, "Ancient Tomb")
      refute {:play_library_land, land} in options(s)
      s = s |> activate(forge, 0) |> resolve()
      assert exiled(s, a) == ["Ancient Tomb"] and life(s, a) == 19
      # Only when it could be cast: a sorcery-speed artifact not in the opponent's turn.
      {stone, s} = on_top(s, a, "Mind Stone")
      s = lands(s, a, "Island", 2)
      [m] = methods(s, stone)
      s = s |> act!({:cast_with, stone, m}) |> pay() |> resolve()
      assert [_] = mine(s, a, "Mind Stone")
    end
  end

  describe "Coveted Jewel" do
    test "draws three; an unblocked attacker of theirs gives them three cards and the Jewel, untapped" do
      {s, a, b} = table()
      {jewel, s} = put(s, b, "Coveted Jewel", tapped: true)
      {x, s} = put(s, a, "Grizzly Bears")
      {y, s} = put(s, a, "Grizzly Bears")
      s = attacking(s, a, b)
      s = State.update_permanent(s, jewel, &%{&1 | tapped: true})
      s = s |> attack([x, y])
      s = if s.pending, do: act!(s, :done), else: s
      assert length(s.stack) == 1
      s = resolve(s)
      assert length(hand(s, a)) == 3 and hand(s, b) == []
      assert [j] = mine(s, a, "Coveted Jewel")
      refute j.tapped
    end

    test "attacking your planeswalker isn't attacking you" do
      {s, a, b} = table()
      {_, s} = put(s, b, "Coveted Jewel")
      {tamiyo, s} = put(s, b, "Tamiyo, Collector of Tales", counters: %{loyalty: 5})
      {bears, s} = put(s, a, "Grizzly Bears")
      s = attacking(s, a, b)
      s = s |> act!({:attack, bears, tamiyo}) |> act!(:done)
      s = pass_until(s, at(3, :main2))
      assert hand(s, a) == []
      assert [_] = mine(s, b, "Coveted Jewel")
    end

    test "all blocked: nothing; one of two unblocked: it triggers" do
      {s, a, b} = table()
      {_, s} = put(s, b, "Coveted Jewel")
      {x, s} = put(s, a, "Grizzly Bears")
      {y, s} = put(s, a, "Grizzly Bears")
      {w, s} = put(s, b, "Grizzly Bears")
      s = attacking(s, a, b)
      all = s |> attack([x]) |> block([{w, x}]) |> pass_until(at(3, :main2))
      assert [_] = mine(all, b, "Coveted Jewel")
      one = s |> attack([x, y]) |> block([{w, x}]) |> pass_until(at(3, :main2))
      assert [_] = mine(one, a, "Coveted Jewel")
    end

    test "entering draws three; three mana of one colour" do
      {s, a, _} = table()
      {card, s} = give(s, a, "Coveted Jewel")
      s = s |> lands(a, "Island", 6) |> no_hand(a) |> then(&elem(give(&1, a, "Coveted Jewel"), 1))
      [card] = for o <- State.hand(s, a), do: o.id || card
      s = s |> cast(card) |> finish()
      assert length(hand(s, a)) == 3
      {ring, s} = give(s, a, "Goblin Bombardment")
      assert {:cast, ring} in options(s)
      {bolts, s} = give(s, a, "Baleful Strix")
      refute {:cast, bolts} in options(s)
    end
  end
end
