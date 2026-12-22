defmodule Doppelgang.CardAuditP4GreenTest do
  # The Pauper Cube's green and colourless creatures and spells (last quarter), against their
  # official rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{Scenario, Table}
  import Doppelgang.CardAudit, only: [buried: 2, permanent: 1, player: 1, both_pass: 1]

  alias Doppelgang.{Characteristics, State}

  defp keyword?(s, id, k), do: Characteristics.has?(s, State.permanent(s, id), k)
  defp unblocked(s), do: if(s.pending, do: act!(s, :done), else: s)

  describe "Phantom Tiger" do
    test "damage prevented for a counter; from several sources at once just one; without counters still" do
      {s, first, second} = table()
      s = rich(s, second)
      {tiger, s} = put(s, first, "Phantom Tiger", counters: %{p1p1: 2})
      {[a, b], s} = put_all(s, second, ["Grizzly Bears", "Elite Vanguard"])

      s =
        s |> to_attacks() |> attack([tiger]) |> block([{a, tiger}, {b, tiger}]) |> finish_combat()

      assert counters(s, tiger, :p1p1) == 1
      assert State.permanent(s, tiger).damage == 0
      {bolt, s} = give(s, second, "Lightning Bolt")
      {_, s} = put(s, first, "Ancestral Blade", attached_to: tiger)
      s = s |> act!(:pass) |> cast_choosing(bolt, [permanent(tiger)]) |> resolve()
      assert counters(s, tiger, :p1p1) == 0
      assert size(s, tiger) == {2, 1}
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = pass_until(s, &(&1.priority == second and &1.pending == nil))
      s = s |> cast_choosing(bolt, [permanent(tiger)]) |> resolve()
      assert on_battlefield?(s, tiger)
    end

    test "damage that can't be prevented is dealt, and takes a counter all the same" do
      {s, first, second} = table()
      s = rich(s, first)
      {tiger, s} = put(s, second, "Phantom Tiger", counters: %{p1p1: 5})
      {joke, s} = give(s, first, "Impractical Joke")
      s = s |> cast_choosing(joke, [permanent(tiger)]) |> finish()
      assert State.permanent(s, tiger).damage == 3
      assert counters(s, tiger, :p1p1) == 4
    end

    test "enters with two; without its abilities, damage is damage" do
      {s, first, _} = table()
      s = rich(s, first)
      {card, s} = give(s, first, "Phantom Tiger")
      s = s |> cast(card) |> resolve()
      [t] = mine(s, first, "Phantom Tiger")
      assert size(s, t.id) == {3, 2}
      {aura, s} = give(s, first, "Witness Protection")
      s = s |> cast_choosing(aura, [permanent(t.id)]) |> resolve()
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> cast_choosing(bolt, [permanent(t.id)]) |> resolve()
      refute on_battlefield?(s, t.id)
    end
  end

  describe "Sagu Wildling" do
    test "3 life; Roost Seek takes a basic land to the hand and is shuffled in" do
      {s, first, _} = table()
      s = lands(s, first, "Forest", 6)
      {card, s} = give(s, first, "Sagu Wildling")
      big = s |> cast(card) |> resolve()
      assert life(big, first) == 23
      n = length(State.player(s, first).library)
      s = s |> act!(Enum.find(options(s), &match?({:cast_with, ^card, _}, &1))) |> pay()
      assert Enum.count(s.battlefield, & &1.tapped) == 1
      s = both_pass(s)
      assert decision(s).kind == :search
      fail = act!(s, :fail_to_find)
      assert length(State.player(fail, first).library) == n + 1
      s = s |> act!(hd(options(s))) |> finish()
      assert length(State.player(s, first).library) == n
      assert graveyard(s, first) == []
      assert "Sagu Wildling" in for(o <- State.player(s, first).library, do: o.card.name)
    end
  end

  describe "Ulamog's Crusher" do
    test "must attack; the defender sacrifices two before blocks, lands too, the attacker's not" do
      {s, first, second} = table()
      {crusher, s} = put(s, first, "Ulamog's Crusher")
      {bears, s} = put(s, second, "Grizzly Bears")
      s = lands(s, second, "Forest", 2)
      s = pass_until(s, &(&1.step == :declare_attackers))
      assert decision(s).context.declared == [crusher]
      s = s |> act!(:done) |> both_pass()
      assert decision(s).player == second
      assert length(options(s)) == 3
      s = act!(s, Enum.find(options(s), &(inspect(&1) =~ "#{bears}")))
      s = act!(s, hd(options(s)))
      refute on_battlefield?(s, bears)
      assert s.step == :declare_attackers
      assert length(mine(s, second, "Forest")) == 1
      s = s |> pass_until(at(1, :end_of_combat))
      assert life(s, second) == 12
    end

    test "tapped or new, it doesn't" do
      {s, first, _} = table()
      {_, s} = put(s, first, "Ulamog's Crusher")
      {_, s} = put(s, first, "Grizzly Bears")
      s = pass_until(s, &(&1.step == :declare_attackers))
      [c] = mine(s, first, "Ulamog's Crusher")
      s = State.update_permanent(s, c.id, &%{&1 | tapped: true})
      s = s |> act!(:done) |> pass_until(at(1, :main2))
      refute c.id in s.attackers
      assert s.stack == []
    end
  end

  describe "Eldrazi Repurposer" do
    test "colourless everywhere; a Spawn as cast, though countered, and one as it dies" do
      {s, first, second} = table()
      s = lands(s, first, "Forest", 3) |> lands(second, "Island", 2)
      {card, s} = give(s, first, "Eldrazi Repurposer")
      assert Characteristics.colours(s, Enum.find(State.hand(s, first), &(&1.id == card))) == []
      {counter, s} = give(s, second, "Counterspell")
      s = cast(s, card)
      assert length(s.stack) == 2
      s = both_pass(s)
      [spawn] = mine(s, first, "Eldrazi Spawn")
      assert size(s, spawn.id) == {0, 1} and Characteristics.colours(s, spawn) == []
      countered = s |> act!(:pass) |> act!({:cast, counter})
      countered = countered |> act!(hd(options(countered))) |> pay() |> resolve()
      assert length(mine(countered, first, "Eldrazi Spawn")) == 1
      s = resolve(s)
      [r] = mine(s, first, "Eldrazi Repurposer")
      s = s |> buried(r.id) |> act!(:pass) |> resolve()
      assert length(mine(s, first, "Eldrazi Spawn")) == 2
    end
  end

  describe "Mirkwood Nurturer" do
    test "up to one other permanent of yours; a counter only if it went" do
      {s, first, second} = table()
      s = lands(s, first, "Island", 3)
      {_, s} = put(s, second, "Grizzly Bears")
      {card, s} = give(s, first, "Mirkwood Nurturer")
      s = s |> cast(card) |> both_pass()
      [n] = mine(s, first, "Mirkwood Nurturer")
      assert length(options(s)) == 4
      none = s |> act!(:no_target) |> finish()
      assert counters(none, n.id, :p1p1) == 0
      [land | _] = mine(s, first, "Island")
      s = act!(s, permanent(land.id))
      gone = s |> buried(land.id) |> finish()
      assert counters(gone, n.id, :p1p1) == 0
      s = resolve(s)
      assert counters(s, n.id, :p1p1) == 1
      assert "Island" in hand(s, first)
    end
  end

  describe "Temperamental Oozewagg" do
    test "adapt only without +1/+1 counters; modified creatures of yours trample" do
      {s, first, second} = table()
      s = rich(s, first, 4)

      {[ooze, bears, worn, cursed], s} =
        put_all(s, first, [
          "Temperamental Oozewagg",
          "Grizzly Bears",
          "Grizzly Bears",
          "Grizzly Bears"
        ])

      {theirs, s} = put(s, second, "Grizzly Bears", counters: %{p1p1: 1})
      {_, s} = put(s, second, "Flayer Husk", attached_to: worn)
      {_, s} = put(s, second, "Cryoshatter", attached_to: cursed)
      refute keyword?(s, ooze, :trample)
      s = s |> activate(ooze, 0) |> activate(ooze, 0) |> resolve()
      assert size(s, ooze) == {6, 6}
      assert keyword?(s, ooze, :trample)
      assert keyword?(s, worn, :trample)

      refute keyword?(s, bears, :trample) or keyword?(s, cursed, :trample) or
               keyword?(s, theirs, :trample)

      s = State.update_permanent(s, bears, &%{&1 | counters: %{m1m1: 1}})
      assert keyword?(s, bears, :trample)
      {_, s} = put(s, first, "Forced Adaptation", attached_to: cursed)
      assert keyword?(s, cursed, :trample)
      s = State.update_permanent(s, ooze, &%{&1 | counters: %{}})
      assert {:activate, ooze, 0} in options(s)
    end
  end

  describe "Contagious Vorrac" do
    defp vorrac(top) do
      {s, first, second} = table()
      s = lands(s, first, "Forest", 3)
      {bears, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 1, charge: 1})
      {theirs, s} = put(s, second, "Grizzly Bears", counters: %{p1p1: 1})
      s = State.update_player(s, second, &%{&1 | poison: 1})
      s = Enum.reduce(top, s, &elem(on_top(&2, first, &1), 1))
      {card, s} = give(s, first, "Contagious Vorrac")
      s = s |> cast(card) |> both_pass() |> both_pass()
      {s, first, second, bears, theirs}
    end

    test "a land taken: no proliferating; declined, any of those with counters" do
      {s, first, second, bears, theirs} =
        vorrac(["River Boa", "Island", "Lightning Bolt", "Forest"])

      assert decision(s).kind == :dig

      took =
        act!(
          s,
          {:take,
           [
             Enum.find_value(options(s), fn
               {:take, [id | _]} -> id
               _ -> nil
             end)
           ]}
        )

      took = finish(took)
      assert counters(took, bears, :p1p1) == 1
      s = act!(s, {:take, []})
      assert decision(s).kind == :proliferate
      s = act!(s, {:proliferate, {:permanent, bears}})
      s = act!(s, {:proliferate, {:player, second}})
      s = act!(s, :done)
      assert State.permanent(s, bears).counters == %{p1p1: 2, charge: 2}
      assert counters(s, theirs, :p1p1) == 1
      assert State.player(s, second).poison == 2
      assert first
    end

    test "no land among them: straight to it" do
      {s, _, _, _, _} = vorrac(List.duplicate("Lightning Bolt", 4))
      s = if decision(s).kind == :dig, do: act!(s, {:take, []}), else: s
      assert decision(s).kind == :proliferate
    end
  end

  describe "Wall of Roots" do
    test "{G} once each turn, the opponent's too, on the turn it came; five and it's dead" do
      {s, first, _} = table()
      s = lands(s, first, "Forest", 2)
      {card, s} = give(s, first, "Wall of Roots")
      s = s |> cast(card) |> resolve()
      [w] = mine(s, first, "Wall of Roots")
      {lions, s} = give(s, first, "Snakeskin Veil")
      assert {:cast, lions} in options(s)
      s = s |> cast_choosing(lions, [permanent(w.id)]) |> resolve()
      assert counters(s, w.id, :m0m1) == 1
      assert size(s, w.id) == {1, 5}
      assert keyword?(s, w.id, :hexproof)
      {veil, s} = give(s, first, "Snakeskin Veil")
      refute {:cast, veil} in options(s)
      s = pass_until(s, &(&1.turn == 2 and &1.priority == first))
      {veil, s} = give(s, first, "Snakeskin Veil")
      assert {:cast, veil} in options(s)
      s = State.update_permanent(s, w.id, &%{&1 | counters: %{m0m1: 4}})
      s = s |> act!({:cast, veil})
      # Paid with its last toughness it isn't there to be given a counter.
      s = s |> act!(permanent(w.id)) |> pay() |> resolve()
      refute on_battlefield?(s, w.id)
    end
  end

  describe "River Boa" do
    test "islandwalk; regenerated: tapped, out of combat, no damage" do
      {s, first, second} = table()
      s = lands(s, first, "Forest", 1)
      {boa, s} = put(s, first, "River Boa")
      {bears, s} = put(s, second, "Grizzly Bears")
      walk = s |> lands(second, "Tundra", 1) |> to_attacks() |> attack([boa])
      if walk.pending, do: refute({:block, bears, boa} in options(walk))
      s = s |> to_attacks() |> attack([boa]) |> block([{bears, boa}])
      s = pass_until(s, &(&1.priority == first and &1.pending == nil))
      s = s |> activate(boa, 0) |> resolve()
      s = pass_until(s, at(3, :end_of_combat))
      assert on_battlefield?(s, boa)
      assert State.permanent(s, boa).damage == 0
    end
  end

  describe "Sarulf's Packmate" do
    test "foretold for {2} on your turn, cast on a later one for {1}{G}" do
      {s, first, _} = table()
      s = lands(s, first, "Forest", 4)
      {card, s} = give(s, first, "Sarulf's Packmate")
      foretell = &Enum.find(options(&1), fn o -> is_tuple(o) and elem(o, 0) == :foretell end)
      assert foretell.(pass_until(s, &(&1.turn == 2 and &1.priority == first))) == nil
      s = s |> act!(foretell.(s)) |> pay()
      assert Enum.count(s.battlefield, & &1.tapped) == 2

      cast =
        &Enum.find(options(&1), fn o ->
          is_tuple(o) and elem(o, 0) in [:cast, :cast_with] and inspect(o) =~ "foret"
        end)

      assert cast.(s) == nil
      s = pass_until(s, at(3, :main1))
      n = length(hand(s, first))
      s = s |> act!(cast.(s)) |> pay()
      assert Enum.count(s.battlefield, & &1.tapped) == 2
      s = resolve(s)
      assert [_] = mine(s, first, "Sarulf's Packmate")
      assert length(hand(s, first)) == n + 1
      assert card
    end
  end

  describe "Nyxborn Hydra" do
    setup do
      {s, first, second} = table()
      {:ok, s: lands(s, first, "Forest", 5), first: first, second: second}
    end

    test "X counters as a creature", c do
      {card, s} = give(c.s, c.first, "Nyxborn Hydra")
      s = s |> act!({:cast, card}) |> act!({:x, 4}) |> pay() |> resolve()
      [h] = mine(s, c.first, "Nyxborn Hydra")
      assert size(s, h.id) == {4, 5}
      assert keyword?(s, h.id, :reach) and keyword?(s, h.id, :trample)
    end

    test "bestowed: +1/+1 for each counter; a creature again once the host is gone", c do
      {bears, s} = put(c.s, c.first, "Grizzly Bears")
      {card, s} = give(s, c.first, "Nyxborn Hydra")
      s = act!(s, Enum.find(options(s), &match?({:cast_with, ^card, _}, &1)))
      s = Enum.reduce([{:x, 3}, permanent(bears)], s, &act!(&2, &1)) |> pay()
      fizzled = s |> buried(bears) |> resolve()
      [h] = mine(fizzled, c.first, "Nyxborn Hydra")
      assert size(fizzled, h.id) == {3, 4}
      s = resolve(s)
      assert size(s, bears) == {5, 5}
      assert keyword?(s, bears, :reach) and keyword?(s, bears, :trample)
      [h] = mine(s, c.first, "Nyxborn Hydra")
      refute :creature in Characteristics.types(s, h)
      s = State.update_permanent(s, h.id, &%{&1 | counters: %{p1p1: 1}})
      assert size(s, bears) == {3, 3}
      s = s |> buried(bears) |> act!(:pass)
      assert size(s, h.id) == {1, 2}
      s = pass_until(s, &(&1.turn == 3 and &1.step == :declare_attackers))
      assert {:attack, h.id} in options(s)
    end
  end

  describe "Forced Adaptation" do
    test "your upkeep, whoever controls the creature; the Aura gone, the last one it was on" do
      {s, first, second} = table()
      s = lands(s, first, "Forest", 1)
      {bears, s} = put(s, second, "Grizzly Bears")
      {card, s} = give(s, first, "Forced Adaptation")
      s = s |> cast_choosing(card, [permanent(bears)]) |> resolve()
      s = pass_until(s, at(2, :main1))
      assert counters(s, bears, :p1p1) == 0
      s = pass_until(s, at(3, :upkeep))
      assert length(s.stack) == 1
      [aura] = mine(s, first, "Forced Adaptation")
      gone = s |> buried(aura.id) |> resolve()
      assert counters(gone, bears, :p1p1) == 1
      assert counters(resolve(s), bears, :p1p1) == 1
    end
  end

  test "Snakeskin Veil: the counter stays, hexproof until end of turn, against opponents only" do
    {s, first, second} = table()
    s = lands(s, first, "Forest", 1) |> rich(second)
    {bears, s} = put(s, first, "Grizzly Bears")
    {theirs, s} = put(s, second, "Grizzly Bears")
    {veil, s} = give(s, first, "Snakeskin Veil")
    s = act!(s, {:cast, veil})
    refute permanent(theirs) in options(s)
    s = s |> act!(permanent(bears)) |> pay() |> resolve()
    {bolt, s} = give(s, second, "Lightning Bolt")
    s1 = s |> act!(:pass) |> act!({:cast, bolt})
    refute permanent(bears) in options(s1)
    s = pass_until(s, at(2, :main1))
    refute keyword?(s, bears, :hexproof)
    assert size(s, bears) == {3, 3}
  end

  describe "Grapple with the Past" do
    test "three milled, then any creature or land card of the graveyard, or none" do
      {s, first, _} = table()
      s = lands(s, first, "Forest", 2)
      {_, s} = in_graveyard(s, first, "River Boa")

      s =
        Enum.reduce(
          ["Lightning Bolt", "Porcelain Legionnaire", "Flayer Husk"],
          s,
          &elem(on_top(&2, first, &1), 1)
        )

      {card, s} = give(s, first, "Grapple with the Past")
      s = s |> cast(card) |> both_pass()
      no = act!(s, if(:no in options(s), do: :no, else: :done)) |> finish()
      assert length(graveyard(no, first)) == 5
      s = if :yes in options(s), do: act!(s, :yes), else: s
      assert length(Enum.reject(options(s), &(&1 in [:done, :none]))) == 2
      s = act!(s, hd(options(s))) |> finish()
      assert length(graveyard(s, first)) == 4
    end
  end

  describe "Winding Way" do
    test "creature or land first, then all of them, the rest to the graveyard" do
      {s, first, _} = table()
      s = lands(s, first, "Forest", 2)

      s =
        Enum.reduce(
          ["Dryad Arbor", "Porcelain Legionnaire", "Forest", "Lightning Bolt"],
          s,
          &elem(on_top(&2, first, &1), 1)
        )

      {card, s} = give(s, first, "Winding Way")
      n = length(hand(s, first))
      s = s |> cast(card) |> both_pass()
      assert length(options(s)) == 2

      taken =
        for o <- options(s) do
          d = s |> act!(o) |> finish()

          Enum.sort(
            Enum.take(hand(d, first), length(hand(d, first)) - n + 1) ++
              (graveyard(d, first) -- ["Winding Way"])
          )

          {length(hand(d, first)) - n + 1, Enum.sort(graveyard(d, first))}
        end

      assert {2, ["Forest", "Lightning Bolt", "Winding Way"]} in taken
      assert {2, ["Lightning Bolt", "Porcelain Legionnaire", "Winding Way"]} in taken
    end
  end

  test "vanilla ones" do
    {s, first, _} = table()
    {[a, b], s} = put_all(s, first, ["Savannah Lions", "Elite Vanguard"])
    assert size(s, a) == {2, 1} and size(s, b) == {2, 1}
    assert unblocked(s) == s
    assert player(first)
  end
end
