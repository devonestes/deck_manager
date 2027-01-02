defmodule Doppelgang.Agents.Early do
  @moduledoc """
  A play that could as well be made later: a card that can be cast at any time (an instant, a card with flash),
  told by its type and never by its name.

  The rules cast such a card when their own conditions hold, and outside the moments the lookahead weighs plays in
  (`Doppelgang.Agents.Consider.window?/2`) nothing weighs that choice: burn went at a creature in its own upkeep,
  before the card and the land of the turn, and took the mana the turn's creature needed. So with the lookahead on
  (`learn:`), a cast the rules would make outside those moments with the stack empty waits for the next of them
  (`waits?/3`, `wait_for_window:`, on by default): one comes in every turn before anything is lost (its own main
  phases, the blocks of its own attack, the opponent's attack and blocks, the end of their turn).

  And with the stack empty and no fight on, before the end of the opponent's turn, where later moments are still open to
  it, casting it costs `early_cost:` (default 0.04, in chance of winning, on the scale of
  `Doppelgang.Agents.Consider.on_scale/2`) in the weighing against passing and the other plays (`cost/3`): what
  is given up by showing the card and tapping the mana before it has to be. A cost and no ban: a kill that lets
  the attack through is worth more than that. What is done with the card later is the rules' and the lookahead's
  choice at that moment.

  The other way round at the end of the opponent's turn: mana still open is lost when the lands untap, so an ability
  that costs only mana and tapping (`free?/2`) gives up nothing. With `free_plays:` (on by default) it needs only to leave a better
  position than passing, not one better by `consider_margin:` (the margin is there against spending what could be
  kept): it is credited that margin in the weighing.

  And a card that gets rid of one creature is gone once used: 385 of 821 such casts in recorded games were followed
  by a creature of the opponent's worth clearly more. By the open decklist less what has been seen, casting it costs
  `spend_cost:` (default 0.08) times the chance that such a creature is among the opponent's hand and next three
  draws (`better_to_come/3`), shared among the answers in hand.
  """

  alias Doppelgang.{Card, Characteristics}
  alias Doppelgang.Agents.{Consider, Fight, Spells}

  @doc "Whether `option` casts a card from hand that could be cast at any time."
  def any_time?(view, {:cast, id}) do
    case Enum.find(view.hand, &(&1.id == id)) do
      %{card: card} -> Card.instant?(card) or :flash in card.keywords
      nil -> false
    end
  end

  def any_time?(_view, _option), do: false

  @doc """
  What `option` costs in the weighing for the moment it is made at: `early_cost:` for a card that could wait; less than nothing for a free ability at the end of the opponent's turn (`free_plays:`); and
  what spending an answer now gives up (`spend_cost:`).
  """
  def cost(view, option, config), do: timing(view, option, config) + spent(view, option, config)

  @doc """
  What those costs measure, as inputs of a network that weighs them itself: whether a better moment is still to come, the
  share of a better creature to come (`better_to_come/3`), whether it is an idle use, and whether it gives up nothing.
  """
  def signs(view, option, config) do
    idle? = match?({:activate, _, _}, option) and Doppelgang.Agents.Ready.idle?(view, option)
    whole = Map.merge(config, %{early_cost: 1.0, spend_cost: 1.0, free_plays: false})
    last? = view.active != view.player and view.stack == [] and view.step == :end

    [
      timing(view, option, whole),
      spent(view, option, whole),
      idle?,
      last? and free?(view, option)
    ]
  end

  # The end of the opponent's turn: mana left now is lost when the lands untap.
  defp timing(%{active: them, player: me, stack: [], step: :end} = view, option, config)
       when them != me do
    if Map.get(config, :free_plays, false) and free?(view, option),
      do: -config.consider_margin,
      else: 0.0
  end

  # With the stack empty and no fight on, a better moment for it is still to come.
  defp timing(%{stack: [], step: step} = view, option, config)
       when step not in [
              :declare_attackers,
              :declare_blockers,
              :first_strike_damage,
              :combat_damage
            ] do
    if any_time?(view, option), do: Map.get(config, :early_cost, 0.0), else: 0.0
  end

  defp timing(_view, _option, _config), do: 0.0

  # `spend_cost:` (default 0.08) times the chance that the opponent soon shows a creature clearly better to use the
  # card on (`better_to_come/3`), shared among the cards in hand that could answer it.
  defp spent(view, {:cast, id}, %{opponent_deck: deck} = config) when deck != nil do
    full = Map.get(config, :spend_cost, 0.0)

    with true <- full > 0,
         %{card: card} <- Enum.find(view.hand, &(&1.id == id)),
         worth when is_number(worth) <- answered(view, card) do
      answers = Enum.count(view.hand, &(answered(view, &1.card) != nil))
      full * better_to_come(view, worth, deck) / max(answers, 1)
    else
      _ -> 0.0
    end
  end

  defp spent(_view, _option, _config), do: 0.0

  # What a card that gets rid of one creature would take now: the worth of the best creature of theirs it removes
  # (0.0 with none), nil for any other card.
  defp answered(view, card) do
    cond do
      card.spell == nil or card.enchant != nil or Card.targets(card) == [] ->
        nil

      Card.role(card) == :removal ->
        case Spells.removal_best(view, card) do
          {_, worth} -> worth
          nil -> 0.0
        end

      Card.role(card) == :burn ->
        case Enum.find(card.spell.effects, &match?({:damage, n, _} when is_integer(n), &1)) do
          {:damage, n, _} ->
            for(
              c <- Fight.creatures(view, Enum.find(view.order, &(&1 != view.player))),
              Characteristics.toughness(view, c) - c.damage <= n,
              do: Fight.value(view, c)
            )
            |> Enum.max(fn -> 0.0 end)

          nil ->
            nil
        end

      true ->
        nil
    end
  end

  @doc """
  The chance that among the cards the opponent holds and the next three they draw there is a creature worth at
  least 2 more than `worth` (`Doppelgang.Agents.Fight.value/2` of its card), by their decklist less what has been
  seen of it (`Doppelgang.Knowledge.unseen/3`).
  """
  def better_to_come(view, worth, deck) do
    them = Enum.find(view.order, &(&1 != view.player))
    unseen = Doppelgang.Knowledge.unseen(view, them, deck)
    total = unseen |> Map.values() |> Enum.sum()

    better =
      for {name, n} <- unseen,
          card = Card.get(name),
          Card.creature?(card),
          object = %Doppelgang.Object{id: -1, card: card, owner: them, controller: them},
          Fight.value(view, object) >= worth + 2,
          reduce: 0,
          do: (sum -> sum + n)

    if total == 0,
      do: 0.0,
      else: 1 - :math.exp(-(view.players[them].hand + 3) * better / total)
  end

  @doc "Whether `option` uses an ability of a permanent that costs only mana and tapping: nothing that is kept by not using it."
  def free?(view, {:activate, id, i}) do
    with %{} = source <- Enum.find(view.battlefield, &(&1.id == id)),
         %{kind: :activated, cost: [_ | _] = cost} <-
           Enum.at(Characteristics.abilities(view, source), i) do
      Enum.all?(cost, &(&1 == :tap or match?({:mana, _}, &1)))
    else
      _ -> false
    end
  end

  def free?(_view, _option), do: false

  @doc """
  Whether the rules' `choice` waits for the next moment the lookahead weighs plays in: a cast with the stack empty,
  outside those moments, by an agent whose lookahead weighs its plays.
  """
  def waits?(%{stack: []} = view, {:cast, _} = choice, config) do
    Map.get(config, :wait_for_window, false) and config.deck != nil and
      config.opponent_deck != nil and any_time?(view, choice) and
      not Consider.window?(view, config.consider_steps) and not asked_for?(view, config)
  end

  def waits?(_view, _choice, _config), do: false

  # Its own upkeep or draw step when `consider_steps:` names it: there the rules' play is weighed already.
  defp asked_for?(view, config) do
    view.active == view.player and view.step in [:upkeep, :draw] and
      view.step in config.consider_steps
  end
end
