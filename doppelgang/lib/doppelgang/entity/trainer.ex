defmodule Doppelgang.Entity.Trainer do
  @moduledoc """
  Training the entity network (`Doppelgang.Entity.Net`) and its belief
  (`Doppelgang.Entity.Belief`), and the loop that runs it unattended for an environment.

  `run/1` (see `mix doppelgang.entity`):

    1. Behaviour cloning: games played by the champion's rules agent
       (`Doppelgang.Champion.opts/1`) with exploration give positions, the rules' choices
       (policy labels), the outcomes (value labels) and the opponent's real hands afterwards
       (belief labels). The belief is fitted first; then the network on positions that carry
       the belief's guess of the opponent's hand.
    2. Each iteration after: the network plays itself (and sometimes the champion), a share
       of decisions is labelled by the look-ahead teacher (`Doppelgang.Entity.Teacher`, expert
       iteration), outcomes label the value, and both networks are refitted on the last
       iterations' positions plus the behaviour-cloning ones.
    3. After every iteration the network plays the champion mirror-matched on held-out trophy
       decks (`Doppelgang.Trophy.mirror/5`); its numbers (policy accuracy on held-out games,
       value log loss against the champion's value network at the same positions, belief log
       loss against the prior) and the result go to `summary.txt`. The network is saved
       to `latest.etf` for `Doppelgang.PlayLoop` to take as a challenger.

  Everything lives in `dir` (default `data/entity/<env>`); rerunning resumes from `latest.etf`.
  """

  alias Doppelgang.{Champion, Trophy}
  alias Doppelgang.Entity.{Belief, Encode, Net, SelfPlay, Server}

  ## Data

  @doc """
  Plays `games` games on `decks` (a list of decklists) with `cfg` (see `SelfPlay.game/4`) in
  `workers` parallel games, game `i` seeded from `seed + i`; one in five games is held out.
  Returns `%{train: rows, held: rows}`. A game that crashes or hangs gives no rows.
  """
  def generate(decks, cfg, games, opts \\ []) do
    workers = Keyword.get(opts, :workers, Doppelgang.Workers.default())
    seed = Keyword.get(opts, :seed, 1)
    timeout = Keyword.get(opts, :timeout, 300_000)

    results =
      1..games
      |> Task.async_stream(
        fn i ->
          rng = :rand.seed_s(:exsss, {seed, i, 41})
          {a, rng} = pick(decks, rng)
          {b, _} = pick(decks, rng)

          rows =
            case Trophy.guard(fn -> safe_game(a, b, seed * 10_000_000 + i, cfg) end, timeout) do
              {:ok, rows} ->
                rows

              failure ->
                Doppelgang.CrashLog.record(
                  if(failure == :timeout, do: :timeout, else: :crash),
                  nil,
                  [],
                  %{
                    deck_a: a,
                    deck_b: b,
                    opts_a: [],
                    opts_b: [],
                    seed: seed * 10_000_000 + i,
                    first: 0,
                    where: {:entity_selfplay, failure}
                  }
                )

                []
            end

          {rem(i, 5) == 0, rows}
        end,
        max_concurrency: workers,
        timeout: :infinity
      )
      |> Enum.map(fn {:ok, r} -> r end)

    %{
      held: for({true, rows} <- results, r <- rows, do: r),
      train: for({false, rows} <- results, r <- rows, do: r)
    }
  end

  defp safe_game(a, b, seed, cfg) do
    SelfPlay.game(a, b, seed, cfg)
  rescue
    e ->
      Doppelgang.CrashLog.record(:crash, e, __STACKTRACE__, %{
        deck_a: a,
        deck_b: b,
        opts_a: [],
        opts_b: [],
        seed: seed,
        first: 0,
        where: :entity_selfplay
      })

      []
  end

  defp pick(list, rng) do
    {i, rng} = :rand.uniform_s(length(list), rng)
    {Enum.at(list, i - 1), rng}
  end

  ## Batches

  defp group_key(p) do
    {rows, opts} = Net.buckets()

    {Enum.find(rows, List.last(rows), &(&1 >= p.n)),
     Enum.find(opts, List.last(opts), &(&1 >= p.a))}
  end

  # Shuffled batches of exactly `size` rows of one shape (a remainder is dropped for the epoch,
  # which a shuffle brings back another time).
  defp batches(rows, size, rng) do
    {groups, rng} =
      rows
      |> Enum.group_by(&group_key/1)
      |> Map.values()
      |> Enum.map_reduce(rng, fn g, rng ->
        {tagged, rng} =
          Enum.map_reduce(g, rng, fn r, rng ->
            {u, rng} = :rand.uniform_s(rng)
            {{u, r}, rng}
          end)

        {tagged
         |> Enum.sort()
         |> Enum.map(&elem(&1, 1))
         |> Enum.chunk_every(size, size, :discard), rng}
      end)

    all = Enum.concat(groups)

    {tagged, rng} =
      Enum.map_reduce(all, rng, fn b, rng ->
        {u, rng} = :rand.uniform_s(rng)
        {{u, b}, rng}
      end)

    {tagged |> Enum.sort_by(&elem(&1, 0)) |> Enum.map(&elem(&1, 1)), rng}
  end

  defp policy_tensors(rows) do
    t = Net.batch(rows)
    a = Nx.axis_size(t.types, 1)
    b = length(rows)
    zero = List.duplicate(0.0, a)

    pi =
      for r <- rows, into: <<>> do
        label = if r.pi, do: r.pi ++ List.duplicate(0.0, a - length(r.pi)), else: zero
        for x <- label, into: <<>>, do: <<x * 1.0::float-32-native>>
      end

    vec = fn list -> Nx.tensor(list, type: :f32, backend: Nx.BinaryBackend) end

    Map.merge(t, %{
      pi: Nx.from_binary(pi, :f32, backend: Nx.BinaryBackend) |> Nx.reshape({b, a}),
      wp: vec.(for r <- rows, do: if(r.pi, do: 1.0, else: 0.0)),
      v: vec.(for r <- rows, do: r.v),
      wv: vec.(for _ <- rows, do: 1.0)
    })
  end

  ## Belief

  @doc "Rows with the belief's guess added: `shown` is the position with a hidden row per card in the opponent's hand."
  def with_beliefs(belief, rows, chunk \\ 64) do
    on_device = Net.to_device(belief)

    rows
    |> Enum.chunk_every(chunk)
    |> Enum.flat_map(fn rs ->
      beliefs = Belief.predict(on_device, rs)

      for {r, b} <- Enum.zip(rs, beliefs),
          do: Map.merge(r, %{belief: b, shown: Encode.add_hidden(r, b)})
    end)
  end

  @doc "Fits the belief network on `rows` for `epochs`; returns the parameters."
  def fit_belief(params, rows, opts \\ []) do
    epochs = Keyword.get(opts, :epochs, 3)
    size = Keyword.get(opts, :batch, 64)
    log = Keyword.get(opts, :log, fn _ -> :ok end)
    rng = :rand.seed_s(:exsss, {Keyword.get(opts, :seed, 1), 7, 9})
    m = Net.zeros_like(params)

    {params, _, _, _, _} =
      Enum.reduce(1..epochs, {params, m, m, 0, rng}, fn epoch, {params, m, v, t, rng} ->
        {bs, rng} = batches(rows, size, rng)

        {params, m, v, t, losses} =
          Enum.reduce(bs, {params, m, v, t, []}, fn b, {p, m, v, t, ls} ->
            {p, m, v, loss} = Belief.step(p, m, v, b, t + 1, Keyword.get(opts, :rate, 0.001))
            {p, m, v, t + 1, [loss | ls]}
          end)

        log.("belief epoch #{epoch}: loss #{r(avg(losses))} over #{t} steps")
        {params, m, v, t, rng}
      end)

    Net.to_binary(params)
  end

  ## Policy and value

  @doc """
  Fits the network on `rows` (each with `shown`, `pi` or nil, `v`) for `epochs`; returns the
  parameters of the epoch that did best on `validation:` rows (held-out games, each with
  `shown`; their loss is the value log loss plus the policy log loss with no hint), or the
  last. `hint_dropout:` (default 0.5) is the share of rows trained with the rules' hint
  taken off, so the network cannot only copy it.
  """
  def fit_policy(params, rows, opts \\ []) do
    epochs = Keyword.get(opts, :epochs, 3)
    size = Keyword.get(opts, :batch, 64)
    log = Keyword.get(opts, :log, fn _ -> :ok end)
    dropout = Keyword.get(opts, :hint_dropout, 0.5)
    validation = Keyword.get(opts, :validation)
    rng = :rand.seed_s(:exsss, {Keyword.get(opts, :seed, 1), 11, 13})
    m = Net.zeros_like(params)
    shown = for r <- rows, do: Map.merge(r, Map.take(r.shown, [:n, :entities, :a]))
    first = {params, m, m, 0, rng, {params, nil}}

    {_, _, _, _, _, {best, _}} =
      Enum.reduce(1..epochs, first, fn epoch, {params, m, v, t, rng, best} ->
        {bs, rng} = batches(shown, size, rng)

        {params, m, v, t, losses, rng} =
          Enum.reduce(bs, {params, m, v, t, [], rng}, fn b, {p, m, v, t, ls, rng} ->
            {b, rng} =
              Enum.map_reduce(b, rng, fn row, rng ->
                {u, rng} = :rand.uniform_s(rng)
                {if(u < dropout, do: Encode.without_hint(row), else: row), rng}
              end)

            {p, m, v, out} =
              Net.step(p, m, v, policy_tensors(b), t + 1, rate: Keyword.get(opts, :rate, 0.001))

            {p, m, v, t + 1, [out.loss | ls], rng}
          end)

        held = if validation, do: validation_loss(params, validation)

        log.(
          "network epoch #{epoch}: loss #{r(avg(losses))} over #{t} steps, held-out #{inspect(held && r(held))}"
        )

        best =
          cond do
            held == nil -> {params, nil}
            elem(best, 1) == nil or held < elem(best, 1) -> {params, held}
            true -> best
          end

        {params, m, v, t, rng, best}
      end)

    Net.to_binary(best)
  end

  # Value log loss plus policy log loss without the hint, on held-out rows with `shown`.
  defp validation_loss(params, rows) do
    net = Net.new(params)

    preds =
      rows
      |> Enum.chunk_every(64)
      |> Enum.flat_map(fn rs -> Net.predict(net, Enum.map(rs, &Encode.without_hint(&1.shown))) end)

    Net.release(net)
    pairs = Enum.zip(rows, preds)
    value = mean(for {r, {v, _}} <- pairs, do: ll(v, r.v))

    policy =
      mean(
        for {r, {_, p}} <- pairs, r.pi != nil do
          -Enum.sum(Enum.zip_with(r.pi, p, fn y, q -> y * :math.log(max(q, 1.0e-6)) end))
        end
      )

    value + policy
  end

  ## Evaluation

  @doc """
  Numbers on held-out `rows` (each with `shown`): policy accuracy against the rules' choice
  (rows labelled one-hot), value log loss of the network and of the champion's value network
  (`vbase`, where recorded, on the same rows), and the belief's log loss against the prior's.
  """
  def evaluate(%Net{} = net, rows) do
    rows =
      if net.belief,
        do: with_beliefs(net.belief, rows),
        else: Enum.map(rows, &Map.put(&1, :shown, &1))

    {preds, _} =
      rows
      |> Enum.chunk_every(64)
      |> Enum.map_reduce(nil, fn rs, acc -> {Net.predict(net, Enum.map(rs, & &1.shown)), acc} end)

    preds = Enum.concat(preds)
    pairs = Enum.zip(rows, preds)

    blind =
      rows
      |> Enum.chunk_every(64)
      |> Enum.flat_map(fn rs -> Net.predict(net, Enum.map(rs, &Encode.without_hint(&1.shown))) end)

    labelled = for {r, {_, p}} <- pairs, r.pi != nil, do: {r, p}

    acc =
      if labelled == [],
        do: nil,
        else: Enum.count(labelled, fn {r, p} -> argmax(r.pi) == argmax(p) end) / length(labelled)

    blind_acc =
      case for({r, {_, p}} <- Enum.zip(rows, blind), r.pi != nil, do: argmax(r.pi) == argmax(p)) do
        [] -> nil
        hits -> Enum.count(hits, & &1) / length(hits)
      end

    policy_ll =
      if labelled == [],
        do: nil,
        else:
          Enum.sum(
            for {r, p} <- labelled,
                do:
                  -Enum.sum(Enum.zip_with(r.pi, p, fn y, q -> y * :math.log(max(q, 1.0e-6)) end))
          ) /
            length(labelled)

    value_ll = mean(for {r, {v, _}} <- pairs, do: ll(v, r.v))
    base = for {r, {v, _}} <- pairs, r.vbase != nil, do: {ll(v, r.v), ll(r.vbase, r.v)}

    belief =
      if net.belief do
        beliefs = Enum.map(rows, & &1.belief)
        targets = Enum.map(rows, & &1.target)
        weights = Enum.map(rows, & &1.weight)
        priors = Enum.map(rows, & &1.prior)

        %{
          belief: Belief.log_loss(beliefs, targets, weights),
          prior: Belief.log_loss(priors, targets, weights),
          uniform:
            Belief.log_loss(
              Enum.map(priors, fn p -> List.duplicate(0.5, length(p)) end),
              targets,
              weights
            )
        }
      end

    %{
      rows: length(rows),
      policy_accuracy: acc,
      policy_accuracy_no_hint: blind_acc,
      policy_log_loss: policy_ll,
      value_log_loss: value_ll,
      value_vs_champion:
        if(base == [],
          do: nil,
          else: %{
            rows: length(base),
            entity: mean(Enum.map(base, &elem(&1, 0))),
            champion: mean(Enum.map(base, &elem(&1, 1)))
          }
        ),
      belief: belief
    }
  end

  defp ll(p, y) do
    p = min(max(p, 1.0e-4), 1 - 1.0e-4)
    -(y * :math.log(p) + (1 - y) * :math.log(1 - p))
  end

  defp argmax(list), do: list |> Enum.with_index() |> Enum.max_by(&elem(&1, 0)) |> elem(1)
  defp avg(list), do: if(list == [], do: 0.0, else: Enum.sum(list) / length(list))
  defp mean(list), do: avg(list)
  defp r(x) when is_float(x), do: Float.round(x, 4)
  defp r(x), do: x

  ## Storage

  @doc "Saves a network (without its server) to `path`."
  def save(%Net{} = net, path) do
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, :erlang.term_to_binary(Net.strip(net)))
  end

  @doc "Loads a network saved by `save/2`."
  def load(path),
    do:
      path
      |> File.read!()
      |> :erlang.binary_to_term()
      |> then(&Net.new(&1.params, &1.belief, &1.pool))

  ## The loop

  @doc "Runs the loop (see the moduledoc). Options: see `Mix.Tasks.Doppelgang.Entity`."
  def run(opts) do
    env = Keyword.fetch!(opts, :env)
    set = to_string(env)
    dir = Keyword.get(opts, :dir, Path.join("data/entity", set))
    File.mkdir_p!(Path.join(dir, "pool"))

    say = fn text ->
      IO.puts(text)
      File.write!(Path.join(dir, "summary.txt"), text <> "\n", [:append])
    end

    workers = Keyword.get(opts, :workers, Doppelgang.Workers.default())
    deadline = System.monotonic_time(:second) + round(Keyword.get(opts, :hours, 1.0) * 3600)
    decks = Trophy.decks(set)
    train_decks = Enum.map(decks.trophy.train, & &1.cards)
    pool = Belief.pool(train_decks)
    champion = Champion.opts(env)
    vmodel = Keyword.fetch!(champion, :consider_model)
    gens = Keyword.get(opts, :iterations, 1000)
    Application.put_env(:doppelgang, :crash_dir, Path.join(dir, "crashes"))

    cfg = fn mode, extra ->
      Map.merge(
        %{
          mode: mode,
          champion: champion,
          pool: pool,
          vmodel: vmodel,
          keep: Keyword.get(opts, :keep, 0.25)
        },
        extra
      )
    end

    latest = Path.join(dir, "latest.etf")

    {net, iter} =
      if File.exists?(latest) do
        say.("resuming from #{latest}")
        n = load(latest)

        {n, File.read!(Path.join(dir, "iter.txt")) |> String.trim() |> String.to_integer(),
         load_pool(dir)}
      else
        say.(
          "entity network for #{set}: behaviour cloning on #{Keyword.get(opts, :bc_games, 300)} champion games"
        )

        {t, data} =
          :timer.tc(fn ->
            generate(
              train_decks,
              cfg.(:rules, %{perturb: 0.15}),
              Keyword.get(opts, :bc_games, 300),
              workers: workers,
              seed: 1
            )
          end)

        say.(
          "  #{length(data.train)} train / #{length(data.held)} held-out positions in #{round(t / 1.0e6)} s"
        )

        File.write!(Path.join(dir, "pool/bc.etf"), :erlang.term_to_binary(data, [:compressed]))
        net = fit(Net.new(Net.init(1), Belief.init(1), pool), data.train, data.held, opts, say)
        save(net, latest)
        File.write!(Path.join(dir, "iter.txt"), "0")
        report(say, 0, net, data.held, decks, champion, workers, opts)
        {net, 0}
      end

    loop(
      %{
        dir: dir,
        say: say,
        opts: opts,
        workers: workers,
        decks: decks,
        train_decks: train_decks,
        champion: champion,
        cfg: cfg
      },
      net,
      iter,
      deadline,
      gens
    )
  end

  defp load_pool(dir) do
    for f <- Path.wildcard(Path.join(dir, "pool/*.etf")) |> Enum.sort(),
        reduce: %{train: [], held: []} do
      acc ->
        d = f |> File.read!() |> :erlang.binary_to_term()
        %{train: acc.train ++ d.train, held: acc.held ++ d.held}
    end
  end

  defp fit(net, train, held, opts, say) do
    log = fn text -> say.("  " <> text) end

    belief =
      fit_belief(net.belief, train,
        epochs: Keyword.get(opts, :belief_epochs, 3),
        batch: Keyword.get(opts, :batch, 64),
        log: log
      )

    with_b = with_beliefs(belief, train)

    params =
      fit_policy(net.params, with_b,
        epochs: Keyword.get(opts, :epochs, 3),
        batch: Keyword.get(opts, :batch, 64),
        validation: with_beliefs(belief, held),
        log: log
      )

    Net.new(params, belief, net.pool)
  end

  defp report(say, iter, net, held, decks, champion, workers, opts) do
    e = evaluate(net, held)

    say.(
      "iteration #{iter}: held-out #{e.rows} positions: policy accuracy vs rules #{inspect(e.policy_accuracy && r(e.policy_accuracy))} (without the hint #{inspect(e.policy_accuracy_no_hint && r(e.policy_accuracy_no_hint))}), " <>
        "value log loss #{r(e.value_log_loss)}, value vs champion's value net #{inspect(e.value_vs_champion)}, belief log loss #{inspect(e.belief)}"
    )

    pairs = Keyword.get(opts, :eval_pairs, 100)

    if pairs > 0 do
      served = Server.start(net, batch: workers)

      try do
        cand = Keyword.merge(champion, entity: served, perturb: 0.0)
        ref = Keyword.put(champion, :perturb, 0.0)
        res = Trophy.mirror(decks, cand, ref, pairs, workers: workers, seed: 50_000 + iter)

        say.(
          "iteration #{iter}: entity agent vs champion, #{pairs} mirror pairs: #{Trophy.describe(res)}"
        )
      after
        Server.stop(served)
      end
    end

    e
  end

  defp loop(ctx, net, iter, deadline, gens) do
    if iter >= gens or System.monotonic_time(:second) > deadline do
      ctx.say.("stopped after iteration #{iter}")
      net
    else
      k = iter + 1
      opts = ctx.opts
      served = Server.start(net, batch: ctx.workers)
      pool_n = Keyword.get(opts, :pool, 2)

      {t, data} =
        :timer.tc(fn ->
          try do
            generate(
              ctx.train_decks,
              ctx.cfg.(:net, %{
                net: served,
                perturb: 0.15,
                teach: Keyword.get(opts, :teach, 0.05),
                rival: if(rem(k, 3) == 0, do: ctx.champion)
              }),
              Keyword.get(opts, :games, 200),
              workers: ctx.workers,
              seed: 100 + k
            )
          after
            Server.stop(served)
          end
        end)

      labelled = Enum.count(data.train, & &1.pi)

      ctx.say.(
        "iteration #{k}: #{length(data.train)} train positions (#{labelled} taught by look-ahead), #{length(data.held)} held-out, #{round(t / 1.0e6)} s"
      )

      File.write!(
        Path.join(ctx.dir, "pool/iter_#{k}.etf"),
        :erlang.term_to_binary(data, [:compressed])
      )

      old = Path.join(ctx.dir, "pool/iter_#{k - pool_n}.etf")
      if File.exists?(old), do: File.rm!(old)
      pooled = load_pool(ctx.dir)
      old_net = net
      net = fit(net, pooled.train, pooled.held, opts, ctx.say)
      Net.release(old_net)
      save(net, Path.join(ctx.dir, "latest.etf"))
      File.write!(Path.join(ctx.dir, "iter.txt"), "#{k}")
      report(ctx.say, k, net, data.held, ctx.decks, ctx.champion, ctx.workers, opts)
      loop(ctx, net, k, deadline, gens)
    end
  end
end
