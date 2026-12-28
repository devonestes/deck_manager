defmodule Mix.Tasks.Doppelgang.PickModel do
  @shortdoc "Trains and measures the draft-pick network on 17Lands' top drafters"
  @moduledoc """
  Data from 17lands.com, CC BY 4.0.

      mix doppelgang.pick_model train [--epochs 6] [--dim 48] [--hidden 64] [--seed 1]
          [--features-only] [--out priv/pick_models/fdn.etf] [--dir data/17lands]
      mix doppelgang.pick_model pods [--drafts 50] [--workers 6] [--model path] [--dir data/17lands]
          [--archetypes priv/pick_models/fdn_archetypes.etf]
      mix doppelgang.pick_model report --model a.etf [--model b.etf ...] [--dir data/17lands]

  `pods` drafts FDN with the network in the even seats and today's bots in the odd ones
  (`Doppelgang.Draft.run/2`'s `:seat_networks`; every deck is built with the same ratings),
  plays each network deck against each of the other side's once, who goes first alternating, and
  prints the network side's score with a 95% interval, crashes, and the colours and deck types
  (`<dir>/fdn_deck_types.etf`) of each side's decks.

  With `--archetypes` the even seats draft with the archetype system
  (`Doppelgang.ArchetypePick.Selector`, `:seat_archetype_networks`) and the odd seats with the pick
  network (`--model`), and the archetype (`Doppelgang.ArchetypeModel`) of each new seat's final
  deck is counted. `--direction path` (or `default`) adds the where-am-I-going model
  (`Doppelgang.Direction`) to the archetype system, `--mu` weighting its table model and `--sharpen` the temperature.

  `train` fits the network (`Doppelgang.PickModel`) on 90% of the drafts in
  `<dir>/fdn_picks.etf` (a fixed split by draft id, `Doppelgang.PickModel.Data.split/3`), prints
  top-1 agreement with the human pick on the other 10% and saves the model to `--out`
  (not saved with `--features-only` unless `--out` is given). `report` measures saved models, today's bot
  and the average-take-position baseline on the same held-out drafts, by pack, pick number and
  the type of deck the drafter ended with.
  """

  use Mix.Task

  alias Doppelgang.{Deckbuilder, Draft, Environment, Game, PickModel}
  alias Doppelgang.Agents.Rules
  alias Doppelgang.SeventeenLands, as: SL
  alias Doppelgang.PickModel.Data

  @impl true
  def run(args) do
    {opts, [command | _], _} =
      OptionParser.parse(args,
        strict: [
          epochs: :integer,
          dim: :integer,
          hidden: :integer,
          seed: :integer,
          rate: :float,
          decay: :float,
          features_only: :boolean,
          out: :string,
          dir: :string,
          drafts: :integer,
          workers: :integer,
          model: [:string, :keep],
          archetypes: :string,
          direction: :string,
          mu: :float,
          sharpen: :float
        ]
      )

    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:doppelgang)
    Doppelgang.MemoryWatchdog.ensure_started()
    dir = Keyword.get(opts, :dir, "data/17lands")

    case command do
      "train" -> train(dir, opts)
      "report" -> report(dir, Keyword.get_values(opts, :model))
      "pods" -> pods(dir, opts)
      other -> Mix.raise("unknown command #{inspect(other)}; train or report")
    end
  end

  defp train(dir, opts) do
    data = Data.load(dir)
    {train, test} = Data.split(data.drafts)
    {fit, val} = Enum.split(train, round(length(train) * 0.97))
    n = length(data.cards)
    embedding? = not Keyword.get(opts, :features_only, false)
    info("drafts: train #{length(fit)}, validation #{length(val)}, test #{length(test)}")

    rarities = Data.rarities(Environment.set(:fdn))
    keys = PickModel.feature_keys(data.cards)
    table = PickModel.table(data.cards, keys, rarities)
    {ftab, _, _} = PickModel.normalise(table.rows)
    cflags = Nx.tensor(table.flags, type: :f32)
    tables = {ftab, cflags, Nx.tensor(if(embedding?, do: 1.0, else: 0.0))}
    train_data = Data.tensors(fit, data.map, n)
    val_data = Data.tensors(val, data.map, n)
    info("examples: #{Nx.axis_size(train_data.k, 0)} train, #{Nx.axis_size(val_data.k, 0)} val")

    epochs = Keyword.get(opts, :epochs, 6)
    started = System.monotonic_time(:second)

    params =
      PickModel.train(train_data, tables, epochs,
        dim: Keyword.get(opts, :dim, 48),
        hidden: Keyword.get(opts, :hidden, 64),
        seed: Keyword.get(opts, :seed, 1),
        rate: Keyword.get(opts, :rate, 0.003),
        decay: Keyword.get(opts, :decay, 1.0e-4),
        log: fn {epoch, loss, params} ->
          hits =
            params
            |> PickModel.predict(tables, val_data)
            |> Enum.zip(Nx.to_flat_list(val_data.label))
            |> Enum.count(fn {p, l} -> p == l end)

          acc = 100 * hits / Nx.axis_size(val_data.k, 0)

          info(
            "epoch #{epoch}: train loss #{Float.round(loss, 4)}, validation loss " <>
              "#{Float.round(PickModel.loss(params, tables, val_data), 4)}, accuracy #{Float.round(acc, 1)}"
          )
        end
      )

    info("trained in #{System.monotonic_time(:second) - started} s")
    model = PickModel.model(params, table, keys, embedding?, %{rarities: rarities})
    test_data = Data.tensors(test, data.map, n)
    types = Data.deck_types(dir)
    predictions = PickModel.predict(params, tables, test_data)
    result = Data.agreement_of_predictions(test, data.map, types, predictions)
    info("test loss #{Float.round(PickModel.loss(params, tables, test_data), 4)}")
    info(Data.format(if(embedding?, do: "network", else: "network, features only"), result))

    out = opts[:out] || if embedding?, do: "priv/pick_models/fdn.etf"

    if out do
      PickModel.save(model, out)
      info("saved #{out}")
    end
  end

  defp report(dir, paths) do
    data = Data.load(dir)
    {train, test} = Data.split(data.drafts)
    types = Data.deck_types(dir)

    methods =
      [
        {"today's bot", Data.agreement(test, data.map, types, Data.today_chooser(data.cards))},
        {"earliest average pick",
         Data.agreement(test, data.map, types, Data.ata_chooser(Data.ata(train, data.map)))}
      ] ++
        for path <- paths do
          model = PickModel.load(path)
          test_data = Data.tensors(test, data.map, length(model.names))
          predictions = PickModel.predict(model.params, PickModel.tables(model), test_data)
          {Path.basename(path), Data.agreement_of_predictions(test, data.map, types, predictions)}
        end

    chance =
      for d <- test, e <- Data.examples(d, data.map), do: 1 / length(e.pack)

    info("random pick: #{Float.round(100 * Enum.sum(chance) / length(chance), 1)}")
    for {label, result} <- methods, do: info(Data.format(label, result))

    ids =
      methods
      |> hd()
      |> elem(1)
      |> Map.fetch!(:by_type)
      |> Map.keys()
      |> Enum.sort_by(&to_string/1)

    info("")
    info("by deck type (n picks, then % per method):")

    for id <- ids do
      {n, _} = methods |> hd() |> elem(1) |> Map.fetch!(:by_type) |> Map.fetch!(id)

      cols =
        Enum.map_join(methods, "  ", fn {_, r} ->
          {n, h} = r.by_type[id]
          "#{Float.round(100 * h / n, 1)}"
        end)

      info("#{String.pad_trailing(to_string(id), 8)} #{String.pad_leading("#{n}", 7)}  #{cols}")
    end

    info("columns: " <> Enum.map_join(methods, " | ", &elem(&1, 0)))
  end

  @colours [:W, :U, :B, :R, :G]

  defp pods(dir, opts) do
    drafts = Keyword.get(opts, :drafts, 50)
    workers = Keyword.get(opts, :workers, Doppelgang.Workers.default())
    model = PickModel.load(opts[:model])

    %{types: types} =
      dir |> Path.join("fdn_deck_types.etf") |> File.read!() |> :erlang.binary_to_term()

    source = Environment.source(:fdn)
    values = Environment.values(:fdn, Environment.cards(source))
    {draft_opts, arch} = pod_seats(model, opts[:archetypes], opts)
    started = System.monotonic_time(:second)

    pods =
      Task.async_stream(
        1..drafts,
        fn i ->
          seed = 300_000 + i

          built =
            source
            |> Draft.run([seed: seed, values: values] ++ draft_opts)
            |> Map.new(fn s -> {s.seat, {Deckbuilder.build(s.picks, values), s.archetype}} end)

          {seed, Map.new(built, fn {seat, {deck, _}} -> {seat, deck} end),
           Map.new(built, fn {seat, {_, post}} -> {seat, post} end)}
        end,
        max_concurrency: workers,
        timeout: :infinity
      )
      |> Enum.map(fn {:ok, r} -> r end)

    games =
      for {seed, built, _} <- pods, a <- [0, 2, 4, 6], b <- [1, 3, 5, 7] do
        g = seed * 100 + a * 10 + b
        {first, second} = {Deckbuilder.decklist(built[a]), Deckbuilder.decklist(built[b])}
        if rem(a + div(b, 2), 2) == 0, do: {g, first, second, 0}, else: {g, second, first, 1}
      end

    results =
      games
      |> Task.async_stream(
        fn {g, first, second, network_seat} ->
          try do
            case Game.play([first, second], [{Rules, []}, {Rules, []}],
                   seed: g,
                   first: 0,
                   max_decisions: 20_000
                 ).result do
              %{winner: ^network_seat} -> :won
              %{winner: w} when w in [0, 1] -> :lost
              _ -> :drawn
            end
          rescue
            e -> {:crash, Exception.message(e) |> String.slice(0, 120)}
          end
        end,
        max_concurrency: workers,
        timeout: :infinity
      )
      |> Enum.map(fn {:ok, r} -> r end)

    freq = Enum.frequencies(results)
    won = Map.get(freq, :won, 0)
    n = won + Map.get(freq, :lost, 0)
    p = won / n
    se = :math.sqrt(p * (1 - p) / n)
    crashes = for {:crash, m} <- results, do: m

    info(
      "network seats score #{Float.round(100 * p, 1)}% (95% #{Float.round(100 * (p - 1.96 * se), 1)} to " <>
        "#{Float.round(100 * (p + 1.96 * se), 1)}%) in #{n} decided games, #{Map.get(freq, :drawn, 0)} drawn, " <>
        "#{length(crashes)} crashed, #{drafts} drafts, #{System.monotonic_time(:second) - started} s"
    )

    crashes |> Enum.frequencies() |> Enum.each(fn {m, c} -> info("  #{c}x #{m}") end)

    names = if arch, do: "archetype system", else: "network"

    other = if arch, do: "pick network", else: "today's"
    if arch, do: archetype_report(pods, arch)

    for {label, seats} <- [{names, [0, 2, 4, 6]}, {other, [1, 3, 5, 7]}] do
      kinds = for {_, built, _} <- pods, s <- seats, do: kind(built[s], types)
      total = length(kinds)
      two = Enum.count(kinds, &(elem(&1, 0) == 2))

      info(
        "#{label} decks: #{total}, two main colours #{two} (#{Float.round(100 * two / total, 1)}%)"
      )

      info(
        "  main colours: " <> inspect(kinds |> Enum.frequencies_by(&elem(&1, 0)) |> Enum.sort())
      )

      info(
        "  deck types: " <>
          inspect(kinds |> Enum.frequencies_by(&elem(&1, 1)) |> Enum.sort_by(&elem(&1, 1), :desc))
      )
    end
  end

  defp pod_seats(model, nil, _opts) do
    {[seat_networks: Map.new([0, 2, 4, 6], &{&1, model})], nil}
  end

  defp pod_seats(model, path, opts) do
    arch = Doppelgang.ArchetypeModel.load("fdn")
    conditioned = Doppelgang.ArchetypePick.load(path)

    system =
      Doppelgang.ArchetypePick.Selector.system(
        conditioned,
        arch,
        Map.merge(conditioned.info[:selector] || %{}, direction_opts(opts))
      )

    {[
       seat_archetype_networks: Map.new([0, 2, 4, 6], &{&1, system}),
       seat_networks: Map.new([1, 3, 5, 7], &{&1, model})
     ], arch}
  end

  # Selector options for `--direction path` (a `Doppelgang.Direction` model; `--mu` weights its
  # table model).
  defp direction_opts(opts) do
    case opts[:direction] do
      nil ->
        %{}

      path ->
        %{
          direction: Doppelgang.Direction.load(if(path == "default", do: nil, else: path)),
          mu: Keyword.get(opts, :mu, 0.0),
          t_start: Keyword.get(opts, :sharpen, 1.0),
          t_end: Keyword.get(opts, :sharpen, 1.0),
          floor: 0.0
        }
    end
  end

  # The archetype of each new seat's final deck, and how often the system's final posterior
  # named it.
  defp archetype_report(pods, arch) do
    named = arch |> Doppelgang.ArchetypeModel.archetypes() |> Map.new(&{&1.id, &1.name})

    rows =
      for {_, built, posts} <- pods, s <- [0, 2, 4, 6] do
        deck = built[s]
        names = Enum.map(deck.spells ++ deck.lands, & &1.name)

        id =
          arch
          |> Doppelgang.ArchetypeModel.pool_mixture(names)
          |> Doppelgang.ArchetypePick.Data.dominant()

        final = Doppelgang.ArchetypePick.Data.dominant(posts[s])
        {id, final == id}
      end

    same = Enum.count(rows, &elem(&1, 1))
    info("new seats' final posterior named the deck's archetype in #{same} of #{length(rows)}")
    info("new seats' deck archetypes:")

    rows
    |> Enum.frequencies_by(&elem(&1, 0))
    |> Enum.sort_by(&elem(&1, 1), :desc)
    |> Enum.each(fn {id, c} -> info("  #{String.pad_leading("#{c}", 3)}  #{id} #{named[id]}") end)
  end

  # `{main colour count, type id}` of a built deck: main colours are those of at least five
  # spells; the type is of a two-colour deck, else :other.
  defp kind(%{spells: spells, lands: lands}, types) do
    counts = for c <- @colours, do: {c, Enum.count(spells, &(c in Doppelgang.Cube.colours(&1)))}
    mains = for {c, n} <- counts, n >= 5, do: c
    cards = Enum.frequencies(Enum.map(spells ++ lands, & &1.name))

    type =
      case mains do
        [a, b] -> SL.Types.assign(types, Atom.to_string(a) <> Atom.to_string(b), cards) || :other
        _ -> :other
      end

    {length(mains), type}
  end

  defp info(text), do: Mix.shell().info(text)
end
