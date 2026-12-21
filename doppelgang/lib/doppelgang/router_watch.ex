defmodule Doppelgang.RouterWatch do
  @moduledoc """
  Watching the draft router (`Doppelgang.DraftRouter`) so a collapse onto a few decks is visible.
  Each draft turn measures it on normal pods (`measure/4`, through the router's interface only)
  and keeps the numbers per cycle in `<cycle_dir>/decknets/router_watch.etf` (`record/3`),
  which `Doppelgang.Progress` shows in progress.md.

  Measured on held-out pods (a fifth, chosen by pod): the log loss of the chance the router gave
  the type of the deck the seat ended with (or "unclear" for none), the mean confidence (the top
  type's chance) and the accuracy of the top type at picks 5, 10 and 20; and over all the pods,
  how many types got a meaningful share (at least half the even share) of the decks.
  """

  alias Doppelgang.{DeckNets, DraftRouter}

  @picks [5, 10, 20]

  @doc """
  `seats` is `[%{pod:, packs: [[names]], picks: [names], deck: names}]` from normal pods; `table` the
  archetype table. `router` may be nil (the mixture rule).
  """
  def measure(router, table, seats, opts \\ []) do
    k = table.k
    cards_total = Keyword.get(opts, :cards_total, 45)
    colours = DeckNets.type_colours(table)
    labelled = for s <- seats, do: Map.put(s, :label, label(table, s.deck))

    counts = labelled |> Enum.map(& &1.label) |> Enum.frequencies()
    total = max(length(labelled), 1)
    shares = for i <- 0..(k - 1), do: Map.get(counts, i, 0) / total
    meaningful = Enum.count(shares, &(&1 >= 0.5 / max(k, 1)))

    held = Enum.filter(labelled, &(rem(:erlang.phash2(&1.pod), 5) == 0))

    rows =
      for s <- held, row <- replay(router, table, s, cards_total, colours), do: row

    loss =
      if rows == [], do: nil, else: Enum.sum(Enum.map(rows, & &1.loss)) / length(rows)

    by_pick =
      Map.new(@picks, fn p ->
        rs = Enum.filter(rows, &(&1.pool == p))
        n = max(length(rs), 1)

        {p,
         %{
           n: length(rs),
           confidence: Enum.sum(Enum.map(rs, & &1.top)) / n,
           accuracy: Enum.count(rs, & &1.ok) / n
         }}
      end)

    %{
      k: k,
      seats: length(labelled),
      held_seats: length(held),
      held_picks: length(rows),
      log_loss: loss,
      picks: by_pick,
      type_shares: shares,
      none_share: Map.get(counts, k, 0) / total,
      meaningful_types: meaningful
    }
  end

  defp replay(router, table, s, cards_total, colours) do
    state0 = DraftRouter.new_state(table, cards_total: cards_total, colours: colours)
    k = table.k

    {rows, _} =
      s.packs
      |> Enum.zip(s.picks)
      |> Enum.with_index()
      |> Enum.map_reduce({state0, []}, fn {{pack, pick}, i}, {state, pool} ->
        state = DraftRouter.see(state, pack)
        %{types: ps, unclear: u} = DraftRouter.probabilities(router, state, pool)
        p = if s.label == k, do: u, else: Enum.at(ps, s.label)
        top = Enum.max(ps)
        guess = ps |> Enum.with_index() |> Enum.max() |> elem(1)
        guess = if u > top, do: k, else: guess

        {%{pool: i, loss: -:math.log(max(p, 1.0e-6)), top: top, ok: guess == s.label},
         {state, [pick | pool]}}
      end)

    rows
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
      Enum.map_join([5, 10, 20], ", ", fn p ->
        s = m.picks[p]
        "pick #{p}: #{pct.(s.confidence)} sure, #{pct.(s.accuracy)} right (#{s.n})"
      end)

    "router held-out log loss #{f.(m.log_loss)} over #{m.held_picks} picks; #{picks}; " <>
      "#{m.meaningful_types} of #{m.k} types got a meaningful share of the decks (none: #{pct.(m.none_share)})"
  end
end
