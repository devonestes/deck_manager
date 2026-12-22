defmodule Doppelgang.Progress.Identity do
  @moduledoc """
  Stable names for archetypes across cycles. The identify stage refits its archetype set every
  cycle, so archetype 7 of one cycle is not archetype 7 of the next; the progress tables need
  the same row for the same deck over time.

  A *registry* keeps one entry per identity (`label`, the archetype's `name` such as
  "WB dies lifegain", its colour `pair`, `core` cards as of the last cycle it was seen,
  `first` and `last` cycles). Each cycle's archetypes are matched to the registry one to one,
  best overlap first, where the overlap is the Jaccard index of the core cards
  (`core_cards/2`: the cards whose best archetype it is), boosted by a shared `uid` (the
  identify stage's own lineage) and by the same colour pair. Matched entries keep their label
  and take the new core, so an archetype that drifts slowly is followed. An archetype matching
  nothing gets a new entry (`:new`, or `{:split, label}` when it overlaps a matched one);
  an entry nothing matches is `:gone` (or `{:merged, label}` into the archetype that took its
  cards), and stays in the registry in case it comes back.
  """

  alias Doppelgang.ArchetypeModel

  @match_floor 0.2
  @related_floor 0.1
  @core_share 0.25
  @core_min 6

  @doc """
  The archetypes of `model` as `[%{index, uid, name, pair, core}]`, `core` a `MapSet` of the
  names in `card_names` that belong most to the archetype (at least 25%), padded to its 6
  strongest if fewer.
  """
  def core_cards(model, card_names) do
    fits = ArchetypeModel.fits(model, card_names)

    best =
      for {name, f} <- fits do
        {p, i} = f |> Enum.with_index() |> Enum.max_by(&elem(&1, 0))
        {name, i, p}
      end

    model.archetypes
    |> Enum.with_index()
    |> Enum.map(fn {a, i} ->
      mine = for {name, ^i, p} <- best, do: {name, p}
      strong = for {name, p} <- mine, p >= @core_share, do: name

      core =
        if length(strong) >= @core_min,
          do: strong,
          else:
            mine
            |> Enum.sort_by(&(-elem(&1, 1)))
            |> Enum.take(@core_min)
            |> Enum.map(&elem(&1, 0))

      %{
        index: i,
        uid: Map.get(a, :uid),
        name: Map.get(a, :name) || "archetype #{i}",
        pair: Map.get(a, :pair),
        core: MapSet.new(core)
      }
    end)
  end

  @doc "The Jaccard index of two sets (0 when both are empty)."
  def jaccard(a, b) do
    union = MapSet.size(MapSet.union(a, b))
    if union == 0, do: 0.0, else: MapSet.size(MapSet.intersection(a, b)) / union
  end

  @doc "An empty registry."
  def new, do: %{entries: [], last_cycle: nil}

  @doc """
  Matches `archetypes` (`core_cards/2`'s maps) of `cycle` to `registry`. Returns
  `{registry, labels, events}`: the updated registry, `%{index => label}` for every archetype
  and what changed, `[{:new | {:split, label} | :gone | {:merged, label}, label}]`.
  """
  def match(registry, archetypes, cycle) do
    entries = registry.entries

    scored =
      for a <- archetypes, {e, j} <- Enum.with_index(entries), s = score(a, e), s != nil do
        {s, a.index, j}
      end

    {pairs, _, _} =
      scored
      |> Enum.sort_by(fn {s, i, j} -> {-s, i, j} end)
      |> Enum.reduce({%{}, MapSet.new(), MapSet.new()}, fn {_s, i, j}, {m, used_a, used_e} ->
        if MapSet.member?(used_a, i) or MapSet.member?(used_e, j),
          do: {m, used_a, used_e},
          else: {Map.put(m, i, j), MapSet.put(used_a, i), MapSet.put(used_e, j)}
      end)

    matched_entries = pairs |> Map.values() |> MapSet.new()
    taken = entries |> Enum.map(& &1.label) |> MapSet.new()

    {fresh, _} =
      archetypes
      |> Enum.reject(&Map.has_key?(pairs, &1.index))
      |> Enum.map_reduce(taken, fn a, taken ->
        label = unique(a.name, a.uid, taken)
        {{a, label}, MapSet.put(taken, label)}
      end)

    updated =
      for {e, j} <- Enum.with_index(entries) do
        case Enum.find(pairs, fn {_, jj} -> jj == j end) do
          {i, _} ->
            a = Enum.find(archetypes, &(&1.index == i))
            %{e | name: a.name, pair: a.pair, core: a.core, uid: a.uid, last: cycle}

          nil ->
            e
        end
      end

    added =
      for {a, label} <- fresh,
          do: %{
            label: label,
            name: a.name,
            pair: a.pair,
            core: a.core,
            uid: a.uid,
            first: cycle,
            last: cycle
          }

    labels =
      Map.merge(
        Map.new(pairs, fn {i, j} -> {i, Enum.at(entries, j).label} end),
        Map.new(fresh, fn {a, label} -> {a.index, label} end)
      )

    by_index = Map.new(archetypes, &{&1.index, &1})

    new_events =
      for {a, label} <- fresh do
        case related(a.core, matched_entries, entries, pairs, :entry) do
          nil -> {:new, label}
          from -> {{:split, from}, label}
        end
      end

    gone_events =
      for {e, j} <- Enum.with_index(entries), not MapSet.member?(matched_entries, j) do
        into =
          pairs
          |> Enum.map(fn {i, _} -> {jaccard(e.core, by_index[i].core), Map.fetch!(labels, i)} end)
          |> Enum.filter(fn {s, _} -> s >= @related_floor end)
          |> Enum.max_by(&elem(&1, 0), fn -> nil end)

        case into do
          nil -> {:gone, e.label}
          {_, label} -> {{:merged, label}, e.label}
        end
      end

    {%{entries: updated ++ added, last_cycle: cycle}, labels, new_events ++ gone_events}
  end

  # The label of the matched entry a new archetype overlaps most (at least the related floor).
  defp related(core, matched, entries, _pairs, :entry) do
    entries
    |> Enum.with_index()
    |> Enum.filter(fn {_, j} -> MapSet.member?(matched, j) end)
    |> Enum.map(fn {e, _} -> {jaccard(core, e.core), e.label} end)
    |> Enum.filter(fn {s, _} -> s >= @related_floor end)
    |> Enum.max_by(&elem(&1, 0), fn -> nil end)
    |> case do
      nil -> nil
      {_, label} -> label
    end
  end

  # nil when the archetype and the entry are not the same identity.
  defp score(a, e) do
    j = jaccard(a.core, e.core)
    same_uid = a.uid != nil and a.uid == e.uid

    if j >= @match_floor or same_uid,
      do: j + if(same_uid, do: 1.0, else: 0.0) + if(a.pair == e.pair, do: 0.05, else: 0.0),
      else: nil
  end

  defp unique(name, uid, taken) do
    cond do
      not MapSet.member?(taken, name) -> name
      uid != nil and not MapSet.member?(taken, "#{name} ##{uid}") -> "#{name} ##{uid}"
      true -> Enum.find(Stream.map(2..1000, &"#{name} ##{&1}"), &(not MapSet.member?(taken, &1)))
    end
  end

  @doc "The label for deck `cards` under `model` (its dominant archetype), given `labels` (`match/3`); nil when there is no model."
  def classify(nil, _labels, _cards), do: nil

  def classify(model, labels, cards) do
    mix = ArchetypeModel.pool_mixture(model, cards)
    {_, i} = mix |> Enum.with_index() |> Enum.max_by(&elem(&1, 0))
    Map.get(labels, i)
  end

  @doc """
  A deck's colour pair, independent of any model, so it is comparable across cycles: its two
  commonest colours among the spells (a second colour only with 4 or more cards), as letters in
  WUBRG order; `"C"` for a colourless deck.
  """
  def colour_pair(names) do
    counts =
      names
      |> Doppelgang.Companion.starting()
      |> Enum.map(&Doppelgang.Card.get/1)
      |> Enum.reject(&Doppelgang.Cube.land?/1)
      |> Enum.flat_map(&Doppelgang.Card.colours/1)
      |> Enum.frequencies()

    top =
      counts
      |> Enum.sort_by(fn {c, n} -> {-n, Enum.find_index(~w(W U B R G)a, &(&1 == c))} end)
      |> Enum.take(2)

    case top do
      [] -> "C"
      [{a, _}] -> Atom.to_string(a)
      [{a, _}, {b, n}] -> if n >= 4, do: order(a, b), else: Atom.to_string(a)
    end
  end

  defp order(a, b) do
    idx = fn c -> Enum.find_index(~w(W U B R G)a, &(&1 == c)) || 9 end
    [a, b] |> Enum.sort_by(idx) |> Enum.map_join(&Atom.to_string/1)
  end
end
