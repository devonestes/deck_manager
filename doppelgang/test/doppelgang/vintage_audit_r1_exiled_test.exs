defmodule Doppelgang.VintageAuditR1ExiledTest do
  @moduledoc "Playing cards from exile and the library, played from the official text and rulings."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.CardsInZones

  alias Doppelgang.{Characteristics, State}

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

  defp both(s), do: s |> act!(:pass) |> act!(:pass)

  defp resolving(s, p, name, targets \\ []) do
    {id, s} = give(s, p, name)
    s |> cast(id, targets) |> both()
  end

  defp play(s, p, name, targets \\ [], choose \\ &hd(&1.options)),
    do: s |> resolving(p, name, targets) |> finish(choose)

  defp ways(s, id),
    do: for(o <- options(s), is_tuple(o), elem(o, 0) != :activate, elem(o, 1) == id, do: o)

  defp playable?(s, id), do: ways(s, id) != []

  defp play_card(s, id) do
    assert [option | _] = ways(s, id), "#{id} isn't offered: #{inspect(options(s))}"
    act!(s, option)
  end

  defp yes(d), do: Enum.find(d.options, &(&1 in [:yes, true])) || hd(d.options)
  defp no(d), do: Enum.find(d.options, &(&1 in [:no, false, :decline, :done])) || hd(d.options)
  defp exiled(s, p, name), do: Enum.find(State.player(s, p).exile, &(&1.card.name == name)).id
  defp top(s, p), do: hd(State.player(s, p).library)
  defp untap_all(s), do: %{s | battlefield: Enum.map(s.battlefield, &%{&1 | tapped: false})}

  defp drive(s, choose) do
    cond do
      s.pending == nil -> s
      decision(s).kind == :pay -> s |> pay() |> drive(choose)
      true -> s |> act!(choose.(decision(s))) |> drive(choose)
    end
  end

  defp target(p),
    do: fn d -> Enum.find(d.options, hd(d.options), &(&1 == {:target, {:player, p}})) end

  describe "Etali" do
    test "each library until a nonland card; any number of them for free, X nothing, no lands" do
      {s, a, b} = table()
      {_, s} = library(s, a, ["Plains", "Plains", "Lightning Bolt", "Oust"])
      {_, s} = library(s, b, ["Llanowar Elves", "Oust"])
      s = resolving(s, a, "Etali, Primal Conqueror") |> both()
      assert names(s, a, :exile) |> Enum.sort() == ["Lightning Bolt", "Plains", "Plains"]
      assert names(s, b, :exile) == ["Llanowar Elves"]
      assert %{kind: :cast_among, player: ^a} = decision(s)
      assert length(options(s)) == 3
      bolt = exiled(s, a, "Lightning Bolt")
      s = act!(s, Enum.find(options(s), &(&1 == {:choose, bolt})))
      s = s |> act!({:target, {:player, b}})
      # The other can still be cast before anything resolves.
      assert %{kind: :cast_among} = decision(s)
      s = s |> act!({:choose, exiled(s, b, "Llanowar Elves")}) |> finish()
      assert life(s, b) == 17
      assert [%{owner: ^b}] = mine(s, a, "Llanowar Elves")
      # The Plains stay in exile.
      assert names(s, a, :exile) == ["Plains", "Plains"]
    end

    test "an X spell is cast with nothing for X; those left aren't castable later" do
      {s, a, b} = table()
      {_, s} = hand(s, b, ["Oust", "Oust"])
      {_, s} = library(s, a, ["Mind Twist", "Oust"])
      {_, s} = library(s, b, ["Llanowar Elves", "Oust"])
      s = resolving(s, a, "Etali, Primal Conqueror") |> both()
      twist = exiled(s, a, "Mind Twist")
      s1 = s |> act!({:choose, twist})
      refute decision(s1).kind == :x and Enum.any?(options(s1), &(&1 not in [{:x, 0}]))

      s1 =
        drive(s1, fn d -> if d.kind == :cast_among, do: :done, else: target(b).(d) end)
        |> finish()

      assert count(s1, b, :hand) == 2
      refute playable?(s1, exiled(s1, b, "Llanowar Elves"))
    end

    test "transformed for nine and green or two life, only as a sorcery; poison for damage" do
      {s, a, b} = table()
      {e, s} = put(s, a, "Etali, Primal Conqueror")
      s = s |> act!({:activate, e, 0}) |> pay()
      refute {:activate, e, 0} in options(s)
      s = finish(s)
      o = State.permanent(s, e)
      assert o.card.name == "Etali, Primal Sickness"
      assert size(s, e) == {11, 11}
      assert Characteristics.has?(s, o, :indestructible) and Characteristics.has?(s, o, :trample)
      assert :phyrexian in Characteristics.subtypes(s, o)
      s = s |> to_attacks() |> act!({:attack, e}) |> act!(:done)
      s = pass_until(s, &(&1.result != nil or &1.step == :main2))
      # Eleven poison counters.
      assert s.result.winner == a and b != a
    end
  end

  describe "Black Widow, Super Spy" do
    defp widow_hits(choose) do
      {s, a, b} = start()
      s = main(s)
      s = lands(s, a, "Swamp", 3)
      {w, s} = put(s, a, "Black Widow, Super Spy")
      s = pass_until(s, at(3, :declare_attackers))
      {_, s} = library(s, b, ["Island", "Lightning Bolt", "Oust"])
      s = s |> act!({:attack, w}) |> act!(:done)
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :may))
      {s |> act!(choose.(decision(s))) |> finish(), a, b, w}
    end

    test "a counter, and the card can't be cast" do
      {s, _, b, w} = widow_hits(&yes/1)
      assert size(s, w) == {3, 2}
      refute playable?(s, exiled(s, b, "Lightning Bolt"))
      assert Enum.sort(names(s, b, :exile)) == ["Island", "Lightning Bolt"]
    end

    test "or no counter, and the card until end of turn with any mana" do
      {s, a, b, w} = widow_hits(&no/1)
      assert size(s, w) == {2, 1}
      bolt = exiled(s, b, "Lightning Bolt")
      refute playable?(s, exiled(s, b, "Island"))
      done = s |> play_card(bolt) |> act!({:target, {:player, b}}) |> pay() |> finish()
      assert life(done, b) == 15
      # The card is its owner's.
      assert "Lightning Bolt" in graveyard(done, b)
      later = pass_until(s, at(4, :main1))
      later = if later.priority == a, do: later, else: act!(later, :pass)
      refute playable?(later, bolt)
    end
  end

  describe "Gandalf, Goblins' Bane" do
    test "grows and burns with noncreature spells" do
      {s, a, b} = table()
      {g, s} = put(s, a, "Gandalf, Goblins' Bane")
      s = play(s, a, "Ponder")
      assert size(s, g) == {3, 4} and life(s, b) == 19
      s = play(s, a, "Llanowar Elves")
      assert size(s, g) == {3, 4} and life(s, b) == 19
      s = pass_until(s, at(2, :main1))
      assert size(s, g) == {2, 3}
    end

    test "Flameshape: the two cards on any turn, but only with a Wizard" do
      {s, a, b} = table()
      {_, s} = library(s, a, ["Lightning Bolt", "Swamp"] ++ List.duplicate("Plains", 9))
      {id, s} = give(s, a, "Gandalf, Goblins' Bane")
      s = s |> act!({:cast_with, id, :adventure}) |> pay() |> finish()
      bolt = exiled(s, a, "Lightning Bolt")
      swamp = exiled(s, a, "Swamp")
      gandalf = exiled(s, a, "Gandalf, Goblins' Bane")
      refute playable?(s, bolt) or playable?(s, swamp)
      s = s |> play_card(gandalf) |> pay() |> finish()
      assert playable?(s, bolt) and playable?(s, swamp)
      s = play_card(s, swamp)
      s = pass_until(s, at(3, :main1))
      s = s |> play_card(bolt) |> act!({:target, {:player, b}}) |> pay() |> finish()
      assert life(s, b) == 16
    end
  end

  describe "Headliner Scarlett" do
    test "the target player's creatures can't block this turn, those that come later neither" do
      {s, a, b} = table()
      s = rich(s, b, 1)
      {bear, s} = put(s, b, "Grizzly Bears")
      {id, s} = give(s, a, "Headliner Scarlett")
      s = s |> cast(id) |> both() |> act!({:target, {:player, b}}) |> finish()
      s = lands(s, b, "Swamp", 2)
      {bow, s} = give(s, b, "Orcish Bowmasters")
      [sc] = mine(s, a, "Headliner Scarlett")
      s = act!(s, :pass)
      s = s |> cast(bow) |> finish(target(a))

      s =
        pass_until(
          s,
          &(&1.step == :declare_attackers and &1.pending != nil and decision(&1).kind == :attack)
        )

      s = attack(s, [sc.id])
      blocks = if s.pending, do: options(s), else: []
      refute Enum.any?(blocks, &match?({:block, _, _}, &1)), inspect(blocks)
      assert on_battlefield?(s, bear)
      s = pass_until(s, &(&1.step == :main2))
      assert life(s, b) == 17
      # Only this turn.
      s = pass_until(s, at(3, :declare_attackers)) |> attack([sc.id])
      assert {:block, bear, sc.id} in options(s)
    end

    test "each upkeep of its controller's a card to play that turn, though she's gone" do
      {s, a, _} = table()
      {sc, s} = put(s, a, "Headliner Scarlett")
      s = pass_until(s, at(2, :main1))
      assert count(s, a, :exile) == 0
      {_, s} = library(s, a, ["Llanowar Elves", "Plains", "Plains", "Plains"])
      s = s |> pass_until(at(3, :upkeep)) |> finish()
      elf = exiled(s, a, "Llanowar Elves")
      refute playable?(s, elf)
      s = State.destroy(s, State.permanent(s, sc))
      s = pass_until(s, at(3, :main1))
      assert playable?(s, elf)
      s = pass_until(s, at(5, :main1))
      refute playable?(s, elf)
    end
  end

  describe "Escape to the Wilds" do
    test "five cards till the end of the next turn, and one more land this turn" do
      {s, a, b} = table()

      {_, s} =
        library(
          s,
          a,
          ["Plains", "Island", "Lightning Bolt", "Llanowar Elves", "Swamp"] ++
            List.duplicate("Forest", 9)
        )

      {_, s} = hand(s, a, ["Mountain"])
      s = play(s, a, "Escape to the Wilds")
      assert count(s, a, :exile) == 5
      assert Enum.count(State.player(s, b).exile) == 0

      [plains, island, bolt, elf, swamp] =
        Enum.map(
          ["Plains", "Island", "Lightning Bolt", "Llanowar Elves", "Swamp"],
          &exiled(s, a, &1)
        )

      s = s |> play_card(plains) |> play_card(island)
      refute playable?(s, swamp)
      # An instant on the other player's turn, a creature not.
      s = s |> pass_until(at(2, :upkeep)) |> untap_all()
      s = if s.priority == a, do: s, else: act!(s, :pass)
      assert playable?(s, bolt) and not playable?(s, elf)
      s = pass_until(s, at(3, :main1))
      s = s |> play_card(elf) |> pay() |> finish()
      s = play_card(s, swamp)
      # One land this turn, no more.
      refute Enum.any?(options(s), &match?({:play_land, _}, &1))
      assert playable?(s, bolt)
      s = pass_until(s, at(4, :upkeep))
      s = if s.priority == a, do: s, else: act!(s, :pass)
      refute playable?(s, bolt)
      assert names(s, a, :exile) == ["Lightning Bolt"]
    end
  end

  describe "Shelldock Isle" do
    defp isle(card) do
      {s, a, b} = start()
      s = main(s)
      {_, s} = library(s, a, [card, "Plains", "Swamp", "Forest", "Island"])
      {[id], s} = hand(s, a, ["Shelldock Isle"])
      s = s |> act!({:play_land, id}) |> both()
      assert length(options(s)) == 4
      want = hd(State.player(s, a).library).id
      s = s |> act!({:take, [want]}) |> finish()
      [isle] = mine(s, a, "Shelldock Isle")
      assert isle.tapped
      assert names(s, a, :exile) == [card]
      assert names(s, a, :library) |> hd() == "Island" and count(s, a, :library) == 4
      # Not playable by itself.
      refute playable?(s, hd(State.player(s, a).exile).id)
      {s |> untap_all() |> lands(a, "Island", 1), a, b, isle.id}
    end

    defp use_isle(s, id, choose \\ &__MODULE__.agree/1),
      do: s |> act!({:activate, id, 1}) |> pay() |> finish(choose)

    def agree(d), do: Enum.find(d.options, &(&1 in [:yes, true])) || hd(d.options)

    test "a small library, whoever's: the card for nothing, at any time" do
      {s, a, b, id} = isle("Archon of Cruelty")
      # On the opponent's turn.
      s = pass_until(s, at(2, :upkeep)) |> untap_all()
      s = if s.priority == a, do: s, else: act!(s, :pass)
      done = use_isle(s, id)
      assert [_] = mine(done, a, "Archon of Cruelty")
      assert count(done, a, :exile) == 0
      # It may be left there.
      left = use_isle(s, id, &no/1)
      assert names(left, a, :exile) == ["Archon of Cruelty"]

      {_, big} = library(s, a, List.duplicate("Plains", 21))
      {_, big} = library(big, b, List.duplicate("Plains", 21))
      nothing = use_isle(big, id)
      assert mine(nothing, a, "Archon of Cruelty") == []
      {_, theirs} = library(big, b, List.duplicate("Plains", 20))
      assert [_] = mine(use_isle(theirs, id), a, "Archon of Cruelty")
    end

    test "a land needs a land play, and enters as it would" do
      {s, a, _b, id} = isle("Watery Grave")
      # The Isle was this turn's.
      s1 = use_isle(s, id)
      assert mine(s1, a, "Watery Grave") == []
      s = s |> pass_until(at(3, :main1)) |> untap_all()

      s2 =
        s
        |> act!({:activate, id, 1})
        |> pay()
        |> finish(fn d ->
          if d.kind == :may, do: :yes, else: List.last(d.options)
        end)

      assert [_] = mine(s2, a, "Watery Grave")
      assert State.player(s2, a).lands_played == 1
      # Two life, or tapped.
      assert life(s2, a) == 18 or hd(mine(s2, a, "Watery Grave")).tapped
    end

    test "a tapped land enters tapped" do
      {s, a, _b, id} = isle("Shelldock Isle")
      s = s |> pass_until(at(3, :main1)) |> untap_all()
      s = use_isle(s, id)
      assert [_, _] = isles = mine(s, a, "Shelldock Isle")
      assert Enum.find(isles, &(&1.id != id)).tapped
      # Its own hideaway happens.
      assert count(s, a, :exile) == 1
    end

    test "a card needing targets with none isn't played" do
      {s, a, _b, id} = isle("Oust")
      s = use_isle(s, id)
      assert names(s, a, :exile) == ["Oust"]
    end
  end

  describe "Bolas's Citadel" do
    test "the top card: spells for life, one after another, lands as the land play" do
      {s, a, b} = start()
      s = main(s)
      {_, s} = put(s, a, "Bolas's Citadel")

      {_, s} =
        library(s, a, [
          "Llanowar Elves",
          "Swamp",
          "Island",
          "Lightning Bolt",
          "Archon of Cruelty",
          "Plains"
        ])

      elf = top(s, a).id
      assert playable?(s, elf)
      s = s |> play_card(elf) |> drive(&hd(&1.options)) |> finish()
      assert [_] = mine(s, a, "Llanowar Elves")
      assert life(s, a) == 19
      assert State.player(s, a).mana |> Map.values() |> Enum.sum() == 0
      s = play_card(s, top(s, a).id)
      assert [_] = mine(s, a, "Swamp")
      # The Island on top now: no land play left.
      refute playable?(s, top(s, a).id)
      s = drop_top(s, a)
      s = s |> play_card(top(s, a).id) |> drive(target(b)) |> finish()
      assert life(s, b) == 17 and life(s, a) == 18
      s = s |> play_card(top(s, a).id) |> drive(&hd(&1.options)) |> finish()
      # Eight more, and three gained when the Archon enters.
      assert life(s, a) == 13 and life(s, b) == 14
    end

    test "not with less life than the mana value; X is nothing; mana doesn't pay" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Bolas's Citadel")
      {_, s} = library(s, a, ["Archon of Cruelty", "Mind Twist", "Plains"])
      s = State.update_player(s, a, &%{&1 | life: 7})
      refute playable?(s, top(s, a).id)
      s8 = State.update_player(s, a, &%{&1 | life: 8})
      assert playable?(s8, top(s8, a).id)
      s = drop_top(s, a)
      {_, s} = hand(s, b, ["Oust"])
      s = play_card(s, top(s, a).id)

      s =
        drive(s, fn d ->
          refute Enum.any?(d.options, &match?({:x, n} when n > 0, &1))
          target(b).(d)
        end)

      s = finish(s)
      assert life(s, a) == 6 and count(s, b, :hand) == 1
    end

    test "only when its type could be played; not an opponent's; not without the Citadel" do
      {s, a, b} = table()
      {c, s} = put(s, a, "Bolas's Citadel")
      {_, s} = library(s, a, ["Lightning Bolt", "Oust"])
      {_, s} = library(s, b, List.duplicate("Lightning Bolt", 9))
      refute playable?(s, top(s, b).id)
      s = pass_until(s, at(2, :upkeep))
      s = if s.priority == a, do: s, else: act!(s, :pass)
      assert playable?(s, top(s, a).id)
      s2 = drop_top(s, a)
      refute playable?(s2, top(s2, a).id)
      {_, s} = {nil, State.destroy(s, State.permanent(s, c))}
      refute playable?(s, top(s, a).id)
    end

    test "no other way to pay: not warp, not kicker for nothing" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Bolas's Citadel")
      {_, s} = library(s, a, ["Quantum Riddler", "Plains", "Plains", "Plains"])
      assert length(ways(s, top(s, a).id)) == 1
      {_, s} = hand(s, a, [])
      s = s |> play_card(top(s, a).id) |> drive(&hd(&1.options)) |> finish()
      assert life(s, a) == 15
      s = pass_until(s, at(2, :main1))
      assert [_] = mine(s, a, "Quantum Riddler")
    end

    test "tapping and sacrificing ten nonland permanents, itself among them" do
      {s, a, b} = table()
      {c, s} = put(s, a, "Bolas's Citadel")
      {_, s} = Enum.map_reduce(1..8, s, fn _, s -> put(s, a, "Ornithopter") end)
      refute {:activate, c, 0} in options(s)
      {_, s} = put(s, a, "Oath of Druids")
      s = act!(s, {:activate, c, 0})
      s = drive(s, &hd(&1.options))
      refute on_battlefield?(s, c)

      assert Enum.all?(
               for(o <- s.battlefield, o.controller == a, do: o),
               &(:land in &1.card.types)
             )

      s = finish(s)
      assert life(s, b) == 10
    end
  end

  defp drop_top(s, p), do: State.update_player(s, p, &%{&1 | library: tl(&1.library)})

  describe "Ragavan" do
    test "dashed: haste, a Treasure and the card for its cost this turn, home at the end" do
      {s, a, b} = table()
      s = %{s | battlefield: s.battlefield}
      {_, s} = library(s, b, ["Llanowar Elves", "Swamp", "Swamp"])
      {id, s} = give(s, a, "Ragavan, Nimble Pilferer")
      s = s |> act!({:cast_with, id, :dash}) |> pay() |> finish()
      [r] = mine(s, a, "Ragavan, Nimble Pilferer")
      s = pass_until(s, at(1, :declare_attackers)) |> attack([r.id])
      s = pass_until(s, at(1, :main2))
      assert life(s, b) == 18
      assert [_] = mine(s, a, "Treasure")
      elf = exiled(s, b, "Llanowar Elves")
      cast = s |> play_card(elf) |> pay() |> finish()
      assert [%{owner: ^b}] = mine(cast, a, "Llanowar Elves")
      s = s |> pass_until(at(1, :end)) |> finish()
      assert "Ragavan, Nimble Pilferer" in names(s, a, :hand)
      s = pass_until(s, at(2, :upkeep))
      s = if s.priority == a, do: s, else: act!(s, :pass)
      refute playable?(s, elf)
    end

    test "a land can't be played; an empty library still makes a Treasure" do
      {s, a, b} = table()
      {r, s} = put(s, a, "Ragavan, Nimble Pilferer")
      s = pass_until(s, at(3, :declare_attackers))
      {_, s} = library(s, b, ["Swamp"])
      s1 = s |> attack([r]) |> pass_until(at(3, :main2))
      refute playable?(s1, exiled(s1, b, "Swamp"))
      {_, s} = library(s, b, [])
      s2 = s |> attack([r]) |> pass_until(at(3, :main2))
      assert [_] = mine(s2, a, "Treasure")
    end
  end
end
