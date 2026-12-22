defmodule Doppelgang.CardAuditS3ArtifactsTest do
  # On a Stick's artifacts and lands, against their official rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}

  alias Doppelgang.{Characteristics, State}

  defp permanent(id), do: {:target, {:permanent, id}}
  defp both_pass(s), do: s |> act!(:pass) |> act!(:pass)
  defp types(s, id), do: Characteristics.types(s, State.permanent(s, id))

  defp bury(s, id),
    do: s |> State.leave_battlefield(State.permanent(s, id), :graveyard) |> elem(1)

  describe "Chrome Dome" do
    test "other artifact creatures get +1/+0; {5} copies another artifact, with haste, until the next end step" do
      {s, first, second} = table()

      {[dome, golem, bears, ring], s} =
        put_all(s, first, ["Chrome Dome", "Meteor Golem", "Grizzly Bears", "Sol Ring"])

      {theirs, s} = put(s, second, "Meteor Golem")
      assert size(s, dome) == {1, 3} and size(s, golem) == {4, 3}
      assert size(s, bears) == {2, 2} and size(s, theirs) == {3, 3}
      s = rich(s, first)
      s = act!(s, {:activate, dome, 0})
      assert permanent(golem) in options(s) and permanent(ring) in options(s)
      refute permanent(dome) in options(s)
      refute permanent(bears) in options(s)
      refute permanent(theirs) in options(s)
      s = s |> act!(permanent(golem)) |> pay() |> both_pass()
      # The copy's own ability triggers as it enters.
      s = act!(s, permanent(theirs)) |> resolve()
      refute on_battlefield?(s, theirs)
      [_, copy] = mine(s, first, "Meteor Golem")
      assert copy.token and has?(s, copy.id, :haste) and size(s, copy.id) == {4, 3}
      s = pass_until(s, at(1, :end)) |> finish()
      refute on_battlefield?(s, copy.id)
      assert on_battlefield?(s, golem) and on_battlefield?(s, dome)
    end

    test "nothing if the artifact is gone; a noncreature artifact can be copied; not with nothing else" do
      {s, first, _} = table()
      {[dome, ring], s} = put_all(s, first, ["Chrome Dome", "Sol Ring"])
      s = lands(s, first, "Plains", 10)
      s = activate(s, dome, 0, [permanent(ring)])
      gone = s |> bury(ring) |> resolve()
      assert mine(gone, first, "Sol Ring") == []
      refute {:activate, dome, 0} in options(gone)
      s = resolve(s)
      assert [_, %{token: true} = copy] = mine(s, first, "Sol Ring")
      # Copied before the end step, so the token copy can be copied; both go.
      s = activate(s, dome, 0, [permanent(copy.id)]) |> resolve()
      assert length(mine(s, first, "Sol Ring")) == 3
      s = pass_until(s, at(1, :end)) |> finish()
      assert [%{id: ^ring}] = mine(s, first, "Sol Ring")
    end
  end

  describe "Crystalline Entity" do
    test "cast, it destroys all nonartifact creatures at once; put onto the battlefield it doesn't" do
      {s, first, second} = table()

      {[bears, golem, elenda], s} =
        put_all(s, first, ["Grizzly Bears", "Meteor Golem", "Elenda, the Dusk Rose"])

      {theirs, s} = put(s, second, "Serra Angel")
      s = rich(s, first)
      {entity, s} = give(s, first, "Crystalline Entity")
      s = s |> cast(entity) |> finish()
      for id <- [bears, elenda, theirs], do: refute(on_battlefield?(s, id))
      assert on_battlefield?(s, golem)
      assert [%{id: id}] = mine(s, first, "Crystalline Entity")
      assert has?(s, id, :flying)
      # She died with the others, so her counters came too late: power 1.
      assert length(mine(s, first, "Vampire")) == 1
    end

    test "not if it wasn't cast" do
      {s, first, second} = table()
      {theirs, s} = put(s, second, "Serra Angel")
      {entity, s} = in_graveyard(s, first, "Crystalline Entity")
      {animate, s} = give(s, first, "Reanimate")
      s = s |> rich(first) |> cast(animate, [{:card, entity}])
      s = finish(s)
      assert mine(s, first, "Crystalline Entity") != []
      assert on_battlefield?(s, theirs)
    end
  end

  describe "the lands" do
    test "the slow lands count other lands you control: two make it untapped" do
      for {name, colours} <- [
            {"Dreamroot Cascade", [:G, :U]},
            {"Overgrown Farmland", [:G, :W]},
            {"Shattered Sanctum", [:W, :B]},
            {"Stormcarved Coast", [:U, :R]}
          ],
          n <- 0..2 do
        {s, first, second} = table()
        s = s |> lands(first, "Plains", n) |> lands(second, "Plains", 5)
        {land, s} = give(s, first, name)
        s = act!(s, {:play_land, land})
        assert [o] = mine(s, first, name)
        assert o.tapped == n < 2, "#{name} with #{n}"

        if n == 2 do
          assert length(for {:activate, id, _} <- options(s), id == o.id, do: id) in [0, 2]
          assert for(a <- o.card.abilities, {c, 1} <- a.add, do: c) == colours
        end
      end
    end

    test "the cycling duals enter tapped, have both land types, cycle for {2} and count as basic types" do
      for {name, types} <- [
            {"Fetid Pools", [:island, :swamp]},
            {"Scattered Groves", [:forest, :plains]}
          ] do
        {s, first, _} = table()
        s = lands(s, first, "Mountain", 2)
        {land, s} = give(s, first, name)
        n = length(hand(s, first))
        assert Doppelgang.Card.get(name).subtypes == types
        played = act!(s, {:play_land, land})
        assert [%{tapped: true}] = mine(played, first, name)
        cycled = s |> act!({:activate_in_hand, land, 0}) |> pay()
        assert name in graveyard(cycled, first) and length(hand(cycled, first)) == n - 1
        assert length(hand(resolve(cycled), first)) == n
      end
    end
  end

  describe "Iron Spider, Stark Upgrade" do
    test "a counter on each artifact creature and Vehicle you control, one each, and on herself" do
      {s, first, second} = table()

      {[spider, golem, ring, bears, vehicle], s} =
        put_all(s, first, [
          "Iron Spider, Stark Upgrade",
          "Meteor Golem",
          "Sol Ring",
          "Grizzly Bears",
          "Smuggler's Copter"
        ])

      {theirs, s} = put(s, second, "Meteor Golem")
      s = s |> act!({:activate, spider, 0}) |> resolve()
      for id <- [spider, golem, vehicle], do: assert(counters(s, id, :p1p1) == 1)
      for id <- [ring, bears, theirs], do: assert(counters(s, id, :p1p1) == 0)

      # {2} and two counters, from one or two artifacts; not from the Bears.
      s = lands(s, first, "Plains", 2)
      s = State.update_permanent(s, bears, &%{&1 | counters: %{p1p1: 5}})
      n = length(hand(s, first))
      s = act!(s, {:activate, spider, 1})
      s = choose_counters(s, [golem, vehicle])
      assert counters(s, golem, :p1p1) == 0 and counters(s, vehicle, :p1p1) == 0
      s = resolve(s)
      assert length(hand(s, first)) == n + 1
      assert counters(s, bears, :p1p1) == 5
    end

    test "one counter isn't enough; two on one permanent are" do
      {s, first, _} = table()
      {[spider, ring], s} = put_all(s, first, ["Iron Spider, Stark Upgrade", "Sol Ring"])
      s = lands(s, first, "Plains", 2)
      s = State.update_permanent(s, ring, &%{&1 | counters: %{p1p1: 1}})
      refute {:activate, spider, 1} in options(s)
      s = State.update_permanent(s, ring, &%{&1 | counters: %{p1p1: 2}})
      s = s |> act!({:activate, spider, 1}) |> choose_counters([ring, ring])
      assert counters(s, ring, :p1p1) == 0
    end

    defp choose_counters(s, ids) do
      Enum.reduce(ids, pay(s), fn id, s ->
        case s.pending && decision(s) do
          %{options: options} = d ->
            case Enum.find(options, &(is_tuple(&1) and id in Tuple.to_list(&1))) do
              nil -> if d.kind == :pay, do: pay(s), else: flunk(inspect(d))
              option -> act!(s, option)
            end

          nil ->
            s
        end
      end)
      |> pay()
    end
  end

  describe "Meteor Golem" do
    test "must target a nonland permanent an opponent controls, if there is one" do
      {s, first, second} = table()
      {[ring, forest], s} = put_all(s, second, ["Sol Ring", "Forest"])
      {own, s} = put(s, first, "Sol Ring")
      {golem, s} = give(s, first, "Meteor Golem")
      s = s |> rich(first) |> cast(golem) |> both_pass()
      assert options(s) == [permanent(ring)]
      refute permanent(forest) in options(s) or permanent(own) in options(s)
      s = s |> act!(permanent(ring)) |> resolve()
      assert graveyard(s, second) == ["Sol Ring"]
    end
  end

  describe "Skitterbeam Battalion" do
    test "cast for {9}: three 4/4s; prototype: three red 2/2s with mana value 5" do
      for {how, size, mv, colours} <- [{:cast, {4, 4}, 9, []}, {:prototype, {2, 2}, 5, [:R]}] do
        {s, first, _} = table()
        s = rich(s, first)
        {id, s} = give(s, first, "Skitterbeam Battalion")
        s = if how == :cast, do: cast(s, id), else: cast_with(s, id, :prototype)
        [spell] = s.stack
        assert Doppelgang.Card.mana_value(spell.card) == mv
        s = resolve(s)
        all = mine(s, first, "Skitterbeam Battalion")
        assert length(all) == 3 and Enum.count(all, & &1.token) == 2

        for o <- all do
          assert size(s, o.id) == size
          assert Characteristics.colours(s, o) == colours
          assert Doppelgang.Card.mana_value(o.card) == mv
          assert has?(s, o.id, :haste) and has?(s, o.id, :trample)
          assert :artifact in types(s, o.id)
        end
      end
    end

    test "gone when the trigger resolves, it's still copied as it was; in the graveyard it's colourless again" do
      {s, first, _} = table()
      s = rich(s, first)
      {id, s} = give(s, first, "Skitterbeam Battalion")
      s = s |> cast_with(id, :prototype) |> both_pass()
      [%{id: id}] = mine(s, first, "Skitterbeam Battalion")
      s = bury(s, id)
      [card] = State.player(s, first).graveyard
      assert Doppelgang.Card.mana_value(card.card) == 9
      s = resolve(s)
      assert [a, b] = mine(s, first, "Skitterbeam Battalion")
      assert size(s, a.id) == {2, 2} and size(s, b.id) == {2, 2}
    end
  end

  describe "Surge Engine" do
    test "the three abilities, each once its condition is met; the last once only" do
      {s, first, _} = table()
      {engine, s} = put(s, first, "Surge Engine")
      s = lands(s, first, "Island", 16)
      assert has?(s, engine, :defender)
      refute {:activate, engine, 1} in options(s)
      refute {:activate, engine, 2} in options(s)
      s = s |> activate(engine, 0) |> resolve()
      refute has?(s, engine, :defender)
      assert has?(s, engine, :unblockable)
      s = State.update_permanent(s, engine, &%{&1 | counters: %{p1p1: 1}})
      s = s |> activate(engine, 1) |> resolve()
      assert size(s, engine) == {6, 5}
      assert Characteristics.colours(s, State.permanent(s, engine)) == [:U]
      n = length(hand(s, first))
      s = s |> activate(engine, 2)
      refute {:activate, engine, 2} in options(s)
      s = resolve(s)
      assert length(hand(s, first)) == n + 3
      refute {:activate, engine, 2} in options(s)
      # For good, and not again on a later turn.
      s = pass_until(s, at(3, :main1))
      assert size(s, engine) == {6, 5} and has?(s, engine, :unblockable)
      refute {:activate, engine, 2} in options(s)
      assert {:activate, engine, 0} in options(s)
    end
  end

  describe "Network Disruptor" do
    test "taps any permanent, a land or your own if there's nothing else" do
      {s, first, second} = table()
      {land, s} = put(s, second, "Forest")
      {id, s} = give(s, first, "Network Disruptor")
      s = s |> lands(first, "Island", 1) |> cast(id) |> both_pass()
      [%{id: self}] = mine(s, first, "Network Disruptor")
      assert permanent(self) in options(s) and permanent(land) in options(s)
      s = s |> act!(permanent(land)) |> resolve()
      assert State.permanent(s, land).tapped
      assert has?(s, self, :flying)
    end
  end
end
