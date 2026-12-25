defmodule Doppelgang.PayKeepsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.Agents.Rules
  alias Doppelgang.State

  # From the review: with a white one-drop and a blue two-drop in hand, the generic cost of an artifact was paid
  # with both Plains ("blue last"), and the Island left over could cast neither.
  defp paid(opts) do
    {s, first, _} = start()
    s = pass_until(s, at(3, :main1))
    s = s |> lands(first, "Plains", 2) |> lands(first, "Island", 1)
    {artifact, s} = give(s, first, "Reckoner Bankbuster")
    {_, s} = give(s, first, "Hotshot Mechanic")
    {_, s} = give(s, first, "Armguard Familiar")
    # (The Plains the hand started with are not what this is about.)
    s =
      State.update_player(s, first, fn p ->
        %{p | hand: Enum.reject(p.hand, &(&1.card.name == "Plains"))}
      end)

    config = Rules.init(first, consider: false)

    s = act!(s, {:cast, artifact})

    s =
      Stream.iterate(s, fn s ->
        {choice, _} =
          Rules.choose(Doppelgang.view(s, first), decision(s), Map.merge(config, Map.new(opts)))

        act!(s, choice)
      end)
      |> Enum.find(&(decision(&1).kind != :pay))

    for o <- s.battlefield, o.controller == first, not o.tapped, do: o.card.name
  end

  test "generic mana is paid with what leaves the most castable: the Plains for the one-drop stays" do
    assert paid([]) == ["Plains"]
  end

  test "the rule before it kept blue for last" do
    assert paid(pay_keeps: :demand) == ["Island"]
  end
end
