defmodule Doppelgang.OtherZonesTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Object, State}

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  # Puts a card into `p`'s graveyard. Returns `{id, state}`.
  defp bury(s, p, name) do
    object = %Object{id: s.next_id, card: Card.get(name), owner: p, controller: p}
    s = State.update_player(s, p, &%{&1 | graveyard: [object | &1.graveyard]})
    {object.id, %{s | next_id: s.next_id + 1}}
  end

  defp named(s, name), do: Enum.find(s.battlefield, &(&1.card.name == name))

  describe "escape (702.138)" do
    test "Underworld Charger escapes exiling three other cards, with two +1/+1 counters" do
      {s, first, _} = start()
      s = lands(s, first, "Swamp", 5)
      {charger, s} = bury(s, first, "Underworld Charger")
      {_, s} = bury(s, first, "Plains")
      {_, s} = bury(s, first, "Plains")
      s = main(s, first)
      refute {:cast_with, charger, :escape} in options(s)
      {_, s} = bury(s, first, "Plains")
      assert {:cast_with, charger, :escape} in options(s)
      s = act!(s, {:cast_with, charger, :escape})
      assert %{kind: :exile_cost, options: exiles} = decision(s)
      assert length(exiles) == 3
      s = Enum.reduce(1..3, s, fn _, s -> act!(s, hd(options(s))) end)
      s = s |> pay() |> resolve()
      assert named(s, "Underworld Charger").counters == %{p1p1: 2}
      assert length(State.player(s, first).exile) == 3
    end
  end

  describe "retrace (702.81)" do
    test "Raven's Crime from the graveyard by discarding a land card" do
      {s, first, second} = start()
      s = lands(s, first, "Swamp", 1)
      {crime, s} = bury(s, first, "Raven's Crime")
      s = main(s, first)
      s = State.update_player(s, first, &%{&1 | hand: []})
      refute {:cast_with, crime, :retrace} in options(s)
      {land, s} = give(s, first, "Plains")
      {_bears, s} = give(s, first, "Grizzly Bears")
      s = s |> act!({:cast_with, crime, :retrace}) |> act!({:target, {:player, second}})
      assert %{kind: :discard_cost, options: [{:discard, ^land}]} = decision(s)
      hand = length(State.hand(s, second))
      s = s |> act!({:discard, land}) |> pay() |> resolve()
      s = act!(s, hd(options(s)))
      assert length(State.hand(s, second)) == hand - 1
      assert "Raven's Crime" in graveyard(s, first)
    end
  end

  describe "rebound (702.88)" do
    test "Ephemerate is exiled and cast again at the next upkeep" do
      {s, first, _} = start()
      s = lands(s, first, "Plains", 1)
      {bears, s} = put(s, first, "Grizzly Bears")
      {ephemerate, s} = give(s, first, "Ephemerate")
      s = s |> main(first) |> act!({:cast, ephemerate}) |> act!({:target, {:permanent, bears}})
      s = s |> pay() |> resolve()
      refute on_battlefield?(s, bears)

      assert [%{card: %{name: "Ephemerate"}, may_cast: {:rebound, 1}}] =
               State.player(s, first).exile

      refute Enum.any?(options(s), &match?({:cast_with, _, _}, &1))
      s = pass_until(s, &(&1.turn == 3 and &1.step == :upkeep and &1.stack != []))
      s = s |> act!(:pass) |> act!(:pass)
      assert %{kind: :may} = decision(s)
      s = act!(s, :yes)
      bears = named(s, "Grizzly Bears").id
      s = s |> act!({:target, {:permanent, bears}}) |> resolve()
      assert graveyard(s, first) == ["Ephemerate"]
      refute on_battlefield?(s, bears)
      assert named(s, "Grizzly Bears")
    end
  end

  describe "foretell (702.143)" do
    test "foretold for {2} on one turn, cast for its foretell cost on a later one" do
      {s, first, _} = start()
      s = lands(s, first, "Island", 2)
      {behold, s} = give(s, first, "Behold the Multiverse")
      s = main(s, first)
      s = act!(s, {:foretell, behold})
      s = pay(s)
      assert [%{may_cast: {:foretold, 1}} = foretold] = State.player(s, first).exile
      refute Enum.any?(options(s), &match?({:cast_with, _, _}, &1))
      s = pass_until(s, &(&1.turn == 2 and &1.step == :upkeep and &1.priority == first))
      s = lands(s, first, "Island", 2)
      assert {:cast_with, foretold.id, :foretold} in options(s)
      hand = length(State.hand(s, first))
      s = s |> act!({:cast_with, foretold.id, :foretold}) |> pay() |> resolve()
      s = act!(s, hd(options(s)))
      assert length(State.hand(s, first)) == hand + 2
    end
  end

  describe "flashback with other costs" do
    test "Battle Screech taps three white creatures, even new Birds" do
      {s, first, _} = start()
      s = lands(s, first, "Plains", 4)
      {screech, s} = give(s, first, "Battle Screech")
      {_bears, s} = put(s, first, "Grizzly Bears")
      s = s |> main(first) |> act!({:cast, screech}) |> pay() |> resolve()
      birds = for o <- s.battlefield, o.card.name == "Bird", do: o.id
      assert length(birds) == 2
      [screech] = State.player(s, first).graveyard
      # Two white creatures (the Birds) aren't three.
      refute {:flashback, screech.id} in options(s)
      bird = %Object{id: s.next_id, card: Card.token("Bird"), owner: first, controller: first}

      s = %{
        Doppelgang.State.put_battlefield(s, s.battlefield ++ [%{bird | token: true}])
        | next_id: s.next_id + 1
      }

      assert {:flashback, screech.id} in options(s)
      s = act!(s, {:flashback, screech.id})
      assert %{kind: :tap_cost} = decision(s)
      s = Enum.reduce(1..3, s, fn _, s -> act!(s, hd(options(s))) end)
      s = resolve(s)
      assert Enum.count(s.battlefield, &(&1.card.name == "Bird")) == 5
      assert [%{card: %{name: "Battle Screech"}}] = State.player(s, first).exile
    end

    test "Dread Return sacrifices three creatures to return one from the graveyard" do
      {s, first, _} = start()
      {return, s} = bury(s, first, "Dread Return")
      {mulldrifter, s} = bury(s, first, "Mulldrifter")
      s = main(s, first)

      for _ <- 1..2, reduce: s do
        s -> s |> put(first, "Grizzly Bears") |> elem(1)
      end
      |> then(fn s -> refute {:flashback, return} in options(s) end)

      s = Enum.reduce(1..3, s, fn _, s -> s |> put(first, "Grizzly Bears") |> elem(1) end)
      s = act!(s, {:flashback, return}) |> act!({:target, {:card, mulldrifter}})
      s = Enum.reduce(1..3, s, fn _, s -> act!(s, hd(options(s))) end)
      s = resolve(s)
      assert named(s, "Mulldrifter")
      assert Enum.count(graveyard(s, first), &(&1 == "Grizzly Bears")) == 3
    end

    test "Dread Return on Nyxborn Hydra: X is 0 off the stack, so it enters with no counters" do
      {s, first, _} = start()
      {return, s} = bury(s, first, "Dread Return")
      {hydra, s} = bury(s, first, "Nyxborn Hydra")
      s = main(s, first)
      s = Enum.reduce(1..3, s, fn _, s -> s |> put(first, "Grizzly Bears") |> elem(1) end)
      s = act!(s, {:flashback, return}) |> act!({:target, {:card, hydra}})
      s = Enum.reduce(1..3, s, fn _, s -> act!(s, hd(options(s))) end)
      s = resolve(s)
      # A 0/1 with no counters.
      assert %{counters: counters} = named(s, "Nyxborn Hydra")
      assert counters == %{}
    end

    test "Twinned Vision draws two cast with flashback, discarding a card" do
      {s, first, _} = start()
      s = lands(s, first, "Island", 3)
      {vision, s} = bury(s, first, "Twinned Vision")
      s = main(s, first)
      hand = length(State.hand(s, first))
      s = act!(s, {:flashback, vision})
      s = s |> act!(hd(options(s))) |> pay() |> resolve()
      assert length(State.hand(s, first)) == hand - 1 + 2
    end

    test "Plunder the Trollshaws draws one from the hand, two from a graveyard" do
      {s, first, _} = start()
      s = lands(s, first, "Island", 6)
      {plunder, s} = give(s, first, "Plunder the Trollshaws")
      s = main(s, first)
      hand = length(State.hand(s, first))
      s = s |> act!({:cast, plunder}) |> pay() |> resolve()
      assert length(State.hand(s, first)) == hand
      [plunder] = State.player(s, first).graveyard
      s = s |> act!({:flashback, plunder.id}) |> pay() |> resolve()
      assert length(State.hand(s, first)) == hand + 2
    end
  end
end
