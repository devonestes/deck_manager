defmodule Doppelgang.RouterWatch do
  @moduledoc """
  Watching the draft router (`Doppelgang.DraftRouter`) so a collapse onto a few decks is visible.
  Each draft turn measures it on normal pods (`measure/4`, through the router's interface only)
  and keeps the numbers per cycle in `<cycle_dir>/decknets/router_watch.etf` (`record/3`),
  which `Doppelgang.Progress` shows in progress.md.

  Measured on the newest quarter of the pods, which `Doppelgang.DraftRouter.fine_tune/3` holds
  out: the log loss, and at picks 5, 10 and 20 the top type's mean chance (`confidence`), how
  often it is the finished deck's (`accuracy`), and how much of the pick went to the finished
  deck's own networks and to other types' (`right`, `wrong`; the rest is the shared drafter's).
  Over all the pods: how many types got a meaningful share (at least half the even share) of
  the decks.
  """

  alias Doppelgang.{DeckNets, DraftRouter}

  @picks [5, 10, 20]
  @no_pick %{n: 0, confidence: 0.0, accuracy: 0.0}

  @doc """
  `seats` is `[%{pod:, packs: [[names]], picks: [names], deck: names}]` from normal pods; `table` the
  archetype table. `router` may be nil (the mixture rule).
  """
  def measure(router, table, seats, opts \\ []) do
    k = table.k
    cards_total = Keyword.get(opts, :cards_total, 45)
    table = DraftRouter.prepare(table)
    labelled = for s <- seats, do: Map.put(s, :label, label(table, s.deck))

    counts = labelled |> Enum.map(& &1.label) |> Enum.frequencies()
    total = max(length(labelled), 1)
    shares = for i <- 0..(k - 1), do: Map.get(counts, i, 0) / total
    meaningful = Enum.count(shares, &(&1 >= 0.5 / max(k, 1)))

    pods = labelled |> Enum.map(& &1.pod) |> Enum.uniq() |> Enum.sort()
    held_pods = Enum.take(pods, -max(div(length(pods), 4), 1))
    held = Enum.filter(labelled, &(&1.pod in held_pods))

    rows =
      Enum.flat_map(
        held,
        &DraftRouter.rows(table, &1.packs, &1.picks, &1.deck, cards_total: cards_total)
      )

    scored =
      if rows == [], do: %{logloss: nil, by_pick: %{}}, else: DraftRouter.evaluate(router, rows)

    control = Enum.map(held, &control(router, table, &1, cards_total))

    by_pick =
      Map.new(@picks, fn p ->
        shares = for c <- control, s = c[p], do: s
        n = max(length(shares), 1)

        {p,
         scored.by_pick
         |> Map.get(p, @no_pick)
         |> Map.take([:n, :confidence, :accuracy])
         |> Map.merge(%{
           right: Enum.sum(Enum.map(shares, &elem(&1, 0))) / n,
           wrong: Enum.sum(Enum.map(shares, &elem(&1, 1))) / n
         })}
      end)

    %{
      k: k,
      seats: length(labelled),
      held_seats: length(held),
      held_picks: length(rows),
      log_loss: scored.logloss,
      picks: by_pick,
      type_shares: shares,
      none_share: Map.get(counts, k, 0) / total,
      meaningful_types: meaningful
    }
  end

  # `%{pick => {own networks of the finished deck's type, of other types}}`, the shares of the pick.
  defp control(router, table, s, cards_total) do
    {shares, _} =
      s.packs
      |> Enum.zip(s.picks)
      |> Enum.with_index(1)
      |> Enum.map_reduce({DraftRouter.new_state(table, cards_total: cards_total), []}, fn
        {{pack, pick}, i}, {state, pool} ->
          state = DraftRouter.see(state, pack)

          share =
            if i in @picks do
              %{types: ws} = DraftRouter.weights(router, state, pool)
              right = if s.label == table.k, do: 0.0, else: Enum.at(ws, s.label)
              {right, Enum.sum(ws) - right}
            end

          {{i, share}, {state, [pick | pool]}}
      end)

    Map.new(shares)
  end

  # The type index of a deck, or `k` for none.
  defp label(table, deck) do
    {i, share} = DeckNets.top(%{table: table}, deck)
    if share >= DeckNets.min_share(), do: i, else: table.k
  end

  ## Keeping

  @doc "Notes a cycle's measurement (replacing that cycle's earlier one)."
  def record(cycle_dir, cycle, result) do
    file = file(cycle_dir)
    kept = Enum.reject(history(cycle_dir), &(&1.cycle == cycle))
    File.mkdir_p!(Path.dirname(file))
    File.write!(file, :erlang.term_to_binary(kept ++ [Map.put(result, :cycle, cycle)]))
  end

  @doc "Every cycle's measurement, oldest first."
  def history(cycle_dir) do
    file = file(cycle_dir)
    if File.exists?(file), do: file |> File.read!() |> :erlang.binary_to_term(), else: []
  rescue
    _ -> []
  end

  defp file(cycle_dir), do: Path.join([cycle_dir, "decknets", "router_watch.etf"])

  @doc "One line: held-out loss, confidence and accuracy at picks 5/10/20, and how many types got drafts."
  def describe(m) do
    f = fn x -> if x == nil, do: "-", else: Float.round(x * 1.0, 3) end
    pct = fn x -> "#{round(x * 100)}%" end

    picks =
      Enum.map_join(@picks, ", ", fn p ->
        s = m.picks[p]

        "pick #{p}: #{pct.(s.confidence)} sure, #{pct.(s.accuracy)} right, control " <>
          "#{pct.(s.right)} to the right deck and #{pct.(s.wrong)} to others (#{s.n})"
      end)

    "router held-out log loss #{f.(m.log_loss)} over #{m.held_picks} picks; #{picks}; " <>
      "#{m.meaningful_types} of #{m.k} types got a meaningful share of the decks (none: #{pct.(m.none_share)})"
  end
end
