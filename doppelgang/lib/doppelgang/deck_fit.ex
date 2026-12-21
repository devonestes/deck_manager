defmodule Doppelgang.DeckFit do
  @moduledoc """
  Fits a deck type's own networks on its little data: the pick network (draft), the student and
  the deck value network (build). Each starts from the network it will replace (the type's own,
  or the shared one), at a low rate, and keeps the epoch that predicts held-out data best, the
  held-out pods chosen by pod (`Doppelgang.Practice.held?/1`), never by row; so a refit stays
  near its start on a few rows and is never worse on held-out data than the start. It is offered
  as a challenger only when it beats its start on the held-out data by a margin (`@margin`).

  Every function returns `{:ok, network, %{before:, after:, train:, held:}}` or `{:skip, why}`.
  """

  alias Doppelgang.{BuildStudent, DraftLoop, PickModel}

  @margin 0.002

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
      td = DraftLoop.tensors(train, base.index)
      hd = DraftLoop.tensors(held, base.index)
      before = PickModel.loss(base.params, tables, hd)

      uniform =
        :math.log(max(Enum.sum(Enum.map(held, &length(&1.pack))) / length(held), 1.0))

      reference = if start, do: before, else: uniform
      {params, loss} = tune_pick(td, hd, tables, base.params, length(train), opts)

      if loss < reference - if(start, do: @margin, else: 0.05) do
        {:ok, PickModel.ready(%{base | params: params}),
         %{before: reference, after: loss, train: length(train), held: length(held)}}
      else
        {:skip, "held-out loss #{r(loss)} does not beat #{r(reference)}"}
      end
    end
  end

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
  pod}`). Options: `:epochs` (30), `:rate` (0.001 from a start), `:seed`.
  """
  def student(start, train, held, opts \\ []) do
    min = if start, do: 60, else: 200

    if length(train) < min or length(held) < 20 do
      {:skip, "#{length(train)} training and #{length(held)} held-out examples are too few"}
    else
      strip = fn rows -> for {x, y, _} <- rows, do: {x, y} end
      {tr, he} = {strip.(train), strip.(held)}

      new =
        BuildStudent.train(tr, he,
          start: start,
          rate: if(start, do: 0.001, else: 0.003),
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

      if after_ < before - @margin,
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

  defp r(x), do: Float.round(x * 1.0, 4)
end
