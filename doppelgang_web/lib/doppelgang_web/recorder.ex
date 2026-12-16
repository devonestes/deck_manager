defmodule DoppelgangWeb.Recorder do
  @moduledoc """
  Keeps the games played at the table as training data for the value model
  (`mix doppelgang.value --table-games`). Each game is a folder in `games/`
  (`RECORD_DIR` names another): the game at every fourth point where an
  exchange has settled (an empty stack and a player to act), as
  `<n>.etf`, written as the game goes, and `result.etf` once it's over
  (`%{winner, bot_name, decks}`). Drawn games are kept but train nothing.
  """

  @default_dir Path.expand("../../games", __DIR__)
  @every 4

  def dir, do: System.get_env("RECORD_DIR", @default_dir)

  @doc "A new game's id: when it started, and its seed."
  def id(seed) do
    stamp = DateTime.utc_now() |> DateTime.to_iso8601(:basic) |> String.slice(0, 15)
    "#{stamp}-#{seed}"
  end

  @doc """
  Called with the game after every action: counts settled points and saves every fourth.
  Returns the new count.
  """
  def settled(nil, _state, count), do: count

  def settled(id, state, count) do
    if state.stack == [] and state.pending == nil and state.priority != nil do
      count = count + 1
      if rem(count, @every) == 0, do: write(id, "#{count}.etf", state)
      count
    else
      count
    end
  end

  @doc "Saves the result of a finished game, once."
  def finished(nil, _result, _info), do: :ok

  def finished(id, result, info) do
    path = Path.join([dir(), id, "result.etf"])
    unless File.exists?(path), do: write(id, "result.etf", Map.put(info, :winner, result.winner))
    :ok
  end

  defp write(id, file, term) do
    folder = Path.join(dir(), id)
    File.mkdir_p!(folder)
    File.write!(Path.join(folder, file), :erlang.term_to_binary(term, [:compressed]))
  end
end
