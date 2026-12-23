defmodule Doppelgang.NeoAuditA4WhiteTest do
  # White cards of Kamigawa: Neon Dynasty, against their text and rulings: the corners.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Card, Characteristics, Oracle, State}

  defp perm(id), do: {:target, {:permanent, id}}
  defp targets(s), do: for({:target, t} <- options(s), do: t)
  defp tokens(s, p), do: for(o <- s.battlefield, o.token, o.controller == p, do: o)
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp the(s, p, name), do: hd(mine(s, p, name)).id
  defp set_life(s, p, n), do: State.update_player(s, p, &%{&1 | life: n})

  defp later do
    {s, a, b} = start()
    {pass_until(s, at(3, :main1)), a, b}
  end

  defp declare(s, attackers) do
    s = to_attacks(s)
    attackers |> Enum.reduce(s, &act!(&2, {:attack, &1})) |> act!(:done)
  end

  # Both pass once: the top of the stack resolves.
  defp one(s), do: s |> act!(:pass) |> act!(:pass)

  defp chapter(name, n, setup) do
    {s, a, b} = table()
    {saga, s} = put(s, a, name, counters: %{lore: n - 1})
    {ids, s} = setup.(s, a, b)
    s = pass_until(s, &(&1.turn == 3 and (&1.stack != [] or &1.pending != nil)))
    {s, a, b, Map.put(ids, :saga, saga)}
  end

  describe "Cloudsteel Kirin" do
    setup do
      {s, a, b} = table()
      {bears, s} = put(s, a, "Grizzly Bears")
      {ogre, s} = put(s, a, "Grizzly Bears")
      {kirin, s} = put(s, a, "Cloudsteel Kirin")
      s = State.set_attached(s, kirin, bears)
      {:ok, %{s: rich(s, a), a: a, b: b, bears: bears, ogre: ogre, kirin: kirin}}
    end

    test "its creature's controller can't lose, but does once it comes off", c do
      s = set_life(c.s, c.a, 0)
      assert s.result == nil
      assert has?(s, c.bears, :flying)
      # Attached to another creature: still in the game (ruling).
      s = s |> activate(c.kirin, 0, [perm(c.ogre)]) |> resolve()
      assert s.result == nil and State.permanent(s, c.kirin).attached_to == c.ogre
      s = s |> activate(c.kirin, 1) |> resolve()
      assert s.result != nil
    end

    test "unattached it does nothing", c do
      s = State.set_attached(c.s, c.kirin, nil)
      assert (s |> set_life(c.a, 0) |> one_priority()).result != nil
    end

    test "on a creature an opponent controls it's the opponent who can't lose", c do
      {theirs, s} = put(c.s, c.b, "Grizzly Bears")
      s = State.set_attached(s, c.kirin, theirs)
      assert State.player_has?(s, c.b, :cant_lose)
      refute State.player_has?(s, c.a, :cant_lose)
      assert State.cant_win?(s, c.a) and not State.cant_win?(s, c.b)
      assert (s |> set_life(c.a, 0) |> one_priority()).result != nil
    end

    test "drawing from an empty library doesn't lose the game either", c do
      s = State.update_player(c.s, c.a, &%{&1 | library: []})
      {card, s} = give(s, c.a, "Divination")
      s = s |> cast(card) |> resolve()
      assert s.result == nil
    end
  end

  # State-based actions are checked as somebody gets priority.
  defp one_priority(s), do: act!(s, :pass)

  test "a static that gives a quoted ability the engine can't give isn't read" do
    text =
      "Test {1}\nArtifact — Equipment\nEquipped creature has \"Creature spells you cast cost {1} less to cast.\"\nEquip {1}"

    assert {:error, "Test", _} = Oracle.parse(text)
  end

  describe "Born to Drive" do
    test "its label says who crews; counts the Aura's controller's creatures and Vehicles" do
      [channel] = Card.get("Born to Drive").hand_abilities
      assert channel.text =~ "\"This token crews Vehicles"
      {s, a, b} = table()
      {theirs, s} = put(s, b, "Grizzly Bears")
      {_, s} = put(s, b, "Grizzly Bears")
      {_, s} = put(s, a, "Dragonfly Suit")
      {aura, s} = give(s, a, "Born to Drive")
      s = s |> rich(a) |> cast(aura, [{:permanent, theirs}]) |> resolve()
      assert size(s, theirs) == {3, 3}
    end
  end

  describe "Brilliant Restoration" do
    test "each artifact and enchantment card, an Aura on something it can enchant" do
      {s, a, b} = table()
      {bears, s} = put(s, a, "Grizzly Bears")
      for_all = ["Mind Stone", "Armadillo Cloak", "Golden-Tail Disciple", "Grizzly Bears"]
      s = Enum.reduce(for_all, s, fn n, s -> s |> in_graveyard(a, n) |> elem(1) end)
      {_, s} = in_graveyard(s, b, "Mind Stone")
      {card, s} = give(s, a, "Brilliant Restoration")
      s = s |> rich(a) |> rich(a) |> cast(card) |> finish()
      assert graveyard(s, a) |> Enum.sort() == ["Brilliant Restoration", "Grizzly Bears"]
      assert [%{attached_to: host}] = mine(s, a, "Armadillo Cloak")
      assert host in [bears, the(s, a, "Golden-Tail Disciple")]
      assert graveyard(s, b) == ["Mind Stone"]
    end
  end

  describe "Farewell" do
    test "exiles what's indestructible, tokens, and graveyards last; not its own card" do
      {s, a, b} = table()
      {_, s} = put(s, b, "Darksteel Myr")
      {_, s} = put(s, b, "Grizzly Bears")
      {_, s} = in_graveyard(s, a, "Shock")
      {card, s} = give(s, a, "Farewell")
      s = s |> rich(a) |> act!({:cast, card})
      # One or more: not none.
      assert decision(s).kind != :pay
      s = modes(s, [1, 3]) |> pay() |> finish()
      assert Enum.sort(exiled(s, b)) == ["Darksteel Myr", "Grizzly Bears"]
      assert exiled(s, a) == ["Shock"]
      assert graveyard(s, a) == ["Farewell"]
    end
  end

  # Takes the modes of these numbers.
  defp modes(s, ns) do
    d = decision(s)

    option =
      Enum.find(d.options, fn o ->
        o in [{:modes, ns}, {:mode, ns}] or (is_tuple(o) and ns in Tuple.to_list(o))
      end)

    act!(s, option || flunk("no modes #{inspect(ns)} in #{inspect(d.options)}"))
  end

  describe "Invoke Justice" do
    test "the counters may go to an opponent's; a Vehicle card is a permanent card" do
      {s, a, b} = table()
      {theirs, s} = put(s, b, "Grizzly Bears")
      {suit, s} = in_graveyard(s, a, "Dragonfly Suit")
      {card, s} = give(s, a, "Invoke Justice")
      s = s |> rich(a) |> rich(a) |> cast(card, [{:card, suit}, {:player, b}]) |> finish()
      assert mine(s, a, "Dragonfly Suit") != []
      assert counters(s, theirs, :p1p1) == 4
      assert counters(s, the(s, a, "Dragonfly Suit"), :p1p1) == 0
    end
  end

  describe "Kyodai, Soul of Kamigawa" do
    test "gone before its ability resolves, nothing is indestructible" do
      {s, a, _} = table()
      {land, s} = put(s, a, "Island")
      {card, s} = give(s, a, "Kyodai, Soul of Kamigawa")
      {bolt, s} = give(s, a, "Lightning Bolt")
      s = s |> rich(a) |> cast(card) |> one()
      s = act!(s, perm(land))
      kyodai = the(s, a, "Kyodai, Soul of Kamigawa")
      s = s |> cast(bolt, [{:permanent, kyodai}]) |> one()
      refute on_battlefield?(s, kyodai)
      s = resolve(s)
      refute has?(s, land, :indestructible)
    end
  end

  describe "Light the Way" do
    test "a Vehicle that isn't a creature gets the counter and untaps; what you control goes to its owner" do
      {s, a, b} = table()
      {suit, s} = put(s, b, "Dragonfly Suit", tapped: true)
      {card, s} = give(s, a, "Light the Way")

      s =
        s
        |> lands(a, "Plains", 1)
        |> act!({:cast, card})
        |> modes([0])
        |> act!(perm(suit))
        |> pay()
        |> resolve()

      assert counters(s, suit, :p1p1) == 1 and not State.permanent(s, suit).tapped

      {s, a, b} = table()
      {theirs, s} = put(s, b, "Grizzly Bears")
      s = State.update_permanent(s, theirs, &%{&1 | controller: a})
      {card, s} = give(s, a, "Light the Way")

      s =
        s
        |> lands(a, "Plains", 1)
        |> act!({:cast, card})
        |> modes([1])
        |> act!(perm(theirs))
        |> pay()
        |> resolve()

      assert "Grizzly Bears" in hand(s, b)
    end
  end

  describe "Light-Paws, Emperor's Voice" do
    setup do
      {s, a, b} = table()
      {paws, s} = put(s, a, "Light-Paws, Emperor's Voice")
      {:ok, %{s: rich(s, a), a: a, b: b, paws: paws}}
    end

    test "an Aura that can't be attached to her stays in the library", c do
      {_, s} = on_top(c.s, c.a, "Wild Growth")
      {card, s} = give(s, c.a, "Armadillo Cloak")
      s = s |> cast(card, [{:permanent, c.paws}]) |> finish(&find(&1, "Wild Growth"))
      assert mine(s, c.a, "Wild Growth") == []
      assert "Wild Growth" in names(State.player(s, c.a).library)
    end

    test "not for one put onto the battlefield, nor if she's gone", c do
      {_, s} = in_graveyard(c.s, c.a, "Armadillo Cloak")
      {card, s} = give(s, c.a, "Brilliant Restoration")
      s = s |> rich(c.a) |> cast(card) |> one()
      s = finish(s)
      refute Enum.any?(s.events, &match?({:shuffle, _}, &1))
    end

    defp find(d, name) do
      cards = Map.get(d.context, :cards, [])
      card = Enum.find(cards, &(&1.card.name == name))

      Enum.find(
        d.options,
        hd(d.options),
        &(card != nil and is_tuple(&1) and card.id in Tuple.to_list(&1))
      )
    end

    defp names(cards), do: for(o <- cards, do: o.card.name)
  end

  describe "Michiko's Reign of Truth" do
    test "+1/+1 as counted when it resolves; the Portrait counts itself" do
      {s, a, _, %{bears: bears}} =
        chapter("Michiko's Reign of Truth", 2, fn s, a, _ ->
          {bears, s} = put(s, a, "Grizzly Bears")
          {_, s} = put(s, a, "Mind Stone")
          {_, s} = put(s, a, "Golden-Tail Disciple")
          {%{bears: bears}, s}
        end)

      s = s |> act!(perm(bears)) |> resolve()
      assert size(s, bears) == {5, 5}
      {_, s} = put(s, a, "Mind Stone")
      assert size(s, bears) == {5, 5}

      {s, a, _, _} = chapter("Michiko's Reign of Truth", 3, fn s, _, _ -> {%{}, s} end)
      s = finish(s)
      portrait = the(s, a, "Portrait of Michiko")
      assert size(s, portrait) == {1, 1}
    end
  end

  describe "Norika Yamazaki, the Poet" do
    test "at the usual times, for its cost, only that turn; an Aura picks its target" do
      {s, a, _} = later()
      {norika, s} = put(s, a, "Norika Yamazaki, the Poet")
      {aura, s} = in_graveyard(s, a, "Armadillo Cloak")
      s = s |> rich(a) |> declare([norika])
      assert targets(s) == [{:card, aura}]
      s = s |> act!({:target, {:card, aura}}) |> resolve()

      casts = fn s ->
        for({k, ^aura, _} = o when k in [:cast_with, :cast] <- options(s), do: o) ++
          for({:cast, ^aura} = o <- options(s), do: o)
      end

      assert casts.(s) == []
      s = pass_until(s, &(&1.step == :main2 and &1.priority == a))
      assert [cast | _] = casts.(s)
      s2 = s |> act!(cast) |> act!(perm(norika)) |> pay() |> resolve()
      assert [%{attached_to: ^norika}] = mine(s2, a, "Armadillo Cloak")
      s = pass_until(s, &(&1.turn == 5 and &1.step == :main1 and &1.priority == a))
      assert casts.(s) == []
    end
  end

  describe "The Restoration of Eiganjo" do
    test "II: the card discarded may come back, tapped, a land too" do
      {s, a, _, _} =
        chapter("The Restoration of Eiganjo", 2, fn s, a, _ ->
          {card, s} = give(State.update_player(s, a, &%{&1 | hand: []}), a, "Mind Stone")
          {%{stone: card}, s}
        end)

      s = pass_until(s, &(&1.pending != nil))
      s = act!(s, :yes)
      stone = Enum.find(State.hand(s, a), &(&1.card.name == "Mind Stone")).id
      s = act!(s, Enum.find(options(s), &(is_tuple(&1) and stone in Tuple.to_list(&1))))
      s = pass_until(s, &(&1.pending != nil))
      assert length(targets(s)) == 1
      s = s |> act!(hd(options(s))) |> resolve()
      assert [%{tapped: true}] = mine(s, a, "Mind Stone")
    end
  end

  describe "Architect of Restoration" do
    test "a Spirit as it blocks" do
      {s, a, b} = table()
      {architect, s} = put(s, a, "Architect of Restoration")
      {bears, s} = put(s, b, "Grizzly Bears")
      s = pass_until(s, &(&1.turn == 2 and &1.step == :declare_attackers and &1.pending != nil))
      s = s |> attack([bears]) |> block([{architect, bears}]) |> resolve()
      assert [%{card: %{power: 1, toughness: 1}} = spirit] = tokens(s, a)
      assert Characteristics.colours(s, spirit) == []
    end
  end

  describe "Touch the Spirit Realm" do
    test "gone before its ability resolves, nothing is exiled" do
      {s, a, b} = table()
      {bears, s} = put(s, b, "Grizzly Bears")
      {card, s} = give(s, a, "Touch the Spirit Realm")
      {_, s} = put(s, a, "Grizzly Bears")
      {away, s} = give(s, a, "Repel the Vile")
      s = s |> rich(a) |> rich(a) |> cast(card) |> one() |> act!(perm(bears))
      touch = the(s, a, "Touch the Spirit Realm")
      s = s |> act!({:cast, away}) |> modes([1]) |> act!(perm(touch)) |> pay() |> resolve()
      assert on_battlefield?(s, bears)
      assert exiled(s, b) == []
    end

    test "channelled in an end step, what it exiles is back at the next one; a token never" do
      {s, a, b} = table()
      {bears, s} = put(s, b, "Grizzly Bears", counters: %{p1p1: 1})
      {card, s} = give(s, a, "Touch the Spirit Realm")
      s = s |> lands(a, "Plains", 2) |> pass_until(&(&1.step == :end and &1.priority == a))
      s = channel(s, card, 0) |> act!(perm(bears)) |> pay() |> resolve()
      assert exiled(s, b) == ["Grizzly Bears"]
      s = pass_until(s, &(&1.turn == 2 and &1.step == :main1))
      assert mine(s, b, "Grizzly Bears") == []
      s = pass_until(s, &(&1.turn == 3 and &1.step == :upkeep))
      assert [%{counters: c}] = mine(s, b, "Grizzly Bears")
      assert Map.get(c, :p1p1, 0) == 0

      {s, a, b} = table()
      {bears, s} = put(s, b, "Grizzly Bears", token: true)
      {card, s} = give(s, a, "Touch the Spirit Realm")

      s =
        s |> lands(a, "Plains", 2) |> channel(card, 0) |> act!(perm(bears)) |> pay() |> resolve()

      s = pass_until(s, &(&1.turn == 2 and &1.step == :main1))
      assert mine(s, b, "Grizzly Bears") == [] and exiled(s, b) == []
    end
  end

  defp channel(s, card, i) do
    option =
      Enum.find(options(s), fn o ->
        is_tuple(o) and elem(o, 0) != :cast and card in Tuple.to_list(o) and i in Tuple.to_list(o)
      end)

    act!(s, option || flunk("can't channel: #{inspect(options(s))}"))
  end

  describe "When We Were Young, Banishing Slash" do
    test "one target gone, the other still gets it all" do
      {s, a, _} = table()
      {one, s} = put(s, a, "Grizzly Bears")
      {two, s} = put(s, a, "Grizzly Bears")
      {_, s} = put(s, a, "Satsuki, the Living Lore")
      {_, s} = put(s, a, "Vessel of the All-Consuming")
      {_, s} = put(s, a, "Mind Stone")
      {card, s} = give(s, a, "When We Were Young")
      {bolt, s} = give(s, a, "Lightning Bolt")
      s = s |> rich(a) |> act!({:cast, card}) |> act!(perm(one)) |> act!(perm(two)) |> pay()
      s = s |> cast(bolt, [{:permanent, one}]) |> resolve()
      assert size(s, two) == {4, 4} and has?(s, two, :lifelink)
    end

    test "Banishing Slash does nothing if its target untapped" do
      {s, a, b} = table()
      {bears, s} = put(s, b, "Grizzly Bears", tapped: true)
      {_, s} = put(s, b, "Grizzly Bears")
      {_, s} = put(s, a, "Mind Stone")
      {_, s} = put(s, a, "Golden-Tail Disciple")
      {card, s} = give(s, a, "Banishing Slash")
      {light, s} = give(s, a, "Light the Way")
      s = s |> rich(a) |> act!({:cast, card})
      assert {:permanent, bears} in targets(s) and length(targets(s)) == 3
      s = s |> act!(perm(bears)) |> pay()
      s = s |> act!({:cast, light}) |> modes([0]) |> act!(perm(bears)) |> pay() |> resolve()
      assert on_battlefield?(s, bears)
      assert tokens(s, a) == []
    end
  end

  describe "small creatures" do
    test "Selfless Samurai, Exemplar, Subduer and Mothrider with a Warrior attacking alone" do
      {s, a, b} = later()
      {fox, s} = put(s, a, "Mothrider Patrol")
      {_, s} = put(s, a, "Selfless Samurai")
      {_, s} = put(s, a, "Eiganjo Exemplar")
      {_, s} = put(s, a, "Imperial Subduer")
      {bears, s} = put(s, b, "Grizzly Bears")
      s = declare(s, [fox]) |> finish()
      assert size(s, fox) == {2, 2} and has?(s, fox, :lifelink)
      assert State.permanent(s, bears).tapped
      n = life(s, a)
      s = finish_combat(s)
      assert life(s, a) == n + 2
    end

    test "Seven-Tail Mentor as it enters and dies; Imperial Recovery Unit brings back a Vehicle" do
      {s, a, _} = later()
      {suit, s} = put(s, a, "Dragonfly Suit")
      {mentor, s} = put(s, a, "Seven-Tail Mentor")
      {bolt, s} = give(s, a, "Lightning Bolt")

      s =
        s
        |> lands(a, "Mountain", 1)
        |> cast(bolt, [{:permanent, mentor}])
        |> pass_until(&(&1.pending != nil))

      assert targets(s) == [{:permanent, suit}]
      s = s |> act!(perm(suit)) |> resolve()
      assert counters(s, suit, :p1p1) == 1

      {unit, s} = put(s, a, "Imperial Recovery Unit")
      {bears, s} = put(s, a, "Grizzly Bears", summoning_sick: true)
      {gone, s} = in_graveyard(s, a, "Dragonfly Suit")
      {elf, s} = in_graveyard(s, a, "Llanowar Elves")
      {_, s} = in_graveyard(s, a, "Mind Stone")
      s = act!(s, {:activate, unit, 0})
      s = crewed(s, bears) |> resolve() |> declare([unit])
      assert Enum.sort(targets(s)) == [{:card, elf}]
      refute {:card, gone} in targets(s)
    end
  end

  defp crewed(s, id) do
    if s.pending == nil,
      do: s,
      else:
        s
        |> act!(
          Enum.find(
            options(s),
            hd(options(s)),
            &(is_tuple(&1) and id in List.flatten(Tuple.to_list(&1)))
          )
        )
        |> crewed(id)
  end
end
