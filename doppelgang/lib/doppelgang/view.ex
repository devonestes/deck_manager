defmodule Doppelgang.View do
  @moduledoc """
  What one player can see: their own hand, everything public, and only the
  sizes of hidden zones (opponents' hands, every library), except the top
  cards of their own library they've looked at (`library_top`). Agents get this,
  never the full state, so they can't peek.

  It holds every public part of the state (who has passed, a decision in
  progress, mana pools, land drops), so a full state can be rebuilt from it
  plus a guess at the hidden cards: see `Doppelgang.Determinize`.

  `events` is the game's log, newest first. Everything in it is public: it
  records that a player drew, never what.
  """

  alias Doppelgang.{Card, Characteristics, State}

  # 406.3: a card exiled face down that `p` may not look at.
  defp exiled(cards, p) do
    Enum.map(cards, fn
      %{seers: seers} = o when seers != nil ->
        if p in seers, do: o, else: %{o | card: Card.unknown()}

      o ->
        o
    end)
  end

  # 708.5: only its controller may look at a face-down permanent, one with an ability on the
  # stack or waiting to go there too.
  defp seen(s, p) do
    if Enum.any?(Characteristics.speakers(s), & &1.card.face_down) and
         not State.player_has?(s, p, :sees_face_down),
       do: masked(s.battlefield, p),
       else: s.battlefield
  end

  defp masked(objects, p) do
    Enum.map(objects, fn
      %{card: %{face_down: true}, controller: q} = o when q != p ->
        %{o | card: %{o.card | original: nil}}

      o ->
        o
    end)
  end

  # What was chosen in secret.
  defp secrets(objects, p) do
    Enum.map(objects, fn
      %{secret: true, controller: q} = o when q != p ->
        %{o | chosen_type: nil}

      o ->
        o
    end)
  end

  # 401.5: "Play with the top card of your library revealed"; "You may look at the top card of
  # your library any time".
  defp known_top(s, p, me) do
    revealed =
      top_revealed?(s, p) or
        Enum.any?(Characteristics.saying(s, :looks_at_top), &(&1.controller == p)) or
        Doppelgang.Casting.plays_top(s, p) != nil

    if revealed, do: max(me.known_top, 1), else: me.known_top
  end

  # (`:everyone`: "players play with the top card of their libraries revealed".)
  defp top_revealed?(s, p),
    do:
      Enum.any?(
        Characteristics.saying(s, :top_revealed),
        &(&1.controller == p or &1.card.top_revealed == :everyone)
      )

  # 401.5: what every player sees of `p`'s library.
  defp revealed_top(s, p) do
    if top_revealed?(s, p),
      do: Enum.take(State.player(s, p).library, 1),
      else: []
  end

  def for_player(%State{} = s, p) do
    me = State.player(s, p)

    %{
      player: p,
      turn: s.turn,
      active: s.active,
      step: s.step,
      priority: s.priority,
      passed: s.passed,
      pending: s.pending,
      resume: s.resume,
      attackers: s.attackers,
      attack_targets: s.attack_targets,
      blocks: s.blocks,
      effects: s.effects,
      first_strikers: s.first_strikers,
      order: s.order,
      next_id: s.next_id,
      hand: me.hand,
      sideboard: me.sideboard,
      minimum_deck: s.minimum_deck,
      worths: s.worths,
      environment: s.environment,
      began: s.began,
      restarted: s.restarted,
      most_turns: s.most_turns,
      library_top: Enum.take(me.library, known_top(s, p, me)),
      mana: me.mana,
      lands_played: me.lands_played,
      battlefield: s |> seen(p) |> secrets(p),
      phased_out: s.phased_out,
      layered: s.layered,
      abilities_taken: s.abilities_taken,
      types_changed: s.types_changed,
      speaking: s.speaking,
      statics: s.statics,
      stack: masked(s.stack, p),
      events: s.events,
      event_count: s.event_count,
      trigger_mark: s.trigger_mark,
      triggered: masked(s.triggered, p),
      monarch: s.monarch,
      initiative: s.initiative,
      day_night: s.day_night,
      paint: s.paint,
      retyped: s.retyped,
      impossible: s.impossible,
      controlled: s.controlled,
      extra_upkeeps: s.extra_upkeeps,
      later_upkeeps: s.later_upkeeps,
      upkeeps_after: s.upkeeps_after,
      extra_beginnings: s.extra_beginnings,
      after_beginning: s.after_beginning,
      extra_turns: s.extra_turns,
      normal_turn: s.normal_turn,
      exiled_by: s.exiled_by,
      # What effects showed this player alone of hidden zones.
      seen: Map.get(s.seen, p, []),
      hiding: s.hiding,
      moment: s.moment,
      last_known: s.last_known,
      activated: s.activated,
      exhausted: s.exhausted,
      loop_offer: s.loop_offer,
      players:
        Map.new(s.players, fn {q, player} ->
          {q,
           %{
             life: player.life,
             library: length(player.library),
             library_top: revealed_top(s, q),
             # "Plays with their hand revealed."
             hand_revealed: if(State.hand_revealed?(s, q), do: State.hand(s, q), else: []),
             hand: length(player.hand),
             graveyard: player.graveyard,
             exile: exiled(player.exile, p),
             companion: player.companion,
             brought_in: player.brought_in,
             mana: player.mana,
             creature_mana: player.creature_mana,
             treasure_mana: player.treasure_mana,
             kept_mana: player.kept_mana,
             combat_mana: player.combat_mana,
             lands_played: player.lands_played,
             mulligans: player.mulligans,
             drew_from_empty: player.drew_from_empty,
             lost: player.lost,
             energy: player.energy,
             experience: player.experience,
             has: player.has,
             poison: player.poison,
             rad: player.rad,
             speed: player.speed,
             dungeon: player.dungeon,
             dungeons_completed: player.dungeons_completed,
             speed_turn: player.speed_turn,
             ring: player.ring,
             ring_bearer: player.ring_bearer,
             blessing: player.blessing
           }}
        end)
    }
  end
end
