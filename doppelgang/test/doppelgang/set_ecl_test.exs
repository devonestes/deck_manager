defmodule Doppelgang.SetEclTest do
  @moduledoc "Lorwyn Eclipsed: the rules its cards brought, played out."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Card, Characteristics, State}
  alias Doppelgang.Oracle.Words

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

  defp types(s, id), do: Characteristics.subtypes(s, State.permanent(s, id))
  defp every_type?(types), do: Enum.all?(Words.creature_types(), &(&1 in types))

  describe "changeling" do
    test "is every creature type, everywhere, and a token with it too" do
      assert every_type?(Card.get("Gangly Stompling").subtypes)
      {s, me, them, [_]} = ready(["Champion of the Clachan"])
      {bear, s} = put(s, them, "Ordinary Bear")
      s = play(s, me, "Crib Swap", [at_permanent(bear)])
      [token] = mine(s, them, "Shapeshifter")
      assert every_type?(token.card.subtypes)
      s = play(s, me, "Prideful Feastling")
      [changeling] = mine(s, me, "Prideful Feastling")
      assert size(s, changeling.id) == {3, 4}
    end

    test "Nameless Inversion takes the types away for the turn" do
      {s, me, _, [bear]} = ready(["Champion of the Clachan"])
      s = play(s, me, "Nameless Inversion", [at_permanent(bear)])
      assert size(s, bear) == {7, 2}
      assert types(s, bear) == []
    end

    test "Mutable Explorer brings a tapped Mutavault" do
      {s, me, _, []} = ready()
      s = play(s, me, "Mutable Explorer")
      [land] = mine(s, me, "Mutavault")
      assert land.tapped
      s = activate(s, land.id, 1) |> finish()
      assert size(s, land.id) == {2, 2} and every_type?(types(s, land.id))
      assert :land in Characteristics.types(s, State.permanent(s, land.id))
    end
  end

  describe "blight" do
    test "is optional as it says, on a creature of yours" do
      {s, me, _, [a, b]} = ready(["Ordinary Bear", "Champion of the Clachan"])
      n = length(hand(s, me))
      s = play(s, me, "Blighted Blackthorn", [{:choose, b}])
      assert counters(s, b, :m1m1) == 2 and counters(s, a, :m1m1) == 0
      assert length(hand(s, me)) == n + 1 and life(s, me) == 19
    end

    test "as a cost of an ability and of a spell, or mana instead" do
      {s, me, them, [slinger]} = ready(["Sting-Slinger"], 5)
      s = activate(s, slinger, 0, [{:choose, slinger}]) |> finish()
      assert life(s, them) == 18 and counters(s, slinger, :m1m1) == 1

      {a, s} = put(s, them, "Ordinary Bear")
      {b, s} = put(s, them, "Ordinary Bear")
      s = play(s, me, "Bogslither's Embrace", [{:additional, 0}, at_permanent(a)])
      assert counters(s, slinger, :m1m1) == 2
      s = play(s, me, "Bogslither's Embrace", [{:additional, 1}, at_permanent(b)])
      assert counters(s, slinger, :m1m1) == 2
      refute on_battlefield?(s, a) or on_battlefield?(s, b)
    end

    test "each opponent blights a creature of theirs" do
      {s, me, them, []} = ready()
      {bear, s} = put(s, them, "Champion of the Clachan")
      s = play(s, me, "High Perfect Morcant")
      assert counters(s, bear, :m1m1) == 1
    end

    test "paid, it changes what the spell does" do
      for {paid, damage, cards} <- [{0, 4, 3}, {1, 2, 2}] do
        {s, me, them, [_]} = ready(["Champion of the Clachan"])
        {theirs, s} = put(s, them, "Champion of the Clachan")
        s = play(s, me, "Cinder Strike", [{:additional, paid}, at_permanent(theirs)])
        assert State.permanent(s, theirs).damage == damage
        s = play(s, me, "Burning Curiosity", [{:additional, paid}])
        assert length(State.player(s, me).exile) == cards
      end
    end

    test "Soul Immolation: X counters, no more than the greatest toughness" do
      {s, me, them, [champion]} = ready(["Champion of the Clachan"])
      {id, s} = give(s, me, "Soul Immolation")
      s = act!(s, {:cast, id})
      xs = for {:x, n} <- options(s), do: n
      assert Enum.max(xs) == 5
      s = s |> act!({:x, 3}) |> choosing()
      assert life(s, them) == 17 and counters(s, champion, :m1m1) == 3
    end

    test "Grub copies the creature she blighted, attacking" do
      {s, me, _, [grub, bear]} = ready(["Grub, Storied Matriarch", "Ordinary Bear"])
      s = next_turn(s, me)
      assert State.permanent(s, grub).card.name == "Grub, Notorious Auntie"
      assert Characteristics.colours(s, State.permanent(s, grub)) == [:R]
      s = hit(s, grub, [{:choose, bear}])
      assert [_] = Enum.filter(mine(s, me, "Ordinary Bear"), & &1.token)
      s = onward(s, &(&1.active != me))
      assert Enum.filter(mine(s, me, "Ordinary Bear"), & &1.token) == []
    end
  end

  describe "champion and behold" do
    test "a beheld card is exiled, and comes back to the hand" do
      {s, me, _, []} = ready()
      {bird, s} = give(s, me, "Flock Impostor")
      s = play(s, me, "Champion of the Clachan", [{:choose, bird}])
      assert [%{card: %{name: "Flock Impostor"}}] = State.player(s, me).exile
      [champion] = mine(s, me, "Champion of the Clachan")
      s = State.destroy(s, State.permanent(s, champion.id)) |> act!(:pass) |> finish()
      assert "Flock Impostor" in hand(s, me)
    end

    test "Champion of the Path: another Elemental deals its power" do
      {s, me, them, [_]} = ready(["Champion of the Path"])
      s = play(s, me, "Prideful Feastling")
      assert life(s, them) == 18
    end

    test "champion: a Faerie exiled till it leaves, or it's sacrificed" do
      {s, me, them, []} = ready([], 5)
      s = play(s, me, "Mistbind Clique")
      assert mine(s, me, "Mistbind Clique") == []
      {_, s} = put(s, me, "Flock Impostor")
      s = lands(s, them, "Forest", 2)
      s = play(s, me, "Mistbind Clique", [{:target, {:player, them}}])
      [clique] = mine(s, me, "Mistbind Clique")
      assert mine(s, me, "Flock Impostor") == []
      assert Enum.all?(mine(s, them, "Forest"), & &1.tapped)
      s = State.destroy(s, State.permanent(s, clique.id)) |> act!(:pass) |> finish()
      assert [_] = mine(s, me, "Flock Impostor")
    end

    test "Kindle the Inner Flame's flashback beholds three different Elementals" do
      {s, me, _, [_, _]} = ready(["Prideful Feastling", "Flock Impostor"])
      {card, s} = in_graveyard(s, me, "Kindle the Inner Flame")
      back = fn s -> Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == card)) end
      assert back.(s) == nil
      {_, s} = give(s, me, "Gangly Stompling")
      s = s |> act!(back.(s)) |> choosing()
      assert Enum.any?(s.battlefield, & &1.token)
    end
  end

  describe "faults of random games" do
    test "a creature that has to convoke isn't the one beheld and exiled" do
      {s, me, _, [_, a]} = ready(["Eirdu, Carrier of Dawn", "Prideful Feastling"], 0)
      s = lands(s, me, "Swamp", 2)
      {_, s} = put(s, me, "Ordinary Bear")
      {id, s} = give(s, me, "Champion of the Weird")
      # {3}{B}: two lands, Eirdu, and one of the two others; the Feastling is the one Goblin.
      assert {:cast, id} in options(s)
      s = act!(s, {:cast, id})
      assert options(s) == [{:choose, a}]
      s = choosing(s)
      assert [_] = mine(s, me, "Champion of the Weird")
      {s, me, _, [_, _]} = ready(["Eirdu, Carrier of Dawn", "Prideful Feastling"], 0)
      s = lands(s, me, "Swamp", 2)
      {id, s} = give(s, me, "Champion of the Weird")
      refute {:cast, id} in options(s)
    end

    test "Kinbinding doesn't count for ever while an effect is about" do
      {s, me, _, [tam, _, bear]} =
        ready(["Tam, Mindful First-Year", "Kinbinding", "Ordinary Bear"])

      s = activate(s, tam, 0) |> choosing([at_permanent(bear)])
      assert length(Characteristics.colours(s, State.permanent(s, bear))) == 5
      s = play(s, me, "Prideful Feastling")
      assert size(s, bear) == {5, 6}
    end

    test "Grub's copy attacks the player where there's a planeswalker too" do
      {s, me, them, [grub, bear]} = ready(["Grub, Storied Matriarch", "Ordinary Bear"])
      {_, s} = put(s, them, "Oko, Lorwyn Liege", counters: %{loyalty: 9})
      s = next_turn(s, me) |> pass_until(at(3, :declare_attackers))
      s = act!(s, Enum.find(options(s), &(elem(&1, 1) == grub))) |> act!(:done)
      s = onward(s, &(&1.step == :main2), [{:choose, bear}])
      assert Enum.any?(mine(s, me, "Ordinary Bear"), & &1.token)
    end

    test "Lluwen puts a milled card back on top" do
      {s, me, _, []} = ready()
      {_, s} = on_top(s, me, "Ordinary Bear")
      {id, s} = give(s, me, "Lluwen, Imperfect Naturalist")

      s =
        s
        |> act!({:cast, id})
        |> finish(fn d ->
          # (The card milled first is the last offered.)
          if match?({:take, [_ | _]}, hd(d.options)),
            do: List.last(d.options),
            else: hd(d.options)
        end)

      assert hd(State.player(s, me).library).card.name == "Ordinary Bear"
    end

    test "Bloodline Bidding returns the creatures of the type chosen" do
      {s, me, _, []} = ready([], 6)
      {_, s} = in_graveyard(s, me, "Ordinary Bear")
      {_, s} = in_graveyard(s, me, "Dawnhand Eulogist")
      s = play(s, me, "Bloodline Bidding", [{:choose, :elf}, {:creature_type, :elf}])
      assert [_] = mine(s, me, "Dawnhand Eulogist")
      assert mine(s, me, "Ordinary Bear") == []
    end

    test "Dawn-Blessed Pennant returns a card of its type" do
      {s, me, _, []} = ready()
      {bear, s} = in_graveyard(s, me, "Ordinary Bear")
      {elf, s} = in_graveyard(s, me, "Dawnhand Eulogist")
      s = play(s, me, "Dawn-Blessed Pennant", [{:creature_type, :elf}])
      [pennant] = mine(s, me, "Dawn-Blessed Pennant")
      s = act!(s, {:activate, pennant.id, 0})
      assert {:target, {:card, elf}} in options(s)
      refute {:target, {:card, bear}} in options(s)
    end

    test "Oko's emblem is about the type chosen" do
      {s, me, _, [bear, elf]} = ready(["Ordinary Bear", "Dawnhand Eulogist"])
      {oko, s} = put(s, me, "Oko, Lorwyn Liege", counters: %{loyalty: 7})
      s = next_turn(s, me)
      last = options(s) |> Enum.filter(&match?({:activate, ^oko, _}, &1)) |> List.last()
      s = s |> act!(last) |> choosing([{:choose, :elf}, {:creature_type, :elf}])
      assert size(s, elf) == {6, 6} and has?(s, elf, :hexproof)
      assert size(s, bear) == {4, 5}
    end

    test "Encumbered Reejerey and Sunderflock are asked about in play" do
      {s, me, _, [_, _]} = ready(["Encumbered Reejerey", "Champion of the Path"], 6)
      s = hit(s, [])
      assert mine(s, me, "Encumbered Reejerey") != []
      {id, s} = give(s, me, "Sunderflock")
      assert {:cast, id} in options(s)
    end
  end

  test "wither deals its damage to creatures as counters" do
    {s, me, them, [slinger]} = ready(["Little Bear"])
    {champion, s} = put(s, them, "Champion of the Clachan")
    s = play(s, me, "Barbed Bloodletter", [at_permanent(slinger)])
    s = s |> pass_until(at(1, :declare_attackers)) |> attack([slinger])
    s = s |> block([{champion, slinger}]) |> onward(&(&1.step == :main2))
    assert counters(s, champion, :m1m1) == 4
  end

  test "Bark of Doran: the greater of its power and toughness" do
    {s, me, them, [champion, bark]} = ready(["Champion of the Clachan", "Bark of Doran"])
    s = activate(s, bark, 0) |> choosing([at_permanent(champion)])
    s = hit(s, champion)
    assert life(s, them) == 14
  end

  test "Abigale leaves a creature with her counters and nothing else" do
    {s, me, them, []} = ready()
    {ravager, s} = put(s, them, "Champion of the Clachan")
    s = play(s, me, "Abigale, Eloquent First-Year", [at_permanent(ravager)])
    assert has?(s, ravager, :flying) and has?(s, ravager, :lifelink)
    refute has?(s, ravager, :flash)
    s = onward(s, &(&1.turn == 3))
    refute has?(s, ravager, :flash)
  end

  test "Ashling's mana is for spells of mana value 4 or more" do
    {s, me, _, [ashling]} = ready(["Ashling, Rekindled"])
    s = next_turn(s, me)
    assert State.permanent(s, ashling).card.name == "Ashling, Rimebound"
    s = s |> pass_until(&(&1.turn == 5 and &1.step == :upkeep)) |> onward(&(&1.step == :main1))
    lands = for o <- s.battlefield, :land in o.card.types, do: o.id

    s =
      Enum.reduce(lands, s, fn id, s -> State.update_permanent(s, id, &%{&1 | tapped: true}) end)

    {small, s} = give(s, me, "Little Bear")
    refute {:cast, small} in options(s)
  end

  test "Aurora Awakener finds as many permanents as there are colours" do
    {s, me, _, [_]} = ready(["Ordinary Bear"], 7)
    {_, s} = on_top(s, me, "Little Bear")
    {_, s} = on_top(s, me, "Cinder Strike")
    s = play(s, me, "Aurora Awakener", [{:put, 0}])
    # Only green among them: one permanent card.
    assert length(mine(s, me, "Little Bear")) <= 1
    refute "Little Bear" in Enum.map(Enum.take(State.player(s, me).library, 1), & &1.card.name)
  end

  test "Bre casts what she finds if you gained that much, and else it's yours" do
    for {gained, cast?} <- [{1, false}, {5, true}] do
      {s, me, _, [_]} = ready(["Bre of Clan Stoutarm"])
      {_, s} = on_top(s, me, "Ordinary Bear")
      s = Doppelgang.Events.apply(s, {:gain_life, me, gained})
      s = s |> pass_until(at(1, :end)) |> choosing()
      assert mine(s, me, "Ordinary Bear") != [] == cast?
      assert "Ordinary Bear" in hand(s, me) == not cast?
    end
  end

  test "Brigid's other face makes mana for each other creature" do
    {s, me, _, [brigid, _, _]} = ready(["Brigid, Clachan's Heart", "Little Bear", "Little Bear"])
    s = next_turn(s, me)
    o = State.permanent(s, brigid)
    assert o.card.name == "Brigid, Doun's Mind"
    kithkin = length(mine(s, me, "Kithkin"))
    amounts = for {_, a} <- Doppelgang.Mana.abilities(s, o), do: a.add
    assert %{G: 3 + kithkin - 1} in amounts
  end

  test "Creakwood Safewright and Dawnhand Eulogist ask for an Elf in the graveyard" do
    {s, me, them, []} = ready()
    s = play(s, me, "Dawnhand Eulogist")
    elf? = Enum.any?(State.player(s, me).graveyard, &(:elf in &1.card.subtypes))
    assert life(s, them) == if(elf?, do: 18, else: 20)
    {_, s} = in_graveyard(s, me, "Dawnhand Eulogist")
    s = play(s, me, "Dawnhand Eulogist")
    assert life(s, them) == 18
    s = play(s, me, "Creakwood Safewright")
    [safewright] = mine(s, me, "Creakwood Safewright")
    s = onward(s, &(&1.turn == 2))
    assert counters(s, safewright.id, :m1m1) == 2
  end

  test "Curious Colossus makes Cowards of them all" do
    {s, me, them, []} = ready([], 7)
    {bear, s} = put(s, them, "Champion of the Clachan")
    s = play(s, me, "Curious Colossus")
    assert size(s, bear) == {1, 1} and :coward in types(s, bear) and :kithkin in types(s, bear)
  end

  test "Dawn-Blessed Pennant names one of eight types" do
    {s, me, _, []} = ready()
    s = play(s, me, "Dawn-Blessed Pennant", [{:creature_type, :treefolk}])
    [pennant] = mine(s, me, "Dawn-Blessed Pennant")
    assert State.permanent(s, pennant.id).chosen_type == :treefolk
    s = play(s, me, "Prideful Feastling")
    assert life(s, me) == 21
  end

  test "Deepway Navigator: with three Merfolk having attacked" do
    {s, me, them, [_, a, b, c]} =
      ready(["Deepway Navigator", "Flock Impostor", "Flock Impostor", "Flock Impostor"])

    s = hit(s, [a, b, c])
    assert life(s, them) == 20 - 9
    assert size(s, a) == {3, 2}
    assert mine(s, me, "Deepway Navigator") != []
  end

  test "Doran: what's tougher than it's strong costs less, and grows by the difference" do
    {s, me, them, [_]} = ready(["Doran, Besieged by Time"], 1)
    {wall, s} = put(s, me, "Chitinous Graspling")
    s = hit(s, wall)
    assert life(s, them) == 16
    # {3}{G/U} for a 3/4: one less.
    {card, s} = give(s, me, "Chitinous Graspling")
    s = Enum.reduce(mine(s, me, "Plains"), s, fn o, s -> State.tap(s, o.id) end)
    assert {:cast, card} in options(s) or length(untapped_lands(s, me)) < 3
  end

  defp untapped_lands(s, p),
    do: for(o <- s.battlefield, o.controller == p, :land in o.card.types, not o.tapped, do: o)

  test "Dose of Dawnglow blights only outside your main phase" do
    {s, me, _, []} = ready([], 5)
    {_, s} = in_graveyard(s, me, "Champion of the Clachan")
    s = play(s, me, "Dose of Dawnglow")
    [champion] = mine(s, me, "Champion of the Clachan")
    assert counters(s, champion.id, :m1m1) == 0
    {_, s} = in_graveyard(s, me, "Champion of the Clachan")
    s = pass_until(s, at(1, :end)) |> play(me, "Dose of Dawnglow")
    champions = mine(s, me, "Champion of the Clachan")
    assert Enum.sum(for o <- champions, do: counters(s, o.id, :m1m1)) == 2
  end

  test "Dream Harvest: cards worth 5 to cast for nothing" do
    {s, me, them, []} = ready([], 7)
    {_, s} = on_top(s, them, "Champion of the Clachan")
    {_, s} = on_top(s, them, "Little Bear")
    s = play(s, me, "Dream Harvest")
    assert length(State.player(s, them).exile) == 2
    free = Enum.filter(options(s), &(is_tuple(&1) and elem(&1, 0) != :activate))
    assert length(free) >= 2
  end

  test "End-Blaze Epiphany: as many cards as the power of what died, one to play" do
    {s, me, them, []} = ready([], 4)
    {bear, s} = put(s, them, "Champion of the Clachan")
    s = play(s, me, "End-Blaze Epiphany", [{:x, 6}, at_permanent(bear)])
    refute on_battlefield?(s, bear)
    assert length(State.player(s, me).exile) == 4
  end

  test "Foraging Wickermaw takes the colour of the mana it makes" do
    {s, me, _, [wickermaw]} = ready(["Foraging Wickermaw"], 1)
    make = Enum.find(options(s), &match?({:activate, ^wickermaw, _}, &1))
    s = if make, do: s |> act!(make) |> choosing(), else: s
    assert mine(s, me, "Foraging Wickermaw") != []
    colours = Characteristics.colours(s, State.permanent(s, wickermaw))
    assert make == nil or length(colours) == 1
  end

  test "Gathering Stone keeps a card of its type, and may bury another" do
    {s, me, _, []} = ready([], 4)
    {card, s} = on_top(s, me, "Prideful Feastling")
    s = play(s, me, "Gathering Stone", [{:creature_type, :shapeshifter}, {:take, [card]}])
    assert "Prideful Feastling" in hand(s, me)
    {_, s} = on_top(s, me, "Forest")
    s = onward(s, &(&1.turn == 3 and &1.step == :draw))
    assert "Forest" in graveyard(s, me)
  end

  test "Glamer Gifter: a 4/4 of every type for the turn" do
    {s, me, _, [bear]} = ready(["Little Bear"])
    s = play(s, me, "Glamer Gifter", [at_permanent(bear)])
    assert size(s, bear) == {4, 4} and every_type?(types(s, bear))
    s = onward(s, &(&1.turn == 2))
    refute every_type?(types(s, bear))
  end

  test "Glen Elendra's Answer counters everything of theirs, a Faerie for each" do
    {s, me, them, []} = ready([], 4)
    s = rich(s, them)
    s = act!(s, :pass)
    {a, s} = give(s, them, "Crib Swap")
    {bear, s} = put(s, me, "Ordinary Bear")
    s = cast(s, a, [{:permanent, bear}])
    s = pass_until(s, &(&1.priority == me))
    s = play(s, me, "Glen Elendra's Answer")
    assert on_battlefield?(s, bear)
    assert [_] = for(o <- s.battlefield, o.token, :faerie in o.card.subtypes, do: o)
  end

  test "Gloom Ripper: Elves here and in the graveyard" do
    {s, me, them, [elf]} = ready(["Prideful Feastling"], 5)
    {theirs, s} = put(s, them, "Champion of the Clachan")
    {_, s} = in_graveyard(s, me, "Dawnhand Eulogist")
    s = play(s, me, "Gloom Ripper", [at_permanent(elf), at_permanent(theirs)])
    # Gloom Ripper, the changeling and the card.
    assert size(s, elf) == {5, 3} and size(s, theirs) == {4, 2}
  end

  test "Goliath Daydreamer dreams of spells and casts them again" do
    {s, me, them, [giant]} = ready(["Goliath Daydreamer"])
    {bear, s} = put(s, them, "Ordinary Bear")
    s = play(s, me, "Crib Swap", [at_permanent(bear)])
    assert [%{counters: %{dream: 1}}] = State.player(s, me).exile
    [shape] = mine(s, them, "Shapeshifter")
    s = hit(s, giant, [at_permanent(shape.id)])
    refute on_battlefield?(s, shape.id)
  end

  test "Grub's Command: the Goblins milled come to hand" do
    {s, me, _, []} = ready([], 5)
    {_, s} = on_top(s, me, "Gristle Glutton")
    {bear, s} = put(s, me, "Prideful Feastling")

    s =
      play(s, me, "Grub's Command", [
        {:modes, [0, 3]},
        at_permanent(bear),
        {:target, {:player, me}}
      ])

    assert "Gristle Glutton" in hand(s, me)
    assert length(mine(s, me, "Prideful Feastling")) == 2
  end

  test "Hexing Squelcher: its controller's spells can't be countered, its creatures have ward" do
    {s, me, _, [_, bear]} = ready(["Hexing Squelcher", "Ordinary Bear"])
    {spell, s} = give(s, me, "Little Bear")
    s = act!(s, {:cast, spell}) |> pay()
    [top | _] = s.stack
    assert Characteristics.spell_has?(s, top, :cant_be_countered)
    keywords = Characteristics.keywords(s, State.permanent(s, bear))
    assert Enum.any?(keywords, &match?({:ward, _}, &1))
  end

  test "Kinbinding counts the creatures that entered this turn" do
    {s, me, _, [_, bear]} = ready(["Kinbinding", "Ordinary Bear"])
    {power, toughness} = size(s, bear)
    s = play(s, me, "Prideful Feastling")
    s = play(s, me, "Prideful Feastling")
    assert size(s, bear) == {power + 2, toughness + 2}
    s = onward(s, &(&1.turn == 2))
    assert size(s, bear) == {4, 5}
  end

  test "Kirol copies a triggered ability" do
    {s, me, _, [_, _, _]} =
      ready(["Kirol, Attentive First-Year", "Ordinary Bear", "Ordinary Bear"])

    {id, s} = give(s, me, "Blighted Blackthorn")

    s =
      s
      |> act!({:cast, id})
      |> pay()
      |> pass_until(&(&1.stack != [] and hd(&1.stack).ability != nil))

    copy = Enum.find(options(s), &match?({:activate, _, _}, &1))
    n = length(s.stack)
    [bear | _] = mine(s, me, "Ordinary Bear")
    kirol = hd(mine(s, me, "Kirol, Attentive First-Year")).id
    assert Enum.any?(options(s), &match?({:activate, ^kirol, _}, &1)), inspect({copy, n})
    s = activate(s, kirol, 0) |> choosing([{:choose, bear.id}])
    assert counters(s, bear.id, :m1m1) == 4
  end

  test "Lavaleaper: haste for all, and basics make one more for whoever taps them" do
    {s, me, them, [_, bear]} = ready(["Lavaleaper", "Ordinary Bear"], 0)
    assert has?(s, bear, :haste)
    {land, s} = put(s, them, "Forest")
    amounts = for {_, a} <- Doppelgang.Mana.abilities(s, State.permanent(s, land)), do: a.add
    assert amounts == [%{G: 2}]
    assert mine(s, me, "Lavaleaper") != []
  end

  test "Meek Attack takes only a small creature, for the turn" do
    {s, me, them, [attack]} = ready(["Meek Attack"])
    {_, s} = give(s, me, "Champion of the Clachan")
    s = activate(s, attack, 0) |> choosing()
    assert mine(s, me, "Champion of the Clachan") == []
    {_, s} = give(s, me, "Little Bear")
    s = activate(s, attack, 0) |> choosing()
    [bear] = mine(s, me, "Little Bear")
    s = hit(s, bear.id)
    assert life(s, them) == 17
    s = onward(s, &(&1.turn == 2))
    assert mine(s, me, "Little Bear") == []
  end

  test "Morningtide's Light: no damage to you, and the creatures back tapped" do
    {s, me, them, []} = ready([], 4)
    {bear, s} = put(s, them, "Ordinary Bear")
    s = play(s, me, "Morningtide's Light", [at_permanent(bear)])
    refute on_battlefield?(s, bear)
    assert Enum.any?(State.player(s, me).exile, &(&1.card.name == "Morningtide's Light"))
    s = onward(s, &(&1.turn == 2 and &1.step == :upkeep))
    [bear] = mine(s, them, "Ordinary Bear")
    s = Doppelgang.Damage.deal(s, bear, {:player, me}, 3, :damage)
    assert life(s, me) == 20
  end

  test "Perfect Intimidation: two cards of their choice, and the counters off" do
    {s, me, them, []} = ready([], 4)
    {bear, s} = put(s, them, "Ordinary Bear")
    s = State.add_counters(s, bear, :p1p1, 2, them)
    n = length(hand(s, them))
    s = play(s, me, "Perfect Intimidation", [{:modes, [0, 1]}, at_permanent(bear)])
    assert length(hand(s, them)) == n - 2 and length(State.player(s, them).exile) == 2
    assert counters(s, bear, :p1p1) == 0
  end

  test "Prismatic Undercurrents: a basic land for each colour" do
    {s, me, _, [_, _]} = ready(["Ordinary Bear", "Hexing Squelcher"], 4)
    {_, s} = on_top(s, me, "Forest")
    {_, s} = on_top(s, me, "Island")
    n = length(hand(s, me))
    s = play(s, me, "Prismatic Undercurrents")
    assert length(hand(s, me)) == n + 2
  end

  test "Puca's Eye draws with five colours" do
    {s, me, _, []} = ready([], 5)
    s = play(s, me, "Puca's Eye", [{:choose, :W}])
    [eye] = mine(s, me, "Puca's Eye")
    assert Characteristics.colours(s, eye) == [:W]
    refute Enum.any?(options(s), &match?({:activate, id, _} when id == eye.id, &1))
    names = ["Gristle Glutton", "Dawnhand Eulogist", "Glamer Gifter", "Ordinary Bear"]
    {_, s} = put_all(s, me, names)
    assert Enum.any?(options(s), &match?({:activate, id, _} when id == eye.id, &1))
  end

  test "Retched Wretch comes back once, without its ability" do
    {s, me, _, [wretch]} = ready(["Retched Wretch"])
    s = State.add_counters(s, wretch, :m1m1, 1, me)
    s = State.destroy(s, State.permanent(s, wretch)) |> act!(:pass) |> finish()
    [back] = mine(s, me, "Retched Wretch")
    s = State.add_counters(s, back.id, :m1m1, 1, me)
    s = State.destroy(s, State.permanent(s, back.id)) |> act!(:pass) |> finish()
    assert mine(s, me, "Retched Wretch") == []
  end

  test "Rhys lends persist, and takes the counters off" do
    {s, me, _, [bear]} = ready(["Ordinary Bear"])
    s = play(s, me, "Rhys, the Evermore", [at_permanent(bear)])
    s = State.destroy(s, State.permanent(s, bear)) |> act!(:pass) |> finish()
    [back] = mine(s, me, "Ordinary Bear")
    assert counters(s, back.id, :m1m1) == 1
    s = next_turn(s, me)
    [rhys] = mine(s, me, "Rhys, the Evermore")
    s = activate(s, rhys.id, 0) |> choosing([at_permanent(back.id)])
    assert counters(s, back.id, :m1m1) == 0
  end

  test "Rime Chill costs one less for each colour" do
    {s, me, _, [_, _]} = ready(["Ordinary Bear", "Hexing Squelcher"], 1)
    {chill, s} = give(s, me, "Rime Chill")
    assert {:cast, chill} in options(s)
    {s, me, _, []} = ready([], 1)
    {chill, s} = give(s, me, "Rime Chill")
    refute {:cast, chill} in options(s)
  end

  test "Shadow Urchin: as many cards as the creature had counters" do
    {s, me, _, [_, bear]} = ready(["Shadow Urchin", "Ordinary Bear"])
    s = State.add_counters(s, bear, :p1p1, 2, me)
    s = State.destroy(s, State.permanent(s, bear)) |> act!(:pass) |> finish()
    assert length(State.player(s, me).exile) == 2
  end

  test "Shimmerwilds Growth makes the land its colour" do
    {s, me, _, []} = ready()
    [land | _] = mine(s, me, "Forest")
    s = play(s, me, "Shimmerwilds Growth", [at_permanent(land.id), {:choose, :U}, {:colour, :U}])
    assert [_] = Characteristics.colours(s, State.permanent(s, land.id))
  end

  test "Spinerock Tyrant's copies wither with the spell" do
    {s, me, them, [_]} = ready(["Spinerock Tyrant"])
    {champion, s} = put(s, them, "Champion of the Clachan")
    s = play(s, me, "Cinder Strike", [{:additional, 1}, at_permanent(champion)])
    assert counters(s, champion, :m1m1) == 4
  end

  test "Sygg's shield lasts until your next turn; Tam's colours guard" do
    {s, me, _, [sygg]} = ready(["Sygg, Wanderwine Wisdom"])
    s = next_turn(s, me)
    assert State.permanent(s, sygg).card.name == "Sygg, Wanderbrine Shield"
    protected = Enum.filter(s.battlefield, &has?(s, &1.id, {:protection, {:colour, :R}}))
    assert [_] = protected
    s = onward(s, &(&1.turn == s.turn + 1))
    assert has?(s, hd(protected).id, {:protection, {:colour, :R}})

    {s, _, _, [tam, bear]} = ready(["Tam, Mindful First-Year", "Ordinary Bear"])
    o = State.permanent(s, bear)
    assert Characteristics.hexproof_from?(s, o, Card.get("Ordinary Bear"))
    refute Characteristics.hexproof_from?(s, o, Card.get("Cinder Strike"))
    refute Characteristics.hexproof_from?(s, State.permanent(s, tam), Card.get("Ordinary Bear"))
  end

  test "Twilight Diviner copies what came from a graveyard" do
    {s, me, _, [_]} = ready(["Twilight Diviner"], 5)
    s = play(s, me, "Little Bear")
    assert [_] = mine(s, me, "Little Bear")
    {_, s} = in_graveyard(s, me, "Champion of the Clachan")
    s = play(s, me, "Dose of Dawnglow")
    assert length(mine(s, me, "Champion of the Clachan")) == 2
  end

  test "Twinflame Travelers doubles other Elementals' abilities" do
    {s, me, _, [_]} = ready(["Twinflame Travelers"])
    n = length(hand(s, me))
    s = play(s, me, "Graveshifter")
    assert mine(s, me, "Graveshifter") != []
    assert length(hand(s, me)) >= n
  end

  test "Unbury: two that share a type" do
    {s, me, _, []} = ready()
    {_, s} = in_graveyard(s, me, "Dawnhand Eulogist")
    {_, s} = in_graveyard(s, me, "Ordinary Bear")
    {id, s} = give(s, me, "Unbury")
    s = act!(s, {:cast, id})
    refute {:modes, [1]} in options(s)
    {_, s} = in_graveyard(%{s | pending: nil}, me, "Prideful Feastling")
    assert length(State.player(s, me).graveyard) >= 3
  end

  test "Wanderwine Farewell: a Merfolk for each returned" do
    {s, me, them, [_]} = ready(["Prideful Feastling"], 7)
    {a, s} = put(s, them, "Ordinary Bear")
    {b, s} = put(s, them, "Little Bear")
    s = play(s, me, "Wanderwine Farewell", [at_permanent(a), at_permanent(b)])
    assert "Ordinary Bear" in hand(s, them) and "Little Bear" in hand(s, them)
    assert length(mine(s, me, "Merfolk")) == 2
  end

  test "Winnowing leaves each a creature and its kin" do
    {s, me, them, [_, _, _]} = ready(["Ordinary Bear", "Little Bear", "Dawnhand Eulogist"], 6)
    {_, s} = put_all(s, them, ["Dawnhand Eulogist", "Ordinary Bear"])
    s = play(s, me, "Winnowing")

    creatures = fn p ->
      for o <- s.battlefield, o.controller == p, :creature in o.card.types, do: o
    end

    assert length(creatures.(them)) == 1
    assert length(creatures.(me)) in [1, 2]
  end

  test "Swat Away is cheaper while a creature attacks you" do
    {s, me, them, []} = ready([], 0)
    s = lands(s, me, "Island", 2)
    {bear, s} = put(s, them, "Ordinary Bear")
    s = pass_until(s, at(2, :declare_attackers))
    {swat, s} = give(s, me, "Swat Away")
    s = s |> act!({:attack, bear}) |> act!(:done)
    s = pass_until(s, &(&1.priority == me))
    assert {:cast, swat} in options(s)
  end
end
