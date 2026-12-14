defmodule Doppelgang.Card do
  @moduledoc """
  A card's rules: its types and abilities. Cards are added one at a time as
  the engine learns to play them; asking for any other card raises.
  """

  defstruct [:name, supertypes: [], types: [], subtypes: [], abilities: []]

  @type t :: %__MODULE__{}
  @type ability :: %{kind: :mana, cost: [:tap], add: %{atom => pos_integer}}

  @cards %{
    "Forest" => %{supertypes: [:basic], types: [:land], subtypes: [:forest]}
  }

  # 305.6: each basic land type gives its land "{T}: Add [mana]".
  @basic_land_mana %{forest: :G}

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
