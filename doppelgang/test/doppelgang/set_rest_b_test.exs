defmodule Doppelgang.SetRestBTest do
  @moduledoc "The last cards of the sets: Marvel Super Heroes, played out."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table
  import Doppelgang.SetPlay

  alias Doppelgang.{Characteristics, State}

  defp library(s, p, names) do
    s = State.update_player(s, p, &%{&1 | library: [], known_top: 0})
    names |> Enum.reverse() |> Enum.reduce(s, fn name, s -> s |> on_top(p, name) |> elem(1) end)
  end

  # On until this kind of thing is asked.
  defp asked(s, kind) do
    d = decision(s)

    cond do
      d.kind == kind -> s
      :pass in d.options -> s |> act!(:pass) |> asked(kind)
      true -> s |> act!(Enum.find([:yes, hd(d.options)], &(&1 in d.options))) |> asked(kind)
    end
  end

  defp kill(s, me, id) do
    {_, s} = State.leave_battlefield(s, State.permanent(s, id), :graveyard)
    s |> Doppelgang.Turn.give_priority(me) |> choosing()
  end

  test "Petrified Hamlet: lands of the name make {C}, and nothing else of theirs works" do
    {s, me, them, _} = ready([], 0)
    {[wastes, hamlet], s} = put_all(s, them, ["Evolving Wilds", "Forest"])
    {card, s} = give(s, me, "Petrified Hamlet")
    s = s |> act!({:play_land, card}) |> choosing([{:choose, "Evolving Wilds"}])

    assert [%{add: %{C: 1}}] =
             for(
               a <- Characteristics.abilities(s, State.permanent(s, wastes)),
               a.kind == :mana,
               do: a
             )

    refute Enum.any?(
             Characteristics.abilities(s, State.permanent(s, hamlet)),
             &(&1.add == %{C: 1})
           )

    s = next_turn(s, them)
    assert [{:activate, ^wastes, i}] = for({:activate, ^wastes, _} = o <- options(s), do: o)
    s = act!(s, {:activate, wastes, i})
    assert State.player(s, them).mana == %{C: 1}
  end

  test "Super-Adaptoid takes on what it hasn't" do
    {s, me, them, [_]} = ready(["Venat, Heart of Hydaelyn"])
    {[dragon], s} = put_all(s, them, ["Serra Angel"])
    s = play(s, me, "Super-Adaptoid", [at_permanent(dragon)])
    id = mine_now(s, me, "Super-Adaptoid").id
    assert size(s, id) == {2, 2}

    assert {counters(s, id, :flying), counters(s, id, :vigilance), counters(s, id, :haste)} ==
             {1, 1, 0}

    assert has?(s, id, :flying)
    s = next_turn(s, me)
    s = hit(s, id, [at_permanent(dragon)])
    assert counters(s, id, :flying) == 1
    assert life(s, them) == 18
  end

  test "Namor: a Merfolk for each blue symbol" do
    {s, me, _, [namor]} = ready(["Namor the Sub-Mariner"], 5)
    assert size(s, namor) == {1, 4}
    s = play(s, me, "Divination")
    assert length(tokens(s, me, :merfolk)) == 1
    s = play(s, me, "Capsize", [:no_buyback, at_permanent(hd(mine(s, me, "Swamp")).id)])
    assert length(tokens(s, me, :merfolk)) == 3
    assert size(s, namor) == {4, 4}
  end

  test "Namor counts symbols of the spell cast, and no creature spells" do
    {s, me, _, [_, _]} = ready(["Namor the Sub-Mariner", "Mind Stone"])
    s = play(s, me, "Merfolk Looter")
    assert length(tokens(s, me, :merfolk)) == 0
    s = play(s, me, "Wind Drake")
    assert length(tokens(s, me, :merfolk)) == 0
    s = play(s, me, "Shock", [])
    assert length(tokens(s, me, :merfolk)) == 0
  end

  test "Heroic Feast: as many creatures as the life gained" do
    {s, me, _, [_, a, b, c]} =
      ready(["Heroic Feast", "Grizzly Bears", "Grizzly Bears", "Grizzly Bears"])

    s = Doppelgang.Events.apply(s, {:gain_life, me, 2})

    s =
      s
      |> Doppelgang.Turn.give_priority(me)
      |> choosing([at_permanent(a), at_permanent(b), :no_target])

    assert Enum.map([a, b, c], &counters(s, &1, :p1p1)) == [1, 1, 0]
  end

  test "Hawkeye: as many arrows as paid for" do
    {s, me, them, [hawkeye]} = ready(["Hawkeye, Master Marksman"])
    {[bear], s} = put_all(s, them, ["Grizzly Bears"])
    s = s |> pass_until(at(1, :declare_attackers)) |> attack([hawkeye])

    s =
      onward(s, &(&1.step == :main2), [
        :yes,
        {:times, 2},
        {:modes, [0, 1]},
        at_permanent(bear),
        at_player(them)
      ])

    assert life(s, them) == 16

    {s, me2, them, [hawkeye]} = ready(["Hawkeye, Master Marksman"])
    s = s |> pass_until(at(1, :declare_attackers)) |> attack([hawkeye])
    s = pass_until(s, &(&1.pending != nil))
    s = act!(s, :yes)
    assert options(s) == [{:times, 3}, {:times, 2}, {:times, 1}]
    assert {me, me2, life(s, them)} == {me, me2, 20}
  end

  test "Ultron copies an artifact, and makes it fight" do
    {s, me, _, [_]} = ready(["Ultron, Artificial Malevolence"])
    s = play(s, me, "Mind Stone")
    assert [token] = for(o <- mine(s, me, "Mind Stone"), o.token, do: o)
    assert size(s, token.id) == {2, 2}
    assert Characteristics.types(s, token) == [:artifact, :creature]
    assert Characteristics.subtypes(s, token) == [:robot, :villain]
    s = play(s, me, "Ornithopter")
    assert [bird] = for(o <- mine(s, me, "Ornithopter"), o.token, do: o)
    assert size(s, bird.id) == {0, 2}
  end

  test "Iron Man trades an artifact for one that costs one more" do
    {s, me, _, [man, stone]} = ready(["Iron Man, Titan of Innovation", "Mind Stone"])
    s = library(s, me, ["Bonesplitter", "Mind Stone", "Juggernaut", "Pristine Talisman"])
    s = hit(s, man, [{:sacrifice, stone}])
    refute on_battlefield?(s, stone)
    assert [%{tapped: true}] = mine(s, me, "Pristine Talisman")
    assert length(tokens(s, me, :treasure)) == 1
  end

  test "Vision Quest: from the graveyard or the library, with X counters, and haste if X is 4" do
    for {x, haste?} <- [{2, false}, {4, true}] do
      {s, me, _, _} = ready()
      s = library(s, me, ["Forest", "Ornithopter"])
      s = play(s, me, "Vision Quest", [{:x, x}])
      [bird] = mine(s, me, "Ornithopter")
      assert size(s, bird.id) == {x, 2 + x}
      assert has?(s, bird.id, :haste) == haste?
    end

    {s, me, _, _} = ready()
    {_, s} = in_graveyard(s, me, "Juggernaut")
    s = library(s, me, ["Forest"])
    s = play(s, me, "Vision Quest", [{:x, 3}])
    assert mine(s, me, "Juggernaut") == []
    s = play(s, me, "Vision Quest", [{:x, 4}])
    assert mine(s, me, "Juggernaut") != []
  end

  test "World War Hulk: a red or green creature for nothing" do
    {s, me, them, _} = ready([], 1)
    s = s |> lands(me, "Forest", 1) |> play(me, "World War Hulk")
    {serra, s} = give(s, me, "Serra Angel")
    {dread, s} = give(s, me, "Colossal Dreadmaw")
    {bolt, s} = give(s, me, "Shock")
    refute Enum.any?(options(s), &match?({:cast_with, ^serra, _}, &1))
    refute Enum.any?(options(s), &match?({:cast_with, ^bolt, _}, &1))
    assert [free] = for({:cast_with, ^dread, _} = o <- options(s), do: o)
    s = s |> act!(free) |> choosing()
    assert [trampler] = mine(s, me, "Colossal Dreadmaw")
    {other, s} = give(s, me, "Colossal Dreadmaw")
    refute Enum.any?(options(s), &match?({:cast_with, ^other, _}, &1))
    s = next_turn(s, me, [at_permanent(trampler.id)])
    assert counters(s, trampler.id, :p1p1) == 3
    s = next_turn(s, me, [at_permanent(trampler.id)])
    assert size(s, trampler.id) == {18, 18}
    assert them != me
  end

  test "Worlds Within Worlds: out with the old" do
    {s, me, them, [bear]} = ready(["Grizzly Bears"])
    {[lions], s} = put_all(s, them, ["Savannah Lions"])
    {_, s} = give(s, me, "Colossal Dreadmaw")
    {_, s} = give(s, me, "Serra Angel")
    {_, s} = give(s, them, "Wind Drake")
    s = play(s, me, "Worlds Within Worlds")
    refute on_battlefield?(s, bear) or on_battlefield?(s, lions)
    assert hand(s, me) == ["Grizzly Bears"]
    assert hand(s, them) == ["Savannah Lions"]
    assert length(mine(s, me, "Colossal Dreadmaw") ++ mine(s, me, "Serra Angel")) == 2
    assert [_] = mine(s, them, "Wind Drake")
    assert exiled(s, me) == ["Worlds Within Worlds"]
  end

  test "Captain America throws his shield, and catches it" do
    {s, me, them, [cap, a, b]} =
      ready(["Captain America, First Avenger", "Loxodon Warhammer", "Bonesplitter"])

    refute Enum.any?(options(s), &match?({:activate, ^cap, _}, &1))
    s = s |> State.set_attached(a, cap) |> State.set_attached(b, cap)
    {[bear, lions], s} = put_all(s, them, ["Grizzly Bears", "Savannah Lions"])
    s = act!(s, {:activate, cap, 0})
    assert options(s) == [{:choose, a}, {:choose, b}]
    s = act!(s, {:choose, a})
    # Three damage: two and one.
    s =
      Enum.reduce(
        [at_permanent(bear), at_permanent(lions), :done, {:divide, 2}],
        s,
        &act!(&2, &1)
      )

    s = s |> pay() |> choosing()
    refute on_battlefield?(s, bear) or on_battlefield?(s, lions)
    assert State.permanent(s, a).attached_to == nil
    assert State.permanent(s, b).attached_to == cap
    s = onward(s, &(&1.step == :declare_attackers), [at_permanent(a)])
    assert State.permanent(s, a).attached_to == cap
    assert me != them
  end

  test "Concerted Effort shares what one has" do
    {s, me, them, [_, angel, bear, wolf]} =
      ready(["Concerted Effort", "Serra Angel", "Grizzly Bears", "Thada Adel, Acquisitor"])

    {[other], s} = put_all(s, them, ["Grizzly Bears"])
    s = onward(s, &(&1.turn == 2 and &1.step == :draw))
    assert has?(s, bear, :flying) and has?(s, bear, :vigilance)
    assert has?(s, angel, {:landwalk, :island})
    refute has?(s, bear, :trample) or has?(s, other, :flying)
    assert wolf && me
  end

  test "The Ruinous Wrecking Crew: up to X modes" do
    {s, me, them, _} = ready()
    {[bear], s} = put_all(s, them, ["Grizzly Bears"])
    {crew, s} = give(s, me, "The Ruinous Wrecking Crew")
    s = act!(s, {:cast, crew})
    s = act!(s, {:x, 2})
    s = asked(s, :choose_modes)
    assert Enum.max(for({:modes, m} <- options(s), do: length(m))) == 2
    s = choosing(s, [{:modes, [1, 3]}, at_player(them)])
    assert life(s, them) == 18
    refute on_battlefield?(s, bear)
    # Its controller sacrificed one too.
    assert mine(s, me, "The Ruinous Wrecking Crew") == []
  end

  test "Ms. Marvel is as strong as the hand is full, as it changes" do
    {s, me, _, [kamala]} = ready(["Ms. Marvel, Kamala Khan"])
    s = Enum.reduce(1..3, s, fn _, s -> s |> give(me, "Forest") |> elem(1) end)
    assert size(s, kamala) == {1, 4}
    s = play(s, me, "Giant Growth", [at_permanent(kamala)])
    assert size(s, kamala) == {4 + 3, 7}
    {_, s} = give(s, me, "Forest")
    assert size(s, kamala) == {5 + 3, 7}
    s = next_turn(s, me)
    assert size(s, kamala) == {1, 4}
  end

  describe "controlling a player (723)" do
    test "Construct a Cosmic Cube: their whole next turn" do
      {s, me, them, [plan]} = ready(["Construct a Cosmic Cube"])
      {_, s} = give(s, them, "Serra Angel")
      s = with_counters(s, plan, :plan, 6)
      s = s |> State.draw(me) |> State.draw(me) |> Doppelgang.Turn.give_priority(me)
      s = choosing(s, [at_player(them)])
      refute on_battlefield?(s, plan)
      assert decision(s).by == nil
      s = pass_until(s, &(&1.active == them and &1.priority == them))
      assert %{player: ^them, by: ^me} = decision(s)
      assert {them, :hand, "Serra Angel"} in s.seen[me]

      # Any agent does nothing with it.
      agent = Doppelgang.Agents.Rules.init(them, [])
      {choice, _} = Doppelgang.Agents.Rules.choose(Doppelgang.view(s, them), decision(s), agent)
      assert choice == :pass
      s = pass_until(s, &(&1.active == me and &1.priority == them))
      assert decision(s).by == nil
    end
  end

  test "Doom Reigns Supreme: spells of theirs for nothing" do
    {s, me, them, [plan]} = ready(["Doom Reigns Supreme"])
    s = library(s, them, ["Serra Angel", "Forest", "Divination", "Shock", "Wind Drake", "Forest"])
    s = with_counters(s, plan, :plan, 4)
    s = play(s, me, "Baron Helmut Zemo", [at_player(them)])
    refute on_battlefield?(s, plan)
    assert {life(s, me), life(s, them) <= 19} == {21, true}
    # Two of the five.
    assert Enum.count(s.events, &match?({:cast, ^me, _, _}, &1)) == 3
    assert length(State.player(s, them).library) == 1
  end

  test "Taskmaster is whoever he chose until the next turn" do
    {s, me, them, [task]} = ready(["Taskmaster, Mercenary Mimic"])
    {[angel], s} = put_all(s, them, ["Serra Angel"])
    {dead, s} = in_graveyard(s, them, "Colossal Dreadmaw")
    s = next_turn(s, them)

    s =
      onward(s, &(&1.active == me and &1.step == :main1 and &1.turn == 3), [at_permanent(angel)])

    o = State.permanent(s, task)
    assert size(s, task) == {4, 4}
    assert has?(s, task, :flying)
    assert Characteristics.name(s, o) == "Taskmaster, Mercenary Mimic"
    assert Characteristics.subtypes(s, o) == [:human, :mercenary, :villain]
    assert :legendary in Characteristics.supertypes(s, o)

    s =
      onward(s, &(&1.active == me and &1.step == :main1 and &1.turn == 5), [
        {:target, {:card, dead}}
      ])

    assert size(s, task) == {6, 6}
    refute has?(s, task, :flying)
    s = onward(s, &(&1.active == them and &1.turn == 6 and &1.step == :main1))
    assert size(s, task) == {6, 6}
    s = onward(s, &(&1.active == me and &1.turn == 7 and &1.step == :upkeep))
    assert size(s, task) == {3, 5}
  end

  test "Secret Invasion: one takes the other's place for as long as it's there" do
    {s, me, them, [bear]} = ready(["Grizzly Bears"])
    {[angel], s} = put_all(s, them, ["Serra Angel"])
    s = play(s, me, "Secret Invasion", [at_permanent(bear), at_permanent(angel)])
    refute on_battlefield?(s, angel)
    assert size(s, bear) == {4, 4}
    assert has?(s, bear, :flying) and has?(s, bear, {:ward, [2]})
    s = kill(s, me, mine_now(s, me, "Secret Invasion").id)
    assert size(s, bear) == {2, 2}
    assert [_] = mine(s, them, "Serra Angel")
  end

  test "Super-Soldier Serum makes a legend, and arms them" do
    {s, me, _, [a, b, axe]} = ready(["Grizzly Bears", "Grizzly Bears", "Bonesplitter"])
    s = play(s, me, "Super-Soldier Serum", [at_permanent(a)])
    o = State.permanent(s, a)
    assert size(s, a) == {4, 4}
    assert :legendary in Characteristics.supertypes(s, o)
    assert :soldier in Characteristics.subtypes(s, o)
    # The legend rule sees it (704.5j).
    s = play(s, me, "Super-Soldier Serum", [at_permanent(b), {:keep, a}])
    assert on_battlefield?(s, a) and not on_battlefield?(s, b)
    s = s |> pass_until(at(1, :declare_attackers)) |> attack([a]) |> choosing([at_permanent(axe)])
    assert State.permanent(s, axe).attached_to == a
  end

  test "Ravenous Tyrannosaurus: what's over goes to the player" do
    {s, me, them, [bear]} = ready(["Grizzly Bears"])
    {[lions], s} = put_all(s, them, ["Grizzly Bears"])
    s = play(s, me, "Ravenous Tyrannosaurus", [{:enter_with, [{:devour, 3, bear}]}])
    [rex] = mine(s, me, "Ravenous Tyrannosaurus")
    assert size(s, rex.id) == {9, 9}
    s = next_turn(s, me)

    s =
      s
      |> pass_until(at(3, :declare_attackers))
      |> attack([rex.id])
      |> choosing([at_permanent(lions)])

    refute on_battlefield?(s, lions)
    assert life(s, them) == 20 - 7
  end

  test "Teferi's Protection: nothing happens to you" do
    {s, me, them, [bear]} = ready(["Grizzly Bears"])
    s = play(s, me, "Teferi's Protection")
    refute on_battlefield?(s, bear)
    assert mine(s, me, "Forest") == []
    assert exiled(s, me) == ["Teferi's Protection"]
    s = Doppelgang.Events.apply(s, {:lose_life, me, 5})
    s = Doppelgang.Events.apply(s, {:gain_life, me, 5})
    assert life(s, me) == 20
    refute State.can_pay_life?(s, me, 1)
    s = s |> rich(them) |> next_turn(them)
    {shock, s} = give(s, them, "Shock")
    s = act!(s, {:cast, shock})
    refute at_player(me) in options(s)
    s = s |> act!(at_player(them)) |> choosing() |> next_turn(me)
    assert on_battlefield?(s, bear)
    assert State.can_pay_life?(s, me, 1)
  end

  test "Baron Helmut Zemo: fifteen black symbols for three spells" do
    {s, me, them, [zemo]} = ready(["Baron Helmut Zemo"])
    s = Enum.reduce(1..4, s, fn _, s -> s |> in_graveyard(me, "Baron Helmut Zemo") |> elem(1) end)
    s = s |> pass_until(at(1, :declare_attackers)) |> attack([zemo])
    refute {:activate, zemo, 0} in options(s)
    s = s |> in_graveyard(me, "Raise Dead") |> elem(1)
    refute {:activate, zemo, 0} in options(s)
    {_, s} = in_graveyard(s, me, "Sign in Blood")
    assert {:activate, zemo, 0} in options(s)
    s = act!(s, {:activate, zemo, 0})
    s = Enum.reduce(1..6, s, fn _, s -> act!(s, Enum.find(options(s), &(&1 != :done))) end)
    s = choosing(s, [at_player(them)])
    # Three copies cast, of any of them; the cards themselves stay exiled.
    assert length(exiled(s, me)) == 6
    assert Enum.count(s.events, &match?({:cast, ^me, _, _}, &1)) == 3
  end

  test "a black spell from the hand has Zemo connive" do
    {s, me, _, [zemo]} = ready(["Baron Helmut Zemo"])
    s = play(s, me, "Liliana's Specter")
    assert counters(s, zemo, :p1p1) in [0, 1]
    assert Enum.any?(s.events, &match?({:discard, ^me, _, _}, &1))
  end

  test "Cosmic Cube: a spell of the top six, no dearer than the strongest attacker is strong" do
    {s, me, them, [_, bear]} = ready(["Cosmic Cube", "Grizzly Bears"])
    s = library(s, me, ["Serra Angel", "Forest", "Shock", "Forest", "Forest", "Forest", "Swamp"])
    s = s |> pass_until(at(1, :declare_attackers)) |> attack([bear])
    s = asked(s, :cast_among)
    assert length(options(s)) == 2
    s = onward(s, &(&1.step == :main2), [at_player(them)])
    assert life(s, them) == 16
    assert length(State.player(s, me).library) == 6
    assert hd(State.player(s, me).library).card.name == "Swamp"
  end
end
