defmodule Mix.Tasks.Doppelgang.CardModel do
  @shortdoc "Fits the card-value network for drafting on drafted decks' games"
  @moduledoc """
      mix doppelgang.card_model --data priv/deck_data,priv/deck_data_on_a_stick
      mix doppelgang.card_model --data priv/deck_data --hidden 16 --steps 600 --out priv/card_model.etf
      mix doppelgang.card_model --base priv/card_model.etf --environment pauper --data priv/deck_data

  Fits `Doppelgang.CardModel` on the games in `--data` (folders from `mix
  doppelgang.deck_data`, separated by commas) and saves it to `--out` (default
  `priv/card_model.etf`). Whole drafts are held back as for `mix
  doppelgang.deck_model`: seeds ending in 1 choose the step, in 0 test it.
  Prints the test games' log loss and accuracy folder by folder, against
  going first alone, and the spells each folder's decks hold that the model
  values most and least.

  With `--base PATH` it fine-tunes that model for one draft environment
  (`Doppelgang.CardModel.fit/5`'s `base:`) on `--data` (that environment's
  games), `--decay` (default 0.01) pulling it towards the base, and saves it to
  `priv/card_models/<--environment>.etf`, where `Doppelgang.CardModel.saved/1`
  finds it. The base is tested on the same games, for comparison.

  With `--deck-decay X` (try 0.01 to 1.0) it also fits a correction for each
  card per deck kind (`Doppelgang.CardModel.deck_kind/1`), pulled towards
  zero by X (the stronger, the more a kind falls back on the cube's values),
  and prints, for each kind, the spells it likes and dislikes most. Choose X
  by the test log loss, against a fit without it.
  """

  use Mix.Task

  alias Doppelgang.{Card, CardModel}

  @switches [
    data: :string,
    out: :string,
    hidden: :integer,
    steps: :integer,
    decay: :float,
    rate: :float,
    card_decay: :float,
    deck_decay: :float,
    offsets: :boolean,
    base: :string,
    environment: :string
  ]

  @impl true
  def run(args) do
    {opts, _, _} = OptionParser.parse(args, strict: @switches)
    Mix.Task.run("app.start")
    {:ok, _} = Application.ensure_all_started(:exla)

    dirs = opts |> Keyword.get(:data, "priv/deck_data") |> String.split(",")
    base = opts[:base] && CardModel.load(opts[:base])
    environment = opts[:environment]

    out =
      Keyword.get_lazy(opts, :out, fn ->
        if base,
          do:
            Path.join(
              "priv/card_models",
              "#{environment || raise("--base needs --environment")}.etf"
            ),
          else: "priv/card_model.etf"
      end)

    drafts =
      for dir <- dirs, file <- File.ls!(dir), String.ends_with?(file, ".etf") do
        dir
        |> Path.join(file)
        |> File.read!()
        |> :erlang.binary_to_term()
        |> Map.put(:source, dir)
      end

    names =
      drafts
      |> Enum.flat_map(fn d ->
        Enum.flat_map(d.decks, &Doppelgang.Companion.starting(&1.cards))
      end)
      |> Enum.uniq()

    index = names |> Enum.with_index() |> Map.new()
    cards = Enum.map(names, &Card.get/1)

    # Decks in order, one row each; games as {row, row, first won?} with their draft.
    {decks, games, _} =
      Enum.reduce(drafts, {[], [], 0}, fn d, {decks, games, offset} ->
        rows =
          Enum.map(d.decks, fn deck ->
            Enum.map(Doppelgang.Companion.starting(deck.cards), &index[&1])
          end)

        played =
          for {a, b, w} <- d.games, w != nil, do: {d, {offset + a, offset + b, w == a}}

        {[rows | decks], [played | games], offset + length(rows)}
      end)

    decks = decks |> Enum.reverse() |> Enum.concat()
    games = games |> Enum.reverse() |> Enum.concat()

    part = fn which ->
      for {d, g} <- games,
          (case rem(d.seed, 10) do
             0 -> :test
             1 -> :held
             _ -> :train
           end) == which,
          do: g
    end

    [train, held] = Enum.map([:train, :held], part)

    info(
      "#{length(drafts)} drafts, #{length(decks)} decks, #{length(cards)} cards, " <>
        "#{length(train)} training games, #{length(held)} choosing the step"
    )

    fit_opts =
      [log: &step/1, base: base, environment: environment] ++
        if(base, do: [decay: 0.01, rate: 0.003], else: []) ++
        Keyword.take(opts, [:hidden, :steps, :decay, :rate, :card_decay, :deck_decay, :offsets])

    model = CardModel.fit(cards, decks, train, held, fit_opts)
    File.mkdir_p!(Path.dirname(out))
    CardModel.save(model, out)

    for dir <- dirs do
      test = for {d, g} <- games, d.source == dir, rem(d.seed, 10) == 0, do: g
      r = CardModel.evaluate(model, cards, decks, test)
      first = Enum.count(test, &elem(&1, 2)) / max(length(test), 1)

      info(
        "Test games, #{dir} (#{length(test)}): log loss #{f(r.log_loss)}, picks the winner " <>
          "#{round(100 * r.accuracy)}% (going first wins #{round(100 * first)}%)"
      )

      if base do
        r = CardModel.evaluate(base, cards, decks, test)

        info(
          "  the base: log loss #{f(r.log_loss)}, picks the winner #{round(100 * r.accuracy)}%"
        )
      end

      held_cards =
        drafts
        |> Enum.filter(&(&1.source == dir))
        |> Enum.flat_map(fn d ->
          Enum.flat_map(d.decks, &Doppelgang.Companion.starting(&1.cards))
        end)
        |> Enum.uniq()
        |> Enum.map(&Card.get/1)
        |> Enum.reject(&Card.land?/1)
        |> Enum.map(&{&1.name, CardModel.value(model, &1)})
        |> Enum.sort_by(&(-elem(&1, 1)))

      info("  valued most: " <> Enum.map_join(Enum.take(held_cards, 15), ", ", &show/1))
      info("  valued least: " <> Enum.map_join(Enum.take(held_cards, -10), ", ", &show/1))
      if model.deck_offsets != %{}, do: deck_report(model)
    end

    info("saved #{out}")
  end

  defp deck_report(model) do
    for kind <- CardModel.kinds() do
      by_kind =
        for {name, kinds} <- model.deck_offsets, v = kinds[kind], do: {name, v}

      sorted = Enum.sort_by(by_kind, &(-elem(&1, 1)))

      if sorted != [] do
        info("  #{kind} up: " <> Enum.map_join(Enum.take(sorted, 5), ", ", &show/1))
        info("  #{kind} down: " <> Enum.map_join(Enum.take(sorted, -3), ", ", &show/1))
      end
    end
  end

  defp step({t, l, h}), do: info("  step #{t}: training loss #{f(l)}, held-back drafts #{f(h)}")
  defp show({name, v}), do: "#{name} #{f(v)}"
  defp f(x), do: :erlang.float_to_binary(x * 1.0, decimals: 4)
  defp info(s), do: Mix.shell().info(s)
end
