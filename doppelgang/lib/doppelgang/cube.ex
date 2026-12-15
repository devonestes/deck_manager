defmodule Doppelgang.Cube do
  @moduledoc """
  The pauper cube (`priv/cube.txt`, one card name per line), and what
  drafting and deck building need to know about a card: whether it's played
  as a land or a creature, the colours it commits a drafter to, and the
  colours of mana it helps a deck find.
  """

  alias Doppelgang.Card

  @external_resource cube_file = Path.expand("../../priv/cube.txt", __DIR__)
  @names cube_file
         |> File.read!()
         |> String.split("\n", trim: true)
         |> Enum.reject(&String.starts_with?(&1, "#"))

  @colours [:W, :U, :B, :R, :G]
  @basic_types %{"Plains" => :W, "Island" => :U, "Swamp" => :B, "Mountain" => :R, "Forest" => :G}

  @doc "The cube's card names, one per copy."
  def names, do: @names

  @doc "The cube's cards, one `Doppelgang.Card` per copy."
  def cards, do: Enum.map(@names, &Card.get/1)

  @doc "Whether the card is played as a land."
  def land?(%Card{} = card), do: Card.land?(card)

  def creature?(%Card{} = card), do: Card.creature?(card)

  @doc """
  The colours a card commits a drafter to: its colours, or for a land the
  colours of mana it can make or fetch.
  """
  def colours(%Card{} = card) do
    if land?(card), do: land_colours(card), else: Card.colours(card)
  end

  @doc """
  The colours of mana a card helps a deck find. Lands of two or more colours
  give those; a card that makes mana of any colour, fetches a basic land
  card or makes Treasure gives all five. Everything else gives `[]`.
  """
  def fixing(%Card{} = card) do
    text = card.text || ""

    cond do
      text =~
          ~r/mana of (any|the chosen) color|search your library for [^.]*basic land card|Treasure token/i ->
        @colours

      land?(card) and length(land_colours(card)) >= 2 ->
        land_colours(card)

      true ->
        []
    end
  end

  # What its mana abilities make, and the basic land types it can search for (the
  # Landscapes: "Search your library for a basic Swamp, Mountain, or Forest card").
  defp land_colours(card) do
    made =
      for %{kind: :mana, add: add} <- Card.abilities(card),
          colour <- Map.keys(add),
          c <- if(colour == :any, do: @colours, else: [colour]),
          c in @colours,
          do: c

    fetched =
      for [type] <-
            Regex.scan(~r/\b(Plains|Island|Swamp|Mountain|Forest)\b/, card.text || "",
              capture: :all_but_first
            ),
          do: @basic_types[type]

    Enum.filter(@colours, &(&1 in made or &1 in fetched))
  end
end
