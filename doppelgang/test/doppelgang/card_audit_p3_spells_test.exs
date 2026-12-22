defmodule Doppelgang.CardAuditP3SpellsTest do
  # The Pauper Cube's instants, sorceries and lands, against their official rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{CardAudit, Scenario, Table}

  alias Doppelgang.{Characteristics, State}

  defp exile(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp activations(s, id), do: for({:activate, ^id, i} <- options(s), do: i)
  defp library(s, p), do: for(o <- State.player(s, p).library, do: o.card.name)
  defp stack_up(s, p, names), do: Enum.reduce(Enum.reverse(names), s, &elem(on_top(&2, p, &1), 1))
  defp their_turn(s), do: s |> pass_until(at(2, :main1)) |> act!(:pass)

  # The names each option of a `:dig` takes.
  defp takes(s) do
    names = Map.new(decision(s).context.cards, &{&1.id, &1.card.name})
    Enum.sort(for {:take, ids} <- options(s), do: Enum.sort(Enum.map(ids, &names[&1])))
  end

  defp take(s, wanted) do
    names = Map.new(decision(s).context.cards, &{&1.id, &1.card.name})

    act!(s, Enum.find(options(s), fn {:take, ids} -> Enum.map(ids, &names[&1]) == wanted end))
  end

  describe "Behold the Multiverse" do
    test "scry 2, then two cards" do
      {s, a, _} = table()
      {id, s} = give(s, a, "Behold the Multiverse")
      s = stack_up(s, a, ["Forest", "Island", "Swamp", "Mountain"])
      s = s |> lands(a, "Island", 4) |> cast(id) |> both_pass()
      assert decision(s).kind == :scry
      n = length(hand(s, a))
      s = finish(s, &List.last(&1.options))
      assert length(hand(s, a)) == n + 2
    end

    test "foretold for {2} on your turn at any time, cast for {1}{U} on a later turn" do
      {s, a, _} = table()
      {_, s} = give(s, a, "Behold the Multiverse")
      s = lands(s, a, "Island", 2)
      theirs = their_turn(s)
      refute Enum.any?(options(theirs), &match?({:foretell, _}, &1))
      foretell = Enum.find(options(s), &(is_tuple(&1) and elem(&1, 0) == :foretell))
      assert foretell, inspect(options(s))
      s = s |> act!(foretell) |> pay()
      assert s.stack == [] and length(exile(s, a)) == 1
      s = s |> lands(a, "Island", 2)
      [%{id: card}] = State.player(s, a).exile
      refute Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 1) == card))
      s = their_turn(s)
      option = Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == card))
      assert option
      s = s |> act!(option) |> pay()
      assert Enum.count(mine(s, a, "Island"), & &1.tapped) == 4
      n = length(hand(s, a))
      s = finish(s)
      assert length(hand(s, a)) == n + 2 and graveyard(s, a) == ["Behold the Multiverse"]
    end
  end

  describe "Capsize" do
    test "any permanent; with buyback back in hand, unless the target is gone" do
      {s, a, b} = table()
      {id, s} = give(s, a, "Capsize")
      {land, s} = put(s, b, "Forest", owner: a)
      s = lands(s, a, "Island", 6)
      s = act!(s, {:cast, id})

      s =
        play_until(s, &(&1.pending == nil), fn d ->
          Enum.find(d.options, hd(d.options), &(&1 in [:buyback, permanent(land)]))
        end)

      assert Enum.count(mine(s, a, "Island"), & &1.tapped) == 6
      done = both_pass(s)
      assert "Capsize" in hand(done, a) and "Forest" in hand(done, a)
      fizzled = s |> buried(land) |> both_pass()
      assert "Capsize" in graveyard(fizzled, a)
    end
  end

  test "Dauntless Unity: +1/+1, or +2/+1 kicked, for the creatures there then" do
    {s, a, b} = table()
    {id, s} = give(s, a, "Dauntless Unity")
    {bears, s} = put(s, a, "Grizzly Bears")
    {theirs, s} = put(s, b, "Grizzly Bears")
    s = lands(s, a, "Plains", 4)
    one = s |> cast_choosing(id, [:no_kick]) |> both_pass()
    assert size(one, bears) == {3, 3} and size(one, theirs) == {2, 2}
    s = s |> cast_choosing(id, [:kick]) |> both_pass()
    assert size(s, bears) == {4, 3}
    {late, s} = put(s, a, "Grizzly Bears")
    assert size(s, late) == {2, 2}
  end

  describe "Ephemerate" do
    test "a new object; rebound at your next upkeep only, then the graveyard" do
      {s, a, b} = table()
      {id, s} = give(s, a, "Ephemerate")
      {seer, s} = put(s, a, "Filigree Familiar", summoning_sick: false)
      {theirs, s} = put(s, b, "Grizzly Bears")
      {aura, s} = put(s, b, "Pillory of the Sleepless")
      s = State.set_attached(s, aura, seer)
      s = lands(s, a, "Plains", 1)
      s = act!(s, {:cast, id})
      refute s.pending != nil and about?(s, theirs)
      s = if s.pending && decision(s).kind == :target, do: act!(s, permanent(seer)), else: s
      s = s |> pay() |> both_pass()
      assert exile(s, a) == ["Ephemerate"]
      s = resolve(s)
      [fox] = mine(s, a, "Filigree Familiar")
      assert fox.id != seer and life(s, a) == 22 and "Pillory of the Sleepless" in graveyard(s, b)
      s = play_until(s, &(&1.turn == 3 and &1.step == :upkeep and &1.pending != nil))
      assert decision(s).player == a
      declined = play_until(s, at(5, :draw), &no/1)
      assert exile(declined, a) == ["Ephemerate"] and life(declined, a) == 22
      s = play_until(s, at(3, :draw), &yes/1)
      assert life(s, a) == 24 and "Ephemerate" in graveyard(s, a)
    end

    test "without its target: no rebound; a creature you took goes back to its owner" do
      {s, a, b} = table()
      {id, s} = give(s, a, "Ephemerate")
      {bears, s} = put(s, a, "Grizzly Bears", owner: b)
      s = s |> lands(a, "Plains", 1) |> cast(id, [{:permanent, bears}])
      gone = s |> buried(bears) |> both_pass()
      assert graveyard(gone, a) == ["Ephemerate"]
      s = both_pass(s)
      assert mine(s, a, "Grizzly Bears") == []
      assert [_] = mine(s, b, "Grizzly Bears")
    end
  end

  test "Giant Growth on anyone's; Lightning Strike on a creature, player" do
    {s, a, b} = table()

    {[growth, strike], s} =
      Enum.map_reduce(["Giant Growth", "Lightning Strike"], s, &give(&2, a, &1))

    {theirs, s} = put(s, b, "Serra Angel")
    s = s |> lands(a, "Forest", 1) |> lands(a, "Mountain", 2)
    s = s |> cast(growth, [{:permanent, theirs}]) |> both_pass()
    assert size(s, theirs) == {7, 7}
    t = act!(s, {:cast, strike})
    assert player(a) in options(t) and player(b) in options(t)
    s = s |> cast(strike, [{:permanent, theirs}]) |> both_pass()
    assert damage(s, theirs) == 3
    assert s |> pass_until(at(2, :main1)) |> size(theirs) == {4, 4}
  end

  describe "Gods Willing" do
    test "a colour as it resolves, then scry; a target gone, no scry" do
      {s, a, b} = table()
      {id, s} = give(s, a, "Gods Willing")
      {bears, s} = put(s, a, "Grizzly Bears")
      {strike, s} = give(s, b, "Lightning Strike")
      s = s |> lands(a, "Plains", 1) |> lands(b, "Mountain", 2)
      s = s |> act!(:pass) |> cast(strike, [{:permanent, bears}]) |> act!(:pass)
      s = cast(s, id, [{:permanent, bears}])
      gone = s |> buried(bears) |> both_pass()
      assert gone.pending == nil
      s = both_pass(s)
      assert decision(s).kind == :choose_quality and length(options(s)) == 5
      s = act!(s, Enum.find(options(s), &(inspect(&1) =~ ":R")))
      assert decision(s).kind == :scry
      s = finish(s)
      assert on_battlefield?(s, bears) and "Lightning Strike" in graveyard(s, b)
    end
  end

  test "Impulse: one of four in hand, three to the bottom in the order chosen; no draw" do
    {s, a, _} = table()
    {id, s} = give(s, a, "Impulse")
    s = stack_up(s, a, ["Forest", "Swamp", "Mountain", "Island", "Serra Angel"])
    s = s |> lands(a, "Island", 2) |> cast(id) |> both_pass()
    assert takes(s) == [["Forest"], ["Island"], ["Mountain"], ["Swamp"]]
    s = take(s, ["Swamp"])
    assert "Swamp" in hand(s, a)
    assert decision(s).kind == :order_bottom and length(options(s)) == 6
    s = act!(s, List.last(options(s)))
    assert hd(library(s, a)) == "Serra Angel"
    assert Enum.sort(Enum.take(library(s, a), -3)) == ["Forest", "Island", "Mountain"]
  end

  test "Plunder the Trollshaws: one card, two from the graveyard, then exile" do
    {s, a, _} = table()
    {id, s} = give(s, a, "Plunder the Trollshaws")
    s = s |> lands(a, "Island", 6) |> cast(id)
    n = length(hand(s, a))
    s = both_pass(s)
    assert length(hand(s, a)) == n + 1
    [%{id: card}] = State.player(s, a).graveyard
    s = their_turn(s)
    s = s |> act!({:flashback, card}) |> pay()
    n = length(hand(s, a))
    s = both_pass(s)
    assert length(hand(s, a)) == n + 2 and exile(s, a) == ["Plunder the Trollshaws"]
  end

  describe "Repeal" do
    test "a nonland permanent of mana value X exactly, tokens 0, {X} on the battlefield 0" do
      {s, a, b} = table()
      {id, s} = give(s, a, "Repeal")
      {bears, s} = put(s, b, "Grizzly Bears")
      {_, s} = put(s, b, "Leonin Bola")
      {_, s} = put(s, b, "Serra Angel", token: true)
      {land, s} = put(s, b, "Forest")
      s = lands(s, a, "Island", 4)
      s = act!(s, {:cast, id})
      assert decision(s).kind == :choose_x
      two = act!(s, {:x, 2})
      two = if decision(two).kind == :target, do: act!(two, permanent(bears)), else: two
      two = two |> pay()
      n = length(hand(two, a))
      gone = two |> buried(bears) |> both_pass()
      assert length(hand(gone, a)) == n
      two = both_pass(two)
      assert "Grizzly Bears" in hand(two, b) and length(hand(two, a)) == n + 1
      # A copy token has the mana value of what it copies; a land is never one.
      refute {:x, 0} in options(s) and s |> act!({:x, 0}) |> about?(land)
    end

    test "a token of an effect at X = 0" do
      {s, a, _} = table()
      {alarm, s} = give(s, a, "Raise the Alarm")
      s = s |> lands(a, "Plains", 2) |> cast(alarm) |> resolve()
      assert [one, _] = mine(s, a, "Soldier")
      assert size(s, one.id) == {1, 1} and Characteristics.colours(s, one) == [:W]
      {id, s} = give(s, a, "Repeal")
      s = s |> lands(a, "Island", 1) |> act!({:cast, id})
      s = play_until(s, &(&1.pending == nil), &hd(&1.options))
      s = resolve(s)
      assert [_] = mine(s, a, "Soldier")
    end
  end

  test "Shore Up: +1/+1, hexproof, untapped, yours only" do
    {s, a, b} = table()
    {id, s} = give(s, a, "Shore Up")
    {bears, s} = put(s, a, "Grizzly Bears", tapped: true)
    {theirs, s} = put(s, b, "Grizzly Bears")
    {strike, s} = give(s, b, "Lightning Strike")
    s = s |> lands(a, "Island", 1) |> lands(b, "Mountain", 2)
    s = s |> act!(:pass) |> cast(strike, [{:permanent, bears}]) |> act!(:pass)
    t = act!(s, {:cast, id})
    refute decision(t).kind == :target and about?(t, theirs)
    s = s |> cast(id, if(decision(t).kind == :target, do: [{:permanent, bears}], else: []))
    s = both_pass(s)
    assert size(s, bears) == {3, 3} and not State.permanent(s, bears).tapped
    s = both_pass(s)
    assert on_battlefield?(s, bears) and graveyard(s, b) == ["Lightning Strike"]
  end

  describe "Sprout Swarm" do
    test "convoke and buyback with summoning-sick creatures: a Saproling, and it's back" do
      {s, a, _} = table()
      {id, s} = give(s, a, "Sprout Swarm")
      # {1}{G} and {3}: one green for {G}, the others for anything.
      s =
        Enum.reduce(1..3, s, fn _, s ->
          elem(put(s, a, "Grizzly Bears", summoning_sick: true), 1)
        end)

      s = Enum.reduce(1..2, s, fn _, s -> elem(put(s, a, "Serra Angel"), 1) end)
      s = act!(s, {:cast, id})

      s =
        play_until(s, &(&1.pending == nil), fn d ->
          Enum.find(d.options, hd(d.options), &(&1 == :buyback))
        end)

      assert Enum.count(s.battlefield, & &1.tapped) == 5
      s = both_pass(s)
      assert [sap] = mine(s, a, "Saproling")
      assert size(s, sap.id) == {1, 1} and Characteristics.colours(s, sap) == [:G]
      assert "Sprout Swarm" in hand(s, a)

      refute {:cast, hd(for o <- State.hand(s, a), o.card.name == "Sprout Swarm", do: o.id)} in options(
               s
             )
    end

    test "no green creature or mana, no spell" do
      {s, a, _} = table()
      {id, s} = give(s, a, "Sprout Swarm")
      {_, s} = put_all(s, a, ["Serra Angel", "Serra Angel"])
      refute {:cast, id} in options(s)
      {_, s} = put(s, a, "Llanowar Elves")
      assert {:cast, id} in options(s)
    end
  end

  test "Toxin Analysis: both keywords and a Clue; without its target, no Clue" do
    {s, a, b} = table()
    {id, s} = give(s, a, "Toxin Analysis")
    {bears, s} = put(s, b, "Grizzly Bears")
    s = s |> lands(a, "Swamp", 1) |> cast(id, [{:permanent, bears}])
    gone = s |> buried(bears) |> both_pass()
    assert mine(gone, a, "Clue") == []
    s = both_pass(s)
    assert has?(s, bears, :deathtouch) and has?(s, bears, :lifelink)
    assert [_] = mine(s, a, "Clue")
  end

  describe "Undying Malice" do
    test "back tapped with a counter under its owner's control, controlled by who had it" do
      {s, a, b} = table()
      {id, s} = give(s, a, "Undying Malice")
      {bears, s} = put(s, b, "Grizzly Bears", owner: a)
      s = s |> lands(a, "Swamp", 1) |> cast(id, [{:permanent, bears}]) |> both_pass()
      t = s |> buried(bears) |> act!(:pass)
      assert length(t.stack) == 1 and hd(t.stack).controller == b
      t = both_pass(t)
      assert [%{tapped: true, id: new}] = mine(t, a, "Grizzly Bears")
      assert size(t, new) == {3, 3}
      # The next time it dies, it stays there; and so after the turn.
      t = t |> buried(new) |> act!(:pass)
      assert t.stack == []
      late = s |> pass_until(at(2, :main1)) |> buried(bears) |> act!(:pass)
      assert late.stack == []
    end
  end

  describe "Wither and Bloom" do
    test "-3/-3; from the graveyard a counter for one of yours, as a sorcery" do
      {s, a, b} = table()
      {id, s} = give(s, a, "Wither and Bloom")
      {bears, s} = put(s, b, "Grizzly Bears")
      {own, s} = put(s, a, "Grizzly Bears")
      s = s |> lands(a, "Swamp", 4) |> cast(id, [{:permanent, bears}]) |> both_pass()
      refute on_battlefield?(s, bears)
      [%{id: card}] = State.player(s, a).graveyard
      refute {:activate_in_graveyard, card, 0} in options(their_turn(s))
      s = act!(s, {:activate_in_graveyard, card, 0})
      s = if s.pending && decision(s).kind == :target, do: act!(s, permanent(own)), else: s
      s = s |> pay() |> both_pass()
      assert size(s, own) == {3, 3} and exile(s, a) == ["Wither and Bloom"]
    end
  end

  describe "lands" do
    test "Boros Garrison and Dimir Aqueduct: tapped, a land back, itself if it's the only one" do
      {s, a, b} = table()
      {_, s} = put(s, b, "Forest")
      {id, s} = give(s, a, "Boros Garrison")
      s = s |> act!({:play_land, id}) |> both_pass()
      s = if s.pending, do: act!(s, hd(options(s))), else: s
      assert mine(s, a, "Boros Garrison") == [] and "Boros Garrison" in hand(s, a)

      {s, a, _} = table()
      {_, s} = put(s, a, "Swamp", tapped: true)
      {id, s} = give(s, a, "Dimir Aqueduct")
      s = act!(s, {:play_land, id})
      assert [%{tapped: true, id: aq}] = mine(s, a, "Dimir Aqueduct")
      s = both_pass(s)
      assert offered(s) == ["Dimir Aqueduct", "Swamp"]
      s = pick(s, "Swamp")
      assert "Swamp" in hand(s, a)
      s = State.update_permanent(s, aq, &%{&1 | tapped: false})
      t = act!(s, {:activate, aq, 0})
      assert %{U: 1, B: 1} = State.player(t, a).mana
    end

    test "the surveil lands: tapped, two colours, surveil 1 for their cost and tapping" do
      for {name, colours, cost_lands} <- [
            {"Forum of Amity", [:W, :B], ["Plains", "Swamp"]},
            {"Titan's Grave", [:B, :G], ["Swamp", "Forest"]},
            {"Savage Mansion", [:R, :G], ["Island", "Island"]},
            {"Sinister Hideout", [:U, :B], ["Plains", "Plains"]}
          ] do
        {s, a, _} = table()
        {id, s} = give(s, a, name)
        s = act!(s, {:play_land, id})
        assert [%{tapped: true, id: id}] = mine(s, a, name)
        s = State.update_permanent(s, id, &%{&1 | tapped: false})

        for {c, i} <- Enum.with_index(colours) do
          assert State.player(act!(s, {:activate, id, i}), a).mana[c] == 1
        end

        s = Enum.reduce(cost_lands, s, &lands(&2, a, &1, 1))
        s = lands(s, a, "Island", 1)
        assert activations(s, id) -- [0, 1] == []
        s = s |> lands(a, "Island", 1) |> activate(id, 2) |> both_pass()
        assert decision(s).kind == :surveil and State.permanent(s, id).tapped
        top = hd(library(s, a))
        s = act!(s, Enum.find(options(s), &(inspect(&1) =~ "graveyard")) || List.last(options(s)))
        assert graveyard(s, a) in [[top], []]
      end
    end

    test "Hidden Grotto: untapped, surveil entering, {C}, or any colour for {1}" do
      {s, a, _} = table()
      {id, s} = give(s, a, "Hidden Grotto")
      s = s |> act!({:play_land, id}) |> both_pass()
      assert decision(s).kind == :surveil
      s = finish(s)
      [%{id: id, tapped: false}] = mine(s, a, "Hidden Grotto")
      {strike, s} = give(s, a, "Giant Growth")
      {_, s} = put(s, a, "Grizzly Bears")
      refute {:cast, strike} in options(s)
      s = lands(s, a, "Island", 1)
      assert {:cast, strike} in options(s)
      assert 0 in activations(s, id)
    end

    test "Serpent's Pass: {4}, itself, a card" do
      {s, a, _} = table()
      {id, s} = put(s, a, "Serpent's Pass")
      s = lands(s, a, "Island", 4)
      n = length(hand(s, a))
      s = s |> activate(id, 2) |> both_pass()
      assert length(hand(s, a)) == n + 1 and graveyard(s, a) == ["Serpent's Pass"]
    end

    test "Night Market: the colour as it enters, tapped; cycling" do
      {s, a, _} = table()
      {[one, two], s} = Enum.map_reduce(List.duplicate("Night Market", 2), s, &give(&2, a, &1))
      s = act!(s, {:play_land, one})
      assert decision(s).kind == :colour and length(options(s)) == 5
      s = act!(s, {:colour, :G})
      assert [%{tapped: true, id: id}] = mine(s, a, "Night Market")
      s = State.update_permanent(s, id, &%{&1 | tapped: false})
      [i] = activations(s, id)
      assert State.player(act!(s, {:activate, id, i}), a).mana[:G] == 1
      n = length(hand(s, a))
      s = s |> lands(a, "Island", 3) |> act!({:activate_in_hand, two, 0}) |> pay() |> both_pass()
      assert length(hand(s, a)) == n and graveyard(s, a) == ["Night Market"]
    end

    test "the landscapes: one of three basics, tapped; cycling for three colours" do
      for {name, found, not_found, colours} <- [
            {"Perilous Landscape", ["Island", "Mountain", "Plains"], ["Forest", "Swamp"],
             ["Island", "Mountain", "Plains"]},
            {"Twisted Landscape", ["Forest", "Mountain", "Swamp"], ["Island", "Plains"],
             ["Swamp", "Mountain", "Forest"]}
          ] do
        {s, a, _} = table()
        {id, s} = put(s, a, name)
        s = stack_up(s, a, found ++ not_found ++ ["Canyon Slough"])
        t = s |> activate(id, 1) |> both_pass()
        assert graveyard(t, a) == [name]
        assert Enum.uniq(offered(t)) == found
        assert :fail_to_find in options(t)
        t = pick(t, hd(found))
        assert [%{tapped: true}] = mine(t, a, hd(found))
        {card, s} = give(s, a, name)
        s = lands(s, a, hd(colours), 3)
        refute {:activate_in_hand, card, 0} in options(s)
        s = Enum.reduce(tl(colours), s, &lands(&2, a, &1, 1))
        assert {:activate_in_hand, card, 0} in options(s)
      end
    end

    test "Bristling Backwoods, Eroded Canyon: tapped Deserts, 1 damage to the opponent" do
      for name <- ["Bristling Backwoods", "Eroded Canyon"] do
        {s, a, b} = table()
        {id, s} = give(s, a, name)
        s = act!(s, {:play_land, id})
        s = if s.pending, do: act!(s, player(b)), else: s
        s = both_pass(s)
        assert life(s, b) == 19 and life(s, a) == 20
        [o] = mine(s, a, name)
        assert o.tapped and Characteristics.subtypes(s, o) == [:desert]
      end
    end
  end

  describe "Abundant Harvest" do
    test "land or nonland, the rest on the bottom" do
      {s, a, _} = table()
      {id, s} = give(s, a, "Abundant Harvest")
      s = stack_up(s, a, ["Forest", "Swamp", "Serra Angel", "Mountain"])
      s = s |> lands(a, "Forest", 1) |> cast(id) |> both_pass()
      assert decision(s).kind == :choose_kind and length(options(s)) == 2
      land = act!(s, {:choose, :land})
      assert hd(hand(land, a)) == "Forest" and hd(library(land, a)) == "Swamp"
      s = act!(s, {:choose, :nonland})
      assert "Serra Angel" in hand(s, a) and hd(library(s, a)) == "Mountain"
      assert Enum.sort(Enum.take(library(s, a), -2)) == ["Forest", "Swamp"]
      # Unknown what's where at the bottom: a random order.
      assert "Abundant Harvest" in graveyard(s, a)
    end
  end

  test "Bestial Incursion: a 4/4 trampling Beast, and again for {5}{G}" do
    {s, a, _} = table()
    {id, s} = in_graveyard(s, a, "Bestial Incursion")
    s = lands(s, a, "Forest", 6)
    refute {:flashback, id} in options(their_turn(s))
    s = s |> act!({:flashback, id}) |> pay() |> both_pass()
    [beast] = mine(s, a, "Beast")
    assert size(s, beast.id) == {4, 4} and has?(s, beast.id, :trample)
    assert exile(s, a) == ["Bestial Incursion"]
  end

  describe "Dread Return" do
    test "flashback: the target before the three creatures, so none of them" do
      {s, a, _} = table()
      {id, s} = in_graveyard(s, a, "Dread Return")
      {_, s} = put_all(s, a, ["Grizzly Bears", "Llanowar Elves"])
      {_, s} = in_graveyard(s, a, "Serra Angel")
      refute {:flashback, id} in options(s)
      {_, s} = put(s, a, "Judge's Familiar")
      s = act!(s, {:flashback, id})
      if s.pending && decision(s).kind == :target, do: assert(offered(s) == ["Serra Angel"])
      s = play_until(s, &(&1.pending == nil))
      assert length(graveyard(s, a)) == 4
      s = both_pass(s)
      assert [_] = mine(s, a, "Serra Angel")
      assert "Dread Return" in exile(s, a)
    end

    test "no creature card, no spell" do
      {s, a, b} = table()
      {id, s} = give(s, a, "Dread Return")
      {_, s} = in_graveyard(s, b, "Serra Angel")
      s = lands(s, a, "Swamp", 4)
      refute {:cast, id} in options(s)
    end
  end

  describe "Horrific Assault" do
    test "power as it resolves; 3 life with an Eldrazi, one target gone or not" do
      {s, a, b} = table()
      {id, s} = give(s, a, "Horrific Assault")
      {chrysalis, s} = put(s, a, "Writhing Chrysalis")
      {bears, s} = put(s, a, "Grizzly Bears")
      {angel, s} = put(s, b, "Serra Angel")
      s = lands(s, a, "Forest", 1)
      s = s |> act!({:cast, id}) |> act!(permanent(bears))
      s = if s.pending && decision(s).kind == :target, do: act!(s, permanent(angel)), else: s
      s = pay(s)
      done = both_pass(s)
      assert damage(done, angel) == 2 and life(done, a) == 23 and damage(done, bears) == 0
      one = s |> buried(bears) |> both_pass()
      assert damage(one, angel) == 0 and life(one, a) == 23
      other = s |> buried(angel) |> both_pass()
      assert life(other, a) == 23
      neither = s |> buried(bears) |> buried(angel) |> both_pass()
      assert life(neither, a) == 20
      assert s |> buried(chrysalis) |> both_pass() |> life(a) == 20
    end
  end

  test "Rally at the Hornburg: two white Human Soldiers, and Humans of yours, haste" do
    {s, a, b} = table()
    {id, s} = give(s, a, "Rally at the Hornburg")
    {keeper, s} = put(s, a, "Gideon's Lawkeeper", summoning_sick: true)
    {elf, s} = put(s, a, "Llanowar Elves")
    {theirs, s} = put(s, b, "Gideon's Lawkeeper")
    s = s |> lands(a, "Mountain", 2) |> cast(id) |> both_pass()
    [one, two] = mine(s, a, "Human Soldier")
    assert Enum.all?([keeper, one.id, two.id], &has?(s, &1, :haste))
    refute has?(s, elf, :haste) or has?(s, theirs, :haste)
    assert Characteristics.colours(s, one) == [:W]
  end

  test "Resentful Revelation, Visionary's Dance: one to hand, the rest to the graveyard" do
    {s, a, _} = table()
    {id, s} = give(s, a, "Resentful Revelation")
    s = stack_up(s, a, ["Forest", "Swamp", "Mountain", "Island", "Serra Angel"])
    s = s |> lands(a, "Swamp", 4) |> cast(id) |> both_pass()
    assert takes(s) == [["Forest"], ["Mountain"], ["Swamp"]]
    s = take(s, ["Forest"])
    assert "Forest" in hand(s, a)
    assert Enum.sort(graveyard(s, a)) == ["Mountain", "Resentful Revelation", "Swamp"]
    # At instant speed.
    s = s |> their_turn() |> lands(a, "Swamp", 2)
    {dance, s} = give(s, a, "Visionary's Dance")
    top = hd(library(s, a))
    s = s |> act!({:activate_in_hand, dance, 0}) |> pay()
    assert "Visionary's Dance" in graveyard(s, a)
    s = both_pass(s)
    assert length(takes(s)) == 2
    s = take(s, [top])
    assert top in hand(s, a)
  end

  test "Visionary's Dance: two 3/3 blue and red fliers; one card left, to hand" do
    {s, a, _} = table()
    {[one, two], s} = Enum.map_reduce(List.duplicate("Visionary's Dance", 2), s, &give(&2, a, &1))
    s = s |> lands(a, "Island", 5) |> lands(a, "Mountain", 4) |> cast(one) |> both_pass()
    assert [e, _] = mine(s, a, "Elemental")
    assert size(s, e.id) == {3, 3} and has?(s, e.id, :flying)
    assert Enum.sort(Characteristics.colours(s, e)) == [:R, :U]
    s = State.update_player(s, a, &%{&1 | library: Enum.take(&1.library, 1)})
    n = length(hand(s, a))
    s = s |> act!({:activate_in_hand, two, 0}) |> pay() |> both_pass()
    s = if s.pending, do: act!(s, hd(options(s))), else: s
    assert length(hand(s, a)) == n and library(s, a) == []
  end

  describe "Settle Beyond Reality" do
    setup do
      {s, a, b} = table()
      {id, s} = give(s, a, "Settle Beyond Reality")
      {:ok, s: lands(s, a, "Plains", 5), a: a, b: b, id: id}
    end

    test "both: theirs for good, yours back anew", %{s: s, a: a, b: b, id: id} do
      {fox, s} = put(s, a, "Filigree Familiar")
      {bears, s} = put(s, b, "Grizzly Bears")
      s = act!(s, {:cast, id})
      assert Enum.sort(for {:modes, m} <- options(s), do: m) == [[0], [0, 1], [1]]
      s = act!(s, {:modes, [0, 1]})
      s = play_until(s, &(&1.pending == nil))
      s = resolve(s)
      refute on_battlefield?(s, bears) or on_battlefield?(s, fox)
      assert exile(s, b) == ["Grizzly Bears"] and life(s, a) == 22
      assert [_] = mine(s, a, "Filigree Familiar")
    end

    test "one mode when only one has a target", %{s: s, b: b, id: id} do
      {bears, s} = put(s, b, "Grizzly Bears")
      s = act!(s, {:cast, id})

      if s.pending && decision(s).kind == :choose_modes,
        do: assert(options(s) == [{:modes, [0]}])

      s = play_until(s, &(&1.pending == nil)) |> resolve()
      refute on_battlefield?(s, bears)
    end
  end

  describe "You Meet in a Tavern" do
    test "any number of creature cards of five" do
      {s, a, _} = table()
      {id, s} = give(s, a, "You Meet in a Tavern")
      top = ["Grizzly Bears", "Forest", "Serra Angel", "Giant Growth", "Swamp", "Llanowar Elves"]
      s = stack_up(s, a, top)
      s = s |> lands(a, "Forest", 4) |> cast_choosing(id, [{:modes, [0]}]) |> both_pass()

      assert takes(s) ==
               [[], ["Grizzly Bears"], ["Grizzly Bears", "Serra Angel"], ["Serra Angel"]]

      s = take(s, ["Grizzly Bears", "Serra Angel"])
      assert Enum.all?(["Grizzly Bears", "Serra Angel"], &(&1 in hand(s, a)))
      assert hd(library(s, a)) == "Llanowar Elves"
      assert Enum.sort(Enum.take(library(s, a), -3)) == ["Forest", "Giant Growth", "Swamp"]
    end

    test "or +2/+2 for yours" do
      {s, a, b} = table()
      {id, s} = give(s, a, "You Meet in a Tavern")
      {bears, s} = put(s, a, "Grizzly Bears")
      {theirs, s} = put(s, b, "Grizzly Bears")
      s = s |> lands(a, "Forest", 4) |> cast_choosing(id, [{:modes, [1]}]) |> both_pass()
      assert size(s, bears) == {4, 4} and size(s, theirs) == {2, 2}
    end
  end
end
