defmodule Doppelgang.Agents.RulesCreaturesTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Agents.{Random, Rules}
  alias Doppelgang.{Card, Decision, Decks, Match, Object, State}

  defp act!(s, action) do
    {:ok, s} = Doppelgang.act(s, action)
    s
  end

  defp choose(s, opts \\ []) do
    decision = Doppelgang.decision(s)
    view = Doppelgang.view(s, decision.player)
    {action, _} = Rules.choose(view, decision, Rules.init(decision.player, opts))
    assert action in decision.options
    action
  end

  # Both keep; the starting player's first upkeep. Returns `{state, first, second}`.
  defp started(decks \\ [Decks.starter("WG"), Decks.starter("WG")]) do
    s =
      Doppelgang.new(decks, seed: 2, shuffle: false)
      |> act!(:play)
      |> act!(:keep)
      |> act!(:keep)

    {s, hd(s.order), List.last(s.order)}
  end

  defp object(s, p, name, attrs \\ []),
    do: struct!(Object, [id: s.next_id, card: Card.get(name), owner: p, controller: p] ++ attrs)

  # Test setup only: a permanent straight onto the battlefield, or a card into a hand.
  defp put(s, p, name, attrs \\ []),
    do: %{
      Doppelgang.State.put_battlefield(s, s.battlefield ++ [object(s, p, name, attrs)])
      | next_id: s.next_id + 1
    }

  defp give(s, p, name) do
    card = object(s, p, name)
    s = State.update_player(s, p, &%{&1 | hand: [card | &1.hand]})
    {card.id, %{s | next_id: s.next_id + 1}}
  end

  defp pass_until(s, stop?) do
    decision = Doppelgang.decision(s)

    cond do
      stop?.(s) -> s
      decision.kind in [:attack, :block] -> pass_until(act!(s, :done), stop?)
      decision.kind == :discard -> pass_until(act!(s, hd(decision.options)), stop?)
      true -> pass_until(act!(s, :pass), stop?)
    end
  end

  defp ids(s, p, name),
    do: for(o <- s.battlefield, o.controller == p, o.card.name == name, do: o.id)

  defp at_attackers(s), do: pass_until(s, &(&1.turn == 3 and &1.step == :declare_attackers))

  describe "attacking" do
    test "attacks with everything when the opponent has no creatures" do
      {s, first, _} = started()
      s = s |> put(first, "Grizzly Bears") |> put(first, "Savannah Lions") |> at_attackers()
      expected = Enum.sort(ids(s, first, "Grizzly Bears") ++ ids(s, first, "Savannah Lions"))

      s = s |> act!(choose(s)) |> then(&act!(&1, choose(&1)))
      assert choose(s) == :done
      assert Enum.sort(Doppelgang.decision(s).context.declared) == expected
    end

    test "keeps a creature back when the opponent's creatures could otherwise kill it" do
      {s, first, second} = started()
      s = s |> put(first, "Grizzly Bears") |> put(first, "Grizzly Bears") |> at_attackers()

      # Two tapped Lions can't block now, but next turn they'd deal 4: lethal at 3 life
      # unless one is blocked.
      s =
        s
        |> put(second, "Savannah Lions", tapped: true)
        |> put(second, "Savannah Lions", tapped: true)
        |> State.update_player(first, &%{&1 | life: 3})

      s = act!(s, choose(s))
      assert choose(s) == :done
      assert length(Doppelgang.decision(s).context.declared) == 1
    end
  end

  describe "blocking" do
    test "blocks an attack that would be lethal" do
      {s, first, second} = started()
      s = s |> put(first, "Grizzly Bears") |> put(second, "Savannah Lions") |> at_attackers()
      [bears] = ids(s, first, "Grizzly Bears")
      [lions] = ids(s, second, "Savannah Lions")
      s = State.update_player(s, second, &%{&1 | life: 2})

      s = s |> act!({:attack, bears}) |> act!(:done) |> pass_until(&(&1.pending != nil))
      assert choose(s) == {:block, lions, bears}
    end

    test "kills as many blockers as it can when dividing damage" do
      {s, first, second} = started()

      s =
        s
        |> put(first, "Grizzly Bears")
        |> put(second, "Savannah Lions")
        |> put(second, "Savannah Lions")
        |> at_attackers()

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

      assert choose(s) == {:assign, [{a, 1}, {b, 1}]}
    end
  end

  describe "spells" do
    test "Lightning Bolt goes at the opponent's creature rather than their face" do
      {s, first, second} = started([Decks.starter("RG"), Decks.starter("WG")])
      s = s |> put(first, "Mountain") |> put(second, "Grizzly Bears")
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = pass_until(s, &(&1.turn == 1 and &1.step == :main1 and &1.priority == first))
      [bears] = ids(s, second, "Grizzly Bears")

      s = act!(s, {:cast, bolt})
      assert choose(s) == {:target, {:permanent, bears}}
    end

    test "Lightning Bolt goes at the face when that's lethal" do
      {s, first, second} = started([Decks.starter("RG"), Decks.starter("WG")])
      s = s |> put(first, "Mountain") |> put(second, "Grizzly Bears")
      s = State.update_player(s, second, &%{&1 | life: 3})
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = pass_until(s, &(&1.turn == 1 and &1.step == :main1 and &1.priority == first))

      s = act!(s, {:cast, bolt})
      assert choose(s) == {:target, {:player, second}}
    end

    test "Duress takes burn from a player protecting creatures, else counter spells" do
      {s, first, second} = started([Decks.starter("WB"), Decks.starter("UR")])
      revealed = for name <- ["Counterspell", "Lightning Bolt"], do: object(s, second, name)
      revealed = Enum.with_index(revealed, fn o, i -> %{o | id: 10_000 + i} end)
      [counter, bolt] = Enum.map(revealed, & &1.id)

      decision = %Decision{
        player: first,
        kind: :choose_from_hand,
        options: [{:choose, counter}, {:choose, bolt}],
        context: %{player: second, revealed: revealed}
      }

      pick = fn s ->
        {action, _} = Rules.choose(Doppelgang.view(s, first), decision, Rules.init(first, []))
        action
      end

      without_creatures = %{s | battlefield: []}
      without_creatures = State.update_player(without_creatures, first, &%{&1 | hand: []})
      assert pick.(without_creatures) == {:choose, counter}
      assert pick.(put(without_creatures, first, "Savannah Lions")) == {:choose, bolt}
    end
  end

  @tag :slow
  test "beats a random player with every deck but UB, which can't deal damage" do
    for name <- Decks.names(), name != "UB" do
      deck = Decks.starter(name)
      r = Match.run({Rules, []}, {Random, []}, decks: [deck, deck], games: 40, seed: 3)
      assert r.wins >= 30, "#{name}: #{r.wins}/40"
    end
  end
end
