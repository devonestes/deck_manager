defmodule Doppelgang.CreaturesTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, Object, State}

  # Unshuffled: the opening hand is the top seven cards.
  @hand [
    "Plains",
    "Forest",
    "Forest",
    "Savannah Lions",
    "Grizzly Bears",
    "Lightning Bolt",
    "Mountain"
  ]
  @deck @hand ++ List.duplicate("Plains", 53)

  defp act!(s, action) do
    {:ok, s} = Doppelgang.act(s, action)
    s
  end

  defp decision(s), do: Doppelgang.decision(s)
  defp options(s), do: decision(s).options

  # Both keep; the state at the starting player's first upkeep.
  defp started do
    Doppelgang.new([@deck, @deck], seed: 1, shuffle: false)
    |> act!(:play)
    |> act!(:keep)
    |> act!(:keep)
  end

  # Passes priority (declaring no attackers or blockers, discarding the first card at
  # hand size) until `stop?`.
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

  defp casts(s), do: for({:cast, id} <- options(s), do: id)

  # Puts a permanent straight onto the battlefield, as if it had been there a while.
  defp put(s, p, name, attrs \\ []) do
    object =
      struct!(Object, [id: s.next_id, card: Card.get(name), owner: p, controller: p] ++ attrs)

    {object.id,
     %{Doppelgang.State.put_battlefield(s, s.battlefield ++ [object]) | next_id: s.next_id + 1}}
  end

  defp put!(s, p, name, attrs \\ []), do: s |> put(p, name, attrs) |> elem(1)

  # Casts a spell from hand, choosing `targets` and paying by tapping lands in order.
  defp cast(s, name, targets \\ []) do
    p = s.priority
    s = act!(s, {:cast, card(s, p, name)})
    s = Enum.reduce(targets, s, &act!(&2, {:target, &1}))
    pay(s)
  end

  defp pay(s) do
    case decision(s) do
      %{kind: :pay, options: options} ->
        option = Enum.find(options, &match?({:pay, _}, &1)) || hd(options)
        pay(act!(s, option))

      _ ->
        s
    end
  end

  # Both players pass, so the top of the stack resolves.
  defp resolve(s), do: s |> act!(:pass) |> act!(:pass)

  defp on_battlefield?(s, name), do: Enum.any?(s.battlefield, &(&1.card.name == name))

  describe "casting creatures" do
    test "only in a main phase of your own turn, with the stack empty" do
      s = started()
      [first, second] = s.order
      s = s |> put!(first, "Plains") |> put!(second, "Plains")
      lions = card(s, first, "Savannah Lions")

      assert s.step == :upkeep and casts(s) == []
      s = pass_until(s, at(1, :main1))
      assert lions in casts(s)

      # The opponent can't cast theirs on this turn, even with priority and W open.
      s = act!(s, :pass)
      assert s.priority == second
      refute card(s, second, "Savannah Lions") in casts(s)
    end

    test "Grizzly Bears needs {1}{G}: any mana pays the generic part" do
      s = started()
      [first, _] = s.order
      s = s |> put!(first, "Forest") |> pass_until(at(1, :main1))
      refute card(s, first, "Grizzly Bears") in casts(s)

      s = s |> put!(first, "Plains") |> cast("Grizzly Bears") |> resolve()
      assert on_battlefield?(s, "Grizzly Bears")
      assert Enum.all?(for o <- s.battlefield, Card.land?(o.card), do: o.tapped)
    end

    test "a resolved creature spell becomes a permanent with summoning sickness" do
      s = started()
      [first, second] = s.order
      s = s |> put!(first, "Plains") |> pass_until(at(1, :main1)) |> cast("Savannah Lions")
      assert [%{card: %{name: "Savannah Lions"}}] = s.stack

      s = resolve(s)
      lions = Enum.find(s.battlefield, &(&1.card.name == "Savannah Lions"))
      assert lions.controller == first and lions.summoning_sick
      assert s.stack == []

      # It can't attack this turn: no attackers to declare, straight to priority.
      s = pass_until(s, at(1, :declare_attackers))
      assert decision(s).kind == :priority

      # By its controller's next turn it can.
      s = pass_until(s, &(&1.turn == 3 and &1.step == :declare_attackers))
      assert decision(s).kind == :attack
      assert {:attack, lions.id} in options(s)
      assert second != first
    end

    test "Counterspell puts a creature spell into the graveyard instead" do
      s = started()
      [first, second] = s.order

      s =
        s
        |> put!(first, "Plains")
        |> put!(second, "Island")
        |> put!(second, "Island")
        |> pass_until(at(1, :main1))
        |> cast("Savannah Lions")

      [spell] = s.stack
      # Hand the opponent a Counterspell.
      {counter, s} = put(s, second, "Counterspell")
      object = State.permanent(s, counter)
      s = %{s | battlefield: List.delete(s.battlefield, object)}
      s = State.update_player(s, second, &%{&1 | hand: [object | &1.hand]})

      s = act!(s, :pass)
      s = cast(s, "Counterspell", [{:spell, spell.id}]) |> resolve()
      refute on_battlefield?(s, "Savannah Lions")
      assert Enum.any?(State.player(s, first).graveyard, &(&1.card.name == "Savannah Lions"))
    end
  end

  describe "combat" do
    # The starting player's second turn (turn 3) at declare attackers, with `mine` and
    # `theirs` already on the battlefield.
    defp combat(mine, theirs) do
      s = started()
      [first, second] = s.order
      s = Enum.reduce(mine, s, &put!(&2, first, &1))
      s = Enum.reduce(theirs, s, &put!(&2, second, &1))
      s = pass_until(s, &(&1.turn == 3 and &1.step == :declare_attackers))
      {s, first, second}
    end

    defp ids(s, p, name),
      do: for(o <- s.battlefield, o.controller == p, o.card.name == name, do: o.id)

    test "an unblocked attacker taps and deals its power to the defending player" do
      {s, first, second} = combat(["Savannah Lions"], [])
      [lions] = ids(s, first, "Savannah Lions")

      assert options(s) == [{:attack, lions}, :done]
      s = s |> act!({:attack, lions}) |> act!(:done)
      assert State.permanent(s, lions).tapped
      assert s.attackers == [lions]

      # The defender has no creatures, so there are no blocks to declare.
      s = pass_until(s, at(3, :combat_damage))
      assert State.player(s, second).life == 18
    end

    test "declaring no attackers skips blockers and damage" do
      {s, _first, _second} = combat(["Savannah Lions"], ["Grizzly Bears"])
      s = act!(s, :done)
      assert s.attackers == []
      s = pass_until(s, &(&1.step != :declare_attackers))
      assert s.step == :end_of_combat
    end

    test "a blocker and the attacker it blocks deal damage to each other" do
      {s, first, second} = combat(["Grizzly Bears"], ["Savannah Lions"])
      [bears] = ids(s, first, "Grizzly Bears")
      [lions] = ids(s, second, "Savannah Lions")

      s = s |> act!({:attack, bears}) |> act!(:done) |> pass_until(&(&1.pending != nil))
      assert decision(s).player == second
      assert options(s) == [{:block, lions, bears}, :done]
      s = s |> act!({:block, lions, bears}) |> act!(:done)
      assert s.blocks == [{lions, bears}]

      s = pass_until(s, at(3, :combat_damage))
      # Both were dealt lethal damage, so both died; the defender took none.
      refute on_battlefield?(s, "Grizzly Bears") or on_battlefield?(s, "Savannah Lions")
      assert State.player(s, second).life == 20
      assert Enum.any?(State.player(s, first).graveyard, &(&1.card.name == "Grizzly Bears"))
      assert Enum.any?(State.player(s, second).graveyard, &(&1.card.name == "Savannah Lions"))
    end

    test "a tapped creature can't block" do
      {s, first, second} = combat(["Grizzly Bears"], [])
      s = put!(s, second, "Savannah Lions", tapped: true)
      [bears] = ids(s, first, "Grizzly Bears")
      s = s |> act!({:attack, bears}) |> act!(:done)
      assert s.pending == nil and s.priority == first
    end

    test "an attacker blocked by two creatures divides its damage as its controller chooses" do
      {s, first, second} = combat(["Grizzly Bears"], ["Savannah Lions", "Savannah Lions"])
      [bears] = ids(s, first, "Grizzly Bears")
      [a, b] = ids(s, second, "Savannah Lions")

      s =
        s
        |> act!({:attack, bears})
        |> act!(:done)
        |> pass_until(&(&1.pending != nil))
        |> act!({:block, a, bears})
        |> act!({:block, b, bears})
        |> act!(:done)
        |> pass_until(&(&1.pending != nil))

      assert decision(s).kind == :assign_damage and decision(s).player == first

      assert options(s) == [
               {:assign, [{a, 2}, {b, 0}]},
               {:assign, [{a, 1}, {b, 1}]},
               {:assign, [{a, 0}, {b, 2}]}
             ]

      s = act!(s, {:assign, [{a, 1}, {b, 1}]})
      refute on_battlefield?(s, "Grizzly Bears") or on_battlefield?(s, "Savannah Lions")
    end

    test "an attacker whose blocker has left stays blocked and deals no damage" do
      {s, first, second} = combat(["Grizzly Bears"], ["Savannah Lions"])
      [bears] = ids(s, first, "Grizzly Bears")
      [lions] = ids(s, second, "Savannah Lions")

      s =
        s
        |> act!({:attack, bears})
        |> act!(:done)
        |> pass_until(&(&1.pending != nil))
        |> act!({:block, lions, bears})
        |> act!(:done)

      s = %{s | battlefield: Enum.reject(s.battlefield, &(&1.id == lions))}
      s = pass_until(s, at(3, :combat_damage))
      assert State.player(s, second).life == 20
      assert on_battlefield?(s, "Grizzly Bears")
    end

    test "creatures are removed from combat as the end of combat step ends" do
      {s, first, _second} = combat(["Savannah Lions"], [])
      [lions] = ids(s, first, "Savannah Lions")
      s = s |> act!({:attack, lions}) |> act!(:done) |> pass_until(at(3, :end_of_combat))
      assert s.attackers == [lions]
      s = pass_until(s, at(3, :main2))
      assert s.attackers == [] and s.blocks == []
    end
  end

  describe "damage to creatures" do
    test "Lightning Bolt can target a creature, and lethal damage destroys it" do
      s = started()
      [first, second] = s.order
      s = s |> put!(first, "Mountain") |> put!(second, "Grizzly Bears")
      s = pass_until(s, at(1, :main1))
      [bears] = for o <- s.battlefield, o.card.name == "Grizzly Bears", do: o.id

      s = act!(s, {:cast, card(s, first, "Lightning Bolt")})
      assert {:target, {:permanent, bears}} in options(s)
      s = s |> act!({:target, {:permanent, bears}}) |> pay() |> resolve()

      refute on_battlefield?(s, "Grizzly Bears")
      assert [%{card: %{name: "Grizzly Bears"}}] = State.player(s, second).graveyard
      assert {:dies, second, "Grizzly Bears", bears} in Doppelgang.events(s)
    end

    test "Lightning Bolt does nothing if its creature target has left the battlefield" do
      s = started()
      [first, second] = s.order
      s = s |> put!(first, "Mountain") |> put!(second, "Grizzly Bears")
      s = pass_until(s, at(1, :main1))
      [bears] = for o <- s.battlefield, o.card.name == "Grizzly Bears", do: o.id
      s = cast(s, "Lightning Bolt", [{:permanent, bears}])

      s = %{s | battlefield: Enum.reject(s.battlefield, &(&1.id == bears))}
      s = resolve(s)
      assert Enum.any?(Doppelgang.events(s), &match?({:fizzle, "Lightning Bolt", _}, &1))
    end

    test "damage that isn't lethal wears off in the cleanup step" do
      s = started()
      [first, _second] = s.order
      s = s |> put!(first, "Grizzly Bears", damage: 1) |> pass_until(at(1, :end))
      assert Enum.find(s.battlefield, &(&1.card.name == "Grizzly Bears")).damage == 1
      s = pass_until(s, &(&1.turn == 2 and &1.priority != nil))
      assert Enum.find(s.battlefield, &(&1.card.name == "Grizzly Bears")).damage == 0
    end
  end
end
