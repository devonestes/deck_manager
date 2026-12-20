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

  @defaults [commitment: 2.0, signals: 0.0, noise: 0.25, net_weight: 0.0]

  @doc "A heuristic drafter, by default today's bot (no network)."
  def heuristic(params \\ [], net \\ nil),
    do: %{kind: :heuristic, params: Keyword.merge(@defaults, params), net: net}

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
        weight = Keyword.get(params, :net_weight, 0.0)
        use_net? = net != nil and weight > 0

        style =
          params
          |> Keyword.take([:commitment, :signals, :noise])
          |> Map.new()
          |> then(&if(use_net?, do: Map.put(&1, :net_weight, weight), else: &1))

        lean = Map.get(drafter, :lean)

        style =
          if Doppelgang.ArchetypeLean.active?(lean), do: Map.put(style, :lean, lean), else: style

        opts = Keyword.update!(opts, :seat_style, &Map.put(&1, seat, style))

        if use_net?,
          do: Keyword.update!(opts, :seat_networks, &Map.put(&1, seat, net)),
          else: opts
    end)
  end

  @doc "The card the heuristic `drafter` takes from `pack` for a bot holding `pool` (newest first)."
  def pick(%{kind: :heuristic, params: params, net: net}, pack, pool, ctx, read, rng) do
    weight = Keyword.get(params, :net_weight, 0.0)

    blend =
      if net != nil and weight > 0 do
        taken = length(pool)

        scores =
          Doppelgang.PickModel.scores(
            net,
            pack,
            pool,
            min(div(taken, ctx.pack_size), 2),
            rem(taken, ctx.pack_size)
          )

        [
          net_scores: pack |> Enum.zip(scores) |> Map.new(fn {c, s} -> {c.name, s} end),
          net_weight: weight
        ]
      else
        []
      end

    opts =
      [
        openness: Doppelgang.Draft.openness(read),
        commitment: params[:commitment],
        signals: params[:signals]
      ] ++ blend

    Doppelgang.Draft.pick(pack, pool, ctx.values, params[:noise], rng, opts)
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

  @doc "The drafter saved in `dir` (`save/2`)."
  def load(dir) do
    params = dir |> Path.join("params.etf") |> File.read!() |> :erlang.binary_to_term()
    pick = Path.join(dir, "pick.etf")
    heuristic(params, if(File.exists?(pick), do: Doppelgang.PickModel.load(pick)))
  end
end
