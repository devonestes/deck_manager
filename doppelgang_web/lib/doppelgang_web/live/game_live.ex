defmodule DoppelgangWeb.GameLive do
  use Phoenix.LiveView
  import DoppelgangWeb.Cards

  alias Doppelgang.Characteristics
  alias DoppelgangWeb.{GameSession, Labels, Store}

  @me 0
  @bot 1
  # How long the table shows each of the bot's moves before going on, in ms.
  @pace 1200

  def mount(_params, _session, socket) do
    # A runaway bot game kills this page, not the server.
    Doppelgang.GameGuard.limit_heap()

    case Store.get(:game) do
      nil ->
        {:ok, push_navigate(socket, to: "/")}

      game ->
        game = GameSession.upgrade(game)
        show_env(game.env)

        {:ok,
         socket
         |> assign(
           focus: nil,
           zone: nil,
           flagging: false,
           note: "",
           flagged: nil,
           timer: nil,
           resigning: false
         )
         |> show(game)}
    end
  end

  # Everything the page shows, worked out once per change.
  defp show(socket, game) do
    Store.put(:game, game)
    state = game.state
    view = GameSession.view(game)
    decision = GameSession.decision(game)
    objects = Labels.objects(state)

    options =
      if GameSession.mine?(decision) do
        decision.options
        |> Enum.with_index()
        |> Enum.map(fn {o, i} ->
          {text, id} = Labels.option(o, decision, state, objects)
          %{index: i, text: text, id: id, mana: GameSession.mana_ability?(state, o)}
        end)
      else
        []
      end

    assign(socket,
      me: @me,
      game: game,
      state: state,
      view: view,
      decision: decision,
      bot_hand: Labels.bot_hand(state),
      options: options,
      # Cards the decision shows that aren't on the table already (a revealed hand).
      revealed:
        if(GameSession.mine?(decision),
          do: Enum.reject(Labels.revealed(decision), &Map.has_key?(objects, &1.id)),
          else: []
        ),
      clickable: MapSet.new(for o <- options, o.id, do: o.id),
      result: GameSession.result(game),
      moves:
        if(socket.assigns[:flagging], do: Enum.take(GameSession.bot_moves(game), 10), else: []),
      log: Labels.events(state),
      last_move: last_move(game)
    )
    |> go_on(game)
  end

  # After a pause for one of the bot's moves, goes on once the player has seen it.
  defp go_on(socket, %{paused: true}) do
    if connected?(socket) and socket.assigns[:timer] == nil,
      do: assign(socket, timer: Process.send_after(self(), :continue, @pace)),
      else: socket
  end

  defp go_on(socket, _game), do: socket

  # The bot's latest move this turn or last, in words.
  defp last_move(game) do
    case GameSession.bot_moves(game) do
      [%{turn: turn} = move | _] when turn >= game.state.turn - 1 -> Labels.bot_move(move)
      _ -> nil
    end
  end

  def handle_info(:continue, socket) do
    game = GameSession.continue(socket.assigns.game)
    {:noreply, socket |> assign(timer: nil) |> show(game)}
  end

  def render(assigns) do
    ~H"""
    <header>
      <h1>You vs {@game.bot_name}</h1>
      <span class="pill turn">Turn {@state.turn}</span>
      <span class="pill">{Labels.step(@state.step)}</span>
      <span class="mute">{if @state.active == @me, do: "your turn", else: "their turn"}</span>
      <label class="mute" style="margin-left:auto">
        <input type="checkbox" phx-click="auto_pay" checked={@game.auto_pay} /> pay mana for me
      </label>
      <button :if={!@result && !@resigning} phx-click="resigning">Resign</button>
      <span :if={!@result && @resigning}>
        Give up this game? <button class="primary" phx-click="resign">Resign</button>
        <button phx-click="resigning">Play on</button>
      </span>
      <a href="/">home</a>
    </header>
    <main class="game">
      <div class="layout">
        <div class="table">
          <.bar view={@view} p={1} label={@game.bot_name} />
          <div class={"hand opp#{if @bot_hand != [], do: " shown"}"}>
            <.card
              :for={o <- @bot_hand}
              card={o.card}
              class={classes(o, assigns)}
              click="card"
              value={o.id}
            />
            <div :for={_ <- 1..(@view.players[1].hand - length(@bot_hand))//1} class="card back">
            </div>
          </div>
          <.row objects={them(@view, :lands)} state={@state} {assigns_for_row(assigns)} class="lands" />
          <.row objects={them(@view, :other)} state={@state} {assigns_for_row(assigns)} class="" />
          <div class="divider"></div>
          <.row objects={mine(@view, :other)} state={@state} {assigns_for_row(assigns)} class="" />
          <.row objects={mine(@view, :lands)} state={@state} {assigns_for_row(assigns)} class="lands" />
          <.bar view={@view} p={0} label="You" />
          <div
            class="hand"
            style={"--units:#{max(length(@view.hand), 1)};--gaps:#{max(length(@view.hand) - 1, 0) * 6}px"}
          >
            <.card
              :for={o <- @view.hand}
              card={o.card}
              class={classes(o, assigns)}
              click="card"
              value={o.id}
            />
          </div>
        </div>
        <div class="side">
          <div :if={companions(@view) != []} class="panel">
            <h2>Outside the game: companions</h2>
            <div class="stack">
              <.card
                :for={{o, p} <- companions(@view)}
                card={o.card}
                class={classes(o, assigns)}
                click="card"
                value={o.id}
              >
                <span class="badge pt">{if p == @me, do: "yours", else: "the bot's"}</span>
              </.card>
            </div>
          </div>
          <div :if={@view.stack != []} class="panel">
            <h2>Stack (top first)</h2>
            <div class="stack">
              <.card
                :for={o <- @view.stack}
                card={o.card}
                class={classes(o, assigns)}
                click="card"
                value={o.id}
              >
                <span class="badge pt">{if o.controller == @me, do: "you", else: "bot"}{if o.ability,
                  do: " · ability"}</span>
              </.card>
            </div>
          </div>
          <div class="panel">
            <div :if={@result} class="col">
              <div class={if @result.winner == @me, do: "win", else: "lose"}>
                {if @result.winner == @me,
                  do: "You won!",
                  else: if(@result.winner == nil, do: "A draw", else: "You lost")}
              </div>
              <button class="primary" phx-click="rematch">Rematch</button>
              <a href="/build">Back to your deck</a>
            </div>
            <div :if={@last_move && !@result} class="bot-move">
              <span class="mute">{@game.bot_name}:</span> {@last_move}
            </div>
            <div :if={!@result && @game.paused} class="mute">
              {@game.bot_name} is playing… <a href="#" phx-click="skip">skip ahead</a>
            </div>
            <div :if={!@result && GameSession.mine?(@decision) && !@game.paused}>
              <div class="prompt">{Labels.prompt(@decision, @state)}</div>
              <div :if={seen = Labels.seen(@state)} class="seen">{seen}</div>
              <div :if={@revealed != []} class="stack">
                <.card
                  :for={o <- @revealed}
                  card={o.card}
                  class={classes(o, assigns)}
                  click="card"
                  value={o.id}
                />
              </div>
              <div :if={@focus} class="mute" style="margin-bottom:6px">
                Options for this card · <a href="#" phx-click="unfocus">show all</a>
              </div>
              <div class="opts">
                <button
                  :for={o <- visible(@options, if(@game.auto_pay, do: @focus, else: @focus || :all))}
                  phx-click="opt"
                  phx-value-i={o.index}
                  class={if o.text in ["Pass", "Done", "Keep"], do: "primary"}
                >
                  {o.text}
                </button>
              </div>
            </div>
          </div>
          <div class="panel flags">
            <a :if={!@flagging} href="#" phx-click="flagging">Flag a bot move…</a>
            <div :if={@flagging} class="col">
              <h2>
                Flag a bot move <a href="#" phx-click="flagging">close</a>
              </h2>
              <form phx-change="note" onsubmit="return false">
                <input
                  name="note"
                  value={@note}
                  placeholder="What should it have done? (optional)"
                  autocomplete="off"
                />
              </form>
              <div :if={@moves == []} class="mute">No moves of the bot's in the last turns.</div>
              <div :for={{m, i} <- Enum.with_index(@moves)} class="move">
                <span>
                  <span class="mute">Turn {m.turn}, {Labels.step(m.step)}:</span> {Labels.bot_move(m)}
                </span>
                <button phx-click="flag" phx-value-i={i}>Flag</button>
              </div>
            </div>
            <div :if={@flagged} class="mute">{@flagged}</div>
          </div>
          <div :if={@zone} class="panel">
            <h2>
              {@zone_label} <a href="#" phx-click="zone" phx-value-p="" phx-value-z="">close</a>
            </h2>
            <div class="pool">
              <.card :for={o <- zone_cards(@view, @zone)} card={o.card} />
            </div>
          </div>
          <div class="panel grow">
            <h2>Log</h2>
            <div class="log">
              <div :for={{text, mine} <- @log} class={if mine, do: "me"}>{text}</div>
            </div>
          </div>
        </div>
      </div>
    </main>
    """
  end

  defp assigns_for_row(assigns),
    do: %{clickable: assigns.clickable, focus: assigns.focus, view: assigns.view}

  attr :objects, :list
  attr :state, :any
  attr :clickable, :any
  attr :focus, :any
  attr :view, :any
  attr :class, :string

  defp row(assigns) do
    groups = stacks(assigns.objects, assigns)
    assigns = assign(assigns, groups: groups, fit: fit(groups))

    ~H"""
    <div class={"row #{@class}"} style={@fit}>
      <div
        :for={g <- @groups}
        class={"slot #{if List.last(g).tapped, do: "tapped"}"}
        style={"--k:#{length(g) - 1}"}
      >
        <.card
          :for={{o, j} <- Enum.with_index(g)}
          card={o.card}
          token={o.token}
          class={classes(o, assigns)}
          click="card"
          value={o.id}
          style={"--j:#{j}"}
        >
          <span :if={creature?(@state, o)} class="badge pt">{pt(@state, o)}</span>
          <span :if={planeswalker?(@state, o)} class="badge pt loyalty">{loyalty(o)}</span>
          <span :if={counters(o) != ""} class="badge ctr">{counters(o)}</span>
          <span :if={o.damage > 0} class="badge dmg">{o.damage}</span>
        </.card>
        <span :if={length(g) > 1 and not attached?(g)} class="badge n">×{length(g)}</span>
      </div>
    </div>
    """
  end

  # Lands that look and act the same (same card, both tapped or both untapped, nothing on
  # them, the same to click) share a slot; everything else stands alone, under the Auras and
  # Equipment attached to it, which peek out above it.
  defp stacks(objects, assigns) do
    attached = Enum.group_by(assigns.view.battlefield, & &1.attached_to)

    key = fn o ->
      if :land in o.card.types and :creature not in o.card.types and o.damage == 0 and
           counters(o) == "" and assigns.focus != o.id and not Map.has_key?(attached, o.id),
         do: {o.card.name, o.token, o.tapped, o.id in assigns.clickable},
         else: {:alone, o.id}
    end

    groups = Enum.group_by(objects, key)

    objects
    |> Enum.map(key)
    |> Enum.uniq()
    |> Enum.map(fn
      {:alone, id} = k -> Map.get(attached, id, []) ++ Map.fetch!(groups, k)
      k -> Map.fetch!(groups, k)
    end)
  end

  defp attached?(group), do: Enum.any?(group, &(&1.attached_to != nil))

  # The row's width in card widths and gaps, so CSS can shrink its cards to fit the table.
  defp fit(groups) do
    units =
      groups
      |> Enum.map(fn g ->
        # Tapped stacks grow sideways by min(.15 per card, .4) card widths (see the CSS).
        if List.last(g).tapped, do: 1.4 + min(0.15 * (length(g) - 1), 0.4), else: 1.0
      end)
      |> Enum.sum()

    "--units:#{Float.round(max(units, 1.0), 2)};--gaps:#{max(length(groups) - 1, 0) * 6}px"
  end

  attr :view, :map
  attr :p, :integer
  attr :label, :string

  defp bar(assigns) do
    assigns = assign(assigns, :pl, assigns.view.players[assigns.p])

    ~H"""
    <div class="bar">
      <span class="life">{@pl.life}</span>
      <span class="who">{@label}</span>
      <span class="pill">hand {if @p == 0, do: length(@view.hand), else: @pl.hand}</span>
      <span class="pill">library {@pl.library}</span>
      <a href="#" class="pill" phx-click="zone" phx-value-p={@p} phx-value-z="graveyard">
        graveyard {length(@pl.graveyard)}
      </a>
      <a
        :if={@pl.exile != []}
        href="#"
        class="pill"
        phx-click="zone"
        phx-value-p={@p}
        phx-value-z="exile"
      >
        exile {length(@pl.exile)}
      </a>
      <span :if={pool(@pl.mana) != ""} class="pill">mana {pool(@pl.mana)}</span>
      <span :if={Map.get(@pl, :energy, 0) > 0} class="pill">energy {@pl.energy}</span>
      <span :if={Map.get(@pl, :ring, 0) > 0} class="pill">
        the Ring {@pl.ring}/4{ring_bearer(@view, @pl)}
      </span>
    </div>
    """
  end

  # 701.54a: the player's Ring-bearer, while it's on the battlefield under their control.
  defp ring_bearer(view, pl) do
    case Enum.find(view.battlefield, &(&1.id == Map.get(pl, :ring_bearer))) do
      nil -> ""
      o -> ", Ring-bearer " <> o.card.name
    end
  end

  # 702.139a: the companions still outside the game, the player's first, with whose they are.
  defp companions(view),
    do: for(p <- [@me, @bot], o <- view.players[p].companion, do: {o, p})

  defp them(view, kind), do: split(view, @bot, kind)
  defp mine(view, kind), do: split(view, @me, kind)

  # Attached Auras and Equipment are left out: they're shown with what they're attached to,
  # on its side of the table (`stacks/2`).
  defp split(view, p, kind) do
    hosts = MapSet.new(view.battlefield, & &1.id)

    view.battlefield
    |> Enum.filter(&(&1.controller == p))
    |> Enum.reject(&(&1.attached_to in hosts))
    |> Enum.filter(fn o ->
      land? = :land in o.card.types and :creature not in o.card.types
      if kind == :lands, do: land?, else: not land?
    end)
  end

  defp classes(o, assigns) do
    [
      o.id in assigns.clickable && "opt",
      assigns.focus == o.id && "focus",
      o.id in assigns.view.attackers && "attacking",
      Enum.any?(assigns.view.blocks, fn {b, _} -> b == o.id end) && "blocking",
      Map.get(o, :summoning_sick) && "sick"
    ]
    |> Enum.filter(& &1)
    |> Enum.join(" ")
  end

  defp creature?(state, o), do: :creature in Characteristics.types(state, o)

  # 306.5b: a planeswalker's loyalty, where a creature shows its power and toughness.
  defp planeswalker?(state, o),
    do: :planeswalker in Characteristics.types(state, o) and not creature?(state, o)

  defp loyalty(o), do: "◆#{Map.get(o.counters, :loyalty, 0)}"

  defp pt(state, o) do
    {p, t} = Characteristics.power_toughness(state, o)
    "#{p}/#{t}"
  end

  defp counters(o) do
    o.counters
    |> Enum.filter(fn {k, n} -> n > 0 and k != :loyalty end)
    |> Enum.map_join(" ", fn
      {:p1p1, n} -> "+#{n}"
      {:m1m1, n} -> "−#{n}"
      {k, n} -> "#{n} #{k}"
    end)
  end

  defp pool(mana) when is_map(mana),
    do:
      mana
      |> Enum.filter(fn {_, n} -> is_integer(n) and n > 0 end)
      |> Enum.map_join("", fn {c, n} ->
        String.duplicate(DoppelgangWeb.Labels.pool_symbol(c), n)
      end)

  defp pool(_), do: ""

  # Making mana by hand is there on the land itself; the list keeps to real moves.
  defp visible(options, nil), do: Enum.reject(options, & &1.mana)

  defp visible(options, :all), do: options

  defp visible(options, focus) do
    case Enum.filter(options, &(&1.id == focus)) do
      [] -> options
      some -> some
    end
  end

  defp zone_cards(view, {p, zone}), do: Map.fetch!(view.players[p], zone)

  def handle_event("opt", %{"i" => i}, socket), do: act(socket, String.to_integer(i))

  def handle_event("card", %{"id" => id}, socket) do
    id = String.to_integer(id)

    case Enum.filter(socket.assigns.options, &(&1.id == id)) do
      [one] -> act(socket, one.index)
      [] -> {:noreply, socket}
      _ -> {:noreply, assign(socket, focus: id)}
    end
  end

  def handle_event("unfocus", _, socket), do: {:noreply, assign(socket, focus: nil)}

  def handle_event("flagging", _, socket) do
    socket = assign(socket, flagging: !socket.assigns.flagging, flagged: nil)
    {:noreply, show(socket, socket.assigns.game)}
  end

  def handle_event("note", %{"note" => note}, socket), do: {:noreply, assign(socket, note: note)}

  def handle_event("flag", %{"i" => i}, socket) do
    move = Enum.at(socket.assigns.moves, String.to_integer(i))
    path = DoppelgangWeb.Flags.save(socket.assigns.game, move, socket.assigns.note)

    {:noreply,
     assign(socket,
       flagging: false,
       note: "",
       moves: [],
       flagged: "Flagged “#{Labels.bot_move(move)}”, saved as #{Path.basename(path)}."
     )}
  end

  def handle_event("zone", %{"p" => ""}, socket), do: {:noreply, assign(socket, zone: nil)}

  def handle_event("zone", %{"p" => p, "z" => z}, socket) do
    p = String.to_integer(p)
    zone = if z == "exile", do: :exile, else: :graveyard
    label = "#{if p == @me, do: "Your", else: "The bot's"} #{z}"
    {:noreply, assign(socket, zone: {p, zone}, zone_label: label)}
  end

  def handle_event("auto_pay", _, socket) do
    game = %{socket.assigns.game | auto_pay: !socket.assigns.game.auto_pay}
    {:noreply, show(socket, game)}
  end

  def handle_event("skip", _, socket) do
    if t = socket.assigns.timer, do: Process.cancel_timer(t)
    game = GameSession.finish_moves(socket.assigns.game)
    {:noreply, socket |> assign(timer: nil) |> show(game)}
  end

  def handle_event("resigning", _, socket),
    do: {:noreply, assign(socket, resigning: !socket.assigns.resigning)}

  def handle_event("resign", _, socket) do
    if t = socket.assigns.timer, do: Process.cancel_timer(t)
    game = GameSession.resign(socket.assigns.game)
    {:noreply, socket |> assign(timer: nil, resigning: false, focus: nil) |> show(game)}
  end

  def handle_event("rematch", _, socket) do
    {mine, theirs, name, opts} =
      case Store.get(:rematch) do
        {mine, theirs, name} -> {mine, theirs, name, []}
        rematch -> rematch
      end

    game = GameSession.new(mine, theirs, name, :erlang.unique_integer([:positive]), opts)
    {:noreply, socket |> assign(focus: nil) |> show(game)}
  end

  defp act(socket, index) do
    game = GameSession.act(socket.assigns.game, index)
    {:noreply, socket |> assign(focus: nil) |> show(game)}
  end
end
