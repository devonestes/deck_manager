defmodule Doppelgang.CardAuditO1LandsTest do
  # The 100 Ornithopters cube's lands and legends, against their official text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{CardAudit, Scenario, Table}

  alias Doppelgang.State

  defp activations(s, id), do: for({:activate, ^id, i} <- options(s), do: i)
  defp mana(s, p), do: State.player(s, p).mana
  defp none(d), do: if(:no_target in d.options, do: :no_target, else: no(d))

  defp library(s, p, names) do
    s = State.update_player(s, p, &%{&1 | library: []})
    names |> Enum.reverse() |> Enum.reduce(s, fn n, s -> s |> on_top(p, n) |> elem(1) end)
  end

  describe "Axgard Armory" do
    setup do
      {s, a, _} = table()
      {card, s} = give(s, a, "Axgard Armory")
      played = act!(s, {:play_land, card})
      [%{tapped: true}] = mine(played, a, "Axgard Armory")
      {armory, s} = put(s, a, "Axgard Armory")
      s = s |> lands(a, "Mountain", 3) |> lands(a, "Plains", 1)
      {:ok, s: s, a: a, armory: armory}
    end

    test "an Aura and an Equipment", c do
      s = library(c.s, c.a, ["Embercleave", "Footfall Crater", "Serra Angel"])
      s = s |> activate(c.armory, 1) |> both_pass()
      assert offered(s) == ["Footfall Crater"]
      s = s |> pick("Footfall Crater")
      assert offered(s) == ["Embercleave"]
      s = pick(s, "Embercleave")
      assert "Embercleave" in hand(s, c.a) and "Footfall Crater" in hand(s, c.a)
      assert graveyard(s, c.a) == ["Axgard Armory"]
    end

    test "or only an Equipment", c do
      s = library(c.s, c.a, ["Embercleave", "Footfall Crater", "Serra Angel"])
      s = s |> activate(c.armory, 1) |> both_pass() |> act!(:fail_to_find) |> pick("Embercleave")
      refute "Footfall Crater" in hand(s, c.a)
      assert "Embercleave" in hand(s, c.a)
      assert s.pending == nil
    end
  end

  test "Fiery Islet and Nurturing Peatland: a life for a colour; a card for {1} and themselves" do
    for {name, colours} <- [{"Fiery Islet", [:U, :R]}, {"Nurturing Peatland", [:B, :G]}] do
      {s, a, _} = table()
      {land, s} = put(s, a, name)
      assert activations(s, land) == [0, 1]

      for {colour, i} <- Enum.with_index(colours) do
        paid = act!(s, {:activate, land, i})
        assert mana(paid, a) == %{colour => 1} and life(paid, a) == 19
      end

      # Its own mana can't pay for its ability.
      s = lands(s, a, "Plains", 1)
      hand = length(hand(s, a))
      s = s |> activate(land, 2) |> both_pass()
      assert length(hand(s, a)) == hand + 1 and graveyard(s, a) == [name]
      assert life(s, a) == 20
    end
  end

  describe "Ghost Quarter" do
    setup do
      {s, a, b} = table()
      {quarter, s} = put(s, a, "Ghost Quarter")
      {tundra, s} = put(s, b, "Tundra")
      s = library(s, b, ["Island", "Tundra", "Serra Angel", "Plains"])
      {:ok, s: s, a: a, b: b, quarter: quarter, tundra: tundra}
    end

    test "the land's controller may find a basic, untapped", c do
      s = c.s |> activate(c.quarter, 1, [permanent(c.tundra)]) |> both_pass()
      assert decision(s).player == c.b and asked?(s, :may)
      declined = act!(s, :no)
      assert length(State.player(declined, c.b).library) == 4
      assert mine(declined, c.b, "Tundra") == []
      s = act!(s, :yes)
      assert offered(s) == ["Island", "Plains"]
      s = pick(s, "Island")
      assert [%{tapped: false}] = mine(s, c.b, "Island")
    end

    test "an indestructible land isn't destroyed, its controller searches all the same", c do
      {safe, s} = give(c.s, c.b, "Tamiyo's Safekeeping")
      s = s |> lands(c.b, "Forest", 1) |> activate(c.quarter, 1, [permanent(c.tundra)])
      s = s |> act!(:pass) |> cast(safe, [{:permanent, c.tundra}]) |> both_pass()
      # Hexproof as well: no legal target, nothing happens.
      s = both_pass(s)
      assert s.pending == nil and on_battlefield?(s, c.tundra)
      {skill, s} = give(c.s, c.a, "Blacksmith's Skill")
      s = s |> lands(c.a, "Plains", 1) |> activate(c.quarter, 1, [permanent(c.tundra)])
      _ = skill

      s =
        State.update_permanent(s, c.tundra, fn o ->
          %{o | card: %{o.card | keywords: [:indestructible]}}
        end)

      s = both_pass(s)
      assert decision(s).player == c.b
      s = s |> act!(:yes) |> pick("Plains")
      assert on_battlefield?(s, c.tundra) and length(mine(s, c.b, "Plains")) == 1
    end

    test "targeting itself: nothing", c do
      s = c.s |> activate(c.quarter, 1, [permanent(c.quarter)]) |> both_pass()
      assert s.pending == nil and graveyard(s, c.a) == ["Ghost Quarter"]
    end
  end

  describe "Spymaster's Vault" do
    test "tapped unless you control a Swamp" do
      {s, a, b} = table()
      {_, s} = put(s, b, "Swamp")
      {vault, s} = give(s, a, "Spymaster's Vault")
      assert [%{tapped: true}] = s |> act!({:play_land, vault}) |> mine(a, "Spymaster's Vault")
      {_, s} = put(s, a, "Bayou")
      assert [%{tapped: false}] = s |> act!({:play_land, vault}) |> mine(a, "Spymaster's Vault")
    end

    test "X the creatures that died this turn, anyone's and tokens; none, nothing; gone, nothing" do
      {s, a, b} = table()
      {vault, s} = put(s, a, "Spymaster's Vault")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = lands(s, a, "Swamp", 1)
      hand = length(hand(s, a))
      nothing = s |> activate(vault, 1, [permanent(bears)]) |> both_pass()
      assert length(hand(nothing, a)) == hand and nothing.pending == nil

      {one, s} = put(s, b, "Grizzly Bears")
      {two, s} = put(s, a, "Grizzly Bears", token: true)
      {three, s} = put(s, a, "Mind Stone")
      s = Enum.reduce([one, two, three], s, &buried(&2, &1))
      s = s |> activate(vault, 1, [permanent(bears)])
      {_, s} = give(s, a, "Serra Angel")
      # Two cards drawn, two discarded: one of them a land.
      connived = both_pass(s)
      assert length(hand(connived, a)) == hand + 1 + 2
      connived = connived |> pick("Serra Angel") |> pick("Plains")
      assert counters(connived, bears, :p1p1) == 1
      gone = s |> buried(bears) |> both_pass()
      # Its only target is illegal: nothing at all.
      assert gone.pending == nil and length(hand(gone, a)) == hand + 1
    end
  end

  describe "Inventors' Fair" do
    setup do
      {s, a, b} = start()
      {fair, s} = put(s, a, "Inventors' Fair")
      {[one, two], s} = put_all(s, a, ["Mind Stone", "Ornithopter"])
      {:ok, s: s, a: a, b: b, fair: fair, one: one, two: two}
    end

    test "a life at your upkeep with three artifacts, then and as it resolves", c do
      s = pass_until(c.s, at(3, :main1))
      assert life(s, c.a) == 20
      {third, s} = put(s, c.a, "Mind Stone")
      s = pass_until(s, at(5, :upkeep))
      assert length(s.stack) == 1
      assert life(both_pass(s), c.a) == 21
      assert s |> buried(third) |> both_pass() |> life(c.a) == 20
    end

    test "searches for an artifact card, the count checked only as it's activated", c do
      s = c.s |> lands(c.a, "Plains", 4) |> pass_until(at(1, :main1))
      refute 1 in activations(s, c.fair)
      {third, s} = put(s, c.a, "Sol Ring", tapped: true)
      s = library(s, c.a, ["Embercleave", "Serra Angel", "Footfall Crater"])
      s = s |> activate(c.fair, 1) |> buried(third) |> buried(c.one) |> both_pass()
      assert offered(s) == ["Embercleave"]
      assert :fail_to_find in options(s)
      s = pick(s, "Embercleave")
      assert "Embercleave" in hand(s, c.a) and mine(s, c.a, "Inventors' Fair") == []
    end
  end

  test "Three Tree City: the type as it enters; a colour's worth of your creatures of it" do
    {s, a, b} = table()
    {city, s} = give(s, a, "Three Tree City")
    {_, s} = put_all(s, a, ["Ornithopter", "Ornithopter", "Grizzly Bears", "Mind Stone"])
    {_, s} = put(s, b, "Ornithopter")
    s = act!(s, {:play_land, city})
    refute {:creature_type, :equipment} in options(s)
    s = act!(s, {:creature_type, :thopter})
    [%{id: city, tapped: false}] = mine(s, a, "Three Tree City")
    s = lands(s, a, "Plains", 2)
    # {R} for two Thopters, the {2} from mana already made.
    s = Enum.reduce(mine(s, a, "Plains"), s, &act!(&2, {:activate, &1.id, 0}))
    paid = act!(s, {:activate, city, 4})
    assert mana(paid, a) == %{R: 2}
  end

  test "Three Tree City's mana casts a spell, its own cost paid as the spell is" do
    {s, a, _} = table()
    {_, s} = put(s, a, "Three Tree City", chosen_type: :thopter)
    {_, s} = put_all(s, a, List.duplicate("Ornithopter", 4))
    {card, s} = give(s, a, "Kyren Negotiations")
    s = lands(s, a, "Plains", 1)
    refute {:cast, card} in options(s)
    s = lands(s, a, "Plains", 1)
    assert {:cast, card} in options(s)
    s = s |> cast(card) |> both_pass()
    assert length(mine(s, a, "Kyren Negotiations")) == 1
  end

  test "Yavimaya Hollow: any creature, regenerated once" do
    {s, a, b} = table()
    {hollow, s} = put(s, a, "Yavimaya Hollow")
    {theirs, s} = put(s, b, "Grizzly Bears")
    s = s |> lands(a, "Forest", 1) |> lands(a, "Mountain", 2)
    s = s |> activate(hollow, 1, [permanent(theirs)]) |> both_pass()
    {[one, two], s} = Enum.map_reduce([1, 2], s, fn _, s -> give(s, a, "Lightning Bolt") end)
    s = s |> cast(one, [{:permanent, theirs}]) |> both_pass()
    assert State.permanent(s, theirs).tapped and damage(s, theirs) == 0
    s = s |> cast(two, [{:permanent, theirs}]) |> both_pass()
    refute on_battlefield?(s, theirs)
  end

  describe "The Meathook Massacre" do
    test "-X/-X for each creature then; a life lost or gained for each that dies" do
      {s, a, b} = table()
      {[bears, angel], s} = put_all(s, a, ["Grizzly Bears", "Serra Angel"])
      {_, s} = put_all(s, b, ["Grizzly Bears", "Ornithopter"])
      {card, s} = give(s, a, "The Meathook Massacre")
      s = s |> lands(a, "Swamp", 4) |> act!({:cast, card}) |> act!({:x, 2}) |> pay()
      s = both_pass(s)
      {late, s} = put(s, b, "Colossal Dreadmaw")
      s = both_pass(s)
      assert size(s, late) == {4, 4} and size(s, angel) == {2, 2}
      refute on_battlefield?(s, bears)
      s = finish(s)
      assert {life(s, a), life(s, b)} == {22, 19}
      {new, s} = put(s, b, "Colossal Dreadmaw")
      assert size(s, new) == {6, 6}
      s = pass_until(s, at(2, :upkeep))
      assert size(s, angel) == {4, 4}
    end

    test "put onto the battlefield, X is 0" do
      {s, a, b} = table()
      {bears, s} = put(s, b, "Ornithopter")
      {_, s} = in_graveyard(s, a, "The Meathook Massacre")
      {card, s} = give(s, a, "Sevinne's Reclamation")
      s = s |> lands(a, "Plains", 3) |> act!({:cast, card})
      s = s |> act!(hd(options(s))) |> pay() |> finish()
      assert length(mine(s, a, "The Meathook Massacre")) == 1
      assert on_battlefield?(s, bears) and size(s, bears) == {0, 2}
    end
  end

  describe "Vraska, Golgari Queen" do
    setup do
      {s, a, b} = start()
      s = pass_until(s, at(1, :main1))
      {vraska, s} = put(s, a, "Vraska, Golgari Queen", counters: %{loyalty: 4})
      {:ok, s: s, a: a, b: b, vraska: vraska}
    end

    test "+2: another permanent, not herself, or none", c do
      alone = c.s |> act!({:activate, c.vraska, 0}) |> both_pass()
      assert alone.pending == nil and life(alone, c.a) == 20
      {land, s} = put(c.s, c.a, "Plains")
      {_, s} = put(s, c.b, "Plains")
      hand = length(hand(s, c.a))
      s = s |> act!({:activate, c.vraska, 0}) |> both_pass()
      assert counters(s, c.vraska, :loyalty) == 6
      assert length(hand(act!(s, :no), c.a)) == hand
      s = act!(s, :yes)
      s = if s.pending, do: act!(s, {:sacrifice, land}), else: s
      refute on_battlefield?(s, land)
      assert life(s, c.a) == 21 and length(hand(s, c.a)) == hand + 1
    end

    test "-3: a nonland permanent of 3 or less, X as 0, tokens too", c do
      {[angel, warhammer, massacre, land], s} =
        put_all(c.s, c.b, ["Serra Angel", "Loxodon Warhammer", "The Meathook Massacre", "Plains"])

      s = act!(s, {:activate, c.vraska, 1})
      assert permanent(warhammer) in options(s) and permanent(massacre) in options(s)
      assert permanent(c.vraska) not in options(s)
      refute permanent(angel) in options(s) or permanent(land) in options(s)
      s = s |> act!(permanent(massacre)) |> both_pass()
      refute on_battlefield?(s, massacre)
      assert counters(s, c.vraska, :loyalty) == 1
    end

    test "-9: an emblem that ends the game with one hit, not on a block or noncombat damage", c do
      {bears, s} = put(c.s, c.a, "Grizzly Bears")
      refute 2 in activations(s, c.vraska)
      s = State.update_permanent(s, c.vraska, &%{&1 | counters: %{loyalty: 9}})
      s = s |> act!({:activate, c.vraska, 2}) |> both_pass()
      refute on_battlefield?(s, c.vraska)
      {bolt, s} = give(s, c.a, "Lightning Bolt")
      s = s |> lands(c.a, "Mountain", 1) |> cast(bolt, [{:player, c.b}]) |> finish()
      assert s.result == nil
      s = s |> to_attacks() |> attack([bears])
      s = play_until(s, &(&1.result != nil or &1.turn == 4), &none/1)
      assert s.result != nil
    end
  end
end
