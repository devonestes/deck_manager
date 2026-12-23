defmodule Doppelgang.NeoW3VehiclesTest do
  # Vehicles, their pilots, Auras and Tezzeret of Kamigawa: Neon Dynasty, against their text and
  # rulings.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp perm(id), do: {:target, {:permanent, id}}
  defp targets(s), do: for({:target, t} <- options(s), do: t)
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp tokens(s, p), do: for(o <- s.battlefield, o.token, o.controller == p, do: o)
  defp tapped?(s, id), do: State.permanent(s, id).tapped
  defp creature?(s, id), do: Characteristics.creature?(s, State.permanent(s, id))
  defp subtypes(s, id), do: Characteristics.subtypes(s, State.permanent(s, id))
  defp kill(s, id), do: State.destroy(s, State.permanent(s, id))

  defp crew(s, vehicle, index, creatures) do
    Enum.reduce(creatures, act!(s, {:activate, vehicle, index}), &act!(&2, {:tap, &1}))
  end

  describe "Mobilizer Mech" do
    test "crewed, another Vehicle becomes a creature too, which isn't crewing it" do
      {s, a, _} = table()
      {mech, s} = put(s, a, "Mobilizer Mech")
      {other, s} = put(s, a, "Mobilizer Mech")
      {angel, s} = put(s, a, "Serra Angel")
      s = s |> crew(mech, 0, [angel]) |> act!(:pass) |> act!(:pass)
      assert creature?(s, mech)
      assert targets(s) == [{:permanent, other}]
      s = s |> act!(perm(other)) |> resolve()
      assert creature?(s, other) and size(s, other) == {3, 4}
      assert s.pending == nil and s.stack == []
      s = pass_until(s, at(2, :upkeep))
      refute creature?(s, mech) or creature?(s, other)
    end
  end

  describe "Mindlink Mech" do
    setup do
      {s, a, b} = table()
      {mech, s} = put(s, a, "Mindlink Mech")
      {elf, s} = put(s, a, "Llanowar Elves")
      {bears, s} = put(s, a, "Grizzly Bears")
      %{s: s, a: a, b: b, mech: mech, elf: elf, bears: bears}
    end

    test "copies a creature that crewed it, still a 4/3 flying Vehicle, until end of turn", c do
      s = c.s |> crew(c.mech, 0, [c.elf]) |> act!(:pass) |> act!(:pass)
      assert targets(s) == [{:permanent, c.elf}]
      s = s |> act!(perm(c.elf)) |> resolve()
      o = State.permanent(s, c.mech)
      assert Characteristics.name(s, o) == "Llanowar Elves"
      assert size(s, c.mech) == {4, 3} and has?(s, c.mech, :flying)
      assert :vehicle in subtypes(s, c.mech) and :elf in subtypes(s, c.mech)
      assert creature?(s, c.mech) and :artifact in Characteristics.types(s, o)
      s = pass_until(s, at(2, :upkeep))
      o = State.permanent(s, c.mech)
      assert Characteristics.name(s, o) == "Mindlink Mech"
      refute creature?(s, c.mech)
    end

    test "only the first time each turn, and not a legendary creature", c do
      {boss, s} = put(c.s, c.a, "Greasefang, Okiba Boss")
      s = s |> crew(c.mech, 0, [boss]) |> act!(:pass) |> act!(:pass)
      assert s.stack == [] and s.pending == nil
      s = s |> crew(c.mech, 0, [c.bears]) |> resolve()
      assert s.pending == nil
      assert Characteristics.name(s, State.permanent(s, c.mech)) == "Mindlink Mech"
    end
  end

  describe "Mukotai Soulripper" do
    test "attacking, a sacrifice gives it a counter and menace" do
      {s, a, _} = start()
      {ripper, s} = put(s, a, "Mukotai Soulripper")
      {bears, s} = put(s, a, "Grizzly Bears")
      {thopter, s} = put(s, a, "Ornithopter")
      s = pass_until(s, at(3, :main1)) |> crew(ripper, 0, [bears]) |> resolve()
      s = s |> to_attacks() |> act!({:attack, ripper}) |> act!(:done)
      s = s |> act!(:pass) |> act!(:pass) |> act!(:yes)
      # Another artifact or creature: not itself.
      assert Enum.sort(options(s)) == Enum.sort([{:sacrifice, bears}, {:sacrifice, thopter}])
      s = act!(s, {:sacrifice, thopter})
      assert size(s, ripper) == {5, 4} and has?(s, ripper, :menace)
      s = pass_until(s, at(4, :upkeep))
      refute has?(s, ripper, :menace)
      assert counters(s, ripper, :p1p1) == 1
    end
  end

  describe "Kitsune Ace" do
    test "a Vehicle attacking gains first strike, or the Ace untaps" do
      {s, a, _} = start()
      {copter, s} = put(s, a, "Mobilizer Mech")
      {ace, s} = put(s, a, "Kitsune Ace")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = pass_until(s, at(3, :main1)) |> crew(copter, 0, [ace, bears]) |> finish()
      s = s |> to_attacks() |> act!({:attack, copter}) |> act!(:done)
      assert decision(s).kind == :choose_modes
      strike = s |> act!({:modes, [0]}) |> resolve()
      assert has?(strike, copter, :first_strike)
      assert tapped?(strike, ace)
      untap = s |> act!({:modes, [1]}) |> resolve()
      refute has?(untap, copter, :first_strike) or tapped?(untap, ace)
      assert tapped?(untap, bears)
    end
  end

  describe "Greasefang, Okiba Boss" do
    test "a Vehicle for the turn, back to its owner's hand at your end step" do
      {s, a, _} = start()
      {boss, s} = put(s, a, "Greasefang, Okiba Boss")
      {card, s} = in_graveyard(s, a, "Mobilizer Mech")
      {_, s} = in_graveyard(s, a, "Grizzly Bears")
      s = pass_until(s, &(&1.pending != nil and &1.step == :beginning_of_combat))
      assert targets(s) == [{:card, card}]
      s = s |> act!({:target, {:card, card}}) |> resolve()
      [mech] = mine(s, a, "Mobilizer Mech")
      assert has?(s, mech.id, :haste)
      # 4 power crews it, and it can attack this turn.
      s = s |> crew(mech.id, 0, [boss]) |> resolve()
      s = s |> pass_until(&(&1.step == :declare_attackers and &1.pending != nil))
      assert {:attack, mech.id} in options(s)
      s = pass_until(s, at(1, :end))
      s = resolve(s)
      assert mine(s, a, "Mobilizer Mech") == []
      assert "Mobilizer Mech" in hand(s, a)
    end

    test "gone in the meantime, nothing comes back" do
      {s, a, _} = start()
      {_, s} = put(s, a, "Greasefang, Okiba Boss")
      {card, s} = in_graveyard(s, a, "Mobilizer Mech")
      s = pass_until(s, &(&1.pending != nil and &1.step == :beginning_of_combat))
      s = s |> act!({:target, {:card, card}}) |> resolve()
      [mech] = mine(s, a, "Mobilizer Mech")
      s = s |> kill(mech.id) |> pass_until(at(1, :end)) |> resolve()
      assert graveyard(s, a) == ["Mobilizer Mech"]
    end
  end

  describe "Mechtitan Core" do
    setup do
      {s, a, b} = table()
      {core, s} = put(s, a, "Mechtitan Core")
      {ids, s} = put_all(s, a, ["Ornithopter", "Mobilizer Mech", "Automated Artificer"])
      {token, s} = put(s, a, "Ornithopter", token: true)
      %{s: rich(s, a), a: a, b: b, core: core, ids: ids, token: token}
    end

    test "four others are exiled for it: artifact creatures and Vehicles only", c do
      {bears, s} = put(c.s, c.a, "Grizzly Bears")
      {box, s} = put(s, c.a, "Mirror Box")
      s = act!(s, {:activate, c.core, 0})
      assert decision(s).kind == :exile_cost
      ids = for {:exile, id} <- options(s), do: id
      assert Enum.sort(ids) == Enum.sort([c.token | c.ids])
      refute bears in ids or box in ids or c.core in ids

      {_, three} = State.leave_battlefield(c.s, State.permanent(c.s, c.token), :exile)
      refute {:activate, c.core, 0} in options(three)
    end

    test "Mechtitan, and what it was made of back when it leaves, but the Core", c do
      s = act!(c.s, {:activate, c.core, 0})
      s = Enum.reduce([c.token | c.ids], s, &act!(&2, {:exile, &1})) |> pay()
      assert length(exiled(s, c.a)) == 4 and "Mechtitan Core" in exiled(s, c.a)
      s = resolve(s)
      [titan] = tokens(s, c.a)
      assert size(s, titan.id) == {10, 10}
      for k <- ~w(flying vigilance trample lifelink haste)a, do: assert(has?(s, titan.id, k))
      assert length(Characteristics.colours(s, titan)) == 5
      assert :legendary in Characteristics.supertypes(s, titan)

      s = s |> kill(titan.id) |> act!(:pass) |> resolve()
      assert exiled(s, c.a) == ["Mechtitan Core"]

      back =
        for n <- ["Ornithopter", "Mobilizer Mech", "Automated Artificer"], do: mine(s, c.a, n)

      assert [[%{tapped: true}], [%{tapped: true}], [%{tapped: true}]] = back
      assert tokens(s, c.a) == []
    end
  end

  describe "Born to Drive" do
    test "counts creatures and Vehicles once each, only while it's on a creature" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Born to Drive")
      {bears, s} = put(s, a, "Grizzly Bears")
      {mech, s} = put(s, a, "Mobilizer Mech")
      {_, s} = put(s, b, "Grizzly Bears")
      {angel, s} = put(s, a, "Serra Angel")
      s = rich(s, a)
      on = s |> cast(card, [{:permanent, bears}]) |> resolve()
      assert size(on, bears) == {5, 5}

      s = s |> cast(card, [{:permanent, mech}]) |> resolve()
      refute creature?(s, mech)
      s = s |> crew(mech, 0, [angel]) |> finish()
      assert size(s, mech) == {6, 7}
    end

    test "channelled, two Pilots that crew with 2 more power" do
      {s, a, _} = table()
      {card, s} = give(s, a, "Born to Drive")
      {mech, s} = put(s, a, "Mobilizer Mech")
      s = s |> rich(a) |> act!({:activate_in_hand, card, 0}) |> pay() |> resolve()
      assert [one, _two] = tokens(s, a)
      assert size(s, one.id) == {1, 1}
      s = crew(s, mech, 0, [one.id])
      assert s.pending == nil
      s = finish(s)
      assert creature?(s, mech)
    end
  end

  describe "Careful Cultivation" do
    test "a creature gets +1/+3, reach and {T}: Add {G}{G}; an artifact that isn't one nothing" do
      {s, a, _} = table()
      {card, s} = give(s, a, "Careful Cultivation")
      {bears, s} = put(s, a, "Grizzly Bears")
      {box, s} = put(s, a, "Mirror Box")
      s = lands(s, a, "Forest", 3)
      on = s |> cast(card, [{:permanent, bears}]) |> resolve()
      # (Mirror Box says nothing of a lone Bear.)
      assert size(on, bears) == {3, 5} and has?(on, bears, :reach)
      assert [{:activate, ^bears, i}] = for({:activate, ^bears, _} = o <- options(on), do: o)
      on = act!(on, {:activate, bears, i})
      assert State.player(on, a).mana == %{G: 2}

      s = s |> cast(card, [{:permanent, box}]) |> resolve()
      refute Enum.any?(options(s), &match?({:activate, ^box, _}, &1))
    end
  end

  test "Grafted Growth: a counter, and the land makes two mana of one colour" do
    {s, a, _} = table()
    {card, s} = give(s, a, "Grafted Growth")
    {mech, s} = put(s, a, "Mobilizer Mech")
    s = lands(s, a, "Forest", 3)
    {land, s} = put(s, a, "Plains")

    s =
      s |> cast(card, [{:permanent, land}]) |> act!(:pass) |> act!(:pass)

    assert targets(s) == [{:permanent, mech}]
    s = s |> act!(perm(mech)) |> resolve()
    assert counters(s, mech, :p1p1) == 1
    {serra, s} = give(s, a, "Doom Blade")
    {_, s} = put(s, a, "Grizzly Bears")
    assert {:cast, serra} in options(s)
    ways = for {:activate, ^land, _} = o <- options(s), do: State.player(act!(s, o), a).mana
    assert %{B: 2} in ways and %{G: 2} in ways and %{W: 1} in ways
  end

  describe "Historian's Wisdom" do
    test "draws on the creature with the greatest power, tied or alone" do
      for {name, drawn} <- [{"Serra Angel", 1}, {"Grizzly Bears", 0}] do
        {s, a, b} = table()
        {card, s} = give(s, a, "Historian's Wisdom")
        {host, s} = put(s, a, name)
        # With +2/+1 the Bears have 4 power.
        {_, s} = put(s, b, if(drawn == 1, do: "Grizzly Bears", else: "Brambleback Brute"))
        {_, s} = put(s, b, if(drawn == 1, do: "Grizzly Bears", else: "Chitin Gravestalker"))
        s = s |> rich(a) |> cast(card, [{:permanent, host}]) |> resolve()
        assert length(hand(s, a)) == drawn + 7
        {p, t} = if drawn == 1, do: {6, 5}, else: {4, 3}
        assert size(s, host) == {p, t}
      end
    end

    test "checked again as it resolves" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Historian's Wisdom")
      {host, s} = put(s, a, "Grizzly Bears")
      s = s |> rich(a) |> cast(card, [{:permanent, host}]) |> act!(:pass) |> act!(:pass)
      assert [_] = s.stack
      {_, s} = put(s, b, "Chitin Gravestalker")
      n = length(hand(s, a))
      assert length(hand(resolve(s), a)) == n
    end
  end

  describe "Intercessor's Arrest" do
    test "no attacking, blocking, crewing or activating but for mana" do
      {s, a, b} = start()
      {elf, s} = put(s, a, "Llanowar Elves")
      {mech, s} = put(s, a, "Mindlink Mech")
      {welder, s} = put(s, a, "Bronze Cudgels")
      {one, s} = put(s, b, "Intercessor's Arrest")
      {two, s} = put(s, b, "Intercessor's Arrest")

      s =
        s
        |> State.set_attached(one, elf)
        |> State.set_attached(two, welder)
        |> lands(a, "Plains", 3)

      s = pass_until(s, at(3, :main1))
      assert {:activate, elf, 0} in options(s)
      refute {:activate, mech, 0} in options(s)
      refute Enum.any?(options(s), &match?({:activate, ^welder, _}, &1))
      {bears, s} = put(s, a, "Grizzly Bears")
      s = act!(s, {:activate, mech, 0})
      assert options(s) == [{:tap, bears}]
      s = s |> act!({:tap, bears}) |> finish() |> to_attacks()
      refute {:attack, elf} in options(s)
    end

    test "a planeswalker's loyalty abilities" do
      {s, a, b} = table()
      {tez, s} = put(s, a, "Tezzeret, Betrayer of Flesh", counters: %{loyalty: 4})
      assert {:activate, tez, 0} in options(s)
      {aura, s} = put(s, b, "Intercessor's Arrest")
      s = State.set_attached(s, aura, tez)
      refute {:activate, tez, 0} in options(s)
    end
  end

  describe "Tamiyo's Compleation" do
    test "at instant speed: tapped, without abilities, and it doesn't untap" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Tamiyo's Compleation")
      {angel, s} = put(s, b, "Serra Angel")
      s = s |> rich(a) |> cast(card, [{:permanent, angel}]) |> resolve()
      assert tapped?(s, angel)
      refute has?(s, angel, :flying)
      assert size(s, angel) == {4, 4}
      s = pass_until(s, at(2, :main1))
      assert tapped?(s, angel)
    end

    test "an Equipment comes off, and can't be equipped again" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Tamiyo's Compleation")
      {bears, s} = put(s, b, "Grizzly Bears")
      {blade, s} = put(s, b, "Enormous Energy Blade")
      s = s |> State.set_attached(blade, bears) |> rich(a) |> rich(b)
      assert size(s, bears) == {6, 2}
      s = s |> cast(card, [{:permanent, blade}]) |> resolve()
      assert State.permanent(s, blade).attached_to == nil and tapped?(s, blade)
      assert size(s, bears) == {2, 2}
      s = pass_until(s, at(2, :main1))
      refute Enum.any?(options(s), &match?({:activate, ^blade, _}, &1))
    end

    test "an Equipment with reconfigure is a creature again, and can't be attached any more" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Tamiyo's Compleation")
      {bears, s} = put(s, b, "Grizzly Bears")
      {chip, s} = put(s, b, "The Reality Chip")
      s = s |> State.set_attached(chip, bears) |> rich(a)
      on = s |> cast(card, [{:permanent, chip}])
      # Still attached, and no creature, until the trigger resolves.
      on = on |> act!(:pass) |> act!(:pass)
      assert State.permanent(on, chip).attached_to == bears
      refute creature?(on, chip)
      on = resolve(on)
      assert State.permanent(on, chip).attached_to == nil and creature?(on, chip)
      assert State.permanent(State.set_attached(on, chip, bears), chip).attached_to == nil
    end

    test "only an Equipment is unattached: an Aura's host keeps other things" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Tamiyo's Compleation")
      {bears, s} = put(s, b, "Grizzly Bears")
      {blade, s} = put(s, b, "Enormous Energy Blade")
      s = s |> State.set_attached(blade, bears) |> rich(a)
      s = s |> cast(card, [{:permanent, bears}]) |> resolve()
      assert State.permanent(s, blade).attached_to == bears
      assert size(s, bears) == {6, 2}
    end
  end

  describe "Crackling and Harmonious Emergence" do
    test "the land is a creature with haste and still a land" do
      for {name, size, keywords} <- [
            {"Crackling Emergence", {3, 3}, [:haste]},
            {"Harmonious Emergence", {4, 5}, [:haste, :vigilance]}
          ] do
        {s, a, b} = table()
        {card, s} = give(s, a, name)
        {theirs, s} = put(s, b, "Forest")
        s = rich(s, a)
        {land, s} = put(s, a, "Forest", summoning_sick: true)
        s = act!(s, {:cast, card})
        refute {:permanent, theirs} in targets(s)
        s = s |> act!(perm(land)) |> pay() |> resolve()
        assert size(s, land) == size
        assert Enum.all?(keywords, &has?(s, land, &1))
        assert Enum.sort(Characteristics.types(s, State.permanent(s, land))) == [:creature, :land]
        assert :forest in subtypes(s, land) and :spirit in subtypes(s, land)
        assert {:activate, land, 0} in options(s)
      end
    end

    test "destroyed, the Aura is sacrificed instead and the land stays, as damage does too" do
      {s, a, b} = table()
      {land, s} = put(s, a, "Forest")
      {aura, s} = put(s, a, "Crackling Emergence")
      s = State.set_attached(s, aura, land)
      {blade, s} = give(s, b, "Doom Blade")
      {bolt, s} = give(s, b, "Lightning Bolt")
      s = s |> rich(b) |> act!(:pass)

      for card <- [blade, bolt] do
        s = s |> cast(card, [{:permanent, land}]) |> resolve()
        assert on_battlefield?(s, land)
        refute on_battlefield?(s, aura)
        assert graveyard(s, a) == ["Crackling Emergence"]
        assert has?(s, land, :indestructible)
        refute creature?(s, land)
        s = pass_until(s, at(2, :upkeep))
        refute has?(s, land, :indestructible)
      end
    end
  end

  describe "Tezzeret, Betrayer of Flesh" do
    defp tezzeret(s, p, n), do: put(s, p, "Tezzeret, Betrayer of Flesh", counters: %{loyalty: n})

    test "the first ability of an artifact each turn costs {2} less" do
      {s, a, _} = table()
      {_, s} = tezzeret(s, a, 4)
      {blade, s} = put(s, a, "Enormous Energy Blade")
      {katana, s} = put(s, a, "Ancestral Katana")
      {bears, s} = put(s, a, "Grizzly Bears")
      # Nothing to pay with: equip {2} is free, equip {3} isn't.
      assert {:activate, blade, 0} in options(s)
      refute {:activate, katana, 0} in options(s)
      # A creature's mana ability isn't an artifact's.
      {elf, s} = put(s, a, "Llanowar Elves")
      s = act!(s, {:activate, elf, 0})
      s = s |> activate(blade, 0, [perm(bears)]) |> resolve()
      assert State.permanent(s, blade).attached_to == bears
      refute {:activate, katana, 0} in options(s)
      # On the next turn it's the first again.
      {plains, s} = put(s, a, "Plains", tapped: true)
      s = pass_until(s, at(3, :main1))
      assert {:activate, katana, 0} in options(s)
      s = activate(s, katana, 0, [perm(bears)])
      assert Enum.count([elf, plains], &tapped?(s, &1)) == 1
    end

    test "a mana ability of an artifact is the first, too" do
      for {source, first?} <- [{"Mind Stone", true}, {"Mountain", false}] do
        {s, a, _} = table()
        {_, s} = tezzeret(s, a, 4)
        {blade, s} = put(s, a, "Enormous Energy Blade")
        {_, s} = put(s, a, "Grizzly Bears")
        {source, s} = put(s, a, source)
        s = act!(s, {:activate, source, 0})
        assert {:activate, blade, 0} in options(s) != first?
      end
    end

    test "+1: discard two cards or one artifact card" do
      {s, a, _} = table()
      {tez, s} = tezzeret(s, a, 4)
      {_, s} = give(s, a, "Ornithopter")
      n = length(hand(s, a))
      s = s |> act!({:activate, tez, 0}) |> resolve()
      assert decision(s).kind == :may
      yes = s |> act!(:yes) |> finish()
      assert length(hand(yes, a)) == n + 1
      assert graveyard(yes, a) == ["Ornithopter"]
      no = s |> act!(:no) |> finish()
      assert length(hand(no, a)) == n
      assert counters(no, tez, :loyalty) == 5
    end

    test "-2: an artifact is a 4/4 for good, a Vehicle as printed" do
      {s, a, _} = table()
      {tez, s} = tezzeret(s, a, 4)
      {box, s} = put(s, a, "Bronze Cudgels")
      {mech, s} = put(s, a, "Mobilizer Mech")
      one = s |> act!({:activate, tez, 1}) |> act!(perm(box)) |> resolve()
      assert size(one, box) == {4, 4}
      assert :equipment in subtypes(one, box)
      one = pass_until(one, at(2, :main1))
      assert size(one, box) == {4, 4}

      two = s |> act!({:activate, tez, 1}) |> act!(perm(mech)) |> resolve()
      assert creature?(two, mech) and size(two, mech) == {3, 4}
      # Not crewed.
      assert two.stack == [] and two.pending == nil
    end

    test "-6: an emblem that draws as your artifacts become tapped" do
      {s, a, _} = table()
      {tez, s} = tezzeret(s, a, 6)
      {stone, s} = put(s, a, "Mind Stone")
      s = s |> act!({:activate, tez, 2}) |> resolve()
      refute on_battlefield?(s, tez)
      n = length(hand(s, a))
      s = s |> act!({:activate, stone, 0}) |> resolve()
      assert length(hand(s, a)) == n + 1
    end
  end
end
