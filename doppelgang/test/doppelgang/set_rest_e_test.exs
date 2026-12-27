defmodule Doppelgang.SetRestETest do
  @moduledoc "The last cards of the sets: Avatar and Spider-Man, played out."
  use ExUnit.Case, async: true

  @moduletag timeout: 20_000

  import Doppelgang.Scenario
  import Doppelgang.Table
  import Doppelgang.SetPlay

  alias Doppelgang.{Characteristics, State}

  defp awake(s, id), do: State.update_permanent(s, id, &%{&1 | summoning_sick: false})

  defp kill(s, _me, id),
    do: s |> State.leave_battlefield(State.permanent(s, id), :graveyard) |> elem(1)

  defp their_turn(s, them, wanted \\ []), do: s |> rich(them) |> next_turn(them, wanted)

  defp exile_id(s, p, name),
    do: Enum.find_value(State.player(s, p).exile, &(&1.card.name == name && &1.id))

  describe "Avatar" do
    test "Azula, Cunning Usurper: theirs to cast on my turn" do
      {s, me, them, _} = ready()
      {[_, token], s} = put_all(s, them, ["Serra Angel", "Grizzly Bears"])
      s = State.update_permanent(s, token, &%{&1 | token: true})
      {_, s} = in_graveyard(s, them, "Lightning Bolt")
      {_, s} = in_graveyard(s, them, "Forest")
      s = play(s, me, "Azula, Cunning Usurper", [at_player(them)])
      assert Enum.sort(exiled(s, them)) == ["Lightning Bolt", "Serra Angel"]
      bolt = exile_id(s, them, "Lightning Bolt")
      angel = exile_id(s, them, "Serra Angel")
      s = pass_until(s, at(1, :beginning_of_combat))
      # As though it had flash.
      assert {:cast_with, angel, :exile_permission} in options(s)
      s = s |> act!({:cast_with, bolt, :exile_permission}) |> choosing([at_player(them)])
      assert life(s, them) == 17

      assert graveyard(s, them) == ["Forest", "Lightning Bolt"] or
               "Lightning Bolt" in graveyard(s, them)

      s = their_turn(s, them)
      s = act!(s, :pass)
      refute {:cast_with, angel, :exile_permission} in options(s)
    end

    test "Firebender Ascension: with four counters the attack ability is copied" do
      {s, me, them, _} = ready()
      s = play(s, me, "Firebender Ascension")
      [soldier] = tokens(s, me, :soldier)
      [ascension] = mine(s, me, "Firebender Ascension")
      s = with_counters(s, ascension.id, :quest, 2)
      {[geist], s} = put_all(s, me, ["Aether Chaser"])
      s = s |> awake(soldier.id) |> awake(geist)
      s = State.update_player(s, me, &%{&1 | energy: 4})
      s = s |> pass_until(at(1, :declare_attackers)) |> attack([soldier.id, geist])
      s = onward(s, &(&1.step == :declare_blockers))
      assert counters(s, ascension.id, :quest) == 4
      # One of the two was copied.
      assert (length(tokens(s, me, :servo)) + State.player(s, me).mana[:R]) in [3, 4]
      assert life(s, them) == 20
    end

    test "Hama, the Bloodbender: waterbending for the exiled card" do
      {s, me, them, [stone, bear]} = ready(["Mind Stone", "Grizzly Bears"], 3)
      s = library(s, them, ["Forest", "Divination", "Grizzly Bears", "Island", "Island"])
      s = play(s, me, "Hama, the Bloodbender", [at_player(them)])
      id = mine_now(s, me, "Hama, the Bloodbender").id

      s =
        Enum.reduce(
          s.battlefield,
          s,
          &if(:land in &1.card.types, do: tapped(&2, &1.id), else: &2)
        )

      assert exiled(s, them) == ["Divination"]
      divination = exile_id(s, them, "Divination")
      assert {:cast_with, divination, :may_cast} in options(s)
      s = act!(s, {:cast_with, divination, :may_cast})
      s = choosing(s, [{:convoke, id}, {:convoke, bear}, {:convoke, stone}])
      assert length(hand(s, me)) == 2
      assert Enum.count([id, bear, stone], &State.permanent(s, &1).tapped) == 3
      assert "Divination" in graveyard(s, them)

      # Not without Hama, nor on their turn.
      {s, me, them, _} = ready()
      s = library(s, them, ["Forest", "Shock", "Grizzly Bears", "Island", "Island"])
      s = play(s, me, "Hama, the Bloodbender", [at_player(them)])
      shock = exile_id(s, them, "Shock")
      gone = kill(s, me, mine_now(s, me, "Hama, the Bloodbender").id)
      refute {:cast_with, shock, :may_cast} in options(gone)
      s = s |> their_turn(them) |> act!(:pass)
      refute {:cast_with, shock, :may_cast} in options(s)
    end

    test "Iroh, Grand Lotus: flashback for lessons and others" do
      {s, me, them, _} = ready(["Iroh, Grand Lotus"])
      {bolt, s} = in_graveyard(s, me, "Lightning Bolt")
      {lesson, s} = in_graveyard(s, me, "Secret of Bloodbending")
      [way] = for {:cast_with, ^bolt, _} = o <- options(s), do: o
      s = s |> act!(way) |> choosing([at_player(them)])
      assert life(s, them) == 17
      assert exiled(s, me) == ["Lightning Bolt"]
      assert Enum.any?(options(s), &match?({:cast_with, ^lesson, _}, &1))
      {again, s} = in_graveyard(s, me, "Lightning Bolt")
      s = s |> their_turn(them) |> act!(:pass)
      refute Enum.any?(options(s), &match?({:cast_with, ^again, _}, &1))
    end

    test "Koh, the Face Stealer: the abilities of the last chosen card" do
      {s, me, them, [fanatic]} = ready(["Mogg Fanatic"])
      {[elves], s} = put_all(s, them, ["Llanowar Elves"])
      s = play(s, me, "Koh, the Face Stealer", [at_permanent(elves)])
      koh = mine_now(s, me, "Koh, the Face Stealer").id
      assert exiled(s, them) == ["Llanowar Elves"]
      s = s |> act!({:activate, fanatic, 0}) |> choosing([at_player(them)])
      assert exiled(s, me) == ["Mogg Fanatic"]
      elves = exile_id(s, them, "Llanowar Elves")
      s = s |> awake(koh) |> act!({:activate, koh, 0}) |> choosing([{:choose, elves}])
      assert Characteristics.power(s, State.permanent(s, koh)) == 6
      assert [_, %{kind: :mana}] = Characteristics.abilities(s, State.permanent(s, koh))
      fanatic = exile_id(s, me, "Mogg Fanatic")
      s = s |> act!({:activate, koh, 0}) |> choosing([{:choose, fanatic}])
      assert life(s, me) == 18
      s = s |> act!({:activate, koh, 1}) |> choosing([at_player(them)])
      assert life(s, them) == 18
      assert mine(s, me, "Koh, the Face Stealer") == []
    end

    test "Secret of Bloodbending: their combat, or their whole turn" do
      {s, me, them, _} = ready([], 5)
      {[_], s} = put_all(s, them, ["Serra Angel"])
      s = play(s, me, "Secret of Bloodbending", [:no_waterbend, at_player(them)])
      assert exiled(s, me) == ["Secret of Bloodbending"]
      s = pass_until(s, at(2, :main1))
      assert decision(s).by == nil
      s = pass_until(s, at(2, :beginning_of_combat))
      s = if decision(s).player == me, do: act!(s, :pass), else: s
      assert s.controlled == %{them => {me, :combat}}
      s = pass_until(s, at(2, :main2))
      assert s.controlled == %{}

      {s, me, them, _} = ready([], 5)
      {id, s} = give(s, me, "Secret of Bloodbending")
      s = s |> act!({:cast, id}) |> choosing([{:waterbend, 10}, at_player(them)])
      s = pass_until(s, at(2, :main1))
      assert %{player: ^them, by: ^me} = decision(s)
    end

    test "The Legend of Yangchen: one each, all from my opponents" do
      {s, me, them, [mine]} = ready(["Serra Angel"])
      {[angel, _, giant], s} = put_all(s, them, ["Serra Angel", "Grizzly Bears", "Giant Spider"])
      {id, s} = give(s, me, "The Legend of Yangchen")
      s = s |> act!({:cast, id}) |> asked(:choose_each)
      assert %{player: ^me, options: [{:choose, ^angel}, {:choose, ^giant}, :done]} = decision(s)
      s = act!(s, {:choose, angel})
      assert %{player: ^them} = decision(s)
      s = s |> act!(:done) |> choosing()
      assert exiled(s, them) == ["Serra Angel"]
      assert State.permanent(s, giant) && State.permanent(s, mine)
      s = next_turn(s, me, [at_player(them)])
      # (And the turn's own card.)
      assert length(hand(s, me)) == 4
      s = next_turn(s, me)
      [avatar] = mine(s, me, "Avatar Yangchen")
      assert size(s, avatar.id) == {4, 5}
      s = play(s, me, "Shock", [at_player(them)])
      s = play(s, me, "Shock", [at_permanent(giant), at_player(them)])

      assert exiled(s, them) == ["Serra Angel", "Giant Spider"] or
               "Giant Spider" in exiled(s, them)

      s = their_turn(s, them)
      [giant] = [exile_id(s, them, "Giant Spider")]
      assert {:cast_with, giant, :may_cast} in options(s)
    end

    test "The Rise of Sozin: X of their creatures" do
      {s, me, them, [bear]} = ready(["Grizzly Bears"])
      s = play(s, me, "The Rise of Sozin")
      refute State.permanent(s, bear)
      {_, s} = in_graveyard(s, them, "Shock")
      s = next_turn(s, me, [{:choose, "Shock"}])
      refute "Shock" in graveyard(s, them)
      s = next_turn(s, me)
      [sozin] = mine(s, me, "Fire Lord Sozin")
      assert size(s, sozin.id) == {5, 5}
      {bears, s} = in_graveyard(s, them, "Grizzly Bears")
      {angel, s} = in_graveyard(s, them, "Serra Angel")
      {giant, s} = in_graveyard(s, them, "Giant Spider")
      s = awake(s, sozin.id)

      s =
        s
        |> pass_until(at(s.turn, :declare_attackers))
        |> attack([sozin.id])
        |> asked(:target, [:yes, {:times, 6}])

      assert length(options(s)) == 4
      s = act!(s, {:target, {:card, bears}})
      # Four more: the angel isn't among them.
      assert options(s) == [{:target, {:card, giant}}, :done]
      s = s |> act!({:target, {:card, giant}}) |> choosing()
      assert [_] = mine(s, me, "Giant Spider")
      assert [_] = mine(s, me, "Grizzly Bears")
      assert Enum.any?(State.player(s, them).graveyard, &(&1.id == angel))
    end

    test "Diaochan, Artful Beauty: one of my choice, one of theirs" do
      {s, me, them, [diaochan, bear]} = ready(["Diaochan, Artful Beauty", "Grizzly Bears"])
      {[angel, _], s} = put_all(s, them, ["Serra Angel", "Giant Spider"])
      s = awake(s, diaochan)
      s = act!(s, {:activate, diaochan, 0})
      assert decision(s).player == me
      s = act!(s, at_permanent(angel))
      assert decision(s).player == them
      s = s |> act!(at_permanent(bear)) |> choosing()
      assert {State.permanent(s, angel), State.permanent(s, bear)} == {nil, nil}
      s = next_turn(s, me)
      s = pass_until(s, at(s.turn, :beginning_of_combat))
      assert {:activate, diaochan, 0} in options(s)
      s = s |> pass_until(at(s.turn, :declare_attackers)) |> attack([])
      refute {:activate, diaochan, 0} in options(s)
      s = pass_until(s, at(s.turn, :main2))
      refute {:activate, diaochan, 0} in options(s)
    end

    test "Mirrorwing Dragon: a copy for each other creature of theirs" do
      {s, me, them, [dragon, bear, _angel]} =
        ready(["Mirrorwing Dragon", "Grizzly Bears", "Serra Angel"])

      {[theirs], s} = put_all(s, them, ["Grizzly Bears"])
      s = play(s, me, "Giant Growth", [at_permanent(dragon)])
      assert size(s, dragon) == {7, 8}
      assert size(s, bear) == {5, 5}
      assert size(s, theirs) == {2, 2}
      s = play(s, me, "Giant Growth", [at_permanent(bear)])
      assert {size(s, dragon), size(s, bear)} == {{7, 8}, {8, 8}}
      # Theirs copies for them.
      s = their_turn(s, them)
      s = play(s, them, "Giant Growth", [at_permanent(dragon)])
      assert {size(s, theirs), size(s, bear)} == {{5, 5}, {2, 2}}
    end

    test "Sakashima of a Thousand Faces: a copy that keeps what it says" do
      {s, me, _, [angel]} = ready(["Serra Angel"], 6)
      s = play(s, me, "Sakashima of a Thousand Faces", [{:copy, angel}])
      assert [_, copy] = mine(s, me, "Serra Angel")
      assert has?(s, copy.id, :flying)
      assert State.player_has?(s, me, :no_legend_rule)
      s = play(s, me, "Koh, the Face Stealer", [:no_target])
      s = play(s, me, "Koh, the Face Stealer", [:no_target])
      assert length(mine(s, me, "Koh, the Face Stealer")) == 2
    end
  end

  describe "Spider-Man" do
    test "Behold the Sinister Six!: of different names" do
      {s, me, _, _} = ready()

      s =
        Enum.reduce(
          ["Grizzly Bears", "Grizzly Bears", "Serra Angel", "Giant Spider", "Shock"],
          s,
          &elem(in_graveyard(&2, me, &1), 1)
        )

      s = play(s, me, "Behold the Sinister Six!")
      assert length(for(o <- s.battlefield, :creature in o.card.types, do: o)) == 3
      assert Enum.sort(graveyard(s, me)) == ["Behold the Sinister Six!", "Grizzly Bears", "Shock"]
    end

    test "Black Cat: two of the top nine, for me" do
      {s, me, them, _} = ready([], 2)

      s =
        library(s, them, [
          "Forest",
          "Shock",
          "Serra Angel",
          "Forest",
          "Forest",
          "Forest",
          "Island"
        ])

      ids = for o <- State.player(s, them).library, do: o.id

      s =
        play(s, me, "Black Cat, Cunning Thief", [
          at_player(them),
          {:take, Enum.at(ids, 1)},
          {:take, Enum.at(ids, 0)}
        ])

      assert length(exiled(s, them)) == 2
      assert length(State.player(s, them).library) == 5
      view = Doppelgang.View.for_player(s, them)

      assert Enum.all?(
               view.players[them].exile,
               &(&1.card.name == "Face-down card" or &1.card.face_down)
             )

      assert Enum.any?(options(s), &(elem_of(&1) in [:cast_with, :play_exiled_land]))
    end

    test "Gwenom, Remorseless: cards off the top for life" do
      {s, me, _, [gwenom]} = ready(["Gwenom, Remorseless"], 0)
      s = library(s, me, ["Serra Angel", "Forest", "Shock", "Shock"])
      s = awake(s, gwenom)
      [top | _] = State.player(s, me).library
      refute {:cast_with, top.id, :library_top} in options(s)

      s =
        s
        |> pass_until(at(1, :declare_attackers))
        |> attack([gwenom])
        |> onward(&(&1.step == :main2))

      assert life(s, me) == 24
      s = s |> act!({:cast_with, top.id, :library_top}) |> choosing()
      assert life(s, me) == 19
      [forest | _] = State.player(s, me).library
      view = Doppelgang.View.for_player(s, me)
      assert hd(view.library_top).id == forest.id
      # In a guess at what's hidden it's that very card.
      decks =
        for {p, player} <- s.players, into: %{} do
          on = Enum.filter(s.battlefield, &(&1.owner == p))
          all = player.library ++ player.hand ++ player.graveyard ++ player.exile ++ on
          {p, for(o <- all, do: o.card.name)}
        end

      {guess, _} = Doppelgang.Determinize.sample(view, decks, s.rng)
      assert hd(State.player(guess, me).library).id == forest.id
      s = act!(s, {:play_library_land, forest.id})
      [shock | _] = State.player(s, me).library
      assert {:cast_with, shock.id, :library_top} in options(s)
      s = next_turn(s, me)
      [top | _] = State.player(s, me).library
      refute {:cast_with, top.id, :library_top} in options(s)
    end

    test "Jackal, Genius Geneticist: creature spells of its power" do
      {s, me, _, [jackal]} = ready(["Jackal, Genius Geneticist"])
      s = play(s, me, "Raging Goblin")
      assert length(mine(s, me, "Raging Goblin")) == 2
      assert size(s, jackal) == {2, 2}
      s = play(s, me, "Raging Goblin")
      assert length(mine(s, me, "Raging Goblin")) == 3
      s = play(s, me, "Geist of Saint Thalia")
      token = Enum.find(mine(s, me, "Geist of Saint Thalia"), & &1.token)
      assert token.card.supertypes == []
      assert counters(s, jackal, :p1p1) == 2
    end

    test "Kraven the Hunter: their greatest creature" do
      {s, me, them, [kraven]} = ready(["Kraven the Hunter"], 6)

      {[lions, angel, serra], s} =
        put_all(s, them, ["Savannah Lions", "Serra Angel", "Serra Angel"])

      s = play(s, me, "Shock", [at_permanent(lions)])
      assert counters(s, kraven, :p1p1) == 0
      s = play(s, me, "Murder", [at_permanent(angel)])
      assert counters(s, kraven, :p1p1) == 1
      assert length(hand(s, me)) == 1
      s = play(s, me, "Murder", [at_permanent(serra)])
      assert counters(s, kraven, :p1p1) == 2
    end

    test "Maximum Carnage: everything attacks till my next turn" do
      {s, me, them, _} = ready()
      {[bear], s} = put_all(s, them, ["Grizzly Bears"])
      s = play(s, me, "Maximum Carnage")
      s = pass_until(s, &(&1.turn == 2 and &1.step == :declare_attackers))
      assert {:declare_attackers, ^them, [^bear]} = s.pending
      s = next_turn(s, me)
      assert State.player(s, me).mana[:R] == 3
      s = their_turn(s, them)
      s = pass_until(s, &(&1.step == :declare_attackers))
      assert {:declare_attackers, ^them, []} = s.pending
      s = next_turn(s, me)
      assert life(s, them) == 15
      assert mine(s, me, "Maximum Carnage") == []
    end

    test "Parker Luck: each loses for the other's card" do
      {s, me, them, _} = ready(["Parker Luck"])
      s = library(s, me, ["Serra Angel", "Forest", "Forest"])
      s = library(s, them, ["Shock", "Forest", "Forest"])
      s = to_end(s)
      assert {life(s, me), life(s, them)} == {19, 15}
      assert {hand(s, me), hand(s, them)} == {["Serra Angel"], ["Shock"]}
    end

    test "Peter Parker: Amazing Spider-Man slings what's legendary and coloured" do
      {s, me, _, [bear]} = ready(["Grizzly Bears"], 5)
      s = play(s, me, "Peter Parker")
      assert [_] = tokens(s, me, :spider)
      peter = mine_now(s, me, "Peter Parker").id
      s = s |> act!({:activate, peter, 0}) |> choosing()
      assert size(s, peter) == {4, 4}
      s = tapped(s, bear)
      {koh, s} = give(s, me, "Koh, the Face Stealer")
      {giant, s} = give(s, me, "Giant Spider")
      assert [way] = for({:cast_with, ^koh, _} = o <- options(s), do: o)
      refute Enum.any?(options(s), &match?({:cast_with, ^giant, _}, &1))
      s = s |> act!(way) |> choosing([:no_target])
      assert "Grizzly Bears" in hand(s, me)
      assert [_] = mine(s, me, "Koh, the Face Stealer")
    end

    test "Spider-Verse: what isn't cast from the hand is copied, once a turn" do
      {s, me, them, _} = ready(["Spider-Verse"])
      {one, s} = in_graveyard(s, me, "Think Twice")
      {two, s} = in_graveyard(s, me, "Think Twice")
      s = play(s, me, "Shock", [at_player(them)])
      assert life(s, them) == 18
      s = s |> act!({:flashback, one}) |> choosing()
      assert length(hand(s, me)) == 2
      s = s |> act!({:flashback, two}) |> choosing()
      assert length(hand(s, me)) == 3
      {[a, b], s} = put_all(s, me, ["Symbiote Spider-Man", "Symbiote Spider-Man"])
      s = play(s, me, "Shock", [at_player(them)])
      assert State.permanent(s, a) && State.permanent(s, b)
    end

    test "Symbiote Spider-Man: what it does, and passes on" do
      {s, me, _, [spider, bear]} = ready(["Symbiote Spider-Man", "Grizzly Bears"])
      s = library(s, me, ["Forest", "Shock", "Island", "Island", "Island", "Island", "Island"])
      s = s |> awake(spider) |> hit(spider)
      assert length(hand(s, me)) == 1
      assert length(graveyard(s, me)) == 1
      s = kill(s, me, spider)
      card = in_yard(s, me, "Symbiote Spider-Man")
      s = s |> act!({:activate_in_graveyard, card, 0}) |> choosing([at_permanent(bear)])
      assert size(s, bear) == {3, 3}
      s = next_turn(s, me)
      n = length(hand(s, me))
      s = hit(s, bear)
      assert length(hand(s, me)) == n + 1
      assert length(graveyard(s, me)) == 1 + 2
      # It's a bear in the graveyard.
      s = kill(s, me, bear)
      assert "Grizzly Bears" in graveyard(s, me)
    end

    test "The Clone Saga: a copy that isn't legendary, and a name" do
      {s, me, _, _} = ready()
      s = play(s, me, "The Clone Saga")
      s = next_turn(s, me)
      s = play(s, me, "Geist of Saint Thalia")
      assert length(mine(s, me, "Geist of Saint Thalia")) == 2
      s = play(s, me, "Grizzly Bears")
      assert [bear] = mine(s, me, "Grizzly Bears")
      s = next_turn(s, me, [{:choose, "Grizzly Bears"}])
      n = length(hand(s, me))
      s = hit(s, bear.id)
      assert length(hand(s, me)) == n + 1
    end

    test "Opposition Agent: what they find is mine" do
      {s, me, them, _} = ready(["Opposition Agent"])
      {_, s} = give(s, them, "Demonic Tutor")
      s = library(s, them, ["Forest", "Serra Angel", "Forest", "Forest"])
      s = their_turn(s, them)
      [tutor] = for o <- State.hand(s, them), o.card.name == "Demonic Tutor", do: o.id
      s = s |> act!({:cast, tutor}) |> asked(:search)
      assert %{player: ^them, by: ^me, context: %{for: ^me}} = decision(s)
      [angel] = for o <- State.player(s, them).library, o.card.name == "Serra Angel", do: o.id
      s = s |> act!({:search, angel}) |> choosing()
      assert exiled(s, them) == ["Serra Angel"]
      refute "Serra Angel" in hand(s, them)
      s = s |> next_turn(me) |> rich(me)
      angel = exile_id(s, them, "Serra Angel")
      s = s |> act!({:cast_with, angel, :may_play}) |> choosing()
      assert [_] = mine(s, me, "Serra Angel")

      # My own searches are mine.
      {_, s} = {nil, library(s, me, ["Shock", "Forest"])}
      {id, s} = give(s, me, "Demonic Tutor")
      s = s |> act!({:cast, id}) |> asked(:search)
      assert decision(s).by == nil
    end

    test "Saw in Half: two halves for its controller" do
      {s, me, them, _} = ready()
      {[dread], s} = put_all(s, them, ["Serra Angel"])
      s = with_counters(s, dread, :p1p1, 1)
      s = play(s, me, "Saw in Half", [at_permanent(dread)])
      assert [a, _] = mine(s, them, "Serra Angel")
      assert size(s, a.id) == {3, 3}
      assert has?(s, a.id, :flying)
    end

    test "Wedding Ring: what one gets on their turn, the other gets" do
      {s, me, them, _} = ready([], 8)
      s = play(s, me, "Wedding Ring", [at_player(them)])
      assert [%{token: true}] = mine(s, them, "Wedding Ring")
      s = play(s, me, "Divination")
      assert {length(hand(s, me)), length(hand(s, them))} == {2, 2}
      s = play(s, me, "Angel's Mercy")
      assert {life(s, me), life(s, them)} == {27, 27}
      # On my turn what they draw is only theirs.
      s = their_turn(s, them)
      assert {length(hand(s, me)), length(hand(s, them))} == {3, 3}
    end
  end

  defp elem_of(option) when is_tuple(option), do: elem(option, 0)
  defp elem_of(option), do: option
end
