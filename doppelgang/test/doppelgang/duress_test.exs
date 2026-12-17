defmodule Doppelgang.DuressTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, Object, State}

  # Unshuffled: the opening hand is the top seven cards.
  @hand [
    "Swamp",
    "Duress",
    "Duress",
    "Counterspell",
    "Lightning Bolt",
    "Savannah Lions",
    "Plains"
  ]
  @deck @hand ++ List.duplicate("Swamp", 53)
  @creatures_and_lands [
    "Swamp",
    "Plains",
    "Savannah Lions",
    "Grizzly Bears",
    "Forest",
    "Island",
    "Island"
  ]
  @dull @creatures_and_lands ++ List.duplicate("Swamp", 53)

  defp act!(s, action) do
    {:ok, s} = Doppelgang.act(s, action)
    s
  end

  defp decision(s), do: Doppelgang.decision(s)
  defp options(s), do: decision(s).options

  # `first` goes to whoever plays first, `second` to the other player.
  defp started([first, second]) do
    %{pending: {:play_or_draw, p}} = Doppelgang.new([first, second], seed: 1, shuffle: false)
    decks = if p == 0, do: [first, second], else: [second, first]
    Doppelgang.new(decks, seed: 1, shuffle: false) |> act!(:play) |> act!(:keep) |> act!(:keep)
  end

  defp pass_until(s, stop?) do
    cond do
      stop?.(s) -> s
      decision(s).kind in [:attack, :block] -> pass_until(act!(s, :done), stop?)
      decision(s).kind == :discard -> pass_until(act!(s, hd(options(s))), stop?)
      true -> pass_until(act!(s, :pass), stop?)
    end
  end

  defp at(turn, step), do: &(&1.turn == turn and &1.step == step and &1.priority != nil)

  defp card(s, p, name),
    do: s |> State.hand(p) |> Enum.find(&(&1.card.name == name)) |> Map.fetch!(:id)

  defp put!(s, p, name) do
    object = %Object{id: s.next_id, card: Card.get(name), owner: p, controller: p}
    %{Doppelgang.State.put_battlefield(s, s.battlefield ++ [object]) | next_id: s.next_id + 1}
  end

  # The starting player's first main phase with a Swamp in play, Duress cast at the opponent.
  defp duress(decks) do
    s = started(decks)
    [first, second] = s.order
    s = s |> put!(first, "Swamp") |> pass_until(at(1, :main1))
    s = act!(s, {:cast, card(s, first, "Duress")})
    {s, first, second}
  end

  # Takes the only target, pays, and lets Duress resolve.
  defp pay_and_resolve(s) do
    s |> act!(hd(options(s))) |> pay() |> act!(:pass) |> act!(:pass)
  end

  defp pay(s) do
    case decision(s) do
      %{kind: :pay, options: options} ->
        pay(act!(s, Enum.find(options, &match?({:pay, _}, &1)) || hd(options)))

      _ ->
        s
    end
  end

  test "Duress is a sorcery: only in your own main phase with the stack empty" do
    s = started([@deck, @deck])
    [first, second] = s.order
    s = s |> put!(first, "Swamp") |> put!(second, "Swamp")
    assert s.step == :upkeep
    refute {:cast, card(s, first, "Duress")} in options(s)

    s = pass_until(s, at(1, :main1))
    assert {:cast, card(s, first, "Duress")} in options(s)
    s = act!(s, :pass)
    refute {:cast, card(s, second, "Duress")} in options(s)
  end

  test "Duress can only target an opponent" do
    {s, _first, second} = duress([@deck, @deck])
    assert decision(s).kind == :target
    assert options(s) == [{:target, {:player, second}}]
  end

  test "the opponent reveals their hand and the caster picks a noncreature, nonland card" do
    {s, first, second} = duress([@deck, @deck])
    s = pay_and_resolve(s)

    assert {:reveal, second, Enum.sort(@hand)} in Doppelgang.events(s)
    d = decision(s)
    assert d.kind == :choose_from_hand and d.player == first
    assert d.context.player == second
    assert length(d.context.revealed) == 7

    names = for {:choose, id} <- d.options, do: name_in_hand(s, second, id)
    assert Enum.sort(names) == ["Counterspell", "Duress", "Duress", "Lightning Bolt"]

    # Still resolving: Duress is on the stack and nobody has priority.
    assert [%{card: %{name: "Duress"}}] = s.stack
    assert s.priority == nil

    counter = card(s, second, "Counterspell")
    s = act!(s, {:choose, counter})
    assert Enum.any?(Doppelgang.events(s), &match?({:discard, ^second, "Counterspell", _}, &1))
    assert length(State.hand(s, second)) == 6
    assert s.stack == []
    assert Enum.any?(State.player(s, first).graveyard, &(&1.card.name == "Duress"))
    assert s.priority == first
  end

  test "with nothing to take, Duress just reveals the hand" do
    {s, first, second} = duress([@deck, @dull])
    s = pay_and_resolve(s)

    assert {:reveal, second, Enum.sort(@creatures_and_lands)} in Doppelgang.events(s)
    assert decision(s).kind == :priority and s.priority == first
    assert length(State.hand(s, second)) == 7
  end

  test "the revealed hand reaches the other player only through the log" do
    {s, first, second} = duress([@deck, @deck])
    s = pay_and_resolve(s)
    view = Doppelgang.view(s, first)
    assert view.players[second].hand == 7
    refute Map.has_key?(view.players[second], :cards)
    assert {:reveal, second, Enum.sort(@hand)} in view.events
  end

  defp name_in_hand(s, p, id),
    do: s |> State.hand(p) |> Enum.find(&(&1.id == id)) |> then(& &1.card.name)
end
