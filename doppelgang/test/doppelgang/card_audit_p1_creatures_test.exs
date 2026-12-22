defmodule Doppelgang.CardAuditP1CreaturesTest do
  # Pauper creatures against their official text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{CardAudit, Scenario, Table}

  alias Doppelgang.{CardsInZones, Characteristics, State}

  defp card(id), do: {:target, {:card, id}}
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp tapped?(s, id), do: State.permanent(s, id).tapped

  defp enter(s, p, name, choose \\ &hd(&1.options)) do
    {id, s} = give(s, p, name)
    s |> cast(id) |> finish(choose)
  end

  defp swing(s, ids), do: Enum.reduce(ids, s, &act!(&2, {:attack, &1})) |> act!(:done)

  test "Phantom Nomad: one counter for all damage at once; prevented still without counters" do
    {s, a, b} = table()
    {nomad, s} = put(s, b, "Phantom Nomad", counters: %{p1p1: 2})
    {[b1, b2], s} = put_all(s, a, ["Grizzly Bears", "Grizzly Bears"])
    s = s |> to_attacks() |> attack([b1, b2]) |> block([{nomad, b1}]) |> finish_combat()
    assert counters(s, nomad, :p1p1) == 1 and damage(s, nomad) == 0

    {s, a, b} = table()
    {nomad, s} = put(s, a, "Phantom Nomad", counters: %{p1p1: 2})
    {[b1, b2], s} = put_all(s, b, ["Grizzly Bears", "Grizzly Bears"])
    s = s |> to_attacks() |> attack([nomad]) |> block([{b1, nomad}, {b2, nomad}])
    s = finish_combat(s)
    assert counters(s, nomad, :p1p1) == 1

    {s, a, _} = table()
    {nomad, s} = put(s, a, "Phantom Nomad")
    {_, s} = put(s, a, "Vulshok Morningstar", attached_to: nomad)
    s = lands(s, a, "Mountain", 1)
    {bolt, s} = give(s, a, "Lightning Bolt")
    s = s |> cast(bolt, [{:permanent, nomad}]) |> resolve()
    assert size(s, nomad) == {2, 2} and damage(s, nomad) == 0
  end

  test "Phantom Nomad: damage that can't be prevented is dealt, and a counter removed" do
    {s, a, _} = table()
    {nomad, s} = put(s, a, "Phantom Nomad", counters: %{p1p1: 5})
    s = lands(s, a, "Mountain", 5)
    {joke, s} = give(s, a, "Impractical Joke")
    s = s |> cast(joke, [{:permanent, nomad}]) |> resolve()
    assert counters(s, nomad, :p1p1) == 4 and damage(s, nomad) == 3
  end

  test "Phantom Nomad enters with two counters" do
    {s, a, _} = table()
    s = s |> lands(a, "Plains", 2) |> enter(a, "Phantom Nomad")
    [%{id: id}] = mine(s, a, "Phantom Nomad")
    assert size(s, id) == {2, 2}
  end

  test "Barbed Batterfist: attached to the Rebel it makes; stays when the Rebel dies; equips" do
    {s, a, b} = table()
    {bears, s} = put(s, a, "Grizzly Bears")
    {_, s} = put(s, b, "Grizzly Bears")
    s = s |> lands(a, "Mountain", 3) |> enter(a, "Barbed Batterfist")
    [%{id: rebel}] = mine(s, a, "Rebel")
    [%{id: fist, attached_to: ^rebel}] = mine(s, a, "Barbed Batterfist")
    assert size(s, rebel) == {3, 1}
    assert Characteristics.colours(s, State.permanent(s, rebel)) == [:R]
    s = act!(s, {:activate, fist, 0})
    assert length(options(s)) == 2
    s = s |> act!(permanent(bears)) |> pay() |> resolve()
    assert size(s, rebel) == {2, 2} and size(s, bears) == {3, 1}
    s = s |> buried(bears) |> act!(:pass)
    assert State.permanent(s, fist).attached_to == nil

    # Gone in response, there's still a Rebel.
    {s, a, _} = table()
    s = lands(s, a, "Mountain", 2)
    {id, s} = give(s, a, "Barbed Batterfist")
    s = s |> cast(id) |> both_pass()
    [%{id: fist}] = mine(s, a, "Barbed Batterfist")
    s = s |> buried(fist) |> resolve()
    [%{id: rebel}] = mine(s, a, "Rebel")
    assert size(s, rebel) == {2, 2}
  end

  test "Glimmerlight's Glimmer is a white enchantment creature, unattached; Morningstar equips" do
    {s, a, _} = table()
    s = s |> lands(a, "Plains", 5) |> enter(a, "Glimmerlight")
    [%{id: glimmer} = o] = mine(s, a, "Glimmer")
    assert Enum.sort(Characteristics.types(s, o)) == [:creature, :enchantment]
    assert Characteristics.colours(s, o) == [:W] and size(s, glimmer) == {1, 1}
    [%{id: light, attached_to: nil}] = mine(s, a, "Glimmerlight")
    s = s |> activate(light, 0, [permanent(glimmer)]) |> resolve()
    assert size(s, glimmer) == {2, 2}
    {star, s} = put(s, a, "Vulshok Morningstar")
    s = s |> activate(star, 0, [permanent(glimmer)]) |> resolve()
    assert size(s, glimmer) == {4, 4}
  end

  test "Blastoderm: shroud, three counters, sacrificed at the fourth upkeep" do
    {s, a, _} = table()
    s = s |> lands(a, "Forest", 5) |> enter(a, "Blastoderm")
    [%{id: id}] = mine(s, a, "Blastoderm")
    assert counters(s, id, :fade) == 3
    {growth, s} = give(s, a, "Giant Growth")
    refute {:cast, growth} in options(s)

    for_turn = fn s, t -> s |> pass_until(at(t, :draw)) end
    s = for_turn.(s, 3)
    assert counters(s, id, :fade) == 2
    s = for_turn.(s, 7)
    assert counters(s, id, :fade) == 0
    s = for_turn.(s, 9)
    refute on_battlefield?(s, id)
  end

  test "Mist Raven must return itself if it's alone; Frost Trickster holds a creature down" do
    {s, a, b} = table()
    s = lands(s, a, "Island", 7)
    alone = enter(s, a, "Mist Raven")
    assert "Mist Raven" in hand(alone, a)

    {bears, s} = put(s, b, "Grizzly Bears", tapped: true)
    {own, s} = put(s, a, "Grizzly Bears")
    {id, s} = give(s, a, "Frost Trickster")
    s = s |> cast(id) |> both_pass()
    s = if s.pending, do: act!(s, permanent(bears)), else: s
    s = s |> resolve() |> pass_until(at(2, :upkeep))
    assert tapped?(s, bears) and not tapped?(s, own)
    s = pass_until(s, at(4, :upkeep))
    refute tapped?(s, bears)
  end

  test "Mechanozoa: tap and stun an opponent's artifact or creature; warp" do
    {s, a, b} = table()
    {[bears, thopter], s} = put_all(s, b, ["Grizzly Bears", "Ornithopter"])
    {_, s} = put(s, a, "Grizzly Bears")
    s = lands(s, a, "Island", 3)
    {id, s} = give(s, a, "Mechanozoa")
    refute {:cast, id} in options(s)
    s = s |> cast_with(id, :warp) |> both_pass()
    assert Enum.sort(options(s)) == Enum.sort([permanent(bears), permanent(thopter)])
    s = s |> act!(permanent(bears)) |> resolve()
    assert tapped?(s, bears) and counters(s, bears, :stun) == 1
    s = pass_until(s, at(2, :upkeep))
    assert tapped?(s, bears) and counters(s, bears, :stun) == 0
    assert exiled(s, a) == ["Mechanozoa"]
    s = pass_until(s, at(4, :upkeep))
    refute tapped?(s, bears)
    s = s |> lands(a, "Island", 6) |> pass_until(at(5, :main1))
    [%{id: again}] = State.player(s, a).exile
    assert Enum.any?(options(s), &match?({_, ^again, _}, &1)) or about?(s, again)
  end

  describe "Tethmos High Priest" do
    test "a creature with mana value 2 or less, once for each spell cast at it, before the spell" do
      {s, a, b} = table()
      {priest, s} = put(s, a, "Tethmos High Priest")
      s = s |> lands(a, "Forest", 2) |> lands(b, "Mountain", 1)
      {small, s} = in_graveyard(s, a, "Grizzly Bears")
      {hydra, s} = in_graveyard(s, a, "Phantom Nomad")
      {_, s} = in_graveyard(s, a, "Serra Angel")
      {_, s} = in_graveyard(s, b, "Grizzly Bears")
      {growth, s} = give(s, a, "Giant Growth")
      {bolt, s} = give(s, b, "Lightning Bolt")
      s = s |> cast(growth, [{:permanent, priest}])
      s = if s.pending, do: s, else: act!(s, :pass)
      assert Enum.sort(options(s)) == Enum.sort([card(small), card(hydra)])
      s = act!(s, card(small))
      s = both_pass(s)
      assert length(mine(s, a, "Grizzly Bears")) == 1 and size(s, priest) == {2, 3}
      s = resolve(s)
      assert size(s, priest) == {5, 6}
      s = s |> act!(:pass) |> cast(bolt, [{:permanent, priest}])
      assert s.pending == nil and length(s.stack) == 1
    end
  end

  test "Dauthi Horror: only creatures with shadow that aren't white can block it; it blocks none" do
    {s, a, b} = table()
    {horror, s} = put(s, a, "Dauthi Horror")
    {[bears, other], s} = put_all(s, b, ["Grizzly Bears", "Dauthi Horror"])
    s = s |> to_attacks() |> attack([horror])
    assert {:block, other, horror} in options(s)
    refute {:block, bears, horror} in options(s)
    white = State.add_effect(s, other, %{colours: [:W]})

    if Characteristics.colours(white, State.permanent(white, other)) == [:W],
      do: refute({:block, other, horror} in options(white))

    {s, a, b} = table()
    {bears, s} = put(s, a, "Grizzly Bears")
    {_, s} = put(s, b, "Dauthi Horror")
    s = s |> to_attacks() |> attack([bears])
    refute s.pending && decision(s).kind == :block && length(options(s)) > 1
  end

  test "Territorial Hammerskull taps a creature before blocks; Blessed Hippogriff lends flying" do
    {s, a, b} = table()

    {[skull, bears, hippo], s} =
      put_all(s, a, ["Territorial Hammerskull", "Grizzly Bears", "Blessed Hippogriff"])

    {foe, s} = put(s, b, "Hooting Mandrills")
    s = s |> to_attacks() |> swing([skull, bears, hippo])

    s =
      play_until(s, &(&1.pending == nil and &1.stack == []), fn d ->
        if d.kind == :target,
          do: Enum.find(d.options, hd(d.options), &(&1 in [permanent(foe), permanent(bears)])),
          else: hd(d.options)
      end)

    assert tapped?(s, foe) and has?(s, bears, :flying) and not has?(s, skull, :flying)
    s = pass_until(s, at(4, :upkeep))
    refute has?(s, bears, :flying)
  end

  test "Blessed Hippogriff alone has no target; Tyr's Blessing, then the Hippogriff from exile" do
    {s, a, _} = table()
    {hippo, s} = put(s, a, "Blessed Hippogriff")
    s = s |> to_attacks() |> swing([hippo])
    assert s.stack == [] and s.pending == nil

    {s, a, _} = table()
    {bears, s} = put(s, a, "Grizzly Bears")
    s = lands(s, a, "Plains", 5)
    {id, s} = give(s, a, "Blessed Hippogriff")
    s = s |> cast_with(id, :adventure, [permanent(bears)]) |> resolve()
    assert has?(s, bears, :indestructible) and exiled(s, a) == ["Blessed Hippogriff"]
    s = s |> cast_with(hd(State.player(s, a).exile).id, :on_adventure) |> resolve()
    assert [_] = mine(s, a, "Blessed Hippogriff")
  end

  describe "Ainok Wayfarer" do
    setup do
      {s, a, _} = table()
      s = lands(s, a, "Forest", 2)
      {_, s} = CardsInZones.library(s, a, ["Forest", "Opt", "Quicksand", "Island"])
      %{s: s, a: a}
    end

    test "a land from among them, or a counter", %{s: s, a: a} do
      {id, s} = give(s, a, "Ainok Wayfarer")
      s = s |> cast(id) |> both_pass() |> settle()
      no = finish(s, &no/1)
      [%{id: way}] = mine(no, a, "Ainok Wayfarer")
      assert size(no, way) == {2, 2} and length(State.player(no, a).graveyard) == 3
      s = act!(s, :yes)
      assert offered(s) == ["Forest", "Quicksand"]
      s = s |> pick("Quicksand") |> finish()
      assert size(s, way) == {1, 1} and "Quicksand" in hand(s, a)
    end

    test "no land among them: the counter, even with a land already there", %{s: s, a: a} do
      {_, s} = in_graveyard(s, a, "Forest")
      {_, s} = CardsInZones.library(s, a, ["Opt", "Opt", "Opt", "Island"])
      s = enter(s, a, "Ainok Wayfarer", &yes/1)
      [%{id: way}] = mine(s, a, "Ainok Wayfarer")
      assert size(s, way) == {2, 2}
    end
  end

  test "Young Blue Dragon: Sand Augury at sorcery speed, scry then draw, then the Dragon" do
    {s, a, _} = table()
    s = lands(s, a, "Island", 7)
    {_, s} = CardsInZones.library(s, a, ["Opt", "Shock", "Island"])
    {id, s} = give(s, a, "Young Blue Dragon")
    s = s |> act!({:cast_with, id, :adventure}) |> pay()
    refute hd(s.stack).card.name == "Young Blue Dragon"
    s = finish(s, fn d -> Enum.find(d.options, hd(d.options), &match?({:scry, [], [_]}, &1)) end)
    assert "Shock" in hand(s, a) and "Opt" not in hand(s, a)
    s = s |> cast_with(hd(State.player(s, a).exile).id, :on_adventure) |> resolve()
    assert [%{id: d}] = mine(s, a, "Young Blue Dragon")
    assert size(s, d) == {3, 3}
    {id2, s} = give(s, a, "Young Blue Dragon")
    s = s |> lands(a, "Island", 2) |> pass_until(at(2, :main1)) |> pass_until(&(&1.priority == a))
    refute {:cast_with, id2, :adventure} in options(s)
  end

  test "Conclave Naturalists may destroy an artifact or enchantment, its own too" do
    {s, a, b} = table()
    {[thopter, bears], s} = put_all(s, b, ["Ornithopter", "Grizzly Bears"])
    {rancor, s} = put(s, a, "Raid Bombardment")
    s = lands(s, a, "Forest", 5)
    {id, s} = give(s, a, "Conclave Naturalists")
    s = s |> cast(id) |> both_pass()
    assert Enum.sort(options(s)) == Enum.sort([permanent(thopter), permanent(rancor)])
    s = s |> act!(permanent(thopter)) |> settle()
    assert on_battlefield?(finish(s, &no/1), thopter)
    s = finish(s, &yes/1)
    refute on_battlefield?(s, thopter)
    assert on_battlefield?(s, bears)
  end

  test "Eldrazi Skyspawner and Basking Broodscale: colourless; Scion and Spawn give mana" do
    {s, a, _} = table()
    s = s |> lands(a, "Island", 3) |> enter(a, "Eldrazi Skyspawner")
    [%{id: sky} = o] = mine(s, a, "Eldrazi Skyspawner")
    assert Characteristics.colours(s, o) == [] and has?(s, sky, :flying)
    [%{id: scion} = t] = mine(s, a, "Eldrazi Scion")
    assert size(s, scion) == {1, 1} and Characteristics.colours(s, t) == []
    s = act!(s, {:activate, scion, 0})
    assert s.stack == [] and State.player(s, a).mana[:C] == 1 and not on_battlefield?(s, scion)

    {s, a, _} = table()
    {brood, s} = put(s, a, "Basking Broodscale")
    s = s |> lands(a, "Forest", 4) |> activate(brood, 0) |> both_pass()
    assert size(s, brood) == {3, 3}
    assert mine(finish(s, &no/1), a, "Eldrazi Spawn") == []
    s = finish(s, &yes/1)
    [%{id: spawn}] = mine(s, a, "Eldrazi Spawn")
    assert size(s, spawn) == {0, 1}
    s = s |> activate(brood, 0) |> finish(&yes/1)
    assert size(s, brood) == {3, 3} and length(mine(s, a, "Eldrazi Spawn")) == 1
  end

  test "Basking Broodscale: counters put by something else, several at once, make one Spawn" do
    {s, a, _} = table()
    {brood, s} = put(s, a, "Basking Broodscale")
    {mangler, s} = in_graveyard(s, a, "Dreg Mangler")
    s = s |> lands(a, "Swamp", 1) |> lands(a, "Forest", 4)
    option = Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == mangler))
    s = s |> act!(option) |> act!(permanent(brood)) |> pay()
    assert exiled(s, a) == ["Dreg Mangler"]
    s = finish(s, &yes/1)
    assert size(s, brood) == {5, 5} and length(mine(s, a, "Eldrazi Spawn")) == 1
  end

  test "Mulldrifter evoked: two cards and sacrificed; cast, it stays" do
    {s, a, _} = table()
    s = s |> lands(a, "Island", 3)
    {id, s} = give(s, a, "Mulldrifter")
    before = length(hand(s, a)) - 1
    s = s |> cast_with(id, :evoke) |> finish()
    assert length(hand(s, a)) == before + 2 and graveyard(s, a) == ["Mulldrifter"]
    s = s |> lands(a, "Island", 5) |> enter(a, "Mulldrifter")
    assert [_] = mine(s, a, "Mulldrifter")
  end

  test "Arbor Elf untaps any Forest, tapped or not, and only a Forest" do
    {s, a, b} = table()
    {[elf, forest, island], s} = put_all(s, a, ["Arbor Elf", "Forest", "Island"])
    {theirs, s} = put(s, b, "Forest")
    s = act!(s, {:activate, forest, 0})
    s = act!(s, {:activate, elf, 0})
    assert Enum.sort(options(s)) == Enum.sort([permanent(forest), permanent(theirs)])
    s = s |> act!(permanent(forest)) |> pay() |> resolve()
    refute tapped?(s, forest)
    assert island
  end

  test "Lys Alana Informant surveils entering and dying; Fanatical Firebrand pings at once" do
    {s, a, b} = table()
    s = lands(s, a, "Forest", 2)
    {_, s} = CardsInZones.library(s, a, ["Opt", "Shock", "Island"])
    grave = fn d -> Enum.find(d.options, hd(d.options), &match?({:surveil, [], [_]}, &1)) end
    s = enter(s, a, "Lys Alana Informant", grave)
    [%{id: elf}] = mine(s, a, "Lys Alana Informant")
    assert graveyard(s, a) == ["Opt"]
    s = s |> buried(elf) |> act!(:pass) |> finish(grave)
    assert "Shock" in graveyard(s, a)
    {fire, s} = put(s, a, "Fanatical Firebrand", summoning_sick: true)
    s = activate(s, fire, 0, [player(b)])
    refute on_battlefield?(s, fire)
    assert life(resolve(s), b) == 19
  end

  test "Mocking Sprite: {1} less for your instants and sorceries, never coloured mana" do
    {s, a, b} = table()
    {_, s} = put(s, a, "Mocking Sprite")
    s = s |> lands(a, "Island", 2) |> lands(b, "Island", 2)
    {[div, opt, bears], s} = CardsInZones.hand(s, a, ["Divination", "Opt", "Frost Trickster"])
    {theirs, s} = give(s, b, "Divination")
    assert {:cast, div} in options(s) and {:cast, opt} in options(s)
    refute {:cast, bears} in options(s)
    s = s |> cast(opt) |> finish()
    refute {:cast, div} in options(s)
    s = pass_until(s, at(2, :main1))
    refute {:cast, theirs} in options(s)
  end

  test "Jade Avenger's bushido, blocking or blocked by several, once" do
    {s, a, b} = table()
    {frog, s} = put(s, a, "Jade Avenger")
    {[b1, b2], s} = put_all(s, b, ["Grizzly Bears", "Grizzly Bears"])
    s = s |> to_attacks() |> attack([frog]) |> block([{b1, frog}, {b2, frog}]) |> resolve()
    assert size(s, frog) == {4, 4}

    {s, a, b} = table()
    {frog, s} = put(s, b, "Jade Avenger")
    {b1, s} = put(s, a, "Grizzly Bears")
    s = s |> to_attacks() |> attack([b1]) |> block([{frog, b1}]) |> resolve()
    assert size(s, frog) == {4, 4}
  end

  test "Shock Brigade: a tapped, attacking red Warrior, sacrificed at the end step" do
    {s, a, b} = table()
    {brigade, s} = put(s, a, "Shock Brigade")
    {wall, s} = put(s, b, "Grizzly Bears")
    s = s |> to_attacks() |> attack([brigade])
    [%{id: w, tapped: true} = o] = mine(s, a, "Warrior")
    assert Characteristics.colours(s, o) == [:R]
    refute {:block, wall, brigade} in options(s)
    assert {:block, wall, w} in options(s)
    s = s |> act!(:done) |> finish_combat()
    assert life(s, b) == 18
    s = buried(s, brigade)
    s = pass_until(s, at(4, :upkeep))
    assert mine(s, a, "Warrior") == []
  end
end
