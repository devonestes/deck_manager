defmodule DoppelgangWeb.Flags do
  @moduledoc """
  Bot moves the player flagged as poor play, kept as cases to judge the bot by. Each is a
  file in `flags/` (`FLAGS_DIR` names another folder) holding the move's decisions with the
  game before each and the bot's own state then, so the bot can be asked again later
  (`replay/1`), plus the player's note.
  """

  alias Doppelgang.Agents.Rules
  alias Doppelgang.{Environment, State}
  alias DoppelgangWeb.{Bots, GameSession, Labels}

  @default_dir Path.expand("../../flags", __DIR__)

  def dir, do: System.get_env("FLAGS_DIR", @default_dir)

  @doc "Saves `move` (from `GameSession.bot_moves/1`) of game `g` with `note`; returns the file."
  def save(%GameSession{} = g, move, note) do
    File.mkdir_p!(dir())
    stamp = DateTime.utc_now() |> DateTime.to_iso8601(:basic) |> String.slice(0, 15)
    path = Path.join(dir(), "#{stamp}-turn#{move.turn}-#{move.step}.etf")

    flag = %{
      version: 1,
      recorded_at: DateTime.utc_now(),
      note: String.trim(note || ""),
      bot_name: g.bot_name,
      turn: move.turn,
      step: move.step,
      did: Labels.bot_move(move),
      entries: move.entries
    }

    File.write!(path, :erlang.term_to_binary(flag, [:compressed]))
    path
  end

  @doc "Every flag, oldest first, as `{file, flag}`."
  def all do
    case File.ls(dir()) do
      {:ok, files} ->
        for f <- Enum.sort(files), String.ends_with?(f, ".etf") do
          {f, dir() |> Path.join(f) |> File.read!() |> :erlang.binary_to_term()}
        end

      {:error, _} ->
        []
    end
  end

  @doc """
  What the bot does now in the flagged position, in words: today's bot for the cards of the
  game (`env/1`), with the networks it plays with at the table, decides again from the first
  decision of the move and goes on deciding through the same step (passing priority ends it).
  """
  def replay(%{entries: [first | _]} = flag) do
    decks = [deck: first.bot.deck, opponent_deck: first.bot.opponent_deck]
    bot = Rules.init(GameSession.bot(), decks ++ Bots.play_opts(env(flag)))

    entries =
      first.state |> State.upgrade() |> State.reread() |> play(bot, first.turn, first.step, [])

    move = %{turn: first.turn, step: first.step, entries: entries}
    Labels.bot_move(%{move | entries: Enum.filter(move.entries, &(&1.action != :pass))})
  end

  @doc "The environment most of the cards of the flag's decks are from."
  def env(%{entries: [first | _]}) do
    names = MapSet.new(first.bot.deck ++ first.bot.opponent_deck)

    Enum.max_by(Environment.all(), fn env ->
      cards = env |> Environment.source() |> Environment.cards() |> MapSet.new(& &1.name)
      names |> MapSet.intersection(cards) |> MapSet.size()
    end)
  end

  defp play(state, bot, turn, step, acc) do
    d = Doppelgang.decision(state)

    if d == nil or d.player != GameSession.bot() or state.turn != turn or state.step != step do
      Enum.reverse(acc)
    else
      {action, bot} = Rules.choose(Doppelgang.view(state, d.player), d, bot)
      entry = %{turn: turn, step: step, state: state, decision: d, bot: bot, action: action}

      if d.kind == :priority and action == :pass do
        Enum.reverse(acc)
      else
        {:ok, state} = Doppelgang.act(state, action)
        play(state, bot, turn, step, if(d.kind == :pay, do: acc, else: [entry | acc]))
      end
    end
  end
end
