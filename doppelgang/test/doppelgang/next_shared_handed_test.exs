defmodule Doppelgang.NextSharedHandedTest do
  # Damage divided on a spell with other targets besides, and an Equipment attached for a turn.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table
  import Doppelgang.CardAudit, only: [buried: 2]

  alias Doppelgang.State

  test "Magma Opus: 4 damage divided, two permanents tapped, an Elemental and two cards" do
    {s, a, b} = table()
    s = lands(s, a, "Island", 4)
    s = lands(s, a, "Mountain", 4)
    {[bears, vanguard], s} = put_all(s, b, ["Grizzly Bears", "Elite Vanguard"])
    {opus, s} = give(s, a, "Magma Opus")
    cards = length(State.hand(s, a))
    # The two permanents to tap first, then those the damage is divided among: a creature can
    # be both.
    s =
      [{:permanent, vanguard}, {:permanent, bears}, {:permanent, bears}, {:player, b}]
      |> Enum.reduce(act!(s, {:cast, opus}), &act!(&2, {:target, &1}))
      |> act!(:done)

    assert %{kind: :divide, options: [divide: 1, divide: 2, divide: 3]} = decision(s)
    s = s |> act!({:divide, 3}) |> pay() |> finish()
    refute on_battlefield?(s, bears)
    assert life(s, b) == 19
    assert State.permanent(s, vanguard).tapped
    # (Named by its size too, if another card's Elemental came first.)
    assert [%{card: %{power: 4, toughness: 4}}] =
             for(o <- s.battlefield, o.token, o.controller == a, do: o)

    assert length(State.hand(s, a)) == cards - 1 + 2
  end

  test "Magma Opus: the damage to an illegal target is lost, the rest is done" do
    {s, a, b} = table()
    s = lands(s, a, "Island", 4)
    s = lands(s, a, "Mountain", 4)
    {[bears, vanguard], s} = put_all(s, b, ["Grizzly Bears", "Elite Vanguard"])
    {opus, s} = give(s, a, "Magma Opus")

    s =
      [{:permanent, vanguard}, {:permanent, bears}, {:permanent, bears}, {:player, b}]
      |> Enum.reduce(act!(s, {:cast, opus}), &act!(&2, {:target, &1}))
      |> act!(:done)
      |> act!({:divide, 2})
      |> pay()

    s = s |> buried(bears) |> finish()
    assert life(s, b) == 18
    assert State.permanent(s, vanguard).tapped
  end

  test "Unexpected Request: the Equipment chosen is attached, and unattached at the end step" do
    {s, a, b} = table()
    s = lands(s, a, "Mountain", 3)
    {bears, s} = put(s, b, "Grizzly Bears")
    {axe, s} = put(s, a, "Bonesplitter")
    {request, s} = give(s, a, "Unexpected Request")

    s =
      s
      |> cast(request, [{:permanent, bears}])
      |> finish(fn
        %{kind: :may} -> :yes
        d -> hd(d.options)
      end)

    assert State.permanent(s, bears).controller == a
    assert State.permanent(s, axe).attached_to == bears
    assert has?(s, bears, :haste)
    s = s |> pass_until(at(1, :end)) |> finish()
    assert State.permanent(s, axe).attached_to == nil
    assert on_battlefield?(s, axe)
  end

  # Whole games with them: nothing they ask stops a random player or the rules agent.
  for {agent, n} <- [{Doppelgang.Agents.Random, 30}, {Doppelgang.Agents.Rules, 3}] do
    test "games with Magma Opus and Unexpected Request, #{inspect(agent)}" do
      spells =
        for name <- ["Magma Opus", "Unexpected Request", "Bonesplitter"], _ <- 1..6, do: name

      creatures = List.duplicate("Grizzly Bears", 8)
      lands = for land <- ~w(Island Mountain Forest), _ <- 1..8, do: land
      deck = spells ++ creatures ++ lands

      for seed <- 1..unquote(n) do
        agents = [{unquote(agent), seed: seed}, {unquote(agent), seed: seed + 100}]
        assert %{result: %{winner: _}} = Doppelgang.Game.play([deck, deck], agents, seed: seed)
      end
    end
  end
end
