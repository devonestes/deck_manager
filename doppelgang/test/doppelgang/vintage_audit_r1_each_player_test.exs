defmodule Doppelgang.VintageAuditR1EachPlayerTest do
  @moduledoc "Each-player effects, sacrifices and graveyards, played from their official text and rulings."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.CardsInZones

  alias Doppelgang.{Characteristics, State}

  defp table(n \\ 3) do
    {s, a, b} = start()
    {rich(main(s), a, n), a, b}
  end

  defp rich(s, p, n),
    do: Enum.reduce(~w(Plains Island Swamp Mountain Forest), s, &lands(&2, p, &1, n))

  defp size(s, id) do
    o = State.permanent(s, id)
    {Characteristics.power(s, o), Characteristics.toughness(s, o)}
  end

  defp put_all(s, p, names), do: Enum.map_reduce(names, s, &put(&2, p, &1))

  # Cast, and both pass once: resolving, with whatever it asks.
  defp resolving(s, p, name, targets \\ []) do
    {id, s} = give(s, p, name)
    s |> cast(id, targets) |> act!(:pass) |> act!(:pass)
  end

  defp play(s, p, name, targets \\ [], choose \\ &hd(&1.options)),
    do: s |> resolving(p, name, targets) |> finish(choose)

  defp controlled(s, p), do: for(o <- s.battlefield, o.controller == p, do: o.card.name)

  describe "Balance" do
    test "lands, then cards in hand, then creatures, each player choosing what to lose" do
      {s, a, b} = start()
      s = main(s)
      {_, s} = put_all(s, a, ["Plains", "Plains"])
      {_, s} = put_all(s, b, ["Island", "Island", "Swamp", "Forest", "Dryad Arbor"])
      {_, s} = put_all(s, b, ["Grizzly Bears", "Llanowar Elves"])
      {_, s} = put(s, a, "Mother of Runes")
      {_, s} = hand(s, b, ["Oust", "Ponder", "Erode"])
      {_, s} = hand(s, a, ["Oust"])
      s = resolving(s, a, "Balance")

      # The player with fewest loses nothing and isn't asked.
      assert %{player: ^b, kind: :sacrifice, options: options} = decision(s)
      assert length(options) == 5
      s = Enum.reduce(1..3, s, fn _, s -> act!(s, List.last(options(s))) end)
      # The land creature went with the lands, so three creatures became two.
      refute "Dryad Arbor" in controlled(s, b)
      assert Enum.count(controlled(s, b), &(&1 in ["Island", "Swamp", "Forest"])) == 2

      assert %{player: ^b, kind: :discard} = decision(s)
      s = finish(s)
      # Balance gone, the caster has one card left; one creature each.
      assert count(s, b, :hand) == 1
      assert Enum.count(controlled(s, b), &(&1 in ["Grizzly Bears", "Llanowar Elves"])) == 1
      assert "Mother of Runes" in controlled(s, a)
    end

    test "what is left after each part is what the next part counts" do
      {s, a, b} = start()
      s = main(s)
      {_, s} = put_all(s, a, ["Plains", "Plains"])
      {_, s} = put_all(s, b, ["Island", "Island", "Dryad Arbor"])
      {_, s} = put(s, a, "Mother of Runes")
      {_, s} = put(s, b, "Llanowar Elves")
      {_, s} = hand(s, b, ["Oust", "Ponder", "Erode"])
      {_, s} = hand(s, a, [])
      arbor = hd(mine(s, b, "Dryad Arbor")).id
      s = s |> resolving(a, "Balance") |> act!({:sacrifice, arbor}) |> finish()
      # One creature each now; nobody sacrifices one.
      assert Enum.sort(controlled(s, b)) == ["Island", "Island", "Llanowar Elves"]
      assert "Mother of Runes" in controlled(s, a)
      assert count(s, b, :hand) == 0
      assert Enum.sort(graveyard(s, b)) == ["Dryad Arbor", "Erode", "Oust", "Ponder"]
    end

    test "the caster loses too, and with nothing on one side everything goes" do
      {s, a, b} = table(2)
      {_, s} = put_all(s, a, ["Grizzly Bears", "Llanowar Elves"])
      {_, s} = hand(s, a, ["Oust", "Ponder"])
      {_, s} = hand(s, b, [])
      s = play(s, a, "Balance")
      assert controlled(s, a) == []
      assert count(s, a, :hand) == 0
    end
  end

  describe "Show and Tell" do
    test "each may put one of the four kinds; the choice isn't on the battlefield until both chose" do
      {s, a, b} = table()
      {[inst, elf, isl], s} = hand(s, a, ["Lightning Bolt", "Llanowar Elves", "Island"])
      {[citadel, walker], s} = hand(s, b, ["Bolas's Citadel", "Karn, Scion of Urza"])
      s = resolving(s, a, "Show and Tell")
      assert %{player: ^a} = decision(s)
      refute {:put, inst} in options(s)
      assert {:put, isl} in options(s) and :done in options(s)
      s = act!(s, {:put, elf})
      assert mine(s, a, "Llanowar Elves") == []
      assert %{player: ^b} = decision(s)
      refute {:put, walker} in options(s)
      s = act!(s, {:put, citadel})
      assert [_] = mine(s, a, "Llanowar Elves")
      assert [_] = mine(s, b, "Bolas's Citadel")
    end

    test "what enters at the same time can't be copied, and both players may put nothing" do
      {s, a, b} = table()
      {[image], s} = hand(s, a, ["Phantasmal Image"])
      {[bear], s} = hand(s, b, ["Grizzly Bears"])

      s =
        resolving(s, a, "Show and Tell") |> act!({:put, image}) |> act!({:put, bear}) |> finish()

      assert mine(s, a, "Grizzly Bears") == []
      assert "Phantasmal Image" in graveyard(s, a)

      s = resolving(s, a, "Show and Tell")
      s = if s.pending, do: finish(s, fn _ -> :done end), else: s
      assert graveyard(s, a) |> Enum.count(&(&1 == "Show and Tell")) == 2
    end

    test "the enters abilities of both happen, the active player's first on the stack" do
      {s, a, b} = table()
      {[atraxa], s} = hand(s, a, ["Atraxa, Grand Unifier"])
      {[archon], s} = hand(s, b, ["Archon of Cruelty"])
      s = resolving(s, a, "Show and Tell") |> act!({:put, atraxa}) |> act!({:put, archon})
      s = finish(s)
      # Archon's resolves first: Atraxa is the only creature there to sacrifice.
      assert "Atraxa, Grand Unifier" in graveyard(s, a)
      assert life(s, a) == 17 and life(s, b) == 23
    end
  end

  test "Exhume: each player puts a creature card of theirs, and must" do
    {s, a, b} = table()
    {big, s} = in_graveyard(s, a, "Archon of Cruelty")
    {_, s} = in_graveyard(s, a, "Ponder")
    {elf, s} = in_graveyard(s, b, "Llanowar Elves")
    {bear, s} = in_graveyard(s, b, "Grizzly Bears")
    s = resolving(s, a, "Exhume")

    s =
      if decision(s).player == a and s.pending do
        assert options(s) == [{:take, [big]}]
        act!(s, {:take, [big]})
      else
        s
      end

    assert decision(s).player == b
    assert Enum.sort(options(s)) == Enum.sort([{:take, [elf]}, {:take, [bear]}])
    s = s |> act!({:take, [bear]}) |> finish()
    assert [_] = mine(s, a, "Archon of Cruelty")
    # Archon's ability: the Bears are sacrificed.
    assert mine(s, b, "Grizzly Bears") == []
    assert names(s, b, :graveyard) |> Enum.sort() |> Enum.take(1) == ["Grizzly Bears"]
  end

  describe "Liliana of the Veil" do
    test "+1: both choose before either card is discarded; an empty hand is fine" do
      {s, a, b} = table()
      {_, s} = hand(s, a, ["Oust", "Ponder"])
      {_, s} = hand(s, b, ["Erode", "Plains"])
      {l, s} = put(s, a, "Liliana of the Veil", counters: %{loyalty: 3})
      s = s |> activate(l, 0) |> act!(:pass) |> act!(:pass)
      assert decision(s).player == a
      s = act!(s, hd(options(s)))
      assert decision(s).player == b
      assert graveyard(s, a) == []
      s = s |> act!(hd(options(s))) |> finish()
      assert count(s, a, :graveyard) == 1 and count(s, b, :graveyard) == 1

      {s, a, b} = table()
      {_, s} = hand(s, a, [])
      {_, s} = hand(s, b, ["Erode"])
      {l, s} = put(s, a, "Liliana of the Veil", counters: %{loyalty: 3})
      s = s |> activate(l, 0) |> finish()
      assert count(s, b, :hand) == 0
      assert State.permanent(s, l).counters.loyalty == 4
    end

    test "-2: the target player chooses which creature" do
      {s, a, b} = table()
      {[elf, bear], s} = put_all(s, b, ["Llanowar Elves", "Grizzly Bears"])
      {l, s} = put(s, a, "Liliana of the Veil", counters: %{loyalty: 3})
      s = s |> activate(l, 1, [{:player, b}]) |> act!(:pass) |> act!(:pass)
      assert %{player: ^b} = decision(s)
      s = act!(s, {:sacrifice, elf})
      refute on_battlefield?(s, elf)
      assert on_battlefield?(s, bear)
    end

    test "-6: her controller makes the piles, the player picks the one they sacrifice" do
      {s, a, b} = table()
      {[elf, bear, isl], s} = put_all(s, b, ["Llanowar Elves", "Grizzly Bears", "Island"])
      {l, s} = put(s, a, "Liliana of the Veil", counters: %{loyalty: 6})
      s = s |> activate(l, 2, [{:player, b}]) |> act!(:pass) |> act!(:pass)
      refute on_battlefield?(s, l)
      assert decision(s).player == a
      s = s |> act!({:pile, elf}) |> act!(:done)
      assert decision(s).player == b
      one = act!(s, :first)
      refute on_battlefield?(one, elf)
      assert on_battlefield?(one, bear) and on_battlefield?(one, isl)
      two = act!(s, :second)
      assert on_battlefield?(two, elf)
      refute on_battlefield?(two, bear) or on_battlefield?(two, isl)
    end
  end

  describe "Council's Judgment" do
    test "votes in turn order for permanents the caster doesn't control; a tie exiles both" do
      {s, a, b} = table()
      {elf, s} = put(s, a, "Llanowar Elves")
      {[bear, isl, ring], s} = put_all(s, b, ["Grizzly Bears", "Island", "Sol Ring"])
      s = resolving(s, a, "Council's Judgment")
      d = decision(s)
      assert d.player == a
      vote = fn d, id -> Enum.find(d.options, &(inspect(&1) =~ ~r/\b#{id}\b/)) end
      assert vote.(d, bear) && vote.(d, ring)
      refute vote.(d, isl) || vote.(d, elf)
      s = act!(s, vote.(d, bear))
      d = decision(s)
      assert d.player == b
      refute vote.(d, elf)
      tie = act!(s, vote.(d, ring))
      assert Enum.sort(names(tie, b, :exile)) == ["Grizzly Bears", "Sol Ring"]
      same = act!(s, vote.(d, bear))
      assert names(same, b, :exile) == ["Grizzly Bears"]
      assert on_battlefield?(same, ring)
    end

    test "with nothing to vote for nothing happens" do
      {s, a, b} = table()
      {_, s} = put(s, b, "Island")
      s = play(s, a, "Council's Judgment")
      assert graveyard(s, a) == ["Council's Judgment"]
      assert names(s, b, :exile) == []
    end
  end

  test "Archon of Cruelty: entering and attacking, in order, planeswalkers too" do
    {s, a, b} = table()
    {jace, s} = put(s, b, "Jace, the Mind Sculptor", counters: %{loyalty: 3})
    {elf, s} = put(s, b, "Llanowar Elves")
    {_, s} = hand(s, b, ["Oust"])
    {_, s} = in_graveyard(s, a, "Archon of Cruelty")
    before = count(s, a, :hand)
    s = resolving(s, a, "Exhume")
    s = if s.pending, do: act!(s, hd(options(s))), else: s
    s = s |> act_targets(b) |> act!(:pass) |> act!(:pass)
    assert %{player: ^b, kind: :sacrifice} = decision(s)
    assert Enum.sort(options(s)) == Enum.sort([{:sacrifice, jace}, {:sacrifice, elf}])
    s = s |> act!({:sacrifice, jace}) |> finish()
    assert count(s, b, :hand) == 0
    assert life(s, b) == 17 and life(s, a) == 23
    assert count(s, a, :hand) == before + 1
    [archon] = mine(s, a, "Archon of Cruelty")
    s = pass_until(s, at(3, :declare_attackers))
    s = s |> act!({:attack, archon.id}) |> act!(:done) |> finish()
    refute on_battlefield?(s, elf)
    assert life(s, b) == 14 and life(s, a) == 26
  end

  defp act_targets(s, p) do
    if s.pending && decision(s).kind == :target, do: act!(s, {:target, {:player, p}}), else: s
  end

  describe "Portal to Phyrexia" do
    test "cast for nine: the opponent chooses three creatures to sacrifice" do
      {s, a, b} = table()
      {ids, s} = put_all(s, b, ~w(Ornithopter Ornithopter) ++ ["Grizzly Bears", "Llanowar Elves"])
      {_, s} = put(s, a, "Mother of Runes")
      {id, s} = give(s, a, "Portal to Phyrexia")
      s = s |> cast(id)
      assert Enum.count(s.battlefield, & &1.tapped) == 9
      s = s |> act!(:pass) |> act!(:pass) |> act!(:pass) |> act!(:pass)
      assert %{player: ^b, kind: :sacrifice} = decision(s)
      keep = List.last(ids)
      s = finish(s, fn d -> Enum.find(d.options, &(&1 != {:sacrifice, keep})) end)
      assert Enum.filter(ids, &on_battlefield?(s, &1)) == [keep]
      assert [_] = mine(s, a, "Mother of Runes")
      assert life(s, b) == 20
    end

    test "with fewer than three creatures, all of them" do
      {s, a, b} = table()
      {_, s} = put_all(s, b, ["Grizzly Bears", "Llanowar Elves"])
      s = play(s, a, "Portal to Phyrexia")
      assert Enum.sort(graveyard(s, b)) == ["Grizzly Bears", "Llanowar Elves"]
    end

    test "each upkeep of its controller's, a creature card from any graveyard, a Phyrexian too" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Portal to Phyrexia")
      {mine, s} = in_graveyard(s, a, "Llanowar Elves")
      {theirs, s} = in_graveyard(s, b, "Archon of Cruelty")
      {_, s} = in_graveyard(s, b, "Sol Ring")
      s = pass_until(s, at(2, :main1))
      assert count(s, b, :graveyard) == 2
      s = pass_until(s, at(3, :upkeep))
      assert decision(s).kind == :target

      assert Enum.sort(options(s)) ==
               Enum.sort([{:target, {:card, mine}}, {:target, {:card, theirs}}])

      s = s |> act!({:target, {:card, theirs}}) |> act!(:pass) |> act!(:pass)
      assert [archon] = mine(s, a, "Archon of Cruelty")
      assert archon.owner == b
      assert Enum.sort(Characteristics.subtypes(s, archon)) == [:archon, :phyrexian]
      s = finish(s)
      assert life(s, b) == 17
      # It stays one, and dies to its owner's graveyard.
      s = pass_until(s, at(4, :main1))
      archon = State.permanent(s, archon.id)
      assert :phyrexian in Characteristics.subtypes(s, archon)
      s = State.destroy(s, archon)
      assert "Archon of Cruelty" in graveyard(s, b)
    end

    test "no creature card in a graveyard: nothing on the stack" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Portal to Phyrexia")
      s = pass_until(s, at(3, :upkeep))
      assert s.stack == [] and s.pending == nil
    end
  end

  test "Sheoldred's Edict: each mode takes only its kind" do
    {s, a, b} = table()
    {[elf, jace], s} = put_all(s, b, ["Llanowar Elves", "Jace, the Mind Sculptor"])
    s = State.update_permanent(s, jace, &%{&1 | counters: %{loyalty: 3}})
    s = put_token(s, b)
    [spirit] = mine(s, b, "Ornithopter")

    for {mode, gone} <- [{0, elf}, {1, spirit.id}, {2, jace}] do
      {id, s} = give(s, a, "Sheoldred's Edict")
      s = act!(s, {:cast, id})
      s = act!(s, Enum.at(options(s), mode)) |> pay() |> finish()
      left = Enum.filter([elf, spirit.id, jace], &on_battlefield?(s, &1))
      assert left == [elf, spirit.id, jace] -- [gone]
    end
  end

  defp put_token(s, p), do: put(s, p, "Ornithopter", token: true) |> elem(1)

  describe "Seasoned Cryomancer and Seasoned Pyromancer" do
    test "Cryomancer: as many targets as nonland cards discarded, tapped and stunned" do
      {s, a, b} = table()
      {[x, y], s} = put_all(s, b, ["Grizzly Bears", "Llanowar Elves"])
      {_, s} = library(s, a, ["Plains", "Plains", "Swamp"])
      {_, s} = hand(s, a, ["Ponder", "Oust"])

      by = fn d ->
        Enum.find(d.options, fn {:discard, id} -> card(s, a, id) in ["Ponder", "Oust"] end)
      end

      done =
        play(s, a, "Seasoned Cryomancer", [], fn d ->
          case d.kind do
            :discard ->
              by.(d) || hd(d.options)

            :target ->
              Enum.find(
                d.options,
                &(&1 in [{:target, {:permanent, x}}, {:target, {:permanent, y}}])
              ) || hd(d.options)

            _ ->
              hd(d.options)
          end
        end)

      for id <- [x, y] do
        o = State.permanent(done, id)
        assert o.tapped and o.counters[:stun] == 1
      end

      # Only lands discarded: no ability at all.
      {_, s} = hand(s, a, ["Plains", "Plains"])

      done =
        play(s, a, "Seasoned Cryomancer", [], fn d ->
          assert d.kind == :discard
          Enum.find(d.options, fn {:discard, id} -> card(s, a, id) != nil end) || hd(d.options)
        end)

      assert count(done, a, :hand) == 2
      refute State.permanent(done, x).tapped
    end

    test "their graveyard abilities exile them" do
      {s, a, _} = table()
      {c, s} = in_graveyard(s, a, "Seasoned Cryomancer")
      {p, s} = in_graveyard(s, a, "Seasoned Pyromancer")
      n = count(s, a, :hand)
      s = graveyard_ability(s, c)
      assert count(s, a, :hand) == n + 2
      s = graveyard_ability(s, p)
      assert [e, _] = mine(s, a, "Elemental 1/1") ++ mine(s, a, "Elemental")
      assert Characteristics.colours(s, e) == [:R]
      assert Enum.sort(names(s, a, :exile)) == ["Seasoned Cryomancer", "Seasoned Pyromancer"]
    end

    test "Pyromancer: an Elemental for each nonland card; draws two whatever was discarded" do
      {s, a, _} = table()
      {_, s} = hand(s, a, ["Ponder", "Plains"])
      s1 = play(s, a, "Seasoned Pyromancer")
      assert Enum.count(controlled(s1, a), &(&1 =~ "Elemental")) == 1
      assert count(s1, a, :hand) == 2
      {_, s} = hand(s, a, [])
      s2 = play(s, a, "Seasoned Pyromancer")
      assert Enum.count(controlled(s2, a), &(&1 =~ "Elemental")) == 0
      assert count(s2, a, :hand) == 2
    end
  end

  defp card(s, p, id),
    do: Enum.find_value(State.player(s, p).hand, &(&1.id == id and &1.card.name))

  defp graveyard_ability(s, id) do
    option = Enum.find(options(s), &(is_tuple(&1) and elem(&1, 0) != :cast and elem(&1, 1) == id))
    assert option
    s |> act!(option) |> pay() |> finish()
  end

  test "Occult Epiphany: a flying Spirit for each card type discarded, an artifact creature two" do
    {s, a, _} = table()
    {_, s} = library(s, a, ["Plains", "Swamp", "Ornithopter", "Ponder", "Oust"])
    {_, s} = hand(s, a, [])
    {id, s} = give(s, a, "Occult Epiphany")
    s = s |> act!({:cast, id}) |> act!({:x, 4}) |> pay() |> finish()
    # Land (twice), artifact, creature, sorcery.
    assert count(s, a, :graveyard) == 5
    spirits = for o <- s.battlefield, o.token, do: o
    assert length(spirits) == 4

    assert Enum.all?(
             spirits,
             &(Characteristics.has?(s, &1, :flying) and Characteristics.colours(s, &1) == [:W])
           )

    assert size(s, hd(spirits).id) == {1, 1}
  end

  describe "Phyrexian Dragon Engine" do
    test "unearthed: haste, a new hand if wanted, exiled at the end step" do
      {s, a, _} = table()
      {_, s} = hand(s, a, ["Ponder"])
      {e, s} = in_graveyard(s, a, "Phyrexian Dragon Engine")
      option = Enum.find(options(s), &(is_tuple(&1) and tuple_size(&1) > 1 and elem(&1, 1) == e))
      s = s |> act!(option) |> pay() |> act!(:pass) |> act!(:pass) |> act!(:pass) |> act!(:pass)
      assert s.pending
      yes = Enum.find(options(s), &(&1 in [:yes, true])) || hd(options(s))
      drawn = s |> act!(yes) |> finish()
      assert count(drawn, a, :hand) == 3
      assert "Ponder" in graveyard(drawn, a)
      no = Enum.find(options(s), &(&1 in [:no, false, :decline])) || List.last(options(s))
      kept = s |> act!(no) |> finish()
      assert names(kept, a, :hand) == ["Ponder"]
      [engine] = mine(kept, a, "Phyrexian Dragon Engine")
      assert Characteristics.has?(kept, engine, :haste)
      # Leaving another way, it's exiled too.
      assert names(State.destroy(kept, engine), a, :exile) == ["Phyrexian Dragon Engine"]
      ended = pass_until(kept, at(2, :upkeep))
      assert names(ended, a, :exile) == ["Phyrexian Dragon Engine"]
    end

    test "cast, or from another player's graveyard, it asks nothing" do
      {s, a, b} = table()
      s = play(s, a, "Phyrexian Dragon Engine")
      assert s.stack == []
      {e, s} = in_graveyard(s, b, "Phyrexian Dragon Engine")
      {id, s} = give(s, a, "Reanimate")
      s = s |> cast(id, [{:card, e}]) |> act!(:pass) |> act!(:pass)
      assert length(mine(s, a, "Phyrexian Dragon Engine")) == 2
      assert s.stack == [] and s.pending == nil
    end
  end

  test "Carnage Interpreter: hand gone, four Clues, big only while the hand is small" do
    {s, a, _} = table()
    {_, s} = hand(s, a, ["Ponder", "Oust"])
    s = play(s, a, "Carnage Interpreter")
    assert Enum.sort(graveyard(s, a)) == ["Oust", "Ponder"]
    assert length(mine(s, a, "Clue")) == 4
    [devil] = mine(s, a, "Carnage Interpreter")
    assert size(s, devil.id) == {5, 5} and Characteristics.has?(s, devil, :menace)
    {_, s} = give(s, a, "Ponder")
    assert size(s, devil.id) == {5, 5}
    {_, s} = give(s, a, "Ponder")
    assert size(s, devil.id) == {3, 3}
    refute Characteristics.has?(s, State.permanent(s, devil.id), :menace)
  end

  describe "Currency Converter" do
    test "exiles what's discarded, and turns it into a Treasure or a Rogue" do
      {s, a, _} = table()
      {_, s} = library(s, a, ["Island", "Island", "Island"])
      {_, s} = hand(s, a, ["Plains"])
      {c, s} = put(s, a, "Currency Converter")
      # Nothing exiled yet: nothing happens.
      s0 = s |> activate(c, 1) |> finish()
      assert Enum.count(s0.battlefield, & &1.token) == 0
      yes = fn d -> Enum.find(d.options, &(&1 in [:yes, true])) || hd(d.options) end
      s1 = s |> activate(c, 0) |> finish(yes)
      assert count(s1, a, :exile) == 1 and count(s1, a, :graveyard) == 0
      s1 = State.update_permanent(s1, c, &%{&1 | tapped: false})
      s1 = s1 |> activate(c, 1) |> finish(yes)
      assert length(mine(s1, a, "Treasure")) == 1
      assert count(s1, a, :graveyard) == 1 and count(s1, a, :exile) == 0

      {_, s} = library(s, a, ["Ponder"])
      {_, s} = hand(s, a, [])
      s2 = s |> activate(c, 0) |> finish(yes)
      s2 = State.update_permanent(s2, c, &%{&1 | tapped: false})
      s2 = s2 |> activate(c, 1) |> finish(yes)
      assert [rogue] = mine(s2, a, "Rogue")
      assert size(s2, rogue.id) == {2, 2} and Characteristics.colours(s2, rogue) == [:B]
      assert mine(s2, a, "Treasure") == []
    end

    test "exiling is optional, and another player's discard isn't its business" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Currency Converter")
      {_, s} = hand(s, b, ["Oust", "Oust"])
      s = play(s, a, "Hymn to Tourach", [{:player, b}])
      assert count(s, b, :graveyard) == 2
      s = lands(s, a, "Swamp", 2)
      {_, s} = hand(s, a, ["Oust", "Oust"])
      no = fn d -> Enum.find(d.options, &(&1 in [:no, false, :decline])) || hd(d.options) end
      s = play(s, a, "Hymn to Tourach", [{:player, a}], no)
      assert count(s, a, :exile) == 0 and count(s, a, :graveyard) == 4
    end
  end

  describe "Crabomination" do
    test "emerge from an artifact, less its mana value, never a creature" do
      {s, a, b} = start()
      s = main(s)
      s = lands(s, a, "Swamp", 3)
      {bear, s} = put(s, a, "Grizzly Bears")
      {id, s} = give(s, a, "Crabomination")
      refute {:cast_with, id, :emerge} in options(s)
      # {5}{B}{B} less four is {1}{B}{B}.
      {jar, s} = put(s, a, "Memory Jar")
      s = State.update_player(s, b, &%{&1 | hand: []})
      s = s |> act!({:cast_with, id, :emerge})
      s = drive_all(s, fn d -> Enum.find(d.options, &(&1 != {:sacrifice, bear})) end)
      refute on_battlefield?(s, jar)
      assert on_battlefield?(s, bear)
      assert Enum.any?(s.stack, &(&1.card.name == "Crabomination"))
    end

    test "exiles from library, graveyard and hand; one spell of them for free" do
      {s, a, b} = table()
      {_, s} = library(s, b, ["Plains", "Swamp"])
      {_, s} = in_graveyard(s, b, "Grizzly Bears")
      {_, s} = hand(s, b, ["Night's Whisper"])
      s = resolving(s, a, "Crabomination")
      s = s |> act_targets(b) |> act!(:pass) |> act!(:pass)
      assert Enum.sort(names(s, b, :exile)) == ["Grizzly Bears", "Night's Whisper", "Plains"]
      assert %{player: ^a, kind: :cast_among} = decision(s)
      # Two spells and nothing: not the land.
      assert length(options(s)) == 3 and :done in options(s)
      nothing = s |> act!(:done) |> finish()
      assert count(nothing, b, :exile) == 3
      bear = Enum.find(State.player(s, b).exile, &(&1.card.name == "Grizzly Bears"))
      s = act!(s, Enum.find(options(s), &(inspect(&1) =~ "#{bear.id}")))
      s = finish(s)
      assert [%{owner: ^b}] = mine(s, a, "Grizzly Bears")
      assert Enum.sort(names(s, b, :exile)) == ["Night's Whisper", "Plains"]
    end
  end

  defp drive_all(s, choose) do
    cond do
      s.pending == nil -> s
      decision(s).kind == :pay -> s |> pay() |> drive_all(choose)
      true -> s |> act!(choose.(decision(s))) |> drive_all(choose)
    end
  end
end
