defmodule Doppelgang.NextSharedSearchTest do
  # 701.19: searching "your library and/or graveyard".
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  describe "Finale of Devastation" do
    setup do
      {s, a, _} = table()
      s = rich(s, a)
      {_, s} = on_top(s, a, "Colossal Dreadmaw")
      {library, s} = on_top(s, a, "Grizzly Bears")
      {graveyard, s} = in_graveyard(s, a, "Grizzly Bears")
      {_, s} = in_graveyard(s, a, "Colossal Dreadmaw")
      {spell, s} = give(s, a, "Finale of Devastation")
      s = s |> cast_choosing(spell, [{:x, 2}]) |> resolve()
      %{s: s, a: a, library: library, graveyard: graveyard}
    end

    test "a card of the graveyard that fits X, put onto the battlefield", %{s: s, a: a} = c do
      assert %{kind: :may} = decision(s)
      s = act!(s, :yes)
      assert options(s) == [{:take, [c.graveyard]}]
      s = s |> act!({:take, [c.graveyard]}) |> finish()
      assert [_] = mine(s, a, "Grizzly Bears")
      assert graveyard(s, a) -- ["Finale of Devastation"] == ["Colossal Dreadmaw"]
    end

    test "or the library searched, and shuffled", %{s: s, a: a} = c do
      s = act!(s, :no)
      assert options(s) == [{:search, c.library}, :fail_to_find]
      s = s |> act!({:search, c.library}) |> finish()
      assert [_] = mine(s, a, "Grizzly Bears")
      assert "Grizzly Bears" in graveyard(s, a)
    end
  end

  test "Delivery Moogle: with no such card in the graveyard, the library is searched" do
    {s, a, _} = table()
    s = rich(s, a)
    {ring, s} = on_top(s, a, "Sol Ring")
    {_, s} = in_graveyard(s, a, "Grizzly Bears")
    {moogle, s} = give(s, a, "Delivery Moogle")
    s = s |> cast(moogle) |> resolve() |> resolve()
    s = pass_until(s, &(&1.pending != nil))
    assert {:search, ring} in options(s)
    s = s |> act!({:search, ring}) |> finish()
    assert "Sol Ring" in hand(s, a)
  end
end
