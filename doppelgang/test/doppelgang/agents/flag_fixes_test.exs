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

  test "the default tactics include the judgement rules from the flags" do
    for t <- [:flash, :hold, :bluff, :free, :worth], do: assert(t in Tactics.default())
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

  test "with 20 life the key creature doesn't gang-block their biggest creature" do
    refute replay("20261220T095856") =~ "Bloodthirsty Conqueror"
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
end
