defmodule Doppelgang.PlayStart do
  @moduledoc """
  The first networks of an environment that has none, of whatever says nothing of its own cards: learned from the games
  our bots played in the environments trained before it.

    * the judge of positions and the rankers of options (`Doppelgang.PlayFit.pool/3`), from the practice games those
      trainings kept: on from the network of all types of each of them, or new, whichever judges games held out best.
      What such a network read of its environment's deck types means nothing here: those inputs begin at 0 again.
    * opening hands (`Doppelgang.HandModel`) and the deck judge (`Doppelgang.DeckModel`), from their saved drafts
      (`Doppelgang.SavedDrafts`).

  Every environment with such games counts, and all of them alike. Without any the general networks in `priv` are the
  beginning, as before. What cards are worth, picks, their timing, building and the choice of a deck aren't taken over: an
  environment learns those from its own drafts.

  They are kept in `<dir>/start/`, with `about.txt`, and stand in `<dir>/play/champion/` from the first turn, so the
  stages before the first play turn play with them too.
  """

  alias Doppelgang.{Builder, Champion, DeckFit, DeckModel, DeckNets, Environment, HandModel, Net}
  alias Doppelgang.{PlayFit, SavedDrafts, TrainEnv, Value, WholeDeck, Workers}

  # Turns of an environment's kept games that are read (a turn is some 7,000 sides).
  @turns 2
  # Saved drafts read of each, and hands of any kind that are asked about.
  @drafts 400
  @asked 20_000
  # Fewer hands than this teach nothing.
  @least 1000

  @params [learn: [:target, :discard, :block, :spell], perturb: 0.15]

  @doc "Where the first networks of the training in `dir` are."
  def dir(dir), do: Path.join(dir, "start")

  @doc "The deck judge a loop in `stage_dir` (`<dir>/draft`, `<dir>/build`) begins with."
  def judge(nil), do: DeckModel.load()

  def judge(stage_dir) do
    file = stage_dir |> Path.dirname() |> dir() |> Path.join("deck_value.etf")
    if File.exists?(file), do: DeckModel.load(file), else: DeckModel.load()
  end

  @doc "The options with which `Doppelgang.PlayLoop` begins from the first networks in `dir`: none if there are none."
  def play_options(dir) do
    file = Path.join(dir(dir), "value.etf")
    if File.exists?(file), do: [initial_model: file], else: []
  end

  @doc """
  Makes the first networks of `env`, trained in `dir`, unless it has begun or has a champion already. Options: `:root`
  (`data`: where the other trainings and the saved drafts are), `:workers`, `:say`, `:drafts`. Returns the
  environments they are from.
  """
  def prepare(env, dir, opts \\ []) do
    champion = Path.join([dir, "play", "champion"])
    root = Keyword.get(opts, :root, "data")

    begun? =
      File.exists?(Path.join(champion, "params.etf")) or
        File.exists?(Path.join([dir, "play", "state.etf"])) or Champion.exists?(env)

    sources = if begun?, do: [], else: sources(env, root)
    if sources != [], do: make(sources, dir, champion, root, opts)
    sources
  end

  @doc "The environments beside `env` whose training kept games that today's networks can read."
  def sources(env, root \\ "data") do
    for other <- Environment.all(),
        other != env,
        Champion.exists?(other),
        Enum.any?(kept(other, root), &(turn(&1, other).packs != [])),
        do: other
  end

  defp make(sources, dir, champion, root, opts) do
    say = Keyword.get(opts, :say, &IO.puts/1)
    workers = Keyword.get(opts, :workers, Workers.default())
    say.("first networks from the games of #{Enum.join(sources, ", ")}")
    start = dir(dir)
    File.mkdir_p!(start)

    note = fn text ->
      say.("  " <> text)
      File.write!(Path.join(start, "about.txt"), text <> "\n", [:append])
    end

    note.("from #{Enum.join(sources, ", ")}, #{DateTime.utc_now() |> DateTime.truncate(:second)}")
    {value, said} = value(sources, root, workers)
    note.("positions and options: #{said}")
    Value.save(value, Path.join(start, "value.etf"))
    :erlang.garbage_collect()

    games = Enum.flat_map(sources, &games(&1, root, Keyword.get(opts, :drafts, @drafts)))

    with {hands, said} <- hands(games, sources, workers) do
      note.("opening hands: #{said}")
      HandModel.save(hands, Path.join(start, "hand_value.etf"))
    end

    {judge, said} = deck_value(games, sources)
    note.("deck judge: #{said}")
    DeckModel.save(judge, Path.join(start, "deck_value.etf"))

    File.mkdir_p!(champion)

    for file <- ["value.etf", "hand_value.etf"],
        File.exists?(Path.join(start, file)),
        do: File.cp!(Path.join(start, file), Path.join(champion, file))

    # (Last: with it the folder is a champion.)
    File.write!(Path.join(champion, "params.etf"), :erlang.term_to_binary(@params))
  end

  ## Positions and options

  defp value(sources, root, workers) do
    starts = for e <- sources, do: {to_string(e), general(e)}

    turns =
      sources
      |> Enum.map(fn e -> e |> kept(root) |> Enum.take(@turns) |> Enum.map(&{e, turn(&1, e)}) end)
      |> by_age()

    {net, note} = PlayFit.pool(starts, turns, workers)
    {net || elem(hd(starts), 1), note}
  end

  # The newest turns of all environments, then those before.
  defp by_age(lists) do
    for age <- 0..(@turns - 1), do: for(l <- lists, t = Enum.at(l, age), into: %{}, do: t)
  end

  # The network of all types of `env`, reading only what every environment has.
  defp general(env) do
    net = DeckNets.position(Path.join(Champion.dir(env), "value.etf"))
    names = length(Value.names())
    k = Net.width(net)
    cut = fn b -> binary_part(b, 0, 4 * names) end
    net = Net.pack(net)

    rows =
      for i <- 0..(Net.units(net) - 1), into: <<>>, do: binary_part(net.w1, 4 * k * i, 4 * names)

    net
    |> Map.drop([:archetype, :picks])
    |> Map.merge(%{mean: cut.(net.mean), sd: cut.(net.sd), w1: rows, names: Value.names()})
  end

  # The files of the games a training kept, the newest turn first.
  defp kept(env, root) do
    [root, "train", to_string(env), "improve", "play", "*.etf"]
    |> Path.join()
    |> Path.wildcard()
    |> Enum.sort_by(&(&1 |> Path.basename(".etf") |> String.to_integer()), :desc)
  end

  # One turn's games of all types together, the inputs about the environment's deck types left out; none if they were
  # recorded with other inputs than today's.
  defp turn(file, env) do
    names = length(Value.names())
    width = names + Value.Archetype.size(to_string(env))
    kept = file |> File.read!() |> :erlang.binary_to_term() |> Map.values()

    %{
      packs:
        for(
          %{packs: packs} <- kept,
          {pod, p} <- packs,
          p.n > 0,
          Value.width(p) == width,
          do: {pod, first(p, names)}
        ),
      labels: for(%{labels: labels} <- kept, l <- labels, do: l)
    }
  end

  defp first(pack, count) do
    pack = Value.halved(pack)
    row = div(byte_size(pack.x), pack.n)
    x = for i <- 0..(pack.n - 1), into: <<>>, do: binary_part(pack.x, i * row, 2 * count)
    %{pack | x: x}
  end

  ## Hands and decks

  # The games of an environment's newest saved drafts, each type named with its environment.
  defp games(env, root, count) do
    SavedDrafts.recent(Path.join(root, "saved_drafts"), env, count, fn pod ->
      for g <- pod.games, g.won in [0, 1] do
        %{
          ids: Enum.map(g.ids, &{env, &1}),
          decks: g.decks,
          won: g.won,
          pod: pod.seed,
          hands: for({_, x, won} <- g.hands, do: {Net.floats(x), won})
        }
      end
    end)
  end

  # What hands did, and beside it what the environments' own networks say of any hand: bots keep only those they think
  # good, and a network that never saw another would judge the bad by the good.
  defp hands(games, sources, workers) do
    known = for g <- games, {x, won} <- g.hands, do: {WholeDeck.held?(g.pod), {Net.list(x), won}}

    if length(known) >= @least do
      nets = Map.new(sources, &{&1, Champion.opts(&1)[:deck_nets] |> DeckNets.get()})
      asked = asked(games, nets, workers)
      pick = fn rows, held? -> for {^held?, row} <- rows, do: row end
      {held, train} = {pick.(known ++ asked, true), pick.(known ++ asked, false)}
      net = HandModel.fit(train, held)
      general = Doppelgang.DeckSet.hand_model() |> HandModel.load() |> HandModel.widen()
      [was, now] = for n <- [general, net], do: HandModel.log_loss(n, pick.(known, true))

      {net,
       "#{length(known)} played, #{length(asked)} asked about, general #{r3(was)}, now #{r3(now)}"}
    end
  end

  defp asked(games, nets, workers) do
    sides =
      for g <- games,
          p <- [0, 1],
          {env, id} = Enum.at(g.ids, p),
          nets[env].entries[id][:hand_value],
          do: {g, p}

    key = {__MODULE__, :nets}
    :persistent_term.put(key, nets)

    rows =
      sides
      |> Enum.take_every(max(div(length(sides), @asked), 1))
      |> Enum.with_index()
      |> Workers.map(workers, fn {{g, p}, i} ->
        nets = :persistent_term.get(key)
        entry = fn p -> with {env, id} <- Enum.at(g.ids, p), do: nets[env].entries[id] || %{} end
        {env, _} = Enum.at(g.ids, p)
        deck = Enum.at(g.decks, p)
        :rand.seed(:exsss, {i, p, 3})

        hand =
          HandModel.deck(deck,
            ratings: entry.(p)[:ratings],
            against: Enum.at(g.decks, 1 - p),
            against_ratings: entry.(1 - p)[:ratings],
            environment: to_string(env)
          )

        x =
          HandModel.features(
            hand,
            Enum.take_random(deck, Enum.random([7, 7, 7, 6, 5])),
            rem(i, 2) == 0
          )

        {WholeDeck.held?(g.pod), {x, HandModel.value(entry.(p).hand_value, x)}}
      end)

    :persistent_term.erase(key)
    rows
  end

  # The general judge, on by all the games, each deck read by the card values of its own type.
  defp deck_value(games, sources) do
    judges =
      for env <- sources,
          {id, %{deck_value: %{} = judge}} <-
            env
            |> TrainEnv.dir(:build)
            |> Builder.load()
            |> Map.get(:deck_nets)
            |> DeckNets.get()
            |> Map.get(:entries),
          into: %{},
          do: {{env, id}, judge}

    DeckFit.rejudge(:general, Map.put(judges, :general, DeckModel.widen(DeckModel.load())), games)
  end

  defp r3(x), do: Float.round(x * 1.0, 3)
end
