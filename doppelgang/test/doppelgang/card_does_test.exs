defmodule Doppelgang.CardDoesTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Card

  defp does(name), do: name |> Card.get() |> Card.does() |> Enum.sort()

  test "a spell does what its role says" do
    assert does("Lightning Bolt") == [:burn]
    assert Card.role(Card.get("Lightning Bolt")) == :burn
  end

  test "a creature does what its triggered and activated abilities do" do
    assert does("Man-o'-War") == [:removal]
    assert does("Mulldrifter") == [:draw]
    assert does("Yawgmoth, Thran Physician") == [:draw, :removal]
    assert does("Grizzly Bears") == []
  end

  test "a card returning itself to its owner's hand isn't removal" do
    assert does("Rancor") == [:pump]
  end

  test "a planeswalker does what its loyalty abilities do" do
    assert :removal in does("Vraska, Golgari Queen")
  end
end
