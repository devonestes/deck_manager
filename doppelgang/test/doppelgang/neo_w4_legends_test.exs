defmodule Doppelgang.NeoW4LegendsTest do
  # The Samurai, legends and planeswalkers of Kamigawa: Neon Dynasty, against their text and
  # rulings.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp perm(id), do: {:permanent, id}
  defp targets(s), do: for({:target, t} <- options(s), do: t)
  defp tokens(s, p), do: for(o <- s.battlefield, o.token, o.controller == p, do: o)
  defp the(s, p, name), do: hd(mine(s, p, name)).id
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)

  # The first player's second turn, with nothing in hand.
  defp later do
    {s, a, b} = start()
    s = pass_until(s, at(3, :main1))
    {State.update_player(s, a, &%{&1 | hand: []}), a, b}
  end

  defp declare(s, attackers) do
    s = to_attacks(s)
    attackers |> Enum.reduce(s, &act!(&2, {:attack, &1})) |> act!(:done) |> ordered()
  end

  defp ordered(s) do
    if s.pending != nil and decision(s).kind == :order_triggers,
      do: s |> act!(hd(options(s))) |> ordered(),
      else: s
  end

  defp both_pass(s), do: s |> act!(:pass) |> act!(:pass)

  describe "Isshin, Two Heavens as One" do
    test "attack triggers trigger twice, each its own" do
      for {isshin?, times} <- [{false, 1}, {true, 2}] do
        {s, a, _} = later()
        s = if isshin?, do: s |> put(a, "Isshin, Two Heavens as One") |> elem(1), else: s
        {_, s} = put(s, a, "Military Intelligence")
        {one, s} = put(s, a, "Grizzly Bears")
        {two, s} = put(s, a, "Grizzly Bears")
        s = declare(s, [one, two])
        assert length(s.stack) == times
        assert s |> finish() |> hand(a) |> length() == times
      end
    end

    test "'one or more' and 'whenever a creature attacks' too, but nothing else" do
      {s, a, b} = later()
      {_, s} = put(s, a, "Isshin, Two Heavens as One")
      {hero, s} = put(s, a, "Hero of Bladehold")
      s = declare(s, [hero])
      # Battle cry and the tokens, twice each.
      assert length(s.stack) == 4
      s = finish(s)
      assert length(tokens(s, a)) == 4

      # An opponent's ability isn't doubled, nor one that combat damage causes.
      {s, a, b2} = later()
      assert b2 == b
      {_, s} = put(s, b, "Isshin, Two Heavens as One")
      {hero, s} = put(s, a, "Hero of Bladehold")
      assert length(declare(s, [hero]).stack) == 2

      {s, a, _} = later()
      {_, s} = put(s, a, "Isshin, Two Heavens as One")
      {risona, s} = put(s, a, "Risona, Asari Commander")
      s = s |> declare([risona]) |> pass_until(&(&1.step == :combat_damage and &1.stack != []))
      assert length(s.stack) == 1
    end

    test "with an ability of one that attacks alone: it's untapped, and one more combat each" do
      {s, a, _} = later()
      {_, s} = put(s, a, "Isshin, Two Heavens as One")
      {raiyuu, s} = put(s, a, "Raiyuu, Storm's Edge")
      s = declare(s, [raiyuu])
      assert length(s.stack) == 2
      s = resolve(s)
      assert s.extra_combats == 2
    end
  end

  describe "Raiyuu, Storm's Edge" do
    test "a Samurai attacking alone untaps, and there's one more combat, not two" do
      {s, a, b} = later()
      {raiyuu, s} = put(s, a, "Raiyuu, Storm's Edge")
      s = s |> declare([raiyuu]) |> resolve()
      refute State.permanent(s, raiyuu).tapped
      s = pass_until(s, &(&1.step == :end_of_combat))
      s = pass_until(s, &(&1.step == :declare_attackers))
      assert s.turn == 3 and life(s, b) == 17
      s = s |> act!({:attack, raiyuu}) |> act!(:done)
      assert length(s.stack) == 1
      s = resolve(s)
      refute State.permanent(s, raiyuu).tapped
      s = pass_until(s, &(&1.step in [:main2, :end]))
      assert s.step == :main2 and life(s, b) == 14
      assert Enum.count(State.this_turn(s), &(&1 == {:step, :beginning_of_combat})) == 2
    end

    test "not with another attacker, nor for a creature that's neither" do
      {s, a, _} = later()
      {raiyuu, s} = put(s, a, "Raiyuu, Storm's Edge")
      {bears, s} = put(s, a, "Grizzly Bears")
      assert declare(s, [raiyuu, bears]).stack == []
      assert declare(s, [bears]).stack == []
    end
  end

  describe "Risona, Asari Commander" do
    test "an indestructible counter for combat damage to a player, only one" do
      {s, a, _} = later()
      {risona, s} = put(s, a, "Risona, Asari Commander", summoning_sick: true)
      s = s |> declare([risona]) |> pass_until(&(&1.step == :end_of_combat))
      assert counters(s, risona, :indestructible) == 1
      assert has?(s, risona, :indestructible)

      {s, a, _} = later()
      {risona, s} = put(s, a, "Risona, Asari Commander", counters: %{indestructible: 1})
      s = s |> declare([risona]) |> pass_until(&(&1.step == :end_of_combat))
      assert counters(s, risona, :indestructible) == 1
    end

    test "loses one for combat damage dealt to you, once however many deal it" do
      {s, a, b} = later()
      {one, s} = put(s, a, "Grizzly Bears")
      {two, s} = put(s, a, "Grizzly Bears")
      {risona, s} = put(s, b, "Risona, Asari Commander", counters: %{indestructible: 3})
      s = s |> to_attacks() |> attack([one, two]) |> block([]) |> pass_until(&(&1.stack != []))
      assert length(s.stack) == 1
      s = resolve(s)
      assert counters(s, risona, :indestructible) == 2

      # Not for damage that isn't combat damage.
      {s, a, b} = table()
      {risona, s} = put(s, b, "Risona, Asari Commander", counters: %{indestructible: 1})
      {bolt, s} = give(s, a, "Lightning Bolt")
      s = s |> rich(a) |> cast(bolt, [{:player, b}]) |> resolve()
      assert counters(s, risona, :indestructible) == 1
    end
  end

  describe "Jin-Gitaxias, Progress Tyrant" do
    test "copies your first artifact, instant or sorcery spell each turn; an artifact's copy is a token" do
      {s, a, b} = table()
      s = rich(s, a)
      {_, s} = put(s, a, "Jin-Gitaxias, Progress Tyrant")
      {stone, s} = give(s, a, "Mind Stone")
      {bolt, s} = give(s, a, "Lightning Bolt")
      s = s |> cast(stone) |> finish()
      assert mine(s, a, "Mind Stone") |> Enum.map(& &1.token) |> Enum.sort() == [false, true]
      s = s |> cast(bolt, [{:player, b}])
      assert length(s.stack) == 1
      assert s |> resolve() |> life(b) == 17
    end

    test "the copy may get new targets, and is made even if the spell is countered" do
      {s, a, b} = table()
      s = rich(s, a)
      {_, s} = put(s, a, "Jin-Gitaxias, Progress Tyrant")
      {bears, s} = put(s, b, "Grizzly Bears")
      {bolt, s} = give(s, a, "Lightning Bolt")
      s = cast(s, bolt, [{:player, b}])
      {:ok, spell} = Enum.fetch(s.stack, 1)
      {_, s} = State.move(s, a, :stack, spell.id, :graveyard)
      s = both_pass(s)
      assert decision(s).kind == :target
      s = s |> act!({:target, perm(bears)}) |> resolve()
      refute on_battlefield?(s, bears)
      assert life(s, b) == 20
    end

    test "counters an opponent's first each turn, not a creature spell" do
      {s, a, b} = table()
      {_, s} = put(s, b, "Jin-Gitaxias, Progress Tyrant")
      s = rich(s, a, 4)
      {bears, s} = give(s, a, "Grizzly Bears")
      {one, s} = give(s, a, "Lightning Bolt")
      {two, s} = give(s, a, "Lightning Bolt")
      s = s |> cast(bears) |> resolve()
      assert [_] = mine(s, a, "Grizzly Bears")
      s = s |> cast(one, [{:player, b}]) |> resolve()
      assert life(s, b) == 20
      s = s |> cast(two, [{:player, b}]) |> resolve()
      assert life(s, b) == 17
    end
  end

  describe "Kaito Shizuki" do
    test "phases out at the end of the turn he entered, and back in, for good" do
      {s, a, _} = table()
      s = rich(s, a)
      {card, s} = give(s, a, "Kaito Shizuki")
      s = s |> cast(card) |> resolve()
      kaito = the(s, a, "Kaito Shizuki")
      s = pass_until(s, &(&1.step == :end and &1.stack != []))
      s = resolve(s)
      refute on_battlefield?(s, kaito)
      # He stays away through the opponent's turn, with his loyalty.
      s = pass_until(s, at(3, :main1))
      assert counters(s, kaito, :loyalty) == 3
      s = pass_until(s, at(3, :end))
      assert s.stack == [] and on_battlefield?(s, kaito)
    end

    test "+1: a card, then a discard unless you attacked; -2: a Ninja that can't be blocked" do
      {s, a, _} = later()
      {kaito, s} = put(s, a, "Kaito Shizuki", counters: %{loyalty: 3})
      {bears, s} = put(s, a, "Grizzly Bears")
      n = length(State.player(s, a).graveyard)
      before = s |> activate(kaito, 0) |> finish()
      assert length(hand(before, a)) == 0
      assert length(State.player(before, a).graveyard) == n + 1

      s = s |> declare([bears]) |> pass_until(at(3, :main2)) |> activate(kaito, 0) |> finish()
      assert length(hand(s, a)) == 1
      assert counters(s, kaito, :loyalty) == 4

      {s, a, _} = later()
      {kaito, s} = put(s, a, "Kaito Shizuki", counters: %{loyalty: 3})
      s = s |> activate(kaito, 1) |> finish()
      assert [ninja] = tokens(s, a)
      assert size(s, ninja.id) == {1, 1} and has?(s, ninja.id, :unblockable)
    end

    test "-7: an emblem that fetches a blue or black creature for combat damage" do
      {s, a, _} = later()
      {kaito, s} = put(s, a, "Kaito Shizuki", counters: %{loyalty: 7})
      {bears, s} = put(s, a, "Grizzly Bears")
      {_, s} = on_top(s, a, "Serra Angel")
      {drake, s} = on_top(s, a, "Wind Drake")
      s = s |> activate(kaito, 2) |> finish()
      refute on_battlefield?(s, kaito)
      s = s |> declare([bears]) |> pass_until(&(&1.pending != nil))
      assert decision(s).kind == :search
      assert {:search, drake} in options(s) and length(options(s)) == 2
      s = s |> act!({:search, drake}) |> finish()
      assert [_] = mine(s, a, "Wind Drake")
    end
  end

  describe "Shigeki, Jukai Visionary" do
    test "returns as a cost; a land from four cards enters tapped, the rest are milled" do
      {s, a, _} = later()
      s = lands(s, a, "Forest", 2)
      {shigeki, s} = put(s, a, "Shigeki, Jukai Visionary")
      {_, s} = on_top(s, a, "Lightning Bolt")
      s = activate(s, shigeki, 0)
      refute on_battlefield?(s, shigeki)
      assert "Shigeki, Jukai Visionary" in hand(s, a)
      n = length(State.player(s, a).graveyard)
      s = finish(s, fn d -> if :yes in d.options, do: :yes, else: hd(d.options) end)
      plains = mine(s, a, "Plains")
      assert [%{tapped: true}] = plains
      assert length(State.player(s, a).graveyard) == n + 3
      assert "Lightning Bolt" in graveyard(s, a)
    end

    test "channel: X nonlegendary cards, {X}{X}{G}{G}" do
      {s, a, _} = table()
      s = lands(s, a, "Forest", 6)
      {shigeki, s} = give(s, a, "Shigeki, Jukai Visionary")
      {bolt, s} = in_graveyard(s, a, "Lightning Bolt")
      {bears, s} = in_graveyard(s, a, "Grizzly Bears")
      {legend, s} = in_graveyard(s, a, "Isshin, Two Heavens as One")
      s = act!(s, {:activate_in_hand, shigeki, 0})
      # Two cards fit, and X is at most 2 for the mana too.
      assert options(s) == [{:x, 2}, {:x, 1}, {:x, 0}]
      s = act!(s, {:x, 2})
      refute {:card, legend} in targets(s)
      s = s |> act!({:target, {:card, bolt}})
      s = s |> act!({:target, {:card, bears}}) |> pay() |> resolve()
      assert Enum.all?(["Lightning Bolt", "Grizzly Bears"], &(&1 in hand(s, a)))
      assert "Shigeki, Jukai Visionary" in graveyard(s, a)
    end
  end

  describe "Sokenzan, Crucible of Defiance" do
    test "channel: two Spirits with haste this turn, {1} less for each legendary creature" do
      {s, a, _} = later()
      s = lands(s, a, "Mountain", 3)
      {soken, s} = give(s, a, "Sokenzan, Crucible of Defiance")
      refute {:activate_in_hand, soken, 0} in options(s)
      {_, s} = put(s, a, "Isshin, Two Heavens as One")
      {older, s} = put(s, a, "Grizzly Bears")
      s = s |> act!({:activate_in_hand, soken, 0}) |> pay() |> resolve()
      assert [one, two] = tokens(s, a)
      assert Enum.all?([one, two], &has?(s, &1.id, :haste))
      refute has?(s, older, :haste)
      s = pass_until(s, at(4, :main1))
      refute has?(s, one.id, :haste)
    end

    test "is a legendary land that taps for {R}" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Sokenzan, Crucible of Defiance")
      {goblin, s} = give(s, a, "Raging Goblin")
      s = s |> cast(goblin) |> resolve()
      assert [_] = mine(s, a, "Raging Goblin")
    end
  end

  test "Eiganjo Uprising: X Samurai with menace and haste for you, X minus one without" do
    for {x, mine, theirs} <- [{3, 3, 2}, {1, 1, 0}, {0, 0, 0}] do
      {s, a, b} = table()
      {card, s} = give(s, a, "Eiganjo Uprising")
      s = s |> rich(a) |> act!({:cast, card}) |> act!({:x, x}) |> pay() |> resolve()
      assert length(tokens(s, a)) == mine and length(tokens(s, b)) == theirs

      for o <- tokens(s, a) ++ tokens(s, b) do
        assert size(s, o.id) == {2, 2} and has?(s, o.id, :vigilance)
        assert has?(s, o.id, :haste) == (o.controller == a)
        assert has?(s, o.id, :menace) == (o.controller == a)
      end
    end
  end

  describe "Tameshi, Reality Architect" do
    test "returns a land and an artifact or enchantment with mana value X or less, drawing once" do
      {s, a, _} = later()
      s = lands(s, a, "Plains", 4)
      {tameshi, s} = put(s, a, "Tameshi, Reality Architect")
      # With nothing to return there's nothing to activate.
      refute {:activate, tameshi, 0} in options(s)
      {stone, s} = in_graveyard(s, a, "Mind Stone")
      {ring, s} = in_graveyard(s, a, "Sol Ring")
      {_, s} = in_graveyard(s, a, "Grizzly Bears")
      s = act!(s, {:activate, tameshi, 0})
      assert decision(s).kind == :choose_x
      # X = 0 has no target, and one of the four lands goes back.
      assert options(s) == [{:x, 2}, {:x, 1}]
      assert s |> act!({:x, 1}) |> targets() == [{:card, ring}]
      s = act!(s, {:x, 2})
      assert Enum.sort(targets(s)) == Enum.sort([{:card, stone}, {:card, ring}])
      s = act!(s, {:target, {:card, stone}})
      assert decision(s).kind == :return_cost
      s = s |> act!(hd(options(s))) |> pay()
      # A land returned as a cost: his other ability is above this one.
      assert length(s.stack) == 2
      s = resolve(s)
      assert [_] = mine(s, a, "Mind Stone")
      assert length(hand(s, a)) == 2
    end

    test "not worth offering when no card there has a small enough mana value for its mana" do
      {s, a, _} = later()
      s = lands(s, a, "Plains", 2)
      {tameshi, s} = put(s, a, "Tameshi, Reality Architect")
      {_, s} = in_graveyard(s, a, "Mind Stone")
      refute {:activate, tameshi, 0} in options(s)
      s = lands(s, a, "Plains", 2)
      assert {:activate, tameshi, 0} in options(s)
      # Only as a sorcery.
      refute {:activate, tameshi, 0} in options(pass_until(s, at(3, :end)))
    end

    test "draws for anyone's noncreature permanent returned from the battlefield, once a turn" do
      {s, a, b} = table()
      s = rich(s, a)
      {_, s} = put(s, a, "Tameshi, Reality Architect")
      {stone, s} = put(s, b, "Mind Stone")
      {other, s} = put(s, b, "Mind Stone")
      {bears, s} = put(s, b, "Grizzly Bears")

      n = length(hand(s, a))

      return = fn s, id ->
        s |> State.leave_battlefield(State.permanent(s, id), :hand) |> elem(1)
      end

      # (Looked for the next time a player would receive priority.)
      s = s |> return.(bears) |> act!(:pass) |> finish()
      assert length(hand(s, a)) == n

      s = s |> return.(stone) |> act!(:pass) |> finish()
      assert length(hand(s, a)) == n + 1
      s = s |> return.(other) |> act!(:pass) |> finish()
      assert length(hand(s, a)) == n + 1
    end
  end

  describe "Tamiyo, Compleated Sage" do
    test "life for the Phyrexian symbol means two fewer loyalty; mana for it, none" do
      for {lands, life, loyalty} <- [{["Island"], 20, 5}, {["Plains"], 18, 3}] do
        {s, a, _} = table()
        s = s |> lands(a, "Forest", 1) |> lands(a, "Island", 1) |> lands(a, "Plains", 2)
        s = Enum.reduce(lands, s, &lands(&2, a, &1, 1))
        {card, s} = give(s, a, "Tamiyo, Compleated Sage")
        assert Doppelgang.Card.mana_value(Doppelgang.Card.get("Tamiyo, Compleated Sage")) == 5
        s = s |> cast(card) |> resolve()
        assert life(s, a) == life
        assert counters(s, the(s, a, "Tamiyo, Compleated Sage"), :loyalty) == loyalty
      end
    end

    test "with the mana for it, paying life is still a choice, labelled" do
      {s, a, _} = table()
      s = rich(s, a)
      {card, s} = give(s, a, "Tamiyo, Compleated Sage")
      s = act!(s, {:cast, card})
      assert {:phyrexian, {:hybrid, :G, :U}} in options(s)
      s = act!(s, {:phyrexian, {:hybrid, :G, :U}})
      refute {:phyrexian, {:hybrid, :G, :U}} in options(s)
      s = s |> pay() |> resolve()
      assert counters(s, the(s, a, "Tamiyo, Compleated Sage"), :loyalty) == 3
    end

    test "+1 taps something, which doesn't untap next time" do
      {s, a, b} = later()
      {tamiyo, s} = put(s, a, "Tamiyo, Compleated Sage", counters: %{loyalty: 5})
      {bears, s} = put(s, b, "Grizzly Bears")
      s = s |> activate(tamiyo, 0, [{:target, perm(bears)}]) |> resolve()
      assert State.permanent(s, bears).tapped
      s = pass_until(s, at(4, :main1))
      assert State.permanent(s, bears).tapped
      s = pass_until(s, at(6, :main1))
      refute State.permanent(s, bears).tapped
    end

    test "-X: exiles a card with mana value X for a token that's a copy of it" do
      {s, a, _} = later()
      {tamiyo, s} = put(s, a, "Tamiyo, Compleated Sage", counters: %{loyalty: 4})
      refute {:activate, tamiyo, 1} in options(s)
      {_, s} = in_graveyard(s, a, "Colossal Dreadmaw")
      # No X she can pay fits a card with mana value 6.
      refute {:activate, tamiyo, 1} in options(s)
      {_, s} = in_graveyard(s, a, "Lightning Bolt")
      {_, s} = in_graveyard(s, a, "Plains")
      refute {:activate, tamiyo, 1} in options(s)
      {bears, s} = in_graveyard(s, a, "Grizzly Bears")
      s = act!(s, {:activate, tamiyo, 1})
      assert options(s) == [{:x, 2}]
      s = act!(s, {:x, 2})
      assert targets(s) == [{:card, bears}]
      s = act!(s, {:target, {:card, bears}})
      assert counters(s, tamiyo, :loyalty) == 2
      s = resolve(s)
      assert [token] = tokens(s, a)
      assert token.card.name == "Grizzly Bears" and size(s, token.id) == {2, 2}
      assert exiled(s, a) == ["Grizzly Bears"]
    end

    test "the Rules agent copies a good card and keeps her some loyalty" do
      alias Doppelgang.Agents.Rules
      {s, a, _} = later()
      {tamiyo, s} = put(s, a, "Tamiyo, Compleated Sage", counters: %{loyalty: 5})
      {_, s} = in_graveyard(s, a, "Serra Angel")
      {_, s} = in_graveyard(s, a, "Grizzly Bears")
      agent = Rules.init(a, deck: List.duplicate("Plains", 60))
      {choice, _} = Rules.choose(Doppelgang.view(s, a), decision(s), agent)
      assert choice == {:activate, tamiyo, 1}
      s = act!(s, choice)
      assert options(s) == [{:x, 5}, {:x, 2}]
      {choice, _} = Rules.choose(Doppelgang.view(s, a), decision(s), agent)
      assert choice == {:x, 2}
    end

    test "-7: Tamiyo's Notebook, a legendary Book that makes spells cheaper and draws" do
      {s, a, _} = later()
      {tamiyo, s} = put(s, a, "Tamiyo, Compleated Sage", counters: %{loyalty: 7})
      s = s |> activate(tamiyo, 2) |> resolve()
      assert [book] = tokens(s, a)
      assert Characteristics.name(s, book) == "Tamiyo's Notebook"
      assert Characteristics.subtypes(s, book) == [:book]
      assert :legendary in Characteristics.supertypes(s, book)
      assert Characteristics.types(s, book) == [:artifact]
      {stone, s} = give(s, a, "Mind Stone")
      s = s |> cast(stone) |> resolve()
      assert [_] = mine(s, a, "Mind Stone")
      n = length(hand(s, a))
      s = s |> activate(book.id, 0) |> resolve()
      assert length(hand(s, a)) == n + 1
    end
  end

  describe "Tatsunari, Toad Rider" do
    test "makes Keimi once; Keimi drains for each enchantment spell" do
      {s, a, b} = table()
      s = rich(s, a, 5)
      {_, s} = put(s, a, "Tatsunari, Toad Rider")
      # An opponent's Keimi doesn't count.
      {one, s} = give(s, a, "Military Intelligence")
      {two, s} = give(s, a, "Gloomshrieker")
      s = s |> cast(one) |> finish()
      assert [keimi] = tokens(s, a)
      assert size(s, keimi.id) == {3, 3}
      assert Enum.sort(Characteristics.colours(s, keimi)) == [:B, :G]
      assert life(s, b) == 20
      s = s |> cast(two) |> finish()
      assert length(tokens(s, a)) == 1
      assert {life(s, a), life(s, b)} == {21, 19}
    end

    test "he and a Frog can be blocked only by creatures with flying or reach" do
      {s, a, b} = later()
      s = rich(s, a)
      {tatsu, s} = put(s, a, "Tatsunari, Toad Rider")
      # No Frog, no target.
      refute {:activate, tatsu, 0} in options(s)
      {enchantment, s} = give(s, a, "Military Intelligence")
      s = s |> cast(enchantment) |> finish()
      [keimi] = tokens(s, a)
      s = State.update_permanent(s, keimi.id, &%{&1 | summoning_sick: false})
      {bears, s} = put(s, b, "Grizzly Bears")
      {spider, s} = put(s, b, "Giant Spider")
      {drake, s} = put(s, b, "Wind Drake")
      s = s |> activate(tatsu, 0, [{:target, perm(keimi.id)}]) |> resolve()
      s = s |> to_attacks() |> attack([tatsu, keimi.id])

      blocks = for {:block, blocker, attacker} <- options(s), do: {blocker, attacker}
      wanted = for b <- [spider, drake], o <- [tatsu, keimi.id], do: {b, o}
      assert Enum.sort(blocks) == Enum.sort(wanted)
      refute Enum.any?(blocks, &(elem(&1, 0) == bears))
    end
  end

  test "Gloomshrieker returns a permanent card, and is exiled instead of dying" do
    {s, a, _} = table()
    s = rich(s, a)
    {bears, s} = in_graveyard(s, a, "Grizzly Bears")
    {bolt, s} = in_graveyard(s, a, "Lightning Bolt")
    {card, s} = give(s, a, "Gloomshrieker")
    s = s |> cast(card) |> both_pass()
    assert {:card, bears} in targets(s) and {:card, bolt} not in targets(s)
    s = s |> act!({:target, {:card, bears}}) |> resolve()
    assert "Grizzly Bears" in hand(s, a)

    {kill, s} = give(s, a, "Lightning Bolt")
    s = s |> cast(kill, [perm(the(s, a, "Gloomshrieker"))]) |> resolve()
    assert exiled(s, a) == ["Gloomshrieker"]
    refute "Gloomshrieker" in graveyard(s, a)
  end
end
