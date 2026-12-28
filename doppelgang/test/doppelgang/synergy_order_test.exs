defmodule Doppelgang.SynergyOrderTest do
  # Not async: it forgets what is known of all cards, to meet them again in another order.
  use ExUnit.Case, async: false

  alias Doppelgang.{Environment, Synergy}

  @tag timeout: 300_000
  test "what goes with a card doesn't depend on which cards were met first" do
    {:ok, env} = Environment.parse("neo")
    cards = env |> Environment.source() |> Environment.cards() |> Enum.uniq_by(& &1.name)
    # Among a whole set's cards not every cycle can be walked: which are is for the cards to say.
    some = cards |> Enum.sort_by(& &1.name) |> Enum.take_every(12)

    met = fn order ->
      Synergy.reset()
      for card <- order, do: Synergy.profile(card)
      for card <- some, do: {card.name, Synergy.fit(card, cards)}
    end

    first = met.(cards)
    assert met.(Enum.reverse(cards)) == first
    assert met.(Enum.sort_by(cards, &:erlang.phash2(&1.name))) == first
  end
end
