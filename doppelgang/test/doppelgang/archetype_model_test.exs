defmodule Doppelgang.ArchetypeModelTest do
  use ExUnit.Case, async: true

  alias Doppelgang.ArchetypeModel
  alias Doppelgang.ArchetypeModel.{Data, Net, Report}

  # Twelve cards in two groups of six. Their features say nothing about the group, so the
  # archetypes have to be found from which cards share decks.
  @cards for(g <- ["A", "B"], i <- 0..5, do: "#{g}#{i}")

  defp vocab do
    matrix = for(i <- 0..11, do: [1.0, rem(i, 3) * 1.0, rem(i, 2) * 1.0]) |> Nx.tensor(type: :f32)
    %{cards: @cards, keys: [{:mech, :x}, {:mech, :y}, {:mech, :z}], matrix: matrix}
  end

  # 600 decks of 8 cards, from group A or group B (every 5th mixes in two of the other group).
  defp decks do
    rng = :rand.seed_s(:exsss, {1, 2, 3})

    {rows, _} =
      Enum.map_reduce(0..599, rng, fn i, rng ->
        base = if rem(i, 2) == 0, do: 0, else: 6
        {picks, rng} = take(Enum.to_list(base..(base + 5)), 6, rng)
        {other, rng} = take(Enum.to_list((6 - base)..(11 - base)), 2, rng)
        cards = if rem(i, 5) == 0, do: Enum.take(picks, 4) ++ other, else: picks
        {Enum.sort(cards) ++ List.duplicate(-1, 40 - length(cards)), rng}
      end)

    n = length(rows)

    %{
      ids: Nx.tensor(rows, type: :s32),
      wins: Nx.broadcast(3.0, {n}),
      games: Nx.broadcast(6.0, {n}),
      skill: Nx.broadcast(0.0, {n})
    }
  end

  defp take(list, n, rng) do
    {shuffled, rng} =
      Enum.map_reduce(list, rng, fn x, rng ->
        {r, rng} = :rand.uniform_s(rng)
        {{r, x}, rng}
      end)

    {shuffled |> Enum.sort() |> Enum.take(n) |> Enum.map(&elem(&1, 1)), rng}
  end

  defp trained do
    v = vocab()
    d = decks()
    rows = Enum.to_list(0..599)
    params = Net.train(v.matrix, d, rows, List.duplicate(1.0, 600), k: 2, epochs: 60, batch: 32)
    {v, d, params}
  end

  test "init and a training step have the documented shapes" do
    params = Net.init(3, 12, 4)
    assert Nx.shape(params.fw) == {3, 24}
    assert Nx.shape(params.rd) == {12, 24}
    assert Nx.shape(params.a) == {4, 24}
    assert Nx.shape(Net.card_dist(params, vocab().matrix)) == {4, 12}
    assert Nx.shape(Net.success_table(params, vocab().matrix)) == {4, 12}

    ids = Nx.max(decks().ids[0..4], 0)
    assert Nx.shape(Net.encode(params, vocab().matrix, ids, Nx.broadcast(1.0, {5, 40}))) == {5, 4}
  end

  test "a planted two-archetype set is recovered" do
    {v, d, params} = trained()
    thetas = Report.thetas(params, v.matrix, d.ids)
    assert Nx.shape(thetas) == {600, 2}

    best = Nx.argmax(thetas, axis: 1) |> Nx.to_flat_list()
    pure = for {b, i} <- Enum.with_index(best), rem(i, 5) != 0, do: {rem(i, 2), b}
    agree = Enum.count(pure, fn {g, b} -> g == b end) / length(pure)
    assert agree > 0.95 or agree < 0.05

    # Whole-deck archetypes: nearly every deck puts most of its weight on one.
    top = thetas |> Nx.reduce_max(axes: [1]) |> Nx.to_flat_list()
    assert Enum.count(top, &(&1 >= 0.6)) / length(top) > 0.9

    # Each archetype puts nearly all its mass on one group of cards.
    p = Net.card_dist(params, v.matrix)
    mass = p[[.., 0..5]] |> Nx.sum(axes: [1]) |> Nx.to_flat_list()
    assert Enum.all?(mass, &(&1 > 0.9 or &1 < 0.1))
    assert Enum.at(mass, 0) > 0.5 != Enum.at(mass, 1) > 0.5
  end

  @tag :slow
  test "a model saves, loads, and gives a card's fit and a pool's mixture" do
    {v, d, params} = trained()
    thetas = Report.thetas(params, v.matrix, d.ids)
    prior = thetas |> Nx.mean(axes: [0]) |> Nx.to_flat_list()
    model = ArchetypeModel.new("test", v, params, 2, prior, [%{id: 0}, %{id: 1}])

    path =
      Path.join(System.tmp_dir!(), "archetype_model_#{System.unique_integer([:positive])}.etf")

    on_exit(fn -> File.rm(path) end)
    ArchetypeModel.save(model, path)
    loaded = ArchetypeModel.load(path)
    assert loaded.cards == model.cards
    assert ArchetypeModel.archetypes(loaded) == [%{id: 0}, %{id: 1}]

    fit_a = ArchetypeModel.fit(loaded, "A0")
    fit_b = ArchetypeModel.fit(loaded, "B0")
    assert_in_delta Enum.sum(fit_a), 1.0, 1.0e-4
    assert Enum.max(fit_a) > 0.9

    assert Enum.find_index(fit_a, &(&1 == Enum.max(fit_a))) !=
             Enum.find_index(fit_b, &(&1 == Enum.max(fit_b)))

    mix_a = ArchetypeModel.pool_mixture(loaded, ["A0", "A1", "A2", "A3", "Plains"])
    mix_b = ArchetypeModel.pool_mixture(loaded, %{"B1" => 2, "B4" => 1, "B5" => 1})
    assert_in_delta Enum.sum(mix_a), 1.0, 1.0e-4
    assert Enum.max(mix_a) > 0.8 and Enum.max(mix_b) > 0.8

    assert Enum.find_index(mix_a, &(&1 == Enum.max(mix_a))) !=
             Enum.find_index(mix_b, &(&1 == Enum.max(mix_b)))

    assert ArchetypeModel.pool_mixture(loaded, []) == loaded.prior

    assert_in_delta Enum.at(ArchetypeModel.pool_mixture(model, ["A0"]), 0),
                    Enum.at(ArchetypeModel.pool_mixture(loaded, ["A0"]), 0),
                    1.0e-5
  end

  test "decks become padded card-index rows without basic lands" do
    raw = %{
      names: ["Gorehorn Raider", "Plains", "Brimstone Volley"],
      decks: [
        %{
          cards: [{0, 2}, {1, 17}, {2, 1}],
          wins: 7,
          games: 9,
          win_rate: 0.62,
          n_games: 100.0,
          colours: "BR",
          draft_id: "a"
        }
      ]
    }

    vocab = Data.vocabulary(raw.names)
    assert vocab.cards == ["Brimstone Volley", "Gorehorn Raider"]
    d = Data.decks(raw, vocab)
    assert Nx.shape(d.ids) == {1, 40}
    assert d.ids[0] |> Nx.to_flat_list() |> Enum.take(4) == [1, 1, 0, -1]
    assert Nx.to_flat_list(d.trophy) == [1]
    assert Nx.to_flat_list(d.top) == [1]
  end

  test "basic lands and lands that only make mana are not in the vocabulary" do
    refute Data.in_vocabulary?("Plains")
    refute Data.in_vocabulary?("Bloodfell Caves")
    assert Data.in_vocabulary?("Rogue's Passage")
    assert Data.in_vocabulary?("Gorehorn Raider")
  end

  @tag :slow
  test "plays when available is the rate a pooled card made the deck, among an archetype's drafters" do
    decks =
      for i <- 0..39 do
        %{
          cards: [{0, 1}, {1, 1}, {3, 20}],
          wins: 5,
          games: 8,
          win_rate: 0.6,
          n_games: 100.0,
          colours: "BR",
          draft_id: "d#{i}"
        }
      end

    raw = %{
      names: ["Gorehorn Raider", "Brimstone Volley", "Archmage of Runes", "Mountain"],
      decks: decks
    }

    pool = fn _ -> [{1, 1, [], 0}, {1, 2, [], 1}, {1, 3, [], 2}] end

    picks = %{
      names: raw.names,
      drafts: for(i <- 0..39, do: %{draft_id: "d#{i}", picks: pool.(i)})
    }

    result = Report.run(raw, k: 1, epochs: 1, batch: 8, picks: picks)
    [a] = result.model.archetypes
    plays = Map.new(a.plays, fn {name, rate, n} -> {name, {rate, n}} end)
    assert {rate, n} = plays["Gorehorn Raider"]
    assert rate > 0.8 and n >= 12
    assert elem(plays["Archmage of Runes"], 0) < 0.3

    assert [{"Brimstone Volley", _, _} | _] =
             Enum.filter(a.plays, &(elem(&1, 0) != "Gorehorn Raider")) |> Enum.take(1)
  end

  test "the owner check finds the archetype of a colour pair with the wanted mechanics" do
    archetypes = [
      %{
        id: 0,
        pair: "BR",
        share: 0.05,
        mechanics: [{{:mech, :raid}, 0.3, 8.0}, {{:theme, :attack}, 0.1, 4.0}]
      },
      %{id: 1, pair: "BR", share: 0.05, mechanics: [{{:role, :removal}, 0.3, 2.0}]}
    ]

    {_, _, a, hits, rank} = Enum.find(Report.owner_check(archetypes), &(elem(&1, 0) == "BR"))
    assert a.id == 0
    assert {:mech, :raid} in hits and rank == 0
    {_, _, nil, [], nil} = Enum.find(Report.owner_check(archetypes), &(elem(&1, 0) == "UB"))
  end
end
