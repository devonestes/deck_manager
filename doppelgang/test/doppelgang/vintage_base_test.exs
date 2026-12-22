defmodule Doppelgang.VintageBaseTest do
  # Cards of the Vintage Cube the parser read without new rules, and the readings that were
  # wrong until they were checked by hand.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Characteristics, Object, State}

  defp main(s), do: pass_until(s, at(1, :main1))

  defp in_graveyard(s, p, name) do
    card = %Object{id: s.next_id, card: Card.get(name), owner: p, controller: p}
    s = State.update_player(s, p, &%{&1 | graveyard: [card | &1.graveyard]})
    {card.id, %{s | next_id: s.next_id + 1}}
  end

  defp size(s, id) do
    o = State.permanent(s, id)
    {Characteristics.power(s, o), Characteristics.toughness(s, o)}
  end

  defp mine(s, p, name),
    do: for(o <- s.battlefield, o.controller == p, o.card.name == name, do: o)

  defp hand(s, p), do: length(State.hand(s, p))

  defp activate(s, id, index, targets \\ []) do
    s = act!(s, {:activate, id, index})
    s = Enum.reduce(targets, s, &act!(&2, {:target, &1}))
    pay(s)
  end

  # Takes the option asked for each time something is, by `choose`, until the stack is empty.
  defp finish(s, choose) do
    cond do
      s.pending != nil -> s |> act!(choose.(decision(s))) |> finish(choose)
      s.stack == [] -> s
      true -> s |> act!(:pass) |> finish(choose)
    end
  end

  describe "for each token that entered this turn, a copy of it (Ocelot Pride)" do
    defp end_step(permanents) do
      {s, first, _} = start()
      {_, s} = put(s, first, "Ocelot Pride")
      s = lands(s, first, "Plains", permanents - 1)
      {_, s} = put(s, first, "Zuran Orb")
      s = main(s)
      orb = hd(mine(s, first, "Zuran Orb")).id
      s = s |> activate(orb, 0) |> finish(&hd(&1.options))
      s = s |> pass_until(&(&1.step == :end and &1.stack != [])) |> resolve()
      {s, first}
    end

    test "the Cat is copied, not Ocelot Pride itself" do
      {s, first} = end_step(12)
      assert length(mine(s, first, "Cat")) == 2
      assert length(mine(s, first, "Ocelot Pride")) == 1
    end

    test "without the city's blessing there is only the Cat" do
      {s, first} = end_step(5)
      assert length(mine(s, first, "Cat")) == 1
    end
  end

  test "Emry: the target artifact card in your graveyard may be cast, for its cost" do
    {s, first, _} = start()
    {emry, s} = put(s, first, "Emry, Lurker of the Loch")
    {key, s} = in_graveyard(s, first, "Manifold Key")
    {ring, s} = in_graveyard(s, first, "Sol Ring")
    s = s |> lands(first, "Island", 1) |> main() |> activate(emry, 0, [{:card, key}]) |> resolve()
    assert {:cast_with, key, :permitted} in options(s)
    refute {:cast_with, ring, :permitted} in options(s)
    s = s |> act!({:cast_with, key, :permitted}) |> pay() |> resolve()
    assert [_] = mine(s, first, "Manifold Key")
    assert Enum.all?(mine(s, first, "Island"), & &1.tapped)
  end

  test "Kappa Cannoneer, not the other artifact that entered, can't be blocked" do
    {s, first, _} = start()
    {kappa, s} = put(s, first, "Kappa Cannoneer")
    {_, s} = put(s, first, "Ornithopter")
    {mox, s} = give(s, first, "Mox Pearl")
    s = s |> main() |> cast(mox) |> resolve() |> resolve()
    assert size(s, kappa) == {5, 5}
    has? = &(:unblockable in Characteristics.keywords(s, State.permanent(s, &1)))
    assert has?.(kappa)
    refute has?.(hd(mine(s, first, "Mox Pearl")).id)
  end

  test "Sowing Mycospawn's second ability triggers only if it was kicked (603.4)" do
    for {kicked, triggers} <- [{false, 1}, {true, 2}] do
      {s, first, second} = start()
      {_, s} = put(s, second, "Island")
      s = s |> lands(first, "Forest", 4) |> lands(first, "Strip Mine", 2)
      {spawn, s} = give(s, first, "Sowing Mycospawn")
      s = s |> main() |> act!({:cast, spawn})

      s = s |> act!(if(kicked, do: :kick, else: :no_kick)) |> pay()
      s = if s.pending, do: act!(s, hd(options(s))), else: s
      assert Enum.count(s.stack, & &1.ability) == triggers
    end
  end

  describe "Umezawa's Jitte" do
    test "two charge counters for its combat damage, once however many it damages" do
      {s, first, second} = start()
      {bear, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 4})
      {jitte, s} = put(s, first, "Umezawa's Jitte", attached_to: bear)
      {a, s} = put(s, second, "Grizzly Bears")
      {b, s} = put(s, second, "Grizzly Bears")
      s = s |> to_attacks() |> attack([bear]) |> block([{a, bear}, {b, bear}])
      s = pass_until(s, &(&1.stack != [] or &1.pending != nil))
      s = finish(s, &hd(&1.options))
      assert State.permanent(s, jitte).counters == %{charge: 2}
      # +2/+2, -1/-1 and 2 life, each for a counter.
      s = s |> activate(jitte, 0) |> resolve()
      assert size(s, bear) == {8, 8}
      s = s |> activate(jitte, 2) |> resolve()
      assert life(s, first) == 22
      assert State.permanent(s, jitte).counters[:charge] in [nil, 0]
    end
  end

  test "Shifting Woodland becomes a copy of the permanent card until end of turn" do
    {s, first, _} = start()
    {wood, s} = put(s, first, "Shifting Woodland")
    s = lands(s, first, "Forest", 4)
    {bears, s} = in_graveyard(s, first, "Grizzly Bears")
    {_, s} = in_graveyard(s, first, "Island")
    {_, s} = in_graveyard(s, first, "Dark Ritual")
    before = main(s)
    refute {:activate, wood, 1} in options(before)
    {_, s} = in_graveyard(s, first, "Sol Ring")
    s = s |> main() |> activate(wood, 1, [{:card, bears}]) |> resolve()
    assert State.permanent(s, wood).card.name == "Grizzly Bears"
    s = pass_until(s, at(2, :main1))
    assert State.permanent(s, wood).card.name == "Shifting Woodland"
  end

  test "Figure of Destiny grows a step at a time, only from the step before" do
    {s, first, _} = start()
    {figure, s} = put(s, first, "Figure of Destiny")
    s = s |> lands(first, "Plains", 14) |> main()
    s = s |> activate(figure, 1) |> resolve()
    assert size(s, figure) == {1, 1}
    s = s |> activate(figure, 0) |> resolve()
    assert size(s, figure) == {2, 2}
    s = s |> activate(figure, 1) |> resolve()
    assert size(s, figure) == {4, 4}
    s = s |> activate(figure, 2) |> resolve()
    assert size(s, figure) == {8, 8}
    assert :flying in Characteristics.keywords(s, State.permanent(s, figure))
  end

  test "Green Sun's Zenith finds a creature with mana value X or less and is shuffled away" do
    deck = List.duplicate("Forest", 58) ++ ["Grizzly Bears", "Griselbrand"]
    {s, first, _} = start([deck, deck])
    {zenith, s} = give(s, first, "Green Sun's Zenith")
    s = s |> lands(first, "Forest", 3) |> main() |> act!({:cast, zenith}) |> act!({:x, 2})
    s = s |> pay() |> act!(:pass) |> act!(:pass)

    assert %{kind: :search, context: %{found: [%{card: %{name: "Grizzly Bears"}}]}} = decision(s)
    s = finish(s, &List.first(&1.options))
    assert [_] = mine(s, first, "Grizzly Bears")
    assert graveyard(s, first) == []
    assert Enum.any?(State.player(s, first).library, &(&1.card.name == "Green Sun's Zenith"))
  end

  test "Nettlecyst counts your artifacts and enchantments, itself and its own only" do
    {s, first, second} = start()
    {bear, s} = put(s, first, "Grizzly Bears")
    {_, s} = put(s, first, "Nettlecyst", attached_to: bear)
    {_, s} = put(s, first, "Sol Ring")
    {_, s} = put(s, first, "Enduring Innocence")
    {_, s} = put(s, second, "Sol Ring")
    assert size(s, bear) == {5, 5}
  end

  test "Hexdrinker at level 8 has protection from everything" do
    {s, first, second} = start()
    {snake, s} = put(s, first, "Hexdrinker", counters: %{level: 8})
    {bolt, s} = give(s, second, "Lightning Bolt")
    s = s |> lands(second, "Mountain", 1) |> main() |> act!(:pass) |> act!({:cast, bolt})
    assert size(s, snake) == {6, 6}
    refute {:target, {:permanent, snake}} in options(s)
  end

  test "Mishra's Workshop's mana pays only for artifact spells" do
    {s, first, _} = start()
    {shop, s} = put(s, first, "Mishra's Workshop")
    {_, s} = put(s, first, "Forest")
    {bears, s} = give(s, first, "Grizzly Bears")
    {vault, s} = give(s, first, "Basalt Monolith")
    s = main(s)
    refute {:cast, bears} in options(s)
    assert {:cast, vault} in options(s)
    s = s |> cast(vault) |> resolve()
    assert State.permanent(s, shop).tapped
    assert [_] = mine(s, first, "Basalt Monolith")
  end

  test "Reflection of Kiki-Jiki's copy has haste and is sacrificed at the next end step" do
    {s, first, _} = start()
    {fable, s} = put(s, first, "Fable of the Mirror-Breaker")
    back = Card.get("Reflection of Kiki-Jiki")
    s = State.update_permanent(s, fable, &%{&1 | card: back})
    {bears, s} = put(s, first, "Grizzly Bears")
    s = s |> lands(first, "Mountain", 1) |> main() |> activate(fable, 0, [{:permanent, bears}])
    s = resolve(s)
    assert [copy] = Enum.filter(mine(s, first, "Grizzly Bears"), &(&1.id != bears))
    assert :haste in Characteristics.keywords(s, copy)
    s = pass_until(s, at(2, :upkeep))
    assert [%{id: ^bears}] = mine(s, first, "Grizzly Bears")
  end

  test "Dark Confidant: the card on top into hand, its mana value in life" do
    {s, first, _} = start(List.duplicate(List.duplicate("Griselbrand", 60), 2))
    {_, s} = put(s, first, "Dark Confidant")
    n = hand(s, first)
    s = pass_until(s, &(&1.turn == 3 and &1.step == :draw))
    assert life(s, first) == 20 - 8
    assert hand(s, first) >= n
  end

  test "Reanimate: any graveyard's creature, for life equal to its mana value" do
    {s, first, second} = start()
    {wurm, s} = in_graveyard(s, second, "Griselbrand")
    {spell, s} = give(s, first, "Reanimate")
    s = s |> lands(first, "Swamp", 1) |> main() |> cast(spell, [{:card, wurm}]) |> resolve()
    assert [_] = mine(s, first, "Griselbrand")
    assert life(s, first) == 12
  end

  test "Reprieve returns a spell, even one that can't be countered, to its owner's hand" do
    {s, first, second} = start()
    s = s |> lands(first, "Forest", 2) |> lands(second, "Plains", 2)
    {bears, s} = give(s, first, "Grizzly Bears")
    {reprieve, s} = give(s, second, "Reprieve")
    n = hand(s, first)
    s = s |> main() |> cast(bears) |> act!(:pass)
    [spell] = s.stack
    s = s |> cast(reprieve, [{:spell, spell.id}]) |> act!(:pass) |> act!(:pass)
    assert s.stack == []
    assert hand(s, first) == n
    assert Enum.any?(State.hand(s, first), &(&1.card.name == "Grizzly Bears"))
    assert mine(s, first, "Grizzly Bears") == []
  end

  describe "mana sources that cost life (119.4)" do
    defp confluences(life, hand) do
      {s, first, _} = start()
      s = Enum.reduce(1..3, s, fn _, s -> s |> put(first, "Mana Confluence") |> elem(1) end)
      s = State.update_player(s, first, &%{&1 | life: life})
      {id, s} = give(s, first, hand)
      {main(s), first, id}
    end

    test "count for a cost only as far as the life pays for them all together" do
      {s, _, lutri} = confluences(3, "Lutri, the Spellchaser")
      refute {:cast, lutri} in options(s)
      {s, first, lutri} = confluences(4, "Lutri, the Spellchaser")
      s = s |> cast(lutri) |> resolve()
      assert life(s, first) == 1
      assert [_] = mine(s, first, "Lutri, the Spellchaser")
    end

    test "Phyrexian mana is offered for life only while the rest can be paid" do
      # Dismember, {1}{B/P}{B/P}, with 4 life: all three lands, or none of it.
      {s, first, dismember} = confluences(4, "Dismember")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> cast(dismember, [{:permanent, bears}]) |> resolve()
      refute on_battlefield?(s, bears)
      assert life(s, first) >= 1
    end
  end

  describe "a card that calls itself \"he\" or by its first name (201.4b)" do
    test "Ajani is exiled and returns as his planeswalker face, red and white" do
      {s, first, _} = start()
      {ajani, s} = put(s, first, "Ajani, Nacatl Pariah")
      {cat, s} = put(s, first, "Ocelot Pride")
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> lands(first, "Mountain", 1) |> main() |> cast(bolt, [{:permanent, cat}])
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :may))
      s = finish(s, fn d -> if :yes in d.options, do: :yes, else: hd(d.options) end)
      refute on_battlefield?(s, ajani)
      assert [face] = mine(s, first, "Ajani, Nacatl Avenger")
      assert Enum.sort(Characteristics.colours(s, face)) == [:R, :W]
      assert face.counters == %{loyalty: 3}

      # 603.4: without a red permanent other than him, making the Cat triggers nothing.
      s = s |> activate(face.id, 1) |> act!(:pass) |> act!(:pass)
      assert [_] = mine(s, first, "Cat Warrior")
      assert {s.stack, s.pending} == {[], nil}
    end

    test "Loran enters, and draws a card for you and an opponent" do
      {s, first, second} = start()
      {ring, s} = put(s, second, "Sol Ring")
      {loran, s} = give(s, first, "Loran of the Third Path")
      s = s |> lands(first, "Plains", 3) |> main() |> cast(loran) |> act!(:pass) |> act!(:pass)
      s = finish(s, &hd(&1.options))
      refute on_battlefield?(s, ring)
      assert "Sol Ring" in graveyard(s, second)
    end
  end
end
