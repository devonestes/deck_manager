defmodule DoppelgangWeb.BuildLive do
  use Phoenix.LiveView

  alias Doppelgang.{Card, Companion, Cube, Deckbuilder}
  alias DoppelgangWeb.{DraftLive, DraftSession, GameSession, Store}

  @basics ["Plains", "Island", "Swamp", "Mountain", "Forest"]

  def mount(_params, _session, socket) do
    case Store.get(:draft) do
      %DraftSession{} = draft ->
        DoppelgangWeb.Cards.show_env(Map.get(draft, :cube, :pauper))

        if DraftSession.done?(draft) do
          picks = DraftSession.picks(draft)
          # A deck saved before there were companions has none.
          deck = Map.put_new(Store.get(:deck) || suggested(draft, picks), :companion, nil)

          {:ok,
           assign(socket,
             draft: draft,
             picks: picks,
             deck: deck,
             note: nil,
             bots: DraftSession.bot_decks(draft)
           )}
        else
          {:ok, push_navigate(socket, to: "/draft")}
        end

      nil ->
        {:ok, push_navigate(socket, to: "/")}
    end
  end

  # The bots' builder's suggestion.
  defp suggested(draft, picks), do: draft |> DraftSession.build(picks) |> chosen(picks)

  # A built deck as indices into the picks plus basic land counts; `companion` is the index of
  # the card to start the game with outside it, or nil.
  defp chosen(built, picks) do
    names = Enum.map(built.spells ++ built.lands, & &1.name)

    {chosen, _} =
      picks
      |> Enum.with_index()
      |> Enum.reduce({MapSet.new(), names}, fn {c, i}, {set, left} ->
        if c.name in left, do: {MapSet.put(set, i), List.delete(left, c.name)}, else: {set, left}
      end)

    companion = built[:companion] && index(picks, built.companion, chosen)

    %{
      cards: chosen,
      basics: Map.merge(Map.new(@basics, &{&1, 0}), built.basics),
      companion: companion
    }
  end

  # The first copy of `card` among the picks that isn't in the deck.
  defp index(picks, card, in_deck),
    do:
      Enum.find_index(Enum.with_index(picks), fn {c, i} ->
        c.name == card.name and i not in in_deck
      end)

  # Each companion among the picks: which of them it is, whether it's the one chosen, and what
  # in the deck as it is now, but for that card, keeps it from meeting the condition.
  defp companions(picks, deck) do
    for card <- Companion.candidates(picks) do
      i = index(picks, card, deck.cards) || Enum.find_index(picks, &(&1.name == card.name))
      cards = deck_cards(picks, %{deck | cards: MapSet.delete(deck.cards, i)})
      chosen = deck.companion

      %{
        card: card,
        index: i,
        chosen: chosen != nil and Enum.at(picks, chosen).name == card.name,
        met: Companion.met?(card.companion, cards),
        breaking: Companion.breaking(card.companion, cards),
        short: Companion.deck_size(card.companion) - length(cards)
      }
    end
  end

  defp deck_cards(picks, deck),
    do: picks |> decklist(deck) |> Enum.map(&Card.get/1)

  def render(assigns) do
    assigns =
      assign(assigns,
        in_deck:
          for({c, i} <- Enum.with_index(assigns.picks), i in assigns.deck.cards, do: {c, i}),
        side:
          for({c, i} <- Enum.with_index(assigns.picks), i not in assigns.deck.cards, do: {c, i}),
        companions: companions(assigns.picks, assigns.deck),
        size: MapSet.size(assigns.deck.cards) + Enum.sum(Map.values(assigns.deck.basics))
      )

    ~H"""
    <header>
      <h1>Build your deck</h1>
      <span class={"pill #{if @size == 40 or Enum.any?(@companions, &(&1.chosen and &1.met)), do: "turn"}"}>{@size} cards</span>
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
        <div :if={@companions != []} class="panel companions" style="flex:none">
          <h2>Companion: starts outside the game, {"{3}"} puts it into your hand</h2>
          <div :for={c <- @companions} class="companion">
            <DoppelgangWeb.Cards.card card={c.card} />
            <div class="col">
              <b>{c.card.name}</b>
              <span>{Companion.text(c.card)}.</span>
              <span :if={c.met} class="met">Your deck meets this.</span>
              <span :if={!c.met} class="unmet">{unmet(c)}</span>
              <span>
                <button
                  phx-click="companion"
                  phx-value-name={c.card.name}
                  class={if c.chosen, do: "primary"}
                  disabled={!c.met and !c.chosen}
                >
                  {if c.chosen, do: "Your companion (click for none)", else: "Make it your companion"}
                </button>
                <button phx-click="build_for" phx-value-name={c.card.name}>Build for it</button>
              </span>
            </div>
          </div>
          <div :if={@note} class="mute">{@note}</div>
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
                )}{if deck[:companion], do: " · companion #{deck.companion.name}"}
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

  # Why the deck doesn't meet a companion's condition, naming a few of the cards.
  defp unmet(%{breaking: [], short: n}) when n > 0,
    do: "Your deck doesn't meet this: #{n} more #{if n == 1, do: "card", else: "cards"} needed."

  defp unmet(%{breaking: cards}) do
    names = cards |> Enum.map(& &1.name) |> Enum.uniq()
    more = if length(names) > 6, do: " and #{length(names) - 6} more", else: ""

    "Your deck doesn't meet this (#{length(cards)}): " <>
      Enum.join(Enum.take(names, 6), ", ") <> more <> "."
  end

  defp lands(in_deck, basics),
    do: Enum.count(in_deck, fn {c, _} -> Cube.land?(c) end) + Enum.sum(Map.values(basics))

  def handle_event("out", %{"id" => i}, socket),
    do: update_deck(socket, &%{&1 | cards: MapSet.delete(&1.cards, String.to_integer(i))})

  # A companion put in the deck isn't outside the game any more.
  def handle_event("in", %{"id" => i}, socket) do
    i = String.to_integer(i)

    update_deck(socket, fn deck ->
      companion = if deck.companion == i, do: nil, else: deck.companion
      %{deck | cards: MapSet.put(deck.cards, i), companion: companion}
    end)
  end

  # The card starts the game outside it instead of any other; the one chosen, no longer.
  def handle_event("companion", %{"name" => name}, socket) do
    update_deck(socket, fn deck ->
      case Enum.find(companions(socket.assigns.picks, deck), &(&1.card.name == name)) do
        nil -> deck
        %{chosen: true} -> %{deck | companion: nil}
        %{index: i} -> %{deck | companion: i, cards: MapSet.delete(deck.cards, i)}
      end
    end)
  end

  def handle_event("build_for", %{"name" => name}, socket) do
    %{draft: draft, picks: picks} = socket.assigns

    with %{} = card <- Enum.find(picks, &(&1.name == name)),
         %{} = built <- DraftSession.build_for(draft, picks, card) do
      update_deck(socket, fn _ -> chosen(built, picks) end)
    else
      _ -> {:noreply, assign(socket, note: "Your picks have no deck for #{name}.")}
    end
  end

  def handle_event("basic", %{"name" => b, "d" => d}, socket),
    do:
      update_deck(
        socket,
        &%{&1 | basics: Map.update!(&1.basics, b, fn n -> max(0, n + String.to_integer(d)) end)}
      )

  def handle_event("suggest", _, socket),
    do: update_deck(socket, fn _ -> suggested(socket.assigns.draft, socket.assigns.picks) end)

  def handle_event("play", %{"seat" => seat}, socket) do
    seat = String.to_integer(seat)
    {^seat, bot} = List.keyfind(socket.assigns.bots, seat, 0)
    mine = played(socket.assigns.picks, socket.assigns.deck)
    # The bot's deck, improved by the deck-strength network (a few seconds); it has only
    # learned the pauper cube, so other cubes' decks are played as built.
    pool = Enum.map(socket.assigns.draft.pools[seat], & &1.name)
    built = Deckbuilder.decklist(bot)

    theirs =
      if Map.get(socket.assigns.draft, :cube, :pauper) == :pauper,
        do: Deckbuilder.improve(built, pool, deck_model()),
        else: built

    name = "the #{Enum.join(bot.colours)} bot (seat #{seat})"
    env = Map.get(socket.assigns.draft, :cube, :pauper)
    opts = [env: env] ++ DoppelgangWeb.Bots.play_opts(env)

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

  # The deck as it's played, with the companion if one is chosen and the deck meets its
  # condition.
  defp played(picks, deck) do
    name =
      Enum.find_value(companions(picks, deck), &(&1.chosen and &1.met and &1.card.name)) || nil

    Companion.attach(decklist(picks, deck), name)
  end

  defp update_deck(socket, fun) do
    deck = fun.(socket.assigns.deck)
    Store.put(:deck, deck)
    {:noreply, assign(socket, deck: deck, note: nil)}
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
