defmodule Mix.Tasks.Doppelgang.ArchetypeModel do
  @shortdoc "Trains the archetype network on 17Lands decks and writes the model and report"
  @moduledoc """
  Data from 17lands.com, CC BY 4.0.

      mix doppelgang.archetype_model train FDN
      mix doppelgang.archetype_model train FDN --k 20 --mode weighted --epochs 30 --sharp 0.5
      mix doppelgang.archetype_model sweep FDN --ks 8,10,12,14,16,20 --seeds 3

  Both read `data/17lands/<set>_decks.etf` (`mix doppelgang.seventeen_lands load <SET>`), and
  `train` also `<set>_picks.etf` for the "plays when available" rates. `train` fits
  `Doppelgang.ArchetypeModel` (`--k` archetypes; `--mode` `weighted` (default: decks weighted
  by wins, top players' decks double), `all` or `top`; `--sharp` the penalty on a deck's
  mixture entropy, which makes a deck mostly one archetype), then writes
  `priv/archetype_models/<set>.etf` (see `Doppelgang.ArchetypeModel.load/1`) and
  `data/17lands/<set>_archetypes.etf` and `.txt` (archetypes, held-out evaluation, the check
  against the owner's descriptions).

  `sweep` trains `--seeds` models per `--ks` and prints held-out log-likelihood, stability
  across seeds (archetypes matched by card overlap), how peaked the decks' mixtures are, and
  the K the rule picks: the largest K whose stability is at least 0.8 and whose gain in
  held-out log-likelihood per card over the next smaller K is at least 0.002 per added
  archetype. The owner's labels play no part in it.
  """

  use Mix.Task

  alias Doppelgang.ArchetypeModel
  alias Doppelgang.ArchetypeModel.Report

  @impl true
  def run(args) do
    {opts, [command, set | _], _} =
      OptionParser.parse(args,
        strict: [
          dir: :string,
          k: :integer,
          ks: :string,
          mode: :string,
          epochs: :integer,
          seed: :integer,
          seeds: :integer,
          sharp: :float
        ]
      )

    Mix.Task.run("app.config")
    Application.ensure_all_started(:doppelgang)
    dir = Keyword.get(opts, :dir, "data/17lands")
    name = String.downcase(set)
    raw = dir |> Path.join("#{name}_decks.etf") |> File.read!() |> :erlang.binary_to_term()

    case command do
      "train" -> train(raw, name, dir, opts)
      "sweep" -> sweep(raw, name, opts)
      other -> Mix.raise("unknown command #{inspect(other)}; train or sweep")
    end
  end

  defp options(opts, name) do
    mode =
      case Keyword.get(opts, :mode, "weighted") do
        "weighted" -> :weighted
        "all" -> :all
        "top" -> :top
        other -> Mix.raise("unknown mode #{inspect(other)}")
      end

    [
      set: name,
      k: Keyword.get(opts, :k, 20),
      mode: mode,
      epochs: Keyword.get(opts, :epochs, 30),
      seed: Keyword.get(opts, :seed, 1),
      lam_sharp: Keyword.get(opts, :sharp, 0.5)
    ]
  end

  defp train(raw, name, dir, opts) do
    picks = dir |> Path.join("#{name}_picks.etf") |> File.read!() |> :erlang.binary_to_term()
    result = Report.run(raw, Keyword.put(options(opts, name), :picks, picks))
    eval = Report.evaluate(result)
    model = result.model
    check = Report.owner_check(model.archetypes)
    dom = Report.dominance(result, result.held_rows)
    text = header(eval, check, model, dom) <> "\n" <> Report.format(model.archetypes)

    path = ArchetypeModel.save(model)
    File.write!(Path.join(dir, "#{name}_archetypes.txt"), text)

    File.write!(
      Path.join(dir, "#{name}_archetypes.etf"),
      :erlang.term_to_binary(%{
        archetypes: model.archetypes,
        eval: eval,
        k: model.k,
        dominance: dom
      })
    )

    IO.puts(header(eval, check, model, dom))
    IO.puts("model #{path}; report #{Path.join(dir, "#{name}_archetypes.txt")}")
  end

  defp sweep(raw, name, opts) do
    ks =
      opts
      |> Keyword.get(:ks, "8,10,12,14,16,20")
      |> String.split(",")
      |> Enum.map(&String.to_integer/1)

    seeds = Keyword.get(opts, :seeds, 3)

    rows =
      for k <- ks do
        runs =
          for seed <- 1..seeds do
            result =
              Report.run(
                raw,
                options(opts |> Keyword.put(:k, k) |> Keyword.put(:seed, seed), name)
                |> Keyword.put(:summarise, false)
              )

            {result, Report.evaluate(result, baselines: false),
             Report.dominance(result, result.held_rows)}
          end

        [{first, _, _} | rest] = runs
        f = first.vocab.matrix

        stability =
          for {other, _, _} <- rest,
              do: Report.similarity(first.model.params, other.model.params, f)

        lls = for {_, e, _} <- runs, do: elem(e.all.model, 0)
        doms = for {_, _, d} <- runs, do: d

        row = %{
          k: k,
          ll: mean(lls),
          stability: mean(stability),
          median_top: mean(for d <- doms, do: d.all_quantiles |> Enum.at(2) |> elem(1)),
          dominant: mean(for d <- doms, do: d.dominant_share),
          matching: mean(for d <- doms, do: d.matching_share)
        }

        IO.puts(
          "k=#{k}: held-out ll/card #{r(row.ll)}, stability #{r(row.stability)}, median top weight #{r(row.median_top)}, " <>
            "top two-colour decks with a dominant archetype #{r(row.dominant)}, of the colour pair #{r(row.matching)}"
        )

        row
      end

    IO.puts("chosen K: #{choose(rows)}")
  end

  defp choose(rows) do
    rows
    |> Enum.chunk_every(2, 1)
    |> Enum.filter(fn
      [prev, row] -> row.stability >= 0.8 and (row.ll - prev.ll) / (row.k - prev.k) >= 0.002
      [_] -> false
    end)
    |> Enum.map(fn [_, row] -> row.k end)
    |> List.last()
    |> Kernel.||(hd(rows).k)
  end

  defp mean(list), do: Enum.sum(list) / length(list)
  defp r(x), do: Float.round(x * 1.0, 3)

  defp ll({x, _}), do: Float.round(x, 4)

  defp header(eval, check, model, dom) do
    rows =
      for {label, key} <- [
            all: "all held-out decks",
            top_pairs: "held-out top players' two-colour decks"
          ] do
        e = eval[label]

        "#{key} (#{elem(e.model, 1)}): model #{ll(e.model)} (perplexity #{perplexity(e.model)}), " <>
          "k-means types #{ll(e.kmeans)}, colour-pair frequencies #{ll(e.pair)}, " <>
          "overall frequencies #{ll(e.unigram)}"
      end

    table =
      for {pair, text, a, hits, rank} <- check do
        found =
          if a,
            do: "##{a.id} #{a.name}, #{Float.round(a.share * 100, 1)}% of decks",
            else: "no archetype"

        ok = if hits != [], do: "YES", else: "no"
        keys = Enum.map_join(hits, " ", fn {_, m} -> Atom.to_string(m) end)
        "#{pair} (#{text}): #{ok} -- #{found}; matched #{keys} (first at rank #{inspect(rank)})"
      end

    q = fn list -> Enum.map_join(list, " ", fn {p, x} -> "p#{round(p * 100)}=#{r(x)}" end) end

    "archetypes: #{model.k}; held-out log-likelihood per card\n" <>
      Enum.join(rows, "\n") <>
      "\ntop archetype weight per deck (held-out): all #{q.(dom.all_quantiles)}; top players' two-colour #{q.(dom.top_pair_quantiles)}\n" <>
      "top players' two-colour decks (#{dom.top_pair_decks}) with a dominant archetype (>= 0.6): #{r(dom.dominant_share)}, of their colour pair: #{r(dom.matching_share)}\n" <>
      "owner check\n" <> Enum.join(table, "\n") <> "\n"
  end

  defp perplexity({x, _}), do: Float.round(:math.exp(-x), 1)
end
