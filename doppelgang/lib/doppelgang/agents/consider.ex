defmodule Doppelgang.Agents.Consider do
  @moduledoc """
  "What would this play do?": the rule-based agent's way of judging a play
  its rules don't cover (`consider: true`). Where a player would weigh
  doing something against doing nothing (its own main phase or the end of
  the opponent's turn, with the stack empty: `consider_steps:`, default its
  second main phase and their end step, which play as well as adding its
  first main phase at less cost), it imagines each play it
  could make (casting, activating, a card's ability from hand or
  graveyard), lets the rest of the step play out with both sides played by
  the rule-based agent, and judges where that leaves it with the value
  function (`Doppelgang.Value`): the board, the hands and the life totals,
  described by what the cards do, never by which cards they are. It makes
  the best play if that beats passing by `consider_margin:` (default 0.02,
  in chance of winning). `consider_model:` is the value model to judge with
  (a model, or the path of a saved one; default the project's saved model).

  The opponent's hidden cards are guessed from what has been seen
  (`Doppelgang.Determinize`), `consider_worlds:` times (default 1), and
  every play is judged on the same guesses. It needs both decklists.
  """

  alias Doppelgang.{Characteristics, Determinize, Game, Value}
  alias Doppelgang.Agents.Rules

  @max_plays 4

  @doc "The play to make instead of passing, or nil."
  def play(view, options, config) do
    # The rule-based agent judges flashback cards as if they were in hand (`{:cast, id}`):
    # here they're where they really are.
    graveyard = for o <- view.players[view.player].graveyard, do: o.id
    view = %{view | hand: Enum.reject(view.hand, &(&1.id in graveyard))}

    options =
      Enum.map(options, fn
        {:cast, id} -> if id in graveyard, do: {:flashback, id}, else: {:cast, id}
        o -> o
      end)

    with true <- config.consider and config.deck != nil and config.opponent_deck != nil,
         true <- window?(view, config.consider_steps),
         [_ | _] = plays <- plays(view, options) do
      best(view, plays, config)
    else
      _ -> nil
    end
  end

  # Its own main phase, or the end of the opponent's turn (those of them in `steps`): the
  # moments a player looks for something useful to do.
  defp window?(view, steps) do
    view.stack == [] and view.step in steps and
      ((view.active == view.player and view.step in [:main1, :main2]) or
         (view.active != view.player and view.step == :end))
  end

  # Plays worth imagining: one per card or ability, no land plays and no mana abilities.
  defp plays(view, options) do
    options
    |> Enum.filter(fn
      {:cast, _} -> true
      {:cast_with, _, _} -> true
      {:flashback, _} -> true
      {:activate, id, i} -> not mana_ability?(view, id, i)
      {:activate_in_hand, _, _} -> true
      {:activate_in_graveyard, _, _} -> true
      _ -> false
    end)
    |> Enum.uniq_by(&label(view, &1))
    |> Enum.take(@max_plays)
  end

  defp mana_ability?(view, id, i) do
    case Enum.find(view.battlefield, &(&1.id == id)) do
      nil -> false
      o -> match?(%{kind: :mana}, Enum.at(Characteristics.abilities(view, o), i))
    end
  end

  defp label(view, option) do
    id = elem(option, 1)
    zones = view.hand ++ view.battlefield ++ view.players[view.player].graveyard

    case Enum.find(zones, &(&1.id == id)) do
      nil -> option
      o -> put_elem(option, 1, o.card.name)
    end
  end

  defp best(view, plays, config) do
    me = view.player
    them = Enum.find(view.order, &(&1 != me))
    decks = %{me => config.deck, them => config.opponent_deck}
    model = model(config.consider_model)
    rng = :rand.seed_s(:exsss, {view.turn, view.next_id, me + 1})

    {guesses, _} =
      Enum.map_reduce(1..config.consider_worlds, rng, fn _, rng ->
        Determinize.sample(view, decks, rng)
      end)

    value = fn option ->
      scores =
        for s <- guesses do
          case Doppelgang.act(s, option) do
            {:ok, s} -> Value.chance(model, rest_of_step(s, view, decks), me)
            {:error, _} -> nil
          end
        end

      if nil in scores, do: nil, else: Enum.sum(scores) / length(scores)
    end

    passing = value.(:pass)

    case for(p <- plays, v = value.(p), v != nil, do: {p, v}) do
      [] ->
        nil

      scored ->
        {play, v} = Enum.max_by(scored, &elem(&1, 1))
        if passing != nil and v > passing + config.consider_margin, do: play
    end
  end

  # Plays on until the step the choice was made in has ended, both sides played by the
  # rule-based agent (without this lookahead).
  defp rest_of_step(s, view, decks) do
    seats =
      Map.new(s.order, fn p ->
        other = Enum.find(s.order, &(&1 != p))
        {p, {Rules, Rules.init(p, deck: decks[p], opponent_deck: decks[other], consider: false)}}
      end)

    over = fn s -> s.turn != view.turn or s.step != view.step end
    Game.run(s, seats, until: over, max_decisions: 20_000).state
  end

  # The value model: one given, the one saved at a path, or the project's saved model;
  # loaded once.
  defp model(%{} = model), do: model

  defp model(path) do
    case :persistent_term.get({__MODULE__, :model, path}, nil) do
      nil ->
        model = Value.load(path)
        :persistent_term.put({__MODULE__, :model, path}, model)
        model

      model ->
        model
    end
  end
end
