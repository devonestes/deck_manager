defmodule Doppelgang.TrophyDecks do
  @moduledoc """
  Human-built decks that went 7 wins in a 17lands Premier Draft, saved per set in
  `priv/trophy_decks/<set>.txt` (`mix doppelgang.trophy_decks`), to play the bot with decks
  known to be good. Data from 17lands.com, CC BY 4.0.

  The file: comment lines start with `#`; each deck is a `deck|name` line followed by
  `count card` lines.
  """

  alias Doppelgang.CardName

  @doc "The file holding `set`'s trophy decks."
  def path(set), do: Path.join([:code.priv_dir(:doppelgang), "trophy_decks", "#{set}.txt"])

  @doc "`set`'s trophy decks as `{name, cards}` (card names, basics included); [] without a file."
  def list(set) do
    key = {__MODULE__, set}

    case :persistent_term.get(key, nil) do
      nil ->
        decks = if File.exists?(path(set)), do: set |> path() |> File.read!() |> parse(), else: []
        :persistent_term.put(key, decks)
        decks

      decks ->
        decks
    end
  end

  @doc "The deck named `name` in `set`, or nil."
  def get(set, name) do
    case List.keyfind(list(set), name, 0) do
      {_, cards} -> cards
      nil -> nil
    end
  end

  @doc "Parses the file's text into `{name, cards}`."
  def parse(text) do
    text
    |> String.split("\n", trim: true)
    |> Enum.reject(&String.starts_with?(&1, "#"))
    |> Enum.reduce([], fn
      "deck|" <> name, decks ->
        [{name, []} | decks]

      line, [{name, cards} | rest] ->
        [count, card] = String.split(line, " ", parts: 2)
        [{name, cards ++ List.duplicate(CardName.resolve(card), String.to_integer(count))} | rest]
    end)
    |> Enum.reverse()
  end

  @doc "The file's text for `decks` (`{name, cards}`)."
  def format(decks) do
    body =
      Enum.map(decks, fn {name, cards} ->
        lines =
          cards
          |> Enum.frequencies()
          |> Enum.sort_by(fn {card, n} -> {-n, card} end)
          |> Enum.map(fn {card, n} -> "#{n} #{card}" end)

        Enum.join(["deck|" <> name | lines], "\n")
      end)

    Enum.join(["# Trophy decks from 17lands.com Premier Draft, CC BY 4.0" | body], "\n\n") <> "\n"
  end
end
