defmodule Doppelgang.CardAuditP3CreaturesTest do
  # The Pauper Cube's creatures, against their official rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{CardAudit, Scenario, Table}

  alias Doppelgang.{Characteristics, State}

  defp subtypes(s, id), do: Characteristics.subtypes(s, State.permanent(s, id))
  defp exile(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp activations(s, id), do: for({:activate, ^id, i} <- options(s), do: i)
  defp count(s, id, n), do: State.update_permanent(s, id, &%{&1 | counters: %{p1p1: n}})

  describe "+1/+1 counters give keywords" do
    test "Gnarlid Colony: kicked or not, trample to yours with a counter" do
      {s, a, b} = table()
      {bears, s} = put(s, a, "Grizzly Bears")
      {theirs, s} = put(s, b, "Grizzly Bears")
      {plain, s} = give(s, a, "Gnarlid Colony")
      {kicked, s} = give(s, a, "Gnarlid Colony")
      s = lands(s, a, "Forest", 7)
      s = s |> cast_choosing(plain, [:no_kick]) |> both_pass()
      [%{id: one}] = mine(s, a, "Gnarlid Colony")
      assert size(s, one) == {2, 2}
      refute has?(s, one, :trample)
      s = s |> act!({:cast, kicked})
      s = if s.pending && decision(s).kind == :kicker, do: act!(s, :kick), else: s
      s = s |> pay() |> both_pass()
      [two] = for o <- mine(s, a, "Gnarlid Colony"), o.id != one, do: o.id
      assert size(s, two) == {4, 4} and has?(s, two, :trample)
      s = s |> count(bears, 1) |> count(theirs, 1)
      assert has?(s, bears, :trample)
      refute has?(s, theirs, :trample)
    end

    test "Ainok Bond-Kin: outlast taps, as a sorcery, not while summoning sick" do
      {s, a, _} = table()
      {kin, s} = put(s, a, "Ainok Bond-Kin")
      {new, s} = put(s, a, "Ainok Bond-Kin", summoning_sick: true)
      {bears, s} = put(s, a, "Grizzly Bears")
      s = lands(s, a, "Plains", 2)
      assert activations(s, new) == []
      s = activate(s, kin, 0)
      assert activations(s, new) == []
      s = both_pass(s)
      assert size(s, kin) == {3, 2} and has?(s, kin, :first_strike)
      refute has?(s, bears, :first_strike)
      assert State.permanent(s, kin).tapped
      assert has?(count(s, bears, 1), bears, :first_strike)
    end

    test "Inspiring Paladin: on your turn only" do
      {s, a, _} = table()
      {[paladin, bears], s} = put_all(s, a, ["Inspiring Paladin", "Grizzly Bears"])
      assert has?(s, paladin, :first_strike)
      refute has?(s, bears, :first_strike)
      s = count(s, bears, 1)
      assert has?(s, bears, :first_strike)
      s = pass_until(s, at(2, :main1))
      refute has?(s, bears, :first_strike) or has?(s, paladin, :first_strike)
    end
  end

  test "Judge's Familiar: an instant or sorcery, {1} or nothing; white or blue mana" do
    {s, a, b} = table()
    {familiar, s} = put(s, b, "Judge's Familiar")
    {strike, s} = give(s, a, "Lightning Strike")
    {bears, s} = give(s, a, "Grizzly Bears")
    s = lands(s, a, "Mountain", 3) |> lands(a, "Forest", 1)
    # Not a creature spell.
    refute s |> cast(bears) |> act!(:pass) |> about?(familiar)
    s = s |> cast(strike, [{:player, b}]) |> act!(:pass)
    [%{id: spell}] = s.stack
    s = s |> act!({:activate, familiar, 0}) |> act!({:target, {:spell, spell}})
    assert graveyard(s, b) == ["Judge's Familiar"]
    s = both_pass(s)
    assert decision(s).kind == :pay_unless and decision(s).player == a
    paid = s |> act!(yes(decision(s)))
    paid = if paid.pending, do: act!(paid, yes(decision(paid))), else: paid
    assert life(both_pass(paid), b) == 17
    s = act!(s, :decline)
    assert s.stack == [] and life(s, b) == 20
    {f, s} = give(s, a, "Judge's Familiar")
    refute {:cast, f} in options(s)
    assert {:cast, f} in options(lands(s, a, "Island", 1))
  end

  describe "Krosan Tusker" do
    test "the search first, then the card; the search is optional" do
      {s, a, _} = table()
      {tusker, s} = give(s, a, "Krosan Tusker")
      s = lands(s, a, "Forest", 3)
      {_, s} = on_top(s, a, "Canyon Slough")
      {_, s} = on_top(s, a, "Mountain")
      n = length(hand(s, a))
      s = s |> act!({:activate_in_hand, tusker, 0}) |> pay()
      assert graveyard(s, a) == ["Krosan Tusker"] and length(s.stack) == 2
      s = both_pass(s)
      assert decision(s).kind == :may
      no = s |> act!(:no)
      assert length(hand(no, a)) == n - 1 and length(no.stack) == 1
      assert "Mountain" in hand(both_pass(no), a)
      s = act!(s, :yes)
      assert decision(s).kind == :search
      # Basic lands only.
      refute "Canyon Slough" in offered(s)
      s = pick(s, "Mountain")
      assert "Mountain" in hand(s, a) and length(s.stack) == 1
      assert length(hand(both_pass(s), a)) == n + 1
    end
  end

  describe "Hero of the Pride" do
    test "once a spell, before it, for the creatures there then; not for an ability or a copy" do
      {s, a, b} = table()
      {[hero, bears], s} = put_all(s, a, ["Hero of the Pride", "Grizzly Bears"])
      {growth, s} = give(s, a, "Giant Growth")
      {other, s} = give(s, a, "Giant Growth")
      s = lands(s, a, "Forest", 2)
      assert s |> cast(other, [{:permanent, bears}]) |> Map.get(:stack) |> length() == 1
      s = cast(s, growth, [{:permanent, hero}])
      assert length(s.stack) == 2
      s = both_pass(s)
      assert size(s, hero) == {3, 2} and size(s, bears) == {3, 2}
      {late, s} = put(s, a, "Serra Angel")
      assert size(s, late) == {4, 4}
      s = both_pass(s)
      assert size(s, hero) == {6, 5}
      # An opponent's spell.
      {strike, s} = give(s, b, "Lightning Strike")
      s = s |> lands(b, "Mountain", 2) |> act!(:pass) |> cast(strike, [{:permanent, hero}])
      assert length(s.stack) == 1
    end
  end

  test "Witty Roastmaster: another creature of yours, a token too; not itself" do
    {s, a, b} = table()
    {id, s} = give(s, a, "Witty Roastmaster")
    s = s |> lands(a, "Mountain", 3) |> cast(id) |> resolve()
    assert life(s, b) == 20
    {alarm, s} = give(s, a, "Raise the Alarm")
    s = s |> lands(a, "Plains", 2) |> cast(alarm) |> resolve()
    assert life(s, b) == 18 and length(mine(s, a, "Soldier")) == 2
  end

  test "Faithful Watchdog: three counters, vigilance" do
    {s, a, _} = table()
    {id, s} = give(s, a, "Faithful Watchdog")
    s = s |> lands(a, "Plains", 1) |> lands(a, "Forest", 1) |> cast(id) |> resolve()
    [%{id: id}] = mine(s, a, "Faithful Watchdog")
    assert size(s, id) == {3, 3} and has?(s, id, :vigilance)
  end

  describe "Peregrine Drake" do
    test "up to five lands" do
      {s, a, _} = table()
      {drake, s} = give(s, a, "Peregrine Drake")
      s = lands(s, a, "Island", 5) |> cast(drake) |> resolve()
      assert Enum.all?(mine(s, a, "Island"), &(not &1.tapped))
    end

    test "with more tapped, which five" do
      {s, a, _} = table()
      {drake, s} = give(s, a, "Peregrine Drake")
      s = lands(s, a, "Island", 5)
      s = Enum.reduce(1..2, s, fn _, s -> elem(put(s, a, "Forest", tapped: true), 1) end)
      s = s |> cast(drake) |> both_pass() |> both_pass()
      assert decision(s).kind == :untap_lands
      s = act!(s, hd(options(s)))
      assert Enum.count(s.battlefield, & &1.tapped) == 2
    end
  end

  describe "adventures" do
    test "Rimrock Knight: Boulder Rush at instant speed, then the Knight, which can't block" do
      {s, a, b} = table()
      {knight, s} = give(s, a, "Rimrock Knight")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = lands(s, a, "Mountain", 3)
      s = s |> cast_with(knight, :adventure, [permanent(bears)]) |> both_pass()
      assert size(s, bears) == {4, 2} and exile(s, a) == ["Rimrock Knight"]
      [card] = State.player(s, a).exile
      s = s |> cast_with(card.id, :on_adventure) |> both_pass()
      [%{id: id}] = mine(s, a, "Rimrock Knight")
      {attacker, s} = put(s, b, "Grizzly Bears")
      s = pass_until(s, at(2, :declare_attackers))
      s = s |> act!({:attack, attacker}) |> act!(:done)
      s = pass_until(s, &((&1.pending && decision(&1).kind == :block) || &1.step == :main2))
      refute {:block, id, attacker} in options(s)
      assert {:block, bears, attacker} in options(s)
    end

    test "Boulder Rush without its target: the graveyard" do
      {s, a, _} = table()
      {knight, s} = give(s, a, "Rimrock Knight")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = s |> lands(a, "Mountain", 1) |> cast_with(knight, :adventure, [permanent(bears)])
      s = s |> buried(bears) |> both_pass()
      assert "Rimrock Knight" in graveyard(s, a) and exile(s, a) == []
    end

    test "Faerie Guidemother: Gift of the Fae is a sorcery; any creature" do
      {s, a, b} = table()
      {fae, s} = give(s, a, "Faerie Guidemother")
      {bears, s} = put(s, b, "Grizzly Bears")
      s = lands(s, a, "Plains", 3)
      other = s |> pass_until(at(2, :main1)) |> act!(:pass)
      refute {:cast_with, fae, :adventure} in options(other)
      s = s |> cast_with(fae, :adventure, [permanent(bears)]) |> both_pass()
      assert size(s, bears) == {4, 3} and has?(s, bears, :flying)
      [card] = State.player(s, a).exile
      s = s |> cast_with(card.id, :on_adventure) |> both_pass()
      assert [_] = mine(s, a, "Faerie Guidemother")
      gone = pass_until(s, at(2, :main1))
      assert size(gone, bears) == {2, 2}
    end
  end

  describe "Writhing Chrysalis" do
    test "colourless; two Spawn even if it's countered; a counter for each sacrificed" do
      {s, a, b} = table()
      {id, s} = give(s, a, "Writhing Chrysalis")
      s = s |> lands(a, "Forest", 2) |> lands(a, "Mountain", 2) |> cast(id)
      assert length(s.stack) == 2
      assert Enum.all?(s.stack, &(Doppelgang.Card.colours(&1.card) == []))
      s = both_pass(s)
      assert length(mine(s, a, "Eldrazi Spawn")) == 2 and mine(s, a, "Writhing Chrysalis") == []
      s = both_pass(s)
      [%{id: id}] = mine(s, a, "Writhing Chrysalis")
      assert has?(s, id, :reach) and size(s, id) == {2, 3}
      {seer, s} = give(s, a, "Rally at the Hornburg")
      s = lands(s, a, "Mountain", 0)
      # Both sacrificed for mana while casting a spell.
      refute {:cast, seer} in options(s)
      s = lands(s, a, "Mountain", 1)
      [one | _] = mine(s, a, "Eldrazi Spawn")
      s = s |> act!({:cast, seer}) |> act!({:activate, one.id, 0})
      [_, mountain] = for {:activate, m, 0} <- options(act!(s, {:pay, :C})), do: m
      s = s |> act!({:pay, :C}) |> act!({:activate, mountain, 0})
      s = pay(s)
      s = s |> resolve()
      assert counters(s, id, :p1p1) == 1
      # An opponent's isn't yours.
      {theirs, s} = put(s, b, "Writhing Chrysalis")
      [two] = mine(s, a, "Eldrazi Spawn")
      {feeder, s} = put(s, a, "Carrion Feeder")
      s = s |> act!({:activate, feeder, 0}) |> act!({:sacrifice, two.id}) |> resolve()
      assert counters(s, id, :p1p1) == 2 and counters(s, theirs, :p1p1) == 0
    end
  end

  test "Zephyr Winder: untaps up to one creature when it hits a player" do
    {s, a, _} = table()
    {[winder, bears], s} = put_all(s, a, ["Zephyr Winder", "Grizzly Bears"])
    s = s |> to_attacks() |> attack([winder, bears])
    s = play_until(s, &asked?(&1, :target))
    assert Enum.any?(options(s), &(&1 in [:done, :none, :no_target])), inspect(options(s))
    s = s |> act!(permanent(bears)) |> both_pass()
    refute State.permanent(s, bears).tapped
  end

  describe "Underworld Rage-Hound" do
    test "must attack; escapes for {3}{R} and three others, with a counter" do
      {s, a, _} = table()
      {hound, s} = put(s, a, "Underworld Rage-Hound")
      s = to_attacks(s)
      assert s.attackers == [hound] or decision(s).context.declared == [hound]
      s = s |> act!(:done) |> buried(hound)
      s = pass_until(s, &(&1.step == :main2 and &1.priority == a))
      [%{id: card}] = State.player(s, a).graveyard
      s = lands(s, a, "Mountain", 4)
      {_, s} = in_graveyard(s, a, "Forest")
      {_, s} = in_graveyard(s, a, "Forest")
      refute {:cast_with, card, :escape} in options(s)
      {_, s} = in_graveyard(s, a, "Island")
      s = act!(s, {:cast_with, card, :escape})
      s = s |> play_until(&(&1.pending == nil), &hd(&1.options))
      assert Enum.sort(exile(s, a)) == ["Forest", "Forest", "Island"]
      s = both_pass(s)
      [%{id: id}] = mine(s, a, "Underworld Rage-Hound")
      assert size(s, id) == {4, 2}
    end
  end

  test "Llanowar Visionary, Owlbear: a card; {G}, not while summoning sick" do
    {s, a, _} = table()

    {[v, o], s} =
      Enum.map_reduce(["Llanowar Visionary", "Owlbear"], s, &give(&2, a, &1))

    s = lands(s, a, "Forest", 8)
    n = length(hand(s, a))
    s = s |> cast(v) |> resolve()
    assert length(hand(s, a)) == n
    [%{id: vis}] = mine(s, a, "Llanowar Visionary")
    assert activations(s, vis) == []
    s = s |> cast(o) |> resolve()
    assert length(hand(s, a)) == n
    [%{id: bear}] = mine(s, a, "Owlbear")
    assert has?(s, bear, :trample) and subtypes(s, bear) == [:bird, :bear]
  end

  test "Sparksmith: Goblins on the battlefield, anyone's, counted as it resolves" do
    {s, a, b} = table()
    {smith, s} = put(s, a, "Sparksmith")
    {_, s} = put(s, b, "Mogg War Marshal")
    {angel, s} = put(s, b, "Serra Angel")
    s = activate(s, smith, 0, [permanent(angel)])
    {_, s} = put(s, b, "Goblin Motivator")
    s = both_pass(s)
    assert damage(s, angel) == 3 and life(s, a) == 17

    # Itself gone, it isn't counted; the target gone, nothing.
    s = pass_until(s, at(3, :main1))
    s = activate(s, smith, 0, [permanent(angel)])
    gone = s |> buried(smith) |> both_pass()
    assert life(gone, a) == 15
    assert life(s |> buried(angel) |> both_pass(), a) == 17
  end

  test "Guttersnipe: before the spell, for instants and sorceries of yours" do
    {s, a, b} = table()
    {_, s} = put(s, a, "Guttersnipe")

    {[growth, bears], s} =
      Enum.map_reduce(["Giant Growth", "Grizzly Bears"], s, &give(&2, a, &1))

    s = lands(s, a, "Forest", 3)
    s = cast(s, bears)
    assert length(s.stack) == 1
    s = resolve(s)
    [%{id: id}] = mine(s, a, "Grizzly Bears")
    s = s |> cast(growth, [{:permanent, id}]) |> both_pass()
    assert life(s, b) == 18 and length(s.stack) == 1
  end

  describe "Mogg War Marshal" do
    setup do
      {s, a, _} = table()
      {id, s} = give(s, a, "Mogg War Marshal")
      s = s |> lands(a, "Mountain", 2) |> cast(id) |> resolve()
      assert length(mine(s, a, "Goblin")) == 1
      {:ok, s: play_until(s, &(&1.turn == 3 and &1.pending != nil)), a: a}
    end

    test "echo paid once", %{s: s, a: a} do
      assert decision(s).player == a
      s = play_until(s, at(3, :draw), &yes/1)
      assert [_] = mine(s, a, "Mogg War Marshal")
      s = play_until(s, at(5, :draw), fn d -> assert(d.kind == :discard) && hd(d.options) end)
      assert [_] = mine(s, a, "Mogg War Marshal")
    end

    test "echo not paid: another Goblin", %{s: s, a: a} do
      s = s |> act!(no(decision(s))) |> pass_until(at(3, :draw))
      assert mine(s, a, "Mogg War Marshal") == [] and length(mine(s, a, "Goblin")) == 2
    end
  end

  describe "energy" do
    test "Thriving Grubs: two entering; pay two attacking or not, for one counter" do
      {s, a, _} = table()
      {id, s} = give(s, a, "Thriving Grubs")
      s = s |> lands(a, "Mountain", 2) |> cast(id) |> resolve()
      assert State.player(s, a).energy == 2
      [%{id: id}] = mine(s, a, "Thriving Grubs")
      s = s |> to_attacks() |> act!({:attack, id}) |> act!(:done) |> both_pass()
      assert decision(s).kind == :may
      assert s |> act!(:no) |> State.player(a) |> Map.get(:energy) == 2
      s = act!(s, :yes)
      assert State.player(s, a).energy == 0 and size(s, id) == {3, 2}
    end

    test "Aether Chaser: a Servo; nothing to pay with, nothing asked" do
      {s, a, _} = table()
      {id, s} = put(s, a, "Aether Chaser")
      s = to_attacks(s)
      none = s |> act!({:attack, id}) |> act!(:done) |> both_pass()
      assert none.pending == nil or decision(none).kind != :may
      s = State.update_player(s, a, &%{&1 | energy: 3})
      s = s |> act!({:attack, id}) |> act!(:done) |> both_pass() |> act!(:yes)
      [servo] = mine(s, a, "Servo")
      assert size(s, servo.id) == {1, 1} and Characteristics.colours(s, servo) == []
      assert State.player(s, a).energy == 1
    end
  end

  test "Heliod's Pilgrim: an Aura card, not one with bestow; optional" do
    {s, a, _} = table()
    {id, s} = give(s, a, "Heliod's Pilgrim")
    {_, s} = on_top(s, a, "Pillory of the Sleepless")
    {_, s} = on_top(s, a, "Trickster's Elk")
    {_, s} = on_top(s, a, "Oblivion Ring")
    s = s |> lands(a, "Plains", 3) |> cast(id) |> both_pass() |> both_pass()
    assert decision(s).kind == :may
    s = act!(s, :yes)
    assert offered(s) == ["Pillory of the Sleepless"] and :fail_to_find in options(s)
    s = pick(s, "Pillory of the Sleepless")
    assert "Pillory of the Sleepless" in hand(s, a)
  end

  test "Novice Inspector's Clue: {2} and itself for a card" do
    {s, a, _} = table()
    {id, s} = give(s, a, "Novice Inspector")
    s = s |> lands(a, "Plains", 1) |> cast(id) |> resolve()
    [clue] = mine(s, a, "Clue")
    assert activations(s, clue.id) == []
    n = length(hand(s, a))
    s = s |> lands(a, "Plains", 2) |> activate(clue.id, 0)
    assert mine(s, a, "Clue") == []
    assert length(hand(both_pass(s), a)) == n + 1
  end

  test "Wolf Cove Villager: tapped, put there or cast" do
    {s, a, _} = table()
    {id, s} = give(s, a, "Wolf Cove Villager")
    s = s |> lands(a, "Plains", 1) |> cast(id) |> resolve()
    assert [%{tapped: true}] = mine(s, a, "Wolf Cove Villager")
  end

  test "Bogardan Dragonheart: another creature; 4/4 with counters on top, no longer a Human" do
    {s, a, _} = table()
    {heart, s} = put(s, a, "Bogardan Dragonheart", summoning_sick: true)
    assert activations(s, heart) == []
    {_, s} = put(s, a, "Grizzly Bears")
    s = count(s, heart, 1)
    s = activate(s, heart, 0)
    s = if s.pending, do: pick(s, "Grizzly Bears"), else: s
    s = both_pass(s)
    assert size(s, heart) == {5, 5} and subtypes(s, heart) == [:dragon]
    assert has?(s, heart, :flying) and has?(s, heart, :haste)
    {_, s} = put(s, a, "Grizzly Bears")
    assert activations(s, heart) == [0]
    s = pass_until(s, at(2, :main1))
    assert size(s, heart) == {3, 3} and subtypes(s, heart) == [:human, :shaman]
    refute has?(s, heart, :flying)
  end

  test "Gideon's Lawkeeper: {W} and tap, one tapped already is fine" do
    {s, a, b} = table()
    {keeper, s} = put(s, a, "Gideon's Lawkeeper")
    {angel, s} = put(s, b, "Serra Angel")
    s = lands(s, a, "Forest", 1)
    assert activations(s, keeper) == []
    s = s |> lands(a, "Plains", 1) |> activate(keeper, 0, [permanent(angel)]) |> both_pass()
    assert State.permanent(s, angel).tapped and State.permanent(s, keeper).tapped
  end

  test "Militia Bugler: one creature of power 2 or less from four, or none" do
    {s, a, _} = table()
    {id, s} = give(s, a, "Militia Bugler")
    {_, s} = on_top(s, a, "Llanowar Elves")
    {_, s} = on_top(s, a, "Giant Growth")
    {_, s} = on_top(s, a, "Grizzly Bears")
    {_, s} = on_top(s, a, "Faithful Watchdog")
    {_, s} = on_top(s, a, "Serra Angel")
    s = s |> lands(a, "Plains", 3) |> cast(id) |> both_pass() |> both_pass()
    # Power 0 in the library, whatever counters it enters with; the fifth isn't seen.
    names = for o <- decision(s).context.cards, do: {o.id, o.card.name}
    names = Map.new(names)
    offered = for {:take, ids} <- options(s), do: Enum.map(ids, &names[&1])
    assert Enum.sort(offered) == [[], ["Faithful Watchdog"], ["Grizzly Bears"]]
    n = length(State.player(s, a).library)
    s = act!(s, Enum.find(options(s), &match?({:take, [_]}, &1)))
    library = for o <- State.player(s, a).library, do: o.card.name
    assert length(library) == n - 1 and hd(library) == "Llanowar Elves"
    assert "Serra Angel" in Enum.take(library, -3)
  end

  test "Champion of Dusan: renewed at sorcery speed, a counter of each" do
    {s, a, _} = table()
    {card, s} = in_graveyard(s, a, "Champion of Dusan")
    {bears, s} = put(s, a, "Grizzly Bears")
    s = lands(s, a, "Forest", 2)
    off = s |> pass_until(at(2, :main1)) |> act!(:pass)
    refute {:activate_in_graveyard, card, 0} in options(off)
    s = s |> act!({:activate_in_graveyard, card, 0}) |> act!(permanent(bears)) |> pay()
    assert exile(s, a) == ["Champion of Dusan"]
    s = both_pass(s)
    assert size(s, bears) == {3, 3} and has?(s, bears, :trample)
    s = pass_until(s, at(3, :main1))
    assert has?(s, bears, :trample)
  end

  test "Archaeomancer: an instant or sorcery card of yours" do
    {s, a, b} = table()
    {id, s} = give(s, a, "Archaeomancer")
    {spell, s} = in_graveyard(s, a, "Giant Growth")
    {no, s} = in_graveyard(s, a, "Grizzly Bears")
    {theirs, s} = in_graveyard(s, b, "Giant Growth")
    {bolt, s} = in_graveyard(s, a, "Dread Return")
    s = s |> lands(a, "Island", 4) |> cast(id) |> both_pass()
    assert about?(s, spell) and about?(s, bolt) and not about?(s, no) and not about?(s, theirs)
    s = s |> pick("Giant Growth") |> both_pass()
    assert "Giant Growth" in hand(s, a)
  end

  describe "Deluge Virtuoso" do
    test "a stun counter keeps the creature tapped for an untap step" do
      {s, a, b} = table()
      {id, s} = give(s, a, "Deluge Virtuoso")
      {angel, s} = put(s, b, "Serra Angel")
      {own, s} = put(s, a, "Grizzly Bears")
      s = s |> lands(a, "Island", 3) |> cast(id) |> both_pass()
      if s.pending, do: refute(about?(s, own))
      s = if s.pending, do: act!(s, permanent(angel)), else: s
      s = both_pass(s)
      assert State.permanent(s, angel).tapped and counters(s, angel, :stun) == 1
      s = pass_until(s, at(2, :main1))
      assert State.permanent(s, angel).tapped and counters(s, angel, :stun) == 0
      s = pass_until(s, at(4, :main1))
      refute State.permanent(s, angel).tapped
    end

    test "opus: +1/+1, or +2/+2 for five mana spent" do
      {s, a, _} = table()
      {v, s} = put(s, a, "Deluge Virtuoso")
      {growth, s} = give(s, a, "Giant Growth")
      {settle, s} = give(s, a, "Bestial Incursion")
      s = lands(s, a, "Forest", 11)
      s = s |> cast(growth, [{:permanent, v}]) |> both_pass()
      assert size(s, v) == {3, 3}
      s = both_pass(s)
      s = s |> cast(settle) |> both_pass()
      assert size(s, v) == {7, 7}
      s = both_pass(s)
      # The flashback: six spent.
      [%{id: card}] =
        for o <- State.player(s, a).graveyard,
            o.id != growth,
            o.card.name == "Bestial Incursion",
            do: o

      s = s |> act!({:flashback, card}) |> pay() |> both_pass()
      assert size(s, v) == {9, 9}
    end
  end

  test "Crash of Rhino Beetles: ten lands" do
    {s, a, b} = table()
    {crash, s} = put(s, a, "Crash of Rhino Beetles")
    s = s |> lands(a, "Forest", 9) |> lands(b, "Forest", 3)
    assert size(s, crash) == {5, 5}
    assert s |> lands(a, "Forest", 1) |> size(crash) == {15, 15}
  end

  describe "Wary Farmer" do
    test "another creature of yours entered this turn, before the end step; {G} or {W}" do
      {s, a, b} = table()
      {id, s} = give(s, a, "Wary Farmer")
      s = s |> lands(a, "Forest", 1) |> lands(a, "Plains", 2) |> cast(id) |> resolve()
      quiet = play_until(s, at(2, :upkeep), fn d -> flunk(inspect(d)) end)
      assert quiet.turn == 2
      {bears, s} = give(s, a, "Grizzly Bears")
      s = s |> lands(a, "Forest", 2) |> cast(bears) |> resolve()
      asked = play_until(s, &(&1.pending != nil and decision(&1).kind == :surveil))
      assert asked.step == :end and asked.turn == 1 and decision(asked).player == a
      {_, s} = put(s, b, "Forest")
      assert s.turn == 1
    end
  end

  describe "Cindering Cutthroat" do
    test "a counter if an opponent lost life, by damage or not, even if gained back" do
      {s, a, b} = table()
      {id, s} = give(s, a, "Cindering Cutthroat")
      s = s |> lands(a, "Mountain", 5)
      none = s |> cast(id) |> resolve()
      assert [%{counters: c}] = mine(none, a, "Cindering Cutthroat")
      assert Map.get(c, :p1p1, 0) == 0
      {strike, s} = give(s, a, "Lightning Strike")
      s = s |> cast(strike, [{:player, b}]) |> resolve() |> cast(id) |> resolve()
      [%{id: o}] = mine(s, a, "Cindering Cutthroat")
      assert size(s, o) == {4, 3}
      s = s |> lands(a, "Swamp", 2) |> activate(o, 0) |> both_pass()
      assert has?(s, o, :menace)
      refute s |> pass_until(at(2, :main1)) |> has?(o, :menace)
    end

    test "your own life lost isn't an opponent's" do
      {s, a, _} = table()
      {id, s} = give(s, a, "Cindering Cutthroat")
      {strike, s} = give(s, a, "Lightning Strike")
      s = s |> lands(a, "Mountain", 5) |> cast(strike, [{:player, a}]) |> resolve()
      s = s |> cast(id) |> resolve()
      [%{id: o}] = mine(s, a, "Cindering Cutthroat")
      assert size(s, o) == {3, 2}
    end
  end
end
