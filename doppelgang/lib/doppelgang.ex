defmodule Doppelgang do
  @moduledoc """
  A Magic: The Gathering rules engine, built up from first principles one
  card at a time. So far it knows the five basic lands, Savannah Lions,
  Counterspell, Duress, Lightning Bolt and Grizzly Bears (one spell per
  colour, played in the ten two-colour decks of `Doppelgang.Decks`),
  creatures with keyword abilities (`Doppelgang.Characteristics`),
  instants and sorceries with common one-shot effects (`Doppelgang.Card`),
  permanents with triggered abilities (`Doppelgang.Triggers`), and
  permanents with activated abilities (`Doppelgang.Activation`). Random
  decks from the whole pool come from `Doppelgang.Decks.random/2`.

  The engine is a pure function of its state. At every point it can say
  which player it is waiting on and list every legal option
  (`decision/1`); `act/2` takes one of those options and runs the game on
  to the next decision. Nothing else moves the game forward, so whatever
  picks the option (`Doppelgang.Agent`) is the whole of a player:

      state = Doppelgang.new([forests, forests], seed: 1)
      %Doppelgang.Decision{player: 0, kind: :play_or_draw, options: [:play, :draw]} =
        Doppelgang.decision(state)
      {:ok, state} = Doppelgang.act(state, :play)

  Rule numbers in comments refer to the Comprehensive Rules.

  What's covered: shuffling, play or draw, London mulligans, the full turn
  structure, priority and passing, land drops, mana abilities and mana
  emptying, casting spells at instant or sorcery speed (targets, mana costs
  with generic mana, paying them), the stack and resolution, creature spells
  becoming permanents, summoning sickness, countering spells, revealing a
  hand and discarding a chosen card, combat (declaring attackers and
  blockers, dividing damage among blockers, first-strike and regular
  combat damage steps, combat damage), the keyword abilities flying, reach,
  menace, defender, vigilance, haste, first strike, double strike,
  trample, deathtouch, lifelink, indestructible, hexproof and flash,
  damage to players and creatures, creatures dying from lethal damage,
  damage wearing off in cleanup, drawing, gaining and losing life,
  destroying, exiling and returning creatures to hand, tapping, tokens
  (which cease to exist off the battlefield), +1/+1 counters, effects that
  last until end of turn (layers 6 and 7c), discarding cards of a player's
  choice, triggered abilities (enters, dies, attacks and upkeep triggers,
  put on the stack in APNAP order with their targets, removed without
  one), activated abilities (costs of {T}, mana and sacrifice, mana
  abilities on creatures, summoning sickness for {T}), enchantments and
  artifacts, discarding to hand size, and losing at 0 life or by
  drawing from an empty library.
  """

  alias Doppelgang.{Decision, Loop, Resolution, Rules, State, View}

  @type player :: non_neg_integer

  @doc """
  A new game: decks are lists of card names, one per player. Libraries are
  shuffled (103.2) and a random player chooses to play or draw (103.1).
  `seed:` makes the game repeatable. `shuffle: false` leaves each library in
  the order given, top card first, for tests and puzzles. A deck may carry a companion
  (`Doppelgang.Companion`), which its player is offered to reveal if the deck meets its
  condition; `first:` is the player who goes first, whatever the toss and the players would say (for games that are
  compared or learned from by who began); `minimum_deck:` is the least a deck may have in this format (default 40, limited).
  """
  @spec new([[String.t()]], keyword) :: State.t()
  def new([_, _] = decks, opts \\ []) do
    seed = Keyword.get_lazy(opts, :seed, fn -> :erlang.unique_integer([:positive]) end)
    s = State.new(decks, :rand.seed_s(:exsss, seed))
    s = %{s | minimum_deck: Keyword.get(opts, :minimum_deck, s.minimum_deck)}

    s =
      if Keyword.get(opts, :shuffle, true),
        do: Enum.reduce(s.order, s, &State.shuffle_library(&2, &1)),
        else: s

    {coin, rng} = :rand.uniform_s(length(s.order), s.rng)
    s = %{s | rng: rng}

    case opts[:first] do
      nil -> %{s | pending: {:play_or_draw, Enum.at(s.order, coin - 1)}}
      first -> Rules.apply(%{s | pending: {:play_or_draw, first}}, :play)
    end
  end

  @decided {__MODULE__, :decided}

  @doc "The decision the game is waiting on, or `nil` once it's over."
  @spec decision(State.t()) :: Decision.t() | nil
  def decision(%State{} = state) do
    # What it was last asked is kept in the process: every step of a game asks it, then acts on it (`act/2`).
    case Process.get(@decided) do
      {^state, decision} ->
        decision

      _ ->
        decision = Rules.decision(state)
        Process.put(@decided, {state, decision})
        decision
    end
  end

  @doc "Takes one of the current decision's options. Anything else is refused."
  @spec act(State.t(), Decision.action()) :: {:ok, State.t()} | {:error, term}
  def act(%State{} = state, action) do
    case decision(state) do
      nil ->
        {:error, :game_over}

      %Decision{options: options} = decision ->
        cond do
          not legal?(decision, action, options) ->
            {:error, {:illegal, action}}

          match?({:loop, _}, action) and decision.kind == :loop ->
            {:loop, n} = action
            {:ok, Loop.shortcut(state, n, &step/2)}

          true ->
            entry = Loop.entry(state, decision, action)
            {:ok, state |> step(action) |> Loop.record(decision.player, entry)}
        end
    end
  end

  defp step(state, action), do: Rules.apply(acted(state, action), action)

  # A scry or surveil can arrange its cards more ways than are worth listing.
  defp legal?(%Decision{kind: kind, context: %{cards: cards}}, {kind, top, bottom}, _options)
       when kind in [:scry, :surveil],
       do: is_list(top) and is_list(bottom) and Resolution.arranged?(cards, top, bottom)

  defp legal?(_decision, action, options), do: action in options

  defp acted(state, :pass), do: %{state | moment: state.moment + 1}
  defp acted(state, _action), do: %{state | moment: state.moment + 1, loop_resolutions: 0}

  @doc "What `player` can see; see `Doppelgang.View`."
  defdelegate view(state, player), to: View, as: :for_player

  @doc "`nil` while the game is running, then `%{winner:, losers:, turn:}` (winner `nil` for a draw)."
  def result(%State{result: result}), do: result

  @doc "Everything that happened, oldest first."
  def events(%State{events: events}), do: Enum.reverse(events)
end
