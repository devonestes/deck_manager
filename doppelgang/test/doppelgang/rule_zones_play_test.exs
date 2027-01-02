defmodule Doppelgang.RuleZonesPlayTest do
  # What may be played from other zones, for how long and at what cost; and what players can't do.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}

  alias Doppelgang.State

  defp zone(s, p, zone), do: for(o <- Map.fetch!(State.player(s, p), zone), do: o.card.name)
  defp ways(s, id), do: Enum.filter(options(s), &match?({:cast_with, ^id, _}, &1))
  defp prefer(kind), do: fn d -> Enum.find(d.options, hd(d.options), &match?({^kind, _}, &1)) end
  defp yes(%{options: options}), do: if(:yes in options, do: :yes, else: hd(options))

  test "once during each of your turns, a creature spell from the graveyard" do
    {s, first, _} = table()
    {_, s} = put(s, first, "Karador, Ghost Chieftain")
    {bear, s} = in_graveyard(s, first, "Grizzly Bears")
    {other, s} = in_graveyard(s, first, "Grizzly Bears")
    {bolt, s} = in_graveyard(s, first, "Lightning Bolt")
    s = rich(s, first)
    assert [way] = ways(s, bear)
    assert ways(s, bolt) == []
    s = s |> act!(way) |> pay() |> finish()
    assert [_] = mine(s, first, "Grizzly Bears")
    assert ways(s, other) == []
  end

  test "by sacrificing a creature, and exiled as it would go to the graveyard" do
    {s, first, second} = table()
    {_, s} = put(s, first, "Maestros Ascendancy")
    {bolt, s} = in_graveyard(s, first, "Lightning Bolt")
    s = rich(s, first)
    assert ways(s, bolt) == []
    {_, s} = put(s, first, "Grizzly Bears")
    [way] = ways(s, bolt)

    s =
      s
      |> act!(way)
      |> finish(fn d ->
        Enum.find(d.options, hd(d.options), &(&1 == {:target, {:player, second}}))
      end)

    assert life(s, second) == 17
    assert mine(s, first, "Grizzly Bears") == []
    assert zone(s, first, :exile) == ["Lightning Bolt"]
  end

  test "only such lands from the graveyard" do
    {s, first, _} = table()
    {_, s} = put(s, first, "Titania, Nature's Force")
    {forest, s} = in_graveyard(s, first, "Forest")
    {swamp, s} = in_graveyard(s, first, "Swamp")
    assert {:play_graveyard_land, forest} in options(s)
    refute {:play_graveyard_land, swamp} in options(s)
  end

  test "while something holds, its own leave to be cast from there" do
    {s, first, _} = table()
    {crawler, s} = in_graveyard(s, first, "Gravecrawler")
    s = rich(s, first)
    assert ways(s, crawler) == []
    {_, s} = put(s, first, "Gravecrawler")
    assert [_] = ways(s, crawler)
  end

  test "cards exiled with a permanent, spells and no lands" do
    {s, first, _} = table()
    {rona, s} = put(s, first, "Rona, Disciple of Gix")
    {bear, s} = on_top(s, first, "Grizzly Bears")
    s = s |> rich(first) |> activate(rona, 0) |> finish()
    assert zone(s, first, :exile) == ["Grizzly Bears"]
    [%{id: exiled}] = State.player(s, first).exile
    assert bear > 0
    [way] = ways(s, exiled)
    s = s |> act!(way) |> pay() |> finish()
    assert [_] = mine(s, first, "Grizzly Bears")
  end

  test "spells this turn as though they had flash" do
    {s, first, second} = table()
    {canyons, s} = put(s, second, "Winding Canyons")
    {bear, s} = give(s, second, "Grizzly Bears")
    s = s |> lands(second, "Forest", 4) |> act!(:pass)
    refute {:cast, bear} in options(s)
    s = activate(s, canyons, 1)
    s = s |> act!(:pass) |> act!(:pass)
    s = if decision(s).player == first, do: act!(s, :pass), else: s
    assert {:cast, bear} in options(s)
  end

  test "exiled cards for a time: until the next upkeep, during the next turn, that combat" do
    {s, first, _} = table()
    {bottle, s} = put(s, first, "Elkin Bottle")
    {_, s} = on_top(s, first, "Lightning Bolt")
    s = s |> rich(first) |> activate(bottle, 0) |> finish()
    [%{id: exiled}] = State.player(s, first).exile
    assert [_] = ways(s, exiled)
    later = pass_until(s, &(&1.turn == 2 and decision(&1).player == first))
    assert [_] = ways(later, exiled)
    assert ways(pass_until(later, at(3, :main1)), exiled) == []

    {s, first, _} = table()
    {relay, s} = give(s, first, "Galvanic Relay")
    {_, s} = on_top(s, first, "Lightning Bolt")
    s = s |> rich(first) |> cast(relay) |> finish()
    [%{id: exiled}] = State.player(s, first).exile
    assert ways(s, exiled) == []
    assert [_] = s |> pass_until(at(3, :main1)) |> ways(exiled)
  end

  test "a spell of what's milled from an opponent's library, or of a hand revealed" do
    for {name, there} <- [{"Jace's Mindseeker", :library}, {"Mindclaw Shaman", :hand}] do
      {s, first, second} = table()

      {_, s} =
        if there == :hand,
          do: give(s, second, "Divination"),
          else: on_top(s, second, "Divination")

      {id, s} = give(s, first, name)
      before = length(State.player(s, first).library)

      s = s |> rich(first) |> cast(id) |> finish(prefer(:choose))
      assert length(State.player(s, first).library) == before - 2
      assert "Divination" in graveyard(s, second)
    end
  end

  test "what isn't cast of the cards exiled goes where it's said" do
    {s, first, _} = table()
    {_, s} = on_top(s, first, "Grizzly Bears")
    {_, s} = on_top(s, first, "Divination")
    {_, s} = on_top(s, first, "Lightning Bolt")
    {vortex, s} = give(s, first, "Muse Vortex")
    s = s |> rich(first) |> act!({:cast, vortex}) |> act!({:x, 3}) |> pay()
    # Nothing is cast of them.
    s = finish(s, fn d -> if :done in d.options, do: :done, else: hd(d.options) end)

    assert Enum.sort(hand(s, first) -- ["Muse Vortex"])
           |> Enum.filter(&(&1 in ["Divination", "Lightning Bolt"])) == [
             "Divination",
             "Lightning Bolt"
           ]

    assert List.last(State.player(s, first).library).card.name == "Grizzly Bears"
    assert zone(s, first, :exile) == []
  end

  test "a spell from the hand with at most the countered spell's mana value" do
    {s, first, second} = table()
    {bear, s} = give(s, first, "Grizzly Bears")
    {answer, s} = give(s, second, "Reinterpret")
    {small, s} = give(s, second, "Lightning Bolt")
    {_big, s} = give(s, second, "Serra Angel")
    s = s |> rich(first) |> rich(second) |> cast(bear) |> act!(:pass)
    [%{id: spell}] = s.stack
    s = s |> cast(answer, [{:spell, spell}]) |> act!(:pass)
    s = if s.pending == nil, do: act!(s, :pass), else: s
    assert %{kind: :cast_among, options: options} = decision(s)
    assert options == [{:choose, small}, :done]
  end

  test "a card exiled that's red may be cast, and another not" do
    for {name, n} <- [{"Lightning Bolt", 1}, {"Grizzly Bears", 0}] do
      {s, first, _} = table()
      {chandra, s} = put(s, first, "Chandra, Dressed to Kill", counters: %{loyalty: 3})
      {_, s} = on_top(s, first, name)
      s = s |> rich(first) |> activate(chandra, 1) |> finish()
      [%{id: exiled}] = State.player(s, first).exile
      assert length(ways(s, exiled)) == n
    end
  end

  test "an emblem lets such spells be cast from the graveyard, on any turn, and they're exiled" do
    {s, first, second} = table()
    {jaya, s} = put(s, first, "Jaya Ballard", counters: %{loyalty: 8})
    {bolt, s} = in_graveyard(s, first, "Lightning Bolt")
    {bear, s} = in_graveyard(s, first, "Grizzly Bears")
    s = s |> rich(first) |> activate(jaya, 2) |> finish()
    assert ways(s, bear) == []
    s = pass_until(s, &(&1.turn == 2 and decision(&1).player == first))
    [way] = ways(s, bolt)
    s = s |> act!(way) |> act!({:target, {:player, second}}) |> pay() |> finish()
    assert life(s, second) == 17
    assert "Lightning Bolt" in zone(s, first, :exile)
  end

  test "players can't cast spells but in their own turns, or during combat" do
    {s, first, second} = table()
    {bolt, s} = give(s, second, "Lightning Bolt")
    {mine, s} = give(s, first, "Lightning Bolt")
    s = s |> rich(first) |> rich(second)
    assert {:cast, bolt} in options(act!(s, :pass))
    {_, dosan} = put(s, first, "Dosan the Falling Leaf")
    assert {:cast, mine} in options(dosan)
    refute {:cast, bolt} in options(act!(dosan, :pass))

    {_, s} = put(s, first, "Basandra, Battle Seraph")
    combat = pass_until(s, &(&1.step == :beginning_of_combat and decision(&1).player == first))
    refute {:cast, mine} in options(combat)
  end

  test "opponents' hands are seen" do
    {s, first, second} = table()
    {_, s} = give(s, second, "Lightning Bolt")
    refute State.hand_revealed?(s, second)
    {_, s} = put(s, first, "Telepathy")
    assert State.hand_revealed?(s, second)
    refute State.hand_revealed?(s, first)

    assert Enum.any?(
             Doppelgang.View.for_player(s, first).players[second].hand_revealed,
             &(&1.card.name == "Lightning Bolt")
           )
  end

  test "historic cards only from the top of the library" do
    {s, first, _} = table()
    {_, s} = put(s, first, "Crystal Skull, Isu Spyglass")
    s = rich(s, first)
    {ring, on} = on_top(s, first, "Sol Ring")
    assert [_] = ways(on, ring)
    {bear, on} = on_top(s, first, "Grizzly Bears")
    assert ways(on, bear) == []
    {forest, on} = on_top(s, first, "Forest")
    refute {:play_library_land, forest} in options(on)
    _ = &yes/1
  end
end
