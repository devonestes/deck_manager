defmodule Doppelgang.VintageAuditR5ChangedTest do
  # Cards of the other cubes whose reading changed with the Vintage Cube's rules.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.CardsInZones

  alias Doppelgang.{Characteristics, Mana, State}

  defp size(s, id) do
    o = State.permanent(s, id)
    {Characteristics.power(s, o), Characteristics.toughness(s, o)}
  end

  defp table(lands \\ []) do
    {s, first, second} = start()
    s = Enum.reduce(lands, s, fn {name, n}, s -> lands(s, first, name, n) end)
    {_, s} = hand(s, first, [])
    {s, first, second}
  end

  test "Aftermath Analyst returns every land card, tapped, and nothing else" do
    {s, first, second} = table([{"Forest", 4}])
    {analyst, s} = put(s, first, "Aftermath Analyst")
    {_, s} = in_graveyard(s, first, "Grizzly Bears")
    s = Enum.reduce(["Swamp", "Island"], s, &(&2 |> in_graveyard(first, &1) |> elem(1)))
    {_, s} = in_graveyard(s, second, "Mountain")
    s = s |> main() |> activate(analyst, 0) |> finish()
    assert [%{tapped: true}] = mine(s, first, "Swamp")
    assert [%{tapped: true}] = mine(s, first, "Island")
    assert Enum.sort(graveyard(s, first)) == ["Aftermath Analyst", "Grizzly Bears"]
    assert graveyard(s, second) == ["Mountain"]
  end

  test "Summon: Titan: the second chapter returns the lands tapped" do
    {s, first, _} = table([])
    {titan, s} = put(s, first, "Summon: Titan", counters: %{lore: 1})
    {_, s} = in_graveyard(s, first, "Swamp")
    s = s |> main() |> finish()
    assert State.permanent(s, titan).counters.lore == 2
    assert [%{tapped: true}] = mine(s, first, "Swamp")
  end

  test "Anax and Renata: power is devotion, their own symbols too" do
    {s, first, _} = table([])
    {anax, s} = put(s, first, "Anax, Hardened in the Forge")
    assert size(s, anax) == {2, 3}
    {renata, s} = put(s, first, "Renata, Called to the Hunt")
    assert size(s, renata) == {2, 3}
    {_, s} = put(s, first, "Goblin Bushwhacker")
    assert size(s, anax) == {3, 3}
  end

  test "Renata's other creatures enter with a counter" do
    {s, first, _} = table([{"Forest", 2}])
    {_, s} = put(s, first, "Renata, Called to the Hunt")
    {bears, s} = give(s, first, "Grizzly Bears")
    s = s |> main() |> cast(bears) |> finish()
    [bears] = mine(s, first, "Grizzly Bears")
    assert size(s, bears.id) == {3, 3}
  end

  test "Master of Etherium counts itself; other artifact creatures grow" do
    {s, first, second} = table([])
    {master, s} = put(s, first, "Master of Etherium")
    assert size(s, master) == {1, 1}
    {thopter, s} = put(s, first, "Ornithopter")
    {_, s} = put(s, second, "Ornithopter")
    assert size(s, master) == {2, 2}
    assert size(s, thopter) == {1, 3}
  end

  test "Consuming Aberration counts the opponents' graveyards only, and mills to a land" do
    {s, first, second} = table([{"Island", 1}])
    {horror, s} = put(s, first, "Consuming Aberration")
    {_, s} = in_graveyard(s, first, "Swamp")
    {_, s} = in_graveyard(s, second, "Swamp")
    assert size(s, horror) == {1, 1}
    {_, s} = library(s, second, ["Sol Ring", "Grizzly Bears", "Forest", "Island"])
    {probe, s} = give(s, first, "Ornithopter")
    s = s |> main() |> cast(probe) |> resolve()
    assert length(graveyard(s, second)) == 4
    assert size(s, horror) == {4, 4}
  end

  test "Bloodbond March: each player returns the cards of that name, under their own control" do
    {s, first, second} = table([{"Forest", 2}])
    {_, s} = put(s, first, "Bloodbond March")
    {_, s} = in_graveyard(s, first, "Grizzly Bears")
    {_, s} = in_graveyard(s, second, "Grizzly Bears")
    {_, s} = in_graveyard(s, second, "Ornithopter")
    {bears, s} = give(s, first, "Grizzly Bears")
    s = s |> main() |> cast(bears) |> finish()
    assert length(mine(s, first, "Grizzly Bears")) == 2
    assert length(mine(s, second, "Grizzly Bears")) == 1
    assert graveyard(s, second) == ["Ornithopter"]
  end

  test "Second Sunrise: what went to a graveyard from the battlefield this turn, to its owner" do
    {s, first, second} = table([{"Plains", 4}, {"Swamp", 2}])
    {theirs, s} = put(s, second, "Grizzly Bears")
    {_, s} = in_graveyard(s, second, "Ornithopter")
    {orb, s} = put(s, first, "Zuran Orb")
    [land | _] = mine(s, first, "Swamp")
    {strip, s} = put(s, first, "Strip Mine")
    {island, s} = put(s, second, "Island")
    {kill, s} = give(s, first, "Dismember")
    {sunrise, s} = give(s, first, "Second Sunrise")
    s = s |> main()
    s = s |> activate(strip, 1, [{:permanent, island}]) |> finish()
    s = s |> act!({:activate, orb, 0}) |> act!({:sacrifice, land.id}) |> finish()
    s = s |> cast(kill, [{:permanent, theirs}]) |> finish()
    refute on_battlefield?(s, theirs)
    s = s |> cast(sunrise) |> finish()
    assert [_] = mine(s, second, "Grizzly Bears")
    assert [_] = mine(s, second, "Island")
    assert [_] = mine(s, first, "Strip Mine")
    assert length(mine(s, first, "Swamp")) == 2
    assert graveyard(s, second) == ["Ornithopter"]
    assert "Dismember" in graveyard(s, first)
  end

  describe "hideaway" do
    test "Collector's Cage: the card may be played as the ability resolves, not later" do
      {s, first, _} = table([{"Plains", 5}])
      {cage, s} = give(s, first, "Collector's Cage")

      {_, s} =
        library(s, first, ["Sol Ring", "Mana Vault", "Forest", "Forest", "Forest", "Plains"])

      {_, s} = put(s, first, "Ornithopter")
      {_, s} = put(s, first, "Goblin Bushwhacker")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> main() |> cast(cage) |> resolve()
      ring = Enum.find(options(s), &(&1 != :done and elem(&1, 0) != :done))
      s = s |> act!(ring) |> finish()
      [cage] = mine(s, first, "Collector's Cage")
      assert count(s, first, :library) == 5
      # Powers 0, 1 and 3.
      s = s |> activate(cage.id, 0, [{:permanent, bears}]) |> resolve()
      assert size(s, bears) == {3, 3}
      assert %{kind: :may, player: ^first} = decision(s)
      no = s |> act!(:no) |> finish()
      refute Enum.any?(options(no), &match?({:cast_exiled, _}, &1))
      s = s |> act!(:yes) |> finish()
      assert length(mine(s, first, "Sol Ring")) + length(mine(s, first, "Mana Vault")) == 1
    end

    test "Collector's Cage: two creatures of one power among three don't do" do
      {s, first, _} = table([{"Plains", 5}])
      {cage, s} = give(s, first, "Collector's Cage")
      {_, s} = put(s, first, "Ornithopter")
      {_, s} = put(s, first, "Ornithopter")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> main() |> cast(cage) |> finish()
      [cage] = mine(s, first, "Collector's Cage")
      s = s |> activate(cage.id, 0, [{:permanent, bears}]) |> resolve()
      assert s.pending == nil and s.stack == []
      assert size(s, bears) == {3, 3}
    end

    test "Windbrisk Heights: after attacking with three; a land only with a land play left" do
      for attackers <- [2, 3], card <- ["Sol Ring", "Forest"] do
        {s, first, _} = table([{"Plains", 1}])
        {heights, s} = give(s, first, "Windbrisk Heights")
        {_, s} = library(s, first, [card, card, card, card, "Plains", "Plains", "Plains"])

        {ids, s} =
          Enum.map_reduce(1..attackers, s, fn _, s -> put(s, first, "Grizzly Bears") end)

        s = s |> main() |> act!({:play_land, heights}) |> finish()
        [heights] = mine(s, first, "Windbrisk Heights")
        assert heights.tapped
        s = s |> to_attacks() |> attack(ids) |> finish_combat()
        s = s |> pass_until(at(3, :main2))
        s = s |> activate(heights.id, 1) |> finish(choices(may: :yes))
        assert length(mine(s, first, card)) == if(attackers == 3, do: 1, else: 0)
      end
    end
  end

  test "Windbrisk Heights: no second land in a turn" do
    {s, first, _} = table([{"Plains", 1}])
    {heights, s} = give(s, first, "Windbrisk Heights")
    {_, s} = library(s, first, List.duplicate("Forest", 8))
    {ids, s} = Enum.map_reduce(1..3, s, fn _, s -> put(s, first, "Grizzly Bears") end)
    s = s |> main() |> act!({:play_land, heights}) |> finish()
    [heights] = mine(s, first, "Windbrisk Heights")
    {land, s} = s |> to_attacks() |> attack(ids) |> finish_combat() |> give(first, "Swamp")
    s = s |> pass_until(at(3, :main2)) |> act!({:play_land, land})
    s = s |> activate(heights.id, 1) |> finish(choices(may: :yes))
    assert mine(s, first, "Forest") == []
    assert names(s, first, :exile) == ["Forest"]
  end

  test "Fake Your Own Death: back tapped under its owner's control, and a Treasure for its controller" do
    {s, first, second} = table([{"Swamp", 6}])
    {theirs, s} = put(s, second, "Grizzly Bears", controller: first)
    {fake, s} = give(s, first, "Fake Your Own Death")
    {kill, s} = give(s, first, "Dismember")
    s = s |> main() |> cast(fake, [{:permanent, theirs}]) |> finish()
    assert size(s, theirs) == {4, 2}
    s = s |> cast(kill, [{:permanent, theirs}]) |> finish()
    assert [%{tapped: true}] = mine(s, second, "Grizzly Bears")
    assert length(mine(s, first, "Treasure")) == 1
  end

  describe "auras on lands" do
    test "Wild Growth, Fertile Ground and Utopia Sprawl add their mana, tapping one land" do
      {s, first, _} = table([])
      {forest, s} = put(s, first, "Forest")
      {_, s} = put(s, first, "Wild Growth", attached_to: forest)
      {ring, s} = give(s, first, "Grizzly Bears")
      {_, s} = put(s, first, "Fertile Ground", attached_to: forest)
      {dismember, s} = give(s, first, "Kolaghan's Command")
      s = main(s)
      assert {:cast, ring} in options(s)
      refute {:cast, dismember} in options(s)
      s = s |> cast(ring) |> finish()
      assert [_] = mine(s, first, "Grizzly Bears")
      assert State.permanent(s, forest).tapped
    end

    test "what each adds, one land at a time" do
      {s, first, _} = table()
      {forest, s} = put(s, first, "Forest")
      {_, wild} = put(s, first, "Wild Growth", attached_to: forest)
      {_, fertile} = put(s, first, "Fertile Ground", attached_to: forest)

      for {s, can, cannot} <- [
            {wild, [:G, :G], [:G, :R]},
            {fertile, [:G, :R], [:R, :R]},
            {fertile, [:G, :W], [1, :G, :G]}
          ] do
        assert Mana.affordable?(s, first, can)
        refute Mana.affordable?(s, first, cannot)
      end
    end

    test "Utopia Sprawl: only on a Forest, and the colour chosen as it enters" do
      {s, first, _} = table([])
      {forest, s} = put(s, first, "Forest")
      {plains, s} = put(s, first, "Plains")
      {sprawl, s} = give(s, first, "Utopia Sprawl")
      {frog, s} = give(s, first, "Bloodtithe Harvester")
      s = s |> main() |> act!({:cast, sprawl})
      assert options(s) == [{:target, {:permanent, forest}}]
      refute {:target, {:permanent, plains}} in options(s)
      s = s |> act!({:target, {:permanent, forest}}) |> pay() |> resolve()
      assert %{kind: :colour} = decision(s)
      s = s |> act!({:colour, :B})
      refute {:cast, frog} in options(s)
      [sprawl] = mine(s, first, "Utopia Sprawl")
      assert sprawl.attached_to == forest
      # Its Forest makes both at once.
      s =
        Enum.reduce(
          [forest, plains],
          s,
          &State.update_permanent(&2, &1, fn o -> %{o | tapped: &1 == plains} end)
        )

      assert Mana.affordable?(s, first, [:G, :B])
      refute Mana.affordable?(s, first, [:G, :U])
      s = act!(s, {:activate, forest, 0})
      assert %{G: 1, B: 1} = State.player(s, first).mana
    end
  end

  test "Fomori Vault digs as deep as there are artifacts, the rest to the bottom" do
    {s, first, _} = table([{"Plains", 3}])
    {vault, s} = put(s, first, "Fomori Vault")
    {_, s} = put(s, first, "Sol Ring", tapped: true)
    {_, s} = put(s, first, "Ornithopter")
    {spare, s} = give(s, first, "Swamp")
    {_, s} = library(s, first, ["Forest", "Mox Jet", "Island", "Mountain"])
    s = s |> main() |> act!({:activate, vault, 1})
    s = s |> act!({:discard, spare}) |> pay() |> resolve()
    assert length(options(s)) == 2
    s = finish(s)
    assert count(s, first, :hand) == 1
    assert Enum.take(names(s, first, :library), 2) == ["Island", "Mountain"]
  end

  test "Goblin Bushwhacker: kicked or nothing goes on the stack" do
    {s, first, second} = table([{"Mountain", 2}])
    {bears, s} = put(s, first, "Grizzly Bears")
    {theirs, s} = put(s, second, "Grizzly Bears")
    {goblin, s} = give(s, first, "Goblin Bushwhacker")
    s = s |> main() |> act!({:cast, goblin})
    assert %{kind: :kicker} = decision(s)
    [yes, no] = Enum.sort_by(options(s), &(&1 in [:no, {:kicker, false}, {:kick, false}]))
    plain = s |> act!(no) |> pay() |> act!(:pass) |> act!(:pass)
    assert plain.stack == []
    assert size(plain, bears) == {2, 2}
    s = s |> act!(yes) |> pay() |> finish()
    [goblin] = mine(s, first, "Goblin Bushwhacker")
    assert size(s, bears) == {3, 2} and size(s, goblin.id) == {2, 1}
    assert size(s, theirs) == {2, 2}
    assert :haste in Characteristics.keywords(s, goblin)
  end

  test "Sun-Blessed Healer: kicked, a cheap nonland permanent card comes back" do
    {s, first, _} = table([{"Plains", 4}])
    {healer, s} = give(s, first, "Sun-Blessed Healer")
    {bears, s} = in_graveyard(s, first, "Grizzly Bears")
    {_, s} = in_graveyard(s, first, "Swamp")
    {_, s} = in_graveyard(s, first, "Umezawa's Jitte")
    {_, s} = in_graveyard(s, first, "Basalt Monolith")
    s = s |> main() |> act!({:cast, healer})
    [yes | _] = Enum.reject(options(s), &(&1 in [:no, {:kicker, false}, {:kick, false}]))
    s = s |> act!(yes) |> pay() |> act!(:pass) |> act!(:pass)
    assert %{kind: :target, options: targets} = decision(s)
    assert length(targets) == 2
    s = s |> act!({:target, {:card, bears}}) |> finish()
    assert [_] = mine(s, first, "Grizzly Bears")
  end

  test "Guardian Idol keeps its other types as it becomes a creature" do
    {s, first, _} = table([{"Plains", 2}])
    {idol, s} = put(s, first, "Guardian Idol")
    s = s |> main() |> activate(idol, 1) |> finish()
    o = State.permanent(s, idol)
    assert size(s, idol) == {2, 2}
    assert Enum.sort(Characteristics.types(s, o)) == [:artifact, :creature]
    assert :golem in Characteristics.subtypes(s, o)
    s = pass_until(s, at(2, :main1))
    refute Characteristics.creature?(s, State.permanent(s, idol))
  end

  test "Heartfire Immolator: the damage is its power as it was, its own sacrifice paid" do
    {s, first, second} = table([{"Mountain", 1}])
    {wizard, s} = put(s, first, "Heartfire Immolator", counters: %{p1p1: 1})
    {theirs, s} = put(s, second, "Loran of the Third Path", counters: %{p1p1: 3})
    s = s |> main() |> act!({:activate, wizard, 0})
    refute {:target, {:player, second}} in options(s)
    s = s |> act!({:target, {:permanent, theirs}}) |> pay() |> finish()
    assert State.permanent(s, theirs).damage == 3
    assert graveyard(s, first) == ["Heartfire Immolator"]
  end

  test "Heirloom Epic: creatures pay for it, whatever their colour" do
    {s, first, second} = table([{"Plains", 1}])
    {epic, s} = put(s, first, "Heirloom Epic")
    {_, s} = put(s, second, "Grizzly Bears")
    s = Enum.reduce(1..2, s, fn _, s -> s |> put(first, "Grizzly Bears") |> elem(1) end)
    refute {:activate, epic, 0} in options(main(s))
    {thopter, s} = put(s, first, "Ornithopter")
    s = main(s)
    s = act!(s, {:activate, epic, 0})
    assert Enum.count(options(s), &match?({:convoke, _}, &1)) == 3
    assert {:convoke, thopter} in options(s)
    before = count(s, first, :hand)

    s =
      Enum.reduce(1..3, s, fn _, s ->
        act!(s, Enum.find(options(s), &match?({:convoke, _}, &1)))
      end)

    s = s |> pay() |> finish()
    assert count(s, first, :hand) == before + 1
    refute {:activate, epic, 0} in options(s)
  end

  test "Hickory Woodlot: two taps of two, then it's gone" do
    {s, first, _} = table([])
    {lot, s} = give(s, first, "Hickory Woodlot")
    s = s |> main() |> act!({:play_land, lot})
    [%{id: lot, tapped: true, counters: %{depletion: 2}}] = mine(s, first, "Hickory Woodlot")
    {one, s} = give(s, first, "Grizzly Bears")
    {two, s} = give(s, first, "Grizzly Bears")
    s = s |> pass_until(at(3, :main1)) |> cast(one) |> finish()
    assert State.permanent(s, lot).counters.depletion == 1
    s = s |> pass_until(at(5, :main1)) |> cast(two) |> finish()
    refute on_battlefield?(s, lot)
    assert "Hickory Woodlot" in graveyard(s, first)
  end

  test "Organ Harvest: two black for each creature sacrificed" do
    {s, first, _} = table([{"Swamp", 1}])
    {a, s} = put(s, first, "Grizzly Bears")
    {b, s} = put(s, first, "Ornithopter")
    {_, s} = put(s, first, "Mana Vault")
    {harvest, s} = give(s, first, "Organ Harvest")
    s = s |> main() |> cast(harvest) |> resolve()

    s =
      finish(s, fn d ->
        Enum.find(
          d.options,
          hd(d.options),
          &(&1 == :yes or (is_tuple(&1) and elem(&1, 0) != :done))
        )
      end)

    refute on_battlefield?(s, a) or on_battlefield?(s, b)
    assert Map.get(State.player(s, first).mana, :B) == 4
  end

  test "Six: retrace for nonland permanent cards, in its controller's turn only" do
    {s, first, second} = table([{"Forest", 2}])
    {_, s} = put(s, first, "Six")
    {bears, s} = in_graveyard(s, first, "Grizzly Bears")
    {spell, s} = in_graveyard(s, first, "Remand")
    {_, s} = give(s, first, "Swamp")
    s = main(s)
    assert Enum.any?(options(s), &(is_tuple(&1) and bears in Tuple.to_list(&1)))
    refute Enum.any?(options(s), &(is_tuple(&1) and spell in Tuple.to_list(&1)))
    {flash, s} = in_graveyard(s, first, "Brazen Borrower")
    s = pass_until(s, &(&1.turn == 2 and &1.step == :main1 and &1.priority == first))
    refute Enum.any?(options(s), &(is_tuple(&1) and flash in Tuple.to_list(&1)))
    assert second == s.active
  end

  test "Terrasymbiosis: once each turn it's done, not once it's asked" do
    {s, first, _} = table([{"Plains", 4}])
    {_, s} = put(s, first, "Terrasymbiosis")
    {ballista, s} = put(s, first, "Walking Ballista", counters: %{p1p1: 1})
    s = lands(s, first, "Plains", 8)
    s = s |> main() |> activate(ballista, 0) |> resolve()
    assert %{kind: :may} = decision(s)
    s = s |> act!(:no) |> finish()
    before = count(s, first, :hand)
    s = s |> activate(ballista, 0) |> finish(choices(may: :yes))
    assert count(s, first, :hand) == before + 1
    s = s |> activate(ballista, 0) |> resolve()
    assert s.pending == nil
    assert count(s, first, :hand) == before + 1
  end

  test "Winged Portent: with cleave every creature counts" do
    {s, first, second} = table([{"Island", 4}, {"Forest", 2}])
    {_, s} = put(s, first, "Ornithopter")
    {_, s} = put(s, first, "Grizzly Bears")
    {_, s} = put(s, second, "Ornithopter")
    {portent, s} = give(s, first, "Winged Portent")
    s = main(s)

    drawn =
      for o <- options(s), is_tuple(o), portent in Tuple.to_list(o) do
        d = s |> act!(o) |> pay() |> finish()
        count(d, first, :hand)
      end

    assert Enum.sort(drawn) == [1, 2]
  end
end
