defmodule Doppelgang.HandModelTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Champion, DeckNets, Decision, HandModel, HandPractice}
  alias Doppelgang.Agents.Rules

  @moduletag timeout: 300_000

  @two_colours List.duplicate("Island", 9) ++
                 List.duplicate("Mountain", 8) ++
                 List.duplicate("Shock", 6) ++
                 List.duplicate("Opt", 6) ++
                 List.duplicate("Flametongue Kavu", 6) ++ List.duplicate("Counterspell", 5)

  # A model taught, on random hands of the deck, that a hand wins by the share of its spells that
  # its lands' colours pay for, and not at all outside 2 to 4 lands.
  setup_all do
    deck = HandModel.deck(@two_colours)
    :rand.seed(:exsss, {1, 2, 3})

    rows =
      for _ <- 1..3000 do
        hand = Enum.take_random(@two_colours, Enum.random(4..7))
        x = HandModel.features(deck, hand, Enum.random([true, false]))
        at = Map.new(Enum.zip(HandModel.names(), x))
        lands = Enum.count(hand, &(&1 in ["Island", "Mountain"]))
        good = if lands in 2..4, do: 0.2 + 0.6 * at["spells the lands' colours pay"], else: 0.05
        {x, good * at["cards"]}
      end

    {held, train} = Enum.split(rows, 300)
    %{deck: deck, model: HandModel.fit(train, held, nets: 1, epochs: 60, rate: 0.01), held: held}
  end

  defp at(deck, hand, on_play? \\ true),
    do: Map.new(Enum.zip(HandModel.names(), HandModel.features(deck, hand, on_play?)))

  describe "features" do
    test "name every input, all floats or integers", %{deck: deck} do
      x = HandModel.features(deck, ["Shock", "Island"], false)
      assert length(x) == length(HandModel.names())
      assert Enum.all?(x, &is_number/1)
      assert length(HandModel.features(deck, [], true)) == length(x)
    end

    test "tell lands of the wrong colour from lands of the right one", %{deck: deck} do
      wrong = at(deck, ["Island", "Island", "Shock", "Shock", "Flametongue Kavu"])
      right = at(deck, ["Mountain", "Mountain", "Shock", "Shock", "Flametongue Kavu"])
      assert right["spells castable by turn 1"] == 2.0
      assert wrong["spells castable by turn 1"] == 0.0
      # On the draw there is a card to find a Mountain with: 8 in the 35 unseen.
      assert_in_delta at(deck, ["Island", "Island", "Shock", "Shock", "Flametongue Kavu"], false)[
                        "spells castable by turn 1"
                      ],
                      2 * 8 / 35,
                      1.0e-9

      assert wrong["spells the lands' colours pay"] == 0.0
      assert right["spells the lands' colours pay"] == 1.0
      assert wrong["deck colours made"] == 0.5
    end

    test "count a double-coloured cost as needing two sources", %{deck: deck} do
      one = at(deck, ["Island", "Mountain", "Mountain", "Mountain", "Mountain", "Counterspell"])
      two = at(deck, ["Island", "Island", "Mountain", "Mountain", "Mountain", "Counterspell"])
      assert one["spells the lands' colours pay"] == 0.0
      assert two["spells the lands' colours pay"] == 1.0
    end

    test "take cards and decks of every kind without raising" do
      without_raising(Doppelgang.Card.core())
    end

    @tag :slow
    test "take every other card without raising" do
      without_raising(Doppelgang.Card.known() -- Doppelgang.Card.core())
    end

    defp without_raising(cards) do
      for names <- Enum.chunk_every(cards, 40) do
        deck = HandModel.deck(names)
        for hand <- Enum.chunk_every(names, 7), do: HandModel.features(deck, hand, true)
      end
    end
  end

  describe "decisions" do
    test "follow the values", %{deck: deck, model: model} do
      offer = &%{hand: &1, size: 7, on_play: true}
      good = ["Island", "Island", "Mountain", "Mountain", "Shock", "Opt", "Flametongue Kavu"]

      spells = [
        "Shock",
        "Opt",
        "Opt",
        "Flametongue Kavu",
        "Flametongue Kavu",
        "Shock",
        "Counterspell"
      ]

      off =
        ["Island", "Island", "Island"] ++
          ["Shock", "Shock", "Flametongue Kavu", "Flametongue Kavu"]

      refute HandModel.mulligan?(model, deck, offer.(good))
      assert HandModel.mulligan?(model, deck, offer.(spells))
      assert HandModel.mulligan?(model, deck, offer.(off))
      refute HandModel.mulligan?(model, deck, offer.(off), margin: 1.0)
      refute HandModel.mulligan?(model, deck, %{offer.(spells) | size: 4})
    end

    test "a mulligan is worth the same each time it is asked", %{deck: deck, model: model} do
      six = HandModel.mulligan_value(model, deck, 6, true)
      assert six == HandModel.mulligan_value(model, deck, 6, true)
      assert six > 0 and six < 1
    end

    test "putting back cards keeps the best hand", %{deck: deck, model: model} do
      hand = List.duplicate("Island", 6) ++ ["Opt"]
      assert HandModel.bottom(model, deck, hand, 5, true) == ["Island", "Island"]
    end

    test "a model saves and loads, and predicts better than a constant", ctx do
      file = Path.join(System.tmp_dir!(), "hand_#{System.unique_integer([:positive])}.etf")
      on_exit(fn -> File.rm(file) end)
      HandModel.save(ctx.model, file)
      assert HandModel.load(file) == ctx.model
      mean = Enum.sum(Enum.map(ctx.held, &elem(&1, 1))) / length(ctx.held)
      assert HandModel.log_loss(ctx.model, ctx.held) < HandModel.log_loss(mean, ctx.held) - 0.02
    end
  end

  describe "held against what happened" do
    test "a mulligan imagined to be worth more than games after one were is worth less", %{
      model: model,
      deck: deck
    } do
      imagined = HandModel.mulligan_value(model, deck, 6, true)

      sent =
        for k <- 1..400, do: {imagined, if(rem(k, 10) < 10 * imagined - 1.5, do: 1.0, else: 0.0)}

      back = fn models, sent -> HandModel.sent_back(models, sent) end

      %{"a" => now, "b" => other} =
        back.(%{"a" => model, "b" => model}, for({p, y} <- sent, do: {"a", p, y}))

      assert now.back < -0.1
      assert HandModel.mulligan_value(now, deck, 6, true) < imagined - 0.02

      # What one type's games show holds for a type that had none, and a little less than for itself.
      assert other.back < -0.1 and other.back > now.back - 1.0e-9
      # Held against the same games again there is nothing left to move.
      assert_in_delta back.(%{"a" => now}, for({p, y} <- sent, do: {"a", p, y}))["a"].back,
                      now.back,
                      0.05

      assert back.(%{"a" => model}, []) == %{"a" => model}
      # A type whose games say otherwise comes to think otherwise.
      won = for _ <- 1..400, do: {"b", imagined, 1.0}
      mixed = back.(%{"a" => model, "b" => model}, for({p, y} <- sent, do: {"a", p, y}) ++ won)
      assert mixed["b"].back > mixed["a"].back + 0.2

      # A hand that was sent back for a mulligan is kept once mulligans are known to be worth nearly nothing.
      offer = %{
        hand: List.duplicate("Shock", 4) ++ List.duplicate("Opt", 3),
        size: 7,
        on_play: true
      }

      assert HandModel.mulligan?(model, deck, offer)
      refute HandModel.mulligan?(Map.put(model, :back, -6.0), deck, offer)
    end
  end

  describe "the rules agent" do
    defp opening(opts, seed),
      do:
        HandPractice.opening([@two_colours, @two_colours], [opts, []], seed)
        |> elem(2)
        |> Map.fetch!(0)

    test "goes first in the first seat, whatever the players would choose" do
      for seed <- 1..12, choice <- [:play, :draw] do
        both = [[play_or_draw: choice], [play_or_draw: choice]]
        {state, _, _} = HandPractice.opening([@two_colours, @two_colours], both, seed)
        assert hd(state.order) == 0
      end
    end

    test "keeps its rule without a model, and explores only when told to" do
      for seed <- 1..40 do
        for {hand, size, action} <- opening([], seed).offers do
          lands = Enum.count(hand, &(&1 in ["Island", "Mountain"]))
          assert action == if(lands in 2..5 or size <= 5, do: :keep, else: :mulligan)
        end

        assert opening([explore_hand: 0.0], seed) == opening([], seed)
      end

      actions = for s <- 1..40, {_, _, a} <- opening([explore_hand: 1.0], s).offers, do: a
      assert Enum.count(actions, &(&1 == :keep)) in 15..60
      assert Enum.count(actions, &(&1 == :mulligan)) in 15..60

      # Told to try keeping, it sends back some of the hands it would, or none.
      sent = fn opts -> Enum.count(1..40, &(length(opening(opts, &1).offers) > 1)) end
      assert sent.(explore_keep: 1.0) == 0
      assert sent.(explore_keep: 0.5) in 1..(sent.([]) - 1)
    end

    test "judges by its model when it has one", %{model: model} do
      # It knows both decklists.
      deck = HandModel.deck(@two_colours, against: @two_colours)

      for seed <- 1..25 do
        o = opening([hand_model: model], seed)
        # At its first hand nobody has sent one back yet.
        [{hand, size, action} | later] = o.offers
        offer = %{hand: hand, size: size, on_play: true}
        assert action == if(HandModel.mulligan?(model, deck, offer), do: :mulligan, else: :keep)
        if later == [], do: assert(Enum.sort(o.kept) == Enum.sort(hand))
      end
    end

    test "puts back the cards its model misses least", %{model: model} do
      deck = HandModel.deck(@two_colours, against: @two_colours)
      hand = Enum.take(Enum.shuffle(@two_colours), 7)
      [out] = HandModel.bottom(model, deck, hand, 6, true)
      left = fn card -> HandModel.value(model, HandModel.features(deck, hand -- [card], true)) end
      assert Enum.all?(hand, &(left.(&1) <= left.(out) + 1.0e-9))
    end

    test "never sees the opponent's hand or the library's order", %{model: model} do
      state = Doppelgang.new([@two_colours, @two_colours], seed: 5)
      {:ok, state} = Doppelgang.act(state, :play)
      config = Rules.init(0, deck: @two_colours, hand_model: model)

      choice = fn s ->
        d = %Decision{kind: :mulligan} = Doppelgang.decision(s)
        Rules.choose(Doppelgang.view(s, 0), d, config) |> elem(0)
      end

      other =
        Enum.reduce([0, 1], state, fn p, s ->
          Doppelgang.State.update_player(s, p, fn player ->
            hand = if p == 0, do: player.hand, else: Enum.reverse(Enum.take(player.library, 7))
            %{player | hand: hand, library: Enum.reverse(player.library)}
          end)
        end)

      assert choice.(state) == choice.(other)
    end
  end

  describe "practice" do
    @tag :slow
    test "records what was offered, done and won, and fits a model" do
      decks = [@two_colours, Enum.map(@two_colours, &if(&1 == "Opt", do: "Shock", else: &1))]
      agent = [consider: false]

      r =
        HandPractice.train(decks, decks, agent: agent, games: 30, nets: 1, epochs: 3, workers: 2)

      assert length(r.records) == 60

      for %{offers: offers, kept: kept, won: won} <- r.records do
        {_, size, :keep} = List.last(offers)
        assert length(kept) == size
        assert won in [0.0, 0.5, 1.0]
      end

      assert %{model: m, constant: c, rule: b, deck: d} = r.report
      assert Enum.all?([m, c, b, d], &(is_float(&1) and &1 > 0))
      assert length(r.model.nets) == 1

      # The same games again.
      assert HandPractice.games(decks, decks, 3, agent: agent) == Enum.take(r.records, 6)

      %{lands: lands, colours: colours} = HandPractice.keep_rates(r.records, decks)
      assert lands |> Map.values() |> Enum.map(&elem(&1, 0)) |> Enum.sum() == 60
      assert Map.keys(colours) -- [:all, :some, :none] == []
    end

    @tag :slow
    test "comparing an agent with itself finds no difference, a model some", %{model: model} do
      agent = [consider: false]
      decks = [@two_colours]
      same = HandPractice.compare({decks, decks}, agent, agent, 4, workers: 2)
      assert %{games: 4, differ: 0, gain: gain} = same
      assert gain == 0.0

      r =
        HandPractice.compare({decks, decks}, [hand_model: model] ++ agent, agent, 12, workers: 2)

      assert r.differ > 0
      assert_in_delta r.gain, r.candidate - r.reference, 1.0e-9
      assert length(r.openings.candidate) == r.games
    end
  end

  describe "files" do
    setup do
      dir = Path.join(System.tmp_dir!(), "hands_#{System.unique_integer([:positive])}")
      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf!(dir) end)
      %{dir: dir}
    end

    test "a deck entry keeps its own, which its decks play with", %{dir: dir, model: model} do
      entry = %{params: [perturb: 0.1], meta: %{gen: 0}}
      DeckNets.put_entry(dir, "mine", Map.put(entry, :hand_value, model))
      assert DeckNets.entry(dir, "mine").hand_value == HandModel.widen(model)
      DeckNets.put_entry(dir, "mine", entry)
      saved = DeckNets.entry(dir, "mine")
      assert saved.hand_value == HandModel.widen(model)

      # One type, that every card leans to.
      table = %{k: 1, prior: [1.0], lift: Map.new(@two_colours, &{&1, [0.0]}), fit: %{}}
      nets = &%{table: table, ids: %{0 => "mine"}, labels: %{}, entries: %{"mine" => &1}}

      assert DeckNets.play_options(nets.(saved), @two_colours)[:hand_model] ==
               HandModel.widen(model)

      DeckNets.put_entry(dir, "mine", Map.put(entry, :hand_value, nil))
      saved = DeckNets.entry(dir, "mine")
      assert saved.hand_value == nil
      refute Keyword.has_key?(DeckNets.play_options(nets.(saved), @two_colours), :hand_model)
    end

    test "a champion has the shared one only when it is there", %{dir: dir, model: model} do
      for f <- ["params.etf", "value.etf"],
          do: File.cp!(Path.join(Champion.dir(:fdn), f), Path.join(dir, f))

      refute Keyword.has_key?(Champion.opts(:fdn, dir), :hand_model)
      HandModel.save(model, Path.join(dir, "hand_value.etf"))
      assert Champion.opts(:fdn, dir)[:hand_model] == HandModel.widen(model)
    end
  end

  test "asked whether to play or draw, a bot always plays" do
    deck = List.duplicate("Forest", 40)
    s = Doppelgang.new([deck, deck], seed: 3)
    assert %{kind: :play_or_draw, player: p} = d = Doppelgang.decision(s)
    config = Doppelgang.Agents.Rules.init(p, deck: deck, opponent_deck: deck)
    assert {:play, _} = Doppelgang.Agents.Rules.choose(Doppelgang.view(s, p), d, config)
  end
end
