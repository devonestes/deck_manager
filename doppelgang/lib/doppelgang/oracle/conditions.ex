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
                 | "you control" object ("and" object)+
                 | "you control no" object | "you don't control" object   (a/an)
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
                 | "your life total is" ("greater than" | "at least" N "greater than") "your starting life total"
                 | event "this turn"     (`Doppelgang.Oracle.Trigger.happened/1`)
                 | "X is" N "or more"
                 | ("its" | "~'s") ("offspring" | "squad" | "sneak") "cost was paid"
                 | "you control" N "or more creatures with different powers"
                 | "you have" how-many "card(s) in hand"
                 | ("your" | "a") "library has" how-many "card(s) in it"
                 | "you attacked with" N "or more creatures this turn"
                 | "this spell's" | "~'s" "additional cost was paid"
                 | "~ is attached to" object | "enchanted permanent is" object
                 | ("the" | "that") "creature had power" N "or greater"
                 | "the exiled card is" ("a" | "an") type "card"
                 | "that spell's mana value is" N "or less"
                 | "~ doesn't have" keyword | "~ is" colour | "~ is" ("a" | "an") subtype | ("~ is" | "it's") ("tapped" | "untapped" | "saddled" | "modified" | "attacking") | "saddled"
                 | "it doesn't have" ("a" | "an") counter "on it"
                 | "you controlled" object "as you cast ~"
                 | "its mana value is less than or equal to" quantity
                 | "it has mana value less than" quantity
                 | "you have exactly" N "cards in hand"
                 | "this is the" nth "time this ability has resolved this turn" | "it's the" nth "time"
                 | "it's your first, second, or third turn of the game"
                 | "it attacked this turn"
                 | a fixed phrase ("you're the monarch", "it's your turn", ...)

  `read/1` gives the term `Doppelgang.Condition.holds?/4` checks (see there),
  or :error.
  """

  alias Doppelgang.Oracle.{Lexer, Object, Quantity, Trigger}

  # Optional additional costs whose payment a permanent remembers (`Object.paid`).
  @states %{
    "tapped" => :tapped,
    "untapped" => :untapped,
    "saddled" => :saddled,
    "solved" => :solved,
    "suspected" => :suspected,
    "renowned" => :renowned,
    "monstrous" => :monstrous,
    "attacking" => :attacking,
    "modified" => :modified,
    "prepared" => :prepared
  }

  @paid_costs %{
    "offspring" => :offspring,
    "squad" => :squad,
    "sneak" => :sneak,
    "surge" => :surge,
    "prowl" => :prowl,
    "freerunning" => :freerunning,
    "mayhem" => :mayhem
  }

  @ordinals %{"first" => 1, "second" => 2, "third" => 3, "fourth" => 4, "fifth" => 5}

  # Conditions said in one way only, as tokens.
  @fixed [
           {"you're the monarch", :monarch},
           # 603.4: of a creature as it enters, or of those that did.
           {"it wasn't cast or no mana was spent to cast it",
            {:any_of, [{:not, :cast}, :nothing_spent_on]}},
           {"none of them were cast or no mana was spent to cast them", :subjects_unpaid},
           {"~'s power is exactly 20",
            {:source_is, {:fits, [{:min_power, 20}, {:max_power, 20}]}}},
           # "~ or another artifact", ~ being one.
           {"~ or another artifact entered the battlefield under your control this turn",
            {:happened,
             [{:enters, {:permanent, [{:types, [:artifact]}, {:controller, :you}]}, %{}}], 1}},
           {"a player has one or fewer cards in hand",
            {:any_of, [{:hand_between, 0, 1}, {:opponent_hand_at_most, 1}]}},
           {"red sources you controlled dealt 4 or more noncombat damage this turn",
            {:sources_dealt_at_least, :R, 4}},
           # 506.1.
           {"it's your combat phase", {:all_of, [:in_combat, :your_turn]}},
           {"~ is saddled", {:source_is, :saddled}},
           {"an opponent searched their library this turn",
            {:happened, [{:search, :opponent, %{}}], 1}},
           {"~ doesn't have a flying counter on it", {:not, {:counters_at_least, :flying, 1}}},
           {"a land card was milled this way", {:milled_any, :land}},
           {"a creature card was milled this way", {:milled_any, :creature}},
           {"you have the initiative", :initiative},
           {"you've completed a dungeon", :completed_dungeon},
           # 603.4: said of the land whose playing triggered the ability.
           {"it wasn't the first land you played this turn",
            {:happened,
             [{:play_land, {:permanent, [{:types, [:land]}, {:controller, :you}]}, %{}}], 2}},
           {"you have a full party", :full_party},
           {"there is no monarch", {:monarch_is, :nobody}},
           {"an opponent is the monarch", {:monarch_is, :opponent}},
           {"defending player is the monarch", {:monarch_is, :opponent}},
           # 903: nobody here has a commander.
           {"you control your commander", {:control, {:permanent, [:commander]}}},
           {"it's neither day nor night", {:day_night, nil}},
           {"it's night", {:day_night, :night}},
           {"it's day", {:day_night, :day}},
           {"you win the flip", {:flip, :won}},
           {"you lose the flip", {:flip, :lost}},
           # 701.30d.
           {"you win", {:clash, :won}},
           # 702.138: cast for its escape cost.
           {"it escaped", {:paid, :escape}},
           {"you have the city's blessing", :blessing},
           {"you have an enduring story", {:player_has, :enduring_story}},
           {"it's your turn", :your_turn},
           {"it's not your turn", {:not, :your_turn}},
           {"~ is the first spell you've cast this game", :first_spell_this_game},
           {"you didn't cast it from your hand", :subject_not_cast_from_hand},
           # Of the permanent the spell became, or the spell as it resolves.
           {"you cast it from your hand", {:source_is, {:cast_from, :hand}}},
           # What an effect is about (`Doppelgang.Oracle` says which target that is).
           {"the gift was promised", :gifted},
           {"the gift wasn't promised", {:not, :gifted}},
           {"you gained and lost life this turn",
            {:all_of,
             [
               {:happened, [{:gain_life, :you, %{}}], 1},
               {:happened, [{:lose_life, :you, %{}}], 1}
             ]}},
           {"an opponent has more life than you", :opponent_has_more_life},
           {"you control that creature", {:it, :now, {:controller, :you}}},
           {"an opponent controls that creature", {:it, :now, {:controller, :opponent}}},
           {"a spell was warped this turn", :warped_this_turn},
           {"you descended this turn", :descended_this_turn},
           {"it's the first end step of the turn", :first_end_step},
           {"it's the first combat phase of the turn", :first_combat_phase},
           {"it attacked this turn", {:source_is, :attacked}},
           {"you cast ~ during your main phase", :cast_in_your_main_phase},
           {"you cast ~", :cast},
           # 702.188, 702.187: cast for that cost.
           {"~ was cast using web-slinging", {:paid, :web_slinging}},
           {"they were cast using web-slinging", {:paid, :web_slinging}},
           {"it was cast from your graveyard", {:source_is, {:cast_from, :graveyard}}},
           {"~ was cast", :cast},
           {"it was cast", :cast},
           # 305.1, 601.2a.
           {"you've played a land or cast a spell this turn from anywhere other than your hand",
            {:any_of,
             [
               {:happened, [{:cast, {:spell, [controller: :you]}, %{not_from: :hand}}], 1},
               {:happened,
                [
                  {:play_land, {:permanent, [types: [:land], controller: :you]},
                   %{not_from: :hand}}
                ], 1}
             ]}},
           {"you lost life this way", {:x_at_least, 1}},
           # 601.2h: of the spell that triggered the ability.
           {"the amount of mana spent to cast it was less than its mana value", :underpaid},
           {"mana from a Treasure was spent to cast it", {:treasure_mana_spent, 1}},
           {"three or more mana from creatures was spent to cast it", {:creature_mana_spent, 3}},
           {"no spells were cast last turn",
            {:not, {:last_turn, [{:cast, {:spell, []}, %{}}], 1}}},
           {"a player cast two or more spells last turn", {:player_cast_last_turn, 2}},
           {"you've cast both a creature spell and a noncreature spell this turn",
            {:all_of,
             [
               {:happened, [{:cast, {:spell, [{:types, [:creature]}, {:controller, :you}]}, %{}}],
                1},
               {:happened,
                [{:cast, {:spell, [{:not_type, :creature}, {:controller, :you}]}, %{}}], 1}
             ]}},
           {"no creatures are on the battlefield", :no_creatures},
           {"you have the most life or are tied for most life", {:most_life, :you}},
           {"you control the creature with the greatest power or tied for the greatest power",
            :greatest_power},
           {"it has the greatest power or is tied for greatest power among creatures on the battlefield",
            :subject_greatest_power},
           # 702.100a: of the creature that triggered the ability.
           {"it has greater power or toughness than ~", :evolve},
           {"one or more +1/+1 counters are moved this way", {:x_at_least, 1}},
           # (Itself, cast this turn too, and another.)
           {"you've cast another instant or sorcery spell this turn",
            {:happened,
             [{:cast, {:spell, [{:types, [:instant, :sorcery]}, {:controller, :you}]}, %{}}], 2}},
           {"there is an instant card and a sorcery card in your graveyard",
            {:all_of,
             [{:graveyard_at_least, 1, [:instant]}, {:graveyard_at_least, 1, [:sorcery]}]}},
           {"an opponent controls more creatures than you",
            {:opponent_controls_more, {:creature, []}}},
           {"an opponent controls more lands than you",
            {:opponent_controls_more, {:permanent, [{:types, [:land]}]}}},
           {"the amount of mana spent to cast that spell was less than its mana value",
            :underpaid},
           {"an opponent has more cards in hand than you", :opponent_has_more_cards},
           {"you have seven or more cards in your hand", {:hand_between, 7, :infinity}},
           {"you draw one or more cards this way", {:happened_this_way, [{:draw, :you, %{}}], 1}},
           {"one or more cards were put into exile this turn", :card_exiled_this_turn},
           {"~ dealt damage to another creature this turn",
            {:happened, [{:deals_damage, :self, %{to: :creature}}], 1}},
           # 603.10a: of a creature that died, as it last existed.
           {"it had counters on it", :had_counters},
           {"you have max speed", :max_speed},
           {"it's not their turn", :not_their_turn},
           {"it hasn't dealt damage yet", {:not, {:source_is, :dealt_damage}}},
           {"it's the first time counters have been put on that creature this turn",
            :first_counters_this_turn},
           {"it was a creature", :was_creature},
           {"it wasn't blocking", {:not, :blocking}},
           {"it was attacking", :was_attacking},
           {"you cast it", :cast},
           # 601.2a, 603.6a: of what the ability triggered on.
           {"they entered or were cast from a graveyard", :subject_from_graveyard},
           {"one or more of them entered from exile or was cast from exile",
            {:subjects_from, :exile}},
           {"no mana was spent to cast it", :nothing_spent_on},
           {"{C} was spent to cast it", {:colour_spent_on, :C}},
           {"{C} wasn't spent to cast it", {:not, {:colour_spent_on, :C}}},
           {"it entered from your graveyard or you cast it from your graveyard",
            {:subject_from_graveyard, :yours}},
           # 505.1a.
           {"it isn't your main phase", {:not, :your_main_phase}},
           {"it's your main phase", :your_main_phase},
           # 509.1a, 506.4a.
           {"a creature is attacking you", {:attacking_you_at_least, 1}},
           # 701.65-67, 702.189.
           {"you've done all four this turn",
            {:all_of,
             for(
               bend <- [:waterbend, :earthbend, :firebend, :airbend],
               do: {:happened, [{bend, :you, %{}}], 1}
             )}}
         ]
         |> Enum.map(fn {text, term} -> {Lexer.lex(text), term} end)

  @doc "The condition `text` (or tokens) is, all of it, or :error."
  @spec read(String.t() | [Lexer.token()]) :: {:ok, term()} | :error
  def read(text) when is_binary(text), do: read(Lexer.lex(text))

  # "You don't control another Dinosaur".
  def read([{:word, "you"}, {:word, "don't"}, {:word, "control"}, {:word, "another"} | rest]) do
    with {:ok, condition} <-
           read([{:word, "you"}, {:word, "control"}, {:word, "another"} | rest]),
         do: {:ok, {:not, condition}}
  end

  # 110.4a: "there are four or more permanent types among cards in your graveyard".
  def read([
        {:word, "there"},
        {:word, "are"},
        {:number, n},
        {:word, "or"},
        {:word, "more"},
        {:noun, :permanent} | rest
      ]) do
    if rest == Lexer.lex("types among cards in your graveyard"),
      do: {:ok, {:graveyard_permanent_types_at_least, n}},
      else:
        read_other([
          {:word, "there"},
          {:word, "are"},
          {:number, n},
          {:word, "or"},
          {:word, "more"},
          {:noun, :permanent} | rest
        ])
  end

  # "The number of other Caves you control plus the number of Cave cards in your graveyard is three
  # or greater".
  def read([
        {:word, "the"},
        {:word, "number"},
        {:word, "of"},
        {:word, "other"},
        {:plural, {:subtype, s}} | rest
      ]) do
    with [
           {:word, "you"},
           {:word, "control"},
           {:word, "plus"},
           {:word, "the"},
           {:word, "number"},
           {:word, "of"},
           {:subtype, ^s} | rest
         ] <- rest,
         [
           {:plural, {:noun, :card}},
           {:word, "in"},
           {:word, "your"},
           {:word, "graveyard"},
           {:word, "is"},
           {:number, n},
           {:word, "or"},
           {:word, "greater"}
         ] <- rest do
      {:ok, {:others_and_in_graveyard, s, n}}
    else
      _ -> :error
    end
  end

  def read(tokens), do: read_other(tokens)

  defp read_other(tokens) do
    # 500.7: "... and haven't begun an extra turn this game".
    begun = Lexer.lex("and haven't begun an extra turn this game")

    case Enum.split(tokens, -length(begun)) do
      {[_ | _] = first, ^begun} ->
        with {:ok, condition} <- read(first),
             do: {:ok, {:all_of, [condition, {:not, :begun_extra_turn}]}}

      _ ->
        case parse(tokens) do
          {:ok, condition, []} -> {:ok, condition}
          {:ok, first, [{:word, "and"} | more]} -> both_of(first, more)
          _ -> either_of(tokens)
        end
    end
  end

  # (See `clause_of/1`: "there are two or more unlocked doors among Rooms you control".)
  @unlocked [
    {Lexer.lex("unlocked doors among Rooms you control"), :all},
    {Lexer.lex("different names among unlocked doors of Rooms you control"), :names}
  ]

  defp first_kinds(tokens, acc) do
    with {:ok, object, rest} <- Object.parse([{:word, "a"} | tokens]),
         {:ok, {:spell, filters}} <- Object.requirement(%{object | other: false}) do
      acc = [if(object.other, do: filters ++ [:another], else: filters) | acc]

      case rest do
        [:comma, {:word, "or"}, {:word, "the"}, {:word, "first"} | more] -> first_kinds(more, acc)
        [:comma, {:word, "the"}, {:word, "first"} | more] -> first_kinds(more, acc)
        _ -> {:ok, Enum.reverse(acc), rest}
      end
    end
  end

  # "Three or more Lesson cards in your graveyard".
  defp in_graveyard(n, tokens) do
    with {what, [{:word, "in"}, {:word, "your"}, {:word, "graveyard"} = there | rest]} <-
           Enum.split_while(tokens, &(&1 != {:word, "in"})),
         from = [{:word, "from"}, {:word, "your"}, there],
         {:ok, object, []} <- Object.parse(what ++ from),
         {:ok, requirement} <- Object.requirement(object),
         filters when filters != nil <- graveyard_filters(requirement) do
      {:ok, {:graveyard_has, n, filters}, rest}
    else
      _ -> nil
    end
  end

  # "There is an Elf card in your graveyard and ~ has a -1/-1 counter on it."
  defp both_of(first, more) do
    with {:ok, second} <- read(more), do: {:ok, {:all_of, [first, second]}}
  end

  # "You control a land creature or a land entered the battlefield under your control this turn":
  # cut at the first "or" with a condition on each side of it.
  defp either_of(tokens) do
    at = for {{:word, "or"}, i} <- Enum.with_index(tokens), do: i

    Enum.find_value(at, :error, fn i ->
      {first, [_ | second]} = Enum.split(tokens, i)

      with {:ok, first, []} <- parse(first), {:ok, second} <- read(second) do
        {:ok, {:any_of, [first, second]}}
      else
        _ -> nil
      end
    end)
  end

  @doc "The condition at the start of `tokens`, and the tokens after it."
  @spec parse([Lexer.token()]) :: {:ok, term(), [Lexer.token()]} | :error
  def parse(tokens) do
    with {:ok, first, rest} <- clause(tokens) do
      case rest do
        [{:word, "or"} | more] ->
          # "~ entered this turn or if you control a basic land".
          more = if match?([{:word, "if"} | _], more), do: tl(more), else: more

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

  # 709.5: "there are two or more unlocked doors among Rooms you control", "... eight or more
  # different names among unlocked doors of Rooms you control"; 607.2a: "... three or more cards
  # exiled with ~".
  defp doors_or_exiled([
         {:word, "there"},
         {:word, "are"},
         {:number, n},
         {:word, "or"},
         {:word, "more"} | rest
       ])
       when is_integer(n) do
    exiled = [{:plural, {:noun, :card}}, {:word, "exiled"}, {:word, "with"}, :self]

    case Enum.find(@unlocked, fn {words, _} -> List.starts_with?(rest, words) end) do
      {words, which} ->
        {:ok, {:unlocked_doors_at_least, n, which}, Enum.drop(rest, length(words))}

      nil ->
        if List.starts_with?(rest, exiled),
          do: {:ok, {:exiled_with_at_least, n}, Enum.drop(rest, 4)}
    end
  end

  defp doors_or_exiled(_tokens), do: nil

  # "It's the first instant spell, the first sorcery spell, or the first Otter spell other than ~
  # you've cast this turn": of the spell that triggered the ability.
  defp first_of([{:word, "it's"}, {:word, "the"}, {:word, "first"} | rest]) do
    with {:ok, kinds,
          [{:word, "you've"}, {:word, "cast"}, {:word, "this"}, {:word, "turn"} | rest]} <-
           first_kinds(rest, []),
         do: {:ok, {:first_cast_of, kinds}, rest},
         else: (_ -> nil)
  end

  defp first_of(_tokens), do: nil

  defp shared_attribute([{:word, "color"} | rest]), do: {:ok, :colour, rest}
  defp shared_attribute([{:noun, :card}, {:word, "type"} | rest]), do: {:ok, :card_type, rest}
  defp shared_attribute(_), do: :error

  defp graveyard_filters({:card_in_your_graveyard, filters}), do: typed(filters)
  defp graveyard_filters({:card_in_your_graveyard, types, more}), do: typed(types) ++ more
  defp graveyard_filters(:creature_card_in_your_graveyard), do: [{:types, [:creature]}]
  defp graveyard_filters(_), do: nil

  defp typed(:any), do: []

  # (One of these: "a creature or Lesson card".)
  defp typed(types) do
    {plain, others} = Enum.split_with(types, &(is_atom(&1) and &1 != :permanent))

    case if(plain == [], do: [], else: [{:types, plain}]) ++ others do
      [_, _ | _] = several -> [{:any_of, Enum.map(several, &[&1])}]
      one -> one
    end
  end

  defp clause([{:word, "there's"} | rest]), do: clause([{:word, "there"}, {:word, "is"} | rest])

  # 106.4: "you have six or more unspent mana".
  defp clause([
         {:word, "you"},
         {:word, "have"},
         {:number, n},
         {:word, "or"},
         {:word, "more"},
         {:word, "unspent"},
         {:word, "mana"} | rest
       ])
       when is_integer(n),
       do: {:ok, {:unspent_mana_at_least, n}, rest}

  defp clause(tokens) do
    Enum.find_value(@fixed, fn {prefix, term} ->
      if List.starts_with?(tokens, prefix),
        do: {:ok, term, Enum.drop(tokens, length(prefix))}
    end) || this_turn(tokens) || last_turn(tokens) || this_way(tokens) || is_state(tokens) ||
      same_name(tokens) || doors_or_exiled(tokens) || first_of(tokens) ||
      clause_of(tokens)
  end

  # "~ isn't a creature", "it's not a token", "it's on the battlefield": the source is that, or
  # `{:it_is, state}` for "it", which is the source only if the words before are about it
  # (`Doppelgang.Oracle` knows).
  defp is_state([it, {:word, w} | rest]) when it in [:self, {:word, "it"}] do
    case {w, rest} do
      {"isn't", rest} -> state(it, true, rest)
      {"is", [{:word, "not"} | rest]} -> state(it, true, rest)
      {"is", rest} -> state(it, false, rest)
      _ -> nil
    end
  end

  defp is_state([{:word, "it's"} | rest]), do: is_state([{:word, "it"}, {:word, "is"} | rest])
  defp is_state(_tokens), do: nil

  defp state(it, negated?, tokens) do
    {state, rest} =
      case tokens do
        [{:word, "a"}, {:type, :creature} | rest] -> {:creature, rest}
        [{:word, "a"}, {:noun, :token} | rest] -> {:token, rest}
        [{:word, "on"}, {:word, "the"}, {:word, "battlefield"} | rest] -> {:on_battlefield, rest}
        [{:word, "equipped"} | rest] -> {{:fits, [:equipped]}, rest}
        [{:word, "suspected"} | rest] -> {:suspected, rest}
        _ -> {nil, tokens}
      end

    term = {if(it == :self, do: :source_is, else: :it_is), state}
    if state, do: {:ok, if(negated?, do: {:not, term}, else: term), rest}
  end

  # "You control eight or more artifacts with the same name as one another".
  defp same_name([
         {:word, "you"},
         {:word, "control"},
         {:number, n},
         {:word, "or"},
         {:word, "more"} | rest
       ]) do
    same =
      [{:word, "with"}, {:word, "the"}, {:word, "same"}, {:word, "name"}, {:word, "as"}] ++
        Lexer.lex("one another")

    with {:ok, object, more} <- Object.parse(rest),
         true <- is_integer(n) and List.starts_with?(more, same),
         {:ok, requirement} <- Object.requirement(object) do
      {:ok, {:control_same_name, n, requirement}, Enum.drop(more, length(same))}
    else
      _ -> nil
    end
  end

  defp same_name(_tokens), do: nil

  # "A creature died this turn", "you've cast two or more spells this turn", "you haven't
  # attacked this turn", "a nonland permanent left the battlefield this turn": events
  # (`Doppelgang.Oracle.Trigger`) that happened this turn, `{:happened, events, n}` (one of
  # them, n times or more).
  defp this_turn(tokens) do
    with i when i != nil <- this_turn_at(tokens, 0),
         {:ok, events, negated, n} <- Trigger.happened(Enum.take(tokens, i)),
         # ("You attacked with three or more creatures": counted at once, `clause_of/1`.)
         false <-
           n > 1 and match?([{:attacks, _, _}], events) and
             match?({:word, "you" <> _}, hd(tokens)) do
      term = {:happened, events, n}
      {:ok, if(negated, do: {:not, term}, else: term), Enum.drop(tokens, i + 2)}
    else
      _ -> nil
    end
  end

  # "An opponent was dealt noncombat damage last turn": in the turn before this one.
  defp last_turn(tokens) do
    with {event, [{:word, "last"}, {:word, "turn"} | rest]} <-
           Enum.split_while(tokens, &(&1 != {:word, "last"})),
         {:ok, events, negated, n} <- Trigger.happened(event) do
      term = {:last_turn, events, n}
      {:ok, if(negated, do: {:not, term}, else: term), rest}
    else
      _ -> nil
    end
  end

  # "You sacrificed a creature this way": events since the spell or ability began to resolve,
  # `{:happened_this_way, events, n}`.
  defp this_way(tokens) do
    with i when i != nil <- Enum.find_index(tokens, &(&1 == {:word, "this"})),
         [{:word, "this"}, {:word, "way"} | rest] <- Enum.drop(tokens, i),
         {:ok, [{event, _, _} | _] = events, negated, n} when event in [:sacrifice, :discard] <-
           Trigger.happened(Enum.take(tokens, i)) do
      term = {:happened_this_way, events, n}
      {:ok, if(negated, do: {:not, term}, else: term), rest}
    else
      _ -> nil
    end
  end

  defp this_turn_at([{:word, "this"}, {:word, "turn"} | _], i), do: i
  defp this_turn_at([_ | rest], i), do: this_turn_at(rest, i + 1)
  defp this_turn_at([], _i), do: nil

  # 301.5: "you control another creature with a Communicator attached to it".
  defp clause_of([
         {:word, "you"},
         {:word, "control"},
         {:word, "another"},
         {:type, :creature},
         {:word, "with"},
         {:word, "a"},
         {:subtype, subtype},
         {:word, "attached"},
         {:word, "to"},
         {:word, "it"} | rest
       ]),
       do:
         {:ok,
          {:control, {:creature, [:another, {:controller, :you}, {:with_attached, subtype}]}},
          rest}

  # "You control a prime number of lands."
  defp clause_of([
         {:word, "you"},
         {:word, "control"},
         {:word, "a"},
         {:word, "prime"},
         {:word, "number"},
         {:word, "of"} | rest
       ]) do
    with {:ok, %Object{determiner: nil} = object, rest} <- Object.parse(rest),
         {:ok, requirement} <- Object.requirement(object),
         do: {:ok, {:control_prime, requirement}, rest},
         else: (_ -> :error)
  end

  # "Creatures you control have total power 10 or greater".
  defp clause_of([
         {:plural, {:type, :creature}},
         {:word, "you"},
         {:word, "control"},
         {:word, "have"},
         {:word, "total"},
         {:word, "power"},
         {:number, n},
         {:word, "or"},
         {:word, "greater"} | rest
       ])
       when is_integer(n),
       do: {:ok, {:total_power_at_least, n}, rest}

  # Of the player whose turn it is, or with two players the opponent: "that player has one or fewer
  # cards in hand", "an opponent has ...".
  defp clause_of([
         {:word, a},
         {:noun, who},
         {:word, "has"},
         {:number, n},
         {:word, "or"},
         {:word, "fewer"},
         {:plural, {:noun, :card}},
         {:word, "in"},
         {:word, "hand"} | rest
       ])
       when {a, who} in [{"that", :player}, {"an", :opponent}] and is_integer(n),
       do: {:ok, {:opponent_hand_at_most, n}, rest}

  # "That creature's power is 2 or less": of what the effect is about.
  defp clause_of([
         {:word, "that"},
         {:word, "creature's"},
         {:word, "power"},
         {:word, "is"},
         {:number, n},
         {:word, "or"},
         {:word, way} | rest
       ])
       when is_integer(n) and way in ["less", "greater"],
       do: {:ok, {:it, :now, {if(way == "less", do: :max_power, else: :min_power), n}}, rest}

  # "A player has 13 or less life": any player.
  defp clause_of([
         {:word, "a"},
         {:noun, :player},
         {:word, "has"},
         {:number, n},
         {:word, "or"},
         {:word, "less"},
         {:word, "life"} | rest
       ])
       when is_integer(n),
       do: {:ok, {:any_of, [{:life_at_most, n}, {:opponent_life_at_most, n}]}, rest}

  # 103.4: "you have at least 7 life more than your starting life total".
  defp clause_of([
         {:word, "you"},
         {:word, "have"},
         {:word, "at"},
         {:word, "least"},
         {:number, n},
         {:word, "life"},
         {:word, "more"},
         {:word, "than"},
         {:word, "your"},
         {:word, "starting"},
         {:word, "life"},
         {:word, "total"} | rest
       ])
       when is_integer(n),
       do: {:ok, {:life_above_starting, n}, rest}

  # "Defending player controls no Glimmer creatures": with two players, the opponent.
  defp clause_of([
         {:word, "defending"},
         {:noun, :player},
         {:word, "controls"},
         {:word, "no"} | rest
       ]) do
    with {:ok, %Object{determiner: nil} = object, rest} <- Object.parse(rest),
         {:ok, requirement} <- Object.requirement(object),
         do: {:ok, {:not, {:opponent_controls, requirement}}, rest},
         else: (_ -> :error)
  end

  # 607.2a, 205.2a.
  defp clause_of([
         {:word, "all"},
         {:plural, {:noun, :card}},
         {:word, "exiled"},
         {:word, "with"},
         :self,
         {:word, "share"},
         {:word, "a"},
         {:noun, :card},
         {:word, "type"} | rest
       ]),
       do: {:ok, :exiled_share_type, rest}

  # "They're not a token", "they were a creature", of a card about several characters: ~.
  defp clause_of([
         {:word, "they're"},
         {:word, "not"},
         {:word, "a"},
         {:noun, :token} | rest
       ]),
       do: {:ok, {:not, {:source_is, :token}}, rest}

  defp clause_of([{:word, "they"}, {:word, "were"}, {:word, "a"}, {:type, :creature} | rest]),
    do: {:ok, :was_creature, rest}

  # "It's a Saga spell", the spell that triggered the ability.
  defp clause_of([{:word, "it's"}, {:word, "a"}, {:subtype, subtype}, {:noun, :spell} | rest]),
    do: {:ok, {:target_fits, :now, :subject, [{:subtype, subtype}]}, rest}

  # "You draw three or more cards this way".
  defp clause_of([
         {:word, "you"},
         {:word, "draw"},
         {:number, n},
         {:word, "or"},
         {:word, "more"},
         {:plural, {:noun, :card}},
         {:word, "this"},
         {:word, "way"} | rest
       ])
       when is_integer(n),
       do: {:ok, {:happened_this_way, [{:draw, :you, %{}}], n}, rest}

  # "Creatures you control have total toughness 10 or greater".
  defp clause_of([
         {:plural, {:type, :creature}},
         {:word, "you"},
         {:word, "control"},
         {:word, "have"},
         {:word, "total"},
         {:word, "toughness"},
         {:number, n},
         {:word, "or"},
         {:word, "greater"} | rest
       ])
       when is_integer(n),
       do: {:ok, {:total_toughness_at_least, n}, rest}

  # 122.1: "there are three or more different kinds of counters among creatures you control".
  defp clause_of([
         {:word, "there"},
         {:word, "are"},
         {:number, n},
         {:word, "or"},
         {:word, "more"},
         {:word, "different"},
         {:word, "kinds"},
         {:word, "of"},
         {:word, "counters"},
         {:word, "among"} | rest
       ])
       when is_integer(n) do
    with {:ok, %Object{determiner: nil} = object, rest} <- Object.parse(rest),
         {:ok, requirement} <- Object.requirement(object),
         do: {:ok, {:counter_kinds_at_least, n, requirement}, rest},
         else: (_ -> :error)
  end

  # 701.4: "if a Dragon was beheld", as the spell's optional additional cost.
  defp clause_of([{:word, "a"}, {:subtype, _}, {:word, "was"}, {:word, "beheld"} | rest]),
    do: {:ok, {:paid, :additional}, rest}

  # "There are seven or more cards in exile".
  defp clause_of([
         {:word, "there"},
         {:word, "are"},
         {:number, n},
         {:word, "or"},
         {:word, "more"},
         {:plural, {:noun, :card}},
         {:word, "in"},
         {:word, "exile"} | rest
       ])
       when is_integer(n),
       do: {:ok, {:exile_at_least, n}, rest}

  # "A Pirate and a Vehicle attacked this combat".
  defp clause_of([
         {:word, "a"},
         {:subtype, a},
         {:word, "and"},
         {:word, "a"},
         {:subtype, b},
         {:word, "attacked"},
         {:word, "this"},
         {:word, "combat"} | rest
       ]) do
    each = for s <- [a, b], do: {:permanent, [{:subtype, s}, {:controller, :you}]}
    {:ok, {:attacking_each, each}, rest}
  end

  # "You gained 3 or more life this turn", "you've gained ...".
  defp clause_of([
         {:word, you},
         {:word, _gained} = gained,
         {:number, n},
         {:word, "or"},
         {:word, "more"},
         {:word, "life"},
         {:word, "this"},
         {:word, "turn"} | rest
       ])
       when you in ["you", "you've"] and gained == {:word, "gained"} and is_integer(n),
       do: {:ok, {:life_gained_at_least, n}, rest}

  # "A player controls no creatures".
  defp clause_of([
         {:word, "a"},
         {:noun, :player},
         {:word, "controls"},
         {:word, "no"} | rest
       ]) do
    with {:ok, %Object{determiner: nil} = object, rest} <- Object.parse(rest),
         {:ok, requirement} <- Object.requirement(object) do
      yours = {:not, {:control, requirement}}
      {:ok, {:any_of, [yours, {:not, {:opponent_controls, 1, requirement}}]}, rest}
    else
      _ -> :error
    end
  end

  # 508.1b: "a creature is attacking you".
  defp clause_of([
         {:word, "a"},
         {:type, :creature},
         {:word, "is"},
         {:word, "attacking"},
         {:word, "you"} | rest
       ]),
       do: {:ok, {:attacking_you_at_least, 1}, rest}

  # "A permanent was returned to your hand from the battlefield this turn".
  defp clause_of([
         {:word, "a"},
         {:noun, :permanent},
         {:word, "was"},
         {:word, "returned"},
         {:word, "to"},
         {:word, "your"},
         {:word, "hand"},
         {:word, "from"},
         {:word, "the"},
         {:word, "battlefield"},
         {:word, "this"},
         {:word, "turn"} | rest
       ]),
       do: {:ok, {:happened, [{:returned_to_hand, {:permanent, [{:owner, :you}]}, %{}}], 1}, rest}

  # "Your life total is 0 or less".
  defp clause_of([
         {:word, "your"},
         {:word, "life"},
         {:word, "total"},
         {:word, "is"},
         {:number, n},
         {:word, "or"},
         {:word, "less"} | rest
       ])
       when is_integer(n),
       do: {:ok, {:life_at_most, n}, rest}

  # "Your devotion to red is less than five" (700.5).
  defp clause_of([{:word, "your"}, {:word, "devotion"} | _] = tokens) do
    with {:ok, {:devotion, _} = devotion, [{:word, "is"} | rest]} <- Quantity.parse(tokens) do
      case rest do
        [{:word, "less"}, {:word, "than"}, {:number, n} | rest] when is_integer(n) ->
          {:ok, {:not, {:devotion_at_least, elem(devotion, 1), n}}, rest}

        [{:number, n}, {:word, "or"}, {:word, "greater"} | rest] when is_integer(n) ->
          {:ok, {:devotion_at_least, elem(devotion, 1), n}, rest}

        _ ->
          :error
      end
    else
      _ -> :error
    end
  end

  # "An opponent was dealt combat damage by a legendary creature this turn".
  defp clause_of([
         {:word, "an"},
         {:noun, :opponent},
         {:word, "was"},
         {:word, "dealt"},
         {:word, "combat"},
         {:word, "damage"},
         {:word, "by"} | rest
       ]) do
    with {:ok, %Object{determiner: :a} = object, [{:word, "this"}, {:word, "turn"} | rest]} <-
           Object.parse(rest),
         {:ok, requirement} <- Object.requirement(object) do
      event = {:deals_damage, requirement, %{damage: :combat, to: :opponent}}
      {:ok, {:happened, [event], 1}, rest}
    else
      _ -> :error
    end
  end

  # "At least four mana was spent to cast it" is four or more; "you control at least five other
  # Forests", five or more.
  defp clause_of([{:word, "at"}, {:word, "least"}, {:number, n}, {:word, "mana"} | rest])
       when is_integer(n) do
    case rest do
      [{:word, "was"}, {:word, "spent"}, {:word, "to"}, {:word, "cast"}, {:word, "it"} | rest] ->
        {:ok, {:mana_spent_at_least, n}, rest}

      _ ->
        :error
    end
  end

  defp clause_of([{:word, "you"}, {:word, "control"}, {:word, "at"}, {:word, "least"} | rest])
       when elem(hd(rest), 0) == :number,
       do:
         clause_of(
           [{:word, "you"}, {:word, "control"}, hd(rest), {:word, "or"}, {:word, "more"}] ++
             tl(rest)
         )

  # "You attacked with creatures with total power 6 or greater this combat".
  defp clause_of([
         {:word, "you"},
         {:word, "attacked"},
         {:word, "with"},
         {:plural, {:type, :creature}},
         {:word, "with"},
         {:word, "total"},
         {:word, "power"},
         {:number, n},
         {:word, "or"},
         {:word, "greater"},
         {:word, "this"},
         {:word, "combat"} | rest
       ]),
       do: {:ok, {:attacking_power_at_least, n}, rest}

  # 508.5: "two or more of those creatures are attacking you and/or planeswalkers you control".
  defp clause_of([
         {:number, n},
         {:word, "or"},
         {:word, "more"},
         {:word, "of"},
         {:word, "those"},
         {:plural, {:type, :creature}},
         {:word, "are"},
         {:word, "attacking"},
         {:word, "you"},
         {:word, "and/or"},
         {:plural, {:type, :planeswalker}},
         {:word, "you"},
         {:word, "control"} | rest
       ]),
       do: {:ok, {:attacking_you_at_least, n}, rest}

  # "A creature card was exiled this way", as "at least one creature card was".
  defp clause_of([{:word, a}, {:type, _} = type, {:noun, :card}, {:word, "was"} | rest])
       when a in ["a", "an"],
       do:
         clause_of(
           [{:word, "at"}, {:word, "least"}, {:number, 1}, type, {:noun, :card}, {:word, "was"}] ++
             rest
         )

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

  # "If this is the fourth time this ability has resolved this turn", "if it's the second
  # time".
  defp clause_of([
         {:word, it},
         {:word, "the"},
         {:word, nth},
         {:word, "time"} | rest
       ])
       when it == "it's" and is_map_key(@ordinals, nth),
       do: {:ok, {:resolved_times, @ordinals[nth]}, resolved(rest)}

  defp clause_of([{:word, "this"}, {:word, "is"} | rest]) do
    with [{:word, "the"}, {:word, _}, {:word, "time"}, {:word, "this"} | _] <- rest,
         do: clause_of([{:word, "it's"} | rest]),
         else: (_ -> :error)
  end

  # "If it's your first, second, or third turn of the game": one of their first three.
  defp clause_of([{:word, "it's"}, {:word, "your"}, {:word, "first"} | rest]) do
    {ordinals, rest} = Enum.split_while(rest, &(&1 != {:word, "turn"}))
    said = for {:word, w} <- ordinals, w != "or", do: @ordinals[w]

    with true <- said == Enum.to_list(2..(length(said) + 1)//1),
         [{:word, "turn"}, {:word, "of"}, {:word, "the"}, {:word, "game"} | rest] <- rest,
         do: {:ok, {:your_turn_at_most, length(said) + 1}, rest},
         else: (_ -> :error)
  end

  defp clause_of([
         {:word, "you"},
         {:word, "have"},
         {:word, "exactly"},
         {:number, n},
         {:plural, {:noun, :card}},
         {:word, "in"},
         {:word, "hand"} | rest
       ])
       when is_integer(n),
       do: {:ok, {:hand_exactly, n}, rest}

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

  # "If at least one creature card was exiled this way": any card this spell or ability
  # exiled, in exile.
  defp clause_of([
         {:word, "at"},
         {:word, "least"},
         {:number, 1},
         {:type, type},
         {:noun, :card},
         {:word, "was"},
         {:word, "exiled"},
         {:word, "this"},
         {:word, "way"} | rest
       ]),
       do: {:ok, {:exiled_any, type}, rest}

  # "If you exiled a nonland card this way".
  defp clause_of([{:word, "you"}, {:word, "exiled"}, {:word, "a"} | rest]) do
    way = [{:noun, :card}, {:word, "this"}, {:word, "way"}]

    case rest do
      [{:type, type} | rest] ->
        if List.starts_with?(rest, way),
          do: {:ok, {:exiled_any, type}, Enum.drop(rest, 3)},
          else: :error

      [{:non, {:type, type}} | rest] ->
        if List.starts_with?(rest, way),
          do: {:ok, {:exiled_any, {:not, type}}, Enum.drop(rest, 3)},
          else: :error

      _ ->
        :error
    end
  end

  # 118.9: "if the {1}{B} cost was paid", its alternative cost.
  defp clause_of([{:word, "the"}, {:mana, _} | rest]) do
    case Enum.drop_while(rest, &match?({:mana, _}, &1)) do
      [{:word, "cost"}, {:word, "was"}, {:word, "paid"} | rest] ->
        {:ok, {:paid, :alternative}, rest}

      _ ->
        :error
    end
  end

  # "~ doesn't have defender", "~ is blue": the source as it is.
  defp clause_of([:self, {:word, "doesn't"}, {:word, "have"}, {:keyword, k} | rest]),
    do: {:ok, {:not, {:source_has, k}}, rest}

  # "~'s power is 4 or greater".
  defp clause_of([
         :self,
         {:word, "'s"},
         {:word, "power"},
         {:word, "is"},
         {:number, n},
         {:word, "or"},
         {:word, more} | rest
       ])
       when is_integer(n) and more in ["greater", "less"] do
    filter = if more == "greater", do: {:min_power, n}, else: {:max_power, n}
    {:ok, {:source_is, {:fits, [filter]}}, rest}
  end

  # With two players, "your opponents control three or more creatures" is the one's.
  defp clause_of([
         {:word, "your"},
         {:plural, {:noun, :opponent}},
         {:word, "control"} | rest
       ]),
       do:
         clause_of([
           {:word, "an"},
           {:noun, :opponent},
           {:word, "controls"} | rest
         ])

  # "Its power is 4 or greater", of what "it" is (`is_state/1`).
  defp clause_of([{:word, "its"}, {:word, "power"} | rest]) do
    with {:ok, {:source_is, state}, rest} <-
           clause_of([:self, {:word, "'s"}, {:word, "power"} | rest]),
         do: {:ok, {:it_is, state}, rest}
  end

  # "An opponent controls three or more creatures".
  defp clause_of([
         {:word, "an"},
         {:noun, :opponent},
         {:word, "controls"},
         {:number, n},
         {:word, "or"},
         {:word, "more"} | rest
       ])
       when is_integer(n) do
    with {:ok, object, rest} <- Object.parse(rest),
         {:ok, requirement} <- Object.requirement(object),
         do: {:ok, {:opponent_controls, n, requirement}, rest}
  end

  # "It doesn't have an indestructible counter on it" ("it" being the source, `is_state/1`).
  defp clause_of([{:word, "it"}, {:word, "doesn't"}, {:word, "have"}, {:word, a} | rest])
       when a in ["a", "an"] do
    case rest do
      [{:keyword, k}, {:word, "counter"}, {:word, "on"}, {:word, "it"} | rest] ->
        {:ok, {:not, {:it_is, {:counter, k}}}, rest}

      [{:counter, kind}, {:word, "on"}, {:word, "it"} | rest] ->
        {:ok, {:not, {:it_is, {:counter, kind}}}, rest}

      _ ->
        :error
    end
  end

  defp clause_of([:self, {:word, "is"}, {:colour, c} | rest]),
    do: {:ok, {:source_colour, c}, rest}

  # "If Kellan is a Scout": the source has that subtype now.
  defp clause_of([:self, {:word, "is"}, {:word, a}, {:subtype, s} | rest])
       when a in ["a", "an"],
       do: {:ok, {:source_subtype, s}, rest}

  defp clause_of([:self, {:word, "isn't"}, {:word, state} | rest])
       when is_map_key(@states, state),
       do: {:ok, {:not, {:source_is, @states[state]}}, rest}

  defp clause_of([:self, {:word, "is"}, {:word, state} | rest]) when is_map_key(@states, state),
    do: {:ok, {:source_is, @states[state]}, rest}

  # "as long as it's untapped", "if it's renowned": of what "it" is.
  defp clause_of([{:word, "it's"}, {:word, state} | rest]) when is_map_key(@states, state),
    do: {:ok, {:it_is, @states[state]}, rest}

  # "Three or more sources you controlled dealt damage this turn."
  defp clause_of([
         {:number, n},
         {:word, "or"},
         {:word, "more"},
         {:plural, {:noun, :source}},
         {:word, "you"},
         {:word, "controlled"},
         {:word, "dealt"},
         {:word, "damage"},
         {:word, "this"},
         {:word, "turn"} | rest
       ])
       when is_integer(n),
       do: {:ok, {:sources_dealt_at_least, n}, rest}

  # "Three or more creature cards were put into graveyards from anywhere this turn."
  defp clause_of([
         {:number, n},
         {:word, "or"},
         {:word, "more"},
         {:type, type},
         {:plural, {:noun, :card}},
         {:word, "were"},
         {:word, "put"},
         {:word, "into"},
         {:word, "graveyards"},
         {:word, "from"},
         {:word, "anywhere"},
         {:word, "this"},
         {:word, "turn"} | rest
       ])
       when is_integer(n),
       do: {:ok, {:happened, [{:to_graveyard, {:cards, [type]}, %{whose: :any}}], n}, rest}

  # "You've cast four or more instant and/or sorcery spells this turn."
  defp clause_of([
         {:word, "you've"},
         {:word, "cast"},
         {:number, n},
         {:word, "or"},
         {:word, "more"},
         {:type, a},
         {:word, "or"},
         {:type, b},
         {:plural, {:noun, :spell}},
         {:word, "this"},
         {:word, "turn"} | rest
       ])
       when is_integer(n),
       do:
         {:ok, {:happened, [{:cast, {:spell, [{:types, [a, b]}, {:controller, :you}]}, %{}}], n},
          rest}

  # "~ attacked this combat."
  defp clause_of([:self, {:word, "attacked"}, {:word, "this"}, {:word, "combat"} | rest]),
    do: {:ok, {:source_is, :attacked}, rest}

  # 702.171b: "whenever this creature attacks while saddled": the source is.
  defp clause_of([{:word, "saddled"} | rest]), do: {:ok, {:source_is, :saddled}, rest}

  # "If the sacrificed creature was a Hamster", filled in as it's sacrificed.
  defp clause_of([
         {:word, "the"},
         {:word, "sacrificed"},
         {:type, :creature},
         {:word, "was"},
         {:word, a},
         {:subtype, s} | rest
       ])
       when a in ["a", "an"],
       do: {:ok, {:sacrificed_was, {:subtype, s}}, rest}

  # "It has dealt 10 or more damage to that player this turn": the ability's source, to the player
  # its event was by.
  defp clause_of([
         it,
         {:word, "has"},
         {:word, "dealt"},
         {:number, n},
         {:word, "or"},
         {:word, "more"},
         {:word, "damage"},
         {:word, "to"},
         {:word, "that"},
         {:noun, :player},
         {:word, "this"},
         {:word, "turn"} | rest
       ])
       when it in [{:word, "it"}, :self] and is_integer(n),
       do: {:ok, {:dealt_to_opponent, n}, rest}

  # "It has mana value 2 or less", "you controlled that permanent" (as it last existed): what
  # an effect is about (`{:it, :now | :was, filter}`, which `Doppelgang.Oracle` says which
  # target is).
  # ("It has no ice counters on it": the ability's source, as "~ has" says.)
  defp clause_of([{:word, "it"}, {:word, "has"} | rest]) do
    with :error <- it_has(rest), do: has_counters(rest)
  end

  defp clause_of([{:word, "you"}, {:word, "controlled"}, {:word, "that"}, {:noun, _} | rest]),
    do: {:ok, {:it, :was, {:controller, :you}}, rest}

  # 601.2i: "if you controlled a modified creature as you cast this spell": so once it was
  # cast, whatever has happened since (`Object.as_cast`).
  defp clause_of([{:word, "you"}, {:word, "controlled"} | rest]) do
    with {:ok, %Object{determiner: :a} = object,
          [{:word, "as"}, {:word, "you"}, {:word, "cast"}, :self | rest]} <- Object.parse(rest),
         {:ok, requirement} <- Object.requirement(object),
         do: {:ok, {:as_cast, {:control, requirement}}, rest},
         else: (_ -> :error)
  end

  # "You don't control a creature named Keimi".
  defp clause_of([{:word, "you"}, {:word, "don't"}, {:word, "control"}, {:word, a} | rest])
       when a in ["a", "an"] do
    with {:ok, {:control, _} = control, rest} <-
           clause_of([{:word, "you"}, {:word, "control"}, {:word, a} | rest]),
         do: {:ok, {:not, control}, rest},
         else: (_ -> :error)
  end

  defp clause_of([{:word, "you"}, {:word, "control"}, {:word, "no"} | rest]) do
    with {:ok, %Object{determiner: nil} = object, rest} <- Object.parse(rest),
         {:ok, requirement} <- Object.requirement(object) do
      {:ok, {:not, {:control, requirement}}, rest}
    else
      _ -> :error
    end
  end

  # "You have one or fewer cards in hand", "exactly seven", "no".
  defp clause_of([{:word, "you"}, {:word, "have"} | rest]) do
    with {:ok, {from, to}, [cards, {:word, "in"}, {:word, "hand"} | rest]}
         when cards in [{:noun, :card}, {:plural, {:noun, :card}}] <- how_many(rest),
         do: {:ok, {:hand_between, from, to}, rest},
         else: (_ -> :error)
  end

  # "Your library has no cards in it", "a library has twenty or fewer cards in it" (any
  # player's).
  defp clause_of([{:word, whose}, {:word, "library"}, {:word, "has"} | rest])
       when whose in ["your", "a"] do
    with {:ok, {from, to}, [cards, {:word, "in"}, {:word, "it"} | rest]}
         when cards in [{:noun, :card}, {:plural, {:noun, :card}}] <- how_many(rest),
         do: {:ok, {:library_between, if(whose == "your", do: :you, else: :any), from, to}, rest},
         else: (_ -> :error)
  end

  # Formidable: "creatures you control have total power 8 or greater".
  defp clause_of([
         {:plural, {:type, :creature}},
         {:word, "you"},
         {:word, "control"},
         {:word, "have"},
         {:word, "total"},
         {:word, "power"},
         {:number, n},
         {:word, "or"},
         {:word, "greater"} | rest
       ])
       when is_integer(n),
       do: {:ok, {:total_power_at_least, n}, rest}

  # "You control three or more creatures with different powers": that many different
  # powers among them.
  defp clause_of([
         {:word, "you"},
         {:word, "control"},
         {:number, n},
         {:word, "or"},
         {:word, "more"},
         {:plural, {:type, :creature}},
         {:word, "with"},
         {:word, "different"},
         {:word, "powers"} | rest
       ])
       when is_integer(n),
       do: {:ok, {:different_powers_at_least, n}, rest}

  # 606.4: "you removed two or more loyalty counters to activate it", of the loyalty ability
  # whose activation triggered this one (`Doppelgang.Triggers`).
  defp clause_of([
         {:word, "you"},
         {:word, "removed"},
         {:number, n},
         {:word, "or"},
         {:word, "more"},
         {:plural, {:counter, :loyalty}},
         {:word, "to"},
         {:word, "activate"},
         {:word, "it"} | rest
       ])
       when is_integer(n),
       do: {:ok, {:event_amount_at_least, n}, rest}

  # "There are twenty-five or more loyalty counters among Jaces you control".
  defp clause_of([
         {:word, "there"},
         {:word, "are"},
         {:number, n},
         {:word, "or"},
         {:word, "more"},
         {:plural, {:counter, kind}},
         {:word, "among"} | rest
       ])
       when is_integer(n) do
    with {:ok, %Object{determiner: nil, plural: true} = object, rest} <- Object.parse(rest),
         {:ok, requirement} <- Object.requirement(object),
         do: {:ok, {:counters_among_at_least, kind, n, requirement}, rest}
  end

  # "If its toughness is 3 or less": the ability's source.
  defp clause_of([
         {:word, "its"},
         {:word, "toughness"},
         {:word, "is"},
         {:number, n},
         {:word, "or"},
         {:word, "less"} | rest
       ])
       when is_integer(n),
       do: {:ok, {:it_is, {:max_toughness, n}}, rest}

  # 706.3: a results table's "1—9": of the die just rolled.
  defp clause_of([
         {:word, "the"},
         {:word, "result"},
         {:word, "is"},
         {:word, "from"},
         {:number, n},
         {:word, "to"},
         {:number, m} | rest
       ]),
       do: {:ok, {:result_between, n, m}, rest}

  # 120.10: "if excess damage was dealt to that permanent this way".
  defp clause_of([
         {:word, "excess"},
         {:word, "damage"},
         {:word, "was"},
         {:word, "dealt"},
         {:word, "to"},
         {:word, "that"},
         noun,
         {:word, "this"},
         {:word, "way"} | rest
       ])
       when noun in [{:noun, :permanent}, {:type, :creature}],
       do: {:ok, {:amount_at_least, :excess_damage, 1}, rest}

  # "You put a Town card into your hand this way", "you put a card into your hand this way":
  # what the spell or ability put there from among cards it looked at, milled or found.
  defp clause_of([
         {:word, "you"},
         {:word, "put"},
         {:word, a} | rest
       ])
       when a in ["a", "an"] do
    # ("A card with mana value less than or equal to the amount of life you gained this turn".)
    with {:ok, %Object{qualifiers: qualifiers, other: false} = object, rest} <-
           Object.parse([{:word, a} | rest]),
         true <- Enum.all?(qualifiers, &match?({:max_mana_value, {:amount, _}}, &1)),
         {:ok, to, rest} <- put_this_way(rest),
         {:ok, kind} <- card_filters(object),
         do: {:ok, {:put_this_way, to, kind ++ qualifiers}, rest},
         else: (_ -> :error)
  end

  # "(You) returned a Squirrel card to your hand this way": the same, said of a card that
  # came from a graveyard.
  defp clause_of([{:word, "returned"}, {:word, a} | rest]) when a in ["a", "an"] do
    with {:ok, %Object{qualifiers: [], other: false} = object, rest} <-
           Object.parse([{:word, a} | rest]),
         [{:word, "to"}, {:word, "your"}, {:word, "hand"}, {:word, "this"}, {:word, "way"} | rest] <-
           rest,
         {:ok, kind} <- card_filters(object),
         do: {:ok, {:put_this_way, :hand, kind}, rest},
         else: (_ -> :error)
  end

  # 903.3: "if you control a commander". No game here has any.
  defp clause_of([{:word, "you"}, {:word, "control"}, {:word, "a"}, {:word, "commander"} | rest]),
    do: {:ok, {:control, {:permanent, [:commander]}}, rest}

  # 207.2c eminence: "if ~ is in the command zone or on the battlefield" (no commanders).
  defp clause_of([
         :self,
         {:word, "is"},
         {:word, "in"},
         {:word, "the"},
         {:word, "command"},
         {:word, "zone"},
         {:word, "or"},
         {:word, "on"},
         {:word, "the"},
         {:word, "battlefield"} | rest
       ]),
       do: {:ok, {:source_is, :on_battlefield}, rest}

  # "A player was dealt 6 or more combat damage this turn".
  defp clause_of([
         {:word, "a"},
         {:noun, :player},
         {:word, "was"},
         {:word, "dealt"},
         {:number, n},
         {:word, "or"},
         {:word, "more"},
         {:word, "combat"},
         {:word, "damage"},
         {:word, "this"},
         {:word, "turn"} | rest
       ]),
       do: {:ok, {:player_dealt_combat_damage, n}, rest}

  # "You've paid or lost four or more {E} this turn".
  defp clause_of([
         {:word, "you've"},
         {:word, "paid"},
         {:word, "or"},
         {:word, "lost"},
         {:number, n},
         {:word, "or"},
         {:word, "more"},
         :energy,
         {:word, "this"},
         {:word, "turn"} | rest
       ]),
       do: {:ok, {:energy_paid_at_least, n}, rest}

  # "There are fewer than eight cards in your graveyard".
  defp clause_of([
         {:word, "there"},
         {:word, "are"},
         {:word, "fewer"},
         {:word, "than"},
         {:number, n},
         {:plural, {:noun, :card}},
         {:word, "in"},
         {:word, "your"},
         {:word, "graveyard"} | rest
       ])
       when is_integer(n),
       do: {:ok, {:not, {:graveyard_at_least, n, :any}}, rest}

  # "A black card was milled this way".
  defp clause_of([
         {:word, "a"},
         {:colour, colour},
         {:noun, :card},
         {:word, "was"},
         {:word, "milled"},
         {:word, "this"},
         {:word, "way"} | rest
       ]),
       do: {:ok, {:milled_any, {:coloured, colour}}, rest}

  # "A Lesson card was milled this way".
  defp clause_of([
         {:word, a},
         {tag, kind},
         {:noun, :card},
         {:word, "was"},
         {:word, "milled"},
         {:word, "this"},
         {:word, "way"} | rest
       ])
       when a in ["a", "an"] and tag in [:type, :subtype],
       do: {:ok, {:milled_any, if(tag == :type, do: kind, else: {:subtype, kind})}, rest}

  # "An opponent has four or more cards in hand".
  defp clause_of([
         {:word, "an"},
         {:noun, :opponent},
         {:word, "has"},
         {:number, n},
         {:word, "or"},
         {:word, "more"},
         {:plural, {:noun, :card}},
         {:word, "in"},
         {:word, "hand"} | rest
       ])
       when is_integer(n),
       do: {:ok, {:opponent_hand_at_least, n}, rest}

  # "A graveyard has twenty or more cards in it": anyone's.
  defp clause_of([
         {:word, "a"},
         {:word, "graveyard"},
         {:word, "has"},
         {:number, n},
         {:word, "or"},
         {:word, "more"},
         {:plural, {:noun, :card}},
         {:word, "in"},
         {:word, "it"} | rest
       ])
       when is_integer(n),
       do: {:ok, {:some_graveyard_at_least, n}, rest}

  # "Eight or more cards are in your graveyard".
  defp clause_of([
         {:number, n},
         {:word, "or"},
         {:word, "more"},
         {:plural, {:noun, :card}},
         {:word, "are"},
         {:word, "in"},
         {:word, "your"},
         {:word, "graveyard"} | rest
       ])
       when is_integer(n),
       do: {:ok, {:graveyard_at_least, n, :any}, rest}

  # "There is an Elf card in your graveyard".
  defp clause_of([{:word, "there"}, {:word, "is"} | rest]) do
    # (An object there is said to be "from" it.)
    rest =
      case Enum.split_while(rest, &(&1 != {:word, "in"})) do
        {what, [{:word, "in"}, {:word, "your"}, {:word, "graveyard"} | rest]} ->
          what ++ [{:word, "from"}, {:word, "your"}, {:word, "graveyard"} | rest]

        _ ->
          rest
      end

    with {:ok, %Object{determiner: :a} = object, rest} <- Object.parse(rest),
         {:ok, requirement} <- Object.requirement(object),
         filters when filters != nil <- graveyard_filters(requirement),
         do: {:ok, {:graveyard_has, 1, filters}, rest},
         else: (_ -> :error)
  end

  # "You attacked with three or more Merfolk this turn": so many of them declared as attackers.
  defp clause_of([
         {:word, "you"},
         {:word, "attacked"},
         {:word, "with"},
         {:number, n},
         {:word, "or"},
         {:word, "more"},
         those,
         {:word, "this"},
         {:word, "turn"} | rest
       ])
       when is_integer(n) and
              (elem(those, 0) == :subtype or elem(elem(those, 1), 0) == :subtype) do
    # (One Merfolk, two Merfolk.)
    subtype =
      case those do
        {:plural, {:subtype, subtype}} -> subtype
        {:subtype, subtype} -> subtype
      end

    those = {:creature, [{:subtype, subtype}, {:controller, :you}]}
    {:ok, {:happened, [{:attacks, those, %{}}], n}, rest}
  end

  # "There are five colors among permanents you control".
  defp clause_of([
         {:word, "there"},
         {:word, "are"},
         {:number, n},
         {:word, "colors"},
         {:word, "among"},
         {:plural, {:noun, :permanent}},
         {:word, "you"},
         {:word, "control"} | rest
       ])
       when is_integer(n),
       do: {:ok, {:colours_among_at_least, n}, rest}

  # "You attacked with three or more creatures this turn": that many attackers declared.
  defp clause_of([
         {:word, "you"},
         {:word, "attacked"},
         {:word, "with"},
         {:number, n},
         {:word, "or"},
         {:word, "more"},
         {:plural, {:type, :creature}},
         {:word, "this"},
         {:word, "turn"} | rest
       ])
       when is_integer(n),
       do: {:ok, {:attacked_with_at_least, n}, rest}

  defp clause_of([
         {:word, "you"},
         {:word, "control"},
         {:number, n},
         {:word, "or"},
         {:word, "more"} | rest
       ])
       when is_integer(n) do
    # "Five or more differently named lands".
    {differently?, rest} =
      case rest do
        [{:word, "differently"}, {:word, "named"} | rest] -> {true, rest}
        rest -> {false, rest}
      end

    with {:ok, %Object{determiner: nil, plural: true} = object, rest} <- Object.parse(rest),
         {:ok, requirement} <- Object.requirement(object) do
      condition =
        case requirement do
          _ when differently? -> {:different_names_at_least, n, requirement}
          {:permanent, [{:types, [:land]}]} -> {:lands_at_least, n}
          :creature -> {:creatures_at_least, n}
          _ -> {:control_at_least, n, requirement}
        end

      case rest do
        # 201.2: "seven or more lands with different names".
        [{:word, "with"}, {:word, "different"}, {:word, "names"} | rest] ->
          {:ok, {:different_names_at_least, n, requirement}, rest}

        rest ->
          {:ok, condition, rest}
      end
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

  # "You control a Mountain or a Plains": one of them; "an artifact and an enchantment": each
  # of them, which one permanent that is both does.
  defp clause_of([{:word, "you"}, {:word, "control"} | rest]) do
    with {:ok, requirements, rest} <- some(rest) do
      case {requirements, both(rest)} do
        {[requirement], {others, rest}} ->
          {:ok, {:all_of, Enum.map([requirement | others], &{:control, &1})}, rest}

        {[requirement], nil} ->
          {:ok, {:control, requirement}, rest}

        _ ->
          {:ok, {:any_of, Enum.map(requirements, &{:control, &1})}, rest}
      end
    end
  end

  defp clause_of([{:word, "an"}, {:noun, :opponent}, {:word, "controls"} | rest]) do
    case some(rest) do
      {:ok, [requirement], rest} ->
        {:ok, {:opponent_controls, requirement}, rest}

      {:ok, [_, _ | _] = requirements, rest} ->
        {:ok, {:any_of, Enum.map(requirements, &{:opponent_controls, &1})}, rest}

      other ->
        other
    end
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

      # 607.2a: "among cards exiled with ~".
      [
        {:word, "among"},
        {:plural, {:noun, :card}},
        {:word, "exiled"},
        {:word, "with"},
        :self | rest
      ]
      when is_integer(n) ->
        {:ok, {:exiled_card_types_at_least, n}, rest}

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
      _ -> in_graveyard(n, rest) || on_battlefield(n, rest)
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
  # -1/-1 counter on it"; "it had a revival counter on it", the permanent that left, as it
  # last existed (603.10a).
  defp clause_of([:self, {:word, "has"} | rest]), do: has_counters(rest)

  # "You've cast another spell this turn": two or more, this one being one of them.
  defp clause_of([
         {:word, "you've"},
         {:word, "cast"},
         {:word, "another"},
         {:noun, :spell},
         {:word, "this"},
         {:word, "turn"} | rest
       ]),
       do: {:ok, {:happened, [{:cast, {:spell, [{:controller, :you}]}, %{}}], 2}, rest}

  defp clause_of([{:word, "it"}, {:word, "had"} | rest]), do: has_counters(rest)

  # 205.3: "it wasn't a Demon", "it was a Zombie": a creature type of the permanent that
  # left, as it last existed (603.10a).
  defp clause_of([{:word, "it"}, {:word, w}, {:word, a}, {:subtype, s} | rest])
       when w in ["was", "wasn't"] and a in ["a", "an"] do
    term = {:is_subtype, s}
    {:ok, if(w == "was", do: term, else: {:not, term}), rest}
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

  # The same said of an Aura's host: "if enchanted permanent is a creature with the greatest
  # power among creatures on the battlefield".
  defp clause_of([{:word, "enchanted"}, {:noun, :permanent}, {:word, "is"} | rest]) do
    with {:ok, %Object{determiner: :a} = object, rest} <- Object.parse(rest),
         {:ok, requirement} <- Object.requirement(object),
         do: {:ok, {:attached_to, requirement}, rest}
  end

  # 702.175a, 702.157a: "if its offspring cost was paid", an optional additional cost;
  # 702.190a: "if ~'s sneak cost was paid", the alternative cost it was cast for.
  defp clause_of([
         :self,
         {:word, "'s"},
         {:word, "additional"},
         {:word, "cost"},
         {:word, "was"},
         {:word, "paid"} | rest
       ]),
       do: {:ok, {:paid, :additional}, rest}

  defp clause_of([
         {:word, "this"},
         {:word, "spell"},
         {:word, "'s"},
         {:word, "additional"},
         {:word, "cost"},
         {:word, "was"},
         {:word, "paid"} | rest
       ]),
       do: {:ok, {:paid, :additional}, rest}

  # "Its mana value is less than or equal to the number of colors of mana spent to cast ~":
  # of what the effect acts on (`:it`, which target it is being the reader's to say).
  defp clause_of([
         {:word, "its"},
         {:word, "mana"},
         {:word, "value"},
         {:word, "is"},
         {:word, "less"},
         {:word, "than"},
         {:word, "or"},
         {:word, "equal"},
         {:word, "to"} | rest
       ]) do
    with {:ok, amount, rest} <- Quantity.parse(rest),
         do: {:ok, {:mana_value_at_most, :it, amount}, rest}
  end

  defp clause_of([{:word, "its"}, w | rest]) when w != {:word, "controller"},
    do: paid([w | rest])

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

  # 702.100a: what evolve asks, said in full: the creature that entered against the source.
  defp clause_of([
         {:word, "that"},
         {:type, :creature},
         {:word, "has"},
         {:word, "greater"},
         {:word, "power"},
         {:word, "or"},
         {:word, "toughness"},
         {:word, "than"},
         :self | rest
       ]),
       do: {:ok, :evolve, rest}

  # 122.1f, corrupted (207.2c): "an opponent has three or more poison counters", "its controller
  # has ..." (of the object the effect is about).
  defp clause_of([{:word, "an"}, {:noun, :opponent}, {:word, "has"}, {:number, n} | rest])
       when is_integer(n) and
              tl(tl(rest)) |> hd() == {:word, "poison"} and length(rest) >= 4 do
    with {:ok, {from, :infinity}, [{:word, "poison"}, {:word, "counters"} | rest]} <-
           how_many([{:number, n} | rest]),
         do: {:ok, {:poison_at_least, :opponent, from}, rest},
         else: (_ -> :error)
  end

  defp clause_of([{:word, "its"}, {:word, "controller"}, {:word, "has"} | rest]) do
    with {:ok, {from, :infinity}, [{:word, "poison"}, {:word, "counters"} | rest]} <-
           how_many(rest),
         do: {:ok, {:poison_at_least, :its_controller, from}, rest},
         else: (_ -> :error)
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

  # 103.4: "your life total is greater than your starting life total", "... is at least 10
  # greater than your starting life total".
  defp clause_of([{:word, "your"}, {:word, "life"}, {:word, "total"}, {:word, "is"} | rest]) do
    {n, rest} =
      case rest do
        [{:word, "at"}, {:word, "least"}, {:number, n} | rest] when is_integer(n) -> {n, rest}
        rest -> {1, rest}
      end

    case rest do
      [
        {:word, "greater"},
        {:word, "than"},
        {:word, "your"},
        {:word, "starting"},
        {:word, "life"},
        {:word, "total"} | rest
      ] ->
        {:ok, {:life_above_starting, n}, rest}

      # "Your life total is less than or equal to half your starting life total".
      [
        {:word, "less"},
        {:word, "than"},
        {:word, "or"},
        {:word, "equal"},
        {:word, "to"},
        {:word, "half"},
        {:word, "your"},
        {:word, "starting"},
        {:word, "life"},
        {:word, "total"} | rest
      ]
      when n == 1 ->
        {:ok, :life_at_most_half_starting, rest}

      _ ->
        :error
    end
  end

  # "If X is greater than or equal to the number of cards in your library": amounts worked out
  # as it resolves (`Doppelgang.Resolution`).
  defp clause_of([
         {:number, :x},
         {:word, "is"},
         {:word, "greater"},
         {:word, "than"},
         {:word, "or"},
         {:word, "equal"},
         {:word, "to"} | rest
       ]) do
    with {:ok, q, rest} <- Quantity.parse(rest),
         do: {:ok, {:amount_at_least, {:amount, :x}, {:amount, q}}, rest}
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

  # "If two nonland cards that share a color were milled this way", "if three cards that
  # share a card type were milled this way": `{:milled_share, n, filter, attribute}`, n or
  # more of the cards this spell or ability milled (since its latest pass of "repeat this
  # process") that have `filter` (`nil`, a card type, or `{:not, type}`) sharing a
  # `:colour` or `:card_type`.
  defp clause_of([{:number, n} | rest]) when is_integer(n) and n >= 2 do
    {filter, rest} =
      case rest do
        [{:non, {:type, type}} | more] -> {{:not, type}, more}
        [{:type, type} | more] -> {type, more}
        _ -> {nil, rest}
      end

    with [
           {:plural, {:noun, :card}},
           {:word, "that"},
           {:word, "share"},
           {:word, "a"} | attribute
         ] <- rest,
         {:ok, attribute,
          [{:word, "were"}, {:word, "milled"}, {:word, "this"}, {:word, "way"} | rest]} <-
           shared_attribute(attribute) do
      {:ok, {:milled_share, n, filter, attribute}, rest}
    else
      _ -> :error
    end
  end

  defp clause_of(_tokens), do: :error

  defp put_this_way([
         {:word, "into"},
         {:word, "your"},
         {:word, zone},
         {:word, "this"},
         {:word, "way"} | rest
       ])
       when zone in ["hand", "graveyard"],
       do: {:ok, if(zone == "hand", do: :hand, else: :graveyard), rest}

  defp put_this_way(_tokens), do: :error

  # A card's filters (`Doppelgang.Target.card_holds?/2`): "a card", "a Town card", "a
  # noncreature, nonland card".
  defp card_filters(%Object{nouns: [nouns], adjectives: adjectives}) do
    case List.pop_at(nouns, -1) do
      {{:noun, :card}, nouns} ->
        {:ok,
         adjectives ++ for({kind, k} <- nouns, kind in [:type, :subtype], do: filter(kind, k))}

      _ ->
        :error
    end
  end

  defp card_filters(_object), do: :error

  defp filter(:type, type), do: {:types, [type]}
  defp filter(:subtype, subtype), do: {:subtypes, [subtype]}

  # "It has mana value less than the sacrificed permanent's mana value".
  defp it_has([
         {:word, "mana"},
         {:word, "value"},
         {:word, "less"},
         {:word, "than"} | [{:word, w} | _] = rest
       ])
       when w != "or" do
    with {:ok, amount, rest} <- Quantity.parse(rest),
         do: {:ok, {:mana_value_at_most, :it, {:plus, -1, amount}}, rest}
  end

  defp it_has(tokens) do
    with {:ok, %Object{qualifiers: [filter]}, rest} <-
           Object.parse([{:word, "a"}, {:noun, :permanent}, {:word, "with"} | tokens]),
         do: {:ok, {:it, :now, filter}, rest},
         else: (_ -> :error)
  end

  # "There are thirteen or more creatures on the battlefield": among every player's.
  defp on_battlefield(n, tokens) do
    with {:ok, %Object{determiner: nil, plural: true, qualifiers: [:on_battlefield]} = object,
          rest} <- Object.parse(tokens),
         {:ok, requirement} <- Object.requirement(object) do
      {:ok, {:on_battlefield_at_least, n, requirement}, rest}
    else
      _ -> :error
    end
  end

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

  # "... and an enchantment [and a creature]", or nil.
  defp both([{:word, "and"} | rest]) do
    with {:ok, [requirement], rest} <- some(rest) do
      case both(rest) do
        nil -> {[requirement], rest}
        {others, rest} -> {[requirement | others], rest}
      end
    else
      _ -> nil
    end
  end

  defp both(_tokens), do: nil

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

  # How many of something there are, from and to (`:infinity`).
  defp how_many([{:word, "no"} | rest]), do: {:ok, {0, 0}, rest}

  defp how_many([{:word, "exactly"}, {:number, n} | rest]) when is_integer(n),
    do: {:ok, {n, n}, rest}

  defp how_many([{:number, n}, {:word, "or"}, {:word, w} | rest]) when is_integer(n) do
    case w do
      w when w in ["fewer", "less"] -> {:ok, {0, n}, rest}
      w when w in ["more", "greater"] -> {:ok, {n, :infinity}, rest}
      _ -> :error
    end
  end

  defp how_many([{:word, "fewer"}, {:word, "than"}, {:number, n} | rest]) when is_integer(n),
    do: {:ok, {0, n - 1}, rest}

  defp how_many(_), do: :error

  # "No", "a", "two or more", "fewer than three" counters of a kind on it; "counters on it",
  # any at all; "an even number of counters on it" (`{:counters_parity, kind, :even | :odd}`).
  defp has_counters(rest) do
    {n, rest} =
      case rest do
        [{:word, "no"} | rest] ->
          {{:fewer, 1}, rest}

        [{:word, "a"} | rest] ->
          {1, rest}

        [{:number, n}, {:word, "or"}, {:word, "more"} | rest] when is_integer(n) ->
          {n, rest}

        [{:word, "fewer"}, {:word, "than"}, {:number, n} | rest] when is_integer(n) ->
          {{:fewer, n}, rest}

        [{:word, "an"}, {:word, parity}, {:word, "number"}, {:word, "of"} | rest]
        when parity in ["even", "odd"] ->
          {if(parity == "even", do: :even, else: :odd), rest}

        [{:word, "counters"} | _] ->
          {1, rest}

        _ ->
          {nil, rest}
      end

    with true <- n != nil,
         [counter, {:word, "on"}, it | rest] when it in [{:word, "it"}, :self] <- rest,
         {:ok, kind} <- counter_kind(counter) do
      case n do
        {:fewer, n} -> {:ok, {:not, {:counters_at_least, kind, n}}, rest}
        parity when is_atom(parity) -> {:ok, {:counters_parity, kind, parity}, rest}
        n -> counters(kind, n, rest)
      end
    else
      _ -> :error
    end
  end

  defp resolved([
         {:word, "this"},
         {:noun, :ability},
         {:word, "has"},
         {:word, "resolved"},
         {:word, "this"},
         {:word, "turn"} | rest
       ]),
       do: rest

  defp resolved(rest), do: rest

  defp counters(kind, n, rest), do: {:ok, {:counters_at_least, kind, n}, rest}

  # "~ has two or more counters on it": of any kinds, together.
  defp counter_kind({:word, w}) when w in ["counter", "counters"], do: {:ok, :any}
  defp counter_kind({:plural, {:counter, kind}}), do: {:ok, kind}
  defp counter_kind({:counter, kind}), do: {:ok, kind}
  defp counter_kind(_), do: :error
end
