defmodule Doppelgang.Synergy.Profile do
  @moduledoc """
  What a card causes and what it wants, read from its engine terms once
  (`Doppelgang.Synergy` keeps it).

  A **cause** is an event the card makes happen: `%{ev: event, obj: what it happens to, who:
  whose side, n: how much, freq: how often, mana: what each time costs, opt: whether it's a
  choice, u: which unit of the card makes it}`. `obj` is `{:is, characteristics, origin}`
  (one thing: the card itself as it's cast and enters, `:intrinsic`; a token or copy it
  makes, `:made`; its own source, `:self`), `{:fit, filter}` (something chosen that meets a
  `Doppelgang.Synergy.Filter`) or nil (drawing a card happens to nothing). `freq` is `:once`,
  `:each_turn`, `:reactive` (as often as its trigger is set off), `:repeat_mana` (an ability
  for mana) or `:repeat_free`.

  A **want** is what would make the card better: `%{ev: event, f: filter | :self | nil, who:
  whose, kind: the kind of link feeding it makes, w: weight}`. `f: :self` is a want about the
  card itself ("when this enters", a {T} ability that could be untapped, a spell that could be
  cheaper); it is met by a cause on something chosen that the card fits.

  A **unit** is one thing of the card that happens as a whole: a triggered or activated
  ability, the spell, the card arriving. `needs` is what one more go of it takes: `{:mana,
  n}`, `{:any, wants}` (one of them met) or `:never` (it can't be had again: a cost that uses
  the card up). Loops are found over units.

  Events are the trigger events of `Doppelgang.Oracle.Trigger`, and besides: `:have` (such a
  permanent is on the battlefield), `:gy_card` (such a card is in the graveyard), `:binned` (a
  card of yours goes to the graveyard from hand or library), `:mana`, `:energy`, `:burn`
  (noncombat damage to a player), `:token_made`, `:land_drop`, and the `_obj` events of
  something done to a chosen object (`:untap_obj`, `:return_obj`, `:bounce_obj`, `:copy_obj`,
  `:protect_obj`, `:find_obj`, `:target_obj`, `:attach_obj`, `:pump_obj`, `:grant_kw`,
  `:cheapen`, `:cheapen_ability`).

  Nothing here knows a card by name, and a term it doesn't know adds nothing.
  """

  alias Doppelgang.Card
  alias Doppelgang.Synergy.Filter

  defstruct name: nil,
            attrs: nil,
            causes: %{},
            wants: [],
            units: {},
            cmask: 0,
            imask: 0,
            wmask: 0,
            swmask: 0,
            payoff?: false,
            enabler?: false

  # Every event, for the masks: bit `i` of `cmask` says the card causes event `i` other than by
  # being what it is, of `imask` that it does by being what it is, of `wmask` that it wants or
  # needs it, of `swmask` that it wants it of something narrower than "a creature". Events not
  # listed share the last bit.
  @events ~w(enters have token_made dies leaves sacrifice put_into_graveyard to_graveyard
             to_graveyard_cards exiled returned_to_hand cast counters_put draw discard cycle scry
             surveil mill binned gy_card leaves_graveyard gain_life lose_life burn attacks
             dealt_damage becomes_tapped becomes_untapped land_drop becomes_target mana energy
             untap_obj return_obj reanimate_obj bounce_obj copy_obj protect_obj find_obj target_obj attach_obj
             pump_obj grant_kw cheapen cheapen_ability)a
  @bits @events |> Enum.with_index() |> Map.new()
  @other_bit length(@events)

  @doc "The bit of an event in a profile's masks."
  def bit(ev), do: Bitwise.bsl(1, Map.get(@bits, ev, @other_bit))

  @groups %{
    enters: :trigger_enters,
    token_made: :trigger_token,
    dies: :trigger_leaves,
    leaves: :trigger_leaves,
    sacrifice: :trigger_leaves,
    put_into_graveyard: :trigger_leaves,
    exiled: :trigger_leaves,
    returned_to_hand: :trigger_leaves,
    exploits: :trigger_leaves,
    cast: :trigger_cast,
    counters_put: :trigger_counters,
    counters_removed: :trigger_counters,
    draw: :trigger_cards,
    discard: :trigger_cards,
    cycle: :trigger_cards,
    scry: :trigger_cards,
    surveil: :trigger_cards,
    to_graveyard: :trigger_graveyard,
    to_graveyard_cards: :trigger_graveyard,
    leaves_graveyard: :trigger_graveyard,
    to_exile: :trigger_graveyard,
    mill: :trigger_graveyard,
    gain_life: :trigger_life,
    lose_life: :trigger_life,
    burn: :trigger_life,
    attacks: :trigger_combat,
    blocks: :trigger_combat,
    becomes_blocked: :trigger_combat,
    deals_damage: :trigger_combat,
    dealt_damage: :trigger_combat,
    unblocked: :trigger_combat,
    trains: :trigger_combat,
    becomes_tapped: :trigger_tap,
    becomes_untapped: :trigger_tap,
    land_drop: :trigger_land,
    becomes_target: :trigger_target,
    becomes_attached: :trigger_target,
    becomes_crewed: :trigger_target
  }

  @self_again [:enters, :dies, :leaves, :put_into_graveyard, :sacrifice, :exiled]
  @once_self ~w(enters dies leaves cast put_into_graveyard exploits cycle becomes_monstrous
                transforms exiled returned_to_hand to_graveyard)a
  @turn_self ~w(attacks blocks deals_damage becomes_tapped becomes_untapped trains
                becomes_blocked becomes_crewed unblocked)a
  @by_bodies ~w(attacks blocks becomes_blocked unblocked trains deals_damage becomes_tapped)a
  @evasion ~w(flying menace unblockable shadow fear trample double_strike landwalk
              cant_be_blocked_by cant_be_blocked_by_power)a
  @protective ~w(hexproof indestructible protection shroud ward)a
  @hindering ~w(cant_attack cant_block cant_activate cant_activate_nonmana defender)a
  @harmful_counters ~w(m1m1 stun)a
  @gone [:sacrifice, :dies, :leaves, :put_into_graveyard, :to_graveyard]
  @payoff_kinds ~w(trigger_enters trigger_leaves trigger_cast trigger_counters trigger_cards
                   trigger_graveyard trigger_life trigger_combat trigger_tap trigger_land
                   trigger_target trigger_token trigger_other feeds_replacement pays_sacrifice
                   pays_cards pays_counters pays_tap raises_count meets_condition gives_targets
                   cheapens)a
  @enabling ~w(enters have token_made dies sacrifice counters_put draw discard mill binned
               gain_life lose_life burn mana energy untap_obj return_obj reanimate_obj bounce_obj
               copy_obj
               find_obj cheapen grant_kw land_drop attacks)a

  defguardp is_amount(n)
            when is_integer(n) or (is_tuple(n) and tuple_size(n) == 2 and elem(n, 0) == :amount)

  @doc "The profile of a card (with its other faces'), or an empty one if it can't be read."
  def build(%Card{} = card) do
    faces = [card | other_faces(card)]

    acc =
      Enum.reduce(faces, %{causes: [], wants: [], units: []}, fn face, acc ->
        try do
          face(acc, face)
        rescue
          _ -> acc
        catch
          _, _ -> acc
        end
      end)

    finish(card, acc)
  rescue
    _ -> %__MODULE__{name: card.name, attrs: safe_attrs(card)}
  end

  defp safe_attrs(card) do
    Filter.attrs(card)
  rescue
    _ -> nil
  end

  defp other_faces(card) do
    for key <- [:spell_face, :back, :modal_face],
        ref = Map.get(card, key),
        name = if(is_tuple(ref), do: elem(ref, 1), else: ref),
        is_binary(name),
        name != card.name,
        face = get(name),
        face != nil,
        do: face
  end

  defp get(name) do
    Card.get_any(name)
  rescue
    _ -> nil
  end

  defp finish(card, acc) do
    causes = Enum.reverse(acc.causes)
    wants = acc.wants |> Enum.reverse() |> Enum.uniq()

    units = Enum.reverse(acc.units)
    {intrinsic, others} = Enum.split_with(causes, &match?({:is, _, :intrinsic}, &1.obj))
    needed = for %{needs: needs} <- units, {:any, list} <- needs, w <- list, do: w
    wanted = wants ++ needed
    mana = if Enum.any?(units, &(&1.mana > 0)), do: bit(:mana), else: 0

    %__MODULE__{
      name: card.name,
      attrs: Filter.attrs(card),
      causes: Enum.group_by(causes, & &1.ev),
      wants: wants,
      units: List.to_tuple(units),
      cmask: mask(others),
      imask: mask(intrinsic),
      wmask: Bitwise.bor(mask(wanted), mana),
      swmask: mask(Enum.filter(wanted, &(is_list(&1.f) and Filter.spec(&1.f) > 0))),
      payoff?: Enum.any?(wants, &(&1.f != :self and &1.kind in @payoff_kinds)),
      enabler?: Enum.any?(others, fn c -> c.ev in @enabling end)
    }
  end

  defp mask(list), do: Enum.reduce(list, 0, &Bitwise.bor(&2, bit(&1.ev)))

  ## One face

  defp face(acc, card) do
    attrs = Filter.attrs(card)
    land? = :land in attrs.types
    spell? = card.spell != nil and (:instant in attrs.types or :sorcery in attrs.types)

    acc =
      acc
      |> Map.merge(%{card: card, attrs: attrs, flags: MapSet.new(), ctx: nil})
      |> arrival(card, land?, spell?)

    acc = Enum.reduce(card.triggers || [], acc, &trigger(&2, &1, :battlefield))
    acc = Enum.reduce(card.graveyard_triggers || [], acc, &trigger(&2, &1, :graveyard))
    acc = abilities(acc, card.abilities || [], :battlefield, land?)
    acc = abilities(acc, card.hand_abilities || [], :hand, land?)
    acc = abilities(acc, card.graveyard_abilities || [], :graveyard, land?)
    acc = self_wants(acc, card, land?, spell?)
    Map.drop(acc, [:card, :attrs, :flags, :ctx])
  end

  # The card being cast and arriving, and all that holds while it's there.
  defp arrival(acc, card, land?, true = _spell?) do
    spell = card.spell
    mana = acc.attrs.mv

    again =
      if card.buyback || card.retrace, do: [], else: [{:any, [self_want(:return_obj, :returns)]}]

    freq = if card.buyback || card.retrace, do: :repeat_mana, else: :once

    unit(acc, :spell, again, mana, false, freq, fn acc ->
      acc
      |> cause([:cast, :gy_card], {:is, acc.attrs, :intrinsic}, :you)
      |> with_targets(Map.get(spell, :targets, []), fn acc ->
        acc |> eff(Map.get(spell, :effects, [])) |> target_causes(true)
      end)
      |> casting(card)
      |> permanent_rules(card, land?)
    end)
  end

  defp arrival(acc, card, land?, _spell?) do
    unit(
      acc,
      :arrive,
      [{:any, [self_want(:enters, :retriggers_self)]}],
      0,
      false,
      :once,
      fn acc ->
        acc =
          if land?,
            do: acc,
            else: cause(acc, [:enters, :have, :cast], {:is, acc.attrs, :intrinsic}, :you)

        acc
        |> casting(card)
        |> permanent_rules(card, land?)
      end
    )
  end

  defp casting(acc, card) do
    acc =
      Enum.reduce(List.wrap(card.additional_costs), acc, fn c, acc ->
        cost_emit(acc, c)
      end)

    acc =
      if :X in (card.mana_cost || []) or card.kicker || card.multikicker || card.buyback ||
           card.replicate || card.escalate || card.entwine,
         do: want(acc, :mana, nil, :you, :pays_mana),
         else: acc

    acc = if acc.attrs.mv >= 6, do: want(acc, :mana, nil, :you, :pays_mana, w: 0.5), else: acc

    Enum.reduce(List.wrap(card.cost_reductions), acc, fn
      {_, {:count, req}}, acc ->
        have_want(acc, Filter.from(req), :cheapens)

      {_, {:graveyard_cards, types}}, acc ->
        want(acc, :gy_card, Filter.from({:card_in_your_graveyard, types}), :you, :cheapens)

      {_, {:if, condition}}, acc ->
        condition(acc, condition, :cheapens)

      _, acc ->
        acc
    end)
  end

  defp permanent_rules(acc, card, _land?) do
    acc
    |> keywords(card)
    |> enters_with(card)
    |> attachment(card)
    |> statics(card)
    |> reducers(card)
    |> replacements(card)
    |> others_enter_with(card)
    |> from_graveyard(card)
    |> amounts(card.cda)
    |> then(fn acc ->
      if is_integer(card.extra_land_plays) and card.extra_land_plays > 0,
        do: cause(%{acc | ctx: %{acc.ctx | freq: :each_turn}}, [:land_drop], nil, :you),
        else: acc
    end)
  end

  defp keywords(acc, _card) do
    turn = %{acc | ctx: %{acc.ctx | freq: :each_turn}}

    acc =
      Enum.reduce(acc.attrs.kws, turn, fn
        :prowess, acc ->
          want(acc, :cast, Filter.from({:spell, [not_type: :creature]}), :you, :trigger_cast)

        :convoke, acc ->
          have_want(acc, Filter.any(:creature, :you), :pays_tap)

        :improvise, acc ->
          have_want(acc, Filter.of_types([:artifact], :you), :pays_tap)

        :delve, acc ->
          want(acc, :gy_card, nil, :you, :pays_cards)

        :lifelink, acc ->
          cause(acc, [:gain_life], nil, :you)

        :extort, acc ->
          acc |> cause([:gain_life], nil, :you) |> cause([:lose_life], nil, :opp)

        :storm, acc ->
          acc
          |> want(:cast, Filter.any(:spell), :you, :trigger_cast)
          |> want(:mana, nil, :you, :pays_mana)

        _, acc ->
          acc
      end)

    %{acc | ctx: %{acc.ctx | freq: :once}}
  end

  defp enters_with(acc, card) do
    kinds = for {kind, _} <- to_pairs(card.enters_with), kind != :loyalty, do: kind

    Enum.reduce(kinds, acc, fn kind, acc ->
      cause(acc, [:counters_put], {:is, acc.attrs, :self}, :you, ck: kind)
    end)
  end

  defp to_pairs(%{} = map), do: Map.to_list(map)
  defp to_pairs(_), do: []

  # An Aura or Equipment (303.4, 301.5): what it gives the permanent it's on.
  defp attachment(acc, %Card{static: %{} = static} = card) do
    kws = static |> Map.get(:keywords, []) |> List.wrap() |> kw_names()
    hinders? = Enum.any?(kws, &(&1 in @hindering)) or num(static[:power]) < 0

    host =
      case card.enchant && Filter.from(card.enchant) do
        nil -> Filter.any(:creature)
        filter -> filter
      end

    cond do
      hinders? ->
        acc

      Filter.ctrl(host) == :opponent ->
        acc

      true ->
        obj = {:fit, Filter.with_ctrl(host, :you)}
        acc = %{acc | ctx: %{acc.ctx | freq: :each_turn}}

        acc
        |> cause([:attach_obj, :target_obj], obj, :you)
        |> then(&if(num(static[:power]) > 0, do: cause(&1, [:pump_obj], obj, :you), else: &1))
        |> grant(kws, obj, :you)
        |> then(&%{&1 | ctx: %{&1.ctx | freq: :once}})
    end
  end

  defp attachment(acc, _), do: acc

  defp num(n) when is_integer(n), do: n
  defp num(_), do: 0

  defp kw_names(kws), do: for(k <- kws, do: if(is_tuple(k), do: elem(k, 0), else: k))

  defp grant(acc, [], _obj, _who), do: acc

  defp grant(acc, kws, obj, who) do
    acc = cause(acc, [:grant_kw], obj, who, kws: kws)
    if Enum.any?(kws, &(&1 in @protective)), do: cause(acc, [:protect_obj], obj, who), else: acc
  end

  defp statics(acc, card) do
    Enum.reduce(List.wrap(card.statics), acc, fn
      %{} = s, acc ->
        acc = condition(acc, s[:condition], :meets_condition)
        acc = per(acc, s)
        acc = Enum.reduce(List.wrap(s[:triggers]), acc, &trigger(&2, &1, :battlefield))

        case affected(s[:affects]) do
          nil ->
            acc

          filter ->
            kws = s |> Map.get(:keywords, []) |> List.wrap() |> kw_names()

            if num(s[:power]) > 0 or num(s[:toughness]) > 0 or kws != [] or s[:abilities] do
              acc = have_want(acc, filter, :gives_targets, echo: :buffs)
              turn = %{acc | ctx: %{acc.ctx | freq: :each_turn}}
              acc = grant(turn, kws -- @hindering, {:fit, filter}, :you)
              %{acc | ctx: %{acc.ctx | freq: :once}}
            else
              acc
            end
        end

      _, acc ->
        acc
    end)
  end

  # The permanents of its controller a static ability is about, other than itself.
  defp affected({:your_creatures, opts}) when is_list(opts),
    do: Filter.from({:creature, [{:controller, :you} | opts]})

  defp affected({:yours, {:counter, kind}}),
    do: Filter.from({:creature, [{:controller, :you}, {:counter, kind}]})

  defp affected({:yours, :modified}),
    do: Filter.from({:creature, [{:controller, :you}, :modified]})

  defp affected({:your_type, type}) when is_atom(type), do: Filter.of_types([type], :you)

  defp affected({:your_permanents, opts}) when is_list(opts),
    do: Filter.from({:permanent, [{:controller, :you} | opts]})

  defp affected({:all_creatures, opts}) when is_list(opts), do: Filter.from({:creature, opts})
  defp affected(_), do: nil

  defp per(acc, s) do
    acc =
      case s[:per_permanent] do
        {type, _} -> have_want(acc, per_filter(type), :raises_count)
        {type, _, extra} -> have_want(acc, per_filter(type, extra), :raises_count)
        _ -> acc
      end

    acc =
      case s[:per_card] do
        {zone, types} when zone in [:graveyard, :all_graveyards] ->
          want(acc, :gy_card, Filter.from({:card_in_a_graveyard, types}), :you, :raises_count)

        _ ->
          acc
      end

    case s[:per_counter] do
      kind when is_atom(kind) and kind != nil ->
        add_want(acc, self_want(:counters_put, :raises_count, ck: kind))

      _ ->
        acc
    end
  end

  defp per_filter(type, extra \\ nil)

  defp per_filter(type, extra) when is_atom(type) do
    opts = [{:controller, :you} | if(extra == :modified, do: [:modified], else: [])]

    if type == :creature,
      do: Filter.from({:creature, opts}),
      else: Filter.from({:permanent, [{:types, [type]} | opts]})
  end

  defp per_filter({:or, _} = alt, _), do: Filter.from({:permanent, [alt, {:controller, :you}]})
  defp per_filter(_, _), do: nil

  defp reducers(acc, card) do
    # What it makes its controller's spells of a kind cost less (`Card.spell_costs`, 601.2f).
    acc =
      Enum.reduce(card.spell_costs, acc, fn
        %{who: :you, of: [_ | _] = of, n: n} = change, acc when n < 0 or change.mana != nil ->
          case Filter.from({:spell, of}) do
            nil ->
              acc

            filter ->
              spells = {:fit, filter}

              %{acc | ctx: %{acc.ctx | freq: :each_turn}}
              |> cause([:cheapen], spells, :you, n: max(-n, 1))
              |> cause([:cast], spells, :you, tag: :cheaper)
          end

        _, acc ->
          acc
      end)

    acc =
      Enum.reduce(List.wrap(card.ability_cost_reductions), acc, fn
        %{of: of}, acc ->
          filter = Filter.from(of) || Filter.any(:permanent)
          turn = %{acc | ctx: %{acc.ctx | freq: :each_turn}}
          cause(turn, [:cheapen_ability], {:fit, Filter.with_ctrl(filter, :you)}, :you)

        _, acc ->
          acc
      end)

    %{acc | ctx: %{acc.ctx | freq: :once}}
  end

  # 614: an event it changes is an event it wants to happen.
  defp replacements(acc, card) do
    Enum.reduce(List.wrap(card.replacements), acc, fn
      %{event: :create_tokens, whose: :you}, acc ->
        want(acc, :token_made, nil, :you, :feeds_replacement)

      %{event: :put_counters} = r, acc ->
        filter = Filter.from(r[:affects]) || Filter.any(:permanent, :you)
        kind = if r[:kind] in [nil, :any], do: nil, else: r[:kind]
        want(acc, :counters_put, filter, :you, :feeds_replacement, ck: kind)

      %{event: event, whose: :you, change: _}, acc when event in [:draw, :draw_card] ->
        want(acc, :draw, nil, :you, :feeds_replacement)

      %{event: :gain_life, whose: :you}, acc ->
        want(acc, :gain_life, nil, :you, :feeds_replacement)

      %{event: :damage, by: :you}, acc ->
        want(acc, :burn, nil, :you, :feeds_replacement)

      _, acc ->
        acc
    end)
  end

  # 614.1c: "each other creature you control enters with an additional +1/+1 counter".
  defp others_enter_with(acc, card) do
    Enum.reduce(List.wrap(card.others_enter_with), acc, fn
      {req, counters}, acc ->
        case Filter.from(req) do
          nil ->
            acc

          filter ->
            acc = want(acc, :enters, filter, side_of(filter), :trigger_enters)
            reactive = %{acc | ctx: %{acc.ctx | freq: :reactive}}

            acc =
              for {kind, _} <- to_pairs(counters), reduce: reactive do
                acc -> counters_on(acc, kind, {:fit, filter}, :you, 1)
              end

            %{acc | ctx: %{acc.ctx | freq: :once}}
        end

      _, acc ->
        acc
    end)
  end

  # "Each nonland card in your graveyard has escape", "you may cast permanent spells from your
  # graveyard": its cards come back to be cast again, for their costs and for cards to exile.
  defp from_graveyard(acc, card) do
    escape =
      case Map.get(card, :graveyard_escape) do
        %{of: of} ->
          fuel = new_want(:gy_card, nil, :you, :pays_cards, ck: :fuel)
          [{Filter.from(of), false, [{:any, [fuel]}]}]

        _ ->
          []
      end

    casting =
      case Map.get(card, :graveyard_casting) do
        %{type: type} = c when is_atom(type) ->
          [{Filter.from({:card_in_your_graveyard, [type]}), c[:once] != nil, []}]

        _ ->
          []
      end

    Enum.reduce(escape ++ casting, acc, fn
      {nil, _, _}, acc ->
        acc

      {filter, limited?, needs}, acc ->
        acc =
          for {:any, wants} <- needs, w <- wants, reduce: acc do
            acc -> add_want(acc, w)
          end

        freq = if limited?, do: :each_turn, else: :repeat_mana
        mine = Filter.with_ctrl(filter, :you)

        # What it casts again has to get to the graveyard first.
        there =
          {:any,
           [
             new_want(:to_graveyard, mine, :you, :fills_graveyard),
             new_want(:gy_card, mine, :you, :fills_graveyard)
           ]}

        unit(acc, :static, [there | needs], 0, limited?, freq, fn acc ->
          cause(
            acc,
            [:return_obj, :enters],
            {:fit, Filter.with_ctrl(filter, :you)},
            :you,
            tag: :recast
          )
        end)
    end)
  end

  ## Triggered abilities (603)

  defp trigger(acc, %{when: whens} = t, zone) do
    read = whens |> List.wrap() |> Enum.map(&event(acc, &1))
    wants = Enum.flat_map(read, &elem(&1, 0))
    {_, subject, freq} = List.first(read) || {[], nil, :once}

    limited? =
      t[:once_each_turn] == true or t[:times_each_turn] != nil or
        Enum.any?(List.wrap(whens), &match?({_, _, %{nth: _}}, &1)) or
        has_term?(t[:effects], :additional_combat)

    freq = if limited? and freq in [:reactive, :repeat_free], do: :each_turn, else: freq
    hard = Enum.reject(wants, & &1.soft)
    used_up? = freq == :once and Enum.any?(hard, &(&1.f != :self))

    needs =
      cond do
        hard == [] or used_up? -> [:never]
        zone == :graveyard -> [{:any, hard}, in_graveyard()]
        true -> [{:any, hard}]
      end

    # Persist and its like: only while it has no such counter, and it comes back with one.
    needs =
      case t[:condition] do
        {:not, {:counters_at_least, kind, _}} ->
          needs ++ [{:any, [self_want(:counters_removed, :trigger_counters, ck: kind)]}]

        _ ->
          needs
      end

    acc = Enum.reduce(wants, acc, &add_want(&2, &1))

    # "Enchanted creature" in the effects of a trigger that some other thing sets off.
    host =
      if Enum.any?(List.wrap(whens), &match?({_, :attached, _}, &1)),
        do: nil,
        else: {:fit, Filter.any(:creature, :you)}

    unit(acc, :trigger, needs, 0, limited?, freq, fn acc ->
      acc = %{acc | ctx: %{acc.ctx | subject: subject, host: host}}

      acc
      |> with_targets(Map.get(t, :targets, []), fn acc ->
        acc |> eff(Map.get(t, :effects, [])) |> target_causes(false)
      end)
      |> condition(t[:condition], :meets_condition)
    end)
  end

  defp trigger(acc, _, _), do: acc

  defp has_term?(term, name) when is_tuple(term),
    do: elem(term, 0) == name or has_term?(Tuple.to_list(term), name)

  defp has_term?(term, name) when is_list(term), do: Enum.any?(term, &has_term?(&1, name))
  defp has_term?(_, _), do: false

  defp in_graveyard,
    do:
      {:any,
       [self_want(:put_into_graveyard, :fills_graveyard), self_want(:binned, :fills_graveyard)]}

  # A trigger event: the wants it is, what its effects' "that creature" is, and how often.
  defp event(_acc, {:beginning, _, _}), do: {[], nil, :each_turn}

  defp event(acc, {ev, subject, opts}) when subject in [:self, :source] and is_map(opts) do
    freq =
      cond do
        ev in @once_self -> :once
        ev in @turn_self -> :each_turn
        true -> :reactive
      end

    kind = if ev in @self_again, do: :retriggers_self, else: Map.get(@groups, ev, :trigger_other)
    ev = if ev == :becomes_target and opts[:by] == :spell, do: :spell_target, else: ev
    want = self_want(ev, kind, ck: opts[:counter])
    {[want], {:is, acc.attrs, :self}, freq}
  end

  # "Whenever equipped creature dies": about a creature of its controller's, whichever.
  # An Aura goes with the creature it's on, so its "dies" comes once.
  defp event(acc, {ev, :attached, opts}) when is_map(opts) do
    host = Filter.any(:creature, :you)
    kind = Map.get(@groups, ev, :trigger_other)
    last? = acc.card.enchant != nil and ev in [:dies, :leaves, :put_into_graveyard]

    wants = [
      new_want(:have, host, :you, kind, w: 0.5, soft: true),
      new_want(ev, host, :you, kind)
    ]

    {wants, {:fit, host}, if(last?, do: :once, else: :reactive)}
  end

  defp event(_acc, {ev, player, opts})
       when player in [:you, :opponent, :player, :another_player] and is_map(opts) do
    who = %{you: :you, opponent: :opponent, player: :any, another_player: :opponent}[player]
    {[new_want(ev, nil, who, Map.get(@groups, ev, :trigger_other))], nil, :reactive}
  end

  defp event(_acc, {ev, req, opts}) when is_map(opts) do
    case Filter.from(req) do
      nil ->
        {[], nil, :reactive}

      filter ->
        who = side_of(filter)
        kind = Map.get(@groups, ev, :trigger_other)

        wants =
          cond do
            ev in [:cast, :cast_or_copy] and opts[:targets] == :self ->
              [self_want(:spell_target, :trigger_target)]

            ev in [:cast, :cast_or_copy] and opts[:targets] != nil ->
              case Filter.from(opts[:targets]) do
                nil -> []
                aimed -> [new_want(:spell_target, aimed, who, :trigger_target)]
              end

            ev in [:cast, :cast_or_copy] ->
              [new_want(:cast, filter, who, :trigger_cast)]

            ev == :deals_damage and (opts[:damage] == :noncombat or match?({:source, _}, req)) ->
              [new_want(:burn, nil, :you, :trigger_life)]

            ev in @by_bodies ->
              [
                new_want(:have, filter, who, kind, w: 0.7, soft: true),
                new_want(ev, filter, who, kind)
              ]

            ev == :to_graveyard ->
              whose = %{you: :you, opponent: :opponent}[opts[:whose]] || :any
              ev = if opts[:not_from] == :battlefield, do: :to_graveyard_cards, else: ev
              [new_want(ev, Filter.with_ctrl(filter, :any), whose, kind)]

            ev == :created ->
              [new_want(:token_made, filter, who, :trigger_token)]

            ev == :play_land ->
              [new_want(:land_drop, nil, :you, :trigger_land)]

            ev == :counters_put ->
              [new_want(ev, filter, who, kind, ck: opts[:counter])]

            ev == :enters and land_filter?(filter) ->
              [new_want(ev, filter, who, :trigger_land)]

            true ->
              [new_want(ev, filter, who, kind)]
          end

        subject = if ev in [:cast, :cast_or_copy], do: {:spell, filter}, else: {:fit, filter}
        {wants, subject, :reactive}
    end
  end

  defp event(_acc, _), do: {[], nil, :once}

  defp land_filter?(filter), do: Enum.all?(filter, &(&1.types == [:land]))

  defp side_of(filter) do
    case Filter.ctrl(filter) do
      :you -> :you
      :opponent -> :opponent
      _ -> :any
    end
  end

  ## Activated abilities (602)

  defp abilities(acc, abilities, zone, land?) do
    # (One ability for each X there may be is one ability.)
    abilities = Enum.reject(abilities, &(is_map(&1) and Map.get(&1, :again, false)))
    {mana, others} = Enum.split_with(abilities, &(is_map(&1) and Map.get(&1, :kind) == :mana))

    acc =
      mana
      |> Enum.group_by(&Map.get(&1, :cost, []))
      |> Enum.reduce(acc, fn {cost, same}, acc -> mana_ability(acc, cost, same, land?) end)

    Enum.reduce(others, acc, fn
      %{} = ability, acc -> ability(acc, ability, zone)
      _, acc -> acc
    end)
  end

  # 605: a land's plain mana ability is every deck's, and says nothing about what goes with what.
  defp mana_ability(acc, cost, same, land?) do
    made =
      same
      |> Enum.map(fn a ->
        a |> Map.get(:add, %{}) |> to_pairs() |> Enum.map(&num(elem(&1, 1))) |> Enum.sum()
      end)
      |> Enum.max(fn -> 1 end)

    acc =
      case Enum.find_value(same, &Map.get(&1, :per)) do
        {:count, req} -> have_want(acc, Filter.from(req), :raises_count)
        _ -> acc
      end

    if land? do
      acc
    else
      {needs, mana} = cost_needs(cost)
      once? = :sacrifice in cost
      freq = if once?, do: :once, else: :each_turn
      acc = if :tap in cost, do: flag(acc, :taps), else: acc
      acc = if once?, do: flag(acc, :sacrifices_itself), else: acc

      unit(acc, :mana, needs, mana, false, freq, fn acc ->
        acc = Enum.reduce(cost, acc, &cost_emit(&2, &1))
        cause(acc, [:mana], nil, :you, n: max(made, 1))
      end)
    end
  end

  defp ability(acc, ability, zone) do
    cost = List.wrap(Map.get(ability, :cost, []))
    {needs, mana} = cost_needs(cost)
    loyalty? = Map.get(ability, :loyalty) not in [nil, false]

    limited? =
      loyalty? or Map.get(ability, :once_each_turn) == true or Map.get(ability, :exhaust) == true or
        Enum.any?(
          List.wrap(Map.get(ability, :effects)),
          &match?({head, _} when head in [:adapt, :monstrosity], &1)
        )

    used_up? =
      Enum.any?(
        cost,
        &(&1 in [:sacrifice, :discard, :exile_self, :exile_from_graveyard, :return_self])
      )

    freq =
      cond do
        used_up? -> :once
        limited? or :tap in cost -> :each_turn
        mana > 0 -> :repeat_mana
        true -> :repeat_free
      end

    needs =
      case zone do
        :graveyard -> [in_graveyard() | needs -- [:never]]
        :hand -> [:never | needs]
        _ -> needs
      end

    acc = if :tap in cost and zone == :battlefield, do: flag(acc, :taps), else: acc
    acc = if :sacrifice in cost, do: flag(acc, :sacrifices_itself), else: acc
    acc = if zone == :graveyard, do: flag(acc, :from_graveyard), else: acc
    acc = if mana > 0 and zone == :battlefield, do: flag(acc, :mana_ability_cost), else: acc

    acc =
      if freq == :repeat_mana and zone in [:battlefield, :graveyard],
        do: want(acc, :mana, nil, :you, :pays_mana),
        else: acc

    unit(acc, :ability, needs, mana, limited?, freq, fn acc ->
      acc = Enum.reduce(cost, acc, &cost_emit(&2, &1))

      acc =
        if Map.get(ability, :cycling) == true,
          do: acc |> cause([:cycle], nil, :you) |> cause([:draw], nil, :you),
          else: acc

      acc
      |> with_targets(Map.get(ability, :targets, []), fn acc ->
        acc |> eff(Map.get(ability, :effects, [])) |> target_causes(false)
      end)
      |> condition(Map.get(ability, :condition), :meets_condition)
    end)
  end

  # What one more activation takes: `{needs, mana}`.
  defp cost_needs(cost) do
    Enum.reduce(cost, {[], 0}, fn c, {needs, mana} ->
      case c do
        {:mana, symbols} ->
          {needs, mana + mana_count(symbols)}

        :tap ->
          {[{:any, [self_want(:untap_obj, :untaps)]} | needs], mana}

        :sacrifice ->
          {[{:any, [self_want(:enters, :retriggers_self)]} | needs], mana}

        {:sacrifice_a, req} ->
          {[fodder(req) | needs], mana}

        {:tap_a, req} ->
          {[fodder(req) | needs], mana}

        {:crew, _} ->
          {[fodder(:creature) | needs], mana}

        {:remove_counters, :loyalty, _} ->
          {needs, mana}

        {:put_counters, :loyalty, _} ->
          {needs, mana}

        {:remove_counters, kind, _} ->
          {[{:any, [self_want(:counters_put, :pays_counters, ck: kind)]} | needs], mana}

        {:life, _} ->
          {[{:any, [new_want(:gain_life, nil, :you, :trigger_life)]} | needs], mana}

        {:discard_a, _} ->
          {[{:any, [new_want(:draw, nil, :you, :trigger_cards)]} | needs], mana}

        :discard_hand ->
          {needs, mana}

        :mill ->
          {needs, mana}

        {:return_a, _} ->
          {needs, mana}

        _ ->
          {[:never | needs], mana}
      end
    end)
  end

  defp fodder(req) do
    case Filter.from(req) do
      nil -> :never
      filter -> {:any, [new_want(:enters, Filter.with_ctrl(filter, :you), :you, :pays_sacrifice)]}
    end
  end

  defp mana_count(symbols) when is_list(symbols) do
    symbols
    |> Enum.map(fn
      n when is_integer(n) -> n
      _ -> 1
    end)
    |> Enum.sum()
  end

  defp mana_count(_), do: 1

  # What paying a cost makes happen, and what it wants there to be.
  defp cost_emit(acc, {:mana, symbols}) when is_list(symbols) do
    if :X in symbols, do: want(acc, :mana, nil, :you, :pays_mana), else: acc
  end

  defp cost_emit(acc, :sacrifice), do: cause(acc, @gone, {:is, acc.attrs, :self}, :you)

  defp cost_emit(acc, {cost, req}) when cost in [:sacrifice_a, :sacrifice_x] do
    case Filter.from(req) do
      nil ->
        acc

      filter ->
        filter = Filter.with_ctrl(filter, :you)
        acc |> have_want(filter, :pays_sacrifice) |> cause(@gone, {:fit, filter}, :you)
    end
  end

  defp cost_emit(acc, cost) when cost in [:discard, :discard_hand], do: discarded(acc, :you, 1)
  defp cost_emit(acc, {:discard_a, _}), do: discarded(acc, :you, 1)
  defp cost_emit(acc, {:discard_x}), do: discarded(acc, :you, 2)
  defp cost_emit(acc, {:remove_counters, :loyalty, _}), do: acc
  defp cost_emit(acc, {:put_counters, :loyalty, _}), do: acc

  defp cost_emit(acc, {:remove_counters, kind, _}),
    do: add_want(acc, self_want(:counters_put, :pays_counters, ck: kind))

  defp cost_emit(acc, {:put_counters, kind, _}),
    do: cause(acc, [:counters_put], {:is, acc.attrs, :self}, :you, ck: kind)

  defp cost_emit(acc, {:life, n}), do: cause(acc, [:lose_life], nil, :you, n: n)

  defp cost_emit(acc, {:tap_a, req}) do
    case Filter.from(req) do
      nil ->
        acc

      filter ->
        filter = Filter.with_ctrl(filter, :you)
        acc |> have_want(filter, :pays_tap) |> cause([:becomes_tapped], {:fit, filter}, :you)
    end
  end

  defp cost_emit(acc, {:crew, _}),
    do: have_want(acc, Filter.any(:creature, :you), :pays_tap, w: 0.5)

  defp cost_emit(acc, {:return_a, req}) do
    case Filter.from(req) do
      nil -> acc
      filter -> bounce(acc, {:fit, Filter.with_ctrl(filter, :you)}, :you)
    end
  end

  defp cost_emit(acc, {:exile_a, req}) when req == :other_card or is_tuple(req) do
    case req do
      {:hand, _} -> acc
      _ -> want(acc, :gy_card, nil, :you, :pays_cards)
    end
  end

  defp cost_emit(acc, :mill), do: milled(acc, :you, 1)
  defp cost_emit(acc, _), do: acc

  ## Effects

  defp eff(acc, list) when is_list(list), do: Enum.reduce(list, acc, &eff(&2, &1))

  defp eff(acc, {:draw, n, who}) when is_amount(n), do: by_player(acc, [:draw], who, n)

  defp eff(acc, {:discard, n, who}) when is_amount(n) or is_tuple(n),
    do: discarded(acc, player(acc, who), amount(n))

  defp eff(acc, {:discard_hand, who}), do: discarded(acc, player(acc, who), 3)
  defp eff(acc, {:discard_random, n, who}), do: discarded(acc, player(acc, who), amount(n))
  defp eff(acc, {:mill, n, who}) when is_amount(n), do: milled(acc, player(acc, who), amount(n))

  defp eff(acc, {:surveil, n, who}) when is_amount(n) do
    who = player(acc, who)
    acc = cause(acc, [:surveil], nil, who, n: n)
    if who in [:you, :each], do: binned(acc, max(amount(n) / 2, 0.5)), else: acc
  end

  defp eff(acc, {:scry, n, who}) when is_amount(n), do: by_player(acc, [:scry], who, n)

  defp eff(acc, {:connive, n, ref}) do
    acc
    |> cause([:draw], nil, :you, n: n)
    |> discarded(:you, amount(n))
    |> counters_on(:p1p1, ref(acc, ref), :you, 1)
  end

  defp eff(acc, {:gain_life, n, who}) when is_amount(n), do: by_player(acc, [:gain_life], who, n)
  defp eff(acc, {:gain_life_equal_to, _, _}), do: cause(acc, [:gain_life], nil, :you, n: 2)
  defp eff(acc, {:lose_life, n, who}) when is_amount(n), do: by_player(acc, [:lose_life], who, n)
  defp eff(acc, {:lose_life_equal, _, _}), do: cause(acc, [:lose_life], nil, :opp, n: 2)
  defp eff(acc, {:pay_life, n}), do: cause(acc, [:lose_life], nil, :you, n: n)
  defp eff(acc, {:pay_any_life, _}), do: cause(acc, [:lose_life], nil, :you, n: 2)

  defp eff(acc, {:damage, n, to}) when is_amount(n) do
    case damaged(acc, to) do
      :player ->
        acc |> cause([:lose_life], nil, :opp, n: n) |> cause([:burn], nil, :you, n: n)

      :any ->
        acc
        |> cause([:lose_life], nil, :opp, n: n)
        |> cause([:burn], nil, :you, n: n)
        |> cause([:dealt_damage, :dies], {:fit, Filter.any(:creature, :opponent)}, :opp)

      {:is, _, _} = self ->
        cause(acc, [:dealt_damage], self, :you)

      {:fit, _} = obj ->
        who = side(obj, :opp)
        evs = if who == :you, do: [:dealt_damage], else: [:dealt_damage, :dies]
        cause(acc, evs, obj, who)

      _ ->
        acc
    end
  end

  defp eff(acc, {:fight, mine, theirs}), do: fight(acc, mine, theirs)
  defp eff(acc, {:bite, mine, theirs, _}), do: fight(acc, mine, theirs)

  # Tokens (111)
  defp eff(acc, {make, n, name})
       when make in [:create_tokens, :create_tapped_tokens, :create_attacking_tokens] and
              is_binary(name),
       do: tokens(acc, n, name, :you)

  defp eff(acc, {make, n, name, who})
       when make in [:create_tokens, :create_tapped_tokens, :create_attacking_tokens] and
              is_binary(name),
       do: tokens(acc, n, name, player(acc, who))

  defp eff(acc, {:mobilize, n, name}) when is_binary(name), do: tokens(acc, n, name, :you)

  defp eff(acc, {:amass, _, n, name}) when is_binary(name) do
    acc = tokens(acc, 1, name, :you)
    counters_on(acc, :p1p1, acc.ctx.token, :you, amount(n))
  end

  defp eff(acc, {:endure, n, _, name}) when is_binary(name) do
    acc |> tokens(1, name, :you) |> counters_on(:p1p1, {:is, acc.attrs, :self}, :you, amount(n))
  end

  defp eff(acc, {head, _}) when head in [:incubate], do: made(acc, body(), 1, :you)
  defp eff(acc, {:manifest_dread}), do: made(acc, body(), 1, :you)
  defp eff(acc, {:manifest_top, _}), do: made(acc, body(), 1, :you)

  defp eff(acc, {:create_copies, n, ref, _, _}) do
    case ref(acc, ref) do
      {:is, attrs, _} ->
        made(acc, %{attrs | token: true}, n, :you)

      {:fit, filter} = obj ->
        who = side(obj, :you)

        token = Enum.map(Filter.with_ctrl(filter, :any), &%{&1 | token: true})

        acc
        |> cause([:copy_obj], {:fit, Filter.with_ctrl(filter, :any)}, who, n: n)
        |> cause([:enters, :have, :token_made], {:fit, token}, who, n: n)

      _ ->
        acc
    end
  end

  # Counters (122)
  defp eff(acc, {:put_counters, kind, n, ref}) when is_atom(kind) do
    obj = ref(acc, ref)
    default = if kind in @harmful_counters, do: :opp, else: :you
    counters_on(acc, kind, obj, side(obj, default), amount(n))
  end

  defp eff(acc, {:put_counters, kind, n}) when is_atom(kind) and kind != :loyalty,
    do: counters_on(acc, kind, {:is, acc.attrs, :self}, :you, amount(n))

  defp eff(acc, {:proliferate}),
    do:
      cause(acc, [:counters_put], {:fit, Filter.from({:permanent, [{:counter, :any}]})}, :you,
        ck: :any
      )

  defp eff(acc, {:double_counters, kind, ref}) do
    kind = if kind == :each, do: :any, else: kind
    obj = ref(acc, ref)
    counters_on(acc, kind, obj, side(obj, :you), 2)
  end

  defp eff(acc, {head, n}) when head in [:adapt, :monstrosity],
    do: counters_on(acc, :p1p1, {:is, acc.attrs, :self}, :you, amount(n))

  defp eff(acc, {:train}), do: counters_on(acc, :p1p1, {:is, acc.attrs, :self}, :you, 1)

  defp eff(acc, {:explore, ref}) do
    obj = ref(acc, ref) || {:is, acc.attrs, :self}
    acc |> counters_on(:p1p1, obj, :you, 1) |> binned(0.5)
  end

  defp eff(acc, {:enters_with_counters, kind, n, ref}),
    do: counters_on(acc, kind, ref(acc, ref), :you, amount(n))

  defp eff(acc, {:remove_counters, kind, _, ref}) when ref in [:source, :self],
    do: add_want(acc, self_want(:counters_put, :pays_counters, ck: kind))

  defp eff(acc, {:get_energy, n, _}), do: cause(acc, [:energy], nil, :you, n: n)

  defp eff(acc, {head, _}) when head in [:pay_energy, :pay_any_energy],
    do: want(acc, :energy, nil, :you, :pays_counters)

  # Leaving the battlefield
  defp eff(acc, {:destroy, ref}),
    do: on(acc, [:dies, :leaves, :put_into_graveyard, :to_graveyard], ref, :opp)

  defp eff(acc, {:exile, ref})
       when (is_integer(ref) or is_atom(ref) or is_list(ref)) and
              ref not in [:source_card, :subject_card],
       do: on(acc, [:leaves, :exiled], ref, :opp)

  defp eff(acc, {:sacrifice, ref}) when is_atom(ref), do: on(acc, @gone, ref, :you)

  defp eff(acc, {:sacrifice_n, n, req, who}) do
    case {Filter.from(req), player(acc, who)} do
      {nil, _} -> acc
      {filter, :you} -> cause(acc, @gone, {:fit, Filter.with_ctrl(filter, :you)}, :you, n: n)
      {filter, _} -> cause(acc, @gone, {:fit, Filter.with_ctrl(filter, :opponent)}, :opp, n: n)
    end
  end

  defp eff(acc, {:sacrifice_half, _, req, who}), do: eff(acc, {:sacrifice_n, 2, req, who})
  defp eff(acc, {:sacrifice_one, req}), do: cost_emit(acc, {:sacrifice_a, req})
  defp eff(acc, {:exploit}), do: cost_emit(acc, {:sacrifice_a, :creature})
  defp eff(acc, {:discard_one, _}), do: discarded(acc, :you, 1)

  defp eff(acc, {:return_to_hand, :source_card}),
    do: cause(acc, [:return_obj], {:is, acc.attrs, :self}, :you)

  defp eff(acc, {:return_to_hand, ref}) do
    case ref(acc, ref) do
      {:card, filter} -> regrow(acc, filter, false)
      {:is, _, _} = self -> cause(acc, [:leaves, :returned_to_hand], self, :you)
      {:fit, _} = obj -> bounce(acc, obj, side(obj, :any))
      _ -> acc
    end
  end

  defp eff(acc, {:return_chosen, req}) do
    case Filter.from(req) do
      nil -> acc
      filter -> bounce(acc, {:fit, Filter.with_ctrl(filter, :you)}, :you)
    end
  end

  defp eff(acc, {:put_chosen, req, _, where}) do
    case {Filter.from(req), where} do
      {nil, _} -> acc
      {filter, :battlefield} -> regrow(acc, filter, true)
      {filter, _} -> regrow(acc, filter, false)
    end
  end

  # Coming back
  defp eff(acc, {:blink_at_end, ref}), do: acc |> blink(ref) |> slow()
  defp eff(acc, {:blink_at_end, ref, _}), do: acc |> blink(ref) |> slow()
  defp eff(acc, {head, ref}) when head in [:blink, :flicker], do: blink(acc, ref)
  defp eff(acc, {head, ref, _}) when head in [:blink, :flicker], do: blink(acc, ref)

  defp eff(acc, {:return_to_battlefield, ref}), do: reanimate(acc, ref)
  defp eff(acc, {:return_to_battlefield, ref, _}), do: reanimate(acc, ref)

  defp eff(%{ctx: %{me: {:fit, filter}}} = acc, {:return_card, :source_card, _}),
    do: regrow(acc, filter, true)

  defp eff(acc, {:return_card, :source_card, opts}) do
    acc = cause(acc, [:enters, :have, :untap_obj], {:is, acc.attrs, :self}, :you)

    for {kind, _} <- to_pairs(is_map(opts) && opts[:counters]), reduce: acc do
      acc -> counters_on(acc, kind, {:is, acc.attrs, :self}, :you, 1)
    end
  end

  defp eff(acc, {:return_card, ref, _}) do
    case ref(acc, ref) do
      {kind, filter} when kind in [:fit, :card] -> regrow(acc, filter, true)
      _ -> acc
    end
  end

  defp eff(acc, {:return_source_to_battlefield, _, _}),
    do: cause(acc, [:enters, :have, :untap_obj], {:is, acc.attrs, :self}, :you)

  defp eff(acc, {:return_source_to_hand}),
    do: cause(acc, [:return_obj], {:is, acc.attrs, :self}, :you)

  defp eff(acc, {:put_from_hand, what, _, _}) do
    case Filter.from(what) do
      nil ->
        acc

      filter ->
        cause(acc, [:enters], {:fit, Filter.with_ctrl(filter, :you)}, :you, tag: :from_hand)
    end
  end

  defp eff(acc, {head, ref}) when head in [:grant_flashback, :may_cast_from_graveyard_card] do
    case ref(acc, ref) do
      {:card, filter} -> cause(acc, [:return_obj], {:fit, filter}, :you)
      _ -> acc
    end
  end

  # Tapping and mana
  defp eff(acc, {:untap, ref}), do: on(acc, [:untap_obj, :becomes_untapped], ref, :you)
  defp eff(acc, {:tap, ref}), do: on(acc, [:becomes_tapped], ref, :opp)

  defp eff(acc, {:tap_or_untap, ref}),
    do: on(acc, [:untap_obj, :becomes_untapped, :becomes_tapped], ref, :any)

  defp eff(acc, {:untap_lands, n}), do: cause(acc, [:mana], nil, :you, n: n)
  defp eff(acc, {:add_mana, %{} = mana}), do: cause(acc, [:mana], nil, :you, n: mana_made(mana))

  defp eff(acc, {:add_mana, %{} = mana, n}),
    do: cause(acc, [:mana], nil, :you, n: mana_made(mana) * amount(n))

  defp eff(acc, {:add_mana_of, _, n}), do: cause(acc, [:mana], nil, :you, n: n)
  defp eff(acc, {:pay_mana, _}), do: acc

  # Making better
  defp eff(acc, {:pump, power, toughness, ref}) do
    if num(power) < 0 or num(toughness) < 0, do: acc, else: on(acc, [:pump_obj], ref, :you)
  end

  defp eff(acc, {:grant, kws, ref}) when is_list(kws) do
    obj = ref(acc, ref)
    kws = kw_names(kws)

    if obj == nil or match?({:card, _}, obj) or match?({:spell, _}, obj) or
         Enum.any?(kws, &(&1 in @hindering)),
       do: acc,
       else: grant(acc, kws, obj, side(obj, :you))
  end

  defp eff(acc, {head, ref}) when head in [:regenerate, :phase_out],
    do: on(acc, [:protect_obj], ref, :you)

  defp eff(acc, {:attach, ref}), do: on(acc, [:attach_obj], ref, :you)

  defp eff(acc, {:grant_abilities, %{} = given, ref}) do
    inner = %{acc | ctx: %{acc.ctx | subject: ref(acc, ref)}}

    after_inner =
      for %{effects: effects} <- List.wrap(given[:triggers]), reduce: inner do
        acc -> eff(acc, effects)
      end

    %{after_inner | ctx: acc.ctx}
  end

  # Finding and casting
  defp eff(acc, {:search_land, %{} = spec, where})
       when where in [:battlefield, :battlefield_tapped] do
    subtypes = if is_list(spec[:types]), do: spec[:types], else: []

    land = %{
      body()
      | types: [:land],
        subtypes: subtypes,
        token: false,
        power: nil,
        toughness: nil
    }

    cause(acc, [:enters, :have], {:is, land, :made}, :you)
  end

  defp eff(acc, {:search_card, filters, _}) when is_list(filters) do
    Enum.reduce(filters, acc, fn opts, acc ->
      case is_list(opts) && Filter.from({:card_in_a_graveyard, :any, opts}) do
        [_ | _] = filter ->
          if Filter.spec(filter) > 0, do: cause(acc, [:find_obj], {:fit, filter}, :you), else: acc

        _ ->
          acc
      end
    end)
  end

  defp eff(acc, {:dig, _, %{type: type}, _, _, _, _}) when type != nil do
    types =
      for t <- List.wrap(type),
          t in [:artifact, :creature, :enchantment, :instant, :sorcery, :planeswalker],
          do: t

    if types == [] or types == [:creature],
      do: acc,
      else: cause(acc, [:find_obj], {:fit, Filter.of_types(types)}, :you, n: 0.5)
  end

  defp eff(acc, {:copy_spell, what, _}) when what not in [:source, :this] do
    filter =
      case ref(acc, what) do
        {:spell, filter} -> filter
        _ -> Filter.from({:spell, [types: [:instant, :sorcery]]})
      end

    cause(acc, [:copy_obj], {:fit, filter}, :you)
  end

  defp eff(acc, {:cast_card, _, how}) do
    free? = how == :free or (is_tuple(how) and :free in Tuple.to_list(how))
    if free?, do: cause(acc, [:cast], {:fit, Filter.any(:spell)}, :you), else: acc
  end

  defp eff(acc, {:additional_combat}) do
    acc
    |> cause([:attacks, :untap_obj], {:fit, Filter.any(:creature, :you)}, :you)
  end

  defp eff(acc, {:become_monarch}), do: cause(acc, [:draw], nil, :you)

  # Effects that hold others
  # Terms that make happen what an older one does (`Doppelgang.Terms` has what each means).
  defp eff(acc, {:becomes_monarch, who, _}), do: by_player(acc, [:draw], who, 1)

  defp eff(acc, {:choose_from_hand, who, _, :discard}), do: discarded(acc, player(acc, who), 1)

  defp eff(acc, {:create_role, name, _}) when is_binary(name), do: tokens(acc, 1, name, :you)

  # Empower N: a planeswalker token if there is none, and N loyalty counters on it.
  defp eff(acc, {:empower, name, _}) when is_binary(name), do: tokens(acc, 1, name, :you)

  defp eff(acc, {head, ref}) when head in [:put_source_counters, :move_counters] do
    obj = ref(acc, ref)
    counters_on(acc, :any, obj, side(obj, :you), 1)
  end

  defp eff(acc, {:move_all_counters, _, ref}), do: eff(acc, {:move_counters, ref})

  defp eff(acc, {:earthbend, n, ref}) do
    obj = ref(acc, ref)
    counters_on(acc, :p1p1, obj, side(obj, :you), amount(n))
  end

  defp eff(acc, {:distribute, kind, n, req}) when is_atom(kind) do
    case Filter.from(req) do
      nil -> acc
      filter -> counters_on(acc, kind, {:fit, filter}, :you, amount(n))
    end
  end

  # "Each player sacrifices a nontoken creature": a requirement the filters can't read is at least
  # a creature or a permanent.
  defp eff(acc, {:sacrifice_each, n, req}) do
    req =
      cond do
        Filter.from(req) != nil -> req
        is_atom(req) and String.contains?(Atom.to_string(req), "creature") -> :creature
        true -> :permanent
      end

    eff(acc, {:sacrifice_n, n, req, :each_player})
  end

  defp eff(acc, {:exile_until, ref}) when is_integer(ref) or is_list(ref),
    do: on(acc, [:leaves, :exiled], ref, :opp)

  defp eff(acc, {head, ref})
       when head in [:top_or_bottom, :shuffle_into_library] and is_integer(ref),
       do: on(acc, [:leaves], ref, :opp)

  defp eff(acc, {:unearth}), do: eff(acc, {:return_source_to_battlefield, nil, nil})

  defp eff(acc, {:enchant_put, _}), do: regrow(acc, Filter.of_types([:creature]), true)
  defp eff(acc, {:graveyard_take, _}), do: regrow(acc, Filter.of_types([:creature]), false)

  defp eff(acc, {:become_copy, ref, _, _, _}) when is_integer(ref),
    do: on(acc, [:copy_obj], ref, :you)

  defp eff(acc, {:extra_turns, _, :you}), do: eff(acc, {:additional_combat})

  defp eff(acc, {head}) when head in [:cascade],
    do: cause(acc, [:cast], {:fit, Filter.any(:spell)}, :you)

  defp eff(acc, {:discover, _}), do: cause(acc, [:cast], {:fit, Filter.any(:spell)}, :you)

  defp eff(acc, {:cast_among, _, _, :free}),
    do: cause(acc, [:cast], {:fit, Filter.any(:spell)}, :you)

  defp eff(acc, {:may, _who, action, done, otherwise}) do
    inner = %{acc | ctx: %{acc.ctx | opt: true}}

    inner =
      Enum.reduce(List.wrap(action), inner, fn
        {:pay_mana, cost}, acc -> %{acc | ctx: %{acc.ctx | mana: acc.ctx.mana + mana_count(cost)}}
        other, acc -> eff(acc, other)
      end)

    inner = inner |> eff(done) |> eff(otherwise)
    %{inner | ctx: acc.ctx}
  end

  defp eff(acc, {:if, cond, yes, no}),
    do: acc |> condition(cond, :meets_condition) |> eff(yes) |> eff(no)

  defp eff(acc, {head, req, actions}) when head == :each and is_list(actions),
    do: each(acc, req, actions)

  defp eff(acc, {:each_chosen, _, req, actions}) when is_list(actions),
    do: each(acc, req, actions)

  defp eff(acc, {head, %{effects: effects} = inner})
       when head in [:reflexive] and is_list(effects),
       do: with_targets(acc, Map.get(inner, :targets, []), &eff(&1, effects))

  # A delayed trigger given to something else speaks of that as "this creature".
  defp eff(acc, {:delayed, %{effects: effects} = inner, whose}) when is_list(effects) do
    before = acc.ctx.me
    other? = is_integer(whose) or is_list(whose)
    me = if other?, do: ref(acc, whose) || {:fit, Filter.any(:permanent, :any)}, else: before
    acc = %{acc | ctx: %{acc.ctx | me: me}}
    acc = with_targets(acc, Map.get(inner, :targets, []), &eff(&1, effects))
    acc = %{acc | ctx: %{acc.ctx | me: before}}
    if match?({:beginning, _, _}, inner[:when]), do: slow(acc), else: acc
  end

  defp eff(acc, {:emblem, triggers, _}) when is_list(triggers) do
    for %{effects: effects} <- triggers, reduce: acc do
      acc -> eff(acc, effects)
    end
  end

  # Anything else: the effects inside it, if it holds any.
  defp eff(acc, term) when is_tuple(term) do
    term
    |> Tuple.to_list()
    |> Enum.reduce(acc, fn
      [first | _] = list, acc when is_tuple(first) ->
        eff(acc, list)

      %{effects: effects} = inner, acc when is_list(effects) ->
        with_targets(acc, Map.get(inner, :targets, []), &eff(&1, effects))

      _, acc ->
        acc
    end)
  end

  defp eff(acc, _), do: acc

  defp each(acc, req, actions) do
    obj =
      case ref_of(req) do
        nil -> nil
        obj -> obj
      end

    inner = eff(%{acc | ctx: %{acc.ctx | each: obj}}, actions)
    %{inner | ctx: acc.ctx}
  end

  ## Helpers for effects

  defp amount(n) when is_integer(n), do: n
  defp amount(n) when is_float(n), do: n
  defp amount({:amount, _}), do: 2
  defp amount({min, max}) when is_integer(min) and is_integer(max), do: max
  defp amount(_), do: 1

  defp mana_made(mana), do: mana |> Map.values() |> Enum.map(&num/1) |> Enum.sum() |> max(1)

  defp body do
    %{
      name: nil,
      types: [:creature],
      subtypes: [],
      legendary: false,
      colours: [],
      mv: 0,
      power: 1,
      toughness: 1,
      kws: [],
      token: true,
      counters: []
    }
  end

  defp player(_acc, :you), do: :you

  defp player(_acc, who)
       when who in [:each_opponent, :opponent, :opponents, :target_opponent, :defending_player],
       do: :opp

  defp player(_acc, :each_player), do: :each

  defp player(acc, i) when is_integer(i) do
    case unwrap(Enum.at(acc.ctx.targets, i)) do
      :opponent -> :opp
      _ -> :any
    end
  end

  defp player(_acc, _), do: :any

  defp unwrap({wrap, inner}) when wrap in [:up_to, :other], do: unwrap(inner)
  defp unwrap(req), do: req

  defp by_player(acc, evs, who, n), do: cause(acc, evs, nil, player(acc, who), n: n)

  defp discarded(acc, who, n) do
    acc = cause(acc, [:discard], nil, who, n: n)
    if who in [:you, :each], do: binned(acc, n, :from_hand), else: acc
  end

  defp milled(acc, who, n) do
    acc = cause(acc, [:mill], nil, who, n: n)
    if who in [:you, :each, :any], do: binned(acc, n), else: acc
  end

  # A card of yours goes to your graveyard from your hand or library.
  defp binned(acc, n, tag \\ nil) do
    card = {:fit, Filter.any(:any, :you)}

    acc
    |> cause([:binned], nil, :you, n: n, tag: tag)
    |> cause([:gy_card, :to_graveyard, :to_graveyard_cards], card, :you,
      n: n,
      tag: tag,
      ck: :fuel
    )
  end

  # What a damage effect's recipient is: `:player`, `:any` (115.4) or an object.
  defp damaged(acc, to) when is_integer(to) do
    case unwrap(Enum.at(acc.ctx.targets, to)) do
      :any -> :any
      {:divided, _, :any} -> :any
      {:not_source, :any} -> :any
      who when who in [:player, :opponent] -> :player
      _ -> ref(acc, to)
    end
  end

  defp damaged(_acc, to) when to in [:each_opponent, :each_player, :event_player, :opponent],
    do: :player

  defp damaged(acc, to), do: ref(acc, to)

  defp fight(acc, mine, theirs) do
    acc
    |> on([:dealt_damage, :target_obj], mine, :you)
    |> on([:dealt_damage, :dies], theirs, :opp)
  end

  defp tokens(acc, n, name, who) do
    {attrs, mana?} =
      case get(name) do
        %Card{} = token ->
          {Filter.attrs(token, true),
           Enum.any?(token.abilities || [], &(Map.get(&1, :kind) == :mana))}

        _ ->
          {body(), false}
      end

    acc = made(acc, attrs, n, who)
    if mana? and who in [:you, :each], do: cause(acc, [:mana], nil, :you, n: n), else: acc
  end

  defp made(acc, attrs, n, who) do
    obj = {:is, attrs, :made}
    acc = cause(acc, [:enters, :have, :token_made], obj, who, n: n)
    %{acc | ctx: %{acc.ctx | token: obj}}
  end

  defp counters_on(acc, _kind, nil, _who, _n), do: acc

  defp counters_on(acc, kind, obj, who, n) do
    acc = cause(acc, [:counters_put], obj, who, ck: kind, n: n)

    with_counter =
      case obj do
        {:is, attrs, origin} -> {:is, Filter.with_counter_attr(attrs, kind), origin}
        {:fit, filter} -> {:fit, Filter.with_counter(filter, kind)}
        other -> other
      end

    if kind in @harmful_counters or elem(with_counter, 0) not in [:is, :fit] do
      acc
    else
      acc = cause(acc, [:have], with_counter, who)
      if kind == :p1p1, do: cause(acc, [:pump_obj], obj, who), else: acc
    end
  end

  defp bounce(acc, obj, who), do: cause(acc, [:leaves, :returned_to_hand, :bounce_obj], obj, who)

  defp blink(acc, ref) do
    n = if is_list(ref), do: length(ref), else: 1

    case ref(acc, ref) do
      {:is, _, _} = self ->
        cause(acc, [:leaves, :exiled, :enters, :untap_obj], self, :you)

      {:fit, _} = obj ->
        cause(acc, [:leaves, :exiled, :enters, :untap_obj], obj, side(obj, :you), n: n)

      _ ->
        acc
    end
  end

  defp reanimate(acc, :attached) do
    filter = (acc.card.enchant && Filter.from(acc.card.enchant)) || Filter.of_types([:creature])
    regrow(acc, filter, true)
  end

  defp reanimate(acc, ref) do
    case ref(acc, ref) do
      {kind, filter} when kind in [:card, :fit] -> regrow(acc, filter, true)
      _ -> acc
    end
  end

  # A card comes back from a graveyard, to the battlefield or to its owner's hand.
  defp regrow(acc, filter, to_battlefield?) do
    filter = Filter.with_ctrl(filter, :any)
    acc = want(acc, :gy_card, filter, :you, :gives_targets, w: 0.5)

    evs =
      if to_battlefield?,
        do: [:reanimate_obj, :enters, :leaves_graveyard],
        else: [:return_obj, :leaves_graveyard]

    cause(acc, evs, {:fit, filter}, :you)
  end

  # Something done to what a reference names, if it's a permanent.
  defp on(acc, evs, ref, default) do
    n = if is_list(ref), do: length(ref), else: 1

    case ref(acc, ref) do
      {:is, _, _} = self -> cause(acc, evs, self, :you)
      {:fit, _} = obj -> cause(acc, evs, obj, side(obj, default), n: n)
      _ -> acc
    end
  end

  defp side({:is, _, _}, _default), do: :you

  defp side({_, filter}, default) do
    case Filter.ctrl(filter) do
      :you -> :you
      :opponent -> :opp
      _ -> default
    end
  end

  defp side(_, default), do: default

  # What a reference in an effect names: `{:is, attrs, :self}`, `{:fit, filter}` (a permanent),
  # `{:card, filter}` (a card in a graveyard), `{:spell, filter}` or nil.
  defp ref(acc, i) when is_integer(i), do: ref_of(Enum.at(acc.ctx.targets, i))
  defp ref(acc, [i | _]), do: ref(acc, i)

  defp ref(acc, r) when r in [:source, :self, :source_card],
    do: acc.ctx.me || {:is, acc.attrs, :self}

  defp ref(acc, :attached), do: acc.ctx.host || acc.ctx.subject
  defp ref(acc, :each), do: acc.ctx.each
  defp ref(acc, :token), do: acc.ctx.token

  defp ref(acc, r)
       when r in [:subject, :subjects, :entered, :subject_card, :attached, :each_subject],
       do: acc.ctx.subject

  defp ref(acc, {head, i}) when head in [:each_from, :target], do: ref(acc, i)
  defp ref(_acc, _), do: nil

  defp ref_of(nil), do: nil

  defp ref_of(req) do
    case Filter.from(req) do
      nil -> nil
      filter -> {zone_of(req), filter}
    end
  end

  defp zone_of({wrap, inner})
       when wrap in [:up_to, :other, :not_source, :any_number_of, :x_times],
       do: zone_of(inner)

  defp zone_of({wrap, _, inner}) when wrap in [:x_times, :divided, :up_to], do: zone_of(inner)
  defp zone_of({:related, _, _, inner}), do: zone_of(inner)
  defp zone_of(:creature_card_in_your_graveyard), do: :card

  defp zone_of({zone, _}) when zone in [:card_in_your_graveyard, :card_in_a_graveyard, :cards],
    do: :card

  defp zone_of({zone, _, _})
       when zone in [:card_in_your_graveyard, :card_in_a_graveyard, :card_in_exile],
       do: :card

  defp zone_of(:spell), do: :spell
  defp zone_of({:spell, _}), do: :spell
  defp zone_of(_), do: :fit

  # What only happens at a later step can't go round more than once a turn.
  defp slow(%{units: [unit | rest]} = acc), do: %{acc | units: [%{unit | limited: true} | rest]}
  defp slow(acc), do: acc

  # A spell or ability that targets a permanent of yours (heroic, "becomes the target").
  defp target_causes(acc, spell?) do
    evs = [:target_obj, :becomes_target] ++ if(spell?, do: [:spell_target], else: [])

    Enum.reduce(acc.ctx.targets, acc, fn req, acc ->
      case ref_of(req) do
        {:fit, filter} = obj ->
          if Filter.ctrl(filter) == :opponent,
            do: acc,
            else: cause(acc, evs, obj, side(obj, :any))

        _ ->
          acc
      end
    end)
  end

  ## Conditions and amounts

  defp condition(acc, nil, _kind), do: acc

  defp condition(acc, {:happened, events, _}, kind) when is_list(events) do
    Enum.reduce(events, acc, fn event, acc ->
      {wants, _, _} = event(acc, event)

      wants
      |> Enum.reject(&(&1.f == :self))
      |> Enum.reduce(acc, &add_want(&2, %{&1 | kind: kind}))
    end)
  end

  defp condition(acc, {:control, req}, kind), do: have_want(acc, with_you(req), kind)
  defp condition(acc, {:control_at_least, _, req}, kind), do: have_want(acc, with_you(req), kind)

  defp condition(acc, {:creatures_at_least, _}, kind),
    do: have_want(acc, Filter.any(:creature, :you), kind)

  defp condition(acc, {:graveyard_at_least, _, types}, kind),
    do: want(acc, :gy_card, Filter.from({:card_in_your_graveyard, types}), :you, kind)

  defp condition(acc, {:graveyard_card_types_at_least, _}, kind),
    do: want(acc, :gy_card, nil, :you, kind)

  defp condition(acc, {head, kind_of, _}, kind)
       when head in [:counters_at_least] and kind_of != :loyalty,
       do:
         add_want(
           acc,
           self_want(:counters_put, kind, ck: if(kind_of == :any, do: nil, else: kind_of))
         )

  defp condition(acc, {:counters_between, kind_of, _, _}, kind) when kind_of != :loyalty,
    do: add_want(acc, self_want(:counters_put, kind, ck: kind_of))

  defp condition(acc, {:life_above_starting, _}, kind), do: want(acc, :gain_life, nil, :you, kind)

  defp condition(acc, {head, list}, kind) when head in [:all_of, :any_of] and is_list(list),
    do: Enum.reduce(list, acc, &condition(&2, &1, kind))

  defp condition(acc, _, _kind), do: acc

  defp with_you(req) do
    case Filter.from(req) do
      nil -> nil
      filter -> Filter.with_ctrl(filter, :you)
    end
  end

  # "For each ...": every `{:count, requirement}` and the like inside a term.
  defp amounts(acc, term) when is_list(term), do: Enum.reduce(term, acc, &amounts(&2, &1))

  defp amounts(acc, %{} = map) when not is_struct(map),
    do: map |> Map.values() |> Enum.reduce(acc, &amounts(&2, &1))

  defp amounts(acc, {:count, req}), do: have_want(acc, with_you_if_unsaid(req), :raises_count)

  defp amounts(acc, {:source_counters, kind}),
    do:
      add_want(
        acc,
        self_want(:counters_put, :raises_count, ck: if(kind == :any, do: nil, else: kind))
      )

  defp amounts(acc, {:graveyard_cards, types}),
    do: want(acc, :gy_card, Filter.from({:card_in_your_graveyard, types}), :you, :raises_count)

  defp amounts(acc, {:card_types_among, :graveyard}),
    do: want(acc, :gy_card, nil, :you, :raises_count)

  defp amounts(acc, term) when is_tuple(term),
    do: term |> Tuple.to_list() |> Enum.reduce(acc, &amounts(&2, &1))

  defp amounts(acc, _), do: acc

  defp with_you_if_unsaid(req) do
    case Filter.from(req) do
      nil -> nil
      filter -> if Filter.ctrl(filter) == :opponent, do: nil, else: Filter.with_ctrl(filter, :you)
    end
  end

  ## Wants about the card itself

  defp self_wants(acc, card, land?, spell?) do
    selfs = for %{f: :self} = w <- acc.wants, do: w.ev
    etb? = :enters in selfs
    gone? = Enum.any?(selfs, &(&1 in [:dies, :leaves, :put_into_graveyard]))
    permanent? = not spell?

    engine? =
      permanent? and not land? and
        (Enum.any?(acc.wants, &(&1.f != :self and &1.kind in @payoff_kinds)) or
           Enum.any?(acc.units, &(&1.kind in [:ability, :static] and &1.freq != :once)))

    saboteur? = :deals_damage in selfs

    from_graveyard? =
      MapSet.member?(acc.flags, :from_graveyard) or card.flashback != nil or card.escape != nil or
        card.retrace not in [nil, false] or card.dredge != nil or card.madness != nil or
        (card.graveyard_triggers || []) != []

    list =
      [
        etb? && self_want(:bounce_obj, :replays),
        etb? && self_want(:copy_obj, :copies),
        (etb? or gone? or spell? or MapSet.member?(acc.flags, :sacrifices_itself)) &&
          self_want(:return_obj, :returns),
        # Put back onto the battlefield: for what it does as it leaves, or for what it costs.
        ((not etb? and (gone? or MapSet.member?(acc.flags, :sacrifices_itself))) or
           (permanent? and acc.attrs.mv >= 6)) && self_want(:reanimate_obj, :returns),
        spell? && self_want(:copy_obj, :copies),
        MapSet.member?(acc.flags, :taps) && self_want(:untap_obj, :untaps),
        engine? && self_want(:protect_obj, :protects),
        not land? && self_want(:cheapen, :cheapens),
        MapSet.member?(acc.flags, :mana_ability_cost) && self_want(:cheapen_ability, :cheapens),
        self_want(:find_obj, :finds),
        saboteur? && self_want(:grant_kw, :grants_wanted, kws: @evasion -- acc.attrs.kws),
        from_graveyard? && self_want(:binned, :fills_graveyard),
        from_graveyard? && not spell? && self_want(:put_into_graveyard, :fills_graveyard)
      ]
      |> Enum.filter(& &1)

    acc = Enum.reduce(list, acc, &add_want(&2, &1))

    acc =
      if card.escape != nil or card.dredge != nil,
        do: want(acc, :gy_card, nil, :you, :pays_cards),
        else: acc

    amounts(acc, [card.triggers, card.abilities, card.spell, card.statics])
  end

  ## Building

  defp unit(acc, kind, needs, mana, limited?, freq, fun) do
    outer = acc.ctx

    ctx = %{
      u: length(acc.units),
      freq: freq,
      mana: mana,
      opt: false,
      targets: [],
      subject: nil,
      each: nil,
      token: nil,
      me: nil,
      host: nil
    }

    unit = %{kind: kind, needs: needs, mana: mana, limited: limited?, freq: freq}
    acc = fun.(%{acc | ctx: ctx, units: [unit | acc.units]})
    %{acc | ctx: outer}
  end

  defp with_targets(acc, targets, fun) do
    before = acc.ctx
    acc = fun.(%{acc | ctx: %{before | targets: List.wrap(targets)}})
    %{acc | ctx: %{acc.ctx | targets: before.targets}}
  end

  defp flag(acc, flag), do: %{acc | flags: MapSet.put(acc.flags, flag)}

  defp cause(acc, evs, obj, who, opts \\ [])
  defp cause(acc, _evs, {tag, _}, _who, _opts) when tag in [:card, :spell], do: acc

  defp cause(acc, evs, obj, who, opts) do
    ctx = acc.ctx

    base = %{
      ev: nil,
      obj: obj,
      who: who,
      n: amount(Keyword.get(opts, :n, 1)),
      freq: ctx.freq,
      mana: ctx.mana,
      opt: ctx.opt,
      u: ctx.u,
      ck: opts[:ck],
      kws: opts[:kws],
      tag: opts[:tag]
    }

    %{acc | causes: Enum.reduce(evs, acc.causes, &[%{base | ev: &1} | &2])}
  end

  defp new_want(ev, filter, who, kind, opts \\ []) do
    %{
      ev: ev,
      f: filter,
      who: who,
      kind: kind,
      w: Keyword.get(opts, :w, 1.0),
      ck: opts[:ck],
      kws: opts[:kws],
      echo: opts[:echo],
      soft: opts[:soft] == true
    }
  end

  defp self_want(ev, kind, opts \\ []), do: new_want(ev, :self, :you, kind, opts)

  defp want(acc, ev, filter, who, kind, opts \\ []),
    do: add_want(acc, new_want(ev, filter, who, kind, opts))

  # What the card wants there to be on its controller's side of the battlefield.
  defp have_want(acc, filter, kind, opts \\ [])
  defp have_want(acc, nil, _kind, _opts), do: acc

  defp have_want(acc, filter, kind, opts),
    do: add_want(acc, new_want(:have, filter, side_of(filter), kind, opts))

  defp add_want(acc, want), do: %{acc | wants: [want | acc.wants]}
end
