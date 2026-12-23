defmodule Doppelgang.DiscoveryTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Discovery, Trophy}

  @moduletag :tmp_dir

  @tag :slow
  test "finds trophy and low decks of a cube by self-play", %{tmp_dir: dir} do
    d = Discovery.decks(:on_a_stick, pods: 2, rounds: 2, share: 0.25, workers: 2, agent: [])

    all = d.trophy.train ++ d.trophy.eval ++ d.low.train ++ d.low.eval
    assert length(d.trophy.train ++ d.trophy.eval) == 4
    assert length(d.low.train ++ d.low.eval) == 4
    assert Enum.all?(all, &(length(&1.cards) == 40 and &1.games == 4))

    best = d.trophy.train ++ d.trophy.eval
    worst = d.low.train ++ d.low.eval
    assert Enum.min(Enum.map(best, & &1.wins)) >= Enum.max(Enum.map(worst, & &1.wins))

    assert Enum.sort(Enum.map(all, & &1.id)) == Enum.uniq(Enum.sort(Enum.map(all, & &1.id)))

    # Trophy.decks/2 falls back on discovery for an environment without 17lands data, and
    # caches it.
    opts = [dir: dir, discovered_dir: dir, pods: 1, rounds: 1, share: 0.25, workers: 2, agent: []]
    found = Trophy.decks("on_a_stick", opts)
    assert File.exists?(Path.join(dir, "on_a_stick_trophy.etf"))
    assert Trophy.decks("on_a_stick", opts) == found
  end

  @tag :slow
  test "a bare cached trophy file is not used without human data", %{tmp_dir: dir} do
    stale = %{trophy: %{train: [], eval: []}, low: %{train: [], eval: []}}
    File.write!(Path.join(dir, "on_a_stick_trophy.etf"), :erlang.term_to_binary(stale))

    found =
      Trophy.decks("on_a_stick",
        dir: dir,
        discovered_dir: Path.join(dir, "found"),
        pods: 1,
        rounds: 1,
        share: 0.25,
        workers: 2,
        agent: []
      )

    assert found != stale
    assert length(found.trophy.eval) >= 2
  end
end
