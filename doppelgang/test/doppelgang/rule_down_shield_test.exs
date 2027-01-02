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

  test "morph for a cost besides mana, without the stack" do
    for {name, card} <- [
          {"Gathan Raiders", "Grizzly Bears"},
          {"Putrid Raptor", "Walking Corpse"},
          {"Dragon's Eye Savants", "Wind Drake"}
        ] do
      {s, first, _} = two()
      {id, s} = give(s, first, name)
      s = s |> cast_with(id, :morph) |> finish()
      s = State.update_player(s, first, &%{&1 | hand: []})
      [down] = for o <- s.battlefield, o.card.face_down, do: o.id
      refute {:turn_face_up, down} in options(s)
      {_, s} = give(s, first, card)
      s = act!(s, {:turn_face_up, down})
      s = if decision(s).kind == :priority, do: s, else: act!(s, hd(options(s)))
      assert %{card: %{name: ^name}} = State.permanent(s, down)
      refute Enum.any?(s.stack, &match?(%{ability: %{face_up: true}}, &1))

      assert hand(s, first) ==
               if(name in ["Gathan Raiders", "Putrid Raptor"], do: [], else: [card])
    end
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

  test "no more than twice each turn" do
    {s, first, _} = two()
    {bats, s} = put(s, first, "Vampire Bats")
    s = s |> activate(bats, 0) |> finish() |> activate(bats, 0) |> finish()
    assert size(s, bats) == {2, 1}
    refute {:activate, bats, 0} in options(s)
  end

  test "any player may take it; if no one does, it happens" do
    for {answers, cards, lost} <- [
          {[:no, :no], 3, {0, 0}},
          {[:no, :yes], 0, {0, 5}},
          {[:yes], 0, {5, 0}}
        ] do
      {s, first, second} = two()
      {id, s} = give(s, first, "Browbeat")
      before = {length(hand(s, first)) - 1, life(s, first), life(s, second)}
      s = cast(s, id, [{:player, first}])
      s = pass_until(s, &(:yes in options(&1)))
      s = Enum.reduce(answers, s, &act!(&2, &1)) |> finish()
      {n, mine, theirs} = before

      assert {length(hand(s, first)) - n, mine - life(s, first), theirs - life(s, second)} ==
               {cards, elem(lost, 0), elem(lost, 1)}
    end
  end

  test "turned face down, and up again; one without flying can't attack; islandwalk is no use" do
    {s, first, second} = two()

    {[wall, bear, drake], s} =
      put_all(s, first, ["Wall of Deceit", "Grizzly Bears", "Wind Drake"])

    s = s |> activate(wall, 0) |> finish()
    assert {2, 2} == size(s, wall)
    assert {:turn_face_up, wall} in options(s)

    {_, s} = put(s, second, "Moat")
    attackers = for {:attack, id} <- options(to_attacks(s)), do: id
    assert drake in attackers and bear not in attackers

    {walker, s} = put(s, first, "Shore Snapper")
    s = State.add_effect(s, walker, %{keywords: [{:landwalk, :island}]})
    {_, s} = put(s, second, "Island")
    {giant, s} = put(s, second, "Hill Giant")

    blocks? =
      &Doppelgang.Combat.can_block?(&1, State.permanent(&1, giant), State.permanent(&1, walker))

    refute blocks?.(s)
    {_, s} = put(s, first, "Undertow")
    assert blocks?.(s)
  end

  describe "a shield" do
    test "divided among several" do
      {s, first, second} = two()
      {bear, s} = put(s, first, "Grizzly Bears")
      {giant, s} = put(s, second, "Hill Giant")
      {id, s} = give(s, first, "Remedy")

      s =
        cast_choosing(s, id, [
          {:target, {:permanent, bear}},
          {:target, {:player, first}},
          :done,
          {:divide, 2}
        ])

      s = finish(s)
      before = life(s, first)
      s = deal(s, giant, [{:permanent, bear}, {:player, first}], 3)
      assert {State.permanent(s, bear).damage, before - life(s, first)} == {1, 0}
      assert s |> deal(giant, {:player, first}, 3) |> life(first) == before - 3
    end

    test "about the colour chosen, for its opponent's spells back at them" do
      {s, first, second} = two()
      {judgment, s} = put(s, second, "Harsh Judgment")
      s = State.update_permanent(s, judgment, &%{&1 | colour: :R})
      {mine, theirs} = {life(s, first), life(s, second)}
      s = plays(s, first, "Lightning Bolt", [{:player, second}])
      assert {mine - life(s, first), theirs - life(s, second)} == {3, 0}
    end

    test "until their next turn" do
      {s, first, second} = two()
      {giant, s} = put(s, second, "Hill Giant")
      {kiora, s} = put(s, first, "Kiora, the Crashing Wave", counters: %{loyalty: 2})
      s = s |> activate(kiora, 0, [{:target, {:permanent, giant}}]) |> finish()
      before = life(s, first)
      s = pass_until(s, &(&1.active == second and &1.step == :main1 and &1.priority != nil))
      assert s |> deal(giant, {:player, first}, 3) |> life(first) == before
      s = pass_until(s, &(&1.active == first and &1.step == :draw and &1.priority != nil))
      assert s |> deal(giant, {:player, first}, 3) |> life(first) == before - 3
    end

    test "gives life only for a black source's damage; half of it" do
      for {name, change} <- [{"Bog Imp", 1}, {"Grizzly Bears", 0}] do
        {s, first, second} = two()
        {source, s} = put(s, second, name)
        s = plays(s, first, "Shadowbane", [{:choose, source}])
        before = life(s, first)
        assert s |> deal(source, {:player, first}, 1) |> life(first) == before + change
      end

      {s, first, second} = two()
      {_, s} = put(s, first, "Gisela, Blade of Goldnight")
      {giant, s} = put(s, second, "Hill Giant")
      before = life(s, first)
      assert s |> deal(giant, {:player, first}, 3) |> life(first) == before - 1
    end
  end

  test "what's prevented done with otherwise; excess damage; life left at 1; face-down spells for less" do
    {s, first, second} = two()
    {giant, s} = put(s, second, "Hill Giant")
    {_, milled} = put(s, first, "Angel of Suffering")
    n = length(State.player(milled, first).library)
    milled = deal(milled, giant, {:player, first}, 3)

    assert {life(milled, first), length(State.player(milled, first).library)} ==
             {life(s, first), n - 6}

    {_, elementals} = put(s, first, "Hostility")
    elementals = plays(elementals, first, "Lightning Bolt", [{:player, second}])
    assert length(mine(elementals, first, "Elemental Shaman")) == 3
    assert life(elementals, second) == life(s, second)

    before = life(s, second)
    s = plays(s, first, "Flame Spill", [{:permanent, giant}])
    refute on_battlefield?(s, giant)
    assert life(s, second) == before - 1

    {ali, s} = put(s, second, "Ali from Cairo")
    {bear, s} = put(s, first, "Grizzly Bears")
    assert s |> deal(bear, {:player, second}, 50) |> life(second) == 1
    assert on_battlefield?(s, ali)

    {s, first, _} = table()
    {_, s} = put(lands(s, first, "Swamp", 2), first, "Dream Chisel")
    {id, s} = give(s, first, "Gathan Raiders")
    s = s |> cast_with(id, :morph) |> finish()
    assert Enum.any?(s.battlefield, & &1.card.face_down)

    # The first each turn for {3} less, not the second.
    {s, first, _} = table()
    {_, s} = put(s, first, "Kadena, Slinking Sorcerer")
    {id, s} = give(s, first, "Gathan Raiders")
    s = s |> cast_with(id, :morph) |> finish()
    assert Enum.any?(s.battlefield, & &1.card.face_down)
    {id, s} = give(s, first, "Gathan Raiders")
    refute {:cast_with, id, :morph} in options(s)
  end

  test "to pay at the next upkeep, or lose; at the upkeep of the enchanted land's controller" do
    for {n, result} <- [{5, nil}, {4, :lost}] do
      {s, first, second} = table()
      s = lands(s, first, "Island", n)
      {_, s} = put(s, second, "Grizzly Bears")
      {ship, s} = put(s, second, "Forest")
      {_, s} = put(s, first, "Cursed Land", attached_to: ship)
      {bolt, s} = give(rich(s, second), second, "Lightning Bolt")
      s = pass_until(s, &(&1.priority == second))
      s = cast(s, bolt, [{:player, first}])
      s = pass_until(s, &(&1.priority == first))
      {pact, s} = give(s, first, "Pact of Negation")
      [%{id: spell}] = s.stack
      s = s |> cast(pact, [{:spell, spell}]) |> finish()
      before = {life(s, first), life(s, second)}
      s = pass_until(s, &(&1.result != nil or :yes in options(&1) or &1.turn == 4))
      assert {life(s, first), life(s, second)} == {elem(before, 0), elem(before, 1) - 1}

      if result == nil do
        s = s |> act!(:yes) |> pay() |> pass_until(&(&1.step == :draw or &1.result != nil))
        assert s.result == nil
      else
        assert s.result != nil
      end
    end
  end

  describe "what a spell or ability is about" do
    test "a planeswalker's controller's creatures" do
      {s, first, second} = two()
      {[bear, mine], s} = put_all(s, second, ["Grizzly Bears", "Hill Giant"])
      {own, s} = put(s, first, "Grizzly Bears")
      {kiora, s} = put(s, second, "Kiora, the Crashing Wave", counters: %{loyalty: 2})
      s = plays(s, first, "Flame Wave", [{:permanent, kiora}])

      assert for(id <- [bear, mine, kiora, own], do: on_battlefield?(s, id)) == [
               false,
               false,
               false,
               true
             ]
    end

    test "creatures that share a colour with the target" do
      {s, first, second} = two()

      {[bear, elf, lion], s} =
        put_all(s, second, ["Grizzly Bears", "Llanowar Elves", "Savannah Lions"])

      s = plays(s, first, "Cleansing Beam", [{:permanent, bear}])
      assert for(id <- [bear, elf, lion], do: on_battlefield?(s, id)) == [false, false, true]
    end

    test "creatures blocking it" do
      {s, first, second} = table()
      {goblin, s} = put(s, first, "Battle-Scarred Goblin")
      {[elf, lion], s} = put_all(s, second, ["Llanowar Elves", "Savannah Lions"])
      s = s |> to_attacks() |> attack([goblin]) |> block([{elf, goblin}]) |> resolve()
      assert for(id <- [elf, lion], do: on_battlefield?(s, id)) == [false, true]
    end

    test "what a creature sacrificed to pay for it was blocking; its own toughness" do
      {s, first, second} = table()
      {lion, s} = put(s, first, "Savannah Lions")
      {[wall, dinosaur], s} = put_all(s, second, ["Tinder Wall", "Steadfast Armasaur"])
      s = rich(s, second)
      s = s |> to_attacks() |> attack([lion]) |> block([{wall, lion}, {dinosaur, lion}])
      s = pass_until(s, &(&1.priority == second))
      shot = s |> activate(wall, 1, [{:target, {:permanent, lion}}]) |> finish()
      refute on_battlefield?(shot, lion)
      s = State.update_permanent(s, lion, &%{&1 | counters: %{p1p1: 3}})
      s = s |> activate(dinosaur, 0, [{:target, {:permanent, lion}}]) |> finish()
      assert State.permanent(s, lion).damage == 3
    end

    test "becomes the target of an Aura spell only; creature spells can't be countered" do
      {s, first, second} = two()
      {druid, s} = put(s, first, "Fugitive Druid")
      n = length(hand(s, first))
      s = plays(s, first, "Giant Growth", [{:permanent, druid}])
      assert length(hand(s, first)) == n
      s = plays(s, first, "Defang", [{:permanent, druid}])
      assert length(hand(s, first)) == n + 1

      {_, s} = put(s, second, "Gaea's Herald")
      {bear, s} = give(s, first, "Grizzly Bears")
      s = s |> cast(bear) |> then(&pass_until(rich(&1, second), fn s -> s.priority == second end))
      {stop, s} = give(s, second, "Counterspell")
      [%{id: spell} | _] = s.stack
      s = s |> cast(stop, [{:spell, spell}]) |> finish()
      assert mine(s, first, "Grizzly Bears") != []
    end

    test "can't be the target of black spells" do
      {s, first, second} = two()
      {strider, s} = put(s, second, "Karplusan Strider")
      {_, s} = put(s, second, "Grizzly Bears")

      targets = fn s, name ->
        {id, s} = give(s, first, name)
        s = act!(s, {:cast, id})
        for {:target, {:permanent, id}} <- options(s), do: id
      end

      assert strider in targets.(s, "Lightning Bolt")
      refute strider in targets.(s, "Unsummon")
      {revenge, s} = put(s, second, "Gaea's Revenge")
      refute revenge in targets.(s, "Lightning Bolt")
      assert revenge in targets.(s, "Giant Growth")
    end
  end

  # To the end of combat.
  defp finish_all(s) do
    s = pass_until(s, &(&1.step in [:end_of_combat, :main2] or :yes in options(&1)))
    if :yes in options(s), do: s |> act!(:yes) |> finish_all(), else: s
  end
end
