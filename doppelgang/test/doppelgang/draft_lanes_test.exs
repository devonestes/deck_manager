defmodule Doppelgang.DraftLanesTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Cube, Draft, DraftLoop, Drafter, StageLoop, TrainEnv}

  @moduletag timeout: 600_000

  setup_all do
    ctx = TrainEnv.new(:on_a_stick)
    spells = Enum.reject(ctx.cards, &Cube.land?/1)
    white = Enum.filter(spells, &(Cube.colours(&1) == [:W])) |> Enum.uniq_by(& &1.name)
    blue = Enum.filter(spells, &(Cube.colours(&1) == [:U])) |> Enum.uniq_by(& &1.name)
    values = Map.new(ctx.cards, &{&1.name, 1.5})
    %{ctx: ctx, white: white, blue: blue, values: values}
  end

  defp picks(pack, pool, values, opts, n \\ 20) do
    for seed <- 1..n do
      rng = :rand.seed_s(:exsss, {seed, 2, 3})
      {card, _} = Draft.pick(pack, pool, values, 0.0, rng, opts)
      card
    end
  end

  describe "parameters" do
    test "a new drafter has the lane options at their priors" do
      p = Drafter.heuristic().params
      assert p[:signals] > 0 and p[:overlap] > 0 and p[:signal_fade] > 0
      assert p[:lanes] == 1
    end

    test "migrate gives params from before the lane options their priors" do
      old = [
        commitment: 2.0,
        signals: 0.0,
        noise: 0.2,
        lean: 0.0,
        strength: 0.0,
        strength_fade: 20.0
      ]

      p = Drafter.migrate(old)
      assert p[:signals] > 0 and p[:overlap] > 0 and p[:signal_fade] > 0
      assert p[:lean] > 0 and p[:strength] > 0 and p[:lanes] == 1
      assert p[:commitment] == 2.0 and p[:noise] == 0.2
      assert Drafter.migrate(p) == p
    end

    test "migrate keeps a tuned value and adds no lean options to a drafter without them" do
      p = Drafter.migrate(commitment: 2.0, signals: 0.9, noise: 0.2)
      assert p[:signals] == 0.9
      refute Keyword.has_key?(p, :lean)
    end

    test "a params with lanes marked keeps its zeros" do
      p = [commitment: 2.0, signals: 0.0, overlap: 0.0, lanes: 1]
      assert Drafter.migrate(p) == p
    end

    test "an old champion's files load with the priors" do
      dir = Path.join(System.tmp_dir!(), "lanes_champ_#{System.unique_integer([:positive])}")
      File.mkdir_p!(dir)

      File.write!(
        Path.join(dir, "params.etf"),
        :erlang.term_to_binary(commitment: 2.0, signals: 0.0, noise: 0.25, net_weight: 0.0)
      )

      drafter = Drafter.load(dir)
      File.rm_rf!(dir)
      assert drafter.params[:signals] > 0 and drafter.params[:overlap] > 0
    end

    test "the draft loop tunes the lane options" do
      keys = DraftLoop.knobs(%{drafter: Drafter.heuristic()}) |> Enum.map(&elem(&1, 0))
      assert [:signals, :overlap, :signal_fade, :lane_shift] -- keys == []

      with_lean = %{drafter: Drafter.heuristic(lean: 0.5, strength: 1.0)}
      keys = DraftLoop.knobs(with_lean) |> Enum.map(&elem(&1, 0))
      assert [:lean, :strength, :strength_fade] -- keys == []

      knobs = DraftLoop.knobs(%{drafter: Drafter.heuristic()})
      mutated = StageLoop.mutate(Drafter.heuristic().params, knobs, 3, changes: 3, scale: 0.5)
      assert mutated != Drafter.heuristic().params
    end

    test "the options reach the draft and the pick" do
      d = Drafter.heuristic(signals: 0.7, overlap: 0.6, signal_fade: 30.0)
      style = Drafter.draft_opts(%{0 => d})[:seat_style][0]
      assert %{signals: 0.7, overlap: 0.6, signal_fade: 30.0} = style
    end
  end

  describe "signals" do
    test "an open colour pulls a young pool into it, as far as the signals weigh", c do
      [w1, w2, w3, w4 | _] = c.white
      [u | _] = c.blue
      pool = [w1, w2]
      open = %{U: 2.0}

      assert Enum.all?(picks([w3, u], pool, c.values, openness: open, signals: 0.0), &(&1 == w3))
      assert Enum.all?(picks([w4, u], pool, c.values, openness: open, signals: 1.0), &(&1 == u))
    end

    test "a contested colour costs, as far as the overlap weighs", c do
      [w1, w2, w3, w4 | _] = c.white
      [u | _] = c.blue
      pool = [w1, w2, w3]
      contested = %{W: -2.0}

      assert Enum.all?(
               picks([w4, u], pool, c.values, openness: contested, overlap: 0.0),
               &(&1 == w4)
             )

      assert Enum.all?(
               picks([w4, u], pool, c.values, openness: contested, overlap: 3.0),
               &(&1 == u)
             )
    end

    test "the pull fades as the pool settles", c do
      pool = Enum.take(c.white, 24)
      [w | _] = Enum.drop(c.white, 24)
      [u | _] = c.blue
      opts = [openness: %{U: 2.0}, signals: 1.0, signal_fade: 22.0]
      assert Enum.all?(picks([w, u], pool, c.values, opts), &(&1 == w))
    end

    test "open colours never lock a pool out of its own: a big rating still wins", c do
      [w1, w2, w3 | _] = c.white
      [u | _] = c.blue
      values = Map.put(c.values, w3.name, 6.0)
      pool = [w1, w2]

      assert Enum.all?(
               picks([w3, u], pool, values, openness: %{U: 2.0}, signals: 0.4, overlap: 0.3),
               &(&1 == w3)
             )
    end
  end

  describe "drafts" do
    test "pods with lane options draft the same seed identically and never crash", %{ctx: ctx} do
      d = Drafter.heuristic()
      a = Doppelgang.Pod.draft(ctx, 5, Map.new(0..7, &{&1, d}))
      b = Doppelgang.Pod.draft(ctx, 5, Map.new(0..7, &{&1, d}))
      assert Enum.map(a, & &1.picks) == Enum.map(b, & &1.picks)
      assert Enum.all?(a, &(length(&1.picks) == 45))
    end
  end

  describe "the table's drafter" do
    test "a drafter's lean reaches its pick", c do
      [w1, w2, w3 | _] = c.white
      [u | _] = c.blue

      drafter =
        Drafter.leaning(
          Drafter.heuristic(noise: 0.0),
          Doppelgang.ArchetypeLean.fixed(%{u.name => 50.0}, 1.0)
        )

      plain = Drafter.heuristic(noise: 0.0)
      ctx = %{values: c.values, pack_size: 15}
      rng = :rand.seed_s(:exsss, {1, 2, 3})

      assert {^w3, _} = Drafter.pick(plain, [w3, u], [w1, w2], ctx, %{}, rng)
      assert {^u, _} = Drafter.pick(drafter, [w3, u], [w1, w2], ctx, %{}, rng)
    end

    test "leaning_env leans by the environment's archetype set when it has one", %{ctx: ctx} do
      drafter = Drafter.leaning_env(Drafter.heuristic(lean: 0.25, strength: 0.5), :on_a_stick)

      if ctx.archetypes,
        do: assert(Doppelgang.ArchetypeLean.active?(Map.get(drafter, :lean))),
        else: refute(Map.has_key?(drafter, :lean))
    end
  end

  describe "replaying a draft" do
    test "given packs are the ones drafted", %{ctx: ctx} do
      d = Drafter.heuristic()
      drafters = Map.new(0..7, &{&1, d})
      drafts = Doppelgang.Pod.draft(ctx, 5, drafters)
      first = hd(drafts)

      packs =
        for r <- 0..2 do
          for o <- 0..7 do
            for k <- 0..14 do
              dir = if rem(r, 2) == 0, do: 1, else: -1
              seat = Integer.mod(o + k * dir, 8)
              Enum.at(Enum.at(drafts, seat).picks, r * 15 + k)
            end
          end
        end

      opts = [seed: 77, values: ctx.values, packs: packs] ++ Drafter.draft_opts(drafters)
      again = Draft.run(ctx.source, opts)
      assert length(first.picks) == 45
      assert Enum.all?(again, &(length(&1.picks) == 45))

      assert again |> Enum.flat_map(& &1.picks) |> Enum.map(& &1.name) |> Enum.sort() ==
               packs |> List.flatten() |> Enum.map(& &1.name) |> Enum.sort()
    end
  end
end
