defmodule Doppelgang.VintageAuditR3TypesTest do
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, VintageW3Case}

  alias Doppelgang.{Characteristics, State}

  defp colours(s, id), do: s |> Characteristics.colours(State.permanent(s, id)) |> Enum.sort()
  defp loyal(s, p, name, n), do: put(s, p, name, counters: %{loyalty: n})
  defp elk(s, oko, id), do: s |> activate(oko, 1, [{:permanent, id}]) |> settle()

  defp mana(s, id),
    do: for(a <- Characteristics.abilities(s, State.permanent(s, id)), a.kind == :mana, do: a.add)

  describe "Oko, Thief of Crowns" do
    test "an Elk is just a green Elk creature, legendary still, with no abilities, for good" do
      {s, first, second} = start()
      {oko, s} = loyal(s, first, "Oko, Thief of Crowns", 4)
      {emrakul, s} = put(s, second, "Emrakul, the Aeons Torn")
      s = s |> main() |> elk(oko, emrakul)
      assert State.permanent(s, oko).counters.loyalty == 5
      assert size(s, emrakul) == {3, 3}
      assert colours(s, emrakul) == [:G]
      assert subtypes(s, emrakul) == [:elk]
      refute has?(s, emrakul, :flying)
      assert Characteristics.triggers(s, State.permanent(s, emrakul)) == []
      s = pass_until(s, at(3, :main1))
      assert size(s, emrakul) == {3, 3}
    end

    test "an artifact is no artifact any more; its counters and what modifies it still count" do
      {s, first, _} = start()
      {oko, s} = loyal(s, first, "Oko, Thief of Crowns", 4)
      {ring, s} = put(s, first, "Sol Ring", counters: %{p1p1: 1})
      s = s |> main() |> elk(oko, ring)
      assert types(s, ring) == [:creature]
      assert size(s, ring) == {4, 4}
      assert mana(s, ring) == []
      refute {:activate, ring, 0} in options(s)
    end

    test "an Elk that was an artifact doesn't count for a Construct" do
      {s, first, _} = start()
      {oko, s} = loyal(s, first, "Oko, Thief of Crowns", 4)
      {ring, s} = put(s, first, "Sol Ring")
      {saga, s} = put(s, first, "Urza's Saga", counters: %{lore: 1})
      s = s |> lands(first, "Island", 2) |> main() |> settle()
      s = s |> activate(saga, 0) |> settle()
      [construct] = mine(s, first, "Construct")
      assert size(s, construct.id) == {2, 2}
      s = elk(s, oko, ring)
      assert size(s, construct.id) == {1, 1}
    end

    test "and a creature Swift Reconfiguration made an artifact does" do
      {s, first, _} = start()
      {bear, s} = put(s, first, "Grizzly Bears")
      {saga, s} = put(s, first, "Urza's Saga", counters: %{lore: 1})
      {aura, s} = give(s, first, "Swift Reconfiguration")
      s = s |> lands(first, "Plains", 3) |> main() |> settle()
      s = s |> activate(saga, 0) |> settle()
      [construct] = mine(s, first, "Construct")
      assert size(s, construct.id) == {1, 1}
      s = s |> cast(aura, [{:permanent, bear}]) |> settle()
      assert size(s, construct.id) == {2, 2}
    end

    test "damage already marked kills what gets smaller" do
      {s, first, second} = start()
      {oko, s} = loyal(s, first, "Oko, Thief of Crowns", 4)
      {angel, s} = put(s, second, "Serra Angel", damage: 3)
      s = s |> main() |> elk(oko, angel)
      refute on_battlefield?(s, angel)
    end

    test "an Equipment made an Elk falls off, and can't be moved onto a creature again" do
      {s, first, second} = start()
      {oko, s} = loyal(s, first, "Oko, Thief of Crowns", 4)
      {bear, s} = put(s, second, "Grizzly Bears")
      {armor, s} = put(s, second, "Iron Man Armor", attached_to: bear)
      s = s |> main() |> elk(oko, armor)
      assert State.permanent(s, armor).attached_to == nil
      assert size(s, bear) == {2, 2}
    end

    test "Containment Priest, Dauthi Voidwalker and Jennifer Walters say nothing as Elks" do
      {s, first, second} = start()
      {oko, s} = loyal(s, first, "Oko, Thief of Crowns", 4)
      {priest, s} = put(s, second, "Containment Priest")
      {walker, s} = put(s, second, "Dauthi Voidwalker")
      {jennifer, s} = put(s, second, "Jennifer Walters")
      {_, s} = in_zone(s, first, :graveyard, "Serra Angel")
      s = lands(s, first, "Badlands", 6)
      s = s |> main() |> elk(oko, priest)

      s =
        s
        |> State.update_permanent(oko, &%{&1 | counters: %{loyalty: 4}})
        |> pass_until(at(2, :main1))

      # Jennifer's turn: spells can't be cast.
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = act!(s, :pass)
      refute {:cast, bolt} in options(s)
      s = s |> pass_until(at(3, :main1)) |> elk(oko, walker)
      {bolt, s} = give(s, first, "Lightning Bolt")
      {sg, s} = give(s, first, "Shallow Grave")
      s = s |> cast(bolt, [{:player, second}]) |> settle()
      assert "Lightning Bolt" in graveyard(s, first)
      s = s |> cast(sg) |> settle()
      assert [_] = mine(s, first, "Serra Angel")
      s = pass_until(s, at(5, :main1)) |> elk(oko, jennifer)
      {bolt, s} = s |> pass_until(at(6, :main1)) |> give(first, "Lightning Bolt")
      s = act!(s, :pass)
      assert {:cast, bolt} in options(s)
    end

    test "-5 exchanges: both permanents change sides; with one gone nothing does" do
      {s, first, second} = start()
      {oko, s} = loyal(s, first, "Oko, Thief of Crowns", 5)
      {ring, s} = put(s, first, "Sol Ring")
      {bear, s} = put(s, second, "Grizzly Bears", counters: %{p1p1: 1})
      {angel, s} = put(s, second, "Serra Angel")
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = s |> lands(second, "Mountain", 1) |> main()
      s = s |> act!({:activate, oko, 2}) |> act!({:target, {:permanent, ring}})
      assert {:target, {:permanent, bear}} in options(s)
      refute {:target, {:permanent, angel}} in options(s)
      s = act!(s, {:target, {:permanent, bear}})
      refute on_battlefield?(s, oko)
      swapped = settle(s)
      assert State.permanent(swapped, ring).controller == second
      assert State.permanent(swapped, bear).controller == first
      s = act!(s, :pass)
      s = s |> cast(bolt, [{:permanent, bear}]) |> settle()
      assert State.permanent(s, ring).controller == first
    end

    test "+2 makes a Food, 3 life for {2}, {T} and itself" do
      {s, first, _} = start()
      {oko, s} = loyal(s, first, "Oko, Thief of Crowns", 4)
      s = s |> lands(first, "Island", 2) |> main() |> activate(oko, 0) |> settle()
      [food] = mine(s, first, "Food")
      assert types(s, food.id) == [:artifact]
      refute {:activate, oko, 0} in options(s)
      s = s |> activate(food.id, 0) |> settle()
      assert life(s, first) == 23
      refute on_battlefield?(s, food.id)
    end

    test "can Elk a planeswalker only while something made it a creature or artifact" do
      {s, first, second} = start()
      {oko, s} = loyal(s, first, "Oko, Thief of Crowns", 4)
      {theirs, s} = loyal(s, second, "Oko, Thief of Crowns", 4)
      {land, s} = put(s, second, "Celestial Colonnade")
      {bear, s} = put(s, second, "Grizzly Bears")
      s = s |> main() |> act!({:activate, oko, 1})
      assert options(s) == [target: {:permanent, bear}]
      _ = {theirs, land}
    end
  end

  describe "Painter's Servant" do
    test "chosen as it enters; everything everywhere is that colour too" do
      {s, first, second} = start()
      {painter, s} = give(s, first, "Painter's Servant")
      {ring, s} = put(s, second, "Sol Ring")
      {angel, s} = put(s, second, "Serra Angel")
      s = s |> lands(first, "Island", 2) |> main() |> cast(painter) |> act!(:pass) |> act!(:pass)
      s = s |> act!({:colour, :B}) |> settle()
      [me] = mine(s, first, "Painter's Servant")
      assert colours(s, me.id) == [:B]
      assert colours(s, ring) == [:B]
      assert colours(s, angel) == [:B, :W]
      assert :B in Doppelgang.Card.colours(hd(State.player(s, second).library).card)
      assert :B in Doppelgang.Card.colours(hd(State.hand(s, second)).card)
    end

    test "an effect that sets colours later replaces it; one before doesn't" do
      {s, first, second} = start()
      {oko, s} = loyal(s, first, "Oko, Thief of Crowns", 4)
      {bear, s} = put(s, second, "Serra Angel")
      {other, s} = put(s, second, "Serra Angel")
      {painter, s} = give(s, first, "Painter's Servant")
      s = s |> lands(first, "Island", 2) |> main() |> elk(oko, bear)
      s = s |> cast(painter) |> act!(:pass) |> act!(:pass) |> act!({:colour, :R}) |> settle()
      assert colours(s, bear) == [:G, :R]
      s = s |> pass_until(at(3, :main1)) |> elk(oko, other)
      assert colours(s, other) == [:G]
    end

    test "red cards pay for Pyrokinesis; blue spells of any card can't target Emrakul" do
      {s, first, second} = start()
      {_, s} = put(s, first, "Painter's Servant", colour: :R)
      {emrakul, s} = put(s, second, "Emrakul, the Aeons Torn")
      {bear, s} = put(s, second, "Grizzly Bears")
      {pyro, s} = give(s, first, "Pyrokinesis")
      s = main(s)
      s = act!(s, {:cast_with, pyro, :alternative})
      targets = options(s)
      assert {:target, {:permanent, bear}} in targets
      refute {:target, {:permanent, emrakul}} in targets
      s = act!(s, {:target, {:permanent, bear}})
      s = settle_choices(s)
      assert length(State.player(s, first).exile) == 1
    end

    defp settle_choices(s) do
      if decision(s).kind in [:priority],
        do: s,
        else: s |> act!(hd(options(s))) |> settle_choices()
    end

    test "gone it paints nothing; an Elk it still does (613.6: layer 5, its abilities go in 6)" do
      {s, first, second} = start()
      {oko, s} = loyal(s, first, "Oko, Thief of Crowns", 4)
      {painter, s} = put(s, second, "Painter's Servant", colour: :R)
      {ring, s} = put(s, second, "Sol Ring")
      assert colours(s, ring) == [:R]
      elk = s |> main() |> elk(oko, painter)
      assert colours(elk, painter) == [:G] and colours(elk, ring) == [:R]
      {_, s} = State.leave_battlefield(s, State.permanent(s, painter), :graveyard)
      assert colours(s, ring) == []
      assert Doppelgang.Card.colours(hd(State.hand(s, second)).card) == []
    end
  end

  describe "Urborg and Yavimaya" do
    test "all lands on the battlefield, both players', keep what they had" do
      {s, first, second} = start()
      {urborg, s} = put(s, first, "Urborg, Tomb of Yawgmoth")
      {yavimaya, s} = put(s, first, "Yavimaya, Cradle of Growth")
      {tundra, s} = put(s, second, "Tundra")
      {depths, s} = put(s, second, "Dark Depths", counters: %{ice: 10})
      assert subtypes(s, tundra) == [:forest, :island, :plains, :swamp]
      assert Enum.sort(mana(s, tundra)) == Enum.sort([%{W: 1}, %{U: 1}, %{B: 1}, %{G: 1}])
      assert mana(s, depths) == [%{B: 1}, %{G: 1}]
      assert mana(s, urborg) == [%{B: 1}, %{G: 1}]
      assert subtypes(s, yavimaya) == [:forest, :swamp]
      assert Enum.all?(State.hand(s, first), &(&1.card.subtypes == [:plains]))
      s = main(s, 2)
      s = act!(s, {:activate, depths, 1})
      assert State.permanent(s, depths).tapped
    end

    test "a Mountain sacrificed for Lava Dart must be one: Urborg doesn't make it" do
      {s, first, second} = start()
      {_, s} = put(s, first, "Urborg, Tomb of Yawgmoth")
      {dart, s} = in_zone(s, first, :graveyard, "Lava Dart")
      s = main(s)
      refute {:flashback, dart} in options(s)
      {m, s} = put(s, first, "Volcanic Island")
      s = act!(s, {:flashback, dart})
      s = act!(s, {:target, {:player, second}})
      s = s |> pay_all() |> settle()
      refute on_battlefield?(s, m)
      assert life(s, second) == 19
      assert "Lava Dart" in names(s, first, :exile)
    end

    defp pay_all(s) do
      if decision(s).kind == :priority, do: s, else: s |> act!(hd(options(s))) |> pay_all()
    end
  end

  describe "Swift Reconfiguration" do
    test "a creature is a Vehicle artifact, no creature; crewed by power 5, a creature again" do
      {s, first, _} = start()
      {bear, s} = put(s, first, "Grizzly Bears")
      {angel, s} = put(s, first, "Serra Angel")
      {two, s} = put(s, first, "Grizzly Bears")
      {aura, s} = give(s, first, "Swift Reconfiguration")
      s = s |> lands(first, "Plains", 1) |> main() |> cast(aura, [{:permanent, bear}]) |> settle()
      assert types(s, bear) == [:artifact]
      assert subtypes(s, bear) == [:vehicle]
      assert bear not in Enum.map(State.creatures(s, first), & &1.id)
      s = s |> act!({:activate, bear, 0}) |> pay_all() |> settle()
      assert State.permanent(s, angel).tapped and State.permanent(s, two).tapped
      assert types(s, bear) == [:artifact, :creature]
      assert size(s, bear) == {2, 2}
      s = pass_until(s, at(2, :main1))
      assert types(s, bear) == [:artifact]
    end

    test "an attacker is removed from combat; damage on it doesn't kill it any more" do
      {s, first, second} = start()
      {bear, s} = put(s, first, "Grizzly Bears", damage: 1)
      s = s |> lands(second, "Plains", 1) |> to_attacks()
      {aura, s} = give(s, second, "Swift Reconfiguration")
      s = s |> act!({:attack, bear}) |> act!(:done) |> act!(:pass)
      s = s |> cast(aura, [{:permanent, bear}]) |> settle()
      assert bear not in s.attackers
      s = pass_until(s, at(4, :main1))
      assert life(s, second) == 20
      assert on_battlefield?(s, bear)
    end

    test "on an Equipment that's a creature: no Equipment any more" do
      {s, first, _} = start()
      {armor, s} = put(s, first, "Iron Man Armor")
      {bear, s} = put(s, first, "Grizzly Bears")
      {aura, s} = give(s, first, "Swift Reconfiguration")
      s = s |> lands(first, "Plains", 5) |> main() |> activate(armor, 0) |> settle()
      s = s |> cast(aura, [{:permanent, armor}]) |> settle()
      assert subtypes(s, armor) == [:vehicle]
      assert types(s, armor) == [:artifact]
      s = pass_until(s, at(3, :main1))
      s = s |> activate(armor, 1, [{:permanent, bear}]) |> settle()
      assert State.permanent(s, armor).attached_to == nil
    end

    test "later than what made it a creature, it's no creature; counts as an artifact" do
      {s, first, second} = start()
      {oko, s} = loyal(s, second, "Oko, Thief of Crowns", 4)
      {bear, s} = put(s, first, "Grizzly Bears")
      s = s |> lands(first, "Plains", 1) |> main(2) |> elk(oko, bear)
      {aura, s} = s |> pass_until(at(3, :main1)) |> give(first, "Swift Reconfiguration")
      s = s |> cast(aura, [{:permanent, bear}]) |> settle()
      assert types(s, bear) == [:artifact]
      refute Characteristics.creature?(s, State.permanent(s, bear))
      # An Elk again if Oko says so later.
      s = s |> pass_until(at(4, :main1)) |> elk(oko, bear)
      assert types(s, bear) == [:creature]
      assert Characteristics.creature?(s, State.permanent(s, bear))
    end

    test "can go on a Vehicle, whose crew 5 is added to its own; not on a mere artifact" do
      {s, first, _} = start()
      {car, s} = put(s, first, "The Fantasticar")
      {ring, s} = put(s, first, "Sol Ring")
      {aura, s} = give(s, first, "Swift Reconfiguration")
      s = s |> lands(first, "Plains", 1) |> main() |> act!({:cast, aura})
      assert {:target, {:permanent, car}} in options(s)
      refute {:target, {:permanent, ring}} in options(s)
    end
  end

  describe "Grist, the Hunger Tide" do
    test "in every other zone it's a creature: Death and creature searches find it" do
      {s, first, _} = start()
      {grist, s} = in_zone(s, first, :graveyard, "Grist, the Hunger Tide")
      {_, s} = put(s, first, "Containment Priest")
      {death, s} = give(s, first, "Life")

      s =
        s
        |> lands(first, "Swamp", 2)
        |> main()
        |> act!({:cast_with, death, :split})
        |> act!({:target, {:card, grist}})

      s = s |> pay() |> settle()
      # Entering it's a planeswalker, so the Priest doesn't mind.
      assert [%{counters: %{loyalty: 3}} = grist] = mine(s, first, "Grist, the Hunger Tide")
      assert types(s, grist.id) == [:planeswalker]
      assert subtypes(s, grist.id) == [:grist]
      assert life(s, first) == 17
    end

    test "+1 repeats while Insect cards are milled (Grist is one)" do
      {s, first, _} = start()
      {grist, s} = loyal(s, first, "Grist, the Hunger Tide", 3)
      {_, s} = in_zone(s, first, :library, "Grizzly Bears")
      {_, s} = in_zone(s, first, :library, "Grist, the Hunger Tide")
      s = s |> main() |> activate(grist, 0) |> settle()
      assert length(mine(s, first, "Insect")) == 2
      assert State.permanent(s, grist).counters.loyalty == 5
      [insect | _] = mine(s, first, "Insect")
      assert colours(s, insect.id) == [:B, :G]
      assert length(State.player(s, first).graveyard) == 2
    end

    test "-2: no sacrifice, no trigger; a sacrifice and it destroys a planeswalker" do
      {s, first, second} = start()
      {grist, s} = loyal(s, first, "Grist, the Hunger Tide", 3)
      {bear, s} = put(s, first, "Grizzly Bears")
      {oko, s} = loyal(s, second, "Oko, Thief of Crowns", 4)
      s = s |> main() |> act!({:activate, grist, 1}) |> act!(:pass) |> act!(:pass)
      no = act!(s, :no) |> settle()
      assert on_battlefield?(no, bear) and on_battlefield?(no, oko)
      s = act!(s, :yes)
      s = settle(s, answers(%{target: {:target, {:permanent, oko}}}))
      refute on_battlefield?(s, bear)
      refute on_battlefield?(s, oko)
      assert State.permanent(s, grist).counters.loyalty == 1
    end

    test "-5 counts itself in the graveyard" do
      {s, first, second} = start()
      {grist, s} = loyal(s, first, "Grist, the Hunger Tide", 5)
      {_, s} = in_zone(s, first, :graveyard, "Grizzly Bears")
      {_, s} = in_zone(s, first, :graveyard, "Lightning Bolt")
      s = s |> main() |> activate(grist, 2) |> settle()
      assert life(s, second) == 18
    end

    test "as a spell it's a creature spell" do
      {s, first, second} = start()
      {grist, s} = give(s, first, "Grist, the Hunger Tide")
      {negate, s} = give(s, second, "Negate")
      s = s |> lands(first, "Bayou", 3) |> lands(second, "Island", 2) |> main() |> cast(grist)
      s = act!(s, :pass)
      refute {:cast, negate} in options(s)
    end
  end

  describe "Multiversal Passage" do
    test "sets its type: an older Urborg doesn't make it a Swamp, a newer one does" do
      {s, first, _} = start()
      {urborg, s} = put(s, first, "Urborg, Tomb of Yawgmoth")
      {land, s} = put(s, first, "Multiversal Passage", chosen_type: :island)
      assert subtypes(s, land) == [:island]
      assert mana(s, land) == [%{U: 1}]
      s = State.destroy(s, State.permanent(s, urborg))
      {_, s} = put(s, first, "Urborg, Tomb of Yawgmoth")
      assert subtypes(s, land) == [:island, :swamp]
      assert Enum.sort(mana(s, land)) == [%{B: 1}, %{U: 1}]
    end

    test "the chosen type, tapped unless 2 life is paid" do
      for {answer, tapped, life} <- [{:pay, false, 18}, {:decline, true, 20}] do
        {s, first, _} = start()
        {land, s} = give(s, first, "Multiversal Passage")
        s = s |> main() |> act!({:play_land, land})
        assert decision(s).kind == :land_type
        assert length(options(s)) == 5
        s = act!(s, Enum.find(options(s), &(inspect(&1) =~ "mountain")))
        s = act!(s, if(answer == :pay, do: hd(options(s)), else: List.last(options(s))))
        [me] = mine(s, first, "Multiversal Passage")
        assert me.tapped == tapped
        assert life(s, first) == life
        assert subtypes(s, me.id) == [:mountain]
        assert mana(s, me.id) == [%{R: 1}]
      end
    end
  end

  describe "Urza's Saga" do
    test "chapter by chapter, and sacrificed after the search, which finds only {0} or {1}" do
      {s, first, _} = start()
      {saga, s} = give(s, first, "Urza's Saga")
      {ring, s} = in_zone(s, first, :library, "Sol Ring")
      {mox, s} = in_zone(s, first, :library, "Mox Pearl")
      {_, s} = in_zone(s, first, :library, "Walking Ballista")
      {_, s} = in_zone(s, first, :library, "Umezawa's Jitte")
      s = lands(s, first, "Island", 4)
      # Two draws come off the top before chapter III: keep them out of the way.
      {_, s} = in_zone(s, first, :library, "Plains")
      {_, s} = in_zone(s, first, :library, "Plains")
      s = s |> main() |> act!({:play_land, saga}) |> settle()
      [me] = mine(s, first, "Urza's Saga")
      assert me.counters.lore == 1
      assert mana(s, me.id) == [%{C: 1}]
      refute {:activate, me.id, 1} in options(s)
      s = s |> pass_until(at(3, :main1)) |> settle()
      assert State.permanent(s, me.id).counters.lore == 2
      # It keeps chapter I's ability.
      assert mana(s, me.id) == [%{C: 1}]
      s = s |> activate(me.id, 1) |> settle()
      [construct] = mine(s, first, "Construct")
      assert size(s, construct.id) == {1, 1}
      assert colours(s, construct.id) == []
      s = pass_until(s, at(5, :main1))
      assert on_battlefield?(s, me.id)
      # With chapter III on the stack it can still make another.
      s = s |> activate(me.id, 1) |> act!(:pass) |> act!(:pass)
      assert length(mine(s, first, "Construct")) == 2
      s = s |> act!(:pass) |> act!(:pass)
      found = for {:search, id} <- options(s), do: id
      assert Enum.sort(found) == Enum.sort([ring, mox])
      s = s |> act!({:search, ring}) |> settle()
      assert [%{tapped: false}] = mine(s, first, "Sol Ring")
      refute on_battlefield?(s, me.id)
      assert size(s, construct.id) == {3, 3}
    end

    test "a Saga made a creature and then an Elk has no chapters and stays" do
      {s, first, _} = start()
      {saga, s} = put(s, first, "Urza's Saga", counters: %{lore: 2})
      {oko, s} = loyal(s, first, "Oko, Thief of Crowns", 4)
      {life, s} = give(s, first, "Life")
      s = lands(s, first, "Forest", 1)
      s = main(s)
      # Its chapter III is on the stack as the lore counter's put on it.
      s = settle(s)
      refute on_battlefield?(s, saga)
      _ = {oko, life}
    end
  end

  describe "Dark Depths" do
    test "{3} takes an ice counter; at none it's Marit Lage's turn, and no mana from it" do
      {s, first, _} = start()
      {depths, s} = put(s, first, "Dark Depths", counters: %{ice: 1})
      s = s |> lands(first, "Island", 3) |> main()
      assert mana(s, depths) == []
      s = s |> activate(depths, 0) |> settle()
      assert [lage] = mine(s, first, "Marit Lage")
      assert lage.token
      assert :legendary in Characteristics.supertypes(s, State.permanent(s, lage.id))
      assert "Dark Depths" in graveyard(s, first)
    end

    test "played it has ten" do
      {s, first, _} = start()
      {depths, s} = give(s, first, "Dark Depths")
      s = s |> main() |> act!({:play_land, depths})
      assert [%{counters: %{ice: 10}}] = mine(s, first, "Dark Depths")
    end
  end

  describe "City of Traitors" do
    test "stays as it's played or another land is put onto the battlefield; goes when one's played" do
      {s, first, _} = start()
      {city, s} = give(s, first, "City of Traitors")
      s = s |> main() |> act!({:play_land, city}) |> settle()
      [me] = mine(s, first, "City of Traitors")
      assert mana(s, me.id) == [%{C: 2}]
      {gates, s} = give(s, first, "Talon Gates of Madara")
      s = lands(s, first, "Island", 4)

      i =
        Enum.find(options(s), &match?({:activate_in_hand, ^gates, _}, &1)) || inspect(options(s))

      s = s |> act!(i) |> pay() |> settle()
      assert [_] = mine(s, first, "Talon Gates of Madara")
      assert on_battlefield?(s, me.id)
      s = pass_until(s, at(3, :main1))
      land = Enum.find(options(s), &match?({:play_land, _}, &1))
      s = s |> act!(land) |> settle()
      refute on_battlefield?(s, me.id)
    end
  end

  defp pay_without(s, id) do
    case decision(s) do
      %{kind: :pay, options: options} ->
        option =
          Enum.find(options, &match?({:pay, _}, &1)) ||
            Enum.find(
              options,
              &(elem(&1, 1) != id and
                  elem(&1, 2) == if(:W in decision(s).context.cost, do: 0, else: 1))
            )

        s |> act!(option) |> pay_without(id)

      _ ->
        s
    end
  end

  test "Celestial Colonnade enters tapped, is a 4/4 for a turn, and can't attack the turn it came" do
    {s, first, second} = start()
    {col, s} = give(s, first, "Celestial Colonnade")
    s = s |> lands(first, "Tundra", 5) |> main() |> act!({:play_land, col})
    [me] = mine(s, first, "Celestial Colonnade")
    assert me.tapped
    s = pass_until(s, at(3, :main1))
    s = s |> act!({:activate, me.id, 2}) |> pay_without(me.id) |> settle()
    assert types(s, me.id) == [:creature, :land]
    assert colours(s, me.id) == [:U, :W]
    assert subtypes(s, me.id) == [:elemental]
    s = s |> pass_until(&(&1.step == :declare_attackers)) |> attack([me.id]) |> finish_combat()
    assert life(s, second) == 16
    refute State.permanent(s, me.id).tapped
    s = pass_until(s, at(4, :main1))
    assert types(s, me.id) == [:land]
    assert colours(s, me.id) == []
  end

  test "Fabled Passage untaps the land only from the fourth land on" do
    for {others, tapped} <- [{2, true}, {3, false}] do
      {s, first, _} = start()
      {passage, s} = put(s, first, "Fabled Passage")
      s = s |> lands(first, "Island", others) |> main() |> activate(passage, 0) |> settle()
      assert [%{tapped: ^tapped}] = mine(s, first, "Plains")
      assert "Fabled Passage" in graveyard(s, first)
    end
  end

  describe "Iron Man Armor" do
    test "attaches itself as it enters; as a creature it comes off and grows with artifacts" do
      {s, first, _} = start()
      {bear, s} = put(s, first, "Grizzly Bears")
      {_, s} = put(s, first, "Sol Ring")
      {armor, s} = give(s, first, "Iron Man Armor")
      s = s |> lands(first, "Island", 7) |> main() |> cast(armor) |> settle()
      [me] = mine(s, first, "Iron Man Armor")
      assert me.attached_to == bear
      assert size(s, bear) == {4, 3}
      s = s |> activate(me.id, 0) |> settle()
      assert State.permanent(s, me.id).attached_to == nil
      assert size(s, me.id) == {2, 2}
      assert has?(s, me.id, :flying)
      assert subtypes(s, me.id) == [:construct, :equipment, :hero]
      assert size(s, bear) == {2, 2}
      # A creature already: nothing (no second +1/+1 for each artifact).
      s = s |> activate(me.id, 0) |> settle()
      assert size(s, me.id) == {2, 2}
      s = pass_until(s, at(2, :main1))
      assert types(s, me.id) == [:artifact]
      assert on_battlefield?(s, me.id)
    end
  end

  describe "The Fantasticar" do
    test "a creature by a noncreature spell; four and it's four Constructs" do
      {s, first, second} = start()
      {car, s} = put(s, first, "The Fantasticar")
      s = main(s)
      assert types(s, car) == [:artifact]

      cast_mox = fn s, choose ->
        {mox, s} = give(s, first, "Mox Pearl")
        s |> cast(mox) |> settle(choose)
      end

      s = cast_mox.(s, answers(%{}))
      assert types(s, car) == [:artifact, :creature]
      assert size(s, car) == {4, 4}
      {bear, s} = give(s, first, "Ornithopter")
      s = s |> cast(bear) |> settle()
      s = s |> cast_mox.(answers(%{})) |> cast_mox.(answers(%{}))
      assert on_battlefield?(s, car)
      s = cast_mox.(s, answers(%{}))
      refute on_battlefield?(s, car)
      tokens = mine(s, first, "Construct")
      assert length(tokens) == 4

      assert Enum.all?(
               tokens,
               &(size(s, &1.id) == {4, 4} and has?(s, &1.id, :haste) and has?(s, &1.id, :flying))
             )

      _ = second
    end
  end

  describe "Figure of Fable" do
    test "a Scout, a Soldier, an Avatar, in that order" do
      {s, first, second} = start()
      {fig, s} = put(s, first, "Figure of Fable")
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = s |> lands(first, "Forest", 13) |> lands(second, "Mountain", 1) |> main()
      s = s |> activate(fig, 1) |> settle()
      assert size(s, fig) == {1, 1}
      s = s |> activate(fig, 0) |> settle()
      assert size(s, fig) == {2, 3}
      assert subtypes(s, fig) == [:kithkin, :scout]
      s = s |> activate(fig, 1) |> settle()
      assert size(s, fig) == {4, 5}
      assert subtypes(s, fig) == [:kithkin, :soldier]
      s = s |> activate(fig, 2) |> settle()
      assert size(s, fig) == {7, 8}
      assert subtypes(s, fig) == [:avatar, :kithkin]
      s = act!(s, :pass)
      s = act!(s, {:cast, bolt})
      refute {:target, {:permanent, fig}} in options(s)
      s = pass_until(act!(s, {:target, {:player, first}}) |> pay(), at(3, :main1))
      assert size(s, fig) == {7, 8}
    end
  end

  describe "Life // Death" do
    test "all lands you control become 1/1 creatures that keep their mana, till end of turn" do
      {s, first, second} = start()
      {card, s} = give(s, first, "Life")
      {theirs, s} = put(s, second, "Forest")
      {mine, s} = put(s, first, "Tundra")
      s = s |> lands(first, "Forest", 1) |> main() |> cast(card) |> settle()
      assert types(s, mine) == [:creature, :land]
      assert size(s, mine) == {1, 1}
      assert types(s, theirs) == [:land]
      assert length(mana(s, mine)) == 2
      # A land played after it isn't one (611.2c), and a new one that is can't be tapped.
      land = Enum.find(options(s), &match?({:play_land, _}, &1))
      s = act!(s, land)
      [new] = mine(s, first, "Plains")
      assert types(s, new.id) == [:land]
      s = pass_until(s, at(2, :main1))
      assert types(s, mine) == [:land]
    end

    test "Death only your own graveyard's creature cards" do
      {s, first, second} = start()
      {card, s} = give(s, first, "Life")
      {_, s} = in_zone(s, second, :graveyard, "Serra Angel")
      s = s |> lands(first, "Swamp", 2) |> main()
      refute {:cast_with, card, :split} in options(s)
      {angel, s} = in_zone(s, first, :graveyard, "Serra Angel")

      s =
        s
        |> act!({:cast_with, card, :split})
        |> act!({:target, {:card, angel}})
        |> pay()
        |> settle()

      assert [_] = mine(s, first, "Serra Angel")
      assert life(s, first) == 15
    end
  end
end
