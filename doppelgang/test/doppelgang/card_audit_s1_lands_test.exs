defmodule Doppelgang.CardAuditS1LandsTest do
  # On a Stick's lands and colourless creatures, against their official text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{CardAudit, Scenario, Table}

  alias Doppelgang.{Card, CardsInZones, Characteristics, State}

  test "the cycling lands: tapped, two land types, both colours, cycled for {2}, not basic" do
    for {name, types} <- [
          {"Coastal Peak", [:island, :mountain]},
          {"Glittering Massif", [:mountain, :plains]},
          {"Irrigated Farmland", [:plains, :island]},
          {"Rain-Slicked Copse", [:forest, :island]},
          {"Sheltered Thicket", [:mountain, :forest]},
          {"Umbral Expanse", [:plains, :swamp]}
        ] do
      {s, first, _} = table()
      {land, s} = give(s, first, name)
      refute Enum.any?(options(s), &match?({:activate_in_hand, ^land, _}, &1))
      played = act!(s, {:play_land, land})
      assert [%{tapped: true, card: card}] = mine(played, first, name)
      assert Enum.sort(card.subtypes) == Enum.sort(types)
      assert card.supertypes == []
      assert Enum.sort(Card.land_colours(card)) == Enum.sort(Enum.map(types, &colour/1))

      s = lands(s, first, "Swamp", 2)
      hand = length(hand(s, first))
      s = s |> act!({:activate_in_hand, land, 0}) |> pay()
      assert name in graveyard(s, first)
      s = resolve(s)
      assert length(hand(s, first)) == hand
    end
  end

  defp colour(type), do: Card.land_type_colour(type)

  test "Deathcap Glade is untapped only with two other lands of yours" do
    for {yours, theirs, tapped?} <- [{0, 3, true}, {1, 3, true}, {2, 0, false}, {3, 0, false}] do
      {s, first, second} = table()
      s = s |> lands(first, "Forest", yours) |> lands(second, "Forest", theirs)
      {land, s} = give(s, first, "Deathcap Glade")
      s = act!(s, {:play_land, land})
      assert [%{tapped: ^tapped?}] = mine(s, first, "Deathcap Glade")
    end
  end

  test "Sunbillow Verge makes {R} only with a Mountain or a Plains of its controller" do
    for {mine, theirs, red?} <- [{"Forest", "Mountain", false}, {"Plains", "Forest", true}] do
      {s, first, second} = table()
      s = s |> lands(first, mine, 1) |> lands(second, theirs, 1)
      {_, s} = put(s, first, "Sunbillow Verge")
      {bolt, s} = give(s, first, "Lightning Bolt")
      assert {:cast, bolt} in options(s) == red?
    end
  end

  describe "Dryad Arbor" do
    test "is a green land and creature, in every zone, played as a land" do
      {s, first, _} = table()
      {arbor, s} = give(s, first, "Dryad Arbor")
      [in_hand] = Enum.filter(State.hand(s, first), &(&1.id == arbor))
      assert Card.colours(in_hand.card) == [:G]
      s = act!(s, {:play_land, arbor})
      assert s.stack == []
      [%{id: id}] = mine(s, first, "Dryad Arbor")
      assert Characteristics.colours(s, State.permanent(s, id)) == [:G]
      assert size(s, id) == {1, 1}
      # Summoning sick: no {G} from it yet.
      {elves, s} = give(s, first, "Llanowar Elves")
      refute {:cast, elves} in options(s)
      # A second land may not be played.
      {forest, s} = give(s, first, "Forest")
      refute {:play_land, forest} in options(s)
      s = pass_until(s, at(3, :main1))
      {elves, s} = give(s, first, "Llanowar Elves")
      assert {:cast, elves} in options(s)
    end
  end

  describe "Millikin" do
    test "its ability uses the stack, the card milled as a cost; not while a spell is paid" do
      {s, first, second} = table()
      {millikin, s} = put(s, first, "Millikin")
      {_, s} = CardsInZones.library(s, first, ["Grizzly Bears", "Forest"])
      {ring, s} = give(s, first, "Sol Ring")
      # {1} isn't there: its mana isn't made while paying for a spell.
      refute {:cast, ring} in options(s)
      s = act!(s, {:activate, millikin, 0})
      assert graveyard(s, first) == ["Grizzly Bears"]
      assert length(s.stack) == 1
      s = act!(s, :pass)
      assert decision(s).player == second
      s = act!(s, :pass)
      assert State.player(s, first).mana == %{C: 1}
      s = s |> cast(ring) |> resolve()
      assert [_] = mine(s, first, "Sol Ring")
    end

    test "not with an empty library, nor while summoning sick" do
      {s, first, _} = table()
      {millikin, s} = put(s, first, "Millikin")
      {_, s} = CardsInZones.library(s, first, [])
      refute {:activate, millikin, 0} in options(s)
      {_, s} = CardsInZones.library(s, first, ["Forest"])
      assert {:activate, millikin, 0} in options(s)
      {sick, s} = put(s, first, "Millikin", summoning_sick: true)
      refute {:activate, sick, 0} in options(s)
    end
  end

  describe "Scrapwork Mutt" do
    test "may discard, and draws only if it did" do
      {s, first, _} = table()
      s = lands(s, first, "Swamp", 2)
      {_, s} = CardsInZones.hand(s, first, ["Forest"])
      {mutt, s} = give(s, first, "Scrapwork Mutt")
      s = s |> cast(mutt) |> both_pass() |> pass_until(&(&1.pending != nil))
      yes = finish(s, &yes/1)
      assert graveyard(yes, first) == ["Forest"] and hand(yes, first) == ["Plains"]
      no = finish(s, &no/1)
      assert graveyard(no, first) == [] and hand(no, first) == ["Forest"]
    end

    test "with no cards there's nothing to discard, so no draw" do
      {s, first, _} = table()
      s = lands(s, first, "Swamp", 2)
      {_, s} = CardsInZones.hand(s, first, [])
      {mutt, s} = give(s, first, "Scrapwork Mutt")
      s = s |> cast(mutt) |> both_pass() |> finish(&yes/1)
      assert hand(s, first) == [] and graveyard(s, first) == []
    end

    test "unearth: haste, the enter trigger again, exiled at the end step or if it leaves" do
      {s, first, second} = table()
      s = lands(s, first, "Mountain", 2)
      {mutt, s} = in_graveyard(s, first, "Scrapwork Mutt")
      # Only as a sorcery.
      upkeep = %{s | step: :upkeep}
      refute Enum.any?(options(upkeep), &match?({:activate_in_graveyard, ^mutt, _}, &1))
      s = s |> act!({:activate_in_graveyard, mutt, 0}) |> pay() |> both_pass()
      s = finish(s, &no/1)
      [%{id: id}] = mine(s, first, "Scrapwork Mutt")
      assert has?(s, id, :haste)
      dead = buried(s, id)
      assert graveyard(dead, first) == []
      assert [%{card: %{name: "Scrapwork Mutt"}}] = State.player(dead, first).exile
      s = pass_until(s, &(&1.turn == 2))
      assert mine(s, first, "Scrapwork Mutt") == []
      assert [%{card: %{name: "Scrapwork Mutt"}}] = State.player(s, first).exile
      assert life(s, second) == 20
    end
  end

  describe "Solemn Simulacrum" do
    test "may fetch a basic land tapped (not a cycling land), and may draw as it dies" do
      {s, first, _} = table()
      s = lands(s, first, "Swamp", 4)

      {_, s} =
        CardsInZones.library(s, first, ["Coastal Peak", "Island", "Dryad Arbor", "Sol Ring"])

      {solemn, s} = give(s, first, "Solemn Simulacrum")
      s = s |> cast(solemn) |> both_pass() |> resolve()
      declined = finish(s, &no/1)
      assert mine(declined, first, "Island") == []

      s = finish(s, &yes/1)

      assert [%{tapped: true}] = mine(s, first, "Island")
      assert length(State.player(s, first).library) == 3
      [%{id: id}] = mine(s, first, "Solemn Simulacrum")
      hand = length(hand(s, first))
      s = s |> buried(id) |> act!(:pass)
      s = if s.stack == [], do: s, else: resolve(s)
      assert length(hand(finish(s, &yes/1), first)) == hand + 1
      assert length(hand(finish(s, &no/1), first)) == hand
    end
  end

  describe "Anticausal Vestige" do
    defp vestige_dies(hand, lands) do
      {s, first, _} = table()
      s = lands(s, first, "Swamp", lands)
      {id, s} = put(s, first, "Anticausal Vestige")
      {_, s} = CardsInZones.hand(s, first, hand)

      {first,
       s |> buried(id) |> act!(:pass) |> pass_until(&(&1.pending != nil or &1.stack == []))}
    end

    test "leaving: a card, then a permanent card up to its lands' number, tapped" do
      {p, s} = vestige_dies(["Solemn Simulacrum", "Serra Angel", "Lightning Bolt"], 4)
      assert length(hand(s, p)) == 4
      s = act!(s, :yes)
      # Plains, the card drawn, is a permanent card too; Serra Angel costs 5.
      assert offered(s) == ["Plains", "Solemn Simulacrum"]
      s = pick(s, "Solemn Simulacrum")
      assert [%{tapped: true}] = mine(s, p, "Solemn Simulacrum")
    end

    test "it may be declined; bounced or exiled it triggers too" do
      {p, s} = vestige_dies(["Solemn Simulacrum"], 4)
      s = act!(s, :no)
      assert mine(s, p, "Solemn Simulacrum") == [] and length(hand(s, p)) == 2

      {s, first, _} = table()
      {id, s} = put(s, first, "Anticausal Vestige")
      hand = length(hand(s, first))
      {_, s} = State.leave_battlefield(s, State.permanent(s, id), :exile)
      s = s |> act!(:pass) |> pass_until(&(&1.pending != nil or &1.stack == []))
      assert length(hand(finish(s, &no/1), first)) == hand + 1
    end

    test "warp {4}: exiled at the end step (triggering), cast from exile for {6} later only" do
      {s, first, _} = table()
      s = lands(s, first, "Swamp", 5)
      {id, s} = give(s, first, "Anticausal Vestige")
      s = s |> cast_with(id, :warp) |> both_pass()
      assert [_] = mine(s, first, "Anticausal Vestige")
      hand = length(hand(s, first))
      s = pass_until(s, &(&1.step == :end and &1.pending != nil))
      assert length(hand(s, first)) == hand + 1
      s = finish(s, &no/1)
      [%{id: exiled}] = State.player(s, first).exile
      s = pass_until(s, at(3, :main1))
      refute Enum.any?(options(s), &(is_tuple(&1) and elem(&1, 1) == exiled))
      s = lands(s, first, "Swamp", 1)
      s = s |> cast_with(exiled, :from_exile) |> both_pass()
      [%{id: back}] = mine(s, first, "Anticausal Vestige")
      s = pass_until(s, at(4, :main1))
      assert on_battlefield?(s, back)
    end
  end
end
