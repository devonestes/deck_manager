defmodule DoppelgangWeb.RestartTest do
  # Not async: the game page's game is the one player's (`Store`), and the recorder's folder.
  use ExUnit.Case, async: false

  import Phoenix.LiveViewTest, only: [rendered_to_string: 1]

  alias Doppelgang.{Card, Decks, Object, State}
  alias DoppelgangWeb.{Cards, GameLive, GameSession, Labels, Recorder, Store}

  @cheap [replay_attacks: false, replay_blocks: false, replay_plays: false, replays: 1]

  # On until `stop?`, passing (or taking the first option), through the table's pauses.
  defp until(g, stop?, n \\ 600) do
    cond do
      stop?.(g) -> g
      n == 0 -> flunk("never got there")
      g.paused -> g |> GameSession.continue() |> until(stop?, n - 1)
      true -> g |> act(index(GameSession.decision(g).options)) |> until(stop?, n - 1)
    end
  end

  defp index(options), do: Enum.find_index(options, &(&1 in [:keep, :pass, :done])) || 0
  defp act(g, i), do: GameSession.act(g, i)

  defp html(g) do
    Store.put(:game, g)
    {:ok, socket} = GameLive.mount(%{}, %{}, %Phoenix.LiveView.Socket{})
    socket.assigns |> GameLive.render() |> rendered_to_string()
  end

  test "the game is restarted at the table and goes on there, as one recorded game" do
    before = Store.get(:game)
    on_exit(fn -> Store.put(:game, before) end)

    g = "WG" |> Decks.get() |> GameSession.new(Decks.get("UR"), "bot", 4, @cheap)

    g =
      until(g, fn %{state: s} = g ->
        s.active == 0 and s.step == :main1 and s.stack == [] and
          match?(%{player: 0, kind: :priority}, GameSession.decision(g))
      end)

    g =
      Map.update!(g, :state, fn s ->
        karn = %Object{
          id: s.next_id,
          card: Card.get("Karn Liberated"),
          owner: 0,
          controller: 0,
          counters: %{loyalty: 14}
        }

        State.put_battlefield(%{s | next_id: s.next_id + 1}, [karn | s.battlefield])
      end)

    d = GameSession.decision(g)
    i = Enum.find_index(d.options, &match?({:activate, _, 2}, &1))
    assert {text, _} = Labels.option(Enum.at(d.options, i), d, g.state)
    assert text =~ "Restart the game"
    turn = g.state.turn

    g = g |> act(i) |> until(&match?(%{player: 0, kind: :mulligan}, GameSession.decision(&1)))
    assert g.state.battlefield == [] and length(State.hand(g.state, 0)) == 7
    assert html(g) =~ "restarted the game"

    g = until(g, &(&1.state.turn == turn + 1 and GameSession.decision(&1).kind == :priority))
    assert g.state.active == 0
    assert html(g) =~ "Turn #{turn + 1}"

    g = until(g, &(GameSession.result(&1) && not &1.paused), 3000)
    assert File.exists?(Path.join([Recorder.dir(), g.record_id, "result.etf"]))
  end

  test "a card the cube's list has under another name is shown with both" do
    Cards.show_env(:vintage_august)
    assert Cards.name("Primeval Titan") == "Primeval Titan (Astral Titan)"
    assert Cards.name("Shock") == "Shock"
    Cards.show_env(:vintage)
    assert Cards.name("Primeval Titan") == "Primeval Titan"
    Cards.show_env(nil)
    assert Cards.name("Primeval Titan") == "Primeval Titan"
  end
end
