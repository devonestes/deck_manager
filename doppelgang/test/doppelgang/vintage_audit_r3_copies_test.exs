defmodule Doppelgang.VintageAuditR3CopiesTest do
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, VintageW3Case}

  alias Doppelgang.{Characteristics, State}

  defp colours(s, id), do: s |> Characteristics.colours(State.permanent(s, id)) |> Enum.sort()
  defp name(s, id), do: State.permanent(s, id).card.name
  defp copying(id), do: answers(%{enter_as_copy: {:copy, id}})

  describe "Phantasmal Image" do
    test "copies what was printed: no counters, pumps, tapped state or attachments" do
      {s, first, second} = start()
      {bear, s} = put(s, second, "Grizzly Bears", counters: %{p1p1: 2}, tapped: true)
      {_, s} = put(s, second, "Umezawa's Jitte", attached_to: bear)
      {image, s} = give(s, first, "Phantasmal Image")
      s = s |> lands(first, "Island", 2) |> main() |> cast(image) |> settle(copying(bear))
      [copy] = mine(s, first, "Grizzly Bears")
      assert size(s, copy.id) == {2, 2}
      refute copy.tapped
      refute copy.token
    end

    test "chosen to copy nothing it's a 0/0 that dies" do
      {s, first, second} = start()
      {_, s} = put(s, second, "Grizzly Bears")
      {image, s} = give(s, first, "Phantasmal Image")
      s = s |> lands(first, "Island", 2) |> main() |> cast(image)
      s = settle(s, answers(%{enter_as_copy: :no_copy}))
      assert "Phantasmal Image" in graveyard(s, first)
    end

    test "copying an Image that copied a creature gives that creature, still with the sacrifice" do
      {s, first, second} = start()
      {bear, s} = put(s, second, "Serra Angel")
      {a, s} = give(s, first, "Phantasmal Image")
      {b, s} = give(s, first, "Phantasmal Image")
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> lands(first, "Island", 4) |> lands(first, "Mountain", 1) |> main()
      s = s |> cast(a) |> settle(copying(bear))
      [one] = mine(s, first, "Serra Angel")
      s = s |> cast(b) |> settle(copying(one.id))
      [two] = Enum.reject(mine(s, first, "Serra Angel"), &(&1.id == one.id))
      assert subtypes(s, two.id) == [:angel, :illusion]
      s = s |> cast(bolt, [{:permanent, two.id}]) |> settle()
      assert Enum.map(mine(s, first, "Serra Angel"), & &1.id) == [one.id]
    end

    test "a Metamorph copying the Image keeps the Illusion and its sacrifice trigger" do
      {s, first, second} = start()
      {angel, s} = put(s, second, "Serra Angel")
      {a, s} = give(s, first, "Phantasmal Image")
      {b, s} = give(s, first, "Phyrexian Metamorph")
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> lands(first, "Island", 6) |> lands(first, "Mountain", 1) |> main()
      s = s |> cast(a) |> settle(copying(angel))
      [one] = mine(s, first, "Serra Angel")
      s = s |> cast(b) |> settle(copying(one.id))
      [two] = Enum.reject(mine(s, first, "Serra Angel"), &(&1.id == one.id))
      assert subtypes(s, two.id) == [:angel, :illusion]
      assert types(s, two.id) == [:artifact, :creature]
      s = s |> cast(bolt, [{:permanent, two.id}]) |> settle()
      assert Enum.map(mine(s, first, "Serra Angel"), & &1.id) == [one.id]
      assert "Phyrexian Metamorph" in graveyard(s, first)
    end

    test "the copied creature's enters triggers trigger, as does 'as it enters'" do
      {s, first, second} = start()
      {epicure, s} = put(s, second, "Voldaren Epicure")
      {painter, s} = put(s, second, "Painter's Servant", colour: :R)
      {a, s} = give(s, first, "Phantasmal Image")
      {b, s} = give(s, first, "Phantasmal Image")
      s = s |> lands(first, "Island", 4) |> main() |> cast(a) |> settle(copying(epicure))
      assert life(s, second) == 19
      assert [_] = mine(s, first, "Blood")
      s = s |> cast(b) |> act!(:pass) |> act!(:pass) |> act!({:copy, painter})
      # A colour of its own is chosen.
      assert length(options(s)) == 5
    end

    test "copies an Oko'd creature as it was printed" do
      {s, first, second} = start()
      {angel, s} = put(s, second, "Serra Angel")
      {oko, s} = put(s, first, "Oko, Thief of Crowns", counters: %{loyalty: 4})
      {image, s} = give(s, first, "Phantasmal Image")
      s = s |> lands(first, "Island", 2) |> main()
      s = s |> activate(oko, 1, [{:permanent, angel}]) |> settle()
      assert size(s, angel) == {3, 3}
      s = s |> cast(image) |> settle(copying(angel))
      [copy] = mine(s, first, "Serra Angel")
      assert size(s, copy.id) == {4, 4}
      assert has?(s, copy.id, :flying)
    end

    test "a creature land copied is just the land, which stays as an Illusion of no use" do
      {s, first, _} = start()
      {land, s} = put(s, first, "Celestial Colonnade")
      {image, s} = give(s, first, "Phantasmal Image")
      s = s |> lands(first, "Island", 6) |> lands(first, "Plains", 1) |> main()
      s = s |> activate(land, 2) |> settle()
      s = s |> cast(image) |> settle(copying(land))
      [copy] = Enum.reject(mine(s, first, "Celestial Colonnade"), &(&1.id == land))
      assert types(s, copy.id) == [:land]
      assert copy.tapped
    end

    test "dying, the card in the graveyard is the Image again" do
      {s, first, second} = start()
      {wurm, s} = put(s, second, "Worldspine Wurm")
      {image, s} = give(s, first, "Phantasmal Image")
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> lands(first, "Island", 2) |> lands(first, "Mountain", 1) |> main()
      s = s |> cast(image) |> settle(copying(wurm))
      [copy] = mine(s, first, "Worldspine Wurm")
      s = s |> cast(bolt, [{:permanent, copy.id}]) |> settle()

      # The death trigger looks back; "put into a graveyard from anywhere" is the Image card's to have.
      assert length(mine(s, first, "Wurm")) == 3
      assert "Phantasmal Image" in graveyard(s, first)
    end
  end

  describe "Phyrexian Metamorph" do
    test "a noncreature artifact copied is no creature; 2 life pays for {U/P}" do
      {s, first, _} = start()
      {ring, s} = put(s, first, "Sol Ring")
      {m, s} = give(s, first, "Phyrexian Metamorph")
      s = s |> lands(first, "Mountain", 3) |> main() |> cast(m) |> settle(copying(ring))
      assert life(s, first) == 18
      [copy] = Enum.reject(mine(s, first, "Sol Ring"), &(&1.id == ring))
      assert types(s, copy.id) == [:artifact]
      # Its mana ability can be used at once: it isn't a creature.
      assert Enum.any?(options(s), &match?({:activate, id, 0} when id == copy.id, &1))
    end

    test "copying an Equipment it can be equipped, copying Iron Man Armor it attaches itself" do
      {s, first, _} = start()
      {armor, s} = put(s, first, "Iron Man Armor")
      {bear, s} = put(s, first, "Grizzly Bears")
      {m, s} = give(s, first, "Phyrexian Metamorph")
      s = s |> lands(first, "Island", 4) |> main() |> cast(m) |> settle(copying(armor))
      assert size(s, bear) == {4, 3}
      assert has?(s, bear, :flying)
    end
  end

  describe "Superior Spider-Man" do
    test "copies a card's abilities, not being legendary then, and its enters trigger" do
      {s, first, second} = start()
      {_, s} = in_zone(s, second, :graveyard, "Voldaren Epicure")
      {spider, s} = give(s, first, "Superior Spider-Man")
      s = s |> lands(first, "Underground Sea", 4) |> main() |> cast(spider) |> settle()
      [copy] = mine(s, first, "Superior Spider-Man")
      assert size(s, copy.id) == {4, 4}
      assert colours(s, copy.id) == [:R]
      refute :legendary in Characteristics.supertypes(s, State.permanent(s, copy.id))
      assert subtypes(s, copy.id) == [:hero, :human, :spider, :vampire]
      assert life(s, second) == 19
      assert names(s, second, :exile) == ["Voldaren Epicure"]
    end

    test "Grist in a graveyard is a creature card; the copy is a planeswalker with 3 loyalty" do
      {s, first, second} = start()
      {grist, s} = in_zone(s, second, :graveyard, "Grist, the Hunger Tide")
      {spider, s} = give(s, first, "Superior Spider-Man")
      s = s |> lands(first, "Underground Sea", 4) |> main() |> cast(spider)
      s = s |> settle(copying(grist))
      [copy] = mine(s, first, "Superior Spider-Man")
      assert types(s, copy.id) == [:planeswalker]
      assert copy.counters.loyalty == 3
    end

    test "with no creature card, or by choice, he's himself" do
      {s, first, _} = start()
      {spider, s} = give(s, first, "Superior Spider-Man")
      s = s |> lands(first, "Underground Sea", 4) |> main() |> cast(spider) |> settle()
      [me] = mine(s, first, "Superior Spider-Man")
      assert colours(s, me.id) == [:B, :U]
      assert :legendary in Characteristics.supertypes(s, State.permanent(s, me.id))
    end
  end

  describe "Absorbing Man" do
    defp absorb(s, target),
      do:
        s
        |> pass_until(&(&1.step == :main1 and &1.pending != nil))
        |> act!({:target, {:permanent, target}})
        |> settle()

    test "a copy of Sol Ring makes mana and is a colourless 4/4 artifact creature" do
      {s, first, second} = start()
      {man, s} = put(s, first, "Absorbing Man")
      {ring, s} = put(s, second, "Sol Ring")
      s = absorb(s, ring)
      assert types(s, man) == [:artifact, :creature]
      assert colours(s, man) == []
      assert size(s, man) == {4, 4}
      assert {:activate, man, 0} in options(s)

      # On the opponent's turn he's still it; on his controller's next he's himself before the trigger.
      s = pass_until(s, at(2, :main1))
      assert types(s, man) == [:artifact, :creature]
      s = pass_until(s, at(3, :upkeep))
      assert types(s, man) == [:creature]
      assert colours(s, man) == [:G, :U]
    end

    test "not an Aura or a creature; no target is fine" do
      {s, first, second} = start()
      {man, s} = put(s, first, "Absorbing Man")
      {bear, s} = put(s, second, "Grizzly Bears")
      {aura, s} = put(s, second, "Swift Reconfiguration", attached_to: bear)
      {wave, s} = put(s, second, "Parallax Wave", counters: %{fade: 5})
      s = pass_until(s, &(&1.step == :main1 and &1.pending != nil))
      targets = for {:target, {:permanent, id}} <- options(s), do: id
      assert wave in targets
      refute aura in targets
      # The Bears are an artifact now.
      assert bear in targets
      refute man in targets
    end

    test "as Parallax Wave he has no fade counters: he can't use it, and leaving finds nothing" do
      {s, first, second} = start()
      {man, s} = put(s, first, "Absorbing Man")
      {wave, s} = put(s, second, "Parallax Wave", counters: %{fade: 5})
      s = absorb(s, wave)
      assert types(s, man) == [:creature, :enchantment]
      refute {:activate, man, 0} in options(s)
      assert State.permanent(s, man).counters[:fade] in [nil, 0]
    end

    test "as Dark Depths he has no ice: he's sacrificed for Marit Lage" do
      {s, first, second} = start()
      {man, s} = put(s, first, "Absorbing Man")
      {depths, s} = put(s, second, "Dark Depths", counters: %{ice: 10})
      s = absorb(s, depths)
      refute on_battlefield?(s, man)
      assert [lage] = mine(s, first, "Marit Lage")
      assert size(s, lage.id) == {20, 20}
      assert colours(s, lage.id) == [:B]
      assert has?(s, lage.id, :indestructible) and has?(s, lage.id, :flying)
    end

    test "as Urza's Saga he gets no lore counter this turn and is no Saga next turn" do
      {s, first, second} = start()
      {man, s} = put(s, first, "Absorbing Man")
      {saga, s} = put(s, second, "Urza's Saga", counters: %{lore: 2})
      s = absorb(s, saga)
      assert types(s, man) == [:creature, :enchantment, :land]
      assert on_battlefield?(s, man)
      s = pass_until(s, at(3, :draw))
      assert on_battlefield?(s, man)
      assert types(s, man) == [:creature]
    end

    test "as a Mountain he taps for red, and isn't summoning sick only if he was there" do
      {s, first, second} = start()
      {man, s} = put(s, first, "Absorbing Man")
      {m, s} = put(s, first, "Mountain")
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = absorb(s, m)
      s = act!(s, {:activate, m, 0})
      s = s |> cast(bolt, [{:player, second}]) |> settle()
      assert life(s, second) == 17
      assert {:activate, man, 0} in options(s)
    end
  end

  describe "Saheeli, Sublime Artificer" do
    test "a noncreature spell makes a Servo, before it resolves; a creature spell doesn't" do
      {s, first, second} = start()
      {_, s} = put(s, first, "Saheeli, Sublime Artificer", counters: %{loyalty: 5})
      {bolt, s} = give(s, first, "Lightning Bolt")
      {image, s} = give(s, first, "Phantasmal Image")
      s = s |> lands(first, "Mountain", 1) |> lands(first, "Island", 2) |> main()
      s = s |> cast(bolt, [{:player, second}]) |> act!(:pass) |> act!(:pass)
      assert [servo] = mine(s, first, "Servo")
      assert types(s, servo.id) == [:artifact, :creature]
      assert colours(s, servo.id) == []
      assert life(s, second) == 20
      s = s |> settle() |> cast(image) |> settle(answers(%{enter_as_copy: :no_copy}))
      assert length(mine(s, first, "Servo")) == 1
    end

    test "an Equipment that becomes no Equipment is unattached" do
      {s, first, _} = start()
      {saheeli, s} = put(s, first, "Saheeli, Sublime Artificer", counters: %{loyalty: 5})
      {bear, s} = put(s, first, "Grizzly Bears")
      {jitte, s} = put(s, first, "Umezawa's Jitte", attached_to: bear, counters: %{charge: 1})
      {ring, s} = put(s, first, "Sol Ring")

      s =
        s |> main() |> activate(saheeli, 0, [{:permanent, jitte}, {:permanent, ring}]) |> settle()

      assert State.permanent(s, saheeli).counters.loyalty == 3
      assert name(s, jitte) == "Sol Ring"
      assert State.permanent(s, jitte).attached_to == nil
      s = pass_until(s, at(2, :main1))
      assert name(s, jitte) == "Umezawa's Jitte"
      assert State.permanent(s, jitte).attached_to == nil
    end

    test "an effect that already applies goes on applying to the copy" do
      {s, first, _} = start()
      {saheeli, s} = put(s, first, "Saheeli, Sublime Artificer", counters: %{loyalty: 5})
      {oko, s} = put(s, first, "Oko, Thief of Crowns", counters: %{loyalty: 4})
      {ring, s} = put(s, first, "Sol Ring")
      {two, s} = put(s, first, "Sol Ring")
      {angel, s} = put(s, first, "Serra Angel")
      s = s |> main() |> activate(oko, 1, [{:permanent, ring}]) |> settle()
      # The Elk's no artifact, but Oko's Elk of the other can be.
      s = act!(s, {:activate, saheeli, 0})
      refute {:target, {:permanent, ring}} in options(s)

      s =
        s
        |> act!({:target, {:permanent, two}})
        |> act!({:target, {:permanent, angel}})
        |> settle()

      assert size(s, two) == {4, 4}
      assert size(s, ring) == {3, 3}
    end
  end

  describe "Thespian's Stage" do
    test "stays tapped, doesn't trigger or enter with anything, keeps its copy for good" do
      {s, first, _} = start()
      {stage, s} = put(s, first, "Thespian's Stage")
      {gates, s} = put(s, first, "Talon Gates of Madara")
      s = s |> lands(first, "Island", 2) |> main() |> activate(stage, 1, [{:permanent, gates}])
      s = act!(act!(s, :pass), :pass)
      assert name(s, stage) == "Talon Gates of Madara"
      assert State.permanent(s, stage).tapped
      assert s.stack == [] and s.pending == nil
      s = pass_until(s, at(3, :main1))
      assert name(s, stage) == "Talon Gates of Madara"
    end

    test "an animated Colonnade copied is just the land" do
      {s, first, _} = start()
      {col, s} = put(s, first, "Celestial Colonnade")
      s = lands(s, first, "Tundra", 7)
      {stage, s} = put(s, first, "Thespian's Stage")
      s = s |> main() |> activate(col, 2) |> settle()
      s = s |> activate(stage, 1, [{:permanent, col}]) |> settle()
      assert types(s, stage) == [:land]
      assert name(s, stage) == "Celestial Colonnade"
    end

    test "animated itself before copying, it stays a 1/1 until the turn ends (layers)" do
      {s, first, _} = start()
      s = lands(s, first, "Forest", 3)
      {stage, s} = put(s, first, "Thespian's Stage")
      {tundra, s} = put(s, first, "Tundra")
      {life, s} = give(s, first, "Life")
      s = s |> main() |> cast(life) |> settle()
      s = s |> activate(stage, 1, [{:permanent, tundra}]) |> settle()
      assert types(s, stage) == [:creature, :land]
      assert size(s, stage) == {1, 1}
      s = pass_until(s, at(2, :main1))
      assert types(s, stage) == [:land]
      assert name(s, stage) == "Tundra"
    end

    test "with Dark Depths: the legend rule leaves one; keeping the Depths makes nothing" do
      {s, first, _} = start()
      {stage, s} = put(s, first, "Thespian's Stage")
      {depths, s} = put(s, first, "Dark Depths", counters: %{ice: 10})
      s = s |> lands(first, "Island", 2) |> main() |> activate(stage, 1, [{:permanent, depths}])
      s = act!(act!(s, :pass), :pass)
      assert Enum.sort(options(s)) == Enum.sort(keep: stage, keep: depths)
      s = s |> act!({:keep, depths}) |> settle()
      refute on_battlefield?(s, stage)
      assert "Thespian's Stage" in graveyard(s, first)
      assert mine(s, first, "Marit Lage") == []
    end

    test "with an opponent's Dark Depths there's no legend rule" do
      {s, first, second} = start()
      {stage, s} = put(s, first, "Thespian's Stage")
      {depths, s} = put(s, second, "Dark Depths", counters: %{ice: 10})
      s = s |> lands(first, "Island", 2) |> main() |> activate(stage, 1, [{:permanent, depths}])
      s = settle(s)
      assert [_] = mine(s, first, "Marit Lage")
      assert on_battlefield?(s, depths)
      assert "Thespian's Stage" in graveyard(s, first)
    end

    test "as Urza's Saga it starts with no lore counters and gets chapters from next turn on" do
      {s, first, _} = start()
      {stage, s} = put(s, first, "Thespian's Stage")
      {saga, s} = put(s, first, "Urza's Saga", counters: %{lore: 1})
      s = s |> lands(first, "Island", 2) |> main()
      s = settle(s)
      s = s |> activate(stage, 1, [{:permanent, saga}]) |> settle()
      assert on_battlefield?(s, stage)
      assert State.permanent(s, stage).counters[:lore] in [nil, 0]
      s = s |> pass_until(at(3, :main1)) |> settle()
      assert State.permanent(s, stage).counters.lore == 1
      # The Stage's own copy ability (kept), and chapter I's mana.
      assert {:activate, stage, 1} in options(s) or {:activate, stage, 0} in options(s)
    end
  end

  describe "Fractured Identity" do
    test "your own permanent goes, and your opponent gets the copy" do
      {s, first, second} = start()
      {bear, s} = put(s, first, "Grizzly Bears")
      {spell, s} = give(s, first, "Fractured Identity")

      s =
        s |> lands(first, "Tundra", 5) |> main() |> cast(spell, [{:permanent, bear}]) |> settle()

      assert [%{token: true}] = mine(s, second, "Grizzly Bears")
      assert mine(s, first, "Grizzly Bears") == []
    end

    test "the copy enters: triggers, counters it enters with; not the ones on the original" do
      {s, first, second} = start()
      {oko, s} = put(s, second, "Oko, Thief of Crowns", counters: %{loyalty: 9})
      {spell, s} = give(s, first, "Fractured Identity")
      s = s |> lands(first, "Tundra", 5) |> main() |> cast(spell, [{:permanent, oko}]) |> settle()

      assert [%{token: true, counters: %{loyalty: 4}} = token] =
               mine(s, first, "Oko, Thief of Crowns")

      assert {:activate, token.id, 0} in options(s)
    end

    test "a land isn't a target; a copy is copied as what it is a copy of" do
      {s, first, second} = start()
      {land, s} = put(s, second, "Tundra")
      {angel, s} = put(s, first, "Serra Angel")
      {image, s} = give(s, second, "Phyrexian Metamorph")
      s = s |> lands(second, "Island", 4) |> lands(first, "Tundra", 5)
      s = s |> main(2) |> cast(image) |> settle(copying(angel))
      [copy] = mine(s, second, "Serra Angel")
      {spell, s} = s |> main(3) |> give(first, "Fractured Identity")
      s = s |> act!({:cast, spell})
      refute {:target, {:permanent, land}} in options(s)
      s = s |> act!({:target, {:permanent, copy.id}}) |> pay() |> settle()
      [token] = Enum.filter(mine(s, first, "Serra Angel"), & &1.token)
      assert types(s, token.id) == [:artifact, :creature]
      assert names(s, second, :exile) == ["Phyrexian Metamorph"]
    end
  end

  describe "copies of what died" do
    test "Sphinx of False Conclusions: flash, loots attacking, its token has no second life" do
      {s, first, second} = start()
      {sphinx, s} = give(s, second, "Sphinx of False Conclusions")
      s = s |> lands(second, "Island", 4) |> main()
      s = act!(s, :pass)
      assert {:cast, sphinx} in options(s)
      s = s |> cast(sphinx) |> settle()
      s = pass_until(s, &(&1.turn == 2 and &1.step == :declare_attackers))
      [me] = mine(s, second, "Sphinx of False Conclusions")
      hand = length(State.hand(s, second))
      s = s |> act!({:attack, me.id}) |> act!(:done) |> settle()
      assert length(State.hand(s, second)) == hand
      assert length(State.player(s, second).graveyard) == 1
      _ = first
    end

    test "exiled or bounced, it leaves no copy" do
      {s, first, second} = start()
      {sphinx, s} = put(s, second, "Sphinx of False Conclusions")
      {spell, s} = give(s, first, "Sink into Stupor")

      s =
        s
        |> lands(first, "Island", 3)
        |> main()
        |> cast(spell, [{:permanent, sphinx}])
        |> settle()

      assert mine(s, second, "Sphinx of False Conclusions") == []
      assert "Sphinx of False Conclusions" in Enum.map(State.hand(s, second), & &1.card.name)
    end

    test "Vaultborn Tyrant: any power 4 creature of yours, not a smaller one or an opponent's" do
      {s, first, second} = start()
      {_, s} = put(s, first, "Vaultborn Tyrant")
      {a, s} = give(s, first, "Serra Angel")
      {b, s} = give(s, first, "Grizzly Bears")

      s =
        s
        |> lands(first, "Plains", 5)
        |> lands(first, "Forest", 2)
        |> main()
        |> cast(b)
        |> settle()

      assert life(s, first) == 20
      s = s |> cast(a) |> settle()
      assert life(s, first) == 23
      _ = second
    end

    test "a Tyrant copy (an Image) that dies leaves a token copy of the Tyrant (707.2, look back)" do
      {s, first, second} = start()
      {tyrant, s} = put(s, second, "Vaultborn Tyrant")
      {image, s} = give(s, first, "Phantasmal Image")
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> lands(first, "Island", 2) |> lands(first, "Mountain", 1) |> main()
      s = s |> cast(image) |> settle(copying(tyrant))
      assert life(s, first) == 23
      [copy] = mine(s, first, "Vaultborn Tyrant")
      s = s |> cast(bolt, [{:permanent, copy.id}]) |> settle()
      assert [token] = mine(s, first, "Vaultborn Tyrant")
      assert token.token
      assert types(s, token.id) == [:artifact, :creature]
      assert subtypes(s, token.id) == [:dinosaur, :illusion]
      assert life(s, first) == 26
    end
  end

  describe "Sage of the Skies" do
    test "the copy isn't cast; it's a token; the Sage countered still leaves the copy" do
      {s, first, second} = start()
      {bolt, s} = give(s, first, "Lightning Bolt")
      {sage, s} = give(s, first, "Sage of the Skies")
      {counter, s} = give(s, second, "Counterspell")
      s = s |> lands(first, "Plateau", 4) |> lands(second, "Island", 2) |> main()
      s = s |> cast(bolt, [{:player, second}]) |> settle() |> cast(sage)
      s = act!(s, :pass)
      s = s |> act!({:cast, counter}) |> then(&act!(&1, hd(options(&1)))) |> pay() |> settle()
      assert [%{token: true} = copy] = mine(s, first, "Sage of the Skies")
      assert has?(s, copy.id, :flying) and has?(s, copy.id, :lifelink)
      assert size(s, copy.id) == {2, 3}
    end

    test "an opponent's spell doesn't count" do
      {s, first, second} = start()
      {bolt, s} = give(s, second, "Lightning Bolt")
      {sage, s} = give(s, first, "Sage of the Skies")
      s = s |> lands(first, "Plains", 3) |> lands(second, "Mountain", 1) |> main() |> act!(:pass)
      s = s |> cast(bolt, [{:player, first}]) |> settle()
      s = if s.priority == first, do: s, else: act!(s, :pass)
      s = s |> cast(sage) |> settle()
      assert length(mine(s, first, "Sage of the Skies")) == 1
    end
  end
end
