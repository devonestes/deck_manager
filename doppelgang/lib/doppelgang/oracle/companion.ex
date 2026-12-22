defmodule Doppelgang.Oracle.Companion do
  @moduledoc """
  The grammar of a companion's condition on its player's starting deck (702.139a), over the
  tokens of `Doppelgang.Oracle.Lexer`:

      condition := "each" cards "in your starting deck" property
                 | "no" cards "in your starting deck" ("has" | "is") quality
                 | "your starting deck contains only" cards ("and" cards)*
                 | "your starting deck contains at least" N "cards more than the minimum deck size"
      property  := "has" quality | "is" ("a" | "an") cards
                 | "has a different name" | "shares a card type"
      quality   := "mana value" N "or" ("less" | "greater")
                 | "an activated ability"
                 | "more than one of the same mana symbol in its mana cost"
      cards     := ["nonland" | "permanent" | card type | subtype (("," | "or") subtype)*]
                   ("card" | "cards") ["with" (quality | ("even" | "odd") "mana values")]

  `read/1` gives the term `Doppelgang.Companion.met?/3` checks, or `:error` for a text it
  can't read whole:

    * `{:each, filters, property}`: every card that fits `filters` has `property`, one of
      `{:fits, filters}`, `:different_name` (no two share one) and `:shares_type` (one card
      type is on all of them)
    * `{:none, filters, filters}`: no card that fits the first fits the second
    * `{:only, [filters]}`: every card fits one of these
    * `{:more_than_minimum, n}`: that many cards over the least a deck may have

  Filters are `Doppelgang.Target.card_holds?/2`'s.
  """

  alias Doppelgang.Oracle.Lexer

  @in_deck [word: "in", word: "your", word: "starting", word: "deck"]
  @contains [word: "your", word: "starting", word: "deck", word: "contains"]

  @doc "The condition `text` (after \"Companion — \") says, or `:error`."
  def read(text) do
    with {:ok, tokens} <- sentence(Lexer.lex(text)), do: condition(tokens)
  end

  defp sentence(tokens) do
    case List.pop_at(tokens, -1) do
      {:period, tokens} -> {:ok, tokens}
      _ -> :error
    end
  end

  defp condition([{:word, word} | rest]) when word in ["each", "no"] do
    with {:ok, cards, rest} <- cards(rest),
         {@in_deck, rest} <- Enum.split(rest, 4),
         {:ok, property} <- property(word, rest) do
      {:ok, {if(word == "each", do: :each, else: :none), cards, property}}
    else
      _ -> :error
    end
  end

  defp condition(tokens) do
    case Enum.split(tokens, 4) do
      {@contains, [{:word, "only"} | rest]} -> only(rest, [])
      {@contains, [{:word, "at"}, {:word, "least"} | rest]} -> size(rest)
      _ -> :error
    end
  end

  defp size([
         {:number, n},
         {:plural, {:noun, :card}},
         {:word, "more"},
         {:word, "than"},
         {:word, "the"},
         {:word, "minimum"},
         {:word, "deck"},
         {:word, "size"}
       ])
       when is_integer(n),
       do: {:ok, {:more_than_minimum, n}}

  defp size(_), do: :error

  defp only(tokens, acc) do
    case cards(tokens) do
      {:ok, cards, []} -> {:ok, {:only, Enum.reverse([cards | acc])}}
      {:ok, cards, [{:word, "and"} | rest]} -> only(rest, [cards | acc])
      _ -> :error
    end
  end

  defp property("each", [{:word, "has"}, {:word, "a"}, {:word, "different"}, {:word, "name"}]),
    do: {:ok, :different_name}

  defp property("each", [{:word, "shares"}, {:word, "a"}, {:noun, :card}, {:word, "type"}]),
    do: {:ok, :shares_type}

  defp property("each", [{:word, "is"}, {:word, a} | rest]) when a in ["a", "an"] do
    case cards(rest) do
      {:ok, filters, []} -> {:ok, {:fits, filters}}
      _ -> :error
    end
  end

  defp property(word, [{:word, "has"} | rest]) do
    case quality(rest) do
      {:ok, filter, []} -> {:ok, if(word == "each", do: {:fits, [filter]}, else: [filter])}
      _ -> :error
    end
  end

  defp property(_word, _tokens), do: :error

  defp quality([
         {:word, "mana"},
         {:word, "value"},
         {:number, n},
         {:word, "or"},
         {:word, than} | rest
       ])
       when is_integer(n) and than in ["less", "greater"],
       do: {:ok, {if(than == "less", do: :max_mana_value, else: :min_mana_value), n}, rest}

  defp quality([{:word, "an"}, {:noun, :activated}, {:noun, :ability} | rest]),
    do: {:ok, :activated_ability, rest}

  defp quality([
         {:word, "more"},
         {:word, "than"},
         {:number, 1},
         {:word, "of"},
         {:word, "the"},
         {:word, "same"},
         {:word, "mana"},
         {:word, "symbol"},
         {:word, "in"},
         {:word, "its"},
         {:word, "mana"},
         {:word, "cost"} | rest
       ]),
       do: {:ok, :repeated_mana_symbol, rest}

  defp quality(_), do: :error

  defp cards(tokens) do
    with {:ok, kind, rest} <- kind(tokens), do: with_quality(kind, rest)
  end

  defp kind([{:non, {:type, type}} | rest]), do: noun(rest, [{:not_type, type}])
  defp kind([{:noun, :permanent} | rest]), do: noun(rest, [:permanent])
  defp kind([{:type, type} | rest]), do: noun(rest, [{:types, [type]}])
  defp kind([{:subtype, _} | _] = tokens), do: subtypes(tokens, [])
  defp kind(tokens), do: noun(tokens, [])

  defp subtypes([{:subtype, subtype} | rest], acc), do: subtypes(rest, [subtype | acc])
  defp subtypes([:comma | rest], acc), do: subtypes(rest, acc)
  defp subtypes([{:word, "or"} | rest], acc), do: subtypes(rest, acc)
  defp subtypes(rest, acc), do: noun(rest, [{:subtypes, Enum.reverse(acc)}])

  defp noun([{:noun, :card} | rest], filters), do: {:ok, filters, rest}
  defp noun([{:plural, {:noun, :card}} | rest], filters), do: {:ok, filters, rest}
  defp noun(_, _), do: :error

  defp with_quality(filters, [{:word, "with"}, {:word, parity}, {:word, "mana"}, values | rest])
       when parity in ["even", "odd"] and values in [{:word, "values"}, {:word, "value"}],
       do:
         {:ok, filters ++ [if(parity == "even", do: :even_mana_value, else: :odd_mana_value)],
          rest}

  defp with_quality(filters, [{:word, "with"} | rest]) do
    with {:ok, filter, rest} <- quality(rest), do: {:ok, filters ++ [filter], rest}
  end

  defp with_quality(filters, rest), do: {:ok, filters, rest}
end
