defmodule Doppelgang.DeterminizeTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Agents.{Random, Rules}
  alias Doppelgang.{Card, Determinize, Knowledge, State}

  @deck List.duplicate("Island", 12) ++
          List.duplicate("Mountain", 10) ++
          List.duplicate("Counterspell", 19) ++ List.duplicate("Lightning Bolt", 19)

  @decks %{0 => @deck, 1 => @deck}

  # Every decision point of a game between the rule-based agent and a random one
  # (or another rule-based one).
  defp positions(seed, opponent \\ Random) do
    s = Doppelgang.new([@deck, @deck], seed: seed)

    agents = %{
      0 => {Rules, Rules.init(0, opponent_deck: @deck)},
      1 => {opponent, opponent.init(1, seed: seed, opponent_deck: @deck)}
    }

    Stream.unfold(s, fn s ->
      case Doppelgang.decision(s) do
        nil ->
          nil

        decision ->
          {module, agent} = agents[decision.player]
          {action, _} = module.choose(Doppelgang.view(s, decision.player), decision, agent)
          {:ok, next} = Doppelgang.act(s, action)
          {{s, decision}, next}
      end
    end)
  end

  test "a sampled state looks the same to the deciding player and offers the same options" do
    for seed <- 1..5, {{real, decision}, i} <- Enum.with_index(positions(seed)), rem(i, 7) == 0 do
      p = decision.player
      view = Doppelgang.view(real, p)
      {sampled, _} = Determinize.sample(view, @decks, :rand.seed_s(:exsss, i))

      assert Doppelgang.decision(sampled) == decision
      assert Map.delete(Doppelgang.view(sampled, p), :next_id) == Map.delete(view, :next_id)

      for q <- [0, 1] do
        player = State.player(sampled, q)
        elsewhere = Enum.count(sampled.battlefield ++ sampled.stack, &(&1.owner == q))

        assert elsewhere + length(player.library) + length(player.hand) + length(player.graveyard) ==
                 60
      end
    end
  end

  test "a sampled state keeps everything public about the game: only hidden cards differ" do
    for seed <- 1..3,
        {{real, decision}, i} <- Enum.with_index(positions(seed)),
        rem(i, 11) == 0 do
      {sampled, _} =
        Determinize.sample(
          Doppelgang.view(real, decision.player),
          @decks,
          :rand.seed_s(:exsss, i)
        )

      # Every field of the game state but the players' hidden cards, the random state, ids and
      # the count of resolutions with nobody acting and the trail of recent choices (loop shortcuts).
      for {field, value} <- Map.from_struct(real),
          field not in [:players, :rng, :next_id, :loop_resolutions, :loop_log] do
        assert Map.fetch!(sampled, field) == value, "#{field} differs"
      end
    end
  end

  test "a face counts as its whole card, and a copy of a spell isn't a card" do
    deck =
      List.duplicate("Mountain", 20) ++
        List.duplicate("Rimrock Knight", 20) ++ List.duplicate("Ecstatic Awakener", 20)

    s = Doppelgang.new([deck, deck], seed: 1)
    id = s.next_id

    faces = [
      %Doppelgang.Object{id: id, card: Card.get("Boulder Rush"), owner: 1, controller: 1},
      %Doppelgang.Object{
        id: id + 1,
        card: Card.get("Boulder Rush"),
        owner: 1,
        controller: 1,
        copy: true
      }
    ]

    demon = %Doppelgang.Object{
      id: id + 2,
      card: Card.get("Awoken Demon"),
      owner: 1,
      controller: 1
    }

    # Take the cards out of player 1's library so the totals add up.
    s =
      s
      |> State.update_player(1, fn pl ->
        {knight, rest} = pl.library |> Enum.split_with(&(&1.card.name == "Rimrock Knight"))
        {awakener, rest} = Enum.split_with(rest, &(&1.card.name == "Ecstatic Awakener"))
        %{pl | library: tl(knight) ++ tl(awakener) ++ rest}
      end)
      |> Map.merge(%{stack: faces, battlefield: [demon], next_id: id + 3})

    {sampled, _} =
      Determinize.sample(Doppelgang.view(s, 0), %{0 => deck, 1 => deck}, :rand.seed_s(:exsss, 1))

    player = State.player(sampled, 1)
    assert length(player.library) + length(player.hand) == 58
  end

  test "a permanent that has become a copy counts as the card it really is (707.2)" do
    deck = List.duplicate("Mountain", 20) ++ List.duplicate("Grizzly Bears", 20)
    s = Doppelgang.new([deck, deck], seed: 1)

    s =
      State.update_player(s, 1, fn pl ->
        bears = Enum.find(pl.library, &(&1.card.name == "Grizzly Bears"))
        %{pl | library: pl.library -- [bears]}
      end)

    bears = %Doppelgang.Object{
      id: s.next_id,
      card: Card.get("Grizzly Bears"),
      owner: 1,
      controller: 1
    }

    copied = %{bears | card: Doppelgang.Copy.become(bears, Card.get("Mulldrifter"), [])}
    s = %{s | battlefield: [copied], next_id: s.next_id + 1}

    {sampled, _} =
      Determinize.sample(Doppelgang.view(s, 0), %{0 => deck, 1 => deck}, :rand.seed_s(:exsss, 1))

    player = State.player(sampled, 1)
    assert length(player.library) + length(player.hand) == 39
    assert Enum.count(player.library ++ player.hand, &(&1.card.name == "Grizzly Bears")) == 19
  end

  test "a face-down permanent is one of its owner's hidden cards, wherever it goes (708.5)" do
    s = Doppelgang.new([@deck, @deck], seed: 1)
    [top | library] = State.player(s, 1).library
    s = State.update_player(s, 1, &%{&1 | library: library})
    s = %{s | battlefield: [%{top | card: Card.face_down(top.card)}]}
    {sampled, rng} = Determinize.sample(Doppelgang.view(s, 0), @decks, :rand.seed_s(:exsss, 1))
    assert [%{card: %{face_down: true, original: %Card{}}}] = sampled.battlefield

    for to <- [:graveyard, :exile] do
      {_, gone} = State.leave_battlefield(sampled, hd(sampled.battlefield), to)
      assert [%{card: %{face_down: false}}] = Map.fetch!(State.player(gone, 1), to)
      {again, _} = Determinize.sample(Doppelgang.view(gone, 0), @decks, rng)
      assert again.battlefield == []
    end
  end

  test "a merged permanent counts as each of its whole cards" do
    esper = Card.get("Esper Terra")
    octopus = Card.get("Sea-Dasher Octopus")

    o = %Doppelgang.Object{
      id: 1,
      card: octopus,
      owner: 1,
      controller: 1,
      merged: [%{card: octopus, token: false}, %{card: esper, token: false}]
    }

    assert Doppelgang.Object.card_names(o) == ["Sea-Dasher Octopus", "Terra, Magical Adept"]
  end

  test "hidden cards are dealt differently with different seeds, and ids don't clash" do
    [{real, decision} | _] = positions(1) |> Stream.drop(20) |> Enum.take(1)
    view = Doppelgang.view(real, decision.player)
    opponent = 1 - decision.player

    hands =
      for seed <- 1..10 do
        {s, _} = Determinize.sample(view, @decks, :rand.seed_s(:exsss, seed))

        ids =
          for(
            q <- [0, 1],
            zone <- [:library, :hand, :graveyard],
            o <- Map.fetch!(State.player(s, q), zone),
            do: o.id
          )

        ids = ids ++ Enum.map(s.battlefield ++ s.stack, & &1.id)
        assert length(ids) == length(Enum.uniq(ids))
        s |> State.hand(opponent) |> Enum.map(& &1.card.name) |> Enum.sort()
      end

    assert length(Enum.uniq(hands)) > 1
  end

  defp lands(cards), do: Enum.count(cards, &Card.land?(&1.card))

  # The opponent's real lands in hand, and the tracked distribution, at many positions
  # of games between two rule-based agents (which always play a land when they can).
  defp land_rows(seeds) do
    for seed <- seeds,
        {{real, decision}, i} <- Enum.with_index(positions(seed, Rules)),
        rem(i, 3) == 0 do
      view = Doppelgang.view(real, decision.player)
      them = 1 - decision.player

      {lands(State.hand(real, them)), Knowledge.lands_in_hand(view, them, @deck),
       {real, decision, view, them}}
    end
  end

  test "the real number of lands in hand always has some probability" do
    for {real, dist, _} <- land_rows(1..5) do
      assert Map.get(dist, real, 0) > 0
      assert_in_delta Enum.sum(Map.values(dist)), 1.0, 1.0e-9
    end
  end

  @tag :slow
  test "on average the distribution matches the real number of lands" do
    rows = land_rows(1..10)
    real = Enum.sum(for {r, _, _} <- rows, do: r) / length(rows)
    predicted = Enum.sum(for {_, dist, _} <- rows, {k, w} <- dist, do: k * w) / length(rows)
    # Not exact: the rule-based agent only keeps opening hands with 2-5 lands, which
    # the tracker doesn't model, so it underestimates lands early in the game.
    assert_in_delta predicted, real, 0.15
  end

  test "sampled hands hold a number of lands the distribution allows" do
    for {{_, dist, {_real, decision, view, them}}, i} <- Enum.with_index(land_rows([2])),
        rem(i, 3) == 0 do
      {s, _} =
        Determinize.sample(view, @decks, :rand.seed_s(:exsss, i), lands_in_hand: %{them => dist})

      assert Map.get(dist, lands(State.hand(s, them)), 0) > 0
      assert Doppelgang.decision(s) == decision
    end
  end

  test "a decklist that can't explain what's been seen is refused" do
    [{real, decision} | _] = positions(1) |> Stream.drop(20) |> Enum.take(1)
    view = Doppelgang.view(real, decision.player)

    assert_raise ArgumentError, ~r/doesn't match/, fn ->
      Determinize.sample(
        view,
        %{0 => @deck, 1 => List.duplicate("Island", 60)},
        :rand.seed_s(:exsss, 1)
      )
    end
  end
end
