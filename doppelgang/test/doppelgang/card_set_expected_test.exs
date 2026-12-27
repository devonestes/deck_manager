defmodule Doppelgang.CardSetExpectedTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, CardModel, CardSet, Environment}
  alias Doppelgang.CardModel.Context

  test "how many copies a draft's boosters hold, from the packs as printed" do
    {:ok, env} = Environment.parse("fdn")
    set = Environment.source(env)
    copies = CardSet.expected(set, 1)
    # Every card of a pack is one of them.
    assert_in_delta Enum.sum(Map.values(copies)), CardSet.pack_size(set), 0.5
    assert copies["Healer's Hawk"] > 5 * copies["Vivien Reid"]
    assert_in_delta CardSet.expected(set)["Vivien Reid"], 24 * copies["Vivien Reid"], 1.0e-9
  end

  test "a card's row says how many of it a draft has" do
    at = fn name ->
      Context.row({:fdn, []}, Card.get(name))
      |> Enum.at(Enum.find_index(Context.names(), &(&1 == "among: copies")))
    end

    assert at.("Healer's Hawk") > at.("Vivien Reid") + 1.5
    assert "among: copies" in CardModel.model_names()
  end
end
