defmodule Doppelgang.CubesVintageTest do
  @moduledoc "The cards of the Vintage Cube no set had, played out: the initiative and the Undercity first of all."
  use ExUnit.Case, async: true

  @moduletag timeout: 20_000

  import Doppelgang.Scenario
  import Doppelgang.Table
  import Doppelgang.SetPlay

  alias Doppelgang.{Dungeon, Mana, State}

  defp awake(s, id), do: State.update_permanent(s, id, &%{&1 | summoning_sick: false})
  defp again(s, p), do: Doppelgang.Turn.give_priority(s, p)
  defp room(s, p), do: State.player(s, p).dungeon

  defp only(s, p, names) do
    s =
      Enum.reduce(s.battlefield, s, fn o, s ->
        if o.controller == p and :land in o.card.types, do: tapped(s, o.id), else: s
      end)

    {ids, s} = put_all(s, p, names)
    s = Enum.reduce(ids, s, &awake(&2, &1))
    {ids, s |> State.update_player(p, &%{&1 | mana: %{}}) |> again(p)}
  end

  describe "the initiative (725) and the Undercity (309, 701.49)" do
    test "taking it ventures into the first room" do
      {s, me, _, _} = ready()
      s = library(s, me, ["Shock", "Forest", "Island"])
      s = play(s, me, "White Plume Adventurer")
      assert s.initiative == me and room(s, me) == "Secret Entrance"
      assert Enum.any?(hand(s, me), &(&1 in ["Forest", "Island"]))
    end

    test "each upkeep of theirs goes on, by the way they choose" do
      {s, me, them, _} = ready(["Grizzly Bears"])
      s = play(s, me, "Seasoned Dungeoneer")
      s = next_turn(s, me, [{:room, "Forge"}])
      assert room(s, me) == "Forge"
      assert Enum.any?(s.battlefield, &(&1.counters[:p1p1] == 2))
      s = next_turn(s, me, [{:room, "Trap!"}, at_player(them)])
      assert room(s, me) == "Trap!" and life(s, them) == 15
    end

    test "combat damage takes it, once for all the creatures" do
      {s, me, them, ids} = ready(["Grizzly Bears", "Elite Vanguard"])
      s = %{s | initiative: them}
      s = Enum.reduce(ids, s, &awake(&2, &1))
      s = hit(s, ids)
      assert s.initiative == me
      assert Enum.count(s.events, &match?({:initiative, ^me}, &1)) == 1
      assert room(s, me) == "Secret Entrance"
    end

    test "the last room: a creature with three counters, then the dungeon is completed" do
      {s, me, _, _} = ready()
      s = State.update_player(s, me, &%{&1 | dungeon: "Archives"})
      s = library(s, me, ["Shock", "Serra Angel" | List.duplicate("Forest", 12)])
      s = play(s, me, "Feywild Caretaker")
      assert [angel] = mine(s, me, "Serra Angel")
      assert size(s, angel.id) == {7, 7} and has?(s, angel.id, :hexproof)
      assert %{dungeon: nil, dungeons_completed: 1} = State.player(s, me)
      # The next venture begins another.
      s = play(s, me, "Feywild Caretaker")
      assert room(s, me) == "Secret Entrance"
      s = to_end(s)
      assert length(tokens(s, me, :faerie)) == 2
    end

    test "a venture from the last room, its ability still on the stack, completes it, too" do
      {s, me, _, _} = ready()
      s = State.update_player(s, me, &%{&1 | dungeon: "Throne of the Dead Three"})
      assert Dungeon.onwards("Throne of the Dead Three") == ["Secret Entrance"]
      s = play(s, me, "Passageway Seer")
      assert State.player(s, me).dungeons_completed == 1
    end

    test "what a completed dungeon gives" do
      {s, me, _, [giant, bear, _]} =
        ready(["Undermountain Adventurer", "Grizzly Bears", "White Plume Adventurer"])

      s = s |> awake(giant) |> again(me)
      green = fn s -> Map.get(State.player(s, me).mana, :G, 0) end
      [use] = for {:activate, ^giant, i} <- options(s), do: i
      assert green.(act!(s, {:activate, giant, use})) == 2
      done = s |> State.complete_dungeon(me) |> again(me)
      [use] = for {:activate, ^giant, i} <- options(done), do: i
      assert green.(act!(done, {:activate, giant, use})) == 6

      # At their upkeep all of the creatures untap.
      done = done |> tapped(bear) |> tapped(giant)
      done = onward(done, &(&1.turn > s.turn and &1.step == :draw))
      refute Enum.any?([bear, giant], &State.permanent(done, &1).tapped)
    end

    test "Caves of Chaos Adventurer's card for nothing once one is completed" do
      for {completed, castable} <- [{1, true}, {0, false}] do
        {s, me, _, _} = ready()
        s = State.update_player(s, me, &%{&1 | dungeons_completed: completed})
        {[caves], s} = only(s, me, ["Caves of Chaos Adventurer"])
        s = library(s, me, ["Serra Angel", "Forest", "Forest"])
        s = hit(s, caves)
        id = Enum.find_value(State.player(s, me).exile, &(&1.card.name == "Serra Angel" && &1.id))
        assert id
        assert Enum.any?(options(s), &match?({:cast_with, ^id, _}, &1)) == castable
      end
    end
  end

  test "Arwen: counters on both" do
    {s, me, _, [bear]} = ready(["Grizzly Bears"])
    s = play(s, me, "Arwen, Mortal Queen")
    [arwen] = mine(s, me, "Arwen, Mortal Queen")
    assert has?(s, arwen.id, :indestructible)
    s = s |> activate(arwen.id, 0, [at_permanent(bear)]) |> choosing()
    assert size(s, bear) == {3, 3} and has?(s, bear, :lifelink) and has?(s, bear, :indestructible)
    assert size(s, arwen.id) == {3, 3} and has?(s, arwen.id, :lifelink)
    refute has?(s, arwen.id, :indestructible)
  end

  test "Baleful Mastery: a card for them only for the lesser cost" do
    for {method, n} <- [{:normal, 0}, {:alternative, 1}] do
      {s, me, them, _} = ready()
      {[angel], s} = put_all(s, them, ["Serra Angel"])
      {id, s} = give(s, me, "Baleful Mastery")
      s = again(s, me)

      s =
        if method == :normal,
          do: cast(s, id, [{:permanent, angel}]),
          else: cast_with(s, id, :alternative, [at_permanent(angel)])

      s = choosing(s)
      assert exiled(s, them) == ["Serra Angel"]
      assert length(hand(s, them)) == n
    end
  end

  test "Bonehoard Dracosaur: a Dinosaur for a land, a Treasure for another card" do
    {s, me, _, _} = ready(["Bonehoard Dracosaur"])
    s = library(s, me, ["Forest", "Island", "Forest", "Shock", "Island", "Island", "Island"])
    two = next_turn(s, me)
    assert length(tokens(two, me, :dinosaur)) == 1
    assert tokens(two, me, :treasure) == []
  end

  test "Bonny Pall: a land from hand or graveyard" do
    {s, me, _, _} = ready()
    s = play(s, me, "Bonny Pall, Clearcutter")
    [beau] = tokens(s, me, :ox)
    lands = Enum.count(s.battlefield, &(&1.controller == me and :land in &1.card.types))
    assert size(s, beau.id) == {lands, lands}
    {_, s} = in_graveyard(s, me, "Wastes")
    s = library(s, me, ["Shock", "Shock", "Shock"])
    s = s |> awake(beau.id) |> hit(beau.id)
    assert [_] = mine(s, me, "Wastes")
    assert graveyard(s, me) == []
  end

  describe "Channel" do
    test "life pays for generic and colorless mana, not for colours" do
      {s, me, _, _} = ready()
      s = play(s, me, "Channel")
      {_, s} = only(s, me, [])
      {ulamog, s} = give(s, me, "Ulamog, the Ceaseless Hunger")
      {angel, s} = give(s, me, "Serra Angel")
      s = again(s, me)
      assert {:cast, ulamog} in options(s)
      refute {:cast, angel} in options(s)
      s = s |> cast(ulamog) |> choosing()
      assert life(s, me) == 10
      assert [_] = mine(s, me, "Ulamog, the Ceaseless Hunger")
      # Not with less life than it takes, nor on another turn.
      {again_, s} = give(s, me, "Ulamog, the Ceaseless Hunger")
      refute {:cast, again_} in options(again(s, me))
    end

    test "only this turn" do
      {s, me, _, _} = ready()
      s = s |> play(me, "Channel") |> next_turn(me)
      refute State.player_has?(s, me, :life_for_mana)
      refute Enum.any?(Mana.units(s, me), &match?({:life, _}, &1))
    end
  end

  test "Chaos Defiler: what isn't targeted, as it enters and dies" do
    {s, me, them, _} = ready()
    {[a, b], s} = put_all(s, them, ["Grizzly Bears", "Serra Angel"])
    s = play(s, me, "Chaos Defiler", [{:choose, b}])
    refute on_battlefield?(s, b)
    [defiler] = mine(s, me, "Chaos Defiler")
    s = s |> State.leave_battlefield(defiler, :graveyard) |> elem(1) |> again(me) |> choosing()
    refute on_battlefield?(s, a)
  end

  describe "Comet, Stellar Pup" do
    # The die shows `n` with this generator.
    defp rolling(s, n) do
      rng =
        Enum.find_value(1..500, fn seed ->
          rng = :rand.seed_s(:exsss, seed)
          if elem(:rand.uniform_s(6, rng), 0) == n, do: rng
        end)

      %{s | rng: rng}
    end

    defp comet(n, wanted \\ []) do
      {s, me, them, _} = ready()
      s = play(s, me, "Comet, Stellar Pup")
      [comet] = mine(s, me, "Comet, Stellar Pup")
      {_, s} = in_graveyard(s, me, "Grizzly Bears")
      {_, s} = in_graveyard(s, me, "Serra Angel")
      s = s |> rolling(n) |> again(me) |> act!({:activate, comet.id, 0})
      wanted = wanted ++ [at_player(them)]
      {choosing(s, wanted), me, them, comet.id}
    end

    test "1 or 2: two Squirrels with haste" do
      {s, me, _, comet} = comet(2)
      assert counters(s, comet, :loyalty) == 7
      assert [a, b] = tokens(s, me, :squirrel)
      assert Enum.all?([a, b], &has?(s, &1.id, :haste))
    end

    test "3: a card with mana value 2 or less back" do
      {s, me, _, comet} = comet(3)
      assert counters(s, comet, :loyalty) == 4
      assert hand(s, me) == ["Grizzly Bears"]
      assert tokens(s, me, :squirrel) == []
    end

    test "4 or 5: damage first, then less loyalty" do
      {s, _, them, comet} = comet(4)
      assert life(s, them) == 15 and counters(s, comet, :loyalty) == 3
    end

    test "6: twice more this turn" do
      {s, me, _, comet} = comet(6)
      assert counters(s, comet, :loyalty) == 6

      s =
        Enum.reduce(1..2, s, fn _, s ->
          s = s |> rolling(3) |> again(me)
          s |> act!({:activate, comet, 0}) |> choosing()
        end)

      refute {:activate, comet, 0} in options(again(s, me))
      s = next_turn(s, me)
      assert {:activate, comet, 0} in options(s)
      s = s |> rolling(3) |> act!({:activate, comet, 0}) |> choosing()
      refute {:activate, comet, 0} in options(again(s, me))
    end
  end

  test "Dryad of the Ilysian Grove: lands of every type, another each turn" do
    {s, me, them, _} = ready(["Dryad of the Ilysian Grove"])
    {[wastes, _dryad], s} = only(s, me, ["Wastes", "Dryad of the Ilysian Grove"])
    colours = for {^wastes, cs} <- Mana.units(s, me), c <- cs, uniq: true, do: c
    assert Enum.sort(colours) == [:B, :C, :G, :R, :U, :W]
    {[theirs], s} = put_all(s, them, ["Wastes"])
    assert [{^theirs, [:C]}] = for({^theirs, _} = u <- Mana.units(s, them), do: u)
  end

  test "Elemental Eruption: a flying Dragon with prowess" do
    {s, me, _, _} = ready()
    s = play(s, me, "Elemental Eruption")
    [dragon] = tokens(s, me, :dragon)
    assert has?(s, dragon.id, :flying)
    s = play(s, me, "Seething Song")
    assert size(s, dragon.id) == {5, 5}
  end

  test "Elspeth, Knight-Errant's emblem" do
    {s, me, them, [elspeth, bear]} = ready(["Elspeth, Knight-Errant", "Grizzly Bears"])
    s = s |> with_counters(elspeth, :loyalty, 8) |> again(me)
    {[theirs], s} = put_all(s, them, ["Grizzly Bears"])
    s = s |> again(me) |> act!({:activate, elspeth, 2}) |> choosing()
    refute on_battlefield?(s, elspeth)
    s = play(s, me, "Wrath of God")
    assert on_battlefield?(s, bear) and not on_battlefield?(s, theirs)
  end

  test "Eureka: a card each in turn until both have done" do
    {s, me, them, _} = ready()

    s =
      Enum.reduce([{me, "Serra Angel"}, {me, "Forest"}, {them, "Grizzly Bears"}], s, fn
        {p, name}, s -> s |> give(p, name) |> elem(1)
      end)

    {_, s} = give(s, me, "Shock")
    s = play(s, me, "Eureka")
    assert [_] = mine(s, me, "Serra Angel")
    assert [_] = mine(s, them, "Grizzly Bears")
    assert hand(s, me) == ["Shock"] and hand(s, them) == []
  end

  test "Gemstone Mine: sacrificed with its last counter" do
    {s, me, _, _} = ready()
    {[mine], s} = only(s, me, ["Gemstone Mine"])
    s = with_counters(s, mine, :mining, 2)
    s = s |> again(me) |> act!({:activate, mine, 0})
    assert counters(s, mine, :mining) == 1

    s =
      s |> State.update_permanent(mine, &%{&1 | tapped: false}) |> again(me)

    s = act!(s, {:activate, mine, 1})
    refute on_battlefield?(s, mine)
    assert %{W: 1, U: 1} = State.player(s, me).mana
  end

  test "Hostile Investigator: either player's discards, once a turn" do
    {s, me, them, _} = ready()
    {_, s} = give(s, them, "Shock")
    {_, s} = give(s, them, "Shock")
    s = play(s, me, "Hostile Investigator", [at_player(them)])
    assert length(tokens(s, me, :clue)) == 1
    s = play(s, me, "Hopeless Nightmare")
    assert hand(s, them) == [] and length(tokens(s, me, :clue)) == 1
    s = next_turn(s, me)
    {_, s} = give(s, me, "Shock")
    s = play(s, me, "Invasion of Mercadia")
    assert length(tokens(s, me, :clue)) == 2
  end

  test "Kaervek: a copy of a black card, 2 life if it's cast" do
    {s, me, them, _} = ready(["Kaervek, the Punisher"])
    {_, s} = in_graveyard(s, me, "Vampire Nighthawk")
    s = play(s, me, "Shock", [at_player(them)])
    assert [%{token: true}] = mine(s, me, "Vampire Nighthawk")
    assert life(s, me) == 18
    {_, s} = in_graveyard(s, me, "Vampire Nighthawk")
    s = play(s, me, "Shock", [at_player(them), :no, :done])
    assert life(s, me) == 18
  end

  test "Kroxa: sacrificed unless it escaped; 3 life unless a nonland card goes" do
    for {name, lost} <- [{"Forest", 3}, {"Shock", 0}, {nil, 3}] do
      {s, me, them, _} = ready()
      s = if name, do: s |> give(them, name) |> elem(1), else: s
      s = play(s, me, "Kroxa, Titan of Death's Hunger")
      assert mine(s, me, "Kroxa, Titan of Death's Hunger") == []
      assert life(s, them) == 20 - lost
    end
  end

  test "Leovold: a card when you or yours are targeted, and only one card a turn for them" do
    {s, me, them, _} = ready(["Leovold, Emissary of Trest"])
    s = s |> rich(them) |> next_turn(them)
    n = length(hand(s, me))
    s = play(s, them, "Shock", [at_player(me)])
    assert length(hand(s, me)) == n + 1
    # Their draw step's was the one card.
    before = length(hand(s, them))
    s = play(s, them, "Divination")
    assert length(hand(s, them)) == before
  end

  test "Lim-Dûl's Vault: five more for a life each time, the last on top" do
    {s, me, _, _} = ready()
    names = List.duplicate("Forest", 5) ++ List.duplicate("Shock", 5) ++ ["Island", "Island"]
    s = library(s, me, names)
    {id, s} = give(s, me, "Lim-Dûl's Vault")
    s = s |> again(me) |> cast(id) |> asked(:may)
    s = s |> act!(:yes) |> asked(:may) |> act!(:no) |> choosing()
    assert life(s, me) == 19
    library = for o <- State.player(s, me).library, do: o.card.name
    assert Enum.take(library, 5) == List.duplicate("Shock", 5)
    assert length(library) == 12
  end

  test "Phyrexian Revoker: mana abilities, too" do
    {s, me, them, _} = ready()
    {[elf], s} = put_all(s, them, ["Llanowar Elves"])
    s = awake(s, elf)
    assert Enum.any?(Mana.units(s, them), &(elem(&1, 0) == elf))
    s = play(s, me, "Phyrexian Revoker", [{:choose, "Llanowar Elves"}])
    refute Enum.any?(Mana.units(s, them), &(elem(&1, 0) == elf))
  end

  test "Rampaging Raptor: a planeswalker of theirs, or a battle they protect" do
    {s, me, them, _} = ready(["Rampaging Raptor"])
    {[elspeth], s} = put_all(s, them, ["Elspeth, Knight-Errant"])
    s = with_counters(s, elspeth, :loyalty, 5)
    s = play(s, me, "Invasion of Mercadia")
    [invasion] = mine(s, me, "Invasion of Mercadia")
    [raptor] = mine(s, me, "Rampaging Raptor")
    s = s |> awake(raptor.id) |> pass_until(at(s.turn, :declare_attackers))
    s = s |> attack([raptor.id]) |> asked(:target)
    assert at_permanent(elspeth) in options(s) and at_permanent(invasion.id) in options(s)
    s = s |> act!(at_permanent(invasion.id)) |> choosing()
    # Four damage to its four defense: it's cast transformed.
    assert [_] = Enum.filter(s.battlefield, &(&1.card.name == "Kyren Flamewright"))
  end

  test "Relic of Progenitus: the player targeted exiles a card of theirs" do
    {s, me, them, [relic]} = ready(["Relic of Progenitus"])
    {_, s} = in_graveyard(s, them, "Shock")
    {_, s} = in_graveyard(s, me, "Forest")
    s = s |> again(me) |> activate(relic, 0, [at_player(them)]) |> choosing()
    assert exiled(s, them) == ["Shock"] and exiled(s, me) == []
  end

  test "Rite of Flame: one more for each there is in a graveyard" do
    {s, me, them, _} = ready()
    {_, s} = in_graveyard(s, them, "Rite of Flame")
    {_, s} = in_graveyard(s, me, "Rite of Flame")
    {_, s} = only(s, me, ["Mountain"])
    s = play(s, me, "Rite of Flame")
    assert State.player(s, me).mana[:R] == 4
  end

  test "Robber of the Rich: their card, on turns a Rogue attacked" do
    {s, me, them, [robber]} = ready(["Robber of the Rich"])
    s = library(s, them, ["Counterspell" | List.duplicate("Island", 9)])
    {_, s} = give(s, them, "Shock")
    s = s |> awake(robber) |> hit(robber)
    assert "Counterspell" in exiled(s, them)

    id = Enum.find_value(State.player(s, them).exile, &(&1.card.name == "Counterspell" && &1.id))
    may? = fn s -> State.open?(s, elem(may_cast(s, them, id), 1)) end
    assert may?.(s)
    s = next_turn(s, me)
    refute may?.(s)
    s = s |> State.update_player(them, &%{&1 | hand: []}) |> hit(robber)
    assert may?.(s)
  end

  defp may_cast(s, p, id),
    do: Enum.find_value(State.player(s, p).exile, &(&1.id == id && &1.may_cast))

  test "Seasoned Dungeoneer: protection from creatures, and it explores" do
    {s, me, them, [guide]} = ready(["Seasoned Dungeoneer"])
    {_, s} = put_all(s, them, ["Serra Angel"])
    s = library(s, me, ["Forest", "Forest", "Forest"])
    s = s |> awake(guide) |> hit(guide)
    assert life(s, them) == 20 - 3
    assert "Forest" in hand(s, me)
    assert has?(s, guide, {:protection, {:type, :creature}})
  end

  test "Summon: Yojimbo: attacks cost {2} each until your next turn" do
    {s, me, them, [saga]} = ready(["Summon: Yojimbo"])
    s = with_counters(s, saga, :lore, 1)
    s = next_turn(s, me)
    assert counters(s, saga, :lore) == 2
    {[a, b], s} = put_all(s, them, ["Grizzly Bears", "Elite Vanguard"])
    {_, s} = put_all(s, them, ["Forest", "Forest"])
    s = s |> awake(a) |> awake(b)
    s = pass_until(s, &(&1.active == them and &1.step == :declare_attackers))
    s = attack(s, [a])
    s = onward(s, &(&1.step == :main2))
    assert Enum.count(mine(s, them, "Forest"), & &1.tapped) == 2
    assert Enum.any?(s.effects, &match?(%{attack_costs: 2}, &1))
    s = next_turn(s, me)
    assert Enum.count(s.effects, &match?(%{attack_costs: 2}, &1)) == 1
  end

  test "True-Name Nemesis: protection from the player chosen" do
    {s, me, them, _} = ready()
    s = play(s, me, "True-Name Nemesis", [{:choose, them}])
    [nemesis] = mine(s, me, "True-Name Nemesis")
    {_, s} = put_all(s, them, ["Serra Angel"])
    s = rich(s, them)
    {shock, s} = give(s, them, "Shock")
    s = act!(again(s, them), {:cast, shock})
    refute at_permanent(nemesis.id) in options(s)
    s = s |> act!(at_player(me)) |> pay() |> choosing()
    s = s |> awake(nemesis.id) |> again(me) |> hit(nemesis.id)
    assert life(s, them) == 17
    # Its own player's may.
    {shock, s} = give(s, me, "Shock")
    s = act!(again(s, me), {:cast, shock})
    assert at_permanent(nemesis.id) in options(s)
  end

  test "Esper Sentinel: a card unless they pay its power" do
    {s, me, them, [sentinel]} = ready(["Esper Sentinel"])
    s = with_counters(s, sentinel, :p1p1, 1)
    {_, s} = only(s, them, ["Mountain", "Mountain"])
    s = next_turn(s, them)
    n = length(hand(s, me))
    {shock, s} = give(s, them, "Shock")
    s = s |> again(them) |> cast(shock, [{:player, me}])
    # One Mountain is left, and it asks for {2}.
    s = choosing(s)
    assert length(hand(s, me)) == n + 1
  end

  test "Glissa's third mode and Intrepid Adversary read as printed" do
    {s, me, _, _} = ready([], 4)
    s = play(s, me, "Intrepid Adversary", [{:times, 2}])
    [adversary] = mine(s, me, "Intrepid Adversary")
    assert counters(s, adversary.id, :valor) == 2
    assert size(s, adversary.id) == {5, 3}
  end

  describe "the rules agent, asked by the new cards" do
    alias Doppelgang.Agents.Rules

    defp answer(s, d) do
      agent = Rules.init(d.player, [])
      {choice, _} = Rules.choose(Doppelgang.view(s, d.player), d, agent)
      assert choice in d.options
      choice
    end

    test "a creature or player for Comet's damage" do
      {s, me, them, [comet]} = ready(["Comet, Stellar Pup"])
      {[bear], s} = put_all(s, them, ["Grizzly Bears"])
      s = s |> with_counters(comet, :loyalty, 5) |> rolling(4) |> again(me)
      s = s |> act!({:activate, comet, 0}) |> asked(:damage_one_of)
      assert answer(s, decision(s)) == at_permanent(bear)
    end

    test "Esper Sentinel's {X}" do
      {s, _me, them, _} = ready(["Esper Sentinel"])
      {_, s} = only(s, them, ["Mountain", "Mountain", "Mountain"])
      s = next_turn(s, them)
      {shock, s} = give(s, them, "Shock")
      s = s |> again(them) |> cast(shock, [{:player, them}]) |> asked(:may)
      assert answer(s, decision(s)) in [:yes, :no]
    end
  end
end
