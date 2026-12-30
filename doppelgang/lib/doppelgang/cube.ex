defmodule Doppelgang.Cube do
  @moduledoc """
  The pauper cube (`priv/cube.txt`; a cube's list has the copies of a card and its name on
  each line, `1 Lightning Bolt` or `100 Ornithopter`, or as deck sites export it,
  `Doppelgang.CardName.line/1`), and what
  drafting and deck building need to know about a card: whether it's played
  as a land or a creature, the colours it commits a drafter to, and the
  colours of mana it helps a deck find.
  """

  alias Doppelgang.{Card, CardName}

  # The cubes to draft: the pauper cube, and others in `priv/cubes/` whose cards are still
  # being added to the engine (`cards/1` leaves out those it can't play yet).
  @cube_files [
    pauper: Path.expand("../../priv/cube.txt", __DIR__),
    on_a_stick: Path.expand("../../priv/cubes/on_a_stick.txt", __DIR__),
    ornithopters: Path.expand("../../priv/cubes/ornithopters.txt", __DIR__),
    vintage: Path.expand("../../priv/cubes/vintage.txt", __DIR__),
    vintage_august: Path.expand("../../priv/cubes/vintage_august.txt", __DIR__),
    peasant: Path.expand("../../priv/cubes/peasant.txt", __DIR__),
    peasant_december: Path.expand("../../priv/cubes/peasant_december.txt", __DIR__),
    temur: Path.expand("../../priv/cubes/temur.txt", __DIR__),
    final_fantasy_remastered:
      Path.expand("../../priv/cubes/final_fantasy_remastered.txt", __DIR__),
    duskmourn_remastered: Path.expand("../../priv/cubes/duskmourn_remastered.txt", __DIR__)
  ]
  @cube_names %{
    pauper: "the pauper cube",
    on_a_stick: "On a Stick",
    ornithopters: "100 Ornithopters",
    vintage: "Vintage Cube",
    vintage_august: "Vintage Cube (list of 15 August)",
    peasant: "Peasant Cube",
    peasant_december: "Peasant Cube (list of 6 December)",
    temur: "The Temur Cube",
    final_fantasy_remastered: "Final Fantasy Remastered",
    duskmourn_remastered: "Duskmourn Remastered"
  }

  # Lists of the same cube from different times: each is an environment of its own.
  @versions [[:vintage, :vintage_august], [:peasant, :peasant_december]]

  # `{copies, card's name, printed name}` for each line (`Doppelgang.CardName.line/1`).
  @lines Map.new(@cube_files, fn {cube, file} ->
           @external_resource file

           {cube,
            file
            |> File.read!()
            |> String.split("\n", trim: true)
            |> Enum.reject(&String.starts_with?(&1, "#"))
            |> Enum.map(fn line ->
              case CardName.line(line) do
                {_, _, _} = read ->
                  read

                :error ->
                  raise "#{file}: #{inspect(line)} needs a number of copies, such as \"1 #{line}\""
              end
            end)}
         end)

  @lists Map.new(@lines, fn {cube, lines} ->
           {cube, Enum.flat_map(lines, fn {n, name, _} -> List.duplicate(name, n) end)}
         end)

  @printed Map.new(@lines, fn {cube, lines} ->
             {cube,
              for({_, name, printed} <- lines, printed != name, into: %{}, do: {name, printed})}
           end)

  @names @lists.pauper

  @colours [:W, :U, :B, :R, :G]
  @basic_types %{"Plains" => :W, "Island" => :U, "Swamp" => :B, "Mountain" => :R, "Forest" => :G}

  @doc "The cubes there are, in the order to show them, as atoms for `names/1` and `cards/1`."
  def cubes, do: Keyword.keys(@cube_files)

  @doc "A cube's name to show a player."
  def title(cube), do: Map.fetch!(@cube_names, cube)

  @doc "The other lists of the same cube, each an environment of its own; `[]` for most."
  def other_versions(cube) do
    for versions <- @versions, cube in versions, other <- versions, other != cube, do: other
  end

  @doc "The cards `cube`'s list has under another name than their own: `%{card's name => printed name}`."
  def printed(cube), do: Map.get(@printed, cube, %{})

  @doc "The pauper cube's card names, one per copy."
  def names, do: @names

  @doc "A cube's card names, one per copy, whether or not the engine plays them yet."
  def names(cube), do: Map.fetch!(@lists, cube)

  @doc "The pauper cube's cards, one `Doppelgang.Card` per copy."
  def cards, do: Enum.map(@names, &Card.get/1)

  @doc "A cube's cards the engine can play, one `Doppelgang.Card` per copy."
  def cards(cube) do
    known = MapSet.new(Card.known())
    for name <- names(cube), MapSet.member?(known, name), do: Card.get(name)
  end

  @doc """
  The cube named `name` (a string such as `"on_a_stick"`), or `:error` if there's no
  such cube.
  """
  def parse(name) when is_binary(name) do
    case Enum.find(cubes(), &(Atom.to_string(&1) == name)) do
      nil -> :error
      cube -> {:ok, cube}
    end
  end

  @doc "As `parse/1`, raising for a name that isn't a cube."
  def parse!(name) do
    case parse(name) do
      {:ok, cube} ->
        cube

      :error ->
        raise ArgumentError,
              "no cube #{inspect(name)}; the cubes are #{Enum.map_join(cubes(), ", ", &Atom.to_string/1)}"
    end
  end

  @doc """
  A cube's cards to draft (`cards/1`), repeated in order until there are at least
  `needed` when the engine plays fewer of them, as the web table's drafts do.
  """
  def pool(cube, needed \\ 8 * 3 * 15) do
    cards = cards(cube)

    if cards == [] or length(cards) >= needed,
      do: cards,
      else: cards |> Stream.cycle() |> Enum.take(needed)
  end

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
          key <- Map.keys(add),
          c <- Doppelgang.Mana.colours_of(key),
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
