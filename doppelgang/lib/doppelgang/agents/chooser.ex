defmodule Doppelgang.Agents.Chooser do
  @moduledoc """
  Which options of a choice are looked into, the same way for every kind of choice: all of them while they are few. Of
  more, some drawn by lot, those the deck's network likes with a better chance, so what gets more attention is learned
  and nothing legal is never looked at. No rule takes an option away or puts it last.

  Options that come to the same thing (two untapped Forests, two copies of a card in hand) count as one
  (`distinct/2`).

  A choice made of pieces (an attack, blocks: one creature at a time, then `:done`) is weighed as a whole, by *plans*:
  lists of the engine's own options in an order it accepts. What is legal is asked of the engine after every piece,
  so a creature that can't attack alone is in the plans where it isn't alone. `every/3` has all plans while they are few;
  of more, `some/4` draws a few, and `near/5` changes one piece of a good one, so the best is found step by step.
  """

  alias Doppelgang.Agents.Option

  # How far apart two likings (chances of winning) must be for the lot to hardly matter.
  @warmth 0.05
  # Likings asked for at most in one choice.
  @asked 64
  # An attack or a block has no more pieces than this (a safeguard: every walk ends).
  @longest 200

  @doc "A random state for the choice `view` is at: the same position is always treated alike."
  def seed(view, config, salt) do
    key = {Map.get(config, :perturb_seed, 0), view.turn, view.next_id, view.player, salt}
    :rand.seed_s(:exsss, {:erlang.phash2(key, 268_435_456), view.turn, salt})
  end

  @doc "`options` with one of each that come to the same thing: the first."
  def distinct(view, options) do
    alike = alike(view)
    Enum.uniq_by(options, alike)
  end

  @doc """
  A function that says what an option comes to: the option with what each object is and how it stands in place of its
  id. An object that something else refers to (an effect, an attachment, a fight, the stack) is only like itself.
  """
  def alike(view) do
    marked = marked(view)
    known = Map.new(seen(view), &{&1.id, &1})

    fn option ->
      case Option.groups(option) do
        [] ->
          option

        groups ->
          kinds = for ids <- groups, do: Enum.map(ids, &like(&1, known, marked))
          {elem(option, 0), kinds, others(option)}
      end
    end
  end

  # What else an option says than its first ids.
  defp others(option) when tuple_size(option) > 2,
    do: option |> Tuple.to_list() |> Enum.drop(2) |> plain(option)

  defp others(option), do: if(elem(option, 0) == :assign, do: option, else: nil)

  defp plain(_rest, {tag, _, _}) when tag in [:attack, :block, :scry, :surveil], do: nil
  defp plain(rest, _option), do: rest

  defp like(id, known, marked) do
    case known do
      %{^id => o} when not is_map_key(marked, id) ->
        {o.card, o.owner, o.controller, o.tapped, o.damage, o.summoning_sick, o.counters, o.token,
         o.attached_to, o.class_level, o.chosen, o.modes,
         {o.x, o.kicked, o.flashback, o.cast_from}}

      _ ->
        id
    end
  end

  defp seen(view) do
    view.hand ++
      view.battlefield ++ view.players[view.player].graveyard ++ Map.get(view, :shown, [])
  end

  defp marked(view) do
    attached = for %{attached_to: id} when id != nil <- view.battlefield, do: id
    affected = for %{object: id} <- view.effects, do: id
    fighting = Enum.flat_map(view.blocks, &Tuple.to_list/1) ++ Enum.map(view.attackers, &id_of/1)

    stack =
      for o <- view.stack,
          id <- [
            o.ability && Map.get(o.ability, :source)
            | for({_, id} <- List.wrap(o.targets), do: id)
          ],
          do: id

    Map.new(
      attached ++ affected ++ fighting ++ stack ++ Map.keys(Map.get(view, :exiled_by, %{})),
      &{&1, true}
    )
  end

  defp id_of(attacker) when is_tuple(attacker), do: elem(attacker, 0)
  defp id_of(attacker), do: attacker

  @doc """
  `n` of `options` at most: all if there are no more, else drawn by lot without putting back, each with a chance that
  grows with how much it is liked (`liking`, a function that gives a chance of winning).
  """
  def drawn(options, n, _liking, _rng) when length(options) <= n, do: options

  def drawn(options, n, liking, rng) do
    # (Of hundreds, as the ways to divide damage can be, the networks are asked about some, drawn evenly.)
    {options, rng} = if length(options) > @asked, do: shuffled(options, rng), else: {options, rng}
    options = Enum.take(options, @asked)

    options |> Enum.map(&{&1, liking.(&1)}) |> lot(n, rng)
  end

  defp lot(valued, n, rng) do
    {keyed, _} =
      Enum.map_reduce(valued, rng, fn {option, value}, rng ->
        {u, rng} = :rand.uniform_s(rng)
        {{value / @warmth - :math.log(-:math.log(max(u, 1.0e-12))), option}, rng}
      end)

    keyed |> Enum.sort_by(&elem(&1, 0), :desc) |> Enum.take(n) |> Enum.map(&elem(&1, 1))
  end

  @doc """
  In practice: one of `scored` (`[{option, value}]`) drawn by lot in `vary:` of all decisions, the better ones with the
  better chance, so that there are games in which something else was done than what seemed best. Nil in the others.
  """
  def varied(scored, config, view, salt) do
    share = Map.get(config, :vary, 0.0)

    if share > 0 and match?([_, _ | _], scored) do
      {roll, rng} = view |> seed(config, {:vary, salt} |> :erlang.phash2()) |> :rand.uniform_s()
      if roll < share, do: scored |> lot(1, rng) |> hd()
    end
  end

  ## Plans

  @doc """
  Every plan for the decision `state` waits at, each once (`alike`, `alike/1`: two tokens that are the same are one), or `:many` if there are more than
  `most`.
  """
  def every(state, most, alike) do
    kind = Doppelgang.decision(state).kind
    walk([{[], state}], MapSet.new([[]]), [], {kind, most, alike})
  end

  defp walk(_open, _reached, done, {_, most, _}) when length(done) > most, do: :many
  defp walk([], _reached, done, _), do: done |> Enum.reverse() |> Enum.map(&Enum.reverse/1)

  defp walk([{plan, state} | open], reached, done, {kind, most, alike} = how) do
    options = offered(state, kind)
    done = if :done in options, do: [plan | done], else: done

    {open, reached} =
      for option <- options, option != :done, reduce: {open, reached} do
        {open, reached} ->
          next = [option | plan]
          key = key(next, alike)

          with false <- MapSet.member?(reached, key),
               {:ok, state} <- Doppelgang.act(state, option) do
            {open ++ [{next, state}], MapSet.put(reached, key)}
          else
            _ -> {open, reached}
          end
      end

    # (Half made plans count too: a wide choice is told from a narrow one before it is walked through.)
    if MapSet.size(reached) > 4 * most, do: :many, else: walk(open, reached, done, how)
  end

  @doc "What a plan comes to, whatever order it is in: for each creature in it what it does (`alike/1`)."
  def key(plan, alike) do
    plan
    |> Enum.group_by(&elem(&1, 1), alike)
    |> Enum.map(fn {_, pieces} -> Enum.sort(pieces) end)
    |> Enum.sort()
  end

  @doc """
  The plans for a network to choose among before any is looked into, `{plans, how many are legal}`: all up to `most`; of more
  `times` as many by lot, and then those one piece away from what it likes best (`likes`, a function that gives `[{plan, liking}]`).
  """
  def liked_plans(state, view, proposed, likes, most, times, rng) do
    alike = alike(view)
    key = &key(&1, alike)

    case every(state, most, alike) do
      :many ->
        pieces = pieces(state)
        longest = pieces |> Enum.uniq_by(&elem(&1, 1)) |> length()
        {drawn, rng} = some(state, most * (times - 2), longest, rng)
        start = Enum.uniq_by([proposed, [], arranged(state, pieces, rng) | drawn], key)

        {plans, _} =
          Enum.reduce(1..4, {start, rng}, fn _, {plans, rng} ->
            {best, _} = plans |> likes.() |> Enum.max_by(&elem(&1, 1))
            {near, rng} = near(state, best, pieces, div(most, 2), rng)
            {Enum.uniq_by(plans ++ near, key), rng}
          end)

        {plans, max(length(plans), most + 1)}

      plans ->
        {Enum.uniq_by([proposed | plans], key), length(plans)}
    end
  end

  # The pieces on offer, none once the plan is made.
  defp offered(state, kind) do
    case Doppelgang.decision(state) do
      %{kind: ^kind, options: options} -> options
      _ -> []
    end
  end

  @doc """
  The plan that `pieces` make, in an order the engine accepts: those it never offers left out, and what it asks for
  before it lets one be done (a second blocker for a creature with menace) added by lot.
  """
  def arranged(state, pieces, rng) do
    kind = Doppelgang.decision(state).kind
    arrange(state, kind, pieces, [], rng, @longest)
  end

  defp arrange(_state, _kind, _pieces, plan, _rng, 0), do: Enum.reverse(plan)

  defp arrange(state, kind, pieces, plan, rng, left) do
    options = offered(state, kind)

    {piece, rng} =
      cond do
        piece = Enum.find(pieces, &(&1 in options)) -> {piece, rng}
        :done in options or options == [] -> {nil, rng}
        true -> one_of(options, rng)
      end

    case piece && Doppelgang.act(state, piece) do
      {:ok, state} ->
        arrange(state, kind, List.delete(pieces, piece), [piece | plan], rng, left - 1)

      _ ->
        Enum.reverse(plan)
    end
  end

  @doc "About `n` plans by lot, from none of the pieces to all, `{plans, rng}`: each takes a number of pieces drawn first."
  def some(state, n, longest, rng) do
    kind = Doppelgang.decision(state).kind

    Enum.map_reduce(1..n//1, rng, fn _, rng ->
      {size, rng} = :rand.uniform_s(longest + 1, rng)
      wander(state, kind, size - 1, [], rng)
    end)
  end

  defp wander(state, kind, left, plan, rng) do
    options = offered(state, kind)
    pieces = List.delete(options, :done)

    if pieces == [] or length(plan) > @longest or (left <= 0 and :done in options) do
      {Enum.reverse(plan), rng}
    else
      {piece, rng} = one_of(pieces, rng)

      case Doppelgang.act(state, piece) do
        {:ok, state} -> wander(state, kind, left - 1, [piece | plan], rng)
        _ -> {Enum.reverse(plan), rng}
      end
    end
  end

  @doc "`n` plans at most that differ from `plan` by one piece, by lot: one fewer, one more, or one in another's place."
  def near(state, plan, pieces, n, rng) do
    more = pieces -- plan
    same = fn a, b -> elem(a, 1) == elem(b, 1) end

    steps =
      for(p <- plan, do: List.delete(plan, p)) ++
        for(m <- more, not Enum.any?(plan, &same.(&1, m)), do: plan ++ [m]) ++
        for(p <- plan, m <- more, do: List.delete(plan, p) ++ [m])

    {steps, rng} = shuffled(steps, rng)
    {for(s <- Enum.take(steps, n), do: arranged(state, s, rng)), rng}
  end

  @doc "The pieces on offer at the start, and after any one of them."
  def pieces(state) do
    kind = Doppelgang.decision(state).kind
    first = List.delete(offered(state, kind), :done)

    # (A few are enough: what one more piece opens, any does.)
    later =
      for piece <- Enum.take(first, 2),
          {:ok, s} <- [Doppelgang.act(state, piece)],
          o <- offered(s, kind),
          o != :done,
          do: o

    Enum.uniq(first ++ later)
  end

  defp one_of(list, rng) do
    {i, rng} = :rand.uniform_s(length(list), rng)
    {Enum.at(list, i - 1), rng}
  end

  defp shuffled(list, rng) do
    {keyed, rng} =
      Enum.map_reduce(list, rng, fn x, rng ->
        {u, rng} = :rand.uniform_s(rng)
        {{u, x}, rng}
      end)

    {keyed |> Enum.sort_by(&elem(&1, 0)) |> Enum.map(&elem(&1, 1)), rng}
  end
end
