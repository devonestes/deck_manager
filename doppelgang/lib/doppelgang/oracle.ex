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

  @numbers %{
    "a" => 1,
    "an" => 1,
    "one" => 1,
    "two" => 2,
    "three" => 3,
    "four" => 4,
    "five" => 5,
    "six" => 6,
    "seven" => 7,
    "eight" => 8,
    "nine" => 9,
    "ten" => 10
  }
  @number_word "(?:a|an|one|two|three|four|five|six|seven|eight|nine|ten|\\d+|X)"
  @number "(#{@number_word})"

  @keywords [
    "first strike",
    "double strike",
    "flying",
    "deathtouch",
    "trample",
    "vigilance",
    "reach",
    "menace",
    "lifelink",
    "haste",
    "defender",
    "indestructible",
    "hexproof",
    "flash",
    "delve",
    "shadow",
    "shroud",
    "decayed",
    "convoke",
    "fear"
  ]
  @keyword "(?:" <> Enum.join(@keywords, "|") <> ")"
  @keyword_atoms Map.new(@keywords, &{&1, :"#{String.replace(&1, " ", "_")}"})

  # Every word the parser turns into an atom comes from one of these lists, so a card
  # with a type, supertype, subtype, keyword or colour the engine doesn't know is an
  # error rather than a card the engine half understands. Subtypes don't change the
  # rules (except basic land types, 305.6); add a new card's here.
  @colours %{"white" => :W, "blue" => :U, "black" => :B, "red" => :R, "green" => :G}
  @mana %{"W" => :W, "U" => :U, "B" => :B, "R" => :R, "G" => :G, "C" => :C}
  @supertypes Map.new(~w(basic legendary snow)a, &{Atom.to_string(&1), &1})
  # Kinds of card a target or search can ask for: card types, or a permanent card (110.4).
  @types Map.new(
           ~w(land creature artifact enchantment instant sorcery)a,
           &{Atom.to_string(&1), &1}
         )
  @card_types Map.put(@types, "permanent", :permanent)
  # Subtypes with rules of their own (Aura, Equipment, Vehicle) aren't here until the
  # engine has those rules.
  @subtypes Map.new(
              ~w(plains island swamp mountain forest desert gate
                 arcane clue food blood treasure map spawn scion aura equipment vehicle spacecraft
                 germ glimmer rebel adventure omen saga
                 angel ape army artificer assassin bear beast berserker bird boar brushwagg cat
                 citizen cleric construct crab dauthi demon detective devil dinosaur dog drake drone
                 dragon druid dryad dwarf eldrazi elemental elephant elf faerie fish flagbearer fox
                 frog giant goblin golem gorgon gremlin harpy hippogriff horror horse human hydra
                 illusion imp insect
                 jackal jellyfish kavu kithkin knight kor leech lizard merfolk monk monkey mutant
                 myr nightmare ninja noble nomad ooze otter peasant pegasus phyrexian pirate plant
                 ranger rat rhino robot rogue samurai saproling satyr scarecrow scout serpent servo shade
                 shaman shark snake soldier soltari sorcerer specter spider spirit squirrel thrull tiefling
                 toy turtle vampire varmint vedalken wall warrior whale wizard wolf wolverine
                 wurm zombie werewolf
                 advisor android archer avatar bard centaur demigod doctor drix elk goat hero incarnation klingon kraken leviathan minion moonfolk mount octopus ogre orc ox praetor rabbit raccoon scorpion shapeshifter siren skeleton sphinx symbiote thopter treefolk troll villain vulcan warlock weird ally officer scientist gnome)a,
              &{Atom.to_string(&1), &1}
            )

  # "target ..." as printed: what's targeted (115), see `Doppelgang.Target`. This only
  # finds where the phrase ends; `requirement/1` reads it, word by word.
  @target_suffix "(?: from your graveyard| from a graveyard| from graveyards| an opponent controls| you control| you don't control| defending player controls" <>
                   "| with (?:total power and toughness|power|mana value) \\d+ or less| with power \\d+ or greater| with mana value X| without flying)"
  @target "(?:any target|(?:another )?target (?:non-[A-Z]\\w+ )?[a-z, ]*?" <>
            "(?:creature|artifact|enchantment|land|permanent|player|opponent|spell or ability|spell|ability|card|planeswalker|Plains|Island|Swamp|Mountain|Forest)" <>
            "#{@target_suffix}*)"
  # "Up to two target creatures", "each of up to two other target creatures": several
  # targets with one requirement, any of which may be left out (601.2c).
  @up_to "(?:(?:each of )?up to #{@number_word} (?:other )?target [a-z, ]*?" <>
           "(?:creature|artifact|enchantment|land|permanent|card|player|spell)s?#{@target_suffix}*)"
  # "Two target artifacts, creatures, and/or lands you control": that many targets with one
  # requirement.
  @n_targets "(?:(?:two|three) target [a-z, \/]*?" <>
               "(?:creature|artifact|land|permanent|card|player)s#{@target_suffix}*)"
  # An object an effect acts on: a target, or one already mentioned.
  @object "(?:#{@up_to}|#{@n_targets}|#{@target}|it|~|that permanent|that creature|that card|enchanted creature|enchanted permanent|equipped creature)"
  # Every creature of a kind, not targeted: "each other creature you control", "each artifact
  # creature you control", "creatures your opponents control", "other creatures", "all
  # creatures" (see `each_creature/1`).
  @each_creature "(?:each (?!of )(?:other )?(?:[a-z]+ )*?creature|each creature other than ~|all creatures|(?:other )?creatures)(?: you control| your opponents control)?"
  # A player an effect acts on.
  @player "(?:you|each opponent|each player who controls a permanent named ~|that player|target player(?: or planeswalker)?|up to one target player|target opponent|that player or that planeswalker's controller)"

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
          renamed = "#{name} #{token[:power]}/#{token[:toughness]}"

          if Map.has_key?(acc, renamed),
            do: raise(ArgumentError, "two different #{renamed} tokens")

          {rename_token(card, name, renamed), Map.put(acc, renamed, token)}

        _ ->
          {card, Map.put(acc, name, token)}
      end
    end)
  end

  defp rename_token({:create_tokens, n, name}, name, renamed), do: {:create_tokens, n, renamed}
  defp rename_token({:amass, t, n, name}, name, renamed), do: {:amass, t, n, renamed}
  defp rename_token({:endure, n, i, name}, name, renamed), do: {:endure, n, i, renamed}
  defp rename_token({:mobilize, n, name}, name, renamed), do: {:mobilize, n, renamed}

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
  #   * the land back face of a modal double-faced card (712.2), played instead of the card
  #     as its owner's land play: `modal_face: name`. (Modal faces with a mana cost aren't
  #     read yet.)
  #   * the back face of a transforming double-faced card (712), with no mana cost:
  #     `back: name`. 712.8d-e: it has no mana cost; its colour indicator gives it its colour,
  #     which for these cards is the front face's (taken as that).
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

          not spell? and face.mana_cost == [] ->
            colours = Map.get(card, :colours) || colours_of(card.mana_cost)
            {Map.put(card, :back, face.name), Map.put(face, :colours, colours)}

          :adventure in face.subtypes ->
            {Map.put(card, :spell_face, {:adventure, face.name}), face}

          :omen in face.subtypes ->
            {Map.put(card, :spell_face, {:omen, face.name}), face}

          Map.get(card, :enters_prepared) ->
            {Map.put(card, :spell_face, {:prepare, face.name}), face}

          true ->
            throw({:unsupported, "the faces of #{card.name}"})
        end

      {:ok, Map.put(card, :faces, [face]), Map.merge(tokens, face_tokens)}
    end
  end

  defp colours_of(mana_cost) do
    for symbol <- mana_cost,
        colour <- if(is_tuple(symbol), do: Tuple.to_list(symbol), else: [symbol]),
        colour in [:W, :U, :B, :R, :G],
        uniq: true,
        do: colour
  end

  defp parse_face(text) do
    [head, type_line | lines] = text |> String.split("\n", trim: true) |> Enum.map(&String.trim/1)
    [_, name, cost] = Regex.run(~r/^(.*?)\s*((?:\{[^}]+\})*)$/, head)

    try do
      card = Map.merge(%{name: name, mana_cost: mana_cost(cost)}, type_line(type_line))
      spell? = Enum.any?(card.types, &(&1 in [:instant, :sorcery]))

      {card, spell_text, tokens} =
        lines
        |> Enum.map(&normalise(&1, name))
        |> Enum.reject(&(&1 == ""))
        |> modal_abilities()
        |> Enum.reduce({card, [], %{}}, fn line, acc -> line(line, spell?, acc) end)

      {card, tokens} =
        if spell? do
          {spell, spell_tokens} = spell(spell_text)
          {Map.put(card, :spell, spell), Map.merge(tokens, spell_tokens)}
        else
          {card, tokens}
        end

      {stars, card} = Map.pop(card, :stars, [])

      if stars != [] and elem(Map.get(card, :cda, {[], nil}), 0) != stars,
        do: throw({:unsupported, "*"})

      {:ok, Map.update(card, :abilities, intrinsic(card), &(intrinsic(card) ++ &1)), tokens}
    catch
      {:unsupported, text} -> {:error, name, text}
    end
  end

  # 700.2: a modal spell, "Choose one —" then a line for each mode ("• ...").
  defp spell(["Choose one " <> _ = choose | modes]) do
    max =
      case choose do
        "Choose one —" -> 1
        "Choose one or both —" -> 2
        _ -> throw({:unsupported, choose})
      end

    {modes, targets, tokens} = modes(modes)

    {%{targets: targets, effects: Enum.flat_map(modes, & &1.effects), modes: modes, choose: max},
     tokens}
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

  defp spell(text) do
    ctx = effect(Enum.join(text, " "))
    {%{targets: ctx.targets, effects: ctx.effects}, ctx.tokens}
  end

  # 700.2: the modes of a modal spell or ability, a line each ("• ..."). Each mode is read
  # on from the targets of those before it, so target indices are the spell's or ability's.
  defp modes(lines, overrides \\ %{}) do
    {modes, {targets, tokens}} =
      Enum.map_reduce(lines, {[], %{}}, fn
        "• " <> text, {targets, tokens} ->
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
  # lines after it: one line, the modes after newlines, for `line/3`.
  defp modal_abilities([line | rest]) do
    if String.ends_with?(line, ", choose one —") do
      {modes, rest} = Enum.split_while(rest, &String.starts_with?(&1, "• "))
      [Enum.join([line | modes], "\n") | modal_abilities(rest)]
    else
      [line | modal_abilities(rest)]
    end
  end

  defp modal_abilities([]), do: []

  defp normalise(line, name) do
    # 201.4b: a legendary card may use the first part of its name ("Oroku Saki").
    short = name |> String.split(", ") |> hd()

    line
    |> String.replace(~r/\s*\([^)]*\)/, "")
    |> String.replace(~r/^(• )?(?!Boast |Exhaust |Max speed |[IVX]+ — )[A-Z][\w' ]* — /, "\\1")
    # 207.2d: a flavor word after a Saga's chapter numbers ("I, II — Mesmerize — ...").
    |> String.replace(~r/^((?:[IVX]+, )*[IVX]+ — )[A-Z][\w' ]* — /, "\\1")
    |> String.replace(name, "~")
    |> String.replace(short, "~")
    |> String.replace(
      ~r/\b[Tt]his (creature|artifact|enchantment|land|spell|card|token|permanent|Aura|Equipment|Vehicle|Spacecraft|Saga)\b/,
      "~"
    )
    |> String.trim()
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

        # 107.4e: a hybrid symbol, paid with either colour.
        {_, [a, b]} when is_map_key(@mana, a) and is_map_key(@mana, b) ->
          {:hybrid, @mana[a], @mana[b]}

        _ ->
          known(@mana, symbol, "mana symbol")
      end
    end
  end

  defp type_line(line) do
    [_, types, power, toughness | _] =
      Regex.run(~r/^(.+?)(?: (\d+|\*)\/(\d+|\*))?$/, line) ++ ["", ""]

    {main, sub} =
      case String.split(types, " — ") do
        [main, sub] -> {main, sub}
        [main] -> {main, ""}
      end

    {supertypes, types} = main |> words() |> Enum.split_with(&Map.has_key?(@supertypes, &1))

    # 208.2a: a "*" is a characteristic-defining ability's number (0 until one sets it, and
    # an error if no line of the card does, see `parse_face/1`).
    stars = for {"*", which} <- [{power, :power}, {toughness, :toughness}], do: which
    int = fn n -> if n == "*", do: 0, else: String.to_integer(n) end

    pt =
      cond do
        power == "" -> %{}
        stars == [] -> %{power: int.(power), toughness: int.(toughness)}
        true -> %{power: int.(power), toughness: int.(toughness), stars: stars}
      end

    Map.merge(pt, %{
      supertypes: Enum.map(supertypes, &known(@supertypes, &1, "supertype")),
      types: Enum.map(types, &known(@types, &1, "card type")),
      subtypes: subtypes(sub)
    })
  end

  defp roman(numeral),
    do: known(%{"I" => 1, "II" => 2, "III" => 3, "IV" => 4}, numeral, "chapter")

  defp words(text), do: text |> String.downcase() |> String.split(" ", trim: true)

  defp subtypes(text), do: text |> words() |> Enum.map(&known(@subtypes, &1, "subtype"))

  defp known(map, word, what) do
    case map do
      %{^word => atom} -> atom
      _ -> throw({:unsupported, "#{what} #{word}"})
    end
  end

  # 305.6: a basic land type gives its land "{T}: Add [mana]".
  @land_mana %{plains: :W, island: :U, swamp: :B, mountain: :R, forest: :G}
  @land_mana_names Map.new(@land_mana, fn {type, _} -> {Atom.to_string(type), type} end)

  defp intrinsic(card) do
    for type <- card.subtypes, colour = @land_mana[type], do: mana_ability([:tap], colour)
  end

  defp mana_ability(cost, colour), do: %{kind: :mana, cost: cost, add: %{colour => 1}}

  ## Lines

  defp line(line, spell?, {card, spell_text, tokens} = acc) do
    cond do
      # Keywords ending with ward ("Flying, vigilance, ward {1}"): the keywords, then ward.
      (match = Regex.run(~r/^(.+), ward ((?:\{[^}]+\})+)$/, line)) && keywords(Enum.at(match, 1)) ->
        [_, keywords, cost] = match
        line("Ward " <> cost, spell?, line(keywords, spell?, acc))

      keywords = keywords(line) ->
        {battle_cry, keywords} = Enum.split_with(keywords, &(&1 == :battle_cry))
        {devoid, keywords} = Enum.split_with(keywords, &(&1 == :devoid))
        card = Map.update(card, :keywords, keywords, &(&1 ++ keywords))
        # 702.114a: devoid makes the card colourless.
        card = if devoid == [], do: card, else: Map.put(card, :colours, [])
        # 702.91a: "whenever this creature attacks, each other attacking creature gets +1/+0".
        battle_cry =
          for _ <- battle_cry, do: trigger(:attacks, [], [{:pump_attackers, 1, 0, :others}])

        # 702.108a: "whenever you cast a noncreature spell, this creature gets +1/+1 until
        # end of turn". It keeps the keyword, so agents can see it.
        prowess =
          for :prowess <- keywords,
              do: trigger(:you_cast_noncreature, [], [{:pump, 1, 1, :source}])

        # 702.101a: "whenever you cast a spell, you may pay {W/B}. If you do, each opponent
        # loses 1 life and you gain that much life."
        extort =
          for :extort <- keywords,
              do:
                trigger(:you_cast_spell, [], [
                  {:may_pay, [{:hybrid, :W, :B}],
                   [{:lose_life, 1, :each_opponent}, {:gain_life, 1, :you}]}
                ])

        # 702.92a: "when this Equipment enters, create a 0/0 black Phyrexian Germ creature
        # token, then attach this Equipment to it".
        {living_weapon, card} =
          case Enum.split_with(card.keywords, &(&1 == :living_weapon)) do
            {[], _} ->
              {[], card}

            {_, keywords} ->
              {[
                 trigger(:enters, [], [{:create_tokens, 1, "Phyrexian Germ"}, {:attach_to_token}])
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
            ctx -> {[trigger(:enters, [], ctx.effects)], Map.merge(tokens, ctx.tokens)}
          end

        # 702.110a: exploit, "when this creature enters, you may sacrifice a creature".
        {exploit, card} =
          case Enum.split_with(card.keywords, &(&1 == :exploit)) do
            {[], _} -> {[], card}
            {_, keywords} -> {[trigger(:enters, [], [{:exploit}])], %{card | keywords: keywords}}
          end

        {add(
           card,
           :triggers,
           battle_cry ++ prowess ++ extort ++ living_weapon ++ for_mirrodin ++ exploit
         ), spell_text, tokens}

      # 702.33a: kicker, an optional additional cost.
      match = Regex.run(~r/^Kicker ((?:\{[^}]+\})+)$/, line) ->
        {Map.put(card, :kicker, mana_cost(Enum.at(match, 1))), spell_text, tokens}

      # 702.123a: fabricate N, "when this permanent enters, you may put N +1/+1 counters on
      # it. If you don't, create N 1/1 colorless Servo artifact creature tokens."
      match = Regex.run(~r/^Fabricate (\d+)$/, line) ->
        n = Enum.at(match, 1)

        ctx =
          effect(
            "you may put #{n} +1/+1 counters on ~. If you don't, create #{n} 1/1 colorless " <>
              "Servo artifact creature tokens."
          )

        {add(card, :triggers, [trigger(:enters, ctx.targets, ctx.effects)]), spell_text,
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

      # 118.9: alternative costs, from the hand. 702.74a evoke, 702.137a spectacle ("if an
      # opponent lost life this turn"), 702.152a blitz, 702.185a warp.
      match = Regex.run(~r/^(Evoke|Spectacle|Blitz|Warp) ((?:\{[^}]+\})+)$/, line) ->
        [_, keyword, cost] = match

        kinds = %{
          "Evoke" => :evoke,
          "Spectacle" => :spectacle,
          "Blitz" => :blitz,
          "Warp" => :warp
        }

        kind = known(kinds, keyword, "keyword")
        condition = if kind == :spectacle, do: :opponent_lost_life
        alternative = %{kind: kind, cost: [{:mana, mana_cost(cost)}], condition: condition}
        {add(card, :alternative_costs, [alternative]), spell_text, tokens}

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

      # "[If you control a Swamp, ]you may pay 4 life rather than pay this spell's mana cost."
      match =
          Regex.run(
            ~r/^(?:If you control (an? [A-Z]\w+), y|Y)ou may (.+) rather than pay ~'s mana cost\.$/,
            line
          ) ->
        [_, control, cost] = match
        condition = if control != "", do: {:control, sacrifice_requirement(control)}
        cost = cost(String.capitalize(String.first(cost)) <> String.slice(cost, 1..-1//1))
        alternative = %{kind: :alternative, cost: cost, condition: condition}
        {add(card, :alternative_costs, [alternative]), spell_text, tokens}

      # 702.138a: escape, an alternative cost to cast it from the graveyard.
      match = Regex.run(~r/^Escape—(.+?)\.?$/, line) ->
        {Map.put(card, :escape, cost(Enum.at(match, 1))), spell_text, tokens}

      # 702.138c: "This creature escapes with two +1/+1 counters on it."
      match = Regex.run(~r/^~ escapes with #{@number} \+1\/\+1 counters? on it\.$/, line) ->
        {Map.put(card, :escapes_with, %{p1p1: number(Enum.at(match, 1))}), spell_text, tokens}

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
      match = Regex.run(~r/^Ninjutsu ((?:\{[^}]+\})+)$/, line) ->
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

      # 702.30a: echo.
      match = Regex.run(~r/^Echo ((?:\{[^}]+\})+)$/, line) ->
        {Map.put(card, :echo, mana_cost(Enum.at(match, 1))), spell_text, tokens}

      # 702.143a: foretell.
      match = Regex.run(~r/^Foretell ((?:\{[^}]+\})+)$/, line) ->
        {Map.put(card, :foretell, mana_cost(Enum.at(match, 1))), spell_text, tokens}

      # 601.2f: "This spell costs {1} less to cast for each instant and sorcery card in your
      # graveyard."
      match = Regex.run(~r/^~ costs \{(\d+)\} less to cast (.+)\.$/, line) ->
        [_, n, condition] = match
        reduction = {String.to_integer(n), reduction(condition)}
        {add(card, :cost_reductions, [reduction]), spell_text, tokens}

      # 702.41a: affinity for creatures.
      match = Regex.run(~r/^Affinity for (\w+)$/, line) ->
        requirement = counted(Enum.at(match, 1), [{:controller, :you}])
        {add(card, :cost_reductions, [{1, {:count, requirement}}]), spell_text, tokens}

      # "Instant and sorcery spells you cast cost {1} less to cast", "Creature spells ...".
      match =
          Regex.run(
            ~r/^(\w+)(?: and (\w+))? spells you cast cost \{(\d+)\} less to cast\.$/,
            line
          ) ->
        [_, a, b, n] = match
        types = for t <- [a, b], t != "", do: known(@types, String.downcase(t), "card type")

        {Map.put(card, :spell_cost_reduction, %{types: types, n: String.to_integer(n)}),
         spell_text, tokens}

      # 305.2: "You may play an additional land on each of your turns."
      line == "You may play an additional land on each of your turns." ->
        {Map.update(card, :extra_land_plays, 1, &(&1 + 1)), spell_text, tokens}

      # 305.1: "You may play lands from your graveyard" (still counting as land plays).
      line == "You may play lands from your graveyard." ->
        {Map.put(card, :lands_from_graveyard, true), spell_text, tokens}

      # 702.166a: bargain.
      line == "Bargain" ->
        {Map.put(card, :bargain, true), spell_text, tokens}

      # 601.2b: "choose a creature you control or reveal a creature card from your hand",
      # what's chosen kept on the spell (`chosen`).
      line ==
          "As an additional cost to cast ~, choose a creature you control or reveal a creature card from your hand." ->
        {add(card, :additional_costs, [{:choose_a, :creature_or_creature_card}]), spell_text,
         tokens}

      # 601.2b: "As an additional cost to cast this spell, sacrifice a creature."
      match = Regex.run(~r/^As an additional cost to cast ~, sacrifice (an? .+)\.$/, line) ->
        {add(card, :additional_costs, [{:sacrifice_a, sacrifice_requirement(Enum.at(match, 1))}]),
         spell_text, tokens}

      # A restriction on the creature itself, kept with its keywords (`Doppelgang.Combat`).
      line in ["~ can't block.", "~ can't attack.", "~ can't attack or block."] ->
        restrictions =
          restrictions(line |> String.replace_prefix("~ ", "") |> String.trim_trailing("."))

        {Map.update(card, :keywords, restrictions, &(&1 ++ restrictions)), spell_text, tokens}

      # 601.3e, 702.8d: "You may cast sorcery spells and Dragon spells as though they had
      # flash", "... green creature spells ...".
      match = Regex.run(~r/^You may cast (.+) spells as though they had flash\.$/, line) ->
        kinds =
          for kind <- String.split(Enum.at(match, 1), ~r/ spells,(?: and)? | spells and /) do
            case String.split(kind, " ") do
              [colour, type] when is_map_key(@colours, colour) ->
                {:coloured, colour(colour), known(@types, type, "card type")}

              _ ->
                case @types[String.downcase(kind)] do
                  nil -> {:subtype, known(@subtypes, String.downcase(kind), "subtype")}
                  type -> {:type, type}
                end
            end
          end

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

      # Evasion and attack requirements, kept with its keywords (`Doppelgang.Combat`).
      match = Regex.run(~r/^~ can't be blocked by (\w+) creatures\.$/, line) ->
        colour = known(@colours, Enum.at(match, 1), "colour")
        {add(card, :keywords, [{:cant_be_blocked_by, colour}]), spell_text, tokens}

      match = Regex.run(~r/^~ can't be blocked by creatures with power (\d+) or greater\.$/, line) ->
        n = String.to_integer(Enum.at(match, 1))
        {add(card, :keywords, [{:cant_be_blocked_by_power, n}]), spell_text, tokens}

      # 615: "Prevent all combat damage that would be dealt to this creature."
      line == "Prevent all combat damage that would be dealt to ~." ->
        {add(card, :keywords, [:no_combat_damage_to]), spell_text, tokens}

      # 604.3, 613.4a: a characteristic-defining ability, "~'s power is equal to your
      # devotion to red", "~'s power and toughness are each equal to the number of
      # artifacts you control" (`Doppelgang.Characteristics`).
      match =
          Regex.run(
            ~r/^~'s (power|power and toughness) (?:is|are each) equal to (.+)\.$/,
            line
          ) ->
        which = if Enum.at(match, 1) == "power", do: [:power], else: [:power, :toughness]

        # Only amounts `Doppelgang.Characteristics` counts without asking what statics do.
        amount =
          case amount(Enum.at(match, 2)) do
            {:devotion, _} = amount -> amount
            {:count, {:permanent, [{:types, _}, {:controller, :you}]}} = amount -> amount
            _ -> throw({:unsupported, line})
          end

        {Map.put(card, :cda, {which, amount}), spell_text, tokens}

      line == "~ can't be blocked." ->
        {add(card, :keywords, [:unblockable]), spell_text, tokens}

      line == "~ attacks each combat if able." ->
        {add(card, :keywords, [:attacks_each_combat]), spell_text, tokens}

      # 702.86a: annihilator, "whenever this creature attacks, defending player sacrifices
      # N permanents".
      match = Regex.run(~r/^Annihilator (\d+)$/, line) ->
        n = String.to_integer(Enum.at(match, 1))
        sacrifice = {:sacrifice_n, n, :permanent, :each_opponent}
        {add(card, :triggers, [trigger(:attacks, [], [sacrifice])]), spell_text, tokens}

      # 702.122a: crew N, "tap any number of untapped creatures you control with total power
      # N or more: this Vehicle becomes an artifact creature until end of turn".
      match = Regex.run(~r/^Crew (\d+)$/, line) ->
        crew = %{
          kind: :activated,
          cost: [{:crew, String.to_integer(Enum.at(match, 1))}],
          targets: [],
          effects: [{:become, %{set_types: [:artifact, :creature]}, :source}]
        }

        {add(card, :abilities, [crew]), spell_text, tokens}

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

        static =
          static("has " <> String.downcase(abilities))
          |> Map.merge(%{
            affects: :self,
            condition: {:counters_at_least, :charge, String.to_integer(n)},
            add_types: [:creature]
          })

        {add(card, :statics, [static]), spell_text, tokens}

      # Nothing is face down (708) in the engine, so this never applies.
      line == "As long as enchanted creature is face down, it can't be turned face up." ->
        {card, spell_text, tokens}

      # A conditional static ability of an Aura on what it enchants.
      match =
          Regex.run(
            ~r/^As long as (enchanted (?:creature|permanent) is a creature|another player controls enchanted creature), it (.+?)\.(?: Otherwise, ~ has umbra armor\.)?$/,
            line
          ) ->
        [_, condition, what] = match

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
        fade = trigger(:your_upkeep, [], [{:remove_counter_or_sacrifice, :fade}])
        card = Map.update(card, :enters_with, %{fade: n}, &Map.put(&1, :fade, n))
        {add(card, :triggers, [fade]), spell_text, tokens}

      # 702.79a: persist, "when this permanent dies, if it had no -1/-1 counters on it,
      # return it to the battlefield under its owner's control with a -1/-1 counter on it".
      line == "Persist" ->
        persist =
          :dies
          |> trigger([], [{:return_card, :source_card, %{tapped: false, counters: %{m1m1: 1}}}])
          |> Map.put(:condition, {:not, {:counters_at_least, :m1m1, 1}})

        {add(card, :triggers, [persist]), spell_text, tokens}

      # 702.45a: bushido N, "whenever this creature blocks or becomes blocked, it gets
      # +N/+N until end of turn".
      match = Regex.run(~r/^Bushido (\d+)$/, line) ->
        n = String.to_integer(Enum.at(match, 1))
        pump = [{:pump, n, n, :source}]

        {add(card, :triggers, [trigger(:blocks, [], pump), trigger(:becomes_blocked, [], pump)]),
         spell_text, tokens}

      # 702.39a: provoke, "whenever this creature attacks, you may have target creature
      # defending player controls untap and block it if able".
      line == "Provoke" ->
        provoke =
          trigger(:attacks, [{:creature, [{:controller, :opponent}]}], [{:may, [{:provoke, 0}]}])

        {add(card, :triggers, [provoke]), spell_text, tokens}

      # 702.100a: evolve, "whenever a creature you control enters, if that creature has
      # greater power or toughness than this creature, put a +1/+1 counter on this
      # creature" (the condition, `:evolve`, compares the two: `Doppelgang.Triggers`).
      line == "Evolve" ->
        evolve =
          :another_creature_enters
          |> trigger([], [{:put_counters, :p1p1, 1, :source}])
          |> Map.put(:condition, :evolve)

        {add(card, :triggers, [evolve]), spell_text, tokens}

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
        draw = trigger(:enters, [], [{:draw, 1, :you}]) |> Map.put(:condition, {:x_at_least, 5})

        {card |> Map.put(:enters_with, %{p1p1: {:amount, :x}}) |> add(:triggers, [draw]),
         spell_text, tokens}

      # Mobilize N: "whenever this creature attacks, create N tapped and attacking 1/1 red
      # Warrior creature tokens. Sacrifice them at the beginning of the next end step."
      match = Regex.run(~r/^Mobilize (\d+)$/, line) ->
        made = effect("create a 1/1 red Warrior creature token")
        mobilize = {:mobilize, String.to_integer(Enum.at(match, 1)), made.token}

        {add(card, :triggers, [trigger(:attacks, [], [mobilize])]), spell_text,
         Map.merge(tokens, made.tokens)}

      # 702.177a: exhaust, an activated ability that can be activated only once (until the
      # permanent becomes a new object).
      match = Regex.run(~r/^Exhaust — ([^:]+): (.+)$/, line) ->
        [_, cost, text] = match
        {abilities, ability_tokens} = activated(cost(cost), text)
        # One ability, though a choice of colours is read as an ability for each: they're
        # known by the line, and activating one exhausts them all.
        abilities = for a <- abilities, do: Map.put(a, :exhaust, line)
        {add(card, :abilities, abilities), spell_text, Map.merge(tokens, ability_tokens)}

      # 702.142a: boast, an activated ability that can be activated only if the creature
      # attacked this turn, and only once each turn.
      match = Regex.run(~r/^Boast — ([^:]+): (.+)$/, line) ->
        [_, cost, text] = match
        {[ability], ability_tokens} = activated(cost(cost), text)
        ability = Map.merge(ability, %{boast: true, once_each_turn: true})
        {add(card, :abilities, [ability]), spell_text, Map.merge(tokens, ability_tokens)}

      # 702.103a: bestow, an alternative cost that casts it as an Aura (`Card.bestowed/1`).
      match = Regex.run(~r/^Bestow ((?:\{[^}]+\})+)$/, line) ->
        cost = mana_cost(Enum.at(match, 1))
        alternative = %{kind: :bestow, cost: [{:mana, cost}], condition: nil}
        {add(Map.put(card, :bestow, cost), :alternative_costs, [alternative]), spell_text, tokens}

      line == "Your opponents can't cast spells during your turn." ->
        {Map.put(card, :opponents_cant_cast, :your_turn), spell_text, tokens}

      # 702.21a: ward, alone or last in a line of keywords ("Flying, ward {1}").
      match = Regex.run(~r/^(?:(.+), )?[Ww]ard ((?:\{[^}]+\})+)$/, line) ->
        {card, spell_text, tokens} =
          case Enum.at(match, 1) do
            "" -> {card, spell_text, tokens}
            keywords -> line(keywords, spell?, {card, spell_text, tokens})
          end

        {Map.put(card, :ward, mana_cost(Enum.at(match, 2))), spell_text, tokens}

      # 303.4a: an Aura's enchant ability says what it can be attached to.
      match = Regex.run(~r/^Enchant (.+)$/, line) ->
        {Map.put(card, :enchant, requirement("target " <> Enum.at(match, 1))), spell_text, tokens}

      # 702.6a: "[Cost]: Attach this Equipment to target creature you control. Equip only as
      # a sorcery."
      match = Regex.run(~r/^Equip ((?:\{[^}]+\})+)$/, line) ->
        equip = %{
          kind: :activated,
          cost: [{:mana, mana_cost(Enum.at(match, 1))}],
          targets: [{:creature, [{:controller, :you}]}],
          effects: [{:attach, 0}],
          sorcery: true
        }

        {add(card, :abilities, [equip]), spell_text, tokens}

      # 604.2: a static ability of an Aura or Equipment, on what it's attached to.
      match = Regex.run(~r/^(?:Enchanted|Equipped) (?:creature|permanent) (.+)$/, line) ->
        static = static(Enum.at(match, 1))
        {Map.update(card, :static, static, &merge_static(&1, static)), spell_text, tokens}

      # 702.29a, 702.29e: cycling and landcycling, abilities of the card in hand.
      match = Regex.run(~r/^(?:(\w+|Basic land)c|C)ycling ((?:\{[^}]+\})+)$/, line) ->
        [_, type, cost] = match
        {add(card, :hand_abilities, [cycling(type, cost)]), spell_text, tokens}

      # 605.1b, 106.12a: "Whenever enchanted land is tapped for mana, its controller adds an
      # additional ..." (a triggered mana ability, resolving at once: `Doppelgang.Mana`).
      match =
          Regex.run(
            ~r/^Whenever enchanted (?:land|Forest) is tapped for mana, its controller adds an additional (.+)\.$/,
            line
          ) ->
        extra =
          case Enum.at(match, 1) do
            "one mana of any color" -> :any
            "one mana of the chosen color" -> :chosen
            "{G}" -> :G
            other -> throw({:unsupported, other})
          end

        {Map.put(card, :mana_extra, extra), spell_text, tokens}

      # 700.2, 603.3c: a modal triggered ability; its modes are chosen as it's put on the
      # stack.
      match = Regex.run(~r/^(?:When|Whenever|At) (.+?), choose one —\n(.+)$/s, line) ->
        [_, event, modes] = match
        {modes, targets, mode_tokens} = modes(String.split(modes, "\n"), trigger_overrides(event))
        effects = Enum.flat_map(modes, & &1.effects)

        triggers =
          for e <- events(event),
              do: e |> trigger(targets, effects) |> Map.merge(%{modes: modes, choose: 1})

        {add(card, :triggers, triggers), spell_text, Map.merge(tokens, mode_tokens)}

      match = Regex.run(~r/^(?:When|Whenever|At) (.+?), (.+)$/, line) ->
        [_, event, text] = match

        # 603.4: an intervening "if" clause.
        {condition, text} =
          case Regex.run(~r/^if ([^,]+), (.+)$/, text) do
            # Kicked effects are read with the rest (`{:if_kicked, effects}`).
            [_, kicked, _] when kicked in ["it was kicked", "~ was kicked"] -> {nil, text}
            [_, condition, rest] -> {condition(condition), rest}
            nil -> {nil, text}
          end

        ctx = effect(text, [], trigger_overrides(event))

        # Triggered abilities work only on the battlefield (and the few events read from
        # elsewhere), so one that returns its card from the graveyard can't be read yet.
        if returns_source?(ctx.effects), do: throw({:unsupported, text})

        triggers =
          for e <- events(event) do
            trigger = trigger(e, ctx.targets, ctx.effects)
            if condition, do: Map.put(trigger, :condition, condition), else: trigger
          end

        {add(card, :triggers, triggers), spell_text, Map.merge(tokens, ctx.tokens)}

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

      # 614.1c: a replacement effect on how it enters.
      line == "~ enters tapped." ->
        {Map.put(card, :enters_tapped, true), spell_text, tokens}

      match =
          Regex.run(
            ~r/^(?:If ~ was kicked, it|~) enters with #{@number} (\S+) counters? on it(?: if (.+))?\.$/,
            line
          ) ->
        [_, n, kind | condition] = match
        counters = %{counter_kind(kind) => number(n)}

        condition =
          cond do
            String.starts_with?(line, "If ~ was kicked") -> :kicked
            condition == [] -> nil
            true -> condition(hd(condition))
          end

        if condition,
          do: {add(card, :enters_with_if, [{condition, counters}]), spell_text, tokens},
          else: {Map.put(card, :enters_with, counters), spell_text, tokens}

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

      static = static_ability(line) ->
        {add(card, :statics, [static]), spell_text, tokens}

      match = Regex.run(~r/^~ enters tapped with #{@number} (\w+) counters on it\.$/, line) ->
        [_, n, kind] = match
        kind = known(%{"depletion" => :depletion}, kind, "counter")

        {Map.merge(card, %{enters_tapped: true, enters_with: %{kind => number(n)}}), spell_text,
         tokens}

      line == "~ enters tapped unless it's your turn." ->
        {Map.put(card, :enters_tapped, :unless_your_turn), spell_text, tokens}

      # "This land enters tapped unless you control three or more other Swamps", "... two or
      # fewer other lands" (fastlands), "... two or more other lands" (slowlands).
      match =
          Regex.run(
            ~r/^~ enters tapped unless you control #{@number} or (more|fewer) other (\w+)s\.$/,
            line
          ) ->
        [_, n, more, type] = match
        type = if type == "land", do: :land, else: land_type(type)
        compare = if more == "more", do: :at_least, else: :at_most

        {Map.put(card, :enters_tapped, {:unless_other, compare, number(n), type}), spell_text,
         tokens}

      # 614.12, 614.1c: "As this land enters, you may pay 2 life. If you don't, it enters
      # tapped." (shocklands; `Doppelgang.Turn.give_priority/2`).
      match =
          Regex.run(
            ~r/^As ~ enters, you may pay (\d+) life\. If you don't, it enters tapped\.$/,
            line
          ) ->
        n = String.to_integer(Enum.at(match, 1))
        {Map.put(card, :enters_tapped, {:unless_pay_life, n}), spell_text, tokens}

      # 614.12: "As this enters, choose a color" (`Object.colour`).
      line in ["As ~ enters, choose a color.", "~ enters tapped. As it enters, choose a color."] ->
        card = Map.put(card, :choose_colour, true)

        card =
          if String.starts_with?(line, "~ enters tapped."),
            do: Map.put(card, :enters_tapped, true),
            else: card

        {card, spell_text, tokens}

      # 702.77a: reinforce, "[cost], Discard this card: Put N +1/+1 counters on target
      # creature."
      match = Regex.run(~r/^Reinforce (X|\d+)—((?:\{[^}]+\})+)$/, line) ->
        [_, n, cost] = match
        line("#{cost}, Discard ~: Put #{n} +1/+1 counters on target creature.", spell?, acc)

      # 702.34a: flashback, casting the card from the graveyard for another cost.
      match = Regex.run(~r/^Flashback(?: |—)(.+?)\.?$/, line) ->
        {Map.put(card, :flashback, cost(Enum.at(match, 1))), spell_text, tokens}

      # (Not a colon inside a quoted ability: `[^:"]`.)
      match = Regex.run(~r/^([^:"]+): (.+)$/, line) ->
        [_, cost, text] = match
        cost = cost(cost)
        {abilities, ability_tokens} = activated(cost, text)
        # An ability that exiles the card from the graveyard, or returns it from there,
        # works only from there. One that discards it works only from the hand (channel,
        # 702.29-like).
        from_graveyard? =
          Enum.any?(abilities, fn a ->
            Enum.any?(
              Map.get(a, :effects, []),
              &match?({:return_source_to_battlefield, _, _}, &1)
            )
          end)

        key =
          cond do
            :exile_from_graveyard in cost or from_graveyard? -> :graveyard_abilities
            :discard in cost -> :hand_abilities
            true -> :abilities
          end

        {add(card, key, abilities), spell_text, Map.merge(tokens, ability_tokens)}

      spell? ->
        {card, spell_text ++ [line], tokens}

      true ->
        throw({:unsupported, line})
    end
  end

  defp add(card, key, items), do: Map.update(card, key, items, &(&1 ++ items))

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

  defp keywords(line) do
    words = line |> String.downcase() |> String.split(", ")

    special = %{
      "battle cry" => :battle_cry,
      "devoid" => :devoid,
      "prowess" => :prowess,
      "extort" => :extort,
      "living weapon" => :living_weapon,
      "for mirrodin!" => :for_mirrodin,
      "islandwalk" => {:landwalk, :island},
      "swampwalk" => {:landwalk, :swamp},
      "forestwalk" => {:landwalk, :forest},
      "mountainwalk" => {:landwalk, :mountain},
      "plainswalk" => {:landwalk, :plains},
      "exploit" => :exploit
    }

    if Enum.all?(words, &(&1 in @keywords or Map.has_key?(special, &1) or protection(&1))),
      do: Enum.map(words, &(Map.get(@keyword_atoms, &1) || special[&1] || protection(&1)))
  end

  # 702.16a: "protection from [quality]".
  defp protection("protection from " <> quality) do
    case {quality, @colours[quality]} do
      {"monocolored", _} -> {:protection, :monocolored}
      {"artifacts", _} -> {:protection, :artifacts}
      # A creature type: "protection from Humans" (the line is read lowercased).
      {_, nil} -> protection_subtype(quality)
      {_, colour} -> {:protection, {:colour, colour}}
    end
  end

  defp protection(_word), do: nil

  defp protection_subtype(plural) do
    case Map.fetch(@subtypes, singular(plural)) do
      {:ok, subtype} -> {:protection, {:subtype, subtype}}
      :error -> nil
    end
  end

  defp trigger(event, targets, effects), do: %{when: event, targets: targets, effects: effects}

  # Whether effects (or those of a "you may") return the source's card to the battlefield.
  defp returns_source?(effects) do
    Enum.any?(effects, fn
      {:return_source_to_battlefield, _, _} -> true
      {:may, inner} -> returns_source?(inner)
      _ -> false
    end)
  end

  # "a creature", "another creature", "an artifact or creature": what may be sacrificed,
  # as a target requirement (though nothing is targeted).
  defp sacrifice_requirement("another " <> what), do: requirement("another target " <> what)
  defp sacrifice_requirement("an " <> what), do: requirement("target " <> what)
  defp sacrifice_requirement("a " <> what), do: requirement("target " <> what)

  # What's taken from the cards looked at, and where the rest go.
  defp dig(put, rest) do
    case {put, rest} do
      {"put one of them into your hand and the rest on the bottom of your library in any order",
       rest} ->
        {:one, nil, :bottom, rest}

      {"put one of them into your hand and the " <> other, rest}
      when other in ["rest into your graveyard", "other into your graveyard"] ->
        {:one, nil, :graveyard, rest}

      {"you may reveal " <> reveal,
       ["put the rest on the bottom of your library in " <> order | rest]}
      when order in ["a random order", "any order"] ->
        pattern =
          ~r/^(an?|any number of) (\w+) cards?(?: with power (\d+) or less)? from among them and put (?:it|them) into your hand$/

        case Regex.run(pattern, reveal) do
          [_, how_many, type | power] ->
            take = if how_many == "any number of", do: :any, else: :up_to_one

            type =
              known(
                %{"land" => :land, "creature" => :creature, "permanent" => :permanent},
                type,
                "card type"
              )

            power = Enum.map(power, &String.to_integer/1) |> List.first()
            to = if order == "any order", do: :bottom, else: :bottom_random
            {take, %{type: type, max_power: power}, to, rest}

          nil ->
            throw({:unsupported, reveal})
        end

      _ ->
        throw({:unsupported, put})
    end
  end

  defp germ do
    {:ok, germ, %{}} = parse("Phyrexian Germ\nCreature — Phyrexian Germ 0/0")
    germ |> Map.drop([:name, :mana_cost]) |> Map.put(:colours, [:B])
  end

  # What an Aura or Equipment does to what it's attached to: "gets +2/+2 and has trample",
  # "can't attack or block". Restrictions are kept with the keywords, as `:cant_attack`,
  # `:cant_block`, `:cant_activate` and `:cant_activate_nonmana`.
  defp static(text) do
    text = String.trim_trailing(text, ".")

    case Regex.run(
           ~r/^gets ([+-]\d+)\/([+-]\d+)(?: for each (.+?))?(?: and has (.+))?$/,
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

        case per_each do
          "" ->
            static

          # "For each +1/+1 counter on this Aura": times the counters on the source.
          "+1/+1 counter on ~" ->
            Map.put(static, :per_counter, :p1p1)

          # Times the cards in a zone of the source's controller (`Doppelgang.Characteristics`).
          "card in your hand" ->
            Map.put(static, :per_card, {:hand, :any})

          _ ->
            case Regex.run(~r/^(?:(\w+) )?card in your graveyard$/, per_each) do
              [_, type] ->
                Map.put(static, :per_card, {:graveyard, [known(@types, type, "card type")]})

              [_] ->
                Map.put(static, :per_card, {:graveyard, :any})

              # "For each other artifact you control": times those permanents, by printed
              # type (`Doppelgang.Characteristics`).
              nil ->
                case Regex.run(~r/^(other )?(\w+) you control$/, per_each) do
                  [_, other, type] ->
                    whose = if other == "", do: :all, else: :other
                    Map.put(static, :per_permanent, {known(@types, type, "card type"), whose})

                  nil ->
                    throw({:unsupported, "for each " <> per_each})
                end
            end
        end

      nil ->
        case text do
          # A quoted ability it gains (`Doppelgang.Characteristics`).
          "has \"" <> quoted ->
            ability = token_abilities(String.trim_trailing(quoted, "\""))

            Map.merge(
              %{power: 0, toughness: 0, keywords: []},
              Map.take(ability, [:triggers, :abilities])
            )

          "has " <> has ->
            %{power: 0, toughness: 0, keywords: has_keywords([has])}

          "can't be blocked" ->
            %{power: 0, toughness: 0, keywords: [:unblockable]}

          "loses all abilities and is " <> is ->
            Map.merge(%{power: 0, toughness: 0, keywords: [], loses_abilities: true}, becomes(is))

          "gets " <> _ ->
            case Regex.run(~r/^gets ([+-]\d+)\/([+-]\d+)(?: and|,) (.+)$/, text) do
              # "Gets +2/+0 and can't block", "gets +2/+2, has flying, and attacks each
              # combat if able".
              [_, power, toughness, rest] ->
                keywords =
                  for part <- String.split(rest, ~r/, and |, /), k <- static_part(part), do: k

                %{
                  power: String.to_integer(power),
                  toughness: String.to_integer(toughness),
                  keywords: keywords
                }

              nil ->
                throw({:unsupported, text})
            end

          _ ->
            %{power: 0, toughness: 0, keywords: restrictions(text)}
        end
    end
  end

  # What something becomes (205.1b, 613.1d): "a Toy artifact creature with base power and
  # toughness 0/2 in addition to its other types", "a green and white Citizen creature with
  # base power and toughness 1/1 named Legitimate Businessperson" (it loses its other
  # colours and types; its name isn't modelled, since no rule here reads names), "a 2/2
  # Golem artifact creature", "a Dragon with base power and toughness 4/4, flying, and
  # haste". Without "in addition to its other types", the new types replace the old.
  defp becomes(text) do
    {text, keep?} =
      case String.split(text, " in addition to its other types") do
        [text, ""] -> {text, true}
        [text] -> {text, false}
      end

    text = String.replace(text, ~r/ named [A-Z][\w ]*$/, "")

    case Regex.run(
           ~r/^an? (?:(\d+)\/(\d+) )?((?:(?:white|blue|black|red|green|and) )*)([A-Z]\w*) ((?:artifact )?creature)?\s*(?:with base power and toughness (\d+)\/(\d+))?(?:, (.+))?$/,
           text
         ) do
      [_, p, t, colours, subtype | rest] ->
        [types, bp, bt, keywords] = rest ++ List.duplicate("", 4 - length(rest))
        base = if(p != "", do: {p, t}, else: if(bp != "", do: {bp, bt}))

        types =
          if types == "",
            do: nil,
            else: types |> String.split(" ") |> Enum.map(&known(@types, &1, "card type"))

        colours =
          for c <- String.split(colours, " ", trim: true), c != "and", do: colour(c)

        keywords =
          if keywords == "",
            do: [],
            else: has_keywords([String.replace(keywords, ", and ", ", ")])

        subtype = known(@subtypes, String.downcase(subtype), "subtype")

        %{keywords: keywords}
        |> then(&if base, do: Map.put(&1, :base, pt(base)), else: &1)
        |> then(&if colours != [], do: Map.put(&1, :colours, colours), else: &1)
        |> then(fn m ->
          cond do
            types == nil -> Map.put(m, :set_subtypes, [subtype])
            keep? -> Map.merge(m, %{add_types: types, add_subtypes: [subtype]})
            true -> Map.merge(m, %{set_types: types, set_subtypes: [subtype]})
          end
        end)

      nil ->
        throw({:unsupported, text})
    end
  end

  defp pt({p, t}), do: {String.to_integer(p), String.to_integer(t)}

  defp has_keywords([]), do: []

  defp has_keywords([text]) do
    for k <- String.split(text, ~r/, and |, | and /) do
      Map.get(@keyword_atoms, k) || throw({:unsupported, "has " <> text})
    end
  end

  defp static_part("has " <> keywords), do: has_keywords([keywords])
  defp static_part("attacks each combat if able"), do: [:attacks_each_combat]
  defp static_part(restriction), do: restrictions(restriction)

  defp restrictions(text) do
    case text do
      "can't attack or block" ->
        [:cant_attack, :cant_block]

      "can't block" ->
        [:cant_block]

      # 509.1b: a restriction on how it's blocked, like menace (702.110b).
      "can't be blocked except by three or more creatures" ->
        [{:min_blockers, 3}]

      "can't attack" ->
        [:cant_attack]

      "doesn't untap during its controller's untap step" ->
        [:doesnt_untap]

      # 509.1a: it may block one more attacker (`Doppelgang.Combat`).
      "can block an additional creature each combat" ->
        [:extra_block]

      "can't attack or block, and its activated abilities can't be activated" ->
        [:cant_attack, :cant_block, :cant_activate]

      "can't attack or block, and its activated abilities can't be activated unless they're mana abilities" ->
        [:cant_attack, :cant_block, :cant_activate_nonmana]

      _ ->
        throw({:unsupported, text})
    end
  end

  defp merge_static(a, b) do
    Map.merge(a, b, fn
      key, x, y when key in [:power, :toughness] -> x + y
      _key, x, y when is_list(x) -> x ++ y
      _key, _x, y -> y
    end)
  end

  @counter_kinds %{
    "+1/+1" => :p1p1,
    "-1/-1" => :m1m1,
    "oil" => :oil,
    "arrowhead" => :arrowhead,
    "charge" => :charge,
    "fade" => :fade,
    "stun" => :stun,
    "nest" => :nest
  }

  # 122.1: a kind of counter.
  defp counter_kind(word), do: known(@counter_kinds, word, "counter kind")

  # What a condition says, as `Doppelgang.Condition` reads it.
  defp condition(text) do
    cond do
      match = Regex.run(~r/^there are no (\S+) counters on ~$/, text) ->
        {:not, {:counters_at_least, counter_kind(Enum.at(match, 1)), 1}}

      # Opus: the mana spent on the spell that triggered the ability (601.2h).
      match = Regex.run(~r/^#{@number} or more mana was spent to cast that spell$/, text) ->
        {:mana_spent_at_least, number(Enum.at(match, 1))}

      match = Regex.run(~r/^you control (an? \w+)$/, text) ->
        {:control, sacrifice_requirement(Enum.at(match, 1))}

      # "{W}{W} was spent to cast it" (601.2h): that much mana of the colour.
      match = Regex.run(~r/^((?:\{[WUBRG]\})+) was spent to cast (?:it|~)$/, text) ->
        mana = mana_cost(Enum.at(match, 1))
        if length(Enum.uniq(mana)) != 1, do: throw({:unsupported, text})
        {:mana_spent_of, hd(mana), length(mana)}

      # "you control a Mountain or a Plains"
      match = Regex.run(~r/^you control (an? \w+) or (an? \w+)$/, text) ->
        [_ | either] = match
        {:any_of, for(what <- either, do: {:control, sacrifice_requirement(what)})}

      match = Regex.run(~r/^you control #{@number} or more lands$/, text) ->
        {:lands_at_least, number(Enum.at(match, 1))}

      # 207.2c delirium: card types (205.2a) among the cards in your graveyard.
      match =
          Regex.run(
            ~r/^there are #{@number} or more card types among cards in your graveyard$/,
            text
          ) ->
        {:graveyard_card_types_at_least, number(Enum.at(match, 1))}

      match = Regex.run(~r/^you control #{@number} or more creatures$/, text) ->
        {:creatures_at_least, number(Enum.at(match, 1))}

      match = Regex.run(~r/^an opponent has (\d+) or less life$/, text) ->
        {:opponent_life_at_most, String.to_integer(Enum.at(match, 1))}

      match = Regex.run(~r/^there are #{@number} or more (.*?)cards in your graveyard$/, text) ->
        [_, n, kinds] = match

        types =
          case kinds do
            "" -> :any
            "instant and/or sorcery " -> [:instant, :sorcery]
            _ -> throw({:unsupported, text})
          end

        {:graveyard_at_least, number(n), types}

      match = Regex.run(~r/^you control no (\w+)$/, text) ->
        {:not, {:control, sacrifice_requirement("a " <> singular(Enum.at(match, 1)))}}

      match = Regex.run(~r/^an opponent lost #{@number} or more life this turn$/, text) ->
        {:opponent_lost_life_at_least, number(Enum.at(match, 1))}

      # "If an artifact entered the battlefield under your control this turn".
      match =
          Regex.run(~r/^an? (\w+) entered the battlefield under your control this turn$/, text) ->
        {:entered_this_turn, known(@types, Enum.at(match, 1), "card type")}

      text in ["you haven't cast a spell this turn", "you didn't cast a spell this turn"] ->
        {:not, :cast_spell_this_turn}

      true ->
        Map.get(
          %{
            "you're the monarch" => :monarch,
            "a creature died this turn" => :creature_died_this_turn,
            "you attacked this turn" => :you_attacked_this_turn,
            "an opponent lost life this turn" => :opponent_lost_life_this_turn,
            "you've cast a noncreature spell this turn" => :cast_noncreature_this_turn,
            "you cast ~ during your main phase" => :cast_in_your_main_phase,
            "another creature entered the battlefield under your control this turn" =>
              :another_creature_entered_this_turn,
            "no creatures are on the battlefield" => :no_creatures,
            # 603.10a: of a creature that died, as it last existed.
            "it had counters on it" => :had_counters,
            "it wasn't blocking" => {:not, :blocking},
            "you cast it" => :cast
          },
          text
        ) || throw({:unsupported, text})
    end
  end

  # A static ability that affects objects (604.2): "~ gets +10/+10 as long as you control
  # ten or more lands", "During your turn, creatures you control with +1/+1 counters on
  # them have first strike". Nil for a line that isn't one.
  @static_subjects %{
    "~" => :self,
    "each creature you control with a +1/+1 counter on it" => {:yours, {:counter, :p1p1}},
    "creatures you control with +1/+1 counters on them" => {:yours, {:counter, :p1p1}},
    "modified creatures you control" => {:yours, :modified},
    "vehicles you control" => {:your_subtype, :vehicle}
  }
  @static_subject "(?:" <>
                    (@static_subjects |> Map.keys() |> Enum.map_join("|", &Regex.escape/1)) <>
                    ")"

  # "Creatures you control", "other artifact creatures you control", "other tapped creatures
  # you control", "other Wolves and Werewolves you control": a lord's subjects (see
  # `your_creatures/1`).
  @your_creatures "(?:other )?(?:[a-z]+ )*?creatures you control|other [A-Z][a-z]+(?:(?:,? and\\/or|,? and|,? or|,) [A-Z][a-z]+)* you control"

  defp your_creatures(subject) do
    {other, rest} =
      case subject do
        "other " <> rest -> {[:another], rest}
        rest -> {[], rest}
      end

    rest = String.replace_suffix(rest, " you control", "")

    filters =
      if rest =~ ~r/^[A-Z]/ do
        subtypes =
          for plural <- String.split(rest, ~r/,? (?:and\/)?(?:and|or) |, /),
              do: known(@subtypes, singular(String.downcase(plural)), "subtype")

        [{:subtypes, subtypes}]
      else
        for word <- rest |> String.split(" ") |> List.delete("creatures") do
          case word do
            "tapped" -> :tapped
            "untapped" -> :untapped
            type -> {:type, known(@types, type, "card type")}
          end
        end
      end

    {:your_creatures, other ++ filters}
  end

  defp static_ability(line) do
    # "As long as [condition], ~ gets ..." reads like "~ gets ... as long as [condition]".
    line =
      case Regex.run(~r/^As long as ([^,]+), (.+)\.$/, line) do
        [_, condition, rest] -> "#{rest} as long as #{condition}."
        nil -> line
      end

    {during, rest} =
      case line do
        "During your turn, " <> rest -> {:your_turn, lower_first(rest)}
        _ -> {nil, lower_first(line)}
      end

    # "Creatures you control also get +1/+0 ...": a second ability like the first.
    rest = String.replace(rest, ~r/^(\S.*? you control) also /, "\\1 ")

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
    case Regex.run(
           ~r/^(?!.* until end of turn)(#{@static_subject}|#{@your_creatures}) ((?:gets|get|has|have|can block) .+?|can't be blocked(?: except by three or more creatures)?)(?: as long as (.+))?\.$/,
           rest
         ) do
      [_, subject, what | condition] ->
        condition =
          case condition do
            [] -> during
            [text] when during == nil -> condition(text)
            _ -> throw({:unsupported, line})
          end

        what =
          what
          |> String.replace_prefix("have ", "has ")
          |> String.replace_prefix("get ", "gets ")
          |> String.replace(" and have ", " and has ")

        affects = @static_subjects[subject] || your_creatures(subject)
        static(what) |> Map.merge(%{affects: affects, condition: condition})

      nil ->
        if during, do: throw({:unsupported, line})
    end
  end

  # "That player" after "deals combat damage to a player" is the player dealt damage:
  # with two players, the opponent.
  # "It" in "when this dies, return it to ..." is the card in the graveyard (400.7);
  # "that card" when an enchanted creature dies is that creature's.
  defp trigger_overrides(event) do
    cond do
      event in ["~ deals combat damage to a player", "an opponent draws a card"] ->
        %{player: :each_opponent}

      # "Whenever a creature an opponent controls dies, that player loses 2 life": the
      # opponent.
      String.contains?(event, " an opponent controls ") ->
        %{player: :each_opponent}

      event in ["~ dies", "~ is put into a graveyard from the battlefield"] ->
        %{it: :source_card}

      event == "enchanted creature dies" ->
        %{it: :enchanted_card}

      event == "equipped creature attacks" ->
        %{it: :attached}

      # "It" is the creature the Aura's ability is about; "that much" is the damage.
      event == "enchanted creature becomes tapped or is dealt damage" ->
        %{it: :subject}

      event in [
        "~ is dealt damage",
        "enchanted creature deals damage",
        "you discard one or more cards"
      ] ->
        %{event_amount: true}

      true ->
        %{}
    end
  end

  # 603.4: "When/Whenever/At [event], if [condition], [effect]": the ability triggers only
  # if the condition holds then, and does nothing if it doesn't as it resolves.
  defp events("~ enters"), do: [:enters]
  defp events("~ enters untapped"), do: [:enters_untapped]
  defp events("~ dies"), do: [:dies]
  defp events("~ is put into a graveyard from the battlefield"), do: [:put_into_graveyard]
  defp events("enchanted creature dies"), do: [:enchanted_dies]
  defp events("equipped creature attacks"), do: [:equipped_attacks]
  defp events("~ or another creature dies"), do: [:creature_dies]
  defp events("~ leaves the battlefield"), do: [:leaves]
  defp events("you sacrifice a permanent"), do: [:you_sacrifice]
  defp events("another creature you control enters"), do: [:another_creature_enters]
  defp events("you sacrifice another permanent"), do: [:you_sacrifice_another]
  defp events("~ enters or dies"), do: [:enters, :dies]
  defp events("~ attacks"), do: [:attacks]
  defp events("~ enters or attacks"), do: [:enters, :attacks]
  defp events("~ deals damage to an opponent"), do: [:damage_to_opponent]
  defp events("the beginning of your upkeep"), do: [:your_upkeep]
  defp events("the beginning of combat on your turn"), do: [:your_beginning_of_combat]
  defp events("you cast an instant or sorcery spell"), do: [:you_cast_instant_or_sorcery]
  defp events("you cast a noncreature spell"), do: [:you_cast_noncreature]
  defp events("you cast a spell"), do: [:you_cast_spell]
  defp events("you cast a spell during an opponent's turn"), do: [:you_cast_spell_opponents_turn]
  defp events("you draw a card"), do: [:you_draw]
  defp events("you discard a card"), do: [:you_discard]
  defp events("you cycle or discard another card"), do: [:you_discard]
  # Once for all the cards discarded at once, "that much" their number.
  defp events("you discard one or more cards"), do: [:you_discard_one_or_more]
  # Landfall (an ability word, 207.2c).
  defp events("a land you control enters"), do: [{:yours_enters, [:land]}]
  defp events("you cycle ~"), do: [:cycle]
  defp events("~ deals combat damage to a player"), do: [:combat_damage_to_player]
  defp events("you cast a spell that targets ~"), do: [:targeted_by_your_spell]
  defp events("one or more +1/+1 counters are put on ~"), do: [:p1p1_counters_put]
  defp events("~ is dealt damage"), do: [:dealt_damage]
  defp events("you cast ~"), do: [:cast_self]
  defp events("you cast ~ and when ~ dies"), do: [:cast_self, :dies]
  defp events("~ enters or leaves the battlefield"), do: [:enters, :leaves]
  defp events("~ exploits a creature"), do: [:exploits]

  defp events("you sacrifice a Treasure"), do: [{:you_sacrifice, {:subtype, :treasure}}]

  defp events("you sacrifice another Eldrazi"),
    do: [{:you_sacrifice_another, {:subtype, :eldrazi}}]

  # "Whenever this creature or another Dragon you control enters". "Whenever this creature
  # or another creature or planeswalker you control dies": planeswalkers aren't in the
  # engine.
  defp events("~ or another " <> rest = event) do
    case Regex.run(~r/^([A-Z]\w+) you control enters$/, rest) do
      [_, subtype] ->
        subtype = known(@subtypes, String.downcase(subtype), "subtype")
        [:enters, {:another_creature_enters, {:subtype, subtype}}]

      nil
      when rest in ["creature you control dies", "creature or planeswalker you control dies"] ->
        [:dies, :another_creature_you_control_dies]

      nil ->
        throw({:unsupported, event})
    end
  end

  defp events("another artifact you control enters"), do: [{:another_enters, [:artifact]}]

  defp events("another creature you control with power 2 or less enters"),
    do: [{:another_creature_enters, {:max_power, 2}}]

  defp events("the beginning of your end step"), do: [:your_end_step]
  defp events("enchanted creature deals damage"), do: [:enchanted_deals_damage]
  # Each end step, whoever's turn it is (513.1).
  defp events("the beginning of the end step"), do: [:end_step]
  defp events("the beginning of each end step"), do: [:end_step]
  # Each upkeep, whoever's turn it is (503.1).
  defp events("the beginning of each upkeep"), do: [:upkeep]

  defp events("enchanted creature becomes tapped or is dealt damage"),
    do: [:enchanted_becomes_tapped, :enchanted_dealt_damage]

  defp events("an opponent is dealt noncombat damage"), do: [:opponent_dealt_noncombat_damage]
  defp events("another creature dies"), do: [:another_creature_dies]
  # Once for each card drawn (121.2).
  defp events("an opponent draws a card"), do: [:opponent_draws]
  defp events("another creature you control dies"), do: [:another_creature_you_control_dies]
  defp events("a creature an opponent controls dies"), do: [:opponent_creature_dies]

  defp events("a creature you control with power " <> rest) do
    case Regex.run(~r/^(\d+) or less attacks$/, rest) do
      [_, n] -> [{:your_creature_attacks, {:max_power, String.to_integer(n)}}]
      nil -> throw({:unsupported, "a creature you control with power " <> rest})
    end
  end

  # "Whenever one or more Ninja or Rogue creatures you control deal combat damage to a
  # player": once for all those that deal it at once (510.2).
  defp events("one or more " <> what = event) do
    case Regex.run(~r/^(?:(.+) )?creatures you control deal combat damage to a player$/, what) do
      [_, subtypes] ->
        subtypes =
          for t <- String.split(subtypes, ~r/,? or |, /),
              do: known(@subtypes, String.downcase(t), "subtype")

        [{:one_or_more_yours_deal_combat_damage_to_player, {:creature, [{:subtypes, subtypes}]}}]

      [_] ->
        [{:one_or_more_yours_deal_combat_damage_to_player, :creature}]

      nil ->
        throw({:unsupported, event})
    end
  end

  # "Whenever an artifact creature you control deals combat damage to a player": each one
  # that does.
  defp events("an " <> what = event) do
    case Regex.run(~r/^(.+) you control deals combat damage to a player$/, what) do
      [_, kind] ->
        [{:yours_deal_combat_damage_to_player, sacrifice_requirement("an " <> kind)}]

      nil ->
        throw({:unsupported, event})
    end
  end

  defp events(event), do: throw({:unsupported, event})

  defp cost(text), do: Enum.flat_map(String.split(text, ", "), &List.wrap(cost_part(text, &1)))

  defp cost_part(text, part) do
    cond do
      part == "{T}" ->
        :tap

      part == "Sacrifice ~" ->
        :sacrifice

      part == "Exile ~ from your graveyard" ->
        :exile_from_graveyard

      part == "Discard ~" ->
        :discard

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

      part == "Remove a depletion counter from ~" ->
        {:remove_counter, :depletion}

      match = Regex.run(~r/^Sacrifice (an? .+|another .+)$/, part) ->
        {:sacrifice_a, sacrifice_requirement(Enum.at(match, 1))}

      # Removing counters from the permanent itself (122.8 aside, a cost like any other).
      match = Regex.run(~r/^Remove #{@number} (?:(\S+) )?counters? from ~$/, part) ->
        [_, n | kind] = match
        kind = if kind in [[], [""]], do: :any, else: counter_kind(hd(kind))
        {:remove_counters, kind, number(n)}

      # "Sacrifice two Mountains", "Sacrifice three creatures": one cost part for each.
      match = Regex.run(~r/^Sacrifice #{@number} (\w+)s$/, part) ->
        [_, n, what] = match
        List.duplicate({:sacrifice_a, sacrifice_requirement("a " <> what)}, number(n))

      # "Tap three untapped white creatures you control" (not a {T} cost: 302.6 doesn't apply).
      match = Regex.run(~r/^Tap #{@number} untapped (?:(\w+) )?creatures you control$/, part) ->
        [_, n | colour] = match ++ [""]
        filters = for c <- colour, c != "", do: {:colours, [colour(c)]}
        List.duplicate({:tap_a, {:creature, filters ++ [{:controller, :you}]}}, number(n))

      part == "Discard a card" ->
        {:discard_a, :any}

      part == "Discard a creature card" ->
        {:discard_a, :creature}

      # Escape: "Exile three other cards from your graveyard"; "Exile two cards from your
      # graveyard" (never the card itself, which isn't there).
      match = Regex.run(~r/^Exile #{@number} (?:other )?cards from your graveyard$/, part) ->
        List.duplicate({:exile_a, :other_card}, number(Enum.at(match, 1)))

      # Pitch evoke: "Exile a white card from your hand" (not the card being cast).
      match = Regex.run(~r/^Exile an? (\w+) card from your hand$/, part) ->
        {:exile_a, {:hand, colour(Enum.at(match, 1))}}

      match = Regex.run(~r/^Pay (\d+) life$/, part) ->
        {:life, String.to_integer(Enum.at(match, 1))}

      part =~ ~r/^(\{[^}T]+\})+$/ ->
        {:mana, mana_cost(part)}

      true ->
        throw({:unsupported, text})
    end
  end

  # 605.1a: an activated ability that could add mana and doesn't target is a mana ability,
  # whatever else it does ("Add {C}. You gain 1 life.").
  defp activated(cost, "Add " <> mana) do
    # The costs `Doppelgang.Mana` can pay.
    known? = fn
      c when c in [:tap, :sacrifice, :mill] -> true
      {kind, _} when kind in [:mana, :put_counter, :remove_counter] -> true
      _ -> false
    end

    if not Enum.all?(cost, known?), do: throw({:unsupported, "mana ability cost"})

    {mana, once?} =
      case String.split(mana, ~r/ Activate only once each turn\.$/) do
        [mana, ""] -> {mana, true}
        [mana] -> {mana, false}
      end

    {mana, condition} = activate_only_if(mana)

    {mana, also} =
      case String.split(mana, ". ", parts: 2) do
        [mana, also] -> {mana <> ".", mana_also(also)}
        [mana] -> {mana, %{}}
      end

    abilities =
      for ability <- mana_abilities(cost, mana) do
        ability = Map.merge(ability, also)
        ability = if condition, do: Map.put(ability, :condition, condition), else: ability
        if once?, do: Map.put(ability, :once_each_turn, true), else: ability
      end

    {abilities, %{}}
  end

  # 602.5d: "Activate only as a sorcery": only when its controller could cast a sorcery;
  # 602.5b: "Activate only once each turn". "Activate only during the end of combat step":
  # only during that step.
  defp activated(cost, text) do
    {text, sorcery?, once?} =
      case Regex.run(
             ~r/^(.+?)\s*Activate only (as a sorcery|once each turn|as a sorcery and only once each turn)\.$/,
             text
           ) do
        [_, text, "as a sorcery"] -> {text, true, false}
        [_, text, "once each turn"] -> {text, false, true}
        [_, text, _both] -> {text, true, true}
        nil -> {text, false, false}
      end

    {text, step} =
      case Regex.run(~r/^(.+?)\s*Activate only during the end of combat step\.$/, text) do
        [_, text] -> {text, :end_of_combat}
        nil -> {text, nil}
      end

    {text, condition} = activate_only_if(text)

    # 107.3: "Spend only black mana on X."
    {text, x_colour} =
      case Regex.run(~r/^(.+?)\s*Spend only (\w+) mana on X\.$/, text) do
        [_, text, colour] -> {text, colour(colour)}
        nil -> {text, nil}
      end

    ctx = effect(text)
    ability = %{kind: :activated, cost: cost, targets: ctx.targets, effects: ctx.effects}
    ability = if sorcery?, do: Map.put(ability, :sorcery, true), else: ability
    ability = if step, do: Map.put(ability, :step, step), else: ability
    ability = if x_colour, do: Map.put(ability, :x_colour, x_colour), else: ability
    ability = if condition, do: Map.put(ability, :condition, condition), else: ability
    ability = if once?, do: Map.put(ability, :once_each_turn, true), else: ability
    {[ability], ctx.tokens}
  end

  # 602.5b: "Activate only if you attacked this turn", "Activate only if you control a
  # Mountain or a Plains": the ability can be activated only while the condition holds.
  defp activate_only_if(text) do
    case Regex.run(~r/^(.+?)\s*Activate only if ([^.]+)\.$/, text) do
      [_, text, condition] -> {text, condition(condition)}
      nil -> {text, nil}
    end
  end

  # 106.1, 605.1a: what a mana ability adds. A choice of colours ("{R} or {G}", "one mana
  # of any color") is an ability for each, as with a dual land's two land types (305.6).
  defp mana_abilities(cost, "one mana of any color."),
    do: for(colour <- ~w(W U B R G)a, do: mana_ability(cost, colour))

  # "Add three mana of any one color": an ability for each colour, adding that many.
  defp mana_abilities(cost, "three mana of any one color."),
    do: for(colour <- ~w(W U B R G)a, do: %{kind: :mana, cost: cost, add: %{colour => 3}})

  # "Add one mana of the chosen color": an ability for each, usable only for the colour
  # chosen as it entered (`Object.colour`).
  defp mana_abilities(cost, "one mana of the chosen color."),
    do: for(colour <- ~w(W U B R G)a, do: Map.put(mana_ability(cost, colour), :chosen, colour))

  # "Add {G} for each Elf on the battlefield."
  defp mana_abilities(cost, text) do
    case Regex.run(~r/^(\{[WUBRGC]\}) for each (\w+) on the battlefield\.$/, text) do
      [_, symbol, type] ->
        [colour] = mana_cost(symbol)
        type = known(%{"Elf" => :elf}, type, "creature type")
        [Map.put(mana_ability(cost, colour), :per, {:subtype, type})]

      nil ->
        plain_mana_abilities(cost, text)
    end
  end

  # What a mana ability does besides adding mana.
  defp mana_also("You gain 1 life."), do: %{gain_life: 1}

  defp mana_also("If there are no depletion counters on ~, sacrifice it."),
    do: %{sacrifice_without: :depletion}

  # "Put a nest counter on ~."
  defp mana_also("Put a " <> counter = text) do
    case Regex.run(~r/^(\S+) counter on ~\.$/, counter) do
      [_, kind] -> %{put_counter: counter_kind(kind)}
      nil -> throw({:unsupported, text})
    end
  end

  defp mana_also(text), do: throw({:unsupported, text})

  defp plain_mana_abilities(cost, text) do
    cond do
      text =~ ~r/^\{[WUBRGC]\}(?: or \{[WUBRGC]\})+\.$/ ->
        for symbol <- mana_cost(text), do: mana_ability(cost, symbol)

      text =~ ~r/^(?:\{[WUBRGC]\})+\.$/ ->
        [%{kind: :mana, cost: cost, add: Enum.frequencies(mana_cost(text))}]

      true ->
        throw({:unsupported, "Add " <> text})
    end
  end

  ## Effects

  # What reading an effect keeps track of: the targets so far, the effects so far, the
  # tokens they create, the subject of the sentence ("target player draws two cards and
  # loses 2 life"), the player and object last mentioned ("that player", "it"), and whether
  # an amount of energy has just been paid ("deals that much damage").
  defp effect(text, targets \\ [], overrides \\ %{}) do
    # Quoted abilities (a token's "Sacrifice this token: Add {C}.") are set aside, so their
    # full stops don't end sentences, and read when a token gets them.
    quotes = for [_, quote] <- Regex.scan(~r/"([^"]*)"/, text), do: quote

    {text, _} =
      Enum.reduce(quotes, {text, 0}, fn q, {t, i} ->
        {String.replace(t, ~s("#{q}"), "«#{i}»", global: false), i + 1}
      end)

    ctx = %{
      targets: targets,
      effects: [],
      tokens: %{},
      subject: :you,
      player: nil,
      it: nil,
      paid: false,
      quotes: quotes,
      token: nil,
      event_amount: false
    }

    ctx = Map.merge(ctx, overrides)

    # "..., where X is the number of Goblins on the battlefield": every X in the text is
    # that amount, worked out as it resolves.
    {sentences, where} =
      text
      |> String.trim_trailing(".")
      |> String.split(~r/\.\s+/)
      |> Enum.map(&lower_first/1)
      |> Enum.map_reduce(nil, fn sentence, where ->
        case Regex.run(~r/^(.+), where X is (.+)$/, sentence) do
          [_, sentence, amount] -> {sentence, amount(amount)}
          nil -> {sentence, where}
        end
      end)

    ctx = sentences(sentences, ctx)
    ctx = if where, do: %{ctx | effects: replace_x(ctx.effects, where)}, else: ctx

    outside = for effect <- ctx.effects, not match?({:may_sacrifice, _, _}, effect), do: effect

    if inspect(outside) =~ ":sacrificed_power",
      do: throw({:unsupported, "that creature's power"}),
      else: ctx
  end

  defp replace_x({:amount, :x}, amount), do: {:amount, amount}

  defp replace_x(tuple, amount) when is_tuple(tuple),
    do: tuple |> Tuple.to_list() |> replace_x(amount) |> List.to_tuple()

  defp replace_x(list, amount) when is_list(list), do: Enum.map(list, &replace_x(&1, amount))
  defp replace_x(term, _amount), do: term

  # What X is (see `Doppelgang.Card`): "2 plus the number of creatures you control", "the
  # number of Gates you control", "your devotion to black", "~'s power".
  defp amount(text) do
    cond do
      match = Regex.run(~r/^(\d+) plus (.+)$/, text) ->
        {:plus, String.to_integer(Enum.at(match, 1)), amount(Enum.at(match, 2))}

      match = Regex.run(~r/^twice (.+)$/, text) ->
        {:times, 2, amount(Enum.at(match, 1))}

      # 700.5: devotion, the coloured symbols in the mana costs of permanents you control.
      match = Regex.run(~r/^your devotion to (\w+)$/, text) ->
        {:devotion, colour(Enum.at(match, 1))}

      text in ["~'s power", "its power"] ->
        :source_power

      # The power of the creature sacrificed for "you may sacrifice ... If you do, ..."
      # (checked in `effect/2`).
      text == "that creature's power" ->
        :sacrificed_power

      match = Regex.run(~r/^the number of (\S+) counters on ~$/, text) ->
        {:source_counters, counter_kind(Enum.at(match, 1))}

      # With two players, the opponent if you attacked this turn.
      text == "the number of opponents you attacked this turn" ->
        {:if, :you_attacked_this_turn, 1}

      match = Regex.run(~r/^the number of (?:(\w+) )?cards in your graveyard$/, text) ->
        case match do
          [_, type] -> {:graveyard_cards, [known(@types, type, "card type")]}
          [_] -> {:graveyard_cards, :any}
        end

      match = Regex.run(~r/^the number of creatures you control with power (\d+) or less$/, text) ->
        n = String.to_integer(Enum.at(match, 1))
        {:count, {:creature, [{:controller, :you}, {:max_power, n}]}}

      match = Regex.run(~r/^the number of (.+?) (you control|on the battlefield)$/, text) ->
        [_, nouns, whose] = match
        filters = if whose == "you control", do: [{:controller, :you}], else: []
        {:count, counted(nouns, filters)}

      true ->
        throw({:unsupported, "X is " <> text})
    end
  end

  # How much a cost reduction counts (601.2f), see `Doppelgang.Card`.
  defp reduction(text) do
    cond do
      match = Regex.run(~r/^for each (\w+) (?:and|and\/or) (\w+) card in your graveyard$/, text) ->
        [_, a, b] = match
        {:graveyard_cards, for(t <- [a, b], do: known(@types, t, "card type"))}

      # 110.4b: a permanent card is an artifact, creature, enchantment or land card
      # (planeswalkers and battles aren't in the engine).
      text == "for each permanent card in your graveyard" ->
        {:graveyard_cards, [:artifact, :creature, :enchantment, :land]}

      text == "for each creature you attacked with this turn" ->
        :attacked_with

      text == "if a creature died this turn" ->
        {:if, :creature_died}

      true ->
        throw({:unsupported, "costs less " <> text})
    end
  end

  # Permanents counted: "creatures", "creatures and/or Spacecraft" (there are no
  # Spacecraft yet), "Goblins", "Gates".
  defp counted(nouns, filters) do
    case nouns do
      "creatures and/or Spacecraft" ->
        {:creature, filters}

      "creatures" ->
        {:creature, filters}

      plural when plural in ["artifacts", "enchantments", "lands"] ->
        {:permanent, [{:types, [known(@types, singular(plural), "card type")]} | filters]}

      plural ->
        subtype = plural |> String.replace_suffix("s", "") |> String.downcase()
        {:permanent, [{:subtype, known(@subtypes, subtype, "subtype")} | filters]}
    end
  end

  # "Snakes", "Wolves", "Elves": the subtype's name.
  defp singular(plural) do
    cond do
      String.ends_with?(plural, "ves") -> String.replace_suffix(plural, "ves", "f")
      true -> String.replace_suffix(plural, "s", "")
    end
  end

  defp lower_first(text), do: String.replace(text, ~r/^[A-Z]/, &String.downcase/1)

  defp sentences([], ctx), do: ctx

  # "You may sacrifice a creature. When you do, ...": the reflexive ability triggers only if
  # it's sacrificed (603.12).
  defp sentences(["you may sacrifice " <> what, "when you do, " <> text | rest], ctx) do
    inner = effect(text)
    trigger = %{targets: inner.targets, effects: inner.effects}
    effect = {:may_sacrifice, sacrifice_requirement(what), [{:reflexive, trigger}]}
    sentences(rest, %{emit(ctx, effect) | tokens: Map.merge(ctx.tokens, inner.tokens)})
  end

  # "You may sacrifice another creature. If you do, you gain X life and draw X cards, where
  # X is that creature's power": the effects only if it's sacrificed (X its power then).
  defp sentences(["you may sacrifice " <> what, "if you do, " <> then | rest], ctx) do
    inner = sentences([then], %{ctx | effects: []})
    effect = {:may_sacrifice, sacrifice_requirement(what), inner.effects}
    sentences(rest, %{inner | effects: ctx.effects ++ [effect]})
  end

  # "You may [do something]. If you don't, [something else]": its controller chooses as it
  # resolves.
  defp sentences(["you may " <> may, "if you don't, " <> then | rest], ctx) do
    first = sentences([may], %{ctx | effects: []})
    inner = sentences([then], %{first | effects: []})
    sentences(rest, %{inner | effects: ctx.effects ++ [{:may, first.effects, inner.effects}]})
  end

  # "You may pay {E}{E}. If you do, [effects]" (107.14, 122.1f); "you may pay {R}. If you
  # do, ..."; "you may [do something]. If you do, ...".
  defp sentences([may, "if you do, " <> then | rest], ctx) do
    cond do
      match = Regex.run(~r/^you may pay ((?:\{E\})+)$/, may) ->
        inner = sentences([then], %{ctx | effects: []})
        effect = {:may_pay_energy, energy(Enum.at(match, 1)), inner.effects}
        sentences(rest, %{inner | effects: ctx.effects ++ [effect]})

      match = Regex.run(~r/^you may pay ((?:\{[^}E]+\})+)$/, may) ->
        inner = sentences([then], %{ctx | effects: []})
        effect = {:may_pay, mana_cost(Enum.at(match, 1)), inner.effects}
        sentences(rest, %{inner | effects: ctx.effects ++ [effect]})

      # "Return up to one other target permanent you control to its owner's hand. If you
      # do, ...": only if that target was chosen and is still legal as it resolves.
      String.starts_with?(may, "return up to one ") ->
        first = sentences([may], %{ctx | effects: []})

        case first.effects do
          [{:return_to_hand, i}] when is_integer(i) ->
            inner = sentences([then], %{first | effects: []})
            effect = {:if_target, i, first.effects ++ inner.effects}
            sentences(rest, %{inner | effects: ctx.effects ++ [effect]})

          _ ->
            throw({:unsupported, may})
        end

      # "You may remove a +1/+1 counter from ~. If you do, ...": only if there's one to
      # remove.
      match = Regex.run(~r/^you may remove #{@number} (\S+) counters? from (#{@object})$/, may) ->
        [_, n, kind, what] = match
        {what, ctx} = object(what, ctx)
        inner = sentences([then], %{ctx | effects: []})
        effect = {:may_remove_counters, counter_kind(kind), number(n), inner.effects, what}
        sentences(rest, %{inner | effects: ctx.effects ++ [effect]})

      String.starts_with?(may, "you may ") ->
        first = sentences([String.replace_prefix(may, "you may ", "")], %{ctx | effects: []})
        inner = sentences([then], %{first | effects: []})

        sentences(rest, %{
          inner
          | effects: ctx.effects ++ [{:may, first.effects ++ inner.effects}]
        })

      true ->
        throw({:unsupported, may})
    end
  end

  # 702.33d: "If this spell was kicked, ..."; "..., it deals 4 damage instead" replaces the
  # effect before it. Other conditions on how the spell was cast likewise.
  defp sentences([<<"if ", text::binary>> = sentence | rest], ctx)
       when binary_part(text, 0, 4) in ["~ wa", "it w"] do
    {condition, then} =
      case Regex.run(
             ~r/^if (?:~|it) (was kicked|was bargained|was cast from a graveyard|wasn't cast from your hand), (.+)$/,
             sentence
           ) do
        [_, condition, then] ->
          conditions = %{
            "was kicked" => :kicked,
            "was bargained" => :bargained,
            "was cast from a graveyard" => :cast_from_graveyard,
            "wasn't cast from your hand" => :not_cast_from_hand
          }

          {known(conditions, condition, "condition"), then}

        nil ->
          # "If it was an artifact, ...": the target just acted on, as it last existed
          # (608.2h).
          case is_integer(ctx.it) && Regex.run(~r/^if it was an? (\w+), (.+)$/, sentence) do
            [_, type, then] -> {{:target_was, ctx.it, known(@types, type, "card type")}, then}
            _ -> throw({:unsupported, sentence})
          end
      end

    sentences(rest, conditional(ctx, condition, then))
  end

  # "If you control an Eldrazi, you gain 3 life": a condition on the game as it resolves.
  defp sentences([<<"if ", text::binary>> = sentence | rest], ctx)
       when binary_part(text, 0, 12) in ["you control ", "five or more"] do
    case Regex.run(
           ~r/^if (you control an? \w+|#{@number_word} or more mana was spent to cast that spell), (.+)$/,
           sentence
         ) do
      [_, condition, then] -> sentences(rest, conditional(ctx, condition(condition), then))
      nil -> sentences_plain([sentence | rest], ctx)
    end
  end

  # "~ deals 3 damage instead if [condition]" (void, an ability word, 207.2c), as for kicked
  # effects above.
  defp sentences([sentence | rest], ctx)
       when binary_part(sentence, 0, 2) == "~ " and byte_size(sentence) > 2 do
    case Regex.run(~r/^(.+) instead if (.+)$/, sentence) do
      [_, then, condition] ->
        conditions = %{
          "a nonland permanent left the battlefield this turn or a spell was warped this turn" =>
            :void
        }

        # Otherwise one `condition/1` reads (morbid: "if a creature died this turn").
        condition = Map.get(conditions, condition) || condition(condition)
        sentences(rest, conditional(ctx, condition, then <> " instead"))

      nil ->
        sentences_plain([sentence | rest], ctx)
    end
  end

  # "You may [effect]": its controller chooses, as it resolves.
  defp sentences(["you may " <> text = sentence | rest], ctx) do
    case may(sentence) do
      ^sentence ->
        inner = sentences([text], %{ctx | effects: []})
        sentences(rest, %{inner | effects: ctx.effects ++ [{:may, inner.effects}]})

      _ ->
        sentences_plain([sentence | rest], ctx)
    end
  end

  # "Look at the top four cards of your library. Put one of them into your hand and the
  # rest ...", or "You may reveal a land card from among them and put it into your hand.
  # Put the rest on the bottom of your library in a random order."
  defp sentences(["look at the top " <> _ = look, put | rest], ctx) do
    n =
      case Regex.run(~r/^look at the top #{@number} cards of your library$/, look) do
        [_, n] -> number(n)
        nil -> throw({:unsupported, look})
      end

    {take, filter, to, rest} = dig(put, rest)
    sentences(rest, emit(ctx, {:dig, n, filter, take, to}))
  end

  # "Exile the top two cards of your library. Until the end of your next turn, you may play
  # those cards." The permission lasts "this turn" or "until the end of your next turn".
  defp sentences(["exile " <> exiled = sentence, permission | rest], ctx)
       when binary_part(permission, 0, 6) in ["you ma", "until "] do
    {what, until} =
      case permission do
        "until the end of your next turn, you may play those cards" -> {:play, :next_turn}
        "you may play that card this turn" -> {:play, :this_turn}
        "you may play it until the end of your next turn" -> {:play, :next_turn}
        "you may play them this turn" -> {:play, :this_turn}
        "you may cast that card until the end of your next turn" -> {:cast, :next_turn}
        _ -> {nil, nil}
      end

    top = Regex.run(~r/^the top (?:card|#{@number} cards) of your library$/, exiled)
    target = Regex.run(~r/^(#{@object})$/, exiled)

    cond do
      what == nil ->
        sentences_plain([sentence, permission | rest], ctx)

      top ->
        n = if length(top) == 2, do: number(Enum.at(top, 1)), else: 1
        sentences(rest, emit(ctx, {:impulse, n, until, what}))

      target ->
        {i, ctx} = object(exiled, ctx)
        sentences(rest, emit(ctx, {:exile_may_play, i, until, what}))

      true ->
        throw({:unsupported, sentence})
    end
  end

  # "Reveal the top four cards of your library. You may put a permanent card from among
  # them into your hand. Put the rest into your graveyard."
  defp sentences(
         [
           "reveal the top " <> top,
           "you may put " <> put,
           "put the rest into your graveyard" | rest
         ],
         ctx
       ) do
    with [_, n] <- Regex.run(~r/^#{@number} cards of your library$/, top),
         [_, type] <- Regex.run(~r/^an? (\w+) card from among them into your hand$/, put) do
      type =
        known(
          %{"permanent" => :permanent, "land" => :land, "creature" => :creature},
          type,
          "card type"
        )

      sentences(
        rest,
        emit(ctx, {:dig, number(n), %{type: type, max_power: nil}, :up_to_one, :graveyard})
      )
    else
      _ -> throw({:unsupported, top})
    end
  end

  # "Mill four cards. You may put a permanent card from among them into your hand."
  defp sentences(["mill " <> mill, "you may put " <> put | rest], ctx) do
    with [_, n] <- Regex.run(~r/^#{@number} cards$/, mill),
         [_, type] <- Regex.run(~r/^an? (\w+) card from among them into your hand$/, put) do
      type =
        known(
          %{"permanent" => :permanent, "land" => :land, "creature" => :creature},
          type,
          "card type"
        )

      sentences(rest, emit(ctx, {:mill_take, number(n), type}))
    else
      _ -> throw({:unsupported, mill})
    end
  end

  # "Choose creature or land. Reveal the top four cards of your library. Put all cards of
  # the chosen type revealed this way into your hand and the rest into your graveyard."
  # "Choose land or nonland. Reveal cards from the top of your library until you reveal a
  # card of the chosen kind. Put that card into your hand and the rest on the bottom of
  # your library in a random order." The choice is made as it resolves.
  defp sentences(["choose " <> kinds, reveal, put | rest], ctx)
       when kinds in ["creature or land", "land or nonland"] do
    kinds = if kinds == "creature or land", do: [:creature, :land], else: [:land, :nonland]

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

  # Will of the council (Custodi Squire): "starting with you, each player votes for an
  # artifact, creature, or enchantment card in your graveyard. Return each card with the
  # most votes or tied for most votes to your hand."
  defp sentences(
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

  # Chain Lightning: "Then that player or that permanent's controller may pay {R}{R}. If
  # the player does, they may copy this spell and may choose a new target for that copy."
  defp sentences(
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
  defp sentences(
         [
           "reveal the top card of your library",
           "if it's a land card, put it onto the battlefield",
           "otherwise, put that card into your hand" | rest
         ],
         ctx
       ),
       do: sentences(rest, emit(ctx, {:reveal_top_land}))

  # Ainok Wayfarer: "You may put a land card from among them into your hand. If you
  # don't, ..."
  defp sentences(["if you don't, " <> then | rest], %{effects: effects} = ctx)
       when effects != [] do
    case List.last(effects) do
      {:mill_take, _, _} ->
        inner = sentences([then], %{ctx | effects: []})
        sentences(rest, %{inner | effects: ctx.effects ++ [{:if_none_taken, inner.effects}]})

      _ ->
        throw({:unsupported, "if you don't, " <> then})
    end
  end

  defp sentences(["if you didn't put a card into your hand this way, " <> then | rest], ctx) do
    inner = sentences([then], %{ctx | effects: []})
    sentences(rest, %{inner | effects: ctx.effects ++ [{:if_none_taken, inner.effects}]})
  end

  # Subtlety: "Choose up to one target creature spell or planeswalker spell. Its owner puts it
  # on their choice of the top or bottom of their library."
  defp sentences(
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

  # Duress: "You choose a noncreature, nonland card from it. That player discards that card."
  defp sentences([choose, "that player discards that card" | rest], ctx) do
    case Regex.run(~r/^you choose an? ((?:non\w+(?:, )?)+) card from it$/, choose) do
      [_, kinds] ->
        known_kinds = %{"noncreature, nonland" => :noncreature_nonland, "nonland" => :nonland}
        kind = known(known_kinds, kinds, "card kind")
        sentences(rest, emit(ctx, {:choose_discard, ctx.player, kind}))

      nil ->
        throw({:unsupported, choose})
    end
  end

  # 603.12: "When you do, ...", a reflexive triggered ability, which triggers as what came
  # before is done and chooses its own targets as it goes on the stack.
  defp sentences(["when you do, " <> text | rest], ctx) do
    inner = effect(text)
    trigger = %{targets: inner.targets, effects: inner.effects}

    sentences(rest, %{
      emit(ctx, {:reflexive, trigger})
      | tokens: Map.merge(ctx.tokens, inner.tokens)
    })
  end

  # "Discard a card unless this creature entered this turn."
  defp sentences([sentence | rest] = all, ctx) do
    case Regex.run(~r/^(.+) unless ~ entered this turn$/, sentence) do
      [_, then] ->
        inner = sentences([then], %{ctx | effects: []})

        sentences(rest, %{
          inner
          | effects: ctx.effects ++ [{:if, :not_entered_this_turn, inner.effects, []}]
        })

      nil ->
        sentences_plain(all, ctx)
    end
  end

  # The effects of `then` only if the condition holds; with "instead", in place of the
  # effect before.
  defp conditional(ctx, condition, then) do
    last = length(ctx.effects) - 1

    case {String.replace_suffix(then, " instead", ""), Enum.at(ctx.effects, last)} do
      {^then, _} ->
        inner = sentences([then], %{ctx | effects: []})
        %{inner | effects: ctx.effects ++ [{:if, condition, inner.effects, []}]}

      {"it deals " <> amount, {:damage, _, to}} ->
        [n, "damage"] = String.split(amount, " ")
        replace_last(ctx, condition, [{:damage, number(n), to}])

      {"~ deals " <> amount, {:damage, _, to}} ->
        [n, "damage"] = String.split(amount, " ")
        replace_last(ctx, condition, [{:damage, number(n), to}])

      {"those creatures get " <> pt, {kind, _, _, rest}} when kind in [:pump_all, :pump_each] ->
        [_, p, t] =
          Regex.run(~r/^([+-]\d+)\/([+-]\d+) until end of turn$/, pt) ||
            throw({:unsupported, then})

        replace_last(ctx, condition, [{kind, String.to_integer(p), String.to_integer(t), rest}])

      # Anything else that names no new target: "that creature gets -5/-5 until end of turn
      # instead", "draw two cards instead".
      {instead, _} ->
        inner = sentences([instead], %{ctx | effects: []})

        if length(inner.targets) != length(ctx.targets) or last < 0,
          do: throw({:unsupported, then})

        replace_last(ctx, condition, inner.effects)
    end
  end

  defp sentences_plain([], ctx), do: ctx

  defp sentences_plain([sentence | rest], ctx) do
    ctx = %{ctx | subject: :you}

    ctx =
      case sentence(sentence, ctx) do
        :clauses ->
          sentence
          |> String.split(
            ~r/,? then |,? and (?=you |draws? |loses? |gains? \d|discards? |tap |put an? stun counter )/
          )
          |> Enum.reduce(ctx, &clause(may(&1), &2))

        ctx ->
          ctx
      end

    sentences(rest, ctx)
  end

  # Sentences read whole, before splitting into clauses.
  defp sentence(text, ctx) do
    cond do
      # Ram Through: the damage over lethal goes to the player instead.
      text ==
          "if the creature you control has trample, excess damage is dealt to that creature's controller instead" ->
        case Enum.split(ctx.effects, -1) do
          {before, [{:bite, a, b, nil}]} ->
            %{ctx | effects: before ++ [{:bite, a, b, :trample_excess}]}

          _ ->
            throw({:unsupported, text})
        end

      # 603.7: "Whenever a nontoken creature you control dies this turn, ...", a delayed
      # triggered ability.
      match = Regex.run(~r/^whenever (.+?) this turn, (.+)$/, text) ->
        [_, event, then] = match

        event =
          known(
            %{
              "a nontoken creature you control dies" => {:creature_you_control_dies, :nontoken},
              "a creature dies" => :creature_dies
            },
            event,
            "delayed trigger"
          )

        inner = sentences([then], %{ctx | effects: [], targets: []})
        trigger = %{when: event, targets: inner.targets, effects: inner.effects}
        emit(%{inner | effects: ctx.effects, targets: ctx.targets}, {:delayed, trigger})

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

      # A transformed Saga's last chapter, "Exile Shiva, then return it to the battlefield
      # (front face up)": a new object under its owner's control (712.8a: front face up).
      text == "exile ~, then return it to the battlefield" ->
        emit(ctx, {:blink, :source})

      # 701.19: searching for a land (fetch lands, landscapes, landcycling), or for a card
      # of a kind ("an Aura card", "a basic Plains card or a creature card with mana value 1
      # or less").
      match =
          Regex.run(
            ~r/^(?:you may )?search your library for (an? .+? card(?: with mana value \d+ or less)?), (?:reveal (?:it|that card), )?put (?:it|that card) (onto the battlefield tapped|onto the battlefield|into your hand), then shuffle$/,
            text
          ) ->
        [_, kinds, to] = match

        to =
          %{
            "onto the battlefield" => :battlefield,
            "onto the battlefield tapped" => :battlefield_tapped,
            "into your hand" => :hand
          }[to]

        case kinds |> String.split(~r/ or (?=an? )/) |> Enum.map(&search_filter/1) do
          [%{types: _} = land] -> emit(ctx, {:search_land, land, to})
          [filter] -> emit(ctx, {:search_card, filter, to})
          filters -> emit(ctx, {:search_card, %{any: filters}, to})
        end

      # "Search your library for up to two basic land cards, reveal them, put one onto the
      # battlefield tapped and the other into your hand, then shuffle": one search for each,
      # which comes to the same (the choice of two, then where each goes).
      match =
          Regex.run(
            ~r/^search your library for up to two (basic )?([\w ]+?) cards, reveal them, put one (onto the battlefield tapped|onto the battlefield) and the other into your hand, then shuffle$/,
            text
          ) ->
        [_, basic, types, to] = match
        filter = %{types: search_types(types), basic: basic != ""}
        to = if to == "onto the battlefield", do: :battlefield, else: :battlefield_tapped
        ctx |> emit({:search_land, filter, to}) |> emit({:search_land, filter, :hand})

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

        instead(ctx, condition(condition), then)

      # "You lose 1 life unless an opponent has 10 or less life."
      match = Regex.run(~r/^(.+) unless (an opponent has \d+ or less life)$/, text) ->
        [_, then, unless] = match
        inner = sentences_plain([then], %{ctx | effects: []})
        condition = {:not, condition(unless)}
        %{inner | effects: ctx.effects ++ [{:if, condition, inner.effects, []}]}

      # 701.19c: "can't be regenerated", for the creature just dealt damage or destroyed.
      text == "a creature dealt damage this way can't be regenerated this turn" ->
        case List.last(ctx.effects) do
          {:damage, _, to} when is_integer(to) -> emit(ctx, {:grant, [:cant_be_regenerated], to})
          _ -> throw({:unsupported, text})
        end

      # Before it's destroyed, so the creature is there to see (608.2h).
      text in ["it can't be regenerated", "you lose life equal to that creature's toughness"] and
          match?({:destroy, _}, List.last(ctx.effects)) ->
        {effects, [{:destroy, i} = destroy]} = Enum.split(ctx.effects, -1)

        effect =
          if text == "it can't be regenerated",
            do: {:grant, [:cant_be_regenerated], i},
            else: {:lose_life_toughness, i}

        %{ctx | effects: effects ++ [effect, destroy]}

      true ->
        :clauses
    end
  end

  # The effect just read, replaced by `effects` if the condition holds as it resolves.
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

  # One kind of card searched for: lands (`%{types: _, basic: _}`), an Aura, or a card
  # type with at most a mana value.
  defp search_filter(text) do
    case Regex.run(~r/^an? (basic )?([\w, ]+?) card(?: with mana value (\d+) or less)?$/, text) do
      [_, "", "Aura"] ->
        %{subtype: :aura}

      [_, basic, types] ->
        if Map.has_key?(@types, types) and types != "land",
          do: %{type: @types[types]},
          else: %{types: search_types(types), basic: basic != ""}

      [_, "", type, n] ->
        %{type: known(@types, type, "card type"), max_mana_value: String.to_integer(n)}

      _ ->
        throw({:unsupported, "search your library for " <> text})
    end
  end

  # "land", or land types: "Plains", "Plains or Island", "Forest, Island, or Mountain".
  defp search_types("land"), do: :any

  defp search_types(text),
    do: text |> String.split(~r/,? or |, /) |> Enum.map(&land_type/1)

  defp land_type(name), do: known(@land_mana_names, String.downcase(name), "land type")

  # "You may" (an optional effect): the engine always does it, which is only the same when
  # doing it is never worse. Returning a card to your hand is never worse; anything else
  # (returning a creature to its owner's hand) is its controller's choice (`{:may, _}`).
  defp may("you may return " <> rest) do
    if String.ends_with?(rest, " to your hand"),
      do: "return " <> rest,
      else: "you may return " <> rest
  end

  # 701.19b: a search can always find nothing, so searching is never worse.
  defp may("you may search " <> rest), do: "search " <> rest
  defp may("you may pay any amount of {E}" = text), do: text
  defp may("you may " <> _ = text), do: text
  defp may(text), do: text

  # "Target creature that player controls", when that player is the opponent (the player
  # dealt combat damage, with two players): one an opponent controls.
  defp clause(text, %{player: :each_opponent} = ctx) when is_binary(text) do
    if String.contains?(text, " that player controls"),
      do:
        plain_clause(String.replace(text, " that player controls", " an opponent controls"), ctx),
      else: plain_clause(text, ctx)
  end

  defp clause(text, ctx), do: plain_clause(text, ctx)

  defp plain_clause(text, ctx) do
    cond do
      text == "you may pay any amount of {E}" ->
        %{ctx | paid: true}

      # Monstrous Emergence: the power of what was chosen as it was cast.
      text ==
          "~ deals damage equal to the power of the creature you chose or the card you revealed to target creature" ->
        {to, ctx} = object("target creature", ctx)
        emit(ctx, {:damage, {:amount, :chosen_power}, to})

      # "~ deals X damage to each creature and each player".
      match =
          Regex.run(~r/^~ deals #{@number} damage to each creature and each player$/, text) ->
        emit(ctx, {:damage_each, number(Enum.at(match, 1)), :creature, :players})

      match =
          Regex.run(
            ~r/^(?:#{@object} )?deals? (#{@number_word}|that much) damage to (each opponent|you|the player or planeswalker that creature is attacking|#{@object})$/,
            text
          ) ->
        [_, amount, to] = match

        {to, ctx} =
          case to do
            "each opponent" -> {:each_opponent, ctx}
            "you" -> {:you, ctx}
            # 506.2: with two players and no planeswalkers, the defending player.
            "the player or planeswalker that creature is attacking" -> {:each_opponent, ctx}
            _ -> object(to, ctx)
          end

        cond do
          amount != "that much" -> emit(ctx, {:damage, number(amount), to})
          ctx.paid -> emit(%{ctx | paid: false}, {:pay_any_energy, {:damage, :paid, to}})
          ctx.event_amount -> emit(ctx, {:damage, {:amount, :event}, to})
          true -> throw({:unsupported, text})
        end

      # 608.2h: the life is its power as it last existed, so it's gained just before the
      # creature is exiled (which the engine reads from the creature while it's there).
      text in [
        "its controller gains life equal to its power",
        "that creature's controller gains life equal to its power"
      ] ->
        {effects, [last]} = Enum.split(ctx.effects, -1)
        effect = {:gain_life_equal_to_power, ctx.it}

        if last == {:exile, ctx.it},
          do: %{ctx | effects: effects ++ [effect, last]},
          else: emit(ctx, effect)

      # Dinrova Horror: "return target permanent to its owner's hand, then that player
      # discards a card": the permanent's owner.
      text == "that player discards a card" and
          match?({:return_to_hand, i} when is_integer(i), List.last(ctx.effects)) ->
        {:return_to_hand, i} = List.last(ctx.effects)
        %{ctx | effects: List.replace_at(ctx.effects, -1, {:return_then_discard, i})}

      text == "return a creature card at random from your graveyard to your hand" ->
        emit(ctx, {:return_random, :creature})

      # "Return all land cards from your graveyard to the battlefield tapped".
      match =
          Regex.run(
            ~r/^return all (\w+) cards from your graveyard to the battlefield( tapped)?$/,
            text
          ) ->
        [_, type | tapped] = match
        emit(ctx, {:return_all, known(@types, type, "card type"), tapped != []})

      # Retrofitted Transmogrant, from the graveyard.
      match =
          Regex.run(
            ~r/^return ~ from your graveyard to the battlefield( tapped)?(?: with #{@number} \+1\/\+1 counters on it)?$/,
            text
          ) ->
        [_, tapped | n] = match ++ [nil]
        n = if n == [nil] or n == [], do: 0, else: number(hd(n))
        emit(ctx, {:return_source_to_battlefield, tapped not in ["", nil], %{p1p1: n}})

      # 701.21a, 701.26a: "tap or untap target permanent", its controller's choice.
      match = Regex.run(~r/^tap or untap (#{@object})$/, text) ->
        {what, ctx} = object(Enum.at(match, 1), ctx)
        emit(ctx, {:tap_or_untap, what})

      # Thraben Charm: "deals damage equal to twice the number of creatures you control".
      match = Regex.run(~r/^~ deals damage equal to (.+) to (#{@object})$/, text) ->
        [_, amount, what] = match
        {what, ctx} = object(what, ctx)
        emit(ctx, {:damage, {:amount, amount(amount)}, what})

      # "Exile any number of target players' graveyards": with two players, up to two
      # target players (a simplification of "any number").
      text == "exile any number of target players' graveyards" ->
        i = length(ctx.targets)
        ctx = %{ctx | targets: ctx.targets ++ [{:up_to, :player}, {:up_to, :player}]}
        ctx |> emit({:exile_graveyard, i}) |> emit({:exile_graveyard, i + 1})

      # "Exile target player's graveyard."
      text == "exile target player's graveyard" ->
        i = length(ctx.targets)
        %{ctx | targets: ctx.targets ++ [:player]} |> emit({:exile_graveyard, i})

      # 611.2c: "other creatures get -2/-2 until end of turn", "each other creature gets
      # -1/-1 until end of turn", "all creatures get -3/-3 until end of turn", "creatures your
      # opponents control get -2/-2 until end of turn": the creatures there as it resolves.
      # (Not "creatures you control get ...", read below.)
      match =
          Regex.run(
            ~r/^(?!creatures you control )(#{@each_creature}) gets? ([+-]\d+)\/([+-]\d+) until end of turn$/,
            text
          ) ->
        [_, which, power, toughness] = match
        power = String.to_integer(power)
        emit(ctx, {:pump_every, power, String.to_integer(toughness), each_creature(which)})

      # "Put a +1/+1 counter on each artifact creature you control", "put a +1/+1 counter on
      # each other creature you control": not targeted.
      match =
          Regex.run(~r/^put #{@number} ([+-]1\/[+-]1) counters? on (#{@each_creature})$/, text) ->
        [_, n, kind, which] = match
        emit(ctx, {:put_counters_each, counter_kind(kind), number(n), each_creature(which)})

      # Each player in turn order, starting with the active player (101.4).
      match = Regex.run(~r/^each player draws #{@number} cards?$/, text) ->
        emit(ctx, {:draw, number(Enum.at(match, 1)), :each_player})

      # 701.9a: "discard your hand", every card in it.
      match = Regex.run(~r/^(?:(#{@player}) )?discards? (?:your|their) hand$/, text) ->
        {who, ctx} = player(Enum.at(match, 1) || "", ctx)
        emit(ctx, {:discard_hand, who})

      match = Regex.run(~r/^(?:(#{@player}) )?(draw|discard)s? #{@number} cards?$/, text) ->
        [_, who, verb, n] = match
        {who, ctx} = player(who, ctx)

        emit(
          ctx,
          {known(%{"draw" => :draw, "discard" => :discard}, verb, "verb"), number(n), who}
        )

      # "Tap ~ unless you pay 1 life" (119.4).
      match = Regex.run(~r/^(.+) unless you pay (\d+) life$/, text) ->
        [_, then, n] = match
        inner = clause(then, %{ctx | effects: []})
        emit(%{inner | effects: ctx.effects}, {:pay_life_or, String.to_integer(n), inner.effects})

      # Iron Apprentice: the counters it had as it last existed (603.10a).
      match = Regex.run(~r/^put those counters on (#{@object})$/, text) ->
        {what, ctx} = object(Enum.at(match, 1), ctx)
        emit(ctx, {:move_counters, what})

      text == "you gain that much life" and ctx.event_amount ->
        emit(ctx, {:gain_life, {:amount, :event}, :you})

      # "You may have ~ deal 1 damage to target player."
      match = Regex.run(~r/^have (~ .+)$/, text) ->
        clause(Enum.at(match, 1), ctx)

      # "Target creature you control deals damage equal to its power to target creature you
      # don't control" (a one-sided fight).
      match =
          Regex.run(
            ~r/^(#{@object}) deals damage equal to its power to (#{@object})(?: or planeswalker (you don't control))?$/,
            text
          ) ->
        [_, a, b | suffix] = match
        # Planeswalkers aren't in the engine: "target creature or planeswalker you don't
        # control" is a creature you don't control.
        b = if suffix == [], do: b, else: b <> " " <> hd(suffix)
        {a, ctx} = object(a, ctx)
        {b, ctx} = object(b, ctx)
        emit(ctx, {:bite, a, b, nil})

      match = Regex.run(~r/^(?:(#{@player}) )?(gain|lose)s? (\d+|X) life$/, text) ->
        [_, who, verb, n] = match
        {who, ctx} = player(who, ctx)

        emit(
          ctx,
          {known(%{"gain" => :gain_life, "lose" => :lose_life}, verb, "verb"), number(n), who}
        )

      match = Regex.run(~r/^(?:(#{@player}) )?gets? ((?:\{E\})+)$/, text) ->
        [_, who, energy] = match
        {who, ctx} = player(who, ctx)
        emit(ctx, {:get_energy, energy(energy), who})

      # Endurance: "up to one target player puts all the cards from their graveyard on the
      # bottom of their library in a random order".
      match =
          Regex.run(
            ~r/^(#{@player}) puts? all the cards from their graveyard on the bottom of their library in a random order$/,
            text
          ) ->
        {who, ctx} = player(Enum.at(match, 1), ctx)
        emit(ctx, {:graveyard_to_bottom, who})

      match = Regex.run(~r/^(#{@player}) reveals their hand$/, text) ->
        {who, ctx} = player(Enum.at(match, 1), ctx)
        emit(ctx, {:reveal_hand, who})

      # 701.17a: "sacrifice ~" (only its controller can).
      text in ["sacrifice ~", "sacrifice it"] ->
        {what, ctx} = object(String.replace_prefix(text, "sacrifice ", ""), ctx)
        emit(ctx, {:sacrifice, what})

      # 701.17a: a player sacrifices permanents of their choice.
      match =
          Regex.run(
            ~r/^(#{@player}|each player) sacrifices? #{@number} (nontoken )?(creature|permanent)s?(?: of their choice)?$/,
            text
          ) ->
        [_, who, n, nontoken, kind] = match
        kind = if nontoken == "", do: String.to_existing_atom(kind), else: :"nontoken_#{kind}"

        if who == "each player" do
          emit(ctx, {:sacrifice_each, number(n), kind})
        else
          {who, ctx} = player(who, ctx)
          emit(ctx, {:sacrifice_n, number(n), kind, who})
        end

      # 701.50a: connive.
      match = Regex.run(~r/^(#{@object}) connives$/, text) ->
        {what, ctx} = object(Enum.at(match, 1), ctx)
        emit(ctx, {:connive, what})

      match = Regex.run(~r/^(scry|surveil) (\d+)$/, text) ->
        [_, verb, n] = match

        emit(
          ctx,
          {known(%{"scry" => :scry, "surveil" => :surveil}, verb, "verb"), String.to_integer(n),
           :you}
        )

      match =
          Regex.run(
            ~r/^(#{@object}) (?:each )?gets? ([+-]\d+|\+X)\/([+-]\d+|\+X) until end of turn$/,
            text
          ) ->
        [_, what, power, toughness] = match
        {what, ctx} = object(what, ctx)
        emit(ctx, {:pump, signed(power), signed(toughness), what})

      match =
          Regex.run(
            ~r/^(#{@object}) gets? ([+-]\d+)\/([+-]\d+) and gains (#{@keyword}(?: and #{@keyword})*) until end of turn$/,
            text
          ) ->
        [_, what, power, toughness, keywords] = match
        {what, ctx} = object(what, ctx)
        keywords = for k <- String.split(keywords, " and "), do: @keyword_atoms[k]

        ctx
        |> emit({:pump, String.to_integer(power), String.to_integer(toughness), what})
        |> emit({:grant, keywords, what})

      match =
          Regex.run(
            ~r/^(#{@object}) gains? (#{@keyword}(?: and #{@keyword})*) until end of turn$/,
            text
          ) ->
        [_, what, keywords] = match
        {what, ctx} = object(what, ctx)
        keywords = for k <- String.split(keywords, " and "), do: @keyword_atoms[k]
        emit(ctx, {:grant, keywords, what})

      match =
          Regex.run(
            ~r/^counter (#{@object}) unless (?:its controller pays|they pay) ((?:\{(?:\d+|X)\})+)$/,
            text
          ) ->
        [_, what, cost] = match
        {what, ctx} = object(what, ctx)
        emit(ctx, {:counter_unless_pays, mana_cost(cost), what})

      # 701.14a: fight.
      match = Regex.run(~r/^(#{@object}) fights (#{@object})$/, text) ->
        [_, a, b] = match
        {a, ctx} = object(a, ctx)
        {b, ctx} = object(b, ctx)
        emit(ctx, {:fight, a, b})

      # "Exile target creature you control, then return it to the battlefield": a new
      # object (400.7), which enters again.
      # "... then return those cards to the battlefield under your control" (Ghostly
      # Flicker): each of them, under the control of the spell's controller (`:flicker`).
      # 603.7: "... at the beginning of the next end step", a delayed triggered ability that
      # returns it then (`:blink_at_end`, under its owner's control).
      (match =
         Regex.run(
           ~r/^return (it|that card|those cards) to the battlefield under (its owner's|their owners'|your) control( at the beginning of the next end step)?$/,
           text
         )) && match?([{:exile, _} | _], Enum.reverse(ctx.effects)) ->
        [_, those, whose | later] = match

        kind =
          case {whose, later} do
            {"your", []} -> :flicker
            {_, []} -> :blink
            {"your", _} -> throw({:unsupported, text})
            _ -> :blink_at_end
          end

        n = if those == "those cards", do: length(ctx.targets), else: 1
        {kept, exiled} = Enum.split(ctx.effects, -n)

        unless Enum.all?(exiled, &match?({:exile, i} when is_integer(i), &1)),
          do: throw({:unsupported, text})

        %{ctx | effects: kept ++ for({:exile, i} <- exiled, do: {kind, i})}

      # 613.1d: "~ becomes a 2/2 Golem artifact creature until end of turn", "until end of
      # turn, ~ becomes a Dragon with base power and toughness 4/4, flying, and haste".
      match =
          Regex.run(~r/^(#{@object}) becomes (.+) until end of turn$/, text) ||
            Regex.run(~r/^until end of turn, (#{@object}) becomes (.+)$/, text) ->
        [_, what, becomes] = match
        {what, ctx} = object(what, ctx)
        emit(ctx, {:become, becomes(becomes), what})

      # 613.1b: "gain control of target creature until end of turn".
      match = Regex.run(~r/^gain control of (#{@object}) until end of turn$/, text) ->
        {what, ctx} = object(Enum.at(match, 1), ctx)
        emit(ctx, {:gain_control, what})

      # 701.35a: detain.
      match = Regex.run(~r/^detain (#{@object})$/, text) ->
        {what, ctx} = object(Enum.at(match, 1), ctx)
        emit(ctx, {:detain, what})

      # 701.19: regenerate.
      match = Regex.run(~r/^regenerate (#{@object})$/, text) ->
        {what, ctx} = object(Enum.at(match, 1), ctx)
        emit(ctx, {:regenerate, what})

      # A card put into a graveyard, returned to the battlefield ("when this dies, return it
      # to the battlefield tapped under its owner's control with a +1/+1 counter on it").
      match =
          ctx.it in [:source_card, :enchanted_card] &&
            Regex.run(
              ~r/^return (?:it|that card) to the battlefield( tapped)? under its owner's control(?: with an? (\S+) counter on it)?$/,
              text
            ) ->
        [_ | rest] = match

        counters =
          case rest do
            [_, kind] -> %{counter_kind(kind) => 1}
            _ -> %{}
          end

        tapped = match?([" tapped" | _], rest)
        emit(ctx, {:return_card, ctx.it, %{tapped: tapped, counters: counters}})

      # "The owner of target attacking creature puts it on their choice of the top or bottom
      # of their library."
      match =
          Regex.run(
            ~r/^the owner of (#{@up_to}|#{@target}) puts it on their choice of the top or bottom of their library$/,
            text
          ) ->
        {what, ctx} = object(Enum.at(match, 1), ctx)
        emit(ctx, {:top_or_bottom, what})

      # The card put into a graveyard, to the bottom of its owner's library ("when this dies,
      # put it on the bottom of its owner's library").
      ctx.it in [:source_card, :enchanted_card] and
          text == "put it on the bottom of its owner's library" ->
        emit(ctx, {:card_to_bottom, ctx.it})

      # Prevention (615): "Prevent all combat damage that would be dealt to and dealt by ~
      # this turn."
      text == "prevent all damage that sources of the color of your choice would deal this turn" ->
        colours = for c <- ~w(W U B R G)a, do: {:colour, c}
        emit(ctx, {:choose_quality, colours, {:prevent_from, :chosen}})

      text == "prevent all combat damage that would be dealt to and dealt by ~ this turn" ->
        emit(ctx, {:grant, [:no_combat_damage], :source})

      # A triggered ability gained until end of turn ("target creature gains 'When this
      # creature dies, ...'").
      match = Regex.run(~r/^until end of turn, (#{@object}) gains «(\d+)»$/, text) ->
        [_, what, i] = match
        {what, ctx} = object(what, ctx)
        quoted = Enum.at(ctx.quotes, String.to_integer(i))

        case token_abilities(quoted) do
          %{triggers: [trigger]} -> emit(ctx, {:grant_trigger, trigger, what})
          _ -> throw({:unsupported, quoted})
        end

      # Damage to each creature and/or each player, not targeted.
      match =
          Regex.run(
            ~r/^~ deals #{@number} damage to (each creature and each player|each creature|each player)$/,
            text
          ) ->
        [_, n, each] = match

        each =
          known(
            %{
              "each creature and each player" => [:creatures, :players],
              "each creature" => [:creatures],
              "each player" => [:players]
            },
            each,
            "recipients"
          )

        emit(ctx, {:damage_each, number(n), each})

      # Protection from a quality chosen as it resolves (702.16).
      match =
          Regex.run(
            ~r/^(#{@object}) gains? protection from (artifacts or from )?the color of your choice until end of turn$/,
            text
          ) ->
        [_, what | artifacts] = match
        {what, ctx} = object(what, ctx)
        colours = for c <- ~w(W U B R G)a, do: {:colour, c}
        qualities = if artifacts in [[], [""]], do: colours, else: [:artifacts | colours]
        emit(ctx, {:choose_quality, qualities, {:grant, [{:protection, :chosen}], what}})

      match =
          Regex.run(
            ~r/^(#{@object}) can't be the target of spells or abilities your opponents control this turn$/,
            text
          ) ->
        {what, ctx} = object(Enum.at(match, 1), ctx)
        emit(ctx, {:shield_from_opponents, what})

      # Restrictions until end of turn, kept with its keywords (`Doppelgang.Combat`).
      match =
          Regex.run(
            ~r/^(#{@object}) (can't block|can't be blocked|can't be blocked except by creatures with (#{@keyword})) this turn$/,
            text
          ) ||
            Regex.run(
              ~r/^(#{@object}) can't be blocked this turn except by creatures with (#{@keyword})$/,
              text
            ) ->
        {what, ctx} = object(Enum.at(match, 1), ctx)

        restriction =
          case match do
            [_, _, "can't block"] -> :cant_block
            [_, _, "can't be blocked"] -> :unblockable
            [_, _, _, keyword] -> {:only_blocked_by, @keyword_atoms[keyword]}
            [_, _, keyword] -> {:only_blocked_by, @keyword_atoms[keyword]}
          end

        emit(ctx, {:grant, [restriction], what})

      match = Regex.run(~r/^(destroy|exile|tap|counter) (#{@object})$/, text) ->
        [_, verb, what] = match
        {what, ctx} = object(what, ctx)
        verbs = %{"destroy" => :destroy, "exile" => :exile, "tap" => :tap, "counter" => :counter}
        emit(ctx, {known(verbs, verb, "verb"), what})

      # Not targeted: the permanent is chosen as the ability resolves (608.2c).
      match =
          Regex.run(
            ~r/^return an? (land|permanent|(\w+) or (\w+) creature) you control to its owner's hand$/,
            text
          ) ->
        requirement =
          case match do
            [_, "land"] -> {:permanent, [{:types, [:land]}, {:controller, :you}]}
            [_, "permanent"] -> {:permanent, [{:controller, :you}]}
            [_, _, a, b] -> {:creature, [{:colours, [colour(a), colour(b)]}, {:controller, :you}]}
          end

        emit(ctx, {:return_chosen, requirement})

      # A card from a graveyard put onto the battlefield ("put target creature card from a
      # graveyard onto the battlefield under your control").
      match =
          Regex.run(~r/^return (#{@target}) to the battlefield$/, text) ||
            Regex.run(~r/^put (#{@target}) onto the battlefield under your control$/, text) ->
        {what, ctx} = object(Enum.at(match, 1), ctx)
        emit(ctx, {:return_to_battlefield, what})

      # "(You may) return a creature or land card from your graveyard to your hand" (not
      # targeted: chosen as it resolves, or none).
      # "Return a non-Avatar creature card or a planeswalker card from your graveyard".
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

      text == "put a land card from your hand onto the battlefield" ->
        emit(ctx, {:put_from_hand, :land})

      # Endwalker: "put two cards from your hand on top of your library in any order".
      match =
          Regex.run(
            ~r/^put #{@number} cards from your hand on top of your library in any order$/,
            text
          ) ->
        emit(ctx, {:put_back, number(Enum.at(match, 1))})

      match = Regex.run(~r/^put (#{@object}) on top of (?:its owner's|your) library$/, text) ->
        {what, ctx} = object(Enum.at(match, 1), ctx)
        emit(ctx, {:put_on_library, what})

      # "Return X target creature cards from your graveyard to your hand": X targets, chosen
      # once X is (`{:x_times, requirement}`), each returned.
      match =
          ctx.targets == [] &&
            Regex.run(~r/^return X target creature cards from your graveyard to your hand$/, text) ->
        _ = match
        ctx = %{ctx | targets: [{:x_times, :creature_card_in_your_graveyard}]}
        emit(ctx, {:return_to_hand, {:each_from, 0}})

      # 601.2d: "~ deals X damage divided as you choose among any number of targets".
      ctx.targets == [] &&
          text == "~ deals X damage divided as you choose among any number of targets" ->
        ctx = %{ctx | targets: [{:divided, :any}]}
        emit(ctx, {:damage, :divided, {:each_from, 0}})

      # Gray Merchant: "you gain life equal to the life lost this way", after "each opponent
      # loses X life". With two players that's X: a player always loses all of it (119.3;
      # no card here stops life loss).
      text == "you gain life equal to the life lost this way" ->
        case List.last(ctx.effects) do
          {:lose_life, n, :each_opponent} -> emit(ctx, {:gain_life, n, :you})
          _ -> throw({:unsupported, text})
        end

      match = Regex.run(~r/^return (#{@object}) to (?:its owner's|your) hand$/, text) ->
        {what, ctx} = object(Enum.at(match, 1), ctx)
        emit(ctx, {:return_to_hand, what})

      # 701.3a: attaching an Equipment to the token just created.
      ctx.token && text == "attach ~ to it" ->
        emit(ctx, {:attach_to_token})

      # Fireslinger: "deals 1 damage to any target and 1 damage to you".
      match =
          Regex.run(
            ~r/^~ deals (#{@number_word}) damage to (#{@object}) and (#{@number_word}) damage to you$/,
            text
          ) ->
        [_, n, to, m] = match
        {to, ctx} = object(to, ctx)
        ctx |> emit({:damage, number(n), to}) |> emit({:damage, number(m), :you})

      # 610.3: exiled until the source leaves the battlefield.
      match = Regex.run(~r/^exile (#{@object}) until ~ leaves the battlefield$/, text) ->
        {what, ctx} = object(Enum.at(match, 1), ctx)
        emit(ctx, {:exile_until, what})

      text == "return the exiled card to the battlefield under its owner's control" ->
        emit(ctx, {:return_exiled})

      # 701.13a: mill.
      match = Regex.run(~r/^(?:(#{@player}) )?mills? #{@number} cards?$/, text) ->
        [_, who, n] = match
        {who, ctx} = player(who, ctx)
        emit(ctx, {:mill, number(n), who})

      # 106.4: mana added by a triggered ability that isn't a mana ability.
      match = Regex.run(~r/^add ((?:\{[WUBRGC]\})+)$/, text) ->
        emit(ctx, {:add_mana, mana_cost(Enum.at(match, 1)) |> Enum.frequencies()})

      match = Regex.run(~r/^untap up to #{@number} lands$/, text) ->
        emit(ctx, {:untap_lands, number(Enum.at(match, 1))})

      match =
          Regex.run(
            ~r/^creatures (#{@player}) controls? get ([+-]\d+)\/([+-]\d+) until end of turn$/,
            text
          ) ->
        [_, who, power, toughness] = match
        {who, ctx} = player(who, ctx)
        emit(ctx, {:pump_each, String.to_integer(power), String.to_integer(toughness), who})

      # 701.8a: "destroy all non-Giant creatures": each such permanent, at once (608.2c).
      match = Regex.run(~r/^destroy all ([\w -]+?)s$/, text) ->
        emit(ctx, {:destroy_all, requirement("target " <> Enum.at(match, 1))})

      # 701.26a: "tap all lands your opponents control": each such permanent.
      match = Regex.run(~r/^tap all ([\w -]+?)s( you control| your opponents control)?$/, text) ->
        [noun | whose] = tl(match)
        whose = if whose == [" your opponents control"], do: " an opponent controls", else: whose
        emit(ctx, {:tap_all, requirement("target #{noun}#{whose}")})

      # Two targets with the same requirement ("exile two target nonartifact creatures").
      match = Regex.run(~r/^(destroy|exile) two (target [a-z, ]+?)s$/, text) ->
        [_, verb, what] = match
        {a, ctx} = object(what, ctx)
        {b, ctx} = object(what, ctx)
        verb = known(%{"destroy" => :destroy, "exile" => :exile}, verb, "verb")
        ctx |> emit({verb, a}) |> emit({verb, b})

      # 724.1: the monarch.
      text == "you become the monarch" ->
        emit(ctx, {:become_monarch})

      # 701.46a: adapt.
      match = Regex.run(~r/^adapt (\d+)$/, text) ->
        emit(ctx, {:adapt, String.to_integer(Enum.at(match, 1))})

      # 701.26b: untap.
      match = Regex.run(~r/^untap (#{@object})$/, text) ->
        {what, ctx} = object(Enum.at(match, 1), ctx)
        emit(ctx, {:untap, what})

      # "Humans you control gain haste until end of turn".
      match =
          Regex.run(
            ~r/^(\w+)s you control gain (#{@keyword}(?: and #{@keyword})*) until end of turn$/,
            text
          ) ->
        [_, noun, keywords] = match
        keywords = for k <- String.split(keywords, " and "), do: @keyword_atoms[k]

        if noun == "creature",
          do: emit(ctx, {:pump_all, 0, 0, keywords}),
          else: emit(ctx, {:pump_subtype, known(@subtypes, noun, "subtype"), 0, 0, keywords})

      # 611.2c: only the creatures on the battlefield as it resolves.
      match =
          Regex.run(
            ~r/^creatures you control get ([+-]\d+)\/([+-]\d+)(?: and gain (#{@keyword}(?: and #{@keyword})*))? until end of turn$/,
            text
          ) ->
        [_, power, toughness | keywords] = match

        keywords =
          for k <- keywords, k != "", k <- String.split(k, " and "), do: @keyword_atoms[k]

        emit(ctx, {:pump_all, String.to_integer(power), String.to_integer(toughness), keywords})

      # 122.8: "remove a -1/-1 counter from ~" (as many as there are, up to that many).
      match = Regex.run(~r/^remove #{@number} (\S+) counters? from (#{@object})$/, text) ->
        [_, n, kind, what] = match
        {what, ctx} = object(what, ctx)
        emit(ctx, {:remove_counters, counter_kind(kind), number(n), what})

      # 122.1d: a stun counter.
      match = Regex.run(~r/^put an? stun counter on (#{@object})$/, text) ->
        {what, ctx} = object(Enum.at(match, 1), ctx)
        emit(ctx, {:put_counters, :stun, 1, what})

      match =
          Regex.run(
            ~r/^(#{@object}) doesn't untap during its controller's next untap step$/,
            text
          ) ->
        {what, ctx} = object(Enum.at(match, 1), ctx)
        emit(ctx, {:skip_untap, what})

      match = Regex.run(~r/^put #{@number} ([+-]1\/[+-]1) counters? on (#{@object})$/, text) ->
        [_, n, kind, what] = match
        {what, ctx} = object(what, ctx)
        emit(ctx, {:put_counters, counter_kind(kind), number(n), what})

      # Support N (on a permanent): "put a +1/+1 counter on each of up to N other target
      # creatures".
      match = Regex.run(~r/^support #{@number}$/, text) ->
        n = Enum.at(match, 1)
        clause("put a +1/+1 counter on each of up to #{n} other target creatures", ctx)

      # 701.47a: amass [subtype] N, making the Army first if there's none.
      match = Regex.run(~r/^amass (\w+?)s? (\d+)$/, text) ->
        [_, type, n] = match
        army = "create a 0/0 black #{type} Army creature token"
        made = clause(army, %{ctx | effects: []})
        subtype = known(@subtypes, String.downcase(type), "subtype")
        emit(%{ctx | tokens: made.tokens}, {:amass, subtype, String.to_integer(n), made.token})

      # 701.44a: explore.
      match = Regex.run(~r/^(#{@object}) explores$/, text) ->
        {what, ctx} = object(Enum.at(match, 1), ctx)
        emit(ctx, {:explore, what})

      # Endure N: N +1/+1 counters on it, or an N/N white Spirit creature token.
      match = Regex.run(~r/^(#{@object}) endures (\d+)$/, text) ->
        [_, what, n] = match
        {what, ctx} = object(what, ctx)
        made = clause("create a #{n}/#{n} white Spirit creature token", %{ctx | effects: []})

        emit(
          %{ctx | tokens: made.tokens},
          {:endure, String.to_integer(n), what, made.token}
        )

      # 701.27a: proliferate.
      text == "proliferate" ->
        emit(ctx, {:proliferate})

      # Keyword counters (122.1b): "a +1/+1 counter and a trample counter", "a flying
      # counter, a deathtouch counter, and a lifelink counter".
      match =
          Regex.run(
            ~r/^put (an? \S+ counter(?:(?:,| and|, and) an? \S+ counter)+) on (#{@object})$/,
            text
          ) ->
        [_, kinds, what] = match
        {what, ctx} = object(what, ctx)

        for [_, kind] <- Regex.scan(~r/an? (\S+) counter/, kinds), reduce: ctx do
          ctx ->
            kind = @keyword_atoms[kind] || counter_kind(kind)
            emit(ctx, {:put_counters, kind, 1, what})
        end

      match = Regex.run(~r/^choose (#{@target})$/, text) ->
        {_, ctx} = object(Enum.at(match, 1), ctx)
        ctx

      # "Create a 2/2 green Spider creature token with reach for each counter on ~": that
      # many, counted as it resolves (or as ~ last existed, 608.2h). "Create a 2/2 green Wolf
      # creature token that's tapped and attacking for each creature card in your graveyard".
      match =
          Regex.run(
            ~r/^create an? (.+? token(?: with .+?| that's tapped and attacking)?) for each (counter on ~|\w+ card in your graveyard)$/,
            text
          ) ->
        [_, tokens, per_each] = match

        amount =
          if per_each == "counter on ~",
            do: {:source_counters, :any},
            else: amount("the number of #{String.replace(per_each, "card", "cards")}")

        inner = clause("create X " <> tokens, %{ctx | effects: []})
        %{inner | effects: ctx.effects ++ replace_x(inner.effects, amount)}

      # "create X tapped 1/1 green Squirrel creature tokens": they enter tapped.
      match = Regex.run(~r/^create #{@number} tapped (.+)$/, text) ->
        [_, n, rest] = match
        ctx = clause("create #{n} #{rest}", ctx)
        {:create_tokens, n, name} = List.last(ctx.effects)
        %{ctx | effects: List.replace_at(ctx.effects, -1, {:create_tapped_tokens, n, name})}

      # "Create a number of 1/1 red Goblin creature tokens equal to ~'s power": X tokens,
      # X worked out as it resolves.
      match = Regex.run(~r/^create a number of (.+) equal to (.+)$/, text) ->
        [_, tokens, amount] = match
        made = clause("create X #{tokens}", %{ctx | effects: []})
        %{made | effects: ctx.effects ++ replace_x(made.effects, amount(amount))}

      # 506.3: "create two 1/1 white Soldier creature tokens that are tapped and attacking":
      # attacking, though never declared as attackers.
      match = Regex.run(~r/^create (.+) (?:that are|that's) tapped and attacking$/, text) ->
        ctx = clause("create #{Enum.at(match, 1)}", ctx)
        {:create_tokens, n, name} = List.last(ctx.effects)
        %{ctx | effects: List.replace_at(ctx.effects, -1, {:create_attacking_tokens, n, name})}

      match =
          Regex.run(
            ~r/^create #{@number} (\d+)\/(\d+) ([a-z, ]+?) ([A-Z][\w ]*?) ((?:artifact |enchantment )?creature) tokens?(?: with (#{@keyword}(?: and #{@keyword})*|«\d+»))?$/,
            text
          ) ->
        create_tokens(match, ctx)

      # "create a 3/3 ... token with deathtouch and a 3/3 ... token with lifelink": each.
      match = Regex.run(~r/^create (.+? tokens?(?: with .+?)?) and (an? \d+\/\d+ .+)$/, text) ->
        [_, first, second] = match
        clause("create " <> second, clause("create " <> first, ctx))

      # 111.10: predefined tokens; 701.16a: investigating creates a Clue.
      match = Regex.run(~r/^create #{@number} (\w+) tokens?$/, text) ->
        [_, n, name] = match
        predefined(name, number(n), ctx)

      # 701.28a: "then transform this creature".
      text == "transform ~" ->
        emit(ctx, {:transform})

      text == "investigate" ->
        predefined("Clue", 1, ctx)

      # A quoted ability for the token just created ("It has ...").
      match = ctx.token && Regex.run(~r/^it has «(\d+)»$/, text) ->
        quoted = Enum.at(ctx.quotes, String.to_integer(Enum.at(match, 1)))
        tokens = Map.update!(ctx.tokens, ctx.token, &Map.merge(&1, token_abilities(quoted)))
        %{ctx | tokens: tokens}

      true ->
        throw({:unsupported, text})
    end
  end

  # 111.4: a token's name is its subtypes plus "Token"; here, just its subtypes.
  defp create_tokens([_, n, power, toughness, colours, subtypes, types | keywords], ctx) do
    colours =
      for c <- String.split(colours, ~r/,? and |, /),
          c != "colorless",
          do: Map.get(@colours, c) || throw({:unsupported, c})

    {quoted, keywords} = Enum.split_with(keywords, &String.starts_with?(&1, "«"))

    keywords =
      for k <- keywords, k != "", k <- String.split(k, " and "), do: @keyword_atoms[k]

    abilities =
      for "«" <> rest <- quoted, reduce: %{} do
        acc ->
          i = rest |> String.trim_trailing("»") |> String.to_integer()
          Map.merge(acc, token_abilities(Enum.at(ctx.quotes, i)))
      end

    token =
      %{
        types: types |> String.split(" ") |> Enum.map(&known(@types, &1, "card type")),
        subtypes: subtypes(subtypes),
        colours: colours,
        power: String.to_integer(power),
        toughness: String.to_integer(toughness)
      }
      |> then(&if keywords == [], do: &1, else: Map.put(&1, :keywords, keywords))
      |> Map.merge(abilities)

    # Two different tokens with the same subtypes on one card (Wurmcoil Engine's) are told
    # apart by their keywords.
    name =
      case ctx.tokens do
        %{^subtypes => other} when other != token ->
          Enum.join([subtypes, "with" | Enum.map(keywords, &Atom.to_string/1)], " ")

        _ ->
          subtypes
      end

    ctx = %{ctx | tokens: Map.put(ctx.tokens, name, token), token: name}
    emit(ctx, {:create_tokens, number(n), name})
  end

  # A quoted ability, read as a line of the token's rules text ("this token" is `~`).
  defp token_abilities(text) do
    {card, [], %{}} = line(normalise(text, "\u0000"), false, {%{}, [], %{}})
    card
  end

  # 111.10: predefined tokens, as if they were cards.
  @predefined %{
    "Treasure" =>
      "Treasure\nArtifact — Treasure\n{T}, Sacrifice this artifact: Add one mana of any color.",
    "Clue" => "Clue\nArtifact — Clue\n{2}, Sacrifice this artifact: Draw a card.",
    "Food" => "Food\nArtifact — Food\n{2}, {T}, Sacrifice this artifact: You gain 3 life.",
    "Blood" =>
      "Blood\nArtifact — Blood\n{1}, {T}, Discard a card, Sacrifice this artifact: Draw a card.",
    "Map" =>
      "Map\nArtifact — Map\n{1}, {T}, Sacrifice this artifact: Target creature you control explores. Activate only as a sorcery."
  }

  defp predefined(name, n, ctx) do
    text = Map.get(@predefined, name) || throw({:unsupported, "#{name} token"})
    {:ok, token, %{}} = parse(text)
    token = token |> Map.drop([:name, :mana_cost]) |> Map.put(:colours, [])
    ctx = %{ctx | tokens: Map.put(ctx.tokens, name, token), token: name}
    emit(ctx, {:create_tokens, n, name})
  end

  defp colour(word), do: known(@colours, word, "colour")

  defp energy(symbols), do: length(Regex.scan(~r/\{E\}/, symbols))

  # An effect on several targets ("each of up to two target creatures", `{:each, [index]}`)
  # is one effect for each. (`{:each, index}`, X targets with the one requirement, stays.)
  defp emit(ctx, effect) do
    case Enum.find(Tuple.to_list(effect), &match?({:each, [_ | _]}, &1)) do
      nil ->
        %{ctx | effects: ctx.effects ++ [effect]}

      {:each, indices} = each ->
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

  # 107.3: X, the value chosen as it was cast, unless "where X is ..." says otherwise.
  defp number("X"), do: {:amount, :x}
  defp number(text), do: Map.get_lazy(@numbers, text, fn -> String.to_integer(text) end)

  # "+2", "-1", "+X".
  defp signed("+X"), do: {:amount, :x}
  defp signed(text), do: String.to_integer(text)

  # The player an effect acts on, as `who` in an effect: :you, :each_opponent or the index
  # of a target. With no subject, the sentence's subject so far.
  defp player("", ctx), do: {ctx.subject, ctx}
  defp player("you", ctx), do: {:you, %{ctx | subject: :you}}
  defp player("each opponent", ctx), do: {:each_opponent, %{ctx | subject: :each_opponent}}

  defp player("each player who controls a permanent named ~", ctx),
    do: {:each_controlling_same_name, %{ctx | subject: :each_controlling_same_name}}

  defp player("that player or that planeswalker's controller", ctx),
    do: player("that player", ctx)

  defp player("up to one target player", ctx) do
    i = length(ctx.targets)
    {i, %{ctx | targets: ctx.targets ++ [{:up_to, :player}], subject: i, player: i, it: i}}
  end

  defp player("that player", %{player: nil}), do: throw({:unsupported, "that player"})
  defp player("that player", ctx), do: {ctx.player, %{ctx | subject: ctx.player}}

  defp player(phrase, ctx) do
    {i, ctx} = target(phrase, ctx)
    {i, %{ctx | subject: i, player: i}}
  end

  # Which creatures `@each_creature` means, as a requirement (`Doppelgang.Target`), read as
  # a target would be ("other" being other than the source).
  defp each_creature(text) do
    phrase =
      text
      |> String.replace("each creature other than ~", "each other creature")
      |> String.replace(~r/^(?:each|all) /, "")
      |> String.replace("creatures", "creature")
      |> String.replace_suffix(" your opponents control", " an opponent controls")

    case phrase do
      "other " <> rest -> requirement("another target " <> rest)
      _ -> requirement("target " <> phrase)
    end
  end

  # The object an effect acts on: the index of a target, or :source for the ability's own
  # permanent ("it" with nothing targeted yet).
  defp object(phrase, ctx) when phrase in ["it", "that permanent", "that creature", "that card"],
    do: {ctx.it || :source, ctx}

  defp object("~", ctx), do: {:source, ctx}

  # What the Aura or Equipment that's the source is attached to (not targeted).
  defp object(phrase, ctx)
       when phrase in ["enchanted creature", "enchanted permanent", "equipped creature"],
       do: {:attached, ctx}

  # "Up to one target creature": a target that may be left unchosen (601.2c, 115.1d).
  # "Up to two target creatures": a target for each, each of which may be left out (601.2c),
  # as `{:each, [index]}` (see `emit/2`).
  defp object(phrase, ctx) do
    up_to = Regex.run(~r/^(?:each of )?up to #{@number} (other )?(target .+)$/, phrase)
    exactly = Regex.run(~r/^(two|three) ()(target .+)$/, phrase)

    case up_to || exactly do
      [_, n, other, target] ->
        target =
          String.replace(target, ~r/\b(creature|artifact|land|permanent|card|player)s\b/, "\\1")

        target = if other == "", do: target, else: "another " <> target
        n = number(n)
        i = length(ctx.targets)
        indices = Enum.to_list(i..(i + n - 1))
        requirement = if up_to, do: {:up_to, requirement(target)}, else: requirement(target)

        ctx = %{
          ctx
          | targets: ctx.targets ++ List.duplicate(requirement, n),
            it: List.last(indices)
        }

        {if(n == 1, do: i, else: {:each, indices}), ctx}

      nil ->
        target(phrase, ctx)
    end
  end

  defp target(phrase, ctx) do
    i = length(ctx.targets)
    ctx = %{ctx | targets: ctx.targets ++ [requirement(phrase)], it: i}
    {i, if(requirement(phrase) in [:player, :opponent], do: %{ctx | player: i}, else: ctx)}
  end

  defp requirement("any target"), do: :any

  # "[another] target [adjectives] [nouns] [suffixes]": the nouns say what kind of thing
  # (a permanent of some types, a player, a spell, a card in a graveyard), the adjectives
  # and suffixes filter it.
  # "target creature spell or planeswalker spell".
  defp requirement(phrase) do
    case Regex.run(~r/^target (\w+) spell or (\w+) spell$/, phrase) do
      [_ | types] ->
        known = Map.put(@types, "planeswalker", :planeswalker)
        {:spell, [{:types, Enum.map(types, &known(known, &1, "card type"))}]}

      nil ->
        requirement_phrase(phrase)
    end
  end

  defp requirement_phrase(phrase) do
    case Regex.run(
           ~r/^(another )?target ((?:(?:attacking or blocking|non-?\w+|tapped|untapped|attacking|blocking|modified|white|blue|black|red|green),? )*)(.+?)((?:#{@target_suffix})*)$/,
           phrase
         ) do
      [_, another, adjectives, nouns | suffixes] ->
        filters =
          if(another == "", do: [], else: [:another]) ++
            adjectives(adjectives) ++ suffixes(Enum.join(suffixes))

        kind(
          nouns
          |> String.replace(~r/,? or planeswalker/, "")
          |> String.split(~r/,? (?:and\/)?or |, /),
          filters
        )

      nil ->
        throw({:unsupported, phrase})
    end
  end

  defp kind(["player"], []), do: :player
  defp kind(["opponent"], []), do: :opponent
  defp kind(["spell"], []), do: :spell
  defp kind(["spell", "ability"], []), do: :spell_or_ability
  defp kind(["spell", "activated ability", "triggered ability"], []), do: :spell_or_ability
  # 113.7: abilities on the stack, not spells ("target activated or triggered ability").
  defp kind(["activated", "triggered ability"], filters), do: {:ability, filters}
  defp kind(["spell"], filters), do: {:spell, filters}
  defp kind(["creature"], []), do: :creature
  defp kind(["creature"], filters), do: {:creature, filters}
  defp kind(["permanent"], filters), do: {:permanent, filters}

  defp kind(nouns, filters) do
    {last, types} = List.pop_at(nouns, -1)
    graveyard? = :from_your_graveyard in filters or :from_a_graveyard in filters
    yours? = :from_your_graveyard in filters
    card_types = fn types -> Enum.map(types, &known(@card_types, &1, "card type")) end

    case String.split(last, " ") do
      [type, "spell"] when filters == [] ->
        {:spell, [{:types, Enum.map(types ++ [type], &known(@types, &1, "card type"))}]}

      ["creature", "card"] when types == [] and filters == [:from_your_graveyard] ->
        :creature_card_in_your_graveyard

      [type, "card"] when filters == [:from_your_graveyard] ->
        {:card_in_your_graveyard, card_types.(types ++ [type])}

      [type, "card"] when yours? ->
        {:card_in_your_graveyard, card_types.(types ++ [type]), filters -- [:from_your_graveyard]}

      [type, "card"] when filters == [:from_a_graveyard] ->
        {:card_in_a_graveyard, card_types.(types ++ [type])}

      ["card"] when types == [] and filters == [:from_a_graveyard] ->
        {:card_in_a_graveyard, :any}

      # "target non-Dragon creature card from a graveyard".
      [type, "card"] when graveyard? and not yours? ->
        limits = List.delete(filters, :from_a_graveyard)

        unless Enum.all?(limits, &match?({:not_subtype, _}, &1)),
          do: throw({:unsupported, "target " <> Enum.join(nouns, " or ")})

        {:card_in_a_graveyard, card_types.(types ++ [type]), limits}

      # "target creature card with mana value 2 or less from your graveyard".
      [type, "card"] when graveyard? ->
        limits = List.delete(filters, :from_your_graveyard)

        unless Enum.all?(limits, &match?({:max_mana_value, _}, &1)),
          do: throw({:unsupported, "target " <> Enum.join(nouns, " or ")})

        {:card_in_your_graveyard, Enum.map(types ++ [type], &known(@types, &1, "card type")),
         limits}

      # "Target artifact creature": a creature that's also of that type.
      [type, "creature"] when types == [] and not graveyard? ->
        {:creature, [{:types, [known(@types, type, "card type")]} | filters]}

      # A basic land type ("target Forest"), 305.6.
      [type] when types == [] and type in ~w(Plains Island Swamp Mountain Forest) ->
        {:permanent, [{:subtype, land_type(type)} | filters]}

      # A creature type with a capital ("an Eldrazi"), 205.3m.
      [<<first, _::binary>> = type] when types == [] and first in ?A..?Z ->
        {:permanent, [{:subtype, known(@subtypes, String.downcase(type), "subtype")} | filters]}

      [type] when not graveyard? ->
        types = Enum.map(types ++ [type], &known(@types, &1, "card type"))
        {:permanent, [{:types, types} | filters]}

      _ ->
        throw({:unsupported, "target " <> Enum.join(nouns, " or ")})
    end
  end

  defp adjectives(text) do
    if String.starts_with?(text, "attacking or blocking "),
      do: [
        :attacking_or_blocking
        | adjectives(String.replace_prefix(text, "attacking or blocking ", ""))
      ],
      else: text |> String.split([" ", ","], trim: true) |> Enum.map(&prefix/1)
  end

  defp suffixes(""), do: []

  defp suffixes(text) do
    for [suffix] <- Regex.scan(~r/#{@target_suffix}/, text) do
      case String.trim(suffix) do
        "from your graveyard" -> :from_your_graveyard
        "from a graveyard" -> :from_a_graveyard
        "from graveyards" -> :from_a_graveyard
        "an opponent controls" -> {:controller, :opponent}
        "you control" -> {:controller, :you}
        # With two players, "you don't control" is the same as "an opponent controls", and
        # the defending player is the opponent.
        "you don't control" -> {:controller, :opponent}
        "defending player controls" -> {:controller, :opponent}
        "without flying" -> {:without, :flying}
        "with mana value X" -> {:mana_value, :x}
        "with " <> limit -> limit(limit)
      end
    end
  end

  defp limit(text) do
    [_, what, n, bound] = Regex.run(~r/^(.+) (\d+) or (less|greater)$/, text)
    n = String.to_integer(n)

    case {what, bound} do
      {"total power and toughness", "less"} -> {:max_total_power_toughness, n}
      {"power", "less"} -> {:max_power, n}
      {"power", "greater"} -> {:min_power, n}
      {"mana value", "less"} -> {:max_mana_value, n}
    end
  end

  defp prefix("tapped"), do: :tapped
  defp prefix("untapped"), do: :untapped
  defp prefix("attacking"), do: :attacking
  defp prefix("blocking"), do: :blocking
  defp prefix("modified"), do: :modified
  defp prefix(colour) when is_map_key(@colours, colour), do: {:colours, [@colours[colour]]}

  defp prefix("nontoken"), do: :nontoken

  # "non-Giant" (205.3).
  defp prefix("non-" <> subtype),
    do: {:not_subtype, known(@subtypes, String.downcase(subtype), "subtype")}

  defp prefix("non" <> word) do
    cond do
      colour = @colours[word] -> {:not_colour, colour}
      supertype = @supertypes[word] -> {:not_supertype, supertype}
      true -> {:not_type, known(@types, word, "card type")}
    end
  end
end
