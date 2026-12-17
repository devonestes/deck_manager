defmodule Doppelgang.Oracle.Optional do
  @moduledoc """
  The grammar of an optional action, "you may ..." (608.2c–d; 603.5 for a
  triggered ability), with what follows it in the next sentences, over the
  tokens of `Doppelgang.Oracle.Lexer`:

      optional  := ("you" | "any opponent") "may" action [follow-up]
      action    := "pay" cost | "sacrifice" object | effect
      cost      := mana-symbol+ ["any number of times"] | {E}+ | N "life"
      follow-up := "." ("if you do" | "if they do" | "when you do"
                       | "when you pay this cost one or more times") "," text
                   ["." "if you don't" "," text]
                   ("when you do": with the sentences after it that start "it" or
                   "that creature")
                 | "." "if you don't" "," text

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
  * `action`: `{:pay, {:mana, cost}}` (cost as in a mana cost),
    `{:pay, {:mana_times, cost}}` (that cost any number of times),
    `{:pay, {:energy, n}}`, `{:pay, {:life, n}}`, `{:sacrifice, object}`
    (an `Doppelgang.Oracle.Object` with no target), or `{:effect, text}`
  * `then`: the text after "if you do" (or "when you do", with `reflexive`:
    a reflexive triggered ability, 603.12), or nil
  * `otherwise`: the text after "if you don't", or nil
  """
  @type t :: %__MODULE__{}

  defstruct who: :you, action: nil, then: nil, reflexive: false, otherwise: nil

  @doc "The optional action at the start of `sentences`, and the sentences after it, or :error."
  @spec read([String.t()]) :: {:ok, t(), [String.t()]} | :error
  def read(["you may " <> text | rest]), do: read(:you, text, rest)
  def read(["any opponent may " <> text | rest]), do: read(:opponent, text, rest)
  def read(_sentences), do: :error

  defp read(who, text, rest) do
    with {:ok, action} <- action(text, Lexer.lex(text)) do
      {optional, rest} = follow_up(%__MODULE__{action: action, who: who}, rest)
      {:ok, optional, rest}
    end
  end

  defp follow_up(optional, ["if you do, " <> then | rest]),
    do: otherwise(%{optional | then: then}, rest)

  defp follow_up(%{who: :opponent} = optional, ["if they do, " <> then | rest]),
    do: otherwise(%{optional | then: then}, rest)

  # The reflexive ability goes on while its sentences are about what it targets: "When you
  # do, put a +1/+1 counter on target attacking creature. It gains trample until end of
  # turn."
  defp follow_up(optional, ["when you do, " <> then | rest]) do
    {more, rest} = Enum.split_while(rest, &String.starts_with?(&1, ["it ", "that creature "]))
    otherwise(%{optional | then: Enum.join([then | more], ". "), reflexive: true}, rest)
  end

  defp follow_up(%{action: {:pay, {:mana_times, _}}} = optional, [
         "when you pay this cost one or more times, " <> then | rest
       ]),
       do: otherwise(%{optional | then: then, reflexive: true}, rest)

  defp follow_up(optional, rest), do: otherwise(optional, rest)

  defp otherwise(optional, ["if you don't, " <> otherwise | rest]),
    do: {%{optional | otherwise: otherwise}, rest}

  defp otherwise(optional, rest), do: {optional, rest}

  defp action(text, [{:word, "pay"} | cost]) do
    case cost(cost) do
      {:ok, cost} -> {:ok, {:pay, cost}}
      :error -> {:ok, {:effect, text}}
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

  defp action(text, _tokens), do: {:ok, {:effect, text}}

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
