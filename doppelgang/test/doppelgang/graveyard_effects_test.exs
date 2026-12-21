defmodule Doppelgang.GraveyardEffectsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Characteristics, Object, State}

  # Seven Plains to draw, then these on top of the library.
  defp start_with(top) do
    deck = List.duplicate("Plains", 7) ++ top ++ List.duplicate("Plains", 20)
    start([deck, deck])
  end

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp ready(card, lands, top \\ []) do
    {s, first, second} = start_with(top)
    s = Enum.reduce(lands, s, fn {name, n}, s -> lands(s, first, name, n) end)
    {id, s} = give(s, first, card)
    {main(s, first), first, second, id}
  end

  # Cast, and both pass: the spell resolves (or a permanent spell's trigger goes on the stack).
  defp cast_and_resolve(s, id, targets \\ []),
    do: s |> cast(id, targets) |> act!(:pass) |> act!(:pass)

  defp bury(s, p, name) do
    object = %Object{id: s.next_id, card: Card.get(name), owner: p, controller: p}
    s = State.update_player(s, p, &%{&1 | graveyard: [object | &1.graveyard]})
    {object.id, %{s | next_id: s.next_id + 1}}
  end

  defp lands_of(s, p), do: for(o <- s.battlefield, o.controller == p, Card.land?(o.card), do: o)

  # Taps lands for mana and pays with it, while asked to.
  defp pay_by_tapping(s) do
    case options(s) do
      [_ | _] = options ->
        cond do
          option = Enum.find(options, &match?({:pay, _}, &1)) ->
            pay_by_tapping(act!(s, option))

          option = Enum.find(options, &match?({:activate, _, _}, &1)) ->
            pay_by_tapping(act!(s, option))

          true ->
            s
        end
    end
  end

  defp named(s, name), do: Enum.find(s.battlefield, &(&1.card.name == name))
  defp names(s, p, zone), do: for(o <- Map.fetch!(State.player(s, p), zone), do: o.card.name)

  defp library_id(s, p, name),
    do: Enum.find(State.player(s, p).library, &(&1.card.name == name)).id

  describe "taking cards from among those revealed or milled" do
    test "Malevolent Rumble: a permanent card into the hand, the rest into the graveyard" do
      top = ["Lightning Bolt", "Grizzly Bears", "Mind Stone", "Plains"]
      {s, first, _, rumble} = ready("Malevolent Rumble", [{"Forest", 2}], top)
      bears = library_id(s, first, "Grizzly Bears")
      s = cast_and_resolve(s, rumble)
      %{kind: :dig, options: options} = decision(s)
      # Not Lightning Bolt.
      assert length(options) == 4
      s = act!(s, {:take, [bears]})
      assert "Grizzly Bears" in names(s, first, :hand)

      assert Enum.sort(graveyard(s, first)) == [
               "Lightning Bolt",
               "Malevolent Rumble",
               "Mind Stone",
               "Plains"
             ]

      assert named(s, "Eldrazi Spawn").token
    end

    test "Something Worth Saving: mill four, may take a permanent card, gain 1 life" do
      top = ["Lightning Bolt", "Grizzly Bears", "Plains", "Plains"]
      {s, first, _, saving} = ready("Something Worth Saving", [{"Forest", 2}], top)
      s = cast_and_resolve(s, saving)
      %{kind: :may} = decision(s)
      s = act!(s, :yes)
      %{kind: :graveyard_take, options: options} = decision(s)
      # The Bears or either Plains.
      assert length(options) == 3

      [bears] =
        for o <- State.player(s, first).graveyard, o.card.name == "Grizzly Bears", do: o.id

      s = act!(s, {:take, [bears]})
      assert "Grizzly Bears" in names(s, first, :hand)
      assert life(s, first) == 21
    end

    test "Ainok Wayfarer: a land from among those milled, or else a +1/+1 counter" do
      top = ["Plains", "Lightning Bolt", "Grizzly Bears"]
      {s, _first, _, ainok} = ready("Ainok Wayfarer", [{"Forest", 2}], top)
      s = cast_and_resolve(s, ainok) |> act!(:pass) |> act!(:pass)
      %{kind: :may} = decision(s)
      s = act!(s, :no)
      assert named(s, "Ainok Wayfarer").counters == %{p1p1: 1}

      {s, first, _, ainok} = ready("Ainok Wayfarer", [{"Forest", 2}], top)
      s = cast_and_resolve(s, ainok) |> act!(:pass) |> act!(:pass) |> act!(:yes)
      %{options: [{:take, [plains]}]} = decision(s)
      s = act!(s, {:take, [plains]})
      assert named(s, "Ainok Wayfarer").counters == %{}
      assert List.first(names(s, first, :hand)) == "Plains"
    end

    test "Grapple with the Past: any creature or land card from the graveyard, after milling" do
      {s, first, _, grapple} = ready("Grapple with the Past", [{"Forest", 2}], ["Lightning Bolt"])
      {bears, s} = bury(s, first, "Grizzly Bears")
      s = cast_and_resolve(s, grapple)
      %{kind: :may} = decision(s)
      %{kind: :graveyard_take, options: options} = s |> act!(:yes) |> decision()
      # The Bears or either milled Plains, but not Lightning Bolt.
      assert length(options) == 3
      s = s |> act!(:yes) |> act!({:take, [bears]})
      assert "Grizzly Bears" in names(s, first, :hand)
    end

    test "a choice of one card from a big graveyard lists the cards, not every subset of them" do
      {s, first, _, grapple} = ready("Grapple with the Past", [{"Forest", 2}], ["Lightning Bolt"])

      {s, bears} =
        Enum.reduce(1..30, {s, []}, fn _, {s, ids} ->
          {id, s} = bury(s, first, "Grizzly Bears")
          {s, [id | ids]}
        end)

      s = cast_and_resolve(s, grapple)
      %{kind: :graveyard_take, options: options} = s |> act!(:yes) |> decision()
      # Any one of them (the two milled Plains too): never 2^32 subsets.
      assert length(options) == 30 + 2
      assert {:take, [hd(bears)]} in options
    end

    test "Grapple with the Past: may choose not to return a card" do
      {s, first, _, grapple} = ready("Grapple with the Past", [{"Forest", 2}], ["Lightning Bolt"])
      {_bears, s} = bury(s, first, "Grizzly Bears")
      s = s |> cast_and_resolve(grapple) |> act!(:no)
      assert "Grizzly Bears" in graveyard(s, first)
      assert s.pending == nil
    end

    test "Winding Way: every card of the chosen kind into the hand, the rest into the graveyard" do
      top = ["Grizzly Bears", "Plains", "Llanowar Elves", "Lightning Bolt"]
      {s, first, _, way} = ready("Winding Way", [{"Forest", 2}], top)
      s = cast_and_resolve(s, way)
      assert options(s) == [{:choose, :creature}, {:choose, :land}]
      s = act!(s, {:choose, :creature})
      hand = names(s, first, :hand)
      assert "Grizzly Bears" in hand and "Llanowar Elves" in hand
      assert Enum.sort(graveyard(s, first)) == ["Lightning Bolt", "Plains", "Winding Way"]
    end

    test "Abundant Harvest: reveals until the chosen kind; the rest go to the bottom" do
      top = ["Lightning Bolt", "Grizzly Bears", "Plains"]
      {s, first, _, harvest} = ready("Abundant Harvest", [{"Forest", 1}], top)
      size = length(State.player(s, first).library)
      s = cast_and_resolve(s, harvest) |> act!({:choose, :nonland})
      assert "Lightning Bolt" in names(s, first, :hand)
      assert length(State.player(s, first).library) == size - 1

      {s, first, _, harvest} = ready("Abundant Harvest", [{"Forest", 1}], top)
      s = cast_and_resolve(s, harvest) |> act!({:choose, :land})
      assert "Plains" == hd(names(s, first, :hand))
      library = names(s, first, :library)
      assert Enum.sort(Enum.take(library, -2)) == ["Grizzly Bears", "Lightning Bolt"]
    end

    test "Coiling Oracle: a land onto the battlefield, anything else into the hand" do
      {s, first, _, oracle} = ready("Coiling Oracle", [{"Forest", 1}, {"Island", 1}], ["Forest"])
      lands = length(lands_of(s, first))
      s = s |> cast_and_resolve(oracle) |> resolve()
      assert length(lands_of(s, first)) == lands + 1

      {s, first, _, oracle} =
        ready("Coiling Oracle", [{"Forest", 1}, {"Island", 1}], ["Lightning Bolt"])

      s = s |> cast_and_resolve(oracle) |> resolve()
      assert "Lightning Bolt" in names(s, first, :hand)
    end

    test "Heliod's Pilgrim searches for an Aura" do
      {s, first, _, pilgrim} = ready("Heliod's Pilgrim", [{"Plains", 3}], ["Faith's Fetters"])
      s = s |> cast_and_resolve(pilgrim) |> resolve()
      assert options(s) == [:yes, :no]
      s = act!(s, :yes)
      [{:search, fetters} | _] = options(s)

      assert Enum.find(State.player(s, first).library, &(&1.id == fetters)).card.name ==
               "Faith's Fetters"

      s = act!(s, {:search, fetters})
      assert "Faith's Fetters" in names(s, first, :hand)
    end

    test "Heliod's Pilgrim: not searching leaves the library unshuffled (701.19b)" do
      {s, first, _, pilgrim} = ready("Heliod's Pilgrim", [{"Plains", 3}], ["Faith's Fetters"])
      s = s |> cast_and_resolve(pilgrim) |> resolve()
      library = State.player(s, first).library
      s = act!(s, :no)
      assert State.player(s, first).library == library
      refute Enum.any?(s.events, &match?({:shuffle, _}, &1))
    end
  end

  describe "the hand and the top of the library" do
    test "Growth Spiral: draw, then may put a land from the hand onto the battlefield" do
      {s, first, _, spiral} = ready("Growth Spiral", [{"Forest", 1}, {"Island", 1}], ["Forest"])
      lands = length(lands_of(s, first))
      s = s |> cast_and_resolve(spiral) |> act!(:yes)
      %{kind: :put_from_hand, options: options} = decision(s)
      # Any land in the hand: the Plains and the drawn Forest.
      assert length(options) == 8
      forest = Enum.find(State.hand(s, first), &(&1.card.name == "Forest")).id
      s = act!(s, {:put, forest})
      assert length(lands_of(s, first)) == lands + 1
    end

    test "Endwalker: draw three, then put two back, the last chosen on top" do
      top = ["Lightning Bolt", "Grizzly Bears", "Mind Stone"]
      {s, first, _, endwalker} = ready("Endwalker", [{"Island", 1}], top)
      s = cast_and_resolve(s, endwalker)
      %{kind: :put_back} = decision(s)
      hand = State.hand(s, first)
      bolt = Enum.find(hand, &(&1.card.name == "Lightning Bolt")).id
      bears = Enum.find(hand, &(&1.card.name == "Grizzly Bears")).id
      s = s |> act!({:put_back, bolt}) |> act!({:put_back, bears})
      assert Enum.take(names(s, first, :library), 2) == ["Grizzly Bears", "Lightning Bolt"]
      assert State.player(s, first).known_top == 2
      assert "Mind Stone" in names(s, first, :hand)
    end
  end

  describe "returning cards from the graveyard" do
    test "Haunted Fengraf: a creature card at random" do
      {s, first, _, _} = ready("Plains", [{"Plains", 3}])
      {fengraf, s} = put(s, first, "Haunted Fengraf")
      {_, s} = bury(s, first, "Grizzly Bears")
      {_, s} = bury(s, first, "Lightning Bolt")
      s = s |> act!({:activate, fengraf, 1}) |> pay() |> resolve()
      assert "Grizzly Bears" in names(s, first, :hand)
      assert Enum.sort(graveyard(s, first)) == ["Haunted Fengraf", "Lightning Bolt"]
    end

    test "Retrofitted Transmogrant comes back from the graveyard tapped with two counters" do
      {s, first, _, _} = ready("Plains", [{"Swamp", 4}])
      {transmogrant, s} = bury(s, first, "Retrofitted Transmogrant")
      assert {:activate_in_graveyard, transmogrant, 0} in options(s)
      s = s |> act!({:activate_in_graveyard, transmogrant, 0}) |> pay() |> resolve()
      back = named(s, "Retrofitted Transmogrant")
      assert back.tapped and back.counters == %{p1p1: 2}
      assert Characteristics.power(s, back) == 3
    end

    test "Tortured Existence: discard a creature card to return one" do
      {s, first, _, existence} = ready("Tortured Existence", [{"Swamp", 2}])
      {elves, s} = give(s, first, "Llanowar Elves")
      {bears, s} = bury(s, first, "Grizzly Bears")
      s = cast_and_resolve(s, existence)
      existence = named(s, "Tortured Existence").id
      s = s |> act!({:activate, existence, 0}) |> act!({:target, {:card, bears}})
      # Only the creature card can be discarded.
      assert options(s) == [{:discard, elves}]
      s = s |> act!({:discard, elves}) |> pay() |> resolve()
      assert "Grizzly Bears" in names(s, first, :hand)
      assert "Llanowar Elves" in graveyard(s, first)
    end

    test "Blood Fountain: a Blood token, and up to two creature cards back" do
      {s, first, _, fountain} = ready("Blood Fountain", [{"Swamp", 5}])
      s = s |> cast_and_resolve(fountain) |> resolve()
      blood = named(s, "Blood")
      assert blood.token and :blood in blood.card.subtypes
      {bears, s} = bury(s, first, "Grizzly Bears")
      {elves, s} = bury(s, first, "Llanowar Elves")
      fountain = named(s, "Blood Fountain").id
      s = s |> act!({:activate, fountain, 0}) |> act!({:target, {:card, bears}})
      s = s |> act!({:target, {:card, elves}}) |> pay() |> resolve()
      hand = names(s, first, :hand)
      assert "Grizzly Bears" in hand and "Llanowar Elves" in hand
    end

    test "Custodi Squire: each player votes; the cards with the most votes or tied come back" do
      {s, first, second, squire} = ready("Custodi Squire", [{"Plains", 5}])
      {bears, s} = bury(s, first, "Grizzly Bears")
      {stone, s} = bury(s, first, "Mind Stone")
      {_bolt, s} = bury(s, first, "Lightning Bolt")
      s = s |> cast_and_resolve(squire) |> resolve()
      assert %{player: ^first, kind: :vote, options: options} = decision(s)
      assert Enum.sort(options) == Enum.sort([{:vote, bears}, {:vote, stone}])
      s = act!(s, {:vote, bears})
      assert decision(s).player == second
      s = act!(s, {:vote, stone})
      hand = names(s, first, :hand)
      assert "Grizzly Bears" in hand and "Mind Stone" in hand

      {s, first, _, squire} = ready("Custodi Squire", [{"Plains", 5}])
      {bears, s} = bury(s, first, "Grizzly Bears")
      {_stone, s} = bury(s, first, "Mind Stone")
      s = s |> cast_and_resolve(squire) |> resolve()
      s = s |> act!({:vote, bears}) |> act!({:vote, bears})
      assert "Grizzly Bears" in names(s, first, :hand)
      assert "Mind Stone" in graveyard(s, first)
    end
  end

  describe "permanents" do
    test "Dinrova Horror: the permanent's owner discards after it returns" do
      {s, _first, second, horror} =
        ready("Dinrova Horror", [{"Island", 3}, {"Swamp", 3}])

      {bears, s} = put(s, second, "Grizzly Bears")
      s = s |> cast_and_resolve(horror) |> act!({:target, {:permanent, bears}}) |> resolve()
      assert %{player: ^second, kind: :discard} = decision(s)
      s = act!(s, hd(options(s)))
      assert length(State.player(s, second).graveyard) == 1
    end

    test "Mirkwood Nurturer: a counter only if a permanent was returned" do
      {s, first, _, nurturer} = ready("Mirkwood Nurturer", [{"Forest", 3}])
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> cast_and_resolve(nurturer)
      # Not itself ("other").
      refute {:target, {:permanent, named(s, "Mirkwood Nurturer").id}} in options(s)
      assert :no_target in options(s)
      s = s |> act!({:target, {:permanent, bears}}) |> resolve()
      assert named(s, "Mirkwood Nurturer").counters == %{p1p1: 1}
      assert "Grizzly Bears" in names(s, first, :hand)

      {s, first, _, nurturer} = ready("Mirkwood Nurturer", [{"Forest", 3}])
      {_bears, s} = put(s, first, "Grizzly Bears")
      s = s |> cast_and_resolve(nurturer) |> act!(:no_target) |> resolve()
      assert named(s, "Mirkwood Nurturer").counters == %{}
    end

    test "Pestermite taps or untaps target permanent" do
      {s, _first, second, pestermite} = ready("Pestermite", [{"Island", 3}])
      {bears, s} = put(s, second, "Grizzly Bears")
      s = s |> cast_and_resolve(pestermite) |> act!({:target, {:permanent, bears}}) |> resolve()
      s = act!(s, :yes)
      assert %{kind: :tap_or_untap, options: [:tap, :untap]} = decision(s)
      s = act!(s, :tap)
      assert State.permanent(s, bears).tapped
    end

    test "Ghostly Flicker: two different permanents you control return" do
      {s, first, _, flicker} = ready("Ghostly Flicker", [{"Island", 3}])
      {bears, s} = put(s, first, "Grizzly Bears", tapped: true)
      {elves, s} = put(s, first, "Llanowar Elves")
      s = cast_and_resolve(s, flicker, [{:permanent, bears}, {:permanent, elves}])
      assert named(s, "Grizzly Bears").id != bears
      refute named(s, "Grizzly Bears").tapped
      assert named(s, "Llanowar Elves").id != elves
    end
  end

  describe "spells" do
    test "Chain Lightning: the damaged player may pay {R}{R} to copy it back" do
      {s, first, second, chain} = ready("Chain Lightning", [{"Mountain", 1}])
      s = lands(s, second, "Mountain", 2)
      s = s |> cast(chain, [{:player, second}]) |> act!(:pass) |> act!(:pass)
      assert life(s, second) == 17
      assert %{player: ^second, kind: :may, context: %{action: [{:pay_mana, _}]}} = decision(s)
      s = s |> act!(:yes) |> pay_by_tapping()
      # Having paid, they may copy it.
      assert %{player: ^second, kind: :may} = decision(s)
      s = s |> act!(:yes) |> act!({:target, {:player, first}})
      # The copy, controlled by the second player, on the stack.
      assert [%{copy: true, controller: ^second}] = s.stack
      s = resolve(s)
      assert life(s, first) == 17
      # The first player has no {R}{R} to send it back.
      assert s.stack == []
    end

    test "Chain Lightning: paying {R}{R} needn't be followed by copying" do
      {s, first, second, chain} = ready("Chain Lightning", [{"Mountain", 1}])
      s = lands(s, second, "Mountain", 2)
      s = s |> cast(chain, [{:player, second}]) |> act!(:pass) |> act!(:pass)
      s = s |> act!(:yes) |> pay_by_tapping() |> act!(:no)
      assert s.stack == []
      assert life(s, first) == 20
    end

    test "Chain Lightning: the creature's controller, not its owner, may copy it" do
      {s, first, second, chain} = ready("Chain Lightning", [{"Mountain", 1}])
      # The second player controls a creature the first player owns.
      {bears, s} = put(s, first, "Grizzly Bears")
      s = State.update_permanent(s, bears, &%{&1 | controller: second})
      s = lands(s, second, "Mountain", 2)
      s = s |> cast(chain, [{:permanent, bears}]) |> act!(:pass) |> act!(:pass)
      # (It dies after the spell has resolved: no state-based actions until then, 608.2.)
      assert %{player: ^second, kind: :may} = decision(s)
      s = act!(s, :no)
      refute on_battlefield?(s, bears)
    end

    test "Thraben Charm: damage equal to twice the creatures you control" do
      {s, first, second, charm} = ready("Thraben Charm", [{"Plains", 2}])
      {_, s} = put(s, first, "Grizzly Bears")
      {_, s} = put(s, first, "Llanowar Elves")
      {angel, s} = put(s, second, "Serra Angel")
      s = s |> act!({:cast, charm}) |> act!({:modes, [0]}) |> act!({:target, {:permanent, angel}})
      s = s |> pay() |> resolve()
      refute on_battlefield?(s, angel)
    end

    test "Thraben Charm: exiles any number of target players' graveyards" do
      {s, first, second, charm} = ready("Thraben Charm", [{"Plains", 2}])
      {_, s} = bury(s, first, "Grizzly Bears")
      {_, s} = bury(s, second, "Lightning Bolt")
      s = s |> act!({:cast, charm}) |> act!({:modes, [2]}) |> act!({:target, {:player, second}})
      s = s |> act!(:no_target) |> pay() |> resolve()
      assert graveyard(s, second) == []
      assert Enum.sort(graveyard(s, first)) == ["Grizzly Bears", "Thraben Charm"]
      assert "Lightning Bolt" in names(s, second, :exile)
    end
  end
end
