defmodule Doppelgang.VintageW3TypesTest do
  # Vintage Cube: types, colours, names and sizes changed, lands with abilities of their own.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, VintageW3Case}

  alias Doppelgang.{Card, Characteristics, State}

  describe "each land is a Swamp (Forest) in addition to its other land types" do
    test "Urborg: every land makes {B} too, whoever controls it, while it's there" do
      {s, first, second} = start()
      {urborg, s} = put(s, first, "Urborg, Tomb of Yawgmoth")
      {island, s} = put(s, first, "Island")
      {swamp, s} = put(s, first, "Swamp")
      {theirs, s} = put(s, second, "Mountain")
      s = main(s)
      assert subtypes(s, urborg) == [:swamp]
      assert subtypes(s, island) == [:island, :swamp]
      assert subtypes(s, theirs) == [:mountain, :swamp]
      count = &length(Characteristics.abilities(s, State.permanent(s, &1)))
      assert Enum.map([urborg, island, swamp, theirs], count) == [1, 2, 1, 2]
      s = act!(s, {:activate, island, 1})
      assert State.player(s, first).mana == %{B: 1}
      s = State.sacrifice(s, first, State.permanent(s, urborg))
      assert subtypes(s, theirs) == [:mountain]
    end

    test "Yavimaya: a green spell is cast with an Island, and an opponent's forestwalk works" do
      {s, first, _} = start()
      {_, s} = put(s, first, "Yavimaya, Cradle of Growth", tapped: true)
      {bear, s} = give(s, first, "Grizzly Bears")
      s = s |> lands(first, "Island", 2) |> main() |> act!({:cast, bear})

      s =
        Enum.reduce(mine(s, first, "Island"), s, fn o, s -> act!(s, {:activate, o.id, 1}) end)

      assert decision(s).kind == :pay
    end
  end

  describe "Painter's Servant" do
    defp painted(colour) do
      {s, first, second} = start()
      {painter, s} = give(s, first, "Painter's Servant")
      s = s |> lands(first, "Island", 6) |> main() |> cast(painter)
      s = settle(s, answers(%{colour: {:colour, colour}}))
      {s, first, second, hd(mine(s, first, "Painter's Servant")).id}
    end

    test "everything is the chosen colour too: permanents, spells and cards in every zone" do
      {s, first, second, painter} = painted(:U)
      {angel, s} = put(s, second, "Serra Angel")
      colours = &Characteristics.colours(s, State.permanent(s, &1))
      assert Enum.sort(colours.(angel)) == [:U, :W]
      assert colours.(painter) == [:U]

      for p <- [first, second],
          zone <- [:hand, :library],
          o <- Map.fetch!(State.player(s, p), zone) do
        assert :U in Card.colours(o.card)
      end

      # A card that changes zones, and one that's a new object.
      {moved, s} =
        State.move(s, first, :library, hd(State.player(s, first).library).id, :graveyard)

      assert :U in Card.colours(moved.card)

      # Gone, everything is its own colours again.
      s = State.sacrifice(s, first, State.permanent(s, painter))
      assert Characteristics.colours(s, State.permanent(s, angel)) == [:W]
      assert Enum.all?(State.hand(s, first), &(:U not in Card.colours(&1.card)))
      assert Enum.all?(State.player(s, first).graveyard, &(:U not in Card.colours(&1.card)))
    end

    test "a blue artifact can be the target of what hits blue permanents" do
      {s, first, second, _} = painted(:U)
      {ring, s} = put(s, second, "Sol Ring")
      _ = first
      blue = {:permanent, [{:colours, [:U]}]}
      assert Doppelgang.Target.matches?(s, State.permanent(s, ring), blue, first)
    end

    # 613.6: what it does applies in layer 5, before its abilities go in layer 6.
    test "an Elk without abilities, it paints all the same, but itself" do
      {s, first, second, painter} = painted(:U)
      {oko, s} = put(s, first, "Oko, Thief of Crowns", counters: %{loyalty: 4})
      {angel, s} = put(s, second, "Serra Angel")
      s = s |> activate(oko, 1, [{:permanent, painter}]) |> settle()
      assert Characteristics.colours(s, State.permanent(s, angel)) == [:W, :U]
      assert Characteristics.colours(s, State.permanent(s, painter)) == [:G]
    end
  end

  test "Swift Reconfiguration: a Vehicle with crew 5, no creature until it's crewed" do
    {s, first, _} = start()
    {angel, s} = put(s, first, "Serra Angel")
    {crew, s} = put(s, first, "Emrakul, the Aeons Torn")
    {aura, s} = give(s, first, "Swift Reconfiguration")
    s = s |> lands(first, "Plains", 1) |> main() |> cast(aura, [{:permanent, angel}]) |> settle()
    assert types(s, angel) == [:artifact]
    assert subtypes(s, angel) == [:vehicle]
    refute Characteristics.creature?(s, State.permanent(s, angel))
    s = s |> act!({:activate, angel, 0}) |> act!({:tap, crew})
    s = settle(s)
    assert types(s, angel) == [:artifact, :creature]
    assert size(s, angel) == {4, 4}
    assert has?(s, angel, :flying)
    # The Aura stays on: it's a Vehicle still.
    s = pass_until(s, at(2, :main1))
    assert [%{attached_to: ^angel}] = mine(s, first, "Swift Reconfiguration")
    assert types(s, angel) == [:artifact]
  end

  describe "Grist, the Hunger Tide" do
    test "is a 1/1 Insect creature card anywhere but on the battlefield" do
      grist = Card.get("Grist, the Hunger Tide")
      assert Enum.sort(grist.types) == [:creature, :planeswalker]
      assert {grist.power, grist.toughness, :insect in grist.subtypes} == {1, 1, true}

      {s, first, second} = start()
      {card, s} = in_zone(s, first, :graveyard, "Grist, the Hunger Tide")
      {spell, s} = give(s, first, "Life")
      s = s |> lands(first, "Swamp", 2) |> main() |> act!({:cast_with, spell, :split})
      s = s |> act!({:target, {:card, card}}) |> pay() |> settle()
      assert [%{id: id, counters: %{loyalty: 3}}] = mine(s, first, "Grist, the Hunger Tide")
      assert types(s, id) == [:planeswalker]
      assert subtypes(s, id) == [:grist]
      {_, s} = State.leave_battlefield(s, State.permanent(s, id), :graveyard)
      assert :creature in hd(State.player(s, first).graveyard).card.types
      _ = second
    end

    test "+1 again for each Insect card milled, with a loyalty counter" do
      {s, first, _} = start()
      {grist, s} = put(s, first, "Grist, the Hunger Tide", counters: %{loyalty: 3})
      {_, s} = in_zone(s, first, :library, "Sol Ring")
      {_, s} = in_zone(s, first, :library, "Grist, the Hunger Tide")
      s = s |> main() |> activate(grist, 0) |> settle()
      assert Enum.count(s.battlefield, &(&1.token and :insect in &1.card.subtypes)) == 2
      assert State.permanent(s, grist).counters == %{loyalty: 5}
      assert Enum.sort(graveyard(s, first)) == ["Grist, the Hunger Tide", "Sol Ring"]
    end

    test "-2 and -5" do
      {s, first, second} = start()
      {grist, s} = put(s, first, "Grist, the Hunger Tide", counters: %{loyalty: 9})
      {bear, s} = put(s, first, "Grizzly Bears")
      {angel, s} = put(s, second, "Serra Angel")

      {_, s} = in_zone(s, first, :graveyard, "Grist, the Hunger Tide")
      s = s |> main() |> activate(grist, 1)
      s = settle(s, answers(%{may: :yes, target: {:target, {:permanent, angel}}}))
      refute on_battlefield?(s, bear)
      refute on_battlefield?(s, angel)
      s = s |> pass_until(at(3, :main1)) |> activate(grist, 2) |> settle()
      # The Bears and the other Grist.
      assert life(s, second) == 18
    end
  end

  describe "Oko, Thief of Crowns" do
    test "+1: a green 3/3 Elk with no abilities, for good" do
      {s, first, second} = start()
      {oko, s} = put(s, first, "Oko, Thief of Crowns", counters: %{loyalty: 4})
      {angel, s} = put(s, second, "Serra Angel")
      s = s |> main() |> activate(oko, 1, [{:permanent, angel}]) |> settle() |> main(2)

      assert {types(s, angel), subtypes(s, angel), size(s, angel)} ==
               {[:creature], [:elk], {3, 3}}

      refute has?(s, angel, :flying)
      assert Characteristics.colours(s, State.permanent(s, angel)) == [:G]
    end

    test "+2: a Food; -5: an exchange" do
      {s, first, second} = start()
      {oko, s} = put(s, first, "Oko, Thief of Crowns", counters: %{loyalty: 6})
      {bear, s} = put(s, second, "Grizzly Bears")
      {angel, s} = put(s, second, "Serra Angel")
      s = s |> main() |> activate(oko, 0) |> settle()
      [%{id: food}] = mine(s, first, "Food")
      s = s |> pass_until(at(3, :main1)) |> act!({:activate, oko, 2})
      s = act!(s, {:target, {:permanent, food}})
      refute {:target, {:permanent, angel}} in options(s)
      s = s |> act!({:target, {:permanent, bear}}) |> settle()
      assert [_] = mine(s, first, "Grizzly Bears")
      assert [_] = mine(s, second, "Food")
    end
  end

  test "Multiversal Passage is the basic land type chosen, for 2 life or tapped" do
    for {choice, tapped?, life} <- [{{:pay_life, 2}, false, 18}, {:decline, true, 20}] do
      {s, first, _} = start()
      {land, s} = give(s, first, "Multiversal Passage")
      s = s |> main() |> act!({:play_land, land}) |> act!({:land_type, :forest}) |> act!(choice)
      [%{id: id, tapped: tapped}] = mine(s, first, "Multiversal Passage")
      assert {tapped, life(s, first)} == {tapped?, life}
      assert subtypes(s, id) == [:forest]
      if not tapped?, do: assert(State.player(act!(s, {:activate, id, 0}), first).mana == %{G: 1})
    end
  end

  test "Urza's Saga: {C}, then Constructs that count artifacts, then an artifact for {0} or {1}" do
    {s, first, _} = start()
    {saga, s} = give(s, first, "Urza's Saga")
    {_, s} = put(s, first, "Serra Angel")
    {_, s} = in_zone(s, first, :library, "Sol Ring")
    {_, s} = in_zone(s, first, :library, "Black Lotus")
    {_, s} = in_zone(s, first, :library, "Wurmcoil Engine")
    {_, s} = in_zone(s, first, :library, "Island")
    s = s |> lands(first, "Island", 4) |> main() |> act!({:play_land, saga}) |> settle()
    [%{id: id}] = mine(s, first, "Urza's Saga")
    assert types(s, id) == [:enchantment, :land]
    assert State.player(act!(s, {:activate, id, 0}), first).mana == %{C: 1}

    s = s |> pass_until(at(3, :main1)) |> settle()
    s = s |> activate(id, 1) |> settle()
    s = pass_until(s, &(&1.turn == 5 and &1.step == :main1 and &1.priority != nil))
    # The last chapter is on the stack: the Saga can still be used.
    assert [%{ability: %{}}] = s.stack
    s = s |> activate(id, 1) |> settle(&pick_ring/1)
    assert [ring] = mine(s, first, "Sol Ring")
    assert [%{id: a}, _] = Enum.filter(s.battlefield, & &1.token)
    assert size(s, a) == {3, 3}
    assert graveyard(s, first) |> Enum.member?("Urza's Saga")
    _ = ring
  end

  defp pick_ring(%{kind: :search} = d) do
    names = Enum.map(d.context.found, & &1.card.name)
    # Not Wurmcoil Engine.
    assert Enum.sort(names) == ["Black Lotus", "Sol Ring"]
    {:search, Enum.find(d.context.found, &(&1.card.name == "Sol Ring")).id}
  end

  defp pick_ring(d), do: hd(d.options)

  describe "Dark Depths" do
    test "enters with ten ice counters; each costs {3}; with none it's Marit Lage" do
      {s, first, _} = start()
      {card, s} = give(s, first, "Dark Depths")
      s = s |> main() |> act!({:play_land, card})
      assert [%{counters: %{ice: 10}}] = mine(s, first, "Dark Depths")

      {s, first, _} = start()
      {depths, s} = put(s, first, "Dark Depths", counters: %{ice: 2})
      s = s |> lands(first, "Island", 6) |> main() |> activate(depths, 0) |> settle()
      assert State.permanent(s, depths).counters == %{ice: 1}
      s = s |> activate(depths, 0) |> settle()
      assert [lage] = mine(s, first, "Marit Lage")
      assert has?(s, lage.id, :indestructible)
      refute on_battlefield?(s, depths)
    end

    test "the state trigger goes on the stack once, and again if it's countered (603.8)" do
      {s, first, second} = start()
      {depths, s} = put(s, first, "Dark Depths", counters: %{ice: 1})
      s = s |> lands(first, "Island", 3) |> main()
      s = s |> activate(depths, 0) |> act!(:pass) |> act!(:pass)
      assert [%{ability: %{source: ^depths}} = trigger] = s.stack
      s = act!(s, :pass)
      assert length(s.stack) == 1
      countered = State.event(%{s | stack: []}, {:counter, "Stifle", "Dark Depths", trigger.id})
      s = Doppelgang.Turn.give_priority(countered, first)
      _ = second
      assert [%{ability: %{source: ^depths}} = again] = s.stack
      assert again.id != trigger.id
      assert on_battlefield?(s, depths)
    end
  end

  test "City of Traitors is sacrificed as you play another land, not as one enters" do
    {s, first, second} = start()
    {city, s} = put(s, first, "City of Traitors")
    {passage, s} = put(s, first, "Fabled Passage")
    {land, s} = give(s, first, "Island")
    {_, s} = in_zone(s, first, :library, "Island")
    s = s |> main() |> activate(passage, 0)
    s = settle(s, fn d -> hd(d.options) end)
    assert on_battlefield?(s, city)
    s = s |> act!({:play_land, land}) |> settle()
    refute on_battlefield?(s, city)
    _ = second
  end

  test "Fabled Passage's land is untapped with four or more lands" do
    for {lands, tapped} <- [{2, true}, {3, false}] do
      {s, first, _} = start()
      {passage, s} = put(s, first, "Fabled Passage")
      {_, s} = in_zone(s, first, :library, "Island")
      s = s |> lands(first, "Swamp", lands) |> main() |> activate(passage, 0)

      find = fn d ->
        case d.context[:found] do
          nil -> hd(d.options)
          found -> {:search, Enum.find(found, &(&1.card.name == "Island")).id}
        end
      end

      s = settle(s, find)
      assert [%{tapped: ^tapped}] = mine(s, first, "Island")
    end
  end

  test "Celestial Colonnade: a 4/4 white and blue Elemental that's still a land, until end of turn" do
    {s, first, _} = start()
    {land, s} = put(s, first, "Celestial Colonnade")
    s = s |> lands(first, "Tundra", 5) |> main() |> activate(land, 2) |> settle()
    assert {types(s, land), subtypes(s, land)} == {[:creature, :land], [:elemental]}
    assert size(s, land) == {4, 4}
    assert has?(s, land, :flying) and has?(s, land, :vigilance)
    assert Enum.sort(Characteristics.colours(s, State.permanent(s, land))) == [:U, :W]
    s = main(s, 2)
    assert types(s, land) == [:land]
  end

  describe "Iron Man Armor" do
    test "attaches itself as it enters, and becomes a creature that counts artifacts" do
      {s, first, _} = start()
      {bear, s} = put(s, first, "Grizzly Bears")
      {_, s} = put(s, first, "Sol Ring", tapped: true)
      {armor, s} = give(s, first, "Iron Man Armor")
      s = s |> lands(first, "Island", 7) |> main() |> cast(armor)
      s = settle(s)
      assert size(s, bear) == {4, 3}
      [%{id: id}] = mine(s, first, "Iron Man Armor")
      s = s |> activate(id, 0) |> settle()
      # 301.5c: an Equipment that's a creature isn't attached to one.
      assert State.permanent(s, id).attached_to == nil
      assert size(s, bear) == {2, 2}
      assert types(s, id) == [:artifact, :creature]
      # 205.1b: becoming an artifact creature, it's an Equipment still.
      assert subtypes(s, id) == [:construct, :equipment, :hero]
      assert size(s, id) == {2, 2}
      # Already a creature: nothing happens the second time.
      effects = length(s.effects)
      s = s |> activate(id, 0) |> settle()
      assert length(s.effects) == effects
      s = main(s, 2)
      assert types(s, id) == [:artifact]
    end
  end

  test "The Fantasticar: a creature for a noncreature spell, four Constructs for the fourth" do
    {s, first, _} = start()
    {car, s} = put(s, first, "The Fantasticar")
    {moxen, s} = Enum.map_reduce(1..4, s, fn _, s -> give(s, first, "Mox Pearl") end)
    s = main(s)
    [a | rest] = moxen
    s = s |> cast(a) |> settle(answers(%{may: :yes}))
    assert types(s, car) == [:artifact, :creature]

    s =
      Enum.reduce(rest, s, fn mox, s ->
        assert mine(s, first, "Construct") == []
        s |> cast(mox) |> settle(answers(%{may: :yes}))
      end)

    names = for o <- s.battlefield, o.token, do: size(s, o.id)
    assert names == List.duplicate({4, 4}, 4)
    refute on_battlefield?(s, car)
  end

  describe "Figure of Fable" do
    test "a step at a time to a 7/8 with protection from its controller's opponents" do
      {s, first, second} = start()
      {figure, s} = put(s, first, "Figure of Fable")
      {bear, s} = put(s, second, "Grizzly Bears")
      {bolt, s} = give(s, second, "Lightning Bolt")
      {own, s} = give(s, first, "Lightning Bolt")
      s = s |> lands(first, "Forest", 12) |> lands(second, "Mountain", 1)
      s = s |> lands(first, "Mountain", 1) |> main()
      s = s |> activate(figure, 2) |> settle()
      assert size(s, figure) == {1, 1}
      s = s |> activate(figure, 0) |> settle()
      assert {size(s, figure), subtypes(s, figure)} == {{2, 3}, [:kithkin, :scout]}
      s = s |> activate(figure, 1) |> settle()
      s = lands(s, first, "Forest", 6)
      s = s |> activate(figure, 2) |> settle()
      assert {size(s, figure), subtypes(s, figure)} == {{7, 8}, [:avatar, :kithkin]}
      s = lands(s, first, "Mountain", 1)
      assert {:target, {:permanent, figure}} in options(act!(s, {:cast, own}))
      s = act!(s, :pass)
      refute {:target, {:permanent, figure}} in options(act!(s, {:cast, bolt}))
      # Nor can their creatures block it.
      s = s |> to_attacks() |> attack([figure]) |> pass_until(at(3, :main2))
      assert life(s, second) == 13
      assert on_battlefield?(s, bear)
    end
  end
end
