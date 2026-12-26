defmodule Doppelgang.Agents.AimTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.Agents.Rules
  alias Doppelgang.State

  @deck Enum.flat_map(1..20, fn _ -> ["Forest", "Grizzly Bears"] end)
  @mine ["Grizzly Bears" | @deck]
  @theirs ["Ajani, Caller of the Pride" | @deck]

  defp only(name, weight) do
    i = Enum.find_index(Doppelgang.Value.names(), &(&1 == name))
    %{columns: [i], mean: [0.0], sd: [1.0], weights: [0.0, weight]}
  end

  # A 2/2 attacks an opponent with no creature and a planeswalker of 3 loyalty: more than it can take.
  defp attack do
    {s, first, second} = start([@deck, @deck])
    s = pass_until(s, at(3, :main1))
    {bears, s} = put(s, first, "Grizzly Bears")
    {ajani, s} = put(s, second, "Ajani, Caller of the Pride")

    s =
      State.put_battlefield(
        s,
        Enum.map(
          s.battlefield,
          &if(&1.id == ajani, do: %{&1 | counters: %{loyalty: 3}}, else: &1)
        )
      )

    s = pass_until(s, &(&1.turn == 3 and decision(&1).kind == :attack))
    {s, first, bears, ajani}
  end

  defp choice(s, me, opts) do
    config = Rules.init(me, [deck: @mine, opponent_deck: @theirs, learn: true] ++ opts)
    elem(Rules.choose(Doppelgang.view(s, me), decision(s), config), 0)
  end

  test "an attack goes at a planeswalker it can't finish off when the lookahead likes what that leaves" do
    {s, me, bears, ajani} = attack()
    loyalty = only("their loyalty", -1.0)
    assert choice(s, me, consider_model: loyalty) == {:attack, bears, ajani}
    # The rules alone aim at the player, and so does a lookahead that looks at life only.
    assert choice(s, me, consider_model: loyalty, consider_aims: false) == {:attack, bears}
    assert choice(s, me, consider_model: only("their life", -1.0)) == {:attack, bears}
  end

  test "one it can finish off is attacked as before" do
    {s, me, bears, ajani} = attack()

    s =
      State.put_battlefield(
        s,
        Enum.map(
          s.battlefield,
          &if(&1.id == ajani, do: %{&1 | counters: %{loyalty: 2}}, else: &1)
        )
      )

    assert choice(s, me, consider_model: only("their loyalty", -1.0)) == {:attack, bears, ajani}
    assert choice(s, me, consider_aims: false, consider: false) == {:attack, bears, ajani}
  end
end
