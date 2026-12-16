defmodule Mix.Tasks.Doppelgang.DeckModel do
  @shortdoc "Fits the deck-strength network on drafted decks' games"
  @moduledoc """
      mix doppelgang.deck_model
      mix doppelgang.deck_model --data priv/deck_data --hidden 32 --epochs 40

  Fits `Doppelgang.DeckModel` on the games in `--data` (default
  `priv/deck_data`, from `mix doppelgang.deck_data`) and saves it to `--out`
  (default `priv/deck_model.etf`). Whole drafts are held back: those with a
  seed ending in 1 choose the epoch, those ending in 0 test it. Prints the
  test games' log loss and accuracy for: going first alone, the decks' total
  rating alone (roughly today's judgement), and the network; then the cards
  the network values most and least beyond their attributes.
  """

  use Mix.Task

  alias Doppelgang.DeckModel

  @switches [data: :string, out: :string, hidden: :integer, epochs: :integer, decay: :float]

  @impl true
  def run(args) do
    {opts, _, _} = OptionParser.parse(args, strict: @switches)
    Mix.Task.run("app.start")
    {:ok, _} = Application.ensure_all_started(:exla)

    dir = Keyword.get(opts, :data, "priv/deck_data")
    out = Keyword.get(opts, :out, "priv/deck_model.etf")

    drafts =
      for file <- File.ls!(dir), String.ends_with?(file, ".etf") do
        dir |> Path.join(file) |> File.read!() |> :erlang.binary_to_term()
      end

    # Every deck gets a row: {draft seed, deck index} → row.
    decks = for d <- drafts, {deck, i} <- Enum.with_index(d.decks), do: {{d.seed, i}, deck.cards}
    row = decks |> Enum.with_index() |> Map.new(fn {{key, _}, r} -> {key, r} end)

    features =
      decks
      |> Task.async_stream(fn {key, cards} -> {row[key], DeckModel.features(cards)} end,
        timeout: :infinity
      )
      |> Map.new(fn {:ok, r} -> r end)

    games =
      for d <- drafts, {a, b, w} <- d.games, w != nil do
        {rem(d.seed, 10), {row[{d.seed, a}], row[{d.seed, b}], w == a}}
      end

    {test, rest} = Enum.split_with(games, &(elem(&1, 0) == 0))
    {held, train} = Enum.split_with(rest, &(elem(&1, 0) == 1))
    [test, held, train] = Enum.map([test, held, train], fn gs -> Enum.map(gs, &elem(&1, 1)) end)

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
    seat = loss_of(Enum.map(test, fn {_, _, won?} -> {first_rate, won?} end))

    rating_col = Enum.find_index(DeckModel.names(), &(&1 == "total rating"))
    rating_x = Nx.slice_along_axis(x, rating_col, 1, axis: 1)
    rating_model = DeckModel.fit(rating_x, train, held, hidden: 1, epochs: 10)
    rating_features = Map.new(features, fn {r, f} -> {r, [Enum.at(f, rating_col)]} end)

    info("\nTest games (drafts held out):")

    info(
      "  going first alone   log loss #{f(seat.log_loss)}, picks the winner #{pct(seat.accuracy)}"
    )

    report("  total rating alone ", DeckModel.evaluate(rating_model, rating_features, test))
    report("  the network        ", DeckModel.evaluate(model, features, test))
    info("  (going first wins #{pct(first_rate)} of training games)")

    copies =
      Enum.with_index(DeckModel.names())
      |> Enum.filter(&String.starts_with?(elem(&1, 0), "copies of "))

    valued =
      copies
      |> Enum.map(fn {name, j} ->
        {String.replace_prefix(name, "copies of ", ""),
         Enum.at(model.u, j) / Enum.at(model.sd, j)}
      end)
      |> Enum.sort_by(&elem(&1, 1), :desc)

    show = fn list -> Enum.map_join(list, ", ", fn {n, v} -> "#{n} #{f(v)}" end) end

    info(
      "\nValued most beyond their attributes (strength per copy): " <>
        show.(Enum.take(valued, 10))
    )

    info("Valued least: " <> show.(valued |> Enum.take(-10) |> Enum.reverse()))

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
