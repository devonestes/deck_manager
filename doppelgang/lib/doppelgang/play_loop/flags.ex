defmodule Doppelgang.PlayLoop.Flags do
  @moduledoc """
  Asks an agent again about the bot moves a player flagged as poor (files written by the web
  table, each with the move's decisions, the game state before each, and the bot's state),
  and writes what it does now, in words, next to what the bot did then.
  """

  alias Doppelgang.State

  @default "/Users/devoncestes/sandbox/deck_manager/doppelgang_web/flags"

  @doc "The flags directory: `FLAGS_DIR` or the web table's own."
  def dir, do: System.get_env("FLAGS_DIR", @default)

  @doc "Writes (through `cfg.say`) what `agent` (agent options) does in each flagged position."
  def report(cfg, agent) do
    flags = flags()
    cfg.say.("flagged positions (#{length(flags)}): what the champion does now")

    for {file, flag} <- flags do
      text =
        try do
          replay(flag, agent)
        rescue
          e ->
            "could not replay: #{e.__struct__}: #{e |> Exception.message() |> String.slice(0, 120)}"
        end

      cfg.say.(
        "  #{file} (turn #{flag.turn}, #{flag.step}); bot did: #{inspect(flag.did)}; now: #{text}"
      )
    end

    :ok
  end

  @doc "Every flag as `{file, flag}`, oldest first."
  def flags do
    case File.ls(dir()) do
      {:ok, files} ->
        for f <- Enum.sort(files), String.ends_with?(f, ".etf") do
          {f, dir() |> Path.join(f) |> File.read!() |> :erlang.binary_to_term()}
        end

      _ ->
        []
    end
  end

  @doc "The decisions `agent` makes from the first of the flag's entries to the end of its step, in words."
  def replay(%{entries: [first | _]}, agent) do
    p = first.decision.player
    opts = [deck: first.bot.deck, opponent_deck: first.bot.opponent_deck] ++ agent
    module = Doppelgang.Trophy.module(opts)
    config = module.init(p, opts)

    first.state
    |> fill()
    |> walk(p, {module, config}, first.turn, first.step, [])
    |> Enum.reverse()
    |> Enum.join("; ")
  end

  # A flag saved by an older engine lacks the fields added since, and has its cards as read then.
  defp fill(state), do: state |> State.upgrade() |> State.reread()

  defp walk(state, p, {module, config}, turn, step, acc) do
    d = Doppelgang.decision(state)

    if d == nil or d.player != p or state.turn != turn or state.step != step or length(acc) > 30 do
      acc
    else
      view = Doppelgang.view(state, p)
      {action, config} = module.choose(view, d, config)

      if d.kind == :priority and action == :pass do
        acc
      else
        {:ok, next} = Doppelgang.act(state, action)
        text = "#{d.kind}: #{describe(view, action)}"

        walk(
          next,
          p,
          {module, config},
          turn,
          step,
          if(d.kind == :pay, do: acc, else: [text | acc])
        )
      end
    end
  end

  defp describe(view, action) when is_tuple(action) do
    action |> Tuple.to_list() |> Enum.map(&name(view, &1)) |> Enum.join(" ")
  end

  defp describe(_view, action), do: inspect(action)

  defp name(view, id) when is_integer(id) do
    zones =
      view.hand ++
        view.battlefield ++
        view.stack ++ Enum.flat_map(view.players, fn {_, pl} -> pl.graveyard end)

    case Enum.find(zones, &(&1.id == id)) do
      nil -> to_string(id)
      o -> o.card.name
    end
  end

  defp name(_view, x), do: inspect(x)
end
