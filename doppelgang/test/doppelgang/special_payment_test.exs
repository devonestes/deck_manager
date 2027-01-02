defmodule Doppelgang.SpecialPaymentTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Mana, State}

  # The second player's first main phase, about to plot the top card of their library for `cost`.
  defp plotting(permanents, cost) do
    {s, _, _} = start()
    s = pass_until(s, at(1, :main1))
    p = s.active
    s = Enum.reduce(permanents, s, fn name, s -> s |> put(p, name) |> elem(1) end)
    {p, %{s | pending: {:foretelling, p, hd(State.player(s, p).library).id, cost, :plot}}}
  end

  # The kinds of end every order of the steps offered comes to.
  defp ends(%{pending: {:foretelling, _, _, _, _}} = s) do
    case options(s) do
      [:decline] -> [:stuck]
      options -> options |> Enum.flat_map(&ends(act!(s, &1))) |> Enum.uniq()
    end
  end

  defp ends(_s), do: [:paid]

  test "a filter leaves the mana a special action's cost still needs, whatever is tapped first" do
    for {permanents, cost} <- [
          {["Sungrass Prairie", "Mountain", "Swamp"], [:G, :B]},
          {["Boros Signet", "City of Brass", "Island"], [{:hybrid, :B, :G}, :W]},
          {["Mossfire Valley", "Plains", "Swamp"], [:B]},
          {["Crosis's Attendant", "Brushland", "Plains"], [:W]}
        ] do
      {p, s} = plotting(permanents, cost)
      assert Mana.affordable?(s, p, cost)
      assert ends(s) == [:paid]
    end
  end

  test "2 life pays for a Phyrexian symbol of a special action's cost" do
    {p, s} = plotting([], [{:phyrexian, :B}])
    assert options(s) == [{:phyrexian, :B}]
    s = act!(s, {:phyrexian, :B})
    assert s.pending == nil
    assert State.player(s, p).life == 18
  end

  test "a special action that can't be paid is taken back" do
    {p, s} = plotting([], [:B])
    library = State.player(s, p).library
    assert options(s) == [:decline]
    s = act!(s, :decline)
    assert s.pending == nil and s.priority == p
    assert State.player(s, p).library == library
  end
end
