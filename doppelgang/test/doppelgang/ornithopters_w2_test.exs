defmodule Doppelgang.OrnithoptersW2Test do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp cast_plain(s, id), do: s |> act!({:cast, id}) |> declare()

  defp declare(s) do
    case decision(s) do
      %{kind: :target, options: [first | _]} -> s |> act!(first) |> declare()
      %{kind: :buyback} -> s |> act!(:no_buyback) |> declare()
      %{kind: :pay} -> pay(s)
      _ -> s
    end
  end

  describe "improvise (702.126)" do
    test "tapping artifacts pays generic mana, never a coloured symbol" do
      {s, first, _} = start()
      s = lands(s, first, "Island", 2)
      {engineer, s} = give(s, first, "Reverse Engineer")
      {b1, s} = put(s, first, "Grim Bauble")
      {b2, s} = put(s, first, "Grim Bauble")
      {b3, s} = put(s, first, "Grim Bauble")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> main(first) |> act!({:cast, engineer})
      assert {:convoke, b1} in options(s)
      refute {:convoke, bears} in options(s)
      s = s |> act!({:convoke, b1}) |> act!({:convoke, b2}) |> act!({:convoke, b3})
      assert State.permanent(s, b1).tapped
      assert %{context: %{cost: [:U, :U]}} = decision(s)
    end
  end

  describe "storm (702.40)" do
    test "casting it copies it for each spell cast before it this turn" do
      {s, first, _} = start()
      s = lands(s, first, "Mountain", 6)
      {bears, s} = put(s, first, "Grizzly Bears")
      {haze1, s} = give(s, first, "Haze of Rage")
      {haze2, s} = give(s, first, "Haze of Rage")
      s = s |> main(first) |> cast_plain(haze1) |> resolve() |> cast_plain(haze2)
      assert [%{card: %{name: "Haze of Rage"}} | _] = s.stack
      s = resolve(s)
      assert s.stack == []
      assert Doppelgang.Characteristics.power(s, State.permanent(s, bears)) == 5
    end

    test "the first spell of the turn has nothing to copy" do
      {s, first, _} = start()
      s = lands(s, first, "Mountain", 2)
      {haze, s} = give(s, first, "Haze of Rage")
      s = s |> main(first) |> cast_plain(haze)
      assert length(s.stack) == 1
    end
  end

  describe "counter unless its controller pays (118.12)" do
    defp counter_own_bears(extra_lands, counter, setup, target \\ "Grizzly Bears") do
      {s, first, _} = start()

      s =
        s
        |> lands(first, "Forest", 2)
        |> lands(first, "Island", 3 + extra_lands)
        |> lands(first, "Mountain", 2)
        |> setup.(first)

      {bears, s} = give(s, first, target)
      {spell, s} = give(s, first, counter)
      s = s |> main(first) |> cast_plain(bears)
      {s, first, bears, spell}
    end

    test "for each artifact it controls" do
      setup = fn s, first ->
        {_, s} = put(s, first, "Grim Bauble")
        {_, s} = put(s, first, "Grim Bauble")
        s
      end

      {s, first, _, spell} = counter_own_bears(0, "Override", setup)
      s = s |> cast_plain(spell) |> resolve()
      assert %{kind: :pay_unless, context: %{cost: [2]}} = decision(s)
      s = s |> act!(:decline) |> resolve()
      assert "Grizzly Bears" in graveyard(s, first)
    end

    test "the greater cost if its controller has a creature with flying" do
      setup = fn s, first ->
        {_, s} = put(s, first, "Ornithopter of Paradise")
        s
      end

      {s, _, _, spell} = counter_own_bears(5, "Lofty Denial", setup)
      s = cast_plain(s, spell)
      s = resolve(s)
      assert %{kind: :pay_unless, context: %{cost: [4]}} = decision(s)
    end

    test "countered outright with a creature of power 4 or greater" do
      setup = fn s, first ->
        {_, s} = put(s, first, "Colossal Dreadmaw")
        s
      end

      {s, first, _, spell} = counter_own_bears(6, "Stubborn Denial", setup, "Haze of Rage")
      s = s |> cast_plain(spell) |> resolve()
      assert "Haze of Rage" in graveyard(s, first)
    end

    test "mana equal to the greatest power among creatures it controls" do
      assert %{spell: %{effects: effects}} = Doppelgang.Card.get("Repulsive Mutation")

      assert {:counter_unless_pays, {:amount, {:greatest_power, {:creature, _}}}, _} =
               List.last(effects)
    end
  end

  describe "a creature gaining an activated ability until end of turn" do
    test "it can use it, and the effect ends with the turn" do
      {s, first, second} = start()
      s = lands(s, first, "Island", 1)
      {bears, s} = put(s, first, "Grizzly Bears")
      {victim, s} = put(s, second, "Grizzly Bears")
      {knack, s} = give(s, first, "Banishing Knack")
      s = s |> main(first) |> cast_plain(knack) |> resolve()
      assert Enum.any?(options(s), &match?({:activate, ^bears, _}, &1))
      s = act!(s, hd(for {:activate, ^bears, _} = a <- options(s), do: a))
      s = s |> act!({:target, {:permanent, victim}}) |> resolve()
      refute on_battlefield?(s, victim)
      assert "Grizzly Bears" in for(o <- State.hand(s, second), do: o.card.name)
      s = pass_until(s, &(&1.turn == 3))
      refute Enum.any?(options(s), &match?({:activate, ^bears, _}, &1))
    end
  end

  describe "returning permanents by who owns them" do
    test "all artifacts target player owns, whoever controls them" do
      {s, first, second} = start()
      s = lands(s, first, "Island", 2)
      {mine, s} = put(s, first, "Grim Bauble")
      {theirs, s} = put(s, second, "Grim Bauble")
      {stolen, s} = put(s, first, "Grim Bauble", owner: second)
      {bears, s} = put(s, second, "Grizzly Bears")
      {recall, s} = give(s, first, "Hurkyl's Recall")
      s = s |> main(first) |> act!({:cast, recall}) |> act!({:target, {:player, second}}) |> pay()
      s = resolve(s)
      refute on_battlefield?(s, theirs)
      refute on_battlefield?(s, stolen)
      assert on_battlefield?(s, mine)
      assert on_battlefield?(s, bears)
      assert length(State.hand(s, second)) >= 2
    end
  end

  describe "an object and all others with its name" do
    test "Echoing Truth returns the target and its namesakes, nothing else" do
      {s, first, second} = start()
      s = lands(s, first, "Island", 2)
      {a, s} = put(s, second, "Grizzly Bears")
      {b, s} = put(s, second, "Grizzly Bears")
      {c, s} = put(s, first, "Grizzly Bears")
      {other, s} = put(s, second, "Grim Bauble")
      {truth, s} = give(s, first, "Echoing Truth")
      s = s |> main(first) |> act!({:cast, truth}) |> act!({:target, {:permanent, a}}) |> pay()
      s = resolve(s)
      for id <- [a, b, c], do: refute(on_battlefield?(s, id))
      assert on_battlefield?(s, other)
      assert length(State.hand(s, second)) >= 2
    end

    test "Echoing Ruin destroys the artifact and its namesakes" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 2)
      {a, s} = put(s, second, "Grim Bauble")
      {b, s} = put(s, first, "Grim Bauble")
      {other, s} = put(s, second, "Mind Stone")
      {ruin, s} = give(s, first, "Echoing Ruin")
      s = s |> main(first) |> act!({:cast, ruin}) |> act!({:target, {:permanent, a}}) |> pay()
      s = resolve(s)
      refute on_battlefield?(s, a)
      refute on_battlefield?(s, b)
      assert on_battlefield?(s, other)
    end

    test "Echoing Return takes the creature card and its namesakes from the graveyard" do
      {s, first, _} = start()
      s = lands(s, first, "Swamp", 1)
      {_, s} = bury(s, first, "Grizzly Bears")
      {_, s} = bury(s, first, "Grizzly Bears")
      {_, s} = bury(s, first, "Savannah Lions")
      {ret, s} = give(s, first, "Echoing Return")

      [bear | _] =
        for o <- State.player(s, first).graveyard, o.card.name == "Grizzly Bears", do: o

      s = s |> main(first) |> act!({:cast, ret}) |> act!({:target, {:card, bear.id}}) |> pay()
      s = resolve(s)
      hand = for o <- State.hand(s, first), do: o.card.name
      assert Enum.count(hand, &(&1 == "Grizzly Bears")) == 2
      assert Enum.sort(graveyard(s, first)) == ["Echoing Return", "Savannah Lions"]
    end
  end

  defp bury(s, p, name) do
    object = %Doppelgang.Object{
      id: s.next_id,
      card: Doppelgang.Card.get(name),
      owner: p,
      controller: p
    }

    s = State.update_player(s, p, &%{&1 | graveyard: [object | &1.graveyard]})
    {object.id, %{s | next_id: s.next_id + 1}}
  end

  describe "cards put into a graveyard from the battlefield this turn" do
    defp dies(s, id),
      do: elem(State.move(s, State.permanent(s, id).controller, :battlefield, id, :graveyard), 1)

    test "Faith's Reward returns only those, to the battlefield" do
      {s, first, _} = start()
      s = lands(s, first, "Plains", 4)
      {dead, s} = put(s, first, "Grizzly Bears")
      {_, s} = bury(s, first, "Savannah Lions")
      s = dies(s, dead)
      {reward, s} = give(s, first, "Faith's Reward")
      s = s |> main(first) |> cast_plain(reward) |> resolve()

      assert Enum.count(
               s.battlefield,
               &(&1.card.name == "Grizzly Bears" and &1.controller == first)
             ) == 1

      refute Enum.any?(s.battlefield, &(&1.card.name == "Savannah Lions"))
    end

    test "No Rest for the Wicked returns those creature cards to hand" do
      {s, first, _} = start()
      s = lands(s, first, "Swamp", 2)
      {dead, s} = put(s, first, "Grizzly Bears")
      s = dies(s, dead)
      {rest, s} = give(s, first, "No Rest for the Wicked")
      s = s |> main(first) |> cast_plain(rest) |> resolve()
      [ability] = for {:activate, id, _} = a <- options(s), id != nil, do: a
      s = s |> act!(ability) |> resolve()
      assert "Grizzly Bears" in for(o <- State.hand(s, first), do: o.card.name)
    end

    test "Second Sunrise returns each player's, under its owner's control" do
      {s, first, second} = start()
      s = lands(s, first, "Plains", 3)
      {mine, s} = put(s, first, "Grizzly Bears")
      {theirs, s} = put(s, second, "Grizzly Bears")
      s = s |> dies(mine) |> dies(theirs)
      {sunrise, s} = give(s, first, "Second Sunrise")
      s = s |> main(first) |> cast_plain(sunrise) |> resolve()

      assert Enum.count(
               s.battlefield,
               &(&1.card.name == "Grizzly Bears" and &1.controller == first)
             ) == 1

      assert Enum.count(
               s.battlefield,
               &(&1.card.name == "Grizzly Bears" and &1.controller == second)
             ) == 1
    end
  end

  describe "counting what a spell returned" do
    test "Paradoxical Outcome draws a card for each permanent returned" do
      {s, first, _} = start()
      s = lands(s, first, "Island", 4)
      {a, s} = put(s, first, "Grim Bauble")
      {b, s} = put(s, first, "Grim Bauble")
      {_, s} = put(s, first, "Grim Bauble")
      {outcome, s} = give(s, first, "Paradoxical Outcome")
      hand = length(State.hand(s, first))
      s = s |> main(first) |> act!({:cast, outcome})

      s =
        s
        |> act!({:target, {:permanent, a}})
        |> act!({:target, {:permanent, b}})
        |> act!(:done)
        |> pay()

      s = resolve(s)
      refute on_battlefield?(s, a)
      assert length(State.hand(s, first)) == hand - 1 + 2 + 2
    end
  end

  describe "choosing a card with a mana value limit" do
    test "Inquisition of Kozilek offers only nonland cards of mana value 3 or less" do
      {s, first, second} = start()
      s = lands(s, first, "Swamp", 1)
      {cheap, s} = give(s, second, "Grizzly Bears")
      {dear, s} = give(s, second, "Colossal Dreadmaw")
      {land, s} = give(s, second, "Forest")
      {inquisition, s} = give(s, first, "Inquisition of Kozilek")
      s = s |> main(first) |> act!({:cast, inquisition})
      s = if decision(s).kind == :target, do: act!(s, {:target, {:player, second}}), else: s
      s = s |> pay() |> resolve()
      assert %{kind: :choose_from_hand, options: options} = decision(s)
      assert options == [{:choose, cheap}]
      refute {:choose, dear} in options or {:choose, land} in options
      s = act!(s, {:choose, cheap})
      assert "Grizzly Bears" in graveyard(s, second)
    end
  end

  describe "games with these cards" do
    @tag :slow
    test "the rules agents play decks of them without crashing" do
      names = ["Override", "Repulsive Mutation", "Lofty Denial", "Echoing Truth", "Grim Bauble"]
      lands = List.duplicate("Island", 10) ++ List.duplicate("Forest", 4)
      deck = Enum.flat_map(names, &List.duplicate(&1, 4)) ++ lands

      for seed <- 1..4 do
        result =
          Doppelgang.Game.play(
            [deck, deck],
            [{Doppelgang.Agents.Rules, []}, {Doppelgang.Agents.Rules, []}],
            seed: seed,
            max_decisions: 4000
          ).result

        assert is_map(result)
      end
    end
  end

  describe "shuffle your library" do
    test "Mind's Desire shuffles, then exiles the top card" do
      {s, first, _} = start()
      s = lands(s, first, "Island", 6)
      {desire, s} = give(s, first, "Mind's Desire")
      library = length(State.player(s, first).library)
      s = s |> main(first) |> cast_plain(desire) |> resolve()
      assert {:shuffle, first} in s.events
      assert length(State.player(s, first).library) == library - 1
      assert length(State.player(s, first).exile) == 1
    end

    test "with storm it copies for each spell cast before it" do
      {s, first, _} = start()
      s = lands(s, first, "Island", 6) |> lands(first, "Mountain", 2)
      {haze, s} = give(s, first, "Haze of Rage")
      {desire, s} = give(s, first, "Mind's Desire")
      library = length(State.player(s, first).library)
      s = s |> main(first) |> cast_plain(haze) |> resolve() |> cast_plain(desire) |> resolve()
      assert length(State.player(s, first).library) == library - 2
    end
  end
end
