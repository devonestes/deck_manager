defmodule Doppelgang.OptionalActionTest do
  @moduledoc "An optional action (608.2c-d): `{:may, action, if_done, if_not}`."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Object, Oracle, State}

  # A card the engine reads from its text, put onto the battlefield.
  defp put_text(s, p, text) do
    {:ok, card, _tokens} = Oracle.parse(text)
    object = %Object{id: s.next_id, card: struct!(Card, card), owner: p, controller: p}
    {object.id, %{State.put_battlefield(s, s.battlefield ++ [object]) | next_id: s.next_id + 1}}
  end

  @toll """
  Toll Keeper {1}
  Creature — Human 1/1
  At the beginning of your upkeep, you may sacrifice another creature. If you don't, you lose 2 life.
  """

  test "the card reads as one optional action" do
    {:ok, card, _} = Oracle.parse(@toll)

    assert [
             %{
               effects: [
                 {:may, :you, [{:sacrifice_one, {:creature, [:another]}}], [],
                  [{:lose_life, 2, :you}]}
               ]
             }
           ] = card.triggers
  end

  test "chosen: the player picks what to sacrifice, and \"if you don't\" doesn't happen" do
    {s, first, _} = start()
    {keeper, s} = put_text(s, first, @toll)
    {bears, s} = put(s, first, "Grizzly Bears")
    s = pass_until(s, &(decision(&1).kind == :may))
    assert %{options: [:yes, :no], context: %{action: [{:sacrifice_one, _}]}} = decision(s)
    s = act!(s, :yes)
    # Not the source itself: "another".
    assert options(s) == [{:sacrifice, bears}]
    s = act!(s, {:sacrifice, bears})
    refute on_battlefield?(s, bears)
    assert on_battlefield?(s, keeper)
    assert life(s, first) == 20
  end

  test "declined: \"if you don't\" happens" do
    {s, first, _} = start()
    {_keeper, s} = put_text(s, first, @toll)
    {bears, s} = put(s, first, "Grizzly Bears")
    s = s |> pass_until(&(decision(&1).kind == :may)) |> act!(:no)
    assert on_battlefield?(s, bears)
    assert life(s, first) == 18
  end

  test "an action that can't be done isn't offered, and \"if you don't\" happens" do
    {s, first, _} = start()
    {_keeper, s} = put_text(s, first, @toll)
    s = pass_until(s, &(life(&1, first) < 20 or decision(&1).kind == :may))
    assert life(s, first) == 18
  end
end
