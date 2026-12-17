defmodule Doppelgang.Oracle.Trigger do
  @moduledoc """
  The grammar of a trigger event (603.1), the text between "When",
  "Whenever" or "At" and the comma, over the tokens of
  `Doppelgang.Oracle.Lexer`:

      event   := time | clause (("and when" | "and whenever") clause)*
      time    := "the beginning of" ["your" | "each" | "the"] ("upkeep" | "end step")
               | "the beginning of combat on your turn" | "the beginning of each combat"
               | "the beginning of each player's draw step"
      clause  := subject verb ("or" verb)*
               | "one or more" counter "are put on ~"
      subject := "~" ["or" object]   (object being "another ...")
               | "it"                  (after "and when": ~ again)
               | "~ or" ("enchanted" | "equipped") "creature"
               | "you" | "an opponent" | "another player" | "a player"
               | "the Ring tempts you"   (701.54, event `:tempted`)
               | ("enchanted" | "equipped") "creature"
               | object                (`Doppelgang.Oracle.Object`)
      verb    := ("enters" | "enter") ["the battlefield"] ["tapped" | "untapped"]
               | "dies" | "attacks" ["with" object
                             | "the player with the most life or tied for most life"]
               | "trains" | "attacks for the" ordinal "time each turn"
               | "attack with" object    (after "you": "one or more ... creatures")
               | "blocks" | "becomes blocked" ["by" object] | "becomes tapped"
               | "becomes the target of a spell"
               | "leaves the battlefield"
               | "is put into a graveyard from the battlefield"
               | "is exiled from the battlefield"
               | "is dealt" ["combat" | "noncombat"] "damage"
               | ("deals" | "deal") ["combat"] "damage" ["to a player" ["or planeswalker"]
                                                      | "to an opponent"]
               | ("draws" | "draw") "a card"
               | ("draws" | "draw") ("their" | "your") ordinal "card each turn"
               | ("discards" | "discard" | "cycle or discard") ("a card" | "another card" | "one or more cards")
               | ("cycles" | "cycle") "~"
               | ("casts" | "cast") ("~" | object) ["that targets ~" | "during an opponent's turn"
                                                   | "from anywhere other than" ("their" | "your") "hand"]
               | ("sacrifices" | "sacrifice") object
               | "exploits a creature"
               | ("puts" | "put") ("a" | "one or more") [counter-kind] ("counter" | "counters")
                 "on" object

  `read/1` turns the event into the `when:` terms `Doppelgang.Triggers`
  checks, one for each event the ability triggers on, or :error. A time is
  an atom (`:your_upkeep`, `:end_step`, ...); anything else happening is
  `{event, subject, opts}`:

    * `event`: `:enters`, `:dies`, `:attacks`, `:trains`, `:blocks`, `:becomes_blocked`,
      `:blocked_by` (opts `blocker:`, its blocker's requirement), `:tempted`,
      `:becomes_tapped`, `:becomes_target`, `:leaves`, `:put_into_graveyard`, `:exiled`,
      `:dealt_damage`,
      `:deals_damage`, `:counters_put`, `:exploits`, `:sacrifice`, `:cast`,
      `:cycle`, `:draw` or `:discard`
    * `subject`, what it happens to: `:self` (the ability's source),
      `:attached` (the creature it enchants or equips), a player (`:you`,
      `:opponent`, `:player`), or a `Doppelgang.Target` requirement checked
      from the ability's controller's point of view (`:another` being not
      its source): `{:creature, [{:controller, :you}]}` for "a creature you
      control", `{:spell, filters}` for a spell cast
    * `opts`: `batch: true` for "one or more" (603.2c: once for all at
      once), `damage: :combat | :noncombat`, `to: :player | :opponent` (the
      damage's recipient), `untapped: true`, `counter: kind`,
      `turn: :opponents`, `targets: :self` ("a spell that targets ~"),
      `with: requirement` ("attacks with another creature with greater
      power": 702.149a, another attacker meeting it), `nth: n` (the player's nth card
      drawn this turn, or the nth time it attacks this turn), `by`: what it
      became the target of (`:spell`), or who put the counters (`:you`,
      122.6a), `while: condition` (holding as it happens)

  "~ enters or attacks" is `[{:enters, :self, %{}}, {:attacks, :self, %{}}]`.
  """

  alias Doppelgang.Oracle.{Lexer, Object}

  @ordinals %{"first" => 1, "second" => 2, "third" => 3}

  # "Whenever ~ attacks the player with the most life ...": a condition on the game as it
  # attacks (`while:`, `Doppelgang.Condition`), not checked again as it resolves.
  @attacks_while [
                   {"the player with the most life or tied for most life",
                    {:most_life, :opponent}}
                 ]
                 |> Enum.map(fn {text, condition} -> {Lexer.lex(text), condition} end)

  @object_verbs [:dies, :attacks, :blocks, :becomes_blocked, :becomes_tapped, :leaves] ++
                  [:put_into_graveyard, :trains, :exiled]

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
         {:ok, [event]} <- clauses(Enum.reverse(reversed), []) do
      {:ok, event}
    else
      _ -> :error
    end
  end

  ## Times (503.1, 507.1, 513.1)

  defp time([{:word, "the"}, {:word, "beginning"}, {:word, "of"} | rest]), do: step(rest)
  defp time(_), do: :error

  defp step([{:word, "combat"}, {:word, "on"}, {:word, "your"}, {:word, "turn"}]),
    do: {:ok, :your_beginning_of_combat}

  # "At the beginning of each player's draw step": that player is the active player.
  defp step([{:word, "each"}, {:word, "player's"}, {:word, "draw"}, {:word, "step"}]),
    do: {:ok, :draw_step}

  defp step([{:word, whose} | rest]) when whose in ["your", "each", "the"] do
    case {whose, rest} do
      {"your", [{:word, "upkeep"}]} -> {:ok, :your_upkeep}
      {"your", [{:word, "end"}, {:word, "step"}]} -> {:ok, :your_end_step}
      {"each", [{:word, "upkeep"}]} -> {:ok, :upkeep}
      {"each", [{:word, "combat"}]} -> {:ok, :beginning_of_combat}
      {_, [{:word, "end"}, {:word, "step"}]} -> {:ok, :end_step}
      _ -> :error
    end
  end

  defp step(_), do: :error

  ## Clauses

  defp clauses(tokens, acc, previous \\ nil) do
    with {:ok, subject, rest} <- subject(tokens, previous),
         {:ok, verbs, rest} <- verbs(rest, []),
         {:ok, events} <- all_events(subject, verbs) do
      case rest do
        [] ->
          {:ok, Enum.uniq(acc ++ events)}

        [{:word, "and"}, {:word, w} | more] when w in ["when", "whenever"] ->
          clauses(more, acc ++ events, subject)

        [:comma, {:word, "or"} | more] ->
          clauses(more, acc ++ events, subject)

        _ ->
          :error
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

  # "When ~ enters and whenever it deals combat damage": "it" is the clause before's subject.
  defp subject([{:word, "it"} | rest], :self), do: {:ok, :self, rest}
  defp subject(tokens, _previous), do: subject(tokens)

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

  # "Whenever this Equipment or equipped creature deals combat damage".
  defp subject([:self, {:word, "or"}, {:word, attached}, {:type, :creature} | rest])
       when attached in ["enchanted", "equipped"],
       do: {:ok, :self_or_attached, rest}

  # 701.54: "the Ring tempts you".
  defp subject([{:word, "the"}, {:word, "ring"}, {:word, "tempts"}, {:word, "you"} | rest]),
    do: {:ok, :you, [:tempted | rest]}

  defp subject([:self | rest]), do: {:ok, :self, rest}
  defp subject([{:word, "you"} | rest]), do: {:ok, :you, rest}
  defp subject([{:word, "an"}, {:noun, :opponent} | rest]), do: {:ok, :opponent, rest}
  defp subject([{:word, "a"}, {:noun, :player} | rest]), do: {:ok, :player, rest}
  # With two players, "another player" is the opponent.
  defp subject([{:word, "another"}, {:noun, :player} | rest]), do: {:ok, :opponent, rest}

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
  defp verb([:tempted | rest]), do: {:ok, :tempted, rest}

  # A card (not a permanent) put into a graveyard, "from anywhere" (400.3, 700.4: from the
  # battlefield it also dies), or "from anywhere other than the battlefield".
  defp verb([
         {:word, w},
         {:word, "put"},
         {:word, "into"},
         {:word, whose},
         {:word, "graveyard"},
         {:word, "from"},
         {:word, "anywhere"} | rest
       ])
       when w in ["is", "are"] and whose in ["a", "your"] do
    whose = if whose == "your", do: :you, else: :any

    case rest do
      [{:word, "other"}, {:word, "than"}, {:word, "the"}, {:word, "battlefield"} | rest] ->
        {:ok, {:to_graveyard, %{whose: whose, not_from: :battlefield}}, rest}

      rest ->
        {:ok, {:to_graveyard, %{whose: whose}}, rest}
    end
  end

  defp verb([{:word, w}, {:word, "your"}, {:word, "graveyard"} | rest])
       when w in ["leaves", "leave"],
       do: {:ok, {:leaves_graveyard, %{whose: :you}}, rest}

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

  # 508.1: "~ attacks with another creature with greater power" (it and that one attack);
  # after "you", "you attack with one or more non-Gnome creatures".
  defp verb([{:word, w}, {:word, "with"} | rest]) when w in ["attacks", "attack"] do
    with {:ok, object, rest} <- Object.parse(rest), do: {:ok, {:attacks_with, object}, rest}
  end

  # "Whenever this creature attacks for the first time each turn" (with additional combat
  # phases, it may attack again).
  defp verb([
         {:word, "attacks"},
         {:word, "for"},
         {:word, "the"},
         {:word, ordinal},
         {:word, "time"},
         {:word, "each"},
         {:word, "turn"} | rest
       ])
       when is_map_key(@ordinals, ordinal),
       do: {:ok, {:attacks, %{nth: @ordinals[ordinal]}}, rest}

  defp verb([{:word, w} | rest]) when w in ["attacks", "attack"] do
    case Enum.find(@attacks_while, fn {tokens, _} -> List.starts_with?(rest, tokens) end) do
      {tokens, condition} ->
        {:ok, {:attacks, %{while: condition}}, Enum.drop(rest, length(tokens))}

      nil ->
        {:ok, :attacks, rest}
    end
  end

  # 702.149d: "whenever this creature trains", as its training ability puts a counter on it.
  defp verb([{:word, "trains"} | rest]), do: {:ok, :trains, rest}

  defp verb([{:word, w} | rest]) when w in ["blocks", "block"], do: {:ok, :blocks, rest}

  # 115.1: "becomes the target of a spell".
  defp verb([{:word, "becomes"}, {:word, "the"}, {:word, "target"}, {:word, "of"} | rest]) do
    case rest do
      [{:word, "a"}, {:noun, :spell} | rest] -> {:ok, {:becomes_target, :spell}, rest}
      _ -> :error
    end
  end

  # 509.3d: "becomes blocked by a creature", once for each creature blocking it.
  defp verb([{:word, w}, {:word, "blocked"}, {:word, "by"} | rest])
       when w in ["becomes", "become"] do
    case Object.parse(rest) do
      {:ok, %Object{determiner: :a} = object, rest} -> {:ok, {:blocked_by, object}, rest}
      _ -> :error
    end
  end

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

  defp verb([
         {:word, w},
         {:word, "exiled"},
         {:word, "from"},
         {:word, "the"},
         {:word, "battlefield"} | rest
       ])
       when w in ["is", "are"],
       do: {:ok, :exiled, rest}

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
          # No planeswalkers in the engine: "to a player or planeswalker" is to a player.
          [
            {:word, "to"},
            {:word, "a"},
            {:noun, :player},
            {:word, "or"},
            {:type, :planeswalker} | rest
          ] ->
            {:ok, {:deals_damage, kind, :player}, rest}

          [{:word, "to"}, {:word, "a"}, {:noun, :player} | rest] ->
            {:ok, {:deals_damage, kind, :player}, rest}

          [{:word, "to"}, {:word, "an"}, {:noun, :opponent} | rest] ->
            {:ok, {:deals_damage, kind, :opponent}, rest}

          # "To you or a permanent you control" (`{:any_of, [:you, {:permanent, :you}]}`).
          [{:word, "to"} | rest] ->
            case recipients(rest, []) do
              {:ok, to, rest} -> {:ok, {:deals_damage, kind, to}, rest}
              :error -> :error
            end

          rest ->
            {:ok, {:deals_damage, kind, nil}, rest}
        end

      _ ->
        :error
    end
  end

  defp verb([{:word, w}, {:word, "a"}, {:noun, :card} | rest]) when w in ["draws", "draw"],
    do: {:ok, :draws, rest}

  # "Whenever an opponent draws their second card each turn" (the second card drawn).
  defp verb([
         {:word, w},
         {:word, whose},
         {:word, ordinal},
         {:noun, :card},
         {:word, "each"},
         {:word, "turn"} | rest
       ])
       when w in ["draws", "draw"] and whose in ["their", "your"] and
              is_map_key(@ordinals, ordinal),
       do: {:ok, {:draws, @ordinals[ordinal]}, rest}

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

        # 601.2a: from the zone it was in.
        [
          {:word, "from"},
          {:word, "anywhere"},
          {:word, "other"},
          {:word, "than"},
          {:word, w},
          {:word, "hand"} | rest
        ]
        when w in ["their", "your"] ->
          {:ok, {:casts, object, :not_from_hand}, rest}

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

  # 122.6: "you put a counter on a creature you control", "one or more +1/+1 counters".
  defp verb([{:word, w} | rest]) when w in ["puts", "put"] do
    {batch, rest} =
      case rest do
        [{:word, a} | rest] when a in ["a", "an"] -> {false, rest}
        [{:number, 1}, {:word, "or"}, {:word, "more"} | rest] -> {true, rest}
        _ -> {nil, rest}
      end

    kind =
      case rest do
        [{:word, c}, {:word, "on"} | rest] when c in ["counter", "counters"] -> {nil, rest}
        [{:counter, kind}, {:word, "on"} | rest] when not batch -> {kind, rest}
        [{:plural, {:counter, kind}}, {:word, "on"} | rest] when batch -> {kind, rest}
        _ -> :error
      end

    with false <- batch == nil,
         {kind, rest} <- kind,
         {:ok, object, rest} <- Object.parse(rest) do
      {:ok, {:puts_counters, kind, object, batch}, rest}
    else
      _ -> :error
    end
  end

  defp verb(_), do: :error

  defp recipients(tokens, acc) do
    {one, rest} =
      case tokens do
        [{:word, "you"} | rest] ->
          {:you, rest}

        [{:word, "a"}, {:noun, :permanent}, {:word, "you"}, {:word, "control"} | rest] ->
          {{:permanent, :you}, rest}

        _ ->
          {nil, tokens}
      end

    case {one, rest} do
      {nil, _} -> :error
      {one, [{:word, "or"} | more]} -> recipients(more, [one | acc])
      {one, rest} when acc == [] -> {:ok, one, rest}
      {one, rest} -> {:ok, {:any_of, Enum.reverse([one | acc])}, rest}
    end
  end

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

  # What happens to the object, and how.
  defp object_event(verb) do
    case verb do
      {:enters, nil} -> {:ok, :enters, %{}}
      {:enters, :untapped} -> {:ok, :enters, %{untapped: true}}
      {:enters, :tapped} -> :error
      {:counters_put, kind} -> {:ok, :counters_put, %{counter: kind}}
      {:attacks_with, object} -> attacks_with(object)
      {:blocked_by, object} -> blocked_by(object)
      {:becomes_target, by} -> {:ok, :becomes_target, %{by: by}}
      {:attacks, how} -> {:ok, :attacks, how}
      {:dealt_damage, kind} -> {:ok, :dealt_damage, damage(kind, %{})}
      {:deals_damage, kind, nil} -> {:ok, :deals_damage, damage(kind, %{})}
      {:deals_damage, kind, to} -> {:ok, :deals_damage, damage(kind, %{to: to})}
      verb when is_atom(verb) and verb in @object_verbs -> {:ok, verb, %{}}
      _ -> :error
    end
  end

  # 508.1: "attacks with another creature with greater power": another creature that
  # attacks at the same time.
  defp attacks_with(object) do
    case Object.requirement(object) do
      {:ok, requirement} -> {:ok, :attacks, %{with: requirement}}
      :error -> :error
    end
  end

  # 509.3d: the creature blocking it meets the requirement ("that creature" in the effect).
  defp blocked_by(object) do
    case Object.requirement(object) do
      {:ok, requirement} -> {:ok, :blocked_by, %{blocker: requirement}}
      :error -> :error
    end
  end

  defp damage(:any, opts), do: opts
  defp damage(kind, opts), do: Map.put(opts, :damage, kind)

  defp events(:self, :exploits), do: {:ok, [{:exploits, :self, %{}}]}

  # "One or more permanent cards are put into your graveyard from anywhere", "a creature
  # card leaves your graveyard": cards of those types (`{:cards, types}`).
  defp events({:object, %Object{nouns: nouns} = object}, {kind, opts})
       when kind in [:to_graveyard, :leaves_graveyard] do
    types =
      for group <- nouns do
        case group do
          [{:type, t}, {:noun, :card}] -> t
          [{:noun, :permanent}, {:noun, :card}] -> :permanent
          [{:type, t}] -> t
          _ -> :error
        end
      end

    cond do
      :error in types or object.adjectives != [] or object.qualifiers != [] ->
        :error

      object.determiner == :one_or_more ->
        {:ok, [{kind, {:cards, types}, Map.put(opts, :batch, true)}]}

      object.determiner == :a ->
        {:ok, [{kind, {:cards, types}, opts}]}

      true ->
        :error
    end
  end

  defp events(:self, verb) do
    with {:ok, event, opts} <- object_event(verb), do: {:ok, [{event, :self, opts}]}
  end

  # "Whenever this creature or another creature you control dies": this one's own event and
  # the other's (603.10a: both look back in time).
  defp events({:self_or, object}, verb) do
    with {:ok, own} <- events(:self, verb),
         {:ok, others} <- events({:object, %{object | determiner: :a, other: true}}, verb),
         do: {:ok, own ++ others}
  end

  defp events(:self_or_attached, verb) do
    with {:ok, own} <- events(:self, verb),
         {:ok, attached} <- events(:attached, verb),
         do: {:ok, own ++ attached}
  end

  # An Aura's or Equipment's: the creature it's attached to (or was, 603.10a).
  defp events(:attached, verb) do
    with {:ok, event, opts} <- object_event(verb), do: {:ok, [{event, :attached, opts}]}
  end

  # 506.4, "whenever you attack": whenever one or more creatures you control attack.
  defp events(:you, :attacks),
    do: {:ok, [{:attacks, {:creature, [{:controller, :you}]}, %{batch: true}}]}

  defp events(:you, {:attacks_with, %Object{determiner: :one_or_more} = object}) do
    with {:ok, requirement} <- Object.requirement(object),
         true <- permanent?(requirement),
         {:ok, [event]} <- controlled(:attacks, requirement, :you, %{batch: true}) do
      {:ok, [event]}
    else
      _ -> :error
    end
  end

  defp events(:you, :tempted), do: {:ok, [{:tempted, :you, %{}}]}
  defp events(:you, :cycles_self), do: {:ok, [{:cycle, :self, %{}}]}
  defp events(:you, {:casts, :self, nil}), do: {:ok, [{:cast, :self, %{}}]}

  # 701.21a: a player sacrifices only permanents they control.
  defp events(:you, {:sacrifices, %Object{determiner: :a} = object}) do
    with {:ok, requirement} <- Object.requirement(object),
         true <- permanent?(requirement) do
      controlled(:sacrifice, requirement, :you, %{})
    else
      _ -> :error
    end
  end

  defp events(player, verb) when player in [:you, :opponent, :player] do
    case verb do
      # Once for each card drawn (121.2) or discarded.
      :draws -> {:ok, [{:draw, player, %{}}]}
      {:draws, nth} -> {:ok, [{:draw, player, %{nth: nth}}]}
      {:discards, :each} -> {:ok, [{:discard, player, %{}}]}
      # 603.2c: once for all the cards discarded at once.
      {:discards, :one_or_more} -> {:ok, [{:discard, player, %{batch: true}}]}
      {:dealt_damage, kind} -> {:ok, [{:dealt_damage, player, damage(kind, %{})}]}
      {:casts, %Object{determiner: :a} = object, timing} -> cast(player, object, timing)
      {:puts_counters, kind, object, batch} -> counters_put(player, kind, object, batch)
      _ -> :error
    end
  end

  # "Whenever a source you control deals noncombat damage to an opponent" (609.7).
  defp events(
         {:object, %Object{determiner: :a, nouns: [[{:noun, :source}]]} = object},
         {:deals_damage, _, _} = verb
       ) do
    with {:ok, {:source, _} = requirement} <- Object.requirement(object),
         {:ok, event, opts} <- object_event(verb) do
      {:ok, [{event, requirement, opts}]}
    else
      _ -> :error
    end
  end

  # "Whenever a creature you control attacks": each one that does. "Whenever one or more
  # creatures you control deal combat damage to a player": once for all those that deal it
  # at once (603.2c).
  defp events({:object, %Object{determiner: determiner} = object}, verb)
       when determiner in [:a, :one_or_more] do
    batch = if determiner == :one_or_more, do: %{batch: true}, else: %{}

    with {:ok, event, opts} <- object_event(verb),
         {:ok, requirement} <- Object.requirement(object),
         true <- permanent?(requirement) do
      {:ok, [{event, requirement, Map.merge(opts, batch)}]}
    else
      _ -> :error
    end
  end

  defp events(_subject, _verb), do: :error

  defp counters_put(player, kind, %Object{determiner: :a} = object, batch) do
    with {:ok, requirement} <- Object.requirement(object),
         true <- permanent?(requirement) do
      opts = %{by: player, counter: kind, batch: batch}
      {:ok, [{:counters_put, requirement, Map.reject(opts, fn {_, v} -> v in [nil, false] end)}]}
    else
      _ -> :error
    end
  end

  defp counters_put(_player, _kind, _object, _batch), do: :error

  defp permanent?(:creature), do: true
  defp permanent?({kind, filters}) when kind in [:creature, :permanent], do: is_list(filters)
  defp permanent?(_), do: false

  # 603.2: as the spell is cast, by `player`.
  defp cast(player, object, timing) do
    opts =
      case timing do
        nil -> %{}
        :opponents_turn -> %{turn: :opponents}
        :targets_self -> %{targets: :self}
        :not_from_hand -> %{not_from: :hand}
      end

    case Object.requirement(object) do
      {:ok, :spell} ->
        controlled(:cast, {:spell, []}, player, opts)

      # The filters `Doppelgang.Target.spell?/3` checks.
      {:ok, {:spell, filters}} ->
        if Enum.all?(filters, &match?({kind, _} when kind in [:types, :not_type], &1)),
          do: controlled(:cast, {:spell, filters}, player, opts),
          else: :error

      _ ->
        :error
    end
  end

  # What `player` sacrifices or casts: what they control (109.5).
  defp controlled(event, {kind, filters}, player, opts) do
    case player do
      :player -> {:ok, [{event, {kind, filters}, opts}]}
      p -> {:ok, [{event, {kind, filters ++ [{:controller, p}]}, opts}]}
    end
  end

  defp controlled(event, :creature, player, opts),
    do: controlled(event, {:creature, []}, player, opts)
end
