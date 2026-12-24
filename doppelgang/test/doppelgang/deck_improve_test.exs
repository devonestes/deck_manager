defmodule Doppelgang.DeckImproveTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, DeckImprove, DeckSearch}

  @moduletag timeout: 300_000

  describe "whose turn it is" do
    test "the worst deck's, but one that was just worked on rests" do
      rates = [%{id: "a", rate: 0.40}, %{id: "b", rate: 0.45}, %{id: "c", rate: 0.60}]
      state = %{turn: 1, types: %{}, history: []}
      assert DeckImprove.worst(state, rates) == "a"

      # A gain: one turn's rest. Nothing gained: three, so one hopeless deck can't take all the time.
      gained = DeckImprove.note(state, "a", %{kept: :all, gain: 0.1}, 60)
      assert DeckImprove.worst(%{gained | turn: 2}, rates) == "b"
      assert DeckImprove.worst(%{gained | turn: 3}, rates) == "a"

      stuck = DeckImprove.note(state, "a", %{kept: :old, gain: 0.0}, 90)
      for turn <- 2..4, do: assert(DeckImprove.worst(%{stuck | turn: turn}, rates) == "b")
      assert DeckImprove.worst(%{stuck | turn: 5}, rates) == "a"
      assert stuck.types["a"] == %{turns: 1, gains: 0, rest_until: 4}
      assert stuck.seconds == 90
    end

    test "somebody's even when all of them rest" do
      state = %{turn: 1, types: %{"a" => %{rest_until: 9}}, history: []}
      assert DeckImprove.worst(state, [%{id: "a", rate: 0.4}]) == "a"
    end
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

  describe "which networks stay" do
    # The same 48 pods for each arm; `gaps` are the gains on `old`, give or take 0.3, each arm's
    # noise its own.
    defp pods(gaps) do
      for k <- 0..47 do
        noise = fn i -> if rem(div(k, 2 ** i), 2) == 0, do: 0.3, else: -0.3 end

        Map.new(Enum.with_index([old: 0.0] ++ gaps), fn {{a, g}, i} ->
          {a, 0.5 + g + noise.(i)}
        end)
      end
    end

    test "the new ones, though they measured a little worse" do
      assert DeckImprove.choose(pods(player: -0.12, all: -0.03)) == :all
      assert DeckImprove.choose(pods(player: 0.02, all: 0.0)) == :all
      assert DeckImprove.choose(pods(player: 0.0, all: 0.1)) == :all
    end

    test "not when they are clearly worse" do
      assert DeckImprove.choose(pods(player: -0.4, all: -0.4)) == :old
      assert DeckImprove.choose(pods(player: 0.0, all: -0.4)) == :player
      assert DeckImprove.choose([]) == :old
    end

    test "small losses don't add up: clearly worse than the last proven goes back to it" do
      assert DeckImprove.choose(pods(player: -0.03, all: -0.03, anchor: 0.05)) == :all
      assert DeckImprove.choose(pods(player: -0.03, all: -0.03, anchor: 0.4)) == :anchor
    end

    test "a deck whose new networks stayed without a gain rests like one that gained nothing" do
      state = %{turn: 1, types: %{}, history: []}
      kept = DeckImprove.note(state, "a", %{kept: :all, gain: -0.02}, 60)
      assert %{gains: 0, rest_until: 4} = kept.types["a"]
    end
  end

  # 100 Ornithopters' value networks also read which type a deck is, On a Stick's don't.
  @tag :slow
  @tag timeout: 900_000
  test "a turn runs to its end in a cube with networks of either kind" do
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

    lines = :ets.new(:lines, [:public, :bag])

    turn = fn ->
      :ets.delete_all_objects(lines)

      state =
        DeckImprove.run(env,
          dir: dir,
          decks: 1,
          only: ["UW"],
          scale: 0.004,
          measure_pods: 2,
          check_pods: 2,
          workers: 4,
          publish: false,
          say: &:ets.insert(lines, {:line, &1})
        )

      text = lines |> :ets.tab2list() |> Enum.map_join("\n", &elem(&1, 1))
      refute text =~ "FAILED"
      {state, text}
    end

    {state, text} = turn.()
    assert text =~ "value network" and text =~ "real drafts"
    assert [%{kept: kept}] = state.history
    assert kept in [:old, :player, :all]

    # The next turn holds its deck against the last proven networks as well.
    improve = Path.join(dir, "improve")
    assert [_] = File.ls!(Path.join(improve, "anchors"))
    assert [_] = File.ls!(Path.join(improve, "tried"))

    {state, text} = turn.()
    assert [%{id: same}, %{id: same}] = state.history
    assert text =~ "last proven"
  end
end
