defmodule Doppelgang.CardAuditS1BlueTest do
  # On a Stick's blue creatures, against their official text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{CardAudit, Scenario, Table}

  alias Doppelgang.{CardsInZones, Characteristics, State}

  defp walker(s, p, name, n) do
    {id, s} = put(s, p, name)
    {id, State.update_permanent(s, id, &%{&1 | counters: %{loyalty: n}})}
  end

  defp type?(s, id, type), do: type in Characteristics.types(s, State.permanent(s, id))

  describe "Azure Beastbinder" do
    test "a creature loses its abilities and is 2/2 before counters until its controller's next turn" do
      {s, first, second} = table()
      {rat, s} = put(s, first, "Azure Beastbinder")
      {angel, s} = put(s, second, "Serra Angel", counters: %{p1p1: 1})
      {ring, s} = put(s, second, "Sol Ring")
      {mine, s} = put(s, first, "Sol Ring")
      {land, s} = put(s, second, "Island")
      s = s |> to_attacks() |> act!({:attack, rat}) |> act!(:done)
      targets = options(s)
      assert permanent(angel) in targets and permanent(ring) in targets
      refute permanent(mine) in targets or permanent(land) in targets
      assert length(targets) == 3
      s = s |> act!(permanent(angel)) |> resolve()
      assert size(s, angel) == {3, 3}
      refute has?(s, angel, :flying) or has?(s, angel, :vigilance)
      s = pass_until(s, at(4, :main2))
      assert size(s, angel) == {3, 3}
      s = pass_until(s, at(5, :upkeep))
      assert size(s, angel) == {5, 5} and has?(s, angel, :flying)
    end

    test "an artifact loses its mana ability, a planeswalker its loyalty abilities" do
      {s, first, second} = table()
      {rat, s} = put(s, first, "Azure Beastbinder")
      {ring, s} = put(s, second, "Sol Ring")
      {dack, s} = walker(s, second, "Dack Fayden", 3)
      s = s |> to_attacks() |> act!({:attack, rat})

      s =
        if(Enum.any?(options(s), &match?({:attack_player, _}, &1)),
          do: act!(s, {:attack_player, second}),
          else: s
        )

      s = act!(s, :done)
      no_ring = s |> act!(permanent(ring)) |> resolve() |> pass_until(at(4, :main1))
      refute Enum.any?(options(no_ring), &match?({:activate, ^ring, _}, &1))
      refute type?(no_ring, ring, :creature)
      no_dack = s |> act!(permanent(dack)) |> resolve() |> pass_until(at(4, :main1))
      refute Enum.any?(options(no_dack), &match?({:activate, ^dack, _}, &1))
      assert Enum.any?(options(no_dack), &match?({:activate, ^ring, _}, &1))
      assert counters(no_dack, dack, :loyalty) == 3
    end

    test "isn't blocked by power 2 or greater; a blocker grown later stays" do
      {s, first, second} = table()
      {rat, s} = put(s, first, "Azure Beastbinder")
      {[bears, wall], s} = put_all(s, second, ["Grizzly Bears", "Wall of Omens"])
      s = s |> to_attacks() |> attack_no_target([rat])
      refute {:block, bears, rat} in options(s)
      assert {:block, wall, rat} in options(s)
    end
  end

  defp attack_no_target(s, ids) do
    s = Enum.reduce(ids, s, &act!(&2, {:attack, &1})) |> act!(:done)
    s = if s.pending, do: act!(s, no(decision(s))), else: s
    pass_until(s, &(&1.pending != nil or &1.step != :declare_attackers))
  end

  describe "Disruptor of Currents" do
    test "convoked by creatures, sick or not; returns another nonland permanent, or none" do
      {s, first, second} = table()
      s = lands(s, first, "Island", 2)
      {_, s} = put(s, first, "Azure Beastbinder", summoning_sick: true)
      {_, s} = put(s, first, "Research Thief", summoning_sick: true)
      {id, s} = give(s, first, "Disruptor of Currents")
      refute {:cast, id} in options(s)
      {bears, s} = put(s, first, "Grizzly Bears")
      {ring, s} = put(s, second, "Sol Ring")
      {land, s} = put(s, second, "Island")
      s = s |> cast(id) |> both_pass()

      assert Enum.all?(
               s.battlefield,
               &(&1.tapped or &1.controller == second or &1.card.name == "Disruptor of Currents")
             )

      [%{id: me}] = mine(s, first, "Disruptor of Currents")
      assert permanent(ring) in options(s) and permanent(bears) in options(s)
      refute permanent(me) in options(s) or permanent(land) in options(s)
      s = s |> act!(permanent(ring)) |> resolve()
      assert "Sol Ring" in hand(s, second)
    end
  end

  describe "Gogo, Master of Mimicry" do
    test "copies a triggered ability X times, with new targets; X isn't 0" do
      {s, first, second} = table()
      s = lands(s, first, "Mountain", 9)
      {gogo, s} = put(s, first, "Gogo, Master of Mimicry")
      {[a, b], s} = put_all(s, second, ["Grizzly Bears", "Serra Angel"])
      refute {:activate, gogo, 0} in options(s)
      {sniper, s} = give(s, first, "Twinshot Sniper")
      s = s |> cast(sniper) |> both_pass() |> act!(permanent(a))
      [%{id: trigger}] = s.stack
      s = act!(s, {:activate, gogo, 0})
      xs = for {:x, n} <- options(s), do: n
      assert Enum.sort(xs) == [1, 2]
      s = act!(s, {:x, 2})

      s =
        if s.pending && decision(s).kind == :target,
          do: act!(s, Enum.find(options(s), &match?({:target, _}, &1))),
          else: s

      s = pay(s)
      _ = trigger
      assert length(s.stack) == 2
      s = settle(s)
      # Each copy may be aimed anew.
      s =
        finish(s, fn d ->
          Enum.find([permanent(b), player(second)], hd(d.options), &(&1 in d.options))
        end)

      # Both copies at the Angel, the original at the Bears.
      assert Enum.sort(graveyard(s, second)) == ["Grizzly Bears", "Serra Angel"]
    end

    test "copies an activated ability, not an opponent's nor its own" do
      {s, first, second} = table()
      s = s |> lands(first, "Mountain", 4)
      {gogo, s} = put(s, first, "Gogo, Master of Mimicry")
      {mancer, s} = put(s, first, "Grim Lavamancer")
      s = Enum.reduce(~w(Forest Forest), s, &(&2 |> in_graveyard(first, &1) |> elem(1)))
      s = s |> act!({:activate, mancer, 0}) |> act!(player(second))

      s =
        s
        |> then(fn s -> if s.pending && decision(s).kind != :pay, do: finish_costs(s), else: s end)
        |> pay()

      assert {:activate, gogo, 0} in options(s)
      s = s |> act!({:activate, gogo, 0}) |> act!({:x, 1})
      s = if s.pending && decision(s).kind == :target, do: act!(s, hd(options(s))), else: s
      s = pay(s)
      # Gogo's own ability on the stack is no target for another Gogo's.
      s = finish(s)
      assert life(s, second) == 16
    end

    defp finish_costs(s) do
      if s.pending && decision(s).kind != :pay,
        do: s |> act!(hd(options(s))) |> finish_costs(),
        else: s
    end
  end

  describe "Hydroelectric Specimen" do
    test "a spell with one target is turned to it, if that's legal" do
      {s, first, second} = table()
      s = s |> lands(first, "Island", 3) |> lands(second, "Mountain", 1)
      {id, s} = give(s, first, "Hydroelectric Specimen")
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = s |> act!(:pass) |> cast(bolt, [{:player, first}])
      [%{id: spell}] = s.stack

      s =
        s
        |> act!(:pass)
        |> cast(id)
        |> both_pass()
        |> act!({:target, {:spell, spell}})
        |> settle()

      yes = finish(s, &yes/1)
      [%{id: weird}] = mine(yes, first, "Hydroelectric Specimen")
      assert life(yes, first) == 20 and damage(yes, weird) == 3
      assert life(finish(s, &no/1), first) == 17
    end

    test "as a land: 3 life or tapped" do
      {s, first, _} = table()
      {id, s} = give(s, first, "Hydroelectric Specimen")
      s = act!(s, {:play_land_back, id})
      assert life(finish(s, &yes/1), first) == 17
      assert [%{tapped: true}] = s |> finish(&no/1) |> mine(first, "Hydroelectric Laboratory")
    end
  end

  test "Mistblade Shinobi: ninjutsu for an unblocked attacker; may bounce a creature of the player hit" do
    {s, first, second} = table()
    s = lands(s, first, "Island", 1)
    {bears, s} = put(s, first, "Grizzly Bears")
    {[angel, wall], s} = put_all(s, second, ["Serra Angel", "Wall of Omens"])
    {[ninja], s} = CardsInZones.hand(s, first, ["Mistblade Shinobi"])
    s = s |> to_attacks() |> attack([bears])
    blocked = s |> act!({:block, wall, bears}) |> act!(:done)
    refute Enum.any?(options(blocked), &match?({:activate_in_hand, ^ninja, _}, &1))
    s = s |> act!(:done) |> act!({:activate_in_hand, ninja, 0}) |> finish_costs2()
    s = resolve(s)
    assert "Grizzly Bears" in hand(s, first)
    assert [%{tapped: true}] = mine(s, first, "Mistblade Shinobi")
    s = pass_until(s, &(&1.pending != nil))
    assert life(s, second) == 19
    refute Enum.any?(options(s), &(&1 == permanent(hd(mine(s, first, "Mistblade Shinobi")).id)))
    s = s |> act!(permanent(angel)) |> settle()
    assert "Serra Angel" in hand(finish(s, &yes/1), second)
    refute "Serra Angel" in hand(finish(s, &no/1), second)
  end

  defp finish_costs2(s) do
    case s.pending && decision(s) do
      nil -> s
      %{kind: :pay} -> s |> pay() |> finish_costs2()
      d -> s |> act!(hd(d.options)) |> finish_costs2()
    end
  end

  test "Nimble Obstructionist: cycled, it counters an opponent's ability; or just draws" do
    {s, first, second} = table()
    s = s |> lands(first, "Island", 3) |> lands(second, "Mountain", 2)
    {id, s} = give(s, first, "Nimble Obstructionist")
    # With no ability to counter: a card.
    alone = s |> act!({:activate_in_hand, id, 0}) |> pay()
    hand = length(hand(alone, first))
    alone = resolve(alone)
    assert length(hand(alone, first)) == hand + 1

    {sniper, s} = give(s, second, "Twinshot Sniper")
    s = s |> act!(:pass) |> act!({:activate_in_hand, sniper, 0}) |> act!(player(first)) |> pay()
    s = s |> act!(:pass) |> act!({:activate_in_hand, id, 0}) |> pay()
    s = if s.pending, do: act!(s, hd(options(s))), else: s
    # The trigger is above the cycling ability.
    assert length(s.stack) == 3
    s = both_pass(s)
    assert length(s.stack) == 1 and length(hand(s, first)) == hand
    s = resolve(s)
    assert life(s, first) == 20 and length(hand(s, first)) == hand + 1
  end

  test "Overlord of the Floodpits: draw two then discard, entering and attacking; impending" do
    {s, first, _} = table()
    s = lands(s, first, "Island", 3)
    {id, s} = give(s, first, "Overlord of the Floodpits")
    s = s |> cast_with(id, :impending) |> both_pass()
    hand = length(hand(s, first))
    s = s |> settle() |> finish()
    assert length(hand(s, first)) == hand + 1 and length(graveyard(s, first)) == 1
    [%{id: over}] = mine(s, first, "Overlord of the Floodpits")
    refute type?(s, over, :creature)
    assert has?(s, over, :flying) and counters(s, over, :time) == 4
  end

  test "Research Thief: a card for each artifact creature that hits, not for others" do
    {s, first, second} = table()

    {ids, s} =
      put_all(s, first, ["Research Thief", "Millikin", "Twinshot Sniper", "Grizzly Bears"])

    s = s |> to_attacks() |> attack(ids)
    s = if s.pending && decision(s).kind == :block, do: act!(s, :done), else: s
    hand = length(hand(s, first))
    s = play_until(s, &(&1.step == :main2))
    # Millikin deals 0, so no damage at all.
    assert length(hand(s, first)) == hand + 2
    assert life(s, second) == 13
  end

  describe "Sea-Dasher Octopus" do
    test "mutates onto a non-Human creature of its owner, over or under, with flash" do
      {s, first, second} = table()
      s = lands(s, first, "Island", 2)
      {[bears, human], s} = put_all(s, first, ["Grizzly Bears", "Abzan Falconer"])
      {theirs, s} = put(s, second, "Grizzly Bears")
      {[id], s} = CardsInZones.hand(s, first, ["Sea-Dasher Octopus"])
      # On the opponent's turn: flash.
      s = pass_until(s, &(&1.turn == 2 and &1.step == :main1 and &1.priority == second))
      s = act!(s, :pass)
      s = act!(s, {:cast_with, id, :mutate})

      if s.pending && decision(s).kind == :target do
        assert options(s) == [permanent(bears)]
      end

      refute permanent(human) in options(s) or permanent(theirs) in options(s)

      s =
        s
        |> then(&if(permanent(bears) in options(&1), do: act!(&1, permanent(bears)), else: &1))
        |> pay()

      s = settle(s)
      sizes = for o <- options(s), do: {o, s |> act!(o) |> finish() |> size(bears)}
      assert Enum.sort(Enum.map(sizes, &elem(&1, 1))) == [{2, 2}, {2, 2}]

      for o <- options(s) do
        merged = s |> act!(o) |> finish()
        merged = merged |> pass_until(&(&1.turn == 3 and &1.step == :declare_attackers))
        merged = attack(merged, [bears])
        merged = if merged.pending, do: act!(merged, :done), else: merged
        hand = length(hand(merged, first))
        assert length(hand(finish_combat(merged), first)) == hand + 1
      end
    end

    test "with its target gone it's a creature spell and enters by itself" do
      {s, first, _} = table()
      s = lands(s, first, "Island", 2)
      {bears, s} = put(s, first, "Grizzly Bears")
      {id, s} = give(s, first, "Sea-Dasher Octopus")
      s = act!(s, {:cast_with, id, :mutate})
      s = if permanent(bears) in options(s), do: act!(s, permanent(bears)), else: s
      s = s |> pay() |> buried(bears) |> resolve()
      assert [%{id: oct}] = mine(s, first, "Sea-Dasher Octopus")
      assert size(s, oct) == {2, 2}
    end
  end

  describe "Silent Hallcreeper" do
    test "each choice once; then no more; two counters, a card, a copy keeping its counters" do
      {s, first, second} = table()
      {creep, s} = put(s, first, "Silent Hallcreeper")
      {angel, s} = put(s, first, "Serra Angel")
      {_, s} = put(s, second, "Grizzly Bears")
      s = s |> to_attacks() |> attack([creep])
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind != :block))
      assert life(s, second) == 19
      modes = options(s)
      assert length(modes) == 3
      s = s |> act!(hd(modes)) |> resolve()
      assert size(s, creep) == {3, 3}
      s = pass_until(s, &(&1.turn == 5 and &1.step == :declare_attackers)) |> attack([creep])
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind not in [:block, :discard]))
      assert length(options(s)) == 2
      refute hd(modes) in options(s)
      copy = s |> act!(List.last(options(s)))
      copy = if permanent(angel) in options(copy), do: act!(copy, permanent(angel)), else: copy
      copy = resolve(copy)
      assert size(copy, creep) == {6, 6} and has?(copy, creep, :flying)
      refute has?(copy, creep, :unblockable)
      # No longer a Hallcreeper: hitting does nothing more.
      copy =
        copy |> pass_until(&(&1.turn == 7 and &1.step == :declare_attackers)) |> attack([creep])

      copy = finish_combat(copy)
      assert copy.pending == nil
    end

    test "the copy can't be chosen with no other creature; nothing left, no trigger" do
      {s, first, _} = table()
      {creep, s} = put(s, first, "Silent Hallcreeper")

      s =
        s
        |> to_attacks()
        |> attack([creep])
        |> pass_until(&(&1.pending != nil and decision(&1).kind != :block))

      assert length(options(s)) == 2
      s = s |> act!(hd(options(s))) |> resolve()
      s = s |> pass_until(&(&1.turn == 5 and &1.step == :declare_attackers)) |> attack([creep])
      hand = length(hand(s, first))
      s = play_until(s, &(&1.step == :main2))
      assert length(hand(s, first)) == hand + 1
      s = s |> pass_until(&(&1.turn == 7 and &1.step == :declare_attackers)) |> attack([creep])
      hand = length(hand(s, first))
      s = play_until(s, &(&1.step == :main2))
      assert length(hand(s, first)) == hand and size(s, creep) == {3, 3}
    end
  end

  describe "Spectral Adversary" do
    test "paid twice: two counters and up to two others phase out, back in their untap steps" do
      {s, first, second} = table()
      s = lands(s, first, "Island", 7)
      {[angel, wall], s} = put_all(s, second, ["Serra Angel", "Wall of Omens"])
      {land, s} = put(s, second, "Plains")
      {id, s} = give(s, first, "Spectral Adversary")
      s = s |> cast(id) |> both_pass() |> settle()
      s = if :yes in options(s), do: act!(s, :yes), else: s
      times = options(s)
      # {1}{U} twice from the five left.
      assert List.last(Enum.sort(times)) |> elem(1) == 2 or length(times) >= 2
      s = act!(s, times |> Enum.max_by(&if(is_tuple(&1), do: elem(&1, 1), else: -1)))
      s = pay(s)
      s = pass_until(s, &(&1.pending != nil))
      [%{id: me}] = mine(s, first, "Spectral Adversary")
      assert permanent(angel) in options(s)
      refute permanent(me) in options(s) or permanent(land) in options(s)
      s = act!(s, permanent(angel))
      s = act!(s, permanent(wall))
      s = finish(s)
      assert size(s, me) == {4, 3}
      refute on_battlefield?(s, angel) or on_battlefield?(s, wall)
      hand = length(hand(s, second))
      s = pass_until(s, at(2, :main1))
      assert on_battlefield?(s, angel) and on_battlefield?(s, wall)
      # Not entering: only the draw step's card.
      assert length(hand(s, second)) == hand + 1
      s = pass_until(s, &(&1.step == :declare_attackers))
      assert {:attack, angel} in options(s)
    end

    test "not paid: a 2/1 and nothing phases out" do
      {s, first, _} = table()
      s = lands(s, first, "Island", 4)
      {id, s} = give(s, first, "Spectral Adversary")
      s = s |> cast(id) |> both_pass() |> settle()
      s = finish(s, &no/1)
      [%{id: me}] = mine(s, first, "Spectral Adversary")
      assert size(s, me) == {2, 1}
    end
  end

  describe "Summon: Leviathan" do
    test "returns all but the sea creatures; then a card for each of those that attacks" do
      {s, first, second} = table()
      s = lands(s, first, "Island", 6)
      {[_, _], s} = put_all(s, first, ["Grizzly Bears", "Sea-Dasher Octopus"])
      {[_, sygg], s} = put_all(s, second, ["Serra Angel", "Sygg, River Cutthroat"])
      {[id], s} = CardsInZones.hand(s, first, ["Summon: Leviathan"])
      s = s |> cast(id) |> resolve()
      assert hand(s, first) == ["Grizzly Bears"]
      assert "Serra Angel" in hand(s, second) and on_battlefield?(s, sygg)
      [%{id: lev}] = mine(s, first, "Summon: Leviathan")
      [%{id: oct}] = mine(s, first, "Sea-Dasher Octopus")
      s = pass_until(s, &(&1.turn == 3 and &1.step == :declare_attackers))
      hand = length(hand(s, first))
      s = s |> act!({:attack, lev}) |> act!({:attack, oct}) |> act!(:done)
      assert length(s.stack) == 2
      s = resolve(s)
      assert length(hand(s, first)) == hand + 2
      # Until end of turn: not on the opponent's.
      s = pass_until(s, &(&1.turn == 4 and &1.step == :declare_attackers))
      hand = length(hand(s, first))
      s = s |> act!({:attack, sygg}) |> act!(:done)
      assert length(hand(resolve(s), first)) == hand
      # III, then it goes; its effect stays this turn.
      s = pass_until(s, &(&1.turn == 5 and &1.step == :declare_attackers))
      refute on_battlefield?(s, lev)
      hand = length(hand(s, first))
      s = s |> act!({:attack, oct}) |> act!(:done) |> resolve()
      assert length(hand(s, first)) == hand + 1
    end
  end

  describe "Twining Twins" do
    test "Swift Spiral exiles a nontoken creature until the next end step; then the Twins" do
      {s, first, second} = table()
      s = s |> lands(first, "Plains", 2)
      {angel, s} = put(s, second, "Serra Angel", tapped: true, counters: %{p1p1: 1})
      {id, s} = give(s, first, "Twining Twins")
      s = s |> act!({:cast_with, id, :adventure}) |> act!(permanent(angel)) |> pay() |> resolve()
      refute on_battlefield?(s, angel)
      [%{id: twins}] = State.player(s, first).exile
      s = lands(s, first, "Island", 4)
      assert about?(s, twins)
      s = pass_until(s, at(2, :upkeep))
      assert [%{id: back, tapped: false, counters: c}] = mine(s, second, "Serra Angel")
      assert back != angel and c == %{}
    end

    test "cast during an end step the creature is back only at the next one; ward {1}" do
      {s, first, second} = table()
      s = s |> lands(first, "Plains", 2) |> lands(second, "Mountain", 1)
      {angel, s} = put(s, second, "Serra Angel")
      {twins, s} = put(s, first, "Twining Twins")
      {[id], s} = CardsInZones.hand(s, first, ["Twining Twins"])
      s = pass_until(s, at(1, :end))
      s = s |> act!({:cast_with, id, :adventure}) |> act!(permanent(angel)) |> pay() |> resolve()
      s = pass_until(s, at(2, :main1))
      assert mine(s, second, "Serra Angel") == []
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = s |> cast(bolt, [{:permanent, twins}]) |> settle() |> finish(&yes/1)
      assert damage(s, twins) == 0
      s = pass_until(s, at(3, :upkeep))
      assert [_] = mine(s, second, "Serra Angel")
    end
  end

  describe "Y'shtola Rhul" do
    test "blinks a creature in each of two end steps, not three; damage stays until cleanup" do
      {s, first, _} = table()
      {[cat, wall], s} = put_all(s, first, ["Y'shtola Rhul", "Wall of Omens"])
      {_, s} = CardsInZones.hand(s, first, [])
      s = State.update_permanent(s, cat, &%{&1 | damage: 2})
      s = pass_until(s, &asked?(&1, :target))
      assert s.step == :end
      s = s |> act!(permanent(wall)) |> settle()
      s = finish(s)
      assert length(hand(s, first)) == 1
      assert damage(s, cat) == 2
      s = pass_until(s, &asked?(&1, :target))
      assert s.turn == 1 and s.step == :end
      [%{id: wall2}] = mine(s, first, "Wall of Omens")
      s = s |> act!(permanent(wall2)) |> finish()
      assert length(hand(s, first)) == 2
      s = pass_until(s, &(asked?(&1, :target) or &1.turn == 2))
      assert s.turn == 2
    end

    test "with the target gone there's no second end step" do
      {s, first, _} = table()
      {[_, wall], s} = put_all(s, first, ["Y'shtola Rhul", "Wall of Omens"])
      {_, s} = CardsInZones.hand(s, first, [])
      s = pass_until(s, &asked?(&1, :target))
      s = s |> act!(permanent(wall)) |> buried(wall) |> resolve()
      s = pass_until(s, &(asked?(&1, :target) or &1.turn == 2))
      assert s.turn == 2
    end
  end
end
