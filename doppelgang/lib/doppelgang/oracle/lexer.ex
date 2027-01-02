defmodule Doppelgang.Oracle.Lexer do
  @moduledoc """
  Splits a sentence or phrase of rules text (as `Doppelgang.Oracle` has
  normalised it, with `~` for the card's name) into tokens, so the grammar
  works on words that already say what they are:

    * `:self`: `~`; `:granter`: `¤`, the permanent that granted the ability being read
    * `{:number, n}`: digits and number words ("one" to "ten"), `{:number, :x}`
      for X. "a" and "an" stay words: they're articles as often as numbers.
    * `{:mana, m}`: a mana symbol, `m` as in a mana cost (`:W`, `2`, `:x`,
      `{:hybrid, :W, :U}`, `{:phyrexian, :B}`); `:tap` ({T}), `:untap` ({Q}),
      `:energy` ({E})
    * `{:pt, p, t}`: "3/3"; `{:mod, p, t}`: a signed change, "+1/-1" (+X is `:x`,
      -X `{:minus, :x}`)
    * `{:counter, kind}`: a counter of a known kind, written before
      "counter" ("+1/+1 counter", "stun counters"); the word "counter" itself
      is taken into the token
    * `{:type, t}`, `{:subtype, s}`, `{:supertype, s}`, `{:colour, c}`,
      `{:keyword, k}`: words from `Doppelgang.Oracle.Words`. Subtypes are
      capitalised as printed (205.3); card types, supertypes, colours and
      keywords are lower case, or capitalised at the start of a sentence.
    * `{:noun, n}`: card, permanent, spell, player, opponent, token, ability,
      activated, triggered
    * `{:non, token}`: "nonblack" (`{:non, {:colour, :B}}`), "noncreature",
      "nonlegendary", "non-Dragon", "nontoken" (`{:non, {:noun, :token}}`)
    * `{:plural, token}`: a type, subtype, noun or counter in the plural
      ("creatures", "Elves", "Wolves", "cards", "+1/+1 counters"); the token
      inside is the singular
    * punctuation: `:comma`, `:period`, `:colon`, `:semicolon`, `:dash` (—),
      `:quote` ("), `:open_ability`/`:close_ability` (« »)
    * `{:name, n}`: another card's name, as printed, after "named" or "into" ("a creature
      named Bruna, the Fading Light", "meld them into Brisela, Voice of Nightmares"):
      capitalised words, joined by spaces, "of", "the" and commas before them
    * `{:word, w}`: anything else, lower case ("'s" after `~` is its own word)

  Unknown words are never errors here: the grammar decides what it reads.
  """

  alias Doppelgang.Oracle.Words

  @numbers Map.drop(Words.numbers(), ["a", "an"])
  @keyword_atoms Words.keyword_atoms()
  # Two-word keywords, by their first word.
  @keyword_pairs for k <- Words.keywords(),
                     [first, second] <- [String.split(k, " ")],
                     into: %{},
                     do: {{first, second}, @keyword_atoms[k]}
  @colours Words.colours()
  @mana Words.mana()
  @supertypes Words.supertypes()
  @types Words.type_words()
  @subtypes Words.subtypes()
  @subtype_plurals Words.subtype_plurals()
  @counter_kinds Words.counter_kinds()
  @nouns Words.nouns()
  @punctuation %{
    "," => :comma,
    "." => :period,
    ":" => :colon,
    ";" => :semicolon,
    "—" => :dash,
    "\"" => :quote,
    "«" => :open_ability,
    "»" => :close_ability
  }

  # What a capitalised word may follow at the start of a sentence (or none).
  @starts [nil, ".", ":", "—", "\"", "«"]

  @type token :: term()

  @name_source "[A-Z][\\w'-]*(?:,? (?:(?:of|the) )*(?:[a-z]')?[A-Z][\\w'-]*)*"
  @name Regex.compile!("(?<=\\bnamed |\\binto |\\bcreate )(?!X\\b)" <> @name_source, "u")

  @doc """
  The pattern of a card's name after "named" or "into" (see `{:name, n}`), as regex source,
  for splitting text on commas outside names.
  """
  def name_source, do: @name_source

  @doc "The tokens of `text`."
  @spec lex(String.t()) :: [token]
  def lex(text) do
    @name
    |> Regex.split(text, include_captures: true)
    |> Enum.chunk_every(2)
    |> Enum.flat_map(fn
      [before, name] -> lex_words(before) ++ [{:name, name}]
      [last] -> lex_words(last)
    end)
  end

  defp lex_words(text) do
    ~r/\{[^}]+\}|[«»—"~¤,;:]|\.(?=\s|$|["»])|[^\s{}«»—"~¤,;:.]+(?:\.[^\s{}«»—"~¤,;:.]+)*/u
    |> Regex.scan(text)
    |> List.flatten()
    |> then(&Enum.zip(&1, [nil | &1]))
    |> Enum.map(fn {piece, before} -> word(piece, before in @starts) end)
    |> combine()
  end

  defp word(piece, first?) do
    cond do
      punctuation = @punctuation[piece] -> punctuation
      piece == "~" -> :self
      piece == "¤" -> :granter
      String.starts_with?(piece, "{") -> symbol(String.slice(piece, 1..-2//1))
      pt = power_toughness(piece) -> pt
      true -> named(piece, first?)
    end
  end

  defp symbol("T"), do: :tap
  defp symbol("Q"), do: :untap
  defp symbol("E"), do: :energy
  defp symbol("X"), do: {:mana, :x}

  defp symbol(text) do
    case {Integer.parse(text), String.split(text, "/")} do
      {{n, ""}, _} ->
        {:mana, n}

      {_, [c]} when is_map_key(@mana, c) ->
        {:mana, @mana[c]}

      {_, [c, "P"]} when is_map_key(@mana, c) ->
        {:mana, {:phyrexian, @mana[c]}}

      {_, [a, b, "P"]} when is_map_key(@mana, a) and is_map_key(@mana, b) ->
        {:mana, {:phyrexian, {:hybrid, @mana[a], @mana[b]}}}

      {_, [a, b]} when is_map_key(@mana, a) and is_map_key(@mana, b) ->
        {:mana, {:hybrid, @mana[a], @mana[b]}}

      _ ->
        {:word, "{" <> String.downcase(text) <> "}"}
    end
  end

  defp power_toughness(piece) do
    case Regex.run(~r/^([+-]?)(\d+|X|\*)\/([+-]?)(\d+|X|\*)$/, piece) do
      [_, "", p, "", t] -> {:pt, value(p), value(t)}
      [_, ps, p, ts, t] when ps != "" and ts != "" -> {:mod, signed(ps, p), signed(ts, t)}
      _ -> nil
    end
  end

  defp value("X"), do: :x
  defp value("*"), do: :star
  defp value(n), do: String.to_integer(n)

  defp signed("-", "X"), do: {:minus, :x}
  defp signed(_, "X"), do: :x
  defp signed("-", n), do: -String.to_integer(n)
  defp signed("+", n), do: String.to_integer(n)

  defp named("X", _), do: {:number, :x}

  defp named(piece, first?) do
    lower = String.downcase(piece)
    capital? = piece != lower
    # A capitalised word is a subtype; any other word may be capitalised only as the
    # first of a sentence. The first word may be a subtype written in lower case, as
    # `Doppelgang.Oracle` lowers a sentence's first letter.
    as_word = if capital? and not first?, do: nil, else: lower

    cond do
      non = non_subtype(piece) -> non
      lower in ["outlaw", "outlaws"] -> subtype(lower)
      (capital? or first?) and subtype(lower) -> subtype(lower)
      as_word == nil -> {:word, lower}
      n = @numbers[as_word] -> {:number, n}
      match?({_, ""}, Integer.parse(as_word)) -> {:number, String.to_integer(as_word)}
      true -> common(as_word)
    end
  end

  defp common(word) do
    cond do
      colour = @colours[word] -> {:colour, colour}
      supertype = @supertypes[word] -> {:supertype, supertype}
      keyword = @keyword_atoms[word] -> {:keyword, keyword}
      thing = thing(word) -> thing
      non = non(word) -> non
      true -> {:word, word}
    end
  end

  # A type or noun, singular or plural.
  defp thing(word) do
    singular(word, fn w ->
      cond do
        type = @types[w] -> {:type, type}
        noun = @nouns[w] -> {:noun, noun}
        true -> nil
      end
    end)
  end

  # 700.12: an outlaw is an Assassin, Mercenary, Pirate, Rogue or Warlock (spelled out by
  # `Doppelgang.Oracle.Object.requirement/1`).
  defp subtype("outlaw"), do: {:subtype, :outlaw}
  defp subtype("outlaws"), do: {:plural, {:subtype, :outlaw}}

  defp subtype(word) do
    case @subtype_plurals[word] do
      nil -> singular(word, &if(s = @subtypes[&1], do: {:subtype, s}))
      s -> {:plural, {:subtype, s}}
    end
  end

  # "non-Dragon".
  defp non_subtype("non-" <> rest) do
    case subtype(String.downcase(rest)) do
      {:subtype, _} = subtype -> {:non, subtype}
      _ -> nil
    end
  end

  defp non_subtype(_), do: nil

  # "nonblack", "noncreature", "nonlegendary", "nontoken".
  defp non("non" <> rest) when rest != "" do
    case common(rest) do
      {:word, _} -> nil
      {:plural, _} -> nil
      {kind, _} = token when kind in [:colour, :supertype, :type, :noun] -> {:non, token}
      _ -> nil
    end
  end

  defp non(_), do: nil

  # The token for `word`, or for its singular with `{:plural, _}`: "creatures",
  # "abilities", "Wolves", "Elves".
  defp singular(word, find) do
    with nil <- find.(word) do
      [
        String.replace_suffix(word, "ies", "y"),
        String.replace_suffix(word, "ves", "f"),
        String.replace_suffix(word, "es", ""),
        String.replace_suffix(word, "s", "")
      ]
      |> Enum.reject(&(&1 == word))
      |> Enum.find_value(fn w -> if token = find.(w), do: {:plural, token} end)
    end
  end

  # Joins words that make one token: two-word keywords ("first strike") and counters
  # ("+1/+1 counter", "stun counters").
  defp combine([{:word, a}, {:word, b} | rest]) when is_map_key(@keyword_pairs, {a, b}),
    do: [{:keyword, @keyword_pairs[{a, b}]} | combine(rest)]

  # 702.164: "toxic 1", a keyword with a number.
  defp combine([{:word, "toxic"}, {:number, n} | rest]) when is_integer(n),
    do: [{:keyword, {:toxic, n}} | combine(rest)]

  defp combine([kind, {:word, counter} | rest]) when counter in ["counter", "counters"] do
    case counter_kind(kind) do
      nil ->
        [kind | combine([{:word, counter} | rest])]

      atom ->
        token = {:counter, atom}
        [if(counter == "counters", do: {:plural, token}, else: token) | combine(rest)]
    end
  end

  defp combine([token | rest]), do: [token | combine(rest)]
  defp combine([]), do: []

  defp counter_kind({:mod, 1, 1}), do: @counter_kinds["+1/+1"]
  defp counter_kind({:mod, -1, -1}), do: @counter_kinds["-1/-1"]
  # 122.1a: of any other size.
  defp counter_kind({:mod, 0, -1}), do: @counter_kinds["-0/-1"] || {:pt, 0, -1}
  defp counter_kind({:mod, p, t}) when is_integer(p) and is_integer(t), do: {:pt, p, t}
  defp counter_kind({:word, word}), do: @counter_kinds[word]

  defp counter_kind({:subtype, s}),
    do: Enum.find_value(@counter_kinds, fn {_, k} -> k == s && k end)

  defp counter_kind(_), do: nil
end
