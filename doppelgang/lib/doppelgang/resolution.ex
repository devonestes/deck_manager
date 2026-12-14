defmodule Doppelgang.Resolution do
  @moduledoc """
  Resolving the top object of the stack (608).

  A creature spell becomes a permanent (608.3). An instant or sorcery
  follows its effects in order (608.2c) and then goes to its owner's
  graveyard (608.2n). An effect that needs a choice, such as Duress's
  controller choosing the card to discard, pauses resolution with
  `{:resolving, spell_id, choice, effects_left}` pending until the choice is
  made; the spell stays on the stack meanwhile.

  Choices: `{:choose_discard, chooser, player}`, answered with
  `{:choose, card_id}`; the decision's context holds the revealed hand.
  """

  alias Doppelgang.{Card, Decision, State}

  def resolve_top(%State{stack: [spell | _]} = s) do
    cond do
      Card.permanent?(spell.card) ->
        s = State.event(s, {:resolve, spell.card.name, spell.id})
        {object, s} = State.move(s, spell.controller, :stack, spell.id, :battlefield)
        State.event(s, {:enters, spell.controller, object.card.name, object.id})

      spell.targets != [] and not Enum.any?(spell.targets, &legal_target?(s, &1)) ->
        # 608.2b: a spell whose targets have all become illegal doesn't resolve.
        s |> State.event({:fizzle, spell.card.name, spell.id}) |> finish(spell)

      true ->
        s
        |> State.event({:resolve, spell.card.name, spell.id})
        |> run(spell, spell.card.spell.effects)
    end
  end

  def decision(%State{pending: {:resolving, _id, {:choose_discard, chooser, p}, _}} = s) do
    hand = State.hand(s, p)

    %Decision{
      player: chooser,
      kind: :choose_discard,
      options: for(o <- choosable(hand), do: {:choose, o.id}),
      context: %{player: p, revealed: hand}
    }
  end

  def apply(%State{pending: {:resolving, id, {:choose_discard, _, p}, rest}} = s, {:choose, card}) do
    spell = Enum.find(s.stack, &(&1.id == id))
    s = discard(%{s | pending: nil}, p, card)
    run(s, spell, rest)
  end

  defp run(s, spell, []), do: finish(s, spell)

  defp run(s, spell, [effect | rest]) do
    case effect(s, effect, spell) do
      # 608.2: nobody has priority while a spell resolves.
      {:choice, choice} -> %{s | pending: {:resolving, spell.id, choice, rest}, priority: nil}
      s -> run(s, spell, rest)
    end
  end

  # 608.2n: an instant or sorcery goes to its owner's graveyard as the last step of resolving.
  defp finish(s, spell) do
    {_, s} = State.move(s, spell.owner, :stack, spell.id, :graveyard)
    s
  end

  defp effect(s, effect, spell) do
    target = Enum.at(spell.targets, target_index(effect))

    # 608.2b: the effect does nothing to a target that has become illegal.
    if legal_target?(s, target), do: apply_effect(s, effect, spell, target), else: s
  end

  defp target_index({:damage, _amount, index}), do: index
  defp target_index({:counter, index}), do: index
  defp target_index({:reveal_hand, index}), do: index
  defp target_index({:choose_discard, index, _filter}), do: index

  # 120.3a: damage dealt to a player makes them lose that much life.
  defp apply_effect(s, {:damage, amount, _}, spell, {:player, p} = target) do
    s
    |> State.update_player(p, &%{&1 | life: &1.life - amount})
    |> State.event({:damage, spell.card.name, target, amount})
  end

  # 120.3e: damage dealt to a creature is marked on it.
  defp apply_effect(s, {:damage, amount, _}, spell, {:permanent, id} = target) do
    s
    |> State.update_permanent(id, &%{&1 | damage: &1.damage + amount})
    |> State.event({:damage, spell.card.name, target, amount})
  end

  # 701.6a: a countered spell is removed from the stack and put into its owner's graveyard.
  defp apply_effect(s, {:counter, _}, spell, {:spell, id}) do
    countered = Enum.find(s.stack, &(&1.id == id))
    {_, s} = State.move(s, countered.owner, :stack, id, :graveyard)
    State.event(s, {:counter, spell.card.name, countered.card.name, id})
  end

  # A revealed hand is shown to every player.
  defp apply_effect(s, {:reveal_hand, _}, _spell, {:player, p}) do
    names = s |> State.hand(p) |> Enum.map(& &1.card.name) |> Enum.sort()
    State.event(s, {:reveal, p, names})
  end

  # With nothing of the kind in their hand there's nothing to choose.
  defp apply_effect(s, {:choose_discard, _, :noncreature_nonland}, spell, {:player, p}) do
    if choosable(State.hand(s, p)) == [],
      do: s,
      else: {:choice, {:choose_discard, spell.controller, p}}
  end

  defp choosable(hand),
    do: Enum.reject(hand, &(Card.creature?(&1.card) or Card.land?(&1.card)))

  # Discarding moves a card from its owner's hand to their graveyard.
  defp discard(s, p, id) do
    {object, s} = State.move(s, p, :hand, id, :graveyard)
    State.event(s, {:discard, p, object.card.name})
  end

  # A player who has left the game, a spell no longer on the stack, or a creature no
  # longer on the battlefield (400.7: if it left and came back it's a new object) is
  # no longer a legal target.
  defp legal_target?(s, {:player, p}), do: p in s.order
  defp legal_target?(s, {:spell, id}), do: Enum.any?(s.stack, &(&1.id == id))

  defp legal_target?(s, {:permanent, id}) do
    case State.permanent(s, id) do
      nil -> false
      object -> Card.creature?(object.card)
    end
  end
end
