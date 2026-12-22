defmodule Doppelgang.CardAuditP2LandsTest do
  # Lands of the Pauper Cube against their text and rulings, and some cards together.
  use ExUnit.Case, async: true

  import Doppelgang.CardAudit
  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp no_hand(s, p), do: State.update_player(s, p, &%{&1 | hand: []})
  defp activations(s, id), do: for({:activate, ^id, i} <- options(s), do: i)
  defp exile(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp prepared(s), do: for({:cast_with, _, _} = o <- options(s), do: o)

  defp play_land(s, p, name) do
    {id, s} = give(no_hand(s, p), p, name)
    s = act!(s, {:play_land, id})
    {hd(Enum.filter(s.battlefield, &(&1.card.name == name and &1.entered == s.turn))).id, s}
  end

  defp library(s, p, names) do
    s = State.update_player(s, p, &%{&1 | library: []})
    Enum.reduce(names, s, fn n, s -> s |> on_top(p, n) |> elem(1) end)
  end

  test "tapped lands and the mana they make" do
    for {name, colours} <- [
          {"Boiling Rock Prison", [:B, :R]},
          {"Lonely Sandbar", [:U]},
          {"Paradox Gardens", [:G, :U]},
          {"Abraded Bluffs", [:R, :W]},
          {"Teetering Peaks", [:R]}
        ] do
      {s, a, _} = table()
      {id, s} = play_land(s, a, name)
      assert State.permanent(s, id).tapped
      s = finish(s)
      s = State.update_permanent(s, id, &%{&1 | tapped: false})
      made = for {^id, _, %{add: add}} <- Doppelgang.Mana.sources(s, a), do: Map.keys(add)
      assert Enum.sort(List.flatten(made)) == colours
    end
  end

  test "bouncelands: any land of yours, itself if there's no other; two colours at once" do
    for {name, mana} <- [
          {"Rakdos Carnarium", %{B: 1, R: 1}},
          {"Selesnya Sanctuary", %{G: 1, W: 1}},
          {"Simic Growth Chamber", %{G: 1, U: 1}}
        ] do
      {s, a, b} = table()
      s = lands(s, b, "Forest", 1)
      {_, alone} = play_land(s, a, name)
      alone = finish(alone)
      assert hand(alone, a) == [name] and mine(alone, a, name) == []
      {plains, s} = put(s, a, "Plains", tapped: true)
      {id, s} = play_land(s, a, name)
      assert State.permanent(s, id).tapped
      s = settle(s)
      assert Enum.sort(options(s)) == Enum.sort([{:choose, plains}, {:choose, id}])
      s = act!(s, {:choose, plains})
      assert hand(s, a) == ["Plains"]
      s = State.update_permanent(s, id, &%{&1 | tapped: false})
      assert for({^id, _, %{add: add}} <- Doppelgang.Mana.sources(s, a), do: add) == [mana]
    end
  end

  test "Landscapes: colourless, a basic of three types tapped, cycling for three colours" do
    for {name, types, off} <- [
          {"Deceptive Landscape", ~w(Plains Swamp Forest), ~w(Island Mountain)},
          {"Foreboding Landscape", ~w(Swamp Forest Island), ~w(Plains Mountain)},
          {"Tranquil Landscape", ~w(Forest Plains Island), ~w(Swamp Mountain)}
        ] do
      {s, a, _} = table()
      s = library(s, a, types ++ off ++ ["Simic Growth Chamber"])
      {id, s} = play_land(s, a, name)
      refute State.permanent(s, id).tapped
      t = act!(s, {:activate, id, 1})
      refute on_battlefield?(t, id)
      t = settle(t)
      assert decision(t).kind == :search
      # Its name before the list of what's offered.
      assert offered(t) == Enum.sort(types)
      t = pick(t, hd(types))
      assert [%{tapped: true}] = mine(t, a, hd(types))
      assert length(State.player(t, a).library) == 5

      {card, s} = give(s, a, name)
      refute {:activate_in_hand, card, 0} in options(s)
      s = Enum.reduce(types, s, &lands(&2, a, &1, 1))
      s = s |> act!({:activate_in_hand, card, 0}) |> pay()
      assert graveyard(s, a) == [name]
      assert s |> finish() |> hand(a) |> length() == 1
    end
  end

  test "Lonely Sandbar cycles; Boiling Rock Prison and Paradox Gardens late in the game" do
    {s, a, _} = table()
    s = no_hand(s, a)
    {sandbar, s} = give(s, a, "Lonely Sandbar")
    s = lands(s, a, "Island", 1)
    c = s |> act!({:activate_in_hand, sandbar, 0}) |> pay() |> finish()
    assert graveyard(c, a) == ["Lonely Sandbar"] and hand(c, a) == ["Plains"]
    {[rock, gardens], s} = put_all(s, a, ["Boiling Rock Prison", "Paradox Gardens"])
    # Four other mana: its own doesn't count, it's tapped as a cost.
    s = lands(s, a, "Forest", 1)
    refute 2 in activations(s, rock)
    s = lands(s, a, "Forest", 2)
    r = s |> activate(rock, 2) |> finish()
    assert graveyard(r, a) == ["Boiling Rock Prison"] and length(hand(r, a)) == 2
    {top, s} = on_top(s, a, "Quick Study")
    g = s |> activate(gardens, 2) |> settle()
    assert Enum.sort(options(g)) == [{:surveil, [], [top]}, {:surveil, [top], []}]
  end

  describe "Haunted Fengraf" do
    test "a creature card at random, among those there as it resolves; none, nothing" do
      {s, a, _} = table()
      {id, s} = put(no_hand(s, a), a, "Haunted Fengraf")
      {_, s} = in_graveyard(s, a, "Doom Blade")
      s = s |> lands(a, "Swamp", 3) |> activate(id, 1)
      none = finish(s)
      assert hand(none, a) == []
      {_, s} = in_graveyard(s, a, "Gravedigger")
      s = finish(s)
      assert hand(s, a) == ["Gravedigger"]
      assert Enum.sort(graveyard(s, a)) == ["Doom Blade", "Haunted Fengraf"]
    end
  end

  test "Teetering Peaks: any creature +2/+0; Abraded Bluffs: 1 damage to the opponent" do
    {s, a, b} = table()
    {[x], s} = put_all(s, a, ["Grizzly Bears"])
    {y, s} = put(s, b, "Grizzly Bears")
    {_, p} = play_land(s, a, "Teetering Peaks")
    assert Enum.sort(options(p)) == Enum.sort([permanent(x), permanent(y)])
    p = p |> act!(permanent(x)) |> finish()
    assert size(p, x) == {4, 2}
    {_, d} = play_land(s, a, "Abraded Bluffs")
    d = finish(d)
    assert {life(d, a), life(d, b)} == {20, 19}
    bluffs = hd(mine(d, a, "Abraded Bluffs"))
    assert :desert in Characteristics.subtypes(d, bluffs)
  end

  describe "Desert" do
    test "1 damage to an attacker at the end of combat only, by either player" do
      {s, a, b} = table()
      {desert, s} = put(s, b, "Desert")
      {own, s} = put(s, a, "Desert")
      {[x, home], s} = put_all(s, a, ["Hissing Iguanar", "Grizzly Bears"])
      s = s |> to_attacks() |> act!({:attack, x}) |> act!(:done)
      assert activations(s, own) == [0]
      s = pass_until(s, &(&1.step == :end_of_combat and &1.priority == a))
      assert life(s, b) == 17
      assert activations(s, own) == [0, 1]
      s = act!(s, :pass)
      s = act!(s, {:activate, desert, 1})
      s = if s.pending, do: act!(s, permanent(x)), else: s
      s = finish(s)
      refute on_battlefield?(s, x)
      assert on_battlefield?(s, home)
    end
  end

  describe "together" do
    test "a prepared creature that lost its abilities, or changed controller, is still prepared" do
      {s, a, b} = table()
      {id, s} = put(s, a, "Spellbook Seeker", prepared: true)
      {aura, s} = give(s, a, "Unable to Scream")
      s = s |> lands(a, "Island", 2) |> lands(b, "Island", 2)
      s = s |> cast(aura, [{:permanent, id}]) |> finish()
      assert [_] = prepared(s)
      s = State.update_permanent(s, id, &%{&1 | controller: b})
      assert prepared(s) == []
      s = pass_until(s, at(2, :main1))
      assert length(prepared(s)) == 1
    end

    test "a flickered Seeker is prepared again" do
      {s, a, _} = table()
      {[seeker, land], s} = put_all(s, a, ["Spellbook Seeker", "Island"])
      {id, s} = give(s, a, "Ghostly Flicker")
      s = s |> lands(a, "Island", 4)
      assert prepared(s) == []
      s = s |> cast(id, [{:permanent, seeker}, {:permanent, land}]) |> finish()
      assert [%{prepared: true}] = mine(s, a, "Spellbook Seeker")
      assert length(prepared(s)) == 1
    end

    test "Detained or pacified, the Kill-Ship isn't stationed, but stations others when petrified" do
      {s, a, b} = table()
      {ship, s} = put(s, a, "Pinnacle Kill-Ship")
      {bears, s} = put(s, a, "Grizzly Bears")
      {aura, s} = put(s, b, "Petrify")
      on_ship = State.set_attached(s, aura, ship)
      assert activations(on_ship, ship) == []
      on_bears = State.set_attached(s, aura, bears)
      assert activations(on_bears, ship) == [0]
    end

    test "Faith's Fetters stops boast and regeneration, not evolve or persist" do
      {s, a, b} = table()
      {one, s} = put(s, a, "Experiment One", counters: %{p1p1: 2})
      {fetters, s} = put(s, b, "Faith's Fetters")
      s = State.set_attached(s, fetters, one)
      assert activations(s, one) == []
      {rhox, s} = give(s, a, "Rhox Veteran")
      s = s |> lands(a, "Plains", 4) |> cast(rhox) |> finish()
      assert counters(s, one, :p1p1) == 3
    end

    test "Putrid Goblin and Unbounded Potential: the counters cancel, and it persists again" do
      {s, a, _} = table()
      {goblin, s} = put(s, a, "Putrid Goblin")
      {rusalka, s} = put(s, a, "Vermin Gorger")
      s = s |> act!({:activate, rusalka, 0}) |> finish()
      [%{id: back}] = mine(s, a, "Putrid Goblin")
      assert back != goblin and counters(s, back, :m1m1) == 1
      {id, s} = give(s, a, "Unbounded Potential")
      s = s |> lands(a, "Plains", 2) |> act!({:cast, id}) |> act!({:modes, [0]})
      s = act!(s, permanent(back))
      s = finish_choice(s) |> pay() |> finish()
      assert counters(s, back, :m1m1) == 0 and counters(s, back, :p1p1) == 0
      s = s |> buried(back) |> act!(:pass) |> finish()
      assert [_] = mine(s, a, "Putrid Goblin")
    end

    defp finish_choice(s) do
      if asked?(s, :target),
        do: s |> act!(List.last(options(s))) |> finish_choice(),
        else: s
    end

    test "Oroku Saki sneaks in against the planeswalker the returned creature attacked" do
      {s, a, b} = table()
      {walker, s} = put(s, b, "Jace, the Mind Sculptor", counters: %{loyalty: 6})
      {x, s} = put(s, a, "Grizzly Bears")
      s = s |> lands(a, "Swamp", 2) |> to_attacks()
      {saki, s} = give(no_hand(s, a), a, "Oroku Saki, Shredder Rising")
      s = s |> act!({:attack, x, walker}) |> act!(:done)
      s = pass_until(s, &(&1.step == :declare_blockers))
      [option] = for {:cast_with, ^saki, _} = o <- options(s), do: o
      s = act!(s, option)
      s = play_until(s, &(&1.pending == nil), &hd(&1.options))
      s = s |> finish() |> finish_combat()
      assert life(s, b) == 20 and counters(s, walker, :loyalty) == 3
      assert hand(s, a) == ["Grizzly Bears"] and exile(s, a) == []
    end

    test "a creature stolen goes back to its owner, whose Dinrova discard it is" do
      {s, a, b} = table()
      {x, s} = put(s, a, "Grizzly Bears", owner: b)
      {id, s} = give(s, a, "Dinrova Horror")
      s = s |> no_hand(b) |> lands(a, "Island", 3) |> lands(a, "Swamp", 3) |> cast(id)
      s = s |> pass_until(&(&1.pending != nil)) |> act!(permanent(x)) |> finish()
      assert graveyard(s, b) == ["Grizzly Bears"] and hand(s, b) == []
    end
  end
end
