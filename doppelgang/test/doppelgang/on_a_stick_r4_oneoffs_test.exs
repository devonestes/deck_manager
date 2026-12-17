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

  describe "Sin, Spira's Punishment" do
    defp bury(s, p, name) do
      object = %Doppelgang.Object{
        id: s.next_id,
        card: Doppelgang.Card.get(name),
        owner: p,
        controller: p
      }

      s = State.update_player(s, p, &%{&1 | graveyard: [object | &1.graveyard]})
      %{s | next_id: s.next_id + 1}
    end

    defp sin_enters(graveyard) do
      {s, first, _} = start()
      s = Enum.reduce(graveyard, s, &bury(&2, first, &1))
      {sin, s} = give(s, first, "Sin, Spira's Punishment")
      s = s |> lands(first, "Swamp", 5) |> lands(first, "Forest", 1) |> lands(first, "Island", 1)
      s = s |> main(first) |> act!({:cast, sin}) |> pay() |> resolve() |> resolve()
      {s, first}
    end

    defp tokens(s), do: for(o <- s.battlefield, o.token, do: {o.card.name, o.tapped})

    test "copies a permanent card exiled at random, tapped" do
      {s, first} = sin_enters(["Lightning Bolt", "Grizzly Bears"])
      assert tokens(s) == [{"Grizzly Bears", true}]
      assert graveyard(s, first) == ["Lightning Bolt"]
    end

    test "repeats while the card exiled is a land, and stops when there's none left" do
      {s, first} = sin_enters(["Forest", "Forest"])
      assert tokens(s) == [{"Forest", true}, {"Forest", true}]
      assert graveyard(s, first) == []
    end

    test "with no permanent card, does nothing" do
      {s, first} = sin_enters(["Lightning Bolt"])
      assert tokens(s) == []
      assert graveyard(s, first) == ["Lightning Bolt"]
    end
  end
end
