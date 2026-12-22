defmodule Doppelgang.Agents.Plan do
  @moduledoc """
  A plan for the cards in hand: which land to play on each of the next few turns and which
  spells to cast on each, within that turn's mana and colours, assuming no new cards.

  Turn 0 is this turn (what the untapped lands and mana sources can pay for now), turns
  1.. the following ones with every land untapped and the lands the plan has played. A
  land that enters tapped makes nothing on the turn it's played. Every combination of land
  order and of turns for the spells is scored (hands are small, so it is searched whole):

    * a spell's card value (`Doppelgang.Rating.value/1`, general card attributes) times a
      weight that falls by turn, so what can be cast earlier is cast earlier;
    * mana used per turn, with the same weights, a little each;
    * minus mana wasted per turn (halved with a mana sink to spend it on).

  A spell that is held for the opponent's turn (an instant with a counter or pump role, or
  one with flash) costs its mana on the turn it is assigned to, but is not cast in the main
  phase; the rules agent's own timing casts it later with the mana the plan left open.

  The rules agent calls `filter/3` on its options in the main phase and `keep?/2` at the
  mulligan (agent options `plan: true`, `plan_mulligan: true`).
  """

  alias Doppelgang.{Card, Rating, State}

  @decay 0.7
  @use 0.6
  @hold 0.4
  @max_spells 6

  # What the rules agent asks at a main phase: the options without the casts and lands the
  # plan doesn't want this turn.
  def filter(view, options, config) do
    if config[:plan] and view.active == view.player and view.step in [:main1, :main2] and
         view.stack == [] do
      can_land? = Enum.any?(options, &match?({:play_land, _}, &1))

      case plan(view, Map.get(config, :plan_horizon, 3), can_land?, false, config) do
        nil ->
          options

        plan ->
          out = apply_plan(options, plan, if(config[:plan_casts], do: nil, else: :lands))

          out
      end
    else
      options
    end
  end

  defp apply_plan(options, plan, only) do
    land_ids = for {:play_land, id} <- options, do: id

    Enum.filter(options, fn
      {:play_land, id} ->
        only == :casts or plan.land == nil or plan.land not in land_ids or id == plan.land

      {:cast, id} ->
        cond do
          only == :lands or not Map.has_key?(plan.cards, id) -> true
          only == :hold -> id not in plan.hold_ids
          only == :skip -> id not in plan.skip
          true -> id not in plan.skip and id not in plan.hold_ids
        end

      _ ->
        true
    end)
  end

  @doc """
  Whether to keep the opening hand: it has 2 to 5 lands, and the plan for its first four
  turns casts spells with enough of the mana its lands make.
  """
  def keep?(view, config) do
    lands = Enum.count(view.hand, &Card.land?(&1.card))
    mulligans = view.players[view.player].mulligans

    cond do
      mulligans >= 2 -> true
      lands not in 2..5 -> false
      true -> good_curve?(view, lands, config)
    end
  end

  defp good_curve?(view, lands, config) do
    case plan(%{view | battlefield: []}, 4, true, true) do
      nil ->
        true

      plan ->
        spells = map_size(plan.cards)
        cast = plan.cast_by_turn |> List.flatten() |> length()
        used = plan.used |> Enum.sum()
        avail = plan.available |> Enum.sum()
        frac = if avail == 0, do: 0.0, else: used / avail
        cheap = plan.cast_by_turn |> Enum.take(2) |> List.flatten() |> length()

        cast >= min(Map.get(config, :plan_keep_cast, 1), spells) and
          frac >= Map.get(config, :plan_keep_use, 0.15) and
          (lands > 2 or cheap >= 1)
    end
  end

  @doc """
  The best plan for the hand in `view` over `horizon` turns, or nil with nothing to plan:
  `%{land: id | nil, skip: [id], hold_ids: [id], cards: %{id => spell}, cast_by_turn:,
  used:, available:, score:}`. `skip` are the spells not cast this turn.
  """
  def plan(view, horizon, can_land?, hypothetical \\ false, config \\ %{}) do
    me = view.player
    hand = view.hand

    spells =
      hand
      |> Enum.reject(&Card.land?(&1.card))
      |> Enum.flat_map(&spell(&1, Map.get(config, :plan_hold, true)))

    land_cards =
      for o <- hand, Card.land?(o.card), do: o

    if spells == [] and land_cards == [] do
      nil
    else
      sources = sources(view, me)

      lands_by_kind =
        land_cards |> Enum.uniq_by(&land_kind(view, &1)) |> Enum.map(&land_info(view, &1))

      spells = trim(spells, length(sources) + length(land_cards) + 1)
      sequences = land_sequences(lands_by_kind, land_cards, horizon, can_land?)

      {score, assign, seq} =
        sequences
        |> Enum.map(
          &evaluate(
            &1,
            sources,
            spells,
            horizon,
            view,
            {Map.get(config, :plan_decay, @decay), Map.get(config, :plan_use, @use)}
          )
        )
        |> Enum.max_by(&elem(&1, 0))

      build(view, score, assign, seq, spells, horizon, sources, hypothetical)
    end
  end

  ## Cards

  defp spell(o, hold?) do
    card = o.card
    cost = card.mana_cost

    if :X in cost or (card.spell == nil and not Card.permanent?(card)) do
      []
    else
      {generic, symbols} = split_cost(cost)

      [
        %{
          id: o.id,
          name: card.name,
          generic: generic,
          symbols: symbols,
          cost: generic + length(symbols),
          value: card_value(card),
          holdable: hold? and holdable?(card),
          reactive: false
        }
      ]
    end
  end

  defp split_cost(cost) do
    Enum.reduce(cost, {0, []}, fn
      n, {g, s} when is_integer(n) ->
        {g + n, s}

      :C, {g, s} ->
        {g + 1, s}

      {:phyrexian, _}, acc ->
        acc

      {:hybrid, a, b}, {g, s} when is_integer(a) ->
        {g, [[b] | s]} |> then(fn {g, s} -> {g, s} end)

      {:hybrid, a, b}, {g, s} ->
        {g, [[a, b] | s]}

      c, {g, s} when is_atom(c) ->
        {g, [[c] | s]}
    end)
  end

  defp holdable?(card),
    do:
      :flash in card.keywords or
        (Card.instant?(card) and Card.role(card) in [:counter, :pump, :trick])

  @keyword_value %{
    flying: 1.0,
    menace: 0.6,
    deathtouch: 0.8,
    lifelink: 0.6,
    first_strike: 0.6,
    double_strike: 1.2,
    trample: 0.4,
    haste: 0.4,
    hexproof: 0.6,
    vigilance: 0.2,
    indestructible: 0.8
  }

  # What the card is worth once cast, whatever it costs: a creature by its stats and
  # keywords plus the drafting rating (which reads the rest of its text), any other card by
  # that rating and a little for its size.
  defp card_value(card) do
    key = {:plan_value, card.name}

    case Process.get(key) do
      nil ->
        v = value_of(card)
        Process.put(key, v)
        v

      v ->
        v
    end
  end

  defp value_of(card) do
    rating = max(Rating.value(card), 0.2)

    if Card.creature?(card) and is_integer(card.power) and is_integer(card.toughness) do
      keywords = Enum.sum(for k <- card.keywords, do: Map.get(@keyword_value, k, 0))
      defender = if :defender in card.keywords, do: card.power, else: 0
      (0.5 + card.power - defender + 0.5 * card.toughness + keywords) / 2 + rating
    else
      rating + 0.6 * Card.mana_value(card)
    end
  end

  # The cards to plan: the ones that could be cast within the horizon at all.
  defp trim(spells, mana_max) do
    spells
    |> Enum.filter(&(&1.cost <= mana_max + 2))
    |> Enum.sort_by(&{-&1.value, &1.cost})
    |> Enum.take(@max_spells)
  end

  ## Mana

  # The colours each unit of mana the permanents give can be. `:now` ones can pay this turn.
  defp sources(view, me) do
    for o <- view.battlefield,
        o.controller == me,
        {colours, n} <- mana_of(o.card),
        _ <- 1..n do
      %{colours: colours, now: not o.tapped and not (Card.creature?(o.card) and o.summoning_sick)}
    end
  end

  defp mana_of(card) do
    for %{kind: :mana, add: add} <- Card.abilities(card), add != %{} do
      {add |> Map.keys() |> Enum.flat_map(&Doppelgang.Mana.colours_of/1),
       max(Enum.sum(Map.values(add)), 1)}
    end
    |> Enum.take(1)
  end

  defp land_info(view, o) do
    %{
      kind: land_kind(view, o),
      colours: Card.land_colours(o.card),
      tapped: State.enters_tapped?(view, view.player, o.card),
      id: o.id
    }
  end

  defp land_kind(_view, o), do: o.card.name

  ## Land orders: every ordering of the distinct land kinds in hand over the first turns.
  defp land_sequences(kinds, cards, horizon, can_land?) do
    counts = Enum.frequencies_by(cards, & &1.card.name)
    start = if can_land?, do: 0, else: 1

    seqs =
      build_seq(kinds, counts, max(horizon - start, 0))
      |> Enum.map(fn s -> List.duplicate(nil, start) ++ s end)
      |> Enum.map(&Enum.take(&1 ++ List.duplicate(nil, horizon), horizon))

    Enum.uniq(if seqs == [], do: [List.duplicate(nil, horizon)], else: seqs)
  end

  defp build_seq(_kinds, _counts, 0), do: [[]]

  defp build_seq(kinds, counts, left) do
    avail = Enum.filter(kinds, &(Map.get(counts, &1.kind, 0) > 0))

    if avail == [] do
      [[]]
    else
      for k <- avail,
          rest <- build_seq(kinds, Map.update!(counts, k.kind, &(&1 - 1)), left - 1),
          do: [k | rest]
    end
  end

  ## Scoring

  # Per turn, the mana sources: those on the battlefield (turn 0 only the ones that can pay
  # now) and the lands played so far (this turn's land only if it doesn't enter tapped).
  defp turn_sources(seq, sources, t) do
    base =
      for s <- sources, t > 0 or s.now, do: s.colours

    played =
      for {l, i} <- Enum.with_index(seq),
          l != nil,
          i <= t,
          not (i == t and l.tapped),
          do: l.colours

    base ++ played
  end

  defp evaluate(seq, sources, spells, horizon, view, {decay, use}) do
    n = length(spells)
    full = Bitwise.bsl(1, n) - 1
    indexed = Enum.with_index(spells)
    sink = if mana_sink?(view), do: 0.5, else: 1.0

    turns =
      for t <- 0..(horizon - 1) do
        src = turn_sources(seq, sources, t)
        w = :math.pow(decay, t)

        masks =
          for m <- 0..full//1, feasible?(indexed, m, src) do
            used = for {s, i} <- indexed, Bitwise.band(m, Bitwise.bsl(1, i)) != 0, do: s
            mana = used |> Enum.map(& &1.cost) |> Enum.sum()

            value =
              used
              |> Enum.map(&(&1.value * if(&1.holdable, do: @hold, else: 1.0)))
              |> Enum.sum()

            bonus =
              used |> Enum.map(&(&1.cost * if(&1.holdable, do: @hold, else: 1.0))) |> Enum.sum()

            {m, w * (value + use * bonus) - w * use / 2 * sink * (length(src) - mana), mana}
          end

        {masks, length(src)}
      end

    {score, assign} = best(turns |> Enum.map(&elem(&1, 0)), full)
    {score, assign, seq}
  end

  defp best([], _rem), do: {0.0, []}

  defp best([masks | rest], rem) do
    masks
    |> Enum.filter(fn {m, _, _} -> Bitwise.band(m, rem) == m end)
    |> Enum.map(fn {m, s, mana} ->
      {tail, assign} = best(rest, Bitwise.band(rem, Bitwise.bnot(m)))
      {s + tail, [{m, mana} | assign]}
    end)
    |> Enum.max_by(&elem(&1, 0))
  end

  defp mana_sink?(view) do
    Enum.any?(view.battlefield, fn o ->
      o.controller == view.player and
        Enum.any?(Card.abilities(o.card), &(&1.kind == :activated and not Card.land?(o.card)))
    end)
  end

  # Whether the sources can pay for all of the spells in the mask at once.
  defp feasible?(_indexed, 0, _src), do: true

  defp feasible?(indexed, m, src) do
    chosen = for {s, i} <- indexed, Bitwise.band(m, Bitwise.bsl(1, i)) != 0, do: s
    generic = chosen |> Enum.map(& &1.generic) |> Enum.sum()
    symbols = Enum.flat_map(chosen, & &1.symbols)
    length(symbols) + generic <= length(src) and pays?(symbols, src)
  end

  # Matches each coloured symbol to its own source (backtracking, the tightest first).
  defp pays?([], _src), do: true

  defp pays?(symbols, src) do
    [sym | rest] = Enum.sort_by(symbols, &length/1)

    Enum.any?(Enum.with_index(src), fn {colours, i} ->
      Enum.any?(sym, &(&1 in colours)) and pays?(rest, List.delete_at(src, i))
    end)
  end

  ## The result

  defp build(view, score, assign, seq, spells, horizon, sources, hypothetical) do
    indexed = Enum.with_index(spells)

    by_turn =
      for {{m, _mana}, _t} <- Enum.with_index(assign) do
        for {s, i} <- indexed, Bitwise.band(m, Bitwise.bsl(1, i)) != 0, do: s
      end

    now = Enum.at(by_turn, 0, [])
    cast_now = for s <- now, not s.holdable, do: s.id
    hold = for s <- now, s.holdable, do: s.id
    planned = Enum.flat_map(by_turn, & &1) |> Enum.map(& &1.id)

    land =
      case seq do
        [%{id: id} | _] when not hypothetical -> id
        _ -> nil
      end

    # A sorcery or instant that isn't scheduled now may still go this turn if the mana
    # that is left allows it: whether it's worth casting is up to the rules' targets.
    spent = now |> Enum.map(& &1.cost) |> Enum.sum()
    left = length(turn_sources(seq, sources, 0)) - spent

    skip =
      for s <- spells,
          s.id not in cast_now,
          not (s.reactive and not s.holdable and s.cost <= left),
          do: s.id

    %{
      land: land,
      skip: skip,
      hold_ids: hold,
      cards: Map.new(spells, &{&1.id, &1}),
      cast_by_turn: Enum.map(by_turn, fn l -> Enum.map(l, & &1.id) end),
      used: for({{_, mana}, _} <- Enum.with_index(assign), do: mana),
      available: for(t <- 0..(horizon - 1)//1, do: length(turn_sources(seq, sources, t))),
      planned: planned,
      score: score,
      view_turn: view.turn
    }
  end
end
