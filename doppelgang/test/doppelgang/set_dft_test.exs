defmodule Doppelgang.SetDftTest do
  @moduledoc "Aetherdrift: the rules its cards brought, played out."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table
  import Doppelgang.SetPlay

  alias Doppelgang.{Characteristics, State}

  defp at_card(id), do: {:target, {:card, id}}
  defp speed(s, p, n), do: State.update_player(s, p, &%{&1 | speed: n})
  defp speed(s, p), do: State.player(s, p).speed
  defp creature?(s, id), do: :creature in Characteristics.types(s, State.permanent(s, id))
  defp use_it(s, id, n, wanted \\ []), do: s |> act!({:activate, id, n}) |> choosing(wanted)
  defp can?(s, id, n), do: {:activate, id, n} in options(s)

  # Pays a crew or saddle cost with these.
  defp crew(s, id, n, with_),
    do: use_it(s, id, n, Enum.flat_map(with_, &[{:crew, &1}, {:tap, &1}]) ++ [:done])

  describe "crewing and saddling (702.122, 702.171)" do
    test "a Pilot counts for two more, for either" do
      {s, _, _, [pilot, sloop, mole]} =
        ready(["Cloudspire Captain", "Debris Beetle", "Lagorin, Soul of Alacria"])

      assert creature?(crew(s, sloop, 0, [pilot]), sloop)
      assert State.permanent(crew(s, mole, 0, [pilot]), mole).saddled
    end

    test "with toughness rather than power" do
      {s, _, _, [ace, bear, vehicle]} =
        ready(["Interface Ace", "Dynamite Diver", "Apocalypse Runner"])

      assert can?(s, vehicle, 1)
      assert creature?(crew(s, vehicle, 1, [ace]), vehicle)
      assert bear
      {s, _, _, [_, vehicle]} = ready(["Kolodin, Triumph Caster", "Possession Engine"])
      refute can?(s, vehicle, 0)
    end

    test "in your main phase triggers Canyon Vaulter, for the Vehicle or Mount" do
      {s, _, _, [vaulter, sloop]} = ready(["Canyon Vaulter", "Boosted Sloop"])
      s = crew(s, sloop, 0, [vaulter])
      assert has?(s, sloop, :flying) and not has?(s, vaulter, :flying)

      {s, _, _, [velocitaur, ghoda]} = ready(["Reckless Velocitaur", "Gilded Ghoda"])
      s = crew(s, ghoda, 0, [velocitaur])
      assert size(s, ghoda) == {4, 2} and has?(s, ghoda, :trample)

      {s, _, _, [vaulter, sloop]} = ready(["Canyon Vaulter", "Boosted Sloop"])
      s = s |> pass_until(at(s.turn, :beginning_of_combat)) |> crew(sloop, 0, [vaulter])
      assert creature?(s, sloop) and not has?(s, sloop, :flying)
    end

    test "becoming saddled or a creature without it" do
      {s, me, _, [matrix, ghoda, sloop]} =
        ready(["Guidelight Matrix", "Gilded Ghoda", "Boosted Sloop"])

      saddled = use_it(s, matrix, 0, [at_permanent(ghoda)])
      assert length(tokens(hit(saddled, ghoda), me, :treasure)) == 1
      assert creature?(use_it(s, matrix, 1, [at_permanent(sloop)]), sloop)

      {s, me, _, [_]} = ready(["Kolodin, Triumph Caster"])
      s = s |> play(me, "Gilded Ghoda") |> play(me, "Boosted Sloop")
      ghoda = mine_now(s, me, "Gilded Ghoda")
      assert ghoda.saddled and creature?(s, mine_now(s, me, "Boosted Sloop").id)
      refute State.permanent(to_end(s), ghoda.id).saddled
    end

    test "Alacrian Armory does either at the beginning of combat" do
      {s, _, _, [_, ghoda, sloop]} = ready(["Alacrian Armory", "Gilded Ghoda", "Boosted Sloop"])

      at_combat = fn id ->
        onward(s, &(&1.step == :declare_attackers), [at_permanent(id)])
      end

      assert State.permanent(at_combat.(ghoda), ghoda).saddled
      assert creature?(at_combat.(sloop), sloop)
      refute creature?(at_combat.(ghoda), sloop)
    end

    test "Autarch Mammoth's enters whether saddled or not" do
      {s, me, _, []} = ready()
      s = play(s, me, "Autarch Mammoth")
      assert length(tokens(s, me, :elephant)) == 1
      s = next_turn(s, me)
      s = hit(s, mine_now(s, me, "Autarch Mammoth").id)
      assert length(tokens(s, me, :elephant)) == 1
    end
  end

  describe "exhaust (702.177)" do
    test "once, and Rangers' Refueler, the Aetherhive and the Jockey see it" do
      {s, me, _, [_, _, jockey, guardian]} =
        ready([
          "Rangers' Refueler",
          "Rangers' Aetherhive",
          "Adrenaline Jockey",
          "Greenbelt Guardian"
        ])

      before = length(hand(s, me))
      s = use_it(s, guardian, 0, [at_permanent(guardian)])
      assert counters(s, jockey, :p1p1) == 0
      s = use_it(s, guardian, 1)
      assert counters(s, guardian, :p1p1) == 3 and counters(s, jockey, :p1p1) == 1
      assert length(hand(s, me)) == before + 1 and length(tokens(s, me, :thopter)) == 1
      refute can?(s, guardian, 1)
    end

    test "Afterburner Expert comes back from the graveyard" do
      {s, me, _, [guardian]} = ready(["Greenbelt Guardian"])
      {_, s} = in_graveyard(s, me, "Afterburner Expert")
      assert mine_now(use_it(s, guardian, 1), me, "Afterburner Expert")
    end

    test "Elvish Refueler lets one of them be used again each turn" do
      {s, me, _, [_, guardian]} = ready(["Elvish Refueler", "Greenbelt Guardian"])
      s = use_it(s, guardian, 1)
      refute can?(s, guardian, 1)
      s = next_turn(s, me)
      assert can?(s, guardian, 1)
      s = use_it(s, guardian, 1)
      assert counters(s, guardian, :p1p1) == 6
      refute can?(s, guardian, 1)
    end

    test "Pit Automaton copies the next one, not another ability" do
      {s, _, _, [automaton, guardian]} = ready(["Pit Automaton", "Greenbelt Guardian"])
      s = use_it(s, automaton, 1)
      s = use_it(s, guardian, 0, [at_permanent(guardian)])
      s = use_it(s, guardian, 1)
      assert counters(s, guardian, :p1p1) == 6
    end

    test "Boom Scholar makes those of the others cheaper" do
      {s, me, _, [scholar, guardian]} = ready(["Boom Scholar", "Greenbelt Guardian"], 0)
      s = lands(s, me, "Forest", 2)
      assert can?(s, guardian, 1) and not can?(s, scholar, 0)
      s = use_it(s, guardian, 1)
      assert counters(s, guardian, :p1p1) == 3
    end

    test "Redshift puts as many as wanted onto the battlefield" do
      {s, me, _, [redshift]} = ready(["Redshift, Rocketeer Chief"], 4)
      {_, s} = give(s, me, "Serra Angel")
      {_, s} = give(s, me, "Grizzly Bears")
      {_, s} = give(s, me, "Opt")
      s = use_it(s, redshift, 5)
      assert mine_now(s, me, "Serra Angel") && mine_now(s, me, "Grizzly Bears")
      assert hand(s, me) == ["Opt"]
    end

    test "Sita Varma's makes the others as big as she is" do
      {s, _, _, [sita, bear]} = ready(["Sita Varma, Masked Racer", "Grizzly Bears"])
      s = use_it(s, sita, 0, [{:x, 3}])
      assert size(s, sita) == {5, 6} and size(s, bear) == {5, 5}
      assert size(to_end(s), bear) == {2, 2}
    end

    test "Winter exiles X artifact cards for it" do
      {s, me, them, [winter, bear]} = ready(["Winter, Cursed Rider", "Grizzly Bears"])
      {_, s} = in_graveyard(s, me, "Ornithopter")
      {_, s} = in_graveyard(s, me, "Aetherjacket")
      {_, s} = in_graveyard(s, me, "Opt")
      {angel, s} = put(s, them, "Serra Angel")
      {jacket, s} = put(s, them, "Aetherjacket")
      d = s |> act!({:activate, winter, 0}) |> decision()
      assert Enum.sort(d.options) == [{:x, 0}, {:x, 1}, {:x, 2}]
      s = use_it(s, winter, 0, [{:x, 2}])
      assert size(s, angel) == {2, 2} and size(s, jacket) == {2, 1} and size(s, winter) == {3, 2}
      refute on_battlefield?(s, bear)
      assert length(exiled(s, me)) == 2
    end

    test "Spire Mechcycle taps another Vehicle" do
      {s, _, _, [cycle, sloop]} = ready(["Spire Mechcycle", "Boosted Sloop"])
      s = use_it(s, cycle, 0)
      assert State.permanent(s, sloop).tapped and size(s, cycle) == {6, 5}
      assert creature?(to_end(s), cycle)
    end
  end

  describe "mana for abilities only (106.6)" do
    test "Boommobile's pays for one, not for a spell" do
      {s, me, them, []} = ready([], 0)
      s = lands(s, me, "Mountain", 4)
      {bolt, s} = give(s, me, "Shock")
      s = play(s, me, "Boommobile", [:R, {:choose, :R}])
      boom = mine_now(s, me, "Boommobile").id
      refute {:cast, bolt} in options(s)
      s = use_it(s, boom, 0, [{:x, 1}, at_player(them)])
      assert life(s, them) == 19
    end
  end

  describe "max speed (702.179)" do
    test "gives what it says at 4, not before" do
      for {n, there?} <- [{3, false}, {4, true}] do
        {s, me, them, [host]} = ready(["Vnwxt, Verbose Host"])
        s = speed(s, me, n)
        before = length(hand(s, me))
        s = play(s, me, "Opt")
        assert length(hand(s, me)) - before == if(there?, do: 2, else: 1)
        assert host

        {s, me, them2, [_]} = ready(["Far Fortune, End Boss"])
        s = s |> speed(me, n) |> play(me, "Shock", [at_player(them)])
        assert life(s, them2) == if(there?, do: 17, else: 18)

        {s, me, _, [_]} = ready(["Racers' Scoreboard"], 0)
        s = s |> speed(me, n) |> lands(me, "Forest", 1)
        {bear, s} = give(s, me, "Grizzly Bears")
        assert {:cast, bear} in options(s) == there?

        {s, me, _, [heavy]} = ready(["Howlsquad Heavy"], 0)
        s = speed(s, me, n)
        assert heavy
        {_, s} = give(s, me, "Shock")
        assert Enum.any?(options(s), &match?({:cast, _}, &1)) == there?
      end
    end

    test "opens abilities of a card in the graveyard" do
      for {n, there?} <- [{3, false}, {4, true}] do
        {s, me, _, []} = ready()
        s = speed(s, me, n)
        {card, s} = in_graveyard(s, me, "Goblin Surveyor")
        assert Enum.any?(options(s), &match?({_, ^card, _}, &1)) == there?
        {bear, s} = put(s, me, "Grizzly Bears")
        {aura, s} = in_graveyard(s, me, "Lightwheel Enhancements")
        cast = Enum.find(options(s), &match?({_, ^aura, _}, &1))
        assert cast != nil == there?

        if cast do
          s = s |> act!(cast) |> choosing([at_permanent(bear)])
          assert size(s, bear) == {3, 3}
        end
      end
    end

    test "Hazoret can't attack without it, nor Ketramose without seven in exile" do
      for {n, there?} <- [{3, false}, {4, true}] do
        {s, me, _, [hazoret]} = ready(["Hazoret, Godseeker"])
        s = s |> speed(me, n) |> pass_until(at(1, :declare_attackers))
        assert {:attack, hazoret} in (decision(s) || %{options: []}).options == there?
      end

      for {n, there?} <- [{6, false}, {7, true}] do
        {s, me, them, [god]} = ready(["Ketramose, the New Dawn"])
        {card, _} = give(s, me, "Opt")
        opt = %{Enum.find(State.hand(elem(give(s, me, "Opt"), 1), me), & &1) | id: card}

        s =
          State.update_player(s, them, &%{&1 | exile: for(i <- 1..n, do: %{opt | id: 9000 + i})})

        s = pass_until(s, at(1, :declare_attackers))
        assert {:attack, god} in decision(s).options == there?
      end
    end

    test "speed as a number" do
      {s, me, them, [_, bear]} = ready(["Samut, the Driving Force", "Grizzly Bears"], 0)
      s = speed(s, me, 3)
      assert size(s, bear) == {5, 2}
      s = lands(s, me, "Island", 1)
      s = play(s, me, "Divination")
      assert length(hand(s, me)) == 2 and them

      {s, me, _, [breaker]} = ready(["Momentum Breaker"])
      s = s |> speed(me, 3) |> use_it(breaker, 0)
      assert life(s, me) == 23

      {s, me, _, [_]} = ready(["The Speed Demon"])
      s = s |> speed(me, 2) |> onward(&(&1.step == :cleanup or &1.turn == 2))
      assert life(s, me) == 18

      {s, me, _, [way]} = ready(["Point the Way"])
      s = speed(s, me, 2)
      s = Enum.reduce(1..4, s, fn _, s -> elem(on_top(s, me, "Forest"), 1) end)
      lands = fn s -> Enum.count(s.battlefield, &(:land in &1.card.types)) end
      assert lands.(use_it(s, way, 0)) == lands.(s) + 2
    end

    test "Outpace Oblivion hurts those without it" do
      {s, me, them, [enchantment]} = ready(["Outpace Oblivion"])
      s = s |> speed(me, 4) |> use_it(enchantment, 0)
      assert life(s, me) == 20 and life(s, them) == 18
    end

    test "Spikeshell Harrier slows a faster opponent, not below 1" do
      for {mine, theirs, left} <- [{1, 3, 2}, {3, 3, 3}, {nil, 1, 1}] do
        {s, me, them, []} = ready()
        {bear, s} = put(s, them, "Grizzly Bears")
        s = s |> speed(me, mine) |> speed(them, theirs)
        s = play(s, me, "Spikeshell Harrier", [at_permanent(bear)])
        assert speed(s, them) == left and hand(s, them) == ["Grizzly Bears"]
      end
    end

    test "Mendicant Core copies an artifact spell for {1}" do
      {s, me, _, [core]} = ready(["Mendicant Core, Guidelight"])
      s = s |> speed(me, 4) |> play(me, "Ornithopter")
      assert length(mine(s, me, "Ornithopter")) == 2 and size(s, core) == {3, 3}
    end
  end

  describe "combat" do
    test "Full Throttle gives two more, untapping what attacked" do
      {s, me, them, [bear]} = ready(["Grizzly Bears"])
      s = play(s, me, "Full Throttle")

      s =
        onward(s, &(&1.turn == 2), [{:attack, bear}])

      assert life(s, them) == 20 - 3 * 2
    end

    test "Full Throttle after combat gives two without a main phase between" do
      {s, me, them, [bear]} = ready(["Grizzly Bears"])
      s = hit(s, bear)
      s = play(s, me, "Full Throttle")
      s = onward(s, &(&1.turn == 2), [{:attack, bear}])
      assert life(s, them) == 20 - 3 * 2
    end

    test "Howlsquad Heavy's token must attack" do
      {s, me, them, [_]} = ready(["Howlsquad Heavy"])
      # Having haste from the Heavy, it's declared without asking.
      s = onward(s, &(&1.step == :main2))
      assert life(s, them) == 19
      assert [%{tapped: true}] = tokens(s, me, :goblin)
    end

    test "Fearless Swashbuckler draws with a Pirate and a Vehicle attacking" do
      for {both?, drawn} <- [{true, 1}, {false, 0}] do
        {s, me, _, [pirate, sloop, bear]} =
          ready(["Fearless Swashbuckler", "Skybox Ferry", "Grizzly Bears"])

        s = crew(s, sloop, 0, [bear])
        before = length(hand(s, me))
        s = hit(s, if(both?, do: [pirate, sloop], else: [pirate]))
        assert length(hand(s, me)) - before == drawn
      end
    end

    test "Sabotage Strategist shrinks what attacks you" do
      {s, _, them, [_]} = ready(["Sabotage Strategist"])
      {bear, s} = put(s, them, "Grizzly Bears")
      s = s |> pass_until(at(2, :declare_attackers)) |> attack([bear]) |> resolve()
      assert size(s, bear) == {1, 2}
    end

    test "Oviya gives trample against players and counters to artifacts put in" do
      {s, me, _, [oviya, bear]} = ready(["Oviya, Automech Artisan", "Grizzly Bears"])
      {jacket, s} = give(s, me, "Aetherjacket")
      s = use_it(s, oviya, 0)
      assert jacket
      assert counters(s, mine_now(s, me, "Aetherjacket").id, :p1p1) == 2
      refute has?(s, bear, :trample)
      s = s |> pass_until(at(1, :declare_attackers)) |> attack([bear])
      assert has?(s, bear, :trample)

      {s, me, _, [oviya, _]} = ready(["Oviya, Automech Artisan", "Grizzly Bears"])
      {_, s} = give(s, me, "Serra Angel")
      s = use_it(s, oviya, 0)
      assert counters(s, mine_now(s, me, "Serra Angel").id, :p1p1) == 0
    end

    test "Captain Howler: more for each discarded, and a card when it hits" do
      {s, me, them, [_, bear]} = ready(["Captain Howler, Sea Scourge", "Grizzly Bears"])
      {_, s} = give(s, me, "Opt")
      {_, s} = give(s, me, "Shock")
      s = play(s, me, "Mind Rot", [at_player(me), at_permanent(bear)])
      assert size(s, bear) == {6, 2}
      s = hit(s, bear)
      assert length(hand(s, me)) == 1 and life(s, them) == 14
    end
  end

  describe "cards going elsewhere" do
    test "Ancient Vendetta takes those of the name chosen" do
      {s, me, them, []} = ready()
      {_, s} = give(s, them, "Serra Angel")
      {_, s} = on_top(s, them, "Serra Angel")
      {_, s} = in_graveyard(s, them, "Serra Angel")
      s = play(s, me, "Ancient Vendetta", [{:choose, "Serra Angel"}])
      assert exiled(s, them) == List.duplicate("Serra Angel", 3) and hand(s, them) == []
    end

    test "Bone Miser by what was discarded" do
      for {card, zombies, drawn} <- [{"Grizzly Bears", 1, 0}, {"Forest", 0, 0}, {"Opt", 0, 1}] do
        {s, me, them, [_]} = ready(["Bone Miser"])
        {_, s} = give(s, me, card)
        s = play(s, me, "Mind Rot", [at_player(me)])
        assert length(tokens(s, me, :zombie)) == zombies and length(hand(s, me)) == drawn
        assert them
      end
    end

    test "Fang-Druid Summoner finds a creature card without abilities" do
      {s, me, _, []} = ready()
      {_, s} = on_top(s, me, "Serra Angel")
      {bear, s} = on_top(s, me, "Grizzly Bears")
      s = play(s, me, "Fang-Druid Summoner", [{:search, bear}])
      assert hand(s, me) == ["Grizzly Bears"]
    end

    test "Rise from the Wreck returns one of each" do
      {s, me, _, []} = ready()

      ids =
        for name <- ["Serra Angel", "Gilded Ghoda", "Boosted Sloop", "Grizzly Bears"], do: name

      {cards, s} = Enum.map_reduce(ids, s, &in_graveyard(&2, me, &1))
      s = play(s, me, "Rise from the Wreck", Enum.map(cards, &at_card/1))
      assert Enum.sort(hand(s, me)) == Enum.sort(ids)
    end

    test "Guidelight Pathmaker: onto the battlefield or into the hand by mana value" do
      for {name, there?} <- [{"Ornithopter", true}, {"Aetherjacket", false}] do
        {s, me, _, []} = ready()
        {card, s} = on_top(s, me, name)
        s = play(s, me, "Guidelight Pathmaker", [{:search, card}])
        assert mine(s, me, name) != [] == there? and hand(s, me) == [name] == not there?
      end
    end

    test "Repurposing Bay finds one mana more" do
      {s, me, _, [bay, _]} = ready(["Repurposing Bay", "Guidelight Matrix"])
      {_, s} = on_top(s, me, "Ornithopter")
      {jacket, s} = on_top(s, me, "Aetherjacket")
      s = act!(s, {:activate, bay, 0})
      s = choosing(s, [{:search, jacket}])
      assert mine_now(s, me, "Aetherjacket") && !mine_now(s, me, "Guidelight Matrix")
    end

    test "Push the Limit returns Vehicles and Mounts for a turn" do
      {s, me, them, []} = ready()
      {_, s} = in_graveyard(s, me, "Gilded Ghoda")
      {_, s} = in_graveyard(s, me, "Skybox Ferry")
      {_, s} = in_graveyard(s, me, "Serra Angel")
      s = play(s, me, "Push the Limit")
      ids = for n <- ["Gilded Ghoda", "Skybox Ferry"], do: mine_now(s, me, n).id
      s = hit(s, ids)
      assert life(s, them) == 14
      s = to_end(s)
      assert mine(s, me, "Gilded Ghoda") == [] and mine(s, me, "Skybox Ferry") == []
    end

    test "Tune Up makes a Vehicle a creature for good" do
      {s, me, _, []} = ready()
      {ferry, s} = in_graveyard(s, me, "Skybox Ferry")
      s = s |> play(me, "Tune Up", [at_card(ferry)]) |> next_turn(me)
      assert creature?(s, mine_now(s, me, "Skybox Ferry").id)
    end

    test "Wickerfolk Indomitable for life and a sacrifice" do
      {s, me, _, [bear]} = ready(["Grizzly Bears"])
      {card, s} = in_graveyard(s, me, "Wickerfolk Indomitable")
      cast = Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == card))
      s = s |> act!(cast) |> choosing()
      assert mine_now(s, me, "Wickerfolk Indomitable") && life(s, me) == 18
      refute on_battlefield?(s, bear)
      {s, me, _, []} = ready()
      {card, s} = in_graveyard(s, me, "Wickerfolk Indomitable")
      refute Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 1) == card))
    end

    test "Oildeep Gearhulk may take a card for another" do
      {s, me, them, []} = ready()
      {_, s} = give(s, them, "Forest")
      {_, s} = on_top(s, them, "Opt")
      s = play(s, me, "Oildeep Gearhulk", [at_player(them)])
      assert hand(s, them) == ["Opt"]
    end

    test "Daretti trades an artifact for the one chosen" do
      {s, me, _, [_]} = ready(["Ornithopter"])
      {jacket, s} = in_graveyard(s, me, "Aetherjacket")
      s = play(s, me, "Daretti, Rocketeer Engineer", [at_card(jacket)])
      assert mine_now(s, me, "Aetherjacket") && !mine_now(s, me, "Ornithopter")
      assert size(s, mine_now(s, me, "Daretti, Rocketeer Engineer").id) == {3, 5}
    end

    test "Ketramose draws for cards exiled in your turn from the battlefield" do
      {s, me, them, [_]} = ready(["Ketramose, the New Dawn"])
      {bear, s} = put(s, them, "Grizzly Bears")
      s = play(s, me, "Swords to Plowshares", [at_permanent(bear)])
      assert length(hand(s, me)) == 1 and life(s, me) == 19
    end
  end

  describe "other" do
    test "the Jockey and the Ooze see spells in another's turn" do
      {s, me, them, [_, _]} = ready(["Adrenaline Jockey", "March of the World Ooze"])
      s = play(s, me, "Opt")
      assert life(s, me) == 20
      s = lands(s, them, "Mountain", 1)
      {shock, s} = give(s, them, "Shock")
      s = act!(s, :pass) |> onward(&(&1.pending == nil))
      _ = shock
      assert life(s, them) == 20
    end

    test "March of the World Ooze makes 6/6 Oozes" do
      {s, _, _, [_, bear]} = ready(["March of the World Ooze", "Grizzly Bears"])
      assert size(s, bear) == {6, 6}
      types = Characteristics.subtypes(s, State.permanent(s, bear))
      assert :ooze in types and :bear in types
    end

    test "Chandra's Ignition spares its creature" do
      {s, me, them, [angel, bear]} = ready(["Serra Angel", "Grizzly Bears"])
      s = play(s, me, "Chandra's Ignition", [at_permanent(angel)])
      assert life(s, them) == 16 and life(s, me) == 20
      assert State.permanent(s, angel).damage == 0
      refute on_battlefield?(s, bear)
    end

    test "Radiant Lotus: three for each artifact" do
      {s, me, _, [lotus, _, _]} = ready(["Radiant Lotus", "Ornithopter", "Aetherjacket"], 0)
      d = s |> act!({:activate, lotus, 0}) |> decision()
      assert {:x, 0} not in d.options and {:x, 3} in d.options
      s = use_it(s, lotus, 0, [{:x, 2}, at_player(me), {:choose, :G}])
      assert s |> State.player(me) |> Map.fetch!(:mana) == %{G: 6}
    end

    test "Possession Engine keeps it while you have the Engine, and quiet" do
      {s, me, them, []} = ready([], 4)
      {bear, s} = put(s, them, "Grizzly Bears")
      s = play(s, me, "Possession Engine", [at_permanent(bear)])
      assert State.permanent(s, bear).controller == me and has?(s, bear, :cant_attack)
      engine = mine_now(s, me, "Possession Engine").id
      s = play(s, me, "Disenchant", [at_permanent(engine)])
      assert State.permanent(s, bear).controller == them
      refute has?(s, bear, :cant_attack)
    end

    test "Hellish Sideswipe draws for a Vehicle" do
      for {name, drawn} <- [{"Boosted Sloop", 1}, {"Ornithopter", 0}] do
        {s, me, them, [fodder]} = ready([name])
        {bear, s} = put(s, them, "Grizzly Bears")
        s = play(s, me, "Hellish Sideswipe", [at_permanent(bear), {:sacrifice, fodder}])
        assert length(hand(s, me)) == drawn
        refute on_battlefield?(s, bear)
      end
    end

    test "Demonic Junker is bigger if one of yours died" do
      for {mine?, size} <- [{true, {6, 5}}, {false, {4, 3}}] do
        {s, me, them, [bear]} = ready(["Grizzly Bears"])
        {angel, s} = put(s, them, "Serra Angel")
        wanted = if mine?, do: [at_permanent(bear)], else: [:no_target, at_permanent(angel)]
        s = play(s, me, "Demonic Junker", wanted)
        junker = mine_now(s, me, "Demonic Junker").id
        assert counters(s, junker, :p1p1) == elem(size, 0) - 4
        assert on_battlefield?(s, bear) != mine?
      end
    end

    test "Momentum Breaker: a sacrifice, or a discard without one" do
      {s, me, them, []} = ready()
      {_, s} = give(s, them, "Opt")
      s2 = play(s, me, "Momentum Breaker")
      assert hand(s2, them) == []
      {bear, s} = put(s, them, "Grizzly Bears")
      s = play(s, me, "Momentum Breaker")
      assert hand(s, them) == ["Opt"]
      refute on_battlefield?(s, bear)
    end

    test "Thunderous Velocipede gives counters by mana value" do
      {s, me, _, [_]} = ready(["Thunderous Velocipede"])
      s = s |> play(me, "Grizzly Bears") |> play(me, "Serra Angel")
      assert counters(s, mine_now(s, me, "Grizzly Bears").id, :p1p1) == 1
      assert counters(s, mine_now(s, me, "Serra Angel").id, :p1p1) == 3
    end

    test "Lifecraft Engine leads the type chosen" do
      {s, me, _, [bear, ferry, crewman]} =
        ready(["Grizzly Bears", "Skybox Ferry", "Savannah Lions"])

      s = play(s, me, "Lifecraft Engine", [{:choose, :bear}])
      assert size(s, bear) == {3, 3} and size(s, crewman) == {2, 1}
      s = crew(s, ferry, 0, [crewman])
      assert size(s, ferry) == {5, 5}
    end

    test "The Last Ride is smaller by your life, Marketback Walker draws its counters" do
      {s, me, _, [ride]} = ready(["The Last Ride"])
      s = State.update_player(s, me, &%{&1 | life: 3})
      assert size(s, ride) == {10, 10}

      {s, me, _, [bear]} = ready(["Grizzly Bears"])
      s = play(s, me, "Marketback Walker", [{:x, 2}])
      walker = mine_now(s, me, "Marketback Walker").id
      assert size(s, walker) == {2, 2} and bear
      s = play(s, me, "Murder", [at_permanent(walker)])
      assert length(hand(s, me)) == 2
    end

    test "Midnight Mangler is a creature in others' turns" do
      {s, _, _, [mangler]} = ready(["Midnight Mangler"])
      refute creature?(s, mangler)
      assert creature?(pass_until(s, at(2, :main1)), mangler)
    end

    test "Voyager Glidecar for three others" do
      {s, _, _, [car | _]} =
        ready(["Voyager Glidecar", "Grizzly Bears", "Savannah Lions", "Serra Angel"])

      s = use_it(s, car, 0)
      assert size(s, car) == {3, 4} and has?(s, car, :flying)
      {s, _, _, [car | _]} = ready(["Voyager Glidecar", "Grizzly Bears", "Savannah Lions"])
      refute can?(s, car, 0)
    end

    test "Chandra animates a Vehicle, makes one, and discards or sacrifices for a card" do
      {s, me, _, [chandra]} = ready(["Chandra, Spark Hunter"])
      s = with_counters(s, chandra, :loyalty, 4)
      s = use_it(s, chandra, 1)
      [vehicle] = tokens(s, me, :vehicle)
      assert size(s, vehicle.id) == {3, 2}
      s = onward(s, &(&1.step == :declare_attackers), [at_permanent(vehicle.id)])
      assert creature?(s, vehicle.id) and has?(s, vehicle.id, :haste)
    end

    test "Cloudspire Coordinator counts what arrived this turn" do
      {s, me, _, [coordinator, _]} = ready(["Cloudspire Coordinator", "Skybox Ferry"])
      s = s |> play(me, "Boosted Sloop") |> play(me, "Gilded Ghoda")
      s = use_it(s, coordinator, 0)
      assert length(tokens(s, me, :pilot)) == 2
    end
  end
end
