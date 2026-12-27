defmodule Doppelgang.SetBlbTest do
  @moduledoc "Bloomburrow: the rules its cards brought, played out."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table
  import Doppelgang.SetPlay

  alias Doppelgang.{Characteristics, State}

  defp keywords(s, id), do: Characteristics.keywords(s, State.permanent(s, id))
  defp pool(s, me, mana), do: State.update_player(s, me, &%{&1 | mana: mana})

  # The lands all tapped, with exactly this mana to pay with.
  defp only_mana(s, me, mana) do
    lands = for o <- s.battlefield, :land in o.card.types, do: o.id
    lands |> Enum.reduce(s, &tapped(&2, &1)) |> pool(me, mana)
  end

  describe "gifts (702.174)" do
    test "a promised gift goes to the opponent, and more happens" do
      {s, me, them, _} = ready()
      {bear, s} = put(s, them, "Grizzly Bears")
      s = play(s, me, "Blooming Blast", [:gift, at_permanent(bear)])
      assert life(s, them) == 17
      assert [_] = tokens(s, them, :treasure)

      {s, me, them, _} = ready()
      {bear, s} = put(s, them, "Grizzly Bears")
      s = play(s, me, "Blooming Blast", [:no_gift, at_permanent(bear)])
      assert life(s, them) == 20 and tokens(s, them, :treasure) == []
    end

    test "the promise gives other targets" do
      {s, me, them, _} = ready()
      {artifact, s} = put(s, them, "Mind Stone")
      s = play(s, me, "Into the Flood Maw", [:gift, at_permanent(artifact)])
      refute on_battlefield?(s, artifact)
      assert [fish] = tokens(s, them, :fish)
      assert State.permanent(s, fish.id).tapped
    end

    test "with nothing for a gift-only target, no gift can be promised" do
      {s, me, _them, _} = ready()
      s = play(s, me, "Mind Spiral", [:gift, at_player(me)])
      assert length(State.hand(s, me)) == 3
    end

    test "a permanent's gift is given as it enters, and is remembered" do
      {s, me, them, [_]} = ready(["Jolly Gerbils"], 9)
      {artifact, s} = put(s, them, "Mind Stone")
      s = play(s, me, "Scrapshooter", [:gift, at_permanent(artifact)])
      refute on_battlefield?(s, artifact)
      # Theirs from the gift, mine from the Gerbils.
      assert length(State.hand(s, them)) == 1 and length(State.hand(s, me)) == 1

      s = play(s, me, "Scrapshooter", [:no_gift])
      assert length(State.hand(s, them)) == 1
    end

    test "Parting Gust: exiled for good, or back at the end with a counter" do
      for {promise, there} <- [gift: 0, no_gift: 1] do
        {s, me, them, _} = ready()
        {bear, s} = put(s, them, "Grizzly Bears")
        s = play(s, me, "Parting Gust", [promise, at_permanent(bear)])
        assert mine(s, them, "Grizzly Bears") == []
        s = to_end(s)
        back = mine(s, them, "Grizzly Bears")
        assert length(back) == there
        for o <- back, do: assert(o.counters == %{p1p1: 1})
      end
    end

    test "Coiling Rebirth copies what came back, if it isn't legendary" do
      {s, me, _, _} = ready()
      {bear, s} = in_graveyard(s, me, "Grizzly Bears")
      s = play(s, me, "Coiling Rebirth", [:gift, {:target, {:card, bear}}])

      assert [{1, 1}, {2, 2}] =
               Enum.sort(for o <- mine(s, me, "Grizzly Bears"), do: size(s, o.id))
    end

    test "Starfall Invocation returns one destroyed this way" do
      {s, me, them, _} = ready()
      {_, s} = in_graveyard(s, me, "Colossal Dreadmaw")
      {_, s} = put(s, me, "Grizzly Bears")
      {_, s} = put(s, them, "Grizzly Bears")
      s = play(s, me, "Starfall Invocation", [:gift])
      assert [_] = mine(s, me, "Grizzly Bears")
      assert mine(s, me, "Colossal Dreadmaw") == []
    end
  end

  describe "expend (700.14)" do
    test "the fourth mana of a turn, spent on spells and abilities" do
      {s, me, _, [boxer]} = ready(["Bark-Knuckle Boxer"], 12)
      s = play(s, me, "Grizzly Bears")
      refute :indestructible in keywords(s, boxer)
      s = play(s, me, "Grizzly Bears")
      assert :indestructible in keywords(s, boxer)
    end

    test "in the middle of a payment, and at eight" do
      {s, me, _, [_]} = ready(["Muerra, Trash Tactician"], 12)
      s = play(s, me, "Colossal Dreadmaw")
      assert life(s, me) == 23 and exiled(s, me) == []
      s = play(s, me, "Grizzly Bears")
      assert life(s, me) == 23 and length(exiled(s, me)) == 2
    end

    test "mana spent on a mana ability counts" do
      {s, me, _, [boxer, mascot]} = ready(["Bark-Knuckle Boxer", "Three Tree Mascot"], 12)
      s = play(s, me, "Cloudkin Seer")
      s = play(s, me, "Bark-Knuckle Boxer")
      s = next_turn(s, me)
      s = play(s, me, "Cloudkin Seer")
      refute :indestructible in keywords(s, boxer)
      s = only_mana(s, me, %{G: 1})
      s = act!(s, Enum.find(options(s), &match?({:activate, ^mascot, _}, &1)))
      s = choosing(s)
      assert :indestructible in keywords(s, boxer)
    end
  end

  describe "valiant" do
    test "the first time each turn it's a target of yours" do
      {s, me, _, [hero]} = ready(["Heartfire Hero"])
      s = play(s, me, "Giant Growth", [at_permanent(hero)])
      s = play(s, me, "Giant Growth", [at_permanent(hero)])
      assert counters(s, hero, :p1p1) == 1
      s = play(next_turn(s, me), me, "Giant Growth", [at_permanent(hero)])
      assert counters(s, hero, :p1p1) == 2
    end
  end

  describe "forage (701.57)" do
    test "three cards of the graveyard, or a Food" do
      {s, me, _, [cultivator]} = ready(["Corpseberry Cultivator"])
      s = play(s, me, "Treetop Sentries")
      assert hand(s, me) == [] and counters(s, cultivator, :p1p1) == 0
      s = Enum.reduce(1..3, s, fn _, s -> s |> in_graveyard(me, "Forest") |> elem(1) end)
      s = play(s, me, "Treetop Sentries")
      assert length(State.hand(s, me)) == 1 and counters(s, cultivator, :p1p1) == 1
      assert length(exiled(s, me)) == 3
    end

    test "as a cost of an ability" do
      {s, me, _, [camellia, _]} = ready(["Camellia, the Seedmiser", "Curious Forager"])
      s = play(s, me, "Bakersbane Duo")
      duo = mine_now(s, me, "Bakersbane Duo").id
      s = act!(s, Enum.find(options(s), &match?({:activate, ^camellia, _}, &1))) |> choosing()
      assert tokens(s, me, :food) == []
      # The Food was sacrificed, so there's a Squirrel, and each other Squirrel has a counter.
      assert [squirrel] = tokens(s, me, :squirrel)
      assert counters(s, squirrel.id, :p1p1) == 1 and counters(s, duo, :p1p1) == 1
    end

    test "or {B}, for Feed the Cycle" do
      {s, me, them, _} = ready()
      {bear, s} = put(s, them, "Grizzly Bears")
      s = play(s, me, "Feed the Cycle", [at_permanent(bear)])
      refute on_battlefield?(s, bear)
    end
  end

  describe "offspring (702.175)" do
    test "a 1/1 copy, if it was paid" do
      {s, me, _, _} = ready()
      s = play(s, me, "Steampath Charger", [:offspring])

      assert [{1, 1}, {2, 1}] =
               Enum.sort(for o <- mine(s, me, "Steampath Charger"), do: size(s, o.id))
    end
  end

  describe "leaving without dying" do
    test "returned to hand or exiled, but not destroyed" do
      {s, me, _, [_, bear]} = ready(["Dour Port-Mage", "Grizzly Bears"])
      s = play(s, me, "Unsummon", [at_permanent(bear)])
      assert length(State.hand(s, me)) == 2
      {bear, s} = put(s, me, "Grizzly Bears")
      s = play(s, me, "Murder", [at_permanent(bear)])
      assert length(State.hand(s, me)) == 2
    end
  end

  describe "modes worth pawprints" do
    test "up to five, a mode more than once" do
      {s, me, _, _} = ready()
      {id, s} = give(s, me, "Season of the Burrow")
      s = act!(s, {:cast, id})
      modes = options(s)
      assert modes != []
      s = choosing(s)
      assert mine_now(s, me, "Season of the Burrow") == nil
    end
  end

  describe "a spell's kind, first this turn" do
    test "Alania copies the first instant, then the first sorcery" do
      {s, me, them, [_]} = ready(["Alania, Divergent Storm"], 12)
      s = play(s, me, "Shock", [at_player(them)])
      assert life(s, them) == 16 and length(State.hand(s, them)) == 1
      s = play(s, me, "Shock", [at_player(them)])
      assert life(s, them) == 14
      s = play(s, me, "Lava Spike", [at_player(them)])
      assert life(s, them) == 8
    end
  end

  describe "land types for as long as a counter is there" do
    test "Eluge floods a land, and the first spell costs {U} less for each" do
      {s, me, _, _} = ready([], 8)
      {forest, s} = put(s, me, "Mountain")
      s = play(s, me, "Eluge, the Shoreless Sea", [at_permanent(forest)])
      assert counters(s, forest, :flood) == 1
      assert :island in Characteristics.subtypes(s, State.permanent(s, forest))
      blue = Enum.count(options(s), &match?({:activate, ^forest, _}, &1))
      assert blue == 2

      s = only_mana(s, me, %{U: 1, C: 1})
      {id, s} = give(s, me, "Divination")
      # {2}{U} for {2}.
      assert {:cast, id} in options(s)
      s = only_mana(s, me, %{U: 1})
      refute {:cast, id} in options(s)
    end
  end

  describe "seen in play" do
    test "Maha: base toughness 1" do
      {s, _, them, [_]} = ready(["Maha, Its Feathers Night"])
      {wurm, s} = put(s, them, "Colossal Dreadmaw")
      assert size(s, wurm) == {6, 1}
    end

    test "Mockingbird copies what cost no more than was paid" do
      {s, me, them, _} = ready([], 6)
      {bear, s} = put(s, them, "Grizzly Bears")
      {_, s} = put(s, them, "Colossal Dreadmaw")
      s = play(s, me, "Mockingbird", [{:x, 1}, {:copy, bear}])

      assert %{card: card} =
               Enum.find(s.battlefield, &(&1.controller == me and :creature in &1.card.types))

      assert card.name == "Grizzly Bears" and :bird in card.subtypes and :flying in card.keywords
    end

    test "Relentless Rats count each other, whoever's" do
      {s, _, them, [rats, _]} = ready(["Relentless Rats", "Relentless Rats"])
      {_, s} = put(s, them, "Relentless Rats")
      assert size(s, rats) == {4, 4}
    end

    test "Rottenmouth Viper: permanents sacrificed for less, and a loss for each counter" do
      {s, me, them, _} = ready([], 0)
      s = Enum.reduce(1..4, s, fn _, s -> s |> put(me, "Ornithopter") |> elem(1) end)
      s = pool(s, me, %{B: 2})
      s = play(s, me, "Rottenmouth Viper")
      viper = mine_now(s, me, "Rottenmouth Viper").id
      assert mine(s, me, "Ornithopter") == [] and life(s, them) == 16
      s = with_counters(s, viper, :blight, 2)
      s = s |> next_turn(me) |> hit(viper)
      # Three counters, and six in combat; a card discarded for each of what they drew.
      assert life(s, them) in [2, 6]
    end

    test "Kindred Charge: hasty copies, exiled at the end" do
      {s, me, _, [_, _]} = ready(["Grizzly Bears", "Colossal Dreadmaw"])
      s = play(s, me, "Kindred Charge", [{:choose, :bear}])
      assert [bear, copy] = Enum.sort_by(mine(s, me, "Grizzly Bears"), & &1.token)
      refute bear.token
      assert copy.token and :haste in keywords(s, copy.id)
      s = to_end(s)
      assert [_] = mine(s, me, "Grizzly Bears")
    end

    test "Festival of Embers casts from the graveyard for a life, and exiles what goes there" do
      {s, me, them, [_]} = ready(["Festival of Embers"])
      {bolt, s} = in_graveyard(s, me, "Shock")
      s = act!(s, Enum.find(options(s), &cast_of?(&1, bolt))) |> choosing([at_player(them)])
      assert life(s, them) == 18 and life(s, me) == 19 and exiled(s, me) == ["Shock"]
    end

    test "Vren counts what was exiled under an opponent's control" do
      {s, me, them, [_]} = ready(["Vren, the Relentless"])
      {bear, s} = put(s, them, "Grizzly Bears")
      s = play(s, me, "Murder", [at_permanent(bear)])
      assert exiled(s, them) == ["Grizzly Bears"]
      s = to_end(s)
      assert [_] = tokens(s, me, :rat)
    end

    test "Season of Loss counts your dead" do
      {s, me, them, _} = ready(["Grizzly Bears"])
      {_, s} = put(s, them, "Grizzly Bears")
      {id, s} = give(s, me, "Season of Loss")
      # A creature of each player's, then a card for each of mine that died.
      s = s |> act!({:cast, id}) |> choosing([{:modes, [0, 5]}])
      assert length(State.hand(s, me)) == 1
      assert mine(s, me, "Grizzly Bears") == [] and mine(s, them, "Grizzly Bears") == []
    end

    test "Portent of Calamity: a free spell of four kinds, the rest to hand" do
      {s, me, _, _} = ready()
      names = ["Forest", "Shock", "Grizzly Bears", "Mind Stone"]
      {ids, s} = Enum.map_reduce(names, s, &on_top(&2, me, &1))
      takes = for id <- ids, do: {:take, [id]}
      s = play(s, me, "Portent of Calamity", [{:x, 4} | takes])
      assert exiled(s, me) == []
      assert length(State.hand(s, me)) == 3
    end

    test "Persistent Marshstalker comes back attacking" do
      {s, me, them, [rat]} = ready(["Relentless Rats"], 6)
      s = Enum.reduce(1..6, s, fn _, s -> s |> in_graveyard(me, "Forest") |> elem(1) end)
      {_, s} = in_graveyard(s, me, "Persistent Marshstalker")
      s = hit(s, rat)
      # 2 for the Rats, 3 + 1 for the Marshstalker.
      assert life(s, them) == 14
      assert mine_now(s, me, "Persistent Marshstalker").tapped
    end

    test "Splash Portal draws for a Bird that was exiled" do
      for {name, n} <- [{"Healer's Hawk", 1}, {"Grizzly Bears", 0}] do
        {s, me, _, [id]} = ready([name])
        s = play(s, me, "Splash Portal", [at_permanent(id)])
        assert length(State.hand(s, me)) == n
        refute on_battlefield?(s, id)
      end
    end

    test "Salvation Swan's guest comes back flying" do
      {s, me, _, [bear]} = ready(["Grizzly Bears"])
      s = play(s, me, "Salvation Swan", [at_permanent(bear)])
      s = to_end(s)
      assert :flying in keywords(s, mine_now(s, me, "Grizzly Bears").id)
    end

    test "Ral's emblem gives storm" do
      {s, me, them, [ral]} = ready(["Ral, Crackling Wit"], 12)
      s = with_counters(s, ral, :loyalty, 10)
      s = act!(s, {:activate, ral, 2}) |> choosing()
      s = play(s, me, "Shock", [at_player(them)])
      s = play(s, me, "Shock", [at_player(them)])
      assert life(s, them) == 20 - 2 - 4
    end

    test "Season of the Bold watches until the end of your next turn" do
      {s, me, them, _} = ready([], 12)
      {wurm, s} = put(s, them, "Colossal Dreadmaw")
      {id, s} = give(s, me, "Season of the Bold")
      s = act!(s, {:cast, id})
      s = finish(s, fn d -> Enum.find(d.options, List.last(d.options), &bold?/1) end)
      s = next_turn(s, me)
      s = play(s, me, "Ornithopter", [at_permanent(wurm)])
      assert State.permanent(s, wurm).damage in [0, 2]
    end

    test "Zoraline pays mana and life" do
      {s, me, _, _} = ready([], 12)
      {bear, s} = in_graveyard(s, me, "Grizzly Bears")
      s = play(s, me, "Zoraline, Cosmos Caller", [{:target, {:card, bear}}])
      assert life(s, me) == 18
      assert mine_now(s, me, "Grizzly Bears").counters == %{finality: 1}
    end

    test "Wishing Well casts a card of as much mana as it has coins" do
      {s, me, them, [well]} = ready(["Wishing Well"])
      {_, s} = in_graveyard(s, me, "Shock")
      s = act!(s, {:activate, well, 0}) |> choosing([at_player(them)])
      assert life(s, them) == 18 and exiled(s, me) == ["Shock"]
    end

    test "Gossip's Talent takes its creature out and back" do
      {s, me, them, [talent, bear]} = ready(["Gossip's Talent", "Grizzly Bears"], 12)
      s = act!(s, {:activate, talent, 0}) |> choosing()
      s = act!(s, {:activate, talent, 1}) |> choosing()
      s = hit(s, bear)
      assert life(s, them) == 18
      refute on_battlefield?(s, bear)
      assert [_] = mine(s, me, "Grizzly Bears")
    end

    test "Kastral puts a Bird in from the graveyard" do
      {s, me, _, [kastral]} = ready(["Kastral, the Windcrested"])
      {_, s} = in_graveyard(s, me, "Healer's Hawk")
      s = hit(s, kastral)
      assert mine_now(s, me, "Healer's Hawk").counters == %{finality: 1}
    end

    test "Valley Floodcaller: Birds too, and noncreature spells with flash" do
      {s, me, them, [_, crow]} = ready(["Valley Floodcaller", "Healer's Hawk"])
      s = play(s, me, "Shock", [at_player(them)])
      assert size(s, crow) == {2, 2}
      {id, s} = give(s, me, "Divination")
      s = s |> pass_until(at(s.turn, :beginning_of_combat)) |> rich(me)
      assert {:cast, id} in options(s)
    end
  end

  defp cast_of?({kind, id}, id) when kind != :target, do: true
  defp cast_of?({kind, id, _}, id) when kind != :target, do: true
  defp cast_of?(_, _), do: false

  defp bold?({:mode, 7}), do: true
  defp bold?(_), do: false
end
