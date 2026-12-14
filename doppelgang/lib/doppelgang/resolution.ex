defmodule Doppelgang.Resolution do
  @moduledoc "Resolving the top object of the stack (608)."

  alias Doppelgang.State

  def resolve_top(%State{stack: [spell | _]} = s) do
    s =
      if spell.targets != [] and not Enum.any?(spell.targets, &legal_target?(s, &1)) do
        # 608.2b: a spell whose targets have all become illegal doesn't resolve.
        State.event(s, {:fizzle, spell.card.name, spell.id})
      else
        s = State.event(s, {:resolve, spell.card.name, spell.id})
        Enum.reduce(spell.card.spell.effects, s, &effect(&2, &1, spell))
      end

    # 608.2n: an instant or sorcery goes to its owner's graveyard as the last step of resolving.
    {_, s} = State.move(s, spell.owner, :stack, spell.id, :graveyard)
    s
  end

  # 608.2b: the effect does nothing to a target that has become illegal.
  defp effect(s, {_, _, index} = effect, spell),
    do: effect(s, effect, spell, Enum.at(spell.targets, index))

  defp effect(s, {_, index} = effect, spell),
    do: effect(s, effect, spell, Enum.at(spell.targets, index))

  defp effect(s, effect, spell, target) do
    if legal_target?(s, target), do: apply_effect(s, effect, spell, target), else: s
  end

  # 120.3a: damage dealt to a player makes them lose that much life.
  defp apply_effect(s, {:damage, amount, _}, spell, {:player, p} = target) do
    s
    |> State.update_player(p, &%{&1 | life: &1.life - amount})
    |> State.event({:damage, spell.card.name, target, amount})
  end

  # 701.6a: a countered spell is removed from the stack and put into its owner's graveyard.
  defp apply_effect(s, {:counter, _}, spell, {:spell, id}) do
    countered = Enum.find(s.stack, &(&1.id == id))
    {_, s} = State.move(s, countered.owner, :stack, id, :graveyard)
    State.event(s, {:counter, spell.card.name, countered.card.name, id})
  end

  # A player who has left the game, or a spell no longer on the stack, is no longer
  # a legal target.
  defp legal_target?(s, {:player, p}), do: p in s.order
  defp legal_target?(s, {:spell, id}), do: Enum.any?(s.stack, &(&1.id == id))
end
