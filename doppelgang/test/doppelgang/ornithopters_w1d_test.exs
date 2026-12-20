defmodule Doppelgang.OrnithoptersW1dTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, State}

  defp roll_of(s) do
    Enum.find_value(s.events, fn
      {:roll, _, 6, result} -> result
      _ -> nil
    end)
  end

  test "Strength-Testing Hammer pumps its creature by the die roll and draws if it has the most power" do
    {s, first, second} = start()
    {bears, s} = put(s, first, "Grizzly Bears")
    {_hammer, s} = put(s, first, "Strength-Testing Hammer", attached_to: bears)
    life = life(s, second)
    s = to_attacks(s)
    hand = length(State.hand(s, first))
    s = attack(s, [bears]) |> resolve()
    roll = roll_of(s)
    assert roll in 1..6
    assert Characteristics.power(s, State.permanent(s, bears)) == 2 + roll
    assert length(State.hand(s, first)) == hand + 1
    s = finish_combat(s)
    assert life(s, second) == life - (2 + roll)
  end

  test "Strength-Testing Hammer draws nothing when another creature has more power" do
    {s, first, second} = start()
    {bears, s} = put(s, first, "Grizzly Bears")
    {_big, s} = put(s, second, "Colossal Dreadmaw")
    {_hammer, s} = put(s, first, "Strength-Testing Hammer", attached_to: bears)
    s = to_attacks(s)
    hand = length(State.hand(s, first))
    s = attack(s, [bears]) |> resolve()
    roll = roll_of(s)
    drew = if 2 + roll >= 6, do: 1, else: 0
    assert length(State.hand(s, first)) == hand + drew
  end

  test "Coveted Jewel passes to the opponent whose creatures attack unblocked, and they draw three" do
    {s, first, second} = start()
    {_jewel, s} = put(s, first, "Coveted Jewel")
    {_blocker, s} = put(s, first, "Grizzly Bears")
    {attacker, s} = put(s, second, "Grizzly Bears")
    s = pass_until(s, &(&1.turn == 2 and &1.step == :declare_attackers))
    s = attack(s, [attacker])
    hand = length(State.hand(s, second))
    s = s |> block([]) |> resolve()
    assert length(State.hand(s, second)) == hand + 3
    jewel = Enum.find(s.battlefield, &(&1.card.name == "Coveted Jewel"))
    assert jewel.controller == second
    refute jewel.tapped
  end

  test "Coveted Jewel stays put when the attacker is blocked" do
    {s, first, second} = start()
    {_jewel, s} = put(s, first, "Coveted Jewel")
    {blocker, s} = put(s, first, "Grizzly Bears")
    {attacker, s} = put(s, second, "Grizzly Bears")
    s = pass_until(s, &(&1.turn == 2 and &1.step == :declare_attackers))
    s = attack(s, [attacker])
    s = s |> block([{blocker, attacker}]) |> resolve()
    jewel = Enum.find(s.battlefield, &(&1.card.name == "Coveted Jewel"))
    assert jewel.controller == first
  end

  defp ready do
    {s, first, second} =
      start(
        for _ <- 1..2,
            do: List.duplicate("Plains", 7) ++ ["Grizzly Bears" | List.duplicate("Plains", 52)]
      )

    s = s |> pass_until(at(1, :main1)) |> State.update_player(first, &%{&1 | lands_played: 1})
    {s, first, second}
  end

  defp hidden(s, p), do: State.player(s, p).exile

  test "Collector's Cage hides a card on entering, and plays it free with three different powers" do
    {s, first, _} = ready()
    s = lands(s, first, "Plains", 3)
    {cage, s} = give(s, first, "Collector's Cage")
    s = cast(s, cage) |> resolve()
    assert %{kind: :dig} = decision(s)

    {:take, [card]} =
      Enum.find(options(s), fn {:take, [id]} ->
        Enum.any?(decision(s).context.cards, &(&1.id == id and &1.card.name == "Grizzly Bears"))
      end)

    library = length(State.player(s, first).library)
    s = act!(s, {:take, [card]})
    assert length(State.player(s, first).library) == library - 1
    assert [%{id: hidden, card: %{name: "Grizzly Bears"}}] = hidden(s, first)

    {bears, s} = put(s, first, "Grizzly Bears")
    {_elves, s} = put(s, first, "Llanowar Elves")
    {_big, s} = put(s, first, "Colossal Dreadmaw")
    s = State.update_permanent(s, cage_id(s), &%{&1 | summoning_sick: false, tapped: false})

    s =
      act!(s, {:activate, cage_id(s), 0})
      |> act!({:target, {:permanent, bears}})
      |> pay()
      |> resolve()

    assert Enum.any?(options(s), &match?({:cast_with, ^hidden, _}, &1))
  end

  defp cage_id(s), do: Enum.find(s.battlefield, &(&1.card.name == "Collector's Cage")).id

  test "Collector's Cage does nothing without three different powers" do
    {s, first, _} = ready()
    s = lands(s, first, "Plains", 3)
    {cage, s} = give(s, first, "Collector's Cage")
    s = cast(s, cage) |> resolve()
    {:take, [_]} = taken = Enum.find(options(s), &match?({:take, [_]}, &1))
    s = act!(s, taken)
    {bears, s} = put(s, first, "Grizzly Bears")
    {_elves, s} = put(s, first, "Llanowar Elves")
    s = State.update_permanent(s, cage_id(s), &%{&1 | summoning_sick: false, tapped: false})

    s =
      act!(s, {:activate, cage_id(s), 0})
      |> act!({:target, {:permanent, bears}})
      |> pay()
      |> resolve()

    assert Enum.all?(
             options(s),
             &(not match?({:cast_with, _, _}, &1) and not match?({:play_exiled_land, _}, &1))
           )
  end

  defp heights_game do
    {s, first, second} =
      start(
        for _ <- 1..2,
            do: List.duplicate("Plains", 7) ++ ["Grizzly Bears" | List.duplicate("Plains", 52)]
      )

    s = pass_until(s, at(1, :main1))
    {heights, s} = give(s, first, "Windbrisk Heights")
    s = act!(s, {:play_land, heights}) |> resolve()

    taken =
      Enum.find(options(s), fn {:take, [id]} ->
        Enum.any?(decision(s).context.cards, &(&1.id == id and &1.card.name == "Grizzly Bears"))
      end)

    s = act!(s, taken)
    {s, first, second}
  end

  defp activate_heights(s, attackers) do
    s = to_attacks(s)
    land = Enum.find(s.battlefield, &(&1.card.name == "Windbrisk Heights")).id
    s = attack(s, attackers)
    act!(s, {:activate, land, 1}) |> pay() |> resolve()
  end

  test "Windbrisk Heights offers its hidden card after attacking with three creatures" do
    {s, first, _} = heights_game()
    [%{id: hidden}] = hidden(s, first)

    {s, ids} =
      Enum.reduce(1..3, {s, []}, fn _, {s, ids} ->
        {id, s} = put(s, first, "Grizzly Bears")
        {s, [id | ids]}
      end)

    s = lands(s, first, "Plains", 1)
    s = activate_heights(s, ids)
    s = pass_until(s, &(&1.step == :main2 and &1.priority != nil))
    assert Enum.any?(options(s), &match?({:cast_with, ^hidden, _}, &1))
  end

  test "Windbrisk Heights offers nothing after attacking with one creature" do
    {s, first, _} = heights_game()
    [%{id: hidden}] = hidden(s, first)
    {a, s} = put(s, first, "Grizzly Bears")
    s = lands(s, first, "Plains", 1)
    s = activate_heights(s, [a])
    s = pass_until(s, &(&1.step == :main2 and &1.priority != nil))
    assert Enum.all?(options(s), &(not match?({:cast_with, ^hidden, _}, &1)))
  end
end
