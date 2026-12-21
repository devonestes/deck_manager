defmodule Mix.Tasks.Doppelgang.ArchetypePick do
  @shortdoc "Trains and measures the archetype-conditioned draft-pick network"
  @moduledoc """
  Data from 17lands.com, CC BY 4.0.

      mix doppelgang.archetype_pick train [--epochs 4] [--seed 1] [--base path] [--out path]
      mix doppelgang.archetype_pick select [--model path] [--tune 300] [--test 500]
      mix doppelgang.archetype_pick select --direction default [--mu 0] [--sharpen 1] [--test 300]

  `train` starts the conditioned network (`Doppelgang.ArchetypePick`) from the pick network
  (`--base`, default `priv/pick_models/fdn.etf`), labels each draft with the archetype of its
  final deck (`Doppelgang.ArchetypePick.Data`), fits on the same 90% of drafts as the pick
  network, and prints held-out top-1 agreement given the true archetype, against the pick
  network, overall, per archetype, and in the late picks (packs 2 and 3, pick 7 on).

  `select` tunes the archetype selector (`Doppelgang.ArchetypePick.Selector`) on `--tune`
  training drafts, then on `--test` held-out drafts prints the probability it gives the final
  archetype by pick and the top-1 agreement of the whole system, with the true archetype and with
  the pick network for comparison. The tuned options are saved in the model file. With
  `--direction` (`default` or a path) it replays the test drafts with the system that reads
  its archetype from `Doppelgang.Direction` instead of tuning the selector.
  """

  use Mix.Task

  alias Doppelgang.{ArchetypeModel, ArchetypePick, PickModel}
  alias Doppelgang.ArchetypePick.{Data, Selector}
  alias Doppelgang.PickModel.Data, as: PickData

  @model "priv/pick_models/fdn_archetypes.etf"

  @impl true
  def run(args) do
    {opts, [command | _], _} =
      OptionParser.parse(args,
        strict: [
          epochs: :integer,
          seed: :integer,
          rate: :float,
          bdecay: :float,
          base: :string,
          out: :string,
          model: :string,
          dir: :string,
          tune: :integer,
          direction: :string,
          mu: :float,
          sharpen: :float,
          test: :integer
        ]
      )

    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:doppelgang)
    Doppelgang.MemoryWatchdog.ensure_started()

    case command do
      "train" -> train(opts)
      "select" -> select(opts)
      other -> Mix.raise("unknown command #{inspect(other)}; train or select")
    end
  end

  defp setup(opts) do
    dir = Keyword.get(opts, :dir, "data/17lands")
    data = PickData.load(dir)
    arch = ArchetypeModel.load("fdn")
    labels = Data.labels(arch, dir)
    {train, test} = PickData.split(data.drafts)
    {data, arch, labels, train, test}
  end

  defp train(opts) do
    {data, arch, labels, train, test} = setup(opts)
    base = PickModel.load(opts[:base])
    n = length(data.cards)
    true = base.names == Enum.map(data.cards, & &1.name)
    {fit, val} = Enum.split(train, round(length(train) * 0.97))
    {fit, fit_arch} = Data.labelled(fit, labels)
    {val, val_arch} = Data.labelled(val, labels)
    {test, test_arch} = Data.labelled(test, labels)
    info("drafts: fit #{length(fit)}, validation #{length(val)}, test #{length(test)}")

    tables = PickModel.tables(base)
    fit_data = PickData.tensors(fit, data.map, n)
    val_data = PickData.tensors(val, data.map, n)
    test_data = PickData.tensors(test, data.map, n)
    params = ArchetypePick.init(base.params, arch.k)
    started = System.monotonic_time(:second)

    params =
      ArchetypePick.train(fit_data, fit_arch, tables, Keyword.get(opts, :epochs, 4),
        params: params,
        seed: Keyword.get(opts, :seed, 1),
        rate: Keyword.get(opts, :rate, 0.002),
        bdecay: Keyword.get(opts, :bdecay, 2.0e-5),
        log: fn {epoch, loss, p} ->
          hits =
            p
            |> ArchetypePick.predict(tables, val_data, val_arch)
            |> Enum.zip(Nx.to_flat_list(val_data.label))
            |> Enum.count(fn {a, b} -> a == b end)

          info(
            "epoch #{epoch}: train loss #{Float.round(loss, 4)}, validation accuracy " <>
              "#{Float.round(100 * hits / Nx.axis_size(val_data.k, 0), 1)}"
          )
        end
      )

    info("trained in #{System.monotonic_time(:second) - started} s")

    model =
      ArchetypePick.model(
        params,
        PickModel.table(data.cards, base.keys, base.rarities),
        base.keys,
        base.embedding?,
        %{rarities: base.rarities, selector: Selector.defaults()}
      )

    cond_pred = ArchetypePick.predict(params, tables, test_data, test_arch)
    base_pred = PickModel.predict(base.params, tables, test_data)
    cond = Data.agreement(test, data.map, labels, cond_pred)
    plain = Data.agreement(test, data.map, labels, base_pred)
    report(arch, cond, plain)
    out = opts[:out] || @model
    ArchetypePick.save(model, out)
    info("saved #{out}")
  end

  defp report(arch, cond, plain) do
    line = fn label, r ->
      "#{String.pad_trailing(label, 18)} all #{Data.pct(r.all)} | late #{Data.pct(r.late)} | " <>
        "pack " <>
        Enum.map_join(0..2, "/", &Data.pct(r.by_pack[&1])) <>
        " | pick " <>
        Enum.map_join(["1-3", "4-6", "7-9", "10-14"], "/", &Data.pct(r.by_pick[&1]))
    end

    info(line.("pick network", plain))
    info(line.("conditioned (true)", cond))
    info("")
    info("per archetype (picks, pick network %, conditioned %):")
    names = arch |> ArchetypeModel.archetypes() |> Map.new(&{&1.id, &1.name})

    for id <- cond.by_type |> Map.keys() |> Enum.sort_by(&to_string/1) do
      {n, _} = cond.by_type[id]
      name = names[id] |> to_string() |> String.slice(0, 34) |> String.pad_trailing(35)

      info(
        "#{String.pad_leading(to_string(id), 3)} #{name} #{String.pad_leading("#{n}", 6)}  " <>
          "#{Data.pct(plain.by_type[id])}  #{Data.pct(cond.by_type[id])}"
      )
    end
  end

  ## Selector

  defp select(opts) do
    {data, arch, labels, train, test} = setup(opts)
    path = opts[:model] || @model
    model = ArchetypePick.load(path)
    base = PickModel.load() |> PickModel.ready()
    {test, _} = Data.labelled(test, labels)
    test = Enum.take(test, Keyword.get(opts, :test, 500))

    if opts[:direction] do
      direction = Doppelgang.Direction.load(if opts[:direction] == "default", do: nil)

      sharpen = Keyword.get(opts, :sharpen, 1.0)

      system =
        model
        |> Selector.system(arch, %{
          direction: direction,
          mu: Keyword.get(opts, :mu, 0.0),
          t_start: sharpen,
          t_end: sharpen
        })
        |> Selector.prepare(data.cards)

      info("replaying #{length(test)} test drafts with the direction model")
      rows = Enum.flat_map(test, &replay(system, base, &1, data, labels))
      selector_report(rows)
    else
      system = model |> Selector.system(arch) |> Selector.prepare(data.cards)
      {tune, _} = Data.labelled(train, labels)
      tune = Enum.take(tune, Keyword.get(opts, :tune, 300))

      info("tracing #{length(tune)} tuning drafts")
      traces = Enum.map(tune, &trace(system, &1, data, labels))
      best = tune_selector(system, traces)
      info("selector options: #{inspect(best)}")
      system = Selector.with_opts(system, best)

      info("replaying #{length(test)} test drafts")
      rows = Enum.flat_map(test, &replay(system, base, &1, data, labels))
      selector_report(rows)

      saved = ArchetypePick.load(path)
      ArchetypePick.save(%{saved | info: Map.put(saved.info, :selector, best)}, path)
    end
  end

  defp walk(system, draft, data, fun) do
    at = List.to_tuple(data.cards)
    pack_size = draft.picks |> hd() |> elem(2) |> length()

    {rows, _} =
      draft
      |> PickData.examples(data.map)
      |> Enum.map_reduce(Selector.new_state(system), fn e, state ->
        pack = Enum.map(e.pack, &elem(at, &1))
        pool = e.pool |> Enum.reverse() |> Enum.map(&elem(at, &1))
        state = Selector.observe(system, state, pack, pool, pack_size)
        {fun.(e, pack, pool, state), state}
      end)

    rows
  end

  defp trace(system, draft, data, labels) do
    rows =
      walk(system, draft, data, fn e, _pack, pool, state ->
        {length(pool), e.packno, Selector.evidence(system, state)}
      end)

    {labels[draft.draft_id], rows}
  end

  defp tune_selector(system, traces) do
    grid =
      for alpha <- [0.5, 1.0, 1.5],
          beta <- [0.0, 0.5, 1.0, 2.0],
          gamma <- [0.0, 8.0, 16.0],
          {t0, t1} <- [{1.0, 1.0}, {2.0, 0.8}, {3.0, 1.0}, {3.0, 0.6}],
          floor <- [0.0, 0.03, 0.1] do
        %{alpha: alpha, beta: beta, gamma: gamma, t_start: t0, t_end: t1, floor: floor}
      end

    scored =
      for opts <- grid do
        s = Selector.with_opts(system, opts)

        lls =
          for {final, rows} <- traces, {picks, _, ev} <- rows do
            p = s |> Selector.posterior(ev, picks) |> Enum.at(final)
            :math.log(max(p, 1.0e-9))
          end

        {Enum.sum(lls) / length(lls), opts}
      end

    {ll, best} = Enum.max_by(scored, &elem(&1, 0))

    plain =
      Enum.find(scored, fn {_, o} ->
        o.alpha == 1.0 and o.beta == 0.0 and o.gamma == 0.0 and o.t_start == 1.0 and
          o.floor == 0.0
      end)

    info(
      "tuning: mean log-likelihood #{Float.round(ll, 3)}, pool alone #{Float.round(elem(plain, 0), 3)}"
    )

    best
  end

  defp replay(system, base, draft, data, labels) do
    final = labels[draft.draft_id]

    walk(system, draft, data, fn e, pack, pool, state ->
      taken = length(pool)
      packno = min(e.packno, 2)
      newest = Enum.reverse(pool)
      post = Selector.posterior(system, Selector.evidence(system, state), taken)
      mixed = Selector.card_scores(system, post, pack, newest, packno, e.pick)
      per = ArchetypePick.archetype_scores(system.model, pack, newest, packno, e.pick)
      plain = PickModel.scores(base, pack, newest, packno, e.pick)
      want = Enum.find_index(e.pack, &(&1 == e.chosen))
      best = fn xs -> xs |> Enum.with_index() |> Enum.max_by(&elem(&1, 0)) |> elem(1) end

      %{
        picks: taken,
        packno: e.packno,
        pick: e.pick,
        p_final: Enum.at(post, final),
        top: best.(post) == final,
        system: best.(mixed) == want,
        oracle: best.(Enum.at(per, final)) == want,
        plain: best.(plain) == want
      }
    end)
  end

  defp selector_report(rows) do
    rate = fn rs, key ->
      "#{Float.round(100 * Enum.count(rs, &Map.fetch!(&1, key)) / max(length(rs), 1), 1)}"
    end

    info("n picks #{length(rows)}")
    info("by pick number (mean P(final archetype), posterior argmax = final %):")

    ranges = [{0, 0}, {1, 2}, {3, 5}, {6, 9}, {10, 14}, {15, 19}, {20, 27}, {28, 35}, {36, 44}]

    for {lo, hi} <- ranges do
      rs = Enum.filter(rows, &(&1.picks >= lo and &1.picks <= hi))
      m = Enum.sum(Enum.map(rs, & &1.p_final)) / max(length(rs), 1)
      info("  picks #{lo}-#{hi}: P #{Float.round(m, 3)}  argmax #{rate.(rs, :top)}")
    end

    info("top-1 agreement with the human pick (pick network | true archetype | system):")

    groups = [
      {"all", rows},
      {"packs 2-3, pick 7 on", Enum.filter(rows, &(&1.packno >= 1 and &1.pick >= 6))},
      {"pack 1", Enum.filter(rows, &(&1.packno == 0))},
      {"pack 2", Enum.filter(rows, &(&1.packno == 1))},
      {"pack 3", Enum.filter(rows, &(&1.packno >= 2))}
    ]

    for {label, rs} <- groups do
      info(
        "  #{String.pad_trailing(label, 22)} #{rate.(rs, :plain)} | #{rate.(rs, :oracle)} | " <>
          "#{rate.(rs, :system)}   (#{length(rs)})"
      )
    end
  end

  defp info(text), do: Mix.shell().info(text)
end
