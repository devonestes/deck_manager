defmodule Doppelgang.Oracle.Object do
  @moduledoc """
  The grammar of an object phrase ("target nonblack creature an opponent
  controls", "each other artifact creature you control", "up to one target
  creature or Vehicle", "a creature card with mana value 3 or less from your
  graveyard"), over the tokens of `Doppelgang.Oracle.Lexer`:

      object     := one ["or" adjective* noun-list qualifier+]   (one with a qualifier)
                  | one ["or" adjective+ noun-list]   (one with an adjective)
      one        := determiner ["other"] adjective* noun-list qualifier*
                  | "any target" | "any other target" (than ~) | "your Ring-bearer"
      determiner := ["each of"] count ["other"] "target" | "another target"
                  | "one other target"
                  | "each" | "all" | "a" | "an" | "any" | "another" | "one or more" | count
                  | "X" (as many as the player chooses)
                  | (nothing: "creatures you control")
      count      := (nothing: one) | N | "up to" N | "up to X" | "any number of" | "one or two"
                  | "up to that many"
      adjective  := colour ["or" colour] | non-X | supertype | "tapped" | "untapped"
                  | "attacking" | "blocking" | "attacking or blocking" | "modified" | "equipped"
                    (optionally followed by a comma)
      noun-list  := noun+ (("," | "or" | ", or" | "and/or" | ", and/or") [non-X] noun+)*
                    ("and" joins too when nothing is targeted)
      noun       := card type | subtype | card | permanent | spell | player | source
                  | opponent | ability | activated | triggered
                  | token (last: "creature token", filter `:token`)
      qualifier  := "you control" | "they control" | "an opponent controls" | "you don't control"
                  | "that isn't" ("a" | "an") subtype (("," | "or" | ", or") subtype)*
                  | "that was attached to ~"
                  | "your opponents control" | "defending player controls"
                  | "target player controls" | "target opponent controls"
                  | "that player controls"
                  | "from your graveyard" | "from a graveyard" | "from graveyards"
                  | "from an opponent's graveyard" | "that was put there this turn"
                  | "that entered this turn" | "that was dealt damage this turn"
                  | "from among them" | "from among the milled cards" | "milled this way"
                  | "with power N or less" | "with power N or greater"
                  | "with power or toughness N or less" | "with toughness N or greater"
                  | "with toughness greater than its power" | "that's" colour ["or" colour]*
                  | "you don't own" | "crewed by ~ this turn" | "that saddled it this turn"
                  | "whose controller was dealt combat damage by ~ this turn"
                  | ("that isn't" | "that aren't") "of the chosen type"
                  | "with lesser power" | "with greater power"   (than ~'s)
                  | "with total power and toughness N or less"
                  | "with mana value N or less" | "with mana value X" | "with mana value less than X"
                  | ["each"] "with power greater than" ("its" | "their" | "that creature's")
                    "base power"
                  | "with" keyword ["or" keyword] | "without" keyword | "other than ~"
                  | "that's one or more colors"
                  | "that targets" ("you" | object) ("or" ("you" | object))*
                  | "with a" counter "on it" | "with" counters "on them"
                  | "with counters on them" | ("on" | "from") "the battlefield"
                  | "that doesn't have a" counter "on it"
                  | "you own and control"
                  | "named" (name | "~")
                  | "with a single target" | "other than" ("a" | "an") adjective* type "card"

  `parse/1` reads the longest object at the start of a token list and
  returns it with the tokens after it; `requirement/1` turns it into the
  target requirement `Doppelgang.Target` checks (the same term whether it's
  targeted or not: "each creature you control" and "target creature you
  control" are both `{:creature, [{:controller, :you}]}`).
  """

  alias Doppelgang.Oracle.{Lexer, Words}

  @types Words.types()
  @type_atoms Map.values(@types)
  @players_named [:target_player, :target_opponent, :that_player]
  @states Map.new(
            ~w(tapped untapped attacking blocking modified equipped enchanted suspected)a,
            &{Atom.to_string(&1), &1}
          )
          # 708.2.
          |> Map.put("face-down", :face_down)

  # 105.2: "colorless", "multicolored", "monocolored"; 700.6: "historic" (artifacts,
  # legendaries and Sagas); 702.33d: "kicked".
  @qualities %{
    "colorless" => :colourless,
    "multicolored" => :multicoloured,
    "monocolored" => :monocoloured,
    "historic" => :historic,
    "kicked" => :kicked,
    # 700.2: with two or more modes to choose among.
    "modal" => :modal,
    # A copy of its spell face cast for a prepared permanent.
    "prepared" => :prepared
  }

  # The filters a spell is checked by (`Doppelgang.Target.spell?/3`).
  @spell_filters ~w(types not_type subtypes not_subtype colours not_colour supertype
                    not_supertype max_mana_value min_mana_value mana_value max_power min_power
                    max_toughness min_toughness owner
                    with cast_from)a
  @spell_qualities ~w(coloured toughness_above_power colourless multicoloured monocoloured historic kicked modal prepared
                      single_target permanent chosen_type chosen_colour chosen x_in_cost)a

  @typedoc """
  * `determiner`: `:target` (how many in `count`), `:any_target`, `:each`,
    `:all`, `:a`, `:one_or_more`, `:count` (how many in `count`, nothing
    targeted, chosen as it resolves: "two creatures", "up to two cards",
    "any number of creatures", "X Myr"), or nil (a bare plural)
  * `count`: how many may be targeted or chosen, `{min, max}` (601.2c,
    115.1d): "target" is `{1, 1}`, "two target" `{2, 2}`, "up to two target"
    `{0, 2}`, "one or two target" `{1, 2}`, "any number of target" `{0, :any}`;
    the same without "target" for `:count`
  * `each`: "each of up to two target creatures"
  * `other`: "another", "other", "other than ~" (filter `:another`)
  * `adjectives`, `qualifiers`: filters, in printed order
  * `nouns`: the noun groups, each a list of `{:type, _}`, `{:subtype, _}`
    or `{:noun, _}` tokens ("artifact creature or Vehicle" is
    `[[{:type, :artifact}, {:type, :creature}], [{:subtype, :vehicle}]]`)
  * `plural`: whether a noun was plural
  * `alternatives`: other objects it may be instead ("creature from the
    battlefield or creature card from a graveyard"), each with its own
    qualifiers; its requirement is `{:any_of, requirements}`
  """
  @type t :: %__MODULE__{}

  defstruct determiner: nil,
            count: nil,
            each: false,
            other: false,
            adjectives: [],
            nouns: [],
            qualifiers: [],
            plural: false,
            alternatives: []

  @doc "The object at the start of `tokens`, and the tokens after it."
  @spec parse([Lexer.token()]) :: {:ok, t(), [Lexer.token()]} | :error
  def parse([{:word, "any"}, {:word, "target"} | rest]),
    do: {:ok, %__MODULE__{determiner: :any_target, count: {1, 1}}, rest}

  # 701.54a: "your Ring-bearer", the creature the Ring chose of yours.
  def parse([{:word, "your"}, {:word, "ring-bearer"} | rest]) do
    object = %__MODULE__{
      determiner: :a,
      nouns: [[{:type, :creature}]],
      qualifiers: [{:controller, :you}, :ring_bearer]
    }

    {:ok, object, rest}
  end

  def parse(tokens) do
    case parse_one(tokens) do
      {:ok, object, rest} -> alternative(object, rest)
      :error -> with :error <- adjective_alternative(tokens), do: untyped_targets(tokens)
    end
  end

  # "A noncreature or Dragon spell": the adjectives of one kind and the whole of another,
  # both of the noun said last (a noncreature spell or a Dragon spell).
  defp adjective_alternative(tokens) do
    with {object, rest} <- determiner(tokens),
         {object, rest} = other(object, rest),
         {[_ | _] = adjectives, [{:word, "or"} | rest]} <- adjectives(rest, []),
         {:ok, %{determiner: nil, nouns: [[_, _ | _] = group], qualifiers: []} = second, rest} <-
           parse_one(rest),
         {kind, _} = head when kind in [:noun, :type] <- List.last(group) do
      first = %{object | adjectives: adjectives, nouns: [[head]], alternatives: [second]}
      {:ok, first, rest}
    else
      _ -> :error
    end
  end

  # "Another target", "each of up to two other targets": any target (115.4) besides the
  # ones chosen before it (115.3).
  # "Any other target": any target but the ability's source.
  defp untyped_targets([{:word, "any"}, {:word, "other"}, {:word, "target"} | rest]) do
    object = %__MODULE__{determiner: :any_target, count: {1, 1}, qualifiers: [:not_source]}
    {:ok, object, rest}
  end

  defp untyped_targets([{:word, "another"}, {:word, "target"} | rest]),
    do: {:ok, %__MODULE__{determiner: :any_target, count: {1, 1}, other: true}, rest}

  defp untyped_targets(tokens) do
    {each, tokens} =
      case tokens do
        [{:word, "each"}, {:word, "of"} | rest] -> {true, rest}
        _ -> {false, tokens}
      end

    {count, rest} = count(tokens) || {nil, tokens}

    case rest do
      [{:word, "other"}, {:word, "targets"} | rest] when count != nil ->
        {:ok, %__MODULE__{determiner: :any_target, count: count, other: true, each: each}, rest}

      [{:word, "targets"} | rest] when count != nil ->
        {:ok, %__MODULE__{determiner: :any_target, count: count, each: each}, rest}

      _ ->
        :error
    end
  end

  # "Target creature from the battlefield or creature card from a graveyard", "a legendary
  # artifact or legendary creature": one object of either kind, each with its own
  # qualifiers or adjectives.
  defp alternative(object, [{:word, "or"} | more] = rest) do
    case parse_one(more) do
      {:ok, %{determiner: nil, qualifiers: [_ | _]} = other, rest}
      when object.qualifiers != [] ->
        {:ok, %{object | alternatives: [other]}, rest}

      {:ok, %{determiner: nil, adjectives: [_ | _], qualifiers: []} = other, rest}
      when object.adjectives != [] or
             (object.determiner == :a and length(hd(object.nouns)) > 1) ->
        {:ok, %{object | alternatives: [other]}, rest}

      # "Land creature or nonbasic land".
      {:ok, %{determiner: nil, adjectives: [_ | _], qualifiers: []} = other, rest}
      when object.determiner == :target and length(hd(object.nouns)) > 1 ->
        {:ok, %{object | alternatives: [other]}, rest}

      # "Another creature or an artifact": the source may be the artifact.
      {:ok, %{determiner: :a, other: false} = other, rest}
      when object.determiner == :a and object.other ->
        {:ok, %{object | alternatives: [other]}, rest}

      _ ->
        {:ok, object, rest}
    end
  end

  defp alternative(object, rest), do: {:ok, object, rest}

  defp parse_one(tokens) do
    with {object, rest} <- determiner(tokens),
         {object, rest} = other(object, rest),
         {adjectives, rest} = adjectives(rest, []),
         {[_ | _] = nouns, plural, rest} <- nouns(rest, object.determiner) do
      {adjectives, nouns} = outlaws(adjectives, nouns)

      {qualifiers, other, rest} = qualifiers(in_graveyard(object, rest), [], false)

      {:ok,
       %{
         object
         | adjectives: adjectives,
           nouns: nouns,
           plural: plural,
           qualifiers: qualifiers,
           other: object.other or other
       }, rest}
    else
      _ -> :error
    end
  end

  # 700.12: an outlaw is an Assassin, Mercenary, Pirate, Rogue or Warlock.
  @outlaws ~w(assassin mercenary pirate rogue warlock)a

  defp outlaws(adjectives, nouns) do
    adjectives =
      Enum.flat_map(adjectives, fn
        {:not_subtype, :outlaw} -> for s <- @outlaws, do: {:not_subtype, s}
        filter -> [filter]
      end)

    case nouns do
      [[{:subtype, :outlaw}]] -> {adjectives, for(s <- @outlaws, do: [{:subtype, s}])}
      [[{:subtype, :outlaw} | group]] -> {adjectives ++ [{:subtypes, @outlaws}], [group]}
      _ -> {adjectives, nouns}
    end
  end

  # "Target card in your graveyard", "all creature cards in your graveyard" are those from it.
  defp in_graveyard(%{determiner: determiner}, [
         {:word, "in"} | [{:word, "your"}, {:word, "graveyard"} | _] = rest
       ])
       when determiner in [:target, :all],
       do: [{:word, "from"} | rest]

  # "Any creature card in a graveyard".
  defp in_graveyard(%{determiner: determiner}, [
         {:word, "in"} | [{:word, "a"}, {:word, "graveyard"} | _] = rest
       ])
       when determiner in [:target, :a],
       do: [{:word, "from"} | rest]

  # "Cards in their graveyard" (each player's own), as those from every graveyard.
  defp in_graveyard(%{determiner: :all}, [
         {:word, "in"},
         {:word, "their"},
         {:word, "graveyard"} | rest
       ]),
       do: [{:word, "from"}, {:word, "graveyards"} | rest]

  defp in_graveyard(_object, rest), do: rest

  @doc "The object `text` (or tokens) is, all of it, or :error."
  @spec read(String.t() | [Lexer.token()]) :: {:ok, t()} | :error
  def read(text) when is_binary(text), do: read(Lexer.lex(text))

  def read(tokens) do
    case parse(tokens) do
      {:ok, object, []} -> {:ok, object}
      _ -> :error
    end
  end

  @doc """
  What an object may be, as a target requirement (`Doppelgang.Target`):
  `{:ok, requirement}`, or :error for one the engine can't check.
  """
  @spec requirement(t()) :: {:ok, term()} | :error
  def requirement(%__MODULE__{determiner: :any_target, other: true}), do: {:ok, {:other, :any}}

  def requirement(%__MODULE__{determiner: :any_target, qualifiers: [:not_source]}),
    do: {:ok, {:not_source, :any}}

  def requirement(%__MODULE__{determiner: :any_target}), do: {:ok, :any}

  # "The top card of your graveyard" is a card there, never anything else "the top" is said of.
  def requirement(%__MODULE__{determiner: :the_top} = object) do
    if :topmost in object.qualifiers,
      do: requirement(%{object | determiner: :all}),
      else: :error
  end

  def requirement(%__MODULE__{alternatives: [_ | _] = others} = object) do
    requirements =
      for o <- [%{object | alternatives: []} | others] do
        requirement(%{o | determiner: object.determiner, count: object.count})
      end

    if Enum.all?(requirements, &match?({:ok, _}, &1)),
      do: {:ok, {:any_of, for({:ok, r} <- requirements, do: r)}},
      else: :error
  end

  # 301.5, 303.4: "enchanted artifact", "equipped creature", one and of nobody in particular: what the
  # permanent that says so is attached to, not any that's enchanted or equipped.
  def requirement(
        %__MODULE__{determiner: nil, plural: false, other: false, qualifiers: []} = object
      ) do
    said = fn
      attached when attached in [:enchanted, :equipped] -> :host_of_source
      adjective -> adjective
    end

    requirement_read(%{object | adjectives: Enum.map(object.adjectives, said)})
  end

  def requirement(%__MODULE__{} = object), do: requirement_read(object)

  # "Creatures target player controls": the effect reading it says which target.
  defp requirement_read(%__MODULE__{qualifiers: qualifiers} = object) do
    cond do
      Enum.any?(qualifiers, &match?({:controller, w} when w in @players_named, &1)) -> :error
      Enum.any?(qualifiers, &(not said_here?(&1, object))) -> :error
      (found = requirement_of(object)) != :error -> found
      (found = token_or(object)) != :error -> found
      (found = spell_or_permanent(object)) != :error -> found
      (found = ability_or_spell(object)) != :error -> found
      true -> any_of(object)
    end
  end

  # A total is of targets chosen together or cards taken from among others; what's compared with
  # the object that triggered an ability, or a target, is a search's or a sacrifice's.
  defp said_here?({:total_mana_value, _}, object),
    do:
      (object.determiner == :target and match?({_, max} when max == :any or max > 1, object.count)) or
        (object.determiner == :count and
           match?({_, max} when is_integer(max) and max > 1, object.count)) or
        :from_among in object.qualifiers

  # (Or that of a card chosen in a graveyard as the effect resolves.)
  defp said_here?({:max_mana_value, {:amount, _}}, object),
    do: object.determiner == :a and :from_your_graveyard in object.qualifiers

  defp said_here?({:name_unlike, _}, _object), do: false
  defp said_here?({:shares_card_type, :it}, _object), do: false
  defp said_here?(_qualifier, _object), do: true

  # "Another creature or token", "a token or a land" (111.1): one that's either.
  defp token_or(%__MODULE__{nouns: [_, _] = nouns} = object) do
    with {[[{:noun, :token}]], [other]} <- Enum.split_with(nouns, &(&1 == [{:noun, :token}])),
         plain = %{object | nouns: [other], adjectives: [], qualifiers: [], other: false},
         {:ok, requirement} <- requirement_of(plain) do
      kind =
        case requirement do
          :creature -> [{:types, [:creature]}]
          {:creature, filters} -> [{:types, [:creature]} | filters]
          {:permanent, filters} -> filters
        end

      {:ok,
       {:permanent,
        if(object.other, do: [:another], else: []) ++
          object.adjectives ++ [{:any_of, [kind, [:token]]}] ++ object.qualifiers}}
    else
      _ -> :error
    end
  end

  defp token_or(_object), do: :error

  # "Creature or spell", "spell or nonland permanent an opponent controls": one of either, each
  # with the qualifiers said after them.
  defp spell_or_permanent(%__MODULE__{nouns: [_, _ | _] = nouns} = object) do
    {spells, permanents} = Enum.split_with(nouns, &(&1 == [{:noun, :spell}]))

    with [spell] <- spells,
         [permanent] <- permanents,
         {adjectives, kind} = Enum.split_with(permanent, &match?({:filter, _}, &1)),
         false <- Enum.any?(kind, &(&1 in [{:noun, :card}, {:noun, :ability}, {:noun, :spell}])),
         own = for({:filter, f} <- adjectives, do: f),
         # A spell is never the permanent whose ability it is.
         {:ok, spell} <- requirement_of(%{object | nouns: [spell], other: false}),
         {:ok, permanent} <-
           requirement_of(%{object | nouns: [kind], adjectives: object.adjectives ++ own}) do
      {:ok, {:any_of, [spell, permanent]}}
    else
      _ -> :error
    end
  end

  defp spell_or_permanent(_object), do: :error

  defp requirement_of(object) do
    object = creature_qualities(object)
    nouns = object.nouns

    {token, nouns} = token_noun(nouns)
    {subtypes, nouns} = subtype_modifiers(nouns)

    filters =
      if(object.other, do: [:another], else: []) ++
        object.adjectives ++
        if(subtypes == [], do: [], else: [{:subtypes, subtypes}]) ++
        token ++ List.delete(object.qualifiers, :on_battlefield)

    if Enum.any?(nouns, fn group -> Enum.any?(group, &match?({:filter, _}, &1)) end),
      do: kinds_with_adjectives(nouns, filters),
      else: kind(nouns, filters)
  end

  # "Artifact, enchantment, or creature with flying": power, toughness and the keywords of
  # creatures, said after several card types, are about the creature alone.
  defp creature_qualities(%__MODULE__{nouns: [_, _ | _] = nouns, qualifiers: said} = object) do
    {init, [last]} = Enum.split(nouns, -1)
    {its, others} = Enum.split_with(said, &creature_quality?/1)

    if last == [{:type, :creature}] and its != [] and
         Enum.all?(init, &match?([{:type, t}] when t in @type_atoms, &1)),
       do: %{
         object
         | nouns: init ++ [for(q <- its, do: {:filter, q}) ++ last],
           qualifiers: others
       },
       else: object
  end

  defp creature_qualities(object), do: object

  defp creature_quality?({kind, _}),
    do: kind in [:with, :without, :min_power, :max_power, :min_toughness, :max_toughness]

  defp creature_quality?(_quality), do: false

  # "Creatures and nonbasic lands": a permanent of one of these card types, each with its
  # own adjectives (`{:any_of, [filters]}`, see `Doppelgang.Target`).
  defp kinds_with_adjectives(nouns, filters) do
    groups =
      Enum.map(nouns, fn group ->
        {adjectives, kind} = Enum.split_with(group, &match?({:filter, _}, &1))

        case kind do
          [{:type, type}] when type in @type_atoms ->
            [{:types, [type]} | for({:filter, f} <- adjectives, do: f)]

          [{:subtype, subtype}] ->
            [{:subtypes, [subtype]} | for({:filter, f} <- adjectives, do: f)]

          # "Land creature": both.
          [{:type, a}, {:type, b}] ->
            [{:types, [a]}, {:types, [b]} | for({:filter, f} <- adjectives, do: f)]

          _ ->
            nil
        end
      end)

    if nil in groups, do: :error, else: {:ok, {:permanent, [{:any_of, groups} | filters]}}
  end

  # 111.1: "a creature token", "a token": a permanent that's a token, of that kind.
  defp token_noun([[{:noun, :token}]]), do: {[:token], [[{:noun, :permanent}]]}

  defp token_noun(nouns) do
    {init, [last]} = Enum.split(nouns, -1)

    case Enum.split(last, -1) do
      {[_ | _] = kind, [{:noun, :token}]} -> {[:token], init ++ [kind]}
      _ -> {[], nouns}
    end
  end

  # "Elf creature", "Angel or Human creature card": subtypes before a card type say which
  # creature types it may have (one of them, 205.3).
  defp subtype_modifiers(nouns) do
    {init, [last]} = Enum.split(nouns, -1)
    {leading, rest} = Enum.split_while(last, &match?({:subtype, _}, &1))

    with [_ | _] <- leading,
         [{:type, _} | _] <- rest,
         true <- Enum.all?(init, &match?([{:subtype, _}], &1)) do
      {Enum.map(List.flatten(init) ++ leading, fn {:subtype, s} -> s end), [rest]}
    else
      _ -> {[], nouns}
    end
  end

  ## Determiners

  # "Each of up to two target creatures": each one chosen is acted on.
  defp determiner([{:word, "each"}, {:word, "of"} | rest] = tokens) do
    case count(rest) do
      {count, rest} ->
        with {object, rest} <- targeted(count, rest), do: {%{object | each: true}, rest}

      nil ->
        {%__MODULE__{}, tokens}
    end
  end

  defp determiner([{:word, "another"}, {:word, "target"} | rest]),
    do: {%__MODULE__{determiner: :target, count: {1, 1}, other: true}, rest}

  defp determiner([{:number, 1}, {:word, "other"}, {:word, "target"} | rest]),
    do: {%__MODULE__{determiner: :target, count: {1, 1}, other: true}, rest}

  defp determiner([{:word, "target"} | rest]),
    do: {%__MODULE__{determiner: :target, count: {1, 1}}, rest}

  # "The top creature card of your graveyard": the only one there is of that description.
  defp determiner([{:word, "the"}, {:word, "top"} | rest]),
    do: {%__MODULE__{determiner: :the_top}, rest}

  defp determiner([{:number, 1}, {:word, "or"}, {:word, "more"} | rest]),
    do: {%__MODULE__{determiner: :one_or_more}, rest}

  # "Three or more creatures": at least that many of them.
  defp determiner([{:number, n}, {:word, "or"}, {:word, "more"} | rest]) when is_integer(n),
    do: {%__MODULE__{determiner: :one_or_more, count: {n, :any}}, rest}

  # "Two target creatures", or with nothing targeted "two creatures", "up to two cards":
  # the same count.
  defp determiner(tokens) do
    case count(tokens) do
      {count, rest} ->
        targeted(count, rest) || {%__MODULE__{determiner: :count, count: count}, rest}

      nil ->
        other_determiner(tokens)
    end
  end

  defp other_determiner([{:word, "each"} | rest]), do: {%__MODULE__{determiner: :each}, rest}
  defp other_determiner([{:word, "all"} | rest]), do: {%__MODULE__{determiner: :all}, rest}

  defp other_determiner([{:word, "another"} | rest]),
    do: {%__MODULE__{determiner: :a, other: true}, rest}

  defp other_determiner([{:word, a} | rest]) when a in ["a", "an", "any"],
    do: {%__MODULE__{determiner: :a}, rest}

  # "Tap X untapped Myr you control": as many as the player chooses as it resolves (X
  # defined by nothing else is that number).
  defp other_determiner([{:number, :x} | rest]),
    do: {%__MODULE__{determiner: :count, count: {0, :any}}, rest}

  defp other_determiner(tokens), do: {%__MODULE__{}, tokens}

  # How many may be targeted or chosen: "two", "up to two", "any number of", "one or two".
  defp count([{:word, "up"}, {:word, "to"}, {:number, n} | rest]) when is_integer(n),
    do: {{0, n}, rest}

  defp count([{:word, "any"}, {:word, "number"}, {:word, "of"} | rest]), do: {{0, :any}, rest}

  # "Up to X target creatures": as many targets as X is, once it's known.
  defp count([{:word, "up"}, {:word, "to"}, {:number, :x} | rest]), do: {{0, :x}, rest}

  # "Up to that many": as many as were paid for or chosen before.
  defp count([{:word, "up"}, {:word, "to"}, {:word, "that"}, {:word, "many"} | rest]),
    do: {{0, :that_many}, rest}

  # "One, two, or three target creatures".
  defp count([{:number, 1}, :comma, {:number, 2}, :comma, {:word, "or"}, {:number, 3} | rest]),
    do: {{1, 3}, rest}

  defp count([{:number, a}, {:word, "or"}, {:number, b} | rest])
       when is_integer(a) and is_integer(b) and a < b,
       do: {{a, b}, rest}

  defp count([{:number, n} | rest]) when is_integer(n), do: {{n, n}, rest}

  # "X target creatures": as many targets as X is once it's known.
  defp count([{:number, :x}, {:word, "target"} | _] = tokens), do: {{:x, :x}, tl(tokens)}
  defp count(_tokens), do: nil

  # "up to two [other] target".
  defp targeted(count, [{:word, "other"}, {:word, "target"} | rest]),
    do: {%__MODULE__{determiner: :target, count: count, other: true}, rest}

  defp targeted(count, [{:word, "target"} | rest]),
    do: {%__MODULE__{determiner: :target, count: count}, rest}

  defp targeted(_count, _rest), do: nil

  defp other(object, [{:word, "other"} | rest]), do: {%{object | other: true}, rest}
  defp other(object, rest), do: {object, rest}

  ## Adjectives

  defp adjectives(tokens, acc) do
    case adjective(tokens) do
      {filter, [:comma | rest]} ->
        case adjective(rest) do
          nil -> {Enum.reverse([filter | acc]), [:comma | rest]}
          _ -> adjectives(rest, [filter | acc])
        end

      {filter, rest} ->
        adjectives(rest, [filter | acc])

      nil ->
        {Enum.reverse(acc), tokens}
    end
  end

  defp adjective([{:word, "nonattacking"} | rest]), do: {:nonattacking, rest}
  defp adjective([{:word, "unblocked"} | rest]), do: {:unblocked, rest}
  defp adjective([{:word, "blocked"} | rest]), do: {:blocked, rest}
  defp adjective([{:word, "blocking-or-blocked"} | rest]), do: {:blocking_or_blocked, rest}

  defp adjective([{:word, "attacking"}, {:word, "or"}, {:word, "blocking"} | rest]),
    do: {:attacking_or_blocking, rest}

  # "Attacking or tapped", "attacking, blocking, or tapped": one of those.
  defp adjective([{:word, "attacking"}, {:word, "or"}, {:word, "tapped"} | rest]),
    do: {{:any_of, [[:attacking], [:tapped]]}, rest}

  defp adjective([
         {:word, "attacking"},
         :comma,
         {:word, "blocking"},
         :comma,
         {:word, "or"},
         {:word, "tapped"} | rest
       ]),
       do: {{:any_of, [[:attacking], [:blocking], [:tapped]]}, rest}

  defp adjective([{:colour, _} | _] = tokens) do
    {colours, rest} = colours(tokens, [])
    {{:colours, colours}, rest}
  end

  defp adjective([{:non, {:colour, c}} | rest]), do: {{:not_colour, c}, rest}
  defp adjective([{:non, {:type, t}} | rest]) when t in @type_atoms, do: {{:not_type, t}, rest}
  defp adjective([{:non, {:supertype, s}} | rest]), do: {{:not_supertype, s}, rest}
  defp adjective([{:supertype, s} | rest]), do: {{:supertype, s}, rest}
  defp adjective([{:non, {:subtype, s}} | rest]), do: {{:not_subtype, s}, rest}
  defp adjective([{:non, {:noun, :token}} | rest]), do: {:nontoken, rest}

  # 208: "a 1/1 creature", its power and toughness now.
  defp adjective([{:pt, p, t} | rest]) when is_integer(p) and is_integer(t),
    do: {{:power_toughness, p, t}, rest}

  defp adjective([{:word, w} | rest]) when is_map_key(@states, w), do: {@states[w], rest}
  defp adjective([{:word, w} | rest]) when is_map_key(@qualities, w), do: {@qualities[w], rest}

  defp adjective(_), do: nil

  # "red", "white or blue", "white, blue, or black", "green and/or blue".
  defp colours([{:colour, c}, {:word, o}, {:colour, _} = next | rest], acc)
       when o in ["or", "and/or"],
       do: colours([next | rest], [c | acc])

  defp colours([{:colour, c}, :comma, {:word, "or"}, {:colour, _} = next | rest], acc),
    do: colours([next | rest], [c | acc])

  defp colours([{:colour, c}, :comma, {:colour, _} = next | rest], acc),
    do: colours([next | rest], [c | acc])

  defp colours([{:colour, c} | rest], acc), do: {Enum.reverse([c | acc]), rest}

  ## Nouns

  defp nouns(tokens, determiner) do
    case group(tokens, [], false) do
      {[], _, _} ->
        {[], false, tokens}

      {group, plural, rest} ->
        case separator(rest, determiner) do
          {:ok, after_separator} ->
            case nouns(after_separator, determiner) do
              {[], _, _} -> {[group], plural, rest}
              # "Whenever you cast a noncreature spell, Birds and Frogs you control ...": the next object.
              {_, true, _} when determiner == :a and not plural -> {[group], plural, rest}
              {groups, more_plural, rest} -> {[group | groups], plural or more_plural, rest}
            end

          :error ->
            {[group], plural, rest}
        end
    end
  end

  # "creatures and nonbasic lands": an adjective of one noun of the list (`{:filter, f}`).
  defp group([{:non, _} = adjective, next | rest] = tokens, [], plural),
    do: group_adjective(adjective, next, rest, tokens, plural)

  # "Triggered ability or colorless spell", "creature or legendary spell".
  defp group([{kind, _} = adjective, {:noun, :spell} = next | rest] = tokens, [], plural)
       when kind == :supertype,
       do: group_adjective(adjective, next, rest, tokens, plural)

  defp group([{:word, w} = adjective, {:noun, :spell} = next | rest] = tokens, [], plural)
       when is_map_key(@qualities, w),
       do: group_adjective(adjective, next, rest, tokens, plural)

  # "Auras, Equipment, and modified creatures you control".
  defp group([{:word, w} = adjective, next | rest] = tokens, [], plural)
       when is_map_key(@states, w),
       do: group_adjective(adjective, next, rest, tokens, plural)

  defp group([token | rest] = tokens, acc, plural) do
    case noun(token) do
      {noun, plural?} -> group(rest, [noun | acc], plural or plural?)
      nil -> {Enum.reverse(acc), plural, tokens}
    end
  end

  defp group([], acc, plural), do: {Enum.reverse(acc), plural, []}

  defp group_adjective(adjective, next, rest, tokens, plural) do
    with {filter, []} <- adjective([adjective]),
         {noun, plural?} <- noun(next) do
      group(rest, [noun, {:filter, filter}], plural or plural?)
    else
      _ -> {[], plural, tokens}
    end
  end

  defp noun({:plural, token}) do
    case noun(token) do
      {noun, _} -> {noun, true}
      nil -> nil
    end
  end

  defp noun({kind, _} = token) when kind in [:type, :subtype, :noun], do: {token, false}
  defp noun(_), do: nil

  defp separator([:comma, {:word, w} | rest], _) when w in ["or", "and/or"], do: {:ok, rest}
  defp separator([{:word, w} | rest], _) when w in ["or", "and/or"], do: {:ok, rest}

  defp separator([:comma, {:word, "and"} | rest], determiner)
       when determiner != :target and not is_tuple(determiner),
       do: {:ok, rest}

  defp separator([:comma | rest], _), do: {:ok, rest}

  # "Wolves and Werewolves you control": with nothing targeted, "and" joins kinds too.
  defp separator([{:word, "and"} | rest], determiner)
       when determiner != :target and not is_tuple(determiner),
       do: {:ok, rest}

  defp separator(_, _), do: :error

  ## Qualifiers

  defp not_subtypes([{:subtype, s}, :comma, {:word, "or"} | rest], acc),
    do: not_subtypes(rest, [s | acc])

  defp not_subtypes([{:subtype, s}, :comma | rest], acc), do: not_subtypes(rest, [s | acc])
  defp not_subtypes([{:subtype, s}, {:word, "or"} | rest], acc), do: not_subtypes(rest, [s | acc])
  defp not_subtypes([{:subtype, s} | rest], acc), do: {Enum.reverse([s | acc]), rest}
  defp not_subtypes(_tokens, _acc), do: {[], []}

  defp excepted([{:plural, {kind, k}} | rest], acc) when kind in [:type, :subtype] do
    filter = if kind == :type, do: {:not_type, k}, else: {:not_subtype, k}

    case rest do
      [:comma, {:word, "and"} | more] -> excepted(more, [filter | acc])
      [{:word, "and"} | more] -> excepted(more, [filter | acc])
      [:comma | more] -> excepted(more, [filter | acc])
      _ -> {Enum.reverse([filter | acc]), rest}
    end
  end

  defp excepted(_tokens, _acc), do: {[], []}

  # "Any creature on the battlefield": a permanent, as every requirement here is unless it
  # says what zone.
  defp qualifiers([{:word, on}, {:word, "the"}, {:word, "battlefield"} | rest], acc, other)
       when on in ["on", "from"],
       do: qualifiers(rest, [:on_battlefield | acc], other)

  defp qualifiers(tokens, acc, other) do
    case qualifier(tokens) do
      {:other, rest} -> qualifiers(rest, acc, true)
      {{:all, filters}, rest} -> qualifiers(rest, Enum.reverse(filters) ++ acc, other)
      {filter, rest} -> qualifiers(rest, [filter | acc], other)
      nil -> {Enum.reverse(acc), other, tokens}
    end
  end

  # "That's a token or a Rabbit": either.
  defp qualifier([
         {:word, "that's"},
         {:word, "a"},
         {:noun, :token},
         {:word, "or"},
         {:word, "a"},
         {:subtype, subtype} | rest
       ]),
       do: {{:any_of, [[:token], [{:subtype, subtype}]]}, rest}

  # 105.2: "creature or planeswalker that's blue or red".
  defp qualifier([
         {:word, "that's"},
         {:colour, a},
         {:word, "or"},
         {:colour, b} | rest
       ]),
       do: {{:colours, [a, b]}, rest}

  # "Permanents you own and control".
  defp qualifier([{:word, "you"}, {:word, "own"}, {:word, "and"}, {:word, "control"} | rest]),
    do: {{:all, [{:owner, :you}, {:controller, :you}]}, rest}

  # "Creatures with defender".
  defp qualifier([{:word, "with"}, {:word, "defender"} | rest]), do: {{:with, :defender}, rest}

  # "Permanent you own that your opponents control".
  defp qualifier([
         {:word, "you"},
         {:word, "own"},
         {:word, "that"},
         {:word, "your"},
         {:plural, {:noun, :opponent}},
         {:word, "control"} | rest
       ]),
       do: {{:all, [{:owner, :you}, {:controller, :opponent}]}, rest}

  defp qualifier([{:word, "you"}, {:word, "own"} | rest]), do: {{:owner, :you}, rest}

  defp qualifier([{:word, "you"}, {:word, "control"} | rest]), do: {{:controller, :you}, rest}

  # 201.2: "a creature named Bruna, the Fading Light".
  defp qualifier([{:word, "named"}, {:name, name} | rest]), do: {{:named, name}, rest}

  # "Creatures you control named ~": the source's own name (`Target` reads it from the source).
  defp qualifier([{:word, "named"}, :self | rest]), do: {{:named, :self}, rest}

  # 701.3: "an Equipment that was attached to ~" (as ~ last existed, if it has left).
  defp qualifier([
         {:word, "that"},
         {:word, "was"},
         {:word, "attached"},
         {:word, "to"},
         :self | rest
       ]),
       do: {:was_attached_to_source, rest}

  # "Each creature except for tokens you control".
  defp qualifier([
         {:word, "except"},
         {:word, "for"},
         {:plural, {:noun, :token}},
         {:word, "you"},
         {:word, "control"} | rest
       ]),
       do: {{:any_of, [[:nontoken], [{:controller, :opponent}]]}, rest}

  # "Except for artifacts, lands, and Phyrexians": none of those kinds.
  defp qualifier([{:word, "except"}, {:word, "for"} | rest]) do
    case excepted(rest, []) do
      {[_ | _] = filters, rest} -> {{:all, filters}, rest}
      _ -> nil
    end
  end

  # "That isn't a Kraken, Leviathan, Merfolk, Octopus, or Serpent": none of them.
  defp qualifier([{:word, "that"}, {:word, "isn't"}, {:word, a} | rest]) when a in ["a", "an"] do
    case not_subtypes(rest, []) do
      {[_ | _] = subtypes, rest} -> {{:all, for(s <- subtypes, do: {:not_subtype, s})}, rest}
      _ -> nil
    end
  end

  # "Each creature that isn't of the chosen type": the creature type chosen as it resolves.
  defp qualifier([
         {:word, "that"},
         {:word, arent},
         {:word, "of"},
         {:word, "the"},
         {:word, "chosen"},
         {:word, "type"} | rest
       ])
       when arent in ["aren't", "isn't"],
       do: {{:not_subtype, :chosen}, rest}

  # 702.122c: "a Vehicle crewed by ~ this turn"; 702.171c: "a creature that saddled it this turn".
  defp qualifier([
         {:word, "crewed"},
         {:word, "by"},
         :self,
         {:word, "this"},
         {:word, "turn"} | rest
       ]),
       do: {:crewed_by_source, rest}

  defp qualifier([
         {:word, "that"},
         {:word, "saddled"},
         {:word, "it"},
         {:word, "this"},
         {:word, "turn"} | rest
       ]),
       do: {:saddled_source, rest}

  # 108.3: "a spell you don't own".
  defp qualifier([{:word, "you"}, {:word, "don't"}, {:word, "own"} | rest]),
    do: {{:owner, :opponent}, rest}

  # "Each nonland permanent whose controller was dealt combat damage by ~ this turn".
  defp qualifier([
         {:word, "whose"},
         {:word, "controller"},
         {:word, "was"},
         {:word, "dealt"},
         {:word, "combat"},
         {:word, "damage"},
         {:word, "by"},
         :self,
         {:word, "this"},
         {:word, "turn"} | rest
       ]),
       do: {:controller_dealt_combat_damage_by_source, rest}

  defp qualifier([
         {:word, "with"},
         {:word, "toughness"},
         {:number, n},
         {:word, "or"},
         {:word, "greater"} | rest
       ])
       when is_integer(n),
       do: {{:min_toughness, n}, rest}

  # "Any opponent may tap an untapped creature they control": the player doing it, whose
  # side it's seen from as "you control" is.
  defp qualifier([{:word, "they"}, {:word, "control"} | rest]), do: {{:controller, :you}, rest}

  defp qualifier([{:word, "an"}, {:noun, :opponent}, {:word, "controls"} | rest]),
    do: {{:controller, :opponent}, rest}

  # With two players, "you don't control" is the same as "an opponent controls", and the
  # defending player is the opponent.
  defp qualifier([{:word, "you"}, {:word, "don't"}, {:word, "control"} | rest]),
    do: {{:controller, :opponent}, rest}

  defp qualifier([{:word, "your"}, {:plural, {:noun, :opponent}}, {:word, "control"} | rest]),
    do: {{:controller, :opponent}, rest}

  # "Two target creatures controlled by different players": see `Doppelgang.Target`.
  defp qualifier([
         {:word, "controlled"},
         {:word, "by"},
         {:word, "different"},
         {:plural, {:noun, :player}} | rest
       ]),
       do: {:different_controllers, rest}

  # 614.12: "creatures you control of the chosen type", "of the chosen color": what the
  # source chose as it entered (`Object.chosen_type`, `Object.colour`).
  defp qualifier([{:word, "of"}, {:word, "the"}, {:word, "chosen"}, {:word, "type"} | rest]),
    do: {:chosen_type, rest}

  # (A name, a number or a quality of mana values chosen as it entered: the filter it is.)
  defp qualifier([{:word, "with"}, {:word, "the"}, {:word, "chosen"}, {:word, "name"} | rest]),
    do: {:chosen, rest}

  defp qualifier([
         {:word, "with"},
         {:word, "mana"},
         {:word, "value"},
         {:word, "equal"},
         {:word, "to"},
         {:word, "the"},
         {:word, "chosen"},
         {:word, "number"} | rest
       ]),
       do: {:chosen, rest}

  defp qualifier([
         {:word, "with"},
         {:word, "mana"},
         {:word, "value"},
         {:word, "of"},
         {:word, "the"},
         {:word, "chosen"},
         {:word, "quality"} | rest
       ]),
       do: {:chosen, rest}

  defp qualifier([{:word, "of"}, {:word, "the"}, {:word, "chosen"}, {:word, "color"} | rest]),
    do: {:chosen_colour, rest}

  # "Draw a card for each permanent you control of that type": the type chosen as the
  # effect resolves (`:chosen` stands for it, as for the choose-a-kind effect).
  defp qualifier([{:word, "of"}, {:word, "that"}, {:word, "type"} | rest]),
    do: {{:subtypes, [:chosen]}, rest}

  # "Target Equipment attached to that creature": the target before it (`Doppelgang.Target`).
  defp qualifier([{:word, "attached"}, {:word, "to"}, {:word, "that"}, {:type, :creature} | rest]),
    do: {:attached_to_it, rest}

  defp qualifier([{:word, "defending"}, {:noun, :player}, {:word, "controls"} | rest]),
    do: {{:controller, :opponent}, rest}

  # 303.4: of the player the source is attached to.
  defp qualifier([{:word, "enchanted"}, {:noun, :player}, {:word, "controls"} | rest]),
    do: {{:controller, :enchanted_player}, rest}

  defp qualifier([
         {:word, "that's"},
         {:word, "enchanted"},
         {:word, "or"},
         {:word, "equipped"} | rest
       ]),
       do: {{:any_of, [[:enchanted], [:equipped]]}, rest}

  defp qualifier([
         {:word, "that"},
         {:word, "are"},
         {:word, "enchanted"},
         {:word, "or"},
         {:word, "equipped"} | rest
       ]),
       do: {{:any_of, [[:enchanted], [:equipped]]}, rest}

  # A player who is a target, or the one last mentioned: worked out by the effect.
  defp qualifier([{:word, "target"}, {:noun, noun}, {:word, "controls"} | rest])
       when noun in [:player, :opponent],
       do: {{:controller, if(noun == :player, do: :target_player, else: :target_opponent)}, rest}

  defp qualifier([{:word, "that"}, {:noun, :player}, {:word, "controls"} | rest]),
    do: {{:controller, :that_player}, rest}

  defp qualifier([{:word, "target"}, {:noun, noun}, {:word, "owns"} | rest])
       when noun in [:player, :opponent],
       do: {{:owner, if(noun == :player, do: :target_player, else: :target_opponent)}, rest}

  defp qualifier([{:word, "from"}, {:word, "your"}, {:word, "graveyard"} | rest]),
    do: {:from_your_graveyard, rest}

  defp qualifier([{:word, "from"}, {:word, "a"}, {:word, "graveyard"} | rest]),
    do: {:from_a_graveyard, rest}

  defp qualifier([{:word, "from"}, {:word, "graveyards"} | rest]), do: {:from_a_graveyard, rest}

  # "Each player returns all cards ... from their graveyard": each player's own, as those
  # from every graveyard (see `in_graveyard/2`).
  defp qualifier([{:word, "from"}, {:word, "their"}, {:word, "graveyard"} | rest]),
    do: {:from_a_graveyard, rest}

  # "Up to two target cards from a single graveyard": all in the one (`Doppelgang.Target`).
  defp qualifier([{:word, "from"}, {:word, "a"}, {:word, "single"}, {:word, "graveyard"} | rest]),
    do: {{:all, [:from_a_graveyard, :single_graveyard]}, rest}

  defp qualifier([{:word, "from"}, {:word, "all"}, {:word, "graveyards"} | rest]),
    do: {:from_a_graveyard, rest}

  # A spell that targets one thing ("with a single target").
  defp qualifier([{:word, "with"}, {:word, "a"}, {:word, "single"}, {:word, "target"} | rest]),
    do: {:single_target, rest}

  defp qualifier([
         {:word, "from"},
         {:word, "an"},
         {:word, "opponent's"},
         {:word, "graveyard"} | rest
       ]),
       do: {:from_an_opponents_graveyard, rest}

  # "Return the top creature card of your graveyard": the one on top of the others there.
  defp qualifier([{:word, "of"}, {:word, "your"}, {:word, "graveyard"} | rest]),
    do: {{:all, [:from_your_graveyard, :topmost]}, rest}

  # 607.2a: "a creature card exiled with ~".
  defp qualifier([{:word, "exiled"}, {:word, "with"}, :self | rest]), do: {:exiled_with, rest}

  # "That was put there from anywhere this turn".
  defp qualifier([
         {:word, "that"},
         {:word, was},
         {:word, "put"},
         {:word, "there"},
         {:word, "from"},
         {:word, "anywhere"},
         {:word, "this"},
         {:word, "turn"} | rest
       ])
       when was in ["was", "were"],
       do: {:put_there_this_turn, rest}

  # "A creature card from a graveyard that was put there this turn".
  defp qualifier([
         {:word, "that"},
         {:word, was},
         {:word, "put"},
         {:word, "there"},
         {:word, "this"},
         {:word, "turn"} | rest
       ])
       when was in ["was", "were"],
       do: {:put_there_this_turn, rest}

  # "... that were put there from the battlefield this turn": a card that died, or was
  # otherwise put into the graveyard from the battlefield.
  defp qualifier([
         {:word, "that"},
         {:word, was},
         {:word, "put"},
         {:word, "there"},
         {:word, "from"},
         {:word, "the"},
         {:word, "battlefield"},
         {:word, "this"},
         {:word, "turn"} | rest
       ])
       when was in ["was", "were"],
       do: {{:put_there_this_turn, :battlefield}, rest}

  # "All other permanents with the same name as that permanent": the object last targeted
  # (`Doppelgang.Oracle` works out which).
  defp qualifier([
         {:word, "with"},
         {:word, "the"},
         {:word, "same"},
         {:word, "name"},
         {:word, "as"},
         {:word, "that"},
         _noun | rest
       ]),
       do: {{:same_name, :it}, rest}

  # "A creature that entered this turn": a permanent that came to the battlefield this turn.
  defp qualifier([
         {:word, "that"},
         {:word, "entered"},
         {:word, "this"},
         {:word, "turn"} | rest
       ]),
       do: {:entered_this_turn, rest}

  # 702.122c: "target creature that crewed it this turn", tapped for the source's crew cost.
  defp qualifier([
         {:word, "that"},
         {:word, "crewed"},
         {:word, "it"},
         {:word, "this"},
         {:word, "turn"} | rest
       ]),
       do: {:crewed_source, rest}

  # "Each creature that attacked this turn": declared as an attacker, still attacking or not.
  defp qualifier([{:word, "that"}, {:word, "attacked"}, {:word, "this"}, {:word, "turn"} | rest]),
    do: {:attacked_this_turn, rest}

  # 107.3: "a spell with {X} in its mana cost".
  defp qualifier([
         {:word, "with"},
         {:mana, :x},
         {:word, "in"},
         {:word, its},
         {:word, "mana"},
         {:word, cost} | rest
       ])
       when {its, cost} in [{"its", "cost"}, {"their", "costs"}],
       do: {:x_in_cost, rest}

  # "With power or toughness 4 or greater".
  defp qualifier([
         {:word, "with"},
         {:word, "power"},
         {:word, "or"},
         {:word, "toughness"},
         {:number, n},
         {:word, "or"},
         {:word, "greater"} | rest
       ])
       when is_integer(n),
       do: {{:min_power_or_toughness, n}, rest}

  # Converge: "with mana value less than or equal to the number of colors of mana spent to cast ~".
  defp qualifier([
         {:word, "with"},
         {:word, "mana"},
         {:word, "value"},
         {:word, "less"},
         {:word, "than"},
         {:word, "or"},
         {:word, "equal"},
         {:word, "to"},
         {:word, "the"},
         {:word, "number"},
         {:word, "of"},
         {:word, colors},
         {:word, "of"},
         {:word, "mana"},
         {:word, "spent"},
         {:word, "to"},
         {:word, "cast"},
         :self | rest
       ])
       when colors in ["color", "colors"],
       do: {{:max_mana_value, :source_colours_spent}, rest}

  # "Target creature you control that's attacking alone" (506.5).
  defp qualifier([{:word, "that's"}, {:word, "attacking"}, {:word, "alone"} | rest]),
    do: {:attacking_alone, rest}

  # "Target creature that dealt damage this turn" (120.1), to anything.
  defp qualifier([
         {:word, "that"},
         {:word, "dealt"},
         {:word, "damage"},
         {:word, "this"},
         {:word, "turn"} | rest
       ]),
       do: {:dealt_damage_as_source_this_turn, rest}

  # "An Equipment attached to ~".
  defp qualifier([{:word, "attached"}, {:word, "to"}, :self | rest]),
    do: {:attached_to_source, rest}

  # 509.1g-h: "creatures blocking ~", "blocked by ~", "blocking or blocked by ~".
  defp qualifier([
         {:word, "blocking"},
         {:word, "or"},
         {:word, "blocked"},
         {:word, "by"},
         :self | rest
       ]),
       do: {{:combat_with, :either, :source}, rest}

  defp qualifier([{:word, "blocking"}, :self | rest]),
    do: {{:combat_with, :blocking, :source}, rest}

  defp qualifier([{:word, "blocked"}, {:word, "by"}, :self | rest]),
    do: {{:combat_with, :blocked_by, :source}, rest}

  # "Target Aura attached to a creature", "Auras attached to permanents you control".
  defp qualifier([{:word, "attached"}, {:word, "to"} | rest]) do
    with {:ok, %__MODULE__{determiner: d} = host, rest} when d in [:a, nil] <- parse(rest),
         {:ok, requirement} <- requirement(host),
         kind when kind in [:creature, :permanent] <-
           if(is_tuple(requirement), do: elem(requirement, 0), else: requirement) do
      {{:host_is, requirement}, rest}
    else
      _ -> nil
    end
  end

  # "Each creature you control that you've put one or more +1/+1 counters on this turn".
  defp qualifier([
         {:word, "that"},
         {:word, "you've"},
         {:word, "put"},
         {:number, 1},
         {:word, "or"},
         {:word, "more"},
         {:plural, {:counter, kind}},
         {:word, "on"},
         {:word, "this"},
         {:word, "turn"} | rest
       ]),
       do: {{:counters_put_this_turn, kind}, rest}

  # "Target creature that was dealt damage this turn" (120.1).
  defp qualifier([
         {:word, "that"},
         {:word, was},
         {:word, "dealt"},
         {:word, "damage"},
         {:word, "this"},
         {:word, "turn"} | rest
       ])
       when was in ["was", "were"],
       do: {:dealt_damage_this_turn, rest}

  # The cards an instruction just before put into a graveyard (milled), as they are now.
  defp qualifier([{:word, "from"}, {:word, "among"}, {:word, "them"} | rest]),
    do: {:from_among, rest}

  defp qualifier([
         {:word, "from"},
         {:word, "among"},
         {:word, "the"},
         {:word, "milled"},
         {:plural, {:noun, :card}} | rest
       ]),
       do: {:from_among, rest}

  defp qualifier([{:word, "milled"}, {:word, "this"}, {:word, "way"} | rest]),
    do: {:from_among, rest}

  defp qualifier([
         {:word, "from"},
         {:word, "among"},
         {:word, "the"},
         {:plural, {:noun, :card}},
         {:word, "milled"},
         {:word, "this"},
         {:word, "way"} | rest
       ]),
       do: {:from_among, rest}

  defp qualifier([
         {:word, "with"},
         {:word, "power"},
         {:number, n},
         {:word, "or"},
         {:word, b} | rest
       ])
       when is_integer(n) and b in ["less", "greater"],
       do: {{if(b == "less", do: :max_power, else: :min_power), n}, rest}

  # "Planeswalker or battle your opponents have": they control the one, protect the other.
  defp qualifier([{:word, "your"}, {:plural, {:noun, :opponent}}, {:word, "have"} | rest]),
    do: {:held_by_opponent, rest}

  # "With power less than or equal to the amassed Army's power": an amount worked out as the ability
  # triggers (`{:now, amount}`), before its target is chosen.
  defp qualifier([
         {:word, "with"},
         {:word, "power"},
         {:word, "less"},
         {:word, "than"},
         {:word, "or"},
         {:word, "equal"},
         {:word, "to"} | amount
       ]) do
    case Doppelgang.Oracle.Quantity.parse(amount) do
      {:ok, {:now, _} = q, rest} -> {{:max_power, {:amount, q}}, rest}
      _ -> nil
    end
  end

  # "With power X or less" (107.3): X, wherever it's said what that is.
  defp qualifier([
         {:word, "with"},
         {:word, stat},
         {:number, :x},
         {:word, "or"},
         {:word, way} | rest
       ])
       when stat in ["power", "toughness"] and way in ["less", "greater"] do
    kind =
      case {stat, way} do
        {"power", "less"} -> :max_power
        {"power", "greater"} -> :min_power
        {"toughness", "less"} -> :max_toughness
        {"toughness", "greater"} -> :min_toughness
      end

    {{kind, :x}, rest}
  end

  # "With power or toughness 2 or less": either is.
  defp qualifier([
         {:word, "with"},
         {:word, "power"},
         {:word, "or"},
         {:word, "toughness"},
         {:number, n},
         {:word, "or"},
         {:word, "less"} | rest
       ])
       when is_integer(n),
       do: {{:any_of, [[{:max_power, n}], [{:max_toughness, n}]]}, rest}

  # 702.134a, 702.149a: "with lesser power", "with greater power", than the source's.
  defp qualifier([{:word, "with"}, {:word, than}, {:word, "power"} | rest])
       when than in ["lesser", "greater"],
       do: {{:power_than_source, if(than == "lesser", do: :less, else: :greater)}, rest}

  defp qualifier([
         {:word, "with"},
         {:word, "total"},
         {:word, "power"},
         {:word, "and"},
         {:word, "toughness"},
         {:number, n},
         {:word, "or"},
         {:word, "less"} | rest
       ])
       when is_integer(n),
       do: {{:max_total_power_toughness, n}, rest}

  # 202.1: "with mana cost {0} or {1}": one of those costs exactly.
  defp qualifier([{:word, "with"}, {:word, "mana"}, {:word, "cost"}, {:mana, m} | rest]) do
    {costs, rest} = mana_costs([{:word, "or"}, {:mana, m} | rest], [])
    {{:mana_costs, costs}, rest}
  end

  # 202.3: "with an even mana value", "with an odd mana value".
  defp qualifier([
         {:word, "with"},
         {:word, "an"},
         {:word, parity},
         {:word, "mana"},
         {:word, "value"} | rest
       ])
       when parity in ["even", "odd"],
       do: {if(parity == "even", do: :even_mana_value, else: :odd_mana_value), rest}

  # "With mana value 4, 5, or 6".
  defp qualifier([
         {:word, "with"},
         {:word, "mana"},
         {:word, "value"},
         {:number, a},
         :comma,
         {:number, b},
         :comma,
         {:word, "or"},
         {:number, c} | rest
       ])
       when is_integer(a) and is_integer(b) and is_integer(c),
       do: {{:any_of, for(n <- [a, b, c], do: [{:mana_value, n}])}, rest}

  # "With mana value less than or equal to your devotion to black", "... to the number of creatures
  # sacrificed this way" (as many as were chosen).
  defp qualifier([
         {:word, "with"},
         {:word, "mana"},
         {:word, "value"},
         {:word, "less"},
         {:word, "than"},
         {:word, "or"},
         {:word, "equal"},
         {:word, "to"} | [{:word, w}, second | _] = amount
       ])
       when w == "your" or (w == "the" and second == {:word, "number"}) do
    sacrificed = [
      {:word, "the"},
      {:word, "number"},
      {:word, "of"},
      {:plural, {:type, :creature}},
      {:word, "sacrificed"},
      {:word, "this"},
      {:word, "way"}
    ]

    if List.starts_with?(amount, sacrificed) do
      {{:max_mana_value, {:amount, :x}}, Enum.drop(amount, length(sacrificed))}
    else
      case Doppelgang.Oracle.Quantity.parse(amount) do
        {:ok, {kind, _} = q, rest} when kind == :devotion ->
          {{:max_mana_value, {:amount, q}}, rest}

        _ ->
          nil
      end
    end
  end

  # "With mana value equal to that spell's mana value": the spell the ability triggered for's
  # (`Doppelgang.Triggers`).
  defp qualifier([
         {:word, "with"},
         {:word, "mana"},
         {:word, "value"},
         {:word, "equal"},
         {:word, "to"},
         {:word, "that"},
         {:word, "spell's"},
         {:word, "mana"},
         {:word, "value"} | rest
       ]),
       do: {:mana_value_of_subject, rest}

  # "Target creature attacking you": the player, not a planeswalker of theirs.
  defp qualifier([{:word, "attacking"}, {:word, "you"} | rest]), do: {:attacking_you, rest}

  # "With mana value 3 or less", "4 or greater", "2".
  defp qualifier([{:word, "with"}, {:word, "mana"}, {:word, "value"}, {:number, n} | rest])
       when is_integer(n) do
    case rest do
      [{:word, "or"}, {:word, "less"} | rest] -> {{:max_mana_value, n}, rest}
      [{:word, "or"}, {:word, "greater"} | rest] -> {{:min_mana_value, n}, rest}
      rest -> {{:mana_value, n}, rest}
    end
  end

  # "With mana value less than X" (202.3e): {n - 1} or less once X is n.
  defp qualifier([
         {:word, "with"},
         {:word, "mana"},
         {:word, "value"},
         {:word, "less"},
         {:word, "than"},
         {:number, :x} | rest
       ]),
       do: {{:max_mana_value, {:below, :x}}, rest}

  # "With toughness 2 or less", "X or less" (worked out as the target is chosen).
  defp qualifier([
         {:word, "with"},
         {:word, "toughness"},
         {:number, n},
         {:word, "or"},
         {:word, "less"} | rest
       ]),
       do: {{:max_toughness, n}, rest}

  # "With total mana value 6 or less": of all those chosen, together.
  defp qualifier([
         {:word, "with"},
         {:word, "total"},
         {:word, "mana"},
         {:word, "value"},
         {:number, n},
         {:word, "or"},
         {:word, "less"} | rest
       ])
       when is_integer(n),
       do: {{:total_mana_value, n}, rest}

  # "Each creature you control with toughness greater than its power".
  defp qualifier([
         {:word, "with"},
         {:word, "toughness"},
         {:word, "greater"},
         {:word, "than"},
         {:word, its},
         {:word, "power"} | rest
       ])
       when its in ["its", "their"],
       do: {:toughness_above_power, rest}

  # 113.7a: "target activated or triggered ability you control from an enchantment source".
  defp qualifier([
         {:word, "from"},
         {:word, a},
         {:type, type},
         {:noun, :source} | rest
       ])
       when a in ["a", "an"],
       do: {{:source_type, type}, rest}

  # "A creature dealt damage this turn by a source you controlled" (as it dealt the damage).
  defp qualifier([
         {:word, "dealt"},
         {:word, "damage"},
         {:word, "this"},
         {:word, "turn"},
         {:word, "by"},
         {:word, "a"},
         {:noun, :source},
         {:word, "you"},
         {:word, "controlled"} | rest
       ]),
       do: {{:damaged_this_turn_by, :you}, rest}

  # "Each permanent you control that's a creature or Vehicle".
  # "A spell that's white, blue, black, or red".
  defp qualifier([{:word, "that's"}, {:colour, _} = colour | rest]) do
    {colours, rest} = colours([colour | rest], [])
    {{:colours, colours}, rest}
  end

  defp qualifier([{:word, "that's"}, {:word, a} | rest]) when a in ["a", "an"] do
    case nouns(rest, :a) do
      {[_ | _] = groups, false, rest} ->
        filters =
          Enum.map(groups, fn
            [{:type, t}] when t in @type_atoms -> {:types, [t]}
            [{:subtype, s}] -> {:subtype, s}
            _ -> nil
          end)

        cond do
          nil in filters -> nil
          match?([_], filters) -> {hd(filters), rest}
          true -> {{:or, filters}, rest}
        end

      _ ->
        nil
    end
  end

  # 205.2a: "a permanent that shares a card type with the chosen card", the target chosen
  # before (`Doppelgang.Oracle` says which).
  defp qualifier([
         {:word, "that"},
         {:word, "shares"},
         {:word, "a"},
         {:noun, :card},
         {:word, "type"},
         {:word, "with"},
         {:word, "the"},
         {:word, "chosen"},
         {:noun, :card} | rest
       ]),
       do: {{:shares_card_type, :it}, rest}

  # Than the object that triggered the ability.
  defp qualifier([
         {:word, "with"},
         {:word, "lesser"},
         {:word, "mana"},
         {:word, "value"} | rest
       ]),
       do: {:lesser_than_subject, rest}

  # "Other than that creature": the one that triggered the ability.
  defp qualifier([{:word, "other"}, {:word, "than"}, {:word, "that"}, {:type, :creature} | rest]),
    do: {:not_subject, rest}

  # "That entered the battlefield this turn".
  defp qualifier([
         {:word, "that"},
         {:word, "entered"},
         {:word, "the"},
         {:word, "battlefield"},
         {:word, "this"},
         {:word, "turn"} | rest
       ]),
       do: {:entered_this_turn, rest}

  # "An Aura card with mana value less than or equal to that Aura": the object that triggered the
  # ability.
  defp qualifier([
         {:word, "with"},
         {:word, "mana"},
         {:word, "value"},
         {:word, "less"},
         {:word, "than"},
         {:word, "or"},
         {:word, "equal"},
         {:word, "to"},
         {:word, "that"},
         {kind, _} | rest
       ])
       when kind in [:subtype, :type, :noun],
       do: {{:max_mana_value, {:amount, {:mana_value, :subject}}}, rest}

  # "With mana value less than or equal to the amount of life you gained this turn": an
  # amount worked out as the effect looks at the card.
  defp qualifier([
         {:word, "with"},
         {:word, "mana"},
         {:word, "value"},
         {:word, "less"},
         {:word, "than"},
         {:word, "or"},
         {:word, "equal"},
         {:word, "to"},
         {:word, "the"},
         {:word, "amount"} | amount
       ]) do
    with {:ok, q, rest} <-
           Doppelgang.Oracle.Quantity.parse([{:word, "the"}, {:word, "amount"} | amount]),
         do: {{:max_mana_value, if(q == {:mana_spent, :self}, do: q, else: {:amount, q})}, rest},
         else: (_ -> nil)
  end

  # 201.2: "(and) with a different name than each Aura you control".
  defp qualifier(
         [{:word, "and"}, {:word, "with"}, {:word, "a"}, {:word, "different"} | _] = tokens
       ),
       do: qualifier(tl(tokens))

  defp qualifier([
         {:word, "with"},
         {:word, "a"},
         {:word, "different"},
         {:word, "name"},
         {:word, "than"} | rest
       ]) do
    with {:ok, %__MODULE__{determiner: :each} = object, rest} <- parse(rest),
         {:ok, requirement} <- requirement(object),
         do: {{:name_unlike, requirement}, rest},
         else: (_ -> nil)
  end

  # "With mana value less than or equal to ~'s power" (the source's, as it's chosen).
  defp qualifier([
         {:word, "with"},
         {:word, "mana"},
         {:word, "value"},
         {:word, "less"},
         {:word, "than"},
         {:word, "or"},
         {:word, "equal"},
         {:word, "to"},
         :self,
         {:word, "'s"},
         {:word, "power"} | rest
       ]),
       do: {{:max_mana_value, :source_power}, rest}

  # "With mana value equal to the number of charge counters on ~": the source's, as it
  # last existed if it has left (Engineered Explosives is sacrificed to pay for this).
  defp qualifier([
         {:word, "with"},
         {:word, "mana"},
         {:word, "value"},
         {:word, "equal"},
         {:word, "to"},
         {:word, "the"},
         {:word, "number"},
         {:word, "of"} | counted
       ]) do
    case Doppelgang.Oracle.Quantity.count(counted) do
      {:ok, {:source_counters, _} = quantity, rest} -> {{:mana_value, quantity}, rest}
      _ -> nil
    end
  end

  # "With mana value X", "X or less": the X of the spell or ability (202.3e).
  # "With no abilities".
  defp qualifier([{:word, "with"}, {:word, "no"}, {:plural, {:noun, :ability}} | rest]),
    do: {:no_abilities, rest}

  # "With mana value X plus 1".
  defp qualifier([
         {:word, "with"},
         {:word, "mana"},
         {:word, "value"},
         {:number, :x},
         {:word, "plus"},
         {:number, n} | rest
       ])
       when is_integer(n),
       do: {{:mana_value, {:plus, n, :x}}, rest}

  defp qualifier([{:word, "with"}, {:word, "mana"}, {:word, "value"}, {:number, :x} | rest]) do
    case rest do
      [{:word, "or"}, {:word, "less"} | rest] -> {{:max_mana_value, :x}, rest}
      rest -> {{:mana_value, :x}, rest}
    end
  end

  # 208.4: "creatures you control each with power greater than its base power".
  # "Creature cards each with mana value 2 or less": each of them, as "with" says of one.
  defp qualifier([{:word, "each"}, {:word, "with"} | rest]) do
    case qualifier([{:word, "with"} | rest]) do
      {:power_above_base, rest} ->
        {:power_above_base, rest}

      {{limit, n}, rest} when limit in [:max_mana_value, :min_mana_value, :mana_value] ->
        {{limit, n}, rest}

      _ ->
        nil
    end
  end

  # "With power greater than its base power", "... that creature's base power" (208.4:
  # power after effects that set it, before counters and modifications).
  defp qualifier([{:word, "with"}, {:word, "power"}, {:word, "greater"}, {:word, "than"} | rest]) do
    case rest do
      [{:word, "that"}, {:word, "creature's"} | rest] -> base_power(rest)
      [{:word, its} | rest] when its in ["its", "their"] -> base_power(rest)
      _ -> nil
    end
  end

  defp qualifier([{:word, "with"}, {:keyword, a}, {:word, "or"}, {:keyword, b} | rest]),
    do: {{:any_of, [[{:with, a}], [{:with, b}]]}, rest}

  # 105.2: "that's one or more colors".
  defp qualifier([
         {:word, "that's"},
         {:number, 1},
         {:word, "or"},
         {:word, "more"},
         {:word, "colors"} | rest
       ]),
       do: {:coloured, rest}

  defp qualifier([{:word, "without"}, {:keyword, k} | rest]), do: {{:without, k}, rest}
  # 702.164: whatever its number.
  defp qualifier([{:word, "with"}, {:word, "toxic"} | rest]), do: {{:with, :toxic}, rest}
  defp qualifier([{:word, "with"}, {:keyword, k} | rest]), do: {{:with, k}, rest}

  # "With a +1/+1 counter on it", "with +1/+1 counters on them".
  defp qualifier([
         {:word, "with"},
         {:word, a},
         {:counter, kind},
         {:word, "on"},
         {:word, "it"} | rest
       ])
       when a in ["a", "an"],
       do: {{:counter, kind}, rest}

  defp qualifier([
         {:word, "with"},
         {:plural, {:counter, kind}},
         {:word, "on"},
         {:word, "them"} | rest
       ]),
       do: {{:counter, kind}, rest}

  # "That doesn't have a +1/+1 counter on it".
  defp qualifier([
         {:word, "that"},
         {:word, "doesn't"},
         {:word, "have"},
         {:word, a},
         {:counter, kind},
         {:word, "on"},
         {:word, "it"} | rest
       ])
       when a in ["a", "an"],
       do: {{:no_counter, kind}, rest}

  # "With counters on them": any kind.
  defp qualifier([
         {:word, "with"},
         {:word, "no"},
         {:word, "counters"},
         {:word, "on"},
         {:word, "it"} | rest
       ]),
       do: {{:not_all, [{:counter, :any}]}, rest}

  defp qualifier([{:word, "with"}, {:word, "counters"}, {:word, "on"}, {:word, "them"} | rest]),
    do: {{:counter, :any}, rest}

  # "With one or more counters on it".
  defp qualifier([
         {:word, "with"},
         {:number, 1},
         {:word, "or"},
         {:word, "more"},
         {:word, "counters"},
         {:word, "on"},
         {:word, "it"} | rest
       ]),
       do: {{:counter, :any}, rest}

  # "With a counter on it": of any kind.
  defp qualifier([
         {:word, "with"},
         {:word, "a"},
         {:word, "counter"},
         {:word, "on"},
         {:word, "it"} | rest
       ]),
       do: {{:counter, :any}, rest}

  # "Other than enchanted creature [or ~]": what the source is attached to.
  defp qualifier([
         {:word, "other"},
         {:word, "than"},
         {:word, attached},
         {:type, :creature} | rest
       ])
       when attached in ["enchanted", "equipped"] do
    case rest do
      [{:word, "or"}, :self | rest] -> {{:all, [:not_host, :another]}, rest}
      rest -> {:not_host, rest}
    end
  end

  # 201.2: "that doesn't have the same name as a Room you control".
  defp qualifier([
         {:word, "that"},
         {:word, "doesn't"},
         {:word, "have"},
         {:word, "the"},
         {:word, "same"},
         {:word, "name"},
         {:word, "as"} | rest
       ]) do
    with {:ok, %__MODULE__{determiner: :a} = object, rest} <- parse(rest),
         {:ok, requirement} <- requirement(object),
         do: {{:name_unlike, requirement}, rest},
         else: (_ -> nil)
  end

  defp qualifier([{:word, "other"}, {:word, "than"}, :self | rest]), do: {:other, rest}

  # Than the permanent that gave the ability.
  defp qualifier([{:word, "other"}, {:word, "than"}, :granter | rest]),
    do: {{:not_ids, [:granter]}, rest}

  # "A card other than a basic land card".
  defp qualifier([{:word, "other"}, {:word, "than"}, {:word, a} | rest]) when a in ["a", "an"] do
    case adjectives(rest, []) do
      {adjectives, [{:type, type}, {:noun, :card} | rest]} ->
        {{:not_all, adjectives ++ [{:types, [type]}]}, rest}

      _ ->
        nil
    end
  end

  # "A creature with the greatest power among creatures they control": one of their
  # creatures that has the most power (the sacrificing player's).
  defp qualifier([
         {:word, "with"},
         {:word, "the"},
         {:word, "greatest"},
         {:word, "power"},
         {:word, "among"},
         {:plural, {:type, :creature}},
         {:word, "they"},
         {:word, "control"} | rest
       ]),
       do: {:greatest_power, rest}

  # "With the greatest power among creatures on the battlefield": tied for it, too.
  defp qualifier([
         {:word, "with"},
         {:word, "the"},
         {:word, "greatest"},
         {:word, "power"},
         {:word, "among"},
         {:plural, {:type, :creature}},
         {:word, "on"},
         {:word, "the"},
         {:word, "battlefield"} | rest
       ]),
       do: {{:greatest_power, :all}, rest}

  # "that targets you or a creature you control": a spell or ability with one of those
  # among its targets (`{:targets, [:you | requirements]}`).
  defp qualifier([{:word, "that"}, {:word, "targets"} | rest]) do
    case targets_list(rest, []) do
      {[], _} -> nil
      {targeted, rest} -> {{:targets, targeted}, rest}
    end
  end

  defp qualifier(_), do: nil

  defp mana_costs([{:word, "or"}, {:mana, _} | _] = [_ | tokens], acc) do
    {mana, rest} = Enum.split_while(tokens, &match?({:mana, _}, &1))
    mana_costs(rest, acc ++ [for({:mana, m} <- mana, do: m)])
  end

  defp mana_costs(rest, acc), do: {acc, rest}

  defp base_power([{:word, "base"}, {:word, "power"} | rest]), do: {:power_above_base, rest}
  defp base_power(_tokens), do: nil

  defp targets_list([{:word, "you"} | rest], acc), do: targets_more(rest, acc ++ [:you])

  defp targets_list(tokens, acc) do
    with {:ok, object, rest} <- parse(tokens),
         {:ok, requirement} <- requirement(object) do
      targets_more(rest, acc ++ [requirement])
    else
      _ -> {acc, tokens}
    end
  end

  defp targets_more([{:word, "or"} | rest] = tokens, acc) do
    case targets_list(rest, acc) do
      {^acc, _} -> {acc, tokens}
      more -> more
    end
  end

  defp targets_more(rest, acc), do: {acc, rest}

  ## Requirements

  defp kind([[{:noun, :player}]], []), do: {:ok, :player}

  # "Target player or planeswalker", "target opponent or planeswalker" (115.4).
  defp kind([[{:noun, who}], [{:type, :planeswalker}]], [])
       when who in [:player, :opponent],
       do: {:ok, {:any_of, [who, {:permanent, [{:types, [:planeswalker]}]}]}}

  defp kind([[{:noun, :opponent}]], []), do: {:ok, :opponent}
  defp kind([[{:noun, :spell}]], []), do: {:ok, :spell}
  defp kind([[{:noun, :spell}], [{:noun, :ability}]], []), do: {:ok, :spell_or_ability}

  defp kind([[{:noun, :spell}], [{:noun, :ability}]], [filter] = filters)
       when filter == :single_target or (is_tuple(filter) and elem(filter, 0) == :targets),
       do: {:ok, {:spell_or_ability, filters}}

  defp kind(
         [
           [{:noun, :spell}],
           [{:noun, :activated}, {:noun, :ability}],
           [{:noun, :triggered}, {:noun, :ability}]
         ],
         []
       ),
       do: {:ok, :spell_or_ability}

  # 113.7: abilities on the stack, not spells ("target activated or triggered ability").
  defp kind([[{:noun, :activated}], [{:noun, :triggered}, {:noun, :ability}]], filters),
    do: {:ok, {:ability, filters}}

  defp kind([[{:noun, :triggered}, {:noun, :ability}]], filters),
    do: {:ok, {:ability, [:triggered | filters]}}

  defp kind([[{:noun, :activated}, {:noun, :ability}]], filters),
    do: {:ok, {:ability, [:activated | filters]}}

  defp kind([[{:noun, :spell}]] = nouns, filters) do
    with :error <- spell_kind(nouns, filters), do: {:ok, {:spell, filters}}
  end

  defp kind([[{:type, :creature}]], []), do: {:ok, :creature}
  defp kind([[{:type, :creature}]], filters), do: {:ok, {:creature, filters}}
  defp kind([[{:noun, :permanent}]], filters), do: {:ok, {:permanent, filters}}

  # 609.7: a source of damage, a permanent or a spell.
  defp kind([[{:noun, :source}]], [{:controller, _}] = filters), do: {:ok, {:source, filters}}

  defp kind(nouns, filters) when nouns != [] do
    case spell_kind(nouns, filters) do
      {:ok, requirement} -> {:ok, requirement}
      :error -> other_kind(nouns, filters)
    end
  end

  # "Target instant or sorcery spell", "target creature spell or planeswalker spell"
  # (... "with a single target", 115.10.)
  defp other_kind([[{:subtype, subtype}, {:noun, :spell}]], [{:targets, _} = targets]),
    do: {:ok, {:spell, [{:subtypes, [subtype]}, targets]}}

  defp other_kind(nouns, filters) do
    {init, [last]} = Enum.split(nouns, -1)

    with [{:type, type}, {:noun, :spell}] <- last,
         true <- Enum.all?(filters, &(&1 == :single_target or match?({:targets, _}, &1))),
         {:ok, types} <- spell_types(init) do
      {:ok, {:spell, [{:types, types ++ [type]} | filters]}}
    else
      _ -> kind_of(init, last, filters)
    end
  end

  defp among_limit?({:max_mana_value, n}), do: is_integer(n)

  defp among_limit?({kind, _}),
    do:
      kind in [:not_type, :not_subtype, :subtypes, :supertype, :not_supertype, :colours] or
        kind in [:not_colour, :types, :max_power, :min_power, :min_mana_value, :mana_value]

  defp among_limit?(limit) when limit in [:even_mana_value, :odd_mana_value], do: true
  defp among_limit?(_limit), do: false

  # "Each artifact creature and/or Vehicle you control": what fits any one of the kinds
  # (not targeted: a target has one requirement).
  defp any_of(%__MODULE__{determiner: determiner, nouns: [_, _ | _] = nouns} = object)
       when determiner in [:each, :all, nil] do
    Enum.reduce_while(nouns, {:ok, []}, fn group, {:ok, acc} ->
      case requirement_of(%{object | nouns: [group]}) do
        {:ok, {kind, _} = requirement} when kind in [:creature, :permanent] ->
          {:cont, {:ok, acc ++ [requirement]}}

        _ ->
          {:halt, :error}
      end
    end)
    |> case do
      {:ok, requirements} -> {:ok, {:any_of, requirements}}
      :error -> :error
    end
  end

  # "Target Saga or enchantment creature you control": a target has the one requirement, what's
  # said of a permanent of either kind.
  defp any_of(%__MODULE__{determiner: d, nouns: [_, _ | _] = nouns} = object)
       when d in [:target, :a] do
    groups =
      for group <- nouns do
        for token <- group do
          case token do
            {:type, type} when type in @type_atoms -> {:types, [type]}
            {:subtype, subtype} -> {:subtypes, [subtype]}
            _ -> nil
          end
        end
      end

    # "Enchanted creature or enchantment creature": the first alone is enchanted, or the second would say
    # nothing.
    [first | others] = groups

    {groups, object} =
      if object.adjectives != [] and Enum.any?(others, &(&1 != first and first -- &1 == [])),
        do: {[first ++ object.adjectives | others], %{object | adjectives: []}},
        else: {groups, object}

    # (A card, spell or player is none.)
    if Enum.any?(groups, &(nil in &1 or &1 == [])) or
         Enum.any?(object.qualifiers, &(not match?({:controller, _}, &1))),
       do: :error,
       else:
         with(
           {:ok, {:permanent, filters}} <-
             requirement_of(%{object | nouns: [[{:noun, :permanent}]]}),
           do: {:ok, {:permanent, [{:any_of, groups} | filters]}}
         )
  end

  # "Target activated ability, triggered ability, or noncreature spell", "target triggered ability or
  # colorless spell": an ability of either kind (113.7), or a spell with the qualities said of it.
  defp any_of(_object), do: :error

  # "Target creature or legendary spell": the last kind's "spell" is each's.
  defp ability_or_spell(%__MODULE__{
         determiner: :target,
         nouns: [_, _ | _] = nouns,
         adjectives: [],
         qualifiers: []
       })
       when nouns != [] do
    case List.last(nouns) do
      [{:filter, _} | _] = last ->
        if List.last(last) == {:noun, :spell} and
             not Enum.any?(nouns, &(List.last(&1) == {:noun, :ability})) do
          with {:ok, kinds} <- spell_kinds(nouns), do: {:ok, {:spell, [{:any_of, kinds}]}}
        else
          abilities_or_spell(nouns, [])
        end

      _ ->
        abilities_or_spell(nouns, [])
    end
  end

  defp ability_or_spell(%__MODULE__{nouns: nouns, qualifiers: [], other: false} = object),
    do: abilities_or_spell(nouns, object.adjectives)

  defp ability_or_spell(_object), do: :error

  defp abilities_or_spell(nouns, adjectives) do
    {abilities, spells} = Enum.split_with(nouns, &(List.last(&1) == {:noun, :ability}))

    kinds =
      for ability <- abilities do
        case ability do
          [{:noun, kind}, {:noun, :ability}] when kind in [:activated, :triggered] -> kind
          _ -> nil
        end
      end

    with [_ | _] <- kinds,
         false <- nil in kinds,
         [spell] <- spells,
         [{:noun, :spell}] <- Enum.reject(spell, &match?({:filter, _}, &1)) do
      its = for {:filter, f} <- spell, do: f
      filters = if Enum.sort(kinds) == [:activated, :triggered], do: [], else: kinds
      {:ok, {:any_of, [{:ability, filters}, {:spell, adjectives ++ its}]}}
    else
      _ -> :error
    end
  end

  # "A kicked spell", "an Elf spell", "a red permanent spell", "a creature spell with mana
  # value 4 or greater", "an instant or sorcery spell", "a spell from your graveyard"
  # (601.2a: cast from there): each noun group a kind of spell it may be, and the
  # qualities it has.
  defp spell_kind(nouns, filters) do
    filters =
      Enum.map(filters, fn
        :from_your_graveyard -> {:cast_from, :graveyard}
        filter -> filter
      end)

    with {:noun, :spell} <- nouns |> List.last() |> List.last(),
         true <- Enum.all?(filters, &spell_filter?/1),
         {:ok, kinds} <- spell_kinds(nouns) do
      case kinds do
        [kind] -> {:ok, {:spell, kind ++ filters}}
        _ -> {:ok, {:spell, [spell_kinds_filter(kinds) | filters]}}
      end
    else
      _ -> :error
    end
  end

  defp spell_kinds(nouns) do
    Enum.reduce_while(nouns, {:ok, []}, fn group, {:ok, acc} ->
      group = if List.last(group) == {:noun, :spell}, do: Enum.drop(group, -1), else: group

      case spell_kind_filters(group) do
        {:ok, [_ | _] = filters} -> {:cont, {:ok, acc ++ [filters]}}
        {:ok, []} when length(nouns) == 1 -> {:cont, {:ok, [[]]}}
        _ -> {:halt, :error}
      end
    end)
  end

  defp spell_kind_filters(group) do
    Enum.reduce_while(group, {:ok, []}, fn
      {:type, t}, {:ok, acc} when t in @type_atoms -> {:cont, {:ok, acc ++ [{:types, [t]}]}}
      {:subtype, s}, {:ok, acc} -> {:cont, {:ok, acc ++ [{:subtypes, [s]}]}}
      {:noun, :permanent}, {:ok, acc} -> {:cont, {:ok, acc ++ [:permanent]}}
      # "A creature or legendary spell".
      {:filter, filter}, {:ok, acc} -> {:cont, {:ok, acc ++ [filter]}}
      _, _ -> {:halt, :error}
    end)
  end

  # "An instant or sorcery spell": one of the card types; otherwise any of the kinds.
  defp spell_kinds_filter(kinds) do
    if Enum.all?(kinds, &match?([{:types, [_]}], &1)),
      do: {:types, Enum.flat_map(kinds, fn [{:types, ts}] -> ts end)},
      else: {:any_of, kinds}
  end

  @doc "Whether a spell can be checked by this filter (`Doppelgang.Target.spell?/3`)."
  def spell_filter?({:controller, who}), do: who in [:you, :opponent]
  def spell_filter?({:mana_value, n}), do: is_integer(n)

  def spell_filter?({:any_of, groups}),
    do: Enum.all?(groups, &Enum.all?(&1, fn f -> spell_filter?(f) end))

  def spell_filter?({kind, _}) when kind in @spell_filters, do: true
  def spell_filter?(quality), do: quality in @spell_qualities

  defp spell_types(groups) do
    Enum.reduce_while(groups, {:ok, []}, fn
      [{:type, t}], {:ok, ts} when t in @type_atoms -> {:cont, {:ok, ts ++ [t]}}
      [{:type, t}, {:noun, :spell}], {:ok, ts} -> {:cont, {:ok, ts ++ [t]}}
      _, _ -> {:halt, :error}
    end)
  end

  defp kind_of(init, last, filters) do
    # "From an opponent's graveyard": a graveyard, of a card an opponent owns (404.2).
    filters =
      Enum.flat_map(filters, fn
        :from_an_opponents_graveyard -> [:from_a_graveyard, {:owner, :opponent}]
        filter -> [filter]
      end)

    # "From a single graveyard": a relation between the targets, which `Doppelgang.Oracle`
    # reads off the requirement's filters.
    single? = :single_graveyard in filters
    filters = List.delete(filters, :single_graveyard)

    with {:ok, requirement} <- kind_of_zone(init, last, filters) do
      case {single?, requirement} do
        {false, requirement} ->
          {:ok, requirement}

        {true, {:card_in_a_graveyard, types}} ->
          {:ok, {:card_in_a_graveyard, types, [:single_graveyard]}}

        {true, {:card_in_a_graveyard, types, limits}} ->
          {:ok, {:card_in_a_graveyard, types, limits ++ [:single_graveyard]}}

        {true, _} ->
          :error
      end
    end
  end

  defp kind_of_zone(init, last, filters) do
    graveyard? = :from_your_graveyard in filters or :from_a_graveyard in filters
    yours? = :from_your_graveyard in filters
    among? = :from_among in filters

    case last do
      # "A creature card exiled with ~": in exile, whoever owns it.
      _ when filters == [:exiled_with] ->
        case last do
          [{:noun, :card}] when init == [] ->
            {:ok, {:card_exiled_with_source, :any, []}}

          [card_type, {:noun, :card}] ->
            with {:ok, types} <- types(init ++ [[card_type]], true),
                 do: {:ok, {:card_exiled_with_source, types, []}}

          _ ->
            :error
        end

      # "A creature, enchantment, or land card from among the milled cards".
      [card_type, {:noun, :card}] when filters == [:from_among] ->
        with {:ok, types} <- types(init ++ [[card_type]], true), do: {:ok, {:from_among, types}}

      # "A creature card with mana value 4 or less from among them".
      [card_type, {:noun, :card}] when among? ->
        # "With total mana value 4 or less": of all of those taken, together.
        {total, limits} =
          filters
          |> List.delete(:from_among)
          |> Enum.split_with(&match?({:total_mana_value, _}, &1))

        with true <- Enum.all?(limits, &among_limit?/1),
             {:ok, types} <- types(init ++ [[card_type]], true) do
          kinds = if limits == [], do: types, else: for(t <- types, do: {t, limits})
          {:ok, if(total == [], do: {:from_among, kinds}, else: {:from_among, kinds, hd(total)})}
        else
          _ -> :error
        end

      # "A nonland card from among them", "a card from among them".
      [{:noun, :card}] when init == [] and among? ->
        limits = List.delete(filters, :from_among)

        cond do
          limits == [] -> {:ok, {:from_among, [:any]}}
          Enum.all?(limits, &among_limit?/1) -> {:ok, {:from_among, [{:any, limits}]}}
          true -> :error
        end

      [{:type, type}, {:noun, :spell}] when type in @type_atoms and filters == [] ->
        with {:ok, types} <- types(init, false), do: {:ok, {:spell, [{:types, types ++ [type]}]}}

      [{:type, :creature}, {:noun, :card}]
      when init == [] and filters == [:from_your_graveyard] ->
        {:ok, :creature_card_in_your_graveyard}

      # "Artifact creature card": both.
      [{:type, type}, {:type, :creature}, {:noun, :card}] when init == [] and graveyard? ->
        limits = [{:types, [type]} | filters -- [:from_your_graveyard, :from_a_graveyard]]

        cond do
          yours? ->
            {:ok, {:card_in_your_graveyard, [:creature], limits}}

          Enum.all?(tl(limits), &graveyard_limit?/1) ->
            {:ok, {:card_in_a_graveyard, [:creature], limits}}

          true ->
            :error
        end

      [card_type, {:noun, :card}] when graveyard? ->
        with {:ok, types} <- types(init ++ [[card_type]], true) do
          cond do
            filters == [:from_your_graveyard] ->
              {:ok, {:card_in_your_graveyard, types}}

            yours? ->
              {:ok, {:card_in_your_graveyard, types, filters -- [:from_your_graveyard]}}

            filters == [:from_a_graveyard] ->
              {:ok, {:card_in_a_graveyard, types}}

            true ->
              limits = List.delete(filters, :from_a_graveyard)

              if Enum.all?(limits, &graveyard_limit?/1),
                do: {:ok, {:card_in_a_graveyard, types, limits}},
                else: :error
          end
        end

      [{:noun, :card}] when init == [] and filters == [:from_a_graveyard] ->
        {:ok, {:card_in_a_graveyard, :any}}

      # "All cards with the same name as that spell from their graveyard", "a noncreature card
      # from a graveyard".
      [{:noun, :card}] when init == [] and graveyard? and not yours? ->
        limits = List.delete(filters, :from_a_graveyard)

        if match?([{:named, _}], limits) or Enum.all?(limits, &graveyard_limit?/1),
          do: {:ok, {:card_in_a_graveyard, :any, limits}},
          else: :error

      [{:noun, :card}] when init == [] and filters == [:from_your_graveyard] ->
        {:ok, {:card_in_your_graveyard, :any}}

      [{:noun, :card}] when init == [] and yours? ->
        {:ok, {:card_in_your_graveyard, :any, filters -- [:from_your_graveyard]}}

      # "Target artifact creature": a creature that's also of that type.
      [{:type, type}, {:type, :creature}]
      when init == [] and type in @type_atoms and not graveyard? ->
        {:ok, {:creature, [{:types, [type]} | filters]}}

      # "Target Forest" (305.6), "an Eldrazi" (205.3m), "a Kraken, Leviathan, or Serpent",
      # "target creature or Vehicle": one with any of those subtypes or card types.
      [{:subtype, subtype}] ->
        {subtypes, types} = Enum.split_with(init, &match?([{:subtype, _}], &1))
        subtypes = for([{:subtype, s}] <- subtypes, do: s) ++ [subtype]

        subtypes =
          if length(subtypes) == 1, do: {:subtype, subtype}, else: {:subtypes, subtypes}

        case {types, types(types, false)} do
          {[], _} ->
            {:ok, {:permanent, [subtypes | filters]}}

          {_, {:ok, types}} when not graveyard? ->
            {:ok, {:permanent, [{:or, [{:types, types}, subtypes]} | filters]}}

          _ ->
            :error
        end

      [{:type, type}] when type in @type_atoms and not graveyard? ->
        with {:ok, types} <- types(init, false),
             do: {:ok, {:permanent, [{:types, types ++ [type]} | filters]}}

      _ ->
        :error
    end
  end

  defp graveyard_limit?(:put_there_this_turn), do: true

  defp graveyard_limit?({kind, _}),
    do:
      kind in [:put_there_this_turn, :not_subtype, :not_type, :not_all, :owner] or
        kind in [:mana_value, :max_mana_value, :min_mana_value]

  defp graveyard_limit?(_limit), do: false

  # One-word groups naming card types ("artifact or enchantment"), or for a card
  # (`card?`) a permanent card (110.4) or a subtype ("creature or Spacecraft card":
  # `{:subtype, :spacecraft}`).
  defp types(groups, card?) do
    Enum.reduce_while(groups, {:ok, []}, fn
      [{:type, t}], {:ok, ts} when t in @type_atoms -> {:cont, {:ok, ts ++ [t]}}
      [{:noun, :permanent}], {:ok, ts} when card? -> {:cont, {:ok, ts ++ [:permanent]}}
      [{:subtype, s}], {:ok, ts} when card? -> {:cont, {:ok, ts ++ [{:subtype, s}]}}
      _, _ -> {:halt, :error}
    end)
  end
end
