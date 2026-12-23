defmodule Doppelgang.IdentifyLoop do
  @moduledoc """
  The identification stage of the self-improving loop (`Doppelgang.StageLoop`), the first of a
  cycle and the same for every environment (a set or a cube): which decks are there to draft,
  build and play, how strong each is, and are there any that nobody has found.

  A champion is an *archetype set*: a topic model over deck lists read through the cards'
  mechanics (`Doppelgang.ArchetypeModel`, the format the draft, build and play stages already
  condition on) whose archetypes carry a stable `uid`, a name, their cards, and a `strength`
  (the archetype's decks' win rate against the field, shrunk towards 50% by the games behind
  it, with an interval; `Doppelgang.Identify.strengthen/3`), and the options it was fitted with.

  ## Exploration (a MAP-Elites archive and a bandit)

  - Generation 0 starts from card text alone (`Doppelgang.Identify.seed_candidates/2`: each
    colour pair's themes and plan, each colour's themes, build-arounds with heavy pips or a
    strong payoff), drafts pods in which every seat leans towards a different candidate, builds the
    decks and fits the first set. A set already saved for the environment (`priv/archetype_models`,
    from 17Lands data) is the starting champion instead.
  - Every generation's pods give two seats to drafters that lean by the champion set (the field)
    and six to *probes*: seats pushed towards one arm (an archetype of the set, or a candidate
    deck) chosen by UCB1 on the arms' win shares, so every arm is visited and a deck that played
    badly once is not forgotten. The decks play each other in a round robin.
  - Each deck falls in a niche (colours, game plan, main theme); the archive keeps each niche's
    best deck however weak the niche is. New candidates are mutations of the best ones (a
    shifted colour, a theme added or dropped, another plan, a split or a merge).
  - A deck that keeps being drafted but has no archetype of its own is *uncovered*, however it
    does in games: a candidate whose probe decks are spread over the set's archetypes (none has
    half of them), or a kind of deck (its colours and game plan, so an aggressive UR deck and a
    controlling one are two) whose decks are spread, or sit in the archetype of a commoner kind
    (`unseparated/2`). The next fit has one archetype more for each (at most three) and weighs
    those decks three times.

  ## Challengers

  Every generation refits the topic model on the newest decks (this stage's own, and the decks
  of the draft and build stages' pools) weighted by their results (`result_power`) and by how
  rare their niche is (`niche_power`), elites twice. Identities carry over by card fit
  (`Doppelgang.Identify.match/3`): a refit archetype that is the old one keeps its uid and name.
  The population round varies `k`, `sharp`, `niche_power`, `result_power`, `lean`, the UCB constant
  `ucb` and the clustering's random start `fit_seed`, at scales from 5% to 60% (`Doppelgang.StageLoop`).

  A challenger set is judged like a draft challenger (`versus/6`): pods in which half the seats
  draft leaning by the challenger set and half by the champion's, the decks built by the build
  champion and played by the play champion. It is not offered if it covers fewer of the archive's
  elite decks than the champion (an elite deck is covered when one archetype has at least half
  of its mixture).

  Telling decks apart need not win games by itself (they are drafted, built and played apart only
  afterwards), so a set that separates more kinds of deck than the champion's is taken as long as
  it is not significantly worse (`adopt?/5`).

  Each refit is also saved as `latest/` (same files as `champion/`), promoted or not, for the
  per-cycle report and `mix doppelgang.archetypes <env> --found <dir>`.

  ## Hand-off

  The champion's set is published as `model.etf` in `champion/` and, for the table and the
  other stages, `priv/archetype_models/<env>_champion/`; `priv/archetype_models/<env>.etf` too,
  unless that file is a 17Lands set's (only a file this stage wrote, marked by `<env>.identify`,
  is replaced). The draft and build stages read it (`Doppelgang.TrainEnv`, `Doppelgang.ArchetypeLean`).
  """

  alias Doppelgang.{ArchetypeLean, ArchetypeModel, Builder, Card, Drafter, DraftLoop, Identify}
  alias Doppelgang.{Pod, StageLoop, TrainEnv, Trophy}
  alias Doppelgang.ArchetypeModel.{Data, Report}

  @window 2400
  @max_cands 60
  @new_cands 3
  @probe_lean 2.0
  @probe_candidate 1.5
  @elite_boost 2.0
  @uncovered_boost 3.0
  # A kind of deck drafted in this many pods is a deck, not an accident; how many archetypes a
  # refit may add for those without one.
  @recurring 4
  @max_new 3
  @default [k: 16, sharp: 0.5, niche_power: 0.5, result_power: 1.0, lean: 1.0]

  def name, do: :identify

  def knobs(_champ) do
    [
      {:k, :int, 16, 4, 40},
      {:sharp, :float, 0.5, 0.05, 2.0},
      {:niche_power, :float, 0.5, 0.0, 1.5},
      {:result_power, :float, 1.0, 0.0, 3.0},
      {:lean, :float, 1.0, 0.1, 6.0},
      {:ucb, :float, 0.6, 0.1, 3.0},
      {:fit_seed, :int, 1, 0, 50}
    ]
  end

  def params(champ), do: champ.params

  # No archetype sets outside the loop's own champions to hold it to.
  def externals(_ctx), do: []

  @fit_keys [:k, :sharp, :niche_power, :result_power, :fit_seed]

  # A variant with other fitting options is refitted on the data of the generation (kept in the
  # loop's process by `train/5`); one with only another `lean` shares the model.
  def with_params(champ, params) do
    changed = Enum.any?(@fit_keys, &(params[&1] != champ.params[&1]))

    case {changed, Process.get(:identify_fit)} do
      {true, %{} = fit} ->
        {model, _} = fit_model(fit.ctx, fit.decks, params, fit.g, champ.model)
        %{champ | params: params, model: model}

      _ ->
        %{champ | params: params}
    end
  end

  def describe(%{model: model, params: p}),
    do:
      "#{model.k} archetypes (#{Enum.map_join(Enum.take(model.archetypes, 6), ", ", & &1.name)}...), #{inspect(p)}"

  ## Champion files

  def save(champ, dir) do
    File.mkdir_p!(dir)
    ArchetypeModel.save(champ.model, Path.join(dir, "model.etf"))
    File.write!(Path.join(dir, "params.etf"), :erlang.term_to_binary(champ.params))
    File.write!(Path.join(dir, "archetypes.txt"), summary_text(champ.model))
    publish_model(champ.model, dir)
    :ok
  end

  def load(_ctx, dir) do
    %{
      model: ArchetypeModel.load(Path.join(dir, "model.etf")),
      params: dir |> Path.join("params.etf") |> File.read!() |> :erlang.binary_to_term()
    }
  end

  # The single-file model the table loads (`ArchetypeModel.load/1`), written only when the
  # champion is being published to the table and never over a 17Lands model.
  defp publish_model(model, dir) do
    published? =
      Path.basename(dir) == "#{model.set}_champion" and
        Path.basename(Path.dirname(dir)) == "archetype_models"

    file = ArchetypeModel.path(model.set)
    marker = Path.rootname(file) <> ".identify"

    if published? and (not File.exists?(file) or File.exists?(marker)) do
      ArchetypeModel.save(model, file)
      File.write!(marker, "written by Doppelgang.IdentifyLoop\n")
    end
  end

  @doc "A text report of the set: per archetype its uid, name, colours, share, strength and cards; then the colours' strengths."
  def summary_text(model) do
    lines =
      for a <- Enum.sort_by(model.archetypes, &(-&1.share)) do
        cards = a.belongs |> Enum.take(8) |> Enum.map_join("; ", &elem(&1, 0))

        "##{Map.get(a, :uid, a.id)} #{a.name} [#{a.pair}] #{pct(a.share)} of decks, " <>
          "strength #{signed(Map.get(a, :strength))} [#{signed(Map.get(a, :strength_low))}, #{signed(Map.get(a, :strength_high))}] " <>
          "(#{round(Map.get(a, :games, 0))} games): #{cards}"
      end

    colours =
      model.archetypes
      |> Identify.colour_strength()
      |> Enum.map_join(", ", fn {c, s} -> "#{c} #{signed(s)}" end)

    Enum.join(lines, "\n") <> "\ncolour strength: #{colours}\n"
  end

  ## Start

  def initial(ctx, cfg) do
    st = env_state(ctx)

    if File.exists?(ArchetypeModel.path(ctx.name)) do
      cfg.say.("identify: starting from the saved archetype set of #{ctx.name}")
      File.mkdir_p!(cfg.dir)
      write_state(cfg, new_state(st))
      %{model: ArchetypeModel.load(ctx.name), params: @default}
    else
      cfg.say.("identify: no saved set; drafting #{cfg.pods} probe pods from card text")
      state = new_state(st)
      {entries, state} = bootstrap(ctx, cfg, st, state)
      state = add_entries(state, entries, st)
      write_state(cfg, state)
      {model, _} = fit_model(ctx, state.decks, @default, 0, nil)
      %{model: model, params: @default}
    end
  end

  defp new_state(st) do
    %{
      archive: Identify.archive_new(),
      cands: Map.new(st.seeds, &{&1.id, %{desc: &1, born: 0}}),
      arms: %{},
      decks: []
    }
  end

  # Draft-only pods (no games): every seat leans towards another candidate.
  defp bootstrap(ctx, cfg, st, state) do
    builder = builder(ctx)
    base = base_drafter(ctx)
    ids = Map.keys(state.cands) |> Enum.sort()

    pods =
      StageLoop.pmap(1..cfg.pods, cfg.workers, [], %{stage: :identify, g: 0}, fn i ->
        seed = 500_000 + i
        arms = Identify.pick_arms(%{}, ids, 8, seed)

        drafters =
          arms
          |> Enum.with_index()
          |> Map.new(fn {id, seat} ->
            {seat, Drafter.leaning(base, candidate_spec(state.cands[id].desc, st))}
          end)

        decks =
          ctx
          |> Pod.draft(seed, drafters)
          |> then(&Pod.decks(ctx, &1, Map.new(0..7, fn s -> {s, builder} end)))

        for {seat, cards} <- decks,
            do: entry(cards, "cand:" <> Enum.at(arms, seat), "g0-#{i}", 0, 0.0, 0, seat)
      end)

    {List.flatten(pods), state}
  end

  ## Environment

  # What is computed once per environment in this process: the cards' attributes and the
  # first candidates.
  defp env_state(ctx) do
    key = {:identify_env, ctx.name}

    case :persistent_term.get(key, nil) do
      nil ->
        infos = Identify.infos(ctx.cards)
        st = %{infos: infos, seeds: Identify.seed_candidates(infos, ctx.cards)}
        :persistent_term.put(key, st)
        st

      st ->
        st
    end
  end

  defp candidate_spec(desc, st),
    do: ArchetypeLean.fixed(Identify.weights(desc, st.infos), @probe_candidate)

  defp base_drafter(ctx) do
    case TrainEnv.champion_dir(ctx, :draft) do
      nil -> Drafter.heuristic()
      dir -> Drafter.load(dir)
    end
  end

  defp builder(ctx) do
    case TrainEnv.champion_dir(ctx, :build) do
      nil -> Builder.new([], base: ctx.base_builder)
      dir -> Builder.load(dir)
    end
  end

  ## State file

  defp state_file(cfg), do: Path.join(cfg.dir, "archive.etf")

  defp read_state(ctx, cfg) do
    file = state_file(cfg)

    if File.exists?(file),
      do: file |> File.read!() |> :erlang.binary_to_term(),
      else: new_state(env_state(ctx))
  end

  defp write_state(cfg, state),
    do: File.write!(state_file(cfg), :erlang.term_to_binary(state, [:compressed]))

  ## Decks

  defp entry(cards, arm, pod, gen, wins, games, seat) do
    n = Identify.niche(cards)

    %{
      id: "#{pod}-#{seat}",
      cards: cards,
      arm: arm,
      pod: pod,
      gen: gen,
      wins: wins,
      games: games,
      niche: n.key,
      colours: n.colours
    }
  end

  # Entries into the state: the window of decks, the archive and the arms' statistics.
  defp add_entries(state, entries, _st) do
    probes = for e <- entries, e.games > 0, e.arm != "field", do: e

    arms =
      Enum.reduce(probes, state.arms, fn e, acc ->
        Map.update(acc, e.arm, %{n: 1, sum: share(e)}, &%{n: &1.n + 1, sum: &1.sum + share(e)})
      end)

    %{
      state
      | decks: Enum.take(entries ++ state.decks, @window),
        archive: Identify.archive_add(state.archive, entries),
        arms: arms
    }
  end

  defp share(e), do: Identify.share(e)

  ## Self-play

  def generate(ctx, cfg, champ, _rivals, g) do
    st = env_state(ctx)
    state = read_state(ctx, cfg)
    base = base_drafter(ctx)
    builder = builder(ctx)
    table = ArchetypeLean.table(champ.model, Enum.map(ctx.cards, & &1.name))

    arch_arms = for a <- champ.model.archetypes, do: {"arch:#{Map.get(a, :uid, a.id)}", a.id}
    cand_arms = for {id, _} <- state.cands, do: {"cand:" <> id, nil}
    arms = arch_arms ++ cand_arms
    ids = arms |> Enum.map(&elem(&1, 0)) |> Enum.sort()
    index = Map.new(arch_arms)

    field =
      Drafter.leaning(base, ArchetypeLean.spec(table, lean: champ.params[:lean], strength: 1.0))

    spec_of = fn
      "arch:" <> _ = id -> ArchetypeLean.spec(table, [lean: @probe_lean], force: index[id])
      "cand:" <> cid -> candidate_spec(state.cands[cid].desc, st)
    end

    plan =
      Identify.plan_arms(state.arms, ids, cfg.pods, 6, g, Keyword.get(champ.params, :ucb, 0.6))

    pods =
      StageLoop.pmap(1..cfg.pods, cfg.workers, nil, %{stage: :identify, g: g}, fn i ->
        seed = g * 1000 + i
        chosen = Enum.at(plan, i - 1)

        seats = chosen |> Enum.with_index(2) |> Map.new(fn {id, seat} -> {seat, id} end)

        drafters =
          Map.new(0..7, fn seat ->
            case seats[seat] do
              nil -> {seat, field}
              id -> {seat, Drafter.leaning(base, spec_of.(id))}
            end
          end)

        decks =
          ctx
          |> Pod.draft(seed, drafters)
          |> then(&Pod.decks(ctx, &1, Map.new(0..7, fn s -> {s, builder} end)))

        points = round_robin(ctx, decks, seed)

        for {seat, cards} <- decks do
          entry(cards, seats[seat] || "field", "#{g}-#{i}", g, points[seat], 7, seat)
        end
      end)
      |> Enum.reject(&is_nil/1)
      |> List.flatten()

    state = add_entries(state, pods, st)
    state = update_candidates(state, st, g)
    write_state(cfg, state)

    probes = Enum.filter(pods, &(&1.arm != "field"))
    best = probes |> Enum.sort_by(&(-share(&1))) |> Enum.take(3)

    %{
      decks: pods,
      summary:
        "#{length(pods)} decks from #{cfg.pods} pods, #{length(probes)} probes over #{probes |> Enum.map(& &1.arm) |> Enum.uniq() |> length()} of #{length(ids)} arms, " <>
          "#{map_size(state.archive.elites)} niches in the archive (#{length(Identify.strong_niches(state.archive))} strong); best probes: " <>
          Enum.map_join(best, ", ", &"#{&1.arm} #{pct(share(&1))}")
    }
  end

  # Points of each seat's deck against the other seven (win 1, draw or no result 0.5).
  defp round_robin(ctx, decks, seed) do
    seats = Enum.sort(Map.keys(decks))

    for a <- seats, b <- seats, a < b, reduce: Map.new(seats, &{&1, 0.0}) do
      acc ->
        r = Pod.play(ctx, decks[a], decks[b], seed * 100 + a * 10 + b, rem(a + b, 2))
        p = Trophy.points(r)
        acc |> Map.update!(a, &(&1 + p)) |> Map.update!(b, &(&1 + 1.0 - p))
    end
  end

  # New candidates as mutations of the arms doing best; the worst mutations go when there are too many.
  defp update_candidates(state, st, g) do
    stats = fn id -> Map.get(state.arms, "cand:" <> id, %{n: 0, sum: 0.0}) end
    mean = fn id -> with %{n: n, sum: s} when n > 0 <- stats.(id), do: s / n, else: (_ -> 0.5) end

    ranked =
      state.cands
      |> Map.keys()
      |> Enum.filter(&(stats.(&1).n >= 2))
      |> Enum.sort_by(&{-mean.(&1), &1})

    descs = for {_, %{desc: d}} <- state.cands, do: d

    fresh =
      for {id, k} <- Enum.with_index(Enum.take(ranked, @new_cands)),
          d = Identify.mutate(state.cands[id].desc, descs, st.infos, g * 100 + k),
          not Map.has_key?(state.cands, d.id),
          do: d

    cands = Enum.reduce(fresh, state.cands, &Map.put(&2, &1.id, %{desc: &1, born: g}))

    cands =
      if map_size(cands) > @max_cands do
        drop =
          cands
          |> Enum.filter(fn {_, c} -> c.desc.origin == :mutation end)
          |> Enum.filter(fn {id, _} -> stats.(id).n >= 6 end)
          |> Enum.sort_by(fn {id, _} -> {mean.(id), id} end)
          |> Enum.take(map_size(cands) - @max_cands)
          |> Enum.map(&elem(&1, 0))

        Map.drop(cands, drop)
      else
        cands
      end

    %{state | cands: cands}
  end

  ## Training

  def train(ctx, cfg, champ, _pooled, g) do
    state = read_state(ctx, cfg)
    siblings = sibling_decks(cfg)
    decks = dedupe(state.decks ++ siblings)

    kinds = unseparated(decks, &top_type(champ.model, &1))
    uncovered = Enum.take(Enum.map(kinds, &{:kind, &1}) ++ uncovered(state, champ), @max_new)

    elites =
      for {key, e} <- state.archive.elites,
          do: %{
            id: "elite-#{key}",
            cards: e.cards,
            wins: e.wins,
            games: e.games,
            arm: "elite",
            pod: "elite-#{key}",
            gen: g,
            niche: key,
            colours: String.replace(key, ~r"/.*", "")
          }

    decks =
      (decks ++ elites)
      |> dedupe()
      |> Enum.map(fn d ->
        w =
          cond do
            d.arm == "elite" or
                (Map.has_key?(state.archive.elites, d.niche) and
                   state.archive.elites[d.niche].cards == d.cards) ->
              @elite_boost

            d.arm in uncovered or {:kind, kind(d)} in uncovered ->
              @uncovered_boost

            true ->
              1.0
          end

        Map.put(d, :boost, w)
      end)

    Process.put(:identify_fit, %{ctx: ctx, decks: decks, g: g})
    params = Keyword.update!(champ.params, :k, &min(&1 + length(uncovered), 40))

    if length(decks) < 40 do
      {[], "kept: #{length(decks)} decks, too few to refit"}
    else
      {model, match} = fit_model(ctx, decks, params, g, champ.model)
      cand = %{champ | model: model}
      # The newest refit is kept as it is, promoted or not, for reports and the owner check.
      save(cand, Path.join(cfg.dir, "latest"))
      note = describe_match(match, model, decks, uncovered, state)
      say_set(cfg, model)

      if covered(model, state.archive) + 1 < covered(champ.model, state.archive) do
        {[],
         note <>
           "; refit dropped from #{covered(champ.model, state.archive)} to #{covered(model, state.archive)} elite niches covered: not offered"}
      else
        {[{"refit on #{length(decks)} decks", cand}], note}
      end
    end
  end

  # Candidates whose decks sit in no single archetype, whatever they win; most decks first.
  defp uncovered(state, champ) do
    found =
      for {"cand:" <> id = arm, %{n: n}} <- state.arms,
          n >= 4,
          Map.has_key?(state.cands, id),
          decks = state.decks |> Enum.filter(&(&1.arm == arm)) |> Enum.take(8),
          length(decks) >= 3,
          purity(champ.model, decks) < 0.5,
          do: {n, arm}

    found |> Enum.sort(:desc) |> Enum.map(&elem(&1, 1))
  end

  # What a deck is, coarsely: its colours and game plan ("UR/aggro").
  defp kind(%{niche: niche}), do: niche |> String.split("/") |> Enum.take(2) |> Enum.join("/")

  defp top_type(model, d) do
    model
    |> ArchetypeModel.pool_mixture(d.cards)
    |> Enum.with_index()
    |> Enum.max()
    |> elem(1)
  end

  @doc """
  The kinds of deck (colours and game plan) drafted in at least four pods of `decks`, each with
  the archetype most of its decks are in: `[{kind, archetype | nil}]`, commonest first; nil when
  no archetype has half of them. `top` gives a deck's archetype.
  """
  def kinds(decks, top) do
    decks
    |> Enum.group_by(&kind/1)
    |> Enum.map(fn {kind, ds} -> {kind, ds, ds |> Enum.uniq_by(& &1.pod) |> length()} end)
    |> Enum.filter(fn {_, _, pods} -> pods >= @recurring end)
    |> Enum.sort_by(fn {kind, _, pods} -> {-pods, kind} end)
    |> Enum.map(fn {kind, ds, _} ->
      {type, n} = ds |> Enum.frequencies_by(top) |> Enum.max_by(&elem(&1, 1))
      {kind, if(n * 2 >= length(ds), do: type)}
    end)
  end

  @doc "The `kinds/2` without an archetype of their own: spread over several, or in a commoner kind's."
  def unseparated(decks, top) do
    {out, _} =
      decks
      |> kinds(top)
      |> Enum.reduce({[], MapSet.new()}, fn {kind, type}, {out, taken} ->
        if type == nil or type in taken,
          do: {[kind | out], taken},
          else: {out, MapSet.put(taken, type)}
      end)

    Enum.reverse(out)
  end

  @doc "How many archetypes are some recurring kind of deck's own."
  def separated(decks, top),
    do: length(kinds(decks, top)) - length(unseparated(decks, top))

  @doc """
  Whether a challenger set that did not win is taken all the same: it separates more kinds of
  deck than the champion's and is not significantly worse.
  """
  def adopt?(_ctx, _cfg, cand, champ, result) do
    case Process.get(:identify_fit) do
      %{decks: decks} ->
        result.high >= 0.5 and
          separated(decks, &top_type(cand.model, &1)) >
            separated(decks, &top_type(champ.model, &1))

      _ ->
        false
    end
  end

  defp purity(model, decks) do
    top =
      for d <- decks,
          do:
            d.cards
            |> then(&ArchetypeModel.pool_mixture(model, &1))
            |> Enum.with_index()
            |> Enum.max()
            |> elem(1)

    top |> Enum.frequencies() |> Map.values() |> Enum.max() |> Kernel./(length(top))
  end

  @doc false
  # The number of the archive's elite decks one archetype of `model` has at least half of.
  def covered(model, archive) do
    Enum.count(archive.elites, fn {_, e} ->
      model |> ArchetypeModel.pool_mixture(e.cards) |> Enum.max() >= 0.5
    end)
  end

  # Decks and results of the draft and build stages' pools (decks of the natural bots).
  defp sibling_decks(cfg) do
    root = Path.dirname(cfg.dir)

    for stage <- ["draft", "build"],
        file <-
          Path.wildcard(Path.join([root, stage, "pool", "gen_*.etf"]))
          |> Enum.sort()
          |> Enum.take(-3),
        reduce: %{} do
      acc ->
        data = file |> File.read!() |> :erlang.binary_to_term()

        Enum.reduce(Map.get(data, :games, []), acc, fn
          {a, b, a_won?, seed}, acc when is_list(a) and is_list(b) ->
            acc
            |> bump(a, if(a_won?, do: 1.0, else: 0.0), seed, stage)
            |> bump(b, if(a_won?, do: 0.0, else: 1.0), seed, stage)

          _, acc ->
            acc
        end)
    end
    |> Map.values()
    |> Enum.take(600)
    |> Enum.map(fn {cards, wins, games, pod} ->
      entry(cards, "field", pod, 0, wins, games, :erlang.phash2(Enum.sort(cards)))
    end)
  end

  defp bump(acc, cards, points, seed, stage) do
    key = :erlang.phash2(Enum.sort(cards))

    Map.update(acc, key, {cards, points, 1, "#{stage}-#{seed}"}, fn {c, w, n, p} ->
      {c, w + points, n + 1, p}
    end)
  end

  defp dedupe(decks), do: Enum.uniq_by(decks, &:erlang.phash2({Enum.sort(&1.cards), &1.pod}))

  ## Fitting

  @doc false
  # The topic model fitted on `decks` with `params`; `old` (a model) gives the new archetypes the
  # identities of the old ones. Returns `{model, match}`.
  def fit_model(ctx, decks, params, seed, old) do
    names = decks |> Enum.flat_map(&Doppelgang.Companion.starting(&1.cards)) |> Enum.uniq()
    index = names |> Enum.with_index() |> Map.new()
    weights = deck_weights(decks, params)

    raw = %{
      names: names,
      decks:
        for {d, w} <- Enum.zip(decks, weights) do
          %{
            cards:
              d.cards
              |> Doppelgang.Companion.starting()
              |> Enum.frequencies()
              |> Enum.map(fn {n, c} -> {index[n], c} end),
            wins: if(d.games > 0, do: d.wins, else: 0.5),
            games: max(d.games, 1),
            colours: d.colours,
            draft_id: d.pod,
            win_rate: nil,
            n_games: nil,
            weight: w
          }
        end
    }

    rows = length(decks)
    batch = max(16, min(64, div(rows, 4)))

    result =
      Report.run(raw,
        k: round(params[:k]),
        lam_sharp: params[:sharp],
        epochs: 40,
        batch: batch,
        seed: seed + 1 + Keyword.get(params, :fit_seed, 0),
        set: ctx.name
      )

    per = Enum.sum(Enum.map(decks, & &1.games)) / max(rows, 1)
    model = result.model
    model = %{model | archetypes: Identify.strengthen(model.archetypes, rows, max(per, 1.0))}
    stabilise(ctx, model, old)
  end

  @doc false
  # Result weight, niche rarity weight (their product normalised to mean 1) times the deck's boost.
  def deck_weights(decks, params) do
    counts = decks |> Enum.map(& &1.niche) |> Enum.frequencies()
    mean_count = rows_mean(counts)

    raw =
      for d <- decks do
        s = if d.games > 0, do: share(d), else: 0.5
        result = :math.pow(s / 0.5, params[:result_power])
        rare = :math.pow(mean_count / counts[d.niche], params[:niche_power])
        result * rare * Map.get(d, :boost, 1.0)
      end

    mean = Enum.sum(raw) / max(length(raw), 1)
    Enum.map(raw, &(&1 / max(mean, 1.0e-9)))
  end

  defp rows_mean(counts), do: Enum.sum(Map.values(counts)) / max(map_size(counts), 1)

  # Gives each archetype of `new` the uid and name of the old one it is (by card fit).
  defp stabilise(_ctx, model, nil) do
    archetypes = for a <- model.archetypes, do: Map.put(a, :uid, a.id)
    {%{model | archetypes: archetypes}, nil}
  end

  defp stabilise(ctx, model, old) do
    names = ctx.cards |> Enum.map(& &1.name) |> Enum.uniq()
    fo = ArchetypeModel.fits(old, names)
    fnew = ArchetypeModel.fits(model, names)
    common = for n <- names, Map.has_key?(fo, n), Map.has_key?(fnew, n), do: n
    sig = fn fits, k -> for j <- 0..(k - 1), do: Identify.signature(fits, common, j) end
    match = Identify.match(sig.(fo, old.k), sig.(fnew, model.k))
    old_arch = List.to_tuple(old.archetypes)
    by_new = Map.new(match.pairs, fn {i, j} -> {j, elem(old_arch, i)} end)
    next = Enum.max(for a <- old.archetypes, do: Map.get(a, :uid, a.id)) + 1

    {archetypes, _} =
      Enum.map_reduce(Enum.with_index(model.archetypes), next, fn {a, j}, next ->
        case by_new[j] do
          nil -> {Map.put(a, :uid, next), next + 1}
          o -> {a |> Map.put(:uid, Map.get(o, :uid, o.id)) |> Map.put(:name, o.name), next}
        end
      end)

    {%{model | archetypes: archetypes},
     Map.put(match, :old_uids, Enum.map(old.archetypes, &Map.get(&1, :uid, &1.id)))}
  end

  ## Reports

  defp describe_match(nil, model, decks, _, _),
    do: "first set: #{model.k} archetypes from #{length(decks)} decks"

  defp describe_match(match, model, decks, uncovered, state) do
    "#{model.k} archetypes from #{length(decks)} decks: #{length(match.pairs)} kept their identity, " <>
      "#{length(match.new)} new, #{length(match.split)} split off, #{length(match.merged)} merged, " <>
      "#{length(match.dropped)} dropped; #{length(uncovered)} uncovered candidates; " <>
      "#{covered(model, state.archive)} of #{map_size(state.archive.elites)} elite niches covered"
  end

  defp say_set(cfg, model) do
    for line <- model |> summary_text() |> String.split("\n", trim: true),
        do: cfg.say.("  " <> line)
  end

  ## Evaluation

  def versus(ctx, cfg, cand, ref, pairs, seed) do
    builder = builder(ctx)
    base = base_drafter(ctx)
    names = Enum.map(ctx.cards, & &1.name)
    dc = conditioned(base, cand, names)
    dr = conditioned(base, ref, names)

    results =
      StageLoop.pmap(
        1..pairs,
        cfg.workers,
        {0.5, %{crash: 2}},
        %{stage: :identify, seed: seed},
        fn i ->
          pod_seed = seed * 1000 + i
          {a, ta} = DraftLoop.eval_pod(ctx, builder, dc, dr, pod_seed, 0)
          {b, tb} = DraftLoop.eval_pod(ctx, builder, dc, dr, pod_seed, 1)
          {(a + b) / 2, Map.merge(ta, tb, fn _, x, y -> x + y end)}
        end
      )

    StageLoop.result(
      Enum.map(results, &elem(&1, 0)),
      results
      |> Enum.map(&elem(&1, 1))
      |> Enum.reduce(%{}, &Map.merge(&2, &1, fn _, x, y -> x + y end))
    )
  end

  # The base drafter leaning by a champion set, its strength prior included.
  defp conditioned(base, champ, names) do
    table = ArchetypeLean.table(champ.model, names)
    Drafter.leaning(base, ArchetypeLean.spec(table, lean: champ.params[:lean], strength: 1.0))
  end

  # No games: how well the set explains a sample of the decks and the elites (mixtures with one
  # clear archetype), how many elite niches it covers and how many archetypes are alive.
  def proxy(_ctx, cfg, cand, ref, _pairs, _seed) do
    fit = Process.get(:identify_fit)
    state = if fit, do: read_archive(cfg), else: nil

    case fit do
      nil ->
        0.5

      %{decks: decks} ->
        sample = decks |> Enum.sort_by(&:erlang.phash2(&1.id)) |> Enum.take(60)
        score = fn m -> set_score(m, sample, state.archive) end
        0.5 + 0.5 * :math.tanh(5.0 * (score.(cand.model) - score.(ref.model)))
    end
  end

  defp read_archive(cfg),
    do: cfg |> state_file() |> File.read!() |> :erlang.binary_to_term() |> Map.take([:archive])

  defp set_score(model, sample, archive) do
    clarity =
      Enum.sum(for d <- sample, do: model |> ArchetypeModel.pool_mixture(d.cards) |> Enum.max()) /
        max(length(sample), 1)

    coverage = covered(model, archive) / max(map_size(archive.elites), 1)
    alive = Enum.count(model.archetypes, &(&1.share >= 0.02)) / model.k
    0.4 * clarity + 0.4 * coverage + 0.2 * alive
  end

  defp pct(nil), do: "-"
  defp pct(x), do: "#{Float.round(x * 100, 1)}%"
  defp signed(nil), do: "-"
  defp signed(x), do: "#{if x >= 0, do: "+", else: ""}#{Float.round(x * 100, 1)}%"

  @doc false
  def card_known?(name), do: Card.card?(name) and Data.in_vocabulary?(name)
end
