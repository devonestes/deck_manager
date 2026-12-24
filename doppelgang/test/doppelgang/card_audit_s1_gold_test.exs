defmodule Doppelgang.CardAuditS1GoldTest do
  # On a Stick's multicoloured creatures, against their official text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{CardAudit, Scenario, Table}

  alias Doppelgang.{CardsInZones, Characteristics, State}

  defp graves(s, p, names), do: Enum.reduce(names, s, &(&2 |> in_graveyard(p, &1) |> elem(1)))
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)

  defp finish_costs(s) do
    case s.pending && decision(s) do
      nil -> s
      %{kind: :pay} -> s |> pay() |> finish_costs()
      d -> s |> act!(hd(d.options)) |> finish_costs()
    end
  end

  describe "Izoni, Center of the Web" do
    test "may collect evidence 4 for two Spiders; not with less in the graveyard" do
      {s, first, second} = table()
      s = rich(s, first)
      {id, s} = give(s, first, "Izoni, Center of the Web")

      poor =
        s |> graves(first, ["Grizzly Bears", "Forest"]) |> cast(id) |> resolve() |> finish(&yes/1)

      assert mine(poor, first, "Spider 2/1") == [] and length(graveyard(poor, first)) == 2
      s = s |> graves(first, ["Serra Angel", "Forest"]) |> cast(id) |> both_pass() |> settle()
      no = finish(s, &no/1)
      assert mine(no, first, "Spider 2/1") == [] and length(graveyard(no, first)) == 2
      s = act!(s, :yes)
      s = finish(s, fn d -> Enum.find(d.options, &(&1 not in [:done])) || :done end)
      assert "Serra Angel" in exiled(s, first)
      assert [%{id: spider}, _] = mine(s, first, "Spider 2/1")
      assert size(s, spider) == {2, 1} and has?(s, spider, :reach) and has?(s, spider, :menace)
      assert Enum.sort(Characteristics.colours(s, State.permanent(s, spider))) == [:B, :G]
      assert second != first
    end

    test "four tokens for surveil 2, two cards and 2 life" do
      {s, first, _} = table()
      {izoni, s} = put(s, first, "Izoni, Center of the Web")
      s = Enum.reduce(1..3, s, fn _, s -> token(s, first, "Treasure") end)
      {_, s} = put(s, first, "Sol Ring")
      refute {:activate, izoni, 0} in options(s)
      s = token(s, first, "Clue")
      s = s |> act!({:activate, izoni, 0}) |> finish_costs()
      assert Enum.filter(s.battlefield, & &1.token) == []
      hand = length(hand(s, first))
      s = finish(s)
      assert length(hand(s, first)) == hand + 2 and life(s, first) == 22
      assert mine(s, first, "Sol Ring") != []
    end
  end

  describe "Sin, Spira's Punishment" do
    test "a random permanent card becomes a tapped token; again after a land" do
      {s, first, _} = table()
      s = rich(s, first)
      s = graves(s, first, ["Island", "Lightning Bolt", "Solemn Simulacrum", "Forest"])
      {id, s} = give(s, first, "Sin, Spira's Punishment")
      before = length(s.battlefield)
      s = s |> cast(id) |> resolve() |> finish(&no/1)
      tokens = Enum.filter(s.battlefield, & &1.token)
      # Lands until the Simulacrum, the only nonland permanent card.
      assert Enum.count(tokens, &(&1.card.name == "Solemn Simulacrum")) == 1
      assert Enum.all?(tokens, & &1.tapped)
      assert Enum.sort(exiled(s, first)) == Enum.sort(for t <- tokens, do: t.card.name)
      assert "Lightning Bolt" in graveyard(s, first)
      assert length(s.battlefield) == before + 1 + length(tokens)
    end

    test "only lands: each once, then it stops; none: nothing" do
      {s, first, _} = table()
      {sin, s} = put(s, first, "Sin, Spira's Punishment")
      s = to_attacks(s)
      s = State.update_player(s, first, &%{&1 | graveyard: []})
      none = s |> act!({:attack, sin}) |> act!(:done) |> resolve()
      assert Enum.filter(none.battlefield, & &1.token) == []
      s = graves(s, first, ["Forest", "Island"])
      s = s |> act!({:attack, sin}) |> act!(:done) |> resolve()
      assert length(Enum.filter(s.battlefield, & &1.token)) == 2
      assert graveyard(s, first) == []
    end
  end

  describe "Chainer, Nightmare Adept" do
    test "discard: one creature spell from the graveyard this turn, once; it gains haste" do
      {s, first, _} = table()
      s = rich(s, first)
      {chainer, s} = put(s, first, "Chainer, Nightmare Adept")
      {_, s} = CardsInZones.hand(s, first, ["Serra Angel", "Grizzly Bears"])
      {bolt, s} = in_graveyard(s, first, "Lightning Bolt")
      s = act!(s, {:activate, chainer, 0})
      s = s |> pick("Serra Angel") |> resolve()
      refute {:activate, chainer, 0} in options(s)
      refute about?(s, bolt)

      [%{id: angel}] =
        Enum.filter(State.player(s, first).graveyard, &(&1.card.name == "Serra Angel"))

      {elves, s} = in_graveyard(s, first, "Llanowar Elves")
      assert about?(s, angel) and about?(s, elves)
      cast = Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == angel))
      s = s |> act!(cast) |> pay() |> resolve()
      [%{id: back}] = mine(s, first, "Serra Angel")
      assert has?(s, back, :haste)
      # Only one spell.
      refute about?(s, elves)
      s = pass_until(s, at(2, :main1))
      assert has?(s, back, :haste)
      s = pass_until(s, at(3, :main1))
      refute has?(s, back, :haste) or about?(s, elves)
      assert {:activate, chainer, 0} in options(s)
    end

    test "haste not for one cast from the hand, nor a token; for one put onto the battlefield" do
      {s, first, _} = table()
      s = rich(s, first)
      {_, s} = put(s, first, "Chainer, Nightmare Adept")
      {bears, s} = give(s, first, "Grizzly Bears")
      s = s |> cast(bears) |> resolve()
      [%{id: b}] = mine(s, first, "Grizzly Bears")
      refute has?(s, b, :haste)
      {arbor, s} = give(s, first, "Dryad Arbor")
      s = s |> act!({:play_land, arbor}) |> resolve()
      [%{id: a}] = mine(s, first, "Dryad Arbor")
      assert has?(s, a, :haste)
    end
  end

  describe "Sauron, the Dark Lord" do
    test "amasses Orcs for each spell an opponent casts; ward asks for a legendary to be sacrificed" do
      {s, first, second} = table()
      {sauron, s} = put(s, first, "Sauron, the Dark Lord")
      s = lands(s, second, "Mountain", 3)
      {b1, s} = give(s, second, "Lightning Bolt")
      {b2, s} = give(s, second, "Lightning Bolt")
      s = s |> act!(:pass) |> cast(b1, [{:player, first}]) |> resolve()
      assert [%{id: army}] = mine(s, first, "Orc Army")
      assert size(s, army) == {1, 1}
      s = if decision(s).player == second, do: s, else: act!(s, :pass)
      s = s |> cast(b2, [{:permanent, sauron}]) |> resolve() |> finish(&no/1)
      assert size(s, army) == {2, 2} and damage(s, sauron) == 0
      # With a legendary creature to give, the spell goes on.
      {b3, s} = give(s, second, "Lightning Bolt")
      {_, s} = put(s, second, "Squee, Goblin Nabob")
      s = if decision(s).player == second, do: s, else: act!(s, :pass)
      s = s |> cast(b3, [{:permanent, sauron}]) |> resolve() |> finish(&yes/1)
      assert "Squee, Goblin Nabob" in graveyard(s, second) and damage(s, sauron) == 3
    end

    test "an Army's hit tempts; tempted, you may discard your hand for four cards" do
      {s, first, second} = table()
      {_, s} = put(s, first, "Sauron, the Dark Lord")
      s = token(s, first, "Orc Army")
      [%{id: army}] = mine(s, first, "Orc Army")
      s = State.update_permanent(s, army, &%{&1 | counters: %{p1p1: 1}, summoning_sick: false})
      s = s |> to_attacks() |> attack([army])
      s = play_until(s, &(&1.pending != nil and :yes in options(&1)))
      assert life(s, second) == 19
      assert length(hand(s |> act!(:yes) |> resolve(), first)) == 4
      hand = length(hand(s, first))
      assert length(hand(s |> act!(:no) |> resolve(), first)) == hand
    end
  end

  test "Sygg, River Cutthroat: a card at each end step if an opponent lost 3 or more this turn" do
    {s, first, second} = table()
    s = lands(s, first, "Mountain", 3)
    {_, s} = put(s, first, "Sygg, River Cutthroat")
    {bolt, s} = give(s, first, "Lightning Bolt")
    quiet = play_until(s, &((&1.pending != nil and :yes in options(&1)) or &1.turn == 2))
    assert quiet.turn == 2
    s = s |> cast(bolt, [{:player, second}]) |> resolve()
    s = Doppelgang.Events.apply(s, {:gain_life, second, 5})
    s = play_until(s, &((&1.pending != nil and :yes in options(&1)) or &1.turn == 2))
    assert s.turn == 1
    hand = length(hand(s, first))
    assert length(hand(finish(s, &yes/1), first)) == hand + 1
    s = finish(s, &no/1)
    assert length(hand(s, first)) == hand
    # On the opponent's turn too.
    s = play_until(s, at(2, :main1))
    {bolt2, s} = give(s, first, "Lightning Bolt")
    s = State.update_player(s, first, &%{&1 | hand: Enum.take(&1.hand, 3)})
    s = act!(s, :pass)
    s = s |> cast(bolt2, [{:player, second}]) |> resolve()
    s = play_until(s, &((&1.pending != nil and :yes in options(&1)) or &1.turn == 3))
    assert s.turn == 2
  end

  test "Cruel Celebrant: itself, another creature, a planeswalker, once each, also together" do
    {s, first, second} = table()
    {[celebrant, bears], s} = put_all(s, first, ["Cruel Celebrant", "Grizzly Bears"])
    {dack, s} = put(s, first, "Dack Fayden", counters: %{loyalty: 3})
    {theirs, s} = put(s, second, "Grizzly Bears")
    s = s |> buried(theirs) |> act!(:pass) |> finish()
    assert life(s, second) == 20
    s = s |> buried(dack) |> act!(:pass) |> finish()
    assert life(s, second) == 19 and life(s, first) == 21
    s = s |> buried(bears) |> buried(celebrant) |> act!(:pass) |> finish()
    assert life(s, second) == 17 and life(s, first) == 23
  end

  describe "Teysa, Opulent Oligarch" do
    test "a Clue at your end step if the opponent lost life; a Spirit for one put away, once a turn" do
      {s, first, second} = table()
      s = lands(s, first, "Mountain", 9)
      {teysa, s} = put(s, first, "Teysa, Opulent Oligarch")
      assert has?(s, teysa, :deathtouch)
      quiet = play_until(s, at(2, :upkeep))
      assert mine(quiet, first, "Clue") == []
      {b1, s} = give(s, first, "Lightning Bolt")
      {b2, s} = give(s, first, "Lightning Bolt")

      s =
        s
        |> cast(b1, [{:player, second}])
        |> resolve()
        |> cast(b2, [{:player, second}])
        |> resolve()

      s = play_until(s, at(2, :upkeep))
      # One opponent: one Clue, however often they lost life.
      assert [%{id: clue}] = mine(s, first, "Clue")
      s = token(s, first, "Clue")
      s = pass_until(s, at(3, :main1))
      hand = length(hand(s, first))
      s = s |> act!({:activate, clue, 0}) |> pay()
      assert length(s.stack) == 2
      s = resolve(s)
      assert length(hand(s, first)) == hand + 1

      assert [%{id: spirit}] =
               mine(s, first, "Spirit 1/1 black and white") ++ mine(s, first, "Spirit")

      assert has?(s, spirit, :flying) and size(s, spirit) == {1, 1}
      [%{id: clue}] = mine(s, first, "Clue")
      s = s |> act!({:activate, clue, 0}) |> pay() |> resolve()
      assert length(Enum.filter(s.battlefield, &(&1.token and :spirit in &1.card.subtypes))) == 1
    end
  end

  describe "Terra, Magical Adept" do
    test "mills five, one enchantment card of them to the hand, or none" do
      {s, first, _} = table()
      s = rich(s, first)
      {_, s} = in_graveyard(s, first, "Indebted Spirit")

      {_, s} =
        CardsInZones.library(s, first, [
          "Summon: Kujata",
          "Forest",
          "Sol Ring",
          "Silent Hallcreeper",
          "Island",
          "Greater Tanuki"
        ])

      {id, s} = give(s, first, "Terra, Magical Adept")
      s = s |> cast(id) |> both_pass() |> settle()
      assert offered(s) == ["Silent Hallcreeper", "Summon: Kujata"]
      s = pick(s, "Summon: Kujata")
      s = finish(s, &no/1)
      assert "Summon: Kujata" in hand(s, first)
      assert length(graveyard(s, first)) == 5
    end

    test "Trance: the Saga copies an enchantment each turn, then five colours twice and Terra back" do
      {s, first, _} = table()
      s = rich(s, first)
      {terra, s} = put(s, first, "Terra, Magical Adept")
      {_, s} = put(s, first, "Overlord of the Floodpits")
      {_, s} = put(s, first, "Sin, Spira's Punishment")
      s = s |> act!({:activate, terra, 0}) |> pay() |> both_pass()
      s = play_until(s, &(asked?(&1, :target) or &1.stack == []))
      [%{id: esper}] = mine(s, first, "Esper Terra")
      assert size(s, esper) == {6, 6} and has?(s, esper, :flying)
      assert Enum.sort(Characteristics.colours(s, State.permanent(s, esper))) == [:G, :R]
      s = if asked?(s, :target), do: pick(s, "Overlord of the Floodpits"), else: s
      s = finish(s)
      [copy] = Enum.filter(mine(s, first, "Overlord of the Floodpits"), & &1.token)
      assert has?(s, copy.id, :haste) and size(s, copy.id) == {5, 3}
      s = play_until(s, at(2, :upkeep))
      assert Enum.filter(mine(s, first, "Overlord of the Floodpits"), & &1.token) == []
      # II and III on the next turns, then IV.
      s = play_until(s, &(&1.turn == 7 and &1.step == :main1 and &1.stack != []))
      assert counters(s, esper, :lore) == 4
      s = settle(s)
      s = if s.stack != [], do: finish(s, &no/1), else: s
      assert State.player(s, first).mana == %{W: 2, U: 2, B: 2, R: 2, G: 2}
      assert [%{tapped: false}] = mine(s, first, "Terra, Magical Adept")
    end

    test "a copy of a Saga gets up to three lore counters" do
      {s, first, second} = table()
      s = rich(s, first)
      {terra, s} = put(s, first, "Terra, Magical Adept")
      {_, s} = put(s, first, "Summon: Kujata", counters: %{lore: 1})
      {angel, s} = put(s, second, "Serra Angel")
      s = s |> act!({:activate, terra, 0}) |> pay() |> both_pass()
      s = play_until(s, &(asked?(&1, :target) or &1.stack == []))

      s =
        if asked?(s, :target) and "Summon: Kujata" in offered(s),
          do: pick(s, "Summon: Kujata"),
          else: s

      _ = angel

      lore = fn s ->
        for(o <- mine(s, first, "Summon: Kujata"), o.token, do: Map.get(o.counters, :lore))
      end

      none = play_until(s, &(lore.(&1) != [] and &1.pending == nil), &no/1)
      assert lore.(none) == [1]
      # All three: chapters II and III trigger with I.
      hit = finish(s, fn d -> if :yes in d.options, do: :yes, else: yes(d) end)
      assert life(hit, second) < 20 or length(graveyard(hit, first)) > 0
      assert lore.(hit) == []
    end
  end

  describe "Loot, the Pathfinder" do
    test "each exhaust ability once, again as a new object" do
      {s, first, second} = table()
      s = rich(s, first)
      {loot, s} = put(s, first, "Loot, the Pathfinder")
      assert Enum.all?([:double_strike, :vigilance, :haste], &has?(s, loot, &1))
      hand = length(hand(s, first))
      s = s |> act!({:activate, loot, 5}) |> pay() |> resolve()
      assert length(hand(s, first)) == hand + 3
      untap = &State.update_permanent(&1, loot, fn o -> %{o | tapped: false} end)
      s = untap.(s)
      refute {:activate, loot, 5} in options(s)
      s = s |> act!({:activate, loot, 6}) |> act!(player(second)) |> pay() |> resolve()
      assert life(s, second) == 17
      s = untap.(s)
      # {G}: three of one colour; then none of its five choices.
      black = Map.get(State.player(s, first).mana, :B, 0)
      s = mana(s, loot, 2)
      assert State.player(s, first).mana[:B] == black + 3
      s = untap.(s)
      refute Enum.any?(options(s), &match?({:activate, ^loot, _}, &1))
      s = play_until(s, at(3, :main1))
      refute Enum.any?(options(s), &match?({:activate, ^loot, _}, &1))
      {_, s} = Doppelgang.State.leave_battlefield(s, State.permanent(s, loot), :exile)
      {again, s} = put(s, first, "Loot, the Pathfinder")
      assert Enum.count(options(s), &match?({:activate, ^again, _}, &1)) >= 2
    end

    # {G} from a Forest into the pool, then the ability.
    defp mana(s, loot, i) do
      if {:activate, loot, i} in options(s) do
        s |> act!({:activate, loot, i}) |> pay()
      else
        [forest | _] = for o <- s.battlefield, o.card.name == "Forest", not o.tapped, do: o.id
        s |> act!({:activate, forest, 0}) |> act!({:activate, loot, i}) |> pay()
      end
    end
  end

  describe "Conclave Mentor" do
    test "one more +1/+1 counter on your creatures; two Mentors, two; life for its power dying" do
      {s, first, second} = table()
      s = s |> lands(first, "Plains", 2) |> rich(first)
      {mentor, s} = put(s, first, "Conclave Mentor")
      {[falcon, theirs_target], s} = put_all(s, first, ["Abzan Falconer", "Grizzly Bears"])
      {theirs, s} = put(s, second, "Grizzly Bears")
      out = s |> act!({:activate, falcon, 0}) |> pay() |> resolve()
      assert counters(out, falcon, :p1p1) == 2
      {m2, s} = put(s, first, "Conclave Mentor")
      out = s |> act!({:activate, falcon, 0}) |> pay() |> resolve()
      assert counters(out, falcon, :p1p1) == 3
      # Entering with counters, too: Wildgrowth Archaic for two colours has 2 + 2.
      {arch, s} = give(s, first, "Wildgrowth Archaic")
      entered = s |> cast(arch) |> resolve()
      [%{id: a}] = mine(entered, first, "Wildgrowth Archaic")

      spent =
        entered
        |> State.permanent(a)
        |> Map.get(:spent)
        |> Map.keys()
        |> Enum.reject(&(&1 == :C))
        |> length()

      assert counters(entered, a, :p1p1) == spent + 2
      # An opponent's creature gets one.
      {yoshi, s} = put(s, first, "Yoshimaru, Scrappy Stray")
      one = s |> act!({:activate, yoshi, 0}) |> act!(permanent(theirs)) |> pay() |> resolve()
      assert counters(one, theirs, :p1p1) == 1
      s = State.update_permanent(s, mentor, &%{&1 | counters: %{p1p1: 3}})
      s = s |> buried(m2) |> buried(mentor) |> act!(:pass) |> finish()
      assert life(s, first) == 27
      assert on_battlefield?(s, theirs_target)
    end
  end

  test "Mikey & Leo: a card the first time each turn you put counters on a creature of yours" do
    {s, first, second} = table()
    s = lands(s, first, "Plains", 4)
    {_, s} = put(s, first, "Mikey & Leo, Chaos & Order")
    {[f1, f2], s} = put_all(s, first, ["Abzan Falconer", "Abzan Falconer"])
    hand = length(hand(s, first))
    s = s |> act!({:activate, f1, 0}) |> pay() |> resolve()
    assert length(hand(s, first)) == hand + 1
    s = s |> act!({:activate, f2, 0}) |> pay() |> resolve()
    assert length(hand(s, first)) == hand + 1

    # -1/-1 counters count, even if the creature dies of them; an opponent's creature doesn't.
    s = pass_until(s, at(3, :main1))
    {yawg, s} = put(s, first, "Yawgmoth, Thran Physician")
    {elves, s} = put(s, first, "Llanowar Elves")
    {theirs, s} = put(s, second, "Serra Angel")
    {_, s} = put(s, first, "Edge Rover")
    hand = length(hand(s, first))

    on_theirs =
      s
      |> act!({:activate, yawg, 0})
      |> act!(permanent(theirs))
      |> pick("Edge Rover")
      |> resolve()

    assert length(hand(on_theirs, first)) == hand + 1

    s =
      s |> act!({:activate, yawg, 0}) |> act!(permanent(elves)) |> pick("Edge Rover") |> resolve()

    refute on_battlefield?(s, elves)
    assert length(hand(s, first)) == hand + 2
  end

  describe "Anim Pakal, Thousandth Moon" do
    test "attacking with a non-Gnome: a counter, then that many attacking Gnomes; not only Gnomes" do
      {s, first, second} = table()
      {pakal, s} = put(s, first, "Anim Pakal, Thousandth Moon")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> to_attacks() |> act!({:attack, bears}) |> act!(:done)

      gone =
        s
        |> State.update_permanent(pakal, &%{&1 | counters: %{p1p1: 2}})
        |> buried(pakal)
        |> resolve()
        |> finish()

      assert length(mine(gone, first, "Gnome")) == 2
      s = s |> resolve() |> finish()
      assert [%{id: gnome, tapped: true}] = mine(s, first, "Gnome")
      assert counters(s, pakal, :p1p1) == 1 and gnome in s.attackers
      s = play_until(s, &(&1.step == :main2))
      assert life(s, second) == 17
      s = pass_until(s, &(&1.turn == 5 and &1.step == :declare_attackers))
      s = s |> act!({:attack, gnome}) |> act!(:done)
      assert s.stack == []
    end
  end

  test "Ezio, Brash Novice: a counter attacking; with two of any kind first strike and an Assassin" do
    {s, first, second} = table()
    {ezio, s} = put(s, first, "Ezio, Brash Novice", counters: %{stun: 1})
    s = State.update_permanent(s, ezio, &%{&1 | counters: %{lore: 1}})
    {bears, s} = put(s, second, "Llanowar Elves")
    refute has?(s, ezio, :first_strike)
    s = s |> to_attacks() |> act!({:attack, ezio}) |> act!(:done) |> resolve()
    assert counters(s, ezio, :p1p1) == 1 and has?(s, ezio, :first_strike)
    types = Characteristics.subtypes(s, State.permanent(s, ezio))
    assert :assassin in types and :human in types
    s = s |> pass_until(&asked?(&1, :block)) |> block([{bears, ezio}]) |> finish_combat()
    refute on_battlefield?(s, bears)
    assert damage(s, ezio) == 0
  end

  describe "Niko, Light of Hope" do
    test "two Shards; they become the exiled creature until the end step, when it comes back" do
      {s, first, _} = table()
      s = rich(s, first)
      {id, s} = give(s, first, "Niko, Light of Hope")
      s = s |> cast(id) |> resolve()
      assert [%{id: s1, card: card}, _] = mine(s, first, "Shard")
      assert card.types == [:enchantment]
      hand = length(hand(s, first))
      drawn = s |> act!({:activate, s1, 0}) |> pay() |> resolve() |> finish()
      assert length(hand(drawn, first)) == hand + 1 and length(mine(drawn, first, "Shard")) == 1
      [%{id: niko}] = mine(s, first, "Niko, Light of Hope")
      {angel, s} = put(s, first, "Serra Angel", counters: %{p1p1: 1})
      s = State.update_permanent(s, niko, &%{&1 | summoning_sick: false})
      s = act!(s, {:activate, niko, 0})
      s = if asked?(s, :target), do: act!(s, permanent(angel)), else: s
      s = s |> pay()
      gone = s |> buried(angel) |> resolve()
      assert length(mine(gone, first, "Shard")) == 2
      s = resolve(s)
      refute on_battlefield?(s, angel)
      assert length(mine(s, first, "Serra Angel")) == 2
      assert size(s, s1) == {4, 4} and has?(s, s1, :flying)
      s = play_until(s, at(2, :upkeep))
      assert length(mine(s, first, "Shard")) == 2
      assert [%{counters: c}] = mine(s, first, "Serra Angel")
      assert c == %{}
    end
  end

  defp token(s, p, name) do
    card = Doppelgang.Card.token(name)
    o = %Doppelgang.Object{id: s.next_id, card: card, owner: p, controller: p, token: true}
    %{State.put_battlefield(s, s.battlefield ++ [o]) | next_id: s.next_id + 1}
  end
end
