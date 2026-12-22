defmodule Doppelgang.CardAuditO1ArtifactsTest do
  # The 100 Ornithopters cube's artifacts and Equipment, against their official text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{CardAudit, Scenario, Table}

  alias Doppelgang.{Card, Characteristics, State}

  defp activations(s, id),
    do:
      for(
        o <- options(s),
        elem_or_nil(o, 0) == :activate,
        elem(o, 1) == id,
        uniq: true,
        do: elem(o, 2)
      )

  defp elem_or_nil(o, i), do: if(is_tuple(o), do: elem(o, i))

  defp none(d), do: if(:no_target in d.options, do: :no_target, else: no(d))

  # A mana ability of `id` whose cost takes one of `ids`.
  defp with_cost(s, id, i, cost), do: act!(s, {:activate, id, i, [cost]})
  defp mana(s, p), do: State.player(s, p).mana
  defp attached(s, id), do: State.permanent(s, id).attached_to

  defp equipped(s, p, name, host, attrs \\ []),
    do: put(s, p, name, Keyword.put(attrs, :attached_to, host))

  # The first player's second turn, about to attack.
  defp attacking(s, ids), do: s |> to_attacks() |> attack(ids)

  describe "altars, Station, Bloom, Drum" do
    test "Ashnod's Altar: two colourless for a creature, a summoning-sick one or a token, no other's" do
      {s, a, b} = table()
      {altar, s} = put(s, a, "Ashnod's Altar")
      {_, s} = put(s, b, "Grizzly Bears")
      assert activations(s, altar) == []
      {raise, s} = give(s, a, "Raise the Alarm")
      s = s |> lands(a, "Plains", 2) |> cast(raise) |> both_pass()
      s = with_cost(s, altar, 0, hd(mine(s, a, "Soldier")).id)
      assert mana(s, a) == %{C: 2}
      assert s.stack == []
      assert length(mine(s, a, "Soldier")) == 1
    end

    test "Phyrexian Altar: one of any colour, the sacrificed creature chosen" do
      {s, a, _} = table()
      {altar, s} = put(s, a, "Phyrexian Altar")
      {ids, s} = put_all(s, a, ["Grizzly Bears", "Serra Angel"])
      assert length(activations(s, altar)) == 5
      assert {:activate, altar, 3, [List.last(ids)]} in options(s)
      s = with_cost(s, altar, 3, hd(ids))
      assert mana(s, a) == %{R: 1}
      refute on_battlefield?(s, hd(ids))
    end

    test "Blasting Station: a damage for tapping and a creature, untapped by any creature entering" do
      {s, a, b} = table()
      {station, s} = put(s, a, "Blasting Station")
      {bears, s} = put(s, a, "Grizzly Bears")
      {angel, s} = put(s, b, "Serra Angel")
      s = act!(s, {:activate, station, 0})
      assert permanent(angel) in options(s) and player(b) in options(s)
      s = s |> act!(permanent(angel))
      s = if asked?(s, :sacrifice), do: act!(s, hd(options(s))), else: s
      refute on_battlefield?(s, bears)
      s = both_pass(s)
      assert damage(s, angel) == 1
      assert State.permanent(s, station).tapped
      # Two creatures of the opponent's: a trigger each, and it may be declined.
      {raise, s} = give(s, b, "Raise the Alarm")
      s = s |> lands(b, "Plains", 2) |> act!(:pass) |> cast(raise) |> both_pass()
      assert length(s.stack) == 2
      s = both_pass(s)
      assert asked?(s, :may) and decision(s).player == a
      s = act!(s, :no)
      assert State.permanent(s, station).tapped
      s = s |> both_pass() |> act!(:yes)
      refute State.permanent(s, station).tapped
    end

    test "Lotus Bloom: no casting it from hand; suspended three turns, then free, then three mana" do
      {s, a, _} = start()
      s = pass_until(s, at(1, :main1))
      {bloom, s} = give(s, a, "Lotus Bloom")
      s = rich(s, a)
      refute {:cast, bloom} in options(s)
      s = act!(s, {:suspend, bloom})
      assert s.stack == []
      s = pass_until(s, &(&1.turn == 7 and &1.pending != nil))
      assert asked?(s, :may)
      s = act!(s, :yes)
      s = play_until(s, &(&1.stack == [] and &1.pending == nil))
      [%{id: id}] = mine(s, a, "Lotus Bloom")
      s = act!(s, {:activate, id, 2})
      assert mana(s, a) == %{B: 3}
      assert graveyard(s, a) |> Enum.member?("Lotus Bloom")
    end

    test "Lotus Bloom suspended may be declined, and stays in exile" do
      {s, a, _} = start()
      s = pass_until(s, at(1, :main1))
      {bloom, s} = give(s, a, "Lotus Bloom")
      s = s |> act!({:suspend, bloom}) |> pass_until(&(&1.turn == 7 and &1.pending != nil))
      s = act!(s, :no)
      assert mine(s, a, "Lotus Bloom") == []
      s = pass_until(s, at(9, :main1))
      assert for(o <- State.player(s, a).exile, do: o.card.name) == ["Lotus Bloom"]
    end

    test "Springleaf Drum: taps itself and any untapped creature, a summoning-sick one too" do
      {s, a, _} = table()
      {drum, s} = put(s, a, "Springleaf Drum")
      {bears, s} = put(s, a, "Grizzly Bears", tapped: true)
      assert activations(s, drum) == []
      {raise, s} = give(s, a, "Raise the Alarm")
      s = s |> lands(a, "Plains", 2) |> cast(raise) |> both_pass()
      refute {:activate, drum, 1, [bears]} in options(s)
      s = with_cost(s, drum, 1, hd(mine(s, a, "Soldier")).id)
      assert mana(s, a) == %{U: 1}
      assert Enum.count(mine(s, a, "Soldier"), & &1.tapped) == 1
      assert State.permanent(s, drum).tapped and State.permanent(s, bears).tapped
    end

    test "Ornithopter is a free 0/2 flier" do
      {s, a, _} = table()
      {card, s} = give(s, a, "Ornithopter")
      s = s |> cast(card) |> both_pass()
      [%{id: id}] = mine(s, a, "Ornithopter")
      assert size(s, id) == {0, 2} and has?(s, id, :flying)
    end
  end

  describe "Dowsing Device" do
    test "the Device itself enters: one of yours gets +1/+0 and haste, no transforming below four" do
      {s, a, b} = table()
      {bears, s} = put(s, a, "Grizzly Bears")
      {theirs, s} = put(s, b, "Serra Angel")
      {_, s} = put_all(s, a, ["Mind Stone", "Mind Stone"])
      {card, s} = give(s, a, "Dowsing Device")
      s = s |> lands(a, "Mountain", 2) |> cast(card) |> both_pass()
      refute permanent(theirs) in options(s)
      s = s |> act!(permanent(bears)) |> both_pass()
      assert size(s, bears) == {3, 2} and has?(s, bears, :haste)
      assert [device] = mine(s, a, "Dowsing Device")
      s = pass_until(s, at(2, :upkeep))
      assert size(s, bears) == {2, 2}
      # An opponent's artifact doesn't count or trigger.
      {ornithopter, s} = give(s, b, "Ornithopter")
      s = s |> pass_until(at(2, :main1)) |> cast(ornithopter) |> both_pass()
      assert s.stack == []
      assert State.permanent(s, device.id).card.name == "Dowsing Device"
    end

    test "with four artifacts it turns over without a target too, into a colourless land" do
      {s, a, _} = table()
      {device, s} = put(s, a, "Dowsing Device")
      {_, s} = put_all(s, a, ["Mind Stone", "Mind Stone"])
      {card, s} = give(s, a, "Ornithopter")
      s = s |> cast(card) |> both_pass()
      s = if asked?(s, :target), do: act!(s, none(decision(s))), else: s
      s = finish(s, &none/1)
      grotto = State.permanent(s, device)
      assert grotto.card.name == "Geode Grotto"
      assert Characteristics.types(s, grotto) == [:land]
      assert Characteristics.colours(s, grotto) == []
      assert Card.mana_value(grotto.card) == 2
      # A land: played no artifact of yours sees anything any more.
      {bears, s} = put(s, a, "Grizzly Bears")
      s = lands(s, a, "Mountain", 3)
      s = activate(s, device, 1, [permanent(bears)])
      # X as it resolves: Mind Stone, Mind Stone, Ornithopter.
      s = both_pass(s)
      assert size(s, bears) == {5, 2} and has?(s, bears, :haste)
    end

    test "two artifacts at once: it turns over once, not back" do
      {s, a, _} = table()
      {device, s} = put(s, a, "Dowsing Device")
      {_, s} = put_all(s, a, ["Mind Stone", "Mind Stone", "Mind Stone"])
      {one, s} = give(s, a, "Ornithopter")
      s = s |> cast(one) |> both_pass()
      s = if asked?(s, :target), do: act!(s, none(decision(s))), else: s
      # With the first trigger waiting, another artifact: a second.
      {anew, s} = in_graveyard(s, a, "Ornithopter")
      s = s |> State.put_onto_battlefield(a, :graveyard, anew) |> elem(1)
      s = finish(s, &none/1)
      assert State.permanent(s, device).card.name == "Geode Grotto"
    end

    test "Geode Grotto only at sorcery speed" do
      {s, a, _} = table()
      {grotto, s} = put(s, a, "Geode Grotto")
      {_, s} = put(s, a, "Grizzly Bears")
      s = lands(s, a, "Mountain", 3)
      assert 1 in activations(s, grotto)
      s = pass_until(s, at(1, :end))
      refute 1 in activations(s, grotto)
    end
  end

  describe "Equipment" do
    test "Bloodforged Battle-Axe: an unattached token copy with all its abilities, no combat damage no token" do
      {s, a, b} = start()
      {angel, s} = put(s, a, "Serra Angel")
      {axe, s} = equipped(s, a, "Bloodforged Battle-Axe", angel)
      assert size(s, angel) == {6, 4}
      life = life(s, b)
      s = s |> attacking([angel]) |> finish_combat() |> settle()
      assert life(s, b) == life - 6
      [copy] = mine(s, a, "Bloodforged Battle-Axe") |> Enum.reject(&(&1.id == axe))
      assert copy.attached_to == nil and copy.token
      # The copy makes copies too.
      s = lands(s, a, "Mountain", 2)
      s = pass_until(s, at(3, :main2))
      s = s |> activate(copy.id, 0, [permanent(angel)]) |> both_pass()
      assert size(s, angel) == {8, 4}
      s = pass_until(s, &(&1.turn == 5 and &1.step == :declare_attackers))
      s = s |> attack([angel]) |> finish_combat() |> finish()
      assert length(mine(s, a, "Bloodforged Battle-Axe")) == 4
    end

    test "Chainsaw: 3 damage to up to one; a counter for creatures dying together, one each time" do
      {s, a, b} = table()
      {bears, s} = put(s, b, "Grizzly Bears")
      {angel, s} = put(s, a, "Serra Angel")
      {card, s} = give(s, a, "Chainsaw")
      s = s |> lands(a, "Mountain", 5) |> cast(card) |> both_pass()
      assert permanent(angel) in options(s)
      s = s |> act!(permanent(bears)) |> both_pass()
      refute on_battlefield?(s, bears)
      [%{id: saw}] = mine(s, a, "Chainsaw")
      s = finish(s)
      assert counters(s, saw, :rev) == 1
      {_, s} = put_all(s, b, ["Grizzly Bears", "Grizzly Bears", "Grizzly Bears"])
      {rage, s} = give(s, a, "Day of Judgment")
      s = s |> lands(a, "Plains", 4) |> cast(rage) |> finish()
      assert counters(s, saw, :rev) == 2
      {bears, s} = put(s, a, "Grizzly Bears")
      s = s |> activate(saw, 0, [permanent(bears)]) |> both_pass()
      assert size(s, bears) == {4, 2}
    end

    test "Chainsaw enters without a target" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Grizzly Bears")
      {card, s} = give(s, a, "Chainsaw")
      s = s |> lands(a, "Mountain", 2) |> cast(card) |> both_pass()
      s = s |> act!(none(decision(s))) |> finish()
      assert length(mine(s, a, "Grizzly Bears")) == 1
    end

    test "Cranial Plating counts itself and all your artifacts, and moves at instant speed for {B}{B}" do
      {s, a, b} = table()
      {[one, two], s} = put_all(s, a, ["Grizzly Bears", "Grizzly Bears"])
      {plating, s} = equipped(s, a, "Cranial Plating", one)
      assert size(s, one) == {3, 2}
      {_, s} = put_all(s, a, ["Ornithopter", "Mind Stone"])
      {_, s} = put(s, b, "Mind Stone")
      {theirs, s} = put(s, b, "Grizzly Bears")
      assert size(s, one) == {5, 2}
      s = s |> lands(a, "Swamp", 2) |> pass_until(at(2, :upkeep))
      s = if s.priority == a, do: s, else: act!(s, :pass)
      assert activations(s, plating) == [0]
      s = act!(s, {:activate, plating, 0})
      refute permanent(theirs) in options(s)
      s = s |> act!(permanent(two)) |> pay() |> both_pass()
      assert attached(s, plating) == two and size(s, two) == {5, 2}
    end

    test "Loxodon Warhammer: +3/+0, trample and lifelink" do
      {s, a, b} = start()
      {bears, s} = put(s, a, "Grizzly Bears")
      {blocker, s} = put(s, b, "Grizzly Bears")
      {_, s} = equipped(s, a, "Loxodon Warhammer", bears)
      s = s |> attacking([bears]) |> block([{blocker, bears}])

      s =
        finish_combat(s, fn o ->
          Enum.find(o, &match?({:assign, [{^blocker, 2} | _]}, &1)) || hd(o)
        end)

      assert life(s, a) == 25 and life(s, b) == 17
    end

    test "Paradise Mantle: mana from the equipped creature, not from a summoning-sick one" do
      {s, a, _} = table()
      {bears, s} = put(s, a, "Grizzly Bears")
      {mantle, s} = give(s, a, "Paradise Mantle")
      s = s |> lands(a, "Mountain", 1) |> cast(mantle) |> both_pass()
      [%{id: mantle}] = mine(s, a, "Paradise Mantle")
      s = s |> activate(mantle, 0, [permanent(bears)]) |> both_pass()
      s = act!(s, {:activate, bears, 4})
      assert mana(s, a) == %{G: 1}
      assert activations(s, bears) == []
      {raise, s} = give(s, a, "Raise the Alarm")
      s = s |> lands(a, "Plains", 3) |> cast(raise) |> both_pass()
      [%{id: soldier} | _] = mine(s, a, "Soldier")
      s = s |> activate(mantle, 0, [permanent(soldier)]) |> both_pass()
      assert activations(s, soldier) == []
    end

    test "Strength-Testing Hammer: the die's X, and a card only if its power is then the greatest" do
      for {other, draws?} <- [{"Grizzly Bears", true}, {"Colossal Dreadmaw", :maybe}] do
        {s, a, b} = start()
        {bears, s} = put(s, a, "Grizzly Bears")
        {_, s} = put(s, b, other)
        {_, s} = equipped(s, a, "Strength-Testing Hammer", bears)
        s = to_attacks(s)
        hand = length(hand(s, a))
        s = s |> act!({:attack, bears}) |> act!(:done) |> both_pass()
        {power, 2} = size(s, bears)
        assert power in 3..8
        draws? = if draws? == :maybe, do: power >= 6, else: draws?
        assert length(hand(s, a)) == hand + if(draws?, do: 1, else: 0)
      end
    end

    test "Transmogrant's Crown: a card when the equipped creature dies, equipped for {2} or {B}" do
      {s, a, _} = table()
      {bears, s} = put(s, a, "Grizzly Bears")
      {crown, s} = put(s, a, "Transmogrant's Crown")
      s = lands(s, a, "Swamp", 1)
      assert activations(s, crown) == [1]
      s = s |> activate(crown, 1, [permanent(bears)]) |> both_pass()
      assert size(s, bears) == {4, 2}
      {bolt, s} = give(s, a, "Lightning Bolt")
      hand = length(hand(s, a))
      s = s |> lands(a, "Mountain", 1) |> cast(bolt, [{:permanent, bears}]) |> finish()
      assert length(hand(s, a)) == hand
      assert attached(s, crown) == nil
      # Returned to hand is not dying.
      {bears, s} = put(s, a, "Grizzly Bears")
      s = State.update_permanent(s, crown, &%{&1 | attached_to: bears})
      {unsummon, s} = give(s, a, "Unsummon")
      hand = length(hand(s, a))
      s = s |> lands(a, "Island", 1) |> cast(unsummon, [{:permanent, bears}]) |> finish()
      assert length(hand(s, a)) == hand
    end
  end

  describe "Grafted Wargear" do
    setup do
      {s, a, b} = table()
      {[one, two], s} = put_all(s, a, ["Grizzly Bears", "Serra Angel"])
      {gear, s} = put(s, a, "Grafted Wargear")
      s = s |> activate(gear, 0, [permanent(one)]) |> both_pass()
      assert size(s, one) == {5, 4}
      {:ok, s: s, a: a, b: b, one: one, two: two, gear: gear}
    end

    test "moved to another creature, the first is sacrificed", c do
      s = c.s |> activate(c.gear, 0, [permanent(c.two)]) |> finish()
      refute on_battlefield?(s, c.one)
      assert attached(s, c.gear) == c.two and size(s, c.two) == {7, 6}
    end

    test "equipped again to the same creature nothing happens", c do
      s = c.s |> activate(c.gear, 0, [permanent(c.one)]) |> finish()
      assert on_battlefield?(s, c.one) and attached(s, c.gear) == c.one
    end

    test "the Wargear leaves: the creature is sacrificed", c do
      for {name, land} <- [{"Disenchant", "Plains"}, {"Hurkyl's Recall", "Island"}] do
        {spell, s} = give(c.s, c.a, name)
        target = if name == "Disenchant", do: {:permanent, c.gear}, else: {:player, c.a}
        s = s |> lands(c.a, land, 2) |> cast(spell, [target]) |> finish()
        refute on_battlefield?(s, c.gear)
        refute on_battlefield?(s, c.one), name
        assert graveyard(s, c.a) |> Enum.member?("Grizzly Bears")
      end
    end

    test "the creature leaves first: nothing more, and one you don't control isn't sacrificed",
         c do
      {bolt, s} = give(c.s, c.a, "Swords to Plowshares")
      s = s |> lands(c.a, "Plains", 1) |> cast(bolt, [{:permanent, c.one}]) |> finish()
      assert on_battlefield?(s, c.two)
      assert attached(s, c.gear) == nil
      {theirs, s} = put(s, c.b, "Grizzly Bears")
      s = State.update_permanent(s, c.gear, &%{&1 | attached_to: theirs})
      s = s |> activate(c.gear, 0, [permanent(c.two)]) |> finish()
      assert on_battlefield?(s, theirs)
    end
  end

  describe "legendary Equipment" do
    test "Embercleave: {1} less for each attacker of yours, attached as it enters, at instant speed" do
      {s, a, b} = start()
      {[one, two], s} = put_all(s, a, ["Grizzly Bears", "Grizzly Bears"])
      s = s |> lands(a, "Mountain", 4) |> to_attacks()
      {card, s} = give(s, a, "Embercleave")
      s = s |> act!({:attack, one})
      s = s |> act!({:attack, two}) |> act!(:done)
      assert {:cast, card} in options(s)
      s = s |> cast(card) |> both_pass()
      s = s |> act!(permanent(one)) |> both_pass()
      assert size(s, one) == {3, 3}
      assert has?(s, one, :double_strike) and has?(s, one, :trample)
      s = finish_combat(s)
      assert life(s, b) == 20 - 6 - 2
    end

    test "Embercleave costs no less than {R}{R}, and no less out of combat" do
      {s, a, _} = start()
      {ids, s} = put_all(s, a, List.duplicate("Grizzly Bears", 6))
      s = s |> lands(a, "Mountain", 1) |> lands(a, "Island", 4) |> pass_until(at(3, :main1))
      {card, s} = give(s, a, "Embercleave")
      refute {:cast, card} in options(s)
      s = to_attacks(s)
      s = Enum.reduce(ids, s, &act!(&2, {:attack, &1})) |> act!(:done)
      refute {:cast, card} in options(s)
      s = lands(s, a, "Mountain", 1)
      assert {:cast, card} in options(s)
    end

    test "Orcrist: a Treasure for each creature of the type chosen as it resolves" do
      {s, a, b} = start()
      {[bears, _, _], s} = put_all(s, a, ["Grizzly Bears", "Grizzly Bears", "Serra Angel"])
      {_, s} = put(s, b, "Grizzly Bears")
      {_, s} = equipped(s, a, "Orcrist, Goblin-cleaver", bears)
      assert size(s, bears) == {4, 4} and has?(s, bears, :trample)
      s = s |> attacking([bears])
      s = s |> block([]) |> pass_until(&(&1.stack != [])) |> both_pass()
      s = act!(s, Enum.find(options(s), &(elem(&1, tuple_size(&1) - 1) == :bear)))
      assert length(mine(s, a, "Treasure")) == 2
    end
  end

  describe "Chronicle of Victory and Paradox Engine" do
    test "Chronicle: the chosen type's creatures grow, spells of it draw, even countered" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Chronicle of Victory")
      s = s |> lands(a, "Forest", 10) |> cast(card) |> both_pass()
      assert asked?(s, :creature_type)
      refute {:creature_type, :artifact} in options(s)
      {mine, s} = put(s, a, "Grizzly Bears")
      {theirs, s} = put(s, b, "Grizzly Bears")
      {angel, s} = put(s, a, "Serra Angel")
      s = act!(s, {:creature_type, :bear})
      assert size(s, mine) == {4, 4} and has?(s, mine, :first_strike) and has?(s, mine, :trample)
      assert size(s, theirs) == {2, 2} and size(s, angel) == {4, 4}
      {bears, s} = give(s, a, "Grizzly Bears")
      {growth, s} = give(s, a, "Giant Growth")
      {counter, s} = give(s, b, "Counterspell")
      hand = length(hand(s, a))
      s = s |> lands(b, "Island", 2) |> cast(bears)
      assert length(s.stack) == 2
      spell = Enum.find(s.stack, &(&1.ability == nil)).id
      s = s |> act!(:pass) |> cast(counter, [{:spell, spell}]) |> both_pass()
      assert graveyard(s, a) == ["Grizzly Bears"]
      s = finish(s)
      assert length(hand(s, a)) == hand
      s = cast(s, growth, [{:permanent, mine}])
      assert length(s.stack) == 1
    end

    test "Paradox Engine: any spell of yours untaps your nonland permanents, before it resolves" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Paradox Engine")
      {stone, s} = put(s, a, "Mind Stone", tapped: true)
      {theirs, s} = put(s, b, "Mind Stone", tapped: true)
      s = lands(s, a, "Mountain", 1)
      [%{id: mountain}] = mine(s, a, "Mountain")
      {bolt, s} = give(s, a, "Lightning Bolt")
      s = cast(s, bolt, [{:player, b}])
      assert length(s.stack) == 2
      s = both_pass(s)
      assert life(s, b) == 20
      refute State.permanent(s, stone).tapped
      assert State.permanent(s, theirs).tapped and State.permanent(s, mountain).tapped
    end
  end

  describe "The Aetherspark" do
    test "enters with four loyalty, and may be attacked unattached" do
      {s, a, _} = table()
      {card, s} = give(s, a, "The Aetherspark")
      s = s |> lands(a, "Plains", 4) |> cast(card) |> both_pass()
      [%{id: spark}] = mine(s, a, "The Aetherspark")
      assert counters(s, spark, :loyalty) == 4
      # +1 without a target.
      s = act!(s, {:activate, spark, 0})
      s = if asked?(s, :target), do: act!(s, none(decision(s))), else: s
      s = finish(s)
      assert counters(s, spark, :loyalty) == 5 and attached(s, spark) == nil
      # Once a turn.
      assert activations(s, spark) == []
    end

    test "gains loyalty for combat damage to a creature too, only on your turn" do
      {s, a, b} = start()
      {bears, s} = put(s, a, "Grizzly Bears")
      {blocker, s} = put(s, b, "Serra Angel")
      {spark, s} = equipped(s, a, "The Aetherspark", bears, counters: %{loyalty: 4})
      s = s |> attacking([bears]) |> block([{blocker, bears}]) |> finish_combat() |> finish()
      assert counters(s, spark, :loyalty) == 6
      assert attached(s, spark) == nil
      # Blocking on the opponent's turn: nothing.
      {bears, s} = put(s, a, "Serra Angel")
      s = State.update_permanent(s, spark, &%{&1 | attached_to: bears})
      {attacker, s} = put(s, b, "Grizzly Bears")
      s = pass_until(s, &(&1.turn == 4 and &1.step == :declare_attackers))
      refute Enum.any?(options(s), &match?({:attack, _, ^spark}, &1))
      s = s |> attack([attacker]) |> block([{bears, attacker}]) |> finish_combat() |> finish()
      assert counters(s, spark, :loyalty) == 6
    end
  end
end
