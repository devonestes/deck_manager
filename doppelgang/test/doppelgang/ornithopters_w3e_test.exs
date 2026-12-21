defmodule Doppelgang.OrnithoptersW3eTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp settle(s, answer) do
    cond do
      s.stack == [] and s.pending == nil -> s
      s.pending == nil -> s |> act!(:pass) |> settle(answer)
      decision(s).kind == :order_triggers -> s |> act!(hd(options(s))) |> settle(answer)
      decision(s).kind == :may -> s |> act!(answer) |> settle(answer)
      true -> s |> act!(hd(options(s))) |> settle(answer)
    end
  end

  defp lose_artifact(answer) do
    {s, first, second} = start()
    s = lands(s, first, "Mountain", 1)
    {_, s} = put(s, first, "Pia's Revolution")
    {thopter, s} = put(s, first, "Ornithopter of Paradise")
    {bolt, s} = give(s, first, "Lightning Bolt")
    s = s |> main(first) |> cast(bolt, [{:permanent, thopter}]) |> settle(answer)
    {s, first, second}
  end

  describe "a card returned unless the target opponent takes damage" do
    test "Pia's Revolution returns the artifact when the opponent declines the damage" do
      {s, first, second} = lose_artifact(:no)
      assert "Ornithopter of Paradise" in Enum.map(State.player(s, first).hand, & &1.card.name)
      assert life(s, second) == 20
    end

    test "Pia's Revolution leaves the artifact in the graveyard when the opponent takes 3" do
      {s, first, second} = lose_artifact(:yes)
      assert "Ornithopter of Paradise" in graveyard(s, first)
      assert life(s, second) == 17
    end
  end

  defp activate(s, id, mode, targets \\ []) do
    index =
      Doppelgang.Card.get("Bow of Nylea").abilities
      |> Enum.with_index()
      |> Enum.filter(fn {a, _} -> a.kind == :activated end)
      |> Enum.at(mode)
      |> elem(1)

    s = act!(s, {:activate, id, index})
    s = Enum.reduce(targets, s, &act!(&2, {:target, &1}))
    s = finish_targets(s)
    s |> pay() |> resolve() |> settle(:no)
  end

  defp finish_targets(s) do
    cond do
      s.pending == nil -> s
      decision(s).kind != :target -> s
      :done in options(s) -> s |> act!(:done) |> finish_targets()
      :no_target in options(s) -> s |> act!(:no_target) |> finish_targets()
      true -> s
    end
  end

  describe "a modal activated ability" do
    setup do
      {s, first, second} = start()
      s = lands(s, first, "Forest", 2)
      {bow, s} = put(s, first, "Bow of Nylea")
      {bears, s} = put(s, first, "Grizzly Bears")
      {s, first, second, bow, bears} |> then(&{:ok, state: &1})
    end

    test "Bow of Nylea offers the modes that have a target as the ability is activated", %{
      state: {s, first, second, bow, _}
    } do
      modes = fn s -> length(for {:activate, ^bow, _} <- options(s), do: :ok) end
      assert s |> main(first) |> modes.() == 3
      {_, s} = put(s, second, "Ornithopter of Paradise")
      assert s |> main(first) |> modes.() == 4
    end

    test "putting a +1/+1 counter on a creature", %{state: {s, first, _, bow, bears}} do
      s = s |> main(first) |> activate(bow, 0, [{:permanent, bears}])
      assert Doppelgang.Characteristics.power_toughness(s, State.permanent(s, bears)) == {3, 3}
      assert State.permanent(s, bow).tapped
    end

    test "gaining 3 life", %{state: {s, first, _, bow, _}} do
      s = s |> main(first) |> activate(bow, 2)
      assert life(s, first) == 23
    end

    test "dealing 2 damage to a creature with flying", %{state: {s, first, second, bow, _}} do
      {bird, s} = put(s, second, "Ornithopter of Paradise")
      s = s |> main(first) |> activate(bow, 1, [{:permanent, bird}])
      assert "Ornithopter of Paradise" in graveyard(s, second)
    end

    test "putting up to four cards from the graveyard on the bottom of the library", %{
      state: {s, first, _, bow, _}
    } do
      {bolt, s} = give(s, first, "Lightning Bolt")

      s =
        State.update_player(s, first, fn p ->
          {card, hand} =
            {Enum.find(p.hand, &(&1.id == bolt)), Enum.reject(p.hand, &(&1.id == bolt))}

          %{p | hand: hand, graveyard: [card | p.graveyard]}
        end)

      library = length(State.player(s, first).library)
      s = s |> main(first) |> activate(bow, 3, [{:card, bolt}])
      assert graveyard(s, first) == []
      assert length(State.player(s, first).library) == library + 1
    end
  end

  defp curse_on(s), do: Enum.find(s.battlefield, &(&1.card.name == "Curse of Predation"))

  describe "an Aura that enchants a player" do
    test "Curse of Predation is cast on a player and puts a counter on each creature that attacks them" do
      {s, first, second} = start()
      s = lands(s, first, "Forest", 3)
      {bears, s} = put(s, first, "Grizzly Bears")
      {curse, s} = give(s, first, "Curse of Predation")
      s = s |> main(first) |> cast(curse, [{:player, second}]) |> resolve()
      assert curse_on(s).attached_to == {:player, second}
      s = s |> pass_until(&(&1.turn == 3 and &1.step == :declare_attackers)) |> attack([bears])
      s = settle(s, :no)
      assert Doppelgang.Characteristics.power_toughness(s, State.permanent(s, bears)) == {3, 3}
    end

    test "an Aura on its own controller stays on the battlefield" do
      {s, first, second} = start()
      s = lands(s, first, "Forest", 3)
      {curse, s} = give(s, first, "Curse of Predation")
      s = s |> main(first) |> cast(curse, [{:player, first}]) |> resolve()
      assert curse_on(s).attached_to == {:player, first}
      assert life(s, second) == 20
    end
  end

  describe "a Saga that exiles a card and returns it" do
    test "The Aesir Escape Valhalla exiles a card, gains life, grows a creature and returns both" do
      {s, first, _} = start()
      s = lands(s, first, "Forest", 3)
      {bears, s} = put(s, first, "Grizzly Bears")
      {dead, s} = give(s, first, "Grizzly Bears")
      s = move_to_graveyard(s, first, dead)
      {saga, s} = give(s, first, "The Aesir Escape Valhalla")
      s = s |> main(first) |> cast(saga, []) |> resolve() |> settle(:no)
      assert graveyard(s, first) == []
      assert life(s, first) == 22
      s = advance(s, 3)
      assert Doppelgang.Characteristics.power_toughness(s, State.permanent(s, bears)) == {4, 4}
      s = advance(s, 5)
      names = Enum.map(State.player(s, first).hand, & &1.card.name)
      assert "Grizzly Bears" in names
      assert "The Aesir Escape Valhalla" in names
      refute Enum.any?(s.battlefield, &(&1.card.name == "The Aesir Escape Valhalla"))
    end
  end

  defp advance(s, turn) do
    cond do
      s.turn == turn and s.step == :main1 and s.priority != nil and s.stack == [] -> s
      s.pending != nil -> s |> act!(hd(options(s))) |> advance(turn)
      decision(s).kind in [:attack, :block] -> s |> act!(:done) |> advance(turn)
      decision(s).kind == :discard -> s |> act!(hd(options(s))) |> advance(turn)
      true -> s |> act!(:pass) |> advance(turn)
    end
  end

  defp move_to_graveyard(s, p, id) do
    State.update_player(s, p, fn player ->
      card = Enum.find(player.hand, &(&1.id == id))

      %{
        player
        | hand: Enum.reject(player.hand, &(&1.id == id)),
          graveyard: [card | player.graveyard]
      }
    end)
  end

  describe "a Class" do
    setup do
      {s, first, second} = start()
      s = lands(s, first, "Forest", 5)
      {talent, s} = put(s, first, "Innkeeper's Talent")
      {bears, s} = put(s, first, "Grizzly Bears")
      {:ok, state: {s, first, second, talent, bears}}
    end

    defp level_ups(s, talent), do: for({:activate, ^talent, i} <- options(s), do: i)

    defp level_up(s, talent) do
      [i] = level_ups(s, talent)
      s |> act!({:activate, talent, i}) |> pay() |> resolve()
    end

    test "Innkeeper's Talent offers only the next level, as a sorcery", %{
      state: {s, first, _, talent, _}
    } do
      s = main(s, first)
      assert length(level_ups(s, talent)) == 1
      s = level_up(s, talent)
      assert State.permanent(s, talent).class_level == 2
      assert length(level_ups(s, talent)) == 1
      s = level_up(s, talent)
      assert State.permanent(s, talent).class_level == 3
      assert level_ups(s, talent) == []
    end

    test "level 2 gives permanents with counters ward, and not before", %{
      state: {s, first, _, talent, bears}
    } do
      ward? = fn s ->
        {:ward, [1]} in Doppelgang.Characteristics.keywords(s, State.permanent(s, bears))
      end

      s = s |> State.update_permanent(bears, &%{&1 | counters: %{p1p1: 1}}) |> main(first)
      refute ward?.(s)
      s = level_up(s, talent)
      assert ward?.(s)
      {plain, s} = put(s, first, "Grizzly Bears")
      refute {:ward, [1]} in Doppelgang.Characteristics.keywords(s, State.permanent(s, plain))
    end

    test "level 3 doubles the counters its controller puts", %{
      state: {s, first, _, talent, bears}
    } do
      s = s |> main(first) |> level_up(talent) |> level_up(talent)
      s = advance_to_combat(s)
      s = s |> settle(:no)
      assert Doppelgang.Characteristics.power_toughness(s, State.permanent(s, bears)) == {4, 4}
    end

    test "the combat trigger puts one counter at level 1", %{state: {s, first, _, _, bears}} do
      s = s |> main(first) |> advance_to_combat() |> settle(:no)
      assert Doppelgang.Characteristics.power_toughness(s, State.permanent(s, bears)) == {3, 3}
    end
  end

  defp advance_to_combat(s) do
    cond do
      s.step == :beginning_of_combat and s.stack != [] ->
        s

      s.pending != nil and decision(s).kind == :target ->
        s |> act!(hd(options(s))) |> advance_to_combat()

      s.pending != nil ->
        s |> act!(hd(options(s))) |> advance_to_combat()

      true ->
        s |> act!(:pass) |> advance_to_combat()
    end
  end

  describe "a planeswalker that shields its controller and names a card" do
    defp tamiyo_deck,
      do:
        List.duplicate("Plains", 7) ++
          ["Lightning Bolt", "Grizzly Bears", "Lightning Bolt", "Plains"] ++
          List.duplicate("Plains", 49)

    defp with_tamiyo(decks \\ nil) do
      {s, first, second} = start(decks)
      {tamiyo, s} = put(s, first, "Tamiyo, Collector of Tales", counters: %{loyalty: 5})
      {s, first, second, tamiyo}
    end

    test "the +1 puts the cards with the chosen name into the hand and the rest into the graveyard" do
      {s, first, _, tamiyo} = with_tamiyo([tamiyo_deck(), tamiyo_deck()])
      hand = length(State.player(s, first).hand)
      s = s |> main(first) |> act!({:activate, tamiyo, 0}) |> resolve()
      assert decision(s).kind == :choose_kind
      assert Enum.sort(options(s)) == [choose: "Grizzly Bears", choose: "Lightning Bolt"]
      s = act!(s, {:choose, "Lightning Bolt"}) |> settle(:no)
      assert length(State.player(s, first).hand) == hand + 2
      assert Enum.sort(graveyard(s, first)) == ["Grizzly Bears", "Plains"]
    end

    test "the +1 with only lands in the library reveals the top cards into the graveyard" do
      {s, first, _, tamiyo} = with_tamiyo()
      hand = length(State.player(s, first).hand)
      s = s |> main(first) |> act!({:activate, tamiyo, 0}) |> resolve() |> settle(:no)
      assert length(State.player(s, first).hand) == hand
      assert length(graveyard(s, first)) == 4
    end

    test "the -3 returns a card from the graveyard to the hand" do
      {s, first, _, tamiyo} = with_tamiyo()
      {bears, s} = give(s, first, "Grizzly Bears")
      s = move_to_graveyard(s, first, bears)

      s =
        s
        |> main(first)
        |> act!({:activate, tamiyo, 1})
        |> act!({:target, {:card, bears}})
        |> resolve()
        |> settle(:no)

      assert "Grizzly Bears" in Enum.map(State.player(s, first).hand, & &1.card.name)
    end

    defp mind_rot(shielded?) do
      {s, first, second} = start()

      s =
        if shielded?,
          do: put(s, first, "Tamiyo, Collector of Tales", counters: %{loyalty: 5}) |> elem(1),
          else: s

      s = lands(s, second, "Swamp", 3)
      {rot, s} = give(s, second, "Mind Rot")
      hand = length(State.player(s, first).hand)
      s = pass_until(s, at(2, :main1)) |> State.update_player(second, &%{&1 | lands_played: 1})
      s = s |> cast(rot, [{:player, first}]) |> resolve() |> settle(:no)
      {s, first, hand}
    end

    test "Mind Rot makes its target discard without Tamiyo" do
      {s, first, hand} = mind_rot(false)
      assert length(State.player(s, first).hand) == hand - 2
    end

    test "Tamiyo stops spells of an opponent making its controller discard" do
      {s, first, hand} = mind_rot(true)
      assert length(State.player(s, first).hand) == hand
    end

    defp tithing(shielded?) do
      {s, first, second} = start()

      s =
        if shielded?,
          do: put(s, first, "Tamiyo, Collector of Tales", counters: %{loyalty: 5}) |> elem(1),
          else: s

      {bears, s} = put(s, first, "Grizzly Bears")
      s = lands(s, second, "Swamp", 2)
      {blade, s} = give(s, second, "Tithing Blade")
      s = pass_until(s, at(2, :main1)) |> State.update_player(second, &%{&1 | lands_played: 1})
      s = s |> cast(blade, []) |> resolve() |> settle(:no)
      {s, bears}
    end

    test "an opponent's each-opponent sacrifice takes a creature without Tamiyo" do
      {s, bears} = tithing(false)
      refute on_battlefield?(s, bears)
    end

    test "Tamiyo stops spells and abilities of an opponent making its controller sacrifice" do
      {s, bears} = tithing(true)
      assert on_battlefield?(s, bears)
    end
  end
end
