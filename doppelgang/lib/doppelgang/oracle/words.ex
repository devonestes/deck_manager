defmodule Doppelgang.Oracle.Words do
  @moduledoc """
  The words `Doppelgang.Oracle` knows, each with the atom it reads as.

  Every word the parser turns into an atom comes from one of these lists, so
  a card with a type, supertype, subtype, keyword or colour the engine
  doesn't know is an error rather than a card the engine half understands.
  Subtypes don't change the rules (except basic land types, 305.6); add a new
  card's here.
  """

  @numbers %{
    "a" => 1,
    "an" => 1,
    "one" => 1,
    "two" => 2,
    "three" => 3,
    "four" => 4,
    "five" => 5,
    "six" => 6,
    "seven" => 7,
    "eight" => 8,
    "nine" => 9,
    "ten" => 10
  }

  @keywords [
    "first strike",
    "double strike",
    "flying",
    "deathtouch",
    "trample",
    "vigilance",
    "reach",
    "menace",
    "lifelink",
    "haste",
    "defender",
    "indestructible",
    "hexproof",
    "flash",
    "delve",
    "shadow",
    "shroud",
    "decayed",
    "convoke",
    "fear"
  ]

  @keyword_atoms Map.new(@keywords, &{&1, :"#{String.replace(&1, " ", "_")}"})

  @colours %{"white" => :W, "blue" => :U, "black" => :B, "red" => :R, "green" => :G}
  @mana %{"W" => :W, "U" => :U, "B" => :B, "R" => :R, "G" => :G, "C" => :C}
  @supertypes Map.new(~w(basic legendary snow)a, &{Atom.to_string(&1), &1})

  # Kinds of card a target or search can ask for: card types (205.2a) the engine has.
  @types Map.new(
           ~w(land creature artifact enchantment instant sorcery planeswalker)a,
           &{Atom.to_string(&1), &1}
         )

  # Card types as words in rules text: the engine's, and those printed on cards it reads
  # only to leave out (there are no battles yet).
  @type_words Map.merge(@types, %{"battle" => :battle})

  # Subtypes with rules of their own (Aura, Equipment, Vehicle) aren't here until the
  # engine has those rules.
  @subtypes Map.new(
              ~w(plains island swamp mountain forest desert gate
                 arcane clue food blood treasure map lander spawn scion aura equipment vehicle spacecraft
                 shard germ glimmer rebel adventure omen saga incubator
                 angel ape army artificer assassin bear beast berserker bird boar brushwagg cat
                 citizen cleric construct crab dauthi demon detective devil dinosaur dog drake drone
                 dragon druid dryad dwarf eldrazi elemental elephant elf faerie fish flagbearer fox
                 frog giant goblin golem gorgon gremlin harpy hippogriff horror horse human hydra
                 illusion imp insect
                 jackal jellyfish kavu kithkin knight kor leech lizard merfolk monk monkey mutant
                 myr nightmare ninja noble nomad ooze otter peasant pegasus phyrexian pirate plant
                 ranger rat rhino robot rogue samurai saproling satyr scarecrow scout serpent servo shade
                 shaman shark snake soldier soltari sorcerer specter spider spirit squirrel thrull tiefling
                 toy turtle vampire varmint vedalken wall warrior whale wizard wolf wolverine
                 wurm zombie werewolf
                 advisor android archer avatar bard centaur demigod doctor drix elk goat hero incarnation klingon kraken leviathan minion moonfolk mount octopus ogre orc ox praetor rabbit raccoon scorpion shapeshifter siren skeleton sphinx symbiote thopter treefolk troll villain vulcan warlock weird ally officer scientist gnome
                 jace vraska daretti)a,
              &{Atom.to_string(&1), &1}
            )

  # Subtypes that aren't creature types (205.3g-i, 205.3k): land, artifact, enchantment and
  # spell types.
  @noncreature_subtypes ~w(plains island swamp mountain forest desert gate arcane adventure omen
                           clue food blood treasure map lander equipment vehicle spacecraft aura saga
                           shard glimmer incubator jace vraska daretti)a

  @counter_kinds %{
    "+1/+1" => :p1p1,
    "-1/-1" => :m1m1,
    "oil" => :oil,
    "arrowhead" => :arrowhead,
    "charge" => :charge,
    "fade" => :fade,
    "stun" => :stun,
    "nest" => :nest,
    "level" => :level,
    "chorus" => :chorus,
    "lore" => :lore,
    "loyalty" => :loyalty
  }

  # Nouns for objects that aren't a card type or subtype: "target card", "a spell".
  @nouns Map.new(
           ~w(card permanent spell player opponent token ability activated triggered source)a,
           &{Atom.to_string(&1), &1}
         )

  @doc "Number words (\"a\" and \"an\" being one)."
  def numbers, do: @numbers

  @doc "Keywords (702) as printed, lower case."
  def keywords, do: @keywords

  @doc "Each keyword's atom: \"first strike\" is `:first_strike`."
  def keyword_atoms, do: @keyword_atoms

  def colours, do: @colours
  def mana, do: @mana
  def supertypes, do: @supertypes
  def types, do: @types
  def type_words, do: @type_words
  def subtypes, do: @subtypes
  def counter_kinds, do: @counter_kinds

  @doc "Whether a subtype is a creature type (205.3m)."
  def creature_type?(subtype), do: subtype not in @noncreature_subtypes
  def nouns, do: @nouns
end
