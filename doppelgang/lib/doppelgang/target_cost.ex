defmodule Doppelgang.TargetCost do
  @moduledoc """
  601.2f: what permanents make a spell cost for each of its targets ("Spells you cast cost
  {1} less to cast for each target. Spells your opponents cast cost {1} more to cast for each
  target.", `targets` of `spell_costs` in `Doppelgang.Card`). It counts the players and objects that are
  targets, not the times the spell says "target": one object chosen twice is one.

  The targets are chosen (601.2c) before the total cost is known, so until they are, what
  matters is what the spell would cost with the best targets still to be chosen: a spell can't
  be cast, nor a target chosen, that leaves no payable choice of the rest.
  """

  alias Doppelgang.{Characteristics, Mana, Target}

  @doc "Whether what a spell of `p`'s costs depends on its targets because of a permanent."
  def none?(s, p), do: per_target(s, p) == {0, 0} and taxes(s, p) == []

  @doc "`{more, less}`: the generic mana a spell of `p`'s costs more and less for each target."
  def per_target(s, p) do
    for o <- Characteristics.saying(s, :spell_costs),
        %{who: who, n: n, targets: :each} <- o.card.spell_costs,
        who == :you == (o.controller == p),
        reduce: {0, 0} do
      {more, less} -> if n > 0, do: {more + n, less}, else: {more, less - n}
    end
  end

  # "Spells your opponents cast that target a creature or planeswalker you control cost {2} more
  # to cast": `{n, whether a target makes it so}` for each permanent that says it.
  defp taxes(s, p) do
    for o <- Characteristics.saying(s, :spell_costs),
        %{who: :opponents, n: n, targets: requirement} = change
        when requirement not in [nil, :each] <- o.card.spell_costs,
        o.controller != p do
      {{n, Map.get(change, :life, 0)},
       fn
         {:permanent, id} when requirement == :self ->
           id == o.id

         {:permanent, id} ->
           target = Enum.find(s.battlefield, &(&1.id == id))
           target != nil and Target.matches?(s, target, requirement, o.controller, o.id)

         _ ->
           false
       end}
    end
  end

  # What they add for these targets.
  defp taxed(cost, s, p, targets) do
    n = Enum.sum(for {{n, _}, taxed?} <- taxes(s, p), Enum.any?(targets, taxed?), do: n)
    if n > 0, do: Mana.add_generic(cost, n), else: cost
  end

  @doc """
  The life a spell of `p`'s with these targets costs besides ("Spells your opponents cast that
  target this creature cost an additional 3 life to cast", 601.2f).
  """
  def life(s, p, targets),
    do: Enum.sum(for {{_, life}, taxed?} <- taxes(s, p), Enum.any?(targets, taxed?), do: life)

  @doc "That life with the best targets there are for `requirements` after those in `chosen`."
  def life_at_best(s, p, card, id, requirements, chosen \\ []),
    do: life(s, p, Enum.map(chosen, &elem(&1, 1)) ++ sure(s, p, card, id, requirements))

  # A target every choice of which would be taxed counts as one that is.
  defp sure(s, p, card, id, requirements) do
    if taxes(s, p) == [],
      do: [],
      else:
        for(
          {_, [first | _] = candidates, false} <- slots(s, p, card, id, requirements),
          Enum.all?(taxes(s, p), fn {_, taxed?} -> Enum.all?(candidates, taxed?) end),
          do: first
        )
  end

  @doc "`cost` for a spell with these targets. 601.2f: increases before reductions."
  def with_targets(s, p, card, cost, targets),
    do:
      cost
      |> strive(card, targets)
      |> taxed(s, p, targets)
      |> changed(per_target(s, p), count(targets))

  # "Costs {W}{U} more to cast for each target beyond the first" (`Card.strive`).
  defp strive(cost, %{strive: []}, _targets), do: cost

  defp strive(cost, %{strive: more}, targets),
    do: cost ++ List.flatten(List.duplicate(more, max(count(targets) - 1, 0)))

  @doc """
  `cost` for `card` (the spell `id`, once it's on the stack) with the best choice there is of
  targets for `requirements` (as `Doppelgang.Casting` asks for them, one after another), after
  those in `chosen`: `{requirement, target}`, the requirement being the phrase it was chosen
  for.
  """
  def at_best(s, p, card, id, cost, requirements, chosen \\ []) do
    cost = strive(cost, card, Enum.map(chosen, &elem(&1, 1)))
    cost = taxed(cost, s, p, Enum.map(chosen, &elem(&1, 1)) ++ sure(s, p, card, id, requirements))

    case per_target(s, p) do
      {0, 0} ->
        cost

      {more, less} = each ->
        slots = slots(s, p, card, id, requirements)
        targets = chosen |> Enum.map(&elem(&1, 1)) |> Enum.uniq()

        extra =
          if more > less,
            do: fewest(slots, targets, MapSet.new(chosen)),
            else: most(slots, targets)

        changed(cost, each, length(targets) + extra)
    end
  end

  defp count(targets), do: targets |> Enum.reject(&is_nil/1) |> Enum.uniq() |> length()

  defp changed(cost, _each, 0), do: cost
  defp changed(cost, {0, 0}, _n), do: cost
  defp changed(cost, {0, less}, n), do: Mana.reduce_generic(cost, less * n)

  defp changed(cost, {more, less}, n),
    do: cost |> Mana.add_generic(more * n) |> Mana.reduce_generic(less * n)

  # Each target that may be chosen: `{phrase, candidates, optional?}`. (Nothing for costs and
  # the targets of modes not chosen.)
  defp slots(s, p, card, id, requirements) do
    Enum.flat_map(requirements, fn
      {:cost, _, _} ->
        []

      {:divide, _} ->
        []

      :unchosen ->
        []

      {:any_number, r, n} ->
        some(candidates(s, r, p, id, card), r, n)

      {:any_number_of, r} ->
        candidates = candidates(s, r, p, id, card)
        some(candidates, r, length(candidates))

      {:up_to, r} ->
        [{r, candidates(s, r, p, id, card), true}]

      r ->
        [{phrase(r), candidates(s, r, p, id, card), false}]
    end)
  end

  defp phrase({:related, _relation, _i, r}), do: phrase(r)
  defp phrase(r), do: r

  defp some(candidates, r, n), do: List.duplicate({r, candidates, true}, n)

  defp candidates(s, {:related, _relation, _i, r}, p, id, card),
    do: candidates(s, r, p, id, card)

  defp candidates(s, r, p, id, card), do: Target.candidates(s, r, p, id, card)

  # The fewest new objects the targets that have to be chosen need: one chosen already does for
  # another phrase (115.3), and otherwise the one that would do for most of those after it.
  defp fewest(slots, chosen, used) do
    required = for {phrase, candidates, false} <- slots, do: {phrase, candidates}
    fewest(required, chosen, used, 0)
  end

  defp fewest([], _chosen, _used, n), do: n

  defp fewest([{phrase, candidates} | rest], chosen, used, n) do
    free = Enum.reject(candidates, &MapSet.member?(used, {phrase, &1}))

    case {Enum.find(free, &(&1 in chosen)), free} do
      {nil, []} ->
        fewest(rest, chosen, used, n)

      {nil, free} ->
        best = Enum.max_by(free, fn t -> Enum.count(rest, fn {_, c} -> t in c end) end)
        fewest(rest, [best | chosen], MapSet.put(used, {phrase, best}), n + 1)

      {again, _} ->
        fewest(rest, chosen, MapSet.put(used, {phrase, again}), n)
    end
  end

  # The most new objects: the largest matching of targets to objects.
  defp most(slots, chosen) do
    slots
    |> Enum.map(fn {_, candidates, _} -> candidates -- chosen end)
    |> Enum.reduce(%{}, fn candidates, taken ->
      case place(candidates, taken, MapSet.new()) do
        {:ok, taken} -> taken
        {:no, _} -> taken
      end
    end)
    |> map_size()
  end

  # An object for one more target, moving another target to a different object if need be:
  # `taken` is `%{object => the candidates of the target it's for}`.
  defp place(candidates, taken, seen) do
    Enum.reduce_while(candidates, {:no, seen}, fn t, {:no, seen} ->
      cond do
        MapSet.member?(seen, t) ->
          {:cont, {:no, seen}}

        not is_map_key(taken, t) ->
          {:halt, {:ok, Map.put(taken, t, candidates)}}

        true ->
          case place(taken[t], taken, MapSet.put(seen, t)) do
            {:ok, moved} -> {:halt, {:ok, Map.put(moved, t, candidates)}}
            {:no, seen} -> {:cont, {:no, seen}}
          end
      end
    end)
  end
end
