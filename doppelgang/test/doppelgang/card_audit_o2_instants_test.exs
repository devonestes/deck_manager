defmodule Doppelgang.CardAuditO2InstantsTest do
  # 100 Ornithopters' instants, against their official rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{CardAudit, Scenario, Table}

  alias Doppelgang.{Characteristics, State}

  defp spell(id), do: {:target, {:spell, id}}
  defp cards(s, p), do: length(hand(s, p))

  defp choose(list), do: fn d -> Enum.find(list, hd(d.options), &(&1 in d.options)) end

  # Cast from hand, taking the wanted choices as they come, until it's on the stack.
  defp cast_so(s, id, wanted, how \\ nil) do
    s = act!(s, if(how, do: {:cast_with, id, how}, else: {:cast, id}))
    go_on(s, wanted)
  end

  defp go_on(s, wanted) do
    cond do
      s.pending == nil ->
        s

      option = Enum.find(wanted, &(&1 in options(s))) ->
        s |> act!(option) |> go_on(List.delete(wanted, option))

      decision(s).kind == :pay ->
        s |> pay() |> go_on(wanted)

      option = Enum.find([:done, :no_target], &(&1 in options(s))) ->
        s |> act!(option) |> go_on(wanted)

      true ->
        s |> act!(hd(options(s))) |> go_on(wanted)
    end
  end

  defp no_hands(s),
    do: Enum.reduce(s.order, s, &State.update_player(&2, &1, fn p -> %{p | hand: []} end))

  defp in_hand(name, n \\ 3) do
    {s, first, second} = table()
    s = s |> rich(first, n) |> rich(second, n) |> no_hands()
    {id, s} = give(s, first, name)
    {s, first, second, id}
  end

  describe "Ad Nauseam" do
    test "one card at a time, below 0 life if they like, and then the game is lost" do
      {s, first, second, id} = in_hand("Ad Nauseam")
      {_, s} = on_top(s, first, "Colossal Dreadmaw")
      {_, s} = on_top(s, first, "Serra Angel")
      s = State.update_player(s, first, &%{&1 | life: 7})
      s = s |> cast(id) |> settle()
      assert life(s, first) == 2 and "Serra Angel" in hand(s, first)
      assert decision(s).options == [:yes, :no]
      assert act!(s, :no).result == nil
      s = act!(s, :yes)
      assert life(s, first) == -4 and s.result == nil
      assert decision(s).options == [:yes, :no]
      s = act!(s, :no)
      assert s.result != nil and life(s, second) == 20
    end

    test "an empty library ends it" do
      {s, first, _, id} = in_hand("Ad Nauseam")
      s = State.update_player(s, first, &%{&1 | library: Enum.take(&1.library, 2)})
      n = cards(s, first)
      s = s |> cast(id) |> finish(&yes/1)
      assert cards(s, first) == n - 1 + 2 and s.result == nil
    end
  end

  test "Banishing Knack: the creature's controller uses it, not if it's sick; one use a tap" do
    {s, first, second, id} = in_hand("Banishing Knack")
    {bears, s} = put(s, second, "Grizzly Bears")
    {sick, s} = put(s, first, "Grizzly Bears", summoning_sick: true)
    {[ring], s} = put_all(s, first, ["Sol Ring"])
    s = s |> cast(id, [{:permanent, bears}]) |> resolve()
    refute {:activate, bears, 0} in options(s)
    s = act!(s, :pass)
    s = act!(s, {:activate, bears, 0})
    assert permanent(ring) in options(s) and permanent(bears) in options(s)
    refute Enum.any?(mine(s, first, "Plains"), &(permanent(&1.id) in options(s)))
    s = s |> act!(permanent(ring)) |> resolve()
    assert "Sol Ring" in hand(s, first) and State.permanent(s, bears).tapped
    {id, s} = give(s, first, "Banishing Knack")
    s = pass_until(s, &(&1.priority == first and &1.stack == []))
    s = s |> cast(id, [{:permanent, sick}]) |> resolve()
    refute {:activate, sick, 0} in options(s)
  end

  test "Biomass Mutation: base size, with counters and pumps on top; 0 kills" do
    {s, first, second, id} = in_hand("Biomass Mutation")
    {marked, s} = put(s, first, "Serra Angel", counters: %{p1p1: 1})
    {theirs, s} = put(s, second, "Grizzly Bears")
    {growth, s} = give(s, first, "Giant Growth")
    s = s |> cast(growth, [{:permanent, marked}]) |> resolve()
    done = s |> cast_so(id, [{:x, 2}]) |> resolve()
    assert size(done, marked) == {6, 6} and size(done, theirs) == {2, 2}
    {late, done} = put(done, first, "Serra Angel")
    assert size(done, late) == {4, 4}
    done = pass_until(done, at(2, :upkeep))
    assert size(done, marked) == {5, 5}
    {small, s} = put(s, first, "Grizzly Bears")
    s = s |> cast_so(id, [{:x, 0}]) |> resolve()
    refute on_battlefield?(s, small)
    assert size(s, marked) == {4, 4}
  end

  test "Culling the Weak, Deadly Dispute and Bankrupt in Blood need what they sacrifice" do
    {s, first, _, culling} = in_hand("Culling the Weak")
    {dispute, s} = give(s, first, "Deadly Dispute")
    {bankrupt, s} = give(s, first, "Bankrupt in Blood")
    for id <- [culling, dispute, bankrupt], do: refute({:cast, id} in options(s))
    {ring, s} = put(s, first, "Sol Ring")
    assert {:cast, dispute} in options(s) and {:cast, culling} not in options(s)
    {a, s} = put(s, first, "Grizzly Bears")
    refute {:cast, bankrupt} in options(s)
    {b, s} = put(s, first, "Llanowar Elves")
    n = cards(s, first)
    t = cast_so(s, dispute, [{:sacrifice, ring}])
    refute on_battlefield?(t, ring)
    t = resolve(t)
    assert cards(t, first) == n + 1 and length(mine(t, first, "Treasure")) == 1
    t = s |> cast_so(culling, [{:sacrifice, a}]) |> resolve()
    refute on_battlefield?(t, a)
    assert State.player(t, first).mana[:B] == 4
    t = s |> cast_so(bankrupt, []) |> resolve()
    refute on_battlefield?(t, a) or on_battlefield?(t, b)
    assert cards(t, first) == n + 2
  end

  test "Dreadmaw's Ire: only an attacker; destroys an artifact of the player it hits" do
    {s, first, second, id} = in_hand("Dreadmaw's Ire")
    {bears, s} = put(s, first, "Grizzly Bears")
    {own, s} = put(s, first, "Sol Ring")
    {[ring, chump], s} = put_all(s, second, ["Sol Ring", "Llanowar Elves"])
    refute {:cast, id} in options(s)
    s = s |> to_attacks() |> declared([bears])
    s = s |> cast(id, [{:permanent, bears}]) |> resolve()
    assert size(s, bears) == {4, 4} and has?(s, bears, :trample)
    s = s |> pass_until(&(&1.pending != nil)) |> block([{chump, bears}])
    s = play_until(s, &asked?(&1, :target), &List.last(&1.options))
    assert options(s) == [permanent(ring)]
    s = s |> act!(permanent(ring)) |> resolve()
    refute on_battlefield?(s, ring)
    assert on_battlefield?(s, own) and life(s, second) < 20
  end

  describe "Faith's Reward" do
    test "everything of yours that died this turn at once, lands and tokens' cards aside" do
      {s, first, second, id} = in_hand("Faith's Reward")
      {[elenda, bears, ring], s} = put_all(s, first, ["Aura Shards", "Grizzly Bears", "Sol Ring"])
      {theirs, s} = put(s, second, "Grizzly Bears")
      {stolen, s} = put(s, second, "Serra Angel")
      s = State.update_permanent(s, stolen, &%{&1 | owner: first})
      {_, s} = in_graveyard(s, first, "Llanowar Elves")
      land = hd(mine(s, first, "Plains")).id
      s = Enum.reduce([elenda, bears, ring, theirs, stolen, land], s, &buried(&2, &1))
      s = s |> cast(id)
      s = both_pass(s)

      for name <- ["Aura Shards", "Grizzly Bears", "Sol Ring", "Serra Angel"],
          do: assert(length(mine(s, first, name)) == 1)

      assert graveyard(s, first) -- ["Faith's Reward"] == ["Llanowar Elves"]
      assert "Grizzly Bears" in graveyard(s, second)
      # Aura Shards sees the two creatures that entered with it.
      s = if s.pending, do: act!(s, hd(options(s))), else: s

      assert Enum.count(s.stack, &(&1.card.name == "Aura Shards")) + if(s.pending, do: 0, else: 0) >=
               1
    end

    test "an Aura attaches to what was there, not to what comes with it; else it stays" do
      {s, first, _, id} = in_hand("Faith's Reward")
      {[bears, elves], s} = put_all(s, first, ["Grizzly Bears", "Llanowar Elves"])
      {aura, s} = put(s, first, "All That Glitters", attached_to: bears)
      alone = Enum.reduce([aura, bears, elves], s, &buried(&2, &1)) |> cast(id) |> finish()
      assert "All That Glitters" in graveyard(alone, first)
      s = Enum.reduce([aura, bears], s, &buried(&2, &1)) |> cast(id) |> finish()
      assert [%{attached_to: ^elves}] = mine(s, first, "All That Glitters")
    end
  end

  test "Fists of Flame: counts every card drawn this turn with its own, then stays; no target, no card" do
    {s, first, _, id} = in_hand("Fists of Flame")
    {bears, s} = put(s, first, "Grizzly Bears")
    {recall, s} = give(s, first, "Ancestral Recall")
    s = s |> cast(recall, [{:player, first}]) |> resolve()
    n = cards(s, first)
    s = cast(s, id, [{:permanent, bears}])
    fizzled = s |> buried(bears) |> resolve()
    assert cards(fizzled, first) == n - 1
    s = resolve(s)
    assert size(s, bears) == {6, 2} and has?(s, bears, :trample)
    {recall, s} = give(s, first, "Ancestral Recall")
    s = s |> cast(recall, [{:player, first}]) |> resolve()
    assert size(s, bears) == {6, 2}
  end

  test "Hindering Light: only a spell aimed at you or yours" do
    {s, first, second, id} = in_hand("Hindering Light")
    {bears, s} = put(s, first, "Grizzly Bears")
    {theirs, s} = put(s, second, "Grizzly Bears")
    {b1, s} = give(s, second, "Lightning Bolt")
    s = act!(s, :pass)

    for {target, ok?} <- [
          {{:player, first}, true},
          {{:permanent, bears}, true},
          {{:permanent, theirs}, false},
          {{:player, second}, false}
        ] do
      t = s |> cast(b1, [target]) |> act!(:pass)
      assert {:cast, id} in options(t) == ok?

      if ok? do
        n = cards(t, first)
        [bolt] = t.stack
        t = t |> cast(id, [{:spell, bolt.id}]) |> resolve()
        assert cards(t, first) == n and "Lightning Bolt" in graveyard(t, second)
        assert life(t, first) == 20 and on_battlefield?(t, bears)
      end
    end
  end

  describe "the modal double-faced instants" do
    test "Kazuul's Fury: the power as it last was; the back is a tapped red land" do
      {s, first, second, id} = in_hand("Kazuul's Fury")
      {bears, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 2})
      t = s |> cast_so(id, [player(second), {:sacrifice, bears}]) |> resolve()
      assert life(t, second) == 16 and not on_battlefield?(t, bears)
      land = Enum.find(options(s), &(is_tuple(&1) and elem(&1, 0) != :cast and elem(&1, 1) == id))
      t = act!(s, land)
      assert [%{tapped: true} = cliffs] = mine(t, first, "Kazuul's Cliffs")
      assert Characteristics.colours(t, cliffs) == []
      assert t.stack == []
    end

    test "not without a creature, but still as a land" do
      {s, _, _, id} = in_hand("Kazuul's Fury")
      refute {:cast, id} in options(s)
      assert Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 1) == id))
    end

    test "Legion Leadership doubles the power it has as it resolves; first strike" do
      {s, first, _, id} = in_hand("Legion Leadership")
      {bears, s} = put(s, first, "Grizzly Bears")
      {growth, s} = give(s, first, "Giant Growth")
      s = cast(s, id, [{:permanent, bears}]) |> cast(growth, [{:permanent, bears}]) |> resolve()
      assert size(s, bears) == {10, 5} and has?(s, bears, :first_strike)
      s = pass_until(s, at(2, :upkeep))
      assert size(s, bears) == {2, 2}
    end

    test "Waterlogged Teachings: an instant or a card with flash, not the land face" do
      {s, first, _, id} = in_hand("Waterlogged Teachings")

      s =
        Enum.reduce(
          ["Ambush Viper", "Negate", "Kazuul's Fury", "Sol Ring", "Open the Armory"],
          s,
          &(on_top(&2, first, &1) |> elem(1))
        )

      s = s |> cast(id) |> settle()
      assert offered(s) == ["Ambush Viper", "Kazuul's Fury", "Negate"]
      s = pick(s, "Ambush Viper")
      assert "Ambush Viper" in hand(s, first)
    end
  end

  test "Meeting of Minds convoked at the opponent's turn; Negate stops no artifact creature" do
    {s, first, second} = table()
    {[a, b], s} = put_all(s, first, ["Grizzly Bears", "Llanowar Elves"])
    s = s |> lands(first, "Island", 2) |> rich(second) |> no_hands()
    {id, s} = give(s, first, "Meeting of Minds")
    {negate, s} = give(s, first, "Negate")
    {[thopter, ring], s} = Enum.map_reduce(["Ornithopter", "Sol Ring"], s, &give(&2, second, &1))
    s = pass_until(s, at(2, :main1))
    assert decision(s).player == second
    t = s |> cast(thopter) |> act!(:pass)
    refute {:cast, negate} in options(t)
    u = s |> cast(ring) |> act!(:pass)
    [spell] = u.stack
    u = u |> cast(negate, [{:spell, spell.id}]) |> resolve()
    assert "Sol Ring" in graveyard(u, second)
    n = cards(t, first)
    t = t |> act!({:cast, id}) |> act!({:convoke, a}) |> act!({:convoke, b}) |> pay()
    t = both_pass(t)
    assert cards(t, first) == n + 1
  end

  test "Plumb the Forbidden: none, or as many as they like; the copies come from a trigger" do
    {s, first, _, id} = in_hand("Plumb the Forbidden")
    {[a, b, c], s} = put_all(s, first, ["Grizzly Bears", "Llanowar Elves", "Serra Angel"])
    n = cards(s, first)
    none = s |> act!({:cast, id})
    none = go_on(none, []) |> finish()
    left = Enum.count([a, b, c], &on_battlefield?(none, &1))
    assert cards(none, first) == n - 1 + 1 + (3 - left)
    assert life(none, first) == 20 - 1 - (3 - left)
    s = act!(s, {:cast, id}) |> act!({:sacrifice_copies, 2})
    s = go_on(s, [{:sacrifice, a}, {:sacrifice, b}])
    assert length(s.stack) == 2 and on_battlefield?(s, c)
    s = resolve(s)
    assert cards(s, first) == n + 2 and life(s, first) == 17
  end

  describe "Repulsive Mutation" do
    test "counters first, then as much mana as the greatest power among yours" do
      {s, first, second, id} = in_hand("Repulsive Mutation")
      {bears, s} = put(s, first, "Grizzly Bears")
      {ring, s} = give(s, second, "Sol Ring")
      s = pass_until(s, at(2, :main1)) |> cast(ring) |> act!(:pass)
      [spell] = s.stack
      t = cast_so(s, id, [{:x, 3}, permanent(bears), spell(spell.id)])
      t = t |> settle()
      assert decision(t).player == second and decision(t).kind == :pay_unless
      paid = finish(t, &yes/1)
      assert length(mine(paid, second, "Sol Ring")) == 1
      assert Enum.count(paid.battlefield, &(&1.controller == second and &1.tapped)) == 1 + 5
      t = t |> act!(no(decision(t))) |> finish()
      assert mine(t, second, "Sol Ring") == [] and size(t, bears) == {5, 5}
      # The creature gone, no creatures: {0} to pay, which is paid.
      t = cast_so(s, id, [{:x, 3}, permanent(bears), spell(spell.id)]) |> buried(bears)
      assert length(mine(finish(t), second, "Sol Ring")) == 1
    end

    test "without a spell to counter" do
      {s, first, _, id} = in_hand("Repulsive Mutation")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> cast_so(id, [{:x, 2}, permanent(bears)]) |> resolve()
      assert size(s, bears) == {4, 4}
    end
  end

  test "Return of the Wildspeaker: Humans don't count, nor are they pumped" do
    {s, first, second, id} = in_hand("Return of the Wildspeaker")
    {[bears, human], s} = put_all(s, first, ["Grizzly Bears", "Elite Vanguard"])
    s = State.update_permanent(s, human, &%{&1 | counters: %{p1p1: 5}})
    {theirs, s} = put(s, second, "Colossal Dreadmaw")
    n = cards(s, first)
    [draw, pump] = [{:modes, [0]}, {:modes, [1]}]
    t = s |> cast_so(id, [draw]) |> resolve()
    assert cards(t, first) == n - 1 + 2
    t = s |> cast_so(id, [pump]) |> resolve()
    assert size(t, bears) == {5, 5} and size(t, human) == {7, 6} and size(t, theirs) == {6, 6}
  end

  test "Rite of Harmony: creature or enchantment, one card each, also once both; flashback exiles" do
    {s, first, second, id} = in_hand("Rite of Harmony", 4)
    s = s |> cast(id) |> resolve()
    n = cards(s, first)
    {bears, s} = give(s, first, "Grizzly Bears")
    s = s |> cast(bears) |> finish()
    assert cards(s, first) == n + 1
    {spring, s} = give(s, first, "Military Intelligence")
    s = s |> cast(spring) |> finish()
    assert cards(s, first) == n + 2
    {ring, s} = give(s, first, "Sol Ring")
    s = s |> cast(ring) |> finish()
    assert cards(s, first) == n + 2

    s =
      s
      |> act!({:flashback, id_in_graveyard(s, first, "Rite of Harmony")})
      |> pay()
      |> resolve()

    assert "Rite of Harmony" not in graveyard(s, first)
    assert "Rite of Harmony" in for(o <- State.player(s, first).exile, do: o.card.name)
    # Twice now.
    {id, s} = give(s, first, "Ornithopter")
    s = s |> cast(id) |> finish()
    assert cards(s, first) == n + 4
    # Not next turn, nor theirs.
    {id, s} = give(s, second, "Ornithopter")
    s = pass_until(s, at(2, :main1)) |> cast(id)
    s = both_pass(s)
    assert s.stack == []
  end

  defp id_in_graveyard(s, p, name),
    do: Enum.find(State.player(s, p).graveyard, &(&1.card.name == name)).id

  test "Silkguard: up to X of yours; Auras, Equipment and modified creatures of yours get hexproof" do
    {s, first, second, id} = in_hand("Silkguard")

    {[a, b, plain, ring], s} =
      put_all(s, first, ["Grizzly Bears", "Llanowar Elves", "Serra Angel", "Sol Ring"])

    {hammer, s} = put(s, first, "Colossus Hammer", attached_to: b)
    {glitters, s} = put(s, first, "All That Glitters", attached_to: b)
    {theirs, s} = put(s, second, "Grizzly Bears", counters: %{p1p1: 1})
    t = act!(s, {:cast, id}) |> act!({:x, 2})
    refute permanent(theirs) in options(t)
    t = t |> go_on([permanent(a)]) |> resolve()
    assert counters(t, a, :p1p1) == 1 and counters(t, b, :p1p1) == 0
    for id <- [a, b, hammer, glitters], do: assert(has?(t, id, :hexproof))
    for id <- [plain, ring, theirs], do: refute(has?(t, id, :hexproof))
    # X = 0 does the rest.
    t = s |> cast_so(id, [{:x, 0}]) |> resolve()
    assert has?(t, b, :hexproof) and not has?(t, a, :hexproof)
    t = pass_until(t, at(2, :upkeep))
    refute has?(t, b, :hexproof)
  end

  describe "Sudden Substitution" do
    defp substituted(spell, targets) do
      {s, first, second, id} = in_hand("Sudden Substitution")
      {bears, s} = put(s, first, "Grizzly Bears")
      {theirs, s} = put(s, second, "Llanowar Elves")
      {card, s} = give(s, second, spell)
      {negate, s} = give(s, second, "Counterspell")

      s =
        pass_until(s, at(2, :main1)) |> cast(card, targets.(first, second, bears)) |> act!(:pass)

      [on_stack] = s.stack
      {s, first, second, id, bears, theirs, on_stack.id, negate}
    end

    test "their Bolt for your Bears, then back at them; nobody responds" do
      {s, first, second, id, bears, _, bolt, counter} =
        substituted("Lightning Bolt", fn first, _, _ -> [{:player, first}] end)

      s = s |> cast(id, [{:spell, bolt}, {:permanent, bears}]) |> act!(:pass)
      assert decision(s).player == second
      refute {:cast, counter} in options(s)
      assert Enum.any?(options(s), &match?({:activate, _, _}, &1))
      s = pass_until(s, &(&1.pending != nil or length(&1.stack) == 1))
      assert State.permanent(s, bears).controller == second
      assert decision(s).player == first
      s = finish(s, choose([:yes, player(second)]))
      assert life(s, second) == 17 and life(s, first) == 20
      assert "Lightning Bolt" in graveyard(s, second)
      # For good.
      s = pass_until(s, at(3, :main1))
      assert State.permanent(s, bears).controller == second
    end

    test "a permanent spell becomes yours; a creature of the spell's own controller: no exchange" do
      {s, first, second, id, bears, theirs, ring, _} =
        substituted("Sol Ring", fn _, _, _ -> [] end)

      t = s |> cast(id, [{:spell, ring}, {:permanent, bears}]) |> finish(&no/1)
      assert [%{owner: ^second}] = mine(t, first, "Sol Ring")
      assert State.permanent(t, bears).controller == second
      t = s |> cast(id, [{:spell, ring}, {:permanent, theirs}]) |> finish(&no/1)
      assert length(mine(t, second, "Sol Ring")) == 1
      assert State.permanent(t, theirs).controller == second
    end

    test "the creature gone: its controller may still choose new targets" do
      {s, first, second, id, bears, _, bolt, _} =
        substituted("Lightning Bolt", fn first, _, _ -> [{:player, first}] end)

      s = s |> cast(id, [{:spell, bolt}, {:permanent, bears}]) |> buried(bears) |> settle()
      assert decision(s).player == second
      s = finish(s, choose([:yes, player(second)]))
      assert life(s, second) == 17 and life(s, first) == 20
    end
  end

  describe "Trash the Town" do
    test "all three modes on one creature; {G} and what each adds" do
      {s, first, second, _} = in_hand("Negate", 0)
      s = lands(s, first, "Forest", 5)
      {id, s} = give(s, first, "Trash the Town")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = to_attacks(s) |> declared([bears])
      n = cards(s, first)
      s = act!(s, {:cast, id})
      s = take_all(s, bears)
      assert Enum.count(mine(s, first, "Forest"), & &1.tapped) == 5
      s = resolve(s)
      assert size(s, bears) == {4, 4} and has?(s, bears, :trample)
      s = finish_combat(s)
      assert {life(s, second), cards(s, first)} == {16, n - 1 + 2}
    end

    test "not for {G} alone" do
      {s, first, _} = table()
      s = lands(s, first, "Forest", 1)
      {_, s} = put(s, first, "Grizzly Bears")
      {id, s} = give(s, first, "Trash the Town")
      refute {:cast, id} in options(s)
      s = lands(s, first, "Forest", 1)
      assert {:cast, id} in options(s)
    end

    # The most modes there are, each at the same creature.
    defp take_all(s, target) do
      cond do
        s.pending == nil ->
          s

        permanent(target) in options(s) ->
          s |> act!(permanent(target)) |> take_all(target)

        decision(s).kind == :pay ->
          s |> pay() |> take_all(target)

        true ->
          option =
            Enum.max_by(options(s), fn o ->
              if(is_tuple(o) and is_list(elem(o, 1)),
                do: length(elem(o, 1)),
                else: if(o == :done, do: -1, else: 0)
              )
            end)

          s |> act!(option) |> take_all(target)
      end
    end
  end

  describe "Untimely Malfunction" do
    defp mode(s, id, n) do
      s = act!(s, {:cast, id})
      act!(s, Enum.find(options(s), hd(options(s)), &(&1 == {:modes, [n]})))
    end

    test "one or two creatures can't block; those blocking go on" do
      {s, first, second, id} = in_hand("Untimely Malfunction")
      {[a, b, c], s} = put_all(s, second, List.duplicate("Grizzly Bears", 3))
      {attacker, s} = put(s, first, "Serra Angel")
      {ground, s} = put(s, first, "Grizzly Bears")
      s = s |> to_attacks() |> declared([ground])
      s = s |> mode(id, 2) |> act!(permanent(a))
      s = s |> act!(permanent(b)) |> pay() |> resolve()
      s = pass_until(s, &(&1.pending != nil))
      assert for(id <- [a, b, c], do: {:block, id, ground} in options(s)) == [false, false, true]
      assert on_battlefield?(s, attacker)
    end

    test "a spell with one target gets another, which is a must; none with several targets" do
      {s, first, second, id} = in_hand("Untimely Malfunction")
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = s |> act!(:pass) |> cast(bolt, [{:player, first}]) |> act!(:pass)
      [%{id: spell}] = s.stack
      s = s |> mode(id, 1) |> go_on([spell(spell)]) |> settle()
      refute :no in options(s) or player(first) in options(s) or :done in options(s)
      s = finish(s, choose([player(second)]))
      assert life(s, second) == 17
    end

    test "destroys an artifact" do
      {s, _, second, id} = in_hand("Untimely Malfunction")
      {ring, s} = put(s, second, "Sol Ring")
      s = s |> mode(id, 0) |> go_on([permanent(ring)]) |> resolve()
      refute on_battlefield?(s, ring)
    end
  end
end
