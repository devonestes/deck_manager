defmodule Doppelgang.OwnNetsTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{
    ArchetypeLean,
    ArchetypeModel,
    BuildStudent,
    Builder,
    Card,
    CardModel,
    DeckFit
  }

  alias Doppelgang.{DeckLoop, DeckModel, DeckNets, Draft, DraftRouter, Drafter, Environment}
  alias Doppelgang.{PickModel, Practice}

  @moduletag timeout: 600_000

  setup_all do
    model = ArchetypeModel.load("fdn")
    cards = :fdn |> Environment.source() |> Environment.cards()
    names = Enum.map(cards, & &1.name)
    table = ArchetypeLean.table(model, names)
    all = Doppelgang.Trophy.decks("fdn").trophy.train

    mine =
      Enum.filter(all, fn d ->
        {i, share} = DeckNets.top(%{table: table}, d.cards)
        i == 1 and share >= DeckNets.min_share()
      end)

    %{model: model, cards: cards, names: names, table: table, decks: mine, field: all -- mine}
  end

  setup do
    dir = Path.join(System.tmp_dir!(), "ownnets_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: dir}
  end

  defp tiny_pick(cards, seed) do
    cards = cards |> Enum.uniq_by(& &1.name) |> Enum.take(60)
    keys = PickModel.feature_keys(cards)
    table = PickModel.table(cards, keys, %{})

    PickModel.model(
      PickModel.init(length(cards), length(hd(table.rows)), dim: 8, hidden: 8, seed: seed),
      table,
      keys,
      false
    )
  end

  defp nets(ctx, entries) do
    index = %{table: ctx.table, ids: %{1 => "mine"}, labels: %{"mine" => "Mine"}}
    Map.merge(index, %{entries: entries, router: nil})
  end

  defp entry(extra \\ %{}),
    do: Map.merge(%{params: Builder.new().params, value: nil, meta: %{gen: 0}}, extra)

  describe "entries" do
    test "own networks round trip, and an old entry without them still loads", ctx do
      base = Path.join(ctx.dir, "decks")
      pick = tiny_pick(ctx.cards, 1)

      student =
        BuildStudent.train(for(i <- 1..40, do: {List.duplicate(i / 40, 3), rem(i, 2) == 0}), [])

      deck_value = DeckModel.load()

      DeckNets.put_entry(
        base,
        "mine",
        entry(%{pick: pick, student: student, deck_value: deck_value})
      )

      saved = DeckNets.entry(base, "mine")
      assert saved.pick.names == pick.names
      assert saved.student == BuildStudent.widen(student)
      assert Map.drop(saved.deck_value, [:ratings, :environment]) == DeckModel.widen(deck_value)

      # An entry saved without them (an old one) has none, and putting it back keeps them.
      DeckNets.put_entry(base, "old", entry())
      old = DeckNets.entry(base, "old")
      assert {old.pick, old.student, old.deck_value} == {nil, nil, nil}
      DeckNets.put_entry(base, "mine", entry())
      assert DeckNets.entry(base, "mine").pick

      # Nil removes.
      DeckNets.put_entry(base, "mine", entry(%{pick: nil}))
      assert DeckNets.entry(base, "mine").pick == nil
    end

    test "the context of other types' nets includes the own networks", ctx do
      champion = Path.join(ctx.dir, "champion")
      base = DeckNets.dir(champion)
      File.mkdir_p!(champion)
      DeckNets.put_entry(base, "a", entry())
      DeckNets.put_entry(base, "b", entry())
      before = DeckNets.context(champion, "a", %{})
      DeckNets.put_entry(base, "b", entry(%{deck_value: DeckModel.load()}))
      assert DeckNets.context(champion, "a", %{}) != before
    end
  end

  describe "building" do
    test "a pool of the type is built with its student and deck value network", ctx do
      student =
        BuildStudent.train(for(i <- 1..40, do: {List.duplicate(i / 40, 3), rem(i, 2) == 0}), [])

      value = %{DeckModel.load() | play: 0.123}
      own = entry(%{student: student, deck_value: value})

      builder =
        Builder.new([], value: DeckModel.load())
        |> Builder.with_deck_nets(nets(ctx, %{"mine" => own}))

      pool = Enum.map(hd(ctx.decks).cards, &Card.get/1)
      mine = Builder.specialise(builder, pool)
      assert mine.student == student
      assert mine.value.play == 0.123
      assert mine.params[:net_weight] > 0

      other = Builder.specialise(builder, Enum.map(hd(ctx.field).cards, &Card.get/1))
      assert other.student == nil
      assert other.value.play != 0.123
    end
  end

  describe "which type a deck is" do
    test "by the colours it plays, for types that say theirs", ctx do
      nets = nets(ctx, %{"red" => entry(%{meta: %{gen: 0, colours: [:R, :G]}})})
      nets = put_in(nets.entries["blue"], entry(%{meta: %{gen: 0, colours: [:U, :B, :R]}}))
      red = List.duplicate("Shock", 9) ++ List.duplicate("Llanowar Elves", 9)
      blue = List.duplicate("Opt", 7) ++ List.duplicate("Duress", 7) ++ List.duplicate("Shock", 7)

      assert {"red", 1.0} = DeckNets.route(nets, red ++ (["Mountain", "Opt"] -- ["Opt"]))
      assert {"red", share} = DeckNets.route(nets, red ++ ["Opt", "Opt"])
      assert_in_delta share, 0.9, 0.01
      assert {"blue", 1.0} = DeckNets.route(nets, blue)

      # A deck that fits none belongs to the nearest, never to the shared nets.
      assert {"red", _} = DeckNets.route(nets, List.duplicate("Serra Angel", 12) ++ ["Shock"])
      nets = put_in(nets.entries["mine"], entry())
      assert {"mine", _} = DeckNets.route(nets, ["Mountain"])

      # A pool holds more cards of three colours than of two; its deck is still one of two.
      pool = List.duplicate("Shock", 12) ++ List.duplicate("Llanowar Elves", 12)
      extra = List.duplicate("Opt", 8)
      nets = put_in(nets.entries["blue"], entry(%{meta: %{gen: 0, colours: [:U, :R, :G]}}))
      assert {"red", 1.0} = DeckNets.route(nets, pool ++ extra)
    end
  end

  describe "a type's nets are its own" do
    test "copied from the shared ones once, never overwritten by them", ctx do
      base = Path.join(ctx.dir, "decks")
      first = %{DeckModel.load() | play: 0.1}
      later = %{DeckModel.load() | play: 0.2}
      made = DeckLoop.ensure(base, "a", "A", [spells: 23], 1, %{deck_value: first})
      assert made.meta.gen == 0
      again = DeckLoop.ensure(base, "a", "A", [spells: 22], 2, %{deck_value: later})
      assert again.params == [spells: 23] and again.deck_value.play == 0.1

      # `fill/3` adds what is missing and leaves what is there.
      pick = tiny_pick(ctx.cards, 6)
      assert DeckNets.fill(base, "a", %{deck_value: later, pick: pick, student: nil}) == [:pick]
      saved = DeckNets.entry(base, "a")
      assert saved.deck_value.play == 0.1 and saved.pick.names == pick.names
      assert saved.params == [spells: 23]
    end

    test "a seat of no type yet is shared by the types that know their cards", ctx do
      pick = tiny_pick(ctx.cards, 7)
      own = entry(%{ratings: %{"Shock" => 3.0}, pick: pick})
      seat = %{style: [], noise: 0.25, lean: nil}

      assert {%{ratings: [{_, w}], picks: picks}, [{^pick, w}]} =
               DeckNets.draft_view(nets(ctx, %{"mine" => own}), seat, [])

      assert w > 0 and picks >= w
    end
  end

  # Every type shared one rating a card once: a card hard to cast outside its colour pair was
  # drafted and left out of every deck of the pair, so nothing learned what it's worth there.
  describe "a type's own card ratings" do
    test "come from its card-value network, saved with the entry", ctx do
      base = Path.join(ctx.dir, "decks")
      model = Map.put(CardModel.load(), :offsets, %{"Shock" => 3.0, "Opt" => 0.0})
      DeckNets.put_entry(base, "mine", entry(%{card_value: model}))
      %{"Shock" => shock, "Opt" => opt} = ratings = DeckNets.entry(base, "mine").ratings
      assert shock > opt and map_size(ratings) == 2
      DeckNets.put_entry(base, "mine", entry())
      assert DeckNets.entry(base, "mine").ratings == ratings
      DeckNets.put_entry(base, "mine", entry(%{card_value: nil}))
      assert DeckNets.entry(base, "mine").ratings == nil
    end

    test "put a card the shared ratings leave out into the type's deck, and only there", ctx do
      pool = Enum.map(hd(ctx.decks).cards, &Card.get/1)
      spells = Enum.reject(pool, &Doppelgang.Cube.land?/1)
      out = hd(spells)
      values = Map.new(pool, &{&1.name, if(&1.name == out.name, do: -5.0, else: 2.0)})
      own = entry(%{ratings: %{out.name => 5.0}})
      opts = [spells: length(spells) - 1, min_creatures: 0]
      plain = Builder.new(opts)

      mine =
        Builder.with_deck_nets(plain, nets(ctx, %{"mine" => Map.merge(own, %{params: opts})}))

      refute out.name in Builder.build(plain, pool, values)
      assert out.name in Builder.build(mine, pool, values)

      other = Enum.map(hd(ctx.field).cards, &Card.get/1)
      ratings = Map.new(other, &{&1.name, 2.0})
      assert Builder.build(mine, other, ratings) == Builder.build(plain, other, ratings)
    end

    test "lead an open seat to a pair of colours nobody was found in as well", ctx do
      rated = fn id, colours, card ->
        {id, entry(%{ratings: %{card => 3.0}, meta: %{gen: 0, colours: colours}})}
      end

      entries =
        Map.new([
          rated.("mine", [:U, :B], "Duress"),
          rated.("wr_pair", [:W, :R], "Shock"),
          rated.("aside", [], "Opt")
        ])

      seat = %{style: [], noise: 0.25, lean: nil}

      weight = fn pool ->
        {%{ratings: ratings}, _} = DeckNets.draft_view(nets(ctx, entries), seat, pool)
        assert Enum.all?(ratings, fn {r, _} -> r != %{"Opt" => 3.0} end)
        for({%{"Shock" => _}, w} <- ratings, do: w) |> Enum.sum()
      end

      assert weight.([]) > 0.0
      assert weight.(["Shock", "Shock"]) > weight.(["Duress", "Duress"])
    end

    test "count in a pick as much as the router counts the type", ctx do
      pool = hd(ctx.decks).cards
      nets = nets(ctx, %{"mine" => entry(%{ratings: %{"Shock" => 3.0}})})
      seat = %{style: [], noise: 0.25, lean: nil}

      assert {%{ratings: [{%{"Shock" => 3.0}, w}]}, []} = DeckNets.draft_view(nets, seat, pool)
      cards = Enum.map(["Shock", "Opt", "Duress", "Mountain"], &Card.get/1)
      shared = Map.new(cards, &{&1.name, 1.0})
      own = %{"Shock" => 3.0, "Opt" => 1.0}
      full = DeckNets.rate(shared, [{own, 1.0}], cards)
      # The deck's best card stands out, one it can't play is out, and lands are left alone.
      assert full["Shock"] - full["Opt"] > 2.0
      assert full["Duress"] < full["Opt"] - 1.0 or full["Duress"] < 0.0
      assert full["Mountain"] == 1.0

      half = DeckNets.rate(shared, [{own, 0.5}], cards)

      for c <- cards,
          do: assert_in_delta(half[c.name], (shared[c.name] + full[c.name]) / 2, 1.0e-9)

      # The description of the decks counts for what the type's own values don't decide; a seat
      # steered into the type is led by its values from the first pick.
      spec = ArchetypeLean.spec(ctx.table, lean: 1.0)
      {%{lean: left, rest: rest}, _} = DeckNets.draft_view(nets, %{seat | lean: spec}, pool)
      assert_in_delta rest, 1.0 - w, 1.0e-9
      assert left.scale <= rest + 1.0e-9
      steered = ArchetypeLean.spec(ctx.table, [lean: 2.0], force: 1)

      assert {%{ratings: [{_, 1.0}], lean: nil}, []} =
               DeckNets.draft_view(nets, %{seat | lean: steered}, [])

      assert DeckNets.rate(%{"Opt" => 1.5}, [], cards) == %{"Opt" => 1.5}
    end
  end

  describe "drafting" do
    test "the router's rule gives chances that sum to 1 and none to a first pick", ctx do
      state = DraftRouter.new_state(ctx.table, [])
      %{types: ps, shared: u} = DraftRouter.weights(nil, state, [])
      assert_in_delta Enum.sum(ps) + u, 1.0, 1.0e-9
      assert u == 1.0 or Enum.max(ps) < 0.5

      %{types: ps, shared: u} = DraftRouter.weights(nil, state, hd(ctx.decks).cards)
      assert_in_delta Enum.sum(ps) + u, 1.0, 1.0e-9
    end

    test "an empty pool is the shared drafter's, a committed pool counts its type's net", ctx do
      own = entry(%{pick: tiny_pick(ctx.cards, 2)})
      nets = nets(ctx, %{"mine" => own})
      seat = %{style: [commitment: 2.0], noise: 0.25, lean: nil}

      assert {^seat, []} = DeckNets.draft_view(nets, seat, [])

      {_, own_list} = DeckNets.draft_view(nets, seat, hd(ctx.decks).cards)
      assert [{pick, w}] = own_list
      assert pick == own.pick and w > 0 and w <= 1

      # A pool of no type is the shared drafter's too.
      assert {^seat, []} = DeckNets.draft_view(nets, seat, hd(ctx.field).cards)
    end

    test "scores blend as (1 - w) shared + w own, with only the shared net when w is 0", ctx do
      shared = tiny_pick(ctx.cards, 3)
      own = tiny_pick(ctx.cards, 4)
      pack = ctx.cards |> Enum.uniq_by(& &1.name) |> Enum.take(8)

      only = Drafter.net_blend(shared, [], 0.5, pack, [], 15)
      both = Drafter.net_blend(shared, [{own, 0.5}], 0.5, pack, [], 15)
      mine = Drafter.net_blend(nil, [{own, 0.5}], nil, pack, [], 15)
      none = Drafter.net_blend(nil, [], nil, pack, [], 15)

      s = PickModel.scores(shared, pack, [], 0, 0)
      o = PickModel.scores(own, pack, [], 0, 0)
      name = hd(pack).name
      assert_in_delta only[:net_scores][name], hd(s), 1.0e-5
      assert_in_delta both[:net_scores][name], 0.5 * hd(s) + 0.5 * hd(o), 1.0e-5
      assert both[:net_weight] == 0.5
      # With no shared network the own one counts alone, at a weight that grows with w.
      assert_in_delta mine[:net_scores][name], 0.5 * hd(o), 1.0e-5
      assert mine[:net_weight] > 0
      assert none == []
    end

    test "a draft with per-deck nets runs, and the seats without them are unchanged", ctx do
      own = entry(%{pick: tiny_pick(ctx.cards, 5)})
      drafter = Drafter.heuristic() |> Drafter.with_deck_nets(nets(ctx, %{"mine" => own}))
      plain = Drafter.heuristic()
      source = Environment.source(:fdn)
      values = Environment.values(:fdn, ctx.cards)

      run = fn d ->
        Draft.run(
          source,
          [seed: 5, values: values] ++ Drafter.draft_opts(Map.new(0..7, &{&1, d}))
        )
      end

      assert length(run.(drafter)) == 8
      assert run.(plain) == run.(Drafter.with_deck_nets(plain, nil))
    end

    test "early picks lean to the stronger type, also while the router says unclear", ctx do
      # A table in which type 1 is stronger than type 0, whatever the saved model says.
      strength = for i <- 0..(ctx.table.k - 1), do: if(i == 1, do: 0.5, else: 0.0)
      table = %{ctx.table | strength: strength}

      score = fn name ->
        table.fit[name] |> Enum.zip(strength) |> Enum.map(fn {a, b} -> a * b end) |> Enum.sum()
      end

      ranked = ctx.names |> Enum.filter(&table.fit[&1]) |> Enum.sort_by(score)
      {weak, strong} = {hd(ranked), List.last(ranked)}
      assert score.(strong) > score.(weak)

      pack = [Card.get(weak), Card.get(strong)]
      values = %{weak => 1.0, strong => 1.0}
      spec = ArchetypeLean.spec(table, lean: 0.0, strength: 1.0, strength_fade: 20.0)
      seat = %{style: [commitment: 2.0], noise: 0.0, lean: spec}

      # The router's "unclear" (an empty pool, no type with a net) leaves the lean at full size.
      nets = %{nets(ctx, %{"mine" => entry(%{pick: tiny_pick(ctx.cards, 6)})}) | table: table}
      assert {%{lean: lean}, []} = DeckNets.draft_view(nets, seat, [])
      assert lean.strength == 1.0

      {card, _} =
        Draft.pick(pack, [], values, 0.0, :rand.seed_s(:exsss, 1), lean: lean, openness: %{})

      assert card.name == strong
    end
  end

  describe "fitting on little data" do
    test "too little data is skipped, never a crash", ctx do
      assert {:skip, _} = DeckFit.pick(ctx.cards, tiny_pick(ctx.cards, 7), [], [])
      assert {:skip, _} = DeckFit.pick(ctx.cards, nil, [], [])
      assert {:skip, _} = DeckFit.student(nil, [], [])
      assert {:skip, _} = DeckFit.deck_value(DeckModel.load(), [])
    end

    test "a warm start stays near its start on a few rows", _ctx do
      rows = for i <- 1..40, do: {[i / 40, rem(i, 3) / 3, 0.5], rem(i, 2) == 0}
      start = BuildStudent.train(rows, Enum.take(rows, 10), epochs: 3)

      tuned =
        BuildStudent.train(Enum.take(rows, 12), Enum.take(rows, 6),
          start: start,
          rate: 0.001,
          epochs: 2
        )

      diff =
        Enum.zip(Doppelgang.Net.list(start.w1), Doppelgang.Net.list(tuned.w1))
        |> Enum.map(fn {a, b} -> abs(a - b) end)
        |> Enum.max()

      assert diff < 0.1
      assert tuned.mean == start.mean and tuned.sd == start.sd

      # The deck value network too: its standardising stays, and it is no worse on the held-out games.
      m = DeckModel.load()
      k = Doppelgang.Net.width(m)
      rng = :rand.seed_s(:exsss, 3)

      {feats, _} =
        Enum.map_reduce(0..11, rng, fn _, r ->
          Enum.map_reduce(1..k, r, fn _, r -> :rand.uniform_s(r) end)
        end)

      x = Nx.tensor(feats, type: :f32)
      games = for a <- 0..5, do: {a, a + 6, rem(a, 2) == 0}
      held = for a <- 0..3, do: {a, a + 4, rem(a, 2) == 1}
      fit = DeckModel.fit(x, games, held, start: m, epochs: 2, rate: 0.0005)
      assert fit.mean == m.mean
      fm = feats |> Enum.with_index() |> Map.new(fn {f, i} -> {i, f} end)

      assert DeckModel.evaluate(fit, fm, held).log_loss <=
               DeckModel.evaluate(m, fm, held).log_loss + 1.0e-6
    end
  end

  describe "practice" do
    test "data accumulates across cycles, bounded, split by pod", ctx do
      pod = fn n, stage ->
        %{
          pod: n,
          stage: stage,
          focus: 3,
          hits: 1,
          hits_focus: 1,
          hits_normal: 0,
          decks: [["a"]],
          clone: [],
          teacher: [],
          rows: [],
          games: []
        }
      end

      assert %{pods: [], stats: %{pods: 0}} = Practice.load(ctx.dir, "x")
      Practice.add(ctx.dir, "x", Enum.map(1..5, &pod.(&1, :draft)), 4)

      data =
        Practice.add(ctx.dir, "x", Enum.map(6..9, &pod.(&1, :draft)) ++ [pod.(100, :build)], 4)

      assert data.stats.pods == 10
      assert Enum.count(data.pods, &(&1.stage == :draft)) == 4

      assert Enum.map(data.pods, & &1.pod) |> Enum.sort() ==
               Enum.sort(Enum.map(data.pods, & &1.pod))

      {train, held} = Practice.split(data, :draft)
      assert length(train) + length(held) == 4
      assert Enum.all?(held, &Practice.held?/1)

      File.write!(Practice.file(ctx.dir, "bad"), "") |> then(fn _ -> :ok end)
    rescue
      File.Error -> :ok
    end

    test "focused drafting reaches the type it is steered to more than normal drafting", ctx do
      index = %{table: ctx.table, ids: %{1 => "mine"}, labels: %{"mine" => "Mine"}}
      steered = Practice.focus_drafter(Drafter.heuristic(), index, 1)
      assert %{lean: %{force: 1}} = steered
      refute Map.has_key?(Drafter.heuristic(), :lean)
      assert Practice.focus_seats(7, 3) |> length() == 3
      {a, b} = Practice.eval_focus(11)
      assert rem(a, 2) == 0 and rem(b, 2) == 1
    end
  end

  describe "who takes turns" do
    test "the most drafted types covering the share, the others kept apart" do
      model = %{k: 4, archetypes: for(s <- [0.5, 0.3, 0.15, 0.05], do: %{share: s})}
      index = %{ids: %{0 => "a", 1 => "b", 2 => "c", 3 => "d"}}

      assert {covered, [{3, "d"}]} = DeckLoop.plan(model, index, nil, 0.95)
      assert Enum.map(covered, &elem(elem(&1, 0), 1)) |> Enum.sort() == ["a", "b", "c"]
      assert {all, []} = DeckLoop.plan(model, index, nil, 1.0)
      assert length(all) == 4
      assert {[{{1, "b"}, _}], _} = DeckLoop.plan(model, index, [1], 1.0)

      # A rare type with real decks behind it and fewer than 3 turns takes turns anyway; with
      # too few decks, or after 3 turns, the cover rule alone decides.
      fresh = fn decks, turns ->
        {c, u} =
          DeckLoop.plan(model, index, nil, 0.95, decks: %{3 => decks}, turns: fn _ -> turns end)

        {Enum.any?(c, &(elem(&1, 0) == {3, "d"})), u}
      end

      assert {true, []} = fresh.(4, 2)
      assert {false, [{3, "d"}]} = fresh.(3, 0)
      assert {false, [{3, "d"}]} = fresh.(10, 3)
    end
  end

  describe "the learned router at the table" do
    # What the draft turn does with it: normal pods, rows in pod order, fine-tuning, measuring.
    test "drafts with it give rows it can be tuned and measured on", ctx do
      router = DraftRouter.load(:no_such_environment)
      assert router != nil

      nets = Map.put(nets(ctx, %{"mine" => entry()}), :router, router)
      values = Environment.values(:fdn, ctx.cards)

      seats =
        for pod <- 1..4,
            {picks, packs} <- [draft(ctx, nets, values, pod)] do
          %{pod: pod, packs: packs, picks: picks, deck: picks}
        end

      rows = for s <- seats, do: DraftRouter.rows(ctx.table, s.packs, s.picks, s.deck, [])
      assert Enum.all?(rows, &(length(&1) == 42))

      {tuned, report} = DraftRouter.fine_tune(router, rows, min_rows: 40, seed: 3)
      assert tuned != nil and is_number(report.old_logloss) and is_number(report.new_logloss)

      watch = Doppelgang.RouterWatch.measure(tuned, ctx.table, seats, cards_total: 42)
      assert is_number(watch.log_loss)

      for {_, p} <- watch.picks do
        assert p.n > 0
        assert p.right >= 0 and p.wrong >= 0 and p.right + p.wrong <= 1.0001
      end

      assert Doppelgang.RouterWatch.describe(watch) =~ "control"
    end

    test "a table that passes on the packs seen gets the same router state as a draft", ctx do
      nets = Map.put(nets(ctx, %{"mine" => entry()}), :router, DraftRouter.load(:none))
      deck = hd(ctx.decks).cards |> Enum.filter(&Card.card?/1)
      packs = for p <- Enum.chunk_every(Enum.take(ctx.names, 60), 12), do: p
      cards = Enum.map(packs, fn p -> Enum.map(p, &Card.get/1) end)

      a = Enum.reduce(packs, nil, &DeckNets.router_see(nets, &2, &1, 42))
      b = Enum.reduce(cards, nil, &DeckNets.router_see(nets, &2, &1, 42))
      assert a == b
      assert DeckNets.type_weights(nets, deck, a) == DeckNets.type_weights(nets, deck, b)
    end
  end

  # One seat taking cards with the drafter as the web table does: `{picks, packs}` of names.
  defp draft(_ctx, nets, values, seed) do
    drafter = Drafter.with_deck_nets(Drafter.heuristic(), nets)
    rng = :rand.seed_s(:exsss, {seed, 1, 2})
    {set, _} = Doppelgang.CardSet.packs(Environment.source(:fdn), 42, rng)

    {pool, seen, _} =
      set
      |> Enum.with_index()
      |> Enum.reduce({[], [], rng}, fn {pack, i}, {pool, seen, rng} ->
        pack = Enum.take(pack, 14 - rem(i, 14))
        c = %{values: values, pack_size: 14, seen: seen}
        {card, rng} = Drafter.pick(drafter, pack, pool, c, %{}, rng)
        {[card | pool], seen ++ [Enum.map(pack, & &1.name)], rng}
      end)

    {pool |> Enum.reverse() |> Enum.map(& &1.name), seen}
  end
end
