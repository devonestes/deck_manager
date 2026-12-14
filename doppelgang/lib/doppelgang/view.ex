defmodule Doppelgang.View do
  @moduledoc """
  What one player can see: their own hand and mana, public zones, and only
  the sizes of hidden zones (opponents' hands, every library). Agents get
  this, never the full state, so they can't peek.
  """

  alias Doppelgang.State

  def for_player(%State{} = s, p) do
    me = State.player(s, p)

    %{
      player: p,
      turn: s.turn,
      active: s.active,
      step: s.step,
      priority: s.priority,
      order: s.order,
      hand: me.hand,
      mana: me.mana,
      lands_played: me.lands_played,
      battlefield: s.battlefield,
      stack: s.stack,
      players:
        Map.new(s.players, fn {q, player} ->
          {q,
           %{
             life: player.life,
             library: length(player.library),
             hand: length(player.hand),
             graveyard: player.graveyard,
             mulligans: player.mulligans
           }}
        end)
    }
  end
end
