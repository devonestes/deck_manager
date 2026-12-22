defmodule Doppelgang.VintageW2ManaTest do
  @moduledoc "Vintage Cube mana abilities: combinations, restrictions, triggered mana, odd costs."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, MadeUp, Mana, State}

  @helix "Test Helix {R}{W}\nInstant\nTest Helix deals 3 damage to any target."
  @hound "Test Hound {W}\nLegendary Creature — Dog 2/2"
  @reshaper "Test Reshaper {2}\nCreature — Eldrazi 2/2"
  @hasteless "Test Zealot {R}{R}\nCreature — Human Warrior 2/2"

  setup do
    {s, p, q} = start()
    %{s: pass_until(s, at(1, :main1)), p: p, q: q}
  end

  defp pool(s, p), do: State.player(s, p).mana
  defp main(s, turn), do: pass_until(s, at(turn, :main1))
  defp untapped(s, p), do: Enum.count(s.battlefield, &(&1.controller == p and not &1.tapped))

  test "mana in any combination of colours is of each as it's spent", %{s: s, p: p} do
    {relic, s} = put(s, p, "Relic of Sauron")
    {drain, s} = give(s, p, "Counterspell")
    {bolt, s} = give(s, p, "Lightning Bolt")
    refute {:cast, drain} in options(s)
    s = act!(s, {:activate, relic, 0})
    assert pool(s, p) == %{{:either, [:U, :B, :R]} => 2}
    s = act!(s, {:cast, bolt})
    s = act!(s, {:target, {:player, p}})
    s = act!(s, {:pay, {:either, [:U, :B, :R]}})
    assert pool(s, p) == %{{:either, [:U, :B, :R]} => 1}
    assert life(resolve(s), p) == 17
  end

  test "Orcish Lumberjack trades a Forest for three mana", %{s: s, p: p} do
    {jack, s} = put(s, p, "Orcish Lumberjack")
    {forest, s} = put(s, p, "Forest")
    s = act!(s, {:activate, jack, 0, [forest]})
    assert pool(s, p) == %{{:either, [:R, :G]} => 3}
    refute on_battlefield?(s, forest)
    # {G}{G} for a Kalonian Tusker is payable with it, {U} isn't.
    assert Mana.payable?(pool(s, p), [], [:G, :R, :G])
    refute Mana.payable?(pool(s, p), [], [:U])
  end

  test "Manamorphose makes two mana of any colours and draws", %{s: s, p: p} do
    s = lands(s, p, "Forest", 2)
    {morph, s} = give(s, p, "Manamorphose")
    hand = length(State.hand(s, p))
    s = s |> cast(morph) |> resolve()
    # Each colour is chosen before the card is drawn.
    assert length(State.hand(s, p)) == hand - 1
    s = s |> act!({:choose, :R}) |> act!({:choose, :W})
    assert pool(s, p) == %{R: 1, W: 1}
    assert length(State.hand(s, p)) == hand
    {boros, s} = MadeUp.into(s, p, :hand, MadeUp.card(@helix))
    assert {:cast, boros} in options(s)
  end

  test "Pentad Prism's counters each make a mana, and are counted when paying", %{s: s, p: p} do
    s = s |> lands(p, "Forest", 1) |> lands(p, "Island", 1)
    {prism, s} = give(s, p, "Pentad Prism")
    s = s |> cast(prism) |> resolve()
    [prism] = for o <- s.battlefield, o.card.name == "Pentad Prism", do: o
    assert prism.counters == %{charge: 2}
    {drain, s} = give(s, p, "Counterspell")
    {helix, s} = MadeUp.into(s, p, :hand, MadeUp.card(@helix))
    assert {:cast, helix} in options(s)
    refute {:cast, drain} in options(s)
    s = cast(s, helix, [{:player, p}])
    assert State.permanent(s, prism.id).counters == %{}
  end

  test "a Prism made of one colour of mana gets one counter", %{s: s, p: p} do
    s = lands(s, p, "Forest", 2)
    {prism, s} = give(s, p, "Pentad Prism")
    s = s |> cast(prism) |> resolve()

    assert [%{counters: %{charge: 1}}] =
             for(o <- s.battlefield, o.card.name == "Pentad Prism", do: o)
  end

  test "Delighted Halfling's mana casts only legendary spells, which can't be countered",
       %{s: s, p: p, q: q} do
    {_, s} = put(s, p, "Delighted Halfling")
    {bear, s} = give(s, p, "Elvish Mystic")
    {isamaru, s} = MadeUp.into(s, p, :hand, MadeUp.card(@hound))
    s = lands(s, q, "Island", 2)
    {counter, s} = give(s, q, "Counterspell")
    refute {:cast, bear} in options(s)
    s = cast(s, isamaru)
    s = act!(s, :pass)
    s = s |> cast(counter, [{:spell, hd(s.stack).id}]) |> resolve()
    assert Enum.any?(s.battlefield, &(&1.card.name == "Test Hound"))
  end

  test "The Mightstone and Weakstone's mana is for artifact spells and abilities",
       %{s: s, p: p} do
    {_, s} = put(s, p, "The Mightstone and Weakstone")
    {dragon, s} = MadeUp.into(s, p, :hand, MadeUp.card(@reshaper))
    {stone, s} = give(s, p, "Mind Stone")
    refute {:cast, dragon} in options(s)
    assert {:cast, stone} in options(s)
    s = s |> cast(stone) |> resolve()
    assert Enum.any?(s.battlefield, &(&1.card.name == "Mind Stone"))
    # Abilities may be paid with it: {3}, {T} with it and two lands.
    s = main(s, 3)
    {relic, s} = put(s, p, "Relic of Sauron")
    s = lands(s, p, "Plains", 1)
    assert {:activate, relic, 1} in options(s)
  end

  test "restricted mana never pays for a filter's cost", %{s: s, p: p} do
    {_, s} = put(s, p, "The Mightstone and Weakstone")
    {_, s} = put(s, p, "Conduit Pylons")
    {artifact, s} = give(s, p, "Mind Stone")
    s = s |> cast(artifact) |> resolve()
    assert Enum.any?(s.battlefield, &(&1.card.name == "Mind Stone"))
  end

  test "Arena of Glory: exerted for {R}{R}, a creature cast with it has haste",
       %{s: s, p: p} do
    {arena, s} = put(s, p, "Arena of Glory")
    {_, s} = put(s, p, "Mountain")
    {pyro, s} = MadeUp.into(s, p, :hand, MadeUp.card(@hasteless))
    s = act!(s, Enum.find(options(s), &match?({:activate, id, 0} when id != arena, &1)))
    s = act!(s, {:activate, arena, 1})
    assert [{{:rider, :R, _}, 2}] = Map.to_list(pool(s, p))
    s = s |> cast(pyro) |> resolve()
    zealot = Enum.find(s.battlefield, &(&1.card.name == "Test Zealot"))
    assert Characteristics.has?(s, zealot, :haste)
    # It doesn't untap next turn.
    s = main(s, 3)
    assert State.permanent(s, arena).tapped
    s = main(s, 5)
    refute State.permanent(s, arena).tapped
  end

  test "Badgermole Cub adds {G} whenever its controller taps a creature for mana",
       %{s: s, p: p, q: q} do
    {_, s} = put(s, p, "Badgermole Cub")
    {elf, s} = put(s, p, "Llanowar Elves")
    {theirs, s} = put(s, q, "Llanowar Elves")
    s = lands(s, p, "Forest", 1)
    assert length(Mana.units(s, p)) == 3
    s = act!(s, {:activate, elf, 0})
    assert pool(s, p) == %{G: 2}
    assert [{_, %{add: %{G: 1}}}] = Mana.abilities(s, State.permanent(s, theirs))
  end

  test "Devoted Druid untaps for a -1/-1 counter", %{s: s, p: p} do
    {druid, s} = put(s, p, "Devoted Druid")
    s = act!(s, {:activate, druid, 0})
    s = act!(s, {:activate, druid, 1})
    assert State.permanent(s, druid).counters == %{m1m1: 1}
    s = resolve(s)
    refute State.permanent(s, druid).tapped
    s = act!(s, {:activate, druid, 0})
    assert pool(s, p) == %{G: 2}
    s = act!(s, {:activate, druid, 1})
    refute on_battlefield?(s, druid)
  end

  test "Lion's Eye Diamond: the hand and itself for three mana, only with priority",
       %{s: s, p: p} do
    {led, s} = put(s, p, "Lion's Eye Diamond")
    {spell, s} = give(s, p, "Lightning Bolt")
    refute {:cast, spell} in options(s)
    s = act!(s, {:activate, led, 3, []})
    assert pool(s, p) == %{R: 3}
    assert State.hand(s, p) == []
    assert "Lightning Bolt" in graveyard(s, p)
    refute on_battlefield?(s, led)
  end

  test "Mana Drain's mana comes in its caster's next main phase", %{s: s, p: p, q: q} do
    s = s |> lands(q, "Island", 2) |> lands(p, "Forest", 4)
    {drain, s} = give(s, q, "Mana Drain")
    {baloth, s} = give(s, p, "Blastoderm")
    s = s |> cast(baloth) |> act!(:pass)
    s = s |> cast(drain, [{:spell, hd(s.stack).id}]) |> resolve()
    assert "Blastoderm" in graveyard(s, p)
    s = pass_until(s, &(&1.step == :main1 and &1.active == q and &1.stack != []))
    s = resolve(s)
    assert s.step == :main1
    assert pool(s, q) == %{C: 4}
    # Once.
    s = pass_until(s, at(s.turn, :main2))
    assert pool(s, q) == %{}
    assert untapped(s, q) == 2
  end

  test "Mana Drain in its caster's own main phase gives mana in the next one that turn",
       %{s: s, p: p, q: q} do
    s = s |> lands(p, "Island", 2) |> lands(q, "Mountain", 1)
    {drain, s} = give(s, p, "Mana Drain")
    {bolt, s} = give(s, q, "Lightning Bolt")
    s = act!(s, :pass)
    s = s |> cast(bolt, [{:player, p}]) |> act!(:pass)
    s = s |> cast(drain, [{:spell, hd(s.stack).id}]) |> resolve()
    s = pass_until(s, &(&1.step == :main2 and &1.stack != []))
    assert s.turn == 1
    assert pool(resolve(s), p) == %{C: 1}
  end

  test "Deathrite Shaman's first ability targets, so it uses the stack", %{s: s, p: p, q: q} do
    {shaman, s} = put(s, p, "Deathrite Shaman")
    {land, s} = give(s, q, "Forest")
    {moved, s} = State.move(s, q, :hand, land, :graveyard)
    s = act!(s, {:activate, shaman, 0})
    s = act!(s, {:target, {:card, moved.id}})
    assert [%{ability: %{}}] = s.stack
    s = resolve(s)
    # 106.4: its colour is chosen as it resolves.
    s = act!(s, {:choose, :B})
    assert pool(s, p) == %{B: 1}
    assert graveyard(s, q) == []
  end
end
