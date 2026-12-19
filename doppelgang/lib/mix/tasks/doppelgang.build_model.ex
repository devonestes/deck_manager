defmodule Mix.Tasks.Doppelgang.BuildModel do
  @shortdoc "Trains the archetype-conditioned deck building model on 17Lands decks"
  @moduledoc """
  Data from 17lands.com, CC BY 4.0.

      mix doppelgang.build_model train FDN [--epochs 6] [--dim 24] [--hidden 48]
      mix doppelgang.build_model eval FDN [--n 500]

  `train` reads `data/17lands/<set>_decks.etf` and `<set>_picks.etf` (see `mix
  doppelgang.seventeen_lands`), pairs each top drafter's final pool with the deck built
  (`Doppelgang.BuildModel.Data`, cached in `<set>_build.etf`), fits `Doppelgang.BuildModel`
  and writes `priv/build_models/<set>.etf`. `eval` builds `--n` held-out drafts' pools with
  the model and with `Doppelgang.Deckbuilder`'s plain builder and compares each with the
  human deck: Jaccard overlap of the non-land cards, the human's cards left out, whether the
  colours match, and the land count.
  """

  use Mix.Task

  alias Doppelgang.{ArchetypeModel, BuildModel, Card, Cube, Deckbuilder, Environment}
  alias Doppelgang.BuildModel.Data

  @impl true
  def run(args) do
    {opts, [command, set | _], _} =
      OptionParser.parse(args,
        strict: [dir: :string, epochs: :integer, dim: :integer, hidden: :integer, n: :integer]
      )

    Mix.Task.run("app.config")
    Application.ensure_all_started(:doppelgang)
    dir = Keyword.get(opts, :dir, "data/17lands")
    name = String.downcase(set)
    am = ArchetypeModel.load(name)
    env = Environment.parse!(name)
    cards = env |> Environment.source() |> Environment.cards()
    values = Environment.values(env, cards)

    case command do
      "train" -> train(name, dir, am, values, opts)
      "eval" -> eval(name, dir, am, values, opts)
      other -> Mix.raise("unknown command #{inspect(other)}; train or eval")
    end
  end

  defp rows(name, dir, am) do
    cache = Path.join(dir, "#{name}_build.etf")

    if File.exists?(cache) do
      cache |> File.read!() |> :erlang.binary_to_term()
    else
      rows = Data.dataset(dir, name, am)
      File.write!(cache, :erlang.term_to_binary(rows, compressed: 6))
      rows
    end
  end

  defp train(name, dir, am, values, opts) do
    rows = rows(name, dir, am)
    IO.puts("#{length(rows)} drafts, #{Enum.count(rows, & &1.held)} held out")

    model =
      BuildModel.train(name, am, rows, values,
        epochs: Keyword.get(opts, :epochs, 6),
        dim: Keyword.get(opts, :dim, 24),
        hidden: Keyword.get(opts, :hidden, 48),
        log: fn {e, l} -> IO.puts("epoch #{e} loss #{Float.round(l, 4)}") end
      )

    IO.puts("saved #{BuildModel.save(model)}")
  end

  defp eval(name, dir, am, values, opts) do
    model = BuildModel.load(name)
    n = Keyword.get(opts, :n, 500)

    held =
      name
      |> rows_for_eval(dir, am)
      |> Enum.take(n)

    builders = [
      {"archetype model", fn pool -> Deckbuilder.build(pool, values, archetype_model: model) end},
      {"plain builder", fn pool -> Deckbuilder.build(pool, values) end}
    ]

    for {label, build} <- builders do
      scores =
        held
        |> Task.async_stream(
          fn row ->
            score(
              row,
              build.(Enum.flat_map(row.pool, fn {nm, c} -> List.duplicate(Card.get(nm), c) end))
            )
          end,
          max_concurrency: 3,
          timeout: :infinity
        )
        |> Enum.map(fn {:ok, s} -> s end)

      mean = fn f -> Float.round(Enum.sum(Enum.map(scores, f)) / length(scores), 3) end

      IO.puts(
        "#{label}: Jaccard #{mean.(& &1.jaccard)}, human cards left out #{mean.(& &1.left_out)}, " <>
          "colours match #{mean.(& &1.colours)}, lands #{mean.(& &1.lands)} (human #{mean.(& &1.human_lands)}), " <>
          "#{length(scores)} drafts"
      )
    end
  end

  defp rows_for_eval(name, dir, am), do: name |> rows(dir, am) |> Enum.filter(& &1.held)

  defp score(row, deck) do
    built = deck.spells |> Enum.map(& &1.name) |> Enum.frequencies()
    human = row.deck |> Enum.reject(fn {nm, _} -> Cube.land?(Card.get(nm)) end) |> Map.new()
    names = Enum.uniq(Map.keys(built) ++ Map.keys(human))
    inter = Enum.sum(for nm <- names, do: min(Map.get(built, nm, 0), Map.get(human, nm, 0)))
    union = Enum.sum(for nm <- names, do: max(Map.get(built, nm, 0), Map.get(human, nm, 0)))
    human_n = Enum.sum(Map.values(human))
    lands = 40 - length(deck.spells)
    row_colours = row.colours |> String.graphemes() |> Enum.sort()

    %{
      jaccard: inter / max(union, 1),
      left_out: human_n - inter,
      colours:
        if(deck.colours |> Enum.map(&to_string/1) |> Enum.sort() == row_colours,
          do: 1.0,
          else: 0.0
        ),
      lands: lands,
      human_lands: 40 - human_n
    }
  end
end
