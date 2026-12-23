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

    state =
      DeckImprove.run(env,
        dir: dir,
        decks: 1,
        scale: 0.004,
        measure_pods: 2,
        check_pods: 2,
        workers: 4,
        publish: false,
        say: &:ets.insert(lines, {:line, &1})
      )

    text = lines |> :ets.tab2list() |> Enum.map_join("\n", &elem(&1, 1))
    refute text =~ "FAILED"
    assert text =~ "value network" and text =~ "real drafts"
    assert [%{kept: kept}] = state.history
    assert kept in [:old, :player, :all]
  end
end
