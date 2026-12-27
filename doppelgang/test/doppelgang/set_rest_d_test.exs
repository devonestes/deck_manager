defmodule Doppelgang.SetRestDTest do
  @moduledoc "The last cards of the sets: Ninja Turtles, Lorwyn Eclipsed and cards offered to an opponent, played out."
  use ExUnit.Case, async: true

  @moduletag timeout: 20_000

  import Doppelgang.Scenario
  import Doppelgang.Table
  import Doppelgang.SetPlay

  alias Doppelgang.{Card, Object, State}

  defp outside(s, p, names) do
    Enum.reduce(names, s, fn name, s ->
      card = %Object{id: s.next_id, card: Card.get(name), owner: p, controller: p}
      s = State.update_player(s, p, &%{&1 | sideboard: &1.sideboard ++ [card]})
      %{s | next_id: s.next_id + 1}
    end)
  end

  defp names(cards), do: cards |> Enum.map(& &1.card.name) |> Enum.sort()

  test "Ninja Teen: creatures of the graveyard sneak in" do
    {s, me, them, [teen, bear]} = ready(["Ninja Teen", "Grizzly Bears"])
    {angel, s} = in_graveyard(s, me, "Serra Angel")
    s = s |> act!({:activate, teen, 0}) |> choosing()
    assert size(s, bear) == {3, 2}
    s = s |> act!({:activate, teen, 1}) |> choosing()
    refute Enum.any?(options(s), &match?({:cast_with, ^angel, _}, &1))
    s = s |> pass_until(at(1, :declare_attackers)) |> attack([bear])
    assert s.step == :declare_blockers
    assert [way] = for({:cast_with, ^angel, _} = o <- options(s), do: o)
    s = s |> act!(way) |> choosing()
    # The bear leaves for it: a life of theirs.
    assert life(s, them) == 19
    assert hand(s, me) == ["Grizzly Bears"]
    assert [%{tapped: true, id: id}] = mine(s, me, "Serra Angel")
    assert id in s.attackers
    s = onward(s, &(&1.step == :main2))
    assert life(s, them) == 19 - 5
  end

  test "Turtles Forever: four from anywhere, two to the hand" do
    {s, me, them, _} = ready()

    s =
      library(s, me, [
        "Kaito Shizuki",
        "Kira Nerys, Firebrand",
        "Quark, Humble Proprietor",
        "Forest",
        "Smaug, Wicked Worm"
      ])

    s = outside(s, me, ["Thada Adel, Acquisitor", "Shock"])

    s =
      s
      |> give(me, "Turtles Forever")
      |> then(fn {id, s} -> act!(s, {:cast, id}) end)
      |> asked(:search)

    assert names(decision(s).context.found) == [
             "Kira Nerys, Firebrand",
             "Quark, Humble Proprietor",
             "Smaug, Wicked Worm",
             "Thada Adel, Acquisitor"
           ]

    s = asked(s, :give_card)
    assert %{player: ^them} = decision(s)
    s = choosing(s)
    assert length(hand(s, me)) == 2
    assert length(State.player(s, me).library) == 4
    assert names(State.player(s, me).sideboard) == ["Shock"]

    # With only three there's nothing to offer.
    {s, me, _, _} = ready()

    s =
      library(s, me, ["Kira Nerys, Firebrand", "Quark, Humble Proprietor", "Smaug, Wicked Worm"])

    s = play(s, me, "Turtles Forever")
    assert hand(s, me) == []
    assert length(State.player(s, me).library) == 3
  end

  test "Elemental Teachings: two lands to the graveyard, two to play" do
    {s, me, _, _} = ready()
    s = library(s, me, ["Forest", "Forest", "Island", "Swamp", "Plains", "Shock"])
    n = length(for(o <- s.battlefield, :land in o.card.types, do: o))
    s = play(s, me, "Elemental Teachings")
    assert length(for(o <- s.battlefield, :land in o.card.types, do: o)) == n + 2
    assert length(for(o <- State.player(s, me).graveyard, :land in o.card.types, do: o)) == 2
    assert length(State.player(s, me).library) == 2
  end

  test "Emergent Ultimatum: one goes back, the others are cast" do
    {s, me, them, _} = ready()
    s = library(s, me, ["Shock", "Serra Angel", "Colossal Dreadmaw", "Mind Stone", "Forest"])
    s = play(s, me, "Emergent Ultimatum", [at_player(them)])
    assert exiled(s, me) == ["Emergent Ultimatum"]
    assert length(State.player(s, me).library) == 3
    assert Enum.count(s.events, &match?({:cast, ^me, _, _}, &1)) == 3
  end

  test "Extrapolate the Impossible: one of two from outside the game" do
    {s, me, them, _} = ready()
    s = outside(s, me, ["Shock", "Shock", "Serra Angel"])

    s =
      s |> give(me, "Extrapolate the Impossible") |> then(fn {id, s} -> act!(s, {:cast, id}) end)

    s = asked(s, :give_card)
    assert %{player: ^them, options: [_, {:give, angel}]} = decision(s)
    s = s |> act!({:give, angel}) |> choosing()
    assert hand(s, me) == ["Serra Angel"]
    assert names(State.player(s, me).sideboard) == ["Shock", "Shock"]
    s = play(s, me, "Extrapolate the Impossible")
    assert hand(s, me) == ["Serra Angel"]
  end

  test "All Will Be One: counters on anyone are damage" do
    {s, me, them, [_, bear]} = ready(["All Will Be One", "Grizzly Bears"])
    s = play(s, me, "Battlegrowth", [at_permanent(bear), at_player(them)])
    assert life(s, them) == 19
    s = play(s, me, "Aether Chaser", [at_player(them)])
    assert life(s, them) == 17
    # One that enters with counters.
    s = play(s, me, "Phantom Nomad", [at_player(them)])
    assert life(s, them) == 15
    {[contaminator], s} = put_all(s, me, ["Bloated Contaminator"])
    s = hit(s, contaminator, [at_player(them), :done])
    # Four of combat, and one for the poison.
    assert life(s, them) == 15 - 4 - 1
  end

  test "Plague of Vermin: life for Rats till nobody pays more" do
    {s, me, them, _} = ready()
    {id, s} = give(s, me, "Plague of Vermin")
    s = s |> act!({:cast, id}) |> asked(:pay_life_amount)
    assert decision(s).player == me

    s =
      Enum.reduce(
        [{:life, 2}, {:life, 5}, {:life, 4}, {:life, 0}, {:life, 0}, {:life, 0}],
        s,
        &act!(&2, &1)
      )

    assert s.pending == nil
    assert {life(s, me), life(s, them)} == {14, 15}
    assert {length(tokens(s, me, :rat)), length(tokens(s, them, :rat))} == {6, 5}
  end

  test "Celestial Reunion: two of a type beheld put it onto the battlefield" do
    {s, me, _, _} = ready(["Grizzly Bears"])
    s = library(s, me, ["Mother Bear", "Serra Angel", "Forest"])
    {_, s} = give(s, me, "Grizzly Bears")
    {id, s} = give(s, me, "Celestial Reunion")
    s = act!(s, {:cast, id})
    s = s |> act!({:additional, 0}) |> asked(:choose_cost)
    assert options(s) == [{:choose, :bear}]
    s = choosing(s, [{:x, 2}])
    assert length(for(o <- s.battlefield, :bear in o.card.subtypes, do: o)) == 2

    {s, me, _, _} = ready(["Grizzly Bears"])
    s = library(s, me, ["Mother Bear", "Forest"])
    {id, s} = give(s, me, "Celestial Reunion")
    s = act!(s, {:cast, id})
    refute {:additional, 0} in options(s)
    s = choosing(s, [{:x, 2}])
    assert hand(s, me) == ["Mother Bear"]
  end

  test "Dawnhand Dissident: creatures exiled come back for counters" do
    {s, me, _, [dissident, bear]} = ready(["Dawnhand Dissident", "Colossal Dreadmaw"])
    {angel, s} = in_graveyard(s, me, "Serra Angel")
    s = State.update_permanent(s, dissident, &%{&1 | summoning_sick: false})

    s =
      s
      |> act!({:activate, dissident, 1})
      |> choosing([{:choose, bear}, {:target, {:card, angel}}])

    assert counters(s, bear, :m1m1) == 2
    [angel] = for o <- State.player(s, me).exile, do: o.id
    refute {:cast_with, angel, :exile_permission} in options(s)
    s = with_counters(s, bear, :p1p1, 1)
    assert {:cast_with, angel, :exile_permission} in options(s)
    s = s |> act!({:cast_with, angel, :exile_permission}) |> choosing()
    assert State.permanent(s, bear).counters |> Map.values() |> Enum.sum() == 0
    assert [_] = mine(s, me, "Serra Angel")
  end

  test "Maralen: a spell of theirs for nothing, each turn" do
    {s, me, them, _} = ready()
    s = library(s, them, ["Shock", "Shock", "Serra Angel", "Forest", "Forest"])
    s = play(s, me, "Maralen, Fae Ascendant", [at_player(them)])
    assert exiled(s, them) == ["Shock", "Shock"]
    [a, b] = for o <- State.player(s, them).exile, do: o.id
    s = s |> act!({:cast_with, a, :exile_permission}) |> choosing([at_player(them)])
    assert life(s, them) == 18
    refute {:cast_with, b, :exile_permission} in options(s)
    s = next_turn(s, me)
    # Not on a later turn.
    refute {:cast_with, b, :exile_permission} in options(s)
  end

  test "Mirrormind Crown and Moonlit Meditation: the first tokens of a turn are copies" do
    {s, me, _, [crown, angel]} = ready(["Mirrormind Crown", "Serra Angel"])
    s = State.set_attached(s, crown, angel)
    s = play(s, me, "Raise the Alarm")
    assert length(for(o <- mine(s, me, "Serra Angel"), o.token, do: o)) == 2
    s = play(s, me, "Raise the Alarm")
    assert length(tokens(s, me, :soldier)) == 2
    s = next_turn(s, me)
    s = play(s, me, "Raise the Alarm", [:no])
    assert length(tokens(s, me, :soldier)) == 4
    s = play(s, me, "Raise the Alarm")
    assert length(tokens(s, me, :soldier)) == 6

    {s, me, _, [stone]} = ready(["Mind Stone"])
    s = play(s, me, "Moonlit Meditation", [at_permanent(stone)])
    s = play(s, me, "Raise the Alarm")
    assert length(mine(s, me, "Mind Stone")) == 3
  end

  test "Raiding Schemes: two of a colour conspire" do
    {s, me, them, [_, a, b, c]} =
      ready(["Raiding Schemes", "Raging Goblin", "Mogg Fanatic", "Grizzly Bears"])

    s = play(s, me, "Shock", [:copy, {:tap, a}, {:tap, b}, {:tap, c}, at_player(them)])
    assert life(s, them) == 16
    assert State.permanent(s, a).tapped and State.permanent(s, b).tapped
    refute State.permanent(s, c).tapped
    s = play(s, me, "Shock", [at_player(them)])
    assert life(s, them) == 14

    # A permanent spell's copy is a token.
    {s, me, _, [_, _, _]} = ready(["Raiding Schemes", "Raging Goblin", "Mogg Fanatic"])
    s = play(s, me, "Raiding Schemes", [:copy])

    assert [_, %{token: true}] =
             Enum.sort_by(mine(s, me, "Raiding Schemes"), & &1.token) |> Enum.take(-2)
  end

  test "Sanar: a card of each colour there is" do
    {s, me, _, [_, _]} = ready(["Sanar, Innovative First-Year", "Grizzly Bears"])

    s =
      library(s, me, [
        "Forest",
        "Serra Angel",
        "Shock",
        "Forest",
        "Divination",
        "Colossal Dreadmaw",
        "Forest",
        "Forest"
      ])

    s = next_turn(s, me)
    # Red, blue and green: three nonland cards deep.
    assert Enum.sort(exiled(s, me)) == ["Divination", "Shock"]
    # What's revealed there isn't taken for a hand.
    them = State.next_player(s, me)
    known = Doppelgang.Knowledge.known_in_hand(Doppelgang.View.for_player(s, them), me)
    assert "Serra Angel" not in known and "Shock" not in known
    [shock] = for o <- State.player(s, me).exile, o.card.name == "Shock", do: o.id
    assert {:cast_with, shock, :may_cast} in options(s)
  end

  test "Spry and Mighty: the difference between two" do
    {s, me, _, [a, b]} = ready(["Colossal Dreadmaw", "Savannah Lions"])
    s = play(s, me, "Spry and Mighty")
    assert length(hand(s, me)) == 4
    assert size(s, a) == {10, 10} and size(s, b) == {6, 5}
    assert has?(s, b, :trample)
    s = State.sacrifice(s, me, State.permanent(s, a))
    s = play(s, me, "Spry and Mighty")
    assert length(hand(s, me)) == 4
  end

  test "Taster of Wares: one of what they show" do
    {s, me, them, _} = ready()

    s =
      Enum.reduce(["Shock", "Forest", "Serra Angel"], s, fn n, s ->
        s |> give(them, n) |> elem(1)
      end)

    [shock] = for o <- State.hand(s, them), o.card.name == "Shock", do: o.id
    s = play(s, me, "Taster of Wares", [at_player(them), {:discard, shock}])
    assert exiled(s, them) == ["Shock"]
    [shock] = for o <- State.player(s, them).exile, do: o.id
    assert {:cast_with, shock, :may_cast} in options(s)
    [taster] = mine(s, me, "Taster of Wares")
    {_, gone} = State.leave_battlefield(s, taster, :graveyard)
    refute {:cast_with, shock, :may_cast} in options(gone)
  end
end
