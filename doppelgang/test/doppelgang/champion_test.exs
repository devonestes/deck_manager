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
end
