defmodule Doppelgang.DeckSet do
  @moduledoc """
  Every deck type of an environment has every network as its own (`Doppelgang.DeckNets`), whatever
  the environment:

    * `:draft`: a pick network, card values and when to take what (`Doppelgang.PickTiming`),
    * `:build`: a deck value network, card values and a student that picks the cards of the deck,
    * `:play`: a play value network, an opening-hand network and card values (`Doppelgang.Worth`).

  `complete/4` gives a new type copies of the networks of the type most like it (`relative/3`), and only where
  there is none the stage's shared ones, which are there to get it started: from then on the type's copy changes by itself (the per-deck loops,
  `Doppelgang.DeckDraftLoop`, `Doppelgang.DeckBuildLoop` and `Doppelgang.DeckPlayLoop`), and
  nothing overwrites it. The training cycle (`Doppelgang.TrainCycle`) calls it in every draft,
  build and play turn, so a new environment has the whole set after its first cycle, and a type
  the identify stage finds later has it from its next turn on.

  Where a stage has no shared network yet, the general one for any cards is the copy: card values
  (`Doppelgang.CardModel.saved/1`), picks, deck value, play value and opening hands read what
  cards do, never their names.
  """

  alias Doppelgang.Agents.Student
  alias Doppelgang.{Builder, BuildStudent, Card, CardModel, Cube, DeckModel, DeckNets, Drafter}
  alias Doppelgang.{Environment, HandModel, PickModel, PickTiming, TypeTable, Value}

  @networks %{
    draft: [:pick, :card_value, :timing],
    build: [:deck_value, :card_value, :student],
    play: [:value, :hand_value, :card_value]
  }

  @doc "The networks a type has in `stage`."
  def networks(stage), do: Map.fetch!(@networks, stage)

  @doc "The general opening-hand network, for an environment without its own."
  def hand_model, do: Path.join(:code.priv_dir(:doppelgang), "hand_model.etf")

  @doc """
  Fills the sets of the types in the champion folder `dir` of `stage` in environment `env`: a type
  of the index, or of `:ids`, without an entry gets one, and every entry the networks it
  lacks, the colours of its deck, and today's shape for the networks it has (`Doppelgang.Widen`).
  Returns `%{id => [what was added or widened]}` of the types that lacked something; `%{}` when `dir` has no champion or no deck types yet.
  """
  def complete(env, stage, dir, opts \\ []) do
    base = DeckNets.dir(dir)

    if File.exists?(Path.join(dir, "params.etf")) and DeckNets.load(dir) != nil do
      if stage == :play, do: give_hands(dir)
      shared = shared(env, stage, dir)
      index = DeckNets.get(DeckNets.load(dir))
      ids = Enum.uniq(Map.values(index.ids) ++ ids(dir) ++ Keyword.get(opts, :ids, []))

      widen_shared(env, stage, dir)

      for id <- ids,
          added = add(env, stage, base, id, index, shared) ++ widen(env, base, id),
          added != [] do
        {id, Enum.uniq(added)}
      end
      |> Map.new()
    else
      %{}
    end
  end

  # Today's shape of a network, saying what it said: whatever one environment's networks read, all do.
  # The position network carries the networks that rank options.
  defp wide(env, :value, net),
    do:
      net
      |> Value.widen(to_string(env))
      |> Map.update(:student, Student.widen(%{}), &Student.widen/1)

  defp wide(_env, :deck_value, net), do: DeckModel.widen(net)
  defp wide(_env, :hand_value, net), do: HandModel.widen(net)
  defp wide(_env, :student, net), do: BuildStudent.widen(net)
  defp wide(_env, :card_value, net), do: CardModel.widen(net)
  defp wide(_env, _key, net), do: net

  @doc """
  The networks of a type kept apart from its folders (`parts`, by stage) in today's shape, saying what they said: they
  may be from before an input was added.
  """
  def today(env, parts) do
    Map.new(parts, fn {stage, nets} ->
      {stage,
       Map.new(nets, fn
         {key, nil} -> {key, nil}
         {:timing, net} -> {:timing, PickTiming.current(net)}
         {:pick, net} -> {:pick, net |> PickModel.widen() |> PickModel.ready()}
         {key, net} -> {key, wide(env, key, net)}
       end)}
    end)
  end

  # A type's card values know which cards they are among: those of the environment its colours can play.
  defp placed(net, :card_value, env, meta) do
    colours = Map.get(meta, :colours) || []
    net = CardModel.placed(net, env, colours)
    # Lands are valued like any card, from 0 on.
    %{net | offsets: env |> lands(colours) |> Map.new(&{&1, 0.0}) |> Map.merge(net.offsets)}
  end

  defp placed(net, _key, _env, _meta), do: net

  defp widen(env, base, id) do
    entry = DeckNets.entry(base, id)

    changed =
      for key <- [:value, :deck_value, :card_value, :hand_value, :student],
          net = entry[key],
          now = env |> wide(key, net) |> placed(key, env, entry.meta),
          now != net,
          into: %{},
          do: {key, now}

    if changed != %{},
      do: DeckNets.put_entry(base, id, entry |> Map.take([:params, :value]) |> Map.merge(changed))

    Map.keys(changed)
  end

  # The stage's shared network, which types found later start from.
  defp widen_shared(env, stage, dir) do
    file = Path.join(dir, "value.etf")

    if File.exists?(file) do
      {key, module} = if stage == :play, do: {:value, Value}, else: {:deck_value, DeckModel}
      net = module.load(file)
      now = wide(env, key, net)
      if now != net, do: module.save(now, file)
    end

    hands = Path.join(dir, "hand_value.etf")

    if stage == :play and File.exists?(hands) do
      net = HandModel.load(hands)
      now = wide(env, :hand_value, net)
      if now != net, do: HandModel.save(now, hands)
    end
  end

  @pairs for {a, i} <- Enum.with_index([:W, :U, :B, :R, :G]),
             b <- Enum.drop([:W, :U, :B, :R, :G], i + 1),
             do: [a, b]

  @doc """
  One deck for each pair of colours, which is what most drafts end in. The identify stage finds a
  new environment's types in few drafts of untrained bots: some pairs come up several times,
  others never, and most of its types were hardly ever drafted. Of several types of a pair the
  one that has learned most stays, then the most drafted; the others, and those of one colour,
  keep their networks but no deck is sent to them by its colours (`colours: []`). A pair without a
  type gets one (`"wg_pair"`) with copies of the shared networks. Types of three colours or more stay.
  So do decks found later that differ from the one of their colours and hold their own beside it (`meta.stays`,
  `Doppelgang.DeckHunt`): a pair has one deck to begin with, not for ever.

  Whatever changed, the index then knows the types there are (`Doppelgang.TypeTable`): the router chooses among those.

  `dirs` are the champion folders by stage. Returns `%{added: ids, aside: ids}`, both `[]` when
  every pair had its one deck already.
  """
  def pairs(env, dirs) do
    base = DeckNets.dir(dirs.play)
    index = DeckNets.get(DeckNets.load(dirs.play))
    shares = Map.new(Enum.with_index(index.table.prior), fn {p, i} -> {index.ids[i], p} end)
    types = for id <- ids(dirs.play), m = DeckNets.meta(base, id), do: {id, m[:colours] || [], m}

    {staying, types} = Enum.split_with(types, fn {_, _, m} -> m[:stays] == true end)
    held = for {_, colours, _} <- staying, uniq: true, do: Enum.sort(colours)

    {kept, spare} =
      types
      |> Enum.filter(fn {_, colours, _} -> length(colours) == 2 end)
      |> Enum.sort_by(fn {id, _, m} -> {-Map.get(m, :gen, 0), -Map.get(shares, id, 0.0), id} end)
      |> Enum.group_by(&Enum.sort(elem(&1, 1)), &elem(&1, 0))
      |> Enum.map_reduce([], fn {colours, [_ | others]}, acc -> {colours, others ++ acc} end)

    aside = Enum.sort(spare ++ for({id, [_], _} <- types, do: id))
    added = for pair <- @pairs, Enum.sort(pair) not in (kept ++ held), do: pair_id(pair)

    for {stage, dir} <- dirs do
      for id <- aside, do: DeckNets.update_meta(DeckNets.dir(dir), id, &Map.put(&1, :colours, []))
      if added != [], do: complete(env, stage, dir, ids: added)
    end

    if not TypeTable.current?(dirs), do: TypeTable.refresh(env, dirs)
    %{added: added, aside: aside}
  end

  @doc "No deck is sent to the types `ids` by its colours any more, at any stage (`dirs`); their networks are kept."
  def set_aside(env, dirs, ids) do
    for {_, dir} <- dirs, id <- ids do
      DeckNets.update_meta(DeckNets.dir(dir), id, fn meta ->
        meta |> Map.merge(%{was: meta[:colours], colours: []}) |> Map.delete(:stays)
      end)
    end

    if ids != [], do: TypeTable.refresh(env, dirs)
    :ok
  end

  defp pair_id(pair), do: (pair |> Enum.join() |> String.downcase()) <> "_pair"

  @doc "The ids of the types with an entry in champion folder `dir`."
  def ids(dir) do
    base = DeckNets.dir(dir)

    case File.ls(base) do
      {:ok, names} ->
        for n <- Enum.sort(names), File.exists?(Path.join([base, n, "params.etf"])), do: n

      _ ->
        []
    end
  end

  @doc """
  What each type in champion folder `dir` of `stage` has: `[%{id:, missing: [network], own:
  [network], copies: [network]}]`, `own` those that are no longer the stage's shared network.
  """
  def report(env, stage, dir) do
    base = DeckNets.dir(dir)
    shared = shared(env, stage, dir)

    for id <- ids(dir) do
      entry = DeckNets.entry(base, id)
      missing = Enum.filter(networks(stage), &(entry[&1] == nil))

      {copies, own} =
        Enum.split_with(networks(stage) -- missing, fn key ->
          same?(entry[key], copy(env, key, shared, colours(entry.meta, id)))
        end)

      %{id: id, missing: missing, own: own, copies: copies}
    end
  end

  @doc """
  The card values of the types in champion folder `dir`, learned with another list of cards, made those of `env`'s
  cards: what was learned of the ones both lists have stays, the others start as in a new type.
  """
  def replace_cards(env, dir) do
    base = DeckNets.dir(dir)

    for id <- ids(dir), entry = DeckNets.entry(base, id), entry[:card_value] != nil do
      net = copy(env, :card_value, nil, colours(entry.meta, id), entry)
      net = CardModel.placed(net, env, colours(entry.meta, id))

      DeckNets.put_entry(
        base,
        id,
        entry |> Map.take([:params, :value]) |> Map.put(:card_value, net)
      )

      # Its earlier versions knew the other list's cards.
      File.rm(Path.join([base, id, "versions.etf"]))
    end

    :ok
  end

  @doc """
  The card values the build stage learned for each type, given to another stage's entry of the type: a type drafts
  by what cards are worth in the decks it builds, and plays by it too.
  """
  def share_cards(build_dir, draft_dir) do
    {from, to} = {DeckNets.dir(build_dir), DeckNets.dir(draft_dir)}

    for id <- ids(build_dir),
        file = Path.join([from, id, "card_value.etf"]),
        target = Path.join([to, id, "card_value.etf"]),
        File.exists?(file) and File.dir?(Path.dirname(target)),
        not File.exists?(target) or File.read!(file) != File.read!(target) do
      # What the type thought of its cards until now stays as an earlier version, if it had learned anything.
      if (DeckNets.meta(to, id)[:gen] || 0) > 0 and DeckNets.entry(to, id)[:timing] != nil,
        do: DeckNets.remember(to, id, DeckNets.entry(to, id))

      File.cp!(file, target)
      id
    end
    |> tap(fn changed -> if changed != [], do: DeckNets.invalidate(to) end)
  end

  @doc """
  The card values type of `colours` starts with: the environment's, with a correction of its own
  (none yet) for each spell a deck of these colours can play. The others are left unrated: a
  type doesn't draft them (`Doppelgang.DeckNets.rate/3`).
  """
  def cards(env, colours) do
    model =
      (CardModel.saved(to_string(env)) || CardModel.load())
      |> CardModel.widen()
      |> CardModel.placed(env, colours)

    was = Map.get(model, :offsets, %{})

    spells =
      for c <- env |> Environment.source() |> Environment.cards(),
          not Cube.land?(c),
          colours == [] or Card.colours(c) -- colours == [],
          do: c.name

    Map.put(model, :offsets, Map.new(spells ++ lands(env, colours), &{&1, Map.get(was, &1, 0.0)}))
  end

  # The lands beyond the basics that a deck of `colours` may play: those that make one of its colours, or none at all.
  defp lands(env, colours) do
    for c <- env |> Environment.source() |> Environment.cards(),
        Cube.land?(c),
        :basic not in c.supertypes,
        makes = Card.land_colours(c),
        colours == [] or makes == [] or makes -- colours != makes,
        uniq: true,
        do: c.name
  end

  defp add(env, stage, base, id, index, shared) do
    entry = DeckNets.entry(base, id)
    colours = colours((entry && entry.meta) || %{}, id, Map.get(index, :colours, %{}))
    relative = if entry == nil, do: relative(index, id, colours)
    kin = relative && index.entries[relative]

    if entry == nil do
      label = Map.get(index.labels, id, id)

      DeckNets.put_entry(base, id, %{
        params: if(kin, do: kin.params, else: shared.params),
        value: nil,
        meta: %{gen: 0, promotions: [], parent: relative, label: label}
      })
    end

    # A type is the deck of these colours from now on, whatever the identify stage makes of it
    # later: its networks learn it. `colours: []` sends no deck here by its colours.
    if not Map.has_key?(DeckNets.meta(base, id), :colours),
      do: DeckNets.update_meta(base, id, &Map.put(&1, :colours, colours))

    missing = Enum.filter(networks(stage), &(entry == nil or entry[&1] == nil))
    DeckNets.fill(base, id, Map.new(missing, &{&1, copy(env, &1, shared, colours, kin)}))
  end

  @doc """
  The type of `index` (`DeckNets.get/1`) most like a new type `id` of `colours`, among those that have learned
  something: a controlling blue-red deck found later starts from what the aggressive one knows, not from nothing. Nearest
  in colours first (at least one shared), then in the cards the identify stage found both to play. Nil without any.
  """
  def relative(index, id, colours) do
    at = Map.new(index.ids, fn {i, id} -> {id, i} end)

    kin =
      for {other, %{meta: %{gen: gen, colours: [_ | _] = theirs}}} <- index.entries,
          other != id,
          gen > 0,
          common = length(theirs) - length(theirs -- colours),
          common > 0,
          do:
            {{common - length(theirs -- colours), alike(index.table, at[id], at[other]), other},
             other}

    if kin != [], do: kin |> Enum.max() |> elem(1)
  end

  # How far two types of the identify stage lean to the same cards.
  defp alike(_table, a, b) when a == nil or b == nil, do: 0.0

  defp alike(table, a, b) do
    pairs = for {_, lifts} <- table.lift, do: {Enum.at(lifts, a), Enum.at(lifts, b)}
    dot = fn f -> pairs |> Enum.map(f) |> Enum.sum() end
    size = :math.sqrt(dot.(fn {x, _} -> x * x end) * dot.(fn {_, y} -> y * y end))
    if size > 0, do: dot.(fn {x, y} -> x * y end) / size, else: 0.0
  end

  defp colours(meta, id, measured \\ %{})
  defp colours(%{colours: colours}, _id, _measured), do: colours

  defp colours(meta, id, measured),
    do: measured[id] || DeckNets.label_colours(Map.get(meta, :label) || id)

  # In today's size whatever it is a copy of, on the disk too.
  defp copy(env, key, shared, colours, kin \\ nil) do
    net = begun(env, key, shared, colours, kin)
    today(env, %{any: %{key => net}}).any[key]
  end

  # What a relative has learned of the cards both can play; the others as the environment has them.
  defp begun(env, :card_value, _shared, colours, %{card_value: %{offsets: learned} = theirs}) do
    own = cards(env, colours)
    known = Map.take(learned, Map.keys(own.offsets))
    %{theirs | offsets: Map.merge(own.offsets, known)}
  end

  defp begun(env, :card_value, _shared, colours, _kin), do: cards(env, colours)
  defp begun(_env, key, shared, _colours, kin), do: (kin && kin[key]) || Map.get(shared, key)

  defp shared(env, :draft, dir) do
    d = Drafter.load(dir, decks: false)
    %{params: d.params, pick: d.net || general_pick(env), timing: PickTiming.raw()}
  end

  defp shared(_env, :build, dir) do
    b = Builder.load(dir, [], decks: false)

    %{
      params: b.params,
      deck_value: b.value || DeckModel.load(),
      student: b.student || BuildStudent.raw()
    }
  end

  defp shared(_env, :play, dir) do
    params = dir |> Path.join("params.etf") |> File.read!() |> :erlang.binary_to_term()
    hands = Enum.find([Path.join(dir, "hand_value.etf"), hand_model()], &File.exists?/1)

    %{
      params: params,
      value: Value.load(Path.join(dir, "value.etf")),
      hand_value: HandModel.load(hands)
    }
  end

  defp general_pick(env) do
    file = Path.join(:code.priv_dir(:doppelgang), "pick_model.etf")
    cards = env |> Environment.source() |> Environment.cards()
    if File.exists?(file), do: file |> PickModel.load() |> PickModel.with_cards(cards)
  end

  @doc """
  The sets of `env` as text, a line per type and stage that lacks a network, then what the types
  have; `dirs` is `%{stage => champion folder}` (by default the table's). `{complete?, text}`.
  """
  def describe(env, dirs \\ nil) do
    dirs =
      dirs ||
        %{
          draft: Doppelgang.TrainEnv.dir(env, :draft),
          build: Doppelgang.TrainEnv.dir(env, :build),
          play: Doppelgang.Champion.dir(env)
        }

    parts =
      for stage <- [:draft, :build, :play] do
        dir = dirs[stage]

        if File.exists?(Path.join(dir, "params.etf")) and ids(dir) != [] do
          rows = report(env, stage, dir)
          lacking = Enum.filter(rows, &(&1.missing != []))

          kept =
            for key <- networks(stage) do
              own = Enum.count(rows, &(key in &1.own))
              "#{key} (#{own} changed from the copy it began as)"
            end

          {lacking == [],
           ["#{env} #{stage}: #{length(rows)} deck types, each with #{Enum.join(kept, ", ")}"] ++
             for(r <- lacking, do: "  #{r.id} LACKS #{Enum.join(r.missing, ", ")}")}
        else
          {false,
           ["#{env} #{stage}: no deck types yet (mix doppelgang.train #{env} --bootstrap)"]}
        end
      end

    stale =
      if Enum.any?(parts, &elem(&1, 0)) and not TypeTable.current?(dirs),
        do: ["#{env}: the index doesn't know today's deck types (mix doppelgang.reindex #{env})"],
        else: []

    lines = Enum.flat_map(parts, &elem(&1, 1)) ++ stale
    {Enum.all?(parts, &elem(&1, 0)), Enum.join(lines, "\n")}
  end

  # The shared player judges hands too (`Doppelgang.Champion.opts/3` reads the file).
  defp give_hands(dir) do
    file = Path.join(dir, "hand_value.etf")
    if not File.exists?(file) and File.exists?(hand_model()), do: File.cp!(hand_model(), file)
  end

  # Networks hold tensors, which compare by what they contain only as binaries.
  defp same?(a, b), do: plain(bare(a)) == plain(bare(b))

  # A deck judge carries its deck's card values, which are no part of the network.
  defp bare(%{kind: :deck_mlp} = net), do: Map.drop(net, [:ratings, :environment])
  defp bare(net), do: Map.delete(net, :reads)

  defp plain(%Nx.Tensor{} = t), do: {Nx.shape(t), Nx.type(t), Nx.to_binary(t)}
  defp plain(%{__struct__: _} = s), do: s
  defp plain(%{} = map), do: Map.new(map, fn {k, v} -> {k, plain(v)} end)
  defp plain(t) when is_tuple(t), do: t |> Tuple.to_list() |> Enum.map(&plain/1)
  defp plain(list) when is_list(list), do: Enum.map(list, &plain/1)
  defp plain(x), do: x
end
