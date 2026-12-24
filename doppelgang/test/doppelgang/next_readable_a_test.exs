defmodule Doppelgang.NextReadableATest do
  # The cards of `priv/cards/next_readable.txt` (first batches) held against their oracle text.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Card, Oracle}

  test "an ability that returns its card from the graveyard to the hand works only from there" do
    {s, a, _} = table()
    s = lands(s, a, "Plains", 3)
    {ghoul, s} = in_graveyard(s, a, "Blessed Ghoul")
    assert {:activate_in_graveyard, ghoul, 0} in options(s)
    s = s |> act!({:activate_in_graveyard, ghoul, 0}) |> pay() |> resolve()
    assert "Blessed Ghoul" in hand(s, a)

    {_, s} = put(s, a, "Blessed Ghoul")
    {on_field, _} = {mine(s, a, "Blessed Ghoul") |> hd() |> Map.fetch!(:id), nil}
    refute Enum.any?(options(s), &match?({:activate, ^on_field, _}, &1))
  end

  test "a token's name keeps a legendary card's first word" do
    assert %{"Ajani's Pridemate" => token} = tokens("Ajani Resolute")
    assert token.power == 2
  end

  test "Aerith Gainsborough's counters are counted as she died" do
    {s, a, _} = table()
    {aerith, s} = put(s, a, "Aerith Gainsborough")
    {other, s} = put(s, a, "Adanto Vanguard")
    {_, s} = put(s, a, "Adelbert Steiner")
    s = %{s | battlefield: Enum.map(s.battlefield, &add_counters(&1, aerith, 3))}

    s = %{
      s
      | battlefield:
          Enum.map(s.battlefield, &if(&1.id == aerith, do: %{&1 | damage: 9}, else: &1))
    }

    s = s |> act!(:pass) |> finish()
    # Adanto Vanguard isn't legendary; Adelbert Steiner is.
    assert counters(s, other, :p1p1) == 0
    [steiner] = mine(s, a, "Adelbert Steiner")
    assert counters(s, steiner.id, :p1p1) == 3
  end

  test "Barrow-Blade takes all abilities from a creature that blocks its creature" do
    {s, a, b} = start()
    {rex, s} = put(s, a, "Balamb T-Rexaur")
    {_, s} = put(s, a, "Barrow-Blade", attached_to: rex)
    {ahriman, s} = put(s, b, "Ahriman")
    s = s |> to_attacks() |> attack([rex]) |> block([{ahriman, rex}]) |> finish_combat()
    assert on_battlefield?(s, rex)
    refute on_battlefield?(s, ahriman)
  end

  test "Beast Within gives its target's controller the Beast" do
    {s, a, b} = table()
    {ring, s} = put(s, b, "Mind Stone")
    {beast, s} = give(s, a, "Beast Within")
    s = s |> lands(a, "Forest", 3) |> cast(beast, [{:permanent, ring}]) |> resolve()
    assert length(mine(s, b, "Beast 3/3")) == 1
    assert mine(s, a, "Beast 3/3") == []
  end

  test "Clive's Hideaway lets its exiled card be played free with four legendary creatures" do
    {s, a, _} = table()

    legends = [
      "Aerith Gainsborough",
      "Adelbert Steiner",
      "Bartolomé del Presidio",
      "Ambrosia Whiteheart"
    ]

    {_, s} = put_all(s, a, legends)
    {_, s} = on_top(s, a, "Archive Dragon")
    {hideaway, s} = give(s, a, "Clive's Hideaway")
    s = act!(s, {:play_land, hideaway})
    s = finish(s)
    s = lands(s, a, "Plains", 2)
    [%{id: land}] = mine(s, a, "Clive's Hideaway")

    s =
      s
      |> act!({:activate, land, 1})
      |> pay()
      |> finish(&(Enum.find(&1.options, fn o -> o == :yes end) || hd(&1.options)))

    assert length(mine(s, a, "Archive Dragon")) == 1
  end

  test "Excalibur II grows its equipped creature by its own charge counters" do
    {s, a, _} = table()
    {vanguard, s} = put(s, a, "Adanto Vanguard")
    {sword, s} = put(s, a, "Excalibur II", attached_to: vanguard, counters: %{charge: 2})
    assert size(s, vanguard) == {3, 3}
    {inn, s} = give(s, a, "Adventurer's Inn")
    s = s |> act!({:play_land, inn}) |> resolve()
    assert counters(s, sword, :charge) == 3
    assert size(s, vanguard) == {4, 4}
  end

  test "Dance of the Tumbleweeds makes an Elemental as big as the lands there are" do
    {s, a, _} = table()
    s = lands(s, a, "Forest", 5)
    {dance, s} = give(s, a, "Dance of the Tumbleweeds")
    s = act!(s, {:cast, dance})
    s = s |> act!({:modes, [1]}) |> pay() |> resolve()
    [elemental] = for o <- s.battlefield, o.controller == a, o.card.name =~ "Elemental", do: o
    assert size(s, elemental.id) == {5, 5}
  end

  test "Cult Conscript comes back only after a non-Skeleton creature of yours died this turn" do
    {s, a, _} = table()
    s = lands(s, a, "Swamp", 2)
    {conscript, s} = in_graveyard(s, a, "Cult Conscript")
    refute {:activate_in_graveyard, conscript, 0} in options(s)
    {skeleton, s} = put(s, a, "Cult Conscript")
    s = Doppelgang.CardAudit.buried(s, skeleton)
    refute {:activate_in_graveyard, conscript, 0} in options(s)
    {bear, s} = put(s, a, "Abbot of Keral Keep")
    s = Doppelgang.CardAudit.buried(s, bear)
    assert {:activate_in_graveyard, conscript, 0} in options(s)
  end

  test "Ghalta costs as much less as the greatest power among the creatures you control" do
    {s, a, _} = table()
    {_, s} = put(s, a, "Balamb T-Rexaur")
    {ghalta, s} = give(s, a, "Ghalta the Unstoppable")
    # {8}{G} less 6.
    refute {:cast, ghalta} in options(lands(s, a, "Forest", 2))
    s = lands(s, a, "Forest", 3)
    assert {:cast, ghalta} in options(s)
    s = s |> cast(ghalta) |> resolve()
    assert length(mine(s, a, "Ghalta the Unstoppable")) == 1
  end

  test "the same token made by two cards is one token, even when a third card's differs by name only" do
    dragon = fn who, size, text ->
      "#{who} {1}\nSorcery\nCreate a #{size} red Dragon creature token#{text}.\n"
    end

    path = Path.join(System.tmp_dir!(), "dragons_#{System.unique_integer([:positive])}.txt")

    File.write!(
      path,
      Enum.join(
        [dragon.("Alpha", "4/4", ""), dragon.("Bravo", "5/5", ""), dragon.("Cobra", "5/5", "")],
        "\n"
      )
    )

    %{cards: cards, tokens: tokens} = Oracle.read!(path)
    File.rm!(path)
    assert Map.keys(tokens) |> Enum.sort() == ["Dragon", "Dragon 5/5"]
    assert hd(cards["Bravo"].spell.effects) == hd(cards["Cobra"].spell.effects)
  end

  test "Railway Brawler puts counters on the creature that entered by that creature's power" do
    {s, a, _} = table()
    {brawler, s} = put(s, a, "Railway Brawler")
    {rat, s} = give(s, a, "Cult Conscript")
    s = s |> lands(a, "Swamp", 2) |> cast(rat) |> finish()
    [%{id: rat}] = mine(s, a, "Cult Conscript")
    power = Doppelgang.Characteristics.power(s, Doppelgang.State.permanent(s, rat))
    assert counters(s, rat, :p1p1) * 2 == power and power > 0
    assert counters(s, brawler, :p1p1) == 0
  end

  test "Retrieve the Esper's token gets the counters when it was cast from the graveyard" do
    {s, a, _} = table()
    {esper, s} = in_graveyard(s, a, "Retrieve the Esper")
    s = lands(s, a, "Island", 6)
    s = s |> act!({:flashback, esper}) |> pay() |> resolve()
    [robot] = mine(s, a, "Robot Warrior")
    assert counters(s, robot.id, :p1p1) == 2
  end

  test "Pyretic Rebirth deals damage equal to the mana value of the card it returned" do
    {s, a, b} = table()
    {gid, s} = in_graveyard(s, a, "Aerith Gainsborough")
    {victim, s} = put(s, b, "Ghalta, Primal Hunger")
    {rebirth, s} = give(s, a, "Pyretic Rebirth")
    s = s |> lands(a, "Swamp", 2) |> lands(a, "Mountain", 2)
    s = s |> cast(rebirth, [{:card, gid}, {:permanent, victim}]) |> finish()
    assert Enum.any?(Doppelgang.State.player(s, a).hand, &(&1.card.name == "Aerith Gainsborough"))
    # Aerith Gainsborough costs {2}{W}: 3 damage.
    assert Doppelgang.State.permanent(s, victim).damage == 3
  end

  test "Stingerquill Charm's Cadet gains haste" do
    {s, a, _} = table()
    {charm, s} = give(s, a, "Stingerquill Charm")
    s = s |> lands(a, "Swamp", 1) |> lands(a, "Mountain", 1)
    s = s |> act!({:cast, charm}) |> act!({:modes, [2]}) |> pay() |> resolve()
    [cadet] = mine(s, a, "Cadet")
    assert has?(s, cadet.id, :haste)
  end

  test "Shepherd of the Clouds returns the card to the battlefield with a Mount, else to hand" do
    for {mount?, where} <- [{false, :hand}, {true, :battlefield}] do
      {s, a, _} = table()
      {_, s} = in_graveyard(s, a, "Aerith Gainsborough")
      s = if mount?, do: elem(put(s, a, "Bulwark Ox"), 1), else: s
      {shepherd, s} = give(s, a, "Shepherd of the Clouds")
      s = lands(s, a, "Plains", 5)
      s = s |> cast(shepherd) |> finish()

      case where do
        :hand ->
          assert Enum.any?(
                   Doppelgang.State.player(s, a).hand,
                   &(&1.card.name == "Aerith Gainsborough")
                 )

        :battlefield ->
          assert mine(s, a, "Aerith Gainsborough") != []
      end
    end
  end

  test "Sidequest: Raise a Chocobo transforms at the first main phase with four Birds" do
    {s, a, _} = table()
    {side, s} = put(s, a, "Sidequest: Raise a Chocobo")
    s = Enum.reduce(1..4, s, fn _, s -> elem(put(s, a, "Sazh's Chocobo"), 1) end)

    s =
      Doppelgang.Scenario.pass_until(
        s,
        &(&1.turn == 3 and &1.step == :main1 and &1.priority != nil)
      )
      |> finish()

    assert mine(s, a, "Black Chocobo") != []
    assert mine(s, a, "Sidequest: Raise a Chocobo") == []
    assert side
  end

  test "two tokens of one name and size that differ in what they have are told apart" do
    block = fn who, extra ->
      "#{who} {1}\nSorcery\nCreate a 4/4 green Beast creature token#{extra}.\n"
    end

    path = Path.join(System.tmp_dir!(), "beasts_#{System.unique_integer([:positive])}.txt")

    File.write!(
      path,
      Enum.join(
        [
          block.("Alpha", ""),
          block.("Bravo", ""),
          block.("Cobra", " with trample"),
          block.("Delta", " with trample"),
          block.("Echo", " with reach")
        ],
        "\n"
      )
    )

    %{tokens: tokens} = Oracle.read!(path)
    File.rm!(path)

    assert tokens |> Map.keys() |> Enum.sort() ==
             ["Beast", "Beast 4/4", "Beast 4/4 with reach"]
  end

  test "The Final Days' tokens from the graveyard are tapped too, one per creature card" do
    {s, a, _} = table()
    {days, s} = in_graveyard(s, a, "The Final Days")
    {_, s} = in_graveyard(s, a, "Cult Conscript")
    {_, s} = in_graveyard(s, a, "Aerith Gainsborough")
    s = lands(s, a, "Swamp", 6)
    s = s |> act!({:flashback, days}) |> pay() |> resolve()
    horrors = mine(s, a, "Horror 2/2")
    assert length(horrors) == 2 and Enum.all?(horrors, & &1.tapped)
  end

  defp add_counters(o, id, n) when o.id == id, do: %{o | counters: %{p1p1: n}}
  defp add_counters(o, _, _), do: o

  defp tokens(name) do
    text = Card.get(name) |> Map.fetch!(:name) |> then(&raw/1)
    {:ok, _card, tokens} = Oracle.parse(text)
    tokens
  end

  defp raw(name) do
    "priv/cards/next_readable.txt"
    |> File.read!()
    |> String.split(~r/\n\s*\n/, trim: true)
    |> Enum.find(&String.starts_with?(&1, name <> " "))
  end
end
