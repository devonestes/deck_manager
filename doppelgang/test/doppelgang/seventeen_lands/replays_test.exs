defmodule Doppelgang.SeventeenLands.ReplaysTest do
  use ExUnit.Case, async: true

  alias Doppelgang.SeventeenLands.Replays

  @moduletag :tmp_dir

  # Island 1, Bear (creature, 2) 2, Bolt (instant, 1) 3, Wall (creature, 1) 4.
  @cards """
  id,expansion,name,rarity,color_identity,mana_value,types,is_booster
  1,FDN,Island,basic,U,0,Basic Land - Island,True
  2,FDN,Bear,common,G,2,Creature - Bear,True
  3,FDN,Bolt,common,R,1,Instant,True
  4,FDN,Wall,common,W,1,Creature - Wall,True
  """

  @header ~w(expansion event_type draft_id build_index main_colors splash_colors rank on_play
             num_mulligans opp_num_mulligans num_turns won user_n_games_bucket
             user_game_win_rate_bucket) ++
            for(
              prefix <- ~w(user_turn_1 oppo_turn_1),
              name <-
                ~w(lands_played creatures_cast non_creatures_cast user_instants_sorceries_cast
                   creatures_attacked user_mana_spent eot_user_cards_in_hand eot_oppo_cards_in_hand
                   eot_user_lands_in_play eot_user_creatures_in_play eot_user_life eot_oppo_life),
              do: "#{prefix}_#{name}"
            )

  defp row(values) do
    @header |> Enum.map(&Map.get(values, &1, "")) |> Enum.join(",")
  end

  defp write(dir, rows) do
    path = Path.join(dir, "replay.csv.gz")
    File.write!(path, :zlib.gzip(Enum.join([Enum.join(@header, ",") | rows], "\n") <> "\n"))
    cards = Path.join(dir, "cards.csv")
    File.write!(cards, @cards)
    {path, Replays.card_info(cards)}
  end

  test "keeps the games of the users accepted, with each turn's counts", %{tmp_dir: dir} do
    top = %{
      "draft_id" => "d1",
      "build_index" => "0",
      "main_colors" => "UG",
      "rank" => "mythic",
      "on_play" => "True",
      "won" => "True",
      "num_mulligans" => "1",
      "user_n_games_bucket" => "100.0",
      "user_game_win_rate_bucket" => "0.65",
      "user_turn_1_lands_played" => "1",
      "user_turn_1_eot_user_cards_in_hand" => "2|3|4|2",
      "user_turn_1_eot_user_lands_in_play" => "1",
      "user_turn_1_eot_user_life" => "20.0",
      "user_turn_1_eot_oppo_life" => "20.0",
      "oppo_turn_1_creatures_cast" => "2",
      "oppo_turn_1_user_instants_sorceries_cast" => "3",
      "oppo_turn_1_user_mana_spent" => "1.0",
      "oppo_turn_1_eot_user_lands_in_play" => "1|1",
      "oppo_turn_1_eot_user_life" => "18.0",
      "oppo_turn_1_eot_oppo_life" => "20.0"
    }

    weak = %{top | "draft_id" => "d2", "user_game_win_rate_bucket" => "0.45"}
    {path, info} = write(dir, [row(top), row(weak)])

    keep? = fn %{win_rate: rate, n_games: games} -> rate >= 0.6 and games >= 50 end
    %{games: [game]} = Replays.load(path, info, keep?, workers: 1)

    assert %{draft_id: "d1", colours: "UG", on_play: true, won: true, mulligans: 1} = game
    assert length(game.turns) == 2

    assert [{:user, 1, mine}, {:oppo, 1, theirs}] = Replays.segments(game)
    assert mine.lands_played == 1
    assert mine.hand == 4
    # The hand is two Bears, a Bolt and a Wall: the one land can pay for Bolt and Wall.
    assert mine.hand_spells == 4
    assert mine.hand_castable == 2
    assert mine.hand_instants == 1
    assert mine.life == 20
    assert theirs.creatures_cast == 1
    assert theirs.creatures_mv == 2
    assert theirs.is_cast == 1
    assert theirs.instants_cast == 1
    assert theirs.mana_user == 1
    assert theirs.lands == 2
    assert theirs.life == 18
  end

  test "a game on the draw lists the opponent's turn first", %{tmp_dir: dir} do
    game = %{
      "draft_id" => "d1",
      "build_index" => "0",
      "on_play" => "False",
      "won" => "False",
      "user_n_games_bucket" => "100.0",
      "user_game_win_rate_bucket" => "0.7",
      "user_turn_1_eot_user_life" => "20.0",
      "user_turn_1_eot_oppo_life" => "20.0",
      "oppo_turn_1_eot_user_life" => "20.0",
      "oppo_turn_1_eot_oppo_life" => "20.0"
    }

    {path, info} = write(dir, [row(game)])
    %{games: [loaded]} = Replays.load(path, info, fn _ -> true end, workers: 1)
    assert [{:oppo, 1, _}, {:user, 1, _}] = Replays.segments(loaded)
  end

  test "a turn that did not happen is not a segment", %{tmp_dir: dir} do
    game = %{
      "draft_id" => "d1",
      "build_index" => "0",
      "on_play" => "True",
      "user_n_games_bucket" => "100.0",
      "user_game_win_rate_bucket" => "0.7",
      "user_turn_1_eot_user_life" => "20.0",
      "user_turn_1_eot_oppo_life" => "20.0",
      "oppo_turn_1_eot_user_life" => "0.0",
      "oppo_turn_1_eot_oppo_life" => "0.0"
    }

    {path, info} = write(dir, [row(game)])
    %{games: [loaded]} = Replays.load(path, info, fn _ -> true end, workers: 1)
    assert [{:user, 1, _}] = Replays.segments(loaded)
  end

  test "a file without the game columns is refused", %{tmp_dir: dir} do
    path = Path.join(dir, "bad.csv.gz")
    File.write!(path, :zlib.gzip("a,b\n1,2\n"))

    assert_raise ArgumentError, ~r/missing columns/, fn ->
      Replays.load(path, %{}, fn _ -> true end)
    end
  end
end
