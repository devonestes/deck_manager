defmodule Doppelgang.Oracle.Trigger do
  @moduledoc """
  The grammar of a trigger event (603.1), the text between "When",
  "Whenever" or "At" and the comma, over the tokens of
  `Doppelgang.Oracle.Lexer`:

      event   := time ["and" ("when" | "whenever") clause] | clause (("and when" | "and whenever") clause)*
      time    := "the beginning of" whose step | "the beginning of combat on your turn"
      whose   := "your" | "each opponent's" | "each player's" | "each" | "the"
      step    := "upkeep" | "draw step" | ("first" | "precombat") "main phase"
               | ("second" | "postcombat") "main phase" | "combat" | "end step"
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
               | "dies" | "attacks" ["with" object | "enchanted player"
                             | "the player with the most life or tied for most life"]
               | "trains" | "attacks for the" ordinal "time each turn"
               | "attack you and aren't blocked"
               | "attack with" object    (after "you": "one or more ... creatures")
               | "blocks" | "becomes blocked" ["by" object] | "becomes tapped" | "becomes untapped"
               | "becomes the target of a spell" ["or ability"]
               | "becomes attached to" object
               | "becomes crewed" ["for the" ordinal "time each turn"]
               | ("becomes" | "become") "the monarch"
               | ("plays" | "play") object    (a land)
               | "is put into a graveyard from anywhere"
               | "are put into exile from" "your" zone ("and/or" "your" zone)*
               | "leaves the battlefield"
               | "is put into a graveyard from the battlefield"
               | ("is exiled" | "is put into exile") "from the battlefield"
               | "is dealt" ["combat" | "noncombat"] "damage"
               | ("deals" | "deal") ["combat"] "damage" ["to a player" ["or planeswalker"]
                                                      | "to an opponent"]
               | ("draws" | "draw") "a card"
               | ("gains" | "gain") "control of a permanent from you"
               | ("draws" | "draw") ("their" | "your") ordinal "card each turn"
               | ("discards" | "discard" | "cycle or discard") ("a card" | "another card" | "one or more cards")
               | ("cycles" | "cycle") "~"
               | "cast or copy" object
               | ("casts" | "cast") ("~" | object) ["that targets ~" | "during an opponent's turn"
                                                   | "from anywhere other than" ("their" | "your") "hand"]
               | ("sacrifices" | "sacrifice") object
               | ("taps" | "tap") object ["for mana"] | ("discards" | "discard") "~"
               | ("attacks" | "attack") "a player alone"
               | ("deals" | "deal") N "or more" "damage" ...
               | "exploits a creature" | ("activates" | "activate") "a ninjutsu ability"
               | ("is" | "are") "returned to hand"
               | ("puts" | "put") ("a" | "one or more") [counter-kind] ("counter" | "counters")
                 "on" object

  `read/1` turns the event into the `when:` terms `Doppelgang.Triggers`
  checks, one for each event the ability triggers on, or :error. A time is
  `{:beginning, step, opts}` (a step of `Doppelgang.Turn`; `turn: :you` or
  `turn: :opponents` for whose turn, none for every turn's); anything else
  happening is
  `{event, subject, opts}`:

    * `event`: `:enters`, `:dies`, `:attacks`, `:unblocked` (an attacker of the player no creature blocked),
      `:trains`, `:blocks`, `:becomes_blocked`,
      `:blocked_by` (opts `blocker:`, its blocker's requirement), `:blocks_one` (the same of what
      it blocks), `:tempted`,
      `:becomes_tapped`, `:becomes_untapped`, `:becomes_unattached` (from a permanent, which
      the ability's subject then is), `:becomes_attached` (opts `host:`, the requirement of what
      it's attached to, the subject), `:becomes_crewed`, `:becomes_target`, `:leaves`, `:put_into_graveyard`, `:exiled`,
      `:dealt_damage`, `:returned_to_hand` (a permanent, to its owner's), `:activate` (opts
      `ability: :ninjutsu`),
      `:deals_damage`, `:counters_put`, `:counters_removed`, `:exploits`, `:sacrifice`, `:cast`,
      `:cycle`, `:draw`, `:conjure`, `:discard`, `:becomes_monarch`, `:play_land`,
      `:tapped_by` (a permanent a spell or ability of a player's taps, `by:` whose),
      `:to_graveyard`, `:leaves_graveyard` or `:to_exile` (a card's, from any zone or `from:`
      some of them, of the player `whose:`)
    * `subject`, what it happens to: `:self` (the ability's source),
      `:attached` (the creature it enchants or equips), `:chosen` (the permanent its source chose), a player (`:you`,
      `:opponent`, `:player`), or a `Doppelgang.Target` requirement checked
      from the ability's controller's point of view (`:another` being not
      its source): `{:creature, [{:controller, :you}]}` for "a creature you
      control", `{:spell, filters}` for a spell cast
    * `opts`: `batch: true` for "one or more" (603.2c: once for all at
      once), `damage: :combat | :noncombat`, `to: :player | :opponent` (the
      damage's recipient), `untapped: true`, `counter: kind`,
      `turn: :opponents`, `targets: :self` ("a spell that targets ~"),
      `at: :attached` ("attacks enchanted player": the player the source is attached to),
      `with: requirement` ("attacks with another creature with greater
      power": 702.149a, another attacker meeting it), `nth: n` (the player's nth card
      drawn this turn, or the nth time it attacks this turn), `except: :first_in_draw_step`
      (a card drawn other than the first of its player's draw step), `card: type | {:not, type}`
      (the kind of card discarded), `entered_from: zone` (that zone of yours), `by`: what it
      became the target of (`:spell`), or who put the counters (`:you`,
      122.6a), `min: n` (that much damage or more), `reaching: n` (counters that come to n),
      `player: :opponent` (what targeted it is theirs), `while: condition` (holding as it happens)

  "~ enters or attacks" is `[{:enters, :self, %{}}, {:attacks, :self, %{}}]`.
  """

  alias Doppelgang.Oracle.{Lexer, Object}

  @ordinals %{
    "first" => 1,
    "second" => 2,
    "third" => 3,
    "fourth" => 4,
    "fifth" => 5
  }

  @counted ~w(first second third fourth fifth sixth seventh eighth ninth tenth eleventh twelfth)
           |> Enum.with_index(1)
           |> Map.new()

  # A player's own actions (119.3, 701.22, 701.25): the event each word is, or
  # `{:life, event}` for one with "life" after it.
  @actions %{
    "gain" => {:life, :gain_life},
    "gains" => {:life, :gain_life},
    "lose" => {:life, :lose_life},
    "loses" => {:life, :lose_life},
    "scry" => :scry,
    "scries" => :scry,
    "surveil" => :surveil,
    "surveils" => :surveil,
    "conjure" => :conjure,
    "conjures" => :conjure,
    "waterbend" => :waterbend,
    "earthbend" => :earthbend,
    "firebend" => :firebend,
    "airbend" => :airbend
  }

  # "Whenever ~ attacks the player with the most life ...": a condition on the game as it
  # attacks (`while:`, `Doppelgang.Condition`), not checked again as it resolves.
  @attacks_while [
                   {"the player with the most life or tied for most life",
                    {:most_life, :opponent}}
                 ]
                 |> Enum.map(fn {text, condition} -> {Lexer.lex(text), condition} end)

  @into_library Lexer.lex("one or more cards are put into a library from anywhere")

  @but_first_in_draw_step Lexer.lex("except the first one they draw in each of their draw steps")

  @object_verbs [:crews, :dies, :attacks, :blocks, :becomes_blocked, :becomes_tapped, :leaves] ++
                  [
                    :tapped_for_teamwork,
                    :becomes_untapped,
                    :becomes_unattached,
                    :becomes_monstrous,
                    :becomes_renowned,
                    :mutates,
                    :phases_in,
                    :phases_out,
                    :transforms,
                    :becomes_saddled,
                    :becomes_plotted
                  ] ++
                  [:put_into_graveyard, :trains, :exiled, :returned_to_hand, :turned_face_up]

  @doc "The trigger events `text` (or tokens) names, all of it, or :error."
  @spec read(String.t() | [Lexer.token()]) :: {:ok, [term()]} | :error
  def read(text) when is_binary(text), do: read(Lexer.lex(text))

  # "Whenever one or more cards are put into a library from anywhere": once for each library
  # they're put into (603.2c).
  def read(tokens) when tokens == @into_library,
    do: {:ok, [{:into_library, :player, %{batch: true}}]}

  # 115.1: "Whenever a creature you control or a creature spell you control becomes the target of
  # ...": a permanent, or a spell on the stack.
  def read([{:word, "a"}, {:type, type}, {:word, "you"}, {:word, "control"}, {:word, "or"} | rest])
      when hd(rest) == {:word, "a"} do
    yours = [{:word, "you"}, {:word, "control"}]

    case rest do
      [{:word, "a"}, {:type, ^type}, {:noun, :spell}, {:word, "you"}, {:word, "control"} | verb] ->
        with {:ok, events} <- read([{:word, "a"}, {:type, type}] ++ yours ++ verb),
             true <- Enum.all?(events, &match?({:becomes_target, _, _}, &1)) do
          spell = {:spell, [{:types, [type]}, {:controller, :you}]}
          {:ok, events ++ for({event, _, opts} <- events, do: {event, spell, opts})}
        else
          _ -> :error
        end

      _ ->
        clauses([{:word, "a"}, {:type, type}] ++ yours ++ [{:word, "or"} | rest], [])
    end
  end

  # 508.1b: "one or more creatures attack you": a creature of an opponent's, once for all of them.
  def read([
        {:number, 1},
        {:word, "or"},
        {:word, "more"},
        {:plural, {:type, :creature}},
        {:word, "attack"},
        {:word, "you"}
      ]),
      do:
        {:ok,
         [{:attacks, {:creature, [{:controller, :opponent}]}, %{batch: true, attacked: :you}}]}

  # 603.2c: "one or more players discard one or more cards": once, whoever did.
  def read(
        [{:number, 1}, {:word, "or"}, {:word, "more"}, {:plural, {:noun, :player}} | verb] =
          tokens
      ) do
    with {:ok, [{:discard, :player, %{batch: true}}] = events} <-
           read([{:word, "a"}, {:noun, :player} | verb]),
         do: {:ok, events},
         else: (_ -> clauses(tokens, []))
  end

  # "Whenever you or a permanent you control becomes the target of ...": either.
  def read([
        {:word, "you"},
        {:word, "or"},
        {:word, "a"},
        {:noun, :permanent},
        {:word, "you"},
        {:word, "control"} | verb
      ]) do
    yours = [{:word, "a"}, {:noun, :permanent}, {:word, "you"}, {:word, "control"}]

    with {:ok, events} <- read(yours ++ verb),
         true <- Enum.all?(events, &match?({:becomes_target, _, _}, &1)),
         do: {:ok, events ++ for({event, _, opts} <- events, do: {event, :you, opts})},
         else: (_ -> :error)
  end

  # "Whenever a player or permanent becomes the target of ...": either.
  def read([{:word, "a"}, {:noun, :player}, {:word, "or"}, {:noun, :permanent} | verb]) do
    with {:ok, events} <- read([{:word, "a"}, {:noun, :permanent} | verb]),
         do: {:ok, events ++ for({event, _, opts} <- events, do: {event, :player, opts})}
  end

  def read(tokens) do
    case time(tokens) do
      {:ok, event} -> {:ok, [event]}
      :error -> with(:error <- clauses(tokens, []), do: time_and(tokens))
    end
  end

  # "At the beginning of your upkeep and whenever you cast a red spell", "another creature you
  # control enters and whenever you activate a power-up ability".
  defp time_and(tokens) do
    with {before, [_, {:word, w} | more]} when w in ["when", "whenever"] <-
           Enum.split_while(tokens, &(&1 != {:word, "and"})),
         {:ok, first} <-
           with({:ok, event} <- time(before), do: {:ok, [event]}) |> or_clauses(before),
         {:ok, events} <- clauses(more, []) do
      {:ok, first ++ events}
    else
      _ -> :error
    end
  end

  defp or_clauses({:ok, _} = read, _tokens), do: read
  defp or_clauses(:error, tokens), do: clauses(tokens, [])

  # Past tense to present, for events said to have happened.
  @past %{
    "faced" => "face",
    "turned" => "turns",
    "died" => "dies",
    "entered" => "enters",
    "left" => "leaves",
    "attacked" => "attacks",
    "blocked" => "blocks",
    "gained" => "gains",
    "lost" => "loses",
    "discarded" => "discards",
    "drew" => "draws",
    "drawn" => "draws",
    "sacrificed" => "sacrifices",
    "cycled" => "cycles",
    "scried" => "scries",
    "surveilled" => "surveils",
    "cast" => "casts",
    "was" => "is",
    "were" => "are"
  }

  # "Didn't attack": the bare verb after "didn't" or "haven't".
  # ("Has been dealt damage": "is dealt damage".)
  @presents %{"attack" => "attacks", "die" => "dies", "enter" => "enters", "been" => "is"}

  @doc """
  An event said to have happened ("a creature died", "you've cast two or more spells",
  "you haven't attacked", "an artifact entered the battlefield under your control"; the
  words before "this turn"): `{:ok, events, negated, at_least}`, the events as `read/1`
  gives them, whether it's said not to have happened, and how many times it must have.
  """
  @spec happened(String.t() | [Lexer.token()]) ::
          {:ok, [term()], boolean(), pos_integer()} | :error
  def happened(text) when is_binary(text), do: happened(Lexer.lex(text))

  def happened(tokens) do
    negated =
      Enum.any?(tokens, &(&1 in [{:word, "haven't"}, {:word, "hasn't"}, {:word, "didn't"}]))

    {at_least, tokens} = at_least(tokens, [])

    tokens =
      tokens
      |> Enum.reject(&(&1 in [{:word, "haven't"}, {:word, "hasn't"}, {:word, "didn't"}]))
      |> Enum.flat_map(fn
        {:word, "you've"} ->
          [{:word, "you"}]

        {:word, w} when w in ["have", "has"] ->
          []

        {:word, w} when is_map_key(@past, w) ->
          [{:word, @past[w]}]

        {:word, w} = token ->
          if Map.has_key?(@presents, w), do: [{:word, @presents[w]}], else: [token]

        token ->
          [token]
      end)
      |> under_your_control()
      |> attacked_with()

    with {:ok, events} <- read(tokens), do: {:ok, events, negated, at_least}
  end

  # (Counters are put on something once, however many.)
  defp at_least(
         [{:number, 1}, {:word, "or"}, {:word, "more"}, {:plural, {:counter, _}} | _] = rest,
         acc
       ),
       do: {1, Enum.reverse(acc, rest)}

  # "Two or more spells": at least two of them; "one or more", one.
  defp at_least([{:number, n}, {:word, "or"}, {:word, "more"}, {:plural, card} | rest], acc)
       when is_integer(n) and card == {:noun, :card},
       do: {n, Enum.reverse(acc, [{:word, "a"}, card | rest])}

  # "Three or more creatures attacked".
  defp at_least(
         [{:number, n}, {:word, "or"}, {:word, "more"}, {:plural, {:type, _} = type} | rest],
         acc
       )
       when is_integer(n),
       do: {n, Enum.reverse(acc, [{:word, "a"}, type | rest])}

  defp at_least([{:number, n}, {:word, "or"}, {:word, "more"} | rest], acc) when is_integer(n),
    do: {n, Enum.reverse(acc, [{:word, "a"} | rest])}

  # "More than one card": at least two.
  defp at_least([{:word, "more"}, {:word, "than"}, {:number, n} | rest], acc) when is_integer(n),
    do: {n + 1, Enum.reverse(acc, [{:word, "a"} | rest])}

  defp at_least([token | rest], acc), do: at_least(rest, [token | acc])
  defp at_least([], acc), do: {1, Enum.reverse(acc)}

  # "You attacked with a Hero": a Hero you control attacked.
  defp attacked_with([{:word, "you"}, {:word, "attacks"}, {:word, "with"}, {:word, a} | object])
       when a in ["a", "an"],
       do: [{:word, a} | object] ++ [{:word, "you"}, {:word, "control"}, {:word, "attacks"}]

  defp attacked_with(tokens), do: tokens

  # "A creature died under your control": one you controlled; "under an opponent's control".
  defp under_your_control(tokens) do
    case Enum.split_while(tokens, &(&1 != {:word, "under"})) do
      {before, [{:word, "under"}, {:word, "your"}, {:word, "control"} | after_]} ->
        controlled_by(tokens, before, [{:word, "you"}, {:word, "control"}], after_)

      {before,
       [{:word, "under"}, {:word, "an"}, {:word, "opponent's"}, {:word, "control"} | after_]} ->
        who = [{:word, "an"}, {:noun, :opponent}, {:word, "controls"}]
        controlled_by(tokens, before, who, after_)

      _ ->
        tokens
    end
  end

  defp controlled_by(tokens, before, who, after_) do
    case Object.parse(before) do
      {:ok, _object, verb} ->
        Enum.take(before, length(before) - length(verb)) ++ who ++ verb ++ after_

      _ ->
        tokens
    end
  end

  @doc """
  The event of a delayed triggered ability that a resolving spell creates
  for the rest of the turn (603.7c), "whenever [event] this turn" ("this combat" is
  read the same, lasting the whole turn): the
  `when:` term the state's delayed abilities are checked by, or :error.
  """
  @spec delayed(String.t() | [Lexer.token()]) :: {:ok, term()} | :error
  def delayed(text) when is_binary(text), do: delayed(Lexer.lex(text))

  def delayed(tokens) do
    with [{:word, last}, {:word, "this"} | reversed] when last in ["turn", "combat"] <-
           Enum.reverse(tokens),
         {:ok, [event]} <- clauses(Enum.reverse(reversed), []) do
      {:ok, event}
    else
      _ -> :error
    end
  end

  ## Times (503.1, 505.1, 507.1, 513.1)

  # "At the beginning of [whose] [step]": `{:beginning, step, opts}`, `turn:` in the opts
  # being whose turn it is, `:you` ("your") or `:opponents` ("each opponent's"); none for
  # every turn's ("each", "the", "each player's").
  defp time([{:word, "the"}, {:word, "beginning"}, {:word, "of"} | rest]) do
    # "Of combat on your turn" says whose after the step.
    # "The upkeep of enchanted creature's controller".
    {host, rest} =
      case Enum.split(rest, -4) do
        {[{:word, "the"} | _] = step,
         [{:word, "of"}, {:word, "enchanted"}, {:word, host}, {:word, "controller"}]}
        when host in ~w(creature's land's artifact's enchantment's permanent's) ->
          {:host, step}

        _ ->
          {nil, rest}
      end

    {whose, rest} =
      case whose(rest) do
        {:ok, whose, rest} -> {whose, rest}
        :error -> {nil, rest}
      end

    with {:ok, step, whose} <- step(rest, host || whose),
         do: {:ok, {:beginning, step, if(whose, do: %{turn: whose}, else: %{})}}
  end

  # 511.1: "at the end of combat on your turn".
  defp time([
         {:word, "the"},
         {:word, "end"},
         {:word, "of"},
         {:word, "combat"},
         {:word, "on"},
         {:word, "your"},
         {:word, "turn"}
       ]),
       do: {:ok, {:beginning, :end_of_combat, %{turn: :you}}}

  # "Whenever enchanted player is attacked": an Aura on a player, when creatures attack them
  # (`Doppelgang.Triggers`).
  defp time([{:word, "enchanted"}, {:noun, :player}, {:word, "is"}, {:word, "attacked"}]),
    do: {:ok, {:player_attacked, :enchanted, %{}}}

  defp time(_), do: :error

  defp whose([{:word, "your"} | rest]), do: {:ok, :you, rest}
  defp whose([{:word, "each"}, {:word, "of"}, {:word, "your"} | rest]), do: {:ok, :you, rest}
  # (Of an Aura on a player.)
  defp whose([{:word, "enchanted"}, {:word, "player's"} | rest]), do: {:ok, :enchanted, rest}
  defp whose([{:word, "each"}, {:word, "opponent's"} | rest]), do: {:ok, :opponents, rest}
  defp whose([{:word, "each"}, {:word, "player's"} | rest]), do: {:ok, nil, rest}

  # 303.4: of the player a Curse is on.
  defp whose([{:word, w} | rest]) when w in ["each", "the"], do: {:ok, nil, rest}
  defp whose(_), do: :error

  defp step([{:word, "upkeep"}], whose), do: {:ok, :upkeep, whose}
  defp step([{:word, "draw"}, {:word, "step"}], whose), do: {:ok, :draw, whose}
  defp step([{:word, "end"}, {:word, "step"}], whose), do: {:ok, :end, whose}
  defp step([{:word, "combat"}], whose), do: {:ok, :beginning_of_combat, whose}

  # "The beginning of combat on each player's turn".
  defp step([{:word, "combat"}, {:word, "on"}, {:word, "each"}, {:word, "player's"}, _turn], nil),
    do: {:ok, :beginning_of_combat, nil}

  defp step(
         [{:word, "combat"}, {:word, "on"}, {:word, "each"}, {:word, "opponent's"}, _turn],
         nil
       ),
       do: {:ok, :beginning_of_combat, :opponents}

  # "The beginning of combat on your turn" (507.1).
  defp step([{:word, "combat"}, {:word, "on"}, {:word, "your"}, {:word, "turn"}], nil),
    do: {:ok, :beginning_of_combat, :you}

  # "Each of your main phases": whichever it is.
  defp step([{:word, "main"}, {:word, phase}], whose) when phase in ["phase", "phases"],
    do: {:ok, :main, whose}

  defp step([{:word, which}, {:word, "main"}, {:word, "phases"}], whose),
    do: step([{:word, which}, {:word, "main"}, {:word, "phase"}], whose)

  # 505.1: the first main phase is the precombat one, the second the postcombat one.
  defp step([{:word, first}, {:word, "main"}, {:word, "phase"}], whose)
       when first in ["first", "precombat"],
       do: {:ok, :main1, whose}

  defp step([{:word, second}, {:word, "main"}, {:word, "phase"}], whose)
       when second in ["second", "postcombat"],
       do: {:ok, :main2, whose}

  defp step(_, _), do: :error

  ## Clauses

  defp clauses(tokens, acc, previous \\ nil) do
    with {:ok, subject, rest} <- subject(tokens, previous),
         rest = accompanied(rest),
         {:ok, verbs, rest} <- verbs(rest, []),
         {:ok, events} <- all_events(subject, verbs) do
      case rest do
        [] ->
          {:ok, Enum.uniq(acc ++ events)}

        # ("When ~ enters and when you sacrifice it": ~.)
        [{:word, "and"}, {:word, w} | more] when w in ["when", "whenever"] ->
          more = if subject == :self, do: Enum.map(more, &it_is_self/1), else: more
          clauses(more, acc ++ events, subject)

        # "When ~ enters and at the beginning of your upkeep".
        [{:word, "and"}, {:word, "at"} | more] ->
          with {:ok, event} <- time(more), do: {:ok, Enum.uniq(acc ++ events ++ [event])}

        [:comma, {:word, "or"} | more] ->
          clauses(more, acc ++ events, subject)

        # "Whenever a creature you control deals combat damage during your turn".
        [{:word, "during"}, {:word, "your"}, {:word, "turn"}] ->
          {:ok, Enum.uniq(acc ++ Enum.map(events, &during_your_turn/1))}

        # "... during your main phase", either (505.1a).
        [{:word, "during"}, {:word, "your"}, {:word, "main"}, {:word, "phase"}] ->
          {:ok,
           for({e, who, opts} <- events, do: {e, who, Map.put(opts, :while, :your_main_phase)})}

        _ ->
          :error
      end
    end
  end

  defp it_is_self({:word, "it"}), do: :self
  defp it_is_self(token), do: token

  defp during_your_turn({event, subject, %{} = opts}),
    do: {event, subject, Map.put(opts, :turn, :you)}

  defp during_your_turn(event), do: event

  defp all_events(subject, verbs) do
    Enum.reduce_while(verbs, {:ok, []}, fn verb, {:ok, acc} ->
      case events(subject, verb) do
        {:ok, events} -> {:cont, {:ok, acc ++ events}}
        :error -> {:halt, :error}
      end
    end)
  end

  # "Equipped creature and at least one other creature attack": it, with so many others.
  defp accompanied([
         {:word, "and"},
         {:word, "at"},
         {:word, "least"},
         {:number, n},
         {:word, "other"},
         creature,
         {:word, "attack"} | rest
       ])
       when is_integer(n) and creature in [{:type, :creature}, {:plural, {:type, :creature}}],
       do: [{:attacks, %{accompanied: n}} | rest]

  defp accompanied(rest), do: rest

  ## Subjects

  # "When ~ enters and whenever it deals combat damage": "it" is the clause before's subject.
  defp subject([{:word, "it"} | rest], :self), do: {:ok, :self, rest}
  defp subject(tokens, _previous), do: subject(tokens)

  # 122.1: "one or more +1/+1 counters are put on ~", "... on another non-Hydra creature
  # you control": once for all those put at once (603.2c).
  defp subject([
         {:number, 1},
         {:word, "or"},
         {:word, "more"},
         {:plural, {:counter, kind}},
         {:word, "are"},
         {:word, "put"},
         {:word, "on"} | rest
       ]) do
    case rest do
      [:self | rest] ->
        {:ok, :self, [{:counters_put, kind} | rest]}

      _ ->
        with {:ok, %Object{determiner: :a} = object, rest} <- Object.parse(rest) do
          {:ok, {:object, %{object | determiner: :one_or_more}}, [{:counters_put, kind} | rest]}
        end
    end
  end

  # 122.1: "one or more counters are put on a creature you control", "a counter is put on ...": of
  # any kind (the first once for all of those put at once, of a kind).
  defp subject([
         {:number, 1},
         {:word, "or"},
         {:word, "more"},
         {:word, "counters"},
         {:word, "are"},
         {:word, "put"},
         {:word, "on"} | rest
       ]) do
    with {:ok, %Object{determiner: :a} = object, rest} <- Object.parse(rest),
         do: {:ok, {:object, object}, [{:counters_put, nil} | rest]}
  end

  defp subject([
         {:word, "a"},
         {:word, "counter"},
         {:word, "is"},
         {:word, "put"},
         {:word, "on"},
         :self | rest
       ]),
       do: {:ok, :self, [{:counters_put, nil} | rest]}

  defp subject([
         {:word, "a"},
         {:word, "counter"},
         {:word, "is"},
         {:word, "put"},
         {:word, "on"} | rest
       ]) do
    with {:ok, %Object{determiner: :a} = object, rest} <- Object.parse(rest),
         do: {:ok, {:object, object}, [{:counters_put, nil} | rest]}
  end

  defp subject([{:word, "you're"}, {:word, "dealt"}, {:word, "combat"}, {:word, "damage"} | rest]),
    do: {:ok, :you, [:dealt_combat_damage | rest]}

  # 120.3: "combat damage is dealt to you": once for all that's dealt at once (510.2, 603.2c).
  defp subject([
         {:word, "combat"},
         {:word, "damage"},
         {:word, "is"},
         {:word, "dealt"},
         {:word, "to"},
         {:word, "you"} | rest
       ]),
       do: {:ok, :you, [:dealt_combat_damage | rest]}

  # "The twelfth hour counter is put on ~": the counters on it come to that many.
  defp subject([
         {:word, "the"},
         {:word, nth},
         {:counter, kind},
         {:word, "is"},
         {:word, "put"},
         {:word, "on"},
         :self | rest
       ])
       when is_map_key(@counted, nth),
       do: {:ok, :self, [{:counters_reach, kind, @counted[nth]} | rest]}

  # 122.1, 310.11b: "the last defense counter is removed from ~".
  defp subject([
         {:word, "the"},
         {:word, "last"},
         {:counter, kind},
         {:word, "is"},
         {:word, "removed"},
         {:word, "from"},
         :self | rest
       ]),
       do: {:ok, :self, [{:counters_removed, kind} | rest]}

  # "This creature or a Dragon you control": another one, as it triggers once for each event.
  defp subject([:self, {:word, "or"}, {:word, another} | _] = tokens)
       when another in ["another", "a", "an"] do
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

  # "One or more [of your] opponents are dealt noncombat damage": once for all of it dealt at
  # once (603.2c).
  defp subject([
         {:number, 1},
         {:word, "or"},
         {:word, "more"},
         {:word, "of"},
         {:word, "your"} | rest
       ])
       when hd(rest) == {:plural, {:noun, :opponent}},
       do: {:ok, :opponents, tl(rest)}

  defp subject([
         {:number, 1},
         {:word, "or"},
         {:word, "more"},
         {:plural, {:noun, :opponent}} | rest
       ]),
       do: {:ok, :opponents, rest}

  # The one its source chose (`Object.chosen_permanent`).
  defp subject([{:word, "the"}, {:word, "chosen"}, {:type, :creature} | rest]),
    do: {:ok, :chosen, rest}

  defp subject([:self | rest]), do: {:ok, :self, rest}
  defp subject([{:word, "you"} | rest]), do: {:ok, :you, rest}
  # The player an Aura is on.
  defp subject([{:word, "enchanted"}, {:noun, :player} | rest]), do: {:ok, :enchanted, rest}
  defp subject([{:word, "an"}, {:noun, :opponent} | rest]), do: {:ok, :opponent, rest}
  defp subject([{:word, "a"}, {:noun, :player} | rest]), do: {:ok, :player, rest}
  # With two players, "another player" is the opponent.
  defp subject([{:word, "another"}, {:noun, :player} | rest]), do: {:ok, :opponent, rest}

  defp subject([{:word, attached}, {:type, :creature} | rest])
       when attached in ["enchanted", "equipped"],
       do: {:ok, :attached, rest}

  defp subject([{:word, "enchanted"}, {:type, type} | rest])
       when type in [:land, :artifact, :enchantment, :planeswalker],
       do: {:ok, :attached, rest}

  defp subject([{:word, "enchanted"}, {:noun, :permanent} | rest]), do: {:ok, :attached, rest}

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
  # 509.3g: "Whenever ~ attacks and isn't blocked", whomever it attacks.
  defp verb([{:word, w}, {:word, "and"}, {:word, negative}, {:word, "blocked"} | rest])
       when w in ["attacks", "attack"] and negative in ["isn't", "aren't"],
       do: {:ok, :unblocked_attack, rest}

  defp verb([{:counters_put, _} = verb | rest]), do: {:ok, verb, rest}
  defp verb([{:counters_reach, _, _} = verb | rest]), do: {:ok, verb, rest}
  defp verb([{:counters_removed, _} = verb | rest]), do: {:ok, verb, rest}
  defp verb([:tempted | rest]), do: {:ok, :tempted, rest}

  # 701.57: "you discover".
  defp verb([{:word, w} | rest]) when w in ["discover", "discovers"],
    do: {:ok, {:acts, [:discovers], %{}}, rest}

  # 502.3: "you untap one or more permanents during your untap step": once, with how many.
  defp verb([
         {:word, "untap"},
         {:number, 1},
         {:word, "or"},
         {:word, "more"},
         {:plural, {:noun, :permanent}},
         {:word, "during"},
         {:word, "your"},
         {:word, "untap"},
         {:word, "step"} | rest
       ]),
       do: {:ok, {:acts, [:untap_step], %{}}, rest}

  # 701.44: "a creature you control explores [a land card]".
  defp verb([{:word, "explores"}, {:word, "a"}, {:type, :land}, {:noun, :card} | rest]),
    do: {:ok, {:explores, %{explored: :land}}, rest}

  defp verb([{:word, "explores"}, {:word, "a"}, {:non, {:type, :land}}, {:noun, :card} | rest]),
    do: {:ok, {:explores, %{explored: :nonland}}, rest}

  defp verb([{:word, "explores"} | rest]), do: {:ok, {:explores, %{}}, rest}

  # 702.167: "is exiled from the battlefield while you're activating a craft ability".
  defp verb([
         {:word, "is"},
         {:word, "exiled"},
         {:word, "from"},
         {:word, "the"},
         {:word, "battlefield"},
         {:word, "while"},
         {:word, "you're"},
         {:word, "activating"},
         {:word, "a"},
         {:word, "craft"},
         {:noun, :ability} | rest
       ]),
       do: {:ok, {:exiled, %{crafting: true}}, rest}

  # 120.4a: "are dealt excess noncombat damage".
  defp verb([
         {:word, w},
         {:word, "dealt"},
         {:word, "excess"},
         {:word, "noncombat"},
         {:word, "damage"} | rest
       ])
       when w in ["is", "are"],
       do: {:ok, {:dealt_excess, %{damage: :noncombat}}, rest}

  # 605.3b: only those that go on the stack are seen, anyway.
  defp verb([
         {:word, w},
         {:word, "an"},
         {:noun, :ability},
         {:word, "that"},
         {:word, "isn't"},
         {:word, "a"},
         {:word, "mana"},
         {:noun, :ability} | rest
       ])
       when w in ["activate", "activates"],
       do: {:ok, {:acts, [:activates_any], %{}}, rest}

  # 602.2b: "you activate an ability that targets a creature or player", once its targets are chosen.
  defp verb([
         {:word, w},
         {:word, "an"},
         {:noun, :ability},
         {:word, "that"},
         {:word, "targets"},
         {:word, "a"},
         {:type, :creature},
         {:word, "or"},
         {:noun, :player} | rest
       ])
       when w in ["activate", "activates"],
       do:
         {:ok, {:acts, [:activates_targeting], %{targets: {:any_of, [:creature, :player]}}}, rest}

  # 602.2: "you activate an ability of a creature".
  defp verb([
         {:word, w},
         {:word, "an"},
         {:noun, :ability},
         {:word, "of"},
         {:word, "a"},
         {:type, :creature} | rest
       ])
       when w in ["activate", "activates"],
       do: {:ok, {:acts, [:activate], %{of_type: :creature}}, rest}

  # The name chosen as the ability's source entered.
  defp verb([
         {:word, "activates"},
         {:word, "an"},
         {:noun, :ability},
         {:word, "of"},
         {:word, "a"},
         {:noun, :source},
         {:word, "with"},
         {:word, "the"},
         {:word, "chosen"},
         {:word, "name"} | rest
       ]),
       do: {:ok, {:acts, [:activate], %{chosen_name: true}}, rest}

  # "You face a dilemma": as they choose one or more modes for a spell or ability (700.2).
  defp verb([{:word, w}, {:word, "a"}, {:word, "dilemma"} | rest]) when w in ["face", "faces"],
    do: {:ok, {:acts, [:dilemma], %{}}, rest}

  # 709.5: "you fully unlock a Room": they unlock a door of it, and the other one is unlocked.
  defp verb([{:word, "fully"}, {:word, w}, {:word, "a"}, {:subtype, :room} | rest])
       when w in ["unlock", "unlocks"],
       do: {:ok, {:acts, [:fully_unlocks], %{}}, rest}

  # 700.14: "you expend 4": as they spend their fourth mana in a turn.
  defp verb([{:word, w}, {:number, n} | rest]) when w in ["expend", "expends"] and is_integer(n),
    do: {:ok, {:acts, [:expend], %{nth: n}}, rest}

  # 122.1f: "you get one or more {E}".
  defp verb([{:word, w}, {:number, 1}, {:word, "or"}, {:word, "more"}, :energy | rest])
       when w in ["get", "gets"],
       do: {:ok, {:acts, [:get_energy], %{}}, rest}

  # 701.57, 702.174.
  defp verb([{:word, w} | rest]) when w in ["forage", "forages"],
    do: {:ok, {:acts, [:forages], %{}}, rest}

  # 701.59.
  defp verb([{:word, w}, {:word, "evidence"} | rest]) when w in ["collect", "collects"],
    do: {:ok, {:acts, [:collects_evidence], %{}}, rest}

  defp verb([{:word, w}, {:word, "a"}, {:word, "gift"} | rest]) when w in ["give", "gives"],
    do: {:ok, {:acts, [:gives_gift], %{}}, rest}

  # 708.8: "you turn a permanent face up".
  defp verb([
         {:word, w},
         {:word, "a"},
         {:noun, :permanent},
         {:word, "face"},
         {:word, "up"} | rest
       ])
       when w in ["turn", "turns"],
       do: {:ok, {:acts, [:turns_face_up], %{}}, rest}

  # 701.62: "you manifest dread".
  defp verb([{:word, w}, {:word, "dread"} | rest]) when w in ["manifest", "manifests"],
    do: {:ok, {:acts, [:manifests_dread], %{}}, rest}

  defp verb([:dealt_combat_damage | rest]), do: {:ok, :dealt_combat_damage, rest}
  defp verb([{:attacks, _} = verb | rest]), do: {:ok, verb, rest}

  # 701.31b, 716.2a: "becomes monstrous", "becomes level 2".
  # 702.170: "this card becomes plotted", from exile.
  defp verb([{:word, "becomes"}, {:word, "plotted"} | rest]),
    do: {:ok, :becomes_plotted, rest}

  defp verb([{:word, "becomes"}, {:word, "monstrous"} | rest]),
    do: {:ok, :becomes_monstrous, rest}

  # 702.112b, 702.140d, 702.26.
  defp verb([{:word, "becomes"}, {:word, "renowned"} | rest]),
    do: {:ok, :becomes_renowned, rest}

  defp verb([{:word, "mutates"} | rest]), do: {:ok, :mutates, rest}
  defp verb([{:word, "phases"}, {:word, "in"} | rest]), do: {:ok, :phases_in, rest}
  defp verb([{:word, "phases"}, {:word, "out"} | rest]), do: {:ok, :phases_out, rest}

  # 701.30: "you clash", "you win a clash", "you clash and win".
  defp verb([{:word, "clash"}, {:word, "and"}, {:word, "win"} | rest]),
    do: {:ok, {:acts, [:clashes], %{won: true}}, rest}

  defp verb([{:word, "win"}, {:word, "a"}, {:word, "clash"} | rest]),
    do: {:ok, {:acts, [:clashes], %{won: true}}, rest}

  defp verb([{:word, "clash"} | rest]), do: {:ok, {:acts, [:clashes], %{}}, rest}

  # 309.7: "you complete a dungeon".
  defp verb([{:word, w}, {:word, "a"}, {:word, "dungeon"} | rest])
       when w in ["complete", "completes"],
       do: {:ok, {:acts, [:completes_dungeon], %{}}, rest}

  # 705.2: "you win a coin flip".
  defp verb([{:word, w}, {:word, "a"}, {:word, "coin"}, {:word, "flip"} | rest])
       when w in ["win", "wins", "lose", "loses"],
       do: {:ok, {:acts, [:flips], %{won: w in ["win", "wins"]}}, rest}

  # "You roll a 4 or higher", "you roll a natural 20".
  defp verb([{:word, "roll"}, {:word, "a"}, {:number, n}, {:word, "or"}, {:word, "higher"} | rest]),
       do: {:ok, {:acts, [:rolls], %{min: n}}, rest}

  defp verb([{:word, "roll"}, {:word, "a"}, {:word, "natural"}, {:number, n} | rest]),
    do: {:ok, {:acts, [:rolls], %{min: n}}, rest}

  # 706.7: "you roll one or more dice", once for all rolled together.
  defp verb([{:word, w}, {:number, 1}, {:word, "or"}, {:word, "more"}, {:word, "dice"} | rest])
       when w in ["roll", "rolls"],
       do: {:ok, {:acts, [:rolls], %{}}, rest}

  defp verb([{:word, "becomes"}, {:word, "level"}, {:number, n} | rest]) when is_integer(n),
    do: {:ok, {:becomes_level, n}, rest}

  # 701.28: "transforms into ~", the face that says so.
  defp verb([{:word, "transforms"}, {:word, "into"}, :self | rest]),
    do: {:ok, :transforms, rest}

  # "Transforms into a Phyrexian": what it then is.
  defp verb([{:word, "transforms"}, {:word, "into"} | rest]) do
    with {:ok, object, rest} <- Object.parse(rest),
         {:ok, {_, filters} = into} when is_list(filters) <- Object.requirement(object),
         do: {:ok, {:transforms_into, into}, rest},
         else: (_ -> :error)
  end

  # 111.1: "you create one or more creature tokens".
  defp verb([{:word, w} | rest]) when w in ["creates", "create"] do
    with {:ok, object, rest} <- Object.parse(rest), do: {:ok, {:creates, object}, rest}
  end

  # 506.3, 724.1: "attacks the monarch".
  defp verb([{:word, w}, {:word, "the"}, {:word, "monarch"} | rest])
       when w in ["attacks", "attack"],
       do: {:ok, {:attacks, %{attacked: :monarch}}, rest}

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

  # "... into your graveyard from your library".
  defp verb([
         {:word, w},
         {:word, "put"},
         {:word, "into"},
         {:word, "your"},
         {:word, "graveyard"},
         {:word, "from"},
         {:word, "your"},
         {:word, "library"} | rest
       ])
       when w in ["is", "are"],
       do: {:ok, {:to_graveyard, %{whose: :you, from: [:library]}}, rest}

  # "... into an opponent's graveyard from anywhere".
  defp verb([
         {:word, "is"},
         {:word, "put"},
         {:word, "into"},
         {:word, "an"},
         {:word, "opponent's"},
         {:word, "graveyard"},
         {:word, "from"},
         {:word, "anywhere"} | rest
       ]),
       do: {:ok, {:to_graveyard, %{whose: :opponent}}, rest}

  # "Is put into exile from the battlefield": is exiled from it.
  defp verb([
         {:word, w},
         {:word, "put"},
         {:word, "into"},
         {:word, "exile"},
         {:word, "from"},
         {:word, "the"},
         {:word, "battlefield"} | rest
       ])
       when w in ["is", "are"],
       do: {:ok, :exiled, rest}

  # "Another creature you control dies or is put into exile": of a permanent, from the battlefield.
  defp verb([{:word, w}, {:word, "put"}, {:word, "into"}, {:word, "exile"} | rest])
       when w in ["is", "are"] and (rest == [] or hd(rest) != {:word, "from"}),
       do: {:ok, :exiled, rest}

  # "One or more cards are put into exile from your library and/or your graveyard".
  defp verb([
         {:word, w},
         {:word, "put"},
         {:word, "into"},
         {:word, "exile"},
         {:word, "from"} | rest
       ])
       when w in ["is", "are"] do
    case rest do
      # "From graveyards and/or the battlefield": anyone's.
      [
        {:word, "graveyards"},
        {:word, "and/or"},
        {:word, "the"},
        {:word, "battlefield"} | rest
      ] ->
        {:ok, {:to_exile, %{from: [:graveyard, :battlefield]}}, rest}

      _ ->
        with {:ok, zones, rest} <- your_zones(rest, []),
             do: {:ok, {:to_exile, %{whose: :you, from: zones}}, rest}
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
      [{:word, "untapped"} | rest] ->
        {:ok, {:enters, :untapped}, rest}

      [{:word, "tapped"} | rest] ->
        {:ok, {:enters, :tapped}, rest}

      # 708.3: "a permanent entered the battlefield face down".
      [{:word, "face"}, {:word, "down"} | rest] ->
        {:ok, {:enters, :face_down}, rest}

      [{:word, "from"}, {:word, "your"}, {:word, zone} | rest]
      when zone in ["graveyard", "hand"] ->
        {:ok, {:enters, {:from, if(zone == "hand", do: :hand, else: :graveyard)}}, rest}

      [{:word, "from"}, {:word, "exile"} | rest] ->
        {:ok, {:enters, {:from, {:any, :exile}}}, rest}

      # "Enters from a graveyard": anyone's.
      [{:word, "from"}, {:word, "a"}, {:word, "graveyard"} | rest] ->
        {:ok, {:enters, {:from, {:any, :graveyard}}}, rest}

      rest ->
        {:ok, {:enters, nil}, rest}
    end
  end

  # "Dies under your control": you controlled it then, whoever put the ability there.
  defp verb([{:word, "dies"}, {:word, "under"}, {:word, "your"}, {:word, "control"} | rest]),
    do: {:ok, {:dies, :you}, rest}

  defp verb([{:word, w} | rest]) when w in ["dies", "die"], do: {:ok, :dies, rest}

  # 508.1b: "~ attacks an opponent", a player and not a planeswalker.
  defp verb([{:word, "attacks"}, {:word, "an"}, {:noun, :opponent} | rest]),
    do: verb([{:word, "attacks"}, {:word, "a"}, {:noun, :player} | rest])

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

  # 702.122e: "becomes crewed", as a crew ability of it resolves; 702.171b: "becomes saddled".
  defp verb([{:word, "becomes"}, {:word, state} | rest]) when state in ["crewed", "saddled"] do
    event = if state == "crewed", do: :becomes_crewed, else: :becomes_saddled

    case rest do
      [
        {:word, "for"},
        {:word, "the"},
        {:word, ordinal},
        {:word, "time"},
        {:word, "each"},
        {:word, "turn"} | rest
      ]
      when is_map_key(@ordinals, ordinal) ->
        {:ok, {event, %{nth: @ordinals[ordinal]}}, rest}

      rest ->
        {:ok, {event, %{}}, rest}
    end
  end

  # 506.5: "attacks alone", the only creature declared as an attacker.
  defp verb([{:word, w}, {:word, "alone"} | rest]) when w in ["attacks", "attack"],
    do: {:ok, {:attacks, %{alone: true}}, rest}

  # "Attacks a player alone": not a planeswalker or battle.
  defp verb([{:word, w}, {:word, "a"}, {:noun, :player}, {:word, "alone"} | rest])
       when w in ["attacks", "attack"],
       do: {:ok, {:attacks, %{alone: true, attacked: :any_player}}, rest}

  # 509.1: "attack you and aren't blocked", each attacker nobody blocked.

  # "Whenever a creature attacks enchanted player": the player the Aura is on.
  defp verb([{:word, w}, {:word, "enchanted"}, {:noun, :player} | rest])
       when w in ["attacks", "attack"],
       do: {:ok, {:attacks, %{at: :attached}}, rest}

  # "Whenever an opponent attacks you with two or more creatures".
  defp verb([{:word, w}, {:word, "you"}, {:word, "with"} | rest])
       when w in ["attacks", "attack"] do
    with {:ok, object, rest} <- Object.parse(rest), do: {:ok, {:attacks_you_with, object}, rest}
  end

  # "Whenever a creature attacks you or a planeswalker you control".
  defp verb([{:word, w}, {:word, "you"} | rest] = tokens)
       when w in ["attacks", "attack"] do
    you_or_yours =
      [{:word, "or"}, {:word, "a"}, {:type, :planeswalker}, {:word, "you"}, {:word, "control"}]

    if List.starts_with?(rest, you_or_yours),
      do: {:ok, {:attacks, %{attacked: :you_or_yours}}, Enum.drop(rest, 5)},
      else: unblocked(tokens)
  end

  # "One or more Merfolk you control attack a player".
  defp verb([{:word, w}, {:word, "a"}, {:noun, :player} | rest]) when w in ["attacks", "attack"],
    do: {:ok, {:attacks, %{attacked: :any_player}}, rest}

  # 506.3: the player attacked, not a planeswalker of theirs.
  defp verb([{:word, w}, {:number, 1}, {:word, "of"}, {:word, "your"}, opponents | rest])
       when w in ["attacks", "attack"] and opponents == {:plural, {:noun, :opponent}},
       do: {:ok, {:attacks, %{attacked: :opponent}}, rest}

  defp verb([{:word, w} | rest]) when w in ["attacks", "attack"] do
    case Enum.find(@attacks_while, fn {tokens, _} -> List.starts_with?(rest, tokens) end) do
      {tokens, condition} ->
        {:ok, {:attacks, %{while: condition, attacked: :opponent}},
         Enum.drop(rest, length(tokens))}

      nil ->
        {:ok, :attacks, rest}
    end
  end

  # 602.2: "whenever you activate a ninjutsu ability".
  defp verb([{:word, w}, {:word, "a"}, {:word, "ninjutsu"}, {:noun, :ability} | rest])
       when w in ["activates", "activate"],
       do: {:ok, {:acts, [:activate], %{ability: :ninjutsu}}, rest}

  # "Whenever you activate a power-up ability".
  defp verb([{:word, w}, {:word, "a"}, {:word, "power-up"}, {:noun, :ability} | rest])
       when w in ["activates", "activate"],
       do: {:ok, {:acts, [:activate], %{ability: :power_up}}, rest}

  # 702.177: "whenever you activate an exhaust ability".
  defp verb([{:word, w}, {:word, "an"}, {:word, "exhaust"}, {:noun, :ability} | rest])
       when w in ["activates", "activate", "activated"],
       do: {:ok, {:acts, [:activate], %{ability: :exhaust}}, rest}

  # 702.122c, 702.171c: "saddles a Mount or crews a Vehicle", "that Mount or Vehicle" being the one.
  defp verb([
         {:word, "saddles"},
         {:word, "a"},
         {:subtype, :mount},
         {:word, "or"},
         {:word, "crews"},
         {:word, "a"},
         {:subtype, :vehicle} | rest
       ]),
       do: {:ok, :crews, rest}

  # 606.1: "whenever you activate a loyalty ability".
  defp verb([{:word, w}, {:word, "a"}, {:word, "loyalty"}, {:noun, :ability} | rest])
       when w in ["activates", "activate", "activated"],
       do: {:ok, {:acts, [:activate], %{ability: :loyalty}}, rest}

  # (In "you've activated a loyalty ability this turn".)
  defp verb([{:noun, :activated}, {:word, "a"}, {:word, "loyalty"}, {:noun, :ability} | rest]),
    do: {:ok, {:acts, [:activate], %{ability: :loyalty}}, rest}

  # 700.13: "whenever you commit a crime".
  defp verb([{:word, w}, {:word, "a"}, {:word, "crime"} | rest])
       when w in ["commits", "commit", "committed"],
       do: {:ok, {:acts, [:crime], %{}}, rest}

  # 701.17: "a player mills one or more creature cards": once for all those milled at once.
  defp verb([{:word, w}, {:number, 1}, {:word, "or"}, {:word, "more"} | rest])
       when w in ["mills", "mill"] do
    case rest do
      [{:plural, {:noun, :card}} | rest] ->
        {:ok, {:acts, [:mill], %{batch: true}}, rest}

      [{:type, type}, {:plural, {:noun, :card}} | rest] ->
        {:ok, {:acts, [:mill], %{batch: true, card: type}}, rest}

      _ ->
        :error
    end
  end

  # 708.8: "when this creature is turned face up".
  defp verb([{:word, "is"}, {:word, "turned"}, {:word, "face"}, {:word, "up"} | rest]),
    do: {:ok, :turned_face_up, rest}

  # 701.23: "whenever an opponent searches their library".
  defp verb([{:word, w}, {:word, whose}, {:word, "library"} | rest])
       when w in ["searches", "search"] and whose in ["their", "your"],
       do: {:ok, {:acts, [:search], %{}}, rest}

  # 702.149d: "whenever this creature trains", as its training ability puts a counter on it.
  defp verb([{:word, "trains"} | rest]), do: {:ok, :trains, rest}

  # 509.3c: "blocks a creature with flying", once for each such creature it blocks.
  defp verb([{:word, w} | rest]) when w in ["blocks", "block"] do
    case Object.parse(rest) do
      {:ok, %Object{determiner: :a} = object, rest} -> {:ok, {:blocks_one, object}, rest}
      _ -> {:ok, :blocks, rest}
    end
  end

  # 115.1: "becomes the target of a spell".
  defp verb([{:word, "becomes"}, {:word, "the"}, {:word, "target"}, {:word, "of"} | rest]) do
    case rest do
      [
        {:word, "a"},
        {:noun, :spell},
        {:word, "or"},
        {:noun, :ability},
        {:word, "an"},
        {:noun, :opponent},
        {:word, "controls"} | rest
      ] ->
        {:ok, {:becomes_target, {:spell_or_ability, :opponent}}, rest}

      [
        {:word, "a"},
        {:noun, :spell},
        {:word, "or"},
        {:noun, :ability},
        {:word, "you"},
        {:word, "control"} | rest
      ] ->
        {:ok, {:becomes_target, {:spell_or_ability, :you}}, rest}

      [{:word, "an"}, {:noun, :ability}, {:word, "you"}, {:word, "control"} | rest] ->
        {:ok, {:becomes_target, {:ability, :you}}, rest}

      [{:word, "a"}, {:noun, :spell}, {:word, "or"}, {:noun, :ability} | rest] ->
        {:ok, {:becomes_target, :spell_or_ability}, rest}

      # "A spell you control", "an Aura spell", "an instant or sorcery spell".
      [{:word, a} | _] when a in ["a", "an"] ->
        with {:ok, object, left} <- Object.parse(rest),
             {:ok, spell} when spell == :spell or elem(spell, 0) == :spell <-
               Object.requirement(object) do
          case spell do
            {:spell, [_ | _] = filters} -> {:ok, {:becomes_target, {:spell_of, filters}}, left}
            _ -> {:ok, {:becomes_target, :spell}, left}
          end
        else
          _ -> :error
        end

      _ ->
        :error
    end
  end

  # 724.1: "an opponent becomes the monarch".
  defp verb([{:word, w}, {:word, "the"}, {:word, "monarch"} | rest])
       when w in ["becomes", "become"],
       do: {:ok, {:acts, [:becomes_monarch], %{}}, rest}

  # 509.3d: "becomes blocked by a creature", once for each creature blocking it.
  defp verb([{:word, w}, {:word, "blocked"}, {:word, "by"} | rest])
       when w in ["becomes", "become"] do
    case Object.parse(rest) do
      {:ok, %Object{determiner: :a} = object, rest} -> {:ok, {:blocked_by, object}, rest}
      _ -> :error
    end
  end

  # Teamwork: a creature tapped for the additional cost it is.
  defp verb([
         {:word, "becomes"},
         {:word, "tapped"},
         {:word, "to"},
         {:word, "pay"},
         {:word, "a"},
         {:word, "teamwork"},
         {:word, "cost"} | rest
       ]),
       do: {:ok, :tapped_for_teamwork, rest}

  defp verb([{:word, w}, {:word, state} | rest])
       when w in ["becomes", "become"] and state in ["blocked", "tapped", "untapped"],
       do:
         {:ok,
          %{"blocked" => :becomes_blocked, "tapped" => :becomes_tapped}[state] ||
            :becomes_untapped, rest}

  defp verb([
         {:word, w},
         {:word, "unattached"},
         {:word, "from"},
         {:word, "a"},
         {:noun, :permanent} | rest
       ])
       when w in ["becomes", "become"],
       do: {:ok, :becomes_unattached, rest}

  # 701.3a: "becomes attached to a creature".
  defp verb([{:word, w}, {:word, "attached"}, {:word, "to"} | rest])
       when w in ["becomes", "become"] do
    case Object.parse(rest) do
      {:ok, %Object{determiner: :a} = object, rest} -> {:ok, {:becomes_attached, object}, rest}
      _ -> :error
    end
  end

  # 700.4: "leave the battlefield without dying".
  defp verb([{:word, w}, {:word, "the"}, {:word, "battlefield"} | rest])
       when w in ["leaves", "leave"] do
    case rest do
      [{:word, "without"}, {:word, "dying"} | rest] -> {:ok, :leaves_undying, rest}
      rest -> {:ok, :leaves, rest}
    end
  end

  defp verb([
         {:word, w},
         {:word, "put"},
         {:word, "into"},
         {:word, whose},
         {:word, "graveyard"},
         {:word, "from"},
         {:word, "the"},
         {:word, "battlefield"} | rest
       ])
       when w in ["is", "are"] and whose in ["a", "your"],
       do: {:ok, if(whose == "a", do: :put_into_graveyard, else: :put_into_your_graveyard), rest}

  defp verb([
         {:word, w},
         {:word, "exiled"},
         {:word, "from"},
         {:word, "the"},
         {:word, "battlefield"} | rest
       ])
       when w in ["is", "are"],
       do: {:ok, :exiled, rest}

  defp verb([
         {:word, "is"},
         {:word, "returned"},
         {:word, "to"},
         {:word, "its"},
         {:word, "owner's"},
         {:word, "hand"} | rest
       ]),
       do: {:ok, :returned_to_hand, rest}

  # "Whenever one or more noncreature permanents are returned to hand": from the battlefield.
  defp verb([{:word, w}, {:word, "returned"}, {:word, "to"}, {:word, "hand"} | rest])
       when w in ["is", "are"],
       do: {:ok, :returned_to_hand, rest}

  # "Is dealt 3 or more damage".
  defp verb([{:word, w}, {:word, "dealt"}, {:number, n}, {:word, "or"}, {:word, "more"} | rest])
       when w in ["is", "are"] and is_integer(n) do
    with {:ok, {:dealt_damage, kind}, rest} <- verb([{:word, w}, {:word, "dealt"} | rest]),
         do: {:ok, {:dealt_damage, {kind, n}}, rest}
  end

  defp verb([{:word, w}, {:word, "dealt"} | rest]) when w in ["is", "are"] do
    case damage(rest) do
      {kind, [{:word, "damage"} | rest]} -> {:ok, {:dealt_damage, kind}, rest}
      _ -> :error
    end
  end

  # "Deals 5 or more damage to a player".
  defp verb([{:word, w}, {:number, n}, {:word, "or"}, {:word, "more"} | rest])
       when w in ["deals", "deal"] and is_integer(n) do
    with {:ok, {:deals_damage, kind, to}, rest} <- verb([{:word, w} | rest]),
         do: {:ok, {:deals_damage, {kind, n}, to}, rest}
  end

  defp verb([{:word, w} | rest]) when w in ["deals", "deal"] do
    case damage(rest) do
      {kind, [{:word, "damage"} | rest]} ->
        case rest do
          [
            {:word, "to"},
            {:word, "a"},
            {:noun, :player},
            {:word, "or"},
            {:type, :planeswalker} | rest
          ] ->
            {:ok, {:deals_damage, kind, :player_or_planeswalker}, rest}

          [{:word, "to"}, {:word, "a"}, {:noun, :player} | rest] ->
            {:ok, {:deals_damage, kind, :player}, rest}

          # "Damage to a creature equal to that creature's toughness".
          [
            {:word, "to"},
            {:word, "a"},
            {:type, :creature},
            {:word, "equal"},
            {:word, "to"},
            {:word, "that"},
            {:word, "creature's"},
            {:word, "toughness"} | rest
          ] ->
            {:ok, {:deals_damage, kind, :creature_of_that_toughness}, rest}

          # "Deals damage to a Spider".
          [{:word, "to"}, {:word, "a"}, {:subtype, subtype} | rest] ->
            {:ok, {:deals_damage, kind, {:creature, subtype}}, rest}

          [
            {:word, "to"},
            {:number, 1},
            {:word, "or"},
            {:word, "more"},
            {:plural, {:noun, :player}} | rest
          ] ->
            {:ok, {:deals_damage, kind, :player}, rest}

          # With two players, the one there is.
          [
            {:word, "to"},
            {:number, 1},
            {:word, "of"},
            {:word, "your"},
            {:plural, {:noun, :opponent}} | rest
          ] ->
            {:ok, {:deals_damage, kind, :opponent}, rest}

          [{:word, "to"}, {:word, "a"}, {:type, :creature} | rest] ->
            {:ok, {:deals_damage, kind, :creature}, rest}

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

  # "An opponent draws a card except the first one they draw in each of their draw steps".
  defp verb([{:word, w}, {:word, "a"}, {:noun, :card} | rest]) when w in ["draws", "draw"] do
    if List.starts_with?(rest, @but_first_in_draw_step),
      do:
        {:ok, {:draws, %{except: :first_in_draw_step}},
         Enum.drop(rest, length(@but_first_in_draw_step))},
      else: {:ok, {:draws, %{}}, rest}
  end

  # "Whenever an opponent draws their second card each turn" (the second card drawn).
  defp verb([
         {:word, w},
         {:word, whose},
         {:word, ordinal},
         {:noun, :card},
         {:word, each},
         {:word, "turn"} | rest
       ])
       when w in ["draws", "draw"] and whose in ["their", "your"] and
              is_map_key(@ordinals, ordinal) and each == "each",
       do: {:ok, {:draws, %{nth: @ordinals[ordinal]}}, rest}

  defp verb([
         {:word, w},
         {:word, whose},
         {:word, ordinal},
         {:noun, :card},
         {:word, "in"},
         {:word, "a"},
         {:word, "turn"} | rest
       ]),
       do:
         verb([
           {:word, w},
           {:word, whose},
           {:word, ordinal},
           {:noun, :card},
           {:word, "each"},
           {:word, "turn"} | rest
         ])

  # "An opponent gains control of a permanent from you": one its controller until then was you.
  defp verb([
         {:word, w},
         {:word, "control"},
         {:word, "of"},
         {:word, "a"},
         {:noun, :permanent},
         {:word, "from"},
         {:word, "you"} | rest
       ])
       when w in ["gains", "gain"],
       do: {:ok, {:acts, [:gains_control], %{control_from: :you}}, rest}

  # A player's own action: "you gain life", "an opponent loses life", "you scry or
  # surveil", "you gain or lose life during your turn", "for the first time each turn".
  defp verb([{:word, w} | _] = tokens) when is_map_key(@actions, w) do
    with {:ok, events, rest} <- actions(tokens, []),
         {:ok, opts, rest} <- action_times(rest, %{}),
         do: {:ok, {:acts, events, opts}, rest}
  end

  # 702.29a: cycling a card discards it.
  defp verb([{:word, "cycle"}, {:word, "or"}, {:word, "discard"} | rest]),
    do: discarded(rest)

  defp verb([{:word, w} | rest]) when w in ["discards", "discard"], do: discarded(rest)

  defp verb([{:word, "cycle"}, {:word, a}, {:noun, :card} | rest]) when a in ["a", "another"],
    do: {:ok, {:acts, [:cycle], %{}}, rest}

  defp verb([{:word, w}, :self | rest]) when w in ["cycles", "cycle"],
    do: {:ok, :cycles_self, rest}

  # 106.12a, 701.26a: "you tap a nonland permanent for mana", "you tap one or more untapped
  # creatures your opponents control".
  defp verb([{:word, w} | rest]) when w in ["taps", "tap"] do
    case Object.parse(rest) do
      {:ok, object, [{:word, "for"}, {:word, "mana"} | rest]} ->
        {:ok, {:taps_for_mana, object}, rest}

      {:ok, object, rest} ->
        {:ok, {:taps, object}, rest}

      :error ->
        :error
    end
  end

  defp verb([{:word, w}, :self | rest]) when w in ["casts", "cast"],
    do: {:ok, {:casts, :self, %{}}, rest}

  # "You cast your second spell each turn", "their first multicolored spell each turn":
  # the nth spell of that kind they cast this turn.
  defp verb([{:word, w}, {:word, whose}, {:word, ordinal} | rest])
       when w in ["casts", "cast"] and whose in ["your", "their"] and
              is_map_key(@ordinals, ordinal) do
    with {:ok, object, [{:word, "each"}, {:word, "turn"} | rest]} <-
           Object.parse([{:word, "a"} | rest]),
         {:ok, more, rest} <- cast_qualifiers(rest, %{}) do
      {:ok, {:casts, object, Map.put(more, :nth, @ordinals[ordinal])}, rest}
    else
      _ -> :error
    end
  end

  # 707.10: magecraft, "you cast or copy an instant or sorcery spell": the cast, or a copy put
  # on the stack.
  defp verb([{:word, "cast"}, {:word, "or"}, {:word, "copy"} | rest]) do
    with {:ok, object, rest} <- Object.parse(rest),
         do: {:ok, {:casts, object, %{event: :cast_or_copy}}, rest}
  end

  # "You cast a spell during your turn other than your first spell that turn".
  defp verb([{:word, w}, {:word, "a"}, {:noun, :spell}, {:word, "during"} | rest])
       when w in ["casts", "cast"] and
              rest == [
                {:word, "your"},
                {:word, "turn"},
                {:word, "other"},
                {:word, "than"},
                {:word, "your"},
                {:word, "first"},
                {:noun, :spell},
                {:word, "that"},
                {:word, "turn"}
              ] do
    {:ok, any, []} = Object.parse([{:word, "a"}, {:noun, :spell}])
    {:ok, {:casts, any, %{turn: :you, nth: {:over, 1}}}, []}
  end

  defp verb([{:word, w} | rest]) when w in ["casts", "cast"] do
    with {:ok, object, rest} <- Object.parse(rest),
         {:ok, more, rest} <- cast_qualifiers(rest, %{}) do
      # "An Equipment spell or a spell that targets a creature you control": either event.
      with [{:word, "or"}, {:word, a} | _] when a in ["a", "an"] <- rest,
           {:ok, {:casts, other, others}, rest} <- verb([{:word, w} | tl(rest)]) do
        {:ok, {:casts_either, [{object, more}, {other, others}]}, rest}
      else
        _ -> {:ok, {:casts, object, more}, rest}
      end
    end
  end

  # 305.1: "you play a land".
  defp verb([{:word, w} | rest]) when w in ["plays", "play"] do
    with {:ok, object, rest} <- Object.parse(rest), do: {:ok, {:plays, object}, rest}
  end

  defp verb([{:word, w}, :self | rest]) when w in ["sacrifices", "sacrifice"],
    do: {:ok, {:sacrifices, :self}, rest}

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
         {:ok, object, rest} <- counters_object(rest) do
      {:ok, {:puts_counters, kind, object, batch}, rest}
    else
      _ -> :error
    end
  end

  defp verb(_), do: :error

  # What counters are put on: this permanent, or an object.
  defp counters_object([:self | rest]), do: {:ok, :self, rest}
  defp counters_object(tokens), do: Object.parse(tokens)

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

  # "Your library and/or your graveyard".
  defp your_zones([{:word, "your"}, {:word, zone} | rest], acc)
       when zone in ["library", "graveyard"] do
    acc = [if(zone == "library", do: :library, else: :graveyard) | acc]

    case rest do
      [{:word, w} | more] when w in ["and/or", "or"] -> your_zones(more, acc)
      rest -> {:ok, Enum.reverse(acc), rest}
    end
  end

  defp your_zones(_tokens, _acc), do: :error

  defp damage([{:word, "combat"} | rest]), do: {:combat, rest}
  defp damage([{:word, "noncombat"} | rest]), do: {:noncombat, rest}
  defp damage(rest), do: {:any, rest}

  defp unblocked([
         {:word, _attack},
         {:word, "you"},
         {:word, "and"},
         {:word, negative},
         {:word, "blocked"} | rest
       ])
       when negative in ["isn't", "aren't"],
       do: {:ok, :unblocked, rest}

  defp unblocked(_), do: :error

  # "A noncreature, nonland card": of none of those types.
  defp discarded([
         {:word, "a"},
         {:non, {:type, a}},
         :comma,
         {:non, {:type, b}},
         {:noun, :card} | rest
       ]),
       do: {:ok, {:discards, {:each, {:none_of, [a, b]}}}, rest}

  # A card in hand being discarded is never ~ on the battlefield, so "another card" is any.
  defp discarded([{:word, a}, {:noun, :card} | rest]) when a in ["a", "another"],
    do: {:ok, {:discards, :each}, rest}

  # "A nonland card", "a creature card": of that kind.
  # (Or in the plural, in "two or more nonland cards".)
  defp discarded([{:word, "a"}, kind, {:plural, {:noun, :card}} | rest]),
    do: discarded([{:word, "a"}, kind, {:noun, :card} | rest])

  defp discarded([{:word, a}, kind, {:noun, :card} | rest])
       when a in ["a", "an"] and is_tuple(kind) and elem(kind, 0) in [:type, :non] do
    case kind do
      {:type, type} -> {:ok, {:discards, {:each, type}}, rest}
      {:non, {:type, type}} -> {:ok, {:discards, {:each, {:not, type}}}, rest}
      _ -> :error
    end
  end

  # "When you discard this card": seen from wherever it went.
  defp discarded([:self | rest]), do: {:ok, {:discards, :self}, rest}

  defp discarded([{:number, 1}, {:word, "or"}, {:word, "more"}, {:plural, {:noun, :card}} | rest]),
    do: {:ok, {:discards, :one_or_more}, rest}

  defp discarded(_), do: :error

  ## Events: the terms `Doppelgang.Triggers` checks

  # What happens to the object, and how.
  defp object_event(verb) do
    case verb do
      {:enters, nil} ->
        {:ok, :enters, %{}}

      {:enters, :untapped} ->
        {:ok, :enters, %{untapped: true}}

      {:enters, :tapped} ->
        :error

      {:enters, :face_down} ->
        {:ok, :enters, %{face_down: true}}

      {:enters, {:from, zone}} ->
        {:ok, :enters, %{entered_from: zone}}

      {:counters_put, kind} ->
        {:ok, :counters_put, if(kind, do: %{counter: kind}, else: %{})}

      {:counters_reach, kind, n} ->
        {:ok, :counters_put, %{counter: kind, reaching: n}}

      {:counters_removed, kind} ->
        {:ok, :counters_removed, %{counter: kind, last: true}}

      {:attacks_with, object} ->
        attacks_with(object)

      {:dies, under} ->
        {:ok, :dies, %{under: under}}

      {:blocked_by, object} ->
        blocked_by(object)

      # (`blocker` being the other creature of the pair: the one it blocks.)
      {:blocks_one, object} ->
        with {:ok, :blocked_by, opts} <- blocked_by(object), do: {:ok, :blocks_one, opts}

      {:becomes_target, nil} ->
        {:ok, :becomes_target, %{}}

      {:becomes_target, {:spell_of, filters}} ->
        {:ok, :becomes_target, %{by: :spell, spell: filters}}

      {:becomes_target, {by, player}} ->
        {:ok, :becomes_target, %{by: by, player: player}}

      {:becomes_target, by} ->
        {:ok, :becomes_target, %{by: by}}

      {:attacks, how} ->
        {:ok, :attacks, how}

      {state, how} when state in [:becomes_crewed, :becomes_saddled] ->
        {:ok, state, how}

      {:transforms_into, into} ->
        {:ok, :transforms, %{into: into}}

      {:becomes_attached, object} ->
        becomes_attached(object)

      {:becomes_level, n} ->
        {:ok, :becomes_level, %{level: n}}

      :leaves_undying ->
        {:ok, :leaves, %{undying: true}}

      :unblocked ->
        {:ok, :unblocked, %{}}

      :unblocked_attack ->
        {:ok, :unblocked_attack, %{}}

      {:dealt_damage, kind} ->
        {:ok, :dealt_damage, damage(kind, %{})}

      {:deals_damage, kind, nil} ->
        {:ok, :deals_damage, damage(kind, %{})}

      {:deals_damage, kind, {:creature, subtype}} ->
        {:ok, :deals_damage, damage(kind, %{to: :creature, recipient_subtype: subtype})}

      {event, %{} = opts} when event in [:explores, :dealt_excess] ->
        {:ok, event, opts}

      {:exiled, %{crafting: true} = opts} ->
        {:ok, :exiled, opts}

      {:deals_damage, kind, :creature_of_that_toughness} ->
        {:ok, :deals_damage, damage(kind, %{to: :creature, equal_toughness: true})}

      {:deals_damage, kind, to} ->
        {:ok, :deals_damage, damage(kind, %{to: to})}

      verb when is_atom(verb) and verb in @object_verbs ->
        {:ok, verb, %{}}

      _ ->
        :error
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

  # What it's attached to meets the requirement ("that creature" in the effect).
  defp becomes_attached(object) do
    case Object.requirement(object) do
      {:ok, requirement} -> {:ok, :becomes_attached, %{host: requirement}}
      :error -> :error
    end
  end

  defp damage({kind, n}, opts), do: damage(kind, Map.put(opts, :min, n))
  defp damage(:any, opts), do: opts
  defp damage(kind, opts), do: Map.put(opts, :damage, kind)

  defp events(:self, :exploits), do: {:ok, [{:exploits, :self, %{}}]}

  # "One or more permanent cards are put into your graveyard from anywhere", "a creature
  # card leaves your graveyard": cards of those types (`{:cards, types}`).
  defp events({:object, %Object{nouns: nouns} = object}, {kind, opts})
       when kind in [:to_graveyard, :leaves_graveyard, :to_exile] do
    types =
      for group <- nouns do
        case group do
          [{:noun, :card}] -> :any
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

  # "When ~ is put into a graveyard from anywhere": the card, which is there now.
  defp events(:self, {:to_graveyard, opts}), do: {:ok, [{:to_graveyard, :self, opts}]}

  defp events(:self, verb) do
    with {:ok, event, opts} <- object_event(verb), do: {:ok, [{event, :self, opts}]}
  end

  # "Whenever a nontoken creature is put into your graveyard from the battlefield": one you
  # own (400.3).
  defp events({:object, %Object{} = object}, :put_into_your_graveyard),
    do:
      events(
        {:object, %{object | qualifiers: object.qualifiers ++ [{:owner, :you}]}},
        :put_into_graveyard
      )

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

  defp events(:chosen, verb) do
    with {:ok, event, opts} <- object_event(verb), do: {:ok, [{event, :chosen, opts}]}
  end

  # An Aura's or Equipment's: the creature it's attached to (or was, 603.10a).
  defp events(:attached, verb) do
    with {:ok, event, opts} <- object_event(verb), do: {:ok, [{event, :attached, opts}]}
  end

  # 506.4, "whenever you attack": whenever one or more creatures you control attack.
  defp events(:you, :attacks),
    do: {:ok, [{:attacks, {:creature, [{:controller, :you}]}, %{batch: true}}]}

  # "You attack with three or more creatures": at least that many of them attack.
  defp events(:you, {:attacks_with, %Object{determiner: :one_or_more} = object}) do
    opts =
      case object.count do
        {n, :any} -> %{batch: true, at_least: n}
        nil -> %{batch: true}
      end

    with {:ok, requirement} <- Object.requirement(object),
         true <- permanent?(requirement),
         {:ok, [event]} <- controlled(:attacks, requirement, :you, opts) do
      {:ok, [event]}
    else
      _ -> :error
    end
  end

  defp events(:you, :tempted), do: {:ok, [{:tempted, :you, %{}}]}

  defp events(:you, :dealt_combat_damage),
    do: {:ok, [{:dealt_damage, :you, %{damage: :combat, batch: true}}]}

  # "An opponent attacks you with two or more creatures".
  defp events(:opponent, {:attacks_you_with, %Object{count: {n, :any}} = object}) do
    opts = %{batch: true, at_least: n, attacked: :you}

    with {:ok, requirement} <- Object.requirement(object),
         true <- permanent?(requirement),
         do: controlled(:attacks, requirement, :opponent, opts),
         else: (_ -> :error)
  end

  # "An opponent attacks with creatures".
  defp events(:opponent, {:attacks_with, %Object{determiner: nil} = object}) do
    with {:ok, requirement} <- Object.requirement(object),
         true <- permanent?(requirement),
         do: controlled(:attacks, requirement, :opponent, %{batch: true}),
         else: (_ -> :error)
  end

  defp events(:opponents, {:dealt_damage, kind}),
    do: {:ok, [{:dealt_damage, :opponent, damage(kind, %{batch: true})}]}

  # 603.2c: once for all those a spell or ability of theirs taps at once.
  defp events(:you, {:taps, %Object{determiner: d} = object}) when d in [:a, :one_or_more] do
    with {:ok, requirement} <-
           Object.requirement(%{object | adjectives: object.adjectives -- [:untapped]}),
         true <- permanent?(requirement) do
      opts = if d == :a, do: %{by: :you}, else: %{by: :you, batch: true}
      {:ok, [{:tapped_by, requirement, opts}]}
    else
      _ -> :error
    end
  end

  defp events(:you, {:sacrifices, :self}), do: {:ok, [{:sacrifice, :self, %{}}]}
  defp events(:you, {:discards, :self}), do: {:ok, [{:discard, :self, %{}}]}
  defp events(:you, :cycles_self), do: {:ok, [{:cycle, :self, %{}}]}
  defp events(:you, {:casts, :self, more}) when more == %{}, do: {:ok, [{:cast, :self, %{}}]}

  # 701.21a: a player sacrifices only permanents they control.
  defp events(:you, {:plays, %Object{determiner: :a, nouns: [[{:type, :land}]]} = object}) do
    case Object.requirement(%{object | qualifiers: object.qualifiers ++ [{:controller, :you}]}) do
      {:ok, requirement} -> {:ok, [{:play_land, requirement, %{}}]}
      _ -> :error
    end
  end

  defp events(:opponent, {:plays, %Object{determiner: :a, nouns: [[{:type, :land}]]} = object}) do
    object = %{object | qualifiers: object.qualifiers ++ [{:controller, :opponent}]}

    with {:ok, requirement} <- Object.requirement(object),
         do: {:ok, [{:play_land, requirement, %{}}]}
  end

  # "Whenever a player plays a land": "that player" is the one who does.
  defp events(:player, {:plays, %Object{determiner: :a, nouns: [[{:type, :land}]]} = object}) do
    with {:ok, requirement} <- Object.requirement(object),
         do: {:ok, [{:play_land, requirement, %{}}]}
  end

  defp events(who, {:sacrifices, %Object{determiner: determiner} = object})
       when who in [:you, :opponent, :player] and determiner in [:a, :one_or_more] do
    with {:ok, requirement} <- Object.requirement(object),
         true <- permanent?(requirement) do
      # (603.2c: "one or more Foods", once for those sacrificed at once.)
      opts = if determiner == :a, do: %{}, else: %{batch: true}
      controlled(:sacrifice, requirement, who, opts)
    else
      _ -> :error
    end
  end

  defp events(:you, {:creates, %Object{determiner: d} = object}) when d in [:a, :one_or_more] do
    with {:ok, requirement} <- Object.requirement(object),
         true <- permanent?(requirement) do
      controlled(:created, requirement, :you, if(d == :a, do: %{}, else: %{batch: true}))
    else
      _ -> :error
    end
  end

  defp events(:enchanted, verb) do
    with {:ok, events} <- events(:player, verb),
         do:
           {:ok,
            for(
              {event, who, opts} <- events,
              do: {event, who, Map.put(opts, :by_enchanted, true)}
            )}
  end

  defp events(player, verb) when player in [:you, :opponent, :player] do
    case verb do
      # Once for each card drawn (121.2) or discarded.
      {:draws, opts} ->
        {:ok, [{:draw, player, opts}]}

      {:discards, :each} ->
        {:ok, [{:discard, player, %{}}]}

      {:discards, {:each, kind}} ->
        {:ok, [{:discard, player, %{card: kind}}]}

      # 603.2c: once for all the cards discarded at once.
      {:discards, :one_or_more} ->
        {:ok, [{:discard, player, %{batch: true}}]}

      {:dealt_damage, kind} ->
        {:ok, [{:dealt_damage, player, damage(kind, %{})}]}

      {:casts, %Object{determiner: :a} = object, more} ->
        cast(player, object, more)

      {:casts_either, spells} ->
        Enum.reduce_while(spells, {:ok, []}, fn
          {%Object{determiner: :a} = object, more}, {:ok, events} ->
            case cast(player, object, more) do
              {:ok, more_events} -> {:cont, {:ok, events ++ more_events}}
              _ -> {:halt, :error}
            end

          _, _ ->
            {:halt, :error}
        end)

      {:puts_counters, kind, object, batch} ->
        counters_put(player, kind, object, batch)

      {:acts, events, opts} ->
        {:ok, for(e <- events, do: {e, player, opts})}

      _ ->
        :error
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
    batch =
      case {determiner, object.count} do
        # "Whenever two or more creatures attack".
        {:one_or_more, {n, :any}} when n > 1 -> %{batch: true, at_least: n}
        {:one_or_more, _} -> %{batch: true}
        _ -> %{}
      end

    with {:ok, event, opts} <- object_event(verb),
         {:ok, requirement} <- Object.requirement(object),
         true <- permanent?(requirement) do
      {:ok, [{event, requirement, Map.merge(opts, batch)}]}
    else
      _ -> :error
    end
  end

  defp events(_subject, _verb), do: :error

  defp counters_put(player, kind, :self, batch) do
    opts = %{by: player, counter: kind, batch: batch}
    {:ok, [{:counters_put, :self, Map.reject(opts, fn {_, v} -> v in [nil, false] end)}]}
  end

  # "One or more +1/+1 counters on one or more other Heroes you control": once for all of them.
  defp counters_put(player, kind, %Object{determiner: :one_or_more} = object, true),
    do: counters_put(player, kind, %{object | determiner: :a}, :all)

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

  # "Another creature you control or a land you control": one event for either.
  defp permanent?({:any_of, [_ | _] = either}), do: Enum.all?(either, &permanent?/1)
  defp permanent?(_), do: false

  # "Gain or lose life", "scry or surveil": the action words, then "life" if it's life.
  defp actions([{:word, w} | rest], acc) when is_map_key(@actions, w) do
    case rest do
      [:comma, {:word, "or"}, {:word, next} | _] when is_map_key(@actions, next) ->
        actions(Enum.drop(rest, 2), [w | acc])

      [sep, {:word, next} | _]
      when sep in [:comma, {:word, "or"}] and is_map_key(@actions, next) ->
        actions(tl(rest), [w | acc])

      _ ->
        words = Enum.reverse([w | acc])
        events = Enum.map(words, &@actions[&1])

        case {Enum.all?(events, &is_tuple/1), rest} do
          {true, [{:word, "life"} | rest]} -> {:ok, Enum.map(events, &elem(&1, 1)), rest}
          {false, rest} when not is_tuple(hd(events)) -> {:ok, events, rest}
          _ -> :error
        end
    end
  end

  # "For the first time each turn", "for the first time during each of your turns",
  # "during your turn".
  defp action_times(
         [{:word, "for"}, {:word, "the"}, {:word, ordinal}, {:word, "time"} | rest],
         acc
       )
       when is_map_key(@ordinals, ordinal) do
    acc = Map.put(acc, :nth, @ordinals[ordinal])

    case rest do
      [{:word, "each"}, {:word, "turn"} | rest] ->
        action_times(rest, acc)

      [
        {:word, "during"},
        {:word, "each"},
        {:word, "of"},
        {:word, "your"},
        {:word, "turns"} | rest
      ] ->
        action_times(rest, Map.put(acc, :turn, :you))

      _ ->
        :error
    end
  end

  # "You conjure one or more cards": once for all the cards a player conjures at once
  # (603.2c).
  defp action_times(
         [{:number, 1}, {:word, "or"}, {:word, "more"}, {:plural, {:noun, :card}} | rest],
         acc
       ),
       do: action_times(rest, Map.put(acc, :batch, true))

  defp action_times([{:word, "during"}, {:word, "your"}, {:word, "turn"} | rest], acc),
    do: action_times(rest, Map.put(acc, :turn, :you))

  defp action_times(rest, acc), do: {:ok, acc, rest}

  # What's said of a spell after it ("that targets ~", "during your turn", "from exile"):
  # the trigger's opts, and `{:cast_from, zone}` (601.2a), a quality of the spell.
  defp cast_qualifiers([{:word, "that"}, {:word, "targets"}, :self | rest], acc),
    do: cast_qualifiers(rest, Map.put(acc, :targets, :self))

  # "That targets only a single creature you control": nothing else.
  defp cast_qualifiers(
         [
           {:word, "that"},
           {:word, "targets"},
           {:word, "only"},
           {:word, "a"},
           {:word, "single"} | rest
         ],
         acc
       ) do
    with {:ok, object, rest} <- Object.parse([{:word, "a"} | rest]),
         {:ok, requirement} <- Object.requirement(object),
         do: cast_qualifiers(rest, Map.put(acc, :targets, {:only, requirement})),
         else: (_ -> :error)
  end

  # 106.3: "using mana produced by ~".
  defp cast_qualifiers(
         [{:word, "using"}, {:word, "mana"}, {:word, "produced"}, {:word, "by"}, :self | rest],
         acc
       ),
       do: cast_qualifiers(rest, Map.put(acc, :mana_from, :self))

  defp cast_qualifiers([{:word, "during"} | rest] = tokens, acc) do
    case rest do
      [{:word, "an"}, {:word, "opponent's"}, {:word, "turn"} | rest] ->
        cast_qualifiers(rest, Map.put(acc, :turn, :opponents))

      [{:word, "your"}, {:word, "turn"} | rest] ->
        cast_qualifiers(rest, Map.put(acc, :turn, :you))

      [{:word, "their"}, {:word, "turn"} | rest] ->
        cast_qualifiers(rest, Map.put(acc, :turn, :opponents))

      _ ->
        {:ok, acc, tokens}
    end
  end

  defp cast_qualifiers([{:word, "from"} | rest] = tokens, acc) do
    case rest do
      [{:word, "anywhere"}, {:word, "other"}, {:word, "than"}, {:word, w}, {:word, "hand"} | rest]
      when w in ["their", "your"] ->
        cast_qualifiers(rest, Map.put(acc, :not_from, :hand))

      [{:word, "exile"} | rest] ->
        cast_qualifiers(rest, Map.update(acc, :from, [:exile], &[:exile | &1]))

      [{:word, w}, {:word, "hand"} | rest] when w in ["their", "your"] ->
        cast_qualifiers(rest, Map.update(acc, :from, [:hand], &[:hand | &1]))

      _ ->
        {:ok, acc, tokens}
    end
  end

  defp cast_qualifiers(rest, acc), do: {:ok, acc, rest}

  # 603.2: as the spell is cast, by `player`. After "cast", what's named is a spell: "you
  # cast an instant", "an opponent casts an artifact".
  defp cast(player, object, more) do
    {event, more} = Map.pop(more, :event, :cast)
    {from, opts} = Map.pop(more, :from)
    from = for zone <- List.wrap(from), do: {:cast_from, zone}

    requirement =
      case Object.requirement(object) do
        {:ok, :spell} -> {:ok, {:spell, []}}
        {:ok, :creature} -> {:ok, {:spell, [{:types, [:creature]}]}}
        {:ok, {:creature, filters}} -> {:ok, {:spell, [{:types, [:creature]} | filters]}}
        {:ok, {:permanent, filters}} -> {:ok, {:spell, filters}}
        {:ok, {:any_of, [{:spell, _} | _] = kinds}} -> {:ok, {:spell, [{:any_of, spells(kinds)}]}}
        other -> other
      end

    with {:ok, {:spell, filters}} <- requirement,
         {filters, opts} = targeting(filters, opts),
         filters = filters ++ from,
         true <- Enum.all?(filters, &Object.spell_filter?/1) do
      controlled(event, {:spell, filters}, player, opts)
    else
      _ -> :error
    end
  end

  # "A spell that targets one or more permanents": known once its targets are chosen, so what
  # the event asks of the spell cast, not of the spell as it's cast.
  defp targeting(filters, opts) do
    case Enum.split_with(filters, &match?({:targets, _}, &1)) do
      {[{:targets, targeted}], filters} -> {filters, Map.put(opts, :targets, {:any_of, targeted})}
      _ -> {filters, opts}
    end
  end

  defp spells(kinds), do: for(kind <- kinds, match?({:spell, _}, kind), do: elem(kind, 1))

  defp controlled(event, :creature, player, opts),
    do: controlled(event, {:creature, []}, player, opts)

  defp controlled(event, {kind, filters}, player, opts) do
    case player do
      :player -> {:ok, [{event, {kind, filters}, opts}]}
      p -> {:ok, [{event, {kind, filters ++ [{:controller, p}]}, opts}]}
    end
  end
end
