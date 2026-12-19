defmodule Doppelgang.CardSet do
  @moduledoc """
  A retail set to draft from boosters, as the publisher collates them. A set's file
  (`priv/sets/<set>.txt`) holds one booster type's published configuration (derived from
  MTGJSON's `booster` data, the Play Booster for sets that have one):

      booster|play
      variant|788|common=7,foil=1,land=1,rareMythicWithShowcase=1,uncommon=3,wildcard=1
      sheet|common|plain|false
      card|Aegis Turtle|1

  A `variant` is one way a pack is made up, with its weight and how many cards it takes
  from each sheet; a `sheet` is a pool of cards with a weight each (the sheet's flags are
  foil or plain, and whether it balances colours). A pack (`pack/2`) picks a variant by
  weight, then draws each sheet's count of cards by weight, never the same card twice in a
  pack.

  Foil only marks a card (a foil sheet's cards play as the ordinary cards), and colour
  balancing isn't applied (`balanceColors` is false in every set so far). Cards the engine
  can't play yet are left out of the sheets when the set is loaded (`load/3`); a slot whose
  sheet then has no card left is drawn from the set's other sheets' cards instead, and
  `skipped` counts the cards left out. A booster that names a card by one of its faces
  (MTGJSON lists a prepare card by its spell face) holds the whole card.
  """

  alias Doppelgang.Card

  defstruct [:id, :title, :booster, variants: [], sheets: %{}, total: 0, skipped: 0]

  @type t :: %__MODULE__{}

  @doc """
  Reads a set file's text: `%{booster: type, variants: [{weight, %{sheet => count}}],
  sheets: %{sheet => [{name, weight}]}}`.
  """
  def parse(text) do
    text
    |> String.split("\n", trim: true)
    |> Enum.reject(&String.starts_with?(&1, "#"))
    |> Enum.reduce({%{booster: nil, variants: [], sheets: %{}}, nil}, fn line, {acc, sheet} ->
      case String.split(line, "|") do
        ["booster", type] ->
          {%{acc | booster: type}, sheet}

        ["variant", weight, contents] ->
          counts =
            Map.new(String.split(contents, ","), fn pair ->
              [name, n] = String.split(pair, "=")
              {name, String.to_integer(n)}
            end)

          {%{acc | variants: acc.variants ++ [{String.to_integer(weight), counts}]}, sheet}

        ["sheet", name | _flags] ->
          {%{acc | sheets: Map.put(acc.sheets, name, [])}, name}

        ["card", name, weight] ->
          {update_in(acc.sheets[sheet], &(&1 ++ [{name, String.to_integer(weight)}])), sheet}
      end
    end)
    |> elem(0)
  end

  @doc """
  A set from a parsed file (`parse/1`), keeping the cards the engine can play. `known` is
  the names it can (default `Doppelgang.Card.known/0`).
  """
  def load(id, title, parsed, known \\ Card.known()) do
    known = MapSet.new(known)
    names = parsed.sheets |> Enum.flat_map(fn {_, cards} -> Enum.map(cards, &elem(&1, 0)) end)
    all = names |> Enum.uniq()
    ready = Enum.filter(all, &(MapSet.member?(known, &1) or Card.face?(&1)))
    cards = Map.new(ready, &{&1, &1 |> Card.get() |> Card.whole()})

    sheets =
      Map.new(parsed.sheets, fn {sheet, entries} ->
        {sheet,
         for({name, w} <- entries, Map.has_key?(cards, name), do: {Map.fetch!(cards, name), w})}
      end)

    %__MODULE__{
      id: id,
      title: title,
      booster: parsed.booster,
      variants: parsed.variants,
      sheets: sheets,
      total: length(all),
      skipped: length(all) - length(ready)
    }
  end

  @doc "The set's playable cards, one each."
  def cards(%__MODULE__{sheets: sheets}) do
    sheets |> Map.values() |> List.flatten() |> Enum.map(&elem(&1, 0)) |> Enum.uniq_by(& &1.name)
  end

  @doc "Cards in a pack (the first variant's; every variant of a set has as many)."
  def pack_size(%__MODULE__{variants: [{_, counts} | _]}),
    do: counts |> Map.values() |> Enum.sum()

  @doc "A booster: `{cards, rng}` from the `:rand` state."
  def pack(%__MODULE__{variants: variants} = set, rng) do
    {counts, rng} = weighted(variants, &elem(&1, 0), rng)
    {_, counts} = counts

    others = fn sheet ->
      for({name, entries} <- set.sheets, name != sheet, entry <- entries, do: entry)
    end

    Enum.reduce(Enum.sort(counts), {[], rng}, fn {sheet, n}, {pack, rng} ->
      Enum.reduce(1..n, {pack, rng}, fn _, {pack, rng} ->
        open = Enum.reject(set.sheets[sheet], fn {card, _} -> in_pack?(pack, card) end)

        open =
          if open == [],
            do: Enum.reject(others.(sheet), fn {card, _} -> in_pack?(pack, card) end),
            else: open

        if open == [] do
          {pack, rng}
        else
          {{card, _}, rng} = weighted(open, &elem(&1, 1), rng)
          {pack ++ [card], rng}
        end
      end)
    end)
  end

  defp in_pack?(pack, card), do: Enum.any?(pack, &(&1.name == card.name))

  defp weighted(items, weight, rng) do
    total = items |> Enum.map(weight) |> Enum.sum()
    {x, rng} = :rand.uniform_s(total, rng)

    {chosen, _} =
      Enum.reduce_while(items, x, fn item, left ->
        if left <= weight.(item), do: {:halt, {item, 0}}, else: {:cont, left - weight.(item)}
      end)

    {chosen, rng}
  end

  @doc "`count` boosters, `{packs, rng}`."
  def packs(%__MODULE__{} = set, count, rng),
    do: Enum.map_reduce(1..count, rng, fn _, rng -> pack(set, rng) end)
end
