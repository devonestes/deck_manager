defmodule Doppelgang.DeckSetTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Builder, Card, CardModel, DeckFit, DeckModel, DeckNets, DeckSet, Drafter}
  alias Doppelgang.{HandModel, Value}

  @moduletag timeout: 300_000

  setup do
    dir = Path.join(System.tmp_dir!(), "deckset_#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(dir) end)
    dirs = Map.new([:draft, :build, :play], &{&1, Path.join(dir, "#{&1}")})
    Drafter.save(Drafter.heuristic(), dirs.draft)
    Builder.save(Builder.new([], value: DeckModel.load()), dirs.build)
    File.mkdir_p!(dirs.play)
    params = :erlang.term_to_binary(learn: true, perturb: 0.15)
    File.write!(Path.join(dirs.play, "params.etf"), params)
    Value.save(Value.load(), Path.join(dirs.play, "value.etf"))

    # A cube never trained on: two deck types found, no network of theirs anywhere.
    index = %{
      table: %{k: 0, prior: [], lift: %{}, fit: %{}, strength: []},
      ids: %{0 => "ur_spells-1", 1 => "wr_graveyard-2"},
      labels: %{"ur_spells-1" => "UR spells", "wr_graveyard-2" => "WR graveyard"},
      # What a type is called isn't always what its decks play.
      colours: %{"wr_graveyard-2" => [:B, :G]}
    }

    for {_, d} <- dirs do
      File.mkdir_p!(DeckNets.dir(d))
      File.write!(Path.join(DeckNets.dir(d), "index.etf"), :erlang.term_to_binary(index))
    end

    %{dirs: dirs}
  end

  defp complete(dirs), do: Map.new(dirs, fn {s, d} -> {s, DeckSet.complete(:vintage, s, d)} end)

  test "every type of a cube without networks gets all of them at every stage", ctx do
    assert {false, _} = DeckSet.describe(:vintage, ctx.dirs)
    added = complete(ctx.dirs)
    assert Map.keys(added.draft) == ["ur_spells-1", "wr_graveyard-2"]
    assert {true, text} = DeckSet.describe(:vintage, ctx.dirs)
    assert text =~ "2 deck types" and not (text =~ "LACKS")

    draft = DeckNets.entry(DeckNets.dir(ctx.dirs.draft), "ur_spells-1")
    assert draft.meta.colours == [:U, :R]
    assert draft.pick.index["Black Lotus"]
    # It rates what its colours can cast, and nothing else.
    assert draft.ratings["Lightning Bolt"] && draft.ratings["Black Lotus"]
    refute draft.ratings["Dark Ritual"]

    other = DeckNets.entry(DeckNets.dir(ctx.dirs.draft), "wr_graveyard-2")
    assert other.meta.colours == [:B, :G] and other.ratings["Dark Ritual"]

    # In today's size on the disk too, whatever they are copies of.
    folder = Path.join(DeckNets.dir(ctx.dirs.draft), "ur_spells-1")
    pick = Doppelgang.PickModel.load(Path.join(folder, "pick.etf"))
    assert Nx.size(pick.params.w2) == Doppelgang.NetSizes.units(:pick)
    hands = Path.join([DeckNets.dir(ctx.dirs.play), "ur_spells-1", "hand_value.etf"])

    assert Enum.all?(
             HandModel.load(hands).nets,
             &(Doppelgang.Net.units(&1) == Doppelgang.NetSizes.units(:hand))
           )

    # The table's loaders find the lot, and send a deck to its type.
    opts = Doppelgang.Champion.opts(:vintage, ctx.dirs.play)
    assert opts[:hand_model]
    deck = List.duplicate("Lightning Bolt", 12) ++ List.duplicate("Ancestral Recall", 11)
    own = DeckNets.play_options(opts[:deck_nets], deck)
    assert own[:consider_model] && own[:hand_model]
    assert {"ur_spells-1", 1.0} = DeckNets.route(opts[:deck_nets], deck)
    assert Builder.load(ctx.dirs.build).deck_nets
  end

  test "a deck found later starts from the networks of the deck most like it", ctx do
    complete(ctx.dirs)
    build = DeckNets.dir(ctx.dirs.build)
    aggressive = DeckNets.entry(build, "ur_spells-1")

    learned =
      aggressive
      |> put_in([:card_value, :offsets, "Lightning Bolt"], 9.0)
      |> put_in([:student, :b2], 1.5)
      |> put_in([:meta, :gen], 2)
      |> Map.put(:params, spells: 24)

    DeckNets.put_entry(build, "ur_spells-1", learned)

    # The identify stage finds a controlling blue-red deck, and a white-green one.
    file = Path.join(build, "index.etf")
    index = file |> File.read!() |> :erlang.binary_to_term()

    index = %{
      index
      | ids: Map.merge(index.ids, %{2 => "ur_control-3", 3 => "wg_counters-4"}),
        labels:
          Map.merge(index.labels, %{
            "ur_control-3" => "UR control",
            "wg_counters-4" => "WG counters"
          })
    }

    File.write!(file, :erlang.term_to_binary(index))
    DeckNets.invalidate(build)
    DeckSet.complete(:vintage, :build, ctx.dirs.build)

    control = DeckNets.entry(build, "ur_control-3")
    assert control.meta.parent == "ur_spells-1" and control.meta.gen == 0
    assert control.params == [spells: 24]
    assert control.student.b2 == 1.5
    assert control.card_value.offsets["Lightning Bolt"] == 9.0

    # From there each goes its own way.
    DeckNets.put_entry(build, "ur_control-3", put_in(control.student.b2, -1.0))
    assert DeckNets.entry(build, "ur_spells-1").student.b2 == 1.5

    # Nothing that has learned shares a colour with white-green.
    assert DeckNets.entry(build, "wg_counters-4").meta.parent == nil
  end

  test "what a type has is never replaced, and what it learned reaches the draft", ctx do
    complete(ctx.dirs)
    build = DeckNets.dir(ctx.dirs.build)
    entry = DeckNets.entry(build, "ur_spells-1")
    better = put_in(entry.card_value.offsets["Lightning Bolt"], 9.0)
    DeckNets.put_entry(build, "ur_spells-1", better)

    assert complete(ctx.dirs) == %{draft: %{}, build: %{}, play: %{}}
    assert DeckNets.entry(build, "ur_spells-1").card_value.offsets["Lightning Bolt"] == 9.0
    rows = DeckSet.report(:vintage, :build, ctx.dirs.build)
    assert %{own: [:card_value]} = Enum.find(rows, &(&1.id == "ur_spells-1"))

    assert DeckSet.share_cards(ctx.dirs.build, ctx.dirs.draft) == ["ur_spells-1"]
    draft = DeckNets.entry(DeckNets.dir(ctx.dirs.draft), "ur_spells-1")
    assert draft.card_value.offsets["Lightning Bolt"] == 9.0
  end

  test "every pair of colours has one deck, whatever was found", ctx do
    complete(ctx.dirs)

    # Two of the same colours, the second trained, and one of a single colour.
    for {_, dir} <- ctx.dirs do
      for {id, colours, gen} <- [{"ur_more-3", [:U, :R], 2}, {"r_burn-4", [:R], 0}] do
        meta = %{gen: gen, promotions: [], label: id, colours: colours}
        entry = DeckNets.entry(DeckNets.dir(dir), "ur_spells-1")
        DeckNets.put_entry(DeckNets.dir(dir), id, %{entry | meta: meta})
      end
    end

    assert %{added: added, aside: ["r_burn-4", "ur_spells-1"]} =
             DeckSet.pairs(:vintage, ctx.dirs)

    assert length(added) == 8 and "wg_pair" in added and "bg_pair" not in added
    assert {true, _} = DeckSet.describe(:vintage, ctx.dirs)

    for {_, dir} <- ctx.dirs, base = DeckNets.dir(dir) do
      colours = for id <- DeckSet.ids(dir), do: DeckNets.meta(base, id).colours
      assert colours |> Enum.reject(&(&1 == [])) |> Enum.uniq() |> length() == 10
      assert Enum.count(colours, &(&1 != [])) == 10
      assert DeckNets.entry(base, "r_burn-4")
    end

    # A drafter can be steered into the new ones, and decks are sent to them.
    draft = DeckNets.get(DeckNets.load(ctx.dirs.draft))
    assert draft.entries["wg_pair"].ratings["Swords to Plowshares"]
    deck = List.duplicate("Swords to Plowshares", 12) ++ List.duplicate("Llanowar Elves", 11)
    assert {"wg_pair", 1.0} = DeckNets.route(draft, deck)

    assert DeckSet.pairs(:vintage, ctx.dirs) == %{added: [], aside: []}

    # A second deck of a pair that was found to be worth having stays beside the first.
    for {_, dir} <- ctx.dirs do
      entry = DeckNets.entry(DeckNets.dir(dir), "wg_pair")
      meta = Map.merge(entry.meta, %{label: "WG elves", stays: true, found: 5})
      DeckNets.put_entry(DeckNets.dir(dir), "wg_elves-5", %{entry | meta: meta})
    end

    assert DeckSet.pairs(:vintage, ctx.dirs) == %{added: [], aside: []}
    base = DeckNets.dir(ctx.dirs.play)
    for id <- ["wg_pair", "wg_elves-5"], do: assert(DeckNets.meta(base, id).colours == [:W, :G])

    # Once the first has lost its place the second is the pair's deck.
    DeckSet.set_aside(:vintage, ctx.dirs, ["wg_pair"])
    assert Doppelgang.TypeTable.current?(ctx.dirs)
    assert DeckNets.meta(base, "wg_pair").colours == []
    assert DeckSet.pairs(:vintage, ctx.dirs) == %{added: [], aside: []}
    assert DeckNets.meta(base, "wg_elves-5").colours == [:W, :G]
  end

  test "the colours a type is named after" do
    assert DeckNets.label_colours("UR tempo spells_cast") == [:U, :R]
    assert DeckNets.label_colours("wrg_ramp_artifacts-1d9e3a9") == [:W, :R, :G]
    assert DeckNets.label_colours("b_removal_dies-227fa99") == [:B]
    assert DeckNets.label_colours("burn-1") == []
    assert DeckNets.label_colours("tri_ubr") == []
  end

  test "of two types of the same colours a deck goes to the one it looks like" do
    e = %{params: [], value: nil, meta: %{colours: [:U, :R]}}

    nets = %{
      ids: %{0 => "a", 1 => "b"},
      table: %{
        k: 2,
        prior: [0.5, 0.5],
        lift: %{"Lightning Bolt" => [-3.0, 3.0]},
        fit: %{},
        strength: [0.0, 0.0]
      },
      entries: %{"a" => e, "b" => e}
    }

    assert {"b", 1.0} = DeckNets.route(nets, List.duplicate("Lightning Bolt", 20))
  end

  describe "learning" do
    test "card values move towards what wins in the type's decks, no other card does" do
      start = DeckSet.cards(:vintage, [:U, :R])

      start = %{
        start
        | offsets: Map.take(start.offsets, ["Lightning Bolt", "Brainstorm", "Counterspell"])
      }

      :rand.seed(:exsss, {1, 2, 3})
      mine = %{true => ["Lightning Bolt", "Brainstorm"], false => ["Counterspell", "Brainstorm"]}
      other = ["Dark Ritual", "Duress"]

      pods =
        for k <- 1..150 do
          bolt? = rem(k, 2) == 0
          won = :rand.uniform() < if(bolt?, do: 0.9, else: 0.1)

          %{
            decks: [mine[bolt?]],
            games: [{mine[bolt?], other, won, k}, {other, mine[bolt?], not won, k}]
          }
        end

      {train, held} = Enum.split(pods, 110)
      shared = CardModel.saved("vintage")
      assert {:ok, new, info} = DeckFit.card_value(start, shared, train, held)
      assert info.after < info.before
      moved = fn n -> new.offsets[n] - start.offsets[n] end

      assert moved.("Lightning Bolt") > moved.("Brainstorm") and
               moved.("Brainstorm") > moved.("Counterspell")

      assert Map.keys(new.offsets) == Map.keys(start.offsets)

      assert {:skip, _} = DeckFit.card_value(start, shared, Enum.take(train, 3), held)
    end

    @tag :slow
    test "opening hands are carried on from games of the type's decks" do
      deck = List.duplicate("Mountain", 17) ++ List.duplicate("Shock", 23)
      start = HandModel.load(DeckSet.hand_model())

      # Whether so few games teach it anything is up to the held-out hands.
      case DeckFit.hand_value(start, [deck], [deck], [consider: false], 120, workers: 4, seed: 3) do
        {:ok, new, info} ->
          assert info.after < info.before and new != start

        {:skip, why} ->
          assert why =~ "does not beat"
      end
    end
  end

  test "the general opening-hand network knows no card names" do
    names = Card.card?("Lightning Bolt") && HandModel.names()
    refute Enum.any?(names, &Card.card?/1)
  end
end
