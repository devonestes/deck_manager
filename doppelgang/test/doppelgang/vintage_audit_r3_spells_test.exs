defmodule Doppelgang.VintageAuditR3SpellsTest do
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, VintageW3Case}

  alias Doppelgang.{Characteristics, State}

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

  defp ready(p_lands) do
    {s, first, second} = start()
    s = Enum.reduce(p_lands, s, fn {land, n}, s -> lands(s, first, land, n) end)
    {main(s), first, second}
  end

  test "Infernal Grasp: 2 life; not an indestructible creature; no life lost if the target's gone" do
    {s, first, second} = ready([{"Swamp", 4}])
    {bear, s} = put(s, second, "Grizzly Bears")
    {colossus, s} = put(s, second, "Blightsteel Colossus")
    {a, s} = give(s, first, "Infernal Grasp")
    {b, s} = give(s, first, "Infernal Grasp")
    s = s |> cast(a, [{:permanent, colossus}]) |> settle()
    assert on_battlefield?(s, colossus)
    assert life(s, first) == 18
    s = cast(s, b, [{:permanent, bear}])
    {_, s} = State.leave_battlefield(s, State.permanent(s, bear), :hand)
    s = settle(s)
    assert life(s, first) == 18
  end

  test "Bloodchief's Thirst: mana value 2 or less; kicked, anything, planeswalkers too" do
    {s, first, second} = ready([{"Swamp", 5}])
    {bear, s} = put(s, second, "Grizzly Bears")
    {oko, s} = put(s, second, "Oko, Thief of Crowns", counters: %{loyalty: 4})
    {ring, s} = put(s, second, "Sol Ring")
    {a, s} = give(s, first, "Bloodchief's Thirst")
    plain = act!(s, {:cast, a})
    plain = if :no in options(plain), do: act!(plain, :no), else: plain
    [kick | _] = Enum.filter(options(act!(s, {:cast, a})) ++ options(s), &(inspect(&1) =~ "kick"))
    refute {:target, {:permanent, oko}} in options(plain)
    s = if kick in options(s), do: act!(s, kick), else: s |> act!({:cast, a}) |> act!(kick)
    refute {:target, {:permanent, ring}} in options(s)
    s = s |> act!({:target, {:permanent, oko}}) |> pay() |> settle()
    refute on_battlefield?(s, oko)
    assert Enum.count(mine(s, first, "Swamp"), & &1.tapped) == 4
    _ = bear
  end

  test "Imperial Seal puts the card on top after shuffling; Demonic Tutor in hand, not drawn" do
    {s, first, _} = ready([{"Swamp", 3}])
    {bolt, s} = in_zone(s, first, :library, "Lightning Bolt")
    {_, s} = in_zone(s, first, :library, "Plains")
    {seal, s} = give(s, first, "Imperial Seal")
    {tutor, s} = give(s, first, "Demonic Tutor")
    s = s |> cast(seal) |> settle(pick([bolt]))
    assert hd(State.player(s, first).library).card.name == "Lightning Bolt"
    assert life(s, first) == 18
    top = hd(State.player(s, first).library).id
    s = s |> cast(tutor) |> settle(pick([top]))
    assert "Lightning Bolt" in hand_names(s, first)
    assert life(s, first) == 18
  end

  describe "Vraska's Final Mercy" do
    test "2 life and a creature; or a Jace token with 6, then 12" do
      {s, first, second} = ready([{"Swamp", 6}])
      {angel, s} = put(s, second, "Serra Angel")
      {a, s} = give(s, first, "Vraska's Final Mercy")
      {b, s} = give(s, first, "Vraska's Final Mercy")
      {c, s} = give(s, first, "Vraska's Final Mercy")
      s = s |> mode(a, 1) |> pay() |> settle()
      assert life(s, first) == 18
      [jace] = Enum.filter(s.battlefield, & &1.token)
      assert jace.counters.loyalty == 6
      assert types(s, jace.id) == [:planeswalker]
      assert subtypes(s, jace.id) == [:jace]
      assert Characteristics.colours(s, jace) == [:U]
      s = s |> mode(b, 1) |> pay() |> settle()
      assert State.permanent(s, jace.id).counters.loyalty == 12
      n = length(State.hand(s, first))
      s = s |> activate(jace.id, 1) |> settle()
      assert length(State.hand(s, first)) == n + 1
      assert State.permanent(s, jace.id).counters.loyalty == 9
      refute {:activate, jace.id, 0} in options(s)
      s = s |> mode(c, 0) |> act!({:target, {:permanent, angel}}) |> pay() |> settle()
      refute on_battlefield?(s, angel)
      assert life(s, first) == 14
    end

    test "a nontoken Jace doesn't get them" do
      {s, first, _} = ready([{"Swamp", 2}])
      {id, s} = put(s, first, "Jace, Vryn's Prodigy")
      back = Doppelgang.Card.get_any("Jace, Telepath Unbound")
      s = State.update_permanent(s, id, &%{&1 | card: back, counters: %{loyalty: 5}})
      {a, s} = give(s, first, "Vraska's Final Mercy")
      s = s |> mode(a, 1) |> pay() |> settle()
      assert State.permanent(s, id).counters.loyalty == 5
      assert [%{counters: %{loyalty: 6}}] = Enum.filter(s.battlefield, & &1.token)
    end

    defp mode(s, id, m) do
      s = act!(s, {:cast, id})

      if decision(s).kind == :modes or Enum.any?(options(s), &match?({:modes, _}, &1)),
        do: act!(s, Enum.find(options(s), &(&1 == {:modes, [m]}))),
        else: s
    end
  end

  describe "Tendrils of Agony" do
    test "storm counts everyone's spells; each copy may have a new target; countering it leaves them" do
      {s, first, second} = ready([{"Swamp", 5}, {"Mountain", 1}])
      s = lands(s, second, "Island", 2)
      {bolt, s} = give(s, first, "Lightning Bolt")
      {mox, s} = give(s, first, "Mox Pearl")
      {tendrils, s} = give(s, first, "Tendrils of Agony")
      {counter, s} = give(s, second, "Counterspell")
      s = s |> act!({:cast, bolt}) |> act!({:target, {:player, second}})
      red = Enum.find(mine(s, first, "Mountain"), & &1) |> Map.fetch!(:id)
      s = s |> act!({:activate, red, 0}) |> pay() |> settle()
      s = s |> cast(mox) |> settle()
      s = s |> cast(tendrils, [{:player, second}])
      # In response, with the storm trigger on the stack, the original is countered.
      s = act!(s, :pass)
      s = s |> act!({:cast, counter}) |> then(&act!(&1, hd(options(&1)))) |> pay() |> once()
      assert "Tendrils of Agony" in graveyard(s, first)

      s =
        settle(s, fn d -> Enum.find(d.options, &(&1 in [:keep, :done, :no])) || hd(d.options) end)

      # Bolt 3, then two copies of 2 each.
      assert life(s, second) == 20 - 3 - 4
      assert life(s, first) == 24
    end
  end

  describe "Pompous Battlemage" do
    test "enters prepared: its spell once, prowess by it; only its controller; gone when it's gone" do
      {s, first, second} = ready([{"Mountain", 3}])
      {mage, s} = give(s, first, "Pompous Battlemage")
      s = s |> cast(mage) |> settle()
      [m] = mine(s, first, "Pompous Battlemage")
      assert m.prepared
      gone = State.destroy(s, m)
      refute Enum.any?(offers(gone, m.id), &(inspect(&1) =~ "prepare"))
      [act | _] = Enum.filter(options(s), &(inspect(&1) =~ "prepare"))
      n = length(State.hand(s, first))
      s = s |> act!(act) |> pay()
      refute State.permanent(s, m.id).prepared
      s = settle(s, pick([]))
      # A discard and a draw.
      assert length(State.hand(s, first)) == n
      assert length(State.player(s, first).graveyard) == 1
      assert size(s, m.id) == {2, 2}
      refute Enum.any?(options(s), &(inspect(&1) =~ "prepare"))
      s = pass_until(s, at(2, :main1))
      assert size(s, m.id) == {1, 1}
      _ = second
    end

    test "a sorcery: not on the opponent's turn; no discard, no draw; a copy enters prepared" do
      {s, first, second} = ready([{"Island", 2}, {"Mountain", 1}])
      {m, s} = put(s, second, "Pompous Battlemage", prepared: false)
      {image, s} = give(s, first, "Phantasmal Image")
      s = s |> cast(image) |> settle(answers(%{enter_as_copy: {:copy, m}}))
      [copy] = mine(s, first, "Pompous Battlemage")
      assert copy.prepared
      [act | _] = Enum.filter(options(s), &(inspect(&1) =~ "prepare"))
      n = length(State.hand(s, first))
      no = s |> act!(act) |> pay() |> settle(answers(%{may: :no}))
      assert length(State.hand(no, first)) == n
      s = pass_until(s, at(2, :main1))
      refute Enum.any?(options(turn_to(s, first)), &(inspect(&1) =~ "prepare"))
    end

    defp turn_to(s, p), do: if(s.priority == p, do: s, else: act!(s, :pass))
  end

  test "Voldaren Epicure: 1 damage and a Blood, which loots" do
    {s, first, second} = ready([{"Mountain", 2}])
    {e, s} = give(s, first, "Voldaren Epicure")
    s = s |> cast(e) |> settle()
    assert life(s, second) == 19
    [blood] = mine(s, first, "Blood")
    assert types(s, blood.id) == [:artifact]
    n = length(State.hand(s, first))
    s = act!(s, {:activate, blood.id, 0})

    s =
      Enum.reduce_while(1..6, s, fn _, s ->
        if decision(s).kind == :priority, do: {:halt, s}, else: {:cont, act!(s, hd(options(s)))}
      end)

    assert length(State.hand(s, first)) == n - 1
    s = settle(s)
    assert length(State.hand(s, first)) == n
    refute on_battlefield?(s, blood.id)
  end

  describe "Embereth Shieldbreaker" do
    test "its Adventure, then the creature from exile; countered, the card's just in the graveyard" do
      {s, first, second} = ready([{"Mountain", 3}])
      {k, s} = give(s, first, "Embereth Shieldbreaker")
      {ring, s} = put(s, second, "Sol Ring")
      {counter, s} = give(s, second, "Counterspell")
      s = lands(s, second, "Island", 2)
      [display] = Enum.reject(offers(s, k), &(&1 == {:cast, k}))
      s = s |> act!(display) |> act!({:target, {:permanent, ring}}) |> pay()

      lost =
        s
        |> act!(:pass)
        |> act!({:cast, counter})
        |> then(&act!(&1, hd(options(&1))))
        |> pay()
        |> settle()

      assert graveyard(lost, first) == ["Embereth Shieldbreaker"]
      s = settle(s)
      refute on_battlefield?(s, ring)
      [%{id: id}] = State.player(s, first).exile
      assert [cast] = offers(s, id)
      s = s |> act!(cast) |> pay() |> settle()
      assert [_] = mine(s, first, "Embereth Shieldbreaker")
    end
  end

  test "Goblin Engineer: an artifact into the graveyard; one of 3 or less back, not the one sacrificed" do
    {s, first, _} = ready([{"Mountain", 3}])
    {jitte, s} = in_zone(s, first, :library, "Umezawa's Jitte")
    {b, s} = in_zone(s, first, :graveyard, "Blightsteel Colossus")
    {e, s} = give(s, first, "Goblin Engineer")
    s = s |> cast(e) |> settle(pick([jitte]))
    assert "Umezawa's Jitte" in graveyard(s, first)
    s = pass_until(s, at(3, :main1))
    [me] = mine(s, first, "Goblin Engineer")
    # No artifact to sacrifice yet.
    refute {:activate, me.id, 0} in options(s)
    {ring, s} = put(s, first, "Sol Ring")
    s = act!(s, {:activate, me.id, 0})
    [target] = options(s)
    refute target == {:target, {:card, b}}
    s = act!(s, target)

    s =
      Enum.reduce_while(1..6, s, fn _, s ->
        if decision(s).kind == :priority,
          do: {:halt, s},
          else: {:cont, act!(s, pick([ring]).(decision(s)))}
      end)

    s = settle(s)
    assert [_] = mine(s, first, "Umezawa's Jitte")
    assert "Sol Ring" in graveyard(s, first)
  end

  test "Samut gives your creatures haste, herself too; not an opponent's" do
    {s, first, second} = ready([{"Mountain", 2}])
    {samut, s} = give(s, first, "Samut, Hazoret's Champion")
    {bear, s} = put(s, first, "Grizzly Bears", summoning_sick: true)
    {theirs, s} = put(s, second, "Grizzly Bears")
    s = s |> cast(samut) |> settle()
    [me] = mine(s, first, "Samut, Hazoret's Champion")
    assert has?(s, bear, :haste) and has?(s, me.id, :haste)
    refute has?(s, theirs, :haste)
    s = pass_until(s, &(&1.step == :declare_attackers))
    assert {:attack, bear} in options(s) and {:attack, me.id} in options(s)
  end

  describe "Slickshot Show-Off" do
    test "plotted: free on a later turn, as a sorcery, not this one; +2/+0 for noncreature spells" do
      {s, first, second} = ready([{"Mountain", 3}])
      {show, s} = give(s, first, "Slickshot Show-Off")
      plot = Enum.find(options(s), &(inspect(&1) =~ "plot"))
      s = s |> act!(plot) |> pay()
      [%{id: id}] = State.player(s, first).exile
      assert offers(s, id) == []
      s = pass_until(s, at(3, :main1))
      {bolt, s} = give(s, first, "Lightning Bolt")
      [free] = offers(s, id)
      s = s |> act!(free) |> settle()
      assert Enum.count(mine(s, first, "Mountain"), & &1.tapped) == 0
      [me] = mine(s, first, "Slickshot Show-Off")
      assert has?(s, me.id, :flying) and has?(s, me.id, :haste)
      s = s |> cast(bolt, [{:player, second}]) |> settle()
      assert size(s, me.id) == {3, 2}
      s = pass_until(s, at(4, :main1))
      assert size(s, me.id) == {1, 2}
      _ = show
    end
  end

  test "Lava Dart is exiled after its flashback even when countered; the Mountain may be the last" do
    {s, first, second} = ready([{"Mountain", 1}])
    {bear, s} = put(s, second, "Phantasmal Image", counters: %{p1p1: 1})
    {dart, s} = give(s, first, "Lava Dart")
    s = s |> cast(dart, [{:permanent, bear}]) |> settle()
    refute on_battlefield?(s, bear)
    [%{id: id}] = State.player(s, first).graveyard
    s = s |> lands(second, "Island", 2)
    {counter, s} = give(s, second, "Counterspell")
    s = s |> act!({:flashback, id}) |> act!({:target, {:player, second}})

    s =
      Enum.reduce_while(1..3, s, fn _, s ->
        if decision(s).kind == :priority, do: {:halt, s}, else: {:cont, act!(s, hd(options(s)))}
      end)

    assert mine(s, first, "Mountain") == []

    s =
      s
      |> act!(:pass)
      |> act!({:cast, counter})
      |> then(&act!(&1, hd(options(&1))))
      |> pay()
      |> settle()

    assert life(s, second) == 20
    assert names(s, first, :exile) == ["Lava Dart"]
  end

  test "Unholy Heat: 6 only with four card types in the graveyard as it resolves, itself not there" do
    for {names, dead} <- [
          {["Ornithopter", "Plains"], false},
          {["Ornithopter", "Plains", "Demonic Tutor"], true}
        ] do
      {s, first, second} = ready([{"Mountain", 1}])
      s = Enum.reduce(names, s, fn n, s -> s |> in_zone(first, :graveyard, n) |> elem(1) end)
      {angel, s} = put(s, second, "Serra Angel")
      {heat, s} = give(s, first, "Unholy Heat")
      s = s |> cast(heat, [{:permanent, angel}]) |> settle()
      assert on_battlefield?(s, angel) == not dead
    end
  end

  test "Sear: 4 damage takes loyalty; no player" do
    {s, first, second} = ready([{"Mountain", 2}])
    {oko, s} = put(s, second, "Oko, Thief of Crowns", counters: %{loyalty: 5})
    {sear, s} = give(s, first, "Sear")
    s = act!(s, {:cast, sear})
    assert options(s) == [target: {:permanent, oko}]
    s = s |> act!({:target, {:permanent, oko}}) |> pay() |> settle()
    assert State.permanent(s, oko).counters.loyalty == 1
  end

  test "Pyrokinesis: not itself exiled for it; divided as cast; one target gone, the rest as divided" do
    {s, first, second} = ready([])
    {a, s} = put(s, second, "Grizzly Bears")
    {b, s} = put(s, second, "Grizzly Bears")
    {pyro, s} = give(s, first, "Pyrokinesis")
    refute {:cast_with, pyro, :alternative} in options(s)
    {bolt, s} = give(s, first, "Lightning Bolt")
    s = act!(s, {:cast_with, pyro, :alternative})
    s = s |> act!({:target, {:permanent, a}}) |> act!({:target, {:permanent, b}})

    s =
      Enum.reduce_while(1..8, s, fn _, s ->
        d = decision(s)

        cond do
          d.kind == :priority ->
            {:halt, s}

          true ->
            {:cont,
             act!(
               s,
               Enum.find(d.options, &(&1 in [:done, {:division, [2, 2]}, {:divide, [2, 2]}])) ||
                 hd(d.options)
             )}
        end
      end)

    assert names(s, first, :exile) == ["Lightning Bolt"]
    _ = bolt
    [spell] = s.stack
    assert Enum.sum(spell.division) == 4
    assert Enum.all?(spell.division, &(&1 >= 1))
    {_, s} = State.leave_battlefield(s, State.permanent(s, a), :hand)
    s = settle(s)
    assert State.permanent(s, b) == nil == List.last(spell.division) >= 2
  end

  test "Faithless Looting: draws two before discarding two; flashback {2}{R}" do
    {s, first, _} = ready([{"Mountain", 4}])
    s = State.update_player(s, first, &%{&1 | hand: []})
    {loot, s} = give(s, first, "Faithless Looting")
    s = s |> cast(loot) |> settle()
    assert State.hand(s, first) == []
    assert length(State.player(s, first).graveyard) == 3
    id = Enum.find(State.player(s, first).graveyard, &(&1.card.name == "Faithless Looting")).id
    s = s |> act!({:flashback, id}) |> pay() |> settle()
    assert names(s, first, :exile) == ["Faithless Looting"]
    assert Enum.count(mine(s, first, "Mountain"), & &1.tapped) == 4
  end

  test "Impractical Joke: no target is fine; protection from red doesn't stop damage after it" do
    {s, first, second} = ready([{"Mountain", 1}])
    {joke, s} = give(s, first, "Impractical Joke")
    s = s |> act!({:cast, joke}) |> pay() |> settle()
    assert graveyard(s, first) == ["Impractical Joke"]
    card = %{Doppelgang.Card.get("Grizzly Bears") | keywords: [protection: {:colour, :R}]}
    {bear, s} = put(s, second, "Grizzly Bears")
    s = State.update_permanent(s, bear, &%{&1 | card: card})
    {show, s} = put(s, first, "Slickshot Show-Off")
    s = Doppelgang.Damage.deal(s, State.permanent(s, show), {:permanent, bear}, 1, :damage)
    assert State.permanent(s, bear).damage == 1
  end

  test "Suplex: exiled if it would die this turn, by whatever; or an artifact" do
    {s, first, second} = ready([{"Mountain", 5}])
    {sphinx, s} = put(s, second, "Vaultborn Tyrant")
    {ring, s} = put(s, second, "Sol Ring")
    {a, s} = give(s, first, "Suplex")
    {b, s} = give(s, first, "Suplex")
    s = act!(s, {:cast, a})
    s = s |> act!({:modes, [0]}) |> act!({:target, {:permanent, sphinx}}) |> pay() |> settle()
    assert State.permanent(s, sphinx).damage == 3
    s = State.destroy(s, State.permanent(s, sphinx))
    assert names(s, second, :exile) == ["Vaultborn Tyrant"]

    s =
      s
      |> act!({:cast, b})
      |> act!({:modes, [1]})
      |> act!({:target, {:permanent, ring}})
      |> pay()
      |> settle()

    assert "Sol Ring" in names(s, second, :exile)
  end

  test "Pyrite Spellbomb: 2 damage for {R}, or a card for {1}; sacrificed either way" do
    {s, first, second} = ready([{"Mountain", 2}])
    {a, s} = put(s, first, "Pyrite Spellbomb")
    {b, s} = put(s, first, "Pyrite Spellbomb")
    s = s |> activate(a, 0, [{:player, second}]) |> settle()
    assert life(s, second) == 18
    n = length(State.hand(s, first))
    s = s |> activate(b, 1) |> settle()
    assert length(State.hand(s, first)) == n + 1
    assert graveyard(s, first) == ["Pyrite Spellbomb", "Pyrite Spellbomb"]
  end

  test "Dead // Gone: Gone can't return your own creature; a stolen one goes to its owner" do
    {s, first, second} = ready([{"Mountain", 3}])
    {card, s} = give(s, first, "Dead")
    {mine, s} = put(s, first, "Grizzly Bears")
    {theirs, s} = put(s, second, "Grizzly Bears", owner: first)
    gone = act!(s, {:cast_with, card, :split})
    refute {:target, {:permanent, mine}} in options(gone)
    s = gone |> act!({:target, {:permanent, theirs}}) |> pay() |> settle()
    assert "Grizzly Bears" in hand_names(s, first)
    assert length(State.player(s, first).graveyard) == 1
  end

  test "The Sensational She-Hulk: damage dealt at once by several is one trigger with the total" do
    {s, first, second} = start()
    {jen, s} = put(s, second, "Jennifer Walters")

    s =
      State.update_permanent(
        s,
        jen,
        &%{&1 | card: Doppelgang.Card.get_any("The Sensational She-Hulk")}
      )

    {a, s} = put(s, first, "Grizzly Bears")
    {b, s} = put(s, first, "Serra Angel")
    s = s |> to_attacks() |> act!({:attack, a}) |> act!({:attack, b}) |> act!(:done)
    s = pass_until(s, &(&1.step == :declare_blockers and &1.pending != nil))
    s = s |> act!({:block, jen, a}) |> act!(:done)
    s = pass_until(s, &(&1.pending != nil or &1.stack != [] or &1.step == :end_of_combat))
    s = settle(s, pick([first]))
    assert life(s, first) == 18
  end
end
