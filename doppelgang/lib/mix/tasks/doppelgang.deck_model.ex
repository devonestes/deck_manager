defmodule Mix.Tasks.Doppelgang.DeckModel do
  @shortdoc "Fits the deck-strength network on drafted decks' games"
  @moduledoc """
      mix doppelgang.deck_model
      mix doppelgang.deck_model --data priv/deck_data --hidden 32 --epochs 40
      mix doppelgang.deck_model --data priv/deck_data,priv/deck_data_on_a_stick
      mix doppelgang.deck_model --data priv/deck_data --test-on priv/deck_data_on_a_stick

  Fits `Doppelgang.DeckModel` on the games in `--data` (default
  `priv/deck_data`, from `mix doppelgang.deck_data`; several folders, one
  cube each, separated by commas) and saves it to `--out` (default
  `priv/deck_model.etf`). Whole drafts are held back: those with a seed
  ending in 1 choose the epoch, those ending in 0 test it. Prints the test
  games' log loss and accuracy, in all and folder by folder, for: going
  first alone, the decks' total rating alone (roughly today's judgement),
  and the network. `--test-on` folders (another cube) are only tested on,
  every draft of them: how well the model does on a cube it never saw.
  `--model PATH` tests that model too (the saved one, say), if it was fitted
  on today's features.
  """

  use Mix.Task

  alias Doppelgang.DeckModel

  @switches [
    data: :string,
    test_on: :string,
    out: :string,
    model: :string,
    hidden: :integer,
    epochs: :integer,
    decay: :float
  ]

  @impl true
  def run(args) do
    {opts, _, _} = OptionParser.parse(args, strict: @switches)
    Mix.Task.run("app.start")
    {:ok, _} = Application.ensure_all_started(:exla)

    dirs = opts |> Keyword.get(:data, "priv/deck_data") |> String.split(",")
    unseen = opts |> Keyword.get(:test_on, "") |> String.split(",", trim: true)
    out = Keyword.get(opts, :out, "priv/deck_model.etf")

    drafts =
      for dir <- dirs ++ unseen, file <- File.ls!(dir), String.ends_with?(file, ".etf") do
        draft = dir |> Path.join(file) |> File.read!() |> :erlang.binary_to_term()
        Map.put(draft, :source, dir)
      end

    # Every deck gets a row: {folder, draft seed, deck index} → row.
    decks =
      for d <- drafts,
          {deck, i} <- Enum.with_index(d.decks),
          do: {{d.source, d.seed, i}, deck.cards}

    row = decks |> Enum.with_index() |> Map.new(fn {{key, _}, r} -> {key, r} end)

    features =
      decks
      |> Task.async_stream(fn {key, cards} -> {row[key], DeckModel.features(cards)} end,
        timeout: :infinity
      )
      |> Map.new(fn {:ok, r} -> r end)

    # {folder, fold, game}: a folder only tested on is all test.
    games =
      for d <- drafts, {a, b, w} <- d.games, w != nil do
        fold =
          cond do
            d.source in unseen -> :test
            rem(d.seed, 10) == 0 -> :test
            rem(d.seed, 10) == 1 -> :held
            true -> :train
          end

        {d.source, fold, {row[{d.source, d.seed, a}], row[{d.source, d.seed, b}], w == a}}
      end

    pick = fn fold -> for {_, ^fold, g} <- games, do: g end
    [test, held, train] = Enum.map([:test, :held, :train], pick)

    info(
      "#{length(drafts)} drafts, #{length(decks)} decks, #{length(games)} games " <>
        "(#{length(train)} training, #{length(held)} choosing the epoch, #{length(test)} test)"
    )

    x = Nx.tensor(Enum.map(0..(length(decks) - 1), &features[&1]), type: :f32)

    fit_opts =
      [log: &epoch/1] ++ Keyword.take(opts, [:hidden, :epochs, :decay])

    model = DeckModel.fit(x, train, held, fit_opts)

    # Baselines: going first alone; the total rating alone.
    first_rate = Enum.count(train, &elem(&1, 2)) / length(train)

    rating_col = Enum.find_index(DeckModel.names(), &(&1 == "total rating"))
    rating_x = Nx.slice_along_axis(x, rating_col, 1, axis: 1)
    rating_model = DeckModel.fit(rating_x, train, held, hidden: 1, epochs: 10)
    rating_features = Map.new(features, fn {r, f} -> {r, [Enum.at(f, rating_col)]} end)

    compared =
      case opts[:model] && DeckModel.load(opts[:model]) do
        %{names: names} = m ->
          if names == DeckModel.names(),
            do: [{"  --model           ", m}],
            else: info("(--model wasn't fitted on today's features: not tested)") && []

        nil ->
          []
      end

    test_sets =
      [{"all held-out drafts", test}] ++
        for dir <- dirs ++ unseen do
          label = if dir in unseen, do: "#{dir} (never trained on)", else: dir
          {label, for({^dir, :test, g} <- games, do: g)}
        end

    for {label, test} <- test_sets, test != [] do
      seat = loss_of(Enum.map(test, fn {_, _, won?} -> {first_rate, won?} end))
      info("\nTest games, #{label} (#{length(test)}):")

      info(
        "  going first alone   log loss #{f(seat.log_loss)}, picks the winner #{pct(seat.accuracy)}"
      )

      report("  total rating alone ", DeckModel.evaluate(rating_model, rating_features, test))
      report("  the network        ", DeckModel.evaluate(model, features, test))

      for {name, m} <- compared, do: report(name, DeckModel.evaluate(m, features, test))
    end

    info("  (going first wins #{pct(first_rate)} of training games)")

    DeckModel.save(model, out)
    info("\nsaved #{out}")
  end

  defp report(label, e),
    do: info("#{label} log loss #{f(e.log_loss)}, picks the winner #{pct(e.accuracy)}")

  defp loss_of(pairs) do
    scored =
      for {p, won?} <- pairs do
        y = if won?, do: 1.0, else: 0.0
        {-(y * :math.log(p) + (1 - y) * :math.log(1 - p)), p > 0.5 == won?}
      end

    n = max(length(scored), 1)

    %{
      log_loss: Enum.sum(Enum.map(scored, &elem(&1, 0))) / n,
      accuracy: Enum.count(scored, &elem(&1, 1)) / n
    }
  end

  defp epoch({n, train, held}) do
    if n == 1 or rem(n, 5) == 0,
      do: info("  epoch #{n}: training loss #{f(train)}, held-back drafts #{f(held)}")
  end

  defp f(v), do: :erlang.float_to_binary(v * 1.0, decimals: 3)
  defp pct(v), do: "#{round(100 * v)}%"
  defp info(text), do: Mix.shell().info(text)
end
