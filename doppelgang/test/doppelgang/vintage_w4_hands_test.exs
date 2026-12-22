defmodule Doppelgang.VintageW4HandsTest do
  # Vintage Cube cards that look at hands, and hold a card from one in exile while they stay.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}

  alias Doppelgang.{Card, Knowledge, State, View}

  # The opponent's hand is a Time Walk and a land.
  defp facing(names \\ ["Time Walk", "Forest"]) do
    {s, first, second} = table()
    s = s |> rich(first) |> State.update_player(second, &%{&1 | hand: []})
    s = Enum.reduce(names, s, fn name, s -> s |> give(second, name) |> elem(1) end)
    {s, first, second}
  end

  defp enter(s, p, name) do
    {card, s} = give(s, p, name)
    s |> cast(card) |> act!(:pass) |> act!(:pass)
  end

  defp only(s, p, name), do: s |> mine(p, name) |> hd()

  defp leave(s, p, name),
    do: s |> State.leave_battlefield(only(s, p, name), :graveyard) |> elem(1)

  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)

  describe "Deep-Cavern Bat" do
    test "a nonland card, back in the hand as the Bat leaves" do
      {s, first, second} = facing()
      s = s |> enter(first, "Deep-Cavern Bat") |> act!({:target, {:player, second}})
      s = s |> act!(:pass) |> act!(:pass) |> act!(:yes)
      [choice] = options(s)
      s = s |> act!(choice) |> resolve()
      assert hand(s, second) == ["Forest"] and exiled(s, second) == ["Time Walk"]
      s = leave(s, first, "Deep-Cavern Bat")
      assert Enum.sort(hand(s, second)) == ["Forest", "Time Walk"]
    end

    test "nothing if the Bat has left already, or there's only land" do
      {s, first, second} = facing()
      s = s |> enter(first, "Deep-Cavern Bat") |> act!({:target, {:player, second}})
      gone = s |> leave(first, "Deep-Cavern Bat") |> resolve()
      assert length(hand(gone, second)) == 2

      {s, first, second} = facing(["Forest"])
      s = s |> enter(first, "Deep-Cavern Bat") |> act!({:target, {:player, second}}) |> resolve()
      assert hand(s, second) == ["Forest"]
    end
  end

  describe "Tidehollow Sculler" do
    test "the exiled card comes back when it leaves, or never if it left first" do
      {s, first, second} = facing()
      s = s |> enter(first, "Tidehollow Sculler") |> act!({:target, {:player, second}})

      # The ability that returns it resolves before anything is exiled.
      early = s |> leave(first, "Tidehollow Sculler") |> act!(:pass) |> act!(:pass)
      early = early |> finish() |> pass_until(&(&1.stack == [] and &1.pending == nil))
      assert exiled(early, second) == ["Time Walk"]

      s = finish(s)
      assert exiled(s, second) == ["Time Walk"]
      s = s |> leave(first, "Tidehollow Sculler") |> act!(:pass) |> finish()
      assert Enum.sort(hand(s, second)) == ["Forest", "Time Walk"]
    end
  end

  describe "Cloak and Dagger, Entwined" do
    test "a card from the hand or the creature, until they leave" do
      {s, first, second} = facing()
      {bears, s} = put(s, second, "Grizzly Bears")
      s = s |> enter(first, "Cloak and Dagger, Entwined") |> act!({:target, {:player, second}})
      s = s |> act!({:target, {:permanent, bears}}) |> act!(:pass) |> act!(:pass) |> act!(:yes)
      assert length(options(s)) == 2 and {:choose, bears} in options(s)

      creature = s |> act!({:choose, bears}) |> resolve()
      refute on_battlefield?(creature, bears)
      creature = leave(creature, first, "Cloak and Dagger, Entwined")
      assert [_] = mine(creature, second, "Grizzly Bears")

      card = s |> act!(List.delete(options(s), {:choose, bears}) |> hd()) |> resolve()
      assert exiled(card, second) == ["Time Walk"]
      card = leave(card, first, "Cloak and Dagger, Entwined")
      assert "Time Walk" in hand(card, second)
    end

    test "no creature chosen, or none and only land in hand" do
      {s, first, second} = facing(["Forest"])
      s = s |> enter(first, "Cloak and Dagger, Entwined") |> act!({:target, {:player, second}})
      s = resolve(s)
      assert exiled(s, second) == []
    end
  end

  test "Concealing Curtains: Revealing Eye makes them discard a nonland card, then draw" do
    {s, first, second} = facing()
    {id, s} = put(s, first, "Concealing Curtains")
    s = s |> activate(id, 0) |> act!(:pass) |> act!(:pass)
    assert size(s, id) == {3, 4} and has?(s, id, :menace)
    s = s |> act!({:target, {:player, second}}) |> act!(:pass) |> act!(:pass) |> act!(:yes)
    s = s |> act!(hd(options(s))) |> resolve()
    assert "Time Walk" in graveyard(s, second)
    assert length(hand(s, second)) == 2
  end

  describe "what the other player knows of a hand" do
    test "a transformed permanent is its whole card, not another one still hidden" do
      deck = ["Concealing Curtains", "Forest"]

      {s, first, second} =
        start([deck ++ List.duplicate("Forest", 20), List.duplicate("Forest", 22)])

      {id, s} = put(s, first, "Concealing Curtains")
      s = State.update_permanent(s, id, &%{&1 | card: Card.get("Revealing Eye")})
      unseen = Knowledge.unseen(View.for_player(s, second), first, deck)
      assert unseen == %{"Forest" => 1}
    end

    test "a card revealed, then exiled from the hand, isn't in it" do
      {s, first, second} = facing()
      deck = ["Time Walk", "Forest", "Plains"]
      s = s |> enter(first, "Deep-Cavern Bat") |> act!({:target, {:player, second}})
      s = s |> act!(:pass) |> act!(:pass)
      sure = &Knowledge.sure_in_hand(View.for_player(&1, first), second, deck)
      assert Enum.sort(sure.(s)) == ["Forest", "Time Walk"]
      s = s |> act!(:yes) |> finish()
      assert sure.(s) == ["Forest"]
    end
  end

  describe "Baubles" do
    test "a card seen by you alone, a card at the next turn's upkeep for you" do
      for {name, zone, wanted} <- [
            {"Urza's Bauble", :hand, "Time Walk"},
            {"Mishra's Bauble", :library, "Sol Ring"}
          ] do
        {s, first, second} = facing(["Time Walk"])
        {_, s} = on_top(s, second, "Sol Ring")
        {id, s} = put(s, first, name)
        s = s |> activate(id, 0, [{:target, {:player, second}}]) |> resolve()
        assert View.for_player(s, first).seen == [{second, zone, wanted}]
        assert View.for_player(s, second).seen == []
        before = length(hand(s, first))
        s = pass_until(s, &(&1.turn == 2 and &1.step == :upkeep and &1.stack != []))
        s = resolve(s)
        assert length(hand(s, first)) == before + 1
        assert hand(s, second) == ["Time Walk"]
        # Once only.
        s = pass_until(s, &(&1.turn == 3 and &1.step == :upkeep))
        assert s.stack == []
      end
    end
  end
end
