defmodule Doppelgang.BlockOptionsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.Agents.{Consider, Rules}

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
    assert {_, [{_, ^walker}, {_, ^walker}, {_, ^walker}]} = kept.block

    assert {:done, _} = Rules.choose(view, decision(s), config(second, block_options: :narrow))
  end

  test "the blocks weighed: a blocker moved to another attacker, and gangs of two and three" do
    {s, second, walker} = attacked()
    view = Doppelgang.view(s, second)
    [b1, b2, b3] = for {:block, b, ^walker} <- options(s), do: b
    able = for b <- [b1, b2, b3], a <- [walker, -1], do: {b, a}

    wide = Consider.blocks(view, [{b1, walker}], able, %{}) |> Enum.map(&Enum.sort/1)
    assert [{b1, walker}] in wide and [] in wide
    assert [{b1, -1}] in wide
    assert Enum.sort([{b1, walker}, {b2, walker}, {b3, walker}]) in wide
    assert Enum.sort([{b1, walker}, {b2, -1}, {b3, -1}]) in wide

    narrow = Consider.blocks(view, [{b1, walker}], able, %{block_options: :narrow})
    refute [{b1, -1}] in narrow
  end

  test "when what is left unblocked would kill, chump blocks in front of the biggest are weighed" do
    {s, first, second} = start([@deck, @deck])
    s = pass_until(s, at(3, :main1))
    {walker, s} = put(s, first, "Dokuchi Shadow-Walker")
    {bears, s} = put(s, first, "Grizzly Bears")
    s = Enum.reduce(1..3, s, fn _, s -> s |> put(second, "Grizzly Bears") |> elem(1) end)
    s = s |> to_attacks() |> attack([walker, bears])
    able = for {:block, b, a} <- options(s), do: {b, a}

    # At 2 life both must be stopped, at 6 only the 5/5.
    for {life, chumped} <- [{2, [walker, bears]}, {6, [walker]}] do
      view =
        s
        |> Doppelgang.State.update_player(second, &%{&1 | life: life})
        |> Doppelgang.view(second)

      assert [[], chumps | _] = Consider.blocks(view, [], able, %{})
      assert Enum.map(chumps, &elem(&1, 1)) == chumped
      assert chumps |> Enum.map(&elem(&1, 0)) |> Enum.uniq() |> length() == length(chumped)
    end
  end
end
