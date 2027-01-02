defmodule Mix.Tasks.Doppelgang.CheckInputs do
  @shortdoc "Looks for choices of an environment that the networks' inputs can't tell apart"
  @moduledoc """
  Plays practice games with a set's or cube's cards and reports, for every kind of decision and the worst first, how often
  legal options with different results have the same inputs, with cards as examples (`Doppelgang.InputCheck`).

      mix doppelgang.check_inputs <environment> [--games 24] [--minutes 10] [--workers 2] [--seed 1] [--out FILE]

      mix doppelgang.check_inputs <environment> --audit [--known] [--out FILE]

  With `--audit` it looks at what the inputs read instead (`Doppelgang.InputAudit`): each field of an object, a player, the state and an
  effect, and each term of the cards (`--known`: of all the engine knows), is changed in turn to see which inputs change; then the same of the
  networks before the game (picks, building, hands and so on, `Doppelgang.InputAudit.Before`). `--before` does only the latter.

  No game begins after `--minutes`, and one is looked at for a minute at most. Cards that go wrong are listed at the end; they stop nothing.
  """
  use Mix.Task

  alias Doppelgang.{Environment, InputAudit, InputCheck}

  @impl true
  def run(args) do
    {opts, [name], _} =
      OptionParser.parse(args,
        strict: [
          games: :integer,
          minutes: :float,
          workers: :integer,
          seed: :integer,
          audit: :boolean,
          known: :boolean,
          before: :boolean,
          out: :string
        ]
      )

    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:doppelgang)
    Doppelgang.MemoryWatchdog.ensure_started()

    env = Environment.parse!(name)

    cards = if opts[:known], do: [cards: :known], else: []

    text =
      cond do
        opts[:before] ->
          before(env, opts, cards)

        opts[:audit] ->
          game =
            env
            |> InputAudit.of(Keyword.take(opts, [:games, :seed]) ++ cards)
            |> InputAudit.text()

          game <> "\n\n" <> before(env, opts, cards)

        true ->
          env |> InputCheck.run(opts) |> InputCheck.text()
      end

    Mix.shell().info(text)
    if file = opts[:out], do: File.write!(file, text <> "\n")
  end

  defp before(env, opts, cards),
    do:
      env
      |> InputAudit.Before.of(Keyword.take(opts, [:seed]) ++ cards)
      |> InputAudit.Before.text()
end
