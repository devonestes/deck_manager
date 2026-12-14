defmodule Doppelgang.EffectsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, State}

  # The first player in their first main phase with `lands` and `card` in hand.
  defp ready(card, lands) do
    {s, first, second} = start()
    s = Enum.reduce(lands, s, fn {name, n}, s -> lands(s, first, name, n) end)
    {id, s} = give(s, first, card)
    {pass_until(s, at(1, :main1)), first, second, id}
  end

  defp stats(s, id) do
    o = State.permanent(s, id)
    {Characteristics.power(s, o), Characteristics.toughness(s, o)}
  end

  defp to_next_turn(s), do: pass_until(s, &(&1.turn == 2 and &1.priority != nil))

  describe "until end of turn (611.2, 514.2)" do
    test "Giant Growth: +3/+3 until the cleanup step" do
      {s, first, _, growth} = ready("Giant Growth", [{"Forest", 1}])
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> cast(growth, [{:permanent, bears}]) |> resolve()
      assert stats(s, bears) == {5, 5}
      assert stats(to_next_turn(s), bears) == {2, 2}
    end

    test "Disfigure: -2/-2 puts a creature at 0 toughness into the graveyard, indestructible or not" do
      {s, _, second, disfigure} = ready("Disfigure", [{"Swamp", 1}])
      {myr, s} = put(s, second, "Darksteel Myr")
      s = s |> cast(disfigure, [{:permanent, myr}]) |> resolve()
      refute on_battlefield?(s, myr)
      assert "Darksteel Myr" in graveyard(s, second)
    end

    test "Jump: gains flying until end of turn" do
      {s, first, _, jump} = ready("Jump", [{"Island", 1}])
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> cast(jump, [{:permanent, bears}]) |> resolve()
      assert Characteristics.has?(s, State.permanent(s, bears), :flying)
      refute Characteristics.has?(to_next_turn(s), State.permanent(s, bears), :flying)
    end
  end

  test "Battlegrowth: a +1/+1 counter stays (122)" do
    {s, first, _, growth} = ready("Battlegrowth", [{"Forest", 1}])
    {bears, s} = put(s, first, "Grizzly Bears")
    s = s |> cast(growth, [{:permanent, bears}]) |> resolve()
    assert stats(to_next_turn(s), bears) == {3, 3}
  end

  describe "removal" do
    test "Murder destroys a creature, but not an indestructible one (701.8)" do
      {s, _, second, murder} = ready("Murder", [{"Swamp", 3}])
      {bears, s} = put(s, second, "Grizzly Bears")
      s = s |> cast(murder, [{:permanent, bears}]) |> resolve()
      refute on_battlefield?(s, bears)
      assert {:dies, second, "Grizzly Bears", bears} in s.events

      {s, _, second, murder} = ready("Murder", [{"Swamp", 3}])
      {myr, s} = put(s, second, "Darksteel Myr")
      s = s |> cast(murder, [{:permanent, myr}]) |> resolve()
      assert on_battlefield?(s, myr)
    end

    test "Swords to Plowshares exiles it; its controller gains life equal to its power" do
      {s, _, second, swords} = ready("Swords to Plowshares", [{"Plains", 1}])
      {angel, s} = put(s, second, "Serra Angel")
      s = s |> cast(swords, [{:permanent, angel}]) |> resolve()
      refute on_battlefield?(s, angel)
      assert [%{card: %{name: "Serra Angel"}}] = State.player(s, second).exile
      assert life(s, second) == 24
    end

    test "Unsummon returns it to its owner's hand" do
      {s, _, second, unsummon} = ready("Unsummon", [{"Island", 1}])
      {bears, s} = put(s, second, "Grizzly Bears")
      s = s |> cast(unsummon, [{:permanent, bears}]) |> resolve()
      assert Enum.any?(State.hand(s, second), &(&1.card.name == "Grizzly Bears"))
    end

    test "a token that leaves the battlefield ceases to exist (111.7, 704.5d)" do
      {s, first, second, alarm} = ready("Raise the Alarm", [{"Plains", 2}])
      s = s |> cast(alarm) |> resolve()
      soldiers = for o <- s.battlefield, o.card.name == "Soldier", do: o
      assert length(soldiers) == 2
      assert Enum.all?(soldiers, &(&1.token and &1.summoning_sick and &1.controller == first))
      {unsummon, s} = give(s, second, "Unsummon")
      s = lands(s, second, "Island", 1)
      s = s |> act!(:pass)
      assert s.priority == second
      s = s |> cast(unsummon, [{:permanent, hd(soldiers).id}]) |> resolve()
      refute Enum.any?(State.hand(s, first), & &1.token)
      assert Enum.count(s.battlefield, &(&1.card.name == "Soldier")) == 1
    end

    test "the Soldier tokens fight like creatures" do
      {s, _, _, alarm} = ready("Raise the Alarm", [{"Plains", 2}])
      s = s |> cast(alarm) |> resolve()
      assert Enum.all?(for(o <- s.battlefield, o.token, do: stats(s, o.id)), &(&1 == {1, 1}))
    end
  end

  describe "cards, life and discard" do
    test "Divination draws two" do
      {s, first, _, divination} = ready("Divination", [{"Island", 3}])
      before = length(State.hand(s, first))
      s = s |> cast(divination) |> resolve()
      assert length(State.hand(s, first)) == before - 1 + 2
    end

    test "Sign in Blood: the target player draws two and loses 2 life" do
      {s, _, second, sign} = ready("Sign in Blood", [{"Swamp", 2}])
      before = length(State.hand(s, second))
      s = s |> cast(sign, [{:player, second}]) |> resolve()
      assert length(State.hand(s, second)) == before + 2
      assert life(s, second) == 18
    end

    test "Angel's Mercy gains 7 life" do
      {s, first, _, mercy} = ready("Angel's Mercy", [{"Plains", 4}])
      s = s |> cast(mercy) |> resolve()
      assert life(s, first) == 27
    end

    test "Pressure Point taps a creature and draws a card" do
      {s, first, second, point} = ready("Pressure Point", [{"Plains", 2}])
      {bears, s} = put(s, second, "Grizzly Bears")
      before = length(State.hand(s, first))
      s = s |> cast(point, [{:permanent, bears}]) |> resolve()
      assert State.permanent(s, bears).tapped
      assert length(State.hand(s, first)) == before
    end

    test "a spell whose only target is gone does nothing at all, not even its draw (608.2b)" do
      {s, first, second, point} = ready("Pressure Point", [{"Plains", 2}])
      {bears, s} = put(s, second, "Grizzly Bears")
      before = length(State.hand(s, first))
      s = cast(s, point, [{:permanent, bears}])
      s = %{s | battlefield: Enum.reject(s.battlefield, &(&1.id == bears))}
      s = resolve(s)
      assert length(State.hand(s, first)) == before - 1
    end

    test "Mind Rot: the target player chooses two cards to discard (701.9b)" do
      {s, _, second, rot} = ready("Mind Rot", [{"Swamp", 3}])
      before = length(State.hand(s, second))
      s = cast(s, rot, [{:player, second}]) |> act!(:pass) |> act!(:pass)
      assert decision(s).kind == :discard and decision(s).player == second
      s = act!(s, hd(options(s)))
      assert decision(s).kind == :discard
      s = act!(s, hd(options(s)))
      assert s.stack == [] and length(State.hand(s, second)) == before - 2
    end
  end

  describe "targets" do
    test "Lava Axe targets players only; Shock any target" do
      {s, first, second, axe} = ready("Lava Axe", [{"Mountain", 5}])
      {_bears, s} = put(s, second, "Grizzly Bears")
      s = act!(s, {:cast, axe})
      assert options(s) == [{:target, {:player, first}}, {:target, {:player, second}}]

      {s, _, second, shock} = ready("Shock", [{"Mountain", 1}])
      {bears, s} = put(s, second, "Grizzly Bears")
      s = s |> cast(shock, [{:permanent, bears}]) |> resolve()
      refute on_battlefield?(s, bears)
    end

    test "Murder can't target an opponent's creature with hexproof" do
      {s, _, second, murder} = ready("Murder", [{"Swamp", 3}])
      {_scout, s} = put(s, second, "Gladecover Scout")
      refute {:cast, murder} in options(s)
    end
  end
end
