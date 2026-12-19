defmodule Doppelgang.Events do
  @moduledoc """
  The one place a player's life total changes. `apply/2` takes an event, runs the
  replacement effects that modify it (614), changes the state, and records the event
  (as the tuple `Doppelgang.Triggers` and `Doppelgang.Condition` read).

  Events handled:

    * `{:gain_life, player, n}`, `{:lose_life, player, n}`, `{:pay_life, player, n}`
      (119.3, 119.4): changed, then recorded with the final amount.
    * `{:damage_life, player, n}`: damage to a player (120.3a) makes them lose that
      much life. Not recorded here: the damage event is, and triggers read it as life
      lost.

  Replacement effects are a permanent's `Doppelgang.Card` `replacements`:
  `%{event: :gain_life, whose: :you | :opponent, change: {:plus, n} | {:times, n}}`,
  "If you would gain life, you gain that much life plus 1 instead", "... twice that
  much ...". `whose` is the player the event happens to, from the controller's side.
  When several apply, 616.1 has the affected player order them; here the order is
  fixed in the player's favour: every addition first, then every multiplication.
  Nothing happens (and no replacement applies) for an amount of 0 or less.
  """

  alias Doppelgang.State

  @type event ::
          {:gain_life | :lose_life | :pay_life | :damage_life, integer(), integer()}

  @spec apply(State.t(), event) :: State.t()
  def apply(s, {:gain_life, p, n}) do
    n = replace(s, :gain_life, p, n)
    s |> State.update_player(p, &%{&1 | life: &1.life + n}) |> State.event({:gain_life, p, n})
  end

  def apply(s, {kind, p, n}) when kind in [:lose_life, :pay_life] do
    s |> State.update_player(p, &%{&1 | life: &1.life - n}) |> State.event({kind, p, n})
  end

  def apply(s, {:damage_life, p, n}),
    do: State.update_player(s, p, &%{&1 | life: &1.life - n})

  @doc "`n` after the permanents' replacement effects for `event` happening to player `p`."
  def replace(_s, _event, _p, n) when n <= 0, do: n

  def replace(s, event, p, n) do
    case changes(s.battlefield, event, p, []) do
      [] ->
        n

      changes ->
        plus = for {:plus, k} <- changes, reduce: n, do: (acc -> acc + k)
        for {:times, k} <- changes, reduce: plus, do: (acc -> acc * k)
    end
  end

  defp changes([], _event, _p, acc), do: acc

  defp changes(
         [%{card: %{replacements: [_ | _] = replacements}, controller: c} | rest],
         event,
         p,
         acc
       ) do
    acc =
      for %{event: ^event, whose: whose, change: change} <- replacements,
          whose == :you == (c == p),
          reduce: acc,
          do: (acc -> [change | acc])

    changes(rest, event, p, acc)
  end

  defp changes([_ | rest], event, p, acc), do: changes(rest, event, p, acc)
end
