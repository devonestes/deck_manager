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

    # 608.2g: cast as the ability resolves.
    s = act!(s, :yes)
    assert [%{card: %{name: "Grizzly Bears"}}] = s.stack
    assert hidden(s, first) == []
    assert hidden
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
    # 608.2g: cast as the ability resolves, whatever the time.
    assert [%{id: ^hidden}] = hidden(s, first)
    s = act!(s, :yes)
    assert [%{card: %{name: "Grizzly Bears"}}] = s.stack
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

  test "Forge Anew lets the first equip each turn cost nothing, at instant speed on your turn" do
    {s, first, _} = start()
    {_anew, s} = put(s, first, "Forge Anew")
    {bears, s} = put(s, first, "Grizzly Bears")
    {orcrist, s} = put(s, first, "Orcrist, Goblin-cleaver")
    {second, s} = put(s, first, "Sunforger")
    assert s.step == :upkeep
    assert {:activate, orcrist, 0} in options(s)
    s = act!(s, {:activate, orcrist, 0}) |> act!({:target, {:permanent, bears}})
    s = resolve(s)
    assert State.permanent(s, orcrist).attached_to == bears
    refute Enum.any?(options(s), &match?({:activate, ^second, 0}, &1))
  end

  test "Equip stays sorcery speed and full price without Forge Anew" do
    {s, first, _} = start()
    {_bears, s} = put(s, first, "Grizzly Bears")
    {orcrist, s} = put(s, first, "Orcrist, Goblin-cleaver")
    s = lands(s, first, "Plains", 3)
    refute Enum.any?(options(s), &match?({:activate, ^orcrist, 0}, &1))
  end

  test "Forge Anew returns an Equipment from the graveyard when it enters" do
    {s, first, _} = ready()
    s = lands(s, first, "Plains", 3)
    {orcrist, s} = give(s, first, "Orcrist, Goblin-cleaver")

    s =
      State.update_player(s, first, fn player ->
        {[card], hand} = Enum.split_with(player.hand, &(&1.id == orcrist))
        %{player | hand: hand, graveyard: [card | player.graveyard]}
      end)

    {anew, s} = give(s, first, "Forge Anew")
    s = cast(s, anew) |> resolve()
    s = if s.pending == nil, do: s, else: act!(s, hd(options(s))) |> resolve()
    assert Enum.any?(s.battlefield, &(&1.card.name == "Orcrist, Goblin-cleaver"))
  end

  test "Lotus Bloom is suspended for {0} and cast free when its last time counter goes" do
    {s, first, _} = ready()
    {bloom, s} = give(s, first, "Lotus Bloom")
    assert {:suspend, bloom} in options(s)
    s = act!(s, {:suspend, bloom})
    [%{id: exiled, counters: %{time: 3}}] = State.player(s, first).exile
    s = pass_until(s, at(3, :upkeep)) |> resolve()
    assert [%{counters: %{time: 2}}] = State.player(s, first).exile
    s = pass_until(s, at(5, :upkeep)) |> resolve()
    s = pass_until(s, at(7, :upkeep))
    s = resolve(s)
    assert %{kind: :may} = decision(s) |> Map.take([:kind])
    s = act!(s, hd(options(s)))
    s = resolve(s)
    assert Enum.any?(s.battlefield, &(&1.card.name == "Lotus Bloom" and &1.controller == first))
    refute Enum.any?(State.player(s, first).exile, &(&1.id == exiled))
  end

  test "Thrumming Stone gives spells ripple: a same-named card among the top four is cast free" do
    deck =
      List.duplicate("Plains", 7) ++ ["Plains", "Lightning Bolt"] ++ List.duplicate("Plains", 51)

    {s, first, second} = start([deck, deck])
    s = s |> pass_until(at(1, :main1)) |> State.update_player(first, &%{&1 | lands_played: 1})
    {_stone, s} = put(s, first, "Thrumming Stone")
    s = lands(s, first, "Mountain", 1)
    {bolt, s} = give(s, first, "Lightning Bolt")
    life = life(s, second)
    s = act!(s, {:cast, bolt})
    s = act!(s, {:target, {:player, second}}) |> pay()
    s = pass_until(s, &(&1.pending != nil))
    assert %{kind: :may} = Map.take(decision(s), [:kind])
    s = act!(s, :yes)
    assert %{kind: :cast_among, options: [again, :done]} = decision(s)
    s = act!(s, again)

    s =
      if match?(%{kind: :target}, decision(s)), do: act!(s, {:target, {:player, second}}), else: s

    s = pay(s)
    s = settle(s)
    assert life(s, second) == life - 6
  end

  test "Thrumming Stone's ripple may be declined, leaving the library alone" do
    {s, first, second} = ready()
    {_stone, s} = put(s, first, "Thrumming Stone")
    s = lands(s, first, "Mountain", 1)
    {bolt, s} = give(s, first, "Lightning Bolt")
    library = State.player(s, first).library
    s = act!(s, {:cast, bolt}) |> act!({:target, {:player, second}}) |> pay()
    s = pass_until(s, &(&1.pending != nil))
    assert %{kind: :may} = Map.take(decision(s), [:kind])
    s = act!(s, List.last(options(s)))
    assert State.player(s, first).library == library
  end

  defp settle(s) do
    cond do
      s.stack == [] and s.pending == nil -> s
      s.pending != nil and decision(s).kind == :may -> s |> act!(:no) |> settle()
      s.pending != nil -> s
      true -> s |> act!(:pass) |> settle()
    end
  end

  test "Heirloom Epic draws, with creatures tapped to pay for its mana" do
    {s, first, _} = ready()
    {epic, s} = put(s, first, "Heirloom Epic")

    {s, ids} =
      Enum.reduce(1..3, {s, []}, fn _, {s, ids} ->
        {id, s} = put(s, first, "Grizzly Bears")
        {s, [id | ids]}
      end)

    _ = ids
    s = lands(s, first, "Plains", 1)
    hand = length(State.hand(s, first))
    s = act!(s, {:activate, epic, 0})

    s =
      Enum.reduce(1..3, s, fn _, s ->
        act!(s, Enum.find(options(s), &match?({:convoke, _}, &1)))
      end)

    s = s |> pay() |> resolve()
    assert length(State.hand(s, first)) == hand + 1
    assert Enum.count(s.battlefield, &(&1.card.name == "Grizzly Bears" and &1.tapped)) == 3
  end

  test "Heirloom Epic can't be activated without enough lands and creatures" do
    {s, first, _} = ready()
    {epic, s} = put(s, first, "Heirloom Epic")
    {_a, s} = put(s, first, "Grizzly Bears")
    s = lands(s, first, "Plains", 2)
    refute Enum.any?(options(s), &match?({:activate, ^epic, 0}, &1))
  end

  test "Requiem Monolith lets the creature's controller have it deal 1 damage, drawing and losing life" do
    {s, first, _} = ready()
    {monolith, s} = put(s, first, "Requiem Monolith")
    {bears, s} = put(s, first, "Grizzly Bears")
    hand = length(State.hand(s, first))
    life = life(s, first)
    s = act!(s, {:activate, monolith, 0}) |> act!({:target, {:permanent, bears}}) |> resolve()
    assert %{kind: :may} = Map.take(decision(s), [:kind])
    s = act!(s, :yes)
    s = settle(s)
    assert length(State.hand(s, first)) == hand + 1
    assert life(s, first) == life - 1
  end

  test "Requiem Monolith's damage may be declined" do
    {s, first, _} = ready()
    {monolith, s} = put(s, first, "Requiem Monolith")
    {bears, s} = put(s, first, "Grizzly Bears")
    hand = length(State.hand(s, first))
    s = act!(s, {:activate, monolith, 0}) |> act!({:target, {:permanent, bears}}) |> resolve()
    s = act!(s, :no) |> settle()
    assert length(State.hand(s, first)) == hand
  end

  test "The Aetherspark attaches with +1, gains loyalty from its creature's combat damage, and can't be attacked" do
    {s, first, second} = start()
    {bears, s} = put(s, first, "Grizzly Bears")
    {spark, s} = put(s, first, "The Aetherspark", counters: %{loyalty: 6})
    s = pass_until(s, at(1, :main1))
    assert Doppelgang.Combat.planeswalkers(s, first) == [spark]
    s = act!(s, {:activate, spark, 0}) |> act!({:target, {:permanent, bears}}) |> resolve()
    assert State.permanent(s, spark).attached_to == bears
    assert State.permanent(s, spark).counters.loyalty == 7
    assert State.permanent(s, bears).counters.p1p1 == 1
    assert Doppelgang.Combat.planeswalkers(s, first) == []
    s = to_attacks(s)
    life = life(s, second)
    s = attack(s, [bears]) |> finish_combat() |> settle()
    assert life(s, second) == life - 3
    assert State.permanent(s, spark).counters.loyalty == 10
  end

  test "The Aetherspark draws two with -5 and adds ten mana of one colour with -10" do
    {s, first, _} = ready()
    {spark, s} = put(s, first, "The Aetherspark", counters: %{loyalty: 12})
    hand = length(State.hand(s, first))
    s = act!(s, {:activate, spark, 1}) |> resolve()
    assert length(State.hand(s, first)) == hand + 2
    s = State.update_permanent(s, spark, &%{&1 | counters: %{loyalty: 12}})
    s = %{s | activated: []}
    s = act!(s, {:activate, spark, 2}) |> resolve()
    s = act!(s, {:choose, :R})
    assert State.player(s, first).mana == %{R: 10}
  end
end
