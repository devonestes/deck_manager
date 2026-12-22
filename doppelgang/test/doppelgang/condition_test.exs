defmodule Doppelgang.ConditionTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.Condition

  @artifacts {:permanent, [{:types, [:artifact]}]}

  test "you control n or more permanents that meet a requirement" do
    {s, first, second} = start()
    {_, s} = put(s, first, "Ornithopter of Paradise")
    {_, s} = put(s, second, "Ornithopter of Paradise")
    assert Condition.holds?(s, {:control_at_least, 1, @artifacts}, first)
    refute Condition.holds?(s, {:control_at_least, 2, @artifacts}, first)
    {_, s} = put(s, first, "Ornithopter of Paradise")
    assert Condition.holds?(s, {:control_at_least, 2, @artifacts}, first)
  end

  # Dwynen's Elite made its token without another Elf: "another" wasn't checked.
  test "you control another: not the permanent whose ability it is" do
    for {others, tokens} <- [{[], 0}, {["Elvish Reclaimer"], 1}] do
      {s, first, _} = start()
      s = Enum.reduce(others, s, fn name, s -> s |> put(first, name) |> elem(1) end)
      {elite, s} = give(s, first, "Dwynen's Elite")
      s = s |> lands(first, "Forest", 2) |> pass_until(at(1, :main1)) |> cast(elite)
      s = s |> act!(:pass) |> act!(:pass) |> resolve()
      assert Enum.count(s.battlefield, & &1.token) == tokens
    end
  end

  test "an opponent controls a permanent that meets a requirement" do
    {s, first, second} = start()
    island = {:permanent, [{:subtype, :island}]}
    {_, s} = put(s, first, "Island")
    refute Condition.holds?(s, {:opponent_controls, island}, first)
    {_, s} = put(s, second, "Island")
    assert Condition.holds?(s, {:opponent_controls, island}, first)
  end

  test "a land that enters tapped unless a condition holds (614.1c)" do
    {s, first, _second} = start()
    card = %{enters_tapped: {:unless, {:control, {:permanent, [{:subtype, :swamp}]}}}}
    assert Doppelgang.State.enters_tapped?(s, first, card)
    {_, s} = put(s, first, "Swamp")
    refute Doppelgang.State.enters_tapped?(s, first, card)
  end
end
