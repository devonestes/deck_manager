defmodule Doppelgang.Casting do
  @moduledoc """
  Casting a spell (601.2) as a series of decisions. Casting starts with the
  `{:cast, card_id}` priority action, which puts the card on the stack
  (601.2a). Then the caster chooses each target (601.2c, kind `:target`)
  and pays the cost (601.2g–h, kind `:pay`): they may activate mana
  abilities, and spend mana from their pool one symbol at a time. Once the
  cost is paid the spell is cast and the caster receives priority (117.3c).

  Flashback (702.34): `{:flashback, card_id}` casts a card from the
  graveyard for its flashback cost (`start_flashback/2`).

  Delve (702.66): while paying, the caster may exile a card from their
  graveyard for each generic mana left, `{:delve, card_id}`, instead of
  paying it with mana.

  Modal spells (700.2): first the caster chooses the modes (601.2b, kind
  `:choose_modes`, `{:modes, [index]}`), then targets only for those.

  Pending state while casting: `{:casting, player, spell_id, targets_left, cost_left}`,
  and before that for a modal spell, `{:choosing_modes, player, spell_id, cost}`.
  """

  alias Doppelgang.{Activation, Card, Decision, Mana, State, Target, Turn}

  @doc """
  Cards `p` may start casting now. 117.1a: instants, and spells with
  flash (702.8a), whenever they have priority. 302.1, 307.1: creatures and
  sorceries only in a main phase of their own turn with an empty stack. 601.2c and 601.2h: only if they can
  choose every target and pay.
  """
  def options(%State{} = s, p) do
    from_hand =
      for object <- State.hand(s, p),
          not Card.land?(object.card),
          timely?(s, p, object.card),
          targetable?(s, p, object.card),
          Mana.affordable?(s, p, delved(s, p, object.card, object.card.mana_cost)),
          do: {:cast, object.id}

    # 702.34a: with flashback, from the graveyard for its flashback cost.
    flashback =
      for object <- State.player(s, p).graveyard,
          cost = object.card.flashback,
          timely?(s, p, object.card),
          targetable?(s, p, object.card),
          Mana.affordable?(s, p, for({:mana, m} <- cost, x <- m, do: x)),
          Enum.all?(for({:life, n} <- cost, do: n), &(State.player(s, p).life >= &1)),
          do: {:flashback, object.id}

    from_hand ++ flashback
  end

  # 601.2c: every target can be chosen; for a modal spell, those of some choice of modes.
  defp targetable?(s, p, card) do
    case Card.mode_choices(card) do
      nil -> enough_targets?(s, p, Card.targets(card), nil)
      choices -> modes(s, p, card, nil, choices) != []
    end
  end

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

  def decision(%State{pending: {:choosing_modes, p, id, _cost}} = s) do
    card = Enum.find(s.stack, &(&1.id == id)).card
    options = for chosen <- modes(s, p, card, id, Card.mode_choices(card)), do: {:modes, chosen}
    %Decision{player: p, kind: :choose_modes, options: options, context: %{spell: id}}
  end

  # 601.2c: "two target creatures" are two different creatures: a target already chosen for
  # the same requirement isn't offered again.
  def decision(%State{pending: {:casting, p, id, [requirement | _], _cost}} = s) do
    spell = Enum.find(s.stack, &(&1.id == id))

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
    card = Enum.find(s.stack, &(&1.id == id)).card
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

  def start(%State{priority: p} = s, id) do
    {spell, s} = State.move(s, p, :hand, id, :stack)

    s
    |> begin(p, spell, spell.card.mana_cost)
    |> State.event({:cast, p, spell.card.name, spell.id})
  end

  # 601.2b: modes first, if it's modal; then targets.
  defp begin(s, p, spell, cost) do
    if Card.mode_choices(spell.card),
      do: %{s | pending: {:choosing_modes, p, spell.id, cost}},
      else: %{s | pending: {:casting, p, spell.id, Card.targets(spell.card), cost}}
  end

  @doc """
  702.34a: casting with flashback. The card goes from the graveyard to the
  stack, its life cost is paid at once (601.2h), and its mana as for any spell.
  """
  def start_flashback(%State{priority: p} = s, id) do
    {spell, s} = State.move(s, p, :graveyard, id, :stack)
    s = State.update_spell(s, spell.id, &%{&1 | flashback: true})
    cost = spell.card.flashback
    life = Enum.sum(for {:life, n} <- cost, do: n)

    s =
      if life > 0,
        do:
          s
          |> State.update_player(p, &%{&1 | life: &1.life - life})
          |> State.event({:pay_life, p, life}),
        else: s

    s
    |> begin(p, spell, for({:mana, m} <- cost, x <- m, do: x))
    |> State.event({:flashback, p, spell.card.name})
    |> State.event({:cast, p, spell.card.name, spell.id})
  end

  # 700.2a: the chosen modes; targets are asked for only for those (the rest stay nil).
  def apply(%State{pending: {:choosing_modes, p, id, cost}} = s, {:modes, chosen}) do
    card = Enum.find(s.stack, &(&1.id == id)).card
    wanted = Enum.flat_map(chosen, &Enum.at(card.spell.modes, &1).targets)

    requirements =
      for {requirement, i} <- Enum.with_index(Card.targets(card)),
          do: if(i in wanted, do: requirement, else: :unchosen)

    s
    |> State.update_spell(id, &%{&1 | modes: chosen})
    |> State.event({:modes, p, id, chosen})
    |> continue(p, id, requirements, cost)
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
  target, then the costs, then the player receives priority.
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

  def continue(s, p, id, targets, cost), do: %{s | pending: {:casting, p, id, targets, cost}}
end
