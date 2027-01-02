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

  alias Doppelgang.{
    DeckChoice,
    ArchetypeLean,
    BuildStudent,
    Card,
    CardModel,
    CardNet,
    DeckModel,
    Environment,
    HandModel,
    PickModel,
    PickTiming,
    Value
  }

  alias Doppelgang.Agents.Student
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
    colours = colours_of(read(file))

    # The decks counted until now stay counted (`Doppelgang.TypeTable`).
    index = Map.take(read(Path.join(base, "index.etf")) || %{}, [:counts, :won])
    index = Map.merge(index, %{table: table, ids: ids, labels: names, colours: colours})
    write(Path.join(base, "index.etf"), index)

    invalidate(base)
    %{table: table, ids: ids, labels: names, events: events}
  end

  @doc """
  `%{id => colours}` of every type of the run's registry (`sync/5`): the colours the identify stage
  measured in the type's decks. Its label only says what the type was first called.
  """
  def colours_of(%{registry: %{entries: entries}}),
    do: Map.new(entries, fn e -> {id(e.label), pair_colours(e.pair)} end)

  def colours_of(_), do: %{}

  @doc "The colours a type's label (or id) begins with (`[:U, :R]` of \"UR tempo\"), `[]` when it names none."
  def label_colours(label) do
    case Regex.run(~r/^([wubrg]{1,5})(?=[ _]|$)/i, label) do
      [_, letters] -> pair_colours(letters)
      _ -> []
    end
  end

  defp pair_colours(letters) do
    given = letters |> to_string() |> String.upcase() |> String.graphemes()
    for {l, c} <- [{"W", :W}, {"U", :U}, {"B", :B}, {"R", :R}, {"G", :G}], l in given, do: c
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
        # The identify stage's types, and those of colours it has no type for (three-colour
        # decks), which say themselves what they are (`meta.colours`).
        found = for f <- File.ls!(base), File.dir?(Path.join(base, f)), do: f
        known = Map.values(index.ids)

        entries =
          for id <- Enum.uniq(known ++ found),
              e = entry(base, id),
              id in known or match?(%{colours: [_ | _]}, e.meta),
              into: %{},
              do: {id, e}

        loaded =
          index
          |> Map.update!(:table, &Doppelgang.DraftRouter.prepare/1)
          |> Map.put(:entries, entries)
          |> with_about()
          |> with_types()
          |> Map.put(:router, router(base))
          |> Map.put(:choice, DeckChoice.load(Path.dirname(base)))

        :persistent_term.put(key, loaded)
        loaded

      loaded ->
        loaded
    end
  end

  def get(%{entries: _} = nets), do: nets

  # What the draft router reads of each type besides the identify stage's description: its colours, what cards are
  # worth to it and how strong it is now.
  defp with_types(%{table: table} = nets) do
    types =
      for i <- 0..(Map.get(table, :k, 0) - 1)//1 do
        e = nets.entries[nets.ids[i]]

        %{
          colours: (e && e.meta && e.meta[:colours]) || [],
          worth: Doppelgang.Worth.table(e && e[:ratings]),
          ratings: e && e[:ratings],
          strength:
            (e && e.meta && e.meta[:strength]) || Enum.at(Map.get(table, :strength) || [], i) ||
              0.0
        }
      end

    place = with %{place: {env, _}} <- nets[:about], do: env, else: (_ -> nil)
    %{nets | table: Map.merge(table, %{types: types, place: place})}
  end

  # What a seat knows of the cards whatever it drafts (`Doppelgang.PickTiming.rows/6`): how good each is in the deck that
  # likes it best, among the environment's cards, and what drafts and games have shown of it (`Doppelgang.CardStats`).
  defp with_about(nets) do
    rated = for {_, e} <- nets.entries, table = Doppelgang.Worth.table(e[:ratings]), do: table

    best =
      for table <- rated, {name, _} <- table.ratings, reduce: %{} do
        acc ->
          Map.update(
            acc,
            name,
            Doppelgang.Worth.over(table, name),
            &max(&1, Doppelgang.Worth.over(table, name))
          )
      end

    environment =
      Enum.find_value(nets.entries, fn {_, e} ->
        with %{place: {env, _}} <- e[:card_value], do: env, else: (_ -> nil)
      end)

    # What each further copy of a card has been worth less, on average over the decks that know (`Doppelgang.DeckSearch`).
    copies =
      for {_, e} <- nets.entries,
          {name, x} <- Map.get(e[:card_value] || %{}, :bends, %{}),
          do: {name, x}

    copies =
      copies
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Map.new(fn {name, xs} -> {name, Enum.sum(xs) / length(xs)} end)

    Map.put(nets, :about, %{best: best, copies: copies, place: environment && {environment, []}})
  end

  @doc "The router saved with a draft champion (`<champion>/router.etf`, `base` its `decks/` folder), or nil."
  def router(base),
    do:
      Path.join(Path.dirname(base), "router.etf")
      |> read()
      |> CardNet.from_file()
      |> Doppelgang.DraftRouter.widen()

  @doc "Saves a router with the draft champion of `base` (its `decks/` folder)."
  def put_router(base, router) do
    Doppelgang.DraftRouter.save(router, Path.join(Path.dirname(base), "router.etf"))
    invalidate(base)
  end

  # The colours each type leans to: those that make up at least a quarter of the colours of the
  # cards it fits, by fit; worked out once per table.
  @doc false
  def type_colours(table) do
    key = {__MODULE__, :colours, :erlang.phash2({table.k, table.prior, map_size(table.fit)})}

    case :persistent_term.get(key, nil) do
      nil ->
        colours = [:W, :U, :B, :R, :G]
        zero = List.duplicate(0.0, length(colours))

        sums =
          Enum.reduce(table.fit, List.duplicate(zero, table.k), fn {name, fit}, acc ->
            if Doppelgang.Card.card?(name) do
              card = Doppelgang.Card.get(name)
              cs = if Doppelgang.Cube.land?(card), do: [], else: Doppelgang.Cube.colours(card)
              flags = Enum.map(colours, &if(&1 in cs, do: 1.0 / max(length(cs), 1), else: 0.0))
              Enum.zip_with(acc, fit, fn row, f -> Enum.zip_with(row, flags, &(&1 + f * &2)) end)
            else
              acc
            end
          end)

        per_type =
          for row <- sums do
            total = max(Enum.sum(row), 1.0e-9)
            for {c, v} <- Enum.zip(colours, row), v / total >= 0.25, do: c
          end

        :persistent_term.put(key, per_type)
        per_type

      per_type ->
        per_type
    end
  end

  @doc """
  The router state of a seat (`Doppelgang.DraftRouter.new_state/2`, made when `state` is nil)
  after it looks at `pack` (cards or their names): call once per pack, before the pick.
  """
  def router_see(nets, state, pack, cards_total) do
    nets = get(nets)

    state =
      state ||
        Doppelgang.DraftRouter.new_state(nets.table,
          cards_total: cards_total,
          colours: type_colours(nets.table)
        )

    Doppelgang.DraftRouter.see(state, pack)
  end

  @doc "Forgets what was cached for the nets in `base` (call after writing there)."
  def invalidate(base), do: :persistent_term.erase({__MODULE__, base})

  @doc """
  The saved entry of `id` in `base` (`decks/`): `%{params, value, meta, pick, student, deck_value}`
  or nil. `pick` (a `Doppelgang.PickModel`, drafting), `student` (a `Doppelgang.BuildStudent`
  model) and `deck_value` (a `Doppelgang.DeckModel`) are the type's own networks of the draft and
  build stages; `card_value` (a `Doppelgang.CardModel` fitted on the games of this type's decks)
  is what cards are worth in them, as a card that is poor in most decks can be the best of one:
  its `ratings` (`%{card name => rating}`, of the cards it was fitted on) take the place of the
  shared ones when the type is drafted and built; `hand_value` (a `Doppelgang.HandModel`) judges
  this type's opening hands; `timing` (a `Doppelgang.PickTiming`) says what a card is worth more or
  less at this very pick. Each is nil in an entry saved without it (the shared one is used then).
  """
  def entry(base, id) do
    folder = Path.join(base, id)
    params = Path.join(folder, "params.etf")

    if File.exists?(params) do
      # (Whatever size they were saved with, they come in today's, saying the same: `Doppelgang.NetSizes`.)
      entry = %{
        params: read(params),
        value: optional(folder, "value.etf", &position/1),
        meta: read(Path.join(folder, "meta.etf")) || %{},
        pick:
          optional(
            folder,
            "pick.etf",
            &(&1 |> PickModel.load() |> PickModel.widen() |> PickModel.ready())
          ),
        student: optional(folder, "student.etf", &(&1 |> read() |> BuildStudent.widen())),
        deck_value:
          optional(folder, "deck_value.etf", &(&1 |> DeckModel.load() |> DeckModel.widen())),
        card_value:
          optional(folder, "card_value.etf", &(&1 |> CardModel.load() |> CardModel.widen())),
        hand_value:
          optional(folder, "hand_value.etf", &(&1 |> HandModel.load() |> HandModel.widen())),
        timing: optional(folder, "timing.etf", &PickTiming.load/1),
        versions: versions(folder)
      }

      ratings = ratings(entry.card_value)
      # The deck judge knows what the cards are worth in this deck.
      deck_value =
        DeckModel.with_ratings(entry.deck_value, ratings, environment(entry.card_value))

      Map.merge(entry, %{ratings: ratings, deck_value: deck_value})
    end
  end

  @doc "What a type's own card-value network rates the cards it was fitted on (nil without one)."
  def ratings(nil), do: nil

  def ratings(%{offsets: offsets} = model) do
    cards = for name <- Map.keys(offsets), Card.card?(name), do: Card.get(name)
    {lands, spells} = Enum.split_with(cards, &Card.land?/1)

    # (In the spread the other networks have learned to read, whatever games have said of how far beliefs hold.)
    scale = Environment.network_scale() / CardModel.unit(model)

    rated =
      model |> CardModel.values(spells, scale: scale) |> Map.take(Enum.map(spells, & &1.name))

    # A land is worth an average card of the deck, more or less what its games showed of it: `rate/3` adds that to
    # what the land is worth to any deck.
    middle = mean(rated)
    Map.merge(rated, Map.new(lands, &{&1.name, middle + scale * offsets[&1.name]}))
  end

  @doc "The judge of positions saved in `file` with the rankers of options it carries, in today's size."
  def position(file) do
    case Value.load(file) do
      %{archetype: set} = net when is_binary(set) or is_atom(set) ->
        net = Value.widen(net, to_string(set))
        if net[:student], do: Map.update!(net, :student, &Student.widen/1), else: net

      net ->
        net
    end
  end

  defp environment(%{place: {environment, _}}), do: environment
  defp environment(_), do: nil

  @versions 12

  @doc """
  Keeps how a type drafts now (`entry`: what cards are worth to it and its pick timing) among its earlier versions,
  the newest first and at most #{@versions}, for the table to have some variety (`Doppelgang.Personality`).
  """
  def remember(base, id, entry) do
    folder = Path.join(base, id)
    now = %{ratings: entry[:ratings], timing: entry[:timing]}

    if now.ratings != nil do
      earlier = Enum.reject(versions(folder), &(&1 == now))
      write(Path.join(folder, "versions.etf"), Enum.take([now | earlier], @versions))
      invalidate(base)
    end

    :ok
  end

  defp versions(folder) do
    for v <- read(Path.join(folder, "versions.etf")) || [],
        do: %{v | timing: v.timing && PickTiming.current(v.timing)}
  end

  defp optional(folder, name, load) do
    file = Path.join(folder, name)
    if File.exists?(file), do: load.(file)
  end

  @own_files [
    pick: "pick.etf",
    student: "student.etf",
    deck_value: "deck_value.etf",
    card_value: "card_value.etf",
    hand_value: "hand_value.etf",
    timing: "timing.etf"
  ]

  @doc """
  Saves an entry (`params`, optionally `value`, `meta` and the own networks `pick`, `student`,
  `deck_value`, `card_value`, `hand_value`) in `base/<id>`. An own network the entry map does not have is left as it was;
  one that is nil is removed.
  """
  def put_entry(base, id, %{params: params} = entry) do
    folder = Path.join(base, id)
    File.mkdir_p!(folder)
    write(Path.join(folder, "params.etf"), params)

    case Map.get(entry, :value) do
      nil -> File.rm(Path.join(folder, "value.etf"))
      value -> Value.save(value, Path.join(folder, "value.etf"))
    end

    for {key, file} <- @own_files, Map.has_key?(entry, key) do
      path = Path.join(folder, file)

      case {key, Map.get(entry, key)} do
        {_, nil} -> File.rm(path)
        {:pick, net} -> PickModel.save(net, path)
        {:student, model} -> write(path, CardNet.bare(model))
        {:deck_value, model} -> DeckModel.save(Map.drop(model, [:ratings, :environment]), path)
        {:card_value, model} -> CardModel.save(model, path)
        {:hand_value, model} -> HandModel.save(model, path)
        {:timing, model} -> PickTiming.save(model, path)
      end
    end

    if Map.has_key?(entry, :meta), do: write(Path.join(folder, "meta.etf"), entry.meta)
    invalidate(base)
    :ok
  end

  @doc """
  Gives `id` a copy of each network in `networks` (`%{value:, pick:, card_value:, ...}`) it does not
  have yet; what it has stays, as a type's networks are its own from the first copy on.
  """
  def fill(base, id, networks) do
    entry = entry(base, id)

    missing =
      for {k, net} <- networks, net != nil, Map.get(entry, k) == nil, into: %{}, do: {k, net}

    put_entry(base, id, entry |> Map.take([:params, :value]) |> Map.merge(missing))
    Map.keys(missing)
  end

  @doc "The files of an entry folder, the own networks' included."
  def entry_files, do: ["params.etf", "value.etf" | Keyword.values(@own_files)]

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

  @main_share 0.6
  @more_colours 4
  @spells 23

  @doc """
  `{id, share}` of the archetype `names` lean to most, when its share is at least
  `min_share/0` and the nets have an entry for it; else nil.

  Entries that say which colours their deck plays (`meta.colours`) go first: the names belong to
  the one whose colours hold most of their coloured spells (`by_colours/2`). The mixture knows the
  decks as they were drafted when the identify stage ran; once a type has learned better cards
  its decks don't look like that description any more. Among such entries every deck belongs to one:
  a deck that fits none well goes to the nearest, not to the shared nets.
  """
  def route(nets, names) do
    nets = get(nets)
    coloured = by_colours(nets, names)

    case coloured do
      {_, share} when share >= @main_share -> coloured
      _ -> by_mixture(nets, names) || coloured || nearest(nets, names)
    end
  end

  # Of several types of the same colours the one the mixture puts first.
  defp closest([id], _nets, _names), do: id

  defp closest(ids, nets, names) do
    shares =
      nets |> mixture(names) |> Enum.with_index() |> Map.new(fn {p, i} -> {nets.ids[i], p} end)

    Enum.max_by(ids, &{Map.get(shares, &1, 0.0), &1})
  end

  # `{id, share of the coloured spells its colours can play}` of the best type; a type of more
  # colours has to play `@more_colours` spells more for each to be preferred. Of a whole pool only
  # as many as a deck plays count (`@spells`): more colours always hold more of a pool.
  defp by_colours(nets, names) do
    typed = for {id, %{meta: %{colours: [_ | _] = colours}}} <- nets.entries, do: {id, colours}

    cards =
      if typed == [],
        do: [],
        else:
          for(
            n <- names,
            Card.card?(n),
            c = Card.get(n),
            not Card.land?(c),
            [_ | _] = cs <- [Card.colours(c)],
            do: cs
          )

    if cards != [] do
      {{_, _, _, share}, ids} =
        typed
        |> Enum.group_by(&Enum.sort(elem(&1, 1)), &elem(&1, 0))
        |> Enum.map(fn {colours, ids} ->
          held = Enum.count(cards, &(&1 -- colours == []))
          share = min(held / min(length(cards), @spells), 1.0)
          {{min(held, @spells) - @more_colours * length(colours), held, colours, share}, ids}
        end)
        |> Enum.max()

      {closest(ids, nets, names), share}
    end
  end

  # Cards of no colour say nothing about colours: the type the mixture puts first, however unsure.
  defp nearest(nets, names) do
    if Enum.any?(nets.entries, fn {_, e} -> match?(%{colours: [_ | _]}, e.meta) end) do
      nets
      |> mixture(names)
      |> Enum.with_index()
      |> Enum.filter(fn {_, i} -> Map.has_key?(nets.entries, nets.ids[i]) end)
      |> Enum.max(fn -> nil end)
      |> case do
        nil -> nil
        {share, i} -> {nets.ids[i], share}
      end
    end
  end

  defp by_mixture(nets, names) do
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
  exploration, its value network as `consider_model:` and its opening-hand network as
  `hand_model:`; `[]` when no entry claims the deck.
  """
  def play_options(nets, deck) do
    nets = get(nets)

    with {id, _share} <- route(nets, deck),
         %{params: params} = entry <- nets.entries[id] do
      params = params |> Doppelgang.Champion.skilled() |> Keyword.delete(:perturb)

      params ++
        if(entry.value, do: [consider_model: entry.value], else: []) ++
        if(entry[:hand_value], do: [hand_model: entry.hand_value], else: []) ++
        if(entry[:ratings], do: [card_worth: entry.ratings], else: [])
    else
      _ -> []
    end
  end

  @doc """
  The entry of the archetype `names` (a pool or deck) belong to, in the nets of `nets` (see
  `route/2`), or nil.
  """
  def entry_for(nets, names) do
    nets = get(nets)

    with {id, _share} <- route(nets, names), %{} = entry <- nets.entries[id], do: entry
  end

  # How much a type's own card values count in its drafts, see `rate/3`.
  @pull 6.0
  @off 3.0

  @draft_keys [:commitment, :signals, :overlap, :signal_fade, :lane_shift]

  @doc """
  A drafter seat's `%{style:, noise:, lean:}` (`style` a keyword list, `lean` a spec or nil)
  holding `pool` (card names), moved towards its types' by `draft_view/4` (a fresh router state:
  nothing seen yet).
  """
  def draft_style(nets, seat, pool), do: nets |> draft_view(seat, pool) |> elem(0)

  @router_top 3
  # A type with less of a say in a pick than this isn't asked about its timing: it would only cost time.
  @some_say 0.02
  # How much what a deck comes to counts for an open seat, for each unit of log-odds.
  @choice_pull 5.0

  @doc """
  The weights `[{id, p}]` with which the types' nets count for a seat holding `pool` (names), from
  the router's weights (`Doppelgang.DraftRouter.weights/3`, the mixture rule when there is
  no router) of the (up to 3) heaviest types that have an entry, skipping those of weight 0. The rest,
  the "unclear" chance and the types without nets, stays with the shared net. `rstate` is the
  seat's router state (`router_see/4`).
  """
  def type_weights(nets, pool, rstate \\ nil) do
    nets = get(nets)

    state =
      rstate || Doppelgang.DraftRouter.new_state(nets.table, colours: type_colours(nets.table))

    %{types: ps} = Doppelgang.DraftRouter.weights(Map.get(nets, :router), state, pool)

    weights =
      for {p, i} <- Enum.with_index(ps),
          id = nets.ids[i],
          id != nil,
          p > 0.0,
          Map.has_key?(nets.entries, id),
          do: {id, p}

    weights |> Enum.sort_by(&(-elem(&1, 1))) |> Enum.take(@router_top)
  end

  @doc """
  `{seat, own}` for a seat (`%{style:, noise:, lean:}`) holding `pool` (names) with the nets of
  `nets` (a `load/1` handle or loaded nets), asked afresh at every pick (`rstate`: the seat's
  router state, `router_see/4`). Each number of the style
  is `(1 - sum p) * shared + sum p_i * type i's`, the weights `type_weights/3`, and a lean
  spec's `scale`, `strength` and `fade` likewise (a lean that forces an archetype, as practice
  does, stays as it is). `own` is `[{pick network, p}]` of the types with their own pick
  network, blended the same way by `Doppelgang.Drafter.net_blend/6`; `[]` when no type counts
  (the first picks, a pool leaning nowhere, a type without nets), so nothing is scored twice.
  """
  def draft_view(nets, %{style: style, noise: noise, lean: lean} = seat, pool, rstate \\ nil) do
    nets = get(nets)
    forced = forced(nets, lean)

    weights =
      if forced,
        do: [{forced, 1.0}],
        else: nets |> type_weights(pool, rstate) |> open(nets, pool, rstate)

    case weights do
      [] ->
        {seat, []}

      weights ->
        entries = for {id, p} <- weights, do: {nets.entries[id], p}
        sum = weights |> Enum.map(&elem(&1, 1)) |> Enum.sum() |> min(1.0)

        mix = fn a, key ->
          if is_number(a) do
            (1 - sum) * a +
              Enum.sum(
                for {e, p} <- entries do
                  b = e.params[key]
                  p * if(is_number(b), do: b, else: a)
                end
              )
          else
            a
          end
        end

        style =
          Enum.map(style, fn {k, v} -> {k, if(k in @draft_keys, do: mix.(v, k), else: v)} end)

        ratings = for {e, p} <- entries, e[:ratings] != nil, do: {e.ratings, p}
        # What a type's own card values don't decide: the part left to the identifier's
        # description of the decks and to the pick networks, which learned from drafts made
        # before the type knew its cards.
        rest = max(1.0 - Enum.sum(for {_, p} <- ratings, do: p), 0.0)

        lean =
          case lean do
            _ when forced != nil ->
              nil

            %{table: _, scale: s, strength: st, fade: f, force: nil} = spec ->
              %{
                spec
                | scale: mix.(s, :lean) * rest,
                  strength: mix.(st, :strength) * rest,
                  fade: mix.(f, :strength_fade)
              }

            other ->
              other
          end

        place = with %{place: {env, _}} <- nets[:about], do: env, else: (_ -> nil)

        own =
          for {e, p} <- entries,
              e[:pick] != nil,
              do: {CardNet.asked(e.pick, place, e[:ratings]), p}

        seat = %{seat | style: style, noise: mix.(noise, :noise), lean: lean}

        # A type's own pick network has its say beside its card values; the shared one only in
        # the part no type's values decide.
        say = Enum.sum(for {_, p} <- own, do: p)
        picks = min(max(rest, say), 1.0)

        timings =
          for {e, p} <- entries,
              e[:timing] != nil,
              p >= @some_say,
              do: {CardNet.asked(e.timing, place, e[:ratings]), p}

        extra = %{
          ratings: ratings,
          rest: rest,
          picks: picks,
          timings: timings,
          about: nets[:about]
        }

        {if(ratings == [], do: seat, else: Map.merge(seat, extra)), own}
    end
  end

  # While a seat is open (the part of the pick the router gives to no type), the types that know
  # their cards share it by how likely the pool makes each deck and by what it would come to from
  # here (`Doppelgang.DeckChoice`, learned from our own drafts and what was won with them): a deck
  # that wins is worth heading for before anything points to it, and less so once others at the
  # table take its cards. So the shared drafter has no say once every type knows its cards; types
  # without values of their own keep their part with it.
  defp open(weights, nets, pool, rstate) do
    rated = for {i, id} <- nets.ids, e = nets.entries[id], e[:ratings] != nil, do: {i, id, e}
    left = max(1.0 - Enum.sum(Enum.map(weights, &elem(&1, 1))), 0.0)

    if rated == [] or left == 0.0 do
      weights
    else
      t = nets.table
      comes_to = comes_to(nets, pool, rstate)
      mix = ArchetypeLean.mixture(t, for(n <- pool, l = t.lift[n], do: l))

      tilted =
        for {m, says} <- Enum.zip(mix, comes_to),
            do: m * :math.exp(Map.get(nets, :choice_pull, @choice_pull) * says)

      # The pairs of colours the identify stage found no deck of (`Doppelgang.DeckSet.pairs/2`):
      # as likely as the others are on average, by how much of the pool their colours can play.
      unfound = unfound(nets, pool, Enum.sum(tilted) / max(length(tilted), 1))

      shares = for({i, id, _} <- rated, do: {id, Enum.at(tilted, i)}) ++ unfound

      total = max(Enum.sum(tilted) + Enum.sum(for {_, w} <- unfound, do: w), 1.0e-9)

      for {id, share} <- shares, reduce: weights do
        acc ->
          p = left * share / total

          case List.keytake(acc, id, 0) do
            {{_, q}, rest} -> [{id, q + p} | rest]
            nil -> [{id, p} | acc]
          end
      end
    end
  end

  defp unfound(nets, pool, average) do
    known = Map.values(nets.ids)

    types =
      for {id, %{ratings: r, meta: %{colours: [_, _] = colours}}} when r != nil <- nets.entries,
          id not in known,
          do: {id, colours}

    coloured =
      if types == [],
        do: [],
        else:
          for(n <- pool, Card.card?(n), c = Card.get(n), not Card.land?(c), do: Card.colours(c))
          |> Enum.reject(&(&1 == []))

    for {id, colours} <- types do
      held = Enum.count(coloured, &(&1 -- colours == []))
      # One card more than there are, so that a first pick doesn't rule the others out.
      {id, average * (held + 1) / (length(coloured) + 1)}
    end
  end

  defp comes_to(%{choice: %{} = choice} = nets, pool, rstate) do
    state =
      rstate || Doppelgang.DraftRouter.new_state(nets.table, colours: type_colours(nets.table))

    {per_type, global} = Doppelgang.DraftRouter.features(state, pool)
    seen = CardNet.on?(choice) && Doppelgang.DraftRouter.seen(state, pool)
    DeckChoice.says(choice, per_type, global, seen || nil)
  end

  defp comes_to(nets, _pool, _rstate), do: List.duplicate(0.0, nets.table.k)

  # The type a seat is steered into (`Doppelgang.Practice.focus_drafter/3`), if it has card values
  # of its own to be steered by: they lead from the first pick, in place of the description.
  defp forced(nets, %{force: i}) when i != nil do
    id = if is_binary(i), do: i, else: nets.ids[i]
    if get_in(nets.entries, [Access.key(id, %{}), Access.key(:ratings)]), do: id
  end

  defp forced(_nets, _lean), do: nil

  @doc """
  `values` (`%{name => rating}`) for `cards`, blended with the types' own `ratings`
  (`[{ratings, p}]`, a seat's `:ratings` from `draft_view/4`) as `(1 - sum p) * shared + sum p_i *
  own_i`. Heading for a deck is heading for the cards that win in it: what sets a card apart in a
  type's own ratings (its distance from their mean) counts `@pull` times more, and a nonland card
  the type can't play, which it hasn't rated, loses `@off` points. (Drafts for one deck of a cube,
  250 pods: a pull of 3, 6 and 12 won 57.7%, 59.2% and 57.6%, the description's steering 42.3%.)
  """
  def rate(values, none, _cards) when none in [nil, []], do: values

  def rate(values, ratings, cards) do
    ratings = for {own, p} <- ratings, do: {own, p, mean(own)}

    Enum.reduce(cards, values, fn %{name: name} = card, acc ->
      shared = Map.get(values, name, 0.0)

      Map.put(
        acc,
        name,
        Enum.reduce(ratings, shared, fn {own, p, mean}, r ->
          case own do
            %{^name => rating} ->
              if land?(card),
                do: r + p * (rating - mean),
                else: r + p * (rating - shared + @pull * (rating - mean))

            _ ->
              if land?(card), do: r, else: r - p * @off
          end
        end)
      )
    end)
  end

  defp mean(own) when own == %{}, do: 0.0
  defp mean(own), do: Enum.sum(Map.values(own)) / map_size(own)

  defp land?(%Card{} = card), do: Card.land?(card)
  defp land?(_), do: false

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
            parent: Map.get(e.meta, :parent),
            own: Doppelgang.DeckLoop.own(e),
            practice: Map.get(e.meta, :practice)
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
  # against its current champion) and `last_cycle` (its last turn) and `turns` (how many it has had).

  @doc "What of an entry's meta outlives a fresh copy of the shared champion."
  def carried(nil), do: %{}
  def carried(%{meta: meta}), do: Map.take(meta, [:attempt, :last_cycle, :turns])

  @doc "`meta` with its turn in `cycle` noted."
  def turn(meta, cycle),
    do: meta |> Map.put(:last_cycle, cycle) |> Map.update(:turns, 1, &(&1 + 1))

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
        Path.wildcard(
          Path.join(
            folder,
            "decks/*/{params,value,pick,student,deck_value,card_value,hand_value}.etf"
          )
        ) ++
        Path.wildcard(Path.join(folder, "router.etf"))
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
    if File.exists?(file), do: Doppelgang.Net.read!(file)
  end

  defp write(file, term) do
    Doppelgang.Net.write(file, term)
  end
end
