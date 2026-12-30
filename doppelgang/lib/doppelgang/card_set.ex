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
  weight, then draws each sheet's count of cards by weight, never the same card twice from a
  sheet. Two sheets can give the same card, as in a real pack whose foil is also one of its
  commons.

  A sheet that balances colours (`true`) gives at least one card of each colour. Its cards
  carry their colour identity, `card|Kami's Flare|4|R` (nothing for a land). One card of each
  colour is drawn first and the others by weights that make up for it, so each card is still
  as likely as its weight says (as in the simulator MTGJSON's data comes from).

  Foil only marks a card (a foil sheet's cards play as the ordinary cards). Cards the engine
  can't play yet are left out of the sheets when the set is loaded (`load/3`); a slot whose
  sheet then has no card left is drawn from the set's other sheets' cards instead, and
  `skipped` counts the cards left out. A booster that names a card by one of its faces
  (MTGJSON lists a prepare card by its spell face) holds the whole card.
  """

  alias Doppelgang.{Card, CardName}

  defstruct [
    :id,
    :title,
    :booster,
    variants: [],
    sheets: %{},
    balanced: %{},
    total: 0,
    skipped: 0
  ]

  @type t :: %__MODULE__{}

  @colours ["W", "U", "B", "R", "G"]

  @doc """
  Reads a set file's text: `%{booster: type, variants: [{weight, %{sheet => count}}],
  sheets: %{sheet => [{name, weight}]}, balanced: %{sheet => %{name => colour identity}}}`.
  """
  def parse(text) do
    text
    |> String.split("\n", trim: true)
    |> Enum.reject(&String.starts_with?(&1, "#"))
    |> Enum.reduce({%{booster: nil, variants: [], sheets: %{}, balanced: %{}}, nil}, fn line,
                                                                                        {acc,
                                                                                         sheet} ->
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

        ["sheet", name | flags] ->
          acc = put_in(acc.sheets[name], [])
          {if(List.last(flags) == "true", do: put_in(acc.balanced[name], %{}), else: acc), name}

        ["card", name, weight | identity] ->
          name = CardName.resolve(name)
          acc = update_in(acc.sheets[sheet], &(&1 ++ [{name, String.to_integer(weight)}]))

          {if(acc.balanced[sheet],
             do: put_in(acc.balanced[sheet][name], List.first(identity) || ""),
             else: acc
           ), sheet}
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
    ready = Enum.filter(all, &MapSet.member?(known, &1))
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
      balanced: parsed.balanced,
      total: length(all),
      skipped: length(all) - length(ready)
    }
  end

  @doc "The set's playable cards, one each."
  def cards(%__MODULE__{sheets: sheets}) do
    sheets |> Map.values() |> List.flatten() |> Enum.map(&elem(&1, 0)) |> Enum.uniq_by(& &1.name)
  end

  @doc "How many of each playable card `packs` boosters hold on average: `%{name => copies}`."
  def expected(%__MODULE__{variants: variants, sheets: sheets}, packs \\ 24) do
    all = variants |> Enum.map(&elem(&1, 0)) |> Enum.sum()

    for {weight, counts} <- variants,
        {sheet, count} <- counts,
        cards = Map.get(sheets, sheet, []),
        total = cards |> Enum.map(&elem(&1, 1)) |> Enum.sum(),
        {card, w} <- cards,
        reduce: %{} do
      acc ->
        n = packs * weight / all * count * w / total
        Map.update(acc, card.name, n, &(&1 + n))
    end
  end

  @doc "Cards in a pack (the first variant's; every variant of a set has as many)."
  def pack_size(%__MODULE__{variants: [{_, counts} | _]}),
    do: counts |> Map.values() |> Enum.sum()

  @doc "A booster: `{cards, rng}` from the `:rand` state."
  def pack(%__MODULE__{variants: variants} = set, rng) do
    {counts, rng} = weighted(variants, &elem(&1, 0), rng)
    {_, counts} = counts

    Enum.reduce(Enum.sort(counts), {[], rng}, fn {sheet, n}, {pack, rng} ->
      {cards, rng} = first_of_each_colour(set, sheet, n, rng)
      {weigh, left} = {rebalance(set, sheet, n, cards), n - length(cards)}

      {cards, rng} =
        Enum.reduce(List.duplicate(weigh, left), {cards, rng}, fn weigh, {cards, rng} ->
          draw(set, sheet, weigh, cards, pack, rng)
        end)

      {pack ++ cards, rng}
    end)
  end

  # One more card of the sheet, not one it already gave; from the other sheets' cards the pack
  # doesn't have when the sheet has none left.
  defp draw(set, sheet, weigh, cards, pack, rng) do
    open = for {card, _} = entry <- set.sheets[sheet], not in?(cards, card), do: weigh.(entry)
    open = Enum.filter(open, fn {_, weight} -> weight > 0 end)

    open =
      if open == [],
        do:
          for(
            {name, entries} <- set.sheets,
            name != sheet,
            {card, _} = entry <- entries,
            not in?(pack ++ cards, card),
            do: entry
          ),
        else: open

    if open == [] do
      {cards, rng}
    else
      {{card, _}, rng} = weighted(open, &elem(&1, 1), rng)
      {cards ++ [card], rng}
    end
  end

  # A balanced sheet's guaranteed cards, one of each colour; none from another sheet, or from
  # one that can't be balanced: too few cards drawn, or a colour so rare that a guaranteed
  # card of it would be too many (when the engine can't play the others yet).
  defp first_of_each_colour(set, sheet, n, rng) do
    if balances?(set, sheet, n) do
      Enum.reduce(@colours, {[], rng}, fn colour, {cards, rng} ->
        entries = Enum.filter(set.sheets[sheet], &(identity(set, sheet, &1) == colour))
        {{card, _}, rng} = weighted(entries, &elem(&1, 1), rng)
        {cards ++ [card], rng}
      end)
    else
      {[], rng}
    end
  end

  defp balances?(set, sheet, n) do
    set.balanced[sheet] != nil and n > length(@colours) and
      Enum.all?(@colours, &(colour_weight(set, sheet, &1) * n >= total_weight(set, sheet))) and
      total_weight(set, sheet) > 0
  end

  # The weights of the cards after the guaranteed ones. Of `n` cards a colour with weight `w`
  # of `total` should give `n * w / total`, one of which it gave already: `n * w - total` is
  # left, spread over its cards by their weights (all times `w` of the colour, to stay whole).
  defp rebalance(_set, _sheet, _n, []), do: & &1

  defp rebalance(set, sheet, n, _guaranteed) do
    total = total_weight(set, sheet)
    weights = Map.new(@colours, &{&1, colour_weight(set, sheet, &1)})
    scale = weights |> Map.values() |> Enum.product()

    fn {card, w} = entry ->
      case weights[identity(set, sheet, entry)] do
        nil -> {card, w * n * scale}
        colour -> {card, div(w * (n * colour - total) * scale, colour)}
      end
    end
  end

  defp identity(set, sheet, {card, _}), do: set.balanced[sheet][card.name]

  defp total_weight(set, sheet),
    do: set.sheets[sheet] |> Enum.map(&elem(&1, 1)) |> Enum.sum()

  defp colour_weight(set, sheet, colour) do
    for({_, w} = e <- set.sheets[sheet], identity(set, sheet, e) == colour, do: w) |> Enum.sum()
  end

  defp in?(cards, card), do: Enum.any?(cards, &(&1.name == card.name))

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
