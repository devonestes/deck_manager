defmodule Doppelgang.VintageAuditR6PermissionsTest do
  # Cards cast by a permission (Yawgmoth's Will, Lurrus, Mystic Forge, Fallen Shinobi): with
  # their alternative costs and other faces, as from the hand.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.State

  defp perm(id), do: {:target, {:permanent, id}}
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp the(s, p, name), do: hd(mine(s, p, name)).id
  defp no_hand(s, p), do: State.update_player(s, p, &%{&1 | hand: []})
  defp methods(s, id), do: for({:cast_with, ^id, m} <- options(s), do: m)
  defp prefer(wanted), do: fn d -> Enum.find(wanted, hd(d.options), &(&1 in d.options)) end

  # Yawgmoth's Will resolved, with these cards in the graveyard: their ids.
  defp will(cards) do
    {s, a, b} = table()
    s = no_hand(s, a)
    {will, s} = give(s, a, "Yawgmoth's Will")
    {bears, s} = put(s, b, "Grizzly Bears")

    {ids, s} =
      Enum.map_reduce(cards, s, fn name, s -> in_graveyard(s, a, name) end)

    s = s |> rich(a, 4) |> cast(will) |> resolve()
    {s, a, b, bears, ids}
  end

  test "Yawgmoth's Will: an Adventure, then the creature from exile" do
    {s, a, b, bears, [card]} = will(["Brazen Borrower"])
    assert Enum.sort(methods(s, card)) == Enum.sort([:permitted, {:permitted, :adventure}])
    s = s |> cast_with(card, {:permitted, :adventure}, [perm(bears)]) |> resolve()
    assert "Grizzly Bears" in hand(s, b)
    assert "Brazen Borrower" in exiled(s, a)
    card = Enum.find(State.player(s, a).exile, &(&1.card.name == "Brazen Borrower")).id
    s = s |> cast_with(card, :on_adventure) |> resolve()
    assert [_] = mine(s, a, "Brazen Borrower")
  end

  test "Yawgmoth's Will: evoke, 4 life, two Mountains, bestow, impending" do
    {s, a, _, bears, [snuff]} = will(["Snuff Out"])
    s = s |> cast_with(snuff, {:permitted, :alternative}, [perm(bears)]) |> resolve()
    refute on_battlefield?(s, bears)
    assert life(s, a) == 16 and "Snuff Out" in exiled(s, a)

    {s, a, _, bears, [solitude]} = will(["Solitude"])
    refute {:permitted, :evoke} in methods(s, solitude)
    {white, s} = give(s, a, "Mana Tithe")
    s = act!(s, {:cast_with, solitude, {:permitted, :evoke}})
    s = if s.pending, do: act!(s, {:exile, white}), else: s
    s = finish(s, prefer([perm(bears)]))
    refute on_battlefield?(s, bears)
    assert "Solitude" in exiled(s, a) and mine(s, a, "Solitude") == []

    {s, a, _, bears, [nantuko]} = will(["Springheart Nantuko"])
    s = s |> cast_with(nantuko, {:permitted, :bestow}, [perm(bears)]) |> resolve()
    assert size(s, bears) == {3, 3} and graveyard(s, a) == []

    {s, a, _, _, [overlord]} = will(["Overlord of the Mistmoors"])
    s = s |> cast_with(overlord, {:permitted, :impending}) |> finish()
    assert counters(s, the(s, a, "Overlord of the Mistmoors"), :time) == 4
  end

  test "a modal card's land back from the graveyard, one land play" do
    {s, a, _, _, [card, forest]} = will(["Witch Enchanter", "Forest"])
    assert {:play_land_back, card} in options(s)
    s = s |> act!({:play_land_back, card}) |> act!({:pay_life, 3})
    assert [_] = mine(s, a, "Witch-Blessed Meadow")
    refute {:play_graveyard_land, forest} in options(s)
  end

  test "Lurrus: bestow from the graveyard is that permission too, an Adventure isn't a permanent" do
    {s, a, _} = table()
    {_, s} = put(s, a, "Lurrus of the Dream-Den")
    {bears, s} = put(s, a, "Grizzly Bears")
    {nantuko, s} = in_graveyard(s, a, "Springheart Nantuko")
    {stone, s} = in_graveyard(s, a, "Mind Stone")
    {borrower, s} = in_graveyard(s, a, "Brazen Borrower")
    s = rich(s, a)
    assert methods(s, borrower) == []
    s = s |> cast_with(nantuko, {:permitted, :bestow}, [perm(bears)]) |> resolve()
    assert size(s, bears) == {3, 3}
    assert methods(s, stone) == []
  end

  test "Fallen Shinobi: the Adventure free, its owner's in exile yours to cast; no alternative costs" do
    {s, a, b} = table()
    {shinobi, s} = put(s, a, "Fallen Shinobi")
    s = s |> to_attacks() |> no_hand(b) |> no_hand(a)
    {_, s} = on_top(s, b, "Bonecrusher Giant")
    {_, s} = on_top(s, b, "Solitude")
    s = s |> act!({:attack, shinobi}) |> act!(:done) |> pass_until(at(3, :main2))
    [giant] = for o <- State.player(s, b).exile, o.card.name == "Bonecrusher Giant", do: o.id
    [solitude] = for o <- State.player(s, b).exile, o.card.name == "Solitude", do: o.id
    {_, s} = give(s, a, "Mana Tithe")
    assert methods(s, solitude) == [:may_play]
    assert Enum.sort(methods(s, giant)) == Enum.sort([:may_play, {:may_play, :adventure}])
    s = act!(s, {:cast_with, giant, {:may_play, :adventure}})
    s = s |> act!({:target, {:player, b}})
    assert s.pending == nil
    s = resolve(s)
    assert life(s, b) == 20 - 5 - 2
    assert "Bonecrusher Giant" in exiled(s, b)
    # 715.3d: the player who cast it, not its owner, may cast it from there, for its cost.
    [giant] = for o <- State.player(s, b).exile, o.card.name == "Bonecrusher Giant", do: o.id
    s = lands(s, a, "Mountain", 3)
    s = s |> cast_with(giant, :on_adventure) |> resolve()
    assert hd(mine(s, a, "Bonecrusher Giant")).owner == b
  end

  test "Mystic Forge: only what would be an artifact or colourless spell" do
    {s, a, _} = table()
    {_, s} = put(s, a, "Mystic Forge")
    {_, s} = put(s, a, "Grizzly Bears")
    s = rich(s, a)
    {borrower, s} = on_top(s, a, "Brazen Borrower")
    assert methods(s, borrower) == []
  end
end
