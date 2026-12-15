defmodule Doppelgang.Card do
  @moduledoc """
  A card's rules: its types, mana cost and abilities. Cards are added one at
  a time as the engine learns to play them; asking for any other card raises.

  Mana costs are lists of symbols: a colour (`:W`, `:U`, `:B`, `:R`, `:G`) or
  an integer for generic mana, so {2}{R} is `[2, :R]`.

  `abilities` are activated abilities (602): mana abilities (`kind: :mana`,
  605) and others (`kind: :activated`, see `Doppelgang.Activation`).

  Creatures have `power` and `toughness`; a creature spell has no effects,
  it becomes a permanent when it resolves (608.3). `keywords` are the
  keyword abilities printed on a card (702), such as `:flying`; see
  `Doppelgang.Characteristics` for what each does.

  `triggers` are its triggered abilities (603), each
  `%{when: event, targets: [requirement], effects: [effect]}` with effects
  as for spells below, plus `{:pump_attackers, power, toughness, :others}`
  (battle cry, 702.91). `when` is `:enters` ("when this enters", 603.6a),
  `:dies` ("when this dies", 603.6c, 603.10a), `:attacks` ("whenever this
  attacks", 508.3a), `:your_upkeep` ("at the beginning of your upkeep",
  503.1) or `:you_cast_instant_or_sorcery` ("whenever you cast an instant
  or sorcery spell"). Targets may also be `:creature_card_in_your_graveyard`.

  `enters_with` is counters a permanent enters with (614.1c), such as
  `%{p1p1: 3}`.

  An instant or sorcery's effect is `%{targets: [requirement], effects: [effect]}`.
  Target requirements are described in `Doppelgang.Target`. Effects, applied in
  order, where `target` is the index of one of the spell's targets and
  `who` is either such an index, `:you` (the spell's controller) or
  `:each_opponent` (not targeted):

    * `{:damage, amount, target}` (120)
    * `{:counter, target}` (701.6)
    * `{:reveal_hand, target}`: that player reveals their hand
    * `{:choose_discard, target, :noncreature_nonland}`: the spell's
      controller chooses such a card from that player's hand, and they
      discard it
    * `{:discard, n, who}`: that player discards `n` cards of their choice (701.9)
    * `{:draw, n, who}` (121), `{:gain_life, n, who}`, `{:lose_life, n, who}` (119)
    * `{:pump, power, toughness, target}`: the creature gets +power/+toughness
      until end of turn (611.2, layer 7c)
    * `{:grant, keywords, target}`: it gains those keywords until end of turn
    * `{:put_counters, :p1p1, n, target}`: +1/+1 counters on it (122)
    * `{:destroy, target}` (701.8), `{:exile, target}` (701.13),
      `{:return_to_hand, target}`: to its owner's hand
    * `{:tap, target}` (701.26)
    * `{:gain_life_equal_to_power, target}`: the creature's controller gains
      life equal to its power
    * `{:create_tokens, n, token}` (111): `token` names one of `tokens/0`
    * `{:scry, n, who}` (701.22), `{:surveil, n, who}` (701.25)
    * `{:get_energy, n, who}`: that player gets n energy counters (122.1f)
    * `{:may_pay_energy, n, effects}`: "you may pay n {E}. If you do,
      [effects]": its controller chooses, if they have that much energy
    * `{:pay_any_energy, effect}`: "you may pay any amount of {E}": its
      controller chooses how much, and `effect` happens with `:paid` in it
      standing for that amount, as in `{:damage, :paid, 0}`
    * `{:search_land, land_types}`: its controller searches their library
      for a land card with one of those land types, puts it onto the
      battlefield, then shuffles (701.19, fetch lands)

  Lands: the basics, the ten original dual lands (two basic land types
  each, so two mana abilities, 305.6) and the ten fetch lands.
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
    keywords: [],
    triggers: [],
    colours: nil,
    enters_with: %{}
  ]

  @type t :: %__MODULE__{}
  @type ability ::
          %{kind: :mana, cost: [:tap], add: %{atom => pos_integer}}
          | %{kind: :activated, cost: list, targets: list, effects: list}

  spell = fn types, cost, targets, effects ->
    %{types: types, mana_cost: cost, spell: %{targets: targets, effects: effects}}
  end

  creature = fn cost, power, toughness, subtypes, keywords, triggers ->
    %{
      types: [:creature],
      subtypes: subtypes,
      mana_cost: cost,
      power: power,
      toughness: toughness,
      keywords: keywords,
      triggers: triggers
    }
  end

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
    # Instants and sorceries with one-shot effects.
    "Shock" => spell.([:instant], [:R], [:any], [{:damage, 2, 0}]),
    "Lava Axe" => spell.([:sorcery], [4, :R], [:player], [{:damage, 5, 0}]),
    "Giant Growth" => spell.([:instant], [:G], [:creature], [{:pump, 3, 3, 0}]),
    "Disfigure" => spell.([:instant], [:B], [:creature], [{:pump, -2, -2, 0}]),
    "Jump" => spell.([:instant], [:U], [:creature], [{:grant, [:flying], 0}]),
    "Battlegrowth" => spell.([:instant], [:G], [:creature], [{:put_counters, :p1p1, 1, 0}]),
    "Murder" => spell.([:instant], [1, :B, :B], [:creature], [{:destroy, 0}]),
    # Exile, then its controller gains life equal to its power: the power it had as it
    # was exiled (608.2h), which is what it has just before.
    "Swords to Plowshares" =>
      spell.([:instant], [:W], [:creature], [{:gain_life_equal_to_power, 0}, {:exile, 0}]),
    "Unsummon" => spell.([:instant], [:U], [:creature], [{:return_to_hand, 0}]),
    "Pressure Point" => spell.([:instant], [1, :W], [:creature], [{:tap, 0}, {:draw, 1, :you}]),
    "Divination" => spell.([:sorcery], [2, :U], [], [{:draw, 2, :you}]),
    "Sign in Blood" =>
      spell.([:sorcery], [:B, :B], [:player], [{:draw, 2, 0}, {:lose_life, 2, 0}]),
    "Angel's Mercy" => spell.([:instant], [2, :W, :W], [], [{:gain_life, 7, :you}]),
    "Raise the Alarm" => spell.([:instant], [1, :W], [], [{:create_tokens, 2, "Soldier"}]),
    "Mind Rot" => spell.([:sorcery], [2, :B], [:player], [{:discard, 2, 0}]),
    # Permanents with triggered abilities.
    "Elvish Visionary" =>
      creature.([1, :G], 1, 1, [:elf, :shaman], [], [
        %{when: :enters, targets: [], effects: [{:draw, 1, :you}]}
      ]),
    "Lone Missionary" =>
      creature.([1, :W], 2, 1, [:kor, :monk], [], [
        %{when: :enters, targets: [], effects: [{:gain_life, 4, :you}]}
      ]),
    "Attended Knight" =>
      creature.([2, :W], 2, 2, [:human, :knight], [:first_strike], [
        %{when: :enters, targets: [], effects: [{:create_tokens, 1, "Soldier"}]}
      ]),
    "Flametongue Kavu" =>
      creature.([3, :R], 4, 2, [:kavu], [], [
        %{when: :enters, targets: [:creature], effects: [{:damage, 4, 0}]}
      ]),
    "Gravedigger" =>
      creature.([3, :B], 2, 2, [:zombie], [], [
        %{
          when: :enters,
          targets: [:creature_card_in_your_graveyard],
          effects: [{:return_to_hand, 0}]
        }
      ]),
    "Doomed Traveler" =>
      creature.([:W], 1, 1, [:human, :soldier], [], [
        %{when: :dies, targets: [], effects: [{:create_tokens, 1, "Spirit"}]}
      ]),
    "Perilous Myr" =>
      Map.put(
        creature.([2], 1, 1, [:phyrexian, :myr], [], [
          %{when: :dies, targets: [:any], effects: [{:damage, 2, 0}]}
        ]),
        :types,
        [:artifact, :creature]
      ),
    "Accorder Paladin" =>
      creature.([1, :W], 3, 1, [:human, :knight], [], [
        %{when: :attacks, targets: [], effects: [{:pump_attackers, 1, 0, :others}]}
      ]),
    "Phyrexian Arena" => %{
      types: [:enchantment],
      mana_cost: [1, :B, :B],
      triggers: [
        %{when: :your_upkeep, targets: [], effects: [{:draw, 1, :you}, {:lose_life, 1, :you}]}
      ]
    },
    # Permanents with activated abilities (602, `Doppelgang.Activation`).
    "Llanowar Elves" =>
      Map.put(creature.([:G], 1, 1, [:elf, :druid], [], []), :abilities, [
        %{kind: :mana, cost: [:tap], add: %{G: 1}}
      ]),
    "Prodigal Sorcerer" =>
      Map.put(creature.([2, :U], 1, 1, [:human, :wizard], [], []), :abilities, [
        %{kind: :activated, cost: [:tap], targets: [:any], effects: [{:damage, 1, 0}]}
      ]),
    "Mogg Fanatic" =>
      Map.put(creature.([:R], 1, 1, [:goblin], [], []), :abilities, [
        %{kind: :activated, cost: [:sacrifice], targets: [:any], effects: [{:damage, 1, 0}]}
      ]),
    "Frozen Shade" =>
      Map.put(creature.([2, :B], 0, 1, [:shade], [], []), :abilities, [
        %{
          kind: :activated,
          cost: [{:mana, [:B]}],
          targets: [],
          effects: [{:pump, 1, 1, :source}]
        }
      ]),
    "Royal Assassin" =>
      Map.put(creature.([1, :B, :B], 1, 1, [:human, :assassin], [], []), :abilities, [
        %{
          kind: :activated,
          cost: [:tap],
          targets: [:tapped_creature],
          effects: [{:destroy, 0}]
        }
      ]),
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

  @cards Map.merge(@cards, Doppelgang.Card.Cube.cards())

  # The original dual lands: no abilities printed, just two basic land types, each
  # giving its mana ability (305.6). Not basic: they're limited to four (100.2a).
  @duals [
    {"Tundra", :plains, :island},
    {"Underground Sea", :island, :swamp},
    {"Badlands", :swamp, :mountain},
    {"Taiga", :mountain, :forest},
    {"Savannah", :forest, :plains},
    {"Scrubland", :plains, :swamp},
    {"Volcanic Island", :island, :mountain},
    {"Bayou", :swamp, :forest},
    {"Plateau", :mountain, :plains},
    {"Tropical Island", :forest, :island}
  ]

  # Fetch lands: "{T}, Pay 1 life, Sacrifice this land: Search your library for a
  # [type] or [type] card, put it onto the battlefield, then shuffle."
  @fetches [
    {"Flooded Strand", :plains, :island},
    {"Polluted Delta", :island, :swamp},
    {"Bloodstained Mire", :swamp, :mountain},
    {"Wooded Foothills", :mountain, :forest},
    {"Windswept Heath", :forest, :plains},
    {"Marsh Flats", :plains, :swamp},
    {"Scalding Tarn", :island, :mountain},
    {"Verdant Catacombs", :swamp, :forest},
    {"Arid Mesa", :mountain, :plains},
    {"Misty Rainforest", :forest, :island}
  ]

  @cards Map.merge(
           @cards,
           Map.new(@duals, fn {name, a, b} -> {name, %{types: [:land], subtypes: [a, b]}} end)
         )

  @cards Map.merge(
           @cards,
           Map.new(@fetches, fn {name, a, b} ->
             {name,
              %{
                types: [:land],
                abilities: [
                  %{
                    kind: :activated,
                    cost: [:tap, {:life, 1}, :sacrifice],
                    targets: [],
                    effects: [{:search_land, [a, b]}]
                  }
                ]
              }}
           end)
         )

  # 305.6: each basic land type gives its land "{T}: Add [mana]".
  @basic_land_mana %{plains: :W, island: :U, swamp: :B, mountain: :R, forest: :G}

  # Every card built once, with its intrinsic mana abilities (305.6) first.
  @built Map.new(@cards, fn {name, attrs} ->
           intrinsic =
             for type <- Map.get(attrs, :subtypes, []), Map.has_key?(@basic_land_mana, type) do
               %{kind: :mana, cost: [:tap], add: %{@basic_land_mana[type] => 1}}
             end

           attrs =
             attrs
             |> Map.put(:name, name)
             |> Map.put(:abilities, intrinsic ++ Map.get(attrs, :abilities, []))

           {name, attrs}
         end)

  # 111.4: a token's characteristics are set by the effect that creates it.
  @tokens %{
    "Soldier" => %{
      types: [:creature],
      subtypes: [:soldier],
      colours: [:W],
      power: 1,
      toughness: 1
    },
    "Spirit" => %{
      types: [:creature],
      subtypes: [:spirit],
      colours: [:W],
      power: 1,
      toughness: 1,
      keywords: [:flying]
    },
    "Goblin" => %{types: [:creature], subtypes: [:goblin], colours: [:R], power: 1, toughness: 1},
    "Samurai" => %{
      types: [:creature],
      subtypes: [:samurai],
      colours: [:W],
      power: 2,
      toughness: 2,
      keywords: [:vigilance]
    },
    "Servo" => %{
      types: [:artifact, :creature],
      subtypes: [:servo],
      colours: [],
      power: 1,
      toughness: 1
    },
    "Bird Illusion" => %{
      types: [:creature],
      subtypes: [:bird, :illusion],
      colours: [:U],
      power: 1,
      toughness: 1,
      keywords: [:flying]
    }
  }

  @doc "Tokens effects can create, by name."
  def tokens, do: Map.keys(@tokens)

  @doc "A token's characteristics."
  def token(name), do: struct!(__MODULE__, Map.put(Map.fetch!(@tokens, name), :name, name))

  @doc "The rules for the card with this name."
  @spec get(String.t()) :: t
  def get(name) do
    case @built do
      %{^name => attrs} -> struct!(__MODULE__, attrs)
      _ -> raise ArgumentError, "the engine has no rules for #{inspect(name)} yet"
    end
  end

  @doc "Names of every card the engine can play."
  def known, do: Map.keys(@cards)

  @doc "Whether a name is a card's (tokens aren't cards, 111.1)."
  def card?(name), do: Map.has_key?(@cards, name)

  def land?(%__MODULE__{types: types}), do: :land in types

  def creature?(%__MODULE__{types: types}), do: :creature in types
  def artifact?(%__MODULE__{types: types}), do: :artifact in types
  def enchantment?(%__MODULE__{types: types}), do: :enchantment in types
  def instant?(%__MODULE__{types: types}), do: :instant in types
  def sorcery?(%__MODULE__{types: types}), do: :sorcery in types

  @doc "110.4: lands, creatures, artifacts, enchantments, planeswalkers and battles are permanents."
  def permanent?(%__MODULE__{types: types}),
    do: Enum.any?(types, &(&1 in [:land, :creature, :artifact, :enchantment]))

  @doc "A name's card, or token if it's a token's (for objects known only by name)."
  def get_any(name), do: if(Map.has_key?(@tokens, name), do: token(name), else: get(name))

  @doc "The target requirements of a spell, if it has any."
  def targets(%__MODULE__{spell: nil}), do: []
  def targets(%__MODULE__{spell: spell}), do: spell.targets

  @doc """
  What a card is for, judged by what it does rather than its name: `:land`,
  `:creature`, `:counter` (counters a spell), `:burn` (deals damage),
  `:removal` (destroys, exiles, bounces or shrinks a creature), `:discard`
  (makes a player discard), `:pump` (makes a creature bigger or better),
  `:draw`, `:tokens`, `:lifegain`, `:tap` or `:other`.
  """
  def role(%__MODULE__{} = card) do
    effects = if card.spell, do: card.spell.effects, else: []
    kinds = Enum.map(effects, &elem(&1, 0))

    cond do
      land?(card) -> :land
      creature?(card) -> :creature
      card.spell == nil -> :other
      :counter in kinds -> :counter
      :damage in kinds -> :burn
      Enum.any?(effects, &match?({:pay_any_energy, {:damage, _, _}}, &1)) -> :burn
      Enum.any?(kinds, &(&1 in [:destroy, :exile, :return_to_hand])) -> :removal
      Enum.any?(effects, &match?({:pump, _, t, _} when t < 0, &1)) -> :removal
      Enum.any?(kinds, &(&1 in [:choose_discard, :discard])) -> :discard
      Enum.any?(kinds, &(&1 in [:pump, :grant, :put_counters])) -> :pump
      :tap in kinds -> :tap
      :draw in kinds -> :draw
      :create_tokens in kinds -> :tokens
      :gain_life in kinds -> :lifegain
      true -> :other
    end
  end

  @doc "The colour of mana each basic land type makes (305.6)."
  def land_type_colour(type), do: Map.fetch!(@basic_land_mana, type)

  @doc """
  The colours of mana a land could give its controller: from its mana
  abilities, or for a fetch land, those of the land types it finds.
  """
  def land_colours(%__MODULE__{abilities: abilities}) do
    for ability <- abilities, colour <- ability_colours(ability), uniq: true, do: colour
  end

  defp ability_colours(%{kind: :mana, add: add}), do: Map.keys(add)

  defp ability_colours(%{effects: effects}),
    do: for({:search_land, types} <- effects, type <- types, do: land_type_colour(type))

  @doc "Whether this is a fetch land: an ability that searches for a land."
  def fetch?(%__MODULE__{abilities: abilities}),
    do:
      Enum.any?(abilities, fn a ->
        Enum.any?(Map.get(a, :effects, []), &match?({:search_land, _}, &1))
      end)

  @doc """
  A card's colours (105.2, 202.2): those of the mana symbols in its cost,
  or for a token, the colours the effect that made it gave it (111.4).
  """
  def colours(%__MODULE__{colours: nil, mana_cost: cost}),
    do: cost |> Enum.filter(&is_atom/1) |> Enum.uniq()

  def colours(%__MODULE__{colours: colours}), do: colours

  @doc "The colours of mana in a cost, one entry per coloured symbol."
  def coloured_symbols(%__MODULE__{mana_cost: cost}), do: Enum.filter(cost, &is_atom/1)

  @doc "Mana value (202.3): the total amount of mana in the cost."
  def mana_value(%__MODULE__{mana_cost: cost}),
    do: Enum.sum(for symbol <- cost, do: if(is_integer(symbol), do: symbol, else: 1))

  @doc """
  All abilities, intrinsic ones from basic land types first. Cards from
  `get/1` already include them.
  """
  @spec abilities(t) :: [ability]
  def abilities(%__MODULE__{abilities: abilities}), do: abilities
end
