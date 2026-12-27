defmodule Doppelgang.QuickGames do
  @moduledoc """
  Games to see many cards in: both sides play by the rules alone, without networks or looking ahead, which takes some
  thirtieth of the time a proper game does. The decks are really drafted ones, a few of their cards in each game
  changed for other cards of their colours and about their cost, any of them equally likely: so the card that is opened
  once in three drafts is seen as often as the common one.

  They only say what single cards did when they were seen (`Doppelgang.SeenFit.quick/1`), and how far that holds in proper
  games is found from those (`Doppelgang.SeenFit.fit/4`, `:quick`). Nothing else learns from them: decks like these
  aren't drafted, and nobody should play like this.
  """

  alias Doppelgang.{Card, CrashLog, DeckSearch, Game, GameGuard, State}
  alias Doppelgang.Agents.Rules

  # Cards changed in a deck for a game.
  @changed 6
  # Games saved together: a stopped run goes on after the last of them.
  @lot 1000
  @timeout 60_000

  @doc """
  `count` games in environment `env` between `decks` (`[{type id, card names}]`), of the form `Doppelgang.SeenFit.quick/1`
  reads. Options: `:workers` (1), `:seed` (0), and `:dir`, where every #{@lot} are kept and what is there isn't played
  again.
  """
  def play(env, decks, count, opts \\ []) do
    seed = Keyword.get(opts, :seed, 0)
    dir = opts[:dir]
    if dir, do: File.mkdir_p!(dir)

    1..count//1
    |> Enum.chunk_every(@lot)
    |> Enum.flat_map(fn [first | _] = lot ->
      file = dir && Path.join(dir, "#{seed + first}.etf")

      case file && read(file, length(lot)) do
        games when is_list(games) ->
          games

        _ ->
          games = lot(env, decks, Enum.map(lot, &(seed + &1)), Keyword.get(opts, :workers, 1))
          if file, do: write(file, %{count: length(lot), games: games})
          games
      end
    end)
  end

  @doc "The games kept in `dir` (`play/4`)."
  def saved(dir) do
    for file <- dir |> Path.join("*.etf") |> Path.wildcard() |> Enum.sort(),
        %{games: games} <- [file |> File.read!() |> :erlang.binary_to_term()],
        game <- games,
        do: game
  end

  defp read(file, count) do
    with {:ok, data} <- File.read(file),
         %{count: ^count, games: games} <- :erlang.binary_to_term(data),
         do: games,
         else: (_ -> nil)
  end

  defp write(file, term) do
    File.write!(file <> ".tmp", :erlang.term_to_binary(term, [:compressed]))
    File.rename!(file <> ".tmp", file)
  end

  defp lot(env, decks, seeds, workers) do
    key = {__MODULE__, env}
    decks = for {id, names} <- decks, do: {id, names, near(env, names)}
    :persistent_term.put(key, List.to_tuple(decks))

    seeds
    |> Task.async_stream(&one(:persistent_term.get(key), &1),
      max_concurrency: workers,
      timeout: :infinity,
      ordered: false
    )
    |> Enum.flat_map(fn {:ok, game} -> List.wrap(game) end)
    |> Enum.sort_by(& &1.seed)
  after
    :persistent_term.erase({__MODULE__, env})
  end

  # For each spell of a deck the cards that could take its place.
  defp near(env, names) do
    cards = for n <- Enum.uniq(names), c = Card.get(n), not Card.land?(c), do: c
    all = spells(env, colours(names))

    Map.new(cards, fn c ->
      cost = min(Card.mana_value(c), 7)
      {c.name, for({name, other} <- all, abs(other - cost) <= 1, do: name)}
    end)
  end

  defp spells(env, colours) do
    key = {__MODULE__, :spells, env, colours}

    with nil <- Process.get(key) do
      {spells, _} = DeckSearch.cards(env, colours)
      spells = Enum.map(spells, &{&1.name, min(Card.mana_value(&1), 7)})
      Process.put(key, spells)
      spells
    end
  end

  # The deck's two main colours: a splash is no reason to be given more of it.
  defp colours(names) do
    for(n <- names, c = Card.get(n), not Card.land?(c), colour <- Card.colours(c), do: colour)
    |> Enum.frequencies()
    |> Enum.sort_by(fn {colour, n} -> {-n, colour} end)
    |> Enum.take(2)
    |> Enum.map(&elem(&1, 0))
    |> Enum.sort()
  end

  defp one(decks, seed) do
    rng = :rand.seed_s(:exsss, {seed, 7, 99})
    {{id_a, a, near_a}, rng} = draw(decks, rng)
    {{id_b, b, near_b}, rng} = draw(decks, rng)
    {a, rng} = change(a, near_a, rng)
    {b, _} = change(b, near_b, rng)
    context = %{where: :quick_games, deck_a: a, deck_b: b, seed: seed}

    case GameGuard.run(fn -> game(a, b, seed) end, timeout: @timeout, context: context) do
      {:ok, %{} = game} ->
        Map.merge(game, %{ids: [id_a, id_b], decks: [a, b], seed: seed})

      {:ok, {:crash, e, stack}} ->
        CrashLog.record(:crash, e, stack, context)
        nil

      other ->
        CrashLog.record(
          if(other in [:timeout, :memory], do: other, else: :crash),
          nil,
          [],
          context
        )

        nil
    end
  end

  defp draw(decks, rng) do
    {i, rng} = :rand.uniform_s(tuple_size(decks), rng)
    {elem(decks, i - 1), rng}
  end

  @doc "`names` with #{@changed} of its spells changed for others `near` them (`%{name => names}`): `{names, rng}`."
  def change(names, near, rng) do
    {keyed, rng} =
      names
      |> Enum.with_index()
      |> Enum.filter(fn {n, _} -> Map.get(near, n, []) != [] end)
      |> Enum.map_reduce(rng, fn {_, i}, rng ->
        {x, rng} = :rand.uniform_s(rng)
        {{x, i}, rng}
      end)

    places = keyed |> Enum.sort() |> Enum.take(@changed) |> MapSet.new(&elem(&1, 1))

    names
    |> Enum.with_index()
    |> Enum.map_reduce(rng, fn {name, i}, rng ->
      if i in places do
        {k, rng} = :rand.uniform_s(length(near[name]), rng)
        {Enum.at(near[name], k - 1), rng}
      else
        {name, rng}
      end
    end)
  end

  defp game(a, b, seed) do
    seat = fn p, deck, other ->
      {Rules,
       Rules.init(p, deck: deck, opponent_deck: other, consider: false, play_or_draw: :play)}
    end

    state =
      Doppelgang.new([a, b], seed: seed)
      |> Game.run(%{0 => seat.(0, a, b), 1 => seat.(1, b, a)}, max_decisions: 10_000)
      |> Map.fetch!(:state)

    seen = fn deck, p ->
      left = for o <- State.player(state, p).library, do: o.card.name
      %{seen: Enum.frequencies(deck -- left)}
    end

    result = Doppelgang.result(state)
    %{won: result && result.winner, shown: %{0 => seen.(a, 0), 1 => seen.(b, 1)}}
  rescue
    e -> {:crash, e, __STACKTRACE__}
  end
end
