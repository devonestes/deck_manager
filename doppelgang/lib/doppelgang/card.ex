defmodule Doppelgang.Card do
  @moduledoc """
  A card's rules: its types, mana cost and abilities. Cards are added one at
  a time as the engine learns to play them; asking for any other card raises.

  Mana costs are lists of symbols: a colour (`:W`, `:U`, `:B`, `:R`, `:G`) or
  an integer for generic mana, so {2}{R} is `[2, :R]`.

  A spell's effect is `%{targets: [requirement], effects: [effect]}`. Target
  requirements: `:any` (115.4) or `:spell`. Effects: `{:damage, amount, target_index}`
  and `{:counter, target_index}` (701.6).
  """

  defstruct [
    :name,
    supertypes: [],
    types: [],
    subtypes: [],
    mana_cost: [],
    abilities: [],
    spell: nil
  ]

  @type t :: %__MODULE__{}
  @type ability :: %{kind: :mana, cost: [:tap], add: %{atom => pos_integer}}

  @cards %{
    "Forest" => %{supertypes: [:basic], types: [:land], subtypes: [:forest]},
    "Island" => %{supertypes: [:basic], types: [:land], subtypes: [:island]},
    "Mountain" => %{supertypes: [:basic], types: [:land], subtypes: [:mountain]},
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

  # 305.6: each basic land type gives its land "{T}: Add [mana]".
  @basic_land_mana %{forest: :G, island: :U, mountain: :R}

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

  @doc """
  What a card is for, judged by what it does rather than its name: `:land`,
  `:counter` (counters a spell), `:burn` (deals damage) or `:other`.
  """
  def role(%__MODULE__{} = card) do
    effects = if card.spell, do: Enum.map(card.spell.effects, &elem(&1, 0)), else: []

    cond do
      land?(card) -> :land
      :counter in effects -> :counter
      :damage in effects -> :burn
      true -> :other
    end
  end

  def instant?(%__MODULE__{types: types}), do: :instant in types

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
