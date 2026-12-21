defmodule Doppelgang.DeckNets do
  @moduledoc """
  Per-deck networks: for each archetype (deck type) the identify stage found, its own way of
  playing (`params`, a value network), of drafting (`params`) and of building (`params`, the
  `Doppelgang.Builder` settings), specialised from the shared champion of the stage and kept next to it in `<champion dir>/decks/`:

      decks/index.etf      the archetype set as the nets see it: `table` (`Doppelgang.ArchetypeLean`'s
                           card lifts and fits), `ids` (`%{archetype index => stable id}`),
                           `labels` (`%{id => label}`)
      decks/<id>/params.etf, value.etf (play), meta.etf (`gen`, `promotions`, `parent`, ...)

  ## Identity

  The identify stage refits its archetypes every cycle, so an index is not stable; the id is.
  `sync/5` matches the cycle's archetypes to a registry (`Doppelgang.Progress.Identity`: core
  card overlap) and names each net folder by its archetype's stable label. An archetype that
  split from another starts as a copy of its parent's net, a new one from the shared net (the
  loops do that when they first train it); a merged-away one keeps its folder in case it
  comes back.

  ## Routing

  `route/2` finds the archetype of a deck or pool from the table's mixture (the prior times
  `exp(summed card lifts / 3)`, the same measure that leans the drafters); a top share under
  `min_share/0` is no archetype and the shared net is used. `play_options/2` gives the agent
  options of the deck's archetype; `draft_style/3` blends a drafter's style into the
  archetype's as the pool commits (the share, from `min_share/0` up to 1, is the weight).
  Everything is read from the files once and cached (`load/1` is a small handle).
  """

  alias Doppelgang.{ArchetypeLean, Value}
  alias Doppelgang.Progress.Identity

  @min_share 0.4

  @doc "A top archetype share under this is no archetype."
  def min_share, do: @min_share

  @doc "The folder of the per-deck nets of a stage champion folder."
  def dir(champion_dir), do: Path.join(champion_dir, "decks")

  ## Index and identity

  @doc """
  Matches `model`'s archetypes to the stable identities of the run (registry in
  `<cycle_dir>/decknets/registry.etf`, kept per model so a repeated call for the same model
  does not match twice), writes `<champion_dir>/decks/index.etf` and starts the folders of
  split archetypes from their parents. Returns `%{ids:, labels:, events:}`.
  """
  def sync(cycle_dir, champion_dir, model, card_names, cycle) do
    file = Path.join([cycle_dir, "decknets", "registry.etf"])
    hash = :erlang.phash2({model.prior, Enum.map(model.archetypes, &Map.get(&1, :uid))})
    stored = read(file)

    {labels, events} =
      if stored && stored.model_hash == hash do
        {stored.labels, stored.events}
      else
        registry = (stored && stored.registry) || Identity.new()
        cores = Identity.core_cards(model, card_names)
        {registry2, labels, events} = Identity.match(registry, cores, cycle)

        write(file, %{
          registry: registry2,
          model_hash: hash,
          labels: labels,
          events: events,
          cycle: cycle
        })

        {labels, events}
      end

    ids = Map.new(labels, fn {i, label} -> {i, id(label)} end)
    names = Map.new(labels, fn {_i, label} -> {id(label), label} end)
    base = dir(champion_dir)

    for {{:split, from}, label} <- events,
        File.dir?(Path.join(base, id(from))),
        not File.dir?(Path.join(base, id(label))) do
      File.cp_r!(Path.join(base, id(from)), Path.join(base, id(label)))

      update_meta(base, id(label), fn meta ->
        meta |> Map.drop([:tried, :last_cycle]) |> Map.put(:parent, id(from))
      end)
    end

    table = ArchetypeLean.table(model, card_names)
    write(Path.join(base, "index.etf"), %{table: table, ids: ids, labels: names})
    invalidate(base)
    %{table: table, ids: ids, labels: names, events: events}
  end

  @doc "A stable folder name for an archetype label."
  def id(label) do
    slug = label |> String.downcase() |> String.replace(~r/[^a-z0-9]+/, "_") |> String.trim("_")
    hex = :erlang.phash2(label) |> Integer.to_string(16) |> String.downcase()
    "#{String.slice(slug, 0, 40)}-#{hex}"
  end

  ## Loading

  @doc "A handle on the per-deck nets saved in `champion_dir`, or nil when it has none."
  def load(champion_dir) do
    base = dir(champion_dir)
    if File.exists?(Path.join(base, "index.etf")), do: %{dir: base}
  end

  @doc "The nets of a handle: `%{table, ids, labels, entries: %{id => %{params, value, meta}}}` (cached)."
  def get(%{dir: base}) do
    key = {__MODULE__, base}

    case :persistent_term.get(key, nil) do
      nil ->
        index = read(Path.join(base, "index.etf"))
        entries = for id <- Map.values(index.ids), e = entry(base, id), into: %{}, do: {id, e}
        loaded = Map.put(index, :entries, entries)
        :persistent_term.put(key, loaded)
        loaded

      loaded ->
        loaded
    end
  end

  def get(%{entries: _} = nets), do: nets

  @doc "Forgets what was cached for the nets in `base` (call after writing there)."
  def invalidate(base), do: :persistent_term.erase({__MODULE__, base})

  @doc "The saved entry of `id` in `base` (`decks/`): `%{params, value, meta}`, or nil."
  def entry(base, id) do
    folder = Path.join(base, id)
    params = Path.join(folder, "params.etf")

    if File.exists?(params) do
      value = Path.join(folder, "value.etf")

      %{
        params: read(params),
        value: if(File.exists?(value), do: Value.load(value)),
        meta: read(Path.join(folder, "meta.etf")) || %{}
      }
    end
  end

  @doc "Saves an entry (`params`, optionally `value`, `meta`) in `base/<id>`."
  def put_entry(base, id, %{params: params} = entry) do
    folder = Path.join(base, id)
    File.mkdir_p!(folder)
    write(Path.join(folder, "params.etf"), params)

    case Map.get(entry, :value) do
      nil -> File.rm(Path.join(folder, "value.etf"))
      value -> Value.save(value, Path.join(folder, "value.etf"))
    end

    if Map.has_key?(entry, :meta), do: write(Path.join(folder, "meta.etf"), entry.meta)
    invalidate(base)
    :ok
  end

  @doc "An entry's meta without loading its networks, `%{}` when there is none."
  def meta(base, id), do: read(Path.join([base, id, "meta.etf"])) || %{}

  @doc "Changes an entry's meta with `fun`."
  def update_meta(base, id, fun) do
    file = Path.join([base, id, "meta.etf"])
    write(file, fun.(read(file) || %{}))
    invalidate(base)
  end

  ## Routing

  @doc "The mixture of `names` (cards of a deck or pool) over the archetypes, from the table."
  def mixture(%{table: table}, names) do
    lifts = for n <- names, l = table.lift[n], do: l
    ArchetypeLean.mixture(table, lifts)
  end

  @doc """
  `{id, share}` of the archetype `names` lean to most, when its share is at least
  `min_share/0` and the nets have an entry for it; else nil.
  """
  def route(nets, names) do
    nets = get(nets)
    mix = mixture(nets, names)
    {share, i} = mix |> Enum.with_index() |> Enum.max()
    id = nets.ids[i]
    if share >= @min_share and id != nil and Map.has_key?(nets.entries, id), do: {id, share}
  end

  @doc "`{archetype index, share}` of the top archetype of `names` under an index (`sync/5`'s table), whatever the entries."
  def top(%{table: _} = index, names) do
    {share, i} = index |> mixture(names) |> Enum.with_index() |> Enum.max()
    {i, share}
  end

  @doc """
  The params saved for the archetype `names` (a pool or deck) belong to, in the nets of `nets`:
  the builder's settings when `nets` is a build champion's; nil when no entry claims the names.
  """
  def params_for(nets, names) do
    nets = get(nets)

    with {id, _share} <- route(nets, names),
         %{params: params} <- nets.entries[id] do
      params
    else
      _ -> nil
    end
  end

  @doc """
  The agent options of the archetype `deck` (card names) belongs to: its params without
  exploration and its value network as `consider_model:`; `[]` when no entry claims the deck.
  """
  def play_options(nets, deck) do
    nets = get(nets)

    with {id, _share} <- route(nets, deck),
         %{params: params} = entry <- nets.entries[id] do
      params = params |> Doppelgang.Agents.Tactics.migrate() |> Keyword.delete(:perturb)
      params ++ if(entry.value, do: [consider_model: entry.value], else: [])
    else
      _ -> []
    end
  end

  @draft_keys [:commitment, :signals, :overlap, :signal_fade, :lane_shift]

  @doc """
  A drafter seat's `%{style:, noise:, lean:}` (`style` a keyword list, `lean` a spec or nil)
  holding `pool` (card names), moved towards its archetype's: each number is
  `(1 - w) * shared + w * archetype's` with `w = (share - min_share) / (1 - min_share)`, and a
  lean spec's `scale`, `strength` and `fade` likewise. Unchanged when the pool leans to none.
  """
  def draft_style(nets, %{style: style, noise: noise, lean: lean} = seat, pool) do
    nets = get(nets)

    with {id, share} <- route(nets, pool),
         %{params: params} <- nets.entries[id] do
      w = min((share - @min_share) / (1.0 - @min_share), 1.0)
      blend = fn a, b -> if is_number(a) and is_number(b), do: (1 - w) * a + w * b, else: a end

      style =
        Enum.map(style, fn {k, v} ->
          {k, if(k in @draft_keys, do: blend.(v, params[k]), else: v)}
        end)

      lean =
        case lean do
          %{table: _, scale: s, strength: st, fade: f} = spec ->
            %{
              spec
              | scale: blend.(s, params[:lean]),
                strength: blend.(st, params[:strength]),
                fade: blend.(f, params[:strength_fade])
            }

          other ->
            other
        end

      %{seat | style: style, noise: blend.(noise, params[:noise]), lean: lean}
    else
      _ -> seat
    end
  end

  ## Summary

  @doc """
  What the per-deck nets in a stage champion folder are: `[%{id, label, gen, promotions, parent}]`
  (entries of archetypes in the current index only), `[]` without nets.
  """
  def summary(champion_dir) do
    case load(champion_dir) do
      nil ->
        []

      handle ->
        nets = get(handle)

        for {id, label} <- Enum.sort_by(nets.labels, &elem(&1, 1)), e = nets.entries[id] do
          %{
            id: id,
            label: label,
            gen: Map.get(e.meta, :gen, 0),
            promotions: Map.get(e.meta, :promotions, []),
            parent: Map.get(e.meta, :parent)
          }
        end
    end
  end

  ## Allocation

  @doc """
  Splits `seconds` over `items` (`[{key, weight}]`) in proportion to their weights:
  `[{key, seconds}]`, in the order given.
  """
  def allocate(_items, seconds) when seconds <= 0, do: []
  def allocate([], _seconds), do: []

  def allocate(items, seconds) do
    total = items |> Enum.map(&elem(&1, 1)) |> Enum.sum() |> max(1.0e-9)
    for {key, w} <- items, do: {key, seconds * w / total}
  end

  @doc """
  This turn's share of `seconds` for `items` (`[{key, weight}]`): `{[{key, seconds}], waiting}`.
  Only as many as can have `min_slice` seconds each get a turn, those that have waited longest
  first (`waited`: key -> cycles since its last turn; then by weight), so a rare archetype is not
  left out for ever. Each gets `min_slice` and the rest is split by weight.
  """
  def turns(items, seconds, min_slice, waited) do
    fit = if min_slice > 0, do: max(trunc(seconds / min_slice), 1), else: length(items)

    {now, waiting} =
      items |> Enum.sort_by(fn {key, w} -> {-waited.(key), -w} end) |> Enum.split(fit)

    floor = min(min_slice, seconds / max(length(now), 1))
    slices = for {key, s} <- allocate(now, seconds - floor * length(now)), do: {key, floor + s}

    slices =
      if slices == [] and seconds > 0, do: for({key, _} <- now, do: {key, floor}), else: slices

    {slices, Enum.map(waiting, &elem(&1, 0))}
  end

  ## Attempts

  # An archetype's meta keeps, over the cycles, `attempt` (how many it has had: the seed of the
  # next one, so no two use the same options, pods or games), `tried` (`%{challenge => context}`
  # against its current champion) and `last_cycle` (its last turn).

  @doc "What of an entry's meta outlives a fresh copy of the shared champion."
  def carried(nil), do: %{}
  def carried(%{meta: meta}), do: Map.take(meta, [:attempt, :last_cycle])

  @doc "`meta` with its turn in `cycle` noted."
  def turn(meta, cycle), do: Map.put(meta, :last_cycle, cycle)

  @doc "`meta` with one more attempt counted."
  def next_attempt(meta), do: Map.update(meta, :attempt, 1, &(&1 + 1))

  @doc """
  A hash of everything around archetype `id`'s entry in `champion_dir`: the champions of all
  stages (`champions`: `%{stage => folder}`) and every other per-deck net. While it stays the
  same, playing the same challenger against the same champion again can teach nothing.
  """
  def context(champion_dir, id, champions) do
    own = Path.join(dir(champion_dir), id)

    [champion_dir | Map.values(champions)]
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.flat_map(fn folder ->
      Path.wildcard(Path.join(folder, "*.etf")) ++
        Path.wildcard(Path.join(folder, "decks/*/{params,value}.etf"))
    end)
    |> Enum.reject(&(Path.dirname(&1) == own))
    |> Enum.map(&{&1, :erlang.md5(File.read!(&1))})
    |> :erlang.phash2()
  end

  @doc """
  Options for a challenger to `entry`: the first that `propose` (seed -> params) gives, from
  `seed` on, that has not been tried against this champion; else one last tried in another
  `context`; nil when all it finds were tried in this one. `{params, meta}`, noted in the meta.
  """
  def challenger(entry, context, seed, propose) do
    tried = Map.get(entry.meta, :tried, %{})
    now = Enum.sort(entry.params)

    0..199
    |> Enum.reduce_while(nil, fn k, again ->
      params = propose.(seed + k)
      key = :erlang.phash2({Map.get(entry.meta, :gen, 0), now, Enum.sort(params)}, 4_294_967_296)

      cond do
        Enum.sort(params) == now -> {:cont, again}
        not Map.has_key?(tried, key) -> {:halt, {params, key}}
        again == nil and tried[key] != context -> {:cont, {params, key}}
        true -> {:cont, again}
      end
    end)
    |> case do
      nil -> nil
      {params, key} -> {params, Map.put(entry.meta, :tried, Map.put(tried, key, context))}
    end
  end

  @doc "A weight for an archetype of `data` decks (or draft share) and the model's `strength`: more data and stronger decks first."
  def weight(data, strength), do: data * (1.0 + 2.0 * max(strength || 0.0, 0.0))

  ## Files

  defp read(file) do
    if File.exists?(file), do: file |> File.read!() |> :erlang.binary_to_term()
  end

  defp write(file, term) do
    File.mkdir_p!(Path.dirname(file))
    File.write!(file, :erlang.term_to_binary(term))
  end
end
