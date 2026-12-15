defmodule Doppelgang.Casting do
  @moduledoc """
  Casting a spell (601.2) as a series of decisions. Casting starts with a
  priority action, which puts the card on the stack (601.2a): `{:cast,
  card_id}` from the hand for its mana cost, `{:flashback, card_id}`
  from the graveyard for its flashback cost (702.34), or `{:cast_with,
  card_id, method}` another way: for one of its alternative costs (118.9;
  method `:evoke`, `:spectacle`, `:blitz`, `:warp` or `:alternative`, see
  `Doppelgang.Card`), or a warped card from exile (`:from_exile`, 702.185c).

  Then, as 601.2b–h has it:

    1. Announcements (601.2b), pending `{:announcing, player, spell_id,
       {mana, costs}, steps}`, each step asked only if it's possible:
       kicker (702.33, kind `:kicker`, `:kick` or `:no_kick`), buyback
       (702.27, kind `:buyback`, `:buyback` or `:no_buyback`), bargain
       (702.166, kind `:bargain`, `:bargain` or `:no_bargain`), how many
       times to pay replicate (702.56, kind `:replicate`, `{:replicate,
       n}`), the modes of a modal spell (700.2, kind `:choose_modes`,
       `{:modes, [index]}`, with escalate or spree costs for them).
    2. Targets (601.2c, kind `:target`), only for the modes chosen.
    3. Costs other than mana that need a choice (601.2h), such as
       sacrificing a creature (kind `:sacrifice`, `{:sacrifice, id}`).
    4. Mana (601.2g–h, kind `:pay`): the caster may activate mana
       abilities, and spends mana from their pool one symbol at a time.
       With delve (702.66) they may instead exile a card from their
       graveyard for each generic mana left, `{:delve, card_id}`.

  Once every cost is paid the spell is cast and the caster receives
  priority (117.3c). Pending state from targets on:
  `{:casting, player, spell_id, left, mana}`, where `left` lists the
  target requirements and cost choices still to make (see `continue/5`).

  `costs` other than mana are cost parts as for abilities
  (`Doppelgang.Activation`): `{:sacrifice_a, requirement}` and `{:life, n}`.
  """

  alias Doppelgang.{Activation, Card, Decision, Mana, State, Target, Turn}

  # 702.166a: "sacrifice an artifact, enchantment, or token".
  @bargain {:permanent, [{:types_or_token, [:artifact, :enchantment]}]}

  @doc """
  Cards `p` may start casting now. 117.1a: instants, and spells with
  flash (702.8a), whenever they have priority. 302.1, 307.1: creatures and
  sorceries only in a main phase of their own turn with an empty stack.
  601.2c and 601.2h: only if they can choose every target and pay.
  """
  def options(%State{} = s, p) do
    from_hand =
      for object <- State.hand(s, p),
          not Card.land?(object.card),
          timely?(s, p, object.card),
          castable?(s, p, object, :normal),
          do: {:cast, object.id}

    # 702.34a: with flashback, from the graveyard for its flashback cost.
    flashback =
      for object <- State.player(s, p).graveyard,
          object.card.flashback,
          timely?(s, p, object.card),
          castable?(s, p, object, :flashback),
          do: {:flashback, object.id}

    # 118.9: alternative costs, each a separate way to cast it.
    alternative =
      for object <- State.hand(s, p),
          %{kind: kind, condition: condition} <- object.card.alternative_costs,
          timely?(s, p, object.card),
          condition?(s, p, condition),
          castable?(s, p, object, kind),
          do: {:cast_with, object.id, kind}

    # 702.185c: a warped card its owner may cast from exile on a later turn.
    from_exile =
      for object <- State.player(s, p).exile,
          {method, turn} <- [object.may_cast],
          s.turn > turn,
          timely?(s, p, object.card),
          castable?(s, p, object, method),
          do: {:cast_with, object.id, method}

    from_hand ++ flashback ++ alternative ++ from_exile
  end

  defp condition?(_s, _p, nil), do: true

  defp condition?(s, p, {:control, requirement}),
    do:
      Enum.any?(
        s.battlefield,
        &(&1.controller == p and Target.permanent?(s, &1, requirement, p, nil))
      )

  # 702.137a: spectacle, "if an opponent lost life this turn".
  defp condition?(s, p, :opponent_lost_life) do
    s
    |> State.this_turn()
    |> Enum.any?(fn
      {kind, q, n} when kind in [:lose_life, :pay_life] -> q != p and n > 0
      {kind, _, {:player, q}, n} when kind in [:damage, :combat_damage] -> q != p and n > 0
      _ -> false
    end)
  end

  # Whether every target can be chosen and every cost paid this way.
  # 601.2c: for a modal spell, some choice of modes whose targets can all be chosen and
  # whose costs (escalate, spree) can be paid.
  defp castable?(s, p, %{card: card}, method) do
    {mana, costs} = costs(card, method)

    can_pay?(s, p, costs, nil) and
      case Card.mode_choices(card) do
        nil ->
          enough_targets?(s, p, Card.targets(card), nil) and
            Mana.affordable?(s, p, delved(s, p, card, mana))

        choices ->
          Enum.any?(
            modes(s, p, card, nil, choices),
            &Mana.affordable?(s, p, delved(s, p, card, mana ++ mode_cost(card, &1)))
          )
      end
  end

  @doc """
  The mana and other costs of casting a card this way, before any
  optional costs: its mana cost, or for flashback (an alternative cost,
  118.9) the flashback cost; plus its additional costs (601.2b).
  """
  def costs(card, :normal), do: {card.mana_cost, card.additional_costs}

  def costs(card, :flashback), do: alternative(card, card.flashback)

  # A warped card cast from exile, for its mana cost.
  def costs(card, :from_exile), do: costs(card, :normal)

  def costs(card, kind) do
    %{cost: cost} = Enum.find(card.alternative_costs, &(&1.kind == kind))
    alternative(card, cost)
  end

  defp alternative(card, cost) do
    {mana, other} = split(cost)
    {mana, other ++ card.additional_costs}
  end

  defp split(cost),
    do: {for({:mana, m} <- cost, x <- m, do: x), Enum.reject(cost, &match?({:mana, _}, &1))}

  # Enough different candidates for each requirement, as many as it's asked for.
  defp enough_targets?(s, p, requirements, id) do
    requirements
    |> Enum.frequencies()
    |> Enum.all?(fn {requirement, n} -> length(candidates(s, requirement, p, id)) >= n end)
  end

  # The choices of modes whose targets can all be chosen.
  defp modes(s, p, card, id, choices) do
    targets = Card.targets(card)

    Enum.filter(choices, fn chosen ->
      Enum.all?(chosen, fn m ->
        enough_targets?(
          s,
          p,
          Enum.map(Enum.at(card.spell.modes, m).targets, &Enum.at(targets, &1)),
          id
        )
      end)
    end)
  end

  @doc "Whether `p` could cast this card now: an instant or flash any time, else at sorcery speed."
  def timely?(s, p, card),
    do: Card.instant?(card) or :flash in card.keywords or sorcery_speed?(s, p)

  @doc "307.1: in a main phase of their own turn with an empty stack."
  def sorcery_speed?(s, p), do: p == s.active and s.step in [:main1, :main2] and s.stack == []

  ## Decisions

  def decision(%State{pending: {:announcing, p, id, costs, [step | _]}} = s) do
    spell = spell(s, id)
    {kind, options} = announcement(s, p, spell, costs, step)
    %Decision{player: p, kind: kind, options: options, context: %{spell: id}}
  end

  def decision(
        %State{pending: {:casting, p, id, [{:cost, :sacrifice, requirement} | _], cost}} = s
      ) do
    options = for o <- sacrificeable(s, p, requirement, id, cost), do: {:sacrifice, o}

    %Decision{
      player: p,
      kind: :sacrifice,
      options: options,
      context: %{spell: id, requirement: requirement}
    }
  end

  # 601.2c: "two target creatures" are two different creatures: a target already chosen for
  # the same requirement isn't offered again.
  def decision(%State{pending: {:casting, p, id, [requirement | _], _cost}} = s) do
    spell = spell(s, id)

    chosen =
      for {t, i} <- Enum.with_index(spell.targets),
          t != nil,
          Target.requirement(spell, i) == requirement,
          do: t

    options =
      for target <- candidates(s, requirement, p, id), target not in chosen, do: {:target, target}

    %Decision{
      player: p,
      kind: :target,
      options: options,
      context: %{spell: id, requirement: requirement}
    }
  end

  # Only steps that leave the rest of the cost payable (`Mana.payment_options/4`).
  def decision(%State{pending: {:casting, p, id, [], cost}} = s) do
    card = spell(s, id).card
    steps = Mana.payment_options(s, p, cost, &delved(s, p, card, &1))

    delve =
      if :delve in card.keywords and Enum.any?(cost, &is_integer/1),
        do: for(o <- State.player(s, p).graveyard, do: {:delve, o.id}),
        else: []

    %Decision{
      player: p,
      kind: :pay,
      options: steps ++ delve,
      context: %{spell: id, cost: cost}
    }
  end

  defp announcement(_s, _p, _spell, _costs, :kicker), do: {:kicker, [:kick, :no_kick]}
  defp announcement(_s, _p, _spell, _costs, :buyback), do: {:buyback, [:buyback, :no_buyback]}
  defp announcement(_s, _p, _spell, _costs, :bargain), do: {:bargain, [:bargain, :no_bargain]}

  # Most first.
  defp announcement(s, p, spell, {mana, _}, :replicate) do
    n = max_times(s, p, spell.card, mana, spell.card.replicate)
    {:replicate, for(k <- n..0//-1, do: {:replicate, k})}
  end

  defp announcement(s, p, spell, {mana, _}, :modes) do
    card = spell.card

    options =
      for chosen <- modes(s, p, card, spell.id, Card.mode_choices(card)),
          Mana.affordable?(s, p, delved(s, p, card, mana ++ mode_cost(card, chosen))),
          do: {:modes, chosen}

    {:choose_modes, options}
  end

  # How many times (up to 5) `p` could pay `extra` on top of `mana`.
  defp max_times(s, p, card, mana, extra) do
    Enum.find(5..0//-1, fn k ->
      Mana.affordable?(s, p, delved(s, p, card, mana ++ List.flatten(List.duplicate(extra, k))))
    end)
  end

  # 702.120a: escalate, paid for each mode beyond the first; 702.172a: spree, each mode's
  # own additional cost.
  defp mode_cost(%{spell: %{choose: :spree, modes: modes}}, chosen),
    do: Enum.flat_map(chosen, &Enum.at(modes, &1).cost)

  defp mode_cost(%{escalate: escalate}, chosen) when escalate != nil,
    do: List.flatten(List.duplicate(escalate, length(chosen) - 1))

  defp mode_cost(_card, _chosen), do: []

  # 702.66a: with delve, each card in the graveyard can pay for one generic mana.
  defp delved(s, p, card, cost) do
    if :delve in card.keywords,
      do: Mana.reduce_generic(cost, length(State.player(s, p).graveyard)),
      else: cost
  end

  @doc """
  What could be chosen for a target requirement by `caster`. `casting` is
  the spell or ability being cast, if it's already on the stack (115.5: a
  spell can't target itself). See `Doppelgang.Target`.
  """
  defdelegate candidates(game, requirement, caster, casting), to: Target

  # What `p` could sacrifice for this requirement, for the spell or ability `id`: leaving
  # the rest of the cost payable.
  defp sacrificeable(s, p, requirement, id, cost) do
    source = source_of(s, id)

    for o <- s.battlefield,
        o.controller == p,
        Target.permanent?(s, o, requirement, p, source),
        Mana.affordable?(s, p, cost, o.id),
        do: o.id
  end

  defp source_of(s, id) do
    case spell(s, id) do
      %{ability: %{source: source}} -> source
      _ -> nil
    end
  end

  defp spell(s, id), do: Enum.find(s.stack, &(&1.id == id))

  @doc "The choices a cost of sacrificing something adds to activating or casting."
  def cost_choices_of(costs), do: for({:sacrifice_a, r} <- costs, do: {:cost, :sacrifice, r})

  # Costs paid as the spell's costs are (601.2h), in the list of choices left: those that
  # need a choice, and life.
  defp cost_choices(costs) do
    for cost <- costs do
      case cost do
        {:sacrifice_a, r} -> {:cost, :sacrifice, r}
        {:life, n} -> {:cost, :life, n}
      end
    end
  end

  @doc "Whether `p` has something to sacrifice for each of these costs."
  def can_sacrifice?(s, p, costs, source), do: can_pay?(s, p, costs, source)

  @doc """
  Whether `p` could pay these costs other than mana (`source` is the
  ability's source, if any): enough different permanents to sacrifice for
  each requirement, and enough life (119.4).
  """
  def can_pay?(s, p, costs, source) do
    sacrifices = for({:sacrifice_a, r} <- costs, do: r) |> Enum.frequencies()
    life = Enum.sum(for {:life, n} <- costs, do: n)

    State.player(s, p).life >= life and
      Enum.all?(sacrifices, fn {r, n} ->
        Enum.count(
          s.battlefield,
          &(&1.controller == p and Target.permanent?(s, &1, r, p, source))
        ) >= n
      end)
  end

  ## Starting to cast

  def start(%State{priority: p} = s, id), do: start(s, p, id, :normal)

  @doc """
  702.34a: casting with flashback. The card goes from the graveyard to the
  stack and is paid for with its flashback cost.
  """
  def start_flashback(%State{priority: p} = s, id), do: start(s, p, id, :flashback)

  @doc "Casting a card another way (`{:cast_with, card_id, method}`), see `options/2`."
  def start_with(%State{priority: p} = s, id, method), do: start(s, p, id, method)

  defp zone(:flashback), do: :graveyard
  defp zone(:from_exile), do: :exile
  defp zone(_method), do: :hand

  defp start(s, p, id, method) do
    zone = zone(method)
    {spell, s} = State.move(s, p, zone, id, :stack)

    s =
      State.update_spell(s, spell.id, fn spell ->
        %{
          spell
          | cast_from: zone,
            cast_with: if(method != :normal, do: method),
            flashback: method == :flashback
        }
      end)

    # For card counting: a card cast from somewhere other than the hand.
    s =
      cond do
        method == :flashback -> State.event(s, {:flashback, p, spell.card.name})
        zone != :hand -> State.event(s, {:cast_from, p, spell.card.name, zone})
        true -> s
      end

    s =
      if method == :normal, do: s, else: State.event(s, {:cast_with, p, spell.card.name, method})

    s
    |> announce(p, spell.id, costs(spell.card, method), steps(spell.card))
    |> State.event({:cast, p, spell.card.name, spell.id})
  end

  # 601.2b: the announcements this card could need, in order.
  defp steps(card) do
    [
      card.kicker && :kicker,
      card.buyback && :buyback,
      card.bargain && :bargain,
      card.replicate && :replicate,
      Card.mode_choices(card) && :modes
    ]
    |> Enum.filter(& &1)
  end

  defp announce(s, p, id, {mana, costs}, []) do
    spell = spell(s, id)
    targets = Card.targets(spell.card)

    requirements =
      case spell.modes do
        nil ->
          targets

        chosen ->
          wanted = Enum.flat_map(chosen, &Enum.at(spell.card.spell.modes, &1).targets)

          for {requirement, i} <- Enum.with_index(targets),
              do: if(i in wanted, do: requirement, else: :unchosen)
      end

    continue(s, p, id, requirements ++ cost_choices(costs), mana)
  end

  defp announce(s, p, id, {mana, costs}, [step | rest] = steps) do
    card = spell(s, id).card

    offer? =
      case step do
        :kicker -> Mana.affordable?(s, p, delved(s, p, card, mana ++ card.kicker))
        :buyback -> Mana.affordable?(s, p, delved(s, p, card, mana ++ card.buyback))
        :bargain -> can_pay?(s, p, [{:sacrifice_a, @bargain} | costs], nil)
        :replicate -> Mana.affordable?(s, p, delved(s, p, card, mana ++ card.replicate))
        :modes -> true
      end

    if offer?,
      do: %{s | pending: {:announcing, p, id, {mana, costs}, steps}},
      else: announce(s, p, id, {mana, costs}, rest)
  end

  ## Choices

  def apply(%State{pending: {:announcing, p, id, {mana, costs}, [step | rest]}} = s, choice) do
    card = spell(s, id).card

    {s, mana, costs} =
      case {step, choice} do
        # 702.33d: kicked, it costs its kicker too.
        {:kicker, :kick} ->
          s = s |> State.update_spell(id, &%{&1 | kicked: true}) |> State.event({:kicked, p, id})
          {s, mana ++ card.kicker, costs}

        {:buyback, :buyback} ->
          {State.update_spell(s, id, &%{&1 | buyback: true}), mana ++ card.buyback, costs}

        {:bargain, :bargain} ->
          s = State.update_spell(s, id, &%{&1 | bargained: true})
          {s, mana, [{:sacrifice_a, @bargain} | costs]}

        {:replicate, {:replicate, n}} ->
          s = State.update_spell(s, id, &%{&1 | replicated: n})
          {s, mana ++ List.flatten(List.duplicate(card.replicate, n)), costs}

        # 700.2a: the chosen modes; targets are asked for only for those (the rest stay nil).
        {:modes, {:modes, chosen}} ->
          s =
            s
            |> State.update_spell(id, &%{&1 | modes: chosen})
            |> State.event({:modes, p, id, chosen})

          {s, mana ++ mode_cost(card, chosen), costs}

        {_, _declined} ->
          {s, mana, costs}
      end

    announce(%{s | pending: nil}, p, id, {mana, costs}, rest)
  end

  # 701.17a: sacrificing a permanent as a cost.
  def apply(
        %State{pending: {:casting, p, id, [{:cost, :sacrifice, _} | rest], cost}} = s,
        {:sacrifice, target}
      ) do
    s
    |> State.sacrifice(p, State.permanent(s, target))
    |> continue(p, id, rest, cost)
  end

  def apply(%State{pending: {:casting, p, id, [_ | rest], cost}} = s, {:target, target}) do
    s
    |> State.update_spell(id, &%{&1 | targets: &1.targets ++ [target]})
    |> State.event({:target, p, id, target})
    |> continue(p, id, rest, cost)
  end

  def apply(%State{pending: {:casting, p, id, [], cost}} = s, {:pay, colour}) do
    {pool, cost} = Mana.pay(State.player(s, p).mana, cost, colour)

    s
    |> State.update_player(p, &%{&1 | mana: pool})
    |> State.event({:pay, p, colour})
    |> continue(p, id, [], cost)
  end

  def apply(%State{pending: {:casting, p, id, [], cost}} = s, {:delve, card}) do
    {exiled, s} = State.move(s, p, :graveyard, card, :exile)

    s
    |> State.event({:delve, p, exiled.card.name})
    |> continue(p, id, [], Mana.reduce_generic(cost, 1))
  end

  @doc """
  Moves casting (or activating, see `Doppelgang.Activation`) on: the next
  target or cost choice, then the mana, then the player receives priority.
  `left` holds target requirements, `:unchosen` (a target of a mode not
  chosen), and costs: `{:cost, :sacrifice, requirement}` (a choice) and
  `{:cost, :life, n}` (paid at once, 119.4).
  """
  def continue(s, p, id, [], cost) do
    s = Activation.pay_other_costs(s, id)

    if cost == [] do
      %{s | pending: nil, passed: MapSet.new()}
      |> State.event({:cast_complete, p, id})
      |> Turn.give_priority(p)
    else
      %{s | pending: {:casting, p, id, [], cost}}
    end
  end

  def continue(s, p, id, [:unchosen | rest], cost) do
    s
    |> State.update_spell(id, &%{&1 | targets: &1.targets ++ [nil]})
    |> continue(p, id, rest, cost)
  end

  # 119.4: paying life is losing that much.
  def continue(s, p, id, [{:cost, :life, n} | rest], cost) do
    s
    |> State.update_player(p, &%{&1 | life: &1.life - n})
    |> State.event({:pay_life, p, n})
    |> continue(p, id, rest, cost)
  end

  def continue(s, p, id, targets, cost), do: %{s | pending: {:casting, p, id, targets, cost}}
end
