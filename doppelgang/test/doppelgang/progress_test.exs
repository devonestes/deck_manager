defmodule Doppelgang.ProgressTest do
  use ExUnit.Case, async: false

  alias Doppelgang.Progress
  alias Doppelgang.Progress.{Eval, Identity, Pipeline, Report, Stats}
  alias Doppelgang.{ArchetypeModel, Builder, Drafter, TrainCycle, TrainEnv, Value}

  setup do
    dir = Path.join(System.tmp_dir!(), "progress_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: dir}
  end

  describe "significance" do
    test "a rate near 50% over many games is not significantly off even" do
      cell = Stats.cell(List.duplicate({0.5, 1}, 200) ++ [{1.0, 1}, {0.0, 1}])
      refute Stats.off_even?(cell)
    end

    test "a clear gain is significant against 50% and against a weaker cell" do
      strong = Stats.cell(List.duplicate({1.0, 1}, 70) ++ List.duplicate({0.0, 1}, 30))
      weak = Stats.cell(List.duplicate({1.0, 1}, 50) ++ List.duplicate({0.0, 1}, 50))
      assert Stats.off_even?(strong)
      refute Stats.off_even?(weak)

      assert Stats.differs?(
               strong,
               Stats.cell(List.duplicate({1.0, 1}, 40) ++ List.duplicate({0.0, 1}, 60))
             )

      near = Stats.cell(List.duplicate({1.0, 1}, 55) ++ List.duplicate({0.0, 1}, 45))
      refute Stats.differs?(near, weak)
    end

    test "too few games are never significant, and a missing cell is not" do
      few = Stats.cell(List.duplicate({1.0, 1}, 5))
      refute Stats.differs?(few, Stats.fixed(0.5))
      refute Stats.differs?(nil, Stats.fixed(0.5))
      assert Stats.cell([]) == nil
    end

    test "games of one pod count as one cluster, widening the interval" do
      split = for i <- 1..20, do: {if(rem(i, 2) == 0, do: 8.0, else: 0.0), 8}
      clustered = Stats.cell(split)
      binomial = Stats.cell(for _ <- 1..80, do: {0.5, 1})
      assert clustered.se > binomial.se
    end
  end

  describe "archetype identities across cycles" do
    defp arch(index, name, pair, cards, uid \\ nil),
      do: %{index: index, uid: uid, name: name, pair: pair, core: MapSet.new(cards)}

    test "an archetype that drifts keeps its label; new, merged and gone ones are reported" do
      a = arch(0, "WB tokens sacrifice", "WB", ~w(a1 a2 a3 a4 a5 a6 a7 a8))
      b = arch(1, "UR spells", "UR", ~w(b1 b2 b3 b4 b5 b6 b7 b8))
      c = arch(2, "G ramp", "G", ~w(c1 c2 c3 c4 c5 c6 c7 c8))
      {reg0, labels0, _} = Identity.match(Identity.new(), [a, b, c], 0)
      assert labels0 == %{0 => "WB tokens sacrifice", 1 => "UR spells", 2 => "G ramp"}

      # Cycle 1: a drifted (6 of 8 cards kept, 2 new), the set's indexes are shuffled, b and c
      # merged into one archetype, a brand new black deck appeared.
      a1 = arch(3, "WB aristocrats", "WB", ~w(a1 a2 a3 a4 a5 a6 x1 x2))
      bc = arch(0, "URG stuff", "UR", ~w(b1 b2 b3 b4 c1 c2 c3 c4))
      new = arch(1, "B graveyard", "B", ~w(n1 n2 n3 n4 n5 n6))

      {reg1, labels1, events} = Identity.match(reg0, [a1, bc, new], 1)
      assert labels1[3] == "WB tokens sacrifice"
      assert labels1[0] in ["UR spells", "G ramp"]
      assert labels1[1] == "B graveyard"
      assert {:new, "B graveyard"} in events

      assert Enum.any?(events, &match?({{:merged, "UR spells"}, "G ramp"}, &1)) or
               Enum.any?(events, &match?({{:merged, "G ramp"}, "UR spells"}, &1))

      # The matched entry follows the drift: next cycle's overlap is with the new core.
      entry = Enum.find(reg1.entries, &(&1.label == "WB tokens sacrifice"))
      assert MapSet.member?(entry.core, "x1")
      assert entry.last == 1 and entry.first == 0
    end

    test "matching is one to one: two similar archetypes do not share a label" do
      a = arch(0, "WG counters", "WG", ~w(a1 a2 a3 a4 a5 a6))
      {reg, _, _} = Identity.match(Identity.new(), [a], 0)
      twin1 = arch(0, "WG counters", "WG", ~w(a1 a2 a3 a4 a5 a6))
      twin2 = arch(1, "WG counters", "WG", ~w(a1 a2 a3 a4 a5 z1))
      {_, labels, events} = Identity.match(reg, [twin1, twin2], 1)
      assert labels[0] == "WG counters"
      assert labels[1] != labels[0]
      assert Enum.any?(events, &match?({{:split, "WG counters"}, _}, &1))
    end

    test "the identify stage's own uid keeps an identity even when the cards moved" do
      a = arch(0, "R aggro", "R", ~w(a1 a2 a3 a4 a5 a6), 7)
      {reg, _, _} = Identity.match(Identity.new(), [a], 0)
      moved = arch(5, "R burn", "R", ~w(q1 q2 q3 q4 q5 q6), 7)
      {_, labels, events} = Identity.match(reg, [moved], 1)
      assert labels[5] == "R aggro"
      refute Enum.any?(events, &match?({:new, _}, &1))
    end

    test "the colour pair of a deck comes from its spells" do
      assert Identity.colour_pair(["Plains", "Island"]) == "C"
    end
  end

  describe "baseline" do
    defp write_stage(dir, stage, champ, content) do
      path = Path.join([dir, "#{stage}", "champions", "#{champ}"])
      File.mkdir_p!(path)
      file = if stage == :identify, do: "model.etf", else: "params.etf"
      File.write!(Path.join(path, file), content)
    end

    test "is frozen from generation 0 and never overwritten on a resume", %{dir: dir} do
      for stage <- Pipeline.stages(), do: write_stage(dir, stage, 0, "gen0 #{stage}")
      File.write!(Path.join([dir, "draft", "state.etf"]), "x")

      assert Progress.freeze(dir) == %{draft: :gen0, build: :gen0, play: :gen0, identify: :gen0}
      assert Progress.frozen?(dir)
      base = Path.join([dir, "progress", "baseline", "draft", "params.etf"])
      assert File.read!(base) == "gen0 draft"

      # A resumed run has later champions and even a changed champion 0: the baseline stays.
      write_stage(dir, :draft, 0, "changed")
      write_stage(dir, :draft, 3, "later")
      Progress.freeze(dir, true)
      assert File.read!(base) == "gen0 draft"
    end

    test "a stage that has not run yet is pending, and frozen as today's bot at the end of a cycle",
         %{dir: dir} do
      write_stage(dir, :draft, 0, "d")
      assert Progress.freeze(dir) == %{draft: :gen0}
      refute Progress.frozen?(dir)

      assert %{identify: :default, build: :default, play: :default} =
               Progress.freeze(dir, true) |> Map.take([:identify, :build, :play])

      assert Progress.frozen?(dir)
    end
  end

  describe "time" do
    test "a comparison with no time left plays nothing" do
      ctx = %{TrainEnv.new(:on_a_stick) | archetypes: nil}
      p = Pipeline.ready(ctx, Pipeline.load(ctx, %{}))

      pods =
        Eval.compare(ctx, p, p,
          workers: 1,
          clock: fn -> 100 end,
          until: 100,
          classify: fn _ -> %{label: nil, pair: "C"} end
        )

      assert pods == []
    end

    @tag :slow
    test "batches stop when the clock passes the deadline" do
      ctx = %{TrainEnv.new(:on_a_stick) | archetypes: nil}
      p = Pipeline.ready(ctx, Pipeline.load(ctx, %{}))
      ticks = :counters.new(1, [])

      clock = fn ->
        :counters.add(ticks, 1, 1)
        :counters.get(ticks, 1)
      end

      pods =
        Eval.compare(ctx, p, p,
          workers: 1,
          clock: clock,
          until: 3,
          max_pods: 20,
          classify: fn _ -> %{label: nil, pair: "C"} end
        )

      assert length(pods) == 2
      assert Enum.all?(pods, &(length(&1.games) == 8))
      assert Enum.map(pods, & &1.seed) == [Eval.pod_seed(1), Eval.pod_seed(2)]
    end

    test "an evaluation with no time writes a note and no numbers, and can be run later", %{
      dir: dir
    } do
      Progress.freeze(dir, true)
      File.mkdir_p!(Progress.folder(dir))
      Progress.snapshot(dir, 1, %{})
      now = fn -> 500 end

      assert Progress.evaluate(:on_a_stick, dir, 1, clock: now, until: 500, workers: 1) ==
               :skipped

      [cycle] = Progress.cycles(dir)
      assert cycle.cycle == 1 and cycle.comparisons == %{}
      assert hd(cycle.notes) =~ "no evaluation time"
      assert Progress.render(:on_a_stick, dir) =~ "no evaluation time"
    end
  end

  describe "tables" do
    defp pod(seed, a_wins) do
      games = for k <- 0..7, do: {rem(k, 2) * 2, 1, if(k < a_wins, do: :win, else: :loss)}

      %{
        seed: seed,
        swap: 0,
        decks: %{},
        side: %{0 => :a, 1 => :b, 2 => :a, 3 => :b},
        info: %{
          0 => %{label: "WB x", pair: "WB"},
          1 => %{label: "UR y", pair: "UR"},
          2 => %{label: "WB x", pair: "WB"},
          3 => %{label: "UR y", pair: "UR"}
        },
        games: games
      }
    end

    test "a jump between cycles is listed and marked" do
      cycle = fn n, wins ->
        %{
          cycle: n,
          comparisons: %{overall: %{pods: for(i <- 1..30, do: pod(i, wins)), seconds: 1}},
          archetypes: [],
          mirror: nil
        }
      end

      base = %{
        cycle: 0,
        comparisons: %{baseline: %{pods: for(i <- 1..30, do: pod(i, 4)), seconds: 1}},
        archetypes: [],
        mirror: nil
      }

      report = Report.build([base, cycle.(1, 4), cycle.(2, 7)])

      assert Enum.any?(
               report.jumps,
               &(&1.cycle == 2 and &1.kind == :previous and &1.row =~ "full pipeline")
             )

      refute Enum.any?(report.jumps, &(&1.cycle == 1))
      md = Report.markdown(:test, report)
      assert md =~ "## Significant changes"
      assert md =~ "| full pipeline (current vs baseline) |"
      assert md =~ " ^ (b+)"
    end
  end

  describe "a run" do
    # Stages that write real champion folders (today's agents), so the evaluation runs on them.
    defp stages(model) do
      save = fn dir, fun ->
        for target <- [Path.join(dir, "champion"), Path.join([dir, "champions", "0"])] do
          File.mkdir_p!(target)
          fun.(target)
        end
      end

      %{
        identify: fn _env, o ->
          save.(o[:dir], &ArchetypeModel.save(model, Path.join(&1, "model.etf")))
          %{gen: 1, champion: 0, report: nil}
        end,
        draft: fn _env, o ->
          save.(o[:dir], &Drafter.save(Drafter.heuristic(), &1))
          %{gen: 1, champion: 0, report: nil}
        end,
        build: fn _env, o ->
          save.(o[:dir], &Builder.save(Builder.new(), &1))
          %{gen: 1, champion: 0, report: nil}
        end,
        play: fn _env, o ->
          save.(o[:dir], fn t ->
            File.write!(Path.join(t, "params.etf"), :erlang.term_to_binary(perturb: 0.0))
            Value.save(Value.load(), Path.join(t, "value.etf"))
          end)

          %{gen: 1, champion: 0, report: nil}
        end
      }
    end

    @tag :slow
    test "the baseline and cycle 1 are evaluated and written to progress.md", %{dir: dir} do
      model = ArchetypeModel.load("fdn")

      state =
        TrainCycle.run(:on_a_stick,
          dir: dir,
          cycles: 1,
          hours: 10.0,
          fixed_budgets: true,
          say: fn _ -> :ok end,
          testbed: fn _, _, _ -> :ok end,
          clock: fn -> System.monotonic_time(:second) end,
          stages: stages(model),
          progress: true,
          progress_budget_s: 600,
          progress_eval: [max_pods: 2, mirror_rounds: 1, deck_pods: 1],
          workers: 2
        )

      assert state.cycle == 2
      assert Progress.frozen?(dir)
      assert File.exists?(Path.join([dir, "progress", "baseline", "draft", "params.etf"]))
      assert File.exists?(Path.join([dir, "progress", "snap", "1", "play", "value.etf"]))

      assert [%{cycle: 0}, %{cycle: 1} = c1] = Progress.cycles(dir)
      assert c1.comparisons[:overall].pods != []
      assert Map.has_key?(c1.comparisons, :draft)

      md = File.read!(Path.join(dir, "progress.md"))
      assert md =~ "| row | baseline | c1 |"
      assert md =~ "full pipeline (current vs baseline)"
      assert md =~ "## Per archetype: draft"
      assert md =~ "## Per colour pair: play"
    end

    @tag timeout: 600_000
    @tag :slow
    test "per-deck nets are reported: against the shared champion, the field and per archetype",
         %{dir: dir} do
      model = ArchetypeModel.load("fdn")

      names =
        :fdn
        |> Doppelgang.Environment.source()
        |> Doppelgang.Environment.cards()
        |> Enum.map(& &1.name)

      base = stages(model)

      nets = fn o, entry ->
        champion = Path.join(o[:dir], "champion")
        index = Doppelgang.DeckNets.sync(o[:cycle_dir], champion, model, names, o[:cycle])

        for {_i, id} <- index.ids do
          Doppelgang.DeckNets.put_entry(Doppelgang.DeckNets.dir(champion), id, entry.(id))
        end
      end

      promoted = fn _id ->
        %{
          params: [perturb: 0.0, block_at: 9],
          value: Value.load(),
          meta: %{
            gen: 1,
            promotions: [%{gen: 1, what: "parameter variant", mean: 0.58, low: 0.52, pairs: 300}]
          }
        }
      end

      stages =
        base
        |> Map.update!(:draft, fn f ->
          fn env, o ->
            r = f.(env, o)

            nets.(
              o,
              &%{
                params: Doppelgang.Drafter.heuristic().params,
                value: nil,
                meta: %{gen: 0, promotions: []},
                id: &1
              }
            )

            r
          end
        end)
        |> Map.update!(:play, fn f ->
          fn env, o ->
            r = f.(env, o)
            nets.(o, promoted)
            r
          end
        end)

      TrainCycle.run(:fdn,
        dir: dir,
        cycles: 1,
        hours: 10.0,
        fixed_budgets: true,
        say: fn _ -> :ok end,
        testbed: fn _, _, _ -> :ok end,
        stages: stages,
        progress: true,
        progress_budget_s: 480,
        progress_eval: [max_pods: 2, mirror_rounds: 1, deck_pods: 1],
        workers: 2
      )

      assert [%{cycle: 0}, %{cycle: 1} = c1] = Progress.cycles(dir)
      assert c1.decks.play != [] and c1.decks.draft != []
      assert Map.has_key?(c1.comparisons, :deck_draft)
      assert c1.deck_mirror != []
      assert Enum.all?(c1.deck_field, &(&1.deck != nil))

      md = File.read!(Path.join(dir, "progress.md"))
      assert md =~ "## Per-deck networks"
      assert md =~ "parameter variant"
      assert md =~ "Per-deck play nets: per-deck net vs the shared champion"
      assert md =~ "Per-deck play nets by opponent archetype"
      assert md =~ "Per-deck drafters"
    end
  end
end
