defmodule Doppelgang.NeoAuditA4MoreTest do
  # More white and multicoloured cards of Kamigawa: Neon Dynasty, against their text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.State

  defp perm(id), do: {:target, {:permanent, id}}
  defp targets(s), do: for({:target, t} <- options(s), do: t)
  defp tokens(s, p), do: for(o <- s.battlefield, o.token, o.controller == p, do: o)
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp the(s, p, name), do: hd(mine(s, p, name)).id

  defp later do
    {s, a, b} = start()
    s = pass_until(s, at(3, :main1))
    {State.update_player(s, a, &%{&1 | hand: []}), a, b}
  end

  # Its last chapter resolves as the third turn's main phase begins.
  defp turned(front, back) do
    {s, a, b} = table()
    {_, s} = put(s, a, front, counters: %{lore: 2})
    s = s |> pass_until(&(&1.turn == 3 and &1.stack != [])) |> resolve()
    {s, a, b, the(s, a, back)}
  end

  test "Blade-Blizzard Kitsune put in after first-strike damage deals only regular damage" do
    {s, a, b} = later()
    {striker, s} = put(s, a, "Raiyuu, Storm's Edge")
    {bears, s} = put(s, a, "Grizzly Bears")
    {kitsune, s} = give(s, a, "Blade-Blizzard Kitsune")
    s = s |> lands(a, "Plains", 4) |> to_attacks() |> attack([striker, bears])
    s = if s.pending, do: block(s, []), else: s
    s = pass_until(s, &(life(&1, b) == 17 and &1.priority == a))
    s = s |> act!({:activate_in_hand, kitsune, 0}) |> act!({:return, bears}) |> pay() |> resolve()
    ninja = State.permanent(s, the(s, a, "Blade-Blizzard Kitsune"))
    assert ninja.tapped and has?(s, ninja.id, :double_strike)
    assert "Grizzly Bears" in hand(s, a)
    s = finish_combat(s)
    assert life(s, b) == 15

    # In time for both.
    {s, a, b} = later()
    {bears, s} = put(s, a, "Grizzly Bears")
    {kitsune, s} = give(s, a, "Blade-Blizzard Kitsune")
    s = s |> lands(a, "Plains", 4) |> to_attacks() |> attack([bears])
    s = if s.pending, do: block(s, []), else: s
    s = pass_until(s, &(&1.priority == a))
    s = s |> act!({:activate_in_hand, kitsune, 0}) |> act!({:return, bears}) |> pay() |> resolve()
    assert s |> finish_combat() |> life(b) == 16
  end

  test "the Sagas that turn over: a new object, not able to attack at once" do
    for {front, back, size, keyword} <- [
          {"Befriending the Moths", "Imperial Moth", {2, 4}, :flying},
          {"Era of Enlightenment", "Hand of Enlightenment", {2, 2}, :first_strike},
          {"The Fall of Lord Konda", "Fragment of Konda", {1, 3}, :defender},
          {"The Restoration of Eiganjo", "Architect of Restoration", {3, 4}, :vigilance},
          {"The Kami War", "O-Kagachi Made Manifest", {6, 6}, :trample}
        ] do
      {s, a, _, id} = turned(front, back)
      assert size(s, id) == size and has?(s, id, keyword)
      assert State.permanent(s, id).counters == %{}
      s = to_attacks(s)
      refute {:attack, id} in ((s.pending && options(s)) || [])
      assert mine(s, a, front) == []
    end
  end

  test "Repel the Vile and Wanderer's Intervention: their targets as they resolve" do
    {s, a, b} = table()
    {small, s} = put(s, b, "Grizzly Bears")
    {big, s} = put(s, b, "Colossal Dreadmaw")
    {saga, s} = put(s, b, "Golden-Tail Disciple")
    {repel, s} = give(s, a, "Repel the Vile")
    s = s |> rich(a) |> act!({:cast, repel})
    one = act!(s, Enum.at(options(s), 0))
    assert targets(one) == [{:permanent, big}]
    two = act!(s, Enum.at(options(s), 1))
    assert targets(two) == [{:permanent, saga}]
    s = two |> act!(perm(saga)) |> pay() |> resolve()
    assert exiled(s, b) == ["Golden-Tail Disciple"]
    s = State.update_player(s, a, &%{&1 | hand: []})
    {swing, s} = give(s, a, "Wanderer's Intervention")
    s = lands(s, a, "Plains", 1)
    refute {:cast, swing} in options(s)
    s = pass_until(s, &(&1.turn == 2 and &1.step == :declare_attackers and &1.pending != nil))
    s = s |> act!({:attack, small}) |> act!(:done) |> pass_until(&(&1.priority == a))
    s = s |> act!({:cast, swing})
    assert targets(s) == [{:permanent, small}]
    s = s |> act!(perm(small)) |> pay() |> resolve()
    refute on_battlefield?(s, small)
  end

  test "Lucky Offering: no life if its target is gone" do
    {s, a, b} = table()
    {stone, s} = put(s, b, "Mind Stone")
    {card, s} = give(s, a, "Lucky Offering")
    s = s |> rich(a) |> cast(card, [{:permanent, stone}])
    gone = s |> State.leave_battlefield(State.permanent(s, stone), :hand) |> elem(1) |> resolve()
    assert life(gone, a) == 20
    s = resolve(s)
    assert life(s, a) == 23 and not on_battlefield?(s, stone)
  end

  test "Sunblade Samurai: a basic Plains only, and the life without one" do
    {s, a, _} = table()
    s = State.update_player(s, a, &%{&1 | library: []})
    {_, s} = on_top(s, a, "Island")
    {card, s} = give(s, a, "Sunblade Samurai")
    s = s |> lands(a, "Island", 2) |> act!({:activate_in_hand, card, 0}) |> pay() |> finish()
    assert life(s, a) == 22 and "Island" not in hand(s, a)
    assert "Sunblade Samurai" in graveyard(s, a)
  end

  test "Sky-Blessed Samurai and Go-Shintai count what's there" do
    {s, a, _} = table()
    {_, s} = put(s, a, "Go-Shintai of Shared Purpose")
    {_, s} = put(s, a, "Go-Shintai of Ancient Wars")
    {_, s} = put(s, a, "Born to Drive")
    {samurai, s} = give(s, a, "Sky-Blessed Samurai")
    s = lands(s, a, "Plains", 4)
    {_, s} = put(s, a, "Golden-Tail Disciple")
    # Affinity: four enchantments (the Aura on nothing is put away), {W} never.
    s = s |> act!({:cast, samurai}) |> pay() |> resolve()
    assert mine(s, a, "Sky-Blessed Samurai") != []
    {_, s} = put(s, a, "Plains")
    s = pass_until(s, &(&1.step == :end and (&1.stack != [] or &1.pending != nil)))
    s = finish(s, fn d -> Enum.find([:yes, :no_target], hd(d.options), &(&1 in d.options)) end)
    assert length(tokens(s, a)) == 2
  end

  test "Gloomshrieker sacrificed is exiled; its ability can't return a card that isn't permanent" do
    {s, a, _} = table()
    {bears, s} = in_graveyard(s, a, "Grizzly Bears")
    {_, s} = in_graveyard(s, a, "Shock")
    {card, s} = give(s, a, "Gloomshrieker")
    s = s |> rich(a) |> cast(card) |> act!(:pass) |> act!(:pass)
    assert targets(s) == [{:card, bears}]
    s = s |> act!({:target, {:card, bears}}) |> resolve()
    s = State.sacrifice(s, a, State.permanent(s, the(s, a, "Gloomshrieker")))
    assert "Gloomshrieker" in exiled(s, a)
  end

  test "The Fall of Lord Konda, II: control stolen for a turn or for good goes back" do
    {s, a, b} = table()
    {_, s} = put(s, a, "The Fall of Lord Konda", counters: %{lore: 1})
    {mine, s} = put(s, b, "Grizzly Bears", owner: a)
    {theirs, s} = put(s, a, "Serra Angel", owner: b)
    s = s |> pass_until(&(&1.turn == 3 and &1.stack != [])) |> resolve()
    assert State.permanent(s, mine).controller == a
    assert State.permanent(s, theirs).controller == b
  end

  test "Intercessor's Arrest on a Vehicle: it can't be crewed; channel still works from hand" do
    {s, a, b} = later()
    {suit, s} = put(s, a, "Dragonfly Suit")
    {_, s} = put(s, a, "Hotshot Mechanic")
    assert {:activate, suit, 0} in options(s)
    {arrest, s} = put(s, b, "Intercessor's Arrest")
    s = State.set_attached(s, arrest, suit)
    refute {:activate, suit, 0} in options(s)
  end

  test "Hotshot Mechanic crews with 4 power, alone" do
    {s, a, _} = later()
    {proto, s} = put(s, a, "Mobilizer Mech")
    {_, s} = put(s, a, "Hotshot Mechanic")
    assert {:activate, proto, 0} in options(s)
  end

  test "Hinata takes nothing off a spell without targets" do
    {s, a, _} = table()
    {_, s} = put(s, a, "Hinata, Dawn-Crowned")
    {card, s} = give(s, a, "Farewell")
    s = lands(s, a, "Plains", 5)
    refute {:cast, card} in options(s)
  end

  test "Regent's Authority on a Vehicle that's no creature isn't possible; on a legendary Shrine, one counter" do
    {s, a, _} = table()
    {_, s} = put(s, a, "Dragonfly Suit")
    {shrine, s} = put(s, a, "Go-Shintai of Shared Purpose")
    {card, s} = give(s, a, "Regent's Authority")
    s = s |> lands(a, "Plains", 1) |> act!({:cast, card})
    assert targets(s) == [{:permanent, shrine}]
    s = s |> act!(perm(shrine)) |> pay() |> resolve()
    assert size(s, shrine) == {3, 5} and counters(s, shrine, :p1p1) == 1
  end
end
