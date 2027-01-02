defmodule Doppelgang.RestartTest do
  @moduledoc "727: Karn Liberated, and all that has to go on around a game that begins again."
  use ExUnit.Case, async: true

  @moduletag timeout: 60_000

  import Doppelgang.Scenario
  import Doppelgang.Table
  import Doppelgang.SetPlay

  alias Doppelgang.{Audit, Determinize, Game, Knowledge, State}

  # A game with Karn on the battlefield, loyal enough for anything.
  defp karn(names \\ []) do
    {s, me, them, ids} = ready(names)
    {id, s} = put(s, me, "Karn Liberated")
    s = State.update_permanent(s, id, &%{&1 | counters: %{loyalty: 20}})
    {Doppelgang.Turn.give_priority(s, me), me, them, id, ids}
  end

  # The -14, keeping both opening hands.
  defp restart(s, id), do: s |> activate(id, 2) |> begun()

  defp begun(s), do: if(s.stack != [], do: s |> act!(:pass) |> begun(), else: s)

  defp keep(s), do: if(s.pending != nil, do: s |> act!(:keep) |> keep(), else: s)

  defp again(s, me), do: Doppelgang.Turn.give_priority(%{s | activated: []}, me)

  test "+4: the target player chooses a card of their hand to exile" do
    {s, me, them, id, _} = karn()
    {shock, s} = give(s, them, "Shock")
    {_, s} = give(s, them, "Forest")
    s = s |> act!({:activate, id, 0}) |> act!(at_player(them)) |> asked(:exile_from_hand)
    assert decision(s).player == them
    s = s |> act!({:exile, shock}) |> finish()
    assert exiled(s, them) == ["Shock"] and hand(s, them) == ["Forest"]
    assert counters(s, id, :loyalty) == 24
    assert length(s.exiled_by[id].cards) == 1
    assert State.player(s, me).exile == []
  end

  test "-3: any permanent" do
    {s, _, them, id, _} = karn()
    {angel, s} = put(s, them, "Serra Angel")
    s = activate(s, id, 1, [at_permanent(angel)]) |> finish()
    assert exiled(s, them) == ["Serra Angel"]
  end

  test "-14: a new game, with nothing of the old one, that its controller starts" do
    {s, me, them, id, _} = karn(["Grizzly Bears", "Serra Angel"])
    {_, s} = in_graveyard(s, them, "Shock")
    {_, s} = put(s, them, "Elite Vanguard")

    s =
      %{s | monarch: them, day_night: :night, initiative: me}
      |> State.update_player(them, &%{&1 | life: 3, poison: 4, energy: 2, has: [:life_locked]})
      |> State.update_player(me, &%{&1 | life: 40})

    before = cards(s)
    turn = s.turn
    s = restart(s, id)

    assert %{kind: :mulligan, player: ^me} = decision(s)
    assert s.battlefield == [] and s.stack == [] and s.effects == []
    assert {s.monarch, s.day_night, s.initiative} == {nil, nil, nil}

    for p <- [me, them] do
      assert %{life: 20, poison: 0, energy: 0, has: [], graveyard: [], exile: []} =
               State.player(s, p)

      assert length(State.hand(s, p)) == 7
    end

    assert cards(s) == before
    ids = for p <- [me, them], o <- State.hand(s, p) ++ State.player(s, p).library, do: o.id
    assert ids == Enum.uniq(ids) and Enum.min(ids) > id
    assert Doppelgang.result(s) == nil

    s = keep(s)
    assert s.active == me and s.turn == turn + 1 and s.step == :upkeep
    # 103.8a: no draw on the first turn of this game either.
    s = pass_until(s, at(turn + 1, :main1))
    assert length(State.hand(s, me)) == 7
    s = onward(s, &(&1.turn == turn + 2 and &1.step == :main1))
    assert length(State.hand(s, them)) == 8
  end

  # The names of the cards each player owns, wherever they are.
  defp cards(s) do
    for p <- Enum.sort(s.order), into: %{} do
      player = State.player(s, p)
      here = for o <- s.battlefield ++ s.stack, o.owner == p, o.ability == nil, not o.token, do: o
      all = player.library ++ player.hand ++ player.graveyard ++ player.exile ++ here
      {p, all |> Enum.map(& &1.card.name) |> Enum.sort()}
    end
  end

  test "what is phased out as the game restarts is in its owner's new deck" do
    {s, _, them, id, _} = karn()
    {angel, s} = put(s, them, "Serra Angel")
    s = State.update_permanent(s, id, &%{&1 | counters: %{loyalty: 14}})
    s = s |> State.phase_out(angel) |> restart(id)
    assert s.phased_out == []
    library = for o <- State.player(s, them).library ++ State.hand(s, them), do: o.card.name
    assert "Serra Angel" in library
  end

  test "what Karn exiled is left out of the decks and comes in under your control, ready to attack" do
    {s, me, them, id, _} = karn()
    {angel, s} = put(s, them, "Serra Angel")
    {aura, s} = put(s, them, "Forced Adaptation")
    {shock, s} = give(s, them, "Shock")
    {token, s} = put(s, them, "Elite Vanguard", token: true)
    # Exiled by something else.
    {other, s} = put(s, them, "Grizzly Bears")
    {_, s} = State.move(s, them, :battlefield, other, :exile)

    s = Doppelgang.Turn.give_priority(s, me)

    s =
      Enum.reduce([angel, aura, token], s, fn o, s ->
        if State.permanent(s, o),
          do: s |> activate(id, 1, [at_permanent(o)]) |> finish() |> again(me),
          else: s
      end)

    s = s |> act!({:activate, id, 0}) |> act!(at_player(them)) |> asked(:exile_from_hand)
    s = s |> act!({:exile, shock}) |> finish() |> again(me)
    s = State.update_permanent(s, id, &%{&1 | counters: %{loyalty: 14}})

    s = restart(s, id)
    assert exiled(s, them) == ["Serra Angel"]
    library = for o <- State.player(s, them).library ++ State.hand(s, them), do: o.card.name
    assert "Forced Adaptation" in library and "Shock" in library and "Grizzly Bears" in library
    refute "Serra Angel" in library

    s = keep(s)
    assert [%{owner: ^them, controller: ^me} = angel] = s.battlefield
    assert State.player(s, them).exile == [] and s.stack == []
    turn = s.turn
    s = hit(s, angel.id)
    assert s.turn == turn and life(s, them) == 16
  end

  test "what triggers as they enter goes on the stack in the first upkeep; what they ask is asked before" do
    {s, me, them, id, _} = karn()
    {visionary, s} = put(s, them, "Elvish Visionary")
    {clone, s} = put(s, them, "Clone")
    s = Doppelgang.Turn.give_priority(s, me)
    s = if s.pending, do: finish(s), else: s
    clone = if State.permanent(s, clone), do: clone

    s =
      Enum.reduce(Enum.reject([visionary, clone], &is_nil/1), s, fn o, s ->
        s |> activate(id, 1, [at_permanent(o)]) |> finish() |> again(me)
      end)

    s = s |> restart(id) |> act!(:keep) |> act!(:keep)
    s = if s.pending, do: finish_choices(s), else: s
    assert s.step == :upkeep and s.active == me
    assert [%{ability: %{}} | _] = s.stack
    assert Enum.all?(s.battlefield, &(&1.controller == me))
    s = finish(s)
    assert length(State.hand(s, me)) in [8, 9]
  end

  defp finish_choices(s),
    do: if(s.pending, do: s |> act!(hd(options(s))) |> finish_choices(), else: s)

  test "mulligans, in turn order from the player who starts" do
    {s, me, them, id, _} = karn()
    s = s |> restart(id) |> act!(:mulligan) |> act!(:keep)
    assert %{kind: :mulligan, player: ^me} = decision(s)
    s = s |> act!(:keep)
    assert %{kind: :bottom, player: ^me} = decision(s)
    s = s |> act!(hd(options(s)))
    assert length(State.hand(s, me)) == 6 and length(State.hand(s, them)) == 7
    assert s.step == :upkeep
  end

  test "727.4: a player with fewer than seven cards loses in the first upkeep" do
    {s, me, them, id, _} = karn()
    s = library(s, them, ["Forest"])
    s = State.update_player(s, them, &%{&1 | graveyard: [], hand: [], exile: []})
    s = s |> restart(id) |> keep()
    assert %{winner: ^me} = Doppelgang.result(s)
  end

  test "restarting can't go on for ever: the turns are counted on, to three games' worth" do
    {s, me, them, id, _} = karn()
    decks = for p <- [me, them], do: cards(s)[p]
    game = Doppelgang.Turn.most_turns(decks)
    late = %{s | turn: game - 1, most_turns: game} |> restart(id)
    assert late.most_turns == 2 * game - 1 and late.turn == game - 1

    late = %{s | turn: 3 * game - 1, most_turns: 3 * game} |> restart(id)
    assert late.most_turns == 3 * game
  end

  test "nobody knows more than they saw: hands, and a guess at the hidden cards" do
    {s, me, them, id, _} = karn()
    {_, s} = give(s, them, "Shock")
    s = State.event(s, {:reveal, them, ["Shock"]})
    decks = Map.new(cards(s))
    assert Knowledge.known_in_hand(Doppelgang.view(s, me), them) == ["Shock"]
    s = restart(s, id)
    view = Doppelgang.view(s, me)
    assert Knowledge.known_in_hand(view, them) == []
    assert Doppelgang.view(s, them).seen == []

    for s <- [s, keep(s)] do
      {guess, _} = Determinize.sample(Doppelgang.view(s, me), decks, :rand.seed_s(:exsss, 1))
      assert length(State.hand(guess, them)) == 7 and guess.began == s.began
      # The guess can be played on.
      assert {:ok, _} = Doppelgang.act(guess, hd(Doppelgang.decision(guess).options))
    end
  end

  test "the audit finds nothing wrong as a game restarts" do
    {s, _, _, id, _} = karn(["Grizzly Bears"])
    s = activate(s, id, 2)
    next = act!(act!(s, :pass), :pass)
    assert Enum.any?(next.events, &match?({:restart, _}, &1))
    assert Audit.check(Audit.start(s), s, next) == []
  end

  test "bots play whole games with it, one result each" do
    deck =
      List.duplicate("Karn Liberated", 8) ++
        List.duplicate("Mox Diamond", 2) ++ List.duplicate("Wastes", 30)

    games =
      for seed <- 1..12 do
        agent = if seed <= 3, do: Doppelgang.Agents.Rules, else: Doppelgang.Agents.Random

        Game.play([deck, deck], [{agent, seed: seed}, {Doppelgang.Agents.Random, seed: -seed}],
          seed: seed
        )
      end

    assert Enum.all?(games, & &1.result)
  end
end
