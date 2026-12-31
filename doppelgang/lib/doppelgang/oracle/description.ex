defmodule Doppelgang.Oracle.Description do
  @moduledoc """
  The grammar of what something is or becomes (205.1, 613.1d): "a 4/4 white and blue
  Elemental creature with flying and vigilance", "a Kithkin Scout with base power and
  toughness 2/3", "an Angel in addition to its other types", "1/1 creatures", over the
  tokens of `Doppelgang.Oracle.Lexer`:

      description := ["a" | "an"] supertype* [P/T] ["colorless" | colours] subtype* type*
                     ["named" name] ["with" quality ((",", "and", ", and") quality)*]
                     ["named" name] ["that's still a" type | "in addition to its other" ("types" | "creature types" | "land types"
                                                 | "colors and types")]
      colours     := colour (("," | "and" | ", and") colour)*
      quality     := "base power and toughness" P/T | keyword | "ward" mana+ | "crew" N
                   | "protection from" (colour | "each of your opponents")
                   | "all creature types" | quoted-ability

  However it's worded, "becomes", "is" or "except it's" say the same thing, so all are
  read here. `parse/1` gives the parts said, `changes/1` the changes they make to an object
  (`Doppelgang.Characteristics.effects_on/2`).
  """

  alias Doppelgang.Oracle.Lexer

  @typedoc """
  What was said, each nil or empty if it wasn't: `quotes` the indices of quoted abilities,
  `crew` N, `keep` whether it's in addition to its other types (`:types`) or colours too
  (`:colours_and_types`).
  """
  @type t :: %__MODULE__{}

  defstruct supertypes: [],
            base: nil,
            colours: nil,
            subtypes: [],
            types: [],
            name: nil,
            keywords: [],
            quotes: [],
            crew: nil,
            all_creature_types: false,
            keep: nil

  @doc "The description at the start of `tokens`, and the tokens after it, or :error."
  @spec parse([Lexer.token()]) :: {:ok, t(), [Lexer.token()]} | :error
  def parse([{:word, a} | rest]) when a in ["a", "an"], do: parse(rest)

  def parse(tokens) do
    {supertypes, rest} = Enum.split_while(tokens, &match?({:supertype, _}, &1))
    {base, rest} = pt(rest)
    {colours, rest} = colours(rest)
    {subtypes, rest} = Enum.split_while(rest, &subtype/1)
    {types, rest} = Enum.split_while(rest, &type/1)
    {name, rest} = named(rest)

    d = %__MODULE__{
      supertypes: for({:supertype, s} <- supertypes, do: s),
      base: base,
      colours: colours,
      subtypes: Enum.map(subtypes, &subtype/1),
      types: Enum.map(types, &type/1),
      name: name
    }

    with true <- d.types != [] or d.subtypes != [],
         {:ok, d, rest} <- with_qualities(d, rest) do
      # Its name may come after what it's with, too.
      {name, rest} = if d.name, do: {d.name, rest}, else: named(rest)
      in_addition(%{d | name: name}, rest)
    else
      _ -> :error
    end
  end

  @doc "The description `text` is, all of it, or :error."
  @spec read(String.t()) :: {:ok, t()} | :error
  def read(text) do
    case parse(Lexer.lex(text)) do
      {:ok, d, []} -> {:ok, d}
      _ -> :error
    end
  end

  defp subtype({:subtype, s}), do: s
  defp subtype({:plural, {:subtype, s}}), do: s
  defp subtype(_), do: nil

  defp type({:type, t}), do: t
  defp type({:plural, {:type, t}}), do: t
  defp type(_), do: nil

  defp pt([{:pt, p, t} | rest]) when is_integer(p) and is_integer(t), do: {{p, t}, rest}
  defp pt(rest), do: {nil, rest}

  defp colours([{:word, "colorless"} | rest]), do: {[], rest}
  defp colours([{:colour, _} | _] = tokens), do: colours(tokens, [])
  defp colours(rest), do: {nil, rest}

  defp colours([{:colour, c} | rest], acc) do
    case and_more(rest) do
      [{:colour, _} | _] = more -> colours(more, [c | acc])
      _ -> {Enum.reverse([c | acc]), rest}
    end
  end

  defp and_more([:comma, {:word, "and"} | rest]), do: rest
  defp and_more([{:word, "and"} | rest]), do: rest
  defp and_more([:comma | rest]), do: rest
  defp and_more(_), do: nil

  defp named([{:word, "named"}, {:name, name} | rest]), do: {name, rest}
  defp named(rest), do: {nil, rest}

  defp with_qualities(d, [{:word, "with"} | rest]), do: qualities(d, rest)
  defp with_qualities(d, rest), do: {:ok, d, rest}

  defp qualities(d, tokens) do
    with {:ok, d, rest} <- quality(d, tokens) do
      # "And it has vigilance" isn't another quality of this list.
      with more when more != nil <- and_more(rest),
           {:ok, _, _} <- quality(d, more) do
        qualities(d, more)
      else
        _ -> {:ok, d, rest}
      end
    end
  end

  @own_mana_value for word <-
                        ~w(power and toughness each equal to its mana value),
                      do: {:word, word}

  defp quality(d, [
         {:word, "base"},
         {:word, "power"},
         {:word, "and"},
         {:word, "toughness"},
         {:pt, p, t} | rest
       ])
       when is_integer(p) and is_integer(t),
       do: {:ok, %{d | base: {p, t}}, rest}

  # 202.3: "with (base) power and toughness each equal to its mana value", whatever that is.
  defp quality(d, [{:word, stat} | _] = tokens) when stat in ["base", "power"] do
    tokens = Enum.reject(Enum.take(tokens, 5), &(&1 == {:word, "base"})) ++ Enum.drop(tokens, 5)

    if List.starts_with?(tokens, @own_mana_value),
      do:
        {:ok, %{d | base: {:mana_value, :mana_value}}, Enum.drop(tokens, length(@own_mana_value))},
      else: :error
  end

  defp quality(d, [{:keyword, k} | rest]), do: {:ok, keyword(d, k), rest}

  defp quality(d, [{:word, "ward"}, {:mana, _} | _] = [_ | rest]) do
    {mana, rest} = Enum.split_while(rest, &match?({:mana, _}, &1))
    {:ok, keyword(d, {:ward, for({:mana, m} <- mana, do: m)}), rest}
  end

  defp quality(d, [{:word, "crew"}, {:number, n} | rest]) when is_integer(n),
    do: {:ok, %{d | crew: n}, rest}

  defp quality(d, [
         {:word, "protection"},
         {:word, "from"},
         {:word, "each"},
         {:word, "of"},
         {:word, "your"},
         {:plural, {:noun, :opponent}} | rest
       ]),
       do: {:ok, keyword(d, {:protection, :opponents}), rest}

  defp quality(d, [{:word, "protection"}, {:word, "from"}, {:colour, c} | rest]),
    do: {:ok, keyword(d, {:protection, {:colour, c}}), rest}

  defp quality(d, [{:word, "all"}, {:type, :creature}, {:word, "types"} | rest]),
    do: {:ok, %{d | all_creature_types: true}, rest}

  defp quality(d, [:open_ability, {:number, i}, :close_ability | rest]),
    do: {:ok, %{d | quotes: d.quotes ++ [i]}, rest}

  defp quality(_d, _tokens), do: :error

  defp keyword(d, k), do: %{d | keywords: d.keywords ++ [k]}

  defp in_addition(d, [{:word, "in"}, {:word, "addition"}, {:word, "to"}, {:word, whose} | rest])
       when whose in ["its", "their"] do
    case rest do
      [{:word, "other"}, {:word, "types"} | rest] ->
        {:ok, %{d | keep: :types}, rest}

      [{:word, "other"}, {:type, type}, {:word, "types"} | rest]
      when type in [:creature, :land] ->
        {:ok, %{d | keep: :types}, rest}

      [{:word, "other"}, {:word, "colors"}, {:word, "and"}, {:word, "types"} | rest] ->
        {:ok, %{d | keep: :colours_and_types}, rest}

      _ ->
        :error
    end
  end

  # 205.1b: "that's still a land" says the same.
  defp in_addition(d, [{:word, "that's"}, {:word, "still"}, {:word, a}, {:type, _} | rest])
       when a in ["a", "an"],
       do: {:ok, %{d | keep: :types}, rest}

  defp in_addition(d, rest), do: {:ok, d, rest}

  @doc """
  The changes it makes to an object it describes, as an effect (or static ability) lists
  them: base power and toughness, colours, types and subtypes, keywords. New types replace the
  old unless they're said to be in addition to them (205.1a-b). Quoted
  abilities, crew and supertypes aren't among them: the caller reads or refuses those.
  """
  # 205.1b: what becomes an "artifact creature" keeps its other types too.
  def changes(%__MODULE__{types: [:artifact, :creature], keep: nil} = d),
    do: changes(%{d | keep: :types})

  def changes(%__MODULE__{} = d) do
    %{keywords: d.keywords}
    |> put(d.name != nil, :name, d.name)
    |> put(d.base != nil, :base, d.base)
    |> put(d.all_creature_types, :all_creature_types, true)
    |> put(d.colours != nil and d.keep != :colours_and_types, :colours, d.colours)
    |> put(d.colours != nil and d.keep == :colours_and_types, :add_colours, d.colours)
    |> then(fn m ->
      case {d.types, d.subtypes, d.keep} do
        {[], subtypes, nil} ->
          Map.put(m, :set_subtypes, subtypes)

        {types, [], nil} ->
          Map.put(m, :set_types, types)

        {types, subtypes, nil} ->
          Map.merge(m, %{set_types: types, set_subtypes: subtypes})

        {types, subtypes, _} ->
          m
          |> put(types != [], :add_types, types)
          |> put(subtypes != [], :add_subtypes, subtypes)
      end
    end)
  end

  defp put(map, true, key, value), do: Map.put(map, key, value)
  defp put(map, false, _key, _value), do: map
end
