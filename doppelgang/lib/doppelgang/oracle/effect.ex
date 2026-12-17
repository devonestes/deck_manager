defmodule Doppelgang.Oracle.Effect do
  @moduledoc """
  The grammar of an effect clause: a verb and what it acts on ("destroy
  target nonblack creature", "return target creature to its owner's hand",
  "put a +1/+1 counter on each other creature you control", "target
  creature gets +2/+2 and gains flying until end of turn", "~ deals 3
  damage to any target"), over the tokens of `Doppelgang.Oracle.Lexer`,
  with its objects read by `Doppelgang.Oracle.Object`:

      effect     := imperative | [subject] predicate
                  | "until end of turn" "," subject predicate
      imperative := ("destroy" | "exile" | "tap" | "untap" | "counter" | "sacrifice") object
                  | "return" object "to" destination
                  | "put" counters "on" object
                  | "put" object ("onto the battlefield under your control"
                                  | "on top of" ("its owner's" | "your") "library")
      destination:= "its owner's hand" | "your hand" | "their owners' hands"
                  | "the battlefield"
      counters   := count (("," | "and" | ", and") count)*
      count      := N counter-kind ("+1/+1 counter", "two stun counters", "a flying counter")
      subject    := object
      predicate  := ["each"] ("get" | "gets") ±N/±N ["and" ("gain" | "gains") keywords]
                    "until end of turn"
                  | ["each"] ("gain" | "gains") keywords "until end of turn"
                  | ("deal" | "deals") amount "damage to" recipient
                    ["and" (recipient | amount "damage to" recipient)]
      keywords   := keyword (("," | "and" | ", and") keyword)*
      amount     := N | "that much"
      object     := reference | `Doppelgang.Oracle.Object`
      reference  := "~" | "it" | "that creature" | "that permanent" | "that card"
                  | "enchanted creature" | "enchanted permanent" | "equipped creature"
      recipient  := object | "you" | "the player or planeswalker that creature is attacking"

  `read/1` gives an `%Effect{}`; `Doppelgang.Oracle` turns it into the
  effect term `Doppelgang.Resolution` resolves, given what was targeted
  before it. A reference is `{:ref, :self | :it | :attached | :you |
  :defending}`.
  """

  alias Doppelgang.Oracle.{Lexer, Object}

  @typedoc """
  * `verb`: `:destroy`, `:exile`, `:tap`, `:untap`, `:counter`, `:sacrifice`,
    `:return`, `:put` (onto the battlefield or a library), `:put_counters`, `:get`, `:gain` or `:damage`
  * `subject`: who gets, gains or deals (an object, a reference or nil)
  * `object`: what the verb acts on
  * `to`: where it's returned or put, `:hand`, `:battlefield` or `:library` (on top)
  * `counters`: `[{kind, n}]`, `kind` a counter kind or keyword
  * `pt`: `{power, toughness}`, each an integer, `:x` or `{:minus, :x}`
  * `keywords`: keywords gained
  * `damage`: `[{amount, recipient}]`, `amount` an integer, `:x` or
    `:that_much`
  * `duration`: `:end_of_turn` or nil
  """
  @type t :: %__MODULE__{}

  defstruct verb: nil,
            subject: nil,
            object: nil,
            to: nil,
            counters: [],
            pt: nil,
            keywords: [],
            damage: [],
            duration: nil

  @imperatives %{
    "destroy" => :destroy,
    "exile" => :exile,
    "tap" => :tap,
    "untap" => :untap,
    "counter" => :counter,
    "sacrifice" => :sacrifice
  }

  @doc "The effect `text` (or tokens) is, all of it, or :error."
  @spec read(String.t() | [Lexer.token()]) :: {:ok, t()} | :error
  def read(text) when is_binary(text), do: read(Lexer.lex(text))

  def read(tokens) do
    case effect(tokens) do
      {:ok, effect, []} -> {:ok, effect}
      _ -> :error
    end
  end

  ## Effects

  defp effect([{:word, "until"}, {:word, "end"}, {:word, "of"}, {:word, "turn"}, :comma | rest]) do
    with {:ok, %{duration: nil} = effect, rest} <- subject_effect(rest),
         true <- effect.verb in [:get, :gain] do
      {:ok, %{effect | duration: :end_of_turn}, rest}
    else
      _ -> :error
    end
  end

  defp effect([{:word, verb} | rest]) when is_map_key(@imperatives, verb) do
    with {:ok, object, rest} <- object(rest),
         do: {:ok, %__MODULE__{verb: @imperatives[verb], object: object}, rest}
  end

  defp effect([{:word, "return"} | rest]) do
    with {:ok, object, [{:word, "to"} | rest]} <- object(rest),
         {:ok, to, rest} <- destination(rest),
         do: {:ok, %__MODULE__{verb: :return, object: object, to: to}, rest}
  end

  defp effect([{:word, "put"} | rest]) do
    with :error <- put_counters(rest),
         {:ok, object, rest} <- object(rest),
         {:ok, to, rest} <- put_where(rest),
         do: {:ok, %__MODULE__{verb: :put, object: object, to: to}, rest}
  end

  defp effect([{:word, deal} | _] = tokens) when deal in ["deal", "deals"],
    do: predicate(nil, tokens)

  defp effect(tokens), do: subject_effect(tokens)

  defp subject_effect(tokens) do
    with {:ok, subject, rest} <- object(tokens), do: predicate(subject, rest)
  end

  defp put_counters(tokens) do
    with {:ok, counters, [{:word, "on"} | rest]} <- counters(tokens, []),
         {:ok, object, rest} <- object(rest),
         do: {:ok, %__MODULE__{verb: :put_counters, counters: counters, object: object}, rest},
         else: (_ -> :error)
  end

  defp put_where([
         {:word, "onto"},
         {:word, "the"},
         {:word, "battlefield"},
         {:word, "under"},
         {:word, "your"},
         {:word, "control"} | rest
       ]),
       do: {:ok, :battlefield, rest}

  defp put_where([{:word, "on"}, {:word, "top"}, {:word, "of"} | rest]) do
    case rest do
      [{:word, "its"}, {:word, "owner's"}, {:word, "library"} | rest] -> {:ok, :library, rest}
      [{:word, "your"}, {:word, "library"} | rest] -> {:ok, :library, rest}
      _ -> :error
    end
  end

  defp put_where(_), do: :error

  # "Up to two target creatures each get +1/+1 until end of turn."
  defp predicate(subject, [{:word, "each"} | rest]) when subject != nil,
    do: predicate(subject, rest)

  defp predicate(subject, [{:word, get}, {:mod, p, t} | rest]) when get in ["get", "gets"] do
    effect = %__MODULE__{verb: :get, subject: subject, pt: {p, t}}

    case rest do
      [{:word, "and"}, {:word, gain} | rest] when gain in ["gain", "gains"] ->
        with {:ok, keywords, rest} <- keywords(rest, []),
             do: until_end_of_turn(%{effect | keywords: keywords}, rest)

      _ ->
        until_end_of_turn(effect, rest)
    end
  end

  defp predicate(subject, [{:word, gain} | rest]) when gain in ["gain", "gains"] do
    with {:ok, keywords, rest} <- keywords(rest, []),
         do:
           until_end_of_turn(
             %__MODULE__{verb: :gain, subject: subject, keywords: keywords},
             rest
           )
  end

  defp predicate(subject, [{:word, deal} | rest]) when deal in ["deal", "deals"] do
    with {:ok, first, rest} <- damage(rest) do
      effect = %__MODULE__{verb: :damage, subject: subject}

      case rest do
        [{:word, "and"} | more] ->
          case damage(more) do
            {:ok, second, rest} ->
              {:ok, %{effect | damage: [first, second]}, rest}

            :error ->
              with {:ok, recipient, rest} <- recipient(more),
                   do: {:ok, %{effect | damage: [first, {elem(first, 0), recipient}]}, rest}
          end

        _ ->
          {:ok, %{effect | damage: [first]}, rest}
      end
    end
  end

  defp predicate(_subject, _tokens), do: :error

  defp until_end_of_turn(effect, [
         {:word, "until"},
         {:word, "end"},
         {:word, "of"},
         {:word, "turn"} | rest
       ]),
       do: {:ok, %{effect | duration: :end_of_turn}, rest}

  defp until_end_of_turn(%{verb: verb} = effect, rest) when verb in [:get, :gain],
    do: {:ok, effect, rest}

  ## Damage

  # "3 damage to any target".
  defp damage(tokens) do
    with {:ok, amount, [{:word, "damage"}, {:word, "to"} | rest]} <- amount(tokens),
         {:ok, recipient, rest} <- recipient(rest),
         do: {:ok, {amount, recipient}, rest}
  end

  defp amount([{:word, "that"}, {:word, "much"} | rest]), do: {:ok, :that_much, rest}
  defp amount([{:number, n} | rest]), do: {:ok, n, rest}
  defp amount([{:word, a} | rest]) when a in ["a", "an"], do: {:ok, 1, rest}
  defp amount(_), do: :error

  defp recipient([{:word, "you"} | rest]), do: {:ok, {:ref, :you}, rest}

  # 506.2: with two players and no planeswalkers, the defending player.
  defp recipient([
         {:word, "the"},
         {:noun, :player},
         {:word, "or"},
         {:type, :planeswalker},
         {:word, "that"},
         {:type, :creature},
         {:word, "is"},
         {:word, "attacking"} | rest
       ]),
       do: {:ok, {:ref, :defending}, rest}

  defp recipient(tokens), do: object(tokens)

  ## Objects

  defp object([:self | rest]), do: {:ok, {:ref, :self}, rest}
  defp object([{:word, "it"} | rest]), do: {:ok, {:ref, :it}, rest}

  defp object([{:word, "that"}, noun | rest])
       when noun in [{:type, :creature}, {:noun, :permanent}, {:noun, :card}],
       do: {:ok, {:ref, :it}, rest}

  defp object([{:word, "enchanted"}, noun | rest])
       when noun in [{:type, :creature}, {:noun, :permanent}],
       do: {:ok, {:ref, :attached}, rest}

  defp object([{:word, "equipped"}, {:type, :creature} | rest]),
    do: {:ok, {:ref, :attached}, rest}

  defp object(tokens), do: Object.parse(tokens)

  defp destination([{:word, "its"}, {:word, "owner's"}, {:word, "hand"} | rest]),
    do: {:ok, :hand, rest}

  defp destination([{:word, "your"}, {:word, "hand"} | rest]), do: {:ok, :hand, rest}

  defp destination([{:word, "their"}, {:word, "owners'"}, {:word, "hands"} | rest]),
    do: {:ok, :hand, rest}

  defp destination([{:word, "the"}, {:word, "battlefield"} | rest]),
    do: {:ok, :battlefield, rest}

  defp destination(_), do: :error

  ## Lists

  # "a +1/+1 counter", "two -1/-1 counters", "a flying counter, a deathtouch counter, and
  # a lifelink counter".
  defp counters(tokens, acc) do
    with {:ok, count, rest} <- count(tokens) do
      acc = [count | acc]

      case and_more(rest) do
        {:ok, more} ->
          case counters(more, acc) do
            {:ok, _, _} = ok -> ok
            :error -> {:ok, Enum.reverse(acc), rest}
          end

        :error ->
          {:ok, Enum.reverse(acc), rest}
      end
    end
  end

  defp count(tokens) do
    with {:ok, n, rest} when is_integer(n) or n == :x <- amount(tokens) do
      case rest do
        [{:counter, kind} | rest] when n == 1 -> {:ok, {kind, n}, rest}
        [{:plural, {:counter, kind}} | rest] when n != 1 -> {:ok, {kind, n}, rest}
        [{:keyword, k}, {:word, "counter"} | rest] when n == 1 -> {:ok, {k, n}, rest}
        _ -> :error
      end
    else
      _ -> :error
    end
  end

  # "flying", "flying and vigilance", "flying, first strike, and lifelink".
  defp keywords([{:keyword, k} | rest], acc) do
    case and_more(rest) do
      {:ok, [{:keyword, _} | _] = more} -> keywords(more, [k | acc])
      _ -> {:ok, Enum.reverse([k | acc]), rest}
    end
  end

  defp keywords(_, _), do: :error

  defp and_more([:comma, {:word, "and"} | rest]), do: {:ok, rest}
  defp and_more([{:word, "and"} | rest]), do: {:ok, rest}
  defp and_more([:comma | rest]), do: {:ok, rest}
  defp and_more(_), do: :error
end
