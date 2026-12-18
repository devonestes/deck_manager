defmodule DoppelgangWeb.GameSession do
  @moduledoc """
  A game between the player (player 0) and the rule-based bot (player 1). The bot plays
  every decision of its own as soon as it comes up. The player's own decisions that have
  only one sensible answer are taken for them (`auto/2`): passing priority where they
  can only pass or make mana and nothing waits on the stack, outside the steps they stop
  in, and paying mana costs (the bot's rules pick the sources).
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
    stops: nil,
    auto_pay: true,
    # The bot's decisions of the last few turns, newest first, for flagging (see `bot_moves/1`).
    bot_log: [],
    # Recording the game as training data (`DoppelgangWeb.Recorder`): its id, settled points.
    record_id: nil,
    settled: 0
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

  def new(my_deck, bot_deck, bot_name, seed) do
    state = Doppelgang.new([my_deck, bot_deck], seed: seed)

    %__MODULE__{
      state: state,
      my_deck: my_deck,
      bot_deck: bot_deck,
      bot_name: bot_name,
      bot: Rules.init(@bot, [deck: bot_deck, opponent_deck: my_deck] ++ @bot_opts),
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
  def result(%__MODULE__{state: s}), do: Doppelgang.result(s)

  @doc "The player takes the option at `index` of their decision."
  def act(%__MODULE__{} = g, index) do
    %Decision{player: @me, options: options} = decision(g)
    {:ok, state} = Doppelgang.act(g.state, Enum.at(options, index))
    advance(%{g | state: state})
  end

  # Plays on until the player has a decision worth asking them, or the game is over.
  defp advance(g, n \\ 0)
  defp advance(g, n) when n > 20_000, do: g

  defp advance(g, n) do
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

      %Decision{player: @bot} = d ->
        {action, bot} = Rules.choose(Doppelgang.view(g.state, @bot), d, g.bot)
        {:ok, state} = Doppelgang.act(g.state, action)
        advance(%{g | state: state, bot: bot, bot_log: log(g, d, action)}, n + 1)

      %Decision{} = d ->
        case auto(g, d) do
          nil ->
            g

          {action, helper} ->
            {:ok, state} = Doppelgang.act(g.state, action)
            advance(%{g | state: state, helper: helper}, n + 1)
        end
    end
  end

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

  defp auto(g, %Decision{kind: :pay} = d) when g.auto_pay,
    do: Rules.choose(Doppelgang.view(g.state, @me), d, g.helper)

  defp auto(g, %Decision{kind: :priority, options: options}) do
    s = g.state
    only_pass? = Enum.all?(options, &(&1 == :pass or mana_ability?(s, &1)))
    whose = if s.active == @me, do: :mine, else: :theirs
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
