defmodule Doppelgang.NeoAuditA3BotTest do
  # What the Rules agent chooses for cards of Kamigawa: Neon Dynasty.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.Agents.Rules
  alias Doppelgang.State

  defp choice(s) do
    d = decision(s)
    agent = Rules.init(d.player, deck: List.duplicate("Plains", 60))
    d.player |> then(&Rules.choose(Doppelgang.view(s, &1), d, agent)) |> elem(0)
  end

  setup do
    {s, a, b} = table()
    {mine, s} = put(s, a, "Grizzly Bears")
    {_, s} = put(s, b, "Llanowar Elves")
    {angel, s} = put(s, b, "Serra Angel")
    %{s: rich(s, a), a: a, b: b, mine: mine, angel: angel}
  end

  test "Unstoppable Ogre stops their best creature blocking, not one of its own", c do
    {ogre, s} = give(c.s, c.a, "Unstoppable Ogre")
    s = s |> cast(ogre) |> resolve()
    assert choice(s) == {:target, {:permanent, c.angel}}
  end

  test "Awakened Awareness on theirs, with no counters for it", c do
    {aura, s} = give(c.s, c.a, "Awakened Awareness")
    s = act!(s, {:cast, aura})
    assert choice(s) == {:x, 0}
    s = act!(s, {:x, 0})
    assert choice(s) == {:target, {:permanent, c.angel}}
  end

  test "Go-Shintai of Lost Wisdom mills the opponent; Invoke the Winds takes theirs", c do
    {_, s} = put(c.s, c.a, "Go-Shintai of Lost Wisdom")
    s = s |> pass_until(&(&1.step == :end and &1.pending != nil)) |> act!(:yes)
    s = if s.pending, do: s, else: resolve(s)
    s = if decision(s).kind == :pay, do: pay(s), else: s
    assert choice(s) == {:target, {:player, c.b}}

    {winds, s} = give(lands(c.s, c.a, "Island", 2), c.a, "Invoke the Winds")
    s = act!(s, {:cast, winds})
    assert choice(s) == {:target, {:permanent, c.angel}}
    assert State.permanent(s, c.mine) != nil
  end
end
