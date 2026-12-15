defmodule Doppelgang.CostReductionsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Object, State}

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp bury(s, p, name) do
    object = %Object{id: s.next_id, card: Card.get(name), owner: p, controller: p}
    s = State.update_player(s, p, &%{&1 | graveyard: [object | &1.graveyard]})
    {object.id, %{s | next_id: s.next_id + 1}}
  end

  defp tapped(s, p), do: Enum.count(s.battlefield, &(&1.controller == p and &1.tapped))

  describe "cost reductions (601.2f)" do
    test "Tolarian Terror costs {1} less for each instant and sorcery card in the graveyard" do
      {s, first, _} = start()
      s = lands(s, first, "Island", 5)
      {terror, s} = give(s, first, "Tolarian Terror")
      s = main(s, first)
      refute {:cast, terror} in options(s)
      {_, s} = bury(s, first, "Lightning Bolt")
      {_, s} = bury(s, first, "Grizzly Bears")
      refute {:cast, terror} in options(s)
      {_, s} = bury(s, first, "Capsize")
      s = s |> cast(terror) |> resolve()
      assert Enum.any?(s.battlefield, &(&1.card.name == "Tolarian Terror"))
      assert tapped(s, first) == 5
    end

    test "Bone Picker costs {3} less once a creature has died this turn" do
      {s, first, second} = start()
      s = lands(s, first, "Swamp", 1)
      s = lands(s, first, "Mountain", 1)
      {picker, s} = give(s, first, "Bone Picker")
      {bolt, s} = give(s, first, "Lightning Bolt")
      {bears, s} = put(s, second, "Grizzly Bears")
      s = main(s, first)
      refute {:cast, picker} in options(s)
      s = s |> cast(bolt, [{:permanent, bears}]) |> resolve()
      s = s |> cast(picker) |> resolve()
      assert Enum.any?(s.battlefield, &(&1.card.name == "Bone Picker"))
    end

    test "affinity for creatures (702.41)" do
      {s, first, _} = start()
      s = lands(s, first, "Plains", 3)
      {beast, s} = give(s, first, "Salt Road Packbeast")
      {_, s} = put(s, first, "Grizzly Bears")
      {_, s} = put(s, first, "Grizzly Bears")
      s = main(s, first)
      refute {:cast, beast} in options(s)
      {_, s} = put(s, first, "Grizzly Bears")
      s = s |> cast(beast) |> resolve()
      assert tapped(s, first) == 3
    end

    test "Mocking Sprite makes its controller's instants and sorceries cost {1} less" do
      {s, first, second} = start()
      {_, s} = put(s, first, "Mocking Sprite")
      {bears, s} = put(s, second, "Grizzly Bears")
      {capsize, s} = give(s, first, "Capsize")
      s = lands(s, first, "Island", 2)
      s = main(s, first)
      s = act!(s, {:cast, capsize})
      s = if decision(s).kind == :buyback, do: act!(s, :no_buyback), else: s
      s = s |> act!({:target, {:permanent, bears}}) |> pay() |> resolve()
      refute on_battlefield?(s, bears)
      assert tapped(s, first) == 2
    end

    test "Search Party Captain costs {1} less for each creature attacked with this turn" do
      {s, first, _} = start()
      {a, s} = put(s, first, "Grizzly Bears")
      {b, s} = put(s, first, "Grizzly Bears")
      s = lands(s, first, "Plains", 2)
      s = s |> to_attacks() |> attack([a, b]) |> finish_combat()
      s = pass_until(s, &(&1.step == :main2 and &1.priority == first))
      {captain, s} = give(s, first, "Search Party Captain")
      s = s |> cast(captain) |> resolve()
      assert Enum.any?(s.battlefield, &(&1.card.name == "Search Party Captain"))
    end
  end

  describe "Phyrexian mana (107.4f)" do
    test "Mutagenic Growth is paid with 2 life without green mana" do
      {s, first, _} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      {growth, s} = give(s, first, "Mutagenic Growth")
      s = main(s, first)
      s = s |> act!({:cast, growth}) |> act!({:target, {:permanent, bears}})
      assert options(s) == [{:phyrexian, :G}]
      s = s |> act!({:phyrexian, :G}) |> resolve()
      assert life(s, first) == 18
    end

    test "Vault Skirge can be paid with black mana or life" do
      {s, first, _} = start()
      s = lands(s, first, "Swamp", 2)
      {skirge, s} = give(s, first, "Vault Skirge")
      s = s |> main(first) |> act!({:cast, skirge})
      assert {:phyrexian, :B} in options(s)
      s = s |> pay() |> resolve()
      assert life(s, first) == 20
      assert tapped(s, first) == 2
    end
  end
end
