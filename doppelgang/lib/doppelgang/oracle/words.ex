defmodule Doppelgang.Oracle.Words do
  @moduledoc """
  The words `Doppelgang.Oracle` knows, each with the atom it reads as.

  Every word the parser turns into an atom comes from one of these lists, so
  a card with a type, supertype, subtype, keyword or colour the engine
  doesn't know is an error rather than a card the engine half understands.
  Subtypes and kinds of counter are every one printed on a card
  (`Doppelgang.Oracle.Vocabulary`, generated), less those with rules the
  engine doesn't have yet.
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
    "ten" => 10,
    "eleven" => 11,
    "twelve" => 12,
    "thirteen" => 13,
    "fourteen" => 14,
    "fifteen" => 15,
    "sixteen" => 16,
    "seventeen" => 17,
    "eighteen" => 18,
    "nineteen" => 19,
    "twenty" => 20,
    "twenty-five" => 25
  }

  @keywords [
    "first strike",
    "double strike",
    "flying",
    "wither",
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
    "skulk",
    "intimidate",
    "horsemanship",
    "shroud",
    "decayed",
    "compleated",
    "convoke",
    "improvise",
    "storm",
    "split second",
    "fear",
    "infect"
  ]

  @keyword_atoms Map.new(@keywords, &{&1, :"#{String.replace(&1, " ", "_")}"})

  @colours %{"white" => :W, "blue" => :U, "black" => :B, "red" => :R, "green" => :G}
  @mana %{"W" => :W, "U" => :U, "B" => :B, "R" => :R, "G" => :G, "C" => :C, "S" => :S}
  @supertypes Map.new(~w(basic legendary snow world)a, &{Atom.to_string(&1), &1})

  # Kinds of card a target or search can ask for: card types (205.2a) the engine has.
  @types Map.new(
           ~w(land creature artifact enchantment instant sorcery planeswalker battle kindred)a,
           &{Atom.to_string(&1), &1}
         )

  # Card types as words in rules text.
  @type_words @types

  # Subtypes are every one printed on a card (`Doppelgang.Oracle.Vocabulary`), as most
  # don't change the rules (205.3m: creature types, land types other than the basic ones,
  # planeswalker types): a card with a new one reads without adding it here. Those that do
  # have rules of their own are read only once the engine has them: these it hasn't.
  @unsupported_subtypes ~w(attraction contraption fortification
                           )a

  @vocabulary for {word, atom, plural, kind} <- Doppelgang.Oracle.Vocabulary.subtypes(),
                  atom not in @unsupported_subtypes,
                  do: {word, atom, plural, kind}

  @subtypes Map.new(@vocabulary, fn {word, atom, _, _} -> {word, atom} end)

  # Each subtype's plural as printed ("Elves", "Mice", "Fungi"), where it isn't the singular.
  @subtype_plurals for {word, atom, plural, _} <- @vocabulary,
                       plural != word,
                       into: %{},
                       do: {plural, atom}

  # Subtypes that aren't creature types (205.3g-i, 205.3k): land, artifact, enchantment,
  # spell, planeswalker and battle types.
  @noncreature_subtypes for {_, atom, _, kind} <- @vocabulary, kind != :creature, do: atom

  @subtype_kinds Map.new(@vocabulary, fn {_, atom, _, kind} -> {atom, kind} end)

  @creature_types for {_, atom, _, :creature} <- @vocabulary,
                      atom in Map.values(@subtypes),
                      do: atom

  # Kinds of counter: every one printed on a card (`Doppelgang.Oracle.Vocabulary`), as a
  # counter's kind is only a name (122.1) unless a rule says what it does. Those with rules
  # (122.1b-h: keyword counters, shield, stun, finality; player counters; defense)
  # are read only once the engine has them: these it hasn't.
  @unsupported_counters ~w(poison rad energy experience ticket
                           flying first_strike double_strike deathtouch decayed exalted haste
                           hexproof indestructible lifelink menace reach shadow trample
                           vigilance)a

  @counter_kinds for(
                   {word, atom} <- Doppelgang.Oracle.Vocabulary.counters(),
                   atom not in @unsupported_counters,
                   into: %{},
                   do: {word, atom}
                 )
                 |> Map.merge(%{"+1/+1" => :p1p1, "-1/-1" => :m1m1})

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

  @doc "Subtypes by their plural, where it isn't the singular: \"elves\" is `:elf`."
  def subtype_plurals, do: @subtype_plurals
  def counter_kinds, do: @counter_kinds

  @doc "Whether a subtype is a creature type (205.3m)."
  def creature_type?(subtype), do: subtype not in @noncreature_subtypes

  @subtype_kinds Map.new(@vocabulary, fn {_, atom, _, kind} -> {atom, kind} end)

  @doc "The card type a subtype is of (205.3): `:creature`, `:land`, `:artifact`, ..."
  def subtype_kind(subtype), do: @subtype_kinds[subtype]

  @doc "The card type a subtype belongs to (205.3)."
  def subtype_of(subtype), do: Map.get(@subtype_kinds, subtype, :creature)

  @doc """
  The subtypes an object has once an effect sets `new` ones without changing its card types
  (205.1b): they replace its subtypes of the same sets (creature types, land types, ...) only.
  """
  def replace_subtypes(subtypes, new) do
    sets = Enum.map(new, &subtype_of/1)
    Enum.reject(subtypes, &(subtype_of(&1) in sets)) ++ new
  end

  @doc "Every creature type (205.3m), for \"all creature types\" (702.73a)."
  def creature_types, do: @creature_types
  @doc "Every land type (205.3i), for \"every land type\"."
  def land_types,
    do: for({_, subtype, _, :land} <- Doppelgang.Oracle.Vocabulary.subtypes(), do: subtype)

  def nouns, do: @nouns
end
