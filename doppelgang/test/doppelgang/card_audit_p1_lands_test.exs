defmodule Doppelgang.CardAuditP1LandsTest do
  # Pauper's lands and mana artifacts against their official text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{CardAudit, Scenario, Table}

  alias Doppelgang.{CardsInZones, Characteristics, State}

  defp card(id), do: {:target, {:card, id}}

  defp mana(s, p),
    do:
      s |> State.player(p) |> Map.fetch!(:mana) |> Enum.filter(&(elem(&1, 1) != 0)) |> Enum.sort()

  defp abilities(s, id), do: for({:activate, ^id, i} <- options(s), do: i)

  defp play(s, p, name) do
    {id, s} = give(s, p, name)
    act!(s, {:play_land, id})
  end

  # The same land, untapped and there since last turn.
  defp ready(name) do
    {s, a, b} = table()
    {id, s} = put(s, a, name)
    {s, a, b, id}
  end

  test "bouncelands: tapped, a land back (itself if alone), both colours at once" do
    for {name, colours} <- [
          {"Azorius Chancery", [U: 1, W: 1]},
          {"Gruul Turf", [G: 1, R: 1]},
          {"Orzhov Basilica", [B: 1, W: 1]}
        ] do
      {s, a, b} = table()
      {_, s} = put(s, b, "Forest")
      alone = s |> play(a, name)
      assert [%{tapped: true}] = mine(alone, a, name)
      alone = alone |> settle()

      alone =
        if alone.pending,
          do:
            (
              assert length(options(alone)) == 1
              finish(alone)
            ),
          else: alone

      assert name in hand(alone, a)
      {plains, s} = put(s, a, "Plains")
      s = s |> play(a, name) |> settle() |> pick("Plains") |> finish()
      refute on_battlefield?(s, plains)
      assert [_] = mine(s, a, name)

      {s, a, _, id} = ready(name)
      s = act!(s, {:activate, id, 0})
      assert mana(s, a) == colours and s.stack == []
    end
  end

  test "tapped lands of two colours: each, and what else they do" do
    for {name, c, d, cost, does} <- [
          {"Fields of Strife", :R, :W, 4, :surveil},
          {"Kyoshi Village", :G, :W, 4, :draw},
          {"Suburban Sanctuary", :G, :W, 4, :surveil},
          {"Tranquil Cove", :W, :U, nil, :life},
          {"Witherbloom Campus", :B, :G, 4, :scry}
        ] do
      {s, a, _} = table()
      s = play(s, a, name)
      assert [%{tapped: true}] = mine(s, a, name)
      assert life(finish(s), a) == if(does == :life, do: 21, else: 20)

      {s, a, _, id} = ready(name)
      got = for i <- 0..1, do: s |> act!({:activate, id, i}) |> mana(a)
      assert Enum.sort(got) == Enum.sort([[{c, 1}], [{d, 1}]])

      if cost do
        refute 2 in abilities(s, id)
        # Four other lands: it's tapped itself for the ability.
        three = s |> lands(a, "Mountain", 2) |> lands(a, "Plains", 1)
        refute 2 in abilities(three, id)
        s = s |> lands(a, "Mountain", 2) |> lands(a, "Plains", 2)
        n = length(hand(s, a))
        s = activate(s, id, 2)
        assert on_battlefield?(s, id) == (does != :draw)
        s = both_pass(s)

        if does == :draw,
          do: assert(length(hand(s, a)) == n + 1),
          else: assert(decision(s).kind == does)
      end
    end
  end

  test "Landscapes: a basic of the three types, tapped; cycling for all three colours" do
    for {name, types, no} <- [
          {"Contaminated Landscape", ~w(Plains Island Swamp), ~w(Mountain Forest)},
          {"Seething Landscape", ~w(Island Swamp Mountain), ~w(Plains Forest)},
          {"Sheltering Landscape", ~w(Mountain Forest Plains), ~w(Island Swamp)}
        ] do
      {s, a, _, id} = ready(name)
      assert s |> act!({:activate, id, 0}) |> mana(a) == [C: 1]
      {_, s} = CardsInZones.library(s, a, types ++ no ++ ["Witch's Cottage", "Tropical Island"])
      s = s |> activate(id, 1) |> settle()
      assert offered(s) == Enum.sort(types) and :fail_to_find in options(s)
      s = s |> pick(hd(types)) |> finish()
      assert [%{tapped: true}] = mine(s, a, hd(types))
      assert graveyard(s, a) == [name]

      {s, a, _} = table()
      {id, s} = give(s, a, name)
      s = Enum.reduce(tl(types), s, &lands(&2, a, &1, 1))
      cycle = &Enum.find(options(&1), fn o -> match?({:activate_in_hand, ^id, _}, o) end)
      assert cycle.(lands(s, a, hd(no), 1)) == nil
      s = lands(s, a, hd(types), 1)
      n = length(hand(s, a))
      s = s |> act!(cycle.(s)) |> pay()
      assert graveyard(s, a) == [name]
      assert s |> resolve() |> hand(a) |> length() == n
    end
  end

  test "Quicksand: an attacking creature without flying" do
    {s, a, b} = table()
    {sand, s} = put(s, b, "Quicksand")
    {[bears, angel, idle], s} = put_all(s, a, ["Grizzly Bears", "Serra Angel", "Grizzly Bears"])
    refute 1 in abilities(act!(s, :pass), sand)
    s = to_attacks(s)

    s =
      s
      |> act!({:attack, bears})
      |> act!({:attack, angel})
      |> act!(:done)
      |> pass_until(&(&1.priority == b))

    s = act!(s, {:activate, sand, 1})
    assert options(s) == [permanent(bears)] and idle
    s = s |> act!(permanent(bears)) |> pay()
    assert hd(graveyard(s, b)) == "Quicksand"
    refute s |> resolve() |> on_battlefield?(bears)
  end

  test "Cradle of the Accursed: a black 2/2 Zombie, as a sorcery" do
    {s, a, _, id} = ready("Cradle of the Accursed")
    refute 1 in abilities(lands(s, a, "Swamp", 2), id)
    s = lands(s, a, "Swamp", 3)
    done = s |> activate(id, 1) |> resolve()
    [%{id: z} = o] = mine(done, a, "Zombie")
    assert size(done, z) == {2, 2} and Characteristics.colours(done, o) == [:B]
    assert graveyard(done, a) == ["Cradle of the Accursed"]
    refute 1 in (s |> pass_until(&(&1.turn == 2 and &1.priority == a)) |> abilities(id))
  end

  describe "Witch's Cottage" do
    test "with three other Swamps untapped, and a creature card may go on top" do
      {s, a, b} = table()
      s = s |> lands(a, "Swamp", 2) |> lands(b, "Swamp", 2)
      {bears, s} = in_graveyard(s, a, "Grizzly Bears")
      {_, s} = in_graveyard(s, a, "Opt")
      {_, s} = in_graveyard(s, b, "Grizzly Bears")
      two = play(s, a, "Witch's Cottage")
      assert [%{tapped: true}] = mine(two, a, "Witch's Cottage")
      assert two.stack == [] and two.pending == nil

      s = s |> lands(a, "Swamp", 1) |> play(a, "Witch's Cottage")
      assert [%{tapped: false, id: id}] = mine(s, a, "Witch's Cottage")
      if s.pending, do: assert(options(s) == [card(bears)])
      no = finish(s, &no/1)
      assert "Grizzly Bears" in graveyard(no, a)
      yes = finish(s, &yes/1)
      assert hd(State.player(yes, a).library).card.name == "Grizzly Bears"
      assert yes |> act!({:activate, id, 0}) |> mana(a) == [B: 1]
    end
  end

  test "Blood Fountain: a Blood; itself for none, one or two creature cards of yours" do
    {s, a, b} = table()
    s = lands(s, a, "Swamp", 6)
    {id, s} = give(s, a, "Blood Fountain")
    s = s |> cast(id) |> resolve()
    [%{id: blood}] = mine(s, a, "Blood")
    [%{id: fountain}] = mine(s, a, "Blood Fountain")

    # The Blood: a card discarded for a card.
    n = length(hand(s, a))
    {:activate, _, i} = Enum.find(options(s), &match?({:activate, ^blood, _}, &1))
    s1 = act!(s, {:activate, blood, i})
    s1 = play_until(s1, &(&1.pending == nil))
    assert length(hand(s1, a)) == n - 1 and mine(s1, a, "Blood") == []
    assert s1 |> resolve() |> hand(a) |> length() == n

    none =
      s |> act!({:activate, fountain, 0}) |> play_until(&(&1.pending == nil), &hd(&1.options))

    assert graveyard(resolve(none), a) == ["Blood Fountain"]
    {x, s} = in_graveyard(s, a, "Grizzly Bears")
    {y, s} = in_graveyard(s, a, "Serra Angel")
    {_, s} = in_graveyard(s, b, "Serra Angel")
    {_, s} = in_graveyard(s, a, "Opt")
    s = act!(s, {:activate, fountain, 0})
    assert card(x) in options(s) and card(y) in options(s) and length(options(s)) == 3
    s = s |> act!(card(x)) |> act!(card(y)) |> pay() |> resolve()
    assert Enum.sort(graveyard(s, a)) == ["Blood Fountain", "Opt"]
  end

  test "Pristine Talisman: a mana ability that gains 1 life, usable while paying" do
    {s, a, _, id} = ready("Pristine Talisman")
    s1 = act!(s, {:activate, id, 0})
    assert mana(s1, a) == [C: 1] and s1.stack == [] and life(s1, a) == 21
    {star, s} = s |> lands(a, "Plains", 1) |> give(a, "Vulshok Morningstar")
    s = s |> cast(star) |> resolve()
    assert life(s, a) == 21 and length(mine(s, a, "Vulshok Morningstar")) == 1
  end

  test "Shardless Outlander: trample, and any basic land card for {2}" do
    {s, a, b} = table()
    {big, s} = put(s, a, "Shardless Outlander")
    {foe, s} = put(s, b, "Grizzly Bears")
    s1 = s |> to_attacks() |> attack([big]) |> block([{foe, big}])
    s1 = finish_combat(s1, fn options -> List.last(options) end)
    assert life(s1, b) in 16..20 and has?(s1, big, :trample)

    s = lands(s, a, "Island", 2)
    {_, s} = CardsInZones.library(s, a, ["Quicksand", "Mountain", "Opt"])
    {id, s} = give(s, a, "Shardless Outlander")
    s = s |> act!(Enum.find(options(s), &match?({:activate_in_hand, ^id, _}, &1))) |> pay()
    s = settle(s)
    assert offered(s) == ["Mountain"]
    s = s |> pick("Mountain") |> finish()
    assert "Mountain" in hand(s, a) and graveyard(s, a) == ["Shardless Outlander"]
  end

  test "Warship Scout is a red 2/1 without abilities" do
    {s, a, _} = table()
    s = lands(s, a, "Mountain", 1)
    {id, s} = give(s, a, "Warship Scout")
    s = s |> cast(id) |> resolve()
    [%{id: id} = o] = mine(s, a, "Warship Scout")
    assert size(s, id) == {2, 1} and Characteristics.colours(s, o) == [:R]
    assert o.card.triggers == [] and o.card.abilities == [] and o.card.keywords == []
  end
end
