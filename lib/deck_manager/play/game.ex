defmodule DeckManager.Play.Game do
  @moduledoc """
  Plays one game on a `DeckManager.Play.Bridge`: Forge applies the rules, and
  every decision goes to the deciding seat's `DeckManager.Play.Player`
  (whose policy may hand it back to Forge's AI).

  The game keeps a log of every decision at every priority pass, including
  the ones Forge's AI answered without asking (the bridge reports those as
  `auto`), so a game can be read back decision by decision, compared with
  people's decisions in the same spots, or used as training data.

  Log entries: `%{n, turn, phase, player, kind, choice, by}` where `by` is
  the policy that chose (`"forge"` for Forge's AI; when a policy's choice was
  illegal, Forge chose instead and `:illegal` says what was rejected). With `trace: :full` they
  also carry the options and the deciding player's view.
  """

  alias DeckManager.Play.{Bridge, Player}

  @doc """
  Play `{name, cards}` against `{name, cards}` (`cards` is `%{card_name => count}`).

  Options: `:policies` (`[policies_a, policies_b]`, see `Player`), `:seed`,
  `:first` (`"p0"`, `"p1"` or `"random"`, default random), `:max_turns`
  (Forge turns, both players, before the game is called a draw; default 60),
  `:clock` (seconds, default 180, like `forge sim -c`), `:until_turn` (stop
  early once a decision comes after this Forge turn: reason `"stopped"`), `:ai` (Forge AI
  profile for both seats, e.g. `"Hardest"`), `:monte_carlo`, `:trace`
  (`:decisions`, default, or `:full`), `:record` (hand every decision of
  both seats to the runner and keep the full board, options and context with
  each one, for the game viewer).

  Returns `%{a, b, winner, turns, seconds, reason, log, decisions}`;
  `winner: nil` is a draw, `decisions` counts `%{kind => %{by => n}}`.
  """
  def play(bridge, {name_a, cards_a}, {name_b, cards_b}, opts \\ []) do
    seed = Keyword.get(opts, :seed, :rand.uniform(1_000_000_000))
    [pol_a, pol_b] = Keyword.get(opts, :policies, [%{}, %{}])
    {:ok, a} = Player.start_link(name: "p0", policies: pol_a, seed: seed, deck: cards_a)
    {:ok, b} = Player.start_link(name: "p1", policies: pol_b, seed: seed + 1, deck: cards_b)
    players = %{"p0" => a, "p1" => b}
    names = %{"p0" => name_a, "p1" => name_b}
    started = System.monotonic_time(:millisecond)
    # Forge can play the whole game inside one request (nothing handed off), so a request may
    # take as long as the game's own clock.
    timeout = 1000 * (Keyword.get(opts, :clock, 180) + 60)

    try do
      event =
        Bridge.request(
          bridge,
          %{
            op: "new_game",
            seed: seed,
            first: Keyword.get(opts, :first, "random"),
            players: [
              Map.merge(%{name: "p0", deck: cards_a}, profile(opts)),
              Map.merge(%{name: "p1", deck: cards_b}, profile(opts))
            ],
            # Forge plays undecided stretches without events, so the bridge enforces the limits itself.
            max_turns: opts[:until_turn] || Keyword.get(opts, :max_turns, 60),
            max_seconds: Keyword.get(opts, :clock, 180),
            handoff:
              if(opts[:record],
                do: %{"p0" => ["all"], "p1" => ["all"]},
                else: %{"p0" => Player.handoff(a), "p1" => Player.handoff(b)}
              )
          }
          |> Map.merge(if opts[:monte_carlo], do: %{mc: opts[:monte_carlo]}, else: %{}),
          timeout
        )

      st = %{
        bridge: bridge,
        players: players,
        log: [],
        n: 0,
        timeout: timeout,
        trace: Keyword.get(opts, :trace, :decisions),
        record: Keyword.get(opts, :record, false),
        max_turns: Keyword.get(opts, :max_turns, 60),
        until_turn: opts[:until_turn],
        deadline: started + 1000 * Keyword.get(opts, :clock, 180)
      }

      {outcome, st} = loop(event, st)
      log = Enum.reverse(st.log)

      Map.merge(outcome, %{
        a: name_a,
        b: name_b,
        winner: outcome.winner && names[outcome.winner],
        seconds: (System.monotonic_time(:millisecond) - started) / 1000,
        log: log,
        decisions:
          log
          |> Enum.group_by(& &1.kind, & &1.by)
          |> Map.new(fn {kind, bys} -> {kind, Enum.frequencies(bys)} end)
      })
    after
      GenServer.stop(a)
      GenServer.stop(b)
    end
  end

  defp profile(opts), do: if(opts[:ai], do: %{profile: opts[:ai]}, else: %{})

  defp loop(%{"ok" => false, "error" => error}, st),
    do: {%{winner: nil, turns: nil, reason: "error: #{error}"}, st}

  defp loop(event, st) do
    st = log_auto(st, event["auto"] || [])

    cond do
      event["game_over"] ->
        {%{winner: event["winner"], turns: event["turns"], reason: event["reason"]}, st}

      st.until_turn && (event["decision"]["turn"] || 0) > st.until_turn ->
        {%{winner: nil, turns: event["decision"]["turn"], reason: "stopped"}, st}

      (event["decision"]["turn"] || 0) > st.max_turns ->
        {%{winner: nil, turns: event["decision"]["turn"], reason: "turn limit"}, st}

      System.monotonic_time(:millisecond) > st.deadline ->
        {%{winner: nil, turns: event["decision"]["turn"], reason: "clock"}, st}

      true ->
        decide(event, st)
    end
  end

  defp decide(%{"decision" => d, "view" => view}, st) do
    # Recording: the full board at every decision that isn't a forced pass, before answering it.
    board = if st.record and not trivial?(d), do: board(st.bridge)
    {choice, policy} = Player.decide(st.players[d["player"]], d, view)
    reply = answer(st, d["id"], choice)

    # A policy that returns an illegal choice doesn't end the game: log it and let Forge answer.
    {reply, by, choice, illegal} =
      if reply["ok"] == false and choice != :forge,
        do: {answer(st, d["id"], :forge), "forge", :forge, "#{name(policy)}: #{reply["error"]}"},
        else: {reply, name(policy), choice, nil}

    entry =
      %{n: st.n, turn: d["turn"], phase: d["phase"], player: d["player"], kind: d["kind"], by: by}
      |> Map.put(:choice, if(choice == :forge, do: nil, else: describe(d, choice)))
      |> then(&if illegal, do: Map.put(&1, :illegal, illegal), else: &1)
      |> then(
        &if st.trace == :full, do: Map.merge(&1, %{options: d["options"], view: view}), else: &1
      )
      |> then(
        &if st.record,
          do:
            Map.merge(&1, %{
              options: d["options"],
              min: d["min"],
              max: d["max"],
              context: d["context"],
              board: board,
              trivial: trivial?(d)
            }),
          else: &1
      )

    # Forge's answer to a handed-back decision arrives in the next event's auto list, flagged
    # forge: true: fold it into this entry so each decision is one log entry.
    {entry, reply} =
      if choice == :forge, do: take_forge_answer(entry, reply), else: {entry, reply}

    loop(reply, %{st | log: [entry | st.log], n: st.n + 1})
  end

  defp take_forge_answer(entry, %{"auto" => [_ | _] = auto} = reply) do
    case Enum.split_while(auto, &(&1["forge"] != true)) do
      {before, [mine | rest]} ->
        {%{entry | choice: mine["choice"]}, %{reply | "auto" => before ++ rest}}

      _ ->
        {entry, reply}
    end
  end

  defp take_forge_answer(entry, reply), do: {entry, reply}

  # A priority decision whose only option is to pass.
  defp trivial?(%{"kind" => "priority", "options" => options}),
    do: Enum.all?(options || [], &(&1["do"] == "pass"))

  defp trivial?(_), do: false

  defp board(bridge) do
    case Bridge.request(bridge, %{op: "state"}) do
      %{"state" => state} ->
        update_in(state["players"], fn players ->
          Enum.map(players, fn p ->
            p |> Map.put("library_count", length(p["library"] || [])) |> Map.delete("library")
          end)
        end)

      _ ->
        nil
    end
  end

  # Log what was chosen, readably: the chosen option(s) without their ids where options name cards.
  defp describe(%{"kind" => "priority", "options" => options}, id) do
    case Enum.find(options || [], &(&1["id"] == id)) do
      nil -> id
      %{"do" => "pass"} -> "pass"
      o -> Map.take(o, ["do", "card", "card_id", "text"])
    end
  end

  defp describe(%{"options" => [_ | _] = options}, ids) when is_list(ids) do
    by_id = Map.new(options, &{&1["id"], &1})

    # Same "Name#id" form Forge's own answers are reported in.
    Enum.map(ids, fn
      %{} = pair ->
        pair

      id ->
        o = Map.get(by_id, id, %{})
        name = o["card"] || o["name"]
        if name && is_integer(id), do: "#{name}##{id}", else: name || id
    end)
  end

  defp describe(_d, choice), do: choice

  defp answer(st, id, :forge),
    do: Bridge.request(st.bridge, %{op: "answer", id: id, forge: true}, st.timeout)

  defp answer(st, id, choice),
    do: Bridge.request(st.bridge, %{op: "answer", id: id, choice: choice}, st.timeout)

  defp log_auto(st, auto) do
    Enum.reduce(auto, st, fn a, st ->
      entry = %{
        n: st.n,
        turn: a["turn"],
        phase: a["phase"],
        player: a["player"],
        kind: a["kind"],
        choice: a["choice"],
        by: "forge"
      }

      %{st | log: [entry | st.log], n: st.n + 1}
    end)
  end

  defp name(mod), do: mod |> Module.split() |> List.last() |> Macro.underscore()
end
