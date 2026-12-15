defmodule Doppelgang.Decks do
  @moduledoc """
  The two-colour decks, one for each of the ten pairs of colours, named by
  their colours in WUBRG order: "WU", "WB", ... "RG".

  `get/1` gives the constructed decks: four copies of each spell (nine or
  ten different ones), and a mana base of four of the pair's dual land,
  four of its fetch land (the one that finds both its basic land types),
  sometimes four of another fetch land that finds one of them (and so the
  dual), and basics split by how many coloured symbols the spells need.
  `build/3` makes such a deck from a list of spells.

  `starter/1` gives the first ten decks the engine played: 11 of each of
  the two basic lands and 19 of each colour's card (Savannah Lions,
  Counterspell, Duress, Lightning Bolt, Grizzly Bears). The Forge
  comparison was run with these.

  `cube/1` gives 40-card decks from the pauper cube: 23 cards, one of
  each, and 17 basics. Their cards were chosen from the cube for needing as
  few rules as possible, weighing how well each did in Forge's simulated
  drafts of the cube.

  `random/1` builds a random deck from the whole card pool instead, for
  testing the engine and training agents on decks nobody designed.
  """

  alias Doppelgang.Card

  @order [:W, :U, :B, :R, :G]
  @basics %{W: "Plains", U: "Island", B: "Swamp", R: "Mountain", G: "Forest"}
  @types %{W: :plains, U: :island, B: :swamp, R: :mountain, G: :forest}

  @duals %{
    "WU" => "Tundra",
    "UB" => "Underground Sea",
    "BR" => "Badlands",
    "RG" => "Taiga",
    "WG" => "Savannah",
    "WB" => "Scrubland",
    "UR" => "Volcanic Island",
    "BG" => "Bayou",
    "WR" => "Plateau",
    "UG" => "Tropical Island"
  }

  @fetches %{
    "WU" => "Flooded Strand",
    "UB" => "Polluted Delta",
    "BR" => "Bloodstained Mire",
    "RG" => "Wooded Foothills",
    "WG" => "Windswept Heath",
    "WB" => "Marsh Flats",
    "UR" => "Scalding Tarn",
    "BG" => "Verdant Catacombs",
    "WR" => "Arid Mesa",
    "UG" => "Misty Rainforest"
  }

  @decks %{
    "WU" => [
      {"Savannah Lions", 4},
      {"Youthful Knight", 4},
      {"Accorder Paladin", 4},
      {"Attended Knight", 4},
      {"Serra Angel", 4},
      {"Swords to Plowshares", 4},
      {"Counterspell", 4},
      {"Wind Drake", 4},
      {"Prodigal Sorcerer", 4},
      {"Tundra", 4},
      {"Flooded Strand", 4},
      {"Plains", 10},
      {"Island", 6}
    ],
    "WB" => [
      {"Savannah Lions", 4},
      {"Youthful Knight", 4},
      {"Accorder Paladin", 4},
      {"Attended Knight", 4},
      {"Swords to Plowshares", 4},
      {"Vampire Nighthawk", 4},
      {"Murder", 4},
      {"Disfigure", 4},
      {"Serra Angel", 4},
      {"Scrubland", 4},
      {"Marsh Flats", 4},
      {"Plains", 9},
      {"Swamp", 7}
    ],
    "WR" => [
      {"Savannah Lions", 4},
      {"Youthful Knight", 4},
      {"Accorder Paladin", 4},
      {"Attended Knight", 4},
      {"Swords to Plowshares", 4},
      {"Lightning Bolt", 4},
      {"Shock", 4},
      {"Flametongue Kavu", 4},
      {"Boggart Brute", 4},
      {"Plateau", 4},
      {"Arid Mesa", 4},
      {"Plains", 9},
      {"Mountain", 7}
    ],
    "WG" => [
      {"Savannah Lions", 4},
      {"Youthful Knight", 4},
      {"Accorder Paladin", 4},
      {"Attended Knight", 4},
      {"Swords to Plowshares", 4},
      {"Llanowar Elves", 4},
      {"Giant Growth", 4},
      {"Ambush Viper", 4},
      {"Serra Angel", 4},
      {"Savannah", 4},
      {"Windswept Heath", 4},
      {"Plains", 11},
      {"Forest", 5}
    ],
    "UB" => [
      {"Counterspell", 4},
      {"Prodigal Sorcerer", 4},
      {"Wind Drake", 4},
      {"Vampire Nighthawk", 4},
      {"Murder", 4},
      {"Disfigure", 4},
      {"Royal Assassin", 4},
      {"Typhoid Rats", 4},
      {"Gravedigger", 4},
      {"Underground Sea", 4},
      {"Polluted Delta", 4},
      {"Island", 5},
      {"Swamp", 11}
    ],
    "UR" => [
      {"Counterspell", 4},
      {"Prodigal Sorcerer", 4},
      {"Wind Drake", 4},
      {"Lightning Bolt", 4},
      {"Shock", 4},
      {"Flametongue Kavu", 4},
      {"Boggart Brute", 4},
      {"Mogg Fanatic", 4},
      {"Unsummon", 4},
      {"Volcanic Island", 4},
      {"Scalding Tarn", 4},
      {"Island", 8},
      {"Mountain", 8}
    ],
    "UG" => [
      {"Counterspell", 4},
      {"Prodigal Sorcerer", 4},
      {"Wind Drake", 4},
      {"Llanowar Elves", 4},
      {"Grizzly Bears", 4},
      {"Ambush Viper", 4},
      {"Giant Growth", 4},
      {"Elvish Visionary", 4},
      {"Colossal Dreadmaw", 4},
      {"Tropical Island", 4},
      {"Misty Rainforest", 4},
      {"Island", 6},
      {"Forest", 10}
    ],
    "BR" => [
      {"Lightning Bolt", 4},
      {"Shock", 4},
      {"Flametongue Kavu", 4},
      {"Boggart Brute", 4},
      {"Vampire Nighthawk", 4},
      {"Murder", 4},
      {"Disfigure", 4},
      {"Typhoid Rats", 4},
      {"Mogg Fanatic", 4},
      {"Badlands", 4},
      {"Bloodstained Mire", 4},
      {"Swamp", 9},
      {"Mountain", 7}
    ],
    "BG" => [
      {"Vampire Nighthawk", 4},
      {"Murder", 4},
      {"Disfigure", 4},
      {"Typhoid Rats", 4},
      {"Llanowar Elves", 4},
      {"Grizzly Bears", 4},
      {"Ambush Viper", 4},
      {"Giant Growth", 4},
      {"Gravedigger", 4},
      {"Bayou", 4},
      {"Verdant Catacombs", 4},
      {"Swamp", 10},
      {"Forest", 6}
    ],
    "RG" => [
      {"Lightning Bolt", 4},
      {"Shock", 4},
      {"Flametongue Kavu", 4},
      {"Boggart Brute", 4},
      {"Llanowar Elves", 4},
      {"Grizzly Bears", 4},
      {"Ambush Viper", 4},
      {"Giant Growth", 4},
      {"Mogg Fanatic", 4},
      {"Taiga", 4},
      {"Wooded Foothills", 4},
      {"Mountain", 9},
      {"Forest", 7}
    ]
  }

  @starter_colours [
    {"W", "Plains", "Savannah Lions"},
    {"U", "Island", "Counterspell"},
    {"B", "Swamp", "Duress"},
    {"R", "Mountain", "Lightning Bolt"},
    {"G", "Forest", "Grizzly Bears"}
  ]

  # 40-card singleton decks from the pauper cube: 23 spells and 17 basics.
  @cube %{
    "WU" => {
      [
        "Cloudkin Seer",
        "Consider",
        "Doomed Traveler",
        "Elite Vanguard",
        "Faerie Seer",
        "Filigree Familiar",
        "Gideon's Lawkeeper",
        "Imperial Oath",
        "Inspiring Overseer",
        "Man-o'-War",
        "Mist Raven",
        "Murmuring Mystic",
        "Perilous Myr",
        "Preordain",
        "Raise the Alarm",
        "Repulse",
        "Rhox Veteran",
        "Savannah Lions",
        "Serum Visionary",
        "Stormfront Pegasus",
        "Sunlance",
        "Territorial Hammerskull",
        "Wild Rose Rebellion"
      ],
      [{"Plains", 8}, {"Island", 9}]
    },
    "WB" => {
      [
        "Cast Down",
        "Cut Down",
        "Disfigure",
        "Doom Blade",
        "Doomed Traveler",
        "Duress",
        "Elite Vanguard",
        "Filigree Familiar",
        "Gideon's Lawkeeper",
        "Go for the Throat",
        "Gurmag Angler",
        "Imperial Oath",
        "Inspiring Overseer",
        "Liliana's Specter",
        "Perilous Myr",
        "Raise the Alarm",
        "Rhox Veteran",
        "Savannah Lions",
        "Stormfront Pegasus",
        "Sunlance",
        "Territorial Hammerskull",
        "Vampire Sovereign",
        "Wreckage Wickerfolk"
      ],
      [{"Plains", 8}, {"Swamp", 9}]
    },
    "WR" => {
      [
        "Aether Chaser",
        "Beetleback Chief",
        "Doomed Traveler",
        "Elite Vanguard",
        "Filigree Familiar",
        "Flame Slash",
        "Galvanic Discharge",
        "Gideon's Lawkeeper",
        "Hordeling Outburst",
        "Imperial Oath",
        "Incinerate",
        "Inspiring Overseer",
        "Lightning Bolt",
        "Lightning Strike",
        "Perilous Myr",
        "Raise the Alarm",
        "Rhox Veteran",
        "Savannah Lions",
        "Stormfront Pegasus",
        "Sunlance",
        "Territorial Hammerskull",
        "Thriving Grubs",
        "Warship Scout"
      ],
      [{"Plains", 8}, {"Mountain", 9}]
    },
    "WG" => {
      [
        "Doomed Traveler",
        "Elite Vanguard",
        "Elvish Mystic",
        "Faithful Watchdog",
        "Filigree Familiar",
        "Flesh Burrower",
        "Giant Growth",
        "Gideon's Lawkeeper",
        "Hooting Mandrills",
        "Imperial Oath",
        "Inspiring Overseer",
        "Llanowar Elves",
        "Llanowar Visionary",
        "Lys Alana Informant",
        "Owlbear",
        "Perilous Myr",
        "Raise the Alarm",
        "Rhox Veteran",
        "Savannah Lions",
        "Snakeskin Veil",
        "Stormfront Pegasus",
        "Sunlance",
        "Territorial Hammerskull"
      ],
      [{"Plains", 9}, {"Forest", 8}]
    },
    "UB" => {
      [
        "Baleful Strix",
        "Cast Down",
        "Cloudkin Seer",
        "Cut Down",
        "Disfigure",
        "Doom Blade",
        "Duress",
        "Faerie Seer",
        "Filigree Familiar",
        "Go for the Throat",
        "Gravedigger",
        "Gurmag Angler",
        "Liliana's Specter",
        "Man-o'-War",
        "Mist Raven",
        "Murmuring Mystic",
        "Perilous Myr",
        "Preordain",
        "Repulse",
        "Serum Visionary",
        "Vampire Sovereign",
        "Wild Rose Rebellion",
        "Wreckage Wickerfolk"
      ],
      [{"Island", 8}, {"Swamp", 9}]
    },
    "UR" => {
      [
        "Aether Chaser",
        "Beetleback Chief",
        "Cloudkin Seer",
        "Faerie Seer",
        "Filigree Familiar",
        "Flame Slash",
        "Galvanic Discharge",
        "Goblin Motivator",
        "Hordeling Outburst",
        "Incinerate",
        "Lightning Bolt",
        "Lightning Strike",
        "Man-o'-War",
        "Mist Raven",
        "Murmuring Mystic",
        "Perilous Myr",
        "Preordain",
        "Repulse",
        "Searing Spear",
        "Serum Visionary",
        "Thriving Grubs",
        "Warship Scout",
        "Wild Rose Rebellion"
      ],
      [{"Island", 7}, {"Mountain", 10}]
    },
    "UG" => {
      [
        "Cloudkin Seer",
        "Consider",
        "Elvish Mystic",
        "Faerie Seer",
        "Filigree Familiar",
        "Flesh Burrower",
        "Giant Growth",
        "Hooting Mandrills",
        "Llanowar Elves",
        "Llanowar Visionary",
        "Lys Alana Informant",
        "Man-o'-War",
        "Mist Raven",
        "Murmuring Mystic",
        "Owlbear",
        "Perilous Myr",
        "Preordain",
        "Repulse",
        "Serum Visionary",
        "Serum Visions",
        "Snakeskin Veil",
        "Treasure Cruise",
        "Wild Rose Rebellion"
      ],
      [{"Island", 10}, {"Forest", 7}]
    },
    "BR" => {
      [
        "Aether Chaser",
        "Beetleback Chief",
        "Cast Down",
        "Cut Down",
        "Disfigure",
        "Doom Blade",
        "Filigree Familiar",
        "Flame Slash",
        "Galvanic Discharge",
        "Go for the Throat",
        "Goblin Motivator",
        "Gravedigger",
        "Gurmag Angler",
        "Guttersnipe",
        "Hordeling Outburst",
        "Lightning Bolt",
        "Lightning Strike",
        "Liliana's Specter",
        "Perilous Myr",
        "Thriving Grubs",
        "Vampire Sovereign",
        "Warship Scout",
        "Wreckage Wickerfolk"
      ],
      [{"Swamp", 8}, {"Mountain", 9}]
    },
    "BG" => {
      [
        "Cast Down",
        "Cut Down",
        "Disfigure",
        "Doom Blade",
        "Duress",
        "Elvish Mystic",
        "Filigree Familiar",
        "Flesh Burrower",
        "Giant Growth",
        "Go for the Throat",
        "Gravedigger",
        "Grim Bauble",
        "Gurmag Angler",
        "Hooting Mandrills",
        "Liliana's Specter",
        "Llanowar Elves",
        "Llanowar Visionary",
        "Lys Alana Informant",
        "Owlbear",
        "Perilous Myr",
        "Snakeskin Veil",
        "Vampire Sovereign",
        "Wreckage Wickerfolk"
      ],
      [{"Swamp", 10}, {"Forest", 7}]
    },
    "RG" => {
      [
        "Aether Chaser",
        "Beetleback Chief",
        "Elvish Mystic",
        "Filigree Familiar",
        "Flame Slash",
        "Flesh Burrower",
        "Galvanic Discharge",
        "Giant Growth",
        "Goblin Motivator",
        "Hooting Mandrills",
        "Hordeling Outburst",
        "Incinerate",
        "Lightning Bolt",
        "Lightning Strike",
        "Llanowar Elves",
        "Llanowar Visionary",
        "Lys Alana Informant",
        "Owlbear",
        "Perilous Myr",
        "Searing Spear",
        "Snakeskin Veil",
        "Thriving Grubs",
        "Warship Scout"
      ],
      [{"Mountain", 10}, {"Forest", 7}]
    }
  }

  @doc """
  The pauper cube decklist (40 card names) for a deck name such as "UR":
  23 cards from the cube, one of each, and 17 basics.
  """
  def cube(name) do
    {spells, lands} = Map.fetch!(@cube, name)
    spells ++ expand(lands)
  end

  @doc "Every deck's name, in WUBRG order."
  def names do
    for {a, i} <- Enum.with_index(@order),
        b <- Enum.drop(@order, i + 1),
        do: Atom.to_string(a) <> Atom.to_string(b)
  end

  @doc "The constructed decklist (60 card names) for a deck name such as \"UR\"."
  @spec get(String.t()) :: [String.t()]
  def get(name) do
    check!(name)
    expand(Map.fetch!(@decks, name))
  end

  @doc "The constructed decklist as `[{card, copies}]`."
  def list(name) do
    check!(name)
    Map.fetch!(@decks, name)
  end

  @doc "Every constructed deck, by name."
  def all, do: Map.new(names(), &{&1, get(&1)})

  @doc "The starter decklist for a deck name: 11 + 11 basics and 19 + 19 of two cards."
  def starter(name) do
    check!(name)

    for letter <- String.graphemes(name),
        {^letter, land, spell} <- @starter_colours,
        {card, n} <- [{land, 11}, {spell, 19}],
        _ <- 1..n,
        do: card
  end

  @doc """
  A deck of colours `name` (such as "WU") with four of each of `spells`
  and the rest lands: four of the dual land, four of the fetch land, four
  of another fetch land if `extra_fetch: true`, and basics split by the
  coloured symbols in the spells (at least two of each). Returns
  `[{card, copies}]`.
  """
  def build(name, spells, opts \\ []) do
    check!(name)
    Enum.map(spells, &{&1, 4}) ++ mana_base(name, spells, 60 - 4 * length(spells), opts)
  end

  defp mana_base(name, spells, lands, opts) do
    [a, b] = colours(name)
    fetches = [@fetches[name]] ++ if(opts[:extra_fetch], do: [extra_fetch(name)], else: [])
    basics = lands - 4 - 4 * length(fetches)
    first = split(basics, spells, a)

    [{@duals[name], 4}] ++
      Enum.map(fetches, &{&1, 4}) ++
      Enum.reject([{@basics[a], first}, {@basics[b], basics - first}], &(elem(&1, 1) == 0))
  end

  # How many of `basics` are the first colour's: its share of the spells' coloured
  # symbols, at least two of each.
  defp split(basics, spells, a) do
    symbols = Enum.flat_map(spells, &Card.coloured_symbols(Card.get(&1)))
    share = if symbols == [], do: 0.5, else: Enum.count(symbols, &(&1 == a)) / length(symbols)
    basics |> Kernel.*(share) |> round() |> max(2) |> min(basics - 2)
  end

  @doc "The pair's dual land."
  def dual(name), do: Map.fetch!(@duals, name)

  @doc "The pair's fetch land, which finds both its basic land types."
  def fetch(name), do: Map.fetch!(@fetches, name)

  @doc """
  The other fetch land a deck plays, if it plays two: of those that find
  one of its basic land types (and so its dual land), the first by name.
  """
  def extra_fetch(name) do
    types = name |> colours() |> Enum.map(&@types[&1])

    @fetches
    |> Enum.reject(fn {pair, _} -> pair == name end)
    |> Enum.map(&elem(&1, 1))
    |> Enum.filter(fn fetch -> fetch_types(fetch) |> Enum.any?(&(&1 in types)) end)
    |> Enum.min()
  end

  defp fetch_types(fetch) do
    for %{effects: effects} <- Card.get(fetch).abilities,
        {:search_land, %{types: types}, _to} <- effects,
        type <- types,
        do: type
  end

  @doc "The colours of a deck name, as atoms."
  def colours(name), do: name |> String.graphemes() |> Enum.map(&String.to_existing_atom/1)

  @doc "A decklist as `[{card, copies}]` turned into 60 names."
  def expand(list), do: for({card, n} <- list, _ <- 1..n//1, do: card)

  defp check!(name) do
    unless name in names(), do: raise(ArgumentError, "no deck called #{inspect(name)}")
  end

  @doc """
  A random 60-card deck from a seed: two random colours, 24 lands, and 36
  spells drawn from every nonland card those colours can cast (colourless
  ones too), at most four of each unless the pool is too small for that.
  Half the decks have only basic lands, split by how many coloured symbols
  the spells need; the other half the constructed decks' mana base (dual,
  fetch land, basics). Returns `{colours, decklist}`, `colours` like
  `"BG"`. Pass `pool:` to choose from particular cards.
  """
  def random(seed, opts \\ []) do
    rng = :rand.seed_s(:exsss, {seed, 7, 11})
    {pair, rng} = shuffle(@order, rng)

    colours =
      pair
      |> Enum.take(2)
      |> Enum.sort_by(&Enum.find_index(@order, fn c -> c == &1 end))

    pool =
      for name <- Keyword.get_lazy(opts, :pool, &Card.known/0),
          card = Card.get(name),
          not Card.land?(card),
          Enum.all?(Card.coloured_symbols(card), &(&1 in colours)),
          do: name

    copies = max(4, ceil(36 / max(length(pool), 1)))
    {candidates, rng} = shuffle(Enum.flat_map(Enum.sort(pool), &List.duplicate(&1, copies)), rng)
    spells = Enum.take(candidates, 36)
    name = Enum.map_join(colours, &Atom.to_string/1)
    {u, _rng} = :rand.uniform_s(rng)

    lands =
      if u < 0.5 do
        [a, b] = colours
        first = split(24, spells, a) |> max(4) |> min(20)
        List.duplicate(@basics[a], first) ++ List.duplicate(@basics[b], 24 - first)
      else
        expand(mana_base(name, spells, 24, []))
      end

    {name, lands ++ spells}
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
