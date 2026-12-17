defmodule Doppelgang.Oracle.Conditions do
  @moduledoc """
  The grammar of a condition ("you control three or more artifacts", "there
  are four or more card types among cards in your graveyard", "a creature
  died this turn", "you control a Mountain or a Plains"), over the tokens of
  `Doppelgang.Oracle.Lexer`, on top of `Doppelgang.Oracle.Object` and
  `Doppelgang.Oracle.Quantity`. It reads the text after "if", "as long as",
  "unless" or "activate only if":

      condition := clause ("or" clause)*
      clause    := "you control" object ("or" object)*     (a/an/another)
                 | "you control no" object
                 | "you control" N ("or more" | "or fewer") object
                 | "you both own and control" (~ | object) ("and" (~ | object))*
                 | "an opponent controls" object
                 | "there are" N "or more" count        (cards in your graveyard)
                 | "there are" N "or more card types among cards in your graveyard"
                 | "there are no" counters "on ~" | "~ has no" counters "on it"
                 | ("there are" N "or more" counters "on ~") | ("~ has" N "or more" counters "on it")
                 | N "or more mana was spent to cast that spell"
                 | mana-symbols "was spent to cast" ("it" | "~")
                 | "an opponent has" N "or less life"
                 | "an opponent lost" N "or more life this turn"
                 | "a" type "entered the battlefield under your control this turn"
                 | "X is" N "or more"
                 | ("its" | "~'s") ("offspring" | "squad" | "sneak") "cost was paid"
                 | "~ is attached to" object
                 | ("the" | "that") "creature had power" N "or greater"
                 | "the exiled card is" ("a" | "an") type "card"
                 | "~ doesn't have" keyword | "~ is" colour | "~ is" ("tapped" | "untapped" | "saddled") | "saddled"
                 | a fixed phrase ("you're the monarch", "it's your turn", ...)

  `read/1` gives the term `Doppelgang.Condition.holds?/4` checks (see there),
  or :error.
  """

  alias Doppelgang.Oracle.{Lexer, Object, Quantity, Words}

  @type_atoms Map.values(Words.types())

  # Optional additional costs whose payment a permanent remembers (`Object.paid`).
  @states %{"tapped" => :tapped, "untapped" => :untapped, "saddled" => :saddled}

  @paid_costs %{"offspring" => :offspring, "squad" => :squad, "sneak" => :sneak}

  # Conditions said in one way only, as tokens.
  @fixed [
           {"you're the monarch", :monarch},
           {"it's your turn", :your_turn},
           {"you didn't cast it from your hand", :subject_not_cast_from_hand},
           {"a creature died this turn", :creature_died_this_turn},
           # Void.
           {"a nonland permanent left the battlefield this turn", :nonland_left_this_turn},
           {"a spell was warped this turn", :warped_this_turn},
           {"you attacked this turn", :you_attacked_this_turn},
           {"you descended this turn", :descended_this_turn},
           {"you discarded a card this turn", :discarded_this_turn},
           {"it's the first end step of the turn", :first_end_step},
           {"an opponent lost life this turn", :opponent_lost_life_this_turn},
           {"you've cast a noncreature spell this turn", :cast_noncreature_this_turn},
           {"you've cast a spell this turn", :cast_spell_this_turn},
           {"you haven't cast a spell this turn", {:not, :cast_spell_this_turn}},
           {"you didn't cast a spell this turn", {:not, :cast_spell_this_turn}},
           {"you cast ~ during your main phase", :cast_in_your_main_phase},
           {"another creature entered the battlefield under your control this turn",
            :another_creature_entered_this_turn},
           {"no creatures are on the battlefield", :no_creatures},
           {"you have the most life or are tied for most life", {:most_life, :you}},
           {"you control the creature with the greatest power or tied for the greatest power",
            :greatest_power},
           # 603.10a: of a creature that died, as it last existed.
           {"it had counters on it", :had_counters},
           {"it was a creature", :was_creature},
           {"it wasn't blocking", {:not, :blocking}},
           {"it was attacking", :was_attacking},
           {"you cast it", :cast}
         ]
         |> Enum.map(fn {text, term} -> {Lexer.lex(text), term} end)

  @doc "The condition `text` (or tokens) is, all of it, or :error."
  @spec read(String.t() | [Lexer.token()]) :: {:ok, term()} | :error
  def read(text) when is_binary(text), do: read(Lexer.lex(text))

  def read(tokens) do
    case parse(tokens) do
      {:ok, condition, []} -> {:ok, condition}
      _ -> :error
    end
  end

  @doc "The condition at the start of `tokens`, and the tokens after it."
  @spec parse([Lexer.token()]) :: {:ok, term(), [Lexer.token()]} | :error
  def parse(tokens) do
    with {:ok, first, rest} <- clause(tokens) do
      case rest do
        [{:word, "or"} | more] ->
          case parse(more) do
            {:ok, {:any_of, others}, rest} -> {:ok, {:any_of, [first | others]}, rest}
            {:ok, other, rest} -> {:ok, {:any_of, [first, other]}, rest}
            :error -> {:ok, first, rest}
          end

        _ ->
          {:ok, first, rest}
      end
    end
  end

  ## Clauses

  defp clause(tokens) do
    Enum.find_value(@fixed, fn {prefix, term} ->
      if List.starts_with?(tokens, prefix),
        do: {:ok, term, Enum.drop(tokens, length(prefix))}
    end) || clause_of(tokens)
  end

  # 603.10a: "if the creature had power 4 or greater", the one the ability triggered on, as
  # it last existed.
  defp clause_of([
         {:word, the},
         {:type, :creature},
         {:word, "had"},
         {:word, "power"},
         {:number, n},
         {:word, "or"},
         {:word, "greater"} | rest
       ])
       when the in ["the", "that"] and is_integer(n),
       do: {:ok, {:subject_power_at_least, n}, rest}

  # "If the exiled card is a land card": the card this spell or ability exiled, in exile.
  defp clause_of([
         {:word, "the"},
         {:word, "exiled"},
         {:noun, :card},
         {:word, "is"},
         {:word, a},
         {:type, type},
         {:noun, :card} | rest
       ])
       when a in ["a", "an"],
       do: {:ok, {:exiled_is, type}, rest}

  # "~ doesn't have defender", "~ is blue": the source as it is.
  defp clause_of([:self, {:word, "doesn't"}, {:word, "have"}, {:keyword, k} | rest]),
    do: {:ok, {:not, {:source_has, k}}, rest}

  defp clause_of([:self, {:word, "is"}, {:colour, c} | rest]),
    do: {:ok, {:source_colour, c}, rest}

  defp clause_of([:self, {:word, "is"}, {:word, state} | rest]) when is_map_key(@states, state),
    do: {:ok, {:source_is, @states[state]}, rest}

  # 702.171b: "whenever this creature attacks while saddled": the source is.
  defp clause_of([{:word, "saddled"} | rest]), do: {:ok, {:source_is, :saddled}, rest}

  defp clause_of([{:word, "you"}, {:word, "control"}, {:word, "no"} | rest]) do
    with {:ok, %Object{determiner: nil} = object, rest} <- Object.parse(rest),
         {:ok, requirement} <- Object.requirement(object) do
      {:ok, {:not, {:control, requirement}}, rest}
    else
      _ -> :error
    end
  end

  defp clause_of([
         {:word, "you"},
         {:word, "control"},
         {:number, n},
         {:word, "or"},
         {:word, "more"} | rest
       ])
       when is_integer(n) do
    with {:ok, %Object{determiner: nil, plural: true} = object, rest} <- Object.parse(rest),
         {:ok, requirement} <- Object.requirement(object) do
      condition =
        case requirement do
          {:permanent, [{:types, [:land]}]} -> {:lands_at_least, n}
          :creature -> {:creatures_at_least, n}
          _ -> {:control_at_least, n, requirement}
        end

      {:ok, condition, rest}
    else
      _ -> :error
    end
  end

  # "Unless you control two or fewer other lands": not n + 1 or more.
  defp clause_of([
         {:word, "you"},
         {:word, "control"},
         {:number, n},
         {:word, "or"},
         {:word, "fewer"} | rest
       ])
       when is_integer(n) do
    with {:ok, %Object{determiner: nil, plural: true} = object, rest} <- Object.parse(rest),
         {:ok, requirement} <- Object.requirement(object) do
      {:ok, {:not, {:control_at_least, n + 1, requirement}}, rest}
    else
      _ -> :error
    end
  end

  # "If you both own and control ~ and a creature named Bruna, the Fading Light": a different
  # permanent for each, `:self` being the source.
  defp clause_of([
         {:word, "you"},
         {:word, "both"},
         {:word, "own"},
         {:word, "and"},
         {:word, "control"} | rest
       ]) do
    with {:ok, [_, _ | _] = requirements, rest} <- owned(rest),
         do: {:ok, {:own_and_control, requirements}, rest}
  end

  # "You control a Mountain or a Plains": one of them.
  defp clause_of([{:word, "you"}, {:word, "control"} | rest]) do
    with {:ok, requirements, rest} <- some(rest) do
      case requirements do
        [requirement] -> {:ok, {:control, requirement}, rest}
        _ -> {:ok, {:any_of, Enum.map(requirements, &{:control, &1})}, rest}
      end
    end
  end

  defp clause_of([{:word, "an"}, {:noun, :opponent}, {:word, "controls"} | rest]) do
    with {:ok, [requirement], rest} <- some(rest),
         do: {:ok, {:opponent_controls, requirement}, rest}
  end

  # 207.2c delirium: card types (205.2a) among the cards in your graveyard.
  defp clause_of([
         {:word, "there"},
         {:word, "are"},
         {:number, n},
         {:word, "or"},
         {:word, "more"},
         {:noun, :card},
         {:word, "types"} | rest
       ]) do
    case rest do
      [
        {:word, "among"},
        {:plural, {:noun, :card}},
        {:word, "in"},
        {:word, "your"},
        {:word, "graveyard"} | rest
      ]
      when is_integer(n) ->
        {:ok, {:graveyard_card_types_at_least, n}, rest}

      _ ->
        :error
    end
  end

  defp clause_of([
         {:word, "there"},
         {:word, "are"},
         {:number, n},
         {:word, "or"},
         {:word, "more"} | rest
       ])
       when is_integer(n) do
    case Quantity.count(rest) do
      {:ok, {:graveyard_cards, types}, rest} -> {:ok, {:graveyard_at_least, n, types}, rest}
      {:ok, {:source_counters, kind}, rest} when kind != :any -> counters(kind, n, rest)
      _ -> :error
    end
  end

  defp clause_of([{:word, "there"}, {:word, "are"}, {:word, "no"} | rest]) do
    case Quantity.count(rest) do
      {:ok, {:source_counters, kind}, rest} when kind != :any ->
        {:ok, {:not, {:counters_at_least, kind, 1}}, rest}

      _ ->
        :error
    end
  end

  # "~ has two or more +1/+1 counters on it", "~ has no +1/+1 counters on it", "~ has a
  # -1/-1 counter on it".
  defp clause_of([:self, {:word, "has"} | rest]) do
    {n, rest} =
      case rest do
        [{:word, "no"} | rest] -> {0, rest}
        [{:word, "a"} | rest] -> {1, rest}
        [{:number, n}, {:word, "or"}, {:word, "more"} | rest] when is_integer(n) -> {n, rest}
        _ -> {nil, rest}
      end

    with true <- n != nil,
         [counter, {:word, "on"}, {:word, "it"} | rest] <- rest,
         {:ok, kind} <- counter_kind(counter) do
      if n == 0,
        do: {:ok, {:not, {:counters_at_least, kind, 1}}, rest},
        else: counters(kind, n, rest)
    else
      _ -> :error
    end
  end

  # Opus: the mana spent on the spell that triggered the ability (601.2h).
  defp clause_of([
         {:number, n},
         {:word, "or"},
         {:word, "more"},
         {:word, "mana"},
         {:word, "was"},
         {:word, "spent"},
         {:word, "to"},
         {:word, "cast"},
         {:word, "that"},
         {:noun, :spell} | rest
       ])
       when is_integer(n),
       do: {:ok, {:mana_spent_at_least, n}, rest}

  # 301.5, 303.4: "~ is attached to a creature you control".
  defp clause_of([:self, {:word, "is"}, {:word, "attached"}, {:word, "to"} | rest]) do
    with {:ok, %Object{determiner: :a} = object, rest} <- Object.parse(rest),
         {:ok, requirement} <- Object.requirement(object),
         do: {:ok, {:attached_to, requirement}, rest}
  end

  # 702.175a, 702.157a: "if its offspring cost was paid", an optional additional cost;
  # 702.190a: "if ~'s sneak cost was paid", the alternative cost it was cast for.
  defp clause_of([{:word, "its"} | rest]), do: paid(rest)
  defp clause_of([:self, {:word, "'s"} | rest]), do: paid(rest)

  # "{W}{W} was spent to cast it" (601.2h): that much mana of one colour.
  defp clause_of([{:mana, colour} | _] = tokens) when colour in [:W, :U, :B, :R, :G] do
    {symbols, rest} = Enum.split_while(tokens, &(&1 == {:mana, colour}))

    case rest do
      [{:word, "was"}, {:word, "spent"}, {:word, "to"}, {:word, "cast"}, it | rest]
      when it in [{:word, "it"}, :self] ->
        {:ok, {:mana_spent_of, colour, length(symbols)}, rest}

      _ ->
        :error
    end
  end

  defp clause_of([
         {:word, "an"},
         {:noun, :opponent},
         {:word, "has"},
         {:number, n},
         {:word, "or"},
         {:word, "less"},
         {:word, "life"} | rest
       ])
       when is_integer(n),
       do: {:ok, {:opponent_life_at_most, n}, rest}

  defp clause_of([
         {:word, "an"},
         {:noun, :opponent},
         {:word, "lost"},
         {:number, n},
         {:word, "or"},
         {:word, "more"},
         {:word, "life"},
         {:word, "this"},
         {:word, "turn"} | rest
       ])
       when is_integer(n),
       do: {:ok, {:opponent_lost_life_at_least, n}, rest}

  # "If an artifact entered the battlefield under your control this turn".
  defp clause_of([{:word, a}, {:type, type} | rest])
       when a in ["a", "an"] and type in @type_atoms do
    case rest do
      [
        {:word, "entered"},
        {:word, "the"},
        {:word, "battlefield"},
        {:word, "under"},
        {:word, "your"},
        {:word, "control"},
        {:word, "this"},
        {:word, "turn"} | rest
      ] ->
        {:ok, {:entered_this_turn, type}, rest}

      _ ->
        :error
    end
  end

  # 107.3: the X its spell was cast with ("if X is 5 or more").
  defp clause_of([
         {:number, :x},
         {:word, "is"},
         {:number, n},
         {:word, "or"},
         {:word, "more"} | rest
       ])
       when is_integer(n),
       do: {:ok, {:x_at_least, n}, rest}

  defp clause_of(_tokens), do: :error

  defp paid([{:word, keyword}, {:word, "cost"}, {:word, "was"}, {:word, "paid"} | rest])
       when is_map_key(@paid_costs, keyword),
       do: {:ok, {:paid, @paid_costs[keyword]}, rest}

  defp paid(_tokens), do: :error

  # "A Mountain or a Plains": requirements, each a/an/another.
  defp some(tokens) do
    with {:ok, %Object{determiner: :a} = object, rest} <- Object.parse(tokens),
         {:ok, requirement} <- Object.requirement(object) do
      with [{:word, "or"} | more] <- rest,
           {:ok, others, rest} <- some(more) do
        {:ok, [requirement | others], rest}
      else
        _ -> {:ok, [requirement], rest}
      end
    else
      _ -> :error
    end
  end

  # "~ and a creature named Bruna, the Fading Light".
  defp owned(tokens) do
    with {:ok, requirement, rest} <- owned_one(tokens) do
      case rest do
        [{:word, "and"} | more] ->
          with {:ok, others, rest} <- owned(more), do: {:ok, [requirement | others], rest}

        rest ->
          {:ok, [requirement], rest}
      end
    end
  end

  defp owned_one([:self | rest]), do: {:ok, :self, rest}

  defp owned_one(tokens) do
    with {:ok, %Object{determiner: :a} = object, rest} <- Object.parse(tokens),
         {:ok, requirement} <- Object.requirement(object),
         do: {:ok, requirement, rest},
         else: (_ -> :error)
  end

  defp counters(kind, n, rest), do: {:ok, {:counters_at_least, kind, n}, rest}

  # "~ has two or more counters on it": of any kinds, together.
  defp counter_kind({:word, w}) when w in ["counter", "counters"], do: {:ok, :any}
  defp counter_kind({:plural, {:counter, kind}}), do: {:ok, kind}
  defp counter_kind({:counter, kind}), do: {:ok, kind}
  defp counter_kind(_), do: :error
end
