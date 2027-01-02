defmodule Doppelgang.DayNight do
  @moduledoc """
  Day and night (731), with the daybound and nightbound abilities (702.145).

  The game has neither until a permanent with daybound (then it becomes day) or nightbound
  (night) is on the battlefield; then it always has one (`State.day_night`). As each turn's
  untap step begins, it changes with what the player whose turn it was before cast: none, and day
  becomes night; two or more, and night becomes day (502.2, 731.2). Permanents with daybound turn
  to their nightbound faces at night and back by day, at once (702.145c-f), enter that way
  (702.145d), and don't transform for anything else.
  """

  alias Doppelgang.{Card, Characteristics, State}

  @doc "What daybound and nightbound do as the game is now."
  def check(%State{day_night: nil, battlefield: battlefield} = s) do
    # "If it's neither day nor night, it becomes day as ~ enters."
    if Enum.any?(battlefield, &(:brings_day in &1.card.keywords)),
      do: s |> become(:day) |> check_bound(),
      else: check_bound(s)
  end

  def check(s), do: check_bound(s)

  defp check_bound(%State{battlefield: battlefield} = s) do
    case Enum.filter(battlefield, &bound(&1.card)) do
      [] ->
        s

      bound ->
        bound = Enum.reject(bound, &Characteristics.abilities_lost?(s, &1))
        s = begin(s, bound)

        for o <- bound, turned?(bound(o.card), s.day_night), reduce: s do
          s ->
            s
            |> State.update_permanent(o.id, &%{&1 | card: Card.other_face(&1.card)})
            |> State.event({:transform, o.id})
        end
    end
  end

  # 702.145d, 702.145g: with neither, a daybound permanent makes it day, a nightbound one night.
  defp begin(%{day_night: nil} = s, bound) do
    cond do
      Enum.any?(bound, &(bound(&1.card) == :daybound)) -> become(s, :day)
      bound != [] -> become(s, :night)
      true -> s
    end
  end

  defp begin(s, _bound), do: s

  @doc "502.2: as a turn begins, by the spells the player whose turn it was last cast in it."
  def turn(%State{day_night: nil} = s), do: s

  def turn(%State{} = s) do
    cast =
      with [{:turn, _, _} | before] <-
             Enum.drop_while(State.this_game(s), &(not match?({:turn, _, _}, &1))),
           {events, [{:turn, _, p} | _]} <-
             Enum.split_while(before, &(not match?({:turn, _, _}, &1))) do
        Enum.count(events, &match?({:cast, ^p, _, _}, &1))
      else
        _ -> 1
      end

    case {s.day_night, cast} do
      {:day, 0} -> become(s, :night)
      {:night, n} when n >= 2 -> become(s, :day)
      _ -> s
    end
  end

  @doc "\"It becomes night\": from now on, whatever it was."
  def set(%{day_night: now} = s, now), do: s
  def set(s, now), do: become(s, now)

  # 731.1: day becoming night or night day is what triggers, not the game getting its first.
  defp become(%{day_night: before} = s, now) do
    s = State.event(%{s | day_night: now}, {:day_night, now})
    if before == nil, do: s, else: State.event(s, {:day_turns, now})
  end

  @doc "702.145d: the face a card enters the battlefield with at night, or nil for its front."
  def face(%{day_night: :night}, %Card{back: back} = card) when back != nil,
    do: if(bound(card) == :daybound, do: Card.get_any(back))

  def face(_s, _card), do: nil

  @doc "Whether the card has one of the abilities, so that only they transform it (702.145b)."
  def bound?(card), do: bound(card) != nil

  defp bound(%{keywords: keywords}) do
    cond do
      :daybound in keywords -> :daybound
      :nightbound in keywords -> :nightbound
      true -> nil
    end
  end

  defp turned?(:daybound, now), do: now == :night
  defp turned?(:nightbound, now), do: now == :day
end
