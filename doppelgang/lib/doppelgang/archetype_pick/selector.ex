defmodule Doppelgang.ArchetypePick.Selector do
  @moduledoc """
  Which archetype is a drafter building, before its deck exists, and the pick that follows.

  A drafter keeps a state (`new_state/1`) that `observe/4` updates each pick from the pack in
  front of it and the pool so far. The posterior over the `k` archetypes of
  `Doppelgang.ArchetypeModel` (`posterior/3`) is the softmax of

      alpha * log(pool mixture) + beta * openness + gamma * strength

  divided by a temperature that falls from `t_start` to `t_end` over the first `commit` picks, so
  it commits gradually; `floor` of the probability is spread evenly over the archetypes.

  - pool mixture: `Doppelgang.ArchetypeModel.mixture_from_sum/3` of the pool so far (the
    archetypes' prior with an empty pool);
  - openness: for each archetype, the log of the mean `ArchetypeModel.fit/2` of the cards in the
    packs seen over the mean fit of all cards, summed over the packs, a pack counting more the
    more picks have been taken from it (a first pick says nothing): an archetype whose cards keep
    coming round is open;
  - strength: each archetype's win rate from the model, less the mean.

  With a `direction:` model (`Doppelgang.Direction`, given in the options of `system/3`) the pool
  mixture is replaced by its probabilities for the final archetype, read from the draft so far
  (the pool, every pack seen and what had been taken from it); `alpha` scales the log of them,
  `gamma` adds archetype strength as a prior and the temperature sharpens the result as the
  draft goes on. If the model has a table model (`Doppelgang.Direction.read/2`), `mu` times the
  log of the probability that an archetype's colour pair is the least contested at the table
  is added: signals that others are in a pair count against its archetypes.

  `pick/7` scores the pack under every archetype with `Doppelgang.ArchetypePick`, mixes the
  probabilities by the posterior and takes the best card. With `force: a` in the system's options
  the posterior is fixed to archetype `a`.
  """

  alias Doppelgang.{ArchetypeModel, ArchetypePick, Direction}

  @defaults %{
    alpha: 1.0,
    beta: 0.0,
    gamma: 0.0,
    mu: 0.0,
    t_start: 1.0,
    t_end: 1.0,
    commit: 30,
    floor: 0.0,
    force: nil
  }

  @doc "Selector options `alpha beta gamma mu t_start t_end commit floor force` and their defaults."
  def defaults, do: @defaults

  @doc """
  A system from a conditioned `model` (`Doppelgang.ArchetypePick`) and the archetype model
  `arch`. `opts` override `defaults/0`.
  """
  def system(model, %ArchetypeModel{} = arch, opts \\ %{}) do
    {direction, opts} = opts |> Map.new() |> Map.pop(:direction)
    archetypes = ArchetypeModel.archetypes(arch)
    wins = Enum.map(archetypes, & &1.win_rate)
    mean = Enum.sum(wins) / length(wins)

    %{
      kind: :archetype_system,
      model: model,
      arch: arch,
      k: arch.k,
      strength: Enum.map(wins, &(&1 - mean)),
      opts: Map.merge(@defaults, opts),
      direction: direction,
      pairs: Enum.map(archetypes, &Doppelgang.Direction.Data.pair_index(Map.get(&1, :pair))),
      emb: nil,
      fits: nil,
      global: nil
    }
  end

  @doc "The system with other selector options (a map or keyword list)."
  def with_opts(system, opts), do: %{system | opts: Map.merge(system.opts, Map.new(opts))}

  @doc """
  The system ready to draft the cards `cards` (`Doppelgang.Card`s): the model with rows for the
  ones it has not seen, on the default backend, and each card's embedding and archetype fit.
  """
  def prepare(system, cards) do
    system = Map.put_new(system, :direction, nil)
    model = system.model |> ArchetypePick.with_cards(cards) |> ArchetypePick.ready()
    names = (cards |> Enum.map(& &1.name) |> Enum.uniq()) ++ system.arch.cards
    names = Enum.uniq(names)
    emb = for n <- names, e = ArchetypeModel.embedding(system.arch, n), into: %{}, do: {n, e}

    fits =
      for n <- names, Map.has_key?(emb, n), into: %{}, do: {n, ArchetypeModel.fit(system.arch, n)}

    global = fits |> Map.take(system.arch.cards) |> Map.values() |> mean_of(system.k)
    %{system | model: model, emb: emb, fits: fits, global: global}
  end

  defp mean_of([], k), do: List.duplicate(1.0 / k, k)

  defp mean_of(lists, _k) do
    n = length(lists)
    lists |> Enum.zip_with(&(Enum.sum(&1) / n))
  end

  ## State

  @doc "A fresh drafter state."
  def new_state(system),
    do: %{sum: nil, n: 0, seen: 0, open: List.duplicate(0.0, system.k), w: 0.0, hist: []}

  @doc """
  The state after seeing `pack` (the cards in front of the drafter) with `pool` (picked so far,
  newest first) from a pack that started with `pack_size` cards.
  """
  def observe(system, state, pack, pool, pack_size) do
    state = add_pool(system, state, Enum.take(pool, length(pool) - state.seen))
    state = %{state | seen: length(pool)} |> remember(pack, pool)
    taken = pack_size - length(pack)
    fits = for c <- pack, f = system.fits[c.name], do: f

    if taken <= 0 or fits == [] do
      state
    else
      weight = min(taken, 8) / 8
      pm = mean_of(fits, system.k)

      x =
        Enum.zip_with([pm, system.global, state.open], fn [p, g, o] ->
          o + weight * :math.log((p + 0.01) / (g + 0.01))
        end)

      %{state | open: x, w: state.w + weight}
    end
  end

  # The packs seen with what was picked from each, newest first, for the direction model.
  defp remember(state, [], _pool), do: close(state, [])

  defp remember(state, pack, pool) do
    state = close(state, pool)
    %{state | hist: [{Enum.map(pack, & &1.name), nil} | state.hist]}
  end

  defp close(%{hist: [{names, nil} | rest]} = state, [card | _]),
    do: %{state | hist: [{names, card.name} | rest]}

  defp close(state, _pool), do: state

  defp add_pool(system, state, cards) do
    Enum.reduce(cards, state, fn card, st ->
      case system.emb[card.name] do
        nil -> st
        e -> %{st | sum: if(st.sum, do: Nx.add(st.sum, e), else: e), n: st.n + 1}
      end
    end)
  end

  @doc "The log of the pool mixture and the openness the state holds: `{log mixture, openness}`."
  def evidence(%{direction: %{}} = system, state) do
    {pa, _, table} = Direction.read(system.direction, Enum.reverse(state.hist))
    log = Enum.map(pa, &:math.log(&1 + 1.0e-6))

    log =
      if table && system.opts.mu != 0.0 do
        open = List.to_tuple(table.open)

        Enum.zip_with(log, system.pairs, fn l, pair ->
          l + system.opts.mu * :math.log(elem(open, pair) + 0.02)
        end)
      else
        log
      end

    {log, state.open}
  end

  def evidence(system, state) do
    mix =
      if state.n == 0,
        do: system.arch.prior,
        else: ArchetypeModel.mixture_from_sum(system.arch, state.sum, state.n)

    {Enum.map(mix, &:math.log(&1 + 1.0e-6)), state.open}
  end

  @doc """
  The posterior over archetypes for evidence `{log mixture, openness}` (`evidence/2`) after
  `picks` picks.
  """
  def posterior(system, {logmix, open}, picks) do
    o = system.opts

    case o.force do
      nil ->
        t = max(o.t_end, o.t_start - (o.t_start - o.t_end) * picks / max(o.commit, 1))

        [logmix, open, system.strength]
        |> Enum.zip_with(fn [m, p, s] -> (o.alpha * m + o.beta * p + o.gamma * s) / t end)
        |> softmax()
        |> Enum.map(&((1 - o.floor) * &1 + o.floor / system.k))

      a ->
        for i <- 0..(system.k - 1), do: if(i == a, do: 1.0, else: 0.0)
    end
  end

  defp softmax(xs) do
    top = Enum.max(xs)
    es = Enum.map(xs, &:math.exp(&1 - top))
    total = Enum.sum(es)
    Enum.map(es, &(&1 / total))
  end

  ## Picking

  @doc """
  The posterior mixed over the archetypes' scores of `pack`: the log-probability of each card
  of the pack as a list.
  """
  def card_scores(system, post, pack, pool, packno, pick) do
    active = for {w, i} <- Enum.with_index(post), w > 1.0e-4, do: {w, i}

    per =
      ArchetypePick.archetype_scores(
        system.model,
        pack,
        pool,
        packno,
        pick,
        Enum.map(active, &elem(&1, 1))
      )

    active
    |> Enum.zip(per)
    |> Enum.map(fn {{w, _}, lp} -> Enum.map(lp, &(w * :math.exp(&1))) end)
    |> Enum.zip_with(&(Enum.sum(&1) |> max(1.0e-12) |> :math.log()))
  end

  @doc """
  The card a drafter holding `pool` (newest first) with `state` picks from `pack`: the best mixed
  score plus `noise` times a normal draw each. Returns `{card, state, rng, posterior}`.
  `pack_size` is the cards a pack started with.
  """
  def pick(system, state, pack, pool, pack_size, noise, rng) do
    state = observe(system, state, pack, pool, pack_size)
    taken = length(pool)
    post = posterior(system, evidence(system, state), taken)

    scores =
      card_scores(system, post, pack, pool, min(div(taken, pack_size), 2), rem(taken, pack_size))

    {scored, rng} =
      pack
      |> Enum.zip(scores)
      |> Enum.map_reduce(rng, fn {card, s}, rng ->
        {r, rng} = :rand.normal_s(rng)
        {{s + noise * r, card}, rng}
      end)

    {scored |> Enum.max_by(&elem(&1, 0)) |> elem(1), state, rng, post}
  end
end
