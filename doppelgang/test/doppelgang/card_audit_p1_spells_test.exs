defmodule Doppelgang.CardAuditP1SpellsTest do
  # Pauper's spells, Auras and enchantments against their official text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{CardAudit, Scenario, Table}

  alias Doppelgang.{CardsInZones, Characteristics, MadeUp, State}

  defp card(id), do: {:target, {:card, id}}
  defp perm(id), do: {:permanent, id}
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp tapped?(s, id), do: State.permanent(s, id).tapped
  defp swing(s, ids), do: Enum.reduce(ids, s, &act!(&2, {:attack, &1})) |> act!(:done)
  defp castable?(s, id), do: Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 1) == id))
  defp modes(s), do: options(s)

  describe "Raid Bombardment" do
    test "each attacker of power 2 or less, at what it attacks, even when it's gone or grown" do
      {s, a, b} = table()
      {_, s} = put_all(s, a, ["Raid Bombardment"])
      {[x, y, big], s} = put_all(s, a, ["Grizzly Bears", "Ornithopter", "Serra Angel"])
      s = lands(s, a, "Forest", 1)
      s = s |> to_attacks() |> swing([x, y, big])
      s = if s.pending, do: play_until(s, &(&1.pending == nil)), else: s
      assert length(s.stack) == 2
      {g, s} = give(s, a, "Giant Growth")
      s = s |> cast(g, [perm(x)]) |> buried(y) |> resolve()
      assert life(s, b) == 18
    end

    test "a planeswalker it attacks, though the attacker has left" do
      {s, a, b} = table()
      {[_, x], s} = put_all(s, a, ["Raid Bombardment", "Grizzly Bears"])
      {walker, s} = put(s, b, "Jace, the Mind Sculptor", counters: %{loyalty: 3})
      s = s |> to_attacks()
      attack = Enum.find(options(s), &match?({:attack, ^x, _}, &1))
      s = s |> act!(attack) |> act!(:done) |> buried(x) |> resolve()
      assert counters(s, walker, :loyalty) == 2 and life(s, b) == 20
    end
  end

  describe "Armadillo Cloak" do
    test "yours whoever controls the creature; any damage; trample" do
      {s, a, b} = table()
      {theirs, s} = put(s, b, "Grizzly Bears")
      {_, s} = put(s, a, "Armadillo Cloak", attached_to: theirs)
      assert size(s, theirs) == {4, 4} and has?(s, theirs, :trample)
      s = s |> pass_until(&(&1.turn == 2 and &1.step == :declare_attackers))
      s = s |> attack([theirs]) |> finish_combat() |> resolve()
      assert life(s, a) == 20
    end

    test "beside lifelink; two Cloaks each; blocked by two, the whole of it once; the creature dying too" do
      {s, a, b} = table()
      {t, s} = put(s, a, "Tithe Drinker")
      {_, s} = put(s, a, "Armadillo Cloak", attached_to: t)
      {_, s} = put(s, a, "Armadillo Cloak", attached_to: t)
      {[x, y], s} = put_all(s, b, ["Grizzly Bears", "Serra Angel"])
      s = s |> to_attacks() |> attack([t]) |> block([{x, t}, {y, t}])
      s = play_until(s, &(&1.stack != []))
      assert length(s.stack) == 2 and not on_battlefield?(s, t)
      assert life(s, a) == 26
      s = resolve(s)
      assert life(s, a) == 38
    end
  end

  describe "Dog Umbra" do
    test "on an opponent's creature: no attacks or blocks, but it doesn't leave combat" do
      {s, a, b} = table()
      {theirs, s} = put(s, b, "Grizzly Bears")
      {mine, s} = put(s, a, "Grizzly Bears")
      {_, s} = put(s, a, "Dog Umbra", attached_to: theirs)
      s1 = s |> to_attacks() |> attack([mine])
      refute s1.pending && {:block, theirs, mine} in options(s1)
      s2 = pass_until(s, &(&1.turn == 2 and &1.step in [:declare_attackers, :main2]))
      refute s2.pending && {:attack, theirs} in options(s2)

      # No umbra armor there.
      s = lands(s, a, "Swamp", 2)
      {throat, s} = give(s, a, "Go for the Throat")
      s = s |> cast(throat, [perm(theirs)]) |> resolve()
      refute on_battlefield?(s, theirs)
      assert "Dog Umbra" in graveyard(s, a)
    end

    test "at instant speed on an attacker, which goes on attacking" do
      {s, a, b} = table()
      {theirs, s} = put(s, a, "Grizzly Bears")
      s = lands(s, b, "Plains", 2)
      s = s |> to_attacks() |> swing([theirs])
      {dog, s} = give(s, b, "Dog Umbra")
      s = s |> pass_until(&(&1.priority == b)) |> cast(dog, [perm(theirs)]) |> resolve()
      s = finish_combat(s)
      assert life(s, b) == 18
    end

    test "on yours: destroyed instead, by lethal damage too; not when it has no toughness" do
      {s, a, b} = table()
      {bears, s} = put(s, a, "Grizzly Bears")
      {_, s} = put(s, a, "Dog Umbra", attached_to: bears)
      s = lands(s, b, "Mountain", 1) |> lands(b, "Swamp", 2)
      {bolt, s} = give(s, b, "Lightning Bolt")
      {fig, s} = give(s, b, "Disfigure")
      s1 = s |> act!(:pass) |> cast(bolt, [perm(bears)]) |> resolve()
      assert on_battlefield?(s1, bears) and damage(s1, bears) == 0
      assert graveyard(s1, a) == ["Dog Umbra"] and not tapped?(s1, bears)
      s2 = s |> act!(:pass) |> cast(fig, [perm(bears)]) |> resolve()
      refute on_battlefield?(s2, bears)

      # Two: one of them only, of its controller's choice.
      {other, s} = put(s, a, "Dog Umbra", attached_to: bears)
      s = s |> act!(:pass) |> cast(bolt, [perm(bears)]) |> resolve()

      s =
        if s.pending,
          do:
            s
            |> act!(Enum.find(options(s), hd(options(s)), &(inspect(&1) =~ "#{other}")))
            |> resolve(),
          else: s

      assert on_battlefield?(s, bears) and length(mine(s, a, "Dog Umbra")) == 1
    end
  end

  test "Gift of Orzhova and Rancor: what they give; Rancor back to its owner's hand" do
    {s, a, b} = table()
    {bears, s} = put(s, a, "Grizzly Bears")
    s = s |> lands(a, "Swamp", 3) |> lands(a, "Forest", 2)
    {gift, s} = give(s, a, "Gift of Orzhova")
    {rancor, s} = give(s, a, "Rancor")
    s = s |> cast(gift, [perm(bears)]) |> resolve()
    assert size(s, bears) == {3, 3} and has?(s, bears, :flying) and has?(s, bears, :lifelink)
    s1 = s |> cast(rancor, [perm(bears)]) |> resolve()
    assert size(s1, bears) == {5, 3} and has?(s1, bears, :trample)
    s1 = s1 |> buried(bears) |> act!(:pass) |> finish()
    assert "Rancor" in hand(s1, a) and "Gift of Orzhova" in graveyard(s1, a)
    # Its target gone, it goes to the graveyard and stays.
    s2 = s |> cast(rancor, [perm(bears)]) |> buried(bears) |> resolve()
    assert "Rancor" in graveyard(s2, a) and b
  end

  describe "Okiba Reckoner Raid" do
    test "1 life twice, then a black Rat with menace, which Vehicles have too" do
      {s, a, b} = table()
      s = lands(s, a, "Swamp", 1)
      {copter, s} = put(s, a, "Smuggler's Copter")
      {theirs, s} = put(s, b, "Smuggler's Copter")
      {id, s} = give(s, a, "Okiba Reckoner Raid")
      s = s |> cast(id) |> resolve()
      assert life(s, b) == 19 and life(s, a) == 21
      s = s |> pass_until(at(3, :main1)) |> resolve()
      assert life(s, b) == 18 and life(s, a) == 22
      s = s |> pass_until(at(5, :main1)) |> resolve()
      [%{id: rat} = o] = mine(s, a, "Nezumi Road Captain")
      assert size(s, rat) == {2, 2} and has?(s, rat, :menace)
      assert Characteristics.colours(s, o) == [:B]
      assert Enum.sort(Characteristics.types(s, o)) == [:creature, :enchantment]
      assert has?(s, copter, :menace) and not has?(s, theirs, :menace)
      assert life(s, b) == 18
      # Summoning sick: a new object.
      s = pass_until(s, &(&1.step in [:declare_attackers, :end_of_combat, :main2]))
      refute {:attack, rat} in options(s)
    end
  end

  test "Brimstone Volley: 3, or 5 if a creature died this turn, tokens and theirs too, as it resolves" do
    {s, a, b} = table()
    {bears, s} = put(s, b, "Grizzly Bears")
    {rock, s} = put(s, b, "Blood Fountain")
    s = lands(s, a, "Mountain", 3)
    {id, s} = give(s, a, "Brimstone Volley")
    s = cast(s, id, [{:player, b}])
    assert s |> buried(rock) |> resolve() |> life(b) == 17
    assert s |> buried(bears) |> resolve() |> life(b) == 15
    assert s |> buried(bears, :exile) |> resolve() |> life(b) == 17
  end

  test "Charge the Sanctum: your creatures as it resolves, or one with first strike and a counter" do
    {s, a, b} = table()
    {[x, y], s} = put_all(s, a, ["Grizzly Bears", "Serra Angel"])
    {theirs, s} = put(s, b, "Grizzly Bears")
    s = lands(s, a, "Plains", 3)
    {id, s} = give(s, a, "Charge the Sanctum")
    s = act!(s, {:cast, id})
    [all, one] = modes(s)
    s1 = s |> act!(all) |> pay() |> resolve()
    assert size(s1, x) == {4, 2} and size(s1, y) == {6, 4} and size(s1, theirs) == {2, 2}
    s2 = s |> act!(one) |> act!(permanent(theirs)) |> pay() |> resolve()
    assert size(s2, theirs) == {5, 3} and has?(s2, theirs, :first_strike)
    s2 = pass_until(s2, at(2, :upkeep))
    assert size(s2, theirs) == {3, 3} and not has?(s2, theirs, :first_strike)
  end

  test "Disfigure, Searing Spear, Sunlance, Go for the Throat" do
    {s, a, b} = table()
    {[bears, angel, myr], s} = put_all(s, b, ["Grizzly Bears", "Serra Angel", "Ornithopter"])
    s = rich(s, a, 1)

    {[dis, spear, sun, throat], s} =
      CardsInZones.hand(s, a, ["Disfigure", "Searing Spear", "Sunlance", "Go for the Throat"])

    s1 = s |> cast(dis, [perm(angel)]) |> resolve()
    assert size(s1, angel) == {2, 2} and s1 |> pass_until(at(2, :upkeep)) |> size(angel) == {4, 4}
    s1 = act!(s, {:cast, spear})

    assert Enum.sort(options(s1)) ==
             Enum.sort([player(a), player(b) | Enum.map([bears, angel, myr], &permanent/1)])

    assert s1 |> act!(player(b)) |> pay() |> resolve() |> life(b) == 17
    s1 = act!(s, {:cast, sun})
    assert Enum.sort(options(s1)) == Enum.sort([permanent(bears), permanent(myr)])
    refute s1 |> act!(permanent(bears)) |> pay() |> resolve() |> on_battlefield?(bears)
    s1 = act!(s, {:cast, throat})
    assert Enum.sort(options(s1)) == Enum.sort([permanent(bears), permanent(angel)])
    refute s1 |> act!(permanent(angel)) |> pay() |> resolve() |> on_battlefield?(angel)
  end

  test "Focus Fire: 2 and your creatures and Spacecraft, each once, as it resolves; a creature in combat" do
    {s, a, b} = table()
    {att, s} = put(s, a, "Colossal Dreadmaw")
    {idle, s} = put(s, a, "Grizzly Bears")
    {[x, y], s} = put_all(s, b, ["Grizzly Bears", "Llanowar Elves"])

    {_, s} =
      MadeUp.into(s, b, :battlefield, MadeUp.card("Hull {2}\nArtifact — Spacecraft\nFlying"))

    s = lands(s, b, "Plains", 1)
    s = s |> to_attacks() |> swing([att])
    {id, s} = give(s, b, "Focus Fire")
    s = s |> pass_until(&(&1.priority == b)) |> act!({:cast, id})
    assert options(s) == [permanent(att)] and idle
    s = s |> act!(permanent(att)) |> pay()
    assert s |> resolve() |> damage(att) == 5
    assert s |> buried(x) |> buried(y) |> resolve() |> damage(att) == 3
  end

  test "Growth Spiral: a card, then a land from the hand, untapped, not a land play" do
    {s, a, _} = table()
    s = lands(s, a, "Tropical Island", 2)
    {[id, forest], s} = CardsInZones.hand(s, a, ["Growth Spiral", "Forest"])
    {_, s} = CardsInZones.library(s, a, ["Island", "Opt"])
    s = s |> act!({:play_land, forest}) |> cast(id) |> settle()
    s = act!(s, :yes)
    s = if s.pending, do: pick(s, "Island"), else: s
    s = finish(s)
    assert [%{tapped: false}] = mine(s, a, "Island")
    # Nothing to put, nothing asked.
    {s, a, _} = table()
    s = lands(s, a, "Tropical Island", 2)
    {[id], s} = CardsInZones.hand(s, a, ["Growth Spiral"])
    {_, s} = CardsInZones.library(s, a, ["Opt", "Opt"])
    s = s |> cast(id) |> resolve()
    assert s.pending == nil and hand(s, a) == ["Opt"]
  end

  test "Into the Roil: any nonland permanent; a card if kicked, and none with the target gone" do
    {s, a, b} = table()
    {[x, land], s} = put_all(s, b, ["Grizzly Bears", "Forest"])
    s = lands(s, a, "Island", 4)
    {id, s} = give(s, a, "Into the Roil")
    n = length(hand(s, a)) - 1
    s = act!(s, {:cast, id})

    way = fn s, kick ->
      s
      |> play_until(&(&1.pending == nil), fn d ->
        Enum.find(d.options, hd(d.options), &(&1 in [kick, permanent(x)]))
      end)
    end

    {plain, kicked} = {way.(s, :no_kick), way.(s, :kick)}
    assert plain.stack != [] and land
    taps = fn s -> Enum.count(mine(s, a, "Island"), & &1.tapped) end
    assert Enum.sort([taps.(plain), taps.(kicked)]) == [2, 4]
    assert length(hand(resolve(plain), a)) == n and "Grizzly Bears" in hand(resolve(plain), b)
    done = resolve(kicked)
    assert length(hand(done, a)) == n + 1 and "Grizzly Bears" in hand(done, b)
    assert kicked |> buried(x) |> resolve() |> hand(a) |> length() == n
  end

  test "Opt: scry, then draw" do
    {s, a, _} = table()
    s = lands(s, a, "Island", 1)
    {[id], s} = CardsInZones.hand(s, a, ["Opt"])
    {_, s} = CardsInZones.library(s, a, ["Shock", "Island"])
    s = s |> cast(id) |> settle()
    bottom = Enum.find(options(s), &match?({:scry, [], [_]}, &1))
    assert s |> act!(bottom) |> resolve() |> hand(a) == ["Island"]
    top = Enum.find(options(s), &match?({:scry, [_], []}, &1))
    assert s |> act!(top) |> resolve() |> hand(a) == ["Shock"]
  end

  test "Pulse of Murasa: a creature or land card from any graveyard to its owner; 6 life unless it's gone" do
    {s, a, b} = table()
    {x, s} = in_graveyard(s, b, "Grizzly Bears")
    {y, s} = in_graveyard(s, a, "Forest")
    {_, s} = in_graveyard(s, a, "Opt")
    s = lands(s, a, "Forest", 3)
    {id, s} = give(s, a, "Pulse of Murasa")
    s = act!(s, {:cast, id})
    assert Enum.sort(options(s)) == Enum.sort([card(x), card(y)])
    s = s |> act!(card(x)) |> pay()
    done = resolve(s)
    assert "Grizzly Bears" in hand(done, b) and life(done, a) == 26
    gone = s |> State.update_player(b, &%{&1 | graveyard: []}) |> resolve()
    assert life(gone, a) == 20
  end

  describe "Ram Through" do
    defp ram(s, a, biter, foe) do
      s = lands(s, a, "Forest", 2)
      {id, s} = give(s, a, "Ram Through")
      cast(s, id, [perm(biter), perm(foe)])
    end

    test "excess only with trample, over damage already there; 1 is lethal with deathtouch" do
      {s, a, b} = table()
      {[maw, bears], s} = put_all(s, a, ["Colossal Dreadmaw", "Grizzly Bears"])
      {angel, s} = put(s, b, "Serra Angel", damage: 1)
      s1 = s |> ram(a, maw, angel) |> resolve()
      assert life(s1, b) == 17 and not on_battlefield?(s1, angel)
      s1 = s |> ram(a, bears, angel) |> resolve()
      assert life(s1, b) == 20 and damage(s1, angel) == 3

      dead =
        s |> State.add_effect(maw, %{keywords: [:deathtouch]}) |> ram(a, maw, angel) |> resolve()

      assert life(dead, b) == 15

      hard =
        s
        |> State.add_effect(angel, %{keywords: [:indestructible]})
        |> ram(a, maw, angel)
        |> resolve()

      assert life(hard, b) == 17 and on_battlefield?(hard, angel)
    end

    test "either gone, no damage at all" do
      {s, a, b} = table()
      {maw, s} = put(s, a, "Colossal Dreadmaw")
      {angel, s} = put(s, b, "Serra Angel")
      s = ram(s, a, maw, angel)
      assert s |> buried(angel) |> resolve() |> life(b) == 20
      assert s |> buried(maw) |> resolve() |> damage(angel) == 0
    end
  end

  test "Something Worth Saving: a permanent card from among the four, or none; 1 life always" do
    {s, a, _} = table()
    s = lands(s, a, "Forest", 2)
    {_, s} = in_graveyard(s, a, "Serra Angel")
    {_, s} = CardsInZones.library(s, a, ["Opt", "Blood Fountain", "Forest", "Shock", "Island"])
    {id, s} = give(s, a, "Something Worth Saving")
    s = s |> cast(id) |> settle()
    s1 = act!(s, :yes)
    assert offered(s1) == ["Blood Fountain", "Forest"]
    s1 = s1 |> pick("Blood Fountain") |> finish()
    assert "Blood Fountain" in hand(s1, a) and life(s1, a) == 21
    s2 = s |> act!(:no) |> finish()
    assert life(s2, a) == 21 and length(graveyard(s2, a)) == 6
  end

  test "flashback: Sylvan Might, Homestead Courage, Reckless Charge, exiled whatever happens" do
    for {name, land, n, sorcery?} <- [
          {"Sylvan Might", "Forest", 4, false},
          {"Homestead Courage", "Plains", 1, true},
          {"Reckless Charge", "Mountain", 3, true}
        ] do
      {s, a, _} = table()
      {bears, s} = put(s, a, "Grizzly Bears")
      s = lands(s, a, land, n)
      {id, s} = in_graveyard(s, a, name)
      flash = Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == id))
      s1 = s |> act!(flash) |> act!(permanent(bears)) |> pay()
      done = resolve(s1)
      assert exiled(done, a) == [name] and graveyard(done, a) == []
      assert exiled(s1 |> buried(bears) |> resolve(), a) == [name]

      case name do
        "Sylvan Might" ->
          assert size(done, bears) == {4, 4} and has?(done, bears, :trample)

        "Homestead Courage" ->
          assert size(done, bears) == {3, 3} and has?(done, bears, :vigilance)

        "Reckless Charge" ->
          assert size(done, bears) == {5, 2} and has?(done, bears, :haste)
      end

      later = pass_until(s, &(&1.turn == 2 and &1.priority == a))
      assert castable?(later, id) == not sorcery?
    end
  end

  test "Twinned Vision: one from the hand; from the graveyard two, for a card discarded" do
    {s, a, _} = table()
    s = lands(s, a, "Mountain", 5)
    {[id, opt], s} = CardsInZones.hand(s, a, ["Twinned Vision", "Shock"])
    s = s |> cast(id) |> resolve()
    assert length(hand(s, a)) == 2 and opt
    [%{id: id}] = Enum.filter(State.player(s, a).graveyard, &(&1.card.name == "Twinned Vision"))
    none = State.update_player(s, a, &%{&1 | hand: []})
    refute castable?(none, id)
    flash = Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == id))
    s = act!(s, flash)

    s =
      play_until(s, &(&1.pending == nil), fn d ->
        Enum.find(d.options, hd(d.options), &(inspect(&1) =~ "#{opt}"))
      end)

    assert graveyard(s, a) == ["Shock"]
    s = resolve(s)
    assert length(hand(s, a)) == 3 and exiled(s, a) == ["Twinned Vision"]
  end

  test "Village Rites: exactly one creature as a cost, gone though it's countered" do
    {s, a, b} = table()
    s = s |> lands(a, "Swamp", 1) |> lands(b, "Island", 2)
    {id, s} = give(s, a, "Village Rites")
    refute {:cast, id} in options(s)
    {[x, y], s} = put_all(s, a, ["Grizzly Bears", "Llanowar Elves"])
    {_, s} = put(s, b, "Grizzly Bears")
    n = length(hand(s, a)) - 1
    s = act!(s, {:cast, id})
    assert Enum.count(options(s), &match?({:sacrifice, _}, &1)) == 2
    s = s |> act!({:sacrifice, x}) |> pay()
    refute on_battlefield?(s, x)
    assert on_battlefield?(s, y)
    assert s |> resolve() |> hand(a) |> length() == n + 2
    [rites] = s.stack
    {c, s} = give(s, b, "Counterspell")
    s = s |> act!(:pass) |> cast(c, [{:spell, rites.id}]) |> resolve()
    assert length(hand(s, a)) == n and not on_battlefield?(s, x)
  end

  describe "Ashes to Ashes" do
    test "two different nonartifact creatures; one gone, still 5 damage; both, none" do
      {s, a, b} = table()
      {[x, y, art], s} = put_all(s, b, ["Grizzly Bears", "Serra Angel", "Ornithopter"])
      s = lands(s, a, "Swamp", 3)
      {id, s} = give(s, a, "Ashes to Ashes")
      s0 = act!(s, {:cast, id})
      refute permanent(art) in options(s0)
      s0 = act!(s0, permanent(x))
      assert options(s0) == [permanent(y)]
      s1 = s0 |> act!(permanent(y)) |> pay()
      done = resolve(s1)

      assert Enum.sort(exiled(done, b)) == ["Grizzly Bears", "Serra Angel"] and
               life(done, a) == 15

      one = s1 |> buried(x) |> resolve()
      assert exiled(one, b) == ["Serra Angel"] and life(one, a) == 15
      assert s1 |> buried(x) |> buried(y) |> resolve() |> life(a) == 20
      refute {:cast, id} in options(buried(s, x))
    end
  end

  test "Bushwhack: a basic land of any type, or a fight, which needs both creatures" do
    {s, a, b} = table()
    s = lands(s, a, "Forest", 1)
    {_, s} = CardsInZones.library(s, a, ["Quicksand", "Island", "Forest"])
    {id, s} = give(s, a, "Bushwhack")
    s1 = s |> act!({:cast, id})
    s1 = play_until(s1, &(&1.pending == nil))
    s1 = settle(s1)
    assert decision(s1).kind == :search and offered(s1) == ["Forest", "Island"]
    s1 = s1 |> pick("Island") |> finish()
    assert "Island" in hand(s1, a)

    {[x], s} = put_all(s, a, ["Grizzly Bears"])
    {foe, s} = put(s, b, "Llanowar Elves")
    s = act!(s, {:cast, id})
    assert length(modes(s)) == 2
    s = s |> act!(List.last(modes(s))) |> act!(permanent(x)) |> act!(permanent(foe)) |> pay()
    done = resolve(s)
    assert damage(done, x) == 1 and not on_battlefield?(done, foe)
    assert s |> buried(x) |> resolve() |> on_battlefield?(foe)
  end

  describe "Monstrous Emergence" do
    test "a creature's power as it resolves, or as it last was; a card's, revealed" do
      {s, a, b} = table()
      {angel, s} = put(s, b, "Colossal Dreadmaw")
      s = lands(s, a, "Forest", 2)
      {[id, _], s} = CardsInZones.hand(s, a, ["Monstrous Emergence", "Opt"])
      refute {:cast, id} in options(s)
      {bears, s} = put(s, a, "Grizzly Bears")
      {serra, s} = give(s, a, "Serra Angel")

      go = fn s, chosen ->
        s = act!(s, {:cast, id})

        play_until(s, &(&1.pending == nil), fn d ->
          Enum.find(
            d.options,
            hd(d.options),
            &(&1 == permanent(angel) or
                (d.kind != :target and d.kind != :pay and inspect(&1) =~ "#{chosen}"))
          )
        end)
      end

      s1 = go.(s, bears)
      assert s1 |> resolve() |> damage(angel) == 2
      grown = State.update_permanent(s1, bears, &%{&1 | counters: %{p1p1: 1}})
      assert grown |> resolve() |> damage(angel) == 3
      assert grown |> buried(bears) |> resolve() |> damage(angel) == 3
      s2 = go.(s, serra)
      assert s2 |> resolve() |> damage(angel) == 4
      assert "Serra Angel" in hand(resolve(s2), a)
    end
  end

  describe "Savage Smash" do
    test "+2/+2 then a fight; without the other, still +2/+2; without yours, nothing" do
      {s, a, b} = table()
      s = rich(s, a, 1)
      {id, s} = give(s, a, "Savage Smash")
      {x, s} = put(s, a, "Grizzly Bears")
      refute {:cast, id} in options(s)
      {foe, s} = put(s, b, "Serra Angel")
      s = cast(s, id, [perm(x), perm(foe)])
      done = resolve(s)
      refute on_battlefield?(done, x) or on_battlefield?(done, foe)
      assert s |> buried(foe) |> resolve() |> size(x) == {4, 4}
      assert s |> buried(x) |> resolve() |> damage(foe) == 0
    end
  end

  test "Wrangle: any creature with power 4 or less, your own too; untapped, hasty, until end of turn" do
    {s, a, b} = table()
    {[angel, maw], s} = put_all(s, b, ["Serra Angel", "Colossal Dreadmaw"])
    s = State.update_permanent(s, angel, &%{&1 | tapped: true})
    {own, s} = put(s, a, "Grizzly Bears")
    s = lands(s, a, "Mountain", 2)
    {id, s} = give(s, a, "Wrangle")
    s = act!(s, {:cast, id})
    assert Enum.sort(options(s)) == Enum.sort([permanent(angel), permanent(own)]) and maw
    s = s |> act!(permanent(angel)) |> pay()
    big = s |> State.update_permanent(angel, &%{&1 | counters: %{p1p1: 1}}) |> resolve()
    assert State.permanent(big, angel).controller == b
    s = resolve(s)
    o = State.permanent(s, angel)
    assert o.controller == a and not o.tapped and has?(s, angel, :haste)
    s = pass_until(s, &(&1.step == :declare_attackers))
    assert {:attack, angel} in options(s)
    s = pass_until(s, at(2, :upkeep))
    assert State.permanent(s, angel).controller == b
  end
end
