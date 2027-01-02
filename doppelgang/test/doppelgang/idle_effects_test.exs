defmodule Doppelgang.IdleEffectsTest do
  # Effects that never changed anything in random games, each in the situation it's for: those that
  # were at fault, and the cards added with what was put right.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Card, Object, State}

  # Plays on until nothing waits, taking `picks` as they're offered, else what's offered first.
  defp go(s, picks \\ []) do
    cond do
      s.pending == nil and s.stack == [] ->
        s

      s.pending == nil ->
        s |> act!(:pass) |> go(picks)

      true ->
        offered = options(s)
        pick = Enum.find(picks, &(&1 in offered))
        s |> act!(pick || hd(offered)) |> go(List.delete(picks, pick))
    end
  end

  defp play(s, p, name, picks \\ []) do
    {id, s} = give(s, p, name)
    s |> act!({:cast, id}) |> go(picks)
  end

  defp use_ability(s, id, index, picks \\ []),
    do: s |> act!({:activate, id, index}) |> go(picks)

  # Both with every colour of mana, and hands small enough to keep.
  defp rich_table(s, a, b) do
    s = s |> rich(a, 8) |> rich(b, 3)

    Enum.reduce([a, b], s, fn p, s ->
      State.update_player(s, p, &%{&1 | hand: Enum.take(&1.hand, 2)})
    end)
  end

  defp at_main do
    {s, a, b} = table()
    {rich_table(s, a, b), a, b}
  end

  defp before_combat do
    {s, a, b} = start()
    {rich_table(s, a, b), a, b}
  end

  # Unblocked combat damage and what it triggers.
  defp strike(s, attackers, picks) do
    s |> to_attacks() |> attack(attackers) |> strike_on(picks)
  end

  defp strike_on(s, picks) do
    cond do
      s.step in [:end_of_combat, :main2] and s.pending == nil and s.stack == [] -> s
      decision(s).kind == :block -> s |> act!(:done) |> strike_on(picks)
      s.pending == nil -> s |> act!(:pass) |> strike_on(picks)
      true -> s |> go(picks) |> strike_on(picks)
    end
  end

  defp token(s, p, name) do
    o = %Object{id: s.next_id, card: Card.token(name), owner: p, controller: p, token: true}
    {o.id, %{State.put_battlefield(s, s.battlefield ++ [o]) | next_id: s.next_id + 1}}
  end

  defp tokens(s), do: Enum.filter(s.battlefield, & &1.token)
  defp named(s, name), do: Enum.find(s.battlefield, &(&1.card.name == name))
  defp permanent(id), do: {:target, {:permanent, id}}
  defp player(p), do: {:target, {:player, p}}
  defp card(id), do: {:target, {:card, id}}

  describe "what follows a choice is counted once it's made" do
    test "permanents of the chosen colour (Treva, Rith)" do
      for {name, result} <- [{"Treva, the Renewer", {22, 0}}, {"Rith, the Awakener", {20, 2}}] do
        {s, a, _} = before_combat()
        {dragon, s} = put(s, a, name)
        {_, s} = put(s, a, "Grizzly Bears")
        s = strike(s, [dragon], [:yes, {:choose, :G}])
        assert {life(s, a), length(tokens(s))} == result
      end
    end

    test "creatures each player controls of it (Searing Rays)" do
      {s, a, b} = at_main()
      {_, s} = put(s, a, "Grizzly Bears")
      {_, s} = put_all(s, b, ["Grizzly Bears", "Grizzly Bears"])
      s = play(s, a, "Searing Rays", [{:choose, :G}])
      assert {life(s, a), life(s, b)} == {19, 18}
    end
  end

  test "what dealt damage this turn, combat damage too (Restore the Peace)" do
    {s, a, b} = before_combat()
    {attacker, s} = put(s, a, "Hill Giant")
    {idle, s} = put(s, b, "Hill Giant")
    s = s |> strike([attacker], []) |> play(a, "Restore the Peace")
    refute on_battlefield?(s, attacker)
    assert on_battlefield?(s, idle)
  end

  describe "Equipment attached as it resolves" do
    test "to the token just made (Nahiri)" do
      {s, a, _} = at_main()
      {nahiri, s} = put(s, a, "Nahiri, Heir of the Ancients", counters: %{loyalty: 4})
      {axe, s} = put(s, a, "Bonesplitter")
      s = use_ability(s, nahiri, 0, [:yes])
      assert State.permanent(s, axe).attached_to == hd(tokens(s)).id
    end

    test "any number of them, to the target or the source" do
      {s, a, _} = before_combat()
      {bears, s} = put(s, a, "Grizzly Bears")
      {[one, two], s} = put_all(s, a, ["Bonesplitter", "Bonesplitter"])
      picks = [permanent(bears), :yes, {:choose, one}, {:choose, two}]

      s =
        s |> to_attacks() |> attack([bears]) |> play(a, "Battlefield Improvisation", picks)

      assert size(s, bears) == {8, 4}

      {s, a, _} = at_main()
      {_, s} = put(s, a, "Bonesplitter")
      s = play(s, a, "Heavenly Blademaster", [:yes])
      assert named(s, "Bonesplitter").attached_to == named(s, "Heavenly Blademaster").id
    end
  end

  describe "the card exiled as a cost" do
    test "its power (Dread Defiler, Corpse Lunge)" do
      {s, a, b} = at_main()
      {defiler, s} = put(s, a, "Dread Defiler")
      {_, s} = put(s, a, "Maze's End")
      {_, s} = in_graveyard(s, a, "Hill Giant")
      assert s |> use_ability(defiler, 0, [player(b)]) |> life(b) == 17

      {target, s} = put(s, b, "Loxodon Hierarch")
      s = play(s, a, "Corpse Lunge", [permanent(target)])
      assert State.permanent(s, target).damage == 3
    end

    test "a copy of it (Dollhouse of Horrors), and never of a token sacrificed for it (Tawnos)" do
      {s, a, _} = at_main()
      {house, s} = put(s, a, "Dollhouse of Horrors")
      {_, s} = in_graveyard(s, a, "Hill Giant")
      assert [%{card: %{name: "Hill Giant"}}] = s |> use_ability(house, 0) |> tokens()

      {tawnos, s} = put(s, a, "Tawnos, Solemn Survivor")
      {_, s} = token(s, a, "Treasure")
      {_, s} = token(s, a, "Treasure")
      assert [%{card: %{name: "Hill Giant"}}] = s |> use_ability(tawnos, 1) |> tokens()
    end

    test "is exiled with the permanent the spell becomes (Redemptor Dreadnought)" do
      {s, a, _} = before_combat()
      s = pass_until(s, at(1, :main1))
      {giant, s} = in_graveyard(s, a, "Hill Giant")
      s = play(s, a, "Redemptor Dreadnought", [{:additional, 0}, {:exile, giant}])
      dreadnought = named(s, "Redemptor Dreadnought").id
      s = s |> to_attacks() |> attack([dreadnought]) |> go()
      assert size(s, dreadnought) == {7, 7}
    end

    test "a card exiled before, by another, isn't it (Bishop of Binding)" do
      {s, a, b} = before_combat()
      s = pass_until(s, at(1, :main1))
      {other, s} = put(s, a, "Hill Giant")
      s = play(s, a, "Scrollshift", [permanent(other)])
      {hierarch, s} = put(s, b, "Loxodon Hierarch")
      s = play(s, a, "Bishop of Binding", [permanent(hierarch)])
      bishop = named(s, "Bishop of Binding").id
      s = s |> to_attacks() |> attack([bishop]) |> go([permanent(bishop)])
      assert size(s, bishop) == {5, 5}
    end
  end

  test "\"if its mana value is ...\", asked of the target first (Agadeem Occultist)" do
    {s, a, b} = at_main()
    {occultist, s} = put(s, a, "Agadeem Occultist")
    {bears, s} = in_graveyard(s, b, "Grizzly Bears")
    refute s |> use_ability(occultist, 0, [card(bears)]) |> named("Grizzly Bears")
    {_, s} = put(s, a, "Agadeem Occultist")
    assert s |> use_ability(occultist, 0, [card(bears)]) |> named("Grizzly Bears")
  end

  test "as many targets as the source had counters when it died (Quirion Beastcaller)" do
    {s, a, _} = at_main()
    {caller, s} = put(s, a, "Quirion Beastcaller", counters: %{p1p1: 2})
    {bears, s} = put(s, a, "Grizzly Bears")
    s = play(s, a, "Murder", [permanent(caller), permanent(bears)])
    assert size(s, bears) == {4, 4}
  end

  test "701.37c: the X it became monstrous with (Vitality Hunter)" do
    {s, a, _} = at_main()
    {hunter, s} = put(s, a, "Vitality Hunter")
    {[one, two], s} = put_all(s, a, ["Grizzly Bears", "Grizzly Bears"])
    s = use_ability(s, hunter, 0, [{:x, 2}, permanent(one), permanent(two)])
    assert size(s, hunter) == {5, 6}
    assert has?(s, one, :lifelink) and has?(s, two, :lifelink)
  end

  test "702.33: each of its two kickers is a time it was kicked (Stronghold Arena)" do
    {s, a, _} = at_main()
    assert s |> play(a, "Stronghold Arena", [:kick, :kick]) |> life(a) == 26
    assert s |> play(a, "Stronghold Arena", [:no_kick, :no_kick]) |> life(a) == 20
  end

  test "\"you may exile two creature cards from your graveyard\" is offered (Skywarp Skaab)" do
    {s, a, _} = at_main()
    {_, s} = in_graveyard(s, a, "Hill Giant")
    {_, s} = in_graveyard(s, a, "Hill Giant")
    cards = length(State.hand(s, a))
    s = play(s, a, "Skywarp Skaab", [:yes])
    assert {length(State.hand(s, a)) - cards, graveyard(s, a)} == {1, []}
  end

  test "\"it\" is the card that has come back (Llanowar Greenwidow)" do
    {s, a, _} = at_main()
    {spider, s} = in_graveyard(s, a, "Llanowar Greenwidow")
    back = Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == spider))
    s = s |> act!(back) |> go()
    s = play(s, a, "Murder", [permanent(named(s, "Llanowar Greenwidow").id)])
    refute "Llanowar Greenwidow" in graveyard(s, a)
  end

  describe "614.12: a token enters as its card would" do
    # A token that's a copy of the permanent, made by Saheeli.
    defp copied(s, p, id, picks) do
      {_, s} = put(s, p, "Saheeli, Radiant Creator")
      s = State.update_player(s, p, &%{&1 | energy: 3})
      s = pass_until(s, &(&1.step == :beginning_of_combat and &1.pending != nil))
      s = go(s, [:yes, permanent(id) | picks])
      {hd(tokens(s)), s}
    end

    test "a land that says it enters tapped, untapped with Warp Speed" do
      {s, a, _} = at_main()
      {land, s} = put(s, a, "Maze's End")
      assert {%{tapped: true}, _} = copied(s, a, land, [])
      {_, s} = put(s, a, "Warp Speed")
      assert {%{tapped: false}, _} = copied(s, a, land, [])
    end

    test "with the life paid, or the counter chosen" do
      {s, a, _} = at_main()
      {vents, s} = put(s, a, "Steam Vents")
      {token, paid} = copied(s, a, vents, [:pay, :pay_life, :yes])
      assert {token.tapped, life(paid, a)} == {false, 18}

      {goblin, s} = put(s, a, "Zhur-Taa Goblin")
      {token, s} = copied(s, a, goblin, [{:choose, :counter}])
      assert size(s, token.id) == {6, 6}
    end
  end

  describe "cards held back until now" do
    test "\"it\" is what was exiled and has come back (Essence Flux, Justiciar's Portal)" do
      {s, a, _} = at_main()
      {spirit, s} = put(s, a, "Mausoleum Wanderer")
      {bears, s} = put(s, a, "Grizzly Bears")
      flux = play(s, a, "Essence Flux", [permanent(spirit)])
      assert named(flux, "Mausoleum Wanderer").counters == %{p1p1: 1}
      flux = play(s, a, "Essence Flux", [permanent(bears)])
      assert named(flux, "Grizzly Bears").counters == %{}
      s = play(s, a, "Justiciar's Portal", [permanent(bears)])
      assert has?(s, named(s, "Grizzly Bears").id, :first_strike)
    end

    test "\"that land\" is the one that entered, whatever the target is" do
      for {land, left} <- [{"Forest", 19}, {"Mountain", 18}] do
        {s, a, b} = at_main()
        {_, s} = put(s, a, "Akoum Hellkite")
        {land, s} = give(s, a, land)
        assert s |> act!({:play_land, land}) |> go([player(b)]) |> life(b) == left
      end

      {s, a, b} = at_main()
      {_, s} = put(s, a, "Guardian of Tazeem")
      {giant, s} = put(s, b, "Hill Giant")
      {land, s} = give(s, a, "Island")
      s = s |> act!({:play_land, land}) |> go([permanent(giant)]) |> pass_until(at(2, :main1))
      assert State.permanent(s, giant).tapped

      {s, a, _} = at_main()
      {_, s} = put(s, a, "Chani, Blade of Sietch Tabr")
      {bears, s} = put(s, a, "Grizzly Bears")
      {land, s} = give(s, a, "Endless Sands")
      s = s |> act!({:play_land, land}) |> go([permanent(bears)])
      assert has?(s, bears, :hexproof)
    end

    test "each player returns one of their own (Curfew), two land cards (Fall of the Thran)" do
      {s, a, b} = at_main()
      {_, s} = put_all(s, a, ["Grizzly Bears", "Grizzly Bears"])
      {_, s} = put(s, b, "Hill Giant")
      s = play(s, a, "Curfew")
      assert {length(mine(s, a, "Grizzly Bears")), mine(s, b, "Hill Giant")} == {1, []}

      {s, a, b} = at_main()
      s = s |> play(a, "Fall of the Thran") |> pass_until(at(3, :main1)) |> go()
      lands = fn p -> Enum.count(s.battlefield, &(&1.controller == p and Card.land?(&1.card))) end
      assert {lands.(a), lands.(b)} == {2, 2}
    end

    test "what the target spell was, and its mana value" do
      answer = fn spell, name ->
        {s, a, b} = at_main()
        {spell, s} = give(s, a, spell)
        {answer, s} = give(s, b, name)
        s = s |> act!({:cast, spell}) |> pay() |> act!(:pass) |> act!({:cast, answer}) |> go()
        {s, b}
      end

      {s, b} = answer.("Divination", "Electrosiphon")
      assert State.player(s, b).energy == 3

      kinds = fn {s, _} -> for(event <- s.events, do: elem(event, 0)) end
      assert :scry in kinds.(answer.("Jace Beleren", "Jace's Defeat"))
      refute :scry in kinds.(answer.("Divination", "Jace's Defeat"))

      tempted? = &Enum.any?(&1, fn kind -> to_string(kind) =~ "tempt" end)
      assert tempted?.(kinds.(answer.("Alesha, Who Smiles at Death", "Glorious Gale")))
      refute tempted?.(kinds.(answer.("Hill Giant", "Glorious Gale")))
    end

    test "\"if it's tapped\", of the target (Deathbringer Liege)" do
      for tapped <- [true, false] do
        {s, a, b} = at_main()
        {_, s} = put(s, a, "Deathbringer Liege")
        {giant, s} = put(s, b, "Hill Giant", tapped: tapped)
        s = play(s, a, "Walking Corpse", [permanent(giant), :yes])
        assert on_battlefield?(s, giant) != tapped
      end
    end

    test "a card with less power than the permanent (Mirko)" do
      {s, a, _} = at_main()
      {mirko, s} = put(s, a, "Mirko, Obsessive Theorist", counters: %{p1p1: 1})
      {bears, s} = in_graveyard(s, a, "Grizzly Bears")
      assert s |> pass_until(&(&1.step == :end)) |> go([:yes]) |> named("Grizzly Bears") == nil
      s = State.update_permanent(s, mirko, &%{&1 | counters: %{p1p1: 2}})
      s = s |> pass_until(&(&1.step == :end)) |> go([card(bears), :yes])
      assert named(s, "Grizzly Bears").counters == %{finality: 1}
    end

    test "damage prevented to its own wearer, Auras on what it fought" do
      {s, a, _} = at_main()
      {[worn, bare], s} = put_all(s, a, ["Loxodon Hierarch", "Loxodon Hierarch"])
      {_, s} = put(s, a, "Magebane Armor", attached_to: worn)
      s = s |> play(a, "Shock", [permanent(worn)]) |> play(a, "Shock", [permanent(bare)])
      damage = fn s, id -> State.permanent(s, id).damage end
      assert {damage.(s, worn), damage.(s, bare)} == {0, 2}

      {s, a, b} = before_combat()
      {[worn, mystic], s} = put_all(s, a, ["Loxodon Hierarch", "Treefolk Mystic"])
      {_, s} = put(s, a, "General's Kabuto", attached_to: worn)
      {[one, two], s} = put_all(s, b, ["Hill Giant", "Hill Giant"])
      {_, s} = put(s, b, "Guilty Conscience", attached_to: two)
      {own, s} = put(s, a, "Guilty Conscience", attached_to: mystic)
      s = s |> to_attacks() |> attack([worn, mystic]) |> block([{one, worn}, {two, mystic}])
      s = go(s)
      assert mine(s, b, "Guilty Conscience") == []
      assert on_battlefield?(s, own)
      s = finish_combat(s)
      assert damage.(s, worn) == 0
    end

    test "a card that exiles itself from the graveyard (Bridge from Below)" do
      {s, a, b} = at_main()
      {_, s} = in_graveyard(s, a, "Bridge from Below")
      {mine, s} = put(s, a, "Hill Giant")
      {theirs, s} = put(s, b, "Hill Giant")
      s = play(s, a, "Murder", [permanent(mine)])
      assert length(tokens(s)) == 1 and "Bridge from Below" in graveyard(s, a)
      s = play(s, a, "Murder", [permanent(theirs)])
      refute "Bridge from Below" in graveyard(s, a)
    end

    test "a clash declined isn't won, whatever the last one was (Sentry Oak)" do
      {s, a, _} = at_main()
      {oak, s} = put(s, a, "Sentry Oak")
      {_, s} = on_top(s, a, "Necromaster Dragon")
      asked = &(&1.step == :beginning_of_combat and &1.pending != nil)
      s = s |> pass_until(asked) |> go([:yes])
      assert size(s, oak) == {5, 5}
      s = s |> pass_until(&(&1.turn == 3 and asked.(&1))) |> go([:no])
      assert size(s, oak) == {3, 5}
    end

    test "counters on what was just put there, if it's small enough (Turntimber Symbiosis)" do
      for {name, size} <- [{"Grizzly Bears", {5, 5}}, {"Loxodon Hierarch", {4, 4}}] do
        {s, a, _} = at_main()
        {_, s} = on_top(s, a, name)
        s = play(s, a, "Turntimber Symbiosis", [:yes])
        assert size(s, named(s, name).id) == size
      end
    end
  end
end
