defmodule Doppelgang.SetRestFTest do
  @moduledoc "The last cards of the sets: Edge of Eternities and what follows, played out."
  use ExUnit.Case, async: true

  @moduletag timeout: 20_000

  import Doppelgang.Scenario
  import Doppelgang.Table
  import Doppelgang.SetPlay

  alias Doppelgang.State

  defp their_turn(s, them, wanted \\ []), do: s |> rich(them) |> next_turn(them, wanted)

  defp upkeeps(s), do: Enum.count(State.this_turn(s), &(&1 == {:step, :upkeep}))

  describe "Edge of Eternities" do
    test "Gemstone Caverns: on the battlefield for the second player" do
      deck = List.duplicate("Gemstone Caverns", 40)
      {s, _, _} = start([deck, deck])
      s = if decision(s).kind == :play_or_draw, do: act!(s, :play), else: s
      [first, second] = s.order

      s =
        Enum.reduce_while(1..4, s, fn _, s ->
          if decision(s).kind == :mulligan, do: {:cont, act!(s, :keep)}, else: {:halt, s}
        end)

      assert %{kind: :opening_hand, player: ^second, options: [:decline, {:begin, id} | _]} =
               decision(s)

      s = act!(s, {:begin, id})
      assert %{kind: :discard, player: ^second} = decision(s)
      s = act!(s, hd(options(s)))
      assert %{kind: :opening_hand, player: ^second} = decision(s)
      s = act!(s, :decline)
      [caverns] = mine(s, second, "Gemstone Caverns")
      assert counters(s, caverns.id, :luck) == 1
      assert exiled(s, second) == ["Gemstone Caverns"]
      assert length(hand(s, second)) == 5
      assert mine(s, first, "Gemstone Caverns") == []
      assert length(Doppelgang.Mana.sources(s, second)) >= 1

      colours =
        for {id, _, mana} <- Doppelgang.Mana.sources(s, second), id == caverns.id, do: mana

      assert length(colours) == 5
    end

    test "Lightstall Inquisitor: one more for theirs, and lands tapped" do
      {s, me, them, _} = ready()
      {_, s} = give(s, them, "Forest")
      s = play(s, me, "Lightstall Inquisitor")
      assert exiled(s, them) == ["Forest"]
      [forest] = for o <- State.player(s, them).exile, do: o.id
      s = their_turn(s, them)
      s = act!(s, {:play_exiled_land, forest})
      [forest | _] = Enum.reverse(mine(s, them, "Forest"))
      assert forest.tapped

      {s, me, them, _} = ready()
      {_, s} = give(s, them, "Shock")
      s = play(s, me, "Lightstall Inquisitor")
      [shock] = for o <- State.player(s, them).exile, do: o.id
      s = s |> lands(them, "Mountain", 1) |> then(&if(is_tuple(&1), do: elem(&1, 1), else: &1))
      s = next_turn(s, them)
      refute {:cast_with, shock, :may_play} in options(s)
      s = s |> lands(them, "Mountain", 1) |> then(&if(is_tuple(&1), do: elem(&1, 1), else: &1))
      s = Doppelgang.Turn.give_priority(s, them)
      assert {:cast_with, shock, :may_play} in options(s)
    end

    test "Tannuk, Steadfast Second: artifacts and red creatures warp" do
      {s, me, _, [_, bear]} = ready(["Tannuk, Steadfast Second", "Grizzly Bears"])
      assert has?(s, bear, :haste)
      {red, s} = give(s, me, "Flametongue Kavu")
      {stone, s} = give(s, me, "Mind Stone")
      {green, s} = give(s, me, "Giant Spider")
      ways = for {:cast_with, id, _} <- options(s), do: id
      assert red in ways and stone in ways and green not in ways
      [way] = for {:cast_with, ^red, _} = o <- options(s), do: o
      s = s |> act!(way) |> choosing([at_permanent(bear)])
      assert [_] = mine(s, me, "Flametongue Kavu")
      s = next_turn(s, me)
      assert mine(s, me, "Flametongue Kavu") == []
      assert exiled(s, me) == ["Flametongue Kavu"]
      [red] = for o <- State.player(s, me).exile, do: o.id
      assert Enum.any?(options(s), &match?({:cast_with, ^red, _}, &1))
    end

    test "The Dominion Bracelet: their next turn, for less by its power" do
      {s, me, them, [bracelet, dread]} = ready(["The Dominion Bracelet", "Colossal Dreadmaw"], 2)
      s = State.set_attached(s, bracelet, dread)
      assert size(s, dread) == {7, 7}
      s = s |> act!({:activate, dread, 0}) |> choosing([at_player(them)])
      assert mine(s, me, "The Dominion Bracelet") == []
      assert exiled(s, me) == ["The Dominion Bracelet"]
      s = pass_until(s, at(2, :main1))
      assert %{player: ^them, by: ^me} = decision(s)
      s = pass_until(s, at(3, :main1))
      assert decision(s).by == nil

      {s, _, _, [bracelet, bear]} = ready(["The Dominion Bracelet", "Grizzly Bears"], 2)
      s = State.set_attached(s, bracelet, bear)
      s = Doppelgang.Turn.give_priority(s, s.active)
      refute {:activate, bear, 0} in options(s)
    end

    test "Weftwalking: a new hand, and the first spell of each turn for nothing" do
      {s, me, them, _} = ready([], 3)
      {_, s} = give(s, me, "Shock")
      {_, s} = in_graveyard(s, me, "Shock")
      s = play(s, me, "Weftwalking")
      assert length(hand(s, me)) == 7
      assert graveyard(s, me) == []
      s = next_turn(s, me)
      {angel, s} = give(s, me, "Serra Angel")

      s =
        Enum.reduce(
          s.battlefield,
          s,
          &if(:land in &1.card.types, do: tapped(&2, &1.id), else: &2)
        )

      s = Doppelgang.Turn.give_priority(s, me)
      assert [way] = for({:cast_with, ^angel, _} = o <- options(s), do: o)
      s = s |> act!(way) |> choosing()
      {again, s} = give(s, me, "Serra Angel")
      s = Doppelgang.Turn.give_priority(s, me)
      refute Enum.any?(options(s), &match?({:cast_with, ^again, _}, &1))
      # Theirs too, on their own turn.
      {shock, s} = give(s, them, "Shock")
      s = act!(s, :pass)
      refute Enum.any?(options(s), &match?({:cast_with, ^shock, _}, &1))
      s = next_turn(s, them)
      assert Enum.any?(options(s), &match?({:cast_with, ^shock, _}, &1))
    end

    test "Paradox Haze: another upkeep" do
      {s, me, them, _} = ready(["Phyrexian Arena"])
      s = play(s, me, "Paradox Haze", [at_player(me)])
      s = next_turn(s, them)
      assert upkeeps(s) == 1
      n = length(hand(s, me))
      s = next_turn(s, me)
      assert upkeeps(s) == 2
      # Two for the arena, one for the turn.
      assert length(hand(s, me)) == n + 3
      s = play(s, me, "Paradox Haze", [at_player(me)])
      s = next_turn(s, me)
      assert upkeeps(s) == 3
    end
  end
end
