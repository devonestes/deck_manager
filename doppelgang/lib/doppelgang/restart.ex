defmodule Doppelgang.Restart do
  @moduledoc """
  727: an effect restarts the game. The game ends at once with no result, and a new one begins with
  the same players and all the cards in it, wherever they were (727.3): the libraries are
  shuffled, life totals, counters, emblems and effects are gone, and the player whose effect it
  was starts (727.2). The cards an effect leaves in exile stay out of the decks (727.6).

  For everything around the game it is still one: the log goes on (`{:restart, player}`,
  `Doppelgang.State.this_game/1` has what came after it), turns are counted on (`State.began` is
  the last turn before the new game), and so are ids, so nobody takes a card for one it was before.
  Restarting again and again ends too: `most_turns` is raised for the new game, but never past
  `@games` games' worth.
  """

  alias Doppelgang.{Card, Object, Player, Rules, State, Turn}

  @games 3

  @doc """
  The game begun again by the effect of `spell`, up to its first decision. `kept` are the cards left in
  exile (`{owner, id}`), still linked to the source of the effect; `rest`, the instructions that
  follow, wait in `restarted` until just before the first turn (`Doppelgang.Resolution.continue/1`).
  """
  def game(%State{} = s, %Object{controller: first} = spell, kept, rest) do
    {players, {next_id, links}} =
      Enum.map_reduce(Enum.sort(s.order), {s.next_id, %{}}, fn p, acc ->
        player(s, p, kept, acc)
      end)

    order = Enum.drop_while(s.order, &(&1 != first)) ++ Enum.take_while(s.order, &(&1 != first))
    # A game's worth of turns for these decks.
    turns = Turn.most_turns(for {_, player} <- players, do: player.library)
    source = spell.ability && spell.ability.source
    cards = for card <- kept, do: put_elem(card, 1, links[card])

    new = %State{
      players: Map.new(players),
      order: order,
      rng: s.rng,
      next_id: next_id,
      turn: s.turn,
      began: s.turn,
      most_turns: max(s.most_turns, min(s.turn + turns, @games * turns)),
      moment: s.moment,
      events: s.events,
      event_count: s.event_count,
      minimum_deck: s.minimum_deck,
      worths: s.worths,
      environment: s.environment,
      restarted: %{spell: spell, effects: rest},
      exiled_by: if(cards == [], do: %{}, else: %{source => %{cards: cards, until: false}})
    }

    new = State.event(new, {:restart, first})

    # Nothing of the game before triggers in this one.
    %{new | trigger_mark: new.event_count}
    |> then(&Enum.reduce(order, &1, fn p, s -> State.shuffle_library(s, p) end))
    |> Rules.open()
  end

  # Player `p` as they begin a game: with every card they own in the one that ended, as new objects.
  defp player(s, p, kept, {id, links}) do
    old = State.player(s, p)
    stays? = &({p, &1.id} in kept)
    {left, exile} = Enum.split_with(old.exile, stays?)

    phased_out = Enum.flat_map(s.phased_out, &elem(&1, 1))

    elsewhere =
      for o <- s.battlefield ++ phased_out ++ s.stack, o.owner == p, card?(o), do: o

    names =
      Enum.flat_map(
        old.library ++ old.hand ++ old.graveyard ++ exile ++ elsewhere,
        &Object.card_names/1
      )

    {library, id} = Enum.map_reduce(names, id, &new(&1, p, &2))

    {left, {id, links}} =
      Enum.map_reduce(left, {id, links}, fn o, {id, links} ->
        [name] = Object.card_names(o)
        {object, next} = new(name, p, id)
        {object, {next, Map.put(links, {p, o.id}, id)}}
      end)

    # A companion that never came into the game is outside it again, to be revealed or not.
    outside = old.companion ++ old.sideboard

    player = %Player{
      id: p,
      library: library,
      exile: left,
      sideboard: outside,
      brought_in: old.brought_in
    }

    {{p, player}, {id, links}}
  end

  defp card?(o), do: not o.token and not o.copy and o.ability == nil

  defp new(name, p, id),
    do:
      {%Object{
         id: id,
         card: name |> Card.get() |> Card.off_battlefield(),
         owner: p,
         controller: p
       }, id + 1}
end
