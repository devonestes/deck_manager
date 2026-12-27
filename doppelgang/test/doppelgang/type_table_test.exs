defmodule Doppelgang.TypeTableTest do
  # The router of Neon Dynasty chose among types of three days earlier: most had been set aside since, and half of
  # those that were trained and drafted it had never heard of. Whatever changes the types or trains them has the index follow.
  use ExUnit.Case, async: true

  alias Doppelgang.{Builder, DeckModel, DeckNets, DeckSet, Drafter, TrainCycle, TypeTable, Value}

  @moduletag timeout: 300_000

  setup do
    dir = Path.join(System.tmp_dir!(), "typetable_#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(dir) end)
    dirs = Map.new([:draft, :build, :play], &{&1, Path.join([dir, "#{&1}", "champion"])})
    Drafter.save(Drafter.heuristic(), dirs.draft)
    Builder.save(Builder.new([], value: DeckModel.load()), dirs.build)
    File.mkdir_p!(dirs.play)
    params = :erlang.term_to_binary(learn: true, perturb: 0.15)
    File.write!(Path.join(dirs.play, "params.etf"), params)
    Value.save(Value.load(), Path.join(dirs.play, "value.etf"))

    # The identify stage found two decks of one pair and one of a single colour.
    index = %{
      table: %{
        k: 3,
        prior: [0.1, 0.2, 0.7],
        lift: %{"Lightning Bolt" => [1.5, 0.5, -1.0], "Brainstorm" => [0.5, 1.5, -1.0]},
        fit: %{},
        strength: [0.0, 0.0, 0.0]
      },
      ids: %{0 => "ur_burn-1", 1 => "ur_draw-2", 2 => "b_rats-3"},
      labels: %{"ur_burn-1" => "UR burn", "ur_draw-2" => "UR draw", "b_rats-3" => "B rats"},
      colours: %{}
    }

    for {stage, d} <- dirs do
      File.mkdir_p!(DeckNets.dir(d))
      File.write!(Path.join(DeckNets.dir(d), "index.etf"), :erlang.term_to_binary(index))
      DeckSet.complete(:vintage, stage, d)
    end

    %{dir: dir, dirs: dirs}
  end

  defp ids(dir), do: dir |> TypeTable.read() |> Map.fetch!(:ids) |> Map.values() |> Enum.sort()

  test "when a pair gets its one deck the router knows all ten and none of those set aside",
       ctx do
    %{added: added, aside: aside} = DeckSet.pairs(:vintage, ctx.dirs)
    assert length(added) == 9 and "b_rats-3" in aside and length(aside) == 2
    assert TypeTable.current?(ctx.dirs)

    for {_, d} <- ctx.dirs do
      assert length(ids(d)) == 10
      assert added -- ids(d) == [] and aside -- ids(d) == aside
      nets = DeckNets.get(DeckNets.load(d))
      # No type is likelier than another before a card is seen.
      assert nets.table.prior |> Enum.uniq() |> length() == 1
      # A pair nothing was counted for is known by its colours.
      cards = List.duplicate("Swords to Plowshares", 6) ++ List.duplicate("Llanowar Elves", 6)
      assert [{"wg_pair", p} | _] = DeckNets.type_weights(nets, cards)
      assert p > 0.5
    end

    # An index from before is put right even when no type changes any more.
    file = Path.join(DeckNets.dir(ctx.dirs.draft), "index.etf")
    index = file |> File.read!() |> :erlang.binary_to_term()
    File.write!(file, :erlang.term_to_binary(%{index | ids: %{0 => "b_rats-3"}}))
    refute TypeTable.current?(ctx.dirs)
    {_, text} = DeckSet.describe(:vintage, ctx.dirs)
    assert text =~ "reindex"
    assert DeckSet.pairs(:vintage, ctx.dirs) == %{added: [], aside: []}
    assert TypeTable.current?(ctx.dirs)
    {_, text} = DeckSet.describe(:vintage, ctx.dirs)
    refute text =~ "reindex"
  end

  test "it says what the types draft now", ctx do
    DeckSet.pairs(:vintage, ctx.dirs)

    decks =
      for _ <- 1..30,
          deck <- [
            {"wg_pair", ["Swords to Plowshares", "Llanowar Elves"]},
            {"wu_pair", ["Brainstorm"]}
          ],
          do: deck

    at = fn index, id -> Enum.find_value(index.ids, fn {i, x} -> if x == id, do: i end) end
    lift = fn index, name, id -> Enum.at(index.table.lift[name], at.(index, id)) end
    before = TypeTable.read(ctx.dirs.draft)
    now = TypeTable.refresh(:vintage, ctx.dirs, decks, %{"wg_pair" => 0.6})
    # White is four pairs' colour; the one that plays the card stands out now.
    assert lift.(now, "Swords to Plowshares", "wg_pair") >
             lift.(before, "Swords to Plowshares", "wg_pair")

    assert lift.(now, "Swords to Plowshares", "wg_pair") >
             lift.(now, "Swords to Plowshares", "wu_pair")

    assert Enum.at(now.table.strength, at.(now, "wg_pair")) > 0
    # Asked again without new decks it says the same.
    assert TypeTable.refresh(:vintage, ctx.dirs).table == now.table
    for {_, d} <- ctx.dirs, do: assert(TypeTable.read(d) == now)
  end

  test "what the index said of a type before counts for nothing once its own decks are counted",
       ctx do
    DeckSet.pairs(:vintage, ctx.dirs)
    [id] = for %{id: id, colours: [:U, :R]} <- TypeTable.live(ctx.dirs), do: id
    said = TypeTable.read(ctx.dirs.draft)
    assert Map.keys(said.said) == [id] and said.counts == %{}

    decks = [{id, ["Brainstorm", "Counterspell"]}, {id, ["Brainstorm"]}]
    now = TypeTable.refresh(:vintage, ctx.dirs, decks)
    assert now.said == %{}
    assert now.counts == TypeTable.add(nil, decks)
  end

  test "a training cycle leaves it knowing today's types, whatever its stages wrote", ctx do
    DeckSet.pairs(:vintage, ctx.dirs)
    counted = TypeTable.refresh(:vintage, ctx.dirs, [{"wg_pair", ["Llanowar Elves"]}]).counts

    # A stage writes the identify stage's types into its index, as `Doppelgang.DeckNets.sync/5` does.
    stale = fn _env, _opts ->
      for {_, d} <- ctx.dirs do
        file = Path.join(DeckNets.dir(d), "index.etf")
        index = file |> File.read!() |> :erlang.binary_to_term()
        File.write!(file, :erlang.term_to_binary(%{index | ids: %{0 => "b_rats-3"}}))
        DeckNets.invalidate(DeckNets.dir(d))
      end

      %{gen: 1, champion: 1}
    end

    TrainCycle.run(:vintage,
      dir: ctx.dir,
      cycles: 1,
      stages: Map.new([:identify, :draft, :build, :play], &{&1, stale}),
      publish: false,
      progress: false,
      testbed: fn _, _, _ -> :ok end,
      say: fn _ -> :ok end
    )

    assert TypeTable.current?(ctx.dirs)
    assert TypeTable.read(ctx.dirs.draft).counts == counted
  end

  test "the counts of older decks fade" do
    first = TypeTable.add(nil, [{"a", ["Shock", "Shock"]}, {"a", ["Opt"]}])
    assert first["a"] == %{n: 2.0, cards: %{"Shock" => 1.0, "Opt" => 1.0}}
    second = TypeTable.add(first, [{"a", ["Shock"]}, {"b", ["Opt"]}])
    assert second["a"] == %{n: 2.0, cards: %{"Shock" => 1.5, "Opt" => 0.5}}
    assert second["b"].n == 1.0
  end
end
