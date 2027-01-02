defmodule Doppelgang.Target do
  @moduledoc """
  Target requirements (115): what a spell or ability may target, checked
  as it's cast or put on the stack (601.2c, 603.3d) and again as it
  resolves (608.2b). The functions take the game state or a player's view
  (`Doppelgang.View`), so agents can ask what's legal the way the rules do.

  Requirements:

    * `:any`: a creature, a planeswalker or a player (115.4; there are no
      battles yet)
    * `:creature`, `{:creature, filters}`: a creature on the battlefield,
      with every filter below holding
    * `{:permanent, filters}`: a permanent, with every filter holding; most
      say which types (`{:types, [:artifact, :enchantment]}`)
    * `:player`, `:opponent`
    * `:spell`: a spell on the stack (113.7, 701.6: not an ability);
      `{:spell, filters}`, with `{:types, types}` (one of those card types)
      or `{:not_type, type}` ("noncreature spell")
    * `:spell_or_ability`: a spell or an ability on the stack, `{:spell, id}` too;
      `{:spell_or_ability, [{:targets, targeted}]}` one with a target among
      `targeted` (`:you` or permanent requirements)
    * `{:ability, filters}`: an activated or triggered ability on the stack (not a
      spell), `{:spell, id}` too; filters `{:controller, _}`
    * `:creature_card_in_your_graveyard`, `{:card_in_your_graveyard, types}`
      (a type, `:permanent` or `{:subtype, s}` each),
      `{:card_in_your_graveyard, types, filters}` (filters as for a permanent
      that make sense for a card, such as `{:max_mana_value, 3}`), and
      `{:card_in_a_graveyard, types}` (or with filters, `{:card_in_a_graveyard,
      types, filters}`): a card in any player's graveyard (types
      `:any` for any card); `types` may include `:permanent` (a permanent card,
      110.4)
    * `{:card_in_exile, types, filters}`: a card in exile (filters `{:owner, :you}` and
      `{:counter, kind}`; `:flashback`, `:warp`: a face-up card with it), chosen as an effect
      resolves, or targeted
    * `{:other, requirement}`: "another target", "up to two other targets": a
      target other than those already chosen (115.3)
    * `{:not_source, requirement}`: "any other target", one that isn't the ability's source
    * `{:related, relation, index, requirement}`: a target related to the `index`th target:
      `:other_controller` ("controlled by different players"), `:attached` ("attached
      to that creature") or `:same_graveyard` ("from a single graveyard"), at casting
    * `{:opponent_with_more, requirement}`: an opponent of the active player who controls more
      permanents that meet the requirement than they do
    * `{:up_to, requirement}`: "up to one target ..." (601.2c): the
      caster may choose no target for it; it's then nil

  Filters on a permanent, as printed on cards ("target nonblack creature"):

    * `{:types, types}`: it has one of these card types
    * `{:types_or_token, types}`: it has one of these card types or is a token
    * `{:colours, colours}`: it's one of these colours ("blue or black")
    * `:power_above_base`: its power is greater than its base power (208.4)
    * `:least_toughness`: no creature its controller controls has less toughness than it
    * `{:greatest_power, :all}`: no creature on the battlefield has more power than it
    * `{:any_of, [filters]}`: all of one of these lists of filters hold
      ("creatures and nonbasic lands")

    * `{:not_colour, colour}`: "non[colour]" (105.2), such as `{:not_colour, :B}`
    * `{:not_type, type}`: "nonartifact"
    * `{:not_supertype, supertype}`: "nonlegendary"
    * `{:supertype, supertype}`: "legendary", "basic"
    * `{:not_subtype, subtype}`: "non-Angel"
    * `{:subtypes, subtypes}`: one of these creature types ("Ninja or Rogue")
    * `:was_attached_to_source`: attached to the source, or to it as it last
      existed ("an Equipment that was attached to ~")
    * `{:max_total_power_toughness, n}`: total power and toughness n or less
    * `{:controller, :you}` or `{:controller, :opponent}`: "you control" or
      "an opponent controls", from the point of view of the spell's or
      ability's controller (109.5)
    * `{:owner, :you}`: "you own" (108.3)
    * `{:controller, {:player, p}}`: controlled by that player (a target
      player, worked out as the spell resolves)
    * `:another`: not the ability's own source ("another target creature")
    * `:other_than_token`: not the token created just before ("exile all other
      Nightmare tokens"); `:put_there_this_turn`: a card put into that zone
      this turn (`{:put_there_this_turn, :battlefield}`, from the battlefield)
    * `:attacking_or_blocking`, `:attacking`, `:blocking`; `:attacked_this_turn`: was declared
      as an attacker this turn
    * `:entered_this_turn`: a permanent that entered the battlefield this turn;
      `:nonattacking`, `:attacking_alone` (506.5);
      `:dealt_damage_as_source_this_turn`: one that dealt damage this turn;
      `:dealt_damage_this_turn`: one that was dealt damage this turn
    * `:tapped`, `:untapped`
    * `{:or, filters}`: any of the filters ("creature or Vehicle")
    * `{:counter, kind}`: with a counter of that kind on it (`:any`: any counter);
      `{:no_counter, kind}`: without one
    * `{:not_all, filters}` (of a card): "other than a basic land card"
    * `{:max_power, n}`, `{:max_mana_value, n}`: "with power n or less";
      `{:max_toughness, n}`; `{:min_power, n}`: "with power n or greater"; `:power_above_base`:
      "with power greater than its base power" (208.4)
      `{:mana_value, n}`: "with mana value X", `n` being `:x` until X is chosen
      (`{:max_mana_value, {:below, :x}}`: "less than X")
    * `{:power_than_source, :less | :greater}`: "with lesser power", "with
      greater power" than the source's (which must be on the battlefield)
    * `{:without, keyword}`: "without flying"; `{:with, keyword}`: "with flying"
    * `{:subtype, subtype}`: "target Forest" is `{:subtype, :forest}`;
      `{:not_subtype, subtype}`: "non-Giant"
    * `:colourless`, `:coloured` ("one or more colors"), `:multicoloured`, `:monocoloured` (105.2)
    * `:nontoken`: a card, not a token (111.1); `:token`: a token
    * `:modified`: with counters on it, equipped or enchanted by an Aura its
      controller controls (700.9)

  702.11b: a creature with hexproof can't be the target of spells or
  abilities its controller's opponents control.
  """

  alias Doppelgang.{Card, Characteristics, State}

  defp more_than_active?(game, p, requirement) do
    count = fn q ->
      Enum.count(game.battlefield, &(&1.controller == q and matches?(game, &1, requirement, q)))
    end

    p != game.active and count.(p) > count.(game.active)
  end

  # Filters on a number of it.
  @sizes [
    :max_power,
    :min_power,
    :max_toughness,
    :min_toughness,
    :max_mana_value,
    :min_mana_value,
    :mana_value
  ]

  @doc """
  What `caster` could choose for `requirement`. `casting` is the id of the
  spell or ability on the stack the target is for, if it's there yet: 115.5,
  a spell can't target itself, and `:another` means not the ability's source;
  or `{:source, id}` for an ability of permanent `id` not yet activated.
  """
  def candidates(game, requirement, caster, casting, card \\ nil)

  # "Any number of targets" (601.2d): each is chosen as for the requirement.
  def candidates(game, {:any_number, requirement, _n}, caster, casting, card),
    do: candidates(game, requirement, caster, casting, card)

  def candidates(game, {:divided, {:most, _n, requirement}, _amount}, caster, casting, card),
    do: candidates(game, requirement, caster, casting, card)

  # "Another target permanent or opponent."
  def candidates(game, {:or_opponent, requirement}, caster, casting, card),
    do:
      candidates(game, :opponent, caster, casting, card) ++
        candidates(game, requirement, caster, casting, card)

  # 115.1: "of an opponent's choice": a target like any other, which another player chooses
  # (`Doppelgang.Casting`).
  def candidates(game, {:by_opponent, requirement}, caster, casting, card),
    do: candidates(game, requirement, caster, casting, card)

  # "Any number of target creatures" (601.2c): each is chosen as for the requirement.
  def candidates(game, {:any_number_of, requirement}, caster, casting, card),
    do: candidates(game, requirement, caster, casting, card)

  def candidates(game, :any, caster, casting, card),
    do:
      candidates(game, :player, caster, casting, card) ++
        candidates(
          game,
          {:permanent, [{:types, [:creature, :planeswalker]}]},
          caster,
          casting,
          card
        )

  def candidates(game, :player, caster, casting, card),
    do:
      for(
        p <- game.order,
        player_targetable?(game, p, caster),
        not player_hexproof_from?(game, p, caster, casting, card),
        do: {:player, p}
      )

  # "Target player who controls more creatures than they do and is their opponent", "they"
  # being the player whose turn it is.
  def candidates(game, {:opponent_with_more, requirement}, caster, _casting, _card),
    do:
      for(
        p <- game.order,
        more_than_active?(game, p, requirement),
        player_targetable?(game, p, caster),
        do: {:player, p}
      )

  def candidates(game, :opponent, caster, casting, card),
    do:
      for(
        {:player, p} <- candidates(game, :player, caster, casting, card),
        p != caster,
        do: {:player, p}
      )

  # "Target spell or ability": anything on the stack but itself (mana abilities never are).
  def candidates(game, :spell_or_ability, _caster, casting, _card),
    do: for(o <- game.stack, o.id != casting, do: {:spell, o.id})

  # "Target spell or ability that targets you or a creature you control".
  def candidates(game, {:spell_or_ability, filters}, caster, casting, _card) do
    for o <- game.stack,
        o.id != casting,
        stack_filters?(game, o, filters, caster),
        do: {:spell, o.id}
  end

  def candidates(game, {:ability, filters}, caster, casting, _card) do
    for o <- game.stack,
        o.id != casting,
        o.ability != nil,
        Enum.all?(filters, fn
          {:controller, :opponent} -> o.controller != caster
          {:controller, :you} -> o.controller == caster
          {:source_type, type} -> type in source_types(game, o)
          # 113.3b-c.
          :triggered -> not Map.has_key?(o.ability, :costs)
          :activated -> Map.has_key?(o.ability, :costs)
          other -> stack_filters?(game, o, [other], caster)
        end),
        do: {:spell, o.id}
  end

  # 113.7, 701.6: abilities on the stack aren't spells.
  def candidates(game, :spell, caster, casting, card),
    do: candidates(game, {:spell, []}, caster, casting, card)

  def candidates(game, {:spell, filters}, caster, casting, _card) do
    # "Counter target spell with the chosen name."
    filters =
      Enum.map(
        filters,
        &if(&1 == :chosen, do: chosen_filter(game, source(game, casting)), else: &1)
      )

    for spell <- game.stack,
        spell.id != casting,
        spell.ability == nil,
        spell?(spell, filters, caster, game),
        do: {:spell, spell.id}
  end

  def candidates(game, :creature_card_in_your_graveyard, caster, casting, card),
    do: candidates(game, {:card_in_your_graveyard, [:creature]}, caster, casting, card)

  def candidates(game, {:card_in_your_graveyard, types}, caster, casting, card),
    do: candidates(game, {:card_in_your_graveyard, types, []}, caster, casting, card)

  def candidates(game, {:card_in_your_graveyard, types, filters}, caster, casting, card) do
    filters = resolved_filters(game, filters, source(game, casting), caster)

    # "The top creature card of your graveyard": the first of those that fit.
    {top, filters} = Enum.split_with(filters, &(&1 == :topmost))

    cards =
      for o <- game.players[caster].graveyard,
          card_type?(o.card, types),
          Enum.all?(filters, &card_holds?(game, o, &1)),
          do: {:card, o.id}

    cards = if top == [], do: cards, else: Enum.take(cards, 1)
    if untargetable?(game, caster, casting, card), do: [], else: cards
  end

  # 607.2a: the cards the source exiled that are still in exile.
  # "A card you own with a silver counter on it", in exile.
  def candidates(game, {:card_in_exile, types, filters}, caster, _casting, _card) do
    for p <- game.order,
        o <- game.players[p].exile,
        card_type?(o.card, types),
        Enum.all?(filters, fn
          {:owner, :you} ->
            p == caster

          {:owner, :opponent} ->
            p != caster

          :adventure ->
            card_holds?(o.card, :adventure) and o.seers == nil

          {:ids, ids} ->
            o.id in ids

          {:counter, kind} ->
            Map.get(o.counters, kind, 0) > 0

          :face_up ->
            o.seers == nil

          # 702.185: "exiled card with warp".
          :warp ->
            o.seers == nil and Enum.any?(o.card.alternative_costs, &(&1.kind == :warp))

          # 702.34: "exiled card with flashback", one that's face up.
          :flashback ->
            o.card.flashback != nil and o.seers == nil
        end),
        do: {:card, o.id}
  end

  def candidates(game, {:card_exiled_with_source, types, filters}, _caster, casting, _card) do
    for o <- exiled_with(game, source(game, casting)),
        card_type?(o.card, types),
        Enum.all?(filters, &card_holds?(game, o, &1)),
        do: {:card, o.id}
  end

  def candidates(game, {:card_in_your_hand, types}, caster, _casting, _card),
    do: for(o <- State.hand(game, caster), card_type?(o.card, types), do: {:card, o.id})

  def candidates(game, {:card_in_a_graveyard, types}, caster, casting, card),
    do: candidates(game, {:card_in_a_graveyard, types, []}, caster, casting, card)

  def candidates(game, {:card_in_a_graveyard, types, filters}, caster, casting, card) do
    filters = resolved_filters(game, filters, source(game, casting), caster)

    for p <- game.order,
        not untargetable?(game, caster, casting, card),
        {:owner, :opponent} not in filters or p != caster,
        o <- game.players[p].graveyard,
        card_type?(o.card, types),
        Enum.all?(filters, &card_holds?(game, o, &1)),
        do: {:card, o.id}
  end

  # "Creature from the battlefield or creature card from a graveyard".
  def candidates(game, {:any_of, requirements}, caster, casting, card),
    do: Enum.flat_map(requirements, &candidates(game, &1, caster, casting, card))

  # 601.2c: a target related to an earlier one: "two target creatures controlled by different
  # players" (the second isn't controlled by the first's controller), "target Equipment
  # attached to that creature". Any candidate, until the earlier target is chosen.
  def candidates(game, {:related, relation, i, requirement}, caster, casting, card) do
    candidates = candidates(game, requirement, caster, casting, card)

    with %{targets: targets} <- Enum.find(game.stack, &(&1.id == casting)),
         first when first != nil <- Enum.at(targets, i) do
      Enum.filter(candidates, &related?(game, relation, first, &1))
    else
      _ -> candidates
    end
  end

  # "Any other target": not the ability's source.
  def candidates(game, {:not_source, requirement}, caster, casting, card) do
    game
    |> candidates(requirement, caster, casting, card)
    |> List.delete({:permanent, source(game, casting)})
  end

  def candidates(game, {:up_to, requirement}, caster, casting, card),
    do: candidates(game, requirement, caster, casting, card)

  # 115.3: "another target", "up to two other targets": not one already chosen for the
  # spell or ability.
  def candidates(game, {:other, requirement}, caster, casting, card) do
    chosen =
      case Enum.find(game.stack, &(&1.id == casting)) do
        nil -> []
        spell -> spell.targets
      end

    candidates(game, requirement, caster, casting, card) -- chosen
  end

  def candidates(game, requirement, caster, casting, card) do
    source = source(game, casting)
    card = card || card_of(game, casting)

    # Most permanents aren't creatures: rule them out at once.
    creature? = requirement in [:any, :creature] or match?({:creature, _}, requirement)

    for o <- if(creature?, do: Characteristics.creatures(game), else: game.battlefield),
        permanent?(game, o, requirement, caster, source),
        not protected?(game, o, card, caster, spell_casting?(game, casting)),
        do: {:permanent, o.id}
  end

  @doc """
  601.2c: whether the targets that must be chosen in relation to an earlier one (`{:related, ...}`)
  can be, for some choice of that one. With `chosen`, `{index, target}`: for that choice.
  """
  def relatable?(game, requirements, caster, casting, card, chosen \\ nil) do
    requirements
    |> Enum.with_index()
    |> Enum.all?(fn
      {{:related, relation, i, requirement}, _}
      when chosen == nil or elem(chosen, 0) == i ->
        firsts =
          if chosen,
            do: [elem(chosen, 1)],
            else: candidates(game, Enum.at(requirements, i), caster, casting, card)

        others = candidates(game, requirement, caster, casting, card)
        Enum.any?(firsts, fn a -> Enum.any?(others, &related?(game, relation, a, &1)) end)

      _ ->
        true
    end)
  end

  @doc """
  Whether a spell (an object on the stack that isn't an ability) has every
  filter of a `{:spell, filters}` requirement, from `caster`'s point of view.
  """
  def spell?(spell, filters, caster, game \\ nil),
    do: Enum.all?(filters, &spell_holds?(spell, &1, caster, game))

  defp spell_holds?(spell, {:any_of, groups}, caster, game),
    do: Enum.any?(groups, &spell?(spell, &1, caster, game))

  # "That targets you or a permanent you control": what its targets are needs the game.
  defp spell_holds?(spell, {:targets, _} = filter, caster, %{} = game),
    do: stack_filters?(game, spell, [filter], caster)

  defp spell_holds?(_spell, {:targets, _}, _caster, nil), do: false

  # "Target spell an opponent controls" (109.5).
  defp spell_holds?(spell, {:controller, :opponent}, caster, _game),
    do: spell.controller != caster

  defp spell_holds?(spell, {:controller, :you}, caster, _game), do: spell.controller == caster

  # "With a single target".
  defp spell_holds?(spell, :single_target, _caster, _game),
    do: length(Enum.uniq(Enum.reject(spell.targets, &is_nil/1))) == 1

  # 702.33d: "a kicked spell"; 601.2a: "a spell from your graveyard", the zone it was cast
  # from.
  # (A cost of another name that has the effect of a kicker doesn't make it one.)
  defp spell_holds?(spell, :x_in_cost, _caster, _game), do: :X in spell.card.mana_cost

  defp spell_holds?(spell, :kicked, _caster, _game),
    do: spell.kicked and spell.card.additional_kicks not in [:teamwork, {:way, 0}]

  defp spell_holds?(spell, :not_from_hand, _caster, _game),
    do: spell.copy or spell.cast_from not in [nil, :hand]

  # (A copy of a card is cast from nowhere.)
  defp spell_holds?(spell, :from_hand, _caster, _game),
    do: not spell.copy and spell.cast_from in [nil, :hand]

  defp spell_holds?(spell, :prepared, _caster, _game), do: spell.cast_with == :prepared
  defp spell_holds?(spell, {:cast_from, zone}, _caster, _game), do: spell.cast_from == zone

  # 208.2a: a "*" is what its characteristic-defining ability says, on the stack too.
  defp spell_holds?(spell, {kind, n}, _caster, %{} = game)
       when kind in [:max_power, :max_toughness, :min_power, :min_toughness] do
    {power, toughness} = Characteristics.printed_power_toughness(game, spell)

    :creature in spell.card.types and
      case kind do
        :max_power -> power <= n
        :min_power -> power >= n
        :max_toughness -> toughness <= n
        :min_toughness -> toughness >= n
      end
  end

  # 202.3e: on the stack, X is the value chosen for it.
  defp spell_holds?(spell, {kind, n}, _caster, _game)
       when kind in [:mana_value, :max_mana_value, :min_mana_value] do
    value =
      if spell.x, do: Card.mana_value(spell.card, spell.x), else: Card.mana_value(spell.card)

    case kind do
      :mana_value -> value == n
      :max_mana_value -> value <= n
      :min_mana_value -> value >= n
    end
  end

  # "With mana value less than or equal to the number of cards in its controller's graveyard".
  defp spell_holds?(spell, :within_controllers_graveyard, caster, %{} = game),
    do: spell_holds?(spell, {:max_mana_value, yard(game, spell.controller)}, caster, game)

  defp spell_holds?(_spell, :within_controllers_graveyard, _caster, nil), do: true

  defp spell_holds?(spell, {:any_number, n}, caster, game) do
    Enum.any?([{:mana_value, n}, {:power, n}, {:toughness, n}], fn
      {:mana_value, _} = value -> spell_holds?(spell, value, caster, game)
      {:power, n} -> spell.card.power == n
      {:toughness, n} -> spell.card.toughness == n
    end)
  end

  # 108.3: "a spell you don't own".
  defp spell_holds?(spell, {:owner, :opponent}, caster, _game), do: spell.owner != caster
  defp spell_holds?(spell, {:owner, :you}, caster, _game), do: spell.owner == caster

  defp spell_holds?(spell, filter, _caster, _game), do: card_holds?(spell.card, filter)

  # "Cards in graveyards can't be the targets of spells or abilities." (What's chosen without being
  # targeted is asked for with no spell or ability, or with its source alone.)
  defp untargetable?(game, caster, casting, card),
    do:
      (is_integer(casting) or card != nil) and
        State.player_has?(game, caster, :graveyards_untargetable)

  defp yard(game, p), do: length(game.players[p].graveyard)

  @doc """
  Whether `object` is a permanent `caster` could target with this
  requirement, for a spell or ability whose source is `source` (an id or
  nil). Protection is checked by `candidates/5` and `legal?/4`, which know
  what's targeting it.
  """
  def permanent?(game, object, requirement, caster, source),
    do:
      matches?(game, object, requirement, caster, source) and
        targetable?(game, object, caster) and
        not source_barred?(game, object, caster, source)

  # "~ can't be the target of abilities from artifact sources your opponents control."
  defp source_barred?(_game, _object, _caster, nil), do: false
  defp source_barred?(_game, %{controller: c}, c, _source), do: false

  defp source_barred?(game, object, _caster, source) do
    case for({:no_abilities_from, type} <- Characteristics.keywords(game, object), do: type) do
      [] ->
        false

      types ->
        source = permanent_of(game, source) || get_in(game.last_known, [source, :object])
        source != nil and Enum.any?(Characteristics.types(game, source), &(&1 in types))
    end
  end

  @doc """
  Whether a permanent fits a requirement, targeted or not ("the number of
  Goblins on the battlefield", what may be sacrificed, returned or enchanted:
  an Aura on the battlefield doesn't target, 303.4d), from `controller`'s
  point of view.
  """
  def matches?(game, object, requirement, controller, source \\ nil)

  # Each of several targets ("X target ...", "any number of targets", "up to N target
  # ...") has the one requirement.
  def matches?(game, object, {kind, requirement}, controller, source)
      when kind in [:x_times, :divided, :up_to, :other],
      do: matches?(game, object, requirement, controller, source)

  def matches?(game, object, {:not_source, requirement}, controller, source),
    do: object.id != source and matches?(game, object, requirement, controller, source)

  def matches?(game, object, {:or_opponent, requirement}, controller, source),
    do: matches?(game, object, requirement, controller, source)

  def matches?(game, object, {:by_opponent, requirement}, controller, source),
    do: matches?(game, object, requirement, controller, source)

  def matches?(game, object, {:any_number_of, requirement}, controller, source),
    do: matches?(game, object, requirement, controller, source)

  def matches?(game, object, {:related, _relation, _i, requirement}, controller, source),
    do: matches?(game, object, requirement, controller, source)

  def matches?(game, object, {kind, requirement, _n}, controller, source)
      when kind in [:any_number, :divided],
      do: matches?(game, object, requirement, controller, source)

  def matches?(game, object, {:any_of, requirements}, controller, source),
    do: Enum.any?(requirements, &matches?(game, object, &1, controller, source))

  def matches?(game, object, requirement, controller, source) do
    filters =
      case requirement do
        :creature -> [{:types, [:creature]}]
        :any -> [{:types, [:creature, :planeswalker]}]
        {:creature, filters} -> [{:types, [:creature]} | filters]
        {:permanent, filters} -> filters
        # Players, spells, cards in graveyards: no permanent.
        _ -> nil
      end

    filters != nil and Enum.all?(filters, &holds?(game, object, &1, controller, source))
  end

  # 702.16b: a permanent with protection can't be the target of spells with that quality or
  # abilities from sources with it.
  # 702.11d: hexproof from a quality stops an opponent's sources with it.
  # 702.16a: "protection from spells that are one or more colors" stops only spells (`spell?`).
  defp protected?(_game, _o, nil, _caster, _spell?), do: false

  defp protected?(game, o, card, caster, spell?),
    do:
      Characteristics.protected_from?(game, o, card) or
        not_targeted_by?(game, o, card, caster, spell?) or
        (spell? and Characteristics.has?(game, o, {:protection, :spells})) or
        (not spell? and o.controller != caster and
           Characteristics.has?(game, o, {:hexproof_from, :abilities})) or
        (spell? and Card.colours(card) != [] and
           Characteristics.has?(game, o, {:protection, :coloured_spells})) or
        ((o.controller != caster and
            (Characteristics.hexproof_from?(game, o, card) or
               Characteristics.has?(game, o, {:protection, :opponents}))) or
           (o.chosen_type == {:player, caster} and
              Characteristics.has?(game, o, {:protection, :chosen_player})))

  # "Can't be the target of black spells or abilities from black sources."
  defp not_targeted_by?(game, o, card, caster, spell?) do
    Enum.any?(Characteristics.keywords(game, o), fn
      {:not_targeted_by, %{spells: spells, abilities: abilities, theirs: theirs}} ->
        kinds = if spell?, do: spells, else: abilities

        theirs?(theirs, o, caster) and
          (kinds == :any or
             (is_list(kinds) and
                Enum.any?(kinds, &Characteristics.has_quality?(game, card, &1))))

      _ ->
        false
    end)
  end

  # Whose spells and abilities: anyone's (false), or those of the opponents of a player, who's the
  # object's own controller unless another permanent says it (`{:not, player}`).
  defp theirs?(false, _o, _caster), do: true
  defp theirs?(true, o, caster), do: o.controller != caster
  defp theirs?({:not, player}, _o, caster), do: player != caster

  # Whether what's choosing targets is a spell: an object on the stack that isn't an ability, or a
  # card that's yet to be put there (nil).
  defp spell_casting?(_game, nil), do: true
  defp spell_casting?(_game, {:source, _}), do: false

  defp spell_casting?(game, id),
    do: Enum.any?(game.stack, &(&1.id == id and &1.ability == nil))

  defp card_of(_game, nil), do: nil
  defp card_of(_game, {:source, _}), do: nil

  defp card_of(game, id) do
    case Enum.find(game.stack, &(&1.id == id)) do
      nil -> nil
      object -> object.card
    end
  end

  @doc "Whether a requirement is for an optional target (\"up to one target ...\")."
  def optional?({:up_to, _}), do: true
  def optional?(_requirement), do: false

  @doc "607.2a: the cards in exile that the permanent `source` exiled (`State.exiled_by`)."
  def exiled_with(game, source) do
    case Map.get(game.exiled_by, source) do
      %{cards: cards} ->
        for {owner, id} <- cards, o <- game.players[owner].exile, o.id == id, do: o

      nil ->
        []
    end
  end

  # 110.4: a permanent card is an artifact, creature, enchantment, land (or planeswalker,
  # battle) card.
  defp card_type?(_card, :any), do: true

  defp card_type?(card, types) do
    Enum.any?(types, fn
      {:subtype, s} -> s in card.subtypes
      :permanent -> Card.permanent?(card)
      type -> type in card.types
    end)
  end

  # "With power less than or equal to the number of Islands you control".
  defp amount(game, amount, source, caster) do
    source =
      source &&
        (State.permanent(game, source) || get_in(game.last_known, [source, :object]) ||
           Enum.find(game.stack, &(&1.id == source)))

    Doppelgang.Resolution.amount_for(game, caster, source, amount)
  end

  # 113.7a: a permanent's power, as it last was once it's gone ("Sacrifice ~: Creatures with lesser
  # power ...").
  defp power_of(game, id) do
    case id && State.permanent(game, id) do
      nil -> with({n, _} <- get_in(game.last_known, [id, :power_toughness]), do: n)
      permanent -> Characteristics.power(game, permanent)
    end
  end

  # "With mana value less than or equal to ~'s power": the source's power now, or as it last
  # existed on the battlefield (608.2h).
  defp resolved_filters(game, filters, source, caster) do
    Enum.map(filters, fn
      # "Of the chosen type": the one the source's controller chose as it entered.
      :chosen_type ->
        case source &&
               (State.permanent(game, source) || get_in(game.last_known, [source, :object])) do
          %{chosen_type: type} -> {:subtypes, List.wrap(type)}
          _ -> {:subtypes, []}
        end

      # Another card than the source, or than what it became (400.7).
      :another ->
        {:not_ids, [source, get_in(game.last_known, [source, :id])]}

      # A card "with power less than ~'s".
      {:power_than_source, than} ->
        case {power_of(game, source), than} do
          {nil, _} -> {:max_power, -1}
          {own, :less} -> {:max_power, own - 1}
          {own, :greater} -> {:min_power, own + 1}
        end

      # "With the chosen name", "of the chosen quality": the filter chosen (`Object.chosen_type`).
      :chosen ->
        chosen_filter(game, source)

      # "With mana value X or less, where X is the number of modified creatures you control".
      {:max_mana_value, {:count, requirement}} ->
        n = Enum.count(game.battlefield, &matches?(game, &1, requirement, caster, source))
        {:max_mana_value, n}

      # Converge: the colours of mana spent to cast the source.
      {:max_mana_value, :source_colours_spent} ->
        o = Enum.find(game.stack, &(&1.id == source)) || State.permanent(game, source)
        {:max_mana_value, if(o, do: State.colours_spent(o), else: 5)}

      # 601.2h: "the amount of mana spent to cast ~".
      {:max_mana_value, {:mana_spent, :self}} ->
        case source &&
               (State.permanent(game, source) || get_in(game.last_known, [source, :object])) do
          %{spent: spent} -> {:max_mana_value, spent |> Map.values() |> Enum.sum()}
          _ -> {:max_mana_value, 0}
        end

      {:max_mana_value, :source_power} ->
        case {source && State.permanent(game, source), game.last_known} do
          {%{} = o, _} -> {:max_mana_value, Characteristics.power(game, o)}
          {_, %{^source => %{power_toughness: {power, _}}}} -> {:max_mana_value, power}
          _ -> {:max_mana_value, 0}
        end

      # "The amount of life you gained this turn."
      {:max_mana_value, :life_gained} ->
        {:max_mana_value, State.life_gained(game, caster)}

      # "The number of permanent cards in your graveyard."
      {:max_mana_value, {:amount, {:graveyard_matching, kinds}}} ->
        there =
          Enum.count(game.players[caster].graveyard, fn o ->
            Enum.all?(kinds, &card_holds?(o.card, &1))
          end)

        {:max_mana_value, there}

      # Any other amount.
      {kind, {:amount, amount}} when kind in @sizes ->
        {kind, amount(game, amount, source, caster)}

      {:mana_value, {:source_counters, kind}} ->
        {:mana_value, source_counters(game, source, kind)}

      filter ->
        filter
    end)
  end

  # What the source chose as it entered, as a filter; one nothing has if it's not known.
  defp chosen_filter(game, source) do
    case source && (State.permanent(game, source) || get_in(game.last_known, [source, :object])) do
      %{chosen_type: chosen} when chosen != nil -> chosen
      _ -> {:any_of, []}
    end
  end

  defp source_counters(game, source, kind) do
    object =
      source && (State.permanent(game, source) || get_in(game.last_known, [source, :object]))

    counters = (object && object.counters) || %{}

    case kind do
      :any -> counters |> Map.values() |> Enum.sum()
      kind -> Map.get(counters, kind, 0)
    end
  end

  @doc """
  601.2c: whether another target could be chosen with those chosen already for "any number of
  target nonland permanents with total mana value 6 or less".
  """
  def together?(game, requirement, chosen, target) when is_tuple(requirement) do
    filters = requirement |> Tuple.to_list() |> List.last()

    filters = if is_list(filters), do: filters, else: []

    # "Up to six target creature cards with different names" (201.2).
    most = with {:at_most, n} <- List.keyfind(filters, :at_most, 0), do: n

    named = fn {:card, id} -> card_named(game, id) end

    (most == nil or length(chosen) < most) and
      (:one_of_each_type not in filters or one_of_each_type?(game, [target | chosen])) and
      (:different_names not in filters or named.(target) not in Enum.map(chosen, named)) and
      total_fits?(game, filters, chosen, target)
  end

  def together?(_game, _requirement, _chosen, _target), do: true

  # "One target nonland card of each card type": a type for each of them, no two for the same (601.2c).
  defp one_of_each_type?(game, targets) do
    types =
      for {:card, id} <- targets do
        Enum.find_value(game.players, fn {_, player} ->
          Enum.find_value(player.graveyard, &(&1.id == id && &1.card.types))
        end)
      end

    typed?(Enum.sort_by(types, &length/1), [])
  end

  defp typed?([], _taken), do: true

  defp typed?([types | rest], taken),
    do: Enum.any?(types -- taken, &typed?(rest, [&1 | taken]))

  defp card_named(game, id) do
    Enum.find_value(game.players, fn {_, player} ->
      Enum.find_value(player.graveyard ++ player.exile, &(&1.id == id && &1.card.name))
    end)
  end

  defp total_fits?(game, filters, chosen, target) do
    case List.keyfind(filters, :total_mana_value, 0) do
      {_, n} ->
        total =
          Enum.reduce([target | chosen], 0, fn
            {:permanent, id}, total -> total + mana_value(game, permanent_of(game, id))
            {:card, id}, total -> total + card_mana_value(game, id)
            _, total -> total
          end)

        total <= n

      _ ->
        true
    end
  end

  # 205.3m: two cards of a graveyard with a creature type in common.
  defp related?(game, :shares_creature_type, {:card, a}, {:card, b}) do
    types = fn id ->
      for {_, player} <- game.players,
          o <- player.graveyard,
          o.id == id,
          t <- o.card.subtypes,
          Doppelgang.Oracle.Words.creature_type?(t),
          do: t
    end

    a != b and Enum.any?(types.(a), &(&1 in types.(b)))
  end

  defp related?(game, :other_controller, {:permanent, a}, {:permanent, b}),
    do: permanent_of(game, a).controller != permanent_of(game, b).controller

  defp related?(game, :attached, {:permanent, a}, {:permanent, b}),
    do: permanent_of(game, b).attached_to == permanent_of(game, a).id

  # "Cards from a single graveyard": the same player's.
  defp related?(game, :same_graveyard, {:card, a}, {:card, b}),
    do: graveyard_of(game, a) == graveyard_of(game, b)

  # "Target artifact card in that player's graveyard": the controller of the first target's.
  defp related?(game, :controllers_graveyard, {:permanent, a}, {:card, b}),
    do: permanent_of(game, a).controller == graveyard_of(game, b)

  # "Another target creature": not one already chosen for the spell or ability (115.3).
  # "Target player shuffles up to four target cards from their graveyard ...".
  defp related?(game, :controllers_graveyard, {:player, p}, {:card, b}),
    do: p == graveyard_of(game, b)

  # 205.1: "two target nonland permanents that share a card type".
  defp related?(game, :shares_card_type, {:permanent, a}, {:permanent, b}) do
    types = &Characteristics.types(game, permanent_of(game, &1))
    a != b and Enum.any?(types.(a), &(&1 in types.(b)))
  end

  defp related?(_game, :different, first, other), do: first != other

  # "Another target creature with the same controller".
  defp related?(game, :same_controller, {:permanent, a}, {:permanent, b}),
    do: a != b and permanent_of(game, a).controller == permanent_of(game, b).controller

  # 202.3: "with equal or lesser mana value".
  defp related?(game, :no_greater_mana_value, {:permanent, a}, {:permanent, b}) do
    [a, b] = for id <- [a, b], do: Enum.find(game.battlefield, &(&1.id == id))
    a != nil and b != nil and mana_value(game, b) <= mana_value(game, a)
  end

  defp related?(_game, _relation, _first, _other), do: false

  defp permanent_of(game, id), do: Enum.find(game.battlefield, &(&1.id == id))

  # 113.7a: the card types of an ability's source, as it is or last existed on the battlefield;
  # of an ability used from another zone, its card's.
  defp source_types(game, %{ability: %{source: id}} = o) do
    case permanent_of(game, id) || get_in(game.last_known, [id, :object]) do
      nil -> o.card.types
      source -> Characteristics.types(game, source)
    end
  end

  # The mana value of a card in a graveyard or in exile (0 for one that's gone).
  defp card_mana_value(game, id) do
    Enum.find_value(game.order, 0, fn p ->
      player = game.players[p]
      card = Enum.find(player.graveyard ++ player.exile, &(&1.id == id))
      card && Card.mana_value(card.card)
    end)
  end

  defp graveyard_of(game, id),
    do: Enum.find(game.order, fn p -> Enum.any?(game.players[p].graveyard, &(&1.id == id)) end)

  @doc "Whether a card (not on the battlefield) has a quality: `{:max_mana_value, n}` and the like."
  # Before X is chosen, any mana value might do.
  def card_holds?(_card, {kind, :x}) when kind in [:max_mana_value, :min_mana_value, :mana_value],
    do: true

  def card_holds?(_card, {:max_mana_value, {:below, :x}}), do: true
  def card_holds?(card, {:max_mana_value, n}), do: Card.mana_value(card) <= n
  # "With total mana value 3 or less": of all the targets together (`together?/4`).
  def card_holds?(_card, {:total_mana_value, _n}), do: true
  def card_holds?(card, {:min_mana_value, n}), do: Card.mana_value(card) >= n
  def card_holds?(card, {:mana_value, n}) when is_integer(n), do: Card.mana_value(card) == n
  def card_holds?(card, :x_in_cost), do: :X in card.mana_cost
  def card_holds?(card, :even_mana_value), do: rem(Card.mana_value(card), 2) == 0
  def card_holds?(card, :odd_mana_value), do: rem(Card.mana_value(card), 2) == 1
  def card_holds?(card, :activated_ability), do: Card.activated_ability?(card)
  def card_holds?(card, :repeated_mana_symbol), do: Card.repeated_mana_symbol?(card)
  # 202.1a: exactly that mana cost.
  def card_holds?(card, {:mana_costs, costs}), do: card.mana_cost in costs
  def card_holds?(card, {:types, types}), do: Enum.any?(types, &(&1 in card.types))
  def card_holds?(card, :permanent), do: Card.permanent?(card)
  def card_holds?(card, {:colours, colours}), do: Enum.any?(Card.colours(card), &(&1 in colours))
  def card_holds?(card, {:not_colour, colour}), do: colour not in Card.colours(card)
  def card_holds?(card, :colourless), do: Card.colours(card) == []
  # 113.3b.
  def card_holds?(card, :has_activated_abilities), do: Card.abilities(card) != []
  def card_holds?(card, :coloured), do: Card.colours(card) != []
  def card_holds?(card, :multicoloured), do: length(Card.colours(card)) > 1
  def card_holds?(card, :monocoloured), do: length(Card.colours(card)) == 1
  def card_holds?(card, {:supertype, supertype}), do: supertype in card.supertypes
  def card_holds?(card, {:not_supertype, supertype}), do: supertype not in card.supertypes

  def card_holds?(card, {:any_of, groups}),
    do: Enum.any?(groups, fn filters -> Enum.all?(filters, &card_holds?(card, &1)) end)

  # 715.2: "have an Adventure".
  def card_holds?(card, :adventure), do: match?({:adventure, _}, card.spell_face)

  def card_holds?(card, :modal), do: match?(%{modes: _}, card.spell)
  def card_holds?(card, :historic), do: historic?(card.types, card.supertypes, card.subtypes)
  def card_holds?(card, {:with, keyword}), do: keyword in card.keywords

  def card_holds?(card, {:min_power, n}),
    do: :creature in card.types and is_integer(card.power) and card.power >= n

  def card_holds?(card, {:max_power, n}),
    do: :creature in card.types and is_integer(card.power) and card.power <= n

  def card_holds?(card, {:max_total_pt, n}),
    do: is_integer(card.power) and is_integer(card.toughness) and card.power + card.toughness <= n

  def card_holds?(card, :toughness_above_power),
    do:
      :creature in card.types and is_integer(card.power) and is_integer(card.toughness) and
        card.toughness > card.power

  def card_holds?(card, {:max_toughness, n}),
    do: :creature in card.types and is_integer(card.toughness) and card.toughness <= n

  # "That was put there this turn": it's a new object in the zone (400.7), made this turn.
  def card_holds?(_card, :put_there_this_turn), do: true
  def card_holds?(_card, {:put_there_this_turn, _from}), do: true
  # (By the object, below.)
  def card_holds?(_card, {:ids, _ids}), do: true

  def card_holds?(card, {:not_subtype, subtype}), do: subtype not in card.subtypes
  def card_holds?(card, {:not_type, type}), do: type not in card.types
  # "From a single graveyard": checked between the targets (`{:related, :same_graveyard, ...}`).
  def card_holds?(_card, :single_graveyard), do: true
  # Checked between the targets too (`together?/4`).
  def card_holds?(_card, :different_names), do: true
  def card_holds?(_card, {:at_most, _n}), do: true
  def card_holds?(_card, :one_of_each_type), do: true
  def card_holds?(card, {:or, filters}), do: Enum.any?(filters, &card_holds?(card, &1))
  # Whose graveyard it's in: `candidates/5` looks only there.
  def card_holds?(_card, {:owner, _whose}), do: true
  def card_holds?(card, {:subtypes, subtypes}), do: Enum.any?(card.subtypes, &(&1 in subtypes))
  def card_holds?(card, {:subtype, subtype}), do: subtype in card.subtypes
  # 202.1, 107.4: a mana symbol of that colour in its mana cost, a hybrid one among them.
  def card_holds?(card, {:symbols, colour}), do: Card.symbols_of(card, colour) > 0
  def card_holds?(card, {:named, name}), do: card.name == name

  # 113.1: "a creature card with no abilities": no rules text, not even a keyword.
  def card_holds?(card, :no_abilities),
    do:
      card.keywords == [] and
        String.replace(card.text || "", ~r/\([^)]*\)/, "") |> String.trim() == ""

  # "Other than a basic land card": without one of those qualities at least.
  def card_holds?(card, {:not_all, filters}), do: not Enum.all?(filters, &card_holds?(card, &1))
  # Of two cards with different names, the first may have any.
  def card_holds?(card, {:not_named, names}), do: card.name not in names
  # "Another": the source is on the battlefield, so never the card in a graveyard.
  # 708.4: cast face down.
  def card_holds?(card, :face_down), do: card.face_down
  def card_holds?(_card, :another), do: true

  defp card_holds?(_game, object, {:ids, ids}) when is_list(ids), do: object.id in ids
  defp card_holds?(_game, object, {:not_ids, ids}) when is_list(ids), do: object.id not in ids
  defp card_holds?(game, object, :put_there_this_turn), do: object.moved == game.turn

  defp card_holds?(game, object, {:put_there_this_turn, from}),
    do: object.moved == game.turn and object.moved_from == from

  defp card_holds?(_game, object, filter), do: card_holds?(object.card, filter)

  # 700.6: artifacts, legendaries and Sagas are historic.
  defp historic?(types, supertypes, subtypes),
    do: :artifact in types or :legendary in supertypes or :saga in subtypes

  @doc "Whether `object` is a creature `caster` could target this way (see `permanent?/5`)."
  def creature?(game, object, requirement, caster, source),
    do:
      Characteristics.creature?(game, object) and
        permanent?(game, object, requirement, caster, source)

  @doc """
  608.2b: whether a target chosen for `requirement` is still legal as the
  spell or ability (`object`, on the stack) resolves. A player who has left
  the game, a spell no longer on the stack, a card no longer in the
  graveyard, or a permanent that left the battlefield (400.7: if it came
  back it's a new object) or no longer fits the requirement is illegal.
  """
  def legal?(game, object, requirement, target)

  def legal?(game, object, {:or_opponent, requirement}, {:permanent, _} = target),
    do: legal?(game, object, requirement, target)

  def legal?(game, object, {:by_opponent, requirement}, target),
    do: legal?(game, object, requirement, target)

  def legal?(game, object, {:opponent_with_more, _} = requirement, target),
    do: target in candidates(game, requirement, object.controller, object.id)

  def legal?(game, object, _requirement, {:player, p}),
    do:
      p in game.order and player_targetable?(game, p, object.controller) and
        not player_hexproof_from?(game, p, object.controller, object.id, object.card)

  def legal?(game, object, {:spell_or_ability, filters}, {:spell, id}) do
    case Enum.find(game.stack, &(&1.id == id)) do
      nil -> false
      o -> stack_filters?(game, o, filters, object.controller)
    end
  end

  def legal?(game, _object, _requirement, {:spell, id}), do: Enum.any?(game.stack, &(&1.id == id))

  # 608.2b: a card is still there and still what the requirement says ("mana value X or less,
  # where X is this creature's power").
  def legal?(game, object, requirement, {:card, _} = target),
    do: target in candidates(game, alone(requirement), object.controller, object.id, object.card)

  def legal?(game, object, requirement, {:permanent, id}) do
    game = before_itself(game, object)

    case Enum.find(game.battlefield, &(&1.id == id)) do
      nil ->
        false

      permanent ->
        permanent?(game, permanent, requirement, object.controller, source(object)) and
          still_related?(game, object, requirement, {:permanent, id}) and
          not protected?(game, permanent, object.card, object.controller, object.ability == nil)
    end
  end

  # Without the protection it has given since it began to resolve.
  defp before_itself(%{effects: effects} = game, %{id: id}) do
    if Enum.any?(effects, &match?(%{by_spell: ^id}, &1)),
      do: %{game | effects: Enum.reject(effects, &match?(%{by_spell: ^id}, &1))},
      else: game
  end

  # What a target must be by itself, whatever the other targets are.
  # 608.2b: two creatures controlled by different players are both illegal once one player
  # controls them; an Equipment attached to another target is one no more when it's moved. What
  # has left the battlefield was controlled by who last controlled it.
  defp still_related?(game, object, {:up_to, requirement}, target),
    do: still_related?(game, object, requirement, target)

  defp still_related?(game, object, {:related, :attached, i, _}, {:permanent, id}),
    do: {:permanent, permanent_of(game, id).attached_to} == Enum.at(object.targets, i)

  defp still_related?(game, object, {:related, :other_controller, i, _}, target),
    do: last_controller(game, Enum.at(object.targets, i)) != last_controller(game, target)

  defp still_related?(game, %{targets: [_, _ | _] = targets} = object, _requirement, target) do
    targets
    |> Enum.with_index()
    |> Enum.all?(fn {other, k} ->
      case requirement(object, k) do
        {:related, :other_controller, i, _} when other != nil ->
          Enum.at(targets, i) != target or
            last_controller(game, other) != last_controller(game, target)

        _ ->
          true
      end
    end)
  end

  defp still_related?(_game, _object, _requirement, _target), do: true

  defp last_controller(game, {:permanent, id}) do
    case permanent_of(game, id) || get_in(game.last_known, [id, :object]) do
      nil -> nil
      o -> o.controller
    end
  end

  defp alone({:up_to, requirement}), do: alone(requirement)
  defp alone({:other, requirement}), do: alone(requirement)
  defp alone({:by_opponent, requirement}), do: alone(requirement)
  defp alone({:related, _relation, _i, requirement}), do: alone(requirement)
  defp alone(requirement), do: requirement

  @doc """
  702.11b: a player with hexproof can't be targeted by their opponents' spells or abilities;
  702.16b: one with protection from everything by any.
  """
  def player_targetable?(game, p, by) do
    not Doppelgang.State.protected_player?(game, p, by) and
      (p == by or
         not (Doppelgang.State.player_has?(game, p, :hexproof) or
                {:player_hexproof, p} in Doppelgang.State.this_turn(game)))
  end

  # 702.11d-e: "You gain hexproof from blue and from black": not a target of blue or black spells or
  # abilities (by their source, 113.7) their opponents control.
  defp player_hexproof_from?(game, p, by, casting, card) do
    p != by and
      Enum.any?(game.effects, fn
        %{player_flag: {:hexproof_from, quality}, player: ^p} ->
          card = card || card_of(game, casting)
          card != nil and Characteristics.has_quality?(game, card, quality)

        _ ->
          false
      end)
  end

  @doc """
  702.11b: hexproof stops opponents' spells and abilities from targeting
  it; 702.18a: shroud stops all; "can't be the target of spells or
  abilities your opponents control" stops those of that player's opponents.
  """
  def targetable?(game, object, by) do
    keywords = Characteristics.keywords(game, object)

    :shroud not in keywords and
      (object.controller == by or :hexproof not in keywords or :exposed in keywords) and
      not Enum.any?(keywords, &match?({:untargetable_by_opponents_of, p} when p != by, &1))
  end

  @doc """
  The requirement for a stack object's `index`th target: from the spell's
  card, or for an ability, the requirements it was put on the stack with.
  """
  def requirement(%{ability: %{targets: [{:any_number_of, r}]}}, _index), do: r

  def requirement(%{ability: %{targets: targets}}, index) do
    last = List.last(targets)
    targets |> Enum.at(index, any_number(last) || divided(last)) |> any_number_or_one() |> among()
  end

  # "X target creature cards", "any number of target permanents", damage divided among any
  # number of targets: every target has the one requirement. 702.33d: a kicked spell's are the
  # ones it says instead, if it does.
  def requirement(%{ability: nil, card: card} = spell, index) do
    case Card.targets(card, spell.kicked or spell.gifted or spell.bargained) do
      [{kind, r}] when kind in [:x_times, :any_number_of] ->
        r

      # "Target creature ... to each of X target creatures": the rest have the last one, as
      # do the targets damage is divided among, which come after the others.
      targets ->
        last = List.last(targets)

        targets
        |> Enum.at(index, x_times(last) || any_number(last) || divided(last))
        |> any_number_or_one()
        |> among()
        |> with_x(spell.x || 0)
    end
  end

  # "Target creature you control ... any number of target Equipment you control": the rest have the
  # last one.
  defp any_number({:any_number_of, r}), do: r
  defp any_number(_requirement), do: nil

  defp any_number_or_one(requirement), do: any_number(requirement) || requirement

  @doc """
  601.2d: where the targets damage is divided among begin among a stack object's targets, after
  those of the requirements before theirs (0 with none): `Object.division` has a share for each
  from there on.
  """
  def divided_from(%{ability: %{targets: targets}}), do: divided_index(targets)

  def divided_from(%{card: card} = spell),
    do: divided_index(Card.targets(card, spell.kicked or spell.gifted or spell.bargained))

  defp divided_index(targets),
    do: Enum.find_index(targets, &(divided(&1) != nil)) || 0

  defp divided({:divided, _} = requirement), do: requirement
  defp divided({:divided, _, _} = requirement), do: requirement
  defp divided(_requirement), do: nil

  # What each of the targets damage is divided among has to be.
  defp among({:divided, {:most, _k, r}, _amount}), do: r
  defp among({:divided, r}), do: r
  defp among({:divided, r, _amount}), do: r
  defp among(requirement), do: requirement

  defp x_times({:x_times, _} = requirement), do: requirement
  defp x_times(_requirement), do: nil

  @doc "A requirement with X (`{:mana_value, :x}`, \"with mana value X\") as `n`."
  def with_x({kind, filters}, n)
      when kind in [:permanent, :creature, :spell] and is_list(filters),
      do: {kind, Enum.map(filters, &filter_with_x(&1, n))}

  def with_x({zone, types, filters}, n)
      when zone in [:card_in_your_graveyard, :card_in_a_graveyard],
      do: {zone, types, Enum.map(filters, &filter_with_x(&1, n))}

  def with_x({kind, requirement}, n) when kind in [:up_to, :any_number_of],
    do: {kind, with_x(requirement, n)}

  def with_x(requirement, _n), do: requirement

  defp filter_with_x({kind, :x}, n)
       when kind in [
              :mana_value,
              :max_mana_value,
              :min_mana_value,
              :max_toughness,
              :min_toughness,
              :max_power,
              :min_power
            ] or
              kind == :total_mana_value,
       do: {kind, n}

  defp filter_with_x({:mana_value, {:plus, k, :x}}, n), do: {:mana_value, n + k}

  # "With mana value less than X".
  defp filter_with_x({:max_mana_value, {:below, :x}}, n), do: {:max_mana_value, n - 1}
  defp filter_with_x(filter, _n), do: filter

  # "Creatures and nonbasic lands": the filters of one of the kinds hold.
  defp holds?(game, o, {kind, {:amount, amount}}, caster, source) when kind in @sizes,
    do: holds?(game, o, {kind, amount(game, amount, source, caster)}, caster, source)

  # (Those `resolved_filters/4` knows.)
  defp holds?(game, o, {:max_mana_value, amount}, caster, source)
       when amount == :life_gained or (is_tuple(amount) and elem(amount, 0) == :count) do
    [{:max_mana_value, n}] =
      resolved_filters(game, [{:max_mana_value, amount}], source, caster)

    mana_value(game, o) <= n
  end

  defp holds?(game, o, {:any_of, groups}, caster, source),
    do:
      Enum.any?(groups, fn filters -> Enum.all?(filters, &holds?(game, o, &1, caster, source)) end)

  defp holds?(game, o, {:colours, colours}, _caster, _source),
    do: Enum.any?(Characteristics.colours(game, o), &(&1 in colours))

  defp holds?(game, o, {:types, [:creature]}, _caster, _source),
    do: Characteristics.creature?(game, o)

  defp holds?(game, o, {:types, types}, _caster, _source),
    do: Enum.any?(types, &(&1 in Characteristics.types(game, o)))

  # "An artifact, enchantment, or token" (702.166a).
  defp holds?(game, o, {:types_or_token, types}, _caster, _source),
    do: o.token or Enum.any?(types, &(&1 in Characteristics.types(game, o)))

  defp holds?(game, o, {:or, filters}, caster, source),
    do: Enum.any?(filters, &holds?(game, o, &1, caster, source))

  defp holds?(game, o, {:subtype, subtype}, _caster, _source),
    do: subtype in Characteristics.subtypes(game, o)

  defp holds?(game, o, {:subtypes, subtypes}, _caster, _source),
    do: Enum.any?(Characteristics.subtypes(game, o), &(&1 in subtypes))

  # Its controller's graveyard has a card of one of these types.
  defp holds?(game, o, {:controller_has_in_graveyard, types}, _caster, _source),
    do: Enum.any?(game.players[o.controller].graveyard, &card_type?(&1.card, types))

  # 508.1b.
  defp holds?(game, o, :attacking_you, caster, _source),
    do:
      o.id in game.attackers and o.controller != caster and
        not is_map_key(game.attack_targets, o.id)

  # A battle is its protector's to defend (310.8), another permanent its controller's.
  defp holds?(_game, %{card: %{types: types}} = o, :held_by_opponent, caster, _source),
    do: if(:battle in types, do: o.protector not in [nil, caster], else: o.controller != caster)

  # 303.4: "enchant creature put onto the battlefield with ~": by the source.
  defp holds?(_game, o, :put_by_source, _caster, source), do: o.put_by == source

  defp holds?(_game, o, :nontoken, _caster, _source), do: not o.token
  defp holds?(_game, o, :token, _caster, _source), do: o.token

  defp holds?(game, o, {:max_power, n}, _caster, _source),
    do: Characteristics.creature?(game, o) and Characteristics.power(game, o) <= n

  # Before X is chosen, any toughness might do.
  defp holds?(game, o, {:max_toughness, :x}, _caster, _source),
    do: Characteristics.creature?(game, o)

  # "With toughness X or less, where X is the number of Shrines you control", as it is now.
  defp holds?(game, o, {:max_toughness, {:count, requirement}}, caster, source) do
    n = Enum.count(game.battlefield, &matches?(game, &1, requirement, caster, source))
    holds?(game, o, {:max_toughness, n}, caster, source)
  end

  # "With total mana value 6 or less": of all the targets together (`together?/4`).
  defp holds?(_game, _o, {:total_mana_value, _n}, _caster, _source), do: true

  # "Dealt damage this turn by a source you controlled", as it dealt the damage.
  defp holds?(game, o, {:damaged_this_turn_by, :you}, caster, _source) do
    game
    |> State.this_turn()
    |> Enum.any?(&match?({:damage_to_permanent, ^caster, _, id, _, _} when id == o.id, &1))
  end

  defp holds?(game, o, {:max_toughness, n}, _caster, _source),
    do: Characteristics.creature?(game, o) and Characteristics.toughness(game, o) <= n

  defp holds?(game, o, {:min_power, n}, _caster, _source),
    do: Characteristics.creature?(game, o) and Characteristics.power(game, o) >= n

  defp holds?(game, o, {:power_than_source, than}, _caster, source) do
    case power_of(game, source) do
      nil ->
        false

      own ->
        power = Characteristics.power(game, o)

        Characteristics.creature?(game, o) and
          if(than == :less, do: power < own, else: power > own)
    end
  end

  defp holds?(game, o, {:power_toughness, p, t}, _caster, _source),
    do:
      Characteristics.creature?(game, o) and
        Characteristics.power_toughness(game, o) == {p, t}

  # "With the greatest power among creatures on the battlefield": none has more.
  defp holds?(game, o, {:greatest_power, :all}, _caster, _source) do
    Characteristics.creature?(game, o) and
      Enum.all?(
        Characteristics.creatures(game),
        &(Characteristics.power(game, &1) <= Characteristics.power(game, o))
      )
  end

  # Among the creatures and planeswalkers its controller controls (Break Under Pressure).
  defp holds?(game, o, :greatest_mana_value, _caster, _source) do
    Enum.all?(game.battlefield, fn other ->
      other.controller != o.controller or
        Enum.all?([:creature, :planeswalker], &(&1 not in Characteristics.types(game, other))) or
        mana_value(game, other) <= mana_value(game, o)
    end)
  end

  # 903.3: no game here has commanders.
  defp holds?(_game, _o, :commander, _caster, _source), do: false

  # 702.95: not paired with another creature.
  defp holds?(game, o, :unpaired, _caster, _source), do: not Characteristics.paired?(game, o)

  # Of the creatures its controller controls (bolster, 701.39a).
  defp holds?(game, o, :least_toughness, _caster, _source) do
    Characteristics.creature?(game, o) and
      Enum.all?(
        Characteristics.creatures(game),
        &(&1.controller != o.controller or
            Characteristics.toughness(game, &1) >= Characteristics.toughness(game, o))
      )
  end

  defp holds?(game, o, :power_above_base, _caster, _source) do
    Characteristics.creature?(game, o) and
      Characteristics.power(game, o) > elem(Characteristics.base_power_toughness(game, o), 0)
  end

  # Before X is chosen, any mana value might do.
  defp holds?(_game, _o, {kind, :x}, _caster, _source)
       when kind in [:mana_value, :max_mana_value, :min_mana_value],
       do: true

  # 601.2h: the mana spent to cast the source.
  defp holds?(game, o, {:max_mana_value, {:mana_spent, :self}}, _caster, source) do
    case permanent_of(game, source) do
      %{spent: spent} -> mana_value(game, o) <= Enum.sum(Map.values(spent))
      _ -> false
    end
  end

  defp holds?(game, o, {:max_mana_value, n}, _caster, _source),
    do: mana_value(game, o) <= n

  defp holds?(game, o, {:min_mana_value, n}, _caster, _source),
    do: mana_value(game, o) >= n

  defp holds?(game, o, :colourless, _caster, _source),
    do: Characteristics.colours(game, o) == []

  defp holds?(game, o, :has_activated_abilities, _caster, _source),
    do: Characteristics.abilities(game, o) != []

  # 201.2: named unlike what was sacrificed for the cost being paid.
  defp holds?(game, o, :unlike_sacrificed, _caster, _source) do
    case Map.get(game, :pending) do
      {:casting, _, id, _, _} ->
        game.events
        |> Enum.take_while(&(not match?({:activate, _, _, ^id}, &1)))
        |> Enum.all?(&(not match?({:sacrifice, _, name, _} when name == o.card.name, &1)))

      _ ->
        true
    end
  end

  defp holds?(game, o, :coloured, _caster, _source),
    do: Characteristics.colours(game, o) != []

  defp holds?(game, o, :multicoloured, _caster, _source),
    do: length(Characteristics.colours(game, o)) > 1

  defp holds?(game, o, :monocoloured, _caster, _source),
    do: length(Characteristics.colours(game, o)) == 1

  defp holds?(game, o, :historic, _caster, _source) do
    historic?(
      Characteristics.types(game, o),
      Characteristics.supertypes(game, o),
      Characteristics.subtypes(game, o)
    )
  end

  defp holds?(_game, o, :kicked, _caster, _source), do: o.kicked
  defp holds?(_game, _o, :permanent, _caster, _source), do: true

  defp holds?(game, o, {:mana_value, {:source_counters, kind}}, _caster, source),
    do: mana_value(game, o) == source_counters(game, source, kind)

  defp holds?(game, o, {:mana_value, n}, _caster, _source), do: mana_value(game, o) == n

  defp holds?(game, o, {:without, keyword}, _caster, _source),
    do: not Characteristics.has?(game, o, keyword)

  defp holds?(game, o, {:with, :toxic}, _caster, _source),
    do: Enum.any?(Characteristics.keywords(game, o), &match?({:toxic, _}, &1))

  defp holds?(game, o, {:with, keyword}, _caster, _source),
    do: Characteristics.has?(game, o, keyword)

  defp holds?(_game, o, :untapped, _caster, _source), do: not o.tapped

  # 700.9: modified, with a counter on it, equipped, or enchanted by an Aura its controller
  # controls.
  # 709.5: a Room with a door still locked.
  defp holds?(_game, o, :locked_door, _caster, _source), do: Card.locked_doors(o.card) != []
  defp holds?(_game, o, :face_down, _caster, _source), do: o.card.face_down
  # (A face-down one has no abilities, 708.2a.)
  defp holds?(_game, o, :with_morph, _caster, _source),
    do: not o.card.face_down and (o.card.morph not in [nil, []] or o.card.morph_cost != nil)

  defp holds?(game, o, :within_controllers_graveyard, _caster, _source),
    do: mana_value(game, o) <= yard(game, o.controller)

  # 303.4: enchanted, with an Aura attached to it; `{:enchanted_by, :you}`, one of theirs.
  defp holds?(game, o, :enchanted, _caster, _source),
    do: Enum.any?(game.battlefield, &(&1.attached_to == o.id and :aura in &1.card.subtypes))

  defp holds?(game, o, {:enchanted_by, :you}, caster, _source) do
    Enum.any?(
      game.battlefield,
      &(&1.attached_to == o.id and &1.controller == caster and :aura in &1.card.subtypes)
    )
  end

  # "That doesn't have the same name as a token you control" (201.2).
  defp holds?(game, o, {:unlike, requirement}, caster, _source) do
    not Enum.any?(
      game.battlefield,
      &(&1.id != o.id and &1.card.name == o.card.name and not &1.card.face_down and
          matches?(game, &1, requirement, caster, nil))
    )
  end

  defp holds?(_game, o, :suspected, _caster, _source), do: o.suspected
  defp holds?(_game, o, :renowned, _caster, _source), do: o.renowned
  defp holds?(_game, o, :monstrous, _caster, _source), do: o.monstrous

  # Face up, with disguise.
  defp holds?(_game, o, :disguised, _caster, _source),
    do: o.card.disguise and not o.card.face_down

  # "Other than enchanted creature": not what the source is attached to.
  defp holds?(game, o, :not_host, _caster, source),
    do: match?(%{attached_to: host} when host != o.id, permanent_of(game, source))

  defp holds?(game, o, :modified, _caster, _source), do: Characteristics.modified?(game, o)

  defp holds?(game, o, :attacking, _caster, _source), do: o.id in game.attackers

  defp holds?(game, o, :nonattacking, _caster, _source), do: o.id not in game.attackers

  # 509.1h: a creature blocking, or one that's blocked.
  defp holds?(game, o, :blocking_or_blocked, _caster, _source),
    do: Enum.any?(game.blocks, fn {blocker, attacker} -> o.id in [blocker, attacker] end)

  # (The other way round: the one the source is attached to.)
  defp holds?(game, o, :host_of_source, _caster, source) do
    aura = source && Enum.find(game.battlefield, &(&1.id == source))
    aura != nil and aura.attached_to == o.id
  end

  defp holds?(_game, o, :attached_to_source, _caster, source),
    do: source != nil and o.attached_to == source

  # 509.1h: an attacker something was declared to block.
  defp holds?(game, o, :blocked, _caster, _source),
    do: Enum.any?(game.blocks, fn {_, attacker} -> attacker == o.id end)

  # "Blocking ~", "blocked by ~", or either.
  defp holds?(game, o, {:combat_with, how, who}, _caster, source) do
    id = with({:permanent, id} <- who, do: id, else: (_ -> source))

    Enum.any?(game.blocks, fn {blocker, attacker} ->
      (how != :blocked_by and {blocker, attacker} == {o.id, id}) or
        (how != :blocking and {blocker, attacker} == {id, o.id})
    end)
  end

  # Counters of that kind the player put on it this turn (122.6a).
  defp holds?(game, o, {:counters_put_this_turn, kind}, caster, _source) do
    id = o.id

    game
    |> Doppelgang.State.this_turn()
    |> Enum.any?(&match?({:counters, ^id, ^kind, n, ^caster} when n > 0, &1))
  end

  # "With mana value of the chosen quality" (0 is even).
  defp holds?(game, o, {:mana_value_parity, parity}, _caster, _source),
    do: rem(mana_value(game, o), 2) == if(parity == :odd, do: 1, else: 0)

  defp holds?(game, o, {:min_power_or_toughness, n}, _caster, _source),
    do:
      Characteristics.creature?(game, o) and
        (Characteristics.power(game, o) >= n or Characteristics.toughness(game, o) >= n)

  # The greatest mana value among its controller's permanents of those types.
  defp holds?(game, o, {:greatest_mana_value, types}, _caster, _source) do
    value = mana_value(game, o)

    not Enum.any?(
      game.battlefield,
      &(&1.controller == o.controller and mana_value(game, &1) > value and
          Enum.any?(Characteristics.types(game, &1), fn t -> t in types end))
    )
  end

  # 506.5: attacking alone, the only creature attacking.
  defp holds?(game, o, :attacking_alone, _caster, _source), do: game.attackers == [o.id]

  # 301.5: equipped, with an Equipment attached to it.
  defp holds?(game, o, :equipped, _caster, _source), do: Characteristics.equipped?(game, o)

  defp holds?(game, o, :entered_this_turn, _caster, _source), do: o.entered == game.turn

  # 508.5: a creature attacking an opponent of the caster's, not a planeswalker or battle.
  defp holds?(game, o, :attacks_opponent, caster, _source),
    do:
      o.id in game.attackers and o.controller == caster and
        not is_map_key(game.attack_targets, o.id)

  # 702.185: cast for its warp cost.
  defp holds?(_game, o, :warped, _caster, _source), do: o.cast_with == :warp

  defp holds?(game, o, :attacked_this_turn, _caster, _source) do
    game
    |> Doppelgang.State.this_turn()
    |> Enum.any?(fn
      {:attack, _p, attackers} -> Enum.any?(attackers, &(elem(&1, 0) == o.id))
      _ -> false
    end)
  end

  # 120.1: it was the source of damage dealt this turn.
  defp holds?(game, o, :dealt_damage_as_source_this_turn, _caster, _source) do
    game
    |> Doppelgang.State.this_turn()
    |> Enum.any?(fn
      {:deals_damage, id, n, _kind} -> id == o.id and n > 0
      _ -> false
    end)
  end

  # 120.3: dealt damage, even if it's been removed since or was dealt as counters.
  defp holds?(game, o, :dealt_damage_this_turn, _caster, _source) do
    target = {:permanent, o.id}

    game
    |> Doppelgang.State.this_turn()
    |> Enum.any?(fn
      {kind, _source, ^target, n} when kind in [:damage, :combat_damage] -> n > 0
      _ -> false
    end)
  end

  defp holds?(game, o, :toughness_above_power, _caster, _source) do
    {power, toughness} = Characteristics.power_toughness(game, o)
    Characteristics.creature?(game, o) and toughness > power
  end

  # Not the permanent the source has chosen (`Object.chosen_permanent`).
  defp holds?(game, o, :not_chosen, _caster, source) do
    source = Enum.find(game.battlefield, &(&1.id == source))
    source == nil or source.chosen_permanent != o.id
  end

  defp holds?(_game, o, {:not_ids, ids}, _caster, _source), do: o.id not in ids

  # "With no counters on it".
  defp holds?(game, o, {:not_all, filters}, caster, source),
    do: not Enum.all?(filters, &holds?(game, o, &1, caster, source))

  defp holds?(game, o, {:with_attached, subtype}, _caster, _source),
    do: Enum.any?(game.battlefield, &(&1.attached_to == o.id and subtype in &1.card.subtypes))

  defp holds?(_game, o, {:ids, ids}, _caster, _source), do: o.id in ids

  defp holds?(_game, o, {:attached_to, {:permanent, id}}, _caster, _source),
    do: o.attached_to == id

  defp holds?(_game, _o, {:attached_to, _}, _caster, _source), do: false

  # 113.1: no rules text, printed or gained, or what it had taken away.
  defp holds?(game, o, :no_abilities, _caster, _source) do
    (card_holds?(o.card, :no_abilities) or Characteristics.abilities_lost?(game, o)) and
      Characteristics.keywords(game, o) == [] and Characteristics.abilities(game, o) == [] and
      Characteristics.triggers(game, o) == []
  end

  # "Attached to a creature you control".
  defp holds?(game, o, {:host_is, requirement}, caster, source) do
    case is_integer(o.attached_to) && Enum.find(game.battlefield, &(&1.id == o.attached_to)) do
      %{} = host -> matches?(game, host, requirement, caster, source)
      _ -> false
    end
  end

  defp holds?(game, o, {:min_toughness, n}, _caster, _source),
    do: Characteristics.creature?(game, o) and Characteristics.toughness(game, o) >= n

  # 702.122c: the source was tapped this turn for its crew cost.
  defp holds?(game, o, :crewed_by_source, _caster, source),
    do: {:crewed, source, o.id} in Doppelgang.State.this_turn(game)

  # 702.171c: tapped this turn for the saddle cost of the source.
  defp holds?(game, o, :saddled_source, _caster, source),
    do: {:saddled, o.id, source} in Doppelgang.State.this_turn(game)

  defp holds?(game, o, :controller_dealt_combat_damage_by_source, _caster, source) do
    p = o.controller

    game
    |> Doppelgang.State.this_turn()
    |> Enum.any?(&match?({:combat_damage_to_player, _, ^source, ^p, _}, &1))
  end

  # 702.122c: tapped this turn for the crew cost of the source.
  defp holds?(game, o, :crewed_source, _caster, source),
    do: {:crewed, o.id, source} in Doppelgang.State.this_turn(game)

  # 509.1h: it blocks the source, the source blocks it, or either.
  defp holds?(game, o, {:against_source, how}, _caster, source) do
    Enum.any?(game.blocks, fn {blocker, attacker} ->
      (how in [:blocks, :either] and blocker == o.id and attacker == source) or
        (how in [:blocked, :either] and attacker == o.id and blocker == source)
    end)
  end

  # 509.1h: once blockers are declared.
  defp holds?(game, o, :unblocked, _caster, _source) do
    o.id in game.attackers and not Enum.any?(game.blocks, fn {_, a} -> a == o.id end) and
      game.step in [:declare_blockers, :first_strike_damage, :combat_damage, :end_of_combat]
  end

  defp holds?(game, o, :blocking, _caster, _source),
    do: Enum.any?(game.blocks, fn {b, _} -> b == o.id end)

  defp holds?(game, o, {:not_colour, colour}, _caster, _source),
    do: colour not in Characteristics.colours(game, o)

  defp holds?(game, o, {:not_type, type}, _caster, _source),
    do: type not in Characteristics.types(game, o)

  defp holds?(game, o, {:not_subtype, subtype}, _caster, _source),
    do: subtype not in Characteristics.subtypes(game, o)

  defp holds?(game, o, {:not_supertype, supertype}, _caster, _source),
    do: supertype not in Characteristics.supertypes(game, o)

  defp holds?(game, o, {:supertype, supertype}, _caster, _source),
    do: supertype in Characteristics.supertypes(game, o)

  # 701.54a: "your Ring-bearer".
  defp holds?(game, o, :ring_bearer, caster, _source),
    do: o.controller == caster and Characteristics.ring_bearer?(game, o)

  defp holds?(game, o, {:max_total_power_toughness, n}, _caster, _source),
    do: Characteristics.power(game, o) + Characteristics.toughness(game, o) <= n

  defp holds?(_game, o, {:controller, :you}, caster, _source), do: o.controller == caster
  defp holds?(_game, o, {:owner, :you}, caster, _source), do: o.owner == caster
  defp holds?(_game, o, {:owner, {:player, p}}, _caster, _source), do: o.owner == p
  # 201.2: "named Bruna, the Fading Light".
  defp holds?(game, o, {:named, name}, _caster, _source) when is_binary(name),
    do: Characteristics.name(game, o) == name

  # 201.2a: the target itself, where it has no name for anything to share.
  defp holds?(_game, o, {:named, {:only, id}}, _caster, _source), do: o.id == id

  # "named ~" is the name written on the source, whatever it's called now (201.5).
  defp holds?(game, o, {:named, :self}, _caster, source) do
    written = State.permanent(game, source) || get_in(game.last_known, [source, :object])
    written != nil and Characteristics.name(game, o) == written.card.name
  end

  defp holds?(game, o, {:not_named, :self}, caster, source),
    do: not holds?(game, o, {:named, :self}, caster, source)

  defp holds?(_game, o, {:controller, :opponent}, caster, _source), do: o.controller != caster

  # 303.4: of the player the source is attached to, or was last.
  defp holds?(game, o, {:controller, :enchanted_player}, _caster, source) do
    case State.permanent(game, source) || get_in(game.last_known, [source, :object]) do
      %{attached_to: {:player, p}} -> o.controller == p
      _ -> false
    end
  end

  # 108.3: "permanents you don't own".
  defp holds?(_game, o, {:owner, :opponent}, caster, _source), do: o.owner != caster

  # A player chosen as a target as the spell resolves ("creatures target player controls").
  defp holds?(_game, o, {:controller, {:player, p}}, _caster, _source), do: o.controller == p
  defp holds?(_game, _o, {:controller, nil}, _caster, _source), do: false
  defp holds?(_game, o, :another, _caster, source), do: o.id != source

  # "Of the chosen type": the creature type its source chose as it entered (614.12).
  defp holds?(game, o, :chosen_type, _caster, source) do
    case State.permanent(game, source) || get_in(game.last_known, [source, :object]) do
      %{chosen_type: type} when type != nil ->
        Enum.any?(List.wrap(type), &(&1 in Characteristics.subtypes(game, o)))

      _ ->
        false
    end
  end

  # "Permanents of the chosen color": the one its source chose.
  defp holds?(game, o, :chosen_colour, _caster, source) do
    case Enum.find(game.battlefield, &(&1.id == source)) do
      %{colour: colour} when colour != nil -> colour in Card.colours(o.card)
      _ -> false
    end
  end

  # "With the chosen name", of a permanent.
  defp holds?(game, o, :chosen, caster, source),
    do: holds?(game, o, chosen_filter(game, source), caster, source)

  # "Exile all other Nightmare tokens": other than the token just created.
  defp holds?(game, o, :other_than_token, _caster, _source) do
    case Enum.find(game.events, &match?({:create_token, _, _, _}, &1)) do
      {:create_token, _, _, id} -> o.id != id
      nil -> true
    end
  end

  # "An Equipment that was attached to ~": to the source, or as it last existed.
  defp holds?(game, o, :was_attached_to_source, _caster, source) do
    o.attached_to == source or
      (match?(%{attached: attached} when is_list(attached), game.last_known[source]) and
         Enum.any?(game.last_known[source].attached, &(&1.id == o.id)))
  end

  defp holds?(_game, o, :tapped, _caster, _source), do: o.tapped
  defp holds?(_game, o, {:counter, :any}, _caster, _source), do: map_size(o.counters) > 0
  defp holds?(_game, o, {:counter, kind}, _caster, _source), do: Map.get(o.counters, kind, 0) > 0
  defp holds?(_game, o, {:no_counter, k}, _caster, _source), do: Map.get(o.counters, k, 0) == 0

  defp holds?(game, o, :attacking_or_blocking, _caster, _source),
    do: o.id in game.attackers or Enum.any?(game.blocks, fn {b, _} -> b == o.id end)

  # The permanent an ability on the stack comes from ("another" means not this one).
  defp source(%{ability: %{source: source}}), do: source
  defp source(_object), do: nil

  defp source(_game, nil), do: nil
  defp source(_game, {:source, id}), do: id
  defp source(game, id), do: game.stack |> Enum.find(&(&1.id == id)) |> source()

  # 202.3e: X counts as its chosen value for a spell on the stack, and as 0 elsewhere.
  @doc "A permanent's or spell's mana value (202.3)."
  def mana_value(game, %{x: x, card: card} = o) when x != nil do
    if Enum.any?(game.stack, &(&1.id == o.id)),
      do: Card.mana_value(card, x),
      else: Card.mana_value(card)
  end

  def mana_value(_game, o), do: Card.mana_value(o.card)

  # A spell or ability that targets one of `targeted` (`:you`, or a permanent requirement
  # from `caster`'s point of view).
  defp stack_filters?(game, o, filters, caster) do
    Enum.all?(filters, fn
      :single_target ->
        length(Enum.uniq(Enum.reject(o.targets || [], &is_nil/1))) == 1

      {:targets, targeted} ->
        Enum.any?(o.targets || [], fn
          {:player, p} ->
            :you in targeted and p == caster

          {:permanent, id} ->
            case Enum.find(game.battlefield, &(&1.id == id)) do
              nil -> false
              permanent -> Enum.any?(targeted -- [:you], &matches?(game, permanent, &1, caster))
            end

          _ ->
            false
        end)
    end)
  end
end
