defmodule Doppelgang.RuleChoicesUnlessTest do
  # 118.12: what happens unless a player does something; 508.1h, 509.1d: what attacking and blocking cost.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}

  alias Doppelgang.State

  # Answers what may be done with `answer`, everything else with the first option.
  defp may(answer),
    do: fn d ->
      paying = Enum.find(d.options, hd(d.options), &match?({:pay, _}, &1))
      if(answer in d.options, do: answer, else: paying)
    end

  # A creature of the first player's cast with plenty of lands, its trigger played out.
  defp enters(s, first, name, answer) do
    {id, s} = give(s, first, name)
    s |> cast(id) |> finish(may(answer))
  end

  describe "sacrificed unless its controller" do
    test "returns two Forests: only with two" do
      {s, first, _} = table()
      s = enters(rich(s, first), first, "Bull Elephant", :yes)
      assert [_] = mine(s, first, "Bull Elephant")
      assert length(mine(s, first, "Forest")) == 1

      {s, first, _} = table()
      s = s |> lands(first, "Forest", 1) |> lands(first, "Plains", 3)
      s = enters(s, first, "Bull Elephant", :yes)
      assert mine(s, first, "Bull Elephant") == []
      assert length(mine(s, first, "Forest")) == 1
    end

    test "sacrifices four creatures: three are too few" do
      for {n, stays} <- [{3, 0}, {4, 1}] do
        {s, first, _} = table()
        {_, s} = put_all(rich(s, first), first, List.duplicate("Grizzly Bears", n))
        s = enters(s, first, "Hecatomb", :yes)
        assert length(mine(s, first, "Hecatomb")) == stays
        assert length(mine(s, first, "Grizzly Bears")) == if(stays == 1, do: 0, else: 3)
      end
    end

    test "discards a noncreature card" do
      for {card, stays} <- [{"Grizzly Bears", 0}, {"Lightning Bolt", 1}] do
        {s, first, _} = table()
        s = State.update_player(rich(s, first), first, &%{&1 | hand: []})
        {_, s} = give(s, first, card)
        s = enters(s, first, "Drekavac", :yes)
        assert length(mine(s, first, "Drekavac")) == stays
      end
    end

    test "exiles the top creature card of their graveyard" do
      for {cards, stays} <- [{[], 0}, {["Grizzly Bears", "Lightning Bolt"], 1}] do
        {s, first, _} = table()
        {_, s} = put(s, first, "Barrow Ghoul")
        s = Enum.reduce(cards, s, fn name, s -> s |> in_graveyard(first, name) |> elem(1) end)
        s = pass_until(s, &(&1.turn == 3 and &1.step == :upkeep and &1.priority != nil))
        s = finish(s, may(:yes))
        assert length(mine(s, first, "Barrow Ghoul")) == stays
        refute "Grizzly Bears" in graveyard(s, first)
      end
    end

    test "pays its mana cost, which a token hasn't" do
      {s, first, _} = table()
      {bear, s} = put(lands(s, first, "Forest", 2), first, "Grizzly Bears")
      {_, s} = put(s, first, "Pendrell Flux", attached_to: bear)
      s = pass_until(s, &(&1.turn == 3 and &1.step == :upkeep and &1.priority != nil))
      paid = finish(s, may(:yes))
      assert on_battlefield?(paid, bear)
      assert Enum.count(paid.battlefield, &(&1.controller == first and &1.tapped)) == 2
      refute s |> finish(may(:no)) |> on_battlefield?(bear)

      free = State.update_permanent(s, bear, &%{&1 | card: %{&1.card | mana_cost: []}})
      refute free |> finish(may(:yes)) |> on_battlefield?(bear)
    end
  end

  describe "unless another player" do
    test "has it deal damage to them" do
      for {name, target, loss} <- [
            {"Lava Blister", "Wastes", 6},
            {"Blazing Salvo", "Hill Giant", 5}
          ],
          answer <- [:yes, :no] do
        {s, first, second} = table()
        target = if name == "Lava Blister", do: "Wind-Scarred Crag", else: target
        {it, s} = put(rich(s, first), second, target)
        {spell, s} = give(s, first, name)
        s = s |> cast(spell, [{:permanent, it}]) |> finish(may(answer))
        assert life(s, second) == if(answer == :yes, do: 20 - loss, else: 20)
        assert on_battlefield?(s, it) == (answer == :yes)
      end
    end

    test "pays one mana cost or another, or as much as is counted" do
      for {counter, blue} <- [{"Thrull Wizard", false}, {"Concerted Defense", true}],
          {n, resolves} <- [{2, false}, {3, true}] do
        {s, first, second} = table()
        s = s |> lands(first, "Swamp", 2) |> rich(second)
        {spell, s} = give(s, first, "Night's Whisper")
        # (A party of two: a Wizard and a Rogue.)
        {_, s} = put_all(s, second, ["Goblin Guide", "Faerie Impostor"])
        {wizard, s} = put(s, second, "Thrull Wizard")
        s = s |> cast(spell) |> act!(:pass)
        s = lands(s, first, "Forest", n)

        s =
          if blue do
            {defense, s} = give(s, second, counter)
            cast(s, defense, [{:spell, hd(s.stack).id}])
          else
            activate(s, wizard, 0, [{:target, {:spell, hd(s.stack).id}}])
          end

        s = finish(s, may(:yes))
        assert life(s, first) == if(resolves, do: 18, else: 20)
      end
    end

    test "who's the target pays first" do
      for {n, left} <- [{0, 15}, {3, 20}] do
        {s, first, second} = table()
        s = s |> rich(first) |> lands(second, "Plains", n)
        {spell, s} = give(s, first, "Rhystic Syphon")
        s = s |> cast(spell, [{:player, second}]) |> finish(may(:yes))
        assert life(s, second) == left
      end
    end

    test "each player for themselves" do
      {s, first, second} = table()
      {_, s} = put(s, first, "Bellowing Mauler")
      {bear, s} = put(s, second, "Grizzly Bears")
      s = pass_until(s, &(&1.step == :end and &1.stack != []))
      s = finish(s, fn d -> if(d.player == second, do: may(:yes), else: may(:no)).(d) end)
      assert {life(s, first), life(s, second)} == {16, 20}
      refute on_battlefield?(s, bear)
    end

    test "any player" do
      for {n, power} <- [{0, 2}, {2, 1}] do
        {s, first, second} = table()
        s = s |> lands(first, "Swamp", 1) |> lands(second, "Swamp", n)
        {shade, s} = put(s, first, "Nakaya Shade")
        s = s |> activate(shade, 0) |> finish(may(:yes))
        assert size(s, shade) == {power, power}
      end
    end

    test "the controller of what triggered it" do
      for answer <- [:yes, :no] do
        {s, first, second} = table()
        {fiend, s} = put(s, first, "Plague Fiend")
        {wall, s} = put(lands(s, second, "Plains", 2), second, "Hill Giant")
        s = s |> to_attacks() |> attack([fiend]) |> block([{wall, fiend}])
        s = pass_until(s, &(&1.stack != [])) |> finish(may(answer))
        tapped? = Enum.any?(s.battlefield, &(&1.card.name == "Plains" and &1.tapped))
        assert on_battlefield?(s, wall) == tapped?
      end
    end
  end

  describe "what becomes a target" do
    test "the spell that targets it is countered, once each turn" do
      {s, first, second} = table()
      {bird, s} = put(rich(s, first), second, "Shimmering Glasskite")
      {[a, b], s} = Enum.map_reduce([1, 2], s, fn _, s -> give(s, first, "Lightning Bolt") end)
      s = s |> cast(a, [{:permanent, bird}]) |> finish()
      assert on_battlefield?(s, bird)
      assert "Lightning Bolt" in graveyard(s, first)
      s = s |> cast(b, [{:permanent, bird}]) |> finish()
      refute on_battlefield?(s, bird)
    end

    test "unless its controller pays" do
      for {n, tapped} <- [{2, false}, {3, true}] do
        {s, first, second} = table()
        s = lands(s, first, "Plains", n)
        {titan, s} = put(s, second, "Frost Titan")
        {spell, s} = give(s, first, "Swords to Plowshares")
        s = s |> cast(spell, [{:permanent, titan}]) |> finish(may(:yes))
        assert on_battlefield?(s, titan) != tapped
      end
    end
  end

  describe "attacking and blocking for mana" do
    defp attacking(s, first, names) do
      {ids, s} = put_all(s, first, names)
      {ids, to_attacks(s)}
    end

    test "each creature that attacks the player or a planeswalker" do
      {s, first, second} = table()
      {_, s} = put(s, second, "Baird, Steward of Argive")
      {walker, s} = put(s, second, "Chandra, Torch of Defiance", counters: %{loyalty: 4})

      {[a, b], s} =
        attacking(lands(s, first, "Plains", 1), first, ["Grizzly Bears", "Hill Giant"])

      assert {:attack, a} in options(s) and {:attack, a, walker} in options(s)
      s = act!(s, {:attack, a, walker})
      refute {:attack, b} in options(s)
      s = s |> act!(:done) |> pay()
      assert s.attackers == [a]
      assert Enum.any?(s.battlefield, &(&1.card.name == "Plains" and &1.tapped))
    end

    test "only those that attack a planeswalker" do
      {s, first, second} = table()
      {_, s} = put(s, second, "Onakke Oathkeeper")
      {walker, s} = put(s, second, "Chandra, Torch of Defiance", counters: %{loyalty: 4})
      {[a], s} = attacking(s, first, ["Grizzly Bears"])
      assert {:attack, a} in options(s)
      refute {:attack, a, walker} in options(s)
    end

    test "as much as there are enchantments" do
      for {n, can} <- [{1, false}, {2, true}] do
        {s, first, second} = table()
        {_, s} = put_all(s, second, ["Sphere of Safety", "Glorious Anthem"])
        {[a], s} = attacking(lands(s, first, "Plains", n), first, ["Grizzly Bears"])
        assert {:attack, a} in options(s) == can
      end
    end

    test "the enchanted creature alone" do
      {s, first, _} = table()
      {[a, b], s} = put_all(s, first, ["Grizzly Bears", "Hill Giant"])
      {_, s} = put(s, first, "Brainwash", attached_to: a)
      s = to_attacks(s)
      refute {:attack, a} in options(s)
      assert {:attack, b} in options(s)
      s = lands(s, first, "Plains", 3)
      assert {:attack, a} in options(s)
      s = s |> act!({:attack, a}) |> act!({:attack, b}) |> act!(:done) |> pay()
      assert s.attackers == [a, b]
      assert Enum.count(s.battlefield, &(&1.card.name == "Plains" and &1.tapped)) == 3
    end
  end
end
