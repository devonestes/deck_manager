defmodule Doppelgang.SetDskTest do
  @moduledoc "Duskmourn: House of Horror: the rules its cards brought, played out."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table
  import Doppelgang.SetPlay

  alias Doppelgang.{Characteristics, State, View}

  defp types(s, id), do: Characteristics.types(s, State.permanent(s, id))

  # Casts the second half of a Room (its door unlocked, the first locked).
  defp second_half(s, me, name, wanted \\ []) do
    {id, s} = give(s, me, name)
    s |> act!({:cast_with, id, :split}) |> choosing(wanted)
  end

  defp unlock(s, id, name, wanted \\ []),
    do: s |> act!({:unlock_door, id, name}) |> choosing(wanted)

  # The creature cards `names` face down under `me`'s control: the first of two manifested.
  defp manifest(s, me, name) do
    {_, s} = on_top(s, me, "Forest")
    {id, s} = on_top(s, me, name)
    s = play(s, me, "Manifest Dread", [{:manifest, id}])
    {Enum.find(s.battlefield, & &1.card.face_down).id, s}
  end

  describe "Rooms (709.5)" do
    test "eerie sees an enchantment enter and a Room fully unlocked" do
      {s, me, them, [_, tracker]} = ready(["Balemurk Leech", "Gremlin Tamer"])
      s = play(s, me, "Grand Entryway")
      room = mine_now(s, me, "Grand Entryway").id
      # The Glimmer the Entryway makes is an enchantment, too.
      assert life(s, them) == 18 and length(tokens(s, me, :gremlin)) == 2
      s = unlock(s, room, "Elegant Rotunda")
      assert life(s, them) == 17 and length(tokens(s, me, :gremlin)) == 3
      assert on_battlefield?(s, tracker)
    end

    test "a door is unlocked for less, and by an ability" do
      {s, me, _, [_]} = ready(["Inquisitive Glimmer"], 0)
      s = rich(s, me, 1)
      s = play(s, me, "Bottomless Pool", [:no_target])
      room = mine_now(s, me, "Bottomless Pool").id
      # Locker Room costs {4}{U}, one less.
      s =
        Enum.reduce(for(o <- s.battlefield, :land in o.card.types, do: o.id), s, &tapped(&2, &1))

      s = State.update_player(s, me, &%{&1 | mana: %{U: 4}})
      assert {:unlock_door, room, "Locker Room"} in options(s)
      s = State.update_player(s, me, &%{&1 | mana: %{U: 3}})
      refute {:unlock_door, room, "Locker Room"} in options(s)

      s = play(rich(s, me, 3), me, "Ghostly Dancers")

      assert State.permanent(s, room).card.doors |> Enum.sort() == [
               "Bottomless Pool",
               "Locker Room"
             ]

      # The Dancers' own eerie: that Room is fully unlocked.
      assert [_] = tokens(s, me, :spirit)
    end

    test "Keys to the House lock a door or unlock one" do
      {s, me, _, [keys]} = ready(["Keys to the House"])
      s = play(s, me, "Bottomless Pool", [:no_target])
      room = mine_now(s, me, "Bottomless Pool").id

      s =
        s
        |> act!({:activate, keys, 1})
        |> choosing([at_permanent(room), {:choose, {:lock, "Bottomless Pool"}}])

      assert State.permanent(s, room).card.doors == []
    end

    test "unlocked doors are counted, and eight different names win" do
      {s, me, _, [soulrager]} = ready(["Rampaging Soulrager"], 12)
      s = play(s, me, "Bottomless Pool", [:no_target])
      assert size(s, soulrager) == {1, 4}
      s = unlock(s, mine_now(s, me, "Bottomless Pool").id, "Locker Room")
      assert size(s, soulrager) == {4, 4}

      s = second_half(s, me, "Smoky Lounge")
      assert [spirit] = tokens(s, me, :spirit)
      assert size(s, spirit.id) == {3, 3}

      s = second_half(s, me, "Central Elevator")
      s = rich(s, me, 8)
      s = play(s, me, "Grand Entryway")
      s = play(s, me, "Meat Locker", [:no_target])
      s = unlock(s, mine_now(s, me, "Smoky Lounge").id, "Smoky Lounge")
      s = unlock(s, mine_now(s, me, "Grand Entryway").id, "Elegant Rotunda")

      s =
        onward(
          s,
          &(&1.result != nil or (&1.turn > s.turn and &1.active == me and &1.step == :draw))
        )

      # Eight: Pool, Locker Room, Misty Salon, Smoky Lounge, Promising Stairs, Entryway, Rotunda,
      # Meat Locker.
      assert s.result.winner == me
    end

    test "Smoky Lounge's mana unlocks doors but casts nothing else" do
      {s, me, _, []} = ready([], 0)
      s = State.update_player(s, me, &%{&1 | mana: %{R: 3}})
      s = play(s, me, "Smoky Lounge")
      lounge = mine_now(s, me, "Smoky Lounge").id
      {bolt, s} = give(s, me, "Lightning Bolt")
      s = State.update_player(s, me, &%{&1 | mana: %{R: 3}})
      s = play(s, me, "Painter's Studio")
      pool = mine_now(s, me, "Painter's Studio").id
      s = next_turn(s, me)
      assert Enum.sum(Map.values(State.player(s, me).mana)) == 2
      refute {:cast, bolt} in options(s)
      assert {:unlock_door, pool, "Defaced Gallery"} in options(s)
      refute {:unlock_door, lounge, "Misty Salon"} in options(s)
      s = unlock(s, pool, "Defaced Gallery")
      assert State.permanent(s, pool).card.doors == ["Defaced Gallery", "Painter's Studio"]
    end

    test "Porcelain Gallery makes creatures as large as there are of them" do
      {s, me, _, [lions, wurm]} = ready(["Savannah Lions", "Balustrade Wurm"])
      s = second_half(s, me, "Dollmaker's Shop")
      assert size(s, lions) == {2, 2} and size(s, wurm) == {2, 2}
      {_, s} = put(s, me, "Grizzly Bears")
      assert size(s, wurm) == {3, 3}
    end

    test "Prop Room untaps creatures in the other player's untap step" do
      {s, me, them, [lions]} = ready(["Savannah Lions"])
      s = second_half(s, me, "Dazzling Theater")
      s = tapped(s, lions)
      s = next_turn(s, them)
      refute State.permanent(s, lions).tapped
    end

    test "Warped Space casts one spell from exile each turn for {0}" do
      {s, me, _, []} = ready([])
      s = second_half(s, me, "Charred Foyer")
      {_, s} = on_top(s, me, "Balustrade Wurm")
      {_, s} = on_top(s, me, "Colossal Dreadmaw")
      s = play(s, me, "Painter's Studio")
      s = State.update_player(s, me, &%{&1 | mana: %{}})
      ways = for {:cast_with, _, {_, {:cast_for, _, _, _}}} = way <- options(s), do: way
      assert length(ways) == 2
      s = s |> act!(hd(ways)) |> choosing()
      assert Enum.any?(s.battlefield, &(&1.card.name in ["Balustrade Wurm", "Colossal Dreadmaw"]))
      refute Enum.any?(options(s), &match?({:cast_with, _, {_, {:cast_for, _, _, _}}}, &1))
    end

    test "Forgotten Cellar has spells cast from the graveyard, and exiled after" do
      {s, me, them, []} = ready([])
      {bolt, s} = in_graveyard(s, me, "Lightning Bolt")
      {land, s} = in_graveyard(s, me, "Forest")
      s = second_half(s, me, "Walk-In Closet")
      assert {:cast_with, bolt, :permitted} in options(s)
      refute {:play_graveyard_land, land} in options(s)
      s = s |> act!({:cast_with, bolt, :permitted}) |> choosing([at_player(them)])
      assert life(s, them) == 17 and "Lightning Bolt" in exiled(s, me)
    end
  end

  describe "manifest dread (701.62) and face-down permanents (708)" do
    test "what's manifested is that creature, the other card another's to take" do
      {s, me, _, [_]} = ready(["Paranormal Analyst"])
      {_, s} = on_top(s, me, "Forest")
      {_, s} = on_top(s, me, "Serra Angel")
      s = play(s, me, "Conductive Machete", [{:manifest, hd(State.player(s, me).library).id}])
      machete = mine_now(s, me, "Conductive Machete")
      face_down = Enum.find(s.battlefield, & &1.card.face_down)
      assert machete.attached_to == face_down.id
      assert size(s, face_down.id) == {4, 3}
      # The Analyst takes the card put into the graveyard.
      assert "Forest" in hand(s, me) and graveyard(s, me) == []
    end

    test "turned face up by an ability, only a creature card" do
      {s, me, _, [shrieker, _]} = ready(["Hauntwoods Shrieker", "Growing Dread"])
      {down, s} = manifest(s, me, "Serra Angel")
      s = s |> act!({:activate, shrieker, 0}) |> choosing([at_permanent(down)])
      # Growing Dread puts a counter on what's turned face up.
      assert State.permanent(s, down).card.name == "Serra Angel"
      assert size(s, down) == {5, 5}

      {s, me, _, [shrieker]} = ready(["Hauntwoods Shrieker"])
      {down, s} = manifest(s, me, "Lightning Bolt")
      s = s |> act!({:activate, shrieker, 0}) |> choosing([at_permanent(down)])
      assert State.permanent(s, down).card.face_down
    end

    test "a face-down permanent entering, and turned face up, is seen" do
      {s, me, _, [inspector, _]} = ready(["Cryptid Inspector", "Threats Around Every Corner"])
      {down, s} = manifest(s, me, "Serra Angel")
      assert counters(s, inspector, :p1p1) == 1
      # Threats: a basic land for the face-down permanent.
      assert Enum.any?(
               s.battlefield,
               &(&1.controller == me and :land in &1.card.types and &1.tapped)
             )

      s = s |> act!({:turn_face_up, down}) |> choosing()
      assert counters(s, inspector, :p1p1) == 2
    end

    test "Oblivious Bookworm needn't discard after a face-down permanent" do
      for {manifest?, cards} <- [{true, 2}, {false, 1}] do
        {s, me, _, [_]} = ready(["Oblivious Bookworm"])
        {_, s} = give(s, me, "Forest")
        s = if manifest?, do: elem(manifest(s, me, "Serra Angel"), 1), else: s
        s = onward(s, &(&1.step == :cleanup or &1.turn > s.turn))
        assert length(hand(s, me)) == cards
      end
    end

    test "mana only for turning permanents face up" do
      {s, me, _, [zealot]} = ready(["Overgrown Zealot"], 3)
      {down, s} = manifest(s, me, "Grizzly Bears")
      s = State.update_player(s, me, &%{&1 | mana: %{}})
      s = State.update_permanent(s, zealot, &%{&1 | summoning_sick: false})
      # {1}{G}: two green mana of the second ability pay for it.
      assert {:turn_face_up, down} in options(s)
      s = s |> act!({:turn_face_up, down}) |> choosing()
      assert State.permanent(s, down).card.name == "Grizzly Bears"
    end

    test "its controller, or the exiled card's owner, manifests dread" do
      {s, me, them, []} = ready([])
      {lions, s} = put(s, them, "Savannah Lions")
      s = play(s, me, "Unwanted Remake", [at_permanent(lions)])
      assert [%{controller: ^them}] = Enum.filter(s.battlefield, & &1.card.face_down)

      {s, me, them, []} = ready([], 5)
      {lions, s} = put(s, them, "Savannah Lions")
      s = play(s, me, "Unidentified Hovership", [at_permanent(lions)])
      ship = mine_now(s, me, "Unidentified Hovership").id
      s = play(s, me, "Disenchant", [at_permanent(ship)])
      assert [%{controller: ^them}] = Enum.filter(s.battlefield, & &1.card.face_down)
    end

    test "as many as X, each with X counters" do
      {s, me, _, []} = ready([], 5)
      {id, s} = give(s, me, "Valgavoth's Onslaught")
      s = s |> act!({:cast, id}) |> choosing([{:x, 2}])
      down = Enum.filter(s.battlefield, & &1.card.face_down)
      assert length(down) == 2 and Enum.all?(down, &(counters(s, &1.id, :p1p1) == 2))
    end

    test "Found Footage shows what's face down, and only to its controller" do
      {s, me, them, []} = ready([])
      {down, s} = manifest(s, me, "Serra Angel")

      seen = fn s, p ->
        Enum.find(View.for_player(s, p).battlefield, &(&1.id == down)).card.original
      end

      assert seen.(s, them) == nil and seen.(s, me).name == "Serra Angel"
      {_, s} = put(s, them, "Found Footage")
      assert seen.(s, them).name == "Serra Angel"
    end
  end

  describe "triggers" do
    test "only once, ever" do
      {s, me, _, [cheerleader]} = ready(["Acrobatic Cheerleader"])
      s = s |> tapped(cheerleader) |> onward(&(&1.step == :end))
      assert counters(s, cheerleader, :flying) == 1
      s = next_turn(s, me)
      s = s |> tapped(cheerleader) |> onward(&(&1.step == :end))
      assert counters(s, cheerleader, :flying) == 1
    end

    test "Leyline of Resonance copies what targets one creature of yours and nothing else" do
      {s, me, them, [_, lions]} = ready(["Leyline of Resonance", "Savannah Lions"])
      s = play(s, me, "Giant Growth", [at_permanent(lions)])
      assert size(s, lions) == {8, 7}
      s = play(s, me, "Lightning Bolt", [at_player(them)])
      assert life(s, them) == 17
    end

    test "sacrificed, Disturbing Mirth manifests dread" do
      {s, me, _, [mirth, fungus]} = ready(["Disturbing Mirth", "Diversion Specialist"])
      s = s |> act!({:activate, fungus, 0}) |> choosing([{:sacrifice, mirth}])
      assert Enum.any?(s.battlefield, & &1.card.face_down)
      assert me
    end

    test "Hedge Shredder puts milled lands onto the battlefield tapped" do
      {s, me, _, [_]} = ready(["Hedge Shredder"])
      for_top = ["Forest", "Lightning Bolt", "Swamp"]
      s = Enum.reduce(for_top, s, &elem(on_top(&2, me, &1), 1))
      s = play(s, me, "Say Its Name", [:no])

      lands =
        for o <- s.battlefield, o.controller == me, o.card.name in ["Forest", "Swamp"], do: o

      assert Enum.count(lands, & &1.tapped) >= 2
      assert "Lightning Bolt" in graveyard(s, me)
      refute "Forest" in graveyard(s, me)
    end

    test "Victor's ability counts its times whichever event it is" do
      {s, me, them, [_]} = ready(["Victor, Valgavoth's Seneschal"])
      {_, s} = give(s, them, "Opt")
      s = play(s, me, "Bottomless Pool", [:no_target])
      assert hand(s, them) == ["Opt"]
      s = unlock(s, mine_now(s, me, "Bottomless Pool").id, "Locker Room")
      assert hand(s, them) == []
    end

    test "an Aura on a player sees what's done to them" do
      {s, me, them, []} = ready([], 5)
      s = play(s, me, "Grievous Wound", [at_player(them)])
      s = play(s, me, "Lightning Bolt", [at_player(them)])
      # 17, and half of it lost, rounded up.
      assert life(s, them) == 8
      s = play(s, me, "Lightning Bolt", [at_player(me)])
      assert life(s, me) == 17
      s = Doppelgang.Events.apply(s, {:gain_life, them, 5})
      assert life(s, them) == 8
    end

    test "Maddening Hex rolls for the enchanted player's noncreature spells" do
      {s, me, them, []} = ready([])
      s = play(s, me, "Maddening Hex", [at_player(them)])
      s = play(s, me, "Opt")
      assert life(s, them) == 20
      s = next_turn(s, them)
      s = rich(s, them)
      s = play(s, them, "Opt")
      assert life(s, them) in 14..19
    end

    test "a creature's cards are paid for or taken" do
      {s, me, them, [_, bear]} = ready(["Meathook Massacre II", "Grizzly Bears"], 5)
      {lions, s} = put(s, them, "Savannah Lions")
      s = play(s, me, "Murder", [at_permanent(bear)])
      assert life(s, me) == 17
      assert counters(s, mine_now(s, me, "Grizzly Bears").id, :finality) == 1
      s = play(s, me, "Murder", [at_permanent(lions), :no])
      assert mine_now(s, me, "Savannah Lions") != nil
    end

    test "Meathook Massacre II has each player sacrifice X" do
      {s, me, them, [_]} = ready(["Grizzly Bears"], 4)
      {_, s} = put_all(s, them, ["Savannah Lions", "Grizzly Bears"])
      {id, s} = give(s, me, "Meathook Massacre II")
      s = s |> act!({:cast, id}) |> choosing([{:x, 1}, :no])
      assert mine_now(s, me, "Grizzly Bears") == nil
      theirs = for o <- s.battlefield, o.controller == them, :creature in o.card.types, do: o
      assert length(theirs) == 1
    end
  end

  describe "statics" do
    test "a player at 13 life lets the lands enter untapped" do
      {s, me, them, []} = ready([])
      {land, s} = give(s, me, "Etched Cornfield")

      taps = fn s ->
        s |> act!({:play_land, land}) |> mine_now(me, "Etched Cornfield") |> Map.fetch!(:tapped)
      end

      assert taps.(s)
      refute taps.(put_in(s.players[them].life, 13))
      refute taps.(put_in(s.players[me].life, 10))
    end

    test "Nowhere to Run lifts hexproof and ward" do
      {s, me, them, []} = ready([])
      {slippery, s} = put(s, them, "Slippery Bogle")
      {murder, s} = give(s, me, "Murder")
      refute {:cast, murder} in options(s)
      {_, s} = put(s, me, "Nowhere to Run")
      s = s |> act!({:cast, murder}) |> choosing([at_permanent(slippery)])
      refute on_battlefield?(s, slippery)
    end

    test "The Rollercrusher Ride doubles noncombat damage with delirium" do
      {s, me, them, [_]} = ready(["The Rollercrusher Ride"])
      s = play(s, me, "Lightning Bolt", [at_player(them)])
      assert life(s, them) == 17

      s =
        Enum.reduce(
          ["Forest", "Grizzly Bears", "Sol Ring"],
          s,
          &elem(in_graveyard(&2, me, &1), 1)
        )

      s = play(s, me, "Lightning Bolt", [at_player(them)])
      assert life(s, them) == 11
    end

    test "Leyline of Mutation pays {W}{U}{B}{R}{G} for any spell" do
      {s, me, _, [_]} = ready(["Leyline of Mutation"], 0)
      s = State.update_player(s, me, &%{&1 | mana: %{W: 1, U: 1, B: 1, R: 1, G: 1}})
      {id, s} = give(s, me, "Valgavoth's Faithful")
      {demon, s} = give(s, me, "Doomsday Excruciator")
      assert {:cast, id} in options(s)
      refute {:cast, demon} in options(s)
      way = Enum.find(options(s), &match?({:cast_with, ^demon, {:cast_for, _, _, _}}, &1))
      s = s |> act!(way) |> choosing()
      assert mine_now(s, me, "Doomsday Excruciator") != nil
      assert length(State.player(s, me).library) == 6
      # Exiled face down: nobody may look at them.
      assert Enum.all?(State.player(s, me).exile, &(&1.seers == []))
    end

    test "Winter leaves an opponent with a smaller hand" do
      {s, me, them, [_]} = ready(["Winter, Misanthropic Guide"])
      assert State.max_hand_size(s, them) == 7
      yard = ["Forest", "Grizzly Bears", "Sol Ring", "Opt"]
      s = Enum.reduce(yard, s, &elem(in_graveyard(&2, me, &1), 1))
      assert State.max_hand_size(s, them) == 3 and State.max_hand_size(s, me) == 7
    end

    test "Marina Vendrell's Grimoire keeps its player alive while cards last" do
      {s, me, them, [_]} = ready(["Marina Vendrell's Grimoire"], 8)
      {_, s} = give(s, me, "Opt")
      {_, s} = give(s, me, "Opt")
      s = put_in(s.players[me].life, 1)
      {_, s} = give(s, me, "Opt")
      s = play(s, me, "Shock", [at_player(me)])
      # Two life lost, two cards discarded: one is left, and so is the game.
      assert life(s, me) == -1 and s.result == nil and hand(s, me) == ["Opt"]
      s = play(s, me, "Shock", [at_player(me)])
      assert s.result.winner == them
    end

    test "Veteran Survivor grows with three cards exiled" do
      {s, me, _, [survivor]} = ready(["Veteran Survivor"])

      s =
        Enum.reduce(1..3, s, fn n, s ->
          {_, s} = in_graveyard(s, me, "Opt")
          assert size(s, survivor) == {2, 1}
          s = s |> tapped(survivor) |> onward(&(&1.step == :end))
          if n < 3, do: next_turn(s, me), else: s
        end)

      assert size(s, survivor) == {5, 4} and has?(s, survivor, :hexproof)
    end

    test "Toby's Beast attacks and blocks only with others" do
      {s, me, _, []} = ready([])
      s = play(s, me, "Toby, Beastie Befriender")
      [beast] = tokens(s, me, :beast)
      s = State.update_permanent(s, beast.id, &%{&1 | summoning_sick: false})
      s = pass_until(s, at(s.turn, :declare_attackers))
      refute {:attack, beast.id} in options(s)

      {s, me, them, [lions, bear]} = ready(["Savannah Lions", "Grizzly Bears"])
      {beast, s} = put(s, them, "Grizzly Bears")
      {other, s} = put(s, them, "Grizzly Bears")

      s =
        State.update_permanent(s, beast, fn o ->
          %{o | card: %{o.card | keywords: [:cant_block_alone]}}
        end)

      s = s |> pass_until(at(s.turn, :declare_attackers)) |> attack([lions, bear])
      s = pass_until(s, &(decision(&1).kind in [:block, :assign_damage] or &1.step == :main2))
      assert decision(s).kind == :block
      refute {:block, beast, bear} in options(s)
      assert {:block, beast, bear} in options(act!(s, {:block, other, lions}))
      assert me
    end
  end

  describe "spells and what they do" do
    test "either cost of the two may be paid for Anthropede" do
      {s, me, them, []} = ready([])
      {room, s} = put(s, them, "Bottomless Pool")
      s = play(s, me, "Anthropede", [:yes, at_permanent(room)])
      refute on_battlefield?(s, room)
    end

    test "the creature you control and the creature an opponent controls" do
      {s, me, them, [bear]} = ready(["Grizzly Bears"])
      {angel, s} = put(s, them, "Serra Angel")
      s = play(s, me, "Beastie Beatdown", [at_permanent(bear), at_permanent(angel)])
      assert State.permanent(s, angel).damage == 2
      yard = ["Forest", "Grizzly Bears", "Sol Ring", "Opt"]
      s = Enum.reduce(yard, s, &elem(in_graveyard(&2, me, &1), 1))
      s = play(s, me, "Beastie Beatdown", [at_permanent(bear), at_permanent(angel)])
      assert size(s, bear) == {4, 4} and not on_battlefield?(s, angel)
    end

    test "Come Back Wrong takes a creature card, not a token" do
      {s, me, them, []} = ready([])
      {angel, s} = put(s, them, "Serra Angel")
      s = play(s, me, "Come Back Wrong", [at_permanent(angel)])
      assert mine_now(s, me, "Serra Angel") != nil
      s = to_end(s)
      assert "Serra Angel" in graveyard(s, them)
    end

    test "Grab the Prize looks at the card discarded for it" do
      for {card, left} <- [{"Forest", 20}, {"Opt", 18}] do
        {s, me, them, []} = ready([])
        {_, s} = give(s, me, card)
        s = play(s, me, "Grab the Prize")
        assert life(s, them) == left and length(hand(s, me)) == 2
      end
    end

    test "one mode, or as many as wanted with delirium" do
      {s, me, them, []} = ready([])
      {id, s} = give(s, me, "Let's Play a Game")
      modes = for {:modes, m} <- options(act!(s, {:cast, id})), do: length(m)
      assert Enum.max(modes) == 1
      yard = ["Forest", "Grizzly Bears", "Sol Ring", "Opt"]
      s = Enum.reduce(yard, s, &elem(in_graveyard(&2, me, &1), 1))
      s = s |> act!({:cast, id}) |> choosing([{:modes, [0, 1, 2]}])
      assert life(s, them) == 17 and life(s, me) == 23
    end

    test "a creature that convokes for a spell isn't also the one sacrificed for it" do
      {s, me, _, [bear]} = ready(["Grizzly Bears"], 0)
      s = State.update_player(s, me, &%{&1 | mana: %{W: 4}})
      s = play(s, me, "Dazzling Theater")
      s = State.update_player(s, me, &%{&1 | mana: %{B: 6}})
      {demon, s} = give(s, me, "Vile Mutilator")
      # {5}{B}{B} with six mana: without the Bears, or without the Theater, one is wanting.
      refute {:cast, demon} in options(s)
      {other, s} = put(s, me, "Grizzly Bears")
      s = act!(s, {:cast, demon})
      assert Enum.sort(options(s)) == [{:sacrifice, bear}, {:sacrifice, other}]
      s = choosing(s)
      assert mine_now(s, me, "Vile Mutilator") != nil
    end

    test "Undead Sprinter comes back when another kind of creature died" do
      {s, me, _, [bear]} = ready(["Grizzly Bears"])
      {sprinter, s} = in_graveyard(s, me, "Undead Sprinter")
      refute {:cast_with, sprinter, :from_graveyard} in options(s)
      s = play(s, me, "Murder", [at_permanent(bear)])
      s = s |> act!({:cast_with, sprinter, :from_graveyard}) |> choosing()
      assert size(s, mine_now(s, me, "Undead Sprinter").id) == {3, 3}
    end

    test "Ghost Vacuum makes Spirits of the creatures it exiled" do
      {s, me, them, [vacuum]} = ready(["Ghost Vacuum"])
      {angel, s} = in_graveyard(s, them, "Serra Angel")
      s = s |> act!({:activate, vacuum, 0}) |> choosing([{:target, {:card, angel}}])
      assert exiled(s, them) == ["Serra Angel"]
      s = next_turn(s, me)
      s = rich(s, me)
      s = s |> act!({:activate, vacuum, 1}) |> choosing()
      ghost = mine_now(s, me, "Serra Angel").id
      assert size(s, ghost) == {1, 1} and counters(s, ghost, :flying) == 1
      assert :spirit in Characteristics.subtypes(s, State.permanent(s, ghost))
    end

    test "Fear of Abduction gives back what it took" do
      {s, me, them, [bear]} = ready(["Grizzly Bears"])
      {angel, s} = put(s, them, "Serra Angel")
      s = play(s, me, "Fear of Abduction", [{:exile, bear}, at_permanent(angel)])
      refute on_battlefield?(s, angel)
      fear = mine_now(s, me, "Fear of Abduction").id
      s = play(s, me, "Murder", [at_permanent(fear)])
      assert "Serra Angel" in hand(s, them)
      # The one exiled to cast it isn't exiled with it.
      assert exiled(s, me) == ["Grizzly Bears"]
    end

    test "The Jolly Balloon Man's Balloon keeps its colours and types and adds its own" do
      {s, me, _, [man, elves]} = ready(["The Jolly Balloon Man", "Llanowar Elves"])
      s = s |> act!({:activate, man, 0}) |> choosing([at_permanent(elves)])
      balloon = Enum.find(s.battlefield, & &1.token)
      assert Enum.sort(Characteristics.colours(s, balloon)) == [:G, :R]

      assert [:balloon, :druid, :elf] ==
               balloon |> then(&Characteristics.subtypes(s, &1)) |> Enum.sort()

      assert has?(s, balloon.id, :flying) and size(s, balloon.id) == {1, 1}
      s = to_end(s)
      refute Enum.any?(s.battlefield, & &1.token)
      assert me
    end

    test "The Tale of Tamiyo goes on while the cards milled share a type" do
      {s, me, _, []} = ready([])
      top = ["Forest", "Opt", "Forest", "Swamp", "Shock", "Opt", "Island"]
      s = Enum.reduce(Enum.reverse(top), s, &elem(on_top(&2, me, &1), 1))
      s = play(s, me, "The Tale of Tamiyo")
      # Forest and an Opt share nothing: one pass.
      assert length(graveyard(s, me)) == 2 and hand(s, me) == []
      {_, s} = on_top(s, me, "Forest")
      {_, s} = on_top(s, me, "Forest")
      saga = mine_now(s, me, "The Tale of Tamiyo").id
      assert counters(s, saga, :lore) == 1
    end

    test "Trial of Agony is the opponent's choice" do
      {s, me, them, []} = ready([])
      {angel, s} = put(s, them, "Serra Angel")
      {bear, s} = put(s, them, "Grizzly Bears")
      s = play(s, me, "Trial of Agony", [at_permanent(angel), at_permanent(bear), {:choose, 1}])
      refute on_battlefield?(s, bear)
      assert has?(s, angel, :cant_block)
    end

    test "Say Its Name fetches Altanak from wherever it is" do
      {s, me, _, []} = ready([])
      {name, s} = in_graveyard(s, me, "Say Its Name")
      {_, s} = in_graveyard(s, me, "Say Its Name")
      refute Enum.any?(options(s), &match?({:activate_in_graveyard, ^name, _}, &1))
      {_, s} = in_graveyard(s, me, "Say Its Name")
      {_, s} = give(s, me, "Altanak, the Thrice-Called")
      s = s |> act!({:activate_in_graveyard, name, 0}) |> choosing()
      assert mine_now(s, me, "Altanak, the Thrice-Called") != nil
      assert length(exiled(s, me)) == 3
    end

    test "Rip takes cards with different powers only" do
      {s, me, _, [rip]} = ready(["Rip, Spawn Hunter"])
      top = ["Grizzly Bears", "Savannah Lions", "Serra Angel", "Forest"]
      s = Enum.reduce(top, s, &elem(on_top(&2, me, &1), 1))
      s = tapped(s, rip)
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :graveyard_take))
      powers = Map.new(decision(s).context.cards, &{&1.id, &1.card.power})

      for {:take, ids} <- options(s) do
        taken = Enum.map(ids, &powers[&1])
        assert taken == Enum.uniq(taken)
      end

      assert Enum.any?(options(s), &match?({:take, [_, _]}, &1))
    end

    test "Zimone makes Primo of a prime number of lands" do
      for {n, made} <- [{2, 1}, {3, 0}] do
        {s, me, _, [_]} = ready(["Zimone, All-Questioning"], 0)
        s = lands(s, me, "Forest", n)
        {land, s} = give(s, me, "Forest")
        s = s |> act!({:play_land, land}) |> onward(&(&1.turn > s.turn))
        primo = tokens(s, me, :fractal)
        assert length(primo) == made
        for o <- primo, do: assert(size(s, o.id) == {n + 1, n + 1})
      end
    end

    test "Possessed Goat is a black Demon Goat for good" do
      {s, me, _, [goat]} = ready(["Possessed Goat"])
      {_, s} = give(s, me, "Opt")
      s = s |> act!({:activate, goat, 0}) |> choosing()
      s = next_turn(s, me)
      assert size(s, goat) == {4, 4}
      assert Characteristics.colours(s, State.permanent(s, goat)) |> Enum.sort() == [:B, :W]
      assert :creature in types(s, goat)
    end
  end

  describe "costs (601.2h)" do
    test "what's tapped for a cost leaves the mana payable, whichever comes first" do
      {s, me, _, _} = ready([], 0)
      # The one source of {G} is the first of them: it's not among the two that are tapped.
      {forest, s} = put(s, me, "Forest")
      s = Enum.reduce(1..4, s, fn _, s -> s |> put(me, "Island") |> elem(1) end)
      {id, s} = give(s, me, "Fear of Exposure")
      s = act!(s, {:cast, id})
      assert options(s) != [] and {:tap, forest} not in options(s)
      s = choosing(s)
      assert mine_now(s, me, "Fear of Exposure")
    end
  end
end
