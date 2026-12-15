defmodule Doppelgang.LookBackTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  # Resolves everything on the stack, targeting `target` whenever a target is asked for.
  defp resolve_all(s, target) do
    case decision(s) do
      %{kind: :target} -> s |> act!({:target, target}) |> resolve_all(target)
      _ when s.stack != [] -> s |> resolve() |> resolve_all(target)
      _ -> s
    end
  end

  describe "603.10a: leaves-the-battlefield abilities look back in time" do
    test "Falkenrath Noble sees every creature that dies with it" do
      {s, first, second} = start()
      {noble, s} = put(s, first, "Falkenrath Noble")
      {rats, s} = put(s, first, "Crypt Rats")
      {bears, s} = put(s, second, "Grizzly Bears")
      s = s |> lands(first, "Swamp", 2) |> main(first)

      # Crypt Rats deals 2 damage to each creature and each player: all three die at once.
      s = act!(s, Enum.find(options(s), &match?({:activate, ^rats, _}, &1)))
      s = s |> act!({:x, 2}) |> pay() |> resolve()
      refute Enum.any?([noble, rats, bears], &on_battlefield?(s, &1))

      # Three triggers, one for each creature (itself included): 1 life each way.
      s = resolve_all(s, {:player, second})
      assert {life(s, first), life(s, second)} == {18 + 3, 18 - 3}
    end

    test "a creature that died earlier doesn't see a later death" do
      {s, first, second} = start()
      {_noble, s} = put(s, first, "Falkenrath Noble")
      {bears, s} = put(s, second, "Grizzly Bears")
      {lions, s} = put(s, second, "Savannah Lions")
      {bolt, s} = give(s, first, "Lightning Bolt")
      {shock, s} = give(s, first, "Shock")
      s = s |> lands(first, "Mountain", 2) |> main(first)

      s = s |> cast(bolt, [{:permanent, bears}]) |> resolve() |> resolve_all({:player, second})
      s = s |> cast(shock, [{:permanent, lions}]) |> resolve() |> resolve_all({:player, second})

      # One trigger each time, from the Noble.
      assert {life(s, first), life(s, second)} == {22, 18}
    end
  end

  describe "603.3a: a leaves-the-battlefield ability's controller" do
    test "Doomed Traveler's Spirit goes to the player who controlled it, not its owner" do
      {s, first, second} = start()
      {traveler, s} = put(s, first, "Doomed Traveler", owner: second)
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> lands(first, "Mountain", 1) |> main(first)
      s = s |> cast(bolt, [{:permanent, traveler}]) |> resolve() |> resolve()
      assert "Doomed Traveler" in graveyard(s, second)
      assert [%{controller: ^first}] = for(o <- s.battlefield, o.card.name == "Spirit", do: o)
    end
  end
end
