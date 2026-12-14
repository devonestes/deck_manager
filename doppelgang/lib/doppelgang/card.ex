defmodule Doppelgang.Card do
  @moduledoc """
  A card's rules: its types, mana cost and abilities. Cards are added one at
  a time as the engine learns to play them; asking for any other card raises.

  Mana costs are lists of symbols: a colour (`:W`, `:U`, `:B`, `:R`, `:G`) or
  an integer for generic mana, so {2}{R} is `[2, :R]`.

  Creatures have `power` and `toughness`; a creature spell has no effects,
  it becomes a permanent when it resolves (608.3). `keywords` are the
  keyword abilities printed on a card (702), such as `:flying`; see
  `Doppelgang.Characteristics` for what each does.

  An instant or sorcery's effect is `%{targets: [requirement], effects: [effect]}`.
  Target requirements: `:any` (115.4: a creature or a player here), `:spell`
  or `:opponent`. Effects, applied in order:

    * `{:damage, amount, target_index}`
    * `{:counter, target_index}` (701.6)
    * `{:reveal_hand, target_index}`: that player reveals their hand
    * `{:choose_discard, target_index, :noncreature_nonland}`: the spell's
      controller chooses such a card from that player's hand, and they
      discard it
  """

  defstruct [
    :name,
    supertypes: [],
    types: [],
    subtypes: [],
    mana_cost: [],
    abilities: [],
    spell: nil,
    power: nil,
    toughness: nil,
    keywords: []
  ]

  @type t :: %__MODULE__{}
  @type ability :: %{kind: :mana, cost: [:tap], add: %{atom => pos_integer}}

  @cards %{
    "Plains" => %{supertypes: [:basic], types: [:land], subtypes: [:plains]},
    "Island" => %{supertypes: [:basic], types: [:land], subtypes: [:island]},
    "Swamp" => %{supertypes: [:basic], types: [:land], subtypes: [:swamp]},
    "Mountain" => %{supertypes: [:basic], types: [:land], subtypes: [:mountain]},
    "Forest" => %{supertypes: [:basic], types: [:land], subtypes: [:forest]},
    "Savannah Lions" => %{
      types: [:creature],
      subtypes: [:cat],
      mana_cost: [:W],
      power: 2,
      toughness: 1
    },
    "Grizzly Bears" => %{
      types: [:creature],
      subtypes: [:bear],
      mana_cost: [1, :G],
      power: 2,
      toughness: 2
    },
    "Duress" => %{
      types: [:sorcery],
      mana_cost: [:B],
      spell: %{
        targets: [:opponent],
        effects: [{:reveal_hand, 0}, {:choose_discard, 0, :noncreature_nonland}]
      }
    },
    "Lightning Bolt" => %{
      types: [:instant],
      mana_cost: [:R],
      spell: %{targets: [:any], effects: [{:damage, 3, 0}]}
    },
    "Counterspell" => %{
      types: [:instant],
      mana_cost: [:U, :U],
      spell: %{targets: [:spell], effects: [{:counter, 0}]}
    }
  }

  # Creatures whose only abilities are keywords (702):
  # {name, types, subtypes, mana cost, power, toughness, keywords}.
  @creatures [
    {"Serra Angel", [:creature], [:angel], [3, :W, :W], 4, 4, [:flying, :vigilance]},
    {"Wind Drake", [:creature], [:drake], [2, :U], 2, 2, [:flying]},
    {"Giant Spider", [:creature], [:spider], [3, :G], 2, 4, [:reach]},
    {"Typhoid Rats", [:creature], [:rat], [:B], 1, 1, [:deathtouch]},
    {"Raging Goblin", [:creature], [:goblin, :berserker], [:R], 1, 1, [:haste]},
    {"Wall of Wood", [:creature], [:wall], [:G], 0, 3, [:defender]},
    {"Boggart Brute", [:creature], [:goblin, :warrior], [2, :R], 3, 2, [:menace]},
    {"Youthful Knight", [:creature], [:human, :knight], [1, :W], 2, 1, [:first_strike]},
    {"Fencing Ace", [:creature], [:human, :soldier], [1, :W], 1, 1, [:double_strike]},
    {"Colossal Dreadmaw", [:creature], [:dinosaur], [4, :G, :G], 6, 6, [:trample]},
    {"Vampire Nighthawk", [:creature], [:vampire, :shaman], [1, :B, :B], 2, 3,
     [:flying, :deathtouch, :lifelink]},
    {"Darksteel Myr", [:artifact, :creature], [:myr], [3], 0, 1, [:indestructible]},
    {"Gladecover Scout", [:creature], [:elf, :scout], [:G], 1, 1, [:hexproof]},
    {"Ambush Viper", [:creature], [:snake], [1, :G], 2, 1, [:flash, :deathtouch]}
  ]

  @cards Map.merge(
           @cards,
           Map.new(@creatures, fn {name, types, subtypes, cost, power, toughness, keywords} ->
             {name,
              %{
                types: types,
                subtypes: subtypes,
                mana_cost: cost,
                power: power,
                toughness: toughness,
                keywords: keywords
              }}
           end)
         )

  # 305.6: each basic land type gives its land "{T}: Add [mana]".
  @basic_land_mana %{plains: :W, island: :U, swamp: :B, mountain: :R, forest: :G}

  @doc "The rules for the card with this name."
  @spec get(String.t()) :: t
  def get(name) do
    case @cards do
      %{^name => attrs} -> struct!(__MODULE__, Map.put(attrs, :name, name))
      _ -> raise ArgumentError, "the engine has no rules for #{inspect(name)} yet"
    end
  end

  @doc "Names of every card the engine can play."
  def known, do: Map.keys(@cards)

  def land?(%__MODULE__{types: types}), do: :land in types

  def creature?(%__MODULE__{types: types}), do: :creature in types
  def artifact?(%__MODULE__{types: types}), do: :artifact in types
  def instant?(%__MODULE__{types: types}), do: :instant in types
  def sorcery?(%__MODULE__{types: types}), do: :sorcery in types

  @doc "110.4: lands, creatures, artifacts, enchantments, planeswalkers and battles are permanents."
  def permanent?(%__MODULE__{types: types}),
    do: Enum.any?(types, &(&1 in [:land, :creature, :artifact, :enchantment]))

  @doc "The target requirements of a spell, if it has any."
  def targets(%__MODULE__{spell: nil}), do: []
  def targets(%__MODULE__{spell: spell}), do: spell.targets

  @doc """
  What a card is for, judged by what it does rather than its name: `:land`,
  `:creature`, `:counter` (counters a spell), `:burn` (deals damage),
  `:discard` (makes the opponent discard) or `:other`.
  """
  def role(%__MODULE__{} = card) do
    effects = if card.spell, do: Enum.map(card.spell.effects, &elem(&1, 0)), else: []

    cond do
      land?(card) -> :land
      creature?(card) -> :creature
      :counter in effects -> :counter
      :damage in effects -> :burn
      :choose_discard in effects -> :discard
      true -> :other
    end
  end

  @doc "The colours of mana in a cost, one entry per coloured symbol."
  def coloured_symbols(%__MODULE__{mana_cost: cost}), do: Enum.filter(cost, &is_atom/1)

  @doc "Mana value (202.3): the total amount of mana in the cost."
  def mana_value(%__MODULE__{mana_cost: cost}),
    do: Enum.sum(for symbol <- cost, do: if(is_integer(symbol), do: symbol, else: 1))

  @doc "All abilities, intrinsic ones from basic land types first."
  @spec abilities(t) :: [ability]
  def abilities(%__MODULE__{} = card) do
    intrinsic =
      for type <- card.subtypes, Map.has_key?(@basic_land_mana, type) do
        %{kind: :mana, cost: [:tap], add: %{@basic_land_mana[type] => 1}}
      end

    intrinsic ++ card.abilities
  end
end
