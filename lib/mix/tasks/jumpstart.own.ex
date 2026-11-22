defmodule Mix.Tasks.Jumpstart.Own do
  @shortdoc "Mark Jumpstart packs as owned (or not)"

  @moduledoc """
  Sets the `owned` column in `jumpstart/packs.csv`.

      mix jumpstart.own J22 "Blink 1" "Dragons 2" Unicorns
      mix jumpstart.own TLE "Adept 1"            # matches "Adept (1)"
      mix jumpstart.own J22 "Blink 1" --remove   # no longer owned

  Set codes: #{DeckManager.Jumpstart.sets() |> Enum.map(&elem(&1, 0)) |> Enum.join(", ")}.
  """

  use Mix.Task

  alias DeckManager.Jumpstart

  @impl Mix.Task
  def run(args) do
    {opts, rest, _} = OptionParser.parse(args, strict: [remove: :boolean])

    case rest do
      [set | [_ | _] = names] ->
        owned? = not Keyword.get(opts, :remove, false)
        {changed, unmatched} = Jumpstart.set_owned(set, names, owned?)
        verb = if owned?, do: "owned", else: "not owned"

        Enum.each(changed, &Mix.shell().info("#{&1["set"]} #{&1["name"]} → #{verb}"))

        Enum.each(
          unmatched,
          &Mix.shell().error("No #{String.upcase(set)} list named #{inspect(&1)}")
        )

      _ ->
        Mix.shell().error("usage: mix jumpstart.own <SET> <list name>... [--remove]")
    end
  end
end
