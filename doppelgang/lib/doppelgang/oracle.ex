defmodule Doppelgang.Oracle do
  @moduledoc """
  Reads cards' rules from their oracle text, so that cards are written down
  as they're printed rather than programmed one by one.

  Cards come from `priv/cards.txt`, laid out like a card: the name and mana
  cost, then the type line with power/toughness, then a line per paragraph
  of rules text. `parse/1` turns one into the attributes `Doppelgang.Card`
  keeps (see there for what each means), plus the tokens its effects create.

  Rules text is read a line at a time, after dropping reminder text (in
  parentheses, 207.2a) and ability words (207.2c), and writing `~` for the
  card's name and for "this creature", "this artifact" and so on (201.5).
  A line is one of:

    * keywords, comma separated ("Flying, deathtouch", 702)
    * a triggered ability: "When/Whenever/At [event], [effect]" (603)
    * an activated ability: "[cost]: [effect]" (602); "{T}: Add {G}" is a
      mana ability (605), as are "Add {R} or {G}", "Add {W}{U}", "Add {C}"
      and "Add one mana of any color"
    * "~ enters tapped" and "~ enters with N +1/+1 counters on it" (614.1c)
    * for an instant or sorcery, its effect (with all such lines together)

  An effect is a sequence of sentences, each a sequence of clauses joined
  by "then" or "and". The grammar below covers the sentences of the cards
  so far; anything else is an error naming the text it couldn't read, so a
  new card shows what grammar it needs.
  """

  alias Doppelgang.Oracle.{
    Companion,
    Conditions,
    Copy,
    Description,
    Effect,
    Lexer,
    Object,
    Optional,
    Quantity,
    Trigger,
    Words
  }

  @numbers Words.numbers()
  # 603.4: an intervening "if" clause, up to its comma (a comma in a card's name after
  # "named" isn't one).
  # "Put it on top of its owner's library instead of into that player's graveyard".
  @countered_instead ~r/^(.+?) instead of (?:putting it )?into (?:its owner|that player)'s graveyard(?:, then (.+))?()$/
  @intervening_if Regex.compile!("^if ((?:named " <> Lexer.name_source() <> "|[^,])+), (.+)$")
  @number_word "(?:a|an|one|two|three|four|five|six|seven|eight|nine|ten|\\d+|X)"
  @number "(#{@number_word})"

  # Keywords that are triggered abilities, as a static ability gives them ("has prowess").
  @granted_triggers %{"prowess" => "Prowess", "persist" => "Persist"}

  @keywords Words.keywords()
  @keyword_atoms Words.keyword_atoms()

  # How many passes of "you may repeat this process any number of times" one resolution may make.
  @repeat_limit 100

  # "Any number of lands": more than any game sees.
  @any_number 1_000_000

  # 702.136a.
  @riot %{n: 1, of: [{:counter, :p1p1}, {:keyword, :haste}]}

  # Of a permanent that enters as a copy of another.
  @same_counters " If you do, it enters with additional counters on it equal to the same number and kinds of counters the copied permanent has on it."

  # Every word the parser turns into an atom comes from `Doppelgang.Oracle.Words`.
  @colours Words.colours()
  @cast_steps %{
    "upkeep" => :upkeep,
    "draw" => :draw,
    "beginning of combat" => :beginning_of_combat,
    "declare attackers" => :declare_attackers,
    "declare blockers" => :declare_blockers,
    "combat damage" => :combat_damage,
    "end of combat" => :end_of_combat,
    "end" => :end
  }
  @mana Words.mana()
  @supertypes Words.supertypes()
  # Kinds of card a target or search can ask for: card types, or a permanent card (110.4).
  @types Words.types()
  @type_atoms Map.values(@types)
  @card_types Map.put(@types, "permanent", :permanent)
  @subtypes Words.subtypes()

  # 702.14.
  @landwalks %{
    "islandwalk" => {:landwalk, :island},
    "swampwalk" => {:landwalk, :swamp},
    "forestwalk" => {:landwalk, :forest},
    "mountainwalk" => {:landwalk, :mountain},
    "plainswalk" => {:landwalk, :plains}
  }

  # The planeswalker tokens empower makes, by the subtype it names.
  @empowered %{"Jace" => "Jace\nPlaneswalker — Jace\n[−1]: Surveil 1.\n[−3]: Draw a card."}

  @subtype_names Map.new(@subtypes, fn {name, subtype} -> {subtype, String.capitalize(name)} end)

  @doc """
  Every card in a cards file: `%{cards: %{name => attributes}, tokens:
  %{name => attributes}}`. Raises listing every card it can't read.
  """
  def read!(path) do
    results =
      path
      |> File.read!()
      |> String.split("\n")
      |> Enum.reject(&String.starts_with?(&1, "#"))
      |> Enum.join("\n")
      |> String.split(~r/\n\s*\n/, trim: true)
      |> Enum.map(&with_text(&1, parse(&1)))

    case for {:error, name, text} <- results, do: "  #{name}: #{text}" do
      [] ->
        {cards, tokens} =
          Enum.map_reduce(
            for({:ok, card, tokens} <- results, do: {card, tokens}),
            %{},
            &merge_tokens/2
          )

        # The other faces of multi-face cards, known by name but not cards on their own.
        faces = for card <- cards, face <- Map.get(card, :faces, []), do: {face.name, face}
        cards = Enum.map(cards, &Map.delete(&1, :faces))

        %{cards: Map.new(cards, &{&1.name, &1}), tokens: tokens, faces: Map.new(faces)}

      errors ->
        raise ArgumentError, "can't read the rules of:\n" <> Enum.join(errors, "\n")
    end
  end

  @doc """
  The cards, tokens and faces of two files read, together. Tokens are known by name
  across cards, so a token of the second file that has the name of a different one in the
  first is renamed in the second file's cards: with its power and toughness, or in a set's
  file (`set?`) with its keywords, or else a hash of its definition.
  """
  def merge(acc, %{cards: cards, tokens: tokens, faces: faces}, set? \\ false) do
    {cards, tokens, faces} =
      Enum.reduce(tokens, {cards, tokens, faces}, fn {name, token}, {cards, tokens, faces} ->
        case acc.tokens do
          %{^name => other} when other != token ->
            keywords = Enum.map(Map.get(token, :keywords, []), &inspect/1)

            # The shortest of these that isn't another token's name.
            names =
              if set?,
                do: [Enum.join([name, "with" | keywords], " ")],
                else: token_names(name, token)

            free? = fn new ->
              Enum.all?([acc.tokens, tokens], &(Map.get(&1, new, token) == token))
            end

            new = Enum.find(names, "#{name} #{:erlang.phash2(token)}", free?)

            # In every face that makes one, and in the abilities of tokens that do.
            renamed = &Map.new(&1, fn {k, c} -> {k, rename_token(c, name, new)} end)
            tokens = tokens |> Map.delete(name) |> renamed.() |> Map.put(new, token)
            {renamed.(cards), tokens, renamed.(faces)}

          _ ->
            {cards, tokens, faces}
        end
      end)

    %{
      cards:
        Map.merge(acc.cards, cards, fn name, _, _ -> raise "#{name} is in two card files" end),
      tokens: Map.merge(acc.tokens, tokens),
      faces: Map.merge(acc.faces, faces)
    }
  end

  # "Spirit 1/1", "Spirit 1/1 white and black", "Spirit 1/1 white and black, flying".
  defp token_names(name, token) do
    size = "#{name} #{size_name(token)}"
    colours = for {word, c} <- @colours, c in Map.get(token, :colours, []), do: word
    colours = if colours == [], do: "colorless", else: Enum.join(colours, " and ")

    keywords =
      for k <- Map.get(token, :keywords, []), is_atom(k), do: String.replace("#{k}", "_", " ")

    [size, "#{size} #{colours}", Enum.join(["#{size} #{colours}" | keywords], ", ")]
  end

  # A card's rules text, for `Doppelgang.Rating`: each face's lines after its name and type.
  defp with_text(block, {:ok, card, tokens}) do
    text =
      block
      |> String.split(~r/\n\/\/\n/)
      |> Enum.flat_map(&(&1 |> String.split("\n", trim: true) |> Enum.drop(2)))
      |> Enum.join("\n")

    {:ok, Map.put(card, :text, text), tokens}
  end

  defp with_text(_block, error), do: error

  # Tokens are known by name (111.4: their subtypes). Two different tokens with the same
  # subtypes (a 1/1 and a 2/2 Spirit) are told apart by adding power and toughness to the
  # later card's one, here and in its effects.
  defp merge_tokens({card, tokens}, acc) do
    Enum.reduce(tokens, {card, acc}, fn {name, token}, {card, acc} ->
      case acc do
        %{^name => ^token} ->
          {card, acc}

        %{^name => _} ->
          # (Same size and name, a different token: by what it has, a 4/4 Beast with trample.)
          sized = "#{name} #{size_name(token)}"

          with_keywords =
            Enum.join([sized, "with" | Enum.map(token[:keywords] || [], &keyword_name/1)], " ")

          # (The same token again, from another card, is the one already renamed.)
          renamed =
            Enum.find([sized, with_keywords], fn candidate ->
              acc[candidate] in [nil, token]
            end) || raise(ArgumentError, "two different #{sized} tokens")

          {rename_token(card, name, renamed), Map.put(acc, renamed, token)}

        _ ->
          {card, Map.put(acc, name, token)}
      end
    end)
  end

  # (An X/X one, by what X is.)
  defp size_name(%{power: {:amount, _} = amount}), do: "of size #{:erlang.phash2(amount)}"
  defp size_name(token), do: "#{token[:power]}/#{token[:toughness]}"

  defp keyword_name(keyword) when is_atom(keyword), do: Atom.to_string(keyword)
  defp keyword_name(keyword), do: inspect(keyword)

  defp rename_token({:create_tokens, n, name}, name, renamed), do: {:create_tokens, n, renamed}

  defp rename_token({kind, n, name, who}, name, renamed)
       when kind in [:create_tokens, :create_tapped_tokens],
       do: {kind, n, renamed, who}

  defp rename_token({:amass, t, n, name}, name, renamed), do: {:amass, t, n, renamed}
  defp rename_token({:endure, n, i, name}, name, renamed), do: {:endure, n, i, renamed}
  defp rename_token({:mobilize, n, name}, name, renamed), do: {:mobilize, n, renamed}

  defp rename_token({:create_tapped_tokens, n, name}, name, renamed),
    do: {:create_tapped_tokens, n, renamed}

  defp rename_token({:create_attacking_tokens, n, name}, name, renamed),
    do: {:create_attacking_tokens, n, renamed}

  defp rename_token(term, name, renamed) when is_tuple(term),
    do: term |> Tuple.to_list() |> rename_token(name, renamed) |> List.to_tuple()

  defp rename_token(term, name, renamed) when is_list(term),
    do: Enum.map(term, &rename_token(&1, name, renamed))

  defp rename_token(term, name, renamed) when is_map(term),
    do: Map.new(term, fn {k, v} -> {k, rename_token(v, name, renamed)} end)

  defp rename_token(term, _name, _renamed), do: term

  @doc """
  One card's rules from its text (see the module doc): `{:ok, attributes,
  tokens}`, or `{:error, name, text}` with the text it couldn't read.
  """
  def parse(text) do
    case String.split(text, ~r/\n\/\/\n/) do
      [front, other] -> parse_faces(front, other)
      [_] -> parse_face(text)
    end
  end

  # Two faces, written one after the other with a line "//" between them: the card is its
  # first face (715.4, 712.8a: its characteristics outside the stack, or front face up), and
  # the other is `faces`, named in it:
  #   * an Adventure (715) or Omen spell, cast instead of the card from the hand, or a spell
  #     cast as a copy while the permanent is prepared: `spell_face: {kind, name}`
  #   * the second half of a split card (709), `spell_face: {:split, name}`
  #   * the land back face of a modal double-faced card (712.2), played instead of the card
  #     as its owner's land play: `modal_face: name`. (Modal faces with a mana cost aren't
  #     read yet.)
  #   * the melded face (712.4) the card's meld ability names (701.42a)
  #   * the back face of a transforming double-faced card (712), with no mana cost:
  #     `back: name`. 712.8d-e: it has no mana cost; its colour indicator gives it its colour,
  #     the front face's (none for a land) unless a line after its type line says
  #     ("Color indicator: {R}{W}").
  # A face's `whole` is the card's name.
  defp parse_faces(front, other) do
    [_, name, _] = Regex.run(~r/^(.*?)\s*((?:\{[^}]+\})*)$/, hd(String.split(front, "\n")))

    try do
      case faces(front, other) do
        {:error, _face, text} -> {:error, name, text}
        ok -> ok
      end
    catch
      {:unsupported, text} -> {:error, name, text}
    end
  end

  defp faces(front, other) do
    with {:ok, card, tokens} <- parse_face(front),
         {:ok, face, face_tokens} <- parse_face(other) do
      face = Map.put(face, :whole, card.name)
      spell? = Enum.any?(face.types, &(&1 in [:instant, :sorcery]))

      {card, face} =
        cond do
          # 712.2: a modal double-faced card's land face, which nothing on the front turns it
          # into (a transforming card says how it transforms).
          :land in face.types and not Regex.match?(~r/transform/i, front) ->
            {Map.put(card, :modal_face, face.name), face}

          # 712.4: the melded face its meld ability names (701.42a), the face of no card on
          # its own; its colour indicator is its fronts' colour (taken as this front's).
          {:meld, face.name} in Enum.flat_map(Map.get(card, :triggers, []), & &1.effects) ->
            colours = Map.get(card, :colours) || colours_of(card.mana_cost)
            {card, Map.put(face, :colours, colours)}

          not spell? and face.mana_cost == [] ->
            # A land back has no colour indicator of its own ("Color indicator:" says otherwise).
            colours =
              if :land in face.types,
                do: [],
                else: Map.get(card, :colours) || colours_of(card.mana_cost)

            # 202.3b: a transforming card's back face has its front face's mana value.
            face = Map.put(face, :mana_value, mana_total(card.mana_cost))
            {Map.put(card, :back, face.name), Map.put_new(face, :colours, colours)}

          Map.get(face, :aftermath, false) ->
            {Map.put(card, :spell_face, {:aftermath, face.name}), face}

          :adventure in face.subtypes ->
            {Map.put(card, :spell_face, {:adventure, face.name}), face}

          :omen in face.subtypes ->
            {Map.put(card, :spell_face, {:omen, face.name}), face}

          Map.get(card, :enters_prepared, false) or prepares?(card) ->
            {Map.put(card, :spell_face, {:prepare, face.name}), face}

          # 712: a double-faced card either face of which can be cast (712.3), and which turns over:
          # `back`, and `back_castable`.
          not spell? and Regex.match?(~r/transform/i, front) ->
            {Map.merge(card, %{back: face.name, back_castable: true}), face}

          # 712.3: a modal double-faced card, either face of which is cast.
          not spell? and face.mana_cost != [] and :room not in card.subtypes and
              not Enum.any?(card.types, &(&1 in [:instant, :sorcery])) ->
            {Map.merge(card, %{back: face.name, back_castable: true}), face}

          # 709: a split card: either half is cast; anywhere else it has the characteristics of
          # both (709.4: its mana value is the total, its colours all of them). The first half
          # is the card, the other its spell face.
          # 709.5: a Room is one, of two enchantments (`Card.room/2`).
          (card.types == face.types and card.types in [[:instant], [:sorcery]]) or
              (:room in card.subtypes and :room in face.subtypes) ->
            value = Enum.sum(for c <- [card, face], do: mana_total(c.mana_cost))
            colours = Enum.uniq(colours_of(card.mana_cost) ++ colours_of(face.mana_cost))

            {Map.merge(card, %{
               spell_face: {:split, face.name},
               mana_value: value,
               colours: colours
             }), face}

          true ->
            throw({:unsupported, "the faces of #{card.name}"})
        end

      {:ok, Map.put(card, :faces, [face]), Map.merge(tokens, face_tokens)}
    end
  end

  # 202.3: the total amount of mana in a cost (`Doppelgang.Card.mana_value/1`).
  defp mana_total(cost) do
    for symbol <- cost, reduce: 0 do
      n ->
        case symbol do
          k when is_integer(k) -> n + k
          :X -> n
          {:hybrid, k, _} when is_integer(k) -> n + k
          _ -> n + 1
        end
    end
  end

  # 310.11b: a Siege's intrinsic ability, written as the rules do.
  defp siege_defeat(lines, %{subtypes: subtypes}, name) do
    if :siege in subtypes,
      do:
        lines ++
          [
            normalise(
              "When the last defense counter is removed from this permanent, exile it. If you do, you may cast it transformed without paying its mana cost.",
              name
            )
          ],
      else: lines
  end

  defp colours_of(mana_cost) do
    for symbol <- mana_cost,
        colour <- if(is_tuple(symbol), do: Tuple.to_list(symbol), else: [symbol]),
        colour in [:W, :U, :B, :R, :G],
        uniq: true,
        do: colour
  end

  # Alternative costs that change the spell's text (612): 702.148a cleave removes the words
  # in square brackets, 702.96a overload changes "target" to "each". The card reads as its
  # text without that, and as `text_changed[kind]` with it (`Card.cast_as/2`).
  defp parse_face(text) do
    case Regex.run(~r/\n(Cleave|Overload) ((?:\{[^}]+\})+)(?: \(.*\))?(?=\n|$)/, text) do
      nil ->
        parse_plain_face(text)

      [line, keyword, cost] ->
        text = String.replace(text, line, "")

        {kind, plain, changed} =
          case keyword do
            "Cleave" ->
              {:cleave, String.replace(text, ["[", "]"], ""),
               String.replace(text, ~r/ ?\[[^\]]*\]/, "")}

            "Overload" ->
              [head, type | rules] = String.split(text, "\n")
              rules = Enum.map(rules, &String.replace(&1, ~r/\btarget\b/, "each"))
              {:overload, text, Enum.join([head, type | rules], "\n")}
          end

        with {:ok, card, tokens} <- parse_plain_face(plain),
             {:ok, other, other_tokens} <- parse_plain_face(changed) do
          alternative = %{kind: kind, cost: cost(cost), condition: nil}

          card =
            card
            |> add(:alternative_costs, [alternative])
            |> Map.put(:text_changed, %{kind => other.spell})

          {:ok, card, Map.merge(tokens, other_tokens)}
        end
    end
  end

  defp parse_plain_face(text), do: quoted_tokens(fn -> read_plain_face(text) end)

  defp read_plain_face(text) do
    text =
      if text =~ ~r/^As .+ enters, choose another .+ you control\.$/m,
        do: String.replace(text, ~r/\b([Tt])he chosen creature\b/, "\\1he creature chosen for ~"),
        else: text

    # 614.12b: "• Abzan — [ability]" after "choose Abzan or Mardu": the word isn't an ability word.
    text =
      case Regex.run(~r/^As this \w+ enters, choose ([A-Z]\w+) or ([A-Z]\w+)\.$/m, text) do
        [_, a, b] -> Regex.replace(~r/^• (#{a}|#{b}) — /m, text, "• Anchor \\1: ")
        nil -> text
      end

    [head, type_line | lines] = text |> String.split("\n", trim: true) |> Enum.map(&String.trim/1)
    [_, name, cost] = Regex.run(~r/^(.*?)\s*((?:\{[^}]+\})*)$/, head)

    try do
      card = Map.merge(%{name: name, mana_cost: mana_cost(cost)}, type_line(type_line))
      {card, lines} = colour_indicator(card, lines)
      spell? = Enum.any?(card.types, &(&1 in [:instant, :sorcery]))

      {card, spell_text, tokens} =
        lines
        |> Enum.map(&(&1 |> first_name(card, name) |> normalise(name)))
        |> Enum.reject(&(&1 == ""))
        |> siege_defeat(card, name)
        |> modal_abilities()
        |> level_striations()
        |> station_striations()
        |> class_levels()
        |> backup()
        |> Enum.reduce({card, [], %{}}, fn line, {before, _, _} = acc ->
          {card, spell_text, tokens} = line(line, spell?, acc)
          {with_text(card, before, line, name), spell_text, tokens}
        end)

      {card, tokens} =
        if spell? do
          {spell, spell_tokens} = spell(spell_text)
          card = Map.put(card, :spell, gift_first(card, spell))
          facts = Enum.uniq(as_cast(spell))
          card = if facts == [], do: card, else: Map.put(card, :as_cast, facts)

          card =
            if card[:splice],
              do: put_in(card.splice[:text], Enum.join(spell_text, " ")),
              else: card

          {card, Map.merge(tokens, spell_tokens)}
        else
          {card, tokens}
        end

      {stars, card} = Map.pop(card, :stars, [])

      if Enum.sort(stars) != card |> Map.get(:cda, %{}) |> Map.keys() |> Enum.sort(),
        do: throw({:unsupported, "*"})

      if :planeswalker in card.types and card.mana_cost != [] and
           not Map.has_key?(card, :loyalty),
         do: throw({:unsupported, "a planeswalker with no loyalty"})

      # 306.5b: a planeswalker enters with its printed loyalty in loyalty counters.
      card =
        case card do
          %{loyalty: n} ->
            Map.update(card, :enters_with, %{loyalty: n}, &Map.put(&1, :loyalty, n))

          # 310.4b: a battle enters with its printed defense in defense counters.
          %{defense: n} ->
            Map.update(card, :enters_with, %{defense: n}, &Map.put(&1, :defense, n))

          _ ->
            card
        end

      card =
        if text =~ ~r/exiled with |exile another card with /, do: link_exiled(card), else: card

      card =
        case card do
          %{additional_either: [_, []], spell: %{choose: {:if, :kicked, _, _}}} ->
            Map.put_new(card, :additional_kicks, :paid)

          _ ->
            card
        end

      {:ok, Map.update(card, :abilities, intrinsic(card), &(intrinsic(card) ++ &1)), tokens}
    catch
      {:unsupported, text} -> {:error, name, text}
    end
  end

  # 607.2a: "a card exiled with ~" in one ability is one another of its abilities exiled: from the
  # top of a library, too (what's exiled from the battlefield is linked as it is).
  defp link_exiled(card),
    do:
      Map.new(card, fn {k, v} -> {k, if(k in [:triggers, :abilities], do: linked(v), else: v)} end)

  defp linked({:exile_top, n, who}), do: {:exile_top, n, who, :linked}
  defp linked(t) when is_tuple(t), do: t |> Tuple.to_list() |> linked() |> List.to_tuple()
  defp linked(l) when is_list(l), do: Enum.map(l, &linked/1)

  defp linked(m) when is_map(m) and not is_struct(m),
    do: Map.new(m, fn {k, v} -> {k, linked(v)} end)

  defp linked(term), do: term

  # What a spell asks of the game as it's cast (`Card.as_cast`).
  defp as_cast({:as_cast, _} = fact), do: [fact]
  defp as_cast(term) when is_tuple(term), do: term |> Tuple.to_list() |> as_cast()
  defp as_cast(term) when is_list(term), do: Enum.flat_map(term, &as_cast/1)

  defp as_cast(term) when is_map(term) and not is_struct(term),
    do: term |> Map.values() |> as_cast()

  defp as_cast(_term), do: []

  # 204: "Color indicator: {R}{W}", a line after the type line of a face with no mana cost
  # that is other colours than the card's front.
  defp colour_indicator(card, ["Color indicator: " <> colours | lines]),
    do: {Map.put(card, :colours, mana_cost(colours)), lines}

  defp colour_indicator(card, lines), do: {card, lines}

  # 702.174b: the opponent draws the gifted card before the spell's other effects.
  defp gift_first(%{gift: true}, spell),
    do: %{spell | effects: [{:if, :gifted, [{:draw, 1, :each_opponent}], []} | spell.effects]}

  defp gift_first(%{gift: :treasure}, spell) do
    gift = {:create_tokens, 1, "Treasure", :each_opponent}
    %{spell | effects: [{:if, :gifted, [gift], []} | spell.effects]}
  end

  # Any other token.
  defp gift_first(%{gift: {:token, gift}}, spell),
    do: %{spell | effects: [{:if, :gifted, [gift], []} | spell.effects]}

  defp gift_first(_card, spell), do: spell

  defp modal_spell(choose, modes) do
    max =
      case choose do
        "Choose one —" -> 1
        "Choose one or both —" -> 2
        "Choose one or more —" -> :any
        "Choose two —" -> {:exactly, 2}
        _ -> modes_chosen(choose)
      end

    # 700.2d: a mode that may be chosen again is a mode for each time it may be, each with
    # its own targets.
    modes =
      case max do
        {:repeated, k} -> Enum.flat_map(modes, &List.duplicate(&1, k))
        {:up_to_repeated, k} -> Enum.flat_map(modes, &List.duplicate(&1, k))
        _ -> modes
      end

    {modes, targets, tokens} = modes(modes)

    max =
      case max do
        :any -> length(modes)
        {:if, condition, :any, n} -> {:if, condition, length(modes), n}
        {:up_to_repeated, k} -> k
        max -> max
      end

    {%{targets: targets, effects: Enum.flat_map(modes, & &1.effects), modes: modes, choose: max},
     tokens}
  end

  @teamwork_both "Choose one. If ~ was cast using teamwork, choose both instead."

  @paid_both "Choose one. If ~'s additional cost was paid, choose both instead."

  # "Choose three. You may choose the same mode more than once."; "Choose one. If you control
  # a Wizard as you cast this spell, you may choose two instead.", "... you may choose both
  # instead" (of two modes).
  defp modes_chosen(choose) do
    more = Regex.run(~r/^Choose one\. If (.+), choose one or more instead\.$/, choose)

    case {Regex.run(~r/^Choose (\w+)\. You may choose the same mode more than once\.$/, choose),
          Regex.run(
            ~r/^Choose one\. If (.+) as you cast ~, you may choose (?:two|both) instead\.$/,
            choose
          )} do
      {[_, n], _} ->
        {:repeated, number(n)}

      # (As many as it has: `modal_spell/2`.)
      _ when more != nil ->
        {:if, condition(Enum.at(more, 1)), :any, 1}

      {_, [_, condition]} ->
        {:if, condition(condition), 2, 1}

      # Up to so many, the same more than once: each mode as often as that.
      _ when choose == "Choose up to four. You may choose the same mode more than once." ->
        {:up_to_repeated, 4}

      # Any other additional cost that may be paid does as much (`Card.additional_kicks`).
      _ when choose in [@teamwork_both, @paid_both] ->
        {:if, :kicked, {:exactly, 2}, 1}

      _ ->
        throw({:unsupported, choose})
    end
  end

  # "Choose up to two. Return those cards from your graveyard to your hand.": each mode a target,
  # and what's done to it said once.
  defp spell(["Choose up to two. Return those cards from your graveyard to your hand." | modes]) do
    modes =
      for "• Target " <> card <- modes,
          do:
            "• Return target #{String.trim_trailing(card, ".")} from your graveyard to your hand."

    modal_spell("Choose one or both —", modes)
  end

  # 700.2: a modal spell, "Choose one —" then a line for each mode ("• ...").
  defp spell(["Choose " <> _ = choose, "• " <> _ = mode | modes]),
    do: modal_spell(choose, [mode | modes])

  # "Choose up to five {P} worth of modes. You may choose the same mode more than once.": "{P}{P} —
  # ...", what each is worth (`Card.mode_choices/1`), with as many copies as may be chosen.
  defp spell([
         "Choose up to five {P} worth of modes. You may choose the same mode more than once."
         | lines
       ]) do
    kinds =
      for {line, kind} <- Enum.with_index(lines) do
        [_, worth, text] = Regex.run(~r/^((?:\{P\})+) — (.+)$/, line)
        {kind, div(String.length(worth), 3), text}
      end

    copies = for {kind, worth, text} <- kinds, _ <- 1..div(5, worth), do: {kind, worth, text}
    {modes, targets, tokens} = modes(for {_, _, text} <- copies, do: "• " <> text)

    modes =
      for {mode, {kind, worth, _}} <- Enum.zip(modes, copies),
          do: Map.merge(mode, %{kind: kind, worth: worth})

    {%{
       targets: targets,
       effects: Enum.flat_map(modes, & &1.effects),
       modes: modes,
       choose: {:worth, 5}
     }, tokens}
  end

  # 702.172a: spree, a modal spell whose modes ("+ {3} — ...") each have an additional cost.
  defp spell(["Spree" | modes]) do
    {modes, {targets, tokens}} =
      Enum.map_reduce(modes, {[], %{}}, fn line, {targets, tokens} ->
        case Regex.run(~r/^\+ ((?:\{[^}]+\})+) — (.+)$/, line) do
          [_, cost, text] ->
            ctx = effect(text, targets)

            mode = %{
              targets: Enum.to_list(length(targets)..(length(ctx.targets) - 1)//1),
              effects: ctx.effects,
              cost: mana_cost(cost)
            }

            {mode, {ctx.targets, Map.merge(tokens, ctx.tokens)}}

          nil ->
            throw({:unsupported, line})
        end
      end)

    {%{
       targets: targets,
       effects: Enum.flat_map(modes, & &1.effects),
       modes: modes,
       choose: :spree
     }, tokens}
  end

  # 702.183a: tiered, "choose one additional cost": one mode, for its cost. A sentence before the
  # modes says what "the chosen base power and toughness" is said of, each mode giving one.
  defp spell(["Tiered" | lines]) do
    {said, modes} = Enum.split_while(lines, &(not String.starts_with?(&1, "• ")))

    modes =
      for mode <- modes do
        with [_, cost, text] <- Regex.run(~r/^• ((?:\{[^}]+\})+) — (.+)$/, mode) do
          text =
            case said do
              [] ->
                text

              [said] ->
                size = "base power and toughness #{String.trim_trailing(text, ".")}"
                String.replace(said, "the chosen base power and toughness", size)
            end

          "+ #{cost} — #{text}"
        else
          _ -> throw({:unsupported, mode})
        end
      end

    {spell, tokens} = spell(["Spree" | modes])
    {%{spell | choose: :tiered}, tokens}
  end

  defp spell(text) do
    ctx = text |> Enum.map_join(" ", &die_result/1) |> effect([], %{is_spell: true})
    only_x_targets(ctx)
    spell = %{targets: ctx.targets, effects: ctx.effects}

    # 702.33d: targets chosen instead of the printed ones if it's kicked.
    spell =
      case ctx do
        %{kicked_targets: targets} -> Map.put(spell, :kicked_targets, targets)
        _ -> spell
      end

    {spell, ctx.tokens}
  end

  # 706.3: a line of a results table, "1—9 | [effect]", "20 | [effect]": what's done if the
  # result is one of those.
  defp die_result(line) do
    case Regex.run(~r/^(\d+)(?:—(\d+))? \| (.+)$/, line) do
      [_, n, "", effect] -> "If the result is from #{n} to #{n}, #{lower_first(effect)}"
      [_, n, m, effect] -> "If the result is from #{n} to #{m}, #{lower_first(effect)}"
      nil -> line
    end
  end

  @doc """
  702.47b: a spell (`Doppelgang.Card` `spell`) with the text of a card spliced onto it: that
  card's effects after its own, their targets after its own targets.
  """
  def splice(%{targets: targets, effects: effects} = spell, text) do
    ctx = effect(text, targets)
    %{spell | targets: ctx.targets, effects: effects ++ ctx.effects}
  end

  # "Up to X targets, where X is ...": only a triggered ability works that out
  # (`Doppelgang.Triggers`).
  defp only_x_targets(ctx) do
    if Enum.any?(ctx.targets, &match?({:x_times, _, _}, &1)),
      do: throw({:unsupported, "up to X targets, where X is"})
  end

  # 700.2: the modes of a modal spell or ability, a line each ("• ..."). Each mode is read
  # on from the targets of those before it, so target indices are the spell's or ability's.
  defp modes(lines, overrides \\ %{}) do
    {modes, {targets, tokens}} =
      Enum.map_reduce(lines, {[], %{}}, fn
        "• " <> text, {targets, tokens} ->
          # A mode's name ("• Mary — Create a Treasure token.") has no rules meaning.
          text = String.replace(text, ~r/^[A-Z][A-Za-z' ]* — /, "")
          ctx = effect(text, targets, overrides)

          mode = %{
            targets: Enum.to_list(length(targets)..(length(ctx.targets) - 1)//1),
            effects: ctx.effects
          }

          {mode, {ctx.targets, Map.merge(tokens, ctx.tokens)}}

        line, _ ->
          throw({:unsupported, line})
      end)

    {modes, targets, tokens}
  end

  # 700.2, 603.3c: a modal triggered ability, "When ..., choose one —" with its modes on the
  # lines after it: one line, the modes after newlines, for `line/3`. 706.2: "choose one at
  # random[. If <condition>, you choose one instead.]".
  @modal_header ~r/(?:, |: |^(?:[IVX]+, )*[IVX]+ — )[Cc]hoose (?:up to one|one or both|one|two|one\. If [^,]+, choose one or more instead\.|up to X, where X is .+)(?: —|(?<=instead\.)| that hasn't been chosen(?: this turn\.| this turn —| —)| at random\.(?: If [^,]+, you choose one instead\.)?)$/
  defp modal_abilities([line | rest]) do
    # "Choose one that hasn't been chosen and you lose 2 life —": that with whichever it is.
    {line, rest} =
      case Regex.run(~r/^(.+ hasn't been chosen) and (you lose \d+ life) —$/, line) do
        [_, header, also] ->
          {modes, rest} = Enum.split_while(rest, &String.starts_with?(&1, "• "))
          {header <> " —", Enum.map(modes, &"#{&1} #{upper_first(also)}.") ++ rest}

        nil ->
          {line, rest}
      end

    if Regex.match?(@modal_header, line) do
      {modes, rest} = Enum.split_while(rest, &String.starts_with?(&1, "• "))
      [Enum.join([line | modes], "\n") | modal_abilities(rest)]
    else
      [line | modal_abilities(rest)]
    end
  end

  defp modal_abilities([]), do: []

  # 721.2a: the lines after a station symbol ("7+ | Flying") are abilities it has at that many
  # charge counters too, up to the next symbol.
  defp station_striations(lines) do
    {lines, _} =
      Enum.map_reduce(lines, "", fn line, at ->
        case Regex.run(~r/^\d+\+ \| /, line) do
          [at] -> {line, at}
          nil -> {at <> line, at}
        end
      end)

    lines
  end

  # 711.2: a leveler's striations, "LEVEL N1-N2" or "LEVEL N3+" with a power/toughness box
  # and abilities on the lines after it: one line each, its lines after newlines, for
  # `line/3`.
  defp level_striations(lines) do
    case Enum.split_while(lines, &(not String.starts_with?(&1, "LEVEL "))) do
      {lines, []} ->
        lines

      {lines, [striation | rest]} ->
        {own, rest} = Enum.split_while(rest, &(not String.starts_with?(&1, "LEVEL ")))
        lines ++ [Enum.join([striation | own], "\n") | level_striations(rest)]
    end
  end

  # 702.165a: backup N gives "the following abilities": the card's lines after it, read with it
  # as one line, and again as the card's own.
  defp backup(lines) do
    case Enum.split_while(lines, &(not String.starts_with?(&1, "Backup "))) do
      {lines, []} -> lines
      {lines, [backup | after_it]} -> lines ++ [Enum.join([backup | after_it], "\n") | after_it]
    end
  end

  # 716: a Class's levels, "{cost}: Level N" with the abilities of that level on the lines
  # after it: one line each, its lines after newlines, for `line/3`.
  @class_level ~r/^(?:\{[^}]+\})+: Level \d+$/
  defp class_levels(lines) do
    case Enum.split_while(lines, &(not Regex.match?(@class_level, &1))) do
      {lines, []} ->
        lines

      {lines, [level | rest]} ->
        {own, rest} = Enum.split_while(rest, &(not Regex.match?(@class_level, &1)))
        lines ++ [Enum.join([level | own], "\n") | class_levels(rest)]
    end
  end

  defp normalise(line, name) do
    line
    # 614.12: the creature chosen as it entered (`Object.chosen_permanent`), apart from one just
    # chosen by an effect.
    |> String.replace(~r/\b([Tt])he creature chosen for this\b/, "\\1he creature chosen for ~")
    |> String.replace(~r/\s*\([^)]*\)/, "")
    # No team play: "your team" is you.
    |> String.replace(~r/\b([Yy])our team may /, "\\1ou may ")
    |> String.replace(
      ~r/^(• )?(?!Boast |Exhaust |Power-up |∞ |Max speed |Companion |(?:[IVX]+, )*[IVX]+ — )[A-Z\d«…][\w',.!?∞… -]* — /u,
      "\\1"
    )
    # 207.2d: a flavor word after a Saga's chapter numbers ("I, II — Mesmerize — ...").
    |> String.replace(~r/^((?:[IVX]+, )*[IVX]+ — )[A-Z\d][\w',.! -]* — /, "\\1")
    |> name_in_quotes(name)
    |> String.replace(full_name(name), "~")
    |> String.replace(own_name(shortened_name(name)), "~")
    |> String.replace(
      ~r/\b[Tt]his (creature|artifact|enchantment|land|spell|card|token|permanent|Aura|Equipment|Vehicle|Spacecraft|Saga|Siege|Class|Room|planeswalker|battle|emblem)\b/,
      "~"
    )
    |> own_type(name)
    |> own_pronouns()
    |> String.replace(
      "one or more of your opponents are attacked",
      "one or more creatures attack one of your opponents"
    )
    |> String.replace(
      ~r/\byou attack a player with one or more creatures (with [^,]+),/,
      "one or more creatures you control \\1 attack a player,"
    )
    |> String.replace(~r/\bif you cast them and\b/, "if you cast it and")
    |> String.replace(~r/^All creatures have /, "Creatures have ")
    |> String.replace(
      ~r/ unless its power is (\d+) or greater\.$/,
      " unless ~'s power is \\1 or greater."
    )
    # "~ and ~ deal", a card named for two.
    |> String.replace(~r/(?<!have |has )~ deal (?=\d)/, "~ deals ")
    # "If it has ten or more point counters on it, remove them all": the counters just named.
    |> String.replace(
      ~r/\b(\S+) counters on (it|~), remove them(?: all)?\b/,
      "\\1 counters on \\2, remove all \\1 counters from ~"
    )
    |> String.trim()
  end

  # 201.4b: "Loran" for Loran of the Third Path, of a legendary card only: the "Knight" in
  # Knight of the Reliquary's text is a type.
  # "Kaito" for Kaito Shizuki, too, unless that's a creature type.
  defp first_name(line, %{supertypes: supertypes}, name) do
    with true <- :legendary in supertypes,
         [_, first] <-
           Regex.run(~r/^(\p{Lu}[\w'-]+(?: \p{Lu}[\w']+)*) (?:of|the) [^,]+$/u, name) ||
             Regex.run(~r/^(\p{Lu}[\w']+) \p{Lu}[\w']+$/u, name),
         last = name |> String.split(" ") |> List.last() |> Regex.escape(),
         subtype = @subtypes[String.downcase(first)],
         false <-
           String.starts_with?(first, "The") or (subtype != nil and Words.creature_type?(subtype)) do
      String.replace(
        line,
        ~r/(?<!\bnamed )(?<![\w-])#{Regex.escape(first)}(?! of\b| the\b| #{last}\b|[\w-])/u,
        name
      )
    else
      _ -> line
    end
  end

  # A card named for a creature type ("Lizard, Connors's Curse") says it of what something becomes:
  # "becomes a green Lizard creature".
  defp own_type(line, name) when is_binary(name) and name != "\u0000" do
    case shortened_name(name) do
      short when is_binary(short) ->
        if @subtypes[String.downcase(short)],
          do: String.replace(line, ~r/\b(becomes an? \w+) ~ creature\b/, "\\1 #{short} creature"),
          else: line

      _ ->
        line
    end
  end

  defp own_type(line, _name), do: line

  # "He", "him", "his", "she" and "her" are only used of the card itself (players are "they",
  # other objects "it"): "he's a 3/4 Ninja creature" as "~ is a 3/4 Ninja creature". After
  # it's exiled the same line would say "return it", "under its owner's control".
  defp own_pronouns(line) do
    # A copy's exceptions are read with "it" ("except its name is ~, it's legendary").
    [line | except] = String.split(line, ", except ", parts: 2)

    line =
      line
      |> String.replace(~r/\breturn (?:him|her) to\b/, "return it to")
      |> String.replace(~r/\bunder (?:his|her) owner's\b/, "under its owner's")
      |> pronouns("~ is", "~", "~'s")

    Enum.join([line | Enum.map(except, &pronouns(&1, "it's", "it", "its"))], ", except ")
  end

  defp pronouns(text, is, self, own) do
    text
    |> String.replace(~r/(?<=\. |^)(?:He|She)(?= )/, upper_first(self))
    |> String.replace(~r/\b(?:he|she)'s\b/, is)
    |> String.replace(~r/\b(?:he|she|him)\b/, self)
    |> String.replace(
      ~r/\b(?:his|her(?= (?:loyalty|name|power|toughness|controller|owner|other)))\b/,
      own
    )
    |> String.replace(~r/\bher\b/, self)
  end

  # A static ability that gives others an ability ("Equipped creature has "{1}, {T}, Tap
  # Fishing Pole: ..."", 604.2): the card's name inside the quotes is the permanent that
  # grants it, `¤` (the ability's own permanent is "this creature", `~`). A quoted ability
  # an effect gives ("gains "Whenever Kellan deals damage ..."") keeps `~`.
  defp name_in_quotes(line, name) do
    if line =~ ~r/\b(?:has|have) "/ do
      Regex.replace(~r/"[^"]*"/, line, fn quoted ->
        quoted
        |> String.replace(name, "¤")
        |> String.replace(shortened_name(name), "¤")
      end)
    else
      line
    end
  end

  # Not the start of a longer word ("Ginger" in "Gingerbrute").
  # (A quoted ability has no card's name: `\0`.)
  defp own_name(name) when is_struct(name, Regex) or name == "\u0000", do: name
  defp own_name(name), do: Regex.compile!(not_named(name) <> "(?![a-z])", "u")

  defp full_name("\u0000"), do: "\u0000"
  defp full_name(name), do: Regex.compile!(not_named(name), "u")

  # (`name`, but not where it begins the name of something else, "named Koma's Coil".)
  defp not_named(name) do
    name = Regex.escape(name)
    # ("Empower Jace", "behold a Jace" say a subtype, whatever the card's called.)
    "(?!(?<=\\bnamed |\\b[Cc]reate )#{name}'s)(?<!\\b[Ee]mpower |\\b[Bb]ehold a )#{name}"
  end

  # 201.4b: a legendary card may use a shortened version of its name: the part before a
  # comma ("Oroku Saki"), or that part's first and last words with any of the words between
  # them ("Dr. McCoy" for Dr. Leonard "Bones" McCoy).
  defp shortened_name(name) do
    short = name |> String.split(", ") |> hd()

    case String.split(short, " ") do
      [first | [_, _ | _] = rest] ->
        {middle, [last]} = Enum.split(rest, -1)
        middle = Enum.map_join(middle, &"(?: #{Regex.escape(&1)})?")
        Regex.compile!("(?<!\\w)#{Regex.escape(first)}#{middle} #{Regex.escape(last)}(?!\\w)")

      _ ->
        short
    end
  end

  ## Mana costs and type lines

  defp mana_cost(cost) do
    for [_, symbol] <- Regex.scan(~r/\{([^}]+)\}/, cost) do
      case {Integer.parse(symbol), String.split(symbol, "/")} do
        {{n, ""}, _} ->
          n

        # 107.3: X, chosen as the spell is cast or the ability activated.
        {_, ["X"]} ->
          :X

        # 107.4f: a Phyrexian mana symbol.
        {_, [c, "P"]} when is_map_key(@mana, c) ->
          {:phyrexian, @mana[c]}

        # 107.4f: a hybrid Phyrexian one, paid with either colour or 2 life.
        {_, [a, b, "P"]} when is_map_key(@mana, a) and is_map_key(@mana, b) ->
          {:phyrexian, {:hybrid, @mana[a], @mana[b]}}

        # 107.4e: a hybrid symbol, paid with either colour.
        {_, [a, b]} when is_map_key(@mana, a) and is_map_key(@mana, b) ->
          {:hybrid, @mana[a], @mana[b]}

        # 107.4e: a monocolored hybrid symbol, {2/G}: paid with {G} or with {2}.
        {_, [n, c]} when n in ["2"] and is_map_key(@mana, c) ->
          {:hybrid, String.to_integer(n), @mana[c]}

        _ ->
          known(@mana, symbol, "mana symbol")
      end
    end
  end

  defp type_line(line) do
    [_, types, power, toughness | _] =
      Regex.run(~r/^(.+?)(?: (-?\d+|\*)\/(\d+|\*|\d+\+\*))?$/, line) ++ ["", ""]

    {main, sub} =
      case String.split(types, " — ") do
        [main, sub] -> {main, sub}
        [main] -> {main, ""}
      end

    # 209.1: a planeswalker's printed loyalty, after its subtypes as a creature's power and
    # toughness are ("Legendary Planeswalker — Vraska 4"); a token's may have none.
    # 310.4: a battle's printed defense ("Battle — Siege 4") likewise.
    {sub, loyalty} =
      cond do
        String.contains?(main, "Planeswalker") && Regex.run(~r/^(.*?) ?(\d+)$/, sub) ->
          [_, sub, n] = Regex.run(~r/^(.*?) ?(\d+)$/, sub)
          {sub, %{loyalty: String.to_integer(n)}}

        String.contains?(main, "Battle") && Regex.run(~r/^(.*?) ?(\d+)$/, sub) ->
          [_, sub, n] = Regex.run(~r/^(.*?) ?(\d+)$/, sub)
          {sub, %{defense: String.to_integer(n)}}

        true ->
          {sub, %{}}
      end

    {supertypes, types} = main |> words() |> Enum.split_with(&Map.has_key?(@supertypes, &1))

    # 208.2a: a "*" is a characteristic-defining ability's number (0 until one sets it, and
    # an error if no line of the card does, see `parse_face/1`).
    # "1+*" is 1 until then.
    star? = &String.ends_with?(&1, "*")
    stars = for {n, which} <- [{power, :power}, {toughness, :toughness}], star?.(n), do: which
    int = fn n -> if n == "*", do: 0, else: n |> Integer.parse() |> elem(0) end

    pt =
      cond do
        power == "" -> %{}
        stars == [] -> %{power: int.(power), toughness: int.(toughness)}
        true -> %{power: int.(power), toughness: int.(toughness), stars: stars}
      end

    pt
    |> Map.merge(loyalty)
    |> Map.merge(%{
      supertypes: Enum.map(supertypes, &known(@supertypes, &1, "supertype")),
      types: Enum.map(types, &known(@types, &1, "card type")),
      subtypes: subtypes(sub)
    })
  end

  defp roman(numeral),
    do:
      known(
        %{"I" => 1, "II" => 2, "III" => 3, "IV" => 4, "V" => 5, "VI" => 6},
        numeral,
        "chapter"
      )

  defp words(text), do: text |> String.downcase() |> String.split(" ", trim: true)

  defp subtypes(text), do: text |> words() |> Enum.map(&known(@subtypes, &1, "subtype"))

  defp known(map, word, what) do
    case map do
      %{^word => atom} -> atom
      _ -> throw({:unsupported, "#{what} #{word}"})
    end
  end

  # 305.6: a basic land type gives its land "{T}: Add [mana]".
  # 702.21a: "Ward—Discard a card or pay {2}", "Ward—Get five poison counters".
  defp other_ward("Discard a card at random"), do: {:random, 1}

  defp other_ward(text) do
    case {Regex.run(~r/^Discard a card or pay ((?:\{[^}]+\})+)$/, text),
          Regex.run(~r/^Get #{@number} poison counters$/, text)} do
      {[_, mana], _} -> [:one_of, {:discard_one, :any}, {:pay_mana, mana_cost(mana)}]
      {_, [_, n]} -> {:poison, number(n)}
      _ -> nil
    end
  end

  @land_mana %{plains: :W, island: :U, swamp: :B, mountain: :R, forest: :G}
  @land_mana_names Map.new(@land_mana, fn {type, _} -> {Atom.to_string(type), type} end)

  defp intrinsic(card) do
    for type <- card.subtypes, colour = @land_mana[type], do: mana_ability([:tap], colour)
  end

  defp mana_ability(cost, colour), do: %{kind: :mana, cost: cost, add: %{colour => 1}}

  # In the ability quoted of a token or an emblem, "~" is that token or emblem.
  defp their_own(line) do
    Regex.replace(~r/\b(token|emblem)s?(?: \w+)* with "[^"]*"/, line, fn quoted, what ->
      quoted
      |> String.replace("\"~", "\"This #{what}")
      |> String.replace("~", "this #{what}")
    end)
  end

  # The abilities a line gave the card, each with that line as its `:text` (the card's name
  # for "~"), so a player choosing one can read which it is.
  defp with_text(card, before, line, name) do
    text = line |> their_own() |> String.replace("~", name) |> String.replace("\n", " ")

    Enum.reduce([:abilities, :hand_abilities], card, fn key, card ->
      known = length(Map.get(before, key, []))

      case Map.get(card, key) do
        nil ->
          card

        list ->
          {old, new} = Enum.split(list, known)
          Map.put(card, key, old ++ Enum.map(new, &Map.put_new(&1, :text, text)))
      end
    end)
  end

  ## Lines

  defp line(line, spell?, {card, spell_text, tokens} = acc) do
    cond do
      # 603.7: a delayed triggered ability the spell makes.
      spell? and String.starts_with?(line, "At the beginning of each combat this turn, ") ->
        {card, spell_text ++ [line], tokens}

      # 100.2a: a deck-construction limit says nothing about play.
      Regex.match?(~r/^A deck can have (?:any number of|up to \w+) cards named ~\.$/, line) ->
        acc

      said = statement(line, card) ->
        {said, spell_text, tokens}

      # 702.189a: firebending N, "whenever this creature attacks, add N {R}. Until end of combat,
      # you don't lose this mana as steps and phases end", perhaps among other keywords.
      (match = Regex.run(~r/^((?:[^,.]+, )*)[Ff]irebending (\d+)((?:, [^,.]+)*)$/, line)) &&
          Enum.all?(firebender(match), &keywords/1) ->
        firebend = line("Whenever ~ attacks, firebend #{Enum.at(match, 2)}.", spell?, acc)
        Enum.reduce(firebender(match), firebend, &line(&1, spell?, &2))

      # 602.5: "Activated abilities of artifacts, creatures, and planeswalkers can't be activated.":
      # mana abilities too.
      match = Regex.run(~r/^Activated abilities of ([a-z, ]+) can't be activated\.$/, line) ->
        {:permanent, _} = what = subjects(upper_first(Enum.at(match, 1)), line)

        static = %{
          affects: {:matching, what},
          condition: nil,
          power: 0,
          toughness: 0,
          keywords: [:cant_activate]
        }

        {add(card, :statics, [static]), spell_text, tokens}

      # 613.4b, 613.1d: "Creatures you control have base power and toughness 6/6 and are Oozes in
      # addition to their other types.": the two of them.
      match =
          Regex.run(
            ~r/^(.+ you control) have (base power and toughness \d+\/\d+) and (are .+ in addition to their other types)\.$/,
            line
          ) ->
        [_, what, base, are] = match
        line("#{what} have #{base}.", spell?, line("#{what} #{are}.", spell?, acc))

      # 508.5: "Each creature that's attacking one of your opponents has trample."
      match =
          Regex.run(
            ~r/^Each creature that's attacking one of your opponents has ([a-z ,]+)\.$/,
            line
          ) ->
        static = %{
          affects: {:matching, {:creature, [:attacks_opponent]}},
          condition: nil,
          power: 0,
          toughness: 0,
          keywords: has_keywords([Enum.at(match, 1)])
        }

        {add(card, :statics, [static]), spell_text, tokens}

      # 205.1b: "Vehicle creatures you control are the chosen creature type in addition to their other
      # types."
      match =
          Regex.run(
            ~r/^(.+ you control) are the chosen creature type in addition to their other types\.$/,
            line
          ) ->
        {:creature, filters} = subjects(Enum.at(match, 1), line)

        static = %{
          affects: {:your_creatures, List.delete(filters, {:controller, :you})},
          condition: nil,
          power: 0,
          toughness: 0,
          keywords: [],
          creature_type: :chosen
        }

        {add(card, :statics, [static]), spell_text, tokens}

      # 604.1: "Artifacts you control are Foods in addition to their other types and have "..."":
      # an ability for each.
      match =
          Regex.run(
            ~r/^([^".]+?) are ([^".]+ in addition to their other types) and have (".+")$/,
            line
          ) ->
        [_, what, are, have] = match
        line("#{what} have #{have}", spell?, line("#{what} are #{are}.", spell?, acc))

      match = Regex.run(~r/^Firebending X, where X is (.+)\.$/, line) ->
        line("Whenever ~ attacks, firebend X, where X is #{Enum.at(match, 1)}.", spell?, acc)

      # Keywords ending with ward ("Flying, vigilance, ward {1}"): the keywords, then ward.
      (match = Regex.run(~r/^(.+), ward ((?:\{[^}]+\})+)$/, line)) && keywords(Enum.at(match, 1)) ->
        [_, keywords, cost] = match
        line("Ward " <> cost, spell?, line(keywords, spell?, acc))

      # 702.86a: annihilator last in a line of keywords ("Flying, annihilator 6").
      (match = Regex.run(~r/^(.+), (annihilator \d+)$/, line)) && keywords(Enum.at(match, 1)) ->
        [_, keywords, annihilator] = match
        line(upper_first(annihilator), spell?, line(keywords, spell?, acc))

      # "Trample, ward {2}, prowess, prowess": each on its own.
      (match = Regex.run(~r/^((?:[^,]+, )*)(ward (?:\{[^}]+\})+), (.+)$/i, line)) &&
        keywords(String.replace(Enum.at(match, 1), ~r/, $/, "")) && keywords(Enum.at(match, 3)) ->
        [_, before, ward, rest] = match
        acc = line(String.replace(before, ~r/, $/, ""), spell?, acc)
        line(rest, spell?, line(upper_first(ward), spell?, acc))

      keywords = keywords(line) ->
        {battle_cry, keywords} = Enum.split_with(keywords, &(&1 == :battle_cry))
        {devoid, keywords} = Enum.split_with(keywords, &(&1 == :devoid))
        card = Map.update(card, :keywords, keywords, &(&1 ++ keywords))
        # 702.114a: devoid makes the card colourless.
        card = if devoid == [], do: card, else: Map.put(card, :colours, [])
        # 702.91a: "whenever this creature attacks, each other attacking creature gets +1/+0".
        battle_cry =
          for _ <- battle_cry,
              do: trigger(on("~ attacks"), [], [{:pump_attackers, 1, 0, :others}])

        # 702.108a: prowess keeps the keyword, so agents can see it.
        prowess = for :prowess <- keywords, do: prowess()

        # 702.83a: exalted, "whenever a creature you control attacks alone, that creature gets
        # +1/+1 until end of turn".
        exalted =
          for :exalted <- keywords,
              do:
                trigger(on("a creature you control attacks alone"), [], [{:pump, 1, 1, :subject}])

        # 702.101a: "whenever you cast a spell, you may pay {W/B}. If you do, each opponent
        # loses 1 life and you gain that much life."
        extort =
          for :extort <- keywords,
              do:
                trigger(on("you cast a spell"), [], [
                  {:may, :you, [{:pay_mana, [{:hybrid, :W, :B}]}],
                   [{:lose_life, 1, :each_opponent}, {:gain_life, 1, :you}], []}
                ])

        # 702.92a: "when this Equipment enters, create a 0/0 black Phyrexian Germ creature
        # token, then attach this Equipment to it".
        {living_weapon, card} =
          case Enum.split_with(card.keywords, &(&1 == :living_weapon)) do
            {[], _} ->
              {[], card}

            {_, keywords} ->
              {[
                 trigger(on("~ enters"), [], [
                   {:create_tokens, 1, "Phyrexian Germ"},
                   {:attach_to_token}
                 ])
               ], %{card | keywords: keywords}}
          end

        tokens =
          if living_weapon == [], do: tokens, else: Map.put(tokens, "Phyrexian Germ", germ())

        # 702.163a: "when this Equipment enters, create a 2/2 red Rebel creature token, then
        # attach this Equipment to it".
        {for_mirrodin, card} =
          case Enum.split_with(card.keywords, &(&1 == :for_mirrodin)) do
            {[], _} ->
              {nil, card}

            {_, keywords} ->
              {effect("create a 2/2 red Rebel creature token, then attach ~ to it"),
               %{card | keywords: keywords}}
          end

        {for_mirrodin, tokens} =
          case for_mirrodin do
            nil -> {[], tokens}
            ctx -> {[trigger(on("~ enters"), [], ctx.effects)], Map.merge(tokens, ctx.tokens)}
          end

        # 702.110a: exploit, "when this creature enters, you may sacrifice a creature".
        {exploit, card} =
          case Enum.split_with(card.keywords, &(&1 == :exploit)) do
            {[], _} ->
              {[], card}

            {_, keywords} ->
              {[trigger(on("~ enters"), [], [{:exploit}])], %{card | keywords: keywords}}
          end

        {add(
           card,
           :triggers,
           battle_cry ++
             prowess ++ exalted ++ extort ++ living_weapon ++ for_mirrodin ++ exploit
         ), spell_text, tokens}

      # Job select: "when this Equipment enters, create a 1/1 colorless Hero creature token,
      # then attach this to it".
      line == "Job select" ->
        made = effect("create a 1/1 colorless Hero creature token, then attach ~ to it")

        {add(card, :triggers, [trigger(on("~ enters"), [], made.effects)]), spell_text,
         Map.merge(tokens, made.tokens)}

      # 701.43d, 508.1g: "You may exert ~ as it attacks. When you do, ...": an optional cost to
      # attack with it (`Doppelgang.Combat`), and what's triggered by paying it.
      match = Regex.run(~r/^You may exert ~ as it attacks\. When you do, (.+)$/, line) ->
        ctx = effect(Enum.at(match, 1))
        trigger = trigger({:exerted, :self, %{}}, ctx.targets, ctx.effects)

        {card |> Map.put(:may_exert, true) |> add(:triggers, [trigger]), spell_text,
         Map.merge(tokens, ctx.tokens)}

      # 508.1c: a restriction on attacks on a planeswalker (`Doppelgang.Combat`).
      match = Regex.run(~r/^No more than (\w+) creatures? can attack ~ each combat\.$/, line) ->
        {add(card, :keywords, [{:max_attackers, number(Enum.at(match, 1))}]), spell_text, tokens}

      # 702.145: daybound and nightbound (`Doppelgang.DayNight`).
      line in ["Daybound", "Nightbound"] ->
        keyword = if line == "Daybound", do: :daybound, else: :nightbound
        {add(card, :keywords, [keyword]), spell_text, tokens}

      # 702.95a: soulbond: "when this creature enters, you may pair it with another unpaired
      # creature you control", "whenever another unpaired creature you control enters, you may
      # pair this creature with it".
      line == "Soulbond" ->
        unpaired = {:creature, [:another, {:controller, :you}, :unpaired]}
        choose = [{:each_chosen, {1, 1}, unpaired, [{:pair, :each}]}]
        condition = {:source_is, :unpaired}

        triggers = [
          Map.put(
            trigger(on("~ enters"), [], [{:may, :you, choose, [], []}]),
            :condition,
            condition
          ),
          Map.put(
            trigger({:enters, unpaired, %{}}, [], [{:may, :you, [{:pair, :subject}], [], []}]),
            :condition,
            condition
          )
        ]

        {add(card, :triggers, triggers), spell_text, tokens}

      # "As long as ~ is paired with another creature, each of those creatures has ...".
      match =
          Regex.run(
            ~r/^As long as ~ is paired with another creature, each of those creatures (.+)$/,
            line
          ) ->
        gives = static(Enum.at(match, 1))
        static = Map.merge(gives, %{affects: :pair, condition: {:source_is, :paired}})
        {add(card, :statics, [static]), spell_text, tokens}

      # 702.37a: morph, "you may cast this card face down as a 2/2 creature for {3}. Turn it face up
      # any time for its morph cost."
      match = Regex.run(~r/^Morph ((?:\{[^}]+\})+)$/, line) ->
        alternative = %{kind: :morph, cost: [{:mana, [3]}], condition: nil}
        ctx = face_down(%{tokens: tokens})

        {card
         |> add(:alternative_costs, [alternative])
         |> Map.put(:morph, mana_cost(Enum.at(match, 1))), spell_text, ctx.tokens}

      # 709.5h: "When you unlock this door, ...": this half's.
      match = Regex.run(~r/^When you unlock this door, (.+)$/, line) ->
        ctx = effect(Enum.at(match, 1))
        trigger = trigger({:unlocks_door, :self, %{door: card.name}}, ctx.targets, ctx.effects)
        {add(card, :triggers, [trigger]), spell_text, Map.merge(tokens, ctx.tokens)}

      # 702.116a: myriad, "whenever this creature attacks, for each opponent other than defending
      # player, ...": with two players there's no other. 702.124: "Choose a Background" is about
      # choosing a commander.
      line in ["Myriad", "Choose a Background"] ->
        {card, spell_text, tokens}

      # 702.141a: encore, "[cost], Exile this card from your graveyard: For each opponent, create
      # a token that's a copy of this card that attacks that opponent this turn if able. The
      # tokens gain haste. Sacrifice them at the beginning of the next end step. Activate only as
      # a sorcery." With two players, one token, which attacks if able.
      match = Regex.run(~r/^Encore ((?:\{[^}]+\})+)$/, line) ->
        ability = %{
          kind: :activated,
          cost: [{:mana, mana_cost(Enum.at(match, 1))}, :exile_from_graveyard],
          targets: [],
          effects: [
            {:create_copies, 1, :this_card, [], nil},
            {:become, %{keywords: [:haste], until: :indefinite}, :token},
            {:grant, [:attacks_each_combat], :token},
            {:delayed,
             %{
               once: true,
               when: {:beginning, :end, %{}},
               until: :triggered,
               targets: [],
               effects: [{:sacrifice, :source}]
             }, :token}
          ],
          sorcery: true
        }

        {add(card, :graveyard_abilities, [ability]), spell_text, tokens}

      # 702.63a: vanishing N, "this permanent enters with N time counters on it", "at the
      # beginning of your upkeep, if this permanent has a time counter on it, remove a time counter
      # from it" and "when the last time counter is removed from this permanent, sacrifice it".
      match = Regex.run(~r/^Vanishing (\d+)$/, line) ->
        {card
         |> Map.update(:enters_with, %{time: 0}, & &1)
         |> put_in([:enters_with, :time], String.to_integer(Enum.at(match, 1)))
         |> add(:triggers, vanishing()), spell_text, tokens}

      # 702.6a: "Equip—Pay 3 life[. Activate only once each turn].": an equip cost besides mana.
      match = Regex.run(~r/^Equip—([^.{]+)\.(?: (Activate only .+))?$/, line) ->
        [_, cost | limits] = match

        attach = "Attach ~ to target creature you control. Activate only as a sorcery."
        {abilities, _tokens} = activated(cost(cost), attach)
        {_, limits} = activation_limits("Equip. " <> Enum.join(limits))

        abilities = for a <- abilities, do: a |> Map.merge(limits) |> Map.put(:equip, true)
        {add(card, :abilities, abilities), spell_text, tokens}

      # 702.165a: backup N, "when this creature enters, put N +1/+1 counters on target
      # creature. If that's another creature, it gains the following abilities until end of
      # turn."
      match = Regex.run(~r/^Backup (\d+)((?:\n.+)*)$/, line) ->
        [_, n, abilities] = match

        {gained, [], gained_tokens} =
          abilities
          |> String.split("\n", trim: true)
          |> Enum.reduce({%{}, [], %{}}, &line(&1, false, &2))

        if Map.keys(gained) -- [:keywords, :abilities, :triggers] != [],
          do: throw({:unsupported, line})

        {keywords, abilities} =
          gained
          |> with_text(%{}, abilities, "~")
          |> Map.reject(&(elem(&1, 1) == []))
          |> Map.pop(:keywords, [])

        gains =
          if(keywords == [], do: [], else: [{:grant, keywords, 0}]) ++
            if abilities == %{}, do: [], else: [{:grant_abilities, abilities, 0}]

        effects = [
          {:put_counters, :p1p1, String.to_integer(n), 0},
          {:if, {:target_fits, :now, 0, :another}, gains, []}
        ]

        {add(card, :triggers, [trigger(on("~ enters"), [:creature], effects)]), spell_text,
         Map.merge(tokens, gained_tokens)}

      # 702.149a: training, "whenever this creature attacks with another creature with
      # greater power, put a +1/+1 counter on this creature" (`{:train}`, which 702.149d's
      # "whenever this creature trains" triggers on).
      line == "Training" ->
        training =
          trigger(on("~ attacks with another creature with greater power"), [], [{:train}])

        {add(card, :triggers, [training]), spell_text, tokens}

      # 702.134a: mentor, "whenever this creature attacks, put a +1/+1 counter on target
      # attacking creature with lesser power".
      line == "Mentor" ->
        ctx = effect("put a +1/+1 counter on target attacking creature with lesser power")

        {add(card, :triggers, [trigger(on("~ attacks"), ctx.targets, ctx.effects)]), spell_text,
         tokens}

      # 702.124a: partner works only in choosing commanders, and there are none here.
      line in ["Partner", "Choose a Background"] ->
        {card, spell_text, tokens}

      # 702.139a: a companion's condition on its player's starting deck.
      match = Regex.run(~r/^Companion — (.+)$/, line) ->
        case Companion.read(Enum.at(match, 1)) do
          {:ok, condition} -> {Map.put(card, :companion, condition), spell_text, tokens}
          :error -> throw({:unsupported, line})
        end

      # 903.3: "~ can be your commander" matters only when choosing a commander.
      line == "~ can be your commander." ->
        {card, spell_text, tokens}

      # 702.85a: cascade, "when you cast this spell, exile cards from the top of your library
      # until you exile a nonland card whose mana value is less than this spell's ..."
      line == "Cascade" ->
        {add(card, :triggers, [trigger(on("you cast ~"), [], [{:cascade}])]), spell_text, tokens}

      # 702.60a: ripple N, "when you cast this spell, you may reveal the top N cards of your
      # library. You may cast spells with the same name as this spell from among them without
      # paying their mana costs. Put the rest on the bottom in a random order."
      match = Regex.run(~r/^Ripple (\d+)$/, line) ->
        ripple = {:may, :you, [{:ripple, String.to_integer(Enum.at(match, 1))}], [], []}
        {add(card, :triggers, [trigger(on("you cast ~"), [], [ripple])]), spell_text, tokens}

      # 702.87a: level up, "[cost]: put a level counter on this permanent. Activate only as
      # a sorcery."
      match = Regex.run(~r/^Level up ((?:\{[^}]+\})+)$/, line) ->
        level_up = %{
          kind: :activated,
          cost: [{:mana, mana_cost(Enum.at(match, 1))}],
          targets: [],
          effects: [{:put_counters, :level, 1, :source}],
          sorcery: true
        }

        {add(card, :abilities, [level_up]), spell_text, tokens}

      # 716.2a: a Class's level N, gained as a sorcery for its cost when the Class is at level N-1,
      # and the abilities it adds (as well as its others) while it's at level N or higher.
      match = Regex.run(~r/^((?:\{[^}]+\})+): Level (\d+)((?:\n.+)*)$/, line) ->
        [_, cost, level, abilities] = match
        level = String.to_integer(level)

        level_up = %{
          kind: :activated,
          cost: [{:mana, mana_cost(cost)}],
          targets: [],
          effects: [{:set_class_level, level, :source}],
          sorcery: true,
          condition: {:class_level_between, level - 1, level - 1}
        }

        {gained, gained_tokens} =
          class_abilities(abilities, {:class_level_between, level, :infinity})

        card =
          Enum.reduce(gained, add(card, :abilities, [level_up]), fn {key, items}, card ->
            add(card, key, items)
          end)

        {card, spell_text, Map.merge(tokens, gained_tokens)}

      # 711.2a, 711.6: a striation: with N1 to N2 level counters (or N3 or more), it has that
      # base power and toughness and those abilities (as well as its others).
      match = Regex.run(~r/^LEVEL (\d+)(?:-(\d+)|\+)\n(\d+)\/(\d+)((?:\n.+)*)$/, line) ->
        [_, from, to, power, toughness, abilities] = match
        to = if to == "", do: :infinity, else: String.to_integer(to)
        condition = {:counters_between, :level, String.to_integer(from), to}
        # What it has at that level, and what it says of others then ("Elves you control
        # have ...").
        {[static | others], gained_tokens} = conditional_abilities(abilities, condition)
        static = Map.put(static, :base, {String.to_integer(power), String.to_integer(toughness)})
        {add(card, :statics, [static | others]), spell_text, Map.merge(tokens, gained_tokens)}

      # 702.179d: "Max speed — [ability]": it has the ability as long as its controller's
      # speed is 4.
      match = Regex.run(~r/^Max speed — (.+)$/, line) ->
        text = upper_first(Enum.at(match, 1))
        {gained, [], more} = line(text, false, {%{}, [], %{}})
        fields = [:replacements, :spell_costs, :graveyard_abilities, :from_graveyard_with]

        case {Map.keys(gained) -- fields, gained} do
          # What it says of the game, or of itself in a graveyard, while its owner's speed is 4.
          {[], %{graveyard_abilities: abilities}} ->
            abilities = for a <- abilities, do: Map.put(a, :condition, :max_speed)
            {add(card, :graveyard_abilities, abilities), spell_text, Map.merge(tokens, more)}

          {[], %{from_graveyard_with: _}} ->
            card = card |> Map.merge(gained) |> Map.put(:from_graveyard_if, :max_speed)
            {card, spell_text, tokens}

          {[], _} ->
            while = Map.new(gained, fn {field, _} -> {field, :max_speed} end)
            card = card |> Map.merge(gained) |> Map.update(:while, while, &Map.merge(&1, while))
            {card, spell_text, Map.merge(tokens, more)}

          _ ->
            {statics, gained_tokens} = conditional_abilities(text, :max_speed)

            nothing = %{
              affects: :self,
              condition: :max_speed,
              power: 0,
              toughness: 0,
              keywords: []
            }

            statics = Enum.reject(statics, &(&1 == nothing))
            {add(card, :statics, statics), spell_text, Map.merge(tokens, gained_tokens)}
        end

      # 702.179a: "Start your engines!" (`Doppelgang.Turn` gives its controller a speed).
      line == "Start your engines!" ->
        {add(card, :keywords, [:start_your_engines]), spell_text, tokens}

      # Increment: "whenever you cast a spell, if the amount of mana you spent is greater
      # than this creature's power or toughness, put a +1/+1 counter on this creature".
      line == "Increment" ->
        increment =
          on("you cast a spell")
          |> trigger([], [{:put_counters, :p1p1, 1, :source}])
          |> Map.put(:condition, {:spent_more_than, :power_or_toughness})

        {add(card, :triggers, [increment]), spell_text, tokens}

      # 702.135a: afterlife N, "when this permanent is put into a graveyard from the
      # battlefield, create N 1/1 white and black Spirit creature tokens with flying".
      match = Regex.run(~r/^Afterlife (\d+)$/, line) ->
        {trigger, afterlife_tokens} = afterlife(String.to_integer(Enum.at(match, 1)))
        {add(card, :triggers, [trigger]), spell_text, Map.merge(tokens, afterlife_tokens)}

      # 702.75a: hideaway N, "when this permanent enters, look at the top N cards of your
      # library. Exile one of them face down and put the rest on the bottom of your library
      # in a random order" (what's exiled is linked to it, 607.2a).
      match = Regex.run(~r/^Hideaway (\d+)$/, line) ->
        n = String.to_integer(Enum.at(match, 1))
        dig = [{:exiling_face_down, :you}, {:dig, n, nil, {1, 1}, :exile, :bottom_random, :you}]
        {add(card, :triggers, [trigger(on("~ enters"), [], dig)]), spell_text, tokens}

      # 702.62a: suspend N—[cost].
      match = Regex.run(~r/^Suspend (\d+)—((?:\{[^}]+\})+)$/, line) ->
        [_, n, cost] = match
        {Map.put(card, :suspend, {String.to_integer(n), mana_cost(cost)}), spell_text, tokens}

      # 702.33a: kicker, an optional additional cost ("Kicker {X}. X can't be 0.").
      match = Regex.run(~r/^Kicker ((?:\{[^}]+\})+)(\. X can't be 0\.)?$/, line) ->
        [_, cost | x] = match
        card = Map.put(card, :kicker, mana_cost(cost))
        {if(x == [], do: card, else: Map.put(card, :x_min, 1)), spell_text, tokens}

      # 702.33c: multikicker, a kicker cost paid any number of times.
      match = Regex.run(~r/^Multikicker ((?:\{[^}]+\})+)$/, line) ->
        {Map.put(card, :multikicker, mana_cost(Enum.at(match, 1))), spell_text, tokens}

      # 702.123a: fabricate N, "when this permanent enters, you may put N +1/+1 counters on
      # it. If you don't, create N 1/1 colorless Servo artifact creature tokens."
      match = Regex.run(~r/^Fabricate (\d+)$/, line) ->
        n = Enum.at(match, 1)

        ctx =
          effect(
            "you may put #{if n == "1", do: "a +1/+1 counter", else: "#{n} +1/+1 counters"} on ~. If you don't, create #{n} 1/1 colorless " <>
              "Servo artifact creature token#{if n != "1", do: "s"}."
          )

        {add(card, :triggers, [trigger(on("~ enters"), ctx.targets, ctx.effects)]), spell_text,
         Map.merge(tokens, ctx.tokens)}

      # 702.42a: entwine, an additional cost for choosing all the modes.
      match = Regex.run(~r/^Entwine ((?:\{[^}]+\})+)$/, line) ->
        {Map.put(card, :entwine, mana_cost(Enum.at(match, 1))), spell_text, tokens}

      # 702.27a buyback, 702.56a replicate, 702.120a escalate: optional additional costs.
      match = Regex.run(~r/^(Buyback|Replicate|Escalate) ((?:\{[^}]+\})+)$/, line) ->
        [_, keyword, cost] = match

        key =
          known(
            %{"Buyback" => :buyback, "Replicate" => :replicate, "Escalate" => :escalate},
            keyword,
            "keyword"
          )

        {Map.put(card, key, mana_cost(cost)), spell_text, tokens}

      # 702.120a: "Escalate—Discard a card.": a cost with more than mana.
      match = Regex.run(~r/^Escalate—(.+?)\.?$/, line) ->
        {Map.put(card, :escalate, cost(Enum.at(match, 1))), spell_text, tokens}

      # 702.52a: dredge N, "if you would draw a card, you may mill N cards instead. If you
      # do, return this card from your graveyard to your hand" (`Doppelgang.State.dredge/3`).
      match = Regex.run(~r/^Dredge (\d+)$/, line) ->
        {Map.put(card, :dredge, String.to_integer(Enum.at(match, 1))), spell_text, tokens}

      # 702.175a offspring, 702.157a squad: optional additional costs (paid once, or any
      # number of times), and the triggered ability that makes copies for them.
      match = Regex.run(~r/^(Offspring|Squad) ((?:\{[^}]+\})+)$/, line) ->
        [_, keyword, cost] = match

        {key, text} =
          case keyword do
            "Offspring" ->
              {:offspring,
               "When ~ enters, if its offspring cost was paid, create a token that's a copy of it, except it's 1/1."}

            "Squad" ->
              {:squad,
               "When ~ enters, if its squad cost was paid, create a token that's a copy of it for each time its squad cost was paid."}
          end

        line(text, spell?, {Map.put(card, key, mana_cost(cost)), spell_text, tokens})

      # 118.9: alternative costs, from the hand. 702.74a evoke, 702.137a spectacle ("if an
      # opponent lost life this turn"), 702.152a blitz, 702.109a dash, 702.185a warp.
      # "Warp—{B}, Pay 2 life.": a cost with more than mana.
      match =
          Regex.run(
            ~r/^(Evoke|Spectacle|Blitz|Dash|Warp)(?: |—)((?:\{[^}]+\})+(?:, .+?)?)\.?$/,
            line
          ) ->
        [_, keyword, cost] = match

        kinds = %{
          "Evoke" => :evoke,
          "Spectacle" => :spectacle,
          "Blitz" => :blitz,
          "Dash" => :dash,
          "Warp" => :warp
        }

        kind = known(kinds, keyword, "keyword")
        condition = if kind == :spectacle, do: :opponent_lost_life
        alternative = %{kind: kind, cost: cost(cost), condition: condition}
        {add(card, :alternative_costs, [alternative]), spell_text, tokens}

      # 702.119a: "Emerge from artifact {5}{B}{B}" (or "Emerge {6}{U}", from a creature): an
      # alternative cost, reduced by the mana value of what's sacrificed for it.
      match = Regex.run(~r/^Emerge(?: from (\w+))? ((?:\{[^}]+\})+)$/, line) ->
        [_, from, cost] = match
        requirement = sacrifice_requirement("a " <> if(from == "", do: "creature", else: from))
        cost = [{:emerge_a, requirement}, {:mana, mana_cost(cost)}]
        alternative = %{kind: :emerge, cost: cost, condition: nil}
        {add(card, :alternative_costs, [alternative]), spell_text, tokens}

      # 601.3: "You may cast ~ from your graveyard by removing six counters from among
      # creatures you control in addition to paying its other costs": an additional cost of
      # casting it from there.
      match =
          Regex.run(
            ~r/^You may cast ~ from your graveyard by (removing|discarding) (.+) in addition to paying its other costs\.$/,
            line
          ) ->
        [_, verb, what] = match
        extra = cost(if(verb == "removing", do: "Remove ", else: "Discard ") <> what)

        {card
         |> Map.update(:from_graveyard_with, [:normal], &[:normal | &1])
         |> Map.put(:from_graveyard_costs, extra), spell_text, tokens}

      # "If you do, it enters with a finality counter on it."
      match =
          Regex.run(
            ~r/^(You may cast ~ from your graveyard\.) If you do, it enters with an? (\S+) counter on it\.$/,
            line
          ) ->
        [_, may, kind] = match
        {card, spell_text, tokens} = line(may, spell?, acc)
        counters = {{:paid, :from_graveyard}, %{counter_kind(kind) => 1}}
        {add(card, :enters_with_if, [counters]), spell_text, tokens}

      line == "You may cast ~ from exile." ->
        {Map.put(card, :cast_from_exile, true), spell_text, tokens}

      # "Once during each of your turns, you may cast an artifact creature spell from your
      # graveyard. If you cast a spell this way, that artifact creature enters with a finality
      # counter on it."
      match =
          Regex.run(
            ~r/^Once during each of your turns, you may cast an? (\w+) creature spell from your graveyard\. If you cast a spell this way, that .+ enters with an? (\S+) counter on it\.$/,
            line
          ) ->
        [_, type, kind] = match
        types = [known(@types, type, "card type"), :creature]

        permission = %{
          type: {:all, types},
          max: nil,
          once: :turn,
          counters: %{counter_kind(kind) => 1}
        }

        {Map.put(card, :graveyard_casting, permission), spell_text, tokens}

      # 108.5b: outside the game there's nothing without a sideboard.
      line ==
          "Once during each of your turns, you may play a permanent card you own from outside the game or from your graveyard." ->
        permission = %{type: :permanent, max: nil, once: :turn, lands: true}
        {Map.put(card, :graveyard_casting, permission), spell_text, tokens}

      # 601.3: "You may cast this card from your graveyard" (for its costs), "... using its
      # warp ability" (for that cost).
      match =
          Regex.run(
            ~r/^You may cast ~ from your graveyard(?: using its (\w+) ability)?\.$/,
            line
          ) ->
        kind =
          case match do
            [_] -> :normal
            [_, keyword] -> known(%{"warp" => :warp, "bestow" => :bestow}, keyword, "keyword")
          end

        {Map.update(card, :from_graveyard_with, [kind], &[kind | &1]), spell_text, tokens}

      # "Once during each of your turns, you may cast a permanent spell with mana value 2 or
      # less from your graveyard.", "... you may play a land from your graveyard or cast a
      # permanent spell ... If you do, it gains "[ability]"".
      match =
          Regex.run(
            ~r/^Once during each of your turns, you may (play a land from your graveyard or )?cast an? (permanent|creature) spell with mana value (\d+) or less from your graveyard\.(?: If you do, it gains "(.+)")?$/,
            line
          ) ->
        [_, land, type, max | gains] = match
        type = known(%{"permanent" => :permanent, "creature" => :creature}, type, "card type")
        permission = %{type: type, max: String.to_integer(max), once: :turn}
        permission = if land == "", do: permission, else: Map.put(permission, :lands, true)

        permission =
          case gains do
            [] -> permission
            [quote] -> Map.put(permission, :gains, granted_text(quote))
          end

        {Map.put(card, :graveyard_casting, permission), spell_text, tokens}

      # 601.3, 305.1: "During your turn, you may play cards from your graveyard.": any of them,
      # as often as they like (`once: nil`).
      line == "During your turn, you may play cards from your graveyard." ->
        permission = %{type: :any, max: nil, once: nil}

        {card |> Map.put(:graveyard_casting, permission) |> Map.put(:lands_from_graveyard, true),
         spell_text, tokens}

      # 601.3, 601.2f: "You may cast artifact spells from your graveyard by paying 3 life in
      # addition to paying their other costs. If you cast a spell this way, that artifact enters
      # with a finality counter on it.": in any turn, for an additional cost (`extra`).
      match =
          Regex.run(
            ~r/^You may cast (\w+) spells from your graveyard by paying (.+) in addition to paying their other costs\.(?: If you cast a spell this way, that \w+ enters with an? (\w+) counter on it\.)?$/,
            line
          ) ->
        [_, type, extra | counter] = match

        permission = %{
          type: known(@types, type, "card type"),
          max: nil,
          once: nil,
          any_turn: true,
          extra: cost("Pay " <> extra)
        }

        permission =
          case counter do
            [] -> permission
            [kind] -> Map.put(permission, :gains, %{enters_with: %{counter_kind(kind) => 1}})
          end

        {Map.put(card, :graveyard_casting, permission), spell_text, tokens}

      # 702.138, 113.6: "Each nonland card in your graveyard has escape. The escape cost is
      # equal to the card's mana cost plus exile three other cards from your graveyard."
      match =
          Regex.run(
            ~r/^Each (.+) card in your graveyard has escape\. The escape cost is equal to the card's mana cost plus (exile .+)\.$/,
            line
          ) ->
        [_, what, extra] = match

        with {:ok, object} <- Object.read("#{what} card from your graveyard"),
             {:ok, requirement} <- Object.requirement(object) do
          granted = %{of: requirement, extra: said_cost(extra)}
          {Map.put(card, :graveyard_escape, granted), spell_text, tokens}
        else
          _ -> throw({:unsupported, line})
        end

      # 601.3, 607.2a: "You may cast the exiled card, and mana of any type can be spent to cast
      # that spell": the card this permanent's other ability exiled (`linked`), for as long as
      # both are where they are.
      match =
          Regex.run(
            ~r/^You may cast the exiled card(, and mana of any type can be spent to cast that spell)?\.$/,
            line
          ) ->
        permission = %{linked: true, pay: if(tl(match) == [], do: :mana_cost, else: :any_type)}
        {Map.put(card, :exile_casting, permission), spell_text, tokens}

      # 601.3, 305.2: "During your turn, you may play cards you don't own with stash counters
      # on them from exile, and mana of any type can be spent to cast those spells."
      match =
          Regex.run(
            ~r/^During your turn, you may play cards (you don't own )?with (\w+) counters on them from exile(, and mana of any type can be spent to cast those spells)?\.$/,
            line
          ) ->
        [_, not_owned, kind | any_type] = match

        permission = %{
          counter: counter_kind(kind),
          not_owned: not_owned != "",
          pay: if(any_type == [], do: :mana_cost, else: :any_type)
        }

        {Map.put(card, :exile_casting, permission), spell_text, tokens}

      # 305.1, 601.3: "During each of your turns, you may play a land and cast a permanent
      # spell of each permanent type from your graveyard": lands from the graveyard, and a
      # permanent spell of each type each turn.
      line ==
          "During each of your turns, you may play a land and cast a permanent spell of each permanent type from your graveyard." ->
        permission = %{type: :permanent, max: nil, once: :each_type}

        {card |> Map.put(:graveyard_casting, permission) |> Map.put(:lands_from_graveyard, true),
         spell_text, tokens}

      # 702.160a: prototype, casting it with another mana cost, power and toughness
      # (`Card.prototyped/1`).
      match = Regex.run(~r/^Prototype ((?:\{[^}]+\})+) — (\d+)\/(\d+)$/, line) ->
        [_, cost, power, toughness] = match
        cost = mana_cost(cost)

        prototype = %{
          cost: cost,
          power: String.to_integer(power),
          toughness: String.to_integer(toughness)
        }

        alternative = %{kind: :prototype, cost: [{:mana, cost}], condition: nil}

        {card |> Map.put(:prototype, prototype) |> add(:alternative_costs, [alternative]),
         spell_text, tokens}

      # 702.74a: evoke with a cost that isn't mana ("Evoke—Exile a white card from your hand").
      match = Regex.run(~r/^Evoke—(.+?)\.?$/, line) ->
        alternative = %{kind: :evoke, cost: cost(Enum.at(match, 1)), condition: nil}
        {add(card, :alternative_costs, [alternative]), spell_text, tokens}

      # 702.176a: impending, an alternative cost; a permanent cast for it enters with that
      # many time counters and isn't a creature while it has one (`Card.impended/1`).
      match = Regex.run(~r/^Impending (\d+)—((?:\{[^}]+\})+)$/, line) ->
        [_, n, cost] = match
        alternative = %{kind: :impending, cost: [{:mana, mana_cost(cost)}], condition: nil}

        {card |> add(:alternative_costs, [alternative]) |> Map.put(:impending, number(n)),
         spell_text, tokens}

      # 118.9: "[If you control a Swamp, | If it's not your turn, ]you may pay 4 life rather
      # than pay this spell's mana cost [if there are ...]", "you may pay 1 life and exile a
      # blue card from your hand rather than ...".
      match =
          Regex.run(
            ~r/^(?:If (.+?), y|Y)ou may (.+?) rather than pay ~'s mana cost(?: if (.+))?\.$/,
            line
          ) ->
        [_, before, cost | after_it] = match

        condition =
          case Enum.reject([before | after_it], &(&1 == "")) do
            [] -> nil
            [condition] -> condition(condition)
            _ -> throw({:unsupported, line})
          end

        alternative = %{kind: :alternative, cost: said_cost(cost), condition: condition}
        {add(card, :alternative_costs, [alternative]), spell_text, tokens}

      # 118.9a: "If this spell is the first spell you've cast this game, you may cast it
      # without paying its mana cost."
      match = Regex.run(~r/^If (.+), you may cast it without paying its mana cost\.$/, line) ->
        condition = condition(Enum.at(match, 1))
        alternative = %{kind: :alternative, cost: [], condition: condition}
        {add(card, :alternative_costs, [alternative]), spell_text, tokens}

      # 702.138a: escape, an alternative cost to cast it from the graveyard.
      match = Regex.run(~r/^Escape—(.+?)\.?$/, line) ->
        {Map.put(card, :escape, cost(Enum.at(match, 1))), spell_text, tokens}

      # Mayhem, "you may cast this card from your graveyard for [cost] if you discarded it
      # this turn": an alternative cost from the graveyard, as escape is.
      match = Regex.run(~r/^Mayhem ((?:\{[^}]+\})+)$/, line) ->
        {Map.put(card, :mayhem, cost(Enum.at(match, 1))), spell_text, tokens}

      # 702.138c: "This creature escapes with two +1/+1 counters on it."
      match = Regex.run(~r/^~ escapes with #{@number} \+1\/\+1 counters? on it\.$/, line) ->
        {Map.put(card, :escapes_with, %{p1p1: number(Enum.at(match, 1))}), spell_text, tokens}

      # 702.81a: "During your turn, nonland permanent cards in your graveyard have
      # retrace": cards in its controller's graveyard that fit, while it's their turn.
      # "Instant and sorcery cards in your graveyard have retrace": on any turn.
      match = Regex.run(~r/^(During your turn, )?(.+ in your graveyard) have retrace\.$/, line) ->
        [_, during, cards] = match
        words = Lexer.lex(String.downcase(cards))
        during = if during == "", do: :always, else: :your_turn

        # "Cards in your graveyard" (as a quantity counts them): the cards there that fit.
        with {:ok, object, [{:word, "in"}, {:word, "your"}, {:word, "graveyard"}]} <-
               Object.parse(words),
             object = %{object | qualifiers: object.qualifiers ++ [:from_your_graveyard]},
             {:ok, requirement} <- Object.requirement(object) do
          {Map.put(card, :graveyard_retrace, {during, requirement}), spell_text, tokens}
        else
          _ -> throw({:unsupported, line})
        end

      # 702.81a retrace, 702.88a rebound.
      line in ["Retrace", "Rebound"] ->
        {Map.put(
           card,
           known(%{"Retrace" => :retrace, "Rebound" => :rebound}, line, "keyword"),
           true
         ), spell_text, tokens}

      # 702.49a: ninjutsu, an ability that works from the hand: "[cost], Return an unblocked
      # attacker you control to hand: Put this card onto the battlefield from your hand
      # tapped and attacking."
      # (702.49d: commander ninjutsu works from the command zone too, where no card is here.)
      match = Regex.run(~r/^(?:Ninjutsu|Commander ninjutsu) ((?:\{[^}]+\})+)$/, line) ->
        ability = %{
          kind: :activated,
          cost: [{:mana, mana_cost(Enum.at(match, 1))}, {:return_a, :unblocked_attacker}],
          targets: [],
          effects: [{:ninjutsu}]
        }

        {add(card, :hand_abilities, [ability]), spell_text, tokens}

      # Sneak: "You may cast this spell for [cost] if you also return an unblocked attacker
      # you control to hand during the declare blockers step. He enters tapped and
      # attacking." An alternative cost, as ninjutsu is for an ability.
      match = Regex.run(~r/^Sneak ((?:\{[^}]+\})+)$/, line) ->
        cost = [{:mana, mana_cost(Enum.at(match, 1))}, {:return_a, :unblocked_attacker}]
        alternative = %{kind: :sneak, cost: cost, condition: :declare_blockers}
        {add(card, :alternative_costs, [alternative]), spell_text, tokens}

      # 702.188a: web-slinging, "you may cast this spell for [cost] if you also return a tapped
      # creature you control to its owner's hand".
      match = Regex.run(~r/^Web-slinging ((?:\{[^}]+\})+)$/, line) ->
        tapped = {:creature, [:tapped, {:controller, :you}]}
        cost = [{:mana, mana_cost(Enum.at(match, 1))}, {:return_a, tapped}]
        alternative = %{kind: :web_slinging, cost: cost, condition: nil}
        {add(card, :alternative_costs, [alternative]), spell_text, tokens}

      # 702.187: a land with mayhem may be played from the graveyard the turn it was discarded.
      line == "Mayhem" ->
        {Map.put(card, :mayhem, []), spell_text, tokens}

      # 702.30a: echo.
      match = Regex.run(~r/^Echo ((?:\{[^}]+\})+)$/, line) ->
        {Map.put(card, :echo, mana_cost(Enum.at(match, 1))), spell_text, tokens}

      # 702.35a: madness (`Doppelgang.State.discard/3`).
      match = Regex.run(~r/^Madness ((?:\{[^}]+\})+)$/, line) ->
        {Map.put(card, :madness, mana_cost(Enum.at(match, 1))), spell_text, tokens}

      # 702.94a: miracle (`Doppelgang.State.draw/2`).
      match = Regex.run(~r/^Miracle ((?:\{[^}]+\})+)$/, line) ->
        {Map.put(card, :miracle, mana_cost(Enum.at(match, 1))), spell_text, tokens}

      # 702.47a: splice onto Arcane: its text may be added to an Arcane spell's as that is cast
      # (`Doppelgang.Casting`).
      match = Regex.run(~r/^Splice onto (\w+) ((?:\{[^}]+\})+)$/, line) ->
        [_, subtype, cost] = match
        subtype = known(@subtypes, String.downcase(subtype), "subtype")
        {Map.put(card, :splice, %{onto: subtype, cost: mana_cost(cost)}), spell_text, tokens}

      # 601.3e: "You may cast ~ as though it had flash. If you cast it any time a sorcery
      # couldn't have been cast, the controller of the permanent it becomes sacrifices it at the
      # beginning of the next cleanup step."
      line ==
          "You may cast ~ as though it had flash. If you cast it any time a sorcery couldn't have been cast, the controller of the permanent it becomes sacrifices it at the beginning of the next cleanup step." ->
        {Map.put(card, :flash_then_sacrificed, true), spell_text, tokens}

      # 613.1e: "All cards that aren't on the battlefield, spells, and permanents are the chosen
      # color in addition to their other colors": everything, wherever it is
      # (`Doppelgang.State.repaint/1`).
      line ==
        "All cards that aren't on the battlefield, spells, and permanents are the chosen color in addition to their other colors." and
          Map.get(card, :choose_colour) ->
        static = %{affects: :everything, condition: nil, power: 0, toughness: 0, keywords: []}
        {add(card, :statics, [static]), spell_text, tokens}

      # 702.170a: plot, a special action from the hand (`Doppelgang.Casting`).
      match = Regex.run(~r/^Plot ((?:\{[^}]+\})+)$/, line) ->
        {Map.put(card, :plot, mana_cost(Enum.at(match, 1))), spell_text, tokens}

      # 702.143a: foretell.
      match = Regex.run(~r/^Foretell ((?:\{[^}]+\})+)$/, line) ->
        {Map.put(card, :foretell, mana_cost(Enum.at(match, 1))), spell_text, tokens}

      # 601.2f: "This spell costs {2} more to cast if it targets a Dragon."
      match = Regex.run(~r/^~ costs \{(\d+)\} more to cast (if it targets .+)\.$/, line) ->
        [_, n, what] = match

        {add(card, :cost_reductions, [{-String.to_integer(n), reduction(what)}]), spell_text,
         tokens}

      # "This spell costs {1}{U} less to cast if it targets an instant or sorcery spell.": coloured
      # mana too (118.7c).
      match =
          Regex.run(
            ~r/^~ costs \{(\d+)\}((?:\{[WUBRG]\})+) less to cast (if it targets .+)\.$/,
            line
          ) ->
        [_, n, symbols, condition] = match
        condition = reduction(condition)

        reductions =
          [{String.to_integer(n), condition} | for(m <- mana_cost(symbols), do: {m, condition})]

        {add(card, :cost_reductions, reductions), spell_text, tokens}

      # 601.2f: "This spell costs {1} less to cast for each instant and sorcery card in your
      # graveyard."
      # "... {1} less to cast if you control an artifact and {1} less to cast if you control an
      # enchantment": each reduction by itself.
      match = Regex.run(~r/^~ costs (\{\d+\} less to cast .+)\.$/, line) ->
        reductions =
          for part <- String.split(Enum.at(match, 1), ~r/ and (?=\{\d+\} less to cast )/) do
            [_, n, condition] = Regex.run(~r/^\{(\d+)\} less to cast (.+)$/, part)
            {String.to_integer(n), reduction(condition)}
          end

        {add(card, :cost_reductions, reductions), spell_text, tokens}

      # "This spell costs {X} less to cast, where X is the total power of creatures you
      # control": one for each of what X is.
      match = Regex.run(~r/^~ costs \{X\} less to cast, where X is (.+)\.$/, line) ->
        amount = cost_amount(Enum.at(match, 1))
        {add(card, :cost_reductions, [{1, amount}]), spell_text, tokens}

      # 702.41a: affinity for creatures.
      match = Regex.run(~r/^Affinity for ([\w ]+)$/, line) ->
        count =
          case Quantity.each(Enum.at(match, 1) <> " you control") do
            {:ok, {:count, _} = count} -> count
            _ -> throw({:unsupported, line})
          end

        {add(card, :cost_reductions, [{1, count}]), spell_text, tokens}

      # "Noncreature spells you cast cost {X} less to cast, where X is your speed."
      match =
          Regex.run(
            ~r/^(.+ spells you cast cost) \{X\} less to cast, where X is your speed\.$/,
            line
          ) ->
        {%{spell_costs: [change]}, [], _} =
          line(Enum.at(match, 1) <> " {1} less to cast.", false, {%{}, [], %{}})

        {add(card, :spell_costs, [%{change | per: :speed}]), spell_text, tokens}

      # 601.2f: what spells cost while this is on the battlefield (`Card.spell_costs`):
      # "Instant and sorcery spells you cast cost {1} less to cast.", "Noncreature spells your
      # opponents cast cost {1} more to cast.", "Each spell you cast that's red or green costs
      # {1} less to cast.", "The first legendary creature spell you cast each turn costs {2}
      # less to cast.", "During your turn, spells you cast cost {1} less to cast for each
      # creature you control with power 4 or greater.", "Spells you cast with mana value 5 or
      # greater cost {1} less to cast and can't be countered." (101.2), "Spells your opponents
      # cast from graveyards or from exile cost {2} more to cast.", "Spells you cast cost {1}
      # less to cast for each target.", "Spells your opponents cast that target a creature or
      # planeswalker you control cost {2} more to cast." (once, whatever they target),
      # "Spells you cast of the chosen type ...", "Legendary spells you cast cost {R}{G} less
      # to cast. This effect reduces only the amount of colored mana you pay."
      match =
          Regex.run(
            ~r/^(During your turn, )?(The first |The second |Each )?(.*?spells?) (you|your opponents) cast( of the chosen type| from [^{]+?| that target [^{]+?| that's [^{]+?| with [^{]+?)?( each turn)? costs? ((?:\{[^}]+\})+) (less|more) to cast(?: for each (.+?))?( and can't be countered)?\.( This effect reduces only the amount of colored mana you pay\.)?$/i,
            line
          ) ->
        {spell_costs(card, match, line), spell_text, tokens}

      # "The first non-Lemur creature spell with flying you cast during each of your turns costs {1}
      # less to cast."
      match =
          Regex.run(
            ~r/^The first (.+? spell)( with \w+)? you cast during each of your turns (costs .+)$/,
            line
          ) ->
        [_, what, having, costs] = match

        line(
          "During your turn, the first #{what} you cast#{having} each turn #{costs}",
          spell?,
          acc
        )

      # 601.2f: "Spells your opponents cast that target this creature cost an additional 3 life
      # to cast": life for its targets (`Doppelgang.TargetCost`).
      match =
          Regex.run(
            ~r/^Spells your opponents cast that target ([^{]+?) cost an additional (\d+) life to cast\.$/,
            line
          ) ->
        [_, object, life] = match

        change = %{
          who: :opponents,
          of: [],
          n: 0,
          life: String.to_integer(life),
          per: nil,
          first: false,
          from: nil,
          mana: nil,
          targets: if(object == "~", do: :self, else: requirement(object, [:a]))
        }

        {add(card, :spell_costs, [change]), spell_text, tokens}

      # 602.2b, 601.2f: "Activated abilities of artifacts you control cost {1} less to
      # activate. This effect can't reduce the mana in that cost to less than one mana.",
      # "Abilities you activate that aren't mana abilities cost {2} less to activate. ...".
      # "The first activated ability of an artifact you activate each turn costs {2} less to
      # activate.": mana abilities among them.
      match =
          Regex.run(
            ~r/^The first activated ability of (an? .+) you activate each turn costs \{(\d+)\} less to activate\.$/,
            line
          ) ->
        [_, object, n] = match

        reduction = %{
          of: requirement(object, [:a]),
          mana: true,
          n: String.to_integer(n),
          least: 0,
          first_each_turn: true
        }

        {add(card, :ability_cost_reductions, [reduction]), spell_text, tokens}

      match =
          Regex.run(
            ~r/^(?:Activated abilities of (.+)|Abilities you activate( that aren't mana abilities)?) cost \{(\d+)\} less to activate\.( This effect can't reduce the mana in that cost to less than one mana\.)?$/,
            line
          ) ->
        [_, objects, nonmana, n | least] = match

        reduction = %{
          of: if(objects == "", do: :you, else: requirement(objects, [nil])),
          mana: nonmana == "",
          n: String.to_integer(n),
          least: length(least)
        }

        {add(card, :ability_cost_reductions, [reduction]), spell_text, tokens}

      # "This Equipment's equip abilities cost {2} less to activate.": its own (`:own_equip`).
      match = Regex.run(~r/^~'s equip abilities cost \{(\d+)\} less to activate\.$/, line) ->
        n = String.to_integer(Enum.at(match, 1))
        reduction = %{of: :own_equip, mana: false, n: n, least: 0}
        {add(card, :ability_cost_reductions, [reduction]), spell_text, tokens}

      # "Ninjutsu abilities you activate cost {1} less to activate."
      match =
          Regex.run(~r/^Ninjutsu abilities you activate cost \{(\d+)\} less to activate\.$/, line) ->
        n = String.to_integer(Enum.at(match, 1))
        reduction = %{of: :ninjutsu, mana: false, n: n, least: 0}
        {add(card, :ability_cost_reductions, [reduction]), spell_text, tokens}

      # 113.6: "Each creature card in your hand has ninjutsu {2}{U}{B}": an ability that works
      # from the hand.
      match = Regex.run(~r/^Each (\w+) card in your hand has (.+)\.$/, line) ->
        [_, type, ability] = match

        case line(upper_first(ability), false, {%{}, [], %{}}) do
          {%{hand_abilities: abilities} = given, [], given_tokens} when map_size(given) == 1 ->
            abilities = for a <- abilities, do: Map.put(a, :text, upper_first(ability))
            have = %{of: [{:types, [known(@types, type, "card type")]}], abilities: abilities}
            {add(card, :hand_cards_have, [have]), spell_text, Map.merge(tokens, given_tokens)}

          _ ->
            throw({:unsupported, line})
        end

      # 603.2d (`Card.triggers_again`).
      line ==
          "If a creature attacking causes a triggered ability of a permanent you control to trigger, that ability triggers an additional time." ->
        {Map.put(card, :triggers_again, :attacks), spell_text, tokens}

      line ==
          "If you gaining life causes a triggered ability of a permanent you control to trigger, that ability triggers an additional time." ->
        {Map.put(card, :triggers_again, :gain_life), spell_text, tokens}

      match =
          Regex.run(
            ~r/^If (an? .+) dying causes a triggered ability of a permanent you control to trigger, that ability triggers an additional time\.$/,
            line
          ) ->
        {Map.put(card, :triggers_again, {:dies, requirement(Enum.at(match, 1), [:a])}),
         spell_text, tokens}

      # "If a land or Bird you control entering the battlefield causes a triggered ability of a
      # permanent you control to trigger, ...": `{:enters, what}`.
      match =
          Regex.run(
            ~r/^If (an? .+) entering(?: the battlefield)? causes a triggered ability of a permanent you control to trigger, that ability triggers an additional time\.$/,
            line
          ) ->
        {Map.put(card, :triggers_again, {:enters, requirement(Enum.at(match, 1), [:a])}),
         spell_text, tokens}

      # 702.85a, 113.6: "Enchantment spells you cast from your hand have cascade": a
      # keyword whose ability triggers as its spell is cast, which the spells have.
      match =
          Regex.run(
            ~r/^(?:(\w+) spells|Spells) you cast( from your hand)? have (\w+(?: \d+)?)\.$/,
            line
          ) ->
        [_, type, from, keyword] = match

        triggers =
          case line(String.capitalize(keyword), false, {%{}, nil, []}) do
            {%{triggers: triggers} = granted, _, _} when map_size(granted) == 1 -> triggers
            _ -> throw({:unsupported, line})
          end

        spells_have = %{
          types:
            if(type == "", do: :any, else: [known(@types, String.downcase(type), "card type")]),
          from: if(from == "", do: nil, else: :hand),
          triggers: triggers
        }

        {Map.put(card, :spells_have, spells_have), spell_text, tokens}

      # 305.2: "You may play an additional land on each of your turns."
      line == "You may play an additional land on each of your turns." ->
        {Map.update(card, :extra_land_plays, 1, &(&1 + 1)), spell_text, tokens}

      line == "Each player may play an additional land on each of their turns." ->
        {Map.put(card, :extra_land_plays, {:everyone, 1}), spell_text, tokens}

      line == "You may play any number of lands on each of your turns." ->
        {Map.put(card, :extra_land_plays, @any_number), spell_text, tokens}

      # 614.1a: "If one or more +1/+1 counters would be put on a creature you control, that
      # many plus one +1/+1 counters are put on that creature instead", "If an effect would
      # put one or more counters on a permanent you control, it puts twice that many of those
      # counters on that permanent instead" (an effect's, not a cost's).
      match =
          Regex.run(
            ~r/^If (?:one or more (\S+) counters would be put on (.+?), that many plus (\w+) \1 counters are put on (?:it|that \w+)|an effect would put one or more counters on (.+?), it puts twice that many of those counters on that permanent) instead\.$/,
            line
          ) ->
        replacement =
          case match do
            [_, kind, what, n] ->
              %{
                event: :put_counters,
                kind: counter_kind(kind),
                affects: requirement(what, [:a]),
                change: {:plus, number(n)}
              }

            [_, "", "", "", what] ->
              %{
                event: :put_counters,
                kind: :any,
                affects: requirement(what, [:a]),
                change: {:times, 2},
                effect: true
              }
          end

        {add(card, :replacements, [replacement]), spell_text, tokens}

      # 614.1a: "If you would put one or more counters on a permanent or player, put twice
      # that many of each of those kinds of counters on that permanent or player instead":
      # counters you put, by an effect or as a cost.
      line ==
          "If you would put one or more counters on a permanent or player, put twice that many of each of those kinds of counters on that permanent or player instead." ->
        replacement = %{event: :put_counters, kind: :any, by: :you, change: {:times, 2}}
        {add(card, :replacements, [replacement]), spell_text, tokens}

      # "If you would put one or more counters on a creature you control, put twice that many of
      # each of those kinds of counters on that creature instead", "... one or more charge
      # counters on an artifact you control, ...".
      match =
          Regex.run(
            ~r/^If you would put one or more (?:(\S+) )?counters on (an? .+ you control), put twice that many (?:of each of those kinds of counters|\1 counters) on that \w+ instead\.$/,
            line
          ) ->
        [_, kind, what] = match

        replacement = %{
          event: :put_counters,
          kind: if(kind == "", do: :any, else: counter_kind(kind)),
          by: :you,
          affects: requirement(what, [:a]),
          change: {:times, 2}
        }

        {add(card, :replacements, [replacement]), spell_text, tokens}

      # "If one or more counters would be put on a creature, Spacecraft, or Planet you control, twice
      # that many of each of those kinds of counters are put on it instead.": by anyone.
      match =
          Regex.run(
            ~r/^If one or more counters would be put on (an? .+ you control), twice that many of each of those kinds of counters are put on it instead\.$/,
            line
          ) ->
        what = requirement(Enum.at(match, 1), [:a])
        replacement = %{event: :put_counters, kind: :any, affects: what, change: {:times, 2}}
        {add(card, :replacements, [replacement]), spell_text, tokens}

      # "... put that many plus one of each of those kinds of counters on that permanent instead."
      line ==
          "If you would put one or more counters on a permanent you control, put that many plus one of each of those kinds of counters on that permanent instead." ->
        replacement = %{
          event: :put_counters,
          kind: :any,
          by: :you,
          affects: {:permanent, [{:controller, :you}]},
          change: {:plus, 1}
        }

        {add(card, :replacements, [replacement]), spell_text, tokens}

      # 614.1a: "If one or more tokens would be created under your control, those tokens plus
      # a 1/1 green Frog creature token are created instead." (`also`), "If one or more
      # artifact tokens would be created under your control, that many 5/5 red Dragon creature
      # tokens with flying are created instead." (`become`, for tokens `of` those types).
      match =
          Regex.run(
            ~r/^If one or more (?:(\w+) )?tokens would be created under your control, (?:those tokens plus (an? .+ token)|that many (.+ tokens(?: with .+?)?)) are created instead\.$/,
            line
          ) ->
        [_, type | made] = match

        {kind, description} =
          case made do
            [also] -> {:also, also}
            ["", become] -> {:become, "a " <> String.replace(become, ~r/ tokens\b/, " token")}
          end

        if kind == :also and type != "", do: throw({:unsupported, line})
        inner = effect("create " <> description)

        token =
          case inner.effects do
            # (As the effect that would make one: tokens are renamed there, `merge/3`.)
            [{:create_tokens, 1, name} = create] when is_binary(name) -> create
            _ -> throw({:unsupported, line})
          end

        replacement =
          %{event: :create_tokens, whose: :you}
          |> Map.put(kind, token)
          |> then(
            &if type == "", do: &1, else: Map.put(&1, :of, known(@types, type, "card type"))
          )

        {add(card, :replacements, [replacement]), spell_text, Map.merge(tokens, inner.tokens)}

      # 614.1a: "If an effect would create one or more tokens under your control, it creates
      # twice that many of those tokens instead." "If one or more tokens would be created under
      # your control, twice that many of those tokens are created instead": by anything.
      line in [
        "If an effect would create one or more tokens under your control, it creates twice that many of those tokens instead.",
        "If one or more tokens would be created under your control, twice that many of those tokens are created instead.",
        "If one or more tokens would be created, twice that many of those tokens are created instead."
      ] ->
        whose = if line =~ "your control", do: :you, else: :any
        replacement = %{event: :create_tokens, whose: whose, change: {:times, 2}}

        replacement =
          if line =~ ~r/^If an effect/, do: Map.put(replacement, :effect, true), else: replacement

        {add(card, :replacements, [replacement]), spell_text, tokens}

      # 614.1a: "If a source you control would deal damage to an opponent or a permanent an
      # opponent controls, it deals double that damage instead.", "If a red source you control
      # would deal damage to ..., it deals that much damage plus 2 instead.", "If a Wizard you
      # control would deal damage to a permanent or player, ...", "If a source you control with
      # an odd mana value would deal noncombat damage ...": whose source (`by`), of what kind
      # (`from`), which damage (`kind`), to whom (`whose`) and what it becomes (`change`).
      match =
          Regex.run(
            ~r/^If an? (?:(white|blue|black|red|green) )?(source|[A-Z]\w+)( you control)?( with an (?:odd|even) mana value)? would deal (noncombat |combat )?damage to (an opponent or a permanent an opponent controls|a permanent or a player|a permanent or player), (?:instead )?it deals (double that damage|triple that damage|that much damage plus \d+|that much damage plus X, where X is ~'s power|that much damage plus an amount of damage equal to the number of \w+ counters on ~)(?: to that permanent or player)?(?: instead)?\.$/,
            line
          ) ->
        [_, colour, source, yours, parity, kind, whose, change] = match

        from =
          if(colour == "", do: [], else: [{:colour, colour(colour)}]) ++
            if(source == "source",
              do: [],
              else: [{:subtype, known(@subtypes, String.downcase(source), "subtype")}]
            ) ++
            case parity do
              "" -> []
              " with an odd mana value" -> [{:mana_value, :odd}]
              " with an even mana value" -> [{:mana_value, :even}]
            end

        change =
          case change do
            "double that damage" ->
              {:times, 2}

            "triple that damage" ->
              {:times, 3}

            "that much damage plus X" <> _ ->
              {:plus, :source_power}

            "that much damage plus an" <> _ ->
              [_, kind] = Regex.run(~r/ of (\w+) counters on ~$/, change)
              {:plus, {:source_counters, counter_kind(kind)}}

            "that much damage plus " <> n ->
              {:plus, String.to_integer(n)}
          end

        replacement =
          %{
            event: :damage,
            by: if(yours == "", do: :any, else: :you),
            whose: if(String.contains?(whose, "opponent"), do: :opponent, else: :any),
            change: change
          }
          |> then(&if from == [], do: &1, else: Map.put(&1, :from, from))
          |> then(fn replacement ->
            case kind do
              "" -> replacement
              "noncombat " -> Map.put(replacement, :kind, :noncombat)
              "combat " -> Map.put(replacement, :kind, :combat)
            end
          end)

        {add(card, :replacements, [replacement]), spell_text, tokens}

      # "If a Lizard, Mouse, Otter, or Raccoon you control would deal damage to a permanent or player, it
      # deals that much damage plus 1 instead.": any one of those.
      match =
          Regex.run(
            ~r/^If (an? (?:[A-Z]\w+, )+or [A-Z]\w+ you control) would deal damage to a permanent or player, it deals that much damage plus (\d+) instead\.$/,
            line
          ) ->
        [_, what, n] = match
        from = [{:matching, requirement(what, [:a])}]
        change = {:plus, String.to_integer(n)}
        replacement = %{event: :damage, by: :any, whose: :any, from: from, change: change}
        {add(card, :replacements, [replacement]), spell_text, tokens}

      # "If a creature you control that entered this turn would deal damage, it deals twice that much
      # damage instead."
      match =
          Regex.run(
            ~r/^If (an? .+ you control(?: that .+)?) would deal damage, it deals twice that much damage instead\.$/,
            line
          ) ->
        from = [{:matching, requirement(Enum.at(match, 1), [:a])}]
        replacement = %{event: :damage, by: :any, whose: :any, from: from, change: {:times, 2}}
        {add(card, :replacements, [replacement]), spell_text, tokens}

      # 701.10d: "Double all damage equipped creature would deal", "... ~ would deal".
      match = Regex.run(~r/^Double all damage (~|equipped creature) would deal\.$/, line) ->
        from = if List.last(match) == "~", do: :self, else: :attached
        replacement = %{event: :damage, by: :any, whose: :any, from: [from], change: {:times, 2}}
        {add(card, :replacements, [replacement]), spell_text, tokens}

      # The same of every source of yours of the type chosen (614.12).
      line == "Double all damage that sources you control of the chosen type would deal." ->
        from = [:chosen_type]
        replacement = %{event: :damage, by: :you, whose: :any, from: from, change: {:times, 2}}
        {add(card, :replacements, [replacement]), spell_text, tokens}

      # 614.1a, 615.1: "If a source you control would deal damage to an opponent, prevent that
      # damage and each opponent mills that many cards." (`Doppelgang.Damage`).
      line ==
          "If a source you control would deal damage to an opponent, prevent that damage and each opponent mills that many cards." ->
        replacement = %{event: :damage_to_player, by: :you, whose: :opponent, instead: :mill}
        {add(card, :replacements, [replacement]), spell_text, tokens}

      # 615.1: "If damage would be dealt to ~ while it has a +1/+1 counter on it, prevent that
      # damage and remove a +1/+1 counter from ~.": as a Phantom's, while it has one.
      line ==
          "If damage would be dealt to ~ while it has a +1/+1 counter on it, prevent that damage and remove a +1/+1 counter from ~." ->
        static = %{
          affects: :self,
          condition: {:counters_at_least, :p1p1, 1},
          power: 0,
          toughness: 0,
          keywords: [:phantom]
        }

        {add(card, :statics, [static]), spell_text, tokens}

      # 614.1a, 121.6: "If an opponent would draw a card except the first one they draw in
      # each of their draw steps, instead you create a Treasure token", "If you would draw a
      # card while your library has no cards in it, you win the game instead" (what its
      # controller does instead, `Doppelgang.Draws`).
      match =
          Regex.run(
            ~r/^If (you|an opponent|a player) would draw a card( except the first one they draw in each of their draw steps)?(?: while (.+?))?, (?:instead (you .+)|(you .+) instead)\.$/,
            line
          ) ->
        [_, whose, except, condition | instead] = match
        inner = effect(Enum.join(instead))

        # Only what asks nothing of anyone happens within a draw.
        if inner.targets != [] or
             not Enum.all?(inner.effects, fn e ->
               elem(e, 0) in [:create_tokens, :win_game, :gain_life] and
                 Enum.at(Tuple.to_list(e), 1) != :each_player
             end),
           do: throw({:unsupported, line})

        replacement = %{event: :draw_card, whose: draws_for(whose), instead: inner.effects}

        replacement =
          if except == "",
            do: replacement,
            else: Map.put(replacement, :except, :first_in_draw_step)

        replacement =
          if condition == "",
            do: replacement,
            else: Map.put(replacement, :condition, condition(condition))

        {add(card, :replacements, [replacement]), spell_text, Map.merge(tokens, inner.tokens)}

      # 614.1a, 701.8: "If enchanted land would be destroyed, instead sacrifice ~ and that land
      # gains indestructible until end of turn" (`Doppelgang.State.destroy/2`).
      match =
          Regex.run(
            ~r/^If enchanted (?:creature|permanent|land) would be destroyed, instead (.+)\.$/,
            line
          ) ->
        text = String.replace(Enum.at(match, 1), " and that ", ". That ")
        %{targets: []} = inner = effect(text, [], %{it: :attached})
        replacement = %{event: :destroy, of: :attached, instead: inner.effects}
        {add(card, :replacements, [replacement]), spell_text, Map.merge(tokens, inner.tokens)}

      line ==
          "If you would draw a card except the first one you draw in each of your draw steps, draw two cards instead." ->
        replacement = %{
          event: :draw,
          whose: :you,
          change: {:times, 2},
          except: :first_in_draw_step
        }

        {add(card, :replacements, [replacement]), spell_text, tokens}

      line == "If you would draw a card, draw two cards instead." ->
        replacement = %{event: :draw, whose: :you, change: {:times, 2}}
        {add(card, :replacements, [replacement]), spell_text, tokens}

      # 614.1a: "If another creature you control with a +1/+1 counter on it would be destroyed,
      # instead remove all +1/+1 counters from it and all damage already dealt to it is healed."
      match =
          Regex.run(
            ~r/^If (an? .+|another .+) would be destroyed, instead remove all (\S+) counters from it and all damage already dealt to it is healed\.$/,
            line
          ) ->
        [_, what, kind] = match
        what = requirement(what, [:a, :another])
        replacement = %{event: :destroy, of: what, mended_without: counter_kind(kind)}
        {add(card, :replacements, [replacement]), spell_text, tokens}

      # 614.1a: "[As long as ..., ]if you would draw one or more cards, you draw that many
      # cards plus one instead."
      match =
          Regex.run(
            ~r/^(?:As long as (.+), i|I)f you would draw one or more cards, you draw that many cards plus (\w+) instead\.$/,
            line
          ) ->
        [_, condition, n] = match
        replacement = %{event: :draw, whose: :you, change: {:plus, number(n)}}

        replacement =
          if condition == "",
            do: replacement,
            else: Map.put(replacement, :condition, condition(condition))

        {add(card, :replacements, [replacement]), spell_text, tokens}

      # 101.2, 121.3: "Each opponent can't draw more than one card each turn."
      match =
          Regex.run(
            ~r/^(You|Each opponent|Each player) can't draw more than (\w+) cards? each turn\.$/,
            line
          ) ->
        [_, whose, n] = match
        whose = whose |> String.downcase() |> String.replace(~r/^each /, "a ") |> draws_for()
        limit = %{event: :draw_card, whose: whose, limit: number(n)}
        {add(card, :replacements, [limit]), spell_text, tokens}

      # 614.1a: "If a source you control would deal noncombat damage to a creature an opponent
      # controls, put that many -1/-1 counters on that creature instead."
      match =
          Regex.run(
            ~r/^If a source you control would deal (noncombat )?damage to (an? .+?), put that many (\S+) counters on that (?:creature|permanent) instead\.$/,
            line
          ) ->
        [_, noncombat, what, kind] = match

        replacement = %{
          event: :damage,
          by: :you,
          damage: if(noncombat == "", do: :any, else: :noncombat),
          affects: requirement(what, [:a]),
          counters: counter_kind(kind)
        }

        {add(card, :replacements, [replacement]), spell_text, tokens}

      # 702.122a, 702.171a: "~ saddles Mounts and crews Vehicles as though its power were 2 greater."
      match =
          Regex.run(
            ~r/^~ saddles Mounts and crews Vehicles as though its power were (\d+) greater\.$/,
            line
          ) ->
        n = String.to_integer(Enum.at(match, 1))
        {add(card, :keywords, [{:crew_power, n}, {:saddle_power, n}]), spell_text, tokens}

      line == "~ saddles Mounts and crews Vehicles using its toughness rather than its power." ->
        {add(card, :keywords, [:crews_by_toughness]), spell_text, tokens}

      # 702.177a: as though none had been activated (`Card.exhaust_again`).
      line ==
          "During your turn, as long as you haven't activated an exhaust ability this turn, you may activate exhaust abilities as though they haven't been activated." ->
        {Map.put(card, :exhaust_again, true), spell_text, tokens}

      match =
          Regex.run(~r/^Exhaust abilities of (.+) cost \{(\d+)\} less to activate\.$/, line) ->
        [_, objects, n] = match
        of = {:exhaust, requirement(objects, [nil])}
        reduction = %{of: of, mana: true, n: String.to_integer(n), least: 0}
        {add(card, :ability_cost_reductions, [reduction]), spell_text, tokens}

      # 702.21a: "Ward—{2}, Pay 2 life."
      match = Regex.run(~r/^Ward—((?:\{[^}]+\})+), Pay (\d+) life\.$/, line) ->
        [_, mana, life] = match
        cost = [{:pay_life, String.to_integer(life)}, {:pay_mana, mana_cost(mana)}]
        {Map.put(card, :ward, {:action, cost}), spell_text, tokens}

      # 508.1c: "~ can't attack or block unless you have max speed" is read with the statics.
      # 613.1d: "During turns other than yours, ~ is an artifact creature."
      line == "During turns other than yours, ~ is an artifact creature." ->
        line("As long as it's not your turn, ~ is an artifact creature.", spell?, acc)

      # 122.1: "Each other Vehicle and creature you control enters with an additional +1/+1 counter on
      # it if its mana value is 4 or less. Otherwise, it enters with three additional ...".
      match =
          Regex.run(
            ~r/^(Each other .+ you control) enters with an additional (\S+) counter on it if its mana value is (\d+) or less\. Otherwise, it enters with (\w+) additional \2 counters on it\.$/,
            line
          ) ->
        [_, what, kind, n, more] = match
        what = String.replace(what, " Vehicle and creature ", " creature or Vehicle ")
        {what_kind, filters} = requirement(what, [:each])
        kind = counter_kind(kind)
        n = String.to_integer(n)

        others = [
          {{what_kind, filters ++ [{:max_mana_value, n}]}, %{kind => 1}},
          {{what_kind, filters ++ [{:min_mana_value, n + 1}]}, %{kind => number(more)}}
        ]

        {add(card, :others_enter_with, others), spell_text, tokens}

      # "... by paying 2 life and sacrificing an artifact or creature in addition to ...".
      match =
          Regex.run(
            ~r/^You may cast ~ from your graveyard by paying (\d+) life and sacrificing (an? .+) in addition to paying its other costs\.$/,
            line
          ) ->
        [_, life, what] = match
        extra = [{:life, String.to_integer(life)} | cost("Sacrifice " <> what)]

        {card
         |> Map.update(:from_graveyard_with, [:normal], &[:normal | &1])
         |> Map.put(:from_graveyard_costs, extra), spell_text, tokens}

      # 702.122a: "~ crews Vehicles as though its power were 2 greater."
      match =
          Regex.run(~r/^~ crews Vehicles as though its power were (\d+) greater\.$/, line) ->
        bonus = {:crew_power, String.to_integer(Enum.at(match, 1))}
        {add(card, :keywords, [bonus]), spell_text, tokens}

      # 614.1a: "If you would gain life, you gain that much life plus 1 instead", "..., you
      # gain twice that much life instead", "..., you gain 1 life plus that much life instead".
      match =
          Regex.run(
            ~r/^If (you|an opponent) would gain life, (?:you|that player) gains? (?:that much life plus (\w+)|(\w+) life plus that much life|(twice) that much life) instead\.$/,
            line
          ) ->
        [_, whose | change] = match

        change =
          case Enum.reject(change, &(&1 == "")) do
            ["twice"] -> {:times, 2}
            [n] -> {:plus, number(n)}
          end

        replacement = %{
          event: :gain_life,
          whose: if(whose == "you", do: :you, else: :opponent),
          change: change
        }

        {Map.update(card, :replacements, [replacement], &(&1 ++ [replacement])), spell_text,
         tokens}

      # 113.6: what its controller has while it's on the battlefield, "You have hexproof",
      # "You can't lose the game and your opponents can't win the game" (`player_has`).
      has = player_has(line) ->
        {add(card, :player_has, has), spell_text, tokens}

      # 614.1a: "If ~ would be put into a graveyard from anywhere, reveal ~ and shuffle it
      # into its owner's library instead."
      line ==
          "If ~ would be put into a graveyard from anywhere, reveal ~ and shuffle it into its owner's library instead." ->
        {Map.put(card, :graveyard_to_library, true), spell_text, tokens}

      # 604.3, 105.2: a characteristic-defining ability of its colour.
      line == "~ is all colors." ->
        {Map.put(card, :colours, [:W, :U, :B, :R, :G]), spell_text, tokens}

      # 614.1a: "If a creature dealt damage this turn by a source you controlled would die, exile
      # it instead."
      match = Regex.run(~r/^If (an? .+) would die, exile it instead\.$/, line) ->
        dying = requirement(Enum.at(match, 1), [:a])
        {add(card, :dying_exiled, [dying]), spell_text, tokens}

      # 614.1a: "If this permanent would leave the battlefield, exile it instead of putting it
      # anywhere else."
      line ==
          "If ~ would leave the battlefield, exile it instead of putting it anywhere else." ->
        {add(card, :keywords, [:exiled_if_it_leaves]), spell_text, tokens}

      # 614.1a: "If a nontoken creature would enter and it wasn't cast, exile it instead."
      line == "If a nontoken creature would enter and it wasn't cast, exile it instead." ->
        {Map.put(card, :uncast_exiled, true), spell_text, tokens}

      # 614.1a: "If a card would be put into an opponent's graveyard from anywhere, [instead]
      # exile it [with a void counter on it] [instead]."
      match =
          Regex.run(
            ~r/^If a card would be put into (a|an opponent's) graveyard from anywhere, (?:instead )?exile it(?: with an? (\w+) counter on it)?(?: instead)?\.$/,
            line
          ) ->
        [_, whose | counter] = match

        exiled = %{
          whose: if(whose == "a", do: :any, else: :opponent),
          counters: for(k <- counter, k != "", into: %{}, do: {counter_kind(k), 1})
        }

        {Map.put(card, :graveyard_exiled, exiled), spell_text, tokens}

      # 118.9a: "You may cast spells from your hand without paying their mana costs."
      line == "You may cast spells from your hand without paying their mana costs." ->
        {add(card, :free_casts, [:hand]), spell_text, tokens}

      # "You may cast spells with mana value less than or equal to the number of creatures you
      # control from your hand without paying their mana costs.": only those.
      match =
          Regex.run(
            ~r/^You may cast spells with mana value less than or equal to (.+) from your hand without paying their mana costs\.$/,
            line
          ) ->
        most = {:max_mana_value, amount(Enum.at(match, 1))}
        {add(card, :free_casts, [{:hand, most}]), spell_text, tokens}

      # 118.9a: "You may cast Dragon spells without paying their mana costs.": from the hand, as only
      # another ability lets them be cast from elsewhere.
      match = Regex.run(~r/^You may cast (.+ spells) without paying their mana costs\.$/, line) ->
        filters = spells_said(Enum.at(match, 1), line)
        {add(card, :free_casts, [{:hand, {:spell, filters}}]), spell_text, tokens}

      # 103.6a: "If this card is in your opening hand, you may begin the game with it on the
      # battlefield."
      line ==
        "If ~ is in your opening hand, you may begin the game with it on the battlefield." or
          line ==
            "If ~ is in your opening hand, you may begin the game with ~ on the battlefield." ->
        {Map.put(card, :begins_on_battlefield, true), spell_text, tokens}

      # 601.2g-h: "You can't spend mana to cast this spell" (convoke and delve can pay).
      line == "You can't spend mana to cast ~." ->
        {add(card, :keywords, [:no_mana_to_cast]), spell_text, tokens}

      # 101.2, 701.6: "~ can't be countered."; no effect can counter the spell.
      line in ["~ can't be countered.", "This spell can't be countered."] ->
        {add(card, :keywords, [:cant_be_countered]), spell_text, tokens}

      # 305.1: "You may play lands from your graveyard" (still counting as land plays).
      line == "You may play lands from your graveyard." ->
        {Map.put(card, :lands_from_graveyard, true), spell_text, tokens}

      line == "You may play lands from the top of your library." ->
        {Map.put(card, :lands_from_library_top, true), spell_text, tokens}

      line ==
          "During your turn, you may activate equip abilities any time you could cast an instant." ->
        {Map.put(card, :equip_at_instant, true), spell_text, tokens}

      # 606.3: "As long as ~ entered this turn, you may activate ~'s loyalty abilities any time
      # you could cast an instant."
      match =
          Regex.run(
            ~r/^As long as (.+), you may activate ~'s loyalty abilities any time you could cast an instant\.$/,
            line
          ) ->
        {Map.put(card, :loyalty_at_instant, condition(Enum.at(match, 1))), spell_text, tokens}

      line ==
          "You may pay {0} rather than pay the equip cost of the first equip ability you activate during each of your turns." ->
        {Map.put(card, :first_equip_free, true), spell_text, tokens}

      # (In any turn.)
      line ==
          "You may pay {0} rather than pay the equip cost of the first equip ability you activate each turn." ->
        {Map.put(card, :first_equip_free, :any_turn), spell_text, tokens}

      line == "You may look at the top card of your library any time." ->
        {Map.put(card, :looks_at_top, true), spell_text, tokens}

      # "You may cast artifact spells and colorless spells from the top of your library.": a
      # spell of any of the kinds, each read as a spell requirement.
      match = Regex.run(~r/^You may cast (.+) from the top of your library\.$/, line) ->
        kinds =
          for kind <- String.split(Enum.at(match, 1), " and ") do
            with {:ok, object, []} <- Object.parse(Lexer.lex(kind)),
                 {:ok, {:spell, filters}} <- Object.requirement(object) do
              filters
            else
              _ -> throw({:unsupported, line})
            end
          end

        {Map.put(card, :cast_from_top, Enum.map(kinds, &{&1, []})), spell_text, tokens}

      # "Once during each of your turns, you may cast an artifact spell from the top of your
      # library.": `:once` (`Object.permission_used`).
      match =
          Regex.run(
            ~r/^Once during each of your turns, you may cast (an? .+ spell) from the top of your library\.$/,
            line
          ) ->
        {:spell, filters} = requirement(Enum.at(match, 1), [:a])
        {Map.put(card, :cast_from_top, [{filters, [], :once}]), spell_text, tokens}

      # 601.3: "You may cast spells from the top of your library by sacrificing a nonland
      # permanent in addition to paying their other costs.": an additional cost of casting
      # from there (`Card.cast_from_top`).
      match =
          Regex.run(
            ~r/^You may cast spells from the top of your library by (sacrificing .+) in addition to paying their other costs\.$/,
            line
          ) ->
        extra = cost(String.replace_prefix(Enum.at(match, 1), "sacrificing", "Sacrifice"))
        {Map.put(card, :cast_from_top, [{[], extra}]), spell_text, tokens}

      # 604.1: "As long as ~ is attached to a creature, you may play lands and cast spells from
      # the top of your library": while the condition holds (`Card.while`).
      match =
          Regex.run(
            ~r/^As long as ([^,]+), (you may (?:play lands and )?cast .+ from the top of your library|you may cast the exiled card.*|you may play an additional land on each of your turns|you may pay \{0\} rather than pay the equip cost of the first equip ability you activate each turn|your opponents can't cast .+)\.$/,
            line
          ) ->
        [_, condition, may] = match
        {said, [], %{}} = line(upper_first(may) <> ".", false, {%{}, [], %{}})
        while = Map.new(said, fn {field, _} -> {field, condition(condition)} end)

        {card |> Map.merge(said) |> Map.update(:while, while, &Map.merge(&1, while)), spell_text,
         tokens}

      # 118.9: "You may play lands and cast spells from the top of your library. If you cast a
      # spell this way, pay life equal to its mana value rather than pay its mana cost."
      match =
          Regex.run(
            ~r/^You may play lands and cast spells from the top of your library\.( If you cast a spell this way, pay life equal to its mana value rather than pay its mana cost\.)?$/,
            line
          ) ->
        extra = if match?([_, _], match), do: :life_instead, else: []

        {Map.merge(card, %{lands_from_library_top: true, cast_from_top: [{[], extra}]}),
         spell_text, tokens}

      # "You may play lands and cast Bird spells from the top of your library.": both.
      match =
          Regex.run(~r/^You may play lands and (cast .+ from the top of your library\.)$/, line) ->
        {said, [], %{}} = line("You may " <> Enum.at(match, 1), false, {%{}, [], %{}})
        {card |> Map.merge(said) |> Map.put(:lands_from_library_top, true), spell_text, tokens}

      # 401.5: "Play with the top card of your library revealed."
      line == "Play with the top card of your library revealed." ->
        {Map.put(card, :top_revealed, true), spell_text, tokens}

      # 702.174a: "Gift a card": the opponent draws it as the spell resolves, if promised.
      line == "Gift a card" ->
        card = Map.put(card, :gift, true)
        {if(spell?, do: card, else: permanent_gift(card)), spell_text, tokens}

      # "Gift a Treasure": they create it.
      line == "Gift a Treasure" ->
        {Map.put(card, :gift, :treasure), spell_text, tokens}

      # "Gift a Food", "Gift a tapped Fish" (a 1/1 blue one).
      match = Regex.run(~r/^Gift a (Food|tapped Fish)$/, line) ->
        said = %{"Food" => "Food token", "tapped Fish" => "tapped 1/1 blue Fish creature token"}
        made = effect("create a #{said[Enum.at(match, 1)]}")
        [gift] = made.effects
        gift = {:token, Tuple.append(gift, :each_opponent)}

        {card, spell_text, tokens} =
          {Map.put(card, :gift, gift), spell_text, Map.merge(tokens, made.tokens)}

        if spell?,
          do: {card, spell_text, tokens},
          else: {permanent_gift(card), spell_text, tokens}

      # 701.57a: "{2}, Forage: ...": an ability for each way to forage.
      match = Regex.run(~r/^((?:[^":]+, )?)Forage: (.+)$/, line) ->
        [_, before, text] = match
        acc = line("#{before}Forage with Food: #{text}", spell?, acc)
        line("#{before}Forage with cards: #{text}", spell?, acc)

      # "As an additional cost to cast this spell, forage or pay {B}."
      match =
          Regex.run(~r/^As an additional cost to cast ~, forage or pay ((?:\{[^}]+\})+)\.$/, line) ->
        ways = [cost("Forage with cards"), cost("Forage with Food"), cost(Enum.at(match, 1))]
        {Map.put(card, :additional_either, ways), spell_text, tokens}

      # Teamwork N: "As an additional cost to cast this spell, you may tap any number of
      # creatures you control with total power N or more." Paid, it has its other effects.
      match = Regex.run(~r/^Teamwork (\d+)$/, line) ->
        cost = {:teamwork, String.to_integer(Enum.at(match, 1))}

        {Map.merge(card, %{additional_either: [[cost], []], additional_kicks: :teamwork}),
         spell_text, tokens}

      # 702.166a: bargain.
      line == "Bargain" ->
        {Map.put(card, :bargain, true), spell_text, tokens}

      # 601.2b: "choose a creature you control or reveal a creature card from your hand",
      # what's chosen kept on the spell (`chosen`).
      line ==
          "As an additional cost to cast ~, choose a creature you control or reveal a creature card from your hand." ->
        {add(card, :additional_costs, [{:choose_a, :creature_or_creature_card}]), spell_text,
         tokens}

      # 702.185c.
      line ==
          "As an additional cost to cast ~, choose a creature you control or a warped creature card you own in exile." ->
        {add(card, :additional_costs, [{:choose_a, :creature_or_warped_card}]), spell_text,
         tokens}

      # 101.2, 601.3: "Each player can't cast more than one noncreature spell each turn."
      match =
          Regex.run(
            ~r/^Each player can't cast more than #{@number} (.*spell)s? each turn\.$/,
            line
          ) ->
        [_, n, spell] = match
        limit = {number(n), spell_filters("a " <> spell, line)}
        {add(card, :cast_limit, [limit]), spell_text, tokens}

      # 601.2b: "As an additional cost to cast this spell, sacrifice a creature or pay
      # {3}{B}.": one of two costs, the caster's choice (`Card.additional_either`).
      match =
          Regex.run(
            ~r/^As an additional cost to cast ~, ((?:sacrifice|discard|tap|behold|blight|exile) .+?) or (?:pay ((?:\{[^}]+\})+|\d+ life)|(discard .+?))\.$/,
            line
          ) ->
        {first, second} =
          case match do
            [_, first, "", discard] -> {first, upper_first(discard)}
            [_, first, "{" <> _ = mana] -> {first, mana}
            [_, first, life] -> {first, "Pay " <> life}
          end

        first = String.capitalize(String.first(first)) <> String.slice(first, 1..-1//1)
        {Map.put(card, :additional_either, [cost(first), cost(second)]), spell_text, tokens}

      # "... pay {4} or sacrifice an artifact or creature", "... pay 5 life or pay {2}": either cost.
      match =
          Regex.run(
            ~r/^As an additional cost to cast ~, (pay [^,]+?) or ((?:pay|sacrifice|discard) [^,]+)\.$/,
            line
          ) ->
        [_, first, second] = match

        {Map.put(card, :additional_either, [said_cost(first), said_cost(second)]), spell_text,
         tokens}

      # 601.2b: "you may sacrifice one or more creatures. When you do, copy this spell for
      # each creature sacrificed this way": an optional number of sacrifices, a copy for each.
      match =
          Regex.run(
            ~r/^As an additional cost to cast ~, you may sacrifice one or more (\w+)s\. When you do, copy ~ for each \w+ sacrificed this way\.$/,
            line
          ) ->
        requirement = sacrifice_requirement("a " <> Enum.at(match, 1))
        {Map.put(card, :sacrifice_copies, requirement), spell_text, tokens}

      # 701.67: "As an additional cost to cast this spell, waterbend {5}.": as much more mana, which
      # artifacts and creatures may be tapped for; `keep`, what's generic of its mana cost, may not.
      match =
          Regex.run(~r/^As an additional cost to cast ~, waterbend (\{(?:\d+|X)\})\.$/, line) ->
        mana = mana_cost(Enum.at(match, 1))
        keep = Enum.sum(for n <- card.mana_cost, is_integer(n), do: n)

        {card
         |> add(:additional_costs, [{:mana, mana}])
         |> Map.put(:waterbend, %{mana: mana, keep: keep}), spell_text, tokens}

      # "As an additional cost to cast this spell, you may waterbend {6}.": generic mana
      # that artifacts and creatures you control may be tapped to pay, one for each {1}.
      match =
          Regex.run(
            ~r/^As an additional cost to cast ~, you may waterbend ((?:\{\d+\})+)\.$/,
            line
          ) ->
        {:ok, requirement} =
          with {:ok, object} <- Object.read("an artifact or creature you control"),
               do: Object.requirement(object)

        waterbend = %{mana: mana_cost(Enum.at(match, 1)), tap: requirement}
        {Map.put(card, :waterbend, waterbend), spell_text, tokens}

      # 601.2b: "As an additional cost to cast this spell, you may exile any number of green
      # cards from your hand. This spell costs {2} less to cast for each card exiled this way.",
      # "... tap any number of untapped creatures you control. ...": a cost paid any number of
      # times, each making the spell cost less (`Card.additional_each`).
      match =
          Regex.run(
            ~r/^As an additional cost to cast ~, you may (exile|tap|sacrifice) any number of (?:(.+) cards from your hand|(untapped .+|non\w+ permanents))\. ~ costs \{(\d+)\} less to cast for each \w+ (exiled|tapped|sacrificed) this way\.$/,
            line
          ) ->
        {part, n} =
          case match do
            [_, "exile", colour, "", n, "exiled"] ->
              {{:exile_a, {:hand, known(@colours, colour, "colour")}}, n}

            [_, how, "", permanents, n, done]
            when {how, done} in [{"tap", "tapped"}, {"sacrifice", "sacrificed"}] ->
              with {:ok, %Object{plural: true} = object} <- Object.read(permanents),
                   {:ok, requirement} <- Object.requirement(object) do
                {{if(how == "tap", do: :tap_a, else: :sacrifice_a), requirement}, n}
              else
                _ -> throw({:unsupported, line})
              end

            _ ->
              throw({:unsupported, line})
          end

        each = %{cost: part, less: String.to_integer(n)}
        {Map.put(card, :additional_each, each), spell_text, tokens}

      # 601.2b, 701.68a: "As an additional cost to cast this spell, blight X. X can't be greater than
      # the greatest toughness among creatures you control."
      line ==
          "As an additional cost to cast ~, blight X. X can't be greater than the greatest toughness among creatures you control." ->
        {add(card, :additional_costs, [{:blight_x}]), spell_text, tokens}

      # 601.2b: "As an additional cost to cast this spell, you may sacrifice an artifact.": the
      # cost or nothing, the caster's choice.
      match =
          Regex.run(
            ~r/^As an additional cost to cast ~, you may ((?:sacrifice|discard|pay|return|exile|tap|behold) an? [^.]+|blight \d+)\.$/,
            line
          ) ->
        {Map.put(card, :additional_either, [said_cost(Enum.at(match, 1)), []]), spell_text,
         tokens}

      # 601.2b: "As an additional cost to cast this spell, sacrifice a creature." (or discard
      # a card, pay life ...): any cost the cost grammar reads.
      match =
          Regex.run(
            ~r/^As an additional cost to cast ~, ((?:sacrifice|discard|pay|return|exile|behold|tap) .+)\.$/,
            line
          ) ->
        {add(card, :additional_costs, said_cost(Enum.at(match, 1))), spell_text, tokens}

      # A restriction on the creature itself, kept with its keywords (`Doppelgang.Combat`).
      line in [
        "~ can't block.",
        "~ can't attack.",
        "~ can't attack or block.",
        "~ must be blocked if able."
      ] ->
        restrictions =
          restrictions(line |> String.replace_prefix("~ ", "") |> String.trim_trailing("."))

        {Map.update(card, :keywords, restrictions, &(&1 ++ restrictions)), spell_text, tokens}

      # 601.3: "Cast this spell only before the combat damage step", "... during the declare
      # blockers step".
      match = Regex.run(~r/^Cast ~ only (before|during) the (.+) step\.$/, line) ->
        [_, when_, step] = match
        step = known(@cast_steps, step, "step")
        when_ = if when_ == "before", do: :before, else: :during
        {Map.put(card, :cast_only, {when_, step}), spell_text, tokens}

      # 601.3e: "You may cast ~ as though it had flash if you control a Human."
      match =
          Regex.run(~r/^If ([^,]+), you may cast ~ as though it had flash\.$/, line) ||
            Regex.run(~r/^You may cast ~ as though it had flash if (.+)\.$/, line) ->
        {Map.put(card, :flash_if, condition(Enum.at(match, 1))), spell_text, tokens}

      # 702.8a: "Creature cards you own that aren't on the battlefield have flash": wherever
      # you may cast them from, any time you could cast an instant.
      line == "Creature cards you own that aren't on the battlefield have flash." ->
        kinds = as_with_flash("you may cast creature spells as though they had flash.")
        {add(card, :flash_for, kinds), spell_text, tokens}

      # 601.3: "You can't cast this spell unless there are seven or more cards in your
      # graveyard" (`cast_only: {:if, condition}`).
      match = Regex.run(~r/^You can't cast ~ unless (.+)\.$/, line) ->
        case Conditions.read(Enum.at(match, 1)) do
          {:ok, condition} -> {Map.put(card, :cast_only, {:if, condition}), spell_text, tokens}
          _ -> throw({:unsupported, line})
        end

      # "As long as an opponent has cast a spell this turn, you may cast spells as though they
      # had flash."
      (match =
         Regex.run(
           ~r/^As long as (.+), (you may cast (?:.+ )?spells as though they had flash)\.$/,
           line
         )) &&
          as_with_flash(Enum.at(match, 2)) ->
        [_, condition, flash] = match
        condition = condition(condition)

        {card
         |> add(:flash_for, as_with_flash(flash))
         |> Map.update(:while, %{flash_for: condition}, &Map.put(&1, :flash_for, condition)),
         spell_text, tokens}

      # 601.3e, 702.8d: "You may cast sorcery spells and Dragon spells as though they had
      # flash", "... green creature spells ...".
      kinds = as_with_flash(String.replace_prefix(line, "You may ", "you may ")) ->
        {add(card, :flash_for, kinds), spell_text, tokens}

      # 509.1b: "This creature can block only creatures with flying."
      match = Regex.run(~r/^~ can block only creatures with (\w+)\.$/, line) ->
        keyword = known(@keyword_atoms, Enum.at(match, 1), "keyword")
        {add(card, :keywords, [{:blocks_only, keyword}]), spell_text, tokens}

      # 702.84a: unearth, an ability that works only from the graveyard, as a sorcery.
      match = Regex.run(~r/^Unearth ((?:\{[^}]+\})+)$/, line) ->
        ability = %{
          kind: :activated,
          cost: [{:mana, mana_cost(Enum.at(match, 1))}],
          targets: [],
          effects: [{:unearth}],
          sorcery: true
        }

        {add(card, :graveyard_abilities, [ability]), spell_text, tokens}

      # 509.1b: "This token can't block or be blocked by non-Spirit creatures."
      match = Regex.run(~r/^~ can't block or be blocked by non-(\w+) creatures\.$/, line) ->
        subtype = known(@subtypes, String.downcase(Enum.at(match, 1)), "subtype")
        others = {:not, {:subtype, subtype}}

        {add(card, :keywords, [{:cant_block_quality, others}, {:cant_be_blocked_by, others}]),
         spell_text, tokens}

      # Evasion and attack requirements, kept with its keywords (`Doppelgang.Combat`).
      # 601.2f: what it costs their controller to equip this creature.
      match =
          Regex.run(
            ~r/^Equip abilities you activate that target ~ cost \{(\d+)\} less to activate\.$/,
            line
          ) ->
        {Map.put(card, :equipped_for_less, String.to_integer(Enum.at(match, 1))), spell_text,
         tokens}

      line ==
          "The first creature spell you cast each turn costs {2} less to cast and can be cast as though it had flash." ->
        {card, spell_text, tokens} =
          line("The first creature spell you cast each turn costs {2} less to cast.", spell?, acc)

        {add(card, :flash_for, [{:first_each_turn, :creature}]), spell_text, tokens}

      line == "~ can't be blocked by tokens." ->
        {add(card, :keywords, [{:cant_be_blocked_by, :tokens}]), spell_text, tokens}

      # 502.3: "~ doesn't untap during your untap step unless ...".
      match = Regex.run(~r/^~ doesn't untap during your untap step unless (.+)\.$/, line) ->
        static = %{
          affects: :self,
          condition: {:not, condition(Enum.at(match, 1))},
          power: 0,
          toughness: 0,
          keywords: [:doesnt_untap]
        }

        {add(card, :statics, [static]), spell_text, tokens}

      # 702.6: an equip cost with life in it.
      match = Regex.run(~r/^Equip—(.+)\.$/, line) ->
        equip = %{
          kind: :activated,
          cost: cost(Enum.at(match, 1)),
          targets: [{:creature, [{:controller, :you}]}],
          effects: [{:attach, 0}],
          sorcery: true,
          equip: true
        }

        {add(card, :abilities, [equip]), spell_text, tokens}

      # 702.6e: "Equip Wizard {1}".
      match = Regex.run(~r/^Equip ([A-Z]\w+) ((?:\{[^}]+\})+)$/, line) ->
        [_, type, cost] = match
        subtype = known(@subtypes, String.downcase(type), "subtype")

        equip = %{
          kind: :activated,
          cost: [{:mana, mana_cost(cost)}],
          targets: [{:creature, [{:subtype, subtype}, {:controller, :you}]}],
          effects: [{:attach, 0}],
          sorcery: true,
          equip: true
        }

        {add(card, :abilities, [equip]), spell_text, tokens}

      # 601.2f: "... cost {X} less to cast, where X is equipped creature's power" (`per`).
      line ==
          "Instant and sorcery spells you cast cost {X} less to cast, where X is equipped creature's power." ->
        change = %{
          who: :you,
          of: [{:types, [:instant, :sorcery]}],
          n: -1,
          per: :host_power,
          first: false,
          from: nil,
          mana: nil,
          targets: nil
        }

        {add(card, :spell_costs, [change]), spell_text, tokens}

      match = Regex.run(~r/^~ can't be blocked by (artifact|enchantment) creatures\.$/, line) ->
        type = known(@types, Enum.at(match, 1), "card type")
        {add(card, :keywords, [{:cant_be_blocked_by, {:type, type}}]), spell_text, tokens}

      # 115.4, 113.7: "~ can't be the target of abilities from artifact sources your opponents
      # control."
      match =
          Regex.run(
            ~r/^~ can't be the target of abilities from (\w+) sources your opponents control\.$/,
            line
          ) ->
        type = known(@types, Enum.at(match, 1), "card type")
        {add(card, :keywords, [{:no_abilities_from, type}]), spell_text, tokens}

      match = Regex.run(~r/^(Equip (?:\{[^}]+\})+)\.$/, line) ->
        line(Enum.at(match, 1), spell?, acc)

      match = Regex.run(~r/^~ can't be blocked by (\w+?)(?: creatures)?\.$/, line) ->
        quality = quality(String.downcase(Enum.at(match, 1))) || throw({:unsupported, line})
        {add(card, :keywords, [{:cant_be_blocked_by, quality}]), spell_text, tokens}

      # 506.5.
      line == "~ can't attack alone." ->
        {add(card, :keywords, [:cant_attack_alone]), spell_text, tokens}

      # 508.1c, 509.1b.
      line == "~ can't attack or block alone." ->
        {add(card, :keywords, [:cant_attack_alone, :cant_block_alone]), spell_text, tokens}

      # 509.1b: "~ can't be blocked except by creatures with flying or reach."
      match =
          Regex.run(~r/^~ can't be blocked except by creatures with (\w+)(?: or (\w+))?\.$/, line) ->
        {add(card, :keywords, [{:only_blocked_by, has_keywords([Enum.join(tl(match), ", and ")])}]),
         spell_text, tokens}

      match = Regex.run(~r/^~ (can't be blocked by creatures with power .+)\.$/, line) ->
        {add(card, :keywords, restrictions(Enum.at(match, 1))), spell_text, tokens}

      # 615: "Prevent all combat damage that would be dealt to this creature."
      line == "Prevent all combat damage that would be dealt to ~." ->
        {add(card, :keywords, [:no_combat_damage_to]), spell_text, tokens}

      # 615.1a: a static prevention effect on other permanents, "Prevent all noncombat
      # damage that would be dealt to other creatures you control" (`Doppelgang.Damage`).
      match =
          Regex.run(
            ~r/^Prevent all (?:(combat|noncombat) )?damage that would be dealt to (.+)\.$/,
            line
          ) ->
        [_, damage, object] = match

        damage =
          known(%{"" => :any, "combat" => :combat, "noncombat" => :noncombat}, damage, "damage")

        to = if object == "~", do: :self, else: requirement(object, [nil, :each])
        prevents = %{damage: damage, to: to}
        {add(card, :prevents, [prevents]), spell_text, tokens}

      # 604.3, 613.4a: a characteristic-defining ability, "~'s power is equal to your
      # devotion to red", "~'s power and toughness are each equal to the number of
      # artifacts you control" (`Doppelgang.Characteristics`).
      match =
          Regex.run(
            ~r/^~'s (power|power and toughness) (?:is|are each) equal to (.+?)(?: and its toughness is equal to that number plus (\d+))?\.$/,
            line
          ) ->
        [_, which, amount | more] = match

        # Only amounts `Doppelgang.Characteristics` counts without asking what statics do.
        amount =
          case amount(amount) do
            {:devotion, _} = amount ->
              amount

            {:opponents_graveyard_cards, _} = amount ->
              amount

            {:card_types_among, _} = amount ->
              amount

            {:count, {:permanent, [{:types, _}, {:controller, :you}]}} = amount ->
              amount

            {:count, {:creature, [{:controller, :you}]}} = amount ->
              amount

            {:count, {:creature, [{:supertype, _}, {:controller, :you}]}} = amount ->
              amount

            {:count, {:permanent, [{:subtype, _}, {:controller, :you}]}} = amount ->
              amount

            {:graveyard_cards, types} = amount when is_list(types) or types == :any ->
              amount

            {:exile_and_graveyard_cards, _} = amount ->
              amount

            {:exile_cards, _} = amount ->
              amount

            {:colours_among, {:permanent, [{:controller, :you}]}} = amount ->
              amount

            {:basic_land_types, :you} = amount ->
              amount

            {:different_names, {:permanent, [{:types, _}, {:controller, :you}]}} = amount ->
              amount

            {:graveyard_matching, _} = amount ->
              amount

            {:greatest_mana_value, {:permanent, [{:controller, :you}]}} = amount ->
              amount

            {:greatest_mana_value, {:permanent, [{:types, _}, {:controller, :you}]}} = amount ->
              amount

            {:counters_among, _, {:permanent, [{:types, _}, {:controller, :you}]}} = amount ->
              amount

            {:count, {:creature, [{:types, _}, {:controller, :you}]}} = amount ->
              amount

            _ ->
              throw({:unsupported, line})
          end

        cda =
          case {which, more} do
            {"power", []} -> %{power: amount}
            {"power", [n]} -> %{power: amount, toughness: {:plus, String.to_integer(n), amount}}
            {_, []} -> %{power: amount, toughness: amount}
          end

        {Map.put(card, :cda, cda), spell_text, tokens}

      # 510.1a: "If ~'s power is negative, it assigns combat damage as though its power were
      # positive" (`Doppelgang.Combat`).
      Regex.match?(
        ~r/^If ~'s power is negative, (?:it|~) assigns combat damage as though (?:its|~'s) power were positive\.$/,
        line
      ) ->
        {add(card, :keywords, [:assigns_negative_power]), spell_text, tokens}

      # 509.1b: "Creatures with power less than ~'s power can't block it."
      line == "Creatures with power less than ~'s power can't block it." ->
        {add(card, :keywords, [:not_blocked_by_weaker]), spell_text, tokens}

      # 701.21a: "During your end step, Warrior tokens you control have "This token can't be
      # sacrificed.""
      match =
          Regex.run(
            ~r/^During your end step, (.+ you control) have "~ can't be sacrificed\."$/,
            line
          ) ->
        static = %{
          affects: {:matching, subjects(Enum.at(match, 1), line)},
          condition: {:all_of, [:your_turn, :end_step]},
          power: 0,
          toughness: 0,
          keywords: [:cant_be_sacrificed]
        }

        {add(card, :statics, [static]), spell_text, tokens}

      # 702.118b: skulk, said in words.
      line == "~ can't be blocked by creatures with greater power." ->
        {add(card, :keywords, [:skulk]), spell_text, tokens}

      line == "~ can't be blocked." ->
        {add(card, :keywords, [:unblockable]), spell_text, tokens}

      line == "~ attacks each combat if able." ->
        {add(card, :keywords, [:attacks_each_combat]), spell_text, tokens}

      # 702.86a: annihilator, "whenever this creature attacks, defending player sacrifices
      # N permanents".
      match = Regex.run(~r/^Annihilator (\d+)$/, line) ->
        n = String.to_integer(Enum.at(match, 1))
        sacrifice = {:sacrifice_n, n, :permanent, :each_opponent}
        {add(card, :triggers, [trigger(on("~ attacks"), [], [sacrifice])]), spell_text, tokens}

      # 702.122a: crew N, "tap any number of untapped creatures you control with total power
      # N or more: this Vehicle becomes an artifact creature until end of turn" (keeping its
      # other types, 205.1b).
      match = Regex.run(~r/^Crew (\d+)$/, line) ->
        crew = %{
          kind: :activated,
          cost: [{:crew, String.to_integer(Enum.at(match, 1))}],
          targets: [],
          effects: [{:become, %{add_types: [:artifact, :creature]}, :source}]
        }

        {add(card, :abilities, [crew]), spell_text, tokens}

      # 702.171a: saddle N, "tap any number of other untapped creatures you control with
      # total power N or more: this permanent becomes saddled until end of turn. Saddle only
      # as a sorcery." (The same cost as crew's.)
      match = Regex.run(~r/^Saddle (\d+)$/, line) ->
        saddle = %{
          kind: :activated,
          cost: [{:crew, String.to_integer(Enum.at(match, 1))}],
          targets: [],
          effects: [{:saddle}],
          sorcery: true
        }

        {add(card, :abilities, [saddle]), spell_text, tokens}

      # 702.184a: station, "tap another creature you control: put charge counters equal to
      # its power on this permanent. Station only as a sorcery."
      line == "Station" ->
        station = %{
          kind: :activated,
          cost: [{:tap_a, requirement("another target creature you control")}],
          targets: [],
          effects: [{:station}],
          sorcery: true
        }

        {add(card, :abilities, [station]), spell_text, tokens}

      # 721.2: a station symbol, "N+ | [abilities]": with N or more charge counters it has
      # those abilities and is an artifact creature.
      match = Regex.run(~r/^(\d+)\+ \| (.+)$/, line) ->
        [_, n, abilities] = match

        condition = {:counters_at_least, :charge, String.to_integer(n)}

        # It has its power and toughness, and is a creature, at the last of them (721.2b); one
        # with no power never is.
        card =
          Map.update(card, :statics, [], fn statics ->
            for static <- statics do
              if match?(%{condition: {:counters_at_least, :charge, _}}, static),
                do: Map.delete(static, :add_types),
                else: static
            end
          end)

        {[static | others], more} =
          if keywords(abilities) != nil,
            do:
              {[
                 Map.merge(static("has " <> String.downcase(abilities)), %{
                   affects: :self,
                   condition: condition
                 })
               ], %{}},
            else: conditional_abilities(upper_first(abilities), condition)

        static =
          if Map.get(card, :power) != nil,
            do: Map.put(static, :add_types, [:creature]),
            else: static

        {add(card, :statics, [static | others]), spell_text, Map.merge(tokens, more)}

      # (Said only of a creature that's face down, so it needs no condition.)
      line == "As long as enchanted creature is face down, it can't be turned face up." ->
        static = %{power: 0, toughness: 0, keywords: [:cant_turn_face_up]}

        {Map.update!(card, :static, &merge_static(&1 || static, static)), spell_text, tokens}

      # A conditional static ability of an Aura on what it enchants.
      match =
          Regex.run(
            ~r/^As long as (enchanted (?:creature|permanent) is a creature|another player controls enchanted creature), it ([^"]+?(?:"[^"]+)?)\.("?)(?: Otherwise, ~ has umbra armor\.)?$/,
            line
          ) ->
        [_, condition, what, quote] = match
        what = what <> closing(quote)

        condition =
          if String.starts_with?(condition, "another"),
            do: {:not, :controlled_by_you},
            else: :creature

        static = Map.merge(static(what), %{affects: :attached, condition: condition})

        # 702.89a: umbra armor, which the Aura has while its controller controls the creature.
        umbra =
          if String.ends_with?(line, "Otherwise, ~ has umbra armor."),
            do: [
              %{
                affects: :self,
                condition: :enchanting_yours,
                power: 0,
                toughness: 0,
                keywords: [:umbra_armor]
              }
            ],
            else: []

        {add(card, :statics, [static | umbra]), spell_text, tokens}

      # 702.32a: fading, "this permanent enters with N fade counters on it. At the beginning
      # of your upkeep, remove a fade counter from it. If you can't, sacrifice it."
      match = Regex.run(~r/^Fading (\d+)$/, line) ->
        n = String.to_integer(Enum.at(match, 1))

        fade =
          trigger({:beginning, :upkeep, %{turn: :you}}, [], [
            {:remove_counter_or_sacrifice, :fade}
          ])

        card = Map.update(card, :enters_with, %{fade: n}, &Map.put(&1, :fade, n))
        {add(card, :triggers, [fade]), spell_text, tokens}

      # 702.73a: changeling, "this object is every creature type", everywhere (604.3).
      line == "Changeling" ->
        {Map.update(card, :subtypes, Words.creature_types(), &every_creature_type/1), spell_text,
         tokens}

      # 702.43a: modular N, "this permanent enters with N +1/+1 counters on it" and "when it's put
      # into a graveyard from the battlefield, you may put a +1/+1 counter on target artifact
      # creature for each +1/+1 counter on this permanent".
      match = Regex.run(~r/^Modular (\d+)$/, line) ->
        n = String.to_integer(Enum.at(match, 1))
        move = [{:put_counters, :p1p1, {:amount, {:source_counters, :p1p1}}, 0}]

        modular =
          trigger(on("~ dies"), [requirement("target artifact creature")], [
            {:may, :you, move, [], []}
          ])

        card = Map.update(card, :enters_with, %{p1p1: n}, &Map.put(&1, :p1p1, n))
        {add(card, :triggers, [modular]), spell_text, tokens}

      # 702.58a: graft N, "this permanent enters with N +1/+1 counters on it" and "whenever another
      # creature enters, if this permanent has a +1/+1 counter on it, you may move a +1/+1 counter
      # from this permanent onto that creature".
      match = Regex.run(~r/^Graft (\d+)$/, line) ->
        n = String.to_integer(Enum.at(match, 1))
        card = Map.update(card, :enters_with, %{p1p1: n}, &Map.put(&1, :p1p1, n))

        graft =
          on("another creature enters")
          |> trigger([], [
            {:may, :you, [{:remove_counters, :p1p1, 1, :source}],
             [{:put_counters, :p1p1, 1, :subject}], []}
          ])
          |> Map.put(:condition, {:counters_at_least, :p1p1, 1})

        {add(card, :triggers, [graft]), spell_text, tokens}

      # 613: "Enchanted creature is a Turtle with base power and toughness 0/1. It can't attack and
      # loses all abilities.": it stays without those it had, whatever it becomes.
      match =
          Regex.run(
            ~r/^Enchanted creature is (an? \w+ with base power and toughness \d+\/\d+)\. It can't attack and loses all abilities\.$/,
            line
          ) ->
        acc = line("Enchanted creature can't attack.", spell?, acc)
        is = Enum.at(match, 1)
        line("Enchanted creature loses all abilities and is #{is}.", spell?, acc)

      # "Enchanted creature is a Citizen with base power and toughness 1/1. It has defender and loses
      # all other abilities."
      match =
          Regex.run(
            ~r/^Enchanted creature is (an? \w+ with base power and toughness \d+\/\d+)\. It has (\w+) and loses all other abilities\.$/,
            line
          ) ->
        [_, is, keyword] = match

        {card, spell_text, tokens} =
          line("Enchanted creature loses all abilities and is #{is}.", spell?, acc)

        {Map.update!(card, :static, &Map.put(&1, :keywords, has_keywords([keyword]))), spell_text,
         tokens}

      # "Whenever an opponent attacks you with two or more creatures, draws their second card each
      # turn, or casts their second spell each turn, ...": an ability for each (603.2).
      match =
          Regex.run(
            ~r/^Whenever an opponent (attacks [^,]+), (draws [^,]+), or (casts [^,]+), (.+)$/,
            line
          ) ->
        [_ | events] = match
        {whens, [then]} = Enum.split(events, 3)

        Enum.reduce(whens, acc, fn event, acc ->
          line("Whenever an opponent #{event}, #{then}", spell?, acc)
        end)

      # "You may play lands and cast Mutant, Ninja, or Turtle spells from the top of your library.
      # If you cast a creature spell this way, that creature enters with an additional +1/+1
      # counter on it."
      match =
          Regex.run(
            ~r/^You may play lands and cast (.+?) spells from the top of your library\. If you cast a creature spell this way, that creature enters with an additional (\S+) counter on it\.$/,
            line
          ) ->
        [_, kinds, counter] = match

        subtypes =
          for kind <- String.split(kinds, ~r/, or |, | or /),
              do: known(@subtypes, String.downcase(kind), "subtype")

        gains = %{enters_with: %{counter_kind(counter) => 1}}
        permission = {[{:subtypes, subtypes}], [], {:gains, gains}}

        {Map.merge(card, %{lands_from_library_top: true, cast_from_top: [permission]}),
         spell_text, tokens}

      # "During your turn, you may cast creature spells with power or toughness 1 or less from your
      # graveyard. If you cast a spell this way, that creature enters with a finality counter on
      # it."
      match =
          Regex.run(
            ~r/^During your turn, you may cast (.+ spells.*) from your graveyard\. If you cast a spell this way, that creature enters with a (\w+) counter on it\.$/,
            line
          ) ->
        [_, spells, counter] = match

        filters =
          with {:ok, %Object{} = object} <- Object.read(spells),
               {:ok, {:spell, filters}} <- Object.requirement(object) do
            filters
          else
            _ -> throw({:unsupported, line})
          end

        permission = %{
          type: {:fits, filters},
          max: nil,
          once: nil,
          gains: %{enters_with: %{counter_kind(counter) => 1}}
        }

        {Map.put(card, :graveyard_casting, permission), spell_text, tokens}

      # 702.72a: champion, "when this permanent enters, sacrifice it unless you exile another
      # [object] you control" and "when this permanent leaves the battlefield, return the exiled
      # card to the battlefield under its owner's control" (607.2k: linked).
      match = Regex.run(~r/^Champion an? (\w+)$/, line) ->
        subtype = known(@subtypes, String.downcase(Enum.at(match, 1)), "subtype")
        another = {:permanent, [:another, {:subtype, subtype}, {:controller, :you}]}
        exile = {:each_chosen, {1, 1}, another, [{:exile, :each}]}

        champion =
          trigger(on("~ enters"), [], [
            {:may, :you, [exile], [{:championed}], [{:sacrifice, :source}]}
          ])

        back = trigger(on("~ leaves the battlefield"), [], [{:return_exiled}])
        {add(card, :triggers, [champion, back]), spell_text, tokens}

      # 702.72b: "when a Faerie is championed with ~".
      match = Regex.run(~r/^When an? \w+ is championed with ~, (.+)$/, line) ->
        inner = effect(Enum.at(match, 1))
        championed = trigger({:championed, :self, %{}}, inner.targets, inner.effects)
        {add(card, :triggers, [championed]), spell_text, Map.merge(tokens, inner.tokens)}

      # 702.79a: persist, "when this permanent dies, if it had no -1/-1 counters on it,
      # return it to the battlefield under its owner's control with a -1/-1 counter on it".
      line == "Persist" ->
        persist =
          on("~ dies")
          |> trigger([], [{:return_card, :source_card, %{tapped: false, counters: %{m1m1: 1}}}])
          |> Map.put(:condition, {:not, {:counters_at_least, :m1m1, 1}})

        {add(card, :triggers, [persist]), spell_text, tokens}

      # 702.45a: bushido N, "whenever this creature blocks or becomes blocked, it gets
      # +N/+N until end of turn".
      match = Regex.run(~r/^Bushido (\d+)$/, line) ->
        n = String.to_integer(Enum.at(match, 1))
        pump = [{:pump, n, n, :source}]

        {add(card, :triggers, [
           trigger(on("~ blocks"), [], pump),
           trigger(on("~ becomes blocked"), [], pump)
         ]), spell_text, tokens}

      # 702.39a: provoke, "whenever this creature attacks, you may have target creature
      # defending player controls untap and block it if able".
      line == "Provoke" ->
        provoke =
          trigger(on("~ attacks"), [{:creature, [{:controller, :opponent}]}], [
            {:may, :you, [{:provoke, 0}], [], []}
          ])

        {add(card, :triggers, [provoke]), spell_text, tokens}

      # 702.100a: evolve, "whenever a creature you control enters, if that creature has
      # greater power or toughness than this creature, put a +1/+1 counter on this
      # creature" (the condition, `:evolve`, compares the two: `Doppelgang.Triggers`).
      line == "Evolve" ->
        evolve =
          on("another creature you control enters")
          |> trigger([], [{:put_counters, :p1p1, 1, :source}])
          |> Map.put(:condition, :evolve)

        {add(card, :triggers, [evolve]), spell_text, tokens}

      # 613.1f: "~ has all activated abilities of creatures you control that don't have the
      # same name as ~" (`Doppelgang.Characteristics.abilities/2`).
      line ==
          "~ has all activated abilities of creatures you control that don't have the same name as ~." ->
        {add(card, :keywords, [:others_activated_abilities]), spell_text, tokens}

      # 514.2: its damage stays (`Doppelgang.Turn.finish_cleanup/1`).
      line == "Damage isn't removed from ~ during cleanup steps." ->
        {add(card, :keywords, [:keeps_damage]), spell_text, tokens}

      # 614.1b: a redirection effect, onto itself (`Doppelgang.Damage`).
      line ==
          "All damage that would be dealt to you and other permanents you control is dealt to ~ instead." ->
        {add(card, :keywords, [:takes_your_damage]), spell_text, tokens}

      # 615.1: a prevention effect on itself, which removes a +1/+1 counter each time.
      line == "If damage would be dealt to ~, prevent that damage. Remove a +1/+1 counter from ~." ->
        {add(card, :keywords, [:phantom]), spell_text, tokens}

      # Coalition Honor Guard: opponents must target a Flagbearer if able (`Doppelgang.Target`).
      line ==
          "While an opponent is choosing targets as part of casting a spell they control or activating an ability they control, that player must choose at least one Flagbearer on the battlefield if able." ->
        {add(card, :keywords, [:flagbearer]), spell_text, tokens}

      # 702.97a: scavenge, from the graveyard as a sorcery: "+1/+1 counters equal to this
      # card's power on target creature".
      match = Regex.run(~r/^Scavenge ((?:\{[^}]+\})+)$/, line) ->
        ability = %{
          kind: :activated,
          cost: [{:mana, mana_cost(Enum.at(match, 1))}, :exile_from_graveyard],
          targets: [:creature],
          effects: [{:put_counters, :p1p1, :card_power, 0}],
          sorcery: true
        }

        {add(card, :graveyard_abilities, [ability]), spell_text, tokens}

      # "Each creature card in your graveyard has scavenge. The scavenge cost is equal to its mana
      # cost." (`Activation.graveyard_abilities/3`).
      line ==
          "Each creature card in your graveyard has scavenge. The scavenge cost is equal to its mana cost." ->
        {Map.put(card, :graveyard_scavenge, {:card_in_your_graveyard, [:creature]}), spell_text,
         tokens}

      # 702.77a: reinforce N, from the hand: "[cost], Discard this card: Put N +1/+1 counters
      # on target creature".
      match = Regex.run(~r/^Reinforce (\d+)—((?:\{[^}]+\})+)$/, line) ->
        [_, n, cost] = match

        ability = %{
          kind: :activated,
          cost: [{:mana, mana_cost(cost)}, :discard],
          targets: [:creature],
          effects: [{:put_counters, :p1p1, String.to_integer(n), 0}]
        }

        {add(card, :hand_abilities, [ability]), spell_text, tokens}

      # 702.156a: ravenous, "this permanent enters with X +1/+1 counters on it" and "when
      # this permanent enters, if X is 5 or more, draw a card".
      line == "Ravenous" ->
        draw =
          trigger(on("~ enters"), [], [{:draw, 1, :you}]) |> Map.put(:condition, {:x_at_least, 5})

        {card |> Map.put(:enters_with, %{p1p1: {:amount, :x}}) |> add(:triggers, [draw]),
         spell_text, tokens}

      # 702.44a: sunburst, "this enters with a +1/+1 counter on it (a charge counter if it
      # isn't a creature) for each color of mana spent to cast it".
      line == "Sunburst" ->
        kind = if :creature in card.types, do: :p1p1, else: :charge

        {Map.put(card, :enters_with, %{kind => {:amount, {:colours_spent, :it}}}), spell_text,
         tokens}

      # Mobilize N: "whenever this creature attacks, create N tapped and attacking 1/1 red
      # Warrior creature tokens. Sacrifice them at the beginning of the next end step."
      match = Regex.run(~r/^Mobilize X, where X is (.+)\.$/, line) ->
        {card, spell_text, tokens} = line("Mobilize 1", spell?, acc)
        amount = {:amount, amount(Enum.at(match, 1))}
        {%{effects: [{:mobilize, 1, token}]} = mobilize, before} = List.pop_at(card.triggers, -1)
        mobilize = %{mobilize | effects: [{:mobilize, amount, token}]}
        {%{card | triggers: before ++ [mobilize]}, spell_text, tokens}

      match = Regex.run(~r/^Mobilize (\d+)$/, line) ->
        made = effect("create a 1/1 red Warrior creature token")
        mobilize = {:mobilize, String.to_integer(Enum.at(match, 1)), made.token}

        {add(card, :triggers, [trigger(on("~ attacks"), [], [mobilize])]), spell_text,
         Map.merge(tokens, made.tokens)}

      # 606: a loyalty ability, "+2: ...", "−3: ...", "0: ..." ("[−1]: ..." in a quoted
      # ability, as Scryfall writes it there). 606.4: its cost is putting on or removing that
      # many loyalty counters; 606.3: it's activated only as a sorcery, and only if none of
      # its permanent's loyalty abilities has been this turn (`Doppelgang.Activation`).
      # "−X: ...": as many as chosen (107.3a).
      match = Regex.run(~r/^\[?([+−-]?)(\d+|(?<=[−-])X)\]?: (.+)$/u, line) ->
        [_, sign, n, text] = match
        n = if n == "X", do: :x, else: String.to_integer(n)

        cost =
          case sign do
            "+" when n > 0 -> [{:put_counters, :loyalty, n}]
            "" when n == 0 -> []
            minus when minus in ["−", "-"] and n > 0 -> [{:remove_counters, :loyalty, n}]
            _ -> throw({:unsupported, line})
          end

        # 605.1a: never a mana ability, whatever it adds.
        {[ability], ability_tokens} = activated_effect(cost, text)
        ability = Map.merge(ability, %{loyalty: true, sorcery: true})
        {add(card, :abilities, [ability]), spell_text, Map.merge(tokens, ability_tokens)}

      # 702.177a: exhaust, an activated ability that can be activated only once (until the
      # permanent becomes a new object).
      match = Regex.run(~r/^Exhaust — (Waterbend )?([^:]+): (.+)$/, line) ->
        [_, waterbend, cost, text] = match
        {abilities, ability_tokens} = activated(cost(cost), text)

        abilities =
          if waterbend == "",
            do: abilities,
            else: for(a <- abilities, do: Map.put(a, :convoke, [:waterbend]))

        # One ability, though a choice of colours is read as an ability for each: they're
        # known by the line, and activating one exhausts them all.
        abilities = for a <- abilities, do: Map.put(a, :exhaust, line)
        {add(card, :abilities, abilities), spell_text, Map.merge(tokens, ability_tokens)}

      # Power-up: "Activate each power-up ability only once. Reduce the cost by its mana cost if it
      # entered this turn." (`Doppelgang.Activation`).
      match = Regex.run(~r/^Power-up — ([^:]+): (.+)$/, line) ->
        [_, cost, text] = match
        {abilities, ability_tokens} = activated(cost(cost), text)
        abilities = for a <- abilities, do: Map.merge(a, %{exhaust: line, power_up: true})
        {add(card, :abilities, abilities), spell_text, Map.merge(tokens, ability_tokens)}

      line ==
          "Each power-up ability of permanents you control can be activated an additional time." ->
        {Map.put(card, :power_up_again, true), spell_text, tokens}

      match =
          Regex.run(~r/^Power-up abilities of (.+) cost \{(\d+)\} less to activate\.$/, line) ->
        [_, objects, n] = match
        of = {:power_up, requirement(objects, [nil])}
        reduction = %{of: of, mana: false, n: String.to_integer(n), least: 0}
        {add(card, :ability_cost_reductions, [reduction]), spell_text, tokens}

      # 602.2b: "{3}, {T}, Sacrifice an artifact or discard a nonland card: ...": the ability for
      # either cost.
      match =
          Regex.run(
            ~r/^([^":]*?)(Sacrifice an? [^,":]+?) or discard (an? [^,":]*card): (.+)$/,
            line
          ) ->
        [_, before, sacrifice, discard, text] = match
        acc = line("#{before}#{sacrifice}: #{text}", spell?, acc)
        line("#{before}Discard #{discard}: #{text}", spell?, acc)

      line ==
          "If a triggered ability of another creature you control of the chosen type triggers, it triggers an additional time." ->
        again = {:source, {:creature, [:another, {:controller, :you}, :chosen_type]}}
        {Map.put(card, :triggers_again, again), spell_text, tokens}

      # 302.6: "You may activate abilities of creatures you control as though those creatures
      # had haste."
      line ==
          "You may activate abilities of creatures you control as though those creatures had haste." ->
        {add(card, :player_has, [:abilities_haste]), spell_text, tokens}

      # "If a creature you control would connive, instead you draw a card, then that creature
      # connives." (614.1a)
      line ==
          "If a creature you control would connive, instead you draw a card, then that creature connives." ->
        {add(card, :player_has, [:draws_before_conniving]), spell_text, tokens}

      line ==
          "If damage would be dealt to ~, instead that damage is dealt, but all other damage already dealt to ~ is healed." ->
        {add(card, :keywords, [:heals_other_damage]), spell_text, tokens}

      # "You and other Heroes you control have hexproof": an ability for each.
      match =
          Regex.run(~r/^As long as (.+), you and (other .+ you control) have hexproof\.$/, line) ->
        [_, condition, others] = match

        {card, spell_text, tokens} =
          line("As long as #{condition}, #{others} have hexproof.", spell?, acc)

        {card
         |> add(:player_has, [:hexproof])
         |> Map.update(
           :while,
           %{player_has: condition(condition)},
           &Map.put(&1, :player_has, condition(condition))
         ), spell_text, tokens}

      # "∞ — [ability]": works once the permanent is harnessed.
      String.starts_with?(line, "∞ — ") ->
        "∞ — " <> ability = line
        {with_it, spell_text, tokens} = line(ability, spell?, acc)

        case Enum.split(with_it.triggers, length(Map.get(card, :triggers, []))) do
          {before, [trigger]} when not is_map_key(trigger, :condition) ->
            trigger = Map.put(trigger, :condition, {:paid, :harnessed})
            {%{with_it | triggers: before ++ [trigger]}, spell_text, tokens}

          _ ->
            throw({:unsupported, line})
        end

      # 601.2f: "Instant and sorcery spells you cast with mana value 4 or greater cost {X} less to
      # cast, where X is ~'s power."
      match =
          Regex.run(
            ~r/^(.+ spells you cast.*) cost \{X\} less to cast, where X is ~'s power\.$/,
            line
          ) ->
        {read, spell_text, tokens} =
          line(
            "#{Enum.at(match, 1)} cost {1} less to cast.",
            spell?,
            {Map.put(card, :spell_costs, []), spell_text, tokens}
          )

        costs = for change <- read.spell_costs, do: %{change | per: :source_power}

        {Map.put(card, :spell_costs, Map.get(card, :spell_costs, []) ++ costs), spell_text,
         tokens}

      # "Remove any number of +1/+1 counters from ~: Create that many ...": X, as many as chosen.
      match =
          Regex.run(
            ~r/^([^":]*)Remove any number of (\S+ counters from ~): (Create) that many (.+)$/,
            line
          ) ->
        [_, before, counters, create, rest] = match
        line("#{before}Remove X #{counters}: #{create} X #{rest}", spell?, acc)

      # Paradigm: "Then exile this spell. After you first resolve a spell with this name, you may
      # cast a copy of it from exile without paying its mana cost at the beginning of each of your
      # first main phases."
      line == "Paradigm" ->
        {Map.put(card, :paradigm, true), spell_text, tokens}

      # "Ward {1}, haste".
      match = Regex.run(~r/^(Ward (?:\{[^}]+\})+), ([a-z, ]+)$/, line) ->
        [_, ward, keywords] = match
        line(upper_first(keywords), spell?, line(ward, spell?, acc))

      # 603.4: "When you cast this spell, copy it if you gained life this turn."
      match = Regex.run(~r/^When you cast ~, copy it if ([^.]+)\. (You may choose .+)$/, line) ->
        [_, condition, choose] = match
        line("When you cast ~, if #{condition}, copy it. #{choose}", spell?, acc)

      # 603.7c: a spell that makes a delayed triggered ability.
      spell? and String.starts_with?(line, "When you next cast ") ->
        {card, spell_text ++ [line], tokens}

      # 702.41a: affinity for creatures, for every such spell.
      match =
          Regex.run(~r/^(.*[Ss]pells you cast) have affinity for (creature|artifact)s\.$/, line) ->
        line(
          "#{Enum.at(match, 1)} cost {1} less to cast for each #{Enum.at(match, 2)} you control.",
          spell?,
          acc
        )

      # 702.40a: storm.
      match = Regex.run(~r/^(.+ spells) you cast have storm\.$/, line) ->
        {add(card, :spells_are, [{spells_said(Enum.at(match, 1), line), :storm}]), spell_text,
         tokens}

      # 702.85a: cascade, a triggered ability of each such spell as it's cast.
      line == "Instant and sorcery spells you cast from your hand have cascade." ->
        on = on("you cast an instant or sorcery spell from your hand")
        effect = {:cascade, [{:not_type, :land}], {:mana_value, :subject}}
        {add(card, :triggers, [trigger(on, [], [effect])]), spell_text, tokens}

      # "{T}: Add an amount of {G} equal to ~'s power."
      match = Regex.run(~r/^(.+): Add an amount of (\{[WUBRG]\}) equal to ~'s power\.$/, line) ->
        [_, cost, symbol] = match
        [colour] = mana_cost(symbol)
        ability = Map.put(mana_ability(cost(cost), colour), :per, :source_power)
        {add(card, :abilities, [ability]), spell_text, tokens}

      # 702.142a: boast, an activated ability that can be activated only if the creature
      # attacked this turn, and only once each turn.
      match = Regex.run(~r/^Boast — ([^:]+): (.+)$/, line) ->
        [_, cost, text] = match
        {[ability], ability_tokens} = activated(cost(cost), text)
        ability = Map.merge(ability, %{boast: true, once_each_turn: true})
        {add(card, :abilities, [ability]), spell_text, Map.merge(tokens, ability_tokens)}

      # 702.140a: mutate, an alternative cost that casts it as a mutating creature spell.
      match = Regex.run(~r/^Mutate ((?:\{[^}]+\})+)$/, line) ->
        cost = mana_cost(Enum.at(match, 1))
        alternative = %{kind: :mutate, cost: [{:mana, cost}], condition: nil}
        {add(Map.put(card, :mutate, cost), :alternative_costs, [alternative]), spell_text, tokens}

      # 702.103a: bestow, an alternative cost that casts it as an Aura (`Card.bestowed/1`).
      match = Regex.run(~r/^Bestow(?: |—)(\{.+?)\.?$/, line) ->
        cost = cost(Enum.at(match, 1))
        alternative = %{kind: :bestow, cost: cost, condition: nil}
        mana = Enum.find_value(cost, [], &(match?({:mana, _}, &1) && elem(&1, 1)))
        {add(Map.put(card, :bestow, mana), :alternative_costs, [alternative]), spell_text, tokens}

      # 101.2: "Your opponents can't cast spells during your turn", "Your opponents can't
      # cast spells with mana value 3 or less": `{during, requirement}`.
      # "... from anywhere other than their hands".
      match =
          Regex.run(
            ~r/^Your opponents can't cast (.+?)( from anywhere other than their hands)?( during your turn)?\.$/,
            line
          ) ->
        [_, spells | said] = match
        elsewhere? = match?([" from" <> _ | _], said)
        during = Enum.filter(said, &String.starts_with?(&1, " during"))

        with {:ok, %Object{plural: true} = object, []} <- Object.parse(Lexer.lex(spells)),
             {:ok, requirement} when requirement == :spell or elem(requirement, 0) == :spell <-
               Object.requirement(object) do
          during = if during == [], do: :always, else: :your_turn

          requirement =
            if elsewhere?,
              do:
                {:spell,
                 [:not_from_hand | if(requirement == :spell, do: [], else: elem(requirement, 1))]},
              else: requirement

          {Map.put(card, :opponents_cant_cast, {during, requirement}), spell_text, tokens}
        else
          _ -> throw({:unsupported, line})
        end

      # 609.4b: "You may spend mana as though it were mana of any color to activate abilities of
      # creatures you control."
      match =
          Regex.run(
            ~r/^You may spend mana as though it were mana of any color to activate abilities of (.+)\.$/,
            line
          ) ->
        {Map.put(card, :any_colour_for, requirement(Enum.at(match, 1), [nil])), spell_text,
         tokens}

      # 613.1f, 607.2a: "Creatures you control with +1/+1 counters on them have all activated
      # abilities of all creature cards exiled with ~."
      match =
          Regex.run(
            ~r/^(.+) have all activated abilities of all (\w+) cards exiled with ~\.$/,
            line
          ) ->
        [_, subject, type] = match

        static = %{
          affects: static_subject(subject) || throw({:unsupported, line}),
          condition: nil,
          power: 0,
          toughness: 0,
          keywords: [],
          abilities_of: {:exiled_with_source, known(@types, type, "card type")}
        }

        {add(card, :statics, [static]), spell_text, tokens}

      # 702.129a: eternalize, "[cost], Exile this card from your graveyard: Create a token that's
      # a copy of this card, except it's black, it's 4/4, it has no mana cost, and it's a Zombie
      # in addition to its other types. Activate only as a sorcery."
      match = Regex.run(~r/^Eternalize ((?:\{[^}]+\})+)$/, line) ->
        except = [{:pt, 4, 4}, {:colours, [:B]}, {:no_mana_cost}, {:add_subtypes, [:zombie]}]

        ability = %{
          kind: :activated,
          cost: [{:mana, mana_cost(Enum.at(match, 1))}, :exile_from_graveyard],
          targets: [],
          effects: [{:create_copies, 1, :this_card, except, nil}],
          sorcery: true
        }

        {add(card, :graveyard_abilities, [ability]), spell_text, tokens}

      # 101.2: "Each opponent can cast spells only any time they could cast a sorcery."
      line == "Each opponent can cast spells only any time they could cast a sorcery." ->
        {Map.put(card, :opponents_cast_as_sorcery, true), spell_text, tokens}

      # 702.21a: ward, alone or last in a line of keywords ("Flying, ward {1}").
      match = Regex.run(~r/^(?:(.+), )?[Ww]ard ((?:\{[^}]+\})+)$/, line) ->
        {card, spell_text, tokens} =
          case Enum.at(match, 1) do
            "" -> {card, spell_text, tokens}
            keywords -> line(keywords, spell?, {card, spell_text, tokens})
          end

        {Map.put(card, :ward, mana_cost(Enum.at(match, 2))), spell_text, tokens}

      # 702.21a: ward with a cost that isn't mana ("Ward—Discard a card."): the player whose
      # spell or ability targets it may do that; if they don't, it's countered.
      # 701.67: "Ward—Waterbend {4}": mana, which the player may help pay by tapping their
      # untapped artifacts and creatures, each for {1}.
      match = Regex.run(~r/^Ward—(.+?)\.?$/, line) ->
        text = Enum.at(match, 1)

        # "Ward—Pay life equal to ~'s power": as much as that is as the ability resolves.
        life =
          with [_, amount] <- Regex.run(~r/^Pay life equal to (.+)$/, text),
               {:ok, q} <- Quantity.read(amount),
               do: {:life_equal, q}

        ward =
          case life || other_ward(text) || Regex.run(~r/^Waterbend ((?:\{[^}]+\})+)$/, text) ||
                 cost(text) do
            {:life_equal, q} -> {:action, [{:pay_life, {:amount, q}}]}
            [_, mana] when is_binary(mana) -> {:waterbend, mana_cost(mana)}
            [{:discard_a, kind}] -> {:action, [{:discard_one, kind}]}
            [{:sacrifice_a, requirement}] -> {:action, [{:sacrifice_one, requirement}]}
            [{:life, n}] -> {:action, [{:pay_life, n}]}
            [:one_of | ways] -> {:action, [{:one_of, ways}]}
            {:poison, n} -> {:action, [{:take_poison, n}]}
            {:random, n} -> {:action, [{:discard_at_random, n}]}
            # "Ward—Sacrifice three permanents."
            [{:sacrifice_a, r} | _] = all -> {:action, sacrifice_several(length(all), r)}
            _ -> throw({:unsupported, line})
          end

        {Map.put(card, :ward, ward), spell_text, tokens}

      # 303.4a: an Aura's enchant ability says what it can be attached to.
      match = Regex.run(~r/^Enchant (.+)$/, line) ->
        {Map.put(card, :enchant, requirement("target " <> Enum.at(match, 1))), spell_text, tokens}

      # 702.6a: "[Cost]: Attach this Equipment to target creature you control. Equip only as
      # a sorcery."
      # "Equip legendary creature {3}" attaches only to such a creature; "Equip {2} or {B}"
      # is an equip ability for each cost.
      # "Equip worthy": "A creature is worthy if it's a legendary non-Villain that's red and/or
      # white." (reminder text, whose meaning is the word's).
      String.starts_with?(line, "Equip worthy {") ->
        worthy = "Equip legendary non-Villain red or white creature {"
        line(String.replace_prefix(line, "Equip worthy {", worthy), spell?, acc)

      match =
          Regex.run(
            ~r/^Equip (?:([a-z][^{]*?) )?((?:\{[^}]+\})+(?: or (?:\{[^}]+\})+)*)(?:\. This ability costs \{(\d+)\} less to activate for each (\S+) counter on the creature it targets\.)?$/,
            line
          ) ->
        [_, what, costs | rider] = match

        # 601.2f: "This ability costs {1} less to activate for each +1/+1 counter on the
        # creature it targets": known once the target is chosen (601.2c).
        by_target =
          case rider do
            [n, kind] -> %{target_reductions: [{String.to_integer(n), counter_kind(kind)}]}
            [] -> %{}
          end

        target =
          requirement("target " <> if(what == "", do: "creature", else: what) <> " you control")

        equips =
          for cost <- String.split(costs, " or ") do
            Map.merge(by_target, %{
              kind: :activated,
              cost: [{:mana, mana_cost(cost)}],
              targets: [target],
              effects: [{:attach, 0}],
              sorcery: true,
              equip: true
            })
          end

        {add(card, :abilities, equips), spell_text, tokens}

      # 601.2f: "Equip {4}. This ability costs {1} less to activate for each color of the creature it
      # targets."
      match =
          Regex.run(
            ~r/^(Equip (?:\{[^}]+\})+)\. This ability costs \{(\d+)\} less to activate for each color of the creature it targets\.$/,
            line
          ) ->
        [_, equip, n] = match
        {%{abilities: [ability]}, [], %{}} = line(equip, false, {%{}, [], %{}})
        ability = Map.put(ability, :target_reductions, [{String.to_integer(n), :colours}])
        {add(card, :abilities, [ability]), spell_text, tokens}

      # 702.151a: reconfigure, "[Cost]: Attach this permanent to another target creature you
      # control. Activate only as a sorcery." and "[Cost]: Unattach this permanent. Activate
      # only if this permanent is attached to a creature and only as a sorcery."
      match = Regex.run(~r/^Reconfigure ((?:\{[^}]+\})+)$/, line) ->
        cost = [{:mana, mana_cost(Enum.at(match, 1))}]

        attach = %{
          kind: :activated,
          cost: cost,
          targets: [{:creature, [:another, {:controller, :you}]}],
          effects: [{:attach, 0}],
          sorcery: true
        }

        unattach = %{
          kind: :activated,
          cost: cost,
          targets: [],
          effects: [{:unattach, :source}],
          sorcery: true,
          condition: {:attached_to, :creature}
        }

        {card |> Map.put(:reconfigure, true) |> add(:abilities, [attach, unattach]), spell_text,
         tokens}

      # 604.2: a static ability of an Aura or Equipment, on what it's attached to.
      match =
          Regex.run(
            ~r/^(During your turn, )?(?:enchanted|equipped) (?:creature|permanent|land) (.+)$/i,
            line
          ) ->
        [_, during, what] = match
        # 702.135a: "and has afterlife 1", a triggered ability it gains.
        {what, gained, gained_tokens} =
          case Regex.run(~r/^(.+) and has afterlife (\d+)\.$/, what) do
            [_, what, n] ->
              {trigger, afterlife_tokens} = afterlife(String.to_integer(n))
              {what, [trigger], afterlife_tokens}

            nil ->
              {what, [], %{}}
          end

        static = static(what)
        static = if during == "", do: static, else: Map.put(static, :condition, :your_turn)

        static =
          if gained == [],
            do: static,
            else: Map.update(static, :triggers, gained, &(&1 ++ gained))

        # "Equipped creature has "You can't lose the game."": its controller, not the Equipment's.
        {has, static} = Map.pop(static, :player_has, [])
        card = if has == [], do: card, else: add(card, :player_has, for(h <- has, do: {:host, h}))

        {Map.update(card, :static, static, &merge_static(&1, static)), spell_text,
         Map.merge(tokens, gained_tokens)}

      # 702.29e: typecycling with a creature type.
      match = Regex.run(~r/^Halflingcycling ((?:\{[^}]+\})+)$/, line) ->
        cycle = %{
          cycling("Basic land", Enum.at(match, 1))
          | effects: [{:search_card, [[{:subtypes, [:halfling]}]], :hand}]
        }

        {add(card, :hand_abilities, [cycle]), spell_text, tokens}

      # 702.29a, 702.29e: cycling and landcycling, abilities of the card in hand.
      match = Regex.run(~r/^(?:(\w+|Basic land)c|C)ycling ((?:\{[^}]+\})+)$/, line) ->
        [_, type, cost] = match
        {add(card, :hand_abilities, [cycling(type, cost)]), spell_text, tokens}

      # 605.1b, 106.12a: "Whenever enchanted land is tapped for mana, its controller adds an
      # additional ..." (a triggered mana ability, resolving at once: `Doppelgang.Mana`).
      match =
          Regex.run(
            ~r/^Whenever (?:enchanted (?:land|Forest) is tapped for mana, its controller adds|you tap (.+) for mana, add) (?:an additional )?(\{.+|one mana of (?:any|the chosen) color)\.$/,
            line
          ) ->
        [_, tapped, mana] = match

        add =
          case mana do
            "one mana of any color" -> %{any: 1}
            "one mana of the chosen color" -> :chosen
            "{" <> _ -> Enum.frequencies(mana_cost(mana))
            other -> throw({:unsupported, other})
          end

        tapped = if tapped == "", do: :attached, else: requirement(tapped, [:a])
        {add(card, :mana_extra, [%{tapped: tapped, add: add}]), spell_text, tokens}

      # 603.7c: an instant or sorcery that creates a delayed triggered ability ("Whenever
      # you cast a creature spell this turn, draw a card.") is a spell, not an ability.
      spell? and Regex.match?(~r/^Whenever [^,]+ this turn, /, line) ->
        {card, spell_text ++ [line], tokens}

      # 700.2d: "choose one. If you have no cards in hand, choose one or more instead.", "choose
      # up to X, where X is the number of times you chose a mode for that spell": how many is
      # known as it's put on the stack (`Doppelgang.Triggers`).
      match =
          Regex.run(
            ~r/^((?:When|Whenever|At) .+?, choose )(?:one\. If ([^,\n]+), choose one or more instead\.|up to X, where X is ([^\n]+?) —)\n(.+)$/s,
            line
          ) ->
        [_, event, condition, amount, modes] = match

        choose =
          if condition != "",
            do: {:if, condition(condition), {1, :all}, 1},
            else: {0, {:amount, amount(amount)}}

        {read, lines, tokens} = line("#{event}one —\n#{modes}", spell?, acc)
        there = length(Map.get(card, :triggers, []))

        read =
          Map.update!(read, :triggers, fn triggers ->
            {before, new} = Enum.split(triggers, there)
            before ++ for(t <- new, do: Map.put(t, :choose, choose))
          end)

        {read, lines, tokens}

      # 700.2, 603.3c: a modal triggered ability; its modes are chosen as it's put on the
      # stack.
      # "Choose one that hasn't been chosen this turn": each mode once a turn (for this
      # permanent's ability); "choose one that hasn't been chosen —": once ever.
      match =
          Regex.run(
            ~r/^(?:When|Whenever|At) (.+?), choose (?:up to one|one or both|one|two)( —| that hasn't been chosen(?: this turn\.| this turn —| —)| at random\.(?: If ([^,]+), you choose one instead\.)?)\n(.+)$/s,
            line
          ) ->
        [_, event, how, unless, modes] =
          case match do
            [_, event, how, modes] -> [nil, event, how, nil, modes]
            match -> match
          end

        # 603.4: an intervening "if" clause, between the event and "choose one".
        {event, condition} =
          case String.split(event, ", if ", parts: 2) do
            [event, condition] -> {event, condition(condition)}
            [event] -> {event, nil}
          end

        events = events(event)

        # 706.2: modes chosen at random, unless the condition holds as it's put on the stack.
        random =
          cond do
            how in [
              " —",
              " that hasn't been chosen this turn.",
              " that hasn't been chosen this turn —",
              " that hasn't been chosen —"
            ] ->
              %{}

            unless in [nil, ""] ->
              %{random: :always}

            true ->
              %{random: {:unless, condition(unless)}}
          end

        {modes, targets, mode_tokens} =
          modes(String.split(modes, "\n"), trigger_overrides(events))

        effects = Enum.flat_map(modes, & &1.effects)

        once =
          case how do
            " that hasn't been chosen this turn." -> %{modes_once: :turn}
            " that hasn't been chosen —" -> %{modes_once: :ever}
            _ -> %{}
          end

        # 700.2: "choose up to one": none of them, if its controller likes.
        choose =
          cond do
            line =~ ~r/^[^\n]+, choose up to one / -> {0, 1}
            line =~ ~r/^[^\n]+, choose one or both —/ -> {1, 2}
            line =~ ~r/^[^\n]+, choose two —/ -> 2
            true -> 1
          end

        triggers =
          for e <- events,
              do:
                e
                |> trigger(targets, effects)
                |> Map.merge(%{modes: modes, choose: choose})
                |> Map.merge(random)
                |> Map.merge(once)
                |> then(&if(condition, do: Map.put(&1, :condition, condition), else: &1))

        {add(card, :triggers, triggers), spell_text, Map.merge(tokens, mode_tokens)}

      # A comma between adjectives ("a nontoken, non-Angel creature you control dies") doesn't
      # end the event.
      match =
          Regex.run(
            ~r/^(?:When|Whenever|At) (.+?), (?!non-?\w+ (?:creatures?|permanents?|cards?) )(.+)$/,
            line
          ) ->
        [_, event, text] = match
        {event, text} = or_events(event, text)

        # "One or more charge counters are put on ~ for the first time each turn": once a turn.
        {event, first} =
          case String.split(event, " are put on ~ for the first time each turn") do
            [event, ""] ->
              {event <> " are put on ~", %{once_each_turn: true}}

            [_] ->
              # "~ becomes the target of a spell or ability you control for the first time each
              # turn" (valiant).
              # "You attack with creatures with total power 12 or greater for the first time ...".
              case Regex.run(
                     ~r/^you attack with (creatures with total power \d+ or greater) for the first time each turn$/,
                     event
                   ) do
                [_, what] ->
                  {"you attack while you attacked with #{what} this combat",
                   %{once_each_turn: true}}

                nil ->
                  case Regex.run(
                         ~r/^(~ becomes the target of .+) for the first time each turn$/,
                         event
                       ) do
                    [_, event] -> {event, %{once_each_turn: true}}
                    nil -> {event, %{}}
                  end
              end
          end

        # "Whenever ... while ~ has a -1/-1 counter on it", "whenever ~ attacks while you have
        # the most life": only while that's so as the event happens (`while:`, not checked
        # again as it resolves).
        {event, during} =
          case String.split(event, " while ", parts: 2) do
            # (Its own power, of a permanent it's the event of.)
            ["~ " <> _ = event, "its power " <> is] -> {event, condition("~'s power " <> is)}
            # 113.6: one that works there (`graveyard_triggers`, by what it does).
            [event, "~ is in your graveyard"] -> {event, nil}
            [event, during] -> {event, condition(during)}
            [event] -> {event, nil}
          end

        {text, once} = once_each_turn(text)
        once = Map.merge(once, first)

        # "If you haven't added mana with this ability this turn, you may add ...": once each turn.
        text =
          Regex.replace(
            ~r/^if you haven't added mana with this ability this turn, (.+)$/,
            text,
            "\\1 Do this only once each turn."
          )

        do_once = do_once(text)
        text = do_once || text

        # "Whenever equipped creature attacks, ... other than that creature or ~".
        text =
          case Regex.run(~r/^(equipped|enchanted) creature /, event) do
            [_, attached] ->
              String.replace(
                text,
                " other than that creature",
                " other than #{attached} creature"
              )

            nil ->
              text
          end

        # "If ~ isn't a creature, put a charge counter on it": it's ~.
        about_source? = text =~ ~r/^if ~ [^,]+, (?!.*\bthat [A-Z])/

        # "If it's the first time that creature has become tapped this turn": told as it does.
        {first?, text} =
          case String.split(
                 text,
                 "if it's the first time that creature has become tapped this turn, "
               ) do
            ["", text] -> {true, text}
            _ -> {false, text}
          end

        # 603.4: an intervening "if" clause.
        {condition, text} =
          case Regex.run(~r/^if (it's the first .+ you've cast this turn), (.+)$/, text) ||
                 Regex.run(@intervening_if, text) do
            [_, kicked, rest] when kicked in ["it was kicked", "~ was kicked"] -> {:kicked, rest}
            [_, "it was bargained", rest] -> {:bargained, rest}
            [_, condition, rest] -> {{:read, condition}, rest}
            nil -> {nil, text}
          end

        # "When ~ enters and whenever it attacks while saddled": said of the last of the two.
        last? = event =~ ~r/ and when(ever)? /
        events = events(event)
        [last | _] = Enum.reverse(events)
        events = for e <- events, do: if(last? and e != last, do: e, else: while(e, during, line))

        events =
          if first?,
            do:
              for(
                {:becomes_tapped, who, opts} <- events,
                do: {:becomes_tapped, who, Map.put(opts, :nth, 1)}
              ),
            else: events

        # "It" is the source when the ability triggers on what happens to it.
        condition =
          with {:read, condition} <- condition do
            self? = Enum.all?(events, &(is_tuple(&1) and elem(&1, 1) == :self))

            case condition(condition, if(self?, do: :source, else: :subject)) do
              :cast when not self? -> :subject_cast
              condition -> condition
            end
          end

        # "If you attacked with creatures with total power 6 or greater this combat": told as they
        # attack, and so whatever becomes of them.
        {events, condition} =
          case condition do
            {:attacking_power_at_least, _} ->
              {for(e <- events, do: while(e, condition, line)), nil}

            _ ->
              {events, condition}
          end

        # "If you sacrificed one or more permanents this turn, ~ deals that much damage": as many as
        # there were.
        {text, counted} =
          case condition do
            {:happened, happened, 1} ->
              if text =~ "that much " and match?([{:beginning, _, _}], events),
                do: {String.replace(text, "that much ", "X "), {:happened_count, happened}},
                else: {text, nil}

            _ ->
              {text, nil}
          end

        overrides = trigger_overrides(events)
        overrides = if about_source?, do: Map.delete(overrides, :it), else: overrides

        overrides =
          if match?([{:cast, :self, _}], events),
            do: Map.put(overrides, :cast_self, true),
            else: overrides

        ctx = text |> effect([], overrides) |> only_once(do_once)
        ctx = if counted, do: %{ctx | effects: replace_x(ctx.effects, counted)}, else: ctx
        # "Whenever you cast a spell with {X} in its mana cost, look at the top X cards": its X.
        ctx =
          if Enum.any?(
               events,
               &(match?({:cast, {:spell, _}, _}, &1) and :x_in_cost in elem(elem(&1, 1), 1))
             ),
             do: %{ctx | effects: replace_x(ctx.effects, :subject_x)},
             else: ctx

        # "If you have fewer than ten cards in hand, draw cards equal to the difference."
        ctx = compared(ctx, condition)

        triggers =
          for e <- events do
            # "This creature or another creature you control dies, ... put its counters on ...": those
            # of the one that died.
            effects =
              if elem(e, 1) != :self and text =~ ~r/\bput its counters on\b/,
                do:
                  for(
                    effect <- ctx.effects,
                    do:
                      with(
                        {:put_source_counters, i} <- effect,
                        do: {:move_counters, i},
                        else: (_ -> effect)
                      )
                  ),
                else: ctx.effects

            trigger = trigger(e, ctx.targets, effects)
            trigger = if condition, do: Map.put(trigger, :condition, condition), else: trigger
            Map.merge(trigger, once)
          end
          |> placed(card)

        # 113.6k: one that returns its card from the graveyard works only there.
        key = if returns_source?(ctx.effects), do: :graveyard_triggers, else: :triggers
        {add(card, key, triggers), spell_text, Map.merge(tokens, ctx.tokens)}

      # "This creature enters prepared": while it's prepared, its controller may cast a copy
      # of its spell face, which unprepares it.
      line == "~ enters prepared." ->
        {Map.put(card, :enters_prepared, true), spell_text, tokens}

      # 714.2: a Saga's chapter abilities, "I, II — [effect]", triggered as lore counters
      # reach the chapter number. 714.3a: it enters with a lore counter.
      match = Regex.run(~r/^((?:[IVX]+, )*[IVX]+) — (.+)$/, line) ->
        [_, numerals, text] = match
        ctx = effect(text)

        triggers =
          for numeral <- String.split(numerals, ", "),
              do: trigger({:chapter, roman(numeral)}, ctx.targets, ctx.effects)

        card = card |> add(:triggers, triggers) |> Map.put(:enters_with, %{lore: 1})
        {card, spell_text, Map.merge(tokens, ctx.tokens)}

      # 700.2b, 714.2: a chapter whose ability is modal, its modes on the lines after it.
      match = Regex.run(~r/^((?:[IVX]+, )*[IVX]+) — Choose one —\n(.+)$/s, line) ->
        [_, numerals, modes] = match
        {modes, targets, mode_tokens} = modes(String.split(modes, "\n"))

        triggers =
          for numeral <- String.split(numerals, ", ") do
            {:chapter, roman(numeral)}
            |> trigger(targets, Enum.flat_map(modes, & &1.effects))
            |> Map.merge(%{modes: modes, choose: 1})
          end

        card = card |> add(:triggers, triggers) |> Map.put(:enters_with, %{lore: 1})
        {card, spell_text, Map.merge(tokens, mode_tokens)}

      # 702.167a: craft, "[cost], Exile this artifact, Exile [materials]: Return this card
      # transformed under its owner's control. Craft only as a sorcery."
      match = Regex.run(~r/^Craft with creature ((?:\{[^}]+\})+)$/, line) ->
        craft = %{
          kind: :activated,
          cost: [
            {:mana, mana_cost(Enum.at(match, 1))},
            :exile_self,
            {:exile_a, :creature_material}
          ],
          targets: [],
          effects: [{:return_transformed}],
          sorcery: true
        }

        {add(card, :abilities, [craft]), spell_text, tokens}

      # 707.9, 614.1c: "You may have ~ enter as a copy of any creature on the battlefield
      # [, except ...]", a replacement effect choosing as it enters what it copies
      # (`Doppelgang.Copy`).
      # "When you do, exile that card": a reflexive triggered ability about what it copies.
      match =
          Regex.run(
            ~r/^You may have ~ enter as (a copy of [^"]+?(?:"[^"]+")?)\.?(?: When you do, (.+))?$/,
            line
            |> String.replace_suffix(@same_counters, "")
            |> String.replace(" enter tapped as a copy ", " enter as a copy ")
            |> String.replace(
              ~r/\ba copy of any (\w+ card) in a graveyard/,
              "a copy of a \\1 from a graveyard"
            )
          ) ->
        [_, copy | then] = match
        same_counters? = String.ends_with?(line, @same_counters)

        # 702.63: "except it has vanishing 3 if that creature doesn't have vanishing".
        {copy, vanishing} =
          case Regex.run(
                 ~r/^(.+), except it has vanishing (\d+) if that creature doesn't have vanishing$/,
                 copy
               ) do
            [_, copy, n] -> {copy, [{:vanishing, String.to_integer(n), vanishing()}]}
            nil -> {copy, []}
          end

        quotes = for [_, quote] <- Regex.scan(~r/"([^"]*)"/, copy), do: quote
        copy = Regex.replace(~r/"[^"]*"/, copy, "«0»")

        with {:ok, object, except, []} <- Copy.read(Lexer.lex(copy)),
             %Object{determiner: :a} <- object,
             {:ok, requirement} <- Object.requirement(object) do
          except = copy_exceptions(except, %{quotes: quotes}, line) ++ vanishing

          {then, then_tokens} =
            case then do
              [] ->
                {%{}, %{}}

              [text] ->
                ctx = effect(text, [], %{it: :subject_card})
                {%{then: %{targets: ctx.targets, effects: ctx.effects}}, ctx.tokens}
            end

          copy = Map.merge(%{of: requirement, except: except}, then)
          copy = if same_counters?, do: Map.put(copy, :same_counters, true), else: copy
          copy = if line =~ "enter tapped as", do: Map.put(copy, :tapped, true), else: copy
          {Map.put(card, :enters_as_copy, copy), spell_text, Map.merge(tokens, then_tokens)}
        else
          _ -> throw({:unsupported, line})
        end

      # 614.1c: a replacement effect on how it enters.
      line == "~ enters tapped." ->
        {Map.put(card, :enters_tapped, true), spell_text, tokens}

      # 601.2h: "enters with a number of +1/+1 counters on it equal to the amount of mana
      # spent to cast it".
      match =
          Regex.run(
            ~r/^~ enters with a number of (\S+) counters on it equal to the amount of mana spent to cast it\.$/,
            line
          ) ->
        [_, kind] = match

        {Map.put(card, :enters_with, %{counter_kind(kind) => {:amount, :mana_spent}}), spell_text,
         tokens}

      match =
          Regex.run(
            ~r/^(?:If ~ was kicked, it|~) enters with #{@number} (\S+) counters? on (?:it|~)(?: (for each .+?))?(?: if (.+))?\.$/,
            line
          ) ->
        [_, n, kind | more] = match
        {each, condition} = Enum.split(more, 1)

        # "With a +1/+1 counter on it for each creature card in your graveyard", converge's
        # "for each color of mana spent to cast it" (207.2c), counted as it enters.
        n =
          case {each, Quantity.each(Enum.join(each))} do
            {e, _} when e in [[], [""]] ->
              number(n)

            {_, {:ok, {kind, _} = q}}
            when n in ["a", "an"] and
                   kind in [
                     :graveyard_cards,
                     :colours_spent,
                     :count,
                     :times_paid,
                     :exiled_to_cast
                   ] ->
              {:amount, q}

            _ ->
              throw({:unsupported, line})
          end

        condition = Enum.reject(condition, &(&1 == ""))
        counters = %{counter_kind(kind) => n}

        condition =
          cond do
            String.starts_with?(line, "If ~ was kicked") -> :kicked
            condition == [] -> nil
            true -> condition(hd(condition))
          end

        if condition,
          do: {add(card, :enters_with_if, [{condition, counters}]), spell_text, tokens},
          else: {Map.put(card, :enters_with, counters), spell_text, tokens}

      # "As ~ transforms into ~, you get an emblem with ...": effects as it transforms into
      # this face.
      match = Regex.run(~r/^As ~ transforms into ~, (.+?)\.?$/, line) ->
        inner = effect(Enum.at(match, 1))
        {Map.put(card, :as_transforms, inner.effects), spell_text, tokens}

      # 702.107a: outlast, "[cost], {T}: Put a +1/+1 counter on this creature. Activate only
      # as a sorcery."
      match = Regex.run(~r/^Outlast ((?:\{[^}]+\})+)$/, line) ->
        outlast = %{
          kind: :activated,
          cost: [{:mana, mana_cost(Enum.at(match, 1))}, :tap],
          targets: [],
          effects: [{:put_counters, :p1p1, 1, :source}],
          sorcery: true
        }

        {add(card, :abilities, [outlast]), spell_text, tokens}

      # 614.1c: "Each other creature you control enters with an additional +1/+1 counter on
      # it", on how other permanents enter.
      others = others_enter_with(line) ->
        {add(card, :others_enter_with, [others]), spell_text, tokens}

      # 614.1c: "Creatures and nonbasic lands your opponents control enter tapped."
      others = others_enter_tapped(line) ->
        {add(card, :others_enter_tapped, [others]), spell_text, tokens}

      # "As long as ~ isn't on the battlefield, it's a 1/1 Insect creature in addition to its
      # other types" (`Card.elsewhere`).
      match = Regex.run(~r/^As long as ~ isn't on the battlefield, it's (.+)\.$/, line) ->
        case Description.read(Enum.at(match, 1)) do
          {:ok, %{base: {p, t}, keep: :types, colours: nil, supertypes: []} = d}
          when d.keywords == [] and d.quotes == [] and d.crew == nil ->
            there = %{types: d.types, subtypes: d.subtypes, power: p, toughness: t}
            {Map.put(card, :elsewhere, there), spell_text, tokens}

          _ ->
            throw({:unsupported, line})
        end

      # 614.1a: "If this creature would die, exile it instead."
      line == "If ~ would die, exile it instead." ->
        static = %{power: 0, toughness: 0, affects: :self, condition: nil}
        {add(card, :statics, [Map.put(static, :keywords, [:exile_if_dies])]), spell_text, tokens}

      # 607.2a: "As long as a card exiled with ~ has flying, equipped creature has flying. The
      # same is true for first strike, ...": the keywords those cards have.
      match =
          Regex.run(
            ~r/^As long as a card exiled with ~ has (\w[\w ]*), equipped creature has \1\. The same is true for (.+)\.$/,
            line
          ) ->
        [_, first, others] = match

        kinds =
          for kind <- [first | String.split(others, ~r/, and |, /)],
              do: if(kind == "protection", do: :protection, else: granted_keyword(kind, line))

        static = %{
          affects: :attached,
          condition: nil,
          power: 0,
          toughness: 0,
          keywords: [],
          keywords_of: {:exiled_with_source, kinds}
        }

        {add(card, :statics, [static]), spell_text, tokens}

      static = static_ability(line) ->
        {add(card, :statics, List.wrap(static)), spell_text, tokens}

      match = Regex.run(~r/^~ enters tapped with #{@number} (\w+) counters on it\.$/, line) ->
        [_, n, kind] = match

        {Map.merge(card, %{enters_tapped: true, enters_with: %{counter_kind(kind) => number(n)}}),
         spell_text, tokens}

      # "This land enters tapped unless you control three or more other Swamps", "... two or
      # fewer other lands" (fastlands), "... unless it's your turn".
      match = Regex.run(~r/^~ enters tapped unless (.+)\.$/, line) ->
        {Map.put(card, :enters_tapped, enters_unless(Enum.at(match, 1))), spell_text, tokens}

      # 614.12, 614.1c: "As this land enters, you may pay 2 life. If you don't, it enters
      # tapped." (shocklands; `Doppelgang.Turn.give_priority/2`).
      match =
          Regex.run(
            ~r/^As ~ enters, you may pay (\d+) life\. If you don't, it enters tapped\.$/,
            line
          ) ->
        n = String.to_integer(Enum.at(match, 1))
        {Map.put(card, :enters_tapped, {:unless_pay_life, n}), spell_text, tokens}

      # 614.12: "As ~ enters, choose a basic land type [. Then you may pay 2 life. If you don't,
      # it enters tapped]" (`Object.chosen_type`).
      # 614.1c, 701.4a: "As this land enters, you may behold a Jace. If you don't, this land enters
      # tapped."
      match =
          Regex.run(
            ~r/^As ~ enters, you may behold an? (\w+)\. If you don't, ~ enters tapped\.$/,
            line
          ) ->
        subtype = known(@subtypes, String.downcase(Enum.at(match, 1)), "subtype")
        {Map.put(card, :enters_tapped, {:unless_behold, subtype}), spell_text, tokens}

      match =
          Regex.run(
            ~r/^As ~ enters, choose a basic land type\.(?: Then you may pay (\d+) life\. If you don't, it enters tapped\.)?$/,
            line
          ) ->
        card = Map.put(card, :choose_type, :basic_land)

        card =
          case Enum.at(match, 1) do
            nil -> card
            n -> Map.put(card, :enters_tapped, {:unless_pay_life, String.to_integer(n)})
          end

        {card, spell_text, tokens}

      # 205.1b: "~ is the chosen type in addition to its other types": the creature type.
      line == "~ is the chosen type in addition to its other types." and
          Map.get(card, :choose_type) == true ->
        static = %{
          affects: :self,
          condition: nil,
          power: 0,
          toughness: 0,
          keywords: [],
          creature_type: :chosen
        }

        {add(card, :statics, [static]), spell_text, tokens}

      # 305.6: "~ is the chosen type", with its mana ability.
      line == "~ is the chosen type." and Map.get(card, :choose_type) == :basic_land ->
        static = %{
          affects: :self,
          condition: nil,
          power: 0,
          toughness: 0,
          keywords: [],
          land_type: :chosen
        }

        {add(card, :statics, [static]), spell_text, tokens}

      # 614.1a, 614.12a: "If ~ would enter, you may discard a land card instead. If you do, put ~ onto
      # the battlefield. If you don't, put it into its owner's graveyard."
      match =
          Regex.run(
            ~r/^If ~ would enter, you may (discard .+) instead\. If you do, put ~ onto the battlefield\. If you don't, put it into its owner's graveyard\.$/,
            line
          ) ->
        [{:discard_a, _} = cost] = said_cost(Enum.at(match, 1))
        {Map.put(card, :enters_unless, cost), spell_text, tokens}

      # 614.12: "As this enters, choose a color" (`Object.colour`).
      line in ["As ~ enters, choose a color.", "~ enters tapped. As it enters, choose a color."] ->
        card = Map.put(card, :choose_colour, true)

        card =
          if String.starts_with?(line, "~ enters tapped."),
            do: Map.put(card, :enters_tapped, true),
            else: card

        {card, spell_text, tokens}

      # 614.12: "As ~ enters, choose Elemental, Elf, ..., or Treefolk": a creature type of those.
      match = Regex.run(~r/^As ~ enters, choose ((?:[A-Z]\w+, ){2,}or [A-Z]\w+)\.$/, line) ->
        types =
          for word <- Regex.scan(~r/[A-Z]\w+/, Enum.at(match, 1)) |> List.flatten(),
              do: known(@subtypes, String.downcase(word), "subtype")

        {Map.put(card, :choose_type, {:one_of, types}), spell_text, tokens}

      # 614.12b: "As ~ enters, choose Abzan or Mardu.": an anchor word, which gives it the ability
      # after that word ("• Abzan — ...", next).
      match = Regex.run(~r/^As ~ enters, choose ([A-Z]\w+) or ([A-Z]\w+)\.$/, line) ->
        {Map.put(card, :choose_type, {:anchor, tl(match)}), spell_text, tokens}

      (match = Regex.run(~r/^• Anchor ([A-Z]\w+): (.+)$/, line)) &&
          match?({:anchor, _}, Map.get(card, :choose_type)) ->
        [_, word, text] = match
        {:anchor, words} = card.choose_type
        if word not in words, do: throw({:unsupported, line})
        condition = {:source_is, {:chosen, word}}

        # What it says of the game rather than of objects holds only while it's chosen (`Card.while`).
        {gained, [], more} = line(upper_first(text), false, {%{}, [], %{}})

        if Map.keys(gained) -- [:lands_from_graveyard, :triggers_again] == [] do
          while = Map.new(gained, fn {field, _} -> {field, condition} end)
          card = card |> Map.merge(gained) |> Map.update(:while, while, &Map.merge(&1, while))
          {card, spell_text, tokens}
        else
          {statics, more_tokens} = conditional_abilities(upper_first(text), condition)
          tokens = tokens |> Map.merge(more) |> Map.merge(more_tokens)
          {add(card, :statics, statics), spell_text, tokens}
        end

      # 614.12: "As this enters, choose a creature type" (`Object.chosen_type`), and "~ enters
      # with a fellowship counter on it for each creature you control of the chosen type": the
      # counters are put on as the type is chosen (`Doppelgang.Rules`).
      match =
          Regex.run(
            ~r/^As ~ enters, choose a creature type\.(?: ~ enters with an? (\w+) counter on it for each creature you control of the chosen type\.)?$/,
            line
          ) ->
        card = Map.put(card, :choose_type, true)

        card =
          case Enum.at(match, 1) do
            nil -> card
            kind -> Map.put(card, :chosen_type_counters, counter_kind(kind))
          end

        {card, spell_text, tokens}

      # 702.77a: reinforce, "[cost], Discard this card: Put N +1/+1 counters on target
      # creature."
      match = Regex.run(~r/^Reinforce (X|\d+)—((?:\{[^}]+\})+)$/, line) ->
        [_, n, cost] = match
        line("#{cost}, Discard ~: Put #{n} +1/+1 counters on target creature.", spell?, acc)

      # 702.127a: aftermath, the face may be cast only from a graveyard, and is exiled then.
      Regex.match?(~r/^Aftermath(?: \(|$)/, line) ->
        {Map.put(card, :aftermath, true), spell_text, tokens}

      # 702.180a: harmonize, casting the card from the graveyard for another cost, which a creature
      # tapped makes less by its power.
      match = Regex.run(~r/^Harmonize ((?:\{[^}]+\})+)$/i, line) ->
        {Map.put(card, :harmonize, cost(Enum.at(match, 1))), spell_text, tokens}

      # 702.34a: flashback, casting the card from the graveyard for another cost.
      match = Regex.run(~r/^Flashback(?: |—)(.+?)\.?$/, line) ->
        {Map.put(card, :flashback, cost(Enum.at(match, 1))), spell_text, tokens}

      # Beam me up: casting the card from the graveyard for another cost, returning a creature
      # to its owner's hand too, and it's exiled then.
      match = Regex.run(~r/^Beam me up ((?:\{[^}]+\})+)$/, line) ->
        {Map.put(card, :beam_up, [{:mana, mana_cost(Enum.at(match, 1))}]), spell_text, tokens}

      # Each instant and sorcery card in the graveyard has it, for its mana cost.
      line ==
          "During your main phase, each card in your graveyard has beam me up. The beam me up cost is equal to that spell's mana cost. ~ can't be beamed up to cast a spell this way." ->
        {Map.put(card, :graveyard_beam, true), spell_text, tokens}

      # 700.2: a modal activated ability, "[cost]: Choose one —" and a line for each mode. The
      # mode is chosen as it's activated, so each mode is an activated ability of its own.
      match = Regex.run(~r/^([^:"\n]+): Choose one —\n(.+)$/s, line) ->
        [_, cost, modes] = match

        modes
        |> String.split("\n")
        |> Enum.reduce(acc, fn
          "• " <> text, {card, _, _} = acc ->
            text = String.replace(text, ~r/^[A-Z][A-Za-z' ]* — /, "")
            {read, lines, tokens} = line("#{cost}: #{text}", spell?, acc)
            # (Activating it is choosing a mode, `Doppelgang.Triggers`'s `:dilemma`.)
            there = length(Map.get(card, :abilities, []))

            read =
              Map.update(read, :abilities, [], fn abilities ->
                {before, [mode | more]} = Enum.split(abilities, there)
                before ++ [Map.put(mode, :modal, true) | more]
              end)

            {read, lines, tokens}

          other, _ ->
            throw({:unsupported, other})
        end)

      # 701.67: "Waterbend {3}: ...": untapped artifacts and creatures may be tapped to pay its
      # mana, each for {1}.
      match = Regex.run(~r/^Waterbend ((?:\{[^}]+\})+(?:, [^:"]+)?): (.+)$/, line) ->
        [_, cost, text] = match
        {abilities, ability_tokens} = activated(cost(cost), text)
        abilities = for a <- abilities, do: Map.put(a, :convoke, [:waterbend])
        {add(card, :abilities, abilities), spell_text, Map.merge(tokens, ability_tokens)}

      # "{3}, {T} or {U}, {T}: ...": the same ability for either cost.
      match = Regex.run(~r/^((?:\{[^}]+\}(?:, )?)+) or ((?:\{[^}]+\}(?:, )?)+): (.+)$/, line) ->
        [_, a, b, text] = match
        line("#{b}: #{text}", spell?, line("#{a}: #{text}", spell?, acc))

      # (Not a colon inside a quoted ability: `[^:"]`.)
      match = Regex.run(~r/^([^:"]+): (.+)$/, line) ->
        [_, cost, text] = match
        cost = cost(cost)
        {abilities, ability_tokens} = activated(cost, text)
        # An ability that exiles the card from the graveyard, or returns it from there,
        # works only from there. One that discards it works only from the hand (channel,
        # 702.29-like).
        from_graveyard? =
          abilities |> Enum.flat_map(&Map.get(&1, :effects, [])) |> returns_source?()

        key =
          cond do
            :exile_from_graveyard in cost or :bottom_from_graveyard in cost or from_graveyard? ->
              :graveyard_abilities

            :discard in cost or :exile_from_hand in cost ->
              :hand_abilities

            Enum.any?(abilities, &({:put_source_from_hand} in Map.get(&1, :effects, []))) ->
              :hand_abilities

            true ->
              :abilities
          end

        {add(card, key, abilities), spell_text, Map.merge(tokens, ability_tokens)}

      spell? ->
        {card, spell_text ++ [line], tokens}

      true ->
        throw({:unsupported, line})
    end
  end

  # The keywords before and after firebending.
  # 702.174: "When this permanent enters, if its gift was promised, that player [gets it]."
  defp permanent_gift(%{gift: gift} = card) do
    gift = if gift == true, do: {:draw, 1, :each_opponent}, else: elem(gift, 1)
    trigger = trigger(on("~ enters"), [], [{:gives_gift}, gift])
    add(card, :triggers, [Map.put(trigger, :condition, :gifted)])
  end

  defp firebender([_, before, _, after_]) do
    for words <- [
          String.replace_suffix(before, ", ", ""),
          String.replace_prefix(after_, ", ", "")
        ],
        words != "",
        do: words
  end

  # What X is of "costs {X} less to cast" (`Doppelgang.Casting.reduction/3`).
  defp cost_amount("the greatest toughness among creatures you control"),
    do: {:greatest_toughness, {:creature, [{:controller, :you}]}}

  defp cost_amount(
         "the number of cards in your graveyard that are instant cards, sorcery cards, and/or have an Adventure"
       ),
       do: {:graveyard_matching, [{:any_of, [[{:types, [:instant, :sorcery]}], [:adventure]]}]}

  defp cost_amount(text) do
    case Quantity.read(text) do
      {:ok, amount} -> amount
      :error -> throw({:unsupported, "costs {X} less, where X is " <> text})
    end
  end

  # What a permanent says about the game rather than about objects (604.1, 614.1): the card
  # with it, or nil for a line that isn't one of these.
  defp statement(line, card) do
    # "Untap each creature you control during ...": all of them.
    line =
      String.replace(
        line,
        ~r/^Untap each (\w+) you control during each/,
        "Untap all \\1s you control during each"
      )

    match = fn regex -> Regex.run(regex, line) end

    cond do
      # What the card does in a draft: nothing in a game (the drafts here have no such picks).
      line == "Draft ~ face up." or
          String.starts_with?(line, "As you draft a card, you may draft an additional card") ->
        card

      # "You may cast this spell as though it had flash if you behold a Dragon as an additional cost to
      # cast it.": another way to cast it, for its mana cost and that (118.9).
      m =
          match.(
            ~r/^You may cast ~ as though it had flash if you (behold an? \w+) as an additional cost to cast it\.$/
          ) ->
        cost = [{:mana, card.mana_cost} | said_cost(Enum.at(m, 1))]
        add(card, :alternative_costs, [%{kind: :with_flash, cost: cost, condition: nil}])

      # 702.66: "Spells you cast have delve."
      line == "Spells you cast have delve." ->
        add(card, :spells_are, [{[], :delve}])

      # 603.2: "Artifacts and creatures entering the battlefield don't cause abilities to
      # trigger."
      m = match.(~r/^(.+) entering the battlefield don't cause abilities to trigger\.$/) ->
        add(card, :entering_silent, [subjects(Enum.at(m, 1), line)])

      # 614.1c, 616.1: "Lands you control enter untapped." Whoever controls the land applies
      # it last.
      m = match.(~r/^(.+) enter untapped\.$/) ->
        add(card, :others_enter_untapped, [subjects(Enum.at(m, 1), line)])

      # 614.1c: "~ enters tapped if it's not your turn."
      m = match.(~r/^~ enters tapped if (.+)\.$/) ->
        Map.put(card, :enters_tapped, {:unless, negated(condition(Enum.at(m, 1)))})

      # "~ enters tapped with a stun counter on it", "... and with three coin counters on it".
      m = match.(~r/^~ enters tapped (?:and )?with (an?|#{@number}) (\S+) counters? on it\.$/) ->
        n = if Enum.at(m, 1) in ["a", "an"], do: 1, else: number(Enum.at(m, 1))
        kind = counter_kind(List.last(m))

        card
        |> Map.put(:enters_tapped, true)
        |> Map.update(:enters_with, %{kind => n}, &Map.put(&1, kind, n))

      # "~ enters tapped and doesn't untap during your untap step."
      line == "~ enters tapped and doesn't untap during your untap step." ->
        card |> Map.put(:enters_tapped, true) |> add(:keywords, [:doesnt_untap])

      # 614.1c, 122.1b: "~ enters with your choice of two different counters on it from among
      # menace, deathtouch, and lifelink."
      m =
          match.(
            ~r/^~ enters with your choice of #{@number} different counters on it from among (.+)\.$/
          ) ->
        of =
          for kind <- m |> Enum.at(2) |> String.split(~r/, and |, | and /),
              do: {:counter, counter_kind(kind)}

        Map.put(card, :enters_choosing, %{n: number(Enum.at(m, 1)), of: of})

      # 702.82c: devour lands: "as this object enters, you may sacrifice any number of lands. This
      # permanent enters with N +1/+1 counters on it for each permanent sacrificed this way."
      m = match.(~r/^Devour(?: (land|artifact))? (\d+)$/) ->
        [_, type, n] = m
        type = if type == "", do: :creature, else: known(@types, type, "card type")
        of = {:permanent, [{:types, [type]}, :another, {:controller, :you}]}
        Map.put(card, :enters_choosing, %{devour: String.to_integer(n), of: of})

      # 702.136a: riot, "you may have this permanent enter with an additional +1/+1 counter on
      # it. If you don't, it gains haste."
      line == "Riot" ->
        Map.put(card, :enters_choosing, @riot)

      m = match.(~r/^(.+) have riot\.$/) ->
        add(card, :others_enter_choosing, [{subjects(Enum.at(m, 1), line), @riot}])

      # 614.12: "As ~ enters, choose a card type" (`Object.chosen_type`).
      line == "As ~ enters, choose a card type." ->
        Map.put(card, :choose_type, :card_type)

      # 614.12: "As ~ enters, choose another creature you control" (`Object.chosen_permanent`).
      m = match.(~r/^As ~ enters, choose (another .+ you control)\.$/) ->
        Map.put(card, :choose_permanent, requirement(Enum.at(m, 1), [:another, :a]))

      # 113.6, 101.2: "Creature spells you control can't be countered", "Instant and sorcery
      # spells you control have split second".
      m = match.(~r/^((?:.+ s|S)pells you control) (can't be countered|have split second)\.$/) ->
        keyword = if Enum.at(m, 2) =~ "split", do: :split_second, else: :cant_be_countered
        spells = String.replace_suffix(Enum.at(m, 1), " you control", "")
        filters = if spells == "Spells", do: [], else: spells_said(spells, line)
        add(card, :spells_are, [{filters, keyword}])

      # 702.51a, 702.126a: "Noncreature spells you cast have improvise."
      m = match.(~r/^(.+ spells) you cast have (convoke|improvise)\.$/) ->
        keyword = if Enum.at(m, 2) == "convoke", do: :convoke, else: :improvise
        add(card, :spells_are, [{spells_said(Enum.at(m, 1), line), keyword}])

      # 508.1c, 509.1b: "Creatures with flying can't attack you or block creatures you control."
      m = match.(~r/^(Creatures .+) can't attack you or block creatures you control\.$/) ->
        subjects = subjects(Enum.at(m, 1), line)

        card
        |> add(:attackers_barred, [subjects])
        |> add(:blockers_barred, [subjects])

      # 508.1c: "Creatures named Lightning Rager can't attack you or planeswalkers you control."
      m = match.(~r/^(.+) can't attack you or planeswalkers you control\.$/) ->
        add(card, :attackers_barred, [subjects(Enum.at(m, 1), line)])

      # 101.2: "During combat, players can't cast spells or activate abilities that aren't mana
      # abilities."
      line ==
          "During combat, players can't cast spells or activate abilities that aren't mana abilities." ->
        Map.put(card, :silent_combat, true)

      # 500.10: "Skip your draw step."
      # 106.1b: "{T}: Choose a color. Add one mana of that color for each different power among
      # creatures you control": an ability for each colour.
      m =
          match.(
            ~r/^((?:\{[^}]+\}(?:, )?)+): Choose a color\. Add one mana of that color for each different power among (.+)\.$/
          ) ->
        among = subjects(Enum.at(m, 2), line)
        cost = cost(Enum.at(m, 1))

        abilities =
          for colour <- ~w(W U B R G)a do
            cost |> mana_ability(colour) |> Map.put(:per, {:different_powers, among})
          end

        add(card, :abilities, abilities)

      # With two players there's one opponent to choose, and the game is over as soon as they lose
      # it (104.2a).
      line in [
        "As ~ transforms into ~, choose an opponent.",
        "When the chosen player loses the game, you win the game."
      ] ->
        card

      # 702.133a: jump-start, cast from the graveyard by also discarding a card, and exiled then.
      line == "Jump-start" ->
        Map.put(card, :flashback, [{:mana, card.mana_cost}, {:discard_a, :any}])

      line == "Skip your draw step." ->
        add(card, :player_has, [:no_draw_step])

      # 402.2: "Your maximum hand size is five."
      m = match.(~r/^Your maximum hand size is #{@number}\.$/) ->
        Map.put(card, :max_hand_size, number(Enum.at(m, 1)))

      # 614.1a: "If a card or token would be put into your graveyard from anywhere, exile it
      # instead."
      line ==
          "If a card or token would be put into your graveyard from anywhere, exile it instead." ->
        Map.put(card, :graveyard_exiled, %{whose: :you, counters: %{}, tokens: true})

      # 614.1a, 705: "The first time you flip one or more coins each turn, those coins come up
      # heads and you win those flips."
      line ==
          "The first time you flip one or more coins each turn, those coins come up heads and you win those flips." ->
        add(card, :player_has, [:first_flips_won])

      # "For each {B} in a cost, you may pay 2 life rather than pay that mana": of any cost its
      # controller pays (`Doppelgang.Mana.for_life/3`).
      match =
          Regex.run(
            ~r/^For each \{([WUBRG])\} in a cost, you may pay 2 life rather than pay that mana\.$/,
            line
          ) ->
        add(card, :player_has, [{:life_for, @mana[Enum.at(match, 1)]}])

      # 601.2b, 601.2f: "As an additional cost to cast green permanent spells, you may pay 2
      # life. Those spells cost {G} less to cast if you paid life this way. This effect reduces
      # only the amount of green mana you pay.": 2 life for one {G} of each such spell
      # (`Doppelgang.Mana.for_life/3`).
      match =
          Regex.run(
            ~r/^As an additional cost to cast (.+? spells), you may pay 2 life\. Those spells cost \{([WUBRG])\} less to cast if you paid life this way\. This effect reduces only the amount of (\w+) mana you pay\.$/,
            line
          ) ->
        [_, spells, symbol, colour] = match

        filters =
          with {:ok, object, []} <- Object.parse(Lexer.lex(spells)),
               {:ok, {:spell, filters}} <- Object.requirement(object) do
            filters
          else
            _ -> throw({:unsupported, line})
          end

        if @colours[colour] != @mana[symbol], do: throw({:unsupported, line})
        add(card, :player_has, [{:life_for_spells, @mana[symbol], filters}])

      # 613.1b: "You control enchanted creature" (`State.host_control/1`).
      line =~ ~r/^You control enchanted (?:creature|permanent|artifact|land|planeswalker)\.$/ ->
        Map.put(card, :controls_host, true)

      # 305.2: "You may play two additional lands on each of your turns."
      m = match.(~r/^You may play #{@number} additional lands on each of your turns\.$/) ->
        n = number(Enum.at(m, 1))
        Map.update(card, :extra_land_plays, n, &(&1 + n))

      # "As long as ~ attacked this turn, you may play the top card of your library."
      m = match.(~r/^(?:As long as ([^,]+), y|Y)ou may play the top card of your library\.$/) ->
        said = %{lands_from_library_top: true, cast_from_top: [{[], []}]}

        case Enum.at(m, 1, "") do
          "" ->
            Map.merge(card, said)

          condition ->
            while = Map.new(said, fn {field, _} -> {field, condition(condition)} end)
            card |> Map.merge(said) |> Map.update(:while, while, &Map.merge(&1, while))
        end

      # 614.1a: "If a nontoken creature an opponent controls would die, instead exile it and you
      # gain 2 life."
      m = match.(~r/^If (an? .+) would die, instead exile it and you gain (\d+) life\.$/) ->
        dying = requirement(Enum.at(m, 1), [:a])
        add(card, :dying_exiled, [{:gaining, String.to_integer(Enum.at(m, 2)), dying}])

      # 614.1a: "If an opponent would mill one or more cards, they mill that many cards plus four
      # instead.", "... they mill twice that many cards instead."
      m =
          match.(
            ~r/^If (you|an opponent|a player) would mill one or more cards, (?:you|they) mill (?:that many cards plus (\w+)|(twice) that many cards) instead\.$/
          ) ->
        change =
          case m do
            [_, _, n] -> {:plus, number(n)}
            [_, _, "", "twice"] -> {:times, 2}
          end

        add(card, :replacements, [
          %{event: :mill, whose: draws_for(Enum.at(m, 1)), change: change}
        ])

      # 614.1a: "If one or more +1/+1 counters would be put on a creature you control, twice that
      # many +1/+1 counters are put on that creature instead."
      m =
          match.(
            ~r/^If one or more (\S+) counters would be put on (.+?), twice that many \1 counters are put on (?:it|that \w+) instead\.$/
          ) ->
        [_, kind, what] = m

        add(card, :replacements, [
          %{
            event: :put_counters,
            kind: counter_kind(kind),
            affects: requirement(what, [:a]),
            change: {:times, 2}
          }
        ])

      # 106.12a, 605.1b: "Whenever you tap a nonland permanent for mana, add one mana of any type
      # that permanent produced" (a triggered mana ability, as `mana_extra`).
      m =
          match.(
            ~r/^Whenever you tap (an? .+) for mana, add one mana of any type that (?:permanent|artifact token|land) produced\.$/
          ) ->
        add(card, :mana_extra, [%{tapped: requirement(Enum.at(m, 1), [:a]), add: :produced}])

      # "Whenever a player taps a basic land for mana, that player adds one mana of any type that
      # land produced": whoever taps it.
      m =
          match.(
            ~r/^Whenever a player taps (an? .+) for mana, that player adds one mana of any type that (?:permanent|land) produced\.$/
          ) ->
        what = requirement(Enum.at(m, 1), [:a])
        add(card, :mana_extra, [%{tapped: what, add: :produced, whose: :any}])

      # 500.7, 614.10: an extra turn an opponent would begin is skipped.
      line == "If an opponent would begin an extra turn, that player skips that turn instead." ->
        add(card, :player_has, [:opponents_skip_extra_turns])

      # 119.7, 121.3: "Players can't draw cards or gain life."
      line == "Players can't draw cards or gain life." ->
        card
        |> add(:replacements, [%{event: :draw_card, whose: :any, limit: 0}])
        |> add(:player_has, [{:everyone, :cant_gain_life}])

      # 106.12b, 614.1a: "If you tap a permanent for mana, it produces three times as much of that
      # mana instead": what its mana ability adds, so many times over (`add: {:times, n}`).
      m =
          match.(
            ~r/^If you tap (an? .+) for mana, it produces (twice|three times) as much of that mana instead\.$/
          ) ->
        [_, what, times] = m
        n = if times == "twice", do: 2, else: 3
        add(card, :mana_extra, [%{tapped: requirement(what, [:a]), add: {:times, n}}])

      # 701.27, 614.1a: so many times (`Doppelgang.Events.replace/5` of the one time).
      line == "If you would proliferate, proliferate twice instead." ->
        add(card, :replacements, [%{event: :proliferate, whose: :you, change: {:times, 2}}])

      # 702.16b-e: you can't be dealt damage, enchanted or targeted by anything they control.
      line == "You have protection from each of your opponents." ->
        add(card, :player_has, [:protection_from_opponents])

      line == "If you would gain life, you gain twice that much life instead." ->
        add(card, :replacements, [%{event: :gain_life, whose: :you, change: {:times, 2}}])

      # 702.33a: a kicker cost that isn't mana, a cost its caster may pay in addition, which kicks
      # the spell (702.33d).
      m = match.(~r/^Kicker—([^{]+?)\.$/) ->
        Map.merge(card, %{
          additional_either: [said_cost(lower_first(Enum.at(m, 1))), []],
          additional_kicks: true
        })

      # 502.3: "Untap all green and/or blue creatures you control during each other player's
      # untap step."
      m = match.(~r/^Untap ((?:all|each) .+) during each other player's untap step\.$/) ->
        add(card, :untapping, [subjects(Enum.at(m, 1), line)])

      line == "Untap ~ during each other player's untap step." ->
        add(card, :untapping, [:source])

      # 106.4, 614.1a: "If you would lose unspent mana, that mana becomes red instead."
      m = match.(~r/^If you would lose unspent mana, that mana becomes (\w+) instead\.$/) ->
        add(card, :player_has, [{:lost_mana_becomes, colour(Enum.at(m, 1))}])

      # 702.24a: cumulative upkeep, "at the beginning of your upkeep, if this permanent is on the
      # battlefield, put an age counter on it. Then you may pay [cost] for each age counter on it. If
      # you don't, sacrifice it."
      m = match.(~r/^Cumulative upkeep ((?:\{[^}]+\})+)$/) ->
        pay = {:pay_mana, {:for_each, mana_cost(Enum.at(m, 1)), {:source_counters, :age}}}

        effects = [
          {:put_counters, :age, 1, :source},
          {:may, :you, [pay], [], [{:sacrifice, :source}]}
        ]

        add(card, :triggers, [trigger(on("the beginning of your upkeep"), [], effects)])

      # 702.15: "Noble creatures you control and Lesson spells you control have lifelink.": the
      # permanents, and the spells (the source of the damage a spell deals is the spell).
      m = match.(~r/^(.+ you control) and (.+ spells) you control have lifelink\.$/) ->
        [_, permanents, spells] = m
        static = static_ability(upper_first(permanents) <> " have lifelink.")

        card
        |> add(:statics, List.wrap(static || throw({:unsupported, line})))
        |> add(:spells_are, [{spells_said(spells, line), :lifelink}])

      # 106.1b: "{T}: Add {G}. If you control a creature with power 4 or greater, add {G}{G} instead.":
      # an ability for each, whichever it's for.
      m =
          match.(
            ~r/^((?:\{[^}]+\}(?:, )?)+): Add ((?:\{[WUBRGC]\})+)\. If ([^,]+), add ((?:\{[WUBRGC]\})+) instead\.$/
          ) ->
        [_, cost, less, condition, more] = m
        condition = condition(condition)

        abilities =
          for {mana, condition} <- [{less, {:not, condition}}, {more, condition}] do
            {[ability], none} = activated(cost(cost), "Add #{mana}.")
            if none != %{}, do: throw({:unsupported, line})
            Map.put(ability, :condition, condition)
          end

        add(card, :abilities, abilities)

      # "~ gets ..." said of spells: "Noncreature spells you cast cost {1} less to cast as long as
      # there are three or more Lesson cards in your graveyard."
      m = match.(~r/^(.+ spells you cast cost .+ to cast) as long as (.+)\.$/) ->
        condition = condition(Enum.at(m, 2))
        said = statement(Enum.at(m, 1) <> ".", %{}) || spells_cost(Enum.at(m, 1) <> ".")
        if Map.keys(said) != [:spell_costs], do: throw({:unsupported, line})

        card
        |> Map.merge(said)
        |> Map.update(:while, %{spell_costs: condition}, &Map.put(&1, :spell_costs, condition))

      # 509.1b: "~ can't block creatures with power 2 or greater."
      m = match.(~r/^~ can't block (creatures with .+)\.$/) ->
        add(card, :keywords, [{:cant_block_these, subjects(Enum.at(m, 1), line)}])

      # 615.12: combat damage can't be prevented, whoever deals it.
      # 509.1b: "Spiders you control get +1/+1 and can't be blocked by creatures with defender."
      m =
          match.(~r/^(.+ you control) get (\S+) and can't be blocked by creatures with (\w+)\.$/) ->
        [_, who, bonus, keyword] = m
        static = static_ability("#{who} get #{bonus}.") || throw({:unsupported, line})
        keyword = known(@keyword_atoms, keyword, "keyword")
        add(card, :statics, [%{static | keywords: [{:cant_be_blocked_by, {:keyword, keyword}}]}])

      # 615.12, 101.2: of all damage, and of every spell and ability.
      line == "Damage can't be prevented." ->
        add(card, :player_has, [{:everyone, :damage_unpreventable}])

      line == "Spells and abilities can't be countered." ->
        add(card, :player_has, [{:everyone, :nothing_countered}])

      # 106.4: "You don't lose unspent red mana as steps and phases end."
      m = match.(~r/^You don't lose unspent (\w+) mana as steps and phases end\.$/) ->
        add(card, :player_has, [{:keeps_mana, colour(Enum.at(m, 1))}])

      # 614.1b: "All damage that would be dealt to you is dealt to enchanted creature instead."
      line == "All damage that would be dealt to you is dealt to enchanted creature instead." ->
        add(card, :player_has, [:damage_to_host])

      # "If ~ was cast using web-slinging, he enters with X +1/+1 counters on him, where X is the
      # mana value of the returned creature."
      line ==
          "If ~ was cast using web-slinging, ~ enters with X +1/+1 counters on ~, where X is the mana value of the returned creature." ->
        value = {:amount, {:times_paid, :returned_value}}
        add(card, :enters_with_if, [{{:paid, :web_slinging}, %{p1p1: value}}])

      # 702.187: "Each nonland card in your graveyard has mayhem. The mayhem cost is equal to its
      # mana cost."
      line ==
          "Each nonland card in your graveyard has mayhem. The mayhem cost is equal to its mana cost." ->
        add(card, :player_has, [:graveyard_mayhem])

      # 614.1a: "If a card or token would be put into a graveyard from anywhere, exile it instead."
      line == "If a card or token would be put into a graveyard from anywhere, exile it instead." ->
        Map.put(card, :graveyard_exiled, %{whose: :any, counters: %{}, tokens: true})

      # 601.3: "Cast this spell only during combat on your turn."
      line == "Cast ~ only during combat on your turn." ->
        Map.put(card, :cast_only, {:if, {:all_of, [:your_turn, :in_combat]}})

      # "You can't cast this spell during your first, second, or third turns of the game."
      line == "You can't cast ~ during your first, second, or third turns of the game." ->
        Map.put(card, :cast_only, {:if, {:not, {:own_turn_at_most, 3}}})

      # 614.1a, 615.1: "If a source would deal damage to you, prevent that damage and put an
      # incarnation counter on ~." and "If damage would be dealt to ~, prevent that damage and put
      # that many +1/+1 counters on ~." (`Doppelgang.Damage`).
      m =
          match.(
            ~r/^If (a source would deal damage to you|damage would be dealt to ~), prevent that damage and put (an?|that many) (\S+) counters? on ~\.$/
          ) ->
        [_, whose, n, kind] = m
        to = if whose =~ "you", do: :you, else: :self
        n = if n == "that many", do: :damage, else: 1
        Map.put(card, :damage_to_counters, %{to: to, n: n, kind: counter_kind(kind)})

      line == "Combat damage can't be prevented." ->
        add(card, :player_has, [:combat_unpreventable])

      # 702.142: "Creatures you control can boast twice during each of your turns rather than
      # once."
      line == "Creatures you control can boast twice during each of your turns rather than once." ->
        add(card, :player_has, [:boast_twice])

      # 702.11b: "~ has hexproof as long as it hasn't dealt combat damage yet."
      line == "~ has hexproof as long as they haven't dealt combat damage yet." ->
        add(card, :statics, [
          %{
            affects: :self,
            condition: {:not, {:source_is, :dealt_combat_damage}},
            power: 0,
            toughness: 0,
            keywords: [:hexproof]
          }
        ])

      # 603.2d: "[As long as ..., ]if a triggered ability of a Dwarf you control triggers, that
      # ability triggers an additional time", "... of equipped creature ...": `{:of, whose}`.
      m =
          match.(
            ~r/^(?:As long as ([^,]+), i|I)f a triggered ability of (an(?:other)? .+ you control|a .+ you control|equipped creature) triggers, (?:that ability|it) triggers an additional time\.$/
          ) ->
        [_, condition, whose] = m

        whose =
          if whose == "equipped creature", do: :attached, else: requirement(whose, [:a, :another])

        card = Map.put(card, :triggers_again, {:of, whose})

        if condition == "" do
          card
        else
          while = %{triggers_again: condition(condition)}
          Map.update(card, :while, while, &Map.merge(&1, while))
        end

      # 603.2d: "As long as ~ is equipped, if a triggered ability of ~ or an Equipment attached to
      # it triggers, that ability triggers an additional time."
      line ==
          "As long as ~ is equipped, if a triggered ability of ~ or an Equipment attached to it triggers, that ability triggers an additional time." ->
        Map.put(card, :triggers_again, :own_and_equipments)

      true ->
        more_statement(line, card, match)
    end
  end

  defp more_statement(line, card, match) do
    cond do
      # 601.3: "During your turn, you may cast instant and sorcery spells from your graveyard by paying 1
      # life in addition to their other costs.": as many as they like.
      m =
          match.(
            ~r/^During your turn, you may cast instant and sorcery spells from your graveyard by paying (\d+) life in addition to their other costs\.$/
          ) ->
        extra = [{:life, String.to_integer(Enum.at(m, 1))}]
        permission = %{type: [:instant, :sorcery], max: nil, once: nil, extra: extra}
        Map.put(card, :graveyard_casting, permission)

      # 118.9: "You may pay {W}{U}{B}{R}{G} rather than pay the mana cost for spells you cast.",
      # "Once each turn, you may pay {0} rather than pay the mana cost for a spell you cast from
      # exile.": a cost the spells of a permanent's controller may be cast for (`Card.cast_for`).
      m =
          match.(
            ~r/^(Once each turn, y|Y)ou may pay ((?:\{[^}]+\})+) rather than pay the mana cost for (?:a spell|spells) you cast( from exile)?\.$/
          ) ->
        [_, once, mana | from] = m
        said = %{cost: [{:mana, mana_cost(mana)}], of: [], once: once != "Y", flash: false}
        add(card, :cast_for, [Map.put(said, :from, if(from != [], do: :exile))])

      # "You may cast creature spells with mana value 3 or less by paying {E} rather than paying
      # their mana costs. If you cast a spell this way, you may cast it as though it had flash."
      m =
          match.(
            ~r/^You may cast (.+ spells)( with mana value \d+ or less)? by paying ((?:\{[^}]+\})+) rather than paying their mana costs\.( If you cast a spell this way, you may cast it as though it had flash\.)?$/
          ) ->
        [_, spells, limit, paid | flash] = m
        limit = for [n] <- Regex.scan(~r/\d+/, limit), do: {:max_mana_value, String.to_integer(n)}

        add(card, :cast_for, [
          %{
            cost: cost("Pay " <> paid),
            of: spells_said(spells, line) ++ limit,
            once: false,
            flash: flash != [],
            from: nil
          }
        ])

      # 614.1a: "If a source you control would deal noncombat damage to a permanent or player while
      # [condition], it deals double that damage instead.", "As long as [condition], if a source you
      # control would ...": only while that holds (`Card.while`).
      m =
          match.(~r/^(If an? .+ would deal .+?) while ([^,]+), (it deals .+)$/) ||
            match.(~r/^As long as ([^,]+), (if an? .+ would deal .+)$/) ->
        {condition, said} =
          case m do
            [_, damage, condition, instead] -> {condition, "#{damage}, #{instead}"}
            [_, condition, said] -> {condition, upper_first(said)}
          end

        {%{replacements: _} = gained, [], _} = line(said, false, {%{}, [], %{}})
        while = %{replacements: condition(condition)}
        if Map.has_key?(card, :replacements), do: throw({:unsupported, line})
        card |> Map.merge(gained) |> Map.update(:while, while, &Map.merge(&1, while))

      # 601.3: "You may cast ~ from your graveyard if a non-Zombie creature died this turn. If you
      # do, ~ enters with a +1/+1 counter on it."
      m =
          match.(
            ~r/^You may cast ~ from your graveyard if ([^.]+)\.(?: If you do, (?:~|it) (enters with an? \S+ counter on it\.))?$/
          ) ->
        [_, condition | enters] = m
        more = for e <- enters, into: "", do: " If you do, it " <> e

        {card, [], %{}} =
          line("You may cast ~ from your graveyard." <> more, false, {card, [], %{}})

        Map.put(card, :from_graveyard_if, condition(condition))

      # 119.7: of the player an Aura is on.
      line == "Enchanted player can't gain life." ->
        add(card, :player_has, [{:host, :cant_gain_life}])

      # 119.7.
      line == "Players can't gain life." ->
        add(card, :player_has, [{:everyone, :cant_gain_life}])

      # 702.11b, 702.21a: permanents whose hexproof stops nobody and whose ward doesn't trigger.
      m =
          match.(
            ~r/^(.+) can be the targets of spells and abilities as though they didn't have hexproof\. Ward abilities of those creatures don't trigger\.$/
          ) ->
        static = %{condition: nil, power: 0, toughness: 0, keywords: [:exposed]}

        add(card, :statics, [
          Map.put(static, :affects, static_subject(lower_first(Enum.at(m, 1))))
        ])

      # 708.5.
      line == "You may look at face-down creatures your opponents control any time." ->
        add(card, :player_has, [:sees_face_down])

      # 709.5e: less generic mana.
      m = match.(~r/^Unlock costs you pay cost \{(\d+)\} less\.$/) ->
        add(
          card,
          :player_has,
          for(_ <- 1..String.to_integer(Enum.at(m, 1)), do: :unlocks_for_less)
        )

      # 402.2, 104.3b: two things it says.
      line ==
          "You have no maximum hand size and don't lose the game for having 0 or less life." ->
        line
        |> String.replace(" and don't", ". You don't")
        |> String.split(~r/(?<=\.) /)
        |> Enum.reduce(card, fn said, card ->
          {card, [], %{}} = line(said, false, {card, [], %{}})
          card
        end)

      # 402.2: "[As long as ...,] each opponent's maximum hand size is equal to seven minus the
      # number of those card types": of those in the graveyard of the one who says so.
      m =
          match.(
            ~r/^As long as (there are .+ card types among cards in your graveyard), each opponent's maximum hand size is equal to #{@number} minus the number of those card types\.$/
          ) ->
        [_, condition, n] = m
        size = %{opponents_hand_size: {number(n), {:card_types_among, :graveyard}}}
        while = %{opponents_hand_size: condition(condition)}
        card |> Map.merge(size) |> Map.update(:while, while, &Map.merge(&1, while))

      true ->
        nil
    end
  end

  defp sacrifice_several(n, requirement) do
    yours =
      case requirement do
        {kind, filters} when is_list(filters) -> {kind, [{:controller, :you} | filters]}
        kind -> {kind, [{:controller, :you}]}
      end

    [{:each_chosen, {n, n}, yours, [{:sacrifice, :each}]}]
  end

  # The permanents a statement is about ("artifacts and creatures", "lands you control", "all
  # green and/or blue creatures you control"), as a requirement.
  defp subjects(phrase, line) do
    with {:ok, %{determiner: determiner} = object} when determiner in [nil, :all] <-
           Object.read(lower_first(phrase)),
         {:ok, requirement} <- Object.requirement(object) do
      requirement
    else
      _ -> throw({:unsupported, line})
    end
  end

  # The filters (`Target.spell?/3`) of the spells a statement is about: "Aura and Equipment
  # spells", either kind.
  # 601.2f: what a permanent says spells cost, from the parts of its sentence
  # (`Card.spell_costs`).
  defp spell_costs(card, match, line) do
    [_, during, det, what, whose, qualifier, each_turn, mana, way, per, uncounterable, coloured] =
      match ++ List.duplicate("", 12 - length(match))

    # "The first ... each turn" (true), "the second" (2).
    first =
      case String.downcase(det) do
        "the first " -> true
        "the second " -> 2
        _ -> false
      end

    if first != false != (each_turn != ""), do: throw({:unsupported, line})

    # What's said of the spells, and what of where they're cast from and their targets.
    {said, from, targets} =
      case {String.downcase(what), qualifier} do
        {"spells", " of the chosen type"} -> {:chosen_type, nil, nil}
        {_, " from anywhere other than your hand"} -> {what, {:not, :hand}, nil}
        {_, " from " <> zones} -> {what, {:in, cast_zones(zones, line)}, nil}
        {_, " that target " <> object} -> {what, nil, requirement(object, [:a])}
        # "Each spell that's red or green": red or green spells.
        {"spell", " that's " <> colours} -> {colours <> " spells", nil, nil}
        _ -> {what <> qualifier, nil, nil}
      end

    filters =
      with phrase when is_binary(phrase) <- said,
           {:ok, object, []} <- Object.parse(Lexer.lex(lower_first(phrase))),
           {:ok, spell} <- Object.requirement(object) do
        case spell do
          :spell -> []
          {:spell, filters} -> filters
          _ -> throw({:unsupported, line})
        end
      else
        :chosen_type when first == false -> :chosen_type
        # "Aura and Equipment spells": either.
        _ when is_binary(said) and qualifier == "" -> spells_said(said, line)
        _ -> throw({:unsupported, line})
      end

    {n, less} =
      case {mana_cost(mana), way, coloured} do
        {[n], "more", ""} when is_integer(n) -> {n, nil}
        {[n], "less", ""} when is_integer(n) -> {-n, nil}
        {[_ | _] = symbols, "less", " This " <> _} -> {0, symbols}
        # 118.7c: what there's none of in the cost comes off its generic mana.
        {[_ | _] = symbols, "less", ""} -> {0, symbols ++ [:or_generic]}
        _ -> throw({:unsupported, line})
      end

    if less && not Enum.all?(less, &is_atom/1), do: throw({:unsupported, line})

    {per, targets} =
      case {per, targets} do
        {"", targets} -> {nil, targets}
        {"target", nil} -> {nil, :each}
        {per, nil} -> {reduction("for each " <> per), nil}
        _ -> throw({:unsupported, line})
      end

    change = %{
      who: if(whose == "you", do: :you, else: :opponents),
      of: filters,
      n: n,
      per: per,
      first: first,
      from: from,
      mana: less,
      targets: targets
    }

    card = add(card, :spell_costs, [change])

    card =
      cond do
        uncounterable == "" -> card
        is_list(filters) -> add(card, :spells_uncounterable, [filters])
        true -> throw({:unsupported, line})
      end

    if during == "",
      do: card,
      else:
        Map.update(
          card,
          :while,
          %{spell_costs: :your_turn},
          &Map.put(&1, :spell_costs, :your_turn)
        )
  end

  defp cast_zones(zones, line) do
    for zone <- String.split(zones, " or from ") do
      case zone do
        "graveyards" -> :graveyard
        # (The only one its controller casts from, but for a card that says otherwise.)
        "your graveyard" -> :graveyard
        "exile" -> :exile
        _ -> throw({:unsupported, line})
      end
    end
  end

  defp spells_said(phrase, line) do
    kinds =
      phrase
      |> String.replace_suffix(" spells", "")
      |> String.split(" and ")
      |> Enum.map(fn kind ->
        with {:ok, object, []} <- Object.parse(Lexer.lex("a #{lower_kind(kind)} spell")),
             {:ok, {:spell, filters}} <- Object.requirement(object) do
          filters
        else
          _ -> throw({:unsupported, line})
        end
      end)

    case kinds do
      [filters] -> filters
      _ -> [{:any_of, kinds}]
    end
  end

  # A type is capitalised at the start of a line, a subtype everywhere.
  defp lower_kind(kind),
    do: if(Map.has_key?(@subtypes, String.downcase(kind)), do: kind, else: lower_first(kind))

  defp negated({:not, condition}), do: condition
  defp negated(condition), do: {:not, condition}

  ## Sentences and clauses, each read whole

  # The sentences from here on read as one instruction, with what comes after them; or nil.
  defp more_sentences(sentence, rest, ctx) do
    run = fn regex -> Regex.run(regex, sentence) end

    cond do
      several = several_sentences([sentence | rest], ctx) ->
        several

      # 601.2c-d: "~ deals 4 damage divided as you choose among any number of targets. Tap two
      # target permanents.": the targets the damage is divided among are the last of the spell's
      # (`Target.divided_from/1`), so what's said after it is read first, and done after it.
      later =
          ctx.targets == [] && rest != [] &&
            String.contains?(sentence, " damage divided as you choose among ") &&
            targets_after(rest, ctx) ->
        damage = sentences([sentence], %{later | effects: []})
        %{damage | effects: ctx.effects ++ damage.effects ++ later.effects}

      # "You may put a land card from among them onto the battlefield tapped. If you don't, put a
      # card from among them into your hand."
      looked?(ctx) and String.starts_with?(sentence, "you may ") and
          match?(["if you don't, put a" <> _ | _], rest) ->
        ["if you don't, " <> otherwise | rest] = rest

        [{:may, _, action, _, _}] =
          sentences([sentence], %{ctx | effects: []}).effects |> looked_only()

        [other] = clause(otherwise, %{ctx | effects: []}).effects
        sentences(rest, emit(ctx, {:may, :you, action, [], [other]}))

      # "Search your library for a legendary permanent card with mana value less than ~'s power,
      # put that card onto the battlefield, then shuffle."
      match =
          run.(
            ~r/^search your library for (an? .+ card) with mana value less than ~'s power, put that card (.+)$/
          ) ->
        [_, what, put] = match

        inner =
          sentences(["search your library for #{what}, put it #{put}"], %{ctx | effects: []})

        less = {:max_mana_value, {:amount, {:plus, -1, :source_power}}}

        effects =
          for {:search_card, groups, to} <- inner.effects,
              do: {:search_card, for(g <- groups, do: g ++ [less]), to}

        if effects == [], do: throw({:unsupported, sentence})
        sentences(rest, %{inner | effects: ctx.effects ++ effects})

      # "If a Dragon is dealt damage this way, destroy it."
      match =
          is_integer(ctx.it) && run.(~r/^if an? ([A-Z]\w+) is dealt damage this way, destroy it$/) ->
        subtype = known(@subtypes, String.downcase(Enum.at(match, 1)), "subtype")
        dragon = {:permanent, [{:subtype, subtype}]}
        dealt = {:happened_this_way, [{:dealt_damage, dragon, %{}}], 1}
        sentences(rest, emit(ctx, {:if, dealt, [{:destroy, ctx.it}], []}))

      # "Then if you control four or more Treasures, sacrifice ~. If you do, create ...": both only
      # if so.
      match =
          match?(["if you do, " <> _ | _], rest) &&
            run.(~r/^(?:then )?if ([^,]+), sacrifice ~$/) ->
        ["if you do, " <> then | rest] = rest
        condition = condition(Enum.at(match, 1))
        inner = sentences([then], %{ctx | effects: []})
        must = {:must, [{:sacrifice, :source}], inner.effects}
        effect = {:if, about(condition, ctx), [must], []}
        sentences(rest, %{inner | effects: ctx.effects ++ [effect]})

      # "Exile two target creatures and/or lands you control, then return them ..."; "look at the
      # top twenty cards of your library, put any number of land cards ..., then shuffle".
      run.(
        ~r/^exile two target .+, then return them to the battlefield under their owner's control$/
      ) ||
          run.(
            ~r/^look at the top \w+ cards of your library, put any number of .+ tapped, then shuffle$/
          ) ->
        sentences(rest, plain_clause(sentence, ctx))

      # "... It gains indestructible until end of turn. Put the rest of the cards on the bottom":
      # "it" is what was put onto the battlefield.
      true ->
        more_sentence(run, sentence, rest, ctx)
    end
  end

  # Two or more sentences that say one thing together, read whole with what comes after; or nil.
  defp several_sentences(sentences, ctx) do
    case sentences do
      # "You may choose a nonland card from it. That player discards that card."
      ["you may choose " <> card, "that player discards that card" | rest] ->
        inner =
          sentences(["you choose " <> card, "that player discards that card"], %{
            ctx
            | effects: []
          })

        [{:choose_from_hand, _, _, :discard}] = inner.effects
        sentences(rest, %{inner | effects: ctx.effects ++ [{:may, :you, inner.effects, [], []}]})

      # "If the discarded card wasn't a land card, ...": the one discarded to cast the spell.
      ["if the discarded card wasn't a " <> what | rest] ->
        [_, type, then] = Regex.run(~r/^(\w+) card, (.+)$/, what)
        inner = sentences([then], %{ctx | effects: []})
        is = {:discarded_to_cast, [{:types, [known(@types, type, "card type")]}]}
        sentences(rest, %{inner | effects: ctx.effects ++ [{:if, {:not, is}, inner.effects, []}]})

      # "Mill two cards. If two cards that share a card type were milled this way, draw a card and
      # repeat this process."
      [
        "if two cards that share a card type were milled this way, draw a card and repeat this process"
        | rest
      ] ->
        {:ok, condition} =
          Conditions.read("two cards that share a card type were milled this way")

        again = {:if, condition, [{:draw, 1, :you}, :again], []}
        sentences(rest, %{ctx | effects: [{:process, ctx.effects ++ [again]}]})

      # 707.12: "Exile any number of target instant, sorcery, and/or Tamiyo planeswalker cards from your
      # graveyard. Copy them. You may cast any number of the copies.": each for its mana cost.
      [
        "exile any number of target instant, sorcery, and/or " <> more,
        "copy them",
        "you may cast any number of the copies" | rest
      ] ->
        [_, subtype] = Regex.run(~r/^(\w+) planeswalker cards from your graveyard$/, more)
        subtype = known(@subtypes, String.downcase(subtype), "subtype")

        {{:each_from, i} = each, ctx} =
          object("any number of target instant cards from your graveyard", ctx)

        kinds = [:instant, :sorcery, {:subtype, subtype}]

        targets =
          List.replace_at(ctx.targets, i, {:any_number_of, {:card_in_your_graveyard, kinds}})

        ctx =
          %{ctx | targets: targets} |> emit({:exile, each}) |> emit({:cast_copies, i, :mana_cost})

        sentences(rest, ctx)

      # "Choose two target creatures controlled by the same opponent. That player chooses one of those
      # creatures. ~ deals 5 damage to that creature, and the other can't block this turn."
      [
        "choose two target creatures controlled by the same opponent",
        "that player chooses one of those creatures",
        does
        | rest
      ] ->
        [_, n] =
          Regex.run(
            ~r/^~ deals (\d+) damage to that creature, and the other can't block this turn$/,
            does
          )

        {{:each, [i, j]}, ctx} = object("two target creatures an opponent controls", ctx)
        damage = {:damage, String.to_integer(n), i}
        sentences(rest, emit(ctx, {:they_choose, [i, j], damage, {:grant, [:cant_block], j}}))

      # "If you control a Raccoon, you may discard a card. If you do, draw a card.": both only if so.
      ["if " <> said, "if you do, " <> _ = then | rest] when ctx.it != nil or ctx.effects != [] ->
        with [_, condition, may] <- Regex.run(~r/^([^,]+), (you may .+)$/, said),
             {:ok, condition} when elem(condition, 0) in [:control, :control_at_least] <-
               Conditions.read(condition) do
          inner = sentences([may, then], %{ctx | effects: []})

          sentences(rest, %{inner | effects: ctx.effects ++ [{:if, condition, inner.effects, []}]})
        else
          _ -> nil
        end

      # 603.7: "Exile target nontoken creature. If the gift wasn't promised, return that card to the
      # battlefield under its owner's control with a +1/+1 counter on it at the beginning of the next
      # end step."
      [
        "exile target " <> _ = exile,
        "if the gift wasn't promised, return that card to the battlefield under its owner's control with " <>
          how
        | rest
      ] ->
        [_, kind] =
          Regex.run(~r/^an? (\S+) counter on it at the beginning of the next end step$/, how)

        inner = sentences([exile], %{ctx | effects: []})
        [{:exile, i}] = inner.effects
        back = {:blink_at_end, i, %{counters: %{counter_kind(kind) => 1}}}

        sentences(rest, %{inner | effects: ctx.effects ++ [{:if, :gifted, [{:exile, i}], [back]}]})

      # "If that creature is a Bird, Frog, Otter, or Rat, draw a card.": as it last was (608.2h).
      ["if what left was " <> said | rest] when is_integer(ctx.it) or ctx.targets != [] ->
        [_, kinds, then] = Regex.run(~r/^an? ((?:[A-Z]\w+, )+or [A-Z]\w+), (.+)$/, said)

        types =
          for w <- String.split(kinds, ~r/, (?:or )?/),
              do: known(@subtypes, String.downcase(w), "subtype")

        inner = sentences([then], %{ctx | effects: []})
        was = {:target_fits, :was, length(ctx.targets) - 1, [{:subtypes, types}]}
        sentences(rest, %{inner | effects: ctx.effects ++ [{:if, was, inner.effects, []}]})

      # "Choose a creature type. For each creature you control of the chosen type, create a token that's
      # a copy of that creature. Those tokens gain haste. Exile them at the beginning of the next end
      # step."
      [
        "choose a creature type",
        "for each creature you control of the chosen type, create a token that's a copy of that creature",
        "those tokens gain haste",
        "exile them at the beginning of the next end step" | rest
      ] ->
        yours = {:creature, [{:controller, :you}, {:subtypes, [:chosen]}]}

        exile = %{
          once: true,
          when: {:beginning, :end, %{}},
          until: :triggered,
          targets: [],
          effects: [{:exile, :source}]
        }

        copies = [
          {:each, yours, [{:create_copies, 1, :each, [], nil}]},
          {:become, %{keywords: [:haste], until: :indefinite}, :token},
          {:delayed, exile, :token}
        ]

        sentences(rest, emit(ctx, {:choose_kind, :creature_type, {:times, 1, copies}}))

      # "Reveal the top X cards of your library. For each card type, you may exile a card of that type from
      # among them. Put the rest into your graveyard. You may cast a spell from among the exiled cards
      # without paying its mana cost if you exiled four or more cards this way. Then put the rest of the
      # exiled cards into your hand."
      [
        "for each card type, you may exile a card of that type from among them",
        "put the rest into your graveyard",
        "you may cast a spell from among the exiled cards without paying its mana cost if you exiled " <>
            many,
        "then put the rest of the exiled cards into your hand" | rest
      ] ->
        [_, n] = Regex.run(~r/^#{@number} or more cards this way$/, many)

        ctx =
          Enum.reduce(Enum.sort(@type_atoms), ctx, fn type, ctx ->
            emit(ctx, {:put_from_among, [type], {0, 1}, :exile})
          end)

        enough = {:amount_at_least, {:amount, {:exiled_cards_this_way, :any}}, number(n)}

        ctx
        |> emit({:put_rest, :graveyard})
        |> emit({:if, enough, [{:cast_among, :this_way, 1, :free}], []})
        |> emit({:exiled_to_hand, :any})
        |> then(&sentences(rest, &1))

      # "Put a +1/+1 counter on a creature you control. It gains vigilance and trample until end of turn."
      ["put a " <> what, "it gains " <> gains | rest]
      when binary_part(what, byte_size(what), -33) == "counter on a creature you control" ->
        with [_, kind] <- Regex.run(~r/^(\S+) counter on a creature you control$/, what) do
          gain = sentences(["it gains " <> gains], %{ctx | effects: [], it: :each})
          does = [{:put_counters, counter_kind(kind), 1, :each} | gain.effects]
          chosen = {:each_chosen, {1, 1}, {:creature, [{:controller, :you}]}, does}
          sentences(rest, emit(ctx, chosen))
        end

      # 400.7: one thing they may do.
      ["you may exile it, then return it to the battlefield under its owner's control" | rest]
      when ctx.it == :subject ->
        sentences(rest, emit(ctx, {:may, :you, [{:blink, :subject}], [], []}))

      # "Then for each blight counter on it, each opponent loses 4 life unless ...": as many times.
      ["then for each " <> each | rest] ->
        with [_, kind, does] <-
               Regex.run(~r/^(\S+) counter on (?:it|~), (each opponent .+ unless .+)$/, each) do
          inner = sentences([does], %{ctx | effects: []})
          times = {:times, {:amount, {:source_counters, counter_kind(kind)}}, inner.effects}
          sentences(rest, %{inner | effects: ctx.effects ++ [times]})
        end

      # "Return another creature you control to its owner's hand. If you do, put a +1/+1 counter on ~.
      # Otherwise, you may return ~ to its owner's hand."
      ["return another " <> _ = back, "if you do, " <> then, "otherwise, " <> otherwise | rest] ->
        action = sentences([back], %{ctx | effects: []})

        case action.effects do
          [{:return_chosen, _}] ->
            inner = sentences([then], %{ctx | effects: []})
            other = sentences([otherwise], %{ctx | effects: []})
            sentences(rest, emit(ctx, {:must, action.effects, inner.effects, other.effects}))

          _ ->
            nil
        end

      # "Look at the top card of your library. If it's a land card, you may put it onto the battlefield
      # tapped. Otherwise, put it into your hand."
      [
        "look at the top card of your library",
        "if it's a land card, you may put it onto the battlefield tapped",
        "otherwise, put it into your hand" | rest
      ] ->
        play = {:may, :you, [{:put_from_among, [:land], {1, 1}, :battlefield_tapped}], [], []}
        take = {:put_from_among, [:any], {1, 1}, :hand}

        ctx
        |> emit({:look_top, 1})
        |> emit({:if, {:looked_is, :land}, [play], [take]})
        |> then(&sentences(rest, &1))

      # "Look at twice X cards from the top of your library. Put X cards from among them into your hand
      # and the rest into your graveyard."
      [
        "look at twice X cards from the top of your library",
        "put X cards from among them into your hand and the rest into your graveyard" | rest
      ] ->
        x = {:amount, :x}

        ctx
        |> emit({:look_top, {:amount, {:times, 2, :x}}})
        |> emit({:put_from_among, [:any], {x, x}, :hand})
        |> emit({:put_rest, :graveyard})
        |> then(&sentences(rest, &1))

      # "Look at the top five cards of your library. You may reveal a creature card with mana value 3 or
      # less from among them. You may put it onto the battlefield if it's your turn. If you don't put it
      # onto the battlefield, put it into your hand."
      [
        look,
        "you may reveal " <> what,
        "you may put it onto the battlefield if it's your turn",
        "if you don't put it onto the battlefield, put it into your hand" | rest
      ] ->
        [_, n] = Regex.run(~r/^look at the top #{@number} cards of your library$/, look)
        ctx = emit(ctx, {:look_top, number(n)})
        inner = clause("put #{what} into your hand", %{ctx | effects: []})
        [{:put_from_among, kinds, {1, 1}, :hand}] = inner.effects
        take = &{:put_from_among, kinds, {0, 1}, &1}
        either = {:choose_quality, [:battlefield, :hand_revealed], take.(:chosen)}
        sentences(rest, emit(ctx, {:if, :your_turn, [either], [take.(:hand_revealed)]}))

      # "... until you exile a nonland card. You may cast that card by discarding a card rather than
      # paying its mana cost.", "... by paying an amount of {E} equal to its mana value rather than
      # ...": that's paid, and it's cast for nothing else, as the ability resolves (608.2g).
      [
        "exile cards from the top of your library until you exile a nonland card",
        "you may cast that card by " <> paying | rest
      ] ->
        cost =
          case String.replace_suffix(paying, " rather than paying its mana cost", "") do
            "discarding a card" ->
              {:discard, 1, :you}

            "paying an amount of {E} equal to its mana value" ->
              {:pay_energy, {:amount, :exiled_this_way_mana_value}}

            _ ->
              throw({:unsupported, paying})
          end

        ctx
        |> emit({:exile_top_until, :nonland, :you})
        |> emit({:may, :you, [cost, {:cast_among, :this_way, 1, :free}], [], []})
        |> then(&sentences(rest, &1))

      # "Then if the gift was promised and that creature isn't legendary, create a token that's a copy of
      # that creature, except it's 1/1."
      ["then if the gift was promised and that creature isn't legendary, " <> then | rest] ->
        inner = sentences([then], %{ctx | effects: []})
        plain = {:all_of, [:gifted, {:entered_fits, [{:not_supertype, :legendary}]}]}
        sentences(rest, %{inner | effects: ctx.effects ++ [{:if, plain, inner.effects, []}]})

      # 601.3e, 614.1a: a permission, and what becomes of the cards whether it's used or not.
      ["you may cast spells from your graveyard this turn and they're exiled" | rest] ->
        ctx =
          ctx |> emit({:may_play_from_graveyard, :spells}) |> emit({:exile_instead_of_graveyard})

        sentences(rest, ctx)

      # 708.8: "Reveal target face-down permanent. If it's a creature card, you may turn it face up."
      [
        "reveal target face-down permanent",
        "if it's a creature card, you may turn it face up" | rest
      ] ->
        {i, ctx} = object("target face-down permanent", ctx)
        sentences(rest, emit(ctx, {:may, :you, [{:turn_face_up, i}], [], []}))

      # "Destroy target creature. If a creature card is put into a graveyard this way, return it to
      # the battlefield under your control."
      [
        "if a creature card is put into a graveyard this way, return it to the battlefield under your control"
        | rest
      ]
      when is_integer(ctx.it) ->
        card = {:put_in_graveyard, [:anyones, {:types, [:creature]}]}
        back = {:return_card, card, %{tapped: false, counters: %{}, control: :you}}
        sentences(rest, emit(%{ctx | it: :entered}, back))

      # "Return it to the battlefield if it's an artifact creature card. Otherwise, return it to
      # the battlefield and it's a 3/3 Robot artifact creature with flying."
      [
        "return it to the battlefield if it's an artifact creature card",
        "otherwise, return it to the battlefield and it's " <> what
        | rest
      ]
      when is_integer(ctx.it) ->
        back = {:return_card, ctx.it, %{tapped: false, counters: %{}, control: :you}}
        gains = what |> becomes() |> Map.put(:until, :indefinite)
        changed = put_elem(back, 2, Map.put(elem(back, 2), :gains, gains))
        fits = {:target_fits, :now, ctx.it, [{:types, [:creature]}]}
        sentences(rest, emit(ctx, {:if, fits, [back], [changed]}))

      # "Gain control of all artifacts your opponents control until end of turn. Untap them. They
      # gain haste until end of turn."
      [gain, "untap them", "they gain haste until end of turn" | rest] ->
        case Regex.run(~r/^gain control of (all .+) until end of turn$/, gain) do
          [_, all] ->
            {:ok, object} = Object.read(all)
            {:ok, requirement} = Object.requirement(object)
            actions = [{:gain_control, :each}, {:untap, :each}, {:grant, [:haste], :each}]
            sentences(rest, emit(ctx, {:each, requirement, actions}))

          nil ->
            nil
        end

      # "You may search your library for a Food card, ... If you don't put a card into your hand
      # this way, ...": whether they looked or not.
      [search, "if you don't put a card into your hand this way, " <> otherwise | rest] ->
        inner = sentences([search], ctx)
        none = {:not, {:put_this_way, :hand, []}}
        other = sentences([otherwise], %{inner | effects: []})
        sentences(rest, %{other | effects: inner.effects ++ [{:if, none, other.effects, []}]})

      # "Exile up to one target artifact you control and up to one target creature you control.
      # Then return them to the battlefield under their owners' control."
      [exile, "then return them to the battlefield under their owners' control" | rest] ->
        case Regex.run(~r/^exile (up to one target .+) and (up to one target .+)$/, exile) do
          [_, a, b] ->
            {i, ctx} = object(a, ctx)
            {j, ctx} = object(b, ctx)
            sentences(rest, emit(ctx, {:blink, [i, j]}))

          nil ->
            nil
        end

      # "Return target creature card from your graveyard to your hand. If ~'s sneak cost was paid
      # this turn, instead return that card to the battlefield."
      [
        "return target " <> _ = back,
        "if ~ sneak cost was paid this turn, instead return that card to the battlefield" | rest
      ] ->
        inner = clause(back, %{ctx | effects: []})
        [{:return_to_hand, i}] = inner.effects
        sneaked = {:all_of, [{:paid, :sneak}, {:source_is, :entered_this_turn}]}
        effect = {:if, sneaked, [{:return_to_battlefield, i}], inner.effects}
        sentences(rest, %{inner | effects: ctx.effects ++ [effect]})

      # "Exile up to one other target creature. At the beginning of the next end step, you may pay
      # {3}{B}. If you don't, return that card to the battlefield under its owner's control."
      [
        exile,
        "at the beginning of the next end step, you may pay " <> mana,
        "if you don't, return that card to the battlefield under its owner's control"
        | rest
      ] ->
        inner =
          sentences(
            [
              exile,
              "at the beginning of the next end step, return that card to the battlefield under its owner's control"
            ],
            ctx
          )

        {before, [{:delayed, trigger, about}]} = Enum.split(inner.effects, -1)
        pay = [{:pay_mana, mana_cost(mana)}]
        trigger = Map.update!(trigger, :effects, &[{:may, :you, pay, [], &1}])
        sentences(rest, %{inner | effects: before ++ [{:delayed, trigger, about}]})

      # "You may pay life equal to its power. If you do, put that many +1/+1 counters on it."
      [
        "you may pay life equal to its power",
        "if you do, put that many " <> counters
        | rest
      ]
      when ctx.it == :subject ->
        [_, kind] = Regex.run(~r/^(\S+) counters on it$/, counters)
        power = {:amount, {:power, :subject}}
        put = [{:put_counters, counter_kind(kind), power, :subject}]
        sentences(rest, emit(ctx, {:may, :you, [{:pay_life, power}], put, []}))

      # "Choose a creature card and/or a land card": each of them, or not.
      [
        "you may put a creature card and/or a land card from your hand onto the battlefield"
        | rest
      ] ->
        ctx =
          for type <- [:creature, :land], reduce: ctx do
            ctx -> emit(ctx, {:may, :you, [{:put_from_hand, type, nil, false}], [], []})
          end

        sentences(rest, ctx)

      # "Return a creature card exiled with ~ to the battlefield under your control. Return each
      # other card exiled with ~ to its owner's hand."
      [
        "return a creature card exiled with ~ to the battlefield under your control",
        "return each other card exiled with ~ to its owner's hand" | rest
      ] ->
        chosen = {:card_exiled_with_source, [:creature], []}

        ctx
        |> emit({:put_chosen, chosen, {1, 1}, :battlefield})
        |> emit({:return_exiled, :hand})
        |> then(&sentences(rest, &1))

      # "Reveal cards from the top of your library until you reveal a creature card. Put that card
      # onto the battlefield tapped and attacking and the rest on the bottom ..." (508.4).
      [
        "reveal cards from the top of your library until you reveal a creature card",
        "put that card onto the battlefield tapped and attacking and the rest on the bottom of your library in a random order"
        | rest
      ] ->
        to = {:battlefield_attacking, :bottom_random}
        sentences(rest, emit(ctx, {:reveal_until, :creature, to, :you}))

      # "Add that much {R}. Until end of turn, you don't lose this mana as steps and phases end."
      [
        "add that much {" <> mana,
        "until end of turn, you don't lose this mana as steps and phases end" | rest
      ]
      when ctx.event_amount ->
        colour = @mana[String.trim_trailing(mana, "}")]
        amount = {:amount, :event}
        sentences(rest, emit(ctx, {:add_mana_of, colour, amount, :kept}))

      # "Destroy target artifact or creature. If its mana value was 4 or less, ...": as it last
      # existed (608.2h).
      ["if its mana value was " <> what | rest] when is_integer(ctx.it) ->
        case Regex.run(~r/^(\d+) or less, (.+)$/, what) do
          [_, n, then] ->
            inner = sentences([then], %{ctx | effects: []})
            condition = {:mana_value_at_most, ctx.it, String.to_integer(n)}
            effect = {:if, condition, inner.effects, []}
            sentences(rest, %{inner | effects: ctx.effects ++ [effect]})

          nil ->
            nil
        end

      # "Destroy target creature or enchantment. If an enchantment was destroyed this way, ...".
      ["if an enchantment was destroyed this way, " <> then | rest] when is_integer(ctx.it) ->
        inner = sentences([then], %{ctx | effects: []})

        destroyed =
          {:all_of, [{:target_was, ctx.it, :enchantment}, {:left_for, ctx.it, :graveyard}]}

        sentences(rest, %{inner | effects: ctx.effects ++ [{:if, destroyed, inner.effects, []}]})

      # "Create three ... tokens. If this spell's sneak cost was paid, they enter tapped and
      # attacking."
      ["if ~'s sneak cost was paid, they enter tapped and attacking" | rest] ->
        {before, [{:create_tokens, n, token}]} = Enum.split(ctx.effects, -1)
        attacking = [{:create_attacking_tokens, n, token}]
        effect = {:if, {:paid, :sneak}, attacking, [{:create_tokens, n, token}]}
        sentences(rest, %{ctx | effects: before ++ [effect]})

      # "Put up to one target creature card from that player's graveyard onto the battlefield under
      # your control. It enters tapped and attacking that player."
      [put, "it enters tapped and attacking that player" | rest] ->
        inner = sentences([put], ctx)

        case Enum.split(inner.effects, -1) do
          {before, [{:return_to_battlefield, i}]} ->
            how = %{tapped: true, attacking: true, counters: %{}, control: :you}
            sentences(rest, %{inner | effects: before ++ [{:return_card, i, how}]})

          _ ->
            nil
        end

      # 701.24: "each player may shuffle their hand and graveyard into their library, then each
      # player who does draws seven cards" (in turn order, 101.4).
      [
        "each player may shuffle their hand and graveyard into their library, then each player who does draws " <>
          drawn
        | rest
      ] ->
        n = drawn |> String.replace_suffix(" cards", "") |> number()
        shuffle = {:zones_to_library, [:hand, :graveyard], :you}
        may = {:may, :you, [shuffle], [{:draw, n, :you}], []}

        ctx
        |> emit({:by, :you, may})
        # (What they choose to do is theirs to do, too.)
        |> emit({:by, :each_opponent, put_elem(may, 2, [{:by, :each_opponent, shuffle}])})
        |> then(&sentences(rest, &1))

      # "Put a +1/+1 counter on target creature that crewed it this turn. Then if that creature is a
      # Mutant, Ninja, or Turtle, double the number of +1/+1 counters on it."
      ["then if that creature is a" <> of | rest] when is_integer(ctx.it) ->
        with [_, kinds, last] <-
               Regex.run(~r/^n? ((?:[A-Z]\w+, )*(?:or )?[A-Z]\w+), (double .+)$/, of) do
          subtypes =
            for [kind] <- Regex.scan(~r/[A-Z]\w+/, kinds),
                do: known(@subtypes, String.downcase(kind), "subtype")

          inner = sentences([last], %{ctx | effects: []})
          fits = {:target_fits, :now, ctx.it, [{:subtypes, subtypes}]}
          sentences(rest, %{inner | effects: ctx.effects ++ [{:if, fits, inner.effects, []}]})
        else
          _ -> nil
        end

      # "Exile the top two cards of your library. If this spell's additional cost was paid, exile
      # the top three cards instead."
      [
        "exile the top " <> _ = exile,
        "if ~'s additional cost was paid, exile the top " <> more | rest
      ] ->
        with [_, n] <- Regex.run(~r/^exile the top (\w+) cards of your library$/, exile),
             [_, m] <- Regex.run(~r/^(\w+) cards instead$/, more) do
          [few, many] = for k <- [n, m], do: [{:exile_top, number(k), :you}]
          ctx = emit(ctx, {:if, {:paid, :additional}, many, few})

          case rest do
            ["until the end of your next turn, you may play those cards" | rest] ->
              play = {:may_play_exiled, :this_way, :next_turn, :play, :mana_cost, :you}
              sentences(rest, emit(ctx, play))

            _ ->
              nil
          end
        else
          _ -> nil
        end

      # "When that creature dies this turn, exile a number of cards from the top of your library equal
      # to its power, then choose a card exiled this way. Until the end of your next turn, you may play
      # that card."
      [
        "when that creature dies this turn, exile a number of cards from the top of your library equal to its power, then choose a card exiled this way",
        "until the end of your next turn, you may play that card"
        | rest
      ] ->
        inner =
          sentences(["when that creature dies this turn, draw a card"], %{ctx | effects: []})

        [{:delayed, trigger, about}] = inner.effects

        effects = [
          {:exile_top, {:amount, {:power, :subject}}, :you},
          {:may_play_exiled, :this_way, :next_turn, {:chosen, :play}, :mana_cost, :you}
        ]

        delayed = {:delayed, %{trigger | effects: effects}, about}
        sentences(rest, %{inner | effects: ctx.effects ++ [delayed]})

      # "Exile that many cards from the top of your library. Until your next end step, you may play
      # those cards.": as many as the creature that triggered the ability had counters.
      [
        "exile that many cards from the top of your library",
        "until your next end step, you may play those cards" | rest
      ]
      when ctx.it in [:subject, :subject_card] ->
        ctx
        |> emit({:exile_top, {:amount, {:subject_counters, :any}}, :you})
        |> emit({:may_play_exiled, :this_way, :next_end_step, :play, :mana_cost, :you})
        |> then(&sentences(rest, &1))

      # "Each opponent exiles cards from the top of their library until they have exiled cards with
      # total mana value 5 or greater this way. Until end of turn, you may cast cards exiled this way
      # without paying their mana costs."
      [
        "each opponent exiles cards from the top of their library until they have exiled cards with total mana value " <>
            n,
        "until end of turn, you may cast cards exiled this way without paying their mana costs"
        | rest
      ] ->
        {n, " or greater this way"} = Integer.parse(n)

        ctx
        |> emit({:exile_top_until, {:total_mana_value, n}, :each_opponent})
        |> emit({:may_play_exiled, :this_way, :this_turn, :cast, :free, :you})
        |> then(&sentences(rest, &1))

      # "You may cast that card without paying its mana cost if the spell's mana value is less than or
      # equal to the amount of life you gained this turn. Otherwise, put it into your hand."
      [
        "you may cast that card without paying its mana cost if the spell's mana value is " <>
            limit,
        "otherwise, put it into your hand"
        | rest
      ]
      when ctx.it == :exiled ->
        most =
          case limit do
            "less than or equal to " <> most -> {:amount, amount(most)}
            # (`plus` of -1: less than none is no card at all.)
            "under " <> most -> {:amount, {:plus, -1, amount(most)}}
            "at most " <> most -> String.to_integer(most)
            _ -> throw({:unsupported, limit})
          end

        pay = {:max_mana_value, most, :free}

        ctx
        |> emit({:cast_among, {:this_way, :nonland}, 1, pay})
        |> emit({:exiled_to_hand, :nonland})
        |> then(&sentences(rest, &1))

      # "Look at the top card of your library. If it's a card of the chosen type, you may reveal it
      # and put it into your hand. If you don't put the card into your hand, you may put it into your
      # graveyard."
      [
        "look at the top card of your library",
        "if it's a card of the chosen type, you may reveal it and put it into your hand",
        "if you don't put the card into your hand, you may put it into your graveyard" | rest
      ] ->
        kept = {:not, {:put_this_way, :hand, []}}
        away = {:may, :you, [{:mill, 1, :you}], [], []}

        ctx
        |> emit({:look_top, 1})
        |> emit({:put_from_among, [:chosen_type], {0, 1}, :hand_revealed})
        |> emit({:if, kept, [away], []})
        |> then(&sentences(rest, &1))

      # "When this enters, exile any number of target creatures. At the beginning of the next end
      # step, return those cards to the battlefield tapped under their owners' control."
      [
        "exile any number of target creatures",
        "at the beginning of the next end step, return those cards to the battlefield tapped under their owners' control"
        | rest
      ] ->
        ctx = clause("exile any number of target creatures", ctx)
        {before, [{:exile, each}]} = Enum.split(ctx.effects, -1)
        sentences(rest, %{ctx | effects: before ++ [{:blink_at_end, each, :tapped}]})

      # "You may put a -1/-1 counter on a creature you control. If you do, create a tapped and
      # attacking token that's a copy of the blighted creature, except ...": of the one chosen.
      [
        "you may put " <> put,
        "if you do, create a tapped and attacking token that's a copy of the blighted creature" <>
          except
        | rest
      ] ->
        [{:each_chosen, count, of, actions}] = clause("put " <> put, %{ctx | effects: []}).effects

        inner =
          clause("create a token that's a copy of target creature#{except}", %{
            ctx
            | effects: [],
              targets: []
          })

        [{:create_copies, 1, 0, except, _}] = inner.effects
        copy = {:create_copies, 1, :each, except, :attacking}
        chosen = {:each_chosen, count, of, actions ++ [copy]}
        sentences(rest, emit(ctx, {:may, :you, [chosen], [], []}))

      # "Search your library for up to X basic land cards, where X is .... Reveal those cards, put
      # them into your hand, then shuffle."
      [
        "search your library for up to X basic land cards",
        "reveal those cards, put them into your hand, then shuffle"
        | rest
      ] ->
        search = {:search_land, %{types: :any, basic: true}, :hand}
        sentences(rest, emit(ctx, {:repeated, {:amount, :x}, search}))

      [
        "search your library for up to X basic land cards",
        "put those cards onto the battlefield tapped, then shuffle"
        | rest
      ] ->
        search = {:search_land, %{types: :any, basic: true}, :battlefield_tapped}
        sentences(rest, emit(ctx, {:repeated, {:amount, :x}, search}))

      # "Look at the top three cards of your library. Put one of those cards into your hand and the
      # rest on the bottom ... Put each of those cards into your hand instead if [condition]."
      [look, put, "put each of those cards into your hand instead if " <> condition | rest]
      when binary_part(look, 0, 4) == "look" ->
        some = sentences([look, put], %{ctx | effects: []})
        [{:dig, n, nil, {1, 1}, :hand, :bottom, :you}] = some.effects
        all = [{:look_top, n}, {:put_from_among, [:any], :all, :hand}]
        term = {:if, condition(condition), all, some.effects}
        sentences(rest, emit(%{some | effects: ctx.effects}, term))

      # "Reveal cards from the top of your library until you reveal X permanent cards. Put any number
      # of those permanent cards onto the battlefield, then put the rest of the revealed cards on the
      # bottom of your library in a random order."
      [
        "reveal cards from the top of your library until you reveal X permanent cards",
        "put any number of those permanent cards onto the battlefield, then put the rest of the revealed cards on the bottom of your library in a random order"
        | rest
      ] ->
        sentences(
          [
            "reveal the top X cards of your library",
            "put any number of permanent cards from among them onto the battlefield",
            "put the rest on the bottom of your library in a random order" | rest
          ],
          ctx
        )
        |> Map.update!(:effects, fn effects ->
          until = {:amount, {:cards_until, :permanent, :x}}

          for effect <- effects do
            case effect do
              {:look_top, _} -> {:look_top, until}
              {:look_top, _, how} -> {:look_top, until, how}
              effect -> effect
            end
          end
        end)

      # "You may copy it. If you do, those spells gain wither. You may choose new targets for the
      # copy."
      [
        "you may copy it",
        "if you do, those spells gain " <> keyword,
        "you may choose new targets for the copy" | rest
      ]
      when ctx.it == :subject ->
        gain = {:spells_gain, has_keywords([keyword])}
        copy = {:copy_spell, :subject, 1}
        sentences(rest, emit(ctx, {:may, :you, [gain], [copy, gain], []}))

      # "For each player, you choose a creature that player controls. Then each player sacrifices all
      # other creatures they control that don't share a creature type with the chosen creature they
      # control."
      [
        "for each player, you choose a creature that player controls",
        "then each player sacrifices all other creatures they control that don't share a creature type with the chosen creature they control"
        | rest
      ] ->
        for whose <- [:opponent, :you], reduce: ctx do
          ctx ->
            creature = {:creature, [{:controller, whose}]}
            emit(ctx, {:each_chosen, {1, 1}, creature, [{:sacrifice_unlike, :each}]})
        end
        |> then(&sentences(rest, &1))

      # "You may put a creature card with total power and toughness 5 or less from your hand onto the
      # battlefield. That creature gains haste. At the beginning of the next end step, sacrifice that
      # creature."
      [
        "you may put a creature card with total power and toughness " <> most,
        "that creature gains haste",
        "at the beginning of the next end step, sacrifice that creature" | rest
      ] ->
        {n, " or less from your hand onto the battlefield"} = Integer.parse(most)

        # (As Sneak Attack's, of a creature card that small.)
        inner =
          sentences(
            [
              "you may put a creature card from your hand onto the battlefield",
              "that creature gains haste",
              "sacrifice it at the beginning of the next end step"
            ],
            %{ctx | effects: []}
          )

        any = {:put_from_hand, :creature, nil, false}
        small = {:put_from_hand, {:creature, [{:max_total_pt, n}]}, nil, false}

        sentences(rest, %{inner | effects: ctx.effects ++ replace_term(inner.effects, any, small)})

      # "Exile that card with a dream counter on it instead of putting it into your graveyard as it
      # resolves" (608.2n), said of the spell that triggered the ability.
      ["exile that card with a " <> counter | rest] when ctx.it == :subject ->
        case Regex.run(
               ~r/^(\w+) counter on it instead of putting it into your graveyard as it resolves$/,
               counter
             ) do
          [_, kind] -> sentences(rest, emit(ctx, {:then_exile_subject, counter_kind(kind)}))
          nil -> nil
        end

      # "That player loses 3 life. That player searches their library for a card, puts it into their
      # hand, then shuffles." (701.23, by whom the ability is about.)
      [
        "that player searches their library for a card, puts it into their hand, then shuffles"
        | rest
      ]
      when ctx.player != nil ->
        inner =
          sentences(["search your library for a card, put it into your hand, then shuffle"], %{
            ctx
            | effects: []
          })

        theirs = for effect <- inner.effects, do: {:by, ctx.player, effect}
        sentences(rest, %{ctx | effects: ctx.effects ++ theirs})

      # "~ becomes the color of your choice and gains hexproof from that color."
      [
        "~ becomes the color of your choice until end of turn",
        "it gains hexproof from that color until end of turn"
        | rest
      ] ->
        sentences(
          [
            "~ becomes the color of your choice and gains hexproof from that color until end of turn"
            | rest
          ],
          ctx
        )

      # "Exchange control of two other target creatures controlled by different players."
      [first | rest]
      when first in [
             "exchange control of two other target creatures controlled by different players",
             "you may exchange control of two other target creatures controlled by different players"
           ] ->
        i = length(ctx.targets)
        other = {:creature, [:another]}
        targets = [other, {:related, :other_controller, i, other}]
        exchange = {:exchange_control, i, i + 1}
        may? = String.starts_with?(first, "you may ")
        effect = if may?, do: {:may, :you, [exchange], [], []}, else: exchange
        sentences(rest, emit(%{ctx | targets: ctx.targets ++ targets}, effect))

      # "Exile up to one target creature you own, then return it to the battlefield under your
      # control tapped and attacking."
      [exile_and_return | rest] ->
        more = " to the battlefield under your control tapped and attacking"

        with [_, what] <-
               Regex.run(~r/^exile (.*target .+), then return it#{more}$/, exile_and_return) do
          {i, ctx} = object(what, ctx)
          sentences(rest, emit(ctx, {:flicker, i, %{tapped: true, attacking: true}}))
        else
          _ -> later_sentences(sentences, ctx)
        end
    end
  end

  # One sentence that has to be read whole, not in the parts its "and" or "then" would make of it.
  defp later_sentences([sentence | rest], ctx) do
    with %{} = ctx <- whole_sentence(sentence, ctx), do: sentences(rest, ctx)
  end

  defp whole_sentence(text, ctx) do
    cond do
      match =
          Regex.run(
            ~r/^(.*target creature) gets ([+-]\d+)\/([+-]\d+) and loses all creature types until end of turn$/,
            text
          ) ->
        [_, what, p, t] = match
        {what, ctx} = object(what, ctx)

        ctx
        |> emit({:pump, String.to_integer(p), String.to_integer(t), what})
        |> emit({:become, %{no_creature_types: true, keywords: []}, what})

      # "Target player mills five cards, then puts each Goblin card milled this way into their
      # hand."
      match =
          Regex.run(
            ~r/^(target player|you) mills? #{@number} cards, then puts? each (\w+) card milled this way into (?:their|your) hand$/,
            text
          ) ->
        [_, who, n, type] = match
        {who, ctx} = player(who, ctx)
        subtype = known(@subtypes, String.downcase(type), "subtype")

        ctx
        |> emit({:mill, number(n), who})
        |> emit({:milled_to_hand, [{:subtype, subtype}], who})

      true ->
        nil
    end
  end

  # What the sentences read by themselves, if they have targets; or nil.
  defp targets_after(sentences, ctx) do
    case sentences(sentences, %{ctx | effects: []}) do
      %{targets: [_ | _]} = read -> read
      _ -> nil
    end
  catch
    {:unsupported, _} -> nil
  end

  defp looked_only(effects), do: effects

  defp more_sentence(run, sentence, rest, ctx) do
    cond do
      # "You may reveal a creature card with mana value 3 or less from among them and put it into
      # your hand" (401.2: revealed to all).
      m =
          looked?(ctx) &&
            run.(
              ~r/^you may reveal (an? .+?|any number of .+?|up to .+?) from among them and put (?:it|them) into your hand$/
            ) ->
        inner =
          clause("put #{Enum.at(m, 1)} from among them into your hand", %{ctx | effects: []})

        [{:put_from_among, kinds, count, :hand}] = inner.effects
        sentences(rest, emit(ctx, {:put_from_among, kinds, up_to(count), :hand_revealed}))

      # "You may exile a nonland card from among them", "You may put a Human creature card from among
      # them onto the battlefield tapped and attacking": up to one.
      m =
          looked?(ctx) &&
            run.(~r/^you may (exile .+ from among them|put .+ from among them .+ and attacking)$/) ->
        # "Exile a nonland card from among them", "... onto the battlefield tapped and attacking":
        # read as put somewhere simpler, and then where it goes.
        {some, to} =
          case Enum.at(m, 1) do
            "exile " <> what -> {"put #{what} into your hand", fn _ -> :exile end}
            put -> attacking(put)
          end

        inner = clause(some, %{ctx | effects: []})

        inner = %{
          inner
          | effects:
              for e <- inner.effects do
                case e do
                  {:put_from_among, kinds, count, where} ->
                    {:put_from_among, kinds, count, to.(where)}

                  e ->
                    e
                end
              end
        }

        case inner.effects do
          [{:put_from_among, kinds, count, to}] ->
            exiled? = to == :exile

            {then, rest} =
              case rest do
                ["if you do, it becomes plotted" | rest] when exiled? ->
                  {[{:if, {:event_now, :exiled_card}, [{:becomes_plotted}], []}], rest}

                rest ->
                  {[], rest}
              end

            ctx = emit(ctx, {:put_from_among, kinds, up_to(count), to})
            ctx = Enum.reduce(then, ctx, &emit(&2, &1))
            it = if exiled? or to == :hand, do: ctx.it, else: :entered
            sentences(rest, %{ctx | it: it})

          _ ->
            nil
        end

      # "Draw a card if its power is 3 or greater. Otherwise, put two +1/+1 counters on it."
      m = run.(~r/^([^,]+) if (its power is .+)$/) ->
        sentences(["if #{Enum.at(m, 2)}, #{Enum.at(m, 1)}" | rest], ctx)

      # "Each opponent discards a card, loses 2 life, and exiles the top three cards of their
      # library": one after another.
      m = run.(~r/^(each opponent|each player) (\w+s [^,]+), (\w+s [^,]+), and (\w+s .+)$/) ->
        [_, who | parts] = m
        sentences(for(part <- parts, do: "#{who} #{part}") ++ rest, ctx)

      # "[You may] exile ~, then return it to the battlefield [transformed under its owner's
      # control]", said of the source.
      m =
          ctx.it in [nil, :source] &&
            run.(
              ~r/^(you may )?exile (?:~|it), then return it to the battlefield( transformed)?(?: under its owner's control)?$/
            ) ->
        may = Enum.at(m, 1, "")

        effect =
          if Enum.at(m, 2, "") == "",
            do: {:blink, :source},
            else: {:exile_return_transformed, :owner}

        effect = if may == "", do: effect, else: {:may, :you, [effect], [], []}
        sentences(rest, emit(ctx, effect))

      # "If ~ was cast from a graveyard, exile it, then put it onto the battlefield transformed under
      # its owner's control with a finality counter on it" (712.14a).
      m =
          run.(
            ~r/^if ~ was cast from a graveyard, exile it, then put it onto the battlefield transformed under its owner's control with an? (\w+) counter on it$/
          ) ->
        enter = {:enter_transformed, %{counter_kind(Enum.at(m, 1)) => 1}}
        sentences(rest, emit(ctx, {:if, :cast_from_graveyard, [enter], []}))

      # "That player may pay {1}{B}. If the player does, untap that creature": the player whose step
      # it is; the creature the Aura is on.
      m =
          match?(["if the player does, " <> _ | _], rest) && ctx.player == :event_player &&
            run.(~r/^that player may pay ((?:\{[^}]+\})+)$/) ->
        ["if the player does, " <> then | rest] = rest

        then =
          if ctx.it == nil,
            do: String.replace(then, "that creature", "enchanted creature"),
            else: then

        inner = sentences([then], %{ctx | effects: []})
        may = {:may, :event_player, [{:pay_mana, mana_cost(Enum.at(m, 1))}], inner.effects, []}
        sentences(rest, %{inner | effects: ctx.effects ++ [may]})

      # "Reveal the top card of your library. If it's a permanent card, put it into your hand."
      m =
          sentence == "reveal the top card of your library" && rest != [] &&
            Regex.run(~r/^if it's an? (\w+) card, put it into your hand$/, hd(rest)) ->
        type = known(Map.put(@types, "permanent", :permanent), Enum.at(m, 1), "card type")

        ctx =
          ctx
          |> emit({:look_top, 1})
          |> emit({:reveal_looked})
          |> emit({:put_from_among, [type], {1, 1}, :hand})

        sentences(tl(rest), ctx)

      # "Exile the top X cards of target opponent's library. You may play lands and cast spells from
      # among cards exiled this way without paying their mana costs": this turn, rather than only as
      # it resolves.
      m =
          run.(~r/^exile the top X cards of (target opponent|target player)'s library$/) &&
            match?(
              [
                "you may play lands and cast spells from among cards exiled this way without paying their mana costs"
                | _
              ],
              rest
            ) && run.(~r/^exile the top X cards of (.+)'s library$/) ->
        {who, ctx} = player(Enum.at(m, 1), ctx)

        ctx =
          ctx
          |> emit({:exile_top, {:amount, :x}, who})
          |> emit({:may_play_exiled, {:amount, :x}, :this_turn, :play, :free, :you})

        sentences(tl(rest), ctx)

      # "Until your next turn, it gains indestructible": read whole, not at its comma.
      String.starts_with?(sentence, "until your next turn, ") and
          more_clause(sentence, ctx) != nil ->
        sentences(rest, more_clause(sentence, ctx))

      # "When you put one or more Equipment onto the battlefield this way, you may attach one of them
      # to a Samurai you control."
      m =
          run.(
            ~r/^when you put one or more (\w+) onto the battlefield this way, you may attach one of them to (an? .+ you control)$/
          ) ->
        host = requirement(Enum.at(m, 2), [:a])
        attach = {:may, :you, [{:attach_one, {:permanent, [{:ids, :entered}]}, host}], [], []}
        trigger = %{targets: [], effects: [attach]}

        sentences(
          rest,
          emit(ctx, {:if, {:event_now, :put_onto_battlefield}, [{:reflexive, trigger}], []})
        )

      # "Choose target creature you control and target Equipment. Gain control of that Equipment
      # until end of turn. Attach it to the chosen creature. When you lose control of that Equipment
      # this turn, if it's attached to a creature you control, unattach it."
      m = run.(~r/^choose (target .+) and (target Equipment)$/) ->
        {i, ctx} = object(Enum.at(m, 1), ctx)
        {j, ctx} = object(Enum.at(m, 2), ctx)
        sentences(rest, Map.put(%{ctx | it: j}, :chosen, i))

      sentence =~ ~r/^gain control of that \w+ until end of turn$/ and is_integer(ctx.it) ->
        sentences(rest, emit(ctx, {:gain_control, ctx.it}))

      sentence == "attach it to the chosen creature" and is_map_key(ctx, :chosen) ->
        sentences(rest, emit(ctx, {:attach_between, ctx.it, ctx.chosen}))

      sentence ==
        "when you lose control of that Equipment this turn, if it's attached to a creature you control, unattach it" and
          is_integer(ctx.it) ->
        sentences(rest, emit(ctx, {:unattach_when_lost, ctx.it}))

      # "Choose a nonlegendary creature that saddled it this turn and create a tapped and attacking
      # token that's a copy of it. Sacrifice that token at the beginning of the next end step.
      # Repeat this process once."
      m = run.(~r/^choose (an? .+?) and create (a .*)token that's a copy of it$/) ->
        attacking = if Enum.at(m, 2) =~ "attacking", do: :attacking
        requirement = requirement(Enum.at(m, 1), [:a])
        copy = {:create_copies, 1, :each, [], attacking}

        {then, rest} =
          case rest do
            ["sacrifice that token " <> _ = sacrifice | rest] ->
              {clause(sacrifice, %{ctx | effects: [], it: :token, token: nil}).effects, rest}

            rest ->
              {[], rest}
          end

        once = [{:each_chosen, {1, 1}, requirement, [copy]} | then]

        case rest do
          ["repeat this process once" | rest] ->
            sentences(rest, %{ctx | effects: ctx.effects ++ once ++ once})

          rest ->
            sentences(rest, %{ctx | effects: ctx.effects ++ once})
        end

      # "Its owner may put it on top of their library. If they do, ~ deals 2 damage to them. If they
      # didn't put the card on top of their library, they put it on the bottom."
      sentence == "its owner may put it on top of their library" and is_integer(ctx.it) and
          match?(
            [
              "if they do, ~ deals " <> _,
              "if they didn't put the card on top of their library, they put it on the bottom" | _
            ],
            rest
          ) ->
        [then, _ | rest] = rest
        [_, n] = Regex.run(~r/^if they do, ~ deals (\d+) damage to them$/, then)
        owner = {:owner_of, ctx.it}

        may =
          {:may, owner, [{:put_on_library, ctx.it, :top}],
           [{:damage, String.to_integer(n), owner}], [{:put_on_library, ctx.it, :bottom}]}

        sentences(rest, emit(ctx, may))

      # "Until end of turn, you may play the card you own exiled this way and each other card exiled
      # this way with lesser mana value than it without paying their mana costs."
      sentence ==
          "until end of turn, you may play the card you own exiled this way and each other card exiled this way with lesser mana value than it without paying their mana costs" ->
        sentences(rest, emit(ctx, {:may_play_outvalued}))

      # "Choose a creature an opponent controls" as an ability resolves, for what's said later of the
      # chosen creature (`Object.chosen_permanent`).
      m = run.(~r/^choose (a creature an opponent controls)$/) ->
        requirement = requirement(Enum.at(m, 1), [:a])

        sentences(
          rest,
          emit(ctx, {:each_chosen, {1, 1}, requirement, [{:remember_chosen, :each}]})
        )

      # "Until end of turn, creatures other than ~ and the chosen creature get -2/-2."
      m =
          run.(
            ~r/^until end of turn, creatures other than ~ and the chosen creature get ([+-]\d+)\/([+-]\d+)$/
          ) ->
        [p, t] = for n <- tl(m), do: String.to_integer(n)
        others = {:creature, [:another, :not_chosen]}
        sentences(rest, emit(ctx, {:each, others, [{:pump, p, t, :each}]}))

      # 601.3: "Target land gains "{T}: Add {C}{C}" until ~ is cast from exile. You may cast ~ for as
      # long as it remains exiled."
      m = run.(~r/^(target \w+) gains «(\d+)» until ~ is cast from exile$/) ->
        {i, ctx} = object(Enum.at(m, 1), ctx)
        quoted = Enum.at(ctx.quotes, String.to_integer(Enum.at(m, 2)))
        abilities = token_abilities(String.trim_trailing(quoted, ".") <> ".")
        ctx = emit(ctx, {:grant_while_exiled, Map.take(abilities, [:abilities]), i})

        case rest do
          ["you may cast ~ for as long as it remains exiled" | rest] ->
            sentences(rest, emit(ctx, {:may_cast_source_from_exile}))

          _ ->
            nil
        end

      # "When ~ dies, ... return it to the battlefield. It's an Aura enchantment with enchant Forest you
      # control and "Enchanted Forest has '...' and '...'"" (303.4, 205.1a).
      sentence == "return it to the battlefield" and
          match?(["it's an Aura enchantment with enchant " <> _ | _], rest) ->
        ["it's an Aura enchantment with enchant " <> aura | rest] = rest
        [_, enchant, quote] = Regex.run(~r/^(.+) and «(\d+)»$/, aura)
        quoted = Enum.at(ctx.quotes, String.to_integer(quote))

        granted =
          for [_, ability] <- Regex.scan(~r/'([^']+)'/, quoted), reduce: %{} do
            acc -> Map.merge(acc, quoted_ability("\"#{ability}\""), fn _, a, b -> a ++ b end)
          end

        becomes = %{
          types: [:enchantment],
          subtypes: [:aura],
          enchant: requirement("target " <> enchant),
          static: Map.merge(%{power: 0, toughness: 0, keywords: []}, granted)
        }

        sentences(rest, emit(ctx, {:return_as_aura, becomes}))

      # "Sacrifice ~, it deals 2 damage to each opponent, and you gain 2 life."
      m = run.(~r/^sacrifice ~, it (deals .+), and (you .+)$/) ->
        sentences(["sacrifice ~", "~ " <> Enum.at(m, 1), Enum.at(m, 2) | rest], ctx)

      # "Search your library for a card, put it into your hand, shuffle, then discard a card at
      # random."
      m = run.(~r/^(search your library for .+), shuffle, then (.+)$/) ->
        sentences([Enum.at(m, 1) <> ", then shuffle", Enum.at(m, 2) | rest], ctx)

      # "Put a +1/+1 counter on ~ and it can't be blocked this turn."
      m = run.(~r/^(.+ on ~) and it (can't be .+ this turn)$/) ->
        sentences([Enum.at(m, 1), "~ " <> Enum.at(m, 2) | rest], ctx)

      # "Untap ~ and all Samurai you control."
      m = run.(~r/^untap (~|it) and (all .+)$/) ->
        sentences(["untap " <> Enum.at(m, 1), "untap " <> Enum.at(m, 2) | rest], ctx)

      # "Destroy target permanent and return target nonlegendary permanent card from your graveyard
      # to the battlefield."
      m = run.(~r/^(destroy target [^,]+?) and (return target .+)$/) ->
        sentences([Enum.at(m, 1), Enum.at(m, 2) | rest], ctx)

      # "Target opponent gains control of another target permanent you control. If they do, you draw
      # a card."
      match?({:take_control, _, _}, List.last(ctx.effects)) and
          String.starts_with?(sentence, "if they do, ") ->
        inner =
          sentences([String.replace_prefix(sentence, "if they do, ", "")], %{ctx | effects: []})

        if_done = {:if, {:event_now, :gain_control}, inner.effects, []}
        sentences(rest, %{inner | effects: ctx.effects ++ [if_done]})

      # "Target player searches their library for a card, then shuffles and puts that card on top."
      m =
          run.(
            ~r/^(target player) searches their library for (.+), then shuffles and puts that card on top$/
          ) ->
        {who, ctx} = player(Enum.at(m, 1), ctx)

        search = "search your library for #{Enum.at(m, 2)}, then shuffle and put that card on top"
        inner = sentences([search], %{ctx | effects: []})

        sentences(rest, Enum.reduce(inner.effects, ctx, &emit(&2, {:by, who, &1})))

      # "Search your library for up to that many land cards, put them onto the battlefield tapped,
      # then shuffle": one after another, at most so many.
      # "Up to X basic land cards": X as it was cast (107.3).
      m =
          run.(
            ~r/^((?:you may )?)(search your library for) up to (that many|X) (.+ cards(?: with different names)?, .+)$/
          ) ->
        [_, may, search, many, what] = m

        n =
          if many == "X",
            do: number("X"),
            else: chosen_amount(:that_many, ctx) || throw({:unsupported, sentence})

        inner = sentences([search <> " any number of " <> what], %{ctx | effects: []})

        effects =
          for effect <- inner.effects do
            case effect do
              {kind, filter, {:any, to}} -> {kind, filter, {:up_to, n, to}}
              other -> other
            end
          end

        effects = if may == "", do: effects, else: [{:may, :you, effects, [], []}]
        sentences(rest, %{inner | effects: ctx.effects ++ effects})

      # "Choose an opponent. If that player has more cards in hand than you, draw cards equal to the
      # difference": with two players, the one there is.
      sentence == "choose an opponent" and
          match?(
            [
              "if that player has more cards in hand than you, draw cards equal to the difference"
              | _
            ],
            rest
          ) ->
        sentences(tl(rest), emit(ctx, {:draw, {:amount, :fewer_cards_in_hand}, :you}))

      # "Its controller may pay 1 life. If they do, they draw a card."
      m =
          run.(~r/^its controller may pay (\d+) life$/) &&
            match?(["if they do, they " <> _ | _], rest) &&
            run.(~r/^its controller may pay (\d+) life$/) ->
        ["if they do, they " <> then | rest] = rest
        n = String.to_integer(Enum.at(m, 1))
        inner = clause("you " <> then, %{ctx | effects: [], subject: :you})
        may = {:may, :you, [{:pay_life, n}], inner.effects, []}
        sentences(rest, emit(ctx, {:by, controller_said(ctx), may}))

      # "You may draw a card unless that player pays {1}": theirs to pay first, then yours to draw.
      m =
          ctx.player != nil &&
            run.(~r/^(you may .+) unless that player pays ((?:\{[^}]+\})+)$/) ->
        inner = sentences([Enum.at(m, 1)], %{ctx | effects: []})
        payer = if ctx.player == :each_opponent, do: :opponent, else: ctx.player
        pay = {:may, payer, [{:pay_mana, mana_cost(Enum.at(m, 2))}], [], inner.effects}
        sentences(rest, %{inner | effects: ctx.effects ++ [pay]})

      # "You may pay any amount of life. If you do, draw that many cards."
      sentence == "you may pay any amount of life" and match?(["if you do, " <> _ | _], rest) ->
        ["if you do, " <> then | rest] = rest
        inner = sentences([then], %{ctx | effects: [], chose: true})

        sentences(rest, %{
          inner
          | effects: ctx.effects ++ [{:pay_any_life, inner.effects}],
            chose: ctx.chose
        })

      # "You may pay X life, where X is ... If you do, draw X cards."
      sentence == "you may pay X life" and match?(["if you do, " <> _ | _], rest) ->
        ["if you do, " <> then | rest] = rest
        inner = sentences([then], %{ctx | effects: []})
        may = {:may, :you, [{:pay_life, {:amount, :x}}], inner.effects, []}
        sentences(rest, %{inner | effects: ctx.effects ++ [may]})

      # "You may put a land card from your hand onto the battlefield tapped. If you do, draw a card
      # and repeat this process."
      match?(["if you do, " <> _ | _], rest) and String.starts_with?(sentence, "you may ") and
          String.ends_with?(hd(rest), " and repeat this process") ->
        ["if you do, " <> then | rest] = rest
        then = String.replace_suffix(then, " and repeat this process", "")
        inner = sentences([sentence, "if you do, " <> then], %{ctx | effects: []})
        [{:may, who, action, then, otherwise}] = inner.effects
        again = {:may, who, action, then ++ [:again], otherwise}
        sentences(rest, %{inner | effects: ctx.effects ++ [{:process, [again]}]})

      # "You may discard a card or sacrifice a land. If you do, draw two cards."
      # (Either way round, and "when you do" for a reflexive triggered ability, 603.12.)
      m =
          run.(~r/^you may (discard an? .*card) or (sacrifice an? .+)$/) ||
            run.(~r/^you may (sacrifice an? .+) or (discard an? .*card)$/) ||
            run.(~r/^you may (discard an? .*card) or (pay (?:\{[^}]+\})+)$/) ->
        one = for cost <- tl(m), do: one_way(cost, ctx)

        case rest do
          ["when you do, " <> then | rest] ->
            {trigger, inner} = reflexive(Enum.join([then | rest], ". "), %{})
            may = {:may, :you, [{:one_of, one}], [{:reflexive, trigger}], []}
            %{emit(ctx, may) | tokens: Map.merge(ctx.tokens, inner.tokens)}

          ["if you do, " <> then | rest] ->
            inner = sentences([then], %{ctx | effects: []})
            may = {:may, :you, [{:one_of, one}], inner.effects, []}
            sentences(rest, %{inner | effects: ctx.effects ++ [may]})

          _ ->
            nil
        end

      # "Exile the top card of that player's library. Then you may sacrifice another creature or
      # artifact. If you do, you may play the exiled card this turn, and mana of any type ...".
      sentence =~ ~r/^(?:then )?you may sacrifice / and
          match?(["if you do, you may play the exiled card " <> _ | _], rest) ->
        ["if you do, " <> permission | rest] = rest
        {what, until, pay, _} = permission(permission) || throw({:unsupported, permission})

        cost =
          sentence |> String.replace(~r/^(?:then )?you may sacrifice /, "") |> alternatives_said()

        play = {:may_play_exiled, 1, until, what, pay, :you}
        sentences(rest, emit(ctx, {:may, :you, [{:sacrifice_one, cost}], [play], []}))

      true ->
        nil
    end
  end

  defp attacking(put) do
    case String.replace_suffix(put, " tapped and attacking", "") do
      ^put -> {put, & &1}
      put -> {put, fn _ -> {:battlefield, %{tapped: true, attacking: true}} end}
    end
  end

  # "Its controller", of what triggered the ability.
  defp controller_said(%{it: :subject}), do: :subject_controller
  defp controller_said(%{it: i}) when is_integer(i), do: {:controller_of, i}
  defp controller_said(_ctx), do: throw({:unsupported, "its controller"})

  defp up_to({n, max}) when is_integer(n), do: {0, max}
  defp up_to({_, max, total}), do: {0, max, total}

  defp one_way("discard " <> what, ctx) do
    {[action], _} = optional_action({:discard, discarded_kind(what)}, ctx)
    action
  end

  defp one_way("pay " <> mana, _ctx), do: {:pay_mana, mana_cost(mana)}
  defp one_way("sacrifice " <> what, _ctx), do: {:sacrifice_one, sacrifice_requirement(what)}

  defp discarded_kind("a card"), do: :any

  defp discarded_kind(what) do
    case Regex.run(~r/^an? (\w+) card$/, what) do
      [_, "nonland"] -> :nonland
      [_, type] -> known(@types, type, "card type")
      nil -> throw({:unsupported, "discard " <> what})
    end
  end

  # "Another creature or artifact": other than the source, either way.
  defp of_graveyard(:creature_card_in_your_graveyard),
    do: {:card_in_your_graveyard, [:creature], []}

  defp of_graveyard({zone, types}), do: {zone, types, []}
  defp of_graveyard({_, _, _} = requirement), do: requirement

  defp alternatives_said(phrase), do: sacrifice_requirement(phrase)

  # A clause read whole, or nil.
  defp more_clause(text, ctx) do
    run = fn regex -> Regex.run(regex, text) end

    cond do
      # 901: there are no planes here to walk to.
      text == "planeswalk" ->
        ctx

      # "Each player sacrifices X creatures of their choice."
      m = run.(~r/^each player sacrifices X (\w+)s of their choice$/) ->
        [_, type] = m

        emit(
          ctx,
          {:sacrifice_each, {:amount, :x}, known(%{"creature" => :creature}, type, "kind")}
        )

      # "Each opponent may sacrifice a nonland permanent of their choice or discard a card. Then ~ deals
      # damage equal to its power to each opponent who didn't ...": with two players, the one.
      m =
          run.(
            ~r/^each opponent sacrifice (an? .+?)(?: of their choice)? or discard a card, or takes damage equal to ~'s power$/
          ) ->
        pay =
          {:one_of,
           [{:sacrifice_one, sacrifice_requirement(Enum.at(m, 1))}, {:discard_one, :any}]}

        damage = {:damage, {:amount, :source_power}, :each_opponent}
        emit(ctx, {:may, :opponent, [pay], [], [damage]})

      # 508.4: "return ~ from your graveyard to the battlefield tapped and attacking".
      text == "return ~ from your graveyard to the attack" ->
        emit(ctx, {:return_source_to_battlefield, true, %{}, :attacking})

      # (An action of "you may".)
      text == "exile it, then return it to the battlefield under its owner's control" and
          is_integer(ctx.it) ->
        emit(ctx, {:blink, ctx.it})

      # "Put a Bird creature card from your hand or graveyard onto the battlefield with a finality
      # counter on it": from either.
      m =
          run.(
            ~r/^put (an? .+ card) from your hand or graveyard onto the battlefield with an? (\S+) counter on it$/
          ) ->
        [_, what, counter] = m
        how = %{counters: %{counter_kind(counter) => 1}}
        {_, types, filters} = requirement("#{what} from your graveyard", [:a]) |> of_graveyard()
        [type] = types
        kind = if filters == [], do: type, else: {type, filters}

        back =
          {:put_chosen, {:card_in_your_graveyard, types, filters}, {1, 1}, {:battlefield, how}}

        emit(ctx, {:must, [{:one_of, [{:put_from_hand, kind, nil, how}, back]}], []})

      # 701.57a: "you may forage".
      text == "forage" ->
        emit(ctx, {:forage})

      # 400.7: the object the ability is about, as a new one.
      text == "exile it, then return it to the battlefield under its owner's control" and
          ctx.it == :subject ->
        emit(ctx, {:blink, :subject})

      # "Sacrifice three other nonland permanents."
      m =
          run.(~r/^sacrifice (\w+) (other .+)$/) &&
            is_map_key(@numbers, hd(tl(String.split(text)))) &&
            run.(~r/^sacrifice (\w+) (other .+)$/) ->
        [_, n, what] = m
        [chosen] = sacrifice_several(number(n), requirement(what, [nil]))
        emit(ctx, chosen)

      # "Copy an artifact or creature you control as a token": one chosen as it resolves.
      m = run.(~r/^copy (an? .+ you control) as a token$/) ->
        copied = requirement(Enum.at(m, 1), [:a])
        emit(ctx, {:each_chosen, {1, 1}, copied, [{:create_copies, 1, :each, [], nil}]})

      # "Choose artifact or enchantment. Destroy all permanents of the chosen type."
      m = run.(~r/^destroy all (\w+)s or all (\w+)s$/) ->
        kinds = for type <- tl(m), do: known(@types, type, "card type")
        all = {:each, {:permanent, [{:types, [:chosen]}]}, [{:destroy, :each}]}
        emit(ctx, {:choose_kind, kinds, all})

      # "Return a creature card put into your graveyard this way to the battlefield under your
      # control."
      m =
          run.(
            ~r/^return an? (\w+) card put into your graveyard this way to the battlefield under your control$/
          ) ->
        type = known(@types, Enum.at(m, 1), "card type")
        card = {:card_in_your_graveyard, [type], [:put_there_this_way]}
        emit(%{ctx | it: :entered}, {:put_chosen, card, {1, 1}, :battlefield})

      # "Add {R} or {G} for each Raccoon you control": all of one of the two.
      m = run.(~r/^add \{(\w)\} or \{(\w)\} for each (.+)$/) ->
        [_, a, b, each] = m

        emit(
          ctx,
          {:choose_quality, [@mana[a], @mana[b]], {:add_mana_of, :chosen, amount_each(each)}}
        )

      # 607.2h: "~ deals damage to each player equal to the number of nonbasic lands that player
      # controls": each by their own, all at once (120.3).
      m =
          run.(
            ~r/^(?:it|~) deals damage to each player equal to (the number of .+) that player controls$/
          ) ->
        yours = {:amount, amount(Enum.at(m, 1) <> " you control")}
        theirs = {:amount, amount(Enum.at(m, 1) <> " an opponent controls")}

        ctx
        |> emit({:at_once, 2})
        |> emit({:damage, yours, :you})
        |> emit({:damage, theirs, :each_opponent})

      # 709.5: "unlock a locked door of up to one target Room you control", "lock or unlock a door of
      # target Room you control": which door is chosen as it resolves.
      m = run.(~r/^(unlock a locked|lock or unlock a) door of (.*target Room you control)$/) ->
        {i, ctx} = object(Enum.at(m, 2), ctx)
        how = if Enum.at(m, 1) == "unlock a locked", do: :unlock, else: :either
        emit(ctx, {:turn_door, how, i})

      # "Return an enchantment card from your graveyard to your hand or unlock a locked door of a
      # Room you control": one of the two, as it resolves.
      m =
          run.(
            ~r/^(return an? .+ card from your graveyard to your hand) or unlock a locked door of a Room you control$/
          ) ->
        [back] = clause(Enum.at(m, 1), %{ctx | effects: []}).effects
        room = {:permanent, [{:subtype, :room}, {:controller, :you}, :locked_door]}
        unlock = {:each_chosen, {1, 1}, room, [{:turn_door, :unlock, :each}]}
        emit(ctx, {:must, [{:one_of, [back, unlock]}], []})

      # 122.1: "Put your choice of a flying, lifelink, or +1/+1 counter on it."
      m = run.(~r/^put an? ((?:\S+, )+or \S+) counter on (.+)$/) ->
        [_, kinds, what] = m
        kinds = for k <- String.split(kinds, ~r/, (?:or )?/), do: counter_kind(k)
        {what, ctx} = object(what, ctx)
        emit(ctx, {:choose_quality, kinds, {:put_counters, :chosen, 1, what}})

      # 607.2a.
      text == "return each card exiled with ~ to its owner's hand" ->
        emit(ctx, {:return_exiled, :hand})

      # "Target creature you control deals damage equal to its power to each other creature."
      m = run.(~r/^(target .+) deals damage equal to its power to each other creature$/) ->
        {i, ctx} = object(Enum.at(m, 1), ctx)
        emit(%{ctx | it: i}, {:bite_each_other, i})

      # "Put any number of legendary and/or enchantment cards from among them into your hand."
      m =
          run.(~r/^put any number of (\w+) and\/or (\w+) cards from among them into your hand$/) ->
        kinds =
          for word <- tl(m) do
            if s = @supertypes[word],
              do: {:any, [{:supertype, s}]},
              else: known(@types, word, "card type")
          end

        emit(ctx, {:put_from_among, kinds, {0, :any}, :hand})

      # "Target player takes an extra turn after this one."
      m = run.(~r/^(target player|that player) takes (an?|\w+) extra turns? after this one$/) ->
        {who, ctx} = player(Enum.at(m, 1), ctx)
        emit(ctx, {:extra_turns, number(Enum.at(m, 2)), who})

      # "Each opponent exiles the top three cards of their library."
      m = run.(~r/^(each opponent|each player) exiles the top (card|\w+ cards) of their library$/) ->
        {who, ctx} = each_player(Enum.at(m, 1), ctx, text)
        n = if Enum.at(m, 2) == "card", do: 1, else: number(hd(String.split(Enum.at(m, 2), " ")))
        emit(ctx, {:exile_top, n, who})

      # "It becomes unprepared": what the Aura is on.
      m = run.(~r/^(.+) becomes unprepared$/) ->
        {what, ctx} = object(Enum.at(m, 1), ctx)
        emit(ctx, {:unprepare, what})

      # "It can't be blocked by creatures with power 3 or greater this turn."
      m =
          run.(
            ~r/^(.+?) (can't be blocked by creatures with power \d+ or (?:greater|less)) this turn$/
          ) ->
        {what, ctx} = object(Enum.at(m, 1), ctx)
        emit(ctx, {:grant, restrictions(Enum.at(m, 2)), what})

      # "Its activated abilities can't be activated this turn."
      text == "its activated abilities can't be activated this turn" and ctx.it != nil ->
        emit(ctx, {:grant, [:cant_activate], ctx.it})

      # 701.24: "~'s owner shuffles ~ into their library."
      text == "~'s owner shuffles ~ into their library" ->
        clause("shuffle ~ into its owner's library", ctx)

      # "Put its counters on up to one target creature": those of the source.
      m = run.(~r/^put its counters on (.+)$/) ->
        clause("put ~'s counters on " <> Enum.at(m, 1), %{ctx | it: nil})

      # "Each other Bird you control deals damage equal to its power to target creature an opponent
      # controls": all of it at once (120.3), each from its own source.
      m =
          run.(
            ~r/^(each (?:other )?.+ you control) deals damage equal to its power to (target .+)$/
          ) ->
        {to, ctx} = object(Enum.at(m, 2), ctx)
        emit(ctx, {:bites, requirement(Enum.at(m, 1), [:each]), to})

      # "It deals damage equal to its power to each other creature": other than itself.
      text == "it deals damage equal to its power to each other creature" and is_integer(ctx.it) ->
        emit(ctx, {:bite_each_other, ctx.it})

      # "Target creature you control deals X damage to any other target and X damage to itself,
      # where X is its power."
      m = run.(~r/^(target .+?) deals X damage to (any other target) and X damage to itself$/) ->
        {i, ctx} = object(Enum.at(m, 1), ctx)
        {j, ctx} = object(Enum.at(m, 2), ctx)
        emit(%{ctx | it: i}, {:bite, i, j, :itself})

      # "Return another target permanent you control and all Auras you control attached to it to
      # their owner's hand": all at once.
      m =
          run.(
            ~r/^return (.*target .+?) and all (\w+) you control attached to it to their owner's hand$/
          ) ->
        {i, ctx} = object(Enum.at(m, 1), ctx)

        [{:plural, {:subtype, subtype}}] = Lexer.lex("a " <> Enum.at(m, 2)) |> tl()

        its =
          {:permanent, [{:subtype, subtype}, {:controller, :you}, {:attached_to, {:target, i}}]}

        ctx
        |> emit({:each, its, [{:return_to_hand, :each}]})
        |> emit({:return_to_hand, i})

      # "Destroy up to one Equipment attached to that creature": not targeted.
      m =
          run.(~r/^(destroy|exile) up to one (\w+) attached to that creature$/) &&
            is_integer(ctx.it) && run.(~r/^(destroy|exile) up to one (\w+) attached/) ->
        subtype = known(@subtypes, String.downcase(Enum.at(m, 2)), "subtype")
        its = {:permanent, [{:subtype, subtype}, {:attached_to, {:target, ctx.it}}]}
        action = if Enum.at(m, 1) == "destroy", do: {:destroy, :each}, else: {:exile, :each}
        emit(ctx, {:each_chosen, {0, 1}, its, [action]})

      # "Defending player exiles two permanents they control": with two players, the opponent, of
      # their choice.
      m = run.(~r/^(?:defending player|each opponent) exiles #{@number} (.+ they control)$/) ->
        n = number(Enum.at(m, 1))
        theirs = requirement(Enum.at(m, 2), [nil])
        emit(ctx, {:by, :opponent, {:each_chosen, {n, n}, theirs, [{:exile, :each}]}})

      # "Put a stun counter on one of them": of the targets of the instruction before.
      m = run.(~r/^(put an? \S+ counter) on one of them$/) ->
        targets =
          for {_, i} <- Enum.with_index(ctx.targets),
              targeted_by?(List.last(ctx.effects), ctx, i),
              do: i

        [put] = clause(Enum.at(m, 1) <> " on ~", %{ctx | effects: [], it: nil}).effects
        emit(ctx, {:one_of_targets, targets, put_elem(put, tuple_size(put) - 1, :each)})

      # "Shuffle your hand and graveyard into your library."
      text == "shuffle your hand and graveyard into your library" ->
        clause("you shuffle your hand and graveyard into your library", ctx)

      # 704.5j: "The "legend rule" doesn't apply to permanents you control this turn."
      m = run.(~r/^the «(\d+)» doesn't apply to permanents you control this turn$/) ->
        "legend rule" = Enum.at(ctx.quotes, String.to_integer(Enum.at(m, 1)))
        emit(ctx, {:has_this_turn, :no_legend_rule})

      # 101.2: "Your opponents can't cast noncreature spells this turn."
      m = run.(~r/^your opponents can't cast (.*spells) this turn$/) ->
        spells = {:spell, spells_said(Enum.at(m, 1), text)}
        emit(ctx, {:opponents_cant_cast, spells, :this_turn})

      # "That creature's owner can't cast spells with the same name as that creature until your next
      # turn."
      text ==
        "that creature's owner can't cast spells with the same name as that creature until your next turn" and
          is_integer(ctx.it) ->
        emit(ctx, {:owner_cant_cast_namesakes, ctx.it, :your_next_turn})

      # 119.5: "Your life total becomes half your starting life total, rounded up."
      text == "your life total becomes half your starting life total, rounded up" ->
        emit(ctx, {:set_life, div(Doppelgang.Player.starting_life() + 1, 2), :you})

      # 106.4: "Until end of turn, you don't lose this mana as steps and phases end."
      text == "until end of turn, you don't lose this mana as steps and phases end" and
          match?({:add_mana, %{}}, List.last(ctx.effects)) ->
        emit(ctx, {:keep_mana, elem(List.last(ctx.effects), 1)})

      # "Until your next turn, it gains indestructible."
      m = run.(~r/^until your next turn, (.+? gains [a-z ,]+)$/) ->
        inner = clause(Enum.at(m, 1) <> " until end of turn", %{ctx | effects: []})
        [{:grant, _, _} = grant] = inner.effects
        emit(%{inner | effects: ctx.effects}, {:until_your_next_turn, grant})

      # 613.1d, 613.4b: "Until end of turn, ~ has base power and toughness 5/3, gains trample, and is
      # a Werewolf": it has that creature type and no other.
      m =
          run.(
            ~r/^until end of turn, (~|it) has base power and toughness (\d+)\/(\d+)(?:, gains ([\w ]+))?(?:,? and is an? (\w+))?$/
          ) ->
        [_, what, p, t | more] = m
        {what, ctx} = object(what, ctx)
        changes = %{base: {String.to_integer(p), String.to_integer(t)}}

        changes =
          case Enum.at(more, 0, "") do
            "" -> changes
            keywords -> Map.put(changes, :keywords, has_keywords([keywords]))
          end

        changes =
          case Enum.at(more, 1, "") do
            "" ->
              changes

            type ->
              Map.put(changes, :set_subtypes, [known(@subtypes, String.downcase(type), "subtype")])
          end

        emit(ctx, {:become, changes, what})

      # 613.4b: "Until end of turn, ~'s base power becomes equal to the number of Towns you control",
      # counted as it resolves.
      m = run.(~r/^until end of turn, ~'s base power becomes equal to (.+)$/) ->
        emit(ctx, {:set_base_power, {:amount, amount(Enum.at(m, 1))}, :source})

      # "~ deals 1 damage to that creature's controller": of the one that triggered it.
      m = ctx.it == :subject && run.(~r/^~ deals (\d+) damage to that creature's controller$/) ->
        emit(ctx, {:damage, String.to_integer(Enum.at(m, 1)), :subject_controller})

      # "It has trample, haste, and "At the beginning of the end step, ..."": the token just created.
      m = ctx.token && run.(~r/^it has ([a-z ,]+?),? and «(\d+)»$/) ->
        gained =
          ctx.quotes
          |> Enum.at(String.to_integer(Enum.at(m, 2)))
          |> token_abilities()
          |> Map.update(
            :keywords,
            has_keywords([Enum.at(m, 1)]),
            &(has_keywords([Enum.at(m, 1)]) ++ &1)
          )

        merged = fn token -> Map.merge(token, gained, fn _, a, b -> a ++ b end) end
        %{ctx | tokens: Map.update!(ctx.tokens, ctx.token, merged)}

      # "Return target creature to its owner's hand unless its controller pays {1}."
      m =
          run.(~r/^((?!counter ).*target .+) unless its controller pays ((?:\{[^}]+\})+)$/) ->
        inner = clause(Enum.at(m, 1), %{ctx | effects: []})
        i = length(inner.targets) - 1

        may =
          {:may, {:controller_of, i}, [{:pay_mana, mana_cost(Enum.at(m, 2))}], [], inner.effects}

        %{inner | effects: ctx.effects ++ [may]}

      # "Create a token, then put a +1/+1 counter on each other Wizard token you control": other than
      # the token just created.
      ctx.token && text =~ ~r/^put .+ on each other \w+ tokens? you control$/ ->
        inner = clause(text, %{ctx | effects: [], token: nil})
        %{ctx | effects: ctx.effects ++ replace_term(inner.effects, :another, :other_than_token)}

      # "Ragavan enters tapped and attacking": the token just created.
      m = ctx.token && run.(~r/^(\w+) enters tapped and attacking$/) ->
        true =
          String.downcase(ctx.token) == String.downcase(Enum.at(m, 1)) ||
            throw({:unsupported, text})

        {before, [{:create_tokens, n, token}]} = Enum.split(ctx.effects, -1)
        %{ctx | effects: before ++ [{:create_attacking_tokens, n, token}], it: :token}

      # 603.7: "exile that token at end of combat".
      text == "exile that token at end of combat" ->
        trigger = %{
          once: true,
          when: {:beginning, :end_of_combat, %{}},
          until: :triggered,
          targets: [],
          effects: [{:exile, :source}]
        }

        emit(ctx, {:delayed, trigger, :token})

      # "Put target creature card exiled with ~ onto the battlefield tapped under your control with
      # two additional +1/+1 counters on it."
      m =
          run.(
            ~r/^put target (\w+) card exiled with ~ onto the battlefield( tapped)? under your control(?: with (\w+) (?:additional )?(\S+) counters? on it)?$/
          ) ->
        [_, type | how] = m
        target = {:card_exiled_with_source, [known(@types, type, "card type")], []}

        counters =
          if length(how) > 1,
            do: %{counter_kind(Enum.at(how, 2)) => number(Enum.at(how, 1))},
            else: %{}

        ctx = %{ctx | targets: ctx.targets ++ [target], it: :entered}
        how = %{tapped: hd(how) != "", counters: counters}
        emit(ctx, {:return_to_battlefield, length(ctx.targets) - 1, how})

      # 303.4: "put enchanted creature card onto the battlefield tapped under your control".
      text == "put enchanted creature card onto the battlefield tapped under your control" ->
        emit(%{ctx | it: :entered}, {:return_to_battlefield, :attached, %{tapped: true}})

      # "Attach target Equipment you control to target creature you control."
      # ("Up to one target Equipment": with none chosen, nothing is attached.)
      m = run.(~r/^attach ((?:up to one )?target .+?) to (target .+)$/) ->
        {i, ctx} = object(Enum.at(m, 1), ctx)
        {j, ctx} = object(Enum.at(m, 2), ctx)
        emit(ctx, {:attach_between, i, j})

      # "Untap them": the creatures an instruction before was about.
      text in ["untap them", "tap them"] and ctx.those != nil ->
        clause(String.replace(text, "them", "those creatures"), ctx)

      # "Create two ... tokens. Put a +1/+1 counter on each of them": the tokens just created.
      ctx.it == :token and ctx.those == nil and text =~ ~r/ on each of them\b/ ->
        clause(String.replace(text, " on each of them", " on it"), ctx)

      # "Return target instant or sorcery card from your graveyard or exiled card with
      # flashback you own to your hand": one target, a card of either kind.
      m =
          run.(
            ~r/^return (target .+ card from your graveyard) or exiled card with flashback you own to your hand$/
          ) ->
        i = length(ctx.targets)
        returned = clause("return #{Enum.at(m, 1)} to your hand", ctx)
        exiled = {:card_in_exile, :any, [{:owner, :you}, :flashback]}

        case Enum.split(returned.targets, i) do
          {before, [in_graveyard]} ->
            %{returned | targets: before ++ [{:any_of, [in_graveyard, exiled]}]}

          _ ->
            throw({:unsupported, text})
        end

      # "Destroy target creature if no other creature has greater power": targeted either way
      # (601.2c), its power compared as it resolves.
      m = run.(~r/^(.+ target creature) if no other creature has greater power$/) ->
        i = length(ctx.targets)
        inner = clause(Enum.at(m, 1), %{ctx | effects: []})
        if length(inner.targets) != i + 1, do: throw({:unsupported, text})
        %{inner | effects: ctx.effects ++ [{:if, {:target_greatest_power, i}, inner.effects, []}]}

      # "Any number of target players each mill two cards": with two players, up to two
      # target players, each of whom does it.
      m = run.(~r/^any number of target players each mill (.+)$/) ->
        i = length(ctx.targets)
        ctx = %{ctx | targets: ctx.targets ++ [{:up_to, :player}, {:up_to, :player}]}

        Enum.reduce([i, i + 1], ctx, fn i, ctx ->
          %{
            clause("that player mills " <> Enum.at(m, 1), %{ctx | player: i})
            | player: ctx.player
          }
        end)

      # "That player mills cards equal to the number of cards in their graveyard".
      text == "that player mills cards equal to the number of cards in their graveyard" and
          is_integer(ctx.player) ->
        emit(ctx, {:mill, {:amount, {:graveyard_of, ctx.player}}, ctx.player})

      # "Each opponent mills cards equal to the number of cards in your hand."
      m = run.(~r/^(.+?) mills cards equal to the number of cards in your hand$/) ->
        {who, ctx} = each_player(Enum.at(m, 1), ctx, text)
        emit(ctx, {:mill, {:amount, {:hand_cards, :any}}, who})

      # "Each player sacrifices half the non-God creatures they control of their choice, rounded
      # down."
      m =
          run.(
            ~r/^each player sacrifices half the (.+ they control) of their choice, rounded (up|down)$/
          ) ->
        theirs = requirement(Enum.at(m, 1), [nil])
        round = if Enum.at(m, 2) == "up", do: :up, else: :down
        emit(ctx, {:sacrifice_half, round, theirs, :each_player})

      # "Remove a lore counter from each of any number of Sagas you control": X is how many.
      m = run.(~r/^remove an? (\S+) counter from each of any number of (.+ you control)$/) ->
        kind = counter_kind(Enum.at(m, 1))
        {:permanent, filters} = requirement(Enum.at(m, 2), [nil])
        those = {:permanent, filters ++ [{:counter, kind}]}

        emit(
          %{ctx | chose: true},
          {:each_chosen, {0, :any}, those, [{:remove_counters, kind, 1, :each}]}
        )

      # "Return the chosen cards to the battlefield tapped": the targets.
      m = run.(~r/^return the chosen cards to the battlefield( tapped)?$/) ->
        for {_, i} <- Enum.with_index(ctx.targets), reduce: ctx do
          ctx -> emit(ctx, {:return_to_battlefield, i, %{tapped: tl(m) != []}})
        end

      # "You may add X mana of any one color, where X is ...": a colour chosen as it resolves.
      text in ["add X mana of any one color", "add X mana of any one colour"] ->
        emit(ctx, {:choose_quality, [:W, :U, :B, :R, :G], {:add_mana_of, :chosen, {:amount, :x}}})

      # "If a permanent was returned this way", "if a player is dealt damage this way": of the
      # target of the instruction before.
      (m = run.(~r/^if (a (?:permanent was returned|player is dealt damage) this way), (.+)$/)) &&
          of_last_target(Enum.at(m, 1), ctx) != nil ->
        condition = of_last_target(Enum.at(m, 1), ctx)
        inner = sentences([Enum.at(m, 2)], %{ctx | effects: []})
        %{inner | effects: ctx.effects ++ [{:if, condition, inner.effects, []}]}

      true ->
        nil
    end
  end

  # Whether an effect acts on the `i`th target.
  defp targeted_by?({:each_from, from}, _ctx, i), do: i >= from

  defp targeted_by?(effect, ctx, i) when is_tuple(effect) do
    case elem(effect, tuple_size(effect) - 1) do
      {:each_from, from} ->
        i >= from

      last when is_integer(last) ->
        (match?({:targets, _}, ctx.those) && i in elem(ctx.those, 1)) or last == i

      _ ->
        false
    end
  end

  defp targeted_by?(_effect, _ctx, _i), do: false

  defp of_last_target("a permanent was returned this way", ctx) do
    with {:return_to_hand, i} when is_integer(i) <- List.last(ctx.effects),
         do: {:left_for, i, :hand},
         else: (_ -> nil)
  end

  defp of_last_target("a player is dealt damage this way", ctx) do
    with {:damage, _, i} when is_integer(i) <- List.last(ctx.effects),
         do: {:player_damaged, i},
         else: (_ -> nil)
  end

  # "You may cast [sorcery spells and Dragon spells] as though they had flash": what may be
  # (`Card.flash_for`), or nil.
  defp as_with_flash(text) do
    case Regex.run(~r/^you may cast (?:(.+) )?spells as though they had flash\.?$/, text) do
      nil ->
        nil

      [_] ->
        [:any]

      [_, kinds] ->
        for kind <- String.split(kinds, ~r/ spells,(?: and)? | spells and |,(?: and)? | and /) do
          case String.split(kind, " ") do
            [colour, type] when is_map_key(@colours, colour) ->
              {:coloured, colour(colour), known(@types, type, "card type")}

            _ ->
              case {@types[String.downcase(kind)], kind} do
                {nil, "non" <> type} when is_map_key(@types, type) -> {:not_type, @types[type]}
                {nil, _} -> {:subtype, known(@subtypes, String.downcase(kind), "subtype")}
                {type, _} -> {:type, type}
              end
          end
        end
    end
  end

  defp add(card, key, items), do: Map.update(card, key, items, &(&1 ++ items))

  # 702.108a: "whenever you cast a noncreature spell, this creature gets +1/+1 until end of
  # turn".
  defp prowess, do: trigger(on("you cast a noncreature spell"), [], [{:pump, 1, 1, :source}])

  # Abilities a permanent has only while a condition holds (a leveler's striation, "Max
  # speed — ..."), read from their lines (after newlines), as its own static abilities: one
  # giving the keywords, triggered and activated abilities, and any static abilities among
  # them with the condition too.
  defp conditional_abilities(text, condition) do
    {gained, [], tokens} =
      text
      |> String.split("\n", trim: true)
      |> Enum.reduce({%{}, [], %{}}, &line(&1, false, &2))

    if Map.drop(gained, [:keywords, :abilities, :triggers, :statics]) != %{},
      do: throw({:unsupported, text})

    statics =
      for static <- Map.get(gained, :statics, []) do
        if static.condition != nil, do: throw({:unsupported, text})
        %{static | condition: condition}
      end

    granted =
      Map.merge(
        %{
          affects: :self,
          condition: condition,
          power: 0,
          toughness: 0,
          keywords: Map.get(gained, :keywords, [])
        },
        Map.take(gained, [:abilities, :triggers])
      )

    {[granted | statics], tokens}
  end

  # What a Class level adds, each ability read from its line and held back until the Class is
  # at that level (`condition`): `{key => items}` of the card.
  defp class_abilities(text, condition) do
    {gained, [], tokens} =
      text
      |> String.split("\n", trim: true)
      |> Enum.reduce({%{}, [], %{}}, &line(&1, false, &2))

    # One with a condition of its own ("if you control a creature with power 4 or greater")
    # holds while both do.
    held = fn item ->
      case Map.get(item, :condition) do
        nil -> Map.put(item, :condition, condition)
        own -> Map.put(item, :condition, {:all_of, [condition, own]})
      end
    end

    gained =
      Enum.reduce(gained, %{}, fn
        {key, items}, acc when key in [:abilities, :triggers, :statics, :replacements] ->
          Map.update(acc, key, Enum.map(items, held), &(&1 ++ Enum.map(items, held)))

        {:keywords, keywords}, acc ->
          static = held.(%{affects: :self, power: 0, toughness: 0, keywords: keywords})
          Map.update(acc, :statics, [static], &(&1 ++ [static]))

        {:spell_costs, changes}, acc ->
          acc
          |> Map.put(:spell_costs, changes)
          |> Map.update(:while, %{spell_costs: condition}, fn while ->
            Map.put(while, :spell_costs, condition)
          end)

        _, _acc ->
          throw({:unsupported, text})
      end)

    {gained, tokens}
  end

  # 702.135a: afterlife N.
  # 702.63a: vanishing's two triggered abilities.
  defp vanishing do
    [
      {:beginning, :upkeep, %{turn: :you}}
      |> trigger([], [{:remove_counters, :time, 1, :source}])
      |> Map.put(:condition, {:source_is, {:counter, :time}}),
      trigger({:counters_removed, :self, %{counter: :time, last: true}}, [], [
        {:sacrifice, :source}
      ])
    ]
  end

  defp afterlife(n) do
    tokens =
      if n == 1,
        do: "a 1/1 white and black Spirit creature token",
        else: "#{n} 1/1 white and black Spirit creature tokens"

    ctx = effect("create #{tokens} with flying")
    {trigger(on("~ is put into a graveyard from the battlefield"), [], ctx.effects), ctx.tokens}
  end

  # "[Objects] enter(s) with an additional [counters] on [it | them]": `{requirement,
  # counters}`, or nil for a line that isn't one.
  defp others_enter_with(line) do
    with [_, object, n, counters | each] <-
           Regex.run(
             ~r/^(.+) enters? with (\S+) additional (.+?) on (?:it|them)(?: (for each .+))?\.$/,
             line
           ),
         {:ok, object} <- Object.read(object),
         true <- object.determiner in [:each, nil],
         {:ok, requirement} <- Object.requirement(object),
         {:ok, %Effect{verb: :put_counters, counters: counters}} <-
           Effect.read("put #{n} #{counters} on ~"),
         {:ok, counters} <- counters_per_each(counters, List.first(each, "")) do
      {requirement, Map.new(counters)}
    else
      _ -> nil
    end
  end

  # "... for each Angel you already control": that many of each counter.
  defp counters_per_each(counters, ""), do: {:ok, counters}

  defp counters_per_each(counters, each) do
    with {:ok, count} when elem(count, 0) in [:count, :happened_count, :if] <-
           Quantity.each(each),
         [{kind, 1}] <- counters,
         do: {:ok, [{kind, {:amount, count}}]}
  end

  defp others_enter_tapped(line) do
    with [_, object] <- Regex.run(~r/^(.+) enters? tapped\.$/, line),
         {:ok, object} <- Object.read(object),
         true <- object.determiner in [:each, nil] and (object.qualifiers != [] or object.plural),
         {:ok, requirement} <- Object.requirement(object) do
      requirement
    else
      _ -> nil
    end
  end

  # "[Cost], Discard this card: Draw a card", or for landcycling, "Search your library for
  # a [type] card, reveal it, put it into your hand, then shuffle".
  defp cycling(type, cost) do
    effect =
      case type do
        "" -> {:draw, 1, :you}
        "Basic land" -> {:search_land, %{types: :any, basic: true}, :hand}
        type -> {:search_land, %{types: [land_type(type)], basic: false}, :hand}
      end

    %{
      kind: :activated,
      cycling: true,
      cost: [{:mana, mana_cost(cost)}, :discard],
      targets: [],
      effects: [effect]
    }
  end

  @player_has %{
    "you have hexproof" => :hexproof,
    "you have no maximum hand size" => :no_max_hand_size,
    # 704.5j.
    "the \"legend rule\" doesn't apply to permanents you control" => :no_legend_rule,
    "you can't lose the game" => :cant_lose,
    # 104.3b.
    "you don't lose the game for having 0 or less life" => :lives_at_zero,
    "your opponents can't win the game" => :opponents_cant_win,
    # 615.12: whatever prevents it.
    "combat damage that would be dealt by creatures you control can't be prevented" =>
      :combat_damage_unpreventable,
    "spells and abilities your opponents control can't cause you to discard cards or sacrifice permanents" =>
      [:cant_discard_by_opponents, :cant_sacrifice_by_opponents]
  }

  # A card in exile an effect names: exiled with the source, or yours with a counter on it.
  defp exiled_card("a card exiled with ~" = what, _text), do: requirement(what, [:a])

  defp exiled_card(what, text) do
    case Regex.run(~r/^a card you own with an? (\w+) counter on it$/, what) do
      [_, kind] -> {:card_in_exile, :any, [{:owner, :you}, {:counter, counter_kind(kind)}]}
      nil -> throw({:unsupported, text})
    end
  end

  # Whose draws a replacement effect is about, from its controller's side.
  defp draws_for("you"), do: :you
  defp draws_for("an opponent"), do: :opponent
  defp draws_for("a opponent"), do: :opponent
  defp draws_for("a player"), do: :any

  # What "[you have X] and [...]" says its controller has; nil if the line isn't that.
  defp player_has(line) do
    whole = line |> String.trim_trailing(".") |> String.downcase()
    parts = if Map.has_key?(@player_has, whole), do: [whole], else: String.split(whole, " and ")

    if Enum.all?(parts, &Map.has_key?(@player_has, &1)),
      do: Enum.flat_map(parts, &List.wrap(@player_has[&1]))
  end

  defp keywords(line) do
    words = line |> String.downcase() |> String.split(", ")

    special = %{
      "battle cry" => :battle_cry,
      "devoid" => :devoid,
      "prowess" => :prowess,
      "exalted" => :exalted,
      "extort" => :extort,
      "living weapon" => :living_weapon,
      "for mirrodin!" => :for_mirrodin,
      "exploit" => :exploit,
      "ascend" => :ascend,
      # "If you control three or more artifacts, legendaries, and/or Sagas, you have an enduring
      # story for the rest of the game."
      "storied" => :storied
    }

    special = Map.merge(special, @landwalks)

    # 702.16a: "protection from white and from black": one of each.
    words =
      Enum.flat_map(words, fn word ->
        case Regex.run(~r/^protection from (\w+) and from (\w+)$/, word) do
          [_, a, b] -> ["protection from " <> a, "protection from " <> b]
          nil -> [word]
        end
      end)

    if Enum.all?(words, &(&1 in @keywords or Map.has_key?(special, &1) or protection(&1))),
      do: Enum.map(words, &(Map.get(@keyword_atoms, &1) || special[&1] || protection(&1)))
  end

  # 702.16a: "protection from [quality]"; 702.11d: "hexproof from [quality]".
  defp protection("protection from " <> quality) do
    if q = quality(quality), do: {:protection, q}
  end

  # 702.164a: "toxic 2".
  defp protection("toxic " <> n) do
    with {n, ""} <- Integer.parse(n), do: {:toxic, n}, else: (_ -> nil)
  end

  # 702.11d: "hexproof from each of its colors".
  defp protection("hexproof from each of its colors"), do: {:hexproof_from, :own_colours}

  defp protection("hexproof from " <> quality) do
    if q = quality(quality), do: {:hexproof_from, q}
  end

  defp protection(_word), do: nil

  # A quality a source can have that protection and hexproof name: a colour, monocolored,
  # artifacts, everything (702.16j), a card type ("instants") or a creature type.
  defp quality(word) do
    case {word, @colours[word]} do
      {"monocolored", _} -> :monocolored
      {"colorless", _} -> :colourless
      {"artifacts", _} -> :artifacts
      {"everything", _} -> :everything
      # 702.11e: "hexproof from each color".
      {"each color", _} -> :coloured
      # 702.16a: "from spells that are one or more colors".
      {"spells that are one or more colors", _} -> :coloured_spells
      {_, nil} -> quality_noun(word)
      {_, colour} -> {:colour, colour}
    end
  end

  defp quality_noun(plural) do
    case Lexer.lex(plural) do
      [{:plural, {:type, type}}] -> {:type, type}
      [{:plural, {:subtype, subtype}}] -> {:subtype, subtype}
      [{:subtype, subtype}] -> {:subtype, subtype}
      _ -> nil
    end
  end

  defp trigger(event, targets, effects), do: %{when: event, targets: targets, effects: effects}

  defp while(event, nil, _line), do: event
  defp while({kind, who, opts}, during, _line), do: {kind, who, Map.put(opts, :while, during)}
  defp while(_event, _during, line), do: throw({:unsupported, line})

  # "This ability triggers only once each turn": after it has triggered this turn, its
  # event does nothing more (`Doppelgang.Triggers`).
  # "... only twice each turn" (`times_each_turn: 2`).
  defp once_each_turn(text) do
    case Regex.run(
           ~r/^(.+) This ability triggers only (once|twice)( each turn)?\.$/,
           text
         ) do
      [_, text, "once"] -> {text, %{only_once: true}}
      [_, text, "once", _] -> {text, %{once_each_turn: true}}
      [_, text, "twice", _] -> {text, %{times_each_turn: 2}}
      nil -> {text, %{}}
    end
  end

  # The limit is of one ability (603.2h: "only once each turn" is counted for that ability):
  # its place among the card's triggered abilities tells it from another that reads the same,
  # and is shared by the events of one ability ("... or ...").
  defp placed(triggers, card) do
    place = length(Map.get(card, :triggers, [])) + length(Map.get(card, :graveyard_triggers, []))

    Enum.map(triggers, fn trigger ->
      if Enum.any?([:once_each_turn, :times_each_turn, :only_once], &is_map_key(trigger, &1)),
        do: Map.put(trigger, :place, place),
        else: trigger
    end)
  end

  # "Do this only once each turn": the ability triggers each time, but what its controller may
  # do can be done once (`{:only_once, text}`, the first of the optional actions).
  defp do_once(text) do
    case String.split(text, " Do this only once each turn.") do
      [text, ""] -> text
      _ -> nil
    end
  end

  defp only_once(ctx, nil), do: ctx

  defp only_once(ctx, text) do
    effects =
      case ctx.effects do
        [{:may, who, action, then, otherwise}] ->
          [{:may, who, [{:only_once, text} | action], then, otherwise}]

        # (Looking at the card first is no part of it.)
        [{:look_top, _} = look, {:may, who, action, then, otherwise}] ->
          [look, {:may, who, [{:only_once, text} | action], then, otherwise}]

        _ ->
          throw({:unsupported, text <> " Do this only once each turn."})
      end

    %{ctx | effects: effects}
  end

  # Whether effects (or those of a "you may") return the source's card from the graveyard.
  defp returns_source?(effects) do
    Enum.any?(effects, fn
      {:return_source_to_battlefield, _, _} -> true
      {:return_source_to_battlefield, _, _, _} -> true
      {:return_source_to_hand} -> true
      {:return_source_attached, _} -> true
      {:may, _who, action, then, _} -> returns_source?(action ++ then)
      _ -> false
    end)
  end

  # "a creature", "another creature", "an artifact or creature": what may be sacrificed,
  # as a target requirement (though nothing is targeted).
  defp sacrifice_requirement(phrase), do: requirement(phrase, [:a])

  # What's put from the cards revealed: "a permanent card from among them into your hand"
  # (up to one), "any number of permanent cards with mana value X or less from among them
  # onto the battlefield".
  defp reveal_put(put) do
    case {Regex.run(~r/^an? (\w+) card from among them into your hand$/, put),
          Regex.run(
            ~r/^any number of (\w+) cards(?: with mana value (X|\d+) or less)? from among them onto the battlefield$/,
            put
          )} do
      {[_, type], _} ->
        {{0, 1}, type, nil, :hand}

      {_, [_, type | limit]} ->
        {{0, :any}, type, if(limit in [[], [""]], do: nil, else: mana_value_limit(hd(limit))),
         :battlefield}

      _ ->
        nil
    end
  end

  defp mana_value_limit("X"), do: :x
  defp mana_value_limit(n), do: String.to_integer(n)

  # What's taken from the cards looked at, and where the rest go.
  @dig_all ~r/^put (up to )?#{@number} of (?:them|those cards) (into your hand|on top of your library) and the rest (on the bottom of your library in (?:any|a random) order|into your graveyard)$/
  defp dig(put, rest) do
    case {put, rest} do
      # "Put two of them into your hand and the rest on the bottom of your library in any
      # order", "put up to one of them on top of your library and the rest ...".
      {<<"put ", _::binary>>, rest} ->
        case Regex.run(@dig_all, put) do
          [_, up_to, n, into, others] ->
            n = number(n)
            into = if into == "into your hand", do: :hand, else: :library

            to =
              cond do
                others == "into your graveyard" -> :graveyard
                String.contains?(others, "random") -> :bottom_random
                true -> :bottom
              end

            {{if(up_to == "", do: n, else: 0), n}, into, nil, to, rest}

          nil ->
            dig_one(put, rest)
        end

      _ ->
        dig_one(put, rest)
    end
  end

  defp dig_one(put, rest) do
    case {put, rest} do
      {"put one of them into your hand and the " <> other, rest}
      when other in ["rest into your graveyard", "other into your graveyard"] ->
        {{1, 1}, :hand, nil, :graveyard, rest}

      # "You may put one of those cards back on top of your library. Put the rest into your
      # graveyard": the card kept stays where it is.
      {"you may put one of those cards back on top of your library",
       ["put the rest into your graveyard" | rest]} ->
        {{0, 1}, :library, nil, :graveyard, rest}

      # 406.3: exiled face down (the only cards looked at and exiled that way here), "with a
      # hatching counter on it" (122.1).
      {"exile one of them face down" <> how, rest} ->
        case Regex.run(
               ~r/^(?: with an? (\w+) counter on it)?(?:, then| and) put the rest (into their graveyard|on the bottom of (?:your|that) library in a random order|on the bottom of your library in any order)$/,
               how
             ) do
          [_, counter, others] ->
            into = if counter == "", do: :exile, else: {:exile, %{counter_kind(counter) => 1}}

            to =
              cond do
                others == "into their graveyard" -> :graveyard
                String.ends_with?(others, "random order") -> :bottom_random
                true -> :bottom
              end

            {{1, 1}, into, nil, to, rest}

          nil ->
            throw({:unsupported, put})
        end

      {"you may reveal " <> reveal, ["put the rest on the bottom " <> order | rest]}
      when order in [
             "of your library in a random order",
             "of your library in any order",
             "in a random order"
           ] ->
        pattern =
          ~r/^(an?|any number of|up to \w+) (\w+(?: or \w+)?|non\w+, non\w+) cards?(?: with (?:power (\d+) or less|mana value less than or equal to (the number of [\w ]+)))? from among them and put (?:it|them) (into your hand|onto the battlefield)$/

        case !(reveal =~ ~r/^\S+(?: \S+)?? [A-Z]\w+ cards? /) && Regex.run(pattern, reveal) do
          [_, how_many, types, power, limit, into] ->
            take =
              case how_many do
                "any number of" -> {0, :any}
                "up to " <> n -> {0, number(n)}
                _ -> {0, 1}
              end

            # "A noncreature, nonland card": of none of those types.
            types =
              case String.split(types, ", ") do
                [_] ->
                  for type <- String.split(types, " or ") do
                    # ("A Dwarf or Equipment card": a subtype.)
                    if subtype = @subtypes[String.downcase(type)],
                      do: {:subtype, subtype},
                      else: known(Map.put(@types, "permanent", :permanent), type, "card type")
                  end

                none ->
                  {:none_of, for("non" <> type <- none, do: known(@types, type, "card type"))}
              end

            power = if power == "", do: nil, else: String.to_integer(power)

            # "Mana value less than or equal to the number of lands you control": counted as
            # it resolves.
            limit =
              case limit do
                "" ->
                  nil

                quantity ->
                  with {:ok, quantity} <- Quantity.read(quantity),
                       true <- resolves?(quantity) do
                    {:amount, quantity}
                  else
                    _ -> throw({:unsupported, reveal})
                  end
              end

            into = if into == "into your hand", do: :hand, else: :battlefield
            to = if String.ends_with?(order, "any order"), do: :bottom, else: :bottom_random

            {take, into, %{type: types, max_power: power, max_mana_value: limit}, to, rest}

          # "A creature card with mana value 3 or less", "a Dragon card": read as the cards looked
          # at (`{:look_top, n}`).
          none when none in [nil, false] ->
            :error
        end

      _ ->
        :error
    end
  end

  @permission ~r/^(?:until (?<before>end of turn|the end of your next turn|your next end step|you exile another card with ~), |(?<during>during any turn you put a lore counter on ~), |(?<exiled>for as long as (?:that card remains|they remain) exiled), |(?<controlled>for as long as you control ~), )?(?<who>you|its owner) may (?:look at and )?(?<what>play|cast) (?:(?<one>one|up to \w+) of )?(?:(?<many>any number of (?:spells|cards) from among) )?(?:that card|those cards|cards exiled this way|the exiled cards?|them|it)(?: from exile)?(?: (?<until>this turn|until the end of your next turn|until your next end step|for as long as (?:it remains|they remain) exiled))?(?<pay>, and mana of any type can be spent to cast (?:that spell|those spells|it|them)|, and you may spend mana as though it were mana of any color to cast it| without paying (?:its|their) mana costs?)?$/

  # `{what, until, pay, who}`: what `:play` or `:cast`, or `{:one_of, what}` for only one of
  # the cards ("you may play one of those cards"), `{:up_to, n, what}` for so many of them.
  defp permission(text) do
    case Regex.named_captures(@permission, text) do
      %{"who" => who, "what" => what, "one" => one, "pay" => pay} = c ->
        many? = c["many"] != ""

        until =
          case c["before"] <> c["during"] <> c["exiled"] <> c["controlled"] <> c["until"] do
            # 611.2b: and not again once it has ended.
            "for as long as you control ~" -> :while_controlled
            "you exile another card with ~" -> :until_another
            "this turn" -> :this_turn
            "end of turn" -> :this_turn
            "until the end of your next turn" -> :next_turn
            "the end of your next turn" -> :next_turn
            "until your next end step" -> :next_end_step
            "your next end step" -> :next_end_step
            "for as long as " <> _ -> :exiled
            # A Saga's: in this turn and in each later one it gets a lore counter.
            "during any turn " <> _ -> :lore_turns
            # Cast "any number of" them as it resolves: any time this turn instead.
            "" when many? -> :this_turn
            # "You may play the exiled card": by the end of the turn.
            "" -> if(text =~ "the exiled card", do: :this_turn)
            _ -> nil
          end

        pay =
          case pay do
            "" -> :mana_cost
            " without paying " <> _ -> :free
            ", and you may spend mana as though " <> _ -> :any_colour
            _ -> :any_type
          end

        who = if who == "you", do: :you, else: :owner
        what = if what == "play", do: :play, else: :cast

        what =
          case one do
            "" -> what
            "one" -> {:one_of, what}
            "up to " <> n -> {:up_to, number(n), what}
          end

        if until, do: {what, until, pay, who}

      nil ->
        nil
    end
  end

  # "Whenever another creature dies, or a creature card leaves your graveyard, ...": the
  # events go on while what follows a comma starts with "or".
  defp or_events(event, "or " <> _ = text) do
    case String.split(text, ", ", parts: 2) do
      [more, rest] -> or_events(event <> ", " <> more, rest)
      [_] -> {event, text}
    end
  end

  # "Whenever you cast an artifact, instant, or sorcery spell, ...": a list of card types.
  defp or_events(event, text) do
    with [_, type, "or " <> _ = more] <- Regex.run(~r/^(\w+), (or .+)$/, text),
         true <- is_map_key(@types, type),
         {event, then} when then != more <- or_events(event <> ", " <> type, more) do
      {event, then}
    else
      _ -> listed_event(event, text)
    end
  end

  # "You cast a spell that's white, blue, black, or red", "one or more Scouts, Pirates, and/or
  # Rogues you control deal combat damage to a player": an event that reads only with what comes
  # after its first commas.
  defp listed_event(event, text) do
    parts = String.split(text, ", ")

    # The longest that reads: "you cast a spell that's white" does too.
    Enum.find_value(min(length(parts) - 1, 5)..1//-1, {event, text}, fn i ->
      {more, then} = Enum.split(parts, i)
      longer = Enum.join([event | more], ", ")
      if Trigger.read(longer) != :error, do: {longer, Enum.join(then, ", ")}
    end)
  end

  # Whether an ability of the card makes it prepared ("~ becomes prepared", perhaps within
  # a condition).
  defp prepares?(card) do
    abilities = Map.get(card, :triggers, []) ++ Map.get(card, :abilities, [])
    Enum.any?(abilities, &prepares_in?(Map.get(&1, :effects, [])))
  end

  defp prepares_in?({:prepare, :source}), do: true
  defp prepares_in?(list) when is_list(list), do: Enum.any?(list, &prepares_in?/1)
  # An ability waiting for an event (a delayed trigger) makes it prepared.
  defp prepares_in?(map) when is_map(map), do: prepares_in?(Map.values(map))
  defp prepares_in?(tuple) when is_tuple(tuple), do: prepares_in?(Tuple.to_list(tuple))
  defp prepares_in?(_), do: false

  defp germ do
    {:ok, germ, %{}} = parse("Phyrexian Germ\nCreature — Phyrexian Germ 0/0")
    germ |> Map.drop([:name, :mana_cost]) |> Map.put(:colours, [:B])
  end

  # "Gets +1/+1 for each ...", by what `Doppelgang.Characteristics` multiplies by: counters
  # on the source ("for each +1/+1 counter on this Aura"), cards in a zone of the source's
  # controller ("for each creature card in your graveyard", "for each card in your hand"),
  # or their permanents of a printed card type ("for each other artifact you control").
  # "For each Artificer you control and each Artificer card in your graveyard": both counts.
  # "For each of its creature types, to a maximum of 10": its own (`per_creature_type`, the most).
  defp per_each(static, "of its creature types, to a maximum of " <> n),
    do: Map.put(static, :per_creature_type, number(n))

  defp per_each(static, text) do
    case String.split(text, " and each ") do
      [_] -> per_each_one(static, text)
      parts -> parts |> Enum.map(&per_each_one(static, &1)) |> then(&%{several: &1})
    end
  end

  # "Where X is your speed", "your life total".
  defp per_each_one(static, "your speed"), do: Map.put(static, :per_player, :speed)
  defp per_each_one(static, "your life total"), do: Map.put(static, :per_player, :life)

  # "Where X is the greatest mana value among other artifacts you control".
  defp per_each_one(static, "the greatest mana value among " <> _ = text) do
    case Quantity.read(text) do
      {:ok, {:greatest_mana_value, {:permanent, _} = requirement}} ->
        Map.put(static, :per_greatest_value, requirement)

      _ ->
        throw({:unsupported, "for each " <> text})
    end
  end

  defp per_each_one(static, text) do
    case Quantity.each(text) do
      {:ok, {:source_counters, kind}} when kind != :any ->
        Map.put(static, :per_counter, kind)

      {:ok, {:hand_cards, types}} ->
        Map.put(static, :per_card, {:hand, types})

      {:ok, {:graveyard_cards, types}} when is_list(types) or types == :any ->
        Map.put(static, :per_card, {:graveyard, types})

      {:ok, {:per, n, {:graveyard_cards, types}}} when is_list(types) or types == :any ->
        Map.merge(static, %{per_card: {:graveyard, types}, per_every: n})

      {:ok, {:all_graveyard_cards, types}} ->
        Map.put(static, :per_card, {:all_graveyards, types})

      {:ok, {:graveyard_matching, filters}} ->
        Map.put(static, :per_card, {:graveyard_matching, filters})

      {:ok, {:attached_to_subject, {:permanent, [subtypes: subtypes]}}} ->
        Map.put(static, :per_attached, subtypes)

      {:ok, {:attached_to_subject, {:permanent, [subtype: subtype]}}} ->
        Map.put(static, :per_attached, [subtype])

      # "For each other creature you control with the same name as that creature": other than
      # the one that gets it.
      {:ok, {:count, {:creature, [:another, {:controller, :you}, {:same_name, :it}]}}} ->
        Map.put(static, :per_namesake, true)

      {:ok, {:graveyards_of, n}} ->
        Map.put(static, :per_card, {:graveyards_of, n})

      # "For each color among other legendary permanents you control".
      {:ok,
       {:colours_among, {:permanent, [:another, {:supertype, _} = kind, {:controller, :you}]}}} ->
        Map.put(static, :per_permanent, {:colours, :other, kind})

      # "For each color among Allies you control".
      {:ok, {:colours_among, {:permanent, [{:subtype, _} = kind, {:controller, :you}]}}} ->
        Map.put(static, :per_permanent, {:colours, :any, kind})

      # "For each color among permanents you control" (105.2).
      {:ok, {:colours_among, {:permanent, [{:controller, :you}]}}} ->
        Map.put(static, :per_permanent, {:colours, :all, :any})

      # "For each creature that entered the battlefield under your control this turn".
      {:ok, {:happened_count, [{:enters, _, _}] = events}} ->
        Map.put(static, :per_happened, events)

      {:ok, {:count, {:permanent, [{:subtype, subtype}, :attached_to_source]}}} ->
        Map.put(static, :per_attached, [subtype])

      # 201.2: "for each other creature on the battlefield named ~", whoever controls it.
      {:ok, {:count, {:creature, filters}}}
      when filters in [[:another, {:named, :self}], [{:named, :self}, :another]] ->
        Map.put(static, :per_named_alike, true)

      {:ok, {:count, requirement}} ->
        Map.put(static, :per_permanent, per_permanent(requirement, text))

      _ ->
        throw({:unsupported, "for each " <> text})
    end
  end

  defp per_permanent({:creature, filters}, text),
    do: per_permanent({:permanent, [{:types, [:creature]} | filters]}, text)

  # One type, or any of several ("for each artifact and/or enchantment you control").
  defp per_permanent({:permanent, [{:types, types} | filters]}, text) do
    type = if match?([_], types), do: hd(types), else: types

    case filters do
      [{:controller, :you}] -> {type, :all}
      [:another, {:controller, :you}] -> {type, :other}
      [:modified, {:controller, :you}] -> {type, :all, :modified}
      [:another, :modified, {:controller, :you}] -> {type, :other, :modified}
      # "For each legendary creature you control".
      [{:supertype, _} = supertype, {:controller, :you}] -> {type, :all, supertype}
      _ -> throw({:unsupported, "for each " <> text})
    end
  end

  # "For each Officer token you control".
  defp per_permanent({:permanent, [{:subtype, subtype}, :token, {:controller, :you}]}, _text),
    do: {{:subtype, subtype}, :all, :token}

  # "For each Forest you control": a subtype, not a type.
  defp per_permanent({:permanent, [{:subtype, subtype}, {:controller, :you}]}, _text),
    do: {{:subtype, subtype}, :all}

  # "For each other Goblin you control".
  defp per_permanent(
         {:permanent, [:another, {:subtype, subtype}, {:controller, :you}]},
         _text
       ),
       do: {{:subtype, subtype}, :other}

  defp per_permanent(
         {:permanent, [{:subtype, subtype}, :another, {:controller, :you}]},
         _text
       ),
       do: {{:subtype, subtype}, :other}

  # "For each creature and/or Vehicle you control": one of these types or subtypes.
  defp per_permanent(
         {:permanent, [{:or, [types: _, subtype: _] = kinds}, {:controller, :you}]},
         _
       ),
       do: {{:or, Keyword.values(kinds) |> then(fn [ts, s] -> [ts, {:subtype, s}] end)}, :all}

  defp per_permanent(_requirement, text), do: throw({:unsupported, "for each " <> text})

  defp where_x_counted(text) do
    case Regex.run(
           ~r/^(.+) ([+-])(X|0)\/([+-])(X|0), where X is (?:the number of )?((?<=of ).+?|the greatest mana value .+?|your speed|your life total)\.?$/,
           text
         ) do
      [_, before, p, a, t, b, counted] ->
        one = fn
          "X" -> "1"
          n -> n
        end

        "#{before} #{p}#{one.(a)}/#{t}#{one.(b)} for each #{counted}" <>
          if(String.ends_with?(text, "."), do: ".", else: "")

      nil ->
        text
    end
  end

  # "Is a Wizard in addition to its other types and has "Whenever you cast ..."".
  defp static("is a" <> _ = text) when binary_part(text, byte_size(text) - 1, 1) in ["\"", "."] do
    case Regex.run(~r/^is (an? [^"]+ in addition to its other types) and has ("[^"]+")\.?$/, text) do
      [_, is, quoted] ->
        Map.merge(
          Map.merge(%{power: 0, toughness: 0}, becomes(is)),
          quoted_ability(quoted)
        )

      nil ->
        static_text(text)
    end
  end

  # 205.1b: "gets -4/-0, can't block, and is a Salamander": its creature types are replaced.
  defp static(text) do
    case Regex.run(~r/^(gets [^"]+), and is an? ([A-Z]\w+)\.?$/, text) ||
           Regex.run(
             ~r/^(gets \S+) and is an? ([A-Z]\w+) ([A-Z]\w+) in addition to its other types\.?$/,
             text
           ) do
      # "Gets +2/+2 and is a Spider Hero in addition to its other types."
      [_, more, a, b] ->
        types = for word <- [a, b], do: known(@subtypes, String.downcase(word), "subtype")
        Map.put(static(more), :add_subtypes, types)

      [_, more, subtype] ->
        subtype = known(@subtypes, String.downcase(subtype), "subtype")
        Map.put(static(more), :set_subtypes, [subtype])

      nil ->
        # 702.73a: "gets +2/+2 and is all creature types".
        case String.split(String.trim_trailing(text, "."), " and is all creature types") do
          [more, ""] -> Map.put(static(more), :all_creature_types, true)
          _ -> static_list(text) || static_text(text)
        end
    end
  end

  # 613.1: "gets +1/+0, has "Whenever ...," and is a Cleric in addition to its other types",
  # "gets +2/+2 for each artifact you control and is an Artificer in addition to ...": a list of
  # what it gets, has and is, each read on its own.
  defp static_list(text) do
    quotes = for [_, quote] <- Regex.scan(~r/"([^"]*)"/, text), do: quote

    parts =
      text
      |> String.trim_trailing(".")
      |> then(&Regex.replace(~r/"[^"]*"/, &1, "«»"))
      |> String.split(~r/,? and (?=(?:gets|has|is an?) )|, (?=(?:gets|has|is an?) )/)

    if length(parts) > 1 and
         Enum.any?(parts, &(&1 =~ ~r/^is an? [A-Z]\w+ in addition to its other types$/)) do
      {parts, []} =
        Enum.map_reduce(parts, quotes, fn part, quotes ->
          case {String.contains?(part, "«»"), quotes} do
            {true, [quote | quotes]} ->
              {String.replace(part, "«»", ~s("#{String.trim_trailing(quote, ",")}")), quotes}

            _ ->
              {part, quotes}
          end
        end)

      parts |> Enum.map(&static_text/1) |> Enum.reduce(&merge_static(&2, &1))
    end
  end

  # What an Aura or Equipment does to what it's attached to: "gets +2/+2 and has trample",
  # "can't attack or block". Restrictions are kept with the keywords, as `:cant_attack`,
  # `:cant_block`, `:cant_activate` and `:cant_activate_nonmana`.
  defp static_text(text) do
    text = text |> String.trim_trailing(".") |> where_x_counted()

    cond do
      # 205.1b: "is a 3/3 red Spirit creature with haste. It's still a land".
      match = Regex.run(~r/^is (an? .+)\. It's still an? \w+$/, text) ->
        Map.merge(%{power: 0, toughness: 0}, match |> Enum.at(1) |> becomes() |> still())

      # 613.4b: "has base power and toughness X/X, where X is your life total", counted all
      # the time.
      match = Regex.run(~r/^has base power and toughness X\/X, where X is (.+)$/, text) ->
        case Quantity.read(Enum.at(match, 1)) do
          {:ok, :life_total} -> %{power: 0, toughness: 0, keywords: [], base_amount: :life_total}
          _ -> throw({:unsupported, text})
        end

      # "Creatures you control have base power and toughness each equal to the number of creatures
      # you control."
      text == "has base power and toughness each equal to the number of creatures you control" ->
        %{power: 0, toughness: 0, keywords: [], base_amount: {:count, {:creature, []}}}

      # 613.4b: one of the two.
      match = Regex.run(~r/^has base (power|toughness) (\d+)$/, text) ->
        [_, which, n] = match
        n = String.to_integer(n)
        base = if which == "power", do: {n, nil}, else: {nil, n}
        %{power: 0, toughness: 0, keywords: [], base: base}

      String.starts_with?(text, "has base power and toughness ") ->
        static_layers(text)

      # 510.1: "Each creature you control assigns combat damage equal to its toughness rather
      # than its power."
      text == "assigns combat damage equal to its toughness rather than its power" ->
        %{power: 0, toughness: 0, keywords: [:assigns_toughness]}

      # 510.1: only while its toughness is the greater (`Doppelgang.Combat`).
      text ==
          "assigns combat damage equal to its toughness rather than its power while that's greater" ->
        %{power: 0, toughness: 0, keywords: [:assigns_greater_toughness]}

      # 702.184: "stations permanents using its toughness rather than its power".
      text == "stations permanents using its toughness rather than its power" ->
        %{power: 0, toughness: 0, keywords: [:stations_toughness]}

      # 105.3: "is the chosen color", the one chosen as it entered.
      text == "is the chosen color" ->
        %{power: 0, toughness: 0, keywords: [], colours: :chosen}

      true ->
        static_gets(text)
    end
  end

  # "Has base power and toughness 5/5, has menace, and is a black Demon in addition to its
  # other colors and types": base power and toughness (7b), keywords (6), colours added (5)
  # and subtypes added (4).
  # 205.1a, 613.1d, 613.4b: "is a 3/4 Ninja creature and has hexproof": those types, power and
  # toughness, and keywords.
  defp static_is_replaced(text, is) do
    case Regex.run(~r/^(an? \d+\/\d+ [^"]+? creature)(?: and has (.+))?$/, is) do
      [_, becomes | has] ->
        %{power: 0, toughness: 0}
        |> Map.merge(becomes(becomes))
        |> Map.update!(:keywords, &(&1 ++ has_keywords(has)))

      nil ->
        static_loses_types(text, is)
    end
  end

  # "Is a Swamp in addition to its other land types": 305.6, with the mana ability of a basic
  # land type.
  defp static_is_also(is) do
    static = Map.merge(%{power: 0, toughness: 0}, becomes(is))

    case static do
      %{add_subtypes: [type]} when is_map_key(@land_mana, type) ->
        Map.merge(static, %{land_type: type, abilities: [mana_ability([:tap], @land_mana[type])]})

      _ ->
        static
    end
  end

  # 205.1a, 613.4b: "is a Human Citizen with base power and toughness 1/1 and can't be blocked":
  # those creature types instead of its own.
  defp static_loses_types(text, is) do
    case Regex.run(
           ~r/^(an? .+ with base power and toughness \d+\/\d+) and (can't be blocked)$/,
           is
         ) do
      [_, becomes, restriction] ->
        %{power: 0, toughness: 0}
        |> Map.merge(becomes(becomes))
        |> Map.update!(:keywords, &(&1 ++ restrictions(restriction)))

      nil ->
        static_loses_other_types(text, is)
    end
  end

  defp static_loses_other_types(text, is) do
    {is, quotes} =
      case Regex.run(~r/^([^"]*)"([^"]+)"([^"]*)$/, is) do
        [_, before, quote, rest] ->
          {before <> "«0»" <> rest,
           [if(String.ends_with?(quote, "."), do: quote, else: quote <> ".")]}

        nil ->
          {is, []}
      end

    with [_, is | lost] <-
           Regex.run(~r/^(.+?) and (?:it )?loses all other card types( and abilities)?$/, is),
         {:ok, %{keep: nil, supertypes: [], base: nil} = d} <- Description.read(is) do
      crew = if d.crew, do: [token_abilities("Crew #{d.crew}")], else: []
      cards = crew ++ for(i <- d.quotes, do: token_abilities(Enum.at(quotes, i)))

      Enum.reduce(
        cards,
        %{power: 0, toughness: 0, set_subtypes: []}
        |> Map.merge(Description.changes(d))
        |> then(&if lost != [], do: Map.put(&1, :loses_abilities, true), else: &1),
        fn card, static ->
          if Map.keys(card) -- [:abilities, :triggers] != [], do: throw({:unsupported, text})
          Map.merge(static, card, fn _, a, b -> a ++ b end)
        end
      )
    else
      _ -> throw({:unsupported, text})
    end
  end

  defp static_layers(text) do
    text
    |> String.split(~r/, and |, | and (?=can't be blocked by)/)
    |> Enum.reduce(%{power: 0, toughness: 0, keywords: []}, fn part, static ->
      cond do
        match = Regex.run(~r/^has base power and toughness (\d+)\/(\d+)$/, part) ->
          [_, p, t] = match
          Map.put(static, :base, {String.to_integer(p), String.to_integer(t)})

        match = Regex.run(~r/^is an? (.+) in addition to its other colors and types$/, part) ->
          {colours, subtypes} =
            match
            |> Enum.at(1)
            |> String.split(" ")
            |> Enum.split_with(&Map.has_key?(@colours, String.downcase(&1)))

          subtypes =
            Enum.map(
              subtypes,
              &(Words.subtypes()[String.downcase(&1)] || throw({:unsupported, part}))
            )

          static
          |> Map.put(:add_colours, Enum.map(colours, &colour(String.downcase(&1))))
          |> Map.put(:add_subtypes, subtypes)

        true ->
          Map.update!(static, :keywords, &(&1 ++ static_part(part)))
      end
    end)
  end

  # "Gets +1/+1 and has "{3}, {T}: ..."": what it gets, and the ability it gains.
  defp static_gets(text) do
    case Regex.run(~r/^(gets [^"]+?|can't [^"]+?) and has ("[^"]+")$/, text) do
      [_, "can't " <> _ = restriction, quoted] ->
        Map.merge(
          %{power: 0, toughness: 0, keywords: restrictions(restriction)},
          quoted_ability(quoted)
        )

      [_, gets, quoted] ->
        Map.merge(
          static_gets(gets),
          quoted_ability(quoted)
        )

      nil ->
        # "Gets +5/+5 and has first strike, haste, and "Whenever ~ deals ..."".
        case Regex.run(~r/^((?:gets [^"]+ and )?has [^"]+?),? and ("[^"]+")$/, text) do
          [_, first, quoted] ->
            gained = quoted_ability(quoted)
            Map.merge(static_gets(first), gained)

          nil ->
            static_gets_plain(text)
        end
    end
  end

  # The abilities a static gives in quotes: activated and triggered ones, and what its controller
  # has by it ("You can't lose the game"). One that says anything else can't be given yet.
  defp quoted_ability(quoted) do
    quoted = String.trim(quoted, "\"")
    quoted = if String.ends_with?(quoted, "."), do: quoted, else: quoted <> "."
    ability = token_abilities(quoted)
    # (A restriction it states of itself is kept with its keywords.)
    # 702.21a: "Ward—Pay 2 life", a keyword.
    {ward, ability} = Map.pop(ability, :ward)

    ability =
      if ward,
        do: Map.update(ability, :keywords, [{:ward, ward}], &[{:ward, ward} | &1]),
        else: ability

    known = Map.take(ability, [:abilities, :triggers, :player_has, :keywords])
    more = Map.drop(ability, [:text, :abilities, :triggers, :player_has, :keywords])

    if known == %{} or map_size(more) > 0 or
         Enum.any?(
           Map.get(known, :keywords, []),
           &(not (is_tuple(&1) and elem(&1, 0) in [:max_attackers, :ward]))
         ),
       do: throw({:unsupported, quoted})

    known
  end

  defp static_gets_plain(text) do
    case Regex.run(
           ~r/^gets (?:an additional )?([+-]\d+)\/([+-]\d+)(?: for (?:each (?!every )|(?=every ))(.+?))?(?: and has (.+))?$/,
           text
         ) do
      [_, power, toughness | rest] ->
        {per_each, has} =
          case rest do
            [] -> {"", []}
            [per_each | has] -> {per_each, has}
          end

        static = %{
          power: String.to_integer(power),
          toughness: String.to_integer(toughness),
          keywords: has_keywords(has)
        }

        if per_each == "", do: static, else: per_each(static, per_each)

      nil ->
        case text do
          # A quoted ability it gains (`Doppelgang.Characteristics`).
          "has \"" <> quoted ->
            Map.merge(%{power: 0, toughness: 0, keywords: []}, quoted_ability(quoted))

          # 702.108a: "has prowess", a keyword that's a triggered ability.
          "has " <> has when is_map_key(@granted_triggers, has) ->
            {%{triggers: triggers}, _, _} = line(@granted_triggers[has], false, {%{}, nil, []})
            %{power: 0, toughness: 0, keywords: [], triggers: triggers}

          # 702.189: "has firebending 2".
          "has firebending " <> n ->
            {%{triggers: triggers}, _, _} = line("Firebending " <> n, false, {%{}, [], %{}})
            %{power: 0, toughness: 0, keywords: [], triggers: triggers}

          # "Other Allies you control have menace and prowess": keywords, then one that's a
          # triggered ability.
          "has " <> has when binary_part(has, byte_size(has), -8) == " prowess" ->
            {%{triggers: triggers}, _, _} = line("Prowess", false, {%{}, nil, []})
            [_, keywords] = Regex.run(~r/^(.+?),? and prowess$/, has)
            %{power: 0, toughness: 0, keywords: has_keywords([keywords]), triggers: triggers}

          "has hexproof and can't be blocked" ->
            %{power: 0, toughness: 0, keywords: [:hexproof, :unblockable]}

          "has " <> has ->
            # 205.1b: "has first strike and is an Assassin in addition to its other types".
            case Regex.run(~r/^(.+) and is an? (\w+) in addition to its other types$/, has) do
              [_, has, subtype] ->
                subtype = known(@subtypes, String.downcase(subtype), "subtype")
                %{power: 0, toughness: 0, keywords: has_keywords([has]), add_subtypes: [subtype]}

              nil ->
                %{power: 0, toughness: 0, keywords: has_keywords([has])}
            end

          "can't be blocked" ->
            %{power: 0, toughness: 0, keywords: [:unblockable]}

          # 305.7: "nonbasic lands are Islands": that land type and its mana ability, and no
          # other.
          "are " <> type ->
            type =
              known(
                @subtypes,
                type |> String.downcase() |> String.replace(~r/(?<!plain)s$/, ""),
                "land type"
              )

            %{
              power: 0,
              toughness: 0,
              keywords: [],
              set_subtypes: [type],
              land_type: type,
              loses_abilities: true,
              abilities: [mana_ability([:tap], @land_mana[type])]
            }

          # 205.1a: it has its other types.
          "isn't a creature" ->
            %{power: 0, toughness: 0, keywords: [], remove_types: [:creature]}

          # 613.1d, 613.1f: "is a colorless land with "{T}: Add {C}" and loses all other card
          # types and abilities": the land it is replaces its types (and subtypes), colours
          # and abilities, and has the ability quoted.
          "is " <> is ->
            if String.contains?(is, " in addition to its other "),
              do: static_is_also(is),
              else: static_is_replaced(text, is)

          "loses all abilities and is " <> is ->
            # "... and "{T}: Add {C}" named Humble Merchant": what it has instead (its name isn't
            # modelled).
            {is, has} =
              case Regex.run(~r/^([^"]+) and ("[^"]+")(?: named [A-Z][\w ]+)?$/, is) do
                [_, is, quoted] -> {is, quoted_ability(quoted)}
                nil -> {is, %{}}
              end

            %{power: 0, toughness: 0, keywords: [], loses_abilities: true}
            |> Map.merge(becomes(is))
            |> Map.merge(Map.drop(has, [:text]))

          # "Loses all abilities and doesn't untap during its controller's untap step".
          "loses all abilities and " <> restriction ->
            %{power: 0, toughness: 0, keywords: restrictions(restriction), loses_abilities: true}

          # "Loses trample and can't have or gain trample": whatever else grants it.
          "loses " <> loses ->
            case Regex.run(~r/^(.+) and can't have or gain (.+)$/, loses) do
              [_, lost, lost] ->
                %{power: 0, toughness: 0, keywords: [], cant_have: has_keywords([lost])}

              _ ->
                throw({:unsupported, text})
            end

          "gets " <> _ ->
            case Regex.run(~r/^gets ([+-]\d+)\/([+-]\d+)(?: and|,) (.+)$/, text) do
              # "Gets +2/+0 and can't block", "gets +2/+2, has flying, and attacks each
              # combat if able".
              [_, power, toughness, rest] ->
                {lost, kept} =
                  rest
                  |> String.split(~r/, and |, | and (?=loses )/)
                  |> Enum.split_with(&String.starts_with?(&1, "loses "))

                keywords = for part <- kept, k <- static_part(part), do: k

                %{
                  power: String.to_integer(power),
                  toughness: String.to_integer(toughness),
                  keywords: keywords
                }
                |> then(fn static ->
                  cond do
                    lost == [] ->
                      static

                    # 613.1f: "gets -5/-0 and loses all abilities".
                    lost == ["loses all abilities"] ->
                      Map.put(static, :loses_abilities, true)

                    true ->
                      Map.put(
                        static,
                        :loses_keywords,
                        lost
                        |> Enum.map(&String.replace_prefix(&1, "loses ", ""))
                        |> then(&has_keywords([Enum.join(&1, ", ")]))
                      )
                  end
                end)

              nil ->
                throw({:unsupported, text})
            end

          _ ->
            %{power: 0, toughness: 0, keywords: restrictions(text)}
        end
    end
  end

  # What something becomes (205.1, 613.1d), read by `Doppelgang.Oracle.Description`, as the
  # changes an effect makes (its name isn't modelled, since no rule here reads names).
  # Quoted abilities ("with "~ gets +1/+1 for each artifact you control"") are among `quotes`.
  defp becomes(text, quotes \\ []) do
    case Description.read(text) do
      {:ok, %{crew: nil, supertypes: []} = d} ->
        if Enum.any?(d.quotes, &(&1 >= length(quotes))), do: throw({:unsupported, text})

        # A quoted ability is a sentence whether or not its full stop is inside the quotes.
        abilities =
          for i <- d.quotes,
              do: token_abilities(String.trim_trailing(Enum.at(quotes, i), ".") <> ".")

        Enum.reduce(abilities, Description.changes(d), fn card, changes ->
          if Map.keys(card) -- [:abilities, :triggers, :statics, :keywords] != [],
            do: throw({:unsupported, text})

          Map.merge(changes, card, fn _, a, b -> a ++ b end)
        end)

      _ ->
        throw({:unsupported, text})
    end
  end

  # 205.1b: what "is still a land" keeps its types and subtypes besides the new ones.
  defp still(changes) do
    Enum.reduce([set_types: :add_types, set_subtypes: :add_subtypes], changes, fn
      {set, add}, changes when is_map_key(changes, set) ->
        {new, changes} = Map.pop(changes, set)
        Map.put(changes, add, new)

      _, changes ->
        changes
    end)
  end

  defp pt({p, t}), do: {String.to_integer(p), String.to_integer(t)}

  defp has_keywords([]), do: []

  defp has_keywords([text]) do
    text
    # 702.16a: "protection from each color".
    |> String.replace(
      "from each color",
      "from white and from blue and from black and from red and from green"
    )
    |> String.split(~r/, and |, | and /)
    |> Enum.map_reduce(nil, fn
      # "protection from black and from red": each quality its own ability (702.16a).
      "from " <> quality, previous when previous != nil ->
        {granted_keyword(previous <> " from " <> quality, text), previous}

      k, _previous ->
        {granted_keyword(k, text), granted_family(k)}
    end)
    |> elem(0)
  end

  defp granted_keyword(k, text),
    do:
      Map.get(@keyword_atoms, k) || protection(k) || granted_ward(k) || @landwalks[k] ||
        throw({:unsupported, "has " <> text})

  # 702.21a: "has ward {2}".
  defp granted_ward("ward " <> cost),
    do: if(cost =~ ~r/^(\{[^}]+\})+$/, do: {:ward, mana_cost(cost)})

  defp granted_ward(_), do: nil

  defp granted_family("protection from " <> _), do: "protection"
  defp granted_family("hexproof from " <> _), do: "hexproof"
  defp granted_family(_), do: nil

  defp static_part("has hexproof and can't be blocked"), do: [:hexproof, :unblockable]
  defp static_part("has " <> keywords), do: has_keywords([keywords])
  defp static_part("attacks each combat if able"), do: [:attacks_each_combat]
  defp static_part(restriction), do: restrictions(restriction)

  defp restrictions(text) do
    case text do
      "can't attack or block" ->
        [:cant_attack, :cant_block]

      "can't be blocked" ->
        [:unblockable]

      "hexproof and can't be blocked" ->
        [:hexproof, :unblockable]

      # 122.1: no counters at all (`State.counters_put/6`).
      "can't become untapped and can't have counters put on it" ->
        [:cant_untap, :no_counters]

      "can't become untapped" ->
        [:cant_untap]

      "can't block" ->
        [:cant_block]

      # 509.1b: a restriction on how it's blocked, like menace (702.110b).
      "can't be blocked except by three or more creatures" ->
        [{:min_blockers, 3}]

      "can't attack" ->
        [:cant_attack]

      # 702.3b: it may attack, though it still has defender.
      "can attack as though it didn't have defender" ->
        [:attacks_despite_defender]

      # 508.1d.
      "attacks each combat if able" ->
        [:attacks_each_combat]

      # 509.1b: the opposite of menace.
      "can't be blocked by more than one creature" ->
        [{:max_blockers, 1}]

      # 602.5: "~ doesn't untap during its controller's untap step and its activated abilities
      # can't be activated."
      "doesn't untap during its controller's untap step and its activated abilities can't be activated" ->
        [:doesnt_untap, :cant_activate]

      # It can't be returned to pay for beam me up.
      "doesn't untap during its controller's untap step and can't be beamed up" ->
        [:doesnt_untap, :cant_be_beamed]

      # 506.3: a planeswalker no creature may attack.
      "can't be attacked" ->
        [:cant_be_attacked]

      # 509.1c: a requirement on the defending player's blocks.
      "must be blocked if able" ->
        [:must_be_blocked]

      untap
      when untap in [
             "doesn't untap during its controller's untap step",
             "doesn't untap during your untap step"
           ] ->
        [:doesnt_untap]

      # 704.5i doesn't put it into the graveyard (`Doppelgang.Turn`).
      "isn't put into its owner's graveyard for having 0 loyalty" ->
        [:zero_loyalty_stays]

      # 509.1a: it may block one more attacker (`Doppelgang.Combat`).
      "can block an additional creature each combat" ->
        [:extra_block]

      "can't attack or block, and its activated abilities can't be activated" ->
        [:cant_attack, :cant_block, :cant_activate]

      "can't attack or block, and its activated abilities can't be activated unless they're mana abilities" ->
        [:cant_attack, :cant_block, :cant_activate_nonmana]

      # 702.122: a creature that "can't crew Vehicles" can't be tapped for a crew cost.
      "can't attack, block, or crew Vehicles. Its activated abilities " <>
          "can't be activated unless they're mana abilities" ->
        [:cant_attack, :cant_block, :cant_crew, :cant_activate_nonmana]

      _ ->
        case Regex.run(
               ~r/^can't be blocked by creatures with power (\d+) or (greater|less)$/,
               text
             ) do
          [_, n, "greater"] -> [{:cant_be_blocked_by_power, :at_least, String.to_integer(n)}]
          [_, n, "less"] -> [{:cant_be_blocked_by_power, :at_most, String.to_integer(n)}]
          nil -> throw({:unsupported, text})
        end
    end
  end

  defp merge_static(a, b) do
    Map.merge(a, b, fn
      key, x, y when key in [:power, :toughness] -> x + y
      _key, x, y when is_list(x) -> x ++ y
      _key, _x, y -> y
    end)
  end

  @counter_kinds Words.counter_kinds()

  # 122.1: a kind of counter; 122.1b: a keyword counter ("a menace counter"), the keyword.
  defp counter_kind(word) do
    case @keyword_atoms do
      %{^word => keyword} when is_atom(keyword) -> keyword
      _ -> known(@counter_kinds, word, "counter kind")
    end
  end

  # What a condition says, as `Doppelgang.Condition` reads it (`Doppelgang.Oracle.Conditions`).
  # `it`: whether "it" in it is the source of the ability (`{:it_is, state}`).
  defp condition(text, it \\ :source) do
    case read_condition(text, it) do
      {:ok, condition} -> condition
      :error -> throw({:unsupported, text})
    end
  end

  # A condition about "it" (`{:it, :now | :was, filter}`): the target the effect is about.
  defp about({:it, tense, filter}, %{it: i}) when is_integer(i),
    do: {:target_fits, tense, i, filter}

  # "If it's a creature": a target, as it is now, or the source.
  defp about({:it_is, type}, %{it: i}) when is_integer(i) and type in @type_atoms,
    do: {:target_is, i, type}

  defp about({:it_is, state}, %{it: it}) when it in [nil, :source], do: {:source_is, state}
  defp about({:it_is, _}, _ctx), do: throw({:unsupported, "a condition on it"})

  defp about({:not, {:it_is, _} = condition}, ctx), do: {:not, about(condition, ctx)}

  defp about({either, conditions}, ctx) when either in [:any_of, :all_of] and is_list(conditions),
    do: {either, Enum.map(conditions, &about(&1, ctx))}

  defp about({:it, _, _}, _ctx), do: throw({:unsupported, "a condition on it"})
  # "If its mana value is ...": of what the effect acts on.
  defp about({:mana_value_at_most, :it, amount}, %{it: i}) when is_integer(i) or i == :entered,
    do: {:mana_value_at_most, i, amount}

  defp about({:mana_value_at_most, :it, _}, _ctx),
    do: throw({:unsupported, "if its mana value"})

  # "If its controller has three or more poison counters": of the target the effect is about.
  defp about({:poison_at_least, :its_controller, n}, %{it: i}) when is_integer(i),
    do: {:poison_at_least, {:controller_of, i}, n}

  defp about({:poison_at_least, :its_controller, _}, _ctx),
    do: throw({:unsupported, "its controller"})

  defp about(condition, _ctx), do: condition

  defp read_condition(text, it) do
    case Conditions.read(text) do
      {:ok, {:it_is, state}} -> about_it(it, {:source_is, state})
      {:ok, {:not, {:it_is, state}}} -> about_it(it, {:not, {:source_is, state}})
      read -> read
    end
  end

  defp about_it(it, condition) when it in [nil, :source, :source_card], do: {:ok, condition}
  defp about_it(_it, _condition), do: :error

  # 614.1c: when a land enters untapped (see `Doppelgang.Card`). The entering land isn't on
  # the battlefield, so every land counted is "other".
  defp enters_unless(text) do
    case condition(text) do
      :your_turn ->
        :unless_your_turn

      {:control_at_least, n, requirement} ->
        unless_other(:at_least, n, requirement, text)

      {:not, {:control_at_least, n, requirement}} ->
        unless_other(:at_most, n - 1, requirement, text)

      condition ->
        {:unless, condition}
    end
  end

  defp unless_other(compare, n, {:permanent, [{:types, [:land]}, :another]}, _text),
    do: {:unless_other, compare, n, :land}

  defp unless_other(compare, n, {:permanent, [{:subtype, subtype}, :another]}, _text),
    do: {:unless_other, compare, n, subtype}

  defp unless_other(_compare, _n, _requirement, text), do: throw({:unsupported, text})

  # A static ability that affects objects (604.2): "~ gets +10/+10 as long as you control
  # ten or more lands", "During your turn, creatures you control with +1/+1 counters on
  # them have first strike". Nil for a line that isn't one.
  #
  # Who it affects, read by `Doppelgang.Oracle.Object` (see `Doppelgang.Card`): "~", "each
  # creature you control with a +1/+1 counter on it", "modified creatures you control",
  # "Vehicles you control", or a lord's subjects ("other Wolves and Werewolves you
  # control"). Nil for a subject that isn't one.
  defp static_subject("~"), do: :self

  defp static_subject(attached)
       when attached in ["enchanted creature", "enchanted permanent", "enchanted land"],
       do: :attached

  defp static_subject(subject) do
    case Object.read(subject) do
      # "Each land": whoever controls it.
      {:ok, %{determiner: :each, other: false, adjectives: [], qualifiers: []} = object}
      when object.nouns == [[{:type, :land}]] ->
        {:all_type, :land}

      {:ok, %{determiner: determiner} = object} when determiner in [nil, :each] ->
        yours(object, subject)

      _ ->
        nil
    end
  end

  defp yours(
         %{
           other: false,
           nouns: [[{:type, :creature}]],
           adjectives: [],
           qualifiers: [{:controller, :you}, {:counter, kind}]
         },
         _subject
       ),
       do: {:yours, {:counter, kind}}

  # "Permanents you control with counters on them have ward {1}".
  defp yours(
         %{
           other: false,
           plural: true,
           nouns: [[{:noun, :permanent}]],
           adjectives: [],
           qualifiers: [{:controller, :you}, {:counter, kind}]
         },
         _subject
       ),
       do: {:your_permanents, {:counter, kind}}

  defp yours(%{other: false, nouns: [[{:type, :creature}]], adjectives: [:modified]} = object, _)
       when object.qualifiers == [{:controller, :you}],
       do: {:yours, :modified}

  # "Planeswalkers you control have ...": by a card type other than creature, as by subtype.
  defp yours(%{other: false, plural: true, nouns: [[{:type, type}]]} = object, _subject)
       when type != :creature and object.adjectives == [] and
              object.qualifiers == [{:controller, :you}],
       do: {:your_type, type}

  # "Vehicles you control have menace": by subtype, for one that isn't a creature type.
  defp yours(%{other: false, plural: true, nouns: [[{:subtype, subtype}]]} = object, subject)
       when object.adjectives == [] and object.qualifiers == [{:controller, :you}] do
    if Words.creature_type?(subtype),
      do: your_creatures(object, subject),
      else: {:your_subtype, subtype}
  end

  defp yours(%{determiner: d, qualifiers: [{:controller, :you} | _]} = object, subject)
       when d in [nil, :each],
       do: your_creatures(object, subject)

  # "Creatures your opponents control".
  defp yours(%{determiner: nil, qualifiers: [{:controller, :opponent}]} = object, subject) do
    case your_creatures(%{object | qualifiers: [{:controller, :you}]}, subject) do
      {:your_creatures, filters} -> {:their_creatures, filters}
      _ -> matching(object, subject)
    end
  end

  # "Creatures", "other creatures": whoever controls them.
  defp yours(%{determiner: nil, qualifiers: []} = object, subject) do
    case your_creatures(%{object | qualifiers: [{:controller, :you}]}, subject) do
      {:your_creatures, filters} -> {:all_creatures, filters}
      _ -> matching(object, subject)
    end
  end

  # "Creatures of the chosen type": whoever controls them.
  defp yours(%{determiner: nil, qualifiers: [:chosen_type]} = object, subject) do
    case your_creatures(%{object | qualifiers: [{:controller, :you}, :chosen_type]}, subject) do
      {:your_creatures, filters} -> {:all_creatures, filters}
      _ -> nil
    end
  end

  defp yours(%{determiner: d, qualifiers: [_ | _]} = object, subject) when d in [nil, :each] do
    if Enum.any?(object.qualifiers, &match?({:controller, _}, &1)),
      do: matching(object, subject)
  end

  defp yours(_object, _subject), do: nil

  # Any other permanents ("other green creatures you control", "creatures you control with power
  # or toughness 1 or less"): those that meet a `Doppelgang.Target` requirement.
  defp matching(object, subject) do
    case Object.requirement(object) do
      {:ok, {kind, filters}} when kind in [:creature, :permanent] and is_list(filters) ->
        {:matching, {kind, filters}}

      # "Artifact creatures and Heroes you control".
      {:ok, {:any_of, requirements}} ->
        {:matching, {:any_of, requirements}}

      _ ->
        throw({:unsupported, subject})
    end
  end

  # "Creatures you control", "other artifact creatures you control", "other tapped creatures
  # you control", "other Wolves and Werewolves you control": a lord's subjects.
  defp your_creatures(object, subject) do
    with true <- object.plural or object.determiner == :each,
         true <-
           Enum.all?(
             object.adjectives,
             &(&1 in [:tapped, :untapped, :attacking, :nontoken, :equipped, :modified] or
                 match?({:supertype, _}, &1))
           ),
         [{:controller, :you} | with_keywords] <- object.qualifiers,
         true <-
           Enum.all?(
             with_keywords,
             &(match?({:with, k} when is_atom(k), &1) or &1 in [:chosen_type, :chosen_colour])
           ),
         {:ok, kinds} <- your_kinds(object.nouns) do
      {:your_creatures,
       if(object.other, do: [:another], else: []) ++ object.adjectives ++ kinds ++ with_keywords}
    else
      _ -> matching(object, subject)
    end
  end

  # "Artifact creatures": `{:type, _}` for each type besides creature, `{:subtypes, [s]}`
  # for each subtype ("Elf Warrior creatures"). "Wolves and Werewolves": one of those
  # creature types. "Creature tokens": `:token` (111.1).
  defp your_kinds([group]) do
    if List.last(group) == {:noun, :token},
      do:
        with({:ok, kinds} <- creature_kinds(Enum.drop(group, -1)), do: {:ok, kinds ++ [:token]}),
      else: creature_kinds(group)
  end

  # "Ninja and Rogue creatures": either.
  defp your_kinds(groups) do
    {init, [last]} = Enum.split(groups, -1)
    last = if match?([_, {:type, :creature}], last), do: Enum.take(last, 1), else: last
    groups = init ++ [last]
    subtypes = for [{:subtype, subtype}] <- groups, do: subtype
    if length(subtypes) == length(groups), do: {:ok, [{:subtypes, subtypes}]}, else: :error
  end

  # "Artifact creatures", "Elf creatures", "Elf Warrior creatures": each card type or
  # subtype before "creatures" is one the creature must have.
  defp creature_kinds(group) do
    case Enum.split(group, -1) do
      {kinds, [{:type, :creature}]} ->
        if Enum.all?(
             kinds,
             &(match?({:type, t} when t in @type_atoms, &1) or match?({:subtype, _}, &1))
           ),
           do:
             {:ok,
              Enum.map(kinds, fn
                {:subtype, s} -> {:subtypes, [s]}
                type -> type
              end)},
           else: :error

      {[], [{:subtype, subtype}]} ->
        {:ok, [{:subtypes, [subtype]}]}

      _ ->
        :error
    end
  end

  # A line of several static abilities, "As long as ..., ~ gets +1/+1. ~ gets an additional
  # +5/+5 as long as ...": each sentence one.
  defp static_ability(line) do
    case outside_quotes(String.split(line, ~r/(?<=\.) (?=[A-Z~])/)) do
      [_] ->
        static_sentence(line)

      sentences ->
        parts = Enum.map(sentences, &static_sentence/1)
        if Enum.all?(parts, & &1), do: List.flatten(parts)
    end
  end

  # Sentences cut apart inside a quoted ability are one again.
  defp outside_quotes(sentences) do
    sentences
    |> Enum.reduce([], fn sentence, acc ->
      case acc do
        [open | done] ->
          if odd_quotes?(open),
            do: [open <> " " <> sentence | done],
            else: [sentence, open | done]

        [] ->
          [sentence]
      end
    end)
    |> Enum.reverse()
  end

  defp odd_quotes?(text),
    do: text |> String.graphemes() |> Enum.count(&(&1 == "\"")) |> rem(2) == 1

  defp static_sentence(line) do
    # "As long as equipped creature's toughness is greater than its power, it assigns combat damage
    # equal to its toughness rather than its power."
    line =
      Regex.replace(
        ~r/^As long as (.+)'s toughness is greater than its power, it (assigns combat damage equal to its toughness rather than its power)\.$/,
        line,
        "\\1 \\2 while that's greater."
      )

    # "During your turn, as long as [condition], ~ is ...": while both hold.
    line =
      Regex.replace(
        ~r/^During your turn, as long as ([^,]+), (.+)\.$/,
        line,
        "During your turn, \\2 as long as \\1."
      )

    # "As long as [condition], ~ gets ..." reads like "~ gets ... as long as [condition]".
    line =
      case Regex.run(~r/^As long as ([^,]+), (.+?)\.("?)$/, line) do
        # "As long as ~ has two or more counters on it, it has ...": ~.
        [_, "~ " <> _ = condition, "it " <> rest, quote] ->
          "~ #{rest}#{closing(quote)} as long as #{condition}."

        # "As long as ~ is tapped, it's a Human Citizen with base power and toughness 1/1 ...".
        [_, "~ " <> _ = condition, "it's " <> rest, quote] ->
          "~ is #{rest}#{closing(quote)} as long as #{condition}."

        # "As long as there are four or more card types among cards exiled with ~, it has ...".
        [whole, condition, "it " <> rest, quote] ->
          if String.ends_with?(condition, " ~"),
            do: "~ #{rest}#{closing(quote)} as long as #{condition}.",
            else: "it #{whole |> String.split(", it ", parts: 2) |> List.last()}"

        [_, condition, rest, quote] ->
          "#{rest}#{closing(quote)} as long as #{condition}."

        nil ->
          line
      end

    # "~ has first strike during your turn."
    line =
      Regex.replace(
        ~r/^([^",]+) (has [^",]+) during your turn\.$/,
        line,
        "During your turn, \\1 \\2."
      )

    {during, rest} =
      case line do
        "During your turn, " <> rest -> {:your_turn, lower_first(rest)}
        _ -> {nil, lower_first(line)}
      end

    # "Creatures you control also get +1/+0 ...": a second ability like the first.
    rest = String.replace(rest, ~r/^(\S.*? you control) also /, "\\1 ")

    # 107.3: "gets +X/+X, where X is the number of ...", counted all the time, is "gets
    # +1/+1 for each ..." (as is +X/+0 and +0/+X).
    rest = where_x_counted(rest)

    rest = String.replace(rest, ~r/^~ can't be blocked if /, "~ can't be blocked as long as ")

    # "This creature gets +1/+1 for each oil counter on it": on itself.
    rest = String.replace(rest, ~r/^(~ gets \S+ for each \S+ counter) on it\.$/, "\\1 on ~.")

    # "This creature and enchanted creature each get ...": an ability for each.
    case Regex.run(~r/^(~|enchanted creature) and (enchanted creature|~) each (get .+)$/, rest) do
      [_, a, b, get] when during == nil ->
        Enum.map([a, b], &static_sentence(upper_first(&1) <> " " <> get))

      _ ->
        # "~ and other Knights you control have flying": an ability for itself, and one for them.
        case Regex.run(~r/^~ and (.+? you control) (have|get) (.+)$/, rest) do
          [_, others, verb, what] ->
            prefix = if during, do: "During your turn, ", else: ""
            singular = if verb == "have", do: "has", else: "gets"

            [
              static_sentence("#{prefix}~ #{singular} #{what}"),
              static_sentence(
                prefix <> if(during, do: others, else: upper_first(others)) <> " #{verb} #{what}"
              )
            ]

          nil ->
            static_ability_of(line, during, rest)
        end
    end
  end

  # A quoted ability's end, which the "as long as" clause after it comes after.
  defp closing(""), do: ""
  defp closing(quote), do: "." <> quote

  defp static_ability_of(line, during, rest) do
    # "~ can't attack or block unless there are four or more card types among cards in your
    # graveyard": the restriction applies while the condition doesn't hold.
    case Regex.run(~r/^~ (can't (?:attack or block|attack|block)) unless (.+)\.$/, rest) do
      [_, restriction, condition] when during == nil ->
        %{
          power: 0,
          toughness: 0,
          keywords: restrictions(restriction),
          affects: :self,
          condition: {:not, condition(condition)}
        }

      _ ->
        static_ability(line, during, rest)
    end
  end

  defp static_ability(line, during, rest) do
    # A quoted ability's full stop ends the line too: 'have "...: Draw a card."'.
    rest = String.replace(rest, ~r/\."$/, "\".")

    match =
      Regex.run(
        ~r/^(?!.* until end of turn)(.+?) ((?:gets|get|has|have|can block|loses|lose|aren't put|isn't put|doesn't untap|don't untap|assigns|stations|attack each combat|attacks each combat) .+?|can't be attacked and has .+?|is an? .+? and (?:it )?loses all other card types(?: and abilities)?|is an? .+? in addition to its other (?:land |creature )?types|is an artifact creature|are (?:[A-Z].+?|land)s in addition to their other types|are (?:Plains|Islands|Swamps|Mountains|Forests)|is an? \d+\/\d+ [^"]+? creature(?: and has .+?)?|is an? [^"]+? with base power and toughness \d+\/\d+ and can't be blocked|isn't a creature|can't attack or block|can't attack|can't block|can't become untapped|can't be blocked by more than one creature|can't be blocked(?: except by three or more creatures)?|can attack as though (?:it|they) didn't have defender)(?: as long as (.+))?\.$/,
        rest
      )

    affects = match && static_subject(Enum.at(match, 1))

    case match do
      [_, _subject, what | condition] when affects != nil ->
        condition =
          case condition do
            [] -> during
            [text] when during == nil -> condition(text)
            [text] -> {:all_of, [during, condition(text)]}
          end

        what =
          what
          |> String.replace_prefix("have ", "has ")
          |> String.replace_prefix("get ", "gets ")
          |> String.replace_prefix("lose ", "loses ")
          |> String.replace_prefix("attack ", "attacks ")
          # 205.1b: a Vehicle that "is an artifact creature" is still a Vehicle.
          |> String.replace(
            ~r/^is an artifact creature$/,
            "is an artifact creature in addition to its other types"
          )
          # "Are Forest lands in addition to their other types": each is a Forest land.
          |> String.replace(
            ~r/^are (.+)s in addition to their other types$/,
            "is a \\1 in addition to its other types"
          )
          |> String.replace_prefix(
            "aren't put into their owners' graveyards",
            "isn't put into its owner's graveyard"
          )
          |> String.replace(" and have ", " and has ")
          |> String.replace_suffix(
            " as though they didn't have defender",
            " as though it didn't have defender"
          )
          |> String.replace_prefix(
            "don't untap during their controllers' untap steps",
            "doesn't untap during its controller's untap step"
          )

        static(what) |> Map.merge(%{affects: affects, condition: condition})

      _ ->
        if during, do: throw({:unsupported, line})
    end
  end

  # "Until end of turn, whenever a Kraken, Leviathan, or Serpent attacks, draw a card", "until
  # your next turn, whenever ...": the event "... this turn" ends at the first comma after which
  # it reads, and lasts that long (`trigger.until`).
  defp until_whenever("whenever you cast a spell until your next turn ends, " <> then),
    do: [[until: :next_turn_end], "you cast a spell this turn", then]

  defp until_whenever(text) do
    with [_, duration, rest] <-
           Regex.run(~r/^until (end of turn|your next turn), whenever (.+)$/, text) do
      parts = String.split(rest, ", ")
      until = if duration == "end of turn", do: [], else: [until: :your_next_turn]

      Enum.find_value(1..(length(parts) - 1)//1, fn i ->
        {event, then} = Enum.split(parts, i)
        event = Enum.join(event, ", ") <> " this turn"

        if Trigger.delayed(event) != :error,
          do: [until, event, Enum.join(then, ", ")]
      end)
    end
  end

  defp trailing_condition(text) do
    with [_, then, condition] <- Regex.run(~r/^([^,]+) if ([^,]+)$/, text),
         false <- String.ends_with?(then, " instead"),
         {:ok, condition} <- Conditions.read(condition) do
      {then, condition}
    else
      _ -> nil
    end
  end

  # What the words of a triggered ability's effect refer to, from its event (or the
  # events, where they agree): "that player" after "deals combat damage to a player" is
  # the player dealt damage, with two players the opponent; so after "an opponent draws a
  # card", and "whenever a creature an opponent controls dies, that player loses 2 life".
  # "It" is the object the event happened to: in "when this dies, return it to ..." the
  # card in the graveyard (400.7); "that much" is the damage dealt or the cards discarded.
  defp trigger_overrides(events) do
    others? = Enum.any?(events, &(tuple_size(&1) == 3 and elem(&1, 1) != :self))
    [first | rest] = Enum.map(events, &trigger_override_in(&1, others?))

    Enum.reduce(rest, first, fn o, acc ->
      for {k, v} <- acc, Map.get(o, k) == v, into: %{}, do: {k, v}
    end)
  end

  # With another object's event ("this or another Equipment enters", "this creature or equipped
  # creature deals combat damage"), "it" is the object it happened to, whichever that is.
  defp trigger_override_in({_, :self, _} = event, true) do
    case trigger_override(event) do
      %{it: :source_card} = override -> %{override | it: :subject_card}
      override -> Map.put_new(override, :it, :subject)
    end
  end

  defp trigger_override_in(event, _others?), do: trigger_override(event)

  # "That player": the player whose step it is, for a step of each player's or each
  # opponent's.
  defp trigger_override({:beginning, _step, opts}),
    do: if(opts[:turn] == :you, do: %{}, else: %{player: :event_player})

  # The player whose creatures weren't blocked is "that player".
  defp trigger_override({:unblocked, _subject, _opts}), do: %{player: :event_player}

  defp trigger_override({event, subject, opts}) do
    player =
      case {event, subject, opts} do
        {:to_graveyard, _, %{whose: :opponent}} ->
          %{player: :each_opponent}

        {:deals_damage, _, %{to: to}} when to != :creature ->
          %{player: :each_opponent}

        {_, :opponent, _} ->
          %{player: :each_opponent}

        # "Whenever a player plays a land, that player ...": whoever it is.
        {:play_land, {_, filters}, _} when is_list(filters) ->
          if {:controller, :you} in filters, do: %{}, else: %{player: :event_player}

        # The player an Aura is on.
        {_, _, %{by_enchanted: true}} ->
          %{player: :event_player}

        # "Whenever a player casts a spell, ... that player": whoever cast it.
        {:cast, :spell, _} ->
          %{player: :event_player}

        {:cast, {:spell, filters}, _} when is_list(filters) ->
          if List.keymember?(filters, :controller, 0) do
            if {:controller, :opponent} in filters, do: %{player: :each_opponent}, else: %{}
          else
            %{player: :event_player}
          end

        {_, {_, filters}, _} when is_list(filters) ->
          if {:controller, :opponent} in filters, do: %{player: :each_opponent}, else: %{}

        _ ->
          %{}
      end

    it =
      case {event, subject, opts} do
        {e, :self, _} when e in [:dies, :put_into_graveyard, :to_graveyard, :exiled] ->
          %{it: :source_card}

        {e, :self, _} when e in [:becomes_unattached, :becomes_attached, :crews] ->
          %{it: :subject}

        {:turns_face_up, _, _} ->
          %{it: :subject}

        {:manifests_dread, _, _} ->
          %{it: :subject_card}

        # "Deals combat damage to a creature, ... that creature".
        {:deals_damage, _, %{to: :creature}} ->
          %{it: :subject}

        {_, :self, _} ->
          %{}

        {:discard, _, opts} when not is_map_key(opts, :batch) ->
          %{it: :subject_card}

        {_, s, _} when s in [:you, :opponent, :player] ->
          %{}

        {_, {:spell, _}, _} ->
          %{it: :subject}

        {_, _, %{batch: true}} ->
          %{}

        {e, _, _} when e in [:dies, :put_into_graveyard] ->
          %{it: :subject_card}

        _ ->
          %{it: :subject}
      end

    # "Those creatures": the ones "one or more creatures" were; "those permanents", those the
    # spell targets.
    those =
      case {subject, opts} do
        {who, %{batch: true}} when who not in [:you, :opponent, :player] -> %{those: :subjects}
        {{:spell, _}, %{targets: {:any_of, _}}} -> %{those: :subjects}
        _ -> %{}
      end

    amount =
      case {event, opts} do
        {:dealt_damage, _} -> %{event_amount: true}
        # 601.2h: the mana spent to cast the spell.
        {:cast, _} -> %{event_amount: true}
        {:deals_damage, _} -> %{event_amount: true}
        {:discard, %{batch: true}} -> %{event_amount: true}
        # "Whenever one or more Birds you control attack, look at that many cards": how many did.
        {:attacks, %{batch: true}} -> %{event_amount: true}
        {:counters_put, %{batch: true}} -> %{event_amount: true}
        {life, _} when life in [:gain_life, :lose_life] -> %{event_amount: true}
        _ -> %{}
      end

    player |> Map.merge(it) |> Map.merge(amount) |> Map.merge(those)
  end

  defp trigger_override(_time), do: %{}

  # The one event of a keyword's triggered ability, as its reminder text says.
  defp on(text) do
    {:ok, [event]} = Trigger.read(text)
    event
  end

  # 603.1: the events a triggered ability triggers on (`Doppelgang.Oracle.Trigger`).
  # 603.8: "when ~ has no ice counters on it" triggers on the game being so, not on an event:
  # `{:state, condition}`.
  defp events("you play a land from exile or cast a spell from exile"),
    do: events("you play a card from exile")

  # (Both from there: "play a land or cast a spell from anywhere other than your hand".)
  defp events("you play a land or cast a spell from anywhere other than your hand"),
    do: [
      {:cast, {:spell, [controller: :you]}, %{not_from: :hand}},
      {:play_land, {:permanent, [types: [:land], controller: :you]}, %{not_from: :hand}}
    ]

  defp events("you play a card from exile"),
    do: [
      {:cast, {:spell, [cast_from: :exile, controller: :you]}, %{}},
      {:play_land, {:permanent, [types: [:land], controller: :you]}, %{entered_from: :exile}}
    ]

  # "You draw your first or second card each turn": either.
  defp events("you draw your first or second card each turn"),
    do:
      events("you draw your first card each turn") ++
        events("you draw your second card each turn")

  defp events(event) do
    with :error <- Trigger.read(event),
         {:ok, condition} <- Conditions.read(event) do
      if match?({:happened, _, _}, condition), do: throw({:unsupported, event})
      [{:state, condition}]
    else
      {:ok, events} -> events
      :error -> throw({:unsupported, event})
    end
  end

  # What a line about what spells cost says of a card with nothing else.
  defp spells_cost(line) do
    {said, [], %{}} = line(line, false, {%{}, [], %{}})
    said
  end

  # A cost said in a sentence: "pay 1 life and exile a blue card from your hand".
  defp said_cost(text) do
    text
    |> String.split(~r/ and (?=(?:pay|exile|sacrifice|discard|return|tap|remove) (?!it$))/)
    |> Enum.map_join(", ", &(&1 |> String.replace_prefix("pay {", "{") |> upper_first()))
    |> cost()
  end

  # (Each part begins with a capital or a symbol: a list within one, "artifacts, creatures, and
  # planeswalkers you control", isn't split.)
  defp cost(text),
    do:
      text
      |> String.split(~r/, (?=[^a-z])/)
      |> Enum.flat_map(&List.wrap(cost_part(text, &1)))
      |> tapped_besides()

  # A permanent tapped for its own {T} isn't one of those tapped for the same cost (601.2h):
  # with "{T}, Tap ten untapped Elves you control", ten others.
  defp tapped_besides(cost) do
    if :tap in cost,
      do:
        Enum.map(cost, fn
          {:tap_a, {kind, filters}} when is_list(filters) ->
            {:tap_a, {kind, Enum.uniq([:another | filters])}}

          {:tap_x, {kind, filters}} when is_list(filters) ->
            {:tap_x, {kind, Enum.uniq([:another | filters])}}

          {:tap_a, :creature} ->
            {:tap_a, {:creature, [:another]}}

          part ->
            part
        end),
      else: cost
  end

  defp cost_part(text, part) do
    cond do
      # "Exile a creature you control".
      match = Regex.run(~r/^Exile (an? \w+ you control)$/, part) ->
        [{:exile_a, requirement(Enum.at(match, 1), [:a])}]

      # "Tap ¤", "Sacrifice ¤": the cost is the permanent that granted the ability's.
      String.contains?(part, "¤") ->
        for cost <- List.wrap(cost_part(text, String.replace(part, "¤", "~"))),
            do: {:granter, cost}

      part == "{T}" ->
        :tap

      # Tapping it as a cost without {T}: a summoning-sick creature can, 302.6 asks only for {T}.
      part == "Tap ~" ->
        :tap_self

      part == "Sacrifice ~" ->
        :sacrifice

      part == "Exile ~" ->
        :exile_self

      # "Exile ~ and four other artifact creatures and/or Vehicles you control": the others
      # first, each a choice.
      match = Regex.run(~r/^Exile ~ and #{@number} (other .+ you control)$/, part) ->
        [_, n, what] = match
        List.duplicate({:exile_a, requirement(what, [nil])}, number(n)) ++ [:exile_self]

      part == "Put ~ from your graveyard on the bottom of your library" ->
        :bottom_from_graveyard

      part == "Exile ~ from your graveyard" ->
        :exile_from_graveyard

      part == "Discard ~" ->
        :discard

      part == "Discard your hand" ->
        :discard_hand

      # 701.4a: "behold a Jace": choose a Jace you control or reveal a Jace card from your hand.
      match = Regex.run(~r/^Behold an? (\w+)$/, part) ->
        subtype = known(@subtypes, String.downcase(Enum.at(match, 1)), "subtype")
        {:choose_a, {:behold, subtype}}

      # "Behold a Kithkin and exile it": the one beheld, which its permanent exiled (607.2a).
      match = Regex.run(~r/^Behold an? (\w+) and exile it$/, part) ->
        subtype = known(@subtypes, String.downcase(Enum.at(match, 1)), "subtype")
        {:choose_a, {:behold_exile, subtype}}

      # "Behold three Elementals": three of them.
      match = Regex.run(~r/^Behold #{@number} (\w+)$/, part) ->
        [_, n, types] = match

        subtype =
          case Object.read(types) do
            {:ok, %Object{nouns: [[{:subtype, subtype}]]}} -> subtype
            _ -> throw({:unsupported, part})
          end

        List.duplicate({:choose_a, {:behold, subtype}}, number(n))

      # "Remove a +1/+1 counter from a creature you control".
      match = Regex.run(~r/^Remove an? (\S+) counter from (an? .+ you control)$/, part) ->
        [_, kind, what] = match
        {:remove_counter_a, counter_kind(kind), requirement(what, [:a])}

      # 701.68a: "blight N", put N -1/-1 counters on a creature you control.
      match = Regex.run(~r/^Blight (\d+)$/, part) ->
        n = String.to_integer(Enum.at(match, 1))
        {:choose_a, {:put_counters, :m1m1, n, {:creature, [{:controller, :you}]}}}

      part == "Unattach ~" ->
        :unattach

      # "Tap an untapped white creature you control", "Tap another creature you control".
      match = Regex.run(~r/^Tap (an untapped .+|another .+)$/, part) ->
        what = String.replace(Enum.at(match, 1), "an untapped ", "an ")
        {:tap_a, sacrifice_requirement(what)}

      part == "Mill a card" ->
        :mill

      part == "Put a -0/-1 counter on ~" ->
        {:put_counter, :m0m1}

      part == "Put a -1/-1 counter on ~" ->
        {:put_counters, :m1m1, 1}

      # 701.43a: exert, "it won't untap during your next untap step".
      part == "Exert ~" ->
        :exert

      # 107.3: "Sacrifice an artifact with mana value X": X is chosen first, as it's activated.
      match = Regex.run(~r/^Sacrifice (an? .+|another .+)$/, part) ->
        {:sacrifice_a, sacrifice_requirement(Enum.at(match, 1))}

      part == "Return ~ to its owner's hand" ->
        :return_self

      # Returning a permanent you control to its owner's hand as a cost, or "two Islands you
      # control to their owner's hand".
      match = Regex.run(~r/^Return (an? .+|another .+) to its owner's hand$/, part) ->
        {:return_a, sacrifice_requirement(Enum.at(match, 1))}

      match = Regex.run(~r/^Return #{@number} (.+) to their owner's hand$/, part) ->
        [_, n, what] = match
        List.duplicate({:return_a, requirement(what, [nil])}, number(n))

      # Removing counters from the permanent itself (122.8 aside, a cost like any other).
      match = Regex.run(~r/^Remove #{@number} (?:(\S+) )?counters? from ~$/, part) ->
        [_, n | kind] = match
        kind = if kind in [[], [""]], do: :any, else: counter_kind(hd(kind))
        {:remove_counters, kind, number(n)}

      # "Remove two +1/+1 counters from among artifacts you control": one cost part for each
      # counter, each from any of them.
      match =
          Regex.run(~r/^Remove #{@number} (?:(\S+) )?counters? from among (.+)$/, part) ->
        [_, n, kind, what] = match
        kind = if kind == "", do: :any, else: counter_kind(kind)
        requirement = requirement(what, [nil])
        List.duplicate({:remove_counter_a, kind, requirement}, number(n))

      # "Sacrifice two Mountains", "Sacrifice three other creatures": one cost part for each.
      # (A plural that isn't the singular with an "s": "two Eldrazi".)
      match =
          Regex.run(~r/^Sacrifice #{@number} (other )?(\w+|\w+ \w+)s$/, part) ||
            Regex.run(~r/^Sacrifice #{@number} (other )?([A-Z]\w+)$/, part) ->
        [_, n, other, what] = match
        a = if other == "", do: "a ", else: "another "
        requirement = sacrifice_requirement(a <> what)

        if n == "X",
          do: {:sacrifice_x, requirement},
          else: List.duplicate({:sacrifice_a, requirement}, number(n))

      # "Tap three other untapped creatures you control".
      match = Regex.run(~r/^Tap #{@number} other untapped (.+ you control)$/, part) ->
        [_, n, what] = match
        {:creature, filters} = requirement(what, [nil])
        List.duplicate({:tap_a, {:creature, Enum.uniq([:another | filters])}}, number(n))

      # 107.3: "Sacrifice one or more artifacts" (X at least 1).
      match = Regex.run(~r/^Sacrifice one or more (.+)$/, part) ->
        {:sacrifice_many, requirement(Enum.at(match, 1), [nil])}

      match = Regex.run(~r/^Exile X (\w+) cards from your graveyard$/, part) ->
        {:exile_x, {:other_card, [known(@types, Enum.at(match, 1), "card type")]}}

      # 107.3b: "Tap X untapped artifacts you control".
      match = Regex.run(~r/^Tap X untapped (.+)$/, part) ->
        {:tap_x, requirement(Enum.at(match, 1), [nil])}

      # "Tap three untapped white creatures you control", "Tap ten untapped Elves you
      # control" (not a {T} cost: 302.6 doesn't apply).
      (match = Regex.run(~r/^Tap #{@number} untapped (.+)$/, part)) &&
          match?({:ok, _}, Object.read(Enum.at(match, 2))) ->
        [_, n, what] = match

        {:ok, requirement} =
          with {:ok, object} <- Object.read(what), do: Object.requirement(object)

        List.duplicate({:tap_a, requirement}, number(n))

      # 201.2: the name of a legendary permanent they control.
      part ==
          "Discard a legendary card with the same name as a legendary permanent you control" ->
        {:discard_a, {:namesake_of, :legendary}}

      # 702.77a: "Discard another card named ~", "Discard a legendary card".
      match = Regex.run(~r/^Discard an? (legendary) card$|^Discard another card (named) ~$/, part) ->
        if List.last(match) == "named",
          do: {:discard_a, {:named, :self}},
          else: {:discard_a, {:supertype, :legendary}}

      part == "Exile ~ from your hand" ->
        :exile_from_hand

      # "Discard X cards".
      part == "Discard X cards" ->
        {:discard_x}

      # "Discard a card", "Discard a land card".
      match = Regex.run(~r/^Discard an? (?:(creature|land|nonland) )?card$/, part) ->
        case match do
          [_] -> {:discard_a, :any}
          [_, "nonland"] -> {:discard_a, :nonland}
          [_, type] -> {:discard_a, known(@types, type, "card type")}
        end

      # "Exile three creature cards from your graveyard".
      match =
          Regex.run(~r/^Exile #{@number} (\w+) cards from your graveyard$/, part) &&
            not String.contains?(part, " other cards") &&
            Regex.run(~r/^Exile #{@number} (\w+) cards from your graveyard$/, part) ->
        [_, n, type] = match
        List.duplicate({:exile_a, {:other_card, [known(@types, type, "card type")]}}, number(n))

      # "Exile a card from your graveyard", "Exile an instant or sorcery card from your graveyard".
      match = Regex.run(~r/^Exile an? (?:(\w+)(?: or (\w+))? )?card from your graveyard$/, part) ->
        case Enum.reject(tl(match), &(&1 == "")) do
          [] -> {:exile_a, :other_card}
          types -> {:exile_a, {:other_card, Enum.map(types, &known(@types, &1, "card type"))}}
        end

      # Escape: "Exile three other cards from your graveyard"; "Exile two cards from your
      # graveyard" (never the card itself, which isn't there).
      match = Regex.run(~r/^Exile #{@number} (?:other )?cards from your graveyard$/, part) ->
        List.duplicate({:exile_a, :other_card}, number(Enum.at(match, 1)))

      # "Exile ~ and two other cards named ~ from your graveyard".
      match =
          Regex.run(~r/^Exile ~ and #{@number} other cards named ~ from your graveyard$/, part) ->
        [
          :exile_from_graveyard
          | List.duplicate({:exile_a, {:other_card, :namesake}}, number(Enum.at(match, 1)))
        ]

      # "Exile another creature card from your graveyard".
      match = Regex.run(~r/^Exile another (\w+) card from your graveyard$/, part) ->
        {:exile_a, {:other_card, [known(@types, Enum.at(match, 1), "card type")]}}

      # 701.59a: exiling cards with that total mana value from one's graveyard.
      match = Regex.run(~r/^Collect evidence (\d+)$/, part) ->
        {:evidence, String.to_integer(Enum.at(match, 1))}

      # 702.138a: "Exile any number of other cards from your graveyard with four or more card
      # types among them".
      match =
          Regex.run(
            ~r/^Exile any number of other cards from your graveyard with #{@number} or more card types among them$/,
            part
          ) ->
        {:exile_card_types, number(Enum.at(match, 1))}

      # Pitch evoke: "Exile a white card from your hand" (not the card being cast).
      match = Regex.run(~r/^Exile an? (\w+) card from your hand$/, part) ->
        {:exile_a, {:hand, colour(Enum.at(match, 1))}}

      # "Exile two red cards from your hand".
      match = Regex.run(~r/^Exile #{@number} (\w+) cards from your hand$/, part) ->
        [_, n, colour] = match
        List.duplicate({:exile_a, {:hand, colour(colour)}}, number(n))

      # "Put a stun counter on ~".
      match = Regex.run(~r/^Put an? (\S+) counter on ~$/, part) ->
        {:put_counters, counter_kind(Enum.at(match, 1)), 1}

      # 701.57a.
      part == "Forage with Food" ->
        [{:forages}, {:sacrifice_a, requirement("a Food you control", [:a])}]

      part == "Forage with cards" ->
        [{:forages} | List.duplicate({:exile_a, :other_card}, 3)]

      # 107.14, 122.1f: "Pay {E}{E}", "Pay six {E}", "Pay X {E}".
      match = Regex.run(~r/^Pay ((?:\{E\})+)$/, part) ->
        {:energy, div(String.length(Enum.at(match, 1)), 3)}

      match = Regex.run(~r/^Pay #{@number} \{E\}$/, part) ->
        {:energy, with({:amount, :x} <- number(Enum.at(match, 1)), do: :x)}

      match = Regex.run(~r/^Pay (\d+) life$/, part) ->
        {:life, String.to_integer(Enum.at(match, 1))}

      # 107.3: X chosen as it's cast.
      part == "Pay X life" ->
        {:life_x}

      part =~ ~r/^(\{[^}T]+\})+$/ ->
        {:mana, mana_cost(part)}

      true ->
        throw({:unsupported, text})
    end
  end

  # 605.1a: an activated ability that could add mana and doesn't target is a mana ability,
  # whatever else it does ("Add {C}. You gain 1 life."), unless it moves cards to or from a
  # library ("{T}, Mill a card: Add {C}."): that one uses the stack.
  defp activated(cost, "Add " <> mana = text) do
    if :mill in cost, do: activated_effect(cost, text), else: mana_activated(cost, mana)
  end

  # 106.1b, 605.1a: "For each color among permanents you control, add one mana of that
  # color" is a mana ability adding a mana of each colour among those objects.
  defp activated(cost, "For each color among " <> rest = text) do
    with [_, objects] <- Regex.run(~r/^(.+), add one mana of that color\.$/, rest),
         {:ok, object} <- Object.read(objects),
         {:ok, requirement} <- Object.requirement(object) do
      {abilities, tokens} = mana_activated(cost, "{W}{U}{B}{R}{G}.")

      {for(a <- abilities, do: Map.put(a, :per, {:colours_among, requirement})), tokens}
    else
      _ -> throw({:unsupported, text})
    end
  end

  # 106.1, 605.1a: "Choose a color. Add an amount of mana of that color equal to the number
  # of creatures you control of the chosen type." is a mana ability for each colour, adding
  # that amount of it.
  defp activated(
         cost,
         "Choose a color. Add an amount of mana of that color equal to " <> rest = text
       ) do
    with {:ok, {kind, _} = count} when kind in [:count, :creature_types_among] <-
           Quantity.read(String.trim_trailing(rest, ".")) do
      {abilities, tokens} = mana_activated(cost, "one mana of any color.")
      {for(a <- abilities, do: Map.put(a, :per, count)), tokens}
    else
      _ -> throw({:unsupported, text})
    end
  end

  # "Choose a color of a permanent you control. Add one mana of that color."
  defp activated(cost, "Choose a color of a permanent you control. Add one mana of that color."),
    do: mana_activated(cost, "one mana of any color among permanents you control.")

  defp activated(cost, text), do: activated_effect(cost, text)

  defp mana_activated(cost, mana) do
    # The costs `Doppelgang.Mana` can pay.
    known? = fn
      c when c in [:tap, :sacrifice, :exile_self, :exert, :discard_hand, {:forages}] ->
        true

      {kind, _}
      when kind in [:mana, :put_counter, :life, :energy, :sacrifice_a, :tap_a, :exile_a] ->
        true

      {:remove_counters, kind, _} when kind != :any ->
        true

      _ ->
        false
    end

    if not Enum.all?(cost, known?), do: throw({:unsupported, "mana ability cost"})

    # {0} is no cost to pay (118.5).
    cost = Enum.reject(cost, &(&1 == {:mana, [0]}))
    {mana, limits} = activation_limits(mana)

    {mana, also} =
      case String.split(mana, ". ", parts: 2) do
        [mana, also] -> {mana <> ".", mana_also(also)}
        [mana] -> {mana, %{}}
      end

    abilities =
      for ability <- mana_abilities(cost, mana),
          do: ability |> Map.merge(also) |> Map.merge(limits)

    if is_map_key(limits, :sorcery) or is_map_key(limits, :step),
      do: throw({:unsupported, "mana ability timing"})

    {abilities, %{}}
  end

  # 602.5d: "Activate only as a sorcery": only when its controller could cast a sorcery;
  # 602.5b: "Activate only once each turn". "Activate only during the end of combat step":
  # only during that step.
  defp activated_effect(cost, text) do
    # 601.2f: "This ability costs {1} less to activate for each legendary creature you control."
    {text, reductions} =
      case Regex.run(
             ~r/^(.+?)\s*This ability costs \{(\d+)\} less to activate ([^.]+)\.((?: Activate only [^.]+\.)?)$/i,
             text
           )
           |> then(fn
             [all, text, n, each, limits] -> [all, text <> limits, n, each]
             nil -> nil
           end) do
        [_, text, n, each] ->
          {text, [{String.to_integer(n), reduction(each)}]}

        nil ->
          case Regex.run(
                 ~r/^(.+?)\s*This ability costs \{X\} less to activate, where X is ([^.]+)\.((?: Activate only [^.]+\.)?)$/,
                 text
               ) do
            [_, text, amount, limits] -> {text <> limits, [{1, cost_amount(amount)}]}
            nil -> {text, []}
          end
      end

    {text, limits} = activation_limits(text)

    # 707.10: "This ability can't be copied"; 107.3: "X can't be 0" (X at least 1).
    {text, restrictions} =
      case Regex.run(
             ~r/^(.+?)\s*(This ability can't be copied and X can't be 0|This ability can't be copied|X can't be 0)\.$/,
             text
           ) do
        [_, text, restriction] -> {text, String.split(restriction, " and ")}
        nil -> {text, []}
      end

    # 107.3: "Spend only black mana on X."
    {text, x_colour} =
      case Regex.run(~r/^(.+?)\s*Spend only (\w+) mana on X\.$/, text) do
        [_, text, colour] -> {text, colour(colour)}
        nil -> {text, nil}
      end

    # 702.51a: "For each mana in this ability's activation cost, you may tap an untapped
    # creature you control rather than pay that mana": convoke for the ability's cost.
    {text, convoke?} =
      case Regex.run(
             ~r/^(.+?)\s*For each mana in this ability's activation cost, you may tap an untapped creature you control rather than pay that mana\.$/,
             text
           ) do
        [_, text] -> {text, true}
        nil -> {text, false}
      end

    ctx = effect(text)
    only_x_targets(ctx)

    # What's sacrificed "this way" was sacrificed to pay for it; a card exiled to pay for it is
    # copied as the card it was.
    ctx =
      cond do
        Enum.any?(cost, &match?({:sacrifice_a, _}, &1)) ->
          %{ctx | effects: as_paid(ctx.effects)}

        :exile_from_graveyard in cost ->
          %{
            ctx
            | effects:
                Enum.map(ctx.effects, fn
                  {:create_copies, n, :source, except, to} ->
                    {:create_copies, n, :this_card, except, to}

                  effect ->
                    effect
                end)
          }

        true ->
          ctx
      end

    ability = %{kind: :activated, cost: cost, targets: ctx.targets, effects: ctx.effects}
    ability = if convoke?, do: Map.put(ability, :convoke, [:convoke]), else: ability

    ability =
      if reductions != [], do: Map.put(ability, :cost_reductions, reductions), else: ability

    ability = if x_colour, do: Map.put(ability, :x_colour, x_colour), else: ability

    ability =
      if Enum.any?(cost, &match?({:sacrifice_many, _}, &1)),
        do: Map.put(ability, :x_min, 1),
        else: ability

    # 605.3a is about mana abilities; any other can be activated only as an instant anyway.
    ability = Map.merge(ability, Map.delete(limits, :instant))

    ability =
      Enum.reduce(restrictions, ability, fn
        "This ability can't be copied", ability -> Map.put(ability, :uncopyable, true)
        "X can't be 0", ability -> Map.put(ability, :x_min, 1)
      end)

    {[ability], ctx.tokens}
  end

  defp as_paid(effects) do
    for effect <- effects do
      case effect do
        {:if, {:happened_this_way, [{:sacrifice, what, _}], 1}, then, otherwise} ->
          {:if, {:sacrificed_as_cost, what}, then, otherwise}

        effect ->
          effect
      end
    end
  end

  # 602.5b, 602.5d: when an ability can be activated, "Activate only ...": "as a sorcery",
  # "as an instant" (a mana ability, so not while casting a spell), "once each turn", "once"
  # (for the object, as with exhaust, 702.177a), "during [your turn | your upkeep | the end of
  # combat step]", "if [condition]", or two of them ("... and only once each turn"): the text
  # without it and what the ability gets.
  defp activation_limits(text) do
    case Regex.run(~r/^(.+?)\s*Activate only ([^.]+)\.$/, text) do
      [_, text, limits] ->
        limits =
          for limit <- String.split(limits, " and only "), reduce: %{} do
            limits ->
              Map.merge(limits, activation_limit(limit, text), fn
                :condition, a, b -> {:all_of, [a, b]}
                _, limit, limit -> limit
              end)
          end

        {text, limits}

      nil ->
        {text, %{}}
    end
  end

  defp activation_limit("as a sorcery", _text), do: %{sorcery: true}
  defp activation_limit("as an instant", _text), do: %{instant: true}
  defp activation_limit("once each turn", _text), do: %{once_each_turn: true}
  defp activation_limit("once", text), do: %{exhaust: text}
  defp activation_limit("during your turn", _text), do: %{condition: :your_turn}

  defp activation_limit("during your upkeep", _text),
    do: %{step: :upkeep, condition: :your_turn}

  defp activation_limit("during the end of combat step", _text), do: %{step: :end_of_combat}
  # 506.1: during the combat phase, whichever of its steps it is.
  defp activation_limit("during combat", _text), do: %{step: :combat}
  defp activation_limit("if " <> condition, _text), do: %{condition: condition(condition)}
  defp activation_limit(other, _text), do: throw({:unsupported, "Activate only " <> other})

  # 106.1, 605.1a: what a mana ability adds. A choice of colours ("{R} or {G}", "one mana
  # of any color") is an ability for each, as with a dual land's two land types (305.6).
  defp mana_abilities(cost, "one mana of any color."),
    do: for(colour <- ~w(W U B R G)a, do: mana_ability(cost, colour))

  # "Add one mana of the chosen color": an ability for each, usable only for the colour
  # chosen as it entered (`Object.colour`).
  defp mana_abilities(cost, "one mana of the chosen color."),
    do: for(colour <- ~w(W U B R G)a, do: Map.put(mana_ability(cost, colour), :chosen, colour))

  # "Two mana of the chosen color".
  defp mana_abilities(cost, "two mana of the chosen color."),
    do:
      for(
        colour <- ~w(W U B R G)a,
        do: %{kind: :mana, cost: cost, add: %{colour => 2}, chosen: colour}
      )

  # "One mana of any color among legendary permanents you control": an ability for each, while
  # one of them is that colour.
  defp mana_abilities(cost, "one mana of any color among " <> objects) do
    with {:ok, %Object{determiner: nil} = object} <-
           Object.read(String.trim_trailing(objects, ".")),
         {:ok, {kind, filters}} when is_list(filters) <- Object.requirement(object) do
      for colour <- ~w(W U B R G)a do
        condition = {:control, {kind, [{:colours, [colour]} | filters]}}
        Map.put(mana_ability(cost, colour), :condition, condition)
      end
    else
      _ -> throw({:unsupported, "Add one mana of any color among " <> objects})
    end
  end

  # 106.7: "one mana of any type that a land you control could produce".
  defp mana_abilities(cost, "one mana of any type that a land you control could produce."),
    do:
      for(
        colour <- ~w(W U B R G C)a,
        do: Map.put(mana_ability(cost, colour), :condition, {:lands_could_produce, colour})
      )

  # "Add one mana of any of the exiled card's colors": an ability for each, usable for the
  # colours of the card linked to it in exile (607.2a, `Doppelgang.Mana`).
  defp mana_abilities(cost, "one mana of any of the exiled card's colors."),
    do:
      for(
        colour <- ~w(W U B R G)a,
        do: Map.put(mana_ability(cost, colour), :exiled_colour, colour)
      )

  # "Add X mana in any combination of {U} and/or {R}, where X is ~'s power."
  defp mana_abilities(cost, "X mana in any combination of " <> rest = text) do
    with [_, colours, amount] <- Regex.run(~r/^(.+), where X is (.+)\.$/, rest),
         {:ok, key} <- combination(colours),
         {:ok, per} when per == :source_power <- Quantity.read(amount) do
      [%{kind: :mana, cost: cost, add: %{key => 1}, per: per}]
    else
      _ -> throw({:unsupported, "Add " <> text})
    end
  end

  # "Add X {G} or X {W}, where X is the number of other creatures you control."
  defp mana_abilities(cost, "X {" <> _ = text) do
    with [_, a, b, counted] <-
           Regex.run(
             ~r/^X \{([WUBRG])\} or X \{([WUBRG])\}, where X is the number of (.+)\.$/,
             text
           ),
         {:ok, {:count, requirement}} <- Quantity.each(counted) do
      for symbol <- [a, b],
          do: Map.put(mana_ability(cost, @mana[symbol]), :per, {:count, requirement})
    else
      _ -> throw({:unsupported, "Add " <> text})
    end
  end

  # "Add X mana of any one color, where X is ~'s power", "... the greatest power among creatures
  # you control", "... the greatest number of creatures you control that have a creature type in
  # common".
  defp mana_abilities(cost, "X mana of any one color, where X is " <> amount) do
    per =
      case Quantity.read(String.trim_trailing(amount, ".")) do
        {:ok, :source_power} ->
          :source_power

        {:ok, {kind, _} = per}
        when kind in [:greatest_power, :most_sharing_type, :source_counters] ->
          per

        _ ->
          throw({:unsupported, "X mana of any one color, where X is " <> amount})
      end

    for(colour <- ~w(W U B R G)a, do: Map.put(mana_ability(cost, colour), :per, per))
  end

  # "Add {G} for each Elf on the battlefield", "Add {U} for each artifact you control": times
  # the permanents of that subtype, or that meet a requirement (`Doppelgang.Mana`).
  defp mana_abilities(cost, text) do
    case Regex.run(~r/^(\{[WUBRGC]\}) (for each .+)\.$/, text) do
      [_, symbol, per_each] ->
        [colour] = mana_cost(symbol)

        case Quantity.each(per_each) do
          {:ok, {:count, {:permanent, [{:subtype, _} = subtype]}}} ->
            [Map.put(mana_ability(cost, colour), :per, subtype)]

          {:ok, {kind, _} = count} when kind in [:count, :source_counters] ->
            [Map.put(mana_ability(cost, colour), :per, count)]

          _ ->
            throw({:unsupported, per_each})
        end

      nil ->
        plain_mana_abilities(cost, text)
    end
  end

  # "Three mana of any one color": how many, or nil.
  defp any_one_colour(text) do
    with [_, n] <- Regex.run(~r/^#{@number} mana of any one color\.$/, text),
         n when is_integer(n) <- number(n),
         do: n,
         else: (_ -> nil)
  end

  # What a mana ability does besides adding mana.
  defp mana_also("You gain " <> life = text) do
    case Regex.run(~r/^(\d+) life\.$/, life) do
      [_, n] -> %{gain_life: String.to_integer(n)}
      nil -> throw({:unsupported, text})
    end
  end

  # "Each opponent gains 1 life."
  defp mana_also("Each opponent gains " <> life = text) do
    case Regex.run(~r/^(\d+) life\.$/, life) do
      [_, n] -> %{opponents_gain_life: String.to_integer(n)}
      nil -> throw({:unsupported, text})
    end
  end

  # 603.7c, 605.1a: "When you next cast an instant or sorcery spell this turn, copy that spell.
  # You may choose new targets for the copy.": a delayed triggered ability the mana ability
  # makes as it resolves (`delayed:`, the trigger).
  defp mana_also("When you next cast " <> _ = text) do
    case effect(text) do
      %{targets: [], effects: [{:delayed, trigger, :you}]} -> %{delayed: trigger}
      _ -> throw({:unsupported, text})
    end
  end

  # 603.12: "When you do, ~ deals 1 damage to each opponent.": a reflexive triggered ability.
  defp mana_also("When you do, " <> then) do
    {trigger, _} = reflexive(then, %{})
    %{reflexive: trigger}
  end

  # "~ deals 2 damage to you."
  defp mana_also("~ deals " <> _ = text) do
    case Regex.run(~r/^~ deals #{@number} damage to you\.$/, text) do
      [_, n] -> %{damage_self: number(n)}
      nil -> throw({:unsupported, text})
    end
  end

  # 106.6: "Spend this mana only to cast an Angel spell", "... to cast a creature spell of the
  # chosen type or activate an ability of a creature source of the chosen type": what the
  # mana may be spent on, `{:spell, filters}` or `{:ability_of, filters}`.
  # "... to activate an ability or cast an artifact spell": either, whatever the ability's source.
  defp mana_also("Spend this mana only to " <> what = text) do
    # "Cast Elf spells and activate abilities of Elf sources."
    what =
      Regex.replace(
        ~r/^cast (\w+) spells (?:and|or) activate abilities of (\w+) sources\.$/,
        what,
        "cast a \\1 spell or activate an ability of a \\2 source."
      )

    what =
      what
      |> String.trim_trailing(".")
      |> String.replace(" or to activate ", " or activate ")
      |> String.replace(" or creature spells with {X}", " or cast creature spells with {X}")

    # "..., and that spell can't be countered."
    {what, rider} =
      case String.split(what, ", and that spell can't be countered") do
        [what, ""] -> {what, %{rider: %{then: {[], :cant_be_countered}}}}
        [what] -> {what, %{}}
      end

    # "Cast Room spells and unlock doors."
    what =
      String.replace(
        what,
        ~r/^cast (\w+) spells and unlock doors$/,
        "cast a \\1 spell or unlock doors"
      )

    # "Cast a Dragon spell or an Omen spell": either.
    what =
      Regex.replace(~r/^cast (an? \w+ spell) or (an? \w+ spell)$/, what, "cast \\1 or cast \\2")

    restrictions =
      for use <- Regex.split(~r/(?:,? or|,) (?=(?:to )?(?:cast|activate|unlock|turn) )/, what) do
        case String.replace_prefix(use, "to ", "") do
          # 709.5e, 708.8: special actions.
          unlock when unlock in ["unlock a door", "unlock doors"] ->
            {:action, :unlock_door}

          turn when turn in ["turn a permanent face up", "turn permanents face up"] ->
            {:action, :face_up}

          "activate abilities" ->
            {:ability_of, []}

          "cast a spell from anywhere other than your hand" ->
            {:spell, [:not_from_hand]}

          "cast spells from exile" ->
            {:spell, [{:cast_from, :exile}]}

          "cast " <> spell ->
            {:spell, spend_filters(spell, :spell, text)}

          "activate an ability of " <> source ->
            {:ability_of, spend_filters(source, :source, text)}

          "activate abilities of " <> sources ->
            {:ability_of, spend_filters(String.trim_trailing(sources, "s"), :source, text)}

          "activate an ability" ->
            {:ability_of, []}

          # 702.6a.
          equip when equip in ["activate an equip ability", "activate equip abilities"] ->
            {:ability_of, [:equip]}

          _ ->
            throw({:unsupported, text})
        end
      end

    Map.put(rider, :spend_only, restrictions)
  end

  # "This mana can't be spent to cast spells from your hand."
  defp mana_also("This mana can't be spent to cast spells from your hand."),
    do: %{rider: %{not_on: {:spell, [:from_hand]}}}

  # "This mana can't be spent to cast nonartifact spells."
  defp mana_also("This mana can't be spent to cast " <> what = text) do
    with {:ok, %Object{} = object} <- Object.read(String.trim_trailing(what, ".")),
         {:ok, {:spell, filters}} <- Object.requirement(object) do
      %{rider: %{not_on: {:spell, filters}}}
    else
      _ -> throw({:unsupported, text})
    end
  end

  # "If any of that mana is spent on a creature spell, it gains haste until end of turn."
  defp mana_also("If any of that mana is spent on " <> what = text) do
    with [_, spell, keyword] <-
           Regex.run(~r/^(an? .*spell), it gains (\w+) until end of turn\.$/, what),
         keyword when keyword != nil <- @keyword_atoms[keyword] do
      %{rider: %{then: {spend_filters(spell, :spell, text), keyword}}}
    else
      _ -> throw({:unsupported, text})
    end
  end

  defp mana_also("If there are no depletion counters on ~, sacrifice it."),
    do: %{sacrifice_without: :depletion}

  # 105.3: "~ becomes that color until end of turn."
  defp mana_also("~ becomes that color until end of turn."), do: %{takes_colour: true}

  # "Put a nest counter on ~."
  defp mana_also("Put a " <> counter = text) do
    case Regex.run(~r/^(\S+) counter on ~\.$/, counter) do
      [_, kind] -> %{put_counter: counter_kind(kind)}
      nil -> throw({:unsupported, text})
    end
  end

  defp mana_also(text), do: throw({:unsupported, text})

  # The filters of what mana is spent on: "an Angel spell", "a creature spell of the chosen
  # type", "a creature source of the chosen type" (`:chosen_type`, what the mana's source
  # chose).
  defp spend_filters(text, noun, line) do
    with {:ok, %Object{qualifiers: qualifiers} = object} <- Object.read(text),
         true <-
           qualifiers in [[], [:chosen_type]] or
             (noun == :spell and match?([{:cast_from, _}], qualifiers)) or
             (noun == :spell and match?([{:min_mana_value, _}], qualifiers)) or
             (noun == :spell and qualifiers == [:x_in_cost]),
         {:ok, filters} <- spend_filters_of(%{object | qualifiers: []}, noun) do
      filters ++ qualifiers
    else
      _ -> throw({:unsupported, line})
    end
  end

  defp spend_filters_of(object, :spell) do
    case Object.requirement(object) do
      {:ok, :spell} -> {:ok, []}
      {:ok, {:spell, filters}} when is_list(filters) -> {:ok, filters}
      _ -> :error
    end
  end

  # An ability's source: "a creature source".
  defp spend_filters_of(%Object{nouns: [[{:type, type}, {:noun, :source}]]}, :source),
    do: {:ok, [{:types, [type]}]}

  # "A source of the chosen type".
  defp spend_filters_of(%Object{nouns: [[{:noun, :source}]]}, :source), do: {:ok, []}

  # "Elf sources".
  defp spend_filters_of(%Object{nouns: [[{:subtype, subtype}, {:noun, :source}]]}, :source),
    do: {:ok, [{:subtypes, [subtype]}]}

  # "Abilities of artifacts", "of colorless Eldrazi": of permanents (or cards) that are.
  defp spend_filters_of(%Object{nouns: [[{kind, _}]]} = object, :source)
       when kind in [:type, :subtype] do
    case Object.requirement(object) do
      {:ok, {:permanent, filters}} when is_list(filters) -> {:ok, filters}
      {:ok, {:creature, filters}} -> {:ok, [{:types, [:creature]} | filters]}
      {:ok, :creature} -> {:ok, [{:types, [:creature]}]}
      _ -> :error
    end
  end

  defp spend_filters_of(_object, _noun), do: :error

  defp plain_mana_abilities(cost, text) do
    cond do
      mana = combined_mana(String.trim_trailing(text, ".")) ->
        [%{kind: :mana, cost: cost, add: mana}]

      # "Three mana of any one color": an ability for each colour, adding that many.
      n = any_one_colour(text) ->
        for colour <- ~w(W U B R G)a, do: %{kind: :mana, cost: cost, add: %{colour => n}}

      # "{R} or {G}", "{G}, {W}, or {U}".
      text =~ ~r/^\{[WUBRGC]\}(?:(?:,|,? or) \{[WUBRGC]\})+\.$/ ->
        for symbol <- mana_cost(text), do: mana_ability(cost, symbol)

      text =~ ~r/^(?:\{[WUBRGC]\})+\.$/ ->
        [%{kind: :mana, cost: cost, add: Enum.frequencies(mana_cost(text))}]

      true ->
        throw({:unsupported, "Add " <> text})
    end
  end

  # "Three mana in any combination of {R} and/or {G}": mana whose colours are chosen as it's
  # spent (`Doppelgang.Mana`), or nil.
  defp combined_mana(text) do
    with [_, n, colours] <- Regex.run(~r/^#{@number} mana in any combination of (.+)$/, text),
         n when is_integer(n) <- number(n),
         {:ok, key} <- combination(colours) do
      %{key => n}
    else
      _ -> nil
    end
  end

  # "Colors", "{R} and/or {G}", "{U}, {B}, and/or {R}".
  defp combination("colors"), do: {:ok, :any}

  defp combination(text) do
    if text =~ ~r/^\{[WUBRG]\}(?:, \{[WUBRG]\})*,? and\/or \{[WUBRG]\}$/,
      do: {:ok, {:either, mana_cost(text)}},
      else: :error
  end

  ## Effects

  # What reading an effect keeps track of: the targets so far, the effects so far, the
  # tokens they create, the subject of the sentence ("target player draws two cards and
  # loses 2 life"), the player and object last mentioned ("that player", "it"), and whether
  # an amount of energy has just been paid ("deals that much damage").
  defp effect(text, targets \\ [], overrides \\ %{}) do
    text = text |> for_each_opponent() |> spelled_out()

    # Quoted abilities (a token's "Sacrifice this token: Add {C}.") are set aside, so their
    # full stops don't end sentences, and read when a token gets them.
    quotes = for [_, quote] <- Regex.scan(~r/"([^"]*)"/, text), do: quote

    # A quote's closing full stop ends the sentence around it too, when another follows
    # ("... token with "This token can't block." If the creature ...").
    {text, _} =
      Enum.reduce(quotes, {text, 0}, fn q, {t, i} ->
        ends = if String.ends_with?(q, "."), do: "(?= [A-Z])", else: "(?!)"
        quoted = Regex.escape(~s("#{q}"))
        t = Regex.replace(~r/#{quoted}#{ends}/, t, "«#{i}».", global: false)
        {String.replace(t, ~s("#{q}"), "«#{i}»", global: false), i + 1}
      end)

    ctx = %{
      targets: targets,
      effects: [],
      tokens: %{},
      subject: :you,
      actor: :you,
      player: nil,
      it: nil,
      paid: false,
      quotes: quotes,
      token: nil,
      token_kind: :create_tokens,
      event_amount: false,
      chose: false,
      those: nil
    }

    ctx = Map.merge(ctx, overrides)
    ctx = Map.put(ctx, :event_it, if(ctx.it == :subject, do: :subject))

    # "Where X is the number of Islands target opponent controls": with two players, the one there
    # is, still a target.
    {text, ctx} =
      if text =~ ~r/where X is the number of \w+ target opponent controls/,
        do:
          {String.replace(text, "target opponent controls", "an opponent controls"),
           %{ctx | targets: ctx.targets ++ [:opponent]}},
        else: {text, ctx}

    # "..., where X is the number of Goblins on the battlefield": every X in the text is
    # that amount, worked out as it resolves.
    {sentences, where} =
      text
      |> String.trim_trailing(".")
      |> String.split(~r/\.\s+/)
      # "Draw a card, then you may put ...": an optional action after the first, its own
      # sentence (608.2c: done in order either way). "Then you may pay any amount of {E}" is
      # read with what it pays for.
      |> Enum.flat_map(
        &(String.split(&1, ", then you may ", parts: 2)
          |> then(fn
            [a, "pay any amount" <> _ = b] -> [a <> ", then you may " <> b]
            [a, b] -> [a, "you may " <> b]
            one -> one
          end))
      )
      # "You draw that many cards, create that many tapped Treasure tokens, then lose that much
      # life": a list of instructions, done in the order written (608.2c).
      |> Enum.map(
        &String.replace(
          &1,
          ~r/^((?:If (?:you|they) do, )?(?:you )?(?:draw|create|gain|lose) [^,]+), ((?:draw|create|gain|lose) [^,]+), then /i,
          "\\1 and \\2, then "
        )
      )
      # "... searches their library for a basic land card. Those players put those cards onto
      # the battlefield tapped, then shuffle": one instruction to search.
      |> then(fn sentences ->
        Enum.reduce(sentences, [], fn
          "Those players put those cards " <> put, [search | done] ->
            [search <> ", put it " <> put | done]

          # "Search your library for a Vehicle card, reveal it, and put it into your hand. [If
          # ..., put that card onto the battlefield instead.] Then shuffle.": the search's own
          # shuffle, said after what's done with the card.
          "Then shuffle", [search | done] = all ->
            searched? =
              &(&1 =~ ~r/^Search your library for .+, and put (?:it|them) into your hand$/)

            case all do
              [instead, search | done] when is_binary(instead) and is_binary(search) ->
                cond do
                  searched?.(instead) ->
                    [instead <> ", then shuffle", search | done]

                  searched?.(search) and instead =~ ~r/^If .+, put that card .+ instead$/ ->
                    [instead, search <> ", then shuffle" | done]

                  true ->
                    ["Then shuffle" | all]
                end

              _ ->
                if is_binary(search) and searched?.(search),
                  do: [search <> ", then shuffle" | done],
                  else: ["Then shuffle" | all]
            end

          sentence, done ->
            [sentence | done]
        end)
        |> Enum.reverse()
      end)
      # "That player reveals their hand and you choose a nonland card from it".
      |> Enum.flat_map(&String.split(&1, ~r/(?<=reveals their hand) and (?=you choose )/))
      |> Enum.map(&lower_first/1)
      |> Enum.map_reduce(nil, fn sentence, where ->
        case Regex.run(~r/^(.+), where X is (.+)$/, sentence) do
          [_, sentence, "the result"] -> {sentence, where}
          # (Mana for the spell the effect is about: read with the clause, `amount_said/2`.)
          [_, "at the beginning of " <> _, "that spell's mana value"] -> {sentence, where}
          [_, sentence, amount] -> where_x(sentence, amount)
          nil -> {sentence, where}
        end
      end)

    ctx = sentences(sentences, ctx)

    # "Return target ... card with mana value X or less, where X is ~'s power".
    ctx =
      if where != nil and
           inspect([ctx.targets, ctx.effects]) =~ ~r/(?:mana_value|toughness): :x\b/ do
        unless elem(where, 0) in [:source_power, {:mana_spent, :self}] or
                 match?({:count, _}, elem(where, 0)),
               do: throw({:unsupported, "X is " <> elem(where, 1)})

        # A reflexive ability's targets are among the effects.
        %{
          ctx
          | targets: x_filters(ctx.targets, elem(where, 0)),
            effects: x_filters(ctx.effects, elem(where, 0))
        }
      else
        ctx
      end

    ctx =
      case where do
        nil ->
          ctx

        {where, text} ->
          # "... put into target player's graveyard from their library this turn": a target.
          {where, ctx} =
            case where do
              {:from_library_this_turn, :target_player} ->
                {{:from_library_this_turn, length(ctx.targets)},
                 %{ctx | targets: ctx.targets ++ [:player]}}

              _ ->
                {where, ctx}
            end

          # "Target creature gets +X/+0, where X is its power": the creature last mentioned.
          where =
            cond do
              text == "its power" and is_integer(ctx.it) ->
                {:power, ctx.it}

              # (Not the one sacrificed: that's said of something destroyed.)
              text == "that creature's power" and is_integer(ctx.it) and
                  match?({:destroy, i} when i == ctx.it, hd(ctx.effects)) ->
                {:power, ctx.it}

              # "Put X counters on it, where X is its power": the creature that triggered it.
              text == "its power" and
                  (ctx.it == :subject or
                     Enum.any?(ctx.effects, &match?({:put_counters, _, _, :subject}, &1))) ->
                {:power, :subject}

              text == "the mana value of that card" and ctx.it == :returned ->
                :returned_mana_value

              where == :that_mana_value ->
                throw({:unsupported, "X is " <> text})

              # 202.3: the spell targeted (as it last was, once countered: `{:now, _}` works
              # it out for a delayed ability as it's made), or the one that triggered the ability.
              where == :that_spell_mana_value and is_integer(ctx.it) and
                  (Map.get(overrides, :it) != :subject or
                     match?({:spell, _}, Enum.at(ctx.targets, ctx.it)) or
                     Enum.at(ctx.targets, ctx.it) == :spell) ->
                {:now, {:mana_value, ctx.it}}

              # (A creature targeted since isn't that spell.)
              where == :that_spell_mana_value and
                  (ctx.it in [nil, :subject] or Map.get(overrides, :it) == :subject) ->
                {:mana_value, :subject}

              where == :that_spell_mana_value ->
                throw({:unsupported, "X is " <> text})

              true ->
                where
            end

          # "Each of up to X targets, where X is ...": how many is worked out as they're chosen.
          targets =
            Enum.map(ctx.targets, fn
              {:x_times, requirement} -> {:x_times, requirement, {:amount, where}}
              {:divided, requirement} -> {:divided, requirement, {:amount, where}}
              requirement -> requirement
            end)

          %{
            ctx
            | targets: targets,
              effects: replace_x(ctx.effects, where),
              tokens: replace_x(ctx.tokens, where)
          }
      end

    # "That creature's power", of the creature that triggered the ability, unless one was
    # sacrificed on the way.
    ctx =
      if Map.get(overrides, :it) in [:subject, :subject_card] and
           not (inspect(ctx.effects) =~ ~r/:sacrifice(?!d_power)/),
         do: %{ctx | effects: replace_term(ctx.effects, :sacrificed_power, {:power, :subject})},
         else: ctx

    # "Whenever you cast a spell, you lose life equal to its mana value.": the spell's.
    ctx =
      if Map.get(overrides, :it) == :subject,
        do: %{
          ctx
          | effects: replace_term(ctx.effects, :source_mana_value, {:mana_value, :subject})
        },
        else: ctx

    # What's said of "the sacrificed creature" is filled in as it's sacrificed.
    outside =
      for effect <- ctx.effects,
          not match?({:may, _, [{:sacrifice_one, _}], _, _}, effect),
          not match?({:must, [{:sacrifice_one, _}], _}, effect),
          do: effect

    if not Map.get(overrides, :sacrificed, false) and
         inspect(outside) =~ ~r/:sacrificed_(power|was)/,
       do: throw({:unsupported, "that creature's power"}),
       else: ctx
  end

  defp replace_term(term, term, with_this), do: with_this
  defp replace_term(l, a, b) when is_list(l), do: Enum.map(l, &replace_term(&1, a, b))

  defp replace_term(t, a, b) when is_tuple(t),
    do: t |> Tuple.to_list() |> replace_term(a, b) |> List.to_tuple()

  defp replace_term(m, a, b) when is_map(m) and not is_struct(m),
    do: Map.new(m, fn {k, v} -> {k, replace_term(v, a, b)} end)

  defp replace_term(term, _a, _b), do: term

  # A keyword that's a triggered ability (702.91a: battle cry), gained: the ability it stands for.
  @spelled_out %{
    "gains battle cry until end of turn" =>
      ~s(gains "Whenever ~ attacks, each other attacking creature gets +1/+0 until end of turn." until end of turn)
  }

  # 201.5: a named token's own name in the abilities it's given ("create Redwing, a legendary ...
  # token with "Whenever Redwing attacks, surveil 1."").
  defp own_name_in_token(text) do
    case Regex.run(~r/\b[Cc]reates? ([A-Z][\w' ]*?), a legendary /, text) do
      [_, name] ->
        Regex.replace(~r/"[^"]*"/, text, &Regex.replace(~r/\b#{Regex.escape(name)}\b/, &1, "~"))

      nil ->
        text
    end
  end

  # Other words for what the grammar reads already.
  @rephrased [
    {~r/\bmay have (it|that creature|~) connive\b/, "may \\1 connives"},
    {~r/\b[Uu]ntil end of turn, (~|target [^,.]+?) becomes ([^.]+?) and gains ([a-z, ]+?)\./,
     "\\1 becomes \\2 until end of turn. It gains \\3 until end of turn."},
    {~r/\b[Uu]ntil end of turn, ~'s base power and toughness become (\d+\/\d+) and (?:it gains|they gain) ([a-z, ]+?)\./,
     "~ has base power and toughness \\1 until end of turn. ~ gains \\2 until end of turn."},
    {~r/, untap ~ and there is an additional combat phase after this phase\b/,
     ", untap ~, then there is an additional combat phase after this phase"},
    {~r/\b([Tt]arget player) investigates\b/, "\\1 creates a Clue token"},
    {~r/\b([Tt]arget player) gains (\d+) life, then searches their library for a basic land card, puts it onto the battlefield tapped, then shuffles\b/,
     "\\1 gains \\2 life. That player searches their library for a basic land card, puts it onto the battlefield tapped"},
    {~r/ from among those cards into your hand/, " from among them into your hand"},
    {~r/\bReturn the chosen card\b/, "Return it"},
    {~r/\b([Yy])ou draw a card, lose (\d+) life, and /, "\\1ou draw a card and lose \\2 life. "},
    {~r/\b(return target creature card from your graveyard to the battlefield) tapped and attacking with a finality counter on it/,
     "\\1 with a finality counter on it tapped and attacking"},
    {~r/\bwith ([a-z][a-z, ]+), and "/, "with \\1 and \""},
    {~r/" and equip ((?:\{[^}]+\})+)/, "\" and \"Equip \\1\""},
    {~r/\b([Pp])ut (an? \S+ counter) on ([^.~]+?) and (an? \S+ counter) on ~/,
     "\\1ut \\2 on \\3. Put \\4 on ~"},
    {~r/\b[Tt]he next instant or sorcery spell you cast this turn has storm\./,
     "When you next cast an instant or sorcery spell this turn, copy it for each other spell cast before it this turn. You may choose new targets for the copies."},
    {~r/\b([Tt]arget artifact you control becomes a copy of) a second (target artifact you control)/,
     "\\1 another \\2"},
    {~r/\bThe owner of (target permanent) shuffles it into their library, then reveals the top card of their library\. If it's a permanent card, they put it onto the battlefield\./,
     "Shuffle \\1 into its owner's library. Its owner reveals the top card of their library and puts it onto the battlefield if it's a permanent card."},
    {~r/\bCounter that spell unless its controller pays/,
     "Counter it unless its controller pays"},
    {~r/\bChoose (a creature you control)\. It gains ([a-z ]+) until end of turn/,
     "A creature you control gains \\2 until end of turn"},
    {~r/\b([Tt]arget [^.]+? gains? [^.]+? until end of turn) and can't be blocked this turn\./,
     "\\1. That creature can't be blocked this turn."},
    {~r/\bIf you do, copy that spell(?:\.| and) (?i:you) may choose new targets for the copy\b/,
     "If you do, copy that spell with new targets"},
    {~r/\b(target creature you control gets [^.]+? until end of turn) if (you've cast another instant or sorcery spell this turn)\. Then it/i,
     "If \\2, \\1. Then that creature"},
    {~r/\bIf ([^,.]+), (you may instead reveal two |instead put two of them )/,
     "instead-if \\1, \\2"},
    {~r/\b([Mm]ill a card\. You may play) that card this turn/, "\\1 the milled card this turn"},
    {~r/~ also deals /, "~ deals "},
    {~r/\b[Tt]hat creature's controller loses /, "Its controller loses "},
    {~r/\b([Pp])ut one of (?:them|those cards) into your hand and the other on the bottom of your library/,
     "\\1ut one of them into your hand and the rest on the bottom of your library in any order"},
    {~r/\b([Tt]arget player draws X cards), (~ deals X damage to any target), and (you gain X life)\b/,
     "\\1. \\2. \\3"},
    {~r/\bdiscard your hand, then draw cards equal to the number of cards discarded this way/i,
     "Discard your whole hand. Draw that many cards"},
    {~r/\bcreatures you control get \+1\/\+0 until end of turn for each color of mana spent to cast that spell/,
     "creatures you control get +X/+0 until end of turn, where X is the number of colors of mana spent to cast it"},
    {~r/\bThen you may attach an Equipment you control to ~/,
     "Then you may attach an Equipment you control to what entered"},
    {~r/You may reveal up to two creature and\/or land cards from among them, then put the rest on the bottom of your library in a random order\. Put all land cards revealed this way onto the battlefield tapped and put all creature cards revealed this way into your hand/,
     "You may put up to two creature and/or land cards from among them where they go. Put the rest on the bottom of your library in a random order"},
    {~r/\bUntil end of turn, (target creature) becomes (an? [^.]+? with base power and toughness) each equal to X plus 1\./,
     "\\1 becomes \\2 «X+1» until end of turn."},
    {~r/\ball blocking creatures and all blocked creatures\b/,
     "all blocking-or-blocked creatures"},
    {~r/\b([Ss])acrifice ~, search your library/, "\\1acrifice ~. Search your library"},
    {~r/, then look at the top /, ". Look at the top "},
    {~r/\bThat creature is an? ([A-Z]\w+) in addition to its other types/,
     "It's a \\1 in addition to its other types"},
    {~r/\bChoose (target creature card in your graveyard[^.]*)\. If (~ was cast using teamwork), instead choose (target creature card in your graveyard)\. Return it to the battlefield\./,
     "Return \\1 to the battlefield. If \\2, instead return \\3 to the battlefield."},
    {~r/\b[Cc]opy (target [^.]+ spell), then return it to its owner's hand\. (You may choose new targets for the copy\.)/,
     "Copy \\1. \\2 Return that spell to its owner's hand."}
  ]

  defp spelled_out(text),
    do:
      text
      # A token "with "Equipped creature gets +1/+1" and equip {2}": two abilities it has.
      |> String.replace(~r/( with "[^"]+") and equip ((?:\{[^}]+\})+)/, "\\1 and \"Equip \\2\"")
      |> String.replace("that creature or planeswalker", "that permanent")
      |> blight()
      |> said_otherwise()
      |> String.replace(
        "If it has six or more quest counters on it, sacrifice it. If you do, search your hand",
        "If ~ has six or more quest counters on it, sacrifice ~. If you do, search your hand"
      )
      |> String.replace("If you controlled that creature,", "If you controlled that permanent,")
      |> String.replace(
        ~r/ token with defender named ([A-Z][^.]+)\./,
        " token named \\1 with defender."
      )
      |> String.replace(
        "return them to the battlefield. They're an artifact.",
        "return it to the battlefield. It's an artifact."
      )
      |> String.replace(
        ~r/Spend this mana only to cast (\w+) spells and activate abilities of (\w+) sources\./,
        "Spend this mana only to cast a \\1 spell or activate an ability of a \\2 source."
      )
      # "Exile up to two ... permanents you control. Return those cards ...": them, later.
      |> String.replace(
        "Return those cards to the battlefield under their owner's control at the beginning of the next end step.",
        "Return them to the battlefield under their owner's control at the beginning of the next end step."
      )
      |> String.replace(
        "An opponent chooses one of the piles.",
        "An opponent chooses one of those piles."
      )
      # Recruit, a keyword action.
      |> String.replace(
        ~r/\b(?:you )?recruit\./i,
        "you draw a card, then discard a card. If you discarded a nonland card this way, create a 1/1 white Human Soldier creature token."
      )
      |> String.replace("Exile one face down and", "Exile one of them face down and")
      |> String.replace(
        "Put the rest on the bottom in a random order.",
        "Put the rest on the bottom of your library in a random order."
      )
      |> String.replace(~r/\bfor every (?=\w+ creature types)/, "for each every ")
      # "Sacrifice any number of lands you control, then search ...": two instructions.
      |> String.replace(
        ~r/^Sacrifice any number of (\w+) you control, then search /,
        "Sacrifice any number of \\1. Search "
      )
      # "Gain control of target permanent an opponent controls. That opponent draws ...": with two
      # players, the one there is.
      |> then(
        &if(&1 =~ ~r/^[^.]+ target [^.]+ an opponent controls\. That opponent /,
          do: String.replace(&1, ". That opponent ", ". Each opponent "),
          else: &1
        )
      )
      # "It gets +1/+1 and becomes a Doctor" until end of turn: two sentences of it.
      |> String.replace(
        ~r/Until end of turn, it gets (\S+) and becomes an? (\w+)\./,
        "It gets \\1 until end of turn. It becomes only a \\2 until end of turn."
      )
      |> String.replace(
        ~r/ deals twice X damage to ([^.]+)\./,
        " deals X damage to \\1, where X is twice X."
      )
      |> String.replace(
        ~r/ deals (\d+) damage to that creature instead if /,
        " deals \\1 damage instead if "
      )
      |> own_name_in_token()
      |> then(
        &Enum.reduce(@rephrased, &1, fn {said, plain}, t -> Regex.replace(said, t, plain) end)
      )
      # (Of the one it's dealt to: 0 damage kills nothing.)
      |> String.replace("If a permanent dealt damage this way would", "If that permanent would")
      |> String.replace(
        "copy that spell. You may choose new targets",
        "copy it. You may choose new targets"
      )
      # "For each creature target player controls, ...": the player is chosen first.
      |> String.replace(
        ~r/^For each (\w+) target (player|opponent) controls, create/,
        "Choose target \\2. For each \\1 that player controls, create"
      )
      # "Until end of turn, creatures you control get +1/+1 for each Forest you control and gain
      # trample": +X/+X, X being the number of them.
      |> String.replace(
        ~r/\buntil end of turn, ([^.]+?) get \+1\/\+1 for each (\w+) you control and gain ([^.]+)\./i,
        "\\1 get +X/+X and gain \\3 until end of turn, where X is the number of \\2s you control."
      )
      |> spell_out()

  # Other words for what the grammar reads already (of Duskmourn, Bloomburrow and Modern Horizons 3).
  @plainly [
    {~r/\bdefending player loses (\d+ life)\b/, "each opponent loses \\1"},
    {~r/\b([Yy]ou draw a card), gain (\d+ life), and put /, "\\1. You gain \\2. Put "},
    {~r/^draw an additional card for each opponent who has (\w+) or fewer cards in hand\./,
     "If an opponent has \\1 or fewer cards in hand, draw a card."},
    {~r/\bUntil the end of your next turn, (whenever you cast a spell), /,
     "\\1 until your next turn ends, "},
    {~r/~ from your graveyard to the battlefield tapped and attacking/,
     "~ from your graveyard to the attack"},
    {~r/\b([Yy]ou may exile it)\. If you do, return it to the battlefield under its owner's control\./,
     "\\1, then return it to the battlefield under its owner's control."},
    {~r/," where X is /, "\", where X is "},
    {~r/\bchoose (an? [^.]+? you control)\. Create a token that's a copy of it\b/i,
     "Copy \\1 as a token"},
    {~r/\bchoose (artifact) or (enchantment)\. Destroy all permanents of the chosen type\b/i,
     "Destroy all \\1s or all \\2s"},
    {~r/^(Exile target [^.]+? you control, then return it to the battlefield under its owner's control)\. If that creature is (an? [^.]+?), draw a card\./,
     "\\1. If what left was \\2, draw a card."},
    {~r/\bmay have (it|~) get (\S+ until end of turn)/, "may \\1 gets \\2"},
    {~r/\b(you may )have (target opponent draw) a card\b/, "\\1\\2s a card"},
    {~r/^Choose (target creature you control) and (target creature (?:an opponent controls|you don't control))\. (.*)$/s,
     "«pair \\1 / \\2» \\3"},
    {~r/\b[Ll]ook at target player's hand\. You may choose (an? [a-z]+ card) from it\. That player discards that card\./,
     "Target player reveals their hand. You may choose \\1 from it. That player discards that card."},
    {~r/\bput each card exiled with (?:it|~) into its owner's hand/i,
     "return each card exiled with ~ to its owner's hand"},
    {~r/\bUntil end of turn, (target creature) gets (\S+), gains ([a-z ]+), and becomes (an? [^.]+? in addition to its other types)\./,
     "\\1 gets \\2 and gains \\3 until end of turn. It becomes \\4 until end of turn."},
    {~r/\b([Pp]ut \w+ \S+ counters? on ~) and it becomes /, "\\1. ~ becomes "},
    {~r/\bThat land (becomes an? \d+\/\d+ )/, "It \\1"},
    {~r/^they lose (half their life)/, "that player loses \\1"},
    {~r/\bput a card you put into your graveyard this way into your hand\b/,
     "return that card to your hand"},
    {~r/\b(target creature) defending player controls (gets \S+) and (loses [a-z]+) until your next turn/,
     "\\1 an opponent controls \\2 until your next turn. It \\3 until your next turn"},
    {~r/^put them onto the battlefield tapped\b/, "return them to the battlefield tapped"},
    {~r/~ deals damage to that player equal to the result\b/,
     "~ deals X damage to that player, where X is the result"},
    {~r/\breturn that card under your control\b/,
     "return that card to the battlefield under your control"},
    {~r/^they may pay (\d+ life)\. If they don't, /, "any opponent may pay \\1. If you don't, "},
    {~r/~ gets \+1\/\+1 until end of turn for each creature tapped this way/,
     "~ gets +X/+X until end of turn"},
    {~r/\b(sacrifices an? \w+) of their choice (other than \w+ creature)\b/, "\\1 \\2"},
    {~r/\bput each creature card exiled with ~ onto the battlefield under your control with (an? \S+ counter) on it\. Each of them is (an? \d+\/\d+ \w+ in addition to its other types)\./i,
     "Return the creature cards exiled with ~ under your control with \\1, each \\2."},
    {~r/\bcast spells from your graveyard this turn, and if a card would be put into your graveyard from anywhere this turn, exile it instead\b/,
     "cast spells from your graveyard this turn and they're exiled"},
    {~r/^create ([A-Z]\w+, the \w+), (a legendary [^,]+? token), then put that many (\S+ counters) on it\./,
     "create \\1, \\2, then put X \\3 on it, where X is the number of lands you control."},
    {~r/\. Then attach ~ to another one of your opponents chosen at random\./, "."},
    {~r/\b[Ii]f you put no cards into your hand this way, /,
     "If you don't put a card into your hand this way, "},
    {~r/\b(each opponent sacrifices [^.,]+? of their choice), then sacrifices ([^.]+)\./,
     "\\1. Each opponent sacrifices \\2."},
    {~r/\bEach opponent may (sacrifice an? [^.]+?) or (discard a card)\. Then ~ deals damage equal to its power to each opponent who didn't sacrifice a permanent or discard a card this way\./i,
     "Each opponent \\1 or \\2, or takes damage equal to ~'s power."},
    {~r/\b([Uu]ntil end of turn, whenever [^.]+, exile the top card of your library)\. You may play it until the end of your next turn\./,
     "\\1; you may play it until the end of your next turn."}
  ]

  # Other words for what the grammar reads already.
  @said_otherwise [
    {~r/\bVehicle artifact token with crew (\d+)\./, ~s(Vehicle artifact token with "Crew \\1.")},
    {~r/\b[Ii]f you do, return the chosen card to the battlefield\b/,
     "If you do, return it to the battlefield"},
    {~r/\b([Yy]ou may pay \{\d+\})\. If you do, copy it\./,
     "\\1. If you do, copy that artifact spell."},
    {~r/\b[Pp]ut any number of permanent cards from your hand onto the battlefield\b/,
     "Put as many permanent cards as you like from your hand onto the battlefield"},
    {~r/\b(create (?:X|\w+) [^.]+? tokens?)(, where X is [^.]+)?\. The tokens have ("[^"]+")/i,
     "\\1 with \\3\\2"},
    {~r/\bnumber of permanents you control that are creatures and\/or Vehicles\b/,
     "number of creatures and/or Vehicles you control"},
    {~r/\bUntil end of turn, that permanent becomes saddled if it's a Mount and becomes an artifact creature if it's a Vehicle\./,
     "If it's a Mount, it becomes saddled until end of turn. If it's a Vehicle, it becomes an artifact creature until end of turn."},
    {~r/\bUntil end of turn, it becomes an artifact creature and gains ([a-z]+)\./,
     "It becomes an artifact creature until end of turn. It gains \\1 until end of turn."},
    {~r/\bUntil end of turn, ~ becomes an artifact creature and gains ([a-z]+)\. Put (an? \S+ counter) on it\./,
     "~ becomes an artifact creature until end of turn. ~ gains \\1 until end of turn. Put \\2 on ~."},
    {~r/\b[Cc]hoose target opponent\. (.+)\bthe chosen player loses X life and you gain X life/,
     "\\1target opponent loses X life and you gain X life"},
    {~r/\bfor each player, destroy up to one target creature that player controls\. If a creature you controlled was destroyed this way, /i,
     "Destroy up to one target creature you control. Destroy up to one target creature an opponent controls. If one of yours was destroyed this way, "},
    {~r/\bdraw a card for each (\S+) counter on it\b/i,
     "draw cards equal to the number of \\1 counters on ~"},
    {~r/\bthat (?:Mount or Vehicle|Vehicle or Mount) (gains|gets)\b/, "that permanent \\1"},
    {~r/\b[Ll]ook at target player's hand\. You may choose a card from it\. If you do, that player discards that card, then draws a card\./,
     "Target player reveals their hand. You may choose a card from it. If you do, that player discards that card, then draws a card."},
    {~r/\b(return target creature or Vehicle an opponent controls to its owner's hand)\. If that opponent's speed is greater than each other player's speed, reduce that opponent's speed by (\d+)\. This effect can't reduce their speed below 1\./,
     "\\1. The faster opponent loses \\2 speed."},
    {~r/\b[Rr]eturn all Mount and Vehicle cards from your graveyard to the battlefield\. Sacrifice them at the beginning of the next end step\./,
     "Return all Mount and Vehicle cards from your graveyard to the battlefield. They're sacrificed at the end."},
    {~r/\bVehicles you control become artifact creatures until end of turn\./,
     "Each Vehicle you control becomes an artifact creature until end of turn."},
    {~r/\b[Cc]hoose a color\. Target player adds three mana of the chosen color for each artifact sacrificed this way\./,
     "Target player adds three times X mana of one color."},
    {~r/\b(search your library for an artifact card with mana value) equal to (\d+) plus the sacrificed artifact's mana value, put that card onto the battlefield, then shuffle\./i,
     "Search for an artifact worth \\2 more than the sacrificed one."},
    {~r/\b[Yy]ou may have the base power and toughness of each other creature you control become equal to ~'s power until end of turn\./,
     "you may give each other creature you control ~'s power as its base power and toughness."},
    {~r/\ban artifact card with mana value (\d+) or (\d+), reveal it\b/,
     "an artifact card with mana value \\1 or an artifact card with mana value \\2, reveal it"},
    {~r/\byou may search your library for an artifact card and reveal it\. Put it onto the battlefield if its mana value is (\d+) or less\. Otherwise, put it into your hand\. If you search your library this way, shuffle\./i,
     "You may search for an artifact, for play if it's worth \\1 or less."},
    {~r/\b[Ii]f you put an artifact onto the battlefield this way, put (\w+ \S+ counters) on it\./,
     "If what entered is an artifact, put \\1 on it."},
    {~r/\b[Tt]hat creature can't attack or block for as long as you control ~\./,
     "It can't attack or block while ~ is yours."},
    {~r/\bat the beginning of each combat this turn, untap all creatures that attacked this turn\./i,
     "Untap all attackers at each combat this turn."},
    {~r/\b[Ww]hen you next activate an exhaust ability that isn't a mana ability this turn, copy it\. You may choose new targets for the copy\./,
     "The next exhaust ability this turn is copied."},
    {~r/\breturn up to one target creature card, up to one target Mount card, up to one target Vehicle card, and up to one target creature card with no abilities from your graveyard to your hand\./i,
     "Return up to one target creature card from your graveyard to your hand. Return up to one target Mount card from your graveyard to your hand. Return up to one target Vehicle card from your graveyard to your hand. Return up to one target creature card with no abilities from your graveyard to your hand."},
    {~r/\b[Aa]fter this main phase, there are two additional combat phases\./,
     "Two combat phases follow this main phase."},
    # (What the tokens a delayed ability makes come to is part of it.)
    {~r/^(Whenever [^.]+? this turn, create [^.]+? tokens? [^.]+)\. Sacrifice (?:them|it) at the beginning of the next end step\./,
     "\\1; sacrifice it at the beginning of the next end step."},
    # Two or three instructions with their own subjects, or targets, in one sentence.
    {~r/\b([Yy]ou choose an? [a-z, ]*card from it) and exile that card\b/,
     "\\1. Exile that card"},
    {~r/\b([Yy]ou gain \d+ life) and (surveil \d+)\b/, "\\1. \\2"},
    {~r/\b([Yy]ou lose \d+ life) and (~ endures \S+)/, "\\1. \\2"},
    {~r/\b([Tt]arget player gains \d+ life), (~ deals \d+ damage to any target), then (you draw \w+ cards)\b/,
     "\\1. \\2. \\3"},
    {~r/\b([Tt]arget opponent) exiles (an? \w+) they control and their graveyard\b/,
     "\\1 exiles \\2 they control. Exile that player's graveyard"},
    {~r/\b[Cc]opy the next spell you cast this turn when you cast it\. You may choose new targets for the copy\./,
     "When you next cast a spell this turn, copy it. You may choose new targets for the copy."},
    {~r/\bCopy it, then you may cast the copy without paying its mana cost\./,
     "Cast a copy of the exiled card for free."},
    {~r/^(.*\b(?:creature|artifact) tokens?\b.*)\b[Ss]acrifice them at the beginning of the next end step\./s,
     "\\1Sacrifice it at the beginning of the next end step."},
    {~r/\b([Uu]ntil end of turn), ~ becomes an? ([A-Z]\w+) in addition to (?:his|her|its|their|~'s) other types and gains ([a-z ]+)\./,
     "~ becomes only also a \\2 until end of turn. ~ gains \\3 until end of turn."},
    {~r/\bcast it without paying its mana cost if that spell's mana value is (\d+) or less\. If you don't, put that card into your hand\./,
     "cast that card without paying its mana cost if the spell's mana value is at most \\1. Otherwise, put it into your hand."},
    {~r/\b(cast any number of spells) with mana value (X|\d+) or less from among them without paying their mana costs\b/,
     "\\1 from among those cards with mana value less than or equal to \\2 without paying their mana costs"},
    {~r/\b(there is an additional combat phase) after this phase followed by an additional main phase\b/,
     "after this main phase, \\1 followed by an additional main phase"},
    {~r/\b([Ss]earch your library for an? \w+ card, an? \w+ card, and an? \w+ card)\. Put those cards into your graveyard, then shuffle\./,
     "\\1, put them into your graveyard, then shuffle."},
    {~r/\b[Dd]raw a card if ([^.]+)\. If you don't draw a card this way, /,
     "If \\1, draw a card. Otherwise, "},
    {~r/\ba card named ([A-Z][\w' ]+) or ([A-Z][\w' ]+), reveal it\b/,
     "a card named \\1 or a card named \\2, reveal it"},
    {~r/^(Return target .+ card from your graveyard to your hand\. .+ deals damage equal to )that card's power\b/,
     "\\1the returned card's power"},
    {~r/\bIts controller searches their library for (an? [^,.]+), puts it onto the battlefield tapped with a stun counter on it, then shuffles\./,
     "Its controller must search their library for \\1 to enter tapped and stunned."},
    {~r/\bPut one into your hand and the other into your graveyard\b/,
     "Put one of them into your hand and the other into your graveyard"},
    {~r/\bPut one of those cards into your hand\. If ~ was kicked, put two of those cards into your hand instead\. Put the rest (on the bottom of your library in a random order)\./,
     "Put one of them into your hand and the rest \\1. If ~ was kicked, instead put two of them into your hand and the rest \\1."},
    {~r/\b[Ii]t deals (\d+) damage instead if /, "~ deals \\1 damage instead if "},
    {~r/^(target creature) deals damage to itself equal to its power\b/i,
     "\\1 deals damage equal to its power to itself"},
    {~r/^(.*\btokens? that(?:'s| are).*)\b[Ss]acrifice them at the beginning of the next end step\./s,
     "\\1Sacrifice it at the beginning of the next end step."},
    {~r/\bgain control of all creatures until end of turn\. Untap them\. They gain haste until end of turn\./i,
     "take all creatures for the turn."},
    {~r/\bUntil end of turn, (target creature you control) gets (\S+) and (target creature an opponent controls) gets (\S+), where /i,
     "\\1 gets \\2 until end of turn and \\3 gets \\4 until end of turn, where "},
    {~r/\bdefending player loses half their life\b/, "each opponent loses half their life"},
    {~r/\bthat creature's controller gains control of ~/, "that player gains control of ~"},
    {~r/\bCopy it\. You may cast the copy without paying its mana cost\./,
     "Cast a copy of the exiled card for free."},
    {~r/\b[Ff]or as long as that card remains exiled, you may play it if /,
     "For as long as they remain exiled, you may play them if "},
    {~r/\beach opponent chooses (an? \w+) they control and exiles it\b/,
     "each opponent exiles \\1 they control"},
    {~r/\b(becomes an? [^".]*? with base power and toughness \d+\/\d+) and gains ([a-z ]+) until end of turn\./,
     "\\1 until end of turn. It gains \\2 until end of turn."},
    {~r/\b([Ii]t's an? [A-Z]\w+ in addition to its other types) and has no abilities\./,
     "\\1. It loses all abilities."},
    {~r/\b[Tt]hat permanent gains ([a-z]+), ("[^"]+?),?" and ("[^"]+")/,
     "It gains \\1. It gains \\2.\" It gains \\3"},
    {~r/\bdefending player mills\b/i, "each opponent mills"},
    {~r/\bdraw another card\b/, "draw a card"},
    {~r/\bfrom defending player's graveyard\b/, "from an opponent's graveyard"},
    {"acrifice a token or a land", "acrifice a token or land"},
    # (610.3: "Return it", of a card exiled.)
    {~r/\b[Ii]t deals (\d+) damage to that creature instead if /,
     "~ deals \\1 damage instead if "},
    {~r/\bchoose up to one other target creature\. Until end of turn, that creature has /,
     "until end of turn, up to one other target creature has "},
    {~r/ with mana value X or less from your hand onto the battlefield( tapped and attacking)?, where X is ([^.]+)\./,
     " with mana value less than or equal to \\2 from your hand onto the battlefield\\1."},
    {"that player loses 3 life, searches their library for a card, puts it into their hand, then shuffles.",
     "that player loses 3 life. That player searches their library for a card, puts it into their hand, then shuffles."},
    {"gains persist until end of turn",
     ~s(gains "When ~ dies, if it had no -1/-1 counters on it, return it to the battlefield under its owner's control with a -1/-1 counter on it." until end of turn)},
    {"draw a card, then choose a color. ~ becomes the chosen color.",
     "draw a card. ~ becomes the color of your choice."},
    {"This effect doesn't end.", ""},
    {~r/\b([Ss])earch your library for (an? [^,.]+)\. If ~ was kicked, instead search your library for ([^,.]+)\. Reveal those cards, put them into your hand, then shuffle\./,
     "\\1earch your library for \\2, put it into your hand, then shuffle. If ~ was kicked, instead search your library for \\3, put them into your hand, then shuffle."},
    {~r/\b([Mm])ill cards equal to its power\. Return ~ to its owner's hand and up to one (\w+ card) milled this way to the battlefield under your control\./,
     "\\1ill cards equal to its power. Put up to one \\2 from among them onto the battlefield. Return the source card to its owner's hand."},
    {~r/\bit's not legendary\b/, "it isn't legendary"},
    {~r/\b[Tt]hey each get /, "Those creatures get "},
    {~r/\bIf the player is your opponent and has (\w+) or more cards in hand, ~ deals (\d+) damage to that player\./,
     "If it's not your turn and an opponent has \\1 or more cards in hand, ~ deals \\2 damage to each opponent."},
    {~r/ token with ([a-z]+) named ([A-Z][^.,]+?)(?= that's )/, " token named \\2 with \\1"},
    {~r/\bgain control of that creature until end of turn, untap it, and it gains haste until end of turn\b/,
     "take that creature for the turn"},
    {~r/\bUntap all creatures and gain control of them until end of turn\. They gain haste until end of turn\./,
     "Take all creatures for the turn."},
    {~r/^they lose (\d+ life)/, "that player loses \\1"},
    {~r/\bIf an? (\w+) card is exiled this way, create/,
     "If a \\1 card was exiled this way, create"},
    {~r/ deals (\d+) damage to the creature's controller\b/,
     " deals \\1 damage to its controller"},
    {~r/\benchanted creature's owner shuffles it into their library\b/i,
     "shuffle enchanted creature into its owner's library"},
    {~r/\bput (a \S+ counter) on that creature and it gains ([^.]+?) until end of turn\b/,
     "put \\1 on it. It gains \\2 until end of turn"},
    {~r/\b([Uu])ntil end of turn, ~ has base power (\d+) and gains ([a-z ]+)\./,
     "~ has base power \\2 until end of turn. ~ gains \\3 until end of turn."},
    {~r/\bsearch your library for (an? [^,.]+?) and put it onto the battlefield tapped\. If you search your library this way, put ~ on the bottom of its owner's library, then shuffle\./,
     "search your library for \\1, put it onto the battlefield tapped, then shuffle. If you do, shuffle ~ into its owner's library."},
    {~r/\bSearch your library for up to X basic land cards(, where X is [^.]+)\. Put those cards onto the battlefield tapped, then shuffle\./i,
     "Search your library for up to X basic land cards. Put those cards onto the battlefield tapped, then shuffle\\1."},
    {~r/, except it isn't legendary and it's an? (\d+\/\d+) (\w+) in addition to its other types/,
     ", except it isn't legendary, it's \\1, and it's a \\2 in addition to its other types"},
    {~r/\b[Tt]hey get (\S+ until end of turn)/, "Those creatures get \\1"},
    {~r/\bgain life equal to the excess damage dealt this way\b/,
     "gain life equal to the amount of excess damage dealt to that creature this way"},
    {~r/\bIf the creature the opponent controls is dealt excess damage this way, add that much \{R\}\./,
     "Add {R} for the excess."},
    {~r/\b([Mm]ill a card\.) (You may put an? \w+ card) milled this way into your hand\. You gain (\d+) life if (an? \w+ card) is milled this way\./,
     "\\1 If \\4 was milled this way, you gain \\3 life. \\2 from among them into your hand."},
    {~r/\bUntil your next turn, your opponents can't cast spells from anywhere other than their hands\./,
     "Your opponents can't cast spells from anywhere other than their hands until your next turn."},
    {~r/\bIf X is (\w+) or more, that creature gains\b/, "If X is \\1 or more, it gains"},
    {~r/ and crew (\d+)\./, ~s( and "Crew \\1.")},
    {~r/ deals X damage to any target and you scry X\b/,
     " deals X damage to any target, then scry X"},
    {~r/\bExile (X target [^.]+)\. Return the exiled cards to the battlefield under their owners' control at the beginning of the next end step\./,
     "Blink \\1."},
    {~r/\bThat player may put (a \S+ counter) on ~\. If they do, they add \{C\} for each counter on it\./i,
     "That player charges ~ with \\1 if they like."},
    {~r/~ gains (\w+) and becomes colorless until end of turn\./,
     "~ gains \\1 until end of turn. ~ becomes colorless until end of turn."},
    {~r/\bYou may play that card (for as long as you control ~|until you exile another card with ~)\./i,
     "\\1, you may play that card."},
    {~r/\bUntil your next turn, ~ becomes a land and gains ("[^"]+")/,
     "~ is a land until your next turn, with \\1"},
    {~r/\bIf you lost life this way, draw that many cards\./, "Draw cards for the life lost."},
    {~r/\bput ~ on the bottom of ~'s owner's library\. If you do, return the exiled cards to their owners' hands\./i,
     "put it on the bottom of its owner's library. The exiled cards go to their owners' hands."},
    {~r/\bcast an? (\w+) spell from your hand with mana value less than or equal to ([^.]+?) without paying its mana cost\b/,
     "cast a \\1 spell of mana value up to \\2 from your hand"},
    {~r/ where X is the number of counters on it\b/,
     " where X is the number of all counters on it"},
    {~r/\bOtherwise, sacrifice ~\./, "If you don't, sacrifice ~."},
    {~r/\bIt becomes a legendary (\w+) (\w+) in addition to its other types\./,
     "It becomes a legendary \\1 \\2 too."},
    {~r/\b[Uu]ntil end of turn, (target creature you control) gets (\S+) and becomes an? (\w+) in addition to its other types\./,
     "\\1 gets \\2 until end of turn. It becomes a \\3 for the turn."},
    {~r/\bIf this spell was kicked, create five of those tokens instead\./,
     "If ~ was kicked, create five copies instead."},
    {~r/\bCreate a token that's a copy of target creature\. If ~ was kicked, create five of those tokens instead\./,
     "Copy target creature as a token, five times if kicked."},
    {~r/\bIf you do, tap (up to \w+ target permanents)\. Those permanents don't untap during their controllers' next untap steps\./,
     "If you do, tap \\1 and they stay tapped."},
    {~r/\bIf you do, draw X cards, then you may put a permanent card with mana value less than or equal to the sacrificed creature's mana value from your hand onto the battlefield\./,
     "If you do, draw and drop for the sacrificed creature's mana value."},
    # (Another's: "they" are no "you", whose permanents the words of an object would be about.)
    {~r/\b([Tt]arget opponent loses life equal to the number of \w+) they control\b/,
     "\\1 your opponents control"},
    {~r/\btarget instant spell, sorcery spell, or triggered ability\b/,
     "target instant or sorcery spell or triggered ability"},
    {~r/\bThey each deal damage equal to their power to (target [^.]+)\./,
     "Each of them bites \\1."},
    {~r/\bWhen excess damage is dealt to the creature an opponent controls this way, (.+?)\./,
     "When the creature is overkilled, \\1."},
    {~r/\bWhen a creature an opponent controls\b/, "When a creature an opponent controls"},
    {~r/\b([Ee])xile those tokens when ~ leaves the battlefield\./,
     "When ~ leaves the battlefield, exile those tokens."},
    {~r/\bEach player may discard a card\. Each player who doesn't loses (\d+) life\./,
     "Each player discards a card or loses \\1 life."},
    {~r/\bLook at that many cards from the top of your library\. Put one of them into your hand and the rest into your graveyard\./i,
     "Look at that many cards from the top of your library. Put one of them into your hand and the rest into your graveyard."},
    {~r/\bEach player chooses any number of creatures they control with total power (\d+) or less, then sacrifices all other creatures they control\./,
     "Each player keeps creatures with total power \\1 or less."},
    {~r/\bAt the beginning of (your|the) next end step, sacrifice those tokens\./,
     "Sacrifice it at the beginning of \\1 next end step."},
    {~r/\. For each creature card exiled this way, create (an? \d[^.]+ token)\./,
     ". Create \\1 for each creature card exiled this way."},
    {~r/\bChoose (up to two target permanent cards) in (your graveyard that were put there from the battlefield this turn)\. Return them to the battlefield tapped\./,
     "Return \\1 from \\2 to the battlefield tapped."},
    {~r/\b([Ww])hen you discard a nonland card this way\b/,
     "\\1hen you discard one or more nonland cards this way"},
    {~r/\b([Rr]eturn target \w+ card from your graveyard to your hand)\. If ~ was kicked, instead put that card onto the battlefield tapped\./,
     "\\1. If ~ was kicked, instead return it to the battlefield tapped."},
    {~r/\blook at the top card of your library\. You may cast that card without/i,
     "look at the top card of your library. You may cast the top card of your library without"},
    {~r/\bcopy it and you may choose new targets for the copy\b/,
     "copy it. You may choose new targets for the copy"},
    {~r/\bYou may cast that card without paying its mana cost if the spell's mana value is less than ([^.]+)\. If you don't cast that card this way, put it into your hand\./,
     "You may cast that card without paying its mana cost if the spell's mana value is under \\1. Otherwise, put it into your hand."},
    # 702.189a, of tokens and of what gains it.
    {~r/\bwith ((?:[a-z][a-z ]+ and )?)firebending (\d+)/,
     ~s(with \\1"Whenever this creature attacks, firebend \\2.")},
    {~r/\bgains firebending (\d+) until end of turn/,
     ~s(gains "Whenever ~ attacks, firebend \\1." until end of turn)},
    {~r"\b([Ee])ach of your opponents (?=[a-z]+s )", "\\1ach opponent "},
    {~r/\ba (\w+ card), except it isn't legendary and is an? (\w+) in addition to its other types\b/,
     "a \\1, except it isn't legendary and it's a \\2 in addition to its other types"},
    {~r/, except it isn't legendary and is an? (\w+) in addition to its other types\b/,
     ", except it isn't legendary and it's a \\1 in addition to its other types"},
    {~r/\b[Ii]f (?:his|her|its) sneak cost was paid\b/, "If ~ sneak cost was paid"}
  ]

  defp said_otherwise(text) do
    text = Enum.reduce(@plainly, text, fn {a, b}, t -> String.replace(t, a, b) end) |> of_a_pair()
    Enum.reduce(@said_otherwise, text, fn {a, b}, t -> String.replace(t, a, b) end)
  end

  # "Choose target creature you control and target creature an opponent controls. ... the creature you
  # control ... the creature an opponent controls": each is targeted where it's first said, and "it"
  # or "that creature" after.
  defp of_a_pair("«pair " <> text) do
    [_, a, b, text] = Regex.run(~r/^(.+?) \/ (.+?)» (.+)$/s, text)
    [a_said, b_said] = for t <- [a, b], do: String.replace_prefix(t, "target ", "the ")

    text =
      String.replace(
        text,
        ~r/\bthose creatures fight each other\b/i,
        "#{a_said} fights #{b_said}"
      )

    text
    |> String.replace(~r/\b[Tt]#{Regex.escape(String.slice(a_said, 1..-1//1))}/, "«a»")
    |> String.replace("«a»", a, global: false)
    |> String.replace("«a»", "it")
    |> String.replace(b_said, b)
    |> then(&Regex.replace(~r/(?<=\. )[a-z]/, &1, fn l -> String.upcase(l) end))
  end

  defp of_a_pair(text), do: text

  # 701.68a: to blight N is to put N -1/-1 counters on a creature you control.
  # (Said of a player: "they", or the one targeted.)
  defp blight(text) do
    Regex.replace(~r/\b([Bb])light(s?) (\d+)\b/, text, fn _, b, s, n ->
      put = if b == "B", do: "Put", else: "put"
      whose = if s == "s", do: "they", else: "you"
      counters = if n == "1", do: "a -1/-1 counter", else: "#{n} -1/-1 counters"
      "#{put}#{s} #{counters} on a creature #{whose} control"
    end)
  end

  defp spell_out(text),
    do: Enum.reduce(@spelled_out, text, fn {words, rule}, t -> String.replace(t, words, rule) end)

  # "For each opponent, destroy up to one target creature or planeswalker that player controls":
  # with two players, up to one target an opponent controls. (Not "for each opponent who ...".)
  defp for_each_opponent(text) do
    each =
      ~r/\b([Ff])or each opponent, (\w)([^.]*? target [^.]*?) that (?:player|opponent) controls/

    if text =~ each do
      text =
        Regex.replace(each, text, fn _, f, first, rest ->
          first = if f == "F", do: String.upcase(first), else: first
          first <> rest <> " an opponent controls"
        end)

      # "Put a stun counter on each of those creatures": the one target there is, with one
      # opponent.
      Regex.replace(~r/\beach of those (?:creatures|permanents)\b/, text, "it")
      |> String.replace(~r/\bthose creatures\b/, "that creature")
      |> String.replace(
        ~r/\bthey become ([A-Z]\w+)s in addition to their other types and gain /,
        "it becomes a \\1 in addition to its other types and gains "
      )
      |> String.replace(
        ~r/Until end of turn, it becomes a (\w+) in addition to its other types and gains (\w+)\./,
        "It becomes a \\1 in addition to its other types until end of turn. It gains \\2 until end of turn."
      )
    else
      text
    end
  end

  # "You mill X cards, where X is the number of ..., and that player loses ...": the sentence
  # goes on after it.
  defp where_x(sentence, amount) do
    # ("The number of other Squirrels, Bats, Lizards, and Rats you control": all of it.)
    parts =
      if match?({:ok, _}, Quantity.read(amount)),
        do: [amount],
        else: String.split(amount, ", and ", parts: 2)

    case parts do
      [amount, more] -> {"#{sentence}, and #{more}", {x_amount(amount), amount}}
      [amount] -> {sentence, {x_amount(amount), amount}}
    end
  end

  # "That card" is one the effect says something of: `effect/3` knows which once it's read.
  defp x_amount("the mana value of that card"), do: :that_mana_value
  # Of the X chosen.
  defp x_amount("twice X"), do: {:times, 2, :x}
  # Of what the ability triggered on, of every kind.
  defp x_amount("the number of all counters on it"), do: {:subject_counters, :any}
  # Of the creature that triggered the ability.
  defp x_amount("the difference between its power and toughness"), do: {:pt_difference, :subject}
  defp x_amount("that spell's mana value"), do: :that_spell_mana_value
  # Of a player targeted for it: the target is added where X is read (`effect/3`).
  defp x_amount(
         "the number of cards that were put into target player's graveyard from their library this turn"
       ),
       do: {:from_library_this_turn, :target_player}

  defp x_amount(text), do: amount(text)

  defp x_filters({:max_mana_value, :x}, amount)
       when amount in [:source_power, {:mana_spent, :self}],
       do: {:max_mana_value, amount}

  defp x_filters({kind, :x}, {:count, _} = amount) when kind in [:max_mana_value, :max_toughness],
    do: {kind, amount}

  defp x_filters({kind, :x}, _amount)
       when kind in [:max_mana_value, :mana_value, :min_mana_value, :max_toughness],
       do: throw({:unsupported, "X or less"})

  defp x_filters(t, amount) when is_tuple(t),
    do: t |> Tuple.to_list() |> x_filters(amount) |> List.to_tuple()

  defp x_filters(l, amount) when is_list(l), do: Enum.map(l, &x_filters(&1, amount))

  defp x_filters(map, amount) when is_map(map) and not is_struct(map),
    do: Map.new(map, fn {k, v} -> {k, x_filters(v, amount)} end)

  defp x_filters(term, _amount), do: term

  defp replace_x({:amount, :x}, amount), do: {:amount, amount}

  # 603.12: what was done "this way" is known as a reflexive ability is made, not once it
  # resolves (`{:now, amount}`).
  defp replace_x({:reflexive, trigger}, amount)
       when elem(amount, 0) == :this_way or
              amount == {:greatest_card_mana_value, :discarded_this_way},
       do: {:reflexive, replace_x(trigger, {:now, amount})}

  # "If X is 4 or more", of the X the sentence before said what is.
  defp replace_x({:x_at_least, n}, amount), do: {:amount_at_least, {:amount, amount}, n}

  defp replace_x(tuple, amount) when is_tuple(tuple),
    do: tuple |> Tuple.to_list() |> replace_x(amount) |> List.to_tuple()

  defp replace_x(list, amount) when is_list(list), do: Enum.map(list, &replace_x(&1, amount))

  defp replace_x(map, amount) when is_map(map) and not is_struct(map),
    do: Map.new(map, fn {k, v} -> {k, replace_x(v, amount)} end)

  defp replace_x(term, _amount), do: term

  defp amount_said("that spell's mana value", %{it: :subject}),
    do: {:amount, {:mana_value, :subject}}

  # "Equal to that spell's mana value": the target spell's, worked out now even for a delayed
  # triggered ability (`{:now, amount}`); or any amount `Quantity` reads.
  defp amount_said("that spell's mana value", %{it: i}) when is_integer(i),
    do: {:amount, {:now, {:mana_value, i}}}

  defp amount_said(text, _ctx), do: {:amount, amount(text)}

  defp base_amount(:x), do: {:amount, :x}
  defp base_amount(n) when is_integer(n), do: n

  # What X is (see `Doppelgang.Card`), read by `Doppelgang.Oracle.Quantity`: "2 plus the
  # number of creatures you control", "the number of Gates you control", "your devotion to
  # black", "~'s power". Only amounts `Doppelgang.Resolution` works out.
  defp amount(text) do
    with {:ok, amount} <- Quantity.read(text),
         true <- resolves?(amount) do
      amount
    else
      _ -> throw({:unsupported, "X is " <> text})
    end
  end

  # "For each ...", as an amount worked out as the effect resolves.
  defp amount_each(text) do
    with {:ok, amount} <- Quantity.each(text),
         true <- resolves?(amount) do
      {:amount, amount}
    else
      _ -> throw({:unsupported, "for each " <> text})
    end
  end

  defp resolves?({kind, _, amount}) when kind in [:plus, :times, :half], do: resolves?(amount)
  defp resolves?(:that_mana_value), do: false
  defp resolves?({:per, _, amount}), do: resolves?(amount)
  defp resolves?({:sum, a, b}), do: resolves?(a) and resolves?(b)
  defp resolves?({:counters_on, :it, _}), do: false
  defp resolves?(:attacked_with), do: false
  defp resolves?(_amount), do: true

  # How much a cost reduction counts (601.2f), see `Doppelgang.Card`: "for each instant
  # and sorcery card in your graveyard" (`Doppelgang.Oracle.Quantity`), "if a creature died
  # this turn".
  # "If it targets a tapped creature": once its targets are chosen (`Doppelgang.Casting`).
  defp reduction("if it targets " <> object = text) do
    with {:ok, object} <- Object.read(object),
         {:ok, requirement} <- Object.requirement(object) do
      {:if_targets, requirement}
    else
      _ -> throw({:unsupported, "costs less " <> text})
    end
  end

  defp reduction("if " <> condition = text) do
    case Conditions.read(condition) do
      {:ok, condition} -> {:if, condition}
      _ -> throw({:unsupported, "costs less " <> text})
    end
  end

  defp reduction("as long as " <> condition), do: reduction("if " <> condition)
  defp reduction("during your turn"), do: {:if, :your_turn}

  defp reduction("for each color among permanents you control"),
    do: {:colours_among, {:permanent, [{:controller, :you}]}}

  defp reduction(text) do
    case Quantity.each(text) do
      {:ok, {:graveyard_cards, types} = count} when is_list(types) or types == :any -> count
      {:ok, {:exile_and_graveyard_cards, _} = count} -> count
      {:ok, {:count, _} = count} -> count
      {:ok, {:source_counters, _} = count} -> count
      {:ok, :attacked_with} -> :attacked_with
      {:ok, {:basic_land_types, _} = count} -> count
      {:ok, {:graveyard_matching, _} = count} -> count
      _ -> throw({:unsupported, "costs less " <> text})
    end
  end

  defp lower_first(text), do: String.replace(text, ~r/^[A-Z]/, &String.downcase/1)
  defp upper_first(text), do: String.replace(text, ~r/^[a-z]/, &String.upcase/1)

  # "Put a quest counter on ~. Put a +1/+1 counter on that creature": the one the ability
  # triggered for again, though "it" would be ~ after that.
  defp said_again(%{it: nil, event_it: it} = ctx, sentence) when it != nil do
    if sentence =~ ~r/\bthat (?:creature|permanent)\b/ and
         not String.contains?(sentence, "target "),
       do: %{ctx | it: it},
       else: ctx
  end

  defp said_again(ctx, _sentence), do: ctx

  defp sentences([], ctx), do: ctx

  defp sentences([sentence | rest] = all, ctx) do
    ctx = said_again(ctx, sentence)

    case more_sentences(sentence, rest, ctx) do
      nil -> sentences_read(all, ctx)
      ctx -> ctx
    end
  end

  # 701.19: the search itself shuffles, if there is one.
  defp sentences_read(
         [
           "you may search your library and/or graveyard for " <> _ = search,
           "if you search your library this way, shuffle" | rest
         ],
         ctx
       ),
       do: sentences([search | rest], ctx)

  defp sentences_read(
         [
           "search your graveyard, hand, and/or library for " <> _ = search,
           "if you search your library this way, shuffle" | rest
         ],
         ctx
       ),
       do: sentences([search | rest], ctx)

  # "Return up to one other target permanent you control to its owner's hand. If you do,
  # ...": only if that target was chosen and is still legal as it resolves.
  defp sentences_read(["return up to one " <> _ = may, "if you do, " <> then | rest], ctx) do
    first = sentences([may], %{ctx | effects: []})

    case first.effects do
      [{:return_to_hand, i}] when is_integer(i) ->
        inner = sentences([then], %{first | effects: []})
        effect = {:if_target, i, first.effects ++ inner.effects}
        sentences(rest, %{inner | effects: ctx.effects ++ [effect]})

      _ ->
        throw({:unsupported, may})
    end
  end

  # "For each opponent, choose a land card that player owns exiled this way. You may play the
  # chosen cards for as long as they remain exiled."
  defp sentences_read(
         [
           "for each opponent, choose a " <> chosen,
           "you may play the chosen cards for as long as they remain exiled" | rest
         ],
         ctx
       ) do
    [_, type] =
      Regex.run(~r/^(\w+) card that player owns exiled this way$/, chosen) ||
        throw({:unsupported, chosen})

    kind = {:this_way, known(@types, type, "card type")}
    play = {:may_play_exiled, kind, :exiled, {:chosen, :play}, :mana_cost, :you}
    sentences(rest, emit(ctx, play))
  end

  # "Choose X target creatures your opponents control. For each of them, create a token that's a copy
  # of that creature, except it has changeling."
  defp sentences_read(
         ["for each of them, create a token that's a copy of that creature" <> except | rest],
         ctx
       ) do
    i = Enum.find_index(ctx.targets, &match?({:x_times, _}, &1)) || throw({:unsupported, except})

    one =
      sentences(["create a token that's a copy of target creature" <> except], %{
        ctx
        | effects: [],
          targets: []
      })

    [{:create_copies, 1, 0, except, to}] = one.effects
    ctx = emit(ctx, {:create_copies, 1, {:each_from, i}, except, to})

    rest =
      for s <- rest,
          do:
            String.replace(s, "those tokens gain", "it gains")
            |> String.replace("those tokens", "it")

    sentences(rest, %{ctx | it: :token, token: one.token})
  end

  # "Choose up to two target cards in graveyards. The owners of those cards shuffle them into
  # their libraries."
  defp sentences_read(
         [
           "choose " <> targets,
           "the owners of those cards shuffle them into their libraries" | rest
         ],
         ctx
       ) do
    {what, ctx} = object(String.replace(targets, " in graveyards", " from graveyards"), ctx)
    sentences(rest, emit(ctx, {:shuffle_into_library, what}))
  end

  # "Assimilate a creature card exiled with it. If you can't, ..."
  defp sentences_read(
         [
           "assimilate a creature card exiled with it" = first,
           "if you can't, " <> otherwise | rest
         ],
         ctx
       ) do
    %{effects: [put | becomes]} = sentences([first], %{ctx | effects: []})
    inner = sentences([otherwise], %{ctx | effects: []})
    must = {:must, [put], becomes, inner.effects}
    sentences(rest, %{inner | effects: ctx.effects ++ [must]})
  end

  # "Exile the top X cards of target opponent's library. You may play those cards this turn. If you
  # cast a spell this way, pay life equal to its mana value rather than pay its mana cost."
  defp sentences_read(
         [
           "exile the top X cards of target opponent's library",
           "you may play those cards this turn",
           "if you cast a spell this way, pay life equal to its mana value rather than pay its mana cost"
           | rest
         ],
         ctx
       ) do
    i = length(ctx.targets)

    %{ctx | targets: ctx.targets ++ [:opponent]}
    |> emit({:exile_top, {:amount, :x}, i})
    |> emit({:may_play_exiled, {:amount, :x}, :this_turn, :play, :life, :you})
    |> then(&sentences(rest, &1))
  end

  # "If you discard a land card this way, put it from your graveyard onto the battlefield tapped."
  defp sentences_read(
         [
           "if you discard a land card this way, put it from your graveyard onto the battlefield tapped"
           | rest
         ],
         ctx
       ),
       do: sentences(rest, emit(ctx, {:return_discarded, :land, %{tapped: true}}))

  # "Exile up to two other target ... you control. Return them ... at the beginning of the next end
  # step."
  defp sentences_read(
         [
           "return them to the battlefield under their owner's control at the beginning of the next end step"
           | rest
         ],
         ctx
       ) do
    effects =
      for effect <- ctx.effects do
        case effect do
          {:exile, i} when is_integer(i) -> {:blink_at_end, i}
          _ -> throw({:unsupported, "return them to the battlefield"})
        end
      end

    sentences(rest, %{ctx | effects: effects})
  end

  # "Counter target spell. If a permanent spell is countered this way, exile it instead of putting it
  # into its owner's graveyard. You may cast that card without paying its mana cost for as long as it
  # remains exiled."
  defp sentences_read(
         [
           "if a permanent spell is countered this way, exile it instead of putting it into its owner's graveyard",
           "you may cast that card without paying its mana cost for as long as it remains exiled"
           | rest
         ],
         ctx
       ) do
    {before, [{:counter, i}]} = Enum.split(ctx.effects, -1)
    exiled = [{:counter, i, :exile}, {:may_play_exiled, 1, :exiled, :cast, :free, :you}]
    counter = {:if, {:target_fits, :now, i, [:permanent]}, exiled, [{:counter, i}]}
    sentences(rest, %{ctx | effects: before ++ [counter]})
  end

  # "Exile up to one target creature or land you control. If you do, return it to the battlefield
  # ... at the beginning of the next end step."
  defp sentences_read(
         [
           "exile " <> _ = exile,
           "if you do, return it to the battlefield under its owner's control at the beginning of the next end step"
           | rest
         ],
         ctx
       ),
       do:
         sentences_read(
           [
             exile,
             "return it to the battlefield under its owner's control at the beginning of the next end step"
             | rest
           ],
           ctx
         )

  # "If you discarded a nonland card this way, ...", "if you discard a land card this way, put it
  # from your graveyard onto the battlefield tapped".
  defp sentences_read(["if you discarded a nonland card this way, " <> then | rest], ctx) do
    inner = sentences([then], %{ctx | effects: []})
    discarded = {:happened_this_way, [{:discard, :you, %{card: {:not, :land}}}], 1}
    sentences(rest, %{inner | effects: ctx.effects ++ [{:if, discarded, inner.effects, []}]})
  end

  # "If excess damage was dealt this way, amass Goblins X, where X is that excess damage."
  defp sentences_read(["if excess damage was dealt this way, " <> then | rest], ctx) do
    inner = sentences([then], %{ctx | effects: []})
    dealt = {:amount_at_least, {:amount, :excess_damage}, 1}
    sentences(rest, %{inner | effects: ctx.effects ++ [{:if, dealt, inner.effects, []}]})
  end

  # "If that spell's mana value was 2 or less, ...", of the one targeted.
  defp sentences_read(["if that spell's mana value was " <> was | rest], %{it: i} = ctx)
       when is_integer(i) do
    [_, n, then] = Regex.run(~r/^(\d+) or less, (.+)$/, was) || throw({:unsupported, was})
    inner = sentences([then | rest], %{ctx | effects: []})
    more = {:amount_at_least, {:amount, {:mana_value, i}}, String.to_integer(n) + 1}
    %{inner | effects: ctx.effects ++ [{:if, more, [], inner.effects}]}
  end

  # "Create a ... token. When you do, attach it to target creature you control."
  defp sentences_read(["when you do, attach it to target " <> what | rest], %{it: :token} = ctx) do
    inner = sentences(["tap target " <> what], %{ctx | effects: [], targets: []})
    reflexive = {:reflexive, %{targets: inner.targets, effects: [{:attach_tokens, :created, 0}]}}
    sentences(rest, emit(ctx, reflexive))
  end

  # "Search your library for ... You may behold an Elf. If you do, untap that land."
  defp sentences_read(["you may behold an " <> what, "if you do, untap that land" | rest], ctx) do
    subtype = known(@subtypes, String.downcase(what), "subtype")
    sentences(rest, emit(ctx, {:if, {:can_behold, subtype}, [{:untap, :entered}], []}))
  end

  # "If this spell was cast from a graveyard, also put a +1/+1 counter on each other creature you
  # control": other than the target.
  defp sentences_read(
         [
           "if ~ was cast from a graveyard, also put a +1/+1 counter on each other creature you control"
           | rest
         ],
         ctx
       ) do
    others =
      {:each, {:creature, [{:controller, :you}, {:not_ids, [{:target, ctx.it}]}]},
       [{:put_counters, :p1p1, 1, :each}]}

    sentences(rest, emit(ctx, {:if, :cast_from_graveyard, [others], []}))
  end

  # "Discard a card. If you do, draw two cards."
  defp sentences_read(["discard a card", "if you do, " <> then | rest], ctx) do
    inner = sentences([then], %{ctx | effects: []})
    must = {:must, [{:discard_one, :any}], inner.effects}
    sentences(rest, %{inner | effects: ctx.effects ++ [must]})
  end

  # "Target opponent gains control of target ... If they do, you draw three cards."
  defp sentences_read(
         ["target opponent gains control of " <> _ = gains, "if they do, " <> then | rest],
         ctx
       ) do
    ctx = sentences([gains], ctx)
    inner = sentences([then], %{ctx | effects: [], subject: :you})

    sentences(
      rest,
      emit(%{inner | effects: ctx.effects}, {:if, {:event_now, :gain_control}, inner.effects, []})
    )
  end

  # "Choose a counter on target enchantment you control. Put another counter of that kind on it."
  defp sentences_read(
         ["choose a counter on " <> what, "put another counter of that kind on it" | rest],
         ctx
       ) do
    {i, ctx} = object(what, ctx)
    sentences(rest, emit(ctx, {:another_counter, i}))
  end

  # "Target artifact creature's controller sacrifices it. That player may search their library
  # ...": the controller it had.
  defp sentences_read(["target " <> what, "that player may search " <> search | rest], ctx) do
    [_, what] =
      Regex.run(~r/^(.+)'s controller sacrifices it$/, what) || throw({:unsupported, what})

    {i, ctx} = object("target " <> what, ctx)
    ctx = emit(ctx, {:sacrifice, i})
    sentences(["its controller may search " <> search | rest], ctx)
  end

  # "Reveal cards from the top of your library until you reveal two land cards. Put those land
  # cards onto the battlefield tapped and the rest on the bottom ... in a random order."
  defp sentences_read(
         [
           "reveal cards from the top of your library until you reveal two " <> kind,
           "put those " <> put | rest
         ],
         ctx
       ) do
    with [_, kind] <- Regex.run(~r/^(\w+) cards$/, kind),
         [_ | tapped] <-
           Regex.run(
             ~r/^\w+ cards onto the battlefield( tapped)? and the rest on the bottom of your library in a random order$/,
             put
           ) do
      to = if tapped == [], do: :battlefield, else: :battlefield_tapped
      kind = known(@types, kind, "card type")
      ctx = emit(ctx, {:reveal_until, kind, {to, :bottom_random, 2}, :you})
      sentences(rest, entered_from_among(ctx, to))
    else
      _ -> throw({:unsupported, "reveal two " <> kind})
    end
  end

  # "Sacrifice those lands at the beginning of your next end step."
  defp sentences_read(
         ["sacrifice those lands at the beginning of your next end step" | rest],
         %{it: :entered} = ctx
       ) do
    trigger = %{
      when: {:beginning, :end, %{turn: :you}},
      once: true,
      until: :triggered,
      targets: [],
      effects: [{:each, {:permanent, [{:ids, :entered}]}, [{:sacrifice, :each}]}]
    }

    sentences(rest, emit(ctx, {:delayed, trigger, :entered}))
  end

  # "Until end of turn, if one or more counters would be put on a permanent you control, that many
  # plus one of each of those kinds ... instead." (614.1a, `Doppelgang.Events.replace/5`.)
  defp sentences_read(
         [
           "until end of turn, if one or more counters would be put on a permanent you control, that many plus one of each of those kinds of counters are put on that permanent instead"
           | rest
         ],
         ctx
       ),
       do: sentences(rest, emit(ctx, {:counters_changed, {:plus, 1}}))

  # "At the beginning of the next combat this turn, gain control of that creature until end of
  # turn. Untap it. It gains haste until end of turn.": all of it then.
  defp sentences_read(
         ["at the beginning of the next combat this turn, " <> then | rest],
         %{it: i} = ctx
       )
       when is_integer(i) do
    inner = sentences([then | rest], %{ctx | effects: [], it: :source})

    trigger = %{
      when: {:beginning, :beginning_of_combat, %{}},
      once: true,
      targets: [],
      effects: inner.effects
    }

    emit(%{inner | effects: ctx.effects, it: i}, {:delayed, trigger, i})
  end

  # "Surveil 1. If ~'s power is 4 or greater, instead draw a card."
  defp sentences_read([first, "if ~'s power is " <> instead | rest], ctx) do
    case Regex.run(~r/^(\d+) or greater, instead (.+)$/, instead) do
      [_, n, then] ->
        plain = sentences([first], %{ctx | effects: []})
        other = sentences([then], %{ctx | effects: []})
        power = {:amount_at_least, {:amount, :source_power}, String.to_integer(n)}
        sentences(rest, emit(ctx, {:if, power, other.effects, plain.effects}))

      nil ->
        throw({:unsupported, instead})
    end
  end

  # "Then if there are three or more promotion counters on ~, remove those counters and ~ deals 2
  # damage to each opponent."
  defp sentences_read(["then if there are " <> condition | rest], ctx) do
    case Regex.run(
           ~r/^#{@number} or more (\w+) counters on (?:~|it|her|him), remove those counters and (.+)$/,
           condition
         ) do
      [_, n, kind, then] ->
        kind = counter_kind(kind)
        inner = sentences([then], %{ctx | effects: []})
        all = {:remove_counters, kind, {:amount, {:source_counters, kind}}, :source}

        sentences(
          rest,
          emit(ctx, {:if, {:counters_at_least, kind, number(n)}, [all | inner.effects], []})
        )

      nil ->
        sentences(["if there are " <> condition | rest], ctx)
    end
  end

  # "Choose target noncreature spell .... That player may exile it. If they don't,
  # you may cast a noncreature spell from your hand without paying its mana cost."
  defp sentences_read(
         ["that player may exile it", "if they don't, you may cast " <> cast | rest],
         %{it: i} = ctx
       )
       when is_integer(i) do
    inner = sentences(["you may cast " <> cast], %{ctx | effects: []})
    sentences(rest, emit(ctx, {:may, {:controller_of, i}, [{:exile, i}], [], inner.effects}))
  end

  # "Sacrifice an artifact. If you do, return target artifact card from your graveyard to
  # the battlefield.": what follows only if something was sacrificed.
  defp sentences_read(["sacrifice " <> what, "if you do, " <> then | rest], ctx)
       when what == "~" or (what == "it" and ctx.it in [nil, :source]) do
    inner = sentences([then], %{ctx | effects: []})
    must = {:must, [{:sacrifice, :source}], inner.effects}
    sentences(rest, %{inner | effects: ctx.effects ++ [must]})
  end

  # 118.12: "Counter target spell unless its controller pays {2}. If they do, you create ...".
  defp sentences_read(
         ["counter target " <> _ = counter, "if they do, " <> then | rest] = all,
         ctx
       ) do
    case Regex.run(~r/^(counter target .+) unless its controller pays ((?:\{[^}]+\})+)$/, counter) do
      [_, counter, cost] ->
        %{effects: [{:counter, i} = counter]} = ctx = sentences([counter], %{ctx | effects: []})
        inner = sentences([then], %{ctx | effects: [], subject: :you})
        pay = [{:pay_mana, mana_cost(cost)}]
        may = {:may, {:controller_of, i}, pay, inner.effects, [counter]}
        sentences(rest, %{inner | effects: [may]})

      nil ->
        sentences_if(all, ctx)
    end
  end

  # "Each opponent sacrifices a creature or Vehicle of their choice. Each opponent who can't discards
  # a card."
  defp sentences_read(
         ["each opponent sacrifices " <> _ = first, "each opponent who can't " <> then | rest],
         ctx
       ) do
    [sacrifice] = sentences([first], %{ctx | effects: []}).effects
    inner = sentences(["each opponent " <> then], %{ctx | effects: []})
    {:sacrifice_n, 1, kind, :each_opponent} = sacrifice

    what =
      case kind do
        :creature -> :creature
        {_, filters} = requirement when is_list(filters) -> requirement
      end

    can = {:opponent_controls, 1, what}
    sentences(rest, emit(ctx, {:if, can, [sacrifice], inner.effects}))
  end

  # "Destroy up to one target creature you control. .... If one of yours was destroyed this way, ...".
  defp sentences_read(["if one of yours was destroyed this way, " <> then | rest], ctx) do
    inner = sentences([then], %{ctx | effects: [], it: nil})
    died = {:happened_this_way, [{:dies, {:creature, [{:controller, :you}]}, %{}}], 1}
    sentences(rest, %{inner | effects: ctx.effects ++ [{:if, died, inner.effects, []}]})
  end

  # "If the sacrificed permanent was a Vehicle, draw a card.", sacrificed as a cost.
  defp sentences_read(["if the sacrificed permanent was a " <> what | rest], ctx) do
    case Regex.run(~r/^(\w+), (.+)$/, what) do
      [_, type, then] ->
        subtype = known(@subtypes, String.downcase(type), "subtype")
        inner = sentences([then], %{ctx | effects: []})
        was = {:cost_sacrificed_was, {:subtype, subtype}}
        sentences(rest, %{inner | effects: ctx.effects ++ [{:if, was, inner.effects, []}]})

      nil ->
        throw({:unsupported, what})
    end
  end

  # "(You may) put a creature or Vehicle card from your hand onto the battlefield. If you put an
  # artifact onto the battlefield this way, put two +1/+1 counters on it."
  defp sentences_read(["if what entered is an artifact, " <> then | rest], ctx) do
    inner = sentences([then], %{ctx | effects: [], it: :each})
    artifacts = {:permanent, [{:types, [:artifact]}, {:ids, :entered}]}
    sentences(rest, emit(ctx, {:each, artifacts, inner.effects}))
  end

  # "Return target artifact card from your graveyard to the battlefield. If it's a Vehicle, it becomes
  # an artifact creature.": what it became.
  defp sentences_read(
         ["if it's a Vehicle, it becomes an artifact creature" | rest],
         %{effects: [_ | _]} = ctx
       ) do
    if match?({:return_to_battlefield, _}, List.last(ctx.effects)) do
      vehicle = {:permanent, [{:subtype, :vehicle}, {:ids, :entered}]}
      changes = %{keywords: [], add_types: [:artifact, :creature], until: :indefinite}
      sentences(rest, emit(ctx, {:each, vehicle, [{:become, changes, :each}]}))
    else
      throw({:unsupported, "if it's a Vehicle"})
    end
  end

  # "Each opponent discards a card. Each opponent who can't loses 3 life."
  defp sentences_read(
         ["each opponent discards a card", "each opponent who can't " <> otherwise | rest],
         ctx
       ) do
    inner = sentences(["each opponent " <> otherwise], %{ctx | effects: []})
    can = {:opponent_hand_at_least, 1}
    discards = {:if, can, [{:discard, 1, :each_opponent}], inner.effects}
    sentences(rest, emit(ctx, discards))
  end

  # "If it's a Spacecraft, put ten charge counters on it. If you do, remove ten charge counters
  # from it at the beginning of the next end step.": the second only if the first was done.
  defp sentences_read(
         ["if it's a " <> _ = first, "if you do, " <> then | rest],
         %{it: i} = ctx
       )
       when is_integer(i) do
    inner = sentences([first], %{ctx | effects: []})

    case inner.effects do
      [{:if, condition, done, []}] ->
        more = sentences([then], %{inner | effects: []})
        effect = {:if, condition, done ++ more.effects, []}
        sentences(rest, %{more | effects: ctx.effects ++ [effect]})

      _ ->
        throw({:unsupported, first})
    end
  end

  # "Sacrifice ~. When you do, it deals 7 damage ...": a reflexive triggered ability (603.12).
  defp sentences_read(["sacrifice " <> what, "when you do, " <> then | rest], ctx)
       when what == "~" or (what == "it" and ctx.it in [nil, :source]) do
    {trigger, inner} = reflexive(Enum.join([then | rest], ". "), %{sacrificed: true})
    must = {:must, [{:sacrifice, :source}], [{:reflexive, trigger}]}
    %{emit(ctx, must) | tokens: Map.merge(ctx.tokens, inner.tokens)}
  end

  defp sentences_read(["sacrifice " <> _ = sacrifice, "if you do, " <> then | rest], ctx) do
    case Optional.read(["you may " <> sacrifice]) do
      {:ok, %Optional{action: {:sacrifice, _} = action}, []} ->
        {action, _} = optional_action(action, ctx)
        inner = sentences([then], %{ctx | effects: []})
        sentences(rest, %{inner | effects: ctx.effects ++ [{:must, action, inner.effects}]})

      _ ->
        throw({:unsupported, sacrifice})
    end
  end

  # "Sacrifice a creature. When you do, ~ deals X damage to any target, where X is that
  # creature's power. If the sacrificed creature was a Hamster, draw X cards.": a reflexive
  # triggered ability (603.12), all of it.
  defp sentences_read(["sacrifice " <> _ = sacrifice, "when you do, " <> then | rest], ctx) do
    case Optional.read(["you may " <> sacrifice]) do
      {:ok, %Optional{action: {:sacrifice, _} = action}, []} ->
        {action, _} = optional_action(action, ctx)
        {trigger, inner} = reflexive(Enum.join([then | rest], ". "), %{sacrificed: true})
        must = {:must, action, [{:reflexive, trigger}]}
        %{emit(ctx, must) | tokens: Map.merge(ctx.tokens, inner.tokens)}

      _ ->
        throw({:unsupported, sacrifice})
    end
  end

  # "Remove a bait counter from this Equipment. If you do, create a 1/1 blue Fish creature
  # token.": what follows only if the counter could be removed.
  defp sentences_read(["remove " <> _ = remove, "if you do, " <> then | rest], ctx) do
    first = sentences([remove], %{ctx | effects: []})

    case first.effects do
      [action] when elem(action, 0) in [:remove_counters, :each_chosen] ->
        action = [action]
        inner = sentences([then], %{first | effects: []})
        sentences(rest, %{inner | effects: ctx.effects ++ [{:must, action, inner.effects}]})

      _ ->
        throw({:unsupported, remove})
    end
  end

  # "Exile it. If you do, you may cast it ...": what follows only if it was exiled, and "it"
  # is then the card exiled.
  defp sentences_read(["exile " <> _ = exile, "if you do, " <> then | rest], ctx) do
    first = sentences([exile], %{ctx | effects: []})

    case first.effects do
      [{:exile, _}] = action ->
        inner = sentences([then], %{first | effects: [], it: :exiled})
        sentences(rest, %{inner | effects: ctx.effects ++ [{:must, action, inner.effects}]})

      _ ->
        throw({:unsupported, exile})
    end
  end

  # "~ deals 3 damage instead if [condition]", "counter that spell unless its controller pays
  # {4} instead if ..." (void, an ability word, 207.2c), as for kicked
  # effects above.
  defp sentences_read([sentence | rest], ctx)
       when (binary_part(sentence, 0, 2) == "~ " and byte_size(sentence) > 2) or
              binary_part(sentence, 0, 11) == "counter it " do
    case Regex.run(~r/^(.+) instead if (.+)$/, sentence) do
      [_, then, condition] ->
        condition =
          case how_cast("#{condition}, x", ctx) do
            {how, _} -> how
            nil -> about(condition(condition, ctx.it), ctx)
          end

        sentences(rest, conditional(ctx, condition, then <> " instead"))

      nil ->
        sentences_plain([sentence | rest], ctx)
    end
  end

  # "You may cast it from your graveyard as an Adventure until the end of your next turn"
  # (715.3): a permission for the card (its owner's) to be cast as its Adventure.
  defp sentences_read([sentence | rest], ctx)
       when sentence ==
              "you may cast it from your graveyard as an Adventure until the end of your next turn" do
    sentences(rest, emit(ctx, {:graveyard_adventure, ctx.it}))
  end

  # "Reveal the top eight cards of your library. You may put a creature card from among them onto
  # the battlefield. If ~ was cast using teamwork, put any number ... onto the battlefield instead.
  # Put the rest into your graveyard.": what's put from among them depends on the condition.
  defp sentences_read(
         [look, put, "if ~ was " <> _ = instead, "put the rest " <> _ = the_rest | rest],
         ctx
       )
       when binary_part(look, 0, 11) == "reveal the " do
    with [_, how, other] <- Regex.run(~r/^if (~ was [^,]+), (put .+) instead$/, instead),
         {condition, _} <- how_cast(how <> ", x", ctx),
         %{effects: [top, plain, left]} = inner <-
           sentences([look, put, the_rest], %{ctx | effects: []}),
         %{effects: [^top, changed, ^left]} <-
           sentences([look, other, the_rest], %{ctx | effects: []}) do
      effects = [top, {:if, condition, [changed], [plain]}, left]
      sentences(rest, %{inner | effects: ctx.effects ++ effects})
    else
      _ -> throw({:unsupported, instead})
    end
  end

  # "Choose odd or even. Exile each creature with mana value of the chosen quality.": (0 is even.)
  defp sentences_read(["choose odd or even", then | rest], ctx) do
    with [_, verb, objects] <-
           Regex.run(~r/^(destroy|exile) (each .+) with mana value of the chosen quality$/, then),
         {kind, filters} <- objects |> requirement([:each]) |> with_filters() do
      action = if verb == "exile", do: {:exile, :each}, else: {:destroy, :each}
      each = {:each, {kind, filters ++ [{:mana_value_parity, :chosen}]}, [action]}
      sentences(rest, emit(ctx, {:choose_kind, [:odd, :even], each}))
    else
      _ -> throw({:unsupported, then})
    end
  end

  # "You may exile the top card of your library. If that card is a Hero card, ~ gets +2/+1 until
  # end of turn. You may play that card this turn."
  defp sentences_read(
         ["you may exile the top card of your library", "if that card is a" <> kind, play | rest],
         ctx
       ) do
    with [_, noun, then] <- Regex.run(~r/^n? ([\w ]+ card), (.+)$/, kind),
         {:ok, %Object{nouns: [[what, {:noun, :card}]], adjectives: [], qualifiers: []}} <-
           Object.read("a " <> noun) do
      [{:may, :you, exile, [], []} | play] =
        sentences(["you may exile the top card of your library", play], %{ctx | effects: []}).effects

      inner = sentences([then], %{ctx | effects: []})
      what = with {:type, type} <- what, do: type
      then = [{:if, {:exiled_is, what}, inner.effects, []} | play]
      sentences(rest, %{inner | effects: ctx.effects ++ [{:may, :you, exile, then, []}]})
    else
      _ -> throw({:unsupported, "if that card is a" <> kind})
    end
  end

  # "Gain control of target creature until end of turn. If you control a Villain with greater mana
  # value than that creature, gain control of that creature until the end of your next turn instead."
  defp sentences_read(
         ["gain control of target " <> _ = gain, "if you control " <> longer | rest],
         ctx
       ) do
    ctx = sentences([gain], ctx)

    with [_, what] <-
           Regex.run(
             ~r/^(an? .+) with greater mana value than that creature, gain control of that creature until the end of your next turn instead$/,
             longer
           ),
         {:gain_control, i} <- List.last(ctx.effects) do
      condition = {:control_more_mana_value, requirement(what, [:a]), i}
      sentences(rest, replace_last(ctx, condition, [{:gain_control, i, :next_turn_end}]))
    else
      _ -> sentences(["if you control " <> longer | rest], ctx)
    end
  end

  # "Target player reveals a number of cards from their hand equal to one plus the number of
  # creature cards in your graveyard. You choose one of them. That player discards that card."
  defp sentences_read(
         [
           "target player reveals a number of cards from their hand equal to one plus " <> more,
           "you choose one of them",
           "that player discards that card" | rest
         ],
         ctx
       ) do
    i = length(ctx.targets)
    ctx = %{ctx | targets: ctx.targets ++ [:player]}
    amount = {:amount, {:plus, 1, amount(more)}}
    sentences(rest, emit(ctx, {:reveal_some_choose, amount, i}))
  end

  # "Look at the top four cards of your library. You may reveal a creature or land card from among
  # them and put it into your hand. If you gained life this turn, you may instead reveal two
  # creature and/or land cards from among them and put them into your hand. Put the rest ...",
  # "... If [condition], instead put two of them into your hand and the rest ...".
  defp sentences_read([look, put, "instead-if " <> instead | rest], ctx) do
    case Regex.run(~r/^(.+?), (you may )?instead (reveal|put) two (.+)$/, instead) do
      [_, condition, may, verb, what] ->
        condition =
          case how_cast(condition <> ", it", %{it: nil}) do
            {how, _} -> how
            nil -> condition(condition)
          end

        {other, last, rest} =
          if verb == "reveal",
            do: {"#{may}reveal up to two #{what}", [hd(rest)], tl(rest)},
            else: {"put two #{what}", [], rest}

        read = &sentences([look, &1 | last], %{ctx | effects: []})

        case {read.(put), read.(other)} do
          {%{effects: [top, plain, left]} = inner, %{effects: [top, changed, left]}} ->
            effects = [top, {:if, condition, [changed], [plain]}, left]
            sentences(rest, %{inner | effects: ctx.effects ++ effects})

          {%{effects: [plain]} = inner, %{effects: [changed]}} ->
            effect = {:if, condition, [changed], [plain]}
            sentences(rest, %{inner | effects: ctx.effects ++ [effect]})

          # (Read as one instruction, or as several: each of the two as it is.)
          {%{effects: plain} = inner, %{effects: changed}} ->
            sentences(rest, %{inner | effects: ctx.effects ++ [{:if, condition, changed, plain}]})
        end

      nil ->
        throw({:unsupported, instead})
    end
  end

  # 120.10: "Exile cards from the top of your library equal to the excess damage dealt to that
  # creature this way. You may play those cards until the end of your next turn."
  defp sentences_read(
         [
           "exile cards from the top of your library equal to the excess damage dealt to that creature this way",
           "you may play those cards until the end of your next turn" | rest
         ],
         ctx
       ) do
    exile = {:exile_top, {:amount, :excess_damage}, :you}
    play = {:may_play_exiled, :this_way, :next_turn, :play, :mana_cost, :you}
    sentences(rest, ctx |> emit(exile) |> emit(play))
  end

  # "Mill a card. You may play that card this turn.": from the graveyard.
  defp sentences_read(["you may play the milled card this turn" | rest], ctx),
    do: sentences(rest, emit(ctx, {:may_play_milled}))

  @exiled_card_terms ~r/^(for as long as that card remains exiled, |a spell cast this way costs )/

  # 614.1c: "You may put a creature card from your hand onto the battlefield. If its mana cost
  # contains {X}, it enters with a number of +1/+1 counters on it equal to the number of lands
  # you control.": how it enters, too.
  defp sentences_read(
         [
           "you may put " <> _ = put,
           "if its mana cost contains {X}, it enters with a number of " <> counters = with | rest
         ],
         ctx
       ) do
    ctx = sentences([put], ctx)

    with [_, kind, amount] <- Regex.run(~r/^(\S+) counters on it equal to (.+)$/, counters),
         {:ok, q, []} <- Quantity.parse(Lexer.lex(amount)),
         {:may, who, [{:put_from_hand, type, max, false}], [], []} <- List.last(ctx.effects) do
      how = {:counters_if_x, counter_kind(kind), {:amount, q}}
      may = {:may, who, [{:put_from_hand, type, max, how}], [], []}
      sentences(rest, %{ctx | effects: List.replace_at(ctx.effects, -1, may)})
    else
      _ -> throw({:unsupported, with})
    end
  end

  # "You may put a creature card from your hand onto the battlefield. If that card is an enchantment
  # card, it enters tapped and attacking.": how it enters is part of putting it there.
  defp sentences_read(
         [
           "you may put " <> _ = put,
           "if that card is an enchantment card, it enters tapped and attacking" | rest
         ],
         ctx
       ) do
    ctx = sentences([put], ctx)

    case List.last(ctx.effects) do
      {:may, who, [{:put_from_hand, kind, max, false}], [], []} ->
        may = {:may, who, [{:put_from_hand, kind, max, {:attacking_if, :enchantment}}], [], []}
        sentences(rest, %{ctx | effects: List.replace_at(ctx.effects, -1, may)})

      _ ->
        throw({:unsupported, put})
    end
  end

  # 610.3: "You may exile a nonland card from it until ~ leaves the battlefield", "... from
  # their hand or the chosen creature until ...": the card, or the target creature
  # (`{:choose_from_hand, player, kind, {:exile_until, target | nil}}`).
  @exile_from_hand ~r/^you may exile an? ((?:non\w+(?:, )?)+) card from (?:it|their hand)( or the chosen creature)? until ~ leaves? the battlefield$/
  defp sentences_read([sentence | rest], ctx)
       when binary_part(sentence, 0, 6) == "you ma" and
              binary_part(sentence, byte_size(sentence) - 11, 11) == "battlefield" do
    case Regex.run(@exile_from_hand, sentence) do
      [_, kinds | creature] ->
        action = {:exile_until, if(creature != [], do: ctx.it)}
        choice = {:choose_from_hand, ctx.player, hand_kind(kinds), action}
        sentences(rest, emit(ctx, {:may, :you, [choice], [], []}))

      nil ->
        {:ok, optional, after_it} = Optional.read([sentence | rest])
        sentences(after_it, optional(optional, ctx))
    end
  end

  # Duress: "You choose a noncreature, nonland card from it. That player discards that card."
  # Salt Vampire: "You may choose a nonland card from it. If you do, that player exiles that
  # card, then draws a card." Biting-Palm Ninja: "... Exile that card." The card chosen from the hand just revealed or looked at, and
  # what that player does with it: `{:choose_from_hand, player, kind, :discard | :exile}`.
  defp sentences_read(["you " <> choose = sentence, follow | rest], ctx)
       when binary_part(choose, 0, 6) in ["choose", "may ch"] or
              (binary_part(choose, 0, 6) in ["exile ", "may ex"] and byte_size(choose) > 12 and
                 binary_part(choose, byte_size(choose) - 12, 12) == "card from it") do
    # "You may exile a nonland card from it" says the same as choosing it and its player
    # exiling it.
    {choose, follow, rest} =
      case Regex.run(~r/^(may )?exile (an? .+ card from it)$/, choose) do
        [_, may, what] ->
          then = if may == "", do: "", else: "if you do, "
          {"#{may}choose #{what}", then <> "that player exiles that card", [follow | rest]}

        nil ->
          {choose, follow, rest}
      end

    with [_, may, kinds | more] <-
           Regex.run(
             ~r/^(may )?choose an? ?(nonland permanent|(?:non\w+(?:, )?)+|\w+(?: or \w+)?|) ?card from it(?: with mana value (\d+) or less)?( or a card from their graveyard)?$/,
             choose
           ),
         [_, verb | then] <-
           Regex.run(
             ~r/^(?:if you do, )?(?:that player |they )?(discards?|exiles?|reveals the chosen card, puts it on the bottom of their library)(?: that card)?(?:, then (.+))?$/,
             follow
           ),
         true <- may == "" == not String.starts_with?(follow, "if you do, ") do
      kind = hand_kind(kinds)
      [limit, graveyard] = Enum.take(more ++ ["", ""], 2)

      kind =
        case limit do
          "" -> kind
          n -> {kind, {:max_mana_value, String.to_integer(n)}}
        end

      # "... or a card from their graveyard": any card there may be chosen instead, to exile.
      kind = if graveyard == "", do: kind, else: {:or_graveyard, kind}
      if graveyard != "" and verb not in ["exile", "exiles"], do: throw({:unsupported, choose})

      action =
        cond do
          verb in ["discard", "discards"] -> :discard
          # Revealed as it's put there.
          String.starts_with?(verb, "reveals") -> :library_bottom
          true -> :exile
        end

      choice = {:choose_from_hand, ctx.player, kind, action}
      # What the card exiled may be done with is part of what the player chose to do.
      {absorbed, rest} =
        if may == "",
          do: {[], rest},
          else: Enum.split_while(rest, &Regex.match?(@exiled_card_terms, &1))

      inner =
        sentences(Enum.map(then, &("that player " <> &1)) ++ absorbed, %{ctx | effects: []})

      # "If you don't, put two +1/+1 counters on a creature or Vehicle you control."
      {otherwise, rest} =
        case rest do
          ["if you don't, " <> text | rest] when may != "" ->
            {sentences([text], %{inner | effects: []}), rest}

          _ ->
            {%{inner | effects: []}, rest}
        end

      if otherwise.targets != inner.targets, do: throw({:unsupported, "a target if you don't"})
      may_choose = {:may, :you, [choice], inner.effects, otherwise.effects}

      ctx =
        if may == "",
          do: %{inner | effects: ctx.effects ++ [choice | inner.effects]},
          else: %{inner | tokens: otherwise.tokens, effects: ctx.effects ++ [may_choose]}

      sentences(rest, ctx)
    else
      _ -> sentences_plain([sentence, follow | rest], ctx)
    end
  end

  # "Exile the top two cards of your library. Choose one of them. Until the end of your next
  # turn, you may play that card.": the permission is for the one chosen as it resolves
  # (`{:may_play_exiled, n, until, {:chosen, what}, pay, who}`).
  defp sentences_read([choose, permission | rest], %{effects: effects} = ctx)
       when choose in ["choose one of them", "choose one"] and effects != [] do
    with {:exile_top, n, who} when who != :each_player <- List.last(effects),
         {what, until, pay, :you} <- permission(permission) do
      sentences(rest, emit(ctx, {:may_play_exiled, n, until, {:chosen, what}, pay, :you}))
    else
      _ -> throw({:unsupported, "choose one of them"})
    end
  end

  # "Choose an exiled card an opponent owns with a void counter on it. You may play it this turn
  # without paying its mana cost.": any such card, whatever exiled it.
  defp sentences_read(["choose an exiled card " <> which, permission | rest], ctx) do
    with [_, whose, kind] <-
           Regex.run(~r/^(?:(you own|an opponent owns) )?with an? (\w+) counter on it$/, which),
         {what, until, pay, :you} <- permission(permission) do
      owner =
        case whose do
          "" -> []
          "you own" -> [{:owner, :you}]
          _ -> [{:owner, :opponent}]
        end

      cards = {:in_exile, owner ++ [{:counter, counter_kind(kind)}]}
      sentences(rest, emit(ctx, {:may_play_exiled, cards, until, {:chosen, what}, pay, :you}))
    else
      _ -> throw({:unsupported, "choose an exiled card " <> which})
    end
  end

  # "You may cast the exiled card without paying its mana cost [if that spell's mana value
  # is 4 or less]": the card this spell exiled, if it can be cast so.
  defp sentences_read(
         ["you may cast the exiled card without paying its mana cost" <> rest_text | rest],
         ctx
       ) do
    # 202.3b, 712.8: the mana value of the spell it would be, whichever face that is.
    pay =
      case Regex.run(
             ~r/^(?: if that spell's mana value is (\d+) or less| if it's (an? .+))?$/,
             rest_text
           ) do
        [_] -> :free
        [_, n] -> {:max_mana_value, String.to_integer(n), :free}
        [_, "", spell] -> {:fits, spell_filters(spell, rest_text), :free}
        nil -> throw({:unsupported, "you may cast the exiled card" <> rest_text})
      end

    {otherwise, rest} =
      case rest do
        ["if you don't, put that card into your hand" | rest] -> {[{:exiled_to_hand}], rest}
        rest -> {[], rest}
      end

    sentences(rest, emit(ctx, {:may, :you, [{:cast_card, :exiled, pay}], [], otherwise}))
  end

  # "Put the exiled card into your hand if it wasn't cast this way": it's still in exile
  # unless it was cast.
  defp sentences_read(
         ["put the exiled card into your hand if it wasn't cast this way" | rest],
         ctx
       ),
       do: sentences(rest, emit(ctx, {:exiled_to_hand}))

  # "You may repeat this process any number of times": what the spell did so far, again as
  # often as its controller chooses (up to a bound the game ends the loop at).
  defp sentences_read(
         ["you may repeat this process any number of times" | rest],
         %{effects: [_ | _]} = ctx
       ),
       do: sentences(rest, %{ctx | effects: [{:repeat_may, ctx.effects, @repeat_limit}]})

  # "Look at the top card of your library. If it's a creature card, you may reveal it and put
  # it into your hand. If you don't put the card into your hand, you may put it into your
  # graveyard": the card looked at, if it's still there.
  defp sentences_read(
         ["if you don't put the card into your hand, you may put it into your graveyard" | rest],
         %{effects: [_ | _]} = ctx
       ) do
    if Enum.any?(ctx.effects, &match?({:look_top, 1}, &1)),
      do: sentences(rest, emit(ctx, {:may, :you, [{:put_rest, :graveyard}], [], []})),
      else: throw({:unsupported, "if you don't put the card into your hand"})
  end

  # "Look at the top card of your library. You may reveal that card. If an instant or sorcery
  # card is revealed this way, transform ~." (`{:look_top_may_reveal, filters, effects}`: the
  # effects if a card of the kind is revealed.)
  defp sentences_read(
         [
           "look at the top card of your library",
           "you may reveal that card",
           "if a" <> _ = revealed | rest
         ],
         ctx
       ) do
    case Regex.run(~r/^if (an? .+ card) is revealed this way, (.+)$/, revealed) do
      [_, kind, then] ->
        inner = clause(then, %{ctx | effects: []})
        effect = {:look_top_may_reveal, card_filters(kind), inner.effects}
        sentences(rest, %{inner | effects: ctx.effects ++ [effect]})

      nil ->
        throw({:unsupported, revealed})
    end
  end

  # "Defending player reveals the top card of their library. If it's a land card, that player
  # puts it into their hand." (`{:reveal_top_if, kind, :hand, who}`: revealed, it stays on top
  # if it isn't one.) 506.2: the defending player is the opponent.
  defp sentences_read(
         [
           "defending player reveals the top card of their library",
           "if it's a land card, that player puts it into their hand" | rest
         ],
         ctx
       ),
       do: sentences(rest, emit(ctx, {:reveal_top_if, :land, :hand, :each_opponent}))

  # "Reveal the top card of your library and put that card into your hand": "its mana value"
  # after it is that card's.
  defp sentences_read([reveal | rest], ctx)
       when reveal in [
              "reveal the top card of your library and put that card into your hand",
              "reveal the top card of your library and put it into your hand"
            ],
       do: sentences(rest, emit(%{ctx | it: :revealed}, {:reveal_top_to_hand}))

  # 601.3e, 305.2: "Until end of turn, you may play lands and cast spells from your
  # graveyard": any card there, as often as they like, this turn.
  defp sentences_read(
         ["until end of turn, you may play lands and cast spells from your graveyard" | rest],
         ctx
       ),
       do: sentences(rest, emit(ctx, {:may_play_from_graveyard}))

  # "For as long as they remain exiled, you may play them if you control a Wizard": a
  # permission that holds only while the condition does (`{:while, condition}`).
  # "For as long as it remains exiled, you may cast it if it's a creature spell": a permission for
  # such a card only.
  defp sentences_read(
         ["for as long as it remains exiled, you may cast it if it's a " <> type | rest],
         ctx
       ) do
    type = known(@types, String.replace_suffix(type, " spell", ""), "card type")
    allowed = {:may_play_exiled, 1, :exiled, :cast, :mana_cost, :you}
    sentences(rest, emit(ctx, {:if, {:exiled_is, type}, [allowed], []}))
  end

  defp sentences_read(["for as long as they remain exiled, " <> _ = sentence | rest], ctx) do
    with [_, given, condition] <- Regex.run(~r/^(.+) if (.+)$/, sentence),
         {what, :exiled, pay, :you} <- permission(given),
         {:ok, condition} <- Conditions.read(condition) do
      term = {:may_play_exiled, :this_way, {:while, condition}, what, pay, :you}
      sentences(rest, emit(ctx, term))
    else
      _ -> throw({:unsupported, sentence})
    end
  end

  # "Each player exiles cards from the top of their library until they exile a nonland card."
  # (`{:exile_top_until, kind, who}`.) "You may cast any number of spells from among the
  # nonland cards exiled this way without paying their mana costs", "you may cast a spell from
  # among cards exiled this way ...": as it resolves (608.2g), one after another
  # (`{:cast_among, kind, how many, pay}`).
  defp sentences_read(["you may cast " <> cast = sentence | rest], ctx)
       when binary_part(cast, 0, 6) in ["a spel", "any nu", "a crea", "up to "] do
    case Regex.run(
           ~r/^(an?|any number of|up to \w+) ((?:[\w\/ ]+ )?spells?)(?: with total mana value (\d+) or less)? from (.+?)(?: with mana value less than or equal to (.+))? without paying (?:its|their) mana costs?$/,
           cast
         ) do
      [_, many, spells, total, from | most] ->
        n =
          case many do
            "up to " <> n -> number(n)
            "any number of" -> :any
            _ -> 1
          end

        pay =
          case spell_filters(spells, sentence) do
            [] -> :free
            filters -> {:fits, filters, :free}
          end

        pay = if total == "", do: pay, else: {:total_mana_value, String.to_integer(total), pay}

        # "With mana value less than or equal to that damage": an amount, worked out as the
        # effect resolves.
        pay =
          case Enum.at(most, 0, "") do
            "" -> pay
            "that damage" when ctx.event_amount -> {:max_mana_value, {:amount, :event}, pay}
            "X" -> {:max_mana_value, {:amount, :x}, pay}
            q -> {:max_mana_value, {:amount, amount(q)}, pay}
          end

        sentences(rest, emit(ctx, {:cast_among, cast_from(from, sentence), n, pay}))

      nil ->
        permitted_sentences([sentence | rest], ctx)
    end
  end

  # "You may cast the exiled nonland card until end of turn and mana of any type can be spent
  # to cast that spell."
  defp sentences_read(
         [
           "you may cast the exiled nonland card until end of turn and mana of any type can be spent to cast that spell"
           | rest
         ],
         ctx
       ),
       do:
         sentences(
           rest,
           emit(
             ctx,
             {:may_play_exiled, {:this_way, :nonland}, :this_turn, :cast, :any_type, :you}
           )
         )

  # 305.2: "You may play an additional land this turn."
  defp sentences_read(["you may play an additional land this turn" | rest], ctx),
    do: sentences(rest, emit(ctx, {:extra_land_plays, 1, :you}))

  # 607.2a, 608.2g: "You may play the exiled card without paying its mana cost [if ...]": the
  # card its source exiled, as the ability resolves; a land only if they could play one.
  defp sentences_read(
         ["you may play the exiled card without paying its mana cost" <> condition | rest],
         ctx
       ) do
    may = {:may, :you, [{:play_exiled, :free}], [], []}

    case condition do
      "" -> sentences(rest, emit(ctx, may))
      " if " <> text -> sentences(rest, emit(ctx, {:if, condition(text), [may], []}))
      _ -> throw({:unsupported, "you may play the exiled card" <> condition})
    end
  end

  # 601.3e: "Until your next turn, you may cast sorcery spells as though they had flash."
  defp sentences_read(["until your next turn, you may cast " <> spells = text | rest], ctx) do
    case as_with_flash("you may cast " <> spells) do
      nil -> throw({:unsupported, text})
      kinds -> sentences(rest, emit(ctx, {:cast_with_flash, kinds, :your_next_turn}))
    end
  end

  defp sentences_read([permission | _] = all, ctx)
       when binary_part(permission, 0, 6) in ["you ma", "until ", "during", "for as"],
       do: permitted_sentences(all, ctx)

  # A permission to play or cast the cards just exiled (601.3e, 305.2): "Exile the top two
  # cards of your library. Until the end of your next turn, you may play those cards." "You
  # may play that card this turn", "you may cast it until your next end step", "you may cast
  # that card for as long as it remains exiled, and mana of any type can be spent to cast
  # that spell" (609.4b), "for as long as that card remains exiled, its owner may cast it".
  # Not an optional action: `{:may_play_exiled, n, until, what, pay, who}`, for the last `n`
  # cards exiled, `pay` `:any_type` or `:mana_cost`, `who` `:you` or `:owner`.
  # "A spell cast this way costs {2} more to cast": the permission just given.
  defp sentences_read(["a spell cast this way costs " <> cost | rest], ctx) do
    with [_, n] <- Regex.run(~r/^\{(\d+)\} more to cast$/, cost),
         {:may_play_exiled, count, until, what, :mana_cost, who} <- List.last(ctx.effects) do
      effects =
        List.replace_at(
          ctx.effects,
          -1,
          {:may_play_exiled, count, until, what, {:more, String.to_integer(n)}, who}
        )

      sentences(rest, %{ctx | effects: effects})
    else
      _ -> throw({:unsupported, "a spell cast this way costs " <> cost})
    end
  end

  # "You may [action]. If you do, ... If you don't, ...", read by
  # `Doppelgang.Oracle.Optional`: one optional action, its controller's choice as it
  # resolves (608.2c-d).
  # "~ deals damage equal to ... to up to one target creature unless that creature's controller
  # has ~ deal that much damage to them": the target's controller may take it instead
  # (`{:may, {:controller_of, target}, ...}`); with no target there's nobody to choose.
  @to_them_instead " unless that creature's controller has ~ deal that much damage to them"
  defp sentences_read([sentence | rest], ctx)
       when byte_size(sentence) > byte_size(@to_them_instead) and
              binary_part(
                sentence,
                byte_size(sentence) - byte_size(@to_them_instead),
                byte_size(@to_them_instead)
              ) == @to_them_instead do
    said = String.replace_suffix(sentence, @to_them_instead, "")
    inner = sentences([said], %{ctx | effects: []})

    instead = fn
      [{:damage, amount, i} = to_it] when is_integer(i) ->
        controller = {:controller_of, i}
        [{:may, controller, [{:damage, amount, controller}], [], [to_it]}]

      _ ->
        throw({:unsupported, sentence})
    end

    effects =
      case inner.effects do
        # "When you do, ...": of a reflexive triggered ability (603.12).
        [{:reflexive, %{effects: effects} = ability}] ->
          [{:reflexive, %{ability | effects: instead.(effects)}}]

        effects ->
          instead.(effects)
      end

    sentences(rest, %{inner | effects: ctx.effects ++ effects})
  end

  defp sentences_read(["you may " <> _ | _] = all, ctx) do
    {:ok, optional, after_it} = Optional.read(all)
    sentences(after_it, optional(optional, ctx))
  end

  # 701.6a, 614.1a: "Counter target spell [unless its controller pays {3}]. If that spell is
  # countered this way, exile it instead of putting it into its owner's graveyard, then ...",
  # "put it into its owner's hand instead of into that player's graveyard": where the spell
  # goes, the last field of the counter (`{:counter, i, to}`). "It" after an exile is the
  # card exiled.
  defp sentences_read(
         ["if that spell is countered this way, " <> instead | rest],
         %{effects: [_ | _] = effects} = ctx
       ) do
    with [_, where, then, _] <- Regex.run(@countered_instead, instead),
         to when to != nil <- countered_to(where),
         countered when countered != nil <- countered_into(List.last(effects), to) do
      it = if to == :exile, do: :exiled, else: ctx.it
      ctx = %{ctx | effects: List.replace_at(effects, -1, countered), it: it}
      sentences(if(then == "", do: rest, else: [then | rest]), ctx)
    else
      _ -> throw({:unsupported, "if that spell is countered this way, " <> instead})
    end
  end

  defp sentences_read([<<"any opponent may ", _::binary>> | _] = all, ctx),
    do: sentences_optional(all, ctx)

  # "That creature's controller may have ~ deal 1 damage to it": the controller of the target
  # chooses (`{:may, {:controller_of, target}, action, then, otherwise}`).
  defp sentences_read(["that creature's controller may have " <> action | rest], %{it: i} = ctx)
       when is_integer(i) do
    done =
      sentences_plain([String.replace(action, "~ deal ", "~ deals ")], %{ctx | effects: []})

    sentences(rest, %{
      done
      | effects: ctx.effects ++ [{:may, {:controller_of, i}, done.effects, [], []}]
    })
  end

  defp sentences_read([<<"that creature's controller may ", _::binary>> | _] = all, ctx),
    do: sentences_optional(all, ctx)

  # "Destroy target artifact an opponent controls. That player may search their library ...":
  # its controller.
  defp sentences_read(["that player may " <> text | rest], %{it: i, player: player} = ctx)
       when is_integer(i) and player in [nil, :each_opponent],
       do: sentences_optional(["its controller may " <> text | rest], ctx)

  defp sentences_read([<<"its controller may ", _::binary>> | _] = all, ctx),
    do: sentences_optional(all, ctx)

  # "Look at that many cards from the top of your library": as many as the trigger's event
  # counts, what's done with them following (`{:look_top, n}`).
  defp sentences_read(
         ["look at that many cards from the top of your library" | rest],
         %{event_amount: true} = ctx
       ),
       do: sentences(rest, emit(ctx, {:look_top, {:amount, :event}}))

  # "Look at the top four cards of your library. Put one of them into your hand and the
  # rest ...", or "You may reveal a land card from among them and put it into your hand.
  # Put the rest on the bottom of your library in a random order."
  #
  # Otherwise looking at the top cards is its own instruction, `{:look_top, n}`, and what's
  # done with them follows: "You may put a creature card ... from among them onto the
  # battlefield. Put the rest on the bottom of your library in a random order." "If it's a
  # land card, you may put it onto the battlefield. If you don't put the card onto the
  # battlefield, put it into your hand."
  #
  # "Look at the top three cards of that player's library, exile one of them face down, then
  # put the rest into their graveyard": another player's library, its cards chosen by the
  # effect's controller. `{:dig, n, filter, take, into, to, who}`: whose library (`who`, as
  # for other effects), the cards taken going `into` the hand or exile, the rest `to`.
  # "Look at the top five cards of your library and separate
  # them into a face-down pile and a face-up pile. An opponent chooses one of those piles.
  # Put that pile into your hand and the other into your graveyard."
  defp sentences_read(
         [
           "look at the top " <> top = look,
           "an opponent chooses one of those piles",
           "put that pile into your hand and the other into your graveyard" | rest
         ],
         ctx
       ) do
    case Regex.run(
           ~r/^#{@number} cards of your library and separate them into a face-down pile and a face-up pile$/,
           top
         ) do
      [_, n] -> sentences(rest, emit(ctx, {:separate_piles, number(n)}))
      nil -> throw({:unsupported, look})
    end
  end

  # "Look at the top three cards of your library. Put one of those cards into your hand, one
  # into your graveyard, and one on the bottom of your library.": one taken of the three, then
  # one of the two left, the last to the bottom (two `:dig`s).
  defp sentences_read(
         [
           "look at the top three cards of your library",
           "put one of those cards into your hand, one into your graveyard, and one on the bottom of your library"
           | rest
         ],
         ctx
       ) do
    ctx =
      ctx
      |> emit({:dig, 3, nil, {1, 1}, :hand, :library, :you})
      |> emit({:dig, 2, nil, {1, 1}, :graveyard, :bottom, :you})

    sentences(rest, ctx)
  end

  # 701.x: "Reveal the top five cards of your library. An opponent separates those cards into
  # two piles. Put one pile into your hand and the other into your graveyard.": piles all can
  # see, made by the opponent (`{:separate_piles, n, :opponent}`) and chosen by you.
  defp sentences_read(
         [
           "reveal the top " <> top = reveal,
           "an opponent separates those cards into two piles",
           "put one pile into your hand and the other into your graveyard" | rest
         ],
         ctx
       ) do
    case Regex.run(~r/^#{@number} cards of your library$/, top) do
      [_, n] -> sentences(rest, emit(ctx, {:separate_piles, number(n), :opponent}))
      nil -> throw({:unsupported, reveal})
    end
  end

  # "Reveal the top five cards of your library and separate them into two piles. An opponent
  # chooses one of those piles. ...": made by you and chosen by the opponent.
  defp sentences_read(
         [
           "reveal the top " <> top = reveal,
           "an opponent chooses one of those piles",
           "put that pile into your hand and the other into your graveyard" | rest
         ],
         ctx
       ) do
    case Regex.run(~r/^#{@number} cards of your library and separate them into two piles$/, top) do
      [_, n] -> sentences(rest, emit(ctx, {:separate_piles, number(n), :you}))
      nil -> throw({:unsupported, reveal})
    end
  end

  # (Another player's top card is only seen, if nothing's done with it.)
  defp sentences_read(["look at the top card of target " <> _ | rest] = all, ctx)
       when rest == [] or
              hd(rest) != "you may put that card on the bottom of that player's library",
       do: sentences_plain(all, ctx)

  # "Reveal the top seven cards of your library" is the same, everyone seeing them
  # (`{:look_top, n, :revealed}`).
  defp sentences_read(["look at the top " <> _ = look | rest], ctx) do
    {look, rest} =
      case Regex.run(~r/^(.+? library)(?:, then|,| and) (.+)$/, look) do
        [_, look, put] -> {look, [put | rest]}
        nil -> {look, rest}
      end

    {put, rest} = if rest == [], do: throw({:unsupported, look}), else: {hd(rest), tl(rest)}

    {n, who, whose} =
      case Regex.run(
             ~r/^look at the top (?:card|#{@number} cards) of (your|that player's|target player's|target opponent's) library$/,
             look
           ) do
        [_, "", who] -> {1, String.trim_trailing(who, "'s"), who}
        [_, n, who] -> {number(n), String.trim_trailing(who, "'s"), who}
        _ -> throw({:unsupported, look})
      end

    {who, ctx} =
      case who do
        "your" ->
          {:you, ctx}

        "that player" ->
          case who({:ref, :that_player}, ctx, look) do
            {:ok, who, _} -> {who, ctx}
            :error -> throw({:unsupported, look})
          end

        target ->
          player(target, ctx)
      end

    case dig(put, rest) do
      # "You may put that card on the bottom of that player's library": the one card.
      _
      when n == 1 and whose != "your" and
             put == "you may put that card on the bottom of that player's library" ->
        sentences(rest, emit(ctx, {:dig, 1, nil, {0, 1}, :library_bottom, :library, who}))

      # "... and exile them face down" (406.3), having looked at them.
      _ when put == "exile them face down" ->
        ctx = emit(ctx, {:exiling_face_down, :you})
        sentences(rest, emit(ctx, {:exile_top, n, who}))

      {take, into, filter, to, rest} when n > 1 ->
        exiling? = into == :exile or match?({:exile, _}, into)
        ctx = if exiling?, do: emit(ctx, {:exiling_face_down, :you}), else: ctx
        sentences(rest, emit(ctx, {:dig, n, filter, take, into, to, who}))

      _ when who == :you ->
        sentences([put | rest], emit(ctx, {:look_top, n}))

      _ ->
        throw({:unsupported, look})
    end
  end

  # "Reveal the top five cards of your library. Put one of them into your hand. Then choose an
  # opponent. They put one on the bottom of your library. Then you put one into your hand. ...
  # Put the other into your hand.": the revealed cards taken in turns, each by who is said, to
  # where is said (`{:picks, [{:you | :opponent, :hand | :library_bottom}]}`).
  defp sentences_read(
         ["reveal the top " <> top, "put one of them into your hand" = first | rest],
         ctx
       ) do
    {picks, rest} =
      Enum.split_while(
        rest,
        &(&1 =~ ~r/^(?:then )?(?:choose an opponent|(?:you |they )?put (?:one|the other) )/)
      )

    steps =
      for pick <- [first | picks], pick != "then choose an opponent" do
        case Regex.run(
               ~r/^(?:then )?(you |they )?put (?:one(?: of them)?|the other) (into your hand|on the bottom of your library)$/,
               pick
             ) do
          [_, who, to] ->
            {if(who == "they ", do: :opponent, else: :you),
             if(to == "into your hand", do: :hand, else: :library_bottom)}

          nil ->
            throw({:unsupported, pick})
        end
      end

    case Regex.run(~r/^#{@number} cards of your library$/, top) do
      [_, n] when length(steps) > 1 ->
        if number(n) != length(steps), do: throw({:unsupported, first})
        sentences(rest, ctx |> emit({:look_top, number(n), :revealed}) |> emit({:picks, steps}))

      _ ->
        throw({:unsupported, "reveal the top " <> top})
    end
  end

  # "Reveal the top seven cards of your library. Put any number of creature and/or land cards
  # from among them into your hand and the rest on the bottom ...", "For each card type, you
  # may put a card of that type from among the revealed cards into your hand".
  defp sentences_read(["reveal the top " <> top, put | rest], ctx)
       when binary_part(put, 0, 4) in ["put ", "for "] do
    with [_, n] <- Regex.run(~r/^#{@number} cards of your library$/, top),
         true <- String.contains?(put, " from among ") do
      sentences([put | rest], emit(ctx, {:look_top, number(n), :revealed}))
    else
      _ -> sentences_plain(["reveal the top " <> top, put | rest], ctx)
    end
  end

  # "Search your library and graveyard for five cards and exile the rest. Put the chosen cards
  # on top of your library in any order."
  defp sentences_read(
         [
           "search your library and graveyard for " <> search,
           "put the chosen cards on top of your library in any order" | rest
         ],
         ctx
       ) do
    case Regex.run(~r/^#{@number} cards and exile the rest$/, search) do
      [_, n] ->
        sentences(rest, ctx |> emit({:search_keep, number(n)}) |> emit({:put_rest, :top}))

      nil ->
        throw({:unsupported, "search your library and graveyard for " <> search})
    end
  end

  # "Target opponent exiles the top card of their library, a card at random from their
  # graveyard, and a card at random from their hand."
  defp sentences_read(
         [
           "target opponent exiles the top card of their library, a card at random from their graveyard, and a card at random from their hand"
           | rest
         ],
         ctx
       ) do
    {who, ctx} = player("target opponent", ctx)

    sentences(
      rest,
      ctx
      |> emit({:exile_top, 1, who})
      |> emit({:exile_random, :graveyard, who})
      |> emit({:exile_random, :hand, who})
    )
  end

  # Oath of Druids: "That player chooses target player who controls more creatures than they do
  # and is their opponent. The first player may reveal cards from the top of their library until
  # they reveal a creature card. If the first player does, that player puts that card onto the
  # battlefield and all other cards revealed this way into their graveyard." (The first player
  # is the one whose step it is. With two players there's at most one such target, so it
  # doesn't matter who chooses it.)
  defp sentences_read(
         [
           "that player chooses target player who controls more " <> more,
           "the first player may reveal cards from the top of their library until they reveal " <>
             until,
           "if the first player does, that player puts that card onto the battlefield and all other cards revealed this way into their graveyard"
           | rest
         ],
         %{player: :event_player} = ctx
       ) do
    with [_, what] <- Regex.run(~r/^(\w+) than they do and is their opponent$/, more),
         {:ok, object} <- Object.read(what),
         {:ok, requirement} <- Object.requirement(object),
         [_, type] <- Regex.run(~r/^an? (\w+) card$/, until) do
      kind = known(@types, type, "card type")
      reveal = {:reveal_until, kind, {:battlefield, :graveyard}, :event_player}

      ctx = %{ctx | targets: ctx.targets ++ [{:opponent_with_more, requirement}]}
      sentences(rest, emit(ctx, {:may, :event_player, [reveal], [], []}))
    else
      _ -> throw({:unsupported, "that player chooses target player who controls more " <> more})
    end
  end

  # "Reveal the top two cards of your library. An opponent chooses one of them. Put that card into
  # your hand and exile the other with a silver counter on it."
  defp sentences_read(
         [
           "reveal the top " <> top,
           "an opponent chooses one of them",
           "put that card into your hand and exile the other with a " <> counter | rest
         ],
         ctx
       ) do
    with [_, n] <- Regex.run(~r/^#{@number} cards of your library$/, top),
         [_, kind] <- Regex.run(~r/^(\w+) counter on it$/, counter) do
      sentences(
        rest,
        ctx
        |> emit({:look_top, number(n), :revealed})
        |> emit({:opponent_picks, counter_kind(kind)})
      )
    else
      _ -> throw({:unsupported, "an opponent chooses one of them"})
    end
  end

  # 205.2a: one card for each card type, a card already taken for one type being gone for the
  # others.
  defp sentences_read(
         [
           "for each card type, you may put a card of that type from among the revealed cards into your hand"
           | rest
         ],
         %{effects: [_ | _]} = ctx
       ) do
    unless looked?(ctx), do: throw({:unsupported, "the revealed cards"})

    sentences(
      rest,
      Enum.reduce(Enum.sort(@type_atoms), ctx, fn type, ctx ->
        emit(ctx, {:put_from_among, [type], {0, 1}, :hand})
      end)
    )
  end

  # "Put two of them into your hand, put one of them on the bottom of your library, and exile
  # one of them", of the cards looked at; "Put any number of ... from among them into your
  # hand and the rest on the bottom ...": each place in turn.
  defp sentences_read(["put " <> what = put | rest], %{effects: [_ | _]} = ctx)
       when binary_part(what, 0, 4) != "the " do
    places = if looked?(ctx), do: Enum.map(String.split(put, ~r/,(?: and)? /), &place/1), else: []

    cond do
      places != [] and Enum.all?(places) ->
        sentences(rest, Enum.reduce(places, ctx, &emit(&2, &1)))

      match = looked?(ctx) && Regex.run(~r/^(put .+ from among them .+?) and the rest (.+)$/, put) ->
        [_, some, others] = match
        sentences([some, "put the rest " <> others | rest], ctx)

      put == "put them back in any order" and looked?(ctx) ->
        sentences(rest, emit(ctx, {:put_rest, :top}))

      true ->
        plain_sentence([put | rest], ctx)
    end
  end

  # "If it's a land card, you may put it onto the battlefield": the one card looked at.
  defp sentences_read(["if it's " <> kind | rest], %{effects: effects} = ctx)
       when effects != [] do
    with {:look_top, 1} <- List.last(effects),
         [_, type, put] <-
           Regex.run(
             ~r/^an? (\w+(?: or \w+)?) card, you may (?:reveal it and )?put it (.+)$/,
             kind
           ) do
      sentences(["you may put a #{type} card from among them #{put}" | rest], ctx)
    else
      _ -> sentences_plain(["if it's " <> kind | rest], ctx)
    end
  end

  # "Put the rest on the bottom of your library in a random order"; "if you don't put the
  # card onto the battlefield, put it into your hand": the cards looked at that are still
  # there.
  defp sentences_read([rest_of_them | rest], %{effects: [_ | _]} = ctx)
       when binary_part(rest_of_them, 0, 12) in ["put the rest", "if you don't"] do
    looked? = looked?(ctx)

    case Regex.run(
           ~r/^(?:put the rest|if you don't put the card (?:onto the battlefield|into your hand), put it) (on the bottom of your library in (?:a random|any) order|into your hand|into your graveyard)$/,
           String.replace(rest_of_them, "the rest of the cards", "the rest")
         ) do
      [_, to] when looked? ->
        to =
          %{
            "on the bottom of your library in a random order" => :bottom_random,
            "on the bottom of your library in any order" => :bottom,
            "into your hand" => :hand,
            "into your graveyard" => :graveyard
          }[to]

        sentences(rest, emit(ctx, {:put_rest, to}))

      _ ->
        sentences_plain([rest_of_them | rest], ctx)
    end
  end

  # "Reveal the top four cards of your library. You may put a permanent card from among
  # them into your hand. Put the rest into your graveyard." "Reveal the top X cards of your
  # library. You may put any number of permanent cards with mana value X or less from among
  # them onto the battlefield. Then put all cards revealed this way that weren't put onto
  # the battlefield into your graveyard."
  defp sentences_read(
         [
           "reveal the top " <> top,
           "you may put " <> put,
           rest_of_them | rest
         ],
         ctx
       )
       when rest_of_them in [
              "put the rest into your graveyard",
              "then put all cards revealed this way that weren't put onto the battlefield into your graveyard"
            ] do
    with [_, n] <- Regex.run(~r/^#{@number} cards of your library$/, top),
         {_, _, {take, type, max_mana_value, into}} <- {:put, n, reveal_put(put)} do
      types = %{"permanent" => :permanent, "land" => :land, "creature" => :creature}
      filter = %{type: known(types, type, "card type"), max_power: nil}

      filter =
        if max_mana_value, do: Map.put(filter, :max_mana_value, max_mana_value), else: filter

      sentences(rest, emit(ctx, {:dig, number(n), filter, take, into, :graveyard, :you}))
    else
      # "... onto the battlefield tapped": as any of the cards looked at is put somewhere.
      {:put, n, nil} ->
        looked = emit(ctx, {:look_top, number(n), :revealed})
        sentences(["you may put " <> put, "put the rest into your graveyard" | rest], looked)

      _ ->
        throw({:unsupported, top})
    end
  end

  # "Choose a creature type. Draw a card for each permanent you control of that type.": the
  # type is chosen as it resolves, and stands for `:chosen` in the effect after it.
  defp sentences_read(["choose a creature type", follow | rest], ctx) do
    inner = sentences([follow], %{ctx | effects: []})

    case inner.effects do
      [effect] ->
        sentences(rest, %{
          inner
          | effects: ctx.effects ++ [{:choose_kind, :creature_type, effect}]
        })

      _ ->
        throw({:unsupported, follow})
    end
  end

  # "Choose creature or land. Reveal the top four cards of your library. Put all cards of
  # the chosen type revealed this way into your hand and the rest into your graveyard."
  # 702.85a's words on a permanent: "Exile cards from the top of your library until you exile
  # a legendary nonland card with lesser mana value. You may cast that card without paying its
  # mana cost. Put the rest on the bottom of your library in a random order.": lesser than
  # the spell's whose casting triggered it (`{:cascade, filters, than}`).
  defp sentences_read(
         [
           "exile cards from the top of your library until you exile " <> kind,
           "you may cast that card without paying its mana cost",
           "put the rest on the bottom of your library in a random order" | rest
         ],
         %{it: it} = ctx
       )
       when it in [nil, :subject] do
    case String.split(kind, " with lesser mana value") do
      [kind, ""] ->
        sentences(rest, emit(ctx, {:cascade, card_filters(kind), {:mana_value, :subject}}))

      _ ->
        throw({:unsupported, kind})
    end
  end

  # "Choose a card name. Search target opponent's graveyard, hand, and library for up to four cards
  # with that name and exile them. Then that player shuffles."
  defp sentences_read(
         [
           "choose a card name",
           "search target opponent's graveyard, hand, and library for up to four cards with that name and exile them",
           "then that player shuffles" | rest
         ],
         ctx
       ) do
    i = length(ctx.targets)
    ctx = %{ctx | targets: ctx.targets ++ [:opponent]}
    exile = {:exile_named, :chosen, i}
    sentences(rest, emit(ctx, {:choose_kind, {:card_names, :any}, exile}))
  end

  # "Choose land or nonland. Reveal cards from the top of your library until you reveal a
  # card of the chosen kind. Put that card into your hand and the rest on the bottom of
  # your library in a random order." The choice is made as it resolves.
  # "Choose a nonland card name, then reveal the top four cards of your library. Put all cards
  # with the chosen name from among them into your hand and the rest into your graveyard."
  defp sentences_read(["choose a nonland card name, then " <> reveal, put | rest], ctx),
    do: sentences(["choose a nonland card name", reveal, put | rest], ctx)

  defp sentences_read(["choose " <> kinds, reveal, put | rest], ctx)
       when kinds in ["creature or land", "land or nonland", "a nonland card name"] do
    kinds =
      case kinds do
        "creature or land" -> [:creature, :land]
        "land or nonland" -> [:land, :nonland]
        "a nonland card name" -> {:card_names, :nonland}
      end

    put =
      if put ==
           "put all cards with the chosen name from among them into your hand and the rest into your graveyard",
         do:
           "put all cards of the chosen type revealed this way into your hand and the rest into your graveyard",
         else: put

    then =
      case {reveal, put} do
        {"reveal the top " <> top,
         "put all cards of the chosen type revealed this way into your hand and the rest into your graveyard"} ->
          [_, n] = Regex.run(~r/^#{@number} cards of your library$/, top)
          {:reveal_take_all, number(n), :chosen}

        {"reveal cards from the top of your library until you reveal a card of the chosen kind",
         "put that card into your hand and the rest on the bottom of your library in a random order"} ->
          {:reveal_until, :chosen}

        _ ->
          throw({:unsupported, reveal})
      end

    sentences(rest, emit(ctx, {:choose_kind, kinds, then}))
  end

  # "Reveal cards from the top of your library until you reveal a creature card. Put that card
  # into your hand and the rest on the bottom of your library in a random order."
  # "... until you reveal a land card. Put that card onto the battlefield tapped and the rest
  # on the bottom ..." (`{:reveal_until, kind, {:battlefield_tapped, :bottom_random}, :you}`).
  # The kind: a card type, "an Elf or Elemental card" (either subtype).
  defp sentences_read(
         [
           "reveal cards from the top of your library until you reveal " <> reveal,
           "put that card " <> put | rest
         ],
         ctx
       )
       when put in [
              "into your hand and the rest on the bottom of your library in a random order",
              "onto the battlefield tapped and the rest on the bottom of your library in a random order"
            ] do
    reveal = String.replace(reveal, ~r/^an? /, "")

    kind =
      case String.split(reveal, " card that shares a creature type with it") do
        [type, ""] ->
          {known(@types, type, "card type"), [{:shares_type_with, :subject}]}

        _ ->
          names = reveal |> String.replace_suffix(" card", "") |> String.split(" or ")

          case for name <- names, do: {name, @subtypes[String.downcase(name)]} do
            [{type, nil}] ->
              known(@types, type, "card type")

            # "An instant or sorcery card".
            [{a, nil}, {b, nil}] ->
              {:any_of, [known(@types, a, "card type"), known(@types, b, "card type")]}

            [{_, subtype}] when subtype != nil ->
              {:subtype, subtype}

            several ->
              {:any_of,
               for({name, s} <- several, do: {:subtype, s || throw({:unsupported, name})})}
          end
      end

    if String.starts_with?(put, "into your hand"),
      do: sentences(rest, emit(ctx, {:reveal_until, kind})),
      else:
        sentences(
          rest,
          emit(ctx, {:reveal_until, kind, {:battlefield_tapped, :bottom_random}, :you})
        )
  end

  # "... until you reveal a nonland card with mana value 3 or less. You may cast that card
  # without paying its mana cost. Put all revealed cards not cast this way on the bottom of
  # your library in a random order." (`{:reveal_until, kind, {:cast_free, :bottom_random}, :you}`)
  defp sentences_read(
         [
           "reveal cards from the top of your library until you reveal " <> reveal,
           "you may cast that card without paying its mana cost",
           "put all revealed cards not cast this way on the bottom of your library in a random order"
           | rest
         ],
         ctx
       ) do
    kind =
      case Regex.run(~r/^an? (\w+) card(?: with mana value (\d+) or less)?$/, reveal) do
        [_, "nonland"] ->
          :nonland

        [_, type] ->
          known(@types, type, "card type")

        [_, "nonland", n] ->
          {:nonland, [{:max_mana_value, String.to_integer(n)}]}

        [_, type, n] ->
          {known(@types, type, "card type"), [{:max_mana_value, String.to_integer(n)}]}

        nil ->
          throw({:unsupported, reveal})
      end

    sentences(rest, emit(ctx, {:reveal_until, kind, {:cast_free, :bottom_random}, :you}))
  end

  # "... until you reveal a creature or planeswalker card. Put that card onto the battlefield and
  # the rest on the bottom of your library in a random order."
  defp sentences_read(
         [
           "reveal cards from the top of your library until you reveal " <> reveal,
           "put that card onto the battlefield and the rest on the bottom of your library in a random order"
           | rest
         ],
         ctx
       ) do
    [_, types] = Regex.run(~r/^an? (.+) card$/, reveal) || throw({:unsupported, reveal})
    kinds = for t <- String.split(types, " or "), do: known(@types, t, "card type")
    kind = if match?([_], kinds), do: hd(kinds), else: {:any_of, kinds}
    to = {:battlefield, :bottom_random}
    sentences(rest, emit(ctx, {:reveal_until, kind, to, :you}))
  end

  # "Each opponent reveals cards from the top of their library until they reveal a land card,
  # then puts those cards into their graveyard." (701.20)
  defp sentences_read(
         ["each opponent reveals cards from the top of their library " <> _ = s | rest],
         ctx
       ),
       do: reveal_until_graveyard(s, rest, ctx)

  defp sentences_read(
         ["you reveal cards from the top of your library until you reveal " <> _ = s | rest],
         ctx
       ),
       do: reveal_until_graveyard(s, rest, ctx)

  # Will of the council (Custodi Squire): "starting with you, each player votes for an
  # artifact, creature, or enchantment card in your graveyard. Return each card with the
  # most votes or tied for most votes to your hand."
  defp sentences_read(
         [
           "starting with you, each player votes for " <> vote,
           "return each card with the most votes or tied for most votes to your hand" | rest
         ],
         ctx
       ) do
    case Regex.run(~r/^an? ([\w, ]+?) card in your graveyard$/, vote) do
      [_, types] ->
        types =
          for t <- String.split(types, ~r/,? or |, /),
              do: known(@card_types, t, "card type")

        sentences(rest, emit(ctx, {:vote_return, types}))

      nil ->
        throw({:unsupported, vote})
    end
  end

  # "Separate all permanents target player controls into two piles. That player sacrifices all
  # permanents in the pile of their choice." (701.x: this ability's controller separates.)
  defp sentences_read(
         [
           "separate all permanents target player controls into two piles",
           "that player sacrifices all permanents in the pile of their choice" | rest
         ],
         ctx
       ) do
    {who, ctx} = player("target player", ctx)
    sentences(rest, emit(ctx, {:sacrifice_pile, who}))
  end

  # "Starting with you, each player votes for a nonland permanent you don't control. Exile each
  # permanent with the most votes or tied for most votes."
  defp sentences_read(
         [
           "starting with you, each player votes for " <> vote,
           "exile each permanent with the most votes or tied for most votes" | rest
         ],
         ctx
       ) do
    sentences(rest, emit(ctx, {:vote_for, requirement(vote, [:a]), {:exile, :each}}))
  end

  # 707.10c: "That player may copy this spell and may choose a new target for that copy": the
  # copy is theirs (`{:by, who, effect}`, what a player does as if it were their effect).
  defp sentences_read(
         ["that player may copy ~ and may choose a new target for " <> copy | rest],
         ctx
       )
       when copy in ["the copy", "that copy"] and ctx.player != nil do
    copy = {:by, ctx.player, {:copy_spell, :this, 1}}
    sentences(rest, emit(ctx, {:may, ctx.player, [copy], [], []}))
  end

  # Chain Lightning: "Then that player or that permanent's controller may pay {R}{R}. If
  # the player does, they may copy this spell and may choose a new target for that copy."
  defp sentences_read(
         [
           "then that player or that permanent's controller may pay " <> cost,
           "if the player does, they may copy ~ and may choose a new target for that copy"
           | rest
         ],
         ctx
       ) do
    case List.last(ctx.effects) do
      {:damage, _, i} when is_integer(i) ->
        sentences(rest, emit(ctx, {:chain_copy, i, mana_cost(cost)}))

      _ ->
        throw({:unsupported, "then that player or that permanent's controller may pay " <> cost})
    end
  end

  # Coiling Oracle.
  # "Scry 1, then reveal the top card of your library. If it's a land card, ...": the
  # sentences after are about the card revealed, so the reveal is read with them.
  defp sentences_read([first, "if it's a land card, " <> _ = second | rest], ctx)
       when byte_size(first) > 42 and
              binary_part(first, byte_size(first) - 42, 42) ==
                ", then reveal the top card of your library" do
    before = binary_part(first, 0, byte_size(first) - 42)
    ctx = sentences([before], ctx)
    sentences(["reveal the top card of your library", second | rest], ctx)
  end

  # "... If it's a land card, put it onto the battlefield tapped. Otherwise, draw a card."
  defp sentences_read(
         [
           "reveal the top card of your library",
           "if it's a land card, put it onto the battlefield tapped",
           "otherwise, draw a card" | rest
         ],
         ctx
       ),
       do: sentences(rest, emit(ctx, {:reveal_top_land, :tapped, :draw}))

  defp sentences_read(
         [
           "reveal the top card of your library",
           "if it's a land card, put it onto the battlefield",
           otherwise | rest
         ],
         ctx
       )
       when otherwise in [
              "otherwise, put that card into your hand",
              "otherwise, put it into your hand"
            ],
       do: sentences(rest, emit(ctx, {:reveal_top_land}))

  # "Target opponent may have you draw three cards. If the player doesn't, you mill three
  # cards ...": the target's choice (`{:may, target, action, then, otherwise}`).
  defp sentences_read(["then target opponent may have you " <> action | rest], ctx),
    do: sentences(["target opponent may have you " <> action | rest], ctx)

  defp sentences_read(["target opponent may have you " <> action | rest], ctx) do
    ctx = %{ctx | targets: ctx.targets ++ [:opponent]}
    who = length(ctx.targets) - 1
    done = sentences_plain(["you " <> action], %{ctx | effects: [], player: who})

    {otherwise, rest} =
      case rest do
        ["if they don't, " <> text | rest] ->
          {sentences([text], %{done | effects: []}).effects, rest}

        [<<"if ", the::binary-size(3), " player doesn't, ", text::binary>> | rest]
        when the == "the" ->
          {sentences([text], %{done | effects: []}).effects, rest}

        ["if that player doesn't, " <> text | rest] ->
          {sentences([text], %{done | effects: []}).effects, rest}

        rest ->
          {[], rest}
      end

    sentences(rest, %{
      done
      | effects: ctx.effects ++ [{:may, who, done.effects, [], otherwise}]
    })
  end

  # "That player may draw an additional card. If they do, ...": the player the ability is
  # about chooses, and acts.
  defp sentences_read(["that player may " <> action | rest], %{player: who} = ctx)
       when who != nil do
    done = sentences_plain(["that player " <> action], %{ctx | effects: []})

    {then, rest} =
      case rest do
        ["if they do, " <> text | rest] ->
          {sentences([text], %{done | effects: []}).effects, rest}

        rest ->
          {[], rest}
      end

    sentences(rest, %{done | effects: ctx.effects ++ [{:may, who, done.effects, then, []}]})
  end

  # "Search that player's graveyard, hand, and library for any number of cards with the same
  # name as that card and exile them. Then that player shuffles." (701.23b: of cards with a
  # stated name as many as you like may be left.)
  defp sentences_read(
         [
           "search that player's graveyard, hand, and library for any number of cards with the same name as that card and exile them",
           "then that player shuffles" | rest
         ],
         %{it: i} = ctx
       )
       when is_integer(i),
       do: sentences(rest, emit(ctx, {:exile_namesakes, i, [:graveyard, :hand, :library]}))

  # "It deals 2 damage to any target .... If a player is dealt damage this way, they discard a card."
  defp sentences_read(
         ["if a player is dealt damage this way, they discard a card" | rest],
         %{targets: [_ | _]} = ctx
       ) do
    case Enum.find(ctx.effects, &match?({:damage, _, i} when is_integer(i), &1)) do
      {_, _, i} ->
        sentences(rest, emit(ctx, {:if, {:player_damaged, i}, [{:discard, 1, i}], []}))

      nil ->
        throw({:unsupported, "if a player is dealt damage this way"})
    end
  end

  # "If you put +1/+1 counters on five Dragons this way, ...".
  defp sentences_read(["if you put +1/+1 counters on " <> what | rest], ctx) do
    case Regex.run(~r/^#{@number} \w+ this way, (.+)$/, what) do
      [_, n, then] ->
        inner = sentences([then], %{ctx | effects: []})
        put = {:put_on_this_way, :p1p1, number(n)}
        sentences(rest, %{inner | effects: ctx.effects ++ [{:if, put, inner.effects, []}]})

      nil ->
        throw({:unsupported, what})
    end
  end

  # "Return target creature card from your graveyard to your hand. Then ... each opponent loses
  # life equal to that card's power": the card the effect before returned (`:returned_power`).
  defp sentences_read([sentence | rest], %{effects: [_ | _]} = ctx)
       when binary_part(sentence, byte_size(sentence), -17) == "that card's power" and
              byte_size(sentence) > 17 do
    case List.last(ctx.effects) do
      {:return_to_hand, i} when is_integer(i) ->
        said = String.replace_suffix(sentence, "that card's power", "the returned card's power")
        sentences([said | rest], ctx)

      _ ->
        throw({:unsupported, sentence})
    end
  end

  # "Shuffle all cards from your graveyard into your library. Target player mills that many
  # cards.": as many as were shuffled in.
  defp sentences_read([sentence | rest], %{effects: [_ | _]} = ctx)
       when binary_part(sentence, byte_size(sentence), -21) == "mills that many cards" and
              byte_size(sentence) > 21 do
    if elem(List.last(ctx.effects), 0) == :graveyard_to_library do
      said =
        String.replace_suffix(sentence, "that many cards", "cards equal to ") <>
          "the number of cards shuffled into your library this way"

      sentences([said | rest], ctx)
    else
      throw({:unsupported, sentence})
    end
  end

  # "If you search your library this way, shuffle": the search does (701.19).
  defp sentences_read(
         [
           "search your library and/or graveyard for " <> _ = search,
           "if you search your library this way, shuffle" | rest
         ],
         ctx
       ),
       do: sentences([search | rest], ctx)

  # 115.1: "For each of X target permanents, create X tokens that are copies of that
  # permanent.": the effect, for each of the targets.
  defp sentences_read(["for each of X target " <> _ = sentence | rest], ctx) do
    case Regex.run(~r/^for each of (X target (\w+?)s), (.+) that \2$/, sentence) do
      [_, targets, _noun, effect] -> sentences([effect <> " each of " <> targets | rest], ctx)
      nil -> throw({:unsupported, sentence})
    end
  end

  # "Exile up to one target creature card from a graveyard. If you exiled a card this way, create
  # a token that's a copy of that card ...": what's done with "that card" is done only if there
  # is one, so the condition says nothing more.
  defp sentences_read(["if you exiled a card this way, " <> then | rest], ctx)
       when ctx.effects != [] do
    with {:exile, i} when is_integer(i) <- List.last(ctx.effects),
         true <- then =~ ~r/\bthat card\b/ do
      sentences([then | rest], ctx)
    else
      _ -> throw({:unsupported, "if you exiled a card this way, " <> then})
    end
  end

  # "When you next cast an instant or sorcery spell this turn, copy it. You may choose new targets
  # for the copy.": one delayed triggered ability, both sentences its effect.
  defp sentences_read(
         [
           "when you next " <> _ = when_next,
           "you may choose new targets for the " <> copies = choose | rest
         ],
         ctx
       )
       when copies in ["copy", "copies"],
       do: sentences([when_next <> "; " <> choose | rest], ctx)

  # 707.10, 707.10c: "Copy target activated or triggered ability you control X times. You
  # may choose new targets for the copies." A copy of a spell or ability on the stack, each
  # put on the stack in turn, whose targets its controller may change.
  # "Copy it for each other instant and sorcery spell you've cast before it this turn": the
  # spell that triggered the ability, that many times.
  defp sentences_read(
         ["copy that spell" <> times, "you may choose new targets for the " <> _ = choose | rest],
         %{it: :subject} = ctx
       ),
       do: sentences(["copy it" <> times, choose | rest], ctx)

  defp sentences_read(
         ["copy it" <> times, "you may choose new targets for the " <> copies | rest],
         %{it: it} = ctx
       )
       when copies in ["copy", "copies"] and
              it in [:subject, nil, :source] do
    n =
      case times do
        "" -> 1
        " twice" -> 2
        " X times" -> {:amount, :x}
        " for each " <> per_each -> amount_each(per_each)
        _ -> throw({:unsupported, "copy it" <> times})
      end

    sentences(rest, emit(ctx, {:copy_spell, it || :source, n}))
  end

  # "You may copy this spell and may choose a new target for the copy": the spell that's
  # resolving.
  defp sentences_read(["copy ~ and may choose a new target for " <> copy | rest], ctx)
       when copy in ["the copy", "that copy"],
       do: sentences(rest, emit(ctx, {:copy_spell, :this, 1}))

  defp sentences_read(
         ["copy " <> copy, "you may choose new targets for the " <> copies | rest],
         ctx
       )
       when copies in ["copy", "copies"] do
    case Regex.run(~r/^(target .+?)(?: (\w+) times| (twice))?$/, copy) do
      [_, what | times] ->
        n =
          case Enum.reject(times, &(&1 == "")) do
            [] -> 1
            ["twice"] -> 2
            [n] -> number(n)
          end

        i = length(ctx.targets)
        ctx = %{ctx | targets: ctx.targets ++ [requirement(what)]}
        sentences(rest, emit(ctx, {:copy_spell, {:target, i}, n}))

      nil ->
        throw({:unsupported, "copy " <> copy})
    end
  end

  defp sentences_read(["if you didn't put a card into your hand this way, " <> then | rest], ctx) do
    inner = sentences([then], %{ctx | effects: []})
    sentences(rest, %{inner | effects: ctx.effects ++ [{:if_none_taken, inner.effects}]})
  end

  # "If the exiled card is a land card, repeat this process": what the spell or ability
  # did so far, again for as long as the condition holds after it.
  defp sentences_read(["if " <> text | rest], %{effects: [_ | _]} = ctx)
       when binary_part(text, byte_size(text) - 21, 21) == ", repeat this process" do
    condition = binary_part(text, 0, byte_size(text) - 21)

    case Conditions.read(condition) do
      {:ok, condition} -> sentences(rest, %{ctx | effects: [{:repeat, condition, ctx.effects}]})
      :error -> throw({:unsupported, "if " <> text})
    end
  end

  # "Choose target spell. Surveil 2, then counter the chosen spell unless ...": the target,
  # which what follows calls "the chosen spell".
  defp sentences_read(["choose target spell" | rest], ctx) do
    {i, ctx} = object("target spell", ctx)

    sentences(
      Enum.map(rest, &String.replace(&1, "the chosen spell", "that spell")),
      %{ctx | it: i}
    )
  end

  # 608.2b: "Choose target artifact a player controls and target artifact card in that player's
  # graveyard. If both targets are still legal as this ability resolves, that player
  # simultaneously sacrifices the artifact and returns the artifact card to the battlefield."
  # (`{:trade, permanent, card}`): the card is in the graveyard of the permanent's controller, so
  # the permanent has to be one whose controller has such a card.
  defp sentences_read(
         [
           "choose target " <> targets,
           "if both targets are still legal as this ability resolves, that player simultaneously sacrifices the " <>
             trade
           | rest
         ],
         ctx
       ) do
    with [_, type, type] <-
           Regex.run(
             ~r/^(\w+) a player controls and target (\w+) card in that player's graveyard$/,
             targets
           ),
         ^trade <- "#{type} and returns the #{type} card to the battlefield" do
      type = known(@types, type, "card type")
      i = length(ctx.targets)
      permanent = {:permanent, [{:types, [type]}, {:controller_has_in_graveyard, [type]}]}
      card = {:related, :controllers_graveyard, i, {:card_in_a_graveyard, [type]}}

      sentences(
        rest,
        emit(%{ctx | targets: ctx.targets ++ [permanent, card]}, {:trade, i, i + 1})
      )
    else
      _ -> throw({:unsupported, "choose target " <> targets})
    end
  end

  # "If you put a noncreature, nonland card into your graveyard this way, put that card into your
  # hand": that card.
  defp sentences_read(
         ["if you put a" <> _ = sentence | rest] = all,
         %{effects: [_ | _]} = ctx
       ) do
    with [_, condition] <- Regex.run(~r/^if (.+), put that card into your hand$/, sentence),
         {:ok, {:put_this_way, :graveyard, filters} = condition} <- Conditions.read(condition) do
      back = {:return_to_hand, {:put_in_graveyard, filters}}
      sentences(rest, emit(ctx, {:if, condition, [back], []}))
    else
      _ -> sentences_if(all, ctx)
    end
  end

  # "For each opponent who didn't discard two nonland cards this way, you draw a card" (with two
  # players, the one).
  defp sentences_read(["for each opponent who didn't " <> sentence | rest], ctx) do
    with [_, verb, n, what, then] <-
           Regex.run(~r/^(\w+) (\w+) (.+?) this way, (.+)$/, sentence),
         {:ok, condition} <-
           Conditions.read("an opponent didn't #{verb} #{n} or more #{what} this way") do
      inner = sentences([then], %{ctx | effects: []})
      sentences(rest, %{inner | effects: ctx.effects ++ [{:if, condition, inner.effects, []}]})
    else
      _ -> throw({:unsupported, "for each opponent who didn't " <> sentence})
    end
  end

  # "Exile target creature or planeswalker. If that permanent's mana value was 3 or less, return it
  # to the battlefield tapped under your control. Exile it at the beginning of the next end step.":
  # exiled and returned (`{:flicker, i, how}`) if so, else only exiled.
  defp sentences_read(["if that permanent's mana value was " <> what | rest], %{it: i} = ctx)
       when is_integer(i) do
    with {:exile, ^i} = exile <- List.last(ctx.effects),
         [_, n] <-
           Regex.run(
             ~r/^(\d+) or less, return it to the battlefield tapped under your control$/,
             what
           ) do
      {later, rest} =
        case rest do
          ["exile it at the beginning of the next end step" = later | rest] -> {[later], rest}
          rest -> {[], rest}
        end

      inner = sentences(later, %{ctx | effects: [{:flicker, i, %{tapped: true}}], it: :entered})
      condition = {:mana_value_at_most, i, String.to_integer(n)}
      effect = {:if, condition, inner.effects, [exile]}
      sentences(rest, %{inner | effects: List.replace_at(ctx.effects, -1, effect)})
    else
      _ -> throw({:unsupported, "if that permanent's mana value was " <> what})
    end
  end

  # "Each player may discard their hand and draw seven cards": each chooses in turn (101.4).
  defp sentences_read(["each player may discard their hand and draw " <> n | rest], ctx) do
    [_, n] = Regex.run(~r/^(\w+) cards$/, n) || throw({:unsupported, "draw " <> n})
    does = [{:discard_hand, :you}, {:draw, number(n), :you}]
    may = for who <- [:you, :opponent], do: {:may, who, does, [], []}
    sentences(rest, %{ctx | effects: ctx.effects ++ may})
  end

  # "If an Insect card was milled this way, put a loyalty counter on ~ and repeat this process".
  defp sentences_read(["if an" <> _ = sentence | rest], %{effects: [_ | _]} = ctx)
       when binary_part(sentence, byte_size(sentence) - 24, 24) == " and repeat this process" do
    with [_, card, then] <-
           Regex.run(
             ~r/^if (an? .+? card) was milled this way, (.+) and repeat this process$/,
             sentence
           ),
         {:ok, %Object{adjectives: [], qualifiers: [], nouns: [[kind, {:noun, :card}]]}} <-
           Object.read(card) do
      kind = with {:type, type} <- kind, do: type
      inner = sentences([then], %{ctx | effects: []})
      effect = {:repeat, {:milled_any, kind}, ctx.effects, inner.effects}
      sentences(rest, %{inner | effects: [effect]})
    else
      _ -> throw({:unsupported, sentence})
    end
  end

  # Subtlety: "Choose up to one target creature spell or planeswalker spell. Its owner puts it
  # on their choice of the top or bottom of their library."
  defp sentences_read(
         [
           "choose " <> target,
           "its owner puts it on their choice of the top or bottom of their library" | rest
         ],
         ctx
       ),
       do:
         sentences(
           [
             "the owner of #{target} puts it on their choice of the top or bottom of their library"
           ] ++
             rest,
           ctx
         )

  # "Return an artifact card from your graveyard to your hand. If you can't, draw a card.",
  # "Target opponent sacrifices a creature. If they can't, they lose 2 life and you draw a card":
  # what's done instead if the instruction before is impossible (`{:must, action, then,
  # otherwise}`).
  defp sentences_read([<<"if ", who::binary-size(3), " can't, ", text::binary>> | rest], ctx)
       when who == "you" and ctx.effects != [],
       do: if_impossible(text, rest, ctx)

  defp sentences_read(["if they can't, " <> text | rest], ctx) when ctx.effects != [],
    do: if_impossible(text, rest, ctx)

  # "Then repeat this process for an enchantment and a planeswalker": what was done, for each of
  # those kinds in turn instead of the kind of permanent it was done for.
  defp sentences_read(["then repeat this process for " <> kinds | rest], ctx) do
    kinds =
      for kind <- String.split(kinds, ~r/,? and |, /) do
        with {:ok, object} <- Object.read(kind), {:ok, 1, kind} <- sacrificed(object) do
          kind
        else
          _ -> throw({:unsupported, "repeat this process for " <> kind})
        end
      end

    case ctx.effects do
      [{:must, [{:sacrifice_n, 1, _, who}], _, _} = process] ->
        effects =
          for kind <- kinds,
              do: put_elem(process, 1, [{:sacrifice_n, 1, kind, who}])

        sentences(rest, %{ctx | effects: ctx.effects ++ effects})

      _ ->
        throw({:unsupported, "then repeat this process"})
    end
  end

  # 603.12: "When you do, ...", a reflexive triggered ability, which triggers as what came
  # before is done and chooses its own targets as it goes on the stack.
  # "Search your library for ... When you search your library this way, put ..." (603.12).
  defp sentences_read(["when you search your library this way, " <> text | rest], ctx),
    do: sentences(["when you do, " <> text | rest], ctx)

  # (With what's said next of its target: "... on target creature you control. It gains trample until
  # end of turn.")
  defp sentences_read(["when you do, " <> text, "it gains " <> _ = more | rest], ctx) do
    if text =~ ~r/ target (?:creature|permanent)\b/ do
      sentences(["when you do, " <> text <> ". " <> upper_first(more) | rest], ctx)
    else
      when_you_do(text, [more | rest], ctx)
    end
  end

  defp sentences_read(["when you do, " <> text | rest], ctx), do: when_you_do(text, rest, ctx)

  # 603.12: "When a creature card is exiled this way, ...": triggers if the card just exiled
  # is one.
  defp sentences_read(["when you exile a" <> said = sentence | rest], ctx) do
    with [_, type, text] <- Regex.run(~r/^n? (\w+) card this way, (.+)$/, said) do
      {trigger, inner} = reflexive(text, %{})
      trigger = Map.update!(trigger, :effects, &exiled_this_way/1)

      condition =
        {:exiled_is, if(type == "nonland", do: :nonland, else: known(@types, type, "card type"))}

      sentences(rest, %{
        emit(ctx, {:if, condition, [{:reflexive, trigger}], []})
        | tokens: Map.merge(ctx.tokens, inner.tokens)
      })
    else
      _ -> throw({:unsupported, sentence})
    end
  end

  defp sentences_read(["when a" <> said = sentence | rest], ctx) do
    with [_, type, text] <- Regex.run(~r/^n? (\w+) card is exiled this way, (.+)$/, said) do
      {trigger, inner} = reflexive(text, %{})
      condition = {:exiled_is, known(@types, type, "card type")}

      sentences(rest, %{
        emit(ctx, {:if, condition, [{:reflexive, trigger}], []})
        | tokens: Map.merge(ctx.tokens, inner.tokens)
      })
    else
      _ -> sentences_plain([sentence | rest], ctx)
    end
  end

  # 603.12: "When you discard a card this way, ...": a reflexive triggered ability that
  # triggers if what came before discarded a card; "that card" is the card discarded.
  defp sentences_read(["when you discard a card this way, " <> text | rest], ctx) do
    inner = effect(text, [], %{event_amount: true})
    trigger = %{targets: inner.targets, effects: inner.effects, on: :discard}

    sentences(rest, %{
      emit(ctx, {:reflexive, trigger})
      | tokens: Map.merge(ctx.tokens, inner.tokens)
    })
  end

  # "When you discard one or more nonland cards this way, tap up to that many target
  # creatures": it triggers if any was, and X ("that many") is how many.
  defp sentences_read(["when you discard one or more " <> discarded | rest], ctx) do
    with [_, cards, text] <- Regex.run(~r/^(.+?) this way, (.+)$/, discarded),
         {:ok, {:this_way, _} = amount} <- Quantity.each(cards <> " discarded this way") do
      inner = effect(text, [], %{chose: true})
      trigger = %{targets: inner.targets, effects: inner.effects, x: {:amount, amount}}

      sentences(rest, %{
        emit(ctx, {:reflexive, trigger})
        | tokens: Map.merge(ctx.tokens, inner.tokens)
      })
    else
      _ -> throw({:unsupported, "when you discard one or more " <> discarded})
    end
  end

  # "Draw a card if it was attacking. Otherwise, each opponent loses 1 life": one effect or
  # the other, by a condition as it resolves.
  defp sentences_read([sentence, "otherwise, " <> otherwise | rest] = all, ctx) do
    with [_, then, condition] <- Regex.run(~r/^(.+) if ([^,]+)$/, sentence),
         {:ok, condition} <- Conditions.read(condition) do
      inner = sentences([then], %{ctx | effects: []})
      other = sentences([otherwise], %{inner | effects: []})

      sentences(rest, %{
        other
        | effects: ctx.effects ++ [{:if, condition, inner.effects, other.effects}]
      })
    else
      _ when binary_part(sentence, 0, 3) == "if " -> sentences_if(all, ctx)
      _ -> sentences_plain(all, ctx)
    end
  end

  # "Discard a card unless this creature entered this turn."
  # "If you control an Eldrazi, you gain 3 life", "if there are three or more creature
  # cards in your graveyard, ~ becomes prepared": a condition on the game as it resolves,
  # any that `Doppelgang.Oracle.Conditions` reads (the first comma after which it reads).
  # Cataclysmic Gearhulk: "Each player chooses an artifact, a creature, an enchantment, and
  # a planeswalker from among the nonland permanents they control, then sacrifices the
  # rest" (one permanent for each, in turn order, 101.4; then all at once).
  # Liliana, Dreadhorde General: "Each opponent chooses a permanent they control of each
  # permanent type and sacrifices the rest" (lands too).
  # "Each player chooses a number of lands they control equal to the number of lands
  # controlled by the player who controls the fewest, then sacrifices the rest. Players
  # discard cards and sacrifice creatures the same way.": `{:down_to_fewest, what}`, one kind
  # after another.
  defp sentences_read(
         [
           "each player chooses a number of " <> chooses,
           "players discard cards and sacrifice " <> same | rest
         ],
         ctx
       ) do
    with [_, first, first] <-
           Regex.run(
             ~r/^(\w+) they control equal to the number of (\w+) controlled by the player who controls the fewest, then sacrifices the rest$/,
             chooses
           ),
         [_, second] <- Regex.run(~r/^(\w+) the same way$/, same),
         [{:ok, first}, {:ok, second}] <-
           for(what <- [first, second], do: Object.requirement(elem(Object.read(what), 1))) do
      sentences(
        rest,
        Enum.reduce([first, :hand, second], ctx, &emit(&2, {:down_to_fewest, &1}))
      )
    else
      _ -> throw({:unsupported, "each player chooses a number of " <> chooses})
    end
  end

  defp sentences_read(["each " <> _ = sentence | rest], ctx) do
    {who, chosen} =
      case sentence do
        "each opponent chooses " <> chosen -> {:each_opponent, chosen}
        "each player chooses " <> chosen -> {:each_player, chosen}
        _ -> {nil, sentence}
      end

    case Regex.run(
           ~r/^(.+) from among the nonland permanents they control, then sacrifices the rest$/,
           chosen
         ) do
      [_, items] ->
        types =
          for item <- String.split(items, ~r/,? and |, /) do
            case Regex.run(~r/^an? (\w+)$/, item) do
              [_, type] -> known(Words.type_words(), type, "card type")
              nil -> throw({:unsupported, sentence})
            end
          end

        sentences(rest, emit(ctx, {:keep_one_of_each, types, who, false}))

      nil
      when who != nil and
             chosen == "a permanent they control of each permanent type and sacrifices the rest" ->
        types = [:artifact, :battle, :creature, :enchantment, :land, :planeswalker]
        sentences(rest, emit(ctx, {:keep_one_of_each, types, who, true}))

      nil ->
        unless_entered(sentence, rest, ctx)
    end
  end

  defp sentences_read(["then if " <> text | rest], ctx),
    do: sentences(["if " <> text | rest], ctx)

  # 614.1a: "If a card would be put into your graveyard from anywhere this turn, exile that
  # card instead" (`State.move/7`).
  defp sentences_read(
         [
           "if a card would be put into your graveyard from anywhere this turn, exile that card instead"
           | rest
         ],
         ctx
       ),
       do: sentences(rest, emit(ctx, {:exile_instead_of_graveyard}))

  # "If it entered under your control, put a +1/+1 counter on ~": of what the instruction before
  # put onto the battlefield, which is the delayed ability's if that's what it said.
  defp sentences_read(
         ["if it entered under your control, " <> then | rest],
         %{effects: [_ | _]} = ctx
       ) do
    inner = sentences([then], %{ctx | effects: [], it: nil})
    if inner.targets != ctx.targets, do: throw({:unsupported, then})
    effect = {:if, :entered_yours, inner.effects, []}

    effects =
      case List.last(ctx.effects) do
        {:delayed, trigger, what} ->
          delayed = {:delayed, %{trigger | effects: trigger.effects ++ [effect]}, what}
          List.replace_at(ctx.effects, -1, delayed)

        _ ->
          ctx.effects ++ [effect]
      end

    sentences(rest, %{ctx | effects: effects, tokens: inner.tokens})
  end

  # 614.1a: "If an instant or sorcery spell cast this way would be put into your graveyard,
  # exile it instead", "if that spell would be put into a graveyard, ...": what becomes of
  # the card whose casting the effect before it allows (`then_exile/2`).
  @cast_this_way ~r/^if (?:an? (?:(.+) )?spell cast this way|that spell|that card|it|those spells) would be put into (?:your|a|its owner's) graveyard(?: this turn)?, exile (?:it|them) instead$/

  defp sentences_read(["if " <> _ = sentence | rest] = all, %{effects: [_ | _] = effects} = ctx) do
    with [_ | kinds] <- Regex.run(@cast_this_way, sentence),
         last when last != nil <- then_exile(List.last(effects), spell_types(kinds)) do
      sentences(rest, %{ctx | effects: List.replace_at(effects, -1, last)})
    else
      _ -> sentences_if(all, ctx)
    end
  end

  defp sentences_read(["if " <> _ | _] = all, ctx), do: sentences_if(all, ctx)

  # "... and cast that card without paying its mana cost. Then shuffle.": said again after
  # the search, which already shuffles.
  defp sentences_read(["then shuffle" | rest], %{effects: effects} = ctx) when effects != [] do
    if match?({:search_card, _, :cast_free}, List.last(effects)),
      do: sentences(rest, ctx),
      else: sentences_plain(["then shuffle" | rest], ctx)
  end

  # "Reveal the top card of your library. If it's an artifact card, draw a card.": it stays there.
  defp sentences_read(
         ["reveal the top card of your library", "if it's a" <> kind | rest] = all,
         ctx
       ) do
    with [_, kind, then] <- Regex.run(~r/^n? (\w+) card, (draw .+|you gain .+)$/, kind),
         type when type != nil <- @types[kind] do
      inner = sentences([then], %{ctx | effects: []})
      look = [{:look_top, 1}, {:reveal_looked}, {:if, {:looked_is, type}, inner.effects, []}]
      sentences(rest, %{inner | effects: ctx.effects ++ look})
    else
      _ -> sentences_plain(all, ctx)
    end
  end

  defp sentences_read([sentence | rest], ctx), do: plain_sentence([sentence | rest], ctx)

  # 614.1a: "If that creature would die this turn, exile it instead": until end of turn, it's
  # exiled instead of going to the graveyard (`:exile_if_dies`, see
  # `Doppelgang.State.leave_battlefield/4`).
  # "If a creature would die this turn, exile it instead": any creature.
  defp sentences_if(["if a creature would die this turn, exile it instead" | rest], ctx),
    do: sentences(rest, emit(ctx, {:exile_dying}))

  defp sentences_if(["if " <> text | rest], ctx) do
    case Regex.run(~r/^(.+) would die this turn, exile it instead$/, text) do
      [_, who] ->
        {what, ctx} = object(who, ctx)
        sentences(rest, emit(ctx, {:grant, [:exile_if_dies], what}))

      nil ->
        sentence = "if " <> text

        # "If [condition], reveal cards ... until you reveal a land card. Put that card ...":
        # the instruction of both sentences, if the condition holds.
        with [_, condition, reveal] <-
               Regex.run(
                 ~r/^(.+?), (reveal cards from the top of your library until you reveal .+)$/,
                 text
               ),
             ["put that card " <> _ = put | later] <- rest,
             {:ok, condition} <- read_condition(condition, ctx.it) do
          inner = sentences([reveal, put], %{ctx | effects: []})
          effect = {:if, about(condition, inner), inner.effects, []}
          sentences(later, %{inner | effects: ctx.effects ++ [effect]})
        else
          _ ->
            case if_condition(sentence, ctx) do
              nil -> unless_entered(sentence, rest, ctx)
              ctx -> otherwise(rest, ctx)
            end
        end
    end
  end

  # "If you have one or fewer cards in hand, draw four cards. Otherwise, scry 2, then draw two
  # cards.": what's done if the condition just read doesn't hold.
  defp otherwise(["otherwise, " <> text | rest] = all, ctx) do
    case List.last(ctx.effects) do
      {:if, condition, then, []} ->
        inner = sentences([text], %{ctx | effects: []})
        effect = {:if, condition, then, inner.effects}
        sentences(rest, %{inner | effects: List.replace_at(ctx.effects, -1, effect)})

      _ ->
        sentences(all, ctx)
    end
  end

  defp otherwise(rest, ctx), do: sentences(rest, ctx)

  defp plain_sentence([sentence | rest], ctx), do: unless_entered(sentence, rest, ctx)

  # What's said of a spell to cast, as filters (`Doppelgang.Target.spell?/3`).
  defp spell_filters(spells, text) do
    with {:ok, object} <- Object.read(spells),
         {:ok, requirement} <- Object.requirement(object),
         filters =
           if(requirement == :spell, do: [], else: with({:spell, f} <- requirement, do: f)),
         true <- is_list(filters) and Enum.all?(filters, &Object.spell_filter?/1) do
      filters
    else
      _ -> throw({:unsupported, text})
    end
  end

  # The cards spells may be cast from among: `:this_way`, `{:in_exile, filters}` or `{:zones,
  # zones}` of the player's.
  defp cast_from(from, text) do
    exile = ~r/^among cards you own in exile with (\w+) counters on them$/

    cond do
      from =~ ~r/^among (?:(?:the )?(?:nonland )?cards exiled this way|those cards)$/ ->
        :this_way

      match = Regex.run(exile, from) ->
        {:in_exile, [{:owner, :you}, {:counter, counter_kind(Enum.at(match, 1))}]}

      from == "your graveyard and/or hand" ->
        {:zones, [:graveyard, :hand]}

      from == "your hand" ->
        {:zones, [:hand]}

      true ->
        throw({:unsupported, text})
    end
  end

  # "The exiled card's mana value", of the card just exiled: worked out as the reflexive ability
  # triggers (`{:now, amount}`).
  defp exiled_this_way(:exiled_mana_value), do: {:now, :exiled_this_way_mana_value}

  defp exiled_this_way(t) when is_tuple(t),
    do: t |> Tuple.to_list() |> exiled_this_way() |> List.to_tuple()

  defp exiled_this_way(list) when is_list(list), do: Enum.map(list, &exiled_this_way/1)
  defp exiled_this_way(term), do: term

  # Only what `Doppelgang.Resolution.possible?/4` can say is impossible.
  defp if_impossible(text, rest, ctx) do
    {before, [action]} = Enum.split(ctx.effects, -1)

    unless match?({:sacrifice_n, 1, _, _}, action) or match?({:put_chosen, _, {1, 1}, _}, action),
      do: throw({:unsupported, "if you can't"})

    inner = sentences([text], %{ctx | effects: []})
    sentences(rest, %{inner | effects: before ++ [{:must, [action], [], inner.effects}]})
  end

  # Whether the cards on top of the library were looked at (or revealed) before.
  defp looked?(ctx), do: Enum.any?(ctx.effects, &(elem(&1, 0) == :look_top))

  # Where some of the cards looked at go: `{:put_from_among, [:any], {n, n}, to}`, or nil.
  defp place(text) do
    case Regex.run(
           ~r/^(?:(exile) #{@number} of them|put #{@number} of them (into your hand|into your graveyard|on the bottom of your library))$/,
           text
         ) do
      [_, "exile", n] -> {:put_from_among, [:any], {number(n), number(n)}, :exile}
      [_, "", "", n, to] -> {:put_from_among, [:any], {number(n), number(n)}, places(to)}
      nil -> nil
    end
  end

  defp places("into your hand"), do: :hand
  defp places("into your graveyard"), do: :graveyard
  defp places("on the bottom of your library"), do: :bottom

  defp spell_types([]), do: :any

  defp spell_types([kinds]),
    do: for(t <- String.split(kinds, " or "), do: known(@types, t, "type"))

  # The effect with the card it lets be cast exiled instead of put into a graveyard, or nil
  # for one that casts nothing.
  defp then_exile({:may, who, [{:cast_card, which, pay}], then, otherwise}, types),
    do: {:may, who, [{:cast_card, which, {:then_exile, types, pay}}], then, otherwise}

  defp then_exile({:cast_card, which, pay}, types),
    do: {:cast_card, which, {:then_exile, types, pay}}

  defp then_exile({:may_play_exiled, n, until, what, pay, who}, types),
    do: {:may_play_exiled, n, until, what, {:then_exile, types, pay}, who}

  defp then_exile({kind, what}, types)
       when kind in [:may_cast_from_graveyard, :may_cast_from_graveyard_card],
       do: {kind, what, {:then_exile, types, :mana_cost}}

  defp then_exile({:cast_among, which, n, pay}, types),
    do: {:cast_among, which, n, {:then_exile, types, pay}}

  # "When you do, you may cast target ... card": of the ability that lets them.
  defp then_exile({:reflexive, %{effects: effects} = trigger}, types) when effects != [] do
    with last when last != nil <- then_exile(List.last(effects), types),
         do: {:reflexive, %{trigger | effects: List.replace_at(effects, -1, last)}}
  end

  defp then_exile(_effect, _types), do: nil

  # 603.4: a reflexive ability too triggers only if its intervening "if" clause holds ("When
  # you do, if you control a red permanent, ...").
  defp reflexive(text, overrides) do
    with [_, clause, then] <- Regex.run(@intervening_if, text),
         {:ok, condition} <- Conditions.read(clause) do
      inner = effect(then, [], overrides)
      {%{targets: inner.targets, effects: inner.effects, condition: condition}, inner}
    else
      _ ->
        inner = effect(text, [], overrides)
        {%{targets: inner.targets, effects: inner.effects}, inner}
    end
  end

  defp when_you_do(text, rest, ctx) do
    {trigger, inner} = reflexive(text, %{})

    sentences(rest, %{
      emit(ctx, {:reflexive, trigger})
      | tokens: Map.merge(ctx.tokens, inner.tokens)
    })
  end

  defp graveyard_card?(requirement) when is_tuple(requirement),
    do: elem(requirement, 0) in [:card_in_your_graveyard, :card_in_a_graveyard]

  defp graveyard_card?(requirement), do: requirement == :creature_card_in_your_graveyard

  defp with_filters({kind, filters}), do: {kind, filters}
  defp with_filters(kind), do: {kind, []}

  # Where a countered spell goes instead of its owner's graveyard, and the counter with it.
  defp countered_to("exile it"), do: :exile
  defp countered_to("put it into its owner's hand"), do: :hand
  defp countered_to("put it on top of its owner's library"), do: :library_top
  defp countered_to(_), do: nil

  defp countered_into({:counter, i}, to), do: {:counter, i, to}

  defp countered_into({:counter_unless_pays, cost, i}, to),
    do: {:counter_unless_pays, cost, i, to}

  defp countered_into(_effect, _to), do: nil

  defp permitted_sentences([permission | rest], ctx) do
    trailing_permission =
      with {then, _condition} = trailing <- trailing_condition(permission),
           {_, _, _, _} <- permission(then),
           do: trailing,
           else: (_ -> nil)

    case permission(permission) do
      # "Choose target artifact card in your graveyard. You may cast that card this turn": the
      # target, still there, as "you may cast target ... card from your graveyard this turn".
      {:cast, :this_turn, :mana_cost, :you}
      when is_map_key(ctx, :chosen_card) and ctx.chosen_card == ctx.it ->
        sentences(rest, emit(ctx, {:may_cast_from_graveyard_card, ctx.it}))

      {_, _, _, _} when is_map_key(ctx, :chosen_card) and ctx.chosen_card == ctx.it ->
        throw({:unsupported, permission})

      {what, until, pay, who} ->
        permission_all? = permission =~ "cards exiled this way"

        n =
          case {permission =~ ~r/the exiled card\b/, List.last(ctx.effects)} do
            {_, {:exile_namesakes, _, _}} -> :this_way
            {true, _} -> :linked
            _ when permission_all? -> :this_way
            # "Search for any number of ... cards, exile them": all of them.
            {_, {:search_card, _, {:any, :exile}}} -> :this_way
            # The engine's games have two players.
            {_, {:exile_top, n, :each_player}} -> n * 2
            {_, {:exile_top, n, _who}} -> n
            _ -> 1
          end

        # "If you cast a spell this way, pay life equal to its mana value rather than paying
        # its mana cost."
        {pay, rest} =
          case rest do
            [
              "if you cast a spell this way, pay life equal to its mana value rather than paying its mana cost"
              | rest
            ]
            when pay == :mana_cost ->
              {:life, rest}

            rest ->
              {pay, rest}
          end

        sentences(rest, emit(ctx, {:may_play_exiled, n, until, what, pay, who}))

      # "You may play the exiled card without paying its mana cost if you attacked with three
      # or more creatures this turn": the permission only if the condition holds.
      nil when binary_part(permission, 0, 6) == "you ma" and not is_nil(trailing_permission) ->
        {then, condition} = trailing_permission
        inner = sentences([then], %{ctx | effects: []})
        sentences(rest, %{inner | effects: ctx.effects ++ [{:if, condition, inner.effects, []}]})

      nil when binary_part(permission, 0, 6) == "you ma" ->
        case Regex.run(
               ~r/^you may cast an? (\w+) spell from your graveyard this turn$/,
               permission
             ) do
          [_, type] ->
            type = known(@types, type, "card type")
            sentences(rest, emit(ctx, {:may_cast_from_graveyard, type}))

          nil ->
            case Regex.run(
                   ~r/^you may cast (target .+ card from your graveyard) this turn$/,
                   permission
                 ) do
              [_, what] ->
                {i, ctx} = object(what, ctx)
                sentences(rest, emit(ctx, {:may_cast_from_graveyard_card, i}))

              # "You may put one of them into your hand": of the cards looked at.
              nil when permission == "you may put one of them into your hand" ->
                if looked?(ctx),
                  do: sentences(rest, emit(ctx, {:put_from_among, [:any], {0, 1}, :hand})),
                  else: throw({:unsupported, permission})

              nil ->
                {:ok, optional, after_it} = Optional.read([permission | rest])
                sentences(after_it, optional(optional, ctx))
            end
        end

      nil ->
        sentences_plain([permission | rest], ctx)
    end
  end

  defp hand_kind("noncreature, nonland"), do: :noncreature_nonland
  defp hand_kind("nonland"), do: :nonland
  defp hand_kind(""), do: :any
  # 110.4b: "a nonland permanent card".
  defp hand_kind("nonland permanent"),
    do: {:types, [:artifact, :battle, :creature, :enchantment, :planeswalker]}

  defp hand_kind("non" <> _ = kinds), do: throw({:unsupported, "card kind #{kinds}"})

  # "An instant or sorcery card".
  defp hand_kind(types),
    do: {:types, for(t <- String.split(types, " or "), do: known(@types, t, "card type"))}

  defp unless_entered(sentence, rest, ctx) do
    case Regex.run(~r/^(.+) unless ~ entered this turn$/, sentence) do
      [_, then] ->
        inner = sentences([then], %{ctx | effects: []})

        sentences(rest, %{
          inner
          | effects: ctx.effects ++ [{:if, :not_entered_this_turn, inner.effects, []}]
        })

      nil ->
        unless_opponent_has(sentence, rest, ctx)
    end
  end

  # "Return that card to your hand unless target opponent has ~ deal 3 damage to them": the
  # target's choice, what's after "unless" done to them if they choose it, the rest if not.
  defp unless_opponent_has(sentence, rest, ctx) do
    case Regex.run(~r/^(.+) unless target opponent has ~ deal (.+) damage to them$/, sentence) do
      [_, otherwise, amount] ->
        ctx = %{ctx | targets: ctx.targets ++ [:opponent]}
        who = length(ctx.targets) - 1

        done =
          sentences_plain(["~ deals #{amount} damage to that player"], %{
            ctx
            | effects: [],
              player: who
          })

        inner = sentences([otherwise], %{done | effects: []})
        may = {:may, who, done.effects, [], inner.effects}
        sentences(rest, %{inner | effects: ctx.effects ++ [may]})

      nil ->
        sentences_plain([sentence | rest], ctx)
    end
  end

  # "Equal to the difference" the requirement compares: how far its power is above its base
  # power, for each object (`:power_above_base`).
  defp difference({:put_counters, kind, {:amount, :difference}, :each}, {_, filters}, _text)
       when is_list(filters) do
    if :power_above_base in filters,
      do: {:put_counters, kind, :power_above_base, :each},
      else: throw({:unsupported, "the difference"})
  end

  defp difference(effect, _requirement, text) do
    if inspect(effect) =~ ":difference", do: throw({:unsupported, text}), else: effect
  end

  # The target of the last "destroy" among `effects` (an optional one's too).
  defp last_destroyed(effects) do
    effects
    |> Enum.reverse()
    |> Enum.find_value(fn
      {:destroy, i} when is_integer(i) -> i
      {:may, _who, actions, _, _} -> last_destroyed(actions)
      _ -> nil
    end)
  end

  # "[Then] if there are six or more card types among cards in your graveyard, double ...":
  # the effects only if the condition (any `Doppelgang.Oracle.Conditions` one, which may
  # have commas in it) holds as it resolves; nil if no condition is read.
  defp if_condition("then " <> text, ctx), do: if_condition(text, ctx)

  # "If target player has exactly 10 life, ~ deals 10 damage to that player": the target is
  # chosen either way (601.2c); whether its life is exactly that is decided as it resolves.
  defp if_condition("if " <> text, ctx) do
    case Regex.run(~r/^target (player|opponent) has exactly (\d+) life, (.+)$/, text) do
      [_, who, n, then] ->
        i = length(ctx.targets)
        target = if who == "player", do: :player, else: :opponent

        inner =
          sentences([then], %{ctx | targets: ctx.targets ++ [target], effects: [], player: i})

        effect = {:if, {:life_is, i, String.to_integer(n)}, inner.effects, []}
        %{inner | effects: ctx.effects ++ [effect], player: ctx.player}

      nil ->
        # "If they lost life this turn, ...": the player just chosen, a target.
        case text do
          "they lost life this turn, " <> then when is_integer(ctx.player) ->
            inner = sentences(in_turn(then), %{ctx | effects: []})
            effect = {:if, {:lost_life, ctx.player}, inner.effects, []}
            %{inner | effects: ctx.effects ++ [effect]}

          _ ->
            if_condition_read(text, ctx)
        end
    end
  end

  defp if_condition(_text, _ctx), do: nil

  # "They reveal their hand, you choose a nonland card from it, and they discard that card":
  # three instructions in one sentence, each read as its own.
  defp in_turn(text) do
    case Regex.run(~r/^(.+ reveals? their hand), (you choose .+ card from it), and (.+)$/, text) do
      [_ | parts] -> parts
      nil -> [text]
    end
  end

  defp if_condition_read(text, ctx) do
    # "Then if it has three or more +1/+1 counters on it": the source, if nothing else is "it".
    text =
      if ctx.it in [nil, :source] and text =~ ~r/^it has [^,]+ counters? on it, /,
        do: String.replace_prefix(text, "it has ", "~ has "),
        else: text

    split =
      case how_cast(text, ctx) || fits(text, ctx) do
        nil ->
          text
          |> String.split(", ")
          |> then(fn parts ->
            for i <- 1..(length(parts) - 1)//1,
                {condition, then} = {Enum.take(parts, i), Enum.drop(parts, i)},
                {:ok, condition} <- [read_condition(Enum.join(condition, ", "), ctx.it)],
                do: {condition, Enum.join(then, ", ")}
          end)

        split ->
          [split]
      end

    # "If this creature's sneak cost was paid, instead exile the chosen creature": in place
    # of the effect before, as "..., exile the chosen creature instead".
    # "If ..., it also deals 2 damage to that creature's controller": besides what it does anyway.
    split =
      for {condition, then} <- split,
          do:
            {condition,
             Regex.replace(~r/^(it|that creature) also (deals|gains) /, then, fn
               _, "it", "deals" -> "~ deals "
               _, who, does -> "#{who} #{does} "
             end)}

    case split do
      [{condition, "instead " <> then} | _] ->
        conditional(ctx, about(condition, ctx), then <> " instead")

      [{condition, then} | _] ->
        ctx |> conditional(about(condition, ctx), then) |> compared(condition)

      [] ->
        nil
    end
  end

  # "If you have fewer than three cards in hand, draw cards equal to the difference": how far
  # the number the condition compares is from the three it names.
  defp compared(%{effects: effects} = ctx, {:hand_between, 0, most}) when effects != [] do
    {before, [last]} = Enum.split(effects, -1)

    last =
      case last do
        {:if, condition, [{verb, {:amount, :difference}, who}], otherwise} ->
          amount = {:amount, {:difference, most + 1, {:hand_cards, :any}}}
          {:if, condition, [{verb, amount, who}], otherwise}

        {verb, {:amount, :difference}, who} ->
          {verb, {:amount, {:difference, most + 1, {:hand_cards, :any}}}, who}

        other ->
          other
      end

    %{ctx | effects: before ++ [last]}
  end

  defp compared(ctx, _condition), do: ctx

  # 702.33d: "if this spell was kicked, ..." and other conditions on how the spell was cast;
  # "if it was an artifact, ...": the target just acted on, as it last existed (608.2h);
  # "if it's a creature, ...", as it is now.
  @how_cast %{
    "was kicked" => :kicked,
    "was bargained" => :bargained,
    "was cast using teamwork" => :kicked,
    "was promised" => :gifted,
    "wasn't promised" => {:not, :gifted},
    "was cast from a graveyard" => :cast_from_graveyard,
    "was cast from exile" => :cast_from_exile,
    "wasn't cast from your hand" => :not_cast_from_hand,
    "was cast from anywhere other than your hand" => :not_cast_from_hand
  }

  # "If it's a land card, ... If it's a nonland card, ...": the card just put somewhere.
  defp how_cast("it's a" <> _ = text, %{it: :moved}) do
    case Regex.run(~r/^it's an? (\w+) card, (.+)$/, text) do
      [_, "nonland", then] -> {{:moved_is, :nonland}, then}
      [_, type, then] -> {{:moved_is, known(@types, type, "card type")}, then}
      nil -> nil
    end
  end

  defp how_cast(text, ctx) do
    case Regex.run(~r/^(?:~|it|the gift) (#{Enum.join(Map.keys(@how_cast), "|")}), (.+)$/, text) do
      [_, condition, then] ->
        {@how_cast[condition], then}

      nil ->
        case (is_integer(ctx.it) or ctx.it in [:token, :attached]) &&
               Regex.run(
                 ~r/^it( was|'s|'s not) an? (\w+(?: \w+)*?)(?: card)?, (.+)$/,
                 text
                 |> String.replace(~r/^that (?:artifact|creature|permanent|land) is /, "it's ")
                 |> String.replace(~r/^it isn't /, "it's not ")
               ) do
          [_, "'s not", type, then] ->
            {condition, then} = how_cast("it's a #{type}, #{then}", ctx)
            {{:not, condition}, then}

          # 111.1: "if it was a token".
          [_, " was", "token", then] when is_integer(ctx.it) ->
            {{:target_fits, :was, ctx.it, [:token]}, then}

          [_, "'s", "token", then] when is_integer(ctx.it) ->
            {{:target_fits, :now, ctx.it, [:token]}, then}

          [_, " was", type, then] when is_integer(ctx.it) ->
            types = Map.put(@types, "permanent", :permanent)
            {{:target_was, ctx.it, known(types, type, "card type")}, then}

          # "If it's a Saga": a subtype too.
          [_, "'s", type, then] ->
            case Lexer.lex(type) do
              [{:subtype, subtype}] ->
                {{:target_is, ctx.it, {:subtype, subtype}}, then}

              # "If it's a green card".
              [{:colour, colour}] ->
                {{:target_is, ctx.it, {:colour, colour}}, then}

              # "If it's an enchantment creature or legendary creature": what fits either.
              [_, _, {:word, "or"} | _] ->
                {{:it, :now, either_kind("a " <> type, text)}, then}

              # "If it's an artifact creature": every type.
              _ ->
                types = for word <- String.split(type), do: known(@types, word, "card type")
                {{:target_is, ctx.it, if(match?([_], types), do: hd(types), else: types)}, then}
            end

          _ ->
            nil
        end
    end
  end

  defp either_kind(phrase, text) do
    with {:ok, object} <- Object.read(phrase),
         {:ok, {:any_of, requirements}} <- Object.requirement(object) do
      groups =
        for {kind, filters} when kind in [:creature, :permanent] <- requirements,
            do: if(kind == :creature, do: [{:types, [:creature]} | filters], else: filters)

      if length(groups) != length(requirements), do: throw({:unsupported, "if " <> text})
      {:any_of, groups}
    else
      _ -> throw({:unsupported, "if " <> text})
    end
  end

  # "If that permanent had mana value 3 or less", "if that permanent was a legendary
  # enchantment", "if its power is 3 or greater", "if it wasn't attacking": what's asked of the
  # target, or of the object that triggered the ability, as it is now or as it last existed
  # (608.2h), as the filters an object with those words would have.
  # 601.2h, 202.3: "if the amount of mana spent to cast that spell was less than its mana value".
  defp fits(
         "the amount of mana spent to cast that spell was less than its mana value, " <> then,
         %{
           it: i
         }
       )
       when is_integer(i) do
    spent = {:amount_at_least, {:amount, {:mana_spent, i}}, {:amount, {:mana_value, i}}}
    {{:not, spent}, then}
  end

  # 702.185: "if that creature was cast for its warp cost".
  defp fits("that creature was cast for its warp cost, " <> then, %{it: i}) when is_integer(i),
    do: {{:target_fits, :now, i, [:warped]}, then}

  defp fits("that spell" <> _ = text, %{it: it} = ctx) when it != :subject,
    do: fits(text, %{ctx | it: :subject})

  defp fits(text, %{it: it}) when is_integer(it) or it == :subject do
    said =
      Regex.named_captures(
        ~r/^(?:(?:it|that \w+) (?<verb>is|was|isn't|wasn't|has|had) (?<what>[^,]+)|(?:its|that \w+'s) power is (?<power>\d+ or \w+)), (?<then>.+)$/,
        text
        |> String.replace_prefix("it's not ", "it isn't ")
        |> String.replace_prefix("it's ", "it is ")
      )

    phrase =
      case said do
        nil ->
          nil

        %{"power" => power} when power != "" ->
          "a permanent with power #{power}"

        %{"verb" => has, "what" => what} when has in ["has", "had"] ->
          "a permanent with #{what}"

        %{"verb" => was, "what" => "dealt damage this turn"} when was in ["was", "wasn't"] ->
          "a creature that was dealt damage this turn"

        %{"what" => state} when state in ["attacking", "blocking", "tapped", "legendary"] ->
          "a #{state} permanent"

        %{"what" => "a" <> _ = what} ->
          what

        _ ->
          nil
      end

    with true <- phrase != nil,
         {:ok, object} <- Object.read(phrase),
         {:ok, requirement} <- Object.requirement(object),
         filters when filters != nil <- filters_of(requirement) do
      tense = if said["verb"] in ["was", "had", "wasn't"], do: :was, else: :now
      condition = {:target_fits, tense, it, filters}
      negated? = said["verb"] in ["isn't", "wasn't"]
      {if(negated?, do: {:not, condition}, else: condition), said["then"]}
    else
      _ -> nil
    end
  end

  defp fits(_text, _ctx), do: nil

  defp filters_of(:creature), do: [{:types, [:creature]}]
  defp filters_of({:creature, filters}), do: [{:types, [:creature]} | filters]
  defp filters_of({:permanent, filters}), do: filters
  defp filters_of(_requirement), do: nil

  # The effects of `then` only if the condition holds; with "instead", in place of the
  # effect before.
  defp conditional(ctx, condition, then) do
    last = length(ctx.effects) - 1

    case {String.replace_suffix(then, " instead", ""), Enum.at(ctx.effects, last)} do
      {^then, _} ->
        inner = sentences([then], %{ctx | effects: []})
        effects = ctx.effects ++ [{:if, about(condition, inner), inner.effects, []}]

        # 702.33d: targets it has only if it's kicked, or the gift promised, after the others
        # (`kicked_targets`).
        if condition in [:kicked, :gifted] and Map.get(ctx, :is_spell, false) and
             length(inner.targets) > length(ctx.targets),
           do:
             inner
             |> Map.merge(%{targets: ctx.targets, effects: effects})
             |> Map.put(:kicked_targets, inner.targets),
           else: %{inner | effects: effects}

      {"it deals twice that much damage to itself", {:bite, i, i, nil}} ->
        replace_last(ctx, condition, [{:bite, i, i, :twice}])

      {"it deals " <> amount, {:damage, _, to}} ->
        # (To the creature it was going to deal damage to.)
        amount = String.replace_suffix(amount, " to that creature", "")
        replace_last(ctx, condition, [{:damage, damage_said(amount), to}])

      {"~ deals " <> amount, {:damage, _, to}} ->
        amount =
          if to == :each_opponent,
            do: String.replace_suffix(amount, " to each opponent", ""),
            else: amount

        replace_last(ctx, condition, [{:damage, damage_said(amount), to}])

      # "If this spell was kicked, the creature you control deals twice that much damage instead."
      {"the creature you control deals twice that much damage", {:bite, a, b, nil}} ->
        replace_last(ctx, condition, [{:bite, a, b, :twice}])

      # "You may search your library for a basic land card, reveal it, then shuffle and put that card
      # on top. If you control a Dragon, put that card onto the battlefield tapped instead."
      {"put that card onto the battlefield tapped", {:may, who, [{search, filters, to}], [], []}}
      when search in [:search_land, :search_card] ->
        found = {search, filters, :battlefield_tapped}
        may = {:may, who, [{:if, condition, [found], [{search, filters, to}]}], [], []}
        %{ctx | effects: List.replace_at(ctx.effects, last, may)}

      # "Search your library for a Vehicle card ... put it into your hand. If this spell was
      # cast from a graveyard, put that card onto the battlefield instead."
      {"put that card onto the battlefield", {:search_card, filters, :hand}} ->
        replace_last(ctx, condition, [{:search_card, filters, :battlefield}])

      # "Creatures you control get +1/+1 until end of turn. If this spell was kicked, those
      # creatures get +2/+1 until end of turn instead."
      {"those creatures " <> _ = instead, {:each, requirement, _}} ->
        inner = sentences([instead], %{ctx | effects: [], those: requirement})
        replace_last(ctx, condition, inner.effects)

      # "If this spell was kicked, instead any number of target creatures you control gain
      # indestructible": other targets, chosen only if it's kicked (`kicked_targets`, which
      # take the place of all of the printed ones). "If the gift was promised, instead return
      # up to three target creature cards ...": the same of a gift (702.174).
      {instead, _}
      when condition in [:kicked, :gifted] and last == 0 and
             (ctx.targets != [] or is_map_key(ctx, :is_spell)) and
             binary_part(instead, 0, 5) != "that " ->
        inner = sentences([instead], %{ctx | effects: [], targets: []})

        # ("Counter it unless its controller pays {4} instead": of the same target.)
        if inner.targets == [],
          do: replace_last(ctx, condition, sentences([instead], %{ctx | effects: []}).effects),
          else:
            replace_last(Map.put(ctx, :kicked_targets, inner.targets), condition, inner.effects)

      # "Return up to two target creature cards ... If the gift was promised, instead return
      # up to three target creature cards ...": in place of everything before, each of which is
      # for one of the printed targets.
      {instead, _}
      when condition in [:kicked, :gifted] and ctx.targets != [] and
             length(ctx.effects) == length(ctx.targets) and
             binary_part(instead, 0, 5) != "that " ->
        inner = sentences([instead], %{ctx | effects: [], targets: []})

        if inner.targets == [],
          do: throw({:unsupported, then}),
          else:
            ctx
            |> Map.put(:kicked_targets, inner.targets)
            |> Map.put(:effects, [{:if, condition, inner.effects, ctx.effects}])

      # Anything else that names no new target: "that creature gets -5/-5 until end of turn
      # instead", "draw two cards instead".
      {instead, _} ->
        inner = sentences([instead], %{ctx | effects: []})

        if length(inner.targets) != length(ctx.targets) or last < 0,
          do: throw({:unsupported, then})

        # "You draw two cards and lose 2 life. If ..., instead you draw two cards and each opponent
        # loses 2 life.": said from the start again, all of it in place of all of that.
        said = Enum.take(ctx.effects, -length(inner.effects))

        if length(said) > 1 and hd(said) == hd(inner.effects) do
          before = Enum.drop(ctx.effects, -length(said))
          %{ctx | effects: before ++ [{:if, condition, inner.effects, said}]}
        else
          replace_last(ctx, condition, inner.effects)
        end
    end
  end

  # "4 damage", "X plus 2 damage".
  defp damage_said(text) do
    case Regex.run(~r/^#{@number}(?: plus (\d+))? damage$/, text) do
      [_, n] -> number(n)
      [_, "X", more] -> {:amount, {:plus, String.to_integer(more), :x}}
      _ -> throw({:unsupported, "deals " <> text})
    end
  end

  defp reveal_until_graveyard(sentence, rest, ctx) do
    case Regex.run(
           ~r/^(each opponent|you) reveals? cards from the top of (?:their|your) library until (?:they|you) reveal an? (\w+) card, then puts? those cards into (?:their|your) graveyard$/,
           sentence
         ) do
      [_, who, kind] ->
        who = if who == "you", do: :you, else: :each_opponent
        kind = known(@types, kind, "card type")
        sentences(rest, emit(ctx, {:reveal_until, kind, :all_to_graveyard, who}))

      nil ->
        sentences_plain([sentence | rest], ctx)
    end
  end

  defp sentences_plain([], ctx), do: ctx

  # "Mill seven cards. Then put ...": "then" only orders them (608.2c).
  # "Then you may exile ... If you do, ...": an optional action with what follows it.
  defp sentences_plain(["then you may " <> action, "if you do, " <> _ = then | rest], ctx),
    do: sentences(["you may " <> action, then | rest], ctx)

  defp sentences_plain(["then you may " <> action, "when you do, " <> _ = then | rest], ctx),
    do: sentences(["you may " <> action, then | rest], ctx)

  # ("Then put any number of land cards from among them ... and the rest into your graveyard":
  # of cards looked at, each place in turn.)
  defp sentences_plain(["then " <> sentence | rest], ctx) do
    if looked?(ctx) and String.starts_with?(sentence, "put ") and
         String.contains?(sentence, " from among them "),
       do: sentences([sentence | rest], ctx),
       else: sentences_plain([sentence | rest], ctx)
  end

  defp sentences_plain([sentence | rest], ctx) do
    ctx = %{ctx | subject: ctx.actor}

    ctx =
      case sentence(sentence, ctx) do
        # "At the beginning of the next end step, [several things]": all of them then.
        :clauses when binary_part(sentence, 0, 7) == "at the " ->
          clause(sentence, ctx)

        :clauses ->
          sentence
          |> String.split(
            ~r/,? then |, (?=you (?:gain|lose|draw) )|,? and (?=you |draws? |loses? |gains? \d|gains? control |discards? |tap |untap |scry |exile the top |that player |create |attach |put |transform |return target |~ (?:can't|gets|gains|has|loses) )|,(?: and)? (?=it (?:gains|becomes) )|(?<=on ~) and (?=it gains )| and (?=it (?:(?:deals|gets) |gains «))|, (?=(?:draws?|discards?) \w+ cards?(?:,|$))| and (?=returns to )/
          )
          |> Enum.reduce(ctx, &clause/2)

        ctx ->
          ctx
      end

    sentences(rest, ctx)
  end

  # Sentences read whole, before splitting into clauses.
  defp sentence(text, ctx) do
    cond do
      # 614.1c: "The next time one or more enchantment creatures you control enter this turn,
      # each enters with two additional +1/+1 counters on it."
      match =
          Regex.run(
            ~r/^the next time one or more (.+?) enter this turn, each enters with #{@number} additional (\S+) counters? on it$/,
            text
          ) ->
        [_, object, n, kind] = match

        with {:ok, %Object{determiner: nil} = object} <- Object.read(object),
             {:ok, requirement} <- Object.requirement(object) do
          emit(ctx, {:next_enter_with, requirement, %{counter_kind(kind) => number(n)}})
        else
          _ -> throw({:unsupported, text})
        end

      # "For each of them, put your choice of a reach counter, a vigilance counter, or a trample
      # counter on it": of the tokens just created, one after another.
      match = ctx.token && Regex.run(~r/^for each of them, put your choice of (.+) on it$/, text) ->
        kinds =
          for kind <- String.split(Enum.at(match, 1), ~r/,? or |, /) do
            case Regex.run(~r/^an? (.+) counter$/, kind) do
              [_, kind] -> counter_kind(kind)
              nil -> throw({:unsupported, text})
            end
          end

        put = {:put_counters, :chosen, 1, :each}
        emit(ctx, {:each_token, {:choose_quality, kinds, put}})

      # 101.2: "Your opponents can't cast spells with the same mana value as that spell until your
      # next turn."
      text ==
        "your opponents can't cast spells with the same mana value as that spell until your next turn" and
          ctx.it == :subject ->
        spells = {:spell, [{:mana_value, {:amount, {:mana_value, :subject}}}]}
        emit(ctx, {:opponents_cant_cast, spells, :your_next_turn})

      # "Defending player chooses a nonland card in your graveyard. Return that card to your
      # hand.": with two players, the opponent, from whose side it's in an opponent's graveyard.
      match = Regex.run(~r/^defending player chooses an? (.+ card) in your graveyard$/, text) ->
        with {:ok, object} <- Object.read("a #{Enum.at(match, 1)} from an opponent's graveyard"),
             {:ok, requirement} <- Object.requirement(object) do
          Map.put(ctx, :opponent_chose, requirement)
        else
          _ -> throw({:unsupported, text})
        end

      text == "return that card to your hand" and is_map_key(ctx, :opponent_chose) ->
        {requirement, ctx} = Map.pop(ctx, :opponent_chose)
        put = {:by, :opponent, {:put_chosen, requirement, {1, 1}, :hand}}
        emit(%{ctx | it: :returned}, put)

      # Ram Through: the damage over lethal goes to the player instead.
      text ==
          "if the creature you control has trample, excess damage is dealt to that creature's controller instead" ->
        case Enum.split(ctx.effects, -1) do
          {before, [{:bite, a, b, nil}]} ->
            %{ctx | effects: before ++ [{:bite, a, b, :trample_excess}]}

          _ ->
            throw({:unsupported, text})
        end

      # 506.3: said of the token an effect just created.
      text == "the token enters tapped and attacking" and
          match?({:create_copies, _, _, _, nil}, last_created(ctx)) ->
        {:create_copies, n, what, except, nil} = last_created(ctx)
        copies = {:create_copies, n, what, except, :attacking}
        %{ctx | effects: List.replace_at(ctx.effects, -1, copies)}

      # "Create X 2/2 ... tokens. They gain menace and haste until end of turn": each of them.
      String.starts_with?(text, ["they gain ", "those tokens gain "]) and last_created(ctx) != nil ->
        gain = String.replace(text, ~r/^(?:they|those tokens) gain /, "it gains ")
        gained = sentences_plain([gain], %{ctx | it: :token})
        %{gained | it: ctx.it}

      # "Untap all attacking creatures. They gain trample until end of turn": those creatures.
      String.starts_with?(text, "they gain ") and match?({:creature, _}, ctx.those) ->
        gain = String.replace_prefix(text, "they gain ", "those creatures gain ")
        sentences_plain([gain], ctx)

      # 603.7: "Whenever that creature deals combat damage to a player this combat, ...": a
      # delayed triggered ability about the creature the effect before it acted on
      # (`{:delayed, trigger, what}`), lasting, as the others, until the turn ends.
      match =
          is_integer(ctx.it) &&
            Regex.run(
              ~r/^whenever (?:it|that creature) (.+? this (?:turn|combat)), (.+)$/,
              text
            ) ->
        [_, event, then] = match

        event =
          case Trigger.delayed("~ " <> event) do
            {:ok, event} -> event
            :error -> throw({:unsupported, event})
          end

        # "It" is that creature, the delayed ability's source.
        overrides =
          Map.merge(%{it: nil}, Map.take(trigger_override(event), [:it, :event_amount]))

        then = String.split(then, "; ")
        inner = sentences(then, Map.merge(%{ctx | effects: [], targets: []}, overrides))
        trigger = %{when: event, targets: inner.targets, effects: inner.effects}
        inner = Map.merge(inner, Map.take(ctx, [:it]))
        emit(%{inner | effects: ctx.effects, targets: ctx.targets}, {:delayed, trigger, ctx.it})

      # 603.7: "When that token leaves the battlefield, ...", about the token just created.
      match =
          (ctx.it == :token or ctx.token != nil) &&
            Regex.run(~r/^when that token (.+?), (.+)$/, text) ->
        [_, verb, then] = match
        inner = clause(then, %{ctx | effects: [], targets: [], it: nil})
        if inner.targets != [], do: throw({:unsupported, text})

        trigger = %{
          when: on("~ " <> verb),
          once: true,
          until: :triggered,
          targets: [],
          effects: inner.effects
        }

        emit(ctx, {:delayed, trigger, :token})

      # 603.7: "Whenever a nontoken creature you control dies this turn, ...", a delayed
      # triggered ability.
      match =
          Regex.run(~r/^whenever (.+? this turn), (.+)$/, text) || until_whenever(text) ->
        [until, event, then] = match
        until = if is_list(until), do: until, else: []

        event =
          case Trigger.delayed(event) do
            {:ok, event} -> event
            :error -> throw({:unsupported, event})
          end

        # "It" and "that player" are what the event happened to, not what was mentioned before.
        overrides = Map.merge(%{it: nil, player: nil}, trigger_override(event))

        inner =
          sentences(
            String.split(then, "; "),
            Map.merge(%{ctx | effects: [], targets: []}, overrides)
          )

        trigger =
          Map.merge(
            %{when: event, targets: inner.targets, effects: inner.effects},
            Map.new(until)
          )

        emit(%{ctx | tokens: inner.tokens}, {:delayed, trigger, :you})

      # "~ also deals 2 damage to that permanent's controller".
      String.starts_with?(text, "~ also deals ") ->
        sentences([String.replace_prefix(text, "~ also deals", "~ deals")], ctx)

      # "Each opponent attacking that player does the same": the effect before it, for each
      # opponent of its controller who attacked the player an Aura is on.
      text == "each opponent attacking that player does the same" and ctx.effects != [] ->
        {effects, [last]} = Enum.split(ctx.effects, -1)
        %{ctx | effects: effects ++ [last, {:as_each, :attackers_of_enchanted, last}]}

      # "Draw a card if you control the creature with the greatest power ...": the effect
      # only if the condition holds as it resolves.
      trailing = trailing_condition(text) ->
        {then, condition} = trailing
        inner = sentences([then], %{ctx | effects: []})
        %{inner | effects: ctx.effects ++ [{:if, about(condition, inner), inner.effects, []}]}

      # 603.7c: "When you next cast a creature spell this turn, ...": a delayed triggered
      # ability that triggers only the next time. "When it dies this turn, ...": one about
      # the object "it" is, which is its source (`{:delayed, trigger, what}`).
      match = Regex.run(~r/^when (?:(\w+) next|(it|that creature)) (.+? this turn), (.+)$/, text) ->
        {event, what} =
          case match do
            [_, who, "", event, _] -> {who <> " " <> event, :you}
            [_, "", _, event, _] when is_integer(ctx.it) -> {"~ " <> event, ctx.it}
            _ -> throw({:unsupported, text})
          end

        event =
          case Trigger.delayed(event) do
            {:ok, event} -> event
            :error -> throw({:unsupported, event})
          end

        then = List.last(match)
        overrides = Map.take(trigger_override(event), [:it])
        then = String.split(then, "; ")
        inner = sentences(then, Map.merge(%{ctx | effects: [], targets: []}, overrides))
        trigger = %{when: event, targets: inner.targets, effects: inner.effects, once: true}
        inner = Map.merge(inner, Map.take(ctx, [:it]))
        emit(%{inner | effects: ctx.effects, targets: ctx.targets}, {:delayed, trigger, what})

      # 701.28: a Saga's last chapter, "Exile this Saga, then return it to the battlefield
      # transformed under your control."; "Exile Jill, then return it to the battlefield
      # transformed under its owner's control."
      match =
          Regex.run(
            ~r/^exile ~, then return it to the battlefield transformed under (your|its owner's) control$/,
            text
          ) ->
        if Enum.at(match, 1) == "your",
          do: emit(ctx, {:exile_return_transformed}),
          else: emit(ctx, {:exile_return_transformed, :owner})

      # 701.42a: "exile them, then meld them into Brisela, Voice of Nightmares": "them" are
      # the permanents the ability's intervening "if" clause names (`{:own_and_control, _}`).
      match = Regex.run(~r/^exile them, then meld them into (.+)$/, text) ->
        emit(ctx, {:meld, Enum.at(match, 1)})

      # A transformed Saga's last chapter, "Exile Shiva, then return it to the battlefield
      # (front face up)": a new object under its owner's control (712.8a: front face up).
      text == "exile ~, then return it to the battlefield" ->
        emit(ctx, {:blink, :source})

      # 701.19: searching for a land (fetch lands, landscapes, landcycling), or for a card
      # of a kind ("an Aura card", "a basic Plains card or a creature card with mana value 1
      # or less"); "up to two basic Forest cards, reveal them, put one onto the battlefield
      # tapped and the other into your hand": one search for each, which comes to the same
      # (the choice of two, then where each goes).
      match =
          Regex.run(
            ~r/^search your library for (.+?),(?: reveal (?:it|that card|them|those cards),)?(?: and)? (?:put|exile) (.+), then shuffle$/,
            text
          ) ->
        [_, object, put] = match
        search(ctx, Lexer.lex(object), put, text)

      # 701.19: "Search your library and/or graveyard for a creature card with mana value X or
      # less and put it onto the battlefield. If you search your library this way, shuffle.":
      # a card of the graveyard taken, or the library searched (`{:search_zones, take,
      # search}`).
      match =
          Regex.run(
            ~r/^search your (library and\/or graveyard|graveyard, hand, and\/or library) for (.+?)(?:, reveal it,)? and put it (onto the battlefield|into your hand)$/,
            text
          ) ->
        [_, zones, object, to] = match
        said = "search your library for #{object}, put it #{to}, then shuffle"
        library = sentence(said, %{ctx | effects: []})

        with [search] <- library.effects,
             {:ok, card} <- Object.read(object <> " from your graveyard"),
             {:ok, {:card_in_your_graveyard, _, _} = requirement} <- Object.requirement(card) do
          take = {:put_chosen, requirement, {1, 1}, search_to(to, text)}

          case {zones, requirement} do
            {"library and/or graveyard", _} ->
              emit(ctx, {:search_zones, take, search})

            # From the hand, too: a card of that name.
            {_, {_, :any, [{:named, name}]}} when to == "onto the battlefield" ->
              hand = {:put_from_hand, name, nil, false}
              emit(ctx, {:may, :you, [hand], [], [{:search_zones, take, search}]})

            _ ->
              throw({:unsupported, text})
          end
        else
          _ -> throw({:unsupported, text})
        end

      # "Search your library for a red or white instant card with mana value 4 or less and
      # cast that card without paying its mana cost. Then shuffle.": the search shuffles.
      match =
          Regex.run(
            ~r/^search your library for (.+?) and cast (it|that card) (without paying its mana cost)$/,
            text
          ) ->
        [_, object, them, how] = match
        search(ctx, Lexer.lex(object), "#{them} #{how}", text)

      # "Search your library for a basic land card, reveal it, then shuffle and put that card
      # on top": the shuffle comes first, so the card is on top afterwards (701.19a).
      match =
          Regex.run(
            ~r/^search your library for (.+?),(?: reveal (?:it|that card),)? then shuffle and put (it|that card) on top$/,
            text
          ) ->
        [_, object, them] = match
        search(ctx, Lexer.lex(object), "#{them} on top of your library", text)

      # Morbid and the like: "~ deals 5 damage instead if a creature died this turn", "If you
      # cast ~ during your main phase, ~ deals 3 damage to each creature and each player
      # instead": the effect before it, unless the condition holds as it resolves.
      match =
          Regex.run(~r/^(.+) instead if (.+)$/, text) ||
            Regex.run(~r/^if ([^,]+), (.+) instead$/, text) ->
        {condition, then} =
          case match do
            [_, "if " <> _ = then, condition] ->
              {condition, then}

            [_, condition, then] ->
              if String.starts_with?(text, "if "), do: {condition, then}, else: {then, condition}
          end

        instead(ctx, about(condition(condition), ctx), then)

      if_ctx = if_condition(text, ctx) ->
        if_ctx

      # "If an ability of an artifact, creature, or planeswalker is countered this way, that
      # permanent ...": the countered ability's source, if it's one of those.
      match = Regex.run(~r/^if an ability of (an? .+) is countered this way, (.+)$/, text) ->
        [_, object, then] = match
        requirement = object_requirement(Object.read(object) |> elem(1), text)
        inner = sentences([then], %{ctx | effects: [], it: :each})

        emit(
          %{inner | effects: ctx.effects, it: ctx.it},
          {:countered_source, requirement, inner.effects}
        )

      # "If a player is dealt damage this way, they can't gain life for the rest of the game":
      # the target of the damage, if it's a player and was dealt any.
      text ==
        "if a player is dealt damage this way, they can't gain life for the rest of the game" and
          match?({:damage, _, i} when is_integer(i), List.last(ctx.effects)) ->
        {:damage, _, i} = List.last(ctx.effects)
        emit(ctx, {:if, {:player_damaged, i}, [{:player_has, :cant_gain_life, i}], []})

      # "If a creature is destroyed this way, you gain life equal to its toughness": only if
      # the target last destroyed was (701.8b: not if indestructible or regenerated).
      (match = Regex.run(~r/^if (?:a|an|that) [a-z ]+ is destroyed this way, (.+)$/, text)) &&
          last_destroyed(ctx.effects) != nil ->
        i = last_destroyed(ctx.effects)
        inner = sentences([Enum.at(match, 1)], %{ctx | effects: [], it: i})
        %{inner | effects: ctx.effects ++ [{:if, {:destroyed, i}, inner.effects, []}]}

      # "For each creature you control with power greater than that creature's base power,
      # put ... on that creature equal to the difference": the effect on each of them.
      (match = Regex.run(~r/^for each ([^,]+), (.+ that creature.*)$/, text)) &&
          match?({:ok, %{determiner: nil}}, Object.read(Enum.at(match, 1))) ->
        [_, object, then] = match
        {:ok, object} = Object.read(object)

        {object, ctx} =
          with(
            {:ok, o, ctx} <- controller_targets(object, ctx),
            do: {o, ctx},
            else: (_ -> {object, ctx})
          )

        requirement = object_requirement(object, text)
        inner = sentences([then], %{ctx | effects: [], it: :each})
        actions = Enum.map(inner.effects, &difference(&1, requirement, text))
        each(%{inner | effects: ctx.effects, it: ctx.it}, requirement, actions)

      # "You lose 1 life unless an opponent has 10 or less life", "sacrifice it unless it
      # escaped".
      (match = Regex.run(~r/^([^,]+) unless ([^,]+)$/, text)) &&
          Conditions.read(Enum.at(match, 2)) != :error ->
        [_, then, unless] = match
        inner = sentences_plain([then], %{ctx | effects: []})
        condition = {:not, condition(unless)}
        %{inner | effects: ctx.effects ++ [{:if, about(condition, inner), inner.effects, []}]}

      # 701.19c: "can't be regenerated", for the creature just dealt damage or destroyed.
      text == "a creature dealt damage this way can't be regenerated this turn" ->
        case List.last(ctx.effects) do
          {:damage, _, to} when is_integer(to) ->
            emit(ctx, {:if, {:damaged, to}, [{:grant, [:cant_be_regenerated], to}], []})

          _ ->
            throw({:unsupported, text})
        end

      # Before it's destroyed, so the creature is there to see (608.2h).
      text == "you lose life equal to that creature's toughness" and
          match?({:destroy, _}, List.last(ctx.effects)) ->
        {effects, [{:destroy, i} = destroy]} = Enum.split(ctx.effects, -1)
        %{ctx | effects: effects ++ [{:lose_life_equal, :toughness, i}, destroy]}

      # 701.19c: of the creature, or each of those, just destroyed.
      text in [
        "it can't be regenerated",
        "they can't be regenerated",
        "a creature destroyed this way can't be regenerated"
      ] ->
        {effects, last} = Enum.split(ctx.effects, -1)

        case last do
          [{:destroy, i} = destroy] ->
            %{ctx | effects: effects ++ [{:grant, [:cant_be_regenerated], i}, destroy]}

          [{:each, requirement, [{:destroy, :each}] = actions}] ->
            actions = [{:grant, [:cant_be_regenerated], :each} | actions]
            %{ctx | effects: effects ++ [{:each, requirement, actions}]}

          _ ->
            throw({:unsupported, text})
        end

      # "For each creature exiled this way, its controller searches their library for a basic
      # land card. Those players put those cards onto the battlefield tapped, then shuffle."
      # (joined by `effect/3`): what the controller of each permanent an event of the spell's
      # happened to does.
      match =
          Regex.run(~r/^for each (\w+) (\w+) this way, its controller searches their (.+)$/, text) ->
        [_, object, verb, search] = match
        events = this_way("a #{object}", verb, text)
        inner = sentences(["search your " <> search], %{ctx | effects: []})
        %{inner | effects: ctx.effects ++ [{:controllers_this_way, events, inner.effects}]}

      # "Put target creature card from a graveyard onto the battlefield under your control.
      # You lose life equal to that card's mana value": read from the card before it moves
      # (it's the same card either way).
      text in [
        "you lose life equal to that card's mana value",
        "you lose life equal to its mana value"
      ] and
          match?({:return_to_battlefield, i} when is_integer(i), List.last(ctx.effects)) ->
        {effects, [{:return_to_battlefield, i} = put]} = Enum.split(ctx.effects, -1)
        %{ctx | effects: effects ++ [{:lose_life_equal, :mana_value, i}, put]}

      true ->
        :clauses
    end
  end

  # The effect that just created tokens, if the last one did ("the token enters tapped and
  # attacking", "they gain haste until end of turn").
  defp last_created(%{effects: effects}) do
    case List.last(effects) do
      effect
      when elem(effect, 0) in [:create_tokens, :create_tapped_tokens] or
             elem(effect, 0) in [:create_attacking_tokens, :create_copies] ->
        effect

      _ ->
        nil
    end
  end

  # The events ("a creature is exiled") that "exiled this way" says the spell did.
  defp this_way(object, verb, text) do
    case Trigger.read("#{object} is #{verb} from the battlefield") do
      {:ok, events} -> events
      :error -> throw({:unsupported, text})
    end
  end

  # The effect just read, replaced by `effects` if the condition holds as it resolves.
  # What "it", "they" and "those creatures" are after cards from among those milled or looked
  # at are put onto the battlefield: what entered.
  defp entered_from_among(ctx, to) when to in [:battlefield, :battlefield_tapped],
    do: %{ctx | it: :entered, those: {:permanent, [{:ids, :entered}]}}

  defp entered_from_among(ctx, _to), do: ctx

  defp replace_last(ctx, condition, effects) do
    {before, [last]} = Enum.split(ctx.effects, -1)
    %{ctx | effects: before ++ [{:if, condition, effects, [last]}]}
  end

  # The effect just read, replaced by `then` if the condition holds as it resolves.
  defp instead(ctx, condition, then) do
    {effects, [last]} = Enum.split(ctx.effects, -1)

    inner =
      case {Regex.run(~r/^~ deals #{@number} damage$/, then), last} do
        # "~ deals 5 damage instead": to the same target.
        {[_, n], {:damage, _, to}} -> %{ctx | effects: [{:damage, number(n), to}]}
        {nil, _} -> sentences_plain([then], %{ctx | effects: []})
        _ -> throw({:unsupported, then})
      end

    %{inner | effects: effects ++ [{:if, condition, inner.effects, [last]}]}
  end

  @search_to %{
    "without paying its mana cost" => :cast_free,
    "onto the battlefield" => :battlefield,
    "onto the battlefield tapped" => :battlefield_tapped,
    "onto the battlefield with seven charge counters on it" => {:battlefield_with, %{charge: 7}},
    "onto the battlefield attached to ~" => {:battlefield_attached, :source},
    "into your hand" => :hand,
    "into your graveyard" => :graveyard,
    "on top of your library" => :library_top,
    "face down" => :exile,
    "into exile" => :exile
  }

  # What's searched for (a count of cards of a kind, `search_cards/2`) and where each card
  # found is put: one search for each card the count allows.
  defp search(ctx, tokens, put, text) do
    {count, kinds} =
      case Enum.split(tokens, -3) do
        # "Up to two basic land cards and/or Town cards with different names": each of either kind.
        {tokens, [{:word, "with"}, {:word, "different"}, {:word, "names"}]} ->
          tokens = for t <- tokens, do: if(t == {:word, "and/or"}, do: {:word, "or"}, else: t)
          {count, [kind]} = search_cards(tokens, text)

          groups =
            case kind do
              {:cards, groups} -> groups
              # "Basic land cards with different names".
              {:land, %{types: :any, basic: true}} -> [[{:supertype, :basic}, {:types, [:land]}]]
              _ -> throw({:unsupported, text})
            end

          {count, [{:cards, for(g <- groups, do: g ++ [:different_names])}]}

        _ ->
          search_cards(tokens, text)
      end

    kinds = Enum.map(kinds, &same_name_as_target(&1, ctx, text))
    number = if count == {0, :any}, do: :any, else: search_count(count, kinds, text)
    them = if number == 1, do: "(?:it|that card)", else: "(?:them|those cards)"

    kinds =
      if number == :any or length(kinds) == number,
        do: kinds,
        else: List.duplicate(hd(kinds), number)

    # "Exile them", face up.
    put = if put =~ ~r/^#{them}$/, do: put <> " into exile", else: put

    # 406.3: only the player who searched for it knows what it is.
    ctx = if put =~ ~r/^#{them} face down$/, do: emit(ctx, {:exiling_face_down, :you}), else: ctx

    case {Regex.run(~r/^#{them} (.+)$/, put), Regex.run(~r/^one (.+) and the other (.+)$/, put)} do
      # "Any number of colorless nonland cards": found one after another until the player
      # stops, then the library is shuffled.
      {[_, to], nil} when number == :any and length(kinds) == 1 ->
        emit(ctx, search_effect(hd(kinds), {:any, search_to(to, text)}))

      {[_, to], nil} ->
        to = search_to(to, text)

        ctx =
          case to do
            :exile -> %{ctx | it: :exiled}
            to when to in [:battlefield, :battlefield_tapped] -> %{ctx | it: :entered}
            _ -> ctx
          end

        Enum.reduce(kinds, ctx, &emit(&2, search_effect(&1, to)))

      {nil, [_, to, other]} when number == 2 ->
        [first, second] = kinds

        ctx
        |> emit(search_effect(first, search_to(to, text)))
        |> emit(search_effect(second, search_to(other, text)))

      _ ->
        throw({:unsupported, text})
    end
  end

  defp search_to(to, text), do: Map.get(@search_to, to) || throw({:unsupported, text})

  # "A card" is one search, "two cards" or "up to two cards" two (the player may find
  # fewer: 701.19b), "a Forest card and a Plains card" one for each.
  defp search_count(nil, [_, _ | _] = kinds, _text), do: length(kinds)
  defp search_count(count, [_], _text) when count in [nil, {1, 1}], do: 1
  defp search_count({_, n}, [_], _text) when is_integer(n) and n > 1, do: n
  defp search_count(_count, _kinds, text), do: throw({:unsupported, text})

  # "A creature card with the same name as that creature": the target's.
  defp same_name_as_target({:cards, groups}, %{it: i}, _text) when is_integer(i) do
    named = &if(&1 == {:same_name, :it}, do: {:named, {:target, i}}, else: &1)
    {:cards, for(group <- groups, do: Enum.map(group, named))}
  end

  defp same_name_as_target(kind, _ctx, text) do
    if inspect(kind) =~ ":same_name", do: throw({:unsupported, text}), else: kind
  end

  defp search_effect({:land, land}, to), do: {:search_land, land, to}
  defp search_effect({:cards, groups}, to), do: {:search_card, groups, to}

  # "A Bird or basic land card", "a snow permanent card, a legendary card, or a Saga card":
  # alternatives for one card (the count is the first's); "an Aura card and/or an Equipment
  # card", "a Forest card and a Plains card": a card of each. Each kind is a group of
  # requirements a card must all meet (`Doppelgang.Target.card_holds?/2`); a search is for
  # a card meeting any one group.
  defp search_cards(tokens, text) do
    {object, groups, rest} = search_object(tokens, text)
    more = search_more(rest, text)

    links =
      more
      |> Enum.map(&elem(&1, 0))
      |> Enum.reject(&(&1 == :comma))
      |> Enum.uniq()

    cond do
      more == [] ->
        {object.count, [search_kind(groups)]}

      links == [:or] ->
        {object.count, [search_kind(groups ++ Enum.flat_map(more, &elem(&1, 1)))]}

      links == [:and] ->
        {object.count, Enum.map([groups | Enum.map(more, &elem(&1, 1))], &search_kind/1)}

      true ->
        throw({:unsupported, text})
    end
  end

  defp search_more([], _text), do: []

  defp search_more([connective | more], text) do
    {link, more} =
      case {connective, more} do
        {{:word, "or"}, _} -> {:or, more}
        {{:word, c}, _} when c in ["and", "and/or"] -> {:and, more}
        {:comma, [{:word, "or"} | rest]} -> {:or, rest}
        {:comma, [{:word, c} | rest]} when c in ["and", "and/or"] -> {:and, rest}
        {:comma, _} -> {:comma, more}
        _ -> throw({:unsupported, text})
      end

    {object, groups, rest} = search_object(more, text)
    if object.count != nil, do: throw({:unsupported, text})
    [{link, groups} | search_more(rest, text)]
  end

  defp search_object(tokens, text) do
    case Object.parse(tokens) do
      {:ok, object, rest} ->
        {object, rest} = search_named(object, rest)
        {object, search_groups(object, text), rest}

      :error ->
        throw({:unsupported, text})
    end
  end

  # "A card named ~".
  defp search_named(object, [{:word, "named"}, :self | rest]),
    do: {%{object | qualifiers: object.qualifiers ++ [{:named, :self}]}, rest}

  # "A land card with a basic land type" (305.6): any of the five.
  defp search_named(object, [
         {:word, "with"},
         {:word, "a"},
         {:supertype, :basic},
         {:type, :land},
         {:word, "type"} | rest
       ]) do
    types = {:subtypes, ~w(plains island swamp mountain forest)a}
    {%{object | qualifiers: object.qualifiers ++ [types]}, rest}
  end

  defp search_named(object, rest), do: {object, rest}

  # One group for each noun the object may be ("an artifact or Dragon card"), each with
  # the object's adjectives and qualifiers; "basic" is a land's only.
  defp search_groups(%Object{alternatives: others} = object, text) do
    groups = for noun <- object.nouns, do: search_group(object, noun, text)
    groups ++ Enum.flat_map(others, &search_groups(&1, text))
  end

  defp search_group(object, noun, text) do
    kinds =
      for token <- noun, token != {:noun, :card} do
        case token do
          {:type, t} -> {:types, [t]}
          {:subtype, s} -> {:subtypes, [s]}
          {:noun, :permanent} -> :permanent
          _ -> throw({:unsupported, text})
        end
      end

    lands? =
      {:types, [:land]} in kinds or
        match?([{:subtypes, [t]}] when is_map_key(@land_mana, t), kinds)

    adjectives =
      if lands?, do: object.adjectives, else: object.adjectives -- [{:supertype, :basic}]

    if length(object.nouns) > 1 and Enum.any?(adjectives, &(&1 != {:supertype, :basic})),
      do: throw({:unsupported, text})

    filters = kinds ++ adjectives ++ object.qualifiers
    if Enum.all?(filters, &search_filter?/1), do: filters, else: throw({:unsupported, text})
  end

  # The requirements `Doppelgang.Target.card_holds?/2` checks.
  @search_filters ~w(types subtypes name_unlike not_type not_subtype colours not_colour supertype
                     not_supertype with named same_name mana_costs)a
  @search_qualities ~w(no_abilities permanent colourless multicoloured monocoloured historic)a

  defp search_filter?({:max_mana_value, {:amount, {:mana_value, :subject}}}), do: true

  defp search_filter?({kind, n}) when kind in [:mana_value, :max_mana_value, :min_mana_value],
    do: is_integer(n) or n == :x

  defp search_filter?({kind, _}), do: kind in @search_filters
  defp search_filter?(quality), do: quality in @search_qualities

  # Plain lands keep their own term (`{:search_land, ...}`, what fetch lands and landcycling
  # are and agents look for); everything else is a search for cards meeting a requirement.
  defp search_kind(groups) do
    basic = Enum.all?(groups, &({:supertype, :basic} in &1))
    plain = Enum.map(groups, &(&1 -- [{:supertype, :basic}]))

    with true <- basic or not Enum.any?(groups, &({:supertype, :basic} in &1)),
         {:ok, types} <- search_land_types(plain) do
      {:land, %{types: types, basic: basic}}
    else
      _ -> {:cards, groups}
    end
  end

  defp search_land_types([[{:types, [:land]}]]), do: {:ok, :any}

  defp search_land_types([[{:types, [:land]}, {:subtypes, types}]]) do
    if Enum.all?(types, &is_map_key(@land_mana, &1)), do: {:ok, types}, else: :error
  end

  defp search_land_types(groups) do
    case for [{:subtypes, [t]}] <- groups, is_map_key(@land_mana, t), do: t do
      types when length(types) == length(groups) -> {:ok, types}
      _ -> :error
    end
  end

  defp land_abilities(types), do: for(t <- types, do: mana_ability([:tap], @land_mana[t]))

  defp land_type(name), do: known(@land_mana_names, String.downcase(name), "land type")

  # "You may" (an optional action): its controller's choice as it resolves, the term
  # `Doppelgang.Resolution` resolves: `{:may, who, action, if_done, if_not}`.
  # A condition on the action ("you may pay {1}{G} if this permanent is attached to a
  # creature you control"): unless it holds, only what happens if it isn't done. "That
  # creature" after it is the one it's attached to.
  defp optional(%Optional{condition: text} = optional, ctx) when text != nil do
    condition = condition(text)
    it = if match?({:attached_to, _}, condition), do: :attached, else: ctx.it
    outer = ctx.effects

    inner =
      optional(%{optional | condition: nil}, %{ctx | effects: [], it: it})

    [{:may, _, _, _, otherwise} = may] = inner.effects
    %{inner | effects: outer ++ [{:if, condition, [may], otherwise}], it: ctx.it}
  end

  # "Its controller may search their library ..." after a target: the controller of that
  # target does it (as it last existed), not the ability's controller.
  defp optional(
         %Optional{who: :subject_controller, action: {:effect, "search " <> _ = text}} = optional,
         ctx
       )
       when is_integer(ctx.it) do
    text =
      text
      |> String.replace("their library", "your library")
      |> String.replace("into their hand", "into your hand")

    text = if optional.then, do: text <> ", then " <> optional.then, else: text
    inner = sentences([text], %{ctx | effects: [], actor: :you})
    wrapped = for effect <- inner.effects, do: {:as_controller_of, ctx.it, effect}
    may = {:may, {:controller_of, ctx.it}, wrapped, [], []}
    %{inner | effects: ctx.effects ++ [may], it: ctx.it, actor: ctx.actor}
  end

  defp optional(%Optional{} = optional, ctx) do
    outer = ctx.effects
    # What they choose to do is done by them: "its controller may draw a card".
    actor_before = ctx.actor
    actor = if optional.who == :subject_controller, do: :subject_controller, else: ctx.actor
    {action, ctx} = optional_action(optional.action, %{ctx | effects: [], actor: actor})

    {then, ctx} =
      cond do
        optional.then == nil ->
          {[], ctx}

        # 603.12: a reflexive triggered ability, with its own targets; "that creature" is
        # still what the ability that made it was about (its subject, or its source).
        optional.reflexive ->
          about = for {k, v} <- Map.take(ctx, [:it, :player]), is_atom(v), into: %{}, do: {k, v}

          about =
            if match?({:sacrifice, _}, optional.action),
              do: Map.put(about, :sacrificed, true),
              else: about

          {trigger, inner} = reflexive(optional.then, Map.merge(Map.take(ctx, [:chose]), about))
          {[{:reflexive, trigger}], %{ctx | tokens: Map.merge(ctx.tokens, inner.tokens)}}

        true ->
          inner = sentences([optional.then], %{ctx | effects: []})

          # "The sacrificed creature's power": of the one just sacrificed, not of a cost.
          effects =
            if match?({:sacrifice, _}, optional.action),
              do:
                inner.effects
                |> replace_term(:cost_sacrificed_power, :sacrificed_power)
                |> replace_term(:cost_sacrificed_mana_value, :sacrificed_mana_value),
              else: inner.effects

          {effects, inner}
      end

    {otherwise, ctx} =
      case optional.otherwise do
        nil ->
          {[], ctx}

        text ->
          inner = sentences([text], %{ctx | effects: []})
          {inner.effects, inner}
      end

    {action, then} = chosen_then(action, then)

    %{
      ctx
      | effects: outer ++ [{:may, optional.who, action, then, otherwise}],
        actor: actor_before
    }
  end

  # "You may attach an Equipment you control to that creature. If you do, unattach it at the
  # beginning of the next end step.": what's to happen later to the one chosen is set up for it
  # as it's chosen (603.7), one of the actions on it, and is about it ("it" is its source).
  defp chosen_then([{:each_chosen, count, requirement, actions}] = action, then) do
    if Enum.any?(then, &match?({:delayed, _, :chosen}, &1)) do
      {later, then} = Enum.split_with(then, &match?({:delayed, _, :chosen}, &1))
      later = for {:delayed, trigger, :chosen} <- later, do: {:delayed, trigger, :each}
      {[{:each_chosen, count, requirement, actions ++ later}], then}
    else
      {action, then}
    end
  end

  defp chosen_then(action, then), do: {action, then}

  defp sentences_optional(all, ctx) do
    {:ok, optional, after_it} = Optional.read(all)
    sentences(after_it, optional(optional, ctx))
  end

  # 107.3: "you may pay {X}" with nothing saying what X is: {1} as many times as they choose,
  # X that many.
  defp optional_action({:pay, {:mana, [:X]}}, ctx),
    do: optional_action({:pay, {:mana_times, [1]}}, ctx)

  defp optional_action({:pay, {:mana, cost}}, ctx), do: {[{:pay_mana, cost}], ctx}

  # How many times it was paid is X ("that many").
  defp optional_action({:pay, {:mana_times, cost}}, ctx),
    do: {[{:pay_mana_times, cost}], %{ctx | chose: true}}

  defp optional_action({:pay, {:energy, n}}, ctx), do: {[{:pay_energy, n}], ctx}
  defp optional_action({:pay, {:life, n}}, ctx), do: {[{:pay_life, n}], ctx}

  defp optional_action({:discard, kind}, ctx), do: {[{:discard_one, kind}], ctx}

  defp optional_action({:sacrifice, object}, ctx) do
    # "That shares a card type with the chosen card": the target chosen before.
    qualifiers =
      for q <- object.qualifiers do
        case q do
          {:shares_card_type, :it} when is_integer(ctx.it) -> {:shares_card_type, ctx.it}
          {:shares_card_type, _} -> throw({:unsupported, "the chosen card"})
          q -> q
        end
      end

    object = %{object | qualifiers: qualifiers}
    {[{:sacrifice_one, object_requirement(object, "sacrifice")}], ctx}
  end

  # The sacrifice first, of one that leaves the mana payable.
  defp optional_action({:pay_and_sacrifice, cost, object}, ctx) do
    requirement = object_requirement(object, "sacrifice")
    {[{:sacrifice_one, {:leaving, cost, requirement}}, {:pay_mana, cost}], ctx}
  end

  defp optional_action({:pay_mana_and_life, cost, n}, ctx),
    do: {[{:pay_life, n}, {:pay_mana, cost}], ctx}

  # The mana is paid once what else there is to do is done.
  defp optional_action({:pay_and, cost, also}, ctx) do
    case optional_action({:effect, also}, ctx) do
      {[{:each_chosen, _, _, _} = chosen], ctx} -> {[chosen, {:pay_mana, cost}], ctx}
      {[{:put_chosen, _, _, _} = chosen], ctx} -> {[chosen, {:pay_mana, cost}], ctx}
      _ -> throw({:unsupported, "pay and " <> also})
    end
  end

  defp optional_action({:remove_counter_each, kind, n, object}, ctx),
    do: {[{:remove_counter_each, kind, n, object_requirement(object, "remove")}], ctx}

  defp optional_action({:collect_evidence, n}, ctx), do: {[{:collect_evidence, n}], ctx}

  defp optional_action({:effect, text}, ctx) do
    inner = sentences(String.split(text, ". "), ctx)
    {inner.effects, inner}
  end

  # "Mill three cards, then you may return ...": an optional action within a sentence.
  defp clause("you may " <> _ = text, ctx) when text != "you may pay any amount of {E}" do
    {:ok, optional, []} = Optional.read([text])
    optional(optional, ctx)
  end

  # "Target creature that player controls", "target card from that player's graveyard",
  # when that player is the opponent (the player dealt combat damage, with two players):
  # one an opponent controls, or from an opponent's graveyard.
  # "Damage to defending player equal to the number of artifacts they control": theirs.
  defp clause(text, ctx) when is_binary(text) do
    text
    |> String.replace(
      ~r/ to defending player equal to (.+) they control$/,
      " to defending player equal to \\1 an opponent controls"
    )
    |> clause_of(ctx)
  end

  defp clause_of(text, %{player: :each_opponent} = ctx) do
    text
    |> String.replace(" that player controls", " an opponent controls")
    |> String.replace(" that player's graveyard", " an opponent's graveyard")
    |> plain_clause(ctx)
  end

  defp clause_of(text, ctx), do: named_clause(text, ctx) || plain_clause(text, ctx)

  # Whole clauses the grammar after them would read in part.
  defp named_clause(text, ctx) do
    cond do
      # 701.5a: "counter target instant spell, sorcery spell, or triggered ability".
      text == "counter target instant or sorcery spell or triggered ability" ->
        i = length(ctx.targets)
        spell = {:spell, [{:types, [:instant, :sorcery]}]}
        target = {:any_of, [{:ability, [:triggered]}, spell]}
        emit(%{ctx | targets: ctx.targets ++ [target]}, {:counter, i})

      # "Target creature deals damage equal to its power to itself."
      match = Regex.run(~r/^(target .+) deals damage equal to its power to itself$/, text) ->
        {i, ctx} = object(Enum.at(match, 1), ctx)
        emit(%{ctx | it: i}, {:bite, i, i, nil})

      # 701.10e: "double the number of each kind of counter on each Spider and legendary creature you
      # control": one that's both once.
      match =
          Regex.run(
            ~r/^double the number of each kind of counter on each (\w+) and legendary creature you control$/,
            text
          ) ->
        type = known(@subtypes, String.downcase(Enum.at(match, 1)), "subtype")
        either = {:any_of, [[subtypes: [type]], [types: [:creature], supertype: :legendary]]}

        emit(
          ctx,
          {:each, {:permanent, [either, {:controller, :you}]}, [{:double_counters, :each, :each}]}
        )

      text == "discard your whole hand" ->
        emit(%{ctx | chose: true}, {:discard_hand, :you, :counted})

      # 118.12: "sacrifice it unless you tap an untapped permanent you control".
      match = Regex.run(~r/^([^,]+) unless you tap an (untapped .+)$/, text) ->
        [_, then, what] = match
        inner = clause(then, %{ctx | effects: []})
        tapped = {:each_chosen, {1, 1}, requirement("an " <> what, [:a]), [{:tap, :each}]}
        emit(%{inner | effects: ctx.effects}, {:may, :you, [tapped], [], inner.effects})

      # 511.2: "Sacrifice that token at end of combat."
      text == "sacrifice that token at end of combat" and ctx.it == :token ->
        emit(ctx, {:sacrifice_at, :end_of_combat, :token})

      # 603.7: "At the beginning of the end step on your next turn, sacrifice that token.": not this
      # turn's.
      match =
          Regex.run(~r/^at the beginning of the end step on your next turn, (.+)$/, text) ->
        inner = clause(Enum.at(match, 1), %{ctx | effects: [], it: :source})
        if inner.targets != ctx.targets, do: throw({:unsupported, text})

        trigger = %{
          when: {:beginning, :end, %{turn: :you, later: true}},
          once: true,
          until: :triggered,
          targets: [],
          effects: inner.effects
        }

        about = if String.ends_with?(text, " that token"), do: :token, else: ctx.it || :you
        emit(ctx, {:delayed, trigger, about})

      # 401.4: "put target exiled card with warp on the bottom of its owner's library".
      text == "put target exiled card with warp on the bottom of its owner's library" ->
        i = length(ctx.targets)
        target = {:card_in_exile, :any, [:warp]}
        emit(%{ctx | targets: ctx.targets ++ [target], it: i}, {:put_on_library, i, :bottom})

      # 508.4: "put target creature card from an opponent's graveyard onto the battlefield under
      # your control tapped and attacking".
      match =
          Regex.run(
            ~r/^(put target .+ graveyard onto the battlefield under your control) tapped and attacking$/,
            text
          ) ->
        inner = clause(Enum.at(match, 1), %{ctx | effects: []})
        [{:return_to_battlefield, i}] = inner.effects
        put = {:return_to_battlefield, i, %{tapped: true, attacking: true}}
        %{inner | effects: ctx.effects ++ [put]}

      # "Return a creature card put into a graveyard this way to the battlefield under your
      # control": of the cards of what the spell destroyed.
      match =
          Regex.run(
            ~r/^return an? (\w+) card put into a graveyard this way to the battlefield under your control$/,
            text
          ) ->
        type = known(@types, Enum.at(match, 1), "card type")
        what = {:card_in_a_graveyard, [type], [:put_there_this_way]}
        emit(%{ctx | it: :entered}, {:put_chosen, what, {1, 1}, :battlefield})

      # "Put a creature card exiled with ~ onto the battlefield under your control with two
      # additional +1/+1 counters on it."
      match =
          Regex.run(
            ~r/^put an? (\w+) card exiled with (?:~|it) onto the battlefield under your control with #{@number} additional (\S+) counters on it$/,
            text
          ) ->
        [_, type, n, kind] = match
        what = {:card_exiled_with_source, [known(@types, type, "card type")], []}
        how = %{counters: %{counter_kind(kind) => number(n)}}
        emit(%{ctx | it: :entered}, {:put_chosen, what, {1, 1}, {:battlefield, how}})

      # 707.12: "Copy it. You may cast the copy without paying its mana cost.": of the card just
      # exiled.
      text == "cast a copy of the exiled card for free" and is_integer(ctx.it) ->
        emit(ctx, {:cast_copy, ctx.it})

      # 613.4d.
      text == "switch ~'s power and toughness until end of turn" ->
        emit(ctx, {:become, %{switch_pt: true}, :source})

      # "~ deals damage equal to the power of the chosen creature or card to target creature".
      match =
          Regex.run(
            ~r/^~ deals damage equal to the power of the chosen creature or card to (target .+)$/,
            text
          ) ->
        {to, ctx} = object(Enum.at(match, 1), ctx)
        emit(ctx, {:damage, {:amount, :chosen_power}, to})

      # 122.8: "move a counter from target permanent you control onto a second target permanent".
      match =
          Regex.run(~r/^move a counter from (target .+?) onto a second (target .+)$/, text) ->
        [_, from, to] = match
        i = length(ctx.targets)
        targets = [requirement(from), {:related, :different, i, requirement(to)}]
        emit(%{ctx | targets: ctx.targets ++ targets}, {:move_one_counter, i, i + 1})

      # "Return each creature card exiled with ~ to the battlefield under its owner's control".
      match =
          Regex.run(
            ~r/^return each (?:(\w+) )?card exiled with ~ to the battlefield under its owner's control$/,
            text
          ) ->
        types =
          if tl(match) == [], do: :any, else: [known(@types, Enum.at(match, 1), "card type")]

        emit(ctx, {:return_cards, {:exiled_with_source, types}, %{}})

      # "Any number of target players each mill half their library, rounded down": with two
      # players, up to two of them.
      match =
          Regex.run(
            ~r/^any number of target players each mill half their library, rounded (up|down)$/,
            text
          ) ->
        i = length(ctx.targets)
        way = if Enum.at(match, 1) == "up", do: "up", else: "down"
        others = [{:up_to, :player}, {:up_to, {:related, :different, i, :player}}]

        inner =
          clause("target player mills half their library, rounded #{way}", %{
            ctx
            | effects: [],
              targets: []
          })

        [{:mill, {:amount, amount}, 0}] = inner.effects

        for j <- [i, i + 1], reduce: %{ctx | targets: ctx.targets ++ others} do
          ctx -> emit(ctx, {:mill, {:amount, replace_term(amount, 0, j)}, j})
        end

      # 122.8: "Put each card exiled with ~ into its owner's graveyard."
      text == "put each card exiled with ~ into its owner's graveyard" ->
        emit(ctx, {:each, {:card_exiled_with_source, :any, []}, [{:put_in_graveyard, :each}]})

      match =
          Regex.run(
            ~r/^return any number of (\w+) cards with different names from your graveyard to the battlefield$/,
            text
          ) ->
        type = known(@card_types, Enum.at(match, 1), "card type")
        what = {:card_in_your_graveyard, [type]}
        emit(ctx, {:put_chosen, what, {0, :any, :different_names}, :battlefield})

      # "(You may) exile a creature card from your graveyard."
      (match = Regex.run(~r/^exile an? (\w+) card from your graveyard$/, text)) &&
          is_map_key(@types, Enum.at(match, 1)) ->
        type = @types[Enum.at(match, 1)]

        emit(
          %{ctx | it: :exiled},
          {:put_chosen, {:card_in_your_graveyard, [type]}, {1, 1}, :exile}
        )

      # "Its controller searches their library for a basic land card, puts it onto the battlefield
      # tapped with a stun counter on it, then shuffles."
      match =
          Regex.run(
            ~r/^its controller must search their (library for .+) to enter tapped and stunned$/,
            text
          ) ->
        i = if is_integer(ctx.it), do: ctx.it, else: throw({:unsupported, text})

        search =
          "search your #{Enum.at(match, 1)}, put it onto the battlefield tapped, then shuffle"

        inner = sentences([search], %{ctx | effects: []})
        to = {:battlefield, %{tapped: true, counters: %{stun: 1}}}

        for effect <- inner.effects, reduce: ctx do
          ctx -> emit(ctx, {:as_controller_of, i, put_elem(effect, 2, to)})
        end

      # "For each opponent, create a tapped token that's a copy of the exiled card attacking that
      # opponent.": with two players, one.
      text ==
          "for each opponent, create a tapped token that's a copy of the exiled card attacking that opponent" ->
        emit(
          %{ctx | it: :token},
          {:create_copies, 1, {:exiled_with_source, :only}, [], :attacking}
        )

      # "Target player shuffles up to four target cards from their graveyard into their library."
      match =
          Regex.run(
            ~r/^target player shuffles up to (\w+) target cards from their graveyard into their library$/,
            text
          ) ->
        i = length(ctx.targets)
        n = number(Enum.at(match, 1))
        card = {:up_to, {:related, :controllers_graveyard, i, {:card_in_a_graveyard, :any}}}
        ctx = %{ctx | targets: ctx.targets ++ [:player | List.duplicate(card, n)]}
        ctx = Enum.reduce(1..n, ctx, &emit(&2, {:shuffle_into_library, i + &1}))
        emit(ctx, {:shuffle_library, i})

      # 701.4: "(you may) behold a Dragon": only one who can.
      match = Regex.run(~r/^behold an? ([A-Z]\w+)$/, text) ->
        subtype = known(@subtypes, String.downcase(Enum.at(match, 1)), "subtype")
        emit(ctx, {:behold, subtype})

      # "~ becomes a Dragon in addition to his other types" until end of turn.
      match = Regex.run(~r/^~ becomes only also a (\w+) until end of turn$/, text) ->
        subtype = known(@subtypes, String.downcase(Enum.at(match, 1)), "subtype")
        emit(ctx, {:become, %{keywords: [], add_subtypes: [subtype]}, :source})

      text == "exile that player's graveyard" and is_integer(ctx.player) ->
        emit(ctx, {:exile_graveyard, ctx.player})

      # "For each color, put a +1/+1 counter on a Dragon you control of that color.": of their choice
      # among those that are.
      match =
          Regex.run(
            ~r/^for each color, put a (\S+) counter on an? (\w+) you control of that color$/,
            text
          ) ->
        [_, kind, type] = match
        subtype = {:subtype, known(@subtypes, String.downcase(type), "subtype")}
        put = [{:put_counters, counter_kind(kind), 1, :each}]

        for colour <- ~w(W U B R G)a, reduce: ctx do
          ctx ->
            what = {:creature, [subtype, {:colours, [colour]}, {:controller, :you}]}
            emit(ctx, {:each_chosen, {1, 1}, what, put})
        end

      # "Whenever you discard one or more cards, target creature gets +2/+0 until end of turn for each
      # card discarded this way": for each of the event's.
      match =
          ctx.event_amount &&
            Regex.run(
              ~r/^(target .+?) gets \+(\d+)\/\+0 until end of turn for each card discarded this way$/,
              text
            ) ->
        {i, ctx} = object(Enum.at(match, 1), ctx)
        n = String.to_integer(Enum.at(match, 2))
        emit(ctx, {:pump, {:amount, {:times, n, :event}}, 0, i})

      # "Whenever a player casts a spell, ... deals 4 damage to them": the player the event was by.
      (match = Regex.run(~r/^~ deals (\d+) damage to them$/, text)) && ctx.player == :event_player ->
        emit(ctx, {:damage, String.to_integer(Enum.at(match, 1)), :event_player})

      # 707.10f: a copy of a permanent spell becomes a token.
      text == "copy that artifact spell" ->
        emit(ctx, {:copy_spell, :subject, 1})

      # One after another, until they stop.
      text == "put as many permanent cards as you like from your hand onto the battlefield" ->
        put = {:put_from_hand, :permanent, nil, false}
        emit(ctx, {:put_all_wanted, put})

      # 702.171b: "it becomes saddled until end of turn".
      match = Regex.run(~r/^(it|target .+?) becomes saddled until end of turn$/, text) ->
        {what, ctx} = object(Enum.at(match, 1), ctx)
        emit(ctx, {:become_saddled, what})

      # 500.8: "after this main phase, there are two additional combat phases".
      text == "two combat phases follow this main phase" ->
        emit(ctx, {:additional_combats, 2})

      text == "untap all attackers at each combat this turn" ->
        attackers = {:each, {:creature, [:attacked_this_turn]}, [{:untap, :each}]}
        when_ = {:beginning, :beginning_of_combat, %{}}
        emit(ctx, {:delayed, %{when: when_, targets: [], effects: [attackers]}, :you})

      # 707.10: a copy of the ability, on the stack above it.
      text == "the next exhaust ability this turn is copied" ->
        copy = {:copy_spell, :subject, 1}
        when_ = {:activate, :you, %{ability: :exhaust, copied: true}}
        emit(ctx, {:delayed, %{when: when_, once: true, targets: [], effects: [copy]}, :you})

      # 702.179: the opponent's speed, if it's the greatest (with two players, more than yours).
      match = Regex.run(~r/^the faster opponent loses (\d+) speed$/, text) ->
        slower = {:reduce_speed, String.to_integer(Enum.at(match, 1)), :each_opponent}
        emit(ctx, {:if, :opponent_is_faster, [slower], []})

      # The permanents just returned, each as `:entered`.
      text == "they're sacrificed at the end" ->
        trigger = %{
          when: {:beginning, :end, %{}},
          once: true,
          until: :triggered,
          targets: [],
          effects: [{:each, {:permanent, [{:ids, :entered}]}, [{:sacrifice, :each}]}]
        }

        emit(ctx, {:delayed, trigger, :you})

      text == "target player adds three times X mana of one color" ->
        i = length(ctx.targets)
        ctx = %{ctx | targets: ctx.targets ++ [:player]}
        mana = {:add_mana_of, :chosen, {:amount, {:times, 3, :x}}, {:for, i}}
        emit(ctx, {:choose_quality, [:W, :U, :B, :R, :G], mana})

      # 202.3: found by the mana value of what was sacrificed for it.
      match =
          Regex.run(~r/^search for an artifact worth (\d+) more than the sacrificed one$/, text) ->
        n = {:amount, {:plus, String.to_integer(Enum.at(match, 1)), :cost_sacrificed_mana_value}}
        emit(ctx, {:search_card, [[types: [:artifact], mana_value: n]], :battlefield})

      match =
          Regex.run(~r/^search for an artifact, for play if it's worth (\d+) or less$/, text) ->
        n = String.to_integer(Enum.at(match, 1))
        to = {:battlefield_if, {:max_mana_value, n}, :hand}
        emit(ctx, {:search_card, [[types: [:artifact]]], to})

      # 613.4b: "the base power and toughness of each other creature you control become equal to ~'s
      # power": as it is now.
      text == "give each other creature you control ~'s power as its base power and toughness" ->
        size = {:amount, :source_power}
        others = {:creature, [:another, {:controller, :you}]}
        emit(ctx, {:each, others, [{:become, %{keywords: [], base: {size, size}}, :each}]})

      # 611.2b.
      text == "it can't attack or block while ~ is yours" and is_integer(ctx.it) ->
        changes = %{keywords: [:cant_attack, :cant_block], until: :you_control_source}
        emit(ctx, {:become, changes, ctx.it})

      # "It deals 2 damage to each player who doesn't have max speed."
      match =
          Regex.run(~r/^it deals (\d+) damage to each player who doesn't have max speed$/, text) ->
        damage = String.to_integer(Enum.at(match, 1))

        ctx
        |> emit({:if, :max_speed, [], [{:damage, damage, :you}]})
        |> emit({:if, :opponent_max_speed, [], [{:damage, damage, :each_opponent}]})

      # "Target creature you control deals damage equal to its power to each other creature and each
      # opponent."
      match =
          Regex.run(
            ~r/^(target .+) deals damage equal to its power to each other creature and each opponent$/,
            text
          ) ->
        {i, ctx} = object(Enum.at(match, 1), ctx)
        others = {:creature, [{:not_ids, [{:target, i}]}]}
        power = {:amount, {:power, i}}

        ctx
        |> emit({:dealt_by, i})
        |> emit({:each, {:any_of, [others, :opponent]}, [{:damage, power, :each}]})

      # (The creature the spell was aimed at, whatever it did since.)
      match =
          not is_integer(ctx.it) && ctx.targets == [:creature] &&
            Regex.run(~r/^~ deals (\d+) damage to that creature's controller$/, text) ->
        emit(ctx, {:damage, String.to_integer(Enum.at(match, 1)), {:controller_of, 0}})

      text ==
          "put up to one land card discarded this way onto the battlefield tapped under your control" ->
        emit(ctx, {:take_discarded, :land, {:battlefield, %{tapped: true}}})

      text == "attach an Equipment you control to what entered" ->
        what = {:permanent, [{:subtype, :equipment}, {:controller, :you}]}
        emit(ctx, {:each_chosen, {1, 1}, what, [{:attach_to, :entered}]})

      text == "put up to two creature and/or land cards from among them where they go" ->
        emit(ctx, {:put_from_among, [:creature, :land], {0, 2}, :lands_tapped_or_hand})

      text == "put a land card or a card with {X} in its mana cost from among them into your hand" ->
        emit(ctx, {:put_from_among, [:land, {:any, [:x_in_cost]}], {1, 1}, :hand})

      # "Target creature becomes a green and blue Fractal with base power and toughness each equal
      # to X plus 1 until end of turn."
      match =
          Regex.run(
            ~r/^(target creature) becomes (an? .+ with base power and toughness) «X\+1» until end of turn$/,
            text
          ) ->
        [_, what, becomes] = match
        {what, ctx} = object(what, ctx)
        size = {:amount, {:plus, 1, :x}}
        changes = becomes(becomes <> " 1/1")
        emit(ctx, {:become, %{changes | base: {size, size}}, what})

      # "Target opponent exiles a creature or planeswalker they control with the greatest mana
      # value among creatures and planeswalkers they control": of their choice among those tied.
      text ==
          "target opponent exiles a creature or planeswalker they control with the greatest mana value among creatures and planeswalkers they control" ->
        i = length(ctx.targets)
        types = [:creature, :planeswalker]
        what = {:permanent, [{:types, types}, {:controller, :you}, {:greatest_mana_value, types}]}
        ctx = %{ctx | targets: ctx.targets ++ [:opponent]}
        emit(ctx, {:as_player, i, {:each_chosen, {1, 1}, what, [{:exile, :each}]}})

      true ->
        nil
    end
  end

  # "Destroy that creature if it attacked this turn": the effect only if the condition
  # holds as it resolves.
  # "Put a loyalty counter on it if it's a planeswalker": of a target.
  defp trailing_if(text, %{it: i} = ctx) when is_integer(i) do
    with [_, then, type] <- Regex.run(~r/^(put .+? on it) if it's an? (\w+)$/, text),
         type when type != nil <- @types[type] do
      inner = clause(then, %{ctx | effects: []})
      %{inner | effects: ctx.effects ++ [{:if, {:target_is, i, type}, inner.effects, []}]}
    else
      _ -> trailing_if_read(text, ctx)
    end
  end

  defp trailing_if(text, ctx), do: trailing_if_read(text, ctx)

  defp trailing_if_read(text, ctx) do
    with [_, then, condition] <- Regex.run(~r/^(.+?) if ([^,]+)$/, text),
         false <- String.ends_with?(then, " instead"),
         {:ok, condition} <- Conditions.read(condition) do
      inner = clause(then, %{ctx | effects: []})
      %{inner | effects: ctx.effects ++ [{:if, about(condition, inner), inner.effects, []}]}
    else
      _ -> nil
    end
  end

  @copy_lasts %{
    "until your next turn, " => :your_next_turn,
    "until end of turn, " => :end_of_turn
  }

  defp plain_clause(text, ctx) do
    cond do
      # "~ deals 2 damage to each opponent for each of those cards that are still exiled": that
      # many times as much, counted as it resolves.
      (match = Regex.run(~r/^(~ deals) #{@number} (damage to .+?) for each (.+)$/, text)) &&
          match?({:ok, _}, Quantity.each(Enum.at(match, 4))) ->
        [_, deals, n, damage, per_each] = match
        {:ok, amount} = Quantity.each(per_each)
        if not resolves?(amount), do: throw({:unsupported, "for each " <> per_each})
        inner = clause("#{deals} X #{damage}", %{ctx | effects: []})
        amount = if number(n) == 1, do: amount, else: {:times, number(n), amount}
        %{inner | effects: ctx.effects ++ replace_x(inner.effects, amount)}

      more = more_clause(text, ctx) ->
        more

      # "Destroy up to one target planeswalker and up to one target artifact": the one and the
      # other.
      match =
          Regex.run(
            ~r/^(destroy|exile|tap|untap) (up to one target .+) and (up to one target .+)$/,
            text
          ) ->
        [_, verb, a, b] = match
        clause("#{verb} #{b}", clause("#{verb} #{a}", ctx))

      # 119.3: "that player loses half their life, rounded up".
      match = Regex.run(~r/^(.+) loses? half (?:their|your) life, rounded (up|down)$/, text) ->
        [_, who, way] = match
        {who, ctx} = player(who, ctx)
        way = if way == "up", do: :up, else: :down
        life = if who == :you, do: :life_total, else: {:life_of, who}
        emit(ctx, {:lose_life, {:amount, {:half, way, life}}, who})

      # "The next noncreature spell you cast this turn has affinity for artifacts" (702.41a): it
      # costs {1} less for each artifact you control.
      text == "the next noncreature spell you cast this turn has affinity for artifacts" ->
        artifacts = {:count, {:permanent, [{:types, [:artifact]}, {:controller, :you}]}}
        emit(ctx, {:next_spell_costs_less, artifacts, :you, [{:not_type, :creature}]})

      # "(You may) remove a counter from ~": of a kind its controller chooses (122.8).
      text == "remove a counter from ~" ->
        emit(ctx, {:remove_counter_of_choice, :source})

      text == "remove any number of counters from target creature you control" ->
        {i, ctx} = object("target creature you control", ctx)
        emit(ctx, {:remove_any_counters, 100, i})

      text == "put a card from your hand on the bottom of your library" ->
        emit(ctx, {:bottom_from_hand, {1, 1}, :you})

      # 105.3, 702.11d: "~ becomes the color of your choice and gains hexproof from that color".
      match =
          Regex.run(
            ~r/^~ becomes the color of your choice( and gains hexproof from that color)? until end of turn$/,
            text
          ) ->
        keywords = if tl(match) == [], do: [], else: [{:hexproof_from, {:colour, :chosen}}]
        become = {:become, %{colours: [:chosen], keywords: keywords}, :source}
        emit(ctx, {:choose_quality, [:W, :U, :B, :R, :G], become})

      # 108.5b: outside the game there's nothing without a sideboard.
      text == "put a card you own from outside the game into your hand" ->
        ctx

      # "Until end of turn, target creature gains deathtouch and "When this creature dies, ..."".
      match =
          Regex.run(
            ~r/^until end of turn, (?!.* gets )(.*target .+?|~|it) (gains? .+ and «\d+»)$/,
            text
          ) ||
            Regex.run(~r/^(it|~) (gains [a-z ,]+ and «\d+») until end of turn$/, text) ->
        [_, what, gains] = match
        [_, keywords, quoted] = Regex.run(~r/^gains? (.+) and («\d+»)$/, gains)
        {what, ctx} = object(what, ctx)
        ctx = emit(ctx, {:grant, has_keywords([keywords]), what})
        clause("it gains #{quoted} until end of turn", %{ctx | it: what})

      # 611.2b, 305.7: "It's an Island in addition to its other types for as long as it has a flood
      # counter on it."
      match =
          Regex.run(
            ~r/^it's (an? .+ in addition to its other types) for as long as it has an? (\S+) counter on it$/,
            text
          ) ->
        [_, is, kind] = match
        changes = is |> becomes() |> Map.put(:until, {:while_counter, counter_kind(kind)})
        emit(ctx, {:become, changes, ctx.it})

      # "~ becomes a black Demon in addition to its other colors and types", for good.
      match =
          Regex.run(~r/^(~|it) becomes (an? .+ in addition to its other colors and types)$/, text) ->
        {what, ctx} = object(Enum.at(match, 1), ctx)
        changes = match |> Enum.at(2) |> becomes(ctx.quotes) |> Map.put(:until, :indefinite)
        emit(ctx, {:become, changes, what})

      # (Of the player the ability is about.)
      match = ctx.player == :each_opponent && Regex.run(~r/^~ deals (\w+) damage to them$/, text) ->
        clause("~ deals #{Enum.at(match, 1)} damage to that player", ctx)

      # 607.2a: "Put each creature card exiled with ~ onto the battlefield under your control with a
      # flying counter on it. Each of them is a 1/1 Spirit in addition to its other types."
      match =
          Regex.run(
            ~r/^return the creature cards exiled with ~ under your control with an? (\S+) counter, each (.+)$/,
            text
          ) ->
        [_, kind, is] = match
        gains = is |> becomes() |> Map.put(:until, :indefinite)
        how = %{control: :you, counters: %{counter_kind(kind) => 1}, gains: gains}
        emit(ctx, {:return_cards, {:exiled_with_source, [:creature]}, how})

      # 607.2a, 701.62: "the exiled card's owner manifests dread."
      text == "the exiled card's owner manifests dread" ->
        ctx |> face_down() |> emit({:as_exiled_owner, {:manifest_dread}})

      # "Put any number of creature and/or Vehicle cards with different powers from among them into
      # your hand."
      match =
          Regex.run(
            ~r/^put any number of (\w+) and\/or (\w+) cards with different powers from among them into your hand$/,
            text
          ) ->
        kinds =
          for word <- tl(match) do
            if s = @subtypes[String.downcase(word)],
              do: {:subtype, s},
              else: known(@types, word, "card type")
          end

        emit(ctx, {:put_from_among, kinds, {0, :any, :different_powers}, :hand})

      # "It loses flying until your next turn."
      match = Regex.run(~r/^it loses ([a-z ]+) until your next turn$/, text) ->
        change = %{loses_keywords: has_keywords([Enum.at(match, 1)]), until: :your_next_turn}
        emit(ctx, {:become, change, ctx.it || :source})

      # Those a triggered ability is about, cards put into a graveyard.
      text == "return them to the battlefield tapped" and ctx.those == :subjects ->
        emit(ctx, {:return_card, :subjects, %{tapped: true, counters: %{}, control: :you}})

      # "Permanents your opponents control lose hexproof and indestructible until end of turn."
      match =
          Regex.run(~r/^(.+) loses? ((?!all )[a-z ]+) until end of turn$/, text) ->
        [_, what, lost] = match
        change = %{loses_keywords: has_keywords([lost])}

        case Object.read(what) do
          {:ok, %Object{plural: true} = object} ->
            {:ok, requirement} = Object.requirement(object)
            emit(ctx, {:each, requirement, [{:become, change, :each}]})

          _ ->
            {what, ctx} = object(what, ctx)
            emit(ctx, {:become, change, what})
        end

      # "(You may) cast a card exiled with ~ without paying its mana cost" (608.2g).
      text == "cast a card exiled with ~ without paying its mana cost" ->
        emit(ctx, {:cast_among, :linked, 1, :free})

      # "Until end of turn, you may play a card exiled with ~": the one they choose.
      text == "until end of turn, you may play a card exiled with ~" ->
        emit(ctx, {:may_play_exiled, :linked, :this_turn, {:chosen, :play}, :mana_cost, :you})

      match = Regex.run(~r/^until end of turn, (~ becomes the color of your choice.*)$/, text) ->
        clause(Enum.at(match, 1) <> " until end of turn", ctx)

      # "Create a token that's a copy of a card exiled with ~, except ...": of the one they choose.
      match =
          Regex.run(~r/^create a token that's a copy of a card exiled with ~(, except .+)$/, text) ->
        i = length(ctx.targets)

        inner =
          clause("create a token that's a copy of it" <> Enum.at(match, 1), %{
            ctx
            | effects: [],
              it: i
          })

        [{:create_copies, 1, ^i, except, to}] = inner.effects
        emit(ctx, {:create_copies, 1, {:exiled_with_source, :chosen}, except, to})

      # "Create a Mutagen token for each +1/+1 counter on it": on the creature the ability triggered
      # on, as it last existed (608.2h).
      match =
          ctx.it == :subject &&
            Regex.run(~r/^(create an? \w+ token) for each (\S+) counter on it$/, text) ->
        [_, create, kind] = match
        inner = clause(create, %{ctx | effects: []})
        [{:create_tokens, 1, token}] = inner.effects
        amount = {:amount, {:subject_counters, counter_kind(kind)}}
        %{inner | effects: ctx.effects ++ [{:create_tokens, amount, token}]}

      # "Two target creatures you control that share a creature type can't be blocked this turn."
      text ==
          "two target creatures you control that share a creature type can't be blocked this turn" ->
        i = length(ctx.targets)
        yours = {:creature, [{:controller, :you}]}
        targets = [yours, {:related, :shares_creature_type, i, yours}]

        for j <- [i, i + 1], reduce: %{ctx | targets: ctx.targets ++ targets} do
          ctx -> emit(ctx, {:grant, [:unblockable], j})
        end

      # 305.7: "that land becomes an Island in addition to its other types", "lands you control
      # gain all basic land types until end of turn": with the mana abilities of those types (305.6).
      match =
          Regex.run(
            ~r/^(it|that land) becomes an? (plains|island|swamp|mountain|forest) in addition to its other types$/i,
            text
          ) ->
        [_, _, type] = match
        types = [known(@subtypes, String.downcase(type), "land type")]
        changes = %{add_subtypes: types, abilities: land_abilities(types), until: :indefinite}
        emit(ctx, {:become, changes, ctx.it || throw({:unsupported, text})})

      text == "lands you control gain all basic land types until end of turn" ->
        types = [:plains, :island, :swamp, :mountain, :forest]
        changes = %{add_subtypes: types, abilities: land_abilities(types)}
        yours = {:permanent, [{:types, [:land]}, {:controller, :you}]}
        emit(ctx, {:each, yours, [{:become, changes, :each}]})

      # 502.3: "It doesn't untap during its controller's untap step for as long as you control ~."
      text ==
        "it doesn't untap during its controller's untap step for as long as you control ~" and
          is_integer(ctx.it) ->
        emit(ctx, {:become, %{keywords: [:doesnt_untap], until: :you_control_source}, ctx.it})

      # 613.4b: "~ has base power 4": its base toughness is what it was (`nil`).
      match = Regex.run(~r/^~ has base power (\d+)(?: until end of turn)?$/, text) ->
        emit(ctx, {:set_base_power, String.to_integer(Enum.at(match, 1)), :source})

      # 614.1a, 106.4: "Until end of turn, you don't lose unspent red mana as steps and phases end."
      match =
          Regex.run(
            ~r/^until end of turn, you don't lose unspent (\w+) mana as steps and phases end$/,
            text
          ) ->
        emit(ctx, {:has_this_turn, {:keeps_mana, colour(Enum.at(match, 1))}})

      # 120.10: "add that much {R}", the damage in excess of what was lethal for that creature.
      text == "add {R} for the excess" ->
        i = length(ctx.targets) - 1
        emit(ctx, {:add_mana_of, :R, {:amount, {:excess_damage_to, i}}})

      # "Each of that player's opponents draws three cards": of the player the ability triggered on.
      match =
          Regex.run(~r/^each of that player's opponents draws #{@number} cards?$/, text) ->
        if ctx.player != :event_player, do: throw({:unsupported, text})
        emit(ctx, {:draw, number(Enum.at(match, 1)), :event_players_opponent})

      # "Your opponents can't cast spells from anywhere other than their hands until your next turn."
      text ==
          "your opponents can't cast spells from anywhere other than their hands until your next turn" ->
        emit(ctx, {:opponents_cant_cast, {:spell, [:not_from_hand]}, :your_next_turn})

      # 118.12: "destroy target permanent unless its controller has ~ deal damage to them equal to
      # ~'s power".
      match =
          Regex.run(
            ~r/^(.+ target .+) unless its controller has ~ deal damage to them equal to ~'s power$/,
            text
          ) ->
        i = length(ctx.targets)
        inner = clause(Enum.at(match, 1), %{ctx | effects: []})
        payer = {:controller_of, i}
        damage = {:damage, {:amount, :source_power}, payer}
        emit(%{inner | effects: ctx.effects}, {:may, payer, [damage], [], inner.effects})

      # 509.1c: "all creatures able to block target creature this turn do so".
      match = Regex.run(~r/^all creatures able to block (target .+) this turn do so$/, text) ->
        {i, ctx} = object(Enum.at(match, 1), ctx)
        emit(ctx, {:grant, [:lure], i})

      # 702.8, 601.3e: "the next creature card you play this turn can be played as though it had
      # flash".
      match =
          Regex.run(
            ~r/^the next (\w+) card you play this turn can be played as though it had flash$/,
            text
          ) ->
        type = known(@types, Enum.at(match, 1), "card type")
        emit(ctx, {:next_flash, [{:types, [type]}]})

      text == "cast the top card of your library without paying its mana cost" ->
        emit(ctx, {:cast_card, {:from_library_top, []}, :free})

      text == "have that player lose 2 life" and ctx.player == :each_opponent ->
        emit(ctx, {:lose_life, 2, :each_opponent})

      # "Draw four cards, put four +1/+1 counters on ~, and ~ deals 4 damage to each opponent."
      match = Regex.run(~r/^(draw \w+ cards), (put [^,]+), and (~ deals [^,]+)$/, text) ->
        match |> tl() |> Enum.reduce(ctx, &clause/2)

      # 500.11: "target opponent skips all combat phases of their next turn".
      text == "target opponent skips all combat phases of their next turn" ->
        i = length(ctx.targets)
        emit(%{ctx | targets: ctx.targets ++ [:opponent]}, {:skip_combats, i})

      # 508.1c: "only land creatures can attack during that combat phase", the additional one.
      match = Regex.run(~r/^only (.+) can attack during that combat phase$/, text) ->
        emit(ctx, {:next_combat_only, requirement(Enum.at(match, 1), [nil])})

      text == "return it to the battlefield tapped" and is_integer(ctx.it) ->
        emit(ctx, {:return_to_battlefield, ctx.it, %{tapped: true}})

      # "Exile ~, then return it to the battlefield under an opponent's control."
      text == "return it to the battlefield under an opponent's control" and
          List.last(ctx.effects) == {:exile, :source} ->
        %{ctx | effects: Enum.drop(ctx.effects, -1) ++ [{:flicker_away, :source}]}

      # "(You may) cast an Ally spell from among cards you own exiled with ~."
      match =
          Regex.run(~r/^cast (an? .*?spell) from among cards you own exiled with ~$/, text) ->
        filters =
          with {:ok, object} <- Object.read(Enum.at(match, 1)),
               {:ok, requirement} <- Object.requirement(object) do
            if requirement == :spell, do: [], else: elem(requirement, 1)
          else
            _ -> throw({:unsupported, text})
          end

        emit(ctx, {:cast_card, {:exiled_with_source, filters}, :mana_cost})

      # "Each player chooses any number of creatures they control with total power 4 or less, then
      # sacrifices all other creatures they control."
      match =
          Regex.run(
            ~r/^each player keeps creatures with total power (\d+) or less$/,
            text
          ) ->
        emit(ctx, {:keep_total_power, String.to_integer(Enum.at(match, 1))})

      # (An Aura's, from the graveyard it went to with the creature.)
      text == "return the source card to its owner's hand" ->
        emit(ctx, {:return_to_hand, :source_card})

      # "Target player scries 3."
      match = Regex.run(~r/^(target player) (scries|surveils) (\d+)$/, text) ->
        [_, _who, verb, n] = match
        i = length(ctx.targets)
        kind = if verb == "scries", do: :scry, else: :surveil
        emit(%{ctx | targets: ctx.targets ++ [:player]}, {kind, String.to_integer(n), i})

      # "(You may) have target opponent gain control of target permanent you control."
      match = Regex.run(~r/^have (target \w+) gain control of (target .+)$/, text) ->
        [_, who, what] = match
        clause("#{who} gains control of #{what}", ctx)

      match = Regex.run(~r/^~ deals (\d+) damage to its controller$/, text) ->
        if is_integer(ctx.it), do: throw({:unsupported, text})
        emit(ctx, {:damage, String.to_integer(Enum.at(match, 1)), :subject_controller})

      # "For each creature card exiled this way, create a token that's a copy of it."
      match =
          Regex.run(
            ~r/^for each (\w+) card exiled this way, create a token that's a copy of it$/,
            text
          ) ->
        type = known(@types, Enum.at(match, 1), "card type")
        emit(%{ctx | it: :token}, {:create_copies, 1, {:each_exiled, [type]}, [], nil})

      match = Regex.run(~r/^put a (\S+) counter on that token for each (.+)$/, text) ->
        [_, kind, per_each] = match
        emit(ctx, {:put_counters, counter_kind(kind), amount_each(per_each), :token})

      # "Return two target creature cards that share a creature type from your graveyard to your
      # hand."
      text ==
          "return two target creature cards that share a creature type from your graveyard to your hand" ->
        i = length(ctx.targets)
        card = {:card_in_your_graveyard, [:creature]}
        targets = [card, {:related, :shares_creature_type, i, card}]

        %{ctx | targets: ctx.targets ++ targets}
        |> emit({:return_to_hand, i})
        |> emit({:return_to_hand, i + 1})

      # "One of them", of those the ability triggered on, which came from a graveyard.
      text == "create a token that's a copy of one of them" and ctx.it in [nil, :subject] ->
        emit(ctx, {:create_copies, 1, :one_from_graveyard, [], nil})

      match = Regex.run(~r/^remove all counters from ((?:up to one )?target .+)$/, text) ->
        {what, ctx} = object(Enum.at(match, 1), ctx)
        emit(ctx, {:remove_all_counters, what})

      # 613.1f, 611.2a: "target creature loses all abilities", for good.
      match =
          Regex.run(
            ~r/^((?:up to one )?(?:other |another )?target [^,]+?|that creature|it) loses all abilities$/,
            text
          ) ->
        {what, ctx} = object(Enum.at(match, 1), ctx)
        lost = %{loses_abilities: true, keywords: [], until: :indefinite}
        emit(%{ctx | it: what}, {:become, lost, what})

      # 613.1e-g: "each creature target opponent controls loses all abilities, becomes a Coward in
      # addition to its other types, and has base power and toughness 1/1".
      match =
          Regex.run(
            ~r/^each creature target (opponent|player) controls loses all abilities, becomes (an? \w+ in addition to its other types), and has base power and toughness (\d+)\/(\d+)$/,
            text
          ) ->
        [_, who, becomes, p, t] = match
        i = length(ctx.targets)
        base = {String.to_integer(p), String.to_integer(t)}
        lost = %{loses_abilities: true, base: base, until: :indefinite}
        change = Map.merge(becomes(becomes), lost)
        whose = if who == "opponent", do: :opponent, else: :player
        ctx = %{ctx | targets: ctx.targets ++ [whose]}
        emit(ctx, {:each, {:creature, [{:controller, {:target, i}}]}, [{:become, change, :each}]})

      # "Put a flying counter, a first strike counter, and a lifelink counter on that creature."
      match =
          Regex.run(~r/^put ((?:an? [a-z ]+? counter, )+and an? [a-z ]+? counter) on (.+)$/, text) ->
        [_, counters, what] = match
        {what, ctx} = object(what, ctx)

        for [_, kind] <- Regex.scan(~r/an? ([a-z ]+?) counter/, counters), reduce: ctx do
          ctx -> emit(ctx, {:put_counters, counter_kind(kind), 1, what})
        end

      # "It deals damage equal to its power to each opponent", of what the ability triggered on.
      text == "it deals damage equal to its power to each opponent" and ctx.it == :subject ->
        ctx
        |> emit({:dealt_by, :subject})
        |> emit({:damage, {:amount, {:power, :subject}}, :each_opponent})

      # 205.3m: "gains all creature types", for good or until end of turn; "loses" them (Nameless
      # Inversion), with what else is said of it.
      match =
          Regex.run(
            ~r/^((?:up to one )?target \w+|it|that creature) gains all creature types( until end of turn)?$/,
            text
          ) ->
        [_, what | until] = match
        {what, ctx} = object(what, ctx)
        change = %{all_creature_types: true, keywords: []}
        change = if until == [], do: Map.put(change, :until, :indefinite), else: change
        emit(ctx, {:become, change, what})

      match =
          Regex.run(
            ~r/^until end of turn, (.*target creature) has base power and toughness (\d+)\/(\d+) and gains all creature types$/,
            text
          ) ->
        [_, what, p, t] = match
        {what, ctx} = object(what, ctx)
        base = {String.to_integer(p), String.to_integer(t)}
        emit(ctx, {:become, %{base: base, all_creature_types: true, keywords: []}, what})

      # "Target creature you control gets +X/+0 until end of turn and up to one target creature an
      # opponent controls gets -0/-X until end of turn": the one and the other.
      match =
          Regex.run(
            ~r/^(.*target .+ gets \S+ until end of turn) and (.*target .+ gets \S+ until end of turn)$/,
            text
          ) ->
        [_, a, b] = match
        clause(b, clause(a, ctx))

      # 701.6a, 701.6b: every spell and ability they control on the stack.
      match =
          Regex.run(
            ~r/^counter all spells your opponents control and all abilities your opponents control$/,
            text
          ) ->
        _ = match
        emit(ctx, {:counter_all, :each_opponent})

      # "Create a 1/1 ... token for each spell and ability countered this way" (`:countered_now`).
      match =
          Regex.run(
            ~r/^(create .+ token.*?) for each spell and ability countered this way$/,
            text
          ) ->
        inner = clause(Enum.at(match, 1), %{ctx | effects: []})
        [{:create_tokens, 1, token}] = inner.effects
        %{inner | effects: ctx.effects ++ [{:create_tokens, {:amount, :countered_now}, token}]}

      # "Return ... to their owners' hands ... for each permanent returned to its owner's hand this
      # way".
      match =
          Regex.run(
            ~r/^(create .+ token.*?) for each permanent returned to its owner's hand this way$/,
            text
          ) ->
        inner = clause(Enum.at(match, 1), %{ctx | effects: []})
        [{:create_tokens, 1, token}] = inner.effects
        %{inner | effects: ctx.effects ++ [{:create_tokens, {:amount, :returned_now}, token}]}

      # 701.13: "Target opponent exiles two cards from their hand", of their choice.
      match =
          Regex.run(
            ~r/^(target opponent|target player|each opponent) exiles #{@number} cards? from their hand$/,
            text
          ) ->
        [_, who, n] = match
        {who, ctx} = player(who, ctx)
        if who == :you or Enum.at(ctx.targets, -1) == :player, do: throw({:unsupported, text})
        n = number(n)
        emit(ctx, {:each_card, :each_opponent, :hand, [:any], {n, n}, :exile})

      # 702.16: "gains protection from each color until your next turn".
      match = Regex.run(~r/^(.+) gains protection from each color until your next turn$/, text) ->
        {what, ctx} = object(Enum.at(match, 1), ctx)
        protections = for c <- ~w(W U B R G)a, do: {:protection, {:colour, c}}
        emit(ctx, {:until_your_next_turn, {:grant, protections, what}})

      match = Regex.run(~r/^(.+) becomes all colors until end of turn$/, text) ->
        {what, ctx} = object(Enum.at(match, 1), ctx)
        emit(ctx, {:become, %{colours: ~w(W U B R G)a, keywords: []}, what})

      # 105.3: "~ becomes the color of your choice", for good.
      text == "~ becomes the color of your choice" ->
        become = {:become, %{colours: [:chosen], keywords: [], until: :indefinite}, :source}
        emit(ctx, {:choose_quality, [:W, :U, :B, :R, :G], become})

      # "Return it to the battlefield under its owner's control and it loses all abilities" (613.1f).
      text == "return it to the battlefield under its owner's control and it loses all abilities" and
          ctx.it in [:source_card, nil] ->
        gains = %{loses_abilities: true, keywords: [], until: :indefinite}
        how = %{tapped: false, counters: %{}, gains: gains}
        emit(ctx, {:return_card, :source_card, how})

      # 615: until its controller's next turn.
      text == "until your next turn, prevent all damage that would be dealt to you" ->
        emit(ctx, {:has_until_next_turn, :no_damage_to})

      # "Each opponent puts a -1/-1 counter on a creature they control": of their choice.
      match =
          Regex.run(
            ~r/^(.+) puts #{@number} (\S+) counters? on a creature they control$/,
            text
          ) ->
        [_, who, n, kind] = match
        {who, ctx} = player(who, ctx)
        put = [{:put_counters, counter_kind(kind), number(n), :each}]
        emit(ctx, {:each_chosen, {1, 1}, {:creature, [{:controller, :you}]}, put, who})

      text == "tap enchanted creature and remove all counters from it" ->
        ctx |> emit({:tap, :attached}) |> emit({:remove_all_counters, :attached})

      text ==
        "its base power and toughness become equal to ~'s power and toughness until end of turn" and
          is_integer(ctx.it) ->
        emit(ctx, {:match_power_toughness, ctx.it})

      text == "players can't cast spells this turn" ->
        emit(ctx, {:nobody_casts})

      # 115.1: two players there are.
      text == "two target players each draw a card" ->
        i = length(ctx.targets)
        ctx = %{ctx | targets: ctx.targets ++ [:player, {:other, :player}]}
        ctx |> emit({:draw, 1, i}) |> emit({:draw, 1, i + 1})

      match = Regex.run(~r/^put a random (\w+) card from among them onto the battlefield$/, text) ->
        kind = known(@types, Enum.at(match, 1), "card type")
        emit(ctx, {:put_random, :looked_at, kind, :battlefield})

      # "Attach target Equipment you control to up to one target creature you control."
      match = Regex.run(~r/^attach (target .+ you control|~) to (up to one target .+)$/, text) ->
        [_, what, host] = match
        {what, ctx} = object(what, ctx)
        {i, ctx} = object(host, ctx)

        if what == :source,
          do: emit(ctx, {:attach, i}),
          else: emit(ctx, {:attach_between, what, i})

      # "Put a hone counter on ~ for each creature target opponent controls": with two players, the
      # one opponent there is, still a target.
      match =
          Regex.run(
            ~r/^put an? (\w+) counter on ~ for each (\w+) target opponent controls$/,
            text
          ) ->
        [_, kind, type] = match
        ctx = %{ctx | targets: ctx.targets ++ [:opponent]}
        n = amount_each("for each #{type} an opponent controls")
        emit(ctx, {:put_counters, counter_kind(kind), n, :source})

      # "Until end of turn, ~ gets +1/+0 and creatures you control gain trample."
      match =
          Regex.run(
            ~r/^until end of turn, (~ gets \S+) and (creatures you control (?:gain|get) .+)$/,
            text
          ) ->
        [_, first, second] = match
        clause(second <> " until end of turn", clause(first <> " until end of turn", ctx))

      # "(You may) have ~'s base power and toughness become 4/2 until end of turn."
      match =
          Regex.run(
            ~r/^have ~'s base power and toughness become (\d+)\/(\d+) until end of turn$/,
            text
          ) ->
        [p, t] = for n <- tl(match), do: String.to_integer(n)
        emit(ctx, {:become, %{base: {p, t}}, :source})

      # "Look at the top twenty cards of your library, put any number of land cards from among them
      # onto the battlefield tapped, then shuffle."
      match =
          Regex.run(
            ~r/^look at the top (\w+) cards of your library, put any number of (\w+) cards from among them onto the battlefield tapped$/,
            text
          ) ->
        [_, n, type] = match

        ctx
        |> emit({:look_top, number(n)})
        |> emit(
          {:put_from_among, [known(@types, type, "card type")], {0, :any}, :battlefield_tapped}
        )

      match =
          Regex.run(
            ~r/^look at the top (\w+) cards of your library, put any number of (\w+) cards from among them onto the battlefield tapped, then shuffle$/,
            text
          ) ->
        [_, n, type] = match

        ctx
        |> emit({:look_top, number(n)})
        |> emit(
          {:put_from_among, [known(@types, type, "card type")], {0, :any}, :battlefield_tapped}
        )
        |> emit({:shuffle_library, :you})

      # "Exile two target creatures you control, then return them to the battlefield ...".
      match =
          Regex.run(
            ~r/^exile (two target .+), then return them to the battlefield under their owner's control$/,
            text
          ) ->
        {{:each, indices}, ctx} = object(Enum.at(match, 1), ctx)
        emit(ctx, {:blink, indices})

      # "Whenever a player loses life, that player mills that many cards."
      text == "that player mills that many cards" and ctx.event_amount ->
        emit(ctx, {:mill, {:amount, :event}, :event_player})

      # "Create two tokens that are copies of them, except the tokens aren't legendary."
      text == "create two tokens that are copies of them, except the tokens aren't legendary" ->
        emit(ctx, {:create_copies, 2, :source, [{:not_supertype, :legendary}], nil})

      # 303.4: "return ~ from your graveyard to the battlefield attached to target creature ...".
      match =
          Regex.run(
            ~r/^return ~ from your graveyard to the battlefield attached to (target .+)$/,
            text
          ) ->
        {i, ctx} = object(Enum.at(match, 1), ctx)
        emit(ctx, {:return_source_attached, i})

      # 611.2b: "for as long as ~ remains on the battlefield".
      match =
          Regex.run(
            ~r/^(.+) gains (\w+) for as long as ~ remains on the battlefield$/,
            text
          ) ->
        [_, what, keyword] = match
        {what, ctx} = object(what, ctx)
        emit(ctx, {:grant_while_source, has_keywords([keyword]), what})

      match =
          Regex.run(
            ~r/^prevent all damage that would be dealt by (.+) for as long as ~ remains on the battlefield$/,
            text
          ) ->
        {what, ctx} = object(Enum.at(match, 1), ctx)
        emit(ctx, {:grant_while_source, [:deals_no_damage], what})

      # "~ becomes a Bear creature in addition to its other types and gains "This creature's power
      # and toughness are each equal to the number of lands you control."": as many as there are,
      # as it goes on.
      match =
          Regex.run(
            ~r/^~ becomes an? (\w+) creature in addition to its other types and gains «(\d+)»$/,
            text
          ) ->
        [_, subtype, i] = match

        unless Enum.at(ctx.quotes, String.to_integer(i)) =~
                 ~r/^(?:~|This creature)'s power and toughness are each equal to the number of lands you control\.$/,
               do: throw({:unsupported, text})

        becomes = %{
          add_types: [:creature],
          add_subtypes: [known(@subtypes, String.downcase(subtype), "subtype")],
          base: {0, 0},
          power: 1,
          toughness: 1,
          per_permanent: {:land, :all},
          until: :indefinite
        }

        emit(ctx, {:become, becomes, :source})

      # Assimilate, a keyword action: put the card onto      # Assimilate, a keyword action: put the card onto the battlefield under your control with a
      # +1/+1 counter; it's a Borg artifact creature and loses all other creature types.
      match = Regex.run(~r/^assimilate (.+)$/, text) ->
        becomes = %{add_types: [:artifact], set_subtypes: [:borg], until: :indefinite}

        case Enum.at(match, 1) do
          "a creature card exiled with it" ->
            chosen = {:card_exiled_with_source, [:creature], []}

            ctx
            |> emit({:put_chosen, chosen, {1, 1}, :battlefield})
            |> emit({:put_counters, :p1p1, 1, :entered})
            |> emit({:become, becomes, :entered})

          what ->
            {i, ctx} = object(what, ctx)
            how = %{control: :you, tapped: false, counters: %{p1p1: 1}, gains: becomes}
            emit(ctx, {:return_card, i, how})
        end

      # "Cast any number of spells with mana value less than or equal to the number of ... from
      # among those cards without paying their mana costs" (608.2g).
      match =
          Regex.run(
            ~r/^cast any number of spells with mana value less than or equal to (the number of .+) from among those cards without paying their mana costs$/,
            text
          ) ->
        most = {:amount, amount(Enum.at(match, 1))}
        emit(ctx, {:cast_among, :this_way, :any, {:max_mana_value, most, :free}})

      # "When you cast this spell, copy it" (707.10): a copy of a permanent spell becomes a token.
      text == "copy it" and Map.get(ctx, :cast_self, false) ->
        emit(ctx, {:copy_spell, :source, 1})

      # "Draw a card for each every five creature types among ...": one for each whole five.
      match = Regex.run(~r/^draw a card for each (every .+)$/, text) ->
        emit(ctx, {:draw, amount_each(Enum.at(match, 1)), :you})

      # 118.12: "~ deals 2 damage to that player unless they sacrifice a creature of their choice."
      match =
          Regex.run(
            ~r/^(.+) unless (?:that player|they) sacrifices? (an? .+?) of their choice$/,
            text
          ) ->
        [_, then, what] = match

        who =
          if ctx.player == :each_opponent,
            do: :opponent,
            else: ctx.player || throw({:unsupported, text})

        # "~ deals 2 damage to that player."
        inner =
          case Regex.run(~r/^~ deals #{@number} damage to that player$/, then) do
            [_, n] -> %{ctx | effects: [{:damage, number(n), ctx.player}]}
            nil -> clause(then, %{ctx | effects: []})
          end

        pay = {:sacrifice_one, sacrifice_requirement(what)}
        emit(%{inner | effects: ctx.effects}, {:may, who, [pay], [], inner.effects})

      # "You draw two cards and each player loses 2 life."
      match =
          Regex.run(~r/^(you (?:draw|gain|lose) [^,]+) and (each (?:player|opponent) .+)$/, text) ->
        [_, first, second] = match
        clause(second, clause(first, ctx))

      # "Destroy target artifact and target enchantment."
      match = Regex.run(~r/^destroy (target \w+) and (target \w+)$/, text) ->
        [_, first, second] = match
        clause("destroy " <> second, clause("destroy " <> first, ctx))

      # "Put a +1/+1 counter on it and it gains haste until end of turn."
      match = Regex.run(~r/^(put .+ counters? on it) and (it gains .+)$/, text) ->
        [_, first, second] = match
        clause(second, clause(first, ctx))

      # 613.4b: "~'s base power and toughness become 7/9", for good.
      match = Regex.run(~r/^~'s base power and toughness become (\d+)\/(\d+)$/, text) ->
        [p, t] = for n <- tl(match), do: String.to_integer(n)
        emit(ctx, {:become, %{base: {p, t}, until: :indefinite}, :source})

      text == "attach it to ~" and ctx.it == :token ->
        emit(ctx, {:attach_token_to_source})

      # "Each Equipment token you control becomes a copy of target Equipment you control until end
      # of turn."
      match =
          Regex.run(
            ~r/^each (.+ you control) becomes a copy of (target .+) until end of turn$/,
            text
          ) ->
        {i, ctx} = object(Enum.at(match, 2), ctx)
        which = requirement("each " <> Enum.at(match, 1), [:each])
        emit(ctx, {:each, which, [{:become_copy, i, [], :end_of_turn, :each}]})

      # "(You may) put a Plains card or nonland permanent card with mana value 3 or less from among
      # them into your hand": a land type, or a kind of card with a limit.
      match =
          Regex.run(
            ~r/^put an? (\w+) card or nonland permanent card with mana value (\d+) or less from among them into your hand$/,
            text
          ) ->
        [_, subtype, n] = match
        subtype = known(@subtypes, String.downcase(subtype), "subtype")
        limits = [{:max_mana_value, String.to_integer(n)}, {:not_type, :land}]
        kinds = [{:subtype, subtype}, {:permanent, limits}]
        emit(ctx, {:put_from_among, kinds, {1, 1}, :hand})

      # "You surveil 1."
      match = Regex.run(~r/^you ((?:surveil|scry) .+)$/, text) ->
        clause(Enum.at(match, 1), %{ctx | subject: :you})

      # 106.4: "add {R} or {G}", one of them as it resolves.
      match = Regex.run(~r/^add \{([WUBRG])\} or \{([WUBRG])\}$/, text) ->
        colours = for c <- tl(match), do: @mana[c]
        emit(ctx, {:choose_quality, colours, {:add_mana_of, :chosen, 1}})

      # 613.1b, 701.26b: "gain control of that creature until end of turn, untap it, and it gains haste
      # until end of turn", and that of all creatures.
      text in ["take that creature for the turn", "take all creatures for the turn"] ->
        {what, wrap} =
          if text =~ "all",
            do: {:each, &[{:each, :creature, &1}]},
            else: {ctx.it || throw({:unsupported, text}), & &1}

        taken = [
          {:gain_control, what},
          {:untap, what},
          {:grant, [:haste], what}
        ]

        Enum.reduce(wrap.(taken), ctx, &emit(&2, &1))

      # 701.10: "double your life total" (119.5).
      text == "double your life total" ->
        emit(ctx, {:set_life, {:amount, {:times, 2, :life_total}}, :you})

      match = Regex.run(~r/^you have no maximum hand size until your next turn$/, text) ->
        _ = match
        emit(ctx, {:has_until_next_turn, :no_max_hand_size})

      # 702.11d, 615.1, 119.7-8: what you have for the turn.
      text == "you gain hexproof until end of turn" ->
        emit(ctx, {:has_this_turn, :hexproof})

      text == "prevent all damage that would be dealt to you this turn" ->
        emit(ctx, {:has_this_turn, :no_damage_to})

      text ==
          "until end of turn, your life total can't change, and permanents you control gain hexproof and indestructible" ->
        ctx = emit(ctx, {:has_this_turn, :life_locked})
        clause("permanents you control gain hexproof and indestructible until end of turn", ctx)

      # "One or two target creatures you control each deal damage equal to their power to target
      # creature an opponent controls."
      match =
          Regex.run(
            ~r/^(one or|up to) two (target creatures you control) each deal damage equal to their power to (target .+)$/,
            text
          ) ->
        [_, some, what, to] = match
        {{:each, [a, b]}, ctx} = object("#{some} two #{what}", ctx)
        {i, ctx} = object(to, ctx)
        ctx |> emit({:bite, a, i, nil}) |> emit({:bite, b, i, nil})

      # 205.1b: "it becomes a Doctor until end of turn (it loses all other creature types)".
      match = Regex.run(~r/^it becomes only an? (\w+) until end of turn$/, text) ->
        subtype = known(@subtypes, String.downcase(Enum.at(match, 1)), "subtype")
        emit(ctx, {:become, %{set_subtypes: [subtype]}, ctx.it || :source})

      # "Reveal the top X cards of your library" (what's done with them is said next).
      match = Regex.run(~r/^reveal the top (X|\w+) cards of your library$/, text) ->
        emit(ctx, {:look_top, number(Enum.at(match, 1)), :revealed})

      # "Put all permanent cards revealed this way onto the battlefield tapped and the rest on the
      # bottom of your library in a random order."
      match =
          Regex.run(
            ~r/^put all (\w+) cards revealed this way onto the battlefield( tapped)? and the rest on the bottom of your library in a random order$/,
            text
          ) ->
        [_, kind | tapped] = match
        to = if tapped == [], do: :battlefield, else: :battlefield_tapped

        ctx
        |> emit({:put_from_among, [known(@card_types, kind, "card type")], :all, to})
        |> emit({:put_rest, :bottom_random})

      # "Put all permanent cards exiled this way onto the battlefield."
      match = Regex.run(~r/^put all (\w+) cards exiled this way onto the battlefield$/, text) ->
        kind = known(@card_types, Enum.at(match, 1), "card type")
        emit(ctx, {:return_cards, {:this_way, kind}, %{}})

      # "Exile cards from the top of your library until you exile a nonland card."
      match =
          Regex.run(
            ~r/^exile cards from the top of your library until you exile a (nonland|\w+) card$/,
            text
          ) ->
        kind = Enum.at(match, 1)
        kind = if kind == "nonland", do: :nonland, else: known(@types, kind, "card type")
        %{emit(ctx, {:exile_top_until, kind, :you}) | it: :exiled}

      text == "you may play that card this turn" and
          match?({:exile_top_until, _, :you}, List.last(ctx.effects)) ->
        {:exile_top_until, kind, :you} = List.last(ctx.effects)
        emit(ctx, {:may_play_exiled, {:this_way, kind}, :this_turn, :play, :mana_cost, :you})

      # "Each opponent loses life equal to the life that player lost this turn", and "you gain life
      # equal to the life lost this way": with two players, the one there is.
      text == "each opponent loses life equal to the life that player lost this turn" ->
        emit(ctx, {:lose_life, {:amount, :opponent_life_lost}, :each_opponent})

      text == "you gain life equal to the life lost this way" and
          match?({:lose_life, {:amount, :opponent_life_lost}, _}, List.last(ctx.effects)) ->
        # (The loss would add to what was lost: the gain is worked out before it.)
        {before, [{:lose_life, amount, _} = lose]} = Enum.split(ctx.effects, -1)
        %{ctx | effects: before ++ [{:gain_life, amount, :you}, lose]}

      # 701.13: "each player exiles cards from the top of their library until they exile a
      # nonland card".
      match =
          Regex.run(
            ~r/^(.+?) exiles cards from the top of their library until they exile an? (nonland|\w+) card$/,
            text
          ) ->
        [_, who, kind] = match
        {who, ctx} = each_player(who, ctx, text)
        kind = if kind == "nonland", do: :nonland, else: known(@types, kind, "card type")
        # "That card" is the one it stopped at.
        it = if who == :each_player, do: ctx.it, else: :exiled
        %{emit(ctx, {:exile_top_until, kind, who}) | it: it}

      # "... until that player has exiled cards with total mana value 20 or greater"
      # (`{:total_mana_value, n}`).
      match =
          Regex.run(
            ~r/^(.+?) exiles cards from the top of their library until that player has exiled cards with total mana value (\d+) or greater$/,
            text
          ) ->
        [_, who, n] = match
        {who, ctx} = each_player(who, ctx, text)
        emit(ctx, {:exile_top_until, {:total_mana_value, String.to_integer(n)}, who})

      # Earthbend N, a keyword action: "target land you control becomes a 0/0 creature with
      # haste that's still a land", with N +1/+1 counters and a delayed triggered ability.
      match = Regex.run(~r/^(?:you )?earthbend (\d+|X)$/, text) ->
        {i, ctx} = object("target land you control", ctx)
        n = number(Enum.at(match, 1))
        n = if n == :x, do: {:amount, :x}, else: n
        emit(%{ctx | it: i}, {:earthbend, n, i})

      # 702.189a: what firebending does as the creature attacks.
      match = Regex.run(~r/^firebend (\d+|X)$/, text) ->
        n = number(Enum.at(match, 1))
        emit(ctx, {:firebend, if(n == :x, do: {:amount, :x}, else: n)})

      # Airbend, a keyword action: "exile it. While it's exiled, its owner may cast it for {2}
      # rather than its mana cost."
      match = Regex.run(~r/^airbend (?!all )(.+)$/, text) ->
        {i, ctx} = object(Enum.at(match, 1), ctx)

        ctx
        |> emit({:exile, i})
        |> emit({:may_play_exiled, :this_way, :exiled, :cast, {:instead, [2]}, :owner})
        |> emit({:bent, :airbend})

      # "Airbend all other creatures": but the target chosen before.
      match = Regex.run(~r/^airbend all (other )?(.+)$/, text) ->
        [_, other, what] = match

        {kind, filters} =
          case requirement("each " <> String.replace_suffix(what, "s", ""), [:each]) do
            {kind, filters} -> {kind, filters}
            kind -> {kind, []}
          end

        but = if other == "", do: [], else: [{:not_ids, [{:target, length(ctx.targets) - 1}]}]
        if other != "" and ctx.targets == [], do: throw({:unsupported, text})

        ctx
        |> emit({:each, {kind, filters ++ but}, [{:exile, :each}]})
        |> emit({:may_play_exiled, :this_way, :exiled, :cast, {:instead, [2]}, :owner})
        |> emit({:bent, :airbend})

      # Casting a card as the effect resolves (608.2g): "cast it without paying its mana
      # cost", "cast target nonland permanent card from that player's graveyard, and mana of
      # any type can be spent to cast that spell" (609.4b). `{:cast_card, which, pay}`.
      match =
          Regex.run(
            ~r/^cast (it|that card|target .+?)( transformed)?(?: (without paying its mana cost)|, and (mana of any type) can be spent to cast that spell)?$/,
            text
          ) ->
        [what, transformed | how] = tl(match) ++ if(length(match) == 2, do: [""], else: [])

        pay =
          case how do
            [] -> :mana_cost
            ["without paying its mana cost"] -> :free
            ["", "mana of any type"] -> :any_type
          end

        # 701.28, 712.14a: a double-faced card cast transformed is its back face as a spell.
        pay =
          case {transformed, pay} do
            {"", pay} -> pay
            {_, :free} -> :free_transformed
            _ -> throw({:unsupported, text})
          end

        {which, ctx} = object(what, ctx)
        unless is_integer(which) or which == :exiled, do: throw({:unsupported, text})
        emit(ctx, {:cast_card, which, pay})

      # "Cast an artifact, instant, or sorcery spell from your graveyard": one of its
      # controller's choice.
      # "Cast a spell with lesser mana value that shares a card type with it from your hand": than
      # the spell that triggered the ability, and one of its card types (`:lesser_than_subject`,
      # `:shares_type_with_subject`, known as it resolves).
      match =
          Regex.run(
            ~r/^cast (an? .*?spell)( with lesser mana value)?( that shares a card type with it)? from your (graveyard|hand)( without paying its mana cost)?$/,
            text
          ) ->
        [_, what, lesser, shares, zone | free] = match

        with {:ok, object} <- Object.read(what),
             {:ok, requirement} <- Object.requirement(object) do
          filters = if requirement == :spell, do: [], else: elem(requirement, 1)

          filters =
            filters ++
              if(lesser == "", do: [], else: [:lesser_than_subject]) ++
              if(shares == "", do: [], else: [:shares_type_with_subject])

          pay = if free == [], do: :mana_cost, else: :free
          from = if zone == "hand", do: :from_hand, else: :from_graveyard
          emit(ctx, {:cast_card, {from, filters}, pay})
        else
          _ -> throw({:unsupported, text})
        end

      text == "you may pay any amount of {E}" ->
        %{ctx | paid: true}

      # 702.34a: "target instant or sorcery card in your graveyard gains flashback until end
      # of turn. The flashback cost is equal to that card's mana cost."
      match =
          Regex.run(
            ~r/^(target .+ card in your graveyard) gains (flashback|harmonize) until end of turn$/,
            text
          ) ->
        [_, card, keyword] = match
        {i, ctx} = object(card, ctx)
        grant = if keyword == "flashback", do: :grant_flashback, else: :grant_harmonize
        emit(ctx, {grant, i})

      text == "its harmonize cost is equal to its mana cost" and
          match?({:grant_harmonize, _}, List.last(ctx.effects)) ->
        ctx

      text in [
        "the flashback cost is equal to that card's mana cost",
        "the flashback cost is equal to its mana cost"
      ] and
          match?({:grant_flashback, _}, List.last(ctx.effects)) ->
        ctx

      # 701.54a: "the Ring tempts you".
      String.downcase(text) == "the ring tempts you" ->
        emit(ctx, {:tempt})

      # "Copy this spell", of the ability that triggers as it's cast.
      text == "copy ~" ->
        emit(ctx, {:copy_spell, :source, 1})

      # 114.1: "you get an emblem with "[triggered ability]"".
      # "Each opponent gets an emblem with ..." (114.2: its owner and controller).
      match = Regex.run(~r/^each opponent gets an emblem with («\d+»)$/, text) ->
        inner = clause("you get an emblem with " <> Enum.at(match, 1), %{ctx | effects: []})
        [emblem] = inner.effects
        emit(ctx, {:by, :each_opponent, emblem})

      match = Regex.run(~r/^you get an emblem with «(\d+)»$/, text) ->
        quote = Enum.at(ctx.quotes, String.to_integer(Enum.at(match, 1)))

        # Triggered abilities work from the command zone; static ones that affect what its
        # player controls ("Creatures you control get +2/+2") are continuous effects for
        # the rest of the game (114.4).
        case token_abilities(quote) do
          %{} = card when map_size(card) == 1 and is_map_key(card, :triggers) ->
            emit(ctx, {:emblem, card.triggers, []})

          # A player's own ("You have no maximum hand size"), or of cards in their graveyard
          # ("Instant and sorcery cards in your graveyard have retrace").
          %{} = card
          when map_size(card) == 1 and
                 (is_map_key(card, :player_has) or is_map_key(card, :graveyard_retrace) or
                    is_map_key(card, :spells_are)) ->
            emit(ctx, {:emblem, [], [card]})

          %{} = card when map_size(card) == 1 and is_map_key(card, :statics) ->
            if Enum.all?(card.statics, &emblem_static?/1),
              do: emit(ctx, {:emblem, [], card.statics}),
              else: throw({:unsupported, text})

          _ ->
            throw({:unsupported, text})
        end

      # Monstrous Emergence: the power of what was chosen as it was cast.
      text ==
          "~ deals damage equal to the power of the creature you chose or the card you revealed to target creature" ->
        {to, ctx} = object("target creature", ctx)
        emit(ctx, {:damage, {:amount, :chosen_power}, to})

      # A verb and its objects, read by `Doppelgang.Oracle.Effect`.
      read = verb_effect(text, ctx) ->
        read

      # 608.2h: the life is its power or toughness as it last existed, so it's gained just
      # before the creature leaves (which the engine reads from the creature while it's
      # there).
      match =
          Regex.run(
            ~r/^(?:its|that creature's) controller gains life equal to its (power|toughness)$/,
            text
          ) ->
        {effects, [last]} = Enum.split(ctx.effects, -1)

        effect =
          {:gain_life_equal_to, if(hd(tl(match)) == "power", do: :power, else: :toughness),
           ctx.it}

        if last in [
             {:exile, ctx.it},
             {:put_on_library, ctx.it, :top},
             {:put_on_library, ctx.it, :bottom}
           ],
           do: %{ctx | effects: effects ++ [effect, last]},
           else: emit(ctx, effect)

      # Dinrova Horror: "return target permanent to its owner's hand, then that player
      # discards a card": the permanent's owner.
      text == "that player discards a card" and
          match?({:return_to_hand, i} when is_integer(i), List.last(ctx.effects)) ->
        {:return_to_hand, i} = List.last(ctx.effects)
        %{ctx | effects: List.replace_at(ctx.effects, -1, {:return_then_discard, i})}

      # "Return a creature card at random from your graveyard to your hand", "exile a
      # permanent card from your graveyard at random": one of the cards that fit, chosen at
      # random as it resolves, acted on (`{:at_random, requirement, actions}`); "that card"
      # after an exile is the card exiled.
      match =
          String.contains?(text, " at random") &&
            Regex.run(
              ~r/^(exile|return) (an? .+? from your graveyard)( to your hand)?$/,
              String.replace(text, " at random", "")
            ) ->
        [_, verb, object | to] = match

        requirement =
          with {:ok, %Object{determiner: :a} = o, []} <- Object.parse(Lexer.lex(object)),
               {:ok, requirement} <- Object.requirement(o) do
            requirement
          else
            _ -> throw({:unsupported, text})
          end

        case {verb, to} do
          {"exile", []} ->
            emit(%{ctx | it: :exiled}, {:at_random, requirement, [{:exile, :each}]})

          {"return", [_]} ->
            emit(ctx, {:at_random, requirement, [{:return_to_hand, :each}]})

          _ ->
            throw({:unsupported, text})
        end

      # Retrofitted Transmogrant, from the graveyard.
      match =
          Regex.run(
            ~r/^return ~ from your graveyard to the battlefield( tapped)?( transformed)?(?: with #{@number} ([\w+\/]+) counters? on (?:it|~))?$/,
            text
          ) ->
        [_, tapped, transformed, n, kind] = match ++ List.duplicate("", 5 - length(match))
        counters = if n == "", do: %{}, else: %{counter_kind(kind) => number(n)}
        how = {tapped != "", counters}

        # 712.14a: "transformed": with its back face up.
        if transformed == "",
          do: emit(ctx, {:return_source_to_battlefield, tapped != "", counters}),
          else: emit(ctx, {:return_source_to_battlefield, elem(how, 0), counters, :transformed})

      # Squee, Goblin Nabob, from the graveyard.
      text == "return ~ from your graveyard to your hand" ->
        emit(ctx, {:return_source_to_hand})

      # "Put any number of cards from your hand on the bottom of your library": X is how many.
      text in [
        "put any number of cards from your hand on the bottom of your library",
        "put up to two cards from your hand on the bottom of your library"
      ] ->
        range = if String.contains?(text, "any number"), do: {0, :any}, else: {0, 2}
        emit(%{ctx | chose: true}, {:bottom_from_hand, range, :you})

      # "Exile any number of target players' graveyards": with two players, up to two
      # target players (a simplification of "any number").
      text == "exile any number of target players' graveyards" ->
        i = length(ctx.targets)
        ctx = %{ctx | targets: ctx.targets ++ [{:up_to, :player}, {:up_to, :player}]}
        ctx |> emit({:exile_graveyard, i}) |> emit({:exile_graveyard, i + 1})

      # "Exile each opponent's graveyard."
      text == "exile each opponent's graveyard" ->
        emit(ctx, {:exile_graveyard, :each_opponent})

      # "Exile all graveyards."
      text == "exile all graveyards" ->
        emit(ctx, {:exile_graveyard, :each_player})

      # 108.3: "Each player gains control of all permanents they own."
      text == "each player gains control of all permanents they own" ->
        emit(ctx, {:owners_control})

      # "Exile target player's graveyard."
      match = Regex.run(~r/^exile target (player|opponent)'s graveyard$/, text) ->
        i = length(ctx.targets)
        who = if Enum.at(match, 1) == "player", do: :player, else: :opponent
        %{ctx | targets: ctx.targets ++ [who]} |> emit({:exile_graveyard, i})

      # 707.2, 611.2: "~ becomes a copy of target creature", "Shards you control become
      # copies of it until the next end step" (`Doppelgang.Copy`).
      match =
          Regex.run(
            ~r/^(until your next turn, |until end of turn, )?(.+?) becomes? (a copy of .+|copies of .+)$/,
            text
          ) ->
        [_, first, who, copy] = match

        # The duration may come before the exceptions, too.
        {copy, first} =
          case Regex.run(~r/^(.+) until end of turn(, except .+)$/, copy) do
            [_, copy, except] -> {copy <> except <> " until end of turn", first}
            nil -> {copy, first}
          end

        {of, except, until} =
          case Copy.read(Lexer.lex(copy)) do
            {:ok, of, except, []} -> {of, except, @copy_lasts[first]}
            {:ok, of, except, rest} -> {of, except, copy_until(rest, text)}
            :error -> throw({:unsupported, text})
          end

        # What becomes a copy is named, and targeted, before what it copies.
        {who, targeted} =
          case acted_on(subject(who), ctx, text) do
            {:ok, _, ctx} = who -> {who, ctx}
            {:all, _, _} = who -> {who, ctx}
            _ -> throw({:unsupported, text})
          end

        # "Another target" is another than the one that becomes the copy.
        {what, ctx} =
          case acted_on(of, other_than(targeted, who), text) do
            {:ok, what, ctx} -> {what, Map.delete(ctx, :other_than)}
            _ -> throw({:unsupported, text})
          end

        action = {:become_copy, what, copy_exceptions(except, ctx, text), until, :each}

        case who do
          {:ok, i, _} -> emit(ctx, put_elem(action, 4, i))
          {:all, requirement, _} -> each(ctx, requirement, [action])
        end

      # The cards exiled as a cost of the ability, but for its source.
      text ==
          "return all cards exiled with ~ except ~ to the battlefield tapped under their owners' control" ->
        emit(ctx, {:return_cards, :exiled_as_cost, %{tapped: true}})

      # 511.2, 603.7: "sacrifice ~ at end of combat", "that creature's controller sacrifices
      # it at end of combat": as the end of combat step begins, its controller sacrifices it
      # (`{:sacrifice_at, :end_of_combat, what}`, as decayed does).
      match =
          Regex.run(
            ~r/^(?:sacrifice (~|it)|(?:that creature's|its) controller sacrifices (it)) at end of combat$/,
            text
          ) ->
        what =
          case Enum.reject(tl(match), &(&1 == "")) do
            ["~"] -> :source
            ["it"] -> ctx.it || throw({:unsupported, text})
          end

        emit(ctx, {:sacrifice_at, :end_of_combat, what})

      # 603.7: "sacrifice it at the beginning of the next end step", "at the beginning of
      # the next end step, sacrifice that token unless ...", "transform ~ at the beginning of
      # the next upkeep": a delayed triggered ability, which triggers once (603.7b). For what
      # "it" is, its effects act on it as `:source` (`{:delayed, trigger, what}`); otherwise
      # the source is the spell's or ability's (`what` `:you`), with its own targets.
      # A card the source became in a graveyard stays that card ("when it dies this turn,
      # return that card to the battlefield ... at the beginning of the next end step").
      # (Returning an exiled card then is read with its exile, below.)
      # "Exile ... At the beginning of the next end step, return that card to the battlefield
      # under its owner's control": the card exiled is what the ability is about.
      (match =
         Regex.run(
           ~r/^at the beginning of the next end step, (return (?:it|that card) .+)$/,
           text
         )) &&
          match?({:exile, i} when is_integer(i), List.last(ctx.effects)) ->
        inner = clause(Enum.at(match, 1), %{ctx | effects: [], it: :subject_card})

        trigger = %{
          when: {:beginning, :end, %{}},
          once: true,
          until: :triggered,
          targets: [],
          effects: inner.effects
        }

        emit(%{ctx | it: nil}, {:delayed, trigger, :exiled})

      match =
          not String.contains?(text, "; ") and
            (ctx.it in [:source_card, :subject_card, :entered] or
               not String.starts_with?(text, "return ")) &&
            Regex.run(
              ~r/^(?:(?<then>.+) )?at the beginning of (?<whose>the|your) next (?:turn's )?(?<step>upkeep|end step|main phase|first main phase)(?:, (?<after>.+))?$/,
              text,
              capture: ~w(then whose step after)
            ) ->
        [before, whose, step, after_it] = match
        if before == "" == (after_it == ""), do: throw({:unsupported, text})
        then = before <> after_it

        # 505.1: the first main phase of a turn is its precombat one.
        step =
          %{"upkeep" => :upkeep, "end step" => :end, "main phase" => :main}
          |> Map.put("first main phase", :main1)
          |> Map.fetch!(step)

        opts = if whose == "your", do: %{turn: :you}, else: %{}
        trigger = %{when: {:beginning, step, opts}, once: true, until: :triggered}

        # "Draw a card at the beginning of ...": about nothing before it.
        about_it? = then =~ ~r/\b(?:it|that|those|them|the creature)\b/

        # "The creature" put onto the battlefield.
        then = if ctx.it == :entered, do: String.replace(then, "the creature", "it"), else: then

        if about_it? and ctx.it not in [nil, :source_card, :subject_card] and
             not String.contains?(then, ["~", "that spell's"]) do
          inner = clause(then, %{ctx | effects: [], it: :source})
          if length(inner.targets) != length(ctx.targets), do: throw({:unsupported, text})
          trigger = Map.merge(trigger, %{targets: [], effects: inner.effects})
          emit(%{inner | effects: ctx.effects, it: ctx.it}, {:delayed, trigger, ctx.it})
        else
          inner = sentences([then], %{ctx | effects: [], targets: []})
          trigger = Map.merge(trigger, %{targets: inner.targets, effects: inner.effects})

          emit(
            %{inner | effects: ctx.effects, targets: ctx.targets, it: ctx.it},
            {:delayed, trigger, :you}
          )
        end

      # "Each opponent loses 3 life unless that player sacrifices a nonland permanent of their
      # choice or discards a card": the player may do either (they choose which) to avoid it.
      match =
          Regex.run(
            ~r/^(.+) unless (?:that player|they) sacrifices? (an? .+?)(?: of their choice)? or discards? a card$/,
            text
          ) ->
        [_, then, what] = match
        inner = clause(then, %{ctx | effects: []})

        who =
          case inner.subject do
            :each_opponent -> :opponent
            who when who in [:you, :event_player] or is_integer(who) -> who
            _ -> throw({:unsupported, text})
          end

        pay = {:one_of, [{:sacrifice_one, sacrifice_requirement(what)}, {:discard_one, :any}]}
        emit(%{inner | effects: ctx.effects}, {:may, who, [pay], [], inner.effects})

      # "Tap ~ unless you pay 1 life" (119.4), "sacrifice that token unless you pay an
      # amount of {E} equal to its mana value" (107.14): its controller may pay; if they
      # don't, it happens.
      # "That source's controller loses 2 life unless they pay {1}": the player the clause
      # is about chooses.
      match =
          Regex.run(
            ~r/^(.+) unless (you|they|that player) (?:(?:pays?|waterbends?) (\d+ life|an amount of \{E\} equal to .+|(?:\{[^}]+\})+|its mana cost(?: reduced by \{\d+\})?)|discards? an? (?:(\w+) )?(card))$/,
            text
          ) ->
        [_, then, payer, cost | discard] = match
        payer = if payer == "that player", do: "they", else: payer
        inner = clause(then, %{ctx | effects: []})

        who =
          case {payer, inner.subject} do
            {"you", _} -> :you
            {"they", who} when who in [:you, :event_player] -> who
            {"they", :each_opponent} -> :opponent
            _ -> throw({:unsupported, text})
          end

        pay =
          cond do
            match?(["", _], discard) ->
              {:discard_one, :any}

            # "Discard two cards unless you discard an artifact card."
            discard != [] ->
              {:discard_one, discarded_kind("a #{hd(discard)} card")}

            match = Regex.run(~r/^(\d+) life$/, cost) ->
              {:pay_life, String.to_integer(Enum.at(match, 1))}

            # 701.67.
            String.starts_with?(cost, "{") and text =~ ~r/ waterbends? \{/ ->
              {:pay_waterbend, mana_cost(cost)}

            String.starts_with?(cost, "{") ->
              {:pay_mana, mana_cost(cost)}

            # Its mana cost as it is when it's to be paid, less so much generic mana.
            match = Regex.run(~r/^its mana cost(?: reduced by \{(\d+)\})?$/, cost) ->
              {:pay_mana, {:mana_cost_of, ctx.it || :source, number(Enum.at(match, 1, "0"))}}

            true ->
              case Quantity.read(String.replace_prefix(cost, "an amount of {E} equal to ", "")) do
                {:ok, q} -> {:pay_energy, {:amount, q}}
                :error -> throw({:unsupported, text})
              end
          end

        emit(%{inner | effects: ctx.effects}, {:may, who, [pay], [], inner.effects})

      # Iron Apprentice: the counters it had as it last existed (603.10a).
      match = Regex.run(~r/^put those counters on (.+)$/, text) ->
        {what, ctx} = object(Enum.at(match, 1), ctx)
        emit(ctx, {:move_counters, what})

      # "Put a deathtouch counter on either of them": one of those the effect before it put
      # onto the battlefield, chosen as it resolves.
      (match = Regex.run(~r/^put an? (\S+) counter on either of them$/, text)) &&
          ctx.it == :entered ->
        counter = {:put_counters, counter_kind(Enum.at(match, 1)), 1, :each}
        emit(ctx, {:each_chosen, {1, 1}, {:permanent, [{:ids, :entered}]}, [counter]})

      # "That player searches their library ...": as you would, but they do it (`:as_player`).
      match = ctx.player != nil && Regex.run(~r/^that player searches their (library .+)$/, text) ->
        search =
          match
          |> Enum.at(1)
          |> String.replace(", puts ", ", put ")
          |> String.replace(", then shuffles", ", then shuffle")
          |> String.replace(" into their hand", " into your hand")

        search = if search =~ "shuffle", do: search, else: search <> ", then shuffle"
        inner = sentences(["search your " <> search], %{ctx | effects: []})
        Enum.reduce(inner.effects, ctx, &emit(&2, {:as_player, ctx.player, &1}))

      # "Move all +1/+1 counters from target land you control onto target creature. If one or
      # more +1/+1 counters are moved this way, you gain that much life ...".
      match = Regex.run(~r/^move all (\S+) counters from (target .+?) onto (target .+)$/, text) ->
        [_, kind, from, to] = match
        {from, ctx} = object(from, ctx)
        {to, ctx} = object(to, ctx)
        emit(%{ctx | chose: true}, {:move_all_counters, {counter_kind(kind), from}, to})

      # "Remove a counter from a creature you control": of any kind, from one of their choice.
      match = Regex.run(~r/^remove a counter from (an? .+ you control)$/, text) ->
        requirement = requirement(Enum.at(match, 1), [:a])

        requirement =
          case requirement do
            {kind, filters} -> {kind, filters ++ [{:counter, :any}]}
            kind -> {kind, [{:counter, :any}]}
          end

        emit(ctx, {:each_chosen, {1, 1}, requirement, [{:remove_one_counter, :each}]})

      # 122.5: every counter on the source moves.
      match = Regex.run(~r/^move all counters from ~ onto (.+)$/, text) ->
        {what, ctx} = object(Enum.at(match, 1), ctx)
        emit(ctx, {:move_all_counters, :source, what})

      # "You may have its controller create a token": the controller of what the ability is
      # about does it, as if the effect were theirs.
      match = Regex.run(~r/^have its controller (create .+)$/, text) ->
        inner = clause(Enum.at(match, 1), %{ctx | effects: []})
        by = for effect <- inner.effects, do: {:by, :subject_controller, effect}
        %{inner | effects: ctx.effects ++ by}

      # "You may have ~ deal 1 damage to target player."
      match = Regex.run(~r/^have (~ .+)$/, text) ->
        clause(Enum.at(match, 1), ctx)

      # "Target creature you control deals damage equal to its power to target creature you
      # don't control" (a one-sided fight).
      match =
          Regex.run(
            ~r/^(.+?) deals damage equal to (twice its power|its power|its loyalty) to (.+)$/,
            text
          ) ->
        [_, a, how, b] = match
        before = ctx.it
        {a, ctx} = object(a, ctx)

        # "... to that permanent": the one named before, not the creature dealing it.
        {b, ctx} =
          if String.starts_with?(b, "that ") and before != nil,
            do: {before, ctx},
            else: object(b, ctx)

        # "Twice its power", "its loyalty" (of a target): likewise, with both still legal (608.2b).
        amount =
          %{"twice its power" => {:times, 2, {:power, a}}, "its loyalty" => {:loyalty, a}}[how]

        if amount,
          do:
            emit(
              ctx,
              {:if_target, a, [{:dealt_by, a}, {:damage, {:amount, amount}, b}]}
            ),
          else: emit(ctx, {:bite, a, b, nil})

      # "Target opponent exiles a creature they control": one of their choice, from whose side
      # it's one "you control".
      match =
          Regex.run(
            ~r/^(target opponent|target player|that player) exiles (an? .+ they control)$/,
            text
          ) ->
        [_, who, what] = match
        {who, ctx} = player(who, ctx)
        choice = {:each_chosen, {1, 1}, requirement(what, [:a]), [{:exile, :each}]}
        emit(ctx, {:by, who, choice})

      # Endurance: "up to one target player puts all the cards from their graveyard on the
      # bottom of their library in a random order".
      match =
          Regex.run(
            ~r/^(.+?) puts? all the cards from their graveyard on the bottom of their library in a random order$/,
            text
          ) ->
        {who, ctx} = player(Enum.at(match, 1), ctx)
        emit(ctx, {:graveyard_to_bottom, who})

      # "Its owner shuffles their graveyard into their library": of a card in a graveyard, whose
      # abilities are its owner's.
      text == "its owner shuffles their graveyard into their library" and ctx.it == :source_card ->
        emit(ctx, {:graveyard_to_library, :you})

      # "Shuffle your graveyard into your library": every card in it, then shuffled. "Each
      # player shuffles their hand and graveyard into their library": both zones' at once
      # (`{:zones_to_library, zones, who}`).
      # "Shuffle all nonland cards from your graveyard into your library": only those
      # (`{:graveyard_to_library, who, kind}`).
      match =
          Regex.run(
            ~r/^shuffle all (nonland )?cards from your graveyard into your library$/,
            text
          ) ->
        if Enum.at(match, 1) == "nonland ",
          do: emit(ctx, {:graveyard_to_library, :you, :nonland}),
          else: emit(ctx, {:graveyard_to_library, :you})

      match =
          Regex.run(
            ~r/^shuffle (your|target player's) graveyard into (?:your|their) library$/,
            text
          ) ->
        {who, ctx} = player(if(Enum.at(match, 1) == "your", do: "", else: "target player"), ctx)
        emit(ctx, {:graveyard_to_library, who})

      match =
          Regex.run(
            ~r/^(.+?) shuffles? (?:their|your) (hand and graveyard|hand) into (?:their|your) library$/,
            text
          ) ->
        [_, who, zones] = match
        {who, ctx} = each_player(who, ctx, text)
        zones = if zones == "hand", do: [:hand], else: [:hand, :graveyard]
        emit(ctx, {:zones_to_library, zones, who})

      # "Exile all cards from target player's library", "each player exiles all cards from
      # their hand face down" (406.3; each knows their own): linked to what exiled them (607.2a).
      match =
          Regex.run(
            ~r/^exile all cards from (your|target player's|target opponent's) (hand|library)$/,
            text
          ) ->
        [_, whose, zone] = match

        {who, ctx} =
          player(if(whose == "your", do: "", else: String.trim_trailing(whose, "'s")), ctx)

        emit(ctx, {:exile_zone, if(zone == "hand", do: :hand, else: :library), who})

      match = Regex.run(~r/^(.+?) exiles? all cards from (?:their|your) hand face down$/, text) ->
        {who, ctx} = each_player(Enum.at(match, 1), ctx, text)
        ctx |> emit({:exiling_face_down, :owner}) |> emit({:exile_zone, :hand, who})

      # The cards exiled by the ability that made this one, to their owners' hands.
      text == "returns to their hand each card they exiled this way" ->
        emit(ctx, {:return_exiled, :hand})

      # "Each player may put an artifact, creature, enchantment, or land card from their hand
      # onto the battlefield", "each player puts a creature card from their graveyard onto the
      # battlefield": chosen in turn order, then all put there at once (101.4).
      match =
          Regex.run(
            ~r/^(each player|each opponent) (may )?puts? an? (.+) cards? from their (hand|graveyard) onto the battlefield$/,
            text
          ) ->
        [_, who, may, types, zone] = match

        types =
          for type <- String.split(types, ~r/,? or |, /),
              do: known(Map.put(@types, "permanent", :permanent), type, "card type")

        {who, ctx} = each_player(who, ctx, text)
        zone = if zone == "hand", do: :hand, else: :graveyard
        count = if may == "", do: {1, 1}, else: {0, 1}
        emit(ctx, {:each_card, who, zone, types, count, :battlefield})

      # 113.6: "you have no maximum hand size for the rest of the game".
      (match = Regex.run(~r/^(you have .+) for the rest of the game$/, text)) &&
          is_map_key(@player_has, Enum.at(match, 1)) ->
        {who, ctx} = player("", ctx)
        emit(ctx, {:player_has, @player_has[Enum.at(match, 1)], who})

      # 500.7: "take an extra turn after this one" / "take two extra turns after this one".
      match = Regex.run(~r/^take (an?|\w+) extra turns? after this one$/, text) ->
        {who, ctx} = player("", ctx)
        emit(ctx, {:extra_turns, number(Enum.at(match, 1)), who})

      # 500.8: "there is an additional end step after this step".
      text == "there is an additional end step after this step" ->
        emit(ctx, {:extra_end_step})

      # 701.57a: "discover 5".
      match = Regex.run(~r/^discover (\d+)$/, text) ->
        emit(ctx, {:discover, String.to_integer(Enum.at(match, 1))})

      # 706.2: "roll a six-sided die"; its result is X ("where X is the result").
      match = Regex.run(~r/^roll a d(\d+)$/, text) ->
        %{ctx | chose: true} |> emit({:roll, String.to_integer(Enum.at(match, 1))})

      match = Regex.run(~r/^roll an? (\w+)-sided die$/, text) ->
        emit(ctx, {:roll, number(Enum.at(match, 1))})

      # 701.60a: a suspected creature has menace and can't block.
      match = Regex.run(~r/^suspect (.+)$/, text) ->
        {i, ctx} = object(Enum.at(match, 1), ctx)
        emit(ctx, {:become, %{keywords: [:menace, :cant_block], until: :indefinite}, i})

      match = Regex.run(~r/^(scry|surveil) X$/, text) ->
        kind = if Enum.at(match, 1) == "scry", do: :scry, else: :surveil
        emit(ctx, {kind, {:amount, :x}, :you})

      # 119.7: "exchange life totals with target opponent".
      text == "exchange life totals with target opponent" ->
        i = length(ctx.targets)
        emit(%{ctx | targets: ctx.targets ++ [:opponent]}, {:exchange_life, i})

      # 615.1a: "prevent all combat damage that would be dealt this turn [by non-Spider creatures]".
      match =
          Regex.run(
            ~r/^prevent all combat damage that would be dealt this turn(?: by (.+))?$/,
            text
          ) ->
        by = if match?([_, _], match), do: requirement(Enum.at(match, 1), [nil]), else: :creature
        emit(ctx, {:prevent_combat_damage, by})

      # "Move a +1/+1 counter from ~ onto target creature you control."
      match = Regex.run(~r/^move an? (\S+) counter from ~ onto (target .+)$/, text) ->
        [_, kind, what] = match
        {i, ctx} = object(what, ctx)
        emit(ctx, {:move_counter, counter_kind(kind), i})

      # "Put its +1/+1 counters on target creature you control": of that kind only.
      match = Regex.run(~r/^put (?:its|~'s) (\+1\/\+1) counters on (target .+)$/, text) ->
        {i, ctx} = object(Enum.at(match, 2), ctx)
        emit(ctx, {:put_counters, :p1p1, {:amount, {:source_counters, :p1p1}}, i})

      # "Return ~ and target land card from your graveyard to the battlefield tapped."
      match =
          Regex.run(
            ~r/^return ~ and (target \w+ card) from your graveyard to the battlefield tapped$/,
            text
          ) ->
        {i, ctx} = object(Enum.at(match, 1) <> " from your graveyard", ctx)

        ctx
        |> emit({:return_source_to_battlefield, true, %{}})
        |> emit({:return_to_battlefield, i, %{tapped: true}})

      # "Each player shuffles the cards from their hand into their library, then draws that many
      # cards."
      text == "each player shuffles the cards from their hand into their library" ->
        emit(ctx, {:hands_to_library})

      text == "draws that many cards" and List.last(ctx.effects) == {:hands_to_library} ->
        %{ctx | effects: Enum.drop(ctx.effects, -1) ++ [{:redraw_hand, :each_player}]}

      # "That player may put a +1/+1 counter on ~. If they do, they add {C} for each counter on it."
      match = Regex.run(~r/^that player charges ~ with a (\S+) counter if they like$/, text) ->
        if ctx.player != :event_player, do: throw({:unsupported, text})
        put = {:put_counters, counter_kind(Enum.at(match, 1)), 1, :source}
        add = {:add_mana_of, :C, {:amount, {:source_counters, :any}}, {:for, :event_player}}
        emit(ctx, {:may, :event_player, [put], [add], []})

      # 205.1a, 611.2b: "Until your next turn, ~ becomes a land and gains "{T}: Add {U}."": nothing
      # else than a land then.
      match = Regex.run(~r/^~ is a land until your next turn, with «(\d+)»$/, text) ->
        gained = granted_text(Enum.at(ctx.quotes, String.to_integer(Enum.at(match, 1))))
        changes = %{set_types: [:land], until: :your_next_turn}
        emit(ctx, {:become, Map.merge(changes, Map.take(gained, [:abilities])), :source})

      text == "draw cards for the life lost" ->
        emit(ctx, {:draw, {:amount, :x}, :you})

      # 607.2a: of the cards its other ability exiled, once it's on the bottom of the library.
      text == "the exiled cards go to their owners' hands" ->
        emit(ctx, {:return_exiled, :hand})

      # 608.2g: "cast an artifact spell from your hand with mana value less than or equal to ...".
      match =
          Regex.run(~r/^cast a (\w+) spell of mana value up to (.+) from your hand$/, text) ->
        [_, kind, most] = match

        filters = [
          types: [known(@types, kind, "card type")],
          max_mana_value: {:amount, amount(most)}
        ]

        emit(ctx, {:cast_card, {:from_hand, filters}, :free})

      # "Exile X target artifacts and/or creatures. Return the exiled cards ... at the beginning of the
      # next end step."
      match = Regex.run(~r/^blink (X target .+)$/, text) ->
        {what, ctx} = object(Enum.at(match, 1), ctx)
        emit(ctx, {:blink_at_end, what})

      match =
          Regex.run(~r/^copy (target \w+) as a token, (\w+) times if kicked$/, text) ->
        [_, what, n] = match
        {i, ctx} = object(what, ctx)
        copies = &[{:create_copies, &1, i, [], nil}]
        emit(ctx, {:if, :kicked, copies.(number(n)), copies.(1)})

      match = Regex.run(~r/^tap (up to \w+ target permanents) and they stay tapped$/, text) ->
        {{:each, targets}, ctx} = object(Enum.at(match, 1), ctx)
        ctx = Enum.reduce(targets, ctx, &emit(&2, {:tap, &1}))
        Enum.reduce(targets, ctx, &emit(&2, {:skip_untap, &1}))

      # 608.2h: X is what the creature sacrificed was worth.
      text == "draw and drop for the sacrificed creature's mana value" ->
        x = {:amount, :cost_sacrificed_mana_value}
        put = {:put_from_hand, :permanent, x, false}
        ctx |> emit({:draw, x, :you}) |> emit({:may, :you, [put], [], []})

      # "It becomes a legendary Spider Hero in addition to its other types", for good.
      match = Regex.run(~r/^it becomes a legendary (\w+) (\w+) too$/, text) ->
        types = for word <- tl(match), do: known(@subtypes, String.downcase(word), "subtype")
        changes = %{add_supertypes: [:legendary], add_subtypes: types, until: :indefinite}
        emit(ctx, {:become, changes, ctx.it || throw({:unsupported, text})})

      match = Regex.run(~r/^it becomes a (\w+) for the turn$/, text) ->
        type = known(@subtypes, String.downcase(Enum.at(match, 1)), "subtype")
        emit(ctx, {:become, %{add_subtypes: [type]}, ctx.it || throw({:unsupported, text})})

      text == "~ becomes colorless until end of turn" ->
        emit(ctx, {:become, %{colours: []}, :source})

      text == "each attacking creature doesn't untap during its controller's next untap step" ->
        emit(ctx, {:each, {:creature, [:attacking]}, [{:skip_untap, :each}]})

      # "They each deal damage equal to their power to target creature an opponent controls", of the
      # one or two targeted before.
      match = Regex.run(~r/^each of them bites (target .+)$/, text) ->
        n = length(ctx.targets)
        {i, ctx} = object(Enum.at(match, 1), ctx)
        Enum.reduce(0..(n - 1)//1, ctx, &emit(&2, {:bite, &1, i, nil}))

      # 603.12: "When excess damage is dealt to the creature an opponent controls this way, ...".
      match = Regex.run(~r/^when the creature is overkilled, (.+)$/, text) ->
        i = length(ctx.targets) - 1
        {trigger, inner} = reflexive(Enum.at(match, 1), %{})
        over = {:amount_at_least, {:amount, {:excess_damage_to, i}}, 1}
        ctx = %{ctx | tokens: Map.merge(ctx.tokens, inner.tokens)}
        emit(ctx, {:if, over, [{:reflexive, trigger}], []})

      # "Each player may discard a card. Each player who doesn't loses 3 life."
      match = Regex.run(~r/^each player discards a card or loses (\d+) life$/, text) ->
        lose = [{:lose_life, String.to_integer(Enum.at(match, 1))}]

        for who <- [:you, :opponent], [{verb, n}] = lose, reduce: ctx do
          ctx ->
            whom = if who == :you, do: :you, else: :each_opponent
            emit(ctx, {:may, who, [{:discard_one, :any}], [], [{verb, n, whom}]})
        end

      # "When ~ leaves the battlefield, exile those tokens", those just created.
      text == "when ~ leaves the battlefield, exile those tokens" ->
        leaves = {:leaves, :self, %{}}

        trigger = %{
          when: leaves,
          targets: [],
          effects: [{:exile, :subject}],
          once: true,
          until: :triggered
        }

        emit(ctx, {:delayed_about, trigger, :token})

      # "They each add {C} ...": of the player whose step it is.
      match = Regex.run(~r/^that player adds \{C\} for each counter on ~$/, text) ->
        _ = match
        emit(ctx, {:add_mana_of, :C, {:amount, {:source_counters, :any}}, :event_player})

      match = Regex.run(~r/^(scry|surveil) (\d+)$/, text) ->
        [_, verb, n] = match

        emit(
          ctx,
          {known(%{"scry" => :scry, "surveil" => :surveil}, verb, "verb"), String.to_integer(n),
           :you}
        )

      # "Exile target creature you control, then return it to the battlefield": a new
      # object (400.7), which enters again.
      # "... then return those cards to the battlefield under your control" (Ghostly
      # Flicker): all of them, under the control of the spell's controller (`:flicker`).
      # 603.7: "... at the beginning of the next end step", a delayed triggered ability that
      # returns it then (`:blink_at_end`, under its owner's control).
      (match =
         Regex.run(
           ~r/^return (it|that card|those cards) to the battlefield under (its owner's|their owners'|your) control(?: with (an? \S+ counter) on it)?( at the beginning of the next end step)?$/,
           String.replace(
             text,
             " to the battlefield tapped under its owner's",
             " to the battlefield under its owner's"
           )
         )) && Enum.any?(ctx.effects, &match?({:exile, i} when is_integer(i), &1)) ->
        [_, those, whose | how] = match
        counters = if how != [], do: hd(how), else: ""
        later = Enum.drop(how, 1)

        kind =
          case {whose, later} do
            {"your", []} -> :flicker
            {_, []} when counters != "" -> :blink_with
            {_, []} -> :blink
            {"your", _} -> throw({:unsupported, text})
            _ -> :blink_at_end
          end

        n = if those == "those cards", do: length(ctx.targets), else: 1

        # The last n cards exiled ("Exile target creature. Shards you control become copies
        # of it ... Return it ...": what was said between them stays where it was).
        exiled =
          ctx.effects
          |> Enum.with_index()
          |> Enum.filter(&match?({{:exile, i}, _} when is_integer(i), &1))
          |> Enum.take(-n)

        if length(exiled) != n, do: throw({:unsupported, text})

        effects =
          case exiled do
            [{{:exile, i}, k}] when kind == :blink_with ->
              {:ok, %Effect{counters: [{counter, 1}]}} = Effect.read("put #{counters} on ~")
              List.replace_at(ctx.effects, k, {:blink, i, %{counters: %{counter => 1}}})

            [{{:exile, i}, k}] ->
              tapped? = String.contains?(text, "battlefield tapped ")
              if tapped? and kind != :blink, do: throw({:unsupported, text})

              how =
                cond do
                  tapped? ->
                    %{counters: %{}, tapped: true}

                  counters != "" ->
                    {:ok, %Effect{counters: [{counter, 1}]}} = Effect.read("put #{counters} on ~")
                    %{counters: %{counter => 1}}

                  true ->
                    nil
                end

              List.replace_at(ctx.effects, k, if(how, do: {kind, i, how}, else: {kind, i}))

            # All exiled before any returns.
            _ when kind == :blink_with ->
              throw({:unsupported, text})

            _ when kind in [:flicker, :blink] ->
              targets = for {{:exile, i}, _} <- exiled, do: i
              [first | others] = for {_, k} <- exiled, do: k

              ctx.effects
              |> List.replace_at(first, {kind, targets})
              |> Enum.with_index()
              |> Enum.reject(fn {_, k} -> k in others end)
              |> Enum.map(&elem(&1, 0))

            _ ->
              Enum.reduce(exiled, ctx.effects, fn {{:exile, i}, k}, effects ->
                List.replace_at(effects, k, {kind, i})
              end)
          end

        %{ctx | effects: effects}

      # "Exile any number of ... Return those cards to the battlefield at the beginning of the
      # next end step": each chosen, returned then under its owner's control.
      text == "return those cards to the battlefield at the beginning of the next end step" and
          match?([{:each_chosen, _, _, [{:exile, :each}]} | _], Enum.reverse(ctx.effects)) ->
        {:each_chosen, count, requirement, _} = List.last(ctx.effects)

        effects =
          List.replace_at(
            ctx.effects,
            -1,
            {:each_chosen, count, requirement, [{:blink_at_end, :each}]}
          )

        %{ctx | effects: effects}

      # 611.2a, 613.1f: "~ loses defender and gains "This creature can't be blocked."", for
      # good.
      match = Regex.run(~r/^(.+?) loses (\w+) and gains «(\d+)»$/, text) ->
        [_, what, lost, quote] = match
        {what, ctx} = object(what, ctx)
        lost = Map.get(@keyword_atoms, lost) || throw({:unsupported, text})

        gained =
          case ctx.quotes |> Enum.at(String.to_integer(quote)) |> normalise("\u0000") do
            "~ " <> restriction -> restrictions(String.trim_trailing(restriction, "."))
            _ -> throw({:unsupported, text})
          end

        emit(
          ctx,
          {:become, %{keywords: gained, loses_keywords: [lost], until: :indefinite, quoted: true},
           what}
        )

      # 611.2a, 613.1e-g: "~ becomes blue and has base power and toughness 5/4", for good.
      match =
          Regex.run(
            ~r/^(.+?) becomes ((?:white|blue|black|red|green)(?: and (?:white|blue|black|red|green))*) and has base power and toughness (\d+)\/(\d+)$/,
            text
          ) ->
        [_, what, colours, p, t] = match
        {what, ctx} = object(what, ctx)
        colours = for c <- String.split(colours, " and "), do: colour(c)
        changes = %{keywords: [], colours: colours, base: pt({p, t}), until: :indefinite}
        emit(ctx, {:become, changes, what})

      # 702.170d: "Exile target spell. It becomes plotted."
      text == "it becomes plotted" and match?([{:exile, _} | _], Enum.reverse(ctx.effects)) ->
        emit(ctx, {:becomes_plotted})

      # 611.2a, 613.1d: "it becomes a Vampire in addition to its other types", for good.
      match = Regex.run(~r/^(.+?) becomes (.+ in addition to its other types)$/, text) ->
        [_, what, becomes] = match
        {what, ctx} = object(what, ctx)
        emit(ctx, {:become, Map.put(becomes(becomes, ctx.quotes), :until, :indefinite), what})

      # 611.2c: "all lands you control become 1/1 creatures until end of turn": those there
      # are as it resolves.
      match = Regex.run(~r/^(all .+?|each .+?) becomes? (.+) until end of turn$/, text) ->
        [_, what, becomes] = match

        with {:ok, object} <- Object.read(what),
             {:all, requirement, ctx} <- acted_on(object, ctx, text) do
          each(ctx, requirement, [{:become, becomes(becomes, ctx.quotes), :each}])
        else
          _ -> throw({:unsupported, text})
        end

      # 303.4, 702.5: "it loses "enchant creature card in a graveyard" and gains "enchant creature
      # put onto the battlefield with ~"", "it becomes an Aura with "enchant ..."": the Aura may
      # be attached only to what it puts onto the battlefield (`{:enchant_put, becomes_aura}`).
      match = Regex.run(~r/^it (?:loses «(\d+)» and gains|(becomes) an Aura with) «(\d+)»$/, text) ->
        [_, lost, becomes, gained] = match
        quoted = &String.trim_trailing(Enum.at(ctx.quotes, String.to_integer(&1)), ".")

        if quoted.(gained) == "enchant creature put onto the battlefield with ~" and
             (lost == "" or String.starts_with?(quoted.(lost), "enchant ")),
           do: emit(ctx, {:enchant_put, becomes != ""}),
           else: throw({:unsupported, text})

      # 603.7: "when ~ leaves the battlefield, that creature's controller sacrifices it": the
      # creature this effect put onto the battlefield, by whoever controls it then.
      text == "when ~ leaves the battlefield, that creature's controller sacrifices it" and
          ctx.it == :entered ->
        trigger = %{
          when: {:leaves, :self, %{}},
          targets: [],
          effects: [{:sacrifice_by_controller, :subject}],
          once: true,
          until: :triggered
        }

        emit(ctx, {:delayed_about, trigger, :entered})

      # 613.1f: "target artifact or creature loses all abilities and becomes a green Elk
      # creature with base power and toughness 3/3", for good.
      match = Regex.run(~r/^(.+?) loses all abilities and becomes (.+)$/, text) ->
        [_, what, becomes] = match
        {what, ctx} = object(what, ctx)

        changes =
          Map.merge(becomes(becomes, ctx.quotes), %{loses_abilities: true, until: :indefinite})

        emit(ctx, {:become, changes, what})

      # 613.1d: "~ becomes a 2/2 Golem artifact creature until end of turn", "until end of
      # turn, ~ becomes a Dragon with base power and toughness 4/4, flying, and haste".
      match =
          Regex.run(~r/^(.+?) becomes? (.+) until end of turn$/, text) ||
            Regex.run(~r/^until end of turn, (.+?) becomes (.+)$/, text) ->
        [_, what, becomes] = match

        # "Becomes a blue Crab in addition to its other types and gains hexproof": for as long.
        {becomes, gains} =
          case Regex.run(~r/^(.+ in addition to its other types) and gains (.+)$/, becomes) do
            [_, becomes, gains] -> {becomes, has_keywords([gains])}
            nil -> {becomes, []}
          end

        {what, ctx} = object(what, ctx)
        changes = Map.update(becomes(becomes, ctx.quotes), :keywords, gains, &(&1 ++ gains))
        emit(ctx, {:become, changes, what})

      # 205.1b: "It's still a land": what it just became (a creature) is in addition to its
      # types.
      match = Regex.run(~r/^(?:it's still an? (\w+?)|they're still (\w+)s)$/i, text) ->
        known(@types, String.downcase(List.last(match)), "card type")

        case List.last(ctx.effects) do
          {:if, condition, [{:become, %{set_types: _} = changes, what}], []} ->
            still = {:if, condition, [{:become, still(changes), what}], []}
            %{ctx | effects: List.replace_at(ctx.effects, -1, still)}

          # An "artifact creature" already is in addition to its types (205.1b).
          {:become, %{add_types: _}, _} ->
            ctx

          {:become, %{set_types: _} = changes, what} ->
            still = {:become, still(changes), what}
            %{ctx | effects: List.replace_at(ctx.effects, -1, still)}

          {:each, requirement, [{:become, %{set_types: _} = changes, :each}]} ->
            still = {:each, requirement, [{:become, still(changes), :each}]}
            %{ctx | effects: List.replace_at(ctx.effects, -1, still)}

          _ ->
            throw({:unsupported, text})
        end

      # 611.2a, 613.1d: "this land becomes a 3/3 creature with vigilance and all creature
      # types", "~ becomes a Werewolf", for good.
      match =
          Regex.run(
            ~r/^(.+?) becomes (an? (?:\d+\/\d+ |[A-Z]|artifact creature$).*?)(?: and gains (.+))?$/,
            text
          ) ->
        [_, what, becomes | gains] = match
        {what, ctx} = object(what, ctx)
        changes = becomes |> becomes(ctx.quotes) |> Map.put(:until, :indefinite)
        emit(ctx, {:become, gained(changes, gains, ctx, text), what})

      # "Look at target opponent's hand": with two players, they're the only other player
      # who sees it, as when they reveal it.
      match = Regex.run(~r/^look at (target opponent|target player)'s hand$/, text) ->
        # It's still you who acts after it ("then draw a card").
        %{clause(Enum.at(match, 1) <> " reveals their hand", ctx) | subject: ctx.subject}

      # "Look at the top card of target player's library", "look at a card at random in target
      # player's hand": one player's knowledge (`State.seen`).
      match =
          Regex.run(
            ~r/^look at (the top card of target (?:player|opponent)'s library|a card at random in target (?:player|opponent)'s hand)$/,
            text
          ) ->
        zone = if Enum.at(match, 1) =~ "library", do: :library, else: :hand
        who = if text =~ "opponent", do: "target opponent", else: "target player"
        {who, ctx} = player(who, ctx)
        emit(ctx, {:look_at_card, zone, who})

      # "Choose target opponent and up to one target creature they control": the player, and a
      # creature of theirs (with two players, one an opponent controls).
      text == "choose target opponent and up to one target creature they control" ->
        {_, ctx} = player("target opponent", ctx)
        {_, chosen} = object("up to one target creature an opponent controls", ctx)
        %{chosen | player: ctx.player}

      # "They reveal their hand", of the player just chosen.
      text == "they reveal their hand" and ctx.player != nil ->
        clause("that player reveals their hand", ctx)

      text == "return the exiled card to its owner's hand" ->
        emit(ctx, {:return_exiled, :hand})

      # "Put all cards exiled with this enchantment into their owners' hands."
      text == "put all cards exiled with ~ into their owners' hands" ->
        emit(ctx, {:exiled_to_hand})

      # "Shuffle your library, then exile the top card."
      text == "exile the top card" and match?({:shuffle_library, :you}, List.last(ctx.effects)) ->
        emit(ctx, {:exile_top, 1, :you})

      # 705.1: "Flip a coin": what it depends on follows ("if you lose the flip, ...").
      text == "flip a coin" ->
        emit(ctx, {:flip_coin})

      # "Exile the top two cards of your library", "that player exiles the top two cards of
      # their library", "exile the top card of each player's library".
      match =
          Regex.run(
            ~r/^(?:(that player) exiles|exile) the top (card|#{@number} cards) of (your|their|each player's|that player's) library( face down)?$/,
            text
          ) ->
        [_, subject, count, n, whose | face_down] = match
        n = if count == "card", do: 1, else: number(n)
        ctx = if n == 1 and whose != "each player's", do: %{ctx | it: :exiled}, else: ctx

        who =
          case {subject, whose} do
            {"", "your"} -> :you
            {"", "each player's"} -> :each_player
            {_, "their"} when ctx.player != nil -> who({:ref, :that_player}, ctx, text)
            {"", "that player's"} -> who({:ref, :that_player}, ctx, text)
            _ -> throw({:unsupported, text})
          end

        who =
          case who do
            {:ok, who, _} -> who
            :error -> throw({:unsupported, text})
            who -> who
          end

        # Face down, "the cards exiled with ~" are the ones to put into hands later (607.2a).
        # 406.3: nobody may look at them, unless something says so ("you may look at and play").
        if face_down == [" face down"],
          do:
            ctx
            |> emit({:exiling_face_down, :nobody})
            |> emit({:exile_top, n, who, :linked}),
          else: emit(ctx, {:exile_top, n, who})

      # The card discarded or put into a graveyard, exiled from there.
      ctx.it in [:source_card, :subject_card] and
          text in ["exile that card from your graveyard", "exile it from your graveyard"] ->
        emit(ctx, {:exile, ctx.it})

      # "Exile it from their graveyard with a stash counter on it": a counter on the card in
      # exile (122.1).
      match =
          ctx.it in [:source_card, :subject_card] &&
            Regex.run(
              ~r/^exile (?:it|that card) from (?:your|their) graveyard with an? (\w+) counter on it$/,
              text
            ) ->
        emit(ctx, {:exile_with_counter, ctx.it, counter_kind(Enum.at(match, 1))})

      # 702.62: "exile it with three time counters on it and it gains suspend".
      match =
          ctx.it in [:source_card, :subject_card] &&
            Regex.run(~r/^exile it with (\w+) time counters on it and it gains suspend$/, text) ->
        emit(ctx, {:exile_suspended, ctx.it, number(Enum.at(match, 1))})

      # 111.10: "create a Young Hero Role token attached to another target creature".
      match = Regex.run(~r/^create an? ([A-Z][\w ]+) token attached to (.+)$/, text) ->
        [_, name, what] = match
        ctx = predefined_token(name, ctx)
        {i, ctx} = object(what, ctx)
        emit(ctx, {:create_role, name, i})

      # A card put into a graveyard, returned to the battlefield ("when this dies, return it
      # to the battlefield tapped under its owner's control with a +1/+1 counter on it").
      match =
          ctx.it in [:source_card, :subject_card] &&
            Regex.run(
              ~r/^return (?:it|that card) to the battlefield( tapped)?(?: under your control)?( under its owner's control)?(?: with (an?|one fewer|#{@number_word}) (\S+) counters? on (?:it|~))?$/,
              text
            ) ->
        [_, tapped, owners | rest] = match ++ List.duplicate("", max(3 - length(match), 0))

        # 122.6: "one fewer revival counter": one less than it had as it last existed.
        counters =
          case rest do
            ["one fewer", kind] -> %{counter_kind(kind) => {:fewer, 1}}
            [n, kind] -> %{counter_kind(kind) => if(n in ["a", "an"], do: 1, else: number(n))}
            _ -> %{}
          end

        opts = %{tapped: tapped != "", counters: counters}
        opts = if owners == "", do: Map.put(opts, :control, :you), else: opts
        emit(ctx, {:return_card, ctx.it, opts})

      # Prevention (615): "Prevent all combat damage that would be dealt to and dealt by ~
      # this turn."
      text == "prevent all damage that sources of the color of your choice would deal this turn" ->
        colours = for c <- ~w(W U B R G)a, do: {:colour, c}
        emit(ctx, {:choose_quality, colours, {:prevent_from, :chosen}})

      text == "prevent all combat damage that would be dealt to and dealt by ~ this turn" ->
        emit(ctx, {:grant, [:no_combat_damage], :source})

      # 615.1: "Prevent all combat damage that would be dealt to it this turn", a prevention
      # effect on the object for the turn (the keyword it has meanwhile, `Doppelgang.Damage`).
      match =
          Regex.run(~r/^prevent all combat damage that would be dealt to (.+) this turn$/, text) ->
        {what, ctx} = object(Enum.at(match, 1), ctx)
        emit(ctx, {:grant, [:no_combat_damage_to], what})

      # 615.1: "Prevent all damage that would be dealt to creatures you control this turn":
      # to each of them (those there as it resolves, 611.2c).
      match = Regex.run(~r/^prevent all damage that would be dealt to (.+) this turn$/, text) ->
        with {:ok, %Object{determiner: d} = object} when d in [nil, :each, :all] <-
               Object.read(Enum.at(match, 1)),
             {:all, requirement, ctx} <- acted_on(object, ctx, text) do
          each(ctx, requirement, [{:grant, [:no_damage_to], :each}])
        else
          _ -> throw({:unsupported, text})
        end

      # An ability gained until end of turn or until your next turn ("target creature gains
      # 'When this creature dies, ...'", "creatures you control gain '{T}: Add one mana of
      # any color.'"), by each object chosen or each that fits as it resolves (611.2c).
      match =
          Regex.run(
            ~r/^until end of turn, (target .+) gains («\d+») and has base power and toughness (\d+)\/(\d+)$/,
            text
          ) ->
        [_, what, quote, p, t] = match
        ctx = clause("until end of turn, #{what} gains #{quote}", ctx)
        i = length(ctx.targets) - 1
        emit(ctx, {:become, %{base: pt({p, t})}, i})

      match = Regex.run(~r/^(.+?) gains? («\d+») until end of turn$/, text) ->
        [_, what, quote] = match
        clause("until end of turn, #{what} gains #{quote}", ctx)

      match = Regex.run(~r/^until (end of turn|your next turn), (.+?) gains? «(\d+)»$/, text) ->
        [_, duration, what, i] = match
        quoted = Enum.at(ctx.quotes, String.to_integer(i))

        grant = fn target ->
          grant = {:grant_abilities, granted_abilities(quoted), target}

          if duration == "your next turn", do: {:until_your_next_turn, grant}, else: grant
        end

        case Object.read(what) do
          {:ok, %Object{determiner: d} = object} when d in [nil, :each, :all] ->
            case acted_on(object, ctx, text) do
              {:all, requirement, ctx} -> each(ctx, requirement, [grant.(:each)])
              _ -> throw({:unsupported, text})
            end

          _ ->
            {i, ctx} = object(what, ctx)
            emit(ctx, grant.(i))
        end

      # 611.2a: abilities gained for good ("it gains 'This creature attacks each combat if
      # able' and 'When this creature deals combat damage to a player, sacrifice it'"): its
      # keywords (restrictions among them) and triggers.
      match = Regex.run(~r/^(.+?) gains («\d+»(?: and «\d+»)*)$/, text) ->
        [_, what, quotes] = match
        {what, ctx} = object(what, ctx)

        gained =
          for [_, i] <- Regex.scan(~r/«(\d+)»/, quotes),
              # A quoted ability is a sentence whether or not the period is inside the quotes.
              quoted =
                String.trim_trailing(Enum.at(ctx.quotes, String.to_integer(i)), ".") <> ".",
              reduce: %{keywords: [], triggers: []} do
            acc ->
              case token_abilities(quoted) do
                abilities when map_size(abilities) > 0 ->
                  if Map.keys(abilities) -- [:keywords, :triggers, :abilities] != [],
                    do: throw({:unsupported, quoted})

                  Map.merge(acc, abilities, fn _, a, b -> a ++ b end)

                _ ->
                  throw({:unsupported, quoted})
              end
          end

        emit(ctx, {:become, Map.put(gained, :until, :indefinite), what})

      # "Return a non-Avatar creature card or a planeswalker card from your graveyard to your
      # hand" (not targeted: chosen as it resolves, or none), two objects the Object grammar
      # doesn't join; one object is `put_chosen`.
      match =
          Regex.run(
            ~r/^return (an? [\w -]+? card(?: or an? [\w -]+? card)?) from your graveyard to your hand$/,
            text
          ) ->
        kinds = %{"creature" => :creature, "land" => :land, "planeswalker" => :planeswalker}

        types =
          for phrase <- String.split(Enum.at(match, 1), ~r/ card or an? | card$/, trim: true),
              t <- String.split(String.replace(phrase, ~r/^an? /, ""), " or ") do
            case Regex.run(~r/^non-([A-Z]\w+) (\w+)$/, t) do
              [_, subtype, type] ->
                {known(kinds, type, "card type"),
                 {:not_subtype, known(@subtypes, String.downcase(subtype), "subtype")}}

              nil ->
                known(kinds, t, "card type")
            end
          end

        emit(ctx, {:graveyard_take, types})

      # "Put a land card from your hand onto the battlefield", "put a permanent card with
      # mana value less than or equal to the number of lands you control from your hand onto
      # the battlefield tapped", "put an Equipment card ...". "It" after is what entered.
      match =
          Regex.run(
            ~r/^put (an? [\w, ]+? card)(?: with mana value (\d+|X) or less)?(?: with mana value less than or equal to (.+?))?( with lesser power)? from your hand onto the battlefield( tapped and attacking| tapped)?$/,
            text
          ) ->
        [_, object | more] = match
        {most, more} = List.pop_at(more, 0, "")
        lesser? = Enum.at(more, 1, "") != ""

        # 508.4: "tapped and attacking", as a creature card it is (`{:attacking_if, type}`).
        tapped =
          case Enum.at(more, 2, "") do
            "" -> false
            " tapped" -> true
            " tapped and attacking" -> {:attacking_if, :creature}
          end

        kinds =
          with {:ok, %Object{nouns: nouns, adjectives: qualities}} <- Object.read(object) do
            for noun <- nouns do
              case noun -- [{:noun, :card}] do
                # "A basic land card".
                [{:type, type}] when qualities != [] -> {type, qualities}
                _ when qualities != [] -> throw({:unsupported, text})
                [{:type, type}] -> type
                [{:subtype, _} = subtype] -> subtype
                [{:noun, :permanent}] -> :permanent
                # "A Hero creature card": both.
                [{:subtype, _} = subtype, {:type, type}] -> {type, [subtype]}
                _ -> throw({:unsupported, text})
              end
            end
          else
            _ -> throw({:unsupported, text})
          end

        # "With mana value 3 or less" (or X, the spell's).
        kinds =
          if most in ["", "X"],
            do: kinds,
            else:
              for(
                kind <- kinds,
                {type, limits} =
                  if(is_tuple(kind) and is_list(elem(kind, 1)), do: kind, else: {kind, []}),
                do: {type, limits ++ [{:max_mana_value, String.to_integer(most)}]}
              )

        max =
          case Enum.at(more, 0, "") do
            "" ->
              if most == "X", do: {:amount, :x}

            "that damage" when ctx.event_amount ->
              {:amount, :event}

            q ->
              case Quantity.read(q) do
                {:ok, q} -> {:amount, q}
                :error -> throw({:unsupported, text})
              end
          end

        kind = if match?([_], kinds), do: hd(kinds), else: {:any_of, kinds}
        # "With lesser power": than the ability's source has (`{kind, :lesser_power}`).
        kind = if lesser?, do: {kind, :lesser_power}, else: kind
        emit(%{ctx | it: :entered}, {:put_from_hand, kind, max, tapped})

      # "[Cost]: Put ~ from your hand onto the battlefield": from there, if it still is.
      text == "put ~ from your hand onto the battlefield" ->
        emit(ctx, {:put_source_from_hand})

      # "Exile a nonartifact, nonland card from your hand".
      match = Regex.run(~r/^exile (an? (?:.+ )?card) from your hand$/, text) ->
        with {:ok, %Object{nouns: [[{:noun, :card}]], qualifiers: []} = object} <-
               Object.read(Enum.at(match, 1)) do
          emit(ctx, {:exile_from_hand, object.adjectives})
        else
          _ -> throw({:unsupported, text})
        end

      # Endwalker: "put two cards from your hand on top of your library in any order".
      match =
          Regex.run(
            ~r/^put #{@number} cards from your hand on top of your library in any order$/,
            text
          ) ->
        emit(ctx, {:put_back, number(Enum.at(match, 1))})

      # "Return X target creature cards from your graveyard to your hand": X targets, chosen
      # once X is (`{:x_times, requirement}`), each returned.
      match =
          ctx.targets == [] &&
            Regex.run(~r/^return X target creature cards from your graveyard to your hand$/, text) ->
        _ = match
        ctx = %{ctx | targets: [{:x_times, :creature_card_in_your_graveyard}]}
        emit(ctx, {:return_to_hand, {:each_from, 0}})

      # 601.2d: "~ deals X damage divided as you choose among any number of targets", "it
      # deals 4 damage divided as you choose among any number of target creatures and/or
      # planeswalkers" (603.3d: as a triggered ability is put on the stack, too).
      # (They're the last of its targets, whatever else it targets: `Target.divided_from/1`.)
      match =
          not Enum.any?(ctx.targets, &match?({:x_times, _}, &1)) &&
            Regex.run(
              ~r/^(?:~|it) deals (X|\d+) damage divided as you choose among (any number of|one or two|one, two, or three) (targets|target .+)$/,
              text
            ) ->
        [_, n, among, what] = match

        # At least one damage to each target (601.2d), so "one or two targets" of 2 damage
        # and "one, two, or three" of 3 are as many targets as there is damage.
        most = if among == "one or two", do: 2, else: 3

        if n == "X" and among != "any number of", do: throw({:unsupported, text})

        requirement =
          if what == "targets",
            do: :any,
            else: requirement(String.replace(what, " and/or ", " or "))

        # Else no more than that many of them (`{:most, k, requirement}`).
        requirement =
          if among == "any number of" or n == "#{most}",
            do: requirement,
            else: {:most, most, requirement}

        divided =
          if n == "X",
            do: {:divided, requirement},
            else: {:divided, requirement, String.to_integer(n)}

        emit(
          %{ctx | targets: ctx.targets ++ [divided]},
          {:damage, :divided, {:each_from, length(ctx.targets)}}
        )

      # Gray Merchant: "you gain life equal to the life lost this way", after "each opponent
      # loses X life". With two players that's X: a player always loses all of it (119.3;
      # no card here stops life loss).
      text == "you gain life equal to the life lost this way" ->
        case List.last(ctx.effects) do
          {:lose_life, n, :each_opponent} -> emit(ctx, {:gain_life, n, :you})
          _ -> throw({:unsupported, text})
        end

      # 104.2b, 104.3e: "you win the game" (a player losing it is read by
      # `Doppelgang.Oracle.Effect`).
      text == "you win the game" ->
        emit(ctx, {:win_game, :you})

      # "If it's an Equipment, attach it to ~": what just entered.
      text == "if it's an Equipment, attach it to ~" and ctx.it == :entered ->
        emit(ctx, {:attach_entered_to_source})

      # 613.1f: what entered "loses all abilities and gains haste", for as long as it's there.
      match = Regex.run(~r/^(?:it|~) loses all abilities and gains (\w+)$/, text) ->
        it = if ctx.it in [:source_card, :subject_card], do: :entered, else: ctx.it
        keyword = known(@keyword_atoms, Enum.at(match, 1), "keyword")

        emit(
          ctx,
          {:become, %{loses_abilities: true, keywords: [keyword], until: :indefinite}, it}
        )

      text == "that creature can't become untapped for as long as you control ~" and
          is_integer(ctx.it) ->
        emit(ctx, {:become, %{keywords: [:cant_untap], until: :you_control_source}, ctx.it})

      # 601.2f: "artifact spells you cast this turn cost {1} less to cast".
      match = Regex.run(~r/^(.+ spells) you cast this turn cost \{(\d+)\} less to cast$/, text) ->
        # (Not "the next".)
        filters = spells_said(Enum.at(match, 1), text)
        emit(ctx, {:spells_cost_less, filters, String.to_integer(Enum.at(match, 2))})

      # 122.1: every counter a player has.
      text == "each opponent loses all counters" ->
        emit(ctx, {:lose_player_counters, :each_opponent})

      # "Harness ~": its ∞ ability is active from then on.
      text == "harness ~" ->
        emit(ctx, {:harness})

      # "Kang takes an extra turn. During that turn, power-up abilities can't be activated."
      text == "during that turn, power-up abilities can't be activated" and
          match?({:extra_turns, 1, _}, List.last(ctx.effects)) ->
        emit(ctx, {:no_power_up_next_turn})

      # 508.4: "return target creature card from your graveyard to the battlefield with a finality
      # counter on it tapped and attacking".
      match = Regex.run(~r/^(return target .+ to the battlefield.*?) tapped and attacking$/, text) ->
        inner = clause(Enum.at(match, 1), %{ctx | effects: []})

        case inner.effects do
          [{:return_to_battlefield, i, how}] ->
            how = Map.merge(how, %{tapped: true, attacking: true})
            emit(%{inner | effects: ctx.effects}, {:return_to_battlefield, i, how})

          [{:return_to_battlefield, i}] ->
            how = %{tapped: true, attacking: true}
            emit(%{inner | effects: ctx.effects}, {:return_to_battlefield, i, how})

          _ ->
            throw({:unsupported, text})
        end

      # "Create a token that's a copy of enchanted artifact".
      Regex.match?(
        ~r/^create a token that's a copy of enchanted (artifact|creature|permanent)$/,
        text
      ) ->
        emit(ctx, {:create_copies, 1, :attached, [], nil})

      # "If it's a double-faced card, you may transform it": what entered (701.28d: one with no
      # other face can't).
      text == "if it's a double-faced card, you may transform it" and ctx.it == :entered ->
        emit(ctx, {:may, :you, [{:transform, :entered}], [], []})

      # 701.3a: "Attach it to ~": the Equipment token just created.
      text == "attach it to ~" and ctx.it == :token ->
        emit(ctx, {:attach_entered_to_source})

      # 510.1c: "until end of turn, creatures you control with ... assign combat damage equal to
      # their toughness rather than their power" (611.2c: those there are now).
      match =
          Regex.run(
            ~r/^until end of turn, (creatures .+) assign combat damage equal to their toughness rather than their power$/,
            text
          ) ->
        each(ctx, requirement(Enum.at(match, 1), [nil]), [{:grant, [:assigns_toughness], :each}])

      # "~ deals damage equal to that spell's mana value to any target".
      match =
          ctx.it == :subject &&
            Regex.run(
              ~r/^~ deals damage equal to that spell's mana value to (any target|target .+)$/,
              text
            ) ->
        i = length(ctx.targets)
        ctx = %{ctx | targets: ctx.targets ++ [requirement(Enum.at(match, 1))]}
        emit(ctx, {:damage, {:amount, {:mana_value, :subject}}, i})

      # 115.7d: "you may choose new targets for that spell": the one that triggered the ability.
      text == "choose new targets for that spell" ->
        emit(ctx, {:choose_new_targets, :subject})

      # 122.1, 701.27a: "for each kind of counter on target permanent or player, give that
      # permanent or player another counter of that kind".
      text ==
          "for each kind of counter on target permanent or player, give that permanent or player another counter of that kind" ->
        i = length(ctx.targets)
        ctx = %{ctx | targets: ctx.targets ++ [{:any_of, [:permanent, :player]}]}
        emit(ctx, {:another_counter_of_each, i})

      text ==
        "its owner reveals the top card of their library and puts it onto the battlefield if it's a permanent card" and
          is_integer(ctx.it) ->
        emit(ctx, {:owner_puts_top_permanent, ctx.it})

      # "Exile all the cards from your hand, then draw that many cards."
      text == "exile all the cards from your hand" ->
        emit(%{ctx | chose: true}, {:exile_hand, :you})

      # 508.1d ... "until the end of your next turn, you may play cards exiled this way".
      text == "until the end of your next turn, you may play cards exiled this way" ->
        emit(ctx, {:may_play_exiled, :this_way, :next_turn, :play, :mana_cost, :you})

      # "Choose a creature you control. It gains indestructible until end of turn."
      match = Regex.run(~r/^(a creature you control) gains (\w+) until end of turn$/, text) ->
        [_, what, keyword] = match
        grant = {:grant, [known(@keyword_atoms, keyword, "keyword")], :each}
        emit(ctx, {:each_chosen, {1, 1}, requirement(what, [:a]), [grant]})

      # ("That spell" is the one cast, whoever else the ability has mentioned: a player or creature.)
      text == "copy that spell with new targets" and
          (ctx.it == :subject or List.last(ctx.targets) in [:opponent, :player]) ->
        emit(ctx, {:copy_spell, :subject, 1})

      # "Put twice X stun counters on it."
      match = Regex.run(~r/^put twice X (\S+) counters on (it|that creature)$/, text) ->
        kind = counter_kind(Enum.at(match, 1))
        if not is_integer(ctx.it), do: throw({:unsupported, text})
        emit(ctx, {:put_counters, kind, {:amount, {:times, 2, :x}}, ctx.it})

      # "Draw cards equal to the number of cards in target opponent's hand."
      text == "draw cards equal to the number of cards in target opponent's hand" ->
        i = length(ctx.targets)
        ctx = %{ctx | targets: ctx.targets ++ [:opponent]}
        emit(ctx, {:draw, {:amount, {:target_hand_cards, i}}, :you})

      # "You lose life equal to that permanent's mana value": the target's, as it last existed.
      text == "you lose life equal to that permanent's mana value" and is_integer(ctx.it) ->
        emit(ctx, {:lose_life, {:amount, {:mana_value, ctx.it}}, :you})

      # "Move X +1/+1 counters from ~ onto another target creature."
      match = Regex.run(~r/^move X (\S+) counters from ~ onto (.+)$/, text) ->
        [_, kind, what] = match
        {what, ctx} = object(what, ctx)
        emit(ctx, {:move_x_counters, counter_kind(kind), {:amount, :x}, what})

      # "Target player creates a token that's a copy of target creature you control."
      match = Regex.run(~r/^target player creates (a token that's a copy of target .+)$/, text) ->
        i = length(ctx.targets)
        ctx = %{ctx | targets: ctx.targets ++ [:player]}
        inner = clause("create " <> Enum.at(match, 1), %{ctx | effects: []})

        Enum.reduce(
          inner.effects,
          %{inner | effects: ctx.effects},
          &emit(&2, {:as_player, i, &1})
        )

      # "Each opponent sacrifices a creature with flying of their choice."
      match = Regex.run(~r/^each opponent sacrifices (an? .+ with \w+) of their choice$/, text) ->
        emit(ctx, {:sacrifice_n, 1, requirement(Enum.at(match, 1), [:a]), :each_opponent})

      # "Target player draws 2ˣ cards."
      text == "target player draws 2ˣ cards" ->
        i = length(ctx.targets)

        emit(
          %{ctx | targets: ctx.targets ++ [:player]},
          {:draw, {:amount, {:power_of_two, :x}}, i}
        )

      # 723.1: the turn ends.
      text == "end the turn" ->
        emit(ctx, {:end_turn})

      # "... return ~ from your graveyard to the battlefield, then attach it to that creature":
      # what entered, to the creature the ability triggered for.
      text == "attach it to that creature" and
          match?({:return_source_to_battlefield, _, _}, List.last(ctx.effects)) ->
        emit(ctx, {:attach_entered, :subject})

      # 701.3d: "If it's an Equipment, unattach it."
      match = Regex.run(~r/^unattach (.+)$/, text) ->
        {what, ctx} = object(Enum.at(match, 1), ctx)
        emit(ctx, {:unattach, what})

      # 701.3a: attaching an Equipment to the token just created.
      ctx.token && text == "attach ~ to it" ->
        emit(ctx, {:attach_to_token})

      text in [
        "return the exiled card to the battlefield under its owner's control",
        "put the exiled cards onto the battlefield under their owners' control",
        "each player returns to the battlefield all cards they own exiled with it"
      ] ->
        emit(ctx, {:return_exiled})

      # "Return this Saga and the exiled card to their owner's hand": the card its ability
      # exiled goes to its owner's hand, and so does the source.
      text == "return ~ and the exiled card to their owner's hand" ->
        ctx |> emit({:return_exiled, :hand}) |> then(&clause("return ~ to its owner's hand", &1))

      # 106.4: mana added by a triggered ability that isn't a mana ability; "add {W}{W},
      # {U}{U}, ..., and {G}{G}", all of it.
      match =
          Regex.run(
            ~r/^add ((?:\{[WUBRGC]\})+)$/,
            String.replace(text, ~r/(\}),(?: and)? (\{)/, "\\1\\2")
          ) ->
        emit(ctx, {:add_mana, mana_cost(Enum.at(match, 1)) |> Enum.frequencies()})

      # "For each creature sacrificed this way, you add {B}{B}": the mana once for each
      # chosen before (X).
      (match =
         Regex.run(
           ~r/^for each \w+ (?:sacrificed|discarded|exiled) this way, (?:you )?add ((?:\{[WUBRGC]\})+)$/,
           text
         )) && ctx.chose ->
        emit(
          ctx,
          {:add_mana, mana_cost(Enum.at(match, 1)) |> Enum.frequencies(), {:amount, :x}}
        )

      # "Add X mana in any combination of colors, where X is that spell's mana value".
      match = Regex.run(~r/^add X mana in any combination of (.+), where X is (.+)$/, text) ->
        [_, colours, amount] = match

        case combination(colours) do
          {:ok, key} -> emit(ctx, {:add_mana, %{key => 1}, amount_said(amount, ctx)})
          _ -> throw({:unsupported, text})
        end

      # "Add two mana in any combination of colors": its colours chosen as it's spent.
      mana = String.starts_with?(text, "add ") && combined_mana(String.slice(text, 4..-1//1)) ->
        emit(ctx, {:add_mana, mana})

      # "Add one mana of any color for each charge counter removed this way", "add {G} for
      # each creature you control".
      match =
          Regex.run(~r/^add (one mana of any color|\{[WUBRGC]\}) (for each .+)$/, text) ->
        [_, mana, each] = match
        mana = if String.starts_with?(mana, "{"), do: hd(mana_cost(mana)), else: :any
        emit(ctx, {:add_mana, %{mana => 1}, amount_each(each)})

      # "Add an amount of {C} equal to that spell's mana value."
      # 106.6: "Add {U}. Spend this mana only to cast a noncreature spell.": what the effect before
      # it added.
      match =
          String.starts_with?(text, "spend this mana only to ") &&
            match?({:add_mana, _}, List.last(ctx.effects)) ->
        true = match
        %{spend_only: only} = mana_also(upper_first(text))
        {:add_mana, mana} = List.last(ctx.effects)
        mana = Map.new(mana, fn {key, n} -> {{:rider, key, %{only: only}}, n} end)
        %{ctx | effects: List.replace_at(ctx.effects, -1, {:add_mana, mana})}

      # The same, of mana of a colour chosen as it's added.
      String.starts_with?(text, "spend this mana only to ") and
          match?({:choose_quality, _, {:add_mana_of, :chosen, _}}, List.last(ctx.effects)) ->
        %{spend_only: only} = mana_also(upper_first(text))

        {before, [{:choose_quality, colours, {:add_mana_of, colour, n}}]} =
          Enum.split(ctx.effects, -1)

        add = {:add_mana_of, colour, n, {:only, only}}
        %{ctx | effects: before ++ [{:choose_quality, colours, add}]}

      match = Regex.run(~r/^add an amount of (\{[WUBRGC]\}) equal to (.+)$/, text) ->
        [_, mana, amount] = match
        emit(ctx, {:add_mana, %{hd(mana_cost(mana)) => 1}, amount_said(amount, ctx)})

      # 106.4: "Add ten mana of any one color", of the colour its controller chooses.
      match = Regex.run(~r/^add (#{@number}|an?) mana of any(?: one)? colou?r$/, text) ->
        n = if Enum.at(match, 1) in ["a", "an"], do: 1, else: number(Enum.at(match, 1))
        emit(ctx, {:choose_quality, ~w(W U B R G)a, {:add_mana_of, :chosen, n}})

      # 701.53a: incubate N, creating an Incubator token with N +1/+1 counters on it.
      match = Regex.run(~r/^incubate (\d+|X)$/, text) ->
        ctx = predefined_token("Incubator", ctx)
        emit(ctx, {:incubate, number(Enum.at(match, 1))})

      # "Incubate 2 five times": the action again and again.
      match = Regex.run(~r/^(.+) (twice|#{@number} times)$/, text) ->
        [_, action, times | n] = match
        n = if times == "twice", do: 2, else: number(hd(n))

        if is_integer(n) do
          Enum.reduce(1..n, ctx, fn _, ctx -> clause(action, ctx) end)
        else
          # "Proliferate X times, where X is ...": as often as it is as it resolves.
          inner = clause(action, %{ctx | effects: []})
          %{inner | effects: ctx.effects ++ [{:times, n, inner.effects}]}
        end

      # 724.1: the monarch.
      text == "you become the monarch" ->
        emit(ctx, {:become_monarch})

      # 701.62a: "look at the top two cards of your library. Put one onto the battlefield face
      # down as a 2/2 creature and the other into your graveyard."
      # 701.39a: bolster N, "choose a creature you control with the least toughness among creatures
      # you control. Put N +1/+1 counters on it".
      match = Regex.run(~r/^bolster (\w+)$/, text) ->
        least = {:creature, [{:controller, :you}, :least_toughness]}
        put = {:put_counters, :p1p1, number(Enum.at(match, 1)), :each}
        emit(ctx, {:each_chosen, {1, 1}, least, [put]})

      # 701.36a: populate, "choose a creature token you control. Create a token that's a copy of
      # that token".
      text == "populate" ->
        tokens = {:creature, [{:controller, :you}, :token]}
        emit(ctx, {:each_chosen, {1, 1}, tokens, [{:create_copies, 1, :each, [], nil}]})

      # 701.15b: goaded until its controller's opponent's next turn, a creature attacks each combat
      # if able, and a player other than the one who goaded it if able: with two players, there's
      # no other.
      match = Regex.run(~r/^goad (.+)$/, text) ->
        {what, ctx} = object(Enum.at(match, 1), ctx)

        ctx = %{
          ctx
          | it: what,
            those: if(is_integer(what), do: {:targets, [what]}, else: ctx.those)
        }

        emit(ctx, {:until_your_next_turn, {:grant, [:attacks_each_combat], what}})

      # 701.58a: cloak, manifesting (701.40a) with ward {2}.
      match = Regex.run(~r/^(manifest|cloak) the top card of your library$/, text) ->
        how = if Enum.at(match, 1) == "cloak", do: :cloak, else: :manifest
        %{face_down(ctx) | it: :entered} |> emit({:manifest_top, how})

      # 408: "put your commander into your hand from the command zone": no game here has any, so it
      # does nothing.
      text == "put your commander into your hand from the command zone" ->
        ctx

      # "Target opponent mills half their library, rounded down."
      match =
          Regex.run(
            ~r/^(target player|target opponent) mills half their library, rounded (up|down)$/,
            text
          ) ->
        [_, who, way] = match
        {i, ctx} = player(who, ctx)
        way = if way == "up", do: :up, else: :down
        emit(ctx, {:mill, {:amount, {:half, way, {:library_of, i}}}, i})

      # "Remove up to three counters from another target creature or planeswalker": of any kinds.
      match = Regex.run(~r/^remove (up to )?(\w+) counters from (.+)$/, text) ->
        [_, _up_to, n, what] = match
        {what, ctx} = object(what, ctx)
        emit(ctx, {:remove_any_counters, number(n), what})

      # "The next spell you cast this turn can't be countered."
      text == "the next spell you cast this turn can't be countered" ->
        emit(ctx, {:next_spell_uncounterable, :you})

      # "Until end of turn, whenever you tap a Mountain for mana, add an additional {R}" (605.1b).
      match =
          Regex.run(
            ~r/^until end of turn, whenever you tap (an? .+) for mana, add an additional ((?:\{[WUBRGC]\})+)$/,
            text
          ) ->
        [_, tapped, mana] = match
        extra = %{tapped: requirement(tapped, [:a]), add: Enum.frequencies(mana_cost(mana))}
        emit(ctx, {:mana_extra, extra})

      # 606.3: "until end of turn, you may activate loyalty abilities of Jace planeswalkers you
      # control on any player's turn any time you could cast an instant".
      match =
          Regex.run(
            ~r/^until end of turn, you may activate loyalty abilities of (.+) on any player's turn any time you could cast an instant$/,
            text
          ) ->
        emit(ctx, {:loyalty_at_instant, requirement(Enum.at(match, 1), [nil])})

      # "Double target creature's power and toughness until end of turn", "triple ...": +X/+Y, X
      # and Y that much more of its power and toughness (701.10b).
      match =
          Regex.run(
            ~r/^(double|triple) (target .+?)'s power and toughness until end of turn$/,
            text
          ) ->
        [_, times, what] = match
        {i, ctx} = object(what, ctx)
        n = if times == "double", do: 1, else: 2
        more = fn of -> {:amount, {:times, n, {of, i}}} end
        emit(ctx, {:pump, more.(:power), more.(:toughness), i})

      # 701.24: "target creature's owner shuffles it into their library", "its owner shuffles it
      # into their library".
      match = Regex.run(~r/^(?:(target .+)'s|its) owner shuffles it into their library$/, text) ->
        {what, ctx} = object(if(match == [text], do: "it", else: Enum.at(match, 1)), ctx)
        emit(ctx, {:shuffle_into_library, what})

      match =
          Regex.run(
            ~r/^(target .+)'s owner puts it on their choice of the top or bottom of their library$/,
            text
          ) ->
        clause(
          "the owner of #{Enum.at(match, 1)} puts it on their choice of the top or bottom of their library",
          ctx
        )

      # "Target opponent chooses a permanent they control and returns it to its owner's hand."
      match =
          Regex.run(
            ~r/^(.+?) chooses (an? .+ they control) and returns it to its owner's hand$/,
            text
          ) ->
        [_, who, what] = match
        {who, ctx} = player(who, ctx)
        choice = {:each_chosen, {1, 1}, requirement(what, [:a]), [{:return_to_hand, :each}]}
        emit(%{ctx | player: who}, {:by, who, choice})

      # "They shuffle each nonland permanent they control into its owner's library."
      match = Regex.run(~r/^they shuffle (each .+ they control) into its owner's library$/, text) ->
        all = requirement(Enum.at(match, 1), [:each])
        emit(ctx, {:by, ctx.player, {:each, all, [{:shuffle_into_library, :each}]}})

      # Break Under Pressure: "target opponent sacrifices a creature or planeswalker with the
      # greatest mana value among creatures and planeswalkers they control".
      match =
          Regex.run(
            ~r/^(.+?) sacrifices (an? (.+)) with the greatest mana value among (.+) they control$/,
            text
          ) ->
        [_, who, what, one, all] = match

        if String.replace(all, ~r/s(?= and |$)/, "") != String.replace(one, " or ", " and "),
          do: throw({:unsupported, text})

        {who, ctx} = player(who, ctx)
        {kind, filters} = requirement(what, [:a])
        emit(ctx, {:sacrifice_n, 1, {kind, filters ++ [:greatest_mana_value]}, who})

      # "Whenever you cast your first spell each turn, choose an opponent at random. ~ deals damage
      # ... to that player or a planeswalker that player controls": with two players the one.
      text == "choose an opponent at random" ->
        %{ctx | player: :each_opponent}

      # "~ deals damage equal to that spell's mana value to that player or a planeswalker that
      # player controls": the ability's controller chooses which as it resolves.
      Regex.match?(
        ~r/^~ deals damage equal to that spell's mana value to that player or a planeswalker (?:that player|an opponent) controls$/,
        text
      ) ->
        emit(ctx, {:damage_player_or_walker, {:amount, {:mana_value, :subject}}})

      # "The token gains haste": the one just created.
      match = ctx.it == :token && Regex.run(~r/^the token (gains? .+)$/, text) ->
        clause("it " <> Enum.at(match, 1), ctx)

      # "Transform ~, then attach it to a creature you control": ~.
      match = ctx.it in [nil, :source] && Regex.run(~r/^attach it (to an? .+)$/, text) ->
        clause("attach ~ " <> Enum.at(match, 1), ctx)

      text == "exile all but the bottom card of each opponent's library" ->
        emit(ctx, {:exile_but_bottom, 1, :each_opponent})

      # 406.3: "each player exiles all but the bottom six cards of their library face down": nobody
      # may look at them.
      match =
          Regex.run(
            ~r/^(each player|each opponent) exiles all but the bottom #{@number} cards of their library face down$/,
            text
          ) ->
        {who, ctx} = each_player(Enum.at(match, 1), ctx, text)

        ctx
        |> emit({:exiling_face_down, :nobody})
        |> emit({:exile_but_bottom, number(Enum.at(match, 2)), who})

      # (What entered is "that creature", said later.)
      text == "manifest dread" ->
        %{face_down(ctx) | it: :entered, those: {:permanent, [{:ids, :entered}]}}
        |> emit({:manifest_dread})

      # 701.62: a player told to.
      text == "its controller manifests dread" and is_integer(ctx.it) ->
        ctx |> face_down() |> emit({:as_controller_of, ctx.it, {:manifest_dread}})

      # 701.31a: monstrosity.
      match = Regex.run(~r/^monstrosity (\d+)$/, text) ->
        emit(ctx, {:monstrosity, String.to_integer(Enum.at(match, 1))})

      # 122.1: "you get an experience counter".
      match = Regex.run(~r/^you get #{@number} experience counters?$/, text) ->
        emit(ctx, {:get_experience, number(Enum.at(match, 1)), :you})

      # "Mill a card and choose an opponent at random": with two players, the opponent.
      match = Regex.run(~r/^(.+) and choose an opponent at random$/, text) ->
        %{clause(Enum.at(match, 1), ctx) | player: :each_opponent}

      # 508.1d: "that token attacks this combat if able".
      text == "that token attacks this combat if able" and ctx.it == :token ->
        emit(ctx, {:must_attack, :token})

      # 508.1d: "~ attacks that player this combat if able".
      (match = Regex.run(~r/^(.+) attacks that player this combat if able$/, text)) &&
          ctx.player == :each_opponent ->
        {what, ctx} = object(Enum.at(match, 1), ctx)
        emit(ctx, {:must_attack, what})

      # "For each opponent, create a ... token that's tapped and attacking that player or a
      # planeswalker they control": with two players, one opponent. (Which it attacks is asked
      # as it enters, 508.4.)
      match =
          Regex.run(
            ~r/^for each opponent, (create .+ tapped and attacking) that player or a planeswalker they control$/,
            text
          ) ->
        clause(Enum.at(match, 1), ctx)

      # 701.46a: adapt.
      match = Regex.run(~r/^adapt (\d+)$/, text) ->
        emit(ctx, {:adapt, String.to_integer(Enum.at(match, 1))})

      # Support N (on a permanent): "put a +1/+1 counter on each of up to N other target
      # creatures".
      match = Regex.run(~r/^support #{@number}$/, text) ->
        n = Enum.at(match, 1)
        clause("put a +1/+1 counter on each of up to #{n} other target creatures", ctx)

      # 701.47a: amass [subtype] N, making the Army first if there's none.
      # "Its controller amasses Goblins X": the controller of the target before, as it was.
      match = is_integer(ctx.it) && Regex.run(~r/^its controller amasses (\w+ \w+)$/, text) ->
        inner = clause("amass " <> Enum.at(match, 1), %{ctx | effects: []})
        [amass] = inner.effects
        emit(%{inner | effects: ctx.effects}, {:as_controller_of, ctx.it, amass})

      text == "attach ~ to the amassed Army" ->
        emit(ctx, {:attach_to_army})

      match = Regex.run(~r/^amass (\w+?)s? (\d+|X)$/, text) ->
        [_, type, n] = match
        army = "create a 0/0 black #{type} Army creature token"
        made = clause(army, %{ctx | effects: []})
        subtype = known(@subtypes, String.downcase(type), "subtype")

        emit(
          %{ctx | tokens: Map.merge(ctx.tokens, made.tokens)},
          {:amass, subtype, number(n), made.token}
        )

      # Endure X.
      match = Regex.run(~r/^(~|it) endures X$/, text) ->
        {what, ctx} = object(Enum.at(match, 1), ctx)
        made = clause("create an X/X white Spirit creature token", %{ctx | effects: []})
        ctx = %{ctx | tokens: Map.merge(ctx.tokens, made.tokens)}
        emit(ctx, {:endure, {:amount, :x}, what, made.token})

      # Endure N: N +1/+1 counters on it, or an N/N white Spirit creature token.
      match = Regex.run(~r/^(.+) endures (\d+)$/, text) ->
        [_, what, n] = match
        {what, ctx} = object(what, ctx)
        made = clause("create a #{n}/#{n} white Spirit creature token", %{ctx | effects: []})

        emit(
          %{ctx | tokens: made.tokens},
          {:endure, String.to_integer(n), what, made.token}
        )

      # "Put a card exiled with ~ into its owner's graveyard", "put a card you own with a silver
      # counter on it from exile into your hand": one of them, chosen as it resolves; "it" after
      # is that card (`:moved`).
      match =
          Regex.run(~r/^put (a card exiled with ~) into its owner's (graveyard|hand)$/, text) ||
            Regex.run(
              ~r/^put (a card you own with an? \w+ counter on it) from exile into your (hand)$/,
              text
            ) ->
        [_, what, to] = match
        requirement = exiled_card(what, text)
        to = if to == "hand", do: :hand, else: :graveyard
        emit(%{ctx | it: :moved}, {:put_chosen, requirement, {1, 1}, to})

      # 701.24: "(you may) shuffle", your library.
      text == "shuffle" ->
        emit(ctx, {:shuffle_library, :you})

      # 701.27a: proliferate.
      text == "proliferate" ->
        emit(ctx, {:proliferate})

      (match = Regex.run(~r/^choose (.+)$/, text)) && Object.read(Enum.at(match, 1)) != :error ->
        # 601.2c: "Choose two target creatures controlled by different players. Return those
        # creatures ...": the targets are "those creatures" after it.
        case object(Enum.at(match, 1), ctx) do
          {{:each, indices}, ctx} ->
            %{ctx | those: {:targets, indices}}

          # A card chosen in a graveyard stays there: what's done with it is said after.
          {i, ctx} when is_integer(i) ->
            if graveyard_card?(Enum.at(ctx.targets, i)),
              do: Map.put(ctx, :chosen_card, i),
              else: ctx

          {_, ctx} ->
            ctx
        end

      # 122.1, 122.8: a choice for each kind of counter there as it resolves.
      match =
          Regex.run(
            ~r/^for each kind of counter on (target .+), put another counter of that kind on it or remove one from it$/,
            text
          ) ->
        {what, ctx} = object(Enum.at(match, 1), ctx)
        emit(ctx, {:change_counters, what})

      # "For each token you control that entered this turn, create a token that's a copy of
      # it": "it" is each of them in turn (`{:each, requirement, actions}`), those there are
      # as it resolves.
      (match =
         Regex.run(~r/^for each ([^,]+), (create a token that's a copy of it(?:,? .+)?)$/, text)) &&
          match?({:ok, {:count, _}}, Quantity.each(Enum.at(match, 1))) ->
        [_, each, then] = match
        {:ok, {:count, requirement}} = Quantity.each(each)
        inner = clause(then, %{ctx | effects: [], it: :each})
        %{inner | effects: ctx.effects ++ [{:each, requirement, inner.effects}], it: nil}

      # "For each land you control, create a Treasure token": the same as the sentence
      # with "for each ..." at the end.
      (match = Regex.run(~r/^for each ([^,]+), ((?:create|draw|you gain|you lose) .+)$/, text)) &&
          match?({:ok, _}, Quantity.each(Enum.at(match, 1))) ->
        [_, per_each, then] = match
        clause("#{then} for each #{per_each}", ctx)

      # "Create a 2/2 green Spider creature token with reach for each counter on ~": that
      # many, counted as it resolves (or as ~ last existed, 608.2h). "Create a 2/2 green Wolf
      # creature token that's tapped and attacking for each creature card in your graveyard".
      match =
          Regex.run(
            ~r/^create an? (.+? token(?: with .+?| that's tapped and attacking)?) for each (.+)$/,
            text
          ) ->
        [_, tokens, per_each] = match

        amount =
          with {:ok, amount} <- Quantity.each(per_each),
               true <- resolves?(amount) do
            amount
          else
            _ -> throw({:unsupported, "for each " <> per_each})
          end

        inner = clause("create X " <> tokens, %{ctx | effects: []})
        %{inner | effects: ctx.effects ++ replace_x(inner.effects, amount)}

      # "Create that many 1/1 green Elf Warrior creature tokens": as many as the event that
      # triggered the ability says.
      (match = Regex.run(~r/^create that many (.+)$/, text)) && ctx.event_amount ->
        made = clause("create X #{Enum.at(match, 1)}", %{ctx | effects: []})
        %{made | effects: ctx.effects ++ replace_x(made.effects, :event)}

      # "Create a number of 1/1 red Goblin creature tokens equal to ~'s power": X tokens,
      # X worked out as it resolves.
      # 706.2: "you create a number of Treasure tokens equal to the result", of the die just rolled.
      match = Regex.run(~r/^(?:you )?create a number of (.+) equal to the result$/, text) ->
        clause("create X #{Enum.at(match, 1)}", ctx)

      match = Regex.run(~r/^create a number of (.+) equal to (.+)$/, text) ->
        [_, tokens, amount] = match
        made = clause("create X #{tokens}", %{ctx | effects: []})
        %{made | effects: ctx.effects ++ replace_x(made.effects, amount(amount))}

      # "create a 3/3 ... token with deathtouch and a 3/3 ... token with lifelink", "create a
      # 2/2 ... token with vigilance, a 3/3 ... token, and a 4/4 ... token with trample": each.
      match =
          Regex.run(~r/^create (.+? tokens?(?: with .+?)?),? and (an? \d+\/\d+ .+)$/, text) ->
        [_, first, last] = match

        (String.split(first, ~r/(?<=\w), (?=an? \d+\/\d+ )/) ++ [last])
        |> Enum.reduce(ctx, &clause("create " <> &1, &2))

      # "Each player other than its controller creates a token that's a copy of it": of the
      # target, as it last existed.
      match =
          is_integer(ctx.it) &&
            Regex.run(~r/^each player other than its controller creates (.+)$/, text) ->
        made = clause("create " <> Enum.at(match, 1), %{ctx | effects: []})
        each = for e <- made.effects, do: {:as_others_than_controller_of, ctx.it, e}
        %{made | effects: ctx.effects ++ each}

      # 111.2: "each player creates a Lander token": under each one's control.
      (match = Regex.run(~r/^(.+?) creates? (.+)$/, text)) &&
          match?({:ok, _}, Effect.player(Enum.at(match, 1))) ->
        [_, player, tokens] = match
        {:ok, subject} = Effect.player(player)

        with {:ok, who, ctx} when who != :you <- who(subject, ctx, text) do
          made = clause("create " <> tokens, %{ctx | effects: []})

          effects =
            for effect <- made.effects do
              case effect do
                {kind, n, name} when kind in [:create_tokens, :create_tapped_tokens] ->
                  {kind, n, name, who}

                _ ->
                  throw({:unsupported, text})
              end
            end

          %{made | effects: ctx.effects ++ effects}
        else
          {:ok, :you, ctx} -> clause("create " <> Enum.at(match, 2), ctx)
          _ -> throw({:unsupported, text})
        end

      # 601.2f: "spells they cast this turn cost {2} more to cast" (the player the ability is
      # about), "spells you cast ...".
      match =
          Regex.run(~r/^spells (they|you) cast this turn cost \{(\d+)\} more to cast$/, text) ->
        [_, whose, n] = match
        who = if whose == "you", do: :you, else: ctx.player || throw({:unsupported, text})
        emit(ctx, {:spells_cost_more, String.to_integer(n), who})

      # "Until your next turn, spells your opponents cast cost {1} more to cast": for longer.
      match =
          Regex.run(
            ~r/^until your next turn, spells your opponents cast cost \{(\d+)\} more to cast$/,
            text
          ) ->
        emit(
          ctx,
          {:spells_cost_more, String.to_integer(Enum.at(match, 1)), :each_opponent,
           :your_next_turn}
        )

      # 601.2f: "the next spell you cast this turn costs {1} less to cast".
      match =
          Regex.run(~r/^the next spell you cast this turn costs \{(\d+)\} less to cast$/, text) ->
        emit(ctx, {:next_spell_costs_less, String.to_integer(Enum.at(match, 1)), :you})

      # 608.2g: "(you may) cast the discarded card without paying its mana cost", the card
      # discarded just before, from the graveyard.
      text == "cast the discarded card without paying its mana cost" ->
        emit(ctx, {:cast_card, :discarded, :free})

      # 115.7c: "the spell's controller may choose new targets for it", after control of a
      # spell changed.
      text in [
        "then the spell's controller may choose new targets for it",
        "the spell's controller may choose new targets for it"
      ] ->
        i =
          Enum.find_index(ctx.targets, &(&1 == :spell or match?({:spell, _}, &1))) ||
            throw({:unsupported, text})

        emit(ctx, {:choose_new_targets, i})

      # "Gain control of that spell and you may choose new targets for it": its new controller.
      text == "choose new targets for it" and is_integer(ctx.it) and
          (Enum.at(ctx.targets, ctx.it) == :spell or
             match?({:spell, _}, Enum.at(ctx.targets, ctx.it))) ->
        emit(ctx, {:choose_new_targets, ctx.it})

      # 115.7: "change the target of target spell with a single target to ~".
      match = Regex.run(~r/^change the target of (target .+) to ~$/, text) ->
        [_, what] = match
        i = length(ctx.targets)

        %{ctx | targets: ctx.targets ++ [requirement(what)]}
        |> emit({:change_target_to_source, i})

      # 115.7: "change the target of target spell or ability with a single target": its
      # controller chooses another legal target for it.
      match = Regex.run(~r/^change the target of (target .+)$/, text) ->
        [_, what] = match
        i = length(ctx.targets)

        %{ctx | targets: ctx.targets ++ [requirement(what)]}
        |> emit({:change_target, i})

      # 500.8: "after this phase, there is an additional combat phase".
      text in [
        "after this phase, there is an additional combat phase",
        "there is an additional combat phase after this phase"
      ] ->
        emit(ctx, {:additional_combat})

      # 500.8: with a main phase after it.
      text ==
          "after this main phase, there is an additional combat phase followed by an additional main phase" ->
        emit(ctx, {:additional_combat, :main})

      # 615.12: "damage can't be prevented this turn".
      text == "damage can't be prevented this turn" ->
        emit(ctx, {:unpreventable})

      # 205.1b: a card returned to the battlefield "is an enchantment" (not a creature),
      # for as long as it's there.
      text in ["it's an enchantment", "it's an artifact"] and
          match?({:return_card, _, _}, List.last(ctx.effects)) ->
        type = if text == "it's an enchantment", do: :enchantment, else: :artifact
        {before, [{:return_card, which, opts}]} = Enum.split(ctx.effects, -1)
        %{ctx | effects: before ++ [{:return_card, which, Map.put(opts, :set_types, [type])}]}

      # 614.1a: "until your next turn, if a source would deal damage to that player or a
      # permanent that player controls, it deals double that damage instead": the static
      # replacement ("If a source would deal damage to an opponent or ...") as an effect on a
      # player (`Doppelgang.Events.replace/5`).
      text =~
          ~r/^until your next turn, if a source would deal damage to that player or a permanent (?:that player|an opponent) controls, it deals double that damage instead$/ ->
        case who({:ref, :that_player}, ctx, text) do
          {:ok, who, ctx} -> emit(ctx, {:damage_changed, {:times, 2}, who, :your_next_turn})
          :error -> throw({:unsupported, text})
        end

      # "Exile this spell and four cards named ~ from your graveyard": the resolving spell and
      # that many cards with its name, all or none.
      match = Regex.run(~r/^exile ~ and #{@number} cards named ~ from your graveyard$/, text) ->
        emit(ctx, {:exile_with_namesakes, number(Enum.at(match, 1))})

      # 205.1b, 611.2a: "It's a Phyrexian in addition to its other types", of what an effect just
      # put onto the battlefield, for as long as it's there.
      match =
          ctx.it == :entered &&
            Regex.run(~r/^it's (an? .+ in addition to its other types)$/, text) ->
        emit(ctx, {:become, Map.put(becomes(Enum.at(match, 1)), :until, :indefinite), :entered})

      # 205.1b, 611.2a: a card returned to the battlefield "has flying and is an Angel in
      # addition to its other types", for as long as it's there.
      match =
          match?({:return_card, _, _}, List.last(ctx.effects)) &&
            Regex.run(
              ~r/^it(?: has (.+) and is|'s) an? (\w+) in addition to its other types$/,
              text
            ) ->
        [_, has, subtype] = match
        subtype = known(@subtypes, String.downcase(subtype), "subtype")
        keywords = if has == "", do: [], else: has_keywords([has])
        gains = %{keywords: keywords, add_subtypes: [subtype], until: :indefinite}
        {before, [{:return_card, which, opts}]} = Enum.split(ctx.effects, -1)
        %{ctx | effects: before ++ [{:return_card, which, Map.put(opts, :gains, gains)}]}

      # "Create two of those tokens instead": the token just read.
      (match = Regex.run(~r/^create #{@number} of those tokens$/, text)) && ctx.token ->
        # (Those tokens are tapped, or attacking, as the ones just read were.)
        kind = ctx.token_kind

        emit(ctx, {kind, number(Enum.at(match, 1)), ctx.token})

      # "Its controller creates two Treasure tokens": the controller of the target an effect
      # before acted on, as the Effect reading of "its controller creates" does.
      # ("They create": the controller of a permanent an opponent controls.)
      is_integer(ctx.it) and
          (String.starts_with?(text, "its controller creates ") or
             (String.starts_with?(text, "they create ") and
                match?(
                  {kind, _} when kind in [:permanent, :creature],
                  Enum.at(ctx.targets, ctx.it)
                ))) ->
        who = {:controller_of, ctx.it}

        ctx =
          clause(
            String.replace(text, ~r/^(?:its controller creates|they create) /, "create "),
            ctx
          )

        %{ctx | effects: List.update_at(ctx.effects, -1, &Tuple.append(&1, who))}

      # "Create a Food token or a Treasure token": one of them, chosen as it resolves.
      match = Regex.run(~r/^create an? (\w+) token or an? (\w+) token$/, text) ->
        [_ | names] = match
        ctx = Enum.reduce(names, ctx, &predefined_token/2)
        emit(ctx, {:choose_quality, names, {:create_tokens, 1, :chosen}})

      # 111.10: predefined tokens ("create ten tapped Treasure tokens"); 701.16a:
      # investigating creates a Clue.
      match = Regex.run(~r/^create #{@number} (tapped )?(\w+) tokens?$/, text) ->
        [_, n, tapped, name] = match
        kind = if tapped == "", do: :create_tokens, else: :create_tapped_tokens
        predefined(name, number(n), ctx, kind)

      # 701.16a: investigating is creating a Clue token ("investigate for each ...": once
      # for each).
      text == "investigate" or String.starts_with?(text, "investigate for each ") ->
        clause("create a Clue token" <> String.replace_prefix(text, "investigate", ""), ctx)

      # Empower: "put that many loyalty counters on a Jace token you control. If you don't
      # control one, first create a blue Jace planeswalker token with ..." (its reminder
      # text, the token below).
      match = Regex.run(~r/^empower (\w+) (\w+)$/, text) ->
        [_, name, n] = match
        text = Map.get(@empowered, name) || throw({:unsupported, text})
        {:ok, token, %{}} = parse(text)
        token = token |> Map.drop([:name, :mana_cost]) |> Map.put(:colours, [:U])
        ctx = %{ctx | tokens: Map.put(ctx.tokens, name, token)}
        emit(ctx, {:empower, name, number(n)})

      # A quoted ability for the token just created ("It has ...").
      match = ctx.token && Regex.run(~r/^it has «(\d+)»$/, text) ->
        quoted = Enum.at(ctx.quotes, String.to_integer(Enum.at(match, 1)))
        tokens = Map.update!(ctx.tokens, ctx.token, &Map.merge(&1, token_abilities(quoted)))
        %{ctx | tokens: tokens}

      inner = trailing_if(text, ctx) ->
        inner

      true ->
        throw({:unsupported, text})
    end
  end

  # 111.4: a token's name is its subtypes plus "Token"; here, just its subtypes.
  # Two different tokens with the same subtypes on one card (Wurmcoil Engine's) are told
  # apart by their keywords.
  defp add_token(ctx, kind, n, subtypes, token, keywords) do
    name =
      case ctx.tokens do
        %{^subtypes => other} when other != token ->
          Enum.join([subtypes, "with" | Enum.map(keywords, &Atom.to_string/1)], " ")

        _ ->
          subtypes
      end

    # "It" and "that token" after are the token just created.
    ctx = %{
      ctx
      | tokens: Map.put(ctx.tokens, name, token),
        token: name,
        token_kind: kind,
        it: :token
    }

    emit(ctx, {kind, n, name})
  end

  # 702.73a: changeling.
  defp every_creature_type(subtypes), do: Enum.uniq(subtypes ++ Words.creature_types())

  # A quoted ability, read as a line of the token's rules text ("this token" is `~`).
  @doc """
  701.54c: the triggered abilities the Ring's emblem gains, in order, the
  second to the fourth time the Ring tempts a player (the first, "Your
  Ring-bearer is legendary and can't be blocked by creatures with greater
  power", is `Doppelgang.Characteristics.supertypes/2` and
  `Doppelgang.Combat.can_block?/3`).
  """
  def ring do
    for text <- [
          "Whenever your Ring-bearer attacks, draw a card, then discard a card.",
          "Whenever your Ring-bearer becomes blocked by a creature, that creature's controller sacrifices it at end of combat.",
          "Whenever your Ring-bearer deals combat damage to a player, each opponent loses 3 life."
        ] do
      %{triggers: [trigger]} = token_abilities(text)
      trigger
    end
  end

  # A quoted ability (one a token or a permanent is given), each with its words as `:text`.
  # 707.9b: "except it has haste and "At the beginning of the end step, sacrifice this
  # token."": the abilities of a quoted one are added to the copy's (`{:abilities, card}`).
  defp copy_exceptions(except, ctx, text) do
    Enum.map(except, fn
      {:quoted, i} -> {:abilities, quoted_abilities(Enum.at(ctx.quotes, i), text)}
      other -> other
    end)
  end

  defp quoted_abilities(quote, text) do
    case token_abilities(quote) do
      %{} = card when map_size(card) > 0 ->
        Map.take(card, [:abilities, :triggers, :statics, :ability_cost_reductions])

      _ ->
        throw({:unsupported, text})
    end
  end

  # 611.2a: a triggered ability gained until end of turn, quoted.
  defp granted_trigger(nil, _ctx, _text), do: []

  defp granted_trigger(i, ctx, text),
    do: [{:grant_abilities, granted_abilities(Enum.at(ctx.quotes, i), text), :each}]

  # What a quoted ability gives until end of turn: one triggered or activated ability.
  defp granted_abilities(quoted, text \\ nil) do
    case token_abilities(quoted) do
      %{triggers: [_]} = abilities when map_size(abilities) == 1 -> abilities
      %{abilities: [_ | _]} = abilities when map_size(abilities) == 1 -> abilities
      _ -> throw({:unsupported, text || quoted})
    end
  end

  # "... and gains double strike", "... and gains "Whenever ~ deals combat damage to a
  # player, ..."": keywords and triggered abilities it has too.
  defp gained(changes, [], _ctx, _text), do: changes

  defp gained(changes, [gains], ctx, text) do
    {keywords, triggers} =
      case Regex.run(~r/^«(\d+)»$/, gains) do
        [_, i] ->
          case token_abilities(Enum.at(ctx.quotes, String.to_integer(i))) do
            %{} = card when map_size(card) > 0 ->
              if Map.keys(card) -- [:keywords, :triggers] != [],
                do: throw({:unsupported, text})

              {Map.get(card, :keywords, []), Map.get(card, :triggers, [])}

            _ ->
              throw({:unsupported, text})
          end

        nil ->
          {has_keywords([gains]), []}
      end

    changes
    |> Map.update(:keywords, keywords, &(&1 ++ keywords))
    |> then(&if triggers == [], do: &1, else: Map.put(&1, :triggers, triggers))
  end

  defp emblem_static?(%{condition: nil, affects: {kind, _}}),
    do: kind in [:your_creatures, :your_type, :your_subtype, :yours]

  defp emblem_static?(_), do: false

  # The abilities a quoted text gives an object: its triggered, activated and static ones.
  defp granted_text(quote) do
    gained = token_abilities(quote)

    if Map.drop(gained, [:triggers, :abilities, :keywords]) == %{},
      do: gained,
      else: throw({:unsupported, quote})
  end

  # An ability quoted in it is in single quotes ("with 'This token gets +1/+1 ...'"). The tokens
  # it makes are the card's (`quoted_tokens/1`).
  defp token_abilities(text) do
    text = Regex.replace(~r/(?<= )'([A-Z~{][^']*(?:'s [^']*)*)'/, text, "\"\\1\"")
    # A keyword quoted ("equip {2}") has no full stop.
    text = String.replace(text, ~r/^(Equip (?:\{[^}]+\})+|Crew \d+)\.$/, "\\1")
    {card, [], tokens} = line(normalise(text, "\u0000"), false, {%{}, [], %{}})
    Process.put(:quoted_tokens, Map.merge(Process.get(:quoted_tokens, %{}), tokens))
    with_text(card, %{}, text, "~")
  end

  # Reads a card, with the tokens that abilities quoted in its text make among its tokens.
  defp quoted_tokens(read) do
    outer = Process.put(:quoted_tokens, %{})
    result = read.()
    quoted = Process.delete(:quoted_tokens)
    if outer, do: Process.put(:quoted_tokens, outer)

    with {:ok, card, tokens} <- result, do: {:ok, card, Map.merge(quoted, tokens)}
  end

  # 111.10: predefined tokens, as if they were cards.
  @predefined %{
    "Treasure" =>
      "Treasure\nArtifact — Treasure\n{T}, Sacrifice this artifact: Add one mana of any color.",
    "Gold" => "Gold\nArtifact — Gold\nSacrifice this artifact: Add one mana of any color.",
    "Mutagen" =>
      "Mutagen\nArtifact — Mutagen\n{1}, {T}, Sacrifice this artifact: Put a +1/+1 counter on target creature. Activate only as a sorcery.",
    # (Its text: "It's a land with "{T}: Add {C}" and "{1}: This token becomes a 2/2 creature with all
    # creature types until end of turn. It's still a land."")
    "Mutavault" =>
      "Mutavault\nLand\n{T}: Add {C}.\n{1}: This land becomes a 2/2 creature with all creature types until end of turn. It's still a land.",
    "Clue" => "Clue\nArtifact — Clue\n{2}, Sacrifice this artifact: Draw a card.",
    "Food" => "Food\nArtifact — Food\n{2}, {T}, Sacrifice this artifact: You gain 3 life.",
    "Blood" =>
      "Blood\nArtifact — Blood\n{1}, {T}, Discard a card, Sacrifice this artifact: Draw a card.",
    "Heartwood" =>
      "Heartwood\nArtifact — Heartwood\nColor indicator: {R}{G}\n{T}: Add {R} or {G}.",
    "Young Hero Role" =>
      "Young Hero Role\nEnchantment — Aura Role\nEnchant creature\nEnchanted creature has \"Whenever this creature attacks, if its toughness is 3 or less, put a +1/+1 counter on it.\"",
    "Monster Role" =>
      "Monster Role\nEnchantment — Aura Role\nEnchant creature\nEnchanted creature gets +1/+1 and has trample.",
    "Royal Role" =>
      "Royal Role\nEnchantment — Aura Role\nEnchant creature\nEnchanted creature gets +1/+1 and has ward {1}.",
    "Shard" =>
      "Shard\nEnchantment — Shard\n{2}, Sacrifice this enchantment: Scry 1, then draw a card.",
    "Powerstone" =>
      "Powerstone\nArtifact — Powerstone\n{T}: Add {C}. This mana can't be spent to cast a nonartifact spell.",
    "Lander" =>
      "Lander\nArtifact — Lander\n{2}, {T}, Sacrifice this artifact: Search your library for a basic land card, put it onto the battlefield tapped, then shuffle.",
    # A creature: "{1}" is its mana cost.
    "Gingerbrute" =>
      "Gingerbrute {1}\nArtifact Creature — Food Golem 1/1\nHaste\n{1}: This token can't be blocked this turn except by creatures with haste.\n{2}, {T}, Sacrifice this token: You gain 3 life.",
    "Map" =>
      "Map\nArtifact — Map\n{1}, {T}, Sacrifice this artifact: Target creature you control explores. Activate only as a sorcery.",
    # 701.53a, 111.10i: a transforming double-faced token.
    "Incubator" =>
      "Incubator\nArtifact — Incubator\n{2}: Transform this artifact.\n//\nPhyrexian Token\nArtifact Creature — Phyrexian 0/0"
  }

  defp predefined(name, n, ctx, kind) do
    ctx = predefined_token(name, ctx)
    emit(%{ctx | token: name}, {kind, n, name})
  end

  # 708.2a: what a face-down permanent is, known by name as a token is.
  defp face_down(ctx) do
    face_down = %{types: [:creature], subtypes: [], power: 2, toughness: 2, colours: []}
    %{ctx | tokens: Map.put(ctx.tokens, "Face-down creature", face_down)}
  end

  # A predefined token's characteristics, and its back face's if it has one (a token
  # that transforms, 111.10i).
  defp predefined_token(name, ctx) do
    text = Map.get(@predefined, name) || throw({:unsupported, "#{name} token"})
    {:ok, token, %{}} = parse(text)
    faces = Map.get(token, :faces, [])
    tokens = for face <- [token | faces], into: %{}, do: {face.name, token_attrs(face)}
    %{ctx | tokens: Map.merge(ctx.tokens, tokens)}
  end

  defp token_attrs(face),
    do:
      face
      |> Map.drop([:name, :faces, :whole])
      |> Map.reject(&(&1 == {:mana_cost, []}))
      |> Map.put_new(:colours, [])

  defp colour(word), do: known(@colours, word, "colour")

  # An effect on several targets ("each of up to two target creatures", `{:each, [index]}`)
  # is one effect for each. (`{:each, index}`, X targets with the one requirement, stays.)
  defp emit(ctx, effect) do
    case Enum.find(Tuple.to_list(effect), &match?({:each, [_ | _]}, &1)) do
      nil ->
        %{ctx | effects: ctx.effects ++ [effect]}

      {:each, indices} = each ->
        # "Those creatures": the targets just acted on.
        ctx = %{ctx | those: {:targets, indices}}

        effects =
          for i <- indices do
            effect
            |> Tuple.to_list()
            |> Enum.map(&if(&1 == each, do: i, else: &1))
            |> List.to_tuple()
          end

        %{ctx | effects: ctx.effects ++ effects}
    end
  end

  # 701.24d: "shuffle up to four target cards from your graveyard into your library": the
  # library is shuffled even with none of them.
  defp shuffled_anyway(ctx, {several, _} = what) when several in [:each, :each_from] do
    if yours_in_graveyard?(ctx, what),
      do: emit(ctx, {:shuffle_library, :you}),
      else: ctx
  end

  defp shuffled_anyway(ctx, _what), do: ctx

  defp yours_in_graveyard?(ctx, {_, indices}) do
    Enum.all?(List.wrap(indices), fn i ->
      case Enum.at(ctx.targets, i) do
        {_, {:card_in_your_graveyard, _}} -> true
        {_, :creature_card_in_your_graveyard} -> true
        _ -> false
      end
    end)
  end

  # "That many": as many as were chosen or paid for before, X (nil if nothing was).
  # "That many": as many as were chosen before, or as the event that triggered it says.
  defp chosen_amount(:that_many, %{chose: true}), do: {:amount, :x}
  defp chosen_amount({:that_many, :plus, n}, %{chose: true}), do: {:amount, {:plus, n, :x}}
  defp chosen_amount(:that_many, %{event_amount: true}), do: {:amount, :event}
  defp chosen_amount(:that_many, _ctx), do: nil
  defp chosen_amount(n, _ctx), do: effect_amount(n)

  # 107.3: X, the value chosen as it was cast, unless "where X is ..." says otherwise.
  defp number("X"), do: {:amount, :x}
  defp number(text), do: Map.get_lazy(@numbers, text, fn -> String.to_integer(text) end)

  # The player an effect acts on, as `who` in an effect: :you, :each_opponent or the index
  # of a target. With no subject, the sentence's subject so far.
  defp player("", ctx), do: {ctx.subject, ctx}

  defp player(phrase, ctx) do
    with {:ok, subject} <- Effect.player(phrase),
         {:ok, who, ctx} when who != :each_player <- who(subject, ctx, phrase) do
      {who, ctx}
    else
      _ -> throw({:unsupported, phrase})
    end
  end

  # The same, or each player ("each player shuffles their hand ..."), also the subject of what
  # follows ("then draws seven cards").
  defp each_player(phrase, ctx, text) do
    with {:ok, subject} <- Effect.player(phrase),
         {:ok, who, ctx} <- who(subject, ctx, text) do
      {who, %{ctx | subject: who}}
    else
      _ -> throw({:unsupported, text})
    end
  end

  # The object an effect acts on: the index of a target, or :source for the ability's own
  # permanent ("it" with nothing targeted yet).
  defp object(phrase, ctx)
       when phrase in ["it", "that permanent", "that creature", "that card", "that token"],
       do: {ctx.it || :source, ctx}

  defp object("~", ctx), do: {:source, ctx}

  # What the Aura or Equipment that's the source is attached to (not targeted).
  defp object(phrase, ctx)
       when phrase in ["enchanted creature", "enchanted permanent", "equipped creature"],
       do: {:attached, ctx}

  defp object(phrase, ctx) do
    with {:ok, object} <- Object.read(phrase),
         {:ok, i, ctx} <- targeted(object, ctx) do
      {i, ctx}
    else
      _ -> throw({:unsupported, phrase})
    end
  end

  # An effect `Doppelgang.Oracle.Effect` reads, as the term `Doppelgang.Resolution`
  # resolves: the new ctx, or nil for one with no term here (read by the clauses after it,
  # or unsupported).
  defp verb_effect(text, ctx) do
    case Effect.read(text) do
      {:ok, effect} ->
        verb_effect(effect, text, ctx)

      :error ->
        case Effect.read_compound(text) do
          {:ok, [first, second]} ->
            # "Target creature gets +1/+0 until end of turn and can't be blocked this turn": the
            # one target, not another.
            second =
              if match?(%Object{determiner: :target, count: {1, 1}}, second.subject),
                do: %{second | subject: {:ref, :it}},
                else: second

            with %{} = ctx <- verb_effect(first, text, ctx), do: verb_effect(second, text, ctx)

          :error ->
            nil
        end
    end
  end

  # 610.3: exiled until the source leaves the battlefield.
  defp verb_effect(%Effect{verb: :exile, duration: :source_leaves, object: object}, text, ctx) do
    case acted_on(object, ctx, text) do
      {:ok, what, ctx} -> emit(ctx, {:exile_until, what})
      # "Exile all artifacts and creatures ... until ~ leaves the battlefield."
      {:all, requirement, ctx} -> each(ctx, requirement, [{:exile_until, :each}])
      _ -> nil
    end
  end

  # 610.3: exiled until something happens ("until an opponent becomes the monarch").
  defp verb_effect(%Effect{verb: :exile, duration: {:until, events}, object: object}, text, ctx) do
    case acted_on(object, ctx, text) do
      {:ok, what, ctx} -> emit(ctx, {:exile_until, what, events})
      _ -> nil
    end
  end

  # 613.1b: "gain control of target creature until end of turn", or for as long as the
  # source remains on the battlefield (611.2b).
  defp verb_effect(
         %Effect{verb: :gain_control, duration: :you_control_source} = effect,
         text,
         ctx
       ) do
    case acted_on(effect.object, ctx, text) do
      {:ok, what, ctx} -> emit(ctx, {:gain_control, what, :while_source})
      _ -> nil
    end
  end

  defp verb_effect(%Effect{verb: :gain_control, duration: duration} = effect, text, ctx)
       when duration in [:end_of_turn, :source_leaves] do
    case acted_on(effect.object, ctx, text) do
      {:ok, what, ctx} when duration == :end_of_turn -> emit(ctx, {:gain_control, what})
      {:ok, what, ctx} -> emit(ctx, {:gain_control_while, what})
      _ -> nil
    end
  end

  # 701.12: control for good, of the player the sentence is about ("that player gains
  # control of this artifact").
  defp verb_effect(%Effect{verb: :gain_control, duration: nil} = effect, text, ctx) do
    # "An opponent gains control of ~": with two players, the one there is.
    subject =
      case effect.subject do
        %Object{determiner: :a, nouns: [[{:noun, :opponent}]]} = o -> %{o | determiner: :each}
        subject -> subject
      end

    with {:ok, who, ctx} <- who(subject, ctx, text) do
      case acted_on(effect.object, ctx, text) do
        {:ok, what, ctx} ->
          emit(ctx, {:take_control, who, what})

        # "Gain control of all Rat tokens."
        {:all, requirement, ctx} when who == :you ->
          each(ctx, requirement, [{:take_control, :each}])

        _ ->
          nil
      end
    else
      _ -> nil
    end
  end

  # 707.2, 111.1: tokens that are copies of an object (`Doppelgang.Copy`); "it" after is
  # the token.
  defp verb_effect(%Effect{verb: :create, token: %{copy_of: of, except: except}} = e, text, ctx) do
    case acted_on(of, ctx, text) do
      {:ok, what, ctx} ->
        emit(
          %{ctx | it: :token},
          {:create_copies, effect_amount(e.amount), what, copy_exceptions(except, ctx, text),
           e.to}
        )

      _ ->
        nil
    end
  end

  # 111.1: tokens created under the controller's control; 506.3: "tapped and attacking".
  defp verb_effect(
         %Effect{verb: :create, token: token, amount: n, to: to, subject: subject},
         _text,
         ctx
       )
       when subject in [nil, {:ref, :exiled_owner}, {:ref, :its_controller}] do
    abilities =
      for i <- List.wrap(token.quote), reduce: %{} do
        gained ->
          # (The full stop of one that isn't the last is outside the quotes, or not there.)
          quoted = String.trim_trailing(Enum.at(ctx.quotes, i), ".") <> "."
          Map.merge(gained, token_abilities(quoted), fn _, a, b -> a ++ b end)
      end

    attrs =
      token
      |> Map.take([:types, :subtypes, :colours, :power, :toughness, :supertypes])
      |> then(fn attrs ->
        if :changeling in token.keywords,
          do: Map.update!(attrs, :subtypes, &every_creature_type/1),
          else: attrs
      end)
      |> then(
        &if token.keywords -- [:changeling] == [],
          do: &1,
          else: Map.put(&1, :keywords, token.keywords)
      )
      |> then(&if :prowess in token.keywords, do: Map.put(&1, :triggers, [prowess()]), else: &1)
      |> Map.merge(abilities, fn
        key, a, b when key in [:keywords, :triggers] -> a ++ b
        _, _, b -> b
      end)

    # 305.6: a land token's basic land types give it their mana abilities.
    attrs =
      case intrinsic(attrs) do
        [] -> attrs
        mana -> Map.update(attrs, :abilities, mana, &(mana ++ &1))
      end

    kind =
      case to do
        nil -> :create_tokens
        :tapped -> :create_tapped_tokens
        :attacking -> :create_attacking_tokens
      end

    name = Enum.map_join(token.subtypes, " ", &@subtype_names[&1])
    # Tokens are looked up by name across cards: an X/X one isn't another card's fixed one.
    name =
      cond do
        token[:name] -> token.name
        is_integer(token.power) -> name
        true -> "X/X " <> name
      end

    before_it = ctx.it
    ctx = add_token(ctx, kind, effect_amount(n), name, attrs, token.keywords)

    # "The exiled card's owner creates ...": who creates them.
    case subject do
      nil ->
        ctx

      {:ref, :exiled_owner} ->
        %{ctx | effects: List.update_at(ctx.effects, -1, &Tuple.append(&1, :exiled_owner))}

      # The controller of what the effect before acted on (400.7: as it last existed).
      {:ref, :its_controller} when is_integer(before_it) ->
        who = {:controller_of, before_it}
        %{ctx | effects: List.update_at(ctx.effects, -1, &Tuple.append(&1, who))}

      {:ref, :its_controller} ->
        throw({:unsupported, "its controller creates"})
    end
  end

  # 701.21a: "each player sacrifices a creature" (in turn order, each knowing what was
  # chosen before, 101.4), "target player sacrifices two nontoken creatures"; "sacrifice a
  # creature or land" (its controller).
  defp verb_effect(%Effect{verb: :sacrifice, subject: subject, object: object}, text, ctx)
       when (subject != nil or is_struct(object, Object)) and
              not (is_struct(object, Object) and object.determiner == :count and
                     elem(object.count, 0) != elem(object.count, 1)) do
    with {:ok, n, kind} <- sacrificed(object),
         {:ok, who, ctx} <- who(subject, ctx, text) do
      if who == :each_player,
        do: emit(ctx, {:sacrifice_each, n, kind}),
        else: emit(ctx, {:sacrifice_n, n, kind, who})
    else
      _ -> nil
    end
  end

  # 118.12: "counter target spell unless its controller pays {3}".
  defp verb_effect(%Effect{verb: :counter_unless_pays, object: object, cost: cost}, text, ctx) do
    case acted_on(object, ctx, text) do
      {:ok, what, ctx} -> emit(ctx, {:counter_unless_pays, cost, what})
      _ -> nil
    end
  end

  # "Put ~'s counters on that creature": each counter on the source as it last existed.
  defp verb_effect(%Effect{verb: :put_source_counters, object: object}, text, ctx) do
    case acted_on(object, ctx, text) do
      # (On the ability's source: another's counters, of the creature it triggered on.)
      {:ok, :source, ctx} -> emit(ctx, {:move_counters, :source})
      # ("Whenever another creature you control dies, put its counters on target creature": its.)
      {:ok, what, %{event_it: :subject} = ctx} -> emit(ctx, {:move_counters, what})
      {:ok, what, ctx} -> emit(ctx, {:put_source_counters, what})
      _ -> nil
    end
  end

  # 701.3a: "attach an Equipment that was attached to ~ to that creature": one chosen as
  # it resolves, attached to the object.
  defp verb_effect(%Effect{verb: :attach, subject: attached, object: object}, text, ctx) do
    with {:ok, subject, read} <- attached_subject(attached, ctx, text),
         # (Naming the Equipment itself doesn't make it "it": "attach ~ to it".)
         ctx = if(attached == {:ref, :self}, do: ctx, else: read),
         {:ok, what, ctx} <- attached_to_what(object, ctx, text) do
      case subject do
        # "Attach ~ to a creature you control": chosen as it resolves.
        :source when is_tuple(what) and elem(what, 0) == :chosen ->
          emit(ctx, {:each_chosen, {1, 1}, elem(what, 1), [{:attach, :each}]})

        # 701.3a: the Equipment itself attaches to the target, an Aura to what it put onto the
        # battlefield
        # (or to what a triggered ability is about: "attach ~ to it").
        :source
        when is_integer(what) or what == :entered or (what == :subject and ctx.token == nil) ->
          emit(ctx, {:attach, what})

        # "Attach it to ~": the target attaches to the ability's source.
        i when is_integer(i) and what == :source ->
          emit(ctx, {:attach_target, i})

        # The permanent the trigger is about ("that Equipment") attaches to the target.
        :subject when is_integer(what) ->
          emit(ctx, {:attach_subject, what})

        {:chosen, requirement} ->
          emit(%{ctx | it: :chosen}, {:each_chosen, {1, 1}, requirement, [{:attach_to, what}]})

        _ ->
          nil
      end
    else
      _ -> nil
    end
  end

  # 702.26a: phasing out.
  defp verb_effect(%Effect{verb: :phase_out, subject: subject}, text, ctx) do
    case acted_on(subject, ctx, text) do
      {:ok, what, ctx} -> emit(ctx, {:phase_out, what})
      _ -> nil
    end
  end

  # 613.1f: "that permanent loses all abilities for as long as ~ remains on the
  # battlefield", "target creature loses all abilities until your next turn".
  defp verb_effect(%Effect{verb: :lose_abilities, subject: subject, duration: d}, text, ctx)
       when d in [:end_of_turn, :your_next_turn, :source_leaves] do
    changes = %{loses_abilities: true}
    changes = if d == :end_of_turn, do: changes, else: Map.put(changes, :until, d)

    case acted_on(subject, ctx, text) do
      {:ok, what, ctx} -> emit(ctx, {:become, changes, what})
      {:all, requirement, ctx} -> each(ctx, requirement, [{:become, changes, :each}])
      _ -> nil
    end
  end

  # 614.1c: "that creature enters with an additional +1/+1 counter on it", a spell.
  defp verb_effect(
         %Effect{verb: :enters_with, subject: subject, counters: [{kind, n}]},
         text,
         ctx
       ) do
    with {:ok, what, ctx} <- acted_on(subject, ctx, text),
         amount when amount != nil <- entering_amount(n) do
      emit(ctx, {:enters_with_counters, kind, amount, what})
    else
      _ -> nil
    end
  end

  defp verb_effect(%Effect{verb: :top_or_bottom, object: object, choices: where}, text, ctx) do
    case acted_on(object, ctx, text) do
      {:ok, what, ctx} when where == [:top, :bottom] -> emit(ctx, {:top_or_bottom, what})
      {:ok, what, ctx} -> emit(ctx, {:top_or_bottom, where, what})
      _ -> nil
    end
  end

  # "Can't be the target of spells or abilities your opponents control this turn."
  defp verb_effect(%Effect{verb: :shield, subject: subject}, text, ctx) do
    case acted_on(subject, ctx, text) do
      {:ok, what, ctx} -> emit(ctx, {:shield_from_opponents, what})
      {:all, requirement, ctx} -> each(ctx, requirement, [{:shield_from_opponents, :each}])
      _ -> nil
    end
  end

  # 702.16: protection from a quality chosen as it resolves.
  defp verb_effect(%Effect{verb: :protection_choice, subject: subject} = effect, text, ctx) do
    colours = for c <- ~w(W U B R G)a, do: {:colour, c}

    case acted_on(subject, ctx, text) do
      {:ok, what, ctx} ->
        emit(
          ctx,
          {:choose_quality, effect.choices ++ colours, {:grant, [{:protection, :chosen}], what}}
        )

      _ ->
        nil
    end
  end

  # 702.2: one of several keywords, chosen as it resolves.
  defp verb_effect(%Effect{verb: :keyword_choice, subject: subject} = effect, text, ctx) do
    case acted_on(subject, ctx, text) do
      {:ok, what, ctx} -> emit(ctx, {:choose_quality, effect.choices, {:grant, [:chosen], what}})
      _ -> nil
    end
  end

  # 701.28a: "transform ~" (`{:transform}`, its source), "transform all Incubator tokens
  # you control" (each of them).
  defp verb_effect(%Effect{verb: :transform, object: object, duration: nil}, text, ctx) do
    case acted_on(object, ctx, text) do
      {:ok, :source, ctx} -> emit(ctx, {:transform})
      {:all, requirement, ctx} -> each(ctx, requirement, [{:transform}])
      _ -> nil
    end
  end

  # 701.19 regenerate, 701.35a detain, 701.21a/701.26a "tap or untap target permanent".
  # 701.8a, 701.26a: "destroy all non-Giant creatures", "untap all lands you control":
  # each such permanent (608.2c). (Tapping or untapping each is a choice for each.)
  defp verb_effect(%Effect{verb: verb, object: object, duration: nil}, text, ctx)
       when verb in [:destroy, :exile, :tap, :untap, :counter, :sacrifice] or
              verb in [:regenerate, :detain, :tap_or_untap] do
    case acted_on(object, ctx, text) do
      # "Create a token. ... Sacrifice ~ and it deals that much damage": "it" after the source
      # is named is the source again, not the token.
      {:ok, :source, %{it: :token} = ctx} when verb == :sacrifice ->
        emit(%{ctx | it: nil}, {verb, :source})

      {:ok, what, ctx} when verb != :sacrifice or not is_integer(what) ->
        emit(ctx, {verb, what})

      {:all, requirement, ctx} when verb not in [:counter, :tap_or_untap] ->
        each(ctx, requirement, [{verb, :each}])

      # Peregrine Drake: "untap up to five lands", chosen as it resolves.
      {:count, {0, n}, {:permanent, [{:types, [:land]}]}, ctx} when verb == :untap ->
        emit(ctx, {:untap_lands, n})

      # "Exile a card from your graveyard": not targeted, chosen as it resolves; "its" and "the
      # exiled card" after it are that card.
      {:chosen, {zone, _} = requirement}
      when verb == :exile and zone in [:card_in_a_graveyard, :card_in_your_graveyard] ->
        emit(%{ctx | it: :exiled}, {:put_chosen, requirement, {1, 1}, :exile})

      # "Tap an untapped creature you control": one, chosen as it resolves.
      {:chosen, requirement} when verb in [:tap, :untap] ->
        emit(ctx, {:each_chosen, {1, 1}, requirement, [{verb, :each}]})

      # 701.21a: a player sacrifices only permanents they control.
      # "Exile any number of other nonland permanents you own and control".
      {:count, count, requirement, ctx} when verb in [:tap, :untap, :sacrifice, :exile] ->
        requirement = if verb == :sacrifice, do: controlled(requirement), else: requirement
        emit(%{ctx | chose: true}, {:each_chosen, count, requirement, [{verb, :each}]})

      _ ->
        nil
    end
  end

  # How it enters (`Effect.onto`) is the effect's last field, if it says anything.
  defp verb_effect(%Effect{verb: verb, object: object, to: to, subject: subject} = e, text, ctx)
       when verb in [:return, :put] do
    how = if subject == {:ref, :each_player}, do: Map.put(e.onto, :owner, true), else: e.onto

    return = fn what ->
      if how == %{},
        do: {:return_to_battlefield, what},
        else: {:return_to_battlefield, what, how}
    end

    onto = return.(:each)

    case {to, acted_on(object, ctx, text)} do
      {:hand, {:ok, what, ctx}} ->
        emit(ctx, {:return_to_hand, what})

      # "Return all creatures to their owners' hands".
      {:hand, {:all, requirement, ctx}} ->
        each(ctx, requirement, [{:return_to_hand, :each}])

      # Not targeted: the permanent is chosen as the ability resolves (608.2c).
      {:hand, {:chosen, {kind, _} = requirement}} when kind in [:permanent, :creature] ->
        emit(ctx, {:return_chosen, requirement})

      # A card from a graveyard put onto the battlefield ("return target creature card from
      # your graveyard to the battlefield", "put target creature card from a graveyard onto
      # the battlefield under your control").
      # 400.7: "it" after that is the new permanent (`:entered`).
      # (Not a permanent just exiled, which comes back as the clause after its exile says.)
      # "Return up to two target creature cards ... to the battlefield": each of them.
      {:battlefield, {:ok, what, ctx}}
      when is_integer(what) or what == :attached or elem(what, 0) in [:each, :each_from] ->
        if match?({:ref, _}, object) and is_integer(what) and
             not graveyard_card?(Enum.at(ctx.targets, what)),
           do: nil,
           else: emit(%{ctx | it: :entered}, return.(what))

      # "Return any number of target Aura and/or Equipment cards from your graveyard to the
      # battlefield attached to enchanted creature".
      {:battlefield_attached, {:ok, what, ctx}}
      when is_integer(what) or elem(what, 0) == :each_from ->
        emit(%{ctx | it: :entered}, {:return_to_battlefield_attached, what})

      # "Return all creature cards with mana value 2 or less from your graveyard to the
      # battlefield", "put all creature cards from all graveyards onto the battlefield
      # under your control": every card of the zone, at once.
      {:battlefield, {:all, {zone, _} = requirement, ctx}}
      when zone in [:card_in_a_graveyard, :card_in_your_graveyard] ->
        each(ctx, requirement, [onto])

      {:battlefield, {:all, {zone, _, filters} = requirement, ctx}}
      when zone in [:card_in_a_graveyard, :card_in_your_graveyard] ->
        ctx = each(ctx, requirement, [onto])
        # "The top creature card of your graveyard" is one: "that creature" after it.
        if :topmost in filters, do: %{ctx | it: :entered}, else: ctx

      # (400.7: the card its source became, of an ability that triggers as it leaves.)
      {{:library, position}, {:ok, what, ctx}} ->
        what = if what == :source and ctx.it == :source_card, do: :source_card, else: what
        emit(ctx, {:put_on_library, what, position})

      # "Put a land card from a graveyard onto the battlefield tapped under your control":
      # not targeted, chosen as it resolves (608.2c).
      {to, {:chosen, {zone, _} = requirement}}
      when zone in [:card_in_a_graveyard, :card_in_your_graveyard] ->
        emit(ctx, {:put_chosen, requirement, {1, 1}, to})

      # "Another permanent card from your graveyard": not one put there this way.
      {to, {:chosen, {zone, _, [:another]} = requirement}}
      when zone in [:card_in_a_graveyard, :card_in_your_graveyard] ->
        emit(ctx, {:put_chosen, requirement, {1, 1}, to})

      # "Return a creature card from your graveyard to the battlefield with a finality counter on it."
      {:battlefield, {:chosen, :creature_card_in_your_graveyard}} ->
        to = if how == %{}, do: :battlefield, else: {:battlefield, how}
        card = {:card_in_your_graveyard, [:creature]}
        emit(%{ctx | it: :entered}, {:put_chosen, card, {1, 1}, to})

      # "Put a creature card exiled with ~ onto the battlefield ... with a finality counter on
      # it. It gains haste."
      {:battlefield, {:chosen, {:card_exiled_with_source, _, _} = requirement}} ->
        to = if how == %{}, do: :battlefield, else: {:battlefield, how}
        emit(%{ctx | it: :entered}, {:put_chosen, requirement, {1, 1}, to})

      {to, {:count, {min, max}, {zone, _} = requirement, ctx}}
      when zone in [:card_in_a_graveyard, :card_in_your_graveyard] and is_integer(max) ->
        emit(ctx, {:put_chosen, requirement, {min, max}, to})

      # "Up to two creature cards with total mana value 4 or less from your graveyard": the
      # total is of those taken (`{min, max, total}`).
      {to, {:count, {min, max}, {zone, types, filters}, ctx}}
      when zone in [:card_in_a_graveyard, :card_in_your_graveyard] and is_integer(max) ->
        {total, filters} = Enum.split_with(filters, &match?({:total_mana_value, _}, &1))
        count = if total == [], do: {min, max}, else: {min, max, hd(total)}
        emit(ctx, {:put_chosen, {zone, types, filters}, count, to})

      {to, {:count, {min, max}, :creature_card_in_your_graveyard = requirement, ctx}}
      when is_integer(max) ->
        emit(ctx, {:put_chosen, requirement, {min, max}, to})

      # "Mill seven cards. Then put a creature card from among them onto the battlefield",
      # "put up to one enchantment card milled this way into your hand".
      {to, {:chosen, {:from_among, kinds}}} ->
        emit(entered_from_among(ctx, to), {:put_from_among, kinds, {1, 1}, to})

      # "Put each creature card milled this way onto the battlefield": all of them.
      {to, {:all, {:from_among, kinds}, ctx}} ->
        emit(entered_from_among(ctx, to), {:put_from_among, kinds, :all, to})

      {to, {:count, {min, max}, {:from_among, kinds}, ctx}} ->
        emit(ctx, {:put_from_among, kinds, {min, max}, to})

      {to, {:count, {min, max}, {:from_among, kinds, total}, ctx}} ->
        emit(ctx, {:put_from_among, kinds, {min, max, total}, to})

      _ ->
        nil
    end
  end

  # "Put a +1/+1 counter on target creature"; keyword counters (122.1b), "a flying counter,
  # a deathtouch counter, and a lifelink counter"; "on each other creature you control",
  # not targeted.
  # "Put up to three lore counters on it": one at a time, each if the player chooses to
  # (`{:may, ...}` within the one before).
  defp verb_effect(
         %Effect{verb: :put_counters, object: object, counters: [{kind, {0, n}}]},
         text,
         ctx
       ) do
    case acted_on(object, ctx, text) do
      {:ok, what, ctx} ->
        one = [{:put_counters, kind, 1, what}]

        may =
          Enum.reduce(2..n//1, {:may, :you, one, [], []}, fn _, more ->
            {:may, :you, one, [more], []}
          end)

        emit(ctx, may)

      _ ->
        nil
    end
  end

  defp verb_effect(%Effect{verb: :put_counters, object: object, counters: counters}, text, ctx) do
    counters = for {kind, n} <- counters, do: {kind, chosen_amount(n, ctx)}

    case {Enum.any?(counters, &(elem(&1, 1) == nil)), acted_on(object, ctx, text)} do
      {true, _} ->
        nil

      {_, {:ok, what, ctx}} ->
        Enum.reduce(counters, ctx, fn {kind, n}, ctx ->
          emit(ctx, {:put_counters, kind, n, what})
        end)

      {_, {:all, requirement, ctx}} ->
        each(ctx, requirement, for({kind, n} <- counters, do: {:put_counters, kind, n, :each}))

      # "Put two +1/+1 counters on up to one creature": chosen as it resolves; "it" after
      # that is each one chosen.
      {_, {:count, count, requirement, ctx}} ->
        actions = for {kind, n} <- counters, do: {:put_counters, kind, n, :each}
        emit(%{ctx | it: :chosen}, {:each_chosen, count, requirement, actions})

      {_, {:chosen, requirement}} ->
        emit(
          ctx,
          {:each_chosen, {1, 1}, requirement,
           for({kind, n} <- counters, do: {:put_counters, kind, n, :each})}
        )

      _ ->
        nil
    end
  end

  # 611.2a: an effect with no duration lasts as long as the object ("that token gains
  # haste").
  defp verb_effect(
         %Effect{verb: :gain, duration: nil, pt: nil, subject: {:ref, _}} = e,
         text,
         ctx
       )
       when e.keywords != [] do
    case acted_on(e.subject, ctx, text) do
      {:ok, what, ctx} ->
        emit(ctx, {:become, %{keywords: e.keywords, until: :indefinite}, what})

      # "They gain haste": each of those just put onto the battlefield.
      {:all, requirement, ctx} ->
        each(ctx, requirement, [{:become, %{keywords: e.keywords, until: :indefinite}, :each}])

      _ ->
        nil
    end
  end

  # 611.2b: "another target permanent gains indestructible for as long as you control ~".
  defp verb_effect(
         %Effect{verb: :gain, duration: :you_control_source, quote: nil} = e,
         text,
         ctx
       ) do
    case acted_on(e.subject, ctx, text) do
      {:ok, what, ctx} ->
        emit(ctx, {:become, %{keywords: e.keywords, until: :you_control_source}, what})

      _ ->
        nil
    end
  end

  # 701.10a: doubling a creature's power until end of turn is giving it +X/+0, X its power
  # as it resolves.
  defp verb_effect(
         %Effect{verb: :double_power, object: object, duration: :end_of_turn} = effect,
         text,
         ctx
       ) do
    case acted_on(object, ctx, text) do
      {:ok, i, ctx} when is_integer(i) ->
        ctx = emit(ctx, {:pump, {:amount, {:power, i}}, 0, i})
        if effect.keywords == [], do: ctx, else: emit(ctx, {:grant, effect.keywords, i})

      _ ->
        nil
    end
  end

  # 701.10a-b: "double the power and toughness of each creature you control": each gets
  # +X/+Y, its power and toughness as this resolves (`{:double, [:power, :toughness], what}`).
  defp verb_effect(
         %Effect{verb: :double, object: object, keywords: stats, duration: :end_of_turn},
         text,
         ctx
       ) do
    case acted_on(object, ctx, text) do
      {:ok, what, ctx} -> emit(ctx, {:double, stats, what})
      {:all, requirement, ctx} -> each(ctx, requirement, [{:double, stats, :each}])
      _ -> nil
    end
  end

  # 613.4d: switching power and toughness, after everything that changes them.
  defp verb_effect(%Effect{verb: :switch_pt, object: object, duration: :end_of_turn}, text, ctx) do
    case acted_on(object, ctx, text) do
      {:ok, i, ctx} when is_integer(i) -> emit(ctx, {:become, %{switch_pt: true}, i})
      _ -> nil
    end
  end

  # 701.10e: "double the number of +1/+1 counters on those creatures".
  defp verb_effect(
         %Effect{verb: :double_counters, object: object, counters: [{kind, _}]},
         text,
         ctx
       ) do
    case acted_on(object, ctx, text) do
      {:ok, what, ctx} -> emit(ctx, {:double_counters, kind, what})
      {:all, requirement, ctx} -> each(ctx, requirement, [{:double_counters, kind, :each}])
      _ -> nil
    end
  end

  # 601.2d, 603.3d: "distribute N counters among one or two target creatures": divided as
  # the targets are chosen, at least one to each, so there are at most N targets ("any
  # number of" is up to N). Each target's share is `{:divided, n, index}`.
  defp verb_effect(
         %Effect{
           verb: :distribute,
           object: %Object{determiner: :target, count: {min, max}} = object,
           counters: [{kind, n}]
         },
         text,
         ctx
       )
       when is_integer(n) do
    object = %{object | count: {min, if(max == :any, do: n, else: min(max, n))}}

    case targeted(object, ctx) do
      {:ok, what, ctx} ->
        indices =
          case what do
            {:each, indices} -> indices
            i -> [i]
          end

        Enum.reduce(indices, %{ctx | those: {:targets, indices}}, fn i, ctx ->
          emit(ctx, {:put_counters, kind, {:amount, {:divided, n, i}}, i})
        end)

      :error ->
        throw({:unsupported, text})
    end
  end

  # "Distribute four +1/+1 counters among any number of creatures target player controls": not
  # targeted, so divided as it resolves.
  defp verb_effect(
         %Effect{
           verb: :distribute,
           object: %Object{determiner: :count, count: {0, :any}} = object,
           counters: [{kind, n}]
         },
         text,
         ctx
       )
       when is_integer(n) do
    case acted_on(object, ctx, text) do
      {:count, _, requirement, ctx} -> emit(ctx, {:distribute, kind, n, requirement})
      _ -> nil
    end
  end

  # 613.4b: "it also has base power and toughness 2/2 until your next turn", "creatures you
  # control have base power and toughness X/X until end of turn"; 611.2a: for good, of what an
  # effect before it changed for good.
  defp verb_effect(
         %Effect{verb: :set_base, pt: {p, t}, duration: nil, subject: {:ref, :it}},
         _,
         ctx
       )
       when is_integer(ctx.it),
       do: emit(ctx, {:become, %{base: {p, t}, until: :indefinite}, ctx.it})

  defp verb_effect(
         %Effect{verb: :set_base, pt: {p, t}, duration: duration} = effect,
         text,
         ctx
       )
       when duration in [:end_of_turn, :your_next_turn] do
    changes = %{base: {base_amount(p), base_amount(t)}}

    changes =
      if duration == :your_next_turn, do: Map.put(changes, :until, :your_next_turn), else: changes

    case acted_on(effect.subject, ctx, text) do
      {:ok, what, ctx} -> emit(ctx, {:become, changes, what})
      {:all, requirement, ctx} -> each(ctx, requirement, [{:become, changes, :each}])
      _ -> nil
    end
  end

  # "You and permanents you control gain hexproof until end of turn": the effect on each.
  defp verb_effect(%Effect{subject: {:and, first, second}} = effect, text, ctx) do
    Enum.reduce_while([first, second], ctx, fn subject, ctx ->
      case verb_effect(%{effect | subject: subject}, text, ctx) do
        nil -> {:halt, nil}
        ctx -> {:cont, ctx}
      end
    end)
  end

  # "It gains lifelink until end of turn", of what the effect before chose as it resolved.
  defp verb_effect(
         %Effect{verb: :gain, subject: {:ref, :it}, keywords: keywords, duration: :end_of_turn},
         _text,
         %{it: :chosen} = ctx
       )
       when keywords != [] do
    case List.last(ctx.effects) do
      {:each_chosen, count, requirement, actions} ->
        last = {:each_chosen, count, requirement, actions ++ [{:grant, keywords, :each}]}
        %{ctx | effects: List.replace_at(ctx.effects, -1, last)}

      _ ->
        nil
    end
  end

  # 702.16k: "you gain protection from everything until your next turn".
  defp verb_effect(
         %Effect{verb: :gain, subject: {:ref, :you}, keywords: [{:protection, :everything}]} = e,
         _text,
         ctx
       )
       when e.duration in [:end_of_turn, :your_next_turn],
       do: emit(ctx, {:player_protection, :everything, e.duration, :you})

  # 702.11b: a player has hexproof for the rest of the turn.
  defp verb_effect(
         %Effect{
           verb: :gain,
           subject: {:ref, :you},
           keywords: [:hexproof],
           duration: :end_of_turn
         },
         _text,
         ctx
       ),
       do: emit(ctx, {:grant, [:hexproof], :you})

  # 611.2c: "creatures you control get +1/+1 until end of turn", "each other creature gets
  # -1/-1 until end of turn": only the creatures on the battlefield as it resolves.
  # "It gains haste until your next turn": the same, lasting until then
  # (`{:until_your_next_turn, effect}`).
  defp verb_effect(%Effect{verb: verb, duration: duration} = effect, text, ctx)
       when verb in [:get, :gain] and duration in [:end_of_turn, :your_next_turn] do
    {power, toughness} = effect.pt || {0, 0}
    keywords = effect.keywords

    with p when p != nil <- effect_amount(power),
         t when t != nil <- effect_amount(toughness) do
      actions =
        if(verb == :get, do: [{:pump, p, t, :each}], else: []) ++
          if(keywords == [], do: [], else: [{:grant, keywords, :each}]) ++
          granted_trigger(effect.quote, ctx, text)

      actions =
        if duration == :your_next_turn,
          do: for(a <- actions, do: {:until_your_next_turn, a}),
          else: actions

      case acted_on(effect.subject, ctx, text) do
        {:ok, what, ctx} ->
          Enum.reduce(actions, ctx, &emit(&2, acting_on(&1, what)))

        {:all, requirement, ctx} ->
          each(ctx, requirement, actions)

        _ ->
          nil
      end
    end
  end

  # "~ deals 2 damage to each creature and each player": to all of them at once (120.3).
  # "~ deals damage equal to <quantity>": counted as it resolves, "its power" being ~'s.
  defp verb_effect(%Effect{verb: :damage, subject: subject, damage: damage}, text, ctx)
       when subject == nil or elem(subject, 0) == :ref do
    self? = subject == {:ref, :self} or (subject == {:ref, :it} and ctx.it == nil)

    damage =
      for {amount, to} <- damage do
        # "Whenever a player casts a spell, ~ deals 3 damage to that player."
        to =
          if to == {:ref, :that_player} and ctx.player == :event_player,
            do: {:ref, :event_player},
            else: to

        case amount do
          {:quantity, {:counters_on, :it, kind}} -> {{:quantity, {:source_counters, kind}}, to}
          _ -> {amount, to}
        end
      end

    # "Damage equal to ... to target player and that much damage to up to one target creature".
    damage =
      case damage do
        [{n, first}, {:that_much, second}] when n != :that_much -> [{n, first}, {n, second}]
        _ -> damage
      end

    cond do
      self? or subject == nil or ctx.it == :source_card ->
        damage_effect(damage, text, ctx)

      Enum.any?(damage, &match?({{:quantity, _}, _}, &1)) ->
        nil

      # Another object than the ability's source deals it (`{:dealt_by, what}` before it).
      true ->
        with {:ok, what, ctx} <- acted_on(subject, ctx, text),
             true <- what in [:granter, :subject, :attached] or is_integer(what),
             before = ctx.effects,
             %{effects: effects} = ctx <- damage_effect(damage, text, ctx),
             {^before, [dealt]} <- Enum.split(effects, length(before)) do
          %{ctx | effects: before ++ [{:dealt_by, what}, dealt]}
        else
          _ -> nil
        end
    end
  end

  # 122.8: "remove a -1/-1 counter from ~" (as many as there are, up to that many).
  defp verb_effect(%Effect{verb: :remove_counters, counters: [{kind, n}]} = effect, text, ctx) do
    case acted_on(effect.object, ctx, text) do
      {:ok, what, ctx} -> emit(ctx, {:remove_counters, kind, effect_amount(n), what})
      _ -> nil
    end
  end

  # 701.50a: "connives", "connives N" (`{:connive, n, target}`).
  defp verb_effect(%Effect{verb: :connive, subject: subject, amount: n}, text, ctx) do
    case acted_on(subject, ctx, text) do
      {:ok, what, ctx} -> emit(ctx, {:connive, effect_amount(n || 1), what})
      _ -> nil
    end
  end

  # 701.44a explore, "doesn't untap during its controller's next untap step", and "becomes
  # prepared".
  defp verb_effect(%Effect{verb: verb, subject: subject}, text, ctx)
       when verb in [:explore, :skip_untap, :prepare] do
    case acted_on(subject, ctx, text) do
      {:ok, what, ctx} -> emit(ctx, {verb, what})
      # "Each creature you control becomes prepared."
      {:all, requirement, ctx} when verb == :prepare -> each(ctx, requirement, [{verb, :each}])
      _ -> nil
    end
  end

  # 701.24: "shuffle your library".
  defp verb_effect(%Effect{verb: :shuffle_library}, _text, ctx),
    do: emit(ctx, {:shuffle_library, :you})

  # 701.24: each object into its owner's library, which is then shuffled.
  defp verb_effect(%Effect{verb: :shuffle_into_library, object: objects}, text, ctx) do
    Enum.reduce_while(objects, ctx, fn object, ctx ->
      case acted_on(object, ctx, text) do
        {:ok, what, ctx} ->
          {:cont, ctx |> emit({:shuffle_into_library, what}) |> shuffled_anyway(what)}

        _ ->
          {:halt, nil}
      end
    end)
  end

  # 701.12: exchange control of two objects (spells or permanents).
  defp verb_effect(%Effect{verb: :exchange_control, subject: subject, object: object}, text, ctx) do
    with {:ok, a, ctx} <- acted_on(subject, ctx, text),
         {:ok, b, ctx} <- acted_on(object, ctx, text) do
      emit(ctx, {:exchange_control, a, b})
    else
      _ -> nil
    end
  end

  # 701.14a: fight.
  defp verb_effect(%Effect{verb: :fight, subject: subject, object: object}, text, ctx) do
    with {:ok, a, ctx} <- acted_on(subject, ctx, text),
         {:ok, b, ctx} <- acted_on(object, ctx, text) do
      emit(ctx, {:fight, a, b})
    else
      _ -> nil
    end
  end

  # A player draws, discards, mills, gains or loses life (each player in turn order,
  # starting with the active player, 101.4).
  # ("Life equal to its power" is of the creature that's leaving, read where the effect that
  # makes it leave is.)
  defp verb_effect(
         %Effect{subject: {:ref, :its_controller}, amount: {:quantity, _}},
         _text,
         _ctx
       ),
       do: nil

  defp verb_effect(%Effect{verb: verb, subject: subject, amount: n}, text, ctx)
       when verb in [:draw, :discard, :mill, :gain_life, :lose_life, :get_energy] or
              verb in [:discard_hand, :discard_random, :reveal_hand, :lose_game, :get_poison] do
    amount =
      case n do
        # "That much" life, "that many" cards: the amount of the event that triggered it.
        n when n in [:that_much, :that_many] and ctx.event_amount and not ctx.chose ->
          {:amount, :event}

        # As many counters as were moved.
        :that_much when ctx.chose ->
          {:amount, :x}

        # "Discard up to two cards": how many is chosen as it resolves.
        {min, max} when verb == :discard ->
          {min, max}

        # As many as were chosen before ("discard up to two cards, then draw that many
        # cards", "sacrifice any number of ..., then draw that many").
        n when n == :that_many or (is_tuple(n) and elem(n, 0) == :that_many) ->
          chosen_amount(n, ctx)

        {:quantity, {:toughness, :it}} ->
          of = if ctx.it == :subject_card, do: :subject, else: ctx.it || :source
          {:amount, {:toughness, of}}

        # "Whenever a Mutant you control dies, you draw cards equal to its power": of the
        # object that triggered the ability, as it last existed (608.2h).
        {:quantity, :source_power} when ctx.it in [:subject, :subject_card] ->
          {:amount, {:power, :subject}}

        {:quantity, q}
        when ctx.it == :revealed and q in [:source_mana_value, {:mana_value, :that_card}] ->
          {:amount, :revealed_mana_value}

        # "That much life", after an effect that said how much.
        :that_much when is_map_key(ctx, :much) ->
          ctx.much

        # "Exile a permanent card from your graveyard. You gain life equal to its mana value."
        {:quantity, :source_mana_value} when ctx.it == :exiled ->
          {:amount, :exiled_mana_value}

        # "Destroy target creature. You gain life equal to its mana value", "... its power": the
        # target's, as it last existed (608.2h).
        {:quantity, :source_mana_value} when is_integer(ctx.it) ->
          {:amount, {:mana_value, ctx.it}}

        {:quantity, :source_power} when is_integer(ctx.it) ->
          {:amount, {:power, ctx.it}}

        n ->
          effect_amount(n)
      end

    # "Draw a card for each creature you control with a +1/+1 counter on it. Those creatures
    # gain indestructible": the ones counted.
    ctx =
      case n do
        {:quantity, {:count, requirement}} -> %{ctx | those: requirement}
        _ -> ctx
      end

    case who(subject, ctx, text) do
      # Each player chooses what to discard, then they all discard at once (101.4).
      {:ok, :each_player, ctx} when verb == :discard and is_integer(amount) ->
        emit(ctx, {:each_card, :each_player, :hand, [:any], {amount, amount}, :discard})

      {:ok, :each_player, _ctx} when verb in [:discard, :reveal_hand, :lose_game] ->
        nil

      {:ok, who, ctx} when verb in [:discard_hand, :reveal_hand, :lose_game] ->
        emit(ctx, {verb, who})

      # The spell's X becomes how many were discarded ("then draw that many").
      {:ok, who, ctx}
      when verb == :discard and is_tuple(amount) and tuple_size(amount) == 2 and
             is_integer(elem(amount, 0)) ->
        emit(%{ctx | chose: true}, {verb, amount, who})

      {:ok, who, ctx} when amount != nil ->
        ctx = if verb in [:gain_life, :lose_life], do: Map.put(ctx, :much, amount), else: ctx
        emit(ctx, {verb, amount, who})

      _ ->
        nil
    end
  end

  defp verb_effect(_effect, _text, _ctx), do: nil

  defp damage_effect(damage, text, ctx) do
    with [{n, first}, {n, second}] when n != :that_much <- damage,
         {:all, a, ctx} <- acted_on(first, ctx, text),
         {:all, b, ctx} <- acted_on(second, ctx, text) do
      each(ctx, {:any_of, [a, b]}, [{:damage, effect_amount(n), :each}])
    else
      _ -> damage_each_of(damage, text, ctx)
    end
  end

  # The player an effect acts on, as `who` in an effect: :you, :each_opponent or the index
  # of a target (also the sentence's subject from here on). With no subject, the
  # sentence's subject so far.
  defp who(nil, ctx, _text), do: {:ok, ctx.subject, ctx}
  defp who({:ref, :you}, ctx, _text), do: {:ok, :you, %{ctx | subject: :you}}
  defp who({:ref, :that_player}, %{player: nil}, _text), do: :error

  defp who({:ref, :that_player}, ctx, _text),
    do: {:ok, ctx.player, %{ctx | subject: ctx.player}}

  # The controller of the target an effect before acted on, as it last existed (400.7).
  defp who({:ref, :its_controller}, %{it: i} = ctx, _text) when is_integer(i),
    do: {:ok, {:controller_of, i}, %{ctx | subject: {:controller_of, i}}}

  # The player the triggering event was by ("that source's controller").
  defp who({:ref, :event_player}, ctx, _text),
    do: {:ok, :event_player, %{ctx | subject: :event_player}}

  defp who({:ref, :same_name}, ctx, _text),
    do: {:ok, :each_controlling_same_name, %{ctx | subject: :each_controlling_same_name}}

  # With two players, "each other player" is each opponent.
  defp who(%Object{determiner: :each, other: true, nouns: [[{:noun, :player}]]}, ctx, _text),
    do: {:ok, :each_opponent, %{ctx | subject: :each_opponent}}

  defp who(%Object{} = object, ctx, text) do
    case acted_on(object, ctx, text) do
      {:all, :opponent, ctx} ->
        {:ok, :each_opponent, %{ctx | subject: :each_opponent}}

      {:all, :player, ctx} ->
        {:ok, :each_player, %{ctx | subject: :each_player}}

      {:ok, i, new} when is_integer(i) ->
        if Enum.at(new.targets, i) in [:player, :opponent, {:up_to, :player}, {:up_to, :opponent}],
          do: {:ok, i, %{new | subject: i, player: i}},
          else: :error

      _ ->
        :error
    end
  end

  defp who(_subject, _ctx, _text), do: :error

  # "~ deals 1 damage to any target and 1 damage to you", "3 damage to each of up to two
  # target creatures": one instruction, so all of it at once (120.3, `{:at_once, n}`).
  defp damage_each_of(damage, text, ctx) do
    dealt =
      Enum.reduce_while(damage, ctx, fn {amount, recipient}, ctx ->
        case dealt_damage(amount, recipient, text, ctx) do
          nil -> {:halt, nil}
          ctx -> {:cont, ctx}
        end
      end)

    with %{effects: effects} <- dealt,
         {before, [_, _ | _] = instruction} <- Enum.split(effects, length(ctx.effects)),
         true <- Enum.all?(instruction, &at_once?/1) do
      %{dealt | effects: before ++ [{:at_once, length(instruction)} | instruction]}
    else
      _ -> dealt
    end
  end

  defp at_once?({:damage, _, to}),
    do: is_integer(to) or to in [:you, :each_opponent, :event_player]

  defp at_once?({:each, _, [{:damage, _, :each}]}), do: true
  defp at_once?(_), do: false

  defp dealt_damage(amount, recipient, text, ctx) do
    to =
      case recipient do
        {:ref, :you} ->
          {:ok, :you, ctx}

        # 506.3: the player or planeswalker a creature attacks (`Doppelgang.Resolution`).
        {:ref, {:attacked, _} = attacked} ->
          {:ok, attacked, ctx}

        # The player the triggering event was by.
        {:ref, :event_player} ->
          {:ok, :event_player, ctx}

        # "That permanent's controller": of the target just acted on, as it last existed.
        {:ref, :its_controller} when is_integer(ctx.it) ->
          {:ok, {:controller_of, ctx.it}, ctx}

        # The opponent the triggering event was about.
        {:ref, :that_player} when ctx.player == :each_opponent ->
          {:ok, :each_opponent, ctx}

        # The target player named before ("target opponent may ... that player").
        {:ref, :that_player} when is_integer(ctx.player) ->
          {:ok, ctx.player, ctx}

        _ ->
          case acted_on(recipient, ctx, text) do
            {:all, :opponent, ctx} -> {:ok, :each_opponent, ctx}
            other -> other
          end
      end

    case {amount, to} do
      {:that_much, {:ok, to, %{paid: true} = ctx}} ->
        emit(%{ctx | paid: false}, {:pay_any_energy, {:damage, :paid, to}})

      {:that_much, {:ok, to, %{event_amount: true} = ctx}} ->
        emit(ctx, {:damage, {:amount, :event}, to})

      # "That card's mana value": of the card the event was about.
      {{:quantity, {:mana_value, :that_card}}, {:ok, to, %{event_amount: true} = ctx}} ->
        emit(ctx, {:damage, {:amount, :event}, to})

      # "Return target creature card from your graveyard to your hand. ~ deals damage equal
      # to that card's mana value": the card the effect before returned.
      {{:quantity, {:mana_value, :that_card}}, {:ok, to, ctx}} when ctx.effects != [] ->
        case List.last(ctx.effects) do
          {:return_to_hand, i} when is_integer(i) ->
            emit(ctx, {:damage, {:amount, :returned_mana_value}, to})

          _ ->
            throw({:unsupported, text})
        end

      {:that_much, _} ->
        throw({:unsupported, text})

      {n, {:ok, to, ctx}} when n == :x or is_integer(n) or is_tuple(n) ->
        if amount = effect_amount(n), do: emit(ctx, {:damage, amount, to})

      {n, {:all, requirement, ctx}} ->
        each(ctx, requirement, [{:damage, effect_amount(n), :each}])

      _ ->
        nil
    end
  end

  defp attached_to_what(object, ctx, text) do
    case acted_on(object, ctx, text) do
      {:chosen, requirement} -> {:ok, {:chosen, requirement}, ctx}
      other -> other
    end
  end

  # What is attached is read before what it attaches to: a target there becomes "it".
  defp attached_subject(attached, ctx, text) do
    case acted_on(attached, ctx, text) do
      {:ok, :source, ctx} -> {:ok, :source, ctx}
      {:ok, :subject, ctx} -> {:ok, :subject, ctx}
      {:ok, i, ctx} when is_integer(i) -> {:ok, i, ctx}
      {:chosen, requirement} -> {:ok, {:chosen, requirement}, ctx}
      _ -> :error
    end
  end

  # What an effect acts on: `{:ok, index | :source | :attached, ctx}` for a target or an
  # object already mentioned, `{:all, requirement, ctx}` for every object of a kind
  # ("each", "all", or none: "creatures you control"; "those creatures", the ones the
  # effect before acted on), `{:chosen, requirement}` for one chosen as it resolves ("a
  # creature you control"), `{:count, {min, max}, requirement, ctx}` for as many as the
  # player chooses as it resolves ("up to five lands", "X untapped Myr you control", "any
  # number of other creatures"), or :error.
  defp acting_on({:until_your_next_turn, action}, what),
    do: {:until_your_next_turn, acting_on(action, what)}

  defp acting_on(action, what), do: put_elem(action, tuple_size(action) - 1, what)

  # "Put a +1/+1 counter on ~. It can't be blocked this turn": "it" is ~ from there on, not
  # the object the ability triggered for.
  defp acted_on({:ref, :self}, %{it: :subject} = ctx, _text),
    do: {:ok, :source, %{ctx | it: nil}}

  defp acted_on({:ref, :self}, ctx, _text), do: {:ok, :source, ctx}
  defp acted_on({:ref, :granter}, ctx, _text), do: {:ok, :granter, ctx}
  defp acted_on({:ref, :chosen_permanent}, ctx, _text), do: {:ok, :chosen_permanent, ctx}
  defp acted_on({:ref, :it}, ctx, _text), do: {:ok, ctx.it || :source, ctx}
  # "It" after that is what the Aura or Equipment is on ("tap enchanted permanent. If it's an
  # Equipment, unattach it").
  defp acted_on({:ref, :attached}, ctx, _text),
    do: {:ok, :attached, %{ctx | it: ctx.it || :attached}}

  defp acted_on({:ref, :those}, %{those: nil}, _text), do: :error

  # (Cards put onto the battlefield are the permanents they became: "Return up to two target
  # creature cards ... to the battlefield. Put a +1/+1 counter on each of them.")
  defp acted_on({:ref, :those}, %{those: {:targets, indices}} = ctx, _text) do
    entered =
      for effect <- ctx.effects,
          elem(effect, 0) == :return_to_battlefield,
          do: elem(effect, 1)

    if indices != [] and indices -- entered == [],
      do: {:all, {:permanent, [{:ids, :entered}]}, ctx},
      else: {:ok, {:each, indices}, ctx}
  end

  defp acted_on({:ref, :those}, %{those: {:targets_from, i}} = ctx, _text),
    do: {:ok, {:each_from, i}, ctx}

  # The objects the trigger's event happened to (`Doppelgang.Triggers`).
  defp acted_on({:ref, :those}, %{those: :subjects} = ctx, _text), do: {:ok, :subjects, ctx}
  defp acted_on({:ref, :those}, ctx, _text), do: {:all, ctx.those, ctx}

  # The target and every other object with its name, as the one set of the verb.
  defp acted_on({:namesakes, target, %Object{qualifiers: qualifiers} = others}, ctx, text) do
    with {:ok, i, ctx} when is_integer(i) <- acted_on(target, ctx, text) do
      qualifiers =
        for q <- qualifiers, do: if(q == {:same_name, :it}, do: {:named, {:target, i}}, else: q)

      acted_on(%{others | qualifiers: qualifiers}, ctx, text)
    else
      _ -> :error
    end
  end

  defp acted_on(%Object{determiner: :a} = object, _ctx, _text) do
    case Object.requirement(object) do
      {:ok, requirement} -> {:chosen, requirement}
      :error -> :error
    end
  end

  defp acted_on(%Object{determiner: :count, count: count} = object, ctx, _text) do
    with {:ok, object, ctx} <- controller_targets(object, ctx),
         {:ok, requirement} <- Object.requirement(object) do
      {:count, count, requirement, ctx}
    end
  end

  defp acted_on(%Object{determiner: determiner} = object, ctx, _text)
       when determiner in [:each, :all, :the_top, nil] do
    # "With the same name as that spell", with no target before it: the spell the ability
    # triggered for.
    qualifiers =
      for q <- object.qualifiers,
          do: if(q == {:same_name, :it} and ctx.targets == [], do: {:named, :subject}, else: q)

    object = %{object | qualifiers: qualifiers}

    with {:ok, object, ctx} <- controller_targets(object, ctx),
         {:ok, requirement} <- Object.requirement(object) do
      if requirement == :creature_card_in_your_graveyard,
        do: {:all, {:card_in_your_graveyard, [:creature]}, ctx},
        else: {:all, requirement, ctx}
    end
  end

  defp acted_on(%Object{} = object, ctx, text) do
    case targeted(object, ctx) do
      {:ok, i, ctx} -> {:ok, i, ctx}
      :error -> throw({:unsupported, text})
    end
  end

  defp acted_on(_, _ctx, _text), do: :error

  # "Creatures target player controls" (a target), "creatures that player controls" (the
  # player last mentioned, if a target).
  defp controller_targets(%Object{qualifiers: qualifiers} = object, ctx) do
    Enum.reduce_while(qualifiers, {:ok, %{object | qualifiers: []}, ctx}, fn
      {who, whose}, {:ok, object, ctx}
      when who in [:controller, :owner] and whose in [:target_player, :target_opponent] ->
        player = %Object{
          determiner: :target,
          count: {1, 1},
          nouns: [[{:noun, if(whose == :target_player, do: :player, else: :opponent)}]]
        }

        {:ok, i, ctx} = targeted(player, ctx)
        {:cont, {:ok, %{object | qualifiers: object.qualifiers ++ [{who, {:target, i}}]}, ctx}}

      {:controller, :that_player}, {:ok, object, %{player: i} = ctx} when is_integer(i) ->
        {:cont,
         {:ok, %{object | qualifiers: object.qualifiers ++ [{:controller, {:target, i}}]}, ctx}}

      {:controller, :that_player}, _ ->
        {:halt, :error}

      qualifier, {:ok, object, ctx} ->
        {:cont, {:ok, %{object | qualifiers: object.qualifiers ++ [qualifier]}, ctx}}
    end)
  end

  # How many permanents of what kind a player sacrifices: "a creature", "two nontoken
  # creatures", "a permanent".
  defp sacrificed(%Object{other: false, qualifiers: []} = object) do
    n =
      case {object.determiner, object.count} do
        {:a, _} -> 1
        {:count, {n, n}} -> n
        _ -> nil
      end

    kind =
      case {object.adjectives, object.nouns} do
        {[], [[{:type, :creature}]]} ->
          :creature

        {[], [[{:noun, :permanent}]]} ->
          :permanent

        {[:nontoken], [[{:type, :creature}]]} ->
          :nontoken_creature

        {[:nontoken], [[{:noun, :permanent}]]} ->
          :nontoken_permanent

        # "a creature or land": any other kind of permanent.
        _ ->
          with {:ok, {kind, _} = r} when kind in [:permanent, :creature] <-
                 Object.requirement(object),
               do: r,
               else: (_ -> nil)
      end

    if n && kind, do: {:ok, n, kind}, else: :error
  end

  defp sacrificed(
         %Object{other: false, qualifiers: [:greatest_power], adjectives: [], nouns: nouns} =
           object
       )
       when nouns == [[{:type, :creature}]] do
    with {:ok, n, :creature} <- sacrificed(%{object | qualifiers: []}),
         do: {:ok, n, {:greatest_power, :creature}}
  end

  # "Other than enchanted creature": what the source is attached to (`Doppelgang.Resolution`).
  defp sacrificed(%Object{other: false, qualifiers: [:not_host], adjectives: []} = object) do
    with {:ok, n, :creature} <- sacrificed(%{object | qualifiers: []}),
         do: {:ok, n, {:creature, [:not_host]}}
  end

  defp sacrificed(_object), do: :error

  defp controlled(kind) when is_atom(kind), do: {kind, [{:controller, :you}]}
  defp controlled({:any_of, requirements}), do: {:any_of, Enum.map(requirements, &controlled/1)}

  defp controlled({kind, filters}) do
    if Enum.any?(filters, &match?({:controller, _}, &1)),
      do: {kind, filters},
      else: {kind, filters ++ [{:controller, :you}]}
  end

  # `actions`, on one object (their target `:each`), on every object that fits the
  # requirement (see `Doppelgang.Card`).
  # "Put all Elf cards from among them into your hand": of the cards just milled or looked at.
  defp each(ctx, {:from_among, kinds}, [{:return_to_hand, :each}]),
    do: emit(ctx, {:put_from_among, kinds, :all, :hand})

  defp each(_ctx, {:from_among, _}, _actions),
    do: throw({:unsupported, "each card from among them"})

  defp each(ctx, requirement, actions),
    do: emit(%{ctx | those: requirement}, {:each, other_token(ctx, requirement), actions})

  # "Create a token that's a copy of it ... exile all other Nightmare tokens you control":
  # other than the token just created.
  defp other_token(%{it: :token}, {kind, filters}) do
    if :token in filters and :another in filters,
      do: {kind, Enum.map(filters, &if(&1 == :another, do: :other_than_token, else: &1))},
      else: {kind, filters}
  end

  defp other_token(_ctx, requirement), do: requirement

  defp other_than(ctx, {:ok, i, _}) when is_integer(i), do: Map.put(ctx, :other_than, i)
  defp other_than(ctx, _), do: ctx

  # What becomes a copy: "~", "it", or an object phrase.
  defp subject(text) do
    case Lexer.lex(text) do
      [:self] -> {:ref, :self}
      [{:word, "it"}] -> {:ref, :it}
      tokens -> with({:ok, object} <- Object.read(tokens), do: object, else: (_ -> nil))
    end
  end

  # How long a copy effect lasts: "until the next end step" (its beginning), or "until end
  # of turn".
  defp copy_until(tokens, text) do
    case tokens do
      [{:word, "until"}, {:word, "the"}, {:word, "next"}, {:word, "end"}, {:word, "step"}] ->
        :end_step

      [{:word, "until"}, {:word, "end"}, {:word, "of"}, {:word, "turn"}] ->
        :end_of_turn

      _ ->
        throw({:unsupported, text})
    end
  end

  # 107.3: X, the value chosen as it was cast, unless "where X is ..." says otherwise.
  # 614.1c: what a spell's permanent enters with: a number, or a count made as it enters
  # ("for each Dog and/or Wolf you control", `State.spell_effects_to_permanent/3`).
  defp entering_amount({:quantity, {:count, _} = q}), do: {:entering, q}
  defp entering_amount(n), do: effect_amount(n)

  defp effect_amount(n) when is_integer(n) or n == :all, do: n
  defp effect_amount(:x), do: {:amount, :x}

  # "-X/-X": the amount negated as it resolves.
  defp effect_amount({:minus, n}) do
    if amount = effect_amount(n), do: {:minus, amount}
  end

  defp effect_amount({:quantity, :that_mana_value}), do: nil

  defp effect_amount({:quantity, q}) do
    if resolves?(q), do: {:amount, q}
  end

  defp effect_amount(_), do: nil

  # A targeted object's target: `{:ok, index, ctx}`, or :error for an object that isn't
  # targeted or a requirement the engine can't check. However many may be chosen ("target
  # creature", "two target creatures", "up to one other target creature", "one or two
  # target creatures"), there's a target for each (601.2c): the first `min` must be
  # chosen, the rest may be left unchosen (`{:up_to, requirement}`, 115.1d). Several are
  # acted on as `{:each, [index]}` (see `emit/2`).
  defp targeted(%Object{determiner: determiner, count: {min, max}} = object, ctx)
       when determiner in [:target, :any_target] and is_integer(max) and max > 0 do
    # 115.3: "another target artifact" after a target is another than that one, not than the
    # source, for a source that's no such permanent ("target artifact ... becomes a copy of
    # another target artifact").
    different = if object.other and ctx[:other_than], do: ctx.other_than
    object = if different, do: %{object | other: false}, else: object

    with {:ok, requirement} <- Object.requirement(object) do
      i = length(ctx.targets)

      requirement =
        if different, do: {:related, :different, different, requirement}, else: requirement

      # 601.2c: "controlled by different players": the second target is controlled by
      # someone the first isn't. "Attached to that creature": the target before.
      {requirement, relation} = target_relation(requirement, ctx)

      slots =
        case relation do
          # 601.2c: "one or two target permanents": the second, if any, is another.
          nil when {min, max} == {1, 2} and determiner == :target ->
            [requirement, {:up_to, {:related, :different, i, requirement}}]

          nil ->
            List.duplicate(requirement, min) ++ List.duplicate({:up_to, requirement}, max - min)

          :other_controller when {min, max} == {2, 2} ->
            [requirement, {:related, :other_controller, i, requirement}]

          {:attached, to} ->
            related = {:related, :attached, to, requirement}
            List.duplicate(related, min) ++ List.duplicate({:up_to, related}, max - min)

          # Each after the first is in the graveyard the first is in.
          :same_graveyard when max == 2 ->
            first = if min == 0, do: {:up_to, requirement}, else: requirement
            second = {:related, :same_graveyard, i, requirement}
            [first, if(min == 2, do: second, else: {:up_to, second})]

          _ ->
            throw({:unsupported, "target relation"})
        end

      indices = Enum.to_list(i..(i + max - 1))
      # What "it" and "that creature" mean after is the object the phrase was about.
      it =
        case relation do
          {:attached, to} -> to
          _ -> List.last(indices)
        end

      ctx = %{ctx | targets: ctx.targets ++ slots, it: it}

      # "Target player or planeswalker. That player or that planeswalker's controller ...".
      ctx =
        if slots == [requirement] and
             (requirement in [:player, :opponent] or
                match?({:any_of, [who, _]} when who in [:player, :opponent], requirement)),
           do: %{ctx | player: i},
           else: ctx

      {:ok, if(max == 1, do: i, else: {:each, indices}), ctx}
    end
  end

  # "Any number of target creatures you control": one slot, chosen as many times as the
  # caster likes (601.2c), each acted on.
  defp targeted(%Object{determiner: :target, count: {0, :any}} = object, ctx) do
    with {:ok, requirement} <- Object.requirement(object) do
      i = length(ctx.targets)

      {:ok, {:each_from, i},
       %{ctx | targets: ctx.targets ++ [{:any_number_of, requirement}], it: nil}}
    end
  end

  # "Up to X target creatures you control": as many targets as the spell's X, each acted on.
  defp targeted(%Object{determiner: determiner, count: {0, :x}} = object, ctx)
       when determiner in [:target, :any_target] do
    with {:ok, requirement} <- Object.requirement(object) do
      i = length(ctx.targets)
      ctx = %{ctx | targets: ctx.targets ++ [{:x_times, {:up_to, requirement}}], it: nil}
      {:ok, {:each_from, i}, ctx}
    end
  end

  # "Up to that many other target creatures": as many targets as were chosen or paid for
  # before (`{:x_times, {:up_to, requirement}}`, X targets once it's known), each acted on.
  defp targeted(
         %Object{determiner: :target, count: {0, :that_many}} = object,
         %{chose: true} = ctx
       ) do
    with {:ok, requirement} <- Object.requirement(object) do
      i = length(ctx.targets)
      ctx = %{ctx | targets: ctx.targets ++ [{:x_times, {:up_to, requirement}}], it: nil}
      {:ok, {:each_from, i}, %{ctx | those: {:targets_from, i}}}
    end
  end

  # "X target nonland permanents": X targets once it's known, each acted on.
  defp targeted(%Object{determiner: :target, count: {:x, :x}} = object, ctx) do
    with {:ok, requirement} <- Object.requirement(object) do
      i = length(ctx.targets)
      ctx = %{ctx | targets: ctx.targets ++ [{:x_times, requirement}], it: nil}
      {:ok, {:each_from, i}, ctx}
    end
  end

  defp targeted(_object, _ctx), do: :error

  defp target_relation({kind, filters} = requirement, ctx) when is_list(filters) do
    cond do
      :different_controllers in filters ->
        {{kind, List.delete(filters, :different_controllers)}, :other_controller}

      :attached_to_it in filters and is_integer(ctx.it) ->
        {{kind, List.delete(filters, :attached_to_it)}, {:attached, ctx.it}}

      :attached_to_it in filters ->
        throw({:unsupported, "attached to that creature"})

      true ->
        {requirement, nil}
    end
  end

  # "Up to two target cards from a single graveyard".
  defp target_relation({:card_in_a_graveyard, types, filters} = requirement, _ctx) do
    if :single_graveyard in filters do
      {{:card_in_a_graveyard, types, List.delete(filters, :single_graveyard)}, :same_graveyard}
    else
      {requirement, nil}
    end
  end

  defp target_relation(requirement, _ctx), do: {requirement, nil}

  # An object phrase as a requirement, read by `Doppelgang.Oracle.Object`: "[another]
  # target [adjectives] [nouns] [qualifiers]", or with one of `determiners` ("each other
  # creature you control" is `[:each]`, "another creature" `[:a]`).
  defp requirement(phrase, determiners \\ [:target, :any_target]) do
    case Object.read(phrase) do
      {:ok, %{determiner: determiner} = object} ->
        if determiner in determiners and object.count in [nil, {1, 1}],
          do: object_requirement(object, phrase),
          else: throw({:unsupported, phrase})

      :error ->
        throw({:unsupported, phrase})
    end
  end

  defp object_requirement(object, phrase) do
    case Object.requirement(object) do
      {:ok, requirement} -> requirement
      :error -> throw({:unsupported, phrase})
    end
  end

  # What a card is asked to be ("a legendary nonland card"), as `Doppelgang.Target.card_holds?/2`
  # checks it: read as a card somewhere is.
  defp card_filters(kind) do
    with {:ok, object} <- Object.read(kind <> " from your graveyard"),
         {:ok, requirement} <- Object.requirement(object) do
      case requirement do
        {:card_in_your_graveyard, :any} -> []
        {:card_in_your_graveyard, :any, filters} -> filters
        {:card_in_your_graveyard, types} -> [{:types, types}]
        {:card_in_your_graveyard, types, filters} -> [{:types, types} | filters]
      end
    else
      _ -> throw({:unsupported, kind})
    end
  end
end
