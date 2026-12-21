defmodule Mix.Tasks.Doppelgang.PlayLoop do
  @shortdoc "Champion/challenger loop on the trophy decks (resumable)"

  @moduledoc """
  See `Doppelgang.PlayLoop`.

      mix doppelgang.play_loop --hours 8
      mix doppelgang.play_loop --env on_a_stick --hours 3
      mix doppelgang.play_loop --dir data/play_loop --gens 3 --games 500 --cap 1000

  Options: `--env` (an environment, such as `on_a_stick`; `--set` is the old name; Foundations by
  default; its folder is `data/play_loop/<env>`, Foundations' `data/play_loop`), `--dir`, `--hours`, `--gens`, `--games` (self-play per generation),
  `--batch`, `--cap` (pairs), `--pool` (generations of positions), `--epochs`, `--workers`,
  `--report-every`, `--tune-every`, `--initial` (agent options as `learn=true,perturb=0.15`).
  `--entity` also offers the network `mix doppelgang.entity` saved (`--entity-dir`, default
  `data/entity/<env>`) as a challenger. Rerun with the same `--dir` to resume.
  """

  use Mix.Task

  @switches [
    dir: :string,
    set: :string,
    env: :string,
    pods: :integer,
    rounds: :integer,
    hours: :float,
    gens: :integer,
    games: :integer,
    batch: :integer,
    cap: :integer,
    pool: :integer,
    epochs: :integer,
    workers: :integer,
    report_every: :integer,
    tune_every: :integer,
    initial: :string,
    report_pairs: :integer,
    pop_pairs: :integer,
    teach_rate: :float,
    test_promote: :boolean,
    entity: :boolean,
    entity_dir: :string,
    confirm_pairs: :integer,
    league_pairs: :integer
  ]

  @impl Mix.Task
  def run(args) do
    {opts, _, _} = OptionParser.parse(args, strict: @switches)
    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:doppelgang)
    Doppelgang.MemoryWatchdog.ensure_started()
    {:ok, _} = Application.ensure_all_started(:exla)

    # Only names of environments are accepted.
    opts =
      case Keyword.pop(opts, :env) do
        {nil, opts} -> opts
        {name, opts} -> Keyword.put(opts, :set, to_string(Doppelgang.Environment.parse!(name)))
      end

    opts =
      Keyword.update(opts, :initial, nil, &parse_initial/1) |> Enum.reject(&match?({_, nil}, &1))

    Doppelgang.PlayLoop.run(opts)
  end

  # "learn=true,perturb=0.15,learn=priority+target"
  defp parse_initial(text) do
    for pair <- String.split(text, ","), [k, v] = String.split(pair, "=", parts: 2) do
      {key(k), value(v)}
    end
  end

  @known ~w(learn perturb learn_margin consider_margin attack_margin block_at consider_worlds perturb_mode)a
  defp key(k), do: Enum.find(@known, &(Atom.to_string(&1) == k)) || raise("unknown option #{k}")

  defp value("true"), do: true
  defp value("false"), do: false

  defp value(v) do
    cond do
      String.contains?(v, "+") -> v |> String.split("+") |> Enum.map(&piece/1)
      match?({_, ""}, Float.parse(v)) -> elem(Float.parse(v), 0)
      match?({_, ""}, Integer.parse(v)) -> elem(Integer.parse(v), 0)
      true -> [piece(v)]
    end
  end

  defp piece(p),
    do:
      Enum.find(~w(priority target discard block)a, &(Atom.to_string(&1) == p)) ||
        raise("unknown piece #{p}")
end
