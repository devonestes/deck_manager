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
end
