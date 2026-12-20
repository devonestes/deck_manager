defmodule Doppelgang.IdentifyTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{ArchetypeLean, Card, Draft, Identify, TrainEnv}

  setup_all do
    ctx = TrainEnv.new(:on_a_stick)
    %{ctx: ctx, infos: Identify.infos(ctx.cards)}
  end

  defp deck(ctx, n, offset \\ 0) do
    ctx.cards
    |> Enum.reject(&Doppelgang.Cube.land?/1)
    |> Enum.drop(offset)
    |> Enum.take(n)
    |> Enum.map(& &1.name)
  end

  describe "niche and archive" do
    test "a deck's niche names its colours, plan and theme", %{ctx: ctx} do
      n = Identify.niche(deck(ctx, 23))
      assert n.key == "#{n.colours}/#{n.plan}/#{n.theme}"
      assert n.plan in Doppelgang.Archetypes.plans()
    end

    test "each niche keeps its best deck, even a weak niche's, and ignores decks with too few games" do
      e = fn niche, wins, games ->
        %{niche: niche, cards: [niche, wins], wins: wins, games: games}
      end

      archive =
        Identify.archive_add(Identify.archive_new(), [
          e.("WU/tempo/etb", 6.0, 7),
          e.("WU/tempo/etb", 3.0, 7),
          e.("BR/aggro/dies", 2.0, 7),
          e.("G/ramp/none", 7.0, 2)
        ])

      assert archive.elites["WU/tempo/etb"].wins == 6.0
      # The weak niche still has an elite: it is not dropped for being weaker than the others.
      assert archive.elites["BR/aggro/dies"].wins == 2.0
      refute Map.has_key?(archive.elites, "G/ramp/none")
      assert archive.visits["G/ramp/none"] == 1
      assert Identify.strong_niches(archive) == ["WU/tempo/etb"]
      # A later better deck replaces the elite; a worse one does not.
      better =
        Identify.archive_add(archive, [e.("BR/aggro/dies", 5.0, 7), e.("WU/tempo/etb", 4.0, 7)])

      assert better.elites["BR/aggro/dies"].wins == 5.0
      assert better.elites["WU/tempo/etb"].wins == 6.0
    end
  end

  describe "candidates" do
    test "card text alone gives every colour pair and build-arounds", %{ctx: ctx, infos: infos} do
      cands = Identify.seed_candidates(infos, ctx.cards)
      pairs = for %{origin: :pair, colours: c} <- cands, do: c
      assert length(Enum.uniq(pairs)) == 10
      assert Enum.any?(cands, &(&1.origin == :build_around))
      assert Enum.any?(cands, &(&1.origin == :theme and length(&1.colours) == 1))
      assert cands == Enum.uniq_by(cands, & &1.id)
    end

    test "a descriptor's weights lean on-colour, on-theme cards up and off-colour ones down", %{
      infos: infos
    } do
      desc =
        Identify.descriptor(%{
          colours: [:W, :U],
          themes: [:etb],
          plan: :tempo,
          seeds: ["Thraben Inspector"],
          origin: :pair
        })

      w = Identify.weights(desc, infos)
      by_name = Map.new(infos, &{&1.name, &1})
      off = Enum.find(infos, &(&1.colours == [:R]))
      assert w[off.name] == -1.5
      assert w["Thraben Inspector"] >= 1.5
      assert Enum.all?(w, fn {n, _} -> by_name[n] != nil end)
    end

    test "mutations are repeatable, change the descriptor and are marked", %{
      ctx: ctx,
      infos: infos
    } do
      cands = Identify.seed_candidates(infos, ctx.cards)
      d = Enum.find(cands, &(&1.origin == :pair))
      m = Identify.mutate(d, cands, infos, 3)
      assert m == Identify.mutate(d, cands, infos, 3)
      assert m.origin == :mutation
      assert m.id != d.id or Identify.mutate(d, cands, infos, 4).id != d.id

      kinds = for s <- 1..40, do: Identify.mutate(d, cands, infos, s)
      assert Enum.any?(kinds, &(&1.colours != d.colours))
      assert Enum.any?(kinds, &(&1.plan != d.plan))
      assert Enum.any?(kinds, &(&1.themes != d.themes))
    end
  end

  describe "bandit" do
    test "unvisited arms come first, spread over distinct arms, and then the better one" do
      ids = ["a", "b", "c", "d"]
      assert Identify.pick_arms(%{}, ids, 4, 1) |> Enum.sort() == ids

      stats = %{
        "a" => %{n: 10, sum: 8.0},
        "b" => %{n: 10, sum: 3.0},
        "c" => %{n: 10, sum: 5.0},
        "d" => %{n: 10, sum: 5.0}
      }

      assert hd(Identify.pick_arms(stats, ids, 2, 1)) == "a"
      picked = Identify.pick_arms(Map.put(stats, "z", %{n: 0, sum: 0.0}), ["z" | ids], 2, 1)
      assert hd(picked) == "z"
      assert length(Enum.uniq(picked)) == 2
    end

    test "the pods of a generation spread over the arms instead of repeating the same few" do
      ids = for i <- 1..20, do: "arm#{i}"
      stats = Map.new(ids, &{&1, %{n: 5, sum: if(&1 in ["arm1", "arm2"], do: 4.0, else: 2.0)}})
      plan = Identify.plan_arms(stats, ids, 10, 6, 1)
      assert length(plan) == 10 and Enum.all?(plan, &(length(Enum.uniq(&1)) == 6))
      assert plan |> List.flatten() |> Enum.uniq() |> length() >= 15
      # The better arms are still probed more.
      counts = plan |> List.flatten() |> Enum.frequencies()
      assert counts["arm1"] > counts["arm20"]
    end

    test "a deck that played badly once is still visited again" do
      stats = %{"bad" => %{n: 1, sum: 0.1}, "ok" => %{n: 30, sum: 15.0}}
      assert "bad" in Identify.pick_arms(stats, ["bad", "ok"], 1, 1)
    end
  end

  describe "identity across refits" do
    test "archetypes matched by card fit keep their identity in any order" do
      old = [[1.0, 0.0, 0.0, 0.2], [0.0, 1.0, 0.0, 0.1], [0.0, 0.0, 1.0, 0.9]]
      new = [Enum.at(old, 2), Enum.at(old, 0), Enum.at(old, 1)]
      m = Identify.match(old, new)
      assert m.pairs == [{0, 1}, {1, 2}, {2, 0}]
      assert m.new == [] and m.dropped == [] and m.merged == [] and m.split == []
    end

    test "new, merged, split and dropped archetypes are told apart" do
      old = [
        [1.0, 0.9, 0.0, 0.0, 0.0, 0.0],
        [0.9, 1.0, 0.1, 0.0, 0.0, 0.0],
        [0.0, 0.0, 0.0, 0.0, 1.0, 0.1]
      ]

      # The first two old ones are one new archetype, the third is gone, and one is new.
      new = [[1.0, 1.0, 0.0, 0.0, 0.0, 0.0], [0.0, 0.0, 1.0, 1.0, 0.0, 0.0]]
      m = Identify.match(old, new)
      assert length(m.pairs) == 1
      assert length(m.merged) == 1
      assert m.dropped == [2]
      assert m.new == [1]
    end
  end

  describe "strength" do
    test "shrinks towards 50% with few games and trusts many" do
      few = hd(Identify.strengthen([%{win_rate: 0.8, share: 0.01}], 100))
      many = hd(Identify.strengthen([%{win_rate: 0.8, share: 0.5}], 100))
      assert few.strength < 0.15 and many.strength > 0.25
      assert many.strength_low < many.strength and many.strength < many.strength_high
      assert hd(Identify.strengthen([%{win_rate: :nan, share: 0.3}], 100)).strength == 0.0
    end

    test "a colour's strength follows the archetypes that use it" do
      archetypes = [
        %{
          share: 0.5,
          strength: 0.1,
          colours: %{"W" => 1.0, "U" => 0.0, "B" => 0.0, "R" => 0.0, "G" => 0.0}
        },
        %{
          share: 0.5,
          strength: -0.1,
          colours: %{"W" => 0.0, "U" => 1.0, "B" => 0.0, "R" => 0.0, "G" => 0.0}
        }
      ]

      s = Identify.colour_strength(archetypes)
      assert s["W"] > 0 and s["U"] < 0 and s["B"] == 0.0
    end
  end

  describe "the strength prior in drafting" do
    # Two near-equal picks: a blue card rated a little higher than a white one, and a format
    # whose white archetype is the strong one.
    setup do
      blue = Card.get("Brazen Borrower")
      white = Card.get("Thraben Inspector")
      values = %{blue.name => 2.0, white.name => 1.8}

      table = %{
        k: 2,
        prior: [0.5, 0.5],
        fit: %{white.name => [1.0, 0.0], blue.name => [0.0, 1.0]},
        lift: %{white.name => [0.0, 0.0], blue.name => [0.0, 0.0]},
        strength: [0.05, -0.05]
      }

      %{blue: blue, white: white, values: values, table: table}
    end

    defp pick(pack, pool, values, spec) do
      {card, _} = Draft.pick(pack, pool, values, 0.0, :rand.seed_s(:exsss, 1), lean: spec)
      card.name
    end

    test "an early close pick goes to the strong colour, a late committed one does not", c do
      pack = [c.blue, c.white]
      spec = ArchetypeLean.spec(c.table, strength: 1.0, strength_fade: 20)
      assert pick(pack, [], c.values, nil) == c.blue.name
      assert pick(pack, [], c.values, spec) == c.white.name

      # Thirty blue cards in: the prior has faded out and the pool's colour decides.
      pool = List.duplicate(Card.get("Faerie Mastermind"), 30)
      assert pick(pack, pool, c.values, spec) == pick(pack, pool, c.values, nil)
      assert pick(pack, pool, c.values, spec) == c.blue.name
    end

    test "the bonus is largest early and falls as the pool grows", c do
      spec = ArchetypeLean.spec(c.table, strength: 1.0, strength_fade: 20)
      bonus = fn n -> ArchetypeLean.bonus_fn(spec, List.duplicate(c.blue, n)).(c.white.name) end
      assert bonus.(0) > bonus.(5) and bonus.(5) > bonus.(15) and bonus.(20) == 0.0
    end

    test "a strength weight of 0 changes nothing", c do
      spec = ArchetypeLean.spec(c.table, strength: 0.0)
      refute ArchetypeLean.active?(spec)
    end
  end
end
