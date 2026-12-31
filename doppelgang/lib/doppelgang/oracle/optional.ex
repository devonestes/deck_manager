defmodule Doppelgang.Oracle.Optional do
  @moduledoc """
  The grammar of an optional action, "you may ..." (608.2c–d; 603.5 for a
  triggered ability), with what follows it in the next sentences, over the
  tokens of `Doppelgang.Oracle.Lexer`:

      optional  := ("you" | "any opponent" | "that creature's controller" | "its controller")
                   "may" action [follow-up]
      action    := "pay" cost ["if" condition] | "sacrifice" object
                 | "pay" cost "and sacrifice" object
                 | "discard a" type "card"
                 | "remove a" counter "from each of" N objects
                 | effect [". Put that card ..." (after "reveal cards ... until")]
      cost      := mana-symbol+ ["any number of times"] | {E}+ | N "life"
      follow-up := "." ("if you do" | "if they do" | "when you do"
                       | "when you pay this cost one or more times") "," text
                   ["." otherwise "," text]
                   ("when you do": with the sentences after it, up to "if you don't")
                 | "." otherwise "," text
      otherwise := "if you don't" | "if you didn't create a token this way" (after
                   "if you do, create ...")

  `read/1` takes the sentences of an ability (lower-cased at the start, as
  `Doppelgang.Oracle` splits them) and gives an `%Optional{}` and the
  sentences after it. The effect of the action and the texts after "if you
  do" and "if you don't" are left to `Doppelgang.Oracle` to read; a cost
  and what's sacrificed are read here. However it's worded, it's one rule:
  the player (the controller, unless an opponent is named) chooses as it resolves whether to do it, may choose to only if
  it can be done, and what follows "if you do" happens only if it was.
  """

  alias Doppelgang.Oracle.{Lexer, Object}

  @typedoc """
  * `who`: who chooses and does it, `:you` (the controller) or `:opponent`
    (with two players, the opponent)
  * `action`: `{:pay, {:mana, cost}}` (cost as in a mana cost), `{:discard, type}`,
    `{:pay, {:mana_times, cost}}` (that cost any number of times),
    `{:pay, {:energy, n}}`, `{:pay, {:life, n}}`, `{:sacrifice, object}`
    (an `Doppelgang.Oracle.Object` with no target), `{:pay_and_sacrifice, cost, object}`,
    `{:remove_counter_each,
    kind, n, object}` (one counter from each of n of their permanents),
    `{:collect_evidence, n}` (701.59a), or
    `{:effect, text}`
  * `then`: the text after "if you do" (or "when you do", with `reflexive`:
    a reflexive triggered ability, 603.12), or nil
  * `otherwise`: the text after "if you don't", or nil
  * `condition`: the text of a condition on paying ("you may pay {1}{G} if
    this permanent is attached to a creature you control"), or nil: if it
    doesn't hold, the player can't choose to pay
  """
  @type t :: %__MODULE__{}

  defstruct who: :you, action: nil, then: nil, reflexive: false, otherwise: nil, condition: nil

  @doc "The optional action at the start of `sentences`, and the sentences after it, or :error."
  @spec read([String.t()]) :: {:ok, t(), [String.t()]} | :error
  def read(["you may " <> text | rest]), do: read(:you, text, rest)
  def read(["any opponent may " <> text | rest]), do: read(:opponent, text, rest)

  # "That creature's controller may draw a card": the controller of what triggered it.
  def read(["that creature's controller may " <> text | rest]),
    do: read(:subject_controller, text, rest)

  def read(["its controller may " <> text | rest]), do: read(:subject_controller, text, rest)
  def read(_sentences), do: :error

  defp read(who, text, rest) do
    {text, condition} =
      case Regex.run(~r/^(pay \S+) if (.+)$/, text) do
        [_, pay, condition] -> {pay, condition}
        nil -> {text, nil}
      end

    with {:ok, action} <- action(text, Lexer.lex(text)) do
      {optional, rest} =
        follow_up(%__MODULE__{action: action, who: who, condition: condition}, rest)

      {:ok, optional, rest}
    end
  end

  defp follow_up(optional, ["if you do, " <> then | rest]),
    do: otherwise(%{optional | then: then}, rest)

  defp follow_up(%{who: :opponent} = optional, ["if they do, " <> then | rest]),
    do: otherwise(%{optional | then: then}, rest)

  # 603.12: the reflexive triggered ability is the rest of the text, up to "if you don't".
  defp follow_up(optional, ["when you do, " <> then | rest]) do
    {more, rest} = Enum.split_while(rest, &(not String.starts_with?(&1, "if you don't, ")))
    otherwise(%{optional | then: Enum.join([then | more], ". "), reflexive: true}, rest)
  end

  defp follow_up(%{action: {:pay, {:mana_times, _}}} = optional, [
         "when you pay this cost one or more times, " <> then | rest
       ]),
       do: otherwise(%{optional | then: then, reflexive: true}, rest)

  # "You may reveal cards from the top of your library until you reveal a creature card. Put
  # that card into your hand and the rest on the bottom ...": the sentence that finishes the
  # process is part of the action, all or nothing.
  defp follow_up(
         %{action: {:effect, "reveal cards from the top of your library until " <> _ = text}} =
           optional,
         ["put that card " <> _ = put | rest]
       ),
       do: otherwise(%{optional | action: {:effect, text <> ". " <> put}}, rest)

  defp follow_up(optional, rest), do: otherwise(optional, rest)

  defp otherwise(optional, ["if you don't, " <> otherwise | rest]),
    do: {%{optional | otherwise: otherwise}, rest}

  # When what "if you do" does is create a token, "if you didn't create a token this way"
  # says the same.
  defp otherwise(%{then: "create " <> _} = optional, [
         "if you didn't create a token this way, " <> otherwise | rest
       ]),
       do: {%{optional | otherwise: otherwise}, rest}

  defp otherwise(optional, rest), do: {optional, rest}

  # "Pay {1} and sacrifice an artifact": both or neither.
  defp action(text, [{:word, "pay"} | cost]) do
    with {mana, [{:word, "and"}, {:word, "sacrifice"} | object]} <-
           Enum.split_while(cost, &(&1 != {:word, "and"})),
         {:ok, {:mana, mana}} <- cost(mana),
         {:ok, %Object{determiner: :a} = object, []} <- Object.parse(object) do
      {:ok, {:pay_and_sacrifice, mana, object}}
    else
      _ ->
        case cost(cost) do
          {:ok, cost} -> {:ok, {:pay, cost}}
          :error -> pay_and(text)
        end
    end
  end

  # "Sacrifice a creature", "sacrifice another artifact or creature": one of theirs, of
  # their choice, nothing targeted. ("Sacrifice ~" is an ordinary effect.)
  defp action(text, [{:word, "sacrifice"} | object]) do
    case Object.parse(object) do
      {:ok, %Object{determiner: d} = object, []} when d in [:a, :one_or_more] ->
        {:ok, {:sacrifice, object}}

      _ ->
        {:ok, {:effect, text}}
    end
  end

  # "Discard a creature card": one of that type, of their choice.
  defp action(_text, [{:word, "discard"}, {:word, "a"}, {:type, type}, {:noun, :card}]),
    do: {:ok, {:discard, type}}

  # "Discard a nonland card".
  defp action(_text, [
         {:word, "discard"},
         {:word, "a"},
         {:non, {:type, :land}},
         {:noun, :card}
       ]),
       do: {:ok, {:discard, :nonland}}

  # 701.59a: "collect evidence N", exiling cards from their graveyard with total mana value
  # N or greater.
  defp action(_text, [{:word, "collect"}, {:word, "evidence"}, {:number, n}]) when is_integer(n),
    do: {:ok, {:collect_evidence, n}}

  # "Remove a +1/+1 counter from each of two creatures you control": of their choice,
  # nothing targeted.
  defp action(text, [
         {:word, "remove"},
         {:word, "a"},
         {:counter, kind},
         {:word, "from"},
         {:word, "each"},
         {:word, "of"},
         {:number, n} | object
       ])
       when is_integer(n) do
    case Object.parse([{:word, "a"} | singular(object)]) do
      {:ok, %Object{determiner: :a} = object, []} ->
        {:ok, {:remove_counter_each, kind, n, object}}

      _ ->
        {:ok, {:effect, text}}
    end
  end

  defp action(text, _tokens), do: {:ok, {:effect, text}}

  # "Pay {4}{U}{U}{B}{B} and exile eight cards from your graveyard": mana and something else
  # of their choice, both or neither.
  defp pay_and(text) do
    with [_, mana, also] <- Regex.run(~r/^pay ((?:\{[^}]+\})+) and (exile .+)$/, text),
         {:ok, {:mana, mana}} <- cost(Lexer.lex(mana)) do
      {:ok, {:pay_and, mana, also}}
    else
      _ ->
        # "Pay {W}{B} and 2 life".
        with [_, mana, n] <- Regex.run(~r/^pay ((?:\{[^}]+\})+) and (\d+) life$/, text),
             {:ok, {:mana, mana}} <- cost(Lexer.lex(mana)),
             do: {:ok, {:pay_mana_and_life, mana, String.to_integer(n)}},
             else: (_ -> {:ok, {:effect, text}})
    end
  end

  defp singular([{:plural, noun} | rest]), do: [noun | rest]
  defp singular(tokens), do: tokens

  defp cost([:energy | _] = tokens) do
    if Enum.all?(tokens, &(&1 == :energy)), do: {:ok, {:energy, length(tokens)}}, else: :error
  end

  defp cost([{:number, n}, {:word, "life"}]) when is_integer(n), do: {:ok, {:life, n}}

  # "Pay {1}{U} any number of times": the cost as many times as they choose.
  defp cost([{:mana, _} | _] = tokens) when length(tokens) > 4 do
    case Enum.split(tokens, -4) do
      {mana, [{:word, "any"}, {:word, "number"}, {:word, "of"}, {:word, "times"}]} ->
        with {:ok, {:mana, cost}} <- cost(mana), do: {:ok, {:mana_times, cost}}

      _ ->
        cost_once(tokens)
    end
  end

  defp cost(tokens), do: cost_once(tokens)

  defp cost_once([{:mana, _} | _] = tokens) do
    if Enum.all?(tokens, &match?({:mana, _}, &1)),
      do: {:ok, {:mana, for({:mana, m} <- tokens, do: if(m == :x, do: :X, else: m))}},
      else: :error
  end

  defp cost_once(_tokens), do: :error
end
