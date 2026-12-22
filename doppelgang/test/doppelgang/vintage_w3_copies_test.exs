defmodule Doppelgang.VintageW3CopiesTest do
  # Vintage Cube, copies: cards that enter as or become one, and tokens that are.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, VintageW3Case}

  alias Doppelgang.{Characteristics, State}

  test "Phantasmal Image is an Illusion too, and is sacrificed when a spell or ability targets it" do
    {s, first, second} = start()
    {bear, s} = put(s, second, "Grizzly Bears")
    {image, s} = give(s, first, "Phantasmal Image")
    {bolt, s} = give(s, first, "Lightning Bolt")
    s = s |> lands(first, "Island", 2) |> lands(first, "Mountain", 1) |> main() |> cast(image)
    s = s |> act!(:pass) |> act!(:pass) |> act!({:copy, bear})
    [copy] = mine(s, first, "Grizzly Bears")
    assert size(s, copy.id) == {2, 2}
    assert subtypes(s, copy.id) == [:bear, :illusion]
    s = s |> cast(bolt, [{:permanent, copy.id}]) |> act!(:pass) |> act!(:pass)
    # The trigger resolves first; the Bolt then has no target.
    assert mine(s, first, "Grizzly Bears") == []
    assert graveyard(s, first) == ["Phantasmal Image"]
  end

  test "an ability targeting Phantasmal Image has it sacrificed too" do
    {s, first, second} = start()
    {bear, s} = put(s, second, "Grizzly Bears")
    {jitte, s} = put(s, first, "Umezawa's Jitte")
    {image, s} = give(s, first, "Phantasmal Image")
    s = s |> lands(first, "Island", 4) |> main() |> cast(image)
    s = s |> act!(:pass) |> act!(:pass) |> act!({:copy, bear})
    [copy] = mine(s, first, "Grizzly Bears")
    s = s |> activate(jitte, 3, [{:permanent, copy.id}])
    s = s |> act!(:pass) |> act!(:pass)
    assert mine(s, first, "Grizzly Bears") == []
  end

  describe "Phyrexian Metamorph" do
    test "copies an artifact, or a creature that's then an artifact too" do
      {s, first, second} = start()
      {bear, s} = put(s, second, "Grizzly Bears")
      {ring, s} = put(s, second, "Sol Ring")
      s = lands(s, first, "Island", 8)
      {a, s} = give(s, first, "Phyrexian Metamorph")
      {b, s} = give(s, first, "Phyrexian Metamorph")
      s = s |> main() |> cast(a) |> settle(answers(%{enter_as_copy: {:copy, bear}}))
      s = s |> cast(b) |> settle(answers(%{enter_as_copy: {:copy, ring}}))
      [copy] = mine(s, first, "Grizzly Bears")
      assert types(s, copy.id) == [:artifact, :creature]
      assert [_] = mine(s, first, "Sol Ring")
    end

    test "a copy enters with the counters the copied card enters with (707.5)" do
      {s, first, second} = start()
      {wish, s} = put(s, second, "Wishclaw Talisman")
      s = lands(s, first, "Island", 4)
      {m, s} = give(s, first, "Phyrexian Metamorph")
      s = s |> main() |> cast(m) |> settle(answers(%{enter_as_copy: {:copy, wish}}))
      assert [%{counters: %{wish: 3}}] = mine(s, first, "Wishclaw Talisman")
    end
  end

  test "Superior Spider-Man copies a creature card in a graveyard, a 4/4 under his own name, and exiles it" do
    {s, first, second} = start()
    {serra, s} = in_zone(s, second, :graveyard, "Serra Angel")
    {spider, s} = give(s, first, "Superior Spider-Man")
    s = lands(s, first, "Underground Sea", 4)
    s = s |> main() |> cast(spider) |> settle(answers(%{enter_as_copy: {:copy, serra}}))
    [copy] = mine(s, first, "Superior Spider-Man")
    assert size(s, copy.id) == {4, 4}
    assert has?(s, copy.id, :flying)
    assert subtypes(s, copy.id) == [:angel, :hero, :human, :spider]
    assert names(s, second, :exile) == ["Serra Angel"]
  end

  test "a copy of a card that enters as a copy chooses again, but never the same card (no loop)" do
    {s, first, _} = start()
    {other, s} = in_zone(s, first, :graveyard, "Superior Spider-Man")
    {bear, s} = in_zone(s, first, :graveyard, "Grizzly Bears")
    {spider, s} = give(s, first, "Superior Spider-Man")
    s = lands(s, first, "Underground Sea", 4)
    s = s |> main() |> cast(spider) |> act!(:pass) |> act!(:pass) |> act!({:copy, other})
    assert options(s) == [{:copy, bear}, :no_copy]
    s = s |> act!({:copy, bear}) |> settle()
    assert [%{id: id}] = mine(s, first, "Superior Spider-Man")
    assert size(s, id) == {4, 4}
    assert Enum.sort(names(s, first, :exile)) == ["Grizzly Bears", "Superior Spider-Man"]
  end

  test "Absorbing Man becomes a copy of a land that's still a legendary 4/4, until your next turn" do
    {s, first, _} = start()
    {man, s} = put(s, first, "Absorbing Man")
    {land, s} = put(s, first, "Island")
    s = pass_until(s, &(&1.step == :main1 and &1.pending != nil))
    s = s |> act!({:target, {:permanent, land}}) |> settle()
    assert types(s, man) == [:creature, :land]
    assert subtypes(s, man) == [:human, :island, :villain]
    assert size(s, man) == {4, 4}
    assert has?(s, man, :vigilance)
    assert State.permanent(s, man).card.name == "Absorbing Man"
    assert :legendary in Characteristics.supertypes(s, State.permanent(s, man))
    assert {:activate, man, 0} in options(s)
    s = pass_until(s, at(2, :main1))
    assert types(s, man) == [:creature, :land]
    s = pass_until(s, &(&1.turn == 3 and &1.pending != nil))
    assert types(s, man) == [:creature]
  end

  describe "Saheeli, Sublime Artificer" do
    test "makes an artifact a copy of another creature until end of turn, an artifact still" do
      {s, first, _} = start()
      {saheeli, s} = put(s, first, "Saheeli, Sublime Artificer", counters: %{loyalty: 5})
      {ring, s} = put(s, first, "Sol Ring")
      {angel, s} = put(s, first, "Serra Angel")
      s = s |> main() |> act!({:activate, saheeli, 0}) |> act!({:target, {:permanent, ring}})
      # Another target: not the same artifact.
      refute {:target, {:permanent, ring}} in options(s)
      s = s |> act!({:target, {:permanent, angel}}) |> settle()
      assert types(s, ring) == [:artifact, :creature]
      assert size(s, ring) == {4, 4}
      s = pass_until(s, at(2, :main1))
      assert State.permanent(s, ring).card.name == "Sol Ring"
    end

    test "needs two targets: with one artifact and nothing else the ability can't be activated" do
      {s, first, _} = start()
      {saheeli, s} = put(s, first, "Saheeli, Sublime Artificer", counters: %{loyalty: 5})
      {ring, s} = put(s, first, "Sol Ring")
      s = main(s)
      refute {:activate, saheeli, 0} in options(s)
      # A creature that's no artifact can only be the second.
      {bear, s} = put(s, first, "Grizzly Bears")
      s = act!(s, {:activate, saheeli, 0})
      assert options(s) == [target: {:permanent, ring}]
      s = act!(s, {:target, {:permanent, ring}})
      assert options(s) == [target: {:permanent, bear}]
    end

    test "a permanent copy is one again when the shorter copy ends" do
      {s, first, _} = start()
      {saheeli, s} = put(s, first, "Saheeli, Sublime Artificer", counters: %{loyalty: 5})
      {ring, s} = put(s, first, "Sol Ring")
      {metamorph, s} = give(s, first, "Phyrexian Metamorph")
      {angel, s} = put(s, first, "Serra Angel")
      s = s |> lands(first, "Island", 4) |> main() |> cast(metamorph)
      s = settle(s, answers(%{enter_as_copy: {:copy, ring}}))
      [copy] = Enum.reject(mine(s, first, "Sol Ring"), &(&1.id == ring))
      s = s |> activate(saheeli, 0, [{:permanent, copy.id}, {:permanent, angel}]) |> settle()
      assert size(s, copy.id) == {4, 4}
      s = pass_until(s, at(2, :main1))
      assert State.permanent(s, copy.id).card.name == "Sol Ring"
    end
  end

  test "Thespian's Stage copies a land and can copy again" do
    {s, first, _} = start()
    {stage, s} = put(s, first, "Thespian's Stage")
    {tundra, s} = put(s, first, "Tundra")
    {swamp, s} = put(s, first, "Swamp")
    s = s |> lands(first, "Island", 5) |> main() |> activate(stage, 1, [{:permanent, tundra}])
    s = settle(s)
    assert State.permanent(s, stage).card.name == "Tundra"
    # Tundra's two mana abilities, then this one.
    s = pass_until(s, at(3, :main1))
    s = s |> activate(stage, 2, [{:permanent, swamp}]) |> settle()
    assert State.permanent(s, stage).card.name == "Swamp"
    assert length(Characteristics.abilities(s, State.permanent(s, stage))) == 2
  end

  test "Thespian's Stage as Dark Depths, with no ice counters, is Marit Lage" do
    {s, first, _} = start()
    {stage, s} = put(s, first, "Thespian's Stage")
    {depths, s} = put(s, first, "Dark Depths", counters: %{ice: 10})
    s = s |> lands(first, "Island", 2) |> main() |> activate(stage, 1, [{:permanent, depths}])
    s = settle(s, answers(%{legend_rule: {:keep, stage}}))
    assert [lage] = mine(s, first, "Marit Lage")
    assert size(s, lage.id) == {20, 20}
    refute on_battlefield?(s, stage)
  end

  test "Fractured Identity: every player but its controller gets a copy" do
    {s, first, second} = start()
    {angel, s} = put(s, second, "Serra Angel")
    {spell, s} = give(s, first, "Fractured Identity")
    s = lands(s, first, "Tundra", 5)
    s = s |> main() |> cast(spell, [{:permanent, angel}]) |> settle()
    assert names(s, second, :exile) == ["Serra Angel"]
    assert [%{token: true}] = mine(s, first, "Serra Angel")
    assert mine(s, second, "Serra Angel") == []
  end

  test "a token copy of an Aura enchants what its controller chooses (303.4f)" do
    {s, first, second} = start()
    {bear, s} = put(s, first, "Grizzly Bears")
    {theirs, s} = put(s, second, "Serra Angel")
    {aura, s} = put(s, second, "Swift Reconfiguration", attached_to: bear)
    {spell, s} = give(s, first, "Fractured Identity")
    s = lands(s, first, "Tundra", 5)
    s = s |> main() |> cast(spell, [{:permanent, aura}])
    s = settle(s, answers(%{choose_host: {:host, {:permanent, theirs}}}))
    assert [%{attached_to: ^theirs}] = mine(s, first, "Swift Reconfiguration")
    assert types(s, theirs) == [:artifact]
    assert types(s, bear) == [:creature]
  end

  describe "a creature that dies leaves a copy, once" do
    test "Sphinx of False Conclusions" do
      {s, first, second} = start()
      {_, s} = put(s, second, "Sphinx of False Conclusions")
      {a, s} = give(s, first, "Swords to Plowshares")
      {b, s} = give(s, first, "Lightning Bolt")
      {c, s} = give(s, first, "Lightning Bolt")
      s = s |> lands(first, "Plateau", 3) |> main()
      _ = a
      [sphinx] = mine(s, second, "Sphinx of False Conclusions")
      s = s |> cast(b, [{:permanent, sphinx.id}]) |> settle()
      assert [%{token: true} = copy] = mine(s, second, "Sphinx of False Conclusions")
      s = s |> cast(c, [{:permanent, copy.id}]) |> settle()
      assert mine(s, second, "Sphinx of False Conclusions") == []
    end

    test "Vaultborn Tyrant's is an artifact, and entering gains 3 life and a card" do
      {s, first, second} = start()
      {tyrant, s} = put(s, second, "Vaultborn Tyrant")
      {spell, s} = give(s, first, "Murder")
      s = lands(s, first, "Swamp", 3)
      hand = length(State.hand(s, second))
      s = s |> main() |> cast(spell, [{:permanent, tyrant}]) |> settle()
      assert [copy] = mine(s, second, "Vaultborn Tyrant")
      assert types(s, copy.id) == [:artifact, :creature]
      assert life(s, second) == 23
      assert length(State.hand(s, second)) == hand + 1
    end
  end

  test "Sage of the Skies copies itself only if it isn't the turn's first spell" do
    for {others, copies} <- [{0, 1}, {1, 2}] do
      {s, first, _} = start()
      {sage, s} = give(s, first, "Sage of the Skies")
      s = lands(s, first, "Plains", 4)

      s =
        Enum.reduce(1..others//1, main(s), fn _, s ->
          {mox, s} = give(s, first, "Mox Pearl")
          s |> cast(mox) |> settle()
        end)

      s = s |> cast(sage) |> settle()
      assert length(mine(s, first, "Sage of the Skies")) == copies
    end
  end
end
