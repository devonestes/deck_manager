defmodule Doppelgang.SetTdmTest do
  @moduledoc "Tarkir: Dragonstorm: the rules its cards brought, played out."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table
  import Doppelgang.SetPlay

  alias Doppelgang.{Characteristics, State}

  defp at_card(id), do: {:target, {:card, id}}

  describe "harmonize (702.180)" do
    test "casts it from the graveyard, less a creature's power, and exiles it" do
      {s, me, them, [bear]} = ready(["Grizzly Bears"], 0)
      s = lands(s, me, "Mountain", 5)
      {fire, s} = in_graveyard(s, me, "Channeled Dragonfire")
      # Seven mana, with two of it from the Bears.
      s = act!(s, {:cast_with, fire, :harmonize})
      s = choosing(s, [{:harmonize, bear}, at_player(them)])
      assert life(s, them) == 18 and State.permanent(s, bear).tapped
      assert exiled(s, me) == ["Channeled Dragonfire"]
    end

    test "is not offered with too little" do
      {s, me, _, []} = ready([], 0)
      s = lands(s, me, "Mountain", 6)
      {fire, s} = in_graveyard(s, me, "Channeled Dragonfire")
      refute {:cast_with, fire, :harmonize} in options(s)
    end

    test "takes what's over of the power off X" do
      {s, me, _, [colossus]} = ready(["Bygone Colossus"], 0)
      s = lands(s, me, "Forest", 4)
      {rhythm, s} = in_graveyard(s, me, "Nature's Rhythm")
      {_, s} = on_top(s, me, "Serra Angel")
      s = act!(s, {:cast_with, rhythm, :harmonize})
      s = choosing(s, [{:harmonize, colossus}, {:x, 9}])
      assert mine_now(s, me, "Serra Angel")
    end
  end

  describe "beholding a Dragon (701.4)" do
    test "is an optional cost, asked about afterwards" do
      for {dragon?, life} <- [{true, 22}, {false, 20}] do
        {s, me, them, _} = ready(if(dragon?, do: ["Nebula Dragon"], else: []))
        {bear, s} = put(s, them, "Grizzly Bears")
        s = s |> pass_until(at(2, :declare_attackers)) |> act!({:attack, bear}) |> act!(:done)
        s = act!(s, :pass)
        s = play(s, me, "Osseous Exhale", [at_permanent(bear), {:additional, 0}])
        refute on_battlefield?(s, bear)
        assert life(s, me) == life
      end
    end

    test "makes the counter dearer to pay for" do
      for {dragon?, there?} <- [{true, false}, {false, true}] do
        {s, me, them, _} = ready(if(dragon?, do: ["Nebula Dragon"], else: []))
        s = pass_until(s, at(2, :main1))
        s = lands(s, them, "Forest", 5)
        {id, s} = give(s, them, "Grizzly Bears")
        {exhale, s} = give(s, me, "Dispelling Exhale")
        s = s |> act!({:cast, id}) |> pay() |> act!(:pass)
        s = s |> act!({:cast, exhale}) |> choosing()
        assert mine(s, them, "Grizzly Bears") != [] == there?
      end
    end

    test "lets Molten Exhale be cast at any time" do
      {s, me, them, []} = ready()
      {bear, s} = put(s, them, "Grizzly Bears")
      {exhale, s} = give(s, me, "Molten Exhale")
      s = s |> pass_until(at(2, :main1)) |> act!(:pass)
      refute Enum.any?(options(s), &match?({:cast_with, ^exhale, _}, &1))
      {_, s} = give(s, me, "Nebula Dragon")
      s = s |> act!({:cast_with, exhale, :with_flash}) |> choosing([at_permanent(bear)])
      refute on_battlefield?(s, bear)
    end

    test "gives Sarkhan a Treasure" do
      for {names, treasures} <- [{["Nebula Dragon"], 1}, {[], 0}] do
        {s, me, _, _} = ready(names)
        s = play(s, me, "Sarkhan, Dragon Ascendant")
        assert length(tokens(s, me, :treasure)) == treasures
      end

      {s, me, _, [sarkhan]} = ready(["Sarkhan, Dragon Ascendant"])
      s = play(s, me, "Nebula Dragon")
      assert size(s, sarkhan) == {3, 3} and has?(s, sarkhan, :flying)
      assert :dragon in Characteristics.subtypes(s, State.permanent(s, sarkhan))
    end
  end

  describe "a Siege's anchor word (614.12b)" do
    test "gives it the ability after that word and not the other" do
      for {word, size} <- [{"Temur", {3, 2}}, {"Jeskai", {2, 2}}] do
        {s, me, _, [bear]} = ready(["Grizzly Bears"])
        s = play(s, me, "Frostcliff Siege", [{:anchor, word}])
        assert size(s, bear) == size and has?(s, bear, :haste) == (word == "Temur")
        before = length(hand(s, me))
        s = hit(s, bear)
        assert length(hand(s, me)) - before == if(word == "Jeskai", do: 1, else: 0)
      end
    end

    test "opens the graveyard only for Sultai" do
      for {word, open?} <- [{"Sultai", true}, {"Temur", false}] do
        {s, me, _, []} = ready()
        {land, s} = in_graveyard(s, me, "Tundra")
        s = play(s, me, "Glacierwood Siege", [{:anchor, word}])
        assert {:play_graveyard_land, land} in options(s) == open?
      end
    end

    test "doubles what attacking triggers for Mardu" do
      for {word, warriors} <- [{"Mardu", 2}, {"Jeskai", 1}] do
        {s, me, _, [lancer]} = ready(["Dragonback Lancer"])
        s = play(s, me, "Windcrag Siege", [{:anchor, word}])
        s = s |> pass_until(at(s.turn, :declare_attackers)) |> attack([lancer])
        assert length(tokens(resolve(s), me, :warrior)) == warriors
      end
    end
  end

  describe "enduring (701.63)" do
    test "X" do
      {s, me, _, [initiate]} = ready(["Krumar Initiate"])
      s = s |> act!({:activate, initiate, 0}) |> choosing([{:x, 3}, :counters])
      assert size(s, initiate) == {5, 5} and life(s, me) == 17
      {s, me, _, [initiate]} = ready(["Krumar Initiate"])
      s = s |> act!({:activate, initiate, 0}) |> choosing([{:x, 3}, :token])
      assert [spirit] = tokens(s, me, :spirit)
      assert size(s, spirit.id) == {3, 3}
    end

    test "of another creature, as big as its counters" do
      {s, me, _, [warden]} = ready(["Warden of the Grove"])
      s = with_counters(s, warden, :p1p1, 2)
      s = play(s, me, "Grizzly Bears", [:counters])
      assert size(s, mine_now(s, me, "Grizzly Bears").id) == {4, 4}
      s = play(s, me, "Savannah Lions", [:token])
      assert [spirit] = tokens(s, me, :spirit)
      assert size(s, spirit.id) == {2, 2}
    end
  end

  describe "mobilize" do
    test "X by the creature cards in the graveyard" do
      {s, me, _, [avenger]} = ready(["Avenger of the Fallen"])
      {_, s} = in_graveyard(s, me, "Grizzly Bears")
      {_, s} = in_graveyard(s, me, "Serra Angel")
      s = s |> pass_until(at(s.turn, :declare_attackers)) |> attack([avenger]) |> resolve()
      assert length(tokens(s, me, :warrior)) == 2
    end

    test "Zurgo's Warriors stay" do
      for {names, left} <- [{["Zurgo, Thunder's Decree"], 2}, {["Dalkovan Packbeasts"], 0}] do
        {s, me, _, [attacker]} = ready(names)
        s = s |> hit(attacker) |> to_end()
        assert length(tokens(s, me, :warrior)) == left
      end
    end

    test "Dalkovan Encampment's Warriors go at the end of the turn" do
      {s, me, them, [encampment, bear]} = ready(["Dalkovan Encampment", "Grizzly Bears"])
      s = s |> act!({:activate, encampment, 1}) |> choosing()
      s = hit(s, bear)
      assert life(s, them) == 16
      assert length(tokens(s, me, :warrior)) == 2
      assert tokens(to_end(s), me, :warrior) == []
    end
  end

  describe "counters" do
    test "three are distributed among up to three" do
      {s, me, _, [a, b]} = ready(["Grizzly Bears", "Savannah Lions"])
      s = play(s, me, "Armament Dragon", [at_permanent(a), at_permanent(b)])
      dragon = mine_now(s, me, "Armament Dragon").id
      assert Enum.sum(for id <- [a, b, dragon], do: counters(s, id, :p1p1)) == 3
    end

    test "Stalwart Successor adds one the first time each turn" do
      {s, me, _, [_, bear]} = ready(["Stalwart Successor", "Grizzly Bears"])
      s = play(s, me, "Lightfoot Technique", [at_permanent(bear)])
      assert counters(s, bear, :p1p1) == 2
      s = play(s, me, "Lightfoot Technique", [at_permanent(bear)])
      assert counters(s, bear, :p1p1) == 3
    end

    test "of three kinds make Hundred-Battle Veteran bigger" do
      {s, _, _, [veteran, bear]} = ready(["Hundred-Battle Veteran", "Grizzly Bears"])
      s = s |> with_counters(bear, :p1p1, 1) |> with_counters(bear, :flying, 1)
      assert size(s, veteran) == {4, 2}
      s = with_counters(s, veteran, :reach, 1)
      assert size(s, veteran) == {6, 6}
    end

    test "Smile at Death puts them on what it returned" do
      {s, me, _, [_]} = ready(["Smile at Death"])
      {bear, s} = in_graveyard(s, me, "Grizzly Bears")
      s = onward(s, &(&1.turn == 3 and &1.step == :main1), [at_card(bear)])
      assert size(s, mine_now(s, me, "Grizzly Bears").id) == {3, 3}
    end

    test "Host of the Hereafter passes on those of the creature that died" do
      {s, me, _, [_, bear, lions]} =
        ready(["Host of the Hereafter", "Grizzly Bears", "Savannah Lions"])

      s = with_counters(s, bear, :p1p1, 3)
      s = play(s, me, "Murder", [at_permanent(bear), at_permanent(lions)])
      assert counters(s, lions, :p1p1) == 3
    end

    test "Call the Spirit Dragons wins with five" do
      dragons = ["Clarion Conqueror", "Dirgur Island Dragon", "Purging Stormbrood"]
      {s, me, _, [_ | ids]} = ready(["Call the Spirit Dragons" | dragons])
      s = onward(s, &(&1.turn == 3 and &1.step == :main1))
      assert Enum.all?(ids, &(counters(s, &1, :p1p1) == 1)) and s.result == nil
      s = put_all(s, me, ["Nebula Dragon", "Ureni, the Song Unending"]) |> elem(1)

      s =
        Enum.reduce_while(1..200, s, fn _, s ->
          if s.result, do: {:halt, s}, else: {:cont, act!(s, hd(options(s)))}
        end)

      assert s.result.winner == me
    end
  end

  describe "damage" do
    test "Neriv doubles that of creatures that entered this turn" do
      {s, me, them, [neriv]} = ready(["Neriv, Heart of the Storm"])
      s = play(s, me, "Red Tiger Mechan")
      s = hit(s, [neriv, mine_now(s, me, "Red Tiger Mechan").id])
      assert life(s, them) == 20 - 4 - 6
    end

    test "Karakyk Guardian loses hexproof once it has dealt any" do
      {s, _, _, [guardian]} = ready(["Karakyk Guardian"])
      assert has?(s, guardian, :hexproof)
      s = hit(s, guardian)
      refute has?(s, guardian, :hexproof)
    end

    test "Lie in Wait hits for the returned card's power" do
      {s, me, them, []} = ready()
      {card, s} = in_graveyard(s, me, "Serra Angel")
      {victim, s} = put(s, them, "Bygone Colossus")
      s = play(s, me, "Lie in Wait", [at_card(card), at_permanent(victim)])
      assert "Serra Angel" in hand(s, me) and State.permanent(s, victim).damage == 4
    end

    test "Sonic Shrieker makes a player it hurts discard" do
      for player? <- [true, false] do
        {s, me, them, []} = ready()
        {bear, s} = put(s, them, "Grizzly Bears")
        {_, s} = give(s, them, "Opt")
        target = if player?, do: at_player(them), else: at_permanent(bear)
        s = play(s, me, "Sonic Shrieker", [target])
        assert hand(s, them) == [] == player? and life(s, me) == 22
      end
    end

    test "Ureni divides as much as there are lands" do
      {s, me, them, []} = ready([], 3)
      {a, s} = put(s, them, "Serra Angel")
      {b, s} = put(s, them, "Bygone Colossus")
      s = play(s, me, "Ureni, the Song Unending", [at_permanent(a), at_permanent(b)])
      ureni = mine_now(s, me, "Ureni, the Song Unending").id
      dealt = for {:damage, _, {:permanent, id}, n} <- s.events, id in [a, b], do: n
      assert Enum.sum(dealt) == 15 and length(dealt) == 2
      assert has?(s, ureni, {:protection, {:colour, :W}})
    end

    test "Kotis casts what it finds worth no more than the damage" do
      {s, me, them, [kotis]} = ready(["Kotis, the Fangkeeper"])
      {_, s} = on_top(s, them, "Grizzly Bears")
      {_, s} = on_top(s, them, "Serra Angel")
      s = hit(s, kotis)
      assert mine_now(s, me, "Grizzly Bears") && exiled(s, them) == ["Serra Angel"]
    end
  end

  describe "casting" do
    test "Dracogenesis makes Dragon spells free, and no others" do
      {s, me, _, [_]} = ready(["Dracogenesis"], 0)
      {dragon, s} = give(s, me, "Nebula Dragon")
      {bear, s} = give(s, me, "Grizzly Bears")
      assert {:cast_with, dragon, :free} in options(s)
      refute {:cast_with, bear, :free} in options(s)
    end

    test "Dragon's Prey is dearer against a Dragon" do
      {s, me, them, []} = ready([], 0)
      s = lands(s, me, "Swamp", 3)
      {bear, s} = put(s, them, "Grizzly Bears")
      {dragon, s} = put(s, them, "Nebula Dragon")
      {prey, s} = give(s, me, "Dragon's Prey")
      s = act!(s, {:cast, prey})
      assert options(s) == [at_permanent(bear)]
      assert dragon
    end

    test "Teval gives delve, and takes the spell's mana value in life" do
      {s, me, _, [_]} = ready(["Teval, Arbiter of Virtue"], 0)
      s = lands(s, me, "Island", 1)
      {_, s} = in_graveyard(s, me, "Grizzly Bears")
      {_, s} = in_graveyard(s, me, "Serra Angel")
      s = play(s, me, "Divination")
      assert life(s, me) == 17 and length(exiled(s, me)) == 2
    end

    test "Flamehold Grappler copies the next spell" do
      {s, me, them, []} = ready()
      s = play(s, me, "Flamehold Grappler")
      s = play(s, me, "Shock", [at_player(them)])
      assert life(s, them) == 16
    end

    test "Dragonfire Blade is cheaper to equip to more colours" do
      {s, me, _, [blade, dragon]} = ready(["Dragonfire Blade", "Armament Dragon"], 0)
      s = lands(s, me, "Plains", 1)
      s = s |> act!({:activate, blade, 0}) |> choosing([at_permanent(dragon)])
      assert size(s, dragon) == {5, 6} and has?(s, dragon, {:hexproof_from, :monocolored})
    end

    test "Maelstrom of the Spirit Dragon pays for a Dragon or an Omen" do
      {s, me, _, _} = ready(List.duplicate("Maelstrom of the Spirit Dragon", 2), 0)
      {regent, s} = give(s, me, "Dirgur Island Dragon")
      {opt, s} = give(s, me, "Opt")
      # Skimming Strike costs {1}{U}.
      assert {:cast_with, regent, :omen} in options(s) and {:cast, opt} not in options(s)
    end

    test "Breaching Dragonstorm casts it, or takes it for more than 8" do
      {s, me, _, []} = ready()
      {_, s} = on_top(s, me, "Serra Angel")
      s = play(s, me, "Breaching Dragonstorm")
      assert mine_now(s, me, "Serra Angel")
      {_, s} = on_top(s, me, "Bygone Colossus")
      s = play(s, me, "Breaching Dragonstorm")
      assert hand(s, me) == ["Bygone Colossus"]
    end
  end

  describe "graveyards and libraries" do
    test "Eerie Ultimatum returns one of each name" do
      {s, me, _, []} = ready([], 3)

      s =
        for(
          n <- ["Grizzly Bears", "Grizzly Bears", "Sol Ring", "Opt"],
          reduce: s,
          do: (s -> elem(in_graveyard(s, me, n), 1))
        )

      {id, s} = give(s, me, "Eerie Ultimatum")
      s = act!(s, {:cast, id})

      s =
        finish(s, fn d ->
          Enum.max_by(d.options, fn
            {:take, ids} -> length(ids)
            _ -> 0
          end)
        end)

      assert length(mine(s, me, "Grizzly Bears")) == 1 and mine_now(s, me, "Sol Ring")
    end

    test "Embermouth Sentinel's land comes into play with a Dragon" do
      for {names, there?} <- [{["Nebula Dragon"], true}, {[], false}] do
        {s, me, _, _} = ready(names, 0)
        s = lands(s, me, "Swamp", 2)
        s = play(s, me, "Embermouth Sentinel")
        assert length(mine(s, me, "Plains")) == if(there?, do: 1, else: 0)
      end
    end

    test "Furious Forebear comes back from the graveyard only from there" do
      {s, me, _, [bear]} = ready(["Grizzly Bears"])
      {_, s} = in_graveyard(s, me, "Furious Forebear")
      s = play(s, me, "Murder", [at_permanent(bear)])
      assert hand(s, me) == ["Furious Forebear"]
    end

    test "Kishla Trawlers exiles one for another" do
      {s, me, _, []} = ready()
      {_, s} = in_graveyard(s, me, "Grizzly Bears")
      {opt, s} = in_graveyard(s, me, "Opt")
      s = play(s, me, "Kishla Trawlers", [at_card(opt)])
      assert hand(s, me) == ["Opt"] and exiled(s, me) == ["Grizzly Bears"]
    end

    test "Rite of Renewal shuffles only the target player's cards" do
      {s, me, them, []} = ready()
      {_, s} = in_graveyard(s, me, "Grizzly Bears")
      {theirs, s} = in_graveyard(s, them, "Serra Angel")
      {id, s} = give(s, me, "Rite of Renewal")
      s = act!(s, {:cast, id})
      wanted = [:no_target, at_player(them), at_card(theirs)]

      s =
        finish(s, fn d -> Enum.find(Enum.reverse(wanted), hd(d.options), &(&1 in d.options)) end)

      assert graveyard(s, them) == [] and graveyard(s, me) == ["Grizzly Bears"]
      assert exiled(s, me) == ["Rite of Renewal"]
    end

    test "Sidisi returns a creature worth one more" do
      {s, me, _, [sidisi, bear]} = ready(["Sidisi, Regent of the Mire", "Grizzly Bears"])
      {two, s} = in_graveyard(s, me, "Savannah Lions")
      {three, s} = in_graveyard(s, me, "Wind Drake")
      s = act!(s, {:activate, sidisi, 0})

      s =
        finish(s, fn d ->
          refute at_card(two) in d.options
          hd(d.options)
        end)

      assert mine_now(s, me, "Wind Drake") && not on_battlefield?(s, bear)
      assert three
    end

    test "Essence Anchor waits for a card to leave the graveyard" do
      {s, me, _, [anchor]} = ready(["Essence Anchor"])
      {card, s} = in_graveyard(s, me, "Opt")
      refute {:activate, anchor, 0} in options(s)
      s = play(s, me, "Auroral Procession", [at_card(card)])
      assert {:activate, anchor, 0} in options(s)
    end

    test "Lotuslight Dancers and Dragonstorm Forecaster search for several" do
      {s, me, _, []} = ready()

      s =
        for(
          n <- ["Shock", "Opt", "Murder", "Grizzly Bears", "Boulderborn Dragon"],
          reduce: s,
          do: (s -> elem(on_top(s, me, n), 1))
        )

      s = play(s, me, "Lotuslight Dancers")
      assert Enum.sort(graveyard(s, me)) == ["Grizzly Bears", "Murder", "Opt"]
      {forecaster, s} = put(s, me, "Dragonstorm Forecaster")
      s = s |> act!({:activate, forecaster, 0}) |> choosing()
      assert hand(s, me) == ["Boulderborn Dragon"]
    end

    test "Magmatic Hellkite gives a stunned land for the one it destroys" do
      {s, me, them, []} = ready()
      {tundra, s} = put(s, them, "Tundra")
      s = play(s, me, "Magmatic Hellkite", [at_permanent(tundra)])
      assert [plains] = mine(s, them, "Plains")
      assert plains.tapped and plains.counters.stun == 1
    end

    test "Strategic Betrayal takes a creature and the graveyard" do
      {s, me, them, []} = ready()
      {bear, s} = put(s, them, "Grizzly Bears")
      {_, s} = in_graveyard(s, them, "Opt")
      s = play(s, me, "Strategic Betrayal")
      refute on_battlefield?(s, bear)
      assert Enum.sort(exiled(s, them)) == ["Grizzly Bears", "Opt"]
    end

    test "Aggressive Negotiations exiles the card" do
      {s, me, them, [bear]} = ready(["Grizzly Bears"])
      {_, s} = give(s, them, "Opt")
      s = play(s, me, "Aggressive Negotiations", [at_permanent(bear)])
      assert exiled(s, them) == ["Opt"] and counters(s, bear, :p1p1) == 1
    end
  end

  describe "the rest" do
    test "Clarion Conqueror stops artifacts and creatures, mana abilities too" do
      {s, _, _, [_, ring, elves]} = ready(["Clarion Conqueror", "Sol Ring", "Llanowar Elves"])
      refute Enum.any?(options(s), &match?({:activate, id, _} when id in [ring, elves], &1))
      assert Enum.any?(options(s), &match?({:activate, _, _}, &1))
    end

    test "Surrak draws for a creature or a creature spell of yours targeted" do
      {s, me, them, [surrak]} = ready(["Surrak, Elusive Hunter"])
      s = rich(s, them)
      {shock, s} = give(s, them, "Shock")
      s = s |> act!(:pass) |> act!({:cast, shock}) |> choosing([at_permanent(surrak)])
      assert length(hand(s, me)) == 1

      {s, me, them, [_]} = ready(["Surrak, Elusive Hunter"])
      s = rich(s, them)
      {bear, s} = give(s, me, "Grizzly Bears")
      {exhale, s} = give(s, them, "Unravel")
      s = s |> act!({:cast, bear}) |> pay() |> act!(:pass)
      s = s |> act!({:cast, exhale}) |> choosing()
      assert hand(s, me) == ["Plains"]
    end

    test "Desperate Measures draws only for a creature of yours that dies" do
      for {yours?, cards} <- [{true, 2}, {false, 0}] do
        {s, me, them, []} = ready()
        {lions, s} = put(s, if(yours?, do: me, else: them), "Savannah Lions")
        s = play(s, me, "Desperate Measures", [at_permanent(lions)])
        refute on_battlefield?(s, lions)
        assert length(hand(s, me)) == cards
      end
    end

    test "Sunpearl Kirin draws for a token" do
      {s, me, _, []} = ready([], 6)
      s = play(s, me, "Meticulous Artisan")
      s = play(s, me, "Teeming Dragonstorm")
      [soldier | _] = tokens(s, me, :soldier)
      s = play(s, me, "Sunpearl Kirin", [at_permanent(soldier.id)])
      assert length(hand(s, me)) == 1
      artisan = mine_now(s, me, "Meticulous Artisan").id
      s = play(s, me, "Sunpearl Kirin", [at_permanent(artisan)])
      assert Enum.sort(hand(s, me)) == ["Meticulous Artisan", "Plains"]
    end

    test "Trade Route Envoy draws, or grows" do
      {s, me, _, [bear]} = ready(["Grizzly Bears"])
      s = play(s, me, "Trade Route Envoy")
      assert hand(s, me) == [] and size(s, mine_now(s, me, "Trade Route Envoy").id) == {5, 4}
      s = with_counters(s, bear, :p1p1, 1)
      s = play(s, me, "Trade Route Envoy")
      assert length(hand(s, me)) == 1
    end

    test "Formation Breaker isn't blocked by weaker creatures" do
      {s, _, them, [breaker]} = ready(["Formation Breaker"])
      {weak, s} = put(s, them, "Llanowar Elves")
      {strong, s} = put(s, them, "Grizzly Bears")
      s = s |> pass_until(at(1, :declare_attackers)) |> attack([breaker])
      assert {:block, strong, breaker} in options(s) and {:block, weak, breaker} not in options(s)
    end

    test "All-Out Assault gives another combat" do
      {s, me, them, [bear]} = ready(["Grizzly Bears"])
      s = play(s, me, "All-Out Assault")
      s = s |> pass_until(at(1, :declare_attackers)) |> attack([bear])
      s = onward(s, &(&1.step in [:main1, :main2]))
      refute State.permanent(s, bear).tapped
      s = s |> pass_until(&(&1.step == :declare_attackers)) |> attack([bear])
      s = onward(s, &(&1.step == :main2 or &1.turn == 2))
      assert life(s, them) == 14
    end

    test "Betor looks at the toughness of all" do
      {s, me, them, [_, colossus]} = ready(["Betor, Kin to All", "Bygone Colossus"])
      s = s |> tapped(colossus) |> with_counters(colossus, :p1p1, 4)
      s = to_end(s)
      assert length(hand(s, me)) == 1 and not State.permanent(s, colossus).tapped
      assert life(s, them) == 20
      s = with_counters(s, colossus, :p1p1, 30)
      s = s |> next_turn(me) |> to_end()
      assert life(s, them) == 10
    end

    test "Mardu Siegebreaker attacks with a copy" do
      {s, me, them, [angel]} = ready(["Serra Angel"])
      s = play(s, me, "Mardu Siegebreaker", [at_permanent(angel)])
      s = hit(s, mine_now(s, me, "Mardu Siegebreaker").id)
      assert life(s, them) == 12 and length(mine(s, me, "Serra Angel")) == 1
      assert mine(to_end(s), me, "Serra Angel") == []
    end

    test "Abzan Monument's Spirit, Death Begets Life's cards and Shiko's copy" do
      {s, me, them, [monument, angel]} = ready(["Abzan Monument", "Serra Angel"])
      s = s |> act!({:activate, monument, 0}) |> choosing()
      assert [spirit] = tokens(s, me, :spirit)
      assert size(s, spirit.id) == {4, 4} and angel
      {_, s} = put(s, them, "Burgeoning")
      s = play(s, me, "Death Begets Life")
      assert length(hand(s, me)) == 3
      {bolt, s} = in_graveyard(s, me, "Lightning Bolt")
      s = next_turn(s, me)
      s = play(s, me, "Shiko, Paragon of the Way", [at_card(bolt), at_player(them)])
      assert life(s, them) == 17
    end

    test "Hollowmurk Siege draws once a turn for counters" do
      {s, me, _, [bear]} = ready(["Grizzly Bears"])
      s = play(s, me, "Hollowmurk Siege", [{:anchor, "Sultai"}])
      s = play(s, me, "Lightfoot Technique", [at_permanent(bear)])
      s = play(s, me, "Lightfoot Technique", [at_permanent(bear)])
      assert length(hand(s, me)) == 1
    end

    test "Salt Road Skirmish's Warriors, with haste, are gone at the end" do
      {s, me, them, []} = ready()
      {bear, s} = put(s, them, "Grizzly Bears")
      s = play(s, me, "Salt Road Skirmish", [at_permanent(bear)])
      warriors = tokens(s, me, :warrior)
      assert length(warriors) == 2 and Enum.all?(warriors, &has?(s, &1.id, :haste))
      assert tokens(to_end(s), me, :warrior) == []
    end
  end
end
