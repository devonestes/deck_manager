defmodule Doppelgang.PlaneswalkersTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Damage, State}

  @vraska "Vraska, Golgari Queen"

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp loyalty(s, id), do: Map.get(State.permanent(s, id).counters, :loyalty, 0)

  # Vraska cast from the hand, on the battlefield in `first`'s first main phase.
  defp vraska do
    {s, first, second} = start()
    {card, s} = give(s, first, @vraska)
    s = s |> lands(first, "Swamp", 2) |> lands(first, "Forest", 2) |> main(first)
    s = s |> cast(card) |> resolve()
    [walker] = for o <- s.battlefield, o.card.name == @vraska, do: o.id
    {s, first, second, walker}
  end

  test "a planeswalker enters with its printed loyalty (306.5b)" do
    {s, _first, _second, walker} = vraska()
    assert loyalty(s, walker) == 4
  end

  test "a loyalty ability's cost adds or removes loyalty; one a turn, as a sorcery (606)" do
    {s, _first, _second, walker} = vraska()
    assert {:activate, walker, 0} in options(s)
    s = s |> act!({:activate, walker, 0}) |> resolve()
    s = act!(s, :no)
    assert loyalty(s, walker) == 6
    refute Enum.any?(options(s), &match?({:activate, ^walker, _}, &1))
  end

  test "damage to a planeswalker removes loyalty; at 0 it goes to the graveyard (120.3c, 704.5i)" do
    {s, first, _second, walker} = vraska()
    source = State.permanent(s, walker)
    s = Damage.deal(s, source, {:permanent, walker}, 3, :damage)
    assert loyalty(s, walker) == 1
    assert State.permanent(s, walker).damage == 0
    s = Damage.deal(s, source, {:permanent, walker}, 5, :damage)
    s = act!(s, :pass)
    refute on_battlefield?(s, walker)
    assert @vraska in graveyard(s, first)
  end

  test "minus abilities need the loyalty to pay" do
    {s, _first, second, walker} = vraska()
    {bear, s} = put(s, second, "Grizzly Bears")
    refute {:activate, walker, 2} in options(s)
    s = s |> act!({:activate, walker, 1}) |> act!({:target, {:permanent, bear}}) |> resolve()
    refute on_battlefield?(s, bear)
    assert loyalty(s, walker) == 1
  end

  test "an emblem's \"that player loses the game\" (104.3e)" do
    {s, first, second, walker} = vraska()
    s = State.update_permanent(s, walker, &%{&1 | counters: %{loyalty: 9}})
    s = s |> act!({:activate, walker, 2}) |> resolve()
    {bear, s} = put(s, first, "Grizzly Bears")
    s = s |> to_attacks() |> attack([bear]) |> finish_combat()
    s = pass_until(s, &(&1.result != nil))
    assert s.result.winner == first
    assert s.result.losers == %{second => :effect}
  end
end
