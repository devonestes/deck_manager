defmodule Doppelgang.ModesTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp count(s, name), do: Enum.count(s.battlefield, &(&1.card.name == name))

  describe "modal spells (700.2)" do
    test "the caster chooses a mode, then only its targets" do
      {s, first, second} = start()
      {bears, s} = put(s, second, "Grizzly Bears")
      {stone, s} = put(s, second, "Mind Stone")
      s = lands(s, first, "Mountain", 2)
      {abrade, s} = give(s, first, "Abrade")
      s = s |> main(first) |> act!({:cast, abrade})
      assert %{kind: :choose_modes, options: [{:modes, [0]}, {:modes, [1]}]} = decision(s)
      s = act!(s, {:modes, [1]})
      assert %{kind: :target, options: [{:target, {:permanent, ^stone}}]} = decision(s)
      s = s |> act!({:target, {:permanent, stone}}) |> pay() |> resolve()
      refute on_battlefield?(s, stone)
      assert State.permanent(s, bears).damage == 0
    end

    test "a mode whose targets can't be chosen isn't offered" do
      {s, first, second} = start()
      {_bears, s} = put(s, second, "Grizzly Bears")
      s = lands(s, first, "Mountain", 2)
      {abrade, s} = give(s, first, "Abrade")
      s = s |> main(first) |> act!({:cast, abrade})
      assert decision(s).options == [{:modes, [0]}]
    end

    test "choose one or both: Soul Manipulation counters a creature and returns one" do
      {s, first, second} = start()
      s = lands(s, first, "Island", 2) |> lands(first, "Swamp", 1) |> lands(second, "Forest", 2)
      {lions, s} = give(s, second, "Grizzly Bears")
      {dead, s} = put(s, first, "Grizzly Bears")
      {_, s} = State.leave_battlefield(s, State.permanent(s, dead), :graveyard)
      s = pass_until(s, &(&1.turn == 2 and &1.step == :main1 and &1.priority == second))
      # Given now: at 8 cards it would have been discarded in the first turn's cleanup.
      {manipulation, s} = give(s, first, "Soul Manipulation")
      s = s |> State.update_player(second, &%{&1 | lands_played: 1}) |> cast(lions)
      s = s |> act!(:pass) |> act!({:cast, manipulation})
      assert {:modes, [0, 1]} in options(s)
      [spell] = for o <- s.stack, o.card.name == "Grizzly Bears", do: o.id
      [card] = for o <- State.player(s, first).graveyard, do: o.id
      s = act!(s, {:modes, [0, 1]})
      s = s |> act!({:target, {:spell, spell}}) |> act!({:target, {:card, card}}) |> pay()
      s = resolve(s)
      assert "Grizzly Bears" in graveyard(s, second)
      assert Enum.any?(State.hand(s, first), &(&1.card.name == "Grizzly Bears"))
    end

    test "the rule-based agent casts Abrade for its damage" do
      {s, first, second} = start()
      {_stone, s} = put(s, second, "Mind Stone")
      {bears, s} = put(s, second, "Grizzly Bears")
      s = lands(s, first, "Mountain", 2)
      {abrade, s} = give(s, first, "Abrade")
      s = s |> main(first) |> act!({:cast, abrade})
      rules = Doppelgang.Agents.Rules

      choose = fn s ->
        elem(rules.choose(Doppelgang.view(s, first), decision(s), rules.init(first, [])), 0)
      end

      assert choose.(s) == {:modes, [0]}
      s = act!(s, {:modes, [0]})
      assert choose.(s) == {:target, {:permanent, bears}}
    end
  end

  test "fight: each deals damage equal to its power to the other (701.14)" do
    {s, first, second} = start()
    {mine, s} = put(s, first, "Grizzly Bears")
    {theirs, s} = put(s, second, "Grizzly Bears")
    s = lands(s, first, "Mountain", 1) |> lands(first, "Forest", 2)
    {smash, s} = give(s, first, "Savage Smash")
    s = s |> main(first) |> cast(smash, [{:permanent, mine}, {:permanent, theirs}]) |> resolve()
    refute on_battlefield?(s, theirs)
    assert State.permanent(s, mine).damage == 2
  end

  test "Momentary Blink returns the creature as a new object that enters again" do
    {s, first, _} = start()
    s = lands(s, first, "Plains", 3)
    {inspector, s} = give(s, first, "Thraben Inspector")
    {blink, s} = give(s, first, "Momentary Blink")
    s = s |> main(first) |> cast(inspector) |> resolve() |> resolve()
    [inspector] = for o <- s.battlefield, o.card.name == "Thraben Inspector", do: o.id
    s = s |> cast(blink, [{:permanent, inspector}]) |> resolve() |> resolve()
    refute on_battlefield?(s, inspector)
    assert count(s, "Thraben Inspector") == 1
    assert count(s, "Clue") == 2
  end
end
