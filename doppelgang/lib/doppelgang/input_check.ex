defmodule Doppelgang.InputCheck do
  @moduledoc """
  Whether the networks that choose can see what a choice is about: practice games with an environment's cards in which every kind of
  decision is looked at for options that lead to different results and have the same inputs
  (`Doppelgang.Agents.Student.features/3`, and its objects, `Doppelgang.Objects`). No network, however large and however long it learns, can tell such options apart.

  Two things are looked for:

    * *alike*: legal options of one decision with identical inputs. Each is taken from the same position with the same random numbers
      and played on by the rules until the stack is empty (an attack or blocks: until combat is over), and what the player
      can see then is compared. Different results are gaps; where they are the same but for the names of cards of equal size and cost,
      they are counted apart (`names`).
    * *unseen*: what stands on the permanent that asks for the choice or on the one an option names (counters, level, tapped, damage,
      just come) that could be different without any input of any option changing.

  It tells of no gap in what the inputs say of two *different* options: they can differ in something that doesn't matter.
  What the inputs read at all, field by field and term by term, is `Doppelgang.InputAudit`'s to find out. `run/2` never raises because of a card: a game or a decision that goes wrong is counted and named (`failed`).
  """

  alias Doppelgang.{
    Card,
    Characteristics,
    Deckbuilder,
    Draft,
    Environment,
    Game,
    GameGuard,
    Objects,
    Steps
  }

  alias Doppelgang.Agents.{Chooser, Learn, Option, Rules, Student}

  # Decisions of a kind looked at in a game, options of one, and those of them taken to compare results.
  @each 15
  @options 24
  @compared 6
  @plans 24
  # Every so many choices of the games one is made by lot, for positions the rules don't get into.
  @astray 8
  # Seconds after which a game is not looked at any further.
  @game_seconds 60
  # Opening choices and the like: made before there is a game.
  @not_asked [:mulligan, :bottom, :play_or_draw]

  @doc """
  Plays `games:` (default 24) games of `env`, `workers:` (2) at a time, starting none after `minutes:` (10), and returns
  `%{games:, kinds: [...], unseen: [...], failed: [...]}`, the worst kinds first. `seed:` chooses drafts and games.
  """
  def run(env, opts \\ []) do
    games = Keyword.get(opts, :games, 24)
    until = now() + round(Keyword.get(opts, :minutes, 10) * 60_000)
    seed = Keyword.get(opts, :seed, 1)
    source = Environment.source(env)
    values = Environment.values(env, Environment.cards(source))

    found =
      0..max(games - 1, 0)
      |> Enum.chunk_every(4)
      |> Task.async_stream(&of_draft(&1, {source, values, seed}, until),
        max_concurrency: Keyword.get(opts, :workers, 2),
        timeout: :infinity,
        ordered: false
      )
      |> Enum.flat_map(fn {:ok, found} -> found end)

    summary(found)
  end

  # Four games of the decks of one draft.
  defp of_draft(numbers, {source, values, seed}, until) do
    decks =
      if now() < until do
        GameGuard.run(fn ->
          source
          |> Draft.run(seed: 810_000 + 1000 * seed + hd(numbers), values: values)
          |> Enum.map(&(&1.picks |> Deckbuilder.build(values) |> Deckbuilder.decklist()))
        end)
      end

    case decks do
      nil ->
        []

      {:ok, decks} ->
        for {pair, n} <- Enum.zip(Enum.chunk_every(decks, 2), numbers), now() < until do
          left = min(until - now(), @game_seconds * 1000)

          case GameGuard.run(fn -> game(pair, 1000 * seed + n, now() + left) end,
                 timeout: left + 60_000
               ) do
            {:ok, found} -> found
            other -> [{:failed, "a game", inspect(other) |> String.slice(0, 300)}]
          end
          |> then(&[:game | &1])
        end
        |> Enum.concat()

      other ->
        [{:failed, "a draft", inspect(other) |> String.slice(0, 300)}]
    end
  end

  @doc "What is found in one game between two decks (lists of names), looked at until `until` (monotonic milliseconds)."
  def game([a, b], seed, until) do
    configs = %{
      0 => Rules.init(0, deck: a, opponent_deck: b, consider: false),
      1 => Rules.init(1, deck: b, opponent_deck: a, consider: false)
    }

    play(Doppelgang.new([a, b], seed: seed), configs, %{}, [], until, 0)
  end

  defp play(s, configs, seen, found, until, n) do
    decision = Doppelgang.decision(s)

    if decision == nil or n > 20_000 or now() > until do
      found
    else
      {found, seen} =
        if looked_at?(decision, seen),
          do: {look(s, decision) ++ found, Map.update(seen, decision.kind, 1, &(&1 + 1))},
          else: {found, seen}

      case step(s, decision, configs, n) do
        {:ok, s, configs} ->
          play(s, configs, seen, found, until, n + 1)

        {:failed, why} ->
          [{:failed, "playing on: #{decision.kind}", why} | found]
      end
    end
  end

  # (A combat is looked at where it begins.)
  defp looked_at?(%{kind: :attack, context: %{declared: [_ | _]}}, _seen), do: false
  defp looked_at?(%{kind: :block, context: %{blocks: [_ | _]}}, _seen), do: false

  defp looked_at?(%{kind: kind, options: options}, seen),
    do: kind not in @not_asked and match?([_, _ | _], options) and Map.get(seen, kind, 0) < @each

  defp step(s, decision, configs, n) do
    config = configs[decision.player]

    {choice, config} =
      if rem(:erlang.phash2({s.next_id, n}), @astray) == 0 and decision.kind not in @not_asked,
        do:
          {Enum.at(decision.options, rem(:erlang.phash2({n, s.turn}), length(decision.options))),
           config},
        else: Rules.choose(Doppelgang.view(s, decision.player), decision, config)

    case Doppelgang.act(s, choice) do
      {:ok, s} -> {:ok, s, Map.put(configs, decision.player, config)}
      {:error, why} -> {:failed, inspect(why)}
    end
  rescue
    e -> {:failed, Exception.message(e) |> String.slice(0, 300)}
  end

  @doc "What is found in the decision `state` waits at: a list of `{:decision, ...}`, `{:fact, ...}` and `{:failed, ...}`."
  def look(state, decision) do
    view =
      state
      |> Doppelgang.view(decision.player)
      |> Rules.shown(decision)
      |> Learn.asking(decision.kind, decision.context)

    options = options(state, view, decision)
    inputs = &{Student.features(view, &1, false), Objects.option(view, &1)}
    rows = for o <- options, do: {o, inputs.(o)}

    alike =
      rows
      |> Enum.group_by(&elem(&1, 1), &elem(&1, 0))
      |> Map.values()
      |> Enum.filter(&match?([_, _ | _], &1))

    gaps = for group <- alike, gap = differs(state, view, decision, group), do: gap
    worst = Enum.find(gaps, &(&1.what == :result)) || List.first(gaps)

    [
      {:decision, decision.kind, length(options), alike != [], worst}
      | facts(view, decision.kind, rows)
    ]
  rescue
    e ->
      [
        {:failed, "looking at: #{decision.kind}",
         "#{Exception.message(e) |> String.slice(0, 200)} #{place(__STACKTRACE__)}"}
      ]
  end

  defp place([{m, f, _, at} | _]), do: "(#{inspect(m)}.#{f} line #{at[:line]})"
  defp place(_), do: ""

  # An attack or blocks as whole plans.
  defp options(state, view, %{kind: kind, options: options}) when kind in [:attack, :block] do
    alike = Chooser.alike(view)

    case Chooser.every(state, @plans, alike) do
      :many -> for o <- Enum.take(options, @options), o != :done, do: {:plan, [o]}
      plans -> for p <- plans, do: {:plan, p}
    end
  end

  defp options(_state, view, %{options: options}) do
    options
    |> Enum.take(20 * @options)
    |> then(&Chooser.distinct(view, &1))
    |> Enum.take(@options)
  end

  # The first two of `group` with different results, `%{what: :result | :names, asks:, options:, difference:}`, or nil.
  defp differs(state, view, decision, group) do
    ends =
      for o <- Enum.take(group, @compared),
          s = after_it(state, decision, o),
          do: {o, seen(s, decision.player)}

    with [{first, a} | rest] <- ends,
         {other, b} <-
           Enum.find(rest, fn {_, b} -> nameless(b) != nameless(a) end) ||
             Enum.find(rest, fn {_, b} -> b != a end) do
      %{
        what: if(nameless(a) != nameless(b), do: :result, else: :names),
        asks: asks(view),
        options: [told(view, first), told(view, other)],
        difference: difference(a, b)
      }
    else
      _ -> nil
    end
  end

  # The position after `option`, played on by the rules to where it has happened; nil if that goes wrong.
  defp after_it(state, decision, option) do
    actions = with {:plan, pieces} <- option, do: pieces ++ [:done], else: (_ -> [option])
    combat? = decision.kind in [:attack, :block]

    over = fn s ->
      if combat?,
        do: s.turn != state.turn or s.step in [:end_of_combat, :main2, :end, :cleanup],
        else: s.stack == [] and s.pending == nil and s.triggered == []
    end

    seats = Map.new(state.order, &{&1, {Rules, Rules.init(&1, consider: false)}})

    with {:ok, s} <- act(state, actions),
         do: Game.run(s, seats, until: over, max_decisions: 400).state,
         else: (_ -> nil)
  rescue
    _ -> nil
  end

  defp act(s, actions) do
    Enum.reduce_while(actions, {:ok, s}, fn action, {:ok, s} ->
      case Doppelgang.act(s, action) do
        {:ok, s} -> {:cont, {:ok, s}}
        error -> {:halt, error}
      end
    end)
  end

  # What `p` sees of a position, whatever the ids: `[{where, [thing, ...]}]`; a thing is `{name, the rest}`.
  defp seen(s, p) do
    view = Doppelgang.view(s, p)
    name = fn id -> with %{card: c} <- Enum.find(s.battlefield, &(&1.id == id)), do: c.name end
    cards = fn list -> list |> Enum.map(&{&1.card.name, size(&1.card)}) |> Enum.sort() end

    table =
      for o <- view.battlefield do
        {o.card.name,
         %{
           side: if(o.controller == p, do: :mine, else: :theirs),
           tapped: o.tapped,
           damage: o.damage,
           counters: o.counters |> Map.reject(&(elem(&1, 1) == 0)),
           level: o.class_level,
           size: Characteristics.power_toughness(view, o),
           keywords: view |> Characteristics.keywords(o) |> Enum.sort(),
           makes: o.card |> Card.land_colours() |> Enum.sort(),
           on: is_integer(o.attached_to) && name.(o.attached_to)
         }}
      end

    players =
      for {q, x} <- view.players do
        who = if q == p, do: "my", else: "their"

        [
          {"#{who} player",
           [{nil, Map.take(x, [:life, :hand, :library, :energy, :poison, :mana])}]},
          {"#{who} graveyard", cards.(x.graveyard)},
          {"#{who} exile", cards.(x.exile)}
        ]
      end

    [
      {"table", Enum.sort(table)},
      {"my hand", cards.(view.hand)},
      # (In order: who puts a card there knows where.)
      {"library",
       s
       |> Doppelgang.State.player(p)
       |> Map.fetch!(:library)
       |> Enum.with_index(&{&1.card.name, {&2, size(&1.card)}})},
      {"stack", cards.(view.stack)},
      {"result", [{nil, Doppelgang.result(s)}]}
      | Enum.concat(players)
    ]
  end

  defp size(card),
    do:
      {Card.mana_value(card), card.types, card.power, card.toughness,
       Enum.sort(Card.land_colours(card))}

  # (Two cards of the same cost, types and size on the table are told apart by what differs there.)
  defp nameless(seen) do
    for {where, things} <- seen,
        do:
          {where,
           things
           |> Enum.map(fn {_, x} -> if is_map(x), do: Map.delete(x, :on), else: x end)
           |> Enum.sort()}
  end

  defp difference(a, b) do
    for {{where, x}, {_, y}} <- Enum.zip(a, b), x != y do
      say = fn list -> list |> Enum.take(2) |> Enum.map_join(", ", &say/1) end
      "#{where}: #{say.(x -- y)} / #{say.(y -- x)}"
    end
    |> Enum.join("; ")
    |> String.slice(0, 400)
  end

  defp say({nil, x}), do: inspect(x)

  defp say({name, %{side: side} = x}) do
    size = with {p, t} when p != nil <- x.size, do: " #{p}/#{t}", else: (_ -> "")

    more =
      for {k, v} <- Map.take(x, [:tapped, :damage, :counters, :on]),
          v not in [false, nil, 0, %{}],
          do: " #{k} #{inspect(v)}"

    "#{side} #{name}#{size}#{more}"
  end

  defp say({name, _}), do: name

  defp asks(view) do
    case Steps.asker(view) do
      {_, %{card: card}} -> card.name
      _ -> nil
    end
  end

  # An option with names in place of ids.
  defp told(view, {:plan, pieces}), do: "[#{Enum.map_join(pieces, ", ", &told(view, &1))}]"

  defp told(view, option) do
    names = for id <- Option.ids(option), o = Option.find(view, id), do: o.card.name
    tag = if is_tuple(option), do: elem(option, 0), else: option
    if names == [], do: inspect(option), else: "#{tag} #{Enum.join(names, " + ")}"
  end

  ## What no input tells of the permanents a choice is about

  defp facts(view, kind, rows) when kind not in [:attack, :block] do
    {source, _} = Steps.asker(view)
    named = for {o, _} <- rows, obj = Option.object(view, o), do: obj
    on? = fn o -> o != nil and Enum.any?(view.battlefield, &(&1.id == o.id)) end

    for {role, object} <- [asks: source, named: Enum.find(named, on?)],
        on?.(object),
        {fact, changed} <- changes(object) do
      table = Enum.map(view.battlefield, &if(&1.id == object.id, do: changed, else: &1))
      other = %{view | battlefield: table}

      told? =
        Objects.position(other, view.player) != Objects.position(view, view.player) or
          Enum.any?(rows, fn {o, {row, _}} -> Student.features(other, o, false) != row end)

      {:fact, kind, role, fact, told?, object.card.name}
    end
  end

  defp facts(_view, _kind, _rows), do: []

  defp changes(o) do
    steps = Doppelgang.Traits.of(o.card).steps
    counters = Map.keys(o.counters) ++ for({k, _} <- steps, k not in [:class_level, :any], do: k)

    for(
      k <- Enum.uniq(counters),
      n = Map.get(o.counters, k, 0),
      is_integer(n),
      do: {"#{inspect(k)} counters", %{o | counters: Map.put(o.counters, k, n + 1)}}
    ) ++
      if(List.keymember?(steps, :class_level, 0),
        do: [{"level", %{o | class_level: o.class_level + 1}}],
        else: []
      ) ++
      [
        {"tapped", %{o | tapped: not o.tapped}},
        {"damage", %{o | damage: o.damage + 1}},
        {"just come", %{o | summoning_sick: not o.summoning_sick}}
      ]
  end

  ## Adding up

  defp summary(found) do
    kinds =
      for({:decision, kind, options, alike?, gap} <- found, do: {kind, options, alike?, gap})
      |> Enum.group_by(&elem(&1, 0))
      |> Enum.map(fn {kind, all} ->
        gaps = for {_, _, _, gap} when gap != nil <- all, do: gap
        {results, names} = Enum.split_with(gaps, &(&1.what == :result))

        %{
          kind: kind,
          decisions: length(all),
          alike: Enum.count(all, &elem(&1, 2)),
          differ: length(results),
          names: length(names),
          examples: examples(results) ++ examples(names)
        }
      end)
      |> Enum.sort_by(&{-&1.differ / &1.decisions, -&1.names / &1.decisions, &1.kind})

    unseen =
      for({:fact, kind, role, fact, told?, card} <- found, do: {{kind, role, fact}, told?, card})
      |> Enum.group_by(&elem(&1, 0))
      |> Enum.map(fn {{kind, role, fact}, all} ->
        blind = for {_, false, card} <- all, do: card

        %{
          kind: kind,
          role: role,
          fact: fact,
          asked: length(all),
          unseen: length(blind),
          cards: most(blind)
        }
      end)
      |> Enum.filter(&(&1.unseen > 0))
      |> Enum.sort_by(&{-&1.unseen, &1.kind, &1.fact})

    failed =
      for({:failed, where, why} <- found, do: {where, why})
      |> Enum.frequencies()
      |> Enum.sort_by(&(-elem(&1, 1)))

    %{games: Enum.count(found, &(&1 == :game)), kinds: kinds, unseen: unseen, failed: failed}
  end

  # One for each card that asks, those that come up most first.
  defp examples(gaps) do
    gaps
    |> Enum.group_by(& &1.asks)
    |> Enum.sort_by(fn {asks, all} -> {-length(all), asks} end)
    |> Enum.take(4)
    |> Enum.map(fn {_, [first | _] = all} -> Map.put(first, :times, length(all)) end)
  end

  defp most(cards),
    do:
      cards
      |> Enum.frequencies()
      |> Enum.sort_by(&{-elem(&1, 1), elem(&1, 0)})
      |> Enum.take(4)
      |> Enum.map(&elem(&1, 0))

  @doc "`run/2`'s result as text."
  def text(found) do
    kinds =
      for k <- found.kinds do
        head =
          "#{pad(k.kind, 24)} #{pad(k.decisions, 9)} #{pad(k.alike, 7)} #{pad(k.differ, 9)} #{pad(share(k.differ, k.decisions), 6)} #{k.names}"

        [
          head
          | for(
              e <- k.examples,
              do:
                "    #{e.times}x #{e.what} #{e.asks || "-"}: #{Enum.join(e.options, " | ")} -> #{e.difference}"
            )
        ]
      end

    unseen =
      for u <- found.unseen,
          do:
            "#{pad(u.kind, 24)} #{pad(u.role, 6)} #{pad(u.fact, 22)} #{u.unseen} of #{u.asked}: #{Enum.join(u.cards, ", ")}"

    failed = for {{where, why}, n} <- found.failed, do: "#{n}x #{where}: #{why}"

    [
      "#{found.games} games",
      "",
      "Options with the same inputs (decisions | with options alike | with different results, share | different only in names)",
      kinds,
      "",
      "What could change on the permanent that asks or is named without any input changing",
      unseen,
      if(failed != [], do: ["", "Went wrong", failed], else: [])
    ]
    |> List.flatten()
    |> Enum.join("\n")
  end

  defp pad(x, n), do: x |> to_string() |> String.pad_trailing(n)
  defp share(n, all), do: "#{round(100 * n / max(all, 1))}%"
  defp now, do: System.monotonic_time(:millisecond)
end
