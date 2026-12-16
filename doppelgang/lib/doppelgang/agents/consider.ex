defmodule Doppelgang.Agents.Consider do
  @moduledoc """
  "What would this play do?": the rule-based agent's way of judging a play
  its rules don't cover (`consider: true`). Where a player would weigh
  doing something against doing nothing, with the stack empty (the steps in
  `consider_steps:`: by default its own main phases, after blockers are
  declared in either player's combat, and the end of the opponent's turn;
  a main phase counts only on its own turn and the end step only on
  theirs), it imagines each play it
  could make (casting, activating, a card's ability from hand or
  graveyard), lets the rest of the step play out with both sides played by
  the rule-based agent, and judges where that leaves it with the value
  function (`Doppelgang.Value`): the board, the hands and the life totals,
  described by what the cards do, never by which cards they are. It makes
  the best play if that beats passing by `consider_margin:` (default 0.04,
  in chance of winning). `consider_model:` is the value model to judge with
  (a model, or the path of a saved one; default the project's saved model).

  Attacks the same way (`consider_attacks:`, on by default): at the first
  declaration of a combat it weighs the rules' attack against attacking with
  everything, with nothing, and with one creature fewer or one more, and
  attacks with the best if it beats the rules' attack by the margin. Each is
  played out through the opponent's next combat (`attack_horizon:
  :their_combat`, the default), so an attack that leaves it open to the swing
  back is judged after the swing back, or only to the end of its own combat
  (`:combat`). Looking a whole turn ahead, one guess at the opponent's hidden
  cards decides too much, so attacks are judged on `attack_worlds:` guesses
  (default 3).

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

  # The moments a player looks for something useful to do, those of them in `steps`, with the
  # stack empty: its own main phases, the end of the opponent's turn, and any other step of
  # either turn.
  defp window?(view, steps) do
    mine? = view.active == view.player

    view.stack == [] and view.step in steps and
      case view.step do
        main when main in [:main1, :main2] -> mine?
        :end -> not mine?
        _ -> true
      end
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

  @max_attacks 6

  @doc """
  A better attack than `plan` (the attackers' ids), or nil: at the first
  declaration of a combat (`decision`), when `consider_attacks:` is on.
  """
  def attack(view, decision, plan, config) do
    with true <- config.consider and config.consider_attacks,
         true <- config.deck != nil and config.opponent_deck != nil,
         [_ | _] = able <- for({:attack, id} <- decision.options, do: id),
         [_, _ | _] = attacks <- attacks(plan, able) do
      rest =
        if config.attack_horizon == :combat,
          do: &rest_of_combat/3,
          else: &through_their_combat/3

      value = valuer(view, config, rest, config.attack_worlds)

      scored =
        for a <- attacks, v = value.(Enum.map(a, &{:attack, &1}) ++ [:done]), v != nil, do: {a, v}

      planned = Enum.find_value(scored, fn {a, v} -> if a == plan, do: v end)
      {best, v} = Enum.max_by(scored, &elem(&1, 1), fn -> {plan, nil} end)
      if planned != nil and v > planned + config.consider_margin, do: best
    else
      _ -> nil
    end
  end

  # The rules' attack first, then everything, nothing, and one fewer or one more.
  defp attacks(plan, able) do
    plan = Enum.filter(plan, &(&1 in able))

    ([plan, able, []] ++
       for(id <- plan, do: plan -- [id]) ++ for(id <- able, id not in plan, do: plan ++ [id]))
    |> Enum.uniq_by(&Enum.sort/1)
    |> Enum.take(@max_attacks)
  end

  defp best(view, plays, config) do
    value = valuer(view, config, &rest_of_step/3, config.consider_worlds)
    passing = value.([:pass])

    case for(p <- plays, v = value.([p]), v != nil, do: {p, v}) do
      [] ->
        nil

      scored ->
        {play, v} = Enum.max_by(scored, &elem(&1, 1))
        if passing != nil and v > passing + config.consider_margin, do: play
    end
  end

  # How good each course of action (its choices in order) is, by the value model, after
  # `rest` plays on, on the same guesses of the hidden cards.
  defp valuer(view, config, rest, worlds) do
    me = view.player
    them = Enum.find(view.order, &(&1 != me))
    decks = %{me => config.deck, them => config.opponent_deck}
    model = model(config.consider_model)
    rng = :rand.seed_s(:exsss, {view.turn, view.next_id, me + 1})

    {guesses, _} =
      Enum.map_reduce(1..worlds, rng, fn _, rng ->
        Determinize.sample(view, decks, rng)
      end)

    fn actions ->
      scores =
        for s <- guesses do
          case act_all(s, actions) do
            {:ok, s} -> Value.chance(model, rest.(s, view, decks), me)
            :error -> nil
          end
        end

      if nil in scores, do: nil, else: Enum.sum(scores) / length(scores)
    end
  end

  defp act_all(s, []), do: {:ok, s}

  defp act_all(s, [action | rest]) do
    case Doppelgang.act(s, action) do
      {:ok, s} -> act_all(s, rest)
      {:error, _} -> :error
    end
  end

  @combat [
    :beginning_of_combat,
    :declare_attackers,
    :declare_blockers,
    :first_strike_damage,
    :combat_damage,
    :end_of_combat
  ]

  # Plays on until combat is over.
  defp rest_of_combat(s, view, decks) do
    play_until(s, decks, fn s -> s.turn != view.turn or s.step not in @combat end)
  end

  # Plays on through the opponent's next turn up to its second main phase: their attack, and
  # what the attack being judged left to block it.
  defp through_their_combat(s, view, decks) do
    play_until(s, decks, fn s ->
      s.turn > view.turn + 1 or (s.turn == view.turn + 1 and s.step in [:main2, :end, :cleanup])
    end)
  end

  # Plays on until the step the choice was made in has ended, both sides played by the
  # rule-based agent (without this lookahead).
  defp rest_of_step(s, view, decks) do
    play_until(s, decks, fn s -> s.turn != view.turn or s.step != view.step end)
  end

  defp play_until(s, decks, over) do
    seats =
      Map.new(s.order, fn p ->
        other = Enum.find(s.order, &(&1 != p))
        {p, {Rules, Rules.init(p, deck: decks[p], opponent_deck: decks[other], consider: false)}}
      end)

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
