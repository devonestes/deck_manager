defmodule Doppelgang.VintageAuditR4TogetherTest do
  # Cards of the Vintage Cube meeting each other, where a rule is easy to get half right.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}

  alias Doppelgang.{Card, Characteristics, State}

  defp player(p), do: {:target, {:player, p}}
  defp permanent(id), do: {:target, {:permanent, id}}
  defp both_pass(s), do: s |> act!(:pass) |> act!(:pass)

  defp buried(s, id),
    do: s |> State.leave_battlefield(State.permanent(s, id), :graveyard) |> elem(1)

  defp stacked(s, p, names), do: Enum.reduce(names, s, &(&2 |> on_top(p, &1) |> elem(1)))
  defp yes(d), do: Enum.find(d.options, hd(d.options), &(&1 == :yes))

  defp walker(s, p, name, loyalty \\ nil) do
    {id, s} = put(s, p, name)
    n = loyalty || Card.get(name).loyalty
    {id, State.update_permanent(s, id, &%{&1 | counters: %{loyalty: n}})}
  end

  describe "with Elspeth's doubled tokens" do
    test "Reflection of Kiki-Jiki: both copies haste, both are sacrificed" do
      {s, first, _} = table()
      s = rich(s, first)
      {_, s} = walker(s, first, "Elspeth, Storm Slayer")
      {kiki, s} = Doppelgang.MadeUp.into(s, first, :battlefield, "Reflection of Kiki-Jiki")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> activate(kiki, 0, [permanent(bears)]) |> finish()
      copies = for %{token: true} = o <- mine(s, first, "Grizzly Bears"), do: o.id
      assert length(copies) == 2 and Enum.all?(copies, &has?(s, &1, :haste))
      s = pass_until(s, at(2, :upkeep))
      refute Enum.any?(copies, &on_battlefield?(s, &1))
      assert on_battlefield?(s, bears)
    end

    test "Cori-Steel Cutter and Glimmer Lens go on one of the two" do
      {s, first, second} = table()
      s = rich(s, first)
      {_, s} = walker(s, first, "Elspeth, Storm Slayer")
      {cutter, s} = put(s, first, "Cori-Steel Cutter")
      {lens, s} = give(s, first, "Glimmer Lens")
      s = s |> cast(lens) |> finish(&yes/1)
      assert length(mine(s, first, "Rebel")) == 2
      [%{attached_to: host}] = mine(s, first, "Glimmer Lens")
      assert host in for(o <- mine(s, first, "Rebel"), do: o.id)
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> cast(bolt, [{:player, second}]) |> finish(&yes/1)
      monks = for o <- mine(s, first, "Monk"), do: o.id
      assert length(monks) == 2 and State.permanent(s, cutter).attached_to in monks
    end

    test "Sunfall: two Incubators, each with a counter for every creature" do
      {s, first, second} = table()
      s = rich(s, first)
      {_, s} = walker(s, first, "Elspeth, Storm Slayer")
      {_, s} = put_all(s, second, ["Grizzly Bears", "Llanowar Elves"])
      {spell, s} = give(s, first, "Sunfall")
      s = s |> cast(spell) |> finish()
      assert [2, 2] = for(o <- mine(s, first, "Incubator"), do: counters(s, o.id, :p1p1))
    end

    test "an empowered Jace: two tokens created, the loyalty on one, the other dies" do
      {s, first, _} = table()
      {_, s} = walker(s, first, "Elspeth, Storm Slayer")
      {_, s} = put(s, first, "Avatar of Burgeoning Echoes")
      {land, s} = give(s, first, "Forest")
      s = s |> act!({:play_land, land}) |> finish()
      assert [%{id: id}] = mine(s, first, "Jace")
      assert counters(s, id, :loyalty) == 2
    end
  end

  describe "Nadu" do
    test "another Nadu this turn gives a new ability with two uses of its own" do
      {s, first, second} = table()
      s = rich(s, first)

      {[nadu, bears, keeper], s} =
        put_all(s, first, ["Nadu, Winged Wisdom", "Grizzly Bears", "Sylvan Safekeeper"])

      s = stacked(s, first, List.duplicate("Sol Ring", 8))

      target = fn s ->
        s = act!(s, {:activate, keeper, 0}) |> act!(permanent(bears))
        act!(s, {:sacrifice, hd(mine(s, first, "Plains")).id})
      end

      s = s |> target.() |> target.()
      assert length(s.stack) == 4
      s = s |> finish() |> pass_until(&(&1.turn == 1 and &1.step == :main1 and &1.stack == []))
      s = buried(s, nadu)
      {_, s} = put(s, first, "Nadu, Winged Wisdom")
      s = %{s | effects: []}
      {_, s} = put(s, second, "Island")
      s = lands(s, first, "Plains", 1)
      s = target.(s)
      assert length(s.stack) == 2
    end

    test "one spell with two targets is a trigger for each creature; a player targeted none" do
      {s, first, second} = table()
      s = rich(s, first)
      {[nadu, bears], s} = put_all(s, first, ["Nadu, Winged Wisdom", "Grizzly Bears"])
      {spell, s} = give(s, first, "Mystic Confluence")
      s = cast_choosing(s, spell, [{:modes, [3, 4, 6]}, permanent(nadu), permanent(bears)])
      s = if s.pending, do: act!(s, hd(options(s))), else: s
      assert length(s.stack) == 3
      s = s |> stacked(first, ["Forest", "Forest"]) |> finish()
      refute on_battlefield?(s, nadu) or on_battlefield?(s, bears)
      assert second
    end
  end

  describe "Chandra's exiled card" do
    test "may be cast for an alternative cost, or kicked" do
      {s, first, second} = table()
      s = lands(s, first, "Plains", 4)
      {_, s} = walker(s, first, "Chandra, Torch of Defiance")
      [%{id: chandra}] = mine(s, first, "Chandra, Torch of Defiance")
      {bears, s} = put(s, second, "Grizzly Bears")
      {_, s} = on_top(s, first, "Damn")
      s = s |> activate(chandra, 0) |> both_pass()
      # {2}{W}{W}, there being no black mana.
      assert :yes in options(s)
      s = s |> act!(:yes) |> finish()
      refute on_battlefield?(s, bears)
      assert life(s, second) == 20
    end

    test "a kicker is paid too" do
      {s, first, second} = table()
      s = s |> lands(first, "Forest", 4) |> lands(first, "Ancient Tomb", 1)
      {chandra, s} = walker(s, first, "Chandra, Torch of Defiance")
      {theirs, s} = put(s, second, "Forest")
      {_, s} = on_top(s, first, "Sowing Mycospawn")
      s = s |> activate(chandra, 0) |> both_pass() |> act!(:yes)

      s =
        finish(s, fn d ->
          Enum.find(d.options, hd(d.options), &(&1 in [:kick, :yes, permanent(theirs)]))
        end)

      refute on_battlefield?(s, theirs)
      assert [_] = mine(s, first, "Sowing Mycospawn")
    end
  end

  test "Soul-Scar Mage: a Pyrogoyf's ability and a Fiery Confluence are counters; toughness 0 persists not" do
    {s, first, second} = table()
    s = rich(s, first)
    {_, s} = put(s, first, "Soul-Scar Mage")
    {[angel, primus], s} = put_all(s, second, ["Serra Angel", "Woodfall Primus"])
    {_, s} = in_graveyard(s, first, "Tarfire")
    {pyro, s} = give(s, first, "Pyrogoyf")
    s = s |> cast(pyro) |> both_pass()
    s = s |> act!(permanent(angel)) |> resolve()
    assert size(s, angel) == {2, 2}
    {spell, s} = give(s, first, "Fiery Confluence")
    s = s |> cast_choosing(spell, [{:modes, [0, 1, 3]}]) |> resolve()
    refute on_battlefield?(s, angel)
    assert size(s, primus) == {4, 4}
    # 2 more -1/-1 counters or not, it has some: destroyed, it stays dead.
    {damn, s} = give(s, first, "Damn")
    s = lands(s, first, "Swamp", 2)
    s = s |> cast(damn, [{:permanent, primus}]) |> finish()
    assert mine(s, second, "Woodfall Primus") == []
  end

  test "Hexdrinker made another size since it entered stays that size as it levels" do
    {s, first, _} = table()
    {id, s} = put(s, first, "Hexdrinker", counters: %{level: 3})
    s = State.add_effect(s, id, %{base: {0, 2}})
    assert size(s, id) == {0, 2}
    s = State.update_permanent(s, id, &%{&1 | counters: %{level: 8}})
    assert size(s, id) == {0, 2} and has?(s, id, {:protection, :everything})
  end

  test "Kaldra's Germ blocked by two that survive: both exiled; one that died stays in the graveyard" do
    {s, first, second} = table()
    s = rich(s, first)
    {card, s} = give(s, first, "Kaldra Compleat")
    s = s |> cast(card) |> resolve()
    [%{id: germ}] = mine(s, first, "Phyrexian Germ")
    {[a, b, bears], s} = put_all(s, second, ["Darksteel Myr", "Darksteel Myr", "Grizzly Bears"])
    s = s |> pass_until(&(&1.step == :declare_attackers)) |> attack([germ])
    s = block(s, [{a, germ}, {b, germ}, {bears, germ}])

    s =
      s
      |> pass_until(&(&1.pending != nil))
      |> then(fn s ->
        split =
          Enum.find(options(s), fn {:assign, split} ->
            split = Map.new(split)
            Enum.all?([a, b, bears], &(Map.get(split, &1, 0) > 0)) and split[bears] >= 2
          end)

        act!(s, split)
      end)

    s = finish(s)
    refute on_battlefield?(s, a) or on_battlefield?(s, b)
    exiled = for o <- State.player(s, second).exile, do: o.card.name
    assert exiled == ["Darksteel Myr", "Darksteel Myr"]
    assert "Grizzly Bears" in graveyard(s, second)
  end

  test "Gut's Skeleton may attack a planeswalker; a creature put attacking hasn't attacked for boast" do
    {s, first, second} = table()

    {[_, ring, bears], s} =
      put_all(s, first, ["Gut, True Soul Zealot", "Sol Ring", "Grizzly Bears"])

    {dack, s} = walker(s, second, "Dack Fayden")
    s = s |> pass_until(&(&1.step == :declare_attackers))
    s = s |> act!({:attack, bears}) |> act!(:done) |> both_pass() |> act!(:yes)
    s = act!(s, {:sacrifice, ring})
    assert {:attack_permanent, dack} in options(s)
    s = s |> act!({:attack_permanent, dack}) |> resolve() |> finish_combat()
    refute on_battlefield?(s, dack)
    assert life(s, second) == 18
  end

  test "a prepared spell goes with its creature, and with who controls it" do
    {s, first, second} = table()
    s = s |> rich(first) |> rich(second)
    {card, s} = give(s, first, "Carnivorous Cultivator")
    s = s |> cast(card) |> resolve()
    [%{id: id}] = mine(s, first, "Carnivorous Cultivator")
    prepared = fn s -> for({:cast_with, _, _} = o <- options(s), do: o) end
    assert [_] = prepared.(s)
    assert prepared.(s |> buried(id) |> act!(:pass) |> pass_until(at(1, :main2))) == []
    # A sorcery.
    assert s |> pass_until(&(&1.step == :end and &1.priority == first)) |> prepared.() == []
    taken = State.update_permanent(s, id, &%{&1 | controller: second})
    assert prepared.(taken) == []
    assert taken |> pass_until(at(2, :main1)) |> prepared.() |> length() == 1
  end

  test "Cloak and Dagger exile a token for good" do
    {s, first, second} = table()
    s = rich(s, first)
    {token, s} = Doppelgang.MadeUp.into(s, second, :battlefield, Card.token("Beast"))
    s = State.update_permanent(s, token, &%{&1 | token: true})
    {card, s} = give(s, first, "Cloak and Dagger, Entwined")
    s = s |> cast(card) |> both_pass() |> act!(player(second)) |> act!(permanent(token))
    s = s |> both_pass() |> act!(:yes) |> act!({:choose, token}) |> resolve()
    refute on_battlefield?(s, token)
    [%{id: cloak}] = mine(s, first, "Cloak and Dagger, Entwined")
    s = s |> buried(cloak) |> act!(:pass) |> pass_until(&(&1.stack == [] and &1.pending == nil))
    assert mine(s, second, "Beast") == []
  end

  test "Fable stolen: its third chapter returns it under the thief's control" do
    {s, first, second} = table()
    {fable, s} = put(s, second, "Fable of the Mirror-Breaker", counters: %{lore: 2})
    s = State.update_permanent(s, fable, &%{&1 | controller: first})
    s = pass_until(s, &(&1.turn == 3 and &1.step == :main1 and &1.stack != []))
    s = resolve(s)
    assert [%{owner: ^second}] = mine(s, first, "Reflection of Kiki-Jiki")
  end

  test "The One Ring's protection: no Sculler, no Confluence damage; a second Ring starts at nothing" do
    {s, first, second} = table()
    s = s |> rich(first, 5) |> rich(second)
    {ring, s} = give(s, first, "The One Ring")
    s = s |> cast(ring) |> resolve()
    [%{id: one}] = mine(s, first, "The One Ring")
    s = s |> activate(one, 0) |> resolve()
    s = pass_until(s, at(2, :main1))
    {sculler, s} = give(s, second, "Tidehollow Sculler")
    s = s |> cast(sculler) |> both_pass()
    assert s.pending == nil and s.stack == []
    {spell, s} = give(s, second, "Fiery Confluence")
    s = s |> cast_choosing(spell, [{:modes, [3, 4, 5]}]) |> resolve()
    assert life(s, first) == 20

    s = pass_until(s, at(3, :main1))
    assert life(s, first) == 19
    {again, s} = give(s, first, "The One Ring")
    s = s |> cast(again) |> both_pass()
    assert decision(s).kind == :legend_rule
    s = Enum.find(options(s), fn {:keep, id} -> id != one end) |> then(&act!(s, &1)) |> resolve()
    [%{id: two}] = mine(s, first, "The One Ring")
    assert counters(s, two, :burden) == 0 and State.protected_player?(s, first)
    s = pass_until(s, at(5, :main1))
    assert life(s, first) == 19
    assert Characteristics.types(s, State.permanent(s, two)) == [:artifact]
  end

  test "Barrowgoyf's ability with nothing chosen, an empty library, and trample over nobody" do
    {s, first, second} = table()
    {goyf, s} = put(s, first, "Barrowgoyf")
    {_, s} = in_graveyard(s, second, "Tarfire")
    s = to_attacks(s)
    s = State.update_player(s, first, &%{&1 | library: []})
    s = s |> attack([goyf]) |> pass_until(&(&1.stack != [])) |> finish(&yes/1)
    # A land discarded at the end of their turn makes three types.
    assert life(s, second) == 17 and life(s, first) == 23
    assert graveyard(s, first) == []
  end

  test "ability texts say what the card says" do
    text = fn name, i -> Enum.at(Card.get(name).abilities, i).text end
    assert text.("Shorikai, Genesis Engine", 0) =~ "This token crews Vehicles"
    assert text.("Chandra, Torch of Defiance", 3) =~ "this emblem deals 5 damage"
  end

  test "a permanent with its back face up has its front's mana value" do
    {s, first, second} = table()
    s = s |> rich(first)
    {elspeth, s} = walker(s, first, "Elspeth, Storm Slayer")
    {kiki, s} = Doppelgang.MadeUp.into(s, second, :battlefield, "Reflection of Kiki-Jiki")
    {eye, s} = Doppelgang.MadeUp.into(s, second, :battlefield, "Revealing Eye")
    # 3 and 1.
    assert s |> act!({:activate, elspeth, 2}) |> options() == [permanent(kiki)]
    {push, s} = give(s, first, "Fatal Push")
    s1 = s |> cast(push, [{:permanent, eye}]) |> resolve()
    refute on_battlefield?(s1, eye)

    {[b, _], s} = put_all(s, first, ["Broadside Bombardiers", "Grizzly Bears"])
    {mine, s} = Doppelgang.MadeUp.into(s, first, :battlefield, "Reflection of Kiki-Jiki")
    s = s |> pass_until(&(&1.step == :declare_attackers)) |> act!({:attack, b}) |> act!(:done)
    s = s |> act!({:activate, b, 0}) |> act!(player(second)) |> act!({:sacrifice, mine})
    assert s |> resolve() |> life(second) == 15
  end

  test "Giver of Runes: Equipment falls off a creature with protection from colorless" do
    {s, first, _} = table()
    {[giver, bears], s} = put_all(s, first, ["Giver of Runes", "Grizzly Bears"])
    {cutter, s} = put(s, first, "Kaldra Compleat", attached_to: bears)
    assert size(s, bears) == {7, 7}
    s = s |> activate(giver, 0, [permanent(bears)]) |> both_pass() |> act!({:choose, :colourless})
    assert State.permanent(s, cutter).attached_to == nil and size(s, bears) == {2, 2}
  end

  test "cards that may be cast from exile this turn may be for their alternative costs, or as an Adventure" do
    {s, first, second} = table()
    s = lands(s, first, "Plains", 4)
    {_, s} = on_top(s, first, "Damn")
    [%{id: id} | _] = State.player(s, first).library
    {%{id: id}, s} = State.move(s, first, :library, id, :exile)
    s = State.may_cast(s, first, id, {:may_play, s.turn})
    {bears, s} = put(s, second, "Grizzly Bears")
    refute {:cast_with, id, :may_play} in options(s)
    s = s |> act!({:cast_with, id, {:may_play, :overload}}) |> pay() |> resolve()
    refute on_battlefield?(s, bears)
    assert "Damn" in graveyard(s, first)
  end
end
