defmodule Doppelgang.CounterspellTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Decision, State}

  # Unshuffled: the opening hand is the top seven cards, the rest Islands.
  @hand [
    "Island",
    "Island",
    "Mountain",
    "Lightning Bolt",
    "Counterspell",
    "Counterspell",
    "Lightning Bolt"
  ]
  @deck @hand ++ List.duplicate("Island", 53)

  defp act!(s, action) do
    {:ok, s} = Doppelgang.act(s, action)
    s
  end

  defp options(s), do: Doppelgang.decision(s).options

  defp find(cards, name), do: Enum.find(cards, &(&1.card.name == name))

  # Test setup only: puts a land straight onto the battlefield, skipping land drops.
  defp put_land(s, p, name, from \\ :hand) do
    zone = s |> State.player(p) |> Map.fetch!(from)
    {_, s} = State.move(s, p, from, find(zone, name).id, :battlefield)
    s
  end

  # The starting player's first main phase, with no lands out yet.
  defp main_phase do
    s = Doppelgang.new([@deck, @deck], seed: 1, shuffle: false)
    s = s |> act!(:play) |> act!(:keep) |> act!(:keep)
    pass_until_main(s)
  end

  defp pass_until_main(%State{step: :main1} = s), do: s
  defp pass_until_main(s), do: s |> act!(:pass) |> pass_until_main()

  # The same, with Island, Island and Mountain out for both players.
  defp ready do
    s = main_phase()

    Enum.reduce(s.order, s, fn p, s ->
      s |> put_land(p, "Island") |> put_land(p, "Island") |> put_land(p, "Mountain")
    end)
  end

  # Casts `name` from `caster`'s hand at `target`, paying by tapping untapped lands.
  defp cast(s, caster, name, target) do
    s = s |> act!({:cast, find(State.hand(s, caster), name).id}) |> act!({:target, target})
    pay(s)
  end

  defp pay(s) do
    case Doppelgang.decision(s) do
      %Decision{kind: :pay, options: options} ->
        action = Enum.find(options, &match?({:pay, _}, &1)) || pay_with_land(s, options)
        pay(act!(s, action))

      _ ->
        s
    end
  end

  # Taps a land of the colour still owed.
  defp pay_with_land(s, options) do
    {:casting, _, _, [], [colour | _]} = s.pending
    land = %{U: "Island", R: "Mountain"}[colour]
    Enum.find(options, fn {:activate, id, _} -> State.permanent(s, id).card.name == land end)
  end

  # Counterspells the player with priority could cast now.
  defp counters(s) do
    names = Map.new(State.hand(s, s.priority), &{&1.id, &1.card.name})
    for {:cast, id} <- options(s), names[id] == "Counterspell", do: id
  end

  defp bolt_at_second do
    s = ready()
    [first, second] = s.order
    s = cast(s, first, "Lightning Bolt", {:player, second}) |> act!(:pass)
    {s, first, second}
  end

  test "an Island taps for U" do
    s = ready()
    [first, _] = s.order
    island = Enum.find(s.battlefield, &(&1.controller == first and &1.card.name == "Island"))
    assert State.player(act!(s, {:activate, island.id, 0}), first).mana == %{U: 1}
  end

  test "Counterspell can't be cast with nothing on the stack" do
    assert counters(ready()) == []
  end

  test "Counterspell needs UU: one Island isn't enough" do
    s = main_phase()
    [first, second] = s.order

    s =
      s
      |> put_land(first, "Mountain")
      |> put_land(second, "Island")
      |> put_land(second, "Mountain")

    s = cast(s, first, "Lightning Bolt", {:player, second}) |> act!(:pass)
    assert s.priority == second
    assert counters(s) == []
  end

  test "Counterspell targets a spell on the stack, never itself" do
    {s, _first, second} = bolt_at_second()
    [bolt] = s.stack
    assert s.priority == second
    [counter | _] = counters(s)
    s = act!(s, {:cast, counter})
    assert %Decision{kind: :target, options: [{:target, {:spell, id}}]} = Doppelgang.decision(s)
    assert id == bolt.id
  end

  test "a countered Bolt goes to the graveyard without dealing damage" do
    {s, first, second} = bolt_at_second()
    [bolt] = s.stack
    s = cast(s, second, "Counterspell", {:spell, bolt.id})
    assert length(s.stack) == 2
    s = s |> act!(:pass) |> act!(:pass)

    assert s.stack == []
    assert State.player(s, second).life == 20
    assert [%{card: %{name: "Lightning Bolt"}}] = State.player(s, first).graveyard
    assert [%{card: %{name: "Counterspell"}}] = State.player(s, second).graveyard
    assert {s.step, s.priority} == {:main1, first}
  end

  test "countering the Counterspell lets the Bolt resolve" do
    {s, first, second} = bolt_at_second()
    [bolt] = s.stack
    s = cast(s, second, "Counterspell", {:spell, bolt.id}) |> act!(:pass)
    [their_counter, _bolt] = s.stack
    s = cast(s, first, "Counterspell", {:spell, their_counter.id})
    s = Enum.reduce(1..6, s, fn _, s -> act!(s, :pass) end)

    assert s.stack == []
    assert State.player(s, second).life == 17

    assert [{:counter, "Counterspell", "Counterspell", _}, {:damage, "Lightning Bolt", _, 3}] =
             Enum.filter(Doppelgang.events(s), &(elem(&1, 0) in [:counter, :damage]))
  end

  test "a second Counterspell at the same Bolt doesn't resolve once the Bolt is gone" do
    {s, first, second} = bolt_at_second()
    s = s |> put_land(second, "Island", :library) |> put_land(second, "Island", :library)
    [bolt] = s.stack
    s = cast(s, second, "Counterspell", {:spell, bolt.id})
    s = cast(s, second, "Counterspell", {:spell, bolt.id})
    s = Enum.reduce(1..4, s, fn _, s -> act!(s, :pass) end)

    assert s.stack == []
    assert State.player(s, second).life == 20

    assert [{:fizzle, "Counterspell", _}] =
             for(e <- Doppelgang.events(s), elem(e, 0) == :fizzle, do: e)

    assert length(State.player(s, second).graveyard) == 2
    assert [%{card: %{name: "Lightning Bolt"}}] = State.player(s, first).graveyard
  end

  test "random games with the Bolt and Counterspell deck finish and keep every card" do
    deck =
      List.duplicate("Island", 12) ++
        List.duplicate("Mountain", 10) ++
        List.duplicate("Counterspell", 19) ++ List.duplicate("Lightning Bolt", 19)

    events =
      for seed <- 1..30, reduce: [] do
        events ->
          agents = [
            {Doppelgang.Agents.Random, seed: seed},
            {Doppelgang.Agents.Random, seed: seed + 100}
          ]

          %{result: %{winner: _}, state: s} =
            Doppelgang.Game.play([deck, deck], agents, seed: seed)

          for p <- [0, 1] do
            player = State.player(s, p)
            elsewhere = Enum.count(s.battlefield ++ s.stack, &(&1.owner == p))

            assert elsewhere + length(player.library) + length(player.hand) +
                     length(player.graveyard) == 60
          end

          events ++ Doppelgang.events(s)
      end

    assert Enum.any?(events, &match?({:counter, _, _, _}, &1))
  end
end
