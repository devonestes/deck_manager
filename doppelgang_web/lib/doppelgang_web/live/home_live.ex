defmodule DoppelgangWeb.HomeLive do
  use Phoenix.LiveView

  alias DoppelgangWeb.{DraftSession, GameSession, Store}

  def mount(_params, _session, socket) do
    names = Doppelgang.Decks.names()

    {:ok,
     assign(socket,
       draft: Store.get(:draft),
       game: Store.get(:game),
       decks: names,
       mine: "WG",
       theirs: "UR"
     )}
  end

  def render(assigns) do
    ~H"""
    <header>
      <h1>Doppelgang</h1><span class="mute">draft the pauper cube against seven bots, then play one</span>
    </header>
    <main>
      <div class="col" style="max-width:560px;gap:14px">
        <div class="panel col">
          <h2>Draft</h2>
          <button class="primary" phx-click="new_draft">Start a new draft</button>
          <button :if={@draft && !DraftSession.done?(@draft)} phx-click="go" phx-value-to="/draft">
            Continue your draft (pack {DraftSession.round(@draft)}, pick {DraftSession.pick_number(
              @draft
            )})
          </button>
          <button :if={@draft && DraftSession.done?(@draft)} phx-click="go" phx-value-to="/build">
            Build your deck from your last draft
          </button>
        </div>
        <div :if={@game} class="panel col">
          <h2>Game</h2>
          <button phx-click="go" phx-value-to="/game">
            {if GameSession.result(@game), do: "See your last game", else: "Continue your game"} against {@game.bot_name}
          </button>
        </div>
        <div class="panel col">
          <h2>Quick game with constructed decks</h2>
          <form phx-change="pick" phx-submit="quick" class="col">
            <label>
              You play
              <select name="mine">
                <option :for={n <- @decks} selected={n == @mine}>{n}</option>
              </select>
            </label>
            <label>
              The bot plays
              <select name="theirs">
                <option :for={n <- @decks} selected={n == @theirs}>{n}</option>
              </select>
            </label>
            <button>Play</button>
          </form>
        </div>
      </div>
    </main>
    """
  end

  def handle_event("go", %{"to" => to}, socket), do: {:noreply, push_navigate(socket, to: to)}

  def handle_event("new_draft", _, socket) do
    Store.put(:draft, DraftSession.new(:erlang.unique_integer([:positive])))
    Store.delete(:deck)
    {:noreply, push_navigate(socket, to: "/draft")}
  end

  def handle_event("pick", %{"mine" => m, "theirs" => t}, socket),
    do: {:noreply, assign(socket, mine: m, theirs: t)}

  def handle_event("quick", %{"mine" => m, "theirs" => t}, socket) do
    game =
      GameSession.new(
        Doppelgang.Decks.get(m),
        Doppelgang.Decks.get(t),
        "the #{t} bot",
        :erlang.unique_integer([:positive])
      )

    Store.put(:game, game)
    Store.put(:rematch, {Doppelgang.Decks.get(m), Doppelgang.Decks.get(t), "the #{t} bot"})
    {:noreply, push_navigate(socket, to: "/game")}
  end
end
