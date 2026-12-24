defmodule Doppelgang.NextSharedEnteringTest do
  # What the permanents of the shared list's cards enter with, and what's put onto the battlefield.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  describe "Torgal: counters for each Dog and Wolf, counted as the Human enters (614.1c)" do
    test "the first Human spell of the turn enters with one for each, the second with none" do
      {s, a, _} = table()
      s = rich(s, a)
      {_torgal, s} = put(s, a, "Torgal, A Fine Hound")
      {_wolf, s} = put(s, a, "Nightpack Ambusher")
      {pilgrim, s} = give(s, a, "Avacyn's Pilgrim")
      {officer, s} = give(s, a, "Law-Rune Enforcer")
      s = s |> cast(pilgrim) |> finish()
      [first] = mine(s, a, "Avacyn's Pilgrim")
      assert counters(s, first.id, :p1p1) == 2
      s = s |> cast(officer) |> finish()
      [second] = mine(s, a, "Law-Rune Enforcer")
      assert counters(s, second.id, :p1p1) == 0
    end

    test "a Wolf that left before the Human entered isn't counted" do
      {s, a, _} = table()
      s = rich(s, a)
      {torgal, s} = put(s, a, "Torgal, A Fine Hound")
      {pilgrim, s} = give(s, a, "Avacyn's Pilgrim")
      {shock, s} = give(s, a, "Shock")
      s = s |> cast(pilgrim)
      # The trigger resolves; the Human spell is still on the stack.
      s = pass_until(s, &(length(&1.stack) == 1 and &1.priority == a))
      s = s |> cast(shock, [{:permanent, torgal}]) |> finish()
      [human] = mine(s, a, "Avacyn's Pilgrim")
      assert counters(s, human.id, :p1p1) == 0
    end
  end

  describe "Dewdrop Cure: other targets when the gift was promised (702.174, 601.2c)" do
    setup do
      {s, a, b} = table()
      s = rich(s, a)
      {cure, s} = give(s, a, "Dewdrop Cure")
      {ids, s} = Enum.map_reduce(1..3, s, fn _, s -> in_graveyard(s, a, "Grizzly Bears") end)
      %{s: s, a: a, b: b, cure: cure, ids: ids}
    end

    test "three creature cards come back and the opponent draws first", c do
      n = length(hand(c.s, c.b))
      choices = [:gift | Enum.map(c.ids, &{:target, {:card, &1}})]
      s = c.s |> cast_choosing(c.cure, choices) |> finish()
      assert length(mine(s, c.a, "Grizzly Bears")) == 3
      assert length(hand(s, c.b)) == n + 1
    end

    test "without the gift, two", c do
      n = length(hand(c.s, c.b))
      [x, y, _] = c.ids
      s = c.s |> act!({:cast, c.cure}) |> act!(:no_gift)
      s = s |> act!({:target, {:card, x}}) |> act!({:target, {:card, y}})
      assert decision(s).kind != :target
      s = s |> pay() |> finish()
      assert length(mine(s, c.a, "Grizzly Bears")) == 2
      assert length(hand(s, c.b)) == n
    end
  end

  describe "Random Encounter: every creature card milled enters, with haste, till the end step" do
    setup do
      {s, a, b} = table()
      s = rich(s, a)
      {spell, s} = give(s, a, "Random Encounter")
      s = Doppelgang.State.update_player(s, a, &%{&1 | library: Enum.take(&1.library, 2)})
      {_, s} = on_top(s, a, "Grizzly Bears")
      {_, s} = on_top(s, a, "Elvish Mystic")
      %{s: s, a: a, b: b, spell: spell}
    end

    test "they enter with haste and go back to hand at the next end step", c do
      s = c.s |> cast(c.spell) |> finish()
      assert [bears] = mine(s, c.a, "Grizzly Bears")
      assert [giant] = mine(s, c.a, "Elvish Mystic")
      assert has?(s, bears.id, :haste) and has?(s, giant.id, :haste)
      assert Enum.sort(graveyard(s, c.a)) == ["Plains", "Plains", "Random Encounter"]
      s = s |> pass_until(&(&1.step == :end)) |> finish()
      assert mine(s, c.a, "Grizzly Bears") == [] and mine(s, c.a, "Elvish Mystic") == []
      assert "Grizzly Bears" in hand(s, c.a) and "Elvish Mystic" in hand(s, c.a)
    end

    test "one that left doesn't keep the others from going back", c do
      {shock, s} = give(c.s, c.a, "Shock")
      s = s |> cast(c.spell) |> finish()
      ids = for o <- s.battlefield, o.card.name in ["Grizzly Bears", "Elvish Mystic"], do: o.id
      first = Enum.min(ids)
      s = s |> cast(shock, [{:permanent, first}]) |> finish()
      s = s |> pass_until(&(&1.step == :end)) |> finish()
      assert mine(s, c.a, "Grizzly Bears") == [] and mine(s, c.a, "Elvish Mystic") == []
      assert Enum.count(hand(s, c.a), &(&1 in ["Grizzly Bears", "Elvish Mystic"])) == 1
    end
  end

  describe "Sphinx's Approach: the spell and four of its name exiled for a Sphinx" do
    setup do
      {s, a, _} = table()
      s = lands(s, a, "Island", 6)
      {spell, s} = give(s, a, "Sphinx's Approach")
      {sphinx, s} = on_top(s, a, "Stoic Sphinx")

      s =
        Enum.reduce(1..3, s, fn _, s -> s |> in_graveyard(a, "Sphinx's Approach") |> elem(1) end)

      %{s: s, a: a, spell: spell, sphinx: sphinx}
    end

    test "with four in the graveyard, they and the spell are exiled and a Sphinx is found", c do
      {_, s} = in_graveyard(c.s, c.a, "Sphinx's Approach")
      n = length(hand(s, c.a))
      s = s |> cast(c.spell) |> resolve()
      assert decision(s).kind == :may
      # Two cards drawn first (the Sphinx among them: none left to find but in hand).
      assert length(hand(s, c.a)) == n + 1
      {found, s} = on_top(s, c.a, "Stoic Sphinx")
      s = s |> act!(:yes) |> act!({:search, found}) |> finish()
      assert [_] = mine(s, c.a, "Stoic Sphinx")
      assert "Sphinx's Approach" not in graveyard(s, c.a)
      exiled = for o <- Doppelgang.State.player(s, c.a).exile, do: o.card.name
      assert Enum.count(exiled, &(&1 == "Sphinx's Approach")) == 5
    end

    test "declined, or with three, the spell goes to the graveyard", c do
      s = c.s |> cast(c.spell) |> resolve()
      assert s.pending == nil
      assert Enum.count(graveyard(s, c.a), &(&1 == "Sphinx's Approach")) == 4
      {again, s} = give(s, c.a, "Sphinx's Approach")
      s = s |> cast(again) |> resolve() |> act!(:no) |> finish()
      assert Enum.count(graveyard(s, c.a), &(&1 == "Sphinx's Approach")) == 5
      assert mine(s, c.a, "Stoic Sphinx") == []
    end
  end

  describe "The First Tyrannic War: a creature card put from hand, with counters if its cost has {X}" do
    setup do
      {s, a, _} = table()
      s = rich(s, a, 2)
      {war, s} = give(s, a, "The First Tyrannic War")
      {hydra, s} = give(s, a, "Wren's Run Hydra")
      {bears, s} = give(s, a, "Grizzly Bears")
      s = s |> cast(war) |> resolve()
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :may))
      %{s: act!(s, :yes), a: a, hydra: hydra, bears: bears}
    end

    test "one with {X} enters with a +1/+1 counter for each land its controller has", c do
      s = c.s |> act!({:put, c.hydra}) |> finish()
      [hydra] = mine(s, c.a, "Wren's Run Hydra")
      assert counters(s, hydra.id, :p1p1) == 10
    end

    test "one without enters with none", c do
      s = c.s |> act!({:put, c.bears}) |> finish()
      [bears] = mine(s, c.a, "Grizzly Bears")
      assert counters(s, bears.id, :p1p1) == 0
    end
  end
end
