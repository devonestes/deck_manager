defmodule Doppelgang.NeoW1SpellsTest do
  # Kamigawa: Neon Dynasty: "an artifact and an enchantment", additional costs, the Marches,
  # removal and draw spells, against their official text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp perm(id), do: {:target, {:permanent, id}}
  defp targets(s), do: for({:target, t} <- options(s), do: t)
  defp names(s, p, zone), do: for(o <- Map.fetch!(State.player(s, p), zone), do: o.card.name)
  defp tapped(s, p), do: Enum.count(s.battlefield, &(&1.controller == p and &1.tapped))

  # `table/0` with a Mind Stone and/or an Oblivion Ring for the first player.
  defp with_permanents(names) do
    {s, a, b} = table()
    {_, s} = put_all(s, a, names)
    {s, a, b}
  end

  @both ["Mind Stone", "Oblivion Ring"]

  defp until(s, step), do: pass_until(s, &(&1.step == step and &1.turn == s.turn))

  # Takes the option asked for of each kind of decision, else the first.
  defp answering(answers), do: fn d -> Map.get(answers, d.kind, hd(d.options)) end

  defp castable?(s, id), do: {:cast, id} in options(s)

  describe "an artifact and an enchantment" do
    test "Assassin's Ink costs {1} less for each" do
      for {names, lands} <- [{[], 4}, {["Mind Stone"], 3}, {["Oblivion Ring"], 3}, {@both, 2}] do
        {s, a, b} = with_permanents(names)
        {bears, s} = put(s, b, "Grizzly Bears")
        {ink, s} = give(s, a, "Assassin's Ink")
        # The Mind Stone makes mana of its own: tapped.
        s = State.put_battlefield(s, Enum.map(s.battlefield, &%{&1 | tapped: true}))
        short = lands(s, a, "Swamp", lands - 1)
        refute castable?(short, ink)
        s = lands(s, a, "Swamp", lands)
        s = s |> cast(ink, [{:permanent, bears}]) |> resolve()
        refute on_battlefield?(s, bears)
      end
    end

    test "Banishing Slash: up to one target, the Samurai with both only" do
      for {names, made} <- [{@both, 1}, {["Mind Stone"], 0}, {["Bow of Nylea"], 1}] do
        {s, a, b} = with_permanents(names)
        {bears, s} = put(s, b, "Grizzly Bears", tapped: true)
        {untapped, s} = put(s, b, "Grizzly Bears")
        {slash, s} = give(s, a, "Banishing Slash")
        s = s |> rich(a) |> act!({:cast, slash})
        refute {:permanent, untapped} in targets(s)
        assert :no_target in options(s)
        s = s |> act!(perm(bears)) |> pay() |> resolve()
        refute on_battlefield?(s, bears)
        samurai = for o <- s.battlefield, o.token, do: o
        assert length(samurai) == made

        for o <- samurai do
          assert size(s, o.id) == {2, 2}
          assert has?(s, o.id, :vigilance)
          assert Characteristics.colours(s, o) == [:W]
        end
      end
    end

    test "Banishing Slash with no target; destroying its own enchantment leaves no token" do
      {s, a, _} = with_permanents(@both)
      [ring] = mine(s, a, "Oblivion Ring")
      {slash, s} = give(s, a, "Banishing Slash")
      s = s |> rich(a) |> act!({:cast, slash})
      none = s |> act!(:no_target) |> pay() |> resolve()
      assert Enum.any?(none.battlefield, & &1.token)
      s = s |> act!(perm(ring.id)) |> pay() |> resolve()
      refute Enum.any?(s.battlefield, & &1.token)
    end

    test "Kami of Terrible Secrets draws and gains 1 life" do
      for {names, n} <- [{@both, 1}, {["Oblivion Ring"], 0}] do
        {s, a, _} = with_permanents(names)
        {kami, s} = give(s, a, "Kami of Terrible Secrets")
        s = rich(s, a)
        cards = length(hand(s, a))
        s = s |> cast(kami) |> finish()
        assert length(hand(s, a)) == cards - 1 + n
        assert life(s, a) == 20 + n
      end
    end

    test "Naomi makes a Samurai as she enters and as she attacks" do
      {s, a, _} = with_permanents(@both)
      {naomi, s} = give(s, a, "Naomi, Pillar of Order")
      s = s |> rich(a) |> cast(naomi) |> finish()
      assert [_] = for(o <- s.battlefield, o.token, do: o)
      [naomi] = mine(s, a, "Naomi, Pillar of Order")
      s = s |> to_attacks() |> act!({:attack, naomi.id}) |> act!(:done) |> resolve()
      assert [_, _] = for(o <- s.battlefield, o.token, do: o)
    end

    test "Okiba Salvage returns a creature or Vehicle, with two counters" do
      for {names, n} <- [{@both, 2}, {["Mind Stone"], 0}] do
        {s, a, _} = with_permanents(names)
        {copter, s} = in_graveyard(s, a, "Smuggler's Copter")
        {bolt, s} = in_graveyard(s, a, "Lightning Bolt")
        {salvage, s} = give(s, a, "Okiba Salvage")
        s = s |> rich(a) |> act!({:cast, salvage})
        refute {:card, bolt} in targets(s)
        s = s |> act!({:target, {:card, copter}}) |> pay() |> resolve()
        [copter] = mine(s, a, "Smuggler's Copter")
        assert counters(s, copter.id, :p1p1) == n
      end
    end

    test "Okiba Salvage: what it returns counts" do
      {s, a, _} = with_permanents(["Oblivion Ring"])
      {copter, s} = in_graveyard(s, a, "Smuggler's Copter")
      {salvage, s} = give(s, a, "Okiba Salvage")
      s = s |> rich(a) |> cast(salvage, [{:card, copter}]) |> resolve()
      [copter] = mine(s, a, "Smuggler's Copter")
      assert counters(s, copter.id, :p1p1) == 2
    end

    test "When We Were Young" do
      for {names, lifelink?} <- [{@both, true}, {["Mind Stone"], false}] do
        {s, a, b} = with_permanents(names)
        {bears, s} = put(s, a, "Grizzly Bears")
        {other, s} = put(s, b, "Grizzly Bears")
        {young, s} = give(s, a, "When We Were Young")
        s = s |> rich(a) |> cast(young, [{:permanent, bears}, {:permanent, other}]) |> resolve()

        for id <- [bears, other] do
          assert size(s, id) == {4, 4}
          assert has?(s, id, :lifelink) == lifelink?
        end
      end
    end

    test "Soul Transfer: both modes only with both as it's cast" do
      {s, a, b} = with_permanents(["Mind Stone"])
      {bears, s} = put(s, b, "Grizzly Bears")
      {dead, s} = in_graveyard(s, a, "Serra Angel")
      {transfer, s} = give(s, a, "Soul Transfer")
      s = rich(s, a)
      one = act!(s, {:cast, transfer})
      assert Enum.sort(options(one)) == [{:modes, [0]}, {:modes, [1]}]

      {ring, s} = put(s, a, "Oblivion Ring")
      s = act!(s, {:cast, transfer})
      assert {:modes, [0, 1]} in options(s)

      s =
        s
        |> act!({:modes, [0, 1]})
        |> act!(perm(bears))
        |> act!({:target, {:card, dead}})
        |> pay()

      # 608: what happens to the enchantment then doesn't matter.
      {_, s} = State.leave_battlefield(s, State.permanent(s, ring), :graveyard)
      s = resolve(s)
      assert names(s, b, :exile) == ["Grizzly Bears"]
      assert "Serra Angel" in hand(s, a)
    end
  end

  describe "Kami of Transience" do
    test "grows with each enchantment spell its controller casts" do
      {s, a, _} = table()
      {kami, s} = put(s, a, "Kami of Transience")
      {rancor, s} = give(s, a, "Rancor")
      {stone, s} = give(s, a, "Mind Stone")
      s = s |> rich(a) |> cast(rancor, [{:permanent, kami}]) |> finish()
      assert counters(s, kami, :p1p1) == 1
      s = s |> cast(stone) |> finish()
      assert counters(s, kami, :p1p1) == 1
    end

    test "comes back from the graveyard after an enchantment of its owner's went there" do
      for {name, owner, back?} <- [
            {"Oblivion Ring", 0, true},
            {"Oblivion Ring", 1, false},
            {"Mind Stone", 0, false}
          ] do
        {s, a, b} = table()
        {_, s} = in_graveyard(s, a, "Kami of Transience")
        {gone, s} = put(s, Enum.at([a, b], owner), name)
        {_, s} = State.leave_battlefield(s, State.permanent(s, gone), :graveyard)
        s = pass_until(s, &(&1.step == :end and (&1.stack != [] or &1.priority == b)))
        s = finish(s, answering(%{may: :yes}))
        assert "Kami of Transience" in hand(s, a) == back?
      end
    end
  end

  describe "additional costs" do
    test "Disruption Protocol: tap an artifact or pay {1}" do
      {s, a, b} = table()
      {bolt, s} = give(s, a, "Lightning Bolt")
      {protocol, s} = give(s, b, "Disruption Protocol")
      s = s |> lands(a, "Mountain", 1) |> lands(b, "Island", 2)
      s = s |> cast(bolt, [{:player, b}]) |> act!(:pass)
      refute castable?(s, protocol)

      {ornithopter, tapping} = put(s, b, "Ornithopter", summoning_sick: true)

      [{:target, target}] =
        tapping |> act!({:cast, protocol}) |> act!({:additional, 0}) |> options()

      tapping = tapping |> act!({:cast, protocol})
      assert options(tapping) == [{:additional, 0}]

      tapping =
        tapping
        |> act!({:additional, 0})
        |> act!({:target, target})
        |> act!({:tap, ornithopter})
        |> pay()

      assert State.permanent(tapping, ornithopter).tapped
      assert life(resolve(tapping), b) == 20

      paying = s |> lands(b, "Island", 1) |> act!({:cast, protocol})
      assert options(paying) == [{:additional, 1}]
      paying = paying |> act!({:additional, 1}) |> act!({:target, target}) |> pay()
      assert tapped(paying, b) == 3
      assert life(resolve(paying), b) == 20
    end

    test "Explosive Singularity: each creature tapped takes off {1}, never the {R}{R}" do
      {s, a, b} = table()
      {singularity, s} = give(s, a, "Explosive Singularity")
      s = lands(s, a, "Mountain", 5)
      refute castable?(s, singularity)

      {bears, s} =
        Enum.map_reduce(1..6, s, fn _, s ->
          put(s, a, "Grizzly Bears", summoning_sick: true)
        end)

      s = act!(s, {:cast, singularity})
      assert options(s) == for(k <- 5..6, do: {:additional, k})
      s = s |> act!({:additional, 5}) |> act!({:target, {:player, b}})
      s = bears |> Enum.take(5) |> Enum.reduce(s, &act!(&2, {:tap, &1}))
      assert decision(s).context.cost |> Enum.sort() == [3, :R, :R]
      s = s |> pay() |> resolve()
      assert life(s, b) == 10
      assert tapped(s, a) == 10
    end

    test "Explosive Singularity: more creatures than it could cost less for" do
      {s, a, b} = table()
      {singularity, s} = give(s, a, "Explosive Singularity")
      s = lands(s, a, "Mountain", 2)
      {_, s} = put_all(s, a, List.duplicate("Grizzly Bears", 9))
      s = act!(s, {:cast, singularity})
      assert options(s) == [{:additional, 8}, {:additional, 9}]
      s = s |> act!({:additional, 9}) |> act!({:target, {:player, b}}) |> finish()
      assert life(s, b) == 10
      assert tapped(s, a) == 11
    end

    test "Voltage Surge: 4 damage if an artifact was sacrificed, else 2" do
      {s, a, b} = table()
      {surge, s} = give(s, a, "Voltage Surge")
      {angel, s} = put(s, b, "Serra Angel")
      s = lands(s, a, "Mountain", 1)
      plain = act!(s, {:cast, surge})
      assert options(plain) == [{:additional, 1}]
      plain = plain |> act!({:additional, 1}) |> act!(perm(angel)) |> pay() |> resolve()
      assert State.permanent(plain, angel).damage == 2

      {thopter, s} = put(s, a, "Ornithopter")
      s = s |> act!({:cast, surge}) |> act!({:additional, 0}) |> act!(perm(angel))
      s = s |> act!({:sacrifice, thopter}) |> pay() |> resolve()
      refute on_battlefield?(s, angel)
      assert graveyard(s, a) |> Enum.sort() == ["Ornithopter", "Voltage Surge"]
    end

    test "Anchor to Reality scries only for something with less mana value" do
      for {sacrificed, scry?} <- [{"Serra Angel", true}, {"Smuggler's Copter", false}] do
        {s, a, _} = table()
        {anchor, s} = give(s, a, "Anchor to Reality")
        {gone, s} = put(s, a, sacrificed)
        {copter, s} = on_top(s, a, "Smuggler's Copter")
        {_, s} = on_top(s, a, "Grizzly Bears")
        s = s |> rich(a) |> act!({:cast, anchor}) |> act!({:sacrifice, gone}) |> pay()
        s = pass_until(s, &(&1.pending != nil))
        assert options(s) |> Enum.reject(&(&1 == :fail_to_find)) |> length() == 1
        find = Enum.find(options(s), &match?({_, ^copter}, &1))
        s = act!(s, find)
        assert [_] = mine(s, a, "Smuggler's Copter")
        assert (s.pending != nil and decision(s).kind == :scry) == scry?
      end
    end

    test "Sokenzan Smelter: {1} and an artifact, or neither" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Sokenzan Smelter")
      {stone, s} = put(s, a, "Mind Stone")
      none = until(s, :beginning_of_combat)
      # The Mind Stone alone can't be both the mana and the sacrifice.
      assert none.pending == nil or decision(none).kind != :may
      s = s |> lands(a, "Mountain", 1) |> until(:beginning_of_combat)
      s = pass_until(s, &(&1.pending != nil))
      assert decision(s).kind == :may
      declined = s |> act!(:no) |> finish()
      assert on_battlefield?(declined, stone)
      s = s |> act!(:yes) |> finish()
      refute on_battlefield?(s, stone)
      assert [construct] = for(o <- s.battlefield, o.token, do: o)
      assert size(s, construct.id) == {3, 1}
      assert has?(s, construct.id, :haste)
      assert Characteristics.colours(s, construct) == [:R]
      assert Enum.sort(Characteristics.types(s, construct)) == [:artifact, :creature]
      assert tapped(s, a) == 1
    end
  end

  describe "the Marches" do
    test "each card exiled takes off {2}; another colour's can't be exiled" do
      {s, a, b} = table()
      {light, s} = give(s, a, "March of Otherworldly Light")

      s =
        State.update_player(s, a, &%{&1 | hand: Enum.filter(&1.hand, fn o -> o.id == light end)})

      {angel, s} = put(s, b, "Serra Angel")
      {_, s} = put(s, b, "Ornithopter")
      s = lands(s, a, "Plains", 2)
      {lion, s} = give(s, a, "Savannah Lions")
      {serra, s} = give(s, a, "Serra Angel")
      {elves, s} = give(s, a, "Llanowar Elves")
      s = act!(s, {:cast, light})
      assert options(s) == for(k <- 0..2, do: {:additional, k})
      s = act!(s, {:additional, 2})
      assert options(s) == for(x <- 5..0//-1, do: {:x, x})
      s = act!(s, {:x, 5})
      refute {:exile, elves} in options(s)
      s = act!(s, perm(angel))
      assert options(s) |> Enum.sort() == Enum.sort([{:exile, lion}, {:exile, serra}])
      refute {:exile, elves} in options(s)
      s = s |> act!({:exile, lion}) |> act!({:exile, serra})
      assert decision(s).context.cost |> Enum.sort() == [1, :W]
      s = s |> pay() |> resolve()
      assert names(s, b, :exile) == ["Serra Angel"]
      assert names(s, a, :exile) |> Enum.sort() == ["Savannah Lions", "Serra Angel"]
      assert hand(s, a) == ["Llanowar Elves"]
    end

    test "with X too small to reach anything, the choice of cards is one that isn't" do
      {s, a, b} = table()
      {light, s} = give(s, a, "March of Otherworldly Light")

      s =
        State.update_player(s, a, &%{&1 | hand: Enum.filter(&1.hand, fn o -> o.id == light end)})

      {_, s} = put(s, b, "Serra Angel")
      s = lands(s, a, "Plains", 2)
      refute castable?(s, light)
      {_, s} = give(s, a, "Savannah Lions")
      refute castable?(s, light)
      {_, s} = give(s, a, "Savannah Lions")
      s = act!(s, {:cast, light})
      assert options(s) == [{:additional, 2}]
    end

    test "of Burgeoning Life: mana value less than X, a card of the same name" do
      {s, a, b} = table()
      {march, s} = give(s, a, "March of Burgeoning Life")
      {bears, s} = put(s, b, "Grizzly Bears")
      {angel, s} = put(s, b, "Serra Angel")
      {found, s} = on_top(s, a, "Grizzly Bears")
      {_, s} = on_top(s, a, "Serra Angel")
      s = s |> lands(a, "Forest", 4) |> act!({:cast, march}) |> act!({:additional, 0})
      assert options(s) == [{:x, 3}]
      s = act!(s, {:x, 3})
      assert targets(s) == [{:permanent, bears}]
      refute {:permanent, angel} in targets(s)
      s = s |> act!(perm(bears)) |> pay()
      s = pass_until(s, &(&1.pending != nil))
      assert [{_, ^found}] = Enum.reject(options(s), &(&1 == :fail_to_find))
      s = s |> act!(hd(options(s))) |> finish()
      assert [%{tapped: true}] = mine(s, a, "Grizzly Bears")
    end

    test "of Reckless Joy: two of the X cards, until the end of the next turn" do
      {s, a, _} = table()
      {march, s} = give(s, a, "March of Reckless Joy")

      cards = ["Ornithopter", "Mind Stone", "Mountain", "Lightning Bolt"]
      {_, s} = Enum.map_reduce(cards, s, &on_top(&2, a, &1))
      s = s |> rich(a) |> act!({:cast, march}) |> act!({:additional, 0}) |> act!({:x, 4})
      s = s |> pay() |> resolve()
      exile = State.player(s, a).exile
      assert length(exile) == 4
      id = fn s, name -> Enum.find(State.player(s, a).exile, &(&1.card.name == name)).id end

      play = fn s, name ->
        i = id.(s, name)
        Enum.filter(options(s), &(is_tuple(&1) and elem(&1, 1) == i))
      end

      for name <- cards, do: assert(play.(s, name) != [], name)
      s = s |> act!(hd(play.(s, "Mountain")))
      assert play.(s, "Mind Stone") != []
      # The other's on the player's next turn.
      s = pass_until(s, at(3, :main1))
      assert play.(s, "Mind Stone") != []
      s = s |> act!(hd(play.(s, "Mind Stone"))) |> finish()
      assert [_] = mine(s, a, "Mind Stone")
      assert play.(s, "Ornithopter") == []
      assert play.(s, "Lightning Bolt") == []
      assert length(State.player(s, a).exile) == 2
    end

    test "of Reckless Joy: not after the next turn" do
      {s, a, _} = table()
      {march, s} = give(s, a, "March of Reckless Joy")
      {_, s} = on_top(s, a, "Ornithopter")
      s = s |> rich(a) |> act!({:cast, march}) |> act!({:additional, 0}) |> act!({:x, 1})
      s = s |> pay() |> resolve() |> pass_until(at(5, :main1))
      [o] = State.player(s, a).exile
      refute Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 1) == o.id))
    end

    test "of Swirling Mist: up to X creatures phase out till their controller untaps" do
      {s, a, b} = table()
      {march, s} = give(s, a, "March of Swirling Mist")
      {mine, s} = put(s, a, "Grizzly Bears", tapped: true)
      {theirs, s} = put(s, b, "Serra Angel")
      s = s |> lands(a, "Island", 4) |> act!({:cast, march}) |> act!({:additional, 0})
      s = s |> act!({:x, 3}) |> act!(perm(mine)) |> act!(perm(theirs))
      s = s |> finish()
      refute on_battlefield?(s, mine)
      refute on_battlefield?(s, theirs)
      s = pass_until(s, at(2, :upkeep))
      assert on_battlefield?(s, theirs)
      refute on_battlefield?(s, mine)
      s = pass_until(s, at(3, :upkeep))
      assert on_battlefield?(s, mine)
      refute State.permanent(s, mine).tapped
    end

    test "of Swirling Mist: fewer targets, or X as 0" do
      {s, a, _} = table()
      {march, s} = give(s, a, "March of Swirling Mist")
      {mine, s} = put(s, a, "Grizzly Bears")
      s = s |> lands(a, "Island", 1) |> act!({:cast, march})
      s = s |> act!({:additional, 0}) |> act!({:x, 0}) |> finish()
      assert on_battlefield?(s, mine)
      assert graveyard(s, a) == ["March of Swirling Mist"]
    end

    test "of Wretched Sorrow: X damage and X life" do
      {s, a, b} = table()
      {march, s} = give(s, a, "March of Wretched Sorrow")

      s =
        State.update_player(s, a, &%{&1 | hand: Enum.filter(&1.hand, fn o -> o.id == march end)})

      {blade, s} = give(s, a, "Doom Blade")
      {angel, s} = put(s, b, "Serra Angel")
      s = lands(s, a, "Swamp", 3)
      s = s |> act!({:cast, march}) |> act!({:additional, 1}) |> act!({:x, 4})
      s = s |> act!(perm(angel)) |> act!({:exile, blade}) |> pay() |> resolve()
      refute on_battlefield?(s, angel)
      assert life(s, a) == 24
      assert tapped(s, a) == 3
    end
  end

  describe "cards and removal" do
    test "Thirst for Knowledge: an artifact card, or two cards" do
      {s, a, _} = table()
      {thirst, s} = give(s, a, "Thirst for Knowledge")
      {stone, s} = give(s, a, "Mind Stone")
      s = s |> rich(a) |> cast(thirst) |> pass_until(&(&1.pending != nil))
      n = length(hand(s, a))
      assert decision(s).kind == :may
      artifact = s |> act!(:yes) |> finish()
      assert length(hand(artifact, a)) == n - 1
      assert "Mind Stone" in graveyard(artifact, a)
      # Two cards may include the artifact card.
      s = s |> act!(:no) |> act!({:discard, stone})
      assert decision(s).kind == :discard
      s = finish(s)
      assert length(hand(s, a)) == n - 2
    end

    test "Boon of Boseiju counts the greatest mana value among your permanents, and untaps" do
      {s, a, b} = table()
      {boon, s} = give(s, a, "Boon of Boseiju")
      {bears, s} = put(s, a, "Grizzly Bears", tapped: true)
      {_, s} = put(s, a, "Oblivion Ring")
      {_, s} = put(s, b, "Serra Angel")
      s = s |> rich(a) |> cast(boon, [{:permanent, bears}]) |> resolve()
      assert size(s, bears) == {5, 5}
      refute State.permanent(s, bears).tapped
    end

    test "Farewell: any of the four, in order" do
      {s, a, b} = table()
      {farewell, s} = give(s, a, "Farewell")
      {_, s} = put_all(s, a, ["Mind Stone", "Grizzly Bears", "Oblivion Ring"])
      {_, s} = put_all(s, b, ["Smuggler's Copter", "Serra Angel"])
      {_, s} = in_graveyard(s, a, "Rancor")
      {_, s} = in_graveyard(s, b, "Lightning Bolt")
      s = s |> rich(a) |> act!({:cast, farewell})
      assert length(options(s)) == 15
      some = s |> act!({:modes, [1, 3]}) |> pay() |> resolve()
      assert names(some, a, :exile) |> Enum.sort() == ["Grizzly Bears", "Rancor"]
      assert names(some, b, :exile) |> Enum.sort() == ["Lightning Bolt", "Serra Angel"]
      assert graveyard(some, a) == ["Farewell"]
      all = s |> act!({:modes, [0, 1, 2, 3]}) |> pay() |> resolve()
      assert Enum.all?(all.battlefield, &(:land in &1.card.types))
      assert graveyard(all, a) == ["Farewell"]
      assert length(names(all, b, :exile)) == 3
    end

    test "Malicious Malfunction: any creature that would die this turn is exiled" do
      {s, a, b} = table()
      {malfunction, s} = give(s, a, "Malicious Malfunction")
      {bolt, s} = give(s, a, "Lightning Bolt")
      {_, s} = put(s, b, "Grizzly Bears")
      {angel, s} = put(s, b, "Serra Angel")
      s = s |> rich(a) |> cast(malfunction) |> resolve()
      assert names(s, b, :exile) == ["Grizzly Bears"]
      assert size(s, angel) == {2, 2}
      # One that wasn't there then, too.
      {_, s} = put(s, b, "Llanowar Elves")
      [elves] = mine(s, b, "Llanowar Elves")
      later = s |> cast(bolt, [{:permanent, elves.id}]) |> resolve()
      assert "Llanowar Elves" in names(later, b, :exile)
      # Until end of turn only.
      s = s |> pass_until(at(2, :main1)) |> pass_until(&(&1.priority == a))
      {bolt, s} = give(s, a, "Lightning Bolt")
      s = s |> cast(bolt, [{:permanent, elves.id}]) |> resolve()
      assert "Llanowar Elves" in graveyard(s, b)
    end

    test "Reality Heist: affinity, and up to two artifact cards from the top seven" do
      {s, a, _} = with_permanents(["Ornithopter", "Ornithopter", "Smuggler's Copter"])
      {heist, s} = give(s, a, "Reality Heist")
      {_, s} = on_top(s, a, "Mind Stone")
      {_, s} = on_top(s, a, "Bonesplitter")
      {_, s} = on_top(s, a, "Ornithopter")
      short = lands(s, a, "Island", 3)
      refute castable?(short, heist)
      s = s |> lands(a, "Island", 4) |> cast(heist) |> pass_until(&(&1.pending != nil))
      n = length(hand(s, a))
      left = length(State.player(s, a).library)
      # None, one or two of the three.
      assert length(options(s)) == 7
      s = act!(s, Enum.max_by(options(s), fn {:take, ids} -> length(ids) end))
      assert length(hand(s, a)) == n + 2
      assert length(State.player(s, a).library) == left - 2
    end

    test "Reckoner Shakedown: a nonland card, or two counters" do
      {s, a, b} = table()
      {shakedown, s} = give(s, a, "Reckoner Shakedown")
      {angel, s} = give(s, b, "Serra Angel")
      {copter, s} = put(s, a, "Smuggler's Copter")
      s = s |> rich(a) |> cast(shakedown, [{:player, b}]) |> pass_until(&(&1.pending != nil))
      assert decision(s).kind == :may
      taken = act!(s, :yes)
      assert Enum.all?(options(taken), &(elem(&1, 1) == angel))
      taken = finish(taken)
      assert "Serra Angel" in graveyard(taken, b)
      assert counters(taken, copter, :p1p1) == 0
      s = s |> act!(:no) |> finish()
      assert "Serra Angel" in hand(s, b)
      assert counters(s, copter, :p1p1) == 2
    end

    test "Reckoner Shakedown: with no nonland card there's only the counters" do
      {s, a, b} = table()
      {shakedown, s} = give(s, a, "Reckoner Shakedown")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = s |> rich(a) |> cast(shakedown, [{:player, b}]) |> finish()
      assert counters(s, bears, :p1p1) == 2
      # And nothing to put them on.
      {s, a, b} = table()
      {shakedown, s} = give(s, a, "Reckoner Shakedown")
      s = s |> rich(a) |> cast(shakedown, [{:player, b}]) |> finish()
      assert graveyard(s, a) == ["Reckoner Shakedown"]
    end

    test "Kami's Flare: 2 more to the controller with a modified creature" do
      for {counters, left} <- [{%{p1p1: 1}, 18}, {%{}, 20}] do
        {s, a, b} = table()
        {flare, s} = give(s, a, "Kami's Flare")
        {_, s} = put(s, a, "Grizzly Bears", counters: counters)
        {bears, s} = put(s, b, "Grizzly Bears")
        s = s |> rich(a) |> cast(flare, [{:permanent, bears}]) |> resolve()
        refute on_battlefield?(s, bears)
        assert life(s, b) == left
        assert life(s, a) == 20
      end
    end

    test "You Are Already Dead: only a creature dealt damage this turn" do
      {s, a, b} = table()
      {dead, s} = give(s, a, "You Are Already Dead")
      {bolt, s} = give(s, a, "Lightning Bolt")
      {angel, s} = put(s, b, "Serra Angel")
      {_, s} = put(s, b, "Grizzly Bears", damage: 1)
      s = rich(s, a)
      refute castable?(s, dead)
      s = s |> cast(bolt, [{:permanent, angel}]) |> resolve()
      n = length(hand(s, a))
      later = pass_until(s, at(2, :main1)) |> pass_until(&(&1.priority == a))
      refute castable?(later, dead)
      s = act!(s, {:cast, dead})
      assert targets(s) == [{:permanent, angel}]
      s = s |> act!(perm(angel)) |> pay() |> resolve()
      refute on_battlefield?(s, angel)
      assert length(hand(s, a)) == n
    end
  end
end
