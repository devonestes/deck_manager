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
    "decayed"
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
                 arcane clue food blood treasure spawn scion aura equipment germ glimmer rebel
                 angel ape army artificer assassin bear beast berserker bird boar brushwagg cat
                 citizen cleric construct crab dauthi detective devil dinosaur dog drake drone
                 druid dryad eldrazi elemental elephant elf faerie fish flagbearer fox frog giant
                 goblin golem gorgon gremlin harpy horror horse human hydra illusion imp insect
                 jackal jellyfish kavu kithkin knight kor leech lizard merfolk monk monkey mutant
                 myr nightmare ninja noble nomad ooze otter peasant pegasus phyrexian pirate plant
                 ranger rat rhino robot rogue samurai satyr scarecrow scout serpent servo shade
                 shaman shark snake soldier soltari sorcerer specter spider spirit squirrel thrull tiefling
                 toy turtle vampire varmint vedalken wall warrior whale wizard wolf wolverine
                 wurm zombie)a,
              &{Atom.to_string(&1), &1}
            )

  # "target ..." as printed: what's targeted (115), see `Doppelgang.Target`. This only
  # finds where the phrase ends; `requirement/1` reads it, word by word.
  @target_suffix "(?: from your graveyard| from a graveyard| from graveyards| an opponent controls| you control| you don't control" <>
                   "| with (?:total power and toughness|power|mana value) \\d+ or less| with mana value X| without flying)"
  @target "(?:any target|(?:another )?target [a-z, ]*?" <>
            "(?:creature|artifact|enchantment|land|permanent|player|opponent|spell|card|planeswalker|Plains|Island|Swamp|Mountain|Forest)" <>
            "#{@target_suffix}*)"
  # "Up to two target creatures", "each of up to two other target creatures": several
  # targets with one requirement, any of which may be left out (601.2c).
  @up_to "(?:(?:each of )?up to #{@number_word} (?:other )?target [a-z, ]*?" <>
           "(?:creature|permanent|card|player)s?#{@target_suffix}*)"
  # "Two target artifacts, creatures, and/or lands you control": that many targets with one
  # requirement.
  @n_targets "(?:(?:two|three) target [a-z, \/]*?" <>
               "(?:creature|artifact|land|permanent|card|player)s#{@target_suffix}*)"
  # An object an effect acts on: a target, or one already mentioned.
  @object "(?:#{@up_to}|#{@n_targets}|#{@target}|it|~|that permanent|that creature|enchanted creature|equipped creature)"
  # A player an effect acts on.
  @player "(?:you|each opponent|each player who controls a permanent named ~|that player|target player(?: or planeswalker)?|target opponent|that player or that planeswalker's controller)"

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
      |> Enum.map(&parse/1)

    case for {:error, name, text} <- results, do: "  #{name}: #{text}" do
      [] ->
        {cards, tokens} =
          Enum.map_reduce(
            for({:ok, card, tokens} <- results, do: {card, tokens}),
            %{},
            &merge_tokens/2
          )

        %{cards: Map.new(cards, &{&1.name, &1}), tokens: tokens}

      errors ->
        raise ArgumentError, "can't read the rules of:\n" <> Enum.join(errors, "\n")
    end
  end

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
    [head, type_line | lines] = text |> String.split("\n", trim: true) |> Enum.map(&String.trim/1)
    [_, name, cost] = Regex.run(~r/^(.*?)\s*((?:\{[^}]+\})*)$/, head)

    try do
      card = Map.merge(%{name: name, mana_cost: mana_cost(cost)}, type_line(type_line))
      spell? = Enum.any?(card.types, &(&1 in [:instant, :sorcery]))

      {card, spell_text, tokens} =
        lines
        |> Enum.map(&normalise(&1, name))
        |> Enum.reject(&(&1 == ""))
        |> Enum.reduce({card, [], %{}}, fn line, acc -> line(line, spell?, acc) end)

      {card, tokens} =
        if spell? do
          {spell, spell_tokens} = spell(spell_text)
          {Map.put(card, :spell, spell), Map.merge(tokens, spell_tokens)}
        else
          {card, tokens}
        end

      {:ok, Map.update(card, :abilities, intrinsic(card), &(intrinsic(card) ++ &1)), tokens}
    catch
      {:unsupported, text} -> {:error, name, text}
    end
  end

  # 700.2: a modal spell, "Choose one —" then a line for each mode ("• ..."). Each mode is
  # read on from the targets of those before it, so target indices are the spell's.
  defp spell(["Choose one " <> _ = choose | modes]) do
    max =
      case choose do
        "Choose one —" -> 1
        "Choose one or both —" -> 2
        _ -> throw({:unsupported, choose})
      end

    {modes, {targets, tokens}} =
      Enum.map_reduce(modes, {[], %{}}, fn
        "• " <> text, {targets, tokens} ->
          ctx = effect(text, targets)

          mode = %{
            targets: Enum.to_list(length(targets)..(length(ctx.targets) - 1)//1),
            effects: ctx.effects
          }

          {mode, {ctx.targets, Map.merge(tokens, ctx.tokens)}}

        line, _ ->
          throw({:unsupported, line})
      end)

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

  defp normalise(line, name) do
    line
    |> String.replace(~r/\s*\([^)]*\)/, "")
    |> String.replace(~r/^(• )?(?!Boast )[A-Z][\w' ]* — /, "\\1")
    |> String.replace(name, "~")
    |> String.replace(
      ~r/\b[Tt]his (creature|artifact|enchantment|land|spell|card|token|Aura|Equipment)\b/,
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
    [_, types, power, toughness | _] = Regex.run(~r/^(.+?)(?: (\d+)\/(\d+))?$/, line) ++ ["", ""]

    {main, sub} =
      case String.split(types, " — ") do
        [main, sub] -> {main, sub}
        [main] -> {main, ""}
      end

    {supertypes, types} = main |> words() |> Enum.split_with(&Map.has_key?(@supertypes, &1))

    pt =
      if power == "",
        do: %{},
        else: %{power: String.to_integer(power), toughness: String.to_integer(toughness)}

    Map.merge(pt, %{
      supertypes: Enum.map(supertypes, &known(@supertypes, &1, "supertype")),
      types: Enum.map(types, &known(@types, &1, "card type")),
      subtypes: subtypes(sub)
    })
  end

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

  defp line(line, spell?, {card, spell_text, tokens}) do
    cond do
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

      match = Regex.run(~r/^(\w+) and (\w+) spells you cast cost \{(\d+)\} less to cast\.$/, line) ->
        [_, a, b, n] = match
        types = for t <- [a, b], do: known(@types, String.downcase(t), "card type")

        {Map.put(card, :spell_cost_reduction, %{types: types, n: String.to_integer(n)}),
         spell_text, tokens}

      # 702.166a: bargain.
      line == "Bargain" ->
        {Map.put(card, :bargain, true), spell_text, tokens}

      # 601.2b: "As an additional cost to cast this spell, sacrifice a creature."
      match = Regex.run(~r/^As an additional cost to cast ~, sacrifice (an? .+)\.$/, line) ->
        {add(card, :additional_costs, [{:sacrifice_a, sacrifice_requirement(Enum.at(match, 1))}]),
         spell_text, tokens}

      # A restriction on the creature itself, kept with its keywords (`Doppelgang.Combat`).
      line in ["~ can't block.", "~ can't attack.", "~ can't attack or block."] ->
        restrictions =
          restrictions(line |> String.replace_prefix("~ ", "") |> String.trim_trailing("."))

        {Map.update(card, :keywords, restrictions, &(&1 ++ restrictions)), spell_text, tokens}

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

      # Mobilize N: "whenever this creature attacks, create N tapped and attacking 1/1 red
      # Warrior creature tokens. Sacrifice them at the beginning of the next end step."
      match = Regex.run(~r/^Mobilize (\d+)$/, line) ->
        made = effect("create a 1/1 red Warrior creature token")
        mobilize = {:mobilize, String.to_integer(Enum.at(match, 1)), made.token}

        {add(card, :triggers, [trigger(:attacks, [], [mobilize])]), spell_text,
         Map.merge(tokens, made.tokens)}

      # 702.142a: boast, an activated ability that can be activated only if the creature
      # attacked this turn, and only once each turn.
      match = Regex.run(~r/^Boast — ([^:]+): (.+)$/, line) ->
        [_, cost, text] = match
        {[ability], ability_tokens} = activated(cost(cost), text)
        ability = Map.merge(ability, %{boast: true, once_each_turn: true})
        {add(card, :abilities, [ability]), spell_text, Map.merge(tokens, ability_tokens)}

      # 702.21a: ward.
      match = Regex.run(~r/^Ward ((?:\{[^}]+\})+)$/, line) ->
        {Map.put(card, :ward, mana_cost(Enum.at(match, 1))), spell_text, tokens}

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

      match = Regex.run(~r/^(?:When|Whenever|At) (.+?), (.+)$/, line) ->
        [_, event, text] = match
        {condition, text} = intervening_if(text)
        # "That player" after "deals combat damage to a player" is the player dealt damage:
        # with two players, the opponent.
        ctx =
          if event == "~ deals combat damage to a player",
            do: effect(text, [], %{player: :each_opponent}),
            else: effect(text)

        triggers = for e <- events(event), do: trigger(e, ctx.targets, ctx.effects)

        triggers =
          if condition, do: Enum.map(triggers, &Map.put(&1, :if, condition)), else: triggers

        {add(card, :triggers, triggers), spell_text, Map.merge(tokens, ctx.tokens)}

      # 614.1c: a replacement effect on how it enters.
      line == "~ enters tapped." ->
        {Map.put(card, :enters_tapped, true), spell_text, tokens}

      match = Regex.run(~r/^~ enters with #{@number} \+1\/\+1 counters? on it\.$/, line) ->
        {Map.put(card, :enters_with, %{p1p1: number(Enum.at(match, 1))}), spell_text, tokens}

      match = Regex.run(~r/^~ enters tapped with #{@number} (\w+) counters on it\.$/, line) ->
        [_, n, kind] = match
        kind = known(%{"depletion" => :depletion}, kind, "counter")

        {Map.merge(card, %{enters_tapped: true, enters_with: %{kind => number(n)}}), spell_text,
         tokens}

      # "This land enters tapped unless you control three or more other Swamps."
      match =
          Regex.run(
            ~r/^~ enters tapped unless you control #{@number} or more other (\w+)s\.$/,
            line
          ) ->
        [_, n, type] = match
        type = land_type(type)
        {Map.put(card, :enters_tapped, {:unless_other, number(n), type}), spell_text, tokens}

      # 614.12: "As this enters, choose a color" (`Object.colour`).
      line in ["As ~ enters, choose a color.", "~ enters tapped. As it enters, choose a color."] ->
        card = Map.put(card, :choose_colour, true)

        card =
          if String.starts_with?(line, "~ enters tapped."),
            do: Map.put(card, :enters_tapped, true),
            else: card

        {card, spell_text, tokens}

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
      "exploit" => :exploit
    }

    if Enum.all?(words, &(&1 in @keywords or Map.has_key?(special, &1))),
      do: Enum.map(words, &(Map.get(@keyword_atoms, &1) || special[&1]))
  end

  defp trigger(event, targets, effects), do: %{when: event, targets: targets, effects: effects}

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
            {take, %{type: type, max_power: power}, :bottom, rest}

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

    case Regex.run(~r/^gets ([+-]\d+)\/([+-]\d+)(?: and has (.+))?$/, text) do
      [_, power, toughness | has] ->
        %{
          power: String.to_integer(power),
          toughness: String.to_integer(toughness),
          keywords: has_keywords(has)
        }

      nil ->
        case text do
          "has " <> has -> %{power: 0, toughness: 0, keywords: has_keywords([has])}
          _ -> %{power: 0, toughness: 0, keywords: restrictions(text)}
        end
    end
  end

  defp has_keywords([]), do: []

  defp has_keywords([text]) do
    for k <- String.split(text, ~r/, and |, | and /) do
      Map.get(@keyword_atoms, k) || throw({:unsupported, "has " <> text})
    end
  end

  defp restrictions(text) do
    case text do
      "can't attack or block" ->
        [:cant_attack, :cant_block]

      "can't block" ->
        [:cant_block]

      "can't attack" ->
        [:cant_attack]

      "can't attack or block, and its activated abilities can't be activated" ->
        [:cant_attack, :cant_block, :cant_activate]

      "can't attack or block, and its activated abilities can't be activated unless they're mana abilities" ->
        [:cant_attack, :cant_block, :cant_activate_nonmana]

      _ ->
        throw({:unsupported, text})
    end
  end

  defp merge_static(a, b),
    do: %{
      power: a.power + b.power,
      toughness: a.toughness + b.toughness,
      keywords: a.keywords ++ b.keywords
    }

  # 603.4: "When/Whenever/At [event], if [condition], [effect]": the ability triggers only
  # if the condition holds then, and does nothing if it doesn't as it resolves.
  defp intervening_if(
         "if another creature entered the battlefield under your control this turn, " <>
           text
       ),
       do: {:another_creature_entered_this_turn, text}

  defp intervening_if(text), do: {nil, text}

  defp events("~ enters"), do: [:enters]
  defp events("~ enters untapped"), do: [:enters_untapped]
  defp events("~ dies"), do: [:dies]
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
  defp events("you cast an instant or sorcery spell"), do: [:you_cast_instant_or_sorcery]
  defp events("you cast a noncreature spell"), do: [:you_cast_noncreature]
  defp events("you cast a spell"), do: [:you_cast_spell]
  defp events("you cycle ~"), do: [:cycle]
  defp events("~ deals combat damage to a player"), do: [:combat_damage_to_player]
  defp events("you cast a spell that targets ~"), do: [:targeted_by_your_spell]
  defp events("one or more +1/+1 counters are put on ~"), do: [:p1p1_counters_put]
  defp events("~ is dealt damage"), do: [:dealt_damage]
  defp events("you cast ~"), do: [:cast_self]
  defp events("you cast ~ and when ~ dies"), do: [:cast_self, :dies]
  defp events("~ enters or leaves the battlefield"), do: [:enters, :leaves]
  defp events("~ exploits a creature"), do: [:exploits]

  defp events("you sacrifice another Eldrazi"),
    do: [{:you_sacrifice_another, {:subtype, :eldrazi}}]

  defp events("another creature you control with power 2 or less enters"),
    do: [{:another_creature_enters, {:max_power, 2}}]

  defp events("the beginning of your end step"), do: [:your_end_step]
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

      part == "Mill a card" ->
        :mill

      part == "Put a -0/-1 counter on ~" ->
        {:put_counter, :m0m1}

      part == "Remove a depletion counter from ~" ->
        {:remove_counter, :depletion}

      match = Regex.run(~r/^Sacrifice (an? .+|another .+)$/, part) ->
        {:sacrifice_a, sacrifice_requirement(Enum.at(match, 1))}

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

      # Escape: "Exile three other cards from your graveyard".
      match = Regex.run(~r/^Exile #{@number} other cards from your graveyard$/, part) ->
        List.duplicate({:exile_a, :other_card}, number(Enum.at(match, 1)))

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

    {mana, also} =
      case String.split(mana, ". ", parts: 2) do
        [mana, also] -> {mana <> ".", mana_also(also)}
        [mana] -> {mana, %{}}
      end

    abilities =
      for ability <- mana_abilities(cost, mana) do
        ability = Map.merge(ability, also)
        if once?, do: Map.put(ability, :once_each_turn, true), else: ability
      end

    {abilities, %{}}
  end

  # 602.5d: "Activate only as a sorcery": only when its controller could cast a sorcery.
  defp activated(cost, text) do
    {text, sorcery?} =
      case String.split(text, ~r/\s*Activate only as a sorcery\.$/) do
        [text, ""] -> {text, true}
        [text] -> {text, false}
      end

    # 107.3: "Spend only black mana on X."
    {text, x_colour} =
      case Regex.run(~r/^(.+?)\s*Spend only (\w+) mana on X\.$/, text) do
        [_, text, colour] -> {text, colour(colour)}
        nil -> {text, nil}
      end

    ctx = effect(text)
    ability = %{kind: :activated, cost: cost, targets: ctx.targets, effects: ctx.effects}
    ability = if x_colour, do: Map.put(ability, :x_colour, x_colour), else: ability
    {[if(sorcery?, do: Map.put(ability, :sorcery, true), else: ability)], ctx.tokens}
  end

  # 106.1, 605.1a: what a mana ability adds. A choice of colours ("{R} or {G}", "one mana
  # of any color") is an ability for each, as with a dual land's two land types (305.6).
  defp mana_abilities(cost, "one mana of any color."),
    do: for(colour <- ~w(W U B R G)a, do: mana_ability(cost, colour))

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
      token: nil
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
    if where, do: %{ctx | effects: replace_x(ctx.effects, where)}, else: ctx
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

      plural ->
        subtype = plural |> String.replace_suffix("s", "") |> String.downcase()
        {:permanent, [{:subtype, known(@subtypes, subtype, "subtype")} | filters]}
    end
  end

  defp lower_first(text), do: String.replace(text, ~r/^[A-Z]/, &String.downcase/1)

  defp sentences([], ctx), do: ctx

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
          throw({:unsupported, sentence})
      end

    sentences(rest, conditional(ctx, condition, then))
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

        condition = known(conditions, condition, "condition")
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

  # Duress: "You choose a noncreature, nonland card from it. That player discards that card."
  defp sentences([choose, "that player discards that card" | rest], ctx) do
    case Regex.run(~r/^you choose an? ((?:non\w+(?:, )?)+) card from it$/, choose) do
      [_, kinds] ->
        kind = known(%{"noncreature, nonland" => :noncreature_nonland}, kinds, "card kind")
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

  defp sentences(sentences, ctx), do: sentences_plain(sentences, ctx)

  # The effects of `then` only if the condition holds; with "instead", in place of the
  # effect before.
  defp conditional(ctx, condition, then) do
    last = length(ctx.effects) - 1

    case {String.replace_suffix(then, " instead", ""), Enum.at(ctx.effects, last)} do
      {^then, _} ->
        inner = sentences([then], %{ctx | effects: []})
        %{inner | effects: ctx.effects ++ [{:if, condition, inner.effects}]}

      {"it deals " <> amount, {:damage, _, to}} ->
        [n, "damage"] = String.split(amount, " ")
        emit(ctx, {:replaces_if, condition, last, [{:damage, number(n), to}]})

      {"~ deals " <> amount, {:damage, _, to}} ->
        [n, "damage"] = String.split(amount, " ")
        emit(ctx, {:replaces_if, condition, last, [{:damage, number(n), to}]})

      {"those creatures get " <> pt, {kind, _, _, rest}} when kind in [:pump_all, :pump_each] ->
        [_, p, t] =
          Regex.run(~r/^([+-]\d+)\/([+-]\d+) until end of turn$/, pt) ||
            throw({:unsupported, then})

        emit(
          ctx,
          {:replaces_if, condition, last,
           [{kind, String.to_integer(p), String.to_integer(t), rest}]}
        )

      # Anything else that names no new target: "that creature gets -5/-5 until end of turn
      # instead", "draw two cards instead".
      {instead, _} ->
        inner = sentences([instead], %{ctx | effects: []})

        if length(inner.targets) != length(ctx.targets) or last < 0,
          do: throw({:unsupported, then})

        emit(ctx, {:replaces_if, condition, last, inner.effects})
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
            ~r/,? then |,? and (?=you |draws? |loses? |gains? \d|discards? |put an? stun counter )/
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
      # 701.19: searching for a land (fetch lands, landscapes, landcycling).
      match =
          Regex.run(
            ~r/^(?:you may )?search your library for an? (basic )?([\w, ]+?) card, (?:reveal (?:it|that card), )?put (?:it|that card) (onto the battlefield tapped|onto the battlefield|into your hand), then shuffle$/,
            text
          ) ->
        [_, basic, types, to] = match

        to =
          %{
            "onto the battlefield" => :battlefield,
            "onto the battlefield tapped" => :battlefield_tapped,
            "into your hand" => :hand
          }[to]

        # An Aura card (Heliod's Pilgrim), else lands.
        if types == "Aura",
          do: emit(ctx, {:search_card, %{subtype: :aura}, to}),
          else: emit(ctx, {:search_land, %{types: search_types(types), basic: basic != ""}, to})

      # Nothing regenerates yet (701.15), so this does nothing.
      text in [
        "a creature dealt damage this way can't be regenerated this turn",
        "it can't be regenerated"
      ] ->
        ctx

      true ->
        :clauses
    end
  end

  # "land", or land types: "Plains", "Plains or Island", "Forest, Island, or Mountain".
  defp search_types("land"), do: :any

  defp search_types(text),
    do: text |> String.split(~r/,? or |, /) |> Enum.map(&land_type/1)

  defp land_type(name), do: known(@land_mana_names, String.downcase(name), "land type")

  # "You may" (an optional effect): the engine always does it, which is only the same when
  # doing it is never worse. Returning a card to your hand is never worse; anything else
  # needs a choice the engine doesn't have yet.
  defp may("you may return " <> rest), do: "return " <> rest
  # 701.19b: a search can always find nothing, so searching is never worse.
  defp may("you may search " <> rest), do: "search " <> rest
  defp may("you may pay any amount of {E}" = text), do: text
  defp may("you may " <> _ = text), do: text
  defp may(text), do: text

  defp clause(text, ctx) do
    cond do
      text == "you may pay any amount of {E}" ->
        %{ctx | paid: true}

      # "~ deals X damage to each creature and each player".
      match =
          Regex.run(~r/^~ deals #{@number} damage to each creature and each player$/, text) ->
        emit(ctx, {:damage_each, number(Enum.at(match, 1)), :creature, :players})

      match =
          Regex.run(
            ~r/^(?:#{@object} )?deals? (#{@number_word}|that much) damage to (each opponent|you|#{@object})$/,
            text
          ) ->
        [_, amount, to] = match

        {to, ctx} =
          case to do
            "each opponent" -> {:each_opponent, ctx}
            "you" -> {:you, ctx}
            _ -> object(to, ctx)
          end

        cond do
          amount != "that much" -> emit(ctx, {:damage, number(amount), to})
          ctx.paid -> emit(%{ctx | paid: false}, {:pay_any_energy, {:damage, :paid, to}})
          true -> throw({:unsupported, text})
        end

      # 608.2h: the life is its power as it last existed, so it's gained just before the
      # creature is exiled (which the engine reads from the creature while it's there).
      text == "its controller gains life equal to its power" ->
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

      # Retrofitted Transmogrant, from the graveyard.
      match =
          Regex.run(
            ~r/^return ~ from your graveyard to the battlefield( tapped)?(?: with #{@number} \+1\/\+1 counters on it)?$/,
            text
          ) ->
        [_, tapped | n] = match ++ [nil]
        n = if n == [nil] or n == [], do: 0, else: number(hd(n))
        emit(ctx, {:return_source_to_battlefield, tapped != "", %{p1p1: n}})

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

      match = Regex.run(~r/^(?:(#{@player}) )?(draw|discard)s? #{@number} cards?$/, text) ->
        [_, who, verb, n] = match
        {who, ctx} = player(who, ctx)

        emit(
          ctx,
          {known(%{"draw" => :draw, "discard" => :discard}, verb, "verb"), number(n), who}
        )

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

      match = Regex.run(~r/^(#{@player}) reveals their hand$/, text) ->
        {who, ctx} = player(Enum.at(match, 1), ctx)
        emit(ctx, {:reveal_hand, who})

      # 701.17a: a player sacrifices permanents of their choice.
      match =
          Regex.run(
            ~r/^(#{@player}|each player) sacrifices? #{@number} (nontoken )?(creature|permanent)s?(?: of their choice)?$/,
            text
          ) ->
        [_, who, n, nontoken, kind] = match
        kind = if nontoken == "", do: String.to_existing_atom(kind), else: :"nontoken_#{kind}"

        if who == "each player" do
          ctx
          |> emit({:sacrifice_n, number(n), kind, :you})
          |> emit({:sacrifice_n, number(n), kind, :each_opponent})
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
            ~r/^counter (#{@object}) unless its controller pays ((?:\{(?:\d+|X)\})+)$/,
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
      (match =
         Regex.run(
           ~r/^return (it|that card|those cards) to the battlefield under (its owner's|their owners'|your) control$/,
           text
         )) && match?([{:exile, _} | _], Enum.reverse(ctx.effects)) ->
        [_, those, whose] = match
        kind = if whose == "your", do: :flicker, else: :blink
        n = if those == "those cards", do: length(ctx.targets), else: 1
        {kept, exiled} = Enum.split(ctx.effects, -n)

        unless Enum.all?(exiled, &match?({:exile, i} when is_integer(i), &1)),
          do: throw({:unsupported, text})

        %{ctx | effects: kept ++ for({:exile, i} <- exiled, do: {kind, i})}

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

      # A card from a graveyard put onto the battlefield.
      match = Regex.run(~r/^return (#{@target}) to the battlefield$/, text) ->
        {what, ctx} = object(Enum.at(match, 1), ctx)
        emit(ctx, {:return_to_battlefield, what})

      # "(You may) return a creature or land card from your graveyard to your hand" (not
      # targeted: chosen as it resolves, or none).
      match =
          Regex.run(
            ~r/^return an? ([\w ]+?) card from your graveyard to your hand$/,
            text
          ) ->
        types =
          for t <- String.split(Enum.at(match, 1), " or "),
              do: known(%{"creature" => :creature, "land" => :land}, t, "card type")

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
        emit(ctx, {:return_to_hand, {:each, 0}})

      # 601.2d: "~ deals X damage divided as you choose among any number of targets".
      ctx.targets == [] &&
          text == "~ deals X damage divided as you choose among any number of targets" ->
        ctx = %{ctx | targets: [{:divided, :any}]}
        emit(ctx, {:damage, :divided, {:each, 0}})

      # Gray Merchant: "you gain life equal to the life lost this way", after "each opponent
      # loses X life". With two players that's X (a simplification: a player can't lose
      # less than all of it yet).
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

      match = Regex.run(~r/^put #{@number} \+1\/\+1 counters? on (#{@object})$/, text) ->
        [_, n, what] = match
        {what, ctx} = object(what, ctx)
        emit(ctx, {:put_counters, :p1p1, number(n), what})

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

      # Keyword counters (122.1b): "a +1/+1 counter and a trample counter".
      match =
          Regex.run(
            ~r/^put an? \+1\/\+1 counter and an? (#{@keyword}) counter on (#{@object})$/,
            text
          ) ->
        [_, keyword, what] = match
        {what, ctx} = object(what, ctx)

        ctx
        |> emit({:put_counters, :p1p1, 1, what})
        |> emit({:put_counters, @keyword_atoms[keyword], 1, what})

      match = Regex.run(~r/^choose (#{@target})$/, text) ->
        {_, ctx} = object(Enum.at(match, 1), ctx)
        ctx

      # "create X tapped 1/1 green Squirrel creature tokens".
      match = Regex.run(~r/^create #{@number} tapped (.+)$/, text) ->
        [_, n, rest] = match
        ctx = clause("create #{n} #{rest}", ctx)
        {:create_tokens, n, _} = List.last(ctx.effects)
        emit(ctx, {:tap_created, n})

      match =
          Regex.run(
            ~r/^create #{@number} (\d+)\/(\d+) ([a-z, ]+?) ([A-Z][\w ]*?) ((?:artifact |enchantment )?creature) tokens?(?: with (#{@keyword}(?: and #{@keyword})*|«\d+»))?$/,
            text
          ) ->
        create_tokens(match, ctx)

      # 111.10: predefined tokens; 701.16a: investigating creates a Clue.
      match = Regex.run(~r/^create #{@number} (\w+) tokens?$/, text) ->
        [_, n, name] = match
        predefined(name, number(n), ctx)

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

    ctx = %{ctx | tokens: Map.put(ctx.tokens, subtypes, token), token: subtypes}
    emit(ctx, {:create_tokens, number(n), subtypes})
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
      "Blood\nArtifact — Blood\n{1}, {T}, Discard a card, Sacrifice this artifact: Draw a card."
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

  defp player("that player", %{player: nil}), do: throw({:unsupported, "that player"})
  defp player("that player", ctx), do: {ctx.player, %{ctx | subject: ctx.player}}

  defp player(phrase, ctx) do
    {i, ctx} = target(phrase, ctx)
    {i, %{ctx | subject: i, player: i}}
  end

  # The object an effect acts on: the index of a target, or :source for the ability's own
  # permanent ("it" with nothing targeted yet).
  defp object(phrase, ctx) when phrase in ["it", "that permanent", "that creature"],
    do: {ctx.it || :source, ctx}

  defp object("~", ctx), do: {:source, ctx}

  # What the Aura or Equipment that's the source is attached to (not targeted).
  defp object(phrase, ctx) when phrase in ["enchanted creature", "equipped creature"],
    do: {:attached, ctx}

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
  defp requirement(phrase) do
    case Regex.run(
           ~r/^(another )?target ((?:(?:attacking or blocking|non\w+|tapped|untapped|attacking|blocking|modified) )*)(.+?)((?:#{@target_suffix})*)$/,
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

      # A basic land type ("target Forest"), 305.6.
      [type] when types == [] and type in ~w(Plains Island Swamp Mountain Forest) ->
        {:permanent, [{:subtype, land_type(type)} | filters]}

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
      else: text |> String.split(" ", trim: true) |> Enum.map(&prefix/1)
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
        # With two players, "you don't control" is the same as "an opponent controls".
        "you don't control" -> {:controller, :opponent}
        "without flying" -> {:without, :flying}
        "with mana value X" -> {:mana_value, :x}
        "with " <> limit -> limit(limit)
      end
    end
  end

  defp limit(text) do
    [_, what, n] = Regex.run(~r/^(.+) (\d+) or less$/, text)
    n = String.to_integer(n)

    case what do
      "total power and toughness" -> {:max_total_power_toughness, n}
      "power" -> {:max_power, n}
      "mana value" -> {:max_mana_value, n}
    end
  end

  defp prefix("tapped"), do: :tapped
  defp prefix("untapped"), do: :untapped
  defp prefix("attacking"), do: :attacking
  defp prefix("blocking"), do: :blocking
  defp prefix("modified"), do: :modified

  defp prefix("non" <> word) do
    cond do
      colour = @colours[word] -> {:not_colour, colour}
      supertype = @supertypes[word] -> {:not_supertype, supertype}
      true -> {:not_type, known(@types, word, "card type")}
    end
  end
end
