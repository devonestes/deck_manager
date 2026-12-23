defmodule Doppelgang.Agents.NeoW1AgentTest do
  # The rules agent's answers to the choices the Neon Dynasty spells ask for.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.State
  alias Doppelgang.Agents.Rules

  # What the agent does with the decision there is.
  defp answer(s) do
    d = decision(s)
    view = Doppelgang.view(s, d.player)
    {choice, _} = Rules.choose(view, d, Rules.init(d.player, []))
    assert choice in d.options
    choice
  end

  defp only(s, p, names) do
    s = State.update_player(s, p, &%{&1 | hand: []})
    Enum.map_reduce(names, s, &give(&2, p, &1))
  end

  test "exiles as many cards for a March as the best creature in reach asks for" do
    {s, a, b} = table()

    {[light | _], s} =
      only(s, a, ["March of Otherworldly Light", "Savannah Lions", "Savannah Lions"])

    s = lands(s, a, "Plains", 2)
    {_, s} = put(s, b, "Ornithopter")
    assert s |> act!({:cast, light}) |> answer() == {:additional, 0}
    {_, s} = put(s, b, "Serra Angel")
    assert s |> act!({:cast, light}) |> answer() == {:additional, 2}
    # With the mana for it there's no need.
    assert s |> lands(a, "Plains", 5) |> act!({:cast, light}) |> answer() == {:additional, 0}
  end

  test "Voltage Surge: an artifact only for what 2 damage doesn't do" do
    {s, a, b} = table()
    {[surge], s} = only(s, a, ["Voltage Surge"])
    {_, s} = s |> lands(a, "Mountain", 1) |> put(a, "Mind Stone")
    {_, small} = put(s, b, "Grizzly Bears")
    assert small |> act!({:cast, surge}) |> answer() == {:additional, 1}
    {_, big} = put(s, b, "Serra Angel")
    assert big |> act!({:cast, surge}) |> answer() == {:additional, 0}
  end

  test "Thirst for Knowledge: a cheap artifact rather than two cards" do
    {s, a, _} = table()

    {[thirst, thopter, _, _], s} =
      only(s, a, ["Thirst for Knowledge", "Ornithopter", "Serra Angel", "Doom Blade"])

    s = s |> rich(a) |> cast(thirst) |> pass_until(&(&1.pending != nil))
    assert answer(s) == :yes
    s = s |> act!(:yes) |> finish()

    assert [_] =
             for(
               o <- State.player(s, a).graveyard,
               o.id == thopter or o.card.name == "Ornithopter",
               do: o
             )
  end

  test "Sokenzan Smelter: not for an artifact that's worth more" do
    {s, a, _} = table()
    {_, s} = put(s, a, "Sokenzan Smelter")
    s = s |> State.update_player(a, &%{&1 | hand: []}) |> lands(a, "Mountain", 5)
    ask = &(&1 |> pass_until(fn s -> s.pending != nil and decision(s).kind == :may end))
    {_, dear} = put(s, a, "Smuggler's Copter")
    assert dear |> ask.() |> answer() == :no
    {_, cheap} = put(s, a, "Bonesplitter", token: true)
    assert cheap |> ask.() |> answer() == :yes
  end
end
