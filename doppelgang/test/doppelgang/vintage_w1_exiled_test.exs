defmodule Doppelgang.VintageW1ExiledTest do
  # Cards exiled from a library (or left on top of it), then played or cast.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.CardsInZones

  alias Doppelgang.State

  defp exiled(s, p, name), do: Enum.find(State.player(s, p).exile, &(&1.card.name == name))

  describe "Black Widow, Super Spy" do
    setup do
      {s, first, second} = start()
      {widow, s} = put(s, first, "Black Widow, Super Spy")
      s = lands(s, first, "Island", 2)
      {_, s} = library(s, second, ["Forest", "Forest", "Forest", "Grizzly Bears", "Sol Ring"])
      s = s |> to_attacks() |> attack([widow])
      s = pass_until(s, &(&1.pending != nil and elem(&1.pending, 0) == :resolving))
      %{s: s, widow: widow, first: first, second: second}
    end

    test "a counter, and then the card can't be cast", c do
      s = act!(c.s, :yes)
      assert State.permanent(s, c.widow).counters == %{p1p1: 1}
      # (The second player drew one Forest.)
      assert Enum.sort(names(s, c.second, :exile)) == ["Forest", "Forest", "Grizzly Bears"]
      s = pass_until(s, at(3, :main2))
      refute Enum.any?(options(s), &match?({:cast_with, _, _}, &1))
    end

    test "or no counter, and it may be cast this turn with mana of any type", c do
      s = c.s |> act!(:no) |> pass_until(at(3, :main2))
      bears = exiled(s, c.second, "Grizzly Bears")
      s = s |> act!({:cast_with, bears.id, :may_cast}) |> pay() |> resolve()
      assert [%{owner: owner}] = mine(s, c.first, "Grizzly Bears")
      assert owner == c.second
    end
  end

  test "Headliner Scarlett: no blocks by one player, and the top card each upkeep" do
    {s, first, second} = start()
    s = lands(s, first, "Mountain", 4)
    {bears, s} = put(s, second, "Grizzly Bears")
    {_, s} = put(s, first, "Headliner Scarlett")
    {_, s} = library(s, first, ["Forest", "Sol Ring", "Mox Jet"])
    s = pass_until(s, at(3, :main1))
    land = exiled(s, first, "Forest")
    assert {:play_exiled_land, land.id} in options(s)
    {scarlett, s} = give(s, first, "Headliner Scarlett")
    s = s |> cast(scarlett) |> resolve()
    s = act!(s, List.last(options(s)))
    s = s |> act!({:target, {:player, second}}) |> resolve()
    [blocker, attacker] = Enum.map([bears, scarlett_id(s, first)], &State.permanent(s, &1))
    refute Doppelgang.Combat.can_block?(s, blocker, attacker)
  end

  defp scarlett_id(s, p),
    do: Enum.find(s.battlefield, &(&1.controller == p and &1.card.name =~ "Scarlett")).id

  test "Escape to the Wilds: five cards until the end of your next turn, and a land more" do
    {s, first, _} = start()
    s = s |> lands(first, "Taiga", 5)

    {_, s} =
      library(s, first, [
        "Forest",
        "Mountain",
        "Sol Ring",
        "Mox Jet",
        "Grizzly Bears" | List.duplicate("Plains", 9)
      ])

    {escape, s} = give(s, first, "Escape to the Wilds")
    s = s |> main() |> cast(escape) |> resolve()
    s = s |> act!({:play_exiled_land, exiled(s, first, "Forest").id})
    s = s |> act!({:play_exiled_land, exiled(s, first, "Mountain").id})
    refute Enum.any?(options(s), &match?({:play_land, _}, &1))
    jet = exiled(s, first, "Mox Jet")
    assert {:cast_with, jet.id, :may_play} in options(s)
    s = pass_until(s, at(3, :main1))
    assert {:cast_with, jet.id, :may_play} in options(s)
    s = pass_until(s, at(5, :main1))
    refute {:cast_with, jet.id, :may_play} in options(s)
  end

  describe "Shelldock Isle" do
    defp isle(hidden, library) do
      {s, first, second} = start()

      {_, s} =
        library(s, first, [hidden, "Plains", "Plains", "Plains" | List.duplicate("Plains", 60)])

      {isle, s} = give(s, first, "Shelldock Isle")
      s = s |> main() |> act!({:play_land, isle}) |> resolve()
      hide = Enum.find(decision(s).context.cards, &(&1.card.name == hidden)).id
      s = act!(s, {:take, [hide]})
      s = lands(s, first, "Island", 1)
      s = pass_until(s, at(4, :end))
      {_, s} = library(s, second, List.duplicate("Plains", library))
      [isle] = mine(s, first, "Shelldock Isle")
      s = s |> act!(:pass)
      {s |> act!({:activate, isle.id, 1}) |> pay() |> resolve(), first}
    end

    test "with a library of twenty or fewer, the card is played free as it resolves" do
      {s, first} = isle("Archon of Cruelty", 20)
      s = act!(s, :yes)
      assert [%{card: %{name: "Archon of Cruelty"}}] = s.stack
      s = resolve(s)
      assert [_] = mine(s, first, "Archon of Cruelty")
    end

    test "not with more cards, nor a land outside their own turn" do
      {s, _} = isle("Archon of Cruelty", 21)
      assert s.stack == [] and s.pending == nil
      {s, _} = isle("Tundra", 20)
      assert s.stack == [] and s.pending == nil
    end
  end

  describe "Bolas's Citadel" do
    setup do
      {s, first, second} = start()
      {citadel, s} = put(s, first, "Bolas's Citadel")
      %{s: s, citadel: citadel, first: first, second: second}
    end

    test "lands and spells from the top, for life instead of mana", c do
      {[forest, bears | _], s} =
        library(c.s, c.first, ["Forest", "Grizzly Bears", "Archon of Cruelty"])

      s = s |> main() |> act!({:play_library_land, forest})
      s = act!(s, {:cast_with, bears, :library_top})
      assert life(s, c.first) == 18
      s = resolve(s)
      assert [_] = mine(s, c.first, "Grizzly Bears")
      # Eight life for the next.
      s = State.update_player(s, c.first, &%{&1 | life: 7})
      refute Enum.any?(options(s), &match?({:cast_with, _, _}, &1))
    end

    test "ten nonland permanents for ten life", c do
      s = Enum.reduce(1..9, c.s, fn _, s -> s |> put(c.first, "Ornithopter") |> elem(1) end)
      refute {:activate, c.citadel, 0} in options(main(c.s))
      s = s |> main() |> act!({:activate, c.citadel, 0})
      s = Enum.reduce(1..10, s, fn _, s -> act!(s, hd(options(s))) end)
      s = resolve(s)
      assert life(s, c.second) == 10
      assert mine(s, c.first, "Ornithopter") == [] and mine(s, c.first, "Bolas's Citadel") == []
    end
  end

  describe "Etali, Primal Conqueror" do
    setup do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 7)
      {etali, s} = give(s, first, "Etali, Primal Conqueror")
      %{s: s, etali: etali, first: first, second: second}
    end

    defp etali_enters(c, mine, theirs) do
      s = main(c.s)
      {_, s} = library(s, c.first, mine)
      {_, s} = library(s, c.second, theirs)
      s |> cast(c.etali) |> resolve() |> resolve()
    end

    test "each player's nonland card, both cast free as it resolves", c do
      s = etali_enters(c, ["Forest", "Grizzly Bears", "Sol Ring"], ["Ancestral Recall", "Forest"])
      assert Enum.sort(names(s, c.first, :exile)) == ["Forest", "Grizzly Bears"]
      assert %{kind: :cast_among, player: p} = decision(s)
      assert p == c.first
      recall = exiled(s, c.second, "Ancestral Recall")
      s = s |> act!({:choose, recall.id}) |> act!({:target, {:player, c.first}})
      # The ability goes on: another spell, then both are on the stack.
      bears = exiled(s, c.first, "Grizzly Bears")
      assert options(s) == [{:choose, bears.id}, :done]
      s = act!(s, {:choose, bears.id})
      assert ["Grizzly Bears", "Ancestral Recall"] == for(o <- s.stack, do: o.card.name)
      assert s.priority == c.first and s.resume == nil
      s = finish(s)
      assert [_] = mine(s, c.first, "Grizzly Bears")
      assert "Ancestral Recall" in graveyard(s, c.second)
    end

    test "or none, and a library without a nonland card is all exiled", c do
      s = etali_enters(c, ["Forest", "Forest"], ["Sol Ring", "Forest"])
      assert count(s, c.first, :library) == 0
      s = act!(s, :done)
      assert s.stack == []
      assert "Sol Ring" in names(s, c.second, :exile)
    end

    test "its back gives as many poison counters as its damage", c do
      {etali, s} = put(c.s, c.first, "Etali, Primal Conqueror")
      card = Doppelgang.Card.get_any("Etali, Primal Sickness")
      s = State.update_permanent(s, etali, &%{&1 | card: card})
      s = State.update_player(s, c.second, &%{&1 | life: 40})
      s = s |> to_attacks() |> attack([etali]) |> finish()
      s = pass_until(s, &(&1.result != nil or &1.step == :main2))
      assert %{winner: winner} = Doppelgang.result(s)
      assert winner == c.first
    end
  end

  describe "Ragavan, Nimble Pilferer" do
    test "a Treasure, and the player's top card, a spell to cast this turn" do
      {s, first, second} = start()
      {ragavan, s} = put(s, first, "Ragavan, Nimble Pilferer")
      {_, s} = library(s, second, ["Forest", "Mox Jet", "Sol Ring"])
      s = s |> to_attacks() |> attack([ragavan]) |> pass_until(at(3, :main2))
      assert [_] = mine(s, first, "Treasure")
      jet = exiled(s, second, "Mox Jet")
      s = s |> act!({:cast_with, jet.id, :may_cast}) |> finish()
      assert [%{owner: ^second}] = mine(s, first, "Mox Jet")
    end

    test "dashed, it has haste and goes back to hand" do
      {s, first, _} = start()
      s = lands(s, first, "Mountain", 2)
      {ragavan, s} = give(s, first, "Ragavan, Nimble Pilferer")
      s = s |> main() |> act!({:cast_with, ragavan, :dash}) |> pay() |> finish()
      [o] = mine(s, first, "Ragavan, Nimble Pilferer")
      assert Doppelgang.Characteristics.has?(s, o, :haste)
      s = s |> pass_until(&(&1.step == :end and &1.stack != [])) |> resolve()
      assert "Ragavan, Nimble Pilferer" in names(s, first, :hand)
    end
  end

  describe "Karn, Scion of Urza" do
    setup do
      {s, first, second} = start()
      {karn, s} = put(s, first, "Karn, Scion of Urza", counters: %{loyalty: 5})
      s = main(s)
      {ids, s} = library(s, first, ["Sol Ring", "Mox Jet", "Forest"])
      %{s: s, karn: karn, first: first, second: second, ids: ids}
    end

    test "+1: the opponent chooses which goes to hand; -1 gets the other", c do
      [ring, jet, _] = c.ids
      s = c.s |> act!({:activate, c.karn, 0}) |> resolve()

      assert %{kind: :give_card, player: p, options: [{:give, ^ring}, {:give, ^jet}]} =
               decision(s)

      assert p == c.second
      s = act!(s, {:give, jet})
      assert "Mox Jet" in names(s, c.first, :hand)

      assert [%{card: %{name: "Sol Ring"}, counters: %{silver: 1}}] =
               State.player(s, c.first).exile

      s = s |> pass_until(at(3, :main1)) |> act!({:activate, c.karn, 1}) |> resolve() |> finish()
      assert "Sol Ring" in names(s, c.first, :hand)
    end

    test "-2: a Construct as big as the artifacts", c do
      {_, s} = put(c.s, c.first, "Sol Ring")
      s = s |> act!({:activate, c.karn, 2}) |> resolve()
      [construct] = for o <- s.battlefield, o.token, do: o
      assert Doppelgang.Characteristics.power_toughness(s, construct) == {2, 2}
    end
  end

  test "Currency Converter: a discarded card exiled, then a Treasure or a Rogue for it" do
    {s, first, _} = start()
    {converter, s} = put(s, first, "Currency Converter")
    s = s |> lands(first, "Island", 2) |> main()
    {_, s} = hand(s, first, ["Forest"])
    {_, s} = library(s, first, ["Sol Ring", "Mox Jet", "Mox Ruby"])
    untap = &State.update_permanent(&1, converter, fn o -> %{o | tapped: false} end)

    s = s |> act!({:activate, converter, 0}) |> pay() |> resolve()
    forest = Enum.find(State.hand(s, first), &(&1.card.name == "Forest")).id
    s = s |> act!({:discard, forest}) |> resolve() |> act!(:yes)
    assert names(s, first, :exile) == ["Forest"]
    s = s |> untap.() |> act!({:activate, converter, 1}) |> finish(&List.last(&1.options))
    assert graveyard(s, first) == ["Forest"]
    assert [_] = mine(s, first, "Treasure")
    assert Enum.count(s.battlefield, & &1.token) == 1

    s =
      Enum.reduce(mine(s, first, "Island"), s, fn o, s ->
        State.update_permanent(s, o.id, &%{&1 | tapped: false})
      end)

    s = s |> untap.() |> act!({:activate, converter, 0}) |> pay() |> resolve()
    s = s |> act!(hd(options(s))) |> resolve() |> act!(:yes)
    s = s |> untap.() |> act!({:activate, converter, 1}) |> finish(&List.last(&1.options))
    assert Enum.count(s.battlefield, &(&1.token and :rogue in &1.card.subtypes)) == 1
  end
end
