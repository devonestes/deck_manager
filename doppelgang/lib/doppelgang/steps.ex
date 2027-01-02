defmodule Doppelgang.Steps do
  @moduledoc """
  How far a permanent is from the next number of counters (or the next level) at which it has or can do something else,
  and how an option moves that: what a player reads off the card and the counters on it, as the networks' inputs.

  The steps come from the card's own terms, whatever the mechanic is called: every number of its own counters one of its
  abilities asks for (`{:counters_at_least, kind, n}`, `{:counters_between, kind, n, m}`), every level
  (`{:class_level_between, n, m}`), every chapter, and every number of counters an ability of it takes off it. Which
  counters they are is never said, only the numbers. Nothing here says what is worth doing.
  """

  alias Doppelgang.{Card, Characteristics, Object}
  alias Doppelgang.Agents.Option

  @level :class_level

  @doc "The steps of a card: `[{kind of counter or :class_level, [number, ...]}]`, both in order. (Kept in `Doppelgang.Traits.of/1`.)"
  def of_card(%Card{} = card) do
    [card.statics, card.static, card.triggers, Card.abilities(card)]
    |> found([])
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.map(fn {kind, ns} -> {kind, ns |> Enum.uniq() |> Enum.sort()} end)
    |> Enum.sort()
  end

  @doc "The steps one ability (or any term) of a card asks for, `[{kind, number}]`."
  def asked(term), do: found(term, [])

  defp found({:counters_at_least, kind, n}, acc) when is_integer(n) and n > 0,
    do: [{kind, n} | acc]

  defp found({:counters_between, kind, from, to}, acc) do
    acc = if is_integer(from) and from > 0, do: [{kind, from} | acc], else: acc
    if is_integer(to), do: [{kind, to + 1} | acc], else: acc
  end

  defp found({:class_level_between, n, _}, acc) when is_integer(n) and n > 1,
    do: [{@level, n} | acc]

  defp found({:chapter, n}, acc) when is_integer(n), do: [{:lore, n} | acc]

  defp found({:remove_counters, kind, n}, acc) when is_atom(kind) and is_integer(n) and n > 0,
    do: [{kind, n} | acc]

  defp found({:remove_counters, kind, n, :source}, acc)
       when is_atom(kind) and is_integer(n) and n > 0,
       do: [{kind, n} | acc]

  # (A card inside another, as of a token it makes, has steps of its own.)
  defp found(%_{}, acc), do: acc
  defp found(term, acc) when is_tuple(term), do: term |> Tuple.to_list() |> found(acc)
  defp found(term, acc) when is_map(term), do: term |> Map.values() |> found(acc)
  defp found([head | tail], acc), do: found(tail, found(head, acc))
  defp found(_term, acc), do: acc

  @doc "How many counters of `kind` (`:any`: of all kinds), or levels, `object` has."
  def have(object, @level), do: object.class_level

  def have(object, :any),
    do: object.counters |> Map.values() |> Enum.filter(&is_integer/1) |> Enum.sum()

  def have(object, kind), do: with(n when not is_integer(n) <- object.counters[kind], do: 0)

  @doc """
  Where `object` stands between its steps of one kind: `%{kind:, have:, missing: to the next step (0 if there is none), ahead: steps not reached,
  behind: steps reached, last: the last of them (nil without any)}`. `kind` nil: of the kind whose next step is nearest.
  """
  def stand(object, kind \\ nil)

  def stand(object, nil) do
    case Doppelgang.Traits.of(object.card).steps do
      [] ->
        stand(object, first_kind(object))

      steps ->
        steps
        |> Enum.map(fn {kind, _} -> stand(object, kind) end)
        |> Enum.min_by(&{&1.ahead == 0, &1.missing})
    end
  end

  def stand(object, kind) do
    have = have(object, kind)

    steps =
      with nil <- List.keyfind(Doppelgang.Traits.of(object.card).steps, kind, 0),
           do: {kind, []}

    {behind, ahead} = steps |> elem(1) |> Enum.split_with(&(&1 <= have))

    %{
      kind: kind,
      have: have,
      missing: if(ahead == [], do: 0, else: hd(ahead) - have),
      ahead: length(ahead),
      behind: length(behind),
      last: steps |> elem(1) |> List.last()
    }
  end

  defp first_kind(object),
    do: object.counters |> Map.keys() |> Enum.sort() |> List.first() |> Kernel.||(:any)

  @doc """
  What the inputs say of a side's permanents together (`{object, traits}` each): steps reached, steps still ahead, counters missing to the
  next steps, how far they are on the way there (each from 0 to 1, added up), and counters on those that have steps.
  """
  def side(permanents) do
    stands =
      for {o, %{steps: [_ | _] = steps}} <- permanents, {kind, _} <- steps, do: stand(o, kind)

    sum = fn of -> stands |> Enum.map(of) |> Enum.sum() end

    [
      sum.(& &1.behind),
      sum.(& &1.ahead),
      min(sum.(& &1.missing), 40),
      sum.(&if(&1.missing > 0, do: max(&1.have, 0) / (max(&1.have, 0) + &1.missing), else: 0)),
      min(sum.(&if(&1.kind == @level, do: 0, else: &1.have)), 40)
    ]
  end

  @doc "The permanent whose ability (or the spell itself) asks for the choice `view` is at, the object on the stack, or nil: `{source, asker}`."
  def asker(view) do
    asked = Map.get(view, :asked, %{})

    id =
      asked[:spell] || asked[:ability] || asked[:source] || asked[:permanent] ||
        resolving(Map.get(view, :pending))

    case is_integer(id) && Option.find(view, id) do
      %Object{ability: %{source: source}} = asker -> {Option.find(view, source), asker}
      %Object{} = object -> {object, object}
      _ -> {nil, nil}
    end
  end

  defp resolving(pending) when is_tuple(pending) and tuple_size(pending) > 2 do
    if elem(pending, 0) == :resolving and is_integer(elem(pending, 1)), do: elem(pending, 1)
  end

  defp resolving(_pending), do: nil

  @doc """
  What `option` does to the counters or the level of a permanent, as far as its text says so before it resolves:
  `{object, kind, by}` (`by` negative if it takes them off), or nil. Of an ability to use whose number depends on what will be tapped for it: the
  most there is to tap.
  """
  def moved(view, {:activate, id, i}, _asker) do
    with %{} = source <- Enum.find(view.battlefield, &(&1.id == id)),
         %{effects: effects} = ability <- Enum.at(Characteristics.abilities(view, source), i) do
      paid = cost(Map.get(ability, :cost), source)

      paid ||
        on(effects, :source, source, fn amount ->
          number(amount, nil, fn -> most_to_tap(view, source) end)
        end)
    else
      _ -> nil
    end
  end

  def moved(view, {:proliferate, _} = option, _asker) do
    with %{} = o <- Option.object(view, option), do: {o, stand(o).kind, 1}
  end

  def moved(view, {tag, kind}, {source, _})
      when tag in [:put_counter, :remove_counters] and is_atom(kind) do
    n = with n when not is_integer(n) <- Map.get(view, :asked, %{})[:n], do: 1
    source && {source, kind, if(tag == :put_counter, do: 1, else: -n)}
  end

  def moved(view, {:remove_counter, _} = option, _asker) do
    with %{} = o <- Option.object(view, option), do: {o, stand(o).kind, -1}
  end

  def moved(_view, option, _asker) when option in [:no, :decline, :done, :pass], do: nil

  def moved(view, option, {source, asker}) do
    named = Option.object(view, option)
    asked = Map.get(view, :asked, %{})
    amount = &number(&1, {asker, option}, fn -> named && power(view, named) end)
    does = asked[:effects] || (asker && Object.effects(asker)) || []
    at = asker && length(asker.targets || [])

    (named && asked[:actions] && on(asked.actions, :each, named, amount)) ||
      (match?({:target, _}, option) && named && on(does, at, named, amount)) ||
      (match?({:target, _}, option) && named && on(does, :subject, named, fn _ -> nil end)) ||
      (source && on(does, :source, source, amount)) || nil
  end

  # What the effects put on or take off what they call `who`, which is `object`.
  defp on(effects, who, object, amount) when is_list(effects) do
    Enum.find_value(effects, fn
      {:put_counters, kind, n, ^who} ->
        with n when is_number(n) <- amount.(n), do: {object, kind, n}

      {:remove_counters, kind, n, ^who} ->
        with n when is_number(n) <- amount.(n), do: {object, kind, -n}

      {:set_class_level, n, ^who} when is_integer(n) ->
        {object, @level, n - object.class_level}

      {:station} when who == :source ->
        with n when is_number(n) <- amount.(:tapped), do: {object, :charge, n}

      _ ->
        nil
    end)
  end

  defp on(_effects, _who, _object, _amount), do: nil

  defp cost(cost, source) when is_list(cost) do
    Enum.find_value(cost, fn
      {:put_counters, kind, n} when is_integer(n) -> {source, kind, n}
      {:remove_counters, kind, n} when is_atom(kind) and is_integer(n) -> {source, kind, -n}
      _ -> nil
    end)
  end

  defp cost(_cost, _source), do: nil

  defp number(n, _asker, _power) when is_integer(n), do: n
  defp number({:amount, what}, asker, power), do: number(what, asker, power)

  defp number(:x, {asker, option}, _power),
    do: List.first(Option.numbers(option)) || (asker && asker.x)

  defp number(what, _asker, power)
       when what in [:tapped, :sacrificed_power, :cost_sacrificed_power],
       do: power.()

  defp number(_what, _asker, _power), do: nil

  # What a creature tapped for it would give (702.184a, or its toughness if it says so).
  defp power(view, o) do
    size =
      if Characteristics.has?(view, o, :stations_toughness),
        do: Characteristics.toughness(view, o),
        else: Characteristics.power(view, o)

    max(size || 0, 0)
  end

  defp most_to_tap(view, source) do
    for(
      o <- view.battlefield,
      o.controller == source.controller and o.id != source.id and not o.tapped,
      Characteristics.creature?(view, o),
      do: power(view, o)
    )
    |> Enum.max(fn -> 0 end)
  end

  @names ~w(asking_has asking_misses asking_steps_ahead asking_steps_behind moves moves_it_by moved_has moved_missed
            moved_still_misses moved_reaches_it moved_past_it moved_past_the_last moved_steps
            its_counters its_missing its_steps_ahead its_steps_behind)

  @doc "The names of `inputs/3`."
  def names, do: @names

  @doc """
  An option's inputs (`names/0`): where the permanent that asks stands between its steps; what the option moves and by how much, what was
  missing to the next step before and is after, whether it gets there, by how much it goes past it and past the last of all, and how
  many steps it gains (or loses); and where the option's own permanent stands (`obj`, if it is on the battlefield).
  """
  def inputs(view, option, obj) do
    asker = asker(view)

    source =
      case option do
        {:activate, _, _} -> obj
        _ -> elem(asker, 0)
      end

    stands(source) ++ change(moved(view, option, asker)) ++ stands(obj)
  end

  defp stands(%Object{counters: counters, class_level: level, card: card} = o) do
    if counters == %{} and level == 1 and Doppelgang.Traits.of(card).steps == [] do
      [0.0, 0.0, 0.0, 0.0]
    else
      s = stand(o)
      [small(s.have) / 6, small(s.missing) / 6, s.ahead / 3, s.behind / 3]
    end
  end

  defp stands(_none), do: [0.0, 0.0, 0.0, 0.0]

  defp change(nil), do: List.duplicate(0.0, 9)

  defp change({object, kind, by}) do
    before = stand(object, kind)
    now = before.have + by

    steps =
      with {_, steps} <- List.keyfind(Doppelgang.Traits.of(object.card).steps, kind, 0), do: steps

    steps = steps || []
    reached = Enum.count(steps, &(&1 <= now))
    there? = before.missing > 0 and by >= before.missing

    [
      1.0,
      small(by) / 6,
      small(before.have) / 6,
      small(before.missing) / 6,
      if(there?, do: 0.0, else: small(max(before.missing - by, 0)) / 6),
      if(there?, do: 1.0, else: 0.0),
      if(there?, do: small(by - before.missing) / 6, else: 0.0),
      if(before.last && by > 0,
        do: small(max(now - max(before.last, before.have), 0)) / 6,
        else: 0.0
      ),
      (reached - before.behind) / 3
    ]
  end

  defp small(n), do: n |> min(30) |> max(-30)
end
