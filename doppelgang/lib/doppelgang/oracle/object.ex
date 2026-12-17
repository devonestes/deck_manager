defmodule Doppelgang.Oracle.Object do
  @moduledoc """
  The grammar of an object phrase ("target nonblack creature an opponent
  controls", "each other artifact creature you control", "up to one target
  creature or Vehicle", "a creature card with mana value 3 or less from your
  graveyard"), over the tokens of `Doppelgang.Oracle.Lexer`:

      object     := one ["or" adjective* noun-list qualifier+]   (one with a qualifier)
      one        := determiner ["other"] adjective* noun-list qualifier*
                  | "any target"
      determiner := ["each of"] count ["other"] "target" | "another target"
                  | "one other target"
                  | "each" | "all" | "a" | "an" | "any" | "another" | "one or more" | N
                  | "any number of"
                  | (nothing: "creatures you control")
      count      := (nothing: one) | N | "up to" N | "any number of" | "one or two"
      adjective  := colour ["or" colour] | non-X | "tapped" | "untapped"
                  | "attacking" | "blocking" | "attacking or blocking" | "modified"
                    (optionally followed by a comma)
      noun-list  := noun+ (("," | "or" | ", or" | "and/or" | ", and/or") noun+)*
                    ("and" joins too when nothing is targeted)
      noun       := card type | subtype | card | permanent | spell | player | source
                  | opponent | token | ability | activated | triggered
      qualifier  := "you control" | "an opponent controls" | "you don't control"
                  | "your opponents control" | "defending player controls"
                  | "target player controls" | "target opponent controls"
                  | "that player controls"
                  | "from your graveyard" | "from a graveyard" | "from graveyards"
                  | "with power N or less" | "with power N or greater"
                  | "with lesser power" | "with greater power"   (than ~'s)
                  | "with total power and toughness N or less"
                  | "with mana value N or less" | "with mana value X"
                  | ["each"] "with power greater than" ("its" | "their") "base power"
                  | "with" keyword | "without" keyword | "other than ~"
                  | "with a" counter "on it" | "with" counters "on them"
                  | "with counters on them" | ("on" | "from") "the battlefield"
                  | "you own and control"
                  | "with a single target"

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
  @states Map.new(~w(tapped untapped attacking blocking modified)a, &{Atom.to_string(&1), &1})

  @typedoc """
  * `determiner`: `:target` (how many in `count`), `:any_target`, `:each`,
    `:all`, `:a`, `:one_or_more`, `{:count, n}`, or nil (a bare plural)
  * `count`: how many may be targeted, `{min, max}` (601.2c, 115.1d):
    "target" is `{1, 1}`, "two target" `{2, 2}`, "up to two target" `{0, 2}`,
    "one or two target" `{1, 2}`, "any number of target" `{0, :any}`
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

  def parse(tokens) do
    with {:ok, object, rest} <- parse_one(tokens) do
      alternative(object, rest)
    end
  end

  # "Target creature from the battlefield or creature card from a graveyard": one object of
  # either kind, each with its own qualifiers.
  defp alternative(%{qualifiers: [_ | _]} = object, [{:word, "or"} | more] = rest) do
    case parse_one(more) do
      {:ok, %{determiner: nil, qualifiers: [_ | _]} = other, rest} ->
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
      {qualifiers, other, rest} = qualifiers(rest, [], false)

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
  def requirement(%__MODULE__{determiner: :any_target}), do: {:ok, :any}

  def requirement(%__MODULE__{alternatives: [_ | _] = others} = object) do
    requirements =
      for o <- [%{object | alternatives: []} | others] do
        requirement(%{o | determiner: object.determiner, count: object.count})
      end

    if Enum.all?(requirements, &match?({:ok, _}, &1)),
      do: {:ok, {:any_of, for({:ok, r} <- requirements, do: r)}},
      else: :error
  end

  # "Creatures target player controls": the effect reading it says which target.
  def requirement(%__MODULE__{qualifiers: qualifiers} = object) do
    cond do
      Enum.any?(qualifiers, &match?({:controller, w} when w in @players_named, &1)) -> :error
      (found = requirement_of(object)) != :error -> found
      true -> any_of(object)
    end
  end

  defp requirement_of(object) do
    nouns =
      case object.nouns do
        [first | rest] -> [first | Enum.reject(rest, &(&1 == [{:type, :planeswalker}]))]
      end

    {subtypes, nouns} = subtype_modifiers(nouns)

    filters =
      if(object.other, do: [:another], else: []) ++
        object.adjectives ++
        if(subtypes == [], do: [], else: [{:subtypes, subtypes}]) ++
        List.delete(object.qualifiers, :on_battlefield)

    kind(nouns, filters)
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

  defp determiner(tokens) do
    case count(tokens) do
      {count, rest} -> targeted(count, rest) || other_determiner(tokens)
      nil -> other_determiner(tokens)
    end
  end

  defp other_determiner([{:word, "each"} | rest]), do: {%__MODULE__{determiner: :each}, rest}
  defp other_determiner([{:word, "all"} | rest]), do: {%__MODULE__{determiner: :all}, rest}

  defp other_determiner([{:word, "another"} | rest]),
    do: {%__MODULE__{determiner: :a, other: true}, rest}

  # "Exile any number of other nonland permanents you own and control": chosen, not targeted.
  defp other_determiner([{:word, "any"}, {:word, "number"}, {:word, "of"} | rest]),
    do: {%__MODULE__{determiner: :any_number}, rest}

  defp other_determiner([{:word, a} | rest]) when a in ["a", "an", "any"],
    do: {%__MODULE__{determiner: :a}, rest}

  defp other_determiner([{:number, 1}, {:word, "or"}, {:word, "more"} | rest]),
    do: {%__MODULE__{determiner: :one_or_more}, rest}

  defp other_determiner([{:number, n} | rest]), do: {%__MODULE__{determiner: {:count, n}}, rest}
  defp other_determiner(tokens), do: {%__MODULE__{}, tokens}

  # How many may be targeted, before "target": "two", "up to two", "any number of",
  # "one or two".
  defp count([{:word, "up"}, {:word, "to"}, {:number, n} | rest]) when is_integer(n),
    do: {{0, n}, rest}

  defp count([{:word, "any"}, {:word, "number"}, {:word, "of"} | rest]), do: {{0, :any}, rest}

  defp count([{:number, a}, {:word, "or"}, {:number, b} | rest])
       when is_integer(a) and is_integer(b) and a < b,
       do: {{a, b}, rest}

  defp count([{:number, n} | rest]) when is_integer(n), do: {{n, n}, rest}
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

  defp adjective([{:word, "attacking"}, {:word, "or"}, {:word, "blocking"} | rest]),
    do: {:attacking_or_blocking, rest}

  defp adjective([{:colour, _} | _] = tokens) do
    {colours, rest} = colours(tokens, [])
    {{:colours, colours}, rest}
  end

  defp adjective([{:non, {:colour, c}} | rest]), do: {{:not_colour, c}, rest}
  defp adjective([{:non, {:type, t}} | rest]) when t in @type_atoms, do: {{:not_type, t}, rest}
  defp adjective([{:non, {:supertype, s}} | rest]), do: {{:not_supertype, s}, rest}
  defp adjective([{:non, {:subtype, s}} | rest]), do: {{:not_subtype, s}, rest}
  defp adjective([{:non, {:noun, :token}} | rest]), do: {:nontoken, rest}

  defp adjective([{:word, w} | rest]) when is_map_key(@states, w), do: {@states[w], rest}

  defp adjective(_), do: nil

  # "red", "white or blue", "white, blue, or black".
  defp colours([{:colour, c}, {:word, "or"}, {:colour, _} = next | rest], acc),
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
              {groups, more_plural, rest} -> {[group | groups], plural or more_plural, rest}
            end

          :error ->
            {[group], plural, rest}
        end
    end
  end

  defp group([token | rest] = tokens, acc, plural) do
    case noun(token) do
      {noun, plural?} -> group(rest, [noun | acc], plural or plural?)
      nil -> {Enum.reverse(acc), plural, tokens}
    end
  end

  defp group([], acc, plural), do: {Enum.reverse(acc), plural, []}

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
  defp separator([:comma | rest], _), do: {:ok, rest}

  # "Wolves and Werewolves you control": with nothing targeted, "and" joins kinds too.
  defp separator([{:word, "and"} | rest], determiner)
       when determiner != :target and not is_tuple(determiner),
       do: {:ok, rest}

  defp separator(_, _), do: :error

  ## Qualifiers

  # "Any creature on the battlefield": a permanent, as every requirement here is unless it
  # says what zone.
  defp qualifiers([{:word, on}, {:word, "the"}, {:word, "battlefield"} | rest], acc, other)
       when on in ["on", "from"],
       do: qualifiers(rest, [:on_battlefield | acc], other)

  defp qualifiers(tokens, acc, other) do
    case qualifier(tokens) do
      {:other, rest} ->
        qualifiers(rest, acc, true)

      {filters, rest} when is_list(filters) ->
        qualifiers(rest, Enum.reverse(filters) ++ acc, other)

      {filter, rest} ->
        qualifiers(rest, [filter | acc], other)

      nil ->
        {Enum.reverse(acc), other, tokens}
    end
  end

  # "Permanents you own and control".
  defp qualifier([{:word, "you"}, {:word, "own"}, {:word, "and"}, {:word, "control"} | rest]),
    do: {[{:owner, :you}, {:controller, :you}], rest}

  defp qualifier([{:word, "you"}, {:word, "control"} | rest]), do: {{:controller, :you}, rest}

  defp qualifier([{:word, "an"}, {:noun, :opponent}, {:word, "controls"} | rest]),
    do: {{:controller, :opponent}, rest}

  # With two players, "you don't control" is the same as "an opponent controls", and the
  # defending player is the opponent.
  defp qualifier([{:word, "you"}, {:word, "don't"}, {:word, "control"} | rest]),
    do: {{:controller, :opponent}, rest}

  defp qualifier([{:word, "your"}, {:plural, {:noun, :opponent}}, {:word, "control"} | rest]),
    do: {{:controller, :opponent}, rest}

  defp qualifier([{:word, "defending"}, {:noun, :player}, {:word, "controls"} | rest]),
    do: {{:controller, :opponent}, rest}

  # A player who is a target, or the one last mentioned: worked out by the effect.
  defp qualifier([{:word, "target"}, {:noun, noun}, {:word, "controls"} | rest])
       when noun in [:player, :opponent],
       do: {{:controller, if(noun == :player, do: :target_player, else: :target_opponent)}, rest}

  defp qualifier([{:word, "that"}, {:noun, :player}, {:word, "controls"} | rest]),
    do: {{:controller, :that_player}, rest}

  defp qualifier([{:word, "from"}, {:word, "your"}, {:word, "graveyard"} | rest]),
    do: {:from_your_graveyard, rest}

  defp qualifier([{:word, "from"}, {:word, "a"}, {:word, "graveyard"} | rest]),
    do: {:from_a_graveyard, rest}

  defp qualifier([{:word, "from"}, {:word, "graveyards"} | rest]), do: {:from_a_graveyard, rest}

  # A spell that targets one thing ("with a single target").
  defp qualifier([{:word, "with"}, {:word, "a"}, {:word, "single"}, {:word, "target"} | rest]),
    do: {:single_target, rest}

  defp qualifier([
         {:word, "with"},
         {:word, "power"},
         {:number, n},
         {:word, "or"},
         {:word, b} | rest
       ])
       when is_integer(n) and b in ["less", "greater"],
       do: {{if(b == "less", do: :max_power, else: :min_power), n}, rest}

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

  defp qualifier([
         {:word, "with"},
         {:word, "mana"},
         {:word, "value"},
         {:number, n},
         {:word, "or"},
         {:word, "less"} | rest
       ])
       when is_integer(n),
       do: {{:max_mana_value, n}, rest}

  defp qualifier([{:word, "with"}, {:word, "mana"}, {:word, "value"}, {:number, :x} | rest]),
    do: {{:mana_value, :x}, rest}

  # 208.4: "creatures you control each with power greater than its base power".
  defp qualifier([{:word, "each"}, {:word, "with"} | rest]) do
    case qualifier([{:word, "with"} | rest]) do
      {:power_above_base, rest} -> {:power_above_base, rest}
      _ -> nil
    end
  end

  defp qualifier([
         {:word, "with"},
         {:word, "power"},
         {:word, "greater"},
         {:word, "than"},
         {:word, its},
         {:word, "base"},
         {:word, "power"} | rest
       ])
       when its in ["its", "their"],
       do: {:power_above_base, rest}

  defp qualifier([{:word, "without"}, {:keyword, k} | rest]), do: {{:without, k}, rest}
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

  # "With counters on them": any kind.
  defp qualifier([{:word, "with"}, {:word, "counters"}, {:word, "on"}, {:word, "them"} | rest]),
    do: {{:counter, :any}, rest}

  defp qualifier([{:word, "other"}, {:word, "than"}, :self | rest]), do: {:other, rest}

  defp qualifier(_), do: nil

  ## Requirements

  defp kind([[{:noun, :player}]], []), do: {:ok, :player}
  defp kind([[{:noun, :opponent}]], []), do: {:ok, :opponent}
  defp kind([[{:noun, :spell}]], []), do: {:ok, :spell}
  defp kind([[{:noun, :spell}], [{:noun, :ability}]], []), do: {:ok, :spell_or_ability}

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

  defp kind([[{:noun, :spell}]], filters), do: {:ok, {:spell, filters}}
  defp kind([[{:type, :creature}]], []), do: {:ok, :creature}
  defp kind([[{:type, :creature}]], filters), do: {:ok, {:creature, filters}}
  defp kind([[{:noun, :permanent}]], filters), do: {:ok, {:permanent, filters}}

  # 111.1: "a token", "four tokens" (a permanent that's a token).
  defp kind([[{:noun, :token}]], filters), do: {:ok, {:permanent, [:token | filters]}}

  # 609.7: a source of damage, a permanent or a spell.
  defp kind([[{:noun, :source}]], [{:controller, _}] = filters), do: {:ok, {:source, filters}}

  # "Target instant or sorcery spell", "target creature spell or planeswalker spell".
  # 111.1: "creature tokens", "artifact token": of that kind, and tokens.
  defp kind(nouns, filters) when nouns != [] do
    case List.last(nouns) do
      [_ | _] = last when length(last) > 1 ->
        if List.last(last) == {:noun, :token},
          do:
            kind(
              List.replace_at(nouns, -1, Enum.drop(last, -1)),
              [:token | Enum.reject(filters, &(&1 == :token))]
            ),
          else: kind_spell(nouns, filters)

      _ ->
        kind_spell(nouns, filters)
    end
  end

  # (... "with a single target", 115.10.)
  defp kind_spell(nouns, filters) do
    {init, [last]} = Enum.split(nouns, -1)

    with [{:type, type}, {:noun, :spell}] <- last,
         true <- Enum.all?(filters, &(&1 == :single_target)),
         {:ok, types} <- spell_types(init) do
      {:ok, {:spell, [{:types, types ++ [type]} | filters]}}
    else
      _ -> kind_of(init, last, filters)
    end
  end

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

  defp any_of(_object), do: :error

  defp spell_types(groups) do
    Enum.reduce_while(groups, {:ok, []}, fn
      [{:type, t}], {:ok, ts} when t in @type_atoms -> {:cont, {:ok, ts ++ [t]}}
      [{:type, t}, {:noun, :spell}], {:ok, ts} -> {:cont, {:ok, ts ++ [t]}}
      _, _ -> {:halt, :error}
    end)
  end

  defp kind_of(init, last, filters) do
    graveyard? = :from_your_graveyard in filters or :from_a_graveyard in filters
    yours? = :from_your_graveyard in filters

    case last do
      [{:type, type}, {:noun, :spell}] when type in @type_atoms and filters == [] ->
        with {:ok, types} <- types(init, false), do: {:ok, {:spell, [{:types, types ++ [type]}]}}

      [{:type, :creature}, {:noun, :card}]
      when init == [] and filters == [:from_your_graveyard] ->
        {:ok, :creature_card_in_your_graveyard}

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

              if Enum.all?(limits, &match?({:not_subtype, _}, &1)),
                do: {:ok, {:card_in_a_graveyard, types, limits}},
                else: :error
          end
        end

      [{:noun, :card}] when init == [] and filters == [:from_a_graveyard] ->
        {:ok, {:card_in_a_graveyard, :any}}

      [{:noun, :card}] when init == [] and filters == [:from_your_graveyard] ->
        {:ok, {:card_in_your_graveyard, :any}}

      # "Target artifact creature": a creature that's also of that type.
      [{:type, type}, {:type, :creature}]
      when init == [] and type in @type_atoms and not graveyard? ->
        {:ok, {:creature, [{:types, [type]} | filters]}}

      # "Target creature or Vehicle": one of those types, or that subtype.
      [{:subtype, subtype}] when init != [] and not graveyard? ->
        with {:ok, types} <- types(init, false),
             do: {:ok, {:permanent, [{:or, [{:types, types}, {:subtype, subtype}]} | filters]}}

      # "Target Forest" (305.6), "an Eldrazi" (205.3m).
      [{:subtype, subtype}] when init == [] ->
        {:ok, {:permanent, [{:subtype, subtype} | filters]}}

      [{:type, type}] when type in @type_atoms and not graveyard? ->
        with {:ok, types} <- types(init, false),
             do: {:ok, {:permanent, [{:types, types ++ [type]} | filters]}}

      _ ->
        :error
    end
  end

  # One-word groups naming card types ("artifact or enchantment"), or a permanent card
  # (110.4) when `permanent?`.
  defp types(groups, permanent?) do
    Enum.reduce_while(groups, {:ok, []}, fn
      [{:type, t}], {:ok, ts} when t in @type_atoms -> {:cont, {:ok, ts ++ [t]}}
      [{:noun, :permanent}], {:ok, ts} when permanent? -> {:cont, {:ok, ts ++ [:permanent]}}
      _, _ -> {:halt, :error}
    end)
  end
end
