defmodule Doppelgang.Oracle.Quantity do
  @moduledoc """
  The grammar of an amount ("2 plus the number of creatures you control",
  "your devotion to black", "~'s power") and of what "for each" counts ("for
  each creature card in your graveyard", "for each +1/+1 counter on ~"), over
  the tokens of `Doppelgang.Oracle.Lexer`, on top of
  `Doppelgang.Oracle.Object`:

      quantity := N "plus" quantity | "twice" quantity
                | "the amount of excess damage dealt to that creature this way"
                | "half" quantity ", rounded" ("up" | "down")
                | "your life total" | "the amount of life you gained this turn"
                | "the total power of" object | "the greatest power among" object
                | "your devotion to" colour
                | ("~'s" | "its") "power" | "that creature's power" | "its toughness"
                | "its mana value" | "the total mana value of those cards" (just milled)
                | "the mana value of the exiled card"
                | "the mana value of the permanent exiled this way" | "that card's mana value"
                | "the number of times this ability has resolved this turn"
                | "the number of" count
      each     := "for each" count
      count    := [counter] counter(s) "on" ("~" | "it")
                | "card" ("type" | "types") "among cards in" ("your graveyard" | "all graveyards")
                | "opponents you attacked this turn" | "opponent(s) who lost life this turn"
                | ("color" | "colors") "of mana spent to cast" ("it" | "~")
                | "time its squad cost was paid" | ("time" | "times") ("it" | "~") "was kicked"
                | "basic land type(s) among lands you control"
                | "different mana value among" object
                | other object-types "spell you've cast before it this turn"
                | object "you attacked with this turn"
                | object "you controlled as you cast ~"
                | object ("in your graveyard" | "in your hand" | "in all graveyards"
                         | "in your opponents' graveyards"
                         | "on the battlefield")
                | object                    (permanents: "artifacts you control")

  Amounts are the terms `Doppelgang.Card` documents and
  `Doppelgang.Resolution` works out as an effect resolves:

    * `{:plus, n, q}`, `{:times, n, q}`, `{:devotion, colour}`,
      `:source_power`, `:source_mana_value`, `:sacrificed_power` (the creature sacrificed for "you
      may sacrifice ... If you do")
    * `{:source_counters, kind | :any}`: counters on the ability's source
      (`{:counters_on, :it, kind}` for "on it", which the reader takes for one or refuses)
    * `{:difference, a, b}`: how far apart two amounts are; `{:power | :toughness, :subject}`:
      of the object that triggered the ability
    * `{:occurrences, events}`: how many times one of these events happened this turn
      ("for each card you've drawn this turn")
    * `{:this_way, events}`: how many times one of these events happened since the spell or
      ability began to resolve ("for each card discarded this way")
    * `{:if, {:happened, ...}, 1}`: opponents you attacked (with two
      players, one if you attacked), or opponents who lost life this turn
    * `{:graveyard_cards, types | :any}`, `{:hand_cards, :any}`: cards of
      those types in that zone of yours; `{:all_graveyard_cards, types}` in
      every player's graveyard
    * `{:half, :up | :down, q}`: half of an amount, rounded (107.1a); `:library_cards`: the
      cards in your library
    * `{:card_types_among, :graveyard | :all_graveyards}`: how many card types (205.2a)
      there are among the cards in your graveyard, or in every player's; `:discarded_this_way`,
      among the cards you discarded as the spell or ability resolved
    * `{:as_cast, q}`: what the amount was once the spell had been cast (0 for a copy of it)
    * `{:count, requirement}`: permanents on the battlefield that meet a
      `Doppelgang.Target` requirement
    * `:excess_damage`: the damage in excess of lethal the spell or ability just dealt
      to a creature
    * `:life_total`: your life total; `:life_gained`: the life you gained this turn
    * `{:opponents_graveyard_cards, types}`: cards of those types in your
      opponents' graveyards
    * `{:different_mana_values, requirement}`: how many different mana values
      (202.3) the permanents you control that meet the requirement have
    * `{:different_names, requirement}`: how many different names (201.2) the permanents that
      meet the requirement have; `{:creature_types_among, requirement}`: how many creature types
      (205.3m) there are among them
    * `{:spells_cast_before, types}`: the spells of those types its controller cast
      earlier this turn than the spell that triggered the ability
    * `{:total_power, requirement}`: the total power of the permanents you
      control that meet a `Doppelgang.Target` requirement
    * `{:sharing_type, requirement}`: the permanents that meet a `Doppelgang.Target`
      requirement, other than the object that triggered the ability, sharing a creature
      type with it
    * `{:greatest_power, requirement}`: the greatest power among the permanents you control
      that meet a `Doppelgang.Target` requirement (0 for none); `{:greatest_mana_value,
      requirement}`: the greatest mana value among them
    * `:cost_sacrificed_power`: the power the creature sacrificed to cast the spell had;
      `:cost_sacrificed_mana_value`: the mana value of the permanent sacrificed as a cost
    * `:experience`: the experience counters you have
    * `{:happened_count, events}`: how many times one of these events (`when:` terms of
      `Doppelgang.Triggers`) happened this turn
    * `:attacked_with`: creatures you attacked with this turn
    * `{:exiled_to_cast, types}`: the cards of these types exiled to pay for the source as it
      was cast (delve, `Doppelgang.Object`'s `delved`)
    * `{:times_paid, kind}`: times the source's optional additional cost
      `kind` was paid as it was cast (`Doppelgang.Object`'s `paid`)
    * `{:basic_land_types, :you}`: how many basic land types there are among the lands you
      control (domain)
    * `{:removed_this_way, kind}`: the counters of that kind the spell or ability removed
    * `:milled_mana_value`: the total mana value of the cards just milled
    * `:returned_this_way`: the cards the spell or ability returned to their owners' hands
    * `:resolved_times`: how many times the ability resolving has resolved this turn
    * `{:colours_spent, :it}`: the colours of mana spent to cast the object
      "it" is (the permanent itself, or the spell an ability is about)

  Which of them a rule can use is the reader's to say: a cost reduction,
  a static ability's "for each" and a resolving effect count different
  things.
  """

  alias Doppelgang.Oracle.{Amount, Lexer, Object, Trigger, Words}

  # Optional additional costs that may be paid any number of times (`Object.paid`).
  @paid_costs %{"squad" => :squad}

  @type_atoms Map.values(Words.types())

  # 110.4b: a permanent card (the engine has no battles).
  @permanent_types [:artifact, :creature, :enchantment, :land, :planeswalker]

  # Amounts said in fixed words.
  @phrases [
    # (903: there are no commanders here.)
    {"the greatest mana value of a commander you own on the battlefield or in the command zone",
     0},
    {"the mana value of a commander you own on the battlefield or in the command zone", 0},
    {"the greatest mana value among your commanders", 0},
    # 702.140: how often it has.
    {"times ~ has mutated", :times_mutated},
    {"the number of times ~ has mutated", :times_mutated},
    # 705: of the coins flipped until one was lost.
    {"flip you won", :x},
    # Of the card revealed as a cost.
    {"the revealed card's mana value", :chosen_mana_value},
    {"the excess damage dealt this way", :excess_damage},
    {"the amount of excess damage dealt this way", :excess_damage},
    {"the amount of {E} you have", :energy},
    {"the total number of cards in all players' hands",
     {:sum, {:hand_cards, :any}, {:as_player, :opponent, {:hand_cards, :any}}}},
    {"the number of cards in the hand of the opponent with the most cards in hand",
     {:as_player, :opponent, {:hand_cards, :any}}},
    {"the highest life total among all players",
     {:max, :life_total, {:as_player, :opponent, :life_total}}},
    {"the damage dealt this way", {:total_this_way, :damage}},
    {"the amount of damage dealt this way", {:total_this_way, :damage}},
    {"the life gained this way", {:total_this_way, :life_gained}},
    {"the amount of life gained this way", {:total_this_way, :life_gained}},
    {"the greatest number of cards a player discarded this way", {:most_this_way, :discard}},
    {"the damage dealt to you this turn", :damage_taken},
    {"the amount of damage dealt to you this turn", :damage_taken},
    {"the life you've lost this turn", :life_lost},
    {"the life you lost this turn", :life_lost},
    {"the amount of life you've lost this turn", :life_lost},
    {"the amount of life you lost this turn", :life_lost},
    {"the amount of life you've gained this turn", :life_gained},
    {"the amount of mana spent to cast it", {:mana_spent, :subject}}
  ]

  # What's counted in fixed words. (102.2: with two players, one opponent.)
  @counted [
    {"time you've cast a commander from the command zone this game", 0},
    {"times you've cast a commander from the command zone this game", 0},
    {"times you've cast your commander from the command zone this game", 0},
    {"cards exiled with it", :cards_exiled_with_source},
    {"card exiled with it", :cards_exiled_with_source},
    {"cards exiled with ~", :cards_exiled_with_source},
    {"card exiled with ~", :cards_exiled_with_source},
    {"tokens you created this turn", :tokens_created},
    {"token you created this turn", :tokens_created},
    {"1 life you gained this turn", :life_gained},
    {"1 life you've gained this turn", :life_gained},
    {"1 life you lost this turn", :life_lost},
    {"1 life you've lost this turn", :life_lost},
    {"poison counter your opponents have", :opponents_poison},
    {"poison counters your opponents have", :opponents_poison},
    {"opponents you have", 1},
    {"opponent you have", 1},
    # 700.5: what devotion counts.
    {"white mana symbol in the mana costs of permanents you control", {:devotion, :W}},
    {"white mana symbols in the mana costs of permanents you control", {:devotion, :W}},
    {"blue mana symbol in the mana costs of permanents you control", {:devotion, :U}},
    {"blue mana symbols in the mana costs of permanents you control", {:devotion, :U}},
    {"black mana symbol in the mana costs of permanents you control", {:devotion, :B}},
    {"black mana symbols in the mana costs of permanents you control", {:devotion, :B}},
    {"red mana symbol in the mana costs of permanents you control", {:devotion, :R}},
    {"red mana symbols in the mana costs of permanents you control", {:devotion, :R}},
    {"green mana symbol in the mana costs of permanents you control", {:devotion, :G}},
    {"green mana symbols in the mana costs of permanents you control", {:devotion, :G}},
    {"cards in all graveyards with the same name as ~", :namesakes_in_graveyards},
    {"cards named ~ in all graveyards", :namesakes_in_graveyards},
    {"card named ~ in all graveyards", :namesakes_in_graveyards},
    {"card named ~ in each graveyard", :namesakes_in_graveyards},
    {"cards named ~ in your graveyard", :namesakes_in_graveyard},
    {"card named ~ in your graveyard", :namesakes_in_graveyard}
  ]

  # 700.8.
  @party for creature <- ["creature", "creatures"],
             do: {Lexer.lex("#{creature} in your party"), {:party, :you}}

  @phrase_tokens for {text, term} <- @phrases, do: {Lexer.lex(text), term}
  @counted_tokens for {text, term} <- @counted, do: {Lexer.lex(text), term}

  defp phrase(tokens, phrases) do
    Enum.find_value(phrases, :error, fn {said, term} ->
      if List.starts_with?(tokens, said), do: {:ok, term, Enum.drop(tokens, length(said))}
    end)
  end

  @doc "The amount at the start of `tokens`, and the tokens after it."
  @spec parse([Lexer.token()]) :: {:ok, term(), [Lexer.token()]} | :error
  def parse([{:number, n}, {:word, "plus"} | rest]) when is_integer(n) do
    with {:ok, q, rest} <- parse(rest), do: {:ok, {:plus, n, q}, rest}
  end

  def parse([{:word, "twice"} | rest]) do
    with {:ok, q, rest} <- parse(rest), do: {:ok, {:times, 2, q}, rest}
  end

  # 107.1a: "half X, rounded down", "half the number of cards in your library, rounded up".
  def parse([{:word, "half"} | rest]) do
    with {:ok, q, [:comma, {:word, "rounded"}, {:word, way} | rest]} when way in ["up", "down"] <-
           parse(rest),
         do: {:ok, {:half, if(way == "up", do: :up, else: :down), q}, rest},
         else: (_ -> :error)
  end

  # "Your life": the same amount as your life total ("lose half your life").
  def parse([{:word, "your"}, {:word, "life"}, :comma | rest]),
    do: {:ok, :life_total, [:comma | rest]}

  def parse([{:number, :x}, :comma | rest]), do: {:ok, :x, [:comma | rest]}

  # Counting the resolution it's asked in.
  def parse([
        {:word, "the"},
        {:word, "number"},
        {:word, "of"},
        {:word, "times"},
        {:word, "this"},
        {:noun, :ability},
        {:word, "has"},
        {:word, "resolved"},
        {:word, "this"},
        {:word, "turn"} | rest
      ]),
      do: {:ok, :resolved_times, rest}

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

  # "The discarded card's mana value": of the card just discarded.
  def parse([
        {:word, "the"},
        {:word, "discarded"},
        {:word, "card's"},
        {:word, "mana"},
        {:word, "value"} | rest
      ]),
      do: {:ok, :discarded_mana_value, rest}

  # 306.5c: a planeswalker's loyalty is its loyalty counters.
  def parse([:self, {:word, "'s"}, {:word, "loyalty"} | rest]),
    do: {:ok, {:source_counters, :loyalty}, rest}

  # "The amassed Army's power" (701.47), worked out as the ability that says so triggers.
  def parse([
        {:word, "the"},
        {:word, "amassed"},
        {:word, "army's"},
        {:word, "power"} | rest
      ]),
      do: {:ok, {:now, :amassed_power}, rest}

  # "The number of cards revealed this way", from a hand.
  def parse([
        {:word, "the"},
        {:word, "number"},
        {:word, "of"},
        {:plural, {:noun, :card}},
        {:word, "revealed"},
        {:word, "this"},
        {:word, "way"} | rest
      ]),
      do: {:ok, {:this_way, :revealed}, rest}

  # "X is that excess damage" (120.10).
  def parse([{:word, "that"}, {:word, "excess"}, {:word, "damage"} | rest]),
    do: {:ok, :excess_damage, rest}

  # 709.5: "the number of unlocked doors among Rooms you control".
  def parse([
        {:word, "the"},
        {:word, "number"},
        {:word, "of"},
        {:word, "unlocked"},
        {:word, "doors"},
        {:word, "among"},
        {:plural, {:subtype, :room}},
        {:word, "you"},
        {:word, "control"} | rest
      ]),
      do: {:ok, :unlocked_doors, rest}

  # 205.3j: "the number of planeswalker types among planeswalkers you control".
  def parse([
        {:word, "the"},
        {:word, "number"},
        {:word, "of"},
        {:type, :planeswalker},
        {:word, "types"},
        {:word, "among"},
        {:plural, {:type, :planeswalker}},
        {:word, "you"},
        {:word, "control"} | rest
      ]),
      do: {:ok, :planeswalker_types, rest}

  # 700.5: devotion, the coloured symbols in the mana costs of permanents you control.
  # Of two colours, each symbol that's either of them counts once (700.5).
  def parse([
        {:word, "your"},
        {:word, "devotion"},
        {:word, "to"},
        {:colour, c},
        {:word, "and"},
        {:colour, d} | rest
      ]),
      do: {:ok, {:devotion, {c, d}}, rest}

  def parse([{:word, "your"}, {:word, "devotion"}, {:word, "to"}, {:colour, c} | rest]),
    do: {:ok, {:devotion, c}, rest}

  # What an amount is of, left open (`Doppelgang.Oracle.Amount`).
  def parse([{:said, {:term, term}} | rest]), do: {:ok, term, rest}

  def parse([{:said, who} | rest]) do
    with {:ok, measure, rest} <- Amount.measure(rest),
         do: {:ok, {:measure, measure, {:said, who}}, rest}
  end

  def parse([:self, {:word, "'s"}, {:word, "power"} | rest]), do: {:ok, :source_power, rest}

  # "1 plus the number of cards named ~ in your graveyard".
  def parse([{:number, n}, {:word, "plus"} | rest]) when is_integer(n) do
    with {:ok, q, rest} <- parse(rest), do: {:ok, {:plus, n, q}, rest}
  end

  def parse([:self, {:word, "'s"}, {:word, "toughness"} | rest]),
    do: {:ok, :source_toughness, rest}

  def parse([{:word, "its"}, {:word, "power"} | rest]), do: {:ok, :source_power, rest}

  def parse([{:word, "its"}, {:word, "mana"}, {:word, "value"} | rest]),
    do: {:ok, :source_mana_value, rest}

  # "Its toughness": of the object last mentioned (`{:toughness, :it}`), as it last
  # existed if it has left (608.2h).
  def parse([{:word, "its"}, {:word, "toughness"} | rest]), do: {:ok, {:toughness, :it}, rest}

  def parse([{:word, "that"}, {:word, "creature's"}, {:word, "power"} | rest]),
    do: {:ok, :sacrificed_power, rest}

  # What was sacrificed as a cost of the spell or ability.
  def parse([
        {:word, "the"},
        {:word, "sacrificed"},
        {:word, whose},
        {:word, "mana"},
        {:word, "value"} | rest
      ])
      when whose in ["permanent's", "creature's", "artifact's"],
      do: {:ok, :cost_sacrificed_mana_value, rest}

  # "The mana value of the sacrificed artifact".
  def parse([
        {:word, "the"},
        {:word, "mana"},
        {:word, "value"},
        {:word, "of"},
        {:word, "the"},
        {:word, "sacrificed"},
        {kind, _} | rest
      ])
      when kind in [:type, :noun],
      do: {:ok, :cost_sacrificed_mana_value, rest}

  # 702.179: "your speed".
  def parse([{:word, "your"}, {:word, "speed"} | rest]), do: {:ok, :speed, rest}

  # 120.1: of the event that triggered the ability.
  def parse([
        {:word, "the"},
        {:word, "amount"},
        {:word, "of"},
        {:word, "damage"},
        {:word, "dealt"} | rest
      ]),
      do: {:ok, :event, rest}

  # "The greatest toughness among creatures you control".
  def parse([
        {:word, "the"},
        {:word, "greatest"},
        {:word, "toughness"},
        {:word, "among"} | rest
      ]) do
    with {:ok, %Object{determiner: nil} = object, rest} <- Object.parse(rest),
         {:ok, requirement} <- Object.requirement(object),
         do: {:ok, {:greatest_toughness, requirement}, rest},
         else: (_ -> :error)
  end

  # The creature sacrificed as an additional cost to cast the spell.
  def parse([
        {:word, "the"},
        {:word, "sacrificed"},
        {:word, "creature's"},
        {:word, "power"} | rest
      ]),
      do: {:ok, :cost_sacrificed_power, rest}

  # With two players, the one opponent, if they were.
  def parse([
        {:word, "the"},
        {:word, "number"},
        {:word, "of"},
        {:plural, {:noun, :opponent}},
        {:word, "that"},
        {:word, "were"},
        {:word, "dealt"},
        {:word, "combat"},
        {:word, "damage"},
        {:word, "this"},
        {:word, "turn"} | rest
      ]),
      do: {:ok, {:if, {:happened, [{:dealt_damage, :opponent, %{damage: :combat}}], 1}, 1}, rest}

  # "The number of cards shuffled into your library this way": by the spell or ability itself.
  def parse([
        {:word, "the"},
        {:word, "number"},
        {:word, "of"},
        {:plural, {:noun, :card}},
        {:word, "shuffled"},
        {:word, "into"},
        {:word, "your"},
        {:word, "library"},
        {:word, "this"},
        {:word, "way"} | rest
      ]),
      do: {:ok, :shuffled_in_this_way, rest}

  # 202.3, 208.1: "the greatest power among creature cards in your graveyard".
  def parse([
        {:word, "the"},
        {:word, "greatest"},
        {:word, "power"},
        {:word, "among"},
        {:type, :creature},
        {:plural, {:noun, :card}},
        {:word, "in"},
        {:word, "your"},
        {:word, "graveyard"} | rest
      ]),
      do: {:ok, :greatest_graveyard_power, rest}

  # 205.3m: "the greatest number of creatures you control that have a creature type in common".
  def parse([
        {:word, "the"},
        {:word, "greatest"},
        {:word, "number"},
        {:word, "of"} | rest
      ]) do
    common = Lexer.lex("that have a creature type in common")

    with {:ok, %Object{plural: true} = object, rest} <- Object.parse(rest),
         true <- List.starts_with?(rest, common),
         {:ok, requirement} <- Object.requirement(object) do
      {:ok, {:most_sharing_type, requirement}, Enum.drop(rest, length(common))}
    else
      _ -> :error
    end
  end

  # "The number of permanents you've sacrificed this turn".
  def parse([
        {:word, "the"},
        {:word, "number"},
        {:word, "of"},
        {:plural, {:noun, :permanent}},
        {:word, "you've"},
        {:word, "sacrificed"},
        {:word, "this"},
        {:word, "turn"} | rest
      ]) do
    with {:ok, events} <- Trigger.read("you sacrifice a permanent"),
         do: {:ok, {:happened_count, events}, rest}
  end

  # "The number of creatures you control plus the number of Equipment you control".
  def parse([{:word, "the"}, {:word, "number"}, {:word, "of"} | rest]) do
    with {:ok, q, rest} <- count(rest) do
      with [{:word, "plus"}, {:word, "the"} | _] <- rest,
           {:ok, more, rest} <- parse(tl(rest)) do
        {:ok, {:sum, q, more}, rest}
      else
        _ -> {:ok, q, rest}
      end
    end
  end

  # 119.1: a player's life total.
  def parse([{:word, "your"}, {:word, "life"}, {:word, "total"} | rest]),
    do: {:ok, :life_total, rest}

  # 119.3: the life you gained this turn, as the game's events recorded it.
  def parse([
        {:word, "the"},
        {:word, "amount"},
        {:word, "of"},
        {:word, "life"},
        {:word, "you"},
        {:word, "gained"},
        {:word, "this"},
        {:word, "turn"} | rest
      ]),
      do: {:ok, :life_gained, rest}

  # 120.4a: "the amount of excess damage dealt to that creature this way".
  def parse([
        {:word, "the"},
        {:word, "amount"},
        {:word, "of"},
        {:word, "excess"},
        {:word, "damage"},
        {:word, "dealt"},
        {:word, "to"},
        {:word, "that"},
        {:type, :creature},
        {:word, "this"},
        {:word, "way"} | rest
      ]),
      do: {:ok, :excess_damage, rest}

  # "The total power of those creatures": the ones a batch of events happened to, as they were.
  def parse([
        {:word, "the"},
        {:word, "total"},
        {:word, "power"},
        {:word, "of"},
        {:word, "those"},
        {:plural, {:type, :creature}} | rest
      ]),
      do: {:ok, :power_of_subjects, rest}

  # "The total power of creatures you control" (cost reductions).
  def parse([{:word, "the"}, {:word, "total"}, {:word, "power"}, {:word, "of"} | rest]) do
    with {:ok, %Object{determiner: nil} = object, rest} <- Object.parse(rest),
         {:ok, {kind, _} = requirement} when kind in [:creature, :permanent] <-
           Object.requirement(object),
         do: {:ok, {:total_power, requirement}, rest},
         else: (_ -> :error)
  end

  # "The greatest mana value among cards in your graveyard", "... among cards discarded this
  # way" (by the spell or ability itself).
  def parse([
        {:word, "the"},
        {:word, "greatest"},
        {:word, "mana"},
        {:word, "value"},
        {:word, "among"},
        {:plural, {:noun, :card}},
        {:word, "in"},
        {:word, "your"},
        {:word, "graveyard"} | rest
      ]),
      do: {:ok, {:greatest_card_mana_value, :graveyard}, rest}

  def parse([
        {:word, "the"},
        {:word, "greatest"},
        {:word, "mana"},
        {:word, "value"},
        {:word, "among"},
        {:plural, {:noun, :card}},
        {:word, "discarded"},
        {:word, "this"},
        {:word, "way"} | rest
      ]),
      do: {:ok, {:greatest_card_mana_value, :discarded_this_way}, rest}

  # "The greatest power among non-Human creatures you control", "the greatest mana value among
  # permanents you control".
  def parse([{:word, "the"}, {:word, "greatest"}, {:word, "power"}, {:word, "among"} | rest]),
    do: greatest(:greatest_power, rest)

  def parse([
        {:word, "the"},
        {:word, "greatest"},
        {:word, "mana"},
        {:word, "value"},
        {:word, "among"} | rest
      ]),
      do: greatest(:greatest_mana_value, rest)

  # "The difference between that creature's power and its toughness": of the creature that
  # triggered the ability.
  def parse([
        {:word, "the"},
        {:word, "difference"},
        {:word, "between"},
        {:word, "that"},
        {:word, "creature's"},
        {:word, "power"},
        {:word, "and"},
        {:word, "its"},
        {:word, "toughness"} | rest
      ]),
      do: {:ok, {:difference, {:power, :subject}, {:toughness, :subject}}, rest}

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

  def parse([
        {:word, "the"},
        {:word, "exiled"},
        {:word, "card's"},
        {:word, "mana"},
        {:word, "value"} | rest
      ]),
      do: {:ok, :exiled_mana_value, rest}

  # "The mana value of that card": what `Doppelgang.Oracle` knows an effect said of it.
  def parse([
        {:word, "the"},
        {:word, "mana"},
        {:word, "value"},
        {:word, "of"},
        {:word, "that"},
        {:noun, :card} | rest
      ]),
      do: {:ok, :that_mana_value, rest}

  # "The mana value of the permanent exiled this way": the permanent the spell exiled.
  def parse([
        {:word, "the"},
        {:word, "mana"},
        {:word, "value"},
        {:word, "of"},
        {:word, "the"},
        {:noun, :permanent},
        {:word, "exiled"},
        {:word, "this"},
        {:word, "way"} | rest
      ]),
      do: {:ok, :exiled_permanent_mana_value, rest}

  # The power of the card the spell or ability returned from a graveyard (as the parser says
  # "that card's power" after such a return).
  def parse([{:word, "the"}, {:word, "returned"}, {:word, "card's"}, {:word, "power"} | rest]),
    do: {:ok, :returned_power, rest}

  def parse([{:word, "that"}, {:word, "card's"}, {:word, "mana"}, {:word, "value"} | rest]),
    do: {:ok, {:mana_value, :that_card}, rest}

  # 601.2h: "the amount of mana spent to cast that spell" (the spell that triggered the
  # ability), "... to cast ~" (the spell or ability's own source).
  def parse([
        {:word, "the"},
        {:word, "amount"},
        {:word, "of"},
        {:word, "mana"},
        {:word, "spent"},
        {:word, "to"},
        {:word, "cast"} | rest
      ]) do
    case rest do
      [:self | rest] -> {:ok, {:mana_spent, :self}, rest}
      [{:word, "that"}, {:noun, :spell} | rest] -> {:ok, {:mana_spent, :subject}, rest}
      _ -> :error
    end
  end

  # "The total mana value of other permanents you control" (202.3).
  def parse([
        {:word, "the"},
        {:word, "total"},
        {:word, "mana"},
        {:word, "value"},
        {:word, "of"} | rest
      ]) do
    with {:ok, %Object{determiner: nil} = object, rest} <- Object.parse(rest),
         {:ok, {kind, _} = requirement} when kind in [:creature, :permanent] <-
           Object.requirement(object),
         do: {:ok, {:total_mana_value, requirement}, rest},
         else: (_ -> :error)
  end

  # "2 plus the number of other spells you've cast this turn".
  def parse([{:number, n}, {:word, "plus"} | rest]) when is_integer(n) do
    with {:ok, q, rest} <- parse(rest), do: {:ok, {:plus, n, q}, rest}
  end

  # "The total number of": the number of.
  def parse([{:word, "the"}, {:word, "total"}, {:word, "number"}, {:word, "of"} | rest]),
    do: count(rest)

  # "Three times ~'s power", "4 minus the number of cards in their hand" (107.1b).
  def parse([{:number, n}, {:word, "times"} | rest]) when is_integer(n) do
    with {:ok, q, rest} <- parse(rest), do: {:ok, {:times, n, q}, rest}
  end

  def parse([{:number, n}, {:word, "minus"} | rest]) when is_integer(n) do
    with {:ok, q, rest} <- parse(rest), do: {:ok, {:plus, n, {:times, -1, q}}, rest}
  end

  # 208.1: "the total toughness of creatures you control".
  def parse([{:word, "the"}, {:word, "total"}, {:word, "toughness"}, {:word, "of"} | rest]),
    do: greatest(:total_toughness, rest)

  # "The total power of the creatures sacrificed this way", "the greatest mana value among cards
  # discarded this way".
  def parse([{:word, "the"}, {:word, most} | rest]) when most in ["total", "greatest"] do
    with {:ok, measure, [{:word, of} | rest]} when of in ["of", "among"] <- Amount.measure(rest),
         rest = with([{:word, "the"} | rest] <- rest, do: rest),
         {:ok, {:done_this_way, _, _} = done, rest} <- happened_so(rest) do
      {:ok, {:measured_this_way, if(most == "total", do: :total, else: :most), measure, done},
       rest}
    else
      _ -> :error
    end
  end

  def parse(tokens), do: phrase(tokens, @phrase_tokens)

  @doc "The amount `text` (or tokens) is, all of it, or :error."
  @spec read(String.t() | [Lexer.token()]) :: {:ok, term()} | :error
  def read(text) when is_binary(text), do: read(Lexer.lex(text))

  # "The number of cards you've drawn this turn minus one" (107.1b: never below zero).
  def read(tokens) when length(tokens) > 2 do
    case Enum.split(tokens, -2) do
      {head, [{:word, "minus"}, {:number, n}]} when is_integer(n) ->
        with {:ok, q} <- read(head), do: {:ok, {:plus, -n, q}}

      _ ->
        read_whole(tokens)
    end
  end

  def read(tokens), do: read_whole(tokens)

  defp read_whole(tokens) do
    case phrase(tokens, @phrase_tokens) do
      {:ok, q, []} -> {:ok, q}
      _ -> read_parsed(tokens)
    end
  end

  defp read_parsed(tokens) do
    case parse(tokens) do
      {:ok, q, []} ->
        {:ok, q}

      # "The number of creatures you control plus the number of Equipment you control".
      {:ok, q, [{:word, "plus"} | rest]} ->
        with {:ok, more} <- read_whole(rest), do: {:ok, {:sum, q, more}}

      _ ->
        :error
    end
  end

  @doc """
  What "for each ..." counts, all of `text` (or tokens), with or without the
  words "for each": `{:ok, count}` or :error.
  """
  @spec each(String.t() | [Lexer.token()]) :: {:ok, term()} | :error
  # 607.2: "for each of those cards that are still exiled", of an ability that exiled cards
  # and comes back to them later.
  def each("of those cards that are still exiled"), do: {:ok, :those_still_exiled}
  def each(text) when is_binary(text), do: each(Lexer.lex(text))
  def each([{:word, "for"}, {:word, "each"} | rest]), do: each(rest)

  # "For every seven cards in your graveyard": one for each whole seven (107.1a).
  def each([{:word, "for"} | [{:word, "every"} | _] = rest]), do: each(rest)

  def each([{:word, "every"}, {:number, n} | rest]) when is_integer(n) do
    with {:ok, q} <- each(rest), do: {:ok, {:per, n, q}}
  end

  def each(tokens) do
    # "Angels you already control": the same count, said of what's there before it enters.
    case count(Enum.reject(tokens, &(&1 == {:word, "already"}))) do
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

  # "Other spells you've cast this turn": than the one asking, a spell itself (or that brought the
  # permanent asking).
  def count([
        {:word, "other"},
        {:plural, {:noun, :spell}} | [{:word, "you've"}, {:word, "cast"} | _] = rest
      ]) do
    with {:ok, q, rest} <- count([{:plural, {:noun, :spell}} | rest]),
         do: {:ok, {:plus, -1, q}, rest}
  end

  # 205.2a: "card types among other nonland permanents you control".
  def count([kind, {:word, types}, {:word, "among"} | rest] = tokens)
      when types in ["type", "types"] and kind == {:noun, :card} do
    with {:ok, %Object{determiner: nil} = object, after_it} <- Object.parse(rest),
         {:ok, {:permanent, _} = requirement} <- Object.requirement(object) do
      {:ok, {:card_types_among, requirement}, after_it}
    else
      _ -> count_more(tokens)
    end
  end

  # 106.3: "mana from a Cave spent to cast it".
  def count([
        {:word, "mana"},
        {:word, "from"},
        {:word, "a"},
        {:subtype, s},
        {:word, "spent"},
        {:word, "to"},
        {:word, "cast"},
        {:word, "it"} | rest
      ]),
      do: {:ok, {:mana_from, s}, rest}

  # "Creatures that left the battlefield under your control this turn".
  def count([
        {:plural, {:type, :creature}},
        {:word, "that"},
        {:word, "left"},
        {:word, "the"},
        {:word, "battlefield"},
        {:word, "under"},
        {:word, "your"},
        {:word, "control"},
        {:word, "this"},
        {:word, "turn"} | rest
      ]),
      do: {:ok, {:happened_count, [{:leaves, {:creature, [{:controller, :you}]}, %{}}]}, rest}

  # 701.58b: "times you descended this turn".
  def count([
        {:word, "times"},
        {:word, "you"},
        {:word, "descended"},
        {:word, "this"},
        {:word, "turn"} | rest
      ]),
      do: {:ok, :times_descended, rest}

  # 702.122c: "creature that crewed it this turn".
  def count([
        {:type, :creature},
        {:word, "that"},
        {:word, "crewed"},
        {:word, "it"},
        {:word, "this"},
        {:word, "turn"} | rest
      ]),
      do: {:ok, {:count, {:creature, [:crewed_source]}}, rest}

  def count(tokens), do: count_more(tokens)

  # 122.1f: "poison counter your opponents have".
  defp count_more([
         {:word, "poison"},
         {:word, counter},
         {:word, "your"},
         {:plural, {:noun, :opponent}},
         {:word, "have"} | rest
       ])
       when counter in ["counter", "counters"],
       do: {:ok, :opponents_poison, rest}

  # "Spells you've cast this turn" (the spell asking it among them).
  defp count_more([
         {:plural, {:noun, :spell}},
         {:word, "you've"},
         {:word, "cast"},
         {:word, "this"},
         {:word, "turn"} | rest
       ]) do
    with {:ok, events, false, 1} <- Trigger.happened("you've cast a spell"),
         do: {:ok, {:happened_count, events}, rest},
         else: (_ -> :error)
  end

  # "Creatures that entered the battlefield under your control this turn", lands.
  defp count_more([
         noun,
         {:word, "that"},
         {:word, "entered"},
         {:word, "the"},
         {:word, "battlefield"},
         {:word, "under"},
         {:word, "your"},
         {:word, "control"},
         {:word, "this"},
         {:word, "turn"} | rest
       ])
       when elem(noun, 0) == :type or
              (elem(noun, 0) == :plural and elem(elem(noun, 1), 0) == :type) do
    {:type, type} = with {:plural, noun} <- noun, do: noun

    requirement =
      if type == :creature,
        do: {:creature, [{:controller, :you}]},
        else: {:permanent, [{:types, [type]}, {:controller, :you}]}

    {:ok, {:happened_count, [{:enters, requirement, %{}}]}, rest}
  end

  # "Card type among spells you've cast this turn", each once.
  defp count_more([
         {:noun, :card},
         {:word, "type"},
         {:word, "among"},
         {:plural, {:noun, :spell}},
         {:word, "you've"},
         {:word, "cast"},
         {:word, "this"},
         {:word, "turn"} | rest
       ]),
       do: {:ok, :card_types_cast_this_turn, rest}

  # 105.1: "color among other artifacts you control", each colour once.
  defp count_more([{:word, color}, {:word, "among"} | rest]) when color in ["color", "colors"] do
    with {:ok, %Object{determiner: nil} = object, rest} <- Object.parse(rest),
         {:ok, {kind, _} = requirement} when kind in [:creature, :permanent] <-
           Object.requirement(object),
         do: {:ok, {:colours_among, requirement}, rest},
         else: (_ -> :error)
  end

  # 509.1: "creature blocking it", the creature that triggered the ability.
  defp count_more([{:type, :creature}, {:word, "blocking"}, {:word, "it"} | rest]),
    do: {:ok, :blocking_subject, rest}

  # "For each card put into a graveyard this way", from anywhere.
  defp count_more([
         {:noun, :card},
         {:word, "put"},
         {:word, "into"},
         {:word, "a"},
         {:word, "graveyard"},
         {:word, "this"},
         {:word, "way"} | rest
       ]),
       do: {:ok, {:this_way, [{:to_graveyard, {:cards, [:any]}, %{}}]}, rest}

  # "For each card put into your graveyard this way": from the library, by the spell or ability
  # itself.
  defp count_more([
         {:noun, :card},
         {:word, "put"},
         {:word, "into"},
         {:word, "your"},
         {:word, "graveyard"},
         {:word, "this"},
         {:word, "way"} | rest
       ]),
       do: {:ok, :put_into_graveyard_this_way, rest}

  # "For each card returned to your hand this way": by the spell or ability itself.
  defp count_more([
         {:noun, :card},
         {:word, "returned"},
         {:word, "to"},
         {:word, "your"},
         {:word, "hand"},
         {:word, "this"},
         {:word, "way"} | rest
       ]),
       do: {:ok, :returned_this_way, rest}

  # 205.2a: "card types among cards in your graveyard", "card type among cards in all
  # graveyards".
  defp count_more([
         {:noun, :card},
         {:word, type},
         {:word, "among"},
         {:plural, {:noun, :card}},
         {:word, "in"},
         {:word, whose},
         {:word, graveyard} | rest
       ])
       when type in ["type", "types"] and
              {whose, graveyard} in [{"your", "graveyard"}, {"all", "graveyards"}] do
    zone = if whose == "your", do: :graveyard, else: :all_graveyards
    {:ok, {:card_types_among, zone}, rest}
  end

  # "Card type among cards discarded this way".
  defp count_more([
         {:noun, :card},
         {:word, type},
         {:word, "among"},
         {:plural, {:noun, :card}},
         {:word, "discarded"},
         {:word, "this"},
         {:word, "way"} | rest
       ])
       when type in ["type", "types"],
       do: {:ok, {:card_types_among, :discarded_this_way}, rest}

  # 702.157a: "for each time its squad cost was paid".
  defp count_more([
         {:word, "time"},
         {:word, "its"},
         {:word, keyword},
         {:word, "cost"},
         {:word, "was"},
         {:word, "paid"} | rest
       ])
       when is_map_key(@paid_costs, keyword),
       do: {:ok, {:times_paid, @paid_costs[keyword]}, rest}

  # 702.66a, 607.2: "instant and sorcery card exiled with it", of the cards exiled from the
  # graveyard to pay for it as it was cast.
  defp count_more([
         {:type, a},
         {:word, "and"},
         {:type, b},
         {:noun, :card},
         {:word, "exiled"},
         {:word, "with"},
         {:word, "it"} | rest
       ]),
       do: {:ok, {:exiled_to_cast, [a, b]}, rest}

  # 702.33c: "for each time it was kicked", "the number of times ~ was kicked".
  defp count_more([{:word, time}, it, {:word, "was"}, {:word, "kicked"} | rest])
       when time in ["time", "times"] and it in [{:word, "it"}, :self],
       do: {:ok, {:times_paid, :multikicker}, rest}

  # Domain (207.2c): "basic land type among lands you control".
  defp count_more([
         {:supertype, :basic},
         {:type, :land},
         {:word, type},
         {:word, "among"},
         {:plural, {:type, :land}},
         {:word, "you"},
         {:word, "control"} | rest
       ])
       when type in ["type", "types"],
       do: {:ok, {:basic_land_types, :you}, rest}

  # Converge (207.2c): "colors of mana spent to cast it", of the spell or permanent "it" is.
  defp count_more([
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

  # 202.3: "different mana value among nonland permanents you control", each value once.
  defp count_more([
         {:word, "different"},
         {:word, "mana"},
         {:word, "value"},
         {:word, "among"} | rest
       ]) do
    with {:ok, %Object{determiner: nil} = object, rest} <- Object.parse(rest),
         {:ok, {kind, _} = requirement} when kind in [:creature, :permanent] <-
           Object.requirement(object),
         do: {:ok, {:different_mana_values, requirement}, rest},
         else: (_ -> :error)
  end

  # "For each dilemma you've faced this turn".
  defp count_more([
         {:word, "dilemma"},
         {:word, "you've"},
         {:word, "faced"},
         {:word, "this"},
         {:word, "turn"} | rest
       ]),
       do: {:ok, {:happened_count, [{:dilemma, :you, %{}}]}, rest}

  # 700.2: "times you chose a mode for that spell", the one the ability triggered on.
  defp count_more([
         {:word, "times"},
         {:word, "you"},
         {:word, "chose"},
         {:word, "a"},
         {:word, "mode"},
         {:word, "for"},
         {:word, "that"},
         {:noun, :spell} | rest
       ]),
       do: {:ok, :modes_chosen, rest}

  # "For each graveyard with seven or more cards in it."
  defp count_more([
         {:word, "graveyard"},
         {:word, "with"},
         {:number, n},
         {:word, "or"},
         {:word, "more"},
         {:plural, {:noun, :card}},
         {:word, "in"},
         {:word, "it"} | rest
       ])
       when is_integer(n),
       do: {:ok, {:graveyards_of, n}, rest}

  # 201.2: "differently named lands you control", each name once.
  defp count_more([{:word, "differently"}, {:word, "named"} | rest]) do
    with {:ok, %Object{determiner: nil} = object, rest} <- Object.parse(rest),
         {:ok, {kind, _} = requirement} when kind in [:creature, :permanent] <-
           Object.requirement(object),
         do: {:ok, {:different_names, requirement}, rest},
         else: (_ -> :error)
  end

  # 205.3m: "creature types among non-Borg creatures you control", each type once.
  defp count_more([{:type, :creature}, {:word, type}, {:word, "among"} | rest])
       when type in ["type", "types"] do
    with {:ok, %Object{determiner: nil} = object, rest} <- Object.parse(rest),
         {:ok, {:creature, _} = requirement} <- Object.requirement(object),
         do: {:ok, {:creature_types_among, requirement}, rest},
         else: (_ -> :error)
  end

  # "Cards named ~ in your graveyard".
  defp count_more([
         {:plural, {:noun, :card}},
         {:word, "named"},
         :self,
         {:word, "in"},
         {:word, "your"},
         {:word, "graveyard"} | rest
       ]),
       do: {:ok, :namesakes_in_graveyard, rest}

  # "Counters among creatures you control", of every kind.
  defp count_more([{:word, "counters"}, {:word, "among"} | rest]) do
    with {:ok, %Object{determiner: nil} = object, rest} <- Object.parse(rest),
         {:ok, requirement} <- Object.requirement(object),
         do: {:ok, {:counters_among, :any, requirement}, rest},
         else: (_ -> :error)
  end

  # "Card named ~ in each graveyard".
  defp count_more([
         {:noun, :card},
         {:word, "named"},
         :self,
         {:word, "in"},
         {:word, "each"},
         {:word, "graveyard"} | rest
       ]),
       do: {:ok, :namesakes_in_graveyards, rest}

  # "The number of opponents who control a creature with power 4 or greater": with two players,
  # one or none.
  defp count_more([{:plural, {:noun, :opponent}}, {:word, "who"}, {:word, "control"} | rest]) do
    with {:ok, %Object{} = object, rest} <- Object.parse(rest),
         {:ok, requirement} <- Object.requirement(object),
         do: {:ok, {:if, {:opponent_controls, 1, requirement}, 1}, rest},
         else: (_ -> :error)
  end

  # 702.40a: "other spell cast before it this turn", by anyone.
  defp count_more([
         {:word, "other"},
         {:noun, :spell},
         {:word, "cast"},
         {:word, "before"},
         {:word, "it"},
         {:word, "this"},
         {:word, "turn"} | rest
       ]),
       do: {:ok, {:spells_cast_before, :any}, rest}

  # "For each creature destroyed this way", "the number of creatures destroyed this way".
  defp count_more([creature, {:word, "destroyed"}, {:word, "this"}, {:word, "way"} | rest])
       when creature in [{:type, :creature}, {:plural, {:type, :creature}}] do
    {:ok, events} = Trigger.read("a creature dies")
    {:ok, {:this_way, events}, rest}
  end

  # "Mounts and/or Vehicles that entered the battlefield under your control this turn".
  defp count_more([
         {:plural, {:subtype, a}},
         {:word, "and/or"},
         {:plural, {:subtype, b}},
         {:word, "that"},
         {:word, "entered"},
         {:word, "the"},
         {:word, "battlefield"},
         {:word, "under"},
         {:word, "your"},
         {:word, "control"},
         {:word, "this"},
         {:word, "turn"} | rest
       ]) do
    requirement = {:permanent, [{:subtypes, [a, b]}, {:controller, :you}]}
    {:ok, {:happened_count, [{:enters, requirement, %{}}]}, rest}
  end

  # "For each permanent destroyed this way".
  defp count_more([
         {:noun, :permanent},
         {:word, "destroyed"},
         {:word, "this"},
         {:word, "way"} | rest
       ]) do
    {:ok, events} = Trigger.read("a permanent is put into a graveyard from the battlefield")
    {:ok, {:this_way, events}, rest}
  end

  # "The number of creatures attacking you."
  defp count_more([
         {:plural, {:type, :creature}},
         {:word, "attacking"},
         {:word, "you"} | rest
       ]),
       do: {:ok, :attacking_you, rest}

  # "For each creature card exiled this way": of the cards the spell or ability exiled.
  defp count_more([
         {:type, type},
         {:noun, :card},
         {:word, "exiled"},
         {:word, "this"},
         {:word, "way"} | rest
       ]),
       do: {:ok, {:exiled_cards_this_way, [type]}, rest}

  # "The number of creatures exiled this way": by the spell or ability itself.
  defp count_more([
         {:plural, {:type, :creature}},
         {:word, "exiled"},
         {:word, "this"},
         {:word, "way"} | rest
       ]) do
    {:ok, events} = Trigger.read("a creature is exiled from the battlefield")
    {:ok, {:this_way, events}, rest}
  end

  # 122.1: "experience counter you have".
  defp count_more([
         {:word, "experience"},
         {:word, counter},
         {:word, "you"},
         {:word, "have"} | rest
       ])
       when counter in ["counter", "counters"],
       do: {:ok, :experience, rest}

  # "Creature that died under your control this turn", "creatures that were exiled under your
  # opponents' control this turn".
  defp count_more([type, {:word, "that"} | rest])
       when type in [{:type, :creature}, {:plural, {:type, :creature}}] do
    died = [{:word, "died"}, {:word, "under"}, {:word, "your"}, {:word, "control"}]
    exiled = Lexer.lex("were exiled under your opponents' control")

    {event, rest} =
      cond do
        List.starts_with?(rest, died) ->
          {{:dies, {:creature, [{:controller, :you}]}, %{}}, Enum.drop(rest, 4)}

        List.starts_with?(rest, exiled) ->
          {{:exiled, {:creature, [{:controller, :opponent}]}, %{}},
           Enum.drop(rest, length(exiled))}

        true ->
          {nil, rest}
      end

    case {event, rest} do
      {event, [{:word, "this"}, {:word, "turn"} | rest]} when event != nil ->
        {:ok, {:happened_count, [event]}, rest}

      _ ->
        if List.starts_with?(rest, [{:word, "died"}, {:word, "this"}, {:word, "turn"}]) do
          {:ok, events, false, 1} = Trigger.happened("a creature died")
          {:ok, {:happened_count, events}, Enum.drop(rest, 3)}
        else
          :error
        end
    end
  end

  # "The number of creatures that died this turn": how many times the event happened.
  defp count_more([
         {:plural, {:type, :creature}},
         {:word, "that"},
         {:word, "died"},
         {:word, "this"},
         {:word, "turn"} | rest
       ]) do
    {:ok, events, false, 1} = Trigger.happened("a creature died")
    {:ok, {:happened_count, events}, rest}
  end

  # "For each charge counter removed this way".
  defp count_more([counter, {:word, "removed"}, {:word, "this"}, {:word, "way"} | rest])
       when elem(counter, 0) in [:counter, :plural] do
    case counter do
      {:counter, kind} -> {:ok, {:removed_this_way, kind}, rest}
      {:plural, {:counter, kind}} -> {:ok, {:removed_this_way, kind}, rest}
      _ -> :error
    end
  end

  # "+1/+1 counters on ~", "a counter on ~".
  defp count_more([{:plural, {:counter, kind}} | rest]),
    do: on_self({:source_counters, kind}, rest)

  defp count_more([{:counter, kind} | rest]), do: on_self({:source_counters, kind}, rest)

  defp count_more([{:word, counter} | rest]) when counter in ["counter", "counters"],
    do: on_self({:source_counters, :any}, rest)

  # 903.8: there are no commanders here, so none is ever cast from the command zone.
  defp count_more([{:word, "time"} | rest]) do
    said = Lexer.lex("you've cast your commander from the command zone this game")
    if List.starts_with?(rest, said), do: {:ok, 0, Enum.drop(rest, length(said))}, else: :error
  end

  # "Instant and sorcery spell you've cast this turn".
  defp count_more([
         {:type, a},
         {:word, "and"},
         {:type, b},
         {:noun, :spell},
         {:word, "you've"},
         {:word, "cast"},
         {:word, "this"},
         {:word, "turn"} | rest
       ]),
       do:
         {:ok,
          {:happened_count, [{:cast, {:spell, [{:types, [a, b]}, {:controller, :you}]}, %{}}]},
          rest}

  # "Card you've drawn this turn", "creature you've cast this turn": how many times the
  # event happened (`Doppelgang.Oracle.Trigger.happened/1`).
  defp count_more([
         card,
         {:word, "you've"},
         {:word, verb},
         {:word, "this"},
         {:word, "turn"} | rest
       ])
       when card in [{:noun, :card}, {:plural, {:noun, :card}}] do
    with {:ok, events, false, 1} <-
           Trigger.happened([{:word, "you've"}, {:word, verb}, {:word, "a"}, {:noun, :card}]),
         do: {:ok, {:occurrences, events}, rest},
         else: (_ -> :error)
  end

  # "Card discarded this way": the events of that kind since the spell or ability began to
  # resolve.
  defp count_more([card, {:word, verb}, {:word, "this"}, {:word, "way"} | rest] = tokens)
       when card in [{:noun, :card}, {:plural, {:noun, :card}}] do
    with {:ok, events, false, 1} <-
           Trigger.happened([{:word, "you"}, {:word, verb}, {:word, "a"}, {:noun, :card}]),
         do: {:ok, {:this_way, events}, rest},
         else: (_ -> happened_so(tokens))
  end

  # "Nonland card discarded this way".
  defp count_more([kind, card, {:word, verb}, {:word, "this"}, {:word, "way"} | rest] = tokens)
       when card in [{:noun, :card}, {:plural, {:noun, :card}}] and elem(kind, 0) in [:type, :non] do
    with {:ok, events, false, 1} <-
           Trigger.happened([
             {:word, "you"},
             {:word, verb},
             {:word, "a"},
             kind,
             {:noun, :card}
           ]),
         do: {:ok, {:this_way, events}, rest},
         else: (_ -> happened_so(tokens))
  end

  # With two players, the opponent if you attacked them, not only a planeswalker of theirs, this
  # turn.
  defp count_more([
         {:plural, {:noun, :opponent}},
         {:word, "you"},
         {:word, "attacked"},
         {:word, "this"},
         {:word, "turn"} | rest
       ]),
       do: {:ok, {:if, happened("you attacked", %{attacked: :opponent}), 1}, rest}

  # With two players, the opponent if they lost life this turn.
  defp count_more([
         opponent,
         {:word, "who"},
         {:word, "lost"},
         {:word, "life"},
         {:word, "this"},
         {:word, "turn"} | rest
       ])
       when opponent in [{:noun, :opponent}, {:plural, {:noun, :opponent}}],
       do: {:ok, {:if, happened("an opponent lost life"), 1}, rest}

  defp count_more(tokens) do
    with :error <- phrase(tokens, @party),
         :error <- objects_or_done(tokens),
         :error <- phrase(tokens, @counted_tokens),
         :error <- had_enter(tokens) do
      case tokens do
        # 208.1: "each different power among creatures you control".
        [{:word, "different"}, {:word, power}, {:word, "among"} | rest]
        when power in ["power", "powers"] ->
          greatest(:different_powers, rest)

        [{:word, "different"}, {:word, "mana"}, {:word, value}, {:word, "among"} | rest]
        when value in ["value", "values"] ->
          different_values(rest)

        _ ->
          happened_so(tokens)
      end
    end
  end

  # ("Creatures tapped this way" are more than "creatures".)
  defp objects_or_done(tokens) do
    with {:ok, _, [_ | _]} = said <- objects(tokens),
         :error <- happened_so(tokens),
         do: said
  end

  # "Land you had enter the battlefield under your control this turn".
  defp had_enter(tokens) do
    had = Lexer.lex("you had enter the battlefield under your control this turn")
    {what, rest} = Enum.split_while(tokens, &(&1 != {:word, "you"}))

    with true <- List.starts_with?(rest, had),
         entered = Lexer.lex("entered the battlefield under your control"),
         {:ok, events, false, 1} <-
           Trigger.happened([{:word, "a"} | one_of(what)] ++ entered),
         do: {:ok, {:happened_count, events}, Enum.drop(rest, length(had))},
         else: (_ -> :error)
  end

  defp objects(tokens) do
    case Object.parse(tokens) do
      {:ok, %Object{determiner: nil} = object, rest} ->
        # (Who "they" are is `Doppelgang.Oracle.Amount`'s to say.)
        if theirs?(Enum.take(tokens, length(tokens) - length(rest))),
          do: :error,
          else: counted(object, rest)

      _ ->
        :error
    end
  end

  defp theirs?([{:word, "they"}, {:word, "control"} | _]), do: true
  defp theirs?([_ | rest]), do: theirs?(rest)
  defp theirs?([]), do: false

  @doc "What `text` says was done to things of a kind (`{:done_this_way, what, filters}`), or :error."
  def done(text) do
    case happened_so(Lexer.lex(text)) do
      {:ok, {:done_this_way, _, _} = done, []} -> {:ok, done}
      _ -> :error
    end
  end

  # What's counted is what something was done to: "spells you've cast this turn", "creatures
  # that died this turn", "artifact cards discarded this way".
  defp happened_so(tokens) do
    {said, rest} = Enum.split_while(tokens, &(&1 != {:word, "this"}))

    case {Enum.reverse(said), rest} do
      {[verb | what], [_, {:word, "turn"} | rest]} ->
        happened_this_turn(Enum.reverse(what), [verb], rest)

      {[{:word, verb} | what], [_, {:word, "way"} | rest]} ->
        done_this_way(Enum.reverse(what), verb, rest)

      _ ->
        :error
    end
  end

  # (An "other" spell than the one this is said of or by, which was cast this turn too.)
  defp happened_this_turn([{:word, "other"} | what], [{:word, "cast"}] = verb, rest) do
    with {:ok, q, rest} <- happened_this_turn(what, verb, rest), do: {:ok, {:plus, -1, q}, rest}
  end

  defp happened_this_turn(what, verb, rest) do
    {what, who} =
      case Enum.split(what, -1) do
        {what, [{:word, you}]} when you in ["you've", "you"] -> {what, :you}
        {what, [{:word, that}]} when that in ["that", "that've"] -> {what, :that}
        _ -> split_opponents(what)
      end

    # ("Creatures that died under your control this turn".)
    said =
      case {who, one_of(what)} do
        {_, []} ->
          []

        {:you, one} ->
          [{:word, "you've"} | verb] ++ [{:word, "a"} | one]

        {:opponent, one} ->
          [{:word, "an"}, {:noun, :opponent} | verb] ++ [{:word, "a"} | one]

        {:that, one} ->
          [{:word, "a"} | one] ++ verb

        {nil, one}
        when verb in [[{:word, "cast"}], [{:word, "sacrificed"}], [{:word, "discarded"}]] ->
          [{:word, "a"}, {:noun, :player} | verb] ++ [{:word, "a"} | one]

        _ ->
          []
      end

    with [_ | _] <- said,
         {:ok, events, false, 1} <- Trigger.happened(said),
         do: {:ok, {:happened_count, events}, rest},
         else: (_ -> :error)
  end

  defp split_opponents(what) do
    case Enum.split(what, -3) do
      {what, [{:word, "your"}, {:plural, {:noun, :opponent}}, {:word, "have"}]} ->
        {what, :opponent}

      _ ->
        {what, nil}
    end
  end

  defp one_of(tokens), do: Enum.map(tokens, &with({:plural, one} <- &1, do: one))

  @done %{
    "sacrificed" => :sacrificed,
    "destroyed" => :destroyed,
    "tapped" => :tapped,
    "milled" => :milled,
    "discarded" => :discarded,
    "exiled" => :exiled
  }
  @card_filters ~w(types not_type subtype subtypes supertype not_supertype)a

  # "Creatures tapped this way", "each land card milled this way": `{:done_this_way, what,
  # filters}`, of what the spell or ability did it to so far.
  # ("Creatures you controlled that were destroyed this way.")
  defp done_this_way(what, verb, rest) when is_map_key(@done, verb) do
    case Enum.split(what, -4) do
      {what, [{:word, "you"}, {:word, "controlled"}, {:word, "that"}, {:word, was}]}
      when was in ["was", "were"] ->
        with {:ok, {:done_this_way, done, filters}, rest} <- done_this_way(what, verb, rest),
             do: {:ok, {:done_this_way, done, [:theirs | filters]}, rest}

      _ ->
        done_to_all(what, verb, rest)
    end
  end

  # ("Creatures that died this way.")
  defp done_this_way(what, "died", rest) do
    case Enum.split(what, -1) do
      {what, [{:word, "that"}]} -> done_this_way(what, "destroyed", rest)
      _ -> :error
    end
  end

  # "Creature cards put into your graveyard this way."
  defp done_this_way(what, "graveyard", rest) do
    {what, put} = Enum.split(what, -3)

    case put do
      [{:word, "put"}, {:word, "into"}, {:word, whose}] when whose in ["your", "a", "their"] ->
        card? = Enum.any?(what, &(&1 in [{:noun, :card}, {:plural, {:noun, :card}}]))
        done_this_way(what, if(card?, do: "milled", else: "destroyed"), rest)

      _ ->
        :error
    end
  end

  defp done_this_way(_what, _verb, _rest), do: :error

  defp done_to_all(what, verb, rest) do
    with {:ok, %Object{determiner: nil, other: false} = object, []} <- Object.parse(what),
         {:ok, filters} <- done_to(object) do
      # (Permanents, as they last existed, not cards in exile.)
      card? = Enum.any?(object.nouns, &({:noun, :card} in &1))
      done = if verb == "exiled" and not card?, do: :exiled_from_play, else: @done[verb]
      {:ok, {:done_this_way, done, filters}, rest}
    else
      _ -> :error
    end
  end

  defp done_to(object) do
    case object.adjectives == [] and object.qualifiers == [] and card_types(object.nouns) do
      {:ok, :any} ->
        {:ok, []}

      {:ok, types} ->
        {:ok, [{:types, types}]}

      _ ->
        case Object.requirement(object) do
          {:ok, :creature} -> {:ok, [{:types, [:creature]}]}
          {:ok, {:creature, filters}} -> only_card([{:types, [:creature]} | filters])
          {:ok, {:permanent, filters}} -> only_card(filters)
          _ -> :error
        end
    end
  end

  defp only_card(filters) do
    if Enum.all?(filters, &(&1 == :nontoken or (is_tuple(&1) and elem(&1, 0) in @card_filters))),
      do: {:ok, filters},
      else: :error
  end

  defp all_graveyards(object, rest) do
    with true <- object.adjectives == [] and object.qualifiers == [] and not object.other,
         {:ok, types} <- card_types(object.nouns),
         do: {:ok, {:all_graveyard_cards, types}, rest},
         else: (_ -> :error)
  end

  defp on_self({:source_counters, kind}, [{:word, "on"}, {:said, who} | rest]),
    do: {:ok, {:measure, {:counters, kind}, {:said, who}}, rest}

  defp on_self(q, [{:word, "on"}, :self | rest]), do: {:ok, q, rest}

  # "Charge counters on it": of the object last mentioned (`{:counters_on, :it, kind}`).
  # "+1/+1 counters on lands you control".
  defp on_self({:source_counters, _} = q, [{:word, "among"} | rest]),
    do: on_self(q, [{:word, "on"} | rest])

  defp on_self({:source_counters, _} = q, [{:word, "on"}, {:word, "other"} | rest]) do
    with {:ok, {:counters_among, kind, requirement}, rest} <-
           on_self(q, [{:word, "on"} | rest]),
         {of, filters} <- if(requirement == :creature, do: {:creature, []}, else: requirement),
         do: {:ok, {:counters_among, kind, {of, [:another | filters]}}, rest},
         else: (_ -> :error)
  end

  defp on_self({:source_counters, kind}, [{:word, "on"} | [{:plural, _} | _] = rest]) do
    with {:ok, %Object{determiner: nil} = object, rest} <- Object.parse(rest),
         {:ok, requirement} <- Object.requirement(object),
         do: {:ok, {:counters_among, kind, requirement}, rest},
         else: (_ -> :error)
  end

  defp on_self({:source_counters, kind}, [{:word, "on"}, {:word, "it"} | rest]),
    do: {:ok, {:counters_on, :it, kind}, rest}

  defp on_self(_q, _rest), do: :error

  # "Creature cards in all graveyards".
  defp counted(object, [{:word, "in"}, {:word, "all"}, {:word, "graveyards"} | rest]),
    do: all_graveyards(object, rest)

  # "Cards in your opponents' graveyards".
  defp counted(object, [
         {:word, "in"},
         {:word, "your"},
         {:word, "opponents'"},
         {:word, "graveyards"} | rest
       ]) do
    with true <- object.adjectives == [] and object.qualifiers == [] and not object.other,
         {:ok, types} <- card_types(object.nouns),
         do: {:ok, {:opponents_graveyard_cards, types}, rest},
         else: (_ -> :error)
  end

  # With two players, the defending player is the opponent.
  defp counted(object, [
         {:word, "in"},
         {:word, "defending"},
         {:word, "player's"},
         {:word, "graveyard"} | rest
       ]),
       do:
         counted(object, [
           {:word, "in"},
           {:word, "your"},
           {:word, "opponents'"},
           {:word, "graveyards"} | rest
         ])

  # "Instant and sorcery cards you own in exile and in your graveyard".
  defp counted(%Object{qualifiers: [owner: :you]} = object, [
         {:word, "in"},
         {:word, "exile"},
         {:word, "and"},
         {:word, "in"},
         {:word, "your"},
         {:word, "graveyard"} | rest
       ]) do
    with true <- object.adjectives == [] and not object.other,
         {:ok, types} <- card_types(object.nouns),
         do: {:ok, {:exile_and_graveyard_cards, types}, rest},
         else: (_ -> :error)
  end

  # "Cards you own in exile".
  defp counted(%Object{qualifiers: [owner: :you]} = object, [
         {:word, "in"},
         {:word, "exile"} | rest
       ]) do
    with true <- object.adjectives == [] and not object.other,
         {:ok, types} <- card_types(object.nouns),
         do: {:ok, {:exile_cards, types}, rest},
         else: (_ -> :error)
  end

  # "Artifact card", "Artificer card in your graveyard": by a subtype.
  defp counted(
         %Object{nouns: [[{:subtype, s}, {:noun, :card}]], qualifiers: [], other: false} = object,
         [{:word, "in"}, {:word, "your"}, {:word, "graveyard"} | rest]
       ),
       do: {:ok, {:graveyard_matching, [{:subtypes, [s]} | object.adjectives]}, rest}

  # "Noncreature, nonland cards in your graveyard": cards there with these qualities.
  defp counted(
         %Object{nouns: [[{:noun, :card}]], adjectives: [_ | _], qualifiers: [], other: false} =
           object,
         [{:word, "in"}, {:word, "your"}, {:word, "graveyard"} | rest]
       ),
       do: {:ok, {:graveyard_matching, object.adjectives}, rest}

  defp counted(object, [{:word, "in"}, {:word, "your"}, {:word, zone} | rest])
       when zone in ["graveyard", "hand", "library"] do
    with true <- object.adjectives == [] and object.qualifiers == [] and not object.other,
         {:ok, types} <- card_types(object.nouns) do
      cond do
        zone == "graveyard" -> {:ok, {:graveyard_cards, types}, rest}
        zone == "library" and types == :any -> {:ok, :library_cards, rest}
        zone == "library" -> :error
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

  # "Other instant and sorcery spells you've cast before it this turn": the spells cast
  # earlier than the one that triggered the ability.
  defp counted(
         object,
         [
           {:word, "you've"},
           {:word, "cast"},
           {:word, "before"},
           {:word, "it"},
           {:word, "this"},
           {:word, "turn"} | rest
         ]
       ) do
    spells? = Enum.all?(object.nouns, &match?([{:type, _} | _], &1))
    types = for [{:type, t} | _] <- object.nouns, do: t

    if spells? and object.other and object.adjectives == [] and object.qualifiers == [],
      do: {:ok, {:spells_cast_before, types}, rest},
      else: :error
  end

  # "Other attacking creature that shares a creature type with it": those, other than the
  # creature that triggered the ability, with a creature type in common with it.
  defp counted(
         object,
         [
           {:word, "that"},
           {:word, "shares"},
           {:word, "a"},
           {:type, :creature},
           {:word, "type"},
           {:word, "with"},
           {:word, "it"} | rest
         ]
       ) do
    with true <- object.other,
         {:ok, {kind, filters}} when kind in [:creature, :permanent] <-
           Object.requirement(%{object | other: false}),
         do: {:ok, {:sharing_type, {kind, filters}}, rest},
         else: (_ -> :error)
  end

  # "Aura and Equipment attached to it": what's attached to the permanent the ability is about;
  # "attached to ~", to its source.
  defp counted(object, [{:word, "attached"}, {:word, "to"}, it | rest])
       when it in [{:word, "it"}, :self] do
    case Object.requirement(object) do
      {:ok, {:permanent, [subtypes: _]} = requirement} ->
        {:ok, {:attached_to_subject, requirement}, rest}

      _ ->
        :error
    end
  end

  # "Modified creature you controlled as you cast ~": as many as there were once it was cast
  # (`Object.as_cast`).
  defp counted(object, [
         {:word, "you"},
         {:word, "controlled"},
         {:word, "as"},
         {:word, "you"},
         {:word, "cast"},
         :self | rest
       ]) do
    object = %{object | qualifiers: object.qualifiers ++ [{:controller, :you}]}
    with {:ok, count, rest} <- permanents(object, rest), do: {:ok, {:as_cast, count}, rest}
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

  # 202.3: "different mana values among instant and sorcery cards in your graveyard".
  defp different_values(tokens) do
    with {:ok, %Object{determiner: nil, adjectives: [], qualifiers: []} = object,
          [{:word, "in"}, {:word, "your"}, {:word, "graveyard"} | rest]} <- Object.parse(tokens),
         {:ok, types} <- card_types(object.nouns),
         do: {:ok, {:different_card_values, types}, rest},
         else: (_ -> :error)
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
  defp happened(text, more \\ %{}) do
    {:ok, events, false, n} = Trigger.happened(text)

    {:happened,
     for({event, subject, opts} <- events, do: {event, subject, Map.merge(opts, more)}), n}
  end

  defp greatest(term, tokens) do
    with {:ok, %Object{determiner: nil} = object, rest} <- Object.parse(tokens),
         {:ok, {kind, _} = requirement} when kind in [:creature, :permanent] <-
           Object.requirement(object),
         do: {:ok, {term, requirement}, rest},
         else: (_ -> :error)
  end
end
