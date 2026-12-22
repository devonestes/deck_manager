defmodule Mix.Tasks.Doppelgang.Synergy do
  @shortdoc "Fits the synergy model on drafted decks' games"
  @moduledoc """
      mix doppelgang.synergy --data priv/deck_data,priv/deck_data_on_a_stick \\
        --environments pauper,on_a_stick --out priv/synergy_model.etf

  Fits `Doppelgang.SynergyModel` on the games in `--data` (folders from `mix
  doppelgang.deck_data`), each folder's decks valued by its environment's
  card model (`--environments`, in the same order; `Doppelgang.CardModel.saved/1`).
  Whole drafts are held back as for `mix doppelgang.card_model`. Prints the
  test games' log loss and accuracy folder by folder, with and without the
  synergy, and the pairs of cards in the test decks with the most and least.

  Options: `--k`, `--steps`, `--rate`, `--decay`, `--main-decay` (a huge value
  turns the main part off), `--centre`, `--min-cards`.
  """

  use Mix.Task

  alias Doppelgang.{Card, CardModel, SynergyModel}

  @switches [
    data: :string,
    environments: :string,
    out: :string,
    k: :integer,
    steps: :integer,
    rate: :float,
    decay: :float,
    min_cards: :integer,
    main_decay: :float,
    centre: :boolean
  ]

  @impl true
  def run(args) do
    {opts, _, _} = OptionParser.parse(args, strict: @switches)
    Mix.Task.run("app.start")
    {:ok, _} = Application.ensure_all_started(:exla)

    dirs = opts |> Keyword.fetch!(:data) |> String.split(",")
    environments = opts |> Keyword.fetch!(:environments) |> String.split(",")
    out = Keyword.get(opts, :out, "priv/synergy_model.etf")

    drafts =
      for {dir, env} <- Enum.zip(dirs, environments),
          file <- File.ls!(dir),
          String.ends_with?(file, ".etf") do
        dir
        |> Path.join(file)
        |> File.read!()
        |> :erlang.binary_to_term()
        |> Map.merge(%{source: dir, environment: env})
      end

    names =
      drafts
      |> Enum.flat_map(fn d ->
        Enum.flat_map(d.decks, &Doppelgang.Companion.starting(&1.cards))
      end)
      |> Enum.uniq()

    index = names |> Enum.with_index() |> Map.new()
    cards = Enum.map(names, &Card.get/1)

    # Each environment's card values, by its card model.
    values =
      Map.new(environments, fn env ->
        model = CardModel.saved(env) || raise "no card model for #{env}"
        {env, cards |> then(&CardModel.predict(model, &1)) |> Nx.to_flat_list()}
      end)

    {decks, base, games, _} =
      Enum.reduce(drafts, {[], [], [], 0}, fn d, {decks, base, games, offset} ->
        v = values[d.environment]

        rows =
          Enum.map(d.decks, fn deck ->
            Enum.map(Doppelgang.Companion.starting(deck.cards), &index[&1])
          end)

        strengths = Enum.map(rows, fn row -> row |> Enum.map(&Enum.at(v, &1)) |> Enum.sum() end)
        played = for {a, b, w} <- d.games, w != nil, do: {d, {offset + a, offset + b, w == a}}
        {[rows | decks], [strengths | base], [played | games], offset + length(rows)}
      end)

    decks = decks |> Enum.reverse() |> Enum.concat()
    base = base |> Enum.reverse() |> Enum.concat()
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
      [log: &step/1] ++
        Keyword.take(opts, [:k, :steps, :rate, :decay, :main_decay, :centre, :min_cards])

    model = SynergyModel.fit(cards, decks, base, train, held, fit_opts)
    File.mkdir_p!(Path.dirname(out))
    SynergyModel.save(model, out)
    info("#{length(model.vocabulary)} terms")
    vectors = SynergyModel.vectors(model, cards)

    for dir <- dirs do
      test = for {d, g} <- games, d.source == dir, rem(d.seed, 10) == 0, do: g
      r = SynergyModel.evaluate(model, cards, decks, base, test)
      {l0, a0} = r.without

      info(
        "Test games, #{dir} (#{length(test)}): log loss #{f(r.log_loss)}, picks the winner " <>
          "#{pct(r.accuracy)}; without synergy #{f(l0)}, #{pct(a0)}"
      )

      spells =
        drafts
        |> Enum.filter(&(&1.source == dir))
        |> Enum.flat_map(fn d ->
          Enum.flat_map(d.decks, &Doppelgang.Companion.starting(&1.cards))
        end)
        |> Enum.uniq()
        |> Enum.map(&Card.get/1)
        |> Enum.reject(&Card.land?/1)

      pairs =
        for {a, i} <- Enum.with_index(spells),
            {b, j} <- Enum.with_index(spells),
            i < j,
            do: {a.name, b.name, SynergyModel.dot(vectors[a.name], vectors[b.name])}

      sorted = Enum.sort_by(pairs, &(-elem(&1, 2)))
      info("  most synergy: " <> Enum.map_join(Enum.take(sorted, 12), "; ", &pair/1))
      info("  least: " <> Enum.map_join(Enum.take(sorted, -8), "; ", &pair/1))
    end

    info("saved #{out}")
  end

  defp step({t, l, h}), do: info("  step #{t}: training loss #{f(l)}, held-back drafts #{f(h)}")
  defp pair({a, b, v}), do: "#{a} + #{b} #{f(v)}"
  defp pct(x), do: "#{round(100 * x)}%"
  defp f(x), do: :erlang.float_to_binary(x * 1.0, decimals: 4)
  defp info(s), do: Mix.shell().info(s)
end
