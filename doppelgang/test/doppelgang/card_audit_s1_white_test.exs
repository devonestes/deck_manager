defmodule Doppelgang.CardAuditS1WhiteTest do
  # On a Stick's white creatures, against their official text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{CardAudit, Scenario, Table}

  alias Doppelgang.{CardsInZones, Characteristics, State}

  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)

  test "Abzan Falconer: outlast at sorcery speed, not sick; +1/+1 counters give flying" do
    {s, first, second} = table()
    s = lands(s, first, "Plains", 1)
    {falcon, s} = put(s, first, "Abzan Falconer")
    {sick, s} = put(s, first, "Abzan Falconer", summoning_sick: true)
    {bears, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 1})
    {theirs, s} = put(s, second, "Grizzly Bears", counters: %{p1p1: 1})
    assert has?(s, bears, :flying)
    refute has?(s, theirs, :flying) or has?(s, falcon, :flying)
    refute {:activate, sick, 0} in options(s)
    s = s |> act!({:activate, falcon, 0}) |> pay() |> resolve()
    assert has?(s, falcon, :flying) and State.permanent(s, falcon).tapped
    s = pass_until(s, at(3, :upkeep))
    refute {:activate, falcon, 0} in options(s)
  end

  describe "Aven Interrupter" do
    defp interrupted(spell, targets) do
      {s, first, second} = table()
      s = s |> rich(first) |> rich(second)
      {spell, s} = give(s, first, spell)
      {[aven], s} = CardsInZones.hand(s, second, ["Aven Interrupter"])
      s = cast(s, spell, if(targets == :second, do: [{:player, second}], else: targets))
      [%{id: on_stack}] = s.stack
      s = s |> act!(:pass) |> cast(aven) |> both_pass()
      s = if asked?(s, :target), do: act!(s, {:target, {:spell, on_stack}}), else: s
      {resolve(s), first, second}
    end

    test "the spell is plotted: its owner casts it free, a later turn, their main phase, {2} more" do
      {s, first, second} = interrupted("Lightning Bolt", :second)
      assert life(s, second) == 20 and s.stack == []
      [%{id: bolt}] = State.player(s, first).exile
      refute about?(s, bolt)
      s = pass_until(s, at(2, :main1))
      refute about?(s, bolt)
      s = act!(s, :pass)
      refute about?(s, bolt)
      s = pass_until(s, at(3, :upkeep))
      refute about?(s, bolt)
      s = pass_until(s, at(3, :main1))
      assert about?(s, bolt)

      untapped = fn s ->
        Enum.count(s.battlefield, &(&1.controller == first and not &1.tapped))
      end

      before = untapped.(s)
      s = pick(s, "Lightning Bolt")
      s = s |> act!(player(second)) |> pay()
      assert before - untapped.(s) == 2
      assert life(resolve(s), second) == 17
    end

    test "with the Aven gone it's free; the Aven's controller pays nothing extra" do
      {s, first, second} = interrupted("Serra Angel", [])
      [%{id: aven}] = mine(s, second, "Aven Interrupter")
      s = buried(s, aven)
      s = pass_until(s, at(3, :main1))

      s =
        Enum.reduce(s.battlefield, s, fn o, s ->
          State.update_permanent(s, o.id, &%{&1 | tapped: true})
        end)

      s = s |> pick("Serra Angel") |> resolve()
      assert [_] = mine(s, first, "Serra Angel")
    end

    test "an Adventure exiled so is plotted, castable as either" do
      {s, first, second} = table()
      s = s |> rich(first) |> rich(second)
      {angel, s} = put(s, second, "Serra Angel")
      {id, s} = give(s, first, "Giant Killer")
      {[aven], s} = CardsInZones.hand(s, second, ["Aven Interrupter"])
      s = s |> act!({:cast_with, id, :adventure})
      s = if asked?(s, :target), do: act!(s, permanent(angel)), else: s
      s = pay(s)
      [%{id: on_stack}] = s.stack
      s = s |> act!(:pass) |> cast(aven) |> both_pass()
      s = if asked?(s, :target), do: act!(s, {:target, {:spell, on_stack}}), else: s
      s = resolve(s)
      assert on_battlefield?(s, angel) and exiled(s, first) == ["Giant Killer"]
      [%{id: killer}] = State.player(s, first).exile
      s = pass_until(s, at(3, :main1))
      ways = Enum.filter(options(s), &(is_tuple(&1) and elem(&1, 1) == killer))
      assert length(ways) == 2
      s = act!(s, Enum.find(ways, &match?({:cast_with, _, {:plotted, :adventure}}, &1)))
      s = if asked?(s, :target), do: act!(s, permanent(angel)), else: s
      s = s |> pay() |> resolve()
      refute on_battlefield?(s, angel)
      # Not on the opponent's turn, instant or not.
      assert exiled(s, first) == ["Giant Killer"]
    end
  end

  describe "Cataclysmic Gearhulk" do
    test "each keeps one of each kind, lands stay, the rest is sacrificed" do
      {s, first, second} = table()
      s = lands(s, first, "Plains", 5)
      {[_, _, ring], s} = put_all(s, first, ["Grizzly Bears", "Serra Angel", "Sol Ring"])
      {[arbor], s} = put_all(s, second, ["Dryad Arbor"])

      {theirs, s} =
        put_all(s, second, [
          "Pinnacle Emissary",
          "Silent Hallcreeper",
          "Llanowar Elves",
          "Sol Ring"
        ])

      {id, s} = give(s, first, "Cataclysmic Gearhulk")
      s = s |> cast(id) |> both_pass() |> settle()
      assert decision(s).player == first
      # The artifact first: the Ring; then a creature: the Angel, so the Gearhulk goes.
      s =
        finish(s, fn d ->
          s0 = names(d, s)

          cond do
            d.player == second -> hd(d.options)
            "Sol Ring" in Map.values(s0) -> key(s0, "Sol Ring")
            "Serra Angel" in Map.values(s0) -> key(s0, "Serra Angel")
            true -> hd(d.options)
          end
        end)

      assert on_battlefield?(s, ring) and mine(s, first, "Serra Angel") != []

      assert mine(s, first, "Cataclysmic Gearhulk") == [] and
               mine(s, first, "Grizzly Bears") == []

      assert on_battlefield?(s, arbor)
      assert length(mine(s, first, "Plains")) == 5
      # Three kinds there, so at most three of the four are kept.
      assert Enum.count(theirs, &on_battlefield?(s, &1)) in 1..3
    end

    defp names(d, s) do
      for o <- d.options,
          id = last_id(o),
          p = State.permanent(s, id),
          p != nil,
          into: %{},
          do: {o, p.card.name}
    end

    defp last_id({_, {_, id}}), do: id
    defp last_id({_, id}) when is_integer(id), do: id
    defp last_id(id) when is_integer(id), do: id
    defp last_id(_), do: nil
    defp key(map, name), do: map |> Enum.find(&(elem(&1, 1) == name)) |> elem(0)
  end

  test "Giant Killer: taps a creature; Chop Down for power 4 or greater, then the creature from exile" do
    {s, first, second} = table()
    s = lands(s, first, "Plains", 6)
    {[angel, bears], s} = put_all(s, second, ["Serra Angel", "Grizzly Bears"])
    {killer, s} = put(s, first, "Giant Killer")
    tapped = s |> act!({:activate, killer, 0}) |> act!(permanent(bears)) |> pay() |> resolve()
    assert State.permanent(tapped, bears).tapped
    {id, s} = give(s, first, "Giant Killer")
    s = act!(s, {:cast_with, id, :adventure})

    s =
      if asked?(s, :target) do
        assert options(s) == [permanent(angel)]
        act!(s, permanent(angel))
      else
        s
      end

    s = pay(s)
    # Shrunk in response it's no longer legal, and the card goes to the graveyard.
    fizzled = s |> State.update_permanent(angel, &%{&1 | counters: %{m1m1: 1}}) |> resolve()
    assert on_battlefield?(fizzled, angel) and graveyard(fizzled, first) == ["Giant Killer"]
    s = resolve(s)
    refute on_battlefield?(s, angel)
    [%{id: exiled}] = State.player(s, first).exile
    assert about?(s, exiled)
  end

  describe "Hero of Bladehold" do
    test "two attacking Soldiers; battle cry first or last, as its controller orders" do
      for {order, damage} <- [{0, 5}, {1, 7}] do
        {s, first, second} = table()
        {hero, s} = put(s, first, "Hero of Bladehold")
        {bears, s} = put(s, first, "Grizzly Bears")
        s = s |> to_attacks() |> act!({:attack, hero}) |> act!(:done)
        assert length(options(s)) == 2
        s = act!(s, Enum.at(options(s), order))
        s = play_until(s, &(&1.step == :main2))
        # 3 of the Hero's and 2 of the Soldiers', 2 more if they were there for the battle cry.
        assert (20 - life(s, second)) in [5, 7]
        assert length(mine(s, first, "Soldier")) == 2 and size(s, bears) == {2, 2}
        send(self(), {order, damage, 20 - life(s, second)})
      end

      results = for _ <- 1..2, do: receive(do: ({_, _, dealt} -> dealt))
      assert Enum.sort(results) == [5, 7]
    end
  end

  describe "Indebted Spirit" do
    test "as an Aura: +1/+1 and afterlife; both dead together, two Spirits" do
      {s, first, second} = table()
      s = lands(s, first, "Plains", 3)
      {bears, s} = put(s, first, "Grizzly Bears")
      {id, s} = give(s, first, "Indebted Spirit")
      s = s |> act!({:cast_with, id, :bestow})
      s = if asked?(s, :target), do: act!(s, permanent(bears)), else: s
      s = s |> pay() |> resolve()
      assert size(s, bears) == {3, 3}
      [%{id: aura} = o] = mine(s, first, "Indebted Spirit")
      refute Characteristics.creature?(s, o)
      # The creature dies: a Spirit for it, and the Aura is a creature again.
      alone = s |> buried(bears) |> act!(:pass) |> finish()
      assert Characteristics.creature?(alone, State.permanent(alone, aura))
      assert length(spirits(alone)) == 1
      both = s |> buried(bears) |> buried(aura) |> act!(:pass) |> finish()
      assert length(spirits(both)) == 2
      [%{id: spirit} | _] = spirits(both)
      assert has?(both, spirit, :flying) and size(both, spirit) == {1, 1}
      assert Enum.sort(Characteristics.colours(both, State.permanent(both, spirit))) == [:B, :W]
      # Exiled, none.
      exiled = s |> buried(aura, :exile) |> act!(:pass) |> finish()
      assert spirits(exiled) == [] and life(exiled, second) == 20
    end

    test "with its target gone it enters as a creature; dying as one, a Spirit" do
      {s, first, _} = table()
      s = lands(s, first, "Plains", 3)
      {bears, s} = put(s, first, "Grizzly Bears")
      {id, s} = give(s, first, "Indebted Spirit")
      s = s |> act!({:cast_with, id, :bestow})
      s = if asked?(s, :target), do: act!(s, permanent(bears)), else: s
      s = s |> pay() |> buried(bears) |> resolve()
      assert [%{id: spirit} = o] = mine(s, first, "Indebted Spirit")
      assert Characteristics.creature?(s, o) and size(s, spirit) == {1, 1}
      s = s |> buried(spirit) |> act!(:pass) |> finish()
      assert length(spirits(s)) == 1
    end

    defp spirits(s), do: Enum.filter(s.battlefield, &(&1.token and :spirit in &1.card.subtypes))
  end

  test "Mighty Mutanimals: a red Mutant, which sets off alliance; not for an opponent's" do
    {s, first, second} = table()
    s = s |> lands(first, "Plains", 4) |> lands(second, "Forest", 2)
    {theirs, s} = put(s, second, "Grizzly Bears")
    {id, s} = give(s, first, "Mighty Mutanimals")
    s = s |> cast(id) |> play_until(&asked?(&1, :target))
    [%{id: mutant}] = mine(s, first, "Mutant")
    assert size(s, mutant) == {2, 2}
    assert Characteristics.colours(s, State.permanent(s, mutant)) == [:R]
    refute permanent(theirs) in options(s)
    s = s |> act!(permanent(mutant)) |> resolve()
    assert counters(s, mutant, :p1p1) == 1
    {rover, s} = give(s, second, "Edge Rover")
    s = s |> pass_until(at(2, :main1)) |> cast(rover) |> resolve()
    assert s.pending == nil and counters(s, mutant, :p1p1) == 1
  end

  test "Realm-Cloaked Giant: Cast Off destroys all but Giants, then the Giant from exile" do
    {s, first, second} = table()
    s = lands(s, first, "Plains", 12)
    {[_, giant], s} = put_all(s, first, ["Grizzly Bears", "Realm-Cloaked Giant"])
    {[_], s} = put_all(s, second, ["Serra Angel"])
    {id, s} = give(s, first, "Realm-Cloaked Giant")
    s = s |> act!({:cast_with, id, :adventure}) |> pay() |> resolve()
    assert on_battlefield?(s, giant) and has?(s, giant, :vigilance)
    assert graveyard(s, first) == ["Grizzly Bears"] and graveyard(s, second) == ["Serra Angel"]
    s = s |> pick("Realm-Cloaked Giant") |> pay() |> resolve()
    assert length(mine(s, first, "Realm-Cloaked Giant")) == 2
  end

  describe "Savior of Ollenbock" do
    test "training with a stronger attacker; exiles from battlefield or graveyard; all back as it goes" do
      {s, first, second} = table()
      {[savior, bears], s} = put_all(s, first, ["Savior of Ollenbock", "Grizzly Bears"])
      {angel, s} = put(s, second, "Serra Angel")
      {elves, s} = in_graveyard(s, second, "Llanowar Elves")
      {_, s} = in_graveyard(s, second, "Sol Ring")
      s = s |> to_attacks() |> act!({:attack, savior}) |> act!({:attack, bears}) |> act!(:done)
      # The Bears gone, it still trains.
      s = s |> buried(bears) |> play_until(&asked?(&1, :target))
      assert counters(s, savior, :p1p1) == 1
      refute permanent(savior) in options(s)
      assert "Llanowar Elves" in offered(s) and "Serra Angel" in offered(s)
      refute "Sol Ring" in offered(s)
      s = s |> act!(permanent(angel)) |> resolve()
      assert exiled(s, second) == ["Serra Angel"]
      {bears, s} = put(s, first, "Colossal Dreadmaw")
      s = play_until(s, &(&1.turn == 5 and &1.step == :declare_attackers), &no/1)
      s = s |> act!({:attack, savior}) |> act!({:attack, bears}) |> act!(:done)
      s = play_until(s, &asked?(&1, :target))
      s = s |> pick("Llanowar Elves") |> resolve()
      _ = elves
      assert Enum.sort(exiled(s, second)) == ["Llanowar Elves", "Serra Angel"]
      s = s |> buried(savior, :hand) |> act!(:pass) |> resolve()
      assert [_] = mine(s, second, "Serra Angel")
      assert [_] = mine(s, second, "Llanowar Elves")
    end

    test "alone, or with one no stronger, it doesn't train" do
      {s, first, _} = table()
      {[savior, elves], s} = put_all(s, first, ["Savior of Ollenbock", "Llanowar Elves"])
      s = s |> to_attacks() |> act!({:attack, savior}) |> act!({:attack, elves}) |> act!(:done)
      assert s.stack == []
    end

    test "gone before the exile resolves, the card stays exiled" do
      {s, first, second} = table()
      {[savior, bears], s} = put_all(s, first, ["Savior of Ollenbock", "Grizzly Bears"])
      {angel, s} = put(s, second, "Serra Angel")
      s = s |> to_attacks() |> act!({:attack, savior}) |> act!({:attack, bears}) |> act!(:done)
      s = play_until(s, &asked?(&1, :target))
      s = s |> act!(permanent(angel)) |> buried(savior) |> act!(:pass) |> resolve()
      # Its leaving trigger resolved first, with nothing exiled yet.
      assert exiled(s, second) == ["Serra Angel"]
    end
  end

  test "The Wandering Rescuer: flash and convoke; other tapped creatures of yours have hexproof" do
    {s, first, second} = table()
    s = s |> lands(first, "Plains", 3) |> lands(second, "Mountain", 1)
    {ids, s} = put_all(s, first, ["Grizzly Bears", "Wall of Omens"])
    {bolt, s} = give(s, second, "Lightning Bolt")
    {[id], s} = CardsInZones.hand(s, first, ["The Wandering Rescuer"])
    s = pass_until(s, at(2, :upkeep))
    s = act!(s, :pass)
    s = s |> cast(id) |> resolve()
    [%{id: rescuer}] = mine(s, first, "The Wandering Rescuer")
    assert Enum.all?(ids, &State.permanent(s, &1).tapped) and has?(s, rescuer, :double_strike)
    s = State.update_permanent(s, rescuer, &%{&1 | tapped: true})
    s = if decision(s).player == second, do: s, else: act!(s, :pass)
    s = act!(s, {:cast, bolt})
    assert permanent(rescuer) in options(s)
    refute Enum.any?(ids, &(permanent(&1) in options(s)))
  end

  test "Wall of Omens draws a card; it can't attack" do
    {s, first, _} = table()
    s = lands(s, first, "Plains", 2)
    {id, s} = give(s, first, "Wall of Omens")
    hand = length(hand(s, first))
    s = s |> cast(id) |> resolve()
    assert length(hand(s, first)) == hand
    [%{id: wall}] = mine(s, first, "Wall of Omens")
    s = pass_until(s, &(&1.turn == 3 and &1.step in [:declare_attackers, :main2]))
    refute {:attack, wall} in options(s)
  end
end
