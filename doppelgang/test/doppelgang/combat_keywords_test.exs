defmodule Doppelgang.CombatKeywordsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, State}

  defp o(s, id), do: State.permanent(s, id)
  defp pt(s, id), do: Characteristics.power_toughness(s, o(s, id))
  defp triggered(s), do: for(%{ability: %{}} = a <- s.stack, do: a)

  describe "bushido (702.45)" do
    test "Jade Avenger gets +2/+2 as it blocks, and survives a 3/3" do
      {s, first, second} = start()
      {bears, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 1})
      {avenger, s} = put(s, second, "Jade Avenger")
      s = s |> to_attacks() |> attack([bears]) |> block([{avenger, bears}]) |> resolve()
      assert pt(s, avenger) == {4, 4}
      s = finish_combat(s)
      assert on_battlefield?(s, avenger)
      refute on_battlefield?(s, bears)
    end

    test "becoming blocked by two creatures triggers it once (509.3d)" do
      {s, first, second} = start()
      {avenger, s} = put(s, first, "Jade Avenger")
      {a, s} = put(s, second, "Savannah Lions")
      {b, s} = put(s, second, "Elite Vanguard")
      s = s |> to_attacks() |> attack([avenger]) |> block([{a, avenger}, {b, avenger}])
      assert length(triggered(s)) == 1
      s = resolve(s)
      assert pt(s, avenger) == {4, 4}
    end
  end

  describe "provoke (702.39)" do
    test "Deftblade Elite untaps the target, which must block it if able" do
      {s, first, second} = start()
      {elite, s} = put(s, first, "Deftblade Elite")
      {other, s} = put(s, first, "Savannah Lions")
      {bears, s} = put(s, second, "Grizzly Bears", tapped: true)
      s = s |> to_attacks() |> attack([elite, other])
      s = s |> act!({:target, {:permanent, bears}}) |> resolve() |> act!(:yes)
      refute o(s, bears).tapped
      s = pass_until(s, &(decision(&1).kind == :block))
      assert options(s) == [{:block, bears, elite}]
      s = s |> act!({:block, bears, elite})
      assert :done in options(s)
    end

    test "the creature must block only in this combat (702.39a)" do
      {s, first, second} = start()
      {elite, s} = put(s, first, "Deftblade Elite")
      {bears, s} = put(s, second, "Grizzly Bears")
      s = s |> to_attacks() |> attack([elite])
      s = s |> act!({:target, {:permanent, bears}}) |> resolve() |> act!(:yes)
      assert Enum.any?(s.effects, &(&1[:must_block] == elite))

      s =
        s
        |> pass_until(&(decision(&1).kind == :block))
        |> act!({:block, bears, elite})
        |> act!(:done)

      s = s |> finish_combat() |> pass_until(&(&1.step == :main2))
      refute Enum.any?(s.effects, &Map.has_key?(&1, :must_block))
    end

    test "declining leaves the creature free to block" do
      {s, first, second} = start()
      {elite, s} = put(s, first, "Deftblade Elite")
      {bears, s} = put(s, second, "Grizzly Bears")
      s = s |> to_attacks() |> attack([elite])
      s = s |> act!({:target, {:permanent, bears}}) |> resolve() |> act!(:no)
      s = pass_until(s, &(decision(&1).kind == :block))
      assert :done in options(s)
    end
  end

  describe "blocking an additional creature (509.1a)" do
    test "a trampler counts what another attacker assigns the same blocker as lethal (510.1c)" do
      {s, first, second} = start()
      {a, s} = put(s, first, "Grizzly Bears")
      {_, s} = put(s, first, "Rancor", attached_to: a)
      {b, s} = put(s, first, "Grizzly Bears")
      {_, s} = put(s, first, "Rancor", attached_to: b)
      # A 4/4 that blocks both 4/2 tramplers.
      {entourage, s} = put(s, second, "Entourage of Trest")
      s = %{s | monarch: second}
      s = s |> to_attacks() |> attack([a, b])
      s = s |> act!({:block, entourage, a}) |> act!({:block, entourage, b}) |> act!(:done)
      # The first has one way: lethal (4) to it. The second then needn't assign it any.
      s = pass_until(s, &(decision(&1).kind == :assign_damage))
      assert %{player: ^first, context: %{attacker: ^b}, options: options} = decision(s)
      assert {:assign, [{entourage, 0}, {{:player, second}, 4}]} in options
    end

    test "Entourage of Trest blocks two attackers while you're the monarch and divides its damage" do
      {s, first, second} = start()
      {a, s} = put(s, first, "Savannah Lions")
      {b, s} = put(s, first, "Elite Vanguard")
      {entourage, s} = put(s, second, "Entourage of Trest", counters: %{p1p1: 1})
      s = %{s | monarch: second}
      s = s |> to_attacks() |> attack([a, b])
      s = s |> act!({:block, entourage, a})
      assert {:block, entourage, b} in options(s)
      s = s |> act!({:block, entourage, b}) |> act!(:done)
      s = pass_until(s, &(decision(&1).kind == :assign_damage))
      assert decision(s).player == second

      s =
        finish_combat(s, fn options ->
          Enum.find(options, &(&1 == {:assign, [{a, 3}, {b, 2}]}))
        end)

      refute on_battlefield?(s, a) or on_battlefield?(s, b)
      assert on_battlefield?(s, entourage)
    end

    test "without being the monarch it blocks one" do
      {s, first, second} = start()
      {a, s} = put(s, first, "Savannah Lions")
      {b, s} = put(s, first, "Elite Vanguard")
      {entourage, s} = put(s, second, "Entourage of Trest")
      s = s |> to_attacks() |> attack([a, b]) |> act!({:block, entourage, a})
      refute {:block, entourage, b} in options(s)
    end
  end
end
