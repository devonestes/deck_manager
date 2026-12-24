defmodule Doppelgang.NextSharedMoreTest do
  # Corrections of rules of the shared list, and the cards that came after them.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Card, Characteristics, Object, Oracle, State, View}
  alias Doppelgang.Agents.Rules

  defp card(text) do
    {:ok, card, _} = Oracle.parse(text)
    struct!(Card, Map.drop(card, [:faces, :whole]))
  end

  defp put_card(s, p, card, attrs \\ []) do
    object = struct!(Object, [id: s.next_id, card: card, owner: p, controller: p] ++ attrs)
    {object.id, %{State.put_battlefield(s, s.battlefield ++ [object]) | next_id: s.next_id + 1}}
  end

  test "two abilities that read the same each trigger once each turn (603.2h)" do
    twice =
      card("""
      Test Twin {1}{W}
      Creature — Human 2/2
      Whenever you cast a creature spell, draw a card. This ability triggers only once each turn.
      Whenever you cast a creature spell, draw a card. This ability triggers only once each turn.
      """)

    assert [%{place: 0}, %{place: 1}] = twice.triggers
    {s, a, _b} = table()
    s = rich(s, a)
    {_, s} = put_card(s, a, twice)
    s = State.update_player(s, a, &%{&1 | hand: []})
    {bears, s} = give(s, a, "Grizzly Bears")
    s = s |> cast(bears) |> finish()
    assert length(hand(s, a)) == 2
    {bears, s} = give(s, a, "Grizzly Bears")
    s = s |> cast(bears) |> finish()
    assert length(hand(s, a)) == 2
  end

  test "Ashaya makes a land of what another static ability makes a creature (613.8)" do
    types = fn s, id -> Enum.sort(Characteristics.types(s, State.permanent(s, id))) end

    for order <- [:ashaya_first, :aura_first] do
      {s, a, b} = table()

      {s, splitter} =
        case order do
          :ashaya_first ->
            {_, s} = put(s, a, "Ashaya, Soul of the Wild")
            {splitter, s} = put(s, a, "Bonesplitter")
            {_, s} = put(s, a, "Puppet Crafting", attached_to: splitter)
            {s, splitter}

          :aura_first ->
            {splitter, s} = put(s, a, "Bonesplitter")
            {_, s} = put(s, a, "Puppet Crafting", attached_to: splitter)
            {_, s} = put(s, a, "Ashaya, Soul of the Wild")
            {s, splitter}
        end

      assert types.(s, splitter) == [:artifact, :creature, :land]
      assert :forest in Characteristics.subtypes(s, State.permanent(s, splitter))
      # Two lands: Ashaya itself, and the Equipment that is a creature.
      [%{id: ashaya}] = mine(s, a, "Ashaya, Soul of the Wild")
      assert size(s, ashaya) == {2, 2}
      # Not one that isn't a creature, nor another player's.
      {other, s} = put(s, a, "Bonesplitter")
      {theirs, s} = put(s, b, "Bonesplitter")
      {_, s} = put(s, b, "Puppet Crafting", attached_to: theirs)
      assert types.(s, other) == [:artifact]
      assert types.(s, theirs) == [:artifact, :creature]
    end
  end

  defp agent(s) do
    d = decision(s)

    {choice, _} =
      Rules.choose(View.for_player(s, d.player), d, Rules.init(d.player, consider: false))

    choice
  end

  defp exile(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp library(s, p), do: for(o <- State.player(s, p).library, do: o.card.name)

  test "Agonizing Remorse: a nonland card from the hand or any card from the graveyard" do
    {s, a, b} = table()
    s = rich(s, a)
    s = State.update_player(s, b, &%{&1 | hand: [], graveyard: []})
    {bears, s} = give(s, b, "Grizzly Bears")
    {forest, s} = give(s, b, "Forest")
    {buried, s} = in_graveyard(s, b, "Forest")
    {remorse, s} = give(s, a, "Agonizing Remorse")
    s = s |> cast(remorse, [{:player, b}]) |> resolve()
    assert %{kind: :choose_from_hand, options: options} = decision(s)
    assert Enum.sort(options) == Enum.sort(choose: bears, choose: buried)
    refute {:choose, forest} in options
    # The rules agent takes the card that's still to be played.
    assert agent(s) == {:choose, bears}
    s = s |> act!({:choose, buried}) |> finish()
    assert exile(s, b) == ["Forest"] and graveyard(s, b) == []
    assert hand(s, b) |> Enum.sort() == ["Forest", "Grizzly Bears"]
    assert life(s, a) == 19
  end

  test "Agonizing Remorse: with an empty hand, a card from the graveyard" do
    {s, a, b} = table()
    s = rich(s, a)
    s = State.update_player(s, b, &%{&1 | hand: [], graveyard: []})
    {buried, s} = in_graveyard(s, b, "Grizzly Bears")
    {remorse, s} = give(s, a, "Agonizing Remorse")
    s = s |> cast(remorse, [{:player, b}]) |> resolve()
    assert options(s) == [choose: buried]
    s = finish(s)
    assert exile(s, b) == ["Grizzly Bears"] and life(s, a) == 19
  end

  test "Thought-Stalker Warlock: the opponent's hand is seen only if they lost life this turn" do
    for lost? <- [true, false] do
      {s, a, b} = table()
      s = rich(s, a)
      s = State.update_player(s, b, &%{&1 | hand: []})
      {bears, s} = give(s, b, "Grizzly Bears")
      {_, s} = give(s, b, "Forest")

      s =
        if lost?, do: State.event(s, {:lose_life, b, 1}), else: State.event(s, {:lose_life, a, 1})

      {warlock, s} = give(s, a, "Thought-Stalker Warlock")
      s = s |> cast(warlock) |> resolve()
      s = if decision(s).kind == :target, do: act!(s, {:target, {:player, b}}), else: s
      s = pass_until(s, &(&1.pending != nil or &1.stack == []))

      if lost? do
        assert %{kind: :choose_from_hand, player: ^a, options: [choose: ^bears]} = decision(s)
        s = finish(s)
        assert hand(s, b) == ["Forest"]
      else
        # They choose what to discard themselves.
        assert %{kind: :discard, player: ^b} = decision(s)
        s = finish(s)
        assert length(hand(s, b)) == 1
      end
    end
  end

  test "Riverchurn Monument: any number of target players each mill" do
    {s, a, b} = table()
    s = rich(s, a)
    {monument, s} = put(s, a, "Riverchurn Monument")
    s = State.update_player(s, a, &%{&1 | graveyard: []})
    s = State.update_player(s, b, &%{&1 | graveyard: []})
    cards = &length(State.player(s, &1).library)
    {mine, theirs} = {cards.(a), cards.(b)}
    s = act!(s, {:activate, monument, 0})
    # The same player can't be chosen twice (115.3).
    s = act!(s, {:target, {:player, a}})
    refute {:target, {:player, a}} in options(s)
    s = s |> act!({:target, {:player, b}}) |> pay() |> finish()
    assert length(graveyard(s, a)) == 2 and length(graveyard(s, b)) == 2
    assert length(library(s, a)) == mine - 2 and length(library(s, b)) == theirs - 2
    # Exhaust: as many as are in each one's graveyard, for one player only here.
    s = pass_until(s, at(3, :main1))
    {_, s} = in_graveyard(s, b, "Forest")
    in_graveyard = length(graveyard(s, a))
    theirs_before = length(graveyard(s, b))
    assert theirs_before >= 3
    s = act!(s, {:activate, monument, 1})
    s = s |> act!({:target, {:player, b}}) |> act!(:no_target) |> pay() |> finish()
    assert {length(graveyard(s, b)), length(graveyard(s, a))} == {2 * theirs_before, in_graveyard}
    # 702.177a: only once.
    s = pass_until(s, at(5, :main1))
    refute {:activate, monument, 1} in options(s)
    assert {:activate, monument, 0} in options(s)
  end

  test "Recursive Recruitment: two Cadets, with counters only when cast from the graveyard" do
    {s, a, _b} = table()
    s = rich(s, a, 4)
    s = State.update_player(s, a, &%{&1 | graveyard: []})
    s = Enum.reduce(1..7, s, fn _, s -> s |> in_graveyard(a, "Forest") |> elem(1) end)
    {recruitment, s} = give(s, a, "Recursive Recruitment")
    s = s |> cast(recruitment) |> finish()
    assert [one, two] = mine(s, a, "Cadet")
    assert size(s, one.id) == {2, 2} and size(s, two.id) == {2, 2}
    assert Enum.sort(one.card.subtypes) == [:soldier, :wizard] and one.card.colours == []
    # Eight cards in the graveyard now; cast from there it's on the stack: seven, two counters.
    [%{id: again}] =
      Enum.filter(State.player(s, a).graveyard, &(&1.card.name == "Recursive Recruitment"))

    s = s |> act!({:flashback, again}) |> pay() |> finish()
    assert [_, _, three, four] = mine(s, a, "Cadet")
    assert size(s, three.id) == {4, 4} and size(s, four.id) == {4, 4}
    assert size(s, one.id) == {2, 2}
    assert "Recursive Recruitment" in exile(s, a)
  end

  test "Cruel Calculations: a card for each put into the player's graveyard from their library this turn" do
    {s, a, b} = table()
    s = rich(s, a)
    {monument, s} = put(s, a, "Riverchurn Monument")
    s = act!(s, {:activate, monument, 0})
    s = s |> act!({:target, {:player, b}}) |> act!(:no_target) |> pay() |> finish()
    # One that went there from elsewhere doesn't count; one that left it again does.
    {_, s} = in_graveyard(s, b, "Forest")

    [gone | _] =
      State.player(s, b).graveyard |> Enum.reject(&(&1.card.name == "Forest" and &1.moved == nil))

    {_, s} = State.move(s, b, :graveyard, gone.id, :exile)
    s = State.update_player(s, a, &%{&1 | hand: []})
    {calculations, s} = give(s, a, "Cruel Calculations")
    s = s |> cast(calculations, [{:player, b}]) |> finish()
    assert length(hand(s, a)) == 2
    # Nothing for a player who milled nothing, nor on a later turn.
    s = pass_until(s, at(3, :main1))
    s = State.update_player(s, a, &%{&1 | hand: []})
    {calculations, s} = give(s, a, "Cruel Calculations")
    s = s |> cast(calculations, [{:player, b}]) |> finish()
    assert hand(s, a) == []
  end

  test "Territory Culler: the top card to hand if it's a creature, or to the graveyard" do
    for {top, answers, hand, graveyard} <- [
          {"Grizzly Bears", [:yes], ["Grizzly Bears"], []},
          {"Grizzly Bears", [:no, :yes], [], ["Grizzly Bears"]},
          {"Grizzly Bears", [:no, :no], [], []},
          {"Island", [:yes], [], ["Island"]},
          {"Island", [:no], [], []}
        ] do
      {s, a, _b} = table()
      {_, s} = put(s, a, "Territory Culler")
      s = State.update_player(s, a, &%{&1 | hand: [], graveyard: []})
      {_, s} = on_top(s, a, top)
      {forest, s} = give(s, a, "Forest")
      s = act!(s, {:play_land, forest})
      s = pass_until(s, &(&1.pending != nil or &1.stack == []))

      s =
        Enum.reduce(answers, s, fn answer, s ->
          assert %{kind: :may} = decision(s)
          s = act!(s, answer)
          if s.pending != nil and decision(s).kind != :may, do: act!(s, hd(options(s))), else: s
        end)

      s = finish(s)
      assert {top, answers, hand(s, a), graveyard(s, a)} == {top, answers, hand, graveyard}
      if hand == [] and graveyard == [], do: assert(hd(library(s, a)) == top)
    end
  end

  test "Cache Grab: Food for a Squirrel you control or one returned to your hand" do
    for {took, squirrel?, food} <- [
          {"Toski, Bearer of Secrets", false, 1},
          {"Forest", false, 0},
          {"Forest", true, 1}
        ] do
      {s, a, _b} = table()
      s = rich(s, a)
      s = State.update_player(s, a, &%{&1 | hand: [], graveyard: []})
      s = if squirrel?, do: s |> put(a, "Toski, Bearer of Secrets") |> elem(1), else: s

      {_, s} =
        Enum.map_reduce(
          ["Lightning Bolt", "Island", "Forest", "Toski, Bearer of Secrets"],
          s,
          &on_top(&2, a, &1)
        )

      {grab, s} = give(s, a, "Cache Grab")
      s = s |> cast(grab) |> resolve()
      # A permanent card only: not the instant.
      s = act!(s, :yes)
      cards = decision(s).context.cards
      assert length(options(s)) == 3 and "Lightning Bolt" not in Enum.map(cards, & &1.card.name)
      %{id: id} = Enum.find(cards, &(&1.card.name == took))
      s = s |> act!({:take, [id]}) |> finish()
      assert hand(s, a) == [took]
      assert length(graveyard(s, a)) == 4
      assert {took, squirrel?, length(mine(s, a, "Food"))} == {took, squirrel?, food}
    end
  end

  test "Sorceress's Schemes: an instant or sorcery from the graveyard, or an exiled card with flashback" do
    {s, a, b} = table()
    s = rich(s, a)
    s = State.update_player(s, a, &%{&1 | hand: [], graveyard: [], exile: []})
    {bolt, s} = in_graveyard(s, a, "Lightning Bolt")
    {_bears, s} = in_graveyard(s, a, "Grizzly Bears")
    {theirs, s} = in_graveyard(s, b, "Lightning Bolt")
    # Exiled: one with flashback, one without, and another player's with flashback.
    {twice, s} = in_graveyard(s, a, "Think Twice")
    {exiled, s} = State.move(s, a, :graveyard, twice, :exile)
    {plain, s} = in_graveyard(s, a, "Shock")
    {plain, s} = State.move(s, a, :graveyard, plain, :exile)
    {other, s} = in_graveyard(s, b, "Think Twice")
    {other, s} = State.move(s, b, :graveyard, other, :exile)
    {schemes, s} = give(s, a, "Sorceress's Schemes")
    s = act!(s, {:cast, schemes})
    assert Enum.sort(options(s)) == Enum.sort(target: {:card, bolt}, target: {:card, exiled.id})
    refute {:target, {:card, theirs}} in options(s)

    refute {:target, {:card, plain.id}} in options(s) or
             {:target, {:card, other.id}} in options(s)

    s = s |> act!({:target, {:card, exiled.id}}) |> pay() |> resolve()
    assert hand(s, a) == ["Think Twice"] and exile(s, a) == ["Shock"]
    assert State.player(s, a).mana[:R] == 1
    # From the graveyard too, cast with flashback.
    [%{id: again}] =
      Enum.filter(State.player(s, a).graveyard, &(&1.card.name == "Sorceress's Schemes"))

    s = s |> act!({:flashback, again}) |> act!({:target, {:card, bolt}}) |> pay() |> resolve()
    assert Enum.sort(hand(s, a)) == ["Lightning Bolt", "Think Twice"]
    assert "Sorceress's Schemes" in exile(s, a)
  end

  describe "K'rrik, Son of Yawgmoth: 2 life for each {B} in a cost" do
    test "of a spell, for its controller only" do
      {s, a, b} = table()
      {krrik, s} = put(s, a, "K'rrik, Son of Yawgmoth")
      {duress, s} = give(s, a, "Duress")
      assert {:cast, duress} in options(s)
      s = s |> act!({:cast, duress}) |> act!({:target, {:player, b}})
      assert %{kind: :pay, options: [phyrexian: :B]} = decision(s)
      assert agent(s) == {:phyrexian, :B}
      s = s |> act!({:phyrexian, :B}) |> finish()
      assert life(s, a) == 18
      # "Whenever you cast a black spell".
      assert counters(s, krrik, :p1p1) == 1
      # With a Swamp, the mana or the life.
      s = lands(s, a, "Swamp", 1)
      {duress, s} = give(s, a, "Duress")
      s = s |> act!({:cast, duress}) |> act!({:target, {:player, b}})

      assert {:phyrexian, :B} in options(s) and
               Enum.any?(options(s), &match?({:activate, _, _}, &1))

      # The rules agent taps the land.
      assert {:activate, _, _} = agent(s)
      s = s |> pay() |> finish()
      assert life(s, a) == 18
      # Not their opponent.
      s = pass_until(s, at(2, :main1))
      {theirs, s} = give(s, b, "Duress")
      refute {:cast, theirs} in options(s)
    end

    test "of an activated ability, and of a cost paid as an ability resolves" do
      {s, a, _b} = table()
      {_, s} = put(s, a, "K'rrik, Son of Yawgmoth")
      {ogre, s} = put(s, a, "Hidetsugu, Devouring Chaos")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = s |> act!({:activate, ogre, 0}) |> act!({:sacrifice, bears})
      assert options(s) == [phyrexian: :B]
      s = s |> act!({:phyrexian, :B}) |> finish()
      assert life(s, a) == 18
      # "You may pay {B}. If you do, return this card from your graveyard to your hand."
      s = State.update_player(s, a, &%{&1 | hand: [], graveyard: []})
      {_, s} = in_graveyard(s, a, "Shambling Cie'th")
      s = lands(s, a, "Mountain", 1)
      {shock, s} = give(s, a, "Shock")
      s = s |> cast(shock, [{:player, a}]) |> act!(:pass) |> act!(:pass)
      s = if decision(s).kind == :may, do: act!(s, :yes), else: s
      assert {:phyrexian, :B} in options(s)
      assert agent(s) in options(s)
      s = s |> act!({:phyrexian, :B}) |> finish()
      assert hand(s, a) == ["Shambling Cie'th"]
      assert life(s, a) == 18 - 2 - 2
    end

    test "a Phyrexian symbol of its own is paid with {B} or 2 life (107.4f)" do
      {s, a, _b} = table()
      s = lands(s, a, "Forest", 4)
      {krrik, s} = give(s, a, "K'rrik, Son of Yawgmoth")
      s = act!(s, {:cast, krrik})
      s = finish(s, fn d -> Enum.find(d.options, hd(d.options), &match?({:phyrexian, _}, &1)) end)
      assert [_] = mine(s, a, "K'rrik, Son of Yawgmoth")
      assert life(s, a) == 14
    end
  end

  test "Getaway Glamer: destroys only a creature no other creature has more power than" do
    for {target, dies?} <- [
          {"Colossal Dreadmaw", true},
          {"Grizzly Bears", false},
          {"Llanowar Elves", true}
        ] do
      {s, a, b} = table()
      s = rich(s, a)
      # 6/6, 2/2, and with two alike: tied for the greatest is no greater.
      names =
        if target == "Llanowar Elves",
          do: [target, target],
          else: ["Colossal Dreadmaw", "Grizzly Bears"]

      {ids, s} = put_all(s, b, names)
      id = Enum.at(ids, Enum.find_index(names, &(&1 == target)))
      {glamer, s} = give(s, a, "Getaway Glamer")
      s = s |> act!({:cast, glamer}) |> act!({:modes, [1]})
      assert {:target, {:permanent, id}} in options(s)
      s = s |> act!({:target, {:permanent, id}}) |> pay() |> finish()
      assert {target, on_battlefield?(s, id)} == {target, not dies?}
      assert "Getaway Glamer" in graveyard(s, a)
    end
  end

  test "Getaway Glamer: the nontoken creature exiled comes back at the next end step" do
    {s, a, _b} = table()
    s = rich(s, a)
    {bears, s} = put(s, a, "Grizzly Bears")
    {glamer, s} = give(s, a, "Getaway Glamer")
    s = s |> act!({:cast, glamer}) |> act!({:modes, [0]})
    s = s |> act!({:target, {:permanent, bears}}) |> pay() |> finish()
    assert mine(s, a, "Grizzly Bears") == [] and "Grizzly Bears" in exile(s, a)
    s = pass_until(s, at(2, :upkeep))
    assert [_] = mine(s, a, "Grizzly Bears")
  end

  test "Swallowed by Leviathan: {1} for each card in the graveyard after surveilling" do
    for {lands, countered?} <- [{1, true}, {2, false}] do
      {s, a, b} = table()
      s = rich(s, a)
      s = State.update_player(s, a, &%{&1 | graveyard: []})
      {_, s} = in_graveyard(s, a, "Forest")
      s = pass_until(s, at(2, :main1))
      s = lands(s, b, "Forest", 2 + lands)
      {bears, s} = give(s, b, "Grizzly Bears")
      s = cast(s, bears)
      [%{id: spell}] = s.stack
      s = act!(s, :pass)
      {leviathan, s} = give(s, a, "Swallowed by Leviathan")
      s = s |> cast(leviathan, [{:spell, spell}]) |> pass_until(&(&1.pending != nil))
      # Surveil 2: one card into the graveyard, one kept. With the spell itself still on the
      # stack, two cards there: {2}.
      assert %{kind: :surveil} = decision(s)

      s =
        finish(s, fn d ->
          case d.kind do
            :surveil -> Enum.find(d.options, hd(d.options), &match?({:surveil, [_], [_]}, &1))
            :pay_unless -> Enum.find(d.options, :decline, &(&1 != :decline))
            _ -> hd(d.options)
          end
        end)

      assert length(graveyard(s, a)) == 3
      assert {lands, mine(s, b, "Grizzly Bears") == []} == {lands, countered?}
    end
  end
end
