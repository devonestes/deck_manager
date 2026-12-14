defmodule Doppelgang.MatchTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Agents.Random
  alias Doppelgang.Match

  @deck List.duplicate("Mountain", 24) ++ List.duplicate("Lightning Bolt", 36)

  defp run(opts \\ []),
    do:
      Match.run(
        {Random, []},
        {Random, []},
        Keyword.merge([decks: [@deck, @deck], games: 40, workers: 2], opts)
      )

  test "counts every game once" do
    r = run()
    assert r.wins + r.losses + r.draws == 40
    assert r.first.games + r.second.games == 40
  end

  test "the same seed plays the same match; another seed doesn't" do
    strip = &Map.delete(&1, :ms_per_game)
    assert strip.(run(seed: 3)) == strip.(run(seed: 3))
    refute strip.(run(seed: 3)) == strip.(run(seed: 4))
  end

  test "the score interval stays within 0 and 1" do
    {p, low, high} = Match.score(List.duplicate(%{outcome: :win}, 50))
    assert p == 1.0 and high == 1.0 and low > 0.9 and low < 1.0

    {p, low, high} =
      Match.score([%{outcome: :win}, %{outcome: :loss}, %{outcome: :draw}, %{outcome: :draw}])

    assert p == 0.5 and low < 0.5 and high > 0.5
  end
end
