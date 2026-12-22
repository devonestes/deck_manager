defmodule Doppelgang.VintageCheckTest do
  @moduledoc "What the reviews of the Vintage Cube cards left open, or fixed in different ways."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario, except: [resolve: 1]
  import Doppelgang.VintageW3Case

  alias Doppelgang.{Card, State, View}

  setup do
    {s, a, b} = start()
    {:ok, s: main(s), a: a, b: b}
  end

  defp ways(s, id), do: for({:cast_with, ^id, method} <- options(s), do: method)

  describe "how a card is cast" do
    test "for nothing from the hand: as either half, as an Adventure, but not evoked", ctx do
      %{s: s, a: a, b: b} = ctx
      {_, s} = put(s, a, "Omniscience")
      {_, s} = in_zone(s, a, :graveyard, "Grizzly Bears")
      {life, s} = give(s, a, "Life")
      {giant, s} = give(s, a, "Bonecrusher Giant")
      {solitude, s} = give(s, a, "Solitude")
      assert Enum.sort(ways(s, life)) == [:free, {:free, :split}]
      assert Enum.sort(ways(s, giant)) == [:free, {:free, :adventure}]
      assert ways(s, solitude) == [:free]

      s = s |> act!({:cast_with, giant, {:free, :adventure}}) |> act!({:target, {:player, b}})
      assert [%{card: %{name: "Stomp"}, cast_with: :adventure}] = s.stack
      s = settle(s)
      assert life(s, b) == 18
      assert [%{may_cast: {:on_adventure, _}}] = State.player(s, a).exile
    end

    test "cascade: either half of a split card whose own mana value is little enough", ctx do
      %{s: s, a: a} = ctx
      {_, s} = put(s, a, "Wildsear, Scouring Maw")
      s = lands(s, a, "Plains", 4)
      {_, s} = in_zone(s, a, :library, "Life")
      {bears, s} = in_zone(s, a, :graveyard, "Grizzly Bears")
      {enchantment, s} = give(s, a, "Parallax Wave")
      s = cast(s, enchantment)
      s = s |> act!(:pass) |> act!(:pass) |> act!(:yes)

      assert %{kind: :choose_to_cast, options: [{:choose, id}, {:cast_with, id, way}]} =
               decision(s)

      assert way == {:free, :split}
      s = s |> act!({:cast_with, id, way}) |> act!({:target, {:card, bears}}) |> settle()
      assert [_] = mine(s, a, "Grizzly Bears")
      # Its mana value, and not the card's.
      assert life(s, a) == 18
    end

    test "a permission for the card is one for any way to cast it", ctx do
      %{s: s, a: a} = ctx
      {_, s} = put(s, a, "Grizzly Bears")
      s = lands(s, a, "Swamp", 6)
      {damn, s} = in_zone(s, a, :exile, "Damn")
      s = State.may_play(s, a, damn, :this_turn, :play)
      s = lands(s, a, "Plains", 6)
      assert Enum.sort(ways(s, damn)) == [:may_play, {:may_play, :overload}]
    end
  end

  test "Walking Ballista: {4}, a counter, at any time, for as long as it's there", ctx do
    %{s: s, a: a} = ctx
    {ballista, s} = put(s, a, "Walking Ballista", counters: %{p1p1: 1})
    s = s |> lands(a, "Plains", 8) |> activate(ballista, 0)
    s = s |> activate(ballista, 0) |> settle()
    assert size(s, ballista) == {3, 3}
    refute {:activate, ballista, 0} in options(s)
  end

  test "waterbend: an artifact whose mana is needed isn't tapped for {1} instead", ctx do
    %{s: s, a: a} = ctx
    {iceberg, s} = put(s, a, "Aang's Iceberg")
    {crypt, s} = put(s, a, "Mana Crypt")
    {bears, s} = put(s, a, "Grizzly Bears")
    s = act!(s, {:activate, iceberg, 0})
    assert Enum.sort(options(s)) == [{:convoke, bears}, {:activate, crypt, 0}]
    s = act!(s, {:convoke, bears})
    assert options(s) == [{:activate, crypt, 0}]
    s = s |> pay() |> settle()
    refute on_battlefield?(s, iceberg)
  end

  test "what a permission has a spell gain is the spell's, though abilities trigger on it at once",
       ctx do
    %{s: s, a: a} = ctx
    {_, s} = put(s, a, "Serra Paragon")
    {_, s} = put(s, a, "Third Path Iconoclast")
    {petal, s} = in_zone(s, a, :graveyard, "Lotus Petal")
    s = act!(s, {:cast_with, petal, :permitted})
    assert [%{ability: %{}}, %{ability: nil}] = s.stack
    s = settle(s)
    [petal] = mine(s, a, "Lotus Petal")
    s = s |> act!({:activate, petal.id, 0}) |> settle()
    assert life(s, a) == 22
    assert names(s, a, :exile) == ["Lotus Petal"]
  end

  describe "406.3: a card exiled face down" do
    # Whether a player could find out anywhere in what they're shown that it's that card.
    defp knows?(s, p, name),
      do: inspect(View.for_player(s, p), limit: :infinity, printable_limit: :infinity) =~ name

    test "Memory Jar: each knows their own", %{s: s, a: a, b: b} do
      {_, s} = give(s, a, "Black Lotus")
      {_, s} = give(s, b, "Mana Drain")
      {jar, s} = put(s, a, "Memory Jar")
      s = s |> activate(jar, 0) |> settle()
      assert knows?(s, a, "Black Lotus") and knows?(s, b, "Mana Drain")
      refute knows?(s, a, "Mana Drain") or knows?(s, b, "Black Lotus")
    end

    test "Shelldock Isle: who looked knows which, and nobody the rest on the bottom", ctx do
      %{s: s, a: a, b: b} = ctx
      {_, s} = in_zone(s, a, :library, "Time Walk")
      {lotus, s} = in_zone(s, a, :library, "Black Lotus")
      {isle, s} = give(s, a, "Shelldock Isle")
      s = s |> act!({:play_land, isle}) |> act!(:pass) |> act!(:pass)
      refute knows?(s, b, "Black Lotus") or knows?(s, b, "Time Walk")
      s = s |> act!({:take, [lotus]}) |> settle()
      assert knows?(s, a, "Black Lotus")
      refute knows?(s, b, "Black Lotus") or knows?(s, b, "Time Walk")
    end

    test "Gandalf, Goblins' Bane: who cast Flameshape knows both", %{s: s, a: a, b: b} do
      {_, s} = in_zone(s, a, :library, "Time Walk")
      {_, s} = in_zone(s, a, :library, "Black Lotus")
      s = lands(s, a, "Mountain", 2)
      {gandalf, s} = give(s, a, "Gandalf, Goblins' Bane")
      s = s |> act!({:cast_with, gandalf, :adventure}) |> pay() |> settle()
      assert length(State.player(s, a).exile) == 3
      assert knows?(s, a, "Black Lotus") and knows?(s, a, "Time Walk")
      refute knows?(s, b, "Black Lotus") or knows?(s, b, "Time Walk")
    end

    test "Headliner Scarlett: only its player looks", %{s: s, a: a, b: b} do
      {_, s} = put(s, a, "Headliner Scarlett")
      s = pass_until(s, at(2, :main1))
      {_, s} = in_zone(s, a, :library, "Island")
      {_, s} = in_zone(s, a, :library, "Black Lotus")
      s = s |> pass_until(at(3, :upkeep)) |> settle()
      assert [_] = State.player(s, a).exile
      assert knows?(s, a, "Black Lotus")
      refute knows?(s, b, "Black Lotus")
    end

    test "it's a card put into exile for what counts them, whatever it is", %{s: s, a: a} do
      {laelia, s} = put(s, a, "Laelia, the Blade Reforged")
      {lotus, s} = in_zone(s, a, :library, "Black Lotus")
      {isle, s} = give(s, a, "Shelldock Isle")
      s = s |> act!({:play_land, isle}) |> act!(:pass) |> act!(:pass)
      s = s |> act!({:take, [lotus]}) |> settle()
      assert State.permanent(s, laelia).counters == %{p1p1: 1}
    end

    test "foretold: only its owner knows", %{s: s, a: a, b: b} do
      {id, s} = give(s, a, "Delayed Blast Fireball")
      s = s |> lands(a, "Mountain", 2) |> act!({:foretell, id}) |> pay()
      assert knows?(s, a, "Delayed Blast Fireball")
      refute knows?(s, b, "Delayed Blast Fireball")
    end
  end

  test "708.5: an ability of a face-down permanent on the stack doesn't show what it is", ctx do
    %{s: s, a: a, b: b} = ctx
    {id, s} = put(s, a, "Grizzly Bears")
    down = Card.face_down(Card.get("Black Lotus"))
    s = State.update_permanent(s, id, &%{&1 | card: down})
    ability = %{kind: :activated, cost: [:tap], targets: [], effects: [{:draw, 1}]}
    s = State.add_effect(s, id, %{abilities: [ability]})
    s = act!(s, {:activate, id, 0})
    assert [%{ability: %{}}] = s.stack
    assert knows?(s, a, "Black Lotus")
    refute knows?(s, b, "Black Lotus")
  end

  test "a card manifested that's exiled instead (Containment Priest) is exiled face up", ctx do
    %{s: s, a: a, b: b} = ctx
    {_, s} = put(s, b, "Containment Priest")
    s = pass_until(s, at(2, :main1))
    {_, s} = put(s, a, "Abhorrent Oculus")
    {_, s} = put(s, b, "Mountain")
    s = pass_until(s, at(3, :main1))
    s = pass_until(s, &(&1.turn == 4 and &1.stack != []))
    {_, s} = in_zone(s, a, :library, "Island")
    {bolt, s} = in_zone(s, a, :library, "Lightning Bolt")
    s = settle(s, fn d -> Enum.find(d.options, hd(d.options), &(&1 == {:manifest, bolt})) end)
    assert [%{card: %{name: "Lightning Bolt", face_down: false}}] = State.player(s, a).exile
    assert knows?(s, b, "Lightning Bolt")
    refute Enum.any?(s.battlefield, & &1.card.face_down)
  end

  describe "508.1d: a creature that attacks each combat if able" do
    setup %{s: s, a: a, b: b} do
      s = pass_until(s, at(2, :main1))
      {juggernaut, s} = put(s, a, "Juggernaut")
      {jace, s} = put(s, b, "Jace, the Mind Sculptor", counters: %{loyalty: 3})
      s = pass_until(s, &(&1.turn == 3 and &1.pending != nil and decision(&1).kind == :attack))
      {:ok, s: s, juggernaut: juggernaut, jace: jace}
    end

    test "may attack a planeswalker", %{s: s, b: b, juggernaut: juggernaut, jace: jace} do
      assert Enum.sort(options(s)) == [:done, {:attack, juggernaut, jace}]
      s = act!(s, {:attack, juggernaut, jace})
      assert options(s) == [:done]
      s = s |> act!(:done) |> pass_until(&(&1.step == :main2))
      assert life(s, b) == 20
      refute on_battlefield?(s, jace)
    end

    test "attacks the player if nothing else is chosen", ctx do
      s = ctx.s |> act!(:done) |> pass_until(&(&1.step == :main2))
      assert life(s, ctx.b) == 15
      assert on_battlefield?(s, ctx.jace)
    end
  end

  describe "613.7e: attached anew, an Equipment has a new timestamp" do
    test "what it gives comes after an Aura that took the abilities before", %{s: s, a: a} do
      {bears, s} = put(s, a, "Grizzly Bears")
      {other, s} = put(s, a, "Grizzly Bears")
      {greaves, s} = put(s, a, "Lightning Greaves")
      s = s |> activate(greaves, 0, [{:permanent, bears}]) |> settle()
      assert has?(s, bears, :haste)
      {_, s} = put(s, a, "Unable to Scream", attached_to: bears)
      refute has?(s, bears, :haste)
      s = s |> activate(greaves, 0, [{:permanent, other}]) |> settle()
      s = s |> activate(greaves, 0, [{:permanent, bears}]) |> settle()
      assert has?(s, bears, :haste)
      assert size(s, bears) == {0, 2}
    end

    test "back on the battlefield it's attached to nothing", %{s: s, a: a} do
      {bears, s} = put(s, a, "Grizzly Bears")
      {greaves, s} = put(s, a, "Lightning Greaves")
      s = s |> activate(greaves, 0, [{:permanent, bears}]) |> settle()
      {card, s} = State.leave_battlefield(s, State.permanent(s, greaves), :hand)
      assert %{attached_to: nil, attached_at: nil} = card
      s = s |> lands(a, "Plains", 2) |> cast(card.id) |> settle()
      assert [%{attached_to: nil}] = mine(s, a, "Lightning Greaves")
      refute has?(s, bears, :haste)
    end
  end
end
