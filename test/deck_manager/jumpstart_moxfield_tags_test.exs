defmodule DeckManager.Jumpstart.MoxfieldTagsTest do
  use ExUnit.Case, async: true

  alias DeckManager.Jumpstart.MoxfieldTags

  defp row(name, theme, color, set \\ "J25"),
    do: %{"set" => set, "name" => name, "theme" => theme, "color" => color}

  defp p(set, number, count, foil \\ false), do: %{key: {set, number}, foil: foil, count: count}

  @packs [
    {%{"set" => "J25", "name" => "Bookworms (3)", "theme" => "Bookworms", "color" => "U"},
     %{"Starlight Snare" => 1, "Opt" => 1}},
    {%{"set" => "J25", "name" => "Soaring (4)", "theme" => "Soaring", "color" => "U"},
     %{"Starlight Snare" => 1}},
    {%{"set" => "JMP", "name" => "Spooky (1)", "theme" => "Spooky", "color" => "B"},
     %{"Eternal Taskmaster" => 1}},
    {%{"set" => "J25", "name" => "Grave Robbers (4)", "theme" => "Grave Robbers", "color" => "B"},
     %{"Eternal Taskmaster" => 1, "Danitha Capashen, Paragon" => 1, "Azula" => 1}}
  ]

  defp printings do
    %{
      "Starlight Snare" => [p("j25", "9", 2)],
      "Opt" => [p("m19", "65", 1), p("xln", "65", 3)],
      "Eternal Taskmaster" => [p("j25", "117", 1), p("jmp", "228", 1)],
      "Danitha Capashen, Paragon" => [p("fca", "22", 1)],
      "Azula" => [p("tla", "84", 1, true)]
    }
  end

  defp build(deck) do
    resolve = fn
      "FCA", "22" -> "Danitha Capashen, Paragon"
      _, _ -> nil
    end

    MoxfieldTags.build(deck: deck, packs: @packs, resolve: resolve, printings: printings())
  end

  test "tags each card with its pack and moves it to a printing you own" do
    result =
      build("""
      2 Starlight Snare (J25) 9
      1 Opt (M19) 65
      2 Eternal Taskmaster (WAR) 90
      1 Squall Leonhart (FCA) 22
      1 Azula (TLA) 84
      7 Island (NEO) 295
      1 Thriving Isle (J22) 822
      1 Llanowar Elves (M19) 314
      """)

    assert result.lines == [
             "2 Starlight Snare (J25) 9 #U-Bookworms #U-Soaring",
             "1 Opt (M19) 65 #U-Bookworms",
             "1 Eternal Taskmaster (JMP) 228 #B-Spooky",
             "1 Eternal Taskmaster (J25) 117 #B-Grave-Robbers",
             "1 Danitha Capashen, Paragon (FCA) 22 #B-Grave-Robbers",
             "1 Azula (TLA) 84 *F* #B-Grave-Robbers",
             "7 Island (NEO) 295 #Lands",
             "1 Thriving Isle (J22) 822 #Lands",
             "1 Llanowar Elves (M19) 314"
           ]

    assert result.shared == ["2 Starlight Snare (J25) 9 #U-Bookworms #U-Soaring"]
    assert result.untagged == ["1 Llanowar Elves (M19) 314"]
    assert result.unowned == []
    assert result.missing == %{}
  end

  test "keeps the deck's printing when you have no free copy" do
    result =
      build("1 Opt (DOM) 60\n1 Opt (DOM) 60\n1 Opt (DOM) 60\n1 Opt (DOM) 60\n1 Opt (DOM) 60")

    # Opt is only needed once; the rest of the lines aren't claimed by a pack.
    assert hd(result.lines) == "1 Opt (XLN) 65 #U-Bookworms"
  end

  test "adds the set when two owned packs share a theme" do
    shared = MapSet.new([{"soaring", "U"}])
    assert MoxfieldTags.pack_tag(row("Soaring (4)", "Soaring", "U"), shared) == "U-Soaring-J25"

    assert MoxfieldTags.pack_tag(row("Grave Robbers (4)", "Grave Robbers", "B"), MapSet.new()) ==
             "B-Grave-Robbers"
  end
end
