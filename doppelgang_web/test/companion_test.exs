defmodule DoppelgangWeb.CompanionTest do
  # Not async: the build page's draft and deck are the one player's (`Store`).
  use ExUnit.Case, async: false

  alias Doppelgang.{Card, Companion}
  alias DoppelgangWeb.{BuildLive, DraftSession, GameSession, Labels, Store}

  @lurrus "Lurrus of the Dream-Den"
  @cheap [
    replay_attacks: false,
    replay_blocks: false,
    replay_plays: false,
    replays: 1,
    consider: false
  ]

  setup do
    before = {Store.get(:draft), Store.get(:deck)}

    on_exit(fn ->
      {draft, deck} = before
      Store.put(:draft, draft)
      Store.put(:deck, deck)
    end)
  end

  # A finished draft whose player has 24 Grizzly Bears, a Giant Spider and Lurrus.
  defp drafted do
    pool = List.duplicate("Grizzly Bears", 24) ++ ["Giant Spider", @lurrus]
    pool = Enum.map(pool, &Card.get/1)
    draft = DraftSession.new(1)
    # Pools are kept newest pick first.
    pools = Map.new(0..7, &{&1, Enum.reverse(pool)})
    %{draft | packs: List.duplicate([], 8), rest: [], pools: pools}
  end

  defp page(deck) do
    Store.put(:draft, drafted())
    Store.put(:deck, deck)
    {:ok, socket} = BuildLive.mount(%{}, %{}, %Phoenix.LiveView.Socket{})
    socket
  end

  defp event(socket, name, params) do
    {:noreply, socket} = BuildLive.handle_event(name, params, socket)
    socket
  end

  defp html(socket),
    do:
      socket.assigns
      |> BuildLive.render()
      |> Phoenix.HTML.Safe.to_iodata()
      |> IO.iodata_to_binary()

  @basics %{"Plains" => 0, "Island" => 0, "Swamp" => 0, "Mountain" => 0, "Forest" => 16}

  test "the build page says whether the deck meets a companion's condition, and takes one or none" do
    # A deck saved before there were companions, with the Giant Spider in it.
    page = page(%{cards: MapSet.new([23, 24] ++ Enum.to_list(0..21)), basics: @basics})
    assert html(page) =~ "mana value 2 or less"
    assert html(page) =~ "meet this (1): Giant Spider."

    page = event(page, "out", %{"id" => "24"})
    assert html(page) =~ "Your deck meets this."
    page = event(page, "companion", %{"name" => @lurrus})
    assert page.assigns.deck.companion != nil and html(page) =~ "Your companion"
    page = event(page, "companion", %{"name" => @lurrus})
    assert page.assigns.deck.companion == nil

    # Put in the deck, it breaks its own condition and isn't outside it any more.
    page = page |> event("companion", %{"name" => @lurrus}) |> event("in", %{"id" => "25"})
    assert page.assigns.deck.companion == nil

    page = event(page, "build_for", %{"name" => @lurrus})
    assert page.assigns.deck.companion == 25 and html(page) =~ "Your deck meets this."
  end

  test "in the game both companions are shown, and {3} puts the player's into their hand" do
    deck =
      Companion.attach(
        List.duplicate("Forest", 25) ++ List.duplicate("Grizzly Bears", 15),
        @lurrus
      )

    game = GameSession.new(deck, deck, "bot", 3, @cheap)

    {game, labels} =
      Enum.reduce_while(1..600, {game, []}, fn _, {game, labels} ->
        decision = GameSession.decision(game)

        cond do
          game.paused ->
            {:cont, {GameSession.continue(game), labels}}

          decision == nil ->
            {:halt, {game, labels}}

          i = Enum.find_index(decision.options, &match?({:take_companion, _}, &1)) ->
            {label, id} = Labels.option(Enum.at(decision.options, i), decision, game.state)
            assert [%{id: ^id}] = GameSession.view(game).players[0].companion
            {:halt, {GameSession.act(game, i), [label]}}

          true ->
            i = Enum.find_index(decision.options, &match?({:play_land, _}, &1)) || 0
            {:cont, {GameSession.act(game, i), labels}}
        end
      end)

    assert labels == ["Pay {3}: put your companion, #{@lurrus}, into your hand"]
    view = GameSession.view(game)
    assert [%{card: %{name: @lurrus}}] = view.players[1].companion
    assert view.players[0].companion == [] and Enum.any?(view.hand, &(&1.card.name == @lurrus))
    log = Enum.map(Labels.events(game.state, 500), &elem(&1, 0))
    assert "You revealed #{@lurrus} as a companion" in log
    assert "You put the companion #{@lurrus} into your hand" in log
  end

  test "a table saved before there were companions still loads" do
    game =
      GameSession.new(
        List.duplicate("Forest", 40),
        List.duplicate("Forest", 40),
        "bot",
        1,
        @cheap
      )

    old =
      update_in(game.state.players, fn players ->
        Map.new(players, fn {p, player} ->
          {p, Map.drop(player, [:companion, :sideboard, :brought_in])}
        end)
      end)

    game = old |> Store.current() |> GameSession.upgrade()
    assert GameSession.view(game).players[0].companion == []
    assert GameSession.act(game, 0)
  end
end
