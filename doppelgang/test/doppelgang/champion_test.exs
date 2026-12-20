defmodule Doppelgang.ChampionTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Champion

  test "the Foundations champion loads with exploration off and its value network" do
    assert Champion.exists?(:fdn)
    opts = Champion.opts(:fdn)
    assert opts[:perturb] == 0.0
    assert %{} = opts[:consider_model]
  end

  test "an environment without a champion has none" do
    refute Champion.exists?(:no_such_env)
  end

  test "the card gap task's champion agent is the rules agent with the champion's options" do
    {module, opts} = Mix.Tasks.Doppelgang.CardGap.agent("champion")
    assert module == Doppelgang.Agents.Rules
    assert opts[:perturb] == 0.0
    assert %{} = opts[:consider_model]
    assert {^module, ^opts} = Mix.Tasks.Doppelgang.CardGap.agent("champion:#{Champion.dir(:fdn)}")

    assert {Doppelgang.Agents.Rules, [consider_worlds: 2]} =
             Mix.Tasks.Doppelgang.CardGap.agent("rules:consider_worlds=2")
  end
end
