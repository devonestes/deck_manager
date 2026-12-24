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

  # With one each neither could win or lose: a game went on past turn 400 with no cards left.
  test "two Cloudsteel Kirins that keep both players in the game end in a draw" do
    decks = List.duplicate(List.duplicate("Plains", 40), 2)
    s = Doppelgang.new(decks, seed: 1)

    s =
      for p <- 0..1, reduce: s do
        s ->
          {bears, s} = put(s, p, "Grizzly Bears")
          {_, s} = put(s, p, "Cloudsteel Kirin", attached_to: bears)
          s
      end

    pass = {Doppelgang.Agents.Rules, Doppelgang.Agents.Rules.init(0, [])}
    other = {Doppelgang.Agents.Rules, Doppelgang.Agents.Rules.init(1, [])}
    s = Map.put(s, :turn, 119)
    assert %{result: %{winner: nil}} = Doppelgang.Game.run(s, %{0 => pass, 1 => other})

    # The engine ends it, whatever drives the game (self-play has a loop of its own).
    ended = pass_on(s, 2_000)
    assert Doppelgang.decision(ended) == nil
    assert %{winner: nil, turn: 120} = Doppelgang.result(ended)
  end

  defp pass_on(s, 0), do: s

  defp pass_on(s, n) do
    case Doppelgang.decision(s) do
      nil ->
        s

      %{options: options} ->
        choice = Enum.find([:pass, :done], hd(options), &(&1 in options))
        {:ok, s} = Doppelgang.act(s, choice)
        pass_on(s, n - 1)
    end
  end
end
