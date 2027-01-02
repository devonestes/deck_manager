defmodule Doppelgang.Determinize do
  @moduledoc """
  Builds a full game state from one player's view plus a guess at what's
  hidden from them, so an agent can play the game forward from it.

  The guess comes from card counting, as in `Doppelgang.Knowledge`: each
  player's hidden cards are their decklist minus every card of theirs that
  has been seen. The deciding player's own hidden cards are their library,
  shuffled. An opponent's hidden cards are shuffled and dealt into their
  hand (its known size) and library.

  Cards known to be in an opponent's hand, because a reveal showed them
  (`Doppelgang.Knowledge.known_in_hand/2`), are always dealt into it.

  A companion (702.139a) stays outside the game, where everyone sees it, and is one of its
  owner's hidden cards only once they have put it into their hand.

  Two things it doesn't know about: the order of cards a player put on the
  bottom after a mulligan (their own included), and anything the opponent's
  choices give away beyond how many lands they hold (below). Hidden cards get fresh
  ids, so the sampled state's ids for them don't match the real game's.
  """

  alias Doppelgang.{Card, Knowledge, Object, Player, State}

  @doc """
  A state consistent with `view`, with hidden cards dealt at random using
  `rng` (`:rand` state). `decks` maps each player to their decklist.
  Returns `{state, rng}`. Raises if a decklist can't account for what's
  been seen.

  `lands_in_hand: %{player => distribution}` deals that player a hand
  whose number of lands follows the distribution (`%{count => probability}`,
  see `Doppelgang.Knowledge.lands_in_hand/3`) instead of chance. Counts the
  hidden cards can't make are skipped; if none are possible, it's ignored.

  `hands: %{player => [name]}` gives that player exactly this hand (known
  cards included); their library is the rest of their hidden cards,
  shuffled. Raises if the hidden cards can't make that hand.
  """
  @spec sample(map, %{non_neg_integer => [String.t()]}, :rand.state(), keyword) ::
          {State.t(), :rand.state()}
  def sample(view, decks, rng, opts \\ []) do
    lands_in_hand = Keyword.get(opts, :lands_in_hand, %{})
    hands = Keyword.get(opts, :hands, %{})

    {dealt, {next_id, rng}} =
      Enum.map_reduce(view.order, {view.next_id, rng}, fn p, acc ->
        deal = if hands[p], do: {:hand, hands[p]}, else: lands_in_hand[p]
        player(view, p, Map.fetch!(decks, p), deal, acc)
      end)

    players = for {player, _} <- dealt, do: {player.id, player}
    faces = dealt |> Enum.map(&elem(&1, 1)) |> Enum.reduce(%{}, &Map.merge/2)

    battlefield = Enum.map(view.battlefield, &guessed(&1, faces))

    state = %State{
      players: Map.new(players),
      order: view.order,
      battlefield: battlefield,
      phased_out: Map.get(view, :phased_out, []),
      layered: Map.get(view, :layered, true),
      abilities_taken: Map.get(view, :abilities_taken, true),
      types_changed: Map.get(view, :types_changed, true),
      speaking: Map.get(view, :speaking),
      statics: Map.get(view, :statics),
      stack: Enum.map(view.stack, &guessed(&1, faces)),
      attackers: view.attackers,
      attack_targets: Map.get(view, :attack_targets, %{}),
      blocks: view.blocks,
      first_strikers: Map.get(view, :first_strikers, []),
      effects: view.effects,
      turn: view.turn,
      active: view.active,
      step: view.step,
      priority: view.priority,
      passed: view.passed,
      pending: view.pending,
      resume: Map.get(view, :resume),
      hiding: Map.get(view, :hiding),
      next_id: next_id,
      rng: rng,
      events: view.events,
      event_count: view.event_count,
      trigger_mark: view.trigger_mark,
      triggered: Map.get(view, :triggered, []),
      monarch: Map.get(view, :monarch),
      initiative: Map.get(view, :initiative),
      day_night: Map.get(view, :day_night),
      extra_turns: Map.get(view, :extra_turns, []),
      normal_turn: Map.get(view, :normal_turn),
      exiled_by: Map.get(view, :exiled_by, %{}),
      moment: view.moment,
      last_known: view.last_known,
      activated: view.activated,
      exhausted: Map.get(view, :exhausted, []),
      loop_offer: Map.get(view, :loop_offer),
      paint: Map.get(view, :paint, []),
      retyped: Map.get(view, :retyped, false),
      impossible: Map.get(view, :impossible, []),
      controlled: Map.get(view, :controlled, %{}),
      extra_upkeeps: Map.get(view, :extra_upkeeps, 0),
      later_upkeeps: Map.get(view, :later_upkeeps, 0),
      upkeeps_after: Map.get(view, :upkeeps_after),
      extra_beginnings: Map.get(view, :extra_beginnings, 0),
      after_beginning: Map.get(view, :after_beginning),
      minimum_deck: Map.get(view, :minimum_deck, 40),
      worths: Map.get(view, :worths, %{}),
      environment: Map.get(view, :environment),
      began: Map.get(view, :began, 0),
      restarted: Map.get(view, :restarted),
      most_turns: Map.get(view, :most_turns, 120)
    }

    {known(state, Map.get(view, :shown, []), Map.get(view, :shown_as, :library)), rng}
  end

  # The cards a choice shows the deciding player (`shown`) are really there, under their own ids, so that the choice can
  # be made in the guess too: found somewhere in a library (`:library`), looked at on top of one (`:top`), or
  # all of a revealed hand (`:hand`). Those in zones everybody sees are there anyway.
  defp known(state, [], _where), do: state

  defp known(state, shown, where) do
    there =
      for {_, p} <- state.players, o <- p.hand ++ p.library ++ p.graveyard ++ p.exile, do: o.id

    there = MapSet.new(there ++ Enum.map(state.battlefield, & &1.id))

    shown
    |> Enum.reject(&(&1.id in there))
    |> Enum.group_by(& &1.owner)
    |> Enum.reduce(state, fn {p, cards}, state ->
      State.update_player(state, p, &dealt(&1, cards, where))
    end)
  end

  defp dealt(player, cards, :hand) when length(cards) == length(player.hand) do
    names = Enum.frequencies_by(cards, & &1.card.name)
    {_, rest} = taken(player.hand ++ player.library, names)
    %{player | hand: cards, library: rest}
  end

  defp dealt(player, cards, :top) do
    {found, rest} = taken(player.library, Enum.frequencies_by(cards, & &1.card.name))
    if length(found) == length(cards), do: %{player | library: cards ++ rest}, else: player
  end

  defp dealt(player, cards, _somewhere) do
    {library, _} =
      Enum.map_reduce(player.library, cards, fn o, left ->
        case Enum.find(left, &(&1.card.name == o.card.name)) do
          nil -> {o, left}
          it -> {%{o | id: it.id}, List.delete(left, it)}
        end
      end)

    %{player | library: library}
  end

  # As many of `objects` as `names` counts, and the others.
  defp taken(objects, names) do
    {taken, rest, _} =
      Enum.reduce(objects, {[], [], names}, fn o, {taken, rest, names} ->
        name = o.card.name

        if Map.get(names, name, 0) > 0,
          do: {[o | taken], rest, Map.update!(names, name, &(&1 - 1))},
          else: {taken, [o | rest], names}
      end)

    {Enum.reverse(taken), Enum.reverse(rest)}
  end

  defp player(view, p, deck, lands_in_hand, {next_id, rng}) do
    public = view.players[p]
    hand_size = if p == view.player, do: 0, else: public.hand
    names = hidden(view, p, deck)

    # 708.5: another player's face-down permanent is one of the hidden cards, whichever.
    # 406.3: and so is a card exiled face down.
    # 708.4: and a spell cast face down.
    unknown =
      Enum.filter(
        public.exile ++ view.battlefield ++ view.stack,
        &(&1.owner == p and unknown?(&1))
      )

    down = length(unknown)

    if length(names) != public.library + hand_size + down do
      raise ArgumentError, "player #{p}'s decklist doesn't match what has been seen"
    end

    {{hand_names, library_names}, rng} =
      case lands_in_hand do
        {:hand, _} ->
          deal(names, hand_size, lands_in_hand, rng)

        _ when p == view.player ->
          # The top cards it has looked at (scry, surveil) stay on top.
          known = for o <- Map.get(view, :library_top, []), do: o.card.name
          {{hand, library}, rng} = deal(names -- known, hand_size, lands_in_hand, rng)
          {{hand, known ++ library}, rng}

        _ ->
          # Known cards go in the hand; the rest of it is dealt from the other hidden cards.
          revealed = for o <- Map.get(public, :hand_revealed, []), do: o.card.name

          known =
            if revealed != [], do: revealed, else: Knowledge.sure_in_hand(view, p, deck)

          known_lands = Enum.count(known, &Card.land?(Card.get(&1)))
          dist = lands_in_hand && shift_lands(lands_in_hand, known_lands)
          # The top card of a library played with it revealed (401.5) stays there.
          top = for o <- Map.get(public, :library_top, []), do: o.card.name
          hidden = (names -- known) -- top
          {{rest, library}, rng} = deal(hidden, hand_size - length(known), dist, rng)
          {{known ++ rest, top ++ library}, rng}
      end

    {library_names, down_names} = Enum.split(library_names, length(library_names) - down)
    dealt = Map.new(Enum.zip(for(o <- unknown, do: o.id), down_names))

    {objects, next_id} =
      Enum.map_reduce(hand_names ++ library_names, next_id, fn name, id ->
        {%Object{id: id, card: Card.get(name), owner: p, controller: p}, id + 1}
      end)

    {hand, library} =
      if p == view.player, do: {view.hand, objects}, else: Enum.split(objects, hand_size)

    # The cards seen on top of a library, or in a hand that's revealed, are those very cards: what may
    # be cast or played from there is said by their ids.
    top =
      if p == view.player,
        do: Map.get(view, :library_top, []),
        else: Map.get(public, :library_top, [])

    {over, under} = Enum.split(library, length(top))
    names = &Enum.map(&1, fn o -> o.card.name end)
    library = if names.(over) == names.(top), do: top ++ under, else: library
    hand = if Map.get(public, :hand_revealed, []) != [], do: public.hand_revealed, else: hand

    player = %Player{
      id: p,
      life: public.life,
      library: library,
      hand: hand,
      graveyard: public.graveyard,
      exile:
        for(
          o <- public.exile,
          do: if(name = dealt[o.id], do: %{o | card: Card.get(name)}, else: o)
        ),
      # 702.139a: a companion is outside the game for all to see. Another player's sideboard
      # is not, and nothing guesses at it.
      companion: Map.get(public, :companion, []),
      brought_in: Map.get(public, :brought_in, []),
      sideboard: if(p == view.player, do: Map.get(view, :sideboard, []), else: []),
      mana: public.mana,
      lands_played: public.lands_played,
      mulligans: public.mulligans,
      drew_from_empty: public.drew_from_empty,
      lost: Map.get(public, :lost, false),
      energy: Map.get(public, :energy, 0),
      creature_mana: Map.get(public, :creature_mana, %{}),
      treasure_mana: Map.get(public, :treasure_mana, %{}),
      kept_mana: Map.get(public, :kept_mana, %{}),
      combat_mana: Map.get(public, :combat_mana, %{}),
      experience: Map.get(public, :experience, 0),
      has: Map.get(public, :has, []),
      poison: Map.get(public, :poison, 0),
      rad: Map.get(public, :rad, 0),
      speed: Map.get(public, :speed),
      dungeon: Map.get(public, :dungeon),
      dungeons_completed: Map.get(public, :dungeons_completed, 0),
      speed_turn: Map.get(public, :speed_turn),
      ring: Map.get(public, :ring, 0),
      ring_bearer: Map.get(public, :ring_bearer),
      blessing: Map.get(public, :blessing, false),
      known_top: if(p == view.player, do: length(Map.get(view, :library_top, [])), else: 0)
    }

    {{player, dealt}, {next_id, rng}}
  end

  defp unknown?(%{card: %{face_down: true, original: nil}}), do: true
  defp unknown?(_object), do: false

  # What's face down is the card dealt for it.
  defp guessed(o, faces) do
    if name = faces[o.id], do: %{o | card: %{o.card | original: Card.get(name)}}, else: o
  end

  # The decklist minus every card of theirs that `view.player` has seen.
  defp hidden(view, p, deck) do
    own_hand = if p == view.player, do: view.hand, else: []

    # Not tokens, abilities or copies of spells (707.10): they aren't cards. A face (an
    # Adventure on the stack, a transformed permanent) is its whole card; a melded or merged
    # permanent is each of its cards.
    seen =
      (view.players[p].graveyard ++
         view.players[p].exile ++
         own_hand ++
         Enum.filter(view.battlefield ++ view.stack ++ phased_out(view), &(&1.owner == p)))
      |> Enum.reject(&(&1.ability != nil or &1.copy or unknown?(&1)))
      |> Enum.flat_map(&Object.card_names/1)

    counts =
      Enum.reduce(seen, Enum.frequencies(Knowledge.cards(view, p, deck)), fn name, counts ->
        Map.update(counts, name, -1, &(&1 - 1))
      end)

    if Enum.any?(counts, fn {_, n} -> n < 0 end) do
      extra = for {name, n} <- counts, n < 0, do: name

      raise ArgumentError,
            "player #{p}'s decklist doesn't match what has been seen: #{inspect(extra)}"
    end

    for {name, n} <- counts, _ <- 1..n//1, do: name
  end

  # Splits hidden cards into a hand of `size` and a shuffled library.
  defp deal(names, size, {:hand, hand}, rng) do
    library = names -- hand

    if length(hand) != size or length(library) != length(names) - size do
      raise ArgumentError, "the hidden cards can't make the hand #{inspect(hand)}"
    end

    {library, rng} = shuffle(library, rng)
    {{hand, library}, rng}
  end

  defp deal(names, size, nil, rng) do
    {shuffled, rng} = shuffle(names, rng)
    {Enum.split(shuffled, size), rng}
  end

  defp deal(names, size, lands_in_hand, rng) do
    {lands, others} = Enum.split_with(names, &Card.land?(Card.get(&1)))

    # How many lands the hand gets: from the distribution, where the hidden cards allow it.
    weights =
      for {k, weight} <- Enum.sort(lands_in_hand),
          weight > 0 and k <= size and k <= length(lands) and size - k <= length(others),
          do: {k, weight}

    if weights == [] do
      deal(names, size, nil, rng)
    else
      {u, rng} = :rand.uniform_s(rng)
      k = pick(weights, u * Enum.sum(Enum.map(weights, &elem(&1, 1))))
      {lands, rng} = shuffle(lands, rng)
      {others, rng} = shuffle(others, rng)
      {hand_lands, rest_lands} = Enum.split(lands, k)
      {hand_others, rest_others} = Enum.split(others, size - k)
      {library, rng} = shuffle(rest_lands ++ rest_others, rng)
      {{hand_lands ++ hand_others, library}, rng}
    end
  end

  # A distribution over lands in the whole hand, as one over lands in its unknown part.
  defp shift_lands(dist, known_lands) do
    for {k, w} <- dist, k >= known_lands, into: %{}, do: {k - known_lands, w}
  end

  defp pick([{k, _}], _), do: k
  defp pick([{k, w} | rest], x), do: if(x <= w, do: k, else: pick(rest, x - w))

  defp shuffle(list, rng) do
    {keyed, rng} =
      Enum.map_reduce(list, rng, fn x, rng ->
        {key, rng} = :rand.uniform_s(rng)
        {{key, x}, rng}
      end)

    {keyed |> Enum.sort_by(&elem(&1, 0)) |> Enum.map(&elem(&1, 1)), rng}
  end

  # Phased-out permanents (702.26) are seen, though treated as though they don't exist.
  defp phased_out(view), do: view |> Map.get(:phased_out, []) |> Enum.flat_map(&elem(&1, 1))
end
