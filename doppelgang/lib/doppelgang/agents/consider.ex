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

  Attacks the same way (`consider_attacks:`, on by default), and blocks with `learn:`: at the first
  declaration of a combat it weighs every legal attack while there are few, and searches among more (`plan/5`),
  what each creature attacks (506.3) included; the best is made if it beats the rules' own by `attack_margin:` (default
  `consider_margin:`). Each is
  played out through the opponent's next combat (`attack_horizon:
  :their_combat`, the default), so an attack that leaves it open to the swing
  back is judged after the swing back, or only to the end of its own combat
  (`:combat`). Looking a whole turn ahead, one guess at the opponent's hidden
  cards decides too much, so attacks are judged on `attack_worlds:` guesses
  (default 3).

  Blocks are played on through the blocker's own next combat (`block_horizon: :next_combat`, the default: what a creature
  kept out of a fight does then counts, and what dies in it is missing there) or to the end of this one (`:combat`),
  on `block_worlds:` guesses (default 3).

  Replays (`replay_attacks:`, `replay_blocks:`, `replay_plays:`, off by
  default): attacks, blocks, and plays in the windows above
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
  alias Doppelgang.Agents.{Chooser, Lessons, Perturb, Ready, Rules, Student, Tally}

  # How much is imagined in few games (`work/0`): about five times the usual.
  @much 6_000_000
  # Plays looked into, by lot if there are more.
  @plays 6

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
         [_ | _] = plays <- Chooser.distinct(view, plays(view, options)) do
      best(
        view,
        Chooser.drawn(plays, @plays, fn _ -> 0.5 end, Chooser.seed(view, config, 3)),
        config
      )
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

  @doc """
  The game (`Doppelgang.State`) after each of `lines` (lists of actions), played on by the rules until `over?`, all on one guess of the hidden
  cards; nil for a line that can't be imagined, `[]` when nothing can. `opts`: options of the players from there on.
  """
  def leaves(view, config, lines, over?, opts) do
    with {s, decks} <- one_guess(view, config) do
      for line <- lines, do: played_on(act_all(s, line), decks, over?, opts)
    else
      _ -> []
    end
  end

  @doc """
  As `leaves/5` for each of `options` of a decision half way through a play, a second decision of its own of kind `sort` that follows
  at once weighed with it: `[{option, state}]`, at most `most` of them.
  """
  def ways(view, config, options, sort, most, over?, opts) do
    with {s, decks} <- one_guess(view, config) do
      first = for o <- options, {:ok, s} <- [act_all(s, [o])], do: {o, s}
      each = max(div(most, max(length(first), 1)), 2)

      lines =
        for {o, s} <- first, next <- followed(s, view.player, sort, each), do: {o, next}

      for {o, s} <- Enum.take(lines, most), do: {o, played_on({:ok, s}, decks, over?, opts)}
    else
      _ -> []
    end
  end

  defp followed(s, me, sort, each) do
    case Doppelgang.decision(s) do
      %{kind: ^sort, player: ^me, options: [_, _ | _] = options} ->
        for o <- Enum.take(options, each), {:ok, s} <- [act_all(s, [o])], do: s

      _ ->
        [s]
    end
  end

  defp one_guess(view, config) do
    me = view.player
    them = Enum.find(view.order, &(&1 != me))
    decks = %{me => config.deck, them => config.opponent_deck}
    rng = :rand.seed_s(:exsss, {view.turn, view.next_id, me + 13})

    with false <- too_big?(view, config), [s] <- guess(view, decks, rng, 1), do: {s, decks}
  end

  defp played_on({:ok, s}, decks, over?, opts) do
    case imagined(fn -> play_until(s, decks, over?, @resolve_decisions, [plan: false] ++ opts) end) do
      %{} = s -> s
      _ -> nil
    end
  end

  defp played_on(_error, _decks, _over?, _opts), do: nil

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
            # Before its own main phase nothing is looked for: it comes with a card and a land more.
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

  @doc "The plays among `options`: everything but passing and mana abilities, which are for paying."
  def plays(view, options) do
    Enum.filter(options, fn
      {:activate, id, i} -> not mana_ability?(view, id, i)
      option -> is_tuple(option)
    end)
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

  # All plans are looked into up to this many; of more this many are drawn to start with, and this many steps made from
  # the best of them, of this many plans each. Then as many go on to the other guesses of the hidden cards.
  @all_plans 16
  @drawn_plans 6
  @steps 2
  @step_plans 4
  @final_plans 4
  # Where the network leads it likes this many times as many before any is looked into, and of those so many are.
  @liked_times 4
  @looked_plans 8
  # A lesson's plans.
  @taught_plans 8

  @doc """
  The attack or the blocks to make (`decision`, the first declaration of a combat), as a list of the engine's options,
  or nil when nothing can be imagined: `proposed`, the rules' plan, or one that beats it by `attack_margin:`.

  Every legal plan is looked into while there are few, and of more some drawn by lot and then those one piece away from
  the best (`Doppelgang.Agents.Chooser`); first on one guess of the hidden cards, then the best of them on the
  others. `cost` is what a plan is charged, in chance of winning.

  Where the deck's network leads (`Doppelgang.Agents.Student.leads/3`) it likes the plans first, many more of them, and
  only those near its favourite are looked into; nothing is charged, and the favourite is where the choice starts. What the
  costs measure is among its inputs (`signs`).
  """
  def plan(
        view,
        %{kind: kind} = decision,
        proposed,
        config,
        cost \\ fn _ -> 0.0 end,
        signs \\ fn _ -> [0, 0] end
      ) do
    with true <- weighed?(kind, config) and config.deck != nil and config.opponent_deck != nil,
         [_ | _] <- List.delete(decision.options, :done),
         {state, _} <- one_guess(view, config),
         %{kind: ^kind} <- Doppelgang.decision(state) do
      salt = if kind == :attack, do: 1, else: 2
      rng = Chooser.seed(view, config, salt)
      proposed = Chooser.arranged(state, proposed, rng)
      few = looks(view, @looked_plans)
      {first, others, margin} = judges(view, kind, config)
      others = if few > 1, do: others
      scale = judged(config, replayed?(kind, config))

      worth = fn judge, plan ->
        with v when v != nil <- judge.(plan ++ [:done]), do: on_scale(scale, v)
      end

      seen =
        view
        |> Map.put(:asked, %{kind: kind})
        |> Map.put(:costs, fn {:plan, p} -> signs.(p) ++ [0, 0, 0, 0] end)

      lesson? = Lessons.take?(view, config, kind, salt)
      led = Student.leads(config.consider_model, kind, kind)
      model = config.consider_model

      likes = fn plans ->
        for {{:plan, p}, l} <-
              Student.likings(model, kind, seen, Enum.map(plans, &{:plan, &1}), {:plan, proposed}),
            do: {p, l}
      end

      # Where a choice starts, `[{plan, value by itself}]`, and what is added to the value of each.
      {start, looked, legal, adds} =
        if led do
          {plans, legal} =
            Chooser.liked_plans(state, view, proposed, likes, @all_plans, @liked_times, rng)

          likings = Map.new(likes.(plans))
          {best, top} = Enum.max_by(likings, &elem(&1, 1))
          gap = if lesson?, do: nil, else: led.gap

          near =
            plans
            |> Enum.filter(&(gap == nil or likings[&1] >= top - gap))
            |> Enum.sort_by(&likings[&1], :desc)
            |> Enum.take(few)

          # (With one left there is nothing to compare.)
          looked =
            if match?([_], near),
              do: [{best, 0.0}],
              else: for(p <- near, v = worth.(first, p), do: {p, v})

          {best, looked, legal, &(led.weight * likings[&1])}
        else
          charged = &with(v when v != nil <- worth.(first, &1), do: v - cost.(&1))
          {looked, legal} = plans(state, view, proposed, charged, few, rng)
          {proposed, for({p, v} <- looked, do: {p, v + cost.(p)}), legal, &(-cost.(&1))}
        end

      Tally.weighed(length(looked), legal, if(led, do: :led, else: :looked))

      values =
        if match?([_], looked),
          do: looked,
          else: finals(looked, start, adds, others && (&worth.(others, &1)), worlds(kind, config))

      scored = for {p, v} <- values, do: {p, v + adds.(p)}
      margin = if led, do: 0.0, else: margin
      chosen = best_plan(scored, start, margin)

      if lesson? and chosen != nil,
        do: teach(seen, kind, config, {looked, values}, {chosen, start, proposed}, worth)

      scored = Perturb.scale(scored, config, view, salt)
      plan = Chooser.varied(scored, config, view, salt) || best_plan(scored, start, margin)

      if plan != nil do
        # (Of the only one left nobody asked what it is worth.)
        value =
          if led != nil and match?([_], looked),
            do: :unknown,
            else: with({_, v} <- List.keyfind(values, plan, 0), do: chance_of(scale, v))

        Lessons.remember(
          tag(config, kind),
          kind,
          seen,
          {:plan, plan},
          {{:plan, proposed}, value},
          config
        )
      end

      plan
    else
      _ -> nil
    end
  end

  # A lesson from plans: those compared at the end, and others looked into, on guesses the choice wasn't made by.
  defp teach(view, kind, config, {looked, values}, {chosen, start, proposed}, worth) do
    others = for {p, _} <- looked, not List.keymember?(values, p, 0), do: p
    plans = Enum.uniq([chosen, start, proposed] ++ Enum.map(values, &elem(&1, 0)) ++ others)
    plans = for p <- plans, List.keymember?(looked, p, 0), do: p
    used = Map.put(config, :skip_worlds, worlds(kind, config))
    judge = valuer(view, used, rest(kind, config), config.teach_worlds)

    taught =
      for p <- Enum.take(plans, @taught_plans), deep = worth.(judge, p), deep != nil do
        {_, first} = List.keyfind(values, p, 0) || List.keyfind(looked, p, 0)
        {{:plan, p}, deep, first}
      end

    Lessons.record(tag(config, kind), kind, view, taught, {:plan, chosen}, {:plan, proposed})
  end

  defp tag(%{teach_as: id}, piece) when id != nil, do: {id, piece}
  defp tag(_config, piece), do: piece

  # What `on_scale/2` made of a chance, back.
  defp chance_of(%{compare: :chance}, v), do: v
  defp chance_of(_config, v), do: 1 / (1 + :math.exp(-4 * (v - 0.5)))

  defp weighed?(:attack, config), do: config.consider and config.consider_attacks
  defp weighed?(:block, config), do: config.plan_blocks

  defp replayed?(:attack, config), do: config.replay_attacks
  defp replayed?(:block, config), do: config.replay_blocks

  defp worlds(:attack, config), do: config.attack_worlds
  defp worlds(:block, config), do: Map.get(config, :block_worlds) || config.consider_worlds

  # How a plan is judged on the first guess of the hidden cards, and on the others (nil if there are none).
  defp judges(view, kind, config) do
    if replayed?(kind, config) do
      {replayer(view, config), nil, config.replay_margin}
    else
      rest = rest(kind, config)
      more = worlds(kind, config) - 1
      others = if more > 0, do: valuer(view, Map.put(config, :skip_worlds, 1), rest, more)
      {valuer(view, config, rest, 1), others, config.attack_margin}
    end
  end

  defp rest(kind, config) do
    if (kind == :attack and config.attack_horizon == :combat) or
         (kind == :block and Map.get(config, :block_horizon, :next_combat) != :next_combat),
       do: &rest_of_combat/4,
       else: &through_their_combat/4
  end

  # `{[{plan, value}], how many plans are legal}`, those that can be imagined: a number over `@all_plans` only says
  # that there are more.
  defp plans(state, view, proposed, worth, few, rng) do
    alike = Chooser.alike(view)
    key = &Chooser.key(&1, alike)

    look = fn plans, seen ->
      for p <- plans, v = worth.(p), v != nil, reduce: seen do
        seen -> Map.put_new(seen, key.(p), {p, v})
      end
    end

    case Chooser.every(state, @all_plans, alike) do
      :many ->
        pieces = Chooser.pieces(state)
        longest = pieces |> Enum.uniq_by(&elem(&1, 1)) |> length()
        {drawn, rng} = Chooser.some(state, min(few, @drawn_plans), longest, rng)
        start = [proposed, [], Chooser.arranged(state, pieces, rng) | drawn]
        seen = look.(Enum.uniq_by(start, key), %{})

        {seen, _} =
          Enum.reduce(1..if(few < @looked_plans, do: 0, else: @steps)//1, {seen, rng}, fn _,
                                                                                          {seen,
                                                                                           rng} ->
            case best_of(seen) do
              nil ->
                {seen, rng}

              best ->
                {near, rng} = Chooser.near(state, best, pieces, @step_plans, rng)
                new = near |> Enum.uniq_by(key) |> Enum.reject(&Map.has_key?(seen, key.(&1)))
                {look.(new, seen), rng}
            end
          end)

        {Map.values(seen), max(map_size(seen), @all_plans + 1)}

      plans ->
        some =
          if few < @looked_plans, do: Chooser.drawn(plans, few, fn _ -> 0.5 end, rng), else: plans

        {Map.values(look.([proposed | some], %{})), length(plans)}
    end
  end

  defp best_of(seen) when map_size(seen) == 0, do: nil
  defp best_of(seen), do: seen |> Map.values() |> Enum.max_by(&elem(&1, 1)) |> elem(0)

  # The best plans so far, the one the choice starts at among them, judged on the other guesses too.
  defp finals(looked, _start, _adds, nil, _worlds), do: looked

  defp finals(looked, start, adds, others, worlds) do
    {mine, rest} = Enum.split_with(looked, &(elem(&1, 0) == start))

    best =
      rest |> Enum.sort_by(fn {p, v} -> v + adds.(p) end, :desc) |> Enum.take(@final_plans - 1)

    for {plan, v} <- mine ++ best,
        w = others.(plan),
        w != nil,
        do: {plan, (v + w * (worlds - 1)) / worlds}
  end

  defp best_plan([], _proposed, _margin), do: nil

  defp best_plan(scored, proposed, margin) do
    planned = Enum.find_value(scored, fn {p, v} -> if p == proposed, do: v end)
    {best, v} = Enum.max_by(scored, &elem(&1, 1))
    if planned == nil or v > planned + margin, do: best, else: proposed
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
    value = valuer(view, config, &through_their_turn/4, config.consider_worlds)
    wait = [seats: %{me => Doppelgang.Agents.Waiting}]

    waiting =
      valuer(view, config, &through_their_turn(&1, &2, &3, wait ++ &4), config.consider_worlds)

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
        value = valuer(view, config, &through_their_turn/4, config.consider_worlds)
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
        :combat -> {&rest_of_combat/4, config.consider_worlds}
        :their_combat -> {&through_their_combat/4, config.attack_worlds}
        _ -> {&rest_of_step/4, config.consider_worlds}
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

  defp best(view, plays, config) do
    scale = judged(config, config.replay_plays)

    {value, margin} =
      if config.replay_plays,
        do: {replayer(view, config), config.replay_margin},
        else:
          {valuer(view, config, &rest_of_step/4, config.consider_worlds), config.consider_margin}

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
  defp valuer(view, config, rest, worlds) do
    if too_big?(view, config), do: fn _ -> nil end, else: valuer_of(view, config, rest, worlds)
  end

  # What it costs to imagine a game grows with the permanents in play (every rule looks at each
  # of them): past `consider_max_permanents:` a position isn't imagined, so none of its options
  # can be judged and the rules choose. A board stall is the position that gets that big.
  defp too_big?(view, config) do
    permanents = length(view.battlefield)
    permanents > config.consider_max_permanents or (permanents > 30 and work() > 3 * @much)
  end

  defp valuer_of(view, config, rest, worlds) do
    me = view.player
    them = Enum.find(view.order, &(&1 != me))
    decks = %{me => config.deck, them => config.opponent_deck}
    model = model(config.consider_model)
    rng = :rand.seed_s(:exsss, {view.turn, view.next_id, me + 1})

    # (The guesses after those already used, when more are asked for: `refined/5`.)
    skip = Map.get(config, :skip_worlds, 0)

    # (No guesses if the decklists can't account for what has been seen: then nothing can be judged.)
    guesses = view |> guess(decks, rng, skip + worlds) |> Enum.drop(skip)

    fn actions ->
      {actions, rest, opts} = planned(actions, rest, view)

      scores =
        for s <- if(guesses == [], do: [nil], else: guesses) do
          chance = fn ->
            case s && act_all(s, actions) do
              {:ok, s} -> chance(config, model, rest.(s, view, decks, opts), me, unseen(s, me))
              _ -> nil
            end
          end

          with :failed <- imagined(chance), do: nil
        end

      if nil in scores, do: nil, else: Enum.sum(scores) / length(scores)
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
  # would attack with: an attack and what is readied for it, weighed as one plan. One that ends in `{:then_play, play}`
  # is played on with that play made as soon as it can be at one of the next moments plays are looked for in.
  defp planned(actions, rest, view) do
    case List.last(actions) do
      {:then_attack, ids} ->
        forced = [forced_attack: {view.player, {view.turn, ids}}]
        {Enum.drop(actions, -1), &through_their_combat/4, forced}

      {:then_play, play} ->
        {Enum.drop(actions, -1), rest, [then_play: {view.player, play}]}

      _ ->
        {actions, rest, []}
    end
  end

  @doc """
  What can be done next after each of `plays` that leaves everything else as it was: no stack, and the player still has
  priority (a land drop, 116.2). `[{play, view then, options then}]`; a play that uses the stack isn't among them.
  """
  def free(view, config, plays) do
    with {s, _} <- one_guess(view, config) do
      for play <- plays,
          {:ok, next} <- [act_all(s, [play])],
          next.stack == s.stack,
          %{kind: :priority, player: me, options: options} when me == view.player <-
            [Doppelgang.decision(next)],
          do: {play, Doppelgang.view(next, view.player), options}
    else
      _ -> []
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
  defp rest_of_combat(s, view, decks, opts) do
    over = fn s -> s.turn != view.turn or s.step not in @combat end
    play_until(s, decks, over, 20_000, [], opts)
  end

  # Plays on through the opponent's next turn up to its second main phase: their attack, and
  # what the attack being judged left to block it.
  defp through_their_combat(s, view, decks, opts) do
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
  defp rest_of_step(s, view, decks, opts) do
    over = fn s -> s.turn != view.turn or s.step != view.step end
    play_until(s, decks, over, 20_000, [], opts)
  end

  defp play_until(s, decks, over, max \\ 20_000, extra \\ [], opts \\ []) do
    seats =
      Map.new(s.order, fn p ->
        other = Enum.find(s.order, &(&1 != p))

        agent = opts |> Keyword.get(:seats, %{}) |> Map.get(p, Rules)

        forced = for key <- [:forced_attack, :then_play], {^p, x} <- [opts[key]], do: {key, x}

        {p,
         {agent,
          agent.init(
            p,
            [deck: decks[p], opponent_deck: decks[other], consider: false] ++
              forced ++ extra ++ [outcome: :late]
          )}}
      end)

    run = Game.run(s, seats, until: over, max_decisions: max)
    worked(run.decisions * (length(run.state.battlefield) + 10))
    run.state
  end

  ## How much has been imagined in this game

  @work {__MODULE__, :work}
  defp worked(more) do
    {turn, sum} = Process.get(@work, {0, 0})
    Process.put(@work, {turn, sum + more})
  end

  # (Before each choice of a game: one that is at an earlier turn is another game's.)
  defp look_up(view) do
    case Process.get(@work) do
      {turn, _} when turn <= view.turn -> Process.put(@work, {view.turn, work()})
      _ -> Process.put(@work, {view.turn, 0})
    end
  end

  @doc "How much has been imagined in the game this process plays (choices imagined times permanents on the table)."
  def work, do: @work |> Process.get({0, 0}) |> elem(1)

  @doc """
  `n` options looked into, or fewer, at least one, in a game in which much has been imagined already: a board stall of sixty turns
  would take minutes, and nothing in it is as urgent. What is looked into is still drawn from all there is.
  """
  def looks(view, n) do
    look_up(view)
    if work() > @much, do: max(div(n * @much, work()), 1), else: n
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
