defmodule Doppelgang.Agents.Controlling do
  @moduledoc """
  The answer to a decision made for another player (`Doppelgang.Decision` `by`, 723.1): that player
  is controlled by an opponent, who wants their turn to do them no good. One rule for every agent,
  from what the controlled player sees, which is what their controller sees too (723.4):

    * they do as little as they may: pass, don't attack, decline, find nothing
    * what they must lose (a card discarded, a permanent sacrificed) is the best they have, and
      what they must keep or take the worst
    * what's found for the controlling player to play (`context.for`) is the best there is

  A start, not a judgement: it never attacks badly with their creatures, wastes their removal or has
  them discard what they could have cast, which a person would do. A person who controls a bot isn't
  answered for (`DoppelgangWeb.GameSession`).
  """

  alias Doppelgang.{Card, Decision}

  @nothing [:pass, :done, :decline, :no, :no_target, :no_kick, :no_buyback, :no_bargain, :no_gift] ++
             [:no_waterbend, :no_splice, :no_copy, :no_more, :fail_to_find]

  # Paying is for what's been begun: as it comes.
  @paying [:pay, :tap_cost, :exile_cost, :choose_cost, :remove_counter_cost, :divide]

  @losing [:discard, :sacrifice, :put_back, :return_to_hand, :exile_from_hand]

  @spec choose(map, Decision.t()) :: Decision.action()
  def choose(view, %Decision{kind: :search, options: options, context: %{for: _} = context}) do
    best(options, context.found ++ seen(view)) || hd(options)
  end

  def choose(_view, %Decision{kind: kind, options: options}) when kind in @paying,
    do: hd(options)

  def choose(view, %Decision{kind: kind, options: options, context: context}) do
    cards = shown(context) ++ seen(view)

    cond do
      nothing = Enum.find(@nothing, &(&1 in options)) -> nothing
      kind in @losing -> best(options, cards) || List.last(options)
      true -> worst(options, cards) || List.last(options)
    end
  end

  defp seen(view),
    do:
      view.hand ++
        view.battlefield ++
        Enum.flat_map(view.players, fn {_, player} -> player.graveyard ++ player.exile end)

  defp shown(context) do
    for key <- [:found, :cards, :revealed],
        is_list(context[key]),
        %{card: _} = o <- context[key],
        do: o
  end

  defp best(options, cards), do: by_worth(options, cards, &Enum.max_by/2)
  defp worst(options, cards), do: by_worth(options, cards, &Enum.min_by/2)

  # Of the options that are about one card, the one whose card is worth most, or least.
  defp by_worth(options, cards, pick) do
    worths =
      for option <- options,
          o = card_of(option, cards),
          do: {option, Card.mana_value(o.card) + if(Card.land?(o.card), do: 0, else: 1)}

    if worths != [], do: worths |> pick.(&elem(&1, 1)) |> elem(0)
  end

  defp card_of(option, cards) when is_tuple(option) do
    ids =
      case Tuple.to_list(option) do
        [_, id | _] when is_integer(id) -> [id]
        [_, {_, id}] when is_integer(id) -> [id]
        [_, [id]] when is_integer(id) -> [id]
        _ -> []
      end

    Enum.find(cards, &(&1.id in ids))
  end

  defp card_of(_option, _cards), do: nil
end
