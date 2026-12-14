defmodule Doppelgang.Combat do
  @moduledoc """
  The combat phase's turn-based actions (506–511) as decisions.

    * Declare attackers (508.1): the active player picks attackers one at a
      time (`{:attack, id}`) and then `:done`. Declaring is one action in
      the rules; building it up a creature at a time gives the same choices
      without listing every subset. Attackers then tap (508.1f).
    * Declare blockers (509.1): the defending player picks blocks one at a
      time (`{:block, blocker_id, attacker_id}`) and then `:done`. Each
      untapped creature may block one attacker; any number may block the
      same attacker.
    * Combat damage (510): an attacker blocked by two or more creatures has
      its damage divided among them as its controller chooses
      (`{:assign, [{blocker_id, amount}]}`). Since the Foundations rules
      update there's no damage assignment order: any division is allowed.
      Then every creature deals its damage at once (510.2).

  Only one opponent and no planeswalkers or battles, so every attacker
  attacks the defending player.
  """

  alias Doppelgang.{Decision, State, Turn}

  ## Declare attackers

  @doc """
  508.1a: the active player chooses which creatures attack: untapped ones
  they've controlled continuously since their turn began (302.6). With none
  able to, nothing is declared.
  """
  def start_attackers(%State{} = s) do
    s = %{s | attackers: [], blocks: []}

    if can_attack(s, s.active) == [],
      do: Turn.give_priority(s, s.active),
      else: %{s | pending: {:declare_attackers, s.active, []}}
  end

  defp can_attack(s, p),
    do: for(o <- State.creatures(s, p), not o.tapped, not o.summoning_sick, do: o.id)

  def decision(%State{pending: {:declare_attackers, p, declared}} = s) do
    options = for(id <- can_attack(s, p), id not in declared, do: {:attack, id}) ++ [:done]
    %Decision{player: p, kind: :attack, options: options, context: %{declared: declared}}
  end

  def decision(%State{pending: {:declare_blockers, p, blocks}} = s) do
    blocking = Enum.map(blocks, &elem(&1, 0))

    options =
      for blocker <- can_block(s, p),
          blocker not in blocking,
          attacker <- s.attackers,
          do: {:block, blocker, attacker}

    %Decision{player: p, kind: :block, options: options ++ [:done], context: %{blocks: blocks}}
  end

  def decision(%State{pending: {:assign_combat_damage, p, [attacker | _], _}} = s) do
    object = State.permanent(s, attacker)
    blockers = blockers_of(s, attacker)

    options =
      for split <- divisions(object.card.power, length(blockers)),
          do: {:assign, Enum.zip(blockers, split)}

    %Decision{player: p, kind: :assign_damage, options: options, context: %{attacker: attacker}}
  end

  def apply(%State{pending: {:declare_attackers, p, declared}} = s, {:attack, id}),
    do: %{s | pending: {:declare_attackers, p, declared ++ [id]}}

  # 508.1f: attacking creatures tap. 508.2: then the active player gets priority.
  def apply(%State{pending: {:declare_attackers, p, declared}} = s, :done) do
    s =
      Enum.reduce(declared, s, fn id, s ->
        State.update_permanent(s, id, &%{&1 | tapped: true})
      end)

    names = for id <- declared, do: {id, State.permanent(s, id).card.name}

    %{s | pending: nil, attackers: declared}
    |> State.event({:attack, p, names})
    |> Turn.give_priority(s.active)
  end

  def apply(%State{pending: {:declare_blockers, p, blocks}} = s, {:block, blocker, attacker}),
    do: %{s | pending: {:declare_blockers, p, blocks ++ [{blocker, attacker}]}}

  # 509.2: once blocks are declared the active player gets priority.
  def apply(%State{pending: {:declare_blockers, p, blocks}} = s, :done) do
    %{s | pending: nil, blocks: blocks}
    |> State.event({:block, p, blocks})
    |> Turn.give_priority(s.active)
  end

  def apply(
        %State{pending: {:assign_combat_damage, p, [attacker | rest], assignments}} = s,
        {:assign, split}
      ) do
    assignments = Map.put(assignments, attacker, split)

    if rest == [],
      do: deal_damage(%{s | pending: nil}, assignments),
      else: %{s | pending: {:assign_combat_damage, p, rest, assignments}}
  end

  ## Declare blockers

  @doc "509.1a: the defending player chooses blocks with their untapped creatures."
  def start_blockers(%State{} = s) do
    defender = State.next_player(s, s.active)

    if can_block(s, defender) == [] or attacking(s) == [],
      do: Turn.give_priority(s, s.active),
      else: %{s | pending: {:declare_blockers, defender, []}}
  end

  defp can_block(s, p), do: for(o <- State.creatures(s, p), not o.tapped, do: o.id)

  ## Combat damage

  @doc """
  510.1: works out who deals damage to what, asking the attacking player to
  divide the damage of any attacker blocked by two or more creatures.
  """
  def start_damage(%State{} = s) do
    to_divide =
      for id <- attacking(s),
          State.permanent(s, id).card.power > 0,
          length(blockers_of(s, id)) >= 2,
          do: id

    if to_divide == [],
      do: deal_damage(s, %{}),
      else: %{s | pending: {:assign_combat_damage, s.active, to_divide, %{}}}
  end

  # 510.1b: an unblocked attacker damages the defending player. 510.1c: a blocked one
  # damages its blockers, or nothing if none are left. 510.1d: each blocker damages
  # the attacker it blocks, if that's still there. 510.2: all at once.
  defp deal_damage(s, assignments) do
    defender = State.next_player(s, s.active)

    from_attackers =
      for id <- attacking(s),
          attacker = State.permanent(s, id),
          {target, amount} <- attacker_damage(s, attacker, defender, assignments),
          amount > 0,
          do: {attacker, target, amount}

    from_blockers =
      for {blocker_id, attacker_id} <- s.blocks,
          blocker = State.permanent(s, blocker_id),
          blocker != nil,
          State.permanent(s, attacker_id) != nil,
          blocker.card.power > 0,
          do: {blocker, {:permanent, attacker_id}, blocker.card.power}

    (from_attackers ++ from_blockers)
    |> Enum.reduce(s, fn {source, target, amount}, s -> damage(s, source, target, amount) end)
    |> Turn.give_priority(s.active)
  end

  defp attacker_damage(s, attacker, defender, assignments) do
    blocked? = Enum.any?(s.blocks, fn {_, a} -> a == attacker.id end)

    case {blocked?, blockers_of(s, attacker.id)} do
      {false, _} -> [{{:player, defender}, attacker.card.power}]
      {true, []} -> []
      {true, [blocker]} -> [{{:permanent, blocker}, attacker.card.power}]
      {true, _} -> for {b, n} <- Map.fetch!(assignments, attacker.id), do: {{:permanent, b}, n}
    end
  end

  # 120.3a: damage to a player makes them lose life. 120.3e: damage to a creature is
  # marked on it.
  defp damage(s, source, {:player, p} = target, amount) do
    s
    |> State.update_player(p, &%{&1 | life: &1.life - amount})
    |> State.event({:combat_damage, source.card.name, target, amount})
  end

  defp damage(s, source, {:permanent, id} = target, amount) do
    s
    |> State.update_permanent(id, &%{&1 | damage: &1.damage + amount})
    |> State.event({:combat_damage, source.card.name, target, amount})
  end

  # Attackers still on the battlefield (a creature that leaves is removed from combat, 506.4).
  defp attacking(s), do: Enum.filter(s.attackers, &State.permanent(s, &1))

  defp blockers_of(s, attacker),
    do: for({b, ^attacker} <- s.blocks, State.permanent(s, b) != nil, do: b)

  # Every way to split `amount` into `parts` non-negative whole numbers.
  defp divisions(amount, 1), do: [[amount]]

  defp divisions(amount, parts),
    do:
      for(
        first <- amount..0//-1,
        rest <- divisions(amount - first, parts - 1),
        do: [first | rest]
      )

  @doc "511.3: as the end of combat step ends, creatures are removed from combat."
  def remove_from_combat(%State{} = s), do: %{s | attackers: [], blocks: []}
end
