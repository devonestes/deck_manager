defmodule Doppelgang.RuleDownShieldTest do
  # 702.37b: megamorph; 614.9, 615: shields against damage, and damage changed; 508.1, 509.1: what can't or has
  # to attack and block.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}

  alias Doppelgang.{Damage, State}

  defp two, do: table() |> then(fn {s, first, second} -> {rich(s, first, 4), first, second} end)

  # A spell or creature dealing damage now.
  defp deal(s, from, to, n, kind \\ :damage) do
    source = State.permanent(s, from)
    Damage.deal_all(s, for(to <- List.wrap(to), do: {source, to, n}), kind)
  end

  # The first choice named that's there, or the first.
  defp choose(wanted),
    do: fn d -> Enum.find(d.options, hd(d.options), &(&1 in wanted)) end

  defp plays(s, p, name, wanted) do
    {id, s} = give(s, p, name)

    s
    |> cast(id, for({kind, _} = w when kind != :choose <- wanted, do: w))
    |> finish(choose(wanted))
  end

  test "megamorph: turned face up for its cost it has a counter, by an effect it hasn't" do
    {s, first, _} = two()
    {id, s} = give(s, first, "Aven Sunstriker")
    s = s |> cast_with(id, :morph) |> finish()
    [down] = for o <- s.battlefield, o.card.face_down, do: o.id
    up = s |> act!({:turn_face_up, down}) |> finish()
    assert counters(up, down, :p1p1) == 1
    refute State.permanent(up, down).card.face_down
    assert counters(State.turn_face_up(s, first, down), down, :p1p1) == 0
  end

  describe "a shield for the turn" do
    test "prevents the next 1 damage, once" do
      {s, first, second} = two()
      {[healer, bear], s} = put_all(s, first, ["Samite Healer", "Grizzly Bears"])
      {giant, s} = put(s, second, "Hill Giant")

      s =
        s
        |> activate(healer, 0, [{:target, {:permanent, bear}}])
        |> finish(choose([{:permanent, bear}]))

      s = deal(s, giant, {:permanent, bear}, 1)
      assert State.permanent(s, bear).damage == 0
      s = deal(s, giant, {:permanent, bear}, 1)
      assert State.permanent(s, bear).damage == 1
    end

    test "against a red source of their choice only" do
      {s, first, second} = two()
      {circle, s} = put(s, first, "Circle of Protection: Red")
      {[giant, bear], s} = put_all(s, second, ["Hill Giant", "Grizzly Bears"])
      s = activate(s, circle, 0)
      s = pass_until(s, &(decision(&1).kind == :choose_source))
      assert options(s) == [{:choose, giant}]
      s = act!(s, {:choose, giant})
      before = life(s, first)
      s = deal(s, bear, {:player, first}, 2)
      assert life(s, first) == before - 2
      s = deal(s, giant, {:player, first}, 3)
      assert life(s, first) == before - 2
      s = deal(s, giant, {:player, first}, 3)
      assert life(s, first) == before - 5
    end

    test "gains what it prevented as life" do
      {s, first, second} = two()
      {giant, s} = put(s, second, "Hill Giant")
      s = plays(s, first, "Reverse Damage", [{:choose, giant}])
      before = life(s, first)
      s = deal(s, giant, {:player, first}, 3)
      assert life(s, first) == before + 3
    end

    test "puts a counter for each 1 prevented" do
      {s, first, second} = two()
      {bear, s} = put(s, first, "Grizzly Bears")
      {giant, s} = put(s, second, "Hill Giant")
      s = plays(s, first, "Test of Faith", [{:permanent, bear}])
      s = deal(s, giant, {:permanent, bear}, 2)
      assert {counters(s, bear, :p1p1), State.permanent(s, bear).damage} == {2, 0}
      s = deal(s, giant, {:permanent, bear}, 2)
      assert {counters(s, bear, :p1p1), State.permanent(s, bear).damage} == {3, 1}
    end

    test "has it dealt to another creature" do
      {s, first, second} = two()
      {[nomads, bear], s} = put_all(s, first, ["Nomads en-Kor", "Grizzly Bears"])
      {giant, s} = put(s, second, "Hill Giant")

      s =
        s
        |> activate(nomads, 0, [{:target, {:permanent, bear}}])
        |> finish(choose([{:permanent, bear}]))

      s = deal(s, giant, {:permanent, nomads}, 1)
      assert State.permanent(s, nomads).damage == 0
      assert State.permanent(s, bear).damage == 1
    end
  end

  describe "a permanent's shield" do
    test "takes 2 off each red source's damage to its controller" do
      {s, first, second} = two()
      {_, s} = put(s, first, "Sphere of Law")
      {[giant, bear], s} = put_all(s, second, ["Hill Giant", "Grizzly Bears"])
      before = life(s, first)
      s = s |> deal(giant, {:player, first}, 3) |> deal(giant, {:player, first}, 3)
      assert life(s, first) == before - 2
      assert s |> deal(bear, {:player, first}, 2) |> life(first) == before - 4
    end

    test "protects other creatures and makes them larger" do
      {s, first, second} = two()
      {[vigor, bear], s} = put_all(s, first, ["Vigor", "Grizzly Bears"])
      {giant, s} = put(s, second, "Hill Giant")
      s = deal(s, giant, [{:permanent, vigor}, {:permanent, bear}], 3)
      assert State.permanent(s, vigor).damage == 3
      assert {counters(s, bear, :p1p1), State.permanent(s, bear).damage} == {3, 0}
    end

    test "only for noncombat damage, only during their turn, only for Clerics" do
      {s, first, second} = two()
      {giant, s} = put(s, second, "Hill Giant")
      before = life(s, first)
      {_, pure} = put(s, first, "Purity")
      assert pure |> deal(giant, {:player, first}, 3) |> life(first) == before + 3
      assert pure |> deal(giant, {:player, first}, 3, :combat_damage) |> life(first) == before - 3

      {_, safe} = put(s, first, "Personal Sanctuary")
      assert safe |> deal(giant, {:player, first}, 3) |> life(first) == before
      safe = pass_until(safe, &(&1.active == second and &1.priority != nil))
      before = life(safe, first)
      assert safe |> deal(giant, {:player, first}, 3) |> life(first) == before - 3

      {[cleric, bear], s} = put_all(s, first, ["Daunting Defender", "Grizzly Bears"])
      s = deal(s, giant, [{:permanent, cleric}, {:permanent, bear}], 1)
      assert {State.permanent(s, cleric).damage, State.permanent(s, bear).damage} == {0, 1}
    end
  end

  test "damage of a spell is doubled, or 1 less; a creature's isn't" do
    for {name, bolt} <- [{"Fire Servant", 6}, {"Benevolent Unicorn", 2}] do
      {s, first, second} = two()
      {_, s} = put(s, first, name)
      {giant, s} = put(s, first, "Hill Giant")
      before = life(s, second)
      assert s |> deal(giant, {:player, second}, 3) |> life(second) == before - 3
      s = plays(s, first, "Lightning Bolt", [{:player, second}])
      assert life(s, second) == before - bolt
    end
  end

  test "the damage can't be prevented" do
    {s, first, second} = two()
    {[vigor, lion], s} = put_all(s, second, ["Vigor", "Savannah Lions"])
    s = plays(s, first, "Combust", [{:permanent, lion}])
    refute on_battlefield?(s, lion)
    assert on_battlefield?(s, vigor)
  end

  describe "attacking and blocking" do
    test "only if the defending player controls an Island" do
      {s, first, second} = table()
      {_, s} = put(s, first, "Island")
      {serpent, s} = put(s, first, "Sea Serpent")
      {bear, s} = put(s, first, "Grizzly Bears")
      attackers = fn s -> for {:attack, id} <- options(to_attacks(s)), do: id end
      assert attackers.(s) == [bear]
      {_, s} = put(s, second, "Island")
      assert Enum.sort(attackers.(s)) == Enum.sort([serpent, bear])
    end

    test "who can block what" do
      {s, first, second} = table()

      {[riders, outcast, bear], s} =
        put_all(s, first, ["Elven Riders", "Changeling Outcast", "Grizzly Bears"])

      {[wall, giant, flier], s} =
        put_all(s, second, ["Wall of Omens", "Hill Giant", "Wind Drake"])

      o = &State.permanent(s, &1)
      can? = fn s, b, a -> Doppelgang.Combat.can_block?(s, o.(b), o.(a)) end
      assert for(b <- [wall, giant, flier], do: can?.(s, b, riders)) == [true, false, true]
      refute can?.(s, giant, outcast)
      refute can?.(s, outcast, giant)
      assert can?.(s, flier, bear)
      {_, s} = put(s, first, "Bower Passage")
      refute can?.(s, flier, bear)
    end

    test "what's enchanted, not any other enchanted creature" do
      {s, first, second} = table()
      {[bear, lion], s} = put_all(s, second, ["Grizzly Bears", "Savannah Lions"])
      {_, s} = put(s, first, "Vow of Flight", attached_to: bear)
      {_, s} = put(s, first, "Defang", attached_to: lion)
      s = pass_until(s, &(&1.turn == 2 and &1.step == :declare_attackers))
      assert options(s) -- [:done] == [{:attack, lion}]
      before = life(s, first)
      s = s |> deal(lion, {:player, first}, 2) |> deal(bear, {:player, first}, 2)
      assert life(s, first) == before - 2
    end

    test "a creature has to block it" do
      {s, first, second} = table()
      s = rich(s, first, 4)
      {elephant, s} = put(s, first, "Rampant Elephant")
      {giant, s} = put(s, second, "Hill Giant")
      s = pass_until(s, &(&1.turn == 3 and &1.step == :draw and &1.priority == first))
      s = s |> activate(elephant, 0, [{:target, {:permanent, giant}}]) |> finish()
      s = s |> to_attacks() |> attack([elephant])
      assert options(s) == [{:block, giant, elephant}]
    end

    test "the defending player discards a card" do
      {s, first, second} = table()
      {official, s} = put(s, first, "Corrupt Official")
      {_, s} = put(s, second, "Hill Giant")
      s = s |> to_attacks() |> attack([official])
      n = length(hand(s, second))
      [{:block, b, a} | _] = options(s)
      s = s |> block([{b, a}]) |> resolve()
      assert length(hand(s, second)) == n - 1
    end
  end

  test "the next X damage, and so much for each creature" do
    {s, first, second} = two()

    {[censer, bear, lion], s} =
      put_all(s, first, ["Samite Censer-Bearer", "Grizzly Bears", "Savannah Lions"])

    {giant, s} = put(s, second, "Hill Giant")
    before = life(s, first)
    {id, s} = give(s, first, "Festival of the Guildpact")
    s = s |> cast_choosing(id, [{:x, 2}]) |> finish()
    assert s |> deal(giant, {:player, first}, 3) |> life(first) == before - 1

    s = s |> activate(censer, 0) |> finish()
    s = deal(s, giant, [{:permanent, bear}, {:permanent, lion}], 1)
    assert {State.permanent(s, bear).damage, State.permanent(s, lion).damage} == {0, 0}
    # A creature that regenerates has a shield of another kind (701.15).
    assert %{} =
             State.add_effect(s, bear, %{shield: :regenerate})
             |> deal(giant, {:permanent, bear}, 1)
  end

  describe "abilities others may activate" do
    test "any player, or only the opponents of its controller" do
      {s, first, second} = two()
      {hydra, s} = put(s, second, "Feral Hydra", counters: %{p1p1: 1})
      {bear, s} = put(s, second, "Grizzly Bears")
      {vortex, s} = put(s, second, "Detention Vortex", attached_to: bear)
      assert {:activate, hydra, 0} in options(s)
      assert {:activate, vortex, 0} in options(s)
      s = s |> activate(hydra, 0) |> finish()
      assert counters(s, hydra, :p1p1) == 2
      s = s |> activate(vortex, 0) |> finish()
      refute on_battlefield?(s, vortex)

      {vortex, s} = put(s, first, "Detention Vortex", attached_to: bear)
      refute {:activate, vortex, 0} in options(s)
    end
  end

  test "cast only during combat before blockers are declared" do
    {s, first, _} = two()
    {_, s} = put(s, first, "Grizzly Bears")

    casts? = fn s ->
      {id, s} = give(s, first, "Panic")
      Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 1) == id))
    end

    for {step, can?} <- [main1: false, beginning_of_combat: true, main2: false] do
      s = pass_until(s, &(&1.turn == 3 and &1.step == step and &1.priority == first))
      assert casts?.(s) == can?
    end
  end

  describe "in combat" do
    test "unblocked, it draws a card and assigns no damage; blocked, nothing" do
      {s, first, second} = table()
      {snake, s} = put(s, first, "Ophidian")
      {bear, s} = put(s, second, "Grizzly Bears")
      s = s |> to_attacks() |> attack([snake])
      {before, cards} = {life(s, second), length(hand(s, first))}
      open = s |> block([]) |> finish_all()
      assert {life(open, second), length(hand(open, first))} == {before, cards + 1}
      shut = s |> block([{bear, snake}]) |> finish_all()
      assert length(hand(shut, first)) == cards
    end

    test "damage as though it weren't blocked, if they like" do
      {s, first, second} = table()
      {elemental, s} = put(s, first, "Thorn Elemental")
      {bear, s} = put(s, second, "Grizzly Bears")
      s = s |> to_attacks() |> attack([elemental]) |> block([{bear, elemental}])
      splits = Doppelgang.Combat.assignments(s, State.permanent(s, elemental))
      assert [[{{:player, second}, 7}], [{bear, 7}]] == splits
    end

    test "every creature able to blocks the enchanted one, once; one blocks several" do
      {s, first, second} = table()
      {[lured, other], s} = put_all(s, first, ["Grizzly Bears", "Hill Giant"])
      {_, s} = put(s, first, "Lure", attached_to: lured)
      {crusher, s} = put(s, second, "Ironfist Crusher")
      s = s |> to_attacks() |> attack([lured, other])
      assert options(s) == [{:block, crusher, lured}]
      s = act!(s, {:block, crusher, lured})
      assert {:block, crusher, other} in options(s)
    end

    test "landwalk of a kind of land, and of a token" do
      {s, first, second} = table()
      {_, s} = put(s, first, "Coral Barrier")
      {[dryad, assassin], s} = put_all(s, first, ["Dryad Sophisticate", "Merfolk Assassin"])
      {giant, s} = put(s, second, "Hill Giant")

      blocks? =
        &Doppelgang.Combat.can_block?(&1, State.permanent(&1, giant), State.permanent(&1, dryad))

      {_, s} = put(s, second, "Forest")
      assert blocks?.(s)
      {_, s} = put(s, second, "Maze of Ith")
      refute blocks?.(s)
      refute Enum.any?(options(s), &match?({:activate, ^assassin, _}, &1))

      {barrier, s} = give(rich(s, first), first, "Coral Barrier")
      s = s |> cast(barrier) |> finish()
      [squid] = for o <- s.battlefield, o.card.name == "Squid", do: o.id
      assert has?(s, squid, {:landwalk, :island})
      assert {:activate, assassin, 0} in options(s)
    end
  end

  # To the end of combat.
  defp finish_all(s) do
    s = pass_until(s, &(&1.step in [:end_of_combat, :main2] or :yes in options(&1)))
    if :yes in options(s), do: s |> act!(:yes) |> finish_all(), else: s
  end
end
