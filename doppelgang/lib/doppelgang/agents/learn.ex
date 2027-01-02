defmodule Doppelgang.Agents.Learn do
  @moduledoc """
  The learned bot's choices, all of them in one way (`learn: true`, off by default): every legal option the engine
  offers, looked into and liked.

  The rules still say first what they would do. That is the *prior*: where a deck's networks start from before they
  have learned more, no more than one option among the others. All the others are the engine's own list, none left out and
  none put last; where there are more than can be looked into, a lot decides that the networks' likings weight
  (`Doppelgang.Agents.Chooser`).

  Each option looked into is imagined from the current position, as `Doppelgang.Agents.Consider` does (played on by the
  rules, judged by the value network), and how much better the deck's option network likes it than the others is added
  (`Doppelgang.Agents.Student`). Who has the seat depends on what the network has shown to know (`Student.leads/3`):

    * it doesn't lead this kind of choice: the prior is replaced when another option beats it by
      `learn_margin:` (default 0.02, in chance of winning; casting and passing use `consider_margin:`), the liking counts
      `student_weight:` times, and what was made by hand (casting early, spending an answer) costs something;
    * it leads: its favourite among all legal options is where the choice starts, the best sum is taken without margin or
      costs (the network has what they measure among its inputs), and options it likes much less are seldom looked
      into.

  What can't be imagined is left to the network alone. In practice `Doppelgang.Agents.Perturb` explores the close
  calls, `vary:` of all decisions are drawn by lot, and some become lessons (`Doppelgang.Agents.Lessons`).

  `priority/4` has the plays and passing, `other/4` every other choice but attacks and blocks (weighed as whole plans,
  `Consider.plan/5`) and the opening hand (`Doppelgang.HandModel`). With `play_horizon: :their_turn` (default
  `:step`) plays are judged after the opponent's next turn, against the rest of the turn without them
  (`Consider.score/5`), and so are the other choices (`choice_horizon:`, by default the same). Needs both decklists.
  """

  alias Doppelgang.Agents.{Chooser, Consider, Early, Lessons, Perturb, Ready, Student, Tally}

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
    prior = if Early.waits?(view, choice, config), do: :pass, else: choice

    with true <- on?(config, :priority),
         true <- config.deck != nil and config.opponent_deck != nil,
         main? = Consider.window?(view, config.consider_steps),
         [_ | _] = plays <- Consider.plays(view, options) do
      view = view |> asking(:priority, %{}) |> signed(config, :priority)
      plays = view |> Chooser.distinct([prior | plays]) |> List.delete(:pass)
      lesson? = Lessons.take?(view, config, :priority, 3)
      led = led(view, [:pass | plays], prior, config, :priority, lesson?)
      start = if led, do: led.best, else: prior

      # (In other moments passing is in the draw: the better the networks like it, the seldomer a play is looked into.)
      candidates =
        if main? or lesson? or Ready.window(view, options) != [],
          do: [
            :pass
            | drawn(
                view,
                plays,
                start,
                Consider.looks(view, config.looks),
                config,
                :priority,
                led
              )
          ],
          else: drawn(view, [:pass | plays], nil, config.looks_aside, config, :priority, led)

      candidates = Enum.uniq([start | candidates])
      cost = fn c -> -Ready.cost(view, c, config) end

      {horizon, lines, margin} =
        if Ready.window(view, options) == [],
          do: {Map.get(config, :play_horizon, :step), &[[&1]], config.consider_margin},
          else: for_combat(view, config)

      lines =
        if match?([_, _ | _], candidates),
          do: with_rest(view, candidates, main?, config, lines),
          else: lines

      Tally.weighed(length(candidates), length(plays) + 1, if(led, do: :led, else: :looked))

      pick(view, candidates, config, %{
        kind: :priority,
        piece: :priority,
        start: start,
        prior: prior,
        led: led,
        lesson?: lesson?,
        margin: margin,
        bonus: cost,
        salt: 3,
        horizon: horizon,
        lines: lines,
        imagine?: true
      })
    else
      _ -> prior
    end
  end

  # What a play would cost by hand, among the inputs of a network that reads it, or is to learn it.
  defp signed(view, config, piece) do
    net = is_map(config.consider_model) && get_in(config.consider_model, [:student, piece])

    if (is_map(net) and net[:centred] == true) or Map.get(config, :teach_rate, 0.0) > 0,
      do: Map.put(view, :costs, &([0, 0] ++ Early.signs(view, &1, config))),
      else: view
  end

  # Where the network leads: what it likes of all options, and its favourite. A lesson leaves nothing out.
  defp led(view, options, prior, config, piece, lesson?) do
    with %{} = how <- Student.leads(config.consider_model, piece, view.asked.kind) do
      likings = Student.likings(config.consider_model, piece, view, options, prior)
      {best, top} = Enum.max_by(likings, &elem(&1, 1))

      Map.merge(how, %{
        likings: Map.new(likings),
        best: best,
        top: top,
        gap: if(lesson?, do: nil, else: how.gap)
      })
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
         drawn(
           then,
           plays,
           play,
           Consider.looks(view, Map.get(config, :follows, 3)),
           config,
           :priority,
           nil
         ) ++ [:pass]}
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

  # How often an option the network thinks hopeless is looked into all the same.
  @still 0.03

  # Of the options but `start` as many as are looked into: by lot, and where the network leads none it likes
  # much less than its favourite, but now and then.
  defp drawn(view, options, start, n, config, piece, nil) do
    liking = &Student.liking(config.consider_model, piece, view, &1)

    options |> List.delete(start) |> Chooser.drawn(n, liking, Chooser.seed(view, config, 29))
  end

  defp drawn(view, options, start, n, config, _piece, led) do
    options
    |> List.delete(start)
    |> Enum.filter(fn o ->
      led.gap == nil or led.likings[o] >= led.top - led.gap or
        :erlang.phash2({view.turn, view.next_id, view.player, o}, 1000) < 1000 * @still
    end)
    |> Chooser.drawn(n, &led.likings[&1], Chooser.seed(view, config, 29))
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
    piece = piece(kind)

    with true <- config.deck != nil and config.opponent_deck != nil and on?(config, piece),
         options = Chooser.distinct(view, [choice | options]),
         Tally.weighed(1, 1, :only),
         [_, _ | _] <- options do
      view = asking(view, kind, context)
      lesson? = Lessons.take?(view, config, kind, salt(piece))
      led = led(view, options, choice, config, piece, lesson?)
      start = if led, do: led.best, else: choice

      candidates = [
        start
        | drawn(
            view,
            options,
            start,
            Consider.looks(view, config.choices_looked),
            config,
            piece,
            led
          )
      ]

      Tally.weighed(length(candidates), length(options), if(led, do: :led, else: :looked))

      pick(view, candidates, config, %{
        kind: kind,
        piece: piece,
        start: start,
        prior: choice,
        led: led,
        lesson?: lesson?,
        margin: config.learn_margin,
        bonus: trade_up(view, piece, config),
        salt: salt(piece),
        horizon: Map.get(config, :choice_horizon) || Map.get(config, :play_horizon, :step),
        lines: &[[&1]],
        # Paying is asked a mana at a time, and looking ahead told the sources apart no better than the rules do, at
        # twice the time a game takes: there the networks alone weigh the options, and only lessons are looked into.
        imagine?: kind != :pay
      })
    else
      _ -> choice
    end
  end

  def other(_view, _decision, choice, _config), do: choice

  defp piece(kind) when kind in @own, do: kind
  defp piece(_kind), do: :choice

  @doc "`view` as the networks see it in a choice of `kind`: with what asks for it (the decision's `context`)."
  def asking(view, kind, context) do
    context = if is_map(context), do: context, else: %{}
    view = Map.put(view, :asked, Map.put(context, :kind, kind))

    if kind in [:priority, :attack, :block] or piece(kind) != :choice,
      do: view,
      else: Map.put(view, :deciding, kind)
  end

  # Tells the chances drawn at one position apart.
  defp salt(:target), do: 4
  defp salt(:discard), do: 5
  defp salt(:choice), do: 6

  defp pick(_view, [only], _config, _how), do: only

  defp pick(view, candidates, config, how) do
    lists = Enum.flat_map(candidates, how.lines)
    refine = {[how.start], if(how.led, do: 0.0, else: how.margin)}

    chances =
      if how.imagine?,
        do: view |> Consider.score(config, lists, how.horizon, refine: refine) |> best_lines(),
        else: []

    # What can't be imagined (a choice the guess has no place for) is left to the network alone.
    imagined? = List.keymember?(chances, how.start, 0)
    seen = if imagined?, do: chances, else: for(c <- candidates, do: {c, 0.5})

    if not imagined? do
      counts? = Student.counts?(config.consider_model, how.piece, how.kind)
      who = if how.led, do: :led, else: if(counts?, do: :liked, else: :start)
      Tally.weighed(length(candidates), length(candidates), who)
    end

    scored = liked(seen, view, config, how)
    chosen = best(scored, how)

    if how.lesson?,
      do: teach(view, lists, chosen, if(imagined?, do: chances, else: []), config, how)

    scored = if imagined?, do: Perturb.scale(scored, config, view, how.salt), else: scored
    choice = Chooser.varied(scored, config, view, how.salt) || best(scored, how)

    value =
      cond do
        imagined? -> with {_, v} <- List.keyfind(seen, choice, 0), do: v
        how.imagine? -> nil
        true -> :unknown
      end

    Lessons.remember(tag(config, how.piece), how.kind, view, choice, {how.prior, value}, config)
    choice
  end

  # The chances on the scale they are compared on, with what the networks like, and what was made by hand where they
  # don't lead.
  defp liked(seen, view, config, %{led: nil} = how) do
    scored = for {c, v} <- seen, do: {c, Consider.on_scale(config, v) + how.bonus.(c)}
    student_adjusted(scored, view, how.prior, config, how.piece)
  end

  defp liked(seen, _view, config, %{led: led}) do
    for {c, v} <- seen, do: {c, Consider.on_scale(config, v) + led.weight * led.likings[c]}
  end

  defp best(scored, how) do
    margin = if how.led, do: 0.0, else: how.margin

    with {_, sv} <- List.keyfind(scored, how.start, 0),
         {best, v} <- Enum.max_by(scored, &elem(&1, 1)),
         true <- best != how.start and v > sv + margin do
      best
    else
      _ -> how.start
    end
  end

  # A lesson: the same options on guesses of the hidden cards the choice wasn't made by.
  defp teach(view, lists, chosen, chances, config, how) do
    used = max(Map.get(config, :refine_worlds, 2), config.attack_worlds)

    deep =
      Map.merge(config, %{
        consider_worlds: config.teach_worlds,
        attack_worlds: config.teach_worlds,
        skip_worlds: used,
        teach_rate: 0.0
      })

    first = Map.new(chances)

    looked =
      for {c, v} <- view |> Consider.score(deep, lists, how.horizon) |> best_lines(),
          do: {c, Consider.on_scale(config, v), first[c] && Consider.on_scale(config, first[c])}

    Lessons.record(tag(config, how.piece), how.kind, view, looked, chosen, how.prior)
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
         true <- Student.counts?(model, piece, asked_kind(view)),
         [_ | _] = likings <-
           Student.likings(model, piece, view, Enum.map(scored, &elem(&1, 0)), prior) do
      for {{c, v}, {_, l}} <- Enum.zip(scored, likings), do: {c, v + weight * l}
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
