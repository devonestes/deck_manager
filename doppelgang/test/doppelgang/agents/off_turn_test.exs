defmodule Doppelgang.Agents.OffTurnTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.Agents.{Consider, Rules}
  alias Doppelgang.State

  @deck Enum.flat_map(1..20, fn _ -> ["Forest", "Grizzly Bears"] end)
  # (The decklists an agent is given hold what a position adds to the table.)
  @with_wolf ["Ambush Wolf", "Forest", "Forest", "Forest" | @deck]
  @with_sailor ["Spectral Sailor", "Island" | @deck]
  @with_bears ["Grizzly Bears" | @deck]

  # A value model that reads one input only.
  defp only(name, weight) do
    i = Enum.find_index(Doppelgang.Value.names(), &(&1 == name))
    %{columns: [i], mean: [0.0], sd: [1.0], weights: [0.0, weight]}
  end

  defp config(me, mine, theirs, opts) do
    Rules.init(
      me,
      [deck: mine, opponent_deck: theirs, learn: true, play_horizon: :their_turn] ++ opts
    )
  end

  # The end of the opponent's third turn: they are at 8 life with no creature, and a 4/2 with flash is in hand
  # with the mana for it.
  defp their_end_step do
    {s, first, second} = start([@deck, @deck])
    s = pass_until(s, at(3, :main1))
    s = lands(s, second, "Forest", 3)
    {wolf, s} = give(s, second, "Ambush Wolf")
    s = State.update_player(s, first, &%{&1 | life: 8})

    s =
      pass_until(
        s,
        &(&1.turn == 3 and &1.step == :end and &1.stack == [] and decision(&1).player == second)
      )

    {s, second, wolf}
  end

  test "a play in the opponent's turn is judged after its own next turn, where what it gains shows" do
    {s, me, wolf} = their_end_step()
    view = Doppelgang.view(s, me)
    lists = [[:pass], [{:cast, wolf}]]
    model = only("their life <= 5", 1.0)

    # Cast now, the creature attacks next turn and they fall to 4: none of that is seen at the end of the step.
    [{[:pass], held}, {_, cast}] =
      Consider.score(
        view,
        config(me, @with_wolf, @deck, consider_model: model),
        lists,
        :their_turn
      )

    assert cast > held + 0.1

    [{[:pass], held}, {_, cast}] =
      Consider.score(
        view,
        config(me, @with_wolf, @deck, consider_model: model, off_turn_horizon: :step),
        lists,
        :their_turn
      )

    assert_in_delta cast, held, 0.001
  end

  test "the opponent's attack is a moment to act once attackers are declared, its own attack is not" do
    steps = Rules.init(0, []).consider_steps
    theirs = %{stack: [], step: :declare_attackers, active: 1, player: 0}
    assert Consider.window?(theirs, steps)
    refute Consider.window?(%{theirs | active: 0}, steps)
    refute Consider.window?(%{theirs | stack: [:something]}, steps)
    assert Consider.window?(%{theirs | step: :declare_blockers, active: 0}, steps)
    refute Consider.window?(theirs, [:main1, :declare_blockers, :main2, :end])
  end

  # Their 2/2 attacks a player at 2 life who holds a 1/1 with flash and the Island for it: the rules' ambush
  # wants a creature that kills and lives, and blocks are declared next.
  defp attacked do
    {s, first, second} = start([@deck, @deck])
    s = pass_until(s, at(3, :main1))
    {bears, s} = put(s, first, "Grizzly Bears")
    s = lands(s, second, "Island", 1)
    {sailor, s} = give(s, second, "Spectral Sailor")
    s = State.update_player(s, second, &%{&1 | life: 2})
    s = pass_until(s, &(&1.turn == 3 and decision(&1).kind == :attack))
    s = s |> act!({:attack, bears}) |> act!(:done)
    s = pass_until(s, &(decision(&1).player == second))
    assert s.step == :declare_attackers and decision(s).kind == :priority
    {s, second, sailor}
  end

  test "a creature with flash comes in before blocks when the lookahead sees the block it makes" do
    {s, me, sailor} = attacked()
    model = only("my life", 1.0)
    config = &config(me, @with_sailor, @with_bears, &1)
    choose = fn opts -> Rules.choose(Doppelgang.view(s, me), decision(s), config.(opts)) end

    assert {{:cast, ^sailor}, _} = choose.(consider_model: model)

    # No moment is closed: one that isn't named among the steps only has fewer plays looked into.
    steps = [:main1, :declare_blockers, :main2, :end]
    assert {{:cast, ^sailor}, _} = choose.(consider_model: model, consider_steps: steps)
  end

  test "a course that ends the game while it is imagined is won or lost, whatever the network sees" do
    {s, me, sailor} = attacked()
    view = Doppelgang.view(s, me)
    lists = [[:pass], [{:cast, sailor}]]
    # A model blind to the player's own life: dead or alive look alike to it.
    blind = only("their life <= 5", 1.0)
    config = &config(me, @with_sailor, @with_bears, [consider_model: blind] ++ &1)

    assert [{[:pass], +0.0}, {_, 0.5}] = Consider.score(view, config.([]), lists, :their_turn)

    assert [{[:pass], 0.5}, {_, 0.5}] =
             Consider.score(view, config.(ended: :network), lists, :their_turn)

    assert {{:cast, ^sailor}, _} = Rules.choose(view, decision(s), config.([]))
    assert {:pass, _} = Rules.choose(view, decision(s), config.(ended: :network))
  end
end
