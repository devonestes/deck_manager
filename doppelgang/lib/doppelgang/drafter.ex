defmodule Doppelgang.Drafter do
  @moduledoc """
  A drafter as the draft loop (`Doppelgang.DraftLoop`) and the table see it: how a bot picks.

    * `%{kind: :heuristic, params: [...], net: model | nil}`: `Doppelgang.Draft.pick/6`'s
      ratings, colour commitment and signals (`params` `:commitment`, `:signals`, `:noise`), plus
      `:net_weight` times the score of a pick network (`Doppelgang.PickModel`) when it has one;
    * `%{kind: :archetype, system: system}`: the archetype drafter of a set with 17Lands data
      (`Doppelgang.ArchetypePick.Selector`).

  Works for every environment: the network reads only card attributes.
  """

  # Starting values (priors) of the lane options the draft loop's population tunes: how much an
  # open colour attracts (`:signals`), how much a colour the packs passed show contested costs
  # (`:overlap`), the picks over which both fade (`:signal_fade`), how far they move the colours a
  # pool is heading for (`:lane_shift`), and, where the environment has
  # an archetype set, the lean by it and by its archetypes' strengths (`:lean`, `:strength`,
  # `:strength_fade`). `:lanes` marks params that have them (`migrate/1`).
  @lane_priors [signals: 0.4, overlap: 0.3, signal_fade: 22.0, lane_shift: 0.5]
  @lean_priors [lean: 0.25, strength: 0.5, strength_fade: 20.0]

  @defaults [commitment: 2.0, noise: 0.25, net_weight: 0.5, lanes: 1] ++ @lane_priors

  @doc "The starting values of the options that lean a drafter by an archetype set."
  def lean_priors, do: @lean_priors

  @doc """
  Saved params from before the lane options (no `:lanes`) with them at their priors: an option
  that is missing or 0 (a drafter that never used it) takes the prior, one the loop tuned stays.
  Lean options are only added where the params already have them (the environment has an
  archetype set).
  """
  def migrate(params) do
    if Keyword.has_key?(params, :lanes) do
      params
    else
      priors =
        if Keyword.has_key?(params, :lean), do: @lane_priors ++ @lean_priors, else: @lane_priors

      Enum.reduce(priors, Keyword.put(params, :lanes, 1), fn {key, prior}, acc ->
        if Keyword.get(acc, key, 0.0) == 0.0, do: Keyword.put(acc, key, prior), else: acc
      end)
    end
  end

  @doc "A heuristic drafter, by default today's bot (no network)."
  def heuristic(params \\ [], net \\ nil),
    do: %{kind: :heuristic, params: Keyword.merge(@defaults, params), net: net}

  @doc "The drafter leaning by `env`'s archetype set, as the training loops do; unchanged without one."
  def leaning_env(%{kind: :heuristic, params: params} = drafter, env) do
    name = to_string(env)
    path = Doppelgang.ArchetypeModel.path(name)

    if File.exists?(path) do
      ctx = %{
        name: name,
        cards: env |> Doppelgang.Environment.source() |> Doppelgang.Environment.cards(),
        archetypes: Doppelgang.ArchetypeModel.load(path)
      }

      leaning(drafter, Doppelgang.TrainEnv.lean(ctx, params))
    else
      drafter
    end
  end

  @doc """
  The drafter leaning by an archetype set (`Doppelgang.ArchetypeLean` spec, not saved: it is
  rebuilt from the environment's set each time); a nil spec leaves it as it was.
  """
  def leaning(%{kind: :heuristic} = drafter, nil), do: drafter
  def leaning(%{kind: :heuristic} = drafter, spec), do: Map.put(drafter, :lean, spec)

  @doc "The options of `Doppelgang.Draft.run/2` that make seat `i` draft as `drafters[i]`."
  def draft_opts(drafters) do
    Enum.reduce(drafters, [seat_style: %{}, seat_networks: %{}, seat_archetype_networks: %{}], fn
      {seat, %{kind: :archetype, system: system}}, opts ->
        Keyword.update!(opts, :seat_archetype_networks, &Map.put(&1, seat, system))

      {seat, %{kind: :heuristic, params: params, net: net} = drafter}, opts ->
        weight = weight(params)
        use_net? = net != nil

        style =
          params
          |> Keyword.take([:commitment, :signals, :overlap, :signal_fade, :lane_shift, :noise])
          |> Map.new()
          |> then(&if(use_net?, do: Map.put(&1, :net_weight, weight), else: &1))

        lean = Map.get(drafter, :lean)

        style =
          if Doppelgang.ArchetypeLean.active?(lean), do: Map.put(style, :lean, lean), else: style

        style =
          case Map.get(drafter, :deck_nets) do
            nil -> style
            nets -> Map.put(style, :deck_nets, nets)
          end

        opts = Keyword.update!(opts, :seat_style, &Map.put(&1, seat, style))

        if use_net?,
          do: Keyword.update!(opts, :seat_networks, &Map.put(&1, seat, net)),
          else: opts
    end)
  end

  @own_only_weight 0.5

  # A pick network is never switched off: a weight of 0, from when it could be, counts as the default.
  defp weight(params) do
    weight = Keyword.get(params, :net_weight, 0.0)
    if weight > 0, do: weight, else: @own_only_weight
  end

  @doc """
  The `[net_scores: %{name => score}, net_weight: weight]` options of `Doppelgang.Draft.pick/6`
  for `pack`, held with `pool` (newest first): the shared pick network's scores (`net`, scaled by
  `weight`) blended with the pick networks of the types the seat is heading for (`own`, `[{network,
  p}]` as `Doppelgang.DeckNets.draft_view/4` gives it) as `(1 - sum p) * shared + sum p_i * own_i`.
  With no shared network the own ones count alone, at a weight that grows with `sum p`. `[]` when
  there is nothing to add; `own` is empty when no type counts, so nothing is scored twice. `seen` are the packs looked at before.
  """
  def net_blend(net, own, weight, pack, pool, pack_size, seen \\ nil) do
    shared =
      if net != nil and (weight || 0.0) > 0, do: net_scores(net, pack, pool, pack_size, seen)

    mine = for {model, p} <- own || [], do: {net_scores(model, pack, pool, pack_size, seen), p}
    sum = mine |> Enum.map(&elem(&1, 1)) |> Enum.sum() |> min(1.0)

    own_scores =
      case mine do
        [] ->
          nil

        _ ->
          mine
          |> Enum.map(fn {scores, p} -> Enum.map(scores, &(&1 * p)) end)
          |> Enum.zip_with(&Enum.sum/1)
      end

    {scores, weight} =
      case {shared, own_scores} do
        {nil, nil} -> {nil, nil}
        {shared, nil} -> {shared, weight}
        {nil, own} -> {own, @own_only_weight * sum}
        {shared, own} -> {Enum.zip_with(shared, own, &((1 - sum) * &1 + &2)), weight}
      end

    if scores == nil,
      do: [],
      else: [
        net_scores: pack |> Enum.zip(scores) |> Map.new(fn {c, s} -> {c.name, s} end),
        net_weight: weight
      ]
  end

  defp net_scores(model, pack, pool, pack_size, seen) do
    taken = length(pool)

    Doppelgang.PickModel.scores(
      model,
      pack,
      pool,
      min(div(taken, pack_size), 2),
      rem(taken, pack_size),
      seen
    )
  end

  @doc """
  The card the heuristic `drafter` takes from `pack` for a bot holding `pool` (newest first).
  `ctx`: `values`, `pack_size` and `seen`, the names of the packs the seat looked at before this one,
  oldest first (which the draft router reads lanes from; none when left out).
  """
  def pick(%{kind: :heuristic, params: params, net: net} = drafter, pack, pool, ctx, read, rng) do
    {params, lean, own, ratings, picks, {timings, about}} =
      deck_params(drafter, params, pool, pack, ctx)

    lean_opt = if Doppelgang.ArchetypeLean.active?(lean), do: [lean: lean], else: []
    weight = weight(params) * picks
    seen = Map.get(ctx, :seen, [])
    blend = net_blend(net, own, weight, pack, pool, ctx.pack_size, seen)

    opts =
      [
        openness: Doppelgang.Draft.openness(read),
        commitment: params[:commitment],
        signals: params[:signals],
        overlap: params[:overlap],
        signal_fade: params[:signal_fade],
        lane_shift: params[:lane_shift]
      ] ++ lean_opt ++ blend

    values = Doppelgang.DeckNets.rate(ctx.values, ratings, pack ++ pool)
    {scored, rng} = Doppelgang.Draft.scored(pack, pool, values, params[:noise], rng, opts)

    about = Doppelgang.Draft.about(about, ctx.values)
    {card, _} = Doppelgang.Draft.timed(scored, timings, pool, values, seen, ctx.pack_size, about)
    {card, rng}
  end

  # The drafter's params, lean and own pick networks for a pool: moved towards its types' by the
  # per-deck nets. `seen` are the packs the seat looked at before this one, for the router.
  defp deck_params(drafter, params, pool, pack, ctx) do
    lean = Map.get(drafter, :lean)

    case Map.get(drafter, :deck_nets) do
      nil ->
        {params, lean, [], [], 1.0, {[], nil}}

      nets ->
        keys = [:commitment, :signals, :overlap, :signal_fade, :lane_shift]

        rstate =
          Enum.reduce(Map.get(ctx, :seen, []) ++ [pack], nil, fn p, state ->
            Doppelgang.DeckNets.router_see(nets, state, p, 3 * ctx.pack_size)
          end)

        {seat, own} =
          Doppelgang.DeckNets.draft_view(
            nets,
            %{style: Keyword.take(params, keys), noise: params[:noise], lean: lean},
            Enum.map(pool, & &1.name),
            rstate
          )

        {Keyword.merge(params, seat.style ++ [noise: seat.noise]), seat.lean, own,
         Map.get(seat, :ratings, []), Map.get(seat, :picks, 1.0),
         {Map.get(seat, :timings, []), Map.get(seat, :about)}}
    end
  end

  @doc "Saves a heuristic drafter's files in `dir`: `params.etf`, `pick.etf` if it has a network."
  def save(%{kind: :heuristic, params: params, net: net}, dir) do
    File.mkdir_p!(dir)
    File.write!(Path.join(dir, "params.etf"), :erlang.term_to_binary(params))

    pick = Path.join(dir, "pick.etf")

    if net,
      do: Doppelgang.PickModel.save(net, pick),
      else: File.rm(pick)

    :ok
  end

  @doc """
  The drafter saved in `dir` (`save/2`), with the per-deck nets saved in `dir/decks`
  (`Doppelgang.DeckNets`) unless `decks: false` (the shared loops train the shared drafter alone).
  """
  def load(dir, opts \\ []) do
    params = dir |> Path.join("params.etf") |> File.read!() |> :erlang.binary_to_term()
    pick = Path.join(dir, "pick.etf")

    drafter =
      heuristic(migrate(params), if(File.exists?(pick), do: Doppelgang.PickModel.load(pick)))

    case if(Keyword.get(opts, :decks, true), do: Doppelgang.DeckNets.load(dir)) do
      nil -> drafter
      nets -> Map.put(drafter, :deck_nets, nets)
    end
  end

  @doc "`drafter` with `nets` (a `Doppelgang.DeckNets` handle or loaded nets) as its per-deck nets; nil takes them away."
  def with_deck_nets(%{kind: :heuristic} = drafter, nil), do: Map.delete(drafter, :deck_nets)
  def with_deck_nets(%{kind: :heuristic} = drafter, nets), do: Map.put(drafter, :deck_nets, nets)
  def with_deck_nets(drafter, _nets), do: drafter
end
