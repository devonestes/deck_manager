defmodule Doppelgang.Agents.Learn do
  @moduledoc """
  The learned bot's choices, all of them in one way (`learn: true`, off by default): every legal option the engine
  offers, looked into and liked.

  The rules still say first what they would do. That is the *prior*: where a deck's networks start from before they
  have learned more, no more than one option among the others. All the others are the engine's own list, none left out and
  none put last; where there are more than can be looked into, a lot decides that the networks' likings weight
  (`Doppelgang.Agents.Chooser`).

  Each option looked into is imagined from the current position, as `Doppelgang.Agents.Consider` does (played on by the
  rules, judged by the value network), `student_weight:` times how much better the deck's option network likes it
  than the others is added (`Doppelgang.Agents.Student`), and it replaces the prior when the sum beats the prior's by
  `learn_margin:` (default 0.02, in chance of winning; casting and passing use `consider_margin:`). What can't be
  imagined is left to the network alone. `Doppelgang.Agents.Perturb` explores the close calls, and training changes them.

  `priority/4` has the plays and passing, `other/4` every other choice but attacks and blocks (weighed as whole plans,
  `Consider.plan/5`) and the opening hand (`Doppelgang.HandModel`). With `play_horizon: :their_turn` (default
  `:step`) plays are judged after the opponent's next turn, against the rest of the turn without them
  (`Consider.score/5`), and so are the other choices (`choice_horizon:`, by default the same). Needs both decklists.
  """

  alias Doppelgang.Agents.{Chooser, Consider, Perturb, Ready, Student, Tally}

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
         true <- Consider.window?(view, config.consider_steps),
         true <- choice == :pass or playable?(view, choice),
         true <- all? or choice != :pass do
      plays = if spell?, do: Consider.plays(view, options, config), else: []
      plays = if(choice == :pass or choice in plays, do: plays, else: [choice | plays])
      horizon = Map.get(config, :play_horizon, :step)

      candidates = Enum.take(plays, @max_choices) ++ if(hold?, do: [:pass], else: [])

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

  # The option itself first, and of the others as many as are looked into.
  defp drawn(view, options, prior, n, config, piece) do
    liking = fn option ->
      Student.predict(config.consider_model, piece, view, option, false) || 0.5
    end

    options
    |> List.delete(prior)
    |> Chooser.drawn(n, liking, Chooser.seed(view, config, 29))
  end

  # Choices made elsewhere: what to do with priority (`priority/4`), attacks and blocks (`Consider.plan/5`) and the opening
  # hand, which has networks of its own.
  @elsewhere [:priority, :attack, :block, :mulligan, :bottom, :play_or_draw]

  # Kinds of choice with a network of their own; all others share one.
  @own [:target, :discard]

  @doc """
  Every other choice (targets, what to discard, tap, sacrifice or pay with, what to search for, X, modes, whether to
  do what one may, in which order, ...): the best of the legal options; `choice` is the rules'. `choices_looked:`
  (default 6) are looked into besides it.
  """
  def other(view, %{kind: kind, options: options, context: context}, choice, config)
      when kind not in @elsewhere and is_list(options) do
    piece = if kind in @own, do: kind, else: :choice

    with true <- config.deck != nil and config.opponent_deck != nil and on?(config, piece),
         true <- kind != :pay,
         [_, _ | _] = options <- Chooser.distinct(view, [choice | options]) do
      view = Map.put(view, :asked, Map.put(asked(context), :kind, kind))
      view = if piece == :choice, do: Map.put(view, :deciding, kind), else: view
      horizon = Map.get(config, :choice_horizon) || Map.get(config, :play_horizon, :step)
      n = Map.get(config, :choices_looked, 6)
      candidates = [choice | drawn(view, options, choice, n, config, piece)]
      bonus = trade_up(view, piece, config)
      Tally.weighed(length(candidates), length(options), :looked)

      best =
        pick(
          view,
          candidates,
          choice,
          config.learn_margin,
          config,
          salt(piece),
          horizon,
          piece,
          bonus
        )

      if piece == :choice,
        do: Student.remember(tag(config, :choice), view, best, choice, config)

      best
    else
      _ -> choice
    end
  end

  def other(_view, _decision, choice, _config), do: choice

  defp asked(%{} = context), do: context
  defp asked(_context), do: %{}

  # Tells the chances drawn at one position apart.
  defp salt(:target), do: 4
  defp salt(:discard), do: 5
  defp salt(:choice), do: 6

  defp pick(
         view,
         candidates,
         prior,
         margin,
         config,
         salt,
         horizon,
         piece,
         bonus,
         lines \\ &[[&1]]
       ) do
    lists = Enum.flat_map(candidates, lines)

    unless piece in [:target, :discard, :choice],
      do: Tally.weighed(length(candidates), nil, :looked)

    scored =
      for {c, v} <-
            best_lines(Consider.score(view, config, lists, horizon, refine: {[prior], margin})),
          do: {c, Consider.on_scale(config, v) + bonus.(c)}

    # What can't be imagined (a choice the guess has no place for) is left to the network alone.
    scored =
      if List.keymember?(scored, prior, 0) do
        scored
      else
        Tally.weighed(length(candidates), length(candidates), :liked)
        for c <- candidates, do: {c, 0.5 + bonus.(c)}
      end

    # The teacher: the same options searched on more guesses of the hidden cards, for a share
    # of the decisions; its values are what the student learns.
    if Student.teach?(view, config, salt) do
      deep = %{config | consider_worlds: Map.get(config, :teach_worlds, 6), teach_rate: 0.0}

      taught = view |> Consider.score(deep, lists, horizon) |> best_lines()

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
