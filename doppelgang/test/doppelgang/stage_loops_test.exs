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
    test "mutate_changed never gives back the same options when one is at its limit" do
      knobs = [{:max_colours, :int, 3, 1, 5}, {:polish, :int, 1, 0, 6}]
      params = [max_colours: 5, polish: 0]

      plain = for seed <- 1..40, do: StageLoop.mutate(params, knobs, seed, changes: 1)
      assert params in plain

      for seed <- 1..40 do
        changed = StageLoop.mutate_changed(params, knobs, seed, changes: 1)
        assert Enum.sort(changed) != Enum.sort(params)
        assert changed == StageLoop.mutate_changed(params, knobs, seed, changes: 1)
      end
    end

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
      assert text =~ "over 3 pairs (4 games; 8 pools skipped"
    end

    test "a result with no games says it wasn't measured, not 50%" do
      r = StageLoop.result([0.5, 0.5], %{same: 100})
      text = StageLoop.describe(r)
      assert text =~ "not measured: both builders made the same decks from all 100 pools"
      refute text =~ "50.0%"
    end

    test "a crash in one item is recorded and gives the default" do
      assert StageLoop.pmap([1, 2], 2, :dflt, %{t: 1}, fn x ->
               if x == 2, do: raise("boom"), else: x
             end) ==
               [1, :dflt]
    end
  end

  describe "exploration" do
    @knobs3 [{:a, :int, 20, 2, 60}, {:b, :float, 1.0, 0.1, 5.0}, {:c, :float, 1.0, 0.1, 5.0}]

    test "scales are log-spaced in the range and draws stay in it, times the multiplier" do
      assert StageLoop.scales(0.05, 0.6, 4)
             |> Enum.map(&Float.round(&1, 4))
             |> then(&(hd(&1) == 0.05 and List.last(&1) == 0.6))

      assert length(StageLoop.scales(0.05, 0.6, 4)) == 4

      for seed <- 1..200 do
        s = StageLoop.draw_scale({0.05, 0.6}, 1.0, seed)
        assert s >= 0.05 and s <= 0.6
        assert StageLoop.draw_scale({0.05, 0.6}, 4.0, seed) <= 0.9
      end

      draws = for seed <- 1..200, do: StageLoop.draw_scale({0.05, 0.6}, 1.0, seed)
      assert Enum.min(draws) < 0.1 and Enum.max(draws) > 0.4
    end

    test "mutate takes a scale and a number of changes" do
      params = [a: 20, b: 1.0, c: 1.0]

      for seed <- 1..30 do
        new = StageLoop.mutate(params, @knobs3, seed, scale: 0.6, changes: 3)
        assert Enum.all?([:a, :b, :c], &(new[&1] != params[&1]))
        assert new[:a] in [8, 32] and new[:b] in [0.4, 1.6]
        two = StageLoop.mutate(params, @knobs3, seed, changes: 2)
        assert length(for {k, v} <- two, params[k] != v, do: k) == 2
        # The default is still one option by 15%.
        assert StageLoop.mutate(params, @knobs3, seed) ==
                 StageLoop.mutate(params, @knobs3, seed, scale: 0.15, changes: 1)
      end
    end

    test "stagnation multiplies every two identical generations, a promotion resets towards the base" do
      e0 = StageLoop.new_explore()
      assert e0.mult == 1.0 and e0.stagnant == 0
      e1 = StageLoop.stagnate(e0, [:identical], false, 2)
      assert e1.stagnant == 1 and e1.mult == 1.0
      e2 = StageLoop.stagnate(e1, [:identical, :unknown], false, 2)
      assert e2.stagnant == 2 and e2.mult == 1.5

      e4 =
        e2
        |> StageLoop.stagnate([:identical], false, 2)
        |> StageLoop.stagnate([:identical], false, 2)

      assert e4.stagnant == 4 and e4.mult == 2.25
      assert StageLoop.explore_note(e4) =~ "entropy x2.25 after 4 identical generations"
      # No news changes nothing; a difference resets the run, not the multiplier.
      assert StageLoop.stagnate(e4, [:unknown], false, 2) == e4
      assert StageLoop.stagnate(e4, [:identical, :differs], false, 2) == %{e4 | stagnant: 0}
      promoted = StageLoop.stagnate(e4, [:differs], true, 2)
      assert promoted.stagnant == 0 and promoted.mult == 1.625
      # The multiplier is capped.
      capped =
        Enum.reduce(1..30, e0, fn _, e ->
          StageLoop.stagnate(e, [:identical], false, 2, cap: 4.0)
        end)

      assert capped.mult == 4.0
    end
  end

  describe "build variety" do
    for env <- [:pauper, :on_a_stick, :fdn] do
      test "structural options build legal decks in #{env}" do
        ctx = TrainEnv.new(unquote(env))
        drafts = Pod.draft(ctx, 21, Map.new(0..7, &{&1, Drafter.heuristic()}))

        for max <- [1, 2, 3],
            curve <- [0.0, 2.0],
            noise <- [0.0, 2.0],
            d <- Enum.take(drafts, 3) do
          builder = Builder.new(max_colours: max, curve: curve, card_noise: noise, spells: 22)
          names = Builder.build(builder, d.picks, ctx.values)
          assert length(names) == 40
          deck = Builder.to_deck(names)
          assert length(deck.colours) <= max
          # The same pool builds the same deck.
          assert names == Builder.build(builder, d.picks, ctx.values)
        end
      end
    end

    test "a variant that builds the champion's decks is found by same_share, and a bold one is not" do
      ctx = TrainEnv.new(:on_a_stick)
      champ = Doppelgang.BuildLoop.initial(ctx, %{})
      cfg = %{workers: 2}
      assert Doppelgang.BuildLoop.same_share(ctx, cfg, champ, champ, 2, 5) == 1.0

      bold =
        Doppelgang.BuildLoop.with_params(
          champ,
          Keyword.merge(champ.builder.params,
            max_colours: 1,
            card_noise: 3.0,
            curve: 3.0,
            spells: 21
          )
        )

      assert Doppelgang.BuildLoop.same_share(ctx, cfg, bold, champ, 2, 5) < 0.7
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
        assert summary =~ "scale 15%"
        assert summary =~ "exploration: entropy x"
        {lo, hi} = state.explore.range
        assert lo >= 0.02 and hi <= 0.9 and lo < hi

        # The same directory resumes after generation 1.
        again =
          StageLoop.run(
            module,
            [env: :on_a_stick, dir: dir, say: say, gens: 1] ++ Keyword.delete(@opts, :gens)
          )

        assert again.gen == 1
        assert again.explore.mult == state.explore.mult
        assert File.read!(Path.join(dir, "summary.txt")) =~ "resumed after generation 1 entropy x"
        File.rm_rf!(dir)
      end
    end
  end

  test "Draft.run still accepts no new options", %{ctx: ctx} do
    drafts = Draft.run(ctx.source, seed: 2, values: ctx.values)
    assert length(drafts) == 8
  end
end
