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
  describe "Cloudsteel Kirin keeps a player in the game" do
    # Each of `holders` with an equipped creature; both decks are forty of `card`.
    defp held(holders, card \\ "Plains") do
      s = Doppelgang.new(List.duplicate(List.duplicate(card, 40), 2), seed: 1)

      for p <- holders, reduce: s do
        s ->
          {bears, s} = put(s, p, "Grizzly Bears")
          # Attached it is no creature (reconfigure); as one it would fall off.
          kirin = "Cloudsteel Kirin" |> Doppelgang.Card.get() |> Doppelgang.Card.on_battlefield()
          worn = Doppelgang.Card.reconfigured(kirin, true)
          {_, s} = put(s, p, "Cloudsteel Kirin", card: worn, attached_to: bears)
          s
      end
    end

    test "both, with nothing left to do about it: a draw as the turn ends" do
      ended = pass_on(held([0, 1]), 200)
      assert Doppelgang.decision(ended) == nil
      assert %{winner: nil, turn: 1} = Doppelgang.result(ended)
    end

    test "one, and the other can do nothing about it: the other has lost" do
      assert %{winner: 0, losers: %{1 => :no_way_out}} =
               Doppelgang.result(pass_on(held([0]), 200))

      assert %{winner: 1, losers: %{0 => :no_way_out}} =
               Doppelgang.result(pass_on(held([1]), 200))
    end

    test "an answer left in the library, the hand or play keeps the game going" do
      for holders <- [[0], [1], [0, 1]], card <- ["Banishing Slash", "Touch the Spirit Realm"] do
        ended = pass_on(held(holders, card), 60)
        assert ended.turn > 1
        assert Doppelgang.result(ended) == nil
      end

      # It can exile an artifact for as long as it is there.
      {_, s} = put(held([0]), 1, "Kappa Tech-Wrecker")
      s = pass_on(s, 60)
      assert s.turn > 1 and Doppelgang.result(s) == nil
    end

    test "nobody finds the answer: a draw after two turns for each card of a deck" do
      s = Map.put(held([0, 1], "Banishing Slash"), :turn, 79)
      assert %{winner: nil, turn: 80} = Doppelgang.result(pass_on(s, 2_000))
      assert Doppelgang.Turn.most_turns([List.duplicate("Plains", 60)]) == 120
    end

    test "what counts as an answer" do
      for {name, answer?} <- [
            {"Banishing Slash", true},
            {"Murder", true},
            {"Lightning Bolt", true},
            {"Pacifism", true},
            {"Unsummon", true},
            {"Grizzly Bears", false},
            {"Divination", false},
            {"Plains", false},
            {"Giant Growth", false},
            {"Seven-Tail Mentor", false},
            {"Go-Shintai of Shared Purpose", false}
          ],
          Doppelgang.Card.card?(name) do
        assert {name, Doppelgang.Stalemate.answer?(Doppelgang.Card.get(name), :to_come)} ==
                 {name, answer?}
      end
    end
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
