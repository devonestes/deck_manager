defmodule Doppelgang.MultiFaceTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Characteristics, Combat, Object, State}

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

  defp bury(s, p, name) do
    object = %Object{id: s.next_id, card: Card.get(name), owner: p, controller: p}
    s = State.update_player(s, p, &%{&1 | graveyard: [object | &1.graveyard]})
    {object.id, %{s | next_id: s.next_id + 1}}
  end

  defp named(s, name), do: Enum.find(s.battlefield, &(&1.card.name == name))
  defp names(s, p, zone), do: for(o <- Map.fetch!(State.player(s, p), zone), do: o.card.name)

  describe "faces" do
    test "a card is its first face; the other face is known by name but isn't a card" do
      assert "Rimrock Knight" in Card.known()
      refute "Boulder Rush" in Card.known()
      assert Card.get("Boulder Rush").whole == "Rimrock Knight"
      assert Card.get("Rimrock Knight").spell_face == {:adventure, "Boulder Rush"}
      assert Card.get("Ecstatic Awakener").back == "Awoken Demon"
      # 712.8d: the back face's colour is its colour indicator's (the front's, here).
      assert Card.colours(Card.get("Awoken Demon")) == [:B]
    end
  end

  describe "Adventures (715)" do
    test "Boulder Rush is cast as an instant, exiled, then Rimrock Knight is cast from exile" do
      {s, first, _, knight} = ready("Rimrock Knight", [{"Mountain", 3}])
      {bears, s} = put(s, first, "Grizzly Bears")
      assert {:cast_with, knight, :adventure} in options(s)
      s = s |> act!({:cast_with, knight, :adventure}) |> act!({:target, {:permanent, bears}})
      s = pay(s)
      # 715.3b: only the Adventure's characteristics on the stack.
      assert [%{card: %{name: "Boulder Rush", types: [:instant]}}] = s.stack
      s = resolve(s)
      assert Characteristics.power(s, named(s, "Grizzly Bears")) == 4
      assert graveyard(s, first) == []
      [exiled] = State.player(s, first).exile
      assert exiled.card.name == "Rimrock Knight"
      assert {:cast_with, exiled.id, :on_adventure} in options(s)
      s = s |> act!({:cast_with, exiled.id, :on_adventure}) |> pay() |> resolve()
      assert named(s, "Rimrock Knight")
      assert State.player(s, first).exile == []
    end

    test "a countered Adventure goes to the graveyard as the whole card" do
      {s, first, second, knight} = ready("Rimrock Knight", [{"Mountain", 1}])
      {bears, s} = put(s, first, "Grizzly Bears")
      {counterspell, s} = give(s, second, "Counterspell")
      s = lands(s, second, "Island", 2)
      s = s |> act!({:cast_with, knight, :adventure}) |> act!({:target, {:permanent, bears}})
      s = s |> pay() |> act!(:pass)
      [spell] = s.stack
      s = s |> act!({:cast, counterspell}) |> act!({:target, {:spell, spell.id}}) |> pay()
      s = resolve(s)
      assert graveyard(s, first) == ["Rimrock Knight"]
    end
  end

  describe "Omens" do
    test "Signaling Roar makes a Soldier and is shuffled into the library" do
      {s, first, _, dawnbreaker} = ready("Riling Dawnbreaker", [{"Plains", 2}])
      size = length(State.player(s, first).library)
      s = s |> act!({:cast_with, dawnbreaker, :omen}) |> pay() |> resolve()
      assert Enum.any?(s.battlefield, &(&1.token and :soldier in &1.card.subtypes))
      assert graveyard(s, first) == []
      assert length(State.player(s, first).library) == size + 1
    end

    test "Riling Dawnbreaker pumps another creature at the beginning of combat on your turn" do
      {s, first, _, _} = ready("Plains", [])
      {_dawnbreaker, s} = put(s, first, "Riling Dawnbreaker")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = pass_until(s, &(&1.step == :beginning_of_combat and &1.pending != nil))
      s = s |> act!({:target, {:permanent, bears}}) |> resolve()
      assert Characteristics.power(s, State.permanent(s, bears)) == 3
    end
  end

  describe "prepared spells" do
    test "Spellbook Seeker enters prepared; casting a copy of Careful Study unprepares it" do
      {s, first, _, seeker} = ready("Spellbook Seeker", [{"Island", 5}], ["Mind Stone", "Plains"])
      s = s |> cast(seeker) |> resolve()
      seeker = named(s, "Spellbook Seeker")
      assert seeker.prepared
      assert {:cast_with, seeker.id, :prepared} in options(s)
      hand = length(State.hand(s, first))
      s = s |> act!({:cast_with, seeker.id, :prepared}) |> pay()
      assert [%{copy: true, card: %{name: "Careful Study"}}] = s.stack
      refute named(s, "Spellbook Seeker").prepared
      s = s |> act!(:pass) |> act!(:pass)
      s = act!(s, hd(options(s)))
      s = act!(s, hd(options(s)))
      assert length(State.hand(s, first)) == hand
      # The copy isn't a card: nothing goes to the graveyard but the two discarded.
      assert length(graveyard(s, first)) == 2
      refute {:cast_with, seeker.id, :prepared} in options(s)
    end
  end

  describe "modal double-faced cards (712.2)" do
    test "a land back face is a modal face unless the front says how it transforms" do
      assert Card.get("Boggart Trawler").modal_face == "Boggart Bog"
      assert Card.get("Boggart Trawler").back == nil
      assert Card.get("Boggart Bog").whole == "Boggart Trawler"
      assert Card.colours(Card.get("Boggart Bog")) == []

      transforming = """
      Awakener {B}
      Creature — Human Wizard 1/1
      {2}{B}, Sacrifice another creature: Draw a card, then transform this creature.
      //
      Ruin
      Land
      {T}: Add {B}.
      """

      assert {:ok, %{back: "Ruin"} = card, _} = Doppelgang.Oracle.parse(transforming)
      refute Map.has_key?(card, :modal_face)
    end

    test "Boggart Trawler is played as Boggart Bog, its owner's land play" do
      {s, first, _, trawler} = ready("Boggart Trawler", [])
      s = State.update_player(s, first, &%{&1 | lands_played: 0})
      assert {:play_land_back, trawler} in options(s)
      refute {:play_land, trawler} in options(s)

      s = act!(s, {:play_land_back, trawler})
      assert %{kind: :pay_life_or_tap, options: [{:pay_life, 3}, :decline]} = decision(s)
      s = act!(s, {:pay_life, 3})
      bog = named(s, "Boggart Bog")
      assert bog && not bog.tapped
      assert life(s, first) == 17
      assert State.player(s, first).lands_played == 1
      assert Card.land?(bog.card) and not Card.creature?(bog.card)

      # 712.8a: anywhere but the battlefield it's its front face.
      {_, s} = State.leave_battlefield(s, bog, :graveyard)
      assert graveyard(s, first) == ["Boggart Trawler"]
    end

    test "Disciple of Freyalise sacrifices a creature for life and cards equal to its power" do
      {s, first, _, disciple} = ready("Disciple of Freyalise", [{"Forest", 6}])
      {_bears, s} = put(s, first, "Grizzly Bears")
      {centaur, s} = put(s, first, "Silver Drake")
      hand = length(State.player(s, first).hand)
      s = s |> act!({:cast, disciple}) |> pay() |> resolve() |> resolve()
      assert %{kind: :may, context: %{action: [{:sacrifice_one, _}]}} = decision(s)
      s = s |> act!(:yes) |> act!({:sacrifice, centaur})
      assert life(s, first) == 23
      assert length(State.player(s, first).hand) == hand - 1 + 3
      assert "Silver Drake" in graveyard(s, first)
      assert Card.get("Disciple of Freyalise").modal_face == "Garden of Freyalise"
    end

    test "Disciple of Freyalise: with nothing else to sacrifice, no choice and no \"if you do\"" do
      {s, first, _, disciple} = ready("Disciple of Freyalise", [{"Forest", 6}])
      hand = length(State.player(s, first).hand)
      s = s |> act!({:cast, disciple}) |> pay() |> resolve() |> resolve()
      refute decision(s).kind == :may
      assert life(s, first) == 20
      assert length(State.player(s, first).hand) == hand - 1
    end

    test "no land face once the land play is used" do
      {s, _first, _, trawler} = ready("Boggart Trawler", [])
      refute {:play_land_back, trawler} in options(s)
    end

    test "Boggart Trawler cast as a creature exiles target player's graveyard" do
      {s, first, second, trawler} = ready("Boggart Trawler", [{"Swamp", 3}])
      {_, s} = bury(s, second, "Grizzly Bears")
      s = s |> act!({:cast, trawler}) |> pay() |> resolve()
      assert named(s, "Boggart Trawler")
      s = s |> act!({:target, {:player, second}}) |> resolve()
      assert graveyard(s, second) == []
      assert names(s, second, :exile) == ["Grizzly Bears"]
      assert graveyard(s, first) == []
    end
  end

  describe "transforming double-faced cards (712)" do
    test "Ecstatic Awakener draws, then transforms into a 4/4, and is its front face again in the graveyard" do
      {s, first, _, _} = ready("Plains", [{"Swamp", 3}])
      {awakener, s} = put(s, first, "Ecstatic Awakener")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = s |> act!({:activate, awakener, 0}) |> act!({:sacrifice, bears}) |> pay() |> resolve()
      demon = State.permanent(s, awakener)
      assert demon.card.name == "Awoken Demon"
      assert Characteristics.power(s, demon) == 4

      s = State.update_player(s, first, &%{&1 | life: 20})
      {_, s} = State.leave_battlefield(s, demon, :graveyard)
      assert "Ecstatic Awakener" in graveyard(s, first)
    end

    test "Ecstatic Awakener can't sacrifice the creature its mana needs" do
      {s, first, _, _} = ready("Plains", [{"Swamp", 2}])
      {awakener, s} = put(s, first, "Ecstatic Awakener")
      {_elves, s} = put(s, first, "Llanowar Elves")
      refute {:activate, awakener, 0} in options(s)
      s = lands(s, first, "Swamp", 1)
      assert {:activate, awakener, 0} in options(s)
    end

    test "Okiba Reckoner Raid: a chapter each turn, then it returns as Nezumi Road Captain" do
      {s, first, second, saga} = ready("Okiba Reckoner Raid", [{"Swamp", 1}])
      s = s |> cast(saga) |> resolve() |> resolve()
      assert named(s, "Okiba Reckoner Raid").counters == %{lore: 1}
      assert life(s, first) == 21 and life(s, second) == 19

      s = pass_until(s, at(3, :main1)) |> resolve()
      assert named(s, "Okiba Reckoner Raid").counters == %{lore: 2}
      assert life(s, second) == 18

      s = pass_until(s, at(5, :main1)) |> resolve()
      captain = named(s, "Nezumi Road Captain")
      assert captain && named(s, "Okiba Reckoner Raid") == nil
      assert captain.counters == %{}
      assert Characteristics.has?(s, captain, :menace)

      # "Vehicles you control have menace."
      {freighter, s} = put(s, first, "Renegade Freighter")
      assert Characteristics.has?(s, State.permanent(s, freighter), :menace)
    end

    test "Jill transforms into Shiva, a Saga creature, which taps the opponent's lands and returns as Jill" do
      {s, first, second, _} = ready("Plains", [{"Island", 5}])
      {jill, s} = put(s, first, "Jill, Shiva's Dominant")
      s = lands(s, second, "Plains", 2)
      s = s |> act!({:activate, jill, 0}) |> pay() |> resolve()

      # 712.14a, 714.3a: it enters transformed, with a lore counter, so chapter I triggers.
      shiva = named(s, "Shiva, Warden of Ice")
      assert shiva.counters == %{lore: 1}
      assert named(s, "Jill, Shiva's Dominant") == nil
      assert %{kind: :target} = decision(s)
      s = s |> act!({:target, {:permanent, shiva.id}}) |> resolve()
      assert Characteristics.has?(s, named(s, "Shiva, Warden of Ice"), :unblockable)

      # Chapter III: the opponent's lands tapped, then Shiva leaves and returns as Jill (a new
      # object, front face up), whose enters ability triggers.
      s = State.update_permanent(s, shiva.id, &%{&1 | counters: %{lore: 2}})
      s = pass_until(s, at(3, :main1))
      s = resolve(s)

      assert Enum.all?(s.battlefield, &(&1.controller != second or &1.tapped))
      jill = named(s, "Jill, Shiva's Dominant")
      assert jill && jill.id != shiva.id
      assert named(s, "Shiva, Warden of Ice") == nil
    end

    test "714.4: a Saga with its final chapter's lore counters, and no chapter ability waiting, is sacrificed" do
      {s, first, _, _} = ready("Plains", [])
      {_saga, s} = put(s, first, "Okiba Reckoner Raid", counters: %{lore: 3})
      s = s |> act!(:pass) |> act!(:pass)
      assert named(s, "Okiba Reckoner Raid") == nil
      assert "Okiba Reckoner Raid" in graveyard(s, first)
    end

    test "Tithing Blade crafts into Consuming Sepulcher, which drains each upkeep" do
      {s, first, second, _} = ready("Plains", [{"Swamp", 5}])
      {blade, s} = put(s, first, "Tithing Blade")
      {bears, s} = bury(s, first, "Grizzly Bears")
      {elves, s} = put(s, first, "Llanowar Elves")
      s = act!(s, {:activate, blade, 0})
      assert Enum.sort(options(s)) == Enum.sort([{:exile, elves}, {:exile, bears}])
      s = s |> act!({:exile, bears}) |> pay() |> resolve()
      sepulcher = named(s, "Consuming Sepulcher")
      assert sepulcher.owner == first
      assert "Grizzly Bears" in names(s, first, :exile)

      s = pass_until(s, at(3, :upkeep)) |> resolve()
      assert life(s, second) == 19 and life(s, first) == 21
    end
  end

  describe "costs that remove a permanent" do
    test "crafting can't exile the creature whose mana it needs" do
      {s, first, _, _} = ready("Plains", [{"Swamp", 4}])
      {blade, s} = put(s, first, "Tithing Blade")
      {bears, s} = bury(s, first, "Grizzly Bears")
      {scion, s} = put(s, first, "Savannah Lions")
      scion_card = Card.token("Eldrazi Scion")
      s = State.update_permanent(s, scion, &%{&1 | token: true, card: scion_card})
      # {4}{B}: four Swamps and the Scion's {C}, so the Scion can't be the creature exiled.
      s = act!(s, {:activate, blade, 0})
      assert options(s) == [{:exile, bears}]
    end
  end

  describe "static abilities" do
    test "Sword Coast Serpent can't be blocked once you've cast a noncreature spell this turn" do
      {s, first, second, bolt} = ready("Lightning Bolt", [{"Mountain", 1}])
      {serpent, s} = put(s, first, "Sword Coast Serpent")
      {bears, s} = put(s, second, "Grizzly Bears")
      blocker = State.permanent(s, bears)
      assert Combat.can_block?(s, blocker, State.permanent(s, serpent))
      s = s |> cast(bolt, [{:player, second}]) |> resolve()
      refute Combat.can_block?(s, blocker, State.permanent(s, serpent))
    end
  end
end
