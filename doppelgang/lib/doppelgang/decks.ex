defmodule Doppelgang.Decks do
  @moduledoc """
  The two-colour decks: one for each of the ten pairs of colours. Each is
  11 of each of its two basic lands and 19 of each colour's card:

    * white: Plains and Savannah Lions
    * blue: Island and Counterspell
    * black: Swamp and Duress
    * red: Mountain and Lightning Bolt
    * green: Forest and Grizzly Bears

  Decks are named by their colours in WUBRG order: "WU", "WB", ... "RG".
  """

  @colours [
    {"W", "Plains", "Savannah Lions"},
    {"U", "Island", "Counterspell"},
    {"B", "Swamp", "Duress"},
    {"R", "Mountain", "Lightning Bolt"},
    {"G", "Forest", "Grizzly Bears"}
  ]

  @lands 11
  @spells 19

  @doc "Every deck's name, in WUBRG order."
  def names do
    for {{a, _, _}, i} <- Enum.with_index(@colours),
        {b, _, _} <- Enum.drop(@colours, i + 1),
        do: a <> b
  end

  @doc "The decklist (60 card names) for a deck name such as \"UR\"."
  @spec get(String.t()) :: [String.t()]
  def get(name) do
    unless name in names(), do: raise(ArgumentError, "no deck called #{inspect(name)}")

    for letter <- String.graphemes(name),
        {^letter, land, spell} <- @colours,
        {card, n} <- [{land, @lands}, {spell, @spells}],
        _ <- 1..n,
        do: card
  end

  @doc "Every deck, by name."
  def all, do: Map.new(names(), &{&1, get(&1)})
end
