defmodule Doppelgang.Oracle.Trigger do
  @moduledoc """
  The grammar of a trigger event (603.1), the text between "When",
  "Whenever" or "At" and the comma, over the tokens of
  `Doppelgang.Oracle.Lexer`:

      event   := time | clause ("and when" clause)*
      time    := "the beginning of" ["your" | "each" | "the"] ("upkeep" | "end step")
               | "the beginning of combat on your turn"
      clause  := subject verb ("or" verb)*
               | "one or more" counter "are put on ~"
      subject := "~" ["or" object]   (object being "another ...")
               | "you" | "an opponent" | "a player"
               | ("enchanted" | "equipped") "creature"
               | object                (`Doppelgang.Oracle.Object`)
      verb    := ("enters" | "enter") ["the battlefield"] ["tapped" | "untapped"]
               | "dies" | "attacks" | "blocks" | "becomes blocked" | "becomes tapped"
               | "leaves the battlefield"
               | "is put into a graveyard from the battlefield"
               | "is dealt" ["combat" | "noncombat"] "damage"
               | ("deals" | "deal") ["combat"] "damage" ["to a player" | "to an opponent"]
               | ("draws" | "draw") "a card"
               | ("discards" | "discard" | "cycle or discard") ("a card" | "another card" | "one or more cards")
               | ("cycles" | "cycle") "~"
               | ("casts" | "cast") ("~" | object) ["that targets ~" | "during an opponent's turn"]
               | ("sacrifices" | "sacrifice") object
               | "exploits a creature"

  `read/1` turns the event into the `when:` terms `Doppelgang.Triggers`
  checks, one for each event the ability triggers on ("~ enters or attacks"
  is `[:enters, :attacks]`), or :error for a subject and verb the engine
  can't check together.
  """

  alias Doppelgang.Oracle.{Lexer, Object}

  @doc "The trigger events `text` (or tokens) names, all of it, or :error."
  @spec read(String.t() | [Lexer.token()]) :: {:ok, [term()]} | :error
  def read(text) when is_binary(text), do: read(Lexer.lex(text))

  def read(tokens) do
    case time(tokens) do
      {:ok, event} -> {:ok, [event]}
      :error -> clauses(tokens, [])
    end
  end

  @doc """
  The event of a delayed triggered ability that a resolving spell creates
  for the rest of the turn (603.7c), "whenever [event] this turn": the
  `when:` term the state's delayed abilities are checked by, or :error.
  """
  @spec delayed(String.t() | [Lexer.token()]) :: {:ok, term()} | :error
  def delayed(text) when is_binary(text), do: delayed(Lexer.lex(text))

  def delayed(tokens) do
    with [{:word, "turn"}, {:word, "this"} | reversed] <- Enum.reverse(tokens),
         {:ok, {:object, %Object{determiner: :a} = object}, rest} <-
           subject(Enum.reverse(reversed)),
         {:ok, [:dies], []} <- verbs(rest, []) do
      case Object.requirement(object) do
        {:ok, :creature} ->
          {:ok, :creature_dies}

        {:ok, {:creature, [:nontoken, {:controller, :you}]}} ->
          {:ok, {:creature_you_control_dies, :nontoken}}

        _ ->
          :error
      end
    else
      _ -> :error
    end
  end

  ## Times (503.1, 507.1, 513.1)

  defp time([{:word, "the"}, {:word, "beginning"}, {:word, "of"} | rest]), do: step(rest)
  defp time(_), do: :error

  defp step([{:word, "combat"}, {:word, "on"}, {:word, "your"}, {:word, "turn"}]),
    do: {:ok, :your_beginning_of_combat}

  defp step([{:word, whose} | rest]) when whose in ["your", "each", "the"] do
    case {whose, rest} do
      {"your", [{:word, "upkeep"}]} -> {:ok, :your_upkeep}
      {"your", [{:word, "end"}, {:word, "step"}]} -> {:ok, :your_end_step}
      {"each", [{:word, "upkeep"}]} -> {:ok, :upkeep}
      {_, [{:word, "end"}, {:word, "step"}]} -> {:ok, :end_step}
      _ -> :error
    end
  end

  defp step(_), do: :error

  ## Clauses

  defp clauses(tokens, acc) do
    with {:ok, subject, rest} <- subject(tokens),
         {:ok, verbs, rest} <- verbs(rest, []),
         {:ok, events} <- all_events(subject, verbs) do
      case rest do
        [] -> {:ok, Enum.uniq(acc ++ events)}
        [{:word, "and"}, {:word, "when"} | more] -> clauses(more, acc ++ events)
        _ -> :error
      end
    end
  end

  defp all_events(subject, verbs) do
    Enum.reduce_while(verbs, {:ok, []}, fn verb, {:ok, acc} ->
      case events(subject, verb) do
        {:ok, events} -> {:cont, {:ok, acc ++ events}}
        :error -> {:halt, :error}
      end
    end)
  end

  ## Subjects

  # 122.1: "one or more +1/+1 counters are put on ~".
  defp subject([
         {:number, 1},
         {:word, "or"},
         {:word, "more"},
         {:plural, {:counter, kind}},
         {:word, "are"},
         {:word, "put"},
         {:word, "on"},
         :self | rest
       ]),
       do: {:ok, :self, [{:counters_put, kind} | rest]}

  defp subject([:self, {:word, "or"}, {:word, "another"} | _] = tokens) do
    case Object.parse(tl(tl(tokens))) do
      {:ok, object, rest} -> {:ok, {:self_or, object}, rest}
      :error -> :error
    end
  end

  defp subject([:self | rest]), do: {:ok, :self, rest}
  defp subject([{:word, "you"} | rest]), do: {:ok, :you, rest}
  defp subject([{:word, "an"}, {:noun, :opponent} | rest]), do: {:ok, :opponent, rest}
  defp subject([{:word, "a"}, {:noun, :player} | rest]), do: {:ok, :player, rest}

  defp subject([{:word, attached}, {:type, :creature} | rest])
       when attached in ["enchanted", "equipped"],
       do: {:ok, :attached, rest}

  defp subject(tokens) do
    case Object.parse(tokens) do
      {:ok, object, rest} -> {:ok, {:object, object}, rest}
      :error -> :error
    end
  end

  ## Verbs

  defp verbs(tokens, acc) do
    case verb(tokens) do
      {:ok, verb, [{:word, "or"} | rest]} ->
        case verb(rest) do
          {:ok, _, _} -> verbs(rest, [verb | acc])
          :error -> {:ok, Enum.reverse([verb | acc]), [{:word, "or"} | rest]}
        end

      {:ok, verb, rest} ->
        {:ok, Enum.reverse([verb | acc]), rest}

      :error ->
        :error
    end
  end

  # Set aside by `subject/1`.
  defp verb([{:counters_put, _} = verb | rest]), do: {:ok, verb, rest}

  defp verb([{:word, w} | rest]) when w in ["enters", "enter"] do
    rest =
      case rest do
        [{:word, "the"}, {:word, "battlefield"} | rest] -> rest
        rest -> rest
      end

    case rest do
      [{:word, "untapped"} | rest] -> {:ok, {:enters, :untapped}, rest}
      [{:word, "tapped"} | rest] -> {:ok, {:enters, :tapped}, rest}
      rest -> {:ok, {:enters, nil}, rest}
    end
  end

  defp verb([{:word, w} | rest]) when w in ["dies", "die"], do: {:ok, :dies, rest}
  defp verb([{:word, w} | rest]) when w in ["attacks", "attack"], do: {:ok, :attacks, rest}
  defp verb([{:word, w} | rest]) when w in ["blocks", "block"], do: {:ok, :blocks, rest}

  defp verb([{:word, w}, {:word, state} | rest])
       when w in ["becomes", "become"] and state in ["blocked", "tapped"],
       do: {:ok, if(state == "blocked", do: :becomes_blocked, else: :becomes_tapped), rest}

  defp verb([{:word, w}, {:word, "the"}, {:word, "battlefield"} | rest])
       when w in ["leaves", "leave"],
       do: {:ok, :leaves, rest}

  defp verb([
         {:word, w},
         {:word, "put"},
         {:word, "into"},
         {:word, "a"},
         {:word, "graveyard"},
         {:word, "from"},
         {:word, "the"},
         {:word, "battlefield"} | rest
       ])
       when w in ["is", "are"],
       do: {:ok, :put_into_graveyard, rest}

  defp verb([{:word, w}, {:word, "dealt"} | rest]) when w in ["is", "are"] do
    case damage(rest) do
      {kind, [{:word, "damage"} | rest]} -> {:ok, {:dealt_damage, kind}, rest}
      _ -> :error
    end
  end

  defp verb([{:word, w} | rest]) when w in ["deals", "deal"] do
    case damage(rest) do
      {kind, [{:word, "damage"} | rest]} ->
        case rest do
          [{:word, "to"}, {:word, "a"}, {:noun, :player} | rest] ->
            {:ok, {:deals_damage, kind, :player}, rest}

          [{:word, "to"}, {:word, "an"}, {:noun, :opponent} | rest] ->
            {:ok, {:deals_damage, kind, :opponent}, rest}

          [{:word, "to"} | _] ->
            :error

          rest ->
            {:ok, {:deals_damage, kind, nil}, rest}
        end

      _ ->
        :error
    end
  end

  defp verb([{:word, w}, {:word, "a"}, {:noun, :card} | rest]) when w in ["draws", "draw"],
    do: {:ok, :draws, rest}

  # 702.29a: cycling a card discards it.
  defp verb([{:word, "cycle"}, {:word, "or"}, {:word, "discard"} | rest]),
    do: discarded(rest)

  defp verb([{:word, w} | rest]) when w in ["discards", "discard"], do: discarded(rest)

  defp verb([{:word, w}, :self | rest]) when w in ["cycles", "cycle"],
    do: {:ok, :cycles_self, rest}

  defp verb([{:word, w}, :self | rest]) when w in ["casts", "cast"],
    do: {:ok, {:casts, :self, nil}, rest}

  defp verb([{:word, w} | rest]) when w in ["casts", "cast"] do
    with {:ok, object, rest} <- Object.parse(rest) do
      case rest do
        [{:word, "that"}, {:word, "targets"}, :self | rest] ->
          {:ok, {:casts, object, :targets_self}, rest}

        [{:word, "during"}, {:word, "an"}, {:word, "opponent's"}, {:word, "turn"} | rest] ->
          {:ok, {:casts, object, :opponents_turn}, rest}

        rest ->
          {:ok, {:casts, object, nil}, rest}
      end
    end
  end

  defp verb([{:word, w} | rest]) when w in ["sacrifices", "sacrifice"] do
    with {:ok, object, rest} <- Object.parse(rest), do: {:ok, {:sacrifices, object}, rest}
  end

  defp verb([{:word, "exploits"}, {:word, "a"}, {:type, :creature} | rest]),
    do: {:ok, :exploits, rest}

  defp verb(_), do: :error

  defp damage([{:word, "combat"} | rest]), do: {:combat, rest}
  defp damage([{:word, "noncombat"} | rest]), do: {:noncombat, rest}
  defp damage(rest), do: {:any, rest}

  # A card in hand being discarded is never ~ on the battlefield, so "another card" is any.
  defp discarded([{:word, a}, {:noun, :card} | rest]) when a in ["a", "another"],
    do: {:ok, {:discards, :each}, rest}

  defp discarded([{:number, 1}, {:word, "or"}, {:word, "more"}, {:plural, {:noun, :card}} | rest]),
    do: {:ok, {:discards, :one_or_more}, rest}

  defp discarded(_), do: :error

  ## Events: the terms `Doppelgang.Triggers` checks

  defp events(:self, verb) do
    case verb do
      {:enters, nil} -> {:ok, [:enters]}
      {:enters, :untapped} -> {:ok, [:enters_untapped]}
      :dies -> {:ok, [:dies]}
      :attacks -> {:ok, [:attacks]}
      :blocks -> {:ok, [:blocks]}
      :becomes_blocked -> {:ok, [:becomes_blocked]}
      :leaves -> {:ok, [:leaves]}
      :put_into_graveyard -> {:ok, [:put_into_graveyard]}
      {:dealt_damage, :any} -> {:ok, [:dealt_damage]}
      {:deals_damage, :any, :opponent} -> {:ok, [:damage_to_opponent]}
      {:deals_damage, :combat, :player} -> {:ok, [:combat_damage_to_player]}
      {:counters_put, :p1p1} -> {:ok, [:p1p1_counters_put]}
      :exploits -> {:ok, [:exploits]}
      _ -> :error
    end
  end

  # "Whenever this creature or another creature you control dies": this one's own event
  # and the other's. 603.10a: "this or another creature dies" looks back at both.
  defp events({:self_or, object}, verb) do
    with {:ok, own} <- events(:self, verb),
         {:ok, others} <- events({:object, object}, verb) do
      case own ++ others do
        [:dies, :another_creature_dies] -> {:ok, [:creature_dies]}
        events -> {:ok, events}
      end
    end
  end

  # An Aura's or Equipment's: the creature it's attached to (or was, 603.10a).
  defp events(:attached, verb) do
    case verb do
      :dies -> {:ok, [:enchanted_dies]}
      :attacks -> {:ok, [:equipped_attacks]}
      :becomes_tapped -> {:ok, [:enchanted_becomes_tapped]}
      {:dealt_damage, :any} -> {:ok, [:enchanted_dealt_damage]}
      {:deals_damage, :any, nil} -> {:ok, [:enchanted_deals_damage]}
      _ -> :error
    end
  end

  defp events(:you, verb) do
    case verb do
      :draws -> {:ok, [:you_draw]}
      {:discards, :each} -> {:ok, [:you_discard]}
      # Once for all the cards discarded at once.
      {:discards, :one_or_more} -> {:ok, [:you_discard_one_or_more]}
      :cycles_self -> {:ok, [:cycle]}
      {:casts, :self, nil} -> {:ok, [:cast_self]}
      {:casts, object, timing} -> cast(object, timing)
      {:sacrifices, object} -> sacrifice(object)
      _ -> :error
    end
  end

  defp events(:opponent, verb) do
    case verb do
      # Once for each card drawn (121.2).
      :draws -> {:ok, [:opponent_draws]}
      {:dealt_damage, :noncombat} -> {:ok, [:opponent_dealt_noncombat_damage]}
      _ -> :error
    end
  end

  defp events(:player, _verb), do: :error

  defp events({:object, %Object{determiner: determiner} = object}, verb)
       when determiner in [:a, :one_or_more] do
    case verb do
      {:deals_damage, :combat, :player} -> combat_damage(object)
      _ when determiner == :a -> one(Object.requirement(object), verb)
      _ -> :error
    end
  end

  defp events({:object, _}, _verb), do: :error

  # A permanent matching a requirement: each one that enters, dies or attacks.
  defp one({:ok, requirement}, verb) do
    case {verb, requirement} do
      {{:enters, nil}, {:creature, [:another, {:controller, :you}]}} ->
        {:ok, [:another_creature_enters]}

      {{:enters, nil}, {:creature, [:another, {:controller, :you}, {:max_power, n}]}} ->
        {:ok, [{:another_creature_enters, {:max_power, n}}]}

      {{:enters, nil}, {:permanent, [{:subtype, s}, :another, {:controller, :you}]}} ->
        {:ok, [{:another_creature_enters, {:subtype, s}}]}

      {{:enters, nil}, {:permanent, [{:types, types}, :another, {:controller, :you}]}} ->
        {:ok, [{:another_enters, types}]}

      # Landfall (207.2c): the land's own entering too.
      {{:enters, nil}, {:permanent, [{:types, types}, {:controller, :you}]}} ->
        {:ok, [{:yours_enters, types}]}

      {{:enters, nil}, {:creature, [{:controller, :you}]}} ->
        {:ok, [{:yours_enters, [:creature]}]}

      # A creature dying is the event `:dies` of its own abilities, and of the others'.
      {:dies, :creature} ->
        {:ok, [:creature_dies]}

      {:dies, {:creature, [:another]}} ->
        {:ok, [:another_creature_dies]}

      {:dies, {:creature, [:another, {:controller, :you}]}} ->
        {:ok, [:another_creature_you_control_dies]}

      {:dies, {:creature, [{:controller, :you}]}} ->
        {:ok, [:dies, :another_creature_you_control_dies]}

      {:dies, {:creature, filters}}
      when filters in [[{:controller, :opponent}], [:another, {:controller, :opponent}]] ->
        {:ok, [:opponent_creature_dies]}

      {:attacks, {:creature, [{:controller, :you}, {:max_power, n}]}} ->
        {:ok, [{:your_creature_attacks, {:max_power, n}}]}

      _ ->
        :error
    end
  end

  defp one(:error, _verb), do: :error

  # "Whenever an artifact creature you control deals combat damage to a player": each one
  # that does. "Whenever one or more Ninja or Rogue creatures you control deal combat damage
  # to a player": once for all those that deal it at once (510.2).
  defp combat_damage(%Object{qualifiers: qualifiers} = object) do
    with true <- {:controller, :you} in qualifiers,
         {:ok, requirement} <-
           Object.requirement(%{object | qualifiers: qualifiers -- [{:controller, :you}]}) do
      if object.determiner == :a,
        do: {:ok, [{:yours_deal_combat_damage_to_player, requirement}]},
        else: {:ok, [{:one_or_more_yours_deal_combat_damage_to_player, requirement}]}
    else
      _ -> :error
    end
  end

  # 603.2: as the spell is cast.
  defp cast(%Object{determiner: :a} = object, timing) do
    case {Object.requirement(object), timing} do
      {{:ok, :spell}, nil} ->
        {:ok, [:you_cast_spell]}

      {{:ok, :spell}, :opponents_turn} ->
        {:ok, [:you_cast_spell_opponents_turn]}

      {{:ok, :spell}, :targets_self} ->
        {:ok, [:targeted_by_your_spell]}

      {{:ok, {:spell, [{:not_type, :creature}]}}, nil} ->
        {:ok, [:you_cast_noncreature]}

      {{:ok, {:spell, [{:types, [:instant, :sorcery]}]}}, nil} ->
        {:ok, [:you_cast_instant_or_sorcery]}

      _ ->
        :error
    end
  end

  defp cast(_object, _timing), do: :error

  defp sacrifice(%Object{determiner: :a} = object) do
    case Object.requirement(object) do
      {:ok, {:permanent, []}} ->
        {:ok, [:you_sacrifice]}

      {:ok, {:permanent, [:another]}} ->
        {:ok, [:you_sacrifice_another]}

      {:ok, {:permanent, [{:subtype, s}]}} ->
        {:ok, [{:you_sacrifice, {:subtype, s}}]}

      {:ok, {:permanent, [{:subtype, s}, :another]}} ->
        {:ok, [{:you_sacrifice_another, {:subtype, s}}]}

      _ ->
        :error
    end
  end

  defp sacrifice(_object), do: :error
end
