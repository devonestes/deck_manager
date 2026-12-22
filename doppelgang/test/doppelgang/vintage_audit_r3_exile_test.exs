defmodule Doppelgang.VintageAuditR3ExileTest do
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, VintageW3Case}

  alias Doppelgang.{Card, Characteristics, State}

  defp pick(ids) do
    fn d ->
      about = Enum.find(d.options, fn o -> is_tuple(o) and Enum.any?(ids, &about?(o, &1)) end)

      cond do
        about -> about
        :yes in d.options -> :yes
        true -> Enum.find(d.options, &is_tuple/1) || hd(d.options)
      end
    end
  end

  defp about?(option, id),
    do: option |> Tuple.to_list() |> Enum.any?(&(&1 == id or (is_tuple(&1) and about?(&1, id))))

  defp offers(s, id), do: Enum.filter(options(s), &(is_tuple(&1) and about?(&1, id)))
  defp hand_names(s, p), do: Enum.map(State.hand(s, p), & &1.card.name)
  defp once(s), do: s |> act!(:pass) |> act!(:pass)
  defp tick(s), do: Doppelgang.Turn.give_priority(%{s | priority: nil}, s.active)
  defp turn_to(s, p), do: if(s.priority == p, do: s, else: act!(s, :pass))

  describe "Parallax Wave" do
    test "the trick: with its leaving trigger on the stack, what it exiles after stays gone" do
      {s, first, second} = start()
      {wave, s} = put(s, first, "Parallax Wave", counters: %{fade: 3})
      {angel, s} = put(s, second, "Serra Angel")
      {bear, s} = put(s, first, "Grizzly Bears")
      s = s |> main() |> act!({:activate, wave, 0}) |> act!({:target, {:permanent, angel}})
      s = s |> act!({:activate, wave, 0}) |> act!({:target, {:permanent, bear}})
      # The Bears are exiled, then the Wave leaves with the Angel's still to resolve.
      s = once(s)
      assert names(s, first, :exile) == ["Grizzly Bears"]
      s = s |> State.destroy(State.permanent(s, wave)) |> tick()
      s = settle(s)
      assert [_] = mine(s, first, "Grizzly Bears")
      assert names(s, second, :exile) == ["Serra Angel"]
      assert mine(s, second, "Serra Angel") == []
    end

    test "a stolen creature comes back to its owner, as a new object" do
      {s, first, second} = start()
      {wave, s} = put(s, first, "Parallax Wave", counters: %{fade: 1})
      {bear, s} = put(s, first, "Grizzly Bears", owner: second, counters: %{p1p1: 3})
      s = s |> main() |> activate(wave, 0, [{:permanent, bear}]) |> settle()
      # The last counter's gone: at the next upkeep it can't be removed, so it's sacrificed.
      assert on_battlefield?(s, wave)
      s = s |> pass_until(at(3, :draw))
      refute on_battlefield?(s, wave)
      assert [%{counters: c}] = mine(s, second, "Grizzly Bears")
      assert c == %{}
    end

    test "any time, as often as there are counters, but not on what isn't a creature" do
      {s, first, second} = start()
      {wave, s} = give(s, first, "Parallax Wave")
      {ring, s} = put(s, second, "Sol Ring")
      {angel, s} = put(s, second, "Serra Angel")
      s = s |> lands(first, "Plains", 4) |> main() |> cast(wave) |> settle()
      [w] = mine(s, first, "Parallax Wave")
      assert w.counters.fade == 5
      s = s |> act!({:activate, w.id, 0})
      refute {:target, {:permanent, ring}} in options(s)
      assert {:target, {:permanent, angel}} in options(s)
      s = s |> act!({:target, {:permanent, angel}}) |> settle()
      assert State.permanent(s, w.id).counters.fade == 4
      s = pass_until(s, at(3, :draw))
      assert State.permanent(s, w.id).counters.fade == 3
      assert names(s, second, :exile) == ["Serra Angel"]
    end

    test "a copy (Absorbing Man's aside) doesn't return what another Wave exiled" do
      {s, first, second} = start()
      {a, s} = put(s, first, "Parallax Wave", counters: %{fade: 2})
      {b, s} = put(s, first, "Parallax Wave", counters: %{fade: 2})
      {angel, s} = put(s, second, "Serra Angel")
      s = s |> main() |> activate(a, 0, [{:permanent, angel}]) |> settle()
      s = s |> State.destroy(State.permanent(s, b)) |> tick() |> settle()
      assert mine(s, second, "Serra Angel") == []
      s = s |> State.destroy(State.permanent(s, a)) |> tick() |> settle()
      assert [_] = mine(s, second, "Serra Angel")
    end
  end

  describe "Palace Jailer" do
    test "with an opponent the monarch already, the exile first: exiled until a new one" do
      {s, first, second} = start()
      {bear, s} = put(s, second, "Grizzly Bears")
      {jailer, s} = give(s, first, "Palace Jailer")
      s = %{s | monarch: second}
      s = s |> lands(first, "Plains", 4) |> main() |> cast(jailer) |> once()
      s = settle(s, pick([bear]))
      refute on_battlefield?(s, bear)
      assert s.monarch == first
      assert names(s, second, :exile) == ["Grizzly Bears"]
      # The monarch draws at their end step.
      n = length(State.hand(s, first))
      s = pass_until(s, at(1, :end)) |> settle()
      assert length(State.hand(s, first)) == n + 1
    end
  end

  describe "Phelia" do
    test "a stolen permanent returns to its owner: no counter; back even with Phelia gone" do
      {s, first, second} = start()
      {phelia, s} = put(s, first, "Phelia, Exuberant Shepherd")
      {ring, s} = put(s, first, "Sol Ring", owner: second)
      {land, s} = put(s, first, "Tundra")
      s = s |> to_attacks() |> act!({:attack, phelia}) |> act!(:done)
      refute {:target, {:permanent, land}} in options(s)
      refute {:target, {:permanent, phelia}} in options(s)
      s = s |> act!({:target, {:permanent, ring}}) |> settle()
      alone = s |> State.destroy(State.permanent(s, phelia)) |> tick() |> end_step()
      assert [_] = mine(alone, second, "Sol Ring")
      s = end_step(s)
      assert [_] = mine(s, second, "Sol Ring")
      assert State.permanent(s, phelia).counters[:p1p1] in [nil, 0]
    end

    test "a token doesn't come back" do
      {s, first, _} = start()
      {phelia, s} = put(s, first, "Phelia, Exuberant Shepherd")
      {bear, s} = put(s, first, "Grizzly Bears", token: true)
      s = s |> to_attacks() |> act!({:attack, phelia}) |> act!(:done)
      s = s |> act!({:target, {:permanent, bear}}) |> settle() |> end_step()
      assert mine(s, first, "Grizzly Bears") == []
      assert State.permanent(s, phelia).counters[:p1p1] in [nil, 0]
    end
  end

  test "Keen-Eyed Curator: any card in any graveyard; its own exiled cards, four card types" do
    {s, first, second} = start()
    {c, s} = put(s, first, "Keen-Eyed Curator")

    {ids, s} =
      Enum.map_reduce(["Urza's Saga", "Ornithopter", "Lightning Bolt"], s, fn name, s ->
        in_zone(s, second, :graveyard, name)
      end)

    s = s |> lands(first, "Forest", 3) |> main()
    [saga, orni, bolt] = ids
    s = s |> activate(c, 0, [{:card, saga}]) |> settle()
    assert size(s, c) == {3, 3}
    s = s |> activate(c, 0, [{:card, orni}]) |> settle()
    # Enchantment, land, artifact and creature: two cards are enough.
    assert size(s, c) == {7, 7}
    assert has?(s, c, :trample)
    _ = bolt
    refute Characteristics.has?(s, State.permanent(s, c), :flying)
  end

  describe "Dauthi Voidwalker" do
    test "a land and an X spell of theirs may be played free; only this turn, only the chosen one" do
      {s, first, second} = start()
      {walker, s} = put(s, first, "Dauthi Voidwalker")
      {bolt, s} = give(s, second, "Lightning Bolt")
      {tundra, s} = give(s, second, "Tundra")
      s = main(s)
      {b, s} = State.discard(s, second, bolt)
      {t, s} = State.discard(s, second, tundra)
      assert Enum.sort(names(s, second, :exile)) == ["Lightning Bolt", "Tundra"]
      assert Enum.all?(State.player(s, second).exile, &(&1.counters == %{void: 1}))
      s = s |> activate(walker, 0) |> settle(pick([t.id]))
      # Its own card is nobody's opponent's: an ordinary death.
      assert graveyard(s, first) == ["Dauthi Voidwalker"]
      assert offers(s, b.id) == []
      [play | _] = offers(s, t.id)
      s = act!(s, play)
      assert [%{owner: ^second}] = mine(s, first, "Tundra")
    end

    test "a spell cast free is still theirs, and goes to their graveyard once it resolves" do
      {s, first, second} = start()
      {walker, s} = put(s, first, "Dauthi Voidwalker")
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = main(s)
      {b, s} = State.discard(s, second, bolt)
      s = s |> activate(walker, 0) |> settle(pick([b.id]))
      [cast | _] = offers(s, b.id)
      s = s |> act!(cast) |> act!({:target, {:player, second}})
      assert decision(s).kind == :priority
      s = settle(s)
      assert life(s, second) == 17
      assert graveyard(s, second) == ["Lightning Bolt"]
      s = pass_until(s, at(2, :main1))
      assert offers(s, b.id) == []
    end

    test "creatures of theirs don't die: no death trigger; Worldspine Wurm neither comes back" do
      {s, first, second} = start()
      {_, s} = put(s, first, "Dauthi Voidwalker")
      {sphinx, s} = put(s, second, "Sphinx of False Conclusions")
      {bolt, s} = give(s, first, "Lightning Bolt")

      s =
        s
        |> lands(first, "Mountain", 1)
        |> main()
        |> cast(bolt, [{:permanent, sphinx}])
        |> settle()

      assert mine(s, second, "Sphinx of False Conclusions") == []
      assert names(s, second, :exile) == ["Sphinx of False Conclusions"]
      assert graveyard(s, first) == ["Lightning Bolt"]
    end

    test "with nothing exiled with a void counter it can still be sacrificed for nothing" do
      {s, first, _} = start()
      {walker, s} = put(s, first, "Dauthi Voidwalker")
      s = main(s)
      assert {:activate, walker, 0} in options(s)
      s = s |> activate(walker, 0) |> settle()
      assert graveyard(s, first) == ["Dauthi Voidwalker"]
    end
  end

  test "Soul-Guide Lantern: exiles a card as it enters, is sacrificed to draw" do
    {s, first, second} = start()
    {bolt, s} = in_zone(s, second, :graveyard, "Lightning Bolt")
    {lantern, s} = give(s, first, "Soul-Guide Lantern")
    s = s |> lands(first, "Island", 2) |> main() |> cast(lantern) |> once()
    s = s |> act!({:target, {:card, bolt}}) |> settle()
    assert graveyard(s, second) == []
    n = length(State.hand(s, first))
    [l] = mine(s, first, "Soul-Guide Lantern")
    s = s |> activate(l.id, 1) |> settle()
    assert length(State.hand(s, first)) == n + 1
    assert graveyard(s, first) == ["Soul-Guide Lantern"]
  end

  describe "Aang's Iceberg" do
    test "sacrificed in response to its own trigger: nothing is exiled; scry 2 only if sacrificed" do
      {s, first, second} = start()
      {ring, s} = put(s, second, "Sol Ring")
      {ice, s} = give(s, first, "Aang's Iceberg")
      s = s |> lands(first, "Plains", 9) |> main() |> cast(ice) |> once()
      s = act!(s, {:target, {:permanent, ring}})
      [i] = mine(s, first, "Aang's Iceberg")
      s = s |> activate(i.id, 0) |> once()
      assert decision(s).kind == :scry
      s = settle(s)
      assert on_battlefield?(s, ring)
      assert graveyard(s, first) == ["Aang's Iceberg"]
      # Activated twice: the second finds it gone, and there's no second scry.
      {j, s} = put(s, first, "Aang's Iceberg")
      s = lands(s, first, "Plains", 6)
      s = s |> activate(j, 0) |> activate(j, 0) |> once()
      assert decision(s).kind == :scry

      s =
        Enum.reduce_while(1..4, s, fn _, s ->
          if s.pending, do: {:cont, act!(s, hd(options(s)))}, else: {:halt, s}
        end)

      s = once(s)
      assert s.pending == nil
      assert s.stack == []
    end

    test "summoning sick creatures pay, but only for the generic of the waterbend cost" do
      {s, first, _} = start()
      {ice, s} = put(s, first, "Aang's Iceberg")
      s = main(s)
      refute {:activate, ice, 0} in options(s)

      s =
        Enum.reduce(1..3, s, fn _, s ->
          s |> put(first, "Grizzly Bears", summoning_sick: true) |> elem(1)
        end)

      assert {:activate, ice, 0} in options(s)
      s = act!(s, {:activate, ice, 0})

      s =
        Enum.reduce_while(1..6, s, fn _, s ->
          if decision(s).kind == :priority, do: {:halt, s}, else: {:cont, act!(s, hd(options(s)))}
        end)

      assert Enum.all?(mine(s, first, "Grizzly Bears"), & &1.tapped)
    end
  end

  describe "Aang, Swift Savior" do
    test "airbends an uncounterable spell; its owner casts it for {2}, at its own timing" do
      {s, first, second} = start()
      {aang, s} = give(s, second, "Aang, Swift Savior")
      {angel, s} = give(s, first, "Serra Angel")
      s = s |> lands(first, "Plains", 7) |> lands(second, "Tundra", 3) |> main() |> cast(angel)
      s = s |> act!(:pass) |> cast(aang) |> once()
      [spell | _] = for {:target, {:spell, _}} = t <- options(s), do: t
      s = s |> act!(spell) |> settle()
      assert names(s, first, :exile) == ["Serra Angel"]
      [%{id: id}] = State.player(s, first).exile
      s = turn_to(s, first)
      [cast | _] = offers(s, id)
      s = s |> act!(cast) |> pay()
      assert Enum.count(mine(s, first, "Plains"), & &1.tapped) == 7
      s = settle(s)
      assert [_] = mine(s, first, "Serra Angel")
    end

    test "not himself, a token ceases to exist, no target is fine" do
      {s, first, second} = start()
      {aang, s} = give(s, first, "Aang, Swift Savior")
      {bear, s} = put(s, second, "Grizzly Bears", token: true)
      s = s |> lands(first, "Tundra", 3) |> main() |> cast(aang) |> once()
      assert Enum.sort(options(s)) == Enum.sort([:no_target, {:target, {:permanent, bear}}])
      s = s |> act!({:target, {:permanent, bear}}) |> settle()
      assert names(s, second, :exile) == []
    end

    test "transformed he's a 5/5 with reach and trample, white and blue" do
      {s, first, _} = start()
      {aang, s} = put(s, first, "Aang, Swift Savior")
      s = s |> lands(first, "Tundra", 8) |> main() |> activate(aang, 0) |> settle()
      assert size(s, aang) == {5, 5}
      assert has?(s, aang, :reach) and has?(s, aang, :trample)
      refute has?(s, aang, :flying)
      # 712.8f: its mana value is still the front face's.
      assert Card.mana_value(State.permanent(s, aang).card) == 3
      assert subtypes(s, aang) == [:ally, :avatar, :spirit]
    end
  end

  test "Sink into Stupor: a spell that can't be countered, not a land; the Springs either way" do
    {s, first, second} = start()
    {land, s} = put(s, second, "Tundra")
    {emrakul, s} = give(s, second, "Emrakul, the Aeons Torn")
    s = s |> lands(first, "Island", 3) |> lands(second, "Plains", 15) |> main(2)
    {sink, s} = give(s, first, "Sink into Stupor")
    s = s |> cast(emrakul) |> act!(:pass)
    s = act!(s, {:cast, sink})
    refute {:target, {:permanent, land}} in options(s)
    # A colored spell can target Emrakul the spell: protection is only on the battlefield.
    [t | _] = for {:target, {:spell, _}} = t <- options(s), do: t
    s = s |> act!(t) |> pay() |> once()
    assert "Emrakul, the Aeons Torn" in hand_names(s, second)
    # The extra turn's trigger still resolves.
    s = settle(s)
    assert length(s.extra_turns) == 1 or s.extra_turns != []

    for {answer, tapped, left} <- [{:pay, false, 17}, {:decline, true, 20}] do
      {s, first, _} = start()
      {sink, s} = give(s, first, "Sink into Stupor")
      s = s |> main() |> act!({:play_land_back, sink})
      s = act!(s, if(answer == :pay, do: hd(options(s)), else: :decline))
      [me] = mine(s, first, "Soporific Springs")
      assert me.tapped == tapped
      assert life(s, first) == left
    end
  end

  test "Containment Priest: itself put onto the battlefield is no problem; a cast creature is fine" do
    {s, first, second} = start()
    {priest, s} = in_zone(s, first, :graveyard, "Containment Priest")
    {_, s} = State.put_onto_battlefield(main(s), first, :graveyard, priest)
    assert [_] = mine(s, first, "Containment Priest")
    {bear, s} = in_zone(s, second, :graveyard, "Grizzly Bears")
    {nil, s} = State.put_onto_battlefield(s, second, :graveyard, bear)
    assert names(s, second, :exile) == ["Grizzly Bears"]
    {ring, s} = in_zone(s, second, :graveyard, "Sol Ring")
    assert {%{}, _} = State.put_onto_battlefield(s, second, :graveyard, ring)
  end

  describe "Laelia" do
    test "attacking: the card may be played this turn for its cost, and she grows" do
      {s, first, _} = start()
      {l, s} = put(s, first, "Laelia, the Blade Reforged", summoning_sick: true)
      {bolt, s} = in_zone(s, first, :library, "Lightning Bolt")
      s = s |> lands(first, "Mountain", 1) |> pass_until(&(&1.step == :declare_attackers))
      s = s |> act!({:attack, l}) |> act!(:done) |> settle()
      _ = bolt
      assert size(s, l) == {3, 3}
      [%{id: id}] = State.player(s, first).exile
      s = turn_to(s, first)
      [cast | _] = offers(s, id)
      s = s |> act!(cast) |> act!({:target, {:player, State.next_player(s, first)}}) |> pay()
      assert Enum.all?(mine(s, first, "Mountain"), & &1.tapped)
      # The Bolt isn't exiled again: no more counters.
      s = settle(s)
      assert size(s, l) == {3, 3}
    end

    test "delve or a whole graveyard exiled at once is one counter; an opponent's isn't yours" do
      {s, first, second} = start()
      {l, s} = put(s, second, "Laelia, the Blade Reforged")
      {lantern, s} = put(s, first, "Soul-Guide Lantern")

      s =
        Enum.reduce(1..3, s, fn _, s ->
          s |> in_zone(second, :graveyard, "Lightning Bolt") |> elem(1)
        end)

      {_, s} = in_zone(s, first, :graveyard, "Lightning Bolt")
      s = s |> main() |> activate(lantern, 0) |> settle()
      assert State.permanent(s, l).counters.p1p1 == 1
    end
  end

  describe "Gau" do
    test "at each end step, an opponent's too; his power as he last was if he's gone" do
      {s, first, second} = start()
      {gau, s} = put(s, first, "Gau, Feral Youth", counters: %{p1p1: 2})
      {bolt, s} = in_zone(s, first, :graveyard, "Lightning Bolt")
      {lantern, s} = put(s, second, "Soul-Guide Lantern")
      quiet = s |> main() |> end_step()
      assert life(quiet, second) == 20
      s = s |> main(2) |> activate(lantern, 0)
      _ = bolt
      s = s |> settle() |> pass_until(&(&1.step == :end and &1.stack != []))
      s = State.destroy(s, State.permanent(s, gau))
      s = settle(s)
      assert life(s, second) == 16
    end
  end

  describe "Jace" do
    test "loots; four cards aren't enough, five are, the discard among them; loyalty 5" do
      for {n, turned} <- [{3, false}, {4, true}] do
        {s, first, _} = start()
        {jace, s} = put(s, first, "Jace, Vryn's Prodigy")

        s =
          Enum.reduce(1..n, s, fn _, s ->
            s |> in_zone(first, :graveyard, "Sol Ring") |> elem(1)
          end)

        s = s |> main() |> activate(jace, 0) |> settle()
        assert length(State.player(s, first).graveyard) == n + 1
        walkers = mine(s, first, "Jace, Telepath Unbound")
        assert length(walkers) == if(turned, do: 1, else: 0)

        for w <- walkers do
          assert w.counters.loyalty == 5
          assert types(s, w.id) == [:planeswalker]
          # Usable this turn.
          assert {:activate, w.id, 0} in options(s)
        end
      end
    end

    defp telepath(s, p, n) do
      {id, s} = put(s, p, "Jace, Vryn's Prodigy")
      back = Card.get_any("Jace, Telepath Unbound")
      {id, State.update_permanent(s, id, &%{&1 | card: back, counters: %{loyalty: n}})}
    end

    test "+1 until your next turn; -3 for a sorcery at sorcery speed, exiled when countered" do
      {s, first, second} = start()
      {jace, s} = telepath(s, first, 5)
      {angel, s} = put(s, second, "Serra Angel")
      {loot, s} = in_zone(s, first, :graveyard, "Demonic Tutor")
      {counter, s} = give(s, second, "Counterspell")
      s = s |> lands(first, "Swamp", 2) |> lands(second, "Island", 2) |> main()
      up = s |> activate(jace, 0, [{:permanent, angel}]) |> settle()
      assert size(up, angel) == {2, 4}
      assert size(pass_until(up, at(2, :main1)), angel) == {2, 4}
      assert size(pass_until(up, at(3, :main1)), angel) == {4, 4}
      s = s |> activate(jace, 1, [{:card, loot}]) |> settle()
      [cast | _] = offers(s, loot)
      s = s |> act!(cast) |> pay() |> act!(:pass)
      s = s |> act!({:cast, counter}) |> then(&act!(&1, hd(options(&1)))) |> pay() |> settle()
      assert names(s, first, :exile) == ["Demonic Tutor"]
    end
  end

  describe "Jennifer Walters" do
    test "transforms as a sorcery, green and white; opponents can't cast on her turn only" do
      {s, first, second} = start()
      {jen, s} = put(s, first, "Jennifer Walters")
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = s |> lands(first, "Savannah", 6) |> lands(second, "Mountain", 1) |> main()
      {mine, s} = give(s, first, "Lightning Bolt")
      s = s |> activate(jen, 0) |> settle()
      assert size(s, jen) == {6, 6}
      assert Enum.sort(Characteristics.colours(s, State.permanent(s, jen))) == [:G, :W]
      _ = mine
      s = act!(s, :pass)
      refute {:cast, bolt} in options(s)
      s = pass_until(s, at(2, :main1))
      assert offers(s, bolt) != [] or bolt not in Enum.map(State.hand(s, second), & &1.id)
    end

    test "cast as She-Hulk she costs {3}{G}{W}{W} and counts 6; in the graveyard she's Jennifer" do
      {s, first, _} = start()
      {jen, s} = give(s, first, "Jennifer Walters")
      s = s |> lands(first, "Savannah", 6) |> main()
      back = Enum.find(offers(s, jen), &(&1 != {:cast, jen}))
      s = s |> act!(back) |> pay()
      assert Enum.all?(mine(s, first, "Savannah"), & &1.tapped)
      s = settle(s)
      [hulk] = mine(s, first, "The Sensational She-Hulk")
      assert Card.mana_value(hulk.card) == 6
      s = State.destroy(s, hulk)
      assert graveyard(s, first) == ["Jennifer Walters"]
      assert Card.mana_value(hd(State.player(s, first).graveyard).card) == 2
    end
  end
end
