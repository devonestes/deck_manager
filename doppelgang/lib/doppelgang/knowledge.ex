defmodule Doppelgang.Knowledge do
  @moduledoc """
  Card counting from one player's view: what another player's hidden cards
  (hand and library) could be, given their decklist. Every card of theirs
  that has been seen (graveyard, battlefield, stack) is taken out of the
  decklist; the rest are hidden.

  Cards seen in their hand when it was revealed (Duress) are known to be
  there until they leave it (`known_in_hand/2`); the rest of the hand is
  assumed to be a random draw from the other hidden cards. That ignores
  what their choices give away (holding up mana, not countering) and which
  cards they put on the bottom after a mulligan.
  """

  alias Doppelgang.{Card, Companion, Object}

  @doc """
  The names of the cards player `p` has in the game: their starting deck, and what they have
  brought in from outside (their companion, once it's in their hand).
  """
  def cards(view, p, deck),
    do: Companion.starting(deck) ++ Map.get(view.players[p], :brought_in, [])

  @doc "Hidden cards of player `p`, as name => count, from their decklist."
  @spec unseen(map, non_neg_integer, [String.t()]) :: %{String.t() => non_neg_integer}
  def unseen(view, p, deck) do
    seen =
      (view.players[p].graveyard ++
         view.players[p].exile ++
         Enum.filter(view.battlefield ++ view.stack ++ phased_out(view), &(&1.owner == p)))
      |> Enum.reject(&(&1.token or &1.copy or &1.ability != nil))

    # A transformed permanent, or an Adventure on the stack, is its whole card.
    seen
    |> Enum.flat_map(&Object.card_names/1)
    |> Enum.reduce(Enum.frequencies(cards(view, p, deck)), fn name, counts ->
      Map.update(counts, name, 0, &max(&1 - 1, 0))
    end)
    |> Map.reject(fn {_, n} -> n == 0 end)
  end

  @doc """
  Cards known to be in player `p`'s hand: what their last reveal showed,
  plus cards returned to their hand from the battlefield or graveyard, less the cards
  they've cast, played or discarded since. Names, in no
  particular order.
  """
  def known_in_hand(view, p) do
    view.events
    |> Enum.reverse()
    |> Enum.reduce([], fn
      {:reveal, ^p, names}, _ ->
        names

      # The top card of their library, seen by all as it went to their hand.
      {:reveal, ^p, name, :hand}, known ->
        [name | known]

      {:companion_to_hand, ^p, name, _}, known ->
        [name | known]

      {:to_hand, ^p, name}, known ->
        [name | known]

      # A card shown in the hand, perhaps one already known.
      {:reveal_in_hand, ^p, name}, known ->
        if name in known, do: known, else: [name | known]

      {:mulligan, ^p}, _ ->
        []

      {:restart, _}, _ ->
        []

      {:cast, ^p, name, _}, known ->
        List.delete(known, name)

      {:play_land, ^p, name, _}, known ->
        List.delete(known, Card.whole(Card.get(name)).name)

      {:discard, ^p, name, _id}, known ->
        List.delete(known, name)

      {:leaves, ^p, name, _, :hand}, known ->
        if Card.card?(name), do: [name | known], else: known

      {:return_from_graveyard, ^p, name}, known ->
        [name | known]

      {:search_to_hand, ^p, name}, known ->
        [name | known]

      {:flashback, ^p, name}, known ->
        [name | known]

      {:cast_from, ^p, name, _}, known ->
        [name | known]

      {:buyback, ^p, name}, known ->
        [name | known]

      {kind, ^p, name}, known when kind in [:put_from_hand, :exile_from_hand] ->
        List.delete(known, name)

      # The whole hand is somewhere else, or some of it nobody else saw.
      {:zones_to_library, ^p, zones}, known ->
        if :hand in zones, do: [], else: known

      {:exile_zone, ^p, :hand, _}, _ ->
        []

      {:put_back, ^p}, _ ->
        []

      _, known ->
        known
    end)
  end

  @doc """
  `known_in_hand/2`, only what fits all that's been seen since: cards that are still hidden,
  no more than the hand holds (a card can leave a hand, exiled or put onto the battlefield,
  by a way `known_in_hand/2` doesn't follow).
  """
  def sure_in_hand(view, p, deck) do
    {known, _} =
      Enum.flat_map_reduce(known_in_hand(view, p), unseen(view, p, deck), fn name, unseen ->
        case unseen do
          %{^name => n} when n > 0 -> {[name], %{unseen | name => n - 1}}
          _ -> {[], unseen}
        end
      end)

    Enum.take(known, view.players[p].hand)
  end

  @doc """
  The chance player `p` holds at least `at_least` cards that `match?` (a
  function of the `Doppelgang.Card`) in hand.
  """
  def chance_in_hand(view, p, deck, match?, at_least \\ 1) do
    {hidden, matching, hand, known} = counts(view, p, deck, match?)
    need = at_least - known

    if need <= 0,
      do: 1.0,
      else:
        need..min(hand, matching)//1
        |> Enum.map(&hypergeometric(hidden, matching, hand, &1))
        |> Enum.sum()
  end

  @doc "How many cards that `match?` player `p` holds, on average."
  def expected_in_hand(view, p, deck, match?) do
    {hidden, matching, hand, known} = counts(view, p, deck, match?)
    if hidden == 0, do: known * 1.0, else: known + hand * matching / hidden
  end

  # The unknown part of their hand and hidden cards, and how many known cards match.
  defp counts(view, p, deck, match?) do
    known = sure_in_hand(view, p, deck)
    known_matching = Enum.count(known, &match?.(Card.get(&1)))
    hidden = view.players[p].hand + view.players[p].library - length(known)

    matching =
      for {name, n} <- unseen(view, p, deck),
          match?.(Card.get(name)),
          reduce: 0,
          do: (sum -> sum + n)

    matching = min(max(matching - known_matching, 0), hidden)
    {hidden, matching, view.players[p].hand - length(known), known_matching}
  end

  @doc """
  How many lands player `p` is holding, as a probability distribution
  (`%{count => probability}`), read from the public log. It assumes they
  play a land whenever they can, and that each card they draw is a land
  with the chance their unseen cards give.

    * a draw adds a land with that chance;
    * playing a land means they held at least one, and now one fewer;
    * finishing their first main phase without playing one means they hold
      none;
    * discarding or bottoming takes away a land with the chance it was one;
    * a revealed hand shows exactly how many they hold;
    * a mulligan starts over.
  """
  def lands_in_hand(view, p, deck) do
    deck = Companion.starting(deck)

    land_names =
      for name <- Enum.uniq(deck), Card.land?(Card.get(name)), into: MapSet.new(), do: name

    lands_in_deck = Enum.count(deck, &(&1 in land_names))

    start = %{
      dist: %{0 => 1.0},
      hand: 0,
      active: nil,
      played: false,
      lands_seen: 0,
      cards_seen: 0
    }

    view.events
    |> Enum.reverse()
    |> Enum.reduce(start, &track(&1, &2, p, land_names, lands_in_deck, length(deck)))
    |> Map.fetch!(:dist)
  end

  defp track({:turn, _, next}, t, p, _, _, _) do
    t = if t.active == p and not t.played, do: %{t | dist: %{0 => 1.0}}, else: t
    %{t | active: next, played: false}
  end

  defp track({:step, step}, t, p, _, _, _)
       when step in [:beginning_of_combat, :main2, :end] do
    if t.active == p and not t.played, do: %{t | dist: %{0 => 1.0}}, else: t
  end

  defp track({:mulligan, p}, t, p, _, _, _), do: %{t | dist: %{0 => 1.0}, hand: 0}

  defp track({:reveal, p, names}, t, p, land_names, _, _) do
    %{t | dist: %{Enum.count(names, &(&1 in land_names)) => 1.0}, hand: length(names)}
  end

  defp track({:draw, p}, t, p, _, lands_in_deck, deck_size) do
    expected = Enum.sum(for {k, w} <- t.dist, do: k * w)
    library = deck_size - t.cards_seen - t.hand

    chance =
      if library > 0,
        do: min(max(lands_in_deck - t.lands_seen - expected, 0) / library, 1.0),
        else: 0.0

    dist = shift(t.dist, fn k, w -> [{k + 1, w * chance}, {k, w * (1 - chance)}] end)
    %{t | dist: dist, hand: t.hand + 1}
  end

  defp track({:play_land, p, _, _}, t, p, _, _, _) do
    dist = t.dist |> Map.delete(0) |> shift(fn k, w -> [{k - 1, w}] end)
    dist = if dist == %{}, do: %{0 => 1.0}, else: dist

    %{
      t
      | dist: dist,
        hand: t.hand - 1,
        played: true,
        lands_seen: t.lands_seen + 1,
        cards_seen: t.cards_seen + 1
    }
  end

  defp track({:discard, p, name, _id}, t, p, land_names, _, _) do
    t = %{t | hand: t.hand - 1, cards_seen: t.cards_seen + 1}

    if name in land_names do
      dist = t.dist |> Map.delete(0) |> shift(fn k, w -> [{k - 1, w}] end)
      %{t | dist: if(dist == %{}, do: %{0 => 1.0}, else: dist), lands_seen: t.lands_seen + 1}
    else
      t
    end
  end

  # A hand shuffled into the library or exiled: nothing in it.
  defp track({:zones_to_library, p, zones}, t, p, _, _, _),
    do: if(:hand in zones, do: %{t | dist: %{0 => 1.0}, hand: 0}, else: t)

  defp track({:exile_zone, p, :hand, _}, t, p, _, _, _), do: %{t | dist: %{0 => 1.0}, hand: 0}

  # A card put on the bottom is a land with the chance a random card of the hand is.
  defp track({:bottom, p}, t, p, _, _, _) do
    h = t.hand
    dist = shift(t.dist, fn k, w -> [{k - 1, w * k / h}, {k, w * (h - k) / h}] end)
    %{t | dist: dist, hand: h - 1}
  end

  # A land searched out of their library (a fetch land): one fewer land among the hidden cards.
  defp track({:put_onto_battlefield, p, _, _}, t, p, _, _, _),
    do: %{t | lands_seen: t.lands_seen + 1, cards_seen: t.cards_seen + 1}

  defp track({:cast, p, _, _}, t, p, _, _, _),
    do: %{t | hand: t.hand - 1, cards_seen: t.cards_seen + 1}

  # A permanent returned to their hand is a known nonland card back among the hidden ones.
  defp track({:return_from_graveyard, p, _}, t, p, _, _, _),
    do: %{t | hand: t.hand + 1, cards_seen: t.cards_seen - 1}

  # 702.139a: a companion comes from outside the game.
  defp track({:companion_to_hand, p, _, _}, t, p, _, _, _),
    do: %{t | hand: t.hand + 1, cards_seen: t.cards_seen - 1}

  # 702.27a: a spell with buyback goes back to its owner's hand.
  defp track({:buyback, p, _}, t, p, _, _, _),
    do: %{t | hand: t.hand + 1, cards_seen: t.cards_seen - 1}

  # A permanent returned to their hand is a known card back among the hidden ones (a land,
  # from a bounceland, is one more land in hand).
  defp track({:leaves, p, name, _, :hand}, t, p, land_names, _, _) do
    cond do
      not Card.card?(name) ->
        t

      name in land_names ->
        dist = shift(t.dist, fn k, w -> [{k + 1, w}] end)

        %{
          t
          | dist: dist,
            hand: t.hand + 1,
            cards_seen: t.cards_seen - 1,
            lands_seen: t.lands_seen - 1
        }

      true ->
        %{t | hand: t.hand + 1, cards_seen: t.cards_seen - 1}
    end
  end

  # A spell cast with flashback comes from the graveyard, not the hand: as if it came back
  # to the hand first, then was cast (which counts it as leaving the hand).
  defp track({:flashback, p, _}, t, p, _, _, _),
    do: %{t | hand: t.hand + 1, cards_seen: t.cards_seen - 1}

  # A foretold card leaves the hand face down (702.143a), a plotted one face up (702.170a).
  defp track({action, p, _}, t, p, _, _, _) when action in [:foretell, :plot],
    do: %{t | hand: t.hand - 1, cards_seen: t.cards_seen + 1}

  defp track({:cast_from, p, _, _}, t, p, _, _, _),
    do: %{t | hand: t.hand + 1, cards_seen: t.cards_seen - 1}

  # A land searched out of their library into their hand (landcycling), revealed: it's
  # still hidden there, but certainly a land.
  defp track({:search_to_hand, p, _}, t, p, _, _, _),
    do: %{t | dist: shift(t.dist, fn k, w -> [{k + 1, w}] end), hand: t.hand + 1}

  # Cards surveilled into the graveyard come from the library, not the hand.
  defp track({:surveil, p, _kept, names}, t, p, land_names, _, _) do
    lands = Enum.count(names, &(&1 in land_names))
    %{t | lands_seen: t.lands_seen + lands, cards_seen: t.cards_seen + length(names)}
  end

  defp track(_event, t, _, _, _, _), do: t

  # Moves probability mass and renormalises.
  defp shift(dist, fun) do
    moved =
      Enum.reduce(dist, %{}, fn {k, w}, acc ->
        Enum.reduce(fun.(k, w), acc, fn {k, w}, acc -> Map.update(acc, k, w, &(&1 + w)) end)
      end)
      |> Map.reject(fn {_, w} -> w <= 0 end)

    total = Enum.sum(Map.values(moved))
    if total > 0, do: Map.new(moved, fn {k, w} -> {k, w / total} end), else: %{0 => 1.0}
  end

  @doc "P(exactly k of the `matching` cards among `drawn` from `total`)."
  def hypergeometric(total, matching, drawn, k) do
    if k > matching or drawn - k > total - matching,
      do: 0.0,
      else: binomial(matching, k) * binomial(total - matching, drawn - k) / binomial(total, drawn)
  end

  defp binomial(n, k) when k < 0 or k > n, do: 0.0

  defp binomial(n, k),
    do: Enum.reduce(1..min(k, n - k)//1, 1.0, fn i, acc -> acc * (n - min(k, n - k) + i) / i end)

  # Phased-out permanents (702.26) are seen too, though treated as though they don't exist.
  defp phased_out(view), do: view |> Map.get(:phased_out, []) |> Enum.flat_map(&elem(&1, 1))
end
