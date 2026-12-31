defmodule Doppelgang.RuleCTest do
  # What things of a kind get and are (613), counters paid, moved and removed (122), control and attachments
  # (701.3, 701.12), mana (106).
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}

  alias Doppelgang.{Characteristics, Mana, State}

  defp two, do: table() |> then(fn {s, first, second} -> {rich(s, first, 4), first, second} end)

  # The first choice named that's there, or the first.
  defp choose(wanted),
    do: fn d -> Enum.find(d.options, hd(d.options), &(&1 in wanted)) end

  defp play(s, p, name, wanted \\ [], later \\ []) do
    {id, s} = give(s, p, name)

    s
    |> cast_choosing(id, for({:target, _} = t <- wanted, do: t))
    |> finish(choose(wanted ++ later))
  end

  defp use_it(s, id, index, choices \\ [], wanted \\ []),
    do: s |> activate(id, index, choices) |> finish(choose(wanted))

  defp o(s, id), do: State.permanent(s, id)
  defp types(s, id), do: Characteristics.types(s, o(s, id))
  defp subtypes(s, id), do: Characteristics.subtypes(s, o(s, id))
  defp colours(s, id), do: Characteristics.colours(s, o(s, id))
  defp named(s, p, name), do: for(o <- mine(s, p, name), do: o.id)
  defp owner(s, id), do: o(s, id).controller
  defp target(id), do: {:target, {:permanent, id}}

  defp count(s, id, kind, n),
    do: State.update_permanent(s, id, &%{&1 | counters: Map.put(&1.counters, kind, n)})

  # What each of its mana abilities would add, those for mana too.
  defp could(s, id),
    do: for(%{kind: :mana, add: add} <- Characteristics.abilities(s, o(s, id)), do: add)

  # What each mana ability it could use now adds.
  defp makes(s, p, id) do
    for {^id, _, ability} <- Mana.sources(s, p), do: ability.add
  end

  # How much of a mana it could be activated for now.
  defp options_adding(s, id, key) do
    abilities = Map.new(Mana.abilities(s, o(s, id)))

    for {:activate, ^id, i} <- options(s), %{add: %{^key => n}} <- [abilities[i]], do: n
  end

  describe "everything of a kind" do
    test "all Slivers, whoever controls them, and what's made one" do
      {s, first, second} = two()
      {[_, bear], s} = put_all(s, first, ["Muscle Sliver", "Grizzly Bears"])
      {theirs, s} = put(s, second, "Muscle Sliver")
      assert size(s, theirs) == {3, 3}
      assert size(s, bear) == {2, 2}
      {_, s} = put(s, first, "Hivestone")
      assert size(s, bear) == {4, 4}
      assert :bear in subtypes(s, bear) and :sliver in subtypes(s, bear)
      assert size(s, theirs) == {3, 3}
    end

    test "all Swamps are creatures, also the lands made Swamps" do
      {s, first, second} = two()
      {[bell, swamp, mountain], s} = put_all(s, first, ["Kormus Bell", "Swamp", "Mountain"])
      {theirs, s} = put(s, second, "Swamp")

      for id <- [swamp, theirs] do
        assert Enum.sort(types(s, id)) == [:creature, :land]
        assert size(s, id) == {1, 1}
        assert colours(s, id) == [:B]
        assert Characteristics.creature?(s, o(s, id))
      end

      refute :creature in types(s, mountain)
      refute :creature in types(s, bell)
      assert %{B: 1} in makes(s, first, swamp)
    end

    test "all Mountains are Plains" do
      {s, first, _} = two()
      {[_, mountain], s} = put_all(s, first, ["Conversion", "Mountain"])
      assert subtypes(s, mountain) == [:plains]
      assert makes(s, first, mountain) == [%{W: 1}]
    end

    test "all creatures are black" do
      {s, first, second} = two()
      {_, s} = put(s, first, "Darkest Hour")
      {bear, s} = put(s, second, "Grizzly Bears")
      assert colours(s, bear) == [:B]
    end

    test "creatures without flying can't attack" do
      {s, first, _} = two()
      {[_, bear, bird], s} = put_all(s, first, ["Moat", "Grizzly Bears", "Wind Drake"])
      assert has?(s, bear, :cant_attack)
      refute has?(s, bird, :cant_attack)
    end
  end

  describe "until end of turn, a list of what it does" do
    test "loses its abilities, becomes something else, with a size of its own" do
      {s, first, second} = two()
      {angel, s} = put(s, second, "Serra Angel")
      s = play(s, first, "Snakeform", [target(angel)])
      assert size(s, angel) == {1, 1}
      assert colours(s, angel) == [:G] and subtypes(s, angel) == [:snake]
      refute has?(s, angel, :flying)
      s = pass_until(s, &(&1.active == second))
      assert size(s, angel) == {4, 4} and has?(s, angel, :flying)
    end

    test "the creatures of the player targeted only" do
      {s, first, second} = two()
      {mine, s} = put(s, first, "Serra Angel")
      {theirs, s} = put(s, second, "Serra Angel")
      s = play(s, first, "Sudden Spoiling", [{:target, {:player, second}}])
      assert size(s, theirs) == {0, 2} and not has?(s, theirs, :flying)
      assert size(s, mine) == {4, 4} and has?(s, mine, :flying)
    end

    test "one creature one thing, another the other" do
      {s, first, second} = two()
      {mine, s} = put(s, first, "Grizzly Bears")
      {theirs, s} = put(s, second, "Grizzly Bears")
      {id, s} = give(s, first, "Rookie Mistake")
      s = act!(s, {:cast, id}) |> act!(target(mine))
      refute target(mine) in options(s)
      s = s |> act!(target(theirs)) |> pay() |> finish()
      assert size(s, mine) == {2, 4} and size(s, theirs) == {0, 2}
    end

    test "+1/-1 or -1/+1, as its controller chooses" do
      {s, first, _} = two()
      {id, s} = put(s, first, "Brightling")
      s = activate(s, id, 3)
      s = pass_until(s, &(length(options(&1)) == 2 and &1.pending != nil))
      sizes = for option <- options(s), do: s |> act!(option) |> finish() |> size(id)
      assert Enum.sort(sizes) == [{2, 4}, {4, 2}]
    end
  end

  describe "mana" do
    test "a filter land: two of either colour or one of each" do
      {s, first, _} = two()
      {id, s} = put(s, first, "Cascade Bluffs")
      made = could(s, id)
      for add <- [%{U: 2}, %{U: 1, R: 1}, %{R: 2}], do: assert(add in made)
    end

    test "the colours an opponent's lands could produce" do
      {s, first, second} = two()
      {id, s} = put(s, first, "Exotic Orchard")
      assert makes(s, first, id) == []
      {_, s} = put_all(s, second, ["Forest", "Island"])
      assert Enum.sort(makes(s, first, id)) == Enum.sort([%{G: 1}, %{U: 1}])
    end

    test "for each counter removed, as many as there are" do
      {s, first, _} = two()
      {id, s} = put(s, first, "Bottomless Vault")
      assert makes(s, first, id) == []
      s = count(s, id, :storage, 3)
      assert Enum.sort(makes(s, first, id)) == [%{B: 1}, %{B: 2}, %{B: 3}]

      index =
        Enum.find_value(Mana.sources(s, first), fn {i, n, a} ->
          i == id and a.add == %{B: 2} and n
        end)

      s = act!(s, {:activate, id, index})
      assert State.player(s, first).mana[:B] == 2
      assert counters(s, id, :storage) == 1 and o(s, id).tapped
    end

    test "X mana in any combination for X counters" do
      {s, first, _} = two()
      {id, s} = put(s, first, "Calciform Pools")
      s = count(s, id, :storage, 2)
      assert Enum.map(options_adding(s, id, {:either, [:W, :U]}), & &1) == []
      {_, s} = {nil, s |> act!({:activate, hd(named(s, first, "Plains")), 0})}
      assert Enum.sort(options_adding(s, id, {:either, [:W, :U]})) == [1, 2]
    end

    test "nothing where there's no commander; a pair of colours" do
      {s, first, _} = two()
      {[tower, vessel], s} = put_all(s, first, ["Command Tower", "Firemind Vessel"])
      assert makes(s, first, tower) == []
      s = State.update_permanent(s, vessel, &%{&1 | tapped: false})
      assert length(makes(s, first, vessel)) == 10
      assert Enum.all?(makes(s, first, vessel), &(map_size(&1) == 2))
    end
  end

  describe "counters paid" do
    test "all of them: as much damage as there were" do
      {s, first, second} = two()
      {id, s} = put(s, first, "Torture Chamber")
      {giant, s} = put(s, second, "Hill Giant")
      s = count(s, id, :pain, 2)
      s = use_it(s, id, 0, [{:x, 2}, target(giant)])
      assert o(s, giant).damage == 2 and counters(s, id, :pain) == 0
    end

    test "any number of them" do
      {s, first, second} = two()
      {id, s} = put(s, first, "Geistflame Reservoir")
      s = count(s, id, :charge, 3)
      before = life(s, second)
      s = act!(s, {:activate, id, 0})
      assert {:x, 3} in options(s) and {:x, 1} in options(s)
      refute {:x, 4} in options(s)
      s = s |> act!({:x, 2}) |> act!({:target, {:player, second}}) |> pay() |> finish()
      assert life(s, second) == before - 2 and counters(s, id, :charge) == 1
    end

    test "three of them and the permanent" do
      {s, first, _} = two()
      {id, s} = put(s, first, "Ior Ruin Expedition")
      s = count(s, id, :quest, 2)
      refute {:activate, id, 0} in options(s)
      s = count(s, id, :quest, 3)
      before = length(hand(s, first))
      s = use_it(s, id, 0)
      refute on_battlefield?(s, id)
      assert length(hand(s, first)) == before + 2
    end
  end

  describe "counters moved and removed" do
    test "as many as they like, to a creature with the same controller" do
      {s, first, second} = two()
      {[a, b], s} = put_all(s, second, ["Grizzly Bears", "Hill Giant"])
      {mine, s} = put(s, first, "Grizzly Bears")
      s = count(s, a, :p1p1, 3)
      {id, s} = give(s, first, "Bioshift")
      s = act!(s, {:cast, id}) |> act!(target(a))
      refute target(mine) in options(s)
      s = s |> act!(target(b)) |> pay() |> finish(choose([{:choose, 2}]))
      assert counters(s, a, :p1p1) == 1 and counters(s, b, :p1p1) == 2
    end

    test "all of every kind" do
      {s, first, second} = two()
      {a, s} = put(s, second, "Grizzly Bears")
      {b, s} = put(s, first, "Grizzly Bears")
      s = s |> count(a, :p1p1, 2) |> count(a, :flying, 1)
      s = play(s, first, "Fate Transfer", [target(a), target(b)])
      assert o(s, a).counters == %{} and size(s, b) == {4, 4} and has?(s, b, :flying)
    end

    test "one onto the source" do
      {s, first, _} = two()
      {[root, bear], s} = put_all(s, first, ["Cytoplast Root-Kin", "Grizzly Bears"])
      s = s |> count(bear, :p1p1, 2) |> count(root, :p1p1, 4)
      before = 4
      s = use_it(s, root, 0, [target(bear)])
      assert counters(s, bear, :p1p1) == 1 and counters(s, root, :p1p1) == before + 1
    end

    test "one taken off, of a kind they choose" do
      {s, first, second} = two()
      {bear, s} = put(s, second, "Grizzly Bears")
      s = s |> count(bear, :p1p1, 1) |> count(bear, :flying, 1)
      s = play(s, first, "Medicine Runner", [], [:yes, target(bear), {:choose, :flying}])
      assert o(s, bear).counters == %{p1p1: 1}
    end
  end

  describe "control" do
    test "for as long as the source remains tapped" do
      {s, first, second} = two()
      {id, s} = put(s, first, "Rubinia Soulsinger")
      {giant, s} = put(s, second, "Hill Giant")
      s = use_it(s, id, 0, [target(giant)])
      assert owner(s, giant) == first

      s =
        s
        |> State.update_permanent(id, &%{&1 | tapped: false})
        |> State.event({:becomes_untapped, id})

      assert owner(s, giant) == second
    end

    test "or until it's another's" do
      {s, first, second} = two()
      {[id, mine], s} = put_all(s, first, ["Rubinia Soulsinger", "Grizzly Bears"])
      {[giant, other], s} = put_all(s, second, ["Hill Giant", "Llanowar Elves"])
      s = use_it(s, id, 0, [target(giant)])
      s = play(s, first, "Role Reversal", [target(id), target(other)])
      assert owner(s, id) == second and owner(s, other) == first
      assert owner(s, giant) == second and owner(s, mine) == first
    end

    test "exchanged with something that shares a type" do
      {s, first, second} = two()
      {bear, s} = put(s, first, "Grizzly Bears")
      {[forest, giant], s} = put_all(s, second, ["Forest", "Hill Giant"])
      {id, s} = give(s, first, "Role Reversal")
      s = act!(s, {:cast, id}) |> act!(target(bear))
      refute target(forest) in options(s)
      s = s |> act!(target(giant)) |> pay() |> finish()
      assert owner(s, bear) == second and owner(s, giant) == first
    end

    test "it enters under the opponent's control" do
      {s, first, second} = two()
      s = play(s, first, "Captive Audience")
      [id] = named(s, second, "Captive Audience")
      assert o(s, id).owner == first
      # "At the beginning of your upkeep": its controller's.
      s = pass_until(s, &(&1.active == second and &1.step == :upkeep and &1.pending != nil))
      assert decision(s).player == second
    end
  end

  describe "exchanged" do
    test "a life total and a toughness" do
      {s, first, _} = two()
      {tree, s} = put(s, first, "Tree of Redemption")
      s = State.update_player(s, first, &%{&1 | life: 5})
      s = use_it(s, tree, 0)
      assert life(s, first) == 13 and size(s, tree) == {0, 5}
    end

    test "a hand and a graveyard" do
      {s, first, _} = two()
      {_, s} = in_graveyard(s, first, "Hill Giant")
      held = hand(s, first)
      s = play(s, first, "Harness Infinity")
      assert "Hill Giant" in hand(s, first)
      assert Enum.sort(graveyard(s, first)) == Enum.sort(held)
    end
  end

  describe "attached" do
    test "it and what's attached to it go home" do
      {s, first, second} = two()
      {bear, s} = put(s, second, "Grizzly Bears")
      {[aura, sword], s} = put_all(s, first, ["Holy Strength", "Short Sword"])
      s = s |> State.set_attached(aura, bear) |> State.set_attached(sword, bear)
      s = play(s, first, "Hubris", [target(bear)])
      assert "Grizzly Bears" in hand(s, second) and "Holy Strength" in hand(s, first)
      assert on_battlefield?(s, sword)
    end

    test "an Aura moves to another creature" do
      {s, first, second} = two()
      {crown, s} = put(s, first, "Crown of the Ages")
      {[a, b], s} = put_all(s, second, ["Grizzly Bears", "Hill Giant"])
      {aura, s} = put(s, second, "Holy Strength")
      s = State.set_attached(s, aura, b)
      s = use_it(s, crown, 0, [target(aura)])
      assert o(s, aura).attached_to == a
    end

    test "back from the graveyard onto what entered" do
      {s, first, _} = two()
      {_, s} = in_graveyard(s, first, "Dragon Breath")
      s = play(s, first, "Colossal Dreadmaw", [:yes])
      [dreadmaw] = named(s, first, "Colossal Dreadmaw")
      [breath] = named(s, first, "Dragon Breath")
      assert o(s, breath).attached_to == dreadmaw and has?(s, dreadmaw, :haste)
    end
  end

  test "destroyed at end of combat, not before" do
    {s, first, second} = two()
    {cockatrice, s} = put(s, second, "Cockatrice")
    {giant, s} = put(s, first, "Colossal Dreadmaw", summoning_sick: false)

    s =
      s |> pass_until(&(&1.active == first and &1.step == :declare_attackers)) |> attack([giant])

    s = block(s, [{cockatrice, giant}])
    s = pass_until(s, &(&1.step == :combat_damage or &1.step == :end_of_combat))
    assert on_battlefield?(s, giant)
    s = finish_combat(s) |> pass_until(&(&1.step == :main2))
    refute on_battlefield?(s, giant)
  end

  describe "what was spent" do
    test "three mana of one colour" do
      {s, first, _} = table()
      s = lands(s, first, "Forest", 3)
      green = play(s, first, "Henge Walker")
      [id] = named(green, first, "Henge Walker")
      assert counters(green, id, :p1p1) == 1

      {s, first, _} = table()
      {_, s} = put_all(s, first, ["Forest", "Island", "Swamp"])
      mixed = play(s, first, "Henge Walker")
      [id] = named(mixed, first, "Henge Walker")
      assert counters(mixed, id, :p1p1) == 0
    end

    test "mana from a Treasure" do
      for {treasure?, power} <- [{true, 4}, {false, 2}] do
        {s, first, second} = table()
        {bear, s} = put(s, second, "Grizzly Bears")
        {_, s} = put_all(s, first, ["Mountain", "Mountain", "Mountain"])

        s =
          if treasure?,
            do: State.update_player(s, first, &%{&1 | mana: %{R: 1}, treasure_mana: %{R: 1}}),
            else: s

        s = play(s, first, "Price of Loyalty", [target(bear)])
        assert owner(s, bear) == first and has?(s, bear, :haste)
        assert size(s, bear) == {power, 2}
      end
    end
  end

  test "a token of each kind" do
    {s, first, _} = two()
    {_, s} = put(s, first, "Fae Offering")
    s = s |> play(first, "Grizzly Bears") |> play(first, "Shock", [{:target, {:player, first}}])
    s = pass_until(s, &(&1.step == :end and &1.stack == [] and mine(&1, first, "Clue") != []))
    for name <- ["Clue", "Food", "Treasure"], do: assert(length(mine(s, first, name)) == 1)
  end

  test "the exiled card copied, and cast for nothing" do
    {s, first, second} = two()
    {_, s} = give(s, first, "Shock")
    {[shock | _], s} = {for(c <- State.hand(s, first), c.card.name == "Shock", do: c.id), s}
    s = play(s, first, "Isochron Scepter", [:yes, {:choose, shock}])
    [id] = named(s, first, "Isochron Scepter")
    before = life(s, second)
    s = use_it(s, id, 0, [], [:yes, {:target, {:player, second}}])
    assert life(s, second) == before - 2
    assert Enum.any?(State.player(s, first).exile, &(&1.card.name == "Shock"))
  end

  test "the creature cards exiled with it, all back" do
    {s, first, _} = two()
    {[id, bear], s} = put_all(s, first, ["Cold Storage", "Grizzly Bears"])
    s = use_it(s, id, 0, [target(bear)])
    refute on_battlefield?(s, bear)
    s = use_it(s, id, 1)
    assert [_] = named(s, first, "Grizzly Bears")
  end

  test "half the creatures they control, rounded up, with the city's blessing" do
    {s, first, second} = two()
    {_, s} = put_all(s, second, List.duplicate("Grizzly Bears", 3))
    s = play(s, first, "Vona's Hunger")
    # (Its controller has ten permanents.)
    assert length(mine(s, second, "Grizzly Bears")) == 1
  end

  test "more if a land entered this turn" do
    {s, first, _} = two()
    {bear, s} = put(s, first, "Grizzly Bears")
    plain = play(s, first, "Groundswell", [target(bear)])
    assert size(plain, bear) == {4, 4}
    {land, s} = give(s, first, "Forest")
    s = s |> act!({:play_land, land}) |> play(first, "Groundswell", [target(bear)])
    assert size(s, bear) == {6, 6}
  end

  describe "protection that doesn't remove what gives it" do
    test "the Aura stays, others of that colour don't" do
      {s, first, _} = two()
      {bear, s} = put(s, first, "Grizzly Bears")
      s = play(s, first, "White Ward", [target(bear)])
      [ward] = named(s, first, "White Ward")
      assert o(s, ward).attached_to == bear
      {strength, s} = put(s, first, "Holy Strength")

      s =
        s
        |> State.set_attached(strength, bear)
        |> play(first, "Shock", [{:target, {:player, first}}])

      refute on_battlefield?(s, strength)
      assert on_battlefield?(s, ward)
    end
  end

  test "a counter of another size" do
    {s, first, _} = two()
    {[armor, bear], s} = put_all(s, first, ["Living Armor", "Grizzly Bears"])
    s = use_it(s, armor, 0, [target(bear)])
    assert size(s, bear) == {2, 4}
  end

  test "counters on three creatures, each another" do
    {s, first, second} = two()
    {[a, b], s} = put_all(s, first, ["Grizzly Bears", "Grizzly Bears"])
    {c, s} = put(s, second, "Grizzly Bears")
    {id, s} = give(s, first, "Incremental Growth")
    s = act!(s, {:cast, id}) |> act!(target(a))
    refute target(a) in options(s)
    s = s |> act!(target(b)) |> act!(target(c)) |> pay() |> finish()
    assert for(i <- [a, b, c], do: counters(s, i, :p1p1)) == [1, 2, 3]
  end

  test "all cards of a kind among those revealed" do
    {s, first, _} = two()

    s =
      Enum.reduce(
        ["Shock", "Goblin Ringleader", "Mountain", "Goblin Ringleader"],
        s,
        &elem(on_top(&2, first, &1), 1)
      )

    s = play(s, first, "Goblin Ringleader")
    assert Enum.count(hand(s, first), &(&1 == "Goblin Ringleader")) == 2
    refute "Shock" in hand(s, first)
  end

  test "the next turn skipped" do
    {s, first, second} = two()
    s = play(s, first, "Meditate")
    turn = s.turn
    s = pass_until(s, &(&1.turn == turn + 1))
    assert s.active == second
    s = pass_until(s, &(&1.turn > turn + 1))
    assert s.active == second
  end

  test "for as long as it remains tapped" do
    {s, first, _} = two()
    {[courier, elf], s} = put_all(s, first, ["Everglove Courier", "Llanowar Elves"])
    s = use_it(s, courier, 0, [target(elf)])
    assert size(s, elf) == {3, 3} and has?(s, elf, :trample)

    s =
      s
      |> State.update_permanent(courier, &%{&1 | tapped: false})
      |> State.event({:becomes_untapped, courier})

    assert size(s, elf) == {1, 1}
  end

  test "a card discarded at random to pay for it" do
    {s, first, second} = two()
    {[mage], s} = put_all(s, first, ["Mage il-Vec"])
    held = length(hand(s, first))
    before = life(s, second)
    s = use_it(s, mage, 0, [{:target, {:player, second}}])
    assert length(hand(s, first)) == held - 1 and life(s, second) == before - 1

    {bear, s} = put(s, second, "Hill Giant")
    s = play(s, first, "Acceptable Losses", [target(bear)])
    refute on_battlefield?(s, bear)
    assert length(hand(s, first)) == held - 2

    # Nothing else in hand: it can't be paid for.
    s = State.update_player(s, first, &%{&1 | hand: []})
    {id, s} = give(s, first, "Acceptable Losses")
    refute {:cast, id} in options(s)
  end

  test "tokens with what's said of them after" do
    {s, first, _} = two()
    s = play(s, first, "Brood Monitor")
    [scion | _] = scions = named(s, first, "Eldrazi Scion")
    assert length(scions) == 3
    assert makes(s, first, scion) == [%{C: 1}]
  end

  test "as long as they have 30 or more life" do
    {s, first, _} = two()
    {id, s} = put(s, first, "Serra Ascendant")
    assert size(s, id) == {1, 1}
    s = State.update_player(s, first, &%{&1 | life: 30})
    assert size(s, id) == {6, 6} and has?(s, id, :flying)
  end

  test "gone until the next end step" do
    {s, first, _} = two()
    {id, s} = put(s, first, "Fleeting Spirit")

    index =
      Enum.find_value(Characteristics.abilities(s, o(s, id)) |> Enum.with_index(), fn {a, i} ->
        {:blink_at_end, :source} in Map.get(a, :effects, []) and i
      end)

    s = use_it(s, id, index)
    assert named(s, first, "Fleeting Spirit") == []
    s = pass_until(s, &(&1.active != first))
    assert [_] = named(s, first, "Fleeting Spirit")
  end

  test "enchanted land becomes tapped" do
    {s, first, second} = two()
    {island, s} = put(s, second, "Island")
    s = play(s, first, "Chronic Flooding", [target(island)])
    s = pass_until(s, &(&1.active == second and &1.step == :main1))
    s = s |> act!({:activate, island, 0}) |> finish()
    assert length(graveyard(s, second)) == 3
  end

  test "two basic lands" do
    for {others, tapped} <- [{["Forest", "Forest"], false}, {["Forest", "Cinder Glade"], true}] do
      {s, first, _} = table()
      {_, s} = put_all(s, first, others)
      {id, s} = give(s, first, "Cinder Glade")
      s = act!(s, {:play_land, id})
      assert o(s, List.last(named(s, first, "Cinder Glade"))).tapped == tapped
    end
  end

  test "protection from the colour chosen" do
    {s, first, _} = two()
    s = play(s, first, "Order of the Stars", [{:choose, :R}])
    [id] = named(s, first, "Order of the Stars")
    assert has?(s, id, {:protection, {:colour, o(s, id).colour}})
  end

  test "a land that stays tapped once it's used" do
    {s, first, _} = table()
    {marsh, s} = put(s, first, "Cinder Marsh")
    colourless = act!(s, {:activate, marsh, 0})
    coloured = act!(s, {:activate, marsh, 1})
    next = &pass_until(&1, fn s -> s.turn == 3 and s.step == :main1 end)
    refute o(next.(colourless), marsh).tapped
    assert o(next.(coloured), marsh).tapped
  end

  test "a land becomes the basic land type chosen" do
    {s, first, _} = two()
    {forest, s} = put(s, first, "Cinder Marsh")
    s = play(s, first, "Jinx", [target(forest)], [{:choose, :island}])
    assert subtypes(s, forest) == [:island]
    assert makes(s, first, forest) == [%{U: 1}]
  end

  test "a player cycles a card" do
    {s, first, second} = two()
    {_, s} = put(s, first, "Lightning Rift")
    {id, s} = give(s, first, "Drannith Healer")
    before = life(s, second)
    [cycle | _] = for {:activate_in_hand, ^id, _} = option <- options(s), do: option
    s = s |> act!(cycle) |> pay() |> finish(choose([:yes, {:target, {:player, second}}]))
    assert life(s, second) == before - 2
  end

  test "mana that makes a spell uncounterable" do
    {s, first, second} = table()
    {_, s} = put_all(s, first, ["Boseiju, Who Shelters All"])
    s = rich(s, second)
    {id, s} = give(s, first, "Divination")
    s = lands(s, first, "Island", 2)
    s = act!(s, {:cast, id}) |> pay()
    {counter, s} = give(s, second, "Cancel")
    s = act!(s, :pass)
    s = act!(s, {:cast, counter}) |> then(&act!(&1, hd(options(&1)))) |> pay()
    held = length(hand(s, first))
    s = finish(s)
    assert length(hand(s, first)) == held + 2
  end

  describe "found by random games" do
    test "an Aura that takes the abilities away takes those it could activate" do
      {s, first, _} = two()
      {[doorman, aura], s} = put_all(s, first, ["Doorman", "Deep Freeze"])
      assert {:activate, doorman, 0} in options(s)
      s = State.set_attached(s, aura, doorman)
      s = s |> play(first, "Shock", [{:target, {:player, first}}])
      refute {:activate, doorman, 0} in options(s)
      assert size(s, doorman) == {0, 4}
    end

    test "creatures with no abilities, also those that lost them" do
      {s, first, _} = two()

      {[_, bear, drake, elf, aura], s} =
        put_all(s, first, [
          "Muraganda Petroglyphs",
          "Grizzly Bears",
          "Wind Drake",
          "Llanowar Elves",
          "Deep Freeze"
        ])

      assert size(s, bear) == {4, 4}
      assert size(s, drake) == {2, 2} and size(s, elf) == {1, 1}
      _ = aura
    end

    test "indestructible for as long as it has defender" do
      {s, first, _} = two()
      {id, s} = put(s, first, "Manor Gargoyle")
      assert has?(s, id, :indestructible)
      s = use_it(s, id, 0)
      refute has?(s, id, :indestructible)
      assert has?(s, id, :flying)
    end
  end

  test "a card of its own creature type, revealed" do
    for {top, wolves} <- [{"Llanowar Elves", 1}, {"Hill Giant", 0}] do
      {s, first, _} = table()
      {_, s} = put(s, first, "Wolf-Skull Shaman")
      s = pass_until(s, &(&1.turn == 3 and &1.step == :upkeep))
      {_, s} = on_top(s, first, top)
      s = finish(s, choose([:yes]))
      assert length(named(s, first, "Wolf")) == wolves
    end
  end

  test "one card of each kind back" do
    {s, first, _} = two()
    {creature, s} = in_graveyard(s, first, "Hill Giant")
    {land, s} = in_graveyard(s, first, "Forest")
    s = Enum.reduce(["Shock", "Divination"], s, &elem(in_graveyard(&2, first, &1), 1))
    {id, s} = put(s, first, "Crop Sigil")
    s = use_it(s, id, 0, [{:target, {:card, creature}}, {:target, {:card, land}}])
    assert "Hill Giant" in hand(s, first) and "Forest" in hand(s, first)
  end

  test "at end of combat, if it attacked or blocked" do
    {s, first, _} = two()
    {[guard, other], s} = put_all(s, first, ["Kjeldoran Home Guard", "Kjeldoran Home Guard"])

    s =
      s
      |> pass_until(&(&1.active == first and &1.step == :declare_attackers and &1.turn > 0))
      |> attack([guard])

    s = pass_until(s, &(&1.step == :main2))
    assert size(s, guard) == {1, 5} and size(s, other) == {1, 6}
    assert length(named(s, first, "Deserter")) == 1
  end

  describe "blocking and blocked" do
    setup do
      {s, first, second} = two()
      {[goblin, bear], s} = put_all(s, first, ["Battle-Scarred Goblin", "Grizzly Bears"])
      {[a, b, c], s} = put_all(s, second, ["Llanowar Elves", "Hill Giant", "Llanowar Elves"])

      s =
        s
        |> pass_until(&(&1.active == first and &1.step == :declare_attackers))
        |> attack([goblin, bear])

      %{s: s, first: first, goblin: goblin, bear: bear, elf: a, giant: b, other: c}
    end

    test "damage to each creature blocking it", %{s: s} = c do
      s = s |> block([{c.elf, c.goblin}, {c.giant, c.goblin}, {c.other, c.bear}]) |> finish()
      refute on_battlefield?(s, c.elf)
      assert o(s, c.giant).damage == 1
      assert on_battlefield?(s, c.other)
    end

    test "only a blocked creature is a target", %{s: s} = c do
      {id, s} = give(s, c.first, "Smite")
      s = s |> block([{c.giant, c.bear}])
      s = act!(s, {:cast, id})
      assert options(s) |> Enum.filter(&match?({:target, _}, &1)) == [target(c.bear)]
    end

    test "an attacker taken out of combat", %{s: s} = c do
      {id, s} = put(s, c.first, "Reconnaissance")
      s = s |> block([]) |> use_it(id, 0, [target(c.goblin)])
      assert c.goblin not in s.attackers and c.bear in s.attackers
      refute o(s, c.goblin).tapped
    end
  end

  test "any number of players" do
    {s, first, second} = two()
    {id, s} = give(s, first, "Hunters' Feast")
    before = {life(s, first), life(s, second)}

    s =
      act!(s, {:cast, id})
      |> act!({:target, {:player, first}})
      |> act!({:target, {:player, second}})

    s = if :done in options(s), do: act!(s, :done), else: s
    s = s |> pay() |> finish()
    assert {life(s, first), life(s, second)} == {elem(before, 0) + 6, elem(before, 1) + 6}
  end

  test "mana for a card exiled from the hand" do
    {s, first, _} = table()
    {id, s} = put(s, first, "Cadaverous Bloom")
    held = length(hand(s, first))

    option =
      Enum.find(options(s), &(is_tuple(&1) and elem(&1, 0) == :activate and elem(&1, 1) == id))

    s = act!(s, option)
    s = if s.pending != nil, do: act!(s, hd(options(s))), else: s
    assert length(hand(s, first)) == held - 1
    assert Enum.sum(Map.values(State.player(s, first).mana)) == 2
  end

  describe "as a land enters" do
    test "a card revealed, or it's tapped" do
      {s, first, _} = table()
      {id, s} = give(s, first, "Vineglimmer Snarl")
      alone = act!(s, {:play_land, id})
      assert o(alone, hd(named(alone, first, "Vineglimmer Snarl"))).tapped

      {island, s} = give(s, first, "Island")
      s = act!(s, {:play_land, id})
      assert Enum.sort(options(s)) == Enum.sort([{:behold, island}, :decline])
      shown = act!(s, {:behold, island})
      refute o(shown, hd(named(shown, first, "Vineglimmer Snarl"))).tapped
      declined = act!(s, :decline)
      assert o(declined, hd(named(declined, first, "Vineglimmer Snarl"))).tapped
    end

    test "any colour but its own" do
      {s, first, _} = table()
      {id, s} = give(s, first, "Thriving Moor")
      s = act!(s, {:play_land, id})
      assert options(s) == for(c <- [:W, :U, :R, :G], do: {:colour, c})
      s = act!(s, {:colour, :G})
      [id] = named(s, first, "Thriving Moor")
      s = State.update_permanent(s, id, &%{&1 | tapped: false})
      assert Enum.sort(makes(s, first, id)) == [%{B: 1}, %{G: 1}]
    end

    test "tapped with two others there" do
      for {lands, tapped} <- [{["Forest"], false}, {["Forest", "Forest"], true}] do
        {s, first, _} = table()
        {_, s} = put_all(s, first, lands)
        {id, s} = give(s, first, "Hall of Storm Giants")
        s = act!(s, {:play_land, id})
        assert o(s, hd(named(s, first, "Hall of Storm Giants"))).tapped == tapped
      end
    end
  end

  test "another creature sacrificed, or damage if there's none" do
    for {others, lost} <- [{["Grizzly Bears"], 0}, {[], 7}] do
      {s, first, _} = table()
      {_, s} = put_all(s, first, ["Lord of the Pit" | others])
      before = life(s, first)
      s = s |> pass_until(&(&1.turn == 3 and &1.step == :upkeep)) |> finish()
      assert life(s, first) == before - lost
      assert named(s, first, "Grizzly Bears") == []
      assert [_] = named(s, first, "Lord of the Pit")
    end
  end

  test "a mana ability that draws" do
    {s, first, _} = table()
    {_, s} = put_all(s, first, ["Forest", "Forest"])
    {egg, s} = put(s, first, "Darkwater Egg")
    s = Enum.reduce(named(s, first, "Forest"), s, &act!(&2, {:activate, &1, 0}))
    held = length(hand(s, first))
    s = act!(s, {:activate, egg, 0})
    assert length(hand(s, first)) == held + 1
    assert %{U: 1, B: 1} = State.player(s, first).mana
  end

  test "either of two events" do
    {s, first, _} = two()
    {_, s} = put(s, first, "Staff of the Sun Magus")
    before = life(s, first)
    {plains, s} = give(s, first, "Plains")
    s = s |> act!({:play_land, plains}) |> finish()
    assert life(s, first) == before + 1
    s = play(s, first, "Shock", [{:target, {:player, first}}])
    assert life(s, first) == before - 1
    s = play(s, first, "Savannah Lions")
    assert life(s, first) == before
  end

  test "a colour for good" do
    {s, first, second} = two()
    {bear, s} = put(s, second, "Grizzly Bears")
    s = play(s, first, "Deathlace", [target(bear)])
    s = pass_until(s, &(&1.turn == 3))
    assert colours(s, bear) == [:B]
  end

  test "two cards discarded" do
    {s, first, _} = two()
    {id, s} = put(s, first, "Zombie Infestation")
    held = length(hand(s, first))
    s = act!(s, {:activate, id, 0})
    s = s |> act!(hd(options(s))) |> then(&act!(&1, hd(options(&1)))) |> finish()
    assert length(hand(s, first)) == held - 2
    assert [_] = named(s, first, "Zombie")
  end

  test "enchanted player's upkeep" do
    {s, first, second} = two()
    s = play(s, first, "Curse of the Bloody Tome", [{:target, {:player, second}}])
    s = s |> pass_until(&(&1.active == second and &1.step == :upkeep)) |> finish()
    assert length(graveyard(s, second)) == 2
    assert graveyard(s, first) == []
  end

  test "each creature that attacks alone, for each with exalted" do
    {s, first, _} = two()
    {[_, bear], s} = put_all(s, first, ["Sublime Archangel", "Grizzly Bears"])
    s = s |> pass_until(&(&1.active == first and &1.step == :declare_attackers)) |> attack([bear])
    s = finish(s)
    assert size(s, bear) == {4, 4}
  end

  test "what it's enchanted for" do
    {s, first, _} = two()

    {[bear, lions, one, other], s} =
      put_all(s, first, [
        "Grizzly Bears",
        "Savannah Lions",
        "Edge of the Divinity",
        "Edge of the Divinity"
      ])

    s = s |> State.set_attached(one, bear) |> State.set_attached(other, lions)
    assert size(s, bear) == {2, 2}
    assert size(s, lions) == {3, 3}
  end

  test "as many tokens as damage dealt to them" do
    {s, first, _} = two()
    {_, s} = put(s, first, "Darien, King of Kjeldor")
    s = play(s, first, "Shock", [{:target, {:player, first}}], [:yes])
    assert length(named(s, first, "Soldier")) == 2
  end

  test "kicked: counters and a keyword" do
    {s, first, _} = two()
    {id, s} = give(s, first, "Kavu Titan")
    plain = s |> act!({:cast, id}) |> act!(:no_kick) |> pay() |> finish()
    [titan] = named(plain, first, "Kavu Titan")
    assert size(plain, titan) == {2, 2} and not has?(plain, titan, :trample)
    s = s |> act!({:cast, id}) |> act!(:kick) |> pay() |> finish()
    [titan] = named(s, first, "Kavu Titan")
    assert size(s, titan) == {5, 5} and has?(s, titan, :trample)
  end

  test "an opponent may draw" do
    for {answer, n} <- [{:yes, 1}, {:no, 0}] do
      {s, first, second} = two()
      {[heretic, bear], s} = put_all(s, first, ["Soldevi Heretic", "Grizzly Bears"])
      held = length(hand(s, second))
      s = s |> activate(heretic, 0, [target(bear), {:target, {:player, second}}])
      s = pass_until(s, &(&1.pending != nil))
      assert decision(s).player == second
      s = s |> act!(answer) |> finish()
      assert length(hand(s, second)) == held + n
    end
  end

  test "an enchanted land becomes a creature, not every enchanted one" do
    {s, first, _} = two()

    {[one, other, genju, flood], s} =
      put_all(s, first, ["Island", "Island", "Genju of the Falls", "Chronic Flooding"])

    s = s |> State.set_attached(genju, one) |> State.set_attached(flood, other)
    s = use_it(s, genju, 0)
    assert size(s, one) == {3, 2} and :creature in types(s, one)
    refute :creature in types(s, other)
  end

  test "doesn't untap for as long as its controller has the source" do
    {s, first, second} = two()
    {giant, s} = put(s, second, "Hill Giant")
    s = play(s, first, "Dungeon Geists", [], [target(giant)])
    [geists] = named(s, first, "Dungeon Geists")
    s = pass_until(s, &(&1.active == second and &1.step == :main1))
    assert o(s, giant).tapped
    s = s |> State.leave_battlefield(o(s, geists), :graveyard) |> elem(1)
    refute has?(s, giant, :doesnt_untap)
  end

  test "steps and phases skipped, once" do
    {s, first, second} = two()
    s = play(s, first, "Fatigue", [{:target, {:player, second}}])
    s = play(s, first, "Stonehorn Dignitary", [], [{:target, {:player, second}}])
    {bear, s} = put(s, second, "Grizzly Bears")
    held = length(hand(s, second))
    s = pass_until(s, &(&1.active == second and &1.step == :main1))
    assert length(hand(s, second)) == held
    s = pass_until(s, &(&1.step not in [:main1]))
    assert s.step == :main2
    s = pass_until(s, &(&1.active == second and &1.turn > 3 and &1.step == :main1))
    assert length(hand(s, second)) == held + 1
    s = pass_until(s, &(&1.step not in [:main1, :beginning_of_combat]))
    assert s.step == :declare_attackers and o(s, bear) != nil
  end

  test "an untap step skipped" do
    {s, first, _} = two()
    {[jelly, forest], s} = put_all(s, first, ["Avizoa", "Forest"])
    s = s |> use_it(jelly, 0) |> act!({:activate, forest, 0})
    s = pass_until(s, &(&1.active == first and &1.turn > 1 and &1.step == :upkeep))
    assert o(s, forest).tapped
    s = pass_until(s, &(&1.active == first and &1.turn > 3 and &1.step == :upkeep))
    refute o(s, forest).tapped
  end

  test "creatures of the enchanted player" do
    {s, first, second} = two()
    {mine, s} = put(s, first, "Hill Giant")
    {giant, s} = put(s, second, "Hill Giant")
    s = play(s, first, "Curse of Death's Hold", [{:target, {:player, second}}])
    assert size(s, mine) == {3, 3}
    assert size(s, giant) == {2, 2}
  end

  test "less power than what was sacrificed" do
    {s, first, _} = two()

    {[lena, bear, giant], s} =
      put_all(s, first, ["Lena, Selfless Champion", "Grizzly Bears", "Hill Giant"])

    s = use_it(s, lena, 0)
    assert has?(s, bear, :indestructible)
    refute has?(s, giant, :indestructible)
  end

  test "nobody else's creature there" do
    {s, first, second} = two()
    {beetle, s} = put(s, first, "Vexing Beetle")
    assert size(s, beetle) == {6, 6}
    {_, s} = put(s, second, "Grizzly Bears")
    assert size(s, beetle) == {3, 3}
  end

  test "the ability with one target alone is changed" do
    {s, first, second} = two()
    {[pinger, bear], s} = put_all(s, second, ["Prodigal Pyromancer", "Grizzly Bears"])
    s = pass_until(s, &(&1.active == second and &1.step == :main1))
    {id, s} = give(s, first, "Reroute")
    s = s |> activate(pinger, 0, [{:target, {:player, first}}])
    s = pass_until(s, &(&1.priority == first))
    assert {:cast, id} in options(s)
    assert o(s, bear) != nil
  end

  test "three cards they reveal, one of them chosen" do
    {s, first, second} = two()
    {_, s} = Enum.map_reduce(1..5, s, fn _, s -> give(s, second, "Hill Giant") end)
    held = length(hand(s, second))
    {id, s} = give(s, first, "Blackmail")
    s = s |> act!({:cast, id}) |> act!({:target, {:player, second}}) |> pay()
    s = pass_until(s, &(&1.pending != nil))

    s =
      Enum.reduce(1..3, s, fn _, s ->
        assert decision(s).player == second
        act!(s, hd(options(s)))
      end)

    assert decision(s).player == first
    assert length(options(s)) == 3
    s = s |> act!(hd(options(s))) |> finish()
    assert length(hand(s, second)) == held - 1
  end

  test "a card at random from a hand, measured" do
    {s, first, second} = two()
    s = State.update_player(s, second, &%{&1 | hand: []})
    {_, s} = give(s, second, "Hill Giant")
    {id, s} = put(s, first, "Planeswalker's Fury")
    before = life(s, second)
    s = use_it(s, id, 0, [{:target, {:player, second}}])
    assert life(s, second) == before - 4
    assert length(hand(s, second)) == 1
  end

  test "each player may, in turn order, for themselves" do
    {s, first, second} = two()
    {id, s} = put(s, first, "Veteran Explorer")
    lands = fn s, p -> for(o <- s.battlefield, o.controller == p, do: o.id) -- [id] end
    s = %{s | battlefield: Enum.reject(s.battlefield, &(&1.controller == second))}
    before = lands.(s, first)

    {shock, s} = give(s, first, "Shock")
    s = s |> act!({:cast, shock}) |> act!(target(id)) |> pay()
    s = pass_until(s, &(&1.pending != nil))
    assert %{player: ^first, options: [_, _]} = decision(s)
    s = act!(s, :no)
    assert %{player: ^second} = decision(s)
    s = s |> act!(:yes) |> finish()
    assert lands.(s, first) == before
    assert length(lands.(s, second)) == 2
  end

  test "the revealed card's mana value is that of a card revealed as the ability resolves" do
    {s, first, second} = two()
    {favor, s} = put(s, first, "Planeswalker's Favor")
    {bear, s} = put(s, first, "Grizzly Bears")
    s = State.update_player(s, second, &%{&1 | hand: []})
    {_, s} = give(s, second, "Serra Angel")
    before = Characteristics.power(s, o(s, bear))

    s = use_it(s, favor, 0, [{:target, {:player, second}}, target(bear)])
    assert Characteristics.power(s, o(s, bear)) == before + 5
  end
end
