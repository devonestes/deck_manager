defmodule Doppelgang.PlayFitTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Agents.Student
  alias Doppelgang.{PlayFit, Value}
  alias Doppelgang.Value.MLP

  @named length(Value.names())
  @width @named + 2
  @inputs length(Student.names())

  # A side's positions of a game: input 3 says who is ahead, for whatever type.
  defp side(rng) do
    {ahead, rng} = :rand.normal_s(rng)
    {roll, rng} = :rand.uniform_s(rng)
    won = roll < 1 / (1 + :math.exp(-3 * ahead))
    row = List.duplicate(0.0, 3) ++ [ahead] ++ List.duplicate(0.0, @width - 4)
    {Value.pack(List.duplicate({row, won}, 6)), rng}
  end

  defp games(count, ids, seed) do
    {games, _} =
      Enum.map_reduce(1..count, :rand.seed_s(:exsss, seed), fn k, rng ->
        {sides, rng} =
          Enum.map_reduce(ids, rng, fn id, rng ->
            {pack, rng} = side(rng)
            {{id, pack}, rng}
          end)

        {{seed * 100_000 + k, sides}, rng}
      end)

    games
  end

  defp knows_nothing do
    zeros = List.duplicate(0.0, @width)

    %{
      kind: :mlp,
      names: Value.names(),
      archetype: "fdn",
      mean: zeros,
      sd: List.duplicate(1.0, @width),
      w1: List.duplicate(zeros, 2),
      b1: [0.0, 0.0],
      w2: [0.0, 0.0],
      b2: 0.0,
      student: %{},
      counted: 7
    }
  end

  defp ahead(net, by),
    do: MLP.predict(net, List.duplicate(0.0, 3) ++ [by] ++ List.duplicate(0.0, @width - 4))

  test "of a side's positions every third is kept, the last of the game among them" do
    rows = for i <- 0..6, do: {[i * 1.0, 1.0], i == 0}
    kept = PlayFit.thin(Value.pack(rows), 3)
    assert kept == Value.pack(for i <- [0, 3, 6], do: Enum.at(rows, i))
    assert %{n: 0} = PlayFit.thin(Value.pack([]), 3)

    # Once: what was thinned when it was played isn't again when it is kept.
    pack = Value.pack(for i <- 0..8, do: {[i * 1.0, 1.0], true})
    whole = PlayFit.keep([{7, [{"a", pack}]}], %{})
    assert %{"a" => %{packs: [{7, %{n: 3} = kept}]}} = whole
    refute Map.has_key?(kept, :thinned)
    assert PlayFit.keep([{7, PlayFit.thinned([{"a", pack}])}], %{}) == whole
  end

  test "a type with next to no games of its own learns from everybody's, and keeps all else it carries" do
    olds = %{"many" => knows_nothing(), "few" => knows_nothing()}
    turn = PlayFit.keep(games(2500, ["many"], 1) ++ games(2, ["few"], 2), %{})
    got = PlayFit.learn(olds, nil, [turn])

    for id <- ["many", "few"] do
      net = got.nets[id]
      assert ahead(net, 1.5) > ahead(net, -1.5) + 0.3
      assert net.counted == 7 and net.archetype == "fdn"
      assert got.notes[id] =~ "positions"
    end

    assert got.note =~ "new"

    # The next turn goes on from the network of all types; older games count too, and those with other inputs don't.
    narrow = %{"few" => %{packs: [{9, Value.pack([{[1.0, 0.0], true}])}], labels: []}}

    again =
      PlayFit.learn(got.nets, got.common, [
        PlayFit.keep(games(60, ["many"], 3), %{}),
        turn,
        narrow
      ])

    assert again.note =~ "on from the common" and again.note =~ "on from the average"
    assert ahead(again.nets["few"], 1.5) > ahead(again.nets["few"], -1.5) + 0.3
  end

  test "without enough games all stay as they were" do
    olds = %{"a" => knows_nothing()}
    got = PlayFit.learn(olds, nil, [PlayFit.keep(games(3, ["a"], 4), %{})])
    assert got.nets == Map.new(olds, fn {id, net} -> {id, Doppelgang.Net.pack(net)} end)
    assert got.common == nil
    assert got.note =~ "too few"
  end

  test "options: a type learns from everybody's labels what its own few can't show" do
    # Two options of one decision, as older drafts have them too: the good one is known by input 5.
    label = fn pod, good? ->
      x =
        List.duplicate(0.0, 5) ++
          [if(good?, do: 1.0, else: -1.0)] ++ List.duplicate(0.0, @inputs - 6)

      {:target, x, if(good?, do: 0.55, else: 0.45), pod}
    end

    both = fn pod -> [label.(pod, true), label.(pod, false)] end
    labels = %{"many" => Enum.flat_map(1..1500, both), "few" => both.(1)}

    olds = %{"many" => knows_nothing(), "few" => knows_nothing()}
    turn = PlayFit.keep(games(3, ["many", "few"], 5), labels)
    got = PlayFit.learn(olds, nil, [turn])

    for id <- ["many", "few"] do
      says = fn good? ->
        {_, x, _, _} = label.(1, good?)
        MLP.predict(got.nets[id].student.target, x)
      end

      # The good one is worth 0.05 more than the average: what it says is four times that.
      assert_in_delta says.(true) - says.(false), 8 * 0.05, 0.1
      assert got.nets[id].student.target.centred
      assert got.nets[id].student.target.leads == %{}
    end
  end
end
