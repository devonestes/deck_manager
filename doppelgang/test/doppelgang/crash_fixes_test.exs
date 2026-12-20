defmodule Doppelgang.CrashFixesTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Object, Resolution, State}
  alias Doppelgang.Agents.Learn

  describe "a game that would last forever" do
    test "mandatory triggers feeding each other while only passing end in a draw" do
      {s, first, second} = start()
      {_, s} = put(s, first, "Marauding Blight-Priest")
      {_, s} = put(s, first, "Bloodthirsty Conqueror")
      # The opponent can't lose, so the loss of life never ends it.
      {_, s} = put(s, second, "Herald of Eternal Dawn")
      s = Doppelgang.Events.apply(s, {:gain_life, first, 1})

      result = pass_until_over(s, 0)

      assert %{winner: nil, loop: true} = result
    end

    test "a player acting resets the count, so a long chain with choices isn't a loop" do
      {s, _first, _second} = start()
      s = %{s | loop_resolutions: 1_999}
      {:ok, s} = Doppelgang.act(s, :pass)
      assert s.loop_resolutions == 1_999
      s = %{s | loop_resolutions: 1_999}
      acted = Enum.find(options(s), &(&1 != :pass))

      if acted do
        {:ok, s} = Doppelgang.act(s, acted)
        assert s.loop_resolutions == 0
      end
    end

    defp pass_until_over(s, n) when n < 20_000 do
      case Doppelgang.decision(s) do
        nil ->
          Doppelgang.result(s)

        _ ->
          {:ok, s} = Doppelgang.act(s, :pass)
          pass_until_over(s, n + 1)
      end
    end
  end

  test "a card that was cast with a reduction and comes back is a fresh spell" do
    {s, first, _} = start(List.duplicate(List.duplicate("Luminous Rebuke", 60), 2))
    [object | _] = State.player(s, first).library
    stale = %Object{object | target_reduced: true}

    s =
      State.update_player(s, first, fn p ->
        %{p | library: [stale | tl(p.library)]}
      end)

    {moved, _s} = State.move(s, first, :library, stale.id, :hand)
    refute moved.target_reduced
  end

  describe "arranging many cards" do
    test "the orders of ten cards put on the bottom are bounded, not ten factorial" do
      {s, first, _} = start()

      names =
        [
          "Plains",
          "Island",
          "Swamp",
          "Mountain",
          "Forest",
          "Grizzly Bears",
          "Lightning Bolt",
          "Giant Growth",
          "Luminous Rebuke",
          "Marauding Blight-Priest"
        ]

      library =
        for {o, name} <- Enum.zip(State.player(s, first).library, names),
            do: %Object{o | card: Card.get(name)}

      ids = Enum.map(library, & &1.id)

      s =
        State.update_player(s, first, fn p ->
          %{p | library: library ++ Enum.drop(p.library, 10)}
        end)

      s = %{s | pending: {:resolving, 0, {:order_bottom, first, ids}, []}}
      decision = Resolution.decision(s)

      assert decision.kind == :order_bottom
      assert length(decision.options) == 120
      assert decision.options |> Enum.uniq() |> length() == 120
    end

    test "scrying many cards lists some arrangements and accepts any" do
      {s, first, _} = start()
      s = %{s | pending: {:resolving, 0, {:scry, first, 9}, []}}
      decision = Resolution.decision(s)
      assert length(decision.options) < 2_000
      ids = Enum.map(decision.context.cards, & &1.id)
      assert Resolution.arranged?(decision.context.cards, Enum.reverse(ids), [])
      assert Resolution.arranged?(decision.context.cards, Enum.take(ids, 3), Enum.drop(ids, 3))
      refute Resolution.arranged?(decision.context.cards, Enum.take(ids, 3), Enum.drop(ids, 4))
    end
  end

  test "a position with more permanents than consider_max_permanents isn't imagined" do
    {s, first, _} = start()
    {_, s} = put(s, first, "Plains")
    view = Doppelgang.view(s, first)

    config = Doppelgang.Agents.Rules.init(first, consider_max_permanents: 0)
    assert Doppelgang.Agents.Consider.score(view, config, [[:pass]]) == [{[:pass], nil}]
    assert Doppelgang.Agents.Rules.init(first, []).consider_max_permanents == 30
  end

  describe "the student's adjustment of scored options" do
    test "options are left as they are when the model has no student for the piece" do
      scored = [{:a, 0.4}, {:b, 0.6}]
      view = %{}
      config = %{student_weight: 0.3, consider_model: %{kind: :mlp, student: %{}}}

      assert Learn.student_adjusted(scored, view, :a, config, :target) == scored

      config = %{student_weight: 0.3, consider_model: %{kind: :mlp}}
      assert Learn.student_adjusted(scored, view, :a, config, :target) == scored
    end
  end

  describe "a state saved by an older engine" do
    test "gets the fields added since, in the state and in what it holds" do
      {s, first, _} = start()
      player = State.player(s, first)
      [object | rest] = player.library
      old_card = Map.delete(object.card, :top_revealed)
      old_object = Map.put(%Object{object | card: nil}, :card, old_card)

      old =
        s
        |> State.update_player(first, &%{&1 | library: [old_object | rest]})
        |> Map.delete(:loop_resolutions)

      assert_raise KeyError, fn -> hd(State.player(old, first).library).card.top_revealed end

      upgraded = State.upgrade(old)

      assert %State{loop_resolutions: 0} = upgraded
      assert %Card{top_revealed: false} = hd(State.player(upgraded, first).library).card
      assert upgraded.rng == s.rng
      assert Doppelgang.decision(upgraded) == Doppelgang.decision(s)
    end
  end
end
