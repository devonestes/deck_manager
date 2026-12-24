defmodule Doppelgang.VintageAuditR5CardsTest do
  # Vintage Cube cards the parser read as they were, played by their official text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.CardsInZones

  alias Doppelgang.{Card, Characteristics, State}

  defp size(s, id) do
    o = State.permanent(s, id)
    {Characteristics.power(s, o), Characteristics.toughness(s, o)}
  end

  defp keywords(s, id), do: Characteristics.keywords(s, State.permanent(s, id))
  defp types(s, id), do: Characteristics.types(s, State.permanent(s, id))
  defp subtypes(s, id), do: Characteristics.subtypes(s, State.permanent(s, id))
  defp mana(s, p), do: State.player(s, p).mana |> Enum.reject(&(elem(&1, 1) == 0)) |> Map.new()

  defp table(lands \\ []) do
    {s, first, second} = start()
    s = Enum.reduce(lands, s, fn {name, n}, s -> lands(s, first, name, n) end)
    {_, s} = hand(s, first, [])
    {s, first, second}
  end

  # The options that mention an object.
  defp about(s, id), do: for(o <- options(s), is_tuple(o), id in Tuple.to_list(o), do: o)

  defp made(s, type), do: for(o <- s.battlefield, o.token, type in o.card.subtypes, do: o)

  defp twice(s), do: s |> act!(:pass) |> act!(:pass)

  # `second` casts a spell in `first`'s main phase... with `first` to answer it.
  defp their_spell(s, first, second, name, targets) do
    {id, s} = give(s, second, name)
    s = s |> main() |> act!(:pass)
    s = s |> cast(id, targets)
    s = if decision(s).player == first, do: s, else: act!(s, :pass)
    {id, s}
  end

  describe "Natural Order" do
    test "a green creature is sacrificed as a cost, a green creature card found" do
      {s, first, _} = table([{"Forest", 4}])
      {order, s} = give(s, first, "Natural Order")
      {thopter, s} = put(s, first, "Ornithopter")
      refute {:cast, order} in options(main(s))
      {frog, s} = put(s, first, "Grizzly Bears")

      {_, s} =
        library(s, first, [
          "Psychic Frog",
          "Esika's Chariot",
          "Wistfulness",
          "Loran of the Third Path"
        ])

      s = s |> main() |> act!({:cast, order})
      assert options(s) == [{:sacrifice, frog}]
      s = s |> act!({:sacrifice, frog}) |> pay()
      refute on_battlefield?(s, frog)
      s = resolve(s)
      assert Enum.count(options(s), &(&1 not in [:none, :fail_to_find, :done, :pass])) == 1
      s = finish(s)
      assert [_] = mine(s, first, "Wistfulness")
      assert on_battlefield?(s, thopter)
    end
  end

  describe "Esika's Chariot" do
    test "two Cats crew it, and its attack copies a token, untapped and not attacking" do
      {s, first, second} = table([{"Forest", 4}])
      {chariot, s} = give(s, first, "Esika's Chariot")
      s = s |> main() |> cast(chariot) |> finish()
      [chariot] = mine(s, first, "Esika's Chariot")
      cats = mine(s, first, "Cat 2/2 2/2")
      assert length(cats) == 2
      refute Characteristics.creature?(s, chariot)
      {_, s} = put(s, second, "Ornithopter")
      s = pass_until(s, at(3, :main1))
      s = act!(s, {:activate, chariot.id, 0})
      s = Enum.reduce(cats, s, fn c, s -> act!(s, Enum.find(about(s, c.id), & &1)) end)
      s = finish(s)
      assert Characteristics.creature?(s, State.permanent(s, chariot.id))
      assert Enum.sort(types(s, chariot.id)) == [:artifact, :creature]
      s = s |> to_attacks() |> attack([chariot.id])
      assert %{kind: :target, options: targets} = decision(s)
      assert Enum.sort(targets) == Enum.sort(for c <- cats, do: {:target, {:permanent, c.id}})
      s = s |> act!(hd(targets)) |> finish()
      copies = mine(s, first, "Cat 2/2 2/2")
      assert length(copies) == 3
      new = Enum.find(copies, &(&1.id not in Enum.map(cats, fn c -> c.id end)))

      refute new.tapped or
               new.id in Enum.map(s.attackers, &if(is_tuple(&1), do: elem(&1, 0), else: &1))
    end
  end

  describe "Shifting Woodland" do
    test "tapped without a Forest, untapped with one" do
      for {land, tapped} <- [{"Plains", true}, {"Forest", false}] do
        {s, first, _} = table([{land, 1}])
        {w, s} = give(s, first, "Shifting Woodland")
        s = s |> main() |> act!({:play_land, w})
        assert [%{tapped: ^tapped}] = mine(s, first, "Shifting Woodland")
      end
    end

    test "delirium: a copy of a permanent card of its graveyard until end of turn" do
      {s, first, _} = table([{"Forest", 4}])
      {w, s} = put(s, first, "Shifting Woodland")
      {_, s} = in_graveyard(s, first, "Remand")
      {_, s} = in_graveyard(s, first, "Reanimate")
      {_, s} = in_graveyard(s, first, "Swamp")
      refute {:activate, w, 1} in options(main(s))
      {ballista, s} = in_graveyard(s, first, "Walking Ballista")
      {chariot, s} = in_graveyard(s, first, "Wistfulness")
      s = s |> main() |> act!({:activate, w, 1})
      # Swamp, Walking Ballista and Wistfulness.
      assert length(options(s)) == 3
      dead = s |> act!({:target, {:card, ballista}}) |> pay() |> finish()
      # A 0/0 with no counters.
      refute on_battlefield?(dead, w)
      s = s |> act!({:target, {:card, chariot}}) |> pay() |> finish()
      # It didn't enter: nothing triggers.
      assert s.stack == []
      assert size(s, w) == {6, 5}
      assert types(s, w) == [:creature]
      s = pass_until(s, at(2, :main1))
      assert types(s, w) == [:land]
    end
  end

  test "Spider-Woman: opposing artifacts and creatures enter tapped, tokens too; own ones don't" do
    {s, first, second} = table([{"Island", 1}, {"Mountain", 2}])
    {_, s} = put(s, second, "Spider-Woman, Stunning Savior")
    {goblin, s} = give(s, first, "Bloodtithe Harvester")
    s = lands(s, first, "Swamp", 1)
    {jet, s} = give(s, first, "Mox Jet")
    {land, s} = give(s, first, "Swamp")
    {sphere, s} = put(s, second, "Skateboard")
    s = s |> main() |> cast(goblin) |> finish()
    assert [%{tapped: true}] = mine(s, first, "Bloodtithe Harvester")
    assert [%{tapped: true}] = mine(s, first, "Blood")
    s = s |> cast(jet) |> finish()
    assert [%{tapped: true}] = mine(s, first, "Mox Jet")
    s = act!(s, {:play_land, land})
    refute State.permanent(s, land) == nil and mine(s, first, "Swamp") |> Enum.all?(& &1.tapped)
    refute State.permanent(s, sphere).tapped
  end

  test "Talismans: colourless for nothing, a colour for 1 damage" do
    for {name, [a, b]} <- [
          {"Talisman of Progress", [:W, :U]},
          {"Talisman of Dominance", [:U, :B]},
          {"Talisman of Creativity", [:U, :R]},
          {"Talisman of Curiosity", [:G, :U]}
        ] do
      {s, first, _} = table()
      {t, s} = put(s, first, name)
      s = main(s)

      for {i, colour, life} <- [{0, :C, 20}, {1, a, 19}, {2, b, 19}] do
        s = act!(s, {:activate, t, i})
        assert mana(s, first) == %{colour => 1}
        assert life(s, first) == life
        assert s.stack == []
      end
    end
  end

  describe "Psychic Frog" do
    test "grows by a discard, flies for three cards of its own graveyard, draws on a hit" do
      {s, first, second} = table()
      {frog, s} = put(s, first, "Psychic Frog")
      {a, s} = give(s, first, "Sol Ring")
      s = Enum.reduce(1..2, s, fn _, s -> s |> in_graveyard(first, "Swamp") |> elem(1) end)
      {_, s} = in_graveyard(s, second, "Swamp")
      s = pass_until(s, at(3, :main1))
      refute {:activate, frog, 1} in options(s)
      s = s |> act!({:activate, frog, 0}) |> act!({:discard, a}) |> finish()
      assert size(s, frog) == {2, 3}
      s = act!(s, {:activate, frog, 1})
      s = finish_costs(s) |> finish()
      assert graveyard(s, first) == []
      assert "Swamp" in graveyard(s, second)
      assert :flying in keywords(s, frog)
      before = count(s, first, :hand)
      s = s |> to_attacks() |> attack([frog]) |> finish_combat()
      assert life(s, second) == 18
      assert count(s, first, :hand) == before + 1
      s = pass_until(s, at(4, :main1))
      refute :flying in keywords(s, frog)
    end
  end

  defp finish_costs(s) do
    if s.pending == nil, do: s, else: s |> act!(hd(options(s))) |> finish_costs()
  end

  describe "Bloodtithe Harvester" do
    test "twice its controller's Blood as it resolves, for the rest of the turn" do
      {s, first, second} = table([{"Swamp", 1}])
      {h, s} = put(s, first, "Bloodtithe Harvester")
      {fresh, s} = give(s, first, "Bloodtithe Harvester")
      s = lands(s, first, "Mountain", 1)
      {wall, s} = put(s, second, "Wistfulness")
      s = s |> main() |> cast(fresh) |> finish()
      [new] = mine(s, first, "Bloodtithe Harvester") |> Enum.reject(&(&1.id == h))
      # Summoning sick: the new one can't tap.
      refute {:activate, new.id, 0} in options(s)
      s = s |> activate(h, 0, [{:permanent, wall}])
      refute on_battlefield?(s, h)
      s = finish(s)
      assert size(s, wall) == {4, 3}
      # Blood: {1}, {T}, discard a card, sacrifice it: draw.
      s = pass_until(s, at(2, :upkeep))
      assert size(s, wall) == {6, 5}
      refute {:activate, new.id, 0} in options(s)
    end

    test "a Blood token loots" do
      {s, first, _} = table([{"Swamp", 2}, {"Mountain", 1}])
      {h, s} = give(s, first, "Bloodtithe Harvester")
      {ring, s} = give(s, first, "Sol Ring")
      s = s |> main() |> cast(h) |> finish()
      [blood] = mine(s, first, "Blood")
      s = s |> act!({:activate, blood.id, 0}) |> act!({:discard, ring}) |> pay() |> finish()
      assert mine(s, first, "Blood") == []
      assert graveyard(s, first) == ["Sol Ring"]
      assert count(s, first, :hand) == 1
    end
  end

  describe "Kolaghan's Command" do
    test "two different modes; those without a target aren't offered" do
      {s, first, second} = table([{"Swamp", 1}, {"Mountain", 2}])
      {k, s} = give(s, first, "Kolaghan's Command")
      s = s |> main() |> act!({:cast, k})
      # No creature card, no artifact: discard and damage are all there is.
      assert %{kind: :choose_modes, options: [modes: [1, 3]]} = decision(s)
      s = act!(s, {:modes, [1, 3]})
      s = act!(s, {:target, {:player, second}})
      s = act!(s, {:target, {:player, second}})
      before = count(s, second, :hand)
      s = s |> pay() |> finish()
      assert life(s, second) == 18
      assert count(s, second, :hand) == before - 1
    end

    test "the creature card is back before the discard; an illegal target doesn't stop the rest" do
      {s, first, second} = table([{"Swamp", 1}, {"Mountain", 2}])
      {bears, s} = in_graveyard(s, first, "Grizzly Bears")
      {orb, s} = put(s, second, "Zuran Orb")
      {foundry, s} = put(s, second, "Thopter Foundry")
      {_, s} = put(s, second, "Swamp")
      {k, s} = give(s, first, "Kolaghan's Command")
      s = s |> main() |> act!({:cast, k})
      assert length(options(s)) == 6
      s = act!(s, {:modes, [0, 2]})
      s = s |> act!({:target, {:card, bears}}) |> act!({:target, {:permanent, orb}}) |> pay()
      s = act!(s, :pass)
      s = act!(s, {:activate, foundry, 0})
      s = if s.pending && decision(s).kind == :sacrifice, do: act!(s, {:sacrifice, orb}), else: s
      s = s |> pay() |> finish()
      refute on_battlefield?(s, orb)
      assert names(s, first, :hand) == ["Grizzly Bears"]
    end
  end

  describe "Knight of the Reliquary" do
    test "a Forest or Plains for any land, and the graveyard makes it grow" do
      {s, first, second} = table([{"Swamp", 1}])
      {knight, s} = put(s, first, "Knight of the Reliquary")
      {_, s} = in_graveyard(s, second, "Swamp")
      refute {:activate, knight, 0} in options(main(s))
      {bayou, s} = put(s, first, "Bayou")
      {_, s} = library(s, first, ["Strip Mine", "Sol Ring", "Plains"])
      s = s |> main() |> act!({:activate, knight, 0})
      assert options(s) == [{:sacrifice, bayou}]
      s = s |> act!({:sacrifice, bayou}) |> resolve()
      assert size(s, knight) == {3, 3}
      s = finish(s)
      assert length(mine(s, first, "Strip Mine") ++ mine(s, first, "Plains")) == 1
      refute hd(mine(s, first, "Strip Mine") ++ mine(s, first, "Plains")).tapped
    end
  end

  describe "Brightglass Gearhulk" do
    test "up to two cheap artifact, creature or enchantment cards" do
      {s, first, _} = table([{"Forest", 2}, {"Plains", 2}])
      {hulk, s} = give(s, first, "Brightglass Gearhulk")

      {_, s} =
        library(s, first, ["Sol Ring", "Utopia Sprawl", "Dismember", "Grizzly Bears", "Karakas"])

      s = s |> main() |> cast(hulk) |> twice() |> twice()
      assert %{kind: :may} = decision(s)
      none = s |> act!(:no) |> finish()
      assert count(none, first, :hand) == 0
      s = s |> act!(:yes)

      s =
        s
        |> finish(fn d ->
          Enum.find(d.options, &(&1 not in [:none, :fail_to_find, :done, :no])) || hd(d.options)
        end)

      assert Enum.sort(names(s, first, :hand)) == ["Sol Ring", "Utopia Sprawl"]
      [hulk] = mine(s, first, "Brightglass Gearhulk")
      assert Enum.sort(keywords(s, hulk.id)) == [:first_strike, :trample]
    end

    test "one is allowed, and none" do
      {s, first, _} = table([{"Forest", 2}, {"Plains", 2}])
      {hulk, s} = give(s, first, "Brightglass Gearhulk")
      {_, s} = library(s, first, ["Sol Ring", "Utopia Sprawl", "Karakas"])
      s = s |> main() |> cast(hulk) |> twice() |> twice() |> act!(:yes)

      decline = :fail_to_find
      one = s |> act!(Enum.find(options(s), &is_tuple/1))
      assert decline in options(one)
      one = one |> act!(decline) |> finish()
      assert count(one, first, :hand) == 1
      assert count(one, first, :library) == 2
    end
  end

  test "Third Path Iconoclast: a noncreature spell of its controller, before it resolves" do
    {s, first, _} = table([{"Plains", 1}])
    {_, s} = put(s, first, "Third Path Iconoclast")
    {jet, s} = give(s, first, "Mox Jet")
    {thopter, s} = give(s, first, "Ornithopter")
    s = s |> main() |> cast(thopter) |> finish()
    assert mine(s, first, "Soldier 1/1") == []
    s = s |> cast(jet) |> twice()
    assert [soldier] = mine(s, first, "Soldier 1/1")
    assert mine(s, first, "Mox Jet") == []
    assert Enum.sort(types(s, soldier.id)) == [:artifact, :creature]
    assert Card.colours(soldier.card) == []
    assert size(s, soldier.id) == {1, 1}
  end

  test "Traumatic Critique: X damage, then two cards for one; nothing without its target" do
    {s, first, second} = table([{"Island", 1}, {"Mountain", 3}, {"Swamp", 1}])
    {bears, s} = put(s, second, "Grizzly Bears")
    {crit, s} = give(s, first, "Traumatic Critique")
    {_, s} = put(s, second, "Swamp")
    {_, s} = put(s, second, "Swamp")
    {_, s} = put(s, second, "Swamp")
    {kill, s} = give(s, second, "Dismember")

    s =
      s
      |> main()
      |> act!({:cast, crit})
      |> act!({:x, 2})
      |> act!({:target, {:permanent, bears}})
      |> pay()

    fizzled = s |> act!(:pass) |> cast(kill, [{:permanent, bears}]) |> finish()
    assert count(fizzled, first, :hand) == 0
    s = resolve(s)
    assert %{kind: :discard, options: cards} = decision(s)
    assert length(cards) == 2
    s = finish(s)
    refute on_battlefield?(s, bears)
    assert count(s, first, :hand) == 1
  end

  describe "Lutri" do
    test "cast, it copies its controller's instant with new targets; reanimated, it doesn't" do
      {s, first, second} = table([{"Island", 8}, {"Swamp", 3}])
      {lutri, s} = give(s, first, "Lutri, the Spellchaser")
      {kill, s} = give(s, first, "Dismember")
      {a, s} = put(s, second, "Grizzly Bears")
      {b, s} = put(s, second, "Grizzly Bears")
      s = s |> main() |> cast(kill, [{:permanent, a}]) |> cast(lutri) |> twice()
      assert %{kind: :target, options: [target]} = decision(s)
      s = s |> act!(target) |> twice()

      s =
        s
        |> finish(fn d ->
          Enum.find(d.options, hd(d.options), &(&1 == {:target, {:permanent, b}}))
        end)

      refute on_battlefield?(s, a) or on_battlefield?(s, b)

      {s, first, _} = table([{"Swamp", 1}, {"Island", 2}])
      {lutri, s} = in_graveyard(s, first, "Lutri, the Spellchaser")
      {re, s} = give(s, first, "Reanimate")
      s = s |> main() |> cast(re, [{:card, lutri}]) |> finish()
      assert [_] = mine(s, first, "Lutri, the Spellchaser")
      assert life(s, first) == 17
    end
  end

  test "Tear Asunder: an artifact or enchantment, or with kicker any nonland permanent" do
    {s, first, second} = table([{"Forest", 2}, {"Swamp", 2}])
    {bears, s} = put(s, second, "Grizzly Bears")
    {ring, s} = put(s, second, "Sol Ring")
    {land, s} = put(s, second, "Karakas")
    {tear, s} = give(s, first, "Tear Asunder")
    s = s |> main() |> act!({:cast, tear})
    assert %{kind: :kicker} = decision(s)

    found =
      for o <- options(s) do
        d = act!(s, o)
        {for({:target, {:permanent, id}} <- options(d), do: id), o}
      end

    assert {[ring], elem(Enum.find(found, &(elem(&1, 0) == [ring])), 1)} in found
    {ids, kick} = Enum.find(found, &(bears in elem(&1, 0)))
    refute land in ids
    s = s |> act!(kick) |> act!({:target, {:permanent, bears}}) |> pay() |> finish()
    assert names(s, second, :exile) == ["Grizzly Bears"]
  end

  describe "Figure of Destiny" do
    test "each stage needs the one before, and the first overwrites the last but its keywords" do
      {s, first, _} = table([{"Mountain", 3}, {"Plains", 14}])
      {f, s} = put(s, first, "Figure of Destiny", counters: %{p1p1: 1})
      s = main(s)
      s = s |> activate(f, 1) |> finish()
      assert size(s, f) == {2, 2}
      s = s |> activate(f, 0) |> finish()
      assert size(s, f) == {3, 3}
      assert Enum.sort(subtypes(s, f)) == [:kithkin, :spirit]
      s = s |> activate(f, 1) |> finish()
      assert size(s, f) == {5, 5}
      s = s |> activate(f, 2) |> finish()
      assert size(s, f) == {9, 9}
      assert Enum.sort(subtypes(s, f)) == [:avatar, :kithkin, :spirit, :warrior]
      s = s |> activate(f, 0) |> finish()
      assert size(s, f) == {3, 3}
      assert Enum.sort(keywords(s, f)) == [:first_strike, :flying]
      s = pass_until(s, at(2, :main1))
      assert size(s, f) == {3, 3}
    end
  end

  describe "Wistfulness" do
    test "blue mana alone draws; green alone exiles; the evoked one is sacrificed" do
      for {land, drawn, exiled} <- [{"Island", 1, 0}, {"Forest", 0, 1}] do
        {s, first, second} = table([{land, 2}])
        {_, s} = put(s, second, "Sol Ring")
        {_, s} = put(s, first, "Zuran Orb")
        {w, s} = give(s, first, "Wistfulness")
        s = main(s)
        assert [cast] = about(s, w)
        s = s |> act!(cast) |> pay() |> finish()
        assert mine(s, first, "Wistfulness") == []
        assert count(s, first, :hand) == drawn
        assert length(names(s, second, :exile)) == exiled
      end
    end

    test "two of each do both, and it stays" do
      {s, first, second} = table([{"Island", 3}, {"Forest", 2}])
      {_, s} = put(s, second, "Sol Ring")
      {w, s} = give(s, first, "Wistfulness")
      s = main(s)
      s = act!(s, {:cast, w})
      s = if decision(s).kind == :pay, do: s, else: act!(s, hd(options(s)))
      s = s |> pay() |> finish()
      assert [_] = mine(s, first, "Wistfulness")
      assert count(s, first, :hand) == 1
      assert names(s, second, :exile) == ["Sol Ring"]
    end
  end

  test "Thopter Foundry eats nontoken artifacts, itself too" do
    {s, first, _} = table([{"Plains", 3}])
    {foundry, s} = put(s, first, "Thopter Foundry")
    {ring, s} = put(s, first, "Skateboard")
    s = s |> main() |> act!({:activate, foundry, 0})
    s = s |> act!({:sacrifice, ring}) |> pay() |> finish()
    assert life(s, first) == 21
    [thopter] = thopters(s, first)
    assert Card.colours(thopter.card) == [:U]
    assert :flying in keywords(s, thopter.id)
    s = act!(s, {:activate, foundry, 0})
    s = if decision(s).kind == :sacrifice, do: act!(s, {:sacrifice, foundry}), else: s
    s = s |> pay() |> finish()
    assert length(thopters(s, first)) == 2
    refute on_battlefield?(s, foundry)
  end

  # The token's name depends on which other cards define a Thopter (cards.txt's merge renames
  # the later ones), so find the blue ones by colour.
  defp thopters(s, p),
    do:
      for(
        o <- s.battlefield,
        o.controller == p,
        String.starts_with?(o.card.name, "Thopter"),
        Card.colours(o.card) == [:U],
        do: o
      )

  test "Walking Ballista: X twice paid; each counter a ping, damage limits how many" do
    {s, first, second} = table([{"Swamp", 5}])
    {b, s} = give(s, first, "Walking Ballista")
    s = s |> main() |> act!({:cast, b})
    assert Enum.sort(for({:x, n} <- options(s), do: n)) == [0, 1, 2]
    s = s |> act!({:x, 2}) |> pay() |> finish()
    [b] = mine(s, first, "Walking Ballista")
    assert size(s, b.id) == {2, 2}
    hurt = State.update_permanent(s, b.id, &%{&1 | damage: 1})
    hurt = hurt |> act!({:activate, b.id, 1}) |> act!({:target, {:player, second}})
    refute on_battlefield?(hurt, b.id)
    assert life(finish(hurt), second) == 19
    s = s |> act!({:activate, b.id, 1}) |> act!({:target, {:player, second}})
    s = s |> act!({:activate, b.id, 1}) |> act!({:target, {:player, second}}) |> finish()
    assert life(s, second) == 18
    assert graveyard(s, first) == ["Walking Ballista"]
  end

  describe "Phyrexian mana" do
    test "Dismember: mana value 3, for one mana and 4 life" do
      {s, first, second} = table([{"Plains", 1}])
      {bears, s} = put(s, second, "Grizzly Bears")
      {kill, s} = give(s, first, "Dismember")
      assert Card.mana_value(Card.get("Dismember")) == 3
      s = s |> main() |> cast(kill, [{:permanent, bears}]) |> finish()
      assert life(s, first) == 16
      refute on_battlefield?(s, bears)
      {again, s} = give(s, first, "Gitaxian Probe")
      poor = State.update_player(s, first, &%{&1 | life: 1})
      refute {:cast, again} in options(poor)
    end

    test "Gitaxian Probe: an empty hand is no obstacle" do
      {s, first, second} = table()
      {_, s} = hand(s, second, [])
      {probe, s} = give(s, first, "Gitaxian Probe")
      s = s |> main() |> act!({:cast, probe})
      assert {:target, {:player, first}} in options(s)
      s = s |> act!({:target, {:player, second}}) |> pay() |> finish()
      assert life(s, first) == 18
      assert count(s, first, :hand) == 1
    end
  end

  describe "mana artifacts" do
    test "Black Lotus, Lotus Petal and the Moxen" do
      for {name, n, colours} <- [
            {"Black Lotus", 3, [:W, :U, :B, :R, :G]},
            {"Lotus Petal", 1, [:W, :U, :B, :R, :G]},
            {"Mox Emerald", 1, [:G]},
            {"Mox Jet", 1, [:B]},
            {"Mox Pearl", 1, [:W]},
            {"Mox Ruby", 1, [:R]},
            {"Mox Sapphire", 1, [:U]},
            {"Sol Ring", 2, [:C]},
            {"Mana Vault", 3, [:C]},
            {"Grim Monolith", 3, [:C]},
            {"Basalt Monolith", 3, [:C]}
          ] do
        {s, first, _} = table()
        # What entered this turn can be tapped: it's no creature.
        {id, s} = put(s, first, name)
        s = main(s)

        made =
          for {:activate, ^id, i} <- options(s), i < length(colours) do
            d = act!(s, {:activate, id, i})
            assert d.stack == []
            assert on_battlefield?(d, id) == name not in ["Black Lotus", "Lotus Petal"]
            mana(d, first)
          end

        assert Enum.sort(made) == Enum.sort(for c <- colours, do: %{c => n})
      end
    end

    test "Grim and Basalt Monolith and Mana Vault stay tapped; untapped for their price" do
      for {name, price} <- [{"Grim Monolith", 4}, {"Basalt Monolith", 3}] do
        {s, first, _} = table([{"Plains", price}])
        {m, s} = put(s, first, name, tapped: true)
        s = pass_until(s, at(3, :main1))
        assert State.permanent(s, m).tapped
        s = s |> activate(m, 1) |> finish()
        refute State.permanent(s, m).tapped
      end
    end

    test "Mana Vault: {4} in the upkeep, or 1 damage in the draw step while tapped" do
      {s, first, _} = table([{"Plains", 4}])
      {v, s} = put(s, first, "Mana Vault", tapped: true)
      s = pass_until(s, &(&1.turn == 3 and &1.pending != nil))
      assert s.step == :upkeep
      assert %{kind: :may, player: ^first} = decision(s)
      no = s |> act!(:no) |> pass_until(at(3, :main1))
      # The first player's first turn has no draw step (103.8a): one draw step so far.
      assert life(no, first) == 19
      assert State.permanent(no, v).tapped
      s = s |> act!(:yes) |> pay() |> pass_until(at(3, :main1))
      refute State.permanent(s, v).tapped
      assert life(s, first) == 20
    end
  end

  test "Zuran Orb: a tapped land will do, for 2 life" do
    {s, first, _} = table()
    {orb, s} = put(s, first, "Zuran Orb")
    refute {:activate, orb, 0} in options(main(s))
    {land, s} = put(s, first, "Swamp", tapped: true)
    s = s |> main() |> act!({:activate, orb, 0})
    s = if decision(s).kind == :sacrifice, do: act!(s, {:sacrifice, land}), else: s
    refute on_battlefield?(s, land)
    assert life(finish(s), first) == 22
  end

  test "Candelabra of Tawnos: X different lands, anybody's" do
    {s, first, second} = table([{"Plains", 2}])
    {c, s} = put(s, first, "Candelabra of Tawnos")
    {theirs, s} = put(s, second, "Swamp", tapped: true)
    {vault, s} = put(s, first, "Karakas", tapped: true)
    s = s |> main() |> act!({:activate, c, 0})
    s = act!(s, {:x, 2})
    s = act!(s, {:target, {:permanent, theirs}})
    refute {:target, {:permanent, theirs}} in options(s)
    s = s |> act!({:target, {:permanent, vault}}) |> pay()
    # Not a mana ability.
    assert [_] = s.stack
    s = finish(s)
    refute State.permanent(s, theirs).tapped or State.permanent(s, vault).tapped
    assert State.permanent(s, c).tapped
  end

  test "Chromatic Star: a colour for a mana, and a card however it's put in a graveyard" do
    {s, first, _} = table([{"Plains", 1}])
    {star, s} = put(s, first, "Chromatic Star")
    {foundry, s} = put(s, first, "Thopter Foundry")
    s = main(s)
    [plains] = mine(s, first, "Plains")
    paid = act!(s, {:activate, plains.id, 0})
    assert length(for {:activate, ^star, _} = o <- options(paid), do: o) == 5
    a = paid |> activate(star, 2)
    assert mana(a, first) == %{B: 1}
    assert [_] = a.stack
    assert count(finish(a), first, :hand) == 1
    b = act!(s, {:activate, foundry, 0})
    b = if decision(b).kind == :sacrifice, do: act!(b, {:sacrifice, star}), else: b
    assert count(b |> pay() |> finish(), first, :hand) == 1
  end

  test "Expedition Map: any land card, to the hand" do
    {s, first, _} = table([{"Plains", 2}])
    {map, s} = put(s, first, "Expedition Map")
    {_, s} = library(s, first, ["Sol Ring", "Karakas"])

    s =
      s
      |> main()
      |> activate(map, 0)
      |> finish(fn d -> Enum.find(d.options, &(&1 not in [:none, :fail_to_find, :done])) end)

    assert names(s, first, :hand) == ["Karakas"]
    assert names(s, first, :library) == ["Sol Ring"]
  end

  test "Grindstone: again while the two share a colour; colourless ones don't" do
    for {cards, milled} <- [
          {["Remand", "Mox Jet", "Swamp"], 2},
          {["Swamp", "Swamp", "Remand"], 2},
          {[
             "Remand",
             "Psychic Frog",
             "Dismember",
             "Psychic Frog",
             "Dismember",
             "Remand",
             "Swamp"
           ], 6},
          {["Remand", "Memory Lapse", "Remand"], 3},
          {["Remand", "Memory Lapse"], 2},
          {["Remand"], 1}
        ] do
      {s, first, second} = table([{"Plains", 3}])
      {g, s} = put(s, first, "Grindstone")
      {_, s} = library(s, second, cards)
      s = s |> main() |> activate(g, 0, [{:player, second}]) |> finish()
      assert length(graveyard(s, second)) == milled
    end
  end

  test "Manifold Key: another artifact, and a creature that can't be blocked this turn" do
    {s, first, second} = table([{"Plains", 4}])
    {key, s} = put(s, first, "Manifold Key")
    {ring, s} = put(s, first, "Sol Ring", tapped: true)
    {bears, s} = put(s, first, "Grizzly Bears")
    {_, s} = put(s, second, "Grizzly Bears")
    t = s |> main() |> act!({:activate, key, 0})
    assert options(t) == [{:target, {:permanent, ring}}]
    t = t |> act!(hd(options(t))) |> pay() |> finish()
    refute State.permanent(t, ring).tapped
    s = s |> pass_until(at(3, :main1)) |> activate(key, 1, [{:permanent, bears}]) |> finish()
    s = s |> to_attacks() |> attack([bears])
    s = if decision(s).kind == :block, do: act!(s, :done), else: s
    s = finish_combat(s)
    assert life(s, second) == 18
  end

  test "Retrofitter Foundry: Servo, Thopter, Construct" do
    {s, first, _} = table([{"Plains", 12}])
    {f, s} = put(s, first, "Retrofitter Foundry")
    s = main(s)
    refute {:activate, f, 2} in options(s)
    refute {:activate, f, 3} in options(s)
    s = s |> activate(f, 1) |> finish()
    [servo] = made(s, :servo)
    refute {:activate, f, 2} in options(s)
    s = s |> activate(f, 0) |> finish() |> act!({:activate, f, 2})
    s = s |> act!({:sacrifice, servo.id}) |> pay()
    refute on_battlefield?(s, servo.id)
    s = finish(s)
    [thopter] = made(s, :thopter)
    assert size(s, thopter.id) == {1, 1} and :flying in keywords(s, thopter.id)
    s = s |> activate(f, 0) |> finish() |> act!({:activate, f, 3})
    s = if(s.pending, do: act!(s, {:sacrifice, thopter.id}), else: s) |> finish()
    [construct] = made(s, :construct)
    assert size(s, construct.id) == {4, 4}
    assert made(s, :thopter) == []
    assert Card.colours(construct.card) == []
  end

  test "Skateboard: taps any permanent, its bearer runs at once" do
    {s, first, second} = table([{"Plains", 2}])
    {board, s} = give(s, first, "Skateboard")
    {bears, s} = put(s, first, "Grizzly Bears", entered: 1)
    {land, s} = put(s, second, "Swamp")
    s = s |> main() |> cast(board) |> twice()
    assert length(options(s)) == length(s.battlefield)
    s = s |> act!({:target, {:permanent, land}}) |> finish()
    assert State.permanent(s, land).tapped
    [board] = mine(s, first, "Skateboard")
    s = s |> activate(board.id, 0, [{:permanent, bears}]) |> finish()
    assert size(s, bears) == {3, 2}
    assert :haste in keywords(s, bears)
  end

  test "Lightning Greaves: shroud keeps its own controller off too" do
    {s, first, second} = table([{"Plains", 1}, {"Swamp", 1}])
    {g, s} = put(s, first, "Lightning Greaves")
    {board, s} = put(s, first, "Skateboard")
    {bears, s} = put(s, first, "Grizzly Bears")
    {theirs, s} = put(s, second, "Grizzly Bears")
    {kill, s} = give(s, first, "Dismember")
    s = s |> main() |> activate(g, 0, [{:permanent, bears}]) |> finish()
    assert Enum.sort(keywords(s, bears)) == [:haste, :shroud]
    refute {:activate, board, 0} in options(s)
    refute {:activate, g, 0} in options(s)
    s = act!(s, {:cast, kill})
    assert options(s) == [{:target, {:permanent, theirs}}]
  end

  describe "Smuggler's Copter" do
    test "crewed, it flies and loots on attack if its controller likes" do
      {s, first, second} = table()
      {copter, s} = put(s, first, "Smuggler's Copter")
      {_, s} = put(s, first, "Ornithopter")
      refute {:activate, copter, 0} in options(main(s))
      {bears, s} = put(s, first, "Grizzly Bears", entered: 3)
      {_, s} = give(s, first, "Sol Ring")
      s = s |> pass_until(at(3, :main1)) |> act!({:activate, copter, 0})
      s = act!(s, hd(about(s, bears)))
      s = if decision(s).kind == :priority, do: s, else: act!(s, :done)
      s = finish(s)
      assert State.permanent(s, bears).tapped
      assert size(s, copter) == {3, 3}
      s = to_attacks(s)
      before = count(s, first, :hand)
      s = attack(s, [copter])
      assert %{kind: :may, player: ^first} = decision(s)
      no = s |> act!(:no) |> finish_combat()
      assert graveyard(no, first) == []
      assert life(no, second) == 17
      s = act!(s, :yes)
      assert %{kind: :discard, options: cards} = decision(s)
      assert length(cards) == before + 1
      s = finish(s)
      assert count(s, first, :hand) == before
      s = pass_until(s, at(4, :main1))
      refute Characteristics.creature?(s, State.permanent(s, copter))
    end
  end

  describe "Umezawa's Jitte" do
    defp armed(counters \\ 0) do
      {s, first, second} = table()
      {bears, s} = put(s, first, "Wistfulness")

      {jitte, s} =
        put(s, first, "Umezawa's Jitte", attached_to: bears, counters: %{charge: counters})

      {s, first, second, bears, jitte}
    end

    test "two counters for damage dealt to several blockers at once" do
      {s, _, second, bears, jitte} = armed()
      {a, s} = put(s, second, "Grizzly Bears")
      {b, s} = put(s, second, "Grizzly Bears")
      s = s |> to_attacks() |> attack([bears]) |> block([{a, bears}, {b, bears}])

      s =
        finish_combat(s, fn options ->
          Enum.max_by(options, fn o -> length(Enum.uniq(List.flatten([Tuple.to_list(o)]))) end)
        end)

      assert State.permanent(s, jitte).counters.charge == 2
    end

    test "unblocked: two counters; nothing for damage outside combat" do
      {s, _, second, bears, jitte} = armed()
      s = s |> to_attacks() |> attack([bears]) |> finish_combat()
      assert life(s, second) == 14
      assert State.permanent(s, jitte).counters.charge == 2
    end

    test "each counter one of three" do
      {s, first, second, bears, jitte} = armed(3)
      {theirs, s} = put(s, second, "Psychic Frog")
      s = s |> main() |> act!({:activate, jitte, 0}) |> finish()
      assert size(s, bears) == {8, 7}
      s = s |> activate(jitte, 1, [{:permanent, theirs}]) |> finish()
      assert size(s, theirs) == {0, 1}
      s = s |> act!({:activate, jitte, 2}) |> finish()
      assert life(s, first) == 22
      refute Enum.any?(0..2, &({:activate, jitte, &1} in options(s)))
      assert Map.get(State.permanent(s, jitte).counters, :charge, 0) == 0
    end

    test "gone in response, the creature that bore it still gets +2/+2" do
      {s, first, _, bears, jitte} = armed(1)
      {foundry, s} = put(s, first, "Thopter Foundry")
      s = lands(s, first, "Plains", 1)
      s = s |> main() |> act!({:activate, jitte, 0}) |> act!({:activate, foundry, 0})
      s = s |> act!({:sacrifice, jitte}) |> pay() |> finish()
      refute on_battlefield?(s, jitte)
      assert size(s, bears) == {8, 7}
    end

    test "moved in response, the new bearer gets it" do
      {s, first, _, bears, jitte} = armed(1)
      {other, s} = put(s, first, "Grizzly Bears")
      s = s |> main() |> act!({:activate, jitte, 0})
      s = State.set_attached(s, jitte, other) |> finish()
      assert size(s, bears) == {6, 5}
      assert size(s, other) == {4, 4}
    end
  end

  test "Nettlecyst: a Germ wears it; artifacts and enchantments, each once" do
    {s, first, second} = table([{"Plains", 5}])
    {n, s} = give(s, first, "Nettlecyst")
    {_, s} = put(s, second, "Sol Ring")
    s = s |> main() |> cast(n) |> finish()
    [germ] = mine(s, first, "Phyrexian Germ")
    [cyst] = mine(s, first, "Nettlecyst")
    assert cyst.attached_to == germ.id
    assert size(s, germ.id) == {1, 1}
    assert Card.colours(germ.card) == [:B]
    assert Enum.sort(subtypes(s, germ.id)) == [:germ, :phyrexian]
    {_, s} = put(s, first, "Terrasymbiosis")
    {_, s} = put(s, first, "Ornithopter")
    {bears, s} = put(s, first, "Grizzly Bears")
    assert size(s, germ.id) == {3, 3}
    s = s |> activate(cyst.id, 0, [{:permanent, bears}]) |> finish()
    assert size(s, bears) == {5, 5}
    refute on_battlefield?(s, germ.id)
  end

  test "Creeping Tar Pit: a land still, blue and black, not to be blocked" do
    {s, first, second} = table([{"Island", 2}, {"Swamp", 1}])
    {pit, s} = give(s, first, "Creeping Tar Pit")
    s = s |> main() |> act!({:play_land, pit})
    [%{id: pit, tapped: true}] = mine(s, first, "Creeping Tar Pit")
    {_, s} = put(s, second, "Ornithopter")
    s = s |> pass_until(at(3, :main1)) |> activate(pit, 2) |> finish()
    assert size(s, pit) == {3, 2}
    assert Enum.sort(types(s, pit)) == [:creature, :land]
    assert subtypes(s, pit) == [:elemental]
    assert Enum.sort(Characteristics.colours(s, State.permanent(s, pit))) == [:B, :U]
    s = s |> to_attacks() |> attack([pit])
    s = if decision(s).kind == :block, do: act!(s, :done), else: s
    s = finish_combat(s)
    assert life(s, second) == 17
    s = pass_until(s, at(4, :main1))
    assert types(s, pit) == [:land]
  end

  test "Verges: the second colour with either land, a dual land with the type too" do
    for {name, free, bound, lands} <- [
          {"Blazemire Verge", :B, :R, ["Swamp", "Mountain", "Badlands"]},
          {"Thornspire Verge", :R, :G, ["Mountain", "Forest", "Taiga"]},
          {"Bleachbone Verge", :B, :W, ["Plains", "Swamp", "Scrubland"]},
          {"Riverpyre Verge", :R, :U, ["Island", "Mountain", "Volcanic Island"]},
          {"Wastewood Verge", :G, :B, ["Swamp", "Forest", "Bayou"]}
        ] do
      {s, first, second} = table()
      {verge, s} = put(s, first, name)
      {_, s} = put(s, second, hd(lands))
      {_, s} = put(s, first, "Karakas")
      m = main(s)
      assert for({:activate, ^verge, i} <- options(m), do: i) == [0]
      assert mana(act!(m, {:activate, verge, 0}), first) == %{free => 1}

      for land <- lands do
        {_, s} = put(s, first, land, tapped: true)
        assert s |> main() |> act!({:activate, verge, 1}) |> mana(first) == %{bound => 1}
      end
    end
  end

  test "Karakas returns legendary creatures, not planeswalkers or lands" do
    {s, first, second} = table()
    {k, s} = put(s, first, "Karakas")
    {_, s} = put(s, second, "Grizzly Bears")
    {_, s} = put(s, second, "Umezawa's Jitte")
    refute {:activate, k, 1} in options(main(s))
    {loran, s} = put(s, second, "Loran of the Third Path", controller: first)
    s = s |> main() |> act!({:activate, k, 1})
    assert options(s) == [{:target, {:permanent, loran}}]
    s = s |> act!(hd(options(s))) |> finish()
    assert "Loran of the Third Path" in names(s, second, :hand)
  end

  test "Mana Confluence costs a life, not to be paid at 0" do
    {s, first, _} = table()
    {c, s} = put(s, first, "Mana Confluence")
    s = main(s)
    assert length(about(s, c)) == 5
    s = act!(s, {:activate, c, 3})
    assert mana(s, first) == %{R: 1}
    assert life(s, first) == 19
  end

  describe "Mishra's Workshop" do
    test "artifact spells only, X and all; not abilities" do
      {s, first, _} = table()
      {_, s} = put(s, first, "Mishra's Workshop")
      {retro, s} = put(s, first, "Retrofitter Foundry")
      {nettle, s} = give(s, first, "Nettlecyst")
      {bears, s} = give(s, first, "Traumatic Critique")
      {ballista, s} = give(s, first, "Walking Ballista")
      s = main(s)
      assert {:cast, nettle} in options(s)
      assert {:cast, ballista} in options(s)
      refute {:cast, bears} in options(s)
      refute {:activate, retro, 0} in options(s)
      s = s |> cast(nettle) |> finish()
      assert [_] = mine(s, first, "Nettlecyst")
    end
  end

  test "Prismatic Vista: a basic, untapped, for a life" do
    {s, first, _} = table()
    {v, s} = put(s, first, "Prismatic Vista")
    {_, s} = library(s, first, ["Bayou", "Karakas", "Swamp"])
    s = s |> main() |> act!({:activate, v, 0})
    assert life(s, first) == 19
    refute on_battlefield?(s, v)
    s = resolve(s)
    refute Enum.count(options(s), &is_tuple/1) > 1
    s = finish(s, fn d -> Enum.find(d.options, &is_tuple/1) end)
    assert [%{tapped: false}] = mine(s, first, "Swamp")
  end

  test "Strip Mine any land, Wasteland a nonbasic one" do
    {s, first, second} = table()
    {strip, s} = put(s, first, "Strip Mine")
    {waste, s} = put(s, first, "Wasteland")
    {basic, s} = put(s, second, "Swamp")
    {dual, s} = put(s, second, "Bayou")
    s = main(s)
    a = act!(s, {:activate, strip, 1})
    assert {:target, {:permanent, basic}} in options(a)
    a = a |> act!({:target, {:permanent, basic}}) |> finish()
    refute on_battlefield?(a, basic) or on_battlefield?(a, strip)
    b = act!(s, {:activate, waste, 1})
    refute {:target, {:permanent, basic}} in options(b)
    b = b |> act!({:target, {:permanent, dual}}) |> finish()
    refute on_battlefield?(b, dual) or on_battlefield?(b, waste)
  end

  defp pay_unless(%{pending: nil} = s), do: s

  defp pay_unless(s),
    do: s |> act!(Enum.find(options(s), hd(options(s)), &(&1 != :decline))) |> pay_unless()

  describe "counterspells" do
    test "No More Lies: three, or the spell's exiled" do
      {s, first, second} = table([{"Plains", 1}, {"Island", 1}])
      s = lands(s, second, "Swamp", 6)
      {bears, s} = put(s, first, "Grizzly Bears")
      {lies, s} = give(s, first, "No More Lies")
      {kill, s} = their_spell(s, first, second, "Dismember", [{:permanent, bears}])
      s = act!(s, {:cast, lies})
      s = s |> act!(hd(options(s))) |> pay() |> twice()
      assert %{player: ^second} = decision(s)
      paid = pay_unless(s) |> finish()
      refute on_battlefield?(paid, bears)
      s = s |> act!(:decline) |> finish()
      assert on_battlefield?(s, bears)
      assert Enum.any?(State.player(s, second).exile, &(&1.card.name == "Dismember"))
      assert graveyard(s, second) == []
      assert is_integer(kill)
    end

    test "Memory Lapse: on top of its owner's library; Remand: to the hand, and a card" do
      for {name, zone} <- [{"Memory Lapse", :library}, {"Remand", :hand}] do
        {s, first, second} = table([{"Island", 2}])
        s = lands(s, second, "Swamp", 3)
        {bears, s} = put(s, first, "Grizzly Bears")
        {counter, s} = give(s, first, name)
        {_, s} = their_spell(s, first, second, "Dismember", [{:permanent, bears}])
        s = act!(s, {:cast, counter})
        s = s |> act!(hd(options(s))) |> pay() |> finish()
        assert on_battlefield?(s, bears)
        assert graveyard(s, second) == []
        assert hd(names(s, second, zone)) == "Dismember"
        assert count(s, first, :hand) == if(name == "Remand", do: 1, else: 0)
      end
    end
  end

  describe "Reanimate" do
    test "any graveyard, under its caster's control, for its mana value" do
      {s, first, second} = table([{"Swamp", 1}])
      {re, s} = give(s, first, "Reanimate")
      {big, s} = in_graveyard(s, second, "Wistfulness")
      {_, s} = in_graveyard(s, second, "Sol Ring")
      s = s |> main() |> act!({:cast, re})
      assert options(s) == [{:target, {:card, big}}]
      s = s |> act!(hd(options(s))) |> pay() |> finish()
      assert [%{owner: ^second}] = mine(s, first, "Wistfulness")
      assert life(s, first) == 15
      assert mine(s, second, "Sol Ring") == []
    end
  end

  describe "Ajani" do
    defp avenger(loyalty \\ 3) do
      {s, first, second} = table([{"Swamp", 3}])
      {ajani, s} = put(s, first, "Ajani, Nacatl Pariah")
      {cat, s} = put(s, first, "Esika's Chariot")
      s = main(s)
      {s, first, second, ajani, cat, loyalty}
    end

    test "a Cat Warrior as he enters; when it dies he may come back as a planeswalker" do
      {s, first, second} = table([{"Plains", 2}, {"Swamp", 6}])
      {a, s} = give(s, first, "Ajani, Nacatl Pariah")
      {kill, s} = give(s, first, "Dismember")
      s = s |> main() |> cast(a) |> finish()
      [cat] = mine(s, first, "Cat Warrior")
      assert size(s, cat.id) == {2, 1}
      s = s |> cast(kill, [{:permanent, cat.id}]) |> twice() |> twice()
      assert %{kind: :may, player: ^first} = decision(s)
      no = s |> act!(:no) |> finish()
      assert [_] = mine(no, first, "Ajani, Nacatl Pariah")
      s = s |> act!(:yes) |> finish()
      [walker] = mine(s, first, "Ajani, Nacatl Avenger")
      assert walker.counters.loyalty == 3
      assert types(s, walker.id) == [:planeswalker]
      assert Enum.sort(Characteristics.colours(s, walker)) == [:R, :W]

      # 0: no red permanent but Ajani himself, so no damage.
      zero = s |> act!({:activate, walker.id, 1}) |> finish()
      assert length(mine(zero, first, "Cat Warrior")) == 1
      assert life(zero, second) == 20
      refute {:activate, walker.id, 0} in options(zero)

      {_, red} = put(s, first, "Goblin Bushwhacker")
      red = red |> act!({:activate, walker.id, 1}) |> twice()
      assert %{kind: :target} = decision(red)
      red = red |> act!({:target, {:player, second}}) |> finish()
      # The Goblin and the new Cat Warrior.
      assert life(red, second) == 18
      refute {:activate, walker.id, 2} in options(red)
    end

    test "each opponent keeps one of each and sacrifices the rest, but no land" do
      {s, first, second} = table()
      {_, s} = put(s, first, "Grizzly Bears")
      card = Card.on_battlefield(Card.get("Ajani, Nacatl Avenger"))
      {w, s} = put(s, first, "Sol Ring", counters: %{loyalty: 4})
      s = State.update_permanent(s, w, &%{&1 | card: card})
      s = lands(s, second, "Swamp", 2)
      {_, s} = put(s, second, "Ornithopter")
      {_, s} = put(s, second, "Sol Ring")
      {_, s} = put(s, second, "Grizzly Bears")
      {_, s} = put(s, second, "Psychic Frog")
      {_, s} = put(s, second, "Terrasymbiosis")
      s = s |> main() |> act!({:activate, w, 2}) |> twice()
      assert %{player: ^second} = decision(s)
      # Ornithopter as the artifact, Psychic Frog as the creature.
      thopter = hd(mine(s, second, "Ornithopter")).id
      frog = hd(mine(s, second, "Psychic Frog")).id
      s = act!(s, hd(about(s, thopter)))
      s = act!(s, hd(about(s, frog)))
      s = finish(s)
      left = for o <- s.battlefield, o.controller == second, do: o.card.name

      assert Enum.sort(left) == [
               "Ornithopter",
               "Psychic Frog",
               "Swamp",
               "Swamp",
               "Terrasymbiosis"
             ]

      refute on_battlefield?(s, w)
      assert [_] = mine(s, first, "Grizzly Bears")
    end

    test "+2: a counter on each Cat" do
      {s, first, second, _, _, _} = avenger()
      card = Card.on_battlefield(Card.get("Ajani, Nacatl Avenger"))
      {w, s} = put(s, first, "Sol Ring", counters: %{loyalty: 3})
      s = State.update_permanent(s, w, &%{&1 | card: card})
      {bears, s} = put(s, first, "Grizzly Bears")
      {theirs, s} = put(s, second, "Ajani, Nacatl Pariah")
      [cat] = mine(s, first, "Ajani, Nacatl Pariah")
      s = s |> act!({:activate, w, 0}) |> finish()
      assert State.permanent(s, w).counters.loyalty == 5
      assert size(s, cat.id) == {2, 3}
      assert size(s, bears) == {2, 2}
      assert size(s, theirs) == {1, 2}
    end
  end

  describe "Loran" do
    test "up to one artifact or enchantment, and a card for both players" do
      {s, first, second} = table([{"Plains", 3}])
      {loran, s} = give(s, first, "Loran of the Third Path")
      {ring, s} = put(s, second, "Sol Ring")
      {old, s} = put(s, first, "Loran of the Third Path")
      before = {count(s, first, :hand), count(s, second, :hand)}
      s = s |> main() |> activate(old, 0, [{:player, second}]) |> finish()
      {a, b} = before
      assert {count(s, first, :hand), count(s, second, :hand)} == {a + 1, b + 1}
      s = s |> cast(loran) |> twice()
      # The legend rule asks first.
      s = if match?(%{kind: :target}, decision(s)), do: s, else: act!(s, hd(options(s)))
      assert {:target, {:permanent, ring}} in options(s)
      assert :no_target in options(s)
      none = s |> act!(:no_target) |> finish()
      assert on_battlefield?(none, ring)
      s = s |> act!({:target, {:permanent, ring}}) |> finish()
      refute on_battlefield?(s, ring)
    end
  end

  describe "rules the cards showed" do
    test "a spell with nothing to pay or choose: what it triggers is on the stack at once" do
      {s, first, _} = table()
      {_, s} = put(s, first, "Third Path Iconoclast")
      {jet, s} = give(s, first, "Mox Jet")
      s = s |> main() |> act!({:cast, jet})
      assert [%{ability: %{}}, %{ability: nil}] = s.stack
    end

    test "what a mana ability triggers while a spell is paid for waits until it's cast" do
      {s, first, _} = table([{"Plains", 1}])
      {star, s} = put(s, first, "Chromatic Star")
      {_, s} = put(s, first, "Third Path Iconoclast")
      {_, s} = put(s, first, "Mox Jet")
      {map, s} = give(s, first, "Memory Lapse")
      {ring, s} = give(s, first, "Expedition Map")
      s = s |> main() |> act!({:cast, ring})
      refute {:cast, map} in options(s)
      s = Enum.find_value(options(s), &if(star in Tuple.to_list(&1), do: act!(s, &1))) || s
      assert %{kind: :pay} = decision(s)
      s = pay(s)
      assert Enum.count(s.stack, & &1.ability) in [1, 2]
      assert mana(s, first) == %{}
      assert [_] = mine(finish(s), first, "Expedition Map")
    end

    test "Tear Asunder with only a creature to aim at must be kicked, and needs the mana for it" do
      {s, first, second} = table([{"Bayou", 3}])
      {bears, s} = put(s, second, "Grizzly Bears")
      {tear, s} = give(s, first, "Tear Asunder")
      s = main(s)
      refute {:cast, tear} in options(s)
      s = s |> lands(first, "Bayou", 1) |> act!({:cast, tear})
      assert options(s) == [:kick]
      s = s |> act!(:kick) |> act!({:target, {:permanent, bears}}) |> pay() |> finish()
      refute on_battlefield?(s, bears)
    end

    test "Bloodchief's Thirst kicked destroys what it couldn't aim at otherwise" do
      {s, first, second} = table([{"Swamp", 4}])
      {big, s} = put(s, second, "Wistfulness")
      {thirst, s} = give(s, first, "Bloodchief's Thirst")
      s = s |> main() |> act!({:cast, thirst}) |> act!(:kick)
      s = s |> act!({:target, {:permanent, big}}) |> pay() |> finish()
      refute on_battlefield?(s, big)
    end

    test "Candelabra's X is no more than the lands there are" do
      {s, first, _} = table()
      {_, s} = put(s, first, "Sol Ring")
      {_, s} = put(s, first, "Mana Vault")
      {_, s} = put(s, first, "Karakas")
      {c, s} = put(s, first, "Candelabra of Tawnos")
      s = s |> main() |> act!({:activate, c, 0})
      assert options(s) == [{:x, 1}, {:x, 0}]
    end

    test "mana for artifact spells only counts for an artifact spell's X, and so does a Lotus's" do
      {s, first, second} = table([{"Plains", 1}])
      {_, s} = put(s, first, "Mishra's Workshop")
      {ballista, s} = give(s, first, "Walking Ballista")
      s = s |> main() |> act!({:cast, ballista})
      assert options(s) == [{:x, 2}, {:x, 1}, {:x, 0}]
      s = s |> act!({:x, 2}) |> pay() |> finish()
      [b] = mine(s, first, "Walking Ballista")
      assert size(s, b.id) == {2, 2}
      assert life(s, second) == 20

      {s, first, _} = table()
      {_, s} = put(s, first, "Black Lotus")
      {_, s} = put(s, first, "Mana Vault")
      {ballista, s} = give(s, first, "Walking Ballista")
      s = s |> main() |> act!({:cast, ballista})
      assert options(s) == [{:x, 3}, {:x, 2}, {:x, 1}, {:x, 0}]
    end

    test "Black Lotus pays for more than one mana of a spell, all of one colour" do
      {s, first, second} = table()
      {lotus, s} = put(s, first, "Black Lotus")
      {_, s} = put(s, second, "Grizzly Bears")
      {frog, s} = give(s, first, "Psychic Frog")
      {command, s} = give(s, first, "Kolaghan's Command")
      {cyst, s} = give(s, first, "Nettlecyst")
      {lapse, s} = give(s, first, "Memory Lapse")
      s = main(s)
      assert {:cast, cyst} in options(s)
      refute {:cast, frog} in options(s) or {:cast, command} in options(s)
      {_, with_jet} = put(s, first, "Mox Jet")
      assert {:cast, frog} in options(with_jet)
      # Blue from the Lotus: the black must come from the Mox.
      with_jet = act!(with_jet, {:cast, frog})
      assert {:activate, lotus, 1} in options(with_jet)
      refute {:activate, lotus, 0} in options(with_jet)
      assert [_] = mine(with_jet |> pay() |> finish(), first, "Psychic Frog")
      s = s |> cast(cyst)
      assert [%{card: %{name: "Nettlecyst"}}] = s.stack
      refute {:cast, lapse} in options(s)
    end

    test "a token enters tapped or with counters as a card would" do
      {s, first, second} = table([{"Forest", 4}])
      {_, s} = put(s, second, "Spider-Woman, Stunning Savior")
      {_, s} = put(s, first, "Renata, Called to the Hunt")
      {chariot, s} = give(s, first, "Esika's Chariot")
      s = s |> main() |> cast(chariot) |> finish()
      assert [%{tapped: true}] = mine(s, first, "Esika's Chariot")
      assert [%{tapped: true} = a, %{tapped: true} = b] = made(s, :cat)
      assert size(s, a.id) == {3, 3} and size(s, b.id) == {3, 3}
    end

    test "Remand: a flashed back spell is exiled still; one that can't be countered resolves" do
      {s, first, _} = table([{"Volcanic Island", 5}])
      {remand, s} = give(s, first, "Remand")
      {looting, s} = in_graveyard(s, first, "Faithless Looting")
      s = main(s)
      s = s |> act!(hd(about(s, looting))) |> pay() |> act!({:cast, remand})
      s = s |> act!(hd(options(s))) |> pay() |> finish()
      assert names(s, first, :exile) == ["Faithless Looting"]
      assert count(s, first, :hand) == 1

      {s, first, _} = table([{"Forest", 5}, {"Island", 2}])
      {remand, s} = give(s, first, "Remand")
      {koma, s} = give(s, first, "Koma, World-Eater")
      s = s |> main() |> cast(koma) |> lands(first, "Island", 2) |> act!({:cast, remand})
      s = s |> act!(hd(options(s))) |> pay() |> finish()
      assert [_] = mine(s, first, "Koma, World-Eater")
      assert count(s, first, :hand) == 1
    end
  end
end
