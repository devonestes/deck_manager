defmodule Doppelgang.Audit.Coverage do
  @moduledoc """
  Which parts of cards have done something in the games played: `Doppelgang.Audit`'s companion.

  A card's parts (`parts/1`) are its abilities, triggered abilities, static abilities and every
  other thing its text says (each a field of `Doppelgang.Card`, or one entry of a list), and
  every instruction in its effects, those inside conditions and choices included.

  A field did something when the game would have been different without it: the state with it
  taken off the card (`without/3`) offers other options, or the same action leads elsewhere
  (`made_a_difference?/3`). An instruction was used when it was followed (`Resolution` is
  traced, `trace/1`).
  """

  alias Doppelgang.{Card, Characteristics, Object, Player, State}

  # What a card is rather than what it does, and what only links it to another card.
  @plain [:name, :text, :supertypes, :types, :subtypes, :mana_cost, :power, :toughness] ++
           [:colours, :loyalty, :defense, :whole, :mana_value, :spell, :original, :painted] ++
           [:elsewhere, :is_elsewhere]

  @nested [:abilities, :hand_abilities, :graveyard_abilities, :triggers, :graveyard_triggers]

  @default struct(Card)

  @doc """
  A card's parts: `{:field, name, field, i}` (`i` nil for a field that isn't a list),
  `{:step, name, instruction}`.
  """
  def parts(%Card{} = card) do
    fields =
      for {field, value} <- Map.from_struct(card),
          field not in @plain,
          value != Map.fetch!(@default, field),
          i <- if(list?(value), do: Enum.to_list(0..(length(value) - 1)), else: [nil]),
          do: {:field, card.name, field, i}

    Enum.uniq(fields ++ for(e <- steps(card), do: {:step, card.name, e}))
  end

  defp list?(value), do: is_list(value) and value != []

  @doc "Every instruction in a card's effects."
  def steps(%Card{} = card) do
    spell = if card.spell, do: [card.spell | Map.get(card.spell, :modes) || []], else: []

    nested = Enum.flat_map(@nested, &Map.fetch!(card, &1))
    modes = Enum.flat_map(nested, &(Map.get(&1, :modes) || []))

    for(%{effects: effects} <- spell ++ nested ++ modes, e <- effects, do: e)
    |> Enum.flat_map(&within/1)
    |> Enum.uniq()
  end

  defp within({:if, _, a, b} = e), do: [e | Enum.flat_map(a ++ b, &within/1)]
  defp within({:may, _, _, a, b} = e), do: [e | Enum.flat_map(a ++ b, &within/1)]
  defp within({:must, _, a} = e), do: [e | Enum.flat_map(a, &within/1)]
  defp within({:repeat, _, a} = e), do: [e | Enum.flat_map(a, &within/1)]
  defp within({:if_target, _, a} = e), do: [e | Enum.flat_map(a, &within/1)]
  defp within({:if_none_taken, a} = e), do: [e | Enum.flat_map(a, &within/1)]
  defp within(e), do: [e]

  @doc "The state with one part (`{:field, ...}`) taken off that card, wherever it is."
  def without(%State{} = s, {:field, name, field, i}) do
    off = fn
      %Object{card: %{name: ^name} = card} = o -> %{o | card: drop(card, field, i)}
      o -> o
    end

    s =
      Enum.reduce(s.order, s, fn p, s ->
        State.update_player(s, p, fn player ->
          [:library, :hand, :graveyard, :exile, :companion, :sideboard]
          |> Enum.reduce(player, fn zone, player ->
            Map.update!(player, zone, &Enum.map(&1, off))
          end)
        end)
      end)

    State.put_battlefield(%{s | stack: Enum.map(s.stack, off)}, Enum.map(s.battlefield, off))
  end

  defp drop(card, field, nil), do: Map.put(card, field, Map.fetch!(@default, field))

  # A face or copy may hold fewer.
  defp drop(card, field, i) do
    case Map.fetch!(card, field) do
      value when is_list(value) -> Map.put(card, field, List.delete_at(value, i))
      _ -> card
    end
  end

  # What offers something to do: used once it's done, not when it's offered.
  @offers @nested ++
            [:alternative_costs, :flashback, :escape, :plot, :foretell, :suspend, :miracle] ++
            [:from_graveyard_with, :bestow, :impending, :back_castable, :modal_face, :spell_face]

  @doc """
  Whether the game differs without `part`: in what `action` does, or in what may be done (for a
  part that isn't itself something to do).
  """
  def made_a_difference?(%State{} = s, {:field, name, field, i} = part, action, as_it_is) do
    if other_ability?(s, name, field, i, action) do
      false
    else
      bare = without(s, part)
      {options, seen, outcome} = as_it_is

      (field not in @offers and (options(bare) != options or seen(bare) != seen)) or
        outcome(bare, action) != outcome
    end
  end

  @doc "What `made_a_difference?/4` compares with: what's offered and seen, and where `action` leads."
  def as_it_is(%State{} = s, action), do: {options(s), seen(s), outcome(s, action)}

  # Another ability of the card is activated, and taking this one off would move its index.
  defp other_ability?(s, name, field, i, action)
       when field in [:abilities, :hand_abilities, :graveyard_abilities] do
    case action do
      {kind, id, j} when kind in [:activate, :activate_in_hand, :activate_in_graveyard] ->
        i < j and named?(s, id, name)

      {:activate, id, j, _} ->
        i < j and named?(s, id, name)

      _ ->
        false
    end
  end

  defp other_ability?(_s, _name, _field, _i, _action), do: false

  defp named?(s, id, name),
    do:
      Enum.any?(Doppelgang.Audit.objects(s), fn {_, o} -> o.id == id and o.card.name == name end)

  @doc """
  The instructions `action` may have followed: those of what resolves by it, as
  `{:did, card, instruction}`. One that changes something is a step that did
  (`did_something?/3`).
  """
  def following(%State{stack: [top | _]} = s, action) do
    resolving =
      case s do
        %{pending: {:resolving, id, choice, rest}} ->
          with %{} = o <- Enum.find(s.stack, &(&1.id == id)), do: {o, in_choice(choice) ++ rest}

        %{pending: nil} when action == :pass ->
          if MapSet.size(s.passed) == length(s.order) - 1, do: {top, Object.effects(top)}

        _ ->
          nil
      end

    case resolving do
      nil ->
        []

      {o, effects} ->
        for e <- Enum.flat_map(effects, &within/1), uniq: true, do: {:did, o.card.name, e}
    end
  end

  def following(_s, _action), do: []

  defp in_choice(choice) do
    for list <- Tuple.to_list(choice), is_list(list), e <- list, step?(e), do: e
  end

  defp steps?(x), do: is_list(x) and x != [] and Enum.all?(x, &step?/1)
  defp step?(e), do: is_tuple(e) and tuple_size(e) > 0 and is_atom(elem(e, 0))

  @doc "Whether leaving that instruction out leads elsewhere."
  def did_something?(%State{} = s, {:did, _, e}, action) do
    bare = %{s | stack: cut(s.stack, e), pending: cut(s.pending, e)}
    result(bare, action) != result(s, action)
  end

  defp cut(%MapSet{} = set, _), do: set

  defp cut(%module{} = struct, e) when module in [Object, Card],
    do: struct |> Map.from_struct() |> cut(e) |> then(&struct(module, &1))

  defp cut(%{} = map, e), do: Map.new(map, fn {k, v} -> {k, cut(v, e)} end)
  defp cut([e | tail], e), do: cut(tail, e)
  defp cut([head | tail], e), do: [cut(head, e) | cut(tail, e)]

  defp cut(tuple, e) when is_tuple(tuple),
    do: tuple |> Tuple.to_list() |> cut(e) |> List.to_tuple()

  defp cut(term, _), do: term

  # Where it leads, but for what is still to be done and the count of moments.
  defp result(s, action) do
    with {:ok, next} <- act(s, action), do: settled(next, s)
  end

  defp settled(s, before) do
    pending =
      with {:resolving, id, choice, _rest} <- s.pending do
        {:resolving, id, for(x <- Tuple.to_list(choice), not steps?(x), do: x)}
      end

    stack =
      for o <- s.stack, do: %{o | ability: o.ability && Map.drop(o.ability, [:effects, :modes])}

    look(%{s | pending: pending, stack: stack, moment: 0, activated: []}, before)
  end

  defp options(s) do
    with %{options: options} <- Doppelgang.decision(s), do: options
  rescue
    _ -> :impossible
  end

  defp outcome(s, action), do: with({:ok, next} <- act(s, action), do: look(next, s))

  # Without a part, the action may not be there, or make no sense: that's a difference.
  defp act(s, action) do
    Doppelgang.act(s, action)
  rescue
    _ -> :impossible
  end

  # The state after an action from `before`, with cards only named and only the new events, and
  # what the permanents are now.
  defp look(s, before) do
    new = Enum.take(s.events, s.event_count - before.event_count)

    s =
      s
      |> Map.from_struct()
      |> Map.drop([:statics, :layered, :paint, :loop_log, :rng, :events])

    {plain(s), plain(new), seen(s)}
  end

  defp seen(s) do
    full = %{
      effects: s.effects,
      battlefield: s.battlefield,
      players: s.players,
      order: s.order,
      active: s.active,
      turn: s.turn,
      step: s.step,
      attackers: s.attackers,
      blocks: s.blocks,
      monarch: s.monarch,
      stack: s.stack,
      exiled_by: s.exiled_by,
      last_known: s.last_known,
      event_count: s.event_count,
      events: Map.get(s, :events, []),
      layered: true,
      statics: Characteristics.static_sources(s.battlefield)
    }

    for o <- s.battlefield do
      {o.id, Characteristics.power_toughness(full, o),
       Enum.sort(Characteristics.keywords(full, o)), Characteristics.types(full, o),
       Characteristics.colours(full, o)}
    end
  rescue
    _ -> :impossible
  end

  defp plain(%Card{name: name}), do: name
  defp plain(%Object{card: card} = o), do: %{o | card: card.name}

  defp plain(%Player{library: library} = player),
    do: player |> Map.from_struct() |> Map.put(:library, Enum.map(library, & &1.id)) |> plain()

  defp plain(%MapSet{} = set), do: set
  defp plain(%_{} = struct), do: struct |> Map.from_struct() |> plain()
  defp plain(%{} = map), do: Map.new(map, fn {k, v} -> {k, plain(v)} end)
  defp plain([head | tail]), do: [plain(head) | plain(tail)]
  defp plain(tuple) when is_tuple(tuple), do: tuple |> Tuple.to_list() |> plain()
  defp plain(term), do: term

  @doc """
  Collects the instructions this process follows from now on, until `traced/1` asks for them,
  as `{:step, card, instruction}` (call `trace_patterns/0` once first).
  """
  def trace do
    tracer = spawn_link(fn -> collect(MapSet.new()) end)
    :erlang.trace(self(), true, [:call, :arity, {:tracer, tracer}])
    tracer
  end

  def traced(tracer) do
    :erlang.trace(self(), false, [:call])
    ref = :erlang.trace_delivered(self())
    me = self()

    receive do
      {:trace_delivered, ^me, ^ref} -> send(tracer, {:tell, me})
    end

    receive do
      {:steps, steps} -> steps
    end
  end

  defp collect(steps) do
    receive do
      {:trace, _, :call, _, step} -> collect(MapSet.put(steps, step))
      {:tell, pid} -> send(pid, {:steps, steps})
    end
  end

  def trace_patterns do
    name = {:map_get, :name, {:map_get, :card, :"$2"}}
    Code.ensure_loaded!(Doppelgang.Resolution)

    :erlang.trace_pattern(
      {Doppelgang.Resolution, :run, 3},
      [{[:_, :"$2", [:"$3" | :_]], [], [{:message, {{:step, name, :"$3"}}}]}],
      [:local]
    )
  end
end
