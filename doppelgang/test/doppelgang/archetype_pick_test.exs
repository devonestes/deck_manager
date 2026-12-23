defmodule Doppelgang.ArchetypePickTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{ArchetypeModel, ArchetypePick, Cube, Draft, PickModel, Rating}
  alias Doppelgang.ArchetypeModel.{Net, Report}
  alias Doppelgang.ArchetypePick.Selector

  # Twelve cards in two groups of six; decks come from one group, so two archetypes.
  @names for(g <- ["A", "B"], i <- 0..5, do: "#{g}#{i}")

  @table %{
    names: @names,
    rows: for(i <- 0..11, do: [i * 1.0, 1.0]),
    flags: List.duplicate([0.0, 0.0, 0.0, 0.0, 0.0], 12)
  }

  defp cards(names), do: Enum.map(names, &%{name: &1})

  setup_all do
    matrix =
      for(i <- 0..11, do: [1.0, rem(i, 3) * 1.0, rem(i, 2) * 1.0]) |> Nx.tensor(type: :f32)

    vocab = %{cards: @names, keys: [{:mech, :x}, {:mech, :y}, {:mech, :z}], matrix: matrix}

    rows =
      for i <- 0..599 do
        base = if rem(i, 2) == 0, do: 0, else: 6
        Enum.to_list(base..(base + 5)) ++ List.duplicate(-1, 34)
      end

    d = %{
      ids: Nx.tensor(rows, type: :s32),
      wins: Nx.broadcast(3.0, {600}),
      games: Nx.broadcast(6.0, {600}),
      skill: Nx.broadcast(0.0, {600})
    }

    params =
      Net.train(vocab.matrix, d, Enum.to_list(0..599), List.duplicate(1.0, 600),
        k: 2,
        epochs: 60,
        batch: 32
      )

    prior = params |> then(&Report.thetas(&1, vocab.matrix, d.ids)) |> Nx.mean(axes: [0])

    arch =
      ArchetypeModel.new("test", vocab, params, 2, Nx.to_flat_list(prior), [
        %{id: 0, win_rate: 0.55},
        %{id: 1, win_rate: 0.5}
      ])

    # The pick network: 12 cards, and archetype 0 likes A0 and archetype 1 likes B0.
    base = PickModel.init(12, 2, dim: 4, hidden: 4)
    p = ArchetypePick.init(base, 2)

    ab =
      Nx.tensor([
        [3.0 | List.duplicate(0.0, 11)],
        List.duplicate(0.0, 6) ++ [3.0 | List.duplicate(0.0, 5)]
      ])

    model = ArchetypePick.model(%{p | ab: ab}, @table, ["x"], false)
    %{arch: arch, model: model}
  end

  defp group_of(arch, name),
    do: arch |> ArchetypeModel.fit(name) |> Enum.with_index() |> Enum.max() |> elem(1)

  test "the archetype changes which card is picked", %{model: model} do
    pack = cards(["A0", "B0", "A3", "B3"])
    [for_0, for_1] = ArchetypePick.archetype_scores(model, pack, [], 0, 0)
    assert Enum.at(for_0, 0) > Enum.at(for_0, 1)
    assert Enum.at(for_1, 1) > Enum.at(for_1, 0)
    assert_in_delta Enum.sum(Enum.map(for_0, &:math.exp/1)), 1.0, 1.0e-4
  end

  test "an untrained condition scores as the pick network" do
    base = PickModel.init(12, 2, dim: 4, hidden: 4)
    plain = PickModel.model(base, @table, ["x"], false)
    fresh = ArchetypePick.model(ArchetypePick.init(base, 2), @table, ["x"], false)
    pack = cards(["A0", "B0", "A3"])
    scores = PickModel.scores(plain, pack, cards(["A1"]), 0, 1)
    [a, _] = ArchetypePick.archetype_scores(fresh, pack, cards(["A1"]), 0, 1)
    lse = :math.log(Enum.sum(Enum.map(scores, &:math.exp/1)))
    for {x, y} <- Enum.zip(Enum.map(scores, &(&1 - lse)), a), do: assert_in_delta(x, y, 1.0e-3)
  end

  test "the posterior follows the pool", %{arch: arch, model: model} do
    system = model |> Selector.system(arch) |> Selector.prepare(cards(@names))
    a = group_of(arch, "A0")
    b = group_of(arch, "B0")
    assert a != b

    post = fn pool_names ->
      pool = pool_names |> cards() |> Enum.reverse()
      state = Selector.observe(system, Selector.new_state(system), [], pool, 14)
      Selector.posterior(system, Selector.evidence(system, state), length(pool))
    end

    start = post.([])
    assert_in_delta Enum.sum(start), 1.0, 1.0e-6
    in_a = post.(["A0", "A1", "A2"])
    in_b = post.(["B0", "B1", "B2"])
    assert Enum.at(in_a, a) > Enum.at(start, a)
    assert Enum.at(in_a, a) > Enum.at(in_a, b)
    assert Enum.at(in_b, b) > Enum.at(in_b, a)
  end

  test "a pack of one archetype's cards opens it", %{arch: arch, model: model} do
    system = Selector.system(model, arch, %{beta: 1.0}) |> Selector.prepare(cards(@names))
    pack = cards(["A0", "A1", "A2", "A3"])
    state = Selector.observe(system, Selector.new_state(system), pack, [], 14)
    a = group_of(arch, "A0")
    b = group_of(arch, "B0")
    assert Enum.at(state.open, a) > Enum.at(state.open, b)
    {_, open} = Selector.evidence(system, state)
    assert open == state.open
  end

  test "forcing an archetype fixes the posterior and the pick", %{arch: arch, model: model} do
    for forced <- [0, 1] do
      system = model |> Selector.system(arch, %{force: forced}) |> Selector.prepare(cards(@names))
      pack = cards(["A0", "B0", "A3", "B3"])
      rng = :rand.seed_s(:exsss, 1)

      {card, state, _, post} =
        Selector.pick(system, Selector.new_state(system), pack, [], 14, 0.0, rng)

      assert post == if(forced == 0, do: [1.0, 0.0], else: [0.0, 1.0])
      assert card.name == if(forced == 0, do: "A0", else: "B0")
      assert state.seen == 0
    end
  end

  @tag :slow
  test "a draft where a seat picks with the archetype system", %{arch: arch} do
    cube = Cube.pool(:pauper)
    all = Cube.cards()
    values = Rating.heuristic(all)
    keys = PickModel.feature_keys(all)
    table = PickModel.table(all, keys, %{})

    params =
      PickModel.init(length(all), Nx.axis_size(Nx.tensor(table.rows), 1), dim: 8, hidden: 8)

    model = ArchetypePick.model(ArchetypePick.init(params, 2), table, keys, false)
    system = Selector.system(model, arch)

    opts = [seed: 5, values: values, seat_archetype_networks: %{0 => system, 3 => system}]
    seats = Draft.run(cube, opts)
    assert Enum.all?(seats, &(length(&1.picks) == 45))
    assert Draft.run(cube, opts) == seats
    assert [post | _] = for(s <- seats, s.archetype, do: s.archetype)
    assert_in_delta Enum.sum(post), 1.0, 1.0e-6
    assert Enum.at(seats, 1).archetype == nil
    plain = Draft.run(cube, seed: 5, values: values)
    assert Enum.at(plain, 0).picks != Enum.at(seats, 0).picks
  end
end
