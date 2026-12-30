defmodule Doppelgang.PlayStartTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Agents.Student
  alias Doppelgang.{Champion, DeckModel, Environment, Net, NetSizes, PlayFit, PlayStart, Value}
  alias Doppelgang.Value.MLP

  @named length(Value.names())

  # Any without networks yet.
  defp new, do: Environment.all() |> Enum.reverse() |> Enum.find(&(not Champion.exists?(&1)))

  setup do
    dir = Path.join(System.tmp_dir!(), "play_start_#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: Path.join(dir, "new"), root: Path.join(dir, "data")}
  end

  # A turn's games of a set with `types` deck types: input 3 says who is ahead, whatever the last input (a type's) is.
  defp keep(root, set, types, turn) do
    {games, _} =
      Enum.map_reduce(1..200, :rand.seed_s(:exsss, turn), fn k, rng ->
        {ahead, rng} = :rand.normal_s(rng)
        {roll, rng} = :rand.uniform_s(rng)
        won = roll < 1 / (1 + :math.exp(-3 * ahead))
        zeros = &List.duplicate(0.0, &1)

        row =
          zeros.(3) ++
            [ahead] ++
            zeros.(@named - 4) ++ if(types > 0, do: zeros.(types - 1) ++ [9.0], else: [])

        {{turn * 1000 + k, [{"deck", Value.pack(List.duplicate({row, won}, 6))}]}, rng}
      end)

    file = Path.join([root, "train", set, "improve", "play", "#{turn}.etf"])
    File.mkdir_p!(Path.dirname(file))
    File.write!(file, :erlang.term_to_binary(PlayFit.keep(games, %{})))
  end

  defp quiet(root), do: [root: root, workers: 1, say: fn _ -> :ok end]

  test "a new environment plays from what the trained ones know, but for their deck types", c do
    for set <- ["neo", "fdn"],
        turn <- [3, 11],
        do: keep(c.root, set, Value.Archetype.size(set), turn)

    assert Enum.sort(PlayStart.prepare(new(), c.dir, quiet(c.root))) == [:fdn, :neo]

    net = Value.load(Path.join([c.dir, "play", "champion", "value.etf"]))
    assert Net.width(net) == @named and Net.units(net) == NetSizes.units(:position)
    refute Map.has_key?(net, :archetype)
    # It says what stands in the games of both sets.
    row = fn x -> List.duplicate(0.0, 3) ++ [x] ++ List.duplicate(0.0, @named - 4) end
    assert MLP.predict(net, row.(1.5)) > MLP.predict(net, row.(-1.5)) + 0.2

    sizes = Map.new(net.student, fn {piece, n} -> {piece, Net.units(n)} end)
    assert sizes == Map.new(Student.widen(%{}), fn {piece, n} -> {piece, Net.units(n)} end)

    assert PlayStart.play_options(c.dir) != []
    assert Net.units(PlayStart.judge(Path.join(c.dir, "draft"))) == NetSizes.units(:deck)
    assert File.read!(Path.join([c.dir, "start", "about.txt"])) =~ "positions and options"

    # The stages before the first play turn play with it already.
    ctx =
      Doppelgang.TrainEnv.new(new(), champions: %{play: Path.join([c.dir, "play", "champion"])})

    assert ctx.play[:consider_model].student != nil and ctx.play[:learn] == true

    # Only once.
    assert PlayStart.prepare(new(), c.dir, quiet(c.root)) == []
  end

  test "an environment with a champion of its own, or nobody to learn from, begins as it did",
       c do
    assert PlayStart.prepare(new(), c.dir, quiet(c.root)) == []
    assert PlayStart.play_options(c.dir) == []
    assert PlayStart.judge(Path.join(c.dir, "draft")) == DeckModel.load()

    keep(c.root, "neo", Value.Archetype.size("neo"), 1)
    # Another's inputs than today's teach nothing.
    keep(c.root, "fdn", Value.Archetype.size("fdn") + 1, 1)
    assert PlayStart.sources(new(), c.root) == [:neo]
    assert PlayStart.prepare(:fdn, c.dir, quiet(c.root)) == []
    refute File.exists?(c.dir)
  end
end
