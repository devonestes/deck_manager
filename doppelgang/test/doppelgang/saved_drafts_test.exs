defmodule Doppelgang.SavedDraftsTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Agents.Student
  alias Doppelgang.{Game, PickTiming, SavedDrafts, Trophy, Value, WholeDeck}

  @deck List.duplicate("Plains", 17) ++ List.duplicate("Grizzly Bears", 23)

  setup do
    dir = Path.join(System.tmp_dir!(), "saved_drafts_#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(dir) end)
    %{root: Path.join(dir, "saved"), out: Path.join(dir, "out")}
  end

  # A draft of two seats and one game between them.
  defp pod(seed) do
    side = fn won ->
      Value.pack(
        for i <- 1..7,
            do: {[i * 1.0 | List.duplicate(0.0, length(Value.names()) - 1)], won}
      )
    end

    shown = %{
      cards: [{"Grizzly Bears", [:drawn]}],
      seen: %{"Grizzly Bears" => 3},
      plays: [],
      lands: 17,
      hand: {3, 1, 0, 7, true}
    }

    %{
      seed: seed,
      games: [
        %{
          seed: seed * 100 + 1,
          decks: [@deck, @deck],
          ids: ["a", "b"],
          won: 0,
          shown: %{0 => shown, 1 => shown},
          hands: [{"a", [1.0, 0.5], 1.0}, {"b", [1.0, 0.5], 0.0}],
          positions: [{"a", side.(true)}, {"b", side.(false)}]
        }
      ],
      seats:
        for {id, rate} <- [{"a", 1.0}, {"b", 0.0}] do
          %{
            id: id,
            seat: 0,
            rate: rate,
            deck: @deck,
            pool: @deck,
            rows: [%{label: "Plains", pick: 1}],
            picks:
              for _ <- 1..7 do
                PickTiming.pack(%{
                  rows: [List.duplicate(0.0, length(PickTiming.names()))],
                  base: [0.0],
                  label: 0
                })
              end
          }
        end
    }
  end

  defp taught(seed),
    do: [{{{"a", seed}, :target}, List.duplicate(0.0, length(Student.names())), 0.5}]

  defp run(root, out, drafts, opts) do
    opts = Keyword.merge([drafts: drafts, networks_at: 1000], opts)
    run = SavedDrafts.start(root, :neo, out, opts)
    for k <- 1..drafts, s = run.base + k, do: SavedDrafts.write(run, :neo, pod(s), taught(s))
    run
  end

  defp take(root, opts),
    do:
      SavedDrafts.take(
        root,
        :neo,
        Keyword.merge([ids: ["a", "b"], home: "h", drafts: 5, times: 2, ended: []], opts)
      )

  test "a saved draft teaches what one of practice does, but for opening hands", c do
    run = run(c.root, c.out, 3, [])
    saved = take(c.root, [])

    assert Enum.map(saved.pods, & &1.seed) == for(k <- 1..3, do: run.base + k)
    [pod | _] = saved.pods
    [game] = pod.games
    assert %{won: 0, ids: ["a", "b"], decks: [@deck, @deck], hands: []} = game
    assert %{seen: %{"Grizzly Bears" => 3}, hand: nil} = game.shown[0]

    # Every third pick.
    assert Enum.map(pod.seats, &{&1.id, &1.rate, length(&1.picks)}) == [
             {"a", 1.0, 3},
             {"b", 0.0, 3}
           ]

    # Every third position of each side, and the options looked into.
    assert %{packs: [{_, %{n: 3}}, _, _], labels: [{_, :target, _, 0.5}, _, _]} = saved.play["a"]
    assert %{packs: [_, _, _], labels: []} = saved.play["b"]
    assert take(c.root, ids: ["a"]).pods |> hd() |> Map.take([:games]) == %{games: []}
  end

  test "a training gets no draft twice, and fewer the more turns have changed the networks", c do
    run = run(c.root, c.out, 20, [])
    seeds = fn saved -> Enum.map(saved.pods, &(&1.seed - run.base)) end

    first = take(c.root, [])
    assert seeds.(first) == Enum.to_list(1..10)
    SavedDrafts.mark(first, "h", 7)

    # The turn that learned from them and one more have ended since; one ended before these networks were made.
    second = take(c.root, ended: [3000, 2000, 500])
    assert seeds.(second) == Enum.to_list(11..15)
    assert second.note =~ "2 turns" and second.note =~ "5 not learned"
    assert seeds.(take(c.root, home: "another")) == Enum.to_list(1..10)
    assert %{pods: [], play: nil, taken: []} = take(c.root, ended: Enum.to_list(2000..2030))
  end

  test "another environment's first networks read the newest drafts, and take them from nobody",
       c do
    run = run(c.root, c.out, 3, [])
    seeds = SavedDrafts.recent(c.root, :neo, 2, &[&1.seed])
    # (Their hands here are described by two numbers, but it is their names that count.)
    assert seeds == [run.base + 3, run.base + 2]
    assert SavedDrafts.recent(c.root, :fdn, 2, &[&1.seed]) == []
    assert length(take(c.root, []).pods) == 3
  end

  test "the newest networks' drafts come first", c do
    run(c.root, c.out, 6, base: 5000, networks_at: 1000)
    run(c.root, c.out <> "2", 6, base: 7000, networks_at: 2000)
    seeds = Enum.map(take(c.root, drafts: 4).pods, & &1.seed)
    assert seeds == Enum.to_list(7001..7006) ++ [5001, 5002]
  end

  test "drafts bots learned from can't measure them again, and a new run has new seeds", c do
    run = run(c.root, c.out, 3, [])
    # A stopped run goes on with its own.
    assert SavedDrafts.start(c.root, :neo, c.out, drafts: 5, networks_at: 1).base == run.base
    assert run.base >= 1_000_000_000
    SavedDrafts.mark(take(c.root, []), "h", 1)

    for {out, opts} <- [
          {c.out, []},
          {c.out <> "2", [base: run.base]},
          {c.out <> "2", [base: run.base - 3]}
        ] do
      assert_raise ArgumentError, ~r/learned from/, fn ->
        SavedDrafts.start(c.root, :neo, out, [drafts: 5, networks_at: 1] ++ opts)
      end
    end

    assert SavedDrafts.start(c.root, :neo, c.out <> "2", base: 5, drafts: 5, networks_at: 1).base ==
             5

    # A run from before each had its own goes on with those it had.
    File.mkdir_p!(c.out <> "3")
    File.write!(c.out <> "3/pods_0001.jsonl", "")

    assert SavedDrafts.start(c.root, :neo, c.out <> "3", drafts: 5, networks_at: 1).base ==
             990_000
  end

  test "only what our own bots played is learned from, never 17lands' data", c do
    for folder <- ["data/17lands", "data/compare_17lands/saved", "data/17Lands_more/x"] do
      assert_raise ArgumentError, ~r/17lands/, fn -> SavedDrafts.check!(folder, :neo) end
      assert_raise ArgumentError, ~r/17lands/, fn -> take(folder, []) end

      assert_raise ArgumentError, ~r/17lands/, fn ->
        SavedDrafts.start(folder, :neo, c.out, drafts: 1, networks_at: 1)
      end
    end

    run = run(c.root, c.out, 1, [])
    assert SavedDrafts.check!(c.root, :neo) == :ok
    assert_raise ArgumentError, ~r/no saved drafts/, fn -> SavedDrafts.check!(c.root, :fdn) end

    # Whatever else lies there: a file that doesn't say it is ours, or is of another environment, is refused.
    [file] = Path.wildcard(Path.join(run.dir, "*.etf"))
    ours = file |> File.read!() |> :erlang.binary_to_term()

    for other <- [Map.delete(ours, :kind), %{ours | env: "fdn"}, [%{cards: @deck, wins: 7}]] do
      File.write!(file, :erlang.term_to_binary(other))
      assert_raise ArgumentError, ~r/no draft of our own/, fn -> take(c.root, []) end
    end
  end

  test "networks that read other inputs by now leave out what they can't read", c do
    run = run(c.root, c.out, 1, [])
    [file] = Path.wildcard(Path.join(run.dir, "*.etf"))
    ours = file |> File.read!() |> :erlang.binary_to_term()
    old = %{ours | names: %{ours.names | positions: ["x"], options: ["y"], timing: ["z"]}}
    File.write!(file, :erlang.term_to_binary(old))

    saved = take(c.root, [])
    assert %{packs: [], labels: []} = saved.play["a"]
    assert [%{games: [_], seats: [%{picks: [], rows: [_]}, _]}] = saved.pods
  end

  test "a game watched from outside teaches what a practice game does" do
    a = List.duplicate("Forest", 17) ++ List.duplicate("Grizzly Bears", 23)
    b = List.duplicate("Mountain", 17) ++ List.duplicate("Lightning Bolt", 23)
    options = [[consider: false], [consider: false]]

    until = fn state ->
      seen = Process.get(:seen, {0, []})
      Process.put(:seen, Trophy.moment(seen, state, 8))
      hands = for p <- [0, 1], do: Enum.map(state.players[p].hand, & &1.card.name)
      if state.turn > 0 and Process.get(:kept) == nil, do: Process.put(:kept, hands)
      false
    end

    for seed <- 1..4 do
      Process.delete(:seen)
      Process.delete(:kept)
      agents = for o <- options, do: {Trophy.module(o), o}
      final = Game.play([a, b], agents, seed: seed, first: 0, until: until).state

      opening =
        for {kept, p} <- Enum.with_index(Process.get(:kept)), into: %{} do
          {p, %{kept: kept, sent: final.players[p].mulligans + 1}}
        end

      {_, moments} = Process.get(:seen)
      watched = Trophy.teaches(final, moments, [a, b], opening, "fdn")
      played = Trophy.record([a, b], options, seed, "fdn")

      sorted = fn hands ->
        # (What went back and what the other had said is told by those who kept the hands.)
        Map.new(hands, fn {p, h} ->
          {p, %{cards: Enum.sort(h.cards), their_mulligans: h.their_mulligans}}
        end)
      end

      assert played.positions[0].n > 0

      assert %{watched | hands: sorted.(watched.hands)} == %{
               played
               | hands: sorted.(played.hands)
             }
    end
  end

  test "a saved draft went well or badly beside other saved ones, not beside practice" do
    drafts = [
      %{id: "a", rate: 0.3},
      %{id: "a", rate: 0.4},
      %{id: "a", rate: 0.6, saved: true},
      %{id: "a", rate: 0.7, saved: true}
    ]

    better = WholeDeck.advantage(drafts)
    assert [x, y, x, y] = drafts |> Enum.map(better) |> Enum.map(&Float.round(&1, 6))
    assert x < 0 and y > 0
  end
end
