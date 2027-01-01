defmodule Doppelgang.Agents.OptionTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.Agents.{Option, Student}

  @deck Enum.flat_map(1..20, fn _ -> ["Forest", "Grizzly Bears"] end)

  defp view(deciding, asked \\ %{}) do
    {s, me, _} = start([@deck, @deck])
    s = pass_until(s, at(3, :main1))

    s
    |> Doppelgang.view(me)
    |> Map.merge(%{deciding: deciding, asked: Map.put(asked, :kind, deciding)})
  end

  defp inputs(view, option),
    do: Student.names() |> Enum.zip(Student.features(view, option, false)) |> Map.new()

  test "what an option names, and what it counts" do
    assert Option.groups({:scry, [1, 2], [3]}) == [[1, 2], [3]]
    assert Option.groups({:target, {:permanent, 4}}) == [[4]]
    assert Option.groups({:block, 5, 6}) == [[5], [6]]
    assert Option.groups({:activate, 5, 1}) == [[5]]
    assert Option.groups({:assign, [{5, 2}, {6, 0}, {{:player, 1}, 3}]}) == [[5]]
    assert Option.numbers({:assign, [{5, 2}, {6, 0}]}) == [2, 0]
    assert Option.groups(:done) == [] and Option.numbers(:done) == []

    for tag <- [:x, :divide, :additional, :energy, :life, :pay_life, :times, :trigger_first] do
      assert Option.groups({tag, 3}) == []
      assert Option.numbers({tag, 3}) == [3]
    end
  end

  test "a small number is no card, though one with that id is in view" do
    view = view(:divide)
    card = hd(view.hand)
    low = %{view | hand: [%{card | id: 2} | tl(view.hand)]}

    for option <- [{:divide, 2}, {:additional, 2}, {:energy, 2}, {:life, 2}],
        do: assert(inputs(low, option)["known"] == 0.0)

    assert inputs(low, {:discard, 2})["known"] == 1.0
    assert inputs(low, {:divide, 2})["number"] == 0.2
  end

  test "modes, arrangements and orders look different to the network" do
    {id, s} = with {s, me, _} <- start([@deck, @deck]), do: give(s, me, "Perils of the Past")
    me = s.priority
    card = Doppelgang.Card.get("Perils of the Past")
    spell = %Doppelgang.Object{id: id, card: card, owner: me, controller: me}

    view =
      s
      |> Doppelgang.view(me)
      |> Map.merge(%{
        stack: [spell],
        hand: [],
        deciding: :choose_modes,
        asked: %{kind: :choose_modes, spell: id}
      })

    [pump, destroy] = for m <- [0, 1], do: Student.features(view, {:modes, [m]}, false)
    assert pump != destroy

    assert inputs(view, {:modes, [1]})["option: removal"] >
             inputs(view, {:modes, [0]})["option: removal"]

    view = view(:scry)
    [a, b | _] = Enum.uniq_by(view.hand, & &1.card.name)
    {a, b} = {a.id, b.id}

    options = [
      {:scry, [a, b], []},
      {:scry, [b, a], []},
      {:scry, [a], [b]},
      {:scry, [b], [a]},
      {:scry, [], [a, b]}
    ]

    assert options |> Enum.map(&Student.features(view, &1, false)) |> Enum.uniq() |> length() == 5
  end

  test "there is a number for every name" do
    assert length(Student.features(view(:may), :yes, false)) == length(Student.names())
  end
end
