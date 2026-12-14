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

  `random/1` builds a random deck from the whole card pool instead, for
  testing the engine and training agents on decks nobody designed.
  """

  alias Doppelgang.Card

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

  @basics %{W: "Plains", U: "Island", B: "Swamp", R: "Mountain", G: "Forest"}

  @doc """
  A random 60-card deck from a seed: two random colours, 24 basic lands
  split by how many coloured symbols the spells need, and 36 spells drawn
  from every nonland card those colours can cast (colourless ones too), at
  most four of each unless the pool is too small for that. Returns
  `{colours, decklist}`, `colours` like `"BG"`. Pass `pool:` to choose from
  particular cards.
  """
  def random(seed, opts \\ []) do
    rng = :rand.seed_s(:exsss, {seed, 7, 11})
    {pair, rng} = shuffle([:W, :U, :B, :R, :G], rng)

    colours =
      pair
      |> Enum.take(2)
      |> Enum.sort_by(&Enum.find_index([:W, :U, :B, :R, :G], fn c -> c == &1 end))

    pool =
      for name <- Keyword.get_lazy(opts, :pool, &Card.known/0),
          card = Card.get(name),
          not Card.land?(card),
          Enum.all?(Card.coloured_symbols(card), &(&1 in colours)),
          do: name

    copies = max(4, ceil(36 / max(length(pool), 1)))
    {candidates, _rng} = shuffle(Enum.flat_map(Enum.sort(pool), &List.duplicate(&1, copies)), rng)
    spells = Enum.take(candidates, 36)

    symbols = Enum.flat_map(spells, &Card.coloured_symbols(Card.get(&1)))
    first = Enum.count(symbols, &(&1 == hd(colours)))
    total = max(length(symbols), 1)
    first_lands = if symbols == [], do: 12, else: min(max(round(24 * first / total), 4), 20)
    [a, b] = colours

    lands =
      List.duplicate(@basics[a], first_lands) ++ List.duplicate(@basics[b], 24 - first_lands)

    {Enum.map_join(colours, &Atom.to_string/1), lands ++ spells}
  end

  defp shuffle(list, rng) do
    {keyed, rng} =
      Enum.map_reduce(list, rng, fn x, rng ->
        {k, rng} = :rand.uniform_s(rng)
        {{k, x}, rng}
      end)

    {keyed |> Enum.sort() |> Enum.map(&elem(&1, 1)), rng}
  end
end
