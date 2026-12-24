defmodule Doppelgang.DraftRouter.Build do
  @moduledoc """
  Builds the base router from 17Lands drafts (`mix doppelgang.router`): per set, the sampled
  drafts, the set's deck types (the engine's own model where it has one, else
  `Doppelgang.DraftRouter.Types`), and training rows. Derived files are kept in an output
  folder, so a rerun only recomputes what is missing.

  Data from 17lands.com, CC BY 4.0.
  """

  alias Doppelgang.{ArchetypeLean, ArchetypeModel, DraftRouter}
  alias Doppelgang.DraftRouter.{Human, Train, Types}

  @positions [1, 2, 3, 5, 7, 9, 12, 15, 19, 24, 30, 38]
  @all_sets ~w(BLB BRO Cube_-_Powered DFT DMU DSK ECL EOE FDN FIN HOB LCI LTR MH3 MKM MOM MSH ONE OTJ PIO SOS TDM TLA WOE)

  def all_sets, do: @all_sets

  @doc """
  What a set contributes: `%{set, table, train, valid, test}` rows. Options: `:data` (17Lands
  folder), `:out`, `:per_mille` (sample of drafts, 40), `:train_drafts` (1000 drafts' rows at
  `@positions`), `:test_drafts` (all test drafts, every pick, up to this many, 400), `:engine`
  (use the engine's table for FDN, true), `:k` (types for fitted tables, 15).
  Returns nil when the set's files are missing or too small.
  """
  def prepare(set, opts) do
    out = Keyword.fetch!(opts, :out)
    engine? = Keyword.get(opts, :engine, true) and set == "FDN"
    tag = if engine?, do: "engine", else: "names"
    cache = Path.join(out, "#{set}.rows.#{tag}.etf")

    if File.exists?(cache) do
      cache |> File.read!() |> :erlang.binary_to_term()
    else
      result = compute(set, opts, engine?)
      if result, do: File.write!(cache, :erlang.term_to_binary(result))
      result
    end
  rescue
    e ->
      IO.puts(:stderr, "router: #{set} skipped: #{Exception.message(e)}")
      nil
  end

  defp compute(set, opts, engine?) do
    out = Keyword.fetch!(opts, :out)
    data = Keyword.fetch!(opts, :data)
    {dp, gp} = Human.files(data, set)

    if File.exists?(dp) and File.exists?(gp) do
      drafts = Human.drafts(set, data, out, Keyword.get(opts, :per_mille, 40))
      table = table(drafts, engine?, Keyword.get(opts, :k, 15))

      if table == nil or drafts == [] do
        nil
      else
        by = Enum.group_by(drafts, &Human.part(&1.id))
        train_n = Keyword.get(opts, :train_drafts, 1000)
        test_n = Keyword.get(opts, :test_drafts, 400)

        mk = fn list, positions ->
          Enum.flat_map(list, fn d ->
            Train.rows(table, d.packs, d.picks, d.final,
              positions: positions,
              draft: d.id,
              group: set,
              cards_total: length(d.picks)
            )
          end)
        end

        %{
          set: set,
          table_kind: if(engine?, do: :engine, else: :names),
          k: table.k,
          drafts: length(drafts),
          train: mk.(Enum.take(by[:train] || [], train_n), @positions),
          valid: mk.(Enum.take(by[:valid] || [], 300), @positions),
          test: mk.(Enum.take(by[:test] || [], test_n), nil),
          table: table
        }
      end
    end
  end

  defp table(drafts, true, _k) do
    model = ArchetypeModel.load("fdn")
    ArchetypeLean.table(model, Human.names(drafts)) |> DraftRouter.prepare()
  end

  defp table(drafts, false, k) do
    case Types.table(drafts, k: k) do
      nil -> nil
      t -> DraftRouter.prepare(t)
    end
  end

  @bot_envs %{
    pauper: "priv/archetype_models/pauper_champion",
    on_a_stick: "priv/archetype_models/on_a_stick_champion",
    ornithopters: "data/train/ornithopters/identify/champion",
    fdn: nil
  }

  def bot_envs, do: Map.keys(@bot_envs)

  @doc """
  Rows of bot pods in `env`: `%{env, table, train, test, train_pods, test_pods}` with
  `train` a list of pods (each a list of rows, `group` the env, `draft` `{pod, seat}`) of
  pods `1..pods` and `test` the pods `1001..1000+test_pods`, so the two never share a seed.
  Seats draft with the table's heuristic in four styles. `:identify_root` is where the
  environment's identification champion is read (default the main checkout).
  Options: `:pods` (60), `:test_pods` (20), `:out`, `:root`, `:concurrency` (3).
  """
  def bot_rows(env, opts) do
    out = Keyword.fetch!(opts, :out)
    cache = Path.join(out, "bot.#{env}.etf")

    if File.exists?(cache) do
      cache |> File.read!() |> :erlang.binary_to_term()
    else
      result = compute_bot(env, opts)
      File.write!(cache, :erlang.term_to_binary(result))
      result
    end
  end

  defp compute_bot(env, opts) do
    alias Doppelgang.{Builder, Drafter, Pod, TrainEnv}
    root = Keyword.get(opts, :root, File.cwd!())
    rel = Map.fetch!(@bot_envs, env)
    champions = if rel, do: %{identify: Path.join(root, rel)}, else: %{}
    ctx = TrainEnv.new(env, champions: champions)

    table =
      ArchetypeLean.table(ctx.archetypes, Enum.map(ctx.cards, & &1.name)) |> DraftRouter.prepare()

    builders = Map.new(0..7, &{&1, Builder.new([], base: ctx.base_builder)})
    pods = Keyword.get(opts, :pods, 60)
    test_pods = Keyword.get(opts, :test_pods, 20)

    run = fn pod ->
      drafters =
        Map.new(0..7, fn seat -> {seat, Drafter.heuristic(style(rem(seat + pod, 4)))} end)

      drafts = Pod.draft(ctx, pod, drafters)
      decks = Pod.decks(ctx, drafts, builders)

      Enum.flat_map(drafts, fn d ->
        Train.rows(
          table,
          Enum.map(d.packs, fn pack -> Enum.map(pack, & &1.name) end),
          Enum.map(d.picks, & &1.name),
          decks[d.seat],
          draft: {pod, d.seat},
          group: Atom.to_string(env),
          cards_total: length(d.picks),
          positions: if(pod > 1000, do: nil, else: @positions)
        )
      end)
    end

    map = fn range ->
      range
      |> Task.async_stream(run,
        max_concurrency: Keyword.get(opts, :concurrency, Doppelgang.Workers.default()),
        timeout: :infinity
      )
      |> Enum.map(fn {:ok, rows} -> rows end)
    end

    %{
      env: env,
      table: table,
      k: table.k,
      train: map.(1..pods),
      test: map.(1001..(1000 + test_pods))
    }
  end

  defp style(0), do: []
  defp style(1), do: [lean: 1.0, strength: 1.0]
  defp style(2), do: [commitment: 3.0]
  defp style(3), do: [noise: 0.6]
end
