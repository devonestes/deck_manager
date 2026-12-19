defmodule Doppelgang.Oracle.Copy do
  @moduledoc """
  The grammar of a copy (707): what is copied and the exceptions to the
  copiable values (707.9), over the tokens of `Doppelgang.Oracle.Lexer`:

      copy       := ("a copy" | "copies") "of" object [","] ["except" exceptions]
      exceptions := exception (("and" | ", and" | ",") exception)*
      exception  := ("it's" | "they're") P/T
                  | ("it's" | "they're") ["a" | "an"] subtype+ "in addition to"
                    ("its" | "their") "other" type "types"
                  | ("it" "isn't" | "they aren't") supertype
                  | ("it" | "they") ("has" | "have") (keywords ["and" quoted-ability] | quoted-ability)

  However it's worded ("create a token that's a copy of", "enter as a copy
  of", "become copies of"), a copy is one rule: the copy's copiable values
  are the object's, then the exceptions (`Doppelgang.Copy`). An exception
  is `{:pt, power, toughness}`, `{:add_subtypes, subtypes}`,
  `{:not_supertype, supertype}`, `{:keywords, keywords}` or `{:quoted, i}` (the
  quoted ability with that index).
  """

  alias Doppelgang.Oracle.Object

  @doc """
  A copy at the start of `tokens`: `{:ok, object, exceptions, rest}` (the
  object as `Doppelgang.Oracle.Object.parse/1` reads it, or a reference
  `{:ref, :self | :it}`), or :error.
  """
  def read([{:word, "a"}, {:word, "copy"}, {:word, "of"} | rest]), do: of(rest)
  def read([{:word, "copies"}, {:word, "of"} | rest]), do: of(rest)
  def read(_), do: :error

  defp of(tokens) do
    with {:ok, object, rest} <- object(tokens),
         {:ok, exceptions, rest} <- exceptions(rest),
         do: {:ok, object, exceptions, rest}
  end

  defp object([:self | rest]), do: {:ok, {:ref, :self}, rest}
  defp object([{:word, "it"} | rest]), do: {:ok, {:ref, :it}, rest}

  defp object([{:word, "that"}, noun | rest])
       when noun in [{:type, :creature}, {:noun, :permanent}, {:noun, :card}],
       do: {:ok, {:ref, :it}, rest}

  defp object(tokens), do: Object.parse(tokens)

  defp exceptions([:comma, {:word, "except"} | rest]), do: exception(rest, [])
  defp exceptions([{:word, "except"} | rest]), do: exception(rest, [])
  defp exceptions(rest), do: {:ok, [], rest}

  defp exception(tokens, acc) do
    case one(tokens) do
      {:ok, e, rest} ->
        acc = Enum.reverse(List.wrap(e), acc)

        case rest do
          [:comma, {:word, "and"} | more] -> exception(more, acc)
          [{:word, "and"} | more] -> exception(more, acc)
          [:comma | more] -> exception(more, acc)
          _ -> {:ok, Enum.reverse(acc), rest}
        end

      :error ->
        :error
    end
  end

  @its ["it's", "they're"]

  defp one([{:word, w}, {:pt, p, t} | rest]) when w in @its and is_integer(p),
    do: {:ok, {:pt, p, t}, rest}

  defp one([{:word, w} | rest]) when w in @its do
    rest = with [{:word, a} | more] when a in ["a", "an"] <- rest, do: more
    {subtypes, rest} = Enum.split_while(rest, &match?({:subtype, _}, &1))

    # "In addition to its other types", "... other creature types".
    rest =
      case rest do
        [{:word, "in"}, {:word, "addition"}, {:word, "to"}, whose, other, {:type, _} | more] ->
          [{:word, "in"}, {:word, "addition"}, {:word, "to"}, whose, other | more]

        _ ->
          rest
      end

    case rest do
      [
        {:word, "in"},
        {:word, "addition"},
        {:word, "to"},
        {:word, whose},
        {:word, "other"},
        {:word, "types"} | rest
      ]
      when subtypes != [] and whose in ["its", "their"] ->
        {:ok, {:add_subtypes, for({:subtype, s} <- subtypes, do: s)}, rest}

      _ ->
        :error
    end
  end

  defp one([{:word, "it"}, {:word, "isn't"}, {:supertype, s} | rest]),
    do: {:ok, {:not_supertype, s}, rest}

  defp one([{:word, "they"}, {:word, "aren't"}, {:supertype, s} | rest]),
    do: {:ok, {:not_supertype, s}, rest}

  defp one([{:word, who}, {:word, has} | rest])
       when who in ["it", "they"] and has in ["has", "have"] do
    case keywords(rest, []) do
      {[_ | _] = keywords, [{:word, "and"}, :open_ability, {:number, i}, :close_ability | rest]} ->
        {:ok, [{:keywords, keywords}, {:quoted, i}], rest}

      {[_ | _] = keywords, rest} ->
        {:ok, {:keywords, keywords}, rest}

      {[], [:open_ability, {:number, i}, :close_ability | rest]} ->
        {:ok, {:quoted, i}, rest}

      _ ->
        :error
    end
  end

  defp one(_), do: :error

  defp keywords([{:keyword, k} | rest], acc) do
    case rest do
      [:comma, {:word, "and"}, {:keyword, _} | _] -> keywords(tl(tl(rest)), [k | acc])
      [{:word, "and"}, {:keyword, _} | _] -> keywords(tl(rest), [k | acc])
      [:comma, {:keyword, _} | _] -> keywords(tl(rest), [k | acc])
      _ -> {Enum.reverse([k | acc]), rest}
    end
  end

  defp keywords(rest, acc), do: {Enum.reverse(acc), rest}
end
