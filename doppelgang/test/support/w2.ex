defmodule Doppelgang.MadeUp do
  @moduledoc """
  Cards for tests that aren't in the engine's lists: read from their text (`card/1`), and put
  where a test wants them.
  """

  alias Doppelgang.{Card, Object, Oracle, State}

  @doc "The card this text describes."
  def card(text) do
    {:ok, attrs, _tokens} = Oracle.parse(text)
    struct!(Card, Map.drop(attrs, [:faces, :stars]))
  end

  @doc "A made-up (or known, by name) card into one of `p`'s zones. Returns `{id, state}`."
  def into(s, p, zone, card) do
    card = if is_binary(card), do: Card.get(card), else: card
    object = %Object{id: s.next_id, card: card, owner: p, controller: p}
    s = %{s | next_id: s.next_id + 1}

    s =
      if zone == :battlefield,
        do: State.put_battlefield(s, s.battlefield ++ [object]),
        else: State.update_player(s, p, &Map.update!(&1, zone, fn cards -> [object | cards] end))

    {object.id, s}
  end
end
