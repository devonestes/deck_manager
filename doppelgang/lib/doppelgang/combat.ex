defmodule Doppelgang.Combat do
  @moduledoc """
  The combat phase's turn-based actions (506–511) as decisions.

    * Declare attackers (508.1): the active player picks attackers one at a
      time (`{:attack, id}`) and then `:done`. Declaring is one action in
      the rules; building it up a creature at a time gives the same choices
      without listing every subset. Attackers then tap (508.1f), except
      those with vigilance (702.20b).
    * Declare blockers (509.1): the defending player picks blocks one at a
      time (`{:block, blocker_id, attacker_id}`) and then `:done`. Each
      untapped creature may block one attacker; any number may block the
      same attacker. Only blocks that keep the declaration legal are
      offered (509.1b–c): a creature with flying can only be blocked by
      creatures with flying or reach, and one with menace by two or more
      creatures. Once a menace attacker has one blocker, the only options
      are second blockers for it, so a declaration can always be finished.
    * Combat damage (510): an attacker blocked by two or more creatures, or
      a blocked attacker with trample, has its damage divided as its
      controller chooses (`{:assign, [{target, amount}]}`, where a target
      is a blocker's id or `{:player, p}`). Since the Foundations rules
      update there's no damage assignment order, so any division among
      blockers is allowed; with trample, damage goes to the player only
      once every blocker has been assigned lethal damage (702.19b). Then
      every creature deals its damage at once (510.2).
    * First strike and double strike (510.4): if a creature in combat has
      either as combat damage begins, there are two combat damage steps.
      In the first, only those creatures deal damage; in the second, the
      rest do, along with those that have double strike.

  506.3, 508.1b: with one opponent, each attacker attacks the defending player
  (`{:attack, id}`), a planeswalker they control or a battle they protect
  (`{:attack, id, permanent_id}`, kept in the state's `attack_targets`).
  Blocking doesn't depend on what it attacks; unblocked, it deals its
  combat damage to what it attacks (510.1b), and to nothing if that
  planeswalker has left the battlefield (506.4).
  """

  alias Doppelgang.{Card, Characteristics, Damage, Decision, State, Target, Turn}

  import Characteristics, only: [has?: 3, power: 2]

  ## Declare attackers

  @doc """
  508.1a: the active player chooses which creatures attack: untapped ones
  without defender (702.3b) that they've controlled continuously since
  their turn began (302.6) or that have haste (702.10b). With none able to,
  nothing is declared.
  """
  def start_attackers(%State{} = s) do
    s = %{s | attackers: [], blocks: [], first_strikers: [], attack_targets: %{}}

    case can_attack(s, s.active) do
      [] ->
        Turn.give_priority(s, s.active)

      able ->
        # 508.1d: a creature that "attacks each combat if able" is declared as an attacker, of the
        # player unless its controller has it attack a planeswalker or battle (`decision/1`); one
        # that "attacks that player this combat if able" of the player only.
        required =
          for id <- able,
              o = State.permanent(s, id),
              must_attack?(s, o) or has?(s, o, :attacks_that_player),
              # 508.1d: nobody has to pay to attack.
              attack_cost(s, s.active) + own_cost(s, o, :attacks_for) == 0,
              do: id

        %{s | pending: {:declare_attackers, s.active, required}}
    end
  end

  # 508.1d: it "attacks each combat if able", or each creature does (`everyone_attacks`, whose maker
  # each is to attack another player than if able: with two players there's no other to attack).
  defp must_attack?(s, o),
    do:
      has?(s, o, :attacks_each_combat) or Enum.any?(s.effects, &is_map_key(&1, :everyone_attacks))

  @doc "506.3: the planeswalkers player `p` controls, which creatures may attack."
  def planeswalkers(s, p) do
    for o <- s.battlefield,
        o.controller == p,
        :planeswalker in o.card.types,
        :planeswalker in Characteristics.types(s, o),
        not has?(s, o, :cant_be_attacked),
        do: o.id
  end

  @doc "508.1b: the battles protected by player `p`, which creatures of their opponents may attack."
  def battles(s, p) do
    for o <- s.battlefield,
        o.protector == p,
        :battle in Characteristics.types(s, o),
        do: o.id
  end

  @doc """
  What an attacking creature attacks: `{:player, p}`, or `{:permanent, id}`
  for a planeswalker (still so after it leaves the battlefield, 506.4).
  """
  def attacked(%State{} = s, attacker) do
    case s.attack_targets do
      %{^attacker => walker} -> {:permanent, walker}
      _ -> {:player, State.next_player(s, State.permanent(s, attacker).controller)}
    end
  end

  defp can_attack(s, p) do
    for o <- State.creatures(s, p),
        not o.tapped,
        not has?(s, o, :defender) or has?(s, o, :attacks_despite_defender),
        not has?(s, o, :cant_attack),
        not attack_barred?(s, o),
        not o.summoning_sick or has?(s, o, :haste),
        do: o.id
  end

  # 508.1c: "Creatures named Lightning Rager can't attack you or planeswalkers you control."
  defp attack_barred?(s, attacker) do
    # "Only land creatures can attack during that combat phase."
    others? =
      Enum.any?(s.effects, fn
        %{combat_only: which} -> not Target.matches?(s, attacker, which, attacker.controller)
        # "They can't attack this turn."
        %{attacks_barred: p} -> attacker.controller == p
        _ -> false
      end)

    others? or attack_barred_by?(s, attacker)
  end

  defp attack_barred_by?(s, attacker) do
    Enum.any?(Characteristics.saying(s, :attackers_barred), fn o ->
      o.controller != attacker.controller and
        Enum.any?(
          o.card.attackers_barred,
          &Target.matches?(s, attacker, &1, o.controller, o.id)
        )
    end)
  end

  def decision(%State{pending: {:declare_attackers, p, declared}} = s) do
    defender = State.next_player(s, p)

    walkers =
      for w <- planeswalkers(s, defender) ++ battles(s, defender),
          not enough_attackers?(s, State.permanent(s, w), declared),
          do: w

    # 508.1h: only as many attack as can be paid for.
    costs = {attack_cost(s, p), attack_cost(s, p, :walkers)}
    spent = attacks_cost(s, declared, costs)

    payable? = fn id, walker ->
      cost = attacker_cost(s, id, walker, costs)

      cost == 0 or
        s
        |> tapped_to_attack(declared ++ [id])
        |> Doppelgang.Mana.affordable?(p, [spent + cost])
    end

    # 506.5, 508.1c: one that can't attack alone is declared after another.
    alone? = &(declared == [] and has?(s, State.permanent(s, &1), :cant_attack_alone))

    options =
      for(
        id <- can_attack(s, p),
        id not in declared,
        not alone?.(id),
        option <-
          if(payable?.(id, nil), do: [{:attack, id}], else: []) ++
            for(w <- walkers, payable?.(id, w), do: {:attack, id, w}),
        do: option
      ) ++
        for(
          w <- walkers,
          id <- declared,
          not is_map_key(s.attack_targets, id),
          o = State.permanent(s, id),
          must_attack?(s, o) and not has?(s, o, :attacks_that_player),
          payable?.(id, w),
          do: {:attack, id, w}
        ) ++ [:done]

    %Decision{player: p, kind: :attack, options: options, context: %{declared: declared}}
  end

  # 508.1g, 701.43d.
  def decision(%State{pending: {:exert_attackers, p, [id | _], _, declared}}),
    do: %Decision{
      player: p,
      kind: :exert_attacker,
      options: [:exert, :decline],
      context: %{attacker: id, declared: declared}
    }

  def decision(%State{pending: {:declare_blockers, p, blocks}} = s) do
    # 509.1c: only as many block as can be paid for, and nobody has to pay to block.
    each = block_cost(s, p)
    more = if each == 0, do: :any, else: more_blockers(s, p, each, blocks)

    # 509.1b: one that can't block alone is declared after another.
    free =
      for o <- State.creatures(s, p),
          more == :any or more > 0 or Enum.any?(blocks, &(elem(&1, 0) == o.id)),
          block_payable?(s, p, each, o, blocks),
          not o.tapped,
          blocks_left?(s, o, blocks),
          blocks != [] or not has?(s, o, :cant_block_alone),
          do: o

    attackers = Enum.map(attacking(s), &State.permanent(s, &1))

    options =
      case {half_blocked_menace(s, attackers, blocks),
            if(each == 0,
              do:
                provoked(s, free, attackers, blocks) ++
                  blocks_if_able(s, free, attackers, blocks) ++
                  must_block(s, free, attackers, blocks),
              else: []
            )} do
        # 509.1b: a menace attacker with one blocker needs another before blocks are done.
        {%{} = attacker, _} ->
          for b <- free,
              {b.id, attacker.id} not in blocks,
              can_block?(s, b, attacker),
              do: {:block, b.id, attacker.id}

        # 509.1c: a creature provoked (702.39a) blocks the provoking creature if able.
        {nil, [_ | _] = required} ->
          required

        {nil, []} ->
          offered =
            for b <- free,
                a <- attackers,
                {b.id, a.id} not in blocks,
                can_block?(s, b, a),
                menace_satisfiable?(s, a, blocks, free),
                more == :any or min_blockers(s, a) in [1 | Enum.to_list(1..more//1)] or
                  Enum.any?(blocks, &(elem(&1, 1) == a.id)),
                not enough_blockers?(s, a, blocks),
                do: {:block, b.id, a.id}

          offered ++ [:done]
      end

    %Decision{player: p, kind: :block, options: options, context: %{blocks: blocks}}
  end

  # An attacker's damage is divided by the attacking player, a blocker's among the
  # creatures it blocks by its controller (510.1c-d).
  def decision(%State{pending: {:assign_combat_damage, _p, [attacker | _], assignments}} = s) do
    object = State.permanent(s, attacker)
    options = for split <- assignments(s, object, assigned(assignments)), do: {:assign, split}

    %Decision{
      player: object.controller,
      kind: :assign_damage,
      options: options,
      context: %{attacker: attacker}
    }
  end

  def apply(%State{pending: {:declare_attackers, p, declared}} = s, {:attack, id}),
    do: %{s | pending: {:declare_attackers, p, declared ++ [id]}}

  def apply(%State{pending: {:declare_attackers, p, declared}} = s, {:attack, id, walker}) do
    %{
      s
      | pending:
          {:declare_attackers, p, if(id in declared, do: declared, else: declared ++ [id])},
        attack_targets: Map.put(s.attack_targets, id, walker)
    }
  end

  # 508.1g: optional costs to attack: whether to exert each creature that may be as it attacks.
  def apply(%State{pending: {:declare_attackers, p, declared}} = s, :done) do
    case Enum.filter(declared, &may_exert?(s, State.permanent(s, &1))) do
      [] -> declared(s, p, declared, [])
      ids -> %{s | pending: {:exert_attackers, p, ids, [], declared}}
    end
  end

  def apply(%State{pending: {:exert_attackers, p, [id | more], exerted, declared}} = s, choice) do
    exerted = if choice == :exert, do: [id | exerted], else: exerted

    if more == [],
      do: declared(s, p, declared, exerted),
      else: %{s | pending: {:exert_attackers, p, more, exerted, declared}}
  end

  def apply(%State{pending: {:declare_blockers, p, blocks}} = s, {:block, blocker, attacker}),
    do: %{s | pending: {:declare_blockers, p, blocks ++ [{blocker, attacker}]}}

  # 509.2: once blocks are declared the active player gets priority.
  # (509.1d: once what blocking costs is paid.)
  def apply(%State{pending: {:declare_blockers, p, blocks}} = s, :done) do
    case blocks_cost(s, block_cost(s, p), blocks) do
      0 -> blocks_paid(s, p, blocks)
      n -> Doppelgang.Casting.start_block_cost(s, p, n, blocks)
    end
  end

  def apply(
        %State{pending: {:assign_combat_damage, _p, [attacker | rest], assignments}} = s,
        {:assign, split}
      ) do
    next_assignment(s, rest, Map.put(assignments, attacker, split))
  end

  # 508.1c: "No more than one creature can attack this planeswalker each combat."
  defp enough_attackers?(s, o, declared) do
    limits = for {:max_attackers, n} <- Characteristics.keywords(s, o), do: n

    limits != [] and
      Enum.count(declared, &(s.attack_targets[&1] == o.id)) >= Enum.min(limits)
  end

  defp may_exert?(s, o),
    do: o.card.may_exert and not Characteristics.abilities_lost?(s, o)

  # 508.1f: attacking creatures tap, unless they have vigilance (702.20b). 508.1h-j: then what
  # attacking costs is paid. 508.2: then the active player gets priority.
  defp declared(s, p, declared, exerted) do
    n = attacks_cost(s, declared, {attack_cost(s, p), attack_cost(s, p, :walkers)})
    s = tapped_to_attack(s, declared)

    if n == 0,
      do: attack_paid(s, p, declared, exerted),
      else: Doppelgang.Casting.start_attack_cost(s, p, n, declared, exerted)
  end

  defp tapped_to_attack(s, declared) do
    Enum.reduce(declared, s, fn id, s ->
      if has?(s, State.permanent(s, id), :vigilance), do: s, else: State.tap(s, id)
    end)
  end

  # "Creatures can't attack you unless their controller pays {1} for each of those creatures"
  # (`player_has: {:attack_costs, n}`), of `p`'s opponent's permanents.
  #
  # Those that say "attack you or planeswalkers you control" (`{:attack_costs, n, :walkers}`) cost as much
  # for one that attacks a planeswalker, and "planeswalkers you control" (`:only_walkers`) only that.
  defp attack_cost(s, p, attacked \\ :player) do
    Enum.sum(
      for o <- Characteristics.saying(s, :player_has),
          o.controller != p,
          said <- o.card.player_has,
          n = attack_costs(s, o, said, attacked),
          do: n
    ) +
      Enum.sum(
        for %{attack_costs: n, player: q} = effect <- s.effects,
            q != p,
            attacked == :player or Map.get(effect, :walkers, false),
            do: n
      )
  end

  defp attack_costs(_s, _o, {:attack_costs, n}, :player), do: n

  defp attack_costs(s, o, {:attack_costs, n, of}, attacked) do
    if of == :walkers or (of == :player and attacked == :player) or
         (of == :only_walkers and attacked == :walkers),
       do: Doppelgang.Tally.count(s, o, n)
  end

  defp attack_costs(s, o, {:if, condition, {kind, _} = costs}, attacked)
       when kind == :attack_costs,
       do:
         if(Doppelgang.Condition.holds?(s, condition, o.controller, o),
           do: attack_costs(s, o, costs, attacked)
         )

  defp attack_costs(_s, _o, _said, _attacked), do: nil

  # What all of `declared` attacking costs, with what each of them does at a player and at a planeswalker.
  defp attacks_cost(s, declared, costs),
    do: Enum.sum(for id <- declared, do: attacker_cost(s, id, s.attack_targets[id], costs))

  defp attacker_cost(s, id, walker, {at_player, at_walker}) do
    # (A battle is no planeswalker.)
    walker = walker && State.permanent(s, walker)

    cost =
      cond do
        walker == nil -> at_player
        :planeswalker in walker.card.types -> at_walker
        true -> 0
      end

    cost + own_cost(s, State.permanent(s, id), :attacks_for)
  end

  # "Enchanted creature can't attack or block unless its controller pays {3}": `{:attacks_for, 3}`,
  # `{:blocks_for, 3}`.
  defp own_cost(_s, nil, _kind), do: 0

  defp own_cost(s, o, kind),
    do: Enum.sum(for {^kind, n} <- Characteristics.keywords(s, o), do: n)

  @doc "The blocks declared, once what they cost is paid."
  def blocks_paid(s, p, blocks) do
    %{s | pending: nil, blocks: blocks}
    |> State.event({:block, p, blocks})
    |> Turn.give_priority(s.active)
  end

  defp blockers(blocks), do: blocks |> Enum.uniq_by(&elem(&1, 0)) |> length()

  # "As long as ~ is attacking, creatures can't block unless their controller pays {1} for each of
  # those creatures": whoever controls the permanent that says so.
  defp block_cost(s, p) do
    Enum.sum(
      for o <- Characteristics.saying(s, :player_has),
          o.controller != p,
          {:if, condition, {:block_costs, n}} <- o.card.player_has,
          Doppelgang.Condition.holds?(s, condition, o.controller, o),
          do: n
    )
  end

  defp blocks_cost(s, each, blocks) do
    Enum.sum(
      for id <- blocks |> Enum.map(&elem(&1, 0)) |> Enum.uniq(),
          do: each + own_cost(s, State.permanent(s, id), :blocks_for)
    )
  end

  # Whether what blocking costs this creature itself can be paid with the rest.
  defp block_payable?(s, p, each, o, blocks) do
    own = own_cost(s, o, :blocks_for)

    own == 0 or Enum.any?(blocks, &(elem(&1, 0) == o.id)) or
      Doppelgang.Mana.affordable?(s, p, [blocks_cost(s, each, blocks) + each + own])
  end

  # How many more creatures than those declared `p` could pay for blocking with.
  defp more_blockers(s, p, each, blocks) do
    there = blockers(blocks)

    Enum.find(length(State.creatures(s, p))..1//-1, 0, fn k ->
      Doppelgang.Mana.affordable?(s, p, [each * (there + k)])
    end)
  end

  @doc "The attack declared, once what it costs is paid."
  def attack_paid(s, p, declared, exerted) do
    s = Enum.reduce(exerted, s, &State.exert(&2, &1))
    names = for id <- declared, do: {id, State.permanent(s, id).card.name, attacked(s, id)}

    %{s | pending: nil, attackers: declared}
    |> State.event({:attack, p, names})
    |> Turn.give_priority(s.active)
  end

  ## Declare blockers

  @doc """
  509.1a: the defending player chooses blocks with their untapped
  creatures; if no legal block is possible, there's nothing to declare.
  """
  def start_blockers(%State{} = s) do
    defender = State.next_player(s, s.active)
    declaring = %{s | pending: {:declare_blockers, defender, []}}

    if decision(declaring).options == [:done],
      do: s |> State.event({:block, defender, []}) |> Turn.give_priority(s.active),
      else: declaring
  end

  @doc """
  Whether `blocker` may block `attacker`: 702.9b, a creature with flying
  can't be blocked except by creatures with flying or reach (702.17b).
  """
  #
  # 702.28b: a creature with shadow can block or be blocked only by creatures with shadow.
  # "Can't be blocked", "can't be blocked by white creatures" and "can't be blocked except
  # by creatures with haste" and "can block only creatures with flying" (509.1b). 702.14c: landwalk, while the defending player (the
  # blocker's controller) controls a land of that type.
  def can_block?(game, blocker, attacker) do
    attacking = Characteristics.keywords(game, attacker)
    blocking = Characteristics.keywords(game, blocker)

    # 702.16f: a creature with protection can't be blocked by creatures with that quality.
    # 702.147a: a creature with decayed can't block.
    # "Can't block creatures with power 2 or greater."
    :cant_block not in blocking and not barred?(game, blocker) and
      not block_barred?(game, blocker, attacker) and
      :decayed not in blocking and :unblockable not in attacking and
      not Characteristics.protected_from?(game, attacker, blocker) and
      (:shadow in attacking == :shadow in blocking or
         (:shadow in attacking and :blocks_shadow in blocking)) and
      (:flying not in attacking or :flying in blocking or :reach in blocking) and
      not Enum.any?(
        for({:cant_be_blocked_by, quality} <- attacking, do: quality),
        &Characteristics.has_quality?(game, blocker, &1)
      ) and
      not Enum.any?(
        for({:cant_block_quality, quality} <- blocking, do: quality),
        &Characteristics.has_quality?(game, attacker, &1)
      ) and
      not Enum.any?(
        for({:cant_block_these, requirement} <- blocking, do: requirement),
        &Target.matches?(game, attacker, &1, blocker.controller, blocker.id)
      ) and
      Enum.all?(attacking, &evaded?(game, &1, blocker, blocking)) and
      not outpowered?(game, attacker, blocker, attacking) and
      not ring_evades?(game, attacker, blocker) and
      not too_weak?(game, attacker, blocker, attacking) and
      not intimidated?(game, attacker, blocker, attacking) and
      Enum.all?(blocking, &blocks?(&1, attacking))
  end

  # "Creatures with flying can't block creatures you control."
  defp block_barred?(game, blocker, attacker) do
    Enum.any?(Characteristics.saying(game, :blockers_barred), fn o ->
      o.controller == attacker.controller and
        Enum.any?(o.card.blockers_barred, &Target.matches?(game, blocker, &1, o.controller, o.id))
    end)
  end

  # An effect of this turn's by which creatures of a kind can't block (611.2c).
  defp barred?(game, blocker) do
    Enum.any?(game.effects, fn
      %{cant_block: requirement, player: p} -> Target.matches?(game, blocker, requirement, p, nil)
      _ -> false
    end)
  end

  # The Ring's first ability (701.54c): "Your Ring-bearer ... can't be blocked by creatures
  # with greater power."
  defp ring_evades?(game, attacker, blocker),
    do:
      Characteristics.ring_bearer?(game, attacker) and
        Characteristics.power(game, blocker) > Characteristics.power(game, attacker)

  # "Can block only creatures with flying" (509.1b).
  defp blocks?({:blocks_only, keyword}, attacking), do: keyword in attacking
  defp blocks?(_keyword, _attacking), do: true

  # (By creatures with any one of several.)
  defp evaded?(_game, {:only_blocked_by, keyword}, _blocker, blocking),
    do: Enum.any?(List.wrap(keyword), &(&1 in blocking))

  defp evaded?(game, {:landwalk_of, lands}, blocker, _blocking) do
    not Enum.any?(
      game.battlefield,
      &(&1.controller == blocker.controller and Target.matches?(game, &1, lands, nil, nil))
    )
  end

  defp evaded?(game, {:landwalk, type}, blocker, _blocking) do
    State.player_has?(game, blocker.controller, {:landwalk_ignored, type}) or
      State.player_has?(game, blocker.controller, {:landwalk_ignored, :any}) or
      not Enum.any?(game.battlefield, fn o ->
        o.controller == blocker.controller and Card.land?(o.card) and
          type in Characteristics.subtypes(game, o)
      end)
  end

  # 702.36b: fear, blocked only by artifact creatures and/or black creatures.
  defp evaded?(game, :fear, blocker, _blocking),
    do:
      :artifact in Characteristics.types(game, blocker) or
        :B in Characteristics.colours(game, blocker)

  # (702.118b, skulk: `outpowered?/4`.)

  # 702.31b: horsemanship, blocked only by creatures with horsemanship.
  defp evaded?(_game, :horsemanship, _blocker, blocking), do: :horsemanship in blocking

  # "Can't be blocked by creatures with power 2 or greater" (or less).
  defp evaded?(game, {:cant_be_blocked_by_power, :at_least, n}, blocker, _blocking),
    do: Characteristics.power(game, blocker) < n

  defp evaded?(game, {:cant_be_blocked_by_power, :at_most, n}, blocker, _blocking),
    do: Characteristics.power(game, blocker) > n

  # "Can't be blocked except by Walls and/or creatures with flying", "can't be blocked by Vampires".
  defp evaded?(game, {:blocked_only_by, what}, blocker, _blocking),
    do: Enum.any?(what, &Target.matches?(game, blocker, &1, nil, nil))

  defp evaded?(game, {:not_blocked_by, what}, blocker, _blocking),
    do: not Enum.any?(what, &Target.matches?(game, blocker, &1, nil, nil))

  defp evaded?(_game, _keyword, _blocker, _blocking), do: true

  # "Creatures with power less than ~'s power can't block it."
  defp too_weak?(game, attacker, blocker, attacking),
    do:
      :not_blocked_by_weaker in attacking and
        Characteristics.power(game, blocker) < Characteristics.power(game, attacker)

  # 702.118b: skulk, not blocked by creatures with greater power.
  defp outpowered?(game, attacker, blocker, attacking),
    do:
      :skulk in attacking and
        Characteristics.power(game, blocker) > Characteristics.power(game, attacker)

  # 702.13b: intimidate, blocked only by artifact creatures and creatures that share a colour with it.
  defp intimidated?(game, attacker, blocker, attacking) do
    :intimidate in attacking and :artifact not in Characteristics.types(game, blocker) and
      Enum.all?(
        Characteristics.colours(game, attacker),
        &(&1 not in Characteristics.colours(game, blocker))
      )
  end

  # 509.1a: each creature blocks one attacker, or one more with "can block an additional
  # creature each combat".
  defp blocks_left?(s, o, blocks) do
    n = Enum.count(blocks, &(elem(&1, 0) == o.id))

    n == 0 or (n == 1 and has?(s, o, :extra_block)) or has?(s, o, :blocks_any_number) or
      Enum.any?(Characteristics.keywords(s, o), &match?({:extra_blocks, more} when n <= more, &1))
  end

  # Blocks a provoked creature still has to make (702.39a): one if it can block the
  # creature that provoked it and isn't yet.
  defp provoked(s, free, attackers, blocks) do
    for %{object: b, must_block: a} <- s.effects,
        blocker = Enum.find(free, &(&1.id == b)),
        blocker != nil,
        attacker = Enum.find(attackers, &(&1.id == a)),
        attacker != nil,
        {b, a} not in blocks,
        can_block?(s, blocker, attacker),
        menace_satisfiable?(s, attacker, blocks, free),
        do: {:block, b, a}
  end

  # 509.1c: a creature that "blocks if able" and isn't blocking yet: any attacker it can.
  defp blocks_if_able(s, free, attackers, blocks) do
    for b <- free,
        has?(s, b, :blocks_each_combat),
        not Enum.any?(blocks, &(elem(&1, 0) == b.id)),
        a <- attackers,
        not enough_blockers?(s, a, blocks),
        can_block?(s, b, a),
        menace_satisfiable?(s, a, blocks, free),
        do: {:block, b.id, a.id}
  end

  # 509.1c: "must be blocked if able": while no creature blocks it, a block of it, if any
  # creature can make one.
  # ("All creatures able to block it do so", `:lure`: every one of them, not just one.)
  defp must_block(s, free, attackers, blocks) do
    for a <- attackers,
        has?(s, a, :lure) or
          (has?(s, a, :must_be_blocked) and not Enum.any?(blocks, &(elem(&1, 1) == a.id))),
        not enough_blockers?(s, a, blocks),
        menace_satisfiable?(s, a, blocks, free),
        b <- free,
        {b.id, a.id} not in blocks,
        can_block?(s, b, a),
        do: {:block, b.id, a.id}
  end

  defp half_blocked_menace(s, attackers, blocks) do
    Enum.find(attackers, fn a ->
      n = Enum.count(blocks, &(elem(&1, 1) == a.id))
      n > 0 and n < min_blockers(s, a)
    end)
  end

  # 509.1b: "can't be blocked by more than one creature".
  defp enough_blockers?(s, attacker, blocks) do
    Enum.any?(Characteristics.keywords(s, attacker), fn
      {:max_blockers, n} -> Enum.count(blocks, &(elem(&1, 1) == attacker.id)) >= n
      _ -> false
    end)
  end

  # 702.110b: a first blocker for a menace attacker only if a second could join it; for
  # "can't be blocked except by three or more creatures" (509.1b), two more.
  defp menace_satisfiable?(s, attacker, blocks, free) do
    case min_blockers(s, attacker) do
      1 ->
        true

      n ->
        Enum.any?(blocks, &(elem(&1, 1) == attacker.id)) or
          Enum.count(free, &can_block?(s, &1, attacker)) >= n
    end
  end

  # How many creatures it takes to block it.
  defp min_blockers(s, attacker) do
    keywords = Characteristics.keywords(s, attacker)

    cond do
      {:min_blockers, 3} in keywords -> 3
      :menace in keywords -> 2
      true -> 1
    end
  end

  ## Combat damage

  @doc """
  510.4: the creatures in combat with first strike or double strike, who
  deal damage in the first-strike combat damage step.
  """
  def first_strikers(%State{} = s) do
    for id <- in_combat(s),
        o = State.permanent(s, id),
        has?(s, o, :first_strike) or has?(s, o, :double_strike),
        do: id
  end

  @doc """
  510.1: works out who deals damage to what in this combat damage step
  (`:first_strike` or `:regular`): each creature in turn, attackers first,
  its controller choosing how to divide its damage when there's more than
  one way (each seeing what the others were assigned before it, 510.1c).
  """
  def start_damage(%State{} = s, step) do
    s = if step == :first_strike, do: %{s | first_strikers: first_strikers(s)}, else: s
    dealing = dealing(s)
    blockers = s.blocks |> Enum.map(&elem(&1, 0)) |> Enum.uniq()

    to_divide =
      for id <- attacking(s) ++ blockers, id in dealing, State.permanent(s, id) != nil, do: id

    next_assignment(s, to_divide, %{})
  end

  # A creature with one way to assign its damage assigns it that way; otherwise its
  # controller is asked.
  defp next_assignment(s, [], assignments), do: deal_damage(%{s | pending: nil}, assignments)

  defp next_assignment(s, [id | rest] = left, assignments) do
    case assignments(s, State.permanent(s, id), assigned(assignments)) do
      [split] -> next_assignment(s, rest, Map.put(assignments, id, split))
      _ -> %{s | pending: {:assign_combat_damage, s.active, left, assignments}}
    end
  end

  # 510.4: in the first-strike step, the first strikers; in the regular one, everyone who
  # didn't have first strike or double strike as the first step began, plus those with
  # double strike now. Without a first-strike step, `first_strikers` is empty.
  defp dealing(%State{step: :first_strike_damage} = s), do: s.first_strikers

  defp dealing(s) do
    for id <- in_combat(s),
        id not in s.first_strikers or has?(s, State.permanent(s, id), :double_strike),
        do: id
  end

  # 510.1b: an unblocked attacker damages the defending player. 510.1c: a blocked one
  # damages its blockers, or nothing if none are left (unless it has trample, 702.19e).
  # 510.1d: each blocker damages the attacker it blocks, if that's still there. 510.2:
  # all at once.
  defp deal_damage(s, assignments) do
    dealing = dealing(s)

    from_attackers =
      for id <- attacking(s),
          id in dealing,
          attacker = State.permanent(s, id),
          {target, amount} <- split_of(attacker, assignments),
          do: {attacker, target, amount}

    from_blockers =
      for blocker_id <- s.blocks |> Enum.map(&elem(&1, 0)) |> Enum.uniq(),
          blocker_id in dealing,
          blocker = State.permanent(s, blocker_id),
          blocker != nil,
          {target, amount} <- split_of(blocker, assignments),
          do: {blocker, target, amount}

    s
    |> Damage.deal_all(from_attackers ++ from_blockers, :combat_damage)
    |> Turn.give_priority(s.active)
  end

  defp split_of(creature, assignments),
    do: for({target, n} <- Map.fetch!(assignments, creature.id), do: {target(target), n})

  defp target({:player, _} = player), do: player
  defp target(id), do: {:permanent, id}

  @doc """
  Every legal way for an attacking creature to assign its combat damage,
  each a list of `{blocker_id or {:player, p}, amount}`; for a blocker, among
  the attackers it blocks (510.1d: more than one with "can block an
  additional creature").
  """
  def assignments(game, creature, assigned \\ %{}) do
    if creature.id in game.attackers,
      do: attacker_assignments(game, creature, assigned),
      else: blocker_assignments(game, creature)
  end

  # 510.1c: the damage other creatures have been assigned to deal to each creature this
  # step, by its id.
  defp assigned(assignments) do
    for {_, split} <- assignments, {id, n} <- split, is_integer(id), reduce: %{} do
      acc -> Map.update(acc, id, n, &(&1 + n))
    end
  end

  # 510.1: the power it assigns, or its toughness if an effect says so.
  # Loot, the Anomaly: a negative power as though it were positive.
  defp damage_amount(game, o) do
    cond do
      has?(game, o, :assigns_none) ->
        0

      has?(game, o, :assigns_toughness) ->
        Characteristics.toughness(game, o)

      has?(game, o, :assigns_greater_toughness) ->
        max(power(game, o), Characteristics.toughness(game, o))

      has?(game, o, :assigns_negative_power) ->
        abs(power(game, o))

      true ->
        power(game, o)
    end
  end

  defp blocker_assignments(game, blocker) do
    attackers =
      for {b, a} <- game.blocks, b == blocker.id, a in game.attackers, live?(game, a), do: a

    amount = max(damage_amount(game, blocker), 0)

    for split <- divisions(amount, max(length(attackers), 1), lethals(game, blocker, attackers)),
        do: Enum.zip(attackers, split)
  end

  defp attacker_assignments(game, attacker, assigned) do
    defender =
      case game.attack_targets do
        %{} = targets when is_map_key(targets, attacker.id) ->
          walker = targets[attacker.id]
          if live?(game, walker), do: walker, else: nil

        _ ->
          {:player, Enum.find(game.order, &(&1 != attacker.controller))}
      end

    amount = max(damage_amount(game, attacker), 0)
    blocked? = Enum.any?(game.blocks, fn {_, a} -> a == attacker.id end)
    blockers = for {b, a} <- game.blocks, a == attacker.id, live?(game, b), do: b
    trample? = has?(game, attacker, :trample)

    # 510.1c: as though it weren't blocked, if its controller wants.
    whole =
      if blocked? and defender != nil and has?(game, attacker, :assigns_unblocked),
        do: [[{defender, amount}]],
        else: []

    whole ++
      blocked_assignments(
        game,
        attacker,
        {defender, amount, blocked?, blockers, trample?},
        assigned
      )
  end

  defp blocked_assignments(
         game,
         attacker,
         {defender, amount, blocked?, blockers, trample?},
         assigned
       ) do
    cond do
      # 506.4: the planeswalker it attacks is gone, so an unblocked attacker deals no damage.
      defender == nil and (not blocked? or (blockers == [] and trample?)) ->
        [[]]

      defender == nil and trample? ->
        for split <- divisions(amount, length(blockers), lethals(game, attacker, blockers)),
            do: Enum.zip(blockers, split)

      not blocked? ->
        [[{defender, amount}]]

      # 702.19e: a trampler whose blockers are all gone assigns all its damage to the player.
      blockers == [] and trample? ->
        [[{defender, amount}]]

      blockers == [] ->
        [[]]

      not trample? ->
        for split <- divisions(amount, length(blockers), lethals(game, attacker, blockers)),
            do: Enum.zip(blockers, split)

      true ->
        trample_assignments(game, attacker, blockers, defender, amount, assigned)
    end
  end

  # 702.19b: the player may be assigned damage only once every blocker has been assigned
  # lethal damage, taking deathtouch (702.2c), damage already marked and damage other
  # creatures are assigning it in this step (510.1c) into account.
  defp trample_assignments(game, attacker, blockers, defender, amount, assigned) do
    lethal =
      Map.new(blockers, fn b ->
        blocker = permanent(game, b)
        left = Characteristics.toughness(game, blocker) - blocker.damage - Map.get(assigned, b, 0)
        {b, min(lethal_damage(game, attacker, blocker), max(left, 0))}
      end)

    for split <- divisions(amount, length(blockers) + 1, Enum.map(blockers, &lethal[&1])),
        {to_blockers, [to_player]} = Enum.split(split, length(blockers)),
        pairs = Enum.zip(blockers, to_blockers),
        to_player == 0 or Enum.all?(pairs, fn {b, n} -> n >= lethal[b] end),
        do: pairs ++ [{defender, to_player}]
  end

  @doc """
  702.19b, 702.2c: the damage that would be lethal to `blocker` from
  `source`: its toughness less the damage already on it, or 1 from a
  source with deathtouch.
  """
  def lethal_damage(game, source, blocker) do
    if has?(game, source, :deathtouch),
      do: 1,
      else: max(Characteristics.toughness(game, blocker) - blocker.damage, 1)
  end

  defp permanent(game, id), do: Enum.find(game.battlefield, &(&1.id == id))
  defp live?(game, id), do: permanent(game, id) != nil

  # Attackers still on the battlefield (a creature that leaves is removed from combat, 506.4).
  defp attacking(s), do: Enum.filter(s.attackers, &State.permanent(s, &1))

  defp in_combat(s) do
    blockers = for {b, _} <- s.blocks, State.permanent(s, b) != nil, do: b
    attacking(s) ++ blockers
  end

  # Every way to split `amount` into `parts` non-negative whole numbers. A creature of power 60 that five others block has
  # millions of ways, which no player goes through and no memory holds: with more than @most_divisions each part is
  # nothing, what is lethal to it (`lethals`, for the first parts) or all that's left, and the last takes the rest.
  @most_divisions 2_000
  defp divisions(amount, parts, lethals) do
    if ways(amount, parts) <= @most_divisions,
      do: all_divisions(amount, parts),
      else: amount |> sensible(parts, lethals) |> Stream.uniq() |> Enum.take(@most_divisions)
  end

  defp all_divisions(amount, 1), do: [[amount]]

  defp all_divisions(amount, parts),
    do:
      for(
        first <- amount..0//-1,
        rest <- all_divisions(amount - first, parts - 1),
        do: [first | rest]
      )

  defp sensible(amount, 1, _lethals), do: [[amount]]

  defp sensible(amount, parts, lethals) do
    {lethal, lethals} = List.pop_at(lethals, 0, amount)

    # (Lethal first: with very many blockers only the first ways are kept.)
    Stream.flat_map(Enum.uniq([min(lethal, amount), amount, 0]), fn first ->
      Stream.map(sensible(amount - first, parts - 1, lethals), &[first | &1])
    end)
  end

  # How many ways there are: (amount + parts - 1) over (parts - 1), as far as it matters.
  defp ways(amount, parts) do
    Enum.reduce_while(1..(parts - 1)//1, 1, fn i, n ->
      n = div(n * (amount + i), i)
      if n > @most_divisions, do: {:halt, n}, else: {:cont, n}
    end)
  end

  defp lethals(game, source, ids),
    do: for(id <- ids, do: lethal_damage(game, source, permanent(game, id)))

  @doc "511.3: as the end of combat step ends, creatures are removed from combat."
  def remove_from_combat(%State{} = s),
    do: %{s | attackers: [], blocks: [], first_strikers: [], attack_targets: %{}}
end
