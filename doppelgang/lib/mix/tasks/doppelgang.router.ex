defmodule Mix.Tasks.Doppelgang.Router do
  @shortdoc "Rebuilds the base draft router from 17Lands drafts"
  @moduledoc """
  Data from 17lands.com, CC BY 4.0.

      mix doppelgang.router build --out DIR [--data data/17lands] [--sets A,B] [--holdout A,B]
                                  [--epochs 12] [--save PATH]

  Samples each set's drafts (a hash of the draft id), fits the set's deck types (the engine's
  own model for FDN, card names alone for the others: `Doppelgang.DraftRouter.Types`),
  makes training rows (`Doppelgang.DraftRouter.Train.rows/5`), fits the router on every set's
  training drafts (the validation drafts choose the epoch and the temperature) and writes it
  to `priv/router_model.etf` (or `--save`). `--holdout` leaves whole sets out of the fit and
  prints the old rule's and the router's log loss and top-type accuracy on them; with it
  nothing is written unless `--save` is given. `--out` holds the derived files; a rerun reuses
  them. Reads the data folder, never writes it.
  """

  use Mix.Task

  alias Doppelgang.DraftRouter
  alias Doppelgang.DraftRouter.{Build, Train}

  @impl true
  def run(args) do
    {opts, [command | _], _} =
      OptionParser.parse(args,
        strict: [
          out: :string,
          data: :string,
          sets: :string,
          holdout: :string,
          epochs: :integer,
          save: :string
        ]
      )

    Mix.Task.run("app.config")
    Application.ensure_all_started(:doppelgang)

    case command do
      "build" -> build(opts)
      other -> Mix.raise("unknown command #{inspect(other)}; build")
    end
  end

  defp build(opts) do
    out = opts[:out] || Mix.raise("--out DIR is required")
    list = fn key, default -> if opts[key], do: String.split(opts[key], ","), else: default end
    sets = list.(:sets, Build.all_sets())
    holdout = list.(:holdout, [])
    build_opts = [data: Keyword.get(opts, :data, "data/17lands"), out: out]
    File.mkdir_p!(out)

    prep = for s <- sets, r = Build.prepare(s, build_opts), into: %{}, do: {s, r}
    fit_sets = for {s, _} <- prep, s not in holdout, do: s
    train = Enum.flat_map(fit_sets, &prep[&1].train)
    valid = Enum.flat_map(fit_sets, &prep[&1].valid)
    Mix.shell().info("fitting on #{length(fit_sets)} sets, #{length(train)} rows")

    router =
      Train.train(train, valid,
        epochs: Keyword.get(opts, :epochs, 12),
        sets: fit_sets,
        log: fn {epoch, loss, held} ->
          Mix.shell().info("epoch #{epoch}: #{loss} held #{held}")
        end
      )

    for s <- holdout, p = prep[s] do
      for {name, r} <- [{"rule", nil}, {"router", router}] do
        e = Train.evaluate(r, p.test)
        Mix.shell().info("#{s} #{name}: log loss #{Float.round(e.logloss, 3)}")
      end
    end

    if holdout == [] or opts[:save] do
      path = DraftRouter.save(router, opts[:save])
      Mix.shell().info("wrote #{path}")
    end
  end
end
