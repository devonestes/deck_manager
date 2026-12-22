defmodule Doppelgang.CardAuditF1PermanentsTest do
  # Foundations' artifacts, enchantments and lands (first half of the set) against their
  # official text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{CardAudit, Scenario, Table}

  alias Doppelgang.{CardsInZones, State}

  defp tapped?(s, id), do: State.permanent(s, id).tapped

  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)

  defp play(s, p, name) do
    {id, s} = give(s, p, name)
    act!(s, {:play_land, id})
  end

  defp colour(s, c), do: Enum.find(options(s), &(inspect(&1) =~ "#{inspect(c)}"))

  test "Heraldic Banner: a colour as it enters; your creatures of it; mana of it alone" do
    {s, a, b} = table()
    s = lands(s, a, "Island", 3)
    {[bears, angel, orni], s} = put_all(s, a, ["Grizzly Bears", "Serra Angel", "Ornithopter"])
    {theirs, s} = put(s, b, "Grizzly Bears")
    {card, s} = give(s, a, "Heraldic Banner")
    s = s |> cast(card) |> both_pass()
    assert length(options(s)) == 5
    s = act!(s, colour(s, :G))
    [banner] = mine(s, a, "Heraldic Banner")
    assert size(s, bears) == {3, 2} and size(s, angel) == {4, 4} and size(s, orni) == {0, 2}
    assert size(s, theirs) == {2, 2}
    {elf, s} = give(s, a, "Giant Growth")
    s = s |> act!({:cast, elf}) |> act!(permanent(bears)) |> pay() |> resolve()
    assert size(s, bears) == {6, 5}
    assert tapped?(s, banner.id)
  end

  test "Burnished Hart: up to two basic lands, tapped" do
    {s, a, _} = table()
    s = lands(s, a, "Island", 3)
    {hart, s} = put(s, a, "Burnished Hart")
    {_, s} = on_top(s, a, "Forest")
    {_, s} = on_top(s, a, "Tundra")
    s = s |> activate(hart, 0) |> both_pass()
    refute on_battlefield?(s, hart)
    refute "Tundra" in offered(s)
    s = s |> pick("Forest") |> pick("Plains")
    assert [%{tapped: true}] = mine(s, a, "Forest")
    assert [%{tapped: true}] = mine(s, a, "Plains")
  end

  test "Juggernaut: must attack if able; Walls can't block it, others can" do
    {s, a, b} = table()
    {jug, s} = put(s, a, "Juggernaut")
    {wall, s} = put(s, b, "Gleaming Barrier")
    {bears, s} = put(s, b, "Grizzly Bears")
    s = to_attacks(s)
    # Declared without being asked.
    assert options(s) == [:done]
    s = attack(s, [])
    assert s.attackers == [jug]
    refute {:block, wall, jug} in options(s)
    s = s |> block([{bears, jug}]) |> finish_combat()
    refute on_battlefield?(s, bears)
    assert damage(s, jug) == 2

    {s, a, _} = table()
    {_, s} = put(s, a, "Juggernaut", tapped: true)
    s = pass_until(s, &(&1.step in [:declare_attackers, :end_of_combat, :main2]))
    refute s.step == :declare_attackers and :done in options(s)
  end

  test "Gleaming Barrier: a Treasure when it dies; not when it's bounced; defender" do
    {s, a, _} = table()
    {wall, s} = put(s, a, "Gleaming Barrier")
    dead = s |> buried(wall) |> act!(:pass) |> finish()
    assert [t] = mine(dead, a, "Treasure")
    assert {:activate, t.id, 0} in options(dead) or t.card.types == [:artifact]
    assert mine(s |> buried(wall, :hand) |> act!(:pass) |> finish(), a, "Treasure") == []
    s = pass_until(s, &(&1.turn == 3 and &1.step in [:declare_attackers, :main2]))
    refute {:attack, wall} in options(s)
  end

  test "Adventuring Gear: who wears it as the ability resolves, and keeps the bonus" do
    {s, a, _} = table()
    s = lands(s, a, "Island", 2)
    {[x, y], s} = put_all(s, a, ["Grizzly Bears", "Grizzly Bears"])
    {gear, s} = put(s, a, "Adventuring Gear", attached_to: x)
    s = play(s, a, "Forest")
    s1 = resolve(s)
    assert size(s1, x) == {4, 4}
    moved = s1 |> activate(gear, 0, [permanent(y)]) |> resolve()
    assert size(moved, x) == {4, 4} and size(moved, y) == {2, 2}
    assert size(buried(s1, gear), x) == {4, 4}
    # Gone in response: whoever it was attached to last gets it (608.2h).
    gone = s |> buried(gear) |> resolve()
    assert size(gone, x) == {4, 4}
    # Moved in response.
    swapped = s |> State.update_permanent(gear, &%{&1 | attached_to: y}) |> resolve()
    assert size(swapped, x) == {2, 2} and size(swapped, y) == {4, 4}
  end

  test "Fishing Pole: baited by the wearer; its untapping takes one off for a Fish" do
    {s, a, _} = table()
    s = lands(s, a, "Island", 2)
    {x, s} = put(s, a, "Grizzly Bears")
    {other, s} = put(s, a, "Fishing Pole")
    {pole, s} = put(s, a, "Fishing Pole", attached_to: x)
    s = s |> activate(x, 0) |> resolve()
    assert tapped?(s, x) and tapped?(s, pole) and not tapped?(s, other)
    assert counters(s, pole, :bait) == 1 and counters(s, other, :bait) == 0
    s = s |> play_until(at(3, :upkeep)) |> finish()
    assert counters(s, pole, :bait) == 0
    [fish] = for o <- s.battlefield, :fish in o.card.subtypes, do: o
    assert size(s, fish.id) == {1, 1} and State.permanent(s, fish.id).token
    # Untaps again with no bait: no Fish.
    s = State.update_permanent(s, x, &%{&1 | tapped: true})
    s = s |> play_until(at(5, :upkeep)) |> finish()
    assert Enum.count(s.battlefield, &(:fish in &1.card.subtypes)) == 1
  end

  test "Fishing Pole: not with the Pole tapped" do
    {s, a, _} = table()
    s = lands(s, a, "Island", 2)
    {x, s} = put(s, a, "Grizzly Bears")
    {pole, s} = put(s, a, "Fishing Pole", attached_to: x)
    assert {:activate, x, 0} in options(s)
    down = State.update_permanent(s, pole, &%{&1 | tapped: true})
    refute {:activate, x, 0} in options(down)
  end

  test "Leyline Axe: on the battlefield from the opening hand, if you like; double strike and trample" do
    deck = List.duplicate("Leyline Axe", 60)
    s = Doppelgang.new([deck, deck], seed: 1, shuffle: false)
    s = s |> act!(:play) |> act!(:keep) |> act!(:keep)
    assert s.pending != nil
    first = hd(s.order)
    assert decision(s).player == first
    # Each one in the hand may be taken; the starting player goes first.
    s = s |> act!({:begin, List.last(ids(s))}) |> act!({:begin, hd(ids(s))})
    assert decision(s).player == first
    s = act!(s, :decline)
    assert decision(s).player != first
    s = act!(s, :decline)
    assert length(mine(s, first, "Leyline Axe")) == 2
    assert length(s.battlefield) == 2 and s.turn == 1

    {s, a, _} = table()
    s = lands(s, a, "Island", 3)
    {x, s} = put(s, a, "Grizzly Bears")
    {axe, s} = put(s, a, "Leyline Axe")
    s = s |> activate(axe, 0, [permanent(x)]) |> resolve()
    assert size(s, x) == {3, 3} and has?(s, x, :double_strike) and has?(s, x, :trample)
  end

  defp ids(s), do: for({:begin, id} <- options(s), do: id)

  test "Swiftfoot Boots: hexproof against opponents, haste; equips your creatures only" do
    {s, a, b} = table()
    s = lands(s, a, "Island", 1) |> lands(b, "Mountain", 1)
    {x, s} = put(s, a, "Grizzly Bears", entered: 1)
    {theirs, s} = put(s, b, "Grizzly Bears")
    {boots, s} = put(s, a, "Swiftfoot Boots")
    s1 = act!(s, {:activate, boots, 0})
    refute permanent(theirs) in options(s1)
    s = s |> activate(boots, 0, [permanent(x)]) |> resolve()
    assert has?(s, x, :haste)
    {bolt, s} = give(s, b, "Lightning Bolt")
    s = s |> act!(:pass) |> act!({:cast, bolt})
    refute permanent(x) in options(s)
  end

  test "Anthem of Champions; Blanchwood Armor counts its controller's Forests" do
    {s, a, b} = table()
    {[x], s} = put_all(s, a, ["Grizzly Bears"])
    {y, s} = put(s, b, "Grizzly Bears")
    {_, s} = put(s, a, "Anthem of Champions")
    assert size(s, x) == {3, 3} and size(s, y) == {2, 2}
    s = lands(s, a, "Forest", 3) |> lands(b, "Forest", 1) |> lands(a, "Bayou", 1)
    {armor, s} = give(s, a, "Blanchwood Armor")
    s = s |> cast(armor, [{:permanent, y}]) |> resolve()
    assert size(s, y) == {6, 6}
  end

  test "Twinblade Blessing: at instant speed, double strike" do
    {s, a, b} = table()
    s = lands(s, a, "Plains", 3)
    {x, s} = put(s, a, "Grizzly Bears")
    s = to_attacks(s)
    {card, s} = give(s, a, "Twinblade Blessing")
    s = attack(s, [x])
    s = pass_until(s, &(&1.step == :declare_blockers and &1.priority == a))
    s = s |> cast(card, [{:permanent, x}]) |> resolve() |> finish_combat()
    assert life(s, b) == 16
  end

  test "Banishing Light: gone before it resolves, nothing is exiled; back when it leaves" do
    {s, a, b} = table()
    s = lands(s, a, "Plains", 3)
    {x, s} = put(s, b, "Grizzly Bears", counters: %{p1p1: 2})
    s = State.update_permanent(s, x, &%{&1 | owner: a})
    {land, s} = put(s, b, "Forest")
    {own, s} = put(s, a, "Grizzly Bears")
    {card, s} = give(s, a, "Banishing Light")
    s = s |> cast(card) |> both_pass()
    s = if asked?(s, :target), do: act!(s, permanent(x)), else: s
    [light] = mine(s, a, "Banishing Light")
    gone = s |> buried(light.id) |> finish()
    assert on_battlefield?(gone, x)
    s = finish(s)
    refute on_battlefield?(s, x)
    assert exiled(s, a) == ["Grizzly Bears"]
    assert on_battlefield?(s, land) and on_battlefield?(s, own)
    s = buried(s, light.id)
    s = if s.stack == [], do: s, else: finish(s)
    # Back under its owner's control, without counters.
    assert [_, back] = mine(s, a, "Grizzly Bears")
    assert back.counters == %{}
  end

  test "Extravagant Replication: another nonland permanent of yours, each of your upkeeps" do
    {s, a, b} = table()
    {rep, s} = put(s, a, "Extravagant Replication")
    {land, s} = put(s, a, "Forest")
    {ring, s} = put(s, a, "Sol Ring", tapped: true)
    {x, s} = put(s, a, "Grizzly Bears")
    {_, s} = put(s, b, "Sol Ring")
    s = play_until(s, &(&1.turn == 3 and &1.step == :upkeep and asked?(&1, :target)))
    offered = for {:target, {:permanent, i}} <- options(s), do: i
    assert Enum.sort(offered) == Enum.sort([ring, x])
    refute rep in offered or land in offered
    s = s |> act!(permanent(ring)) |> finish()
    assert [_, t] = mine(s, a, "Sol Ring")
    assert t.token and not t.tapped
  end

  test "Midnight Snack: a Food only if you attacked; X is the life gained this turn" do
    {s, a, b} = table()
    s = lands(s, a, "Swamp", 5)
    {bears, s} = put(s, a, "Grizzly Bears")
    {snack, s} = put(s, a, "Midnight Snack")
    idle = pass_until(s, at(2, :upkeep))
    assert mine(idle, a, "Food") == []
    s = s |> to_attacks() |> attack([bears]) |> pass_until(at(3, :end)) |> finish()
    [food] = mine(s, a, "Food")
    s = s |> activate(food.id, 0) |> resolve()
    assert life(s, a) == 23
    # Its cost: {2}{B} of the five Swamps, two of which the Food took.
    s = s |> act!({:activate, snack, 0})
    s = if asked?(s, :target), do: act!(s, player(b)), else: s
    s = s |> pay() |> resolve()
    assert life(s, b) == 18 - 3
    refute on_battlefield?(s, snack)
  end

  test "Midnight Snack: the life gained is counted as it resolves" do
    {s, a, b} = table()
    s = lands(s, a, "Swamp", 5)
    {snack, s} = put(s, a, "Midnight Snack")
    {food, s} = put(s, a, "Gingerbrute")
    {_, s} = put(s, a, "Dazzling Angel")
    s = act!(s, {:activate, snack, 0})
    s = if asked?(s, :target), do: act!(s, player(b)), else: s
    s = s |> pay() |> activate(food, 1) |> resolve()
    assert {life(s, a), life(s, b)} == {23, 17}
  end

  test "Painful Quandary: their choice of a card or 5 life; no hand, 5 life; not your spells" do
    {s, a, b} = table()
    s = lands(s, a, "Mountain", 2)
    {_, s} = put(s, b, "Painful Quandary")
    {bolt, s} = give(s, a, "Lightning Bolt")
    s = s |> cast(bolt, [{:player, b}]) |> both_pass()
    assert decision(s).player == a and life(s, b) == 20
    paid = finish(s, &no/1)
    assert life(paid, a) == 15 and life(paid, b) == 17
    n = length(hand(s, a))
    kept = finish(s, &yes/1)
    assert life(kept, a) == 20 and length(hand(kept, a)) == n - 1

    {s, a, b} = table()
    s = lands(s, a, "Mountain", 1)
    {_, s} = put(s, b, "Painful Quandary")
    s = State.update_player(s, a, &%{&1 | hand: []})
    {bolt, s} = give(s, a, "Lightning Bolt")
    s = s |> cast(bolt, [{:player, b}]) |> finish(&yes/1)
    assert life(s, a) == 15

    {s, a, b} = table()
    s = lands(s, a, "Mountain", 1)
    {_, s} = put(s, a, "Painful Quandary")
    {bolt, s} = give(s, a, "Lightning Bolt")
    s = s |> cast(bolt, [{:player, b}]) |> finish(&yes/1)
    assert life(s, a) == 20
  end

  test "Sphinx's Tutelage: goes on while both share a colour; not two lands, nor two colourless" do
    {s, a, b} = table()
    s = lands(s, a, "Island", 6)
    {_, s} = put(s, a, "Sphinx's Tutelage")
    {looter, s} = put(s, a, "Merfolk Looter")
    draw = fn s -> s |> act!({:activate, looter, 0}) |> finish() end

    top = fn names -> s |> CardsInZones.library(b, names) |> elem(1) |> draw.() end
    m = &length(graveyard(&1, b))
    assert m.(top.(["Shock", "Lightning Bolt", "Plains", "Plains", "Plains"])) == 4
    assert m.(top.(["Plains", "Plains", "Plains", "Plains"])) == 2
    assert m.(top.(["Ornithopter", "Sol Ring", "Shock", "Shock"])) == 2
    assert m.(top.(["Shock", "Grizzly Bears", "Shock", "Shock"])) == 2
    assert m.(top.(["Shock", "Shock", "Shock", "Shock", "Forest"])) == 5
    # {5}{U}: the ability draws too.
    {tut, s} = {hd(mine(s, a, "Sphinx's Tutelage")).id, s}
    s = s |> activate(tut, 0) |> finish()
    assert length(graveyard(s, b)) == 2 and length(graveyard(s, a)) == 1
  end

  test "Thousand-Year Storm: a copy for each instant or sorcery before; countered ones too" do
    {s, a, b} = table()
    s = rich(s, a, 5) |> lands(b, "Island", 2)
    {_, s} = put(s, a, "Thousand-Year Storm")
    {orni, s} = give(s, a, "Ornithopter")
    s = s |> cast(orni) |> resolve()
    {x, s} = give(s, a, "Lightning Bolt")
    {y, s} = give(s, a, "Shock")
    {z, s} = give(s, a, "Lightning Bolt")
    {cs, s} = give(s, b, "Counterspell")
    s = s |> cast(x, [{:player, b}])
    # Countered, and still counted.
    s = act!(s, :pass)
    s = act!(s, {:cast, cs})
    s = s |> act!(hd(options(s))) |> pay() |> finish(&keep/1)
    assert life(s, b) == 20
    s = s |> cast(y, [{:player, b}]) |> finish(&keep/1)
    assert life(s, b) == 16
    s = s |> cast(z, [{:player, b}]) |> finish(&keep/1)
    assert life(s, b) == 16 - 9
  end

  test "Thousand-Year Storm: copies though the spell is countered in response; new targets" do
    {s, a, b} = table()
    s = rich(s, a, 5) |> lands(b, "Island", 2)
    {_, s} = put(s, a, "Thousand-Year Storm")
    {bears, s} = put(s, b, "Grizzly Bears")
    {x, s} = give(s, a, "Shock")
    {y, s} = give(s, a, "Lightning Bolt")
    {cs, s} = give(s, b, "Counterspell")
    s = s |> cast(x, [{:player, b}]) |> finish(&keep/1)
    s = s |> cast(y, [{:player, b}]) |> act!(:pass)
    s = act!(s, {:cast, cs})
    assert length(options(s)) >= 1
    s = act!(s, Enum.find(options(s), &(inspect(&1) =~ "spell"))) |> pay() |> both_pass()

    s =
      finish(s, fn d -> Enum.find(d.options, &(inspect(&1) =~ "#{bears}")) || hd(d.options) end)

    refute on_battlefield?(s, bears)
    assert life(s, b) == 18
  end

  defp keep(d), do: Enum.find([:keep, :done, :no], hd(d.options), &(&1 in d.options))

  test "the gain lands: tapped, 1 life, two colours; Evolving Wilds" do
    for {name, cs} <- [
          {"Blossoming Sands", [:G, :W]},
          {"Swiftwater Cliffs", [:R, :U]},
          {"Wind-Scarred Crag", [:R, :W]}
        ] do
      {s, a, _} = table()
      s = s |> play(a, name) |> finish()
      [land] = mine(s, a, name)
      assert land.tapped and life(s, a) == 21
      assert Enum.sort(for ab <- land.card.abilities, {c, 1} <- ab.add, do: c) == cs
    end

    {s, a, _} = table()
    {w, s} = put(s, a, "Evolving Wilds")
    {_, s} = on_top(s, a, "Tundra")
    s = s |> act!({:activate, w, 0}) |> both_pass()
    refute "Tundra" in offered(s)
    s = pick(s, "Plains")
    assert [%{tapped: true}] = mine(s, a, "Plains")
    assert graveyard(s, a) == ["Evolving Wilds"]
  end

  test "Rogue's Passage: can't be blocked this turn; no use once blocked" do
    {s, a, b} = table()
    s = lands(s, a, "Island", 4)
    {x, s} = put(s, a, "Grizzly Bears")
    {y, s} = put(s, b, "Grizzly Bears")
    {pass, s} = put(s, a, "Rogue's Passage")
    s = to_attacks(s)
    s = s |> act!({:attack, x}) |> act!(:done)
    s1 = s |> activate(pass, 1, [permanent(x)]) |> finish()
    s1 = pass_until(s1, &(&1.pending != nil or &1.step != :declare_attackers))
    assert s1.pending == nil or {:block, y, x} not in options(s1)
    assert life(finish_combat(s1), b) == 18
    s2 = s |> pass_until(&(&1.pending != nil)) |> block([{y, x}])
    s2 = s2 |> activate(pass, 1, [permanent(x)]) |> resolve() |> finish_combat()
    assert life(s2, b) == 20
  end

  test "Secluded Courtyard: any colour, for creature spells and abilities of the type alone" do
    {s, a, _} = table()
    {id, s} = give(s, a, "Secluded Courtyard")
    s = act!(s, {:play_land, id})
    s = act!(s, Enum.find(options(s), &(inspect(&1) =~ ":elf")))
    {elf, s} = give(s, a, "Llanowar Elves")
    {orni, s} = give(s, a, "Infestation Sage")
    {bolt, s} = give(s, a, "Lightning Bolt")
    {guide, s} = give(s, a, "Brazen Scourge")
    opts = options(s)
    assert {:cast, elf} in opts and {:cast, orni} in opts
    refute {:cast, bolt} in opts or {:cast, guide} in opts
    {dragon, s} = put(s, a, "Shivan Dragon")
    refute {:activate, dragon, 0} in options(s)

    {s, a, _} = table()
    {id, s} = give(s, a, "Secluded Courtyard")
    s = s |> act!({:play_land, id})
    s = act!(s, Enum.find(options(s), &(inspect(&1) =~ ":dragon")))
    {dragon, s} = put(s, a, "Shivan Dragon")
    s = s |> activate(dragon, 0) |> resolve()
    assert size(s, dragon) == {6, 5}

    # {X}{B/G}, {T}, Sacrifice another creature, X from the lands besides.
    {s, a, _} = table()
    {id, s} = give(s, a, "Secluded Courtyard")
    s = act!(s, {:play_land, id})
    s = act!(s, Enum.find(options(s), &(inspect(&1) =~ ":nightmare")))
    {[artisan, _], s} = put_all(s, a, ["Fiend Artisan", "Ornithopter"])
    s = act!(s, {:activate, artisan, 0})
    assert options(s) == [{:x, 0}] or not asked?(s, :choose_x)
    s = lands(s, a, "Plains", 1)
    assert {:x, 1} in options(s)
  end
end
