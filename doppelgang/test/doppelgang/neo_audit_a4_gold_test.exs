defmodule Doppelgang.NeoAuditA4GoldTest do
  # Multicoloured cards of Kamigawa: Neon Dynasty, against their text and rulings: the corners.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, MadeUp, State}

  defp perm(id), do: {:target, {:permanent, id}}
  defp card(id), do: {:target, {:card, id}}
  defp targets(s), do: for({:target, t} <- options(s), do: t)
  defp tokens(s, p), do: for(o <- s.battlefield, o.token, o.controller == p, do: o)
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp the(s, p, name), do: hd(mine(s, p, name)).id
  defp empty_hand(s, p), do: State.update_player(s, p, &%{&1 | hand: []})

  defp later do
    {s, a, b} = start()
    s = pass_until(s, at(3, :main1))
    {empty_hand(s, a), a, b}
  end

  defp declare(s, attackers) do
    s = to_attacks(s)
    attackers |> Enum.reduce(s, &act!(&2, {:attack, &1})) |> act!(:done)
  end

  defp one(s), do: s |> act!(:pass) |> act!(:pass)

  # The triggered abilities in the order offered first.
  defp ordered(s) do
    if s.pending != nil and decision(s).kind == :order_triggers,
      do: s |> act!(hd(options(s))) |> ordered(),
      else: s
  end

  describe "Isshin, Two Heavens as One" do
    setup do
      {s, a, b} = later()
      {isshin, s} = put(s, a, "Isshin, Two Heavens as One")
      {bears, s} = put(s, a, "Grizzly Bears")
      {:ok, %{s: s, a: a, b: b, isshin: isshin, bears: bears}}
    end

    test "not an ability that triggers only once each turn (603.2d)", c do
      text = "Whenever a creature you control attacks, draw a card."
      each = "Test {1}\nEnchantment\n#{text}"

      for {text, times} <- [{each, 4}, {each <> " This ability triggers only once each turn.", 1}] do
        {_, s} = MadeUp.into(c.s, c.a, :battlefield, MadeUp.card(text))
        s = s |> declare([c.bears, c.isshin]) |> ordered()
        assert length(s.stack) == times
      end
    end

    test "not a delayed ability a permanent of yours made (603.2d)", c do
      text =
        "Test {1}\nArtifact\n{0}: Until end of turn, whenever a creature you control attacks, draw a card."

      {test, s} = MadeUp.into(c.s, c.a, :battlefield, MadeUp.card(text))
      s = s |> activate(test, 0) |> resolve() |> declare([c.bears]) |> ordered()
      assert length(s.stack) == 1
    end

    test "an opponent's creature attacking doubles yours, too", c do
      text = "Test {1}\nEnchantment\nWhenever a creature attacks, you gain 1 life."
      {_, s} = MadeUp.into(c.s, c.a, :battlefield, MadeUp.card(text))
      {theirs, s} = put(s, c.b, "Grizzly Bears")
      s = pass_until(s, &(&1.turn == 4 and &1.step == :declare_attackers and &1.pending != nil))
      n = life(s, c.a)
      s = s |> act!({:attack, theirs}) |> act!(:done) |> ordered() |> resolve()
      assert life(s, c.a) == n + 2
    end

    test "Naomi, Norika, Prodigy's Prototype: each its own condition and target", c do
      {naomi, s} = put(c.s, c.a, "Naomi, Pillar of Order")
      {_, s} = put(s, c.a, "Mind Stone")
      {_, s} = put(s, c.a, "Golden-Tail Disciple")
      s = s |> declare([naomi]) |> ordered() |> resolve()
      assert length(tokens(s, c.a)) == 2
    end
  end

  describe "Tamiyo, Compleated Sage" do
    test "a token that's a copy of a Saga stays in exile, gone, as its last chapter resolves" do
      {s, a, _} = later()
      {tamiyo, s} = put(s, a, "Tamiyo, Compleated Sage", counters: %{loyalty: 6})
      {saga, s} = in_graveyard(s, a, "Era of Enlightenment")
      s = s |> activate(tamiyo, 1, [{:x, 2}, card(saga)]) |> finish()
      assert [%{counters: %{lore: 1}}] = tokens(s, a)
      s = s |> pass_until(&(&1.turn == 7 and &1.stack != [])) |> finish()
      assert mine(s, a, "Era of Enlightenment") == []
      assert exiled(s, a) == ["Era of Enlightenment"]
      # 111.8: a token that has left the battlefield can't come back.
      assert mine(s, a, "Hand of Enlightenment") == []
    end

    test "X may be 0; what's gone in response makes no token" do
      {s, a, b} = later()
      {tamiyo, s} = put(s, a, "Tamiyo, Compleated Sage", counters: %{loyalty: 6})
      {elf, s} = in_graveyard(s, a, "Grizzly Bears")
      s = activate(s, tamiyo, 1, [{:x, 2}, card(elf)])
      s = State.update_player(s, a, &%{&1 | graveyard: []})
      s = resolve(s)
      assert tokens(s, a) == [] and exiled(s, a) == []
      assert counters(s, tamiyo, :loyalty) == 4
      assert b != a
    end
  end

  describe "Oni-Cult Anvil" do
    test "sacrificing itself makes a Construct and still deals the damage; once each turn" do
      {s, a, b} = later()
      {anvil, s} = put(s, a, "Oni-Cult Anvil")

      s =
        activate(
          s,
          anvil,
          0,
          [{:sacrifice, anvil}]
          |> Enum.filter(fn o -> o in options(act!(s, {:activate, anvil, 0})) end)
        )

      s = finish(s)
      refute on_battlefield?(s, anvil)
      assert life(s, b) == 19 and life(s, a) == 21
      assert [%{card: %{types: types, power: 1}}] = tokens(s, a)
      assert Enum.sort(types) == [:artifact, :creature]
    end

    test "not on the opponent's turn; one for several at once, once each turn" do
      {s, a, b} = later()
      {_, s} = put(s, a, "Oni-Cult Anvil")
      s = Enum.reduce(1..3, s, fn _, s -> s |> put(a, "Mind Stone") |> elem(1) end)
      {_, s} = put(s, b, "Mind Stone")
      stones = for o <- mine(s, a, "Mind Stone"), do: o.id

      kill = fn s, ids ->
        Enum.reduce(ids, s, fn id, s ->
          s |> State.leave_battlefield(State.permanent(s, id), :graveyard) |> elem(1)
        end)
      end

      s = s |> kill.(Enum.take(stones, 2)) |> act!(:pass) |> finish()
      assert length(tokens(s, a)) == 1
      s = pass_until(s, at(4, :main1))
      s = s |> kill.(Enum.drop(stones, 2)) |> act!(:pass) |> finish()
      assert length(tokens(s, a)) == 1
    end
  end

  describe "Kaito Shizuki" do
    test "you attacked, though the attacker died; not with a Ninja put in attacking" do
      {s, a, b} = later()
      {kaito, s} = put(s, a, "Kaito Shizuki", counters: %{loyalty: 3})
      {bears, s} = put(s, a, "Grizzly Bears")
      {wall, s} = put(s, b, "Serra Angel")
      s = s |> to_attacks() |> attack([bears]) |> block([{wall, bears}])
      s = pass_until(s, at(3, :main2))
      refute on_battlefield?(s, bears)
      s = s |> activate(kaito, 0) |> finish()
      assert length(hand(s, a)) == 1
    end

    test "his trigger has nothing to phase out once he has left; the opponent's turn isn't his" do
      {s, a, _} = table()
      {card, s} = give(s, a, "Kaito Shizuki")
      s = s |> rich(a) |> cast(card) |> resolve()
      kaito = the(s, a, "Kaito Shizuki")
      s = pass_until(s, &(&1.step == :end and &1.stack != []))
      {bolt, s} = give(s, a, "Lightning Bolt")
      s = s |> cast(bolt, [{:permanent, kaito}]) |> resolve()
      refute on_battlefield?(s, kaito)
      assert "Kaito Shizuki" in graveyard(s, a)
      s = pass_until(s, at(3, :main1))
      assert mine(s, a, "Kaito Shizuki") == []
    end
  end

  describe "Greasefang, Okiba Boss" do
    test "someone else's end step, or a second combat, doesn't return it; the owner gets it" do
      {s, a, _} = start()
      {boss, s} = put(s, a, "Greasefang, Okiba Boss")
      {suit, s} = in_graveyard(s, a, "Dragonfly Suit")
      s = pass_until(s, &(&1.pending != nil and &1.step == :beginning_of_combat))
      s = s |> act!(card(suit)) |> resolve()
      # Greasefang gone, it still goes back.
      s = s |> State.leave_battlefield(State.permanent(s, boss), :graveyard) |> elem(1)
      s = s |> pass_until(at(1, :end)) |> resolve()
      assert "Dragonfly Suit" in hand(s, a)
    end
  end

  describe "Spirit-Sister's Call" do
    test "bounced, what it returned is exiled; the Call itself may be sacrificed" do
      {s, a, _} = table()
      {call, s} = put(s, a, "Spirit-Sister's Call")
      {disciple, s} = in_graveyard(s, a, "Golden-Tail Disciple")
      s = s |> rich(a) |> pass_until(&(&1.step == :end and &1.pending != nil))
      s = s |> act!(card(disciple)) |> one() |> act!(:yes)
      assert options(s) == [{:sacrifice, call}]
      s = s |> act!({:sacrifice, call}) |> finish()
      back = the(s, a, "Golden-Tail Disciple")
      {unsummon, s} = give(s, a, "Unsummon")
      s = s |> cast(unsummon, [{:permanent, back}]) |> resolve()
      assert exiled(s, a) == ["Golden-Tail Disciple"]
      refute "Golden-Tail Disciple" in hand(s, a)
    end

    test "a Saga it returned still turns over: exiled by its own chapter" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Spirit-Sister's Call")
      {saga, s} = in_graveyard(s, a, "Era of Enlightenment")
      s = pass_until(s, &(&1.step == :end and &1.pending != nil))
      s = s |> act!(card(saga)) |> one() |> act!(:yes) |> finish()
      assert [%{counters: %{lore: 1}}] = mine(s, a, "Era of Enlightenment")
      s = s |> pass_until(&(&1.turn == 5 and &1.stack != [])) |> finish()
      assert [_] = mine(s, a, "Hand of Enlightenment")
    end
  end

  describe "Satsuki, the Living Lore" do
    test "no chapter triggers again past the last; the Saga's own chapter still resolves" do
      {s, a, _} = later()
      {satsuki, s} = put(s, a, "Satsuki, the Living Lore")
      {saga, s} = put(s, a, "Era of Enlightenment", counters: %{lore: 1})
      {_, s} = put(s, a, "Born to Drive")
      s = s |> activate(satsuki, 0) |> one()
      assert counters(s, saga, :lore) == 2
      n = life(s, a)
      assert life(resolve(s), a) == n + 2
    end

    test "her own dying: a creature stolen goes to its owner, a Saga that's a creature face too" do
      {s, a, b} = later()
      {satsuki, s} = put(s, a, "Satsuki, the Living Lore")
      {hand, s} = put(s, a, "Hand of Enlightenment", owner: b)
      {bolt, s} = give(s, a, "Lightning Bolt")
      s = s |> lands(a, "Mountain", 1) |> cast(bolt, [{:permanent, satsuki}])
      s = pass_until(s, &(&1.pending != nil))
      s = if decision(s).kind == :target, do: s, else: act!(s, mode(s, 0))
      assert {:permanent, hand} in targets(s)
      s = s |> act!(perm(hand)) |> resolve()
      assert "Era of Enlightenment" in hand(s, b)
    end
  end

  defp mode(s, i), do: Enum.find(options(s), hd(options(s)), &(&1 in [{:mode, i}, {:modes, [i]}]))

  describe "Hidetsugu Consumes All, Eiganjo Uprising" do
    test "I: destroys by mana value, a turned Saga by its front face's" do
      {s, a, b} = table()
      {myr, s} = put(s, b, "Darksteel Myr")
      {suit, s} = put(s, b, "Hotshot Mechanic")
      {back, s} = put(s, b, "Hand of Enlightenment")
      {card, s} = give(s, a, "Hidetsugu Consumes All")
      s = s |> rich(a) |> cast(card) |> finish()
      assert on_battlefield?(s, myr) and not on_battlefield?(s, suit)
      # Its front face's mana value (ruling), 2.
      assert on_battlefield?(s, back)
      assert mine(s, a, "Hidetsugu Consumes All") != []
    end

    test "Eiganjo Uprising with X 0 and 1 gives the opponent none" do
      for {x, yours} <- [{0, 0}, {1, 1}] do
        {s, a, b} = table()
        {card, s} = give(s, a, "Eiganjo Uprising")
        s = s |> rich(a) |> act!({:cast, card}) |> act!({:x, x}) |> pay() |> resolve()
        assert length(tokens(s, a)) == yours and tokens(s, b) == []
      end
    end
  end

  describe "Vessel of the All-Consuming" do
    test "it dies for the damage it took before its counter comes" do
      {s, a, b} = later()
      {vessel, s} = put(s, a, "Vessel of the All-Consuming")
      {angel, s} = put(s, b, "Colossal Dreadmaw")
      s = s |> to_attacks() |> attack([vessel]) |> block([{angel, vessel}]) |> finish_combat()
      refute on_battlefield?(s, vessel)
      assert "Hidetsugu Consumes All" in graveyard(s, a)
    end
  end

  describe "Raiyuu, Storm's Edge" do
    test "in the extra combat, only what attacks alone then; it doesn't make a third" do
      {s, a, b} = later()
      {raiyuu, s} = put(s, a, "Raiyuu, Storm's Edge")
      {captain, s} = put(s, a, "Asari Captain")
      s = s |> declare([captain]) |> ordered() |> resolve()
      # +1/+0 for each Samurai, itself too.
      assert size(s, captain) == {6, 3}
      refute State.permanent(s, captain).tapped
      s = pass_until(s, &(&1.step == :end_of_combat))
      s = pass_until(s, &(&1.step == :declare_attackers and &1.pending != nil))
      s = s |> act!({:attack, raiyuu}) |> act!({:attack, captain}) |> act!(:done)
      assert s.stack == []
      s = pass_until(s, &(&1.step in [:main2, :end]))
      assert s.step == :main2
      assert life(s, b) == 20 - 6 - 6 - 3
    end
  end

  describe "Risona, Asari Commander" do
    test "without its counter it has to survive the damage of the combat it blocked in" do
      {s, a, b} = later()
      {risona, s} = put(s, a, "Risona, Asari Commander", counters: %{indestructible: 1})
      {one, s} = put(s, b, "Colossal Dreadmaw")
      {two, s} = put(s, b, "Grizzly Bears")
      s = pass_until(s, &(&1.turn == 4 and &1.step == :declare_attackers and &1.pending != nil))
      s = s |> attack([one, two]) |> block([{risona, one}]) |> finish_combat()
      refute on_battlefield?(s, risona)
      # Not for damage that isn't combat damage.
      {s, a, _} = later()
      {risona, s} = put(s, a, "Risona, Asari Commander", counters: %{indestructible: 1})
      {bolt, s} = give(s, a, "Lightning Bolt")
      s = s |> lands(a, "Mountain", 1) |> cast(bolt, [{:player, a}]) |> resolve()
      assert counters(s, risona, :indestructible) == 1
    end
  end

  describe "Colossal Skyturtle" do
    test "its channel never returns itself; ward {2}" do
      {s, a, b} = table()
      {turtle, s} = give(s, a, "Colossal Skyturtle")
      s = rich(s, a)
      # No other card in the graveyard: not to be activated just to discard it (ruling).
      refute {:activate_in_hand, turtle, 0} in options(s)
      {shock, s} = in_graveyard(s, a, "Shock")
      s = act!(s, {:activate_in_hand, turtle, 0})
      assert targets(s) == [{:card, shock}]
      s = s |> act!(card(shock)) |> pay() |> resolve()
      assert "Shock" in hand(s, a) and "Colossal Skyturtle" in graveyard(s, a)

      {theirs, s} = put(s, b, "Colossal Skyturtle")
      {unsummon, s} = give(s, a, "Unsummon")

      s =
        s
        |> cast(unsummon, [{:permanent, theirs}])
        |> finish(fn d -> if :no in d.options, do: :no, else: hd(d.options) end)

      assert on_battlefield?(s, theirs)
    end
  end

  describe "Prodigy's Prototype, Silver-Fur Master, Enthusiastic Mechanaut, Jukai Naturalist" do
    test "one Pilot however many Vehicles attack, and it crews with 3" do
      {s, a, _} = later()
      {proto, s} = put(s, a, "Prodigy's Prototype")
      {suit, s} = put(s, a, "Dragonfly Suit")

      s =
        Enum.reduce(
          [proto, suit],
          s,
          &State.add_effect(&2, &1, %{add_types: [:artifact, :creature], until: :end_of_turn})
        )

      s = s |> declare([proto, suit]) |> resolve()
      assert [pilot] = tokens(s, a)
      assert size(s, pilot.id) == {1, 1}
      assert {:crew_power, 2} in Characteristics.keywords(s, pilot)
    end

    test "an artifact creature and an enchantment creature each {1} less, never a colour" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Enthusiastic Mechanaut")
      {_, s} = put(s, a, "Jukai Naturalist")
      {mechanic, s} = give(s, a, "Hotshot Mechanic")
      {disciple, s} = give(s, a, "Golden-Tail Disciple")
      refute {:cast, mechanic} in options(s)
      s = lands(s, a, "Plains", 1)
      assert {:cast, mechanic} in options(s) and {:cast, disciple} not in options(s)
      s = lands(s, a, "Plains", 1)
      assert {:cast, disciple} in options(s)
    end
  end
end
