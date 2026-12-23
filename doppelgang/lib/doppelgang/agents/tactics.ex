defmodule Doppelgang.Agents.Tactics do
  @moduledoc """
  General tactical rules for `Doppelgang.Agents.Rules`, each switched on by name in the agent
  option `tactics:` (a list; `:all` for every one; default `default/0`), judged on the board and the
  card's effects, never on names:

    * `:timing`: the lookahead (`Consider`, `Learn`) never imagines a combat trick, pump or
      temporary-control spell, or an "until end of turn" ability, except an instant after
      blocks are declared that changes the fight (`Spells.trick_worth/2`): the value network
      sees such a boost still on the board and likes it at the wrong moment.
    * `:wipe`: a spell that destroys or exiles every creature (of a kind) is cast in its first
      main phase when it takes clearly more of their creatures' worth than ours
      (`wipe_margin:`) and we are in danger or well behind on the board.
    * `:threaten`: a spell that gains control of a creature until end of turn, with haste, is
      cast in its first main phase when attacking with it is lethal or adds a large share
      (`swing:` of their life) of damage; it takes their creature, and not ours.
    * `:alpha`: a sorcery that boosts every creature of ours is cast before combat when the
      attack it makes is lethal, or adds a large share (`swing:`) of their life.
    * `:ramp`: a spell that can fetch a basic land is cast when we have no land in hand and
      few on the battlefield (`ramp_lands:`), or when its other mode (a fight) is a clean kill.
    * `:modes`: a modal spell that can boost our creatures or make tokens makes the tokens
      unless the boost wins a fight right now, and is cast at the end of their turn or when
      they attack.
    * `:unblockable`: an ability that makes a creature unblockable is used on our best
      attacker that a blocker could stop, with mana to spare, once attackers are declared,
      and always on ours.
    * `:walker`: with a planeswalker out, enough creatures stay home to block what could
      attack it.
    * `:sacrifice`: an optional "sacrifice another creature, if you do ..." that draws a card or
      makes the creature unblockable is taken when a creature worth at most `fodder:` (default
      2.0, a 1/1) can go.
    * `:sink`: with nothing left to cast, spare mana goes into an untargeted ability that draws,
      makes tokens or counters, or makes the opponent discard (when they hold cards), in the
      second main phase or the end of their turn.
    * `:flash`: a creature with flash is not cast in our own turn: it waits for the end of
      their turn, or ambushes an attacker it would kill and survive.
    * `:evoke`: a creature whose enters trigger kills creatures (divided or single damage,
      destroy, exile) is cast for an alternative cost that gives up cards (evoke) when
      what the trigger kills is worth `evoke_margin:` (default 1.0) times more than the card
      it exiles and the creature it sacrifices (half of it counted, it could be cast later).
    * `:hold`: an instant that removes a creature (destroy, exile, -X/-X) is held back outside
      combat unless its best target is worth `hold:` (default 3.0); in combat, a -X/-X goes on
      the creature in a block whose shrinking changes the fight most (`fight_gain:`).
    * `:bluff`: a cheap attacker (worth 3 or less) that would die to the best block for
      nothing stays home when our hand is empty, so it is no bluff.
    * `:thrown`: an attacker the lookahead adds to the rules' attack that they block and kill
      for nothing, with no trick of ours to punish the block, costs it `thrown_cost:`
      (default 0.08) of win chance, so the value network has to be sure it's worth it.
    * `:patient`: an attacker that would trade down by more than 3 (die taking that much less
      than it is worth) stays home unless the attack is lethal.
    * `:free`: an attacker they have no good block for, that can't block any attacker of
      theirs that matters, attacks even if the lookahead kept it home.
    * `:life`: with life to spare (`safe_life:`, default 10, after what would get through), a
      block that loses more than 2 worth over what it takes is not made; against an attack
      that looks like a bluff (cards and mana open), no gang blocks.
    * `:worth`: a creature that can grow (an ability that makes it bigger with mana) or lifts
      the rest of ours (an anthem) is worth more in trades and blocks.
    * `:resolve`: a spell or ability that would lose the game as it resolves (its own
      triggers and the opponent's death and enters triggers included, played out on a guess
      of the hidden cards) is not made; the next best is.
    * `:targets`: what helps (a boost, an evasion grant) targets ours and what takes control
      targets theirs, whatever the lookahead prefers.

  In danger: what would get through our blockers next turn, taking the biggest attackers as
  blocked, leaves us within `danger:` life (default 4, Forge's threshold) of dead.
  """

  alias Doppelgang.{Card, Characteristics, Combat, Object, Target}
  alias Doppelgang.Agents.{Fight, Spells}

  @all [
    :resolve,
    :timing,
    :wipe,
    :threaten,
    :alpha,
    :ramp,
    :modes,
    :unblockable,
    :walker,
    :sacrifice,
    :sink,
    :targets,
    :flash,
    :evoke,
    :hold,
    :bluff,
    :thrown,
    :patient,
    :free,
    :life,
    :worth
  ]

  # The tactics that only correct plain mistakes (a steal aimed at our own creature, an
  # optional sacrifice never taken, a mode never chosen, unblockability given to theirs).
  @default [
    :resolve,
    :targets,
    :sacrifice,
    :modes,
    :unblockable,
    :flash,
    :evoke,
    :hold,
    :bluff,
    :thrown,
    :free,
    :worth
  ]

  @doc "Every tactic's name."
  def all, do: @all

  # The plain-mistake fixes: on whatever `tactics:` a saved agent carries.
  @fixes [:targets, :sacrifice, :modes, :resolve]

  @doc "`tactics` with the plain-mistake fixes always on."
  def with_fixes(:all), do: :all
  def with_fixes(tactics) when is_list(tactics), do: Enum.uniq(tactics ++ @fixes)
  def with_fixes(_), do: @fixes

  @doc "The plain-mistake fixes that no option switches off."
  def fixes, do: @fixes

  # The defaults when `enable:`/`disable:` replaced explicit `tactics:` lists (c9d51f9).
  @legacy_defaults [:targets, :sacrifice, :modes, :unblockable]

  @doc """
  The tactics `opts` play: `:all`; an explicit `tactics:` list as given (plus `extra_tactics:` and
  `enable:`); otherwise the defaults plus `enable:` (and `extra_tactics:`) minus `disable:`, so a
  tactic added to the defaults later reaches every option set that does not switch it off.
  """
  def effective(opts) do
    extra = Keyword.get(opts, :extra_tactics, []) ++ Keyword.get(opts, :enable, [])

    case Keyword.get(opts, :tactics) do
      :all -> :all
      list when is_list(list) -> Enum.uniq(list ++ extra)
      _ -> Enum.uniq(@default ++ extra) -- Keyword.get(opts, :disable, [])
    end
  end

  @doc """
  Saved play options with the tactics recorded as changes to the defaults. An explicit
  `tactics:` list becomes `disable:` of the defaults that existed when lists were saved
  (`targets`, `sacrifice`, `modes`, `unblockable`) it does not hold, and `enable:` of what it
  holds beyond the defaults; `extra_tactics:` joins `enable:`. `tactics: :all` is kept.
  """
  def migrate(params) do
    list = Keyword.get(params, :tactics)
    extra = Keyword.get(params, :extra_tactics, [])

    cond do
      list == :all or (list == nil and extra == []) ->
        params

      true ->
        enable =
          Enum.uniq(Keyword.get(params, :enable, []) ++ ((list || []) -- @default) ++ extra)

        legacy = if list, do: @legacy_defaults -- list, else: []
        disable = Enum.uniq(Keyword.get(params, :disable, []) ++ legacy) -- extra

        params
        |> Keyword.drop([:tactics, :extra_tactics, :enable, :disable])
        |> Keyword.put(:enable, enable)
        |> Keyword.put(:disable, disable)
    end
  end

  @doc "The tactics on unless `tactics:` says otherwise."
  def default, do: @default

  @doc "Whether `tactic` is on in `config`."
  def on?(%{tactics: :all}, tactic), do: tactic in @all
  def on?(%{tactics: tactics}, tactic) when is_list(tactics), do: tactic in tactics
  def on?(_config, _tactic), do: false

  @doc "The spell to cast or ability to use now by these rules, or nil."
  def priority(view, options, config) do
    if config.tactics in [[], nil] or Enum.any?(options, &match?({:play_land, _}, &1)) do
      nil
    else
      ambush(view, options, config) || evoke(view, options, config) ||
        fight(view, options, config) ||
        wipe(view, options, config) || threaten(view, options, config) ||
        alpha(view, options, config) || ramp(view, options, config) ||
        tokens(view, options, config) || unblockable(view, options, config) ||
        sink(view, options, config)
    end
  end

  ## Options held back

  @doc "`options` without the plays these rules hold for a better moment."
  def filter_options(view, options, config) do
    hold_flash? = on?(config, :flash) and view.active == view.player
    hold_removal? = on?(config, :hold) and view.stack == [] and not combat_step?(view)

    Enum.reject(options, fn
      {:cast, id} ->
        case Enum.find(view.hand, &(&1.id == id)) do
          nil ->
            false

          %{card: card} ->
            (hold_flash? and Card.creature?(card) and :flash in card.keywords) or
              (hold_removal? and poor_removal?(view, card, config))
        end

      _ ->
        false
    end)
  end

  defp combat_step?(view), do: view.step in [:declare_attackers, :declare_blockers]

  # An instant that gets rid of a creature, when none of theirs is worth `hold:` to us.
  defp poor_removal?(view, card, config) do
    card.spell != nil and card.enchant == nil and Card.instant?(card) and
      Card.role(card) == :removal and
      case Spells.removal_best(view, card) do
        {_id, worth} -> worth < Map.get(config, :hold, 3.0)
        nil -> false
      end
  end

  ## Flash creatures

  # Their attack: the flash creature that would kill an attacker and live blocks it.
  defp ambush(view, options, config) do
    with true <- on?(config, :flash) and view.active != view.player,
         true <- view.step == :declare_attackers and view.stack == [] and view.attackers != [],
         attackers = Enum.map(view.attackers, &find(view, &1)),
         {id, _} <-
           Enum.find_value(options, fn
             {:cast, id} ->
               card = (Enum.find(view.hand, &(&1.id == id)) || %{card: nil}).card

               if card != nil and Card.creature?(card) and :flash in card.keywords and
                    ambushes?(view, card, attackers),
                  do: {id, card}

             _ ->
               nil
           end) do
      {:cast, id}
    else
      _ -> nil
    end
  end

  defp ambushes?(view, card, attackers) do
    Enum.any?(attackers, fn a ->
      a != nil and a.controller != view.player and card.power != nil and
        card.power >= Characteristics.toughness(view, a) - a.damage and
        card.toughness > Characteristics.power(view, a) and
        not Characteristics.has?(view, a, :flying) and
        not Characteristics.has?(view, a, :deathtouch) and
        not Characteristics.has?(view, a, :first_strike)
    end)
  end

  ## Evoke

  # An alternative cast that exiles a card from hand and sacrifices the creature on entering,
  # taken when its enters trigger kills more than the two cards are worth, and only when
  # the creature could not be cast for mana now.
  defp evoke(view, options, config) do
    with true <- on?(config, :evoke) and view.stack == [],
         true <- my_main?(view) or view.active != view.player,
         true <- view.step in [:main1, :main2, :declare_attackers, :end] do
      margin = Map.get(config, :evoke_margin, 1.0)

      options
      |> Enum.flat_map(fn
        {:cast_with, id, :evoke} = option ->
          object = Enum.find(view.hand, &(&1.id == id))

          if object != nil and {:cast, id} not in options and
               (my_main?(view) or :flash in object.card.keywords) do
            gain = etb_kill_worth(view, object.card)
            spent = pitch_worth(view, object) + 0.5 * body_worth(object.card)
            if gain > 0 and gain >= spent * margin, do: [{gain - spent, option}], else: []
          else
            []
          end

        _ ->
          []
      end)
      |> Enum.max_by(&elem(&1, 0), fn -> nil end)
      |> case do
        {_, option} -> option
        nil -> nil
      end
    else
      _ -> nil
    end
  end

  defp my_main?(view), do: view.active == view.player and view.step in [:main1, :main2]

  # The cheapest card of the right colour it could exile: the card's worth, a land's 1.
  defp pitch_worth(view, object) do
    others = for o <- view.hand, o.id != object.id, do: Fight.value(view, o)
    Enum.min(others, fn -> 0.0 end)
  end

  defp body_worth(card) do
    if card.power == nil,
      do: 0.0,
      else:
        0.5 + card.power + 0.5 * (card.toughness || 0) +
          if(:double_strike in card.keywords, do: card.power, else: 0)
  end

  # What the enters trigger of `card` kills of theirs: divided damage by value per point of
  # toughness left, a single damage, destroy or exile on their best creature.
  defp etb_kill_worth(view, card) do
    theirs =
      for o <- view.battlefield,
          o.controller != view.player,
          Characteristics.creature?(view, o) or :planeswalker in o.card.types,
          do: o

    card.triggers
    |> Enum.filter(&match?(%{when: {:enters, :self, _}}, &1))
    |> Enum.map(fn %{targets: targets, effects: effects} ->
      divided = for {:divided, _filter, n} <- targets, do: n
      removes = for e <- effects, elem(e, 0) in [:destroy, :exile], do: e

      cond do
        divided != [] -> divided_worth(view, theirs, hd(divided))
        removes != [] -> theirs |> Enum.map(&Fight.value(view, &1)) |> Enum.max(fn -> 0.0 end)
        true -> 0.0
      end
    end)
    |> Enum.sum()
  end

  defp divided_worth(view, theirs, damage) do
    theirs
    |> Enum.map(fn o ->
      need =
        if Characteristics.creature?(view, o),
          do: max(Characteristics.toughness(view, o) - o.damage, 1),
          else: max(Map.get(o.counters, :loyalty) || 0, 1)

      {need, Fight.value(view, o)}
    end)
    |> Enum.sort_by(fn {need, worth} -> -worth / need end)
    |> Enum.reduce({damage, 0.0}, fn {need, worth}, {left, total} ->
      if need <= left, do: {left - need, total + worth}, else: {left, total}
    end)
    |> elem(1)
  end

  ## -X/-X in a fight

  defp fight(view, options, config) do
    with true <- on?(config, :hold) and view.step == :declare_blockers and view.blocks != [],
         {id, card} <- find_shrink(view, options),
         {_target, gain} <- fight_target(view, card),
         true <- gain >= Map.get(config, :fight_gain, 2.0) do
      {:cast, id}
    else
      _ -> nil
    end
  end

  defp find_shrink(view, options) do
    Enum.find_value(options, fn
      {:cast, id} ->
        card = (Enum.find(view.hand, &(&1.id == id)) || %{card: nil}).card

        if card != nil and card.spell != nil and card.enchant == nil and Card.instant?(card) and
             shrink_of(card) != nil,
           do: {id, card}

      _ ->
        nil
    end)
  end

  defp shrink_of(card) do
    Enum.find_value(card.spell.effects, fn
      {:pump, p, t, _} when is_integer(p) and is_integer(t) and (p < 0 or t < 0) -> {p, t}
      _ -> nil
    end)
  end

  # The creature of theirs in a block whose shrinking changes the fight most, and by how much.
  defp fight_target(view, card) do
    with {p, t} <- shrink_of(card) do
      base = fight_net(view, view)

      for id <- Enum.uniq(Enum.flat_map(view.blocks, &Tuple.to_list/1)),
          o = find(view, id),
          o != nil and o.controller != view.player,
          not Characteristics.has?(view, o, :hexproof),
          reduce: nil do
        best ->
          gain = fight_net(with_effect(view, o.id, p, t, []), view) - base
          if best == nil or gain > elem(best, 1), do: {o.id, gain}, else: best
      end
    end
  end

  # What our side comes out ahead by in the blocks declared: their creatures that die less ours.
  defp fight_net(view, worth_in) do
    me = view.player

    view.blocks
    |> Enum.group_by(&elem(&1, 1), &elem(&1, 0))
    |> Enum.map(fn {attacker_id, blocker_ids} ->
      attacker = find(view, attacker_id)
      blockers = Enum.map(blocker_ids, &find(view, &1))

      if attacker == nil or Enum.any?(blockers, &is_nil/1) do
        0.0
      else
        outcome = Fight.resolve(view, attacker, blockers)
        dead = Enum.filter(blockers, &(&1.id in outcome.dead))
        dead = if outcome.attacker_dies, do: [attacker | dead], else: dead

        Enum.sum(
          for c <- dead, do: if(c.controller == me, do: -1, else: 1) * Fight.value(worth_in, c)
        )
      end
    end)
    |> Enum.sum()
  end

  ## Attack filters

  @doc """
  `plan` (attacker objects' ids) after the attack rules: without attackers that would only
  be thrown away (`:bluff`), with attackers that gain nothing by staying home (`:free`).
  """
  def filter_attack(view, plan, config, best_block, eligible \\ fn _ -> true end) do
    me = view.player
    mine = for c <- creatures(view, me), do: c
    blockers = untapped(view, opponent(view))
    lethal? = can_win_now?(view)

    keep =
      if (on?(config, :bluff) or on?(config, :patient)) and not lethal? do
        trick? = trick_possible?(view)

        Enum.reject(plan, fn id ->
          a = find(view, id)

          case a && best_block.(a, blockers) do
            {_gain, outcome} ->
              loses = outcome.attacker_dies
              traded = Enum.sum(for b <- blockers, b.id in outcome.dead, do: Fight.value(view, b))

              (on?(config, :bluff) and loses and outcome.dead == [] and not trick? and
                 view.hand == [] and Fight.value(view, a) <= 3.0) or
                (on?(config, :patient) and loses and Fight.value(view, a) > traded + 3.0)

            _ ->
              false
          end
        end)
      else
        plan
      end

    if on?(config, :free) do
      extra =
        for c <- mine,
            c.id not in keep,
            c.id in attackable_ids(view),
            eligible.(c),
            best_block.(c, blockers) == nil,
            not defends?(view, c),
            do: c.id

      keep ++ extra
    else
      keep
    end
  end

  @doc """
  What the lookahead pays (in chances of winning) to send `attackers` (ids) over `rules` (the
  rules' own attackers): `:thrown` charges `thrown_cost:` (default 0.08) for each one they
  block and kill for nothing, when we hold no trick, as there are creatures to block them.
  """
  def thrown_cost(view, config, attackers, rules, best_block) do
    blockers = untapped(view, opponent(view))

    if on?(config, :thrown) and not trick_possible?(view) do
      thrown =
        for id <- attackers -- rules,
            a = find(view, id),
            match?({_, %{attacker_dies: true, dead: []}}, best_block.(a, blockers)),
            do: id

      min(length(thrown), length(blockers)) * Map.get(config, :thrown_cost, 0.08)
    else
      0.0
    end
  end

  defp attackable_ids(view), do: Enum.map(attackers(view), & &1.id)

  # Whether we hold a card that could be a trick and have mana for it.
  defp trick_possible?(view) do
    open =
      Enum.count(
        view.battlefield,
        &(&1.controller == view.player and Card.land?(&1.card) and not &1.tapped)
      )

    open > 0 and Enum.any?(view.hand, &(Card.instant?(&1.card) or :flash in &1.card.keywords))
  end

  # Whether the creature could block an attacker of theirs that hits for 2 or more.
  defp defends?(view, c) do
    Enum.any?(creatures(view, opponent(view)), fn d ->
      not Characteristics.has?(view, d, :defender) and Characteristics.power(view, d) >= 2 and
        Combat.can_block?(view, c, d)
    end)
  end

  ## Blocks

  @doc "Whether our life leaves room to take a hit rather than risk a creature (`:life`)."
  def life_to_spare?(view, config) do
    on?(config, :life) and
      begin_spare(view, Map.get(config, :safe_life, 10))
  end

  defp begin_spare(view, safe) do
    incoming =
      view.attackers
      |> Enum.map(&find(view, &1))
      |> Enum.reject(&is_nil/1)
      |> Enum.map(&max(Characteristics.power(view, &1), 0))
      |> Enum.sum()

    view.players[view.player].life - incoming >= safe
  end

  @doc "Whether an attack into our untapped creatures looks like a bluff (a card and mana open)."
  def suspicious?(view, config) do
    them = opponent(view)

    open =
      Enum.count(
        view.battlefield,
        &(&1.controller == them and Card.land?(&1.card) and not &1.tapped)
      )

    on?(config, :life) and view.players[them].hand > 0 and open > 0
  end

  ## Danger

  @doc "Whether what would get through our blockers next turn leaves us within `danger` of dead."
  def in_danger?(view, config) do
    me = view.player
    life = view.players[me].life
    mine = length(creatures(view, me))

    unblocked =
      view
      |> creatures(opponent(view))
      |> Enum.map(&max(Characteristics.power(view, &1), 0))
      |> Enum.sort(:desc)
      |> Enum.drop(mine)
      |> Enum.sum()

    unblocked >= life - Map.get(config, :danger, 4)
  end

  ## Board wipes

  defp wipe(view, options, config) do
    with true <- on?(config, :wipe) and first_main?(view),
         {option, kind} <- find_wipe(view, options),
         true <- wipe_now?(view, kind, config) do
      option
    else
      _ -> nil
    end
  end

  # A spell that wipes as printed, or cast for a cost that changes its text (overload).
  defp find_wipe(view, options) do
    case find_cast(view, options, &wipe_kind/1) do
      {id, _card, kind} ->
        {{:cast, id}, kind}

      nil ->
        Enum.find_value(options, fn
          {:cast_with, id, how} = option ->
            with %{card: %{text_changed: %{^how => _}} = card} <-
                   Enum.find(view.hand, &(&1.id == id)),
                 kind when kind != nil <- card |> Card.cast_as(how) |> wipe_kind(),
                 do: {option, kind},
                 else: (_ -> nil)

          _ ->
            nil
        end)
    end
  end

  # `{:each, kind, [destroy: :each]}` (or exile): the requirement of the creatures it takes.
  defp wipe_kind(card) do
    Enum.find_value(card.spell.effects, fn
      {:each, kind, inner} when kind == :creature or elem(kind, 0) == :creature ->
        if Enum.any?(inner, &(elem(&1, 0) in [:destroy, :exile])), do: kind

      _ ->
        nil
    end)
  end

  defp wipe_now?(view, kind, config) do
    me = view.player
    taken = for c <- creatures_all(view), takes?(view, c, kind), do: c
    {theirs, mine} = Enum.split_with(taken, &(&1.controller != me))
    worth = fn list -> list |> Enum.map(&Fight.value(view, &1)) |> Enum.sum() end
    their_worth = worth.(theirs)
    my_worth = worth.(mine)
    spare = if Enum.any?(view.hand, &Card.creature?(&1.card)), do: 1.0, else: 0.0
    margin = Map.get(config, :wipe_margin, 4.0) - spare

    length(theirs) >= 2 and their_worth - my_worth >= margin and
      (in_danger?(view, config) or their_worth >= 1.4 * my_worth) and
      not can_win_now?(view)
  end

  defp takes?(view, c, kind) do
    Target.matches?(view, c, kind, view.player, nil) and
      not Characteristics.has?(view, c, :indestructible)
  end

  defp can_win_now?(view) do
    attackers = attackers(view)
    blockers = untapped(view, opponent(view))
    life = view.players[opponent(view)].life
    damage(attackers, blockers, false, view) >= life
  end

  ## Control until end of turn

  defp threaten(view, options, config) do
    with true <- on?(config, :threaten) and first_main?(view),
         {id, _card, _} <- find_cast(view, options, &steal?/1),
         {_target, gain} when gain > 0 <- steal_target(view),
         true <- steal_worth?(view, gain, config) do
      {:cast, id}
    else
      _ -> nil
    end
  end

  # Gains control, untaps and gives haste: for attacking with it.
  defp steal?(card) do
    effects = card.spell.effects

    Enum.any?(effects, &match?({:gain_control, 0}, &1)) and
      Enum.any?(effects, &match?({:grant, [:haste], 0}, &1))
  end

  # The creature of theirs whose theft adds the most damage this turn, and how much.
  defp steal_target(view) do
    them = opponent(view)
    mine = attackers(view)
    theirs = creatures(view, them)
    base = damage(mine, untapped(view, them), false, view)

    for c <- theirs, stealable?(view, c), reduce: nil do
      best ->
        with_it = damage([c | mine], untapped(view, them) -- [c], false, view)
        gain = with_it - base
        if best == nil or gain > elem(best, 1), do: {c, gain}, else: best
    end
  end

  defp stealable?(view, c), do: not Characteristics.has?(view, c, :hexproof)

  defp steal_worth?(view, gain, config) do
    life = view.players[opponent(view)].life
    them = opponent(view)
    base = damage(attackers(view), untapped(view, them), false, view)
    base + gain >= life or gain >= max(3, Map.get(config, :swing, 0.4) * life)
  end

  @doc """
  The target for a spell or ability on the stack by these rules, or nil: a steal's best
  creature, an evasion grant's best attacker.
  """
  def target_choice(view, spell, options, config) do
    effects = Object.effects(spell)
    targets = for {:target, {:permanent, id}} <- options, do: id

    cond do
      on?(config, :hold) and view.step == :declare_blockers and view.blocks != [] and
        spell.card != nil and spell.card.spell != nil and shrink_of(spell.card) != nil and
          match?({_, gain} when gain > 0, fight_target(view, spell.card)) ->
        {id, _} = fight_target(view, spell.card)
        if id in targets, do: {:target, {:permanent, id}}

      not on?(config, :targets) and not on?(config, :threaten) and not on?(config, :unblockable) ->
        nil

      Enum.any?(effects, &match?({:gain_control, _}, &1)) ->
        steal_choice(view, targets)

      Enum.any?(effects, &match?({:grant, [:unblockable], _}, &1)) ->
        evasion_choice(view, targets)

      true ->
        nil
    end
  end

  defp steal_choice(view, targets) do
    mine = view.player

    theirs =
      for id <- targets, o = find(view, id), o != nil, o.controller != mine, do: o

    case steal_target(view) do
      {c, _} -> if c.id in targets, do: {:target, {:permanent, c.id}}
      nil -> nil
    end || best_of(view, theirs)
  end

  defp best_of(_view, []), do: nil

  defp best_of(view, list),
    do: {:target, {:permanent, Enum.max_by(list, &Fight.value(view, &1)).id}}

  defp evasion_choice(view, targets) do
    mine = for id <- targets, o = find(view, id), o.controller == view.player, do: o
    attacking = Enum.filter(mine, &(&1.id in view.attackers))
    pool = if attacking != [], do: attacking, else: mine

    case pool do
      [] -> nil
      _ -> {:target, {:permanent, Enum.max_by(pool, &Characteristics.power(view, &1)).id}}
    end
  end

  @doc """
  The targets worth choosing among for `spell`: what helps only ours (when we have any), what
  takes control only theirs.
  """
  def target_options(view, spell, options, config) do
    with true <- on?(config, :targets) and spell != nil,
         effects = Object.effects(spell),
         kind when kind != nil <- target_kind(effects) do
      mine? = fn
        {:target, {:permanent, id}} ->
          (find(view, id) || %{controller: nil}).controller == view.player

        _ ->
          nil
      end

      keep =
        Enum.filter(options, fn o ->
          case {mine?.(o), kind} do
            {nil, _} -> true
            {true, :helps} -> true
            {false, kind} when kind in [:steals, :hinders] -> true
            _ -> false
          end
        end)

      if Enum.any?(keep, &(mine?.(&1) != nil)), do: keep, else: options
    else
      _ -> options
    end
  end

  defp target_kind(effects) do
    cond do
      Enum.any?(effects, &steals?/1) -> :steals
      Enum.any?(effects, &Spells.hinders?/1) -> :hinders
      effects == [] -> nil
      Enum.all?(effects, &helping?/1) -> :helps
      true -> nil
    end
  end

  defp steals?({:gain_control, _}), do: true
  defp steals?({:take_control, :you, _}), do: true
  defp steals?(_), do: false

  defp helping?({:pump, p, t, i}) when is_integer(i) and is_integer(p) and is_integer(t),
    do: p >= 0 and t >= 0

  defp helping?({:grant, _, i}) when is_integer(i), do: true
  defp helping?({:untap, i}) when is_integer(i), do: true
  defp helping?({:put_counters, :p1p1, _, i}) when is_integer(i), do: true
  defp helping?(_), do: false

  ## A boost for every creature

  defp alpha(view, options, config) do
    with true <- on?(config, :alpha) and first_main?(view),
         {id, _card, {boost, kw}} <- find_cast(view, options, &team_boost/1),
         true <- alpha_worth?(view, boost, kw, config) do
      {:cast, id}
    else
      _ -> nil
    end
  end

  # A sorcery that boosts every creature of ours: `{{power, toughness}, keywords}`.
  defp team_boost(card) do
    if Card.sorcery?(card) and card.spell.targets == [] do
      inner =
        Enum.flat_map(card.spell.effects, fn
          {:each, {:creature, [{:controller, :you} | _]}, inner} -> inner
          _ -> []
        end)

      {p, t, kw} =
        Enum.reduce(inner, {0, 0, []}, fn
          {:pump, p, t, _}, {pp, tt, k} when is_integer(p) and is_integer(t) ->
            {pp + p, tt + t, k}

          {:grant, keywords, _}, {p, t, k} ->
            {p, t, k ++ keywords}

          _, acc ->
            acc
        end)

      if p > 0 or kw != [], do: {{p, t}, kw}
    end
  end

  defp alpha_worth?(view, {p, t}, kw, config) do
    them = opponent(view)
    life = view.players[them].life
    blockers = untapped(view, them)
    plain = damage(attackers(view), blockers, false, view)

    boosted =
      Enum.reduce(creatures(view, view.player), view, fn c, v ->
        with_effect(v, c.id, p, t, kw)
      end)

    boosted_attackers = for c <- attackers(view), do: find(boosted, c.id)
    after_ = damage(boosted_attackers, blockers, :trample in kw, boosted)

    after_ >= life or
      (length(boosted_attackers) >= 2 and
         after_ - plain >= max(4, Map.get(config, :swing, 0.4) * life))
  end

  ## Land from a spell

  defp ramp(view, options, config) do
    with true <- on?(config, :ramp) and first_or_second_main?(view),
         {id, _card, _} <- find_cast(view, options, &land_mode/1),
         true <- ramp_wanted?(view, config) do
      {:cast, id}
    else
      _ -> nil
    end
  end

  defp land_mode(card) do
    modes = Map.get(card.spell, :modes) || []

    Enum.find_index(modes, fn m ->
      Enum.any?(m.effects, &match?({:search_land, _, :hand}, &1))
    end)
  end

  defp ramp_wanted?(view, config) do
    lands = Enum.count(view.battlefield, &(&1.controller == view.player and Card.land?(&1.card)))
    in_hand = Enum.count(view.hand, &Card.land?(&1.card))
    in_hand == 0 and lands < Map.get(config, :ramp_lands, 5)
  end

  @doc """
  The modes to choose for a modal spell by these rules (`{:modes, [i]}`), or nil. A fight when
  it kills what's worth killing and ours survives, else the land; the tokens unless the boost
  wins a fight now.
  """
  def modes(view, spell, options, config) do
    card = spell.card
    modes = if card.spell, do: Map.get(card.spell, :modes) || [], else: []
    land = land_mode(card)
    fight = Enum.find_index(modes, fn m -> Enum.any?(m.effects, &match?({:fight, _, _}, &1)) end)

    tokens =
      Enum.find_index(modes, fn m -> Enum.any?(m.effects, &match?({:create_tokens, _, _}, &1)) end)

    boost = Enum.find_index(modes, fn m -> Enum.any?(m.effects, &match?({:each, _, _}, &1)) end)

    pick =
      cond do
        on?(config, :ramp) and land != nil and fight != nil ->
          if clean_fight?(view), do: fight, else: land

        on?(config, :ramp) and land != nil ->
          land

        on?(config, :modes) and tokens != nil and boost != nil ->
          bare = %{view | stack: Enum.reject(view.stack, &(&1.id == spell.id))}
          if Spells.trick_worth(bare, card) >= 1.5, do: boost, else: tokens

        true ->
          nil
      end

    if pick != nil and {:modes, [pick]} in options, do: {:modes, [pick]}
  end

  # One of ours kills one of theirs worth killing and lives.
  defp clean_fight?(view) do
    for m <- creatures(view, view.player), e <- creatures(view, opponent(view)), reduce: false do
      acc ->
        acc or
          (Characteristics.power(view, m) >= Characteristics.toughness(view, e) - e.damage and
             Characteristics.power(view, e) < Characteristics.toughness(view, m) - m.damage and
             Fight.value(view, e) >= 2.0)
    end
  end

  ## Modal tokens/boost spells

  defp tokens(view, options, config) do
    with true <- on?(config, :modes),
         true <- their_end_step?(view) or ambush?(view),
         {id, card, _} <- find_cast(view, options, &token_or_boost/1),
         true <- Spells.trick_worth(view, card) < 1.5 do
      {:cast, id}
    else
      _ -> nil
    end
  end

  defp token_or_boost(card) do
    modes = Map.get(card.spell, :modes) || []

    if Card.role(card) == :pump and Card.instant?(card) and card.spell.targets == [] and
         Enum.any?(modes, fn m -> Enum.any?(m.effects, &match?({:create_tokens, _, _}, &1)) end),
       do: true
  end

  ## Making a creature unblockable

  defp unblockable(view, options, config) do
    with true <- on?(config, :unblockable) and view.active == view.player,
         true <- view.step == :declare_attackers and view.stack == [],
         {:activate, id, i} = option <- Enum.find(options, &evasion_ability?(view, &1)),
         _ = {id, i},
         true <- worth_evading?(view),
         true <- spare_mana?(view, options) do
      option
    else
      _ -> nil
    end
  end

  defp evasion_ability?(view, {:activate, id, i}) do
    source = Enum.find(view.battlefield, &(&1.id == id))
    ability = source && Enum.at(Characteristics.abilities(view, source), i)

    match?(%{kind: :activated, effects: [{:grant, [:unblockable], 0}]}, ability)
  end

  defp evasion_ability?(_view, _option), do: false

  # An attacker of ours that a blocker of theirs could stop and that hits hard enough to matter.
  defp worth_evading?(view) do
    blockers = untapped(view, opponent(view))

    view.attackers
    |> Enum.map(&find(view, &1))
    |> Enum.any?(fn a ->
      a != nil and a.controller == view.player and Characteristics.power(view, a) >= 2 and
        not Characteristics.has?(view, a, :unblockable) and
        Enum.any?(blockers, &Combat.can_block?(view, &1, a))
    end)
  end

  # Nothing in hand needs the mana more: no creature to cast, or four more lands than it costs.
  defp spare_mana?(view, options) do
    casts =
      for {:cast, id} <- options,
          card = (Enum.find(view.hand, &(&1.id == id)) || %{card: nil}).card,
          card != nil and Card.creature?(card),
          do: Card.mana_value(card)

    lands =
      Enum.count(
        view.battlefield,
        &(&1.controller == view.player and Card.land?(&1.card) and not &1.tapped)
      )

    casts == [] or lands >= 4 + Enum.min(casts)
  end

  ## Mana sinks

  @sinks [:draw, :create_tokens, :put_counters, :scry, :surveil]

  defp sink(view, options, config) do
    mine_main2? = view.active == view.player and view.step == :main2 and view.stack == []

    with true <- on?(config, :sink) and (mine_main2? or their_end_step?(view)),
         false <- Enum.any?(options, &match?({:cast, _}, &1)) do
      Enum.find(options, &sink_ability?(view, &1, mine_main2?))
    else
      _ -> nil
    end
  end

  defp sink_ability?(view, {:activate, id, i}, mine?) do
    source = Enum.find(view.battlefield, &(&1.id == id))
    ability = source && Enum.at(Characteristics.abilities(view, source), i)

    match?(%{kind: :activated, effects: [_ | _]}, ability) and not Map.has_key?(ability, :loyalty) and
      Map.get(ability, :targets, []) == [] and (mine? or not Map.get(ability, :sorcery, false)) and
      not Enum.any?(ability.cost, &sacrifices?/1) and
      Enum.all?(ability.effects, &sink_effect?(view, &1))
  end

  defp sink_ability?(_view, _option, _mine?), do: false

  defp sacrifices?(:sacrifice), do: true

  defp sacrifices?(cost),
    do: is_tuple(cost) and elem(cost, 0) in [:sacrifice, :pay_life, :discard]

  defp sink_effect?(view, {:discard, _, :each_opponent}),
    do: view.players[opponent(view)].hand > 0

  defp sink_effect?(_view, {:draw, _, :you}), do: true
  defp sink_effect?(_view, effect), do: elem(effect, 0) in @sinks

  ## Optional sacrifices

  @doc "Whether to take an optional sacrifice of a creature (`context` of a `:may` decision)."
  def sacrifice?(view, context, config) do
    payoff = context.effects -- context.action
    spell = Enum.find(view.stack, &(&1.id == context.source))
    source = spell && spell.ability && Map.get(spell.ability, :source)

    on?(config, :sacrifice) and
      Enum.any?(payoff, fn e ->
        match?({:draw, _, :you}, e) or match?({:grant, [:unblockable], _}, e)
      end) and
      Enum.any?(creatures(view, view.player), fn c ->
        c.id != source and Fight.value(view, c) <= Map.get(config, :fodder, 2.0)
      end)
  end

  ## Planeswalkers

  @doc """
  With a planeswalker out, creatures of the attack `plan` (objects) that stay home so there
  are as many blockers as they have attackers, the least valuable attackers staying first.
  """
  def guard_walker(plan, view, config) do
    me = view.player
    walkers = Combat.planeswalkers(view, me)

    if on?(config, :walker) and walkers != [] and plan != [] do
      theirs = Enum.count(creatures(view, opponent(view)), &(Characteristics.power(view, &1) > 0))
      home = Enum.count(creatures(view, me), &(not &1.tapped and &1 not in plan))
      need = max(min(theirs, length(plan)) - home, 0)
      keep_back = plan |> Enum.sort_by(&Fight.value(view, &1)) |> Enum.take(need)
      plan -- keep_back
    else
      plan
    end
  end

  ## Filtering the lookahead

  @doc """
  Whether the lookahead (`Consider.plays/3`) may imagine `option`: not a boost, steal or
  "until end of turn" ability the rules above time themselves.
  """
  def imaginable?(view, option, config) do
    if on?(config, :timing), do: not temporary?(view, option), else: true
  end

  defp temporary?(view, {:cast, id}) do
    case Enum.find(view.hand, &(&1.id == id)) do
      nil ->
        false

      %{card: card} ->
        card.spell != nil and card.enchant == nil and Card.role(card) == :pump and
          not Enum.any?(card.spell.effects, &match?({:put_counters, _, _, _}, &1)) and
          not (Card.instant?(card) and Spells.trick_worth(view, card) >= 1.5)
    end
  end

  defp temporary?(view, {:activate, id, i}) do
    source = Enum.find(view.battlefield, &(&1.id == id))
    ability = source && Enum.at(Characteristics.abilities(view, source), i)

    match?(%{kind: :activated, effects: [_ | _]}, ability) and
      Enum.all?(ability.effects, &(elem(&1, 0) in [:pump, :grant])) and
      :sacrifice not in ability.cost
  end

  defp temporary?(_view, _option), do: false

  ## Helpers

  # Damage this turn from `attackers` against `blockers`: with trample what's over the
  # toughness of each blocker (the biggest blocker on the biggest attacker); otherwise the
  # biggest attackers are blocked and the rest connect. Attackers evasive against every
  # blocker connect.
  defp damage(attackers, blockers, trample_all?, view) do
    {evasive, blockable} =
      Enum.split_with(attackers, fn a ->
        not Enum.any?(blockers, &Combat.can_block?(view, &1, a))
      end)

    power = fn a -> max(Characteristics.power(view, a), 0) end
    sure = evasive |> Enum.map(power) |> Enum.sum()
    powers = blockable |> Enum.sort_by(power, :desc)

    toughness =
      blockers
      |> Enum.map(&max(Characteristics.toughness(view, &1) - &1.damage, 0))
      |> Enum.sort(:desc)

    through =
      powers
      |> Enum.with_index()
      |> Enum.map(fn {a, i} ->
        case Enum.at(toughness, i) do
          nil ->
            power.(a)

          t ->
            if trample_all? or Characteristics.has?(view, a, :trample),
              do: max(power.(a) - t, 0),
              else: 0
        end
      end)
      |> Enum.sum()

    sure + through
  end

  defp with_effect(view, id, power, toughness, keywords) do
    effect = %{object: id, power: power, toughness: toughness, keywords: keywords, timestamp: 0}
    %{view | effects: view.effects ++ [effect]}
  end

  defp find_cast(view, options, kind) do
    Enum.find_value(options, fn
      {:cast, id} ->
        card = (Enum.find(view.hand, &(&1.id == id)) || %{card: nil}).card

        if card != nil and card.spell != nil and card.enchant == nil do
          with result when result not in [nil, false] <- kind.(card), do: {id, card, result}
        end

      _ ->
        nil
    end)
  end

  defp first_main?(view),
    do: view.active == view.player and view.step == :main1 and view.stack == []

  defp first_or_second_main?(view),
    do: view.active == view.player and view.step in [:main1, :main2] and view.stack == []

  defp their_end_step?(view),
    do: view.active != view.player and view.step == :end and view.stack == []

  defp ambush?(view),
    do: view.active != view.player and view.step == :declare_attackers and view.attackers != []

  defp attackers(view) do
    for c <- creatures(view, view.player),
        not c.tapped,
        not Characteristics.has?(view, c, :defender),
        not c.summoning_sick or Characteristics.has?(view, c, :haste),
        do: c
  end

  defp untapped(view, p), do: Enum.reject(creatures(view, p), & &1.tapped)

  defp creatures(view, p),
    do: for(o <- view.battlefield, o.controller == p, Characteristics.creature?(view, o), do: o)

  defp creatures_all(view),
    do: for(o <- view.battlefield, Characteristics.creature?(view, o), do: o)

  defp find(view, id), do: Enum.find(view.battlefield, &(&1.id == id))
  defp opponent(view), do: Enum.find(view.order, &(&1 != view.player))
end
