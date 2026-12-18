defmodule Doppelgang.Oracle.Quantity do
  @moduledoc """
  The grammar of an amount ("2 plus the number of creatures you control",
  "your devotion to black", "~'s power") and of what "for each" counts ("for
  each creature card in your graveyard", "for each +1/+1 counter on ~"), over
  the tokens of `Doppelgang.Oracle.Lexer`, on top of
  `Doppelgang.Oracle.Object`:

      quantity := N "plus" quantity | "twice" quantity
                | "your devotion to" colour
                | ("~'s" | "its") "power" | "that creature's power" | "its toughness"
                | "its mana value" | "the total mana value of those cards" (just milled)
                | "the mana value of the exiled card" | "that card's mana value"
                | "the number of" count
      each     := "for each" count
      count    := [counter] counter(s) "on ~"
                | "opponents you attacked this turn" | "opponent(s) who lost life this turn"
                | ("color" | "colors") "of mana spent to cast" ("it" | "~")
                | "time its squad cost was paid"
                | object "you attacked with this turn"
                | object ("in your graveyard" | "in your hand" | "in all graveyards"
                         | "on the battlefield")
                | object                    (permanents: "artifacts you control")

  Amounts are the terms `Doppelgang.Card` documents and
  `Doppelgang.Resolution` works out as an effect resolves:

    * `{:plus, n, q}`, `{:times, n, q}`, `{:devotion, colour}`,
      `:source_power`, `:source_mana_value`, `:sacrificed_power` (the creature sacrificed for "you
      may sacrifice ... If you do")
    * `{:source_counters, kind | :any}`: counters on the ability's source
    * `{:if, {:happened, ...}, 1}`: opponents you attacked (with two
      players, one if you attacked), or opponents who lost life this turn
    * `{:graveyard_cards, types | :any}`, `{:hand_cards, :any}`: cards of
      those types in that zone of yours; `{:all_graveyard_cards, types}` in
      every player's graveyard
    * `{:count, requirement}`: permanents on the battlefield that meet a
      `Doppelgang.Target` requirement
    * `:attacked_with`: creatures you attacked with this turn
    * `{:times_paid, kind}`: times the source's optional additional cost
      `kind` was paid as it was cast (`Doppelgang.Object`'s `paid`)
    * `:milled_mana_value`: the total mana value of the cards just milled
    * `{:colours_spent, :it}`: the colours of mana spent to cast the object
      "it" is (the permanent itself, or the spell an ability is about)

  Which of them a rule can use is the reader's to say: a cost reduction,
  a static ability's "for each" and a resolving effect count different
  things.
  """

  alias Doppelgang.Oracle.{Lexer, Object, Trigger, Words}

  # Optional additional costs that may be paid any number of times (`Object.paid`).
  @paid_costs %{"squad" => :squad}

  @type_atoms Map.values(Words.types())

  # 110.4b: a permanent card (the engine has no battles).
  @permanent_types [:artifact, :creature, :enchantment, :land, :planeswalker]

  @doc "The amount at the start of `tokens`, and the tokens after it."
  @spec parse([Lexer.token()]) :: {:ok, term(), [Lexer.token()]} | :error
  def parse([{:number, n}, {:word, "plus"} | rest]) when is_integer(n) do
    with {:ok, q, rest} <- parse(rest), do: {:ok, {:plus, n, q}, rest}
  end

  def parse([{:word, "twice"} | rest]) do
    with {:ok, q, rest} <- parse(rest), do: {:ok, {:times, 2, q}, rest}
  end

  # "The total mana value of those cards": the cards just milled.
  def parse([
        {:word, "the"},
        {:word, "total"},
        {:word, "mana"},
        {:word, "value"},
        {:word, "of"},
        {:word, "those"},
        {:plural, {:noun, :card}} | rest
      ]),
      do: {:ok, :milled_mana_value, rest}

  # 700.5: devotion, the coloured symbols in the mana costs of permanents you control.
  def parse([{:word, "your"}, {:word, "devotion"}, {:word, "to"}, {:colour, c} | rest]),
    do: {:ok, {:devotion, c}, rest}

  def parse([:self, {:word, "'s"}, {:word, "power"} | rest]), do: {:ok, :source_power, rest}
  def parse([{:word, "its"}, {:word, "power"} | rest]), do: {:ok, :source_power, rest}

  def parse([{:word, "its"}, {:word, "mana"}, {:word, "value"} | rest]),
    do: {:ok, :source_mana_value, rest}

  # "Its toughness": of the object last mentioned (`{:toughness, :it}`), as it last
  # existed if it has left (608.2h).
  def parse([{:word, "its"}, {:word, "toughness"} | rest]), do: {:ok, {:toughness, :it}, rest}

  def parse([{:word, "that"}, {:word, "creature's"}, {:word, "power"} | rest]),
    do: {:ok, :sacrificed_power, rest}

  def parse([{:word, "the"}, {:word, "number"}, {:word, "of"} | rest]), do: count(rest)

  # "Equal to the difference": the one an object phrase compared ("with power greater than
  # that creature's base power"), for each object.
  def parse([{:word, "the"}, {:word, "difference"} | rest]), do: {:ok, :difference, rest}

  # 607.2a: "the mana value of the exiled card", the card the source's ability exiled.
  def parse([
        {:word, "the"},
        {:word, "mana"},
        {:word, "value"},
        {:word, "of"},
        {:word, "the"},
        {:word, "exiled"},
        {:noun, :card} | rest
      ]),
      do: {:ok, :exiled_mana_value, rest}

  def parse([{:word, "that"}, {:word, "card's"}, {:word, "mana"}, {:word, "value"} | rest]),
    do: {:ok, {:mana_value, :that_card}, rest}

  def parse(_tokens), do: :error

  @doc "The amount `text` (or tokens) is, all of it, or :error."
  @spec read(String.t() | [Lexer.token()]) :: {:ok, term()} | :error
  def read(text) when is_binary(text), do: read(Lexer.lex(text))

  def read(tokens) do
    case parse(tokens) do
      {:ok, q, []} -> {:ok, q}
      _ -> :error
    end
  end

  @doc """
  What "for each ..." counts, all of `text` (or tokens), with or without the
  words "for each": `{:ok, count}` or :error.
  """
  @spec each(String.t() | [Lexer.token()]) :: {:ok, term()} | :error
  def each(text) when is_binary(text), do: each(Lexer.lex(text))
  def each([{:word, "for"}, {:word, "each"} | rest]), do: each(rest)

  def each(tokens) do
    case count(tokens) do
      {:ok, q, []} -> {:ok, q}
      _ -> :error
    end
  end

  ## Counts

  @doc """
  What's counted at the start of `tokens` (after "the number of" or "for
  each"), and the tokens after it.
  """
  @spec count([Lexer.token()]) :: {:ok, term(), [Lexer.token()]} | :error
  def count(tokens)

  # 702.157a: "for each time its squad cost was paid".
  def count([
        {:word, "time"},
        {:word, "its"},
        {:word, keyword},
        {:word, "cost"},
        {:word, "was"},
        {:word, "paid"} | rest
      ])
      when is_map_key(@paid_costs, keyword),
      do: {:ok, {:times_paid, @paid_costs[keyword]}, rest}

  # Converge (207.2c): "colors of mana spent to cast it", of the spell or permanent "it" is.
  def count([
        {:word, color},
        {:word, "of"},
        {:word, "mana"},
        {:word, "spent"},
        {:word, "to"},
        {:word, "cast"},
        it | rest
      ])
      when color in ["color", "colors"] and it in [{:word, "it"}, :self],
      do: {:ok, {:colours_spent, :it}, rest}

  # "+1/+1 counters on ~", "a counter on ~".
  def count([{:plural, {:counter, kind}} | rest]), do: on_self({:source_counters, kind}, rest)
  def count([{:counter, kind} | rest]), do: on_self({:source_counters, kind}, rest)

  def count([{:word, counter} | rest]) when counter in ["counter", "counters"],
    do: on_self({:source_counters, :any}, rest)

  # With two players, the opponent if you attacked this turn.
  def count([
        {:plural, {:noun, :opponent}},
        {:word, "you"},
        {:word, "attacked"},
        {:word, "this"},
        {:word, "turn"} | rest
      ]),
      do: {:ok, {:if, happened("you attacked"), 1}, rest}

  # With two players, the opponent if they lost life this turn.
  def count([
        opponent,
        {:word, "who"},
        {:word, "lost"},
        {:word, "life"},
        {:word, "this"},
        {:word, "turn"} | rest
      ])
      when opponent in [{:noun, :opponent}, {:plural, {:noun, :opponent}}],
      do: {:ok, {:if, happened("an opponent lost life"), 1}, rest}

  def count(tokens) do
    with {:ok, %Object{determiner: nil} = object, rest} <- Object.parse(tokens) do
      object = %{object | nouns: drop_spacecraft(object.nouns)}
      counted(object, rest)
    else
      _ -> :error
    end
  end

  defp all_graveyards(object, rest) do
    with true <- object.adjectives == [] and object.qualifiers == [] and not object.other,
         {:ok, types} <- card_types(object.nouns),
         do: {:ok, {:all_graveyard_cards, types}, rest},
         else: (_ -> :error)
  end

  defp on_self(q, [{:word, "on"}, :self | rest]), do: {:ok, q, rest}
  defp on_self(_q, _rest), do: :error

  # There are no Spacecraft yet: "creatures and/or Spacecraft you control" counts creatures.
  defp drop_spacecraft([first | rest]),
    do: [first | Enum.reject(rest, &(&1 == [{:subtype, :spacecraft}]))]

  # "Creature cards in all graveyards".
  defp counted(object, [{:word, "in"}, {:word, "all"}, {:word, "graveyards"} | rest]),
    do: all_graveyards(object, rest)

  defp counted(object, [{:word, "in"}, {:word, "your"}, {:word, zone} | rest])
       when zone in ["graveyard", "hand"] do
    with true <- object.adjectives == [] and object.qualifiers == [] and not object.other,
         {:ok, types} <- card_types(object.nouns) do
      cond do
        zone == "graveyard" -> {:ok, {:graveyard_cards, types}, rest}
        types == :any -> {:ok, {:hand_cards, :any}, rest}
        true -> :error
      end
    else
      _ -> :error
    end
  end

  defp counted(
         object,
         [
           {:word, "you"},
           {:word, "attacked"},
           {:word, "with"},
           {:word, "this"},
           {:word, "turn"}
           | rest
         ]
       ) do
    if object.nouns == [[{:type, :creature}]] and object.adjectives == [] and
         object.qualifiers == [] and not object.other,
       do: {:ok, :attacked_with, rest},
       else: :error
  end

  defp counted(object, [{:word, "on"}, {:word, "the"}, {:word, "battlefield"} | rest]),
    do: permanents(object, rest)

  defp counted(object, rest), do: permanents(object, rest)

  defp permanents(object, rest) do
    case Object.requirement(object) do
      {:ok, :creature} ->
        {:ok, {:count, {:creature, []}}, rest}

      {:ok, {kind, _} = requirement} when kind in [:creature, :permanent] ->
        {:ok, {:count, requirement}, rest}

      _ ->
        :error
    end
  end

  # "Cards", "creature cards", "instant and sorcery cards", "artifact and/or creature
  # cards", "permanent cards": `:any`, or the card types.
  defp card_types(nouns) do
    {init, [last]} = Enum.split(nouns, -1)

    last_types =
      case last do
        [{:noun, :card}] -> {:ok, :any}
        [{:type, t}, {:noun, :card}] when t in @type_atoms -> {:ok, [t]}
        [{:noun, :permanent}, {:noun, :card}] -> {:ok, @permanent_types}
        _ -> :error
      end

    case {init, last_types} do
      {[], result} ->
        result

      {_, {:ok, :any}} ->
        :error

      {_, {:ok, types}} ->
        init
        |> Enum.reduce_while({:ok, []}, fn
          [{:type, t}], {:ok, ts} when t in @type_atoms -> {:cont, {:ok, ts ++ [t]}}
          _, _ -> {:halt, :error}
        end)
        |> case do
          {:ok, ts} -> {:ok, ts ++ types}
          :error -> :error
        end

      {_, :error} ->
        :error
    end
  end

  # An event that happened this turn (`Doppelgang.Oracle.Conditions`).
  defp happened(text) do
    {:ok, events, false, n} = Trigger.happened(text)
    {:happened, events, n}
  end
end
