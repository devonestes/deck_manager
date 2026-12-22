defmodule Doppelgang.CardAuditS2AttacksTest do
  # Who and what was attacked: players against planeswalkers, and attackers that have left.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp tokens(s, p), do: for(o <- s.battlefield, o.token, o.controller == p, do: o)
  defp no_hand(s, p), do: State.update_player(s, p, &%{&1 | hand: []})
  defp set_life(s, p, n), do: State.update_player(s, p, &%{&1 | life: n})
  defp attacking(s, a, b), do: s |> to_attacks() |> no_hand(a) |> no_hand(b)
  defp declare(s, moves), do: moves |> Enum.reduce(s, &act!(&2, &1)) |> act!(:done)
  defp vraska(s, p), do: put(s, p, "Vraska, Golgari Queen", counters: %{loyalty: 4})

  describe "Preacher of the Schism" do
    setup do
      {s, a, b} = table()
      {preacher, s} = put(s, a, "Preacher of the Schism")
      {walker, s} = vraska(s, b)
      %{s: attacking(s, a, b), a: a, b: b, preacher: preacher, walker: walker}
    end

    test "tied for most life both happen; the opponent ahead a token; you ahead a card", c do
      %{s: s, a: a, b: b} = c
      tied = s |> declare([{:attack, c.preacher}]) |> finish()
      assert [vampire] = tokens(tied, a)
      assert size(tied, vampire.id) == {1, 1} and has?(tied, vampire.id, :lifelink)
      assert Characteristics.colours(tied, vampire) == [:W]
      assert length(hand(tied, a)) == 1 and life(tied, a) == 19

      behind = s |> set_life(a, 10) |> declare([{:attack, c.preacher}]) |> finish()
      assert length(tokens(behind, a)) == 1 and hand(behind, a) == [] and life(behind, a) == 10

      ahead = s |> set_life(b, 10) |> declare([{:attack, c.preacher}]) |> finish()
      assert tokens(ahead, a) == [] and length(hand(ahead, a)) == 1 and life(ahead, a) == 19
    end

    test "attacking a planeswalker makes no token, but may draw", c do
      s = c.s |> declare([{:attack, c.preacher, c.walker}]) |> finish()
      assert tokens(s, c.a) == []
      assert length(hand(s, c.a)) == 1 and life(s, c.a) == 19
    end
  end

  describe "Kurn, Son of Mogh" do
    setup do
      {s, a, b} = table()
      {kurn, s} = put(s, a, "Kurn, Son of Mogh")
      {bears, s} = put(s, a, "Grizzly Bears")
      {walker, s} = vraska(s, b)
      %{s: attacking(s, a, b), a: a, b: b, kurn: kurn, bears: bears, walker: walker}
    end

    test "draws one however many attack the player", c do
      s = c.s |> declare([{:attack, c.kurn}, {:attack, c.bears}]) |> finish()
      assert length(hand(s, c.a)) == 1 and life(s, c.a) == 19
    end

    test "nothing if only a planeswalker is attacked; another creature at the player is enough",
         c do
      s = c.s |> declare([{:attack, c.kurn, c.walker}]) |> finish()
      assert hand(s, c.a) == [] and life(s, c.a) == 20
      s = c.s |> declare([{:attack, c.kurn, c.walker}, {:attack, c.bears}]) |> finish()
      assert length(hand(s, c.a)) == 1 and life(s, c.a) == 19
    end

    test "killed in response: the opponent was attacked all the same", c do
      {bolt, s} = give(c.s, c.b, "Lightning Bolt")
      s = s |> lands(c.b, "Mountain", 1) |> declare([{:attack, c.kurn}]) |> act!(:pass)
      s = s |> cast(bolt, [{:permanent, c.kurn}]) |> finish()
      refute on_battlefield?(s, c.kurn)
      assert length(hand(s, c.a)) == 1 and life(s, c.a) == 19
    end
  end

  test "raid: you attacked, though the attacker died or changed sides since" do
    {s, a, b} = table()
    {champion, s} = put(s, a, "Bloodsoaked Champion")
    {wall, s} = put(s, b, "Wurmcoil Engine")
    s = s |> lands(a, "Swamp", 2) |> attacking(a, b)
    s = s |> attack([champion]) |> block([{wall, champion}]) |> finish_combat()
    assert [%{id: id}] = State.player(s, a).graveyard
    s = pass_until(s, at(3, :main2))
    assert {:activate_in_graveyard, id, 0} in options(s)
  end
end
