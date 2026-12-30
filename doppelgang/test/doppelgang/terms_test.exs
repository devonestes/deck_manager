defmodule Doppelgang.TermsTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Archetypes, Card, Environment, Terms, Traits, Widen}
  alias Doppelgang.Synergy.Profile

  @new ~w(selects mills plays_elsewhere copies extra_turns poisons forces_combat staged transforms
          changes_type cheapens taxes drawback kicks ends_game)

  @newer ~w(amplifies changes_life spends_counters redirects player_rules gives_flash spells_gain attack_bonus
            tap_to_pay untaps chooses companion defends scales random peeks refills attaches_free conditional)

  # One real card for each meaning: the trait that must be true of it.
  @cards [
    {"Lightning, Army of One", :amplifies},
    {"Isshin, Two Heavens as One", :amplifies},
    {"The Endstone", :changes_life},
    {"Mabel, Bitter Recluse", :spends_counters},
    {"Untimely Malfunction", :redirects},
    {"Necrodominance", :player_rules},
    {"Sanctum Lurker", :player_rules},
    {"Teferi, Time Raveler", :gives_flash},
    {"The Wandering Emperor", :gives_flash},
    {"Thrumming Stone", :spells_gain},
    {"Noble Hierarch", :attack_bonus},
    {"Signal Pest", :attack_bonus},
    {"Hotshot Mechanic", :tap_to_pay},
    {"Gloryheath Lynx", :tap_to_pay},
    {"Murkfiend Liege", :untaps},
    {"The Wandering Minstrel", :untaps},
    {"Kindred Judgment", :chooses},
    {"Uncharted Haven", :chooses},
    {"Keruga, the Macrosage", :companion},
    {"Ghalta the Immovable", :defends},
    {"Entourage of Trest", :defends},
    {"Mantle of the Ancients", :scales},
    {"Ancient Copper Dragon", :random},
    {"Reckoner Shakedown", :peeks},
    {"Time Spiral", :refills},
    {"Sigarda's Aid", :attaches_free},
    {"Bloodghast", :conditional},
    {"Cyclonic Rift", :kicks},
    {"Liliana of the Veil", :removes_again},
    {"Karn, Argent Defender", :taxes},
    {"Yuriko, Blade of the Mighty", :taxes},
    {"Grist, the Hunger Tide", :changes_type},
    {"Marvin, Murderous Mimic", :copies},
    {"Tamiyo, Compleated Sage", :cheaper},
    {"Diamond Weapon", :protected},
    {"Zurgo Bellstriker", :drawback},
    {"Valakut Awakening", :selects},
    {"Ocelot Pride", :staged},
    {"Dark Confidant", :draws_again},
    {"Court of Garenbrig", :draws},
    {"Ainok Wayfarer", :selects},
    {"Emry, Lurker of the Loch", :mills},
    {"Clockwork Percussionist", :plays_elsewhere},
    {"Bloodbraid Challenger", :plays_elsewhere},
    {"Niko, Light of Hope", :copies},
    {"Time Walk", :extra_turns},
    {"Prologue to Phyresis", :poisons},
    {"Blightsteel Colossus", :poisons},
    {"Deftblade Elite", :forces_combat},
    {"Kumano Faces Kakkazan", :staged},
    {"Ecstatic Awakener", :transforms},
    {"Bogardan Dragonheart", :changes_type},
    {"Peerless Samurai", :cheapens},
    {"Mocking Sprite", :cheapens},
    {"Academy Loremaster", :taxes},
    {"Bamboo Grove Archer", :drawback},
    {"Grow from the Ashes", :kicks},
    {"Thassa's Oracle", :ends_game},
    {"Embereth Veteran", :makes_tokens},
    {"Repurposed Enforcer", :makes_tokens},
    {"Abhorrent Oculus", :makes_tokens_again},
    {"Zack Fair", :grows},
    {"Subtlety", :bounces},
    {"Journey to Nowhere", :removal},
    {"Accursed Marauder", :removal},
    {"Doomsday", :searches},
    {"Frantic Search", :ramps},
    {"Control Magic", :steals},
    {"Dog Umbra", :protected},
    {"Emrakul, the Aeons Torn", :protected},
    {"Animate Dead", :digs},
    {"Hogaak, Arisen Necropolis", :from_graveyard},
    {"Ninja of the Deep Hours", :cheaper},
    {"River Boa", :evasive},
    {"Liliana, Dreadhorde General", :removes_again}
  ]

  for {name, trait} <- @cards do
    test "#{name}: #{trait}" do
      assert Traits.of(Card.get(unquote(name)))[unquote(trait)] == true
    end
  end

  # What another player does, or what a cost is, is not what the card does for its controller.
  for {name, trait} <- [
        {"Path to Exile", :ramps},
        {"Path to Exile", :searches},
        {"Jace, the Mind Sculptor", :grows},
        {"Grizzly Bears", :drawback},
        {"Lightning Bolt", :selects},
        {"Lightning Bolt", :changes_life},
        {"Lightning Bolt", :conditional},
        {"Counterspell", :redirects},
        {"Serra Angel", :defends},
        {"Serra Angel", :untaps}
      ] do
    test "#{name}: not #{trait}" do
      assert Traits.of(Card.get(unquote(name)))[unquote(trait)] == false
    end
  end

  # Exiling the top of a library is playing from elsewhere only if the card lets someone play what was
  # exiled; with nobody to play it or take it back it is milling.
  for {name, plays?, mills?} <- [
        {"Light Up the Stage", true, false},
        {"Ragavan, Nimble Pilferer", true, false},
        {"Etali, Primal Storm", true, false},
        {"Mystic Forge", true, false},
        {"Malboro", false, true},
        {"Connecting the Dots", false, false},
        # Its other face casts what the first exiled.
        {"The Dragon-Kami Reborn", true, false}
      ] do
    test "#{name}: plays from elsewhere #{plays?}, mills #{mills?}" do
      traits = Traits.of(Card.get(unquote(name)))
      assert traits.plays_elsewhere == unquote(plays?)
      assert traits.mills == unquote(mills?)
    end
  end

  test "roles: detaining is tapping, an edict and an exile until it leaves are removal" do
    assert :tap in Card.does(Card.get("Lyev Skyknight"))
    assert :removal in Card.does(Card.get("Accursed Marauder"))
    assert :removal in Card.does(Card.get("Banishing Light"))
    assert roles("Banishing Light")[:removal] > 0
    assert themes("Duress", :enabler)[:discard] > 0
    assert themes("Embereth Veteran", :enabler)[:creature_enters] > 0
    assert themes("Animate Dead", :payoff)[:graveyard] > 0
  end

  # Synergy: the events the card makes happen.
  for {name, event} <- [
        {"Duress", :discard},
        {"Journey to Nowhere", :exiled},
        {"Embereth Veteran", :token_made},
        {"Repurposed Enforcer", :token_made},
        {"Time Walk", :untap_obj},
        {"Accursed Marauder", :sacrifice},
        {"Niko, Light of Hope", :copy_obj},
        {"Overlord of the Balemurk", :return_obj},
        {"Badgermole Cub", :counters_put}
      ] do
    test "#{name} causes #{event}" do
      assert unquote(event) in causes(Card.get(unquote(name)))
    end
  end

  test "how much a card taxes and cheapens, and the vector kept with the traits" do
    assert %{taxing: 1, cheapening: 0} = Traits.of(Card.get("Thalia, the Survivor"))
    assert %{taxing: 0, cheapening: 1} = Traits.of(Card.get("Goblin Anarchomancer"))

    assert %{taxing: 0, cheapening: 0, means: [], once: [], exhaust: []} =
             Traits.of(Card.get("Grizzly Bears"))

    card = Card.get("Kumano Faces Kakkazan")
    assert :staged in Traits.of(card).means
    assert Traits.vector(card) == Traits.of(card).vector
    assert {"staged", 1.0} in Enum.zip(Traits.names(), Traits.vector(card))
  end

  test "a plain creature has none of the newer traits" do
    traits = Traits.of(Card.get("Grizzly Bears"))
    for name <- @newer, do: assert(Map.fetch!(traits, String.to_existing_atom(name)) == false)
  end

  test "the new traits are the last of the names, behind the ones saved networks know" do
    names = Traits.names()
    assert Enum.take(names, -2) == ~w(taxing cheapening)
    assert names |> Enum.drop(-2) |> Enum.take(-length(@newer)) == @newer
    assert names |> Enum.drop(-2 - length(@newer)) |> Enum.take(-length(@new)) == @new
    assert length(names) == 54 + length(@new) + length(@newer) + 2
    assert Enum.take(names, 3) == ~w(mv pips power)
    assert Enum.at(names, 53) == "tapped"
    assert length(Traits.vector(Card.get("Time Walk"))) == length(names)
  end

  test "a network saved before the new traits reads them with weight 0 and says what it said" do
    names = Enum.map(Traits.names(), &"option: #{&1}")
    old = names -- Enum.map(@new ++ @newer ++ ~w(taxing cheapening), &"option: #{&1}")
    k = length(old)

    saved = %{
      names: old,
      mean: List.duplicate(0.5, k),
      sd: List.duplicate(2.0, k),
      w1: [Enum.map(1..k, &(&1 / 10)), Enum.map(1..k, &(-&1 / 10))],
      b1: [0.1, 0.2],
      w2: [1.0, -1.0]
    }

    wide = Widen.lists(saved, names, 2)
    assert wide.names == names

    was = for row <- saved.w1, do: Doppelgang.Net.floats(row)

    for row <- Doppelgang.Net.unpack(wide).w1 do
      assert Doppelgang.Net.floats(Enum.take(row, k)) in was
      assert Enum.drop(row, k) == List.duplicate(0.0, length(@new ++ @newer) + 2)
    end
  end

  test "every term a card of an environment uses is read, or is listed as having nothing to say" do
    read =
      for file <- ~w(traits.ex synergy/profile.ex synergy/filter.ex), into: "" do
        File.read!(Path.join([__DIR__, "../../lib/doppelgang", file]))
      end

    silent = Terms.silent() |> Map.values() |> List.flatten() |> MapSet.new()
    elsewhere = Terms.elsewhere() |> Map.values() |> List.flatten() |> MapSet.new()

    used =
      for env <- Environment.all(),
          card <- env |> Environment.source() |> Environment.cards() |> Enum.uniq_by(& &1.name),
          term <- Terms.of(card),
          reduce: %{} do
        acc -> Map.put_new(acc, term, card.name)
      end

    unread =
      for {{class, term}, name} <- used,
          # Synergy links any trigger event to what causes it (`Profile`: the last kind, `trigger_other`).
          class != :trigger,
          Terms.means(term) == [],
          term not in silent,
          term not in elsewhere,
          not named?(read, term),
          do: "#{class} #{term} (#{name})"

    assert unread == [],
           "give these a meaning in Doppelgang.Terms, or list them in its silent/0 with the reason"
  end

  test "a term has a meaning or has nothing to say, never both" do
    silent = Terms.silent() |> Map.values() |> List.flatten()
    assert for(term <- silent, Terms.means(term) != [], do: term) == []
    assert silent -- Enum.uniq(silent) == []
  end

  defp named?(source, term) do
    t = term |> Atom.to_string() |> Regex.escape()

    source =~
      Regex.compile!(
        "(:#{t}\\b(?![:?]))|(\\b#{t}: )|(\\.#{t}\\b)|(~w\\([^)]*\\b#{t}\\b[^)]*\\)a)"
      )
  end

  defp causes(card) do
    case Profile.build(card).causes do
      %{} = by_event -> by_event |> Map.keys() |> Enum.flat_map(&List.wrap/1)
      list -> Enum.map(list, & &1.ev)
    end
  end

  defp roles(name), do: merged(name, :roles)
  defp themes(name, part), do: merged(name, part)

  defp merged(name, part) do
    for face <- Archetypes.features(Card.get(name)).faces, reduce: %{} do
      acc -> Map.merge(acc, Map.fetch!(face, part))
    end
  end
end
