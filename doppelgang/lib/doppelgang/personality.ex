defmodule Doppelgang.Personality do
  @moduledoc """
  Who sits at the draft table. Drafters that share every network draft alike: they all want the same card at the
  same pick, and what a bot learns among them holds only among them. So each seat is somebody, for a whole draft
  (`give/2`), in every environment, in practice and at the table:

    * for each deck type it has one of the versions the type has been through (`Doppelgang.DeckNets.remember/3`),
      today's or an earlier one: what cards are worth in the deck and when to take them;
    * that version is a little its own: every card is worth somewhat more or less to it, it times its picks somewhat
      differently, and it is keener or slower to settle on colours and to follow what is passed to it.

  The same seed gives the same person. A drafter that is being measured is left as it is (`exact/1`).
  """

  alias Doppelgang.{DeckNets, PickTiming}

  # How often a type is drafted by an earlier version, if there is one.
  @earlier 0.5
  # How far a card's worth moves, as a share of how much the type's cards differ in worth.
  @taste 0.25
  @timing 0.3
  # How far the style numbers move, as a share of each.
  @style 0.25
  @styles [:commitment, :signals, :overlap, :lane_shift]

  @doc "`drafter` as it is, whoever sits around it: for a seat whose drafting is measured."
  def exact(drafter), do: Map.put(drafter, :exact, true)

  @doc """
  `drafter` as the person of `seed`; one that is `exact/1`, or has no deck types, stays as it is. Options: how far
  it is from its version, `timing:` (0.3) and `taste:` (0.25).
  """
  def give(drafter, seed, opts \\ [])
  def give(%{exact: true} = drafter, _seed, _opts), do: drafter

  def give(%{kind: :heuristic, deck_nets: nets} = drafter, seed, opts) when nets != nil do
    nets = DeckNets.get(nets)
    far = {Keyword.get(opts, :timing, @timing), Keyword.get(opts, :taste, @taste)}
    {moves, _} = normals(rng(seed, :style), length(@styles))
    moves = @styles |> Enum.zip(moves) |> Map.new(fn {k, x} -> {k, :math.exp(@style * x)} end)
    entries = Map.new(nets.entries, fn {id, e} -> {id, entry(e, moves, far, {seed, id})} end)
    %{drafter | params: style(drafter.params, moves), deck_nets: %{nets | entries: entries}}
  end

  def give(drafter, _seed, _opts), do: drafter

  defp entry(entry, moves, {spread, taste}, seed) do
    entry = version(entry, seed)

    timing =
      entry[:timing] && PickTiming.vary(entry.timing, spread, :erlang.phash2({seed, :timing}))

    Map.merge(entry, %{
      params: style(entry.params, moves),
      ratings: taste(entry[:ratings], taste, seed),
      timing: timing
    })
  end

  defp version(entry, seed) do
    {u, rng} = :rand.uniform_s(rng(seed, :version))

    case entry[:versions] do
      [_ | _] = versions when u < @earlier ->
        {i, _} = :rand.uniform_s(length(versions), rng)
        chosen = versions |> Enum.at(i - 1) |> Map.reject(fn {_, net} -> net == nil end)
        Map.merge(entry, chosen)

      _ ->
        entry
    end
  end

  defp taste(ratings, _far, _seed) when ratings in [nil, %{}], do: ratings

  defp taste(ratings, far, seed) do
    {names, values} = ratings |> Enum.sort() |> Enum.unzip()
    n = length(values)
    mean = Enum.sum(values) / n
    spread = :math.sqrt(Enum.sum(Enum.map(values, &((&1 - mean) ** 2))) / n)
    {moves, _} = normals(rng(seed, :taste), n)

    [names, values, moves]
    |> Enum.zip_with(fn [name, value, x] -> {name, value + far * spread * x} end)
    |> Map.new()
  end

  defp style(params, moves) do
    Enum.map(params, fn {k, v} ->
      {k, if(is_number(v), do: v * Map.get(moves, k, 1.0), else: v)}
    end)
  end

  defp rng(seed, what), do: :rand.seed_s(:exsss, {:erlang.phash2(seed), :erlang.phash2(what), 37})

  defp normals(rng, n), do: Enum.map_reduce(1..n//1, rng, fn _, rng -> :rand.normal_s(rng) end)
end
