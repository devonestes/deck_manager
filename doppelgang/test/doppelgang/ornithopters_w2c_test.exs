defmodule Doppelgang.OrnithoptersW2cTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Object, State}

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  describe "cleave (702.148)" do
    test "cast for its mana cost it counts only creatures with flying" do
      {s, first, _} = start()
      {_, s} = put(s, first, "Grizzly Bears")
      {_, s} = put(s, first, "Grizzly Bears")
      {_, s} = put(s, first, "Faerie Seer")
      {card, s} = give(s, first, "Winged Portent")
      s = s |> lands(first, "Island", 3) |> main(first)
      hand = length(State.hand(s, first))
      s = s |> act!({:cast, card}) |> pay() |> resolve()
      assert length(State.hand(s, first)) == hand - 1 + 1
    end

    test "cast for its cleave cost it counts every creature" do
      {s, first, _} = start()
      {_, s} = put(s, first, "Grizzly Bears")
      {_, s} = put(s, first, "Grizzly Bears")
      {_, s} = put(s, first, "Faerie Seer")
      {card, s} = give(s, first, "Winged Portent")
      s = s |> lands(first, "Island", 2) |> lands(first, "Forest", 4) |> main(first)
      hand = length(State.hand(s, first))
      s = s |> act!({:cast_with, card, :cleave}) |> pay() |> resolve()
      assert length(State.hand(s, first)) == hand - 1 + 3
    end
  end

  describe "sacrificing any number of creatures for a copy each" do
    test "Plumb the Forbidden is copied for each creature sacrificed" do
      {s, first, _} = start()
      {a, s} = put(s, first, "Grizzly Bears")
      {b, s} = put(s, first, "Grizzly Bears")
      {card, s} = give(s, first, "Plumb the Forbidden")
      s = s |> lands(first, "Swamp", 2) |> main(first)
      hand = length(State.hand(s, first))
      life = State.player(s, first).life
      s = act!(s, {:cast, card})
      assert {:sacrifice_copies, 2} in options(s)
      assert {:sacrifice_copies, 0} in options(s)
      s = act!(s, {:sacrifice_copies, 2})
      s = s |> act!({:sacrifice, a}) |> act!({:sacrifice, b}) |> pay() |> resolve()
      s = resolve(s)
      s = resolve(s)
      assert length(State.hand(s, first)) == hand - 1 + 3
      assert State.player(s, first).life == life - 3
    end

    test "it can be cast without sacrificing" do
      {s, first, _} = start()
      {_, s} = put(s, first, "Grizzly Bears")
      {card, s} = give(s, first, "Plumb the Forbidden")
      s = s |> lands(first, "Swamp", 2) |> main(first)
      hand = length(State.hand(s, first))
      s = s |> act!({:cast, card}) |> act!({:sacrifice_copies, 0}) |> pay() |> resolve()
      assert length(State.hand(s, first)) == hand
    end
  end

  describe "sacrificing any number of creatures for mana" do
    test "Organ Harvest adds {B}{B} for each creature sacrificed" do
      {s, first, _} = start()
      {a, s} = put(s, first, "Grizzly Bears")
      {b, s} = put(s, first, "Grizzly Bears")
      {card, s} = give(s, first, "Organ Harvest")
      s = s |> lands(first, "Swamp", 1) |> main(first)
      s = s |> act!({:cast, card}) |> pay() |> resolve()
      s = act!(s, :yes)
      s = s |> act!({:choose, a}) |> act!({:choose, b})
      s = if s.pending, do: act!(s, :done), else: s
      refute on_battlefield?(s, a)
      refute on_battlefield?(s, b)
      assert State.player(s, first).mana |> Map.get(:B, 0) == 4
    end

    test "it adds nothing if none are sacrificed" do
      {s, first, _} = start()
      {a, s} = put(s, first, "Grizzly Bears")
      {card, s} = give(s, first, "Organ Harvest")
      s = s |> lands(first, "Swamp", 1) |> main(first)
      s = s |> act!({:cast, card}) |> pay() |> resolve()
      s = act!(s, :yes)
      s = act!(s, :done)
      assert on_battlefield?(s, a)
      assert State.player(s, first).mana |> Map.get(:B, 0) == 0
    end
  end

  describe "changing the target of a spell or ability with a single target" do
    test "Untimely Malfunction makes the bolt hit another creature" do
      {s, first, second} = start()
      {mine, s} = put(s, first, "Grizzly Bears")
      {other, s} = put(s, first, "Grizzly Bears")
      {bolt, s} = give(s, first, "Lightning Bolt")
      {card, s} = give(s, second, "Untimely Malfunction")
      s = s |> lands(first, "Mountain", 1) |> lands(second, "Mountain", 2) |> main(first)
      s = s |> act!({:cast, bolt}) |> act!({:target, {:permanent, mine}}) |> pay()
      s = act!(s, :pass)
      s = s |> act!({:cast, card}) |> act!({:modes, [1]})
      s = act!(s, {:target, {:spell, bolt_id(s)}}) |> pay()
      s = s |> act!(:pass) |> act!(:pass)
      refute {:target, {:permanent, mine}} in options(s)
      s = act!(s, {:target, {:permanent, other}})
      s = resolve(s)
      assert on_battlefield?(s, mine)
      refute on_battlefield?(s, other)
    end

    test "Untimely Malfunction can destroy an artifact" do
      {s, first, second} = start()
      {rock, s} = put(s, second, "Mind Stone")
      {card, s} = give(s, first, "Untimely Malfunction")
      s = s |> lands(first, "Mountain", 2) |> main(first)
      s = s |> act!({:cast, card}) |> act!({:modes, [0]}) |> act!({:target, {:permanent, rock}})
      s = s |> pay() |> resolve()
      refute on_battlefield?(s, rock)
    end
  end

  describe "split second and exchanging control of a spell and a creature" do
    test "Sudden Substitution gives the bolt to the other player, who may choose new targets" do
      {s, first, second} = start()
      {theirs, s} = put(s, second, "Grizzly Bears")
      {mine, s} = put(s, first, "Grizzly Bears")
      {bolt, s} = give(s, first, "Lightning Bolt")
      {card, s} = give(s, first, "Sudden Substitution")
      {_counter, s} = give(s, second, "Lightning Bolt")

      s =
        s
        |> lands(first, "Mountain", 1)
        |> lands(first, "Island", 4)
        |> lands(second, "Mountain", 1)
        |> main(first)

      s = s |> act!({:cast, bolt}) |> act!({:target, {:permanent, theirs}}) |> pay()
      s = s |> act!({:cast, card})
      s = act!(s, {:target, {:spell, bolt_id(s)}})
      s = act!(s, {:target, {:permanent, theirs}}) |> pay()
      assert %{kind: :priority} = decision(s)
      s = act!(s, :pass)
      assert decision(s).player == second

      refute Enum.any?(options(s), &match?({:cast, _}, &1))
      s = act!(s, :pass)
      assert Enum.find(s.stack, &(&1.card.name == "Lightning Bolt")).controller == second
      assert State.permanent(s, theirs).controller == first
      assert decision(s).kind == :target
      assert decision(s).player == second
      s = act!(s, {:target, {:permanent, mine}})
      s = resolve(s)
      refute on_battlefield?(s, mine)
      assert on_battlefield?(s, theirs)
    end

    test "nobody can cast a spell while a spell with split second is on the stack" do
      {s, first, second} = start()
      {bolt, s} = give(s, first, "Lightning Bolt")
      {card, s} = give(s, first, "Sudden Substitution")
      {_, s} = give(s, second, "Lightning Bolt")
      {theirs, s} = put(s, second, "Grizzly Bears")

      s =
        s
        |> lands(first, "Mountain", 1)
        |> lands(first, "Island", 4)
        |> lands(second, "Mountain", 1)
        |> main(first)

      s = s |> act!({:cast, bolt}) |> act!({:target, {:permanent, theirs}}) |> pay()
      s = s |> act!({:cast, card}) |> act!({:target, {:spell, bolt_id(s)}})
      s = act!(s, {:target, {:permanent, theirs}}) |> pay()
      refute Enum.any?(options(s), &match?({:cast, _}, &1))
      s = act!(s, :pass)
      refute Enum.any?(options(s), &match?({:cast, _}, &1))
    end
  end

  defp bolt_id(s), do: Enum.find(s.stack, &(&1.card.name == "Lightning Bolt")).id

  describe "repeating a reveal any number of times" do
    defp stack_library(s, p, names) do
      cards = for n <- names, do: %Object{id: 0, card: Card.get(n), owner: p, controller: p}

      {cards, s} =
        Enum.map_reduce(cards, s, fn o, s ->
          {%{o | id: s.next_id}, %{s | next_id: s.next_id + 1}}
        end)

      State.update_player(s, p, &%{&1 | library: cards ++ &1.library})
    end

    test "Ad Nauseam loses life equal to each card revealed, for as long as it's repeated" do
      {s, first, _} = start()
      s = stack_library(s, first, ["Lightning Bolt", "Grizzly Bears", "Plains"])
      {card, s} = give(s, first, "Ad Nauseam")
      s = s |> lands(first, "Swamp", 5) |> main(first)
      hand = length(State.hand(s, first))
      life = life(s, first)
      s = s |> act!({:cast, card}) |> pay() |> resolve()
      assert decision(s).kind == :may
      s = act!(s, :yes)
      assert decision(s).kind == :may
      s = act!(s, :yes)
      assert decision(s).kind == :may
      s = act!(s, :no)
      assert length(State.hand(s, first)) == hand - 1 + 3
      assert life(s, first) == life - 1 - 2 - 0
    end

    test "it can be stopped after the first card" do
      {s, first, _} = start()
      s = stack_library(s, first, ["Grizzly Bears", "Lightning Bolt"])
      {card, s} = give(s, first, "Ad Nauseam")
      s = s |> lands(first, "Swamp", 5) |> main(first)
      life = life(s, first)
      s = s |> act!({:cast, card}) |> pay() |> resolve() |> act!(:no)
      assert life(s, first) == life - 2
    end

    test "agreeing again and again ends with the bound or the library" do
      {s, first, _} = start()
      {card, s} = give(s, first, "Ad Nauseam")
      s = s |> lands(first, "Swamp", 5) |> main(first)
      s = s |> act!({:cast, card}) |> pay() |> resolve()

      s =
        Enum.reduce_while(1..200, s, fn _, s ->
          if s.pending != nil and decision(s).kind == :may,
            do: {:cont, act!(s, :yes)},
            else: {:halt, s}
        end)

      assert s.pending == nil or decision(s).kind != :may
    end
  end

  describe "Yawgmoth's Will" do
    test "lets spells and lands be played from the graveyard, exiling what would go there" do
      {s, first, _} = start()
      {will, s} = give(s, first, "Yawgmoth's Will")
      {bolt, s} = to_graveyard(s, first, "Lightning Bolt")
      {plains, s} = to_graveyard(s, first, "Plains")
      s = s |> lands(first, "Swamp", 2) |> lands(first, "Mountain", 2) |> main(first)
      s = s |> State.update_player(first, &%{&1 | lands_played: 0})
      refute {:cast_with, bolt, :permitted} in options(s)
      s = s |> act!({:cast, will}) |> pay() |> resolve()
      assert {:cast_with, bolt, :permitted} in options(s)
      assert {:play_graveyard_land, plains} in options(s)
      s = act!(s, {:play_graveyard_land, plains})

      s =
        s
        |> act!({:cast_with, bolt, :permitted})
        |> act!({:target, {:player, first}})
        |> pay()
        |> resolve()

      assert Enum.any?(State.player(s, first).exile, &(&1.card.name == "Lightning Bolt"))
      assert Enum.any?(State.player(s, first).exile, &(&1.card.name == "Yawgmoth's Will"))
      refute "Lightning Bolt" in graveyard(s, first)
    end

    test "a discarded card is exiled instead of going to the graveyard that turn" do
      {s, first, _} = start()
      {will, s} = give(s, first, "Yawgmoth's Will")
      s = s |> lands(first, "Swamp", 3) |> main(first)
      s = s |> act!({:cast, will}) |> pay() |> resolve()
      refute "Yawgmoth's Will" in graveyard(s, first)
    end
  end

  defp to_graveyard(s, p, name) do
    object = %Object{id: s.next_id, card: Card.get(name), owner: p, controller: p}
    s = State.update_player(s, p, &%{&1 | graveyard: [object | &1.graveyard]})
    {object.id, %{s | next_id: s.next_id + 1}}
  end

  describe "returning every card with the name of the spell cast" do
    test "Bloodbond March returns each player's copies of the creature spell cast" do
      {s, first, second} = start()
      {_march, s} = put(s, first, "Bloodbond March")
      {mine, s} = to_graveyard(s, first, "Grizzly Bears")
      {theirs, s} = to_graveyard(s, second, "Grizzly Bears")
      {other, s} = to_graveyard(s, second, "Faerie Seer")
      {bears, s} = give(s, first, "Grizzly Bears")
      s = s |> lands(first, "Forest", 2) |> main(first)
      s = s |> act!({:cast, bears}) |> pay() |> resolve()
      assert Enum.count(s.battlefield, &(&1.card.name == "Grizzly Bears")) == 3
      assert "Faerie Seer" in graveyard(s, second)
      refute "Grizzly Bears" in graveyard(s, first)
      refute "Grizzly Bears" in graveyard(s, second)

      assert Enum.all?(
               [mine, theirs],
               &(not Enum.any?(State.player(s, first).graveyard, fn o -> o.id == &1 end))
             )

      assert other > 0
    end
  end

  describe "searching for a card and exiling it, casting it if bargained" do
    defp beseech(bargain?, name) do
      {s, first, _} = start()
      {rock, s} = put(s, first, "Mind Stone")
      s = stack_library(s, first, [name])
      {card, s} = give(s, first, "Beseech the Mirror")
      s = s |> lands(first, "Swamp", 4) |> main(first)
      s = s |> act!({:cast, card})
      s = act!(s, if(bargain?, do: :bargain, else: :no_bargain))
      s = if bargain?, do: act!(s, {:sacrifice, rock}), else: s
      s = s |> pay() |> resolve()
      {s, first, State.player(s, first).library |> Enum.find(&(&1.card.name == name))}
    end

    test "bargained, a card with mana value 4 or less is cast for free" do
      {s, first, _} = beseech(true, "Grizzly Bears")

      {found, s} =
        {Enum.find(State.player(s, first).library, &(&1.card.name == "Grizzly Bears")), s}

      s = act!(s, {:search, found.id})
      assert decision(s).kind == :may
      s = s |> act!(:yes) |> resolve()
      assert Enum.any?(s.battlefield, &(&1.card.name == "Grizzly Bears"))
      refute Enum.any?(State.hand(s, first), &(&1.card.name == "Grizzly Bears"))
    end

    test "the spell that cast a card goes to its owner's graveyard, so no card is lost" do
      {s, first, _} = beseech(true, "Grizzly Bears")
      found = Enum.find(State.player(s, first).library, &(&1.card.name == "Grizzly Bears"))
      s = s |> act!({:search, found.id}) |> act!(:yes) |> resolve()
      assert Enum.any?(State.player(s, first).graveyard, &(&1.card.name == "Beseech the Mirror"))
      refute Enum.any?(s.stack, &(&1.card.name == "Beseech the Mirror"))
    end

    test "bargained, a card with a greater mana value goes to the hand" do
      {s, first, _} = beseech(true, "Colossal Dreadmaw")
      found = Enum.find(State.player(s, first).library, &(&1.card.name == "Colossal Dreadmaw"))
      s = act!(s, {:search, found.id})
      assert Enum.any?(State.hand(s, first), &(&1.card.name == "Colossal Dreadmaw"))
    end

    test "not bargained, the card goes to the hand" do
      {s, first, _} = beseech(false, "Grizzly Bears")
      found = Enum.find(State.player(s, first).library, &(&1.card.name == "Grizzly Bears"))
      s = act!(s, {:search, found.id})
      assert Enum.any?(State.hand(s, first), &(&1.card.name == "Grizzly Bears"))
    end

    test "bargained and declining to cast, the card goes to the hand" do
      {s, first, _} = beseech(true, "Grizzly Bears")
      found = Enum.find(State.player(s, first).library, &(&1.card.name == "Grizzly Bears"))
      s = s |> act!({:search, found.id}) |> act!(:no)
      assert Enum.any?(State.hand(s, first), &(&1.card.name == "Grizzly Bears"))
    end
  end
end
