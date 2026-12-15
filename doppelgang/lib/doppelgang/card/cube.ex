defmodule Doppelgang.Card.Cube do
  @moduledoc """
  Cards from the pauper cube (`decks/pauper_cube.txt`), in the same shape
  as the cards in `Doppelgang.Card`, which merges them in at compile time.

  They're added deck by deck: these are the cards of the ten cube decks
  (`Doppelgang.Decks.cube/1`), chosen to need as few new rules as possible.
  """

  @doc "Card attributes by name, as `Doppelgang.Card` keeps them."
  def cards do
    %{
      # Creatures whose only abilities are keywords.
      "Elite Vanguard" => creature([:W], 2, 1, [:human, :soldier]),
      "Warship Scout" => creature([:R], 2, 1, [:human, :scout]),
      "Stormfront Pegasus" => creature([1, :W], 2, 1, [:pegasus], [:flying]),

      # Mana creatures.
      "Elvish Mystic" => creature([:G], 1, 1, [:elf, :druid], [], [], [mana(:G)]),
      "Llanowar Visionary" =>
        creature([2, :G], 2, 2, [:elf, :druid], [], [enters([], [{:draw, 1, :you}])], [mana(:G)]),

      # Creatures with triggered abilities.
      "Baleful Strix" =>
        [:U, :B]
        |> creature(1, 1, [:bird], [:flying, :deathtouch], [enters([], [{:draw, 1, :you}])])
        |> Map.put(:types, [:artifact, :creature]),
      "Beetleback Chief" =>
        creature([2, :R, :R], 2, 2, [:goblin, :warrior], [], [
          enters([], [{:create_tokens, 2, "Goblin"}])
        ]),
      "Cloudkin Seer" =>
        creature([2, :U], 2, 1, [:elemental, :wizard], [:flying], [
          enters([], [{:draw, 1, :you}])
        ]),
      "Filigree Familiar" =>
        [3]
        |> creature(2, 2, [:fox], [], [
          enters([], [{:gain_life, 2, :you}]),
          %{when: :dies, targets: [], effects: [{:draw, 1, :you}]}
        ])
        |> Map.put(:types, [:artifact, :creature]),
      "Inspiring Overseer" =>
        creature([2, :W], 2, 1, [:angel, :cleric], [:flying], [
          enters([], [{:gain_life, 1, :you}, {:draw, 1, :you}])
        ]),
      "Man-o'-War" =>
        creature([2, :U], 2, 2, [:jellyfish], [], [
          enters([:creature], [{:return_to_hand, 0}])
        ]),
      "Mist Raven" =>
        creature([2, :U, :U], 2, 2, [:bird], [:flying], [
          enters([:creature], [{:return_to_hand, 0}])
        ]),
      "Owlbear" =>
        creature([3, :G, :G], 4, 4, [:bird, :bear], [:trample], [
          enters([], [{:draw, 1, :you}])
        ]),
      "Vampire Sovereign" =>
        creature([3, :B, :B], 3, 4, [:vampire, :noble], [:flying], [
          enters([:opponent], [{:lose_life, 3, 0}, {:gain_life, 3, :you}])
        ]),
      "Liliana's Specter" =>
        creature([1, :B, :B], 2, 1, [:specter], [:flying], [
          enters([], [{:discard, 1, :each_opponent}])
        ]),
      "Faithful Watchdog" =>
        [:G, :W]
        |> creature(0, 0, [:dog], [:vigilance])
        |> Map.put(:enters_with, %{p1p1: 3}),
      "Guttersnipe" =>
        creature([2, :R], 2, 2, [:goblin, :shaman], [], [
          cast_spell([{:damage, 2, :each_opponent}])
        ]),
      "Murmuring Mystic" =>
        creature([3, :U], 1, 5, [:human, :wizard], [], [
          cast_spell([{:create_tokens, 1, "Bird Illusion"}])
        ]),

      # Looking at the top of the library: scry (701.22) and surveil (701.25).
      "Faerie Seer" =>
        creature([:U], 1, 1, [:faerie, :wizard], [:flying], [enters([], [{:scry, 2, :you}])]),
      "Serum Visionary" =>
        creature([2, :U], 2, 2, [:vedalken, :wizard], [], [
          enters([], [{:draw, 1, :you}, {:scry, 2, :you}])
        ]),
      "Lys Alana Informant" =>
        creature([1, :G], 3, 1, [:elf, :scout], [], [
          enters([], [{:surveil, 1, :you}]),
          %{when: :dies, targets: [], effects: [{:surveil, 1, :you}]}
        ]),
      "Wreckage Wickerfolk" =>
        [1, :B]
        |> creature(1, 3, [:scarecrow], [:flying], [enters([], [{:surveil, 2, :you}])])
        |> Map.put(:types, [:artifact, :creature]),
      "Grim Bauble" => %{
        types: [:artifact],
        mana_cost: [:B],
        triggers: [enters([{:creature, [{:controller, :opponent}]}], [{:pump, -2, -2, 0}])],
        abilities: [
          %{
            kind: :activated,
            cost: [{:mana, [2, :B]}, :tap, :sacrifice],
            targets: [],
            effects: [{:surveil, 2, :you}]
          }
        ]
      },
      "Preordain" => spell([:sorcery], [:U], [], [{:scry, 2, :you}, {:draw, 1, :you}]),
      "Serum Visions" => spell([:sorcery], [:U], [], [{:draw, 1, :you}, {:scry, 2, :you}]),
      "Consider" => spell([:instant], [:U], [], [{:surveil, 1, :you}, {:draw, 1, :you}]),
      "Imperial Oath" =>
        spell([:sorcery], [5, :W], [], [{:create_tokens, 3, "Samurai"}, {:scry, 3, :you}]),

      # Delve (702.66).
      "Gurmag Angler" => creature([6, :B], 5, 5, [:zombie, :fish], [:delve]),
      "Hooting Mandrills" => creature([5, :G], 4, 4, [:ape], [:delve, :trample]),
      "Treasure Cruise" =>
        [:sorcery]
        |> spell([7, :U], [], [{:draw, 3, :you}])
        |> Map.put(:keywords, [:delve]),

      # Energy (122.1f).
      "Thriving Grubs" =>
        creature([1, :R], 2, 1, [:gremlin], [], [
          enters([], [{:get_energy, 2, :you}]),
          attacks([], [{:may_pay_energy, 2, [{:put_counters, :p1p1, 1, :source}]}])
        ]),
      "Aether Chaser" =>
        creature([1, :R], 2, 1, [:human, :artificer], [:first_strike], [
          enters([], [{:get_energy, 2, :you}]),
          attacks([], [{:may_pay_energy, 2, [{:create_tokens, 1, "Servo"}]}])
        ]),
      "Galvanic Discharge" =>
        spell([:instant], [:R], [:creature], [
          {:get_energy, 3, :you},
          {:pay_any_energy, {:damage, :paid, 0}}
        ]),

      # Creatures with activated abilities.
      "Gideon's Lawkeeper" =>
        creature([:W], 1, 1, [:human, :soldier], [], [], [
          %{
            kind: :activated,
            cost: [{:mana, [:W]}, :tap],
            targets: [:creature],
            effects: [{:tap, 0}]
          }
        ]),
      "Goblin Motivator" =>
        creature([:R], 1, 1, [:goblin, :warrior], [], [], [
          %{
            kind: :activated,
            cost: [:tap],
            targets: [:creature],
            effects: [{:grant, [:haste], 0}]
          }
        ]),

      # Creatures whose abilities target only some creatures (`Doppelgang.Target`).
      "Territorial Hammerskull" =>
        creature([2, :W], 2, 3, [:dinosaur], [], [
          attacks([{:creature, [{:controller, :opponent}]}], [{:tap, 0}])
        ]),
      "Rhox Veteran" =>
        creature([3, :W], 2, 4, [:rhino, :soldier], [], [
          attacks([], [{:pump_attackers, 1, 0, :others}]),
          attacks([{:creature, [{:controller, :opponent}]}], [{:tap, 0}])
        ]),
      "Flesh Burrower" =>
        creature([1, :G], 2, 2, [:insect], [:deathtouch], [
          attacks([{:creature, [:another, {:controller, :you}]}], [{:grant, [:deathtouch], 0}])
        ]),

      # Instants and sorceries.
      "Flame Slash" => spell([:sorcery], [:R], [:creature], [{:damage, 4, 0}]),
      # "Can't be regenerated" does nothing yet: nothing regenerates.
      "Incinerate" => spell([:instant], [1, :R], [:any], [{:damage, 3, 0}]),
      "Lightning Strike" => spell([:instant], [1, :R], [:any], [{:damage, 3, 0}]),
      "Searing Spear" => spell([:instant], [1, :R], [:any], [{:damage, 3, 0}]),
      "Hordeling Outburst" => spell([:sorcery], [1, :R, :R], [], [{:create_tokens, 3, "Goblin"}]),
      "Repulse" =>
        spell([:instant], [2, :U], [:creature], [{:return_to_hand, 0}, {:draw, 1, :you}]),
      "Cast Down" =>
        spell([:instant], [1, :B], [{:creature, [{:not_supertype, :legendary}]}], [{:destroy, 0}]),
      "Cut Down" =>
        spell([:instant], [:B], [{:creature, [{:max_total_power_toughness, 5}]}], [{:destroy, 0}]),
      "Doom Blade" =>
        spell([:instant], [1, :B], [{:creature, [{:not_colour, :B}]}], [{:destroy, 0}]),
      "Go for the Throat" =>
        spell([:instant], [1, :B], [{:creature, [{:not_type, :artifact}]}], [{:destroy, 0}]),
      "Sunlance" =>
        spell([:sorcery], [:W], [{:creature, [{:not_colour, :W}]}], [{:damage, 3, 0}]),
      "Snakeskin Veil" =>
        spell([:instant], [:G], [{:creature, [{:controller, :you}]}], [
          {:put_counters, :p1p1, 1, 0},
          {:grant, [:hexproof], 0}
        ]),
      # The cube's Counterspell, under another name.
      "Wild Rose Rebellion" => spell([:instant], [:U, :U], [:spell], [{:counter, 0}])
    }
  end

  defp creature(cost, power, toughness, subtypes, keywords \\ [], triggers \\ [], abilities \\ []) do
    %{
      types: [:creature],
      subtypes: subtypes,
      mana_cost: cost,
      power: power,
      toughness: toughness,
      keywords: keywords,
      triggers: triggers,
      abilities: abilities
    }
  end

  defp spell(types, cost, targets, effects),
    do: %{types: types, mana_cost: cost, spell: %{targets: targets, effects: effects}}

  defp enters(targets, effects), do: %{when: :enters, targets: targets, effects: effects}

  defp cast_spell(effects),
    do: %{when: :you_cast_instant_or_sorcery, targets: [], effects: effects}

  defp attacks(targets, effects), do: %{when: :attacks, targets: targets, effects: effects}

  defp mana(colour), do: %{kind: :mana, cost: [:tap], add: %{colour => 1}}
end
