defmodule Doppelgang.CubesFinalFantasyTest do
  @moduledoc "The cards of Final Fantasy Remastered no set and no other cube had, played out."
  use ExUnit.Case, async: true

  @moduletag timeout: 20_000

  import Doppelgang.Scenario
  import Doppelgang.Table
  import Doppelgang.SetPlay

  alias Doppelgang.{Characteristics, State}

  defp awake(s, id), do: State.update_permanent(s, id, &%{&1 | summoning_sick: false})
  defp again(s, p), do: Doppelgang.Turn.give_priority(s, p)
  defp die(s, id), do: s |> State.leave_battlefield(State.permanent(s, id), :graveyard) |> elem(1)

  defp to_combat(s, wanted),
    do:
      onward(
        s,
        &(&1.step == :beginning_of_combat and &1.stack == [] and &1.pending == nil),
        wanted
      )

  # As it's put, before combat of this turn.
  defp main(names, n \\ 3), do: ready(names, n)

  test "Auron: one with less power, until he's gone" do
    {s, me, them, [auron]} = main(["Auron, Venerated Guardian"])
    {[bear, angel], s} = put_all(s, them, ["Grizzly Bears", "Serra Angel"])
    s = s |> awake(auron) |> pass_until(at(s.turn, :declare_attackers))
    s = s |> attack([auron]) |> asked(:target)
    # Three power with the counter.
    assert at_permanent(bear) in options(s)
    refute at_permanent(angel) in options(s)
    s = s |> act!(at_permanent(bear)) |> onward(&(&1.step == :main2))
    assert exiled(s, them) == ["Grizzly Bears"]
    s = s |> die(auron) |> again(me) |> choosing()
    assert [_] = mine(s, them, "Grizzly Bears")
  end

  test "Beatrix: as much Equipment as she likes" do
    {s, _me, _, [beatrix, a, b]} =
      main(["Beatrix, Loyal General", "Bonesplitter", "Bonesplitter"])

    s = to_combat(s, [at_permanent(beatrix)])
    assert Enum.all?([a, b], &(State.permanent(s, &1).attached_to == beatrix))
    assert size(s, beatrix) == {8, 4}
  end

  test "Cait Sith: as much power as the exiled card's mana value" do
    {s, me, _, [cat]} = main(["Cait Sith, Fortune Teller"])
    s = library(s, me, ["Serra Angel", "Forest", "Forest"])
    s = to_combat(s, [at_permanent(cat), {:scry, [hd(State.player(s, me).library).id], []}])
    assert exiled(s, me) == ["Serra Angel"]
    assert size(s, cat) == {3 + 5, 3}
  end

  test "Cloud, Ex-SOLDIER: equipped as he enters, cards and Treasures as he attacks" do
    {s, me, _, [splitter, suit]} = main(["Bonesplitter", "Bonesplitter"])
    s = play(s, me, "Cloud, Ex-SOLDIER", [at_permanent(splitter)])
    [cloud] = mine(s, me, "Cloud, Ex-SOLDIER")
    assert State.permanent(s, splitter).attached_to == cloud.id
    s = State.set_attached(s, suit, cloud.id)
    n = length(hand(s, me))
    s = hit(s, cloud.id)
    assert length(hand(s, me)) == n + 1
    assert length(tokens(s, me, :treasure)) == 2
  end

  test "Cloud, Planet's Champion: only on your turn, and only equipped" do
    {s, me, them, [cloud, splitter]} = main(["Cloud, Planet's Champion", "Bonesplitter"])
    refute has?(s, cloud, :double_strike)
    s = State.set_attached(s, splitter, cloud)
    assert has?(s, cloud, :double_strike) and has?(s, cloud, :indestructible)
    refute s |> next_turn(them) |> has?(cloud, :double_strike)
    assert me != them
  end

  test "Conformer Shuriken: as many counters as they've more power" do
    for {name, n} <- [{"Serra Angel", 2}, {"Elite Vanguard", 0}] do
      {s, _me, them, [bear, shuriken]} = main(["Grizzly Bears", "Conformer Shuriken"])
      {[theirs], s} = put_all(s, them, [name])
      s = s |> State.set_attached(shuriken, bear) |> awake(bear)
      s = hit(s, bear)
      assert State.permanent(s, theirs).tapped
      assert counters(s, bear, :p1p1) == n
    end
  end

  test "Gogo: another creature till the turn ends, by its own name" do
    {s, _me, _, [gogo, angel]} = main(["Gogo, Mysterious Mime", "Serra Angel"])
    s = to_combat(s, [at_permanent(angel)])
    copy = State.permanent(s, gogo)
    assert size(s, gogo) == {6, 4} and size(s, angel) == {6, 4}
    assert has?(s, gogo, :flying) and has?(s, gogo, :haste) and has?(s, angel, :haste)
    assert Characteristics.name(s, copy) == "Gogo, Mysterious Mime"
    s = to_end(s)
    assert size(s, gogo) == {2, 2} and not has?(s, gogo, :flying)
  end

  test "Kimahri: a copy that keeps copying" do
    {s, me, them, [kimahri]} = main(["Kimahri, Valiant Guardian"])
    {[bear], s} = put_all(s, them, ["Grizzly Bears"])
    s = to_combat(s, [at_permanent(bear)])
    assert State.permanent(s, bear).tapped
    assert size(s, kimahri) == {3, 3} and has?(s, kimahri, :vigilance)
    assert Characteristics.name(s, State.permanent(s, kimahri)) == "Kimahri, Valiant Guardian"
    s = die(s, bear)
    {[angel], s} = put_all(s, them, ["Serra Angel"])
    s = next_turn(s, me)
    s = to_combat(s, [at_permanent(angel)])
    assert size(s, kimahri) == {6, 6} and has?(s, kimahri, :flying)
  end

  test "Krile: a creature card with that spell's mana value, once a turn" do
    {s, me, them, _} = main(["Krile Baldesion"])
    {_, s} = in_graveyard(s, me, "Elite Vanguard")
    {_, s} = in_graveyard(s, me, "Grizzly Bears")
    s = play(s, me, "Shock", [at_player(them)])
    assert hand(s, me) == ["Elite Vanguard"]
    s = play(s, me, "Shock", [at_player(them)])
    assert hand(s, me) == ["Elite Vanguard"]
  end

  test "Locke: a Treasure for a land milled, and one spell of those milled, whoever's" do
    {s, me, them, [locke]} = main(["Locke, Treasure Hunter"])
    s = library(s, me, ["Forest", "Forest", "Forest"])
    s = library(s, them, ["Grizzly Bears", "Forest", "Forest"])
    {_, s} = in_graveyard(s, them, "Serra Angel")
    s = s |> awake(locke) |> hit(locke)
    assert length(tokens(s, me, :treasure)) == 1
    bear = in_yard(s, them, "Grizzly Bears")
    angel = in_yard(s, them, "Serra Angel")
    assert Enum.any?(options(s), &match?({:cast_with, ^bear, _}, &1))
    refute Enum.any?(options(s), &match?({:cast_with, ^angel, _}, &1))
    option = Enum.find(options(s), &match?({:cast_with, ^bear, _}, &1))
    s = s |> act!(option) |> choosing()
    assert [_] = mine(s, me, "Grizzly Bears")
    refute Enum.any?(s.effects, &is_map_key(&1, :milled_cast))
    assert Enum.any?(next_turn(s, me).effects, &is_map_key(&1, :milled_cast)) == false
  end

  test "Lulu: one that attacks you" do
    {s, me, them, _} = main(["Lulu, Stern Guardian"])
    {[bear, _angel], s} = put_all(s, them, ["Grizzly Bears", "Serra Angel"])
    s = s |> awake(bear) |> pass_until(&(&1.active == them and &1.step == :declare_attackers))
    s = attack(s, [bear])
    s = onward(s, &(&1.step == :main2))
    assert counters(s, bear, :stun) == 1
    assert me != them
  end

  test "Maester Seymour: his power in counters, then as many as there are" do
    {s, me, _, [seymour, bear]} = main(["Maester Seymour", "Grizzly Bears"], 6)
    s = with_counters(s, seymour, :p1p1, 2)
    s = to_combat(s, [at_permanent(bear)])
    assert counters(s, bear, :p1p1) == 3
    s = s |> again(me) |> activate(seymour, 0) |> choosing()
    assert counters(s, seymour, :p1p1) == 2 + 5 and State.permanent(s, seymour).monstrous
  end

  test "Magitek Scythe: attached if you like, first strike and a must-be-blocked with it" do
    {s, me, _, [bear]} = main(["Grizzly Bears"])
    s = play(s, me, "Magitek Scythe", [at_permanent(bear)])
    assert has?(s, bear, :first_strike) and has?(s, bear, :must_be_blocked)
    assert size(s, bear) == {4, 3}
    {s, me, _, [bear]} = main(["Grizzly Bears"])
    s = play(s, me, "Magitek Scythe", [at_permanent(bear), :no])
    refute has?(s, bear, :first_strike) or has?(s, bear, :must_be_blocked)
  end

  test "O'aka: a counter of any kind for a card" do
    {s, me, _, [oaka, bear]} = main(["O'aka, Traveling Merchant", "Grizzly Bears"])
    s = s |> awake(oaka) |> again(me)
    refute {:activate, oaka, 0} in options(s)
    s = s |> with_counters(bear, :shield, 1) |> again(me)
    s = s |> activate(oaka, 0, [{:remove_counter, bear}]) |> choosing()
    assert counters(s, bear, :shield) == 0 and length(hand(s, me)) == 1
  end

  test "Observed Stasis: out of combat, and a card for each of their tapped creatures" do
    {s, me, them, _} = main([])
    {[bear, angel], s} = put_all(s, them, ["Grizzly Bears", "Serra Angel"])
    {stasis, s} = give(s, me, "Observed Stasis")
    s = s |> awake(bear) |> awake(angel)
    s = pass_until(s, &(&1.active == them and &1.step == :declare_attackers))
    s = attack(s, [bear])
    s = onward(s, &(&1.step == :declare_blockers))
    s = s |> again(me)
    n = length(hand(s, me))
    s = s |> act!({:cast, stasis}) |> act!(at_permanent(bear)) |> pay() |> choosing()
    assert length(hand(s, me)) == n - 1 + 1
    refute bear in s.attackers
    s = onward(s, &(&1.step == :main2))
    assert life(s, me) == 20
    assert has?(s, bear, :cant_attack)
  end

  test "Shadow: life for what was sacrificed" do
    {s, me, them, [shadow, angel]} = main(["Shadow, Mysterious Assassin", "Serra Angel"])
    s = s |> awake(shadow) |> hit(shadow, [{:sacrifice, angel}])
    assert life(s, them) == 20 - 3 - 5
    assert length(hand(s, me)) == 2
  end

  test "Summon: Good King Mog XII: a copy of a token for each noncreature spell" do
    {s, me, them, _} = main([])
    s = play(s, me, "Summon: Good King Mog XII")
    assert length(tokens(s, me, :moogle)) == 2
    s = next_turn(s, me)
    s = play(s, me, "Shock", [at_player(them)])
    assert length(tokens(s, me, :moogle)) == 3
    s = play(s, me, "Grizzly Bears")
    assert length(tokens(s, me, :moogle)) == 3
  end

  test "Summon: Magus Sisters: a mode at random, nobody asked which" do
    done =
      for seed <- 1..12, uniq: true do
        {s, me, them, _} = main([])
        {[bear], s} = put_all(s, them, ["Grizzly Bears"])
        s = %{s | rng: :rand.seed_s(:exsss, seed)}
        {id, s} = give(s, me, "Summon: Magus Sisters")
        s = s |> again(me) |> cast(id)

        s =
          finish(s, fn d ->
            refute d.kind in [:modes, :trigger_modes]
            Enum.find(d.options, hd(d.options), &(&1 == at_permanent(bear)))
          end)

        cond do
          not on_battlefield?(s, bear) -> :fight
          counters(s, bear, :p1p1) == 3 -> :counters
          counters(s, bear, :shield) == 1 and life(s, me) == 23 -> :shield
        end
      end

    assert Enum.sort(done) == [:counters, :fight, :shield]
  end

  test "Summon: Valefor: their dearest creature, of their choice" do
    {s, me, them, _} = main(["Colossal Dreadmaw"])
    {[bear, angel], s} = put_all(s, them, ["Grizzly Bears", "Serra Angel"])
    s = play(s, me, "Summon: Valefor")
    assert on_battlefield?(s, bear) and not on_battlefield?(s, angel)
    assert "Serra Angel" in hand(s, them)
    assert [_] = mine(s, me, "Colossal Dreadmaw")
  end

  test "The Warring Triad: a creature with eight cards in the graveyard, mana for a player" do
    {s, me, them, [triad]} = main(["The Warring Triad"])
    refute Characteristics.creature?(s, State.permanent(s, triad))
    s = library(s, me, List.duplicate("Forest", 5))
    s = s |> again(me) |> activate(triad, 0, [at_player(me)]) |> choosing()
    assert Enum.sum(Map.values(State.player(s, me).mana)) == 1
    assert Map.get(State.player(s, them).mana, :any, 0) == 0
    s = Enum.reduce(1..7, s, fn _, s -> s |> in_graveyard(me, "Forest") |> elem(1) end)
    assert Characteristics.creature?(s, State.permanent(s, triad))
  end

  test "Wakka: a counter this turn, one for each other creature" do
    {s, _me, them, [wakka, bear]} = main(["Wakka, Devoted Guardian", "Grizzly Bears"])
    {[rock], s} = put_all(s, them, ["Mind Stone"])
    s = s |> awake(wakka) |> hit(wakka, [at_permanent(rock)])
    refute on_battlefield?(s, rock)
    s = to_end(s)
    assert counters(s, bear, :p1p1) == 1 and counters(s, wakka, :p1p1) == 1
    s = to_end(s)
    assert counters(s, bear, :p1p1) == 1
  end

  test "Yuna: two counters for the next creature, and theirs to another as it dies" do
    {s, me, _, [yuna]} = main(["Yuna, Grand Summoner"])
    s = s |> awake(yuna) |> again(me)
    s = act!(s, {:activate, yuna, 4})
    s = play(s, me, "Grizzly Bears")
    [bear] = mine(s, me, "Grizzly Bears")
    assert counters(s, bear.id, :p1p1) == 2
    s = with_counters(s, bear.id, :shield, 1)
    s = s |> die(bear.id) |> again(me) |> choosing([at_permanent(yuna)])
    assert counters(s, yuna, :p1p1) == 3
  end

  # What another player does was done by the player whose number the target had.
  test "End of the Hunt: the opponent targeted exiles one, whichever player that is" do
    for turn <- [:first, :second] do
      {s, first, second, _} = main([])
      {me, them} = if turn == :first, do: {first, second}, else: {second, first}
      s = if turn == :first, do: s, else: s |> rich(me) |> next_turn(me)
      {[angel], s} = put_all(s, them, ["Serra Angel"])
      {[mine], s} = put_all(s, me, ["Colossal Dreadmaw"])
      s = play(s, me, "End of the Hunt", [at_player(them)])
      refute on_battlefield?(s, angel)
      assert on_battlefield?(s, mine)
    end
  end
end
