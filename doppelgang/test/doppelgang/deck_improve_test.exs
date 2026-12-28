defmodule Doppelgang.DeckImproveTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Agents.Student
  alias Doppelgang.{Card, DeckImprove, DeckSearch, SavedDrafts, WholeDeck}

  @moduletag timeout: 300_000

  describe "whose turn it is" do
    test "the worst deck's, but one that was just worked on rests" do
      rates = [%{id: "a", rate: 0.40}, %{id: "b", rate: 0.45}, %{id: "c", rate: 0.60}]
      state = %{turn: 1, types: %{}, history: []}
      assert DeckImprove.worst(state, rates, 1) == ["a"]

      # A gain: one turn's rest. Nothing gained: three, so one hopeless deck can't take all the time.
      gained = DeckImprove.note(state, "a", %{kept: :all, gain: 0.1})
      assert DeckImprove.worst(%{gained | turn: 2}, rates, 1) == ["b"]
      assert DeckImprove.worst(%{gained | turn: 3}, rates, 1) == ["a"]

      stuck = DeckImprove.note(state, "a", %{kept: :old, gain: 0.0})
      for turn <- 2..4, do: assert(DeckImprove.worst(%{stuck | turn: turn}, rates, 1) == ["b"])
      assert DeckImprove.worst(%{stuck | turn: 5}, rates, 1) == ["a"]
      assert stuck.types["a"] == %{turns: 1, gains: 0, rest_until: 4}
    end

    test "several at once, the worst first and none that rests" do
      rates = [%{id: "c", rate: 0.60}, %{id: "a", rate: 0.40}, %{id: "b", rate: 0.45}]
      state = %{turn: 2, types: %{"a" => %{rest_until: 2}}, history: []}
      assert DeckImprove.worst(state, rates, 2) == ["b", "c"]
      assert DeckImprove.worst(%{state | turn: 3}, rates, 2) == ["a", "b"]
    end

    test "somebody's even when all of them rest" do
      state = %{turn: 1, types: %{"a" => %{rest_until: 9}}, history: []}
      assert DeckImprove.worst(state, [%{id: "a", rate: 0.4}], 2) == ["a"]
    end
  end

  test "another turn takes as long as the last with the check after it, which plays more games than practice" do
    cfg = %{practice_pods: 100, check_pods: 200}

    assert_in_delta DeckImprove.needed(cfg, %{turn_seconds: 3000}),
                    3000 * (1 + 200 * 50 / 2800),
                    1.0

    assert DeckImprove.needed(cfg, %{turn_seconds: 3000, check_seconds: 5000}) == 8000
    # What a turn took before checks were apart says nothing.
    assert DeckImprove.needed(cfg, %{seconds: 9000}) == 0.0
  end

  test "a search is judged by the check after it, and counts for the turn it was in" do
    state = %{turn: 6, types: %{}, history: []}
    noted = DeckImprove.note(state, "a", %{kept: :all, gain: 0.1}, 5)
    assert noted.types["a"].rest_until == 6
    assert [%{id: "a", turn: 5}] = noted.history
  end

  test "an environment without deck types is told to bootstrap" do
    dir = Path.join(System.tmp_dir!(), "improve_#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(dir) end)

    assert_raise ArgumentError, ~r/--bootstrap/, fn ->
      DeckImprove.run(:vintage, dir: dir, say: fn _ -> :ok end)
    end
  end

  describe "searching" do
    test "a deck holds only what its colours can play, and a cube's many copies are all there" do
      {spells, lands} = DeckSearch.cards(:ornithopters, [:W, :U])
      assert Enum.all?(spells, &(Card.colours(&1) -- [:W, :U] == []))
      assert lands != [] and Enum.all?(lands, &Card.land?/1)
      assert DeckSearch.copies(:ornithopters, 23)["Ornithopter"] == 23
      assert %{"free" => {[], []}, "fast" => {_, _}, "big" => {_, _}} = DeckSearch.ideas(spells)

      deck =
        DeckSearch.deck(
          List.duplicate("Ornithopter", 10) ++ List.duplicate("Counterspell", 13),
          [],
          [:U]
        )

      assert length(deck) == 40 and Enum.count(deck, &(&1 == "Ornithopter")) == 10
    end

    # A black-red search ended in "not a number": the values it began with were sure of every game.
    test "learns the same whatever the values it starts from say of all cards together" do
      :rand.seed(:exsss, {7, 1, 1})
      names = for i <- 1..30, do: "card #{i}"
      worth = Map.new(names, &{&1, 0.3 * :rand.normal()})

      games =
        for i <- 1..400 do
          spells = Enum.take_random(names, 12)
          chance = 1 / (1 + :math.exp(-Enum.sum(Enum.map(spells, &worth[&1]))))
          points = if :rand.uniform() < chance, do: 1.0, else: 0.0

          %{
            idea: Enum.at(~w(a b), rem(i, 2)),
            spells: spells,
            opponent: rem(i, 5),
            points: points
          }
        end

      [level, high, low] =
        for base <- [0.0, 2.0, -2.0],
            do: DeckSearch.fit(games, names, Map.new(names, &{&1, base}), 5)

      assert level.after < level.before
      for fit <- [high, low], do: assert_in_delta(fit.after, level.after, 0.01)
    end

    @tag :slow
    test "the cards that win the games come out on top, whatever the type thought of them" do
      {spells, _} = DeckSearch.cards(:ornithopters, [:R])
      names = spells |> Enum.map(& &1.name) |> Enum.sort()
      # Three cards decide the games; the type starts out thinking little of them.
      good = names |> Enum.reject(&(&1 == "Ornithopter")) |> Enum.take_every(9) |> Enum.take(3)
      prior = Map.new(names, &{&1, if(&1 in good, do: -0.1, else: 0.0)})

      play = fn deck, _opponent, seed ->
        :rand.seed(:exsss, {seed, 1, 1})
        if :rand.uniform() < 0.2 + 0.25 * length(good -- good -- deck), do: 1.0, else: 0.0
      end

      field = List.to_tuple(for _ <- 1..5, do: ["Mountain"])

      task = %{
        env: :ornithopters,
        colours: [:R],
        prior: prior,
        field: field,
        spells: 23,
        play: play
      }

      found = DeckSearch.run(task, workers: 4, scale: 0.5, seed: 1)

      top = found.worth |> Enum.sort_by(&(-elem(&1, 1))) |> Enum.take(6) |> Enum.map(&elem(&1, 0))
      assert good -- top == []
      assert found.after < found.before
      assert found.rate > 0.6
      assert found.decks != [] and Enum.all?(found.decks, &(length(&1) == 40))
      # The next search starts with these games.
      assert length(found.games) > length(found.decks)
    end
  end

  # A white-green search tried 6 to 18 Ornithopters, found 18 worse than 12 and went on with none.
  describe "a card with many copies" do
    test "has its first copies when more would be too many" do
      names = ["Ornithopter" | for(i <- 1..30, do: "Card #{i}")]
      :rand.seed(:exsss, {1, 2, 3})

      # Decks with ten win most; every one of them has at least six.
      games =
        for i <- 1..3000 do
          k = 5 + :rand.uniform(15)
          rest = names |> tl() |> Enum.shuffle() |> Enum.take(23 - k)
          odds = 0.8 - 0.05 * (k - 10) * (k - 10)

          %{
            idea: "free",
            round: 1,
            spells: List.duplicate("Ornithopter", k) ++ rest,
            opponent: rem(i, 5),
            points: if(:rand.uniform() < 1 / (1 + :math.exp(-odds)), do: 1.0, else: 0.0)
          }
        end

      found = DeckSearch.fit(games, names, Map.new(names, &{&1, 0.0}), 5)
      worth = found.beliefs["free"]
      {first, _} = worth["Ornithopter"]
      bend = found.bends["Ornithopter"]
      assert Map.keys(found.bends) == ["Ornithopter"] and bend < 0

      # The copies a deck of 23 takes: those worth more than the next of the other cards.
      others = for({n, {m, _}} <- worth, n != "Ornithopter", do: m) |> Enum.sort(:desc)

      best =
        Enum.max_by(0..23, fn k ->
          k * first + bend * k * (k - 1) / 2 + Enum.sum(Enum.take(others, 23 - k))
        end)

      assert best in 8..12
    end
  end

  describe "a deck stays or goes back as a whole" do
    defp seats(id, gain, n) do
      for k <- 1..n,
          do: %{id: id, old: 0.5, new: 0.5 + gain + if(rem(k, 2) == 0, do: 0.2, else: -0.2)}
    end

    test "it stays though it measured a little worse, and goes back when it is clearly worse" do
      result =
        WholeDeck.verdicts(seats("a", -0.02, 40) ++ seats("b", -0.3, 40) ++ seats("c", 0.2, 40))

      assert %{"a" => %{worse: false}, "b" => %{worse: true}, "c" => %{worse: false}} =
               result.types

      assert_in_delta result.types["c"].gain, 0.2, 1.0e-9
      # A few drafts can't show it.
      assert %{"b" => %{worse: false}} = WholeDeck.verdicts(seats("b", -0.4, 4)).types
    end

    test "by how much worse it has to be can be asked for" do
      type = %{gain: -0.02, half: 0.04, pods: 40, worse: false}

      result = %{
        gain: 0.0,
        half: 0.01,
        types: %{"a" => type, "few" => %{type | pods: 5}, "up" => %{type | gain: 0.05}}
      }

      refute DeckImprove.back?(result, "a")
      assert DeckImprove.back?(result, "a", 0.43)
      refute DeckImprove.back?(result, "few", 0.43)
      refute DeckImprove.back?(result, "up", 0.43)
    end

    test "one that stayed without a gain rests like one that gained nothing" do
      state = %{turn: 1, types: %{}, history: []}
      kept = DeckImprove.note(state, "a", %{kept: :all, gain: -0.02})
      assert %{gains: 0, rest_until: 4} = kept.types["a"]
    end
  end

  @tag :slow
  @tag timeout: 10_800_000
  test "a turn teaches every part of every deck, and its decks stay or go back whole" do
    dir = Path.join(System.tmp_dir!(), "improve_run_#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(dir) end)
    env = :ornithopters

    for {stage, from} <- [
          draft: Doppelgang.TrainEnv.dir(env, :draft),
          build: Doppelgang.TrainEnv.dir(env, :build),
          play: Doppelgang.Champion.dir(env),
          identify: Doppelgang.TrainEnv.dir(env, :identify)
        ] do
      File.mkdir_p!(Path.join(dir, "#{stage}"))
      File.cp_r!(from, Path.join([dir, "#{stage}", "champion"]))
    end

    # Two drafts saved from an earlier measuring of these bots.
    bots = DeckImprove.bots(DeckImprove.config(env, dir: dir))
    also = Path.join(dir, "saved")
    run = SavedDrafts.start(also, env, Path.join(dir, "out"), drafts: 2, networks_at: 1)
    cfg = %{workers: 4, home: dir}

    for pod <- WholeDeck.practice(cfg, bots, 2, run.base),
        do: SavedDrafts.write(run, env, pod, Student.drain(pod.seed))

    lines = :ets.new(:lines, [:public, :bag])

    turns = fn opts ->
      :ets.delete_all_objects(lines)

      defaults = [
        dir: dir,
        decks: 1,
        only: ["UW"],
        try: "equipment",
        scale: 0.004,
        practice_pods: 4,
        check_pods: 2,
        router_pods: 1,
        quick_games: 6,
        hunt: 2,
        workers: 4,
        also: also,
        publish: false,
        say: &:ets.insert(lines, {:line, &1})
      ]

      state = DeckImprove.run(env, Keyword.merge(defaults, opts))

      text = lines |> :ets.tab2list() |> Enum.map_join("\n", &elem(&1, 1))
      refute text =~ "FAILED"
      {state, text}
    end

    {state, text} = turns.([])
    # Something is said of every part of every deck.
    for part <- [
          "card values",
          "picks",
          "building",
          "deck judge",
          "hands",
          "positions",
          "options"
        ],
        do: assert(length(String.split(text, part)) > 10)

    assert text =~ "router"
    assert text =~ "as they were against as they are now", text

    # The saved drafts teach beside the turn's own four, and aren't in the win rates it tells.
    assert text =~ "saved drafts: 2 of the run #{run.base}" and text =~ "of them saved ones"
    [_, practiced, _] = String.split(text, ["practice, 4 drafts:", "saved drafts:"])

    seats = for [_, n] <- Regex.scan(~r/\| (\d+) \|$/m, practiced), do: String.to_integer(n)
    assert Enum.sum(seats) == 32

    # The searched deck's judge learned its games again with the card values found.
    assert text =~ "deck judge with the card values found"

    # The index knows the types there are and has counted their decks (it was the identify stage's of days ago).
    dirs = Map.new([:draft, :build, :play], &{&1, Path.join([dir, "#{&1}", "champion"])})
    assert Doppelgang.TypeTable.current?(dirs)
    index = Doppelgang.TypeTable.read(dirs.draft)
    assert index.table.k == map_size(index.ids) and index.counts != %{}
    assert [%{kept: kept, id: id}] = state.history
    assert kept in [:old, :all]

    # The searched deck's cards are worth the same at every stage.
    tried =
      Path.join([dir, "improve", "tried", "1.etf"]) |> File.read!() |> :erlang.binary_to_term()

    parts = tried[id]

    assert parts.draft.card_value == parts.build.card_value and
             parts.draft.card_value == parts.play.card_value

    worths =
      for stage <- ["draft", "build", "play"],
          do: Doppelgang.DeckNets.entry(Path.join([dir, stage, "champion", "decks"]), id).ratings

    assert length(Enum.uniq(worths)) == 1
    assert File.exists?(Path.join([dir, "improve", "proven.etf"]))

    refute text =~ "looking for new decks"
    {state, text} = turns.([])
    assert length(state.history) == 2
    # Every second turn here.
    assert text =~ "looking for new decks" and text =~ "Told apart"
    assert state.hunted == 2
    # Each is learned from once.
    assert text =~ "saved drafts: 0 of" and not (text =~ "of them saved ones")

    # The third is held against the decks as last proven, from their file.
    :erlang.garbage_collect()
    {state, text} = turns.([])
    assert length(state.history) == 3
    assert text =~ "last proven" and not (text =~ "FAILED")

    # The play networks learn from the last turns' games too, all types together first, and go on from there.
    assert text =~ "on from the common"
    kept = Path.join([dir, "improve", "play"]) |> File.ls!() |> Enum.sort()
    assert kept == ["2.etf", "3.etf"]

    # Two turns with one check after them: against how the decks were before both.
    :erlang.garbage_collect()
    {state, text} = turns.(decks: 2, check_every: 2, searches: 2, only: [])
    assert state.turn == 5 and state.unchecked == 0 and state.checks == 4
    assert length(String.split(text, "against as they are now")) == 2
    assert text =~ "as they were against as they are now, 2 turns later"
    # Two decks a turn had a search, and the check says of all four what became of them.
    assert Enum.map(Enum.take(state.history, -4), & &1.turn) == [4, 4, 5, 5]
    assert [a, b, _, _] = Enum.map(Enum.take(state.history, -4), & &1.id)
    assert a != b
    refute File.exists?(Path.join([dir, "improve", "checked.etf"]))
    # Quick games of the last turns are kept.
    assert text =~ "quick games: 6 of this turn, 12 of the turns before"
  end

  test "what is kept in a file has its numbers in it, not references into the running program" do
    t = Nx.tensor([1.0, 2.0], backend: {EXLA.Backend, []})
    kept = Doppelgang.DeckImprove.numbers(%{"a" => %{pick: [{:w, t}], names: ["x"], n: [1.0, 2]}})
    assert [{:w, %Nx.Tensor{data: %Nx.BinaryBackend{}} = back}] = kept["a"].pick
    assert Nx.to_flat_list(back) == [1.0, 2.0]
    assert kept["a"].names == ["x"] and kept["a"].n == [1.0, 2]
  end

  test "a turn that did harm goes back as a whole, but for what clearly gained" do
    types = %{
      "worse" => %{worse: true, gain: -0.1, half: 0.05},
      "a little" => %{worse: false, gain: -0.03, half: 0.06},
      "better" => %{worse: false, gain: 0.08, half: 0.06}
    }

    harm = %{gain: -0.03, half: 0.02, types: types}

    assert Enum.map(["worse", "a little", "better", "not seen"], &DeckImprove.back?(harm, &1)) ==
             [true, true, false, true]

    even = %{harm | gain: -0.01}

    assert Enum.map(["worse", "a little", "better", "not seen"], &DeckImprove.back?(even, &1)) ==
             [true, false, false, false]
  end

  @tag :slow
  @tag timeout: 1_800_000
  test "a deck isn't better or worse in a check for what the others learned" do
    dirs = for s <- [:draft, :build, :play], into: %{}, do: {s, "priv/#{s}_models/neo_champion"}

    cfg =
      DeckImprove.config(:neo, dir: "none", workers: 4)
      |> Map.merge(%{dirs: dirs, identify: "none"})

    old = DeckImprove.bots(cfg)
    # One deck is spoiled: it now wants most what it wanted least.
    parts = WholeDeck.parts(old, "wu_pair")

    spoil = fn cards ->
      %{cards | offsets: Map.new(cards.offsets, fn {n, x} -> {n, -3 * x} end)}
    end

    spoiled =
      Map.new(parts, fn {stage, nets} ->
        {stage, %{nets | card_value: spoil.(nets.card_value)}}
      end)

    new = WholeDeck.with_decks(old, %{"wu_pair" => spoiled})

    result = WholeDeck.compare(cfg, old, new, 5)
    {[{_, wu}], others} = Enum.split_with(result.types, fn {id, _} -> id == "wu_pair" end)
    # (It may win as many games as before by chance, but not the same ones in every draft.)
    assert {wu.gain, wu.half} != {0.0, 0.0}
    assert length(others) >= 5
    for {id, r} <- others, do: assert({id, r.gain} == {id, 0.0})
  end

  test "the seats of one draft are one witness of how all decks did" do
    rows =
      for pod <- 1..20,
          id <- ["a", "b", "c", "d"],
          do: %{pod: pod, id: id, old: 0.5, new: 0.5 + rem(pod, 2) / 10}

    together = WholeDeck.verdicts(rows)
    alone = WholeDeck.verdicts(Enum.map(rows, &Map.delete(&1, :pod)))
    assert_in_delta together.gain, alone.gain, 1.0e-9
    assert together.half > 1.9 * alone.half
  end
end
