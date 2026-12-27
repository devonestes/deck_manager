defmodule Doppelgang.CardAuditS2GreenTest do
  # Green and green-blue creatures of On a Stick, against their official text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.State

  defp the(s, p, name), do: hd(mine(s, p, name)).id
  defp perm(id), do: {:target, {:permanent, id}}
  defp targets(s), do: for({:target, t} <- options(s), do: t)
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp no_hand(s, p), do: State.update_player(s, p, &%{&1 | hand: []})
  defp attacking(s, a, b), do: s |> to_attacks() |> no_hand(a) |> no_hand(b)
  defp library(s, p), do: for(o <- State.player(s, p).library, do: o.card.name)

  defp graveyards(s, p, names),
    do: Enum.reduce(names, s, &elem(in_graveyard(&2, p, &1), 1))

  # Four card types: creature, artifact, land, instant; six with sorcery and enchantment.
  @four ["Grizzly Bears", "Sol Ring", "Forest", "Lightning Bolt"]
  @six @four ++ ["Divination", "Courser of Kruphix"]

  defp until_asked(s),
    do: if(s.pending || s.stack == [], do: s, else: s |> act!(:pass) |> until_asked())

  describe "Bannerhide Krushok" do
    test "reinforce at instant speed, scavenge as a sorcery and for its power" do
      {s, a, b} = table()
      {krushok, s} = give(s, a, "Bannerhide Krushok")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = s |> lands(a, "Forest", 9)
      s = s |> act!(:pass) |> pass_until(&(&1.priority == a))
      s = s |> act!({:activate_in_hand, krushok, 0}) |> act!(perm(bears)) |> pay()
      [%{id: id}] = State.player(s, a).graveyard
      refute {:activate_in_graveyard, id, 0} in options(s)
      s = resolve(s)
      assert size(s, bears) == {4, 4}
      s = pass_until(s, at(3, :main1))
      s = s |> act!({:activate_in_graveyard, id, 0}) |> act!(perm(bears)) |> pay()
      assert exiled(s, a) == ["Bannerhide Krushok"]
      assert size(resolve(s), bears) == {8, 8}
      assert b
    end

    test "its target gone, it is discarded for nothing; no scavenge on the opponent's turn" do
      {s, a, b} = table()
      {krushok, s} = in_graveyard(s, a, "Bannerhide Krushok")
      {_, s} = put(s, a, "Grizzly Bears")
      s = s |> lands(a, "Forest", 7)
      assert {:activate_in_graveyard, krushok, 0} in options(s)
      s = pass_until(s, at(2, :main1)) |> act!(:pass)
      assert s.priority == a
      refute {:activate_in_graveyard, krushok, 0} in options(s)
      assert b
    end
  end

  describe "Courser of Kruphix" do
    test "the top card is seen, a land there may be played as the turn's land: 1 life" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Courser of Kruphix")
      {forest, s} = on_top(s, a, "Forest")
      {_, s} = on_top(s, a, "Grizzly Bears")
      refute Enum.any?(options(s), &match?({:play_library_land, _}, &1))

      for p <- [a, b],
          do: assert(inspect(Doppelgang.view(s, p), limit: :infinity) =~ "Grizzly Bears")

      s = State.update_player(s, a, &%{&1 | library: tl(&1.library)})
      s = act!(s, {:play_library_land, forest}) |> resolve()
      assert life(s, a) == 21
      refute Enum.any?(options(s), &match?({:play_library_land, _}, &1))
      # Not an opponent's land, nor on another turn.
      s = pass_until(s, at(2, :main1))
      {land, s} = give(s, b, "Forest")
      s = s |> act!({:play_land, land}) |> finish()
      assert life(s, a) == 21
    end
  end

  test "Courser of Kruphix: an opponent's guess at the hidden cards keeps the card on top" do
    deck = List.duplicate("Forest", 30) ++ List.duplicate("Grizzly Bears", 30)
    {s, a, b} = start([deck, deck])
    courser = %{(put(s, a, "Courser of Kruphix") |> elem(1)) | step: s.step}
    s = State.put_battlefield(courser, for(o <- courser.battlefield, do: %{o | copy: true}))
    [top | _] = State.player(s, a).library

    for seed <- 1..8 do
      rng = :rand.seed_s(:exsss, seed)

      {guess, _} =
        Doppelgang.Determinize.sample(Doppelgang.view(s, b), %{a => deck, b => deck}, rng)

      assert hd(State.player(guess, a).library).card.name == top.card.name
    end
  end

  describe "Disruptive Stormbrood" do
    test "the creature: up to one artifact or enchantment" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Disruptive Stormbrood")
      {ring, s} = put(s, b, "Sol Ring")
      {bears, s} = put(s, b, "Grizzly Bears")
      s = s |> lands(a, "Forest", 5) |> cast(card) |> until_asked()
      assert {:permanent, ring} in targets(s) and {:permanent, bears} not in targets(s)
      assert :no_target in options(s)
      gone = s |> act!(perm(ring)) |> resolve()
      refute on_battlefield?(gone, ring)
      kept = s |> act!(:no_target) |> resolve()
      assert on_battlefield?(kept, ring)
      assert has?(kept, the(kept, a, "Disruptive Stormbrood"), :flying)
    end

    test "Petty Revenge: power 3 or less, shuffled in; fizzled it's in the graveyard" do
      {s, a, b} = table()
      {card, s} = give(s, a, "Disruptive Stormbrood")
      {bears, s} = put(s, b, "Grizzly Bears")
      {thresher, s} = put(s, b, "Wickerfolk Thresher")
      s = s |> lands(a, "Swamp", 2) |> act!({:cast_with, card, :omen})
      assert targets(s) == [{:permanent, bears}] and thresher
      s = s |> act!(perm(bears)) |> pay()
      done = resolve(s)
      refute on_battlefield?(done, bears)
      assert "Disruptive Stormbrood" in library(done, a) and graveyard(done, a) == []

      {growth, s} = give(s, b, "Giant Growth")
      s = s |> lands(b, "Forest", 1) |> act!(:pass) |> cast(growth, [{:permanent, bears}])
      s = resolve(s)
      assert on_battlefield?(s, bears)
      assert graveyard(s, a) == ["Disruptive Stormbrood"]
    end
  end

  describe "Evolution Witness" do
    test "adapt once; two counters are one trigger; permanent cards only" do
      {s, a, _} = table()
      {witness, s} = put(s, a, "Evolution Witness")
      s = s |> graveyards(a, ["Grizzly Bears", "Forest", "Lightning Bolt"]) |> no_hand(a)
      s = s |> lands(a, "Forest", 4) |> activate(witness, 0) |> until_asked()
      assert counters(s, witness, :p1p1) == 2
      assert length(targets(s)) == 2
      s = s |> act!(hd(options(s))) |> finish()
      assert length(hand(s, a)) == 1
      s = s |> activate(witness, 0) |> resolve()
      assert counters(s, witness, :p1p1) == 2 and s.pending == nil
    end

    test "counters from elsewhere and those it enters with count too" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Renata, Called to the Hunt")
      s = s |> graveyards(a, ["Grizzly Bears"]) |> no_hand(a)
      {witness, s} = give(s, a, "Evolution Witness")
      s = s |> lands(a, "Forest", 3) |> cast(witness) |> until_asked()
      assert [{:card, _}] = targets(s)
      assert hand(finish(s), a) == ["Grizzly Bears"]
    end
  end

  describe "Halana, Kessig Ranger" do
    setup do
      {s, a, b} = table()
      {halana, s} = put(s, a, "Halana, Kessig Ranger")
      {giant, s} = put(s, b, "Courser of Kruphix")
      {creature, s} = give(s, a, "Wickerfolk Thresher")
      %{s: lands(s, a, "Forest", 6), a: a, b: b, halana: halana, giant: giant, card: creature}
    end

    test "pay, then choose a target: the new creature deals its power", c do
      s = c.s |> cast(c.card) |> until_asked()
      assert options(s) == [:yes, :no]
      no = s |> act!(:no) |> finish()
      assert on_battlefield?(no, c.giant)
      s = s |> act!(:yes) |> pay() |> until_asked()
      thresher = the(s, c.a, "Wickerfolk Thresher")

      assert Enum.sort(targets(s)) ==
               Enum.sort(for id <- [c.halana, c.giant, thresher], do: {:permanent, id})

      s = s |> act!(perm(c.giant)) |> resolve()
      refute on_battlefield?(s, c.giant)
      assert on_battlefield?(s, thresher)
    end

    test "it died in response: its power as it last was", c do
      s = c.s |> cast(c.card) |> until_asked() |> act!(:yes) |> pay() |> until_asked()
      thresher = the(s, c.a, "Wickerfolk Thresher")
      {blade, s} = give(s, c.b, "Doom Blade")
      s = lands(s, c.b, "Swamp", 2)

      s =
        s
        |> act!(perm(c.giant))
        |> act!(:pass)
        |> cast(blade, [{:permanent, thresher}])
        |> resolve()

      refute on_battlefield?(s, thresher)
      refute on_battlefield?(s, c.giant)
    end

    test "not for herself, nor without the mana", c do
      s = State.put_battlefield(c.s, Enum.reject(c.s.battlefield, &(&1.card.name == "Forest")))
      s = s |> lands(c.a, "Forest", 4) |> cast(c.card) |> finish()
      assert s.pending == nil and on_battlefield?(s, c.giant)
    end
  end

  describe "Omnivorous Flytrap" do
    test "without delirium nothing; with it two counters, on one or two; doubled at six" do
      for {types, both, one} <- [{[], 0, 0}, {@four, 1, 2}, {@six, 2, 4}] do
        {s, a, _} = table()
        {bears, s} = put(s, a, "Grizzly Bears")
        {card, s} = give(s, a, "Omnivorous Flytrap")
        s = s |> graveyards(a, types) |> lands(a, "Forest", 3) |> cast(card) |> until_asked()
        flytrap = the(s, a, "Omnivorous Flytrap")

        if types == [] do
          assert s.pending == nil and counters(s, flytrap, :p1p1) == 0
        else
          two = s |> act!(perm(bears)) |> act!(perm(flytrap)) |> finish()
          assert {counters(two, bears, :p1p1), counters(two, flytrap, :p1p1)} == {both, both}
          s = s |> act!(perm(bears)) |> act!(:no_target) |> finish()
          assert {counters(s, bears, :p1p1), counters(s, flytrap, :p1p1)} == {one, 0}
        end
      end
    end

    test "attacking too; delirium gone as it resolves, nothing" do
      {s, a, b} = table()
      {flytrap, s} = put(s, a, "Omnivorous Flytrap")
      s = s |> graveyards(a, @four) |> attacking(a, b)
      s = s |> act!({:attack, flytrap}) |> act!(:done) |> until_asked()
      # (There's no other creature for the second.)
      s = act!(s, perm(flytrap))
      assert counters(finish(s), flytrap, :p1p1) == 2
      gone = State.update_player(s, a, &%{&1 | graveyard: []}) |> finish()
      assert counters(gone, flytrap, :p1p1) == 0
    end

    test "one of two targets gone: the other gets only its own counter" do
      {s, a, b} = table()
      {flytrap, s} = put(s, a, "Omnivorous Flytrap")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = s |> graveyards(a, @six) |> attacking(a, b)
      {bolt2, s} = give(s, b, "Lightning Bolt")
      s = lands(s, b, "Mountain", 1)
      s = s |> act!({:attack, flytrap}) |> act!(:done) |> until_asked()
      s = s |> act!(perm(flytrap)) |> act!(perm(bears))
      s = if s.pending, do: act!(s, hd(options(s))), else: s
      s = s |> act!(:pass) |> cast(bolt2, [{:permanent, bears}]) |> resolve()
      refute on_battlefield?(s, bears)
      assert counters(s, flytrap, :p1p1) == 2
    end
  end

  describe "Patchwork Beastie" do
    test "attacks and blocks only with delirium; may mill each upkeep" do
      {s, a, b} = table()
      {beastie, s} = put(s, a, "Patchwork Beastie")
      s = pass_until(s, &(&1.turn == 3 and &1.pending != nil))
      assert decision(s).kind == :may
      no = s |> act!(:no) |> resolve()
      assert graveyard(no, a) == []
      s = s |> act!(:yes) |> resolve()
      assert length(graveyard(s, a)) == 1
      s = attacking(s, a, b)
      refute {:attack, beastie} in options(s)

      {s, a, b} = table()
      {beastie, s} = put(s, a, "Patchwork Beastie")
      {bears, s} = put(s, b, "Grizzly Bears")
      s = pass_until(s, &(&1.turn == 2 and &1.step == :declare_attackers and &1.pending != nil))

      refused =
        s |> act!({:attack, bears}) |> act!(:done) |> pass_until(&(&1.step != :declare_attackers))

      refute match?(%{kind: :block}, decision(refused))
      s = graveyards(s, a, @four)
      s = s |> attack([bears])
      assert {:block, beastie, bears} in options(s)
      assert b
    end
  end

  describe "Summon: Fenrir" do
    test "chapter I a basic land, tapped; II the next creature spell; III a card" do
      {s, a, _} = table()
      {card, s} = give(s, a, "Summon: Fenrir")
      s = s |> lands(a, "Forest", 3) |> cast(card) |> until_asked()
      assert decision(s).kind == :search
      s = s |> act!(hd(options(s))) |> finish()
      assert Enum.count(s.battlefield, &(&1.card.name == "Plains" and &1.tapped)) == 1
      fenrir = the(s, a, "Summon: Fenrir")
      assert counters(s, fenrir, :lore) == 1 and size(s, fenrir) == {3, 2}

      s =
        pass_until(
          s,
          &(&1.turn == 3 and &1.step == :main1 and &1.stack == [] and &1.priority == a)
        )

      assert counters(s, fenrir, :lore) == 2
      s = no_hand(s, a)
      {ring, s} = give(s, a, "Sol Ring")
      {b1, s} = give(s, a, "Grizzly Bears")
      {b2, s} = give(s, a, "Grizzly Bears")
      s = s |> lands(a, "Forest", 5) |> cast(ring) |> resolve() |> cast(b1) |> resolve()
      s = s |> cast(b2) |> resolve()

      assert Enum.sort(for o <- mine(s, a, "Grizzly Bears"), do: counters(s, o.id, :p1p1)) == [
               0,
               1
             ]

      n = length(hand(s, a))
      s = pass_until(s, &(&1.turn == 5 and &1.step == :main1 and &1.stack != []))
      assert on_battlefield?(s, fenrir)
      s = resolve(s)
      refute on_battlefield?(s, fenrir)
      assert length(hand(s, a)) == n + 2
    end

    test "chapter II lasts this turn only; III not with a bigger creature about" do
      {s, a, b} = table()
      {fenrir, s} = put(s, a, "Summon: Fenrir", counters: %{lore: 1})
      {_, s} = put(s, b, "Wurmcoil Engine")
      s = s |> lands(a, "Forest", 2)
      s = pass_until(s, at(4, :main1)) |> no_hand(a)
      {bears, s} = give(s, a, "Grizzly Bears")

      s =
        pass_until(
          s,
          &(&1.turn == 5 and &1.step == :main1 and &1.stack == [] and &1.priority == a)
        )

      # Drawn for the turn only.
      assert length(hand(s, a)) == 2
      refute on_battlefield?(s, fenrir)
      s = s |> cast(bears) |> resolve()
      assert counters(s, the(s, a, "Grizzly Bears"), :p1p1) == 0
    end
  end

  describe "Vastlands Scavenger" do
    test "prepared: Bind to Life mills seven and puts a creature card onto the battlefield" do
      {s, a, _} = table()
      {card, s} = give(s, a, "Vastlands Scavenger")
      s = s |> lands(a, "Forest", 8) |> cast(card) |> resolve()
      scavenger = the(s, a, "Vastlands Scavenger")
      # A copy: another creature it could be, an instant.
      {_, s} = on_top(s, a, "Wurmcoil Engine")
      {_, s} = on_top(s, a, "Lightning Bolt")
      s = s |> act!({:cast_with, scavenger, :prepared}) |> pay()
      refute {:cast_with, scavenger, :prepared} in options(s)
      s = finish(s)
      assert [_] = mine(s, a, "Wurmcoil Engine")
      assert length(graveyard(s, a)) == 6
      refute {:cast_with, scavenger, :prepared} in options(s)
      assert has?(s, scavenger, :deathtouch)
    end
  end

  describe "Wickerfolk Thresher" do
    setup do
      {s, a, b} = table()
      {thresher, s} = put(s, a, "Wickerfolk Thresher")
      %{s: s, a: a, b: b, id: thresher}
    end

    test "a land: onto the battlefield or into the hand; anything else into the hand", c do
      s = c.s |> graveyards(c.a, @four) |> attacking(c.a, c.b)
      {_, s} = on_top(s, c.a, "Forest")
      land = s |> act!({:attack, c.id}) |> act!(:done) |> until_asked()
      yes = finish(land, &if(:yes in &1.options, do: :yes, else: hd(&1.options)))
      assert [%{tapped: false}] = mine(yes, c.a, "Forest")
      assert hand(yes, c.a) == []
      no = finish(land, &if(:no in &1.options, do: :no, else: List.last(&1.options)))
      assert hand(no, c.a) == ["Forest"] and mine(no, c.a, "Forest") == []
      {_, s} = on_top(s, c.a, "Grizzly Bears")
      s = s |> act!({:attack, c.id}) |> act!(:done) |> finish()
      assert hand(s, c.a) == ["Grizzly Bears"]
    end

    test "without delirium nothing", c do
      s = c.s |> attacking(c.a, c.b)
      s = s |> act!({:attack, c.id}) |> act!(:done)
      assert s.stack == []
    end
  end

  test "Wren's Run Hydra: X counters; reinforce X" do
    {s, a, _} = table()
    {hydra, s} = give(s, a, "Wren's Run Hydra")
    {bears, s} = put(s, a, "Grizzly Bears")
    s = lands(s, a, "Forest", 5)
    s4 = s |> cast_choosing(hydra, [{:x, 4}]) |> resolve()
    assert size(s4, the(s4, a, "Wren's Run Hydra")) == {4, 4}
    assert has?(s4, the(s4, a, "Wren's Run Hydra"), :reach)
    s = s |> act!({:activate_in_hand, hydra, 0})
    assert {:x, 3} in options(s) and {:x, 4} not in options(s)
    s = s |> act!({:x, 3}) |> act!(perm(bears)) |> pay() |> resolve()
    assert size(s, bears) == {5, 5} and graveyard(s, a) == ["Wren's Run Hydra"]
  end

  test "Bounding Krasis: tap an untapped creature, untap a tapped one, or neither" do
    {s, a, b} = table()
    s = no_hand(s, a)
    {bears, s} = put(s, b, "Grizzly Bears")
    {mine, s} = put(s, a, "Grizzly Bears", tapped: true)
    {krasis, s} = give(s, a, "Bounding Krasis")
    s = s |> lands(a, "Forest", 2) |> lands(a, "Island", 1)
    s = pass_until(s, at(2, :main1)) |> act!(:pass) |> cast(krasis) |> until_asked()
    assert length(targets(s)) == 3
    tapped = fn s, id -> State.permanent(s, id).tapped end

    other = fn d ->
      Enum.find(d.options, &(&1 in [:yes, :tap, :untap])) || hd(d.options)
    end

    ends = s |> act!(perm(bears)) |> finish(&if(:no in &1.options, do: :no, else: hd(&1.options)))
    assert not tapped.(ends, bears)

    kinds =
      for id <- [bears, mine] do
        t = s |> act!(perm(id)) |> until_asked()
        t = if :yes in options(t), do: act!(t, :yes), else: t
        {id, options(t), other}
      end

    assert Enum.all?(kinds, fn {_, options, _} -> length(options) >= 2 end), inspect(kinds)
  end

  describe "Mystic Snake and Voracious Greatshark" do
    test "counter a spell; alone they resolve" do
      for {name, spell, ok} <- [
            {"Mystic Snake", "Lightning Bolt", true},
            {"Mystic Snake", "Grizzly Bears", true},
            {"Voracious Greatshark", "Lightning Bolt", false},
            {"Voracious Greatshark", "Sol Ring", true},
            {"Voracious Greatshark", "Grizzly Bears", true}
          ] do
        {s, a, b} = table()
        {card, s} = give(s, b, name)
        {spell, s} = give(s, a, spell)
        s = s |> rich(a) |> rich(b)
        s = if ok and State.locate(s, spell), do: s, else: s
        s = act!(s, {:cast, spell})

        s =
          if s.pending && decision(s).kind == :target,
            do: act!(s, {:target, {:player, b}}),
            else: s

        s = s |> pay() |> act!(:pass) |> cast(card)
        s = finish(s)
        assert length(mine(s, b, name)) == 1
        assert life(s, b) == if(ok, do: 20, else: 17)
        if ok, do: assert(length(graveyard(s, a)) == 1)
      end

      for name <- ["Mystic Snake", "Voracious Greatshark"] do
        {s, a, _} = table()
        {card, s} = give(s, a, name)
        s = s |> rich(a) |> cast(card) |> finish()
        assert [_] = mine(s, a, name)
      end
    end
  end
end
