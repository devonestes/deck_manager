defmodule Mix.Tasks.DoppelgangWeb.Flags do
  @shortdoc "List the bot moves flagged at the table, and what the bot does there now"

  @moduledoc """
      mix doppelgang_web.flags

  For every move flagged at the table (`DoppelgangWeb.Flags`): when it was, what the bot
  did, the note, and what the bot does now in the same position, with the code as it is.
  A changed answer is marked.
  """

  use Mix.Task

  @impl Mix.Task
  def run(_args) do
    Mix.Task.run("app.config")
    Application.ensure_all_started(:doppelgang)
    flags = DoppelgangWeb.Flags.all()

    answers =
      for {file, flag} <- flags do
        now = DoppelgangWeb.Flags.replay(flag)
        mark = if now == flag.did, do: "  same", else: "* changed"

        Mix.shell().info("""
        #{file}  (#{flag.bot_name}, turn #{flag.turn}, #{flag.step})
          then: #{flag.did}
          now:  #{now}#{mark |> then(&"  #{&1}")}
          note: #{if flag.note == "", do: "-", else: flag.note}
        """)

        now != flag.did
      end

    changed = Enum.count(answers, & &1)
    Mix.shell().info("#{length(flags)} flagged moves, #{changed} answered differently now")
  end
end
