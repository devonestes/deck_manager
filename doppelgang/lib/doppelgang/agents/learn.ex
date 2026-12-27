defmodule Doppelgang.Agents.Learn do
  @moduledoc """
  The rule-based agent's main choices as scored options (`learn: true`, off by default).

  The rules still make their choice first; here it is the prior. Each alternative is imagined
  from the current position, as `Doppelgang.Agents.Consider` does (the rest of the step, or of
  combat for blocks, played out by the rules, judged by the value network), and an alternative
  replaces the rules' choice when its value beats the rules' by `learn_margin:` (default 0.02,
  in chance of winning; casting and passing use `consider_margin:`). So the value network
  decides every close call, `Doppelgang.Agents.Perturb` explores them, and training changes
  them.

  With `play_horizon: :their_turn` (default `:step`) plays are judged after the opponent's next
  turn, against the rest of the turn without them (`Consider.score/5`).

  Scored here: what to cast or activate, or to hold up (the plays and passing, in the windows
  `consider_steps:` names; abilities that ready their own permanent for combat, such as crew, right before the
  attack or the blocks instead, and at a cost when they come too late, `Doppelgang.Agents.Ready`), targets,
  discards, and every other choice a card gives (`other/4`). Attacks and blocks are scored in `Consider`.
  Needs both decklists.
  """

  alias Doppelgang.Agents.{Consider, Hold, Perturb, Ready, Student}

  @max_choices 5

  @doc "Whether `piece` (`:priority`, `:target`, `:discard`, `:block`) is scored: `learn:` is true or a list of pieces."
  def on?(%{learn: true}, _piece), do: true
  def on?(%{learn: pieces}, piece) when is_list(pieces), do: piece in pieces
  def on?(_config, _piece), do: false

  @doc """
  The rules' priority `choice` or a better play or `:pass`. With `:priority` every play and
  passing are weighed (which of them the rules chose is only the prior); `:spell` weighs only
  the plays against the rules' play, and `:hold` only passing against it.
  """
  def priority(view, options, choice, config) do
    spell? = on?(config, :priority) or on?(config, :spell)

    # Outside the moments plays are weighed in, a card that can be cast at any time waits for the next of them.
    choice =
      if spell? and Doppelgang.Agents.Early.waits?(view, choice, config),
        do: :pass,
        else: in_window(view, options, choice, config)

    ready(view, options, choice, config)
  end

  # An ability that readies its own permanent for combat (crew, saddle, a land that becomes a creature), at the last
  # moment before the attack or the blocks it could join (`Ready.window/2`): each against the rules' choice and
  # passing, played out through the combat it is for (on its own turn through the opponent's next combat too, as an
  # attack is judged).
  defp ready(view, options, choice, config) do
    with true <- on?(config, :priority) or on?(config, :spell),
         true <- config.deck != nil and config.opponent_deck != nil,
         [_ | _] = ready <- Ready.window(view, options),
         true <- choice == :pass or choice in ready do
      horizon = if view.active == view.player, do: :their_combat, else: :combat
      candidates = Enum.uniq(Enum.take(ready, @max_choices - 1) ++ [choice, :pass])

      # On its own turn each with the attacks it could be for, and worth the best of them.
      lines =
        if horizon == :their_combat and Map.get(config, :ready_plans, true),
          do: &[[&1] | for(ids <- Ready.attacks(view, &1), do: [&1, {:then_attack, ids}])],
          else: &[[&1]]

      none = fn _ -> 0.0 end
      margin = config.attack_margin
      pick(view, candidates, choice, margin, config, 7, horizon, :priority, none, lines)
    else
      _ -> choice
    end
  end

  defp in_window(view, options, choice, config) do
    spell? = on?(config, :priority) or on?(config, :spell)
    hold? = on?(config, :priority) or on?(config, :hold)
    all? = on?(config, :priority)

    with true <- (spell? or hold?) and config.deck != nil and config.opponent_deck != nil,
         # Before its own main phase only what the rules are about to do is weighed, against waiting.
         early? = Consider.early?(view, config.consider_steps),
         true <- Consider.window?(view, config.consider_steps) or (early? and choice != :pass),
         true <- choice == :pass or playable?(view, choice),
         true <- all? or choice != :pass do
      plays = if spell? and not early?, do: Consider.plays(view, options, config), else: []
      plays = if(choice == :pass or choice in plays, do: plays, else: [choice | plays])
      horizon = Map.get(config, :play_horizon, :step)

      # What can wait for the opponent's turn, kept for it with its mana (`Doppelgang.Agents.Hold`, `consider_holds:`):
      # where that would stop the play the rules are about to make (otherwise keeping it and going on are the same
      # move), with `:card` only when that play is the card itself.
      holds =
        case Map.get(config, :consider_holds, false) do
          on when on in [true, :card] and hold? and horizon == :their_turn and choice != :pass ->
            Enum.filter(
              Hold.options(view),
              &(&1 == {:hold, choice} or (on == true and Hold.stops?(view, &1, choice)))
            )

          _ ->
            []
        end

      candidates = Enum.take(plays, @max_choices) ++ holds ++ if(hold?, do: [:pass], else: [])

      case Enum.uniq(candidates) do
        [_, _ | _] = c ->
          cost = fn c -> -Ready.cost(view, c, config) end
          pick(view, c, choice, config.consider_margin, config, 3, horizon, :priority, cost)

        _ ->
          choice
      end
    else
      _ -> choice
    end
  end

  @doc """
  The rules' `choice` among `options` of a target or discard decision, or a better one.
  """
  def choice(view, options, choice, config, piece, salt) do
    with true <- on?(config, piece) and config.deck != nil and config.opponent_deck != nil,
         [_, _ | _] <- options,
         true <- choice in options do
      candidates = Enum.take([choice | List.delete(options, choice)], @max_choices)

      pick(
        view,
        candidates,
        choice,
        config.learn_margin,
        config,
        salt,
        :step,
        piece,
        trade_up(view, piece, config)
      )
    else
      _ -> choice
    end
  end

  # Choices with networks or a lookahead of their own (casting, targets, discards, combat, opening hands), and those
  # that only say how, not what: paying, and the order of things.
  @elsewhere [
               :priority,
               :target,
               :discard,
               :attack,
               :block,
               :mulligan,
               :bottom,
               :mana,
               :pay,
               :loop
             ] ++
               [
                 :order_triggers,
                 :order_top,
                 :order_bottom,
                 :assign_damage,
                 :tap_cost,
                 :opening_hand
               ]

  @doc """
  Every other choice (what to search for, X, modes, whether to do what one may, what to sacrifice, copy, keep, name,
  ...): the rules' `choice`, or the option the deck's network for them and the lookahead like better. No choice is
  left to a fixed rule alone.
  """
  def other(view, %{kind: kind, options: options}, choice, config)
      when kind not in @elsewhere and is_list(options) do
    with true <-
           config.deck != nil and config.opponent_deck != nil and on?(config, :choice),
         [_, _ | _] <- options,
         true <- choice in options do
      view = Map.put(view, :deciding, kind)

      best =
        pick(
          view,
          candidates(view, options, choice, config),
          choice,
          config.learn_margin,
          config,
          6,
          :step,
          :choice
        )

      Student.remember(tag(config, :choice), view, best, choice, config)
      best
    else
      _ -> choice
    end
  end

  def other(_view, _decision, choice, _config), do: choice

  # Too many options to look into each: the rules' own, then those the network likes best, then those worth most in
  # the deck; of a run of numbers (X) some from all of it.
  defp candidates(view, options, choice, config) do
    others = List.delete(options, choice)

    if match?([_, _, _, _, _ | _], others) and
         Enum.all?(others, &match?({_, n} when is_integer(n) and n < 100, &1)) and
         view.deciding in [:choose_x, :pay_times, :pay_energy_amount] do
      sorted = Enum.sort(others)
      n = length(sorted)

      [choice | for(k <- [0, div(n, 3), div(2 * n, 3), n - 1], do: Enum.at(sorted, k))]
      |> Enum.uniq()
    else
      ranked =
        if length(others) < @max_choices,
          do: others,
          else: Enum.sort_by(others, &(-Student.liking(config.consider_model, view, &1)))

      Enum.take([choice | ranked], @max_choices)
    end
  end

  defp pick(
         view,
         candidates,
         prior,
         margin,
         config,
         salt,
         horizon,
         piece,
         bonus \\ fn _ -> 0.0 end,
         lines \\ &[[&1]]
       ) do
    lists = Enum.flat_map(candidates, lines)

    scored =
      for {c, v} <-
            best_lines(Consider.score(view, config, lists, horizon, refine: {[prior], margin})),
          do: {c, Consider.on_scale(config, v) + bonus.(c)}

    # What can't be imagined (a choice the guess has no place for) is left to the network alone.
    scored =
      if piece == :choice and not List.keymember?(scored, prior, 0),
        do: for(c <- candidates, do: {c, 0.5}),
        else: scored

    # The teacher: the same options searched on more guesses of the hidden cards, for a share
    # of the decisions; its values are what the student learns.
    if Student.teach?(view, config, salt) do
      deep = %{config | consider_worlds: Map.get(config, :teach_worlds, 6), teach_rate: 0.0}

      # (A card kept for later is no option the student knows from passing: it isn't taught.)
      taught =
        view
        |> Consider.score(deep, Enum.reject(lists, &match?([{:hold, _} | _], &1)), horizon)
        |> best_lines()

      if length(taught) > 1, do: Student.record(tag(config, piece), view, taught, prior)
    end

    scored = student_adjusted(scored, view, prior, config, piece)
    scored = Perturb.scale(scored, config, view, salt)

    with {_, pv} <- List.keyfind(scored, prior, 0),
         {best, v} <- Enum.max_by(scored, &elem(&1, 1)),
         true <- best != prior and v > pv + margin do
      best
    else
      _ -> prior
    end
  end

  # Each candidate (the first choice of a course) with the value of its best course that could be imagined.
  defp best_lines(scored) do
    scored = for {[c | _], v} <- scored, v != nil, do: {c, v}

    for c <- scored |> Enum.map(&elem(&1, 0)) |> Enum.uniq() do
      {c, scored |> Enum.filter(&(elem(&1, 0) == c)) |> Enum.map(&elem(&1, 1)) |> Enum.max()}
    end
  end

  # Whose lesson it is, when several decks learn from the same games (`teach_as:`).
  defp tag(%{teach_as: id}, piece) when id != nil, do: {id, piece}
  defp tag(_config, piece), do: piece

  # The student's view of the options, centred, added to the search's values; unchanged when
  # the model has no student for the piece (its predictions are nil).
  @doc false
  def student_adjusted(scored, view, prior, config, piece) do
    weight = Map.get(config, :student_weight, 0.0)
    model = config.consider_model

    with true <- weight > 0 and is_map(model) and scored != [],
         preds = for({c, _} <- scored, do: Student.predict(model, piece, view, c, c == prior)),
         true <- Enum.all?(preds, &is_number/1) do
      mean = Enum.sum(preds) / length(preds)

      for({{c, v}, p} <- Enum.zip(scored, preds), do: {c, v + weight * (p - mean)})
    else
      _ -> scored
    end
  end

  # Trading up on mana (`trade_up:`, default 0 = off): a target worth more mana than the one
  # next to it gains `trade_up` per point of mana value (at most 6) when it's an opponent's
  # permanent, loses it when it's its own.
  defp trade_up(view, :target, %{trade_up: w}) when w > 0 do
    fn
      {:target, {:permanent, id}} ->
        case Enum.find(view.battlefield, &(&1.id == id)) do
          nil ->
            0.0

          o ->
            sign = if o.controller == view.player, do: -1, else: 1
            sign * w * min(Doppelgang.Card.mana_value(o.card), 6)
        end

      _ ->
        0.0
    end
  end

  defp trade_up(_view, _piece, _config), do: fn _ -> 0.0 end

  defp playable?(view, choice) do
    choice in Consider.plays(view, [choice])
  end
end
