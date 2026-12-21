defmodule Doppelgang.TrophyTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Trophy

  @moduletag :tmp_dir

  # A fixture in the format of `mix doppelgang.seventeen_lands` decks: 40-card decks of basics.
  defp deck(i, wins, games, rate) do
    %{
      draft_id: "d#{i}",
      build: 0,
      colours: "GU",
      splash: "",
      games: games,
      wins: wins,
      rank: "diamond",
      win_rate: rate,
      n_games: 100.0,
      cards: [{0, 20}, {1, 20}],
      gih: []
    }
  end

  test "splits trophy decks of top players and 0-2-win decks into train and eval", %{
    tmp_dir: dir
  } do
    decks =
      for(i <- 1..40, do: deck(i, 7, 10, 0.62)) ++
        for(i <- 41..60, do: deck(i, 7, 10, 0.5)) ++
        for(i <- 61..80, do: deck(i, 5, 8, 0.7)) ++
        for(i <- 81..120, do: deck(i, 1, 4, 0.5)) ++
        [%{deck(121, 7, 9, 0.7) | cards: [{0, 30}, {1, 9}]}]

    File.write!(
      Path.join(dir, "fx_decks.etf"),
      :erlang.term_to_binary(%{names: ["Forest", "Island"], decks: decks})
    )

    d = Trophy.decks("fx", dir: dir)
    assert length(d.trophy.train) + length(d.trophy.eval) == 40
    assert d.trophy.train != [] and d.trophy.eval != []
    assert Enum.all?(d.trophy.train ++ d.trophy.eval, &(length(&1.cards) == 40 and &1.wins >= 7))
    assert Enum.all?(d.low.train ++ d.low.eval, &(&1.wins <= 2))
    train_ids = MapSet.new(d.trophy.train, & &1.id)
    refute Enum.any?(d.trophy.eval, &MapSet.member?(train_ids, &1.id))
    assert File.exists?(Path.join(dir, "fx_trophy.etf"))
  end

  test "a result is the candidate's points per pair with an interval" do
    r = Trophy.summary([[:win, :loss], [:win, :win], [:draw, :crash]])
    assert_in_delta r.mean, (0.5 + 1.0 + 0.5) / 3, 1.0e-9
    assert r.low < r.mean and r.high > r.mean
    assert r.tally == %{win: 3, loss: 1, draw: 1, crash: 1}
  end

  test "a game that runs away is given up, by time or by memory" do
    assert Doppelgang.Trophy.guard(fn -> 7 end, 1000) == {:ok, 7}
    assert Doppelgang.Trophy.guard(fn -> Process.sleep(5000) end, 50) == :timeout

    grow = fn f, acc -> f.(f, [acc | acc]) end
    assert :memory = Doppelgang.Trophy.guard(fn -> grow.(grow, [0]) end, 20_000)
  end

  describe "a small evaluation pool" do
    @deck List.duplicate("Forest", 40)

    defp pool(eval),
      do: %{cards: @deck, id: 1, wins: 7} |> then(fn d -> List.duplicate(d, eval) end)

    test "one eval deck plays itself; none plays nothing, and neither crashes" do
      agent = [perturb: 0.0]
      one = %{trophy: %{eval: pool(1)}, low: %{eval: pool(1)}}
      none = %{trophy: %{eval: []}, low: %{eval: []}}

      assert %{pairs: 2} = Doppelgang.Trophy.mirror(one, agent, agent, 2, workers: 1)
      assert %{pairs: 0, mean: 0.5} = Doppelgang.Trophy.mirror(none, agent, agent, 2)
      assert %{pairs: 0} = Doppelgang.Trophy.gap(none, agent, 2)
    end
  end

  test "judging a model on no positions gives chance level, not a crash" do
    model = %{kind: :mlp}
    packed = %{x: <<>>, y: <<>>, n: 0}
    assert %{accuracy: 0.5, calibration: []} = Doppelgang.Value.evaluate(model, packed)
  end
end
