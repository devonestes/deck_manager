defmodule Doppelgang.Agents.Consider do
  @moduledoc """
  "What would this play do?": the rule-based agent's way of judging a play
  its rules don't cover (`consider: true`). Where a player would weigh
  doing something against doing nothing, with the stack empty (the steps in
  `consider_steps:`: by default its own main phases, anything the opponent
  puts on the stack (`:stack`), the opponent's attack
  once attackers are declared, after blockers are
  declared in either player's combat, and the end of the opponent's turn;
  a main phase counts only on its own turn, the declaration of attackers and the end step only on
  theirs), it imagines each play it
  could make (casting, activating, a card's ability from hand or
  graveyard, taking its companion), lets the rest of the step play out with both sides played by
  the rule-based agent, and judges where that leaves it with the value
  function (`Doppelgang.Value`): the board, the hands and the life totals,
  described by what the cards do, never by which cards they are. It makes
  the best play if that beats passing by `consider_margin:` (default 0.04,
  in chance of winning). `consider_model:` is the value model to judge with
  (a model, or the path of a saved one; default the project's saved model).

  Attacks the same way (`consider_attacks:`, on by default): at the first
  declaration of a combat it weighs the rules' attack against attacking with
  everything, with nothing, and with one creature fewer or one more, and
  attacks with the best if it beats the rules' attack by `attack_margin:` (default
  `consider_margin:`). Each is
  played out through the opponent's next combat (`attack_horizon:
  :their_combat`, the default), so an attack that leaves it open to the swing
  back is judged after the swing back, or only to the end of its own combat
  (`:combat`). Looking a whole turn ahead, one guess at the opponent's hidden
  cards decides too much, so attacks are judged on `attack_worlds:` guesses
  (default 3).

  Replays (`replay_attacks:`, `replay_blocks:`, `replay_plays:`, off by
  default): attacks, blocks (`block/4`), and plays in the windows above
  (instant-speed ones included) against passing, judged instead by playing each choice out to the end of
  the game `replays:` times (default 10), each on its own guess of the hidden
  cards and the same guesses for every choice, both sides played by the
  rule-based agent without this lookahead; the rules' choice is replaced if
  another wins `replay_margin:` (default 0.05) more often. Slow (a replay is
  tens of milliseconds, run in parallel), so for playing against a person.

  `perturb:` (default 0.0) perturbs the values these comparisons use by up to that
  share, see `Doppelgang.Agents.Perturb`.

  The opponent's hidden cards are guessed from what has been seen
  (`Doppelgang.Determinize`), `consider_worlds:` times (default 1), and
  every play is judged on the same guesses; a close call gets more guesses
  (`refine_worlds:`, see `score/5`). Which of its own unseen cards a course drew is a guess too: the position it
  ends in is judged over `draw_deals:` other deals of them (default 4), the same for every course. A game that ends while it is imagined counts as won or lost and is not
  put to the value function. Values are compared by what they do to
  the odds (`on_scale/2`). It needs both decklists.
  """

  alias Doppelgang.{Characteristics, Determinize, Game, Value}
  alias Doppelgang.Agents.{Fight, Hold, Perturb, Ready, Rules, Tactics}

  @max_plays 4

  @doc "The play to make instead of passing, or nil."
  def play(view, options, config) do
    # The rule-based agent judges flashback cards as if they were in hand (`{:cast, id}`):
    # here they're where they really are.
    graveyard = for o <- view.players[view.player].graveyard, do: o.id
    view = %{view | hand: Enum.reject(view.hand, &(&1.id in graveyard))}

    options =
      Enum.map(options, fn
        {:cast, id} -> if id in graveyard, do: {:flashback, id}, else: {:cast, id}
        o -> o
      end)

    with true <- config.consider and config.deck != nil and config.opponent_deck != nil,
         true <- window?(view, config.consider_steps),
         [_ | _] = plays <- plays(view, options, config) do
      best(view, plays, config)
    else
      _ -> nil
    end
  end

  @resolve_decisions 400

  @doc """
  Whether `action` (a spell cast or ability used now) loses the game by resolving: it is played
  out, with everything it sets off on either side (enters and death triggers included), on
  `worlds` guesses of the hidden cards, until the stack is empty again. True only when every
  guess ends with the opponent winning; a position that can't be imagined is not lethal.
  """
  def self_lethal?(view, action, config, worlds \\ 2) do
    with true <- config.deck != nil and config.opponent_deck != nil,
         false <- too_big?(view, config) do
      me = view.player
      them = Enum.find(view.order, &(&1 != me))
      decks = %{me => config.deck, them => config.opponent_deck}
      rng = :rand.seed_s(:exsss, {view.turn, view.next_id, me + 11})

      guesses = guess(view, decks, rng, worlds)

      guesses != [] and
        Enum.all?(guesses, fn s ->
          with {:ok, s} <- act_all(s, [action]),
               %{} = result <-
                 imagined(fn ->
                   s
                   |> play_until(decks, &resolved?/1, @resolve_decisions, plan: false)
                   |> Doppelgang.result()
                 end) do
            result != :failed and Map.get(result, :winner) == them
          else
            _ -> false
          end
        end)
    else
      _ -> false
    end
  end

  # The stack is empty and someone has priority: nothing is half cast.
  defp resolved?(s), do: s.stack == [] and Doppelgang.decision(s).kind == :priority

  # `worlds` guesses of the hidden cards, none if the decklists can't account for what's seen.
  defp guess(view, decks, rng, worlds) do
    {guesses, _} =
      Enum.map_reduce(1..worlds, rng, fn _, rng -> Determinize.sample(view, decks, rng) end)

    guesses
  rescue
    _ -> []
  end

  # The moments a player looks for something useful to do, those of them in `steps`, with the
  # stack empty: its own main phases, the end of the opponent's turn, and any other step of
  # either turn.
  @doc false
  def window?(view, steps) do
    mine? = view.active == view.player

    case view.stack do
      [] ->
        view.step in steps and
          case view.step do
            main when main in [:main1, :main2] -> mine?
            # (Before its own main phase nothing is looked for: `early?/2`.)
            early when early in [:upkeep, :draw] -> false
            :end -> not mine?
            # Once the opponent's attackers are known and before blocks: an attacker removed, a blocker with flash.
            :declare_attackers -> not mine?
            _ -> true
          end

      # In answer to what the opponent has put on the stack (`:stack` among the steps), in any step.
      [%{controller: c} | _] ->
        :stack in steps and c != view.player

      _ ->
        false
    end
  end

  @doc """
  Its own upkeep and draw step (those of them in `steps`; neither by default), with the stack empty: no moment to
  look for something to do, the main phase comes with a card and a land more. But a play the rules would make
  there is weighed against keeping the card for the opponent's turn (`Doppelgang.Agents.Hold`).
  """
  def early?(view, steps) do
    view.stack == [] and view.active == view.player and view.step in [:upkeep, :draw] and
      view.step in steps
  end

  # Plays worth imagining: one per card or ability, no land plays and no mana abilities, and nothing held for the
  # beginning of combat (`Ready.later?/2`).
  @doc false
  def plays(view, options, config \\ nil) do
    options
    |> Enum.filter(&(config == nil or Tactics.imaginable?(view, &1, config)))
    |> Enum.reject(&Ready.later?(view, &1))
    |> Enum.filter(fn
      {:cast, _} -> true
      {:cast_with, _, _} -> true
      {:flashback, _} -> true
      {:activate, id, i} -> not mana_ability?(view, id, i)
      {:activate_in_hand, _, _} -> true
      {:activate_in_graveyard, _, _} -> true
      {:take_companion, _} -> true
      _ -> false
    end)
    |> Enum.uniq_by(&label(view, &1))
    |> Enum.take(@max_plays)
  end

  defp mana_ability?(view, id, i) do
    case Enum.find(view.battlefield, &(&1.id == id)) do
      nil -> false
      o -> match?(%{kind: :mana}, Enum.at(Characteristics.abilities(view, o), i))
    end
  end

  @doc false
  def label(view, option) do
    id = elem(option, 1)
    me = view.players[view.player]
    zones = view.hand ++ view.battlefield ++ me.graveyard ++ me.companion

    case Enum.find(zones, &(&1.id == id)) do
      nil -> option
      o -> put_elem(option, 1, o.card.name)
    end
  end

  @max_attacks 6

  @doc """
  A better attack than `plan` (the attackers' ids), or nil: at the first
  declaration of a combat (`decision`), when `consider_attacks:` is on.
  """
  def attack(view, decision, plan, config, cost \\ fn _ -> 0.0 end) do
    with true <- config.consider and config.consider_attacks,
         true <- config.deck != nil and config.opponent_deck != nil,
         [_ | _] = able <- for({:attack, id} <- decision.options, do: id),
         [_, _ | _] = attacks <- attacks(plan, able) do
      {value, margin} =
        if config.replay_attacks do
          {replayer(view, config), config.replay_margin}
        else
          rest =
            if config.attack_horizon == :combat,
              do: &rest_of_combat/3,
              else: &through_their_combat(&1, &2, &3)

          {valuer(view, config, rest, config.attack_worlds), config.attack_margin}
        end

      actions = &(Enum.map(&1, fn id -> {:attack, id} end) ++ [:done])

      case Map.get(config, :attack_noise) do
        z when is_number(z) and not config.replay_attacks ->
          each = valuer(view, config, rest_of_attack(config), config.attack_worlds, :each)
          surely(attacks, plan, {z, margin}, &each.(actions.(&1)), {config, view, 1}, cost)

        _ ->
          pick(
            attacks,
            plan,
            margin,
            &value.(actions.(&1)),
            {judged(config, config.replay_attacks), view, 1},
            cost
          )
      end
    else
      _ -> nil
    end
  end

  defp rest_of_attack(%{attack_horizon: :combat}), do: &rest_of_combat/3
  defp rest_of_attack(_config), do: &through_their_combat(&1, &2, &3)

  # Between guesses of the hidden cards, what an attack is worth more than another moves by 0.03 (the standard
  # deviation, measured over 746 attacks of Foundations decks: half of them under 0.015, a tenth over 0.08).
  @guess_noise 0.03
  @least_margin 0.01

  # Off by default (`attack_noise:` nil): against the one margin, mirrored over 300 games each, two standard
  # errors won 49.3% [47.1, 51.6] with Foundations trophy decks, 49.0% [46.6, 51.4] with the bots' own
  # Foundations decks and 46.7% [43.8, 49.5] with their Neon Dynasty decks. The spread between guesses is not
  # what is wrong with a small gain: the same network judges every guess, and where it is wrong it is wrong on
  # all of them.
  #
  # The best of the choices, as `pick/6`, but the margin it has to beat `plan` by is set by how much the two
  # differ from guess to guess in this very position (`attack_noise:` standard errors of the mean difference,
  # the same guesses for both), not one margin for every position: where the guesses agree, a small gain is
  # believed; where they don't, a larger one is asked for. `each` gives a choice's value on every guess. The
  # spread seen in a handful of guesses is itself a guess, so `@guess_noise` counts as one guess more.
  defp surely(choices, plan, {z, fixed}, each, {config, view, salt}, cost) do
    valued =
      for c <- choices, vs = each.(c), vs != nil do
        {c, Enum.map(vs, &(on_scale(config, &1) - cost.(c)))}
      end

    means = for {c, vs} <- valued, do: {c, Enum.sum(vs) / length(vs)}
    means = Perturb.scale(means, config, view, salt)

    with {_, planned} <- List.keyfind(valued, plan, 0),
         {_, at_plan} <- List.keyfind(means, plan, 0) do
      sure =
        for {c, vs} <- valued, c != plan do
          {_, mean} = List.keyfind(means, c, 0)
          {c, mean - at_plan - margin(z, fixed, Enum.zip_with(vs, planned, &(&1 - &2)))}
        end

      case Enum.max_by(sure, &elem(&1, 1), fn -> nil end) do
        {best, over} when over > 0 -> best
        _ -> nil
      end
    else
      _ -> nil
    end
  end

  @doc """
  The margin a choice has to beat another by, from their differences guess by guess (`differences`): `z`
  standard errors of the mean difference, and `fixed` when there is but one guess.
  """
  def margin(_z, fixed, [_]), do: fixed

  def margin(z, _fixed, differences) do
    n = length(differences)
    mean = Enum.sum(differences) / n
    squares = Enum.sum(Enum.map(differences, &((&1 - mean) ** 2)))
    deviation = :math.sqrt((@guess_noise ** 2 + squares) / n)
    max(@least_margin, z * deviation / :math.sqrt(n))
  end

  @doc """
  What the attackers of an attack should attack instead of the rules' `aimed` (an attacker's id for the player,
  `{id, planeswalker}` for a planeswalker, 506.3), or nil: `aims` are the same attackers aimed otherwise, each
  played out through the opponent's next combat as attacks are (`consider_aims:`, on by default).
  """
  def aim(view, decision, aimed, aims, config) do
    action = fn
      {id, walker} -> {:attack, id, walker}
      id -> {:attack, id}
    end

    legal? = fn aim -> Enum.all?(aim, &(action.(&1) in decision.options)) end

    with true <- config.consider and Map.get(config, :consider_aims, true),
         true <- config.deck != nil and config.opponent_deck != nil,
         [_, _ | _] = aims <- Enum.uniq_by([aimed | Enum.filter(aims, legal?)], &Enum.sort/1) do
      value = valuer(view, config, &through_their_combat(&1, &2, &3), config.attack_worlds)

      pick(
        Enum.take(aims, @max_attacks),
        aimed,
        config.attack_margin,
        &value.(Enum.map(&1, action) ++ [:done]),
        {config, view, 8}
      )
    else
      _ -> nil
    end
  end

  @doc """
  The blocks to make instead of the rules' `plan` (`[{blocker, attacker}]`), by replays
  (`replay_blocks:`), or nil.
  """
  def block(view, decision, plan, config) do
    with true <- config.deck != nil and config.opponent_deck != nil,
         [_ | _] = able <- for({:block, b, a} <- decision.options, do: {b, a}),
         [_, _ | _] = blocks <- blocks(view, plan, able, config) do
      {value, margin} =
        if config.replay_blocks,
          do: {replayer(view, config), config.replay_margin},
          else:
            {valuer(view, config, &rest_of_combat/3, config.consider_worlds),
             config.attack_margin}

      pick(
        blocks,
        plan,
        margin,
        &value.(Enum.map(&1, fn {b, a} -> {:block, b, a} end) ++ [:done]),
        {judged(config, config.replay_blocks), view, 2}
      )
    else
      _ -> nil
    end
  end

  @doc """
  `[{actions, value}]`: the chance of winning after each list of actions (the choices that
  follow, in order) from `view`, played on to the end of the step (`:step`) or of combat
  (`:combat`) by the rules, judged by the value model; the value is nil if the actions
  can't be made. Raises nothing: `[]` if the hidden cards can't be guessed.

  `:their_combat` plays on through the opponent's next combat, on `attack_worlds:` guesses, as attacks are judged.

  `:their_turn` plays on through the opponent's next turn, so that what mana held up does then
  (a counter, a creature with flash) counts against using it now. From the opponent's own turn it plays on through
  the player's own next turn (`off_turn_horizon: :my_turn`, the default): what is done with mana at instant speed
  shows only once the lands are untapped and used again, and an opponent who answers the play at once would have
  answered something soon anyway, which a look to the end of the step (`off_turn_horizon: :step`) charges to the
  play alone. On its own turn `[:pass]` is not doing it now and going on with the turn as the player normally would (attack,
  ready what fights, cast after combat), so a play is weighed against the rest of the turn without it and never
  against a turn in which nothing else is done; from the second main phase on that is keeping the mana for the
  opponent's turn. `pass_line: :waiting` reads it as no more plays of its own this turn at any time
  (`Doppelgang.Agents.Waiting`), and `:both` as the better of the two.
  """
  def score(view, config, action_lists, horizon \\ :step, opts \\ []) do
    first = once(view, config, action_lists, horizon)
    refined(first, view, config, horizon, opts[:refine])
  end

  # One guess of the hidden cards says little (a play's value moves by 0.05 and more from guess to guess), and
  # more guesses for every option of every choice cost too much. So more are spent where they can change the
  # choice: when some option stands within `refine_band:` (default 0.05) of replacing the rules' (`margin` over
  # it, on the scale of `on_scale/2`), the rules' option and those that might replace it are imagined on further
  # guesses, up to `refine_worlds:` in all (default 2), the same guesses for each of them.
  defp refined(first, _view, _config, _horizon, nil), do: first

  defp refined(first, view, config, horizon, {prior, margin}) do
    done = if horizon == :their_combat, do: config.attack_worlds, else: config.consider_worlds
    more = Map.get(config, :refine_worlds, 2) - done
    band = Map.get(config, :refine_band, 0.05)

    with true <- more > 0,
         {_, pv} when pv != nil <- List.keyfind(first, prior, 0),
         gaps = for({l, v} <- first, l != prior, v != nil, do: {l, gap(config, v, pv) - margin}),
         [_ | _] = close <- for({l, d} <- gaps, d > -band, do: {l, d}),
         true <- Enum.any?(close, fn {_, d} -> d < band end) do
      again = config |> Map.put(:consider_worlds, more) |> Map.put(:skip_worlds, done)
      further = once(view, again, [prior | Enum.map(close, &elem(&1, 0))], horizon)

      for {l, v} <- first do
        case List.keyfind(further, l, 0) do
          {_, w} when w != nil and v != nil -> {l, (v * done + w * more) / (done + more)}
          _ -> {l, v}
        end
      end
    else
      _ -> first
    end
  end

  @doc """
  A chance of winning on the scale values are compared on, and margins, costs and the networks' likings counted
  in. By default that of the odds (`compare: :odds`): the logarithm of the odds, divided by 4 and moved so that
  near an even game it is the chance of winning itself. Where the network is sure of the game every option is
  worth nearly 0 or nearly 1, and no option could beat another by a margin in chance of winning: there they are
  told apart by how much they change the odds. Chances under 0.001 and over 0.999 count as those.
  `compare: :chance` leaves the chance as it is.
  """
  def on_scale(%{compare: :chance}, value), do: value

  def on_scale(_config, value) do
    p = value |> max(0.001) |> min(0.999)
    0.5 + :math.log(p / (1 - p)) / 4
  end

  defp gap(config, value, other), do: on_scale(config, value) - on_scale(config, other)

  # How often a course won in a few replays is compared as it is: ten games out of ten are no sure thing, and
  # nothing a network was sure of.
  defp judged(config, true), do: Map.put(config, :compare, :chance)
  defp judged(config, _replays?), do: config

  defp once(%{active: me, player: me} = view, config, action_lists, :their_turn) do
    value = valuer(view, config, &through_their_turn(&1, &2, &3, []), config.consider_worlds)
    wait = [seats: %{me => Doppelgang.Agents.Waiting}]
    waiting = valuer(view, config, &through_their_turn(&1, &2, &3, wait), config.consider_worlds)

    pass =
      case {Map.get(config, :pass_line, :normal), view.step in [:main2, :end, :cleanup]} do
        {:waiting, _} -> waiting
        # From the second main phase on, going on with the turn is holding the mana.
        {:both, false} -> &better(value.(&1), waiting.(&1))
        _ -> value
      end

    for l <- action_lists, do: {l, if(l == [:pass], do: pass.(l), else: value.(l))}
  rescue
    _ -> []
  end

  # In the opponent's turn: on through its own next turn, or only to the end of the step (`off_turn_horizon:`).
  defp once(view, config, action_lists, :their_turn) do
    if Map.get(config, :off_turn_horizon, :my_turn) == :my_turn do
      try do
        value = valuer(view, config, &through_their_turn(&1, &2, &3, []), config.consider_worlds)
        for l <- action_lists, do: {l, value.(l)}
      rescue
        _ -> []
      end
    else
      once(view, config, action_lists, :step)
    end
  end

  defp once(view, config, action_lists, horizon) do
    {rest, worlds} =
      case horizon do
        :combat -> {&rest_of_combat/3, config.consider_worlds}
        :their_combat -> {&through_their_combat(&1, &2, &3), config.attack_worlds}
        _ -> {&rest_of_step/3, config.consider_worlds}
      end

    try do
      value = valuer(view, config, rest, worlds)
      for l <- action_lists, do: {l, value.(l)}
    rescue
      _ -> []
    end
  end

  defp better(nil, b), do: b
  defp better(a, nil), do: a
  defp better(a, b), do: max(a, b)

  # The best of the choices by `value`, if it beats `plan` by the margin, each choice charged its `cost`.
  defp pick(choices, plan, margin, value, {config, view, salt}, cost \\ fn _ -> 0.0 end) do
    scored = for c <- choices, v = value.(c), v != nil, do: {c, on_scale(config, v) - cost.(c)}
    scored = Perturb.scale(scored, config, view, salt)
    planned = Enum.find_value(scored, fn {c, v} -> if c == plan, do: v end)
    {best, v} = Enum.max_by(scored, &elem(&1, 1), fn -> {plan, nil} end)
    if planned != nil and v > planned + margin, do: best
  end

  @max_blocks 8
  @wide_blocks 14

  # The blocks to weigh (`block_options:`): `:narrow` is the rules' blocks, none, one fewer, and one more single
  # block. `:wide` (the default) has those and what a player also looks at: the cheapest chump blocks when what is
  # unblocked would kill, a blocker moved to another attacker, and two or three blockers together on one attacker.
  @doc false
  def blocks(view, plan, able, config) do
    if Map.get(config, :block_options, :wide) == :narrow,
      do: blocks(plan, able),
      else: wide_blocks(view, plan, able)
  end

  defp blocks(plan, able) do
    blocked = MapSet.new(plan, &elem(&1, 0))

    ([plan, []] ++
       for(b <- plan, do: plan -- [b]) ++
       for({b, _} = x <- able, not MapSet.member?(blocked, b), do: plan ++ [x]))
    |> Enum.uniq_by(&Enum.sort/1)
    |> Enum.take(@max_blocks)
  end

  defp wide_blocks(view, plan, able) do
    object = fn id -> Enum.find(view.battlefield, &(&1.id == id)) end
    power = fn id -> with %{} = o <- object.(id), do: Characteristics.power(view, o) || 0 end
    worth = fn id -> with %{} = o <- object.(id), do: Fight.value(view, o) end
    used = MapSet.new(plan, &elem(&1, 0))

    # The blocks still to be had: against the biggest attacker first, by the cheapest blocker first.
    free =
      able
      |> Enum.reject(fn {b, _} -> MapSet.member?(used, b) end)
      |> Enum.sort_by(fn {b, a} -> {-(power.(a) || 0), worth.(b) || 0} end)

    fewer = for b <- plan, do: plan -- [b]
    more = for x <- free, do: plan ++ [x]

    moved =
      for {b, a} = x <- plan, {^b, other} <- able, other != a, do: (plan -- [x]) ++ [{b, other}]

    together =
      for a <- free |> Enum.map(&elem(&1, 1)) |> Enum.uniq(),
          on = for({b, ^a} <- free, do: b),
          strong = Enum.sort_by(on, &(-(power.(&1) || 0))),
          gang <- [Enum.take(on, 2), Enum.take(strong, 2), Enum.take(strong, 3)],
          length(gang) > 1,
          do: plan ++ Enum.map(gang, &{&1, a})

    ([plan, []] ++ chump(view, plan, free, power) ++ interleave([fewer, more, moved, together]))
    |> Enum.uniq_by(&Enum.sort/1)
    |> Enum.take(@wide_blocks)
  end

  # When what the plan leaves unblocked would kill: the plan with the cheapest blockers left put in front of the
  # biggest unblocked attackers, until it no longer would.
  defp chump(view, plan, free, power) do
    life = view.players[view.player].life
    blocked = MapSet.new(plan, &elem(&1, 1))

    open =
      for a <- view.attackers,
          id = if(is_tuple(a), do: elem(a, 0), else: a),
          not MapSet.member?(blocked, id),
          do: {id, power.(id) || 0}

    coming = open |> Enum.map(&elem(&1, 1)) |> Enum.sum()

    {chumps, _, _} =
      open
      |> Enum.sort_by(&(-elem(&1, 1)))
      |> Enum.reduce({[], free, coming}, fn {a, p}, {chumps, free, coming} ->
        case coming >= life && Enum.find(free, &(elem(&1, 1) == a)) do
          {b, ^a} = x -> {[x | chumps], Enum.reject(free, &(elem(&1, 0) == b)), coming - p}
          _ -> {chumps, free, coming}
        end
      end)

    if chumps == [], do: [], else: [plan ++ Enum.reverse(chumps)]
  end

  # The first of each list, then the second of each, and so on.
  defp interleave(lists) do
    longest = lists |> Enum.map(&length/1) |> Enum.max(fn -> 0 end)
    for i <- 0..(longest - 1)//1, list <- lists, x <- Enum.slice(list, i, 1), do: x
  end

  # How often each course of action (its choices in order) wins, played out to the end on
  # `replays` guesses of the hidden cards (the same for every course), in parallel.
  defp replayer(view, config) do
    if too_big?(view, config), do: fn _ -> nil end, else: replayer_of(view, config)
  end

  defp replayer_of(view, config) do
    me = view.player
    them = Enum.find(view.order, &(&1 != me))
    decks = %{me => config.deck, them => config.opponent_deck}
    rng = :rand.seed_s(:exsss, {view.turn, view.next_id, me + 7})

    {guesses, _} =
      Enum.map_reduce(1..config.replays, rng, fn _, rng ->
        Determinize.sample(view, decks, rng)
      end)

    fn actions ->
      scores =
        guesses
        |> Task.async_stream(
          fn s ->
            case act_all(s, actions) do
              {:ok, s} ->
                case imagined(fn ->
                       Doppelgang.result(play_until(s, decks, &(&1.result != nil)))
                     end) do
                  :failed -> nil
                  %{winner: ^me} -> 1.0
                  %{winner: nil} -> 0.5
                  %{} -> 0.0
                  nil -> 0.5
                end

              :error ->
                nil
            end
          end,
          timeout: :infinity,
          ordered: false
        )
        |> Enum.map(fn {:ok, v} -> v end)

      if nil in scores, do: nil, else: Enum.sum(scores) / length(scores)
    end
  end

  # The rules' attack first, then everything, nothing, and one fewer or one more.
  defp attacks(plan, able) do
    plan = Enum.filter(plan, &(&1 in able))

    ([plan, able, []] ++
       for(id <- plan, do: plan -- [id]) ++ for(id <- able, id not in plan, do: plan ++ [id]))
    |> Enum.uniq_by(&Enum.sort/1)
    |> Enum.take(@max_attacks)
  end

  defp best(view, plays, config) do
    scale = judged(config, config.replay_plays)

    {value, margin} =
      if config.replay_plays,
        do: {replayer(view, config), config.replay_margin},
        else:
          {valuer(view, config, &rest_of_step/3, config.consider_worlds), config.consider_margin}

    passing = with v when v != nil <- value.([:pass]), do: on_scale(scale, v)
    worth = &(on_scale(scale, &1) - Ready.cost(view, &2, config))

    case for(p <- plays, v = value.([p]), v != nil, do: {p, worth.(v, p)}) do
      [] ->
        nil

      scored ->
        # The plays and passing are perturbed together (passing last).
        {scored, passing} =
          if passing == nil do
            {scored, nil}
          else
            perturbed = Perturb.scale(scored ++ [{:pass, passing}], config, view, 3)
            {Enum.drop(perturbed, -1), perturbed |> List.last() |> elem(1)}
          end

        {play, v} = Enum.max_by(scored, &elem(&1, 1))
        if passing != nil and v > passing + margin, do: play
    end
  end

  # How good each course of action (its choices in order) is, by the value model, after
  # `rest` plays on, on the same guesses of the hidden cards.
  # (`:each`: a course's value on every guess, not their mean.)
  defp valuer(view, config, rest, worlds, how \\ :mean) do
    cond do
      too_big?(view, config) ->
        fn _ -> nil end

      how == :each ->
        valuer_of(view, config, rest, worlds)

      true ->
        each = valuer_of(view, config, rest, worlds)

        fn actions ->
          with [_ | _] = scores <- each.(actions), do: Enum.sum(scores) / length(scores)
        end
    end
  end

  # What it costs to imagine a game grows with the permanents in play (every rule looks at each
  # of them): past `consider_max_permanents:` a position isn't imagined, so none of its options
  # can be judged and the rules choose. A board stall is the position that gets that big.
  defp too_big?(view, config), do: length(view.battlefield) > config.consider_max_permanents

  defp valuer_of(view, config, rest, worlds) do
    me = view.player
    them = Enum.find(view.order, &(&1 != me))
    decks = %{me => config.deck, them => config.opponent_deck}
    model = model(config.consider_model)
    rng = :rand.seed_s(:exsss, {view.turn, view.next_id, me + 1})

    # (The guesses after those already used, when more are asked for: `refined/5`.)
    skip = Map.get(config, :skip_worlds, 0)

    {guesses, _} =
      Enum.map_reduce(1..(skip + worlds), rng, fn _, rng ->
        Determinize.sample(view, decks, rng)
      end)

    guesses = Enum.drop(guesses, skip)

    fn actions ->
      {actions, rest} = planned(actions, rest, view)

      scores =
        for s <- guesses do
          case act_all(s, actions) do
            {:ok, s} ->
              case imagined(fn ->
                     chance(config, model, rest.(s, view, decks), me, unseen(s, me))
                   end) do
                :failed -> nil
                v -> v
              end

            :error ->
              nil
          end
        end

      if nil in scores, do: nil, else: scores
    end
  end

  # A game that ended while it was imagined is won or lost (a draw is half), whatever a network makes of the table
  # left behind; `ended: :network` asks the network all the same, as was done before.
  defp chance(config, model, state, me, unseen) do
    case Map.get(config, :ended, :result) == :result && Doppelgang.result(state) do
      %{winner: ^me} -> 1.0
      %{winner: nil} -> 0.5
      %{winner: _} -> 0.0
      _ -> dealt_again(config, model, state, me, unseen)
    end
  end

  # The cards of its library the player doesn't know the place of, in the guess a course starts from: their ids
  # in the guess's order and their names, and the id from which on an object is new (400.7: a card that changes
  # zones is a new object).
  defp unseen(guess, me) do
    player = Doppelgang.State.player(guess, me)
    cards = Enum.drop(player.library, Map.get(player, :known_top, 0) || 0)

    %{
      ids: Enum.map(cards, & &1.id),
      names: Map.new(cards, &{&1.id, &1.card.name}),
      new: guess.next_id
    }
  end

  # Which card a course drew is the guess's doing: any other card of the library could have been there, and one
  # card in hand moves the network's value by more than most plays do. So the position a course ends in is judged
  # as the average over `draw_deals:` (default 4) other deals of the unseen cards: those it took from the library
  # and still holds and those left there change places, by orders that depend only on the guess. Every course of
  # a choice is judged on the same deals, and two that drew equally many hold the same cards in each. What was
  # drawn and played stays played. `draw_deals: 1` judges the one draw, as was done before.
  defp dealt_again(config, model, state, me, unseen) do
    deals = Map.get(config, :draw_deals, 4)
    player = Doppelgang.State.player(state, me)
    place = unseen.ids |> Enum.with_index() |> Map.new()
    left = for o <- player.library, Map.has_key?(place, o.id), do: o
    still = MapSet.new(left, & &1.id)
    gone = for id <- unseen.ids, not MapSet.member?(still, id), do: unseen.names[id]

    # Of the cards that came into the hand while the course was imagined, those that left the library.
    {held, _} =
      player.hand
      |> Enum.filter(&(&1.id >= unseen.new))
      |> Enum.flat_map_reduce(gone, fn o, gone ->
        if o.card.name in gone, do: {[o], gone -- [o.card.name]}, else: {[], gone}
      end)

    if deals <= 1 or held == [] or left == [] do
      Value.chance(model, state, me)
    else
      # The hand's places first, in the order they were drawn into; then the library's.
      slots = Enum.sort_by(held, & &1.id) ++ left
      seed = {length(unseen.ids), hd(unseen.ids), unseen.new}

      values =
        for k <- 1..deals do
          # An order of the cards still unseen that depends on the guess and the deal alone.
          cards =
            slots
            |> Enum.map(& &1.card)
            |> Enum.sort_by(& &1.name)
            |> Enum.with_index()
            |> Enum.sort_by(fn {_, i} -> :erlang.phash2({seed, k, i}) end)
            |> Enum.map(&elem(&1, 0))

          now = Map.new(Enum.zip(Enum.map(slots, & &1.id), cards))
          put = fn zone -> Enum.map(zone, &if(c = now[&1.id], do: %{&1 | card: c}, else: &1)) end

          state
          |> Doppelgang.State.update_player(
            me,
            &%{&1 | hand: put.(&1.hand), library: put.(&1.library)}
          )
          |> then(&Value.chance(model, &1, me))
        end

      Enum.sum(values) / deals
    end
  end

  # A course that ends in `{:then_attack, ids}` is played on through the opponent's next combat with that attack
  # (those of the ids that can attack when attackers are declared) made in this turn's combat, whatever the rules
  # would attack with: an attack and what is readied for it, weighed as one plan.
  defp planned(actions, rest, view) do
    case List.last(actions) do
      # A card kept, with the mana for it, for the opponent's turn (`Doppelgang.Agents.Hold`): the turn goes on
      # without it, and it is free once they act.
      {:hold, _} = course ->
        case Hold.held(view, course) do
          nil -> {[:nothing_to_hold], rest}
          hold -> {[], &through_their_turn(&1, &2, &3, holding: hold)}
        end

      {:then_attack, ids} ->
        forced = [forced_attack: {view.player, view.turn, ids}]
        {Enum.drop(actions, -1), &through_their_combat(&1, &2, &3, forced)}

      _ ->
        {actions, rest}
    end
  end

  # An imagined game that goes wrong (a position the rules agent can't play on) is an
  # option that can't be judged, never a crash of the real game.
  defp imagined(fun) do
    fun.()
  rescue
    _ -> :failed
  end

  defp act_all(s, []), do: {:ok, s}

  defp act_all(s, [action | rest]) do
    case Doppelgang.act(s, action) do
      {:ok, s} -> act_all(s, rest)
      {:error, _} -> :error
    end
  end

  @combat [
    :beginning_of_combat,
    :declare_attackers,
    :declare_blockers,
    :first_strike_damage,
    :combat_damage,
    :end_of_combat
  ]

  # Plays on until combat is over.
  defp rest_of_combat(s, view, decks) do
    play_until(s, decks, fn s -> s.turn != view.turn or s.step not in @combat end)
  end

  # Plays on through the opponent's next turn up to its second main phase: their attack, and
  # what the attack being judged left to block it.
  defp through_their_combat(s, view, decks, opts \\ []) do
    play_until(
      s,
      decks,
      fn s ->
        s.turn > view.turn + 1 or (s.turn == view.turn + 1 and s.step in [:main2, :end, :cleanup])
      end,
      20_000,
      [],
      opts
    )
  end

  # Plays on to the end of the next turn (the opponent's, seen from its own turn; its own, seen from theirs).
  defp through_their_turn(s, view, decks, opts),
    do: play_until(s, decks, fn s -> s.turn > view.turn + 1 end, 20_000, [], opts)

  # Plays on until the step the choice was made in has ended, both sides played by the
  # rule-based agent (without this lookahead).
  defp rest_of_step(s, view, decks) do
    play_until(s, decks, fn s -> s.turn != view.turn or s.step != view.step end)
  end

  defp play_until(s, decks, over, max \\ 20_000, extra \\ [], opts \\ []) do
    seats =
      Map.new(s.order, fn p ->
        other = Enum.find(s.order, &(&1 != p))

        agent = opts |> Keyword.get(:seats, %{}) |> Map.get(p, Rules)

        forced =
          case Keyword.get(opts, :forced_attack) do
            {^p, turn, ids} -> [forced_attack: {turn, ids}]
            _ -> []
          end

        forced =
          case Keyword.get(opts, :holding) do
            %{player: ^p} = hold -> [holding: hold] ++ forced
            _ -> forced
          end

        {p,
         {agent,
          agent.init(
            p,
            [deck: decks[p], opponent_deck: decks[other], consider: false] ++ forced ++ extra
          )}}
      end)

    Game.run(s, seats, until: over, max_decisions: max).state
  end

  # The value model: one given, the one saved at a path, or the project's saved model;
  # loaded once.
  defp model(%{} = model), do: model

  defp model(path) do
    case :persistent_term.get({__MODULE__, :model, path}, nil) do
      nil ->
        model = Value.load(path)
        :persistent_term.put({__MODULE__, :model, path}, model)
        model

      model ->
        model
    end
  end
end
