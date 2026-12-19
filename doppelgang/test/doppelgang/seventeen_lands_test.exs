defmodule Doppelgang.SeventeenLandsTest do
  use ExUnit.Case, async: true

  alias Doppelgang.SeventeenLands, as: SL

  @game_header "expansion,event_type,draft_id,draft_time,game_time,build_index,match_number,game_number,rank,opp_rank,main_colors,splash_colors,on_play,num_mulligans,opp_num_mulligans,opp_colors,num_turns,won," <>
                 "opening_hand_Burst Lightning,drawn_Burst Lightning,tutored_Burst Lightning,deck_Burst Lightning,sideboard_Burst Lightning," <>
                 "opening_hand_Think Twice,drawn_Think Twice,tutored_Think Twice,deck_Think Twice,sideboard_Think Twice," <>
                 "opening_hand_Mountain,drawn_Mountain,tutored_Mountain,deck_Mountain,sideboard_Mountain," <>
                 "user_n_games_bucket,user_game_win_rate_bucket"

  defp row(draft, build, colours, won, bl, tt, mountain, rate) do
    "FDN,PremierDraft,#{draft},t,t,#{build},1,1,gold,None,#{colours},,True,0,0,WU,8,#{won}," <>
      "#{bl},0,0,#{elem(mountain, 0)},0,#{tt},0,0,#{elem(mountain, 1)},0,0,0,0,#{elem(mountain, 2)},0,100,#{rate}"
  end

  defp tmp(name, text) do
    dir = Path.join(System.tmp_dir!(), "sl_test_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    path = Path.join(dir, name)
    File.write!(path, :zlib.gzip(text))
    on_exit(fn -> File.rm_rf!(dir) end)
    path
  end

  test "parse_line reads quoted values, escaped quotes and empty ends" do
    assert SL.parse_line("a,b,,c\n") == ["a", "b", "", "c"]

    assert SL.parse_line(~s(a,"Ajani, Caller",x,"say ""hi""",)) == [
             "a",
             "Ajani, Caller",
             "x",
             ~s(say "hi"),
             ""
           ]

    assert SL.parse_line(~s("q",)) == ["q", ""]
  end

  test "card_name maps double-faced names to their front face" do
    assert SL.card_name("Burst Lightning") == "Burst Lightning"
    assert SL.card_name("Nonexistent Front // Back") == "Nonexistent Front"
  end

  test "load_decks folds a deck's games and counts games in hand" do
    csv =
      Enum.join(
        [
          @game_header,
          # deck A, game 1: Burst Lightning in the opening hand, won
          row("d1", 0, "UR", "True", 1, 0, {"0", "2", "7"}, "0.62"),
          # deck A, game 2: nothing in hand, lost
          row("d1", 0, "UR", "False", 0, 0, {"0", "2", "7"}, "0.62"),
          row("d2", 0, "UR", "True", 0, 0, {"0", "0", "17"}, "0.40")
        ],
        "\n"
      ) <> "\n"

    {names, decks} = SL.load_decks(tmp("g.csv.gz", csv))
    assert names == ["Burst Lightning", "Think Twice", "Mountain"]
    assert length(decks) == 2

    a = Enum.find(decks, &(&1.draft_id == "d1"))
    assert %{colours: "UR", games: 2, wins: 1, rank: "gold", win_rate: 0.62, n_games: 100.0} = a
    assert SL.decode_deck(a, names) == %{"Think Twice" => 2, "Mountain" => 7}
    assert a.gih == [{0, 1, 1}]

    assert SL.top?(a, 0.6, 50)
    refute SL.top?(Enum.find(decks, &(&1.draft_id == "d2")), 0.6, 50)
  end

  test "load_picks keeps only the wanted drafts and orders their picks" do
    header =
      "expansion,event_type,draft_id,draft_time,rank,event_match_wins,event_match_losses,pack_number,pick_number,pick,pick_maindeck_rate,pick_sideboard_in_rate," <>
        "pack_card_Burst Lightning,pack_card_Think Twice,pack_card_Mountain,pool_Burst Lightning,user_n_games_bucket,user_game_win_rate_bucket"

    pick = fn id, pack, n, chosen, bl, tt ->
      "FDN,PremierDraft,#{id},t,gold,1,0,#{pack},#{n},#{chosen},1.0,0.0,#{bl},#{tt},0,0,100,0.62"
    end

    csv =
      Enum.join(
        [
          header,
          pick.("d1", 0, 1, "Think Twice", 0, 1),
          pick.("d2", 0, 0, "Mountain", 1, 1),
          pick.("d1", 0, 0, "Burst Lightning", 1, 1)
        ],
        "\n"
      ) <> "\n"

    {names, [draft]} = SL.load_picks(tmp("d.csv.gz", csv), &(&1 == "d1"))
    assert names == ["Burst Lightning", "Think Twice", "Mountain"]
    assert draft.draft_id == "d1"
    assert draft.picks == [{0, 0, [0, 1], 0}, {0, 1, [1], 1}]
  end

  test "unknown lists names the engine has no card for, leaving basics out" do
    assert SL.unknown(["Burst Lightning", "Plains", "Nonexistent Card"]) == ["Nonexistent Card"]
  end
end
