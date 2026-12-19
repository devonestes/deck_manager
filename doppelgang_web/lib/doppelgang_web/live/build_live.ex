defmodule DoppelgangWeb.BuildLive do
  use Phoenix.LiveView

  alias Doppelgang.{Cube, Deckbuilder}
  alias DoppelgangWeb.{DraftLive, DraftSession, GameSession, Store}

  @basics ["Plains", "Island", "Swamp", "Mountain", "Forest"]

  def mount(_params, _session, socket) do
    case Store.get(:draft) do
      %DraftSession{} = draft ->
        if DraftSession.done?(draft) do
          picks = DraftSession.picks(draft)
          deck = Store.get(:deck) || suggested(picks, draft.values)

          {:ok,
           assign(socket,
             draft: draft,
             picks: picks,
             deck: deck,
             bots: DraftSession.bot_decks(draft)
           )}
        else
          {:ok, push_navigate(socket, to: "/draft")}
        end

      nil ->
        {:ok, push_navigate(socket, to: "/")}
    end
  end

  # The deck builder's suggestion, as indices into the picks plus basic land counts.
  defp suggested(picks, values) do
    built = Deckbuilder.build(picks, values)
    names = Enum.map(built.spells ++ built.lands, & &1.name)

    {chosen, _} =
      picks
      |> Enum.with_index()
      |> Enum.reduce({MapSet.new(), names}, fn {c, i}, {set, left} ->
        if c.name in left, do: {MapSet.put(set, i), List.delete(left, c.name)}, else: {set, left}
      end)

    %{cards: chosen, basics: Map.merge(Map.new(@basics, &{&1, 0}), built.basics)}
  end

  def render(assigns) do
    assigns =
      assign(assigns,
        in_deck:
          for({c, i} <- Enum.with_index(assigns.picks), i in assigns.deck.cards, do: {c, i}),
        side:
          for({c, i} <- Enum.with_index(assigns.picks), i not in assigns.deck.cards, do: {c, i}),
        size: MapSet.size(assigns.deck.cards) + Enum.sum(Map.values(assigns.deck.basics))
      )

    ~H"""
    <header>
      <h1>Build your deck</h1>
      <span class={"pill #{if @size == 40, do: "turn"}"}>{@size} cards</span>
      <span class="mute">{lands(@in_deck, @deck.basics)} lands · {DraftLive.colour_counts(
        Enum.map(@in_deck, &elem(&1, 0))
      )}</span>
      <button phx-click="suggest">Use the suggested deck</button>
      <span class="mute" style="margin-left:auto"><a href="/">home</a></span>
    </header>
    <main class="build">
      <div class="left">
        <div class="panel" style="--grow:1.3">
          <h2>Deck: click a card to move it to the sideboard</h2>
          <DraftLive.piles piles={DraftLive.curve(@in_deck)} click="out" />
        </div>
        <div class="panel">
          <h2>Sideboard: click a card to put it in the deck</h2>
          <DraftLive.piles piles={DraftLive.curve(@side)} click="in" />
        </div>
      </div>
      <div class="side2">
        <div class="panel" style="flex:none">
          <h2>Basic lands</h2>
          <div class="basics">
            <span :for={b <- basics()}>
              <button phx-click="basic" phx-value-name={b} phx-value-d="-1">−</button>
              <span class="count">{b} {@deck.basics[b]}</span>
              <button phx-click="basic" phx-value-name={b} phx-value-d="1">+</button>
            </span>
          </div>
        </div>
        <div class="panel">
          <h2>Play against a bot from your draft</h2>
          <table class="list">
            <tr :for={{seat, deck} <- @bots}>
              <td>Seat {seat}</td>
              <td>{Enum.join(deck.colours)}</td>
              <td class="mute names">
                {Enum.map_join(
                  Enum.take(Enum.sort_by(deck.spells, &(-Map.get(@draft.values, &1.name, 0))), 2),
                  ", ",
                  & &1.name
                )}
              </td>
              <td>
                <button phx-click="play" phx-value-seat={seat} disabled={@size < 40}>Play</button>
              </td>
            </tr>
          </table>
        </div>
      </div>
    </main>
    """
  end

  def basics, do: @basics

  defp lands(in_deck, basics),
    do: Enum.count(in_deck, fn {c, _} -> Cube.land?(c) end) + Enum.sum(Map.values(basics))

  def handle_event("out", %{"id" => i}, socket),
    do: update_deck(socket, &%{&1 | cards: MapSet.delete(&1.cards, String.to_integer(i))})

  def handle_event("in", %{"id" => i}, socket),
    do: update_deck(socket, &%{&1 | cards: MapSet.put(&1.cards, String.to_integer(i))})

  def handle_event("basic", %{"name" => b, "d" => d}, socket),
    do:
      update_deck(
        socket,
        &%{&1 | basics: Map.update!(&1.basics, b, fn n -> max(0, n + String.to_integer(d)) end)}
      )

  def handle_event("suggest", _, socket),
    do:
      update_deck(socket, fn _ -> suggested(socket.assigns.picks, socket.assigns.draft.values) end)

  def handle_event("play", %{"seat" => seat}, socket) do
    seat = String.to_integer(seat)
    {^seat, bot} = List.keyfind(socket.assigns.bots, seat, 0)
    mine = decklist(socket.assigns.picks, socket.assigns.deck)
    # The bot's deck, improved by the deck-strength network (a few seconds); it has only
    # learned the pauper cube, so other cubes' decks are played as built.
    pool = Enum.map(socket.assigns.draft.pools[seat], & &1.name)
    built = Deckbuilder.decklist(bot)

    theirs =
      if Map.get(socket.assigns.draft, :cube, :pauper) == :pauper,
        do: Deckbuilder.improve(built, pool, deck_model()),
        else: built

    name = "the #{Enum.join(bot.colours)} bot (seat #{seat})"
    opts = DoppelgangWeb.Bots.play_opts(Map.get(socket.assigns.draft, :cube, :pauper))

    Store.put(
      :game,
      GameSession.new(mine, theirs, name, :erlang.unique_integer([:positive]), opts)
    )

    Store.put(:rematch, {mine, theirs, name, opts})
    {:noreply, push_navigate(socket, to: "/game")}
  end

  defp decklist(picks, deck) do
    for({c, i} <- Enum.with_index(picks), i in deck.cards, do: c.name) ++
      Enum.flat_map(deck.basics, fn {b, n} -> List.duplicate(b, n) end)
  end

  defp update_deck(socket, fun) do
    deck = fun.(socket.assigns.deck)
    Store.put(:deck, deck)
    {:noreply, assign(socket, deck: deck)}
  end

  defp deck_model do
    case :persistent_term.get({__MODULE__, :deck_model}, nil) do
      nil ->
        model = Doppelgang.DeckModel.load()
        :persistent_term.put({__MODULE__, :deck_model}, model)
        model

      model ->
        model
    end
  end
end
