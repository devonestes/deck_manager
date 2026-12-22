defmodule Doppelgang.VintageW1OneoffsTest do
  # The hand's, library's and graveyard's odd ones out, each played.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.CardsInZones

  alias Doppelgang.{Characteristics, Combat, State}

  defp game(name, lands \\ 4) do
    {s, first, second} = start()
    s = Enum.reduce(~w(Tundra Badlands Bayou), s, &lands(&2, first, &1, lands))
    {_, s} = hand(s, first, [])
    {id, s} = give(s, first, name)
    {main(s), id, first, second}
  end

  defp in_hand(s, p, name), do: Enum.find(State.hand(s, p), &(&1.card.name == name)).id
  defp mana(s, p, mana), do: State.update_player(s, p, &%{&1 | mana: mana})

  describe "Collective Brutality" do
    test "a card discarded for each mode beyond the first, as many as there are cards" do
      {s, id, first, second} = game("Collective Brutality")
      {bears, s} = put(s, second, "Grizzly Bears")
      {_, s} = hand(s, second, ["Lightning Bolt", "Sol Ring"])
      s0 = act!(s, {:cast, id})
      assert Enum.sort(options(s0)) == [{:modes, [0]}, {:modes, [1]}, {:modes, [2]}]

      {_, s} = give(s, first, "Forest")
      {_, s} = give(s, first, "Forest")
      s = s |> act!({:cast, id}) |> act!({:modes, [0, 1, 2]})
      s = s |> act!({:target, {:player, second}}) |> act!({:target, {:permanent, bears}})
      s = act!(s, {:target, {:player, second}})
      assert %{kind: :discard_cost} = decision(s)
      s = s |> act!(hd(options(s))) |> then(&act!(&1, hd(options(&1)))) |> pay() |> resolve()
      # An instant or sorcery card only.
      assert options(s) == [{:choose, in_hand(s, second, "Lightning Bolt")}]
      s = finish(s)
      assert Enum.sort(graveyard(s, second)) == ["Grizzly Bears", "Lightning Bolt"]
      assert {life(s, first), life(s, second)} == {22, 18}
      assert Enum.sort(graveyard(s, first)) == ["Collective Brutality", "Forest", "Forest"]
    end
  end

  test "Occult Epiphany: a Spirit for each card type among the cards discarded" do
    {s, id, first, _} = game("Occult Epiphany")
    {_, s} = library(s, first, ["Ornithopter", "Forest", "Lightning Bolt", "Sol Ring", "Mox Jet"])
    s = s |> act!({:cast, id}) |> act!({:x, 4}) |> pay() |> finish()
    # Artifact, creature, land and instant: the two artifacts count once.
    assert length(mine(s, first, "Spirit")) == 4
    assert count(s, first, :hand) == 0
  end

  describe "Tamiyo, Inquisitive Student" do
    test "the third card drawn in a turn transforms her" do
      {s, _, first, _} = game("Sol Ring")
      {_, s} = put(s, first, "Tamiyo, Inquisitive Student")
      {recall, s} = give(s, first, "Ancestral Recall")
      s = s |> cast(recall, [{:player, first}]) |> finish()
      assert [walker] = mine(s, first, "Tamiyo, Seasoned Scholar")
      assert walker.counters == %{loyalty: 2}
      assert Characteristics.colours(s, walker) |> Enum.sort() == [:G, :U]
    end

    defp scholar(loyalty) do
      {s, _, first, second} = game("Sol Ring")
      card = Doppelgang.Card.get_any("Tamiyo, Seasoned Scholar")
      {id, s} = put(s, first, "Tamiyo, Inquisitive Student", counters: %{loyalty: loyalty})
      {State.update_permanent(s, id, &%{&1 | card: card}), id, first, second}
    end

    test "+2: attackers of hers get -1/-0 until her next turn" do
      {s, tamiyo, first, second} = scholar(2)
      {bears, s} = put(s, second, "Grizzly Bears")
      s = s |> act!({:activate, tamiyo, 0}) |> resolve()
      s = pass_until(s, &(&1.turn == 2 and &1.step == :declare_attackers))
      s = s |> act!({:attack, bears}) |> act!(:done) |> resolve()
      assert Characteristics.power(s, State.permanent(s, bears)) == 1
      s = pass_until(s, &(&1.turn == 4 and &1.step == :declare_attackers))
      s = s |> act!({:attack, bears}) |> act!(:done)
      assert s.stack == []
      assert life(s, first) == 19
    end

    test "-3: a green card gives a mana, another doesn't" do
      for {name, mana?} <- [{"Green Sun's Zenith", true}, {"Ponder", false}] do
        {s, tamiyo, first, _} = scholar(3)
        {card, s} = in_graveyard(s, first, name)
        s = s |> act!({:activate, tamiyo, 1}) |> act!({:target, {:card, card}}) |> resolve()
        assert name in names(s, first, :hand)
        assert mana? == (s.pending != nil and decision(s).kind == :choose_quality)
        s = finish(s)
        assert mana? == (Enum.sum(Map.values(State.player(s, first).mana)) == 1)
      end
    end

    test "-7: half the library, rounded up, and no maximum hand size" do
      {s, tamiyo, first, _} = scholar(7)
      {_, s} = library(s, first, List.duplicate("Forest", 21))
      s = s |> act!({:activate, tamiyo, 2}) |> resolve()
      assert count(s, first, :library) == 10
      s = pass_until(s, at(2, :upkeep))
      assert count(s, first, :hand) == 12
    end
  end

  describe "Wan Shi Tong, All-Knowing" do
    test "its owner puts it second from the top or on the bottom, and two Spirits come" do
      {s, id, first, second} = game("Wan Shi Tong, All-Knowing")
      {ring, s} = put(s, second, "Sol Ring")
      s = s |> cast(id) |> resolve() |> act!({:target, {:permanent, ring}}) |> resolve()
      assert %{player: ^second, options: [{:from_top, 2}, :bottom]} = decision(s)
      top = act!(s, {:from_top, 2})
      assert Enum.at(names(top, second, :library), 1) == "Sol Ring"
      s = s |> act!(:bottom) |> resolve()
      assert List.last(names(s, second, :library)) == "Sol Ring"
      assert [a, _] = for(o <- s.battlefield, o.token, do: o)
      assert a.controller == first
      {bears, s} = put(s, second, "Grizzly Bears")
      bears = State.permanent(s, bears)
      refute Combat.can_block?(s, a, bears) or Combat.can_block?(s, bears, a)
      assert Combat.can_block?(s, a, %{a | id: 0})
    end

    test "once for each library the cards go into" do
      {s, id, first, _} = game("Timetwister")
      {_, s} = put(s, first, "Wan Shi Tong, All-Knowing")
      {_, s} = give(s, first, "Sol Ring")
      s = s |> cast(id) |> finish()
      assert Enum.count(s.battlefield, & &1.token) == 4
    end
  end

  test "Wan Shi Tong, Librarian: X counters, half X cards, and a search helps him" do
    {s, id, first, second} = game("Wan Shi Tong, Librarian")
    s = s |> act!({:cast, id}) |> act!({:x, 5}) |> pay() |> finish()
    [wan] = mine(s, first, "Wan Shi Tong, Librarian")
    assert wan.counters == %{p1p1: 5}
    assert count(s, first, :hand) == 2
    {fetch, s} = put(s, second, "Flooded Strand")
    s = s |> act!(:pass) |> act!({:activate, fetch, 0}) |> finish()
    assert State.permanent(s, wan.id).counters == %{p1p1: 6}
    assert count(s, first, :hand) == 3
  end

  test "Doomsday: five cards of the library and graveyard on top, the rest exiled, half the life" do
    {s, id, first, _} = game("Doomsday")
    {_, s} = library(s, first, ["Sol Ring", "Mox Jet", "Forest", "Island", "Swamp", "Plains"])
    {_, s} = in_graveyard(s, first, "Black Lotus")
    s = s |> State.update_player(first, &%{&1 | life: 15}) |> mana(first, %{B: 3})
    s = s |> cast(id) |> resolve()

    s =
      Enum.reduce(["Black Lotus", "Sol Ring", "Mox Jet", "Forest", "Island"], s, fn name, s ->
        found = Enum.find(decision(s).context.found, &(&1.card.name == name))
        act!(s, {:search, found.id})
      end)

    assert %{kind: :order_top} = decision(s)
    assert length(options(s)) == 120
    s = act!(s, List.last(options(s)))
    assert count(s, first, :library) == 5

    assert Enum.sort(names(s, first, :library)) ==
             Enum.sort(["Black Lotus", "Sol Ring", "Mox Jet", "Forest", "Island"])

    assert Enum.sort(names(s, first, :exile)) == ["Plains", "Swamp"]
    assert graveyard(s, first) == ["Doomsday"]
    assert life(s, first) == 7
  end

  describe "Oath of Druids" do
    defp oath(theirs, library) do
      {s, first, second} = start()
      {_, s} = put(s, first, "Oath of Druids")
      s = Enum.reduce(1..theirs//1, s, fn _, s -> s |> put(second, "Ornithopter") |> elem(1) end)
      {_, s} = library(s, first, library)
      {_, s} = library(s, second, List.duplicate("Archon of Cruelty", 9))
      {s, first, second}
    end

    test "with fewer creatures, their first creature card onto the battlefield" do
      {s, first, _} = oath(1, ["Forest", "Sol Ring", "Grizzly Bears", "Island"])
      # The other player has more, so nothing in their own upkeep.
      s = pass_until(s, &(&1.turn == 3 and &1.step == :upkeep and &1.pending != nil))
      s = s |> act!(hd(options(s))) |> resolve()
      assert %{kind: :may, player: ^first} = decision(s)
      s = act!(s, :yes)
      assert [_] = mine(s, first, "Grizzly Bears")
      assert Enum.sort(graveyard(s, first)) == ["Forest", "Sol Ring"]
      assert names(s, first, :library) == ["Island"]
    end

    test "nothing with as many creatures, and no creature is no help" do
      {s, _, _} = oath(0, ["Forest", "Sol Ring", "Forest", "Forest"])
      s = pass_until(s, at(3, :draw))
      assert s.stack == []

      {s, first, _} = oath(1, ["Forest", "Sol Ring"])
      s = pass_until(s, &(&1.turn == 3 and &1.step == :upkeep and &1.pending != nil))
      s = s |> act!(hd(options(s))) |> resolve() |> act!(:yes)
      assert count(s, first, :library) == 0 and length(graveyard(s, first)) == 2
    end
  end

  describe "Crabomination" do
    test "emerge from an artifact, for as much less as its mana value" do
      {s, _, first, _} = game("Sol Ring")
      {jar, s} = put(s, first, "Memory Jar")
      {crab, s} = give(s, first, "Crabomination")
      s = s |> State.put_battlefield(Enum.reject(s.battlefield, &(:land in &1.card.types)))
      s = mana(s, first, %{B: 2})
      s = act!(s, {:cast_with, crab, :emerge})
      assert options(s) == [{:sacrifice, jar}]
      s = s |> act!({:sacrifice, jar}) |> pay() |> resolve()
      assert [_] = mine(s, first, "Crabomination")
      refute on_battlefield?(s, jar)
    end

    test "not without the artifact, nor with too cheap a one" do
      {s, _, first, _} = game("Sol Ring")
      {crab, s} = give(s, first, "Crabomination")
      s = s |> State.put_battlefield(Enum.reject(s.battlefield, &(:land in &1.card.types)))
      s = mana(s, first, %{B: 2})
      refute {:cast_with, crab, :emerge} in options(s)
      {_, s} = put(s, first, "Mox Jet")
      refute {:cast_with, crab, :emerge} in options(s)
    end

    test "a card from the library, graveyard and hand, and one of them cast free" do
      {s, id, first, second} = game("Crabomination")
      {_, s} = library(s, second, ["Forest", "Island"])
      {_, s} = in_graveyard(s, second, "Grizzly Bears")
      {_, s} = hand(s, second, ["Ancestral Recall"])
      s = s |> act!({:cast, id}) |> pay() |> resolve()
      s = s |> act!({:target, {:player, second}}) |> resolve()

      assert Enum.sort(names(s, second, :exile)) == [
               "Ancestral Recall",
               "Forest",
               "Grizzly Bears"
             ]

      assert %{kind: :cast_among, player: ^first} = decision(s)
      assert length(options(s)) == 3
      recall = Enum.find(decision(s).context.cards, &(&1.card.name == "Ancestral Recall")).id
      s = s |> act!({:choose, recall}) |> act!({:target, {:player, first}}) |> resolve()
      assert count(s, first, :hand) == 3
      assert "Ancestral Recall" in graveyard(s, second)
    end
  end

  test "Gandalf's Flameshape: the two cards playable while you control a Wizard" do
    {s, id, first, _} = game("Gandalf, Goblins' Bane")
    {_, s} = library(s, first, ["Mox Jet", "Forest", "Sol Ring", "Island"])
    s = s |> act!({:cast_with, id, :adventure}) |> pay() |> resolve()
    jet = Enum.find(State.player(s, first).exile, &(&1.card.name == "Mox Jet")).id
    refute {:cast_with, jet, :may_play} in options(s)
    s = lands(s, first, "Mountain", 3)
    [gandalf] = for o <- State.player(s, first).exile, o.card.name =~ "Gandalf", do: o.id
    s = s |> act!({:cast_with, gandalf, :on_adventure}) |> pay() |> resolve()
    assert {:cast_with, jet, :may_play} in options(s)
    s = s |> pass_until(at(3, :main1)) |> act!({:cast_with, jet, :may_play})
    s = finish(s)
    assert [_] = mine(s, first, "Mox Jet")
    assert life(s, 1 - first) == 19
  end
end
