defmodule Doppelgang.CardNetTest do
  @moduledoc "The networks before the game read every card by itself (`Doppelgang.CardNet`, `Doppelgang.CardRows`)."
  use ExUnit.Case, async: true

  alias Doppelgang.{
    BuildStudent,
    Card,
    CardModel,
    CardNet,
    CardRows,
    DeckChoice,
    DeckFit,
    DeckModel,
    DraftLoop,
    DraftRouter,
    Environment,
    HandModel,
    ManaFit,
    Native,
    Net,
    Objects,
    PickModel,
    PickTiming,
    TimingLoop,
    Traits
  }

  alias Doppelgang.Native.Plain

  # A part that has something to say of everything.
  defp speaking(net, seed \\ 1) do
    part = CardNet.fresh(seed)
    h = div(byte_size(part.w2), 4)

    w2 =
      for i <- 1..h,
          into: <<>>,
          do: <<(:erlang.phash2({seed, i}, 2001) - 1000) / 1000::float-32-native>>

    Map.put(net, :cards, %{part | w2: w2})
  end

  # Two cards all that was read until now is the same of, and another in every way.
  setup_all do
    cards = :trk |> Environment.source() |> Environment.cards() |> Enum.reject(&Card.land?/1)

    # (Auras that give haste or menace besides.)
    [a, b] = Enum.map(["Giant Spectacle", "Swashbuckling"], &Card.get/1)
    others = Enum.reject(cards, &(&1.name in [a.name, b.name]))
    lands = List.duplicate("Forest", 17)
    deck = fn name -> [name | others |> Enum.take(22) |> Enum.map(& &1.name)] ++ lands end
    %{a: a, b: b, others: others, deck: deck, pack: Enum.slice(others, 30, 6)}
  end

  test "there are cards the traits don't tell apart, and their rows do", c do
    assert Traits.vector(c.a) == Traits.vector(c.b)
    assert Objects.card(c.a) != Objects.card(c.b)
  end

  # What each network says of something with one of the two cards in it: `fn net, card -> numbers end`, and the network.
  defp asked(c) do
    pool = Enum.map(Enum.take(c.others, 20), & &1.name)
    names = Enum.map(c.pack, & &1.name)
    earlier = fn card -> [[card.name | names]] end
    cards = [c.a, c.b | c.pack ++ Enum.take(c.others, 20)]
    keys = PickModel.feature_keys(cards)
    table = PickModel.table(cards, keys, %{})

    pick =
      length(cards)
      |> PickModel.init(length(hd(table.rows)), dim: 4, hidden: 4)
      |> PickModel.model(table, keys, false)

    type = fn colours -> %{colours: colours, worth: nil, ratings: %{}, strength: 0.1} end

    table = %{
      k: 2,
      prior: [0.5, 0.5],
      fit: %{},
      lift: Map.new(cards, &{&1.name, [0.1, -0.1]}),
      types: [type.([:W, :U]), type.([:B, :R])]
    }

    state = fn card ->
      table |> DraftRouter.new_state() |> DraftRouter.see([card.name | names])
    end

    router = DraftRouter.load(:trk)
    width = DraftRouter.type_features() + DraftRouter.global_features()

    hand = fn card ->
      HandModel.deck(c.deck.(card.name), against: c.deck.(c.a.name), their_mulligans: 1)
    end

    %{
      pick:
        {pick,
         fn net, card ->
           PickModel.scores(net, [card | c.pack], Enum.take(c.others, 1), 0, 1, earlier.(card))
         end},
      pick_by_what_was_taken:
        {pick, fn net, card -> PickModel.scores(net, c.pack, [card], 0, 1, earlier.(c.a)) end},
      pick_by_what_was_seen:
        {pick,
         fn net, card ->
           PickModel.scores(net, c.pack, Enum.take(c.others, 1), 0, 1, earlier.(card))
         end},
      timing:
        {PickTiming.new(),
         fn net, card ->
           pack = [card | c.pack]
           rows = PickTiming.rows(pack, [], %{}, [], 15)
           PickTiming.added([{net, 1.0}], rows, fn -> CardRows.sight([], [], pack, 15) end)
         end},
      student:
        {BuildStudent.fresh(),
         fn net, card ->
           net
           |> BuildStudent.bonus([card | Enum.take(c.others, 20)], %{}, 1.0)
           |> Map.values()
           |> Enum.sort()
         end},
      student_by_the_pool:
        {BuildStudent.fresh(),
         fn net, card ->
           [BuildStudent.bonus(net, [card | Enum.take(c.others, 20)], %{}, 1.0)[hd(pool)]]
         end},
      judge:
        {DeckModel.widen(DeckModel.load()),
         fn net, card -> [DeckModel.strength(net, c.deck.(card.name))] end},
      hand:
        {c.hands,
         fn net, card ->
           HandModel.values(net, hand.(c.a), [{[card.name, "Forest"], []}], true)
         end},
      hand_by_its_deck:
        {c.hands,
         fn net, card -> HandModel.values(net, hand.(card), [{["Forest"], []}], true) end},
      hand_by_what_goes_back:
        {c.hands,
         fn net, card -> HandModel.values(net, hand.(c.a), [{["Forest"], [card.name]}], true) end},
      worth:
        {CardModel.widen(
           CardModel.load(Path.join(:code.priv_dir(:doppelgang), "card_model.etf"))
         ), fn net, card -> net |> CardModel.predict([card]) |> Nx.to_flat_list() end},
      mana:
        {ManaFit.new(),
         fn net, card -> [ManaFit.value(net, c.deck.(card.name), shuffles: 20)] end},
      router:
        {router,
         fn net, card ->
           %{types: types, unclear: u} = DraftRouter.probabilities(net, state.(card), [card.name])
           [u | types]
         end},
      choice:
        {%{
           mean: List.duplicate(0.0, width),
           sd: List.duplicate(1.0, width),
           a: [List.duplicate(0.1, width)],
           b: [0.0],
           w: [0.2],
           l: List.duplicate(0.01, width),
           c: 0.0
         },
         fn net, card ->
           state = state.(card)
           {per_type, global} = DraftRouter.features(state, [card.name])
           DeckChoice.says(net, per_type, global, DraftRouter.seen(state, [card.name]))
         end}
    }
  end

  defp hands(_),
    do: %{
      hands:
        HandModel.widen(HandModel.load(Path.join(:code.priv_dir(:doppelgang), "hand_model.etf")))
    }

  describe "every network" do
    setup :hands

    test "says what it said before its part has learned, and tells two cards apart once it has",
         c do
      for {what, {net, ask}} <- asked(c) do
        plain = ask.(net, c.a)
        silent = Map.put(net, :cards, CardNet.fresh())
        assert CardNet.on?(silent) and not CardNet.on?(net)

        for {x, y} <- Enum.zip(plain, ask.(silent, c.a)),
            do: assert_in_delta(x, y, 1.0e-6, "#{what}")

        # (Lists, sums and shares by what the cards are to the traits are the same.)
        for {x, y} <- Enum.zip(plain, ask.(net, c.b)),
            do: assert_in_delta(x, y, 1.0e-4, "#{what}")

        net = speaking(net)
        assert ask.(net, c.a) != ask.(net, c.b), "#{what} doesn't tell them apart"
      end
    end
  end

  test "two pools with the same totals and other cards differ", c do
    {x, y} = {hd(c.others).name, Enum.at(c.others, 1).name}
    net = speaking(%{})
    of = fn pool -> hd(CardNet.says(net, CardRows.pool(pool, [x], CardRows.about(nil)))) end
    assert Traits.total([c.a, c.a]) == Traits.total([c.a, c.b])
    assert of.([x, y, c.a.name, c.a.name]) != of.([x, y, c.a.name, c.b.name])
    assert of.([x, y, c.a.name, c.b.name]) == of.([c.b.name, y, c.a.name, x])
  end

  test "a seat knows how often it saw a card, whether it came back and what is gone from its pack",
       c do
    first = c.others |> Enum.take(14) |> Enum.map(& &1.name)
    other = fn k -> c.others |> Enum.slice(20 + 7 * k, 14 - k) |> Enum.map(& &1.name) end
    packs = [first | Enum.map(1..7, other)]
    back = Enum.drop(first, 8)
    pool = Enum.map(packs, &hd/1)
    sight = CardRows.sight(packs, pool, back, 14)

    assert %{back: 1, gone: 0, times: 1} = sight.met[List.last(first)]
    assert %{back: 0, gone: 1, taken: 1} = sight.met[hd(first)]
    assert %{back: 0, gone: 0} = sight.met[List.last(other.(3))]

    # The same seat had it taken another card, or seen its pack earlier, is another one.
    net = speaking(%{})
    about = CardRows.about(:trk)
    says = fn sight -> CardNet.says(net, CardRows.pick(sight, about)) end
    was = says.(sight)
    assert length(was) == length(back)
    assert was != says.(CardRows.sight(packs, [Enum.at(first, 1) | tl(pool)], back, 14))
    [p1, p2 | rest] = packs
    assert was != says.(CardRows.sight([p2, p1 | rest], pool, back, 14))
    assert was == says.(CardRows.sight(packs, pool, back, 14))
    rated = CardRows.about(:trk, %{hd(back) => 3.0, List.last(back) => 1.0})
    assert was != CardNet.says(net, CardRows.pick(sight, rated))
  end

  test "C and Elixir say the same", c do
    names = Enum.map(c.pack, & &1.name)

    examples =
      [names] |> CardRows.sight(["Forest"], names, 15) |> CardRows.pick(CardRows.about(nil))

    net = speaking(%{})
    said = CardNet.says(net, examples)
    {shared, own} = examples
    blobs = shared ++ Enum.concat(own)
    n = length(shared)

    refs =
      for i <- 0..(length(own) - 1),
          j <- Enum.to_list(0..(n - 1)) ++ [n + i],
          into: <<>>,
          do: <<j::32-native>>

    cards = blobs |> Objects.cards_in() |> Map.to_list()
    p = net.cards
    groups = length(CardRows.groups())

    shape =
      {div(byte_size(p.w2), 4), Objects.width(), div(byte_size(p.bias), 4), groups,
       CardRows.most()}

    scales = Net.floats(CardRows.scales())
    weights = {p.embed, p.bias, p.w1, p.b1, p.w2, p.b2, scales}
    plain = Net.list(Plain.cards_says(blobs, refs, n + 1, cards, shape, weights))
    for {x, y} <- Enum.zip(said, plain), do: assert_in_delta(x, y, 1.0e-3)
  end

  describe "learning" do
    setup c do
      # Which of the two cards there is decides everything.
      %{one: fn i -> if rem(:erlang.phash2(i), 2) == 0, do: c.a.name, else: c.b.name end}
    end

    defp learned(cases, loss, opts \\ []) do
      {held, taught} =
        cases |> Enum.with_index() |> Enum.split_with(fn {_, i} -> rem(i, 5) == 0 end)

      strip = fn rows -> Enum.map(rows, &elem(&1, 0)) end

      {net, {before, now}} =
        CardNet.fit(%{}, strip.(taught), strip.(held), loss, [epochs: 30] ++ opts)

      assert CardNet.on?(net)
      {net, before, now}
    end

    test "a chance, one that is taken, one that beats the other and a number", c do
      about = CardRows.about(nil)
      some = fn i -> c.others |> Enum.slice(rem(i * 7, 60), 5) |> Enum.map(& &1.name) end
      good? = &if(&1 == c.a.name, do: 1.0, else: 0.0)
      alone = fn i -> CardRows.pool([c.one.(i) | some.(i)], [c.one.(i)], about) end
      cases = for i <- 1..200, do: {alone.(i), [0.0], [good?.(c.one.(i))], 1.0}
      {_, before, now} = learned(cases, :chance)
      assert before > 0.6 and now < 0.2

      taken =
        for i <- 1..200 do
          order = if rem(i, 2) == 0, do: [c.a.name, c.b.name], else: [c.b.name, c.a.name]
          {CardRows.pool(some.(i), order, about), [0.0, 0.0], Enum.map(order, good?), 1.0}
        end

      {_, before, now} = learned(taken, :taken)
      assert before > 0.6 and now < 0.2

      beats =
        for i <- 1..200 do
          order = if rem(i, 2) == 0, do: [c.a.name, c.b.name], else: [c.b.name, c.a.name]
          decks = for n <- order, do: [CardRows.deck([n | some.(i)], about)]
          {{[], decks}, [0.0, 0.0], Enum.map(order, good?), 1.0}
        end

      {_, before, now} = learned(beats, :beats)
      assert before > 0.6 and now < 0.2

      squares = for i <- 1..200, do: {alone.(i), [0.0], [2.0 * good?.(c.one.(i)) - 1.0], 1.0}
      {_, before, now} = learned(squares, :square)
      assert before > 0.9 and now < 0.2
    end

    test "nothing is taken over that doesn't hold", c do
      about = CardRows.about(nil)

      cases = fn from ->
        for i <- from..(from + 90) do
          names = c.others |> Enum.slice(rem(i * 7, 90), 6) |> Enum.map(& &1.name)
          luck = rem(:erlang.phash2({i, :luck}), 2) * 1.0
          {CardRows.pool(names, [hd(names)], about), [0.0], [luck], 1.0}
        end
      end

      {net, info} = CardNet.fit(%{}, cases.(1), cases.(1000), :chance, margin: 0.03)
      assert info == nil and not CardNet.on?(net)
    end

    test "a builder that begins from nothing learns from pools, and says nothing before", c do
      raw = BuildStudent.raw()
      pool = fn i -> [Card.get(c.one.(i)) | Enum.slice(c.others, rem(i * 3, 80), 12)] end

      # (Of the others every second one, by chance.)
      in? = fn name, i ->
        name == c.a.name or (name != c.b.name and rem(:erlang.phash2({name, i}), 2) == 0)
      end

      pools =
        for i <- 1..60 do
          names = Enum.map(pool.(i), & &1.name)

          %{
            pool: names,
            asked: names,
            rows: Enum.map(names, fn _ -> [] end),
            in: Enum.map(names, &in?.(&1, i)),
            seed: i
          }
        end

      assert raw |> BuildStudent.bonus(pool.(1), %{}, 1.0) |> Map.values() |> Enum.uniq() == [0.0]
      {held, taught} = Enum.split(pools, 12)
      assert {:ok, now, info} = DeckFit.student(raw, [], [], pools: {taught, held})
      assert info.after < info.before
      bonus = BuildStudent.bonus(now, [c.a, c.b | Enum.take(c.others, 10)], %{}, 1.0)
      assert bonus[c.a.name] > bonus[c.b.name]
    end

    test "a refit of the rest keeps what the part knows" do
      start = speaking(BuildStudent.fresh())
      width = length(BuildStudent.names())
      rows = for i <- 1..400, do: {List.duplicate(rem(i, 2) / 1, width), rem(i, 2) == 0, i}
      assert {:ok, now, _} = DeckFit.student(start, Enum.take(rows, 300), Enum.drop(rows, 300))
      assert now.w1 != start.w1 and now.cards == start.cards

      hands =
        for i <- 1..400, do: {List.duplicate(rem(i, 2) / 1, length(HandModel.names())), rem(i, 2)}

      start = %{kind: :hand, nets: [Doppelgang.Widen.fresh(HandModel.names(), 8)]} |> speaking()
      assert {:ok, now, _} = DeckFit.hands(start, Enum.take(hands, 300), Enum.drop(hands, 300))
      assert now.nets != start.nets and now.cards == start.cards
    end

    test "picks teach their timing from what drafts keep, saved ones too", c do
      pack_size = 8

      packs = fn d ->
        for i <- 0..7, do: [c.a, c.b] ++ Enum.slice(c.others, d + i * 5, 6 - min(i, 5))
      end

      draft = fn d, saved? ->
        # Good drafts take the one card, bad ones the other.
        good? = rem(d, 2) == 0
        packs = packs.(d)
        chosen = if good?, do: c.a, else: c.b
        base = %{picks: List.duplicate(chosen, 8), packs: packs}
        rows = DraftLoop.pick_rows(%{pack_size: pack_size}, base)

        picks =
          for pack <- packs do
            inputs = List.duplicate(List.duplicate(0.0, length(PickTiming.names())), length(pack))

            PickTiming.pack(%{
              rows: inputs,
              base: Enum.map(pack, fn _ -> 0.0 end),
              label: if(good?, do: 0, else: 1)
            })
          end

        picks =
          if saved?,
            do: for({p, i} <- Enum.with_index(picks), rem(i + 1, 3) == 0, do: p),
            else: picks

        %{id: "x", pod: d, seat: 1, rate: if(good?, do: 0.9, else: 0.1), rows: rows, picks: picks}
      end

      for saved? <- [false, true] do
        drafts = for d <- 1..50, do: draft.(d, saved?)
        %{"x" => net} = TimingLoop.learn(%{"x" => PickTiming.raw()}, drafts, 1)
        assert CardNet.on?(net), "saved: #{saved?}"
        pack = hd(packs.(3))
        look = fn -> CardRows.sight([], [], pack, pack_size) end
        [a, b | _] = PickTiming.added([{net, 1.0}], List.duplicate([], length(pack)), look)
        assert a > b
      end
    end

    test "a part begun by all types is carried on, and what a type knew stays if a turn has nothing better",
         c do
      about = CardRows.about(nil)
      alone = fn i -> CardRows.pool([c.one.(i)], [c.one.(i)], about) end
      good? = &if(&1 == c.a.name, do: 1.0, else: 0.0)

      rows =
        for i <- 1..120, do: %{see: fn -> alone.(i) end, target: [good?.(c.one.(i))], weight: 1.0}

      {held, taught} = Enum.split(rows, 24)
      base = fn net, rows -> Enum.map(rows, fn _ -> [net[:off] || 0.0] end) end
      {net, {_, now}} = CardNet.learn(%{}, %{}, {taught, held}, base, :chance, epochs: 30)
      assert now < 0.3
      assert CardNet.begun(%{}, net) == %{cards: net.cards}
      # The rest of it got much worse: it goes back.
      {after_, _} =
        CardNet.learn(net, Map.put(net, :off, 40.0), {taught, held}, base, :chance, epochs: 1)

      assert after_[:off] == nil
      assert hd(CardNet.says(after_, CardRows.pool([c.a.name], [c.a.name], about))) > 0
    end
  end

  @tag :tmp_dir
  test "files have the part, smaller, and it says the same", %{tmp_dir: dir} = c do
    examples = CardRows.pool([c.a.name], [c.a.name], CardRows.about(nil))
    cases = for i <- 1..100, do: {examples, [0.0], [rem(i, 5) / 5], 1.0}
    {net, _} = CardNet.fit(%{}, Enum.take(cases, 70), Enum.drop(cases, 70), :chance)
    part = net.cards
    file = &Path.join(dir, &1)

    timing = Map.put(PickTiming.new(), :cards, part)
    PickTiming.save(timing, file.("timing.etf"))
    assert PickTiming.load(file.("timing.etf")).cards == part

    judge = Map.put(DeckModel.load(), :cards, part)
    DeckModel.save(judge, file.("judge.etf"))
    assert DeckModel.load(file.("judge.etf")).cards == part

    worths = Map.put(CardModel.load(), :cards, part)
    CardModel.save(worths, file.("worths.etf"))
    assert CardModel.load(file.("worths.etf")).cards == part

    router = Map.put(DraftRouter.load(:trk), :cards, part)
    DraftRouter.save(router, Path.join([dir, "router.etf"]))
    DeckChoice.save(Map.put(DeckChoice.raw(), :cards, part), dir)
    assert DeckChoice.load(dir).cards == part
    assert Doppelgang.DeckNets.router(Path.join(dir, "decks")).cards == part

    small = Net.slim(part) |> :erlang.term_to_binary([:compressed]) |> byte_size()
    assert small < 400_000
    assert Native.native?()
  end
end
