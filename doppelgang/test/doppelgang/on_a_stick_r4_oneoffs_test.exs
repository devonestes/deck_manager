defmodule Doppelgang.OnAStickR4OneoffsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  describe "Dr. Leonard \"Bones\" McCoy" do
    test "\"Dr. McCoy\" is its shortened name (201.4b)" do
      {:ok, card, _} =
        Doppelgang.Oracle.parse("""
        Dr. Leonard "Bones" McCoy {1}{G}{G}
        Legendary Creature — Human Doctor 3/2
        When Dr. McCoy enters, draw a card.
        """)

      assert [%{when: {:enters, :self, _}}] = card.triggers
    end

    test "a creature chosen that dies this turn returns at the next end step with a counter" do
      {s, first, _} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      {mccoy, s} = give(s, first, "Dr. Leonard \"Bones\" McCoy")
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> lands(first, "Forest", 3) |> lands(first, "Mountain", 1) |> main(first)
      s = s |> act!({:cast, mccoy}) |> pay() |> resolve()
      s = s |> act!({:modes, [1]}) |> act!({:target, {:permanent, bears}}) |> resolve()
      s = s |> cast(bolt, [{:permanent, bears}]) |> resolve()
      assert "Grizzly Bears" in graveyard(s, first)

      s = pass_until(s, &(&1.step == :end and &1.stack != []))
      s = resolve(s)
      refute "Grizzly Bears" in graveyard(s, first)
      returned = Enum.find(s.battlefield, &(&1.card.name == "Grizzly Bears"))
      assert returned.counters == %{p1p1: 1}
      assert returned.controller == first
    end
  end
end
