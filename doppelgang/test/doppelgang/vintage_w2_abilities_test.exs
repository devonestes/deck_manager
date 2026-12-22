defmodule Doppelgang.VintageW2AbilitiesTest do
  @moduledoc "Vintage Cube abilities: counted resolutions, coins, permissions, conditions on activating."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, MadeUp, State}

  setup do
    {s, p, q} = start()
    %{s: pass_until(s, at(1, :main1)), p: p, q: q}
  end

  @bear "Test Bear {1}{G}\nCreature — Bear 2/2"

  defp pool(s, p), do: State.player(s, p).mana
  defp named(s, name), do: Enum.find(s.battlefield, &(&1.card.name == name))
  defp size(s, id), do: Characteristics.power_toughness(s, State.permanent(s, id))

  defp finish(s, choose \\ &hd(&1.options)) do
    cond do
      s.pending != nil -> s |> act!(choose.(decision(s))) |> finish(choose)
      s.stack == [] -> s
      true -> s |> act!(:pass) |> finish(choose)
    end
  end

  # A land played, as often as asked for (its land plays counted back).
  defp play(s, p) do
    s = State.update_player(s, p, &%{&1 | lands_played: 0})
    act!(s, Enum.find(options(s), &match?({:play_land, _}, &1)))
  end

  test "Omnath: 4 life, then mana, then 4 damage, each turn", %{s: s, p: p, q: q} do
    {_, s} = put(s, p, "Omnath, Locus of Creation")
    {walker, s} = put(s, q, "Teferi, Time Raveler", counters: %{loyalty: 4})
    s = s |> play(p) |> resolve()
    assert {life(s, p), life(s, q), pool(s, p)} == {24, 20, %{}}
    s = s |> play(p) |> resolve()
    assert {life(s, p), life(s, q)} == {24, 20}
    assert pool(s, p) == %{R: 1, G: 1, W: 1, U: 1}
    s = s |> play(p) |> resolve()
    assert {life(s, p), life(s, q)} == {24, 16}
    refute on_battlefield?(s, walker)
    s = s |> play(p) |> resolve()
    assert {life(s, p), life(s, q)} == {24, 16}
  end

  test "Scythecat Cub doubles the counters the second time", %{s: s, p: p} do
    {cub, s} = put(s, p, "Scythecat Cub", counters: %{p1p1: 2})
    s = s |> play(p) |> finish()
    assert size(s, cub) == {5, 5}
    s = s |> play(p) |> finish()
    assert size(s, cub) == {8, 8}
    s = s |> play(p) |> finish()
    assert size(s, cub) == {9, 9}
  end

  test "Mana Crypt deals 3 damage for about half the flips", %{s: s, p: p} do
    {_, s} = put(s, p, "Mana Crypt")
    s = pass_until(s, &(&1.turn == 3 and &1.step == :upkeep and &1.stack != []))

    lives =
      for seed <- 1..40 do
        s = %{s | rng: :rand.seed_s(:exsss, {seed, seed, seed})}
        life(resolve(s), p)
      end

    assert %{20 => won, 17 => lost} = Enum.frequencies(lives)
    assert won > 8 and lost > 8 and won + lost == 40
  end

  test "Urza taps any artifact for {U} and plays the card he exiles for free", %{s: s, p: p} do
    # A card on top with a cost, the library all alike however it's shuffled.
    s =
      State.update_player(s, p, fn player ->
        bears = for o <- player.library, do: %{o | card: MadeUp.card(@bear)}
        %{player | library: bears}
      end)

    {urza, s} = give(s, p, "Urza, Lord High Artificer")
    s = s |> lands(p, "Island", 4) |> cast(urza) |> resolve()
    construct = Enum.find(s.battlefield, & &1.token)
    assert size(s, construct.id) == {1, 1}
    urza = named(s, "Urza, Lord High Artificer")
    s = act!(s, {:activate, urza.id, 0, [construct.id]})
    assert pool(s, p) == %{U: 1}
    s = lands(s, p, "Island", 4)
    s = s |> act!({:activate, urza.id, 1}) |> pay() |> resolve()
    assert [%{id: exiled}] = State.player(s, p).exile
    s = act!(s, {:cast_with, exiled, :may_play})
    s = resolve(s)
    assert named(s, "Test Bear")
  end

  test "Coalition Relic's charge counters become mana in its controller's main phase",
       %{s: s, p: p} do
    {relic, s} = put(s, p, "Coalition Relic")
    index = 5
    s = s |> act!({:activate, relic, index}) |> resolve()
    assert State.permanent(s, relic).counters == %{charge: 1}
    s = pass_until(s, &(&1.turn == 3 and &1.step == :main1 and &1.stack != []))
    s = resolve(s)
    assert State.permanent(s, relic).counters == %{}
    assert pool(s, p) == %{any: 1}
  end

  test "Library of Alexandria draws only with exactly seven cards", %{s: s, p: p} do
    {library, s} = put(s, p, "Library of Alexandria")
    assert length(State.hand(s, p)) == 7
    assert {:activate, library, 1} in options(s)
    {_, more} = give(s, p, "Forest")
    refute {:activate, library, 1} in options(more)
    s = s |> act!({:activate, library, 1}) |> resolve()
    assert length(State.hand(s, p)) == 8
  end

  test "Starting Town enters untapped in the first three turns", %{s: s, p: p} do
    for {turn, tapped?} <- [{1, false}, {5, false}, {7, true}] do
      s = pass_until(s, at(turn, :main1))
      {town, s} = give(s, p, "Starting Town")
      s = act!(s, {:play_land, town})
      assert named(s, "Starting Town").tapped == tapped?
    end
  end

  test "Snapcaster Mage gives an instant flashback for its mana cost", %{s: s, p: p, q: q} do
    s = s |> lands(p, "Volcanic Island", 3)
    {bolt, s} = MadeUp.into(s, p, :graveyard, "Lightning Bolt")
    {mage, s} = give(s, p, "Snapcaster Mage")
    refute {:flashback, bolt} in options(s)
    s = s |> cast(mage) |> finish()
    s = s |> act!({:flashback, bolt}) |> act!({:target, {:player, q}}) |> pay() |> resolve()
    assert life(s, q) == 17
    assert [%{card: %{name: "Lightning Bolt"}}] = State.player(s, p).exile
  end

  test "Vivi's power in blue and red mana, once each of its controller's turns",
       %{s: s, p: p, q: q} do
    {vivi, s} = put(s, p, "Vivi Ornitier")
    refute {:activate, vivi, 0} in options(s)
    {crypt, s} = give(s, p, "Mana Crypt")
    s = s |> cast(crypt) |> resolve()
    assert size(s, vivi) == {1, 4}
    assert life(s, q) == 19
    s = State.update_permanent(s, vivi, &%{&1 | counters: %{p1p1: 3}, summoning_sick: true})
    # Counted when paying: {R}{R}{U} with nothing else.
    {twister, s} =
      MadeUp.into(s, p, :hand, MadeUp.card("Test Twister {U}{R}{R}\nSorcery\nDraw three cards."))

    assert {:cast, twister} in options(s)
    s = act!(s, {:activate, vivi, 0})
    assert pool(s, p) == %{{:either, [:U, :R]} => 3}
    refute {:activate, vivi, 0} in options(s)
    s = cast(s, twister)
    assert pool(s, p) == %{}
    s = pass_until(s, &(&1.turn == 2 and &1.priority == p))
    refute {:activate, vivi, 0} in options(s)
  end

  test "Nissa: Forests make one more, a land becomes a 0/0 with three counters, still a Forest",
       %{s: s, p: p} do
    {nissa, s} = put(s, p, "Nissa, Who Shakes the World", counters: %{loyalty: 8})
    {forest, s} = put(s, p, "Forest", tapped: true)
    minus = s
    s = act!(s, {:activate, nissa, 0})
    s = s |> act!({:target, {:permanent, forest}}) |> resolve()
    land = State.permanent(s, forest)
    assert size(s, forest) == {3, 3}
    refute land.tapped
    assert Characteristics.has?(s, land, :haste)
    assert Enum.sort(Characteristics.types(s, land)) == [:creature, :land]
    assert :forest in Characteristics.subtypes(s, land)
    assert :elemental in Characteristics.subtypes(s, land)
    s = act!(s, {:activate, forest, 0})
    assert pool(s, p) == %{G: 2}

    # The emblem, and as many Forests as there are.
    minus =
      State.update_player(minus, p, fn player ->
        {a, rest} = Enum.split(player.library, 3)
        forest = Doppelgang.Card.get("Forest")
        %{player | library: Enum.map(a, &%{&1 | card: forest}) ++ rest}
      end)

    minus = minus |> act!({:activate, nissa, 1}) |> finish()
    forests = for o <- minus.battlefield, o.card.name == "Forest", do: o
    assert length(forests) == 4
    assert Enum.all?(forests, & &1.tapped)
    assert Enum.all?(forests, &Characteristics.has?(minus, &1, :indestructible))
  end

  test "Delayed Blast Fireball: 2, or 5 cast from exile, to the opponent's side only",
       %{s: s, p: p, q: q} do
    s = lands(s, p, "Mountain", 8)
    {mine, s} = MadeUp.into(s, p, :battlefield, MadeUp.card(@bear))
    {theirs, s} = MadeUp.into(s, q, :battlefield, MadeUp.card(@bear))
    {ball, s} = give(s, p, "Delayed Blast Fireball")
    now = s |> cast(ball) |> resolve()
    assert life(now, q) == 18
    assert on_battlefield?(now, mine)
    refute on_battlefield?(now, theirs)
    s = s |> act!({:foretell, ball}) |> pay()
    s = pass_until(s, at(3, :main1))
    [exiled] = State.player(s, p).exile
    s = s |> act!({:cast_with, exiled.id, :foretold}) |> pay() |> resolve()
    assert life(s, q) == 15
  end

  describe "Mox Diamond" do
    test "enters for a land card, or never does", %{s: s, p: p} do
      {_, s} = put(s, p, "Forensic Gadgeteer")
      {mox, s} = give(s, p, "Mox Diamond")
      s = s |> cast(mox) |> resolve()
      assert %{kind: :enters_for} = decision(s)
      hand = length(State.hand(s, p))

      kept = act!(s, hd(options(s)))
      assert named(kept, "Mox Diamond")
      assert length(State.hand(kept, p)) == hand - 1
      assert graveyard(kept, p) == ["Plains"]
      assert {:activate, named(kept, "Mox Diamond").id, 0} in options(kept)

      s = act!(s, :decline)
      refute named(s, "Mox Diamond")
      assert graveyard(s, p) == ["Mox Diamond"]
      refute Enum.any?(s.events, &match?({:enters, _, "Mox Diamond", _}, &1))
      assert length(State.hand(s, p)) == hand
    end

    test "goes to the graveyard with no land card in hand", %{s: s, p: p} do
      s = State.update_player(s, p, &%{&1 | hand: []})
      {mox, s} = give(s, p, "Mox Diamond")
      s = s |> cast(mox) |> resolve()
      assert graveyard(s, p) == ["Mox Diamond"]
      assert s.battlefield == []
      assert decision(s).kind == :priority
    end
  end

  describe "Abhorrent Oculus" do
    test "costs six cards from the graveyard", %{s: s, p: p} do
      s = lands(s, p, "Island", 3)
      {oculus, s} = give(s, p, "Abhorrent Oculus")

      s =
        Enum.reduce(1..5, s, fn _, s -> s |> MadeUp.into(p, :graveyard, "Island") |> elem(1) end)

      refute {:cast, oculus} in options(s)
      {_, s} = MadeUp.into(s, p, :graveyard, "Island")
      s = s |> act!({:cast, oculus}) |> finish()
      assert named(s, "Abhorrent Oculus")
      assert length(State.player(s, p).exile) == 6
    end

    test "manifests dread each opponent's upkeep; a creature card turns face up",
         %{s: s, p: p, q: q} do
      {_, s} = put(s, p, "Abhorrent Oculus")

      s =
        State.update_player(s, p, fn player ->
          [a | rest] = player.library
          %{player | library: [%{a | card: Doppelgang.Card.get("Vivi Ornitier")} | rest]}
        end)

      s = pass_until(s, &(&1.turn == 2 and &1.stack != []))
      s = s |> act!(:pass) |> act!(:pass)
      assert %{kind: :manifest, options: [vivi, _]} = decision(s)
      s = act!(s, vivi)
      down = named(s, "Face-down creature")
      assert size(s, down.id) == {2, 2}
      assert {down.controller, down.card.mana_cost, graveyard(s, p)} == {p, [], ["Plains"]}
      # Its opponent can't see what it is.
      seen = Enum.find(Doppelgang.View.for_player(s, q).battlefield, &(&1.id == down.id))
      assert seen.card.original == nil

      s = pass_until(s, at(3, :main1))
      refute {:turn_face_up, down.id} in options(s)
      s = lands(s, p, "Volcanic Island", 3)
      s = act!(s, {:turn_face_up, down.id})
      s = pay(s)
      vivi = State.permanent(s, down.id)
      assert vivi.card.name == "Vivi Ornitier"
      assert size(s, vivi.id) == {0, 3}
      assert s.priority == p and s.stack == []
    end

    test "a face-down card is itself again in the graveyard", %{s: s, p: p} do
      card = Doppelgang.Card.face_down(Doppelgang.Card.get("Island"))
      {id, s} = MadeUp.into(s, p, :battlefield, card)
      refute {:turn_face_up, id} in options(s)
      {_, s} = State.leave_battlefield(s, State.permanent(s, id), :graveyard)
      assert graveyard(s, p) == ["Island"]
    end
  end

  describe "Agatha's Soul Cauldron" do
    setup %{s: s, p: p, q: q} do
      {cauldron, s} = put(s, p, "Agatha's Soul Cauldron")
      {bear, s} = MadeUp.into(s, p, :battlefield, MadeUp.card(@bear))
      {elves, s} = MadeUp.into(s, q, :graveyard, "Llanowar Elves")
      {zirda, s} = MadeUp.into(s, q, :graveyard, "Zirda, the Dawnwaker")
      %{s: s, cauldron: cauldron, bear: bear, elves: elves, zirda: zirda}
    end

    test "exiling a creature card puts a counter on a creature, which has its abilities",
         %{s: s, p: p, cauldron: cauldron, bear: bear, elves: elves} do
      s = s |> act!({:activate, cauldron, 0}) |> act!({:target, {:card, elves}})
      s = s |> act!(:pass) |> act!(:pass)
      s = s |> act!({:target, {:permanent, bear}}) |> resolve()
      assert size(s, bear) == {3, 3}
      s = act!(s, {:activate, bear, 0})
      assert pool(s, p) == %{G: 1}

      # Without the counter, or the Cauldron, it has them no longer.
      bare = State.update_permanent(s, bear, &%{&1 | counters: %{}, tapped: false})
      assert Characteristics.abilities(bare, State.permanent(bare, bear)) == []
      {_, s} = State.leave_battlefield(s, State.permanent(s, cauldron), :graveyard)
      assert Characteristics.abilities(s, State.permanent(s, bear)) == []
    end

    test "a card that's no creature gives no counter", %{s: s, p: p, q: q, cauldron: cauldron} do
      {bolt, s} = MadeUp.into(s, q, :graveyard, "Lightning Bolt")
      s = s |> act!({:activate, cauldron, 0}) |> act!({:target, {:card, bolt}}) |> resolve()
      assert s.stack == [] and s.pending == nil
      assert exiled_names(s, q) == ["Lightning Bolt"]
      assert Enum.all?(s.battlefield, &(&1.counters == %{}))
      assert p == s.priority
    end

    defp exiled_names(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)

    test "any mana pays for creatures' abilities, not for others'", %{s: s, p: p} do
      ability = "{U}{U}: Draw a card."
      thinker = MadeUp.card("Test Thinker {1}\nCreature — Wizard 1/1\n" <> ability)
      stone = MadeUp.card("Test Stone {1}\nArtifact\n" <> ability)
      {thinker, s} = MadeUp.into(s, p, :battlefield, thinker)
      {stone, s} = MadeUp.into(s, p, :battlefield, stone)
      s = lands(s, p, "Forest", 2)
      assert {:activate, thinker, 0} in options(s)
      refute {:activate, stone, 0} in options(s)
      hand = length(State.hand(s, p))
      s = s |> act!({:activate, thinker, 0}) |> pay() |> resolve()
      assert length(State.hand(s, p)) == hand + 1
    end
  end

  describe "Chrome Mox" do
    test "makes the colours of the card imprinted on it", %{s: s, p: p} do
      {helix, s} =
        MadeUp.into(s, p, :hand, MadeUp.card("Test Helix {R}{W}\nInstant\nDraw a card."))

      {mox, s} = give(s, p, "Chrome Mox")
      s = s |> cast(mox) |> resolve() |> act!(:yes)
      # Not the Plains, nor an artifact.
      assert options(s) == [{:exile, helix}]
      s = act!(s, {:exile, helix})
      mox = named(s, "Chrome Mox").id
      made = for {:activate, ^mox, i} <- options(s), do: i
      assert length(made) == 2
      s = act!(s, {:activate, mox, hd(made)})
      assert pool(s, p) == %{W: 1}
    end

    test "with nothing to imprint it makes no mana", %{s: s, p: p} do
      {mox, s} = give(s, p, "Chrome Mox")
      s = s |> cast(mox) |> finish()
      refute Enum.any?(options(s), &match?({:activate, _, _}, &1))
    end
  end

  test "Fanatic of Rhonas: four mana with power 4, and back as a 4/4", %{s: s, p: p} do
    {fanatic, s} = MadeUp.into(s, p, :graveyard, "Fanatic of Rhonas")
    s = lands(s, p, "Forest", 4)
    s = s |> act!({:activate_in_graveyard, fanatic, 0}) |> pay() |> resolve()
    token = named(s, "Fanatic of Rhonas")
    assert size(s, token.id) == {4, 4}
    assert token.token and token.card.colours == [:B] and token.card.mana_cost == []
    assert Enum.sort(token.card.subtypes) == [:druid, :snake, :zombie]
    assert exiled_names(s, p) == ["Fanatic of Rhonas"]
    s = pass_until(s, at(3, :main1))
    s = act!(s, {:activate, token.id, 1})
    assert pool(s, p) == %{G: 4}
  end
end
