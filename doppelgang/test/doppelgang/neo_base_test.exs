defmodule Doppelgang.NeoBaseTest do
  # Kamigawa: Neon Dynasty: faults the first cards read had in play.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.Characteristics

  defp the(s, id), do: Enum.find(s.battlefield, &(&1.id == id))
  defp keywords(s, id), do: Enum.sort(Characteristics.keywords(s, the(s, id)))

  describe "Nezumi Bladeblesser" do
    # Whether it has menace asked what's an artifact, which asked whether it has menace, until
    # the game was out of memory.
    test "has each keyword as long as its controller has a permanent of the type" do
      {s, a, b} = table()
      {rat, s} = put(s, a, "Nezumi Bladeblesser")
      {other, s} = put(s, a, "Nezumi Bladeblesser")
      {_, s} = put(s, b, "Mind Stone")
      assert keywords(s, rat) == []
      {_, s} = put(s, a, "Mind Stone")
      assert keywords(s, rat) == [:deathtouch]
      {_, s} = put(s, a, "Akki Ember-Keeper")
      assert keywords(s, rat) == [:deathtouch, :menace]
      assert keywords(s, other) == [:deathtouch, :menace]
      assert Characteristics.types(s, the(s, rat)) == [:creature]
    end

    test "sees an artifact that an effect makes one" do
      {s, a, _} = table()
      {rat, s} = put(s, a, "Nezumi Bladeblesser")
      {bears, s} = put(s, a, "Grizzly Bears")

      s =
        Doppelgang.State.add_effect(s, bears, %{add_types: [:artifact], until: :end_of_turn})

      assert keywords(s, rat) == [:deathtouch]
    end
  end
end
