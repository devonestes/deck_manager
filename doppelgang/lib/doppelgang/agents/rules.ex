defmodule Doppelgang.Agents.Rules do
  @moduledoc """
  A hand-written agent for burn-and-counter decks. Cards are judged by what
  they do (a damage spell, a counter spell, a land of some colour), not by
  name, so the rules carry over to similar cards.

    * Play or draw: draws (option `play_or_draw:`). In the Bolt and Counterspell
      mirror, drawing won 54% against an otherwise identical agent that played.
    * Mulligan: keeps 2–5 lands in seven; keeps anything after two mulligans.
    * Bottom and discard: gets rid of whatever it has most of. Lands go first
      when it has more than 3 in 7 in hand, or 6 or more counting the
      battlefield.
    * Lands: plays one whenever it can, picking the colour its hand needs
      most (UU for each of up to two counter spells, R for each of up to two
      burn spells).
    * Mana: never taps a land except to pay for a spell, and then only the
      colour the cost asks for.
    * Burn: always at the opponent, never itself, never on top of its own
      spell. Cast when the burn it can cast now is lethal, or when the
      opponent can't counter it: they can't make UU, or card counting says
      they hold no counter spell. Otherwise, cast when the chance they hold a
      counter spell is at most `end_step_risk:` in their end step (default
      1.0, always) or `bolt_risk:` at other times (default 0.0, never).
      Against the agent without counting, these defaults measured best:
      holding Bolts back in the end step scored 41%, and casting them into
      open UU at other times 46–49%.
    * Counter spells: counters the opponent's spell on top of the stack if it
      targets one of its spells, or if it's burn aimed at it that would leave
      it at `counter_at:` life or less (default 6). With two or more counter
      spells in hand it counters every burn spell aimed at it.
    * Card counting (`Doppelgang.Knowledge`) uses the opponent's decklist,
      which `Doppelgang.Game` passes in unless decklists are closed.
      `counting: false` turns it off: it then assumes the opponent always
      holds a counter spell.
  """

  @behaviour Doppelgang.Agent

  alias Doppelgang.{Card, Decision, Knowledge}

  @impl true
  def init(_player, opts) do
    %{
      play_or_draw: Keyword.get(opts, :play_or_draw, :draw),
      counter_at: Keyword.get(opts, :counter_at, 6),
      opponent_deck: Keyword.get(opts, :opponent_deck),
      counting: Keyword.get(opts, :counting, true),
      bolt_risk: Keyword.get(opts, :bolt_risk, 0.0),
      end_step_risk: Keyword.get(opts, :end_step_risk, 1.0)
    }
  end

  @impl true
  def choose(view, %Decision{} = decision, config), do: {decide(view, decision, config), config}

  defp decide(_view, %Decision{kind: :play_or_draw}, config), do: config.play_or_draw

  defp decide(view, %Decision{kind: :mulligan, options: options}, _config) do
    lands = Enum.count(view.hand, &Card.land?(&1.card))
    keep? = view.players[view.player].mulligans >= 2 or lands in 2..5
    if keep? or :mulligan not in options, do: :keep, else: :mulligan
  end

  defp decide(view, %Decision{kind: :bottom}, _config), do: {:bottom, excess(view).id}
  defp decide(view, %Decision{kind: :discard}, _config), do: {:discard, excess(view).id}

  defp decide(view, %Decision{kind: :target, options: options, context: context}, _config) do
    target =
      case context.requirement do
        :any ->
          {:player, opponent(view)}

        :spell ->
          spell =
            Enum.find(view.stack, &(&1.controller != view.player and &1.id != context.spell))

          spell && {:spell, spell.id}
      end

    if {:target, target} in options, do: {:target, target}, else: hd(options)
  end

  defp decide(view, %Decision{kind: :pay, options: options, context: %{cost: cost}}, _config) do
    from_pool = for {:pay, colour} <- options, do: colour

    cond do
      colour = Enum.find(from_pool, &(&1 in cost)) -> {:pay, colour}
      from_pool != [] -> {:pay, hd(from_pool)}
      true -> tap_for(view, options, Enum.find(cost, &is_atom/1))
    end
  end

  defp decide(view, %Decision{kind: :priority, options: options}, config) do
    land_to_play(view, options) || counter_to_cast(view, options, config) ||
      burn_to_cast(view, options, config) || :pass
  end

  ## Priority

  defp land_to_play(view, options) do
    lands = for {:play_land, id} <- options, do: object(view.hand, id)

    if lands != [] do
      hand = Enum.map(view.hand, &role(&1.card))
      sources = my_lands(view) |> Enum.flat_map(&colours/1) |> Enum.frequencies()

      deficit = %{
        U: 2 * min(Enum.count(hand, &(&1 == :counter)), 2) - Map.get(sources, :U, 0),
        R: min(Enum.count(hand, &(&1 == :burn)), 2) - Map.get(sources, :R, 0)
      }

      land =
        Enum.max_by(
          lands,
          &(&1
            |> colours()
            |> Enum.map(fn c -> Map.get(deficit, c, 0) end)
            |> Enum.max(fn -> 0 end))
        )

      {:play_land, land.id}
    end
  end

  defp counter_to_cast(view, options, config) do
    with [top | _] <- view.stack,
         true <- top.controller != view.player,
         true <- threat?(view, top, config),
         id when id != nil <- castable(view, options, :counter) do
      {:cast, id}
    else
      _ -> nil
    end
  end

  defp threat?(view, spell, config) do
    me = view.player
    mine = MapSet.new(for s <- view.stack, s.controller == me, do: s.id)

    damage =
      for {:damage, n, i} <- spell.card.spell.effects,
          Enum.at(spell.targets, i) == {:player, me},
          reduce: 0 do
        total -> total + n
      end

    counters = Enum.count(view.hand, &(role(&1.card) == :counter))

    Enum.any?(spell.targets, fn
      {:spell, id} -> id in mine
      _ -> false
    end) or
      (damage > 0 and (view.players[me].life - damage <= config.counter_at or counters >= 2))
  end

  # The chance the opponent holds a counter spell, by card counting. Without their
  # decklist (or with `counting: false`) it assumes they do.
  defp counter_risk(view, config) do
    if knows_deck?(config),
      do:
        Knowledge.chance_in_hand(
          view,
          opponent(view),
          config.opponent_deck,
          &(role(&1) == :counter)
        ),
      else: 1.0
  end

  defp knows_deck?(config), do: config.counting and config.opponent_deck != nil

  defp burn_to_cast(view, options, config) do
    on_top_of_mine? = match?([%{controller: c} | _] when c == view.player, view.stack)
    id = castable(view, options, :burn)

    if id && not on_top_of_mine? do
      opponent = opponent(view)
      burn = Enum.count(view.hand, &(role(&1.card) == :burn))
      red = available(view, view.player, :R)
      lethal? = view.players[opponent].life <= 3 * min(burn, red)

      risk =
        if available_untapped(view, opponent, :U) >= 2, do: counter_risk(view, config), else: 0.0

      their_end_step? = view.active == opponent and view.step == :end

      cast? =
        cond do
          lethal? or risk == 0.0 -> true
          their_end_step? -> risk <= config.end_step_risk
          true -> risk <= config.bolt_risk
        end

      if cast?, do: {:cast, id}
    end
  end

  defp castable(view, options, role) do
    Enum.find_value(options, fn
      {:cast, id} -> if role(object(view.hand, id).card) == role, do: id
      _ -> nil
    end)
  end

  ## Paying

  defp tap_for(view, options, colour) do
    lands =
      for {:activate, id, _} = option <- options,
          land = object(view.battlefield, id),
          do: {option, colours(land)}

    case Enum.find(lands, fn {_, colours} -> colour in colours end) do
      {option, _} ->
        option

      nil ->
        lands |> Enum.min_by(fn {_, colours} -> if :U in colours, do: 1, else: 0 end) |> elem(0)
    end
  end

  ## Cards

  # Whatever the hand has most of: lands if there are too many, else the most common spell.
  defp excess(view) do
    {lands, spells} = Enum.split_with(view.hand, &Card.land?(&1.card))
    lands_total = length(lands) + length(my_lands(view))

    if lands != [] and
         (lands_total >= 6 or length(lands) * 7 > 3 * length(view.hand) or spells == []),
       do: most_common(lands),
       else: most_common(spells)
  end

  defp most_common(cards),
    do: cards |> Enum.group_by(& &1.card.name) |> Map.values() |> Enum.max_by(&length/1) |> hd()

  defp role(%Card{} = card) do
    effects = if card.spell, do: Enum.map(card.spell.effects, &elem(&1, 0)), else: []

    cond do
      Card.land?(card) -> :land
      :counter in effects -> :counter
      :damage in effects -> :burn
      true -> :other
    end
  end

  defp colours(object),
    do:
      for(
        %{kind: :mana, add: add} <- Card.abilities(object.card),
        colour <- Map.keys(add),
        do: colour
      )

  defp my_lands(view), do: lands(view, view.player)

  defp lands(view, p),
    do: for(o <- view.battlefield, o.controller == p, Card.land?(o.card), do: o)

  defp available_untapped(view, p, colour),
    do: view |> lands(p) |> Enum.count(&(not &1.tapped and colour in colours(&1)))

  defp available(view, p, colour),
    do: available_untapped(view, p, colour) + Map.get(view.mana, colour, 0)

  defp object(objects, id), do: Enum.find(objects, &(&1.id == id))

  defp opponent(view), do: Enum.find(view.order, &(&1 != view.player))
end
