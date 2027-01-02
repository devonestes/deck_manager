defmodule Doppelgang.Agents.Rules do
  @moduledoc """
  A hand-written agent, and where the learned one begins (`learn: true`, `Doppelgang.Agents.Learn`): for that one what
  is below is only the first proposal among all legal options, and the networks decide. Cards are judged by what they do (`Doppelgang.Card.role/1`:
  a creature, a damage spell, a counter spell, a discard spell, a land of
  some colour), not by name, so the rules carry over to similar cards.

    * Play or draw: draws (option `play_or_draw:`). In the Bolt and
      Counterspell mirror, drawing won 54% against an otherwise identical
      agent that played.
    * Mulligan: keeps 2–5 lands in seven; keeps anything after two mulligans. With
      `hand_model:` (`Doppelgang.HandModel`) it keeps a hand unless that network rates a
      mulligan better by `hand_margin:` (default 0.01), and puts back the cards that leave the
      best hand. `explore_hand:` (default 0.0) is the chance that such a decision is made at
      random instead, to learn from; `explore_keep:` (default 0.0) that a hand is kept whatever the
      network says, which alone shows what the hands it would send back were worth.
    * Bottom and discard: gets rid of whatever it has most of. Lands go first
      when it has more than 3 in 7 in hand, or 6 or more counting the
      battlefield.
    * Lands: plays one whenever it can, picking the colour its hand needs
      most (enough for two of each spell in it).
    * Delve: exiles as many cards from its graveyard as it can, noncreature
      cards first.
    * Mana: never taps a land except to pay for a spell. For a coloured
      symbol it taps a source that makes only that colour if it has one
      (a basic before a dual land); for generic mana, the source whose
      loss leaves the most of its hand castable with what stays untapped, this
      turn and then on the opponent's.
    * Fetch lands: cracks one as soon as it can, unless that would cost its
      last life or its library has nothing left to find. Fetches a dual
      land before a basic, and otherwise the colour its hand is short of.
    * Its own turn: discard spells first, in the first main phase; then
      creatures, the most expensive first: in the first main phase if they
      have haste or none of its creatures can attack, otherwise after
      combat. Creatures with flash wait for the opponent's end step.
    * Discard spells: cast when the chance the opponent holds a noncreature,
      nonland card is at least 25%. Takes their burn if it has creatures to
      protect, otherwise their counter spells first.
    * Burn: at the opponent's face if the burn it can cast now is lethal;
      otherwise at the best of their creatures (or planeswalkers) it would kill (an attacking
      one first), with the cheapest burn that does it. A creature is burned
      when it attacks, in the opponent's end step, or whenever they can't
      counter it. Burn goes at the face only when that's worth a card: it's
      lethal, their life is within reach of its burn plus its creatures'
      power, or fewer than one in seven of their unseen cards is a creature.
      Then it's cast when the opponent can't counter it (they can't make
      UU, or card counting says they hold no counter spell); otherwise when
      the chance they hold one is at most `end_step_risk:` in their end
      step (default 1.0, always) or `bolt_risk:` at other times (default
      0.0, never). Never on top of its own spell.
    * Counter spells: counters the opponent's spell on top of the stack if
      it targets one of its spells, or if it's burn aimed at it that would
      leave it at `counter_at:` life or less (default 6). With two or more
      counter spells it also counters any burn aimed at it or its creatures,
      any creature spell and any discard spell. With one, it counters a
      creature spell if the opponent already has at least as many creatures,
      and a discard spell if that would take something else.
    * Combat is judged with `Doppelgang.Agents.Fight`: how an attacker and
      its blockers come out of combat damage, keywords included, and what
      each creature is worth.
    * Attacking planeswalkers (506.3): unless the attack could be lethal,
      just enough attackers to take all of a planeswalker's loyalty go at
      it, the cheapest first; one it can't finish off isn't attacked. With the lookahead
      that is only the prior: every way to aim is among the attacks weighed (`Consider.plan/5`).
    * Loyalty abilities: see `Doppelgang.Agents.Spells`.
    * The legend rule (704.5j): keeps the one with most counters, then an
      untapped one, then the one worth most.
    * Attacking: predicts the opponent's best block for each attacker (one
      or two blockers, judged from their side) and attacks with those they
      can't block profitably, or that would trade when it's ahead in the
      race (fewer turns to kill them than they need). Creatures with a {T}
      ability other than mana stay home to use it; against something that
      destroys tapped creatures (Royal Assassin), only creatures with
      vigilance attack, unless it's ahead in the race. Then keeps back enough
      untapped creatures that the opponent's swing back next turn isn't
      lethal, counting which can legally block which (flying, reach). If
      the attack is lethal however they block, attacks with everything.
    * Blocking: for each attacker, biggest first, the block (one creature,
      or two) that gains most: the attacker's value if it dies, less the
      blockers lost, plus damage stopped, which counts for more the lower
      its life (`block_at:`, default 12, scales this). Then if what's still
      coming is lethal, chump blocks with its cheapest creatures.
    * Dividing combat damage: kills the most value among the blockers, then
      tramples over as much as it can.
    * Card counting (`Doppelgang.Knowledge`) uses the opponent's decklist,
      which `Doppelgang.Game` passes in unless decklists are closed.
    * Removal, combat tricks, tokens, life gain, card draw and tapping,
      and activated abilities: see `Doppelgang.Agents.Spells`.
      `spells: false` never casts or activates them.
      `counting: false` turns it off: it then assumes the opponent always
      holds a counter spell.
    * With `play_model: "fdn"` (`Doppelgang.PlayModel`) it plays its deck's archetype's
      way: that archetype's value network and parameters (`block_at:`, `consider_margin:`,
      `race_margin:` and others below), under any options given.
    * Play-style parameters, all neutral by default: `race_margin:` (it counts as ahead in the
      race this many turns sooner), `trade_slack:` (it attacks into a trade when its creature
      is worth at most this much more than what it kills), `home_margin:` (how much more
      damage than its life it risks taking back after attacking), `block_slack:` (it blocks
      when the block costs it up to this much), `chump_reserve:` (it chump blocks while the
      attack would leave it this much life or less).
    * Anything else it could do, with `consider: true`: it imagines each
      play and judges where it leaves the position, against passing
      (`Doppelgang.Agents.Consider`).
    * With nothing else to do: spells whose worth neither of these can see
      (`Doppelgang.Agents.Leftovers`; `leftovers: false` passes instead).
    * And whatever none of these rules know: judged by what it leaves at the end of the turn
      (`Doppelgang.Agents.Outcome`; `outcome: false` passes instead).
  """

  @behaviour Doppelgang.Agent

  alias Doppelgang.{
    Card,
    Characteristics,
    Combat,
    Companion,
    Decision,
    HandModel,
    Knowledge,
    Object,
    State,
    Target
  }

  alias Doppelgang.Agents.{
    Consider,
    Fight,
    Imitate,
    Learn,
    Leftovers,
    Outcome,
    Plan,
    Ready,
    Spells,
    Tactics,
    Tally
  }

  # When plays are looked for most (`consider_steps:`).
  @moments [:stack, :main1, :declare_attackers, :declare_blockers, :main2, :end]

  @impl true
  def init(_player, opts) do
    opts = opts |> Companion.agent_options() |> Doppelgang.PlayModel.apply_to()

    %{
      play_or_draw: Keyword.get(opts, :play_or_draw, :play),
      counter_at: Keyword.get(opts, :counter_at, 6),
      block_at: Keyword.get(opts, :block_at, 12),
      race_margin: Keyword.get(opts, :race_margin, 0),
      trade_slack: Keyword.get(opts, :trade_slack, -100.0),
      home_margin: Keyword.get(opts, :home_margin, 0),
      block_slack: Keyword.get(opts, :block_slack, 0.0),
      chump_reserve: Keyword.get(opts, :chump_reserve, 0),
      deck: Keyword.get(opts, :deck),
      opponent_deck: Keyword.get(opts, :opponent_deck),
      counting: Keyword.get(opts, :counting, true),
      bolt_risk: Keyword.get(opts, :bolt_risk, 0.0),
      end_step_risk: Keyword.get(opts, :end_step_risk, 1.0),
      spells: Keyword.get(opts, :spells, true),
      leftovers: Keyword.get(opts, :leftovers, true),
      outcome: Keyword.get(opts, :outcome, true),
      consider: Keyword.get(opts, :consider, true),
      consider_worlds: Keyword.get(opts, :consider_worlds, 1),
      consider_max_permanents: Keyword.get(opts, :consider_max_permanents, 60),
      consider_margin: Keyword.get(opts, :consider_margin, 0.04),
      attack_margin: Keyword.get(opts, :attack_margin, Keyword.get(opts, :consider_margin, 0.04)),
      consider_steps: Keyword.get(opts, :consider_steps, @moments),
      consider_model: Keyword.get(opts, :consider_model),
      tactics: Doppelgang.Agents.Tactics.with_fixes(tactics(opts)),
      wipe_margin: Keyword.get(opts, :wipe_margin, 4.0),
      swing: Keyword.get(opts, :swing, 0.4),
      fodder: Keyword.get(opts, :fodder, 2.0),
      danger: Keyword.get(opts, :danger, 4),
      ramp_lands: Keyword.get(opts, :ramp_lands, 5),
      plan: Keyword.get(opts, :plan, true),
      plan_casts: Keyword.get(opts, :plan_casts, false),
      plan_use: Keyword.get(opts, :plan_use, 0.6),
      plan_decay: Keyword.get(opts, :plan_decay, 0.7),
      plan_hold: Keyword.get(opts, :plan_hold, true),
      plan_mulligan: Keyword.get(opts, :plan_mulligan, false),
      hand_model: Keyword.get(opts, :hand_model),
      hand_margin: Keyword.get(opts, :hand_margin, 0.01),
      explore_hand: Keyword.get(opts, :explore_hand, 0.0),
      explore_keep: Keyword.get(opts, :explore_keep, 0.0),
      plan_keep_use: Keyword.get(opts, :plan_keep_use, 0.15),
      plan_keep_cast: Keyword.get(opts, :plan_keep_cast, 1),
      perturb: Keyword.get(opts, :perturb, 0.0),
      perturb_seed: Keyword.get(opts, :perturb_seed, 0),
      perturb_mode: Keyword.get(opts, :perturb_mode, :one),
      learn: Keyword.get(opts, :learn, false),
      looks: Keyword.get(opts, :looks, 6),
      looks_aside: Keyword.get(opts, :looks_aside, 1),
      follows: Keyword.get(opts, :follows, 3),
      vary: Keyword.get(opts, :vary, 0.0),
      choices_looked: Keyword.get(opts, :choices_looked, 6),
      choice_horizon: Keyword.get(opts, :choice_horizon),
      hand_value: Keyword.get(opts, :hand_value, false),
      engine_worth: Keyword.get(opts, :engine_worth, false),
      spell_density: spell_density(Keyword.get(opts, :deck)),
      plan_blocks:
        Keyword.get(opts, :replay_blocks, false) or
          Learn.on?(%{learn: Keyword.get(opts, :learn, false)}, :block),
      learn_margin: Keyword.get(opts, :learn_margin, 0.02),
      play_horizon: Keyword.get(opts, :play_horizon, :step),
      pass_line: Keyword.get(opts, :pass_line, :normal),
      off_turn_horizon: Keyword.get(opts, :off_turn_horizon, :my_turn),
      ended: Keyword.get(opts, :ended, :result),
      ready_plans: Keyword.get(opts, :ready_plans, true),
      forced_attack: Keyword.get(opts, :forced_attack),
      then_play: Keyword.get(opts, :then_play),
      compare: Keyword.get(opts, :compare, :odds),
      swing_cost: Keyword.get(opts, :swing_cost, 0.1),
      pay_keeps: Keyword.get(opts, :pay_keeps, :castable),
      refine_worlds: Keyword.get(opts, :refine_worlds, 2),
      refine_band: Keyword.get(opts, :refine_band, 0.05),
      draw_deals: Keyword.get(opts, :draw_deals, 4),
      idle_cost: Keyword.get(opts, :idle_cost, 0.05),
      early_cost: Keyword.get(opts, :early_cost, 0.04),
      wait_for_window: Keyword.get(opts, :wait_for_window, true),
      free_plays: Keyword.get(opts, :free_plays, true),
      spend_cost: Keyword.get(opts, :spend_cost, 0.08),
      block_horizon: Keyword.get(opts, :block_horizon, :next_combat),
      block_worlds: Keyword.get(opts, :block_worlds, 3),
      trade_up: Keyword.get(opts, :trade_up, 0.0),
      teach_rate: Keyword.get(opts, :teach_rate, 0.0),
      teach_worlds: Keyword.get(opts, :teach_worlds, 6),
      teach_as: Keyword.get(opts, :teach_as),
      student_weight: Keyword.get(opts, :student_weight, 0.0),
      imitate: Imitate.init(opts),
      consider_attacks: Keyword.get(opts, :consider_attacks, true),
      attack_horizon: Keyword.get(opts, :attack_horizon, :their_combat),
      attack_worlds: Keyword.get(opts, :attack_worlds, 3),
      replay_attacks: Keyword.get(opts, :replay_attacks, false),
      replay_blocks: Keyword.get(opts, :replay_blocks, false),
      replay_plays: Keyword.get(opts, :replay_plays, false),
      replays: Keyword.get(opts, :replays, 10),
      replay_margin: Keyword.get(opts, :replay_margin, 0.05),
      # The attack chosen at the first declaration of a combat: {turn, ids}.
      attack: nil,
      # The blocks chosen at the first block declaration of a combat: {turn, [{blocker, attacker}]}.
      block: nil
    }
  end

  # `tactics:` as given (default `Tactics.default/0`), plus `extra_tactics:`, which only adds:
  # the loop's variants switch tactics on through it and so never lose a default.
  defp tactics(opts) do
    Doppelgang.Agents.Tactics.effective(opts)
  end

  @impl true
  # 723.1: for a player it controls (`Doppelgang.Agents.Controlling`).
  def choose(view, %Decision{by: by} = decision, config) when by != nil,
    do: {Doppelgang.Agents.Controlling.choose(view, decision), config}

  def choose(view, %Decision{} = decision, config) do
    view = view |> engine(config) |> grown(config) |> shown(decision)
    {proposed, config} = choose_with(view, decision, config)
    choice = Learn.other(view, decision, proposed, config)
    if Tally.on?() and config.consider, do: tally(view, decision, choice, proposed)
    {choice, config}
  end

  # (Counted by `Doppelgang.Agents.Tally` when somebody asked for it: priority by the moment, and of plays only those that
  # are more than mana.)
  defp tally(view, %Decision{kind: :priority} = decision, choice, _proposed) do
    kind =
      cond do
        not Consider.window?(view, @moments) -> :aside
        view.step in [:main1, :main2] and view.stack == [] -> :main
        true -> :window
      end

    plays = fn -> length(Consider.plays(view, decision.options)) + 1 end
    Tally.count(kind, plays, choice, nil)
  end

  defp tally(_view, %Decision{kind: kind, options: options, context: context}, choice, proposed) do
    if (kind == :attack and context.declared != []) or (kind == :block and context.blocks != []),
      do: Tally.weighed(0, length(options), :planned)

    if kind in [:mulligan, :bottom], do: Tally.weighed(length(options), length(options), :hands)
    Tally.count(kind, fn -> length(options) end, choice, proposed)
  end

  # The cards a choice shows (found in a library, looked at on top of one, a hand revealed): the lookahead deals those
  # very ones (`Doppelgang.Determinize`).
  @doc false
  def shown(view, %Decision{context: context}) when is_map(context) do
    places = [found: :library, cards: :top, card: :top, revealed: :hand]

    Enum.find_value(places, view, fn {key, where} ->
      case for(%{id: _, card: _} = o <- List.wrap(context[key]), do: o) do
        [] -> nil
        cards -> Map.merge(view, %{shown: cards, shown_as: where})
      end
    end)
  end

  def shown(view, _decision), do: view

  # `tactics: [:worth]`: creatures that can grow or lift the rest are worth more
  # (`Fight.value/2`).
  defp grown(view, config),
    do: if(Tactics.on?(config, :worth), do: Map.put(view, :worth, true), else: view)

  # Creatures are worth more for what the rest of its deck lets them do (`engine_worth: true`,
  # see `Fight.value/2`): the view carries the share of instants and sorceries in the deck
  # and the mana it has open.
  defp engine(view, %{engine_worth: true, deck: deck, spell_density: d}) when deck != nil,
    do: Map.put(view, :engine, %{density: d, mana: mana_open(view, view.player)})

  defp engine(view, _config), do: view

  defp spell_density(nil), do: 0.0

  defp spell_density(deck) do
    spells = Enum.count(deck, &(Card.instant?(Card.get(&1)) or Card.sorcery?(Card.get(&1))))
    spells / max(length(deck), 1)
  end

  # An attack given from outside (`forced_attack: {turn, ids}`), those of the ids that can attack: how the lookahead
  # imagines an attack it weighs as a whole, with what is readied for it (`Doppelgang.Agents.Ready.attacks/2`).
  defp choose_with(
         view,
         %Decision{kind: :attack, context: %{declared: []}} = decision,
         %{forced_attack: {turn, ids}} = config
       )
       when turn == view.turn do
    ids = for id <- ids, object(view.battlefield, id), do: id
    config = %{config | attack: {view.turn, view |> aim(ids) |> attacks()}}
    {decide(view, decision, config), config}
  end

  # A play given from outside (`then_play:`): made once, at the first moment plays are looked for in that it can be.
  defp choose_with(
         view,
         %Decision{kind: :priority, options: options} = decision,
         %{then_play: play} = config
       )
       when play != nil do
    if play in options and Consider.window?(view, config.consider_steps),
      do: {play, %{config | then_play: nil}},
      else: {decide(view, decision, config), config}
  end

  # The first declaration of a combat: the whole attack is chosen now and kept for the declarations after. The rules'
  # plan is one of the legal attacks, and the lookahead has the last word (`Consider.plan/5`).
  defp choose_with(view, %Decision{kind: :attack, context: %{declared: []}} = decision, config) do
    {ids, aimed} = rules_attack(view, config)

    best = fn a, b -> best_block(view, a, b) end
    sent = fn plan -> for action <- plan, do: elem(action, 1) end

    cost = fn plan ->
      Tactics.thrown_cost(view, config, sent.(plan), ids, best) +
        swing_cost(view, config, sent.(plan))
    end

    # What those costs measure, for a network that weighs it itself.
    whole = Map.merge(config, %{thrown_cost: 1.0, swing_cost: 1.0})

    signs = fn plan ->
      thrown = Tactics.thrown_cost(view, whole, sent.(plan), [], best)
      [swing_cost(view, whole, sent.(plan)), thrown / 3]
    end

    plan = Consider.plan(view, decision, aimed, config, cost, signs) || aimed
    config = %{config | attack: {view.turn, plan}}
    {decide(view, decision, config), config}
  end

  # Blocks likewise.
  defp choose_with(
         view,
         %Decision{kind: :block, context: %{blocks: []}} = decision,
         %{deck: deck} = config
       )
       when deck != nil and config.plan_blocks do
    blocks = view |> block_plan(config) |> blocks()
    plan = Consider.plan(view, decision, blocks, config) || blocks
    config = %{config | block: {view.turn, plan}}
    {decide(view, decision, config), config}
  end

  defp choose_with(view, %Decision{} = decision, config),
    do: {decide(view, decision, config), config}

  # The attack the rules would make, `{attackers' ids, what the engine is told}`.
  defp rules_attack(view, config) do
    plan = view |> attack_plan(config) |> then(&trim_attack(view, &1, config))

    filtered =
      Tactics.filter_attack(
        view,
        plan,
        config,
        &best_block(view, &1, &2),
        # (One that would open up the swing back does gain something by staying home.)
        &(may_attack?(view, &1) and
            swing_cost(view, config, [&1.id | plan]) <= swing_cost(view, config, plan))
      )

    plan =
      if Enum.sort(filtered) == Enum.sort(plan) do
        plan
      else
        filtered
        |> Enum.map(&object(view.battlefield, &1))
        |> keep_defenders(view, config.home_margin)
        |> Enum.map(& &1.id)
      end

    {plan, view |> aim(plan) |> attacks()}
  end

  # Plans as the options the engine is given.
  defp attacks(aimed) do
    for a <- aimed,
        do: with({id, walker} <- a, do: {:attack, id, walker}, else: (id -> {:attack, id}))
  end

  defp blocks(plan), do: for({b, a} <- plan, do: {:block, b, a})

  # A random option for `explore_hand:` of the decisions about an opening hand, keeping it for `explore_keep:` of
  # them, else nil. The hand decides the roll, so the same hand is treated the same way each time it is asked.
  defp explored(_view, _options, %{explore_hand: share, explore_keep: keep})
       when share <= 0 and keep <= 0,
       do: nil

  defp explored(view, options, config) do
    ids = Enum.map(view.hand, & &1.id)
    mulligans = view.players[view.player].mulligans
    seed = :erlang.phash2({ids, view.player, mulligans})
    rng = :rand.seed_s(:exsss, {config.perturb_seed, seed, 23})
    {roll, rng} = :rand.uniform_s(rng)
    {i, _} = :rand.uniform_s(length(options), rng)

    cond do
      roll < config.explore_hand -> Enum.at(options, i - 1)
      :keep in options and roll >= 1.0 - config.explore_keep -> :keep
      true -> nil
    end
  end

  defp mulligan(view, options, config) do
    lands = Enum.count(view.hand, &Card.land?(&1.card))
    mulligans = view.players[view.player].mulligans

    keep? =
      cond do
        :mulligan not in options ->
          true

        config.hand_model != nil and config.deck != nil ->
          {deck, offer} = opening_hand(view, config)
          not HandModel.mulligan?(config.hand_model, deck, offer, margin: config.hand_margin)

        config.plan_mulligan ->
          Plan.keep?(view, config)

        true ->
          mulligans >= 2 or lands in 2..5
      end

    if keep?, do: :keep, else: :mulligan
  end

  # The id of the next card to put on the bottom after a mulligan.
  defp bottom(%{pending: {:bottom, _, _, _}} = view, %{hand_model: model, deck: list} = config)
       when model != nil and list != nil do
    {deck, offer} = opening_hand(view, config)

    [name | _] =
      HandModel.bottom(model, deck, offer.hand, offer.size, offer.on_play)

    Enum.find(view.hand, &(&1.card.name == name)).id
  end

  defp bottom(view, config), do: excess(view, config).id

  @doc "What an opening hand is judged by: both decks (`Doppelgang.HandModel.deck/2`) and the hand offered, for `Doppelgang.HandModel.mulligan?/4`."
  def opening_hand(view, config) do
    # (Of a hand that is kept, how many are still to go back.)
    back =
      case view.pending do
        {:bottom, _, left, _} -> left
        _ -> view.players[view.player].mulligans
      end

    offer = %{
      hand: names(view.hand),
      size: length(view.hand) - back,
      on_play: hd(view.order) == view.player
    }

    {hand_deck(view, config), offer}
  end

  # Both decks as the hand network reads them: each card worth what it is worth in its own deck.
  defp hand_deck(view, config) do
    them = Enum.find(view.order, &(&1 != view.player))
    worths = Map.get(view, :worths, %{})
    ratings = fn p -> with %{ratings: ratings} <- worths[p], do: ratings end

    HandModel.deck(config.deck,
      ratings: ratings.(view.player),
      against: config.opponent_deck,
      against_ratings: ratings.(them),
      their_mulligans: view.players[them].mulligans,
      they: Doppelgang.HandPractice.they(view),
      environment: Map.get(view, :environment)
    )
  end

  defp names(objects), do: Enum.map(objects, & &1.card.name)

  defp decide(_view, %Decision{kind: :play_or_draw}, config), do: config.play_or_draw

  defp decide(view, %Decision{kind: kind, options: options}, config)
       when kind in [:mulligan, :bottom] do
    case explored(view, options, config) do
      nil when kind == :mulligan -> mulligan(view, options, config)
      nil -> {:bottom, bottom(view, config)}
      option -> option
    end
  end

  # For energy burn, pays what kills the target, or all of it.
  defp decide(
         view,
         %Decision{kind: :pay_energy_amount, options: options, context: context},
         _config
       ) do
    max = options |> Enum.map(fn {:energy, k} -> k end) |> Enum.max()
    spell = Enum.find(view.stack, &(&1.id == context.spell))

    needed =
      case spell && spell.targets do
        [{:permanent, id} | _] ->
          case object(view.battlefield, id) do
            nil -> 0
            c -> max(Characteristics.toughness(view, c) - c.damage, 0)
          end

        _ ->
          max
      end

    {:energy, if(needed <= max, do: needed, else: max)}
  end

  # Scry and surveil: keeps a land while it has fewer than five counting its hand, and a
  # spell it could cast within two more land drops; the rest go to the bottom (or the
  # graveyard). Kept lands go on top when it has fewer than three.
  defp decide(view, %Decision{kind: kind, context: %{cards: cards}}, _config)
       when kind in [:scry, :surveil] do
    lands =
      Enum.count(my_lands(view)) + Enum.count(view.hand, &Card.land?(&1.card))

    {keep, away} =
      Enum.split_with(cards, fn o ->
        if Card.land?(o.card), do: lands < 5, else: Card.mana_value(o.card) <= lands + 2
      end)

    keep = Enum.sort_by(keep, &if(Card.land?(&1.card) == lands < 3, do: 0, else: 1))
    {kind, Enum.map(keep, & &1.id), Enum.map(away, & &1.id)}
  end

  # The order of cards on top of the library: a land first while it has fewer than three, else
  # the costliest spell it could cast by the time it has drawn it, then the cheaper ones.
  defp decide(view, %Decision{kind: :order_top, options: options, context: %{cards: cards}}, _) do
    lands = Enum.count(my_lands(view)) + Enum.count(view.hand, &Card.land?(&1.card))
    cards = Map.new(cards, &{&1.id, &1.card})

    want = fn card ->
      value = Card.mana_value(card)

      cond do
        Card.land?(card) -> if lands < 3, do: 10, else: 0
        value <= lands + 1 -> 1 + value
        true -> -value
      end
    end

    Enum.max_by(options, fn {:top_order, ids} -> Enum.map(ids, &want.(cards[&1])) end)
  end

  # "Discard up to two cards, then draw that many": only lands it has more of than it needs.
  defp decide(view, %Decision{kind: :discard, options: options}, config) do
    rules_discard(view, options, config)
  end

  # Damage divided as it's cast: the biggest it can kill, each given what kills it.
  defp decide(
         view,
         %Decision{kind: :divide, options: options, context: %{target: target}},
         _config
       ),
       do: Spells.divided_amount(view, target, options)

  defp decide(view, %Decision{kind: :target, options: options, context: context}, config) do
    spell = Enum.find(view.stack, &(&1.id == context.spell))
    options = Tactics.target_options(view, spell, options, config)

    (spell && Tactics.target_choice(view, spell, options, config)) ||
      rules_target(view, spell, options, context, config)
  end

  # 721.2a: a merged creature has the top card's power, toughness and other
  # characteristics, so the bigger of the two goes on top (on a tie the creature stays as
  # it is, under).
  defp decide(view, %Decision{kind: :mutate, context: %{spell: id, permanent: target}}, _config) do
    size = fn card -> (card.power || 0) + (card.toughness || 0) end
    on_top? = size.(object(view.stack, id).card) > size.(object(view.battlefield, target).card)
    if on_top?, do: :over, else: :under
  end

  # How much life to pay for X: what it does then for the life it costs.
  defp decide(
         view,
         %Decision{kind: :choose_x, options: options, context: %{spell: id}} = decision,
         config
       ) do
    case object(view.stack, id) do
      %{ability: nil, card: %{additional_costs: costs} = card} ->
        cond do
          {:life_x} in costs -> Spells.life_for_x(view, card, options)
          Spells.x_for_them?(card) -> Enum.min_by(options, &elem(&1, 1))
          true -> decide(view, %{decision | context: %{}}, config)
        end

      # "−X": the most that leaves the planeswalker some loyalty.
      %{ability: %{costs: costs, source: source}} ->
        loyalty =
          case {:remove_counters, :loyalty, :x} in costs and object(view.battlefield, source) do
            %{counters: counters} -> Map.get(counters, :loyalty, 0)
            _ -> nil
          end

        Enum.find(options, hd(options), fn {:x, x} -> loyalty == nil or x < loyalty end)

      _ ->
        hd(options)
    end
  end

  # Converge and sunburst count the colours spent: a colour not spent yet, if there is one. A permanent that is
  # being made a creature for the turn doesn't pay for that itself (`Ready.spare/2`).
  defp decide(
         view,
         %Decision{kind: :pay, options: options, context: %{cost: _, spell: id} = context} =
           decision,
         config
       ) do
    spell = object(view.stack, id)
    counts? = spell != nil and spell.ability == nil and Spells.counts_colours?(spell.card)

    (counts? && Spells.pay_new_colour(view, spell, options)) ||
      decide(
        view,
        %{decision | options: Ready.spare(spell, options), context: Map.delete(context, :spell)},
        config
      )
  end

  defp decide(view, %Decision{kind: :pay, options: options, context: %{cost: cost}}, config) do
    from_pool = for {:pay, colour} <- options, do: colour
    delve = for {:delve, id} <- options, do: object(view.players[view.player].graveyard, id)

    cond do
      colour = Enum.find(from_pool, &(Doppelgang.Mana.base(&1) in cost)) ->
        {:pay, colour}

      # Delve: exiles noncreature cards first, keeping creatures to get back.
      delve != [] ->
        {:delve, Enum.min_by(delve, &{Card.creature?(&1.card), Card.mana_value(&1.card)}).id}

      from_pool != [] ->
        {:pay, hd(from_pool)}

      # Nothing to tap: another way to pay (2 life for a Phyrexian symbol).
      not Enum.any?(options, &match?({:activate, _, _}, &1)) ->
        hd(options)

      true ->
        tap_for(view, options, cost, config)
    end
  end

  # Returning a permanent (a bounceland, Kor Skyfisher): a creature whose enters ability
  # can be used again, else a tapped land that makes the least and comes back untapped,
  # else the least valuable; the source itself only if there's nothing else.
  defp decide(view, %Decision{kind: :return_to_hand, options: options, context: context}, _config) do
    options
    |> Enum.min_by(fn {:choose, id} ->
      o = object(view.battlefield, id)
      land? = Card.land?(o.card)

      rank =
        cond do
          not land? and Enum.any?(o.card.triggers, &match?({:enters, :self, _}, &1.when)) -> 0
          land? and o.tapped -> 1
          true -> 2
        end

      worth = if land?, do: mana_made(o), else: Fight.value(view, o)
      {id == context.source, rank, o.card.enters_tapped, worth}
    end)
  end

  # Paying for a spell an opponent would counter unless it pays: always, if it can.
  defp decide(view, %Decision{kind: :pay_unless, options: options} = decision, config) do
    steps = List.delete(options, :decline)

    if steps != [],
      do: decide(view, %{decision | kind: :pay, options: steps}, config),
      else: :decline
  end

  # A shockland: pays the life when the untapped land lets it cast a spell in hand it
  # couldn't without it, with more life left than the payment; else it enters tapped.
  defp decide(
         view,
         %Decision{kind: :pay_life_or_tap, options: options, context: %{permanent: id}},
         _config
       ) do
    case List.delete(options, :decline) do
      [{:pay_life, n}] -> if life_for_untapped?(view, n, id), do: {:pay_life, n}, else: :decline
      # Beholding costs nothing: what's on the battlefield first, which shows nothing new.
      [beheld | _] -> beheld
    end
  end

  # An optional mana payment (extort): with mana left over once the hand's cheapest spell
  # is paid for, or with nothing left in hand to cast.
  defp decide(view, %Decision{kind: :may, context: %{action: [{:pay_mana, cost}]}}, _config),
    do: if(spare_mana?(view, cost), do: :yes, else: :no)

  # Energy: pays for an attack bonus unless it holds energy burn (Galvanic Discharge) to
  # save it for.
  defp decide(view, %Decision{kind: :may, context: %{action: [{:pay_energy, _}]}}, _config) do
    saving? =
      Enum.any?(view.hand, fn o ->
        o.card.spell != nil and
          Enum.any?(o.card.spell.effects, &match?({:pay_any_energy, _}, &1))
      end)

    if saving?, do: :no, else: :yes
  end

  # An optional sacrifice: never, unless `Tactics` finds the payoff worth a cheap creature.
  defp decide(
         view,
         %Decision{kind: :may, context: %{action: [{:sacrifice_one, _}]} = context},
         config
       ),
       do: if(Tactics.sacrifice?(view, context, config), do: :yes, else: :no)

  # "Pay {1} and sacrifice an artifact. If you do, create a 3/1 Construct": for a token that's
  # worth more than the least it could sacrifice, with the mana to spare; for anything else as
  # for a sacrifice alone.
  defp decide(
         view,
         %Decision{
           kind: :may,
           context: %{action: [{:sacrifice_one, {:leaving, cost, r}}, _], effects: effects} = c
         },
         config
       ) do
    made =
      Enum.sum(
        for {:create_tokens, n, name} when is_integer(n) <- effects,
            token = Card.token(name),
            Card.creature?(token),
            do: n * (token.power + token.toughness) / 2
      )

    cheapest =
      for o <- view.battlefield,
          o.controller == view.player,
          Target.matches?(view, o, r, view.player),
          do: if(Card.creature?(o.card), do: Fight.value(view, o), else: spare_value(o))

    trade? = cheapest != [] and made > Enum.min(cheapest) and spare_mana?(view, cost)
    if trade? or Tactics.sacrifice?(view, c, config), do: :yes, else: :no
  end

  defp decide(
         _view,
         %Decision{kind: :may, context: %{action: [{:each_chosen, _, _, [{:sacrifice, :each}]}]}},
         _config
       ),
       do: :no

  # "Each opponent sacrifices a creature unless they discard a card": the card if it has a
  # creature worth more than the card it would miss least.
  defp decide(
         view,
         %Decision{
           kind: :may,
           context: %{action: [{:discard_one, _}], otherwise: [{:sacrifice_n, 1, :creature, _}]}
         },
         _config
       ) do
    lands = length(my_lands(view)) + Enum.count(view.hand, &Card.land?(&1.card))

    creatures =
      for o <- view.battlefield,
          o.controller == view.player and Characteristics.creature?(view, o),
          do: Fight.value(view, o)

    cards = for o <- view.hand, do: hand_worth(view, o, lands)

    if creatures != [] and Enum.min(creatures) > Enum.min(cards, fn -> 0.0 end),
      do: :yes,
      else: :no
  end

  # Going through the process again ("You may repeat this process any number of times"):
  # while it can afford the life it costs and has cards left to go through.
  defp decide(view, %Decision{kind: :may, context: %{effects: [{:repeat_may, effects, _}]}}, _) do
    me = view.players[view.player]
    pays_life? = Enum.any?(effects, &match?({:lose_life, _, :you}, &1))

    if me.library > 10 and (not pays_life? or me.life > 12), do: :yes, else: :no
  end

  # A copy of a spell that has a player discard is worth having only while the opponent has
  # cards in hand (each copy may make another, for ever).
  defp decide(
         view,
         %Decision{kind: :may, context: %{action: [{:by, _, {:copy_spell, _, _}}]}},
         _
       ),
       do: if(view.players[opponent(view)].hand > 0, do: :yes, else: :no)

  # "You may ...": yes, unless it would destroy, exile, damage, bounce or tap one of its own
  # permanents, or draw with two cards or fewer left in its library.
  defp decide(view, %Decision{kind: :may, context: %{effects: effects, source: id}}, _config) do
    spell = Enum.find(view.stack, &(&1.id == id))
    harmful = [:destroy, :exile, :damage, :return_to_hand, :tap]

    hurts_mine? =
      Enum.any?(effects, fn e ->
        i = elem(e, tuple_size(e) - 1)

        elem(e, 0) in harmful and is_integer(i) and
          match?({:permanent, _}, Enum.at(spell.targets, i)) and
          object(view.battlefield, elem(Enum.at(spell.targets, i), 1)).controller == view.player
      end)

    draws? = Enum.any?(effects, &match?({:draw, _, :you}, &1))

    if hurts_mine? or (draws? and view.players[view.player].library <= 2), do: :no, else: :yes
  end

  # A card an opponent gets back ("defending player chooses a nonland card in your graveyard"):
  # the cheapest.
  defp decide(
         %{player: me},
         %Decision{kind: :graveyard_take, options: options, context: %{to: :hand} = context},
         _
       )
       when hd(context.cards).owner != me do
    value = Map.new(context.cards, &{&1.id, Card.mana_value(&1.card)})
    Enum.min_by(options, fn {:take, ids} -> ids |> Enum.map(&value[&1]) |> Enum.sum() end)
  end

  # A card of its own library exiled to cast later or take: the costliest creature, if it has a
  # counter that says which it is, or the card worth most.
  defp decide(
         %{player: me} = view,
         %Decision{kind: :dig, options: options, context: %{owner: me, into: into, cards: cards}},
         _config
       )
       when into == :exile or elem(into, 0) == :exile do
    lands = length(my_lands(view)) + Enum.count(view.hand, &Card.land?(&1.card))
    cards = Map.new(cards, &{&1.id, &1})

    Enum.max_by(options, fn {:take, ids} ->
      o = cards[hd(ids)]

      if into == :exile,
        do: hand_worth(view, o, lands),
        else: {Card.creature?(o.card), Card.mana_value(o.card)}
    end)
  end

  # Cards from the top of its library to take: as many as it may, those worth most to it. A land
  # is worth more the fewer it has.
  defp decide(
         %{player: me} = view,
         %Decision{kind: :dig, options: options, context: %{owner: me, into: into, cards: cards}},
         _config
       )
       when into in [:hand, :battlefield, :library] do
    lands = length(my_lands(view)) + Enum.count(view.hand, &Card.land?(&1.card))

    worth =
      Map.new(cards, fn o ->
        value =
          cond do
            Card.land?(o.card) and lands < 3 -> 10.0
            Card.land?(o.card) and lands < 5 -> 2.5
            into == :battlefield -> Fight.value(view, o)
            true -> hand_worth(view, o, lands)
          end

        {o.id, value}
      end)

    Enum.max_by(options, fn {:take, ids} -> ids |> Enum.map(&worth[&1]) |> Enum.sum() end)
  end

  # Cards from a graveyard ("put a creature card from among them onto the battlefield",
  # "you may put a land card from among them into your hand"): as many as it may, the
  # costliest.
  defp decide(_view, %Decision{kind: :graveyard_take, options: options, context: context}, _) do
    value = Map.new(context.cards, &{&1.id, Card.mana_value(&1.card)})

    Enum.max_by(options, fn
      {:take, ids} -> {length(ids), ids |> Enum.map(&value[&1]) |> Enum.sum()}
      :done -> {0, 0}
    end)
  end

  # What a token that enters attacking attacks: a planeswalker its power takes all the loyalty
  # of, else the player.
  defp decide(view, %Decision{kind: :choose_attacked, options: options, context: context}, _) do
    power = Characteristics.power(view, object(view.battlefield, context.attacker))

    Enum.find(options, hd(options), fn
      {:attack_permanent, id} ->
        counters = object(view.battlefield, id).counters
        Map.get(counters, :loyalty, Map.get(counters, :defense, 0)) in 1..power//1

      _ ->
        false
    end)
  end

  # Cards exiled from the graveyard for the card types among them: no more than it takes, each
  # with the most types still missing, the cheapest first.
  defp decide(view, %Decision{kind: :exile_cost, options: options, context: context}, _config)
       when elem(context.cost, 1) == :card_types do
    {:cost, _, {_, types}} = context.cost

    if :done in options do
      :done
    else
      Enum.max_by(options, fn {:exile, id} ->
        card = object(view.players[view.player].graveyard, id).card
        {length(card.types -- types), -Card.mana_value(card)}
      end)
    end
  end

  # Permanents exiled for a cost: the least valuable.
  defp decide(
         view,
         %Decision{kind: :exile_cost, options: [{:exile, id} | _] = options} = d,
         config
       ) do
    if object(view.battlefield, id),
      do: Enum.min_by(options, fn {:exile, o} -> permanent_value(view, o) end),
      else: first_option(view, d, config)
  end

  # Another counter of a kind that helps on its own permanent, or one that hurts on theirs;
  # otherwise one less.
  defp decide(view, %Decision{kind: :change_counter, options: options, context: context}, _) do
    [{:put_counter, kind}, _] = options
    mine? = object(view.battlefield, context.permanent).controller == view.player
    if mine? == Spells.good_counter?(kind), do: hd(options), else: List.last(options)
  end

  # Exerted if what that triggers has a target (or needs none).
  defp decide(view, %Decision{kind: :exert_attacker, context: %{attacker: id}}, _) do
    o = object(view.battlefield, id)

    useful? =
      Enum.any?(o.card.triggers, fn t ->
        match?({:exerted, _, _}, t.when) and
          Enum.all?(
            t.targets,
            &(Doppelgang.Target.candidates(view, &1, view.player, {:source, id}, o.card) != [])
          )
      end)

    if useful?, do: :exert, else: :decline
  end

  # "That player or a planeswalker they control", "a creature or player": a permanent of theirs the
  # damage takes all of, unless it's the player it kills.
  defp decide(view, %Decision{kind: :damage_one_of, options: options, context: %{damage: n}}, _) do
    [{:target, {:player, q}} = player | others] = options

    taken =
      Enum.find(others, fn
        {:target, {:permanent, id}} ->
          o = object(view.battlefield, id)
          o.controller != view.player and left(view, o) <= n

        _ ->
          false
      end)

    if taken != nil and view.players[q].life > n, do: taken, else: player
  end

  # Counters off a permanent, a kind at a time: the ones that help it off the opponent's, the ones
  # that hurt it off its own, then no more.
  defp decide(view, %Decision{kind: :remove_a_counter, options: options, context: context}, _) do
    mine? = object(view.battlefield, context.permanent).controller == view.player

    Enum.find(options, :done, fn
      {:remove_counters, kind} -> mine? != Spells.good_counter?(kind)
      _ -> false
    end)
  end

  # A modal spell's modes (700.2): those that do what it was cast for (its role), as many
  # as it may choose; else as many as it may.
  defp decide(
         view,
         %Decision{kind: :choose_modes, options: options, context: %{spell: id}},
         config
       ) do
    spell = Enum.find(view.stack, &(&1.id == id))
    card = spell.card
    role = Card.role(card)

    # 702.183: the dearest tier it can pay for does the most.
    (match?(%{choose: :tiered}, card.spell) && List.last(options)) ||
      Tactics.modes(view, spell, options, config) ||
      Outcome.choice(view, options, config) ||
      Enum.max_by(options, fn {:modes, chosen} ->
        effects = Enum.flat_map(chosen, &Enum.at(card.spell.modes, &1).effects)
        {Card.role(%{card | spell: %{card.spell | effects: effects}}) == role, length(chosen)}
      end)
  end

  # The mode of a triggered ability: the first that helps its own permanents or harms the
  # opponent's, and rather one that kills a creature or strengthens several.
  defp decide(
         view,
         %Decision{kind: :choose_modes, options: options, context: %{ability: id}},
         _config
       ) do
    ability = Enum.find(view.stack, &(&1.id == id))

    Enum.max_by(options, fn
      {:modes, [i]} -> mode_worth(view, ability, Enum.at(ability.ability.modes, i))
      {:modes, []} -> 0.5
      # "Choose two": what they're worth together.
      {:modes, chosen} -> chosen |> Enum.map(&mode_value(view, ability, &1)) |> Enum.sum()
    end)
  end

  # A dual land first (both colours), otherwise the land whose colours the hand needs most.
  defp decide(_view, %Decision{kind: :search, context: %{found: []}}, _config), do: :fail_to_find

  # What's left of its library: a card that wins the game, then the cards that draw or make
  # mana, the cheapest first.
  defp decide(_view, %Decision{kind: :search, context: %{found: found, kept: _}}, _config) do
    best =
      Enum.max_by(found, fn %{card: card} ->
        effects = inspect({card.spell, card.triggers, card.abilities, card.replacements})

        cond do
          effects =~ ":win_game" -> 100
          Card.land?(card) -> -10
          effects =~ ":draw" -> 20 - Card.mana_value(card)
          true -> 8 - Card.mana_value(card)
        end
      end)

    {:search, best.id}
  end

  defp decide(view, %Decision{kind: :search, context: %{found: found}}, _config) do
    if Leftovers.sacrificed_search?(view) and not Enum.any?(found, &Card.land?(&1.card)),
      do: {:search, Leftovers.best_found(found).id},
      else: land_to_find(view, found)
  end

  # The card worth least to the opponent: a land if they have plenty, else the cheapest.
  defp decide(
         view,
         %Decision{kind: :give_card, context: %{player: p, cards: cards}} = decision,
         _config
       ) do
    lands = Enum.count(view.battlefield, &(&1.controller == p and Card.land?(&1.card)))

    worth = fn %{card: card} ->
      if Card.land?(card), do: if(lands < 4, do: 3, else: 0), else: 1 + Card.mana_value(card)
    end

    # Taking one for their own hand, or putting one of the opponent's on the bottom: the best.
    best? = Map.get(decision.context, :to) == :library_bottom or decision.player == p

    if best?,
      do: {:give, Enum.max_by(cards, worth).id},
      else: {:give, Enum.min_by(cards, worth).id}
  end

  # Free spells: the costliest first, as many as it may.
  defp decide(_view, %Decision{kind: :cast_among, options: options, context: context}, _config) do
    value = Map.new(context.cards, &{&1.id, Card.mana_value(&1.card)})

    Enum.max_by(options, fn
      {:choose, id} -> {1, value[id], 1}
      {:cast_with, id, _method} -> {1, value[id], 0}
      :done -> {0, 0, 0}
    end)
  end

  # Two piles worth as much as each other as can be: the most valuable first, each to the pile
  # worth less so far.
  defp decide(view, %Decision{kind: :permanent_piles, options: options, context: c}, _config) do
    {pile, _, _} =
      (c.pile ++ c.left)
      |> Enum.concat(for o <- view.battlefield, o.controller == c.player, do: o.id)
      |> Enum.uniq()
      |> Enum.map(&{&1, permanent_worth(view, &1)})
      |> Enum.sort_by(&(-elem(&1, 1)))
      |> Enum.reduce({[], 0.0, 0.0}, fn {id, worth}, {pile, a, b} ->
        if a <= b, do: {[id | pile], a + worth, b}, else: {pile, a, b + worth}
      end)

    Enum.find(options, :done, &(match?({:pile, _}, &1) and elem(&1, 1) in pile))
  end

  defp decide(view, %Decision{kind: :sacrifice_pile, context: c}, _config) do
    worth = fn ids -> ids |> Enum.map(&permanent_worth(view, &1)) |> Enum.sum() end
    if worth.(c.first) <= worth.(c.second), do: :first, else: :second
  end

  # Votes for what is worth most of theirs, or least of its own.
  defp decide(view, %Decision{kind: :vote, options: [{:vote, first} | _] = options}, _config) do
    worth = fn {:vote, id} ->
      case object(view.battlefield, id) do
        nil -> 0
        o when o.controller == view.player -> -Fight.value(view, o)
        o -> 100 + Fight.value(view, o)
      end
    end

    if object(view.battlefield, first), do: Enum.max_by(options, worth), else: hd(options)
  end

  # Enters as a copy of the most valuable permanent (or card in a graveyard) it can.
  defp decide(view, %Decision{kind: :enter_as_copy, options: options}, _config) do
    seen = view.battlefield ++ Enum.flat_map(view.players, fn {_, p} -> p.graveyard end)

    case for({:copy, id} <- options, do: id) do
      [] -> :no_copy
      ids -> {:copy, Enum.max_by(ids, &Fight.value(view, object(seen, &1)))}
    end
  end

  # 303.4f: an Aura that entered without being cast: on the most valuable permanent of theirs
  # if it's removal, else of its own.
  defp decide(view, %Decision{kind: :choose_host, options: options, context: context}, _config) do
    aura = object(view.battlefield, context.permanent)
    wanted? = fn o -> Card.role(aura.card) == :removal == (o.controller != view.player) end

    hosts =
      for {:host, {:permanent, id}} = host <- options,
          o = object(view.battlefield, id),
          do: {wanted?.(o), Fight.value(view, o), host}

    if hosts == [],
      do: hd(options),
      else: hosts |> Enum.max_by(fn {wanted?, value, _} -> {wanted?, value} end) |> elem(2)
  end

  # A basic land type: the one whose colour the hand needs most.
  defp decide(view, %Decision{kind: :land_type, options: options}, _config) do
    deficit = colour_deficit(view)
    Enum.max_by(options, fn {_, t} -> Map.get(deficit, Card.land_type_colour(t), 0) end)
  end

  # What it enters with (riot, "your choice of two counters"): what's worth most on it, haste only
  # with an attack to make now that nothing of theirs is there to stop.
  defp decide(view, %Decision{kind: :enter_with, options: options}, _config) do
    open? =
      view.active == view.player and view.step == :main1 and
        not Enum.any?(
          view.battlefield,
          &(&1.controller != view.player and not &1.tapped and Characteristics.creature?(view, &1))
        )

    # Devouring keeps what's needed: five of the lands, all but the cheapest of the rest.
    lands = Enum.count(view.battlefield, &(&1.controller == view.player and Card.land?(&1.card)))

    worth = fn
      {:devour, n, id} ->
        food = object(view.battlefield, id)

        cond do
          Card.land?(food.card) -> if lands > 5 or n > 2, do: n - 1.0, else: -1.0
          food.token -> n * 1.0
          true -> n - 1.0 - Card.mana_value(food.card)
        end

      {:keyword, :haste} ->
        if open?, do: 3.0, else: 0.5

      {:counter, :p1p1} ->
        2.0

      {_, keyword} when keyword in [:flying, :indestructible, :double_strike] ->
        3.0

      {_, keyword} when keyword in [:lifelink, :deathtouch, :first_strike] ->
        2.0

      _ ->
        1.0
    end

    Enum.max_by(options, fn {:enter_with, chosen} -> chosen |> Enum.map(worth) |> Enum.sum() end)
  end

  # 614.12b: an anchor word: the first unless it's about creatures there are none of.
  defp decide(view, %Decision{kind: :anchor_word, options: options} = decision, _config) do
    mine =
      Enum.count(view.battlefield, &(&1.controller == view.player and Card.creature?(&1.card)))

    permanent = object(view.battlefield, decision.context.permanent)

    about_creatures = fn {:anchor, word} ->
      Enum.any?(permanent.card.statics, fn static ->
        static.condition == {:source_is, {:chosen, word}} and
          inspect(static) =~ ~r/creature/
      end)
    end

    Enum.max_by(options, &if(about_creatures.(&1) == mine > 1, do: 1, else: 0))
  end

  # A card type: the one most of the cards in hand have, else a creature's.
  defp decide(view, %Decision{kind: :card_type, options: options}, _config) do
    Enum.max_by(options, fn {:card_type, type} ->
      {Enum.count(view.hand, &(type in &1.card.types and type != :land)), type == :creature}
    end)
  end

  defp decide(_view, %Decision{kind: :choose_permanent, options: [:no_choice]}, _config),
    do: :no_choice

  defp decide(view, %Decision{kind: :choose_permanent, options: options}, _config),
    do:
      Enum.max_by(options, fn {:choose, id} -> Fight.value(view, object(view.battlefield, id)) end)

  # An Equipment for a creature, both its choice: the best creature.
  defp decide(
         view,
         %Decision{kind: :choose_quality, context: %{effect: {:attach_pair, _}}} = decision,
         _config
       ) do
    Enum.max_by(decision.options, fn {:choose, {_, host}} ->
      Fight.value(view, object(view.battlefield, host))
    end)
  end

  # Any amount of life, for as many cards: enough to fill the hand, and never below what keeps it
  # out of reach.
  defp decide(view, %Decision{kind: :pay_life_amount, options: options}, _config) do
    room = max(7 - length(view.hand), 0)
    spare = max(view.players[view.player].life - 8, 0)
    {:life, most} = List.last(options)
    {:life, Enum.min([room, spare, most])}
  end

  # The colour of mana to add: what the hand needs most.
  defp decide(
         view,
         %Decision{kind: :choose_quality, context: %{effect: {:add_mana_of, _, _}}} = decision,
         _config
       ) do
    needed = colours_needed(view)
    pool = view.players[view.player].mana
    left = &(Map.get(needed, &1, 0) - Map.get(pool, &1, 0))
    Enum.max_by(decision.options, fn {:choose, colour} -> left.(colour) end)
  end

  # A number to sweep from ("creatures with power greater than or equal to the chosen number"): the
  # least that spares its own.
  defp decide(
         view,
         %Decision{kind: :choose_quality, context: %{effect: {:set_x, :chosen}}} = decision,
         _config
       ) do
    mine =
      for o <- view.battlefield,
          o.controller == view.player and Characteristics.creature?(view, o),
          do: Characteristics.power(view, o)

    least = Enum.max([0 | mine]) + 1
    numbers = for {:choose, n} <- decision.options, do: n
    {:choose, Enum.find(numbers, List.last(numbers), &(&1 >= least))}
  end

  # 601.2b: which of its additional costs a spell is cast for, or how many times it pays the
  # one that makes it cost less.
  defp decide(_view, %Decision{kind: :additional_cost, options: [only]}, _config), do: only

  defp decide(
         view,
         %Decision{kind: :additional_cost, options: [first | _] = options, context: %{spell: id}},
         config
       ) do
    case object(view.stack, id) do
      %{card: %{additional_each: %{cost: cost, less: n}} = card} ->
        # As few as do, except for an X that reaches more: a card exiled is a card lost, a
        # creature tapped isn't.
        fewest = fn {:additional, k} -> k end

        if match?({:exile_a, _}, cost) and :X in card.mana_cost do
          mana = mana_available(view) - length(Card.coloured_symbols(card))

          reached =
            &(Leftovers.reached(view, card, &1, config) || Spells.reached(view, card, &1))

          Enum.max_by(options, fn {:additional, k} = option ->
            {reached.(mana + n * k) - 2.0 * k, -fewest.(option)}
          end)
        else
          Enum.min_by(options, fewest)
        end

      # Creatures tapped for a stronger spell: they're not lost.
      %{card: %{additional_either: [[{:teamwork, _}], []], spell: %{}} = card} ->
        burn? = Card.role(card) == :burn and damage(card, true) > damage(card)
        if burn? and plain_burn_enough?(view, card), do: List.last(options), else: first

      # "You may sacrifice an artifact": with something it would give up, or for damage that
      # kills what the plain spell wouldn't.
      %{card: %{additional_either: [costs, []], spell: %{}} = card} ->
        {:additional, i} = first
        burn? = Card.role(card) == :burn and damage(card, true) > damage(card)

        pay? =
          i == 0 and
            if(burn?, do: not plain_burn_enough?(view, card), else: true) and
            (fodder_for?(view, costs) or
               (burn? and match?({:kick, _, _}, burn_mode(view, card, true))))

        if pay?, do: first, else: List.last(options)

      _ ->
        first
    end
  end

  # A keyword counter: reach against fliers it has nothing to block with, else one that helps
  # attack.
  defp decide(
         view,
         %Decision{kind: :choose_quality, context: %{effect: {:put_counters, :chosen, _, _}}} = d,
         _config
       ) do
    {mine, theirs} =
      view.battlefield
      |> Enum.filter(&Characteristics.creature?(view, &1))
      |> Enum.split_with(&(&1.controller == view.player))

    flies? = &Characteristics.has?(view, &1, :flying)
    catches? = &(flies?.(&1) or Characteristics.has?(view, &1, :reach))
    reach? = Enum.any?(theirs, flies?) and not Enum.any?(mine, catches?)
    wanted = if reach?, do: [:reach, :trample], else: [:trample, :vigilance, :reach]

    Enum.find_value(
      wanted,
      hd(d.options),
      &(({:choose, &1} in d.options && {:choose, &1}) || nil)
    )
  end

  # Kicked whenever it can pay for it, except burn whose plain damage does the job.
  defp decide(_view, %Decision{kind: :kicker, options: [only]}, _config), do: only

  defp decide(view, %Decision{kind: :kicker, context: %{spell: id}}, _config) do
    case Enum.find(view.stack, &(&1.id == id)) do
      %{card: %{spell: %{}} = card} ->
        cond do
          Card.role(card) == :burn and plain_burn_enough?(view, card) -> :no_kick
          # "Kicked, any number of targets": the plain spell is the one it aims.
          Map.has_key?(card.spell, :kicked_targets) and Card.role(card) != :burn -> :no_kick
          true -> :kick
        end

      _ ->
        :kick
    end
  end

  # Sacrificing for a cost: what it would give up (`Spells.fodder/2`), else the least
  # valuable.
  # What to keep: the most valuable.
  # As much power as may be kept, the most valuable first.
  defp decide(
         view,
         %Decision{kind: :keep, options: options, context: %{type: {:total_power, _}}},
         _config
       ) do
    case for({:keep, id} <- options, do: id) do
      [] ->
        :no_more

      ids ->
        {:keep, Enum.max_by(ids, &Fight.value(view, object(view.battlefield, &1)))}
    end
  end

  defp decide(view, %Decision{kind: :keep, options: options, context: context}, _config) do
    ids = for {:keep, id} <- options, do: id
    # Another one besides what's kept already, if there is one.
    ids = if ids -- context.kept == [], do: ids, else: ids -- context.kept
    {:keep, Enum.max_by(ids, &Fight.value(view, object(view.battlefield, &1)))}
  end

  # 701.54a: the Ring-bearer, the creature that gets the most from attacking: one that can
  # attack soonest, then the most power (fewer creatures can block it, 701.54c), then the
  # most valuable.
  defp decide(view, %Decision{kind: :ring_bearer, options: options}, _config) do
    Enum.max_by(options, fn {:ring_bearer, id} ->
      o = object(view.battlefield, id)

      ready? =
        not Characteristics.has?(view, o, :defender) and
          (not o.summoning_sick or Characteristics.has?(view, o, :haste))

      {ready?, Characteristics.power(view, o), Fight.value(view, o)}
    end)
  end

  defp decide(view, %Decision{kind: :sacrifice, options: options}, _config) do
    ids = for {:sacrifice, id} <- options, do: id

    {:sacrifice, Leftovers.given_up(view, ids).id}
  end

  # Flashback: a card it could cast from its graveyard is judged as if it were in hand.
  # Spells and abilities that cost sacrificing a permanent only with something it would
  # give up.
  defp decide(view, %Decision{kind: :priority, options: all}, config) do
    options = Enum.reject(all, &(helps_nobody?(view, &1) or Spells.hits_only_ours?(view, &1)))
    options = Tactics.filter_options(view, options, config)

    options =
      Enum.filter(
        options,
        &(not needs_sacrifice?(view, &1) or fodder?(view) or worth_a_creature?(view, &1) or
            (config.leftovers and Leftovers.worth_sacrificing?(view, &1, config)))
      )

    options = held_back(view, options, config)

    # What the rules hold back or would do first is their proposal; a learned bot weighs all there is (`all`).
    if Learn.on?(config, :priority) do
      proposed = usual(view, options, %{config | consider: false, outcome: false})
      Learn.priority(view, all, proposed, config)
    else
      survive(view, options, config)
    end
  end

  # A piece at a time of the plan made at the first declaration: the first of it that is on offer now.
  defp decide(view, %Decision{kind: :attack, options: options}, config) do
    plan =
      case config.attack do
        {turn, plan} when turn == view.turn -> plan
        _ -> view |> aim(attack_plan(view, config)) |> attacks()
      end

    Enum.find(plan, :done, &(&1 in options))
  end

  defp decide(view, %Decision{kind: :block, options: options, context: %{blocks: blocks}}, config) do
    plan =
      case config do
        %{block: {turn, plan}} when turn == view.turn -> plan
        _ -> view |> block_plan(config) |> blocks()
      end

    planned =
      Enum.find(plan, fn {:block, b, a} = block -> block in options and {b, a} not in blocks end)

    cond do
      planned -> planned
      :done in options -> :done
      # A menace attacker half blocked: it needs a second blocker.
      true -> hd(options)
    end
  end

  # Kill the most value among the blockers, then deal the most damage to the player.
  defp decide(view, %Decision{kind: :assign_damage, options: options, context: context}, _config) do
    attacker = object(view.battlefield, context.attacker)

    Enum.max_by(options, fn {:assign, split} ->
      killed =
        for {id, n} <- split,
            is_integer(id),
            blocker = object(view.battlefield, id),
            n > 0 and n >= Combat.lethal_damage(view, attacker, blocker),
            reduce: 0.0,
            do: (sum -> sum + Fight.value(view, blocker))

      to_player = for({{:player, _}, n} <- split, do: n) |> Enum.sum()
      {killed, to_player}
    end)
  end

  defp decide(view, %Decision{kind: :choose_from_hand} = decision, _config) do
    order =
      if creatures?(view),
        do: [:burn, :counter, :discard, :other],
        else: [:counter, :burn, :discard, :other]

    # A card in their hand before one that's already in their graveyard.
    Enum.min_by(decision.options, fn {:choose, id} ->
      card = object(decision.context.revealed, id).card

      {id in Map.get(decision.context, :graveyard, []),
       Enum.find_index(order, &(&1 == Card.role(card))) || length(order)}
    end)
  end

  # Any number of its own permanents to exile and return: those that do something as they
  # enter, never a token (which would cease to exist, 111.7).
  defp decide(view, %Decision{kind: :choose_each, options: options, context: context}, _config)
       when context.actions == [{:blink_at_end, :each}] do
    Enum.find(options, :done, fn
      {:choose, id} ->
        o = object(view.battlefield, id)
        not o.token and Enum.any?(o.card.triggers, &match?(%{when: {:enters, :self, _}}, &1))

      :done ->
        false
    end)
  end

  # +1/+1 counters shared among creatures: two at most on each of the most valuable of its own.
  defp decide(
         view,
         %Decision{kind: :choose_each, options: options, context: %{left: _, chosen: chosen}},
         _config
       ) do
    Enum.max_by(options, fn {:choose, id} ->
      o = object(view.battlefield, id)
      creature? = Characteristics.creature?(view, o)
      worth = if creature?, do: Fight.value(view, o), else: 0.0
      {o.controller == view.player, creature?, Enum.count(chosen, &(&1 == id)) < 2, worth}
    end)
  end

  # Lands and the like to untap: tapped ones, and no more than those.
  defp decide(view, %Decision{kind: :choose_each, options: options, context: context}, _config)
       when context.actions == [{:untap, :each}] do
    tapped =
      for {:choose, id} = option <- options,
          o = object(view.battlefield, id),
          o.tapped and o.controller == view.player,
          do: {mana_made(o), option}

    cond do
      tapped != [] -> tapped |> Enum.max_by(&elem(&1, 0)) |> elem(1)
      :done in options -> :done
      true -> hd(options)
    end
  end

  # 702.122a: who crews, one at a time: those missed least this turn, and no more than it takes (`Ready.pay/3`).
  defp decide(view, %Decision{kind: :tap_cost, options: options, context: %{crew: need}}, _config)
       when is_integer(need) do
    able = for {:tap, id} <- options, o = object(view.battlefield, id), do: o

    case Ready.pay(view, able, need) do
      [first | _] -> {:tap, first.id}
      [] -> hd(options)
    end
  end

  # What it taps or returns for a cost (ninjutsu): the one it would miss least, first one
  # that couldn't attack anyway.
  defp decide(view, %Decision{kind: kind, options: options}, _config)
       when kind in [:tap_cost, :return_cost] do
    Enum.min_by(options, fn
      {_, id} when is_integer(id) ->
        o = object(view.battlefield, id)
        {o == nil or (kind == :tap_cost and not o.summoning_sick), permanent_value(view, id)}

      _ ->
        {true, 0.0}
    end)
  end

  # -1/-1 counters on a creature of its own (blight): where they cost it least, the creature if
  # they kill it and else a part of it.
  defp decide(
         view,
         %Decision{kind: :choose_cost, options: options, context: %{cost: {_, _, what}}},
         _config
       )
       when elem(what, 0) == :put_counters,
       do: least_shrunk(view, options, elem(what, 2))

  # The one creature that stays, of its own the best and of an opponent's the worst.
  defp decide(
         %{player: me} = view,
         %Decision{kind: :choose_each, options: options, context: %{actions: [{act, _}]}},
         _config
       )
       when act == :sacrifice_unlike do
    Enum.max_by(options, fn {:choose, id} ->
      worth = permanent_worth(view, id)
      if object(view.battlefield, id).controller == me, do: worth, else: -worth
    end)
  end

  defp decide(view, %Decision{kind: :choose_each, options: options, context: context}, _config)
       when is_tuple(hd(context.actions)) and elem(hd(context.actions), 0) == :put_counters and
              elem(hd(context.actions), 1) == :m1m1 and is_integer(elem(hd(context.actions), 2)),
       do: least_shrunk(view, options, elem(hd(context.actions), 2))

  # Up to one permanent that each player chooses, for the worse: the best that isn't its own, if any.
  defp decide(
         %{player: me} = view,
         %Decision{kind: :choose_each, options: options, context: %{each_player: true}},
         _config
       ) do
    theirs =
      for {:choose, id} = option <- options,
          object(view.battlefield, id).controller != me,
          do: option

    Enum.max_by(theirs, fn {:choose, id} -> permanent_worth(view, id) end, fn -> :done end)
  end

  # One of its own permanents that it has to exile: the one worth least.
  defp decide(
         %{player: me} = view,
         %Decision{
           kind: :choose_each,
           options: [{:choose, first} | _] = options,
           context: context
         },
         _config
       )
       when context.actions == [{:exile, :each}] do
    ids = for {:choose, id} <- options, do: id
    mine? = Enum.all?(ids, &match?(%{controller: ^me}, object(view.battlefield, &1)))

    if mine? and :done not in options,
      do: {:choose, Enum.min_by(ids, &permanent_worth(view, &1))},
      else: {:choose, first}
  end

  # The card in hand it would miss least (imprint).
  defp decide(view, %Decision{kind: :exile_from_hand, options: options}, _config) do
    lands = length(my_lands(view)) + Enum.count(view.hand, &Card.land?(&1.card))
    Enum.min_by(options, fn {:exile, id} -> hand_worth(view, object(view.hand, id), lands) end)
  end

  # The creature card that costs most, to turn face up later.
  defp decide(_view, %Decision{kind: :manifest, context: %{cards: cards}}, _config) do
    best = Enum.max_by(cards, &{Card.creature?(&1.card), Card.mana_value(&1.card)})
    {:manifest, best.id}
  end

  # A decision it hasn't been taught (rules are being added before play is improved): the
  # first option.
  # 704.5j: keeps the one with the most counters (a planeswalker's loyalty, +1/+1
  # counters), then an untapped one, then the one worth most (`Fight.value/2`: bigger,
  # better keywords, less damage marked).
  defp decide(view, %Decision{kind: :legend_rule, options: options}, _config) do
    Enum.max_by(options, fn {:keep, id} ->
      o = object(view.battlefield, id)

      {o.counters |> Map.values() |> Enum.sum(), if(o.tapped, do: 0, else: 1),
       Fight.value(view, o) - o.damage}
    end)
  end

  defp decide(view, decision, config), do: first_option(view, decision, config)

  defp first_option(_view, %Decision{options: [first | _]}, _config), do: first

  # The land of these whose colours it needs most.
  defp land_to_find(view, found) do
    deficit = colour_deficit(view)

    land =
      Enum.max_by(found, fn land ->
        colours = Card.land_colours(land.card)
        short = Enum.count(colours, &(Map.get(deficit, &1, 0) > 0))
        need = colours |> Enum.map(&Map.get(deficit, &1, 0)) |> Enum.max(fn -> 0 end)
        {length(colours), short, need}
      end)

    {:search, land.id}
  end

  defp permanent_value(view, id) do
    case object(view.battlefield, id) do
      nil -> 0.0
      o -> Fight.value(view, o)
    end
  end

  defp rules_priority(view, options, config) do
    flashback = for {:flashback, id} <- options, do: id

    if flashback == [] do
      priority(view, options, config)
    else
      graveyard = view.players[view.player].graveyard
      cards = for id <- flashback, do: object(graveyard, id)

      options =
        Enum.map(options, fn
          {:flashback, id} -> {:cast, id}
          o -> o
        end)

      case priority(%{view | hand: view.hand ++ cards}, options, config) do
        {:cast, id} -> if id in flashback, do: {:flashback, id}, else: {:cast, id}
        choice -> choice
      end
    end
  end

  # What a permanent is worth: a creature as a fighter, a land as a card, anything else by its
  # cost.
  defp mode_worth(view, ability, mode) do
    aimed =
      for i <- mode.targets do
        requirement = Enum.at(ability.ability.targets, i)
        candidates = Target.candidates(view, requirement, view.player, ability.id)
        effect = Enum.find(mode.effects, &(elem(&1, tuple_size(&1) - 1) in [i, {:each_from, i}]))
        aimed_worth(view, effect, candidates)
      end

    creatures =
      Enum.count(
        view.battlefield,
        &(&1.controller == view.player and Characteristics.creature?(view, &1))
      )

    cond do
      aimed != [] ->
        Enum.min(aimed)

      match?([{:each, _, [{:put_counters, :p1p1, _, _} | _]}], mode.effects) and creatures > 2 ->
        2.0

      # Land cards: while it's short of lands.
      mode.effects != [] and Enum.all?(mode.effects, &match?({:search_land, _, :hand}, &1)) ->
        lands = length(my_lands(view)) + Enum.count(view.hand, &Card.land?(&1.card))
        if lands < 5, do: 1.5, else: 0.5

      true ->
        1.0
    end
  end

  # What a mode does to its target: nothing worth doing if only the wrong side has one.
  defp aimed_worth(view, effect, candidates) do
    permanents = for {:permanent, id} <- candidates, do: object(view.battlefield, id)
    {mine, theirs} = Enum.split_with(permanents, &(&1.controller == view.player))

    case effect do
      {:pump, _, t, _} when is_integer(t) and t < 0 ->
        dies? = &(Characteristics.toughness(view, &1) - &1.damage + t <= 0)

        cond do
          Enum.any?(theirs, dies?) -> 2.0
          theirs != [] -> 1.0
          true -> 0.0
        end

      {kind, _, _, _} when kind in [:pump, :put_counters] ->
        if mine != [] or permanents == [], do: 1.0, else: 0.0

      {kind, _} when kind in [:destroy, :exile, :return_to_hand, :tap] ->
        # (One that may only be its own is for its own good.)
        ours? = permanents != [] and theirs == [] and kind != :return_to_hand
        if ours?, do: 0.0, else: 1.0

      _ ->
        1.0
    end
  end

  defp least_shrunk(view, options, n) do
    Enum.min_by(options, fn
      {:choose, id} ->
        o = object(view.battlefield, id)
        toughness = max(Characteristics.toughness(view, o), 1)
        permanent_worth(view, id) * min(n / toughness, 1.0)

      _ ->
        :infinity
    end)
  end

  defp permanent_worth(view, id) do
    o = object(view.battlefield, id)

    cond do
      Characteristics.creature?(view, o) -> Fight.value(view, o)
      Card.land?(o.card) -> 2.0
      true -> 1.0 + Card.mana_value(o.card)
    end
  end

  defp divided_damage?(spell),
    do: spell && Enum.any?(Doppelgang.Object.effects(spell), &match?({:damage, :divided, _}, &1))

  # A spell of no known kind, or one that needs two targets, which only make sense together.
  defp outcome_target(view, %{card: card}, options, config) do
    if Card.role(card) == :other or length(Card.targets(card)) > 1,
      do: Outcome.choice(view, options, config)
  end

  defp rules_target(view, spell, options, context, config) do
    cond do
      match?({:any_number, _, _}, context.requirement) ->
        {:any_number, _, total} = context.requirement
        Spells.divided_target(view, spell, total, options)

      is_integer(context[:divided]) and divided_damage?(spell) ->
        Spells.divided_target(view, spell, context.divided, options)

      spell.ability ->
        Spells.ability_target(view, spell, context.requirement, options)

      spell.card.mutating ->
        mutate_target(view, options)

      true ->
        Leftovers.target(view, spell, options, config) ||
          outcome_target(view, spell, options, config) ||
          Spells.target(view, spell, context.requirement, options) ||
          burn_or_counter_target(view, options, context, config)
    end
  end

  defp rules_discard(view, options, config) do
    card = excess(view, config)
    choice = {:discard, card.id}

    cond do
      :done in options ->
        if choice in options and Card.land?(card.card) and length(view.hand) > 1,
          do: choice,
          else: :done

      choice in options ->
        choice

      true ->
        Enum.min_by(options, fn {:discard, id} -> Card.mana_value(object(view.hand, id).card) end)
    end
  end

  # "Distribute four +1/+1 counters among ... target player controls": its own.
  defp shares_counters?(view, id) do
    spell = Enum.find(view.stack, &(&1.id == id))
    i = spell && length(spell.targets)

    spell != nil and
      Enum.any?(Doppelgang.Object.effects(spell), fn
        {:distribute, :p1p1, _, {_, filters}} -> {:controller, {:target, i}} in filters
        _ -> false
      end)
  end

  defp burn_or_counter_target(view, options, context, _config) do
    target =
      case context.requirement do
        :player when context.spell != nil ->
          {:player,
           if(shares_counters?(view, context.spell), do: view.player, else: opponent(view))}

        :any ->
          # The spell being cast is on the stack now, not in hand: count it too.
          damage = casting_damage(view, context.spell)
          burn_target(view, damage, damage, :any)

        req when req == :spell or elem(req, 0) == :spell ->
          spell =
            Enum.find(view.stack, &(&1.controller != view.player and &1.id != context.spell))

          spell && {:spell, spell.id}

        req when req in [:opponent, :player] ->
          {:player, opponent(view)}

        # A card in its graveyard: the one that cost most.
        req
        when req == :creature_card_in_your_graveyard or
               elem(req, 0) == :card_in_your_graveyard ->
          graveyard = view.players[view.player].graveyard
          cards = for {:target, {:card, id}} <- options, do: object(graveyard, id)
          best = Enum.max_by(cards, &Card.mana_value(&1.card), fn -> nil end)
          best && {:card, best.id}

        requirement ->
          damage = casting_damage(view, context.spell)
          burn_target(view, damage, damage, requirement)
      end

    face = {:target, {:player, opponent(view)}}
    theirs = for {:target, {:permanent, id}} = t <- options, theirs?(view, id), do: {t, id}

    cond do
      {:target, target} in options ->
        {:target, target}

      face in options ->
        face

      theirs != [] ->
        theirs
        |> Enum.max_by(&Fight.value(view, object(view.battlefield, elem(&1, 1))))
        |> elem(0)

      true ->
        hd(options)
    end
  end

  ## Priority

  defp helps_nobody?(view, {:cast, id}),
    do: Spells.helps_nobody?(view, object(view.hand, id).card)

  defp helps_nobody?(_view, _option), do: false

  defp needs_sacrifice?(view, {:cast, id}) do
    card = object(view.hand, id).card
    Enum.any?(card.additional_costs, &match?({:sacrifice_a, _}, &1))
  end

  defp needs_sacrifice?(view, {:activate, id, i}) do
    # Its abilities now: an Equipment can give one (Leonin Bola).
    ability = Enum.at(Characteristics.abilities(view, object(view.battlefield, id)), i)
    Enum.any?(ability.cost, &match?({:sacrifice_a, _}, &1))
  end

  defp needs_sacrifice?(_view, _option), do: false

  # A creature that costs a creature to cast is worth it when it's worth much more than the
  # least valuable creature it has to give up.
  defp worth_a_creature?(view, {:cast, id}) do
    object = object(view.hand, id)

    cheapest =
      view
      |> creatures(view.player)
      |> Enum.map(&Fight.value(view, &1))
      |> Enum.min(fn -> nil end)

    Card.creature?(object.card) and cheapest != nil and
      Fight.value(view, object) >= cheapest + 2.5
  end

  defp worth_a_creature?(_view, _option), do: false

  defp fodder?(view) do
    mine = for o <- view.battlefield, o.controller == view.player, do: o.id
    Spells.fodder(view, mine) != nil
  end

  # Whether it has something it would give up for each sacrifice among these costs.
  defp fodder_for?(view, costs) do
    Enum.all?(costs, fn
      {:sacrifice_a, r} ->
        mine =
          for o <- view.battlefield,
              o.controller == view.player,
              Target.matches?(view, o, r, view.player),
              do: o.id

        Spells.fodder(view, mine) != nil

      _ ->
        true
    end)
  end

  # What top players do (`Doppelgang.Agents.Imitate`): in its own main phase the agent keeps
  # an instant back for the opponent's turn at the rate they do.
  defp held_back(view, options, %{imitate: imitate}) when imitate != nil do
    if Imitate.on?(imitate, :hold) and my_main_phase?(view) and not lethal?(view) do
      instants =
        for {:cast, id} <- options,
            object = object(view.hand, id),
            Card.instant?(object.card),
            not (:flash in object.card.keywords and Card.creature?(object.card)),
            do: id

      Enum.reject(options, fn
        {:cast, id} -> id in instants and Imitate.hold?(imitate, view, id, length(instants))
        _ -> false
      end)
    else
      options
    end
  end

  defp held_back(_view, options, _config), do: options

  # The margin a play must beat passing by, moved by how much of its mana the agent has spent
  # against what top players have by now.
  defp paced(view, options, %{imitate: imitate} = config) when imitate != nil do
    if Imitate.on?(imitate, :spend) and my_main_phase?(view) do
      lands = length(my_lands(view))

      castable =
        for {:cast, id} <- options,
            object = object(view.hand, id),
            not Card.land?(object.card),
            Card.mana_value(object.card) <= lands,
            do: id

      %{
        config
        | consider_margin: Imitate.margin(imitate, view, config.consider_margin, length(castable))
      }
    else
      config
    end
  end

  defp paced(_view, _options, config), do: config

  # The attackers top players would send: those the opponent can't block well and, up to their
  # share, the biggest of the others, unless the attack is lethal.
  defp trim_attack(view, plan, %{imitate: imitate}) when imitate != nil and plan != [] do
    all = for id <- can_attack(view), do: object(view.battlefield, id)
    blockers = for c <- creatures(view, opponent(view)), not c.tapped, do: c

    if Imitate.on?(imitate, :attack) and not lethal_attack?(view, all, blockers) do
      keep = Imitate.attackers(imitate, view, length(all))

      if keep >= length(plan) do
        plan
      else
        # Attackers they can't stop well always go; the rest, the biggest first, make up the share.
        {safe, risky} =
          plan
          |> Enum.map(&object(view.battlefield, &1))
          |> Enum.split_with(&(best_block(view, &1, blockers) == nil))

        risky = Enum.sort_by(risky, &(-Characteristics.power(view, &1)))
        Enum.map(safe ++ Enum.take(risky, max(keep - length(safe), 0)), & &1.id)
      end
    else
      plan
    end
  end

  defp trim_attack(_view, plan, _config), do: plan

  # What it would do with `options`, unless resolving that spell or ability (with the
  # triggers it sets off on either side) ends the game against it: then the next best by the
  # plain rules (never the lookahead again), up to two more times, and passing if all lose.
  defp survive(view, options, config) do
    choice = usual(view, options, config)

    if check_resolution?(view, choice, config) do
      plain = %{config | consider: false, learn: false}
      survive_plain(view, List.delete(options, choice), plain, choice, 2)
    else
      choice
    end
  end

  defp usual(view, options, config),
    do: Tactics.priority(view, options, config) || rules_priority(view, options, config)

  defp survive_plain(view, options, plain, choice, tries) do
    cond do
      not Consider.self_lethal?(view, choice, plain) ->
        choice

      tries == 0 ->
        :pass

      true ->
        options = List.delete(options, choice)

        case rules_priority(view, options, plain) do
          :pass ->
            :pass

          next ->
            if resolves_now?(next),
              do: survive_plain(view, options, plain, next, tries - 1),
              else: next
        end
    end
  end

  # Only where it can matter: an action that resolves now, with us within reach of damage and
  # some permanent on the table that triggers.
  defp check_resolution?(view, choice, config) do
    Tactics.on?(config, :resolve) and resolves_now?(choice) and
      view.players[view.player].life <= 10 and
      Enum.any?(view.battlefield, &(&1.card.triggers != []))
  end

  defp resolves_now?({:cast, _}), do: true
  defp resolves_now?({:cast_with, _, _}), do: true
  defp resolves_now?({:activate, _, _}), do: true
  defp resolves_now?(_), do: false

  defp priority(view, options, config) do
    options = Plan.filter(view, options, config)

    land_to_play(view, options) || fetch_to_crack(view, options, config) ||
      search_to_activate(view, options, config) || cycling_to_activate(view, options) ||
      counter_to_cast(view, options, config) ||
      burn_to_cast(view, options, config) || discard_to_cast(view, options, config) ||
      mutate_to_cast(view, options) || creature_to_cast(view, options) ||
      Spells.loyalty_to_activate(view, options) ||
      (config.spells && Spells.to_cast(view, options)) ||
      (config.spells && Spells.to_activate(view, options)) ||
      graveyard_to_activate(view, options) || special_to_take(view, options) ||
      companion_to_take(view, options) || ready_to_activate(view, options, config) ||
      Consider.play(view, options, paced(view, options, config)) ||
      (config.leftovers && Leftovers.to_cast(view, options, config)) ||
      (config.spells && Outcome.play(view, options, config)) || :pass
  end

  # 702.122, 702.171: an ability that readies its own permanent for combat (crew, saddle, a land or artifact that
  # becomes a creature for the turn), at the last moment before the attack or the blocks it could join
  # (`Ready.window/2`): when the permanent is then in the attack or among the blocks these rules would make, and
  # either none of the creatures tapped for it was, or more power attacks (less damage comes through) than without.
  defp ready_to_activate(view, options, config) do
    Enum.find(Ready.window(view, options), fn option ->
      {source, ability} = Ready.ability(view, option)
      paid = for o <- Ready.payers(view, source, ability), do: o.id
      payable? = paid != [] or not Enum.any?(ability.cost, &match?({:crew, _}, &1))

      case payable? && Ready.imagine(view, source, ability) do
        %{} = ready when view.active == view.player ->
          now = attack_plan(view, config)
          then = attack_plan(ready, config)

          source.id in then and
            (not Enum.any?(paid, &(&1 in now)) or
               attack_power(ready, then) > attack_power(view, now))

        %{} = ready ->
          attackers = for id <- view.attackers, o = object(view.battlefield, id), do: o
          now = block_plan(view, config)
          then = block_plan(ready, config)

          Enum.any?(then, fn {b, _} -> b == source.id end) and
            (not Enum.any?(now, fn {b, _} -> b in paid end) or
               damage_taken(ready, attackers, then) < damage_taken(view, attackers, now))

        _ ->
          false
      end
    end)
  end

  defp attack_power(view, ids) do
    for id <- ids, o = object(view.battlefield, id), reduce: 0 do
      sum -> sum + max(Characteristics.power(view, o) || 0, 0)
    end
  end

  # A Room's locked door, or a face-down creature that's better face up: in its second main phase,
  # with nothing better to do with the mana.
  defp special_to_take(view, options) do
    if view.active == view.player and view.step == :main2,
      do: Enum.find(options, &(elem_of(&1) in [:unlock_door, :turn_face_up]))
  end

  defp elem_of(option) when is_tuple(option), do: elem(option, 0)
  defp elem_of(option), do: option

  # An ability that works from the graveyard: one usable only as a sorcery in its second
  # main phase, with nothing else to do; any other at the end of the opponent's turn.
  defp graveyard_to_activate(view, options) do
    Enum.find(options, fn
      {:activate_in_graveyard, id, i} ->
        card = object(view.players[view.player].graveyard, id)
        ability = Enum.at(Doppelgang.Activation.graveyard_abilities(view, view.player, card), i)

        if Map.get(ability, :sorcery, false),
          do: view.active == view.player and view.step == :main2,
          else: their_end_step?(view)

      _ ->
        false
    end)
  end

  # Its companion, with mana it has no other use for: nothing better came up, the hand has room
  # for one more, and every instant it could cast now it still can after. In the second main
  # phase, or the first if it can cast it too. Otherwise the lookahead weighs it
  # (`Consider.play/3`).
  defp companion_to_take(view, options) do
    with {:take_companion, _} = take <- Enum.find(options, &match?({:take_companion, _}, &1)),
         [%{card: card}] <- view.players[view.player].companion,
         true <- length(view.hand) < 7,
         left = mana_open(view, view.player) - Enum.sum(Companion.cost()),
         true <- view.step == :main2 or left >= Card.mana_value(card),
         false <- Enum.any?(view.hand, &instant_lost?(&1.card, options, &1.id, left)) do
      take
    else
      _ -> nil
    end
  end

  defp instant_lost?(card, options, id, left),
    do:
      (Card.instant?(card) or :flash in card.keywords) and {:cast, id} in options and
        Card.mana_value(card) > left

  # A land that enters tapped goes down on a turn its mana isn't wanted (no spell in hand
  # costs exactly one more than it can make now), an untapped one on a turn it is; then the
  # land whose colours the hand needs most. A bounceland only with another land to return.
  # A modal double-faced card's land face only with no other land to play.
  # A land from outside the hand (the top of the library, exile, the graveyard) first: it
  # leaves the cards in hand for later.
  defp land_to_play(view, options) do
    elsewhere =
      for {kind, id} <- options,
          kind in [:play_library_land, :play_exiled_land, :play_graveyard_land],
          do: {kind, id}

    if elsewhere != [],
      do: hd(elsewhere),
      else: land_from_hand(view, options) || land_back_elsewhere(view, options)
  end

  # A land face of a card outside the hand, when there's no other land to play.
  defp land_back_elsewhere(view, options) do
    Enum.find(options, fn
      {:play_land_back, id} -> object(view.hand, id) == nil
      _ -> false
    end)
  end

  defp land_from_hand(view, options) do
    lands =
      for {:play_land, id} <- options,
          land = object(view.hand, id),
          not bounceland?(land.card) or my_lands(view) != [],
          do: {:play_land, land}

    lands =
      if lands == [],
        do:
          for(
            {:play_land_back, id} <- options,
            o = object(view.hand, id),
            o != nil,
            do: {:play_land_back, %{o | card: Card.get(o.card.modal_face)}}
          ),
        else: lands

    if lands != [] do
      deficit = colour_deficit(view)

      mana =
        view |> my_lands() |> Enum.reject(& &1.tapped) |> Enum.map(&mana_made/1) |> Enum.sum()

      wanted? =
        Enum.any?(view.hand, &(not Card.land?(&1.card) and Card.mana_value(&1.card) == mana + 1))

      {kind, land} =
        Enum.max_by(lands, fn {_, land} ->
          tempo =
            cond do
              not State.enters_tapped?(view, view.player, land.card) -> 1
              wanted? -> 0
              true -> 2
            end

          need = land |> colours() |> Enum.map(&Map.get(deficit, &1, 0)) |> Enum.max(fn -> 0 end)
          {tempo, need}
        end)

      {kind, land.id}
    end
  end

  # The most mana one of its abilities makes.
  defp mana_made(land) do
    for(%{kind: :mana, add: add} <- Card.abilities(land.card), do: Enum.sum(Map.values(add)))
    |> Enum.max(fn -> 0 end)
  end

  defp bounceland?(card),
    do:
      Enum.any?(card.triggers, fn t ->
        Enum.any?(t.effects, &match?({:return_chosen, {:permanent, [{:types, [:land]} | _]}}, &1))
      end)

  # How many more sources of each colour the hand wants: enough for two of each spell.
  defp colour_deficit(view) do
    sources = my_lands(view) |> Enum.flat_map(&colours/1) |> Enum.frequencies()

    Map.new(colours_needed(view), fn {colour, n} -> {colour, n - Map.get(sources, colour, 0)} end)
  end

  # The coloured symbols of the hand's spells, of two at most of each.
  defp colours_needed(view) do
    view.hand
    |> Enum.reject(&Card.land?(&1.card))
    |> Enum.group_by(& &1.card.name)
    |> Enum.flat_map(fn {_, copies} ->
      copies |> Enum.take(2) |> Enum.flat_map(&Card.coloured_symbols(&1.card))
    end)
    |> Enum.frequencies()
  end

  # A fetch land is cracked at once: it thins the library before the next draw and its
  # mana is ready whenever it's wanted. Not for the last point of life (119.4 lets a player
  # pay it, and then they lose), nor with nothing left in the library to find.
  defp fetch_to_crack(view, options, config) do
    Enum.find(options, fn
      {:activate, id, i} ->
        source = object(view.battlefield, id)
        ability = source && Enum.at(Characteristics.abilities(view, source), i)

        case ability do
          %{kind: :activated, effects: [{:search_land, filter, :battlefield}]} ->
            view.players[view.player].life > 1 and findable?(view, filter, config)

          _ ->
            false
        end

      _ ->
        false
    end)
  end

  # A search for a land that enters tapped (a landscape, Sakura-Tribe Elder): at the end of
  # their turn, when its mana or its body is no longer wanted; a creature also as it blocks,
  # since the blocked attacker stays blocked (509.1h).
  defp search_to_activate(view, options, config) do
    Enum.find(options, fn
      {:activate, id, i} ->
        source = object(view.battlefield, id)

        case source && Enum.at(Characteristics.abilities(view, source), i) do
          %{kind: :activated, effects: [{:search_land, filter, :battlefield_tapped}]} ->
            blocking? = Enum.any?(view.blocks, fn {b, _} -> b == id end)

            (their_end_step?(view) or blocking?) and findable?(view, filter, config)

          _ ->
            false
        end

      _ ->
        false
    end)
  end

  # Cycling: landcycling for a land drop it has no land for, while it has fewer than six
  # lands; otherwise at the end of their turn, a land once it has five lands and a spell it
  # can't cast within two more land drops.
  defp cycling_to_activate(view, options) do
    lands = length(my_lands(view))

    Enum.find(options, fn
      {:activate_in_hand, id, i} ->
        card = object(view.hand, id).card

        case Enum.at(Characteristics.hand_abilities(view, object(view.hand, id)), i).effects do
          [{:search_land, _, :hand}] ->
            my_main_phase?(view) and view.lands_played == 0 and lands < 6 and
              not Enum.any?(view.hand, &Card.land?(&1.card))

          _ ->
            their_end_step?(view) and
              if(Card.land?(card), do: lands >= 5, else: Card.mana_value(card) > lands + 2)
        end

      _ ->
        false
    end)
  end

  defp their_end_step?(view),
    do: view.active != view.player and view.step == :end and view.stack == []

  defp my_main_phase?(view),
    do: view.active == view.player and view.step in [:main1, :main2] and view.stack == []

  # Whether its library still holds a land the search allows: its decklist less what's
  # been seen and what's in its hand. Without the decklist it assumes so.
  defp findable?(_view, _filter, %{deck: nil}), do: true

  defp findable?(view, %{types: types, basic: basic?}, config) do
    in_hand = view.hand |> Enum.map(& &1.card.name) |> Enum.frequencies()

    view
    |> Knowledge.unseen(view.player, config.deck)
    |> Enum.any?(fn {name, n} ->
      card = Card.get(name)

      n > Map.get(in_hand, name, 0) and Card.land?(card) and
        (types == :any or Enum.any?(card.subtypes, &(&1 in types))) and
        (not basic? or :basic in card.supertypes)
    end)
  end

  # A soft counter ("unless its controller pays {3}") only when they couldn't pay.
  defp counter_to_cast(view, options, config) do
    with [top | _] <- view.stack,
         true <- top.controller != view.player and top.ability == nil,
         true <- threat?(view, top, config),
         id when id != nil <-
           castable(view, options, :counter, &sticks?(view, top, &1)) ||
             counter_creature(view, options) do
      {:cast, id}
    else
      _ -> nil
    end
  end

  # A creature with flash whose enters trigger counters a spell is cast in response to one.
  defp counter_creature(view, options) do
    Enum.find_value(options, fn
      {:cast, id} ->
        card = object(view.hand, id).card

        if Card.creature?(card) and :flash in card.keywords and
             Enum.any?(card.triggers, fn
               %{when: {:enters, :self, _}, effects: effects} ->
                 Enum.any?(effects, &counters?/1)

               _ ->
                 false
             end),
           do: id

      _ ->
        nil
    end)
  end

  defp counters?({:counter, _}), do: true
  defp counters?({:counter, _, _}), do: true
  defp counters?({:may, _, effects, _, _}), do: Enum.any?(effects, &counters?/1)
  defp counters?(_), do: false

  defp sticks?(view, spell, card) do
    case Enum.find_value(card.spell.effects, &unless_pays/1) do
      nil ->
        true

      cost ->
        mana_open(view, spell.controller) < unless_cost_size(cost)
    end
  end

  defp unless_pays({:counter_unless_pays, cost, _}), do: cost
  defp unless_pays({:counter_unless_pays, cost, _, _}), do: cost
  defp unless_pays(_), do: nil

  # The mana a soft counter asks for; one that depends on the board (per artifact, equal to
  # a power) is taken as two, a typical amount.
  defp unless_cost_size(cost) when is_list(cost),
    do: Enum.sum(for x <- cost, do: if(is_integer(x), do: x, else: 1))

  defp unless_cost_size({:for_each, mana, n}) when is_integer(n), do: length(mana) * n
  defp unless_cost_size(_cost), do: 2

  # What it takes to be rid of a planeswalker (its loyalty) or a creature.
  defp left(view, o) do
    if Characteristics.creature?(view, o),
      do: Characteristics.toughness(view, o) - o.damage,
      else: Map.get(o.counters, :loyalty, 0)
  end

  defp spare_mana?(view, cost) do
    cheapest =
      for(o <- view.hand, not Card.land?(o.card), do: Card.mana_value(o.card))
      |> Enum.min(fn -> 0 end)

    size = if is_list(cost), do: length(cost), else: unless_cost_size(cost)
    mana_open(view, view.player) - size >= cheapest
  end

  # Mana a player could still make: their pool and their untapped mana sources.
  defp mana_open(view, p) do
    pool = view.players[p].mana |> Map.values() |> Enum.sum()

    sources =
      Enum.count(view.battlefield, fn o ->
        o.controller == p and not o.tapped and
          Enum.any?(Card.abilities(o.card), &(&1.kind == :mana))
      end)

    pool + sources
  end

  defp threat?(view, spell, config) do
    me = view.player
    mine = for s <- view.stack, s.controller == me, do: {:spell, s.id}
    my_creatures = for c <- creatures(view, me), do: {:permanent, c.id}
    counters = count(view.hand, :counter)

    targets_mine? = Enum.any?(spell.targets, &(&1 in mine))

    case Card.role(spell.card) do
      _ when targets_mine? ->
        true

      :burn ->
        damage =
          for {:damage, n, i} <- Object.effects(spell),
              is_integer(n) and is_integer(i) and Enum.at(spell.targets, i) == {:player, me},
              reduce: 0,
              do: (total -> total + n)

        at_my_creature? = Enum.any?(spell.targets, &(&1 in my_creatures))

        (damage > 0 and (view.players[me].life - damage <= config.counter_at or counters >= 2)) or
          (at_my_creature? and counters >= 2)

      :creature ->
        counters >= 2 or length(creatures(view, opponent(view))) >= length(my_creatures)

      :discard ->
        # Something other than the counter spell answering it that the discard could take.
        others = Enum.count(view.hand, &(not Card.creature?(&1.card) and not Card.land?(&1.card)))
        counters >= 2 or others >= 2

      :removal ->
        valuable =
          for {:permanent, id} <- spell.targets,
              c = Enum.find(creatures(view, me), &(&1.id == id)),
              do: Fight.value(view, c)

        Enum.any?(valuable, &(&1 >= 3.0)) or (valuable != [] and counters >= 2)

      role when role in [:pump, :tokens, :draw, :tap] ->
        counters >= 2

      _ ->
        false
    end
  end

  # The chance the opponent holds a counter spell, by card counting. Without their
  # decklist (or with `counting: false`) it assumes they do.
  defp counter_risk(view, config) do
    if knows_deck?(config),
      do:
        Knowledge.chance_in_hand(
          view,
          opponent(view),
          config.opponent_deck,
          &(Card.role(&1) == :counter)
        ),
      else: 1.0
  end

  defp knows_deck?(config), do: config.counting and config.opponent_deck != nil

  # Lethal at their face, else the best of their creatures `damage` would kill (an attacking
  # one first), else their face. `casting` is burn already on its way (cast but still
  # being targeted). Only what `requirement` allows: burn that can't hit players never
  # goes face, and filtered burn ("nonwhite creature") only at creatures it may target.
  # Nil if there's nothing for it.
  defp burn_target(view, damage, casting, requirement) do
    opponent = opponent(view)

    face? =
      requirement in [:any, :player, :opponent] or
        match?({:any_of, [who, _]} when who in [:player, :opponent], requirement)

    killable =
      for c <- creatures(view, opponent),
          requirement not in [:player, :opponent],
          Target.creature?(view, c, requirement, view.player, nil),
          not Characteristics.has?(view, c, :indestructible),
          Characteristics.toughness(view, c) - c.damage <= damage,
          do: c

    # 120.3c: a planeswalker whose loyalty the burn takes all of.
    walkers =
      for id <- Combat.planeswalkers(view, opponent),
          w = object(view.battlefield, id),
          not Characteristics.creature?(view, w),
          Target.matches?(view, w, requirement, view.player),
          Map.get(w.counters, :loyalty, 0) <= damage,
          do: w

    killable = killable ++ walkers

    cond do
      face? and lethal?(view, casting) ->
        {:player, opponent}

      killable != [] ->
        best =
          Enum.max_by(killable, fn c ->
            {if(c.id in view.attackers, do: 1, else: 0), Fight.value(view, c)}
          end)

        {:permanent, best.id}

      face? ->
        {:player, opponent}

      true ->
        nil
    end
  end

  # Burn at the face is worth a card only when it helps win soon: it's lethal, or their
  # life is within reach of the burn in hand plus its creatures' attack, or their deck has
  # little left that's worth burning instead.
  defp face_worthwhile?(view, config) do
    power =
      view
      |> creatures(view.player)
      |> Enum.map(&max(Characteristics.power(view, &1), 0))
      |> Enum.sum()

    lethal?(view) or view.players[opponent(view)].life <= burn_potential(view) + power or
      few_targets?(view, config)
  end

  # Fewer than one card in seven of what they haven't shown is a creature.
  defp few_targets?(_view, %{opponent_deck: nil}), do: false

  defp few_targets?(view, config) do
    unseen = Knowledge.unseen(view, opponent(view), config.opponent_deck)
    total = unseen |> Map.values() |> Enum.sum()

    creatures =
      for {name, n} <- unseen, Card.creature?(Card.get(name)), reduce: 0, do: (sum -> sum + n)

    total == 0 or creatures / total < 1 / 7
  end

  # Lethal if the burn in hand that the mana available can pay for, plus `casting` (damage
  # already on its way), is at least their life.
  defp lethal?(view, casting \\ 0) do
    view.players[opponent(view)].life <= burn_potential(view) + casting
  end

  defp burn_potential(view) do
    mana = Enum.count(my_lands(view), &(not &1.tapped)) + Enum.sum(Map.values(view.mana))

    view.hand
    |> Enum.filter(&(Card.role(&1.card) == :burn))
    |> Enum.map(fn o ->
      kicked? = can_kick?(view, o.card) and damage(o.card, true) > damage(o.card)
      cost = Card.mana_value(o.card) + if(kicked?, do: kicker_cost(o.card), else: 0)
      {damage(o.card, kicked?), cost, Card.coloured_symbols(o.card)}
    end)
    |> Enum.sort_by(fn {d, cost, _} -> -d / max(cost, 1) end)
    |> Enum.reduce({0, mana, available(view, view.player, :R)}, fn {d, cost, colours},
                                                                   {total, mana, red} ->
      reds = Enum.count(colours, &(&1 == :R))

      if cost <= mana and reds <= red,
        do: {total + d, mana - cost, red - reds},
        else: {total, mana, red}
    end)
    |> elem(0)
  end

  # Damage it deals, kicked or not; energy-paid damage (Galvanic Discharge) counts the energy
  # it gives. A kicker's "if it was kicked, it deals 4 instead" is told by `kicked?`.
  defp damage(card, kicked? \\ false) do
    effects = branches(card.spell.effects, kicked?)

    fixed =
      for {:damage, n, to} <- effects, is_integer(n), to != :you, reduce: 0, do: (s -> s + n)

    if Enum.any?(effects, &match?({:pay_any_energy, {:damage, :paid, _}}, &1)),
      do: fixed + Enum.sum(for {:get_energy, n, _} <- effects, do: n),
      else: fixed
  end

  # The effects that apply: the branch of "if it was kicked" (or "if its additional cost was
  # paid") that holds.
  defp branches(effects, kicked?) do
    Enum.flat_map(effects, fn
      {:if, how, yes, no} when how in [:kicked, {:paid, :additional}] ->
        branches(if(kicked?, do: yes, else: no), kicked?)

      effect ->
        [effect]
    end)
  end

  defp kicker_cost(card),
    do: Enum.sum(for c <- card.kicker, do: if(is_integer(c), do: c, else: 1))

  # Whether the mana it has now pays for the card and its kicker.
  defp can_kick?(view, card) do
    card.kicker != nil and
      mana_available(view) >= Card.mana_value(card) + kicker_cost(card)
  end

  # What an artifact that isn't a creature is worth to it: a token little, else its cost.
  defp spare_value(%{token: true}), do: 0.5
  defp spare_value(o), do: 1.0 + Card.mana_value(o.card)

  defp mana_available(view),
    do: Enum.count(my_lands(view), &(not &1.tapped)) + Enum.sum(Map.values(view.mana))

  defp casting_damage(view, spell_id) do
    case Enum.find(view.stack, &(&1.id == spell_id)) do
      %{card: %{spell: %{}} = card} = spell ->
        paid? = Map.get(Map.get(spell, :paid, %{}), :additional, 0) > 0
        damage(card, Map.get(spell, :kicked, false) or paid?)

      _ ->
        0
    end
  end

  # How to cast a burn spell now: kicked or not, at what, for how much. The cheaper way
  # when it does what's wanted (kills the best creature in reach, or is lethal); kicked when
  # that gets a creature the plain burn can't, or one worth much more.
  defp burn_mode(view, card, kickable?) do
    requirement = List.first(Card.targets(card))
    plain = damage(card)

    aim = fn damage ->
      cond do
        requirement != nil -> burn_target(view, damage, 0, requirement)
        damage > 0 and hits_players?(card) -> {:player, opponent(view)}
        true -> nil
      end
    end

    target = aim.(plain)

    kicked =
      if kickable? and damage(card, true) > plain,
        do: {aim.(damage(card, true)), damage(card, true)}

    case {target, kicked} do
      {_, {{:permanent, k} = t, d}} ->
        better =
          case target do
            {:permanent, p} -> worth(view, k) > worth(view, p) + 2.0
            _ -> true
          end

        if better, do: {:kick, t, d}, else: {:no_kick, target, plain}

      _ ->
        {:no_kick, target, plain}
    end
  end

  # Whether the unkicked burn does what's wanted: kills a creature (not one much worse than
  # what the kicked burn would) or is lethal.
  defp plain_burn_enough?(view, card) do
    case burn_mode(view, card, true) do
      {:no_kick, {:permanent, _}, _} -> true
      {:no_kick, {:player, _}, damage} -> lethal?(view, damage)
      _ -> false
    end
  end

  defp worth(view, id), do: Fight.value(view, object(view.battlefield, id))

  defp hits_players?(card),
    do:
      Enum.any?(
        card.spell.effects,
        &match?({:damage, _, to} when to in [:each_opponent, :each_player], &1)
      )

  # Of the burn it could cast, the cheapest that kills a creature worth burning now, else
  # the biggest at the face if that's worth it now.
  defp burn_to_cast(view, options, config) do
    on_top_of_mine? = match?([%{controller: c} | _] when c == view.player, view.stack)

    burns =
      for {:cast, id} <- options,
          card = object(view.hand, id).card,
          Card.role(card) == :burn,
          do: {id, card}

    if burns != [] and not on_top_of_mine? do
      opponent = opponent(view)

      risk =
        if available_untapped(view, opponent, :U) >= 2, do: counter_risk(view, config), else: 0.0

      their_end_step? = view.active == opponent and view.step == :end

      choices =
        for {id, card} <- burns do
          {_, target, damage} = burn_mode(view, card, can_kick?(view, card))

          cast? =
            case target do
              {:permanent, creature} ->
                attacking? = view.active == opponent and creature in view.attackers

                worth(view, creature) >= 2.5 and (attacking? or their_end_step? or risk == 0.0)

              nil ->
                false

              {:player, _} ->
                face_worthwhile?(view, config) and
                  cond do
                    lethal?(view) or risk == 0.0 -> true
                    their_end_step? -> risk <= config.end_step_risk
                    true -> risk <= config.bolt_risk
                  end
            end

          {id, target, damage, cast?}
        end
        |> Enum.filter(&elem(&1, 3))

      at_creature = for {id, {:permanent, _}, damage, _} <- choices, do: {id, damage}
      at_face = for {id, {:player, _}, damage, _} <- choices, do: {id, damage}

      cond do
        at_creature != [] -> {:cast, at_creature |> Enum.min_by(&elem(&1, 1)) |> elem(0)}
        at_face != [] -> {:cast, at_face |> Enum.max_by(&elem(&1, 1)) |> elem(0)}
        true -> nil
      end
    end
  end

  defp discard_to_cast(view, options, config) do
    id = castable(view, options, :discard)
    opponent = opponent(view)

    if id && view.step == :main1 && view.players[opponent].hand > 0 do
      chance =
        if knows_deck?(config),
          do:
            Knowledge.chance_in_hand(view, opponent, config.opponent_deck, fn card ->
              not Card.creature?(card) and not Card.land?(card)
            end),
          else: 1.0

      if chance >= 0.25, do: {:cast, id}
    end
  end

  # Creatures go down before combat only if none of its creatures could attack.
  # The most expensive creature it can cast. Haste creatures before combat, so they can
  # attack; others before combat only if nothing could attack anyway (no information
  # given away), otherwise after. Creatures with flash wait for the opponent's end step.
  defp creature_to_cast(view, options) do
    creatures =
      for {:cast, id} <- options,
          card = object(view.hand, id).card,
          Card.creature?(card),
          do: {id, card}

    mine? = view.active == view.player
    their_end_step? = not mine? and view.step == :end and view.stack == []

    choice =
      creatures
      |> Enum.reject(fn {_, card} -> Spells.backfires?(view, card) end)
      |> Enum.filter(fn {_, card} ->
        cond do
          :flash in card.keywords -> their_end_step?
          not mine? -> false
          :haste in card.keywords -> view.step in [:main1, :main2]
          true -> view.step == :main2 or (view.step == :main1 and can_attack(view) == [])
        end
      end)
      |> Enum.max_by(fn {_, card} -> Card.mana_value(card) end, fn -> nil end)

    if choice, do: {:cast, elem(choice, 0)}
  end

  # 702.140a: mutating puts the creature's abilities on one already there, which is the
  # same object (721.2): worth it before attacking with one that can attack now; any other
  # time the creature is cast on its own.
  defp mutate_to_cast(view, options) do
    if view.active == view.player and view.step == :main1 and view.stack == [] do
      Enum.find(options, fn
        {:cast_with, _id, :mutate} -> mutate_targets(view) |> Enum.any?(&(not &1.summoning_sick))
        _ -> false
      end)
    end
  end

  # The creatures it could mutate onto: non-Human creatures it owns and controls.
  defp mutate_targets(view) do
    for o <- view.battlefield,
        o.controller == view.player and o.owner == view.player,
        Characteristics.creature?(view, o),
        :human not in o.card.subtypes,
        do: o
  end

  # The creature that makes the best one now: one that can attack this turn, then the
  # biggest, its power counting double if none of the opponent's creatures could block it.
  defp mutate_target(view, options) do
    blockers = State.creatures(view, opponent(view))

    Enum.max_by(options, fn
      {:target, {:permanent, id}} ->
        o = object(view.battlefield, id)
        power = Characteristics.power(view, o)
        evasive = if Enum.any?(blockers, &Combat.can_block?(view, &1, o)), do: 0, else: power
        {not o.summoning_sick, power + evasive + Characteristics.toughness(view, o)}

      _ ->
        {false, -1}
    end)
  end

  defp castable(view, options, role, ok? \\ fn _ -> true end) do
    Enum.find_value(options, fn
      {:cast, id} ->
        card = object(view.hand, id).card
        if Card.role(card) == role and ok?.(card), do: id

      _ ->
        nil
    end)
  end

  ## Combat

  # Attacks with each creature that the opponent can't block profitably, or that's worth
  # trading when it's winning the race, keeping back enough blockers to survive their
  # attack next turn. With an attack that's lethal however they block, attacks with all.
  defp attack_plan(view, config) do
    me = view.player
    opponent = opponent(view)
    attackers = for id <- can_attack(view), do: object(view.battlefield, id)
    blockers = for c <- creatures(view, opponent), not c.tapped, do: c

    cond do
      attackers == [] ->
        []

      lethal_attack?(view, attackers, blockers) ->
        Enum.map(attackers, & &1.id)

      true ->
        racing? = race(view, me) < race(view, opponent) + config.race_margin
        punished? = punishes_tapped?(view, opponent) and not racing?

        attackers
        |> Enum.reject(&taps_for_more?(&1))
        |> Enum.reject(&(punished? and not Characteristics.has?(view, &1, :vigilance)))
        |> Enum.filter(&good_attack?(view, &1, blockers, racing?, config))
        |> keep_defenders(view, config.home_margin)
        |> Tactics.guard_walker(view, config)
        |> Enum.map(& &1.id)
    end
  end

  # An attacker the usual rules would not hold home for its own ability or a punisher of tapped creatures.
  defp may_attack?(view, creature) do
    not taps_for_more?(creature) and
      not (punishes_tapped?(view, opponent(view)) and
             not Characteristics.has?(view, creature, :vigilance))
  end

  # 506.3: what each attacker attacks. Unless the attack could be lethal to the player, the
  # opponent's planeswalkers are attacked by just enough of them to take all their loyalty,
  # the cheapest first (a planeswalker it can't finish off isn't worth the damage). An
  # attacker aimed at a planeswalker is `{id, planeswalker_id}` in the plan.
  defp aim(view, plan) do
    opponent = opponent(view)
    attackers = for id <- plan, do: object(view.battlefield, id)
    power = fn c -> max(Characteristics.power(view, c), 0) end

    walkers =
      view
      |> Combat.planeswalkers(opponent)
      |> Enum.map(&object(view.battlefield, &1))
      |> Enum.sort_by(&Map.get(&1.counters, :loyalty, 0))

    if walkers == [] or Enum.sum(Enum.map(attackers, power)) >= view.players[opponent].life do
      plan
    else
      {aimed, _left} =
        Enum.reduce(walkers, {%{}, Enum.sort_by(attackers, power)}, fn w, {aimed, left} ->
          case finishers(left, Map.get(w.counters, :loyalty, 0), power) do
            nil -> {aimed, left}
            used -> {Map.merge(aimed, Map.new(used, &{&1.id, w.id})), left -- used}
          end
        end)

      for id <- plan, do: if(Map.has_key?(aimed, id), do: {id, aimed[id]}, else: id)
    end
  end

  # The fewest of `attackers` (sorted by power) that take `loyalty`: the smallest one that
  # does alone, else the biggest together; nil if they can't.
  defp finishers(attackers, loyalty, power) do
    case Enum.find(attackers, &(power.(&1) >= loyalty)) do
      %{} = one ->
        [one]

      nil ->
        {used, total} =
          attackers
          |> Enum.reverse()
          |> Enum.reduce_while({[], 0}, fn c, {used, total} ->
            if total >= loyalty,
              do: {:halt, {used, total}},
              else: {:cont, {[c | used], total + power.(c)}}
          end)

        if total >= loyalty and total > 0, do: used
    end
  end

  # A creature whose {T} ability (other than mana) is worth more than its attack, like a
  # pinger or Royal Assassin: it stays home to use it.
  defp taps_for_more?(creature) do
    Enum.any?(Card.abilities(creature.card), &match?(%{kind: :activated, cost: [:tap | _]}, &1))
  end

  # They have something that destroys tapped creatures (Royal Assassin): an attacker that
  # taps will still be tapped on their turn.
  defp punishes_tapped?(view, p) do
    view
    |> creatures(p)
    |> Enum.any?(fn c ->
      Enum.any?(
        Card.abilities(c.card),
        &match?(%{kind: :activated, targets: [{:creature, [:tapped]}]}, &1)
      )
    end)
  end

  # Turns each player needs to kill the other with the creatures they have now.
  defp race(view, p) do
    power =
      view |> creatures(p) |> Enum.map(&max(Characteristics.power(view, &1), 0)) |> Enum.sum()

    life = view.players[opponent_of(view, p)].life
    if power == 0, do: 99, else: ceil(life / power)
  end

  # Their best block against `attacker`, judged from their side: what they kill less what
  # they lose. Nil if they'd rather not block.
  defp best_block(view, attacker, blockers) do
    candidates =
      for b <- blockers, Combat.can_block?(view, b, attacker), do: [b]

    pairs =
      for [b1] <- candidates, [b2] <- candidates, b1.id < b2.id, do: [b1, b2]

    options =
      if Characteristics.has?(view, attacker, :menace), do: pairs, else: candidates ++ pairs

    options
    |> Enum.map(fn bs ->
      outcome = Fight.resolve(view, attacker, bs)

      lost =
        for b <- bs, b.id in outcome.dead, reduce: 0.0, do: (sum -> sum + Fight.value(view, b))

      gained = if outcome.attacker_dies, do: Fight.value(view, attacker), else: 0.0
      # A second blocker is only worth adding if it changes the result.
      {gained - lost - 0.1 * length(bs), outcome}
    end)
    |> Enum.filter(fn {gain, _} -> gain > 0 end)
    |> Enum.max_by(&elem(&1, 0), fn -> nil end)
  end

  defp good_attack?(view, attacker, blockers, racing?, config) do
    case best_block(view, attacker, blockers) do
      nil ->
        true

      {_gain, outcome} ->
        # They block well. Attack anyway only if it's a trade and the race favours us (or
        # the trade costs at most `trade_slack:` more than it takes).
        (racing? or trade_value(view, attacker, outcome) <= config.trade_slack) and
          outcome.attacker_dies and outcome.dead != []
    end
  end

  # Drops attackers (the best blockers first) until what the opponent could swing back with
  # next turn, against our remaining untapped creatures, isn't lethal.
  defp keep_defenders(attackers, view, home_margin) do
    me = view.player
    life = view.players[me].life + home_margin

    theirs =
      for c <- creatures(view, opponent(view)),
          not Characteristics.has?(view, c, :defender),
          do: c

    mine = creatures(view, me)

    attackers
    |> Enum.sort_by(&Fight.value(view, &1))
    |> Enum.reduce_while(attackers, fn _, attacking ->
      home = for c <- mine, c not in attacking or Characteristics.has?(view, c, :vigilance), do: c

      if crack_back(view, theirs, home) < life do
        {:halt, attacking}
      else
        best_blocker = Enum.max_by(attacking, &Fight.value(view, &1), fn -> nil end)
        {:cont, List.delete(attacking, best_blocker)}
      end
    end)
    |> then(fn attacking ->
      home = for c <- mine, c not in attacking or Characteristics.has?(view, c, :vigilance), do: c
      if crack_back(view, theirs, home) < life, do: attacking, else: []
    end)
  end

  # What an attack with `ids` is charged for the swing back it leaves open (`swing_cost:`, in chances of winning on
  # the scale options are compared on, default 0.1; 0 charges nothing). The rules keep creatures home against what
  # the opponent's creatures on the table can do (`keep_defenders/3`), and the lookahead imagines the swing back
  # on a few guesses of their hand. Neither counts all that can come back: here it is what is on the table with
  # what their attack triggers add, and what one card could add with the mana they will have, a creature with
  # haste or a pump spell. The whole cost when that kills for sure, the chance that they hold the card when it
  # takes the card, and only as far as staying home would not leave the same: a cost, so an attack worth the risk
  # is still made.
  defp swing_cost(view, %{swing_cost: full} = config, [_ | _] = ids) when full > 0,
    do: max(swing_risk(view, config, ids) - swing_risk(view, config, []), 0.0) * full

  defp swing_cost(_view, _config, _ids), do: 0.0

  defp swing_risk(view, config, ids) do
    me = view.player
    them = opponent(view)
    life = view.players[me].life
    theirs = for c <- creatures(view, them), not Characteristics.has?(view, c, :defender), do: c

    home =
      for c <- creatures(view, me),
          c.id not in ids or Characteristics.has?(view, c, :vigilance),
          do: c

    sure = crack_back(view, theirs, home) + Enum.sum(Enum.map(theirs, &attack_bonus/1))

    # A creature that comes from their hand is blocked while a blocker is left over, and a pump counts on what
    # gets through.
    counts? = fn
      :haste -> length(home) <= length(theirs)
      :pump -> sure > 0
    end

    if sure >= life do
      1.0
    else
      for {kind, chance, more} <- surprises(view, config, them, length(theirs)),
          counts?.(kind) and sure + more >= life,
          reduce: 0.0,
          do: (risk -> max(risk, chance))
    end
  end

  # The power an attacker's own attack triggers add (508.1m, 603.2): pumps of a known size and damage they deal.
  defp attack_bonus(%{card: card}) do
    for %{when: event, effects: effects} <- card.triggers,
        match?({:attacks, _, _}, event) or
          (is_list(event) and Enum.any?(event, &match?({:attacks, _, _}, &1))),
        effect <- effects,
        reduce: 0 do
      sum ->
        case effect do
          {:pump, p, _, _} when is_integer(p) and p > 0 -> sum + p
          {:damage, n, _} when is_integer(n) -> sum + n
          {:damage, n, _, _} when is_integer(n) -> sum + n
          _ -> sum
        end
    end
  end

  # `{kind, chance they hold one, damage it adds}` for the kinds of card that make a swing back bigger than it looks:
  # a creature with haste and a pump spell they could cast next turn (one land more than now).
  defp surprises(view, %{opponent_deck: deck}, them, attackers) when deck != nil do
    mana = length(lands(view, them)) + 1
    castable? = &(not Card.land?(&1) and Card.mana_value(&1) <= mana)

    haste? = &(castable?.(&1) and Card.creature?(&1) and :haste in &1.keywords)

    pump? =
      &(castable?.(&1) and (Card.instant?(&1) or :flash in &1.keywords) and Card.role(&1) == :pump)

    pump = fn card ->
      {power, _, _} = Spells.boost(card)
      if Card.targets(card) == [], do: power * attackers, else: power
    end

    power = &if(is_integer(&1.power), do: max(&1.power, 0), else: 0)
    kinds = [{:haste, haste?, power}, {:pump, pump?, pump}]
    cards = deck |> Enum.uniq() |> Enum.map(&Card.get/1)

    for {kind, match?, size} <- kinds,
        more = cards |> Enum.filter(match?) |> Enum.map(size) |> Enum.max(fn -> 0 end),
        is_integer(more) and more > 0,
        do: {kind, Knowledge.chance_in_hand(view, them, deck, match?), more}
  rescue
    _ -> []
  end

  defp surprises(_view, _config, _them, _attackers), do: []

  # What an attacker is worth less what its trade takes with it (their creatures it kills).
  defp trade_value(view, attacker, outcome) do
    dead =
      for c <- creatures(view, opponent(view)), c.id in outcome.dead, do: Fight.value(view, c)

    Fight.value(view, attacker) - Enum.sum(dead)
  end

  # Damage their creatures would get through if each of ours blocks one, biggest first.
  defp crack_back(view, theirs, home) do
    theirs
    |> Enum.sort_by(&Characteristics.power(view, &1), :desc)
    |> Enum.reduce({0, home}, fn attacker, {through, home} ->
      case Enum.find(home, &Combat.can_block?(view, &1, attacker)) do
        nil -> {through + Fight.resolve(view, attacker, []).to_player, home}
        blocker -> {through, List.delete(home, blocker)}
      end
    end)
    |> elem(0)
  end

  # Lethal if, after they block their best (biggest) attackers one each, the rest is enough.
  defp lethal_attack?(view, attackers, blockers) do
    damage =
      attackers
      |> Enum.map(&Fight.resolve(view, &1, []).to_player)
      |> Enum.sort(:desc)

    damage |> Enum.drop(length(blockers)) |> Enum.sum() >= view.players[opponent(view)].life
  end

  # For each attacker, biggest threat first, the block that gains us the most (killing it,
  # stopping damage) for what it costs (blockers lost). Damage stopped counts for more the
  # lower our life. Then, if what's still coming is lethal, chump blocks to survive.
  defp block_plan(view, config) do
    me = view.player
    life = view.players[me].life

    attackers =
      view.attackers
      |> Enum.map(&object(view.battlefield, &1))
      |> Enum.reject(&is_nil/1)
      |> Enum.sort_by(&Fight.value(view, &1), :desc)

    free = for c <- creatures(view, me), not c.tapped, do: c
    spare? = Tactics.life_to_spare?(view, config)
    weight = life_weight(life, config)
    slack = config.block_slack
    wary? = Tactics.suspicious?(view, config)

    {blocks, free} =
      Enum.reduce(attackers, {[], free}, fn attacker, {blocks, free} ->
        case my_block(view, attacker, free, weight, slack, wary?, spare?) do
          nil -> {blocks, free}
          bs -> {blocks ++ Enum.map(bs, &{&1.id, attacker.id}), free -- bs}
        end
      end)

    plan = blocks ++ chumps(view, attackers, blocks, free, life - config.chump_reserve)

    if damage_taken(view, attackers, plan) >= life,
      do: surviving_blocks(view, attackers, life) || plan,
      else: plan
  end

  # What gets through if our creatures block as `blocks` says.
  defp damage_taken(view, attackers, blocks) do
    for a <- attackers, reduce: 0 do
      sum ->
        blockers = for {b, id} <- blocks, id == a.id, do: object(view.battlefield, b)
        sum + Fight.resolve(view, a, Enum.reject(blockers, &is_nil/1)).to_player
    end
  end

  # When the planned blocks leave us dead, blocks that keep us alive come first: repeatedly the
  # block (two creatures for a menace attacker) that stops the most damage per blocker, until
  # what's left isn't lethal. Nil if nothing saves us.
  defp surviving_blocks(view, attackers, life) do
    free = for c <- creatures(view, view.player), not c.tapped, do: c
    saved = save_by_blocking(view, attackers, free, [], life)
    if damage_taken(view, attackers, saved) < life, do: saved
  end

  defp save_by_blocking(view, attackers, free, blocks, life) do
    blocked = MapSet.new(blocks, &elem(&1, 1))

    candidates =
      for a <- attackers,
          a.id not in blocked,
          bs <- block_sets(view, a, free),
          stopped = Fight.resolve(view, a, []).to_player - Fight.resolve(view, a, bs).to_player,
          stopped > 0,
          do: {a, bs, stopped / length(bs), -Enum.sum(Enum.map(bs, &Fight.value(view, &1)))}

    cond do
      damage_taken(view, attackers, blocks) < life ->
        blocks

      candidates == [] ->
        blocks

      true ->
        {a, bs, _, _} = Enum.max_by(candidates, fn {_, _, per, cost} -> {per, cost} end)

        save_by_blocking(
          view,
          attackers,
          free -- bs,
          blocks ++ Enum.map(bs, &{&1.id, a.id}),
          life
        )
    end
  end

  defp block_sets(view, attacker, free) do
    singles = for b <- free, Combat.can_block?(view, b, attacker), do: [b]

    if Characteristics.has?(view, attacker, :menace),
      do: for([b1] <- singles, [b2] <- singles, b1.id < b2.id, do: [b1, b2]),
      else: singles
  end

  defp life_weight(life, config), do: 0.15 * config.block_at / max(life, 1)

  defp my_block(view, attacker, free, weight, slack, wary?, spare?) do
    singles = for b <- free, Combat.can_block?(view, b, attacker), do: [b]

    pairs =
      if wary?,
        do: [],
        else: for([b1] <- singles, [b2] <- singles, b1.id < b2.id, do: [b1, b2])

    options = if Characteristics.has?(view, attacker, :menace), do: pairs, else: singles ++ pairs
    unblocked = Fight.resolve(view, attacker, []).to_player

    options
    |> Enum.map(fn bs ->
      outcome = Fight.resolve(view, attacker, bs)

      lost =
        for b <- bs, b.id in outcome.dead, reduce: 0.0, do: (sum -> sum + Fight.value(view, b))

      lost = max(lost, focused_loss(view, attacker, bs))
      gained = if outcome.attacker_dies, do: Fight.value(view, attacker), else: 0.0
      stopped = (unblocked - outcome.to_player) * weight
      # Of blocks as good, the one that risks the least valuable creatures.
      risked = 0.01 * Enum.sum(Enum.map(bs, &Fight.value(view, &1)))
      # With life to spare, a block that clearly loses more than it takes isn't made.
      bad? = spare? and lost - gained > 2.0
      {if(bad?, do: -1.0e9, else: gained - lost + stopped - 0.1 * length(bs) - risked), bs}
    end)
    |> Enum.filter(fn {gain, _} -> gain > -slack end)
    |> Enum.max_by(&elem(&1, 0), fn -> nil end)
    |> case do
      nil -> nil
      {_, bs} -> bs
    end
  end

  # An attacker blocked by several puts all its damage on the best blocker it can kill, not
  # on as many as it can: what that costs the blockers, when it kills it.
  defp focused_loss(_view, _attacker, [_]), do: 0.0

  defp focused_loss(view, attacker, blockers) do
    power = Characteristics.power(view, attacker)
    deathtouch? = Characteristics.has?(view, attacker, :deathtouch)

    for b <- blockers,
        deathtouch? or power >= Characteristics.toughness(view, b) - b.damage,
        reduce: 0.0,
        do: (best -> max(best, Fight.value(view, b)))
  end

  defp chumps(view, attackers, blocks, free, life) do
    blocked = MapSet.new(blocks, &elem(&1, 1))
    open = Enum.reject(attackers, &(&1.id in blocked))
    damage = fn open -> open |> Enum.map(&Fight.resolve(view, &1, []).to_player) |> Enum.sum() end

    open
    |> Enum.sort_by(&Fight.resolve(view, &1, []).to_player, :desc)
    |> Enum.reduce_while({[], free, open}, fn attacker, {chumps, free, open} ->
      if damage.(open) < life do
        {:halt, {chumps, free, open}}
      else
        cheapest =
          free
          |> Enum.filter(&Combat.can_block?(view, &1, attacker))
          |> Enum.min_by(&Fight.value(view, &1), fn -> nil end)

        if cheapest && not Characteristics.has?(view, attacker, :menace),
          do:
            {:cont,
             {[{cheapest.id, attacker.id} | chumps], List.delete(free, cheapest),
              List.delete(open, attacker)}},
          else: {:cont, {chumps, free, open}}
      end
    end)
    |> elem(0)
  end

  defp can_attack(view) do
    for c <- creatures(view, view.player),
        not c.tapped,
        not Characteristics.has?(view, c, :defender),
        not c.summoning_sick or Characteristics.has?(view, c, :haste),
        do: c.id
  end

  ## Paying

  # For the first coloured symbol some source can make, a source that makes it; for generic mana any source. Of
  # those the one missed least: never one that is sacrificed for it or could fight if another will do, then the one
  # whose loss leaves the most still castable from the hand with what stays untapped: this turn first (everything
  # in hand in its own main phase, else what can be cast at instant speed), then on the opponent's turn. Then the
  # one that makes the fewest colours (a basic land before a dual), and the fewest the hand wants.
  # `pay_keeps: :demand` is the rule before it: colours wanted by the whole hand, and blue kept for last.
  # The engine only offers taps that leave the rest of the cost payable.
  defp tap_for(view, options, cost, config) do
    taps =
      for {:activate, id, i} = option <- options,
          source = object(view.battlefield, id),
          ability = Enum.at(Characteristics.abilities(view, source), i),
          do:
            {option, Enum.flat_map(Map.keys(ability.add), &Doppelgang.Mana.colours_of/1),
             {:sacrifice in ability.cost or :exile_self in ability.cost or
                animated?(view, source), colours(source)}}

    demand = view.hand |> Enum.flat_map(&Card.coloured_symbols(&1.card)) |> Enum.frequencies()
    wanted = fn colours -> Enum.sum(Enum.map(colours, &Map.get(demand, &1, 0))) end

    spare =
      if Map.get(config, :pay_keeps, :castable) == :demand do
        fn {_, _, {sacrificed?, colours}} ->
          {sacrificed?, length(colours), wanted.(colours), :U in colours}
        end
      else
        missed = missed(view, taps, cost)

        fn {{:activate, id, _}, _, {sacrificed?, colours}} ->
          {sacrificed?, missed.(id), length(colours), wanted.(colours)}
        end
      end

    coloured =
      cost
      |> Enum.filter(&is_atom/1)
      |> Enum.find_value(fn colour ->
        case Enum.filter(taps, fn {_, makes, _} -> colour in makes end) do
          [] -> nil
          makers -> Enum.min_by(makers, spare)
        end
      end)

    {option, _, _} = coloured || Enum.min_by(taps, spare)
    option
  end

  # What tapping each source (by id) would leave uncastable: smaller is missed less. For each, the dearest card
  # in hand that the other untapped sources could still pay for, and how many they could, once the rest of this
  # cost is paid too: first of the cards castable in what is left of this turn, then of those for the opponent's.
  defp missed(view, taps, cost) do
    kinds = taps |> Enum.map(fn {_, makes, _} -> Enum.sort(makes) end) |> Enum.uniq()
    spells = Enum.reject(view.hand, &Card.land?(&1.card))

    if length(kinds) < 2 or spells == [] do
      fn _ -> 0 end
    else
      sources =
        for o <- view.battlefield,
            o.controller == view.player and not o.tapped,
            makes =
              for(
                %{kind: :mana, add: add} <- Characteristics.abilities(view, o),
                c <- Map.keys(add),
                colour <- Doppelgang.Mana.colours_of(c),
                uniq: true,
                do: colour
              ),
            makes != [],
            do: {o.id, makes}

      owed = Enum.sum(for c <- cost, do: if(is_integer(c), do: c, else: 1)) - 1
      quick = Enum.filter(spells, &(Card.instant?(&1.card) or :flash in &1.card.keywords))
      mine? = view.active == view.player and view.step in [:main1, :main2]
      now = if mine?, do: spells, else: quick

      fn id ->
        rest = for {other, makes} <- sources, other != id, do: makes
        room = length(rest) - owed
        left = fn cards -> cards |> Enum.filter(&payable?(&1.card, rest, room)) |> kept() end
        {left.(now), left.(quick)}
      end
    end
  end

  # (Negative, so that less is better: the dearest card still castable, then how many.)
  defp kept([]), do: {0, 0}
  defp kept(cards), do: {-Enum.max(Enum.map(cards, &Card.mana_value(&1.card))), -length(cards)}

  # Whether sources making these colours (one mana each), `room` of them free, pay for the card: enough of them,
  # and one of its own for each coloured symbol.
  defp payable?(card, sources, room),
    do: Card.mana_value(card) <= room and assignable?(Card.coloured_symbols(card), sources)

  defp assignable?([], _sources), do: true

  defp assignable?([colour | symbols], sources) do
    sources
    |> Enum.with_index()
    |> Enum.any?(fn {makes, i} ->
      colour in makes and assignable?(symbols, List.delete_at(sources, i))
    end)
  end

  # A land an Aura makes a creature, or is about to (the spell being paid for).
  defp animated?(view, source) do
    Fight.animated?(view, source) or
      Enum.any?(
        view.stack,
        &(&1.controller == view.player and Fight.animates?(&1.card) and
            {:permanent, source.id} in &1.targets)
      )
  end

  ## Cards

  # Whatever the hand has most of: lands if there are too many, else the most common spell.
  defp excess(view, %{hand_value: true}) do
    {lands, spells} = Enum.split_with(view.hand, &Card.land?(&1.card))
    lands_total = length(lands) + length(my_lands(view))

    if lands != [] and
         (lands_total >= 6 or length(lands) * 7 > 3 * length(view.hand) or spells == []),
       do: most_common(lands),
       else: Enum.min_by(spells, &hand_worth(view, &1, lands_total))
  end

  defp excess(view, _config), do: excess(view)

  # What a spell in hand is worth: its worth on the table, less the more turns away it is.
  defp hand_worth(view, o, lands_total),
    do: Fight.value(view, o) / (1 + max(Card.mana_value(o.card) - lands_total, 0))

  defp excess(view) do
    {lands, spells} = Enum.split_with(view.hand, &Card.land?(&1.card))
    lands_total = length(lands) + length(my_lands(view))

    if lands != [] and
         (lands_total >= 6 or length(lands) * 7 > 3 * length(view.hand) or spells == []),
       do: most_common(lands),
       else: most_common(spells)
  end

  defp most_common(cards),
    do: cards |> Enum.group_by(& &1.card.name) |> Map.values() |> Enum.max_by(&length/1) |> hd()

  defp count(objects, role), do: Enum.count(objects, &(Card.role(&1.card) == role))

  defp creatures?(view),
    do: creatures(view, view.player) != [] or count(view.hand, :creature) > 0

  defp creatures(view, p),
    do: Fight.creatures(view, p)

  # The colours a permanent can make, a fetch land's being those it can find.
  defp colours(object), do: Card.land_colours(object.card)

  defp mode_value(view, ability, i) do
    case mode_worth(view, ability, Enum.at(ability.ability.modes, i)) do
      n when is_number(n) -> n
      _ -> 0
    end
  end

  defp life_for_untapped?(view, n, id) do
    mana =
      view |> my_lands() |> Enum.reject(&(&1.tapped or &1.id == id)) |> Enum.map(&mana_made/1)

    mana = Enum.sum(mana)
    with_it = mana + mana_made(object(view.battlefield, id))

    wanted? =
      Enum.any?(view.hand, fn o ->
        not Card.land?(o.card) and Card.mana_value(o.card) in (mana + 1)..with_it//1
      end)

    wanted? and view.players[view.player].life > n + 4
  end

  defp my_lands(view), do: lands(view, view.player)

  defp lands(view, p),
    do: for(o <- view.battlefield, o.controller == p, Card.land?(o.card), do: o)

  defp available_untapped(view, p, colour),
    do: view |> lands(p) |> Enum.count(&(not &1.tapped and colour in colours(&1)))

  defp available(view, p, colour),
    do: available_untapped(view, p, colour) + Map.get(view.mana, colour, 0)

  defp object(objects, id), do: Enum.find(objects, &(&1.id == id))

  defp theirs?(view, id),
    do: match?(%{controller: c} when c != view.player, object(view.battlefield, id))

  defp opponent(view), do: opponent_of(view, view.player)
  defp opponent_of(view, p), do: Enum.find(view.order, &(&1 != p))
end
