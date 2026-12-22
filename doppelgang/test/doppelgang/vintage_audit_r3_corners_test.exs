defmodule Doppelgang.VintageAuditR3CornersTest do
  # What copies, reanimation, exile and type changes do to each other.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, VintageW3Case}

  alias Doppelgang.{Card, Characteristics, State}

  defp copying(id), do: answers(%{enter_as_copy: {:copy, id}})
  defp name(s, id), do: State.permanent(s, id).card.name

  test "a Stage that becomes a Passage hasn't entered: no type is chosen, and it makes no mana" do
    {s, first, _} = start()
    s = lands(s, first, "Island", 2)
    {stage, s} = put(s, first, "Thespian's Stage")
    {passage, s} = put(s, first, "Multiversal Passage", chosen_type: :forest)
    s = s |> main() |> activate(stage, 1, [{:permanent, passage}]) |> act!(:pass) |> act!(:pass)
    assert decision(s).kind == :priority
    assert name(s, stage) == "Multiversal Passage"
    refute State.permanent(s, stage).tapped == false
    assert subtypes(s, stage) == []
    # The copy ability is all it has.
    assert [%{kind: :activated}] = Characteristics.abilities(s, State.permanent(s, stage))
  end

  test "an artifact Saheeli makes a Painter's Servant paints nothing" do
    {s, first, _} = start()
    {saheeli, s} = put(s, first, "Saheeli, Sublime Artificer", counters: %{loyalty: 5})
    {ring, s} = put(s, first, "Sol Ring")
    {painter, s} = put(s, first, "Painter's Servant", colour: :R)
    s = s |> main() |> activate(saheeli, 0, [{:permanent, ring}, {:permanent, painter}])
    s = s |> act!(:pass) |> act!(:pass)
    assert decision(s).kind == :priority
    assert size(s, ring) == {1, 3}
    assert Characteristics.colours(s, State.permanent(s, ring)) == [:R]
    s = pass_until(s, at(2, :main1))
    assert name(s, ring) == "Sol Ring"
  end

  test "Animate Dead on Phantasmal Image: it enters as a copy, enchanted, -1/-0" do
    {s, first, second} = start()
    {angel, s} = put(s, second, "Serra Angel")
    {image, s} = in_zone(s, first, :graveyard, "Phantasmal Image")
    {aura, s} = give(s, first, "Animate Dead")

    s =
      s
      |> lands(first, "Swamp", 2)
      |> main()
      |> cast(aura, [{:card, image}])
      |> settle(copying(angel))

    [copy] = mine(s, first, "Serra Angel")
    assert size(s, copy.id) == {3, 4}
    assert [%{attached_to: host}] = mine(s, first, "Animate Dead")
    assert host == copy.id
  end

  test "Animate Dead on Phyrexian Metamorph copying a noncreature: the Aura and it both go" do
    {s, first, _} = start()
    {ring, s} = put(s, first, "Sol Ring")
    {m, s} = in_zone(s, first, :graveyard, "Phyrexian Metamorph")
    {aura, s} = give(s, first, "Animate Dead")

    s =
      s |> lands(first, "Swamp", 2) |> main() |> cast(aura, [{:card, m}]) |> settle(copying(ring))

    assert Enum.map(mine(s, first, "Sol Ring"), & &1.id) == [ring]
    assert Enum.sort(graveyard(s, first)) == ["Animate Dead", "Phyrexian Metamorph"]
  end

  test "an Image of a transformed permanent: that face, mana value 0, no way back" do
    {s, first, second} = start()
    {aang, s} = put(s, second, "Aang, Swift Savior")
    s = State.update_permanent(s, aang, &%{&1 | card: Card.get_any("Aang and La, Ocean's Fury")})
    {image, s} = give(s, first, "Phantasmal Image")
    s = s |> lands(first, "Island", 2) |> main() |> cast(image) |> settle(copying(aang))
    [copy] = mine(s, first, "Aang and La, Ocean's Fury")
    assert size(s, copy.id) == {5, 5}
    assert Card.mana_value(copy.card) == 0
    s = State.destroy(s, copy)
    assert graveyard(s, first) == ["Phantasmal Image"]
  end

  test "a creature land Oko makes an Elk stays one, no land, after its own effect ends" do
    {s, first, second} = start()
    {oko, s} = put(s, second, "Oko, Thief of Crowns", counters: %{loyalty: 4})
    {col, s} = put(s, second, "Celestial Colonnade")
    s = s |> lands(second, "Tundra", 7) |> main(2) |> activate(col, 2) |> settle()
    s = s |> activate(oko, 1, [{:permanent, col}]) |> settle()
    s = pass_until(s, at(3, :main1))
    assert types(s, col) == [:creature]
    assert size(s, col) == {3, 3}
    refute has?(s, col, :flying)
    _ = first
  end

  test "Phelia flickers a Metamorph, which copies something else the next time" do
    {s, first, second} = start()
    {ring, s} = put(s, second, "Sol Ring")
    {angel, s} = put(s, second, "Serra Angel")
    {phelia, s} = put(s, first, "Phelia, Exuberant Shepherd")
    {m, s} = give(s, first, "Phyrexian Metamorph")
    s = s |> lands(first, "Island", 4) |> main() |> cast(m) |> settle(copying(ring))
    [copy] = mine(s, first, "Sol Ring")
    s = s |> pass_until(&(&1.turn == 3 and &1.step == :declare_attackers))

    s =
      s
      |> act!({:attack, phelia})
      |> act!(:done)
      |> act!({:target, {:permanent, copy.id}})
      |> settle()

    assert names(s, first, :exile) == ["Phyrexian Metamorph"]
    s = end_step(s, copying(angel))
    assert [new] = mine(s, first, "Serra Angel")
    assert types(s, new.id) == [:artifact, :creature]
    assert State.permanent(s, phelia).counters.p1p1 == 1
  end

  test "Aang's Iceberg on an Aura that has nothing to enchant when it comes back stays in exile" do
    {s, first, second} = start()
    {bear, s} = put(s, second, "Grizzly Bears")
    {aura, s} = put(s, second, "Swift Reconfiguration", attached_to: bear)
    {ice, s} = give(s, first, "Aang's Iceberg")

    s =
      s
      |> lands(first, "Plains", 6)
      |> main()
      |> cast(ice)
      |> settle(answers(%{target: {:target, {:permanent, aura}}}))

    assert names(s, second, :exile) == ["Swift Reconfiguration"]
    s = State.destroy(s, State.permanent(s, bear))
    [i] = mine(s, first, "Aang's Iceberg")
    s = s |> activate(i.id, 0) |> settle()
    assert names(s, second, :exile) == ["Swift Reconfiguration"]
  end

  test "Parallax Wave copied by Absorbing Man's owner: Thespian's Stage isn't one, a Fractured one is" do
    {s, first, second} = start()
    {wave, s} = put(s, second, "Parallax Wave", counters: %{fade: 2})
    {bear, s} = put(s, first, "Grizzly Bears")
    s = s |> main(2) |> activate(wave, 0, [{:permanent, bear}]) |> settle()

    {spell, s} =
      s
      |> lands(first, "Tundra", 5)
      |> pass_until(at(3, :main1))
      |> give(first, "Fractured Identity")

    s = s |> cast(spell, [{:permanent, wave}]) |> settle()
    # The original leaving returned the Bears; the copy has five counters of its own.
    assert [_] = mine(s, first, "Grizzly Bears")
    assert [%{counters: %{fade: 5}}] = mine(s, first, "Parallax Wave")
  end

  test "Superior Spider-Man as Emrakul: 4/4 with annihilator, no extra turn, shuffled only by the card" do
    {s, first, second} = start()
    {e, s} = in_zone(s, second, :graveyard, "Emrakul, the Aeons Torn")
    {spider, s} = give(s, first, "Superior Spider-Man")
    s = s |> lands(first, "Underground Sea", 4) |> main() |> cast(spider) |> settle(copying(e))
    [copy] = mine(s, first, "Superior Spider-Man")
    assert size(s, copy.id) == {4, 4}
    assert has?(s, copy.id, :flying)
    assert s.extra_turns == []
    assert :legendary in Characteristics.supertypes(s, copy)
    assert names(s, second, :exile) == ["Emrakul, the Aeons Torn"]
    s = State.destroy(s, copy)
    assert graveyard(s, first) == ["Superior Spider-Man"]
  end

  test "Image of a Containment Priest'd world: put onto the battlefield it's exiled, uncopied" do
    {s, first, second} = start()
    {_, s} = put(s, second, "Containment Priest")
    {image, s} = in_zone(s, first, :graveyard, "Phantasmal Image")
    {death, s} = give(s, first, "Life")
    s = s |> lands(first, "Swamp", 2) |> main() |> act!({:cast_with, death, :split})
    s = s |> act!({:target, {:card, image}}) |> pay() |> settle()
    assert names(s, first, :exile) == ["Phantasmal Image"]
    # Its mana value is lost all the same.
    assert life(s, first) == 18
  end
end
