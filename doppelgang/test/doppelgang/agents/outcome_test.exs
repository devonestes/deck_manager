defmodule Doppelgang.Agents.OutcomeTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Game, State}
  alias Doppelgang.Agents.{Outcome, Rules}

  # Two decks of lands and creatures too dear to be cast, so that what is on the table and in hand decides.
  @deck List.duplicate("Forest", 17) ++ List.duplicate("Colossal Dreadmaw", 23)

  # `first`'s turn 3, its first main phase: the cards of `mine` and `theirs` in play, `hand` in its hand beside `lands`
  # lands of `kind`, no land to play. Returns `{state, me, them, ids in play, ids in hand, decks}`.
  defp table(mine, theirs, hand, {kind, n}) do
    {s, me, them} = start([@deck, @deck])
    s = pass_until(s, at(3, :main1))

    s =
      State.update_player(
        s,
        me,
        &%{&1 | hand: [], library: &1.library ++ &1.hand, lands_played: 1}
      )

    s = lands(s, me, kind, n)
    {a, s} = Enum.map_reduce(mine, s, &put(&2, me, &1))
    {b, s} = Enum.map_reduce(theirs, s, &put(&2, them, &1))
    {held, s} = Enum.map_reduce(hand, s, &give(&2, me, &1))

    decks = %{
      me => @deck ++ List.duplicate(kind, n) ++ mine ++ hand,
      them => @deck ++ theirs
    }

    {s, me, them, a ++ b, held, decks}
  end

  # Both sides play by the rules, what is left of the turn (`until`: the turn after this one's start, by default).
  defp play(s, decks, opts \\ [], over \\ nil) do
    over = over || (&(&1.turn != s.turn))

    seats =
      Map.new(s.order, fn p ->
        other = Enum.find(s.order, &(&1 != p))
        o = [deck: decks[p], opponent_deck: decks[other], consider: false] ++ opts
        {p, {Rules, Rules.init(p, o)}}
      end)

    Game.run(s, seats, until: over, max_decisions: 2_000).state
  end

  # On through the opponent's turn: what can be cast at any time waits for its end.
  defp play_two(s, decks, opts \\ []), do: play(s, decks, opts, &(&1.turn > s.turn + 1))

  defp cast?(s, p, name), do: name in graveyard(s, p)

  test "one creature's power is turned on another: the pair that kills the best it can, together" do
    # (The first of each side would be the wrong pair.)
    {s, me, _, [_, _, small, angel], _, decks} =
      table(
        ["Llanowar Elves", "Colossal Dreadmaw"],
        ["Grizzly Bears", "Serra Angel"],
        ["Bite Down"],
        {"Forest", 2}
      )

    s = play_two(s, decks)
    assert cast?(s, me, "Bite Down")
    refute on_battlefield?(s, angel)
    assert on_battlefield?(s, small)
  end

  test "nothing to gain: the card stays in hand" do
    {s, me, _, _, _, decks} =
      table(["Llanowar Elves"], ["Serra Angel"], ["Bite Down"], {"Forest", 2})

    refute s |> play_two(decks) |> cast?(me, "Bite Down")

    # A sweeper that would cost it more than them.
    {s, me, _, _, _, decks} =
      table(
        ["Colossal Dreadmaw", "Colossal Dreadmaw"],
        ["Grizzly Bears"],
        ["Day of Judgment"],
        {"Plains", 4}
      )

    refute s |> play(decks) |> cast?(me, "Day of Judgment")
  end

  test "a sweeper is cast when it is behind on the table" do
    {s, me, _, ids, _, decks} =
      table(
        ["Llanowar Elves"],
        ["Serra Angel", "Colossal Dreadmaw"],
        ["Day of Judgment"],
        {"Plains", 4}
      )

    s = play(s, decks)
    assert cast?(s, me, "Day of Judgment")
    refute Enum.any?(ids, &on_battlefield?(s, &1))
  end

  test "a land from the library with mana nothing else needs, but a creature comes first" do
    {s, me, _, _, _, decks} = table([], [], ["Grow from the Ashes"], {"Forest", 3})
    s = play(s, decks)
    assert cast?(s, me, "Grow from the Ashes")

    assert Enum.count(s.battlefield, &(&1.controller == me and Card.land?(&1.card))) ==
             4 + own_lands(s, me, 3)

    {s, me, _, _, [_, bears], decks} =
      table([], [], ["Grow from the Ashes", "Gnarlid Colony"], {"Forest", 3})

    s = play(s, decks)
    assert is_integer(bears) and Enum.any?(s.battlefield, &(&1.card.name == "Gnarlid Colony"))
    refute cast?(s, me, "Grow from the Ashes")
  end

  # The lands the turns before the table was set left in play, beside the `n` put there.
  defp own_lands(s, me, n),
    do: Enum.count(s.battlefield, &(&1.controller == me and Card.land?(&1.card))) - n - 1

  test "of a spell's modes the one that leaves it best off" do
    {s, me, _, [_, bears], _, decks} =
      table(["Colossal Dreadmaw"], ["Grizzly Bears"], ["Bushwhack"], {"Forest", 1})

    s = play(s, decks)
    assert cast?(s, me, "Bushwhack")
    refute on_battlefield?(s, bears)

    {s, me, _, _, _, decks} = table([], ["Serra Angel"], ["Bushwhack"], {"Forest", 1})
    s = play(s, decks)
    assert cast?(s, me, "Bushwhack")
    assert Enum.count(State.player(s, me).hand, &Card.land?(&1.card)) == 1
  end

  test "what is only good for the attack is cast before it" do
    # Their only blocker taken for the turn: it attacks beside ours, nothing blocks, and that is the game.
    {s, me, them, _, _, decks} =
      table(
        ["Colossal Dreadmaw"],
        ["Colossal Dreadmaw"],
        ["Involuntary Employment"],
        {"Mountain", 4}
      )

    s =
      s
      |> State.update_player(them, &%{&1 | life: 12})
      |> play(decks, [], &(&1.turn != s.turn or &1.result != nil))

    assert cast?(s, me, "Involuntary Employment")
    assert %{winner: ^me} = Doppelgang.result(s)
  end

  test "without it such cards are never cast" do
    {s, me, _, _, _, decks} =
      table(["Colossal Dreadmaw"], ["Serra Angel"], ["Bite Down"], {"Forest", 2})

    refute s |> play_two(decks, outcome: false) |> cast?(me, "Bite Down")
  end

  test "a won game is worth more than anything on the table, and both sides' holdings cancel out" do
    {s, me, them, _, _, _} =
      table(["Colossal Dreadmaw"], ["Serra Angel", "Serra Angel"], [], {"Forest", 1})

    assert_in_delta Outcome.material(s, me), -Outcome.material(s, them), 1.0e-6
    won = %{s | result: %{winner: me, reason: :life}}
    assert Outcome.material(won, me) > 500 and Outcome.material(won, them) < -500
  end
end
