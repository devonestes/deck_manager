defmodule Doppelgang.Agents.RulesPlayTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Decks, State}
  alias Doppelgang.Agents.{Fight, Rules}

  defp choice(s, opts) do
    decision = decision(s)

    {action, _} =
      Rules.choose(
        Doppelgang.view(s, decision.player),
        decision,
        Rules.init(decision.player, opts)
      )

    assert action in decision.options
    action
  end

  defp creature_deck, do: Decks.get("WG")

  # The first main phase with the land drop already made, so the next choice isn't a land.
  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  describe "burn" do
    test "isn't wasted on a creature it can't kill, nor at the face early against a creature deck" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 2)
      {_angel, s} = put(s, second, "Serra Angel")
      {shock, s} = give(s, first, "Shock")
      s = main(s, first)
      opts = [opponent_deck: creature_deck()]
      assert choice(s, opts) != {:cast, shock}
    end

    test "kills a creature it can kill, with the cheapest burn that does" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 2)
      {lions, s} = put(s, second, "Savannah Lions")
      {shock, s} = give(s, first, "Shock")
      {_bolt, s} = give(s, first, "Lightning Bolt")
      s = main(s, first)
      opts = [opponent_deck: creature_deck()]
      assert choice(s, opts) == {:cast, shock}
      s = act!(s, {:cast, shock})
      assert choice(s, opts) == {:target, {:permanent, lions}}
    end

    test "goes at the face when the opponent's life is within reach" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 1)
      {_angel, s} = put(s, second, "Serra Angel")
      {_bears, s} = put(s, first, "Grizzly Bears")
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> main(first) |> State.update_player(second, &%{&1 | life: 5})
      assert choice(s, opponent_deck: creature_deck()) == {:cast, bolt}
    end
  end

  describe "creatures with abilities" do
    test "a pinger is worth more than its power and toughness; one that dies into a token less" do
      {s, first, _} = start()
      {sorcerer, s} = put(s, first, "Prodigal Sorcerer")
      {traveler, s} = put(s, first, "Doomed Traveler")
      {lions, s} = put(s, first, "Savannah Lions")
      value = &Fight.value(s, State.permanent(s, &1))
      assert value.(sorcerer) > value.(lions)
      assert value.(traveler) < value.(lions)
    end

    test "Royal Assassin stays home rather than attack" do
      {s, first, _} = start()
      {assassin, s} = put(s, first, "Royal Assassin")
      s = pass_until(s, at(1, :declare_attackers))
      refute choice(s, []) == {:attack, assassin}
    end

    test "creatures don't attack into an opposing Royal Assassin unless it's winning the race" do
      {s, first, second} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      {_assassin, s} = put(s, second, "Royal Assassin")
      {_wall, s} = put(s, second, "Serra Angel", tapped: true)
      s = pass_until(s, at(1, :declare_attackers))
      assert choice(s, []) == :done
      s = State.update_player(s, second, &%{&1 | life: 2})
      assert choice(s, []) == {:attack, bears}
    end
  end

  describe "considering a play its rules don't cover (consider:, on by default)" do
    # Every card a player owns, wherever it is: the decklist as Determinize needs it.
    defp deck_of(s, p) do
      player = State.player(s, p)
      zones = player.library ++ player.hand ++ player.graveyard ++ player.exile
      owned = for o <- s.battlefield, o.owner == p, not o.token, do: o
      for o <- zones ++ owned, do: o.card.name
    end

    test "a sorcery that makes creature tokens is cast in its main phase" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 3)
      {outburst, s} = give(s, first, "Hordeling Outburst")
      s = s |> main(first) |> pass_until(&(&1.step == :main2))
      opts = [deck: deck_of(s, first), opponent_deck: deck_of(s, second)]
      assert choice(s, [consider: false, outcome: false] ++ opts) == :pass
      assert choice(s, opts) == {:cast, outburst}
    end

    test "the attack is chosen whole at the first declaration and kept for the rest" do
      {s, first, second} = start()
      {bear, s} = put(s, first, "Grizzly Bears")
      {lion, s} = put(s, first, "Savannah Lions")
      s = to_attacks(s)
      opts = [deck: deck_of(s, first), opponent_deck: deck_of(s, second)]
      config = Rules.init(first, opts)

      {action, config} = Rules.choose(Doppelgang.view(s, first), decision(s), config)
      # Nothing can block: every creature attacks, as its rules say too.
      assert {3, plan} = config.attack
      assert Enum.sort(plan) == Enum.sort([bear, lion])
      assert action == {:attack, hd(plan)}

      s = act!(s, action)
      {next, config} = Rules.choose(Doppelgang.view(s, first), decision(s), config)
      assert next == {:attack, List.last(plan)}
      assert {3, ^plan} = config.attack
    end
  end
end
