defmodule Doppelgang.StageLoopsTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Builder, BuildStudent, Deckbuilder, Draft, Drafter, Pod, StageLoop, TrainEnv}

  @moduletag timeout: 600_000

  setup_all do
    %{ctx: TrainEnv.new(:on_a_stick)}
  end

  describe "Draft.run options" do
    test "a forced pick changes only that pick's consequences, not the random draws", %{ctx: ctx} do
      drafters = Map.new(0..7, &{&1, Drafter.heuristic()})
      base = Pod.draft(ctx, 11, drafters)
      first = hd(hd(base).packs) |> Enum.map(& &1.name) |> Enum.uniq() |> List.last()
      forced = Pod.draft(ctx, 11, drafters, %{0 => %{0 => first}})
      assert hd(forced).picks |> hd() |> Map.fetch!(:name) == first
      # The pack seat 0 saw first is the same, and so is every other seat's first pick.
      assert hd(forced).packs |> hd() == hd(base).packs |> hd()
      assert Enum.map(tl(forced), &hd(&1.picks)) == Enum.map(tl(base), &hd(&1.picks))
      # The same forcing twice gives the same draft.
      assert forced == Pod.draft(ctx, 11, drafters, %{0 => %{0 => first}})
    end

    test "a seat's own style changes how it drafts", %{ctx: ctx} do
      plain = Pod.draft(ctx, 5, Map.new(0..7, &{&1, Drafter.heuristic()}))

      odd =
        Map.new(
          0..7,
          &{&1, Drafter.heuristic(if(&1 == 0, do: [commitment: 0.0, noise: 3.0], else: []))}
        )

      styled = Pod.draft(ctx, 5, odd)
      refute hd(plain).picks == hd(styled).picks
    end
  end

  describe "Drafter" do
    test "draft options carry a network only when it has weight" do
      net = %{kind: :pick_net}

      d =
        Drafter.draft_opts(%{
          0 => Drafter.heuristic([net_weight: 0.0], net),
          1 => Drafter.heuristic([net_weight: 1.5], net)
        })

      assert d[:seat_networks] == %{1 => net}
      assert d[:seat_style][1].net_weight == 1.5
      refute Map.has_key?(d[:seat_style][0], :net_weight)
    end

    test "saves and loads", %{} do
      dir = Path.join(System.tmp_dir!(), "drafter_#{System.unique_integer([:positive])}")
      Drafter.save(Drafter.heuristic(commitment: 3.0), dir)
      assert Drafter.load(dir).params[:commitment] == 3.0
      File.rm_rf!(dir)
    end
  end

  describe "Deckbuilder options" do
    test "spells, creatures and card bonus", %{ctx: ctx} do
      drafts = Pod.draft(ctx, 3, Map.new(0..7, &{&1, Drafter.heuristic()}))
      pool = hd(drafts).picks
      plain = Deckbuilder.build(pool, ctx.values)
      assert length(plain.spells) == 23
      fewer = Deckbuilder.build(pool, ctx.values, spells: 21)
      assert length(fewer.spells) == 21
      assert Deckbuilder.size(fewer) == 40

      # Making a card of the pool worth a lot gets it into the deck.
      out = Enum.find(pool, &(&1 not in plain.spells and not Doppelgang.Cube.land?(&1)))
      boosted = Deckbuilder.build(pool, ctx.values, card_bonus: %{out.name => 50.0})
      assert out.name in Enum.map(boosted.spells, & &1.name)
    end
  end

  describe "Builder" do
    test "builds 40 cards and saves and loads", %{ctx: ctx} do
      pool = hd(Pod.draft(ctx, 4, Map.new(0..7, &{&1, Drafter.heuristic()}))).picks
      names = Builder.build(Builder.new(), pool, ctx.values)
      assert length(names) == 40
      dir = Path.join(System.tmp_dir!(), "builder_#{System.unique_integer([:positive])}")
      Builder.save(Builder.new(spells: 22), dir)
      assert Builder.load(dir).params[:spells] == 22
      File.rm_rf!(dir)
    end

    test "the deck form matches the deckbuilder's, and a drafter picks from a pack", %{ctx: ctx} do
      drafts = Pod.draft(ctx, 4, Map.new(0..7, &{&1, Drafter.heuristic()}))
      pool = hd(drafts).picks
      deck = Builder.deck(Builder.new(), pool, ctx.values)
      assert Deckbuilder.size(deck) == 40
      assert Enum.all?(deck.colours, &(&1 in [:W, :U, :B, :R, :G]))

      pack = hd(hd(drafts).packs)
      rng = :rand.seed_s(:exsss, {1, 2, 3})
      {card, _} = Drafter.pick(Drafter.heuristic(), pack, [], ctx, %{}, rng)
      assert card in pack
    end

    test "a student's bonus is centred and bounded", %{ctx: ctx} do
      pool = hd(Pod.draft(ctx, 4, Map.new(0..7, &{&1, Drafter.heuristic()}))).picks
      rows = BuildStudent.rows(pool, ctx.values)

      examples =
        for {{card, x}, i} <- Enum.with_index(rows ++ rows ++ rows ++ rows),
            do: {x, rem(i, 3) == 0 or card.name == ""}

      model = BuildStudent.train(examples, Enum.take(examples, 10), epochs: 2)
      bonus = BuildStudent.bonus(model, pool, ctx.values, 2.0)
      assert Enum.all?(Map.values(bonus), &(abs(&1) <= 6.0))
    end
  end

  describe "StageLoop" do
    @knobs [{:a, :int, 5, 2, 9}, {:b, :float, 1.0, 0.1, 2.0}]

    test "mutate changes one live option by 15% inside its limits" do
      for seed <- 1..40 do
        params = [a: 5, b: 1.0, c: :x]
        new = StageLoop.mutate(params, @knobs, seed)
        changed = for {k, v} <- new, params[k] != v, do: k
        assert length(changed) == 1
        assert new[:a] in 2..9
        assert new[:b] >= 0.1 and new[:b] <= 2.0
        assert new[:c] == :x
      end

      assert StageLoop.mutate([a: 9], [{:a, :int, 5, 2, 9}], 1)[:a] in [8, 9]
      assert StageLoop.mutate([a: 1], [], 1) == [a: 1]
    end

    test "a zero option starts from the knob's start value" do
      assert StageLoop.mutate([a: 0], [{:a, :float, 0.5, 0.0, 3.0}], 3)[:a] in [0.575, 0.425]
    end

    test "batches pool into one interval" do
      b = %{mean: 0.6, low: 0.5, high: 0.7, pairs: 10, tally: %{win: 3}}

      p =
        StageLoop.pool_batches([
          b,
          %{b | mean: 0.4, low: 0.3, high: 0.5, tally: %{win: 1, loss: 2}}
        ])

      assert p.mean == 0.5 and p.pairs == 20 and p.tally == %{win: 4, loss: 2}
      assert p.high - p.low < 0.2
    end

    test "describes a result, with games not played" do
      r = StageLoop.result([0.5, 0.5, 0.75], %{win: 3, loss: 1, same: 8})
      text = StageLoop.describe(r)
      assert text =~ "over 3 pairs (4 games, 8 not played"
    end

    test "a crash in one item is recorded and gives the default" do
      assert StageLoop.pmap([1, 2], 2, :dflt, %{t: 1}, fn x ->
               if x == 2, do: raise("boom"), else: x
             end) ==
               [1, :dflt]
    end
  end

  describe "the loops, end to end on a few pods" do
    @opts [
      gens: 1,
      pods: 2,
      labels: 2,
      batch: 1,
      cap: 1,
      confirm_pairs: 1,
      league_pairs: 1,
      pop_pairs: 1,
      report_every: 1,
      report_pairs: 1,
      tune_every: 1,
      epochs: 1,
      workers: 2,
      publish: false,
      test_promote: true,
      hours: 1.0
    ]

    for stage <- [:draft, :build] do
      test "#{stage}: a generation runs, writes its summary and resumes", %{} do
        dir =
          Path.join(
            System.tmp_dir!(),
            "loop_#{unquote(stage)}_#{System.unique_integer([:positive])}"
          )

        module = if unquote(stage) == :draft, do: Doppelgang.DraftLoop, else: Doppelgang.BuildLoop
        lines = :ets.new(:lines, [:public, :bag])
        say = fn text -> :ets.insert(lines, {:line, text}) end
        run = fn -> StageLoop.run(module, [env: :on_a_stick, dir: dir, say: say] ++ @opts) end

        state = run.()
        assert state.gen == 1
        summary = File.read!(Path.join(dir, "summary.txt"))
        assert summary =~ "generation 1"
        assert summary =~ "self-play"
        assert summary =~ "champion vs today's bot"
        assert File.exists?(Path.join([dir, "champions", "0", "params.etf"]))
        refute summary =~ "failed:"

        # The same directory resumes after generation 1.
        again =
          StageLoop.run(
            module,
            [env: :on_a_stick, dir: dir, say: say, gens: 1] ++ Keyword.delete(@opts, :gens)
          )

        assert again.gen == 1
        File.rm_rf!(dir)
      end
    end
  end

  test "Draft.run still accepts no new options", %{ctx: ctx} do
    drafts = Draft.run(ctx.source, seed: 2, values: ctx.values)
    assert length(drafts) == 8
  end
end
