defmodule Doppelgang.DeckNetsTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{ArchetypeLean, ArchetypeModel, Champion, DeckNets, Drafter, Environment}
  alias Doppelgang.{PlayModel, Trophy, Value}
  alias Doppelgang.Progress.Identity

  @moduletag timeout: 900_000

  # Foundations has a saved archetype set and real decks, so the nets can be tried on them.
  setup_all do
    model = ArchetypeModel.load("fdn")
    names = :fdn |> Environment.source() |> Environment.cards() |> Enum.map(& &1.name)
    table = ArchetypeLean.table(model, names)
    bed = Trophy.decks("fdn")

    by_archetype =
      (bed.trophy.train ++ bed.trophy.eval)
      |> Enum.group_by(fn d ->
        {i, share} = DeckNets.top(%{table: table}, d.cards)
        if share >= DeckNets.min_share(), do: i
      end)

    %{model: model, names: names, table: table, by_archetype: by_archetype}
  end

  setup do
    dir = Path.join(System.tmp_dir!(), "decknets_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: dir, champion: Path.join(dir, "champion")}
  end

  defp synced(ctx, cycle \\ 1) do
    DeckNets.sync(ctx.dir, ctx.champion, ctx.model, ctx.names, cycle)
  end

  defp entry(params), do: %{params: params, value: nil, meta: %{gen: 0, promotions: []}}

  describe "routing" do
    test "a deck goes to its archetype's net, a deck no archetype claims to the shared one",
         ctx do
      index = synced(ctx)
      base = DeckNets.dir(ctx.champion)
      [deck | _] = ctx.by_archetype[1]
      {1, _} = DeckNets.top(index, deck.cards)
      id = index.ids[1]

      assert DeckNets.load(ctx.champion)
      # No entry yet: nothing routes.
      assert DeckNets.route(DeckNets.load(ctx.champion), deck.cards) == nil
      assert DeckNets.play_options(DeckNets.load(ctx.champion), deck.cards) == []

      DeckNets.put_entry(base, id, entry(block_at: 99, perturb: 0.15))
      nets = DeckNets.load(ctx.champion)
      assert {^id, share} = DeckNets.route(nets, deck.cards)
      assert share >= DeckNets.min_share()
      opts = DeckNets.play_options(nets, deck.cards)
      assert opts[:block_at] == 99
      # Exploration is not part of a net's options.
      refute Keyword.has_key?(opts, :perturb)

      # A deck of another archetype has no net; nor has a deck of no cards at all.
      [other | _] = ctx.by_archetype[10]
      assert DeckNets.route(nets, other.cards) == nil
      assert DeckNets.play_options(nets, other.cards) == []
      assert DeckNets.play_options(nets, []) == []
    end

    test "the play agent's options take the routed net's over the shared champion's", ctx do
      index = synced(ctx)
      base = DeckNets.dir(ctx.champion)
      [deck | _] = ctx.by_archetype[1]
      shared = Value.load()
      mine = Map.put(shared, :marker, :mine)
      DeckNets.put_entry(base, index.ids[1], %{entry(block_at: 33) | value: mine})
      nets = DeckNets.load(ctx.champion)

      routed =
        PlayModel.apply_to(
          deck: deck.cards,
          deck_nets: nets,
          consider_model: shared,
          block_at: 12
        )

      assert routed[:block_at] == 33
      assert routed[:consider_model].marker == :mine

      [other | _] = ctx.by_archetype[10]

      same =
        PlayModel.apply_to(
          deck: other.cards,
          deck_nets: nets,
          consider_model: shared,
          block_at: 12
        )

      assert same[:block_at] == 12
      refute Map.has_key?(same[:consider_model], :marker)

      # Without a deck, or without nets, the options are as given.
      assert PlayModel.apply_to(deck_nets: nets, block_at: 12) == [deck_nets: nets, block_at: 12]
    end

    test "a champion folder's opts and drafter carry the per-deck nets", ctx do
      synced(ctx)
      File.write!(Path.join(ctx.champion, "params.etf"), :erlang.term_to_binary(perturb: 0.15))
      Value.save(Value.load(), Path.join(ctx.champion, "value.etf"))
      Drafter.save(Drafter.heuristic(), ctx.champion)

      assert Keyword.has_key?(Champion.opts("fdn", ctx.champion), :deck_nets)
      refute Keyword.has_key?(Champion.opts("fdn", ctx.champion, decks: false), :deck_nets)
      assert Map.has_key?(Drafter.load(ctx.champion), :deck_nets)
      refute Map.has_key?(Drafter.load(ctx.champion, decks: false), :deck_nets)

      assert Drafter.with_deck_nets(Drafter.load(ctx.champion), nil) |> Map.has_key?(:deck_nets) ==
               false
    end

    test "a pool's style moves towards its archetype's as the pool commits", ctx do
      index = synced(ctx)
      base = DeckNets.dir(ctx.champion)
      id = index.ids[1]
      DeckNets.put_entry(base, id, entry(commitment: 6.0, signals: 3.0, noise: 1.0))
      nets = DeckNets.load(ctx.champion)
      seat = %{style: [commitment: 2.0, signals: 0.4, overlap: 0.3], noise: 0.25, lean: nil}

      # An empty pool leans nowhere.
      assert DeckNets.draft_style(nets, seat, []) == seat

      pool = hd(ctx.by_archetype[1]).cards |> Enum.take(23)
      moved = DeckNets.draft_style(nets, seat, pool)
      assert moved.style[:commitment] > 2.0 and moved.style[:commitment] <= 6.0
      assert moved.style[:signals] > 0.4
      # Options the archetype's params do not set stay as they were.
      assert moved.style[:overlap] == 0.3
      assert moved.noise > 0.25

      # A smaller pool is less committed: it moves less.
      {_, share_small} = DeckNets.top(index, Enum.take(pool, 4))
      {_, share_big} = DeckNets.top(index, pool)
      assert share_big >= share_small
      few = DeckNets.draft_style(nets, seat, Enum.take(pool, 4))
      assert few.style[:commitment] <= moved.style[:commitment]
    end
  end

  describe "identity" do
    @tag :slow
    test "a split archetype starts from its parent's net, a vanished one keeps its folder", ctx do
      cores = Identity.core_cards(ctx.model, ctx.names)

      # Two that are as good as nothing alike, so that a deck of both is half of either.
      {one, other} =
        for(
          a <- cores,
          b <- cores,
          a.index < b.index,
          MapSet.size(b.core) == MapSet.size(a.core),
          do: {a, b}
        )
        |> Enum.min_by(fn {a, b} -> MapSet.size(MapSet.intersection(a.core, b.core)) end)

      parent = "X parent"
      pid = DeckNets.id(parent)
      gone = DeckNets.id("Z gone")
      base = DeckNets.dir(ctx.champion)

      registry = %{
        entries: [
          %{
            label: parent,
            name: parent,
            pair: nil,
            core: MapSet.union(one.core, other.core),
            uid: nil,
            first: 0,
            last: 0
          },
          %{
            label: "Z gone",
            name: "Z gone",
            pair: nil,
            core: MapSet.new(["no such card"]),
            uid: nil,
            first: 0,
            last: 0
          }
        ],
        last_cycle: 0
      }

      File.mkdir_p!(Path.join(ctx.dir, "decknets"))

      File.write!(
        Path.join([ctx.dir, "decknets", "registry.etf"]),
        :erlang.term_to_binary(%{
          registry: registry,
          model_hash: nil,
          labels: %{},
          events: [],
          cycle: 0
        })
      )

      DeckNets.put_entry(base, pid, %{entry(block_at: 41) | meta: %{gen: 3, promotions: [:p]}})
      DeckNets.put_entry(base, gone, entry(block_at: 5))

      index = synced(ctx, 1)

      assert {{:split, ^parent}, split_label} =
               Enum.find(index.events, &match?({{:split, ^parent}, _}, &1))

      child = DeckNets.id(split_label)
      copied = DeckNets.entry(base, child)
      assert copied.params[:block_at] == 41
      assert copied.meta.parent == pid
      # The parent is untouched and the vanished archetype's folder is kept.
      assert DeckNets.entry(base, pid).meta.gen == 3
      assert DeckNets.entry(base, gone)
      assert {:gone, "Z gone"} in index.events

      # The index maps the cycle's archetype indices to the stable ids.
      assert Enum.sort([index.ids[one.index], index.ids[other.index]]) == Enum.sort([pid, child])

      # The same model again (a resumed run) matches nothing twice: same ids, same events.
      again = synced(ctx, 1)
      assert again.ids == index.ids
      assert again.events == index.events

      # An existing net is not overwritten by a repeated sync.
      assert DeckNets.entry(base, child).params[:block_at] == 41
    end
  end

  describe "allocation" do
    test "turns go to the archetypes that have waited longest, each with a useful slice" do
      items = [a: 10.0, b: 5.0, c: 1.0]
      first = fn _ -> 1 end
      assert {[a: a, b: b], [:c]} = DeckNets.turns(items, 200, 90, first)
      assert a > b and b >= 90
      assert_in_delta a + b, 200, 0.001

      waited = &%{a: 1, b: 1, c: 2}[&1]
      assert {[c: c, a: _], [:b]} = DeckNets.turns(items, 200, 90, waited)
      assert c >= 90

      assert {[a: 50.0], [:b, :c]} = DeckNets.turns(items, 50, 90, first)
      assert {[_, _, _], []} = DeckNets.turns(items, 9, 0, first)
      assert {[], _} = DeckNets.turns(items, 0, 90, first)
      assert {[], []} = DeckNets.turns([], 100, 90, first)
    end

    test "a challenger is not tried twice unless the nets around it changed" do
      entry = %{params: [x: 0], meta: %{gen: 0}}
      propose = &[x: rem(&1, 3)]

      assert {[x: 1], meta} = DeckNets.challenger(entry, :before, 0, propose)
      entry = %{entry | meta: meta}
      assert {[x: 2], meta} = DeckNets.challenger(entry, :before, 0, propose)
      entry = %{entry | meta: meta}
      assert DeckNets.challenger(entry, :before, 0, propose) == nil

      # The other nets changed: worth another go, but anything new still comes first.
      assert {[x: 1], _} = DeckNets.challenger(entry, :after, 0, propose)
      assert {[x: 3], _} = DeckNets.challenger(entry, :after, 0, &[x: rem(&1, 4)])
    end

    test "seconds are split by weight, more data and stronger decks first" do
      assert [{:a, a}, {:b, b}] = DeckNets.allocate([a: 3.0, b: 1.0], 100)
      assert_in_delta a, 75.0, 1.0e-9
      assert_in_delta b, 25.0, 1.0e-9
      assert DeckNets.allocate([a: 1.0], 0) == []
      assert DeckNets.allocate([], 10) == []
      assert DeckNets.weight(10, 0.1) > DeckNets.weight(10, -0.3)
      assert DeckNets.weight(10, nil) == DeckNets.weight(10, 0.0)
      assert DeckNets.weight(20, nil) > DeckNets.weight(10, 0.0)
    end
  end
end
