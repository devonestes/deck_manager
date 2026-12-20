defmodule Doppelgang.OrnithoptersW3bTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  describe "each other player sacrifices" do
    test "Grave Pact makes the opponent sacrifice a creature when one of yours dies" do
      {s, first, second} = start()
      s = lands(s, first, "Swamp", 3)
      {_, s} = put(s, first, "Grave Pact")
      {bears, s} = put(s, first, "Grizzly Bears")
      {theirs, s} = put(s, second, "Grizzly Bears")
      {murder, s} = give(s, first, "Murder")
      s = s |> main(first) |> cast(murder, [{:permanent, bears}]) |> resolve()
      refute on_battlefield?(s, bears)
      s = act!(s, hd(options(s)))
      refute on_battlefield?(s, theirs)
    end
  end

  describe "gains your choice of a keyword" do
    test "Practiced Offense counters your creatures and gives the chosen keyword" do
      {s, first, _} = start()
      s = lands(s, first, "Plains", 3)
      {bears, s} = put(s, first, "Grizzly Bears")
      {offense, s} = give(s, first, "Practiced Offense")
      s = s |> main(first) |> cast(offense, [{:player, first}, {:permanent, bears}])
      s = resolve(s)
      s = act!(s, {:choose, :lifelink})
      bears = State.permanent(s, bears)
      assert Doppelgang.Characteristics.power_toughness(s, bears) == {3, 3}
      assert :lifelink in Doppelgang.Characteristics.keywords(s, bears)
      refute :double_strike in Doppelgang.Characteristics.keywords(s, bears)
    end
  end

  describe "gift" do
    defp truce(promise?) do
      {s, first, second} = start()
      s = lands(s, first, "Plains", 2)
      {bears, s} = put(s, first, "Grizzly Bears")
      {truce, s} = give(s, first, "Dawn's Truce")
      s = s |> main(first) |> act!({:cast, truce}) |> act!(if promise?, do: :gift, else: :no_gift)
      s = s |> pay() |> resolve()
      {s, first, second, bears}
    end

    test "promised, the opponent draws a card and your permanents gain hexproof and indestructible" do
      {s, first, second, bears} = truce(true)
      assert length(State.player(s, second).hand) == 8
      keywords = Doppelgang.Characteristics.keywords(s, State.permanent(s, bears))
      assert :hexproof in keywords and :indestructible in keywords
      refute Doppelgang.Target.player_targetable?(s, first, second)
    end

    test "not promised, no card is drawn and nothing is indestructible" do
      {s, first, second, bears} = truce(false)
      assert length(State.player(s, second).hand) == 7
      keywords = Doppelgang.Characteristics.keywords(s, State.permanent(s, bears))
      assert :hexproof in keywords
      refute :indestructible in keywords
      refute Doppelgang.Target.player_targetable?(s, first, second)
    end
  end
end
