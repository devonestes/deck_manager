defmodule Doppelgang.Agents.ImitateTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Agents.{Imitate, Rules}
  alias Doppelgang.{Card, Decks, Object, State}

  # An imitation model that says `p` for every decision of every kind.
  defp constant(p) do
    logit = :math.log(p / (1 - p))

    net = %{
      kind: :mlp,
      mean: List.duplicate(0.0, 30),
      sd: List.duplicate(1.0, 30),
      w1: [List.duplicate(0.0, 30)],
      b1: [0.0],
      w2: [0.0],
      b2: logit
    }

    %{set: nil, nets: %{attack: net, spend: net, hold: net}}
  end

  defp act!(s, action) do
    {:ok, s} = Doppelgang.act(s, action)
    s
  end

  defp choose(s, opts) do
    decision = Doppelgang.decision(s)
    view = Doppelgang.view(s, decision.player)
    {action, _} = Rules.choose(view, decision, Rules.init(decision.player, opts))
    assert action in decision.options
    action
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

  defp put(s, p, name) do
    object = struct!(Object, id: s.next_id, card: Card.get(name), owner: p, controller: p)
    %{State.put_battlefield(s, s.battlefield ++ [object]) | next_id: s.next_id + 1}
  end

  # The first player's third turn, at its declaration of attackers, with two creatures that
  # the opponent (with no creatures) can't stop.
  defp attacking(opts) do
    deck = Decks.starter("WG")

    s =
      Doppelgang.new([deck, deck], seed: 2, shuffle: false)
      |> act!(:play)
      |> act!(:keep)
      |> act!(:keep)

    first = hd(s.order)

    s =
      s
      |> put(first, "Grizzly Bears")
      |> put(first, "Savannah Lions")
      |> pass_until(&(&1.turn == 3 and &1.step == :declare_attackers))

    opts = [deck: deck] ++ opts
    {s, choose(s, opts), declared(s, opts, 0)}
  end

  # How many attackers the agent declares one after another.
  defp declared(s, opts, n) do
    case choose(s, opts) do
      :done -> n
      action -> s |> act!(action) |> declared(opts, n + 1)
    end
  end

  test "without a guide it attacks with everything the opponent can't block" do
    assert {_, {:attack, _}, 2} = attacking([])
  end

  test "attackers they can't block well go whatever the guide says" do
    assert {_, {:attack, _}, 2} = attacking(imitate: constant(0.0001))
  end

  test "the attackers allowed follow the share top players attack with" do
    {s, _, _} = attacking([])
    view = Doppelgang.view(s, hd(s.order))
    deck = Decks.starter("WG")
    few = Imitate.init(imitate: constant(0.0001), deck: deck)
    many = Imitate.init(imitate: constant(0.9999), deck: deck)
    half = Imitate.init(imitate: constant(0.5), deck: deck)
    assert Imitate.attackers(few, view, 4) == 0
    assert Imitate.attackers(many, view, 4) == 4
    assert Imitate.attackers(half, view, 4) == 2
  end

  defp bolt_position(opts) do
    deck = List.duplicate("Island", 60)
    hand = ["Mountain", "Lightning Bolt", "Island", "Island", "Island", "Island", "Island"]
    mine = hand ++ List.duplicate("Island", 53)
    s = Doppelgang.new([mine, deck], seed: 1, shuffle: false)
    s = s |> act!(if Doppelgang.decision(s).player == 0, do: :play, else: :draw)
    s = s |> act!(:keep) |> act!(:keep) |> pass_until(&(&1.step == :main1))
    mountain = Enum.find(State.hand(s, 0), &(&1.card.name == "Mountain"))
    {_, s} = State.move(s, 0, :hand, mountain.id, :battlefield)

    opts = [opponent_deck: deck, deck: mine] ++ opts
    assert {:play_land, _} = land = choose(s, opts)
    {s, choose(act!(s, land), opts)}
  end

  describe "an instant in its own main phase" do
    test "is cast now by default" do
      assert {_, {:cast, _}} = bolt_position([])
    end

    test "is kept for the opponent's turn when top players mostly do" do
      assert {_, :pass} = bolt_position(imitate: constant(0.9999))
    end

    test "is cast now when top players rarely wait" do
      assert {_, {:cast, _}} = bolt_position(imitate: constant(0.0001))
    end

    test "is still cast when only the other guides are on" do
      assert {_, {:cast, _}} =
               bolt_position(imitate: constant(0.9999), imitate_guides: [:attack, :spend])
    end
  end

  test "a play must beat passing by less when the agent has spent less mana than top players" do
    {s, _} = bolt_position([])
    view = Doppelgang.view(s, 0)
    deck = Decks.starter("WG")
    behind = Imitate.init(imitate: constant(0.9999), deck: deck)
    ahead = Imitate.init(imitate: constant(0.0001), deck: deck)

    assert Imitate.margin(behind, view, 0.04, 2) < 0.04
    assert_in_delta Imitate.margin(ahead, view, 0.04, 2), 0.04, 0.001
    assert Imitate.margin(behind, view, 0.04, 0) == 0.04
  end
end
