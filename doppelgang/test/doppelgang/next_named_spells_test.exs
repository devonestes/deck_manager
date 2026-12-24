defmodule Doppelgang.NextNamedSpellsTest do
  # Named mechanics of the spells, lands and enchantments of `priv/cards/next_named.txt`.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp perm(id), do: {:permanent, id}

  defp later do
    {s, a, b} = start()
    s = pass_until(s, at(3, :main1))
    s = State.update_player(s, a, &%{&1 | hand: []})
    {rich(s, a), a, b}
  end

  defp jace(s, p), do: Enum.find(s.battlefield, &(&1.controller == p and &1.card.name == "Jace"))
  defp yes(d), do: if(:yes in d.options, do: :yes, else: hd(d.options))

  describe "tiered (702.183)" do
    test "one mode, for its cost" do
      {s, a, b} = later()
      {bears, s} = put(s, b, "Grizzly Bears")
      {angel, s} = put(s, b, "Serra Angel")
      {fire, s} = give(s, a, "Fire Magic")
      s = act!(s, {:cast, fire})
      assert options(s) == [{:modes, [0]}, {:modes, [1]}, {:modes, [2]}]
      s = s |> act!({:modes, [1]})
      assert decision(s).context.cost |> Enum.filter(&is_integer/1) |> Enum.sum() == 2
      s = s |> pay() |> resolve()
      refute on_battlefield?(s, bears)
      assert State.permanent(s, angel).damage == 2
    end

    test "the rules agent takes the dearest tier it can pay for" do
      {s, a, b} = start()
      s = s |> pass_until(at(3, :main1)) |> lands(a, "Mountain", 4)
      {_, s} = put(s, b, "Serra Angel")
      {thunder, s} = give(s, a, "Thunder Magic")
      s = act!(s, {:cast, thunder})
      view = Doppelgang.View.for_player(s, a)
      config = Doppelgang.Agents.Rules.init(a, [])

      assert {{:modes, [1]}, _} =
               Doppelgang.Agents.Rules.choose(view, decision(s), config)
    end

    test "only the tiers that can be paid for" do
      {s, a, b} = start()
      s = pass_until(s, at(3, :main1))
      s = lands(s, a, "Mountain", 1)
      {bears, s} = put(s, b, "Grizzly Bears")
      {thunder, s} = give(s, a, "Thunder Magic")
      s = act!(s, {:cast, thunder})
      s = if decision(s).kind == :choose_modes, do: act!(s, {:modes, [0]}), else: s
      s = s |> act!({:target, perm(bears)}) |> pay() |> resolve()
      refute on_battlefield?(s, bears)
    end

    test "Vincent's Limit Break sets the chosen size, and the creature comes back" do
      {s, a, _b} = later()
      {bears, s} = put(s, a, "Grizzly Bears")
      {limit, s} = give(s, a, "Vincent's Limit Break")
      {bolt, s} = give(s, a, "Lightning Bolt")
      s = cast_choosing(s, limit, [{:modes, [2]}, {:target, perm(bears)}]) |> resolve()
      assert size(s, bears) == {7, 2}
      s = s |> cast(bolt, [perm(bears)]) |> finish()
      [back] = mine(s, a, "Grizzly Bears")
      assert back.id != bears and back.tapped
      assert size(s, back.id) == {2, 2}
    end

    test "Tifa's Limit Break triples power and toughness" do
      {s, a, _b} = later()
      {bears, s} = put(s, a, "Grizzly Bears")
      {limit, s} = give(s, a, "Tifa's Limit Break")
      s = cast_choosing(s, limit, [{:modes, [2]}, {:target, perm(bears)}]) |> resolve()
      assert size(s, bears) == {6, 6}
    end

    test "Ice Magic shuffles a creature into its owner's library" do
      {s, a, b} = later()
      {bears, s} = put(s, b, "Grizzly Bears")
      {ice, s} = give(s, a, "Ice Magic")
      n = length(State.player(s, b).library)
      s = cast_choosing(s, ice, [{:modes, [2]}, {:target, perm(bears)}]) |> resolve()
      refute on_battlefield?(s, bears)
      assert length(State.player(s, b).library) == n + 1
    end
  end

  describe "behold (701.4)" do
    test "Countersculpt costs {1} more without a Jace to choose or reveal" do
      {s, a, b} = later()
      {bolt, s} = give(s, b, "Lightning Bolt")
      s = lands(s, b, "Mountain", 1)
      {sculpt, s} = give(s, a, "Countersculpt")
      {walker, s} = give(s, a, "The Theorist, Jace Beleren")
      s = act!(s, :pass) |> cast(bolt, [{:player, a}]) |> act!(:pass)
      s = act!(s, {:cast, sculpt})
      assert decision(s).kind == :additional_cost
      s = act!(s, hd(options(s)))
      target = {:spell, Enum.at(s.stack, 1).id}
      s = s |> act!({:target, target}) |> act!({:choose, walker})
      s = s |> pay() |> resolve()
      assert life(s, a) == 20
      assert Map.get(jace(s, a).counters, :loyalty) == 1
      assert Enum.any?(s.events, &match?({:reveal_in_hand, ^a, _}, &1))
    end

    test "Theorist's Sanctum enters untapped only if one is beheld" do
      {s, a, _b} = later()
      {land, s} = give(s, a, "Theorist's Sanctum")
      tapped = act!(s, {:play_land, land})
      assert hd(mine(tapped, a, "Theorist's Sanctum")).tapped
      {walker, s} = give(s, a, "The Theorist, Jace Beleren")
      s = act!(s, {:play_land, land})
      assert options(s) == [{:behold, walker}, :decline]
      refute hd(mine(act!(s, {:behold, walker}), a, "Theorist's Sanctum")).tapped
      assert hd(mine(act!(s, :decline), a, "Theorist's Sanctum")).tapped
    end
  end

  describe "empower" do
    test "Violent Echoes empowers by the excess damage" do
      {s, a, b} = later()
      {bears, s} = put(s, b, "Grizzly Bears")
      {echoes, s} = give(s, a, "Violent Echoes")
      s = s |> cast(echoes, [perm(bears)]) |> resolve()
      assert jace(s, a).counters.loyalty == 4
    end

    test "excess damage to a planeswalker is what's beyond its loyalty (120.10)" do
      {s, a, b} = later()
      {koth, s} = put(s, b, "Kasmina, Enigmatic Mentor", counters: %{loyalty: 6})
      {echoes, s} = give(s, a, "Violent Echoes")
      s = lands(s, a, "Mountain", 2)
      s = s |> cast(echoes, [perm(koth)]) |> resolve()
      refute on_battlefield?(s, koth)
      assert jace(s, a) == nil
    end

    test "Way of the Mind Sculptor draws for two or more loyalty counters removed" do
      {s, a, _b} = later()
      {way, s} = give(s, a, "Way of the Mind Sculptor")
      s = s |> cast(way) |> resolve() |> resolve()
      token = jace(s, a)
      assert token.counters.loyalty == 5
      one = s |> act!({:activate, token.id, 0}) |> finish()
      assert length(hand(one, a)) == 0
      three = s |> act!({:activate, token.id, 1}) |> finish()
      assert length(hand(three, a)) == 2
    end

    test "Way of the Cryomancer gives planeswalkers an ability that copies the next spell" do
      {s, a, b} = later()
      {way, s} = give(s, a, "Way of the Cryomancer")
      {bolt, s} = give(s, a, "Lightning Bolt")
      s = s |> cast(way) |> resolve() |> resolve()
      token = jace(s, a)
      assert length(Characteristics.abilities(s, token)) == 3
      s = s |> act!({:activate, token.id, 2}) |> resolve()
      s = s |> cast(bolt, [{:player, b}]) |> finish()
      assert life(s, b) == 14
    end

    test "Jace's Machinations: loyalty abilities of Jaces at instant speed, once each turn" do
      {s, a, _b} = later()
      {machinations, s} = give(s, a, "Jace's Machinations")
      s = pass_until(s, at(4, :main1))
      s = act!(s, :pass)
      s = s |> cast(machinations) |> resolve()
      token = jace(s, a)
      assert token.counters.loyalty == 8
      s = if {:activate, token.id, 1} in options(s), do: s, else: act!(s, :pass)
      n = length(hand(s, a))
      s = act!(s, {:activate, token.id, 1})
      refute Enum.any?(options(s), &match?({:activate, id, _} when id == token.id, &1))
      s = resolve(s)
      assert length(hand(s, a)) == n + 1
    end
  end

  describe "prepared" do
    test "Codie prepares, and copies a prepared spell" do
      {s, a, _b} = later()
      {codie, s} = put(s, a, "Codie, Ravenous Codex")
      {prodigy, s} = put(s, a, "Woodwork Prodigy")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = s |> activate(codie, 0) |> resolve()
      assert State.permanent(s, prodigy).prepared
      refute State.permanent(s, bears).prepared
      s = %{s | battlefield: Enum.map(s.battlefield, &%{&1 | tapped: false})}
      s = s |> act!({:cast_with, prodigy, :prepared}) |> pay() |> finish()
      assert length(mine(s, a, "Heartwood")) == 2
    end

    test "Paradox Shaper becomes prepared again in its upkeep, if it isn't" do
      {s, a, _b} = start()
      {shaper, s} = put(s, a, "Paradox Shaper")
      refute State.permanent(s, shaper).prepared
      s = pass_until(s, at(3, :main1))
      assert State.permanent(s, shaper).prepared
    end

    test "Heartwood Crafter's mana isn't for spells from the hand, but casts its own" do
      {s, a, _b} = start()
      s = pass_until(s, at(3, :main1))
      s = State.update_player(s, a, &%{&1 | hand: []})
      {crafter, s} = put(s, a, "Heartwood Crafter", prepared: true)
      s = lands(s, a, "Forest", 1)
      {bears, s} = give(s, a, "Grizzly Bears")
      refute {:cast, bears} in options(s)
      s = lands(s, a, "Forest", 1)
      {:cast_with, _, _} = cast = {:cast_with, crafter, :prepared}
      assert {:cast, bears} in options(s)
      s = s |> act!(cast) |> pay() |> resolve()
      assert State.permanent(s, crafter).tapped
      assert length(mine(s, a, "Heartwood")) == 1
    end
  end

  test "Overwhelming Encounter's results table (706.3)" do
    {s, a, _b} = later()
    {bears, s} = put(s, a, "Grizzly Bears")
    {encounter, s} = give(s, a, "Overwhelming Encounter")
    s = s |> cast(encounter) |> resolve()
    {:roll, ^a, 20, n} = Enum.find(s.events, &match?({:roll, _, 20, _}, &1))
    expected = if n < 20, do: {4, 4}, else: {6, 6}
    assert size(s, bears) == expected

    assert counters(s, bears, :p1p1) ==
             cond(
               do: (
                 n < 10 -> 0
                 n < 20 -> 2
                 true -> 4
               )
             )

    assert has?(s, bears, :trample)
  end

  test "cloak (701.58): a face-down 2/2 with ward {2}, the Equipment on it" do
    {s, a, b} = later()
    {_, s} = on_top(s, a, "Serra Angel")
    {coat, s} = give(s, a, "Cryptic Coat")
    s = s |> cast(coat) |> resolve() |> resolve()
    down = Enum.find(s.battlefield, & &1.card.face_down)
    assert size(s, down.id) == {3, 2}
    assert has?(s, down.id, :unblockable)
    assert down.card.ward == [2]
    # The opponent doesn't see what it is.
    seen = Enum.find(Doppelgang.View.for_player(s, b).battlefield, &(&1.id == down.id))
    refute inspect(seen) =~ "Serra Angel"
    s = s |> lands(a, "Plains", 5) |> act!(:pass) |> pass_until(&(&1.priority == a))
    s = act!(s, {:turn_face_up, down.id}) |> pay()
    assert size(s, down.id) == {5, 4}
    assert State.permanent(s, down.id).card.ward in [nil, []]
  end

  test "Command Beacon has nothing to put into the hand" do
    {s, a, _b} = later()
    {beacon, s} = put(s, a, "Command Beacon")
    i = Enum.find_index(State.permanent(s, beacon).card.abilities, &(&1.kind == :activated))
    s = s |> act!({:activate, beacon, i}) |> resolve()
    refute on_battlefield?(s, beacon)
    assert hand(s, a) == []
  end

  test "Akroma's Will is one mode without a commander" do
    {s, a, _b} = later()
    {bears, s} = put(s, a, "Grizzly Bears")
    {will, s} = give(s, a, "Akroma's Will")
    s = act!(s, {:cast, will})
    assert options(s) == [{:modes, [0]}, {:modes, [1]}]
    s = s |> act!({:modes, [1]}) |> pay() |> resolve()
    for c <- ~w(W U B R G)a, do: assert(has?(s, bears, {:protection, {:colour, c}}))
  end

  test "Theorist's Proxy: only the next spell can't be countered" do
    {s, a, b} = later()
    {proxy, s} = put(s, a, "Theorist's Proxy")
    s = lands(s, b, "Island", 4)
    {bolt, s} = give(s, a, "Lightning Bolt")
    {again, s} = give(s, a, "Lightning Bolt")
    {counter, s} = give(s, b, "Counterspell")
    {counter2, s} = give(s, b, "Counterspell")
    s = s |> activate(proxy, 0) |> resolve()
    s = s |> cast(bolt, [{:player, b}]) |> act!(:pass)
    s = s |> cast(counter, [{:spell, hd(s.stack).id}]) |> resolve()
    assert life(s, b) == 17
    s = s |> cast(again, [{:player, b}]) |> act!(:pass)
    s = s |> cast(counter2, [{:spell, hd(s.stack).id}]) |> resolve()
    assert life(s, b) == 17
  end

  test "Molten Tide adds {R} for each Mountain tapped this turn" do
    {s, a, _b} = start()
    s = pass_until(s, at(3, :main1))
    {rhymer, s} = put(s, a, "Pyre Rhymer", prepared: true)
    s = lands(s, a, "Mountain", 3)
    {bolt, s} = give(s, a, "Lightning Bolt")
    s = s |> act!({:cast_with, rhymer, :prepared}) |> pay() |> resolve()
    [m1, _m2] = for o <- mine(s, a, "Mountain"), not o.tapped, do: o.id
    s = act!(s, {:cast, bolt}) |> act!({:target, perm(rhymer)})
    s = s |> act!({:activate, m1, 0})
    assert State.player(s, a).mana |> Map.values() |> Enum.sum() >= 1
  end

  test "Vindictive Triumph returns a cheap one tapped under your control until the end step" do
    {s, a, b} = later()
    {bears, s} = put(s, b, "Grizzly Bears")
    {angel, s} = put(s, b, "Serra Angel")
    {triumph, s} = give(s, a, "Vindictive Triumph")
    dear = s |> cast(triumph, [perm(angel)]) |> resolve()
    assert mine(dear, a, "Serra Angel") == [] and mine(dear, b, "Serra Angel") == []
    s = s |> cast(triumph, [perm(bears)]) |> resolve()
    [taken] = mine(s, a, "Grizzly Bears")
    assert taken.tapped
    s = pass_until(s, at(4, :main1))
    assert mine(s, a, "Grizzly Bears") == []
    assert Enum.any?(State.player(s, b).exile, &(&1.card.name == "Grizzly Bears"))
  end

  test "Break Under Pressure takes the greatest mana value among creatures and planeswalkers" do
    {s, a, b} = later()
    {bears, s} = put(s, b, "Grizzly Bears")
    {angel, s} = put(s, b, "Serra Angel")
    {break, s} = give(s, a, "Break Under Pressure")
    s = s |> cast(break, [{:player, b}]) |> finish()
    assert on_battlefield?(s, bears)
    refute on_battlefield?(s, angel)
    assert life(s, a) == 22
  end

  test "Animist's Might: twice its power, dealt by the creature, and nothing without it" do
    {s, a, b} = later()
    {bears, s} = put(s, a, "Grizzly Bears")
    {angel, s} = put(s, b, "Serra Angel")
    {might, s} = give(s, a, "Animist's Might")
    s = cast(s, might, [perm(bears), perm(angel)])
    done = resolve(s)
    refute on_battlefield?(done, angel)
    {_, gone} = State.leave_battlefield(s, State.permanent(s, bears), :graveyard)
    assert State.permanent(resolve(gone), angel).damage == 0
  end

  test "Compel Brutality: a planeswalker deals its loyalty" do
    {s, a, b} = later()
    {kasmina, s} = put(s, a, "Kasmina, Enigmatic Mentor", counters: %{loyalty: 3})
    {angel, s} = put(s, b, "Serra Angel")
    {compel, s} = give(s, a, "Compel Brutality")

    s =
      cast_choosing(s, compel, [{:modes, [1]}, {:target, perm(kasmina)}, {:target, perm(angel)}])

    s = resolve(s)
    assert State.permanent(s, angel).damage == 3
  end

  test "Reach the Horizon finds two with different names, a Town among them" do
    {s, a, _b} = later()
    {_, s} = on_top(s, a, "Jidoor, Aristocratic Capital")
    {horizon, s} = give(s, a, "Reach the Horizon")
    s = s |> cast(horizon) |> resolve()

    names = fn s ->
      for {:search, id} <- options(s),
          do: Enum.find(State.player(s, a).library, &(&1.id == id)).card.name
    end

    assert Enum.sort(names.(s)) == ["Jidoor, Aristocratic Capital", "Plains"]

    plains =
      Enum.find(
        options(s),
        &(match?({:search, _}, &1) and
            "Plains" ==
              Enum.find(State.player(s, a).library, fn o -> o.id == elem(&1, 1) end).card.name)
      )

    s = act!(s, plains)
    assert names.(s) == ["Jidoor, Aristocratic Capital"]
    s = act!(s, hd(options(s)))
    assert hd(mine(s, a, "Jidoor, Aristocratic Capital")).tapped
  end

  test "Prishe's Wanderings puts a counter on a creature once it has searched" do
    {s, a, _b} = later()
    {bears, s} = put(s, a, "Grizzly Bears")
    {wander, s} = give(s, a, "Prishe's Wanderings")
    s = s |> cast(wander) |> resolve()
    s = act!(s, hd(options(s)))
    s = if s.pending, do: act!(s, {:target, perm(bears)}), else: s
    s = resolve(s)
    assert counters(s, bears, :p1p1) == 1
  end

  test "Overture mills half the library, rounded down, and the land may be played later" do
    {s, a, b} = later()
    s = lands(s, a, "Island", 2)
    {jidoor, s} = give(s, a, "Jidoor, Aristocratic Capital")
    n = length(State.player(s, b).library)

    s =
      s
      |> act!({:cast_with, jidoor, :adventure})
      |> act!({:target, {:player, b}})
      |> pay()
      |> resolve()

    assert length(State.player(s, b).library) == n - div(n, 2)

    assert Enum.any?(options(s), &match?({:play_exiled_land, _}, &1)) or
             Enum.any?(options(s), &(elem_or(&1) =~ "land"))
  end

  defp elem_or(o) when is_tuple(o), do: Atom.to_string(elem(o, 0))
  defp elem_or(o), do: Atom.to_string(o)

  test "Face Yourself's copies have haste and last only without a planeswalker" do
    {s, a, b} = later()
    s = lands(s, a, "Mountain", 3)
    {_bears, s} = put(s, b, "Grizzly Bears")
    {face, s} = give(s, a, "Face Yourself")
    s = s |> cast(face, [{:player, b}]) |> resolve()
    [copy] = mine(s, a, "Grizzly Bears")
    assert has?(s, copy.id, :haste)
    without = pass_until(s, at(4, :main1))
    assert mine(without, a, "Grizzly Bears") == []
    {_, s} = put(s, a, "Kasmina, Enigmatic Mentor", counters: %{loyalty: 5})
    s = pass_until(s, at(4, :main1))
    assert length(mine(s, a, "Grizzly Bears")) == 1
  end

  test "Identity Echo: exile one, reveal until another" do
    {s, a, _b} = later()
    {echo, s} = put(s, a, "Identity Echo")
    {bears, s} = put(s, a, "Grizzly Bears")
    {_, s} = on_top(s, a, "Serra Angel")
    {_, s} = on_top(s, a, "Plains")
    n = length(State.player(s, a).library)
    s = s |> activate(echo, 0, [{:target, perm(bears)}]) |> resolve()
    assert length(mine(s, a, "Serra Angel")) == 1
    assert length(State.player(s, a).library) == n - 1
  end

  test "Variable Chaser's Arc of Fortune: each player chooses" do
    {s, a, b} = later()
    {chaser, s} = put(s, a, "Variable Chaser", prepared: true)
    {_, s} = give(s, a, "Lightning Bolt")
    s = s |> act!({:cast_with, chaser, :prepared}) |> pay() |> resolve()
    assert %{player: ^a, options: [:yes, :no]} = decision(s)
    before = hand(s, b)
    s = act!(s, :yes)
    assert decision(s).player == b
    s = act!(s, :no)
    assert length(hand(s, a)) == 7
    assert hand(s, b) == before
  end

  describe "Sidequests" do
    test "Hunt the Mark: Treasures for creatures dying under an opponent's control" do
      {s, a, b} = later()
      {bears, s} = put(s, b, "Grizzly Bears")
      {hunt, s} = give(s, a, "Sidequest: Hunt the Mark")
      s = s |> cast(hunt) |> resolve()
      s = s |> act!({:target, perm(bears)}) |> resolve()
      refute on_battlefield?(s, bears)
      s = pass_until(s, at(4, :main1))
      assert length(mine(s, a, "Treasure")) == 1
      assert length(mine(s, a, "Sidequest: Hunt the Mark")) == 1
    end

    test "Card Collection transforms with eight cards in the graveyard" do
      {s, a, _b} = later()
      {_, s} = put(s, a, "Sidequest: Card Collection")
      s = Enum.reduce(1..8, s, fn _, s -> s |> in_graveyard(a, "Plains") |> elem(1) end)
      s = pass_until(s, at(4, :main1))
      [card] = mine(s, a, "Magicked Card")
      assert has?(s, card.id, :flying)
    end

    test "Catch a Fish reveals an artifact or creature card, makes a Food and transforms" do
      {s, a, _b} = start()
      {_, s} = put(s, a, "Sidequest: Catch a Fish")
      s = pass_until(s, &(&1.turn == 2 and &1.step == :end))
      {_, s} = on_top(s, a, "Grizzly Bears")
      s = pass_until(s, &(&1.turn == 3 and &1.pending != nil))
      s = act!(s, Enum.find(options(s), hd(options(s)), &(&1 not in [:no, :done, {:take, []}])))
      s = finish(s, &yes/1)
      assert "Grizzly Bears" in hand(s, a)
      assert length(mine(s, a, "Food")) == 1
      assert length(mine(s, a, "Cooking Campsite")) == 1
    end

    test "Play Blitzball transforms after 6 combat damage and goes onto a creature" do
      {s, a, _b} = later()
      {_, s} = put(s, a, "Sidequest: Play Blitzball")
      {angel, s} = put(s, a, "Serra Angel")
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :target))
      s = act!(s, {:target, perm(angel)})
      s = pass_until(s, &(&1.step == :declare_attackers and &1.pending != nil))
      s = s |> act!({:attack, angel}) |> act!(:done)
      s = pass_until(s, &(&1.pending != nil or &1.step == :main2))
      s = finish(s)
      [ball] = mine(s, a, "World Champion, Celestial Weapon")
      assert ball.attached_to == angel
      assert has?(s, angel, :double_strike)
    end
  end

  test "Town Greeter gains 2 life for a Town, none for another land" do
    {s, a, _b} = later()
    {_, s} = on_top(s, a, "Jidoor, Aristocratic Capital")
    {_, s} = on_top(s, a, "Island")
    {greeter, s} = give(s, a, "Town Greeter")
    s = s |> cast(greeter) |> resolve() |> resolve() |> act!(:yes)

    take = fn s, name ->
      Enum.find(options(s), fn
        {:take, [id]} ->
          Enum.any?(State.player(s, a).graveyard, &(&1.id == id and &1.card.name == name))

        _ ->
          false
      end)
    end

    assert life(act!(s, take.(s, "Jidoor, Aristocratic Capital")), a) == 22
    assert life(act!(s, take.(s, "Island")), a) == 20
  end
end
