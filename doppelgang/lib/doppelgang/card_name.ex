defmodule Doppelgang.CardName do
  @moduledoc """
  The names on a list of cards, whatever they were printed as. A card may be printed under
  another name than its own (Astral Titan is Primeval Titan): `priv/other_names.txt` has those,
  a line each, and `resolve/1` gives the card's. The engine only knows cards by their own names,
  so whatever reads a list of names resolves them.
  """

  @file_ Path.expand("../../priv/other_names.txt", __DIR__)
  @external_resource @file_

  @others @file_
          |> File.read!()
          |> String.split("\n", trim: true)
          |> Enum.reject(&String.starts_with?(&1, "#"))
          |> Map.new(fn line ->
            [printed, name] = String.split(line, "|")
            {String.downcase(printed), name}
          end)

  @doc "The printed names that are not the card's own, in lower case, with the card's: `%{printed => name}`."
  def others, do: @others

  @doc """
  The card's own name for a name on a list: as it is, unless it is another name of a card (upper
  and lower case don't matter in those).
  """
  def resolve(name), do: Map.get(@others, String.downcase(name), name)

  @doc """
  Reads a line of a list: `{copies, card's name, printed name}`, or `:error`. The line is
  `1 Lightning Bolt`, or as deck sites export it, with the printing after it and both faces of a
  card with two: `1 Life / Death (DMR) 216` (a card is known by its first face).
  """
  def line(line) do
    with {n, " " <> rest} when n > 0 <- Integer.parse(line) do
      printed =
        rest
        |> String.replace(~r/ \([A-Z0-9]+\)( \S+)?( \*[A-Z]\*)?\s*$/, "")
        |> String.split(~r{ //? }, parts: 2)
        |> hd()
        |> String.trim()

      {n, resolve(printed), printed}
    else
      _ -> :error
    end
  end
end
