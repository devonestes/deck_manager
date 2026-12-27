defmodule Doppelgang.SetSpmTest do
  @moduledoc "Marvel's Spider-Man: the rules its cards brought, played out."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp ready(names \\ [], n \\ 3) do
    {s, me, them} = table()
    s = rich(s, me, n)
    {ids, s} = put_all(s, me, names)
    {s, me, them, ids}
  end

  defp at_permanent(id), do: {:target, {:permanent, id}}

  # Takes these answers as they come up, saying yes to the rest.
  defp choosing(s, wanted \\ []) do
    finish(s, fn d ->
      Enum.find(wanted, &(&1 in d.options)) ||
        if(:yes in d.options, do: :yes, else: something(d.options))
    end)
  end

  # The first thing to do rather than nothing.
  defp something(options),
    do: Enum.find(options, hd(options), &(&1 not in [:no, :done, :no_target, :decline]))

  defp play(s, me, name, wanted \\ []) do
    {id, s} = give(s, me, name)
    s |> act!({:cast, id}) |> choosing(wanted)
  end

  # On to a step, answering as `choosing/2` does.
  defp onward(s, stop?, wanted \\ []) do
    cond do
      s.stack == [] and s.pending == nil and stop?.(s) ->
        s

      s.pending != nil ->
        d = decision(s)

        answer =
          Enum.find(wanted, &(&1 in d.options)) ||
            if(:yes in d.options or d.kind == :block,
              do: hd(d.options),
              else: something(d.options)
            )

        s |> act!(answer) |> onward(stop?, wanted)

      true ->
        s |> act!(:pass) |> onward(stop?, wanted)
    end
  end

  defp hit(s, attackers, wanted \\ []) do
    s
    |> pass_until(at(s.turn, :declare_attackers))
    |> attack(List.wrap(attackers))
    |> onward(&(&1.step == :main2), wanted)
  end

  defp next_turn(s, me),
    do: onward(s, &(&1.turn > s.turn and &1.active == me and &1.step == :main1))

  defp tokens(s, p, type),
    do: for(o <- s.battlefield, o.token, o.controller == p, type in o.card.subtypes, do: o)

  # A card discarded this turn, as if by some effect.
  defp discarded(s, p, name) do
    {id, s} = give(s, p, name)
    State.discard(s, p, id) |> elem(1)
  end

  defp in_yard(s, p, name),
    do: Enum.find_value(State.player(s, p).graveyard, &(&1.card.name == name && &1.id))

  defp tapped(s, id), do: State.update_permanent(s, id, &%{&1 | tapped: true})

  describe "web-slinging (702.188)" do
    test "returns a tapped creature for the cost, and is known afterwards" do
      {s, me, _, [bear]} = ready(["Ordinary Bear"], 1)
      {spider, s} = give(s, me, "Scarlet Spider, Ben Reilly")
      refute {:cast_with, spider, :web_slinging} in options(s)
      s = tapped(s, bear)
      s = s |> act!({:cast_with, spider, :web_slinging}) |> choosing([{:return, bear}])
      assert "Ordinary Bear" in hand(s, me)
      [spider] = mine(s, me, "Scarlet Spider, Ben Reilly")
      # Ordinary Bear is worth 4.
      assert counters(s, spider.id, :p1p1) ==
               Doppelgang.Card.mana_value(Doppelgang.Card.get("Ordinary Bear"))
    end

    test "does what's said of it only when it was" do
      {s, me, _, [bear]} = ready(["Ordinary Bear"], 5)
      s = play(s, me, "Spiders-Man, Heroic Horde")
      assert tokens(s, me, :spider) == [] and life(s, me) == 20
      {second, s} = give(s, me, "Spiders-Man, Heroic Horde")
      s = tapped(s, bear)

      s =
        s
        |> act!({:cast_with, second, :web_slinging})
        |> choosing([{:return, bear}, {:keep, second}])

      assert length(tokens(s, me, :spider)) == 2 and life(s, me) == 23
    end
  end

  describe "mayhem (702.187)" do
    test "gives a land from the graveyard the turn it's discarded" do
      {s, me, _, []} = ready()
      {old, s} = in_graveyard(s, me, "Oscorp Industries")
      refute {:play_graveyard_land, old} in options(s)
      s = discarded(s, me, "Oscorp Industries")
      new = in_yard(s, me, "Oscorp Industries")
      s = s |> act!({:play_graveyard_land, new}) |> choosing()
      assert [_] = mine(s, me, "Oscorp Industries")
      assert life(s, me) == 18
    end

    test "of the Green Goblin's, for what each card costs less two" do
      {s, me, _, [norman]} = ready(["Norman Osborn"], 5)
      s = activate(s, norman, 0) |> finish()
      s = discarded(s, me, "Rough Rhino Cavalry")
      assert Enum.any?(options(s), &match?({:cast_with, _, :mayhem}, &1))
      s = pass_until(s, &(&1.turn == 3 and &1.step == :main1))
      refute Enum.any?(options(s), &match?({:cast_with, _, :mayhem}, &1))
    end

    test "Sandman's Quicksand spares your creatures" do
      for {way, survives?} <- [{:hand, false}, {:mayhem, true}] do
        {s, me, them, [mine]} = ready(["Boar-q-pine"])
        {theirs, s} = put(s, them, "Boar-q-pine")

        s =
          if way == :hand do
            play(s, me, "Sandman's Quicksand")
          else
            s = discarded(s, me, "Sandman's Quicksand")
            s |> act!({:cast_with, in_yard(s, me, "Sandman's Quicksand"), :mayhem}) |> choosing()
          end

        # (Casting it puts a counter on yours.)
        assert on_battlefield?(s, mine)
        assert size(s, mine) == {3, 3} == survives?
        refute on_battlefield?(s, theirs) and size(s, theirs) == {2, 2}
      end
    end

    test "the Goblin Glider is attached only from the graveyard" do
      {s, me, _, [bear]} = ready(["Ordinary Bear"])
      s = play(s, me, "Rocket-Powered Goblin Glider")
      [glider] = mine(s, me, "Rocket-Powered Goblin Glider")
      assert glider.attached_to == nil
      s = discarded(s, me, "Rocket-Powered Goblin Glider")
      card = in_yard(s, me, "Rocket-Powered Goblin Glider")
      s = s |> act!({:cast_with, card, :mayhem}) |> choosing([at_permanent(bear)])
      assert Enum.any?(mine(s, me, "Rocket-Powered Goblin Glider"), &(&1.attached_to == bear))
    end
  end

  describe "damage" do
    test "becomes counters on Anti-Venom, and on Nine Lives instead of damage to you" do
      {s, me, _, [venom]} = ready(["Anti-Venom, Horrifying Healer"])
      s = play(s, me, "Electro's Bolt", [at_permanent(venom)])
      assert counters(s, venom, :p1p1) == 4 and State.permanent(s, venom).damage == 0

      {s, me, them, [boar]} = ready(["Ordinary Bear"])
      {lives, s} = put(s, them, "Nine Lives", counters: %{incarnation: 6})
      s = hit(s, boar)
      assert life(s, them) == 20 and counters(s, lives, :incarnation) == 7
      # With nine it's exiled as its ability resolves, and the next loses the game.
      {_, s} = put(s, them, "Nine Lives", counters: %{incarnation: 9})

      s =
        Enum.reduce_while(1..20, s, fn _, s ->
          if s.result, do: {:halt, s}, else: {:cont, act!(s, hd(options(s)))}
        end)

      assert s.result.winner == me
    end

    test "to you is dealt to the creature With Great Power is on" do
      {s, me, them, [mine]} = ready(["Ordinary Bear"])
      {aura, s} = put(s, me, "With Great Power . . .", attached_to: mine)
      assert aura != nil
      {boar, s} = put(s, them, "Boar-q-pine")

      s =
        s
        |> pass_until(at(2, :declare_attackers))
        |> act!({:attack, boar})
        |> act!(:done)
        |> pass_until(&(&1.step == :main2))

      assert life(s, me) == 20 and State.permanent(s, mine).damage == 2
    end

    test "of combat is prevented for the turn, but for that of Spiders" do
      {s, me, them, [bear]} = ready(["Ordinary Bear"])
      s = play(s, me, "Tangle")
      s = hit(s, bear)
      assert life(s, them) == 20

      {s, me, them, [bear, spider]} = ready(["Ordinary Bear", "Radioactive Spider"])
      s = play(s, me, "Arachnogenesis")
      s = hit(s, [bear, spider])
      assert life(s, them) == 20 - elem(size(s, spider), 0)
      assert tokens(s, me, :spider) == []
    end

    test "can't be prevented, nor a spell countered, with Spider-Punk" do
      {s, me, them, [_, bear]} = ready(["Spider-Punk", "Ordinary Bear"])
      s = play(s, me, "Tangle")
      s = hit(s, bear)
      assert life(s, them) < 20
      {s, me, them, [_]} = ready(["Spider-Punk"])
      s = rich(s, them)
      {spell, s} = give(s, me, "Risky Research")
      s = s |> act!({:cast, spell}) |> pay()
      {sense, s} = give(s, them, "Spider-Sense")
      s = act!(s, :pass)
      n = length(hand(s, me))
      s = s |> act!({:cast, sense}) |> finish()
      assert length(hand(s, me)) == n + 2
    end

    test "in excess destroys an artifact, and Wisecrack turns a creature on itself" do
      {s, me, them, [mine]} = ready(["Rough Rhino Cavalry"])
      {[boar, rock], s} = put_all(s, them, ["Boar-q-pine", "Hot Dog Cart"])

      s =
        play(s, me, "Rhino's Rampage", [
          at_permanent(mine),
          at_permanent(boar),
          at_permanent(rock)
        ])

      refute on_battlefield?(s, boar) or on_battlefield?(s, rock)

      {s, me, them, []} = ready()
      {boar, s} = put(s, them, "Boar-q-pine")
      s = play(s, me, "Wisecrack", [at_permanent(boar)])
      refute on_battlefield?(s, boar)
      assert life(s, them) == 20
    end

    test "to a Spider destroys it" do
      {s, _, them, [slayer]} = ready(["Spider-Slayer, Hatred Honed"])
      {spider, s} = put(s, them, "Spiders-Man, Heroic Horde", counters: %{p1p1: 3})

      s =
        s
        |> pass_until(at(1, :declare_attackers))
        |> attack([slayer])
        |> block([{spider, slayer}])

      s = onward(s, &(&1.step == :main2))
      refute on_battlefield?(s, spider)
    end
  end

  describe "copies and what's left of the paid for" do
    test "Rite of Replication makes one, or five" do
      for {kick, n} <- [{:no_kick, 1}, {:kick, 5}] do
        {s, me, them, []} = ready([], 5)
        {bear, s} = put(s, them, "Ordinary Bear")
        s = play(s, me, "Rite of Replication", [kick, at_permanent(bear)])
        assert length(mine(s, me, "Ordinary Bear")) == n
      end
    end

    test "Venom draws for the creature sacrificed" do
      {s, me, _, [eddie, fodder]} = ready(["Eddie Brock", "Boar-q-pine"], 4)
      s = activate(s, eddie, 0) |> finish()
      n = length(hand(s, me))
      s = hit(s, eddie, [{:sacrifice, fodder}])
      # Boar-q-pine costs three, and a land is put onto the battlefield.
      assert length(hand(s, me)) == n + 3 - 1
    end
  end

  test "Lorthos taps and holds what's paid for only" do
    for {answer, held?} <- [{:yes, true}, {:no, false}] do
      {s, _, them, [lorthos]} = ready(["Lorthos, the Tidemaker"])
      {bear, s} = put(s, them, "Hot Dog Cart")
      s = s |> pass_until(at(1, :declare_attackers)) |> act!({:attack, lorthos}) |> act!(:done)

      s =
        onward(s, &(&1.turn == 2 and &1.step == :main1), [at_permanent(bear), answer, :no_target])

      assert State.permanent(s, bear).tapped == held?
    end
  end

  test "Mysterio's illusions go with him" do
    {s, me, _, [_]} = ready(["Electro, Assaulting Battery"], 6)
    s = play(s, me, "Mysterio, Master of Illusion")
    assert length(tokens(s, me, :illusion)) == 2
    [mysterio] = mine(s, me, "Mysterio, Master of Illusion")
    s = play(s, me, "Terminate", [at_permanent(mysterio.id)])
    assert tokens(s, me, :illusion) == []
  end

  test "Mister Negative exchanges life totals, and draws for what he lost" do
    {s, me, them, []} = ready([], 5)
    s = State.update_player(s, them, &%{&1 | life: 17})
    n = length(hand(s, me))
    s = play(s, me, "Mister Negative")
    assert life(s, me) == 17 and life(s, them) == 20
    assert length(hand(s, me)) == n + 3
  end

  test "Cheering Crowd: whoever's main phase it is may, and has the mana" do
    {s, me, them, [crowd]} = ready(["Cheering Crowd"])
    s = onward(s, &(&1.turn == 2 and &1.step == :main1))
    assert counters(s, crowd, :p1p1) == 1
    assert State.player(s, them).mana == %{C: 1} and State.player(s, me).mana == %{}
  end

  test "Superior Foes: only the last card exiled may be played" do
    {s, me, _, [_]} = ready(["Superior Foes of Spider-Man"], 7)
    {_, s} = on_top(s, me, "Taxi Driver")
    s = play(s, me, "Rough Rhino Cavalry")
    [first] = State.player(s, me).exile
    playable = fn s, id -> Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 1) == id)) end
    assert playable.(s, first.id)
    {_, s} = on_top(s, me, "Taxi Driver")
    s = play(s, me, "Rough Rhino Cavalry")
    [second] = State.player(s, me).exile -- [first]
    assert playable.(s, second.id) and not playable.(s, first.id)
  end

  test "The Soul Stone is harnessed for a creature" do
    {s, me, _, [stone, bear]} = ready(["The Soul Stone", "Ordinary Bear"], 5)
    {_, s} = in_graveyard(s, me, "Boar-q-pine")
    s = activate(s, stone, 1, [{:exile, bear}]) |> finish()
    refute on_battlefield?(s, bear)
    s = next_turn(s, me)
    assert [_] = mine(s, me, "Boar-q-pine")
  end

  test "The Spot gives back what he exiled" do
    {s, me, them, []} = ready([], 5)
    {rock, s} = put(s, them, "Hot Dog Cart")
    s = play(s, me, "The Spot, Living Portal", [at_permanent(rock)])
    refute on_battlefield?(s, rock)
    [spot] = mine(s, me, "The Spot, Living Portal")
    s = play(s, me, "Terminate", [at_permanent(spot.id)])
    assert "Hot Dog Cart" in hand(s, them)
    assert List.last(State.player(s, me).library).card.name == "The Spot, Living Portal"
  end

  test "Hydro-Man is a land till your next turn" do
    {s, me, _, [hydro]} = ready(["Hydro-Man, Fluid Felon"])
    s = onward(s, &(&1.turn == 2 and &1.step == :main1))
    assert Characteristics.types(s, State.permanent(s, hydro)) == [:land]
    s = onward(s, &(&1.turn == 3 and &1.step == :main1))
    assert :creature in Characteristics.types(s, State.permanent(s, hydro))
    assert State.permanent(s, hydro).controller == me
  end

  test "J. Jonah Jameson suspects a creature, whose menace is worth a Treasure" do
    {s, me, _, [bear]} = ready(["Ordinary Bear"])
    s = play(s, me, "J. Jonah Jameson", [at_permanent(bear)])
    assert has?(s, bear, :menace) and has?(s, bear, :cant_block)
    s = hit(s, bear)
    assert length(mine(s, me, "Treasure")) == 1
  end

  test "Spider-Man 2099 waits for the fourth turn" do
    {s, me, _, []} = ready()

    for {turn, can} <- [{1, false}, {5, false}, {7, true}], reduce: s do
      s ->
        s = onward(s, &(&1.turn >= turn and &1.active == me and &1.step == :main1))
        {id, given} = give(s, me, "Spider-Man 2099")
        assert {:cast, id} in options(given) == can
        s
    end
  end

  test "Savage Beating is for your combat" do
    {s, me, _, []} = ready()
    {id, s} = give(s, me, "Savage Beating")
    refute {:cast, id} in options(s)
    s = pass_until(s, &(&1.step == :beginning_of_combat))
    assert {:cast, id} in options(s)
  end

  test "what's put in a graveyard is exiled with Rest in Peace, a spell too" do
    {s, me, _, [bear]} = ready(["Ordinary Bear"])
    s = play(s, me, "Rest in Peace")
    s = play(s, me, "Scorpion's Sting", [at_permanent(bear)])
    s = play(s, me, "Terminate", [at_permanent(bear)])
    assert State.player(s, me).graveyard == []
  end

  test "Selfless Police Captain leaves the counters he has; Costume Closet hands them out" do
    {s, me, _, [bear, closet]} = ready(["Ordinary Bear", "Costume Closet"])
    s = State.update_permanent(s, closet, &%{&1 | counters: %{p1p1: 2}})
    s = play(s, me, "Selfless Police Captain")
    [captain] = mine(s, me, "Selfless Police Captain")
    s = activate(s, closet, 0, [at_permanent(captain.id)]) |> finish()
    assert counters(s, captain.id, :p1p1) == 2 and counters(s, closet, :p1p1) == 1
    s = play(s, me, "Terminate", [at_permanent(captain.id), at_permanent(bear)])
    assert counters(s, bear, :p1p1) == 2 and counters(s, closet, :p1p1) == 2
  end

  test "Kraven's power, Lady Octopus's inventions, and No More" do
    {s, me, _, [kraven, octopus]} =
      ready(["Kraven, Proud Predator", "Lady Octopus, Inspired Inventor"])

    assert size(s, kraven) == {3, 4}
    {_, s} = put(s, me, "Rough Rhino Cavalry")
    assert size(s, kraven) == {5, 4}
    s = State.update_permanent(s, octopus, &%{&1 | counters: %{ingenuity: 3}})
    {_, s} = give(s, me, "Hot Dog Cart")
    s = s |> act!({:activate, octopus, 0}) |> choosing()
    assert [_] = mine(s, me, "Hot Dog Cart")
    s = play(s, me, "Spider-Man No More", [at_permanent(kraven)])
    assert size(s, kraven) == {1, 1} and has?(s, kraven, :defender)
    refute has?(s, kraven, :vigilance)
  end

  test "Wall Crawl's Spiders pass defenders by" do
    {s, me, them, []} = ready()
    s = play(s, me, "Wall Crawl")
    [spider] = tokens(s, me, :spider)
    {wall, s} = put(s, them, "Fire Navy Trebuchet")
    s = next_turn(s, me)
    s = s |> pass_until(at(3, :declare_attackers)) |> attack([spider.id])
    refute s.pending != nil and {:block, wall, spider.id} in options(s)
  end

  test "each player redraws, may discard, or loses life as it says" do
    {s, me, them, []} = ready()
    {a, b} = {length(hand(s, me)), length(hand(s, them))}
    s = play(s, me, "Winds of Change")
    assert {length(hand(s, me)), length(hand(s, them))} == {a, b}

    {_, s} = put(s, them, "Ordinary Bear")
    s = play(s, me, "Villainous Wrath")
    assert life(s, them) == 19 and life(s, me) == 20
  end

  test "Shadow of the Goblin minds only what isn't from the hand" do
    {s, me, them, [_]} = ready(["Shadow of the Goblin"])
    {land, s} = give(s, me, "Forest")
    s = s |> act!({:play_land, land}) |> choosing()
    s = play(s, me, "Taxi Driver")
    assert life(s, them) == 20
    s = discarded(s, me, "Electro's Bolt")
    s = s |> act!({:cast_with, in_yard(s, me, "Electro's Bolt"), :mayhem}) |> choosing()
    assert life(s, them) == 19
  end

  test "Ultimate Spider-Man doubles each kind of counter, once for what's both" do
    {s, me, _, [miles, spider, bear]} =
      ready(["Miles Morales", "Radioactive Spider", "Ordinary Bear"], 5)

    s = activate(s, miles, 0) |> finish()
    counters = %{p1p1: 1, stun: 2}

    s =
      Enum.reduce([miles, spider, bear], s, fn id, s ->
        State.update_permanent(s, id, &%{&1 | counters: counters})
      end)

    s =
      s |> pass_until(at(1, :declare_attackers)) |> attack([bear]) |> onward(&(&1.step == :main2))

    assert State.permanent(s, miles).counters == %{p1p1: 2, stun: 4}
    assert State.permanent(s, spider).counters == %{p1p1: 2, stun: 4}
    assert State.permanent(s, bear).counters == counters
  end
end
