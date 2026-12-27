defmodule Doppelgang.Draws do
  @moduledoc """
  What permanents do to the cards a player would draw (121, 614): how many an instruction
  has them draw, whether they can draw at all, and what happens instead.

  Each is one of a permanent's `Doppelgang.Card` `replacements`, `whose` being the player
  who would draw, from its controller's side (`:you`, `:opponent` or `:any`):

    * `%{event: :draw, whose: who, change: {:plus, n}}`: "if you would draw one or more
      cards, you draw that many cards plus one instead", of the cards one instruction draws
      (`number/3`)
    * `%{event: :draw_card, whose: who, limit: n}`: "each opponent can't draw more than one
      card each turn" (`allowed?/2`; 121.3: a draw that can't happen isn't replaced)
    * `%{event: :draw_card, whose: who, instead: effects}`: what its controller does instead
      of the player drawing a card (`instead/2`), with `except: :first_in_draw_step` ("except
      the first one they draw in each of their draw steps") or `condition: condition`

  616.1: when several replace the same draw the player who would draw chooses one; here one
  that wins them the game comes first. Dredge (702.52a), which that player may choose, is
  asked about before (`Doppelgang.State.dredgeable/2`).
  """

  alias Doppelgang.{Characteristics, Condition, Events, State}

  @doc "How many cards `p` draws when told to draw `n`."
  def number(s, p, n) do
    # "Except the first one you draw in each of your draw steps": that one apart.
    if n > 0 and first_in_draw_step?(s.events, p, s.active, 0) and excepting?(s, p),
      do: 1 + Events.replace(s, :draw, p, n - 1),
      else: Events.replace(s, :draw, p, n)
  end

  defp excepting?(s, p) do
    Enum.any?(Characteristics.saying(s, :replacements), fn o ->
      o.controller == p and
        Enum.any?(o.card.replacements, &match?(%{event: :draw, except: :first_in_draw_step}, &1))
    end)
  end

  @doc "Whether `p` can draw a card now."
  def allowed?(s, p) do
    case for({%{limit: n}, _source} <- replacements(s, p), do: n) do
      [] -> true
      limits -> drawn_this_turn(s.events, p) < Enum.min(limits)
    end
  end

  @doc "What happens instead of `p` drawing a card: `{effects, source}`, or nil."
  def instead(s, p) do
    s
    |> replacements(p)
    |> Enum.filter(fn {r, source} ->
      Map.has_key?(r, :instead) and
        not (r[:except] == :first_in_draw_step and first_in_draw_step?(s.events, p, s.active, 0)) and
        Condition.holds?(s, r[:condition], source.controller, source)
    end)
    |> Enum.sort_by(fn {%{instead: effects}, source} ->
      not (source.controller == p and {:win_game, :you} in effects)
    end)
    |> List.first()
    |> case do
      nil -> nil
      {%{instead: effects}, source} -> {effects, source}
    end
  end

  @doc """
  Whether a card `p` draws is the first they draw in their draw step, with `drawn` cards
  drawn in that step among `events` (newest first): 0 before it's drawn, 1 once it has been.
  """
  def first_in_draw_step?(events, p, active, drawn) do
    {step, before} = Enum.split_while(events, &(not match?({:step, _}, &1)))

    p == active and match?([{:step, :draw} | _], before) and
      Enum.count(step, &(&1 == {:draw, p})) == drawn
  end

  defp drawn_this_turn(events, p),
    do: Enum.count(State.this_turn(%{events: events}), &(&1 == {:draw, p}))

  defp replacements(s, p) do
    for %{card: %{replacements: [_ | _] = replacements}, controller: c} = source <-
          Characteristics.saying(s, :replacements),
        %{event: :draw_card, whose: whose} = r <- replacements,
        whose == :any or whose == :you == (c == p),
        do: {r, source}
  end
end
