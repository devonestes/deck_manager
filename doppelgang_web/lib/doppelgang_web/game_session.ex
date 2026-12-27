defmodule DoppelgangWeb.GameSession do
  @moduledoc """
  A game between the player (player 0) and the rule-based bot (player 1). The bot plays
  every decision of its own as it comes up, pausing (`paused`) after each move the player
  would want to see (`continue/1` goes on): a spell cast or an ability activated, its
  attackers or blockers declared, a choice made, something on the stack resolving. The player's own decisions that have
  only one sensible answer are taken for them (`auto/2`): passing priority where they
  can only pass or make mana and nothing waits on the stack, outside the steps they stop
  in, and paying mana costs (the bot's rules pick the sources).

  723.1: who controls a player makes that player's decisions (`Doppelgang.Decision` `by`). The player
  makes the bot's themselves, seeing what the bot could see (`controls_bot?/1`); the bot makes the
  player's by one rule for all bots (`Doppelgang.Agents.Controlling`).
  """

  alias Doppelgang.Agents.Rules
  alias Doppelgang.Decision
  alias DoppelgangWeb.Recorder

  @me 0
  @bot 1
  # The bot judges its attacks, blocks and plays by playing each choice out 30 times (slow for
  # self-play, fine against a person).
  @bot_opts [replay_attacks: true, replay_blocks: true, replay_plays: true, replays: 30]

  defstruct [
    :state,
    :bot,
    :helper,
    :my_deck,
    :bot_deck,
    :bot_name,
    # The environment the decks were drafted in, or nil: whose images to show.
    :env,
    stops: nil,
    auto_pay: true,
    # The bot's decisions of the last few turns, newest first, for flagging (see `bot_moves/1`).
    bot_log: [],
    # Recording the game as training data (`DoppelgangWeb.Recorder`): its id, settled points.
    record_id: nil,
    settled: 0,
    # Stopped after a move of the bot's for the player to see; `continue/1` goes on.
    paused: false
  ]

  # How many turns back the bot's decisions are kept.
  @log_turns 3

  # Steps the player stops in to act, on their own turn and on the bot's.
  @stops %{
    mine: [:main1, :declare_blockers, :main2],
    theirs: [:declare_attackers, :declare_blockers, :end]
  }

  def me, do: @me
  def bot, do: @bot

  @doc """
  A game of `my_deck` against the bot's `bot_deck`. `bot_opts` are more options for the bot's
  agent, such as its play model (`DoppelgangWeb.Bots.play_opts/1`), and `env:`, the
  environment of the decks.
  """
  def new(my_deck, bot_deck, bot_name, seed, bot_opts \\ []) do
    {env, bot_opts} = Keyword.pop(bot_opts, :env)
    state = Doppelgang.new([my_deck, bot_deck], seed: seed)

    %__MODULE__{
      state: state,
      my_deck: my_deck,
      bot_deck: bot_deck,
      bot_name: bot_name,
      env: env,
      bot: Rules.init(@bot, [deck: bot_deck, opponent_deck: my_deck] ++ bot_opts ++ @bot_opts),
      record_id: Recorder.id(seed),
      # Plays the player's mana payments, as the bot would.
      helper: Rules.init(@me, deck: my_deck, opponent_deck: bot_deck),
      stops: @stops
    }
    |> advance()
  end

  @doc "A game saved by an older version of the table, with any fields it lacks filled in."
  # A session saved by an earlier version: new fields, and the agents' new settings (the
  # bot's as it's set up now).
  def upgrade(%{} = g) do
    g = struct(__MODULE__, Map.from_struct(g))

    %{
      g
      | bot: Map.merge(Rules.init(@bot, @bot_opts), Map.drop(g.bot, Keyword.keys(@bot_opts))),
        helper: Map.merge(Rules.init(@me, []), g.helper)
    }
  end

  def decision(%__MODULE__{state: s}), do: Doppelgang.decision(s)
  def view(%__MODULE__{state: s}), do: Doppelgang.view(s, @me)

  @doc "Whether the decision is the player's to make: their own, or the bot's while they control it."
  def mine?(%Decision{} = d), do: (d.by || d.player) == @me
  def mine?(nil), do: false

  @doc """
  723.4: whether the player sees what the bot sees: while they control it, for its turn or combat or
  only while it searches its library.
  """
  def controls_bot?(%Doppelgang.State{} = s) do
    match?(%{@bot => {@me, _}}, s.controlled) or
      match?(%Decision{player: @bot, by: @me}, Doppelgang.decision(s))
  end

  def result(%__MODULE__{state: s}), do: Doppelgang.result(s)

  @doc "The player takes the option at `index` of their decision."
  def act(%__MODULE__{} = g, index) do
    %Decision{options: options} = d = decision(g)
    true = mine?(d)
    {:ok, state} = Doppelgang.act(g.state, Enum.at(options, index))
    advance(%{g | state: state, paused: false})
  end

  @doc "Goes on after a pause, to the next one or the player's next decision."
  def continue(%__MODULE__{paused: true} = g), do: advance(%{g | paused: false})
  def continue(%__MODULE__{} = g), do: g

  @doc "Plays the game on without pausing, up to the player's next decision."
  def finish_moves(%__MODULE__{} = g), do: advance(%{g | paused: false}, 0, false)

  @doc """
  The player gives the game up (104.3a), whoever's move it is: the bot wins. The recorded
  result says so (`resigned: true`).
  """
  def resign(%__MODULE__{} = g) do
    if result(g) do
      g
    else
      s = Doppelgang.State.event(g.state, {:loses, @me, :resigned})
      result = %{winner: @bot, losers: %{@me => :resigned}, turn: s.turn}
      s = %{s | priority: nil, pending: nil, result: result}

      Recorder.finished(g.record_id, result, %{
        bot_name: g.bot_name,
        decks: [g.my_deck, g.bot_deck],
        resigned: true
      })

      %{g | state: s, paused: false}
    end
  end

  # Plays on until the player has a decision worth asking them, or the game is over, or
  # (with `pace`) the bot has made a move worth seeing.
  defp advance(g, n \\ 0, pace \\ true)
  defp advance(g, n, _pace) when n > 20_000, do: g

  defp advance(g, n, pace) do
    g = %{g | settled: Recorder.settled(g.record_id, g.state, g.settled)}

    case decision(g) do
      nil ->
        if r = result(g) do
          Recorder.finished(g.record_id, r, %{
            bot_name: g.bot_name,
            decks: [g.my_deck, g.bot_deck]
          })
        end

        g

      %Decision{player: @bot, by: nil} = d ->
        {action, bot} = Rules.choose(Doppelgang.view(g.state, @bot), d, g.bot)
        {:ok, state} = Doppelgang.act(g.state, action)
        next = %{g | state: state, bot: bot, bot_log: log(g, d, action)}
        pause(next, pace and (shown?(g.state, d, action) or resolved?(g.state, state)), n, pace)

      # 723.1: the bot controls the player's turn, and chooses for them.
      %Decision{player: @me, by: @bot} = d ->
        action = Doppelgang.Agents.Controlling.choose(Doppelgang.view(g.state, @me), d)
        {:ok, state} = Doppelgang.act(g.state, action)
        seen? = shown?(g.state, d, action) or resolved?(g.state, state)
        pause(%{g | state: state}, pace and seen?, n, pace)

      %Decision{} = d ->
        case auto(g, d) do
          nil ->
            g

          {action, helper} ->
            {:ok, state} = Doppelgang.act(g.state, action)

            pause(
              %{g | state: state, helper: helper},
              pace and resolved?(g.state, state),
              n,
              pace
            )
        end
    end
  end

  # Stops for the player to see the move, unless what comes next is theirs to decide anyway.
  defp pause(g, true, _n, _pace) do
    if waits_for_me?(g), do: g, else: %{g | paused: true}
  end

  defp pause(g, false, n, pace), do: advance(g, n + 1, pace)

  defp waits_for_me?(g) do
    d = decision(g)
    mine?(d) and auto(g, d) == nil
  end

  # A move of the bot's worth pausing after: one with a choice (not paying mana or passing
  # priority), and for attackers and blockers once they're all declared.
  defp shown?(_s, %Decision{options: [_]}, _action), do: false
  defp shown?(_s, %Decision{kind: :pay}, _action), do: false

  defp shown?(_s, %Decision{kind: kind}, action) when kind in [:attack, :block],
    do: not (is_tuple(action) and elem(action, 0) in [:attack, :block])

  defp shown?(s, %Decision{kind: :priority}, action),
    do: action != :pass and not mana_ability?(s, action)

  defp shown?(_s, _d, _action), do: true

  # Whether something left the stack (resolved, or was countered).
  defp resolved?(before, now), do: length(now.stack) < length(before.stack)

  # A decision of the bot's with a real choice, with everything needed to ask the bot again:
  # the game before it and the bot's own state then.
  defp log(%{bot_log: log, state: s} = g, %Decision{options: [_, _ | _]} = d, action) do
    entry = %{turn: s.turn, step: s.step, state: s, decision: d, bot: g.bot, action: action}
    [entry | Enum.take_while(Map.get(g, :bot_log) || log, &(&1.turn > s.turn - @log_turns))]
  end

  defp log(g, _d, _action), do: Map.get(g, :bot_log) || []

  @doc """
  The bot's moves of the last few turns, newest first: its decisions in one step of one
  turn, leaving out paying mana and passing priority (but keeping not attacking or not
  blocking). Each is `%{turn, step, entries}`, its decisions oldest first.
  """
  def bot_moves(%__MODULE__{} = g) do
    (Map.get(g, :bot_log) || [])
    |> Enum.reverse()
    |> Enum.chunk_by(&{&1.turn, &1.step})
    |> Enum.map(fn entries -> Enum.filter(entries, &move?(&1, g)) end)
    |> Enum.reject(&(&1 == []))
    |> Enum.map(fn [first | _] = entries ->
      %{turn: first.turn, step: first.step, entries: entries}
    end)
    |> Enum.reverse()
  end

  defp move?(%{decision: %Decision{kind: kind}}, _g) when kind in [:attack, :block], do: true
  defp move?(%{decision: %Decision{kind: :pay}}, _g), do: false

  defp move?(%{decision: %Decision{kind: :priority}, action: action, state: s}, _g),
    do: action != :pass and not mana_ability?(s, action)

  defp move?(_entry, _g), do: true

  # The action to take for the player without asking, or nil to ask.
  defp auto(g, %Decision{options: [only]}), do: {only, g.helper}

  # They chose their companion when they built the deck.
  defp auto(g, %Decision{kind: :companion, options: [reveal | _]}), do: {reveal, g.helper}

  # The bot's own rules pick its sources too, for a spell the player has it cast.
  defp auto(g, %Decision{kind: :pay, player: @bot} = d) when g.auto_pay do
    {action, _bot} = Rules.choose(Doppelgang.view(g.state, @bot), %{d | by: nil}, g.bot)
    {action, g.helper}
  end

  defp auto(g, %Decision{kind: :pay} = d) when g.auto_pay,
    do: Rules.choose(Doppelgang.view(g.state, @me), d, g.helper)

  defp auto(g, %Decision{kind: :priority, player: p, options: options}) do
    s = g.state
    only_pass? = Enum.all?(options, &(&1 == :pass or mana_ability?(s, &1)))
    # (Of the turn of whoever they act for: the bot's own turn, while they play it.)
    whose = if s.active == p, do: :mine, else: :theirs
    stop? = s.stack != [] or s.step in Map.fetch!(g.stops, whose)

    if only_pass? or not stop?, do: {:pass, g.helper}
  end

  defp auto(_g, _d), do: nil

  @doc "Whether an option is making mana with a permanent's mana ability."
  def mana_ability?(s, {:activate, id, i}) do
    case Enum.find(s.battlefield, &(&1.id == id)) do
      %{} = o -> match?(%{kind: :mana}, Enum.at(Doppelgang.Characteristics.abilities(s, o), i))
      nil -> false
    end
  end

  def mana_ability?(_s, _), do: false
end
