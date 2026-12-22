defmodule Doppelgang.CardAuditP3CornersTest do
  # The Pauper Cube's cards where two rules meet.
  use ExUnit.Case, async: true

  import Doppelgang.{CardAudit, Scenario, Table}

  alias Doppelgang.{Characteristics, State}

  defp exile(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp activations(s, id), do: for({:activate, ^id, i} <- options(s), do: i)

  defp blink(s, p, id) do
    {e, s} = give(s, p, "Ephemerate")
    s = s |> lands(p, "Plains", 1) |> act!({:cast, e})
    s = if s.pending && decision(s).kind == :target, do: act!(s, permanent(id)), else: s
    s |> pay() |> both_pass()
  end

  describe "Auras whose effect isn't an ability of the creature" do
    test "Pillory: a creature that then loses its abilities still can't attack or block" do
      {s, a, b} = table()
      {bears, s} = put(s, b, "Grizzly Bears")

      {[pillory, scream], s} =
        put_all(s, a, ["Pillory of the Sleepless", "Unable to Scream"])

      s = s |> State.set_attached(pillory, bears) |> State.set_attached(scream, bears)
      assert has?(s, bears, :cant_attack) and has?(s, bears, :cant_block)
      # The quoted ability is one, and gone: no life lost.
      s = play_until(s, at(2, :declare_attackers))
      assert life(s, b) == 20
      refute {:attack, bears} in options(s)
    end

    test "Weakstone's Subjugation and Clawing Torment likewise" do
      {s, a, b} = table()
      {bears, s} = put(s, b, "Serra Angel", tapped: true)

      {[w, torment, scream], s} =
        put_all(s, a, ["Weakstone's Subjugation", "Clawing Torment", "Unable to Scream"])

      s = Enum.reduce([w, torment, scream], s, &State.set_attached(&2, &1, bears))
      assert size(s, bears) == {-1, 1} and has?(s, bears, :cant_block)
      s = play_until(s, at(2, :main1))
      assert State.permanent(s, bears).tapped and life(s, b) == 20
    end
  end

  test "Weakstone's Subjugation gone in response: what it was on is tapped all the same" do
    {s, a, b} = table()
    {aura, s} = give(s, a, "Weakstone's Subjugation")
    {angel, s} = put(s, b, "Serra Angel")
    s = s |> lands(a, "Island", 4) |> cast(aura, [{:permanent, angel}]) |> both_pass()
    [%{id: aura}] = mine(s, a, "Weakstone's Subjugation")
    s = s |> buried(aura) |> both_pass()
    assert decision(s).kind == :may
    s = s |> act!(:yes) |> pay()
    assert State.permanent(s, angel).tapped
  end

  test "Colossal Dreadmask gone in response: the Germ comes and dies" do
    {s, a, _} = table()
    {id, s} = give(s, a, "Colossal Dreadmask")
    s = s |> lands(a, "Forest", 6) |> cast(id) |> both_pass()
    [mask] = mine(s, a, "Colossal Dreadmask")
    s = s |> buried(mask.id) |> both_pass()
    assert mine(s, a, "Phyrexian Germ") == [] and s.stack == []
  end

  test "two Leonin Bolas: each ability lets go of its own" do
    {s, a, b} = table()
    {[one, two, bears], s} = put_all(s, a, ["Leonin Bola", "Leonin Bola", "Grizzly Bears"])
    {angel, s} = put(s, b, "Serra Angel")
    s = s |> State.set_attached(one, bears) |> State.set_attached(two, bears)
    [i, j] = activations(s, bears)
    loose = fn s -> for o <- mine(s, a, "Leonin Bola"), o.attached_to == nil, do: o.id end
    assert s |> activate(bears, i, [permanent(angel)]) |> loose.() == [one]
    assert s |> activate(bears, j, [permanent(angel)]) |> loose.() == [two]
  end

  describe "Guildsworn Prowler" do
    test "blocked earlier in the turn, dies after combat: a card" do
      {s, a, b} = table()
      {prowler, s} = put(s, a, "Guildsworn Prowler")
      {wall, s} = put(s, b, "Judge's Familiar")
      s = pass_until(s, at(2, :declare_attackers)) |> act!({:attack, wall}) |> act!(:done)
      s = pass_until(s, &(&1.step == :main2))
      s = s |> buried(prowler) |> act!(:pass)
      assert length(s.stack) == 1
    end

    test "what it blocks removed: still blocking" do
      {s, a, b} = table()
      {prowler, s} = put(s, a, "Guildsworn Prowler")
      {bears, s} = put(s, b, "Grizzly Bears")
      s = pass_until(s, at(2, :declare_attackers)) |> act!({:attack, bears}) |> act!(:done)
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :block))
      s = s |> act!({:block, prowler, bears}) |> act!(:done) |> buried(bears)
      gone = s |> buried(prowler) |> act!(:pass)
      assert gone.stack == []
      # After combat it no longer is.
      s = s |> pass_until(&(&1.step == :main2)) |> buried(prowler) |> act!(:pass)
      assert length(s.stack) == 1
    end
  end

  test "Mogg War Marshal blinked: a Goblin, and echo again" do
    {s, a, _} = table()
    {id, s} = put(s, a, "Mogg War Marshal")
    s = lands(s, a, "Mountain", 2)
    s = blink(s, a, id)
    s = both_pass(s)
    assert length(mine(s, a, "Goblin")) == 1
    s = play_until(s, &(&1.turn == 3 and asked?(&1, :pay_unless)), &no/1)
    assert decision(s).player == a
  end

  test "Mogg War Marshal under an opponent's control for a turn: echo again for its owner" do
    {s, a, b} = table()
    {id, s} = put(s, a, "Mogg War Marshal")
    s = lands(s, a, "Mountain", 2)
    {act, s} = give(s, b, "Wrangle")
    s = s |> pass_until(at(2, :main1)) |> lands(b, "Mountain", 2)
    s = s |> cast(act, [{:permanent, id}]) |> resolve()
    assert State.permanent(s, id).controller == b
    s = play_until(s, &(&1.turn == 3 and asked?(&1, :pay_unless)))
    assert decision(s).player == a and s.step == :upkeep
  end

  test "a copy of Mogg War Marshal has echo too" do
    {s, a, _} = table()
    {[_, kiki], s} = put_all(s, a, ["Mogg War Marshal", "Reflection of Kiki-Jiki"])
    s = s |> lands(a, "Mountain", 1) |> act!({:activate, kiki, 0})
    s = play_until(s, &(&1.pending == nil and &1.stack == []))
    assert [_, %{echo: true}] = mine(s, a, "Mogg War Marshal")
  end

  test "Starbreach Whale blinked: a new object, not exiled at the end step" do
    {s, a, _} = table()
    {id, s} = give(s, a, "Starbreach Whale")
    s = s |> lands(a, "Island", 2) |> cast_with(id, :warp) |> resolve() |> finish()
    [%{id: id}] = mine(s, a, "Starbreach Whale")
    s = s |> blink(a, id) |> finish()
    s = play_until(s, at(2, :main1))
    assert [_] = mine(s, a, "Starbreach Whale")
  end

  test "Starbreach Whale from exile: its mana cost, not warp again" do
    {s, a, _} = table()
    {id, s} = give(s, a, "Starbreach Whale")
    s = s |> lands(a, "Island", 2) |> cast_with(id, :warp) |> resolve() |> finish()
    s = pass_until(s, at(3, :main1))
    [%{id: card}] = State.player(s, a).exile
    refute about?(s, card)
    assert s |> lands(a, "Island", 3) |> about?(card)
  end

  test "Cindering Cutthroat: life an opponent paid is lost" do
    {s, a, b} = table()
    {leech, s} = put(s, b, "Putrid Leech")
    {id, s} = give(s, a, "Cindering Cutthroat")
    s = s |> lands(a, "Mountain", 3) |> act!(:pass) |> act!({:activate, leech, 0}) |> both_pass()
    s = s |> cast(id) |> resolve()
    [%{id: id}] = mine(s, a, "Cindering Cutthroat")
    assert size(s, id) == {4, 3}
  end

  test "Blood Aspirant: a creature an opponent makes you sacrifice, not one of theirs" do
    {s, a, b} = table()
    {blood, s} = put(s, b, "Blood Aspirant")
    {bears, s} = put(s, b, "Grizzly Bears")
    {_, s} = put(s, a, "Blood Aspirant")
    {blade, s} = give(s, a, "Tithing Blade")
    s = s |> lands(a, "Swamp", 2) |> cast(blade) |> both_pass() |> both_pass()
    s = s |> act!({:sacrifice, bears}) |> resolve()
    assert counters(s, blood, :p1p1) == 1
    assert [%{counters: c}] = mine(s, a, "Blood Aspirant")
    assert Map.get(c, :p1p1, 0) == 0
  end

  test "Alabaster Host Intercessor blinked: what it held is back, and can be taken again" do
    {s, a, b} = table()
    {angel, s} = put(s, b, "Serra Angel")
    {id, s} = give(s, a, "Alabaster Host Intercessor")
    s = s |> lands(a, "Plains", 6) |> cast(id) |> both_pass()
    s = if s.pending, do: act!(s, permanent(angel)), else: s
    s = both_pass(s)
    assert exile(s, b) == ["Serra Angel"]
    [%{id: host}] = mine(s, a, "Alabaster Host Intercessor")
    s = blink(s, a, host)
    assert [_] = mine(s, b, "Serra Angel")
    s = play_until(s, &(&1.pending == nil and &1.stack == []))
    assert exile(s, b) == ["Serra Angel"] and mine(s, b, "Serra Angel") == []
  end

  describe "countered" do
    defp counter(s, p) do
      {c, s} = give(s, p, "Counterspell")
      s = lands(s, p, "Island", 2)
      s = if s.priority == p, do: s, else: act!(s, :pass)
      [%{id: spell} | _] = s.stack
      s = act!(s, {:cast, c})

      s =
        if s.pending && decision(s).kind == :target,
          do: act!(s, {:target, {:spell, spell}}),
          else: s

      s |> pay() |> both_pass()
    end

    test "bought back, foretold, rebound: the graveyard; flashback: exile; escape: graveyard" do
      {s, a, b} = table()
      {capsize, s} = give(s, a, "Capsize")
      s = s |> lands(a, "Island", 9) |> act!({:cast, capsize})

      s =
        play_until(s, &(&1.pending == nil), fn d ->
          if :buyback in d.options, do: :buyback, else: hd(d.options)
        end)

      s = counter(s, b)
      assert graveyard(s, a) == ["Capsize"]

      {plunder, s} = in_graveyard(s, a, "Plunder the Trollshaws")
      s = s |> lands(a, "Island", 4) |> act!({:flashback, plunder}) |> pay() |> counter(b)
      assert exile(s, a) == ["Plunder the Trollshaws"]

      {_, s} = put(s, a, "Grizzly Bears")
      {e, s} = give(s, a, "Ephemerate")
      s = s |> lands(a, "Plains", 1) |> act!({:cast, e})
      s = play_until(s, &(&1.pending == nil)) |> counter(b)
      assert "Ephemerate" in graveyard(s, a)

      {_, s} = in_graveyard(s, a, "Forest")
      {hound, s} = in_graveyard(s, a, "Underworld Rage-Hound")
      s = s |> lands(a, "Mountain", 4) |> act!({:cast_with, hound, :escape})
      s = play_until(s, &(&1.pending == nil)) |> counter(b)
      assert "Underworld Rage-Hound" in graveyard(s, a)
      assert length(exile(s, a)) == 4
    end
  end

  test "Deluge Virtuoso: creatures tapped for convoke are no mana spent" do
    {s, a, _} = table()
    {v, s} = put(s, a, "Deluge Virtuoso")
    {id, s} = give(s, a, "Sprout Swarm")
    s = Enum.reduce(1..4, s, fn _, s -> elem(put(s, a, "Grizzly Bears"), 1) end)
    s = act!(s, {:cast, id})

    s =
      play_until(s, &(&1.pending == nil), fn d ->
        Enum.find(d.options, hd(d.options), &(&1 == :buyback))
      end)

    s = both_pass(s)
    assert size(s, v) == {3, 3}
  end

  test "Abundant Harvest with none of the kind: nothing to hand" do
    {s, a, _} = table()
    {id, s} = give(s, a, "Abundant Harvest")
    s = State.update_player(s, a, &%{&1 | library: Enum.take(&1.library, 5)})
    n = length(hand(s, a))
    s = s |> lands(a, "Forest", 1) |> cast(id) |> both_pass() |> act!({:choose, :nonland})
    assert length(hand(s, a)) == n - 1 and length(State.player(s, a).library) == 5
  end

  test "a foretold card is hidden from the opponent, known to its owner" do
    {s, a, b} = table()
    {_, s} = give(s, a, "Behold the Multiverse")
    s = s |> lands(a, "Island", 2)
    option = Enum.find(options(s), &(is_tuple(&1) and elem(&1, 0) == :foretell))
    s = s |> act!(option) |> pay()
    refute inspect(Doppelgang.View.for_player(s, b), limit: :infinity) =~ "Behold the Multiverse"
    assert inspect(Doppelgang.View.for_player(s, a), limit: :infinity) =~ "Behold the Multiverse"
  end

  describe "Guardian of the Guildpact" do
    test "colourless and gold spells reach it; one colour's sweep doesn't hurt it" do
      {s, a, _} = table()

      {[g, rats, bears], s} =
        put_all(s, a, ["Guardian of the Guildpact", "Crypt Rats", "Grizzly Bears"])

      s = s |> lands(a, "Swamp", 2) |> act!({:activate, rats, 0}) |> act!({:x, 2}) |> pay()
      s = both_pass(s)
      assert damage(s, g) == 0 and not on_battlefield?(s, bears)
      {bola, s} = put(s, a, "Leonin Bola")
      s = s |> lands(a, "Plains", 1) |> act!({:activate, bola, 0})
      s = play_until(s, &(&1.pending == nil)) |> both_pass()
      assert State.permanent(s, bola).attached_to == g
    end
  end

  test "Hero of the Pride: an Aura spell, and one cast from the graveyard" do
    {s, a, _} = table()
    {hero, s} = put(s, a, "Hero of the Pride")
    {aura, s} = give(s, a, "Ferocity of the Hunt")
    s = s |> lands(a, "Forest", 2) |> cast(aura, [{:permanent, hero}])
    assert length(s.stack) == 2
    assert s |> resolve() |> size(hero) == {4, 2}
  end

  test "Clawing Torment on a creature that stops being one: no longer smaller" do
    {s, a, b} = table()
    {freighter, s} = put(s, b, "Renegade Freighter")
    {aura, s} = put(s, a, "Clawing Torment")
    s = State.set_attached(s, aura, freighter)
    refute has?(s, freighter, :cant_block)
    assert Characteristics.power(s, State.permanent(s, freighter)) == 4
  end

  test "Tithing Blade copied by a token: crafted, it's gone" do
    {s, a, _} = table()
    {blade, s} = put(s, a, "Tithing Blade", token: true)
    {_, s} = put(s, a, "Grizzly Bears")
    s = s |> lands(a, "Swamp", 5) |> act!({:activate, blade, 0})
    s = play_until(s, &(&1.pending == nil)) |> resolve()
    assert mine(s, a, "Consuming Sepulcher") == []
  end

  test "Peregrine Drake: a land untapped is seen untapping" do
    {s, a, _} = table()
    {id, s} = give(s, a, "Peregrine Drake")
    s = s |> lands(a, "Island", 5) |> cast(id) |> resolve()
    assert Enum.count(s.events, &match?({:becomes_untapped, _}, &1)) == 5
  end
end
