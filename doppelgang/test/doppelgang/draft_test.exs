defmodule Doppelgang.DraftTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, Cube, Deckbuilder, Draft, Game, Rating}
  alias Doppelgang.Agents.Rules

  setup_all do
    cards = Cube.cards()
    %{cards: cards, values: Rating.heuristic(cards)}
  end

  describe "Cube" do
    test "the pauper cube: 450 cards the engine can play" do
      assert length(Cube.names()) == 450
      assert Enum.all?(Cube.names(), &match?(%Card{}, Card.get(&1)))
    end

    test "cubes are named by strings, never made into new atoms" do
      assert Cube.parse("on_a_stick") == {:ok, :on_a_stick}
      assert Cube.parse("pauper") == {:ok, :pauper}
      assert Cube.parse("no_such_cube") == :error
      assert_raise ArgumentError, fn -> Cube.parse!("no_such_cube") end
    end

    test "a cube's pool repeats its cards when the engine plays too few to fill the packs" do
      assert Cube.pool(:pauper) == Cube.cards()
      pool = Cube.pool(:on_a_stick, 1000)
      ready = Cube.cards(:on_a_stick)
      assert length(pool) == max(1000, length(ready))
      assert MapSet.new(pool, & &1.name) == MapSet.new(ready, & &1.name)
    end

    test "a land's colours are what it makes or fetches" do
      assert Cube.colours(Card.get("Boros Garrison")) == [:W, :R]
      # "Search your library for a basic Swamp, Forest, or Island card".
      assert Cube.colours(Card.get("Foreboding Landscape")) == [:U, :B, :G]
      assert Cube.colours(Card.get("Lightning Bolt")) == [:R]
    end

    test "fixing: lands of two or more colours, and cards that find any colour" do
      assert Cube.fixing(Card.get("Boros Garrison")) == [:W, :R]
      assert Cube.fixing(Card.get("Escape Tunnel")) == [:W, :U, :B, :R, :G]
      assert Cube.fixing(Card.get("Witch's Cottage")) == []
      assert Cube.fixing(Card.get("Lightning Bolt")) == []
    end
  end

  describe "Rating" do
    test "removal and evasive creatures rate above vanilla ones", %{values: values} do
      bears = Rating.value(Card.get("Grizzly Bears"))
      assert values["Journey to Nowhere"] > bears
      assert values["Lightning Bolt"] > bears
    end

    test "learned corrections are shrunk toward zero by the prior" do
      learned = Rating.learned(%{"A" => %{wins: 10, games: 10}, "B" => %{wins: 0, games: 100}})
      # (10 + 50) / 110 and (0 + 50) / 200 against 0.5, times 10.
      assert learned == %{"A" => 0.45, "B" => -2.5}
      assert Rating.combine(%{"A" => 1.0, "B" => 1.0}, learned) == %{"A" => 1.45, "B" => 0.0}
    end

    test "the learned corrections are for cube cards, and values adds them", %{cards: cards} do
      names = MapSet.new(cards, & &1.name)
      corrections = Rating.corrections()
      assert map_size(corrections) > 100
      assert Enum.all?(Map.keys(corrections), &MapSet.member?(names, &1))

      values = Rating.values(cards)
      heuristic = Rating.heuristic(cards)
      {name, correction} = Enum.max_by(corrections, &elem(&1, 1))
      assert_in_delta values[name], heuristic[name] + correction, 1.0e-9
      assert Enum.all?(values, fn {_, v} -> v >= 0.0 end)
    end
  end

  describe "Draft" do
    test "eight seats of 45 picks, every card dealt once", %{cards: cards, values: values} do
      seats = Draft.run(cards, seed: 1, values: values)

      assert length(seats) == 8
      assert Enum.all?(seats, &(length(&1.picks) == 45))

      picked = Enum.flat_map(seats, & &1.picks)
      assert length(Enum.uniq_by(picked, & &1.name)) == 360
      assert Enum.all?(picked, &(&1 in cards))
    end

    test "the seed decides the draft", %{cards: cards, values: values} do
      names = fn seed ->
        for seat <- Draft.run(cards, seed: seed, values: values),
            do: Enum.map(seat.picks, & &1.name)
      end

      assert names.(7) == names.(7)
      assert names.(7) != names.(8)
    end

    test "a bot settles into its colours", %{cards: cards, values: values} do
      for %{picks: picks} <- Draft.run(cards, seed: 3, values: values) do
        main = Draft.top_colours(picks, values)
        late = picks |> Enum.drop(30) |> Enum.reject(&Cube.land?/1)
        on = Enum.count(late, fn c -> Enum.all?(Cube.colours(c), &(&1 in main)) end)
        assert on >= length(late) / 2
      end
    end

    test "a seat can rate cards its own way", %{cards: cards, values: values} do
      red? = fn card -> Cube.colours(card) == [:R] end
      only_red = Map.new(cards, &{&1.name, if(red?.(&1), do: 10.0, else: 0.0)})
      seats = Draft.run(cards, seed: 1, values: values, seat_values: %{0 => only_red})
      plain = Draft.run(cards, seed: 1, values: values)

      reds = fn seats -> seats |> hd() |> Map.fetch!(:picks) |> Enum.count(red?) end
      assert reds.(seats) > reds.(plain)
      assert reds.(seats) >= 20
      # The others rate cards as before: their first picks, from packs seat 0 hasn't
      # touched, are the same.
      for seat <- 1..7,
          do: assert(hd(Enum.at(seats, seat).picks) == hd(Enum.at(plain, seat).picks))
    end

    test "commitment keeps bots in their colours", %{cards: cards, values: values} do
      # Late picks outside each bot's two main colours, across the pod.
      off = fn opts ->
        for %{picks: picks} <- Draft.run(cards, [seed: 5, values: values] ++ opts),
            main = Draft.top_colours(picks, values),
            card <- Enum.drop(picks, 30),
            not Cube.land?(card),
            Enum.any?(Cube.colours(card), &(&1 not in main)),
            reduce: 0,
            do: (n -> n + 1)
      end

      assert off.([]) < off.(commitment: 0.0)
    end

    test "bots read the colours taken upstream as less open", %{cards: cards, values: values} do
      # After one pack passed left, the colours of the seat passing to each bot against the rest.
      {upstream, others} =
        for seed <- 1..20,
            seats = Draft.run(cards, seed: seed, values: values, rounds: 1),
            %{seat: i, openness: open} <- seats,
            taken = Draft.top_colours(Enum.at(seats, rem(i + 7, 8)).picks, values),
            colour <- [:W, :U, :B, :R, :G],
            reduce: {[], []} do
          {up, rest} ->
            if colour in taken,
              do: {[open[colour] | up], rest},
              else: {up, [open[colour] | rest]}
        end

      mean = &(Enum.sum(&1) / length(&1))
      assert mean.(upstream) < mean.(others)
    end

    test "too small a cube is refused", %{cards: cards, values: values} do
      assert_raise ArgumentError, fn ->
        Draft.run(Enum.take(cards, 100), seed: 1, values: values)
      end
    end
  end

  describe "Deckbuilder" do
    test "every drafted pool makes a 40-card deck the engine plays", %{
      cards: cards,
      values: values
    } do
      [a, b | _] =
        decks =
        for seat <- Draft.run(cards, seed: 2, values: values),
            do: Deckbuilder.build(seat.picks, values)

      for deck <- decks do
        assert Deckbuilder.size(deck) == 40
        assert length(Deckbuilder.decklist(deck)) == 40
        assert length(deck.spells) == 23
        assert deck.colours != []
      end

      %{result: %{winner: winner}} =
        Game.play([Deckbuilder.decklist(a), Deckbuilder.decklist(b)], [{Rules, []}, {Rules, []}],
          seed: 2
        )

      assert winner in [0, 1, nil]
    end

    test "a pool of one colour builds a mono-coloured deck", %{cards: cards, values: values} do
      red = Enum.filter(cards, &(Card.colours(&1) == [:R] and not Cube.land?(&1)))
      deck = Deckbuilder.build(red, values)

      assert deck.colours == [:R]
      assert deck.basics == %{"Mountain" => 17}
    end

    test "castability follows Karsten's sources (40 cards)" do
      bolt = Card.get("Lightning Bolt")
      assert Deckbuilder.castability(bolt, %{R: 9}) == 1.0
      assert Deckbuilder.castability(bolt, %{R: 0}) == 0.0
      assert_in_delta Deckbuilder.castability(bolt, %{R: 6}), 6 / 9, 1.0e-9
    end
  end
end
