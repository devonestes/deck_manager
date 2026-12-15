defmodule Doppelgang.KickerTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, State}

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  describe "kicker (702.33)" do
    test "offered only when it could pay both; kicked Burst Lightning deals 4" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 1)
      {bolt, s} = give(s, first, "Burst Lightning")
      s = s |> main(first) |> act!({:cast, bolt})
      assert decision(s).kind == :target
      s = s |> act!({:target, {:player, second}}) |> pay() |> resolve()
      assert life(s, second) == 18

      {s, first, second} = start()
      s = lands(s, first, "Mountain", 5)
      {bolt, s} = give(s, first, "Burst Lightning")
      s = s |> main(first) |> act!({:cast, bolt})
      assert %{kind: :kicker, options: [:kick, :no_kick]} = decision(s)
      s = s |> act!(:kick) |> act!({:target, {:player, second}}) |> pay() |> resolve()
      assert life(s, second) == 16
      assert Enum.all?(s.battlefield, &(not Doppelgang.Card.land?(&1.card) or &1.tapped))
    end

    test "Into the Roil draws only if kicked" do
      {s, first, second} = start()
      {bears, s} = put(s, second, "Grizzly Bears")
      s = lands(s, first, "Island", 4)
      {roil, s} = give(s, first, "Into the Roil")
      s = main(s, first)
      hand = length(State.hand(s, first))
      s = s |> act!({:cast, roil}) |> act!(:kick) |> act!({:target, {:permanent, bears}})
      s = s |> pay() |> resolve()
      assert length(State.hand(s, first)) == hand
      refute on_battlefield?(s, bears)
    end

    test "a kicked Goblin Bushwhacker's enters ability gives haste and +1/+0" do
      {s, first, _} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      s = lands(s, first, "Mountain", 2)
      {goblin, s} = give(s, first, "Goblin Bushwhacker")

      s =
        s
        |> main(first)
        |> act!({:cast, goblin})
        |> act!(:kick)
        |> pay()
        |> resolve()
        |> resolve()

      bears = State.permanent(s, bears)
      assert Characteristics.power(s, bears) == 3 and Characteristics.has?(s, bears, :haste)

      {s, first, _} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      s = lands(s, first, "Mountain", 2)
      {goblin, s} = give(s, first, "Goblin Bushwhacker")
      s = s |> main(first) |> act!({:cast, goblin}) |> act!(:no_kick) |> pay() |> resolve()
      s = resolve(s)
      assert Characteristics.power(s, State.permanent(s, bears)) == 2
    end
  end

  describe "608.2h: an ability sees its source's kicker as it last existed" do
    test "a kicked Goblin Bushwhacker that has left still gives its bonus" do
      {s, first, _} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      s = lands(s, first, "Mountain", 2)
      {goblin, s} = give(s, first, "Goblin Bushwhacker")
      s = s |> main(first) |> act!({:cast, goblin}) |> act!(:kick) |> pay()
      s = s |> act!(:pass) |> act!(:pass)
      # Its enters ability is on the stack; the Bushwhacker leaves before it resolves.
      [%{ability: %{source: source}}] = s.stack
      s = State.destroy(s, State.permanent(s, source))
      refute on_battlefield?(s, source)
      s = resolve(s)
      bears = State.permanent(s, bears)
      assert Characteristics.power(s, bears) == 3 and Characteristics.has?(s, bears, :haste)
    end
  end

  describe "sacrificing as a cost (701.17)" do
    test "Village Rites: a creature is chosen and sacrificed as it's cast" do
      {s, first, _} = start()
      s = lands(s, first, "Swamp", 1)
      {rites, s} = give(s, first, "Village Rites")
      s = main(s, first)
      refute {:cast, rites} in options(s)
      {bears, s} = put(s, first, "Grizzly Bears")
      {_infiltrator, s} = put(s, first, "Gixian Infiltrator")
      s = act!(s, {:cast, rites})
      assert %{kind: :sacrifice} = decision(s)
      hand = length(State.hand(s, first))
      s = s |> act!({:sacrifice, bears}) |> pay() |> resolve() |> resolve()
      assert "Grizzly Bears" in graveyard(s, first)
      assert length(State.hand(s, first)) == hand + 2
      infiltrator = Enum.find(s.battlefield, &(&1.card.name == "Gixian Infiltrator"))
      assert infiltrator.counters == %{p1p1: 1}
    end

    test "Scorched Rusalka sacrifices a creature to deal 1 damage" do
      {s, first, second} = start()
      {rusalka, s} = put(s, first, "Scorched Rusalka")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = lands(s, first, "Mountain", 1)
      s = main(s, first)
      s = s |> act!({:activate, rusalka, 0}) |> act!({:target, {:player, second}})
      assert %{kind: :sacrifice, options: options} = decision(s)
      assert {:sacrifice, bears} in options and {:sacrifice, rusalka} in options
      s = s |> act!({:sacrifice, bears}) |> pay() |> resolve()
      assert life(s, second) == 19
    end

    test "a creature that can't block isn't offered as a blocker" do
      {s, first, second} = start()
      {_feeder, s} = put(s, second, "Carrion Feeder")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> to_attacks() |> attack([bears])
      assert decision(s).options == [:done] or decision(s).kind != :block
    end
  end
end
