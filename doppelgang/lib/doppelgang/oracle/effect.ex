defmodule Doppelgang.Oracle.Effect do
  @moduledoc """
  The grammar of an effect clause: a verb and what it acts on ("destroy
  target nonblack creature", "return target creature to its owner's hand",
  "put a +1/+1 counter on each other creature you control", "target
  creature gets +2/+2 and gains flying until end of turn", "~ deals 3
  damage to any target"), over the tokens of `Doppelgang.Oracle.Lexer`,
  with its objects read by `Doppelgang.Oracle.Object`:

      effect     := imperative | [subject] predicate | subject predicate "and" predicate
                  | "until end of turn" "," subject predicate
                  | "the owner of" object "puts it on their choice of the top or
                    bottom of their library"
                  | "exchange control of" object "and" object
                  | ("gain" | "gains") "control of" object ["until end of turn"
                    | "for as long as ~ remains on the battlefield"]
                  | ["the exiled card's owner creates" | "its controller creates" | "create"] N ["tapped"] token ["that's" | "that are" "tapped and attacking"]
                  | "create" N ["tapped" | "tapped and attacking"] ("token that's" | "tokens
                    that are") copy ["for each" count]
      token      := P/T colour* subtype+ ["artifact" | "enchantment"] "creature"
                    ("token" | "tokens") ["with" (keywords ["and" quoted-ability]
                    | quoted-ability)] ["that's all colors"]
                  | colour* type+ "token named" name ["that is every basic land type"]
      colour*    := "colorless" | colour (("," | "and" | ", and") colour)*
      imperative := ("destroy" | "exile" | "tap" | "untap" | "counter" | "sacrifice") object
                  | "counter" object "unless" ("its controller pays" | "they pay") mana+
                  | "return" object "to" destination
                  | "shuffle" object ("and" object)* "into" ("its owner's library"
                    | "their owners' libraries")
                  | "put" counters "on" object | "put ~'s counters on" object
                  | "attach" object "to" object
                  | "put a number of" counter-kind "counters on" object "equal to" quantity
                  | "distribute" count "among" object
                  | "double the number of" (counter-kind "counters" | "each kind of counter")
                    "on" object
                  | "double target creature's power until end of turn"
                  | "put" object ("onto the battlefield" ["tapped"] ["under your control"]
                                  | "into your hand"
                                  | "on top of" ("its owner's" | "your") "library")
      destination:= ("its" | "their") "owner's hand" | "your hand" | "their owners' hands"
                  | "the battlefield"
      counters   := count (("," | "and" | ", and") count)*
      count      := N counter-kind ("+1/+1 counter", "two stun counters", "a flying counter")
      subject    := object
      predicate  := ["each"] ("get" | "gets") ±N/±N ["and" ("gain" | "gains") keywords]
                    "until end of turn"
                  | ["each"] ("gain" | "gains") keywords ["and" ("get" | "gets") ±N/±N]
                    "until end of turn"
                  | ("deal" | "deals") damage ["and" (recipient | damage)]
                  | "connives" [N] | "explores" | ("phase" | "phases") "out"
                  | "loses all abilities" ("for as long as ~ remains on the battlefield"
                                           | "until end of turn")
                  | "enters with" count "additional" counter-kind ("counter" | "counters") "on it"
                  | ("sacrifice" | "sacrifices") object ["of their choice"]
                  | ("gain" | "gains") "protection from" ["artifacts or from"]
                    "the color of your choice until end of turn"
                  | "can't" restriction
                  | "becomes prepared"
                  | ("lose" | "loses") "the game"
                  | ("gain" | "gains" | "lose" | "loses") (amount "life"
                    | "life equal to" `Doppelgang.Oracle.Quantity`) (a player)
                  | "can't be the target of spells or abilities your opponents
                    control this turn"
      restriction:= ("block" | "attack" | "attack or block") "this turn"
                  | "be blocked this turn" ["except by creatures with" keyword ["or" keyword]]
                  | "be blocked except by creatures with" keyword ["or" keyword] "this turn"
      damage     := (amount | "damage equal to" `Doppelgang.Oracle.Quantity`)
                    "damage to" recipient
                  | "damage to" recipient "equal to" `Doppelgang.Oracle.Quantity`
      keywords   := keyword (("," | "and" | ", and") keyword)*
      amount     := N | "a" | "an" ["additional"] | "that much" | "that amount of" | "that many"
                    (a quantity is `{:quantity, q}`)
      object     := reference | `Doppelgang.Oracle.Object`
      reference  := "~" | "the permanent that granted the ability" | "it" | "that creature" | "that permanent" | "that card" | "that token"
                  | "the chosen creature"
                  | "those creatures" | "those permanents"
                  | "enchanted creature" | "enchanted permanent" | "equipped creature"
      recipient  := object | "you"
                  | "the player or planeswalker" ("that creature is" | "it's") "attacking"
                  | "that spell's controller"

  `read/1` gives an `%Effect{}`; `Doppelgang.Oracle` turns it into the
  effect term `Doppelgang.Resolution` resolves, given what was targeted
  before it. A reference is `{:ref, :self | :granter | :it | :attached | :you |
  {:attacked, :subject | :source} | :those}`.
  """

  alias Doppelgang.Oracle.{Copy, Lexer, Object, Quantity}

  @typedoc """
  * `verb`: `:destroy`, `:exile`, `:tap`, `:untap`, `:counter`, `:sacrifice`,
    `:return`, `:put` (onto the battlefield or a library), `:put_counters`, `:get`, `:gain` or `:damage`
  * `subject`: who gets, gains or deals (an object, a reference or nil)
  * `object`: what the verb acts on (a list of them for `:shuffle_into_library`)
  * `to`: where it's returned or put, `:hand`, `:battlefield`, `:battlefield_tapped` or
    `:library` (on top)
  * `counters`: `[{kind, n}]`, `kind` a counter kind or keyword
  * `pt`: `{power, toughness}`, each an integer, `:x` or `{:minus, :x}`
  * `keywords`: keywords gained
  * `damage`: `[{amount, recipient}]`, `amount` an integer, `:x` or
    `:that_much`
  * `amount`: how many (cards drawn, discarded, milled; life): an integer,
    `:x`, `:that_many` (as many as the instruction before chose), or `{min,
    max}` for a choice of how many ("discard up to two cards")
  * `duration`: `{:until, events}` (until one of these events happens,
    `Doppelgang.Oracle.Trigger`), `:end_of_turn`, `:your_next_turn`, `:you_control_source` ("for as long
    as you control ~"), `:source_leaves` ("until
    ~ leaves the battlefield", "for as long as ~ remains on the battlefield")
    or nil
  * `cost`: the mana for `:counter_unless_pays`, as in a mana cost (`:X` for X)
  * `token`: for `:create`, `%{copy_of: object, except: exceptions}` for copies
    (`Doppelgang.Oracle.Copy`), else the tokens' `%{power:, toughness:, colours:,
    subtypes:, types:, keywords:, quote:}` (`quote` the index of a quoted
    ability they have, a list of them, or nil), `amount` how many, `to` `:tapped` or
    `:attacking` (tapped and attacking, 506.3) or nil
  * `quote`: the index of a quoted ability gained ("gets +2/+0 and gains "When ...""),
    or nil
  * `onto`: how what's put onto the battlefield enters: `%{tapped: true, owner: true (under its
    owner's control), counters: %{kind => n}}`, any of them
  * `choices`: what a quality for `:protection_choice` may be chosen from
    besides colours (`[:artifacts]` for "artifacts or from the color of your
    choice"); the keywords a `:keyword_choice` may grant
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
            amount: nil,
            duration: nil,
            cost: nil,
            choices: nil,
            token: nil,
            quote: nil,
            onto: %{}

  @imperatives %{
    "destroy" => :destroy,
    "exile" => :exile,
    "tap" => :tap,
    "untap" => :untap,
    "counter" => :counter,
    "sacrifice" => :sacrifice,
    "regenerate" => :regenerate,
    "detain" => :detain,
    "transform" => :transform
  }

  # Verbs a player does to cards ("you draw two cards", "target player mills three
  # cards"), or to life ("each opponent loses 2 life").
  @card_verbs %{"draw" => :draw, "discard" => :discard, "mill" => :mill}
  @life_verbs %{"gain" => :gain_life, "lose" => :lose_life}
  @player_verbs (Map.keys(@card_verbs) ++ Map.keys(@life_verbs) ++ ["get", "reveal"])
                |> Enum.flat_map(&[{&1, &1}, {&1 <> "s", &1}])
                |> Map.new()

  @nth %{"second" => 2, "third" => 3, "fourth" => 4, "fifth" => 5, "sixth" => 6, "seventh" => 7}

  # Verbs with only a subject: "target creature you control explores".
  @intransitive %{"connives" => :connive, "explores" => :explore}

  @doc "The effect `text` (or tokens) is, all of it, or :error."
  @spec read(String.t() | [Lexer.token()]) :: {:ok, t()} | :error
  def read(text) when is_binary(text), do: read(Lexer.lex(text))

  def read(tokens) do
    case effect(tokens) do
      {:ok, effect, []} -> {:ok, effect}
      _ -> :error
    end
  end

  @doc """
  The effects of `text` when it's one subject with two predicates joined by
  "and" ("~ gets +X/+0 until end of turn and deals X damage to ..."), each
  with that subject, or :error.
  """
  @spec read_compound(String.t()) :: {:ok, [t()]} | :error
  def read_compound(text) do
    with {:ok, subject, rest} <- subject(Lexer.lex(text)),
         {:ok, first, [{:word, "and"} | rest]} <- predicate(subject, rest),
         {:ok, second, []} <- predicate(subject, rest) do
      {:ok, [first, second]}
    else
      _ -> :error
    end
  end

  @doc """
  The player (or object) `text` names as a subject, all of it ("you", "that
  player", "each opponent", "target player"), or :error.
  """
  @spec player(String.t()) :: {:ok, term()} | :error
  def player(text) do
    case subject(Lexer.lex(text)) do
      {:ok, subject, []} -> {:ok, subject}
      _ -> :error
    end
  end

  ## Effects

  defp effect([{:word, "until"}, {:word, "end"}, {:word, "of"}, {:word, "turn"}, :comma | rest]) do
    with {:ok, %{duration: nil} = effect, rest} <- prefixed_effect(rest),
         true <- effect.verb in [:get, :gain, :double_power, :double] do
      {:ok, %{effect | duration: :end_of_turn}, rest}
    else
      _ -> :error
    end
  end

  defp effect([{:word, "until"}, {:word, "your"}, {:word, "next"}, {:word, "turn"}, :comma | rest]) do
    with {:ok, %{duration: nil, verb: verb} = effect, rest} when verb in [:get, :gain] <-
           prefixed_effect(rest),
         do: {:ok, %{effect | duration: :your_next_turn}, rest},
         else: (_ -> :error)
  end

  # "For each card discarded this way, creatures you control get +1/+0 until end of turn."
  defp effect([{:word, "for"}, {:word, "each"} | rest]) do
    with {:ok, q, [:comma | rest]} <- Quantity.count(rest),
         {:ok, %__MODULE__{verb: :get, pt: {p, t}} = effect, rest}
         when is_integer(p) and is_integer(t) <-
           subject_effect(rest),
         do: {:ok, scaled(effect, q), rest},
         else: (_ -> :error)
  end

  # 701.21a, 701.26a: its controller's choice.
  defp effect([{:word, "tap"}, {:word, "or"}, {:word, "untap"} | rest]) do
    with {:ok, object, rest} <- object(rest),
         do: {:ok, %__MODULE__{verb: :tap_or_untap, object: object}, rest}
  end

  # 610.3: "exile target creature until ~ leaves the battlefield". 118.12: "counter target
  # spell unless its controller pays {3}".
  defp effect([{:word, verb} | rest]) when is_map_key(@imperatives, verb) do
    with {:ok, object, rest} <- object_and_namesakes(rest) do
      effect = %__MODULE__{verb: @imperatives[verb], object: object}

      case rest do
        [{:word, "unless"} | unless] when verb == "counter" ->
          with {:ok, rest} <- payer(unless),
               {:ok, cost, rest} <- unless_cost(rest) do
            {:ok, %{effect | verb: :counter_unless_pays, cost: cost}, rest}
          else
            _ -> :error
          end

        [
          {:word, "until"},
          :self,
          {:word, "leaves"},
          {:word, "the"},
          {:word, "battlefield"} | rest
        ] ->
          {:ok, %{effect | duration: :source_leaves}, rest}

        # 610.3: "until an opponent becomes the monarch": an event, to the end of the clause.
        [{:word, "until"} | event] when verb == "exile" ->
          with {:ok, events} <- Doppelgang.Oracle.Trigger.read(event),
               do: {:ok, %{effect | duration: {:until, events}}, []},
               else: (_ -> {:ok, effect, rest})

        _ ->
          {:ok, effect, rest}
      end
    end
  end

  defp effect([{:word, "the"}, {:word, "owner"}, {:word, "of"} | rest]) do
    with {:ok, object, rest} <- object(rest),
         do: top_or_bottom(object, rest)
  end

  # "Target creature's owner puts it on their choice of the top or bottom of their library."
  # "Target nonland permanent's owner puts it into their library second from the top or on
  # the bottom."
  defp effect([{:word, "target"} | rest] = tokens) do
    with {object, [{:word, last}, {:word, "owner"} | rest]} <-
           Enum.split_while(rest, &(not match?({:word, _}, &1))),
         noun when noun != nil <-
           %{"creature's" => {:type, :creature}, "permanent's" => {:noun, :permanent}}[last],
         {:ok, object, []} <- Object.parse([{:word, "target"} | object] ++ [noun]) do
      top_or_bottom(object, rest)
    else
      _ -> subject_effect(tokens)
    end
  end

  # 111.1: "create two 1/1 white Soldier creature tokens with lifelink"; "the exiled card's
  # owner creates an X/X blue Illusion creature token" (607.2a).
  # 707.2: "create a token that's a copy of target creature you control", "create two
  # tokens that are copies of ~, except they're 1/1" (`Doppelgang.Oracle.Copy`).
  defp effect([
         {:word, "the"},
         {:word, "exiled"},
         {:word, "card's"},
         {:word, "owner"},
         {:word, "creates"} | rest
       ]) do
    with {:ok, effect, rest} <- effect([{:word, "create"} | rest]),
         do: {:ok, %{effect | subject: {:ref, :exiled_owner}}, rest}
  end

  # "Its controller creates a 1/1 white Human creature token": the controller of the object
  # an effect before acted on (the destroyed permanent, the countered spell).
  defp effect([{:word, "its"}, {:word, "controller"}, {:word, "creates"} | rest]) do
    with {:ok, effect, rest} <- effect([{:word, "create"} | rest]),
         do: {:ok, %{effect | subject: {:ref, :its_controller}}, rest}
  end

  defp effect([{:word, "create"} | rest]) do
    with {:ok, n, rest} <- token_count(rest),
         {to, [token | rest]} when token in [{:noun, :token}, {:plural, {:noun, :token}}] <-
           tapped(rest),
         rest = with([{:word, w} | more] when w in ["that's", "that"] <- rest, do: more),
         rest = with([{:word, "are"} | more] <- rest, do: more),
         {:ok, object, exceptions, rest} <- Copy.read(rest) do
      copy = %{copy_of: object, except: exceptions}

      # "... and that's tapped and attacking".
      {to, rest} =
        with [{:word, "and"}, {:word, w} | more] when w in ["that's", "that"] <- rest,
             more = with([{:word, "are"} | more] <- more, do: more),
             {said, []} when said != nil and to == nil <- tapped(more) do
          {said, []}
        else
          _ -> {to, rest}
        end

      {n, rest} =
        with [{:word, "for"}, {:word, "each"} | more] <- rest,
             1 <- n,
             {:ok, q, more} <- Quantity.count(more) do
          {{:quantity, q}, more}
        else
          _ -> {n, rest}
        end

      {:ok, %__MODULE__{verb: :create, amount: n, token: copy, to: to}, rest}
    else
      _ -> create_token(rest)
    end
  end

  # 613.1b: "gain control of target creature until end of turn", "... for as long as ~
  # remains on the battlefield" (611.2b).
  defp effect([{:word, gain}, {:word, "control"}, {:word, "of"} | rest])
       when gain in ["gain", "gains"] do
    with {:ok, object, rest} <- object(rest) do
      effect = %__MODULE__{verb: :gain_control, object: object}

      case while_on_battlefield(rest) do
        {:ok, rest} -> {:ok, %{effect | duration: :source_leaves}, rest}
        :error -> until_end_of_turn(effect, rest)
      end
    end
  end

  # 701.12: "exchange control of target noncreature spell and target creature".
  defp effect([{:word, "exchange"}, {:word, "control"}, {:word, "of"} | rest]) do
    with {:ok, a, [{:word, "and"} | rest]} <- object(rest),
         {:ok, b, rest} <- object(rest),
         do: {:ok, %__MODULE__{verb: :exchange_control, subject: a, object: b}, rest}
  end

  # 601.2d: "distribute four +1/+1 counters among any number of target creatures you
  # control".
  defp effect([{:word, "distribute"} | rest]) do
    with {:ok, counter, [{:word, "among"} | rest]} <- count(rest),
         {:ok, object, rest} <- object(rest),
         do: {:ok, %__MODULE__{verb: :distribute, counters: [counter], object: object}, rest}
  end

  # 701.10e: "double the number of each kind of counter on up to two target creatures".
  defp effect([
         {:word, "double"},
         {:word, "the"},
         {:word, "number"},
         {:word, "of"},
         {:word, "each"},
         {:word, "kind"},
         {:word, "of"},
         {:word, "counter"},
         {:word, "on"} | rest
       ]) do
    with {:ok, object, rest} <- object(rest),
         do:
           {:ok, %__MODULE__{verb: :double_counters, counters: [{:each, nil}], object: object},
            rest}
  end

  # 701.10a: "double target creature's power until end of turn": it gets +X/+0, X its power.
  defp effect([
         {:word, "double"},
         {:word, "target"},
         {:word, "creature's"},
         {:word, "power"} | rest
       ]) do
    with {:ok, object, []} <- Object.parse([{:word, "target"}, {:type, :creature}]),
         {:ok, effect, rest} <-
           until_end_of_turn(%__MODULE__{verb: :double_power, object: object}, rest) do
      case rest do
        # "... and it gains first strike": the same creature.
        [{:word, "and"}, {:word, "it"}, {:word, gain} | more] when gain in ["gain", "gains"] ->
          with {:ok, keywords, more} <- keywords(more, []),
               do: {:ok, %{effect | keywords: keywords}, more}

        _ ->
          {:ok, effect, rest}
      end
    end
  end

  # 701.10a-b: "double the power and toughness of each creature you control until end of
  # turn", "double ~'s power until end of turn" (`keywords`: which of the two).
  defp effect([
         {:word, "double"},
         {:word, "the"},
         {:word, "power"},
         {:word, "and"},
         {:word, "toughness"},
         {:word, "of"} | rest
       ]) do
    with {:ok, object, rest} <- object(rest) do
      until_end_of_turn(
        %__MODULE__{verb: :double, object: object, keywords: [:power, :toughness]},
        rest
      )
    end
  end

  # "Double the power of target creature you control until end of turn".
  defp effect([
         {:word, "double"},
         {:word, "the"},
         {:word, "power"},
         {:word, "of"} | rest
       ]) do
    with {:ok, object, rest} <- object(rest) do
      until_end_of_turn(%__MODULE__{verb: :double, object: object, keywords: [:power]}, rest)
    end
  end

  defp effect([{:word, "double"}, :self, {:word, "'s"}, {:word, "power"} | rest]) do
    with {:ok, object, []} <- object([:self]),
         do:
           until_end_of_turn(%__MODULE__{verb: :double, object: object, keywords: [:power]}, rest)
  end

  # 613.4d: "switch target creature's power and toughness until end of turn".
  defp effect([
         {:word, "switch"},
         {:word, "target"},
         {:word, "creature's"},
         {:word, "power"},
         {:word, "and"},
         {:word, "toughness"} | rest
       ]) do
    with {:ok, object, []} <- Object.parse([{:word, "target"}, {:type, :creature}]),
         do: until_end_of_turn(%__MODULE__{verb: :switch_pt, object: object}, rest)
  end

  # 701.10e: "double the number of +1/+1 counters on those creatures".
  defp effect([
         {:word, "double"},
         {:word, "the"},
         {:word, "number"},
         {:word, "of"},
         {:plural, {:counter, kind}},
         {:word, "on"} | rest
       ]) do
    with {:ok, object, rest} <- object(rest),
         do:
           {:ok, %__MODULE__{verb: :double_counters, counters: [{kind, nil}], object: object},
            rest}
  end

  # 122.8: "remove all charge counters from ~".
  defp effect([
         {:word, "remove"},
         {:word, "all"},
         {:plural, {:counter, kind}},
         {:word, "from"} | rest
       ]) do
    with {:ok, object, rest} <- object(rest),
         do:
           {:ok, %__MODULE__{verb: :remove_counters, counters: [{kind, :all}], object: object},
            rest}
  end

  # 122.8: "remove a -1/-1 counter from ~".
  defp effect([{:word, "remove"} | rest]) do
    with {:ok, [counter], [{:word, "from"} | rest]} <- counters(rest, []),
         {:ok, object, rest} <- object(rest),
         do: {:ok, %__MODULE__{verb: :remove_counters, counters: [counter], object: object}, rest}
  end

  # 701.24: "shuffle your library".
  defp effect([{:word, "shuffle"}, {:word, "your"}, {:word, "library"} | rest]),
    do: {:ok, %__MODULE__{verb: :shuffle_library, subject: {:ref, :you}}, rest}

  # 701.24: "shuffle ~ and target creature ... into their owners' libraries", each one.
  defp effect([{:word, "shuffle"} | rest]) do
    with {:ok, objects, rest} <- objects(rest, []),
         {:ok, rest} <- into_libraries(rest, length(objects)) do
      {:ok, %__MODULE__{verb: :shuffle_into_library, object: objects}, rest}
    end
  end

  # 400.3: "each player returns to the battlefield all ... cards in their graveyard":
  # every graveyard's cards, each under its owner's control.
  defp effect([{:word, "each"}, {:noun, :player}, {:word, "returns"} | rest]) do
    with {:ok, %__MODULE__{} = effect, rest} <- effect([{:word, "return"} | rest]),
         do: {:ok, %{effect | subject: {:ref, :each_player}}, rest}
  end

  # "Return to the battlefield all permanent cards ...": the same, the destination first.
  defp effect([{:word, "return"}, {:word, "to"} | rest]) do
    with {:ok, to, rest} <- destination(rest),
         {:ok, object, rest} <- object(rest),
         do: {:ok, onto(%__MODULE__{verb: :return, object: object, to: to}), rest}
  end

  defp effect([{:word, "return"} | rest]) do
    with {:ok, object, [{:word, "to"} | rest]} <- object_and_namesakes(rest),
         {:ok, to, rest} <- destination(rest),
         do: {:ok, onto(%__MODULE__{verb: :return, object: object, to: to}), rest}
  end

  # "Put ~'s counters on that creature": each counter it has (or had as it last existed).
  defp effect([{:word, "put"}, :self, {:word, "'s"}, {:word, "counters"}, {:word, "on"} | rest]) do
    with {:ok, object, rest} <- object(rest),
         do: {:ok, %__MODULE__{verb: :put_source_counters, object: object}, rest}
  end

  # 701.14a: "have it fight target creature": the same fight as "it fights target creature".
  defp effect([{:word, "have"} | rest]) do
    with {:ok, subject, [{:word, "fight"} | rest]} <- object(rest),
         {:ok, object, rest} <- object(rest),
         do: {:ok, %__MODULE__{verb: :fight, subject: subject, object: object}, rest}
  end

  # 701.3a: "attach an Equipment that was attached to ~ to that creature", "attach it to
  # target creature you control".
  defp effect([{:word, "attach"} | rest]) do
    with {:ok, attached, [{:word, "to"} | rest]} <- object(rest),
         {:ok, object, rest} <- object(rest),
         do: {:ok, %__MODULE__{verb: :attach, subject: attached, object: object}, rest}
  end

  defp effect([{:word, "put"} | rest]) do
    with :error <- put_counters(rest),
         {:ok, object, rest} <- object(rest),
         {:ok, to, rest} <- put_where(rest),
         do: {:ok, onto(%__MODULE__{verb: :put, object: object, to: to}), rest}
  end

  defp effect([{:word, verb} | _] = tokens)
       when verb in ["deal", "deals"] or is_map_key(@player_verbs, verb),
       do: predicate(nil, tokens)

  defp effect(tokens), do: subject_effect(tokens)

  defp prefixed_effect([{:word, "double"} | _] = tokens), do: effect(tokens)
  defp prefixed_effect(tokens), do: subject_effect(tokens)

  # "You untap up to six lands": the same as "untap up to six lands".
  defp subject_effect([{:word, "you"}, {:word, verb} | _] = tokens) when verb in ["tap", "untap"],
    do: effect(tl(tokens))

  defp subject_effect(tokens) do
    with {:ok, subject, rest} <- subject(tokens), do: predicate(subject, rest)
  end

  # A player ("you", "that player", "each opponent") or an object.
  # "You and permanents you control gain hexproof": each of them, in turn.
  defp subject([{:word, "you"}, {:word, "and"} | rest]) do
    with {:ok, object, rest} <- object(rest), do: {:ok, {:and, {:ref, :you}, object}, rest}
  end

  # "~ and target Frog you control can't be blocked this turn": each of them, too.
  defp subject([:self, {:word, "and"}, {:word, "target"} | _] = [_, _ | rest]) do
    with {:ok, object, rest} <- object(rest), do: {:ok, {:and, {:ref, :self}, object}, rest}
  end

  defp subject([{:word, "you"} | rest]), do: {:ok, {:ref, :you}, rest}

  defp subject([
         {:word, "that"},
         {:noun, :player},
         {:word, "or"},
         {:word, "that"},
         {:word, "planeswalker's"},
         {:word, "controller"} | rest
       ]),
       do: {:ok, {:ref, :that_player}, rest}

  defp subject([{:word, "that"}, {:noun, :player} | rest]), do: {:ok, {:ref, :that_player}, rest}

  # "Put target creature into its owner's library .... Its controller gains 3 life": of what
  # an effect before acted on.
  defp subject([{:word, "its"}, {:word, "controller"}, {:word, verb} | _] = tokens)
       when is_map_key(@player_verbs, verb),
       do: {:ok, {:ref, :its_controller}, Enum.drop(tokens, 2)}

  # "Put each creature card milled this way onto the battlefield. They gain haste": the
  # permanents just acted on.
  defp subject([{:word, "they"}, {:word, "gain"}, {:keyword, _} | _] = tokens),
    do: {:ok, {:ref, :those}, tl(tokens)}

  # "Whenever an opponent draws a card, they lose 2 life": the player mentioned before, for
  # what only a player does.
  defp subject([{:word, "they"}, {:word, verb} | _] = tokens)
       when is_map_key(@player_verbs, verb),
       do: {:ok, {:ref, :that_player}, tl(tokens)}

  defp subject([{:word, "that"}, {:word, whose}, {:word, "controller"} | rest])
       when whose in ["spell's", "source's"],
       do: {:ok, {:ref, :event_player}, rest}

  defp subject([
         {:word, "each"},
         {:noun, :player},
         {:word, "who"},
         {:word, "controls"},
         {:word, "a"},
         {:noun, :permanent},
         {:word, "named"},
         :self | rest
       ]),
       do: {:ok, {:ref, :same_name}, rest}

  defp subject(tokens), do: object(tokens)

  # "put a number of +1/+1 counters on that creature equal to the difference".
  defp put_counters([
         {:word, "a"},
         {:word, "number"},
         {:word, "of"},
         {:plural, {:counter, kind}},
         {:word, "on"} | rest
       ]) do
    with {:ok, object, [{:word, "equal"}, {:word, "to"} | rest]} <- object(rest),
         {:ok, q, rest} <- Quantity.parse(rest) do
      {:ok, %__MODULE__{verb: :put_counters, counters: [{kind, {:quantity, q}}], object: object},
       rest}
    else
      _ -> :error
    end
  end

  # "Put a number of +1/+1 counters equal to its power on up to one target creature".
  defp put_counters([
         {:word, "a"},
         {:word, "number"},
         {:word, "of"},
         {:plural, {:counter, kind}},
         {:word, "equal"},
         {:word, "to"} | rest
       ]) do
    with {:ok, q, [{:word, "on"} | rest]} <- Quantity.parse(rest),
         {:ok, object, rest} <- object(rest) do
      {:ok, %__MODULE__{verb: :put_counters, counters: [{kind, {:quantity, q}}], object: object},
       rest}
    else
      _ -> :error
    end
  end

  # "Put a +1/+1 counter on target creature for each land you control": that many times as many.
  defp put_counters(tokens) do
    with {:ok, counters, [{:word, "on"} | rest]} <- counters(tokens, []),
         {:ok, object, rest} <- object(rest) do
      {counters, rest} = counters_per_each(counters, rest)
      {:ok, %__MODULE__{verb: :put_counters, counters: counters, object: object}, rest}
    else
      _ -> :error
    end
  end

  defp counters_per_each([{kind, n}], [{:word, "for"}, {:word, "each"} | each] = rest)
       when is_integer(n) do
    case Quantity.count(each) do
      {:ok, q, rest} -> {[{kind, {:quantity, if(n == 1, do: q, else: {:times, n, q})}}], rest}
      :error -> {[{kind, n}], rest}
    end
  end

  # "For every three cards in your graveyard": one for each whole three.
  defp counters_per_each(
         [{kind, 1}],
         [{:word, "for"}, {:word, "every"}, {:number, n} | each] = rest
       )
       when is_integer(n) do
    case Quantity.count(each) do
      {:ok, q, rest} -> {[{kind, {:quantity, {:per, n, q}}}], rest}
      :error -> {[{kind, 1}], rest}
    end
  end

  defp counters_per_each(counters, rest), do: {counters, rest}

  # What a payer pays: mana (once, or for each of something), or "mana equal to" an amount.
  defp unless_cost([{:word, "mana"}, {:word, "equal"}, {:word, "to"} | rest]) do
    with {:ok, q, rest} <- Quantity.parse(rest), do: {:ok, {:amount, q}, rest}
  end

  defp unless_cost(tokens) do
    case Enum.split_while(tokens, &match?({:mana, _}, &1)) do
      {[_ | _] = mana, [{:word, "for"}, {:word, "each"} | rest]} ->
        with {:ok, count, rest} <- Quantity.count(rest),
             do: {:ok, {:for_each, mana_cost(mana), count}, rest}

      {[_ | _] = mana, rest} ->
        {:ok, mana_cost(mana), rest}

      _ ->
        :error
    end
  end

  defp mana_cost(mana), do: for({:mana, m} <- mana, do: if(m == :x, do: :X, else: m))

  defp payer([{:word, "its"}, {:word, "controller"}, {:word, "pays"} | rest]), do: {:ok, rest}
  defp payer([{:word, "they"}, {:word, "pay"} | rest]), do: {:ok, rest}
  defp payer(_), do: :error

  defp put_where([{:word, "into"}, {:word, "your"}, {:word, "hand"} | rest]),
    do: {:ok, :hand, rest}

  defp put_where([{:word, "onto"}, {:word, "the"}, {:word, "battlefield"} | rest]) do
    case enters(rest, %{}) do
      {onto, rest} when onto == %{} -> {:ok, :battlefield, rest}
      {%{tapped: true} = onto, rest} when map_size(onto) == 1 -> {:ok, :battlefield_tapped, rest}
      {onto, rest} -> {:ok, {:battlefield, onto}, rest}
    end
  end

  # 401.4: "on top of" / "on the bottom of" its owner's (or your) library.
  defp put_where([{:word, "on"}, {:word, "top"}, {:word, "of"} | rest]),
    do: library_position(:top, rest)

  defp put_where([{:word, "on"}, {:word, "the"}, {:word, "bottom"}, {:word, "of"} | rest]),
    do: library_position(:bottom, rest)

  # 401.7: "just beneath the top X cards of that library": how many from the top it is then.
  defp put_where([
         {:word, "into"},
         {:word, "its"},
         {:word, "owner's"},
         {:word, "library"},
         {:word, "just"},
         {:word, "beneath"},
         {:word, "the"},
         {:word, "top"},
         {:number, n},
         cards,
         {:word, "of"},
         {:word, "that"},
         {:word, "library"} | rest
       ])
       when cards in [{:noun, :card}, {:plural, {:noun, :card}}],
       do:
         {:ok, {:library, {:from_top, if(n == :x, do: {:amount, {:plus, 1, :x}}, else: n + 1)}},
          rest}

  defp put_where([{:word, "into"} | rest]), do: library_position(:nth, rest)

  defp put_where(_), do: :error

  # 614.1c: how it enters, in any order: "tapped", "under your control" (as it would),
  # "under its owner's control", "with a lifelink counter on it".
  defp enters([{:word, "tapped"} | rest], acc), do: enters(rest, Map.put(acc, :tapped, true))

  defp enters([{:word, "under"}, {:word, "your"}, {:word, "control"} | rest], acc),
    do: enters(rest, acc)

  defp enters([{:word, "under"}, {:word, whose}, {:word, owner}, {:word, "control"} | rest], acc)
       when whose in ["its", "their"] and owner in ["owner's", "owners'"],
       do: enters(rest, Map.put(acc, :owner, true))

  # 122.6: "with two additional +1/+1 counters on it": besides any it would enter with.
  defp enters([{:word, "with"}, n, {:word, "additional"} | rest], acc),
    do: enters([{:word, "with"}, n | rest], acc)

  defp enters([{:word, "with"} | with_counters] = tokens, acc) do
    case counters(with_counters, []) do
      {:ok, counters, [{:word, "on"}, {:word, it} | rest]} when it in ["it", "them"] ->
        if Enum.all?(counters, fn {_, n} -> is_integer(n) end),
          do: enters(rest, Map.put(acc, :counters, Map.new(counters))),
          else: {acc, tokens}

      _ ->
        {acc, tokens}
    end
  end

  defp enters(tokens, acc), do: {acc, tokens}

  # How what's put onto the battlefield enters is said with where it's put.
  defp onto(%{to: {:battlefield, onto}} = effect), do: %{effect | to: :battlefield, onto: onto}
  defp onto(effect), do: effect

  # "In any order": several cards go in the order they were chosen, which is the player's.
  defp library_position(position, rest) do
    case rest do
      # 401.4: "into its owner's library third from the top".
      [
        {:word, "its"},
        {:word, "owner's"},
        {:word, "library"},
        {:word, nth},
        {:word, "from"},
        {:word, "the"},
        {:word, "top"} | rest
      ]
      when position == :nth and is_map_key(@nth, nth) ->
        {:ok, {:library, {:from_top, @nth[nth]}}, rest}

      _ when position == :nth ->
        :error

      [{:word, "its"}, {:word, "owner's"}, {:word, "library"} | rest] ->
        {:ok, {:library, position}, any_order(rest)}

      [{:word, "your"}, {:word, "library"} | rest] ->
        {:ok, {:library, position}, any_order(rest)}

      _ ->
        :error
    end
  end

  defp any_order([{:word, "in"}, {:word, "any"}, {:word, "order"} | rest]), do: rest
  defp any_order(rest), do: rest

  # 701.50a: "connives N" (once without N).
  defp predicate(subject, [{:word, "connives"}, {:number, n} | rest]) when subject != nil,
    do: {:ok, %__MODULE__{verb: :connive, subject: subject, amount: n}, rest}

  defp predicate(subject, [{:word, verb} | rest])
       when subject != nil and is_map_key(@intransitive, verb),
       do: {:ok, %__MODULE__{verb: @intransitive[verb], subject: subject}, rest}

  # A permanent "becomes prepared": its controller may cast a copy of its spell face.
  defp predicate(subject, [{:word, "becomes"}, {:word, "prepared"} | rest]) when subject != nil,
    do: {:ok, %__MODULE__{verb: :prepare, subject: subject}, rest}

  # 702.26: "target creature phases out", "up to that many other target artifacts ...
  # phase out".
  defp predicate(subject, [{:word, phase}, {:word, "out"} | rest])
       when subject != nil and phase in ["phase", "phases"],
       do: {:ok, %__MODULE__{verb: :phase_out, subject: subject}, rest}

  # 613.1f: "that permanent loses all abilities for as long as ~ remains on the
  # battlefield" (or until end of turn).
  defp predicate(subject, [{:word, w}, {:word, "all"}, {:plural, {:noun, :ability}} | rest])
       when subject != nil and w in ["loses", "lose"] do
    effect = %__MODULE__{verb: :lose_abilities, subject: subject}

    case while_on_battlefield(rest) do
      {:ok, rest} -> {:ok, %{effect | duration: :source_leaves}, rest}
      :error -> until_end_of_turn(effect, rest)
    end
  end

  # 614.1c: "that creature enters with an additional +1/+1 counter on it", of a spell as
  # it resolves.
  defp predicate(subject, [{:word, "enters"}, {:word, "with"}, n, {:word, "additional"} | rest])
       when subject != nil do
    case counters([n | rest], []) do
      {:ok, [counter], [{:word, "on"}, {:word, "it"} | rest]} ->
        # "... for each Dog and/or Wolf you control": counted as it enters.
        {counters, rest} = counters_per_each([counter], rest)
        {:ok, %__MODULE__{verb: :enters_with, subject: subject, counters: counters}, rest}

      _ ->
        :error
    end
  end

  # 701.14a: fight.
  defp predicate(subject, [{:word, "fights"} | rest]) when subject != nil do
    with {:ok, object, rest} <- object(rest),
         do: {:ok, %__MODULE__{verb: :fight, subject: subject, object: object}, rest}
  end

  defp predicate(subject, [
         {:word, negative},
         {:word, "untap"},
         {:word, "during"},
         {:word, whose},
         {:word, "controller's"},
         {:word, "next"},
         {:word, "untap"},
         {:word, "step"} | rest
       ])
       when subject != nil and {negative, whose} in [{"doesn't", "its"}, {"don't", "their"}],
       do: {:ok, %__MODULE__{verb: :skip_untap, subject: subject}, rest}

  # 701.21a: "each player sacrifices a creature", "target player sacrifices two creatures
  # of their choice".
  defp predicate(subject, [{:word, sacrifice} | rest])
       when subject != nil and sacrifice in ["sacrifice", "sacrifices"] do
    with {:ok, object, rest} <- object(rest) do
      rest =
        case rest do
          [{:word, "of"}, {:word, "their"}, {:word, "choice"} | rest] -> rest
          rest -> rest
        end

      {:ok, %__MODULE__{verb: :sacrifice, subject: subject, object: object}, rest}
    end
  end

  # 702.16: protection from a quality chosen as it resolves.
  # 702.16j: "gains protection from everything".
  defp predicate(subject, [
         {:word, gain},
         {:word, "protection"},
         {:word, "from"},
         {:word, "everything"} | rest
       ])
       when gain in ["gain", "gains"] do
    effect = %__MODULE__{verb: :gain, subject: subject, keywords: [{:protection, :everything}]}
    until_end_of_turn(effect, rest)
  end

  defp predicate(subject, [
         {:word, gain},
         {:word, "protection"},
         {:word, "from"},
         {:plural, {:type, type}} | rest
       ])
       when gain in ["gain", "gains"] and type != :artifact do
    keywords = [{:protection, {:type, type}}]
    until_end_of_turn(%__MODULE__{verb: :gain, subject: subject, keywords: keywords}, rest)
  end

  defp predicate(subject, [
         {:word, gain},
         {:word, "protection"},
         {:word, "from"},
         {:colour, colour} | rest
       ])
       when gain in ["gain", "gains"] do
    keywords = [{:protection, {:colour, colour}}]
    until_end_of_turn(%__MODULE__{verb: :gain, subject: subject, keywords: keywords}, rest)
  end

  defp predicate(subject, [{:word, gain}, {:word, "protection"}, {:word, "from"} | rest])
       when gain in ["gain", "gains"] do
    {choices, rest} =
      case rest do
        [{:plural, {:type, :artifact}}, {:word, "or"}, {:word, "from"} | rest] ->
          {[:artifacts], rest}

        [{:word, "colorless"}, {:word, "or"}, {:word, "from"} | rest] ->
          {[:colourless], rest}

        rest ->
          {[], rest}
      end

    case rest do
      [
        {:word, "the"},
        {:word, "color"},
        {:word, "of"},
        {:word, "your"},
        {:word, "choice"} | rest
      ] ->
        until_end_of_turn(
          %__MODULE__{verb: :protection_choice, subject: subject, choices: choices},
          rest
        )

      _ ->
        :error
    end
  end

  # 701.12: "an opponent gains control of ~".
  defp predicate(subject, [{:word, gain}, {:word, "control"}, {:word, "of"} | _] = tokens)
       when subject != nil and gain in ["gain", "gains"] do
    with {:ok, effect, rest} <- effect(tokens), do: {:ok, %{effect | subject: subject}, rest}
  end

  # "Can't be the target of spells or abilities your opponents control this turn."
  defp predicate(subject, [
         {:word, "can't"},
         {:word, "be"},
         {:word, "the"},
         {:word, "target"},
         {:word, "of"},
         {:plural, {:noun, :spell}},
         {:word, "or"},
         {:plural, {:noun, :ability}},
         {:word, "your"},
         {:plural, {:noun, :opponent}},
         {:word, "control"},
         {:word, "this"},
         {:word, "turn"} | rest
       ])
       when subject != nil,
       do: {:ok, %__MODULE__{verb: :shield, subject: subject, duration: :end_of_turn}, rest}

  # 702.3b: "can attack this turn as though it didn't have defender".
  defp predicate(subject, [
         {:word, "can"},
         {:word, "attack"},
         {:word, "this"},
         {:word, "turn"},
         {:word, "as"},
         {:word, "though"},
         {:word, "it"},
         {:word, "didn't"},
         {:word, "have"},
         {:keyword, :defender} | rest
       ])
       when subject != nil,
       do:
         {:ok,
          %__MODULE__{
            verb: :gain,
            subject: subject,
            keywords: [:attacks_despite_defender],
            duration: :end_of_turn
          }, rest}

  # Restrictions this turn, kept with its keywords (`Doppelgang.Combat`).
  defp predicate(subject, [{:word, "can't"} | rest]) when subject != nil do
    with {:ok, restrictions, rest} <- restrictions(rest),
         do:
           {:ok,
            %__MODULE__{
              verb: :gain,
              subject: subject,
              keywords: restrictions,
              duration: :end_of_turn
            }, rest}
  end

  # "Up to two target creatures each get +1/+1 until end of turn."
  defp predicate(subject, [{:word, "each"} | rest]) when subject != nil,
    do: predicate(subject, rest)

  # "It gets an additional -1/-1 until end of turn for each ...".
  defp predicate(subject, [
         {:word, get},
         {:word, "an"},
         {:word, "additional"},
         {:mod, _, _} = m | rest
       ])
       when get in ["get", "gets"],
       do: predicate(subject, [{:word, get}, m | rest])

  defp predicate(subject, [{:word, get}, {:mod, p, t} | rest]) when get in ["get", "gets"] do
    effect = %__MODULE__{verb: :get, subject: subject, pt: {p, t}}

    case rest do
      # "gets +2/+0 and gains "When this creature dies, ..."": a quoted ability.
      [
        {:word, "and"},
        {:word, gain},
        :open_ability,
        {:number, i},
        :close_ability | rest
      ]
      when gain in ["gain", "gains"] ->
        until_end_of_turn(%{effect | quote: i}, rest)

      [{:word, "and"}, {:word, gain} | rest] when gain in ["gain", "gains"] ->
        with {:ok, keywords, rest} <- keywords(rest, []) do
          {effect, rest} = quoted_after_keywords(%{effect | keywords: keywords}, rest)
          until_end_of_turn(effect, rest)
        end

      _ ->
        until_end_of_turn(effect, rest)
    end
  end

  # "Creatures you control have base power and toughness X/X until end of turn."
  defp predicate(subject, [
         {:word, have},
         {:word, "base"},
         {:word, "power"},
         {:word, "and"},
         {:word, "toughness"},
         {:pt, p, t} | rest
       ])
       when have in ["have", "has"] and subject != nil and
              (is_integer(p) or p == :x) and (is_integer(t) or t == :x) do
    until_end_of_turn(%__MODULE__{verb: :set_base, subject: subject, pt: {p, t}}, rest)
  end

  defp predicate(subject, [{:word, "also"} | rest]) when subject != nil,
    do: predicate(subject, rest)

  # "gains your choice of double strike or lifelink until end of turn": one keyword chosen
  # as it resolves.
  defp predicate(subject, [
         {:word, gain},
         {:word, "your"},
         {:word, "choice"},
         {:word, "of"},
         {:keyword, first} | rest
       ])
       when gain in ["gain", "gains"] and subject != nil do
    with {:ok, choices, rest} <- one_of(rest, [first]) do
      until_end_of_turn(
        %__MODULE__{verb: :keyword_choice, subject: subject, choices: choices},
        rest
      )
    end
  end

  defp predicate(subject, [{:word, gain}, {:keyword, _} | _] = tokens)
       when gain in ["gain", "gains"] do
    rest = tl(tokens)

    with {:ok, keywords, rest} <- keywords(rest, []) do
      case rest do
        # "gains trample and gets +X/+X": the same effect as "gets ... and gains ...".
        [{:word, "and"}, {:word, get}, {:mod, p, t} | rest] when get in ["get", "gets"] ->
          until_end_of_turn(
            %__MODULE__{verb: :get, subject: subject, pt: {p, t}, keywords: keywords},
            rest
          )

        rest ->
          until_end_of_turn(
            %__MODULE__{verb: :gain, subject: subject, keywords: keywords},
            rest
          )
      end
    end
  end

  defp predicate(subject, [{:word, deal} | rest]) when deal in ["deal", "deals"] do
    with {:ok, first, rest} <- damage(rest) do
      effect = %__MODULE__{verb: :damage, subject: subject}

      case rest do
        [{:word, "and"} | more] ->
          more = theirs(first, more)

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

  # "Draw two cards", "each player draws a card", "target player mills three cards".
  defp predicate(subject, [{:word, verb} | rest]) when is_map_key(@player_verbs, verb) do
    with {:ok, effect, rest} <- player_predicate(subject, @player_verbs[verb], rest),
         do: for_each(effect, rest)
  end

  defp predicate(_subject, _tokens), do: :error

  # "Draw a card for each creature you control", "you gain 1 life for each ...": the amount
  # times what's counted.
  defp for_each(%__MODULE__{amount: n} = effect, [{:word, "for"}, {:word, "each"} | rest])
       when is_integer(n) do
    case Quantity.count(rest) do
      {:ok, q, rest} when n == 1 -> {:ok, %{effect | amount: {:quantity, q}}, rest}
      {:ok, q, rest} -> {:ok, %{effect | amount: {:quantity, {:times, n, q}}}, rest}
      :error -> :error
    end
  end

  defp for_each(effect, rest), do: {:ok, effect, rest}

  # "Draw cards equal to the greatest power among creatures you control": the amount a quantity.
  defp player_predicate(
         subject,
         verb,
         [{:plural, {:noun, :card}}, {:word, "equal"}, {:word, "to"} | rest]
       )
       when is_map_key(@card_verbs, verb) do
    with {:ok, q, rest} <- Quantity.parse(rest) do
      {:ok, %__MODULE__{verb: @card_verbs[verb], subject: subject, amount: {:quantity, q}}, rest}
    end
  end

  # "Draw half X cards, rounded down": half of X.
  defp player_predicate(subject, verb, [
         {:word, "half"},
         {:number, n},
         {:plural, {:noun, :card}},
         :comma | rest
       ])
       when is_map_key(@card_verbs, verb) do
    with {:ok, q, rest} <- Quantity.parse([{:word, "half"}, {:number, n}, :comma | rest]),
         do:
           {:ok, %__MODULE__{verb: @card_verbs[verb], subject: subject, amount: {:quantity, q}},
            rest}
  end

  # "You lose half your life, rounded up".
  defp player_predicate(
         subject,
         verb,
         [{:word, "half"}, {:word, "your"}, {:word, "life"} | _] = q
       )
       when is_map_key(@life_verbs, verb) do
    with {:ok, q, rest} <- Quantity.parse(q),
         do:
           {:ok, %__MODULE__{verb: @life_verbs[verb], subject: subject, amount: {:quantity, q}},
            rest}
  end

  defp player_predicate(subject, verb, rest) when is_map_key(@card_verbs, verb) do
    effect = %__MODULE__{verb: @card_verbs[verb], subject: subject}

    case {verb, rest} do
      # 701.9a: "discard your hand", every card in it.
      {"discard", [{:word, whose}, {:word, "hand"} | rest]} when whose in ["your", "their"] ->
        {:ok, %{effect | verb: :discard_hand}, rest}

      {_, rest} ->
        case cards(rest) do
          # 701.9b: "discards two cards at random".
          {:ok, n, [{:word, "at"}, {:word, "random"} | rest]}
          when verb == "discard" and not is_tuple(n) ->
            {:ok, %{effect | verb: :discard_random, amount: n}, rest}

          {:ok, n, rest} ->
            {:ok, %{effect | amount: n}, rest}

          :error ->
            :error
        end
    end
  end

  # "you gain life equal to its toughness": the amount a quantity.
  defp player_predicate(subject, verb, [{:word, "life"}, {:word, "equal"}, {:word, "to"} | rest])
       when is_map_key(@life_verbs, verb) do
    case Quantity.parse(rest) do
      {:ok, q, rest} ->
        {:ok, %__MODULE__{verb: @life_verbs[verb], subject: subject, amount: {:quantity, q}},
         rest}

      :error ->
        :error
    end
  end

  # 104.3e: "that player loses the game".
  defp player_predicate(subject, "lose", [{:word, "the"}, {:word, "game"} | rest]),
    do: {:ok, %__MODULE__{verb: :lose_game, subject: subject}, rest}

  defp player_predicate(subject, verb, rest) when is_map_key(@life_verbs, verb) do
    case amount(rest) do
      {:ok, n, [{:word, "life"} | rest]} ->
        {:ok, %__MODULE__{verb: @life_verbs[verb], subject: subject, amount: n}, rest}

      _ ->
        :error
    end
  end

  # 122.1f: "they get that many poison counters".
  defp player_predicate(subject, "get", rest) when hd(rest) != :energy do
    with {:ok, n, [{:word, "poison"}, {:word, counters} | rest]}
         when counters in ["counter", "counters"] <- amount(rest),
         do: {:ok, %__MODULE__{verb: :get_poison, subject: subject, amount: n}, rest},
         else: (_ -> player_predicate(subject, "get_rad", rest))
  end

  # 728.1: "target player gets four rad counters".
  defp player_predicate(subject, "get_rad", rest) do
    with {:ok, n, [{:word, "rad"}, {:word, counters} | rest]}
         when counters in ["counter", "counters"] <- amount(rest),
         do: {:ok, %__MODULE__{verb: :get_rad, subject: subject, amount: n}, rest},
         else: (_ -> :error)
  end

  # 107.14: "you get {E}{E}".
  defp player_predicate(subject, "get", [:energy | _] = rest) do
    {energy, rest} = Enum.split_while(rest, &(&1 == :energy))
    {:ok, %__MODULE__{verb: :get_energy, subject: subject, amount: length(energy)}, rest}
  end

  defp player_predicate(subject, "reveal", [{:word, "their"}, {:word, "hand"} | rest]),
    do: {:ok, %__MODULE__{verb: :reveal_hand, subject: subject}, rest}

  defp player_predicate(_subject, _verb, _rest), do: :error

  # How many cards: "a card", "two cards", "up to two cards", "any number of cards" (`{min, max}`, max :any; read by
  # `Doppelgang.Oracle.Object`), "X cards", "that many cards".
  defp cards(tokens) do
    any_number? = match?([{:word, "any"}, {:word, "number"} | _], tokens)

    case Object.parse(tokens) do
      {:ok, %Object{nouns: [[{:noun, :card}]], adjectives: [], qualifiers: [], other: false} = o,
       rest} ->
        case o do
          %{determiner: :a} -> {:ok, 1, rest}
          %{determiner: :count, count: {n, n}} -> {:ok, n, rest}
          %{determiner: :count, count: {min, max}} when is_integer(max) -> {:ok, {min, max}, rest}
          %{determiner: :count, count: {0, :any}} when any_number? -> {:ok, {0, :any}, rest}
          _ -> card_amount(tokens)
        end

      _ ->
        card_amount(tokens)
    end
  end

  defp card_amount(tokens) do
    case amount(tokens) do
      {:ok, :that_many, [card, {:word, "plus"}, {:number, n} | rest]}
      when card in [{:noun, :card}, {:plural, {:noun, :card}}] and is_integer(n) ->
        {:ok, {:that_many, :plus, n}, rest}

      {:ok, n, [card | rest]}
      when card in [{:noun, :card}, {:plural, {:noun, :card}}] and n != :that_much ->
        {:ok, n, rest}

      _ ->
        :error
    end
  end

  # 611.2b: "for as long as ~ remains on the battlefield".
  defp while_on_battlefield([
         {:word, "for"},
         {:word, "as"},
         {:word, "long"},
         {:word, "as"},
         :self,
         {:word, "remains"},
         {:word, "on"},
         {:word, "the"},
         {:word, "battlefield"} | rest
       ]),
       do: {:ok, rest}

  defp while_on_battlefield(_), do: :error

  defp top_or_bottom(object, rest) do
    case rest do
      [
        {:word, "puts"},
        {:word, "it"},
        {:word, "on"},
        {:word, "their"},
        {:word, "choice"},
        {:word, "of"},
        {:word, "the"},
        {:word, "top"},
        {:word, "or"},
        {:word, "bottom"},
        {:word, "of"},
        {:word, "their"},
        {:word, "library"} | rest
      ] ->
        {:ok, %__MODULE__{verb: :top_or_bottom, object: object, choices: [:top, :bottom]}, rest}

      [
        {:word, "puts"},
        {:word, "it"},
        {:word, "into"},
        {:word, "their"},
        {:word, "library"},
        {:word, nth},
        {:word, "from"},
        {:word, "the"},
        {:word, "top"},
        {:word, "or"},
        {:word, "on"},
        {:word, "the"},
        {:word, "bottom"} | rest
      ]
      when is_map_key(@nth, nth) ->
        choices = [{:from_top, @nth[nth]}, :bottom]
        {:ok, %__MODULE__{verb: :top_or_bottom, object: object, choices: choices}, rest}

      # 701.24: "the owner of target artifact an opponent controls shuffles it into their
      # library".
      [
        {:word, "shuffles"},
        {:word, "it"},
        {:word, "into"},
        {:word, "their"},
        {:word, "library"} | rest
      ] ->
        {:ok, %__MODULE__{verb: :shuffle_into_library, object: [object]}, rest}

      _ ->
        :error
    end
  end

  # "gets +1/+0 for each ...", before or after the duration.
  defp until_end_of_turn(effect, rest) do
    {effect, rest} = per_each(effect, rest)

    with {:ok, effect, rest} <- duration(effect, rest) do
      {effect, rest} = per_each(effect, rest)
      {:ok, effect, rest}
    end
  end

  defp per_each(
         %__MODULE__{verb: :get, pt: {p, t}} = effect,
         [{:word, "for"}, {:word, "each"} | rest] = tokens
       )
       when is_integer(p) and is_integer(t) do
    case Quantity.count(rest) do
      {:ok, q, rest} -> {scaled(effect, q), rest}
      :error -> {effect, tokens}
    end
  end

  defp per_each(effect, rest), do: {effect, rest}

  defp scaled(%__MODULE__{pt: {p, t}} = effect, q),
    do: %{effect | pt: {times(p, q), times(t, q)}}

  # (An amount is never below zero, 107.1b: "-1/-1 for each" is as many taken away.)
  defp times(n, q) when n < 0, do: {:minus, {:quantity, {:times, -n, q}}}
  defp times(n, q), do: {:quantity, {:times, n, q}}

  defp duration(effect, [
         {:word, "until"},
         {:word, "end"},
         {:word, "of"},
         {:word, "turn"} | rest
       ]),
       do: {:ok, %{effect | duration: :end_of_turn}, rest}

  defp duration(effect, [
         {:word, "until"},
         {:word, "your"},
         {:word, "next"},
         {:word, "turn"} | rest
       ]),
       do: {:ok, %{effect | duration: :your_next_turn}, rest}

  # 611.2b: "for as long as you control ~".
  defp duration(effect, [
         {:word, "for"},
         {:word, "as"},
         {:word, "long"},
         {:word, "as"},
         {:word, "you"},
         {:word, "control"},
         :self | rest
       ]),
       do: {:ok, %{effect | duration: :you_control_source}, rest}

  defp duration(effect, rest), do: {:ok, effect, rest}

  defp restrictions([{:word, "attack"}, {:word, "or"}, {:word, "block"} | rest]),
    do: this_turn([:cant_attack, :cant_block], rest)

  defp restrictions([{:word, "attack"} | rest]), do: this_turn([:cant_attack], rest)
  defp restrictions([{:word, "block"} | rest]), do: this_turn([:cant_block], rest)

  defp restrictions([{:word, "be"}, {:word, "blocked"} | rest]) do
    case rest do
      [{:word, "this"}, {:word, "turn"} | rest] ->
        case except_by(rest) do
          {:ok, keyword, rest} -> {:ok, [{:only_blocked_by, keyword}], rest}
          :error -> {:ok, [:unblockable], rest}
        end

      rest ->
        with {:ok, keyword, rest} <- except_by(rest),
             do: this_turn([{:only_blocked_by, keyword}], rest)
    end
  end

  defp restrictions(_), do: :error

  defp except_by([
         {:word, "except"},
         {:word, "by"},
         {:plural, {:type, :creature}},
         {:word, "with"},
         {:keyword, keyword} | rest
       ]) do
    case rest do
      [{:word, "or"}, {:keyword, other} | rest] -> {:ok, [keyword, other], rest}
      rest -> {:ok, keyword, rest}
    end
  end

  defp except_by(_), do: :error

  defp this_turn(restrictions, [{:word, "this"}, {:word, "turn"} | rest]),
    do: {:ok, restrictions, rest}

  defp this_turn(_, _), do: :error

  ## Tokens

  defp create_token(rest) do
    with {:ok, n, rest} <- token_count(rest),
         {tapped, rest} = tapped(rest),
         {:ok, token, rest} <- named_token(rest) do
      {to, rest} =
        case rest do
          [{:word, w}, {:word, "tapped"}, {:word, "and"}, {:word, "attacking"} | rest]
          when w in ["that's", "that"] ->
            {:attacking, rest}

          [
            {:word, "that"},
            {:word, "are"},
            {:word, "tapped"},
            {:word, "and"},
            {:word, "attacking"} | rest
          ] ->
            {:attacking, rest}

          rest ->
            {tapped, rest}
        end

      {:ok, %__MODULE__{verb: :create, amount: n, token: token, to: to}, rest}
    end
  end

  # 111.4, 205.4: "create Scion of the Deep, a legendary 8/8 blue Octopus creature token": a token
  # with its own name (and supertypes), then read as any other.
  defp named_token([{:name, name}, :comma, {:word, a} | rest]) when a in ["a", "an"] do
    {supertypes, rest} = Enum.split_while(rest, &match?({:supertype, _}, &1))

    with {:ok, token, rest} <- token(rest) do
      {:ok,
       Map.merge(token, %{name: name, supertypes: for({:supertype, s} <- supertypes, do: s)}),
       rest}
    end
  end

  defp named_token(rest), do: token(rest)

  defp token_count([{:name, _} | _] = rest), do: {:ok, 1, rest}
  defp token_count([{:word, a} | rest]) when a in ["a", "an"], do: {:ok, 1, rest}

  # "X minus one" (107.1b: none if X is less).
  defp token_count([{:number, :x}, {:word, "minus"}, {:number, n} | rest]) when is_integer(n),
    do: {:ok, {:quantity, {:plus, -n, :x}}, rest}

  defp token_count([{:number, n} | rest]), do: {:ok, n, rest}

  defp token_count([{:word, "twice"}, {:number, :x} | rest]),
    do: {:ok, {:quantity, {:times, 2, :x}}, rest}

  defp token_count(_), do: :error

  defp tapped([{:word, "tapped"}, {:word, "and"}, {:word, "attacking"} | rest]),
    do: {:attacking, rest}

  defp tapped([{:word, "tapped"} | rest]), do: {:tapped, rest}
  defp tapped(rest), do: {nil, rest}

  # "an X/X ... token": X worked out as it's created.
  defp token([{:pt, :x, :x} | rest]) do
    with {:ok, token, rest} <- token([{:pt, 0, 0} | rest]),
         do: {:ok, %{token | power: {:amount, :x}, toughness: {:amount, :x}}, rest}
  end

  defp token([{:pt, p, t} | rest]) when is_integer(p) and is_integer(t) do
    {colours, rest} = token_colours(rest)
    {subtypes, rest} = Enum.split_while(rest, &match?({:subtype, _}, &1))
    {types, rest} = Enum.split_while(rest, &match?({:type, _}, &1))
    types = for {:type, type} <- types, do: type

    with [_ | _] <- subtypes,
         # (A Vehicle's power and toughness are printed on it though it's no creature, 301.7a.)
         true <-
           types -- [:artifact, :enchantment, :land] == [:creature] or
             (types == [:artifact] and {:subtype, :vehicle} in subtypes),
         [token | rest] when token in [{:noun, :token}, {:plural, {:noun, :token}}] <- rest,
         {name, rest} = token_name(rest),
         {:ok, keywords, quote, rest} <- token_with(rest) do
      # 105.2: "that's all colors", said last.
      {colours, rest} =
        case rest do
          [{:word, "that's"}, {:word, "all"}, {:word, "colors"} | rest] -> {~w(W U B R G)a, rest}
          rest -> {colours, rest}
        end

      {:ok,
       Map.merge(name, %{
         power: p,
         toughness: t,
         colours: colours,
         subtypes: for({:subtype, s} <- subtypes, do: s),
         types: types,
         keywords: keywords,
         quote: quote
       }), rest}
    else
      _ -> :error
    end
  end

  # 111.4: a named token with no power and toughness, "a colorless land token named
  # Everywhere that is every basic land type", "Tamiyo's Notebook, a legendary colorless Book
  # artifact token with "..." and "..."".
  defp token(tokens) do
    {colours, rest} = token_colours(tokens)
    {subtypes, rest} = Enum.split_while(rest, &match?({:subtype, _}, &1))
    {types, rest} = Enum.split_while(rest, &match?({:type, _}, &1))

    if subtypes == [],
      do: typed_token(colours, types, rest),
      else: subtyped_token(colours, subtypes, types, rest)
  end

  defp subtyped_token(colours, subtypes, types, rest) do
    with [_ | _] <- types,
         [{:noun, :token} | rest] <- rest,
         {named, rest} = token_name(rest),
         {:ok, [], quotes, rest} when quotes != nil <- token_with(rest) do
      {:ok,
       Map.merge(named, %{
         power: nil,
         toughness: nil,
         colours: colours,
         subtypes: for({:subtype, s} <- subtypes, do: s),
         types: for({:type, t} <- types, do: t),
         keywords: [],
         quote: quotes
       }), rest}
    else
      _ -> :error
    end
  end

  defp typed_token(colours, types, rest) do
    with [_ | _] <- types,
         [{:noun, :token}, {:word, "named"}, {:name, name} | rest] <- rest do
      {subtypes, rest} =
        case rest do
          [
            {:word, "that"},
            {:word, "is"},
            {:word, "every"},
            {:supertype, :basic},
            {:type, :land},
            {:word, "type"} | rest
          ] ->
            {[:plains, :island, :swamp, :mountain, :forest], rest}

          rest ->
            {[], rest}
        end

      # "A colorless artifact token named Lotus with "...""
      with {:ok, keywords, quotes, rest} <- token_with(rest) do
        {:ok,
         %{
           name: name,
           power: nil,
           toughness: nil,
           colours: colours,
           subtypes: subtypes,
           types: for({:type, t} <- types, do: t),
           keywords: keywords,
           quote: quotes
         }, rest}
      end
    else
      _ -> :error
    end
  end

  # 111.4: "named Koma's Coil", else it's named after its subtypes.
  defp token_name([{:word, "named"}, {:name, name} | rest]), do: {%{name: name}, rest}
  defp token_name(rest), do: {%{}, rest}

  defp token_colours([{:word, "colorless"} | rest]), do: {[], rest}
  defp token_colours([{:colour, _} | _] = tokens), do: token_colours(tokens, [])
  defp token_colours(rest), do: {[], rest}

  defp token_colours([{:colour, c} | rest], acc) do
    case and_more(rest) do
      {:ok, [{:colour, _} | _] = more} -> token_colours(more, [c | acc])
      _ -> {Enum.reverse([c | acc]), rest}
    end
  end

  # "With "Spells you cast cost {2} less to cast" and "{T}: Draw a card."": each.
  defp token_with([
         {:word, "with"},
         :open_ability,
         {:number, i},
         :close_ability,
         {:word, "and"},
         :open_ability,
         {:number, j},
         :close_ability | rest
       ]),
       do: {:ok, [], [i, j], rest}

  defp token_with([{:word, "with"}, :open_ability, {:number, i}, :close_ability | rest]),
    do: {:ok, [], i, rest}

  # 702.108a: the oracle gives the token prowess's ability too.
  defp token_with([{:word, "with"}, {:word, "prowess"} | rest]),
    do: {:ok, [:prowess], nil, rest}

  # 702.73a: every creature type, which isn't an ability it gains but what it is.
  defp token_with([{:word, "with"}, {:word, "changeling"} | rest]),
    do: {:ok, [:changeling], nil, rest}

  defp token_with([{:word, "with"} | rest]) do
    with {:ok, keywords, rest} <- keywords(rest, []) do
      case rest do
        # "with flying and "This token can block only creatures with flying.""
        [{:word, "and"}, :open_ability, {:number, i}, :close_ability | rest] ->
          {:ok, keywords, i, rest}

        [{:word, "and"}, {:word, "prowess"} | rest] ->
          {:ok, keywords ++ [:prowess], nil, rest}

        _ ->
          {:ok, keywords, nil, rest}
      end
    end
  end

  defp token_with(rest), do: {:ok, [], nil, rest}

  ## Damage

  # "Each opponent and each creature they control": the opponent's.
  defp theirs({_, %Object{nouns: [[{:noun, :opponent}]]}}, tokens), do: opponents(tokens)
  defp theirs(_first, tokens), do: tokens

  defp opponents([{:word, "they"}, {:word, "control"} | rest]),
    do: [{:word, "an"}, {:noun, :opponent}, {:word, "controls"} | rest]

  defp opponents([token | rest]), do: [token | opponents(rest)]
  defp opponents([]), do: []

  # "3 damage to any target", "damage equal to the number of cards in your hand to any
  # target".
  defp damage([{:word, "damage"}, {:word, "equal"}, {:word, "to"} | rest]) do
    with {:ok, q, [{:word, "to"} | rest]} <- Quantity.parse(rest),
         {:ok, recipient, rest} <- recipient(rest),
         do: {:ok, {{:quantity, q}, recipient}, rest}
  end

  # "damage to that player equal to the total mana value of those cards".
  defp damage([{:word, "damage"}, {:word, "to"} | rest] = tokens) do
    with {:ok, recipient, [{:word, "equal"}, {:word, "to"} | rest]} <- recipient(rest),
         {:ok, q, rest} <- Quantity.parse(rest) do
      {:ok, {{:quantity, q}, recipient}, rest}
    else
      _ -> damage_amount(tokens)
    end
  end

  defp damage(tokens), do: damage_amount(tokens)

  # "3 damage to any target".
  defp damage_amount(tokens) do
    with {:ok, amount, [{:word, "damage"}, {:word, "to"} | rest]} <- amount(tokens),
         {:ok, recipient, rest} <- recipient(rest),
         do: {:ok, {amount, recipient}, rest}
  end

  defp amount([{:word, "that"}, {:word, "much"} | rest]), do: {:ok, :that_much, rest}

  # "Deals that amount of damage": the same, the event's amount.
  defp amount([{:word, "that"}, {:word, "amount"}, {:word, "of"}, {:word, "damage"} | rest]),
    do: {:ok, :that_much, [{:word, "damage"} | rest]}

  defp amount([{:word, "that"}, {:word, "many"} | rest]), do: {:ok, :that_many, rest}
  defp amount([{:number, n} | rest]), do: {:ok, n, rest}
  # "Draw an additional card": one more than they would.
  defp amount([{:word, "an"}, {:word, "additional"} | rest]), do: {:ok, 1, rest}
  defp amount([{:word, a} | rest]) when a in ["a", "an"], do: {:ok, 1, rest}
  defp amount(_), do: :error

  defp recipient([{:word, "you"} | rest]), do: {:ok, {:ref, :you}, rest}

  defp recipient([{:word, "that"}, {:noun, :player} | rest]),
    do: {:ok, {:ref, :that_player}, rest}

  # 506.2: with two players, each opponent.
  defp recipient([{:word, "defending"}, {:noun, :player} | rest]),
    do: {:ok, %Object{determiner: :each, nouns: [[{:noun, :opponent}]]}, rest}

  # The player whose spell the event was about ("whenever ~ becomes the target of a spell"),
  # or whose source dealt the damage ("that source's controller").
  defp recipient([{:word, "that"}, {:word, whose}, {:word, "controller"} | rest])
       when whose in ["spell's", "source's"],
       do: {:ok, {:ref, :event_player}, rest}

  # "That permanent's controller", of the object an effect before acted on.
  defp recipient([{:word, "that"}, {:word, whose}, {:word, "controller"} | rest])
       when whose in ["permanent's", "creature's"],
       do: {:ok, {:ref, :its_controller}, rest}

  defp recipient([{:word, "its"}, {:word, "controller"} | rest]),
    do: {:ok, {:ref, :its_controller}, rest}

  defp recipient([{:word, "the"}, {:word, whose}, {:word, "controller"} | rest])
       when whose in ["permanent's", "creature's", "artifact's", "land's"],
       do: {:ok, {:ref, :its_controller}, rest}

  # 506.3: the player or planeswalker the creature attacks: the subject of the trigger
  # ("that creature is attacking") or the source ("it's attacking").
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
       do: {:ok, {:ref, {:attacked, :subject}}, rest}

  defp recipient([
         {:word, "the"},
         {:noun, :player},
         {:word, "or"},
         {:type, :planeswalker},
         {:word, "it's"},
         {:word, "attacking"} | rest
       ]),
       do: {:ok, {:ref, {:attacked, :source}}, rest}

  defp recipient(tokens), do: object(tokens)

  ## Objects

  # "Target artifact and all other artifacts with the same name as that artifact": the
  # target, then every other object with its name (`{:namesakes, target, others}`).
  # The zone said after both ("target creature card and all other cards with the same name
  # from your graveyard") is the target's too.
  defp same_zone(%Object{qualifiers: qualifiers} = object, others) do
    zones = Enum.filter(others, &(&1 in [:from_your_graveyard, :from_a_graveyard]))
    %{object | qualifiers: qualifiers ++ (zones -- qualifiers)}
  end

  defp object_and_namesakes(tokens) do
    with {:ok, object, rest} <- object(tokens) do
      case rest do
        [{:word, "and"}, {:word, "all"}, {:word, "other"} | more] ->
          with {:ok, %Object{qualifiers: qualifiers} = others, rest} <-
                 Object.parse([{:word, "all"} | more]),
               true <- {:same_name, :it} in qualifiers,
               do:
                 {:ok, {:namesakes, same_zone(object, qualifiers), %{others | other: false}},
                  rest},
               else: (_ -> :error)

        _ ->
          {:ok, object, rest}
      end
    end
  end

  defp object([:self | rest]), do: {:ok, {:ref, :self}, rest}
  defp object([:granter | rest]), do: {:ok, {:ref, :granter}, rest}
  defp object([{:word, "it"} | rest]), do: {:ok, {:ref, :it}, rest}

  defp object([{:word, "that"}, {kind, noun} | rest])
       when kind in [:type, :subtype] or
              (kind == :noun and noun in [:permanent, :card, :token, :spell]),
       do: {:ok, {:ref, :it}, rest}

  # A card chosen in a graveyard is still said to be there.
  defp object([
         {:word, "the"},
         {:word, "chosen"},
         {:noun, :card},
         {:word, "from"},
         {:word, "your"},
         {:word, "graveyard"} | rest
       ]),
       do: {:ok, {:ref, :it}, rest}

  # Chosen as the source entered.
  defp object([
         {:word, "the"},
         {:type, :creature},
         {:word, "chosen"},
         {:word, "for"},
         :self | rest
       ]),
       do: {:ok, {:ref, :chosen_permanent}, rest}

  defp object([{:word, "the"}, {:word, "chosen"}, noun | rest])
       when noun in [{:type, :creature}, {:noun, :permanent}],
       do: {:ok, {:ref, :it}, rest}

  defp object([{:word, "those"}, {:plural, noun} | rest])
       when noun in [{:type, :creature}, {:noun, :permanent}],
       do: {:ok, {:ref, :those}, rest}

  defp object([{:word, "each"}, {:word, "of"}, {:word, "those"}, {:plural, noun} | rest])
       when noun in [{:type, :creature}, {:noun, :permanent}],
       do: {:ok, {:ref, :those}, rest}

  # "Put a stun counter on each of them": the ones just acted on.
  defp object([{:word, "each"}, {:word, "of"}, {:word, "them"} | rest]),
    do: {:ok, {:ref, :those}, rest}

  # 303.4: "enchanted creature card": the card in a graveyard the Aura is attached to.
  defp object([{:word, "enchanted"}, {:type, _}, {:noun, :card} | rest]),
    do: {:ok, {:ref, :attached}, rest}

  defp object([{:word, "enchanted"}, noun | rest])
       when noun in [{:type, :creature}, {:noun, :permanent}],
       do: {:ok, {:ref, :attached}, rest}

  defp object([{:word, "equipped"}, {:type, :creature} | rest]),
    do: {:ok, {:ref, :attached}, rest}

  defp object(tokens), do: Object.parse(tokens)

  defp objects(tokens, acc) do
    with {:ok, object, rest} <- object(tokens) do
      case rest do
        [{:word, "and"} | more] -> objects(more, [object | acc])
        rest -> {:ok, Enum.reverse([object | acc]), rest}
      end
    end
  end

  defp into_libraries(
         [{:word, "into"}, {:word, "its"}, {:word, "owner's"}, {:word, "library"} | rest],
         1
       ),
       do: {:ok, rest}

  defp into_libraries([{:word, "into"}, {:word, "your"}, {:word, "library"} | rest], _n),
    do: {:ok, rest}

  defp into_libraries(
         [{:word, "into"}, {:word, "their"}, {:word, "owners'"}, {:word, "libraries"} | rest],
         n
       )
       when n > 1,
       do: {:ok, rest}

  defp into_libraries(_, _), do: :error

  defp destination([{:word, who}, {:word, "owner's"}, {:word, "hand"} | rest])
       when who in ["its", "their"],
       do: {:ok, :hand, rest}

  defp destination([{:word, who}, {:word, "hand"} | rest]) when who in ["your", "their"],
    do: {:ok, :hand, rest}

  defp destination([{:word, "their"}, {:word, "owners'"}, {:word, "hands"} | rest]),
    do: {:ok, :hand, rest}

  # "return ... to the battlefield attached to enchanted creature": what the source is attached to.
  defp destination([
         {:word, "the"},
         {:word, "battlefield"},
         {:word, "attached"},
         {:word, "to"},
         {:word, "enchanted"},
         {:type, :creature} | rest
       ]),
       do: {:ok, :battlefield_attached, rest}

  defp destination([{:word, "the"}, {:word, "battlefield"} | rest]) do
    case enters(rest, %{}) do
      {onto, rest} when onto == %{} -> {:ok, :battlefield, rest}
      {onto, rest} -> {:ok, {:battlefield, onto}, rest}
    end
  end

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

  # "Up to three lore counters": as many of them as the player chooses, `{0, n}`.
  defp count([{:word, "up"}, {:word, "to"} | tokens]) do
    case count(tokens) do
      {:ok, {kind, n}, rest} when is_integer(n) -> {:ok, {kind, {0, n}}, rest}
      _ -> :error
    end
  end

  defp count(tokens) do
    with {:ok, n, rest} when is_integer(n) or n in [:x, :that_many] <- amount(tokens) do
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
  # "Double strike or lifelink", "trample, hexproof, or haste".
  defp one_of([:comma, {:word, "or"}, {:keyword, k} | rest], acc),
    do: {:ok, Enum.reverse([k | acc]), rest}

  defp one_of([{:word, "or"}, {:keyword, k} | rest], acc),
    do: {:ok, Enum.reverse([k | acc]), rest}

  defp one_of([:comma, {:keyword, k} | rest], acc), do: one_of(rest, [k | acc])
  defp one_of(_tokens, _acc), do: :error

  # 702.16a: "protection from each color": from each of them.
  defp keywords(
         [{:word, "protection"}, {:word, "from"}, {:word, "each"}, {:word, "color"} | rest],
         acc
       ),
       do:
         {:ok,
          Enum.reverse(acc) ++ for(c <- [:W, :U, :B, :R, :G], do: {:protection, {:colour, c}}),
          rest}

  # "Protection from creatures".
  defp keywords(
         [{:word, "protection"}, {:word, "from"}, {:plural, {:type, type}} | rest],
         acc
       )
       when type != :artifact,
       do: {:ok, Enum.reverse([{:protection, {:type, type}} | acc]), rest}

  defp keywords([{:keyword, k} | rest], acc) do
    case and_more(rest) do
      {:ok, [{:keyword, _} | _] = more} -> keywords(more, [k | acc])
      {:ok, [{:word, "protection"} | _] = more} -> keywords(more, [k | acc])
      _ -> {:ok, Enum.reverse([k | acc]), rest}
    end
  end

  defp keywords(_, _), do: :error

  # "gains trample and "Whenever this creature deals combat damage ..."": the quoted
  # ability besides the keywords.
  defp quoted_after_keywords(effect, [
         {:word, "and"},
         :open_ability,
         {:number, i},
         :close_ability | rest
       ]),
       do: {%{effect | quote: i}, rest}

  defp quoted_after_keywords(effect, rest), do: {effect, rest}

  defp and_more([:comma, {:word, "and"} | rest]), do: {:ok, rest}
  defp and_more([{:word, "and"} | rest]), do: {:ok, rest}
  defp and_more([:comma | rest]), do: {:ok, rest}
  defp and_more(_), do: :error
end
