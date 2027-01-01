defmodule Doppelgang.BlockOptionsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.Agents.Rules

  @deck Enum.flat_map(1..20, fn _ -> ["Forest", "Grizzly Bears"] end)
  @attacking ["Dokuchi Shadow-Walker" | @deck]
  @blocking ["Grizzly Bears", "Grizzly Bears", "Grizzly Bears" | @deck]

  # A value model that sees only how many creatures the opponent has: killing the attacker is all that counts.
  defp kills_only do
    i = Enum.find_index(Doppelgang.Value.names(), &(&1 == "their creatures"))
    %{columns: [i], mean: [0.0], sd: [1.0], weights: [0.0, -2.0]}
  end

  # From the review: a 5/5 attacks into three 2/2s. No one or two of them kill it, so the rules don't block, and
  # the three together were never an option.
  defp attacked do
    {s, first, second} = start([@deck, @deck])
    s = pass_until(s, at(3, :main1))
    {walker, s} = put(s, first, "Dokuchi Shadow-Walker")
    s = Enum.reduce(1..3, s, fn _, s -> s |> put(second, "Grizzly Bears") |> elem(1) end)
    s = s |> to_attacks() |> attack([walker])
    assert decision(s).kind == :block
    {s, second, walker}
  end

  defp config(second, opts) do
    Rules.init(
      second,
      [deck: @blocking, opponent_deck: @attacking, learn: true, consider_model: kills_only()] ++
        opts
    )
  end

  test "three blockers together on one attacker are weighed, and made when that is best" do
    {s, second, walker} = attacked()
    view = Doppelgang.view(s, second)

    assert {{:block, _, ^walker}, kept} = Rules.choose(view, decision(s), config(second, []))
    assert {_, [{:block, _, ^walker}, {:block, _, ^walker}, {:block, _, ^walker}]} = kept.block
  end
end
