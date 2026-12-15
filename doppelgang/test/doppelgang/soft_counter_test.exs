defmodule Doppelgang.SoftCounterTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  # The first player casts Grizzly Bears with `extra` untapped Forests left over; the
  # second answers with Mana Leak.
  defp leaked(extra) do
    {s, first, second} = start()
    s = s |> lands(first, "Forest", 2 + extra) |> lands(second, "Island", 2)
    {bears, s} = give(s, first, "Grizzly Bears")
    {leak, s} = give(s, second, "Mana Leak")
    s = s |> pass_until(at(1, :main1)) |> State.update_player(first, &%{&1 | lands_played: 1})
    s = s |> act!({:cast, bears})

    s =
      Enum.reduce(1..2, s, fn _, s ->
        act!(s, hd(for {:activate, _, _} = o <- options(s), do: o))
      end)

    s = s |> pay() |> act!(:pass) |> act!({:cast, leak})
    [spell] = for o <- s.stack, o.card.name == "Grizzly Bears", do: o.id
    s = s |> act!({:target, {:spell, spell}}) |> pay()
    {s |> act!(:pass) |> act!(:pass), first, second}
  end

  test "a spell whose controller can't pay is countered at once (118.12)" do
    {s, first, _} = leaked(2)
    assert s.pending == nil
    assert "Grizzly Bears" in graveyard(s, first)
  end

  test "its controller may pay, a step at a time, or decline" do
    {s, first, _} = leaked(3)
    assert %{kind: :pay_unless, player: ^first, options: options} = decision(s)
    assert :decline in options

    s =
      Enum.reduce(1..3, s, fn _, s ->
        act!(s, hd(for {:activate, _, _} = o <- options(s), do: o))
      end)

    s = s |> act!({:pay, :G}) |> act!({:pay, :G}) |> act!({:pay, :G})
    assert s.pending == nil
    assert Enum.any?(s.stack, &(&1.card.name == "Grizzly Bears"))

    {s, first, _} = leaked(3)
    s = act!(s, :decline)
    assert "Grizzly Bears" in graveyard(s, first)
  end

  test "the rule-based agent pays when it can" do
    {s, _first, _} = leaked(3)
    decision = decision(s)
    view = Doppelgang.view(s, decision.player)
    rules = Doppelgang.Agents.Rules
    {action, _} = rules.choose(view, decision, rules.init(decision.player, []))
    assert match?({:activate, _, _}, action)
  end
end
