defmodule Doppelgang.NextSharedLastTest do
  # Single rules of the last cards of the shared list.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.State

  # Takes the first option of each choice and passes, until a choice of `kind` is asked.
  defp until(s, kind) do
    cond do
      s.pending != nil and decision(s).kind == kind -> s
      s.pending != nil -> s |> act!(hd(options(s))) |> until(kind)
      true -> s |> act!(:pass) |> until(kind)
    end
  end

  defp library(s, p), do: for(o <- State.player(s, p).library, do: o.card.name)

  describe "Ilharg, the Raze-Boar: into its owner's library third from the top (401.4)" do
    test "when it's put into exile from the battlefield" do
      {s, a, b} = table()
      s = lands(s, b, "Plains", 1)
      {boar, s} = put(s, a, "Ilharg, the Raze-Boar")
      {path, s} = give(s, b, "Path to Exile")
      s = s |> act!(:pass) |> cast(path, [{:permanent, boar}])
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :may))
      s = s |> act!(:yes) |> finish()

      assert Enum.at(library(s, a), 2) == "Ilharg, the Raze-Boar" and
               State.player(s, a).exile == []
    end

    test "when it dies, or not" do
      {s, a, b} = table()
      s = lands(s, b, "Mountain", 2)
      {boar, s} = put(s, a, "Ilharg, the Raze-Boar")
      {bolts, s} = Enum.map_reduce(1..2, s, fn _, s -> give(s, b, "Lightning Bolt") end)
      s = act!(s, :pass)
      s = Enum.reduce(bolts, s, &cast(&2, &1, [{:permanent, boar}]))
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :may))
      declined = s |> act!(:no) |> finish()
      assert graveyard(declined, a) == ["Ilharg, the Raze-Boar"]
      s = s |> act!(:yes) |> finish()
      assert Enum.at(library(s, a), 2) == "Ilharg, the Raze-Boar" and graveyard(s, a) == []
    end
  end

  test "Jodah, the Unifier: +X/+X for legendary creatures; a legendary spell cascades (702.85a)" do
    {s, a, _} = table()
    s = rich(s, a)
    {jodah, s} = put(s, a, "Jodah, the Unifier")
    {bears, s} = put(s, a, "Grizzly Bears")
    assert size(s, jodah) == {6, 6} and size(s, bears) == {2, 2}
    {_, s} = on_top(s, a, "Emet-Selch, Unsundered")
    {_, s} = on_top(s, a, "Miirym, Sentinel Wyrm")
    {_, s} = on_top(s, a, "Grizzly Bears")
    {_, s} = on_top(s, a, "Forest")
    {boar, s} = give(s, a, "Ilharg, the Raze-Boar")
    s = cast(s, boar)
    s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :may))
    s = s |> act!(:yes) |> finish()
    # Miirym costs six, not less than five: it's passed over with the Forest and the Bears.
    assert [_] = mine(s, a, "Emet-Selch, Unsundered")
    assert [_] = mine(s, a, "Ilharg, the Raze-Boar")
    assert size(s, jodah) == {8, 8}
    bottom = s |> library(a) |> Enum.take(-3) |> Enum.sort()
    assert bottom == ["Forest", "Grizzly Bears", "Miirym, Sentinel Wyrm"]
    # A spell that isn't legendary doesn't.
    {bears, s} = give(s, a, "Grizzly Bears")
    before = length(library(s, a))
    s = s |> cast(bears) |> finish()
    assert length(library(s, a)) == before
  end

  test "Rise of the Witch-king: another permanent card than the creature sacrificed" do
    {s, a, b} = table()
    s = rich(s, a)
    {_, s} = put(s, a, "Grizzly Bears")
    {_, s} = put(s, b, "Colossal Dreadmaw")
    {ring, s} = in_graveyard(s, a, "Sol Ring")
    {_, s} = in_graveyard(s, a, "Lightning Bolt")
    {rise, s} = give(s, a, "Rise of the Witch-king")
    s = s |> cast(rise) |> until(:may)
    assert "Grizzly Bears" in graveyard(s, a) and graveyard(s, b) == ["Colossal Dreadmaw"]
    s = act!(s, :yes)
    assert %{kind: :graveyard_take, options: options} = decision(s)
    assert Enum.reject(options, &(&1 == :done)) == [{:take, [ring]}]
    s = s |> act!({:take, [ring]}) |> finish()
    assert [_] = mine(s, a, "Sol Ring")
  end

  test "Ether: exiled for {U}; the next instant or sorcery cast this turn is copied (603.7c)" do
    {s, a, b} = table()
    {ether, s} = put(s, a, "Ether")
    s = lands(s, a, "Mountain", 2)
    {bolt, s} = give(s, a, "Lightning Bolt")
    s = Doppelgang.Mana.activate(s, a, ether, 0)
    assert State.player(s, a).mana == %{U: 1} and not on_battlefield?(s, ether)
    assert [%{card: %{name: "Ether"}}] = State.player(s, a).exile
    s = s |> cast(bolt, [{:player, b}]) |> finish()
    assert life(s, b) == 14
    # Once: not the spell after it.
    {bolt, s} = give(s, a, "Lightning Bolt")
    s = s |> cast(bolt, [{:player, b}]) |> finish()
    assert life(s, b) == 11
  end

  test "Ether: with no instant or sorcery cast that turn, nothing is copied a turn later" do
    {s, a, b} = table()
    {ether, s} = put(s, a, "Ether")
    s = lands(s, a, "Mountain", 1)
    s = s |> Doppelgang.Mana.activate(a, ether, 0) |> pass_until(at(3, :main1))
    {bolt, s} = give(s, a, "Lightning Bolt")
    s = s |> cast(bolt, [{:player, b}]) |> finish()
    assert life(s, b) == 17
  end
end
