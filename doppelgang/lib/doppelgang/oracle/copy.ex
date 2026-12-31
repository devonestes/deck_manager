defmodule Doppelgang.Oracle.Copy do
  @moduledoc """
  The grammar of a copy (707): what is copied and the exceptions to the
  copiable values (707.9), over the tokens of `Doppelgang.Oracle.Lexer`:

      copy       := ("a copy" | "copies") "of" object [","] ["except" exceptions]
      exceptions := exception (("and" | ", and" | ",") exception)*
      exception  := ("it's" | "they're") P/T
                  | ("it's" | "they're") ["a" | "an"] subtype+ "in addition to"
                    ("its" | "their") "other" type "types"
                  | ("it's" | "they're") description "in addition to its other types"
                    (`Doppelgang.Oracle.Description`)
                  | "its name is ~" | "it has this ability"
                  | ("it" "isn't" | "they aren't") supertype
                  | ("it" | "they") ("has" | "have") (keywords ["and" quoted-ability] | quoted-ability)

  However it's worded ("create a token that's a copy of", "enter as a copy
  of", "become copies of"), a copy is one rule: the copy's copiable values
  are the object's, then the exceptions (`Doppelgang.Copy`). An exception
  is `{:pt, power, toughness}`, `{:add_subtypes, subtypes}`, `{:add_types, types}`,
  `{:add_supertypes, supertypes}`, `{:colours, colours}`, `:own_name` ("except its name is
  ~"), `:this_ability` ("except it has this ability"),
  `{:not_supertype, supertype}`, `{:keywords, keywords}` or `{:quoted, i}` (the
  quoted ability with that index).
  """

  alias Doppelgang.Oracle.{Description, Object, Words}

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

  defp object([{:word, "that"}, {kind, noun} | rest])
       when kind in [:type, :subtype] or (kind == :noun and noun in [:permanent, :card]),
       do: {:ok, {:ref, :it}, rest}

  # "That artifact or creature": whichever it is.
  defp object([{:word, "that"}, {:type, _}, {:word, "or"}, {:type, _} | rest]),
    do: {:ok, {:ref, :it}, rest}

  defp object([{:word, w}, {kind, _} | rest])
       when w in ["enchanted", "equipped"] and kind in [:type, :subtype, :noun],
       do: {:ok, {:ref, :attached}, rest}

  defp object([{:word, "the"}, {:word, "sacrificed"}, {kind, _} | rest])
       when kind in [:type, :subtype, :noun],
       do: {:ok, {:ref, :sacrificed}, rest}

  defp object(tokens), do: Object.parse(tokens)

  defp exceptions([:comma, {:word, "except"} | rest]), do: exceptions([{:word, "except"} | rest])

  defp exceptions([{:word, "except"}, {:word, "that"} | rest]), do: exception(rest, [])
  defp exceptions([{:word, "except"} | rest]), do: exception(rest, [])
  defp exceptions(rest), do: {:ok, [], rest}

  defp exception(tokens, acc) do
    case tokens |> said() |> one() do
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

  # Whatever the copy is called ("it", "he", "the token", "those creatures"), or left out after the
  # first exception ("... in addition to its other types and has menace"): "it's", "it isn't", "it
  # has", "its name is".
  @pronouns ~w(it they he she)
  @one ["it's", "he's", "she's", "they're"]

  defp said([{:word, w}, {:word, "not"} | rest]) when w in @one,
    do: [{:word, "it"}, {:word, "isn't"} | rest]

  defp said([{:word, w} | rest]) when w in ["he's", "she's"], do: [{:word, "it's"} | rest]

  defp said([{:word, w}, {:word, "name"} | rest]) when w in ["his", "her"],
    do: [{:word, "its"}, {:word, "name"} | rest]

  # "They're 3/3 Dragon creatures": each a creature.
  defp said([{:word, "they're"} | rest]) do
    {what, more} = Enum.split_while(rest, &(&1 not in [:comma, {:word, "in"}, {:word, "and"}]))
    what = Enum.map(what, &if(match?({:plural, _}, &1), do: elem(&1, 1), else: &1))

    case {what, more} do
      {[{:pt, _, _}, _ | _], _} ->
        its = Enum.map(more, &if(&1 == {:word, "their"}, do: {:word, "its"}, else: &1))
        [{:word, "it's"}, {:word, "a"} | what ++ its]

      _ ->
        [{:word, "they're"} | what ++ more]
    end
  end

  defp said([{:word, w} | rest]) when w in @pronouns, do: verb(rest) || [{:word, w} | rest]

  defp said([{:word, the}, {_, _}, {:word, _} | _] = tokens) when the in ["the", "those"],
    do: verb(tl(tl(tokens))) || tokens

  defp said([{:word, "that"} | _] = tokens), do: tokens
  defp said(tokens), do: verb(tokens) || tokens

  defp verb([{:word, w} | rest]) when w in ["is", "are"], do: said([{:word, "it's"} | rest])

  defp verb([{:word, w} | rest]) when w in ["isn't", "aren't"],
    do: [{:word, "it"}, {:word, "isn't"} | rest]

  defp verb([{:word, w} | rest]) when w in ["has", "have"],
    do: [{:word, "it"}, {:word, "has"} | rest]

  defp verb(_), do: nil

  @its ["it's", "they're"]

  # "The copy is red": that colour and no other.
  defp one([{:word, w}, {:colour, c} | rest])
       when w in @its and (rest == [] or hd(rest) == :comma),
       do: {:ok, {:colours, [c]}, rest}

  defp one([{:word, w}, {:pt, p, t} | rest]) when w in @its and is_integer(p),
    do: {:ok, {:pt, p, t}, rest}

  # 205.4b: "it's legendary".
  # ("In addition to its other types" says no more.)
  defp one([{:word, w}, {:supertype, s} | rest])
       when w in @its and (rest == [] or hd(rest) in [:comma, {:word, "and"}, {:word, "in"}]) do
    rest =
      case rest do
        [{:word, "in"}, {:word, "addition"}, {:word, "to"}, _its, _other, _types | rest] -> rest
        rest -> rest
      end

    {:ok, {:add_supertypes, [s]}, rest}
  end

  # Any other description in addition to its other types (`Doppelgang.Oracle.Description`): "a
  # legendary 4/4 Human Villain creature", "an artifact".
  defp one([{:word, w} | rest] = tokens) when w in @its do
    with :error <- subtypes(tokens),
         {:ok, %{keep: keep, quotes: [], crew: nil} = d, rest}
         when keep in [:types, :colours_and_types] <- Description.parse(rest) do
      exceptions =
        [
          pt: d.base,
          add_supertypes: d.supertypes,
          add_types: d.types,
          add_subtypes: d.subtypes,
          keywords: d.keywords
        ]
        # ("In addition to its other colors": added to them.)
        |> Kernel.++([{if(keep == :types, do: :colours, else: :add_colours), d.colours}])
        |> Enum.reject(fn {_, said} -> said in [nil, []] end)
        |> Enum.map(fn
          {:pt, {p, t}} -> {:pt, p, t}
          exception -> exception
        end)

      {:ok, exceptions, rest}
    else
      # "It's a 5/5 black Demon": that power, toughness and colour, and those creature types
      # and no others.
      {:ok,
       %Description{
         keep: nil,
         base: {p, t},
         types: [],
         supertypes: [],
         quotes: [],
         crew: nil,
         name: nil
       } = d, rest} ->
        colours = if d.colours == [], do: [], else: [colours: d.colours]
        keywords = if d.keywords == [], do: [], else: [keywords: d.keywords]
        {:ok, [{:pt, p, t}, {:subtypes, d.subtypes}] ++ colours ++ keywords, rest}

      # "It's a legendary Human Mercenary Villain creature": that and nothing else (205.1a).
      {:ok,
       %Description{
         keep: nil,
         base: nil,
         types: [_ | _] = types,
         colours: colours,
         keywords: [],
         quotes: [],
         crew: nil,
         name: nil
       } = d, rest}
      when colours in [nil, []] ->
        supertypes = if d.supertypes == [], do: [], else: [{:add_supertypes, d.supertypes}]
        {:ok, [{:only, types, d.subtypes} | supertypes], rest}

      # "It's a 4/4 black Zombie creature with menace": that size, colour, card type and those
      # creature types, and the ability besides.
      {:ok,
       %Description{
         keep: nil,
         base: {p, t},
         types: [_ | _] = types,
         quotes: [],
         crew: nil,
         name: nil
       } = d, rest}
      when is_integer(p) ->
        more = [
          {:only, types, d.subtypes},
          add_supertypes: d.supertypes,
          colours: d.colours || [],
          keywords: d.keywords
        ]

        {:ok, [{:pt, p, t} | Enum.reject(more, &match?({_, []}, &1))], rest}

      {:ok, %Description{}, _} ->
        :error

      {:ok, _, _} = read ->
        read

      _ ->
        :error
    end
  end

  # "Its name is ~": the name the permanent whose ability it is has.
  defp one([{:word, "its"}, {:word, "name"}, {:word, "is"}, :self | rest]),
    do: {:ok, :own_name, rest}

  # "It has this ability": the one making the copy.
  defp one([{:word, "it"}, {:word, "has"}, {:word, "this"}, {:noun, :ability} | rest]),
    do: {:ok, :this_ability, rest}

  # "It has vigilance and this ability".
  defp one([{:word, "this"}, {:noun, :ability} | rest]), do: {:ok, :this_ability, rest}

  defp one([{:word, "it"}, {:word, "isn't"}, {:supertype, s} | rest]),
    do: {:ok, {:not_supertype, s}, rest}

  defp one([{:word, "the"}, {:noun, :token}, {:word, "isn't"}, {:supertype, s} | rest]),
    do: {:ok, {:not_supertype, s}, rest}

  defp one([{:word, "they"}, {:word, "aren't"}, {:supertype, s} | rest]),
    do: {:ok, {:not_supertype, s}, rest}

  # 702.73a: every creature type.
  defp one([{:word, "it"}, {:word, "has"}, {:word, "changeling"} | rest]),
    do: {:ok, {:add_subtypes, Words.creature_types()}, rest}

  # 702.116a: myriad does nothing with two players.
  defp one([{:word, "it"}, {:word, "has"}, {:word, "myriad"} | rest]), do: {:ok, [], rest}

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

  defp subtypes([{:word, _its} | rest]) do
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
