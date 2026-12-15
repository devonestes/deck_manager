defmodule Doppelgang.MonarchTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp hand_size(s, p), do: length(State.hand(s, p))

  describe "the monarch (724)" do
    test "draws at the beginning of their end step, and loses it to combat damage" do
      {s, first, second} = start()
      s = lands(s, first, "Plains", 4)
      {sentinels, s} = give(s, first, "Palace Sentinels")
      s = s |> main(first) |> cast(sentinels) |> resolve() |> resolve()
      assert s.monarch == first

      hand = hand_size(s, first)
      # A triggered ability (724.2), on the stack as the end step begins.
      s = pass_until(s, &(&1.step == :end))
      assert [%{card: %{name: "The Monarch"}}] = s.stack
      s = resolve(s)
      assert hand_size(s, first) == hand + 1

      {bears, s} = put(s, second, "Grizzly Bears")
      s = pass_until(s, &(&1.turn == 2 and &1.step == :declare_attackers))
      s = s |> attack([bears]) |> block([])
      s = pass_until(s, &(&1.stack != []))
      # Combat damage to the monarch triggers: its controller becomes the monarch.
      assert s.monarch == first
      s = resolve(s)
      assert s.monarch == second
    end
  end

  test "a stun counter stops one untap (122.1d); Frost Trickster's creature skips its next" do
    {s, first, second} = start()
    {bears, s} = put(s, second, "Grizzly Bears")
    s = lands(s, first, "Island", 3)
    {trickster, s} = give(s, first, "Frost Trickster")
    s = s |> main(first) |> cast(trickster) |> resolve()
    s = s |> act!({:target, {:permanent, bears}}) |> resolve()
    assert State.permanent(s, bears).tapped
    s = pass_until(s, &(&1.turn == 2 and &1.step == :upkeep))
    assert State.permanent(s, bears).tapped
    s = pass_until(s, &(&1.turn == 4 and &1.step == :upkeep))
    refute State.permanent(s, bears).tapped

    s = State.update_permanent(s, bears, &%{&1 | tapped: true, counters: %{stun: 1}})
    s = pass_until(s, &(&1.turn == 6 and &1.step == :upkeep))
    assert State.permanent(s, bears).tapped and State.permanent(s, bears).counters == %{}
    s = pass_until(s, &(&1.turn == 8 and &1.step == :upkeep))
    refute State.permanent(s, bears).tapped
  end

  test "Jhessian Thief draws when it deals combat damage to a player" do
    {s, first, _} = start()
    {thief, s} = put(s, first, "Jhessian Thief")
    s = to_attacks(s)
    hand = hand_size(s, first)
    s = s |> attack([thief]) |> finish_combat() |> resolve()
    assert hand_size(s, first) == hand + 1
  end

  test "Gnarlback Rhino draws when its controller casts a spell that targets it" do
    {s, first, _} = start()
    {rhino, s} = put(s, first, "Gnarlback Rhino")
    s = lands(s, first, "Forest", 3)
    {might, s} = give(s, first, "Sylvan Might")
    s = main(s, first)
    hand = hand_size(s, first)
    s = s |> cast(might, [{:permanent, rhino}]) |> resolve() |> resolve()
    assert hand_size(s, first) == hand
  end

  test "you may: Conclave Naturalists' controller chooses whether to destroy" do
    {s, first, second} = start()
    {stone, s} = put(s, second, "Mind Stone")
    s = lands(s, first, "Forest", 5)
    {naturalists, s} = give(s, first, "Conclave Naturalists")
    s = s |> main(first) |> cast(naturalists) |> resolve()
    s = s |> act!({:target, {:permanent, stone}}) |> act!(:pass) |> act!(:pass)
    assert %{kind: :may, options: [:yes, :no]} = decision(s)
    no = s |> act!(:no) |> resolve()
    assert on_battlefield?(no, stone)
    yes = s |> act!(:yes) |> resolve()
    refute on_battlefield?(yes, stone)
  end
end
