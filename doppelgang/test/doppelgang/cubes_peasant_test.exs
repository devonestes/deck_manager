defmodule Doppelgang.CubesPeasantTest do
  @moduledoc "The cards of the Temur and Peasant cubes no set had, played out."
  use ExUnit.Case, async: true

  @moduletag timeout: 20_000

  import Doppelgang.Scenario
  import Doppelgang.Table
  import Doppelgang.SetPlay

  alias Doppelgang.{Card, Mana, State}

  defp awake(s, id), do: State.update_permanent(s, id, &%{&1 | summoning_sick: false})
  defp again(s, p), do: Doppelgang.Turn.give_priority(s, p)

  defp only(s, p, names) do
    s =
      Enum.reduce(s.battlefield, s, fn o, s ->
        if o.controller == p and :land in o.card.types, do: tapped(s, o.id), else: s
      end)

    {ids, s} = put_all(s, p, names)
    s = Enum.reduce(ids, s, &awake(&2, &1))
    {ids, s |> State.update_player(p, &%{&1 | mana: %{}}) |> again(p)}
  end

  describe "Jegantha: mana that can't pay generic costs" do
    test "pays colours only" do
      {s, me, _, _} = ready()
      # {2}{R}{R} has two generic: Jegantha's {R} and three more Mountains are needed.
      {_, s} = only(s, me, ["Jegantha, the Wellspring", "Mountain", "Mountain"])
      {angry, s} = give(s, me, "Wildfire Elemental")
      refute {:cast, angry} in options(again(s, me))
      {_, s} = only(s, me, ["Mountain", "Mountain", "Mountain"])
      s = again(s, me)
      assert {:cast, angry} in options(s)
      s = cast(s, angry)
      assert [%{card: %{name: "Wildfire Elemental"}}] = s.stack
    end

    test "from the pool, too, and hybrid costs" do
      rider = %{no_generic: true}
      pool = for c <- [:W, :U, :B, :R, :G], into: %{}, do: {{:rider, c, rider}, 1}
      assert Mana.payable?(pool, [], [:W, :U, :B, :R, :G])
      assert Mana.payable?(pool, [], [{:hybrid, :G, :W}, {:hybrid, :G, :W}])
      refute Mana.payable?(pool, [], [1])
      refute Mana.payable?(pool, [], [1, :G])
      assert Mana.payable?(Map.put(pool, :G, 1), [], [1, :G])
      assert Mana.spend(pool, [1]) == nil
      assert Mana.payable_colours(pool, [2]) == []
    end
  end

  describe "Invasion of Tarkir" do
    test "Dragons revealed make its damage" do
      {s, me, them, _} = ready()
      {dragon, s} = give(s, me, "Shivan Dragon")
      {_, s} = give(s, me, "Grizzly Bears")
      s = play(s, me, "Invasion of Tarkir", [at_player(them)])
      assert life(s, them) == 20 - 3
      assert {:reveal_in_hand, me, "Shivan Dragon"} in s.events
      refute {:reveal_in_hand, me, "Grizzly Bears"} in s.events
      assert Enum.any?(State.hand(s, me), &(&1.id == dragon))
      assert [%{counters: %{defense: 5}}] = mine(s, me, "Invasion of Tarkir")
    end

    test "none need be shown" do
      {s, me, them, _} = ready()
      {_, s} = give(s, me, "Shivan Dragon")
      s = play(s, me, "Invasion of Tarkir", [:done, at_player(them)])
      assert life(s, them) == 20 - 2
    end
  end

  describe "split cards" do
    test "fuse: both halves for both costs, the first then the second" do
      {s, me, them, _} = ready()
      {[bear, _giant], s} = put_all(s, them, ["Grizzly Bears", "Wildfire Elemental"])
      {far, s} = give(s, me, "Far")
      s = again(s, me)
      assert Enum.all?([:split, :fuse], &({:cast_with, far, &1} in options(s)))
      s = cast_with(s, far, :fuse, [at_permanent(bear), at_player(them)])
      assert [%{card: card}] = s.stack
      assert Card.mana_value(card) == 5
      assert Enum.sort(Card.colours(card)) == [:B, :U]
      s = choosing(s)
      # The Bears are back in hand before a creature is sacrificed.
      assert "Grizzly Bears" in hand(s, them)
      assert graveyard(s, them) == ["Wildfire Elemental"]
      assert [%{card: %{name: "Far", text_changed: %{fuse: _}}}] = State.player(s, me).graveyard
    end

    test "not fused without the mana for both, nor from anywhere but the hand" do
      {s, me, them, _} = ready()
      {_, s} = put_all(s, them, ["Grizzly Bears"])
      {_, s} = only(s, me, ["Underground Sea", "Underground Sea", "Underground Sea"])
      {far, s} = give(s, me, "Far")
      ways = for {:cast_with, ^far, way} <- options(again(s, me)), do: way
      assert ways == [:split]
      assert {:cast, far} in options(again(s, me))
    end

    test "Fuss and Bother: an instant and a sorcery everywhere but on the stack" do
      {s, me, them, _} = ready()
      {fuss, s} = give(s, me, "Fuss")
      assert Enum.sort(Card.get("Fuss").types) == [:instant, :sorcery]
      s = again(s, me)
      assert {:cast_with, fuss, :split} in options(s)
      s = cast(s, fuss)
      assert [%{card: %{types: [:instant]}} = fuss_spell] = s.stack
      assert Card.mana_value(fuss_spell.card) == 3
      s = choosing(s)

      assert [%{card: %{types: types} = card}] = State.player(s, me).graveyard
      assert Enum.sort(types) == [:instant, :sorcery] and Card.mana_value(card) == 9

      # Bother only as a sorcery.
      {bother, s} = give(s, me, "Fuss")
      s = pass_until(s, at(s.turn, :beginning_of_combat))
      {_, s} = {nil, again(s, me)}
      assert {:cast, bother} in options(s)
      refute {:cast_with, bother, :split} in options(s)
      _ = them
    end

    test "Pull: two creatures of one graveyard, sacrificed at the end" do
      {s, me, them, _} = ready()

      s =
        Enum.reduce(
          ["Grizzly Bears", "Wildfire Elemental"],
          s,
          &elem(in_graveyard(&2, them, &1), 1)
        )

      {_, s} = in_graveyard(s, me, "Serra Angel")
      {push, s} = give(s, me, "Push")
      s = act!(again(s, me), {:cast_with, push, :split})
      [a, b] = for n <- ["Grizzly Bears", "Wildfire Elemental"], do: in_yard(s, them, n)
      yard = in_yard(s, me, "Serra Angel")
      s = act!(s, Enum.find(options(s), &(inspect(&1) =~ "#{a}")))
      refute Enum.any?(options(s), &(inspect(&1) =~ "#{yard}"))
      s = act!(s, Enum.find(options(s), &(inspect(&1) =~ "#{b}")))
      s = s |> pay() |> choosing()
      assert [bear] = mine(s, me, "Grizzly Bears")
      assert [giant] = mine(s, me, "Wildfire Elemental")
      assert has?(s, bear.id, :haste) and has?(s, giant.id, :haste)
      s = to_end(s)
      assert mine(s, me, "Grizzly Bears") == [] and mine(s, me, "Wildfire Elemental") == []
      assert Enum.sort(graveyard(s, them)) == ["Grizzly Bears", "Wildfire Elemental"]
    end
  end

  test "Alirios stays tapped while you have a Reflection" do
    {s, me, _, _} = ready()
    s = play(s, me, "Alirios, Enraptured")
    [alirios] = mine(s, me, "Alirios, Enraptured")
    assert alirios.tapped
    s = next_turn(s, me)
    assert State.permanent(s, alirios.id).tapped
    [reflection] = tokens(s, me, :reflection)
    s = s |> State.leave_battlefield(reflection, :graveyard) |> elem(1)
    s = next_turn(s, me)
    refute State.permanent(s, alirios.id).tapped
  end

  test "Animal Attendant's mana: a counter for a non-Human creature" do
    for {name, n} <- [{"Grizzly Bears", 1}, {"Elite Vanguard", 0}] do
      {s, me, _, _} = ready()
      {[attendant | _], s} = only(s, me, ["Animal Attendant", "Plains", "Forest"])
      {_, s} = {nil, s}
      s = if n == 1, do: s, else: tapped(s, hd(mine(s, me, "Plains")).id)
      {id, s} = give(s, me, name)
      # The Attendant's mana is spent on it first.
      colour = if n == 1, do: :G, else: :W
      index = Enum.find_index([:W, :U, :B, :R, :G], &(&1 == colour))
      s = s |> again(me) |> act!({:activate, attendant, index})
      s = s |> act!({:cast, id}) |> then(&act!(&1, hd(for {:pay, _} = o <- options(&1), do: o)))
      s = s |> pay() |> choosing()
      [creature] = Enum.filter(s.battlefield, &(&1.card.name == name))
      assert counters(s, creature.id, :p1p1) == n
    end
  end

  test "Callous Sell-Sword counts your dead; its Adventure hits another, then it's sacrificed" do
    {s, me, them, [bear]} = ready(["Grizzly Bears"])
    {sword, s} = give(s, me, "Callous Sell-Sword")
    s = act!(again(s, me), {:cast_with, sword, :adventure})
    s = act!(s, at_permanent(bear))
    refute at_permanent(bear) in options(s)
    s = s |> act!(at_player(them)) |> pay() |> choosing()
    assert life(s, them) == 18
    assert "Grizzly Bears" in graveyard(s, me)
    s = act!(s, {:cast_with, sword_in_exile(s, me), :on_adventure}) |> pay() |> choosing()
    [sword] = mine(s, me, "Callous Sell-Sword")
    assert counters(s, sword.id, :p1p1) == 1
  end

  defp sword_in_exile(s, p),
    do:
      Enum.find_value(State.player(s, p).exile, &(&1.card.name == "Callous Sell-Sword" && &1.id))

  test "Arc Trail's second target is another" do
    {s, me, them, _} = ready()
    {trail, s} = give(s, me, "Arc Trail")
    s = act!(again(s, me), {:cast, trail})
    s = act!(s, at_player(them))
    refute at_player(them) in options(s)
    assert at_player(me) in options(s)
  end

  describe "Case of the Gateway Express" do
    test "each creature deals 1 as it enters, and three attackers solve it" do
      {s, me, them, ids} = ready(["Grizzly Bears", "Elite Vanguard", "Wildfire Elemental"])
      {[angel], s} = put_all(s, them, ["Serra Angel"])
      s = play(s, me, "Case of the Gateway Express", [at_permanent(angel)])
      assert State.permanent(s, angel).damage == 3
      [bear, vanguard, giant] = ids
      s = Enum.reduce(ids, s, &awake(&2, &1))
      s = tapped(s, angel)
      assert size(s, bear) == {2, 2}

      s = s |> hit([bear, vanguard, giant]) |> onward(&(&1.step == :end and &1.stack == []))
      s = if State.permanent(s, hd(ids)), do: s, else: flunk("they lived")
      s = next_turn(s, me)
      assert [%{solved: true}] = mine(s, me, "Case of the Gateway Express")
      assert size(s, bear) == {3, 2}
    end

    test "two attackers don't" do
      {s, me, _, ids} = ready(["Grizzly Bears", "Elite Vanguard", "Wildfire Elemental"])
      {_, s} = put_all(s, me, ["Case of the Gateway Express"])
      s = Enum.reduce(ids, s, &awake(&2, &1))
      s = s |> hit(Enum.take(ids, 2)) |> next_turn(me)
      assert [%{solved: false}] = mine(s, me, "Case of the Gateway Express")
      assert size(s, hd(ids)) == {2, 2}
    end
  end

  test "Grishnákh: control of one no stronger than the Army" do
    {s, me, them, _} = ready()
    {[bear, giant], s} = put_all(s, them, ["Grizzly Bears", "Wildfire Elemental"])
    s = tapped(s, bear)
    {id, s} = give(s, me, "Grishnákh, Brash Instigator")
    s = s |> again(me) |> cast(id) |> asked(:target)
    assert at_permanent(bear) in options(s)
    refute at_permanent(giant) in options(s)
    s = s |> act!(at_permanent(bear)) |> choosing()
    assert %{controller: ^me, tapped: false} = State.permanent(s, bear)
    assert has?(s, bear, :haste)
    s = to_end(s)
    assert State.permanent(s, bear).controller == them
  end

  test "Hollow Marauder: a card unless they discard one of mana value 4 or more" do
    for {name, drawn} <- [{"Serra Angel", 0}, {"Grizzly Bears", 1}] do
      {s, me, them, _} = ready([], 4)
      {_, s} = give(s, them, name)
      s = play(s, me, "Hollow Marauder", [at_player(them)])
      assert length(hand(s, me)) == drawn
      assert graveyard(s, them) == [name]
    end

    {s, me, them, _} = ready([], 4)
    s = play(s, me, "Hollow Marauder", [at_player(them)])
    assert length(hand(s, me)) == 1
    s = play(s, me, "Hollow Marauder", [:no_target])
    assert length(hand(s, me)) == 1
  end

  test "Marvel Boy: creatures entering and power-up abilities" do
    {s, me, _, [boy]} = ready(["Marvel Boy, Noh-Varr"], 5)
    s = play(s, me, "Goliath, Mass Manipulator")
    assert counters(s, boy, :p1p1) == 1
    [goliath] = mine(s, me, "Goliath, Mass Manipulator")
    s = s |> activate(goliath.id, 0) |> choosing()
    assert counters(s, boy, :p1p1) == 2
  end

  test "Norn's Inquisitor: a counter on what transforms into a Phyrexian" do
    {s, me, _, _} = ready([], 4)
    s = play(s, me, "Norn's Inquisitor")
    [incubator] = tokens(s, me, :incubator)
    s = s |> activate(incubator.id, 0) |> choosing()
    assert size(s, incubator.id) == {3, 3}
  end

  describe "Skyshroud Ambush" do
    test "a card for a fight won" do
      {s, me, them, [giant]} = ready(["Wildfire Elemental"])
      {[bear], s} = put_all(s, them, ["Grizzly Bears"])
      s = play(s, me, "Skyshroud Ambush", [at_permanent(giant), at_permanent(bear)])
      assert length(hand(s, me)) == 1
      refute on_battlefield?(s, bear)
    end

    test "none if both die" do
      {s, me, them, [mine]} = ready(["Grizzly Bears"])
      {[bear], s} = put_all(s, them, ["Grizzly Bears"])
      s = play(s, me, "Skyshroud Ambush", [at_permanent(mine), at_permanent(bear)])
      assert hand(s, me) == []
    end
  end

  test "Stubborn Burrowfiend: only the first time it's saddled each turn" do
    {s, me, _, [mount, a, b]} =
      ready(["Stubborn Burrowfiend", "Grizzly Bears", "Wildfire Elemental"])

    s = library(s, me, ["Grizzly Bears", "Wildfire Elemental", "Forest", "Forest", "Forest"])
    s = Enum.reduce([mount, a, b], s, &awake(&2, &1))
    s = s |> again(me) |> activate(mount, 0, [{:tap, a}]) |> choosing()
    assert State.permanent(s, mount).saddled
    assert size(s, mount) == {4, 4}
    s = s |> activate(mount, 0, [{:tap, b}]) |> choosing()
    assert size(s, mount) == {4, 4}
    assert length(graveyard(s, me)) == 2
  end

  test "Tibalt: opponents can't gain life, you can" do
    {s, me, them, _} = ready(["Tibalt, Rakish Instigator"])
    s = Doppelgang.Events.apply(s, {:gain_life, them, 3})
    s = Doppelgang.Events.apply(s, {:gain_life, me, 3})
    assert {life(s, me), life(s, them)} == {23, 20}
  end

  test "Watcher of the Spheres: flying creature spells cost less" do
    {s, me, _, _} = ready(["Watcher of the Spheres"])
    {_, s} = only(s, me, ["Plains", "Plains", "Plains", "Plains"])
    {angel, s} = give(s, me, "Serra Angel")
    {giant, s} = give(s, me, "Colossal Dreadmaw")
    s = again(s, me)
    assert {:cast, angel} in options(s)
    refute {:cast, giant} in options(s)
  end

  describe "Wizard's Rockets" do
    test "X mana for X, and a card as it goes" do
      {s, me, them, _} = ready()
      {[rockets | _], s} = only(s, me, ["Wizard's Rockets", "Forest", "Forest", "Forest"])
      forest = List.last(mine(s, me, "Forest"))
      floating = act!(s, {:activate, forest.id, 0})
      # With one mana in the pool, X is 1 or 0.
      assert length(for {:activate, ^rockets, i} <- options(floating), do: i) == 2
      {bolt, s} = give(s, me, "Lightning Bolt")
      s = again(s, me)
      s = s |> act!({:cast, bolt}) |> act!(at_player(them)) |> pay() |> choosing()
      assert graveyard(s, me) |> Enum.sort() == ["Lightning Bolt", "Wizard's Rockets"]
      assert length(hand(s, me)) == 1
    end

    test "an ability for each X is one to a deck's synergies" do
      profile = Task.async(fn -> Doppelgang.Synergy.profile("Wizard's Rockets") end)
      assert %Doppelgang.Synergy.Profile{} = Task.await(profile, 5_000)
    end

    test "for nothing, a card" do
      {s, me, _, _} = ready()
      {[rockets], s} = only(s, me, ["Wizard's Rockets"])
      assert [{:activate, ^rockets, i}] = for({:activate, ^rockets, _} = o <- options(s), do: o)
      s = s |> act!({:activate, rockets, i}) |> choosing()
      assert length(hand(s, me)) == 1
      assert mine(s, me, "Wizard's Rockets") == []
    end
  end
end
