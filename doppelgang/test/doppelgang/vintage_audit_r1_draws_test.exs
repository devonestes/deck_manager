defmodule Doppelgang.VintageAuditR1DrawsTest do
  @moduledoc "Cards about drawing, discarding and hands, played from their official text and rulings."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.CardsInZones

  alias Doppelgang.{Characteristics, State}

  # First main phase of the first player, with every colour of mana.
  defp table(n \\ 3) do
    {s, a, b} = start()
    {rich(main(s), a, n), a, b}
  end

  defp rich(s, p, n),
    do: Enum.reduce(~w(Plains Island Swamp Mountain Forest), s, &lands(&2, p, &1, n))

  defp size(s, id) do
    o = State.permanent(s, id)
    {Characteristics.power(s, o), Characteristics.toughness(s, o)}
  end

  defp play(s, p, name, targets \\ [], choose \\ &hd(&1.options)) do
    {id, s} = give(s, p, name)
    s |> cast(id, targets) |> finish(choose)
  end

  defp x_cast(s, p, name, x, choices) do
    {id, s} = give(s, p, name)
    [{:x, x} | choices] |> Enum.reduce(act!(s, {:cast, id}), &act!(&2, &1)) |> pay()
  end

  describe "Hullbreacher" do
    test "an opponent's draws become Treasures, one for each card, but their draw step's first" do
      {s, a, b} = table()
      {_, s} = put(s, b, "Hullbreacher")
      {_, s} = hand(s, a, [])
      s = play(s, a, "Timetwister")
      assert count(s, a, :hand) == 0
      assert count(s, b, :hand) == 7
      assert length(mine(s, b, "Treasure")) == 7

      s = pass_until(s, at(3, :main1))
      assert count(s, a, :hand) == 1
      assert length(mine(s, b, "Treasure")) == 7
    end

    test "two make one Treasure for a card; it doesn't replace its controller's draws" do
      {s, a, b} = table()
      {_, s} = put(s, b, "Hullbreacher")
      {_, s} = put(s, b, "Hullbreacher")
      s = play(s, a, "Ponder")
      assert length(mine(s, b, "Treasure")) == 1
      {_, s} = hand(s, a, [])
      {_, s} = put(s, a, "Hullbreacher")
      s = play(s, a, "Ponder")
      assert length(mine(s, a, "Treasure")) == 0
      assert length(mine(s, b, "Treasure")) == 2
    end

    test "with Narset, the draw that can't happen isn't replaced" do
      {s, a, b} = table()
      {_, s} = put(s, b, "Hullbreacher")
      {_, s} = put(s, b, "Narset, Parter of Veils", counters: %{loyalty: 5})
      # Replaced draws never happen, so Narset never stops them.
      s = play(s, a, "Timetwister")
      assert length(mine(s, b, "Treasure")) == 7
      assert count(s, a, :hand) == 0
    end
  end

  describe "Orcish Bowmasters" do
    test "each card drawn by an opponent, not their draw step's first, is a ping and a counter" do
      {s, a, b} = table()
      {bow, s} = put(s, b, "Orcish Bowmasters")
      s = play(s, a, "Ponder", [], choices([{:target, {:target, {:player, a}}}]))
      assert life(s, a) == 19
      assert [army] = mine(s, b, "Orc Army")
      assert army.token
      assert size(s, army.id) == {1, 1}

      assert :orc in Characteristics.subtypes(s, army) and
               :army in Characteristics.subtypes(s, army)

      assert Characteristics.colours(s, army) == [:B]

      s = pass_until(s, at(3, :main1))
      assert life(s, a) == 19
      # The controller's own cards don't count.
      s = pass_until(s, at(4, :main1))
      assert life(s, a) == 19
      assert on_battlefield?(s, bow)
    end

    test "entering: a target gone means no Army either" do
      {s, a, b} = table()
      {elf, s} = put(s, b, "Llanowar Elves")
      {bow, s} = give(s, a, "Orcish Bowmasters")
      s = cast(s, bow) |> act!(:pass) |> act!(:pass)
      assert decision(s).kind == :target
      s = act!(s, {:target, {:permanent, elf}})
      s = State.destroy(s, State.permanent(s, elf))
      s = finish(s)
      assert mine(s, a, "Orc Army") == []
      assert life(s, a) == 20 and life(s, b) == 20
    end

    test "amassing again grows the Army there is" do
      {s, a, b} = table()
      s = play(s, a, "Orcish Bowmasters", [], choices([{:target, {:target, {:player, b}}}]))
      s = play(s, a, "Orcish Bowmasters", [], choices([{:target, {:target, {:player, b}}}]))
      assert life(s, b) == 18
      assert [army] = mine(s, a, "Orc Army")
      assert size(s, army.id) == {2, 2}
    end
  end

  describe "Quantum Riddler" do
    test "an instruction draws one more with one or fewer cards in hand, checked before it" do
      {s, a, _} = table()
      {_, s} = hand(s, a, [])
      s = play(s, a, "Quantum Riddler")
      assert count(s, a, :hand) == 2
      # Two cards in hand: no more than the instruction.
      s = play(s, a, "Night's Whisper")
      assert count(s, a, :hand) == 4
      {_, s} = hand(s, a, ["Plains"])
      s = play(s, a, "Night's Whisper")
      assert count(s, a, :hand) == 4
    end

    test "the draw step counts, and an opponent's hand doesn't" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Quantum Riddler")
      {_, s} = hand(s, b, [])
      {_, s} = hand(s, a, [])
      s = pass_until(s, at(2, :main1))
      assert count(s, b, :hand) == 1
      s = pass_until(s, at(3, :main1))
      assert count(s, a, :hand) == 2
    end

    test "warped: exiled at the end step, castable from exile on a later turn only" do
      {s, a, _} = table()
      {_, s} = hand(s, a, [])
      {id, s} = give(s, a, "Quantum Riddler")
      s = s |> act!({:cast_with, id, :warp}) |> pay() |> finish()
      assert [_] = mine(s, a, "Quantum Riddler")
      assert Enum.count(mine(s, a, "Island"), & &1.tapped) >= 1
      s = pass_until(s, at(2, :main1))
      assert mine(s, a, "Quantum Riddler") == []
      assert [card] = State.player(s, a).exile
      s = pass_until(s, at(3, :main1))
      assert Enum.any?(options(s), &match?({:cast_with, id, _} when id == card.id, &1))
    end
  end

  describe "Narset, Parter of Veils" do
    test "opponents draw one card a turn, on each turn, cards before she came counting" do
      {s, a, b} = table()
      s = rich(s, b, 2)
      {_, s} = hand(s, b, [])
      {_, s} = put(s, a, "Narset, Parter of Veils", counters: %{loyalty: 5})
      s = play(s, a, "Timetwister")
      assert count(s, b, :hand) == 1
      assert count(s, a, :hand) == 7
      # The turn's draw is the one; Night's Whisper draws none but its life is lost.
      s = pass_until(s, at(2, :main1))
      assert count(s, b, :hand) == 2
      s = play(s, b, "Night's Whisper")
      assert count(s, b, :hand) == 2
      assert life(s, b) == 18
    end

    test "-2 takes a noncreature, nonland card from four, or none; the rest go to the bottom" do
      {s, a, _} = table()

      {[_, _, bolt, _, _], s} =
        library(s, a, ["Llanowar Elves", "Plains", "Lightning Bolt", "Island", "Swamp"])

      {n, s} = put(s, a, "Narset, Parter of Veils", counters: %{loyalty: 5})
      s = s |> act!({:activate, n, 0}) |> act!(:pass) |> act!(:pass)
      assert Enum.sort(options(s)) == Enum.sort([{:take, []}, {:take, [bolt]}])
      s = act!(s, {:take, [bolt]})
      assert "Lightning Bolt" in names(s, a, :hand)
      assert hd(names(s, a, :library)) == "Swamp"
      assert count(s, a, :library) == 4
      assert State.permanent(s, n).counters.loyalty == 3
    end
  end

  describe "Jace, Wielder of Mysteries" do
    test "+1 mills, then draws; with nothing left to draw it wins" do
      {s, a, b} = table()
      {_, s} = library(s, a, ["Plains", "Island", "Swamp"])
      {_, s} = hand(s, a, [])
      {j, s} = put(s, a, "Jace, Wielder of Mysteries", counters: %{loyalty: 4})
      s = s |> activate(j, 0, [{:player, a}]) |> finish()
      assert names(s, a, :hand) == ["Swamp"]
      assert count(s, a, :graveyard) == 2
      s = play(s, a, "Ponder")
      assert s.result.winner == a and b != a
    end

    test "-8 with fewer than seven cards wins though Jace is gone" do
      {s, a, _} = table()
      {_, s} = library(s, a, ["Plains", "Island"])
      {j, s} = put(s, a, "Jace, Wielder of Mysteries", counters: %{loyalty: 8})
      s = s |> activate(j, 1)
      refute on_battlefield?(s, j)
      s = finish(s)
      assert s.result.winner == a
    end

    test "exactly seven: drawn, and won" do
      {s, a, _} = table()
      {_, s} = library(s, a, List.duplicate("Plains", 7))
      {j, s} = put(s, a, "Jace, Wielder of Mysteries", counters: %{loyalty: 8})
      s = s |> activate(j, 1) |> finish()
      assert s.result.winner == a
    end
  end

  test "Sheoldred: two life for each card, gained or lost" do
    {s, a, b} = table()
    {_, s} = put(s, a, "Sheoldred, the Apocalypse")
    s = play(s, a, "Wheel of Fortune")
    assert life(s, a) == 34
    assert life(s, b) == 6
  end

  describe "Thassa's Oracle" do
    test "looks at as many as the devotion, may keep one on top; no win with a library" do
      {s, a, _} = table()
      {[_, two, _, _], s} = library(s, a, ["Plains", "Island", "Swamp", "Forest"])
      {o, s} = give(s, a, "Thassa's Oracle")
      s = s |> cast(o) |> act!(:pass) |> act!(:pass) |> act!(:pass) |> act!(:pass)
      assert length(decision(s).context.cards) == 2
      s = act!(s, {:take, [two]})
      assert hd(names(s, a, :library)) == "Island"
      assert List.last(names(s, a, :library)) == "Plains"
      assert s.result == nil
    end

    test "wins with as few cards as the devotion, and with none and no devotion at all" do
      {s, a, _} = table()
      {_, s} = library(s, a, ["Plains", "Island"])
      assert play(s, a, "Thassa's Oracle").result.winner == a

      {_, s} = library(s, a, [])
      {o, s} = give(s, a, "Thassa's Oracle")
      s = s |> cast(o) |> act!(:pass) |> act!(:pass)
      s = State.destroy(s, State.permanent(s, o) || hd(mine(s, a, "Thassa's Oracle")))
      assert finish(s).result.winner == a
    end

    test "with no devotion and cards left nothing moves" do
      {s, a, _} = table()
      {_, s} = library(s, a, ["Plains", "Island"])
      {o, s} = give(s, a, "Thassa's Oracle")
      s = s |> cast(o) |> act!(:pass) |> act!(:pass)
      s = State.destroy(s, hd(mine(s, a, "Thassa's Oracle")))
      s = finish(s)
      assert s.result == nil
      assert names(s, a, :library) == ["Plains", "Island"]
    end
  end

  describe "Tamiyo" do
    test "the third card in a turn turns her into the planeswalker with two loyalty" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Tamiyo, Inquisitive Student")
      s = play(s, a, "Night's Whisper")
      assert [_] = mine(s, a, "Tamiyo, Inquisitive Student")
      s = play(s, a, "Ponder")
      assert [t] = mine(s, a, "Tamiyo, Seasoned Scholar")
      assert t.counters.loyalty == 2
      assert Enum.sort(Characteristics.colours(s, t)) == [:G, :U]
      # A loyalty ability at once.
      assert {:activate, t.id, 0} in options(s)
    end

    test "attacking investigates" do
      {s, a, _} = table()
      {t, s} = put(s, a, "Tamiyo, Inquisitive Student")
      s = s |> to_attacks() |> act!({:attack, t}) |> act!(:done) |> finish()
      assert [_] = mine(s, a, "Clue")
    end

    test "+2 weakens what attacks until her controller's next turn" do
      {s, a, b} = table()
      {t, s} = put(s, a, "Tamiyo, Seasoned Scholar", counters: %{loyalty: 2})
      {bear, s} = put(s, b, "Grizzly Bears")
      s = s |> activate(t, 0) |> finish()
      s = pass_until(s, at(2, :declare_attackers))
      s = s |> act!({:attack, bear}) |> act!(:done) |> finish()
      assert size(s, bear) == {1, 2}
      s = pass_until(s, at(4, :declare_attackers))
      assert size(s, bear) == {2, 2}
      s = s |> act!({:attack, bear}) |> act!(:done) |> finish()
      assert size(s, bear) == {2, 2}
    end

    test "-3 gives mana only for a green card" do
      {s, a, _} = table()
      {t, s} = put(s, a, "Tamiyo, Seasoned Scholar", counters: %{loyalty: 4})
      {bolt, s} = in_graveyard(s, a, "Lightning Bolt")
      {elf, s} = in_graveyard(s, a, "Llanowar Elves")
      {pill, s} = in_graveyard(s, a, "Pillage the Bog")
      s1 = act!(s, {:activate, t, 1})
      assert {:target, {:card, bolt}} in options(s1)
      refute {:target, {:card, elf}} in options(s1)
      done = s |> activate(t, 1, [{:card, bolt}]) |> finish()
      assert "Lightning Bolt" in names(done, a, :hand)
      assert Enum.sum(for {k, n} <- State.player(done, a).mana, is_atom(k), do: n) == 0
      done = s |> activate(t, 1, [{:card, pill}]) |> finish()
      assert "Pillage the Bog" in names(done, a, :hand)
      assert Enum.sum(for {k, n} <- State.player(done, a).mana, is_atom(k), do: n) == 1
    end

    test "-7 draws half the library rounded up, and no maximum hand size after" do
      {s, a, _} = table()
      {_, s} = library(s, a, List.duplicate("Plains", 21))
      {_, s} = hand(s, a, [])
      {t, s} = put(s, a, "Tamiyo, Seasoned Scholar", counters: %{loyalty: 7})
      s = s |> activate(t, 2) |> finish()
      assert count(s, a, :hand) == 11
      s = pass_until(s, at(2, :main1))
      assert count(s, a, :hand) == 11
    end
  end

  test "Astrologian's Planisphere: a Hero Wizard that grows with spells and the third card" do
    {s, a, _} = table()
    {_, s} = put(s, a, "Grizzly Bears")
    s = play(s, a, "Astrologian's Planisphere")
    assert [hero] = mine(s, a, "Hero")
    assert size(s, hero.id) == {1, 1}
    assert Characteristics.colours(s, hero) == []
    assert Enum.sort(Characteristics.subtypes(s, hero)) == [:hero, :wizard]
    # One for the spell, one for the third card.
    s = play(s, a, "Night's Whisper")
    assert size(s, hero.id) == {2, 2}
    s = play(s, a, "Ponder")
    assert size(s, hero.id) == {4, 4}
    # A creature spell isn't one.
    s = play(s, a, "Llanowar Elves")
    assert size(s, hero.id) == {4, 4}
    # The Hero gone, the Equipment stays and equips for two.
    s = State.destroy(s, State.permanent(s, hero.id))
    [ring] = mine(s, a, "Astrologian's Planisphere")
    [bear] = mine(s, a, "Grizzly Bears")
    s = s |> activate(ring.id, 0, [{:permanent, bear.id}]) |> finish()
    assert :wizard in Characteristics.subtypes(s, State.permanent(s, bear.id))
    assert :bear in Characteristics.subtypes(s, State.permanent(s, bear.id))
  end

  describe "a new hand of seven for each player" do
    test "Timetwister and Echo of Eons: hand and graveyard into the library, the spell not" do
      for name <- ["Timetwister", "Echo of Eons"] do
        {s, a, b} = table()
        {_, s} = in_graveyard(s, b, "Lightning Bolt")
        {_, s} = in_graveyard(s, a, "Lightning Bolt")
        {_, s} = library(s, b, List.duplicate("Swamp", 10))
        {_, s} = hand(s, b, ["Island", "Island"])
        s = play(s, a, name)
        assert count(s, a, :hand) == 7 and count(s, b, :hand) == 7
        assert graveyard(s, a) == [name] and graveyard(s, b) == []
        assert count(s, b, :library) == 10 + 2 + 1 - 7
      end
    end

    test "Echo of Eons flashed back is exiled, not shuffled in" do
      {s, a, _} = table()
      {echo, s} = in_graveyard(s, a, "Echo of Eons")

      option =
        Enum.find(
          options(s),
          &(is_tuple(&1) and elem(&1, 0) != :activate and elem(&1, 1) == echo)
        )

      s = s |> act!(option) |> pay() |> finish()
      assert names(s, a, :exile) == ["Echo of Eons"]
      assert count(s, a, :hand) == 7
    end

    test "Time Spiral is exiled and untaps up to six lands" do
      {s, a, _} = table(2)
      s = play(s, a, "Time Spiral")
      assert names(s, a, :exile) == ["Time Spiral"]
      assert graveyard(s, a) == []
      assert Enum.count(s.battlefield, & &1.tapped) == 0
      assert count(s, a, :hand) == 7
    end

    test "Wheel of Fortune discards hands and draws from an empty library lose together" do
      {s, a, b} = table()
      {_, s} = hand(s, b, ["Island", "Island"])
      {_, s} = library(s, b, List.duplicate("Swamp", 3))
      {_, s} = library(s, a, List.duplicate("Swamp", 3))
      s = play(s, a, "Wheel of Fortune")
      assert graveyard(s, b) == ["Island", "Island"]
      assert %{winner: nil, losers: %{^a => _, ^b => _}} = s.result
    end
  end

  describe "Memory Jar" do
    test "each gets seven, then the old hand back at the end step, new ones discarded" do
      {s, a, b} = table()
      {_, s} = hand(s, a, ["Lightning Bolt", "Ponder"])
      {_, s} = hand(s, b, ["Oust"])
      {jar, s} = put(s, a, "Memory Jar")
      s = s |> activate(jar, 0) |> finish()
      assert graveyard(s, a) == ["Memory Jar"]
      assert count(s, a, :hand) == 7 and count(s, b, :hand) == 7
      assert Enum.sort(names(s, a, :exile)) == ["Lightning Bolt", "Ponder"]

      s =
        pass_until(
          s,
          &(&1.step == :end and &1.stack == [] and &1.priority != nil and
              count(&1, b, :exile) == 0)
        )

      assert Enum.sort(names(s, a, :hand)) == ["Lightning Bolt", "Ponder"]
      assert names(s, b, :hand) == ["Oust"]
      assert count(s, a, :graveyard) == 8 and count(s, b, :graveyard) == 7
    end

    test "two jars: each hand comes back once" do
      {s, a, b} = table()
      {_, s} = hand(s, a, ["Ponder"])
      {_, s} = hand(s, b, ["Oust"])
      {one, s} = put(s, a, "Memory Jar")
      {two, s} = put(s, a, "Memory Jar")
      s = s |> activate(one, 0) |> finish()
      s = s |> activate(two, 0) |> finish()
      assert count(s, a, :exile) == 8

      s =
        pass_until(
          s,
          &(&1.step == :end and match?(%{kind: :order_triggers}, decision(&1)))
        )

      s = s |> act!({:trigger_first, 0}) |> finish()
      # Whichever trigger is last gives its cards; nothing is left in exile.
      assert count(s, a, :exile) == 0 and count(s, b, :exile) == 0
      assert count(s, a, :hand) + count(s, a, :graveyard) == 1 + 7 + 7 + 2
      assert count(s, a, :hand) in [1, 7]
    end
  end

  describe "discards" do
    test "Mind Twist: X at random, no more than there are" do
      {s, a, b} = table()
      {_, s} = hand(s, b, ["Island", "Swamp", "Plains", "Forest"])
      s1 = s |> x_cast(a, "Mind Twist", 3, [{:target, {:player, b}}]) |> finish()
      assert count(s1, b, :hand) == 1 and count(s1, b, :graveyard) == 3
      s2 = s |> x_cast(a, "Mind Twist", 6, [{:target, {:player, b}}]) |> finish()
      assert count(s2, b, :hand) == 0 and count(s2, b, :graveyard) == 4
      s3 = s |> x_cast(a, "Mind Twist", 0, [{:target, {:player, b}}]) |> finish()
      assert count(s3, b, :hand) == 4
    end

    test "Hymn to Tourach: two at random, nobody asked" do
      {s, a, b} = table()
      {_, s} = hand(s, b, ["Island", "Swamp", "Plains"])
      {h, s} = give(s, a, "Hymn to Tourach")
      s = s |> cast(h, [{:player, b}]) |> act!(:pass) |> act!(:pass)
      assert s.pending == nil
      assert count(s, b, :hand) == 1
    end

    test "Chain of Smog: the player discarding may copy it, at another player, who may too" do
      {s, a, b} = table()
      {_, s} = hand(s, a, ["Island", "Swamp", "Plains"])
      {_, s} = hand(s, b, ["Island", "Swamp", "Plains"])
      {c, s} = give(s, a, "Chain of Smog")
      s = s |> cast(c, [{:player, b}]) |> act!(:pass) |> act!(:pass)
      assert %{player: ^b, kind: :discard} = decision(s)
      s = s |> act!(hd(options(s)))
      s = s |> act!(hd(options(s)))
      assert decision(s).player == b
      {s, seen} = drive(s, fn d -> d.player == b end, [])
      # The copy hit the caster, who then declined.
      assert {:player, a} in seen
      assert count(s, a, :hand) == 1
      assert count(s, b, :hand) == 1
      assert graveyard(s, a) |> Enum.count(&(&1 == "Chain of Smog")) == 1
    end

    test "Collective Brutality: escalate costs a card for each mode after the first" do
      {s, a, b} = table()
      {_, s} = hand(s, b, ["Island", "Ponder", "Grizzly Bears"])
      {_, s} = hand(s, a, ["Plains", "Plains"])
      {elf, s} = put(s, b, "Llanowar Elves")
      {id, s} = give(s, a, "Collective Brutality")
      s = act!(s, {:cast, id})
      d = decision(s)
      all = Enum.find(d.options, &(inspect(&1) =~ "0, 1, 2" or inspect(&1) =~ "[1, 2, 3]"))
      assert all, inspect(d)
      s = drive_cast(act!(s, all), elf, b)
      assert count(s, a, :hand) == 0
      s = finish(s)
      refute on_battlefield?(s, elf)
      assert "Ponder" in graveyard(s, b)
      assert count(s, b, :hand) == 2
      assert life(s, b) == 18 and life(s, a) == 22
    end

    test "Bone Shards: a creature or a card, one or the other" do
      {s, a, b} = table()
      {_, s} = hand(s, a, [])
      {elf, s} = put(s, b, "Llanowar Elves")
      {id, s} = give(s, a, "Bone Shards")
      # No creature and no other card: it can't be cast.
      refute {:cast, id} in options(s)
      {bear, s} = put(s, a, "Grizzly Bears")
      s = act!(s, {:cast, id})
      s = drive_cast(s, elf, b) |> finish()
      refute on_battlefield?(s, elf)
      refute on_battlefield?(s, bear)
    end
  end

  # Answers what a spell being cast asks, for `target`s that are there, or the first option.
  defp drive_cast(s, target, player) do
    cond do
      s.pending == nil ->
        s

      match?(%{kind: :pay}, decision(s)) ->
        drive_cast(pay(s), target, player)

      true ->
        opts = options(s)

        pick =
          Enum.find(
            opts,
            &(&1 in [{:target, {:permanent, target}}, {:target, {:player, player}}])
          ) ||
            hd(opts)

        drive_cast(act!(s, pick), target, player)
    end
  end

  # Plays on saying yes where `yes?` holds and no elsewhere, collecting targets chosen.
  defp drive(s, yes?, seen) do
    cond do
      s.pending == nil and s.stack == [] ->
        {s, seen}

      s.pending == nil ->
        drive(act!(s, :pass), yes?, seen)

      true ->
        d = decision(s)

        pick =
          cond do
            d.kind in [:discard] ->
              hd(d.options)

            yes?.(d) ->
              Enum.find(d.options, &(&1 not in [:no, false, :decline, :done])) |> prefer(d, seen)

            true ->
              Enum.find(d.options, List.last(d.options), &(&1 in [:no, false, :decline, :done]))
          end

        seen = if match?({:target, _}, pick), do: [elem(pick, 1) | seen], else: seen
        drive(act!(s, pick), yes?, seen)
    end
  end

  defp prefer(pick, d, _seen) do
    other = for {:target, {:player, p}} = o <- d.options, p != d.player, do: o
    List.first(other) || pick
  end
end
