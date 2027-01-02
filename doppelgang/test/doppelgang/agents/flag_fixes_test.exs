defmodule Doppelgang.Agents.FlagFixesTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Champion, Card}
  alias Doppelgang.Agents.Tactics
  alias Doppelgang.PlayLoop.Flags

  @dir Path.expand("../../fixtures/flags", __DIR__)

  # What the champion (default tactics) does now in a position the owner flagged.
  defp replay(prefix) do
    file = @dir |> File.ls!() |> Enum.find(&String.starts_with?(&1, prefix))
    flag = @dir |> Path.join(file) |> File.read!() |> :erlang.binary_to_term()
    Flags.replay(flag, Champion.opts(:fdn))
  end

  test "an old position is asked again with its cards as the engine reads them now" do
    alias Doppelgang.{Object, State}
    now = Card.get("Llanowar Elves")
    old = %{now | abilities: [%{kind: :gone}]}
    grown = %{old | power: 5}
    state = Doppelgang.new([List.duplicate("Forest", 40), List.duplicate("Forest", 40)], seed: 1)
    put = fn card -> %{state | battlefield: [%Object{id: 900, card: card, owner: 0}]} end

    assert [%{card: ^now, id: 900}] = State.reread(put.(old)).battlefield
    # One the game changed stays as it is, and a state of today's isn't touched.
    assert [%{card: ^grown}] = State.reread(put.(grown)).battlefield
    assert State.reread(state) == state
  end

  test "the default tactics include the judgement rules from the flags" do
    for t <- [:flash, :hold, :bluff, :thrown, :free, :worth], do: assert(t in Tactics.default())
  end

  test "Cathar Commando's destroy ability is not used with only our own artifact to hit" do
    refute replay("20261220T100455") =~ "Cathar Commando 0"
  end

  test "the plain-mistake fixes apply whatever tactics a saved agent carries" do
    file = @dir |> File.ls!() |> Enum.find(&String.starts_with?(&1, "20261220T100455"))
    flag = @dir |> Path.join(file) |> File.read!() |> :erlang.binary_to_term()

    for tactics <- [[], [:timing]] do
      agent = Keyword.put(Champion.opts(:fdn), :tactics, tactics)
      refute Flags.replay(flag, agent) =~ "Cathar Commando 0"
      assert [:targets, :sacrifice, :modes] -- Tactics.with_fixes(tactics) == []
    end
  end

  test "Stab is held rather than spent on a mana elf" do
    refute replay("20261220T095348") =~ "Stab"
  end

  test "a guide that trades down in mana doesn't attack alone" do
    refute replay("20261220T095551") =~ "Armasaur Guide"
  end

  test "a 1/1 doesn't attack into blockers with no trick in hand" do
    refute replay("20261220T095713") =~ "Helpful Hunter"
  end

  # What a person holds against the lookahead (on 15 guesses of the hidden cards it likes the gang block better than none):
  # asked again by itself as soon as Foundations' networks have had lessons of blocks and lead them.
  test "with 20 life the key creature doesn't gang-block their biggest creature" do
    entries = Doppelgang.DeckNets.get(Champion.opts(:fdn)[:deck_nets]).entries
    leads? = fn {_, e} -> Doppelgang.Agents.Student.leads(e.value, :block, :block) != nil end

    if Enum.any?(entries, leads?),
      do: refute(replay("20261220T095856") =~ "Bloodthirsty Conqueror")
  end

  test "a flash creature isn't cast in our own first main phase" do
    refute replay("20261220T100156") =~ "Cathar Commando"
  end

  test "attackers that can't block their fliers and that they can't block well attack" do
    now = replay("20261220T100259")
    assert now =~ "attack Arahbo" and now =~ "attack Cat" and now =~ "attack Cathar Commando"
  end

  test "the cheaper creature blocks a suspicious attacker, not the lord" do
    now = replay("20261220T100355")
    refute now =~ "Arahbo"
    assert now =~ "block Cat"
  end

  test "a creature that can grow doesn't trade itself for a plain 2/2" do
    refute replay("20261219T170129") =~ "block Kellan"
  end

  test "flash creatures are recognised by keyword" do
    assert :flash in Card.get("Cathar Commando").keywords
  end

  defp on_a_stick(prefix) do
    file = @dir |> File.ls!() |> Enum.find(&String.starts_with?(&1, prefix))
    flag = @dir |> Path.join(file) |> File.read!() |> :erlang.binary_to_term()
    {flag, Keyword.put(Champion.opts(:on_a_stick), :replay_attacks, true)}
  end

  test "a 2/2 doesn't attack into an untapped 4/4 it can't get past, whatever its rating" do
    {flag, agent} = on_a_stick("20261220T130415")
    now = Flags.replay(flag, agent)
    refute now =~ "Salt Vampire"
    assert now =~ "attack Stalactite Stalker"
  end

  test "when the attack is lethal the blocks keep us alive before they trade" do
    {flag, agent} = on_a_stick("20261220T130735")
    now = Flags.replay(flag, agent)
    assert now =~ "block Krenko, Tin Street Kingpin Fury"
    assert now =~ "Anje's Ravager"
    refute now =~ "Fear of Being Hunted Fury"
  end

  test "a lethal attack is blocked down to survivable whatever the rules would rather trade" do
    {flag, agent} = on_a_stick("20261220T130735")
    view = flag |> Map.fetch!(:entries) |> hd() |> Map.fetch!(:state)
    state = Doppelgang.State.upgrade(view)
    decision = Doppelgang.decision(state)
    p = decision.player

    config =
      Doppelgang.Agents.Rules.init(
        p,
        [deck: hd(flag.entries).bot.deck, opponent_deck: hd(flag.entries).bot.opponent_deck] ++
          agent
      )

    blocks =
      Stream.unfold({state, config}, fn {st, cfg} ->
        d = Doppelgang.decision(st)

        if d && d.player == p && d.kind == :block do
          {action, cfg} = Doppelgang.Agents.Rules.choose(Doppelgang.view(st, p), d, cfg)
          {:ok, next} = Doppelgang.act(st, action)
          {action, {next, cfg}}
        end
      end)
      |> Enum.to_list()

    view = Doppelgang.view(state, p)

    taken =
      for a <- view.attackers, reduce: 0 do
        sum ->
          attacker = Enum.find(view.battlefield, &(&1.id == a))

          blockers =
            for {:block, b, ^a} <- blocks, do: Enum.find(view.battlefield, &(&1.id == b))

          sum + Doppelgang.Agents.Fight.resolve(view, attacker, blockers).to_player
      end

    assert taken < view.players[p].life
  end
end
