defmodule Doppelgang.CompanionTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Audit, Card, Companion, Determinize, Knowledge, State}
  alias Doppelgang.Agents.{Random, Rules}
  alias Doppelgang.Entity.Encode

  @lurrus "Lurrus of the Dream-Den"
  @yorion "Yorion, Sky Nomad"
  @lutri "Lutri, the Spellchaser"
  @zirda "Zirda, the Dawnwaker"

  defp plains(n), do: List.duplicate("Plains", n)
  defp cards(names), do: Enum.map(names, &Card.get/1)
  defp condition(name), do: Card.get(name).companion
  defp read(text), do: Doppelgang.Oracle.Companion.read(text) |> elem(1)

  # A game where the first player starts with a companion and is asked about it.
  defp asked(deck, companion, other \\ plains(40), opts \\ []) do
    decks = [Companion.attach(deck, companion), other]
    s = Doppelgang.new(decks, [seed: 1, shuffle: false] ++ opts)
    first = decision(s).player
    act!(s, if(first == 0, do: :play, else: :draw))
  end

  # Both keep, the companion revealed; at the first player's first main phase with `lands`.
  defp playing(deck, companion, lands \\ 3) do
    s = asked(deck, companion)
    s = act!(s, hd(options(s))) |> act!(:keep) |> act!(:keep)
    s |> lands(0, "Plains", lands) |> pass_until(at(1, :main1))
  end

  defp outside(s, p \\ 0), do: State.player(s, p).companion

  defp take(s), do: Enum.find(options(s), &match?({:take_companion, _}, &1))

  describe "conditions on a starting deck" do
    test "each permanent card's mana value, instants and sorceries aside" do
      ok = cards(["Plains", "Grizzly Bears", "Lightning Bolt", "Divination"])
      assert Companion.met?(condition(@lurrus), ok)
      refute Companion.met?(condition(@lurrus), cards(["Giant Spider"]) ++ ok)

      assert [%{name: "Giant Spider"}] =
               Companion.breaking(condition(@lurrus), cards(["Giant Spider"]) ++ ok)
    end

    test "different names, lands aside" do
      ok = cards(["Plains", "Plains", "Lightning Bolt", "Grizzly Bears"])
      assert Companion.met?(condition(@lutri), ok)
      twice = ok ++ cards(["Lightning Bolt"])
      refute Companion.met?(condition(@lutri), twice)
      assert [%{name: "Lightning Bolt"}] = Companion.breaking(condition(@lutri), twice)
      assert [pool] = Companion.restrict(condition(@lutri), twice)
      assert Companion.met?(condition(@lutri), pool)
    end

    test "twenty cards more than the minimum" do
      refute Companion.met?(condition(@yorion), cards(plains(59)))
      assert Companion.met?(condition(@yorion), cards(plains(60)))
      refute Companion.met?(condition(@yorion), cards(plains(60)), 60)
      assert Companion.deck_size(condition(@yorion)) == 60
      assert Companion.deck_size(condition(@lurrus)) == 40
    end

    test "each permanent card an activated ability: mana, loyalty and hand abilities count" do
      yes = [
        "Plains",
        "Llanowar Elves",
        "Jace, the Mind Sculptor",
        "Lightning Bolt",
        "Bonesplitter"
      ]

      for name <- yes, do: assert(Companion.met?(condition(@zirda), cards([name])), name)

      for name <- ["Grizzly Bears", "Tamiyo, Inquisitive Student"],
          do: refute(Companion.met?(condition(@zirda), cards([name])), name)
    end

    test "even mana values only (Gyruda)" do
      c = read("Your starting deck contains only cards with even mana values.")
      assert Companion.met?(c, cards(["Plains", "Grizzly Bears", "Giant Spider"]))
      refute Companion.met?(c, cards(["Lightning Bolt"]))
    end

    test "no mana symbol twice (Jegantha), generic mana being one symbol" do
      c =
        read(
          "No card in your starting deck has more than one of the same mana symbol in its mana cost."
        )

      assert Companion.met?(c, cards(["Plains", "Grizzly Bears", "Giant Spider"]))
      refute Companion.met?(c, cards(["Counterspell"]))
      refute Companion.met?(c, cards([@lurrus]))
    end

    test "each creature card of some types (Kaheera)" do
      c =
        read(
          "Each creature card in your starting deck is a Cat, Elemental, Nightmare, Dinosaur, or Beast card."
        )

      assert Companion.met?(c, cards(["Plains", @lurrus, @lutri, "Lightning Bolt"]))
      refute Companion.met?(c, cards(["Grizzly Bears"]))
    end

    test "only one kind of card and lands (Keruga, Obosh)" do
      c =
        read(
          "Your starting deck contains only cards with mana value 3 or greater and land cards."
        )

      assert Companion.met?(c, cards(["Plains", @lurrus, "Divination"]))
      refute Companion.met?(c, cards(["Grizzly Bears"]))
      c = read("Your starting deck contains only cards with odd mana values and land cards.")
      assert Companion.met?(c, cards(["Plains", @lurrus, "Lightning Bolt"]))
      refute Companion.met?(c, cards(["Grizzly Bears"]))
    end

    test "each nonland card shares a card type (Umori)" do
      c = read("Each nonland card in your starting deck shares a card type.")
      deck = cards(["Plains", "Grizzly Bears", "Ornithopter", @lurrus])
      assert Companion.met?(c, deck)
      mixed = deck ++ cards(["Lightning Bolt"])
      refute Companion.met?(c, mixed)
      assert [%{name: "Lightning Bolt"}] = Companion.breaking(c, mixed)
      for pool <- Companion.restrict(c, mixed), do: assert(Companion.met?(c, pool))
    end

    test "a condition that can't be read stops the card" do
      text = """
      Odd One {1}{W}
      Creature — Cat 2/2
      Companion — Each card in your starting deck is foil. (If this card is your chosen companion, you may put it into your hand from outside the game for {3} as a sorcery.)
      """

      file = Path.join(System.tmp_dir!(), "odd_one_#{System.unique_integer([:positive])}.txt")
      File.write!(file, text)
      on_exit(fn -> File.rm(file) end)
      assert_raise ArgumentError, ~r/Companion/, fn -> Doppelgang.Oracle.read!(file) end
    end

    test "is shown as printed" do
      assert Companion.text(Card.get(@lurrus)) ==
               "Each permanent card in your starting deck has mana value 2 or less"
    end
  end

  test "a deck carries its companion at the end of the list" do
    deck = Companion.attach(plains(40), @lurrus)
    assert length(deck) == 41
    assert Companion.chosen(deck) == @lurrus and Companion.starting(deck) == plains(40)
    assert Companion.attach(deck, @yorion) |> Companion.chosen() == @yorion
    assert Companion.attach(deck, nil) == plains(40)
    assert Companion.chosen(plains(40)) == nil
  end

  describe "before the game (103.2b)" do
    test "a player may reveal it after who starts is settled and before any card is drawn" do
      s = asked(plains(40), @lurrus)

      assert %{kind: :companion, player: 0, options: [{:reveal_companion, id}, :no_companion]} =
               decision(s)

      assert State.hand(s, 0) == [] and length(State.player(s, 0).library) == 40
      # The opponent knows nothing of it until it's revealed.
      refute inspect(Doppelgang.view(s, 1), limit: :infinity) =~ @lurrus
      s = act!(s, {:reveal_companion, id})
      assert %{kind: :mulligan} = decision(s)
      assert [%{card: %{name: @lurrus}}] = Doppelgang.view(s, 1).players[0].companion
      assert length(State.hand(s, 0)) == 7 and length(State.player(s, 0).library) == 33
      assert {:companion, 0, @lurrus} in Doppelgang.events(s)
    end

    test "turned down, it stays outside for good, unknown to the opponent" do
      s = asked(plains(40), @lurrus) |> act!(:no_companion) |> act!(:keep) |> act!(:keep)
      s = s |> lands(0, "Plains", 5) |> pass_until(at(1, :main1))
      assert outside(s) == [] and take(s) == nil
      assert [%{card: %{name: @lurrus}}] = Doppelgang.view(s, 0).sideboard
      refute inspect(Doppelgang.view(s, 1), limit: :infinity) =~ @lurrus
    end

    test "a deck that doesn't meet the condition isn't asked" do
      for {deck, companion} <- [
            {["Giant Spider" | plains(39)], @lurrus},
            {plains(59), @yorion},
            {["Grizzly Bears" | plains(39)], @zirda},
            {["Lightning Bolt", "Lightning Bolt" | plains(38)], @lutri}
          ],
          do: assert(%{kind: :mulligan} = decision(asked(deck, companion)))

      assert %{kind: :companion} = decision(asked(plains(60), @yorion))

      assert %{kind: :mulligan} =
               decision(asked(plains(60), @yorion, plains(60), minimum_deck: 60))
    end

    test "both players may, the starting player first" do
      deck = Companion.attach(plains(40), @zirda)
      s = Doppelgang.new([deck, deck], seed: 1) |> act!(:play)
      [first, second] = s.order
      assert %{kind: :companion, player: ^first} = decision(s)
      s = act!(s, hd(options(s)))
      assert %{kind: :companion, player: ^second} = decision(s)
      s = act!(s, hd(options(s)))
      assert %{kind: :mulligan, player: ^first} = decision(s)
      assert [_] = outside(s, 0)
      assert [_] = outside(s, 1)
    end
  end

  describe "in the game (116.2g)" do
    test "{3} puts it into the hand without the stack, once, and it can be cast" do
      s = playing(plains(40), @lurrus, 6)
      [%{id: id}] = outside(s)
      hand = length(State.hand(s, 0))
      s = s |> act!({:take_companion, id}) |> pay()
      assert s.stack == [] and s.priority == 0 and outside(s) == [] and take(s) == nil
      assert length(State.hand(s, 0)) == hand + 1
      assert %{id: new} = Enum.find(State.hand(s, 0), &(&1.card.name == @lurrus))
      assert Enum.any?(Doppelgang.events(s), &match?({:companion_to_hand, 0, @lurrus, ^new}, &1))
      s = s |> cast(new) |> resolve()
      assert Enum.any?(s.battlefield, &(&1.card.name == @lurrus))
      # It dies like any card, into the graveyard.
      permanent = Enum.find(s.battlefield, &(&1.card.name == @lurrus))
      {_, s} = State.leave_battlefield(s, permanent, :graveyard)
      assert @lurrus in graveyard(s, 0)
    end

    test "each of the four, from a deck that meets it" do
      for {deck, name} <- [
            {plains(40), @lurrus},
            {plains(60), @yorion},
            {plains(40), @lutri},
            {plains(40), @zirda}
          ] do
        s = playing(deck, name)
        s = s |> act!(take(s)) |> pay()
        assert Enum.any?(State.hand(s, 0), &(&1.card.name == name))
      end
    end

    test "only as a sorcery, with {3}, and only its owner" do
      s = playing(plains(40), @lurrus, 2)
      assert take(s) == nil
      s = playing(plains(40), @lurrus, 3)
      assert take(s) != nil
      # Not with something on the stack, in another step, or on another player's turn.
      {bears, s2} = give(s, 0, "Savannah Lions")
      assert s2 |> cast(bears) |> take() == nil
      assert s |> pass_until(at(1, :beginning_of_combat)) |> take() == nil
      assert s |> pass_until(at(1, :main2)) |> take() != nil
      assert s |> pass_until(&(&1.turn == 2 and &1.step == :main1)) |> take() == nil
    end
  end

  describe "what each player knows" do
    test "guesses of the hidden cards leave it outside until it's taken, then know it's in hand" do
      deck = plains(20) ++ List.duplicate("Grizzly Bears", 20)
      # With the three lands `playing` puts on the battlefield.
      decks = %{0 => deck ++ plains(3), 1 => plains(40)}
      s = playing(deck, @lurrus)

      for p <- [0, 1] do
        {guess, _} = Determinize.sample(Doppelgang.view(s, p), decks, :rand.seed_s(:exsss, 1))
        assert [%{card: %{name: @lurrus}}] = outside(guess)
        player = State.player(guess, 0)
        refute Enum.any?(player.hand ++ player.library, &(&1.card.name == @lurrus))
      end

      s = s |> act!(take(s)) |> pay()
      view = Doppelgang.view(s, 1)
      assert Knowledge.known_in_hand(view, 0) == [@lurrus]
      assert Knowledge.unseen(view, 0, deck)[@lurrus] == 1

      for p <- [0, 1], seed <- 1..5 do
        {guess, _} = Determinize.sample(Doppelgang.view(s, p), decks, :rand.seed_s(:exsss, seed))
        assert outside(guess) == []
        assert Enum.any?(State.hand(guess, 0), &(&1.card.name == @lurrus))
        assert length(State.player(guess, 0).library) == length(State.player(s, 0).library)
      end
    end

    test "the numbers a network reads have a row for it, and none for an unrevealed one" do
      s = playing(plains(40), @lurrus)
      s = %{s | loop_offer: nil}
      view = Doppelgang.view(s, 0)
      [%{id: id}] = outside(s)
      position = Encode.position(view, decision(s))
      assert id in position.ids
      take = Enum.find_index(options(s), &match?({:take_companion, _}, &1))
      assert [ref, 0, 0] = Enum.at(position.refs, take)
      assert Enum.at(position.ids, ref - 1) == id
    end
  end

  describe "a state" do
    test "is sound at every step, and survives being written and read" do
      s = playing(plains(40), @lurrus, 6)
      start = Audit.start(s)
      steps = [take(s)]

      {_, faults} =
        Enum.reduce(steps ++ List.duplicate(:pay, 3), {s, []}, fn step, {s, faults} ->
          option =
            if step == :pay,
              do: Enum.find(options(s), &match?({:pay, _}, &1)) || hd(options(s)),
              else: step

          next = act!(s, option)
          {next, faults ++ Audit.check(start, s, next)}
        end)

      assert faults == []
      assert s |> :erlang.term_to_binary() |> :erlang.binary_to_term() == s
    end

    test "saved before there were companions still loads and plays on" do
      {s, first, _} = start()

      old =
        s
        |> Map.delete(:minimum_deck)
        |> Map.update!(:players, fn players ->
          Map.new(players, fn {p, player} ->
            {p, Map.drop(player, [:companion, :sideboard, :brought_in])}
          end)
        end)

      s = old |> :erlang.term_to_binary() |> :erlang.binary_to_term() |> State.upgrade()
      assert outside(s, first) == []
      s = pass_until(s, at(1, :main1))
      assert take(s) == nil
      assert Doppelgang.view(s, first).players[first].companion == []
    end
  end

  describe "agents" do
    defp bears, do: List.duplicate("Forest", 17) ++ List.duplicate("Grizzly Bears", 23)

    test "the rules agent reveals it and takes it with mana to spare" do
      deck = Companion.attach(bears(), @lurrus)
      s = asked(bears(), @lurrus)
      agent = Rules.init(0, deck: deck, opponent_deck: plains(40))
      assert {{:reveal_companion, _}, _} = Rules.choose(Doppelgang.view(s, 0), decision(s), agent)

      s = s |> act!(hd(options(s))) |> act!(:keep) |> act!(:keep)
      s = %{s | players: Map.update!(s.players, 0, &%{&1 | hand: []})}
      s = s |> lands(0, "Plains", 3) |> pass_until(at(1, :main2))
      assert {{:take_companion, _}, _} = Rules.choose(Doppelgang.view(s, 0), decision(s), agent)

      # A creature it could cast with that mana comes first.
      {bear, s} = give(s, 0, "Grizzly Bears")
      s = lands(s, 0, "Forest", 1)
      assert {{:cast, ^bear}, _} = Rules.choose(Doppelgang.view(s, 0), decision(s), agent)
    end

    test "whole games end, whoever plays, with both decks carrying one" do
      deck = Companion.attach(bears(), @lurrus)

      for {a, seed} <- [{Random, 1}, {Rules, 2}, {Rules, 3}] do
        agents = [{a, []}, {Rules, []}]
        assert %{result: %{}} = game = Doppelgang.Game.play([deck, deck], agents, seed: seed)
        start = Doppelgang.new([deck, deck], seed: seed)
        assert Audit.check(Audit.start(start), game.state, game.state) == []
      end
    end

    @tag :slow
    test "every other agent plays with one too" do
      deck = Companion.attach(bears(), @lurrus)

      for {module, opts} <- [
            {Doppelgang.Agents.Exchange, []},
            {Doppelgang.Agents.Search, [samples: 1, horizon: 1]},
            {Rules, [learn: true]}
          ] do
        assert %{result: %{}} =
                 Doppelgang.Game.play([deck, deck], [{module, opts}, {Rules, [consider: false]}],
                   seed: 5
                 )
      end
    end
  end

  describe "building" do
    alias Doppelgang.{Builder, DeckModel, Deckbuilder}

    # Two-mana red creatures and spells enough for a deck, and dearer cards rated `dear`.
    defp pool(companion, dear) do
      cards =
        for name <- Card.known(),
            c = Card.get(name),
            Card.colours(c) == [:W],
            not Card.land?(c),
            c.companion == nil,
            do: c

      {cheap, costly} =
        cards |> Enum.sort_by(& &1.name) |> Enum.split_with(&(Card.mana_value(&1) <= 2))

      {bodies, others} = Enum.split_with(cheap, &Card.creature?/1)
      cheap = Enum.take(bodies, 16) ++ Enum.take(others, 9)
      costly = costly |> Enum.filter(&Card.creature?/1) |> Enum.take(15)
      card = Card.get(companion)

      values =
        Map.new(cheap, &{&1.name, 2.0})
        |> Map.merge(Map.new(costly, &{&1.name, dear}))
        |> Map.put(companion, 3.0)

      {cheap ++ costly ++ [card], values}
    end

    test "a companion whose condition costs the deck little is played" do
      {pool, values} = pool(@lurrus, 2.1)
      deck = Deckbuilder.build(pool, values)
      assert deck.companion.name == @lurrus
      names = Deckbuilder.decklist(deck)
      assert length(names) == 41 and Companion.chosen(names) == @lurrus
      starting = Companion.starting(names)
      assert length(starting) == 40 and @lurrus not in starting
      assert Companion.met?(condition(@lurrus), cards(starting))
      assert %{companion: %{name: @lurrus}} = Builder.to_deck(names)
    end

    test "a deck much weaker for it isn't" do
      {pool, values} = pool(@lurrus, 5.0)
      deck = Deckbuilder.build(pool, values)
      refute Map.has_key?(deck, :companion)
      names = Deckbuilder.decklist(deck)
      assert length(names) == 40 and Companion.chosen(names) == nil
      # Unless it's asked for; and never when it's turned off.
      assert %{companion: _} = Deckbuilder.build(pool, values, companions: :always)
      {pool, values} = pool(@lurrus, 2.1)
      refute Map.has_key?(Deckbuilder.build(pool, values, companions: false), :companion)
    end

    test "Yorion's deck has 60 cards and lands in proportion" do
      {pool, values} = pool(@yorion, 2.0)
      deck = Deckbuilder.build(pool, values, companions: :always)
      names = deck |> Deckbuilder.decklist() |> Companion.starting()
      assert length(names) == 60
      assert Enum.count(names, &Card.land?(Card.get(&1))) in 24..27
    end

    test "Lutri's and Zirda's decks meet their conditions" do
      for name <- [@lutri, @zirda] do
        pool =
          Doppelgang.Cube.cards(:vintage) |> Enum.reject(& &1.companion) |> Enum.take_every(4)

        values = Doppelgang.Rating.values([Card.get(name) | pool])
        deck = Deckbuilder.build([Card.get(name) | pool], values, companions: :always)
        assert deck.companion.name == name
        starting = deck |> Deckbuilder.decklist() |> Companion.starting()
        assert Companion.met?(condition(name), cards(starting))
      end
    end

    test "a builder's deck carries it, and swaps by a value network keep to its condition" do
      {pool, values} = pool(@lurrus, 2.1)
      names = Builder.build(Builder.new(), pool, values)
      assert Companion.chosen(names) == @lurrus
      polished = Deckbuilder.improve(names, Enum.map(pool, & &1.name), DeckModel.load())
      assert Companion.chosen(polished) == @lurrus and length(polished) == 41
      assert Companion.met?(condition(@lurrus), cards(Companion.starting(polished)))
      refute Map.has_key?(Builder.deck(Builder.new(companions: false), pool, values), :companion)
    end

    test "what reads a deck's cards reads the starting deck" do
      deck = List.duplicate("Forest", 17) ++ List.duplicate("Grizzly Bears", 23)
      with_one = Companion.attach(deck, @lurrus)
      assert DeckModel.features(with_one) == DeckModel.features(deck)
      assert Doppelgang.Identify.niche(with_one) == Doppelgang.Identify.niche(deck)
      assert Doppelgang.Progress.Identity.colour_pair(with_one) == "G"
    end
  end

  describe "drafting" do
    test "a companion in the pool makes cards that suit it worth a little more, later on" do
      cheap = Card.get("Savannah Lions")
      dear = Card.get("Serra Angel")

      white =
        for name <- Card.known(),
            c = Card.get(name),
            Card.colours(c) == [:W],
            Card.mana_value(c) <= 2,
            do: c

      pool = [Card.get(@lurrus) | Enum.take(white, 20)]

      pick = fn pool, values ->
        {card, _} =
          Doppelgang.Draft.pick([dear, cheap], pool, values, 0.0, :rand.seed_s(:exsss, 1))

        card
      end

      values =
        &Map.merge(Map.new(pool, fn c -> {c.name, 2.0} end), %{
          cheap.name => 2.0,
          dear.name => 2.0 + &1
        })

      assert pick.(pool, values.(0.2)) == cheap
      assert pick.(tl(pool), values.(0.2)) == dear
      # A better card is still better, and at first it hardly counts.
      assert pick.(pool, values.(0.5)) == dear
      assert pick.(Enum.take(pool, 4), values.(0.2)) == dear
    end
  end
end
