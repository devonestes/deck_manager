defmodule Doppelgang.Archetypes do
  @moduledoc """
  Draft archetypes of a card list, found from card text alone.

  Every face of a card (adventure, back face) gets theme features read from its engine
  terms: what it rewards (`payoff`: the trigger events it waits for) and what it causes
  (`enabler`: the events its effects and costs make happen, by one table keyed on engine
  terms). A theme is such an event family (`:etb`, `:sacrifice`, `:spells`, ...). It also
  gets role features for a game plan (`:removal`, `:cheap_threat`, `:counterspell`, ...).

  `analyse/1` finds, per colour pair, the themes and roles that are over-represented among
  its cards (gold cards of exactly that pair weigh most, then mono-coloured cards of either
  colour; a smoothed log lift against the whole list), the pair's game plan, and each card's
  fit, `theme part + plan part`.
  """

  alias Doppelgang.Card

  @colours [:W, :U, :B, :R, :G]
  @pairs for {a, i} <- Enum.with_index(@colours), b <- Enum.drop(@colours, i + 1), do: {a, b}
  @evasion [:flying, :menace, :trample, :unblockable, :shadow, :fear, :double_strike]
  @smoothing 4.0
  @gold_weight 2.0
  @top_themes 4
  @plan_temperature 0.3

  # Plan => role weights. Negative weights mark roles the plan doesn't want.
  @plans %{
    aggro: %{
      cheap_threat: 1.0,
      wide: 0.9,
      aggressive: 0.7,
      evasive: 0.4,
      burn_face: 0.7,
      removal: 0.25,
      tempo: 0.1,
      finisher: -0.4,
      defensive: -0.5,
      card_adv: -0.1
    },
    tempo: %{
      tempo: 1.0,
      evasive: 0.4,
      counterspell: 0.5,
      cheap_threat: 0.5,
      removal: 0.15,
      card_adv: 0.2,
      defensive: -0.2
    },
    midrange: %{
      removal: 0.5,
      wide: 0.2,
      card_adv: 0.6,
      cheap_threat: 0.3,
      finisher: 0.3,
      defensive: 0.1
    },
    control: %{
      removal: 0.4,
      sweeper: 1.0,
      counterspell: 0.8,
      card_adv: 0.8,
      finisher: 0.4,
      defensive: 0.4,
      cheap_threat: -0.3,
      burn_face: -0.1
    },
    ramp: %{ramp: 1.0, finisher: 0.6, defensive: 0.2, cheap_threat: -0.3}
  }
  @plan_names Map.keys(@plans)
  @roles @plans |> Map.values() |> Enum.flat_map(&Map.keys/1) |> Enum.uniq()

  @doc "The colour pairs, as sorted `{a, b}` in WUBRG order."
  def pairs, do: @pairs

  # --- Features ---------------------------------------------------------------------------

  @doc """
  A card's features: `%{colours: [...], faces: [face]}`, each face `%{name, colours, payoff,
  enabler, roles}` (maps from theme or role to a strength in 0..1). The card's other faces
  are its adventure or other spell face, and its back face.
  """
  def features(%Card{} = card) do
    front = face(card, nil)

    others =
      for key <- [:spell_face, :back],
          ref = Map.get(card, key),
          ref != nil,
          name = if(is_tuple(ref), do: elem(ref, 1), else: ref),
          do: face(Card.get(name), front.colours)

    faces = [front | others]
    %{colours: faces |> Enum.flat_map(& &1.colours) |> Enum.uniq(), faces: faces}
  end

  defp face(card, inherit) do
    colours =
      case {Card.colours(card), inherit} do
        {[], list} when is_list(list) -> list
        {c, _} -> c
      end

    units = units(card)
    terms = units |> Enum.flat_map(& &1.terms) |> Enum.flat_map(&flatten/1)
    {payoff, enabler} = themes(card, units, terms)

    %{
      name: card.name,
      colours: Enum.filter(@colours, &(&1 in colours)),
      payoff: payoff,
      enabler: enabler,
      roles: roles(card, units, terms)
    }
  end

  # The places effects live, each with the targets their indexes refer to.
  defp units(card) do
    spell =
      if card.spell,
        do: [%{kind: :spell, targets: card.spell.targets, terms: [card.spell.effects]}],
        else: []

    triggers =
      for t <- card.triggers,
          do: %{kind: :trigger, when: t.when, targets: t.targets, terms: [t.effects]}

    abilities =
      for a <- card.abilities,
          Map.get(a, :kind) == :activated,
          do: %{
            kind: :ability,
            sorcery: Map.get(a, :sorcery, false),
            targets: a.targets,
            terms: [a.effects],
            cost: a.cost
          }

    spell ++ triggers ++ abilities
  end

  # Every tuple inside a term (effects nest in `may`, `each`, `if`, `delayed`, ...).
  defp flatten(term) when is_list(term), do: Enum.flat_map(term, &flatten/1)

  # Land cards returned to the battlefield are ramp, not something a creature's "enters" gains from.
  defp flatten({:each, what, _})
       when elem(what, 0) in [:card_in_your_graveyard, :card_in_a_graveyard] and
              elem(what, 1) == [:land],
       do: [what]

  defp flatten(term) when is_tuple(term),
    do: [term | term |> Tuple.to_list() |> Enum.flat_map(&flatten/1)]

  defp flatten(term) when is_map(term) and not is_struct(term),
    do: term |> Map.values() |> Enum.flat_map(&flatten/1)

  defp flatten(_), do: []

  # --- Themes -----------------------------------------------------------------------------

  defp themes(card, units, terms) do
    acc = %{payoff: %{}, enabler: %{}}

    acc =
      for(%{when: w} <- units, reduce: acc, do: (acc -> payoffs_of_event(acc, w)))

    acc =
      for(
        %{cost: cost} <- units,
        c <- cost,
        reduce: acc,
        do: (acc -> cost_enablers(acc, c))
      )

    acc = Enum.reduce(terms, acc, &effect_term(&2, &1, card))
    acc = card |> all_terms() |> Enum.reduce(acc, &term_theme(&2, &1))
    acc = card_theme(acc, card)
    acc = Enum.reduce(card.keywords, acc, &keyword(&2, &1))
    acc = static_themes(acc, card)
    {acc.payoff, acc.enabler}
  end

  # Every term anywhere on the card (triggers, statics, conditions, hand abilities, ...).
  defp all_terms(card) do
    card
    |> Map.from_struct()
    |> Map.drop([:text, :name, :original, :whole, :spell_face, :back, :modal_face])
    |> flatten()
  end

  # Themes read from a term wherever it sits.
  defp term_theme(acc, {:graveyard_card_types_at_least, _}), do: put(acc, :payoff, :delirium, 1.0)

  defp term_theme(acc, {:ninjutsu}),
    do: acc |> put(:payoff, :saboteur, 1.0) |> put(:enabler, :saboteur, 0.5)

  defp term_theme(acc, {:each, {kind, opts}, inner})
       when kind in [:creature, :permanent] and is_list(opts) and is_list(inner) do
    buffs? = Enum.any?(inner, &match?({k, _, _, _} when k in [:put_counters, :pump], &1))

    cond do
      not buffs? or Keyword.get(opts, :controller) != :you ->
        acc

      :artifact in types_in(opts) ->
        acc |> put(:payoff, :artifacts, 1.0) |> put(:enabler, :counters, 0.6)

      true ->
        put(acc, :payoff, :go_wide, 0.8)
    end
  end

  defp term_theme(acc, {kind, opts}) when kind in [:creature, :permanent] and is_list(opts) do
    if :artifact in types_in(opts) and Keyword.get(opts, :controller) == :you,
      do: put(acc, :payoff, :artifacts, 0.8),
      else: acc
  end

  defp term_theme(acc, _), do: acc

  # Themes read from the card as a whole: lords, artifact and multi-type creatures.
  defp card_theme(acc, card) do
    acc =
      if Enum.any?(card.statics, fn st ->
           is_map(st) and match?({:your_creatures, _}, st[:affects]) and
             ((st[:power] || 0) > 0 or (st[:keywords] || []) != [])
         end),
         do: put(acc, :payoff, :go_wide, 1.0),
         else: acc

    cond do
      :creature in card.types and :artifact in card.types ->
        acc |> put(:enabler, :artifacts, 1.0) |> put(:enabler, :delirium, 0.8)

      :creature in card.types and length(card.types) >= 2 ->
        put(acc, :enabler, :delirium, 0.8)

      true ->
        acc
    end
  end

  defp put(acc, role, theme, x),
    do: update_in(acc[role], &Map.update(&1, theme, x, fn y -> max(x, y) end))

  # What a trigger waits for.
  defp payoffs_of_event(acc, {:deals_damage, :self, %{to: :player}}),
    do: put(acc, :payoff, :saboteur, 1.0)

  defp payoffs_of_event(acc, {:deals_damage, :self, _}), do: acc

  defp payoffs_of_event(acc, {:deals_damage, {_, _}, _}),
    do: acc |> put(:payoff, :saboteur, 0.5) |> put(:payoff, :attack, 0.5)

  defp payoffs_of_event(acc, {event, subject, _opts}), do: event_payoff(acc, event, subject)
  defp payoffs_of_event(acc, _), do: acc

  defp event_payoff(acc, :enters, :self), do: put(acc, :payoff, :etb, 0.5)

  defp event_payoff(acc, :enters, {_, opts}) do
    types = types_in(opts)

    cond do
      :land in types -> put(acc, :payoff, :landfall, 1.0)
      :artifact in types -> put(acc, :payoff, :artifacts, 1.0)
      true -> acc |> put(:payoff, :creature_enters, 1.0) |> put(:payoff, :go_wide, 0.6)
    end
  end

  defp event_payoff(acc, :leaves, :self), do: put(acc, :payoff, :etb, 0.3)
  defp event_payoff(acc, :leaves, _), do: put(acc, :payoff, :dies, 0.7)
  defp event_payoff(acc, :dies, :self), do: put(acc, :payoff, :dies, 0.4)
  defp event_payoff(acc, :dies, _), do: put(acc, :payoff, :dies, 1.0)

  defp event_payoff(acc, :sacrifice, _),
    do: acc |> put(:payoff, :sacrifice, 1.0) |> put(:payoff, :dies, 0.4)

  defp event_payoff(acc, :exploits, _), do: put(acc, :payoff, :sacrifice, 0.8)

  defp event_payoff(acc, :cast, {_, opts}) do
    types = types_in(opts)

    cond do
      :artifact in types ->
        put(acc, :payoff, :artifacts, 1.0)

      Keyword.has_key?(opts, :not_type) or types -- [:creature] != [] ->
        put(acc, :payoff, :spells, 1.0)

      true ->
        acc
    end
  end

  defp event_payoff(acc, :draw, _), do: put(acc, :payoff, :draw, 1.0)
  defp event_payoff(acc, :discard, _), do: put(acc, :payoff, :discard, 1.0)
  defp event_payoff(acc, :cycle, _), do: put(acc, :payoff, :discard, 0.5)
  defp event_payoff(acc, :counters_put, _), do: put(acc, :payoff, :counters, 1.0)
  defp event_payoff(acc, :attacks, :self), do: put(acc, :payoff, :attack, 0.3)
  defp event_payoff(acc, :attacks, _), do: put(acc, :payoff, :attack, 1.0)
  defp event_payoff(acc, :trains, _), do: put(acc, :payoff, :attack, 0.5)

  defp event_payoff(acc, e, _) when e in [:put_into_graveyard, :to_graveyard, :leaves_graveyard],
    do: put(acc, :payoff, :graveyard, 1.0)

  defp event_payoff(acc, _, _), do: acc

  defp types_in(opts) when is_list(opts) do
    Enum.flat_map(opts, fn
      {:types, ts} when is_list(ts) -> ts
      {:type, t} -> [t]
      {:subtype, :treasure} -> [:artifact]
      {:subtype, :clue} -> [:artifact]
      _ -> []
    end)
  end

  defp types_in(_), do: []

  # What an activated ability's cost causes.
  defp cost_enablers(acc, {k, _}) when k in [:sacrifice_a, :sacrifice],
    do: acc |> put(:enabler, :sacrifice, 1.0) |> put(:enabler, :dies, 0.6)

  defp cost_enablers(acc, :sacrifice), do: put(acc, :enabler, :sacrifice, 0.4)
  defp cost_enablers(acc, {:discard_a, _}), do: put(acc, :enabler, :discard, 0.8)
  defp cost_enablers(acc, {:exile_a, _}), do: put(acc, :enabler, :graveyard, 0.3)
  defp cost_enablers(acc, {:mill, _}), do: put(acc, :enabler, :graveyard, 0.8)

  defp cost_enablers(acc, {k, _, _}) when k in [:remove_counters],
    do: put(acc, :enabler, :counters, 0.4)

  defp cost_enablers(acc, _), do: acc

  # The one table: engine effect term => the events it causes.
  @token_makers [
    :create_tokens,
    :create_tapped_tokens,
    :create_attacking_tokens,
    :create_copies,
    :amass,
    :incubate,
    :mobilize
  ]
  @blinkers [
    :blink,
    :flicker,
    :blink_at_end,
    :exile_return_transformed,
    :return_to_battlefield,
    :return_exiled
  ]

  defp effect_term(acc, {k, _, name} = t, _) when k in @token_makers and is_binary(name),
    do: token_made(acc, t, name)

  defp effect_term(acc, {k, _, _, name} = t, _) when k in @token_makers and is_binary(name),
    do: token_made(acc, t, name)

  defp effect_term(acc, {k, _}, _) when k in @blinkers, do: put(acc, :enabler, :etb, 1.0)
  defp effect_term(acc, {k, _, _}, _) when k in @blinkers, do: put(acc, :enabler, :etb, 1.0)

  defp effect_term(acc, {k, _}, _) when k in @token_makers or k in [:incubate, :amass],
    do: acc |> put(:enabler, :creature_enters, 1.0) |> put(:enabler, :counters, 0.5)

  defp effect_term(acc, {k, _, _} = t, _) when k in @token_makers or k == :mobilize,
    do: token_made(acc, t, nil)

  defp effect_term(acc, {k, _, _, _}, _) when k in [:sacrifice_n, :sacrifice_half],
    do: put(acc, :enabler, :sacrifice, 0.3)

  defp effect_term(acc, {:sacrifice, _}, _), do: put(acc, :enabler, :sacrifice, 0.3)
  defp effect_term(acc, {:exploit, _}, _), do: put(acc, :enabler, :sacrifice, 0.8)

  defp effect_term(acc, {:put_counters, kind, _, _}, _) when kind in [:p1p1, :m1m1],
    do: put(acc, :enabler, :counters, 1.0)

  defp effect_term(acc, {k, _}, _) when k in [:proliferate, :adapt, :endure, :double_counters],
    do: acc |> put(:enabler, :counters, 1.0) |> put(:payoff, :counters, 0.6)

  defp effect_term(acc, {k, _, _}, _)
       when k in [
              :proliferate,
              :adapt,
              :endure,
              :double_counters,
              :move_counters,
              :move_all_counters
            ],
       do: acc |> put(:enabler, :counters, 1.0) |> put(:payoff, :counters, 0.6)

  defp effect_term(acc, {:proliferate}, _), do: put(acc, :enabler, :counters, 1.0)
  defp effect_term(acc, {:enters_with_counters, _}, _), do: put(acc, :enabler, :counters, 0.6)

  defp effect_term(acc, {:draw, _, _}, _), do: put(acc, :enabler, :draw, 0.5)

  defp effect_term(acc, {:connive, _}, _),
    do:
      acc
      |> put(:enabler, :draw, 0.4)
      |> put(:enabler, :discard, 0.6)
      |> put(:enabler, :counters, 0.4)

  defp effect_term(acc, {k, _, _}, _) when k in [:discard, :discard_hand],
    do: put(acc, :enabler, :discard, 1.0)

  defp effect_term(acc, {:discard_hand, _}, _), do: put(acc, :enabler, :discard, 1.0)

  defp effect_term(acc, {:mill, _, who}, _) do
    acc = put(acc, :enabler, :graveyard, 1.0)
    if who == :you, do: put(acc, :enabler, :delirium, 0.8), else: acc
  end

  defp effect_term(acc, {:surveil, _, _}, _),
    do: acc |> put(:enabler, :graveyard, 0.5) |> put(:enabler, :delirium, 0.5)

  defp effect_term(acc, {k, _}, _)
       when k in [:return_card, :may_cast_from_graveyard, :exile_graveyard],
       do: put(acc, :payoff, :graveyard, 0.8)

  defp effect_term(acc, {:gain_life, _, _}, _), do: put(acc, :enabler, :lifegain, 1.0)
  defp effect_term(acc, {:gain_life_equal_to, _, _}, _), do: put(acc, :enabler, :lifegain, 1.0)
  defp effect_term(acc, {:search_land, _, _}, _), do: put(acc, :enabler, :landfall, 0.8)
  defp effect_term(acc, {:get_energy, _}, _), do: put(acc, :enabler, :energy, 1.0)
  defp effect_term(acc, {:pay_any_energy, _}, _), do: put(acc, :payoff, :energy, 1.0)
  defp effect_term(acc, {:copy_spell, _}, _), do: put(acc, :payoff, :spells, 1.0)
  defp effect_term(acc, {:additional_combat}, _), do: put(acc, :enabler, :attack, 0.8)

  defp effect_term(acc, {k, _}, _) when k in [:pump_attackers, :saddle, :mobilize],
    do: put(acc, :enabler, :attack, 0.6)

  defp effect_term(acc, {:grant, kw, _}, _) when is_list(kw) do
    if :haste in kw, do: put(acc, :enabler, :attack, 0.5), else: acc
  end

  # Whatever its shape, a term that does what an older one does (`Doppelgang.Terms`).
  defp effect_term(acc, term, _) when tuple_size(term) > 0, do: effect_head(acc, elem(term, 0))
  defp effect_term(acc, _, _), do: acc

  defp effect_head(acc, k) when k in [:create_role, :empower, :manifest_dread, :manifest_top],
    do: acc |> put(:enabler, :creature_enters, 1.0) |> put(:enabler, :counters, 0.5)

  defp effect_head(acc, k)
       when k in [
              :put_source_counters,
              :move_counters,
              :move_all_counters,
              :distribute,
              :earthbend
            ],
       do: put(acc, :enabler, :counters, 1.0)

  defp effect_head(acc, :sacrifice_each), do: put(acc, :enabler, :sacrifice, 0.3)
  defp effect_head(acc, :choose_from_hand), do: put(acc, :enabler, :discard, 0.5)

  defp effect_head(acc, k)
       when k in [:enchant_put, :graveyard_take, :unearth, :graveyard_adventure],
       do: put(acc, :payoff, :graveyard, 0.8)

  defp effect_head(acc, :get_energy), do: put(acc, :enabler, :energy, 1.0)

  defp effect_head(acc, k) when k in [:copy_spell, :chain_copy],
    do: put(acc, :payoff, :spells, 1.0)

  defp effect_head(acc, k) when k in [:extra_turns, :saddle, :mobilize, :must_attack],
    do: put(acc, :enabler, :attack, 0.6)

  defp effect_head(acc, _), do: acc

  defp token_made(acc, t, name) do
    count = if is_integer(elem(t, 1)), do: elem(t, 1), else: 1

    acc =
      acc
      |> put(:enabler, :creature_enters, 0.7 + min(0.3, 0.1 * count))
      |> put(:enabler, :sacrifice, 0.4)
      |> put(:enabler, :go_wide, if(count >= 2, do: 1.0, else: 0.4))

    case name && token_types(name) do
      types when is_list(types) ->
        cond do
          :artifact in types and :creature not in types ->
            acc
            |> put(:enabler, :artifacts, 1.0)
            |> put(:enabler, :sacrifice, 0.6)
            |> Map.update!(:enabler, &Map.drop(&1, [:creature_enters, :go_wide]))

          :artifact in types ->
            put(acc, :enabler, :artifacts, 0.6)

          :creature not in types ->
            Map.update!(acc, :enabler, &Map.drop(&1, [:creature_enters, :go_wide]))

          true ->
            acc
        end

      _ ->
        acc
    end
  end

  defp token_types(name) do
    Card.get_any(name).types
  rescue
    _ -> nil
  end

  defp keyword(acc, :prowess), do: put(acc, :payoff, :spells, 0.8)
  defp keyword(acc, k) when k in [:lifelink, :extort], do: put(acc, :enabler, :lifegain, 0.6)
  defp keyword(acc, :flash), do: put(acc, :enabler, :instant_speed, 1.0)

  defp keyword(acc, k) when k in [:delve, :escape, :flashback, :dredge, :retrace],
    do: put(acc, :payoff, :graveyard, 0.8)

  defp keyword(acc, :haste), do: put(acc, :enabler, :attack, 0.3)

  defp keyword(acc, k) when k in [:flying, :menace, :unblockable, :shadow, :fear],
    do: put(acc, :enabler, :saboteur, 0.35)

  defp keyword(acc, {k, _}), do: keyword(acc, k)
  defp keyword(acc, _), do: acc

  defp keyword_name(k), do: if(is_tuple(k), do: elem(k, 0), else: k)

  defp static_themes(acc, card) do
    acc =
      Enum.reduce(card.keywords, acc, fn k, a ->
        case keyword_name(k) do
          :flash -> put(a, :enabler, :instant_speed, 1.0)
          _ -> a
        end
      end)

    acc = if card.flashback, do: put(acc, :payoff, :graveyard, 0.8), else: acc
    acc = if card.escape, do: put(acc, :payoff, :graveyard, 0.8), else: acc
    acc = if map_size(card.enters_with) > 0, do: put(acc, :enabler, :counters, 0.6), else: acc
    acc = if card.graveyard_abilities != [], do: put(acc, :payoff, :graveyard, 0.8), else: acc
    acc = if card.extra_land_plays > 0, do: put(acc, :enabler, :landfall, 1.0), else: acc

    cond do
      :instant in card.types ->
        acc |> put(:enabler, :instant_speed, 0.35) |> put(:enabler, :spells, 0.3)

      :sorcery in card.types ->
        put(acc, :enabler, :spells, 0.3)

      :artifact in card.types and :creature not in card.types ->
        put(acc, :enabler, :artifacts, 0.4)

      true ->
        acc
    end
  end

  # --- Roles ------------------------------------------------------------------------------

  defp roles(card, units, terms) do
    mv = Card.mana_value(card)
    creature? = Card.creature?(card)
    power = if is_integer(card.power), do: card.power, else: 0
    toughness = if is_integer(card.toughness), do: card.toughness, else: 0
    kws = Enum.map(card.keywords, &keyword_name/1)
    evasive? = Enum.any?(kws, &(&1 in @evasion))

    acc = %{}

    acc =
      if creature? do
        acc
        |> role_threat(mv, power, kws, evasive?)
        |> role_finisher(mv, power, evasive?)
        |> role_defensive(power, toughness, kws)
        |> role_flash_body(mv, kws)
      else
        acc
      end

    attacker? =
      creature? and
        (:haste in kws or :attacks_each_combat in kws or :first_strike in kws or
           Enum.any?(units, &match?(%{kind: :trigger, when: {:attacks, :self, _}}, &1)))

    acc = if attacker?, do: role(acc, :aggressive, if(mv <= 3, do: 0.9, else: 0.5)), else: acc
    acc = if creature? and evasive? and mv <= 4, do: role(acc, :evasive, 0.7), else: acc

    acc =
      if Enum.any?(card.statics, &(is_map(&1) and match?({:your_creatures, _}, &1[:affects]))),
        do: role(acc, :wide, 0.8),
        else: acc

    acc =
      Enum.reduce(terms, acc, fn
        {:create_tokens, n, _}, a when is_integer(n) and n >= 2 -> role(a, :wide, 0.8)
        _, a -> a
      end)

    acc = Enum.reduce(units, acc, &unit_roles(&2, &1))
    acc = Enum.reduce(terms, acc, &term_roles(&2, &1, units))
    acc = if :land in card.types, do: acc, else: role_ramp(acc, card, terms)
    acc = if creature? and etb_value?(units), do: role(acc, :card_adv, 0.5), else: acc
    acc = if :instant in card.types and mv <= 2, do: role(acc, :tempo, 0.2), else: acc
    Map.take(acc, @roles)
  end

  defp role(acc, r, x), do: Map.update(acc, r, x, &max(&1, x))

  defp role_threat(acc, mv, power, kws, evasive?) do
    bonus = if(evasive? or :haste in kws, do: 0.2, else: 0.0)

    cond do
      mv <= 3 and power >= 1 ->
        role(
          acc,
          :cheap_threat,
          min(
            1.0,
            0.4 + if(power >= mv, do: 0.3, else: 0.0) + bonus + if(mv <= 2, do: 0.1, else: 0.0)
          )
        )

      mv == 4 and evasive? and power >= 3 ->
        role(acc, :cheap_threat, 0.3)

      true ->
        acc
    end
  end

  defp role_finisher(acc, mv, power, evasive?) do
    cond do
      mv >= 5 and (power >= 4 or evasive?) -> role(acc, :finisher, 1.0)
      mv >= 5 -> role(acc, :finisher, 0.5)
      mv == 4 and power >= 4 -> role(acc, :finisher, 0.3)
      true -> acc
    end
  end

  defp role_defensive(acc, power, toughness, kws) do
    cond do
      :defender in kws -> role(acc, :defensive, 1.0)
      :reach in kws -> role(acc, :defensive, 0.5)
      toughness >= power + 2 -> role(acc, :defensive, 0.7)
      true -> acc
    end
  end

  defp role_flash_body(acc, mv, kws) do
    if :flash in kws, do: role(acc, :tempo, if(mv <= 3, do: 0.7, else: 0.4)), else: acc
  end

  defp role_ramp(acc, card, terms) do
    acc =
      if Enum.any?(card.abilities, &(Map.get(&1, :kind) == :mana)),
        do: role(acc, :ramp, 1.0),
        else: acc

    acc = if card.extra_land_plays > 0, do: role(acc, :ramp, 0.6), else: acc

    Enum.reduce(terms, acc, fn
      {:add_mana, _, _}, a -> role(a, :ramp, 0.6)
      {:search_land, _, _}, a -> role(a, :ramp, 0.8)
      {:create_tokens, _, "Treasure"}, a -> role(a, :ramp, 0.5)
      _, a -> a
    end)
  end

  defp etb_value?(units) do
    Enum.any?(units, fn
      %{kind: :trigger, when: {:enters, :self, _}, terms: terms} ->
        terms
        |> flatten()
        |> Enum.any?(
          &match?(
            {k, _, _} when k in [:draw, :create_tokens, :put_counters, :damage, :search_land],
            &1
          )
        ) or
          terms
          |> flatten()
          |> Enum.any?(&match?({k, _} when k in [:destroy, :exile, :return_to_hand], &1))

      _ ->
        false
    end)
  end

  defp unit_roles(acc, %{kind: kind, targets: targets, terms: terms}) do
    scale = if kind == :spell, do: 1.0, else: 0.8
    terms |> Enum.flat_map(&flatten/1) |> Enum.reduce(acc, &removal_term(&2, &1, targets, scale))
  end

  defp removal_term(acc, {:destroy, i}, ts, s) when is_integer(i),
    do: target_removal(acc, Enum.at(ts, i), s)

  defp removal_term(acc, {:exile, i}, ts, s) when is_integer(i),
    do: target_removal(acc, Enum.at(ts, i), s)

  defp removal_term(acc, {:gain_control, i}, ts, s) when is_integer(i),
    do: target_removal(acc, Enum.at(ts, i), s)

  defp removal_term(acc, {:fight, i, _}, ts, s) when is_integer(i),
    do: target_removal(acc, Enum.at(ts, i), 0.8 * s)

  defp removal_term(acc, {:bite, i, _, _}, ts, s) when is_integer(i),
    do: target_removal(acc, Enum.at(ts, i), 0.8 * s)

  defp removal_term(acc, {:bites, _, i}, ts, s) when is_integer(i),
    do: target_removal(acc, Enum.at(ts, i), 0.8 * s)

  defp removal_term(acc, {:pump, p, t, i}, ts, s)
       when is_integer(i) and (p < 0 or t < 0 or is_tuple(p)),
       do:
         if(negative?(p) or negative?(t),
           do: target_removal(acc, Enum.at(ts, i), 0.8 * s),
           else: acc
         )

  defp removal_term(acc, {:damage, _, i}, ts, s) when is_integer(i) do
    case target_kind(Enum.at(ts, i)) do
      :any -> acc |> role(:burn_face, s) |> role(:removal, 0.9 * s)
      :player -> role(acc, :burn_face, s)
      :creature -> role(acc, :removal, 0.9 * s)
      _ -> acc
    end
  end

  defp removal_term(acc, {:damage, _, who}, _, s) when who in [:each_opponent, :event_player],
    do: role(acc, :burn_face, 0.7 * s)

  defp removal_term(acc, {:lose_life, _, :each_opponent}, _, s),
    do: role(acc, :burn_face, 0.4 * s)

  defp removal_term(acc, {:return_to_hand, i}, ts, s) when is_integer(i) do
    if target_kind(Enum.at(ts, i)) == :creature, do: role(acc, :tempo, 0.8 * s), else: acc
  end

  defp removal_term(acc, {:tap, i}, ts, s) when is_integer(i) do
    if target_kind(Enum.at(ts, i)) == :creature, do: role(acc, :tempo, 0.5 * s), else: acc
  end

  defp removal_term(acc, {:counter, _}, _, _),
    do: acc |> role(:counterspell, 1.0) |> role(:tempo, 0.4)

  defp removal_term(acc, {:counter, _, _}, _, _),
    do: acc |> role(:counterspell, 1.0) |> role(:tempo, 0.4)

  defp removal_term(acc, {:counter_unless_pays, _, _}, _, _),
    do: acc |> role(:counterspell, 0.7) |> role(:tempo, 0.5)

  defp removal_term(acc, {:counter_unless_pays, _, _, _}, _, _),
    do: acc |> role(:counterspell, 0.7) |> role(:tempo, 0.5)

  defp removal_term(acc, {k, _}, _, _) when k in [:blink, :flicker, :blink_at_end],
    do: role(acc, :tempo, 0.4)

  defp removal_term(acc, {k, _, _}, _, _) when k in [:blink_at_end, :flicker],
    do: role(acc, :tempo, 0.4)

  defp removal_term(acc, {k, i}, ts, s)
       when k in [:exile_until, :top_or_bottom, :shuffle_into_library] and is_integer(i),
       do: target_removal(acc, Enum.at(ts, i), if(k == :exile_until, do: 0.9 * s, else: 0.8 * s))

  defp removal_term(acc, {:sacrifice_each, _, _}, _, s), do: role(acc, :removal, 0.6 * s)

  defp removal_term(acc, {k, i}, ts, s) when k in [:detain, :skip_untap] and is_integer(i) do
    if target_kind(Enum.at(ts, i)) == :creature, do: role(acc, :tempo, 0.5 * s), else: acc
  end

  defp removal_term(acc, _, _, _), do: acc

  defp negative?(n) when is_integer(n), do: n < 0
  defp negative?({:minus, _}), do: true
  defp negative?(_), do: false

  # Removal of an opponent's permanent; of your own (blink, pump) it isn't.
  defp target_removal(acc, spec, s) do
    case target_kind(spec) do
      k when k in [:creature, :any] -> role(acc, :removal, s)
      _ -> acc
    end
  end

  defp target_kind(:any), do: :any
  defp target_kind(k) when k in [:player, :opponent], do: :player

  defp target_kind({head, opts})
       when head in [:creature, :permanent, :planeswalker, :attacking_creature] and is_list(opts),
       do: if(Keyword.get(opts, :controller) == :you, do: :own, else: :creature)

  defp target_kind(k) when k in [:creature, :permanent, :planeswalker], do: :creature
  defp target_kind(_), do: :other

  # Sweepers: an `each` over creatures that kills or shrinks them.
  defp term_roles(acc, {:each, {:creature, opts}, inner}, _) when is_list(inner) do
    own_only? = is_list(opts) and Keyword.get(opts, :controller) == :you

    kills? =
      Enum.any?(inner, &match?({k, _} when k in [:destroy, :exile], &1)) or
        Enum.any?(inner, &match?({:damage, _, _}, &1)) or
        Enum.any?(inner, &match?({:pump, n, _, _} when is_integer(n) and n < 0, &1))

    if kills? and not own_only?, do: role(acc, :sweeper, 1.0), else: acc
  end

  defp term_roles(acc, {k, _, _}, _) when k in [:draw], do: role(acc, :card_adv, 0.4)

  defp term_roles(acc, {:draw, n, :you}, _) when is_integer(n) and n >= 2,
    do: role(acc, :card_adv, 1.0)

  defp term_roles(acc, {k, _, _}, _) when k in [:dig, :look_top], do: role(acc, :card_adv, 0.7)

  defp term_roles(acc, {k, _}, _) when k in [:dig, :may_play_exiled, :look_top],
    do: role(acc, :card_adv, 0.7)

  defp term_roles(acc, {:exile_top, _, :you}, _), do: role(acc, :card_adv, 0.7)
  defp term_roles(acc, {:may_play_exiled, _, _}, _), do: role(acc, :card_adv, 0.7)
  defp term_roles(acc, {:connive, _}, _), do: role(acc, :card_adv, 0.5)
  defp term_roles(acc, {k, _, _}, _) when k in [:scry, :surveil], do: role(acc, :card_adv, 0.2)
  defp term_roles(acc, {:gain_life, _, :you}, _), do: role(acc, :defensive, 0.5)

  defp term_roles(acc, {:create_tokens, n, name}, _)
       when is_integer(n) and n >= 2 and is_binary(name),
       do: role(acc, :card_adv, 0.5)

  defp term_roles(acc, term, _)
       when tuple_size(term) > 0 and
              elem(term, 0) in [
                :may_play_exiled,
                :put_from_among,
                :cascade,
                :discover,
                :reveal_top_to_hand
              ],
       do: role(acc, :card_adv, 0.7)

  defp term_roles(acc, _, _), do: acc

  # --- Statistics -------------------------------------------------------------------------

  @doc """
  The archetypes of `cards` (`Doppelgang.Card` structs; lands and duplicates are left out):
  `%{pair => %{themes: [{theme, score}], plan: [{plan, share}], fits: [{name, fit, theme_part,
  plan_part, reason}]}}`, for each colour pair `{a, b}`.
  """
  def analyse(cards) do
    cards = cards |> Enum.reject(&Card.land?/1) |> Enum.uniq_by(& &1.name)
    infos = for c <- cards, do: %{card: c, features: features(c)}
    infos = Enum.map(infos, &Map.put(&1, :vec, vectors(&1.features)))
    base = base_rates(infos)

    pair_themes = Map.new(@pairs, &{&1, pair_scores(infos, &1, base, :themes)})

    # A theme matters more to the pair it is strongest in (flash is the blue-green deck's, not
    # every blue pair's).
    theme_max =
      for {_, ts} <- pair_themes, {t, s} <- ts, reduce: %{} do
        acc -> Map.update(acc, t, s, &max(&1, s))
      end

    per_pair =
      for pair <- @pairs, into: %{} do
        weights = Enum.map(infos, &{&1, weight(&1.features.colours, pair)})
        themes = pair_themes[pair]
        roles = pair_scores(infos, pair, base, :roles)
        plan = plan_shares(weights, infos, roles, themes)

        top =
          themes
          |> Enum.filter(fn {_, s} -> s > 0.08 end)
          |> Enum.take(@top_themes)
          |> Enum.map(fn {t, s} -> {t, s * (0.5 + 0.5 * s / theme_max[t])} end)

        enablers = enabler_mass(weights)

        fits =
          infos
          |> Enum.map(&fit(&1, pair, top, plan, enablers))
          |> Enum.filter(fn {_, fit, _, _, _} -> fit > 0 end)

        {pair, %{themes: Enum.take(themes, 6), plan: plan, fits: fits, roles: roles}}
      end

    # A card belongs most where it fits best: its fit in other pairs is discounted by
    # how far it is from its best pair.
    best =
      for {_, %{fits: fits}} <- per_pair, {name, fit, _, _, _} <- fits, reduce: %{} do
        acc -> Map.update(acc, name, fit, &max(&1, fit))
      end

    for {pair, data} <- per_pair, into: %{} do
      fits =
        data.fits
        |> Enum.map(fn {name, fit, t, p, why} ->
          k = 0.4 + 0.6 * fit / best[name]
          {name, Float.round(fit * k, 3), Float.round(t * k, 3), Float.round(p * k, 3), why}
        end)
        |> Enum.sort_by(fn {name, fit, _, _, _} -> {-fit, name} end)

      {pair, %{data | fits: fits}}
    end
  end

  @doc "`analyse/1` reduced to `%{pair => [{card_name, fit}]}`."
  def fits(cards) do
    for {pair, %{fits: fits}} <- analyse(cards),
        into: %{},
        do: {pair, Enum.map(fits, fn {n, f, _, _, _} -> {n, f} end)}
  end

  # Card weight for a pair: gold of exactly the pair counts most; mono of either colour; colourless a little.
  defp weight([], _), do: 0.5
  defp weight([c], {a, b}) when c in [a, b], do: 1.0
  defp weight([c1, c2], {a, b}) when c1 in [a, b] and c2 in [a, b], do: @gold_weight
  defp weight(_, _), do: 0.0

  # A card's strength per theme (payoff and enabler, best face) and per role.
  defp vectors(%{faces: faces}) do
    themes =
      for f <- faces,
          {t, x} <- Map.merge(f.payoff, f.enabler, fn _, a, b -> max(a, b) end),
          reduce: %{} do
        acc -> Map.update(acc, t, x, &max(&1, x))
      end

    roles =
      for f <- faces, {r, x} <- f.roles, reduce: %{} do
        acc -> Map.update(acc, r, x, &max(&1, x))
      end

    %{themes: themes, roles: roles}
  end

  defp base_rates(infos) do
    n = length(infos)

    for kind <- [:themes, :roles], into: %{} do
      sums =
        Enum.reduce(infos, %{}, fn %{vec: vec}, acc ->
          Enum.reduce(vec[kind], acc, fn {k, x}, a -> Map.update(a, k, x, &(&1 + x)) end)
        end)

      {kind, Map.new(sums, fn {k, s} -> {k, max(s / n, 0.005)} end)}
    end
  end

  # Smoothed log lift of each theme (or role) among the pair's weighted cards, sorted high to low.
  defp pair_scores(infos, pair, base, kind) do
    {a, b} = pair
    full = lifts(Enum.map(infos, &{&1, weight(&1.features.colours, pair)}), base, kind)
    only_a = lifts(Enum.map(infos, &{&1, mono_weight(&1.features.colours, a)}), base, kind)
    only_b = lifts(Enum.map(infos, &{&1, mono_weight(&1.features.colours, b)}), base, kind)

    # A theme gold cards signpost counts in full only if the mono cards of both colours back it.
    for {k, score} <- full do
      backing = min(only_a[k], only_b[k])
      support = 0.4 + 0.6 * max(0.0, min(1.0, backing / 0.4))
      {k, Float.round(if(score > 0, do: score * support, else: score), 3)}
    end
    |> Enum.sort_by(fn {k, s} -> {-s, k} end)
  end

  defp mono_weight([], _), do: 0.3
  defp mono_weight([c], c), do: 1.0
  defp mono_weight(_, _), do: 0.0

  # Smoothed log lift of each theme (or role) among the weighted cards.
  defp lifts(weights, base, kind) do
    total = weights |> Enum.map(&elem(&1, 1)) |> Enum.sum()

    mass =
      Enum.reduce(weights, %{}, fn {%{vec: vec}, w}, acc ->
        if w == 0.0,
          do: acc,
          else:
            Enum.reduce(vec[kind], acc, fn {k, x}, a -> Map.update(a, k, w * x, &(&1 + w * x)) end)
      end)

    for {k, b} <- base[kind], into: %{} do
      s = Map.get(mass, k, 0.0)
      rate = (s + @smoothing * b) / (total + @smoothing)
      {k, :math.log(rate / b) * min(1.0, s / 4.0)}
    end
  end

  # How many cards in the pair's colours enable each theme (for how much a payoff there is worth).
  defp enabler_mass(weights) do
    for {%{features: %{faces: faces}}, w} <- weights,
        w > 0.0,
        f <- faces,
        {t, x} <- f.enabler,
        reduce: %{} do
      acc -> Map.update(acc, t, x, &(&1 + x))
    end
  end

  # --- Game plan --------------------------------------------------------------------------

  defp plan_shares(weights, infos, roles, themes) do
    z = Map.new(roles, fn {r, s} -> {r, max(-0.3, min(1.0, s))} end)
    zt = Map.new(themes, fn {t, s} -> {t, max(-1.0, min(1.0, s))} end)
    {d_mv, d_creatures} = curve(weights, infos)

    raw =
      for {plan, table} <- @plans, into: %{} do
        s = for {r, w} <- table, reduce: 0.0, do: (acc -> acc + w * Map.get(z, r, 0.0))
        {plan, s + curve_bonus(plan, d_mv, d_creatures) + theme_bonus(plan, zt)}
      end

    # Softmax, so a plan the pair's cards are poor at loses share to the one they suit.
    exps = Map.new(raw, fn {p, s} -> {p, :math.exp(s / @plan_temperature)} end)
    total = exps |> Map.values() |> Enum.sum()

    exps
    |> Enum.map(fn {p, e} -> {p, Float.round(e / total, 2)} end)
    |> Enum.filter(fn {_, s} -> s >= 0.01 end)
    |> Enum.sort_by(fn {p, s} -> {-s, p} end)
  end

  # How much lower the pair's creatures cost than the list's (positive: faster) and how much
  # more of its cards are creatures.
  defp curve(weights, infos) do
    mv = fn ws ->
      {sum, n, cr, all} =
        Enum.reduce(ws, {0.0, 0.0, 0.0, 0.0}, fn {%{card: c}, w}, {s, n, cr, all} ->
          if Card.creature?(c),
            do: {s + w * Card.mana_value(c), n + w, cr + w, all + w},
            else: {s, n, cr, all + w}
        end)

      {if(n > 0, do: sum / n, else: 3.0), if(all > 0, do: cr / all, else: 0.4)}
    end

    {avg_all, share_all} = mv.(Enum.map(infos, &{&1, 1.0}))
    {avg, share} = mv.(Enum.filter(weights, fn {_, w} -> w > 0.0 end))
    {avg_all - avg, share - share_all}
  end

  # Go-wide and attack-trigger themes are aggressive; saboteurs and flash are tempo.
  defp theme_bonus(:aggro, z),
    do:
      0.8 * Map.get(z, :go_wide, 0.0) + 0.3 * Map.get(z, :attack, 0.0) +
        0.3 * Map.get(z, :saboteur, 0.0)

  defp theme_bonus(:tempo, z),
    do: 0.5 * Map.get(z, :saboteur, 0.0) + 0.3 * Map.get(z, :instant_speed, 0.0)

  defp theme_bonus(_, _), do: 0.0

  defp curve_bonus(:aggro, d, s), do: 0.5 * d + 1.5 * s
  defp curve_bonus(:tempo, d, _), do: 0.2 * d
  defp curve_bonus(:midrange, _, s), do: 0.5 * s
  defp curve_bonus(:control, d, s), do: -0.3 * d - 1.0 * s
  defp curve_bonus(:ramp, d, _), do: -0.5 * d

  # --- Fit --------------------------------------------------------------------------------

  defp compat([], _), do: 0.8
  defp compat([_], {_, _}), do: 0.95
  defp compat(_, _), do: 1.0

  defp face_in_pair?(colours, {a, b}), do: Enum.all?(colours, &(&1 in [a, b]))

  defp fit(%{card: card, features: %{faces: faces}}, pair, top, plan, enablers) do
    parts =
      for f <- faces, face_in_pair?(f.colours, pair) do
        c =
          compat(f.colours, pair) *
            if(length(f.colours) == 2 and f == hd(faces), do: 1.0, else: 1.0)

        {t, why_t} = theme_part(f, top, enablers)
        {p, why_p} = plan_part(f, plan)
        {c * t, c * 0.5 * p, if(t >= 0.5 * p, do: why_t, else: why_p)}
      end

    case Enum.sort_by(parts, fn {t, p, _} -> -(t + p) end) do
      [] ->
        {card.name, 0.0, 0.0, 0.0, :none}

      [{t, p, why} | rest] ->
        extra_t = rest |> Enum.map(&elem(&1, 0)) |> Enum.sum()
        extra_p = rest |> Enum.map(&elem(&1, 1)) |> Enum.sum()
        t = t + 0.25 * extra_t
        p = p + 0.25 * extra_p
        {card.name, Float.round(t + p, 3), Float.round(t, 3), Float.round(p, 3), why}
    end
  end

  defp theme_part(face, top, enablers) do
    max_score = top |> Enum.map(&elem(&1, 1)) |> Enum.max(fn -> 1.0 end)

    contributions =
      for {theme, score} <- top do
        w = 0.5 * min(1.0, score / 0.4) + 0.5 * score / max_score
        e = Map.get(face.enabler, theme, 0.0)
        pay = Map.get(face.payoff, theme, 0.0)
        support = 0.4 + 0.6 * min(1.0, Map.get(enablers, theme, 0.0) / 6.0)
        {theme, w * (e + pay * support)}
      end

    sum = contributions |> Enum.map(&elem(&1, 1)) |> Enum.sum()
    best = contributions |> Enum.map(&elem(&1, 1)) |> Enum.max(fn -> 0.0 end)
    # The pair's main theme counts in full, the others partly: fit follows what a card is for.
    total = best + 0.3 * (sum - best)

    why =
      case Enum.max_by(contributions, &elem(&1, 1), fn -> {:none, 0.0} end) do
        {_, x} when x <= 0.0 -> :none
        {t, _} -> t
      end

    {min(total, 2.2), why}
  end

  defp plan_part(face, plan) do
    contributions =
      for {name, share} <- plan,
          {role, w} <- @plans[name],
          x = Map.get(face.roles, role),
          x != nil do
        {role, share * w * x}
      end

    total = contributions |> Enum.map(&elem(&1, 1)) |> Enum.sum()

    why =
      case Enum.max_by(contributions, &abs(elem(&1, 1)), fn -> {:none, 0.0} end) do
        {_, x} when x == 0.0 -> :none
        {r, _} -> r
      end

    {total, why}
  end

  @doc """
  A card's theme and role strengths, `%{themes: %{theme => 0..1}, roles: %{role => 0..1}}`
  (best face), as `analyse/1` reads it.
  """
  def card_vector(%Card{} = card), do: vectors(features(card))

  @doc "The role weights of a game plan, `%{role => weight}`."
  def plan_roles(plan), do: Map.fetch!(@plans, plan)

  @doc """
  The themes and game plan of a deck list (`Doppelgang.Card` structs, lands left out):
  `%{themes: [{theme, mean strength}], plan: [{plan, share}]}`, both sorted high to low.
  """
  def profile(cards) do
    vecs = cards |> Enum.reject(&Card.land?/1) |> Enum.map(&card_vector/1)
    n = max(length(vecs), 1)

    mean = fn kind ->
      vecs
      |> Enum.flat_map(&Map.to_list(&1[kind]))
      |> Enum.reduce(%{}, fn {k, x}, acc -> Map.update(acc, k, x, &(&1 + x)) end)
      |> Map.new(fn {k, x} -> {k, x / n} end)
    end

    themes = mean.(:themes)
    roles = mean.(:roles)

    raw =
      for {plan, table} <- @plans, into: %{} do
        norm = table |> Map.values() |> Enum.map(&abs/1) |> Enum.sum()
        {plan, Enum.sum(for {r, w} <- table, do: w * Map.get(roles, r, 0.0)) / norm}
      end

    top = raw |> Map.values() |> Enum.max()
    exps = Map.new(raw, fn {p, s} -> {p, :math.exp((s - top) / 0.05)} end)
    total = exps |> Map.values() |> Enum.sum()

    %{
      themes: themes |> Enum.sort_by(fn {t, x} -> {-x, t} end),
      plan:
        exps
        |> Enum.map(fn {p, e} -> {p, e / total} end)
        |> Enum.sort_by(fn {p, e} -> {-e, p} end)
    }
  end

  @plan_names_list @plan_names
  @doc "The themes a card can have."
  def themes,
    do: [
      :etb,
      :creature_enters,
      :go_wide,
      :dies,
      :sacrifice,
      :spells,
      :counters,
      :draw,
      :discard,
      :graveyard,
      :delirium,
      :landfall,
      :artifacts,
      :lifegain,
      :attack,
      :saboteur,
      :energy,
      :instant_speed
    ]

  @doc "The game plans, `:aggro`, `:tempo`, ..."
  def plans, do: @plan_names_list
end
