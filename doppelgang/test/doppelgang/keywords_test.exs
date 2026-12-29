defmodule Doppelgang.KeywordsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  # The first player's creatures attack on turn 3; the second player's block.
  defp board(mine, theirs) do
    {s, first, second} = start()
    {my_ids, s} = place(s, first, mine)
    {their_ids, s} = place(s, second, theirs)
    {to_attacks(s), first, second, my_ids, their_ids}
  end

  defp place(s, p, names) do
    Enum.map_reduce(names, s, fn
      {name, attrs}, s -> put(s, p, name, attrs)
      name, s -> put(s, p, name)
    end)
  end

  describe "flying and reach (702.9, 702.17)" do
    test "only creatures with flying or reach can block a flyer" do
      {s, _, second, [drake], [_bears, spider]} =
        board(["Wind Drake"], ["Grizzly Bears", "Giant Spider"])

      s = attack(s, [drake])
      assert decision(s).player == second
      assert options(s) == [{:block, spider, drake}, :done]
    end

    test "with nothing able to block it, a flyer isn't blocked and deals its damage" do
      {s, _, second, [drake], _} = board(["Wind Drake"], ["Grizzly Bears"])
      s = s |> attack([drake]) |> finish_combat()
      assert life(s, second) == 18
    end
  end

  describe "menace (702.110)" do
    test "a lone creature can't block it" do
      {s, _, _, [brute], _} = board(["Boggart Brute"], ["Grizzly Bears"])
      s = attack(s, [brute])
      assert s.pending == nil
    end

    test "once one creature blocks it, another must join before blocks are done" do
      {s, _, _, [brute], [a, b]} = board(["Boggart Brute"], ["Grizzly Bears", "Grizzly Bears"])
      s = attack(s, [brute])
      assert {:block, a, brute} in options(s)
      s = act!(s, {:block, a, brute})
      assert options(s) == [{:block, b, brute}]
      s = s |> block([{b, brute}]) |> finish_combat(&List.first/1)
      refute on_battlefield?(s, brute)
    end
  end

  test "a creature with defender can't attack but can block (702.3)" do
    {s, first, _, _, _} = board([], [])
    {_wall, s} = put(s, first, "Wall of Wood")
    s = pass_until(s, &(&1.turn == 3 and &1.step == :declare_attackers))
    assert s.pending == nil
  end

  test "vigilance: attacking doesn't tap it (702.20)" do
    {s, _, second, [angel], _} = board(["Serra Angel"], [])
    s = s |> attack([angel]) |> finish_combat()
    refute State.permanent(s, angel).tapped
    assert life(s, second) == 16
  end

  test "haste: a creature that just arrived can attack (702.10)" do
    {s, first, _} = start()
    s = pass_until(s, at(3, :main1))
    {goblin, s} = put(s, first, "Raging Goblin", summoning_sick: true)
    {bears, s} = put(s, first, "Grizzly Bears", summoning_sick: true)
    s = pass_until(s, &(&1.step == :declare_attackers))
    assert {:attack, goblin} in options(s)
    refute {:attack, bears} in options(s)
  end

  describe "first strike and double strike (702.7, 702.4, 510.4)" do
    test "a first striker kills its blocker before it can strike back" do
      {s, _, second, [knight], [lions]} = board(["Youthful Knight"], ["Savannah Lions"])
      s = s |> attack([knight]) |> block([{lions, knight}])
      s = pass_until(s, &(&1.step == :first_strike_damage))
      refute on_battlefield?(s, lions)
      s = finish_combat(s)
      assert on_battlefield?(s, knight)
      assert graveyard(s, second) |> Enum.member?("Savannah Lions")
    end

    test "without a first striker in combat there's no first-strike damage step" do
      {s, _, _, [bears], _} = board(["Grizzly Bears"], [])
      s = s |> attack([bears]) |> finish_combat()
      refute {:step, :first_strike_damage} in s.events
    end

    test "double strike deals damage in both steps" do
      {s, _, second, [ace], _} = board(["Fencing Ace"], [])
      s = s |> attack([ace]) |> finish_combat()
      assert life(s, second) == 18
    end

    test "a double striker and its blocker trade over the two steps" do
      {s, _, _, [ace], [bears]} = board(["Fencing Ace"], ["Grizzly Bears"])
      s = s |> attack([ace]) |> block([{bears, ace}])
      s = pass_until(s, &(&1.step == :first_strike_damage))
      assert State.permanent(s, bears).damage == 1
      s = finish_combat(s)
      refute on_battlefield?(s, ace)
      refute on_battlefield?(s, bears)
    end
  end

  describe "trample (702.19)" do
    test "damage beyond lethal can go to the player, but only beyond lethal" do
      {s, _, second, [dreadmaw], [bears]} = board(["Colossal Dreadmaw"], ["Grizzly Bears"])
      s = s |> attack([dreadmaw]) |> block([{bears, dreadmaw}])
      s = pass_until(s, &(&1.pending != nil))
      assert decision(s).kind == :assign_damage
      assert {:assign, [{bears, 2}, {{:player, second}, 4}]} in options(s)
      refute {:assign, [{bears, 1}, {{:player, second}, 5}]} in options(s)
      assert {:assign, [{bears, 6}, {{:player, second}, 0}]} in options(s)

      s = act!(s, {:assign, [{bears, 2}, {{:player, second}, 4}]}) |> finish_combat()
      assert life(s, second) == 16
      refute on_battlefield?(s, bears)
    end

    # A power of 100 divided among five has over four million ways: a game ran out of memory with them.
    test "a huge creature that many block has the ways that make sense" do
      {s, first, second} = start()
      {dreadmaw, s} = put(s, first, "Colossal Dreadmaw", counters: %{p1p1: 94})

      {blockers, s} =
        Enum.map_reduce(1..5, s, fn _, s -> put(s, second, "Grizzly Bears") end)

      s = s |> to_attacks() |> attack([dreadmaw]) |> block(for b <- blockers, do: {b, dreadmaw})
      s = pass_until(s, &(&1.pending != nil))
      ways = options(s)
      assert length(ways) < 2_000

      for {:assign, split} <- ways do
        assert split |> Enum.map(&elem(&1, 1)) |> Enum.sum() == 100
        {_, to_player} = List.keyfind(split, {:player, second}, 0)
        assert to_player == 0 or Enum.all?(split, fn {_, n} -> n >= 2 end)
      end

      lethal = for(b <- blockers, do: {b, 2}) ++ [{{:player, second}, 90}]
      assert {:assign, lethal} in ways
      s = act!(s, {:assign, lethal})
      assert Enum.all?(blockers, &(not on_battlefield?(finish_combat(s), &1)))
    end

    test "a trampler whose blocker is gone deals all its damage to the player" do
      {s, _, second, [dreadmaw], [bears]} = board(["Colossal Dreadmaw"], ["Grizzly Bears"])
      s = s |> attack([dreadmaw]) |> block([{bears, dreadmaw}])
      s = %{s | battlefield: Enum.reject(s.battlefield, &(&1.id == bears))}
      s = finish_combat(s)
      assert life(s, second) == 14
    end

    test "without trample, a blocked creature whose blocker is gone deals no damage" do
      {s, _, second, [bears], [lions]} = board(["Grizzly Bears"], ["Savannah Lions"])
      s = s |> attack([bears]) |> block([{lions, bears}])
      s = %{s | battlefield: Enum.reject(s.battlefield, &(&1.id == lions))}
      s = finish_combat(s)
      assert life(s, second) == 20
    end
  end

  test "deathtouch: any damage to a creature destroys it (702.2, 704.5h)" do
    {s, _, _, [dreadmaw], [rats]} = board(["Colossal Dreadmaw"], ["Typhoid Rats"])
    s = s |> attack([dreadmaw]) |> block([{rats, dreadmaw}]) |> finish_combat()
    refute on_battlefield?(s, dreadmaw)
    refute on_battlefield?(s, rats)
  end

  test "lifelink: damage dealt also gains its controller life (702.15)" do
    {s, first, second, [nighthawk], _} = board(["Vampire Nighthawk"], [])
    s = s |> attack([nighthawk]) |> finish_combat()
    assert life(s, second) == 18
    assert life(s, first) == 22
  end

  describe "indestructible (702.12)" do
    test "lethal damage and deathtouch don't destroy it" do
      {s, _, _, [dreadmaw, rats], [myr, myr2]} =
        board(["Colossal Dreadmaw", "Typhoid Rats"], ["Darksteel Myr", "Darksteel Myr"])

      s =
        s
        |> attack([dreadmaw, rats])
        |> block([{myr, dreadmaw}, {myr2, rats}])
        |> finish_combat()

      assert State.permanent(s, myr).damage == 6
      assert on_battlefield?(s, myr) and on_battlefield?(s, myr2)
    end

    test "but toughness 0 or less still puts it in the graveyard (704.5f)" do
      {s, first, _} = start()
      {myr, s} = put(s, first, "Darksteel Myr")
      s = State.update_permanent(s, myr, &%{&1 | card: %{&1.card | toughness: 0}})
      s = pass_until(s, &(&1.step == :draw))
      refute on_battlefield?(s, myr)
    end
  end

  test "hexproof: an opponent can't target it, its controller can (702.11)" do
    {s, first, second} = start()
    s = lands(s, first, "Mountain", 1)
    {scout, s} = put(s, second, "Gladecover Scout")
    {mine, s} = put(s, first, "Gladecover Scout")
    {bolt, s} = give(s, first, "Lightning Bolt")
    s = pass_until(s, at(1, :main1)) |> act!({:cast, bolt})
    refute {:target, {:permanent, scout}} in options(s)
    assert {:target, {:permanent, mine}} in options(s)
  end

  test "flash: cast it whenever you could cast an instant (702.8)" do
    {s, first, second} = start()
    s = lands(s, second, "Forest", 2)
    {viper, s} = give(s, second, "Ambush Viper")
    {bears, s} = give(s, second, "Grizzly Bears")
    s = pass_until(s, &(&1.turn == 1 and &1.step == :upkeep and &1.priority == second))
    assert s.active == first
    assert {:cast, viper} in options(s)
    refute {:cast, bears} in options(s)
  end
end
