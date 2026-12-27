defmodule DoppelgangWeb.ControlledTest do
  # Not async: the game page's game is the one player's (`Store`).
  use ExUnit.Case, async: false

  import Phoenix.LiveViewTest, only: [rendered_to_string: 1]

  alias Doppelgang.{Decision, Decks, State}
  alias DoppelgangWeb.{GameLive, GameSession, Labels, Store}

  @cheap [
    replay_attacks: false,
    replay_blocks: false,
    replay_plays: false,
    replays: 1,
    consider: false
  ]

  # A game in the player's first main phase, where `by` controls `whose` next turn (723.1).
  defp game(whose, by) do
    "WG" |> Decks.get() |> GameSession.new(Decks.get("UR"), "bot", 4, @cheap) |> begun(whose, by)
  end

  defp begun(g, whose, by) do
    g
    |> until(&match?(%{player: 0, kind: :priority}, GameSession.decision(&1)))
    |> Map.update!(:state, fn s ->
      State.add_effect(s, nil, %{control_next: :turn, player: whose, by: by, until: :triggered})
    end)
  end

  # On until `stop?`, passing (or taking the first option), through the table's pauses.
  defp until(g, stop?, n \\ 400) do
    cond do
      stop?.(g) -> g
      n == 0 or GameSession.result(g) -> flunk("never got there")
      g.paused -> g |> GameSession.continue() |> until(stop?, n - 1)
      true -> g |> GameSession.act(index(GameSession.decision(g))) |> until(stop?, n - 1)
    end
  end

  defp index(%Decision{options: options}),
    do: Enum.find_index(options, &(&1 in [:keep, :pass, :done])) || 0

  test "the player plays the bot's turn that they control, and sees its hand" do
    g = until(game(1, 0), &(&1.state.controlled != %{}))
    assert GameSession.controls_bot?(g.state)

    g = until(g, &match?(%{player: 1, by: 0, kind: :priority}, GameSession.decision(&1)))
    assert g.state.active == 1 and g.state.step == :main1
    d = GameSession.decision(g)
    assert GameSession.mine?(d)
    assert Labels.prompt(d, g.state) =~ "For the bot, which you control"

    hand = State.hand(g.state, 1)
    assert hand != [] and Labels.bot_hand(g.state) == hand

    for o <- d.options do
      assert {text, _} = Labels.option(o, d, g.state)
      refute text =~ ~r/card \d+/, text
    end

    # On the page the hand is shown, with the bot's options to click.
    before = Store.get(:game)
    on_exit(fn -> Store.put(:game, before) end)
    Store.put(:game, g)
    {:ok, socket} = GameLive.mount(%{}, %{}, %Phoenix.LiveView.Socket{})
    assert length(socket.assigns.options) == length(d.options)
    html = socket.assigns |> GameLive.render() |> rendered_to_string()
    assert html =~ "For the bot, which you control"
    for o <- hand, do: assert(html =~ ~s(title="#{Plug.HTML.html_escape(o.card.name)}"))

    # What they choose for it is done, by the bot.
    if land = Enum.find_index(d.options, &match?({:play_land, _}, &1)) do
      lands = &Enum.count(&1.state.battlefield, fn o -> o.controller == 1 end)
      assert lands.(GameSession.act(g, land)) == lands.(g) + 1
    end

    # And the turn after is played as ever: the bot's hand is hidden again.
    g = until(g, &(&1.state.turn > g.state.turn))
    refute GameSession.controls_bot?(g.state)
    assert Labels.bot_hand(g.state) == []
  end

  test "a turn of the player's that the bot controls is played without asking them" do
    controlled = {:controlled, 0, 1, :turn}

    # Whenever they're asked something they aren't controlled.
    g =
      until(game(0, 1), fn g ->
        if not g.paused, do: assert(g.state.controlled == %{})
        controlled in g.state.events
      end)

    # Of that turn: no land played, no attack.
    {_, [_ | then]} = g.state.events |> Enum.reverse() |> Enum.split_while(&(&1 != controlled))
    turn = then |> Enum.drop(1) |> Enum.take_while(&(not match?({:turn, _, _}, &1)))
    assert {:step, :main2} in turn
    refute Enum.any?(turn, &match?({:play_land, 0, _, _}, &1))
    refute Enum.any?(turn, &match?({:attack, 0, [_ | _]}, &1))
  end

  test "while the bot searches its library for the player, they look through it" do
    g = until(game(1, 0), &match?(%{player: 1, by: 0}, GameSession.decision(&1)))
    s = g.state
    [card | _] = State.player(s, 1).library
    d = %Decision{player: 1, by: 0, kind: :search, options: [{:search, card.id}], context: %{}}
    {text, _} = Labels.option({:search, card.id}, d, s)
    assert text =~ card.card.name
  end
end
