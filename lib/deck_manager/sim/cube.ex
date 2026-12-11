defmodule DeckManager.Sim.Cube do
  @moduledoc """
  Loads a cube list under `decks/` as `%Card{}` structs ready for simulated
  drafts, and names cards the way Forge's deck files expect.

  Some printings carry a flavor name that isn't the card's Oracle name
  (Universes Beyond "alternate names"); `@aliases` maps those back so Scryfall
  and Forge both recognise them.
  """

  alias DeckManager.{Card, Pool, Scryfall, Tagger}

  @aliases %{
    "Endwalker" => "Brainstorm",
    "Wild Rose Rebellion" => "Counterspell"
  }

  # Forge indexes split-style cards by their full "A // B" name and every other
  # multi-faced card (adventure, transform, MDFC, ...) by its front face.
  @full_name_layouts ~w(split aftermath fuse)

  @doc """
  The cube's cards, one struct per copy. Returns `{cards, missing}` where
  `missing` lists names Scryfall couldn't resolve (they're left out of drafts).
  """
  def load(list_name) do
    index = Scryfall.by_name()
    tags = Tagger.load_tags()

    {found, missing} =
      list_name
      |> Pool.read()
      |> Enum.flat_map(fn %{name: name, count: count} ->
        List.duplicate(Map.get(@aliases, name, name), count)
      end)
      |> Enum.split_with(&Map.has_key?(index, &1))

    cards = Enum.map(found, fn name -> %{index[name] | tags: Map.get(tags, name)} end)
    {cards, Enum.uniq(missing)}
  end

  @doc "The name to write in a Forge `.dck` file."
  def forge_name(%Card{layout: layout, name: name}) when layout in @full_name_layouts, do: name
  def forge_name(%Card{name: name}), do: name |> String.split(" // ") |> hd()

  @doc "Whether the card is played as a land (an MDFC with a spell front is not)."
  def land?(%Card{type_line: type_line}) do
    (type_line || "") |> String.split(" // ") |> hd() |> String.contains?("Land")
  end

  def creature?(%Card{type_line: type_line}) do
    (type_line || "") |> String.split(" // ") |> hd() |> String.contains?("Creature")
  end

  @all_colors ~w(W U B R G)

  @doc """
  The colors of mana a card helps a deck find. Multicolor lands give their
  identity (duals, bouncelands, the three-color Landscapes); "any color" lands,
  basic-land fetchers (Escape Tunnel, Rampant Growth effects) and Treasure
  makers give all five. Everything else gives `[]`.
  """
  def fixing(%Card{} = card) do
    text = card.oracle_text || ""
    identity = card.color_identity || []

    cond do
      text =~
          ~r/mana of (any|the chosen) color|search your library for [^.]*basic land card|Treasure token/i ->
        @all_colors

      land?(card) and length(identity) >= 2 ->
        identity

      true ->
        []
    end
  end

  @doc """
  The colors a card commits a drafter to: its casting colors, or for a land the
  colors of mana it makes (its color identity).
  """
  def colors(%Card{} = card) do
    if land?(card), do: card.color_identity || [], else: card.colors || []
  end
end
