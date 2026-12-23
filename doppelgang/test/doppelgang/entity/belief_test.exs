Code.require_file("support.exs", __DIR__)

defmodule Doppelgang.Entity.BeliefTest do
  use ExUnit.Case, async: false

  alias Doppelgang.{Card, Mechanics, Object}
  alias Doppelgang.Entity.{Belief, Encode, Memory, Net, Trainer}
  alias Doppelgang.EntityCase, as: C

  @moduletag timeout: 300_000

  # Where the {:role, :removal} bucket lives in a card's static features.
  @removal_index 8 + 1 + 7 + 1 + 3 + 1 + 24 + 16 + :erlang.phash2({:role, :removal}, 64)

  setup_all do
    {:ok, _} = Application.ensure_all_started(:exla)
    :ok
  end

  defp names do
    key = {__MODULE__, :names}

    case :persistent_term.get(key, nil) do
      nil ->
        all = C.decks() |> List.flatten() |> Enum.uniq() |> Enum.filter(&Card.card?/1)
        cards = Enum.map(all, &{&1, Card.get(&1)})

        removal =
          for {n, c} <- cards,
              not Card.land?(c),
              Map.get(Mechanics.features(c), {:role, :removal}, 0.0) > 0.5,
              Enum.at(Encode.static(c), @removal_index) > 0.5,
              do: n

        creatures =
          for {n, c} <- cards,
              :creature in c.types,
              Map.get(Mechanics.features(c), {:role, :removal}, 0.0) < 0.1,
              Enum.at(Encode.static(c), @removal_index) == 0.0,
              do: n

        out = %{removal: removal, creatures: creatures}
        :persistent_term.put(key, out)
        out

      out ->
        out
    end
  end

  defp pool_of(list, copies), do: %{names: Map.new(list, &{&1, copies})}

  defp cfg(keep) do
    %{
      mode: :rules,
      champion: C.champion(),
      pool: Belief.pool(C.decks()),
      perturb: 0.15,
      keep: keep
    }
  end

  defp object(card, id, owner),
    do: %Object{id: id, card: card, owner: owner, controller: owner}

  defp device_predict(params, positions), do: Belief.predict(Net.to_device(params), positions)

  # Games, a belief fitted on them, and held-out rows; computed once per run.
  defp trained do
    key = {__MODULE__, :trained}

    case :persistent_term.get(key, nil) do
      nil ->
        %{train: train, held: held} =
          Trainer.generate(C.decks(), cfg(0.5), 12, workers: 2, seed: 11)

        params = Trainer.fit_belief(Belief.init(1), train, epochs: 4, batch: 16, rate: 0.0002)
        out = %{params: params, train: train, held: held}
        :persistent_term.put(key, out)
        out

      out ->
        out
    end
  end

  test "the removal feature is where the test expects it" do
    %{removal: removal, creatures: creatures} = names()
    assert length(removal) >= 3
    assert length(creatures) >= 3
  end

  test "target is the mean of the hand's static features, weight 1; an empty hand has weight 0" do
    %{removal: [r | _], creatures: [c | _]} = names()
    hand = [object(Card.get(r), 1, 1), object(Card.get(c), 2, 1)]
    {target, w} = Belief.target(hand)
    assert w == 1.0
    assert length(target) == Encode.static_size()

    want =
      Enum.zip_with(Encode.static(Card.get(r)), Encode.static(Card.get(c)), &((&1 + &2) / 2))

    for {a, b} <- Enum.zip(target, want), do: assert_in_delta(a, b, 1.0e-9)

    {zero, w0} = Belief.target([])
    assert w0 == 0.0
    assert zero == List.duplicate(0.0, Encode.static_size())
  end

  test "the prior drops a feature once every card that has it has been seen" do
    %{removal: [r | _], creatures: [c | _]} = names()
    pool = pool_of([r, c], 3)

    all = Belief.prior(pool, [])
    assert Enum.at(all, @removal_index) > 0.0

    some = Belief.prior(pool, [r])
    assert Enum.at(some, @removal_index) < Enum.at(all, @removal_index)

    gone = Belief.prior(pool, [r, r, r])
    assert Enum.at(gone, @removal_index) == 0.0
    # Over-counting a seen card does not go negative or raise.
    assert Enum.at(Belief.prior(pool, [r, r, r, r, r]), @removal_index) == 0.0
    # An empty pool falls back to a flat prior.
    assert Belief.prior(pool, [r, r, r, c, c, c]) == List.duplicate(0.2, Encode.static_size())
  end

  test "sample_hand follows the belief, stays in the candidates and has the right size" do
    %{removal: removal, creatures: creatures} = names()
    removal = Enum.take(removal, 6)
    creatures = Enum.take(creatures, 6)
    cands = removal ++ creatures
    assert length(cands) >= 6

    all_removal =
      removal
      |> Enum.map(&Encode.static(Card.get(&1)))
      |> Enum.reduce(&Enum.zip_with(&1, &2, fn a, b -> a + b end))
      |> Enum.map(&(&1 / length(removal)))

    mean =
      cands
      |> Enum.map(&Encode.static(Card.get(&1)))
      |> Enum.reduce(&Enum.zip_with(&1, &2, fn a, b -> a + b end))
      |> Enum.map(&(&1 / length(cands)))

    count = fn belief ->
      {total, _} =
        Enum.reduce(1..150, {0, :rand.seed_s(:exsss, 5)}, fn _, {n, rng} ->
          {hand, rng} = Belief.sample_hand(belief, cands, 3, rng)
          assert length(hand) == 3
          assert Enum.all?(hand, &(&1 in cands))
          assert length(Enum.uniq(hand)) == 3
          {n + Enum.count(hand, &(&1 in removal)), rng}
        end)

      total / (150 * 3)
    end

    share_removal = count.(all_removal)
    share_mean = count.(mean)

    assert share_removal > 0.8, "removal share #{share_removal}"
    assert share_removal > share_mean + 0.2
    assert_in_delta share_mean, 0.5, 0.12

    {few, _} = Belief.sample_hand(mean, Enum.take(cands, 2), 5, :rand.seed_s(:exsss, 1))
    assert length(few) == 2
  end

  test "memory counts spells the opponent casts and gives finite numbers of the right size" do
    snaps = C.snapshots(4, 300)
    %{view: view} = Enum.find(snaps, &(&1.view.hand != [])) || flunk("no view with a hand")
    me = view.player
    opp = Enum.find(view.order, &(&1 != me))

    spell = %Object{object(hd(view.hand).card, 90_001, opp) | cast: true}
    cast_view = %{view | stack: [spell], active: opp}

    mem0 = Memory.new()
    mem1 = Memory.update(mem0, cast_view)
    assert mem1.spells == 1
    assert mem1.cast
    # The same spell on the stack is not counted twice.
    assert Memory.update(mem1, cast_view).spells == 1
    # Another opponent spell is.
    spell2 = object(hd(view.hand).card, 90_002, opp)
    assert Memory.update(mem1, %{cast_view | stack: [spell2, spell]}).spells == 2
    # My own spell is not.
    mine = object(hd(view.hand).card, 90_003, me)
    assert Memory.update(mem0, %{view | stack: [mine]}).spells == 0

    mem = Enum.reduce(snaps, Memory.new(), &Memory.update(&2, &1.view))
    vec = Memory.vector(mem, view)
    assert length(vec) == Memory.size()
    assert Enum.all?(vec, &(is_float(&1) or is_integer(&1)))
    assert Enum.all?(vec, &(&1 == &1 and abs(&1) < 100))
    assert Memory.size() == 8
    assert length(Memory.vector(mem1, cast_view)) == Memory.size()
  end

  @tag timeout: 300_000
  test "the trained belief beats the uniform guess and does no worse than the prior on held-out games" do
    %{params: params, held: held} = trained()
    assert length(held) > 20

    beliefs = device_predict(params, held)
    assert length(beliefs) == length(held)

    for b <- beliefs, p <- b do
      assert p >= 0.0 and p <= 1.0
    end

    targets = Enum.map(held, & &1.target)
    weights = Enum.map(held, & &1.weight)
    priors = Enum.map(held, & &1.prior)
    uniform = Enum.map(held, fn _ -> List.duplicate(0.5, Encode.static_size()) end)

    net = Belief.log_loss(beliefs, targets, weights)
    prior = Belief.log_loss(priors, targets, weights)
    flat = Belief.log_loss(uniform, targets, weights)

    IO.puts(
      "  belief log loss: net #{Float.round(net, 4)} prior #{Float.round(prior, 4)} uniform #{Float.round(flat, 4)}"
    )

    assert net < flat
    assert net <= prior + 0.02
  end

  defp swamps(opp, n), do: for(i <- 1..n, do: object(Card.get("Swamp"), 80_000 + i, opp))

  defp check_position(view, decision, opp, lands, pool) do
    view = %{
      view
      | battlefield: Enum.reject(view.battlefield, &(&1.controller == opp)) ++ lands
    }

    seen = Belief.seen(view, opp)
    prior = Belief.prior(pool, seen)

    mem = Memory.update(Memory.new(), view)

    pos =
      Map.merge(Encode.position(view, decision, nil), %{
        hist: Memory.vector(mem, view),
        prior: prior
      })

    {pos, prior}
  end

  @tag :slow
  test "against open black mana a removal-heavy pool gives a higher removal belief than a creature-heavy one" do
    %{removal: removal, creatures: creatures} = names()
    removal_pool = pool_of(Enum.take(removal, 8) ++ Enum.take(creatures, 2), 4)
    creature_pool = pool_of(Enum.take(removal, 1) ++ Enum.take(creatures, 8), 4)

    snaps = C.snapshots(6, 300)

    %{view: view, decision: d} =
      Enum.find(snaps, &(&1.view.turn >= 3)) || flunk("no mid-game view")

    opp = Enum.find(view.order, &(&1 != view.player))
    lands = swamps(opp, 4)

    {pos_a, prior_a} = check_position(view, d, opp, lands, removal_pool)
    {pos_b, prior_b} = check_position(view, d, opp, lands, creature_pool)

    assert Enum.at(prior_a, @removal_index) > Enum.at(prior_b, @removal_index) + 0.2

    # The open mana is seen by the memory in both.
    assert pos_a.hist == pos_b.hist

    %{params: params} = trained()
    [belief_a, belief_b] = device_predict(params, [pos_a, pos_b])
    assert Enum.at(belief_a, @removal_index) > Enum.at(belief_b, @removal_index)

    # Hands guessed from these beliefs hold more removal when the belief says so.
    cands = Enum.take(removal, 6) ++ Enum.take(creatures, 6)

    mean_removal = fn belief ->
      {total, _} =
        Enum.reduce(1..100, {0, :rand.seed_s(:exsss, 9)}, fn _, {n, rng} ->
          {hand, rng} = Belief.sample_hand(belief, cands, 3, rng)
          {n + Enum.count(hand, &(&1 in removal)), rng}
        end)

      total / 100
    end

    assert mean_removal.(belief_a) > mean_removal.(belief_b)
  end
end
