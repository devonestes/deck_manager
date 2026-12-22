defmodule Doppelgang.VintageW4PlaneswalkersTest do
  # The Vintage Cube's planeswalkers and what they leave behind: emblems, delayed triggers that
  # last until your next turn, a planeswalker that's a creature on your turn.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}

  alias Doppelgang.{Characteristics, State}

  defp walker(s, p, name, loyalty \\ nil) do
    {id, s} = put(s, p, name)
    n = loyalty || Doppelgang.Card.get(name).loyalty
    {id, State.update_permanent(s, id, &%{&1 | counters: %{loyalty: n}})}
  end

  defp types(s, id), do: Characteristics.types(s, State.permanent(s, id))
  defp player(p), do: {:target, {:player, p}}
  defp permanent(id), do: {:target, {:permanent, id}}

  describe "The Wandering Emperor" do
    test "her abilities at instant speed the turn she entered only" do
      {s, first, second} = table()
      s = rich(s, first)
      {bears, s} = put(s, second, "Grizzly Bears", tapped: true)
      s = pass_until(s, &(&1.active == second and &1.step == :main1 and &1.priority == first))
      {emperor, s} = give(s, first, "The Wandering Emperor")
      s = s |> cast(emperor) |> resolve()
      [%{id: id}] = mine(s, first, "The Wandering Emperor")
      s = pass_until(s, &(&1.priority == first))
      assert {:activate, id, 0} in options(s)
      s = if State.permanent(s, bears).tapped, do: s, else: State.tap(s, bears)
      s = s |> activate(id, 2, [permanent(bears)]) |> resolve()
      refute on_battlefield?(s, bears)
      assert life(s, first) == 22 and counters(s, id, :loyalty) == 1

      s = pass_until(s, &(&1.active == first and &1.step == :upkeep and &1.priority == first))
      refute {:activate, id, 0} in options(s)
      s = pass_until(s, &(&1.active == first and &1.step == :main1))
      assert {:activate, id, 0} in options(s)
    end
  end

  test "Elspeth, Storm Slayer: tokens doubled, flying until your next turn" do
    {s, first, second} = table()
    {id, s} = walker(s, first, "Elspeth, Storm Slayer")
    s = s |> activate(id, 0) |> resolve()
    [a, b] = mine(s, first, "Soldier")
    s = pass_until(s, &(&1.turn == 3 and &1.step == :main1))
    s = s |> activate(id, 1) |> resolve()
    assert size(s, a.id) == {2, 2} and size(s, b.id) == {2, 2}
    assert has?(s, a.id, :flying)
    s = pass_until(s, &(&1.active == second and &1.step == :main1))
    assert has?(s, a.id, :flying)
    s = pass_until(s, &(&1.active == first and &1.step == :upkeep))
    refute has?(s, a.id, :flying)
  end

  describe "Garruk, Curse Breaker" do
    test "until your next turn, whenever creatures attack an opponent they get bigger" do
      {s, first, second} = table()
      {id, s} = walker(s, first, "Garruk, Curse Breaker")
      {[a, b, c], s} = put_all(s, first, ["Grizzly Bears", "Llanowar Elves", "Grizzly Bears"])
      {theirs, s} = put(s, second, "Grizzly Bears")
      s = s |> activate(id, 2) |> resolve()
      s = pass_until(s, &(&1.step == :declare_attackers))
      s = s |> act!({:attack, a}) |> act!({:attack, b}) |> act!(:done) |> resolve()
      assert size(s, a) == {4, 4} and size(s, b) == {3, 3}
      assert has?(s, a, :trample)
      assert size(s, c) == {2, 2}

      # The opponent's creatures attack you, not one of your opponents.
      s = pass_until(s, &(&1.active == second and &1.step == :declare_attackers))
      s = s |> act!({:attack, theirs}) |> act!(:done)
      assert s.stack == [] and size(s, theirs) == {2, 2}

      s = pass_until(s, &(&1.active == first and &1.step == :declare_attackers))
      s = s |> act!({:attack, a}) |> act!(:done)
      assert s.stack == [] and size(s, a) == {2, 2}
    end

    test "draws for a creature with power 4" do
      {s, first, _} = table()
      {id, s} = walker(s, first, "Garruk, Curse Breaker")
      before = length(hand(s, first))
      s = s |> activate(id, 1) |> resolve()
      assert length(hand(s, first)) == before + 1
    end
  end

  describe "Kaito, Bane of Nightmares" do
    test "a 3/4 Ninja creature on your turn, a planeswalker on theirs" do
      {s, first, second} = table()
      {id, s} = walker(s, first, "Kaito, Bane of Nightmares")
      assert types(s, id) == [:creature] and size(s, id) == {3, 4}
      assert has?(s, id, :hexproof)
      s = s |> activate(id, 0) |> resolve()
      # The emblem's bonus is for Ninjas, him too.
      assert size(s, id) == {4, 5} and counters(s, id, :loyalty) == 5

      attacked =
        s |> pass_until(&(&1.turn == 3 and &1.step == :declare_attackers)) |> attack([id])

      attacked = finish_combat(attacked)
      assert life(attacked, second) == 16

      s = pass_until(s, &(&1.active == second))
      assert types(s, id) == [:planeswalker]
      refute Characteristics.creature?(s, State.permanent(s, id))
    end

    test "damage to him as a creature costs no loyalty; without loyalty he's gone" do
      {s, first, _} = table()
      {id, s} = walker(s, first, "Kaito, Bane of Nightmares", 2)
      s = Doppelgang.Damage.deal(s, State.permanent(s, id), {:permanent, id}, 2, :damage)
      assert counters(s, id, :loyalty) == 2
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> activate(id, 2, [permanent(bears)]) |> resolve()
      refute on_battlefield?(s, id)
      assert counters(s, bears, :stun) == 2
    end

    test "ninjutsu puts him onto the battlefield attacking, with his loyalty" do
      {s, first, second} = table()
      s = rich(s, first)
      {bears, s} = put(s, first, "Grizzly Bears")
      {kaito, s} = give(s, first, "Kaito, Bane of Nightmares")
      s = s |> pass_until(&(&1.step == :declare_attackers)) |> attack([bears])
      s = pass_until(s, &(&1.step == :declare_blockers and &1.priority == first))
      s = act!(s, {:activate_in_hand, kaito, 0}) |> act!({:return, bears}) |> pay() |> resolve()
      [%{id: id}] = mine(s, first, "Kaito, Bane of Nightmares")
      assert counters(s, id, :loyalty) == 4 and id in s.attackers
      assert s |> finish_combat() |> life(second) == 17
    end
  end

  describe "Minsc & Boo, Timeless Heroes" do
    test "Boo as he enters and each upkeep; sacrificed, damage and cards for his power" do
      {s, first, second} = table()
      s = rich(s, first)
      {card, s} = give(s, first, "Minsc & Boo, Timeless Heroes")
      s = s |> cast(card) |> finish()
      [%{id: id}] = mine(s, first, "Minsc & Boo, Timeless Heroes")
      [boo] = mine(s, first, "Boo")
      assert :legendary in boo.card.supertypes
      s = s |> activate(id, 0, [permanent(boo.id)]) |> resolve()
      assert size(s, boo.id) == {4, 4}
      s = pass_until(s, &(&1.turn == 3 and match?({:resolving, _, _, _}, &1.pending)))
      s = s |> act!(:no) |> pass_until(&(&1.step == :main1))

      s = put_all(s, first, ["Grizzly Bears"]) |> elem(1)
      before = length(hand(s, first))
      s = s |> activate(id, 1) |> act!(:pass) |> act!(:pass)
      s = act!(s, {:sacrifice, Enum.find(mine(s, first, "Boo"), &(&1.counters != %{})).id})
      s = s |> act!(player(second)) |> resolve()
      assert life(s, second) == 16
      assert length(hand(s, first)) == before + 4
    end

    test "another creature sacrificed draws nothing" do
      {s, first, second} = table()
      {id, s} = walker(s, first, "Minsc & Boo, Timeless Heroes")
      {bears, s} = put(s, first, "Grizzly Bears")
      before = length(hand(s, first))
      s = s |> activate(id, 1) |> act!(:pass) |> act!(:pass) |> act!({:sacrifice, bears})
      s = s |> act!(player(second)) |> resolve()
      assert life(s, second) == 18 and length(hand(s, first)) == before
    end
  end

  describe "Teferi, Hero of Dominaria" do
    test "a permanent goes third from the top; two lands untap at the end step" do
      {s, first, second} = table()
      s = rich(s, first)
      {bears, s} = put(s, second, "Grizzly Bears")
      {id, s} = walker(s, first, "Teferi, Hero of Dominaria")
      gone = s |> activate(id, 1, [permanent(bears)]) |> resolve()
      assert Enum.at(State.player(gone, second).library, 2).card.name == "Grizzly Bears"

      s =
        Enum.reduce(s.battlefield, s, fn o, s ->
          if o.id == id, do: s, else: State.tap(s, o.id)
        end)

      s = s |> activate(id, 0) |> resolve()
      s = pass_until(s, &(&1.step == :end and &1.stack != []))
      s = finish(s, fn d -> Enum.max_by(d.options, &length(elem(&1, 1))) end)
      assert Enum.count(s.battlefield, &(&1.controller == first and not &1.tapped)) == 3
    end

    test "the emblem exiles a permanent for each card drawn" do
      {s, first, second} = table()
      s = rich(s, first)
      {theirs, s} = put_all(s, second, ["Grizzly Bears", "Llanowar Elves"])
      {id, s} = walker(s, first, "Teferi, Hero of Dominaria", 8)
      s = s |> activate(id, 2) |> resolve()
      refute on_battlefield?(s, id)
      {spell, s} = give(s, first, "Lórien Revealed")
      s = cast(s, spell)
      # One ability for each of the three cards.
      s = finish(s, &Enum.at(&1.options, rem(&1.context.spell, 2)))
      refute Enum.any?(theirs, &on_battlefield?(s, &1))
    end
  end

  test "Dack Fayden: an artifact for good; the emblem takes what your spells target" do
    {s, first, second} = table()
    s = rich(s, first)
    {[ring, bears], s} = put_all(s, second, ["Sol Ring", "Grizzly Bears"])
    {id, s} = walker(s, first, "Dack Fayden", 6)
    taken = s |> activate(id, 1, [permanent(ring)]) |> resolve()
    assert State.permanent(taken, ring).controller == first
    assert counters(taken, id, :loyalty) == 4

    s = s |> activate(id, 2) |> resolve()
    {bolt, s} = give(s, first, "Lightning Bolt")
    # A spell that targets a player only does nothing.
    assert length(cast(s, bolt, [{:player, second}]).stack) == 1
    s = cast(s, bolt, [{:permanent, bears}])
    assert length(s.stack) == 2
    s = s |> act!(:pass) |> act!(:pass)
    assert State.permanent(s, bears).controller == first
  end

  describe "Tezzeret, Cruel Captain" do
    test "an artifact entering adds loyalty; the emblem animates one" do
      {s, first, _} = table()
      s = rich(s, first)
      {id, s} = walker(s, first, "Tezzeret, Cruel Captain", 7)
      {ring, s} = give(s, first, "Sol Ring")
      s = s |> cast(ring) |> finish()
      assert counters(s, id, :loyalty) == 8
      [%{id: ring}] = mine(s, first, "Sol Ring")
      s = s |> activate(id, 2) |> resolve()
      s = pass_until(s, &(&1.step == :beginning_of_combat and &1.pending != nil))
      s = s |> act!(permanent(ring)) |> resolve()
      assert size(s, ring) == {3, 3} and types(s, ring) == [:artifact, :creature]
      s = pass_until(s, &(&1.turn == 3 and &1.step == :beginning_of_combat and &1.pending != nil))
      s = s |> act!(permanent(ring)) |> resolve()
      assert size(s, ring) == {6, 6}
    end

    test "0: untaps, and a counter for an artifact creature" do
      {s, first, _} = table()
      {id, s} = walker(s, first, "Tezzeret, Cruel Captain")
      {cannon, s} = put(s, first, "Walking Ballista", counters: %{p1p1: 1}, tapped: true)
      s = s |> activate(id, 0, [permanent(cannon)]) |> resolve()
      refute State.permanent(s, cannon).tapped
      assert size(s, cannon) == {2, 2}
    end
  end

  describe "Ugin, Eye of the Storms" do
    test "exiles a coloured permanent for each colourless spell, himself first" do
      {s, first, second} = table()
      s = rich(s, first)

      {[ring, bears, elves], s} =
        put_all(s, second, ["Sol Ring", "Grizzly Bears", "Llanowar Elves"])

      {ugin, s} = give(s, first, "Ugin, Eye of the Storms")
      s = cast(s, ugin)
      refute permanent(ring) in options(s)
      s = s |> act!(permanent(bears)) |> resolve()
      refute on_battlefield?(s, bears)
      {map, s} = give(s, first, "Expedition Map")
      s = s |> cast(map) |> act!(permanent(elves)) |> resolve()
      refute on_battlefield?(s, elves)
    end

    test "0 adds mana with the stack; -11 finds any number and casts them free" do
      {s, first, _} = table()
      {id, s} = walker(s, first, "Ugin, Eye of the Storms", 11)
      made = s |> activate(id, 1) |> resolve()
      assert State.player(made, first).mana[:C] == 3

      {_, s} = on_top(s, first, "Sol Ring")
      {_, s} = on_top(s, first, "Grizzly Bears")
      {_, s} = on_top(s, first, "Smuggler's Copter")
      s = s |> activate(id, 2) |> act!(:pass) |> act!(:pass)
      names = fn s -> for c <- decision(s).context.found, do: c.card.name end
      refute "Grizzly Bears" in names.(s)
      s = finish(s)
      exiled = for o <- State.player(s, first).exile, do: o.card.name
      assert "Sol Ring" in exiled and "Smuggler's Copter" in exiled

      [copter] =
        for o <- State.player(s, first).exile, o.card.name == "Smuggler's Copter", do: o.id

      s = s |> act!({:cast_with, copter, :may_cast}) |> pay() |> finish()
      assert [_] = mine(s, first, "Smuggler's Copter")
    end
  end

  describe "Chandra, Torch of Defiance" do
    test "the card on top is cast, or 2 damage" do
      {s, first, second} = table()
      s = rich(s, first)
      {id, s} = walker(s, first, "Chandra, Torch of Defiance")
      {_, s} = on_top(s, first, "Grizzly Bears")
      s = s |> activate(id, 0) |> act!(:pass) |> act!(:pass)
      declined = s |> act!(:no) |> resolve()
      assert life(declined, second) == 18
      cast = s |> act!(:yes) |> pay() |> finish()
      assert life(cast, second) == 20
      assert [_] = mine(cast, first, "Grizzly Bears")
    end

    test "a land can't be cast: 2 damage; the emblem hits for each spell" do
      {s, first, second} = table()
      s = rich(s, first)
      {id, s} = walker(s, first, "Chandra, Torch of Defiance", 7)
      {_, s} = on_top(s, first, "Forest")
      land = s |> activate(id, 0) |> resolve()
      assert life(land, second) == 18

      s = s |> activate(id, 3) |> resolve()
      {bears, s} = give(s, first, "Grizzly Bears")
      s = s |> cast(bears) |> act!(player(second)) |> resolve()
      assert life(s, second) == 15
    end
  end

  test "Avatar of Burgeoning Echoes: Jaces have a -10 of their own" do
    {s, first, _} = table()
    s = lands(s, first, "Forest", 3)
    {avatar, s} = put(s, first, "Avatar of Burgeoning Echoes")
    {land, s} = give(s, first, "Forest")
    s = s |> act!({:play_land, land}) |> resolve()
    [jace] = mine(s, first, "Jace")
    assert counters(s, jace.id, :loyalty) == 2
    s = State.update_permanent(s, jace.id, &%{&1 | counters: %{loyalty: 10}})
    s = s |> activate(jace.id, 2, [permanent(avatar)]) |> resolve()
    assert size(s, avatar) == {6, 7}
  end

  test "an emblem's static abilities: no maximum hand size, retrace" do
    for {text, check} <- [
          {"You have no maximum hand size.", :player_has},
          {"Instant and sorcery cards in your graveyard have retrace.", :graveyard_retrace}
        ] do
      card = "Test {1}\nPlaneswalker — Jace 3\n−1: You get an emblem with \"#{text}\""
      {:ok, card, _} = Doppelgang.Oracle.parse(card)
      assert [%{effects: [{:emblem, [], [static]}]}] = card.abilities
      assert is_map_key(static, check)
    end
  end
end
