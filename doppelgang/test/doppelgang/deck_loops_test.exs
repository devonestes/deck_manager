defmodule Doppelgang.DeckLoopsTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{ArchetypeLean, ArchetypeModel, Builder, Card, DeckBuildLoop, DeckDraftLoop}
  alias Doppelgang.{DeckModel, DeckNets, DeckPlayLoop, Drafter, Environment, Trophy, Value}

  @moduletag timeout: 3_600_000

  setup_all do
    model = ArchetypeModel.load("fdn")
    names = :fdn |> Environment.source() |> Environment.cards() |> Enum.map(& &1.name)
    table = ArchetypeLean.table(model, names)
    all = Trophy.decks("fdn").trophy.train
    top = fn d -> DeckNets.top(%{table: table}, d.cards) end

    # The deck type most of the test bed's decks clearly are.
    {type, sure} =
      all
      |> Enum.filter(&(elem(top.(&1), 1) >= DeckNets.min_share()))
      |> Enum.group_by(&elem(top.(&1), 0))
      |> Enum.max_by(fn {i, decks} -> {length(decks), -i} end)

    mine = Enum.take(sure, 5)

    # The other types' decks are the field the net is judged against, but for one type, which has no deck there.
    without = if type == 2, do: 1, else: 2
    field = all |> Enum.reject(&(&1 in mine or elem(top.(&1), 0) == without)) |> Enum.take(10)
    %{decks: mine, field: field, type: type, without: without}
  end

  setup do
    dir = Path.join(System.tmp_dir!(), "deckloops_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: dir}
  end

  # A clock that moves one second a call, so a budget is a number of checks.
  defp clock do
    counter = :counters.new(1, [])

    fn ->
      :counters.add(counter, 1, 1)
      :counters.get(counter, 1)
    end
  end

  defp play_dir(ctx) do
    play = Path.join(ctx.dir, "play")
    champion = Path.join(play, "champion")
    File.mkdir_p!(champion)

    File.write!(
      Path.join(champion, "params.etf"),
      :erlang.term_to_binary(learn: [:target], perturb: 0.15)
    )

    Value.save(Value.load(), Path.join(champion, "value.etf"))
    bed = %{trophy: %{train: ctx.decks ++ ctx.field, eval: []}, low: %{train: [], eval: []}}
    File.write!(Path.join(play, "decks.etf"), :erlang.term_to_binary(bed))
    play
  end

  def quiet(_), do: :ok

  defp said(cycle) do
    receive do
      {:said, ^cycle, line} -> [line | said(cycle)]
    after
      0 -> []
    end
  end

  defp tiny(type),
    do: [
      min_decks: 4,
      types: [type],
      practice_pods: 2,
      variants: 1,
      screen_pairs: 2,
      batch: 2,
      cap: 2,
      confirm_pairs: 2,
      value_games: 6,
      epochs: 1,
      min_slice: 0,
      workers: 2,
      say: &__MODULE__.quiet/1
    ]

  describe "the play stage's per-deck nets" do
    @tag :slow
    test "an archetype with enough decks gets a net started from the shared champion", ctx do
      play = play_dir(ctx)
      clock = clock()

      result =
        DeckPlayLoop.run(
          tiny(ctx.type) ++
            [env: :fdn, dir: play, clock: clock, until: clock.() + 12, cycle_dir: ctx.dir]
        )

      assert result.skipped == nil
      assert [%{decks: 5} = a | _] = Enum.filter(result.archetypes, &(&1.decks == 5))
      assert a.attempts >= 1

      champion = Path.join(play, "champion")
      entry = DeckNets.entry(DeckNets.dir(champion), a.id)
      assert entry.value
      assert entry.meta.label == a.label

      # Resumed: the net is kept and routes the archetype's decks.
      before = entry.meta.gen
      clock2 = clock()

      DeckPlayLoop.run(
        tiny(ctx.type) ++
          [env: :fdn, dir: play, clock: clock2, until: clock2.() + 6, cycle_dir: ctx.dir]
      )

      assert DeckNets.entry(DeckNets.dir(champion), a.id).meta.gen >= before
      assert {id, _} = DeckNets.route(DeckNets.load(champion), hd(ctx.decks).cards)
      assert id == a.id
    end

    @tag :slow
    test "a challenger is promoted when the evidence rule is met, and it is recorded", ctx do
      play = play_dir(ctx)
      me = self()
      clock = clock()

      result =
        DeckPlayLoop.run(
          Keyword.delete(tiny(ctx.type), :say) ++
            [
              env: :fdn,
              dir: play,
              clock: clock,
              until: clock.() + 12,
              cycle_dir: ctx.dir,
              test_promote: true,
              hand_games: 24,
              say: &send(me, {:said, 1, &1})
            ]
        )

      assert Enum.any?(said(1), &(&1 =~ "opening hands"))

      a = Enum.find(result.archetypes, &(&1.decks == 5))
      assert a.promotions >= 1 and a.gen == a.promotions
      entry = DeckNets.entry(DeckNets.dir(Path.join(play, "champion")), a.id)
      assert length(entry.meta.promotions) == a.gen
      assert %{what: what, gen: 1} = hd(entry.meta.promotions)
      assert is_binary(what)
    end

    test "a net fitted on fewer features is carried on from positions of all of them" do
      base = Value.load()
      width = length(Value.names())
      # The shipped net may have been fitted on an older, shorter feature list.
      rows = for i <- 1..200, do: {for(j <- 1..width, do: rem(i * j, 7) / 7), rem(i, 2) == 0}
      pack = Value.pack(rows)
      cut = Value.restrict(pack, base)
      assert Value.width(cut) == length(base.names)

      tuned =
        Value.train(cut, model: :mlp, start: base, epochs: 1, rate: 0.0005, validation: cut)
        |> then(&Map.merge(&1, Map.take(base, [:names, :picks, :columns])))

      assert Value.evaluate(tuned, pack).log_loss > 0
    end

    @tag :slow
    test "the field match is paired: the same agent on both sides is no difference", ctx do
      shared = [consider_model: Value.load()]
      bed = %{decks: Enum.take(ctx.decks, 2), field: ctx.field, opp: shared}

      r =
        DeckPlayLoop.field_match(
          %{workers: 2},
          bed,
          shared,
          shared,
          2,
          7
        )

      assert r.mean == 0.5
      assert r.pairs == 2
    end

    @tag :slow
    test "a type with no decks is topped up from focused drafts and gets a net of its own", ctx do
      play = play_dir(ctx)
      champion = Path.join(play, "champion")
      clock = clock()

      # Archetype 2 has no deck on the test bed (`setup_all`).
      result =
        DeckPlayLoop.run(
          Keyword.merge(tiny(ctx.without), min_decks: 3, practice_pods: 4) ++
            [env: :fdn, dir: play, clock: clock, until: clock.() + 10, cycle_dir: ctx.dir]
        )

      assert [%{id: id, decks: decks, practice: line}] = result.archetypes
      assert is_binary(line)
      entry = DeckNets.entry(DeckNets.dir(champion), id)
      assert entry.value
      data = Doppelgang.Practice.load(ctx.dir, id)
      assert data.stats.pods >= 1
      assert decks == length(Doppelgang.Practice.decks(data))
    end

    test "without a champion nothing is done", ctx do
      empty = Path.join(ctx.dir, "empty")
      File.mkdir_p!(empty)

      assert %{skipped: "no play champion yet"} =
               DeckPlayLoop.run(
                 Keyword.delete(tiny(ctx.type), :say) ++ [env: :fdn, dir: empty, until: 10]
               )
    end
  end

  describe "the draft stage's per-deck drafters" do
    @tag :slow
    test "an archetype's drafter params start as the shared drafter's and are tried on its pods",
         ctx do
      draft = Path.join(ctx.dir, "draft")
      champion = Path.join(draft, "champion")
      Drafter.save(Drafter.heuristic(), champion)
      clock = clock()

      result =
        DeckDraftLoop.run(
          env: :fdn,
          dir: draft,
          clock: clock,
          until: clock.() + 14,
          cycle_dir: ctx.dir,
          types: [1],
          practice_pods: 2,
          router_pods: 2,
          batch: 2,
          cap: 2,
          confirm_pairs: 2,
          min_slice: 0,
          workers: 2,
          test_promote: true,
          say: &__MODULE__.quiet/1
        )

      assert result.skipped == nil
      assert [%{id: id, attempts: attempts, promotions: promotions}] = result.archetypes
      assert attempts >= 1 and promotions >= 1

      all = DeckNets.summary(champion)
      assert %{gen: gen, promotions: [%{gen: 1} | _]} = Enum.find(all, &(&1.id == id))
      assert gen >= 1
      # The types that had no turn have the whole set too.
      assert length(all) == map_size(DeckNets.get(DeckNets.load(champion)).ids)
      assert Enum.all?(all, &([:pick, :card_value] -- &1.own == []))
      assert %{deck_nets: %{dir: _}} = Drafter.load(champion)
    end

    @tag :slow
    test "the next cycle carries on with new attempts instead of repeating the last one's", ctx do
      draft = Path.join(ctx.dir, "draft")
      Drafter.save(Drafter.heuristic(), Path.join(draft, "champion"))
      me = self()

      tried =
        for cycle <- 1..2 do
          clock = clock()

          DeckDraftLoop.run(
            env: :fdn,
            dir: draft,
            clock: clock,
            until: clock.() + 14,
            cycle: cycle,
            cycle_dir: ctx.dir,
            types: [1],
            practice_pods: 2,
            router_pods: 2,
            batch: 2,
            cap: 2,
            min_slice: 0,
            workers: 2,
            say: &send(me, {:said, cycle, &1})
          )

          said(cycle)
          |> Enum.filter(&(&1 =~ ": not promoted (params" or &1 =~ ": PROMOTED params"))
          |> Enum.uniq()
        end

      assert [[_ | _] = one, [_ | _] = two] = tried
      assert one -- two == one

      [id] =
        for %{id: id, practice: p} <- DeckNets.summary(Path.join(draft, "champion")), p, do: id

      meta = DeckNets.meta(DeckNets.dir(Path.join(draft, "champion")), id)
      assert meta.last_cycle == 2
      # One attempt a cycle went to practice (whose pods are numbered by it too).
      assert meta.attempt >= length(one) + length(two) + 2
      # A new champion starts with nothing tried against it.
      since = Enum.reverse(one ++ two) |> Enum.take_while(&(not (&1 =~ "PROMOTED")))
      assert map_size(Map.get(meta, :tried, %{})) == length(since)
    end

    test "an archetype whose time was used up by the others keeps its place in the queue", ctx do
      draft = Path.join(ctx.dir, "draft")
      Drafter.save(Drafter.heuristic(), Path.join(draft, "champion"))
      {:ok, ticks} = Agent.start_link(fn -> 0 end)

      # The clock reads 0 while the time is shared out, then far past everyone's slice.
      clock = fn -> Agent.get(ticks, & &1) end
      say = fn text -> if text =~ "per-deck draft:", do: Agent.update(ticks, fn _ -> 1000 end) end

      result =
        DeckDraftLoop.run(
          env: :fdn,
          dir: draft,
          clock: clock,
          until: 100,
          cycle: 1,
          cycle_dir: ctx.dir,
          types: [1],
          practice_pods: 2,
          router_pods: 2,
          min_slice: 0,
          workers: 2,
          say: say
        )

      assert [%{id: id, attempts: 0}] = result.archetypes
      base = DeckNets.dir(Path.join(draft, "champion"))
      refute Map.has_key?(DeckNets.meta(base, id), :last_cycle)
    end

    test "without a draft champion nothing is done", ctx do
      assert %{skipped: "no draft champion yet"} =
               DeckDraftLoop.run(
                 env: :fdn,
                 dir: Path.join(ctx.dir, "none"),
                 until: 10,
                 say: &__MODULE__.quiet/1
               )
    end
  end

  describe "the build stage's per-deck builders" do
    defp build_champion(ctx) do
      champion = Path.join([ctx.dir, "build", "champion"])
      Builder.save(Builder.new([], value: DeckModel.load()), champion)
      champion
    end

    defp pool(deck), do: Enum.map(deck.cards, &Card.get/1)

    test "a pool of an archetype is built with its params, an unclear one with the shared", ctx do
      champion = build_champion(ctx)
      model = ArchetypeModel.load("fdn")
      names = :fdn |> Environment.source() |> Environment.cards() |> Enum.map(& &1.name)
      index = DeckNets.sync(ctx.dir, champion, model, names, 1)
      {i, _} = DeckNets.top(index, hd(ctx.decks).cards)
      id = index.ids[i]
      own = Keyword.put(Builder.new().params, :spells, 21)
      DeckNets.put_entry(DeckNets.dir(champion), id, %{params: own, meta: %{gen: 0}})

      builder = Builder.load(champion)
      assert %{deck_nets: %{dir: _}} = builder
      assert Builder.specialise(builder, pool(hd(ctx.decks))).params[:spells] == 21
      refute Map.has_key?(Builder.specialise(builder, pool(hd(ctx.decks))), :deck_nets)
      assert Builder.specialise(builder, pool(hd(ctx.field))).params[:spells] == 23
      assert Builder.specialise(builder, []).params[:spells] == 23

      # The shared loops load the shared builder alone.
      shared = Builder.load(champion, [], decks: false)
      refute Map.has_key?(shared, :deck_nets)
      assert Builder.specialise(shared, pool(hd(ctx.decks))).params[:spells] == 23

      # Building routes the same way.
      values = Doppelgang.Environment.values(:fdn, Environment.cards(Environment.source(:fdn)))
      assert is_list(Builder.build(builder, pool(hd(ctx.decks)), values))

      assert [%{id: ^id, gen: 0}] = DeckNets.summary(champion)
      assert DeckNets.params_for(DeckNets.load(champion), hd(ctx.decks).cards) == own
      assert DeckNets.params_for(DeckNets.load(champion), hd(ctx.field).cards) == nil
    end

    @tag :slow
    test "an archetype's builder params start as the shared builder's and are tried on its pools",
         ctx do
      build = Path.join(ctx.dir, "build")
      champion = build_champion(ctx)
      me = self()
      clock = clock()

      result =
        DeckBuildLoop.run(
          env: :fdn,
          dir: build,
          clock: clock,
          until: clock.() + 10,
          cycle_dir: ctx.dir,
          types: [1],
          practice_pods: 2,
          router_pods: 2,
          batch: 2,
          cap: 2,
          confirm_pairs: 2,
          min_slice: 0,
          workers: 2,
          test_promote: true,
          say: &send(me, {:said, 1, &1})
        )

      assert result.skipped == nil
      assert [%{id: id, attempts: attempts, promotions: promotions}] = result.archetypes
      assert attempts >= 1 and promotions >= 1
      all = DeckNets.summary(champion)
      assert %{gen: gen, promotions: [%{gen: 1} | _]} = Enum.find(all, &(&1.id == id))
      assert gen >= 1
      # The types that had no turn have the whole set too.
      assert length(all) == map_size(DeckNets.get(DeckNets.load(champion)).ids)
      assert Enum.all?(all, &([:deck_value, :card_value] -- &1.own == []))
      lines = said(1)
      for net <- ["deck_value", "card_value"], do: assert(Enum.any?(lines, &(&1 =~ net)))
      assert %{deck_nets: %{dir: _}} = Builder.load(champion)
    end

    test "without a build champion nothing is done", ctx do
      assert %{skipped: "no build champion yet"} =
               DeckBuildLoop.run(
                 env: :fdn,
                 dir: Path.join(ctx.dir, "none"),
                 until: 10,
                 say: &__MODULE__.quiet/1
               )
    end
  end
end
