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
  than the others is added (`Doppelgang.Agents.Student`; not while it has had no lesson of this kind of choice), and it replaces the prior when the sum beats the prior's by
  `learn_margin:` (default 0.02, in chance of winning; casting and passing use `consider_margin:`). What can't be
  imagined is left to the network alone. `Doppelgang.Agents.Perturb` explores the close calls, and training changes them.

  `priority/4` has the plays and passing, `other/4` every other choice but attacks and blocks (weighed as whole plans,
  `Consider.plan/5`) and the opening hand (`Doppelgang.HandModel`). With `play_horizon: :their_turn` (default
  `:step`) plays are judged after the opponent's next turn, against the rest of the turn without them
  (`Consider.score/5`), and so are the other choices (`choice_horizon:`, by default the same). Needs both decklists.
  """

  alias Doppelgang.Agents.{Chooser, Consider, Perturb, Ready, Student, Tally}

  @doc "Whether `piece` (`:priority`, `:target`, `:discard`, `:block`) is scored: `learn:` is true or a list of pieces."
  def on?(%{learn: true}, _piece), do: true
  def on?(%{learn: pieces}, piece) when is_list(pieces), do: piece in pieces
  def on?(_config, _piece), do: false

  @doc """
  What to do with priority: the best of the legal plays and passing (`choice` is the rules'). Mana abilities are not
  among them: what to tap is asked when something is paid for. `looks:` (default 6) plays are looked into in the moments
  `consider_steps:` names, and `looks_aside:` (default 1) in any other.

  With an ability that readies its own permanent for combat on offer at the last moment before the attack or the blocks
  (`Ready.window/2`: crew, saddle), everything is played out through the combat it is for, such an ability with
  each of the attacks it could be for.
  """
  def priority(view, options, choice, config) do
    prior = if Doppelgang.Agents.Early.waits?(view, choice, config), do: :pass, else: choice

    with true <- on?(config, :priority),
         true <- config.deck != nil and config.opponent_deck != nil,
         main? = Consider.window?(view, config.consider_steps),
         [_ | _] = plays <- Consider.plays(view, options) do
      view = Map.put(view, :asked, %{kind: :priority})
      plays = view |> Chooser.distinct([prior | plays]) |> List.delete(:pass)

      # (In other moments passing is in the draw: the better the networks like it, the seldomer a play is looked into.)
      candidates =
        if main? or Ready.window(view, options) != [],
          do: [:pass | drawn(view, plays, prior, Map.get(config, :looks, 6), config, :priority)],
          else:
            drawn(view, [:pass | plays], nil, Map.get(config, :looks_aside, 1), config, :priority)

      candidates = Enum.uniq([prior | candidates])
      cost = fn c -> -Ready.cost(view, c, config) end

      {horizon, lines, margin} =
        if Ready.window(view, options) == [],
          do: {Map.get(config, :play_horizon, :step), &[[&1]], config.consider_margin},
          else: for_combat(view, config)

      lines =
        if match?([_, _ | _], candidates),
          do: with_rest(view, candidates, main?, config, lines),
          else: lines

      Tally.weighed(length(candidates), length(plays) + 1, :looked)
      pick(view, candidates, prior, margin, config, 3, horizon, :priority, cost, lines)
    else
      _ -> prior
    end
  end

  # Who plays on in an imagined game does what the rules would, so a course is given what it leaves open, each
  # worth the best of it: after a play that takes nothing away (a land drop) the plays there are then, the `follows:`
  # (default 3) looked into and passing; and where plays are not usually looked for, passing with each of them made at the next
  # moment they are. Otherwise a play would seem good because the rules would not make it later.
  defp with_rest(view, candidates, main?, config, lines) do
    free =
      for {play, then, options} <- Consider.free(view, config, List.delete(candidates, :pass)),
          into: %{} do
        plays = Chooser.distinct(then, Consider.plays(then, options))

        {play,
         drawn(then, plays, play, Map.get(config, :follows, 3), config, :priority) ++ [:pass]}
      end

    later = if main?, do: [], else: for(c <- candidates, c != :pass, do: [:pass, {:then_play, c}])

    fn
      :pass -> lines.(:pass) ++ later
      play -> lines.(play) ++ for(next <- Map.get(free, play, []), do: [play, next])
    end
  end

  # On its own turn each with the attacks it could be for, and worth the best of them.
  defp for_combat(view, config) do
    mine? = view.active == view.player

    lines =
      if mine? and Map.get(config, :ready_plans, true),
        do: &[[&1] | for(ids <- Ready.attacks(view, &1), do: [&1, {:then_attack, ids}])],
        else: &[[&1]]

    {if(mine?, do: :their_combat, else: :combat), lines, config.attack_margin}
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
         options = Chooser.distinct(view, [choice | options]),
         Tally.weighed(1, 1, :only),
         [_, _ | _] <- options do
      view = Map.put(view, :asked, Map.put(asked(context), :kind, kind))
      view = if piece == :choice, do: Map.put(view, :deciding, kind), else: view
      horizon = Map.get(config, :choice_horizon) || Map.get(config, :play_horizon, :step)
      n = Map.get(config, :choices_looked, 6)
      candidates = [choice | drawn(view, options, choice, n, config, piece)]
      bonus = trade_up(view, piece, config)
      Tally.weighed(length(candidates), length(options), :looked)

      # Paying is asked a mana at a time, and looking ahead told the sources apart no better than the rules do, at twice
      # the time a game takes: there the networks alone weigh the options, and of the many payments of a game only some
      # (`explore_paying:`) are varied and remembered, as lessons.
      paying? = kind == :pay
      varied? = not paying? or explored?(view, config)
      lines = if paying?, do: fn _ -> [] end, else: &[[&1]]
      config = if varied?, do: config, else: %{config | perturb: 0.0}
      margin = config.learn_margin

      best =
        pick(view, candidates, choice, margin, config, salt(piece), horizon, piece, bonus, lines)

      if piece == :choice and varied?,
        do: Student.remember(tag(config, :choice), view, best, choice, config)

      best
    else
      _ -> choice
    end
  end

  def other(_view, _decision, choice, _config), do: choice

  defp explored?(view, config) do
    key = {view.turn, view.next_id, view.player, view.mana}
    :erlang.phash2(key, 1000) < 1000 * Map.get(config, :explore_paying, 0.1)
  end

  defp asked(%{} = context), do: context
  defp asked(_context), do: %{}

  # Tells the chances drawn at one position apart.
  defp salt(:target), do: 4
  defp salt(:discard), do: 5
  defp salt(:choice), do: 6

  defp pick(_view, [only], _, _, _, _, _, _, _, _), do: only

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
         lines
       ) do
    lists = Enum.flat_map(candidates, lines)

    scored =
      for {c, v} <-
            best_lines(Consider.score(view, config, lists, horizon, refine: {[prior], margin})),
          do: {c, Consider.on_scale(config, v) + bonus.(c)}

    # What can't be imagined (a choice the guess has no place for) is left to the network alone.
    scored =
      if List.keymember?(scored, prior, 0) do
        scored
      else
        who =
          if Student.taught?(config.consider_model, piece, asked_kind(view)),
            do: :liked,
            else: :start

        Tally.weighed(length(candidates), length(candidates), who)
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
         true <- Student.taught?(model, piece, asked_kind(view)),
         preds = for({c, _} <- scored, do: Student.predict(model, piece, view, c, c == prior)),
         true <- Enum.all?(preds, &is_number/1) do
      mean = Enum.sum(preds) / length(preds)

      for({{c, v}, p} <- Enum.zip(scored, preds), do: {c, v + weight * (p - mean)})
    else
      _ -> scored
    end
  end

  defp asked_kind(view), do: view |> Map.get(:asked, %{}) |> Map.get(:kind)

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
end
