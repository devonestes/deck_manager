defmodule Doppelgang.ReadyPlansTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.Agents.{Ready, Rules}

  @deck Enum.flat_map(1..20, fn _ -> ["Forest", "Grizzly Bears"] end)
  @mine ["Imperial Recovery Unit", "Grizzly Bears", "Grizzly Bears" | @deck]
  @theirs ["Dokuchi Shadow-Walker" | @deck]

  # A value model that sees only whether the opponent is down to 5 life: getting damage through is all that counts.
  defp life_only do
    i = Enum.find_index(Doppelgang.Value.names(), &(&1 == "their life <= 5"))
    %{columns: [i], mean: [0.0], sd: [1.0], weights: [0.0, 1.0]}
  end

  # From the review: a Vehicle the rules would not attack with (a bigger blocker waits) was never crewed, though
  # crewing it with the creature that can't attack and sending it beside the one that can gets damage through:
  # the crew was only ever weighed with the attack the rules make after it.
  defp before_combat do
    {s, first, second} = start([@deck, @deck])
    s = pass_until(s, at(3, :main1))
    {vehicle, s} = put(s, first, "Imperial Recovery Unit")
    {_attacker, s} = put(s, first, "Grizzly Bears")
    {_crew, s} = put(s, first, "Grizzly Bears", summoning_sick: true)
    {_blocker, s} = put(s, second, "Dokuchi Shadow-Walker")
    s = Doppelgang.State.update_player(s, second, &%{&1 | life: 6})
    s = pass_until(s, at(3, :beginning_of_combat))
    {s, first, vehicle}
  end

  defp choice(s, first, opts) do
    config =
      Rules.init(
        first,
        [deck: @mine, opponent_deck: @theirs, learn: true, consider_model: life_only()] ++ opts
      )

    {choice, _} = Rules.choose(Doppelgang.view(s, first), decision(s), config)
    choice
  end

  test "crewing is weighed together with the attack it is for" do
    {s, first, vehicle} = before_combat()
    assert {:activate, ^vehicle, _} = choice(s, first, [])
    assert choice(s, first, ready_plans: false) == :pass
  end

  test "the attacks weighed with a crew: the Vehicle with everything that isn't tapped for it, and alone" do
    {s, first, vehicle} = before_combat()
    view = Doppelgang.view(s, first)
    [crew] = Ready.window(view, options(s))
    assert [[^vehicle, attacker], [^vehicle]] = Ready.attacks(view, crew)
    assert [[^attacker]] = Ready.attacks(view, :pass)
  end

  test "an attack given from outside is the attack made, those of it that can attack" do
    {s, first, _vehicle} = before_combat()
    s = pass_until(s, &(&1.step == :declare_attackers and &1.pending != nil))
    [able] = for {:attack, id} <- options(s), do: id
    config = Rules.init(first, deck: @mine, opponent_deck: @theirs, consider: false)
    view = Doppelgang.view(s, first)
    assert {:done, _} = Rules.choose(view, decision(s), config)

    forced = %{config | forced_attack: {s.turn, [able, -1]}}
    assert {{:attack, ^able}, _} = Rules.choose(view, decision(s), forced)
  end
end
