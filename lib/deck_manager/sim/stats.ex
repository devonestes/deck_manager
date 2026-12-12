defmodule DeckManager.Sim.Stats do
  @moduledoc """
  Aggregates simulated drafts (the records `DeckManager.Sim` writes) into cube
  analytics: win rate by color pair and by card, how often each pair gets
  drafted, and which cards bots take but never play.

  A draw (Forge's clock running out) counts half a win to each side.
  """

  @doc "Per deck name in a record: `%{name => {wins, games}}`."
  def deck_results(%{"games" => games}) do
    Enum.reduce(games, %{}, fn %{"a" => a, "b" => b, "winner" => winner}, acc ->
      acc
      |> add(a, score(winner, a))
      |> add(b, score(winner, b))
    end)
  end

  defp score(nil, _), do: 0.5
  defp score(winner, name) when winner == name, do: 1.0
  defp score(_, _), do: 0.0

  defp add(acc, name, points) do
    Map.update(acc, name, {points, 1}, fn {w, g} -> {w + points, g + 1} end)
  end

  @doc """
  Per card: `%{name => %{wins, games, decks, picked, pick_sum}}`. `wins`/`games`
  are the games of decks that maindecked it; `picked` and `pick_sum` (sum of
  overall pick numbers, 1-45) count every time a bot took it.
  """
  def card_stats(records) do
    Enum.reduce(records, %{}, fn record, acc ->
      results = deck_results(record)

      Enum.reduce(record["decks"], acc, fn deck, acc ->
        {wins, games} = Map.get(results, deck["name"], {0, 0})

        acc =
          deck["picks"]
          |> Enum.with_index(1)
          |> Enum.reduce(acc, fn {name, n}, acc ->
            update(acc, name, fn s -> %{s | picked: s.picked + 1, pick_sum: s.pick_sum + n} end)
          end)

        (deck["spells"] ++ deck["lands"])
        |> Enum.uniq()
        |> Enum.reduce(acc, fn name, acc ->
          update(acc, name, fn s ->
            %{s | wins: s.wins + wins, games: s.games + games, decks: s.decks + 1}
          end)
        end)
      end)
    end)
  end

  defp update(acc, name, fun) do
    empty = %{wins: 0, games: 0, decks: 0, picked: 0, pick_sum: 0}
    Map.update(acc, name, fun.(empty), fun)
  end

  @doc "Per color pair: `%{\"UB\" => %{decks, wins, games}}`."
  def color_stats(records) do
    Enum.reduce(records, %{}, fn record, acc ->
      results = deck_results(record)

      Enum.reduce(record["decks"], acc, fn deck, acc ->
        {wins, games} = Map.get(results, deck["name"], {0, 0})
        empty = %{decks: 0, wins: 0, games: 0}

        Map.update(acc, deck["colors"], %{empty | decks: 1, wins: wins, games: games}, fn s ->
          %{s | decks: s.decks + 1, wins: s.wins + wins, games: s.games + games}
        end)
      end)
    end)
  end

  @doc "A markdown report over all records."
  def report(cube, records) do
    ok = Enum.filter(records, &(&1["error"] == nil))
    games = Enum.flat_map(ok, & &1["games"])
    draws = Enum.count(games, &(&1["winner"] == nil))
    turns = games |> Enum.map(& &1["turns"]) |> Enum.reject(&is_nil/1)
    cards = card_stats(ok)
    played = cards |> Enum.filter(fn {_, s} -> s.games >= 20 end)

    """
    # Cube simulation: #{cube}

    #{length(ok)} drafts (#{length(records) - length(ok)} failed), #{length(games)} games, \
    #{pct(draws, max(length(games), 1))} draws, average game #{avg(turns)} turns.

    Forge's AI favours simple, proactive decks; treat these as leads to check, not verdicts.
    Win rates are per game. ± is a rough 95% interval.

    #{drafter_section(ok)}## By number of colors

    | Colors | Decks | Share | Games | Win rate |
    |---|---:|---:|---:|---:|
    #{count_rows(ok)}

    ## Color combinations

    | Colors | Decks | Share | Games | Win rate |
    |---|---:|---:|---:|---:|
    #{color_rows(ok)}

    ## Best-performing cards (maindecked, ≥20 games)

    | Card | Games | Win rate | Avg pick |
    |---|---:|---:|---:|
    #{card_rows(played, :desc)}

    ## Worst-performing cards (maindecked, ≥20 games)

    | Card | Games | Win rate | Avg pick |
    |---|---:|---:|---:|
    #{card_rows(played, :asc)}

    ## Picked but rarely played

    Cards bots draft that end up in few decks: dead picks, or cards the
    heuristic overrates.

    | Card | Times picked | Maindecked | Avg pick |
    |---|---:|---:|---:|
    #{unplayed_rows(cards)}
    """
  end

  # Only for experiments that mix drafters in one pod.
  defp drafter_section(records) do
    decks = for r <- records, d <- r["decks"], d["drafter"], do: {r, d}
    groups = decks |> Enum.map(fn {_, d} -> d["drafter"] end) |> Enum.uniq()

    if length(groups) < 2 do
      ""
    else
      rows =
        decks
        |> Enum.group_by(fn {_, d} -> d["drafter"] end)
        |> Enum.map_join("\n", fn {drafter, list} ->
          {wins, games} =
            Enum.reduce(list, {0, 0}, fn {r, d}, {w, g} ->
              {dw, dg} = Map.get(deck_results(r), d["name"], {0, 0})
              {w + dw, g + dg}
            end)

          colors = list |> Enum.map(fn {_, d} -> String.length(d["colors"]) end)
          avg_colors = Float.round(Enum.sum(colors) / length(colors), 2)

          "| #{drafter} | #{length(list)} | #{trunc(games)} | #{wr(wins, games)} | #{avg_colors} |"
        end)

      """
      ## By drafter

      Seats in the same pods drafted by the learned pick model vs the heuristic
      bots; every deck built the same way.

      | Drafter | Decks | Games | Win rate | Avg colors |
      |---|---:|---:|---:|---:|
      #{rows}

      """
    end
  end

  @doc """
  Report for `Sim.mirror/2`: each pool built by both deckbuilders, the two
  builds played against each other.
  """
  def mirror_report(cube, records) do
    seats = Enum.flat_map(records, & &1["seats"])
    played = Enum.filter(seats, &(not &1["identical"] and &1["error"] == nil))
    identical = Enum.count(seats, & &1["identical"])

    tally = fn list ->
      Enum.reduce(list, {0, 0, 0, 0}, fn seat, {mw, g, matches, mm} ->
        games = seat["games"]
        won = Enum.count(games, &(&1["winner"] == "m#{seat["seat"]}"))
        lost = Enum.count(games, &(&1["winner"] == "h#{seat["seat"]}"))
        m_match = if won > lost, do: 1, else: 0

        {mw + won + (length(games) - won - lost) / 2, g + length(games), matches + 1,
         mm + m_match}
      end)
    end

    row = fn label, list ->
      {mw, g, matches, mm} = tally.(list)
      "| #{label} | #{matches} | #{g} | #{wr(mw, g)} | #{pct(mm, matches)} |"
    end

    # Non-basic cards in one build but not the other (the larger side).
    diff = fn seat ->
      h = seat["heuristic"]["cards"]
      m = seat["model"]["cards"]
      max(length(m -- h), length(h -- m))
    end

    buckets =
      played
      |> Enum.group_by(fn seat ->
        n = diff.(seat)

        cond do
          n <= 2 -> "1-2 cards different"
          n <= 5 -> "3-5 cards different"
          true -> "6+ cards different"
        end
      end)
      |> Enum.sort()
      |> Enum.map_join("\n", fn {label, list} -> row.(label, list) end)

    colors =
      played
      |> Enum.group_by(
        &if(&1["heuristic"]["colors"] == &1["model"]["colors"],
          do: "same colors",
          else: "different colors"
        )
      )
      |> Enum.sort()
      |> Enum.map_join("\n", fn {label, list} -> row.(label, list) end)

    by_model_colors =
      played
      |> Enum.group_by(
        &"model built #{String.length(&1["model"]["colors"])} colors (heuristic #{String.length(&1["heuristic"]["colors"])})"
      )
      |> Enum.filter(fn {_, list} -> length(list) >= 20 end)
      |> Enum.sort()
      |> Enum.map_join("\n", fn {label, list} -> row.(label, list) end)

    """
    # Deckbuilder mirror: #{cube}

    Each pool from #{length(records)} drafts built twice, by the learned deck
    model and the heuristic deckbuilder, and the two builds played against each
    other (best of 3). #{length(seats)} pools; #{identical} (#{pct(identical, max(length(seats), 1))})
    built identically and not played.

    Win rate is the learned model's builds' share of games.

    | | Matches | Games | Model win rate | Model match wins |
    |---|---:|---:|---:|---:|
    #{row.("all", played)}

    ## By how different the builds are

    | | Matches | Games | Model win rate | Model match wins |
    |---|---:|---:|---:|---:|
    #{buckets}

    ## By colors

    | | Matches | Games | Model win rate | Model match wins |
    |---|---:|---:|---:|---:|
    #{colors}
    #{by_model_colors}
    """
  end

  defp color_rows(records) do
    stats = color_stats(records)
    total = stats |> Map.values() |> Enum.map(& &1.decks) |> Enum.sum()

    stats
    |> Enum.sort_by(fn {_, s} -> rate(s.wins, s.games) end, :desc)
    |> Enum.map_join("\n", fn {pair, s} ->
      "| #{if pair == "", do: "(colorless)", else: pair} | #{s.decks} | #{pct(s.decks, total)} | #{trunc(s.games)} | #{wr(s.wins, s.games)} |"
    end)
  end

  defp count_rows(records) do
    stats =
      records
      |> color_stats()
      |> Enum.group_by(fn {colors, _} -> String.length(colors) end, &elem(&1, 1))
      |> Map.new(fn {n, list} ->
        {n,
         Enum.reduce(list, %{decks: 0, wins: 0, games: 0}, fn s, acc ->
           %{decks: acc.decks + s.decks, wins: acc.wins + s.wins, games: acc.games + s.games}
         end)}
      end)

    total = stats |> Map.values() |> Enum.map(& &1.decks) |> Enum.sum()

    stats
    |> Enum.sort()
    |> Enum.map_join("\n", fn {n, s} ->
      "| #{n} | #{s.decks} | #{pct(s.decks, total)} | #{trunc(s.games)} | #{wr(s.wins, s.games)} |"
    end)
  end

  defp card_rows(played, order) do
    played
    |> Enum.sort_by(fn {_, s} -> rate(s.wins, s.games) end, order)
    |> Enum.take(25)
    |> Enum.map_join("\n", fn {name, s} ->
      "| #{name} | #{trunc(s.games)} | #{wr(s.wins, s.games)} | #{avg_pick(s)} |"
    end)
  end

  defp unplayed_rows(cards) do
    cards
    |> Enum.filter(fn {_, s} -> s.picked >= 5 end)
    |> Enum.sort_by(fn {_, s} -> s.decks / s.picked end)
    |> Enum.take(25)
    |> Enum.map_join("\n", fn {name, s} ->
      "| #{name} | #{s.picked} | #{pct(s.decks, s.picked)} | #{avg_pick(s)} |"
    end)
  end

  defp rate(_wins, 0), do: 0.0
  defp rate(wins, games), do: wins / games

  defp wr(wins, games) do
    p = rate(wins, games)
    margin = if games > 0, do: 1.96 * :math.sqrt(p * (1 - p) / games), else: 0.0
    "#{Float.round(p * 100, 1)}% ±#{Float.round(margin * 100, 0) |> trunc()}"
  end

  defp pct(_n, 0), do: "–"
  defp pct(n, total), do: "#{Float.round(n / total * 100, 1)}%"

  defp avg([]), do: "–"
  defp avg(xs), do: Float.round(Enum.sum(xs) / length(xs), 1)

  defp avg_pick(%{picked: 0}), do: "–"
  defp avg_pick(s), do: Float.round(s.pick_sum / s.picked, 1)
end
