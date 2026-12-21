defmodule Doppelgang.Progress.Report do
  @moduledoc """
  The tables of `progress.md` from the raw numbers of each cycle's evaluation
  (`Doppelgang.Progress`, `progress/cycle_<N>.etf`): one table per level (overall, per stage,
  per archetype play, per archetype draft, each by archetype and by colour pair), one column per
  cycle (cycle 0 is the baseline), and the list of significant changes.

  A cell is `win% [95% interval] n=games` and, marked `^`/`v`, significantly above/below the
  previous cycle's cell, and `(b+)`/`(b-)` significantly above/below the baseline
  (`Doppelgang.Progress.Stats`). A match against the baseline or a mirror has 50% as its
  reference; the per-archetype draft table compares with the baseline's own cell.
  """

  alias Doppelgang.Progress.{Eval, Stats}

  @doc "The report data of `cycles` (the loaded cycle maps): `%{cycles, tables, jumps}`."
  def build(cycles) do
    cycles = Enum.sort_by(cycles, & &1.cycle)
    tables = tables(cycles)
    %{cycles: cycles, tables: tables, jumps: jumps(tables, cycles)}
  end

  ## Cells from raw pods

  @doc "The a-side cluster of one pod for decks passing `keep` (a function of the deck's info): `{points, games}`."
  def pod_cluster(pod, keep \\ fn _ -> true end) do
    rows =
      for {c, _r, res} <- pod.games, keep.(pod.info[c]), pts = Eval.points(res), do: pts

    {Enum.sum(rows), length(rows)}
  end

  defp overall_cell(nil), do: nil
  defp overall_cell(comp), do: comp.pods |> Enum.map(&pod_cluster/1) |> Stats.cell()

  # `%{group => cell}` and `%{group => share of the a-side decks}` by `key` (:label or :pair).
  defp group_cells(nil, _key), do: {%{}, %{}}

  defp group_cells(comp, key) do
    groups =
      comp.pods
      |> Enum.flat_map(fn pod ->
        for {seat, :a} <- pod.side, do: pod.info[seat][key]
      end)
      |> Enum.reject(&is_nil/1)

    total = max(length(groups), 1)
    counts = Enum.frequencies(groups)

    cells =
      Map.new(Map.keys(counts), fn g ->
        {g,
         comp.pods |> Enum.map(&pod_cluster(&1, fn info -> info[key] == g end)) |> Stats.cell()}
      end)

    {cells, Map.new(counts, fn {g, n} -> {g, n / total} end)}
  end

  defp mirror_cells(nil, _key), do: %{}

  defp mirror_cells(rows, key) do
    rows
    |> Enum.group_by(&Map.get(&1, key))
    |> Enum.reject(fn {g, _} -> is_nil(g) end)
    |> Map.new(fn {g, decks} ->
      clusters =
        for d <- decks,
            pts = d.results |> Enum.map(&Eval.points/1) |> Enum.reject(&is_nil/1),
            do: {Enum.sum(pts), length(pts)}

      {g, Stats.cell(clusters)}
    end)
  end

  ## Tables

  defp tables(cycles) do
    nums = Enum.map(cycles, & &1.cycle)
    comp = fn c, kind -> get_in(c, [:comparisons, kind]) end

    simple = fn name, kind ->
      %{
        name: name,
        cells: Map.new(cycles, fn c -> {c.cycle, overall_cell(comp.(c, kind))} end),
        notes: %{}
      }
    end

    baseline_cell = fn ->
      Map.new(cycles, fn c ->
        {c.cycle, if(c.cycle == 0, do: overall_cell(comp.(c, :baseline)))}
      end)
    end

    stage_rows =
      [
        {"identify (current vs current with the baseline archetype set)", :identify},
        {"draft only (baseline build and play)", :draft},
        {"build only (baseline draft and play)", :build},
        {"play only (baseline draft and build)", :play}
      ]
      |> Enum.map(fn {name, kind} ->
        row = simple.(name, kind)

        %{
          row
          | cells:
              Map.merge(
                row.cells,
                baseline_cell.() |> Enum.reject(fn {_, v} -> is_nil(v) end) |> Map.new()
              )
        }
      end)

    prev_rows =
      for stage <- Doppelgang.Progress.Pipeline.stages() do
        row = simple.("#{stage}: current vs previous cycle's champion", {:prev, stage})

        notes =
          Map.new(cycles, fn c ->
            if comp.(c, {:prev, stage}) == nil and c.cycle > 0 and
                 stage in Map.get(c, :unchanged, []),
               do: {c.cycle, "unchanged"},
               else: {c.cycle, nil}
          end)

        %{row | notes: notes}
      end

    overall = %{
      simple.("full pipeline (current vs baseline)", :overall)
      | cells:
          Map.new(cycles, fn c ->
            {c.cycle, overall_cell(comp.(c, if(c.cycle == 0, do: :baseline, else: :overall)))}
          end)
    }

    labels = rows_of(cycles, fn c -> Map.get(c, :archetypes, []) |> Enum.map(& &1.label) end)
    pairs = rows_of(cycles, fn c -> pair_names(c) end)

    play_by = fn key, names ->
      for name <- names do
        %{
          name: name,
          cells:
            Map.new(cycles, fn c ->
              cell =
                if c.cycle == 0,
                  do: Stats.fixed(0.5),
                  else: c |> Map.get(:mirror) |> mirror_cells(key) |> Map.get(name)

              {c.cycle, cell}
            end),
          notes: %{}
        }
      end
    end

    draft_by = fn key, names ->
      per_cycle =
        Map.new(cycles, fn c ->
          kind = if c.cycle == 0, do: :baseline, else: :draft
          {c.cycle, group_cells(comp.(c, kind), key)}
        end)

      for name <- names do
        %{
          name: name,
          cells: Map.new(nums, fn n -> {n, per_cycle[n] |> elem(0) |> Map.get(name)} end),
          notes:
            Map.new(nums, fn n ->
              share = per_cycle[n] |> elem(1) |> Map.get(name)
              {n, share && "share #{round(share * 100)}%"}
            end)
        }
      end
    end

    deck_names =
      rows_of(cycles, fn c ->
        d = Map.get(c, :decks) || %{}
        for kind <- [:play, :draft, :build], e <- Map.get(d, kind, []), do: e.label
      end)

    deck_mirror_by = fn field ->
      for name <- deck_names do
        %{
          name: name,
          cells:
            Map.new(cycles, fn c ->
              cell =
                if c.cycle == 0,
                  do: Stats.fixed(0.5),
                  else: c |> Map.get(field) |> mirror_cells(:deck) |> Map.get(name)

              {c.cycle, cell}
            end),
          notes: %{}
        }
      end
    end

    field_names =
      rows_of(cycles, fn c ->
        for r <- Map.get(c, :deck_field) || [], r.opp != nil, do: {r.deck, r.opp}
      end)
      |> Enum.sort()

    field_rows =
      for {deck, opp} = key <- field_names do
        %{
          name: "#{deck} vs #{opp}",
          cells:
            Map.new(cycles, fn c ->
              rows =
                for r <- Map.get(c, :deck_field) || [], {r.deck, r.opp} == key do
                  pts = r.results |> Enum.map(&Eval.points/1) |> Enum.reject(&is_nil/1)
                  {Enum.sum(pts), length(pts)}
                end

              {c.cycle, if(rows == [], do: nil, else: Stats.cell(rows))}
            end),
          notes: %{}
        }
      end

    per_cycle_deck =
      Map.new(cycles, fn c ->
        {c.cycle,
         if(c.cycle > 0, do: group_cells(comp.(c, :deck_draft), :deck), else: {%{}, %{}})}
      end)

    deck_draft_rows =
      for name <- deck_names do
        %{
          name: name,
          cells:
            Map.new(nums, fn n ->
              {n,
               if(n == 0,
                 do: Stats.fixed(0.5),
                 else: per_cycle_deck[n] |> elem(0) |> Map.get(name)
               )}
            end),
          notes:
            Map.new(nums, fn n ->
              share = per_cycle_deck[n] |> elem(1) |> Map.get(name)
              {n, share && "share #{round(share * 100)}%"}
            end)
        }
      end

    [
      %{title: "Overall", ref: :half, rows: [overall]},
      %{title: "Per stage", ref: :half, rows: stage_rows ++ prev_rows},
      %{
        title: "Per archetype: play (the same decks, current vs baseline pilot)",
        ref: :half,
        rows: play_by.(:label, labels)
      },
      %{
        title: "Per colour pair: play (the same decks, current vs baseline pilot)",
        ref: :half,
        rows: play_by.(:pair, pairs)
      },
      %{
        title:
          "Per archetype: draft (decks drafted by the current drafter, against baseline decks)",
        ref: :baseline,
        rows: draft_by.(:label, labels)
      },
      %{
        title:
          "Per colour pair: draft (decks drafted by the current drafter, against baseline decks)",
        ref: :baseline,
        rows: draft_by.(:pair, pairs)
      },
      %{
        title:
          "Per-deck play nets: current play agent (with its per-deck nets) vs baseline pilot, same decks",
        ref: :half,
        rows: deck_mirror_by.(:mirror)
      },
      %{
        title: "Per-deck play nets: per-deck net vs the shared champion, same decks",
        ref: :half,
        rows: deck_mirror_by.(:deck_mirror)
      },
      %{
        title:
          "Per-deck play nets by opponent archetype (net pilots its decks against the field; opponents piloted by the shared champion)",
        ref: :half,
        rows: field_rows
      },
      %{
        title:
          "Per-deck drafters: per-deck drafters vs the shared drafter (games with a deck of the archetype)",
        ref: :half,
        rows: deck_draft_rows
      }
    ]
    |> Enum.map(fn t ->
      %{t | rows: Enum.reject(t.rows, &empty_row?/1)}
    end)
  end

  defp empty_row?(row) do
    Enum.all?(row.cells, fn {_, v} -> v == nil end) and
      Enum.all?(row.notes, fn {_, v} -> v == nil end)
  end

  defp pair_names(c) do
    pods =
      Enum.flat_map(Map.get(c, :comparisons, %{}), fn {_, comp} -> comp.pods end) ++ []

    from_pods = for pod <- pods, {_, info} <- pod.info, do: info.pair
    from_mirror = for d <- Map.get(c, :mirror) || [], do: d.pair
    Enum.uniq(from_pods ++ from_mirror) |> Enum.sort()
  end

  # Row names in order of first appearance, across the cycles.
  defp rows_of(cycles, fun) do
    cycles |> Enum.flat_map(fun) |> Enum.uniq()
  end

  ## Jumps

  @doc false
  def jumps(tables, cycles) do
    nums = Enum.map(cycles, & &1.cycle)

    for t <- tables, row <- t.rows, {n, prev} <- Enum.zip(Enum.drop(nums, 1), nums), n >= 1 do
      cur = row.cells[n]
      before = row.cells[prev]
      base = row.cells[0]

      against_prev =
        if cur && before && prev > 0 && Stats.differs?(cur, before),
          do: [%{cycle: n, table: t.title, row: row.name, kind: :previous, from: before, to: cur}],
          else: []

      against_base =
        cond do
          cur == nil ->
            []

          t.ref == :half and Stats.off_even?(cur) ->
            [
              %{
                cycle: n,
                table: t.title,
                row: row.name,
                kind: :baseline,
                from: Stats.fixed(0.5),
                to: cur
              }
            ]

          t.ref == :baseline and base != nil and Stats.differs?(cur, base) ->
            [%{cycle: n, table: t.title, row: row.name, kind: :baseline, from: base, to: cur}]

          true ->
            []
        end

      against_prev ++ against_base
    end
    |> List.flatten()
  end

  ## Markdown

  @doc "`progress.md` for `report` (from `build/1`)."
  def markdown(env, %{cycles: cycles, tables: tables, jumps: jumps}) do
    heading = "# Progress of #{env}\n"

    legend = """
    Cycle 0 is the baseline: the generation-0 agents of every stage, frozen when the run started
    (`progress/baseline/`). Cells are win% [95% interval] and games. `^` / `v`: significantly
    above / below the previous cycle's cell; `(b+)` / `(b-)`: significantly above / below the
    baseline (50% for a match against the baseline or a mirror, the baseline's own cell for the
    draft tables). Intervals count each pod or deck as one unit, so they are wider than a plain
    count of games. All games are on a fixed evaluation set (same seeds every cycle); a cycle
    that ran out of evaluation time has fewer games (the n in the cell).
    """

    [
      heading,
      legend,
      jumps_section(jumps),
      Enum.map(tables, &table_markdown(&1, cycles)),
      deck_section(cycles),
      cycles_section(cycles),
      identity_section(cycles)
    ]
    |> List.flatten()
    |> Enum.join("\n")
  end

  defp jumps_section([]), do: "## Significant changes\n\nNone yet.\n"

  defp jumps_section(jumps) do
    by_cycle = jumps |> Enum.group_by(& &1.cycle) |> Enum.sort_by(&(-elem(&1, 0)))

    body =
      for {cycle, list} <- by_cycle do
        lines =
          list
          |> Enum.sort_by(&(-abs(&1.to.p - &1.from.p)))
          |> Enum.map(fn j ->
            delta = Float.round((j.to.p - j.from.p) * 100, 1)
            sign = if delta >= 0, do: "+", else: ""
            vs = if j.kind == :previous, do: "vs the previous cycle", else: "vs the baseline"

            "- #{short(j.table)} / #{j.row}: #{Stats.pct(j.from.p)} -> #{Stats.format(j.to)} (#{sign}#{delta} points, #{vs})"
          end)

        "### Cycle #{cycle}\n\n" <> Enum.join(lines, "\n") <> "\n"
      end

    "## Significant changes\n\n" <> Enum.join(body, "\n")
  end

  defp short(title), do: title |> String.split(" (") |> hd()

  defp table_markdown(%{rows: []} = t, _cycles), do: "## #{t.title}\n\nNo data yet.\n"

  defp table_markdown(t, cycles) do
    header = ["row" | Enum.map(cycles, &if(&1.cycle == 0, do: "baseline", else: "c#{&1.cycle}"))]

    lines =
      for row <- t.rows do
        cells =
          for c <- cycles do
            cell = row.cells[c.cycle]
            note = row.notes[c.cycle]
            text = if cell, do: cell_text(t, row, cell, c.cycle, cycles), else: note || "-"
            if cell && note, do: text <> " " <> note, else: text
          end

        [row.name | cells]
      end

    "## #{t.title}\n\n" <>
      Enum.join(
        [
          "| " <> Enum.join(header, " | ") <> " |",
          "|" <> String.duplicate("---|", length(header)),
          Enum.map(lines, &("| " <> Enum.join(&1, " | ") <> " |"))
        ]
        |> List.flatten(),
        "\n"
      ) <> "\n"
  end

  defp cell_text(t, row, cell, n, cycles) do
    nums = Enum.map(cycles, & &1.cycle)
    prev = Enum.at(nums, Enum.find_index(nums, &(&1 == n)) - 1)
    before = if n > 0 and prev != nil, do: row.cells[prev]
    base = row.cells[0]

    mark =
      cond do
        n == 0 -> ""
        before && Stats.differs?(cell, before) -> if cell.p > before.p, do: " ^", else: " v"
        true -> ""
      end

    base_mark =
      cond do
        n == 0 ->
          ""

        t.ref == :half and Stats.off_even?(cell) ->
          if cell.p > 0.5, do: " (b+)", else: " (b-)"

        t.ref == :baseline and base != nil and Stats.differs?(cell, base) ->
          if cell.p > base.p, do: " (b+)", else: " (b-)"

        true ->
          ""
      end

    Stats.format(cell) <> mark <> base_mark
  end

  defp cycles_section(cycles) do
    rows =
      for c <- cycles do
        champs =
          c
          |> Map.get(:champions, %{})
          |> Enum.sort()
          |> Enum.map_join(", ", fn {s, n} -> "#{s} #{n}" end)

        pods =
          c
          |> Map.get(:comparisons, %{})
          |> Enum.map_join(", ", fn {k, v} -> "#{kind_name(k)} #{length(v.pods)}" end)

        notes = c |> Map.get(:notes, []) |> Enum.join("; ")

        "| #{if c.cycle == 0, do: "baseline", else: "c#{c.cycle}"} | #{champs} | #{Map.get(c, :spent_s, 0)} s of #{Map.get(c, :budget_s, 0)} s | #{pods} | #{(Map.get(c, :mirror) || []) |> length()} | #{notes} |"
      end

    "## Evaluation per cycle\n\n| cycle | champions | time | pods per comparison | mirror decks | notes |\n|---|---|---|---|---|---|\n" <>
      Enum.join(rows, "\n") <> "\n"
  end

  defp deck_section(cycles) do
    last = cycles |> Enum.filter(&(&1.cycle > 0 and Map.get(&1, :decks))) |> List.last()

    body =
      case last do
        nil ->
          "No per-deck networks yet.\n"

        c ->
          play = Map.new(c.decks.play, &{&1.label, &1})
          draft = Map.new(c.decks.draft, &{&1.label, &1})
          build = Map.new(Map.get(c.decks, :build, []), &{&1.label, &1})

          labels =
            (Map.keys(play) ++ Map.keys(draft) ++ Map.keys(build)) |> Enum.uniq() |> Enum.sort()

          g = fn m, l ->
            if e = m[l] do
              own = Map.get(e, :own, [])

              "gen #{e.gen}, #{length(e.promotions)} promotions, " <>
                if(own == [], do: "shared nets", else: "own #{Enum.join(own, "+")}")
            else
              "-"
            end
          end

          rows =
            for l <- labels do
              parent = (play[l] || draft[l] || build[l])[:parent]
              "| #{l} | #{g.(play, l)} | #{g.(draft, l)} | #{g.(build, l)} | #{parent || "-"} |"
            end

          practice =
            for l <- labels, e = draft[l] || build[l] || play[l], Map.get(e, :practice) do
              "- #{l}: #{e.practice}"
            end

          promos =
            for {kind, m} <- [play: play, draft: draft, build: build],
                l <- labels,
                e = m[l],
                p <- e.promotions do
              "- #{kind} #{l}: generation #{p.gen}, #{p.what} (#{Stats.pct(p.mean)}, lower bound #{Stats.pct(p.low)}, #{p.pairs} pairs)"
            end

          "As of cycle #{c.cycle}. Generation 0 is the shared champion at the time the archetype's net was started; a net is promoted only on evidence.\n\n" <>
            "| archetype | play net | drafter | builder | started from |\n|---|---|---|---|---|\n" <>
            Enum.join(rows, "\n") <>
            "\n\nPractice data kept per archetype (pools reached by focused drafting against normal drafting):\n\n" <>
            if(practice == [], do: "None yet.\n", else: Enum.join(practice, "\n") <> "\n") <>
            "\nPromotions:\n\n" <>
            if(promos == [], do: "None yet.\n", else: Enum.join(promos, "\n") <> "\n")
      end

    "## Per-deck networks\n\n" <> body <> "\n" <> router_section(cycles)
  end

  defp router_section(cycles) do
    rows =
      for c <- cycles, m <- Map.get(c, :router, []) || [], m.cycle == c.cycle and c.cycle > 0 do
        pk = fn p -> m.picks[p] end

        cell = fn p ->
          s = pk.(p)

          "#{round(s.confidence * 100)}% / #{round(s.accuracy * 100)}% / " <>
            "#{round(Map.get(s, :right, 0.0) * 100)}% / #{round(Map.get(s, :wrong, 0.0) * 100)}%"
        end

        "| c#{m.cycle} | #{if m.log_loss, do: Float.round(m.log_loss * 1.0, 3), else: "-"} | #{cell.(5)} | #{cell.(10)} | #{cell.(20)} | #{m.meaningful_types} of #{m.k} | #{round(m.none_share * 100)}% |"
      end

    "## Draft router\n\nMeasured each draft turn on normal pods (held-out pods for the loss and the picks). A collapse onto a few decks shows as few types with a meaningful share of the decks.\n\n" <>
      "| cycle | held-out log loss | pick 5 (sure / right / control to the right deck / to others) | pick 10 | pick 20 | types with a meaningful share | decks of no type |\n|---|---|---|---|---|---|---|\n" <>
      if(rows == [], do: "| - | - | - | - | - | - | - |\n", else: Enum.join(rows, "\n") <> "\n")
  end

  defp kind_name({:prev, stage}), do: "prev-#{stage}"
  defp kind_name(k), do: Atom.to_string(k)

  defp identity_section(cycles) do
    lines =
      for c <- cycles, c.cycle > 0, ev <- Map.get(c, :events, []) do
        text =
          case ev do
            {:new, label} -> "new: #{label}"
            {{:split, from}, label} -> "split: #{label} (from #{from})"
            {:gone, label} -> "gone: #{label}"
            {{:merged, into}, label} -> "merged: #{label} (into #{into})"
          end

        "- #{if c.cycle == 0, do: "baseline", else: "c#{c.cycle}"}: #{text}"
      end

    "## Archetype identities\n\nEach cycle's archetypes are matched to the earlier ones by the overlap of their core cards; a name stays the same while the archetype can be followed.\n\n" <>
      if(lines == [], do: "No changes yet.\n", else: Enum.join(lines, "\n") <> "\n")
  end
end
