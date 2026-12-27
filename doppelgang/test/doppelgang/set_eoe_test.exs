defmodule Doppelgang.SetEoeTest do
  @moduledoc "Edge of Eternities: the rules its cards brought, played out."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table
  import Doppelgang.SetPlay

  alias Doppelgang.{Card, Characteristics, State}

  defp types(s, id), do: Characteristics.types(s, State.permanent(s, id))

  defp warp(s, me, name, wanted \\ []) do
    {id, s} = give(s, me, name)
    s |> act!({:cast_with, id, :warp}) |> choosing(wanted)
  end

  describe "warp (702.185)" do
    test "is asked about by other cards" do
      {s, me, them, [bear]} = ready(["Grizzly Bears"])
      # Full Bore: trample and haste only for a creature cast for its warp cost.
      s = play(s, me, "Full Bore", [at_permanent(bear)])
      assert size(s, bear) == {5, 4} and not has?(s, bear, :trample)

      s = warp(s, me, "Bygone Colossus")
      colossus = mine_now(s, me, "Bygone Colossus").id
      s = play(s, me, "Full Bore", [at_permanent(colossus)])
      assert has?(s, colossus, :trample) and has?(s, colossus, :haste)

      # A spell was warped this turn: Alpharael's void, half of 20 lost.
      {alpharael, s} = put(s, me, "Alpharael, Stonechosen")
      s = hit(s, alpharael)
      # Half of 20 as it attacks, and 3 combat damage.
      assert life(s, them) == 7
    end

    test "a warped card in exile is chosen, and put away" do
      {s, me, them, []} = ready()
      {victim, s} = put(s, them, "Serra Angel")
      s = warp(s, me, "Red Tiger Mechan")
      s = next_turn(s, me)
      assert "Red Tiger Mechan" in exiled(s, me)
      [card] = State.player(s, me).exile
      s = play(s, me, "Close Encounter", [{:choose, card.id}, at_permanent(victim)])
      assert State.permanent(s, victim).damage == 3

      s =
        play(s, me, "Blade of the Swarm", [{:modes, [1]}, {:mode, 1}, {:target, {:card, card.id}}])

      assert exiled(s, me) == []
      assert List.last(State.player(s, me).library).card.name == "Red Tiger Mechan"
    end
  end

  describe "station (702.184, 721)" do
    test "what follows a station symbol is had from that many counters" do
      {s, me, _, [seriema, general]} = ready(["The Seriema", "Haliya, Ascendant Cadet"])
      s = tapped(s, general)
      refute has?(s, general, :indestructible)
      s = with_counters(s, seriema, :charge, 7)
      assert has?(s, general, :indestructible) and has?(s, seriema, :flying)
      assert :creature in types(s, seriema)
    end

    test "Tapestry Warden's creatures station by their toughness" do
      {s, me, _, [warden, ship]} = ready(["Tapestry Warden", "Wurmwall Sweeper"])
      s = s |> act!({:activate, ship, 0}) |> choosing([{:tap, warden}])
      assert counters(s, ship, :charge) == 4
      {bear, s} = put(s, me, "Savannah Lions")
      s = s |> act!({:activate, ship, 0}) |> choosing([{:tap, bear}])
      assert counters(s, ship, :charge) == 6
    end

    test "Loading Zone doubles the counters, whoever puts them there" do
      {s, _, _, [_, ship, lions]} = ready(["Loading Zone", "Wurmwall Sweeper", "Savannah Lions"])
      s = s |> act!({:activate, ship, 0}) |> choosing([{:tap, lions}])
      assert counters(s, ship, :charge) == 4
    end

    test "The Eternity Elevator makes as much mana as it has charge counters" do
      {s, me, _, [elevator]} = ready(["The Eternity Elevator"], 0)
      s = with_counters(s, elevator, :charge, 20)
      s = act!(s, Enum.find(options(s), &match?({:activate, ^elevator, i} when i > 1, &1)))
      assert State.player(s, me).mana |> Map.values() |> Enum.sum() == 20
    end

    test "Synthesizer Labship makes an artifact a flying 2/2" do
      {s, me, _, [ship, ring]} = ready(["Synthesizer Labship", "Sol Ring"])
      s = with_counters(s, ship, :charge, 2)
      s = onward(s, &(&1.step == :beginning_of_combat), [at_permanent(ring)])
      s = onward(s, &(&1.step != :main1 and &1.stack == []), [at_permanent(ring)])
      assert size(s, ring) == {2, 2} and has?(s, ring, :flying)
      assert me
    end

    test "Systems Override lends a Spacecraft ten counters for the turn" do
      {s, me, them, []} = ready()
      {ship, s} = put(s, them, "Wurmwall Sweeper")
      s = play(s, me, "Systems Override", [at_permanent(ship)])
      assert counters(s, ship, :charge) == 10 and State.permanent(s, ship).controller == me
      s = to_end(s)
      assert counters(s, ship, :charge) == 0
    end
  end

  describe "what's paid and counted" do
    test "a card discarded at random is ward's cost" do
      {s, me, them, []} = ready([], 5)
      {alpharael, s} = put(s, them, "Alpharael, Stonechosen")
      # With no card in hand the ward can't be paid.
      s = play(s, me, "Murder", [at_permanent(alpharael)])
      assert on_battlefield?(s, alpharael)
      {_, s} = give(s, me, "Opt")
      s = play(s, me, "Murder", [at_permanent(alpharael)])
      refute on_battlefield?(s, alpharael)
      assert "Opt" in graveyard(s, me) and hand(s, me) == []
    end

    test "Astelli Reclaimer returns what costs no more than was spent on it" do
      for {how, fits?} <- [{:cast, true}, {:warp, false}] do
        {s, me, _, []} = ready()
        {elevator, s} = in_graveyard(s, me, "The Eternity Elevator")
        # Five mana was spent, or three for its warp cost.
        s =
          if how == :cast,
            do: play(s, me, "Astelli Reclaimer", [{:target, {:card, elevator}}]),
            else: warp(s, me, "Astelli Reclaimer", [{:target, {:card, elevator}}])

        assert mine_now(s, me, "The Eternity Elevator") != nil == fits?
      end
    end

    test "creatures enter with a counter for each land of this turn" do
      {s, me, _, [_]} = ready(["Bioengineered Future"])
      s = play(s, me, "Grizzly Bears")
      assert size(s, mine_now(s, me, "Grizzly Bears").id) == {2, 2}
      {plains, s} = give(s, me, "Plains")
      s = act!(s, {:play_land, plains})
      s = play(s, me, "Savannah Lions")
      assert size(s, mine_now(s, me, "Savannah Lions").id) == {3, 2}
    end

    test "Cosmogoyf counts your cards in exile" do
      {s, me, _, [goyf]} = ready(["Cosmogoyf"])
      assert size(s, goyf) == {0, 1}
      s = State.update_player(s, me, &%{&1 | exile: Enum.take(&1.library, 3)})
      assert size(s, goyf) == {3, 4}
    end

    test "Emissary Escort is as strong as your dearest other artifact" do
      {s, me, _, [escort]} = ready(["Emissary Escort"])
      assert size(s, escort) == {0, 4}
      {_, s} = put(s, me, "The Eternity Elevator")
      {_, s} = put(s, me, "Sol Ring")
      assert size(s, escort) == {5, 4}
    end

    test "Memorial Vault exiles one more card than what was sacrificed cost" do
      {s, me, _, [vault, elevator]} = ready(["Memorial Vault", "The Eternity Elevator"])
      s = s |> act!({:activate, vault, 0}) |> choosing([{:sacrifice, elevator}])
      assert length(exiled(s, me)) == 6
    end

    test "costs less in your turn, against three creatures, as the second spell" do
      {s, me, them, []} = ready([], 0)
      s = lands(s, me, "Island", 1)
      {bear, s} = put(s, them, "Grizzly Bears")
      s = play(s, me, "Mental Modulation", [at_permanent(bear)])
      assert State.permanent(s, bear).tapped

      {s, me, them, []} = ready([], 0)
      s = lands(s, me, "Forest", 4)
      {predator, s} = give(s, me, "Lashwhip Predator")
      refute {:cast, predator} in options(s)
      {_, s} = put_all(s, them, List.duplicate("Savannah Lions", 3))
      assert {:cast, predator} in options(s)

      {s, me, _, [_]} = ready(["Uthros Psionicist"], 0)
      s = lands(s, me, "Island", 2)
      {divination, s} = give(s, me, "Divination")
      {opt, s} = give(s, me, "Opt")
      refute {:cast, divination} in options(s)
      s = s |> act!({:cast, opt}) |> choosing()
      assert {:cast, divination} in options(s)
    end

    test "Sami's spells have affinity for artifacts" do
      {s, me, _, _} = ready(["Sami, Wildcat Captain", "Ornithopter of Paradise", "Sol Ring"], 0)
      s = lands(s, me, "Island", 1)
      s = play(s, me, "Divination")
      assert length(hand(s, me)) == 2
    end

    test "Unravel draws when less was spent than the spell is worth" do
      for {cheap?, cards} <- [{true, 1}, {false, 0}] do
        {s, me, them, []} = ready()
        s = pass_until(s, at(2, :main1))
        s = rich(s, them)
        {id, s} = give(s, them, "Bygone Colossus")
        {unravel, s} = give(s, me, "Unravel")
        before = length(hand(s, me)) - 1

        s =
          if cheap?,
            do: s |> act!({:cast_with, id, :warp}) |> pay(),
            else: s |> act!({:cast, id}) |> pay()

        s = act!(s, :pass)
        spell = hd(s.stack).id
        s = s |> act!({:cast, unravel}) |> choosing([{:target, {:spell, spell}}])
        assert mine(s, them, "Bygone Colossus") == []
        assert length(hand(s, me)) - before == cards
      end
    end
  end

  describe "mana" do
    test "of the colours of your permanents, or those of a kind" do
      {s, me, _, [crater, plaza]} = ready(["Meteor Crater", "Plaza of Heroes"], 0)

      colours = fn s, id ->
        for {:activate, ^id, i} <- options(s),
            %{kind: :mana, add: add} = a <- [
              Enum.at(Card.abilities(State.permanent(s, id).card), i)
            ],
            is_map_key(a, :condition),
            do: add |> Map.keys() |> hd()
      end

      assert colours.(s, crater) == [] and colours.(s, plaza) == []
      {_, s} = put(s, me, "Grizzly Bears")
      {_, s} = put(s, me, "Alpharael, Stonechosen")
      assert colours.(s, crater) == [:B, :G] and colours.(s, plaza) == [:B]
    end

    test "of any type your lands could make, two of them asking no one for ever" do
      {s, me, _, [pool, other]} = ready(["Reflecting Pool", "Reflecting Pool"], 0)
      refute Enum.any?(options(s), &match?({:activate, _, _}, &1))
      {_, s} = put(s, me, "Steam Vents", tapped: true)
      assert length(for({:activate, id, _} <- options(s), id in [pool, other], do: id)) == 4
    end

    test "for some things only" do
      {s, me, _, [temple]} = ready(["Eldrazi Temple"], 0)
      {id, s} = give(s, me, "Sol Ring")
      {two, s} = give(s, me, "Ornithopter of Paradise")
      # One {C} for the Sol Ring; {C}{C} is only for colourless Eldrazi.
      assert {:cast, id} in options(s) and {:cast, two} not in options(s)
      assert temple

      {s, me, _, [_, citadel]} = ready(["Sol Ring", "Sunken Citadel"], 0)
      s = State.update_permanent(s, citadel, &%{&1 | colour: :U})
      {opt, s} = give(s, me, "Opt")
      assert {:cast, opt} in options(s)
      two = for {:activate, ^citadel, i} <- options(s), i > 4, do: i
      assert two == []

      {s, me, _, [_, _]} = ready(["Mm'menon, the Right Hand", "Sol Ring"], 0)
      {_, s} = put(s, me, "Wurmwall Sweeper")
      {opt, s} = give(s, me, "Opt")
      refute {:cast, opt} in options(s)
      {top, s} = on_top(s, me, "Steelswarm Operator")
      assert {:cast_with, top, :library_top} in options(s)
    end

    test "with a gift for the opponent" do
      {s, _, them, [grove]} = ready(["Grove of the Burnwillows"], 0)
      s = act!(s, {:activate, grove, 1})
      assert life(s, them) == 21
    end

    test "Secluded Starforge taps X artifacts" do
      {s, _, _, [forge, bear | _]} =
        ready(["Secluded Starforge", "Grizzly Bears", "Sol Ring", "Ornithopter of Paradise"], 1)

      s = act!(s, {:activate, forge, 1})
      assert Enum.max(for({:x, n} <- options(s), do: n)) == 2
      s = s |> act!({:x, 2}) |> choosing([at_permanent(bear)])
      assert size(s, bear) == {4, 2}
    end
  end

  describe "entering" do
    test "Echoing Deeps is a land card of any graveyard, tapped, and a Cave" do
      {s, me, them, []} = ready([], 0)
      {vents, s} = in_graveyard(s, them, "Tundra")
      {deeps, s} = give(s, me, "Echoing Deeps")
      s = s |> act!({:play_land, deeps}) |> choosing([{:copy, vents}])
      o = mine_now(s, me, "Tundra")
      assert o.tapped and :cave in Characteristics.subtypes(s, o)
    end

    test "Famished Worldsire devours lands (702.82)" do
      {s, me, _, []} = ready([], 3)
      lands = for o <- s.battlefield, o.card.name == "Plains", do: o.id
      {id, s} = give(s, me, "Famished Worldsire")
      s = s |> act!({:cast, id}) |> pay() |> act!(:pass) |> act!(:pass)
      s = Enum.reduce(Enum.take(lands, 2), s, &act!(&2, {:enter_with, [{:devour, 3, &1}]}))
      s = act!(s, {:enter_with, []})
      worldsire = mine_now(s, me, "Famished Worldsire").id
      assert size(s, worldsire) == {6, 6}
      # The top six cards are Plains.
      s =
        finish(s, fn d ->
          Enum.max_by(d.options, fn
            {:take, ids} -> length(ids)
            _ -> 0
          end)
        end)

      assert length(mine(s, me, "Plains")) == 7
    end

    test "Command Bridge stays for a permanent tapped" do
      {s, me, _, [bear]} = ready(["Grizzly Bears"], 0)
      {bridge, s} = give(s, me, "Command Bridge")
      s = s |> act!({:play_land, bridge}) |> choosing()
      assert mine_now(s, me, "Command Bridge") && State.permanent(s, bear).tapped

      {s, me, _, []} = ready([], 0)
      {bridge, s} = give(s, me, "Command Bridge")
      s = s |> act!({:play_land, bridge}) |> choosing()
      assert mine_now(s, me, "Command Bridge") == nil
    end

    test "Terminal Velocity's creature goes at your end step, and hurts everyone" do
      {s, me, them, []} = ready()
      {_, s} = give(s, me, "Serra Angel")
      {theirs, s} = put(s, them, "Bygone Colossus")
      s = play(s, me, "Terminal Velocity")
      angel = mine_now(s, me, "Serra Angel").id
      assert has?(s, angel, :haste)
      s = to_end(s)
      refute on_battlefield?(s, angel)
      # (Five damage to a 9/9, gone with the turn.)
      assert Enum.any?(s.events, &match?({:damage, _, {:permanent, ^theirs}, 5}, &1))
    end

    test "Xu-Ifit's Skeleton has no abilities, so none that trigger as it enters" do
      {s, me, _, [xu]} = ready(["Xu-Ifit, Osteoharmonist"])
      {card, s} = in_graveyard(s, me, "Nova Hellkite")
      s = s |> act!({:activate, xu, 0}) |> choosing([{:target, {:card, card}}])
      hellkite = mine_now(s, me, "Nova Hellkite")
      refute has?(s, hellkite.id, :flying)
      assert :skeleton in Characteristics.subtypes(s, hellkite)
    end

    test "Terrain Generator puts only a basic land" do
      {s, me, _, [generator]} = ready(["Terrain Generator"])
      {_, s} = give(s, me, "Tundra")
      {_, s} = give(s, me, "Island")
      before = length(mine(s, me, "Island"))
      s = s |> act!({:activate, generator, 1}) |> choosing()
      assert length(mine(s, me, "Island")) == before + 1 and hand(s, me) == ["Tundra"]
    end
  end

  describe "tokens" do
    test "copies made of Devastating Onslaught are gone at the end step" do
      {s, me, _, [bear]} = ready(["Grizzly Bears"])
      s = play(s, me, "Devastating Onslaught", [{:x, 2}, at_permanent(bear)])
      copies = tokens(s, me, :bear)
      assert length(copies) == 2 and Enum.all?(copies, &has?(s, &1.id, :haste))
      assert s |> to_end() |> tokens(me, :bear) == []
    end

    test "a legendary copy of Adagia's is one, with the original there" do
      {s, me, _, [world, ring]} = ready(["Adagia, Windswept Bastion", "Sol Ring"])
      s = with_counters(s, world, :charge, 12)
      s = s |> act!({:activate, world, 2}) |> choosing([at_permanent(ring)])
      [_, copy] = mine(s, me, "Sol Ring")
      assert :legendary in Characteristics.supertypes(s, copy)
    end

    test "Kav Landseeker's Lander is sacrificed at the end of your next turn, not this one's" do
      {s, me, _, []} = ready()
      s = play(s, me, "Kav Landseeker")
      s = to_end(s)
      assert length(tokens(s, me, :lander)) == 1
      s = next_turn(s, me)
      assert length(tokens(s, me, :lander)) == 1
      s = to_end(s)
      assert tokens(s, me, :lander) == [] and mine_now(s, me, "Kav Landseeker")
    end

    test "Kavaron Harrier's Robot is there for the combat, if paid for" do
      for {answer, damage} <- [yes: 4, no: 2] do
        {s, me, them, [harrier]} = ready(["Kavaron Harrier"])
        s = s |> pass_until(at(s.turn, :declare_attackers)) |> attack([harrier])
        s = onward(s, &(&1.step == :main2), [answer])
        assert life(s, them) == 20 - damage and tokens(s, me, :robot) == []
        assert on_battlefield?(s, harrier)
      end
    end

    test "Divert Disaster's caster has a Lander if it was paid for" do
      for {n, spell?, landers} <- [{1, true, 1}, {0, false, 0}] do
        {s, me, them, []} = ready()
        s = pass_until(s, at(2, :main1))
        s = s |> lands(them, "Forest", 2) |> rich(them, n)
        {bears, s} = give(s, them, "Grizzly Bears")
        {divert, s} = give(s, me, "Divert Disaster")
        s = s |> act!({:cast, bears}) |> pay() |> act!(:pass)
        s = s |> act!({:cast, divert}) |> choosing()
        assert mine(s, them, "Grizzly Bears") != [] == spell?
        assert length(tokens(s, me, :lander)) == landers
      end
    end
  end

  describe "exile" do
    test "Pinnacle Starcage holds the small ones, and turns them into Robots" do
      {s, me, them, [ring, angel]} = ready(["Sol Ring", "Serra Angel"], 6)
      {bear, s} = put(s, them, "Grizzly Bears")
      s = play(s, me, "Pinnacle Starcage")
      refute on_battlefield?(s, ring) or on_battlefield?(s, bear)
      assert on_battlefield?(s, angel)
      cage = mine_now(s, me, "Pinnacle Starcage").id
      s = s |> act!({:activate, cage, 0}) |> choosing()
      assert length(tokens(s, me, :robot)) == 2
      assert "Grizzly Bears" in graveyard(s, them) and "Sol Ring" in graveyard(s, me)
    end

    test "Endless Sands gives back every creature it took" do
      {s, me, _, [sands, bear]} = ready(["Endless Sands", "Grizzly Bears"])
      s = s |> act!({:activate, sands, 1}) |> choosing([at_permanent(bear)])
      assert mine(s, me, "Grizzly Bears") == []
      s = next_turn(s, me)
      s = s |> act!({:activate, sands, 2}) |> choosing()
      assert mine_now(s, me, "Grizzly Bears") && mine(s, me, "Endless Sands") == []
    end

    test "Sothera takes theirs for each of yours, and gives you one in the end" do
      {s, me, them, [_, bear]} = ready(["Sothera, the Supervoid", "Grizzly Bears"])
      {angel, s} = put(s, them, "Serra Angel")
      s = play(s, me, "Murder", [at_permanent(bear)])
      refute on_battlefield?(s, angel)
      s = to_end(s)
      assert mine(s, me, "Sothera, the Supervoid") == []
      assert size(s, mine_now(s, me, "Serra Angel").id) == {6, 6}
    end

    test "Possibility Technician's card is played only with a Kavu" do
      {s, me, _, []} = ready()
      {card, s} = on_top(s, me, "Opt")
      s = play(s, me, "Possibility Technician")
      assert "Opt" in exiled(s, me)
      [%{id: id}] = State.player(s, me).exile
      assert Enum.any?(options(s), &match?({:cast_with, ^id, _}, &1))
      s = play(s, me, "Murder", [at_permanent(mine_now(s, me, "Possibility Technician").id)])
      refute Enum.any?(options(s), &match?({:cast_with, ^id, _}, &1))
      assert card
    end

    test "Roving Actuator casts a copy of what it exiles" do
      {s, me, them, []} = ready()
      {bolt, s} = in_graveyard(s, me, "Lightning Bolt")
      s = play(s, me, "Roving Actuator")
      # Nothing has left and nothing was warped.
      assert life(s, them) == 20
      s = warp(s, me, "Red Tiger Mechan")
      wanted = [{:target, {:card, bolt}}, at_player(them)]
      s = play(s, me, "Roving Actuator", wanted)
      assert life(s, them) == 17 and "Lightning Bolt" in exiled(s, me)
    end
  end

  describe "damage and destruction" do
    test "Cut Propulsion hits a flier for twice its power" do
      {s, me, them, [colossus]} = ready(["Bygone Colossus"])
      {drake, s} = put(s, them, "Nebula Dragon")
      {bear, s} = put(s, them, "Tapestry Warden")
      s = play(s, me, "Cut Propulsion", [at_permanent(bear)])
      assert State.permanent(s, bear).damage == 3
      s = play(s, me, "Cut Propulsion", [at_permanent(drake)])
      refute on_battlefield?(s, drake)
      assert colossus
    end

    test "Faller's Faithful pays for an unhurt creature" do
      for {hurt?, cards} <- [{true, 0}, {false, 2}] do
        {s, me, them, []} = ready()
        {angel, s} = put(s, them, "Serra Angel")
        s = if hurt?, do: play(s, me, "Shock", [at_permanent(angel)]), else: s
        before = length(hand(s, them))
        s = play(s, me, "Faller's Faithful", [at_permanent(angel)])
        refute on_battlefield?(s, angel)
        assert length(hand(s, them)) - before == cards
      end

      # No target, no cards.
      {s, me, them, []} = ready()
      {_, s} = put(s, them, "Serra Angel")
      before = length(hand(s, them))
      s = play(s, me, "Faller's Faithful", [:no_target])
      assert length(hand(s, them)) == before
    end

    test "Invasive Maneuvers deals 5 with a Spacecraft" do
      for {names, damage} <- [{[], 3}, {["Wurmwall Sweeper"], 5}] do
        {s, me, them, _} = ready(names)
        {colossus, s} = put(s, them, "Bygone Colossus")
        s = play(s, me, "Invasive Maneuvers", [at_permanent(colossus)])
        assert State.permanent(s, colossus).damage == damage
      end
    end

    test "Lithobraking hurts only for an artifact sacrificed" do
      for {answer, alive?} <- [yes: false, no: true] do
        {s, me, _, [bear]} = ready(["Grizzly Bears"])
        s = play(s, me, "Lithobraking", [answer])
        assert on_battlefield?(s, bear) == alive?
      end
    end

    test "Zero Point Ballad for six gives back one it destroyed" do
      {s, me, them, []} = ready()
      {_, s} = put(s, them, "Serra Angel")
      {old, s} = in_graveyard(s, me, "Bygone Colossus")
      s = play(s, me, "Zero Point Ballad", [{:x, 6}])
      assert mine_now(s, me, "Serra Angel") && life(s, me) == 14
      assert in_yard(s, me, "Bygone Colossus") == old
    end

    test "Syr Vondam dies strong and takes one along" do
      for {n, alive?} <- [{2, false}, {1, true}] do
        {s, me, them, [vondam]} = ready(["Syr Vondam, Sunstar Exemplar"])
        {angel, s} = put(s, them, "Serra Angel")
        s = with_counters(s, vondam, :p1p1, n)
        s = play(s, me, "Murder", [at_permanent(vondam), at_permanent(angel)])
        refute on_battlefield?(s, vondam)
        assert on_battlefield?(s, angel) == alive?
      end

      {s, me, _, [vondam, bear]} = ready(["Syr Vondam, Sunstar Exemplar", "Grizzly Bears"])
      s = play(s, me, "Gravkill", [at_permanent(bear)])
      assert counters(s, vondam, :p1p1) == 1 and life(s, me) == 21
    end

    test "Singularity Rupture mills whom it targets" do
      {s, me, them, _} = ready(["Grizzly Bears"])
      n = length(State.player(s, them).library)
      s = play(s, me, "Singularity Rupture", [at_player(them), :no_target])
      assert mine(s, me, "Grizzly Bears") == []
      assert length(State.player(s, them).library) == n - div(n, 2)
      assert length(State.player(s, me).library) > n - 5
    end

    test "Decode Transmissions draws two either way" do
      for {void?, mine, theirs} <- [{false, 18, 20}, {true, 20, 18}] do
        {s, me, them, []} = ready()
        s = if void?, do: warp(s, me, "Red Tiger Mechan"), else: s
        before = length(hand(s, me))
        s = play(s, me, "Decode Transmissions")
        assert length(hand(s, me)) == before + 2
        assert {life(s, me), life(s, them)} == {mine, theirs}
      end
    end
  end

  describe "combat" do
    test "Contested War Zone goes to whose creature hits you" do
      {s, me, them, [zone]} = ready(["Contested War Zone"])
      {bear, s} = put(s, them, "Grizzly Bears")
      s = s |> pass_until(at(2, :declare_attackers)) |> attack([bear])
      s = onward(s, &(&1.step == :main2))
      assert State.permanent(s, zone).controller == them and life(s, me) == 18
    end

    test "Skystinger grows only against a flier" do
      for {name, size} <- [{"Wind Drake", {8, 3}}, {"Grizzly Bears", {3, 3}}] do
        {s, _, them, [stinger]} = ready(["Skystinger"])
        {attacker, s} = put(s, them, name)
        s = s |> pass_until(at(2, :declare_attackers)) |> attack([attacker])
        s = s |> block([{stinger, attacker}]) |> resolve()
        assert size(s, stinger) == size
      end
    end

    test "Chorale of the Void brings one of theirs to the attack, and leaves without void" do
      {s, me, them, [bear]} = ready(["Grizzly Bears"])
      {_, s} = put(s, me, "Chorale of the Void", attached_to: bear)
      {angel, s} = in_graveyard(s, them, "Serra Angel")
      s = hit(s, bear, [{:target, {:card, angel}}])
      assert life(s, them) == 14 and mine_now(s, me, "Serra Angel")
      s = to_end(s)
      assert mine(s, me, "Chorale of the Void") == []
    end

    test "Entropic Battlecruiser hurts who can't discard" do
      {s, _, them, [ship]} = ready(["Entropic Battlecruiser"])
      s = with_counters(s, ship, :charge, 8)
      s = State.update_player(s, them, &%{&1 | hand: []})
      s = hit(s, ship)
      # 3 for no card, 3 of combat damage.
      assert life(s, them) == 14
    end
  end

  describe "the rest" do
    test "Deafening Silence lets X be chosen for the one spell" do
      {s, me, _, [_]} = ready(["Deafening Silence"])
      {bear, s} = put(s, me, "Grizzly Bears")
      s = play(s, me, "Zero Point Ballad", [{:x, 2}])
      refute on_battlefield?(s, bear)
      assert life(s, me) == 18
    end

    test "Deafening Silence allows each player one noncreature spell a turn" do
      {s, me, _, [_]} = ready(["Deafening Silence"])
      {opt, s} = give(s, me, "Opt")
      {shock, s} = give(s, me, "Shock")
      {bear, s} = give(s, me, "Grizzly Bears")
      s = s |> act!({:cast, opt}) |> choosing()
      assert {:cast, bear} in options(s) and {:cast, shock} not in options(s)
      s = next_turn(s, me)
      assert {:cast, shock} in options(s)
    end

    test "Haliya draws for three life gained" do
      for {gained, cards} <- [{2, 0}, {3, 1}] do
        {s, me, _, [_]} = ready(["Haliya, Guided by Light"])
        s = Doppelgang.Events.apply(s, {:gain_life, me, gained})
        before = length(hand(s, me))
        s = to_end(s)
        assert length(hand(s, me)) == before + cards
      end
    end

    test "Mightform Harmonizer doubles a creature's power for each land" do
      {s, me, _, [_, bear]} = ready(["Mightform Harmonizer", "Grizzly Bears"])
      {plains, s} = give(s, me, "Plains")
      s = s |> act!({:play_land, plains}) |> choosing([at_permanent(bear)])
      assert size(s, bear) == {4, 2}
    end

    test "Mutinous Massacre leaves the others to you for the turn" do
      {s, me, them, []} = ready()
      {bear, s} = put(s, them, "Grizzly Bears")
      {angel, s} = put(s, them, "Serra Angel")
      s = play(s, me, "Mutinous Massacre", [{:choose, :even}, {:kind, :even}])
      refute on_battlefield?(s, bear)
      assert State.permanent(s, angel).controller == me and has?(s, angel, :haste)
    end

    test "Nesting Grounds moves a counter" do
      {s, _, them, [grounds, mine]} = ready(["Nesting Grounds", "Grizzly Bears"])
      {theirs, s} = put(s, them, "Grizzly Bears")
      s = with_counters(s, mine, :m1m1, 1)

      s =
        s |> act!({:activate, grounds, 1}) |> choosing([at_permanent(mine), at_permanent(theirs)])

      assert size(s, mine) == {2, 2} and size(s, theirs) == {1, 1}
    end

    test "Monoist Circuit-Feeder gives and takes as many as your artifacts" do
      {s, me, them, [bear, _]} = ready(["Grizzly Bears", "Sol Ring"])
      {angel, s} = put(s, them, "Serra Angel")
      s = play(s, me, "Monoist Circuit-Feeder", [at_permanent(bear), at_permanent(angel)])
      assert size(s, bear) == {4, 2} and size(s, angel) == {4, 2}
    end

    test "Ragost makes Food of every artifact" do
      {s, me, _, [_, ring]} = ready(["Ragost, Deft Gastronaut", "Sol Ring"])
      assert :food in Characteristics.subtypes(s, State.permanent(s, ring))
      s = s |> act!({:activate, ring, 1}) |> choosing()
      assert life(s, me) == 23
    end

    test "Burgeoning puts a land for each of theirs" do
      {s, me, them, [_]} = ready(["Burgeoning"])
      s = pass_until(s, at(2, :main1))
      {_, s} = give(s, me, "Tundra")
      {plains, s} = give(s, them, "Plains")
      s = s |> act!({:play_land, plains}) |> choosing()
      assert mine_now(s, me, "Tundra")
    end

    test "Consult the Star Charts takes two when it's kicked" do
      for {way, n} <- [no_kick: 1, kick: 2] do
        {s, me, _, []} = ready()
        {id, s} = give(s, me, "Consult the Star Charts")
        before = length(hand(s, me)) - 1
        s = s |> act!({:cast, id}) |> choosing([way])
        assert length(hand(s, me)) - before == n
      end
    end

    test "Wandering Fumarole switches its own power and toughness" do
      {s, _, _, [land]} = ready(["Wandering Fumarole"])
      s = s |> act!({:activate, land, 2}) |> choosing()
      assert size(s, land) == {1, 4}
      switch = List.last(for {:activate, ^land, i} <- options(s), do: i)
      s = s |> act!({:activate, land, switch}) |> choosing()
      assert size(s, land) == {4, 1}
    end

    test "Codecracker Hound, Hymn of the Faller and Sunstar Expansionist" do
      {s, me, them, []} = ready([], 6)
      before = length(hand(s, me))
      s = play(s, me, "Codecracker Hound")
      assert length(hand(s, me)) == before + 1 and length(graveyard(s, me)) == 1
      s = play(s, me, "Hymn of the Faller")
      assert length(hand(s, me)) == before + 2 and life(s, me) == 19
      s = play(s, me, "Sunstar Expansionist")
      assert tokens(s, me, :lander) == []
      s = lands(s, them, "Plains", 40)
      s = play(s, me, "Sunstar Expansionist")
      assert length(tokens(s, me, :lander)) == 1
    end
  end
end
