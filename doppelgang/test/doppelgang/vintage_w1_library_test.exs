defmodule Doppelgang.VintageW1LibraryTest do
  # Cards looked at or revealed on top of a library, and cards put into one.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.CardsInZones

  alias Doppelgang.State

  @top ["Black Lotus", "Mox Jet", "Island", "Grizzly Bears", "Sol Ring", "Forest", "Mox Ruby"]

  defp spell(name, top \\ @top) do
    {s, first, second} = start()
    s = Enum.reduce(~w(Tundra Badlands Bayou), s, &lands(&2, first, &1, 3))
    {ids, s} = library(s, first, top)
    {id, s} = give(s, first, name)
    {main(s), id, ids, first, second}
  end

  test "Ponder: the three in any order, a shuffle if you like, and a card" do
    {s, id, [a, b, c | _], first, _} = spell("Ponder")
    s = s |> cast(id) |> resolve()
    assert length(options(s)) == 6
    s = s |> act!({:top_order, [c, a, b]}) |> act!(:no)
    assert "Island" in names(s, first, :hand)
    assert Enum.take(names(s, first, :library), 3) == ["Black Lotus", "Mox Jet", "Grizzly Bears"]
    # They know the two they put back.
    assert State.player(s, first).known_top == 2
  end

  test "Sensei's Divining Top: looks at three, or draws and goes back on top" do
    {s, first, _} = start()
    {top, s} = put(s, first, "Sensei's Divining Top")
    s = lands(s, first, "Island", 1)
    {[a, b, c | _], s} = library(s, first, @top)
    s = main(s)
    look = s |> activate(top, 0) |> resolve() |> act!({:top_order, [b, c, a]})
    assert Enum.take(names(look, first, :library), 3) == ["Mox Jet", "Island", "Black Lotus"]
    s = s |> act!({:activate, top, 1}) |> resolve()
    assert "Black Lotus" in names(s, first, :hand)
    assert hd(names(s, first, :library)) == "Sensei's Divining Top"
  end

  test "Stock Up: two of the top five to hand, the rest to the bottom in any order" do
    {s, id, [a, b, c, d, e | _], first, _} = spell("Stock Up")
    s = s |> cast(id) |> resolve()
    assert length(options(s)) == 10
    s = s |> act!({:take, [a, e]}) |> act!({:bottom_order, [d, b, c]})
    assert ["Black Lotus", "Sol Ring"] -- names(s, first, :hand) == []

    assert names(s, first, :library) == [
             "Forest",
             "Mox Ruby",
             "Grizzly Bears",
             "Mox Jet",
             "Island"
           ]
  end

  describe "Expressive Iteration" do
    test "one to hand, one to the bottom, one exiled that may be played this turn" do
      {s, id, [a, b, c | _], first, _} = spell("Expressive Iteration")
      s = s |> cast(id) |> resolve()
      s = s |> act!({:take, [a]}) |> act!({:take, [b]})
      assert options(s) == [{:take, [c]}]
      s = act!(s, {:take, [c]})
      assert "Black Lotus" in names(s, first, :hand)
      assert List.last(names(s, first, :library)) == "Mox Jet"
      assert names(s, first, :exile) == ["Island"]
      [island] = State.player(s, first).exile
      assert {:play_exiled_land, island.id} in options(s)
      s = pass_until(s, at(3, :main1))
      refute {:play_exiled_land, island.id} in options(s)
    end

    test "with fewer cards, as many places as there are cards" do
      {s, id, _, first, _} = spell("Expressive Iteration", ["Sol Ring", "Forest"])
      s = s |> cast(id) |> finish()
      assert count(s, first, :library) == 1
      assert names(s, first, :exile) == []
    end
  end

  test "Pillage the Bog: twice as many cards as lands, and it can be plotted" do
    {s, id, _, first, _} = spell("Pillage the Bog", List.duplicate("Forest", 25))
    s = s |> cast(id) |> resolve()
    assert length(decision(s).context.cards) == 18
    s = finish(s)
    assert "Forest" in names(s, first, :hand)
    assert count(s, first, :library) == 24
  end

  test "Narset and Thundertrap Trainer: a noncreature, nonland card from the top four, or none" do
    {s, first, _} = start()
    {narset, s} = put(s, first, "Narset, Parter of Veils", counters: %{loyalty: 5})

    {[_, _, _, ring | _], s} =
      library(s, first, ["Island", "Grizzly Bears", "Ornithopter", "Sol Ring", "Mox Jet"])

    s = s |> main() |> act!({:activate, narset, 0}) |> resolve()
    assert Enum.sort(options(s)) == Enum.sort([{:take, []}, {:take, [ring]}])
    s = act!(s, {:take, [ring]})
    assert "Sol Ring" in names(s, first, :hand)
    assert hd(names(s, first, :library)) == "Mox Jet"
  end

  describe "Jace, the Mind Sculptor" do
    setup do
      {s, first, second} = start()
      {jace, s} = put(s, first, "Jace, the Mind Sculptor", counters: %{loyalty: 12})
      %{s: main(s), jace: jace, first: first, second: second}
    end

    test "+2: the top card of either library, left there or put on the bottom", c do
      {[a | _], s} = library(c.s, c.second, @top)
      s = s |> act!({:activate, c.jace, 0}) |> act!({:target, {:player, c.second}}) |> resolve()
      assert %{player: p, context: %{cards: [%{id: ^a}]}} = decision(s)
      assert p == c.first
      kept = act!(s, {:take, []})
      assert names(kept, c.second, :library) == @top
      s = act!(s, {:take, [a]})
      assert names(s, c.second, :library) == tl(@top) ++ ["Black Lotus"]
    end

    test "0: three cards, then two back on top", c do
      {_, s} = library(c.s, c.first, @top)
      {_, s} = hand(s, c.first, ["Mox Pearl"])
      s = s |> act!({:activate, c.jace, 1}) |> resolve()

      put_back = fn s, name ->
        act!(s, {:put_back, Enum.find(State.hand(s, c.first), &(&1.card.name == name)).id})
      end

      s = s |> put_back.("Island") |> put_back.("Mox Pearl")
      assert Enum.take(names(s, c.first, :library), 3) == ["Mox Pearl", "Island", "Grizzly Bears"]
      assert Enum.sort(names(s, c.first, :hand)) == ["Black Lotus", "Mox Jet"]
    end

    test "-12: the library exiled, and the hand is the library", c do
      {_, s} = library(c.s, c.second, @top)
      {_, s} = hand(s, c.second, ["Mox Pearl", "Swamp"])
      s = s |> act!({:activate, c.jace, 3}) |> act!({:target, {:player, c.second}}) |> resolve()
      assert Enum.sort(names(s, c.second, :library)) == ["Mox Pearl", "Swamp"]
      assert names(s, c.second, :hand) == []
      assert count(s, c.second, :exile) == 7
    end
  end

  test "Torsten: any number of creature and land cards from the top seven" do
    {s, first, _} = start()
    s = s |> lands(first, "Savannah", 7)
    {[_, _, island, bears | _], s} = library(s, first, @top)
    {torsten, s} = give(s, first, "Torsten, Founder of Benalia")
    s = s |> main() |> cast(torsten) |> resolve() |> resolve()
    assert {:take, [island, bears]} in options(s) or {:take, [bears, island]} in options(s)
    s = act!(s, Enum.max_by(options(s), fn {:take, ids} -> length(ids) end))
    assert ["Island", "Grizzly Bears", "Forest"] -- names(s, first, :hand) == []
    assert count(s, first, :library) == 4
  end

  test "Atraxa: a card for each card type, no card for two" do
    {s, first, _} = start()
    s = Enum.reduce(~w(Tundra Bayou), s, &lands(&2, first, &1, 4))
    top = ["Ornithopter", "Sol Ring", "Grizzly Bears", "Lightning Bolt", "Counterspell", "Ponder"]

    {_, s} =
      library(
        s,
        first,
        top ++ ["Island", "Forest", "Exhume", "Fable of the Mirror-Breaker" | @top]
      )

    {atraxa, s} = give(s, first, "Atraxa, Grand Unifier")
    {_, s} = {nil, s}
    s = s |> main() |> cast(atraxa) |> resolve() |> resolve()
    most = fn d -> List.last(d.options) end
    before = count(s, first, :hand)
    s = finish(s, most)
    # An artifact, a creature, an instant, a land, a sorcery and an enchantment.
    assert count(s, first, :hand) == before + 6
    assert count(s, first, :library) == 4 + 7
  end

  describe "Thassa's Oracle" do
    defp oracle(library) do
      {s, first, _} = start()
      s = lands(s, first, "Island", 2)
      {ids, s} = library(s, first, library)
      {oracle, s} = give(s, first, "Thassa's Oracle")
      {s |> main() |> cast(oracle) |> resolve() |> resolve(), ids, first}
    end

    test "looks at as many cards as devotion to blue, keeping up to one on top" do
      {s, [a, b | _], first} = oracle(["Mox Jet", "Sol Ring", "Forest", "Island"])
      assert Enum.sort(options(s)) == Enum.sort([{:take, []}, {:take, [a]}, {:take, [b]}])
      s = act!(s, {:take, [b]})
      assert names(s, first, :library) == ["Sol Ring", "Forest", "Island", "Mox Jet"]
      assert Doppelgang.result(s) == nil
    end

    test "wins with a library no bigger than that, empty ones too" do
      for library <- [["Mox Jet", "Sol Ring"], []] do
        {s, _, first} = oracle(library)
        s = finish(s)
        assert %{winner: ^first} = Doppelgang.result(s)
      end
    end
  end

  test "Unexpectedly Absent: under the top X cards of its owner's library" do
    {s, first, second} = start()
    {ring, s} = put(s, second, "Sol Ring")
    s = lands(s, first, "Plains", 5)
    {_, s} = library(s, second, ["Mox Jet", "Island", "Forest"])
    {absent, s} = give(s, first, "Unexpectedly Absent")
    s = main(s)

    for {x, at} <- [{0, 0}, {2, 2}, {3, 3}] do
      s = s |> act!({:cast, absent}) |> act!({:x, x}) |> act!({:target, {:permanent, ring}})
      s = s |> pay() |> resolve()
      assert Enum.at(names(s, second, :library), at) == "Sol Ring"
    end
  end

  test "Oust: second from the top, and its controller gains 3 life" do
    {s, id, _, _, second} = spell("Oust")
    {bears, s} = put(s, second, "Grizzly Bears")
    s = s |> cast(id, [{:permanent, bears}]) |> resolve()
    assert Enum.at(names(s, second, :library), 1) == "Grizzly Bears"
    assert life(s, second) == 23
  end

  describe "Caustic Bronco" do
    defp attacking(saddle?) do
      {s, first, second} = start()
      {bronco, s} = put(s, first, "Caustic Bronco")
      {helper, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 1})
      s = pass_until(s, at(3, :main1))
      {_, s} = library(s, first, ["Grizzly Bears", "Forest"])

      s =
        if saddle?,
          do: s |> act!({:activate, bronco, 0}) |> act!({:tap, helper}) |> resolve(),
          else: s

      s = s |> to_attacks() |> act!({:attack, bronco}) |> act!(:done) |> resolve()
      assert "Grizzly Bears" in names(s, first, :hand)
      {life(s, first), life(s, second)}
    end

    test "the card's mana value from you, or from each opponent if it's saddled" do
      assert attacking(false) == {18, 20}
      assert attacking(true) == {20, 18}
    end
  end

  describe "Palantír of Orthanc" do
    test "a card, or cards milled and life lost for their mana value, at the opponent's choice" do
      {s, first, second} = start()
      {ball, s} = put(s, first, "Palantír of Orthanc", counters: %{influence: 1})
      {_, s} = library(s, first, ["Grizzly Bears", "Time Spiral", "Forest"])
      hand = count(s, first, :hand)
      s = pass_until(s, &(&1.step == :end and &1.pending != nil))
      s = s |> act!({:target, {:player, second}}) |> resolve()
      assert %{kind: :scry} = decision(s)
      s = act!(s, hd(options(s)))
      top = names(s, first, :library)
      assert %{kind: :may, player: ^second} = decision(s)
      yes = act!(s, :yes)
      assert count(yes, first, :hand) == hand + 1
      no = act!(s, :no)
      assert State.permanent(no, ball).counters.influence == 2
      assert Enum.sort(graveyard(no, first)) == Enum.sort(Enum.take(top, 2))

      value =
        Enum.sum(
          for n <- Enum.take(top, 2), do: Doppelgang.Card.mana_value(Doppelgang.Card.get(n))
        )

      assert value > 0 and life(no, second) == 20 - value
    end
  end

  test "Portal to Phyrexia: three creatures, then a creature from any graveyard, a Phyrexian too" do
    {s, first, second} = start()
    {_, s} = put(s, first, "Portal to Phyrexia")
    {bears, s} = in_graveyard(s, second, "Grizzly Bears")
    s = pass_until(s, &(&1.turn == 3 and &1.step == :upkeep and &1.pending != nil))
    s = s |> act!({:target, {:card, bears}}) |> resolve()
    [bears] = mine(s, first, "Grizzly Bears")
    types = Doppelgang.Characteristics.subtypes(s, bears)
    assert :phyrexian in types and :bear in types
    assert bears.owner == second

    s = pass_until(s, at(3, :main1))
    s = Enum.reduce(1..4, s, fn _, s -> s |> put(second, "Ornithopter") |> elem(1) end)
    s = State.update_player(s, first, &%{&1 | mana: %{C: 9}})
    {portal, s} = give(s, first, "Portal to Phyrexia")
    s = s |> cast(portal) |> finish()
    assert length(mine(s, second, "Ornithopter")) == 1
  end
end
