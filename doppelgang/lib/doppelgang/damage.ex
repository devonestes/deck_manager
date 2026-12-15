defmodule Doppelgang.Damage do
  @moduledoc """
  Dealing damage (120), from combat or from a spell or ability.

    * 120.3a: damage dealt to a player makes them lose that much life.
    * 120.3e: damage dealt to a creature is marked on it; state-based
      actions destroy it once the damage reaches its toughness (704.5g).
    * 702.2b: damage from a source with deathtouch to a creature marks it,
      and state-based actions destroy it however much damage it was (704.5h).
    * 702.15b: damage dealt by a source with lifelink also makes the
      source's controller gain that much life.
    * 615: prevented damage isn't dealt at all; protection (702.16e)
      prevents damage from sources with its quality.

  `source` is the object dealing the damage: a permanent in combat, or the
  spell on the stack. The event is `{kind, source_name, target, amount}`,
  where `kind` is `:combat_damage` or `:damage`.
  """

  alias Doppelgang.{Characteristics, State}

  def deal(s, _source, _target, amount, _kind) when amount <= 0, do: s

  def deal(s, source, target, amount, kind) do
    permanent =
      case target do
        {:permanent, id} -> State.permanent(s, id)
        _ -> nil
      end

    cond do
      prevented?(s, source, permanent, kind) ->
        State.event(s, {:prevented, source.card.name, target, amount})

      # Phantom Nomad: "If damage would be dealt to this creature, prevent that damage.
      # Remove a +1/+1 counter from it." Combat damage is dealt all at once, so for that
      # `Doppelgang.Combat` removes one counter however many sources it came from.
      permanent != nil and Characteristics.has?(s, permanent, :phantom) ->
        s = State.event(s, {:prevented, source.card.name, target, amount})
        if kind == :combat_damage, do: s, else: remove_p1p1(s, permanent.id)

      true ->
        dealt(s, source, target, amount, kind)
    end
  end

  @doc "Removes a +1/+1 counter from a permanent, if it has one."
  def remove_p1p1(s, id) do
    State.update_permanent(s, id, fn o ->
      case o.counters do
        %{p1p1: 1} -> %{o | counters: Map.delete(o.counters, :p1p1)}
        %{p1p1: n} -> %{o | counters: %{o.counters | p1p1: n - 1}}
        _ -> o
      end
    end)
  end

  # 615: prevented damage isn't dealt. 702.16e: protection prevents damage from sources
  # with its quality. "Prevent all combat damage that would be dealt to and dealt by this
  # creature" (`:no_combat_damage`). "Prevent all damage that sources of the color of your
  # choice would deal this turn": an effect with no object, `%{prevent: quality}`.
  defp prevented?(s, source, permanent, kind) do
    (permanent != nil and Characteristics.protected_from?(s, permanent, source)) or
      (kind == :combat_damage and
         (Characteristics.has?(s, source, :no_combat_damage) or
            (permanent != nil and Characteristics.has?(s, permanent, :no_combat_damage)))) or
      Enum.any?(s.effects, fn e ->
        e.object == nil and Characteristics.has_quality?(s, source, Map.get(e, :prevent))
      end)
  end

  # "Whenever enchanted creature deals damage" sees `{:deals_damage, ...}`.
  defp dealt(s, source, target, amount, kind) do
    s
    |> mark(source, target, amount)
    |> lifelink(source, amount)
    |> State.event({kind, source.card.name, target, amount})
    |> State.event({:deals_damage, source_id(source), amount})
    |> to_player(source, target, kind)
  end

  # Combat damage to a player: "whenever this deals combat damage to a player" sees this
  # event. 724.2: the controller of a creature that deals combat damage to the monarch
  # becomes the monarch.
  defp to_player(s, source, {:player, p}, :combat_damage) do
    s = State.event(s, {:combat_damage_to_player, source.controller, source.id, p})

    if s.monarch == p and source.controller != p,
      do: s |> Map.put(:monarch, source.controller) |> State.event({:monarch, source.controller}),
      else: s
  end

  # Noncombat damage a permanent deals to a player ("whenever this deals damage to an
  # opponent").
  defp to_player(s, %{ability: nil} = source, {:player, p}, _kind),
    do: State.event(s, {:damage_to_player, source.controller, source.id, p})

  defp to_player(s, _source, _target, _kind), do: s

  # 113.7: an ability's source is the object it came from.
  defp source_id(%{ability: %{source: id}}), do: id
  defp source_id(source), do: source.id

  defp mark(s, _source, {:player, p}, amount),
    do: State.update_player(s, p, &%{&1 | life: &1.life - amount})

  # "Whenever this creature is dealt damage" sees `{:dealt_damage, ...}`, even if the
  # damage destroys it.
  defp mark(s, source, {:permanent, id}, amount) do
    deathtouch = Characteristics.has?(s, source, :deathtouch)
    target = State.permanent(s, id)

    s
    |> State.update_permanent(id, fn o ->
      %{o | damage: o.damage + amount, deathtouched: o.deathtouched or deathtouch}
    end)
    |> State.event({:dealt_damage, target.controller, target.card.name, id, amount})
  end

  defp lifelink(s, source, amount) do
    if Characteristics.has?(s, source, :lifelink) do
      s
      |> State.update_player(source.controller, &%{&1 | life: &1.life + amount})
      |> State.event({:gain_life, source.controller, amount})
    else
      s
    end
  end
end
