defmodule Doppelgang.CardAuditF1CornersTest do
  # Rarer rulings on Foundations' cards (first half of the set).
  use ExUnit.Case, async: true

  import Doppelgang.{CardAudit, Scenario, Table}

  alias Doppelgang.{CardsInZones, State}

  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp about(s, id), do: for(o <- options(s), is_tuple(o), elem(o, 1) == id, do: o)
  defp keep(d), do: Enum.find([:keep, :done, :no], hd(d.options), &(&1 in d.options))

  test "Hare Apparent under Witness Protection still looks for Hares by name" do
    {s, a, _} = table()
    s = lands(s, a, "Tundra", 3)
    {_, s} = put(s, a, "Hare Apparent")
    {id, s} = give(s, a, "Hare Apparent")
    s = s |> cast(id) |> both_pass()
    [_, new] = mine(s, a, "Hare Apparent")
    {wp, s} = put(s, a, "Witness Protection", attached_to: new.id)
    assert on_battlefield?(s, wp)
    assert s |> finish() |> mine(a, "Rabbit") |> length() == 1
  end

  test "An Offer You Can't Refuse on a spell that can't be countered: two Treasures all the same" do
    {s, a, b} = table()
    s = lands(s, a, "Mountain", 6) |> lands(b, "Island", 1)
    {half, s} = put(s, a, "Delighted Halfling")
    {chandra, s} = give(s, a, "Chandra, Flameshaper")
    {offer, s} = give(s, b, "An Offer You Can't Refuse")
    s = act!(s, {:cast, chandra})
    # A red mana from the Halfling, not {C}.
    s = act!(s, Enum.find(options(s), &match?({:activate, ^half, i} when i > 0, &1)))
    s = s |> pay() |> act!(:pass) |> act!({:cast, offer})
    s = s |> act!(hd(options(s))) |> pay() |> resolve()
    assert length(mine(s, a, "Treasure")) == 2
    assert [_] = mine(s, a, "Chandra, Flameshaper")
  end

  test "Uncharted Voyage on a token: gone, and surveil still" do
    {s, a, b} = table()
    s = lands(s, a, "Island", 4)
    {t, s} = put(s, b, "Grizzly Bears", token: true)
    n = length(State.player(s, b).library)
    {card, s} = give(s, a, "Uncharted Voyage")
    s = s |> cast(card, [{:permanent, t}]) |> play_until(&asked?(&1, :surveil))
    s = finish(s)
    refute on_battlefield?(s, t)
    assert length(State.player(s, b).library) == n
  end

  test "Banishing Light on a token, and on a creature with an Aura and an Equipment" do
    {s, a, b} = table()
    s = lands(s, a, "Plains", 6)
    {t, s} = put(s, b, "Grizzly Bears", token: true)
    {card, s} = give(s, a, "Banishing Light")
    s = s |> cast(card) |> both_pass()
    s = if asked?(s, :target), do: act!(s, permanent(t)), else: s
    s = finish(s)
    [light] = mine(s, a, "Banishing Light")
    s = buried(s, light.id)
    s = if s.stack == [], do: s, else: finish(s)
    assert mine(s, b, "Grizzly Bears") == [] and exiled(s, b) == []

    {x, s} = put(s, b, "Grizzly Bears")
    {boots, s} = put(s, b, "Leyline Axe", attached_to: x)
    {aura, s} = put(s, b, "Twinblade Blessing", attached_to: x)
    {card, s} = give(s, a, "Banishing Light")
    s = s |> cast(card) |> both_pass()
    s = s |> act!(permanent(x)) |> finish()
    assert exiled(s, b) == ["Grizzly Bears"] and graveyard(s, b) == ["Twinblade Blessing"]
    assert State.permanent(s, boots).attached_to == nil
    refute on_battlefield?(s, aura)
  end

  test "Thousand-Year Storm: a copy keeps the modes and X" do
    {s, a, b} = table()
    s = s |> rich(a, 4) |> lands(a, "Swamp", 6)
    {_, s} = put(s, a, "Thousand-Year Storm")
    {x, s} = give(s, a, "Shock")
    {f, s} = give(s, a, "Seeker's Folly")
    s = s |> cast(x, [{:player, b}]) |> finish(&keep/1)
    {elves, s} = put(s, b, "Shivan Dragon")
    s = act!(s, {:cast, f})
    s = s |> act!(List.last(options(s))) |> pay() |> finish(&keep/1)
    assert size(s, elves) == {3, 3}
    {ex, s} = give(s, a, "Exsanguinate")
    s = s |> act!({:cast, ex}) |> act!({:x, 1}) |> pay() |> finish(&keep/1)
    # Itself and two copies.
    assert {life(s, a), life(s, b)} == {23, 18 - 3}
  end

  test "Thousand-Year Storm counts spells cast before it came, not last turn's nor an opponent's" do
    {s, a, b} = table()
    s = rich(s, a, 3) |> lands(b, "Mountain", 2)
    {x, s} = give(s, a, "Shock")
    {y, s} = give(s, a, "Shock")
    {theirs, s} = give(s, b, "Shock")
    s = s |> cast(x, [{:player, b}]) |> act!(:pass) |> cast(theirs, [{:player, a}]) |> finish()
    {_, s} = put(s, a, "Thousand-Year Storm")
    s = s |> cast(y, [{:player, b}]) |> finish(&keep/1)
    assert life(s, b) == 20 - 2 - 4
    s = pass_until(s, at(3, :main1))
    {z, s} = give(s, a, "Shock")
    s = s |> cast(z, [{:player, b}]) |> finish(&keep/1)
    assert life(s, b) == 12
  end

  test "Wary Thespian surveils as it enters" do
    {s, a, _} = table()
    s = lands(s, a, "Forest", 2)
    {id, s} = give(s, a, "Wary Thespian")
    s = s |> cast(id) |> both_pass() |> both_pass()
    assert asked?(s, :surveil)
  end

  test "Mischievous Mystic: the first card drawn before it came" do
    {s, a, _} = table()
    s = lands(s, a, "Island", 2)
    s = State.draw_n(s, a, 1)
    s = s |> act!(:pass) |> pass_until(&(&1.stack == []))
    {_, s} = put(s, a, "Mischievous Mystic")
    s = State.draw_n(s, a, 1)
    s = if s.stack == [], do: act!(s, :pass), else: s
    s = finish(s)
    faeries = for o <- s.battlefield, o.token, :faerie in o.card.subtypes, do: o
    assert length(faeries) == 1
  end

  test "Zul Ashur: dead again, the Zombie is another card and can't be cast again" do
    {s, a, _} = table()
    s = lands(s, a, "Swamp", 3)
    {z, s} = put(s, a, "Zul Ashur, Lich Lord")
    {gh, s} = in_graveyard(s, a, "Diregraf Ghoul")
    s = act!(s, {:activate, z, 0})
    s = if asked?(s, :target), do: act!(s, {:target, {:card, gh}}), else: s
    s = finish(s)
    s = s |> act!(hd(about(s, gh))) |> pay() |> finish()
    [g] = mine(s, a, "Diregraf Ghoul")
    s = buried(s, g.id)
    [again] = State.player(s, a).graveyard
    assert about(s, again.id) == []
  end

  test "Tinybones: cards discarded as a cost too; its owner can't play them; gone before it resolves" do
    {s, a, b} = table()
    s = lands(s, b, "Mountain", 3)
    {tb, s} = put(s, a, "Tinybones, Bauble Burglar")
    {[thrill, _], s} = CardsInZones.hand(s, b, ["Thrill of Possibility", "Shock"])
    s = s |> act!(:pass) |> act!({:cast, thrill})
    s = play_until(s, &(length(&1.stack) == 2 and &1.pending == nil))
    gone = s |> buried(tb) |> finish()
    # Its ability is on the stack already.
    assert exiled(gone, b) == ["Shock"]
    s = finish(s)
    assert exiled(s, b) == ["Shock"]
    shock = hd(State.player(s, b).exile).id
    s = s |> pass_until(at(2, :main1))
    assert decision(s).player == b and about(s, shock) == []
  end

  test "Etali: X is 0 for a spell cast free" do
    {s, a, b} = table()
    {e, s} = put(s, a, "Etali, Primal Storm")
    s = to_attacks(s)
    {_, s} = on_top(s, a, "Exsanguinate")
    s = s |> lands(a, "Swamp", 5) |> act!({:attack, e}) |> act!(:done) |> both_pass()
    s = pick(s, "Exsanguinate")
    s = finish(s)
    assert {life(s, a), life(s, b)} == {20, 20}
    assert Enum.all?(mine(s, a, "Swamp"), &(not &1.tapped))
  end

  test "Self-Reflection by flashback; the copy of a token; Extravagant Replication without a target" do
    {s, a, _} = table()
    s = lands(s, a, "Island", 4)
    {_, s} = put(s, a, "Extravagant Replication")
    idle = pass_until(s, at(3, :main1))
    assert Enum.count(idle.battlefield, & &1.token) == 0
    {card, s} = in_graveyard(s, a, "Self-Reflection")
    {x, s} = put(s, a, "Helpful Hunter", token: true, counters: %{p1p1: 1})
    n = length(hand(s, a))
    s = s |> act!(hd(about(s, card))) |> act!(permanent(x)) |> pay() |> finish()
    [_, c] = mine(s, a, "Helpful Hunter")
    assert size(s, c.id) == {1, 1} and length(hand(s, a)) == n + 1
    assert exiled(s, a) == ["Self-Reflection"]
  end

  test "Cataclysmic Gearhulk's rule too: one permanent kept for two types, seen by a bot" do
    {s, a, b} = table()
    {l, s} = put(s, a, "Liliana, Dreadhorde General", counters: %{loyalty: 9})
    {[orni, bears], s} = put_all(s, b, ["Ornithopter", "Grizzly Bears"])
    s = s |> activate(l, 2) |> both_pass() |> act!({:keep, orni})
    assert Enum.sort(options(s)) == Enum.sort([{:keep, orni}, {:keep, bears}])
    config = Doppelgang.Agents.Rules.init(b, consider: false)
    view = Doppelgang.View.for_player(s, b)
    assert {{:keep, ^bears}, _} = Doppelgang.Agents.Rules.choose(view, decision(s), config)
  end
end
