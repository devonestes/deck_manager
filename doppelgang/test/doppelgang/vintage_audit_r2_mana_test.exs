defmodule Doppelgang.VintageAuditR2ManaTest do
  @moduledoc "Vintage Cube cards checked against their rulings: mana, and what costs less."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.CardsInZones

  alias Doppelgang.{Characteristics, MadeUp, State}

  @bear "Test Bear {1}{G}\nCreature — Bear 2/2"

  setup do
    {s, p, q} = start()
    s = main(s)

    s =
      s |> State.update_player(p, &%{&1 | hand: []}) |> State.update_player(q, &%{&1 | hand: []})

    %{s: s, p: p, q: q}
  end

  defp bear(s, p, attrs \\ []) do
    {id, s} = MadeUp.into(s, p, :battlefield, MadeUp.card(@bear))
    {id, State.update_permanent(s, id, &struct!(&1, attrs))}
  end

  defp exiled(s, p), do: names(s, p, :exile)
  defp size(s, id), do: Characteristics.power_toughness(s, State.permanent(s, id))
  defp mana(s, p, mana), do: State.update_player(s, p, &%{&1 | mana: mana})
  defp pool(s, p), do: State.player(s, p).mana
  defp total(s, p), do: s |> pool(p) |> Map.values() |> Enum.sum()

  defp destroy(s, id, to \\ :graveyard),
    do: s |> State.leave_battlefield(State.permanent(s, id), to) |> elem(1)

  defp cost(s), do: decision(s).context.cost

  defp fill(s, p, name, n),
    do: Enum.reduce(1..n//1, s, fn _, s -> s |> in_graveyard(p, name) |> elem(1) end)

  defp uses(s, id) do
    for o <- options(s),
        is_tuple(o),
        elem(o, 0) == :activate,
        elem(o, 1) == id,
        uniq: true,
        do: elem(o, 2)
  end

  defp use(s, id, index),
    do:
      act!(
        s,
        Enum.find(
          options(s),
          &(is_tuple(&1) and Tuple.to_list(&1) |> Enum.take(3) == [:activate, id, index])
        )
      )

  # Exiles the card with the Cauldron, untapped again after, the counter put on `target`.
  defp exile_with(s, cauldron, card, target) do
    s = State.update_permanent(s, cauldron, &%{&1 | tapped: false})
    s = s |> act!({:activate, cauldron, 0}) |> act!({:target, {:card, card}})

    finish(s, fn d ->
      if({:target, {:permanent, target}} in d.options,
        do: {:target, {:permanent, target}},
        else: hd(d.options)
      )
    end)
  end

  describe "Agatha's Soul Cauldron" do
    setup %{s: s, p: p} do
      {cauldron, s} = put(s, p, "Agatha's Soul Cauldron")
      %{s: s, cauldron: cauldron}
    end

    test "Vivi's ability counts the power of the creature that has it, once a turn for each",
         %{s: s, p: p, q: q, cauldron: cauldron} do
      {vivi, s} = in_graveyard(s, q, "Vivi Ornitier")
      {a, s} = bear(s, p)
      {b, s} = bear(s, p, counters: %{p1p1: 3})
      s = exile_with(s, cauldron, vivi, a)
      assert exiled(s, q) == ["Vivi Ornitier"]
      assert size(s, a) == {3, 3}
      s = use(s, a, 0)
      assert total(s, p) == 3
      assert uses(s, a) == []
      s = use(s, b, 0)
      assert total(s, p) == 8
      # Another card exiled doesn't make it a new ability.
      {druid, s} = in_graveyard(s, q, "Devoted Druid")
      s = exile_with(s, cauldron, druid, b)
      s = mana(s, p, %{})

      assert Enum.all?(uses(s, a), fn i ->
               Map.get(Enum.at(Characteristics.abilities(s, State.permanent(s, a)), i), :per) ==
                 nil
             end)

      # The triggered ability isn't given.
      {ritual, s} = give(s, p, "Dark Ritual")
      s = s |> mana(p, %{B: 1}) |> cast(ritual) |> finish()
      assert life(s, q) == 20
    end

    test "a cost of the creature: Devoted Druid's counter takes the +1/+1 counter with it",
         %{s: s, p: p, cauldron: cauldron} do
      {druid, s} = in_graveyard(s, p, "Devoted Druid")
      {a, s} = bear(s, p)
      s = exile_with(s, cauldron, druid, a)
      [add, untap] = (uses(s, a) ++ [1]) |> Enum.uniq() |> Enum.take(2)
      s = use(s, a, add)
      assert pool(s, p) == %{G: 1} and State.permanent(s, a).tapped
      s = s |> use(a, untap)
      # 704.5q: the counters go in pairs, and with them the abilities.
      assert State.permanent(s, a).counters == %{}
      assert uses(s, a) == []
      # What it paid for resolves all the same.
      s = finish(s)
      refute State.permanent(s, a).tapped
    end

    test "mana of any colour, but {C} is no colour; not for other creatures or the Cauldron's own",
         %{s: s, p: p, q: q, cauldron: cauldron} do
      {voidcraw, s} = in_graveyard(s, q, "Snapping Voidcraw")
      {shaman, s} = put(s, p, "Deathrite Shaman")
      s = s |> fill(q, "Dark Ritual", 1) |> fill(q, "Dark Confidant", 1)
      {a, s} = bear(s, p)
      s = exile_with(s, cauldron, voidcraw, a)
      # {B}, {T} and {G}, {T} with any mana.
      assert Enum.sort(uses(mana(s, p, %{W: 1}), shaman)) == [1, 2]
      # {3}{C}, {T}.
      s = State.update_permanent(s, a, &%{&1 | summoning_sick: false})
      assert uses(mana(s, p, %{W: 4}), a) == [0]
      assert uses(mana(s, p, %{W: 3, C: 1}), a) == [0, 1]
      {theirs, s} = put(s, q, "Deathrite Shaman")
      s = s |> act!(:pass) |> mana(q, %{W: 1})
      assert uses(s, theirs) == []
      {spellbomb, s} = put(s, q, "Aether Spellbomb")
      assert uses(s, spellbomb) == [1]
    end

    test "\"this creature\" is the one that has the ability: counters removed, sacrificed, once each turn",
         %{s: s, p: p, q: q, cauldron: cauldron} do
      {ballista, s} = in_graveyard(s, p, "Walking Ballista")
      {a, s} = bear(s, p, counters: %{p1p1: 1})
      s = exile_with(s, cauldron, ballista, a)
      remove = Enum.at(uses(s, a), -1)
      s = s |> use(a, remove) |> act!({:target, {:player, q}}) |> finish()
      s = s |> use(a, remove) |> act!({:target, {:player, q}})
      # The last counter gone as a cost, the ability is on the stack still.
      assert State.permanent(s, a).counters == %{}
      s = finish(s)
      assert life(s, q) == 18
      assert uses(s, a) == []

      goat =
        "Test Goat {1}\nCreature — Goat 1/1\nSacrifice this creature: You gain 3 life.\nTest: nothing"

      goat = goat |> String.split("\n") |> Enum.take(3) |> Enum.join("\n")
      {goat, s} = MadeUp.into(s, q, :graveyard, MadeUp.card(goat))
      s = exile_with(s, cauldron, goat, a)

      sac =
        Enum.find(
          uses(s, a),
          &(:sacrifice in Enum.at(Characteristics.abilities(s, State.permanent(s, a)), &1).cost)
        )

      s = s |> use(a, sac) |> finish()
      assert life(s, p) == 23
      assert "Test Bear" in graveyard(s, p)
    end

    test "{T} abilities wait for a creature that came this turn; an opponent's creatures get nothing",
         %{s: s, p: p, q: q, cauldron: cauldron} do
      {elf, s} = in_graveyard(s, p, "Llanowar Elves")
      {a, s} = bear(s, p, summoning_sick: true)
      {theirs, s} = bear(s, q, counters: %{p1p1: 1})
      s = exile_with(s, cauldron, elf, a)
      assert uses(s, a) == []
      assert length(uses(State.update_permanent(s, a, &%{&1 | summoning_sick: false}), a)) == 1
      assert Characteristics.abilities(s, State.permanent(s, theirs)) == []
    end

    test "Griselbrand's cards for 7 life; gone when the counter, or the Cauldron, is",
         %{s: s, p: p, cauldron: cauldron} do
      {demon, s} = in_graveyard(s, p, "Griselbrand")
      {a, s} = bear(s, p)
      s = exile_with(s, cauldron, demon, a)
      refute Characteristics.has?(s, State.permanent(s, a), :flying)
      t = s |> use(a, 0) |> finish()
      assert {life(t, p), length(State.hand(t, p))} == {13, 7}
      assert uses(State.update_player(s, p, &%{&1 | life: 6}), a) == []
      assert uses(State.update_permanent(s, a, &%{&1 | counters: %{}}), a) == []
      gone = destroy(s, cauldron, :hand)
      assert uses(act_pass(gone), a) == []
      # Back again, it's a new Cauldron.
      {_, back} = put(gone, p, "Agatha's Soul Cauldron")
      assert uses(back, a) == []
    end

    defp act_pass(s), do: %{s | passed: MapSet.new()}

    test "nothing in any graveyard, no use; an exiled land gives no counter", %{
      s: s,
      p: p,
      q: q,
      cauldron: cauldron
    } do
      assert uses(s, cauldron) == []
      {land, s} = in_graveyard(s, q, "Library of Alexandria")
      {a, s} = bear(s, p, counters: %{p1p1: 1})
      s = exile_with(s, cauldron, land, a)
      assert size(s, a) == {3, 3}
      assert uses(s, a) == []
      # The creature exiled is an opponent's; with no creature of one's own there's no counter.
      {elf, s} = in_graveyard(s, q, "Llanowar Elves")
      s = destroy(s, a)
      s = exile_with(s, cauldron, elf, nil)
      assert "Llanowar Elves" in exiled(s, q)
      # A creature that gets a counter some other way has the ability now.
      {b, s} = bear(s, p, counters: %{p1p1: 1})
      assert length(uses(s, b)) == 1
    end
  end

  describe "Lion's Eye Diamond" do
    test "with the hand, in response, not while casting; three of one colour", %{s: s, p: p} do
      {led, s} = put(s, p, "Lion's Eye Diamond")
      {demon, s} = give(s, p, "Griselbrand")
      {brainstorm, s} = give(s, p, "Brainstorm")
      # It pays for nothing in the hand it takes with it.
      refute {:cast, brainstorm} in options(s) or {:cast, demon} in options(s)
      s = s |> mana(p, %{U: 1}) |> cast(brainstorm)
      assert Enum.sort(uses(s, led)) == [0, 1, 2, 3, 4]
      s = use(s, led, 2)
      assert pool(s, p) == %{B: 3}
      assert Enum.sort(graveyard(s, p)) == ["Griselbrand", "Lion's Eye Diamond"]
      assert length(s.stack) == 1
    end
  end

  describe "Mox Diamond and Chrome Mox" do
    test "Mox Diamond: only a land card; not entering, nothing sees it enter or leave", %{
      s: s,
      p: p
    } do
      {shredder, s} = put(s, p, "Super Shredder")
      {cam, s} = put(s, p, "Forensic Gadgeteer")
      {mox, s} = give(s, p, "Mox Diamond")
      {land, s} = give(s, p, "Badlands")
      {elf, s} = give(s, p, "Llanowar Elves")
      s = s |> cast(mox) |> finish_until(:enters_for)

      assert {:discard, land} in options(s) and :decline in options(s) and
               {:discard, elf} not in options(s)

      no = s |> act!(:decline) |> finish()
      assert graveyard(no, p) == ["Mox Diamond"]
      assert State.permanent(no, shredder).counters == %{}
      assert "Badlands" in names(no, p, :hand)
      yes = s |> act!({:discard, land}) |> finish()
      [m] = mine(yes, p, "Mox Diamond")
      assert graveyard(yes, p) == ["Badlands"]
      assert Enum.sort(uses(yes, m.id)) == [0, 1, 2, 3, 4]
      assert pool(use(yes, m.id, 1), p) == %{U: 1}
      _ = cam
    end

    defp finish_until(s, kind) do
      cond do
        s.pending != nil and decision(s).kind == kind -> s
        s.pending != nil -> s |> act!(hd(options(s))) |> finish_until(kind)
        true -> s |> act!(:pass) |> finish_until(kind)
      end
    end

    test "Mox Diamond put onto the battlefield without being cast asks for the land too", %{
      s: s,
      p: p
    } do
      {mox, s} = in_graveyard(s, p, "Mox Diamond")
      {_, s} = State.put_onto_battlefield(s, p, :graveyard, mox)
      s = if s.pending, do: finish(s), else: s |> act!(:pass) |> finish()
      assert mine(s, p, "Mox Diamond") == []
    end

    test "Chrome Mox: one colour of the card each time; no artifact, no land, nothing from a colourless one",
         %{s: s, p: p} do
      {mox, s} = give(s, p, "Chrome Mox")
      {uro, s} = give(s, p, "Uro, Titan of Nature's Wrath")
      {_, s} = give(s, p, "Forest")
      {_, s} = give(s, p, "Mana Crypt")
      s = s |> cast(mox) |> act!(:pass) |> act!(:pass) |> act!(:pass) |> act!(:pass)

      s =
        finish(s, fn d ->
          Enum.find(d.options, &(is_tuple(&1) and elem(&1, 1) == uro)) ||
            hd(d.options -- [:no, :decline])
        end)

      assert exiled(s, p) == ["Uro, Titan of Nature's Wrath"]
      [m] = mine(s, p, "Chrome Mox")
      assert Enum.sort(uses(s, m.id)) == [1, 4]
      # The exiled card gone, so is the mana.
      s = State.update_player(s, p, &%{&1 | exile: []})
      assert uses(%{s | passed: MapSet.new()}, m.id) == []
    end
  end

  describe "colours of mana" do
    test "Manamorphose: the colours are chosen before the card is drawn", %{s: s, p: p} do
      {_, s} = library(s, p, ["Counterspell", "Forest"])
      {morph, s} = give(s, p, "Manamorphose")
      s = s |> mana(p, %{R: 1, C: 1}) |> cast(morph) |> act!(:pass) |> act!(:pass)
      assert s.pending != nil and State.hand(s, p) == []
      assert length(options(s)) == 5
      s = s |> act!({:choose, :B}) |> act!({:choose, :G})
      assert pool(s, p) == %{B: 1, G: 1}
      assert names(s, p, :hand) == ["Counterspell"]
    end

    test "Relic of Sauron and Lumberjack: only their colours", %{s: s, p: p} do
      {relic, s} = put(s, p, "Relic of Sauron")
      {bolt, s} = give(s, p, "Lightning Bolt")
      {elf, s} = give(s, p, "Llanowar Elves")
      assert {:cast, bolt} in options(s) and {:cast, elf} not in options(s)
      t = s |> use(relic, 0)
      assert total(t, p) == 2
      {_, u} = library(s, p, ["Forest", "Swamp"])

      u =
        u
        |> mana(p, %{C: 3})
        |> State.update_player(p, &%{&1 | hand: []})
        |> activate(relic, 1)
        |> finish()

      assert count(u, p, :hand) == 1 and count(u, p, :graveyard) == 1
      {jack, s} = put(s, p, "Orcish Lumberjack")
      assert uses(s, jack) == []
      {taiga, s} = put(s, p, "Taiga", tapped: true)
      s = act!(s, {:activate, jack, 0, [taiga]})
      assert total(s, p) == 3 and graveyard(s, p) == ["Taiga"]
      assert {:cast, elf} in options(s)
    end

    test "Vivi: only on its controller's turn, even summoning sick, no mana at 0 power", %{
      s: s,
      p: p,
      q: q
    } do
      {vivi, s} = put(s, p, "Vivi Ornitier", summoning_sick: true)
      assert uses(s, vivi) == []
      {ritual, s} = give(s, p, "Dark Ritual")
      {elf, s} = give(s, p, "Llanowar Elves")
      s = s |> mana(p, %{B: 1}) |> cast(ritual)
      # The trigger resolves first.
      s = s |> act!(:pass) |> act!(:pass)
      assert length(s.stack) == 1 and size(s, vivi) == {1, 4} and life(s, q) == 19
      s = s |> finish() |> mana(p, %{G: 1}) |> cast(elf) |> finish()
      assert size(s, vivi) == {1, 4}
      assert uses(s, vivi) == [0]
      s = use(s, vivi, 0)
      assert total(s, p) == 1 and uses(s, vivi) == []
      s = s |> pass_until(at(2, :main1)) |> act!(:pass)
      assert uses(s, vivi) == []
    end
  end

  describe "mana added when something is tapped" do
    test "Nissa: a two-type Forest, by its controller only; a land becomes a hasty 0/0", %{
      s: s,
      p: p,
      q: q
    } do
      {nissa, s} = put(s, p, "Nissa, Who Shakes the World", counters: %{loyalty: 5})
      {taiga, s} = put(s, p, "Taiga")
      {crypt, s} = put(s, p, "Library of Alexandria", tapped: true)
      {theirs, s} = put(s, q, "Forest")

      red =
        act!(
          s,
          {:activate, taiga,
           Enum.find(uses(s, taiga), &(pool(act!(s, {:activate, taiga, &1}), p)[:R] == 1))}
        )

      assert pool(red, p) == %{R: 1, G: 1}
      s = s |> act!({:activate, nissa, 0})
      refute {:target, {:permanent, theirs}} in options(s)
      s = s |> act!({:target, {:permanent, crypt}}) |> finish()
      o = State.permanent(s, crypt)
      assert size(s, crypt) == {3, 3} and not o.tapped
      assert Characteristics.has?(s, o, :haste) and Characteristics.has?(s, o, :vigilance)
      assert Enum.sort(Characteristics.types(s, o)) == [:creature, :land]
      s = pass_until(s, at(3, :main1))
      assert size(s, crypt) == {3, 3}
      s = s |> pass_until(at(4, :main1)) |> act!({:activate, theirs, 0})
      assert pool(s, q) == %{G: 1}
    end

    test "Nissa's emblem and any number of Forests", %{s: s, p: p} do
      {nissa, s} = put(s, p, "Nissa, Who Shakes the World", counters: %{loyalty: 8})
      {_, s} = library(s, p, ["Forest", "Taiga", "Plains", "Forest"])
      s = s |> act!({:activate, nissa, 1}) |> act!(:pass) |> act!(:pass)
      s = finish(s, fn d -> Enum.find(d.options, &is_tuple/1) || hd(d.options) end)
      assert length(s.battlefield) == 3 and Enum.all?(s.battlefield, & &1.tapped)
      assert Characteristics.has?(s, hd(s.battlefield), :indestructible)
      assert names(s, p, :library) == ["Plains"]
    end

    test "Badgermole Cub: a creature's {T} ability, not one that taps another or has no {T}", %{
      s: s,
      p: p
    } do
      {_, s} = put(s, p, "Badgermole Cub")
      {elf, s} = put(s, p, "Llanowar Elves")
      {vivi, s} = put(s, p, "Vivi Ornitier", counters: %{p1p1: 2})
      {urza, s} = put(s, p, "Urza, Lord High Artificer")

      {golem, s} =
        MadeUp.into(
          s,
          p,
          :battlefield,
          MadeUp.card("Test Golem {3}\nArtifact Creature — Golem 3/3")
        )

      assert pool(use(s, elf, 0), p) == %{G: 2}
      assert total(use(s, vivi, 0), p) == 2
      assert pool(act!(s, {:activate, urza, 0, [golem]}), p) == %{U: 1}
      # The Forest it animated is a creature too.
      {forest, s} = put(s, p, "Forest")
      {cub, s} = give(s, p, "Badgermole Cub")

      s =
        s
        |> mana(p, %{G: 2})
        |> cast(cub)
        |> finish(choices(target: {:target, {:permanent, forest}}))

      assert size(s, forest) == {1, 1}
      # Two Cubs now.
      assert pool(use(s, forest, 0), p) == %{G: 3}
      # Dead or exiled it comes back tapped, bounced it doesn't.
      hand = s |> destroy(forest, :hand) |> act!(:pass) |> finish()
      assert mine(hand, p, "Forest") == []
      dead = s |> destroy(forest) |> act!(:pass) |> finish()
      assert [%{tapped: true} = back] = mine(dead, p, "Forest")
      refute Characteristics.creature?(dead, back)
      gone = s |> destroy(forest, :exile) |> act!(:pass) |> finish()
      assert [%{tapped: true}] = mine(gone, p, "Forest")
    end
  end

  describe "mana that says what it's for" do
    test "Delighted Halfling: legendary spells only, uncounterable if any of it is spent", %{
      s: s,
      p: p,
      q: q
    } do
      {half, s} = put(s, p, "Delighted Halfling")
      {bear, s} = MadeUp.into(s, p, :hand, MadeUp.card(@bear))
      {bilbo, s} = give(s, p, "Bilbo, Thief in the Night")
      {force, s} = give(s, q, "Force of Will")
      {_, s} = give(s, q, "Brainstorm")
      s = mana(s, p, %{G: 1})
      # {C} is enough for the bear, nothing coloured for it.
      t = act!(s, {:cast, bear})
      assert uses(t, half) == [0]
      s = act!(s, {:cast, bilbo})
      assert uses(s, half) == [2]
      s = s |> act!({:activate, half, 2}) |> pay()
      assert Enum.any?(s.stack, &(&1.card.name == "Bilbo, Thief in the Night"))
      s = act!(s, :pass)
      s = s |> act!({:cast_with, force, :alternative}) |> finish_first()
      assert [_] = mine(s, p, "Bilbo, Thief in the Night")
    end

    defp finish_first(s) do
      cond do
        s.pending != nil -> s |> act!(hd(options(s))) |> finish_first()
        s.stack == [] -> s
        true -> s |> act!(:pass) |> finish_first()
      end
    end

    test "Mightstone: not for nonartifact spells; for abilities and artifacts", %{
      s: s,
      p: p,
      q: q
    } do
      {stone, s} = put(s, p, "The Mightstone and Weakstone")
      {bear, s} = MadeUp.into(s, p, :hand, MadeUp.card("Test Ox {2}\nCreature — Ox 2/2"))
      {prism, s} = give(s, p, "Pentad Prism")
      {bomb, s} = put(s, p, "Aether Spellbomb")
      assert {:cast, prism} in options(s) and {:cast, bear} not in options(s)
      assert 1 in uses(s, bomb)
      s = s |> act!({:cast, prism}) |> pay_with(stone) |> finish()
      assert [%{counters: counters}] = mine(s, p, "Pentad Prism")
      assert counters == %{}
      # Its modes.
      {second, s} = give(s, p, "The Mightstone and Weakstone")
      {a, s} = bear(s, q)
      s = destroy(s, stone)
      s = s |> mana(p, %{C: 5}) |> cast(second) |> act!(:pass) |> act!(:pass)
      assert length(options(s)) == 2
      draw = s |> act!(hd(options(s))) |> finish()
      assert count(draw, p, :hand) == 3
      shrink = s |> act!(List.last(options(s))) |> finish()
      refute on_battlefield?(shrink, a)
    end

    defp pay_with(s, id) do
      s =
        act!(
          s,
          Enum.find(
            options(s),
            &(is_tuple(&1) and elem(&1, 0) == :activate and elem(&1, 1) == id)
          )
        )

      pay(s)
    end

    test "Arena of Glory: haste from one mana of it, for the turn; it stays tapped once", %{
      s: s,
      p: p
    } do
      {mountain, s} = give(s, p, "Mountain")
      {arena, s} = give(s, p, "Arena of Glory")
      without = act!(s, {:play_land, arena})
      assert hd(mine(without, p, "Arena of Glory")).tapped

      s =
        s
        |> act!({:play_land, mountain})
        |> State.update_player(p, &%{&1 | lands_played: 0})
        |> act!({:play_land, arena})

      [%{id: arena, tapped: false}] = mine(s, p, "Arena of Glory")

      {bear, s} =
        MadeUp.into(s, p, :hand, MadeUp.card("Test Hill Bear {1}{R}\nCreature — Bear 2/2"))

      s = act!(s, {:activate, mountain_id(s, p), 0})
      s = act!(s, {:activate, arena, 1})
      assert total(s, p) == 2
      s = s |> cast(bear) |> finish()
      [b] = mine(s, p, "Test Hill Bear")
      assert Characteristics.has?(s, b, :haste)
      s = pass_until(s, at(2, :main1))
      refute Characteristics.has?(s, State.permanent(s, b.id), :haste)
      s = pass_until(s, at(3, :main1))
      assert State.permanent(s, arena).tapped
      s = pass_until(s, at(5, :main1))
      refute State.permanent(s, arena).tapped
    end

    defp mountain_id(s, p), do: hd(mine(s, p, "Mountain")).id
  end

  describe "Mana Drain" do
    test "counts X; before combat, the next main phase is this turn's second", %{s: s, p: p, q: q} do
      {ending, s} = give(s, q, "Prismatic Ending")
      {drain, s} = give(s, p, "Mana Drain")
      {_, s} = put(s, p, "Mana Crypt")
      s = s |> pass_until(at(2, :main1)) |> mana(q, %{W: 1, C: 3})
      s = s |> act!({:cast, ending}) |> act!({:x, 3}) |> finish_target() |> pay() |> act!(:pass)
      s = s |> mana(p, %{U: 2}) |> cast(drain, [{:spell, hd(s.stack).id}]) |> finish()
      # Nothing in the opponent's main phases.
      s = pass_until(s, at(2, :main2))
      assert pool(s, p) == %{}
      s = pass_until(s, &(&1.turn == 3 and &1.step == :main1 and &1.stack != []))
      s = finish(s)
      assert pool(s, p) == %{C: 4}
      s = pass_until(s, at(3, :main2))
      assert pool(s, p) == %{} and s.stack == []
    end

    defp finish_target(s),
      do: if(decision(s).kind == :target, do: act!(s, hd(options(s))), else: s)

    test "a spell that can't be countered still gives the mana; one that's gone doesn't", %{
      s: s,
      p: p,
      q: q
    } do
      {half, s} = put(s, q, "Delighted Halfling")
      {bilbo, s} = give(s, q, "Bilbo, Thief in the Night")
      {drain, s} = give(s, p, "Mana Drain")
      s = pass_until(s, at(2, :main1))

      s =
        s
        |> mana(q, %{C: 1})
        |> act!({:cast, bilbo})
        |> act!({:activate, half, 2})
        |> pay()
        |> act!(:pass)

      s = s |> mana(p, %{U: 2}) |> cast(drain, [{:spell, hd(s.stack).id}])
      gone = %{s | stack: Enum.reject(s.stack, &(&1.card.name =~ "Bilbo"))} |> finish()
      s = finish(s)
      assert [_] = mine(s, q, "Bilbo, Thief in the Night")
      assert s |> pass_until(&(&1.turn == 3 and &1.stack != [])) |> finish() |> pool(p) == %{C: 2}
      assert gone |> pass_until(at(3, :main1)) |> pool(p) == %{}
    end
  end

  describe "Coalition Relic" do
    test "every charge counter, each mana of its own colour, at the first main phase only", %{
      s: s,
      p: p
    } do
      {relic, s} = put(s, p, "Coalition Relic", counters: %{charge: 2})
      # In this main phase the time has passed.
      s = pass_until(s, at(1, :main2))
      assert State.permanent(s, relic).counters == %{charge: 2}
      s = pass_until(s, &(&1.turn == 3 and &1.stack != []))
      assert s.step == :main1
      s = finish(s)
      assert total(s, p) == 2
      assert State.permanent(s, relic).counters == %{}
      s = act!(s, {:activate, relic, 5})
      refute Enum.any?(options(s), &match?({:activate, ^relic, _}, &1))
      assert State.permanent(finish(s), relic).counters == %{charge: 1}
    end
  end

  describe "Omnath, Locus of Creation" do
    test "two lands at once are two resolutions; a new Omnath starts again; no planeswalker of one's own",
         %{s: s, p: p, q: q} do
      {omnath, s} = put(s, p, "Omnath, Locus of Creation")
      {own, s} = put(s, p, "Wrenn and Six", counters: %{loyalty: 6})
      {theirs, s} = put(s, q, "Wrenn and Six", counters: %{loyalty: 6})

      enter = fn s ->
        {id, s} = in_graveyard(s, p, "Forest")
        {_, s} = State.put_onto_battlefield(s, p, :graveyard, id)
        s
      end

      s = s |> enter.() |> enter.() |> then(&act!(&1, :pass)) |> finish()
      assert life(s, p) == 24
      assert pool(s, p) == %{R: 1, G: 1, W: 1, U: 1}
      s = s |> enter.() |> then(&act!(&1, :pass))
      # Even with Omnath gone before it resolves.
      s = s |> destroy(omnath) |> finish()
      assert life(s, q) == 16
      assert State.permanent(s, own).counters == %{loyalty: 6}
      assert State.permanent(s, theirs).counters == %{loyalty: 2}
      {_, s} = put(s, p, "Omnath, Locus of Creation")
      s = s |> enter.() |> then(&act!(&1, :pass)) |> finish()
      assert life(s, p) == 28
      # The next turn begins the count again.
      s = s |> pass_until(at(2, :main1)) |> enter.() |> then(&act!(&1, :pass)) |> finish()
      assert life(s, p) == 32
    end

    test "draws as it enters", %{s: s, p: p} do
      {omnath, s} = give(s, p, "Omnath, Locus of Creation")
      s = s |> mana(p, %{R: 1, G: 1, W: 1, U: 1}) |> cast(omnath) |> finish()
      assert count(s, p, :hand) == 1
    end
  end

  test "Scythecat Cub: an ability whose target is gone hasn't resolved; two Cubs count apart", %{
    s: s,
    p: p
  } do
    {a, s} = put(s, p, "Scythecat Cub", counters: %{p1p1: 1})
    {b, s} = bear(s, p)

    play = fn s, target ->
      {id, s} = in_graveyard(s, p, "Forest")
      {_, s} = State.put_onto_battlefield(s, p, :graveyard, id)

      s
      |> act!(:pass)
      |> then(&if(&1.pending, do: act!(&1, {:target, {:permanent, target}}), else: &1))
    end

    s = play.(s, b)
    s = %{s | battlefield: Enum.reject(s.battlefield, &(&1.id == b))} |> finish()
    s = s |> play.(a) |> finish()
    assert State.permanent(s, a).counters == %{p1p1: 2}
    s = s |> play.(a) |> finish()
    assert State.permanent(s, a).counters == %{p1p1: 4}
    s = s |> play.(a) |> finish()
    assert State.permanent(s, a).counters == %{p1p1: 5}
  end

  describe "abilities that cost less" do
    test "Zirda with colours, cards in hand, and mana abilities", %{s: s, p: p, q: q} do
      {zirda, s} = put(s, p, "Zirda, the Dawnwaker")
      {crypt, s} = put(s, q, "Mana Crypt")
      {otawara, s} = give(s, p, "Otawara, Soaring City")
      {lorien, s} = give(s, p, "Lórien Revealed")
      {cam, s} = put(s, p, "Sewer-veillance Cam")
      {_, s} = library(s, p, ["Island", "Forest", "Forest"])
      # {3}{U} less one for the legend, less two.
      t =
        s
        |> mana(p, %{U: 1})
        |> act!({:activate_in_hand, otawara, 0})
        |> act!({:target, {:permanent, crypt}})

      assert Enum.reject(cost(t), &(&1 == 0)) == [:U]
      t = t |> pay() |> finish()
      assert names(t, q, :hand) == ["Mana Crypt"] and "Otawara, Soaring City" in graveyard(t, p)
      # {1} is {1} still.
      assert {:activate_in_hand, lorien, 0} not in options(s)
      assert {:activate_in_hand, lorien, 0} in options(mana(s, p, %{C: 1}))
      t = s |> mana(p, %{U: 2}) |> act!({:activate, cam, 0})
      assert cost(t) == [1, :U]
      # {1}, {T}: a creature can't block.
      {a, s} = bear(s, q)
      s = s |> to_attacks_keeping() |> mana(p, %{C: 1})

      s =
        s |> act!({:activate, zirda, 0}) |> act!({:target, {:permanent, a}}) |> pay() |> finish()

      assert Characteristics.has?(s, State.permanent(s, a), :cant_block)
    end

    defp to_attacks_keeping(s), do: pass_until(s, at(3, :main1))

    test "Zirda leaves one mana of {X} too", %{s: s, p: p} do
      {_, s} = put(s, p, "Zirda, the Dawnwaker")
      {candelabra, s} = put(s, p, "Candelabra of Tawnos")
      s = put(s, p, "Forest", tapped: true) |> elem(1)
      s = s |> mana(p, %{B: 3}) |> act!({:activate, candelabra, 0})
      one = act!(s, {:x, 1})
      one = if decision(one).kind == :target, do: act!(one, hd(options(one))), else: one
      assert decision(one).kind == :pay and cost(one) == [1]
    end

    test "Gadgeteer: a mana ability's {1} stays, Clues cost {1}, equipping less; not an opponent's artifacts",
         %{s: s, p: p, q: q} do
      {_, s} = put(s, p, "Forensic Gadgeteer")
      {chalice, s} = give(s, p, "Everflowing Chalice")
      {theirs, s} = put(s, q, "Aether Spellbomb")
      s = act!(s, {:cast, chalice})
      s = finish(s)
      [clue] = mine(s, p, "Clue")
      assert uses(s, clue.id) == []
      s = s |> mana(p, %{C: 1})
      assert length(uses(s, clue.id)) == 1
      s = s |> use(clue.id, hd(uses(s, clue.id))) |> pay() |> finish()
      assert count(s, p, :hand) == 1
      {elf, s} = give(s, p, "Llanowar Elves")
      s = s |> mana(p, %{G: 1}) |> cast(elf) |> finish()
      assert mine(s, p, "Clue") == []
      s = s |> act!(:pass) |> mana(q, %{U: 1})
      assert length(uses(s, theirs)) == 2
    end

    test "Boseiju: not an own land or a basic one; the search is theirs to decline; legends help",
         %{s: s, p: p, q: q} do
      {_, s} = put(s, p, "Zirda, the Dawnwaker")
      {_, s} = put(s, p, "Bilbo, Thief in the Night")
      {_own, s} = put(s, p, "Badlands")
      {basic, s} = put(s, q, "Forest")
      {dual, s} = put(s, q, "Badlands")
      {boseiju, s} = give(s, p, "Boseiju, Who Endures")
      {_, s} = library(s, q, ["Plains", "Library of Alexandria", "Taiga"])
      s = s |> mana(p, %{G: 1}) |> act!({:activate_in_hand, boseiju, 0})
      assert options(s) == [{:target, {:permanent, dual}}]
      s = s |> act!({:target, {:permanent, dual}}) |> pay() |> act!(:pass) |> act!(:pass)
      assert decision(s).player == q

      found =
        finish(s, fn d ->
          Enum.find(d.options, &is_tuple(&1)) ||
            Enum.find(d.options, &(&1 not in [:no, :decline]))
        end)

      assert length(mine(found, q, "Plains")) + length(mine(found, q, "Taiga")) == 1
      assert Enum.all?(found.battlefield, &(not &1.tapped or &1.card.name == "Badlands"))

      none =
        finish(s, fn d ->
          Enum.find(d.options, &(&1 in [:no, :decline, :none, :done])) || List.last(d.options)
        end)

      assert length(none.battlefield) == length(s.battlefield)
      assert on_battlefield?(none, basic)
    end
  end

  describe "Teferi, Time Raveler" do
    test "an opponent casts nothing in combat, in response or as something resolves; not even with flash",
         %{s: s, p: p, q: q} do
      {_, s} = put(s, q, "Teferi, Time Raveler", counters: %{loyalty: 4})
      {bilbo, s} = put(s, p, "Bilbo, Thief in the Night")
      {_, s} = in_graveyard(s, p, "Dark Ritual")
      {bolt, s} = give(s, p, "Lightning Bolt")
      {brainstorm, s} = give(s, p, "Brainstorm")
      s = mana(s, p, %{R: 1, U: 1})
      held = cast(s, bolt, [{:player, q}])
      refute {:cast, brainstorm} in options(held)
      s = s |> pass_until(&(&1.turn == 3 and &1.step == :declare_attackers)) |> mana(p, %{B: 1})
      s = s |> act!({:attack, bilbo}) |> act!(:done) |> mana(p, %{B: 1, U: 1})
      refute {:cast, brainstorm} in options(s)
      s = finish(s, fn d -> Enum.find(d.options, &(&1 not in [:no, :decline])) end)
      assert graveyard(s, p) == ["Dark Ritual"]
    end

    test "+1: sorceries at any time until the next turn; -3 needs no target", %{s: s, p: p, q: q} do
      {teferi, s} = put(s, p, "Teferi, Time Raveler", counters: %{loyalty: 4})
      {walk, s} = give(s, p, "Time Walk")
      {crypt, s} = put(s, q, "Mana Crypt")
      up = s |> act!({:activate, teferi, 0}) |> finish() |> mana(p, %{U: 2})
      up = up |> pass_until(at(2, :main1)) |> act!(:pass) |> mana(p, %{U: 2})
      assert {:cast, walk} in options(up)
      up = up |> pass_until(at(3, :upkeep)) |> mana(p, %{U: 2})
      refute {:cast, walk} in options(up)
      none = s |> act!({:activate, teferi, 1}) |> act!(:no_target) |> finish()

      assert count(none, p, :hand) == 2 and
               State.permanent(none, teferi).counters == %{loyalty: 1}

      one = s |> act!({:activate, teferi, 1}) |> act!({:target, {:permanent, crypt}})
      gone = %{one | battlefield: Enum.reject(one.battlefield, &(&1.id == crypt))} |> finish()
      assert count(gone, p, :hand) == 1
      one = finish(one)
      assert names(one, q, :hand) == ["Mana Crypt"] and count(one, p, :hand) == 2
    end
  end

  test "Fastbond: lands put onto the battlefield aren't played; one played before it counts", %{
    s: s,
    p: p
  } do
    {a, s} = give(s, p, "Forest")
    {b, s} = give(s, p, "Forest")
    {bond, s} = give(s, p, "Fastbond")
    s = act!(s, {:play_land, a})
    refute {:play_land, b} in options(s)
    s = s |> mana(p, %{G: 1}) |> cast(bond) |> finish()
    {c, s} = in_graveyard(s, p, "Forest")
    {_, s} = State.put_onto_battlefield(s, p, :graveyard, c)
    s = s |> act!({:play_land, b}) |> finish()
    assert life(s, p) == 19
  end

  describe "Devoted Druid, Deathrite Shaman and others" do
    test "the druid dies of its second untapping", %{s: s, p: p} do
      {druid, s} = put(s, p, "Devoted Druid")
      s = s |> act!({:activate, druid, 0}) |> act!({:activate, druid, 1}) |> finish()
      refute State.permanent(s, druid).tapped
      assert size(s, druid) == {-1, 1}
      s = s |> act!({:activate, druid, 0}) |> act!({:activate, druid, 1})
      refute on_battlefield?(s, druid)
    end

    test "Deathrite Shaman: a target gone, nothing happens; each ability its own kind of card", %{
      s: s,
      p: p,
      q: q
    } do
      {shaman, s} = put(s, p, "Deathrite Shaman")
      {land, s} = in_graveyard(s, q, "Forest")
      {instant, s} = in_graveyard(s, p, "Brainstorm")
      s = mana(s, p, %{B: 1, G: 1})
      assert Enum.sort(uses(s, shaman)) == [0, 1]
      t = act!(s, {:activate, shaman, 0})
      assert options(t) == [{:target, {:card, land}}]
      t = act!(t, {:target, {:card, land}})
      assert length(t.stack) == 1
      gone = t |> State.update_player(q, &%{&1 | graveyard: []}) |> finish()
      assert pool(gone, p) == %{B: 1, G: 1}
      t = finish(t, choices(choose_quality: {:choose, :U}))
      assert pool(t, p) == %{B: 1, G: 1, U: 1}

      drained =
        s
        |> act!({:activate, shaman, 1})
        |> act!({:target, {:card, instant}})
        |> pay()
        |> finish()

      assert {life(drained, p), life(drained, q)} == {20, 18}
      sick = State.update_permanent(s, shaman, &%{&1 | summoning_sick: true})
      assert uses(sick, shaman) == []
    end

    test "Urza: any untapped artifact, even one summoning sick; the free card only this turn, X being 0",
         %{s: s, p: p} do
      {urza, s} = put(s, p, "Urza, Lord High Artificer")

      {golem, s} =
        MadeUp.into(
          s,
          p,
          :battlefield,
          MadeUp.card("Test Golem {3}\nArtifact Creature — Golem 3/3")
        )

      s = State.update_permanent(s, golem, &%{&1 | summoning_sick: true})
      s = act!(s, {:activate, urza, 0, [golem]})
      assert pool(s, p) == %{U: 1} and State.permanent(s, golem).tapped
      {_, s} = library(s, p, ["Prismatic Ending"])
      s = s |> mana(p, %{U: 5}) |> act!({:activate, urza, 1}) |> pay() |> finish()
      [%{id: id}] = State.player(s, p).exile
      t = act!(s, {:cast_with, id, :may_play})
      refute decision(t).kind == :choose_x and {:x, 1} in options(t)
      later = pass_until(s, at(2, :main1))
      later = later |> act!(:pass)
      refute {:cast_with, id, :may_play} in options(later)
      assert exiled(later, p) == ["Prismatic Ending"]
    end

    test "Urza's card may be cast as its Adventure for nothing, and so may one with Yawgmoth's Will for its cost",
         %{s: s, p: p, q: q} do
      {urza, s} = put(s, p, "Urza, Lord High Artificer")
      {crypt, s} = put(s, q, "Mana Crypt")
      {_, a} = library(s, p, ["Brazen Borrower"])
      a = a |> mana(p, %{U: 5}) |> act!({:activate, urza, 1}) |> pay() |> finish()
      [%{id: id}] = State.player(a, p).exile

      a =
        a
        |> act!({:cast_with, id, {:may_play, :adventure}})
        |> act!({:target, {:permanent, crypt}})
        |> finish()

      assert names(a, q, :hand) == ["Mana Crypt"]
      # On an adventure now: the creature costs its mana.
      [%{id: id}] = State.player(a, p).exile
      refute {:cast_with, id, :on_adventure} in options(a)
      assert {:cast_with, id, :on_adventure} in options(mana(a, p, %{U: 3}))

      {borrower, b} = in_graveyard(s, p, "Brazen Borrower")
      {will, b} = give(b, p, "Yawgmoth's Will")
      b = b |> mana(p, %{B: 3}) |> cast(will) |> finish()
      refute {:cast_with, borrower, {:permitted, :adventure}} in options(b)
      b = b |> mana(p, %{U: 2}) |> act!({:cast_with, borrower, {:permitted, :adventure}})
      b = b |> act!({:target, {:permanent, crypt}}) |> pay() |> finish()
      assert names(b, q, :hand) == ["Mana Crypt"]
    end

    test "Urza's land uses the land play, and an additional cost is still paid", %{s: s, p: p} do
      {urza, s} = put(s, p, "Urza, Lord High Artificer")
      {_, a} = library(s, p, ["Forest"])
      a = a |> mana(p, %{U: 5}) |> act!({:activate, urza, 1}) |> pay() |> finish()
      [%{id: id}] = State.player(a, p).exile
      assert {:play_exiled_land, id} in options(a)

      refute {:play_exiled_land, id} in options(
               State.update_player(a, p, &%{&1 | lands_played: 1})
             )

      {_, b} = library(s, p, ["Abhorrent Oculus"])
      b = b |> mana(p, %{U: 5}) |> act!({:activate, urza, 1}) |> pay() |> finish()
      [%{id: id}] = State.player(b, p).exile
      refute {:cast_with, id, :may_play} in options(b)
      b = fill(b, p, "Forest", 6)
      assert {:cast_with, id, :may_play} in options(b)
    end

    test "Library of Alexandria: tapped in response to another, checked only as it's activated",
         %{s: s, p: p} do
      {_, s} = hand(s, p, List.duplicate("Griselbrand", 7))
      {a, s} = put(s, p, "Library of Alexandria")
      {b, s} = put(s, p, "Library of Alexandria")
      s = s |> act!({:activate, a, 1}) |> act!({:activate, b, 1}) |> finish()
      assert count(s, p, :hand) == 9
    end

    test "Starting Town counts its controller's own turns", %{s: s, p: p, q: q} do
      s = pass_until(s, at(6, :main1))
      {town, s} = give(s, q, "Starting Town")
      s = act!(s, {:play_land, town})
      [t] = mine(s, q, "Starting Town")
      refute t.tapped
      s = act!(s, {:activate, t.id, 2})
      assert pool(s, q) == %{U: 1} and life(s, q) == 19
      _ = p
    end

    test "Mana Crypt only on its controller's upkeep", %{s: s, p: p, q: q} do
      {_, s} = put(s, p, "Mana Crypt")
      s = pass_until(s, at(2, :main1))
      assert life(s, q) == 20 and life(s, p) == 20
    end
  end
end
