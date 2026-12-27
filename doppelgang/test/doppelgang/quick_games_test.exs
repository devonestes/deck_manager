defmodule Doppelgang.QuickGamesTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, QuickGames, SeenFit}

  @deck ["Healer's Hawk", "Savannah Lions", "Cathar Commando", "Helpful Hunter", "Dazzling Angel"] ++
          ["Luminous Rebuke", "Stroke of Midnight", "Serra Angel"] ++
          ["Icewind Elemental", "Empyrean Eagle", "Think Twice", "Mocking Sprite"]
  @lands List.duplicate("Plains", 9) ++ List.duplicate("Island", 8)

  defp deck, do: Enum.take(@deck ++ @deck, 23) ++ @lands

  @tag :tmp_dir
  test "both sides see cards, the lands stay, and what was played isn't played again", %{
    tmp_dir: dir
  } do
    games = QuickGames.play(:fdn, [{"wu", deck()}], 6, workers: 2, dir: dir)
    assert length(games) == 6

    for g <- games do
      assert g.won in [0, 1, nil] and g.ids == ["wu", "wu"]

      for {d, s} <- Enum.with_index(g.decks) do
        assert length(d) == 40 and d != deck()
        assert Enum.count(d, &Card.land?(Card.get(&1))) == 17
        seen = g.shown[s].seen
        assert Enum.sum(Map.values(seen)) >= 7 and Map.keys(seen) -- d == []
      end
    end

    assert QuickGames.saved(dir) == games
    [file] = Path.wildcard(dir <> "/*.etf")
    File.write!(file, :erlang.term_to_binary(%{count: 6, games: [:kept]}))
    assert QuickGames.play(:fdn, [{"wu", deck()}], 6, dir: dir) == [:kept]
  end

  test "a changed card is one of those near it" do
    near = %{"a" => ["x", "y"], "b" => []}
    {names, _} = QuickGames.change(["a", "a", "b", "l"], near, :rand.seed_s(:exsss, 1))
    assert [one, two, "b", "l"] = names
    assert one in ["x", "y"] and two in ["x", "y"]
  end

  test "what a card did when seen, and nothing without games" do
    :rand.seed(:exsss, {1, 1, 1})
    {strong, others} = {"Serra Angel", @deck -- ["Serra Angel"]}

    games =
      for _ <- 1..400 do
        seen = fn ->
          %{seen: Map.new(Enum.take_random([strong | others], 6) ++ ["Plains"], &{&1, 1})}
        end

        shown = %{0 => seen.(), 1 => seen.()}
        has = &Map.has_key?(shown[&1].seen, strong)
        won = if has.(0) == has.(1), do: Enum.random([0, 1]), else: if(has.(0), do: 0, else: 1)
        %{ids: ["a", "a"], decks: [deck(), deck()], shown: shown, won: won}
      end

    worths = SeenFit.quick(games)
    assert Enum.max_by(worths, &elem(&1, 1)) |> elem(0) == strong
    assert SeenFit.quick([]) == %{}
  end
end
