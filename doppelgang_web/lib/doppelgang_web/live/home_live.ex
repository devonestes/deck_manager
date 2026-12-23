defmodule DoppelgangWeb.HomeLive do
  use Phoenix.LiveView

  alias DoppelgangWeb.{DraftSession, GameSession, Store}

  def mount(_params, _session, socket) do
    names = Doppelgang.Decks.names()

    {:ok,
     assign(socket,
       draft: Store.get(:draft),
       game: Store.get(:game),
       cubes: for(c <- Doppelgang.Environment.all(), do: {c, DraftSession.ready(c)}),
       decks: names,
       mine: "WG",
       theirs: "UR",
       trophies: Enum.map(Doppelgang.TrophyDecks.list("fdn"), &elem(&1, 0)),
       my_trophy: "random",
       bot_trophy: "random"
     )}
  end

  def render(assigns) do
    ~H"""
    <header>
      <h1>Doppelgang</h1><span class="mute">draft a cube against seven bots, then play one</span>
    </header>
    <main class="scroll">
      <div class="col" style="max-width:560px;gap:14px">
        <div class="panel col">
          <h2>Draft</h2>
          <button
            :for={{cube, {ready, total}} <- @cubes}
            class={if cube == :pauper, do: "primary"}
            phx-click="new_draft"
            phx-value-cube={cube}
          >
            Start a new draft of {Doppelgang.Environment.title(cube)}{if ready < total,
              do:
                " (#{ready} of its #{total} cards so far#{if Doppelgang.Environment.kind(cube) == :cube, do: ", repeated to fill the packs"})"}
          </button>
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
        <div :if={@trophies != []} class="panel col">
          <h2>Trophy deck game</h2>
          <span class="mute">
            Foundations decks top 17lands players drafted to 7 wins (data from 17lands.com, CC BY 4.0)
          </span>
          <form phx-change="pick_trophy" phx-submit="trophy" class="col">
            <label>
              You play
              <select name="mine">
                <option value="random" selected={@my_trophy == "random"}>A random trophy deck</option>
                <option :for={n <- @trophies} selected={n == @my_trophy}>{n}</option>
              </select>
            </label>
            <label>
              The bot plays
              <select name="theirs">
                <option value="random" selected={@bot_trophy == "random"}>
                  A random trophy deck
                </option>
                <option :for={n <- @trophies} selected={n == @bot_trophy}>{n}</option>
              </select>
            </label>
            <button>Play</button>
          </form>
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

  def handle_event("new_draft", %{"cube" => name}, socket) do
    cube =
      case Doppelgang.Environment.parse(name) do
        {:ok, cube} -> cube
        :error -> :pauper
      end

    Store.put(:draft, DraftSession.new(:erlang.unique_integer([:positive]), cube))
    Store.delete(:deck)
    {:noreply, push_navigate(socket, to: "/draft")}
  end

  def handle_event("pick_trophy", %{"mine" => m, "theirs" => t}, socket),
    do: {:noreply, assign(socket, my_trophy: m, bot_trophy: t)}

  def handle_event("trophy", %{"mine" => m, "theirs" => t}, socket) do
    {my_name, mine} = trophy(m)
    {bot_name, theirs} = trophy(t)
    name = "the bot with trophy deck #{bot_name}"
    opts = [env: :fdn] ++ DoppelgangWeb.Bots.play_opts(:fdn)
    game = GameSession.new(mine, theirs, name, :erlang.unique_integer([:positive]), opts)
    Store.put(:game, game)
    Store.put(:rematch, {mine, theirs, name, opts})
    {:noreply, socket |> put_flash(:info, "You play #{my_name}") |> push_navigate(to: "/game")}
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

  # A trophy deck by name, or a random one: `{name, cards}`.
  defp trophy("random"), do: Enum.random(Doppelgang.TrophyDecks.list("fdn"))
  defp trophy(name), do: {name, Doppelgang.TrophyDecks.get("fdn", name)}
end
