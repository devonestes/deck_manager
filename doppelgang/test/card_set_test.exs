defmodule Doppelgang.CardSetTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, CardSet, Environment}

  # Real cards stand in for a set's, so they read in the engine.
  @commons [
    "Lightning Bolt",
    "Counterspell",
    "Giant Growth",
    "Llanowar Elves",
    "Plains",
    "Island",
    "Forest",
    "Mountain"
  ]
  @text """
  booster|play
  variant|3|common=4,rare=1
  variant|1|common=3,rare=1,bonus=1
  sheet|common|plain|false
  #{Enum.map_join(@commons, "\n", &"card|#{&1}|1")}
  sheet|rare|plain|false
  card|Serra Angel|3
  card|Abrade|1
  sheet|bonus|foil|false
  card|Burst Lightning|1
  """

  defp set, do: CardSet.load(:test, "Test", CardSet.parse(@text))

  test "parse reads variants, sheets and weights" do
    parsed = CardSet.parse(@text)
    assert parsed.booster == "play"

    assert [{3, %{"common" => 4, "rare" => 1}}, {1, %{"bonus" => 1} = bonus}] = parsed.variants
    assert bonus["common"] == 3
    assert [{"Serra Angel", 3}, {"Abrade", 1}] = parsed.sheets["rare"]
  end

  test "packs have each sheet's count, with no card twice" do
    {packs, _} = CardSet.packs(set(), 200, :rand.seed_s(:exsss, 1))

    for pack <- packs do
      assert length(pack) == 5
      names = Enum.map(pack, & &1.name)
      assert names == Enum.uniq(names)
      assert Enum.count(names, &(&1 in ["Serra Angel", "Abrade"])) == 1
    end
  end

  test "variants and card weights are roughly respected" do
    {packs, _} = CardSet.packs(set(), 2000, :rand.seed_s(:exsss, 2))
    bonus = Enum.count(packs, fn p -> Enum.any?(p, &(&1.name == "Burst Lightning")) end)
    assert_in_delta bonus / 2000, 0.25, 0.04
    angels = Enum.count(packs, fn p -> Enum.any?(p, &(&1.name == "Serra Angel")) end)
    assert_in_delta angels / 2000, 0.75, 0.04
  end

  test "packs replay from the same random state" do
    a = CardSet.packs(set(), 5, :rand.seed_s(:exsss, 3))
    assert a == CardSet.packs(set(), 5, :rand.seed_s(:exsss, 3))
  end

  test "cards the engine can't play are skipped and counted" do
    parsed = CardSet.parse(@text <> "card|Not A Real Card|1\n")
    set = CardSet.load(:test, "Test", parsed)
    assert set.skipped == 1
    assert set.total == 12
    refute "Not A Real Card" in Enum.map(CardSet.cards(set), & &1.name)
    assert CardSet.load(:test, "Test", CardSet.parse(@text)).skipped == 0
  end

  test "a slot whose sheet has nothing readable takes a card from another sheet" do
    parsed =
      CardSet.parse(
        "variant|1|a=1,b=2\nsheet|a|plain|false\ncard|Nope|1\nsheet|b|plain|false\ncard|Plains|1\ncard|Island|1\ncard|Swamp|1\n"
      )

    {pack, _} = CardSet.pack(CardSet.load(:t, "T", parsed), :rand.seed_s(:exsss, 4))
    assert length(pack) == 3
    assert length(Enum.uniq_by(pack, & &1.name)) == 3
  end

  test "Foundations is a Play Booster of 14 cards" do
    set = Environment.set(:fdn)
    assert CardSet.pack_size(set) == 14
    assert set.booster == "play"
    {pack, _} = CardSet.pack(set, :rand.seed_s(:exsss, 5))
    assert length(pack) == 14
    assert Enum.all?(pack, &match?(%Card{}, &1))
  end

  test "Kamigawa: Neon Dynasty is a draft booster of 15 cards, as Wizards lists its slots" do
    parsed = "priv/sets/neo.txt" |> File.read!() |> CardSet.parse()
    assert parsed.booster == "draft"

    slots = ~w(rareMythicWithShowcase dfcCommonUncommon sfcUncommonWithShowcase land)

    for {_, counts} <- parsed.variants do
      assert Enum.map(slots, &counts[&1]) == [1, 1, 3, 1]
      # In a third of the packs a foil of any rarity replaces a common.
      assert counts["sfcCommonWithShowcase"] + Map.get(counts, "foilWithShowcase", 0) == 9
    end

    assert Enum.map(
             parsed.variants,
             &{elem(&1, 0), Map.has_key?(elem(&1, 1), "foilWithShowcase")}
           ) ==
             [{2, false}, {1, true}]

    assert CardSet.pack_size(Environment.set(:neo)) == 15
  end

  defp missing(id) do
    parsed = "priv/sets/#{id}.txt" |> File.read!() |> CardSet.parse()
    listed = parsed.sheets |> Map.values() |> List.flatten() |> Enum.map(&elem(&1, 0))
    playable = MapSet.new(CardSet.cards(Environment.set(id)), & &1.name)
    listed |> Enum.uniq() |> Enum.reject(&(&1 in playable)) |> Enum.sort()
  end

  test "Final Fantasy is a Play Booster of 14 cards, as Wizards lists its slots" do
    parsed = "priv/sets/fin.txt" |> File.read!() |> CardSet.parse()
    assert parsed.booster == "play"
    assert Enum.map(parsed.variants, &elem(&1, 0)) == [8, 2, 4, 1]

    for {_, counts} <- parsed.variants do
      assert Enum.map(~w(rareMythic uncommon wildcard foil), &counts[&1]) == [1, 3, 1, 1]
      assert Map.get(counts, "nonFoilLand", 0) + Map.get(counts, "foilLand", 0) == 1
      # In a third of the packs a Through the Ages card replaces a common.
      assert counts["common"] + Map.get(counts, "throughTheAges", 0) == 7
      assert counts |> Map.values() |> Enum.sum() == 14
    end

    set = Environment.set(:fin)
    assert Environment.title(:fin) == "Final Fantasy"
    assert CardSet.pack_size(set) == 14
    {pack, _} = CardSet.pack(set, :rand.seed_s(:exsss, 6))
    assert length(pack) == 14
    assert Enum.all?(pack, &match?(%Card{}, &1))
  end

  test "Reality Fracture is a Play Booster of 14 cards with two versions of one character" do
    parsed = "priv/sets/fra.txt" |> File.read!() |> CardSet.parse()
    assert parsed.booster == "play"

    for {_, counts} <- parsed.variants do
      assert Enum.map(~w(rareMythic uncommon commonUncommon foil), &counts[&1]) == [1, 1, 1, 1]
      assert Map.get(counts, "nonFoilLand", 0) + Map.get(counts, "foilLand", 0) == 1
      # A Special Guest replaces a common in some packs.
      assert counts["common"] + Map.get(counts, "specialGuest", 0) == 6
      assert counts |> Map.values() |> Enum.sum() == 14

      # Both versions of one character, and a third card that is some other character's.
      assert [{"pair" <> who, 2}] = Enum.filter(counts, &String.starts_with?(elem(&1, 0), "pair"))
      who = String.replace_suffix(who, "Borderless", "")
      assert counts["thirdNot" <> who] == 1
      assert length(parsed.sheets["pair" <> who]) == 2
      pair = Enum.map(parsed.sheets["pair" <> who], &elem(&1, 0))
      refute Enum.any?(parsed.sheets["thirdNot" <> who], &(elem(&1, 0) in pair))
    end

    set = Environment.set(:fra)
    assert Environment.title(:fra) == "Reality Fracture"
    assert CardSet.pack_size(set) == 14

    for seed <- 1..20 do
      {pack, _} = CardSet.pack(set, :rand.seed_s(:exsss, seed))
      assert length(pack) == 14
      names = Enum.map(pack, & &1.name)

      assert Enum.any?(set.sheets, fn {sheet, cards} ->
               String.starts_with?(sheet, "pair") and
                 Enum.all?(cards, fn {card, _} -> card.name in names end)
             end)
    end
  end

  test "Star Trek is a Play Booster of 14 cards, a stardate card in a few for a common" do
    parsed = "priv/sets/trk.txt" |> File.read!() |> CardSet.parse()
    assert parsed.booster == "play"

    for {_, counts} <- parsed.variants do
      assert Enum.map(~w(rareMythic uncommon wildcard foil), &counts[&1]) == [1, 3, 1, 1]
      assert Map.get(counts, "nonFoilLand", 0) + Map.get(counts, "foilLand", 0) == 1
      assert counts["common"] + Map.get(counts, "stardates", 0) == 7
    end

    set = Environment.set(:trk)
    assert Environment.title(:trk) == "Star Trek"
    {pack, _} = CardSet.pack(set, :rand.seed_s(:exsss, 6))
    assert length(pack) == 14
    assert Environment.ready(:trk) == {328, 341}
    assert length(missing(:trk)) == 13
  end

  test "The Hobbit is a Play Booster of 14 cards" do
    parsed = "priv/sets/hob.txt" |> File.read!() |> CardSet.parse()
    assert parsed.booster == "play"
    assert Enum.all?(parsed.variants, fn {_, n} -> n |> Map.values() |> Enum.sum() == 14 end)

    set = Environment.set(:hob)
    assert Environment.title(:hob) == "The Hobbit"
    {pack, _} = CardSet.pack(set, :rand.seed_s(:exsss, 6))
    assert length(pack) == 14
    {ready, all} = Environment.ready(:hob)
    assert all - ready == 12 and length(missing(:hob)) == 12
  end

  test "the sets of late 2025 and early 2026 are Play Boosters of 14 cards" do
    for {code, title, left_out} <- [
          {:dft, "Aetherdrift", 4},
          {:blb, "Bloomburrow", 1},
          {:dsk, "Duskmourn: House of Horror", 3},
          {:mh3, "Modern Horizons 3", 26},
          {:eoe, "Edge of Eternities", 7},
          {:tdm, "Tarkir: Dragonstorm", 3},
          {:tla, "Avatar: The Last Airbender", 14},
          {:spm, "Marvel's Spider-Man", 16},
          {:tmt, "Teenage Mutant Ninja Turtles", 4},
          {:ecl, "Lorwyn Eclipsed", 8}
        ] do
      parsed = "priv/sets/#{code}.txt" |> File.read!() |> CardSet.parse()
      assert parsed.booster == "play"
      assert Enum.all?(parsed.variants, fn {_, n} -> n |> Map.values() |> Enum.sum() == 14 end)
      assert Environment.title(code) == title
      {pack, _} = CardSet.pack(Environment.set(code), :rand.seed_s(:exsss, 6))
      assert length(pack) == 14
      {ready, all} = Environment.ready(code)
      assert all - ready == left_out and length(missing(code)) == left_out
    end
  end

  # Left out of the packs until the engine plays them (`CardSet.load/4`).
  test "the new sets are opened without the cards the engine can't play yet" do
    assert missing(:fra) == ["Extrapolate the Impossible", "Uldaros Theorix"]
    assert Environment.ready(:fra) == {293, 295}

    assert missing(:fin) == ["Mizzix's Mastery", "The Masamune", "Ultima, Origin of Oblivion"]
    assert Environment.ready(:fin) == {360, 363}
  end

  test "Marvel Super Heroes and Secrets of Strixhaven, without the cards left out" do
    assert missing(:msh) ==
             [
               "Baron Helmut Zemo",
               "Captain America, First Avenger",
               "Concerted Effort",
               "Construct a Cosmic Cube",
               "Cosmic Cube",
               "Doom Reigns Supreme",
               "Hawkeye, Master Marksman",
               "Heroic Feast",
               "Iron Man, Titan of Innovation",
               "Ms. Marvel, Kamala Khan",
               "Namor the Sub-Mariner",
               "Ravenous Tyrannosaurus",
               "Secret Invasion",
               "Super-Adaptoid",
               "Super-Soldier Serum",
               "Taskmaster, Mercenary Mimic",
               "Teferi's Protection",
               "The Ruinous Wrecking Crew",
               "Ultron, Artificial Malevolence",
               "Vision Quest",
               "World War Hulk",
               "Worlds Within Worlds"
             ]

    assert missing(:sos) ==
             [
               "Angel's Grace",
               "Bring to Light",
               "Choreographed Sparks",
               "Codie, Vociferous Codex",
               "Crackle with Power",
               "Culling Ritual",
               "Deflecting Palm",
               "Dina's Guidance",
               "Improvisation Capstone",
               "Jeska's Will",
               "Library of Leng",
               "Living End",
               "Lorehold, the Historian",
               "Moseo, Vein's New Dean",
               "Petrified Hamlet",
               "Pox Plague",
               "Ral Zarek, Guest Lecturer",
               "Return the Favor",
               "Silverquill, the Disputant",
               "Slumbering Trudge",
               "Smallpox",
               "Suspend Aggression",
               "Sylvan Library",
               "Veil of Summer",
               "Zaffai and the Tempests"
             ]

    for id <- [:msh, :sos] do
      set = Environment.set(id)
      assert set.booster == "play"
      {pack, _} = CardSet.pack(set, :rand.seed_s(:exsss, 5))
      assert length(pack) == 14
    end
  end

  # Five cards of one colour each, a second red one, a gold one and an artifact.
  @balanced """
  booster|draft
  variant|1|common=7
  sheet|common|plain|true
  card|Serra Angel|2|W
  card|Journey to Nowhere|2|W
  card|Counterspell|2|U
  card|Ponder|2|U
  card|Doom Blade|2|B
  card|Duress|2|B
  card|Lightning Bolt|2|R
  card|Burst Lightning|2|R
  card|Shock|2|R
  card|Llanowar Elves|2|G
  card|Giant Growth|2|G
  card|Plains|2|
  """

  test "a sheet that balances colours gives one of each" do
    parsed = CardSet.parse(@balanced)
    names = Enum.map(parsed.sheets["common"], &elem(&1, 0))
    set = CardSet.load(:test, "Test", parsed, Enum.filter(names, &Card.card?/1))
    assert set.skipped == 0
    {packs, _} = CardSet.packs(set, 6000, :rand.seed_s(:exsss, 6))

    for pack <- packs do
      pack = Enum.map(pack, & &1.name)
      assert length(Enum.uniq(pack)) == 7

      for colour <- ~w(W U B R G) do
        assert Enum.any?(pack, &(parsed.balanced["common"][&1] == colour))
      end
    end
  end

  test "balancing colours leaves every common of a real sheet as likely as the others" do
    parsed = "priv/sets/neo.txt" |> File.read!() |> CardSet.parse()
    commons = parsed.sheets["sfcCommonWithShowcase"]
    assert length(commons) == 101
    colour = parsed.balanced["sfcCommonWithShowcase"]

    set = %CardSet{
      variants: [{1, %{"c" => 9}}],
      sheets: %{"c" => for({name, w} <- commons, do: {%Card{name: name}, w})},
      balanced: %{"c" => colour}
    }

    {packs, _} = CardSet.packs(set, 10_000, :rand.seed_s(:exsss, 9))
    seen = packs |> List.flatten() |> Enum.frequencies_by(& &1.name)
    for {name, _} <- commons, do: assert_in_delta(seen[name] / 10_000, 9 / 101, 0.012)

    # Each colour and the rest together, as often as their share of the sheet.
    for {_, names} <- Enum.group_by(Map.keys(colour), &colour[&1]) do
      share = names |> Enum.map(&seen[&1]) |> Enum.sum()
      assert_in_delta share / 90_000, length(names) / 101, 0.006
    end
  end

  test "a sheet without a card of some colour can't be balanced and is drawn by weight" do
    set = CardSet.load(:test, "Test", CardSet.parse(@balanced), ["Shock", "Plains", "Duress"])
    {pack, _} = CardSet.pack(set, :rand.seed_s(:exsss, 7))
    assert pack |> Enum.map(& &1.name) |> Enum.sort() == ["Duress", "Plains", "Shock"]
  end

  test "a pack's foil can be one of its commons again" do
    text = "variant|1|common=2,foil=1\nsheet|common|plain|false\ncard|Plains|1\ncard|Island|1\n"
    set = CardSet.load(:t, "T", CardSet.parse(text <> "sheet|foil|foil|false\ncard|Plains|1\n"))
    {pack, _} = CardSet.pack(set, :rand.seed_s(:exsss, 8))
    assert pack |> Enum.map(& &1.name) |> Enum.sort() == ["Island", "Plains", "Plains"]
  end

  @tag :slow
  test "environments: cubes and sets, with sources and ratings" do
    assert Environment.all() ==
             [
               :pauper,
               :on_a_stick,
               :ornithopters,
               :vintage,
               :peasant,
               :temur,
               :blb,
               :dft,
               :dsk,
               :ecl,
               :eoe,
               :fdn,
               :fin,
               :fra,
               :hob,
               :mh3,
               :msh,
               :neo,
               :sos,
               :spm,
               :tdm,
               :tla,
               :tmt,
               :trk
             ]

    assert Environment.kind(:fdn) == :set
    assert Environment.kind(:pauper) == :cube
    assert Environment.title(:fdn) == "Foundations"
    assert {:ok, :fdn} = Environment.parse("fdn")
    assert :error = Environment.parse("nope")
    assert {ready, total} = Environment.ready(:fdn)
    assert ready <= total
    assert %CardSet{} = Environment.source(:fdn)
    assert is_list(Environment.source(:pauper))
    cards = Environment.cards(Environment.source(:fdn))
    values = Environment.values(:fdn, cards)
    assert Enum.all?(cards, &Map.has_key?(values, &1.name))
  end

  test "Draft.run drafts a set's boosters" do
    source = Environment.source(:fdn)
    values = Environment.values(:fdn, Environment.cards(source))
    seats = Doppelgang.Draft.run(source, seed: 7, values: values)
    assert length(seats) == 8
    assert Enum.all?(seats, &(length(&1.picks) == 42))
  end
end
