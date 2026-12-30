defmodule Doppelgang.DeckFit do
  @moduledoc """
  Fits a deck type's own networks on its little data: the pick network (draft), the student and
  the deck value network and the card values (build), the opening hands (play). Each starts from the network it will replace (the type's own,
  or the shared one), at a low rate, and keeps the epoch that predicts held-out data best, the
  held-out pods chosen by pod (`Doppelgang.Practice.held?/1`), never by row; so a refit stays
  near its start on a few rows and is never worse on held-out data than the start. It is offered
  as a challenger only when it beats its start on the held-out data by a margin (`@margin`).

  Every function returns `{:ok, network, %{before:, after:, train:, held:}}` or `{:skip, why}`.
  """

  alias Doppelgang.{
    BuildStudent,
    Card,
    CardModel,
    DeckModel,
    DraftLoop,
    HandModel,
    HandPractice,
    PickModel,
    Workers
  }

  @margin 0.002
  # A correction per card and a hand say less about a game than a whole deck does.
  @card_margin 0.0005

  @doc """
  The pick network from `start` (nil: a fresh one, which needs more rows and must beat uniform
  picks) fitted on `train` and `held` pick rows (`Doppelgang.DraftLoop.pick_rows/2` shape) for the
  environment's `cards`. Options: `:epochs` (8), `:rate` (0.0005 from a start), `:seed`.
  """
  def pick(cards, start, train, held, opts \\ []) do
    train = Enum.filter(train, &(&1.label in &1.pack))
    held = Enum.filter(held, &(&1.label in &1.pack))
    min = if start, do: 60, else: 200

    if length(train) < min or length(held) < 15 do
      {:skip, "#{length(train)} training and #{length(held)} held-out picks are too few"}
    else
      cards = Enum.uniq_by(cards, & &1.name)
      base = if start, do: PickModel.with_cards(start, cards), else: fresh_pick(cards)
      tables = PickModel.tables(base)

      tensors = fn rows ->
        data = DraftLoop.tensors(rows, base.index)

        if Enum.any?(rows, &Map.has_key?(&1, :weight)),
          do:
            PickModel.weighed(
              data,
              base.params,
              tables,
              Enum.map(rows, &Map.get(&1, :weight, 1.0))
            ),
          else: data
      end

      {td, hd} = {tensors.(train), tensors.(held)}
      before = PickModel.loss(base.params, tables, hd)

      uniform =
        :math.log(max(Enum.sum(Enum.map(held, &length(&1.pack))) / length(held), 1.0))

      reference = if start, do: before, else: uniform
      {params, loss} = tune_pick(td, hd, tables, base.params, length(train), opts)

      if loss < reference - if(start, do: margin(train), else: 0.05) do
        {:ok, PickModel.ready(%{base | params: params}),
         %{before: reference, after: loss, train: length(train), held: length(held)}}
      else
        {:skip, "held-out loss #{r(loss)} does not beat #{r(reference)}"}
      end
    end
  end

  # Rows weighed by how a draft went have little to gain on: most of it is luck, which moves nothing.
  defp margin([%{weight: _} | _]), do: @margin / 20
  defp margin([{_, _, _, _} | _]), do: @margin / 20
  defp margin(_), do: @margin

  defp fresh_pick(cards) do
    keys = PickModel.feature_keys(cards)
    table = PickModel.table(cards, keys, %{})

    PickModel.model(
      PickModel.init(length(cards), length(hd(table.rows)), dim: 24, hidden: 32),
      table,
      keys,
      false
    )
  end

  # One epoch at a time, the best held-out epoch kept, stopping after two without gain.
  defp tune_pick(td, hd, tables, params, n, opts) do
    epochs = Keyword.get(opts, :epochs, 8)
    batch = max(min(256, div(n, 2)), 8)
    start_loss = PickModel.loss(params, tables, hd)

    {best, _cur, _bad} =
      Enum.reduce_while(1..epochs, {{params, start_loss}, params, 0}, fn e, {best, cur, bad} ->
        cur =
          PickModel.train(td, tables, 1,
            params: cur,
            rate: Keyword.get(opts, :rate, 0.0005),
            batch: batch,
            seed: Keyword.get(opts, :seed, 1) + e
          )

        l = PickModel.loss(cur, tables, hd)

        cond do
          l < elem(best, 1) - 1.0e-4 -> {:cont, {{cur, l}, cur, 0}}
          bad + 1 >= 2 -> {:halt, {best, cur, bad + 1}}
          true -> {:cont, {best, cur, bad + 1}}
        end
      end)

    best
  end

  @doc """
  The student from `start` (nil: fresh) fitted on `train` and `held` rows (`{features, in_deck?,
  pod}`). Options: `:epochs` (30), `:seed`.
  """
  def student(start, train, held, opts \\ []) do
    min = if start, do: 60, else: 200

    if length(train) < min or length(held) < 20 do
      {:skip, "#{length(train)} training and #{length(held)} held-out examples are too few"}
    else
      # A weighed row (`{features, in_deck?, pod, weight}`) moves what the student said by so much towards what was done,
      # or away from it.
      strip = fn rows ->
        for row <- rows do
          case row do
            {x, y, _} ->
              {x, y}

            {x, y, _, w} ->
              said = Doppelgang.Value.MLP.predict(start, x)
              {x, (said + w * (if(y, do: 1.0, else: 0.0) - said)) |> max(0.0) |> min(1.0)}
          end
        end
      end

      {tr, he} = {strip.(train), strip.(held)}

      new =
        BuildStudent.train(tr, he,
          start: start,
          rate: if(start, do: 0.0003, else: 0.001),
          epochs: Keyword.get(opts, :epochs, 30),
          seed: Keyword.get(opts, :seed, 1)
        )

      after_ = BuildStudent.log_loss(new, he)

      before =
        if start do
          BuildStudent.log_loss(start, he)
        else
          base = Enum.count(he, &elem(&1, 1)) / length(he)
          -(base * :math.log(base) + (1 - base) * :math.log(1 - base))
        end

      if after_ < before - margin(train),
        do: {:ok, new, %{before: before, after: after_, train: length(tr), held: length(he)}},
        else: {:skip, "held-out loss #{r(after_)} does not beat #{r(before)}"}
    end
  end

  @doc """
  The deck value network from `start` (the shared one: never nil) fitted on `games`
  (`{first deck, second deck, first won?, pod}`); held-out pods by pod. Options: `:epochs`, `:seed`.
  """
  def deck_value(start, games, opts \\ []) do
    cfg = %{epochs: Keyword.get(opts, :epochs, 12)}

    {model, _note, losses} =
      DraftLoop.train_value_report(start, [%{games: games}], cfg, Keyword.get(opts, :seed, 1),
        start: true,
        min_train: 40,
        min_held: 10
      )

    case losses do
      {lo, ln} when ln < lo - @margin and model != start ->
        {:ok, model, %{before: lo, after: ln, train: length(games), held: nil}}

      {lo, ln} ->
        {:skip, "held-out loss #{r(ln)} does not beat #{r(lo)}"}

      nil ->
        {:skip, "#{length(games)} games are too few"}
    end
  end

  @doc """
  The deck judges `judges` (`%{type => judge}`, with their card values), each carried on from ALL types' `games`
  (`%{ids:, decks:, won: 0 | 1, pod:}`), every deck read by its own type's card values. What makes a deck good is mostly the
  same for all, and a type's own five hundred games a turn are so few that its judge knew less of other games than a
  coin; what sets a type apart is where its network comes from. Held-out pods by pod, kept only if better on them:
  `%{type => {judge, note}}`. Options: `:epochs`, `:seed`, `:workers` (1: so many at once).
  """
  def deck_values(judges, games, opts \\ []),
    do: carry_on(judges, Map.keys(judges), games, opts)

  @doc "As `deck_values/3`, only for the judge of type `id`: `{judge, note}`."
  def rejudge(id, judges, games, opts \\ []), do: carry_on(judges, [id], games, opts)[id]

  defp carry_on(judges, ids, games, opts) do
    games = for g <- games, g.won in [0, 1], Enum.all?(g.ids, &judges[&1]), do: g
    {held, train} = Enum.split_with(games, &(rem(:erlang.phash2(&1.pod), 5) == 0))

    if length(train) < 40 or length(held) < 10 do
      Map.new(ids, &{&1, {judges[&1], "#{length(games)} games are too few"}})
    else
      decks = games |> Enum.flat_map(&Enum.zip(&1.ids, &1.decks)) |> Enum.uniq()
      index = decks |> Enum.with_index() |> Map.new()

      features =
        for {id, deck} <- decks do
          judge = judges[id]
          DeckModel.features(deck, judge[:ratings], [], judge[:environment])
        end

      x = Nx.tensor(features, type: :f32)
      by_row = features |> Enum.with_index() |> Map.new(fn {f, i} -> {i, f} end)

      rows = fn games ->
        for g <- games do
          [a, b] = Enum.zip(g.ids, g.decks)
          {index[a], index[b], g.won == 0}
        end
      end

      {train, held} = {rows.(train), rows.(held)}

      ids
      |> Workers.map(Keyword.get(opts, :workers, 1), fn id ->
        judge = judges[id]

        new =
          DeckModel.fit(x, train, held,
            hidden: DeckModel.units(),
            epochs: Keyword.get(opts, :epochs, 36),
            seed: Keyword.get(opts, :seed, 1),
            start: judge,
            rate: 0.0007,
            decay: 0.01
          )

        loss = &DeckModel.evaluate(&1, by_row, held).log_loss
        {before, now} = {loss.(judge), loss.(new)}

        if now < before - @margin,
          do: {id, {Map.merge(judge, new), "#{r(before)} -> #{r(now)}"}},
          else: {id, {judge, "as they were"}}
      end)
      |> Map.new()
    end
  end

  # How strongly a card's correction is pulled to where it started, by what predicts held-out games.
  @pulls [30.0, 100.0, 300.0, 1000.0, 3000.0]

  @doc """
  The card values from `start` (a `Doppelgang.CardModel` with the type's cards as its `offsets`)
  corrected by the games of the type's decks: `train` and `held` are practice pods
  (`%{decks:, games:}`, the type's decks and the games `{first, second, first won?, pod}`). Only the
  corrections of the type's own cards move, each by what its presence did to the results beyond
  what both decks' cards promised; the opponents' cards count as `shared` values them.
  """
  def card_value(start, shared, train, held, opts \\ []) do
    names = start.offsets |> Map.keys() |> Enum.sort()
    index = names |> Enum.with_index() |> Map.new()
    {tr, he} = {card_rows(train, start, shared, index), card_rows(held, start, shared, index)}

    if length(tr) < Keyword.get(opts, :min_train, 80) or
         length(he) < Keyword.get(opts, :min_held, 20) or names == [] do
      {:skip, "#{length(tr)} training and #{length(he)} held-out games are too few"}
    else
      none = Nx.broadcast(Nx.tensor(0.0, type: :f64), {length(names)})
      {x, off, y} = card_tensors(tr)
      held_out = card_tensors(he)
      before = card_loss(none, held_out)

      {after_, delta} =
        @pulls
        |> Enum.map(fn pull ->
          d = correct(x, off, y, pull)
          {card_loss(d, held_out), d}
        end)
        |> Enum.min_by(&elem(&1, 0))

      if after_ < before - Keyword.get(opts, :margin, @card_margin) do
        moved = names |> Enum.zip(Nx.to_flat_list(delta)) |> Map.new()

        {:ok, %{start | offsets: Map.new(start.offsets, fn {n, o} -> {n, o + moved[n]} end)},
         %{before: before, after: after_, train: length(tr), held: length(he)}}
      else
        {:skip, "held-out loss #{r(after_)} does not beat #{r(before)}"}
      end
    end
  end

  # `{[card index => count of own minus own opponent], what the values promise, won}` per game.
  defp card_rows(pods, start, shared, index) do
    games = for p <- pods, {a, b, won, _} <- p.games, do: {a, b, won, a in p.decks, b in p.decks}
    names = games |> Enum.flat_map(fn {a, b, _, _, _} -> a ++ b end) |> Enum.uniq()
    cards = for n <- names, Card.card?(n), c = Card.get(n), not Card.land?(c), do: c
    {own, base} = {worth(start, cards), worth(shared, cards)}
    play = start.params |> elem(4) |> Nx.to_flat_list() |> hd()

    sum = fn deck, mine? ->
      deck |> Enum.map(&Map.get(if(mine?, do: own, else: base), &1, 0.0)) |> Enum.sum()
    end

    for {a, b, won, a?, b?} <- games do
      x =
        %{}
        |> count(if(a?, do: a, else: []), 1.0, index)
        |> count(if(b?, do: b, else: []), -1.0, index)

      {x, map_size(index), sum.(a, a?) - sum.(b, b?) + play, if(won, do: 1.0, else: 0.0)}
    end
  end

  defp worth(_model, []), do: %{}

  defp worth(model, cards),
    do:
      cards
      |> Enum.map(& &1.name)
      |> Enum.zip(model |> CardModel.predict(cards) |> Nx.to_flat_list())
      |> Map.new()

  defp count(x, deck, by, index) do
    for n <- deck, i = index[n], reduce: x do
      acc -> Map.update(acc, i, by, &(&1 + by))
    end
  end

  defp card_tensors(rows) do
    f64 = &Nx.tensor(&1, type: :f64)

    {f64.(for {x, n, _, _} <- rows, do: for(i <- 0..(n - 1), do: Map.get(x, i, 0.0))),
     f64.(for {_, _, off, _} <- rows, do: off), f64.(for {_, _, _, y} <- rows, do: y)}
  end

  # Newton's method on the penalised logistic loss; a handful of steps settle it.
  defp correct(x, off, y, pull) do
    n = Nx.axis_size(x, 1)
    ridge = Nx.multiply(Nx.eye(n, type: :f64), pull)

    Enum.reduce(1..8, Nx.broadcast(Nx.tensor(0.0, type: :f64), {n}), fn _, d ->
      p = Nx.sigmoid(Nx.add(off, Nx.dot(x, d)))
      w = Nx.multiply(p, Nx.subtract(1.0, p))
      hessian = Nx.add(Nx.dot(Nx.transpose(x), Nx.multiply(x, Nx.new_axis(w, 1))), ridge)
      slope = Nx.subtract(Nx.dot(Nx.transpose(x), Nx.subtract(y, p)), Nx.multiply(d, pull))
      Nx.add(d, Nx.LinAlg.solve(hessian, slope))
    end)
  end

  defp card_loss(d, {x, off, y}) do
    p = off |> Nx.add(Nx.dot(x, d)) |> Nx.sigmoid() |> Nx.clip(1.0e-6, 1.0 - 1.0e-6)
    right = Nx.multiply(y, Nx.log(p))
    wrong = Nx.multiply(Nx.subtract(1.0, y), Nx.log(Nx.subtract(1.0, p)))
    right |> Nx.add(wrong) |> Nx.mean() |> Nx.negate() |> Nx.to_number()
  end

  @doc """
  The opening-hand network from `start` carried on from `games` games of `decks` (the type's)
  against `field` (lists of card names), played by `agent`, in which hands are also kept and sent
  back against its judgement (`Doppelgang.HandPractice`). Judged on hands of games left out.
  """
  def hand_value(start, decks, field, agent, games, opts \\ []) do
    start = HandModel.widen(start)
    records = HandPractice.games(decks, field, games, Keyword.put(opts, :agent, agent))

    rows =
      HandPractice.rows(records, decks, field,
        sides: [:deck],
        agents: %{deck: agent, opponent: Keyword.get(opts, :opponent_agent, agent)}
      )

    {tr, he, te} = {rows[:train] || [], rows[:held] || [], rows[:test] || []}

    if length(tr) < 60 or length(he) < 8 or length(te) < 8 do
      {:skip, "#{length(tr)} hands are too few"}
    else
      new = HandModel.fit(tr, he, start: start, rate: 0.0003, epochs: 20)
      # The hands the fit chose its epoch by and those it never saw: too few to waste either.
      {before, after_} = {HandModel.log_loss(start, he ++ te), HandModel.log_loss(new, he ++ te)}

      if after_ < before - @card_margin,
        do:
          {:ok, new, %{before: before, after: after_, train: length(tr), held: length(he ++ te)}},
        else: {:skip, "held-out loss #{r(after_)} does not beat #{r(before)}"}
    end
  end

  @doc "As `hand_value/6`, from hands of games already played: `train` and `held` are `{features, won}`."
  def hands(_start, train, held) when length(train) < 60 or length(held) < 12,
    do: {:skip, "#{length(train)} hands are too few"}

  def hands(start, train, held) do
    start = HandModel.widen(start)
    new = HandModel.fit(train, held, start: start, rate: 0.0003, epochs: 20)
    {before, after_} = {HandModel.log_loss(start, held), HandModel.log_loss(new, held)}

    if after_ < before - @card_margin,
      do: {:ok, new, %{before: before, after: after_, train: length(train), held: length(held)}},
      else: {:skip, "held-out loss #{r(after_)} does not beat #{r(before)}"}
  end

  defp r(x), do: Float.round(x * 1.0, 4)
end
