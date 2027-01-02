defmodule DoppelgangWeb.StoreNetworksTest do
  use ExUnit.Case, async: false

  alias DoppelgangWeb.Store

  test "a bot's networks are saved once, whatever names them, and come back" do
    net = %{weights: :binary.copy(<<1, 2, 3, 4>>, 50_000)}
    bot = %{consider_model: net, hand_model: nil, deck: ["Forest"]}

    game = %DoppelgangWeb.GameSession{
      bot: bot,
      bot_log: for(n <- 1..10, do: %{step: n, bot: bot})
    }

    state = %{game: game, rematch: {["a"], ["b"], "bot", [consider_model: net, learn: true]}}

    {light, networks} = Store.without_networks(state, %{})
    assert map_size(networks) == 1
    assert :erlang.external_size(light) < 10_000
    assert Store.with_networks(light, networks) == state
  end

  test "the tests have a table of their own" do
    assert System.get_env("TABLE_STATE") =~ "doppelgang_web_test_table"
  end
end
