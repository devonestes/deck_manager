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

  `source` is the object dealing the damage: a permanent in combat, or the
  spell on the stack. The event is `{kind, source_name, target, amount}`,
  where `kind` is `:combat_damage` or `:damage`.
  """

  alias Doppelgang.{Characteristics, State}

  def deal(s, _source, _target, amount, _kind) when amount <= 0, do: s

  def deal(s, source, target, amount, kind) do
    s
    |> mark(source, target, amount)
    |> lifelink(source, amount)
    |> State.event({kind, source.card.name, target, amount})
  end

  defp mark(s, _source, {:player, p}, amount),
    do: State.update_player(s, p, &%{&1 | life: &1.life - amount})

  defp mark(s, source, {:permanent, id}, amount) do
    deathtouch = Characteristics.has?(s, source, :deathtouch)

    State.update_permanent(s, id, fn o ->
      %{o | damage: o.damage + amount, deathtouched: o.deathtouched or deathtouch}
    end)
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
