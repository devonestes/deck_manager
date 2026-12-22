defmodule Doppelgang.VintageAuditR1CornersTest do
  @moduledoc """
  What the cards of the other audit files do when there's nothing for them: an empty library,
  nothing exiled, a card used before; and cards with a second face played from other zones.
  """
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.CardsInZones

  alias Doppelgang.State

  defp table(n \\ 3) do
    {s, a, b} = start()
    {rich(main(s), a, n), a, b}
  end

  defp rich(s, p, n),
    do: Enum.reduce(~w(Plains Island Swamp Mountain Forest), s, &lands(&2, p, &1, n))

  defp both(s), do: s |> act!(:pass) |> act!(:pass)
  defp untap_all(s), do: %{s | battlefield: Enum.map(s.battlefield, &%{&1 | tapped: false})}
  defp yes(d), do: Enum.find(d.options, &(&1 in [:yes, true])) || hd(d.options)
  defp exiled(s, p, name), do: Enum.find(State.player(s, p).exile, &(&1.card.name == name)).id
  defp top(s, p), do: hd(State.player(s, p).library).id
  defp tokens(s, p), do: for(o <- s.battlefield, o.token, o.controller == p, do: o)

  defp resolving(s, p, name, targets \\ []) do
    {id, s} = give(s, p, name)
    s |> cast(id, targets) |> both()
  end

  defp play(s, p, name, targets \\ [], choose \\ &hd(&1.options)),
    do: s |> resolving(p, name, targets) |> finish(choose)

  defp ways(s, id),
    do: for(o <- options(s), is_tuple(o), elem(o, 0) != :activate, elem(o, 1) == id, do: o)

  describe "an empty library: no older card in its place" do
    test "Ragavan" do
      {s, a, b} = table()
      {r, s} = put(s, a, "Ragavan, Nimble Pilferer")
      {_, s} = library(s, b, ["Llanowar Elves"])
      s = s |> pass_until(at(1, :main2))
      s = Doppelgang.Events.apply(s, {:gain_life, a, 1})
      # A card of theirs exiled some other way this turn.
      s = pass_until(s, at(3, :main1)) |> untap_all()
      {bear, s} = put(s, b, "Grizzly Bears")
      s = play(s, a, "Path to Exile", [{:permanent, bear}])
      {_, s} = library(s, b, [])
      s = s |> pass_until(at(3, :declare_attackers)) |> attack([r]) |> pass_until(at(3, :main2))
      assert [_] = mine(s, a, "Treasure")
      assert ways(untap_all(s), exiled(s, b, "Grizzly Bears")) == []
    end

    test "Headliner Scarlett" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Headliner Scarlett")
      {_, s} = library(s, a, ["Llanowar Elves", "Plains"])
      s = s |> pass_until(at(3, :upkeep)) |> finish()
      elf = exiled(s, a, "Llanowar Elves")
      s = pass_until(s, at(4, :main1))
      {_, s} = library(s, a, [])
      {_, s} = put(s, a, "Jace, Wielder of Mysteries", counters: %{loyalty: 9})
      # Won by drawing: so look in the upkeep's wake.
      s = s |> pass_until(at(5, :upkeep)) |> finish()
      card = Enum.find(State.player(s, a).exile, &(&1.id == elf))
      refute card.may_cast == {:may_play, 5}
    end

    test "Caustic Bronco: no life lost for an older card" do
      {s, a, _} = table()
      {br, s} = put(s, a, "Caustic Bronco")
      {_, s} = library(s, a, ["Plains", "Archon of Cruelty"])
      s = s |> pass_until(at(3, :declare_attackers))
      {_, s} = library(s, a, ["Archon of Cruelty"])
      s = s |> attack([br])
      assert life(s, a) == 12
      s = pass_until(s, at(4, :main1))
      {_, s} = library(s, a, ["Plains"])
      s = s |> pass_until(at(5, :declare_attackers)) |> attack([br])
      assert life(s, a) == 12
    end

    test "Palantír: nothing milled is no life lost, whatever was milled before" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Palantír of Orthanc", counters: %{influence: 1})
      {_, s} = library(s, a, List.duplicate("Archon of Cruelty", 4))
      s = play(s, a, "Emry, Lurker of the Loch")
      assert count(s, a, :graveyard) == 4
      s = pass_until(s, at(1, :end))
      s = finish(s, fn d -> if d.kind == :may, do: :no, else: hd(d.options) end)
      assert life(s, b) == 20
    end

    test "Karn and Atraxa after a Ponder" do
      {s, a, _} = table()
      {_, s} = hand(s, a, [])
      {_, s} = library(s, a, ["Plains", "Island", "Swamp"])
      s = play(s, a, "Ponder")
      {_, s} = library(s, a, [])
      {k, s} = put(s, a, "Karn, Scion of Urza", counters: %{loyalty: 5})
      s = s |> activate(k, 0) |> finish()
      assert count(s, a, :hand) == 1 and count(s, a, :exile) == 0
      s = play(s, a, "Torsten, Founder of Benalia")
      assert count(s, a, :hand) == 1
    end
  end

  test "Currency Converter again, with nothing exiled: no second token" do
    {s, a, _} = table()
    {c, s} = put(s, a, "Currency Converter")
    {_, s} = library(s, a, ["Plains", "Plains"])
    {_, s} = hand(s, a, [])
    s = s |> activate(c, 0) |> finish(&yes/1) |> untap_all()
    s = s |> activate(c, 1) |> finish(&yes/1) |> untap_all()
    assert length(tokens(s, a)) == 1
    s = s |> activate(c, 1) |> finish(&yes/1)
    assert length(tokens(s, a)) == 1
  end

  test "Expressive Iteration short of a card doesn't let an older exiled card be played" do
    {s, a, _} = table()
    {_, s} = library(s, a, ["Ponder", "Oust", "Llanowar Elves", "Plains", "Plains", "Plains"])
    s = play(s, a, "Expressive Iteration")
    [old] = State.player(s, a).exile
    s = pass_until(s, at(3, :main1)) |> untap_all()
    assert ways(s, old.id) == []
    {_, s} = library(s, a, ["Plains", "Plains"])
    s = play(s, a, "Expressive Iteration")
    assert ways(untap_all(s), old.id) == []
  end

  test "Elite Spellbinder with only lands in the hand gives no older card back" do
    {s, a, b} = table()
    s = rich(s, b, 2)
    {bear, s} = put(s, b, "Grizzly Bears")
    s = play(s, a, "Path to Exile", [{:permanent, bear}], &List.last(&1.options))
    {_, s} = hand(s, b, ["Plains"])
    s = play(s, a, "Elite Spellbinder", [], &yes/1)
    s = pass_until(s, at(2, :main1))
    assert ways(s, exiled(s, b, "Grizzly Bears")) == []
  end

  test "what enters together sees each other enter" do
    {s, a, b} = table()
    {[bear], s} = hand(s, a, ["Grizzly Bears"])
    {[station], s} = hand(s, b, ["Blasting Station"])
    s = resolving(s, a, "Show and Tell") |> act!({:put, bear}) |> act!({:put, station})
    assert length(s.stack) == 1 or s.pending != nil
  end

  test "Enduring Innocence: a creature that enters with counters is as big as they make it" do
    {s, a, _} = table()
    {_, s} = put(s, a, "Enduring Innocence")
    {_, s} = hand(s, a, [])
    {ball, s} = give(s, a, "Walking Ballista")
    s = s |> act!({:cast, ball}) |> act!({:x, 3}) |> pay() |> finish()
    assert count(s, a, :hand) == 0
    {ball, s} = give(s, a, "Walking Ballista")
    s = s |> act!({:cast, ball}) |> act!({:x, 2}) |> pay() |> finish()
    assert count(s, a, :hand) == 1
  end

  describe "cards with two faces" do
    test "from the top with Bolas's Citadel: the Adventure for its mana value, a land back face" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Bolas's Citadel")
      {_, s} = library(s, a, ["Gandalf, Goblins' Bane", "Bala Ged Recovery", "Plains", "Plains"])
      gandalf = top(s, a)
      assert length(ways(s, gandalf)) == 2, inspect(options(s))
      adventure = Enum.find(ways(s, gandalf), &(inspect(&1) =~ "adventure"))
      assert adventure, inspect(ways(s, gandalf))
      s1 = s |> act!(adventure) |> finish()
      # {1}{R}.
      assert life(s1, a) == 18
      assert "Gandalf, Goblins' Bane" in names(s1, a, :exile)

      s = State.update_player(s, a, &%{&1 | library: tl(&1.library)})
      recovery = top(s, a)
      land = Enum.find(ways(s, recovery), &(inspect(&1) =~ "land"))
      assert land, inspect(ways(s, recovery))
      s = act!(s, land)
      assert [_] = mine(s, a, "Bala Ged Sanctuary")
      assert life(s, a) == 20
    end

    test "from exile with Escape to the Wilds" do
      {s, a, _} = table()

      {_, s} =
        library(
          s,
          a,
          ["Gandalf, Goblins' Bane", "Bala Ged Recovery", "Plains", "Plains", "Plains"] ++
            List.duplicate("Swamp", 5)
        )

      s = play(s, a, "Escape to the Wilds") |> untap_all()
      assert length(ways(s, exiled(s, a, "Gandalf, Goblins' Bane"))) == 2
      ways = ways(s, exiled(s, a, "Bala Ged Recovery"))
      assert Enum.any?(ways, &(inspect(&1) =~ "land")), inspect(ways)
    end

    test "Elite Spellbinder: the owner may play the land face, for no more mana" do
      {s, a, b} = table()
      {[card], s} = hand(s, b, ["Bala Ged Recovery"])

      s =
        play(s, a, "Elite Spellbinder", [], fn d ->
          if(d.kind == :may, do: :yes, else: hd(d.options))
        end)

      assert names(s, b, :exile) == ["Bala Ged Recovery"]
      refute card in Enum.map(State.player(s, b).hand, & &1.id)
      s = pass_until(s, at(2, :main1))
      ways = ways(s, exiled(s, b, "Bala Ged Recovery"))
      assert [land] = ways
      s = act!(s, land)
      assert [_] = mine(s, b, "Bala Ged Sanctuary")
    end
  end

  describe "an Adventure cast as something resolves" do
    test "Etali: Stomp for nothing, then the Giant for its cost, though it's another player's" do
      {s, a, b} = table()
      {_, s} = library(s, a, ["Oust", "Plains"])
      {_, s} = library(s, b, ["Bonecrusher Giant", "Plains", "Plains"])
      s = resolving(s, a, "Etali, Primal Conqueror") |> both()
      giant = exiled(s, b, "Bonecrusher Giant")

      assert {:choose, giant} in options(s) and
               {:cast_with, giant, {:free, :adventure}} in options(s)

      s = s |> act!({:cast_with, giant, {:free, :adventure}}) |> act!({:target, {:player, b}})
      s = finish(s, &List.last(&1.options)) |> untap_all()
      assert life(s, b) == 18
      giant = exiled(s, b, "Bonecrusher Giant")
      assert [way] = ways(s, giant)
      s = s |> act!(way) |> pay() |> finish()
      assert [%{owner: ^b}] = mine(s, a, "Bonecrusher Giant")
    end

    test "Shelldock Isle: either" do
      {s, a, b} = table()
      {_, s} = library(s, a, ["Bonecrusher Giant", "Plains", "Plains", "Plains", "Plains"])
      giant = top(s, a)
      {[isle], s} = hand(s, a, ["Shelldock Isle"])
      s = s |> act!({:play_land, isle}) |> both() |> act!({:take, [giant]}) |> untap_all()
      [isle] = mine(s, a, "Shelldock Isle")
      s = s |> act!({:activate, isle.id, 1}) |> pay() |> both()
      s = if decision(s).kind == :may, do: act!(s, :yes), else: s
      giant = exiled(s, a, "Bonecrusher Giant")
      s1 = s |> act!({:choose, giant}) |> finish()
      assert [_] = mine(s1, a, "Bonecrusher Giant")

      s2 =
        s
        |> act!({:cast_with, giant, {:free, :adventure}})
        |> act!({:target, {:player, b}})
        |> finish()

      assert life(s2, b) == 18 and mine(s2, a, "Bonecrusher Giant") == []
    end
  end

  test "Displacer Kitten and Portable Hole: the first permanent back, another exiled" do
    {s, a, b} = table()
    {bear, s} = put(s, b, "Grizzly Bears")
    s = resolving(s, a, "Portable Hole") |> act!({:target, {:permanent, bear}}) |> finish()
    {_, s} = put(s, a, "Displacer Kitten")
    {elf, s} = put(s, b, "Llanowar Elves")
    [hole] = mine(s, a, "Portable Hole")
    {bolt, s} = give(s, a, "Lightning Bolt")
    s = s |> cast(bolt, [{:player, b}]) |> act!({:target, {:permanent, hole.id}}) |> both()
    s = s |> act!({:target, {:permanent, elf}}) |> finish()
    assert [_] = mine(s, b, "Grizzly Bears")
    assert names(s, b, :exile) == ["Llanowar Elves"]
  end

  test "Emeritus of Ideation: the copy in exile goes when the creature does; instant speed" do
    {s, a, b} = table()
    s = play(s, a, "Emeritus of Ideation") |> untap_all()
    [e] = mine(s, a, "Emeritus of Ideation")
    prepared = fn s -> Enum.find(options(s), &(is_tuple(&1) and inspect(&1) =~ "prepare")) end
    s1 = pass_until(s, at(2, :upkeep)) |> untap_all()
    s1 = if s1.priority == a, do: s1, else: act!(s1, :pass)
    assert prepared.(s1)
    s2 = s |> play(a, "Oust", [{:permanent, e.id}])
    assert prepared.(s2) == nil

    s3 = %{
      s
      | battlefield:
          Enum.map(s.battlefield, &if(&1.id == e.id, do: %{&1 | controller: b}, else: &1))
    }

    assert prepared.(s3) == nil
  end
end
