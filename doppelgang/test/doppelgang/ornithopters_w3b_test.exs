defmodule Doppelgang.OrnithoptersW3bTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  describe "each other player sacrifices" do
    test "Grave Pact makes the opponent sacrifice a creature when one of yours dies" do
      {s, first, second} = start()
      s = lands(s, first, "Swamp", 3)
      {_, s} = put(s, first, "Grave Pact")
      {bears, s} = put(s, first, "Grizzly Bears")
      {theirs, s} = put(s, second, "Grizzly Bears")
      {murder, s} = give(s, first, "Murder")
      s = s |> main(first) |> cast(murder, [{:permanent, bears}]) |> resolve()
      refute on_battlefield?(s, bears)
      s = act!(s, hd(options(s)))
      refute on_battlefield?(s, theirs)
    end
  end

  describe "gains your choice of a keyword" do
    test "Practiced Offense counters your creatures and gives the chosen keyword" do
      {s, first, _} = start()
      s = lands(s, first, "Plains", 3)
      {bears, s} = put(s, first, "Grizzly Bears")
      {offense, s} = give(s, first, "Practiced Offense")
      s = s |> main(first) |> cast(offense, [{:player, first}, {:permanent, bears}])
      s = resolve(s)
      s = act!(s, {:choose, :lifelink})
      bears = State.permanent(s, bears)
      assert Doppelgang.Characteristics.power_toughness(s, bears) == {3, 3}
      assert :lifelink in Doppelgang.Characteristics.keywords(s, bears)
      refute :double_strike in Doppelgang.Characteristics.keywords(s, bears)
    end
  end

  describe "gift" do
    defp truce(promise?) do
      {s, first, second} = start()
      s = lands(s, first, "Plains", 2)
      {bears, s} = put(s, first, "Grizzly Bears")
      {truce, s} = give(s, first, "Dawn's Truce")
      s = s |> main(first) |> act!({:cast, truce}) |> act!(if promise?, do: :gift, else: :no_gift)
      s = s |> pay() |> resolve()
      {s, first, second, bears}
    end

    test "promised, the opponent draws a card and your permanents gain hexproof and indestructible" do
      {s, first, second, bears} = truce(true)
      assert length(State.player(s, second).hand) == 8
      keywords = Doppelgang.Characteristics.keywords(s, State.permanent(s, bears))
      assert :hexproof in keywords and :indestructible in keywords
      refute Doppelgang.Target.player_targetable?(s, first, second)
    end

    test "not promised, no card is drawn and nothing is indestructible" do
      {s, first, second, bears} = truce(false)
      assert length(State.player(s, second).hand) == 7
      keywords = Doppelgang.Characteristics.keywords(s, State.permanent(s, bears))
      assert :hexproof in keywords
      refute :indestructible in keywords
      refute Doppelgang.Target.player_targetable?(s, first, second)
    end
  end

  defp in_graveyard(s, p, name) do
    object = %Doppelgang.Object{
      id: s.next_id,
      card: Doppelgang.Card.get(name),
      owner: p,
      controller: p
    }

    s = State.update_player(s, p, &%{&1 | graveyard: [object | &1.graveyard]})
    {object.id, %{s | next_id: s.next_id + 1}}
  end

  describe "copying this spell" do
    test "Sevinne's Reclamation cast from the graveyard may be copied with a new target" do
      {s, first, _} = start()
      s = lands(s, first, "Plains", 5)
      {bears, s} = in_graveyard(s, first, "Grizzly Bears")
      {stone, s} = in_graveyard(s, first, "Mind Stone")
      {spell, s} = in_graveyard(s, first, "Sevinne's Reclamation")

      s =
        s |> main(first) |> act!({:flashback, spell}) |> act!({:target, {:card, bears}}) |> pay()

      s = resolve(s)
      s = act!(s, :yes)
      s = act!(s, {:target, {:card, stone}})
      s = resolve(s)
      assert Enum.any?(s.battlefield, &(&1.card.name == "Grizzly Bears"))
      assert Enum.any?(s.battlefield, &(&1.card.name == "Mind Stone"))
    end
  end

  describe "counters for each creature" do
    test "Dawn of a New Age draws for each counter at your end step, then is sacrificed with a gain of 4" do
      {s, first, _} = start()
      s = lands(s, first, "Plains", 2)
      {_, s} = put(s, first, "Grizzly Bears")
      {_, s} = put(s, first, "Grizzly Bears")
      {dawn, s} = give(s, first, "Dawn of a New Age")
      s = s |> main(first) |> cast(dawn) |> resolve()
      id = Enum.find(s.battlefield, &(&1.card.name == "Dawn of a New Age")).id
      assert State.permanent(s, id).counters == %{hope: 2}
      hand = length(State.player(s, first).hand)
      s = pass_until(s, &(&1.step == :end and &1.turn == 1 and &1.stack != []))
      s = resolve(s)
      assert State.permanent(s, id).counters == %{hope: 1}
      assert length(State.player(s, first).hand) == hand + 1
      assert on_battlefield?(s, id)
      s = pass_until(s, &(&1.step == :end and &1.turn == 3 and &1.stack != []))
      s = resolve(s)
      refute on_battlefield?(s, id)
      assert life(s, first) == 24
    end
  end

  describe "creatures don't untap" do
    test "Intruder Alarm keeps tapped creatures tapped through untap steps, and a creature entering untaps all" do
      {s, first, _} = start()
      s = lands(s, first, "Forest", 2)
      {_, s} = put(s, first, "Intruder Alarm")
      {bears, s} = put(s, first, "Grizzly Bears", tapped: true)
      s = pass_until(s, at(3, :main1))
      assert State.permanent(s, bears).tapped
      {more, s} = give(s, first, "Grizzly Bears")
      s = s |> cast(more) |> resolve()
      refute State.permanent(s, bears).tapped
    end
  end

  describe "counters for the cards drawn this turn" do
    defp proft_turn(draws?) do
      {s, first, _} = start()
      s = lands(s, first, "Island", 3)
      {_, s} = put(s, first, "Proft's Eidetic Memory")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = pass_until(s, at(3, :main1))
      {divination, s} = give(s, first, "Divination")
      s = if draws?, do: s |> cast(divination) |> resolve(), else: s

      s =
        pass_until(
          s,
          &(&1.turn == 3 and
              (&1.step == :main2 or (&1.step == :beginning_of_combat and &1.stack != [])))
        )

      s = if decision(s).kind == :target, do: act!(s, {:target, {:permanent, bears}}), else: s
      {resolve(s), bears}
    end

    test "Proft's Eidetic Memory puts a counter for each card drawn beyond the first" do
      {s, bears} = proft_turn(true)
      assert State.permanent(s, bears).counters == %{p1p1: 2}
    end

    test "Proft's Eidetic Memory does nothing after a single draw" do
      {s, bears} = proft_turn(false)
      assert State.permanent(s, bears).counters == %{}
    end
  end

  describe "choose two" do
    defp gix do
      {s, first, second} = start()
      s = lands(s, first, "Swamp", 5)
      {mine, s} = put(s, first, "Grizzly Bears")
      {small, s} = put(s, second, "Grizzly Bears")
      {big, s} = put(s, second, "Serra Angel")
      {gix, s} = give(s, first, "Gix's Command")
      s = s |> main(first) |> act!({:cast, gix})
      {s, first, mine, small, big}
    end

    test "Gix's Command offers each pair of its four modes" do
      {s, _, _, _, _} = gix()

      assert for({:modes, m} <- options(s), do: m) ==
               [[0, 1], [0, 2], [0, 3], [1, 2], [1, 3], [2, 3]]
    end

    test "counters with lifelink on a chosen creature, and the opponent sacrifices their greatest" do
      {s, first, mine, small, big} = gix()
      s = s |> act!({:modes, [0, 3]}) |> pay()
      s = resolve(s)
      s = act!(s, {:choose, mine})
      s = resolve(s)
      s = if decision(s).kind == :sacrifice, do: act!(s, hd(options(s))), else: s
      assert State.permanent(s, mine).counters == %{p1p1: 2}
      assert :lifelink in Doppelgang.Characteristics.keywords(s, State.permanent(s, mine))
      assert on_battlefield?(s, small)
      refute on_battlefield?(s, big)
      assert State.player(s, first).life == 20
    end

    test "destroying each creature with power 2 or less leaves the bigger ones" do
      {s, _, mine, small, big} = gix()
      s = s |> act!({:modes, [1, 2]}) |> pay() |> resolve()
      refute on_battlefield?(s, mine)
      refute on_battlefield?(s, small)
      assert on_battlefield?(s, big)
    end
  end

  describe "Decaying Soil" do
    test "exiles a card from your graveyard at your upkeep" do
      {s, first, _} = start()
      {_, s} = put(s, first, "Decaying Soil")
      {card, s} = in_graveyard(s, first, "Grizzly Bears")
      s = pass_until(s, &(&1.turn == 3 and &1.step == :upkeep and &1.stack != []))
      s = resolve(s)
      s = if decision(s).kind == :graveyard_take, do: act!(s, {:take, [card]}), else: s
      graveyard_ids = for o <- State.player(s, first).graveyard, do: o.id
      refute card in graveyard_ids
      assert Enum.any?(State.player(s, first).exile, &(&1.card.name == "Grizzly Bears"))
    end

    test "with threshold, a creature of yours that dies comes back to hand for {1}" do
      {s, first, _} = start()
      s = lands(s, first, "Swamp", 4)
      {_, s} = put(s, first, "Decaying Soil")
      s = Enum.reduce(1..6, s, fn _, s -> elem(in_graveyard(s, first, "Plains"), 1) end)
      {bears, s} = put(s, first, "Grizzly Bears")
      {murder, s} = give(s, first, "Murder")
      s = s |> main(first) |> cast(murder, [{:permanent, bears}]) |> resolve()
      s = act!(s, :yes)
      s = pay(s) |> resolve()
      assert Enum.any?(State.player(s, first).hand, &(&1.card.name == "Grizzly Bears"))
    end
  end

  describe "an Aura that gives a land an ability" do
    test "Footfall Crater's land taps to give a creature trample and haste" do
      {s, first, _} = start()
      s = lands(s, first, "Mountain", 1)
      {land, s} = put(s, first, "Forest")
      {bears, s} = put(s, first, "Grizzly Bears")
      {crater, s} = give(s, first, "Footfall Crater")
      s = s |> main(first) |> cast(crater, [{:permanent, land}]) |> resolve()
      assert State.permanent(s, land).tapped == false
      ability = Enum.find(options(s), &match?({:activate, ^land, i} when i > 0, &1))
      s = s |> act!(ability) |> act!({:target, {:permanent, bears}}) |> resolve()
      keywords = Doppelgang.Characteristics.keywords(s, State.permanent(s, bears))
      assert :trample in keywords and :haste in keywords
    end
  end

  describe "cards exiled with a permanent" do
    test "Connecting the Dots exiles a card per attacker, then gives them all back for a hand and itself" do
      {s, first, _} = start()
      s = lands(s, first, "Mountain", 2)
      {dots, s} = put(s, first, "Connecting the Dots")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = to_attacks(s)
      library = length(State.player(s, first).library)
      s = s |> act!({:attack, bears}) |> act!(:done)
      s = pass_until(s, &(&1.step == :declare_blockers or &1.stack != []))
      s = resolve(s)
      assert length(State.player(s, first).library) == library - 1
      assert length(State.player(s, first).exile) == 1
      s = pass_until(s, &(&1.step == :main2 and &1.priority != nil))
      hand = length(State.player(s, first).hand)
      assert hand > 0
      s = s |> act!({:activate, dots, 0}) |> pay() |> resolve()
      refute on_battlefield?(s, dots)
      assert State.player(s, first).exile == []
      assert length(State.player(s, first).hand) == 1
    end
  end

  describe "a planeswalker that sacrifices to return" do
    test "Daretti's minus two sacrifices an artifact to return one from the graveyard" do
      {s, first, _} = start()
      {daretti, s} = put(s, first, "Daretti, Scrap Savant", counters: %{loyalty: 3})
      {stone, s} = put(s, first, "Mind Stone")
      {_, s} = in_graveyard(s, first, "Darksteel Myr")
      s = main(s, first)
      s = act!(s, {:activate, daretti, 1})
      s = if decision(s).kind == :target, do: act!(s, hd(options(s))), else: s
      s = resolve(s)
      s = if decision(s).kind == :sacrifice, do: act!(s, {:sacrifice, stone}), else: s
      refute on_battlefield?(s, stone)
      assert Enum.any?(s.battlefield, &(&1.card.name == "Darksteel Myr"))
      assert State.permanent(s, daretti).counters.loyalty == 1
    end

    test "Daretti's emblem returns an artifact that is put into your graveyard at the next end step" do
      {s, first, _} = start()
      {daretti, s} = put(s, first, "Daretti, Scrap Savant", counters: %{loyalty: 10})
      {stone, s} = put(s, first, "Mind Stone")
      s = lands(s, first, "Plains", 1)
      s = main(s, first)
      s = s |> act!({:activate, daretti, 2}) |> resolve()
      s = s |> act!({:activate, stone, 1}) |> pay() |> resolve()
      refute on_battlefield?(s, stone)
      s = pass_until(s, &(&1.step == :end and &1.stack != []))
      s = resolve(s)
      assert Enum.any?(s.battlefield, &(&1.card.name == "Mind Stone"))
    end
  end

  describe "counting as it enters from a graveyard" do
    test "Dawn of a New Age returned from the graveyard enters with a counter for each creature" do
      {s, first, _} = start()
      s = lands(s, first, "Plains", 3)
      {_, s} = put(s, first, "Grizzly Bears")
      {_, s} = put(s, first, "Grizzly Bears")
      {dawn, s} = in_graveyard(s, first, "Dawn of a New Age")
      {sevinne, s} = give(s, first, "Sevinne's Reclamation")
      s = s |> main(first) |> cast(sevinne, [{:card, dawn}]) |> resolve()
      returned = Enum.find(s.battlefield, &(&1.card.name == "Dawn of a New Age"))
      assert returned.counters == %{hope: 2}
    end
  end
end
