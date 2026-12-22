defmodule Doppelgang.CardAuditP2CreaturesTest do
  # Creatures of the Pauper Cube held against their official text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.CardAudit
  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp no_hand(s, p), do: State.update_player(s, p, &%{&1 | hand: []})
  defp tokens(s, p), do: for(o <- s.battlefield, o.token, o.controller == p, do: o)
  defp exile(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)

  # Casts it with ten of each land; stops with its first trigger on the stack or asked for.
  defp enters(s, p, name) do
    {id, s} = give(s, p, name)
    s = s |> rich(p, 4) |> cast(id)
    s = pass_until(s, &(mine(&1, p, name) != []))
    {hd(mine(s, p, name)).id, s}
  end

  defp abilities(s, id), do: for({:activate, ^id, i} <- options(s), i > 0, do: i)

  defp token(s, o) do
    %{
      name: o.card.name,
      colours: Characteristics.colours(s, o),
      types: Enum.sort(Characteristics.types(s, o)),
      subtypes: Characteristics.subtypes(s, o),
      size: Characteristics.power_toughness(s, o)
    }
  end

  describe "enters: tokens, treasure, surveil, endure" do
    test "Wreckage Wickerfolk and Rubblebelt Maverick surveil 2" do
      for name <- ["Wreckage Wickerfolk", "Rubblebelt Maverick"] do
        {s, a, _} = table()
        {x, s} = on_top(s, a, "Doom Blade")
        {y, s} = on_top(s, a, "Quick Study")
        {_, s} = enters(s, a, name)
        s = settle(s)
        assert {:surveil, [x], [y]} in options(s)
        assert {:surveil, [x, y], []} in options(s)
        s = act!(s, {:surveil, [], [y, x]})
        assert Enum.sort(graveyard(s, a)) == ["Doom Blade", "Quick Study"]
      end
    end

    test "Rubblebelt Maverick's counter from the graveyard, on either player's, once, sorcery" do
      {s, a, b} = table()
      {m, s} = in_graveyard(s, a, "Rubblebelt Maverick")
      {bears, s} = put(s, b, "Grizzly Bears")
      s = lands(s, a, "Forest", 1)
      option = {:activate_in_graveyard, m, 0}
      refute option in options(pass_until(s, at(2, :main1)))
      s = s |> act!(option) |> act!(permanent(bears)) |> pay()
      assert exile(s, a) == ["Rubblebelt Maverick"]
      assert s |> finish() |> counters(bears, :p1p1) == 1
    end

    test "Mother Bear's two Bears; Bramble Wurm's 5 life twice, the second at instant speed" do
      {s, a, _} = table()
      {bear, s} = in_graveyard(s, a, "Mother Bear")
      {wurm, s} = in_graveyard(s, a, "Bramble Wurm")
      s = lands(s, a, "Forest", 6)
      bears = s |> act!({:activate_in_graveyard, bear, 0}) |> pay() |> finish()

      assert [%{colours: [:G], size: {2, 2}, subtypes: [:bear], types: [:creature]} = t, t] =
               for(o <- tokens(bears, a), do: token(bears, o))

      later = pass_until(s, at(2, :main1))
      refute {:activate_in_graveyard, bear, 0} in options(later)
      later = if later.priority == a, do: later, else: act!(later, :pass)
      later = later |> act!({:activate_in_graveyard, wurm, 0}) |> pay() |> finish()
      assert life(later, a) == 25 and exile(later, a) == ["Bramble Wurm"]
      {id, s} = enters(s, a, "Bramble Wurm")
      s = finish(s)
      assert life(s, a) == 25 and size(s, id) == {7, 6}
      assert has?(s, id, :reach) and has?(s, id, :trample)
    end

    test "Nest Invader's Spawn and Jewel Thief's Treasure make mana" do
      {s, a, _} = table()
      {_, s} = enters(s, a, "Nest Invader")
      s = finish(s)
      assert [spawn] = tokens(s, a)

      assert %{colours: [], size: {0, 1}, subtypes: [:eldrazi, :spawn], types: [:creature]} =
               token(s, spawn)

      {s, a, _} = table()
      {_, s} = enters(s, a, "Jewel Thief")
      s = finish(s)
      assert [treasure] = tokens(s, a)
      assert treasure.card.name == "Treasure" and not treasure.tapped
    end

    test "Fortress Kin-Guard: a counter, or a white 1/1 Spirit; only the Spirit once it's gone" do
      {s, a, _} = table()
      {id, s} = enters(s, a, "Fortress Kin-Guard")
      asked = settle(s)
      assert options(asked) == [:counters, :token]
      assert asked |> act!(:counters) |> finish() |> size(id) == {2, 3}
      s1 = asked |> act!(:token) |> finish()

      assert [%{colours: [:W], size: {1, 1}, subtypes: [:spirit]}] =
               for(o <- tokens(s1, a), do: token(s1, o))

      [spirit] = tokens(s1, a)
      refute has?(s1, spirit.id, :flying)
      assert [_] = s |> buried(id) |> finish() |> tokens(a)
    end
  end

  describe "enters: tapping, returning, detaining" do
    test "Harrier Strix must tap something, a tapped one too; loots" do
      {s, a, b} = table()
      {land, s} = put(s, b, "Forest")
      {strix, s} = enters(s, a, "Harrier Strix")
      assert decision(s).kind == :target and permanent(strix) in options(s)
      s = s |> act!(permanent(land)) |> finish()
      assert State.permanent(s, land).tapped
      s = s |> no_hand(a) |> activate(strix, 0) |> finish()
      assert hand(s, a) == [] and graveyard(s, a) == ["Plains"]
    end

    test "Pestermite: taps, untaps or neither; at instant speed" do
      {s, a, b} = table()
      {bears, s} = put(s, b, "Grizzly Bears")
      s = pass_until(s, at(2, :main1))
      {mite, s} = give(s, a, "Pestermite")
      s = s |> lands(a, "Island", 3) |> pass_until(&(&1.priority == a))

      s =
        s |> cast(mite) |> pass_until(&(&1.pending != nil)) |> act!(permanent(bears)) |> settle()

      no = s |> act!(:no) |> finish()
      refute State.permanent(no, bears).tapped
      s = act!(s, :yes)
      assert Enum.sort(options(s)) == [:tap, :untap]
      s = s |> act!(:tap) |> finish()
      assert State.permanent(s, bears).tapped
    end

    test "Man-o'-War takes itself with nothing else there; an owner's hand" do
      {s, a, b} = table()
      {id, s} = enters(s, a, "Man-o'-War")
      s = if s.pending, do: act!(s, permanent(id)), else: s
      assert "Man-o'-War" in (s |> finish() |> hand(a))

      {s, a, b} = {elem(table(), 0), a, b}
      {stolen, s} = put(s, a, "Grizzly Bears", owner: b)
      {_, s} = enters(s, a, "Man-o'-War")
      s = s |> act!(permanent(stolen)) |> finish()
      assert "Grizzly Bears" in hand(s, b)
    end

    test "Dinrova Horror: any permanent, its owner then discards one of their choice" do
      {s, a, b} = table()
      {forest, s} = put(s, b, "Forest")
      {_, s} = enters(s, a, "Dinrova Horror")
      s = act!(s, permanent(forest))
      only = s |> no_hand(b) |> finish()
      assert {hand(only, b), graveyard(only, b)} == {[], ["Forest"]}
      {blade, s} = give(s, b, "Doom Blade")
      s = settle(s)
      assert decision(s).player == b and {:discard, blade} in options(s)
    end

    test "Dinrova Horror: an illegal target, no discard; a token's controller discards still" do
      {s, a, b} = table()
      {bears, s} = put(s, b, "Grizzly Bears")
      {_, s} = enters(s, a, "Dinrova Horror")
      s = act!(s, permanent(bears))
      n = length(hand(s, b))
      assert s |> buried(bears) |> finish() |> hand(b) |> length() == n
      token = State.update_permanent(s, bears, &%{&1 | token: true})
      token = finish(token)
      assert length(hand(token, b)) == n - 1 and "Grizzly Bears" not in hand(token, b)
    end

    test "Lyev Skyknight: no attack, block nor ability, mana too, until your next turn" do
      {s, a, b} = table()
      {elf, s} = put(s, b, "Priest of Titania")
      {bears, s} = put(s, b, "Grizzly Bears")
      {forest, s} = put(s, b, "Forest")
      {own, s} = put(s, a, "Priest of Titania")
      {_, s} = enters(s, a, "Lyev Skyknight")
      refute permanent(forest) in options(s) or permanent(own) in options(s)
      s = s |> act!(permanent(elf)) |> finish()
      {_, s} = give(s, b, "Experiment One")
      assert Doppelgang.Mana.sources(s, b) |> Enum.map(&elem(&1, 0)) == [forest]
      attacks = pass_until(s, &(&1.turn == 2 and &1.step == :declare_attackers))
      assert options(attacks) == [{:attack, bears}, :done]
      later = pass_until(s, at(3, :main1))
      assert elf in Enum.map(Doppelgang.Mana.sources(later, b), &elem(&1, 0))
    end
  end

  describe "enters: graveyards" do
    test "Gravedigger may, and Ardent Elementalist does, return one of yours" do
      {s, a, b} = table()
      {bears, s} = in_graveyard(s, a, "Grizzly Bears")
      {blade, s} = in_graveyard(s, a, "Doom Blade")
      {theirs, s} = in_graveyard(s, b, "Grizzly Bears")
      {_, g} = enters(s, a, "Gravedigger")
      refute Enum.any?([blade, theirs], &about?(g, &1))
      g = g |> pick("Grizzly Bears") |> settle()
      assert g |> act!(:no) |> graveyard(a) |> Enum.sort() == ["Doom Blade", "Grizzly Bears"]
      assert g |> act!(:yes) |> finish() |> graveyard(a) == ["Doom Blade"]
      {_, e} = enters(s, a, "Ardent Elementalist")
      refute about?(e, bears)
      e = e |> pick("Doom Blade") |> finish()
      assert graveyard(e, a) == ["Grizzly Bears"] and "Doom Blade" in hand(e, a)
    end

    test "Bone Picker: {B} once any creature has died this turn, tokens and theirs too" do
      {s, a, b} = table()
      {bears, s} = put(s, b, "Grizzly Bears", token: true)
      {picker, s} = give(s, a, "Bone Picker")
      s = lands(s, a, "Swamp", 1)
      refute {:cast, picker} in options(s)
      s = buried(s, bears)
      s = s |> cast(picker) |> finish()
      [%{id: id}] = mine(s, a, "Bone Picker")
      assert has?(s, id, :flying) and has?(s, id, :deathtouch)
    end
  end

  describe "Loathsome Curator" do
    setup do
      {s, a, b} = table()
      {small, s} = put(s, b, "Jewel Thief")
      {big, s} = put(s, b, "Gravedigger")
      {fodder, s} = put(s, a, "Grizzly Bears")
      {id, s} = enters(s, a, "Loathsome Curator")
      %{s: s, a: a, b: b, small: small, big: big, fodder: fodder, id: id}
    end

    test "exploiting a creature, itself too, destroys one of theirs of mana value 3 or less", c do
      s = settle(c.s)
      assert Enum.sort(options(s)) |> length() == 3
      assert s |> act!(:decline) |> finish() |> on_battlefield?(c.small)

      for id <- [c.fodder, c.id] do
        t = s |> act!({:sacrifice, id}) |> play_until(&(&1.pending != nil or &1.stack == []))
        refute permanent(c.big) in options(t)
        t = if t.pending, do: act!(t, permanent(c.small)), else: t
        t = finish(t)
        refute on_battlefield?(t, c.small) or on_battlefield?(t, id)
      end
    end

    test "gone before exploit resolves, a sacrifice brings nothing", c do
      s = c.s |> buried(c.id) |> settle() |> act!({:sacrifice, c.fodder}) |> finish()
      assert on_battlefield?(s, c.small) and not on_battlefield?(s, c.fodder)
    end
  end

  describe "Raffine's Informant" do
    test "a counter for a nonland card only; connives even when gone" do
      {s, a, _} = table()
      {id, s} = enters(no_hand(s, a), a, "Raffine's Informant")
      {blade, s} = give(s, a, "Doom Blade")
      asked = settle(s)
      assert length(hand(asked, a)) == 2
      assert asked |> act!({:discard, blade}) |> finish() |> size(id) == {3, 2}
      land = Enum.find(options(asked), &(&1 != {:discard, blade}))
      assert asked |> act!(land) |> finish() |> size(id) == {2, 1}
      gone = s |> buried(id) |> settle() |> act!({:discard, blade}) |> finish()
      assert hand(gone, a) == ["Plains"]
      assert Enum.sort(graveyard(gone, a)) == ["Doom Blade", "Raffine's Informant"]
    end
  end

  describe "prepared" do
    test "Spellbook Seeker: Careful Study once, at sorcery speed; not from a graveyard" do
      {s, a, _} = table()
      {id, s} = enters(s, a, "Spellbook Seeker")
      s = s |> finish() |> no_hand(a)
      assert [option] = for({:cast_with, _, _} = o <- options(s), do: o)
      theirs = pass_until(s, &(&1.turn == 2 and &1.step == :main1 and &1.priority == a))
      refute Enum.any?(options(theirs), &match?({:cast_with, _, _}, &1))
      s = s |> act!(option) |> pay()
      refute State.permanent(s, id).prepared
      s = finish(s)
      assert length(graveyard(s, a)) == 2 and hand(s, a) == []
      refute Enum.any?(options(s), &match?({:cast_with, _, _}, &1))
      # Not castable once the creature has left.
      {s, a, _} = table()
      {id, s} = enters(s, a, "Spellbook Seeker")
      s = s |> finish() |> buried(id)
      refute Enum.any?(options(s), &match?({:cast_with, _, _}, &1))
    end

    test "Emergency Phytomedic: from {G} or {W}; a counter and a life; no target, no life" do
      {s, a, b} = table()
      {id, s} = give(s, a, "Emergency Phytomedic")
      s = s |> lands(a, "Plains", 2) |> cast(id) |> finish()
      [%{id: id}] = mine(s, a, "Emergency Phytomedic")
      {bears, s} = put(s, b, "Grizzly Bears")
      [option] = for({:cast_with, _, _} = o <- options(s), do: o)
      s = s |> act!(option) |> act!(permanent(bears)) |> pay()
      done = finish(s)
      assert life(done, a) == 21 and size(done, bears) == {3, 3}
      gone = s |> buried(bears) |> finish()
      assert life(gone, a) == 20 and not State.permanent(gone, id).prepared
    end
  end

  describe "Riling Dawnbreaker" do
    test "+1/+0 for another at the beginning of its controller's combat" do
      {s, a, _} = table()
      {dragon, s} = put(s, a, "Riling Dawnbreaker")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = pass_until(s, &(&1.pending != nil or &1.step == :end_of_combat))
      assert s.step == :beginning_of_combat
      assert options(s) == [permanent(bears)] and dragon != bears
      s = s |> act!(permanent(bears)) |> finish()
      assert size(s, bears) == {3, 2}
    end

    test "Signaling Roar: a white Soldier, the card shuffled in; countered, the graveyard" do
      {s, a, b} = table()
      {id, s} = give(s, a, "Riling Dawnbreaker")
      s = s |> lands(a, "Plains", 2) |> act!({:cast_with, id, :omen}) |> pay()
      n = length(State.player(s, a).library)
      {soul, c} = s |> lands(b, "Island", 2) |> give(b, "Remove Soul")
      c = act!(c, :pass)
      refute {:cast, soul} in options(c)
      {spell, c} = give(c, b, "Phantom Interference")
      c = c |> act!({:cast, spell})
      c = play_until(c, &(&1.pending == nil), fn d -> List.last(d.options) end)
      assert c |> finish(&no/1) |> graveyard(a) == ["Riling Dawnbreaker"]
      s = finish(s)
      assert length(State.player(s, a).library) == n + 1 and graveyard(s, a) == []

      assert [%{colours: [:W], size: {2, 2}, subtypes: [:soldier]}] =
               for(o <- tokens(s, a), do: token(s, o))
    end
  end

  describe "Snapping Voidcraw" do
    test "colourless everywhere; {C}{C}; {C} of its cost only from colourless mana" do
      {s, a, _} = table()
      {id, s} = put(s, a, "Snapping Voidcraw")
      {in_hand, s} = give(s, a, "Snapping Voidcraw")
      assert Characteristics.colours(s, State.permanent(s, id)) == []
      card = Enum.find(State.hand(s, a), &(&1.id == in_hand))
      assert Characteristics.colours(s, card) == []
      s = lands(s, a, "Island", 4)
      assert abilities(s, id) == []
      {_, s} = put(s, a, "Desert")
      s = no_hand(s, a) |> activate(id, 1) |> finish()
      assert length(hand(s, a)) == 1 and State.permanent(s, id).tapped
    end
  end

  describe "Priest of Titania" do
    test "each Elf, theirs too; one mana ability" do
      {s, a, b} = table()
      {priest, s} = put(s, a, "Priest of Titania")
      {_, s} = put(s, b, "Entourage of Trest")
      {_, s} = put(s, a, "Goblin Motivator")
      {bear, s} = give(s, a, "Mother Bear")
      s = s |> act!({:cast, bear}) |> pay() |> finish()
      assert State.permanent(s, priest).tapped and length(mine(s, a, "Mother Bear")) == 1
    end
  end

  describe "Entourage of Trest" do
    test "monarch; blocks two while its controller is" do
      {s, a, b} = table()
      {id, s} = enters(s, a, "Entourage of Trest")
      s = finish(s)
      assert s.monarch == a
      {[x, y, z], s} = put_all(s, b, List.duplicate("Grizzly Bears", 3))
      s = no_hand(s, a)
      s = pass_until(s, &(&1.turn == 2 and &1.step == :declare_attackers))
      assert length(hand(s, a)) == 1
      s = attack(s, [x, y, z])
      other = %{s | monarch: b}
      other = act!(other, {:block, id, x})
      refute {:block, id, y} in options(other)
      s = s |> act!({:block, id, x}) |> act!({:block, id, y})
      refute {:block, id, z} in options(s)
      s = act!(s, :done)
      # Its 4 damage divided among the two; the third makes b the monarch.
      s =
        play_until(s, &(&1.step == :main2), fn d ->
          Enum.find(d.options, hd(d.options), &(&1 == {:assign, [{x, 2}, {y, 2}]}))
        end)

      assert s.monarch == b and life(s, a) == 18
      refute on_battlefield?(s, x) or on_battlefield?(s, y)
    end
  end

  describe "Urban Daggertooth" do
    test "damage from two at once proliferates once: any kinds, players too" do
      {s, a, b} = table()
      {id, s} = put(s, a, "Urban Daggertooth")
      {[x, y], s} = put_all(s, b, ["Goblin Motivator", "Harrier Strix"])
      {both, s} = put(s, a, "Pinnacle Kill-Ship", counters: %{charge: 1, p1p1: 1})
      {wurm, s} = put(s, b, "Bramble Wurm", counters: %{m1m1: 1})
      s = State.update_player(s, b, &%{&1 | poison: 1})
      s = s |> to_attacks() |> attack([id]) |> block([{x, id}, {y, id}])
      s = play_until(s, &(&1.stack != [] or asked?(&1, :proliferate)))
      assert length(s.stack) == 1
      s = play_until(s, &asked?(&1, :proliferate))
      assert {:proliferate, {:permanent, wurm}} in options(s) or length(options(s)) >= 4

      s =
        Enum.reduce(1..3, s, fn _, s -> act!(s, hd(options(s))) end)
        |> then(&if &1.pending, do: act!(&1, :done), else: &1)

      assert {counters(s, both, :charge), counters(s, both, :p1p1)} == {2, 2}
      assert counters(s, wurm, :m1m1) == 2
      assert State.player(s, b).poison == 2
    end
  end

  test "Wildfire Elemental: each noncombat damage to an opponent, +1/+0 for all of yours" do
    {s, a, b} = table()
    {wild, s} = put(s, a, "Wildfire Elemental")
    {sling, s} = put(s, a, "Fireslinger")
    {rats, s} = put(s, a, "Crypt Rats")
    {theirs, s} = put(s, b, "Grizzly Bears")
    s = s |> activate(sling, 0, [player(b)]) |> finish()
    assert {size(s, wild), size(s, sling), size(s, theirs)} == {{4, 3}, {2, 1}, {2, 2}}
    assert {life(s, a), life(s, b)} == {19, 19}
    # Combat damage doesn't.
    s = s |> to_attacks() |> attack([rats])
    s = if decision(s).kind == :block, do: act!(s, :done), else: s
    s = finish_combat(s)
    assert size(s, wild) == {3, 3}
  end
end
