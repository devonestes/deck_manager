defmodule Doppelgang.IdentifyLoopTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{ArchetypeLean, ArchetypeModel, BuildLoop, DraftLoop, Drafter, Builder}
  alias Doppelgang.{IdentifyLoop, Pod, TrainEnv}

  @moduletag timeout: 600_000

  # Decks drafted by the plain bots, each with a made-up result.
  setup_all do
    ctx = TrainEnv.new(:on_a_stick)
    builder = Builder.new()

    decks =
      for i <- 1..6,
          {seat, cards} <-
            Pod.decks(
              ctx,
              Pod.draft(ctx, 40 + i, Map.new(0..7, &{&1, Drafter.heuristic()})),
              Map.new(0..7, &{&1, builder})
            ) do
        n = Doppelgang.Identify.niche(cards)

        %{
          id: "t#{i}-#{seat}",
          cards: cards,
          arm: if(rem(seat, 2) == 0, do: "field", else: "cand:x"),
          pod: "t#{i}",
          gen: 1,
          wins: rem(seat * 3 + i, 8) * 1.0,
          games: 7,
          niche: n.key,
          colours: n.colours
        }
      end

    params = [k: 5, sharp: 0.5, niche_power: 0.5, result_power: 1.0, lean: 1.0]
    {model, nil} = IdentifyLoop.fit_model(ctx, decks, params, 1, nil)
    %{ctx: ctx, decks: decks, params: params, model: model}
  end

  describe "telling decks apart" do
    defp drafted(kind, type, n, from),
      do:
        for(
          i <- 1..n,
          do: %{niche: "#{kind}/spells", type: type, pod: from + i, wins: 0, games: 4}
        )

    test "two plans of one colour pair in one archetype are two decks, however badly they do" do
      decks = drafted("UR/control", 0, 8, 0) ++ drafted("UR/aggro", 0, 5, 100)
      assert IdentifyLoop.unseparated(decks, & &1.type) == ["UR/aggro"]
      assert IdentifyLoop.separated(decks, & &1.type) == 1

      apart = drafted("UR/control", 0, 8, 0) ++ drafted("UR/aggro", 1, 5, 100)
      assert IdentifyLoop.unseparated(apart, & &1.type) == []
      assert IdentifyLoop.separated(apart, & &1.type) == 2
    end

    test "a kind spread over archetypes has none; a rarely drafted one isn't a deck yet" do
      spread =
        for {t, i} <- Enum.with_index([0, 1, 2, 3, 4]),
            d <- drafted("WU/tempo", t, 1, i * 10),
            do: d

      assert IdentifyLoop.unseparated(spread, & &1.type) == ["WU/tempo"]
      assert IdentifyLoop.unseparated(drafted("WU/tempo", 0, 3, 0), & &1.type) == []
      assert IdentifyLoop.kinds([], & &1.type) == []
    end

    test "without a fit, or significantly worse, a challenger is not adopted", %{model: m} do
      champ = %{model: m}
      Process.delete(:identify_fit)
      refute IdentifyLoop.adopt?(nil, nil, champ, champ, %{high: 0.6})
      Process.put(:identify_fit, %{decks: []})
      refute IdentifyLoop.adopt?(nil, nil, champ, champ, %{high: 0.6})
      refute IdentifyLoop.adopt?(nil, nil, champ, champ, %{high: 0.4})
      Process.delete(:identify_fit)
    end
  end

  test "deck weights: winners and rare niches weigh more, boosts multiply, the mean is 1" do
    mk = fn id, niche, wins, extra ->
      Map.merge(%{id: id, niche: niche, wins: wins, games: 7}, extra)
    end

    decks = [
      mk.("a", "common", 6.0, %{}),
      mk.("b", "common", 1.0, %{}),
      mk.("c", "common", 6.0, %{}),
      mk.("d", "rare", 6.0, %{}),
      mk.("e", "rare", 6.0, %{boost: 3.0})
    ]

    w = IdentifyLoop.deck_weights(decks, result_power: 1.0, niche_power: 0.5)
    [a, b, _c, d, e] = w
    assert a > b
    assert d > a
    assert e > 2.9 * d
    assert_in_delta Enum.sum(w) / 5, 1.0, 1.0e-9
    flat = IdentifyLoop.deck_weights(decks, result_power: 0.0, niche_power: 0.0)
    assert Enum.all?(flat, &(&1 > 0.0))
  end

  test "a fitted set has uids, strengths with intervals and a colour strength", %{model: m} do
    assert m.k == 5
    assert Enum.map(m.archetypes, & &1.uid) == Enum.to_list(0..4)

    for a <- m.archetypes do
      assert a.strength_low <= a.strength and a.strength <= a.strength_high
    end

    assert m.archetypes |> Doppelgang.Identify.colour_strength() |> Map.keys() |> Enum.sort() ==
             ~w(B G R U W)
  end

  @tag :slow
  test "a refit on the same decks keeps every archetype's identity and name", %{
    ctx: ctx,
    decks: decks,
    params: p,
    model: m
  } do
    {again, match} = IdentifyLoop.fit_model(ctx, decks, p, 1, m)
    assert length(match.pairs) == m.k

    assert Enum.map(again.archetypes, & &1.uid) |> Enum.sort() ==
             Enum.sort(Enum.map(m.archetypes, & &1.uid))

    for a <- again.archetypes do
      assert Enum.find(m.archetypes, &(&1.uid == a.uid)).name == a.name
    end
  end

  test "a set saves and loads, and is never published over a 17Lands model", %{model: m} do
    dir = Path.join(System.tmp_dir!(), "ident_#{System.unique_integer([:positive])}")
    champ = %{model: m, params: [k: 5, lean: 1.0]}
    IdentifyLoop.save(champ, dir)
    loaded = IdentifyLoop.load(nil, dir)
    assert loaded.params == champ.params
    assert loaded.model.k == 5
    assert File.read!(Path.join(dir, "archetypes.txt")) =~ "colour strength"
    File.rm_rf!(dir)

    set = "zz_identify_test_#{System.unique_integer([:positive])}"
    model = %{m | set: set}
    file = ArchetypeModel.path(set)
    marker = Path.rootname(file) <> ".identify"
    published = Path.join([Path.dirname(file), "#{set}_champion"])

    on_exit(fn ->
      File.rm_rf!(published)
      File.rm(file)
      File.rm(marker)
    end)

    File.write!(file, "a 17lands model")
    IdentifyLoop.save(%{champ | model: model}, published)
    assert File.read!(file) == "a 17lands model"

    File.rm!(file)
    IdentifyLoop.save(%{champ | model: model}, published)
    assert File.exists?(marker)
    assert ArchetypeModel.load(set).k == 5
    # Its own earlier file is replaced.
    IdentifyLoop.save(%{champ | model: model}, published)
  end

  test "with an archetype set the draft and build stages gain the lean options", %{
    ctx: ctx,
    model: m
  } do
    plain = DraftLoop.initial(%{ctx | archetypes: nil}, %{})
    refute Keyword.has_key?(plain.drafter.params, :lean)
    refute :lean in Enum.map(DraftLoop.knobs(plain), &elem(&1, 0))

    ctx = %{ctx | archetypes: m}
    d = DraftLoop.initial(ctx, %{})
    keys = Enum.map(DraftLoop.knobs(d), &elem(&1, 0))
    assert [:lean, :strength, :strength_fade] -- keys == []
    assert d.drafter.params[:lean] == Doppelgang.Drafter.lean_priors()[:lean]
    assert d.drafter.params[:strength] == Doppelgang.Drafter.lean_priors()[:strength]

    b = BuildLoop.initial(ctx, %{})
    assert :lean in Enum.map(BuildLoop.knobs(b), &elem(&1, 0))
  end

  @tag :slow
  test "a pod's drafters and builders lean by the set only when they are set to", %{
    ctx: ctx,
    model: m
  } do
    ctx = %{ctx | archetypes: m}
    names = Enum.map(ctx.cards, & &1.name)
    assert TrainEnv.lean(ctx, lean: 1.0).table.k == 5
    assert %{} = ArchetypeLean.table(m, names).fit

    plain = Map.new(0..7, &{&1, Drafter.heuristic()})
    off = Map.new(0..7, &{&1, Drafter.heuristic(lean: 0.0, strength: 0.0)})
    on = Map.new(0..7, &{&1, Drafter.heuristic(lean: 4.0, strength: 2.0)})

    picks = fn ds ->
      ctx |> Pod.draft(5, ds) |> Enum.map(&Enum.map(&1.picks, fn c -> c.name end))
    end

    assert picks.(plain) == picks.(off)
    refute picks.(plain) == picks.(on)

    drafts = Pod.draft(ctx, 5, plain)
    leaning = Builder.new(lean: 3.0)
    decks = fn b -> Pod.decks(ctx, drafts, Map.new(0..7, &{&1, b})) end
    assert decks.(Builder.new()) == decks.(Builder.new(lean: 0.0))
    assert decks.(leaning) != decks.(Builder.new())
  end
end
