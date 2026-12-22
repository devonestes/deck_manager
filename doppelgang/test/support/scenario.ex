defmodule Doppelgang.Scenario do
  @moduledoc """
  Helpers for tests that set up a position and play it out by hand.

  `start/1` gives a game where both players kept and the starting player
  (`first`) is in their first upkeep. Libraries are unshuffled and full of
  Plains unless decks are given. `put/4` and `give/3` place cards straight
  onto the battlefield or into a hand: test setup that skips the rules.
  """

  import ExUnit.Assertions

  alias Doppelgang.{Card, Object, State}

  def act!(s, action) do
    assert action in Doppelgang.decision(s).options,
           "#{inspect(action)} isn't an option: #{inspect(Doppelgang.decision(s))}"

    {:ok, s} = Doppelgang.act(s, action)
    s
  end

  def decision(s), do: Doppelgang.decision(s)
  def options(s), do: decision(s).options

  @doc "Returns `{state, first, second}`."
  def start(decks \\ nil) do
    decks = decks || List.duplicate(List.duplicate("Plains", 60), 2)

    s =
      Doppelgang.new(decks, seed: 1, shuffle: false)
      |> act!(:play)
      |> act!(:keep)
      |> act!(:keep)

    [first, second] = s.order
    {s, first, second}
  end

  @doc "A permanent `p` has controlled since before this turn. Returns `{id, state}`."
  def put(s, p, name, attrs \\ []) do
    object =
      struct!(
        Object,
        [id: s.next_id, card: Card.on_battlefield(Card.get(name)), owner: p, controller: p] ++
          attrs
      )

    {object.id,
     %{Doppelgang.State.put_battlefield(s, s.battlefield ++ [object]) | next_id: s.next_id + 1}}
  end

  @doc "A card into `p`'s hand. Returns `{id, state}`."
  def give(s, p, name) do
    object = %Object{id: s.next_id, card: Card.get(name), owner: p, controller: p}
    s = State.update_player(s, p, &%{&1 | hand: [object | &1.hand]})
    {object.id, %{s | next_id: s.next_id + 1}}
  end

  @doc "`n` untapped lands of a kind for `p`."
  def lands(s, p, name, n),
    do: Enum.reduce(1..n//1, s, fn _, s -> s |> put(p, name) |> elem(1) end)

  @doc """
  Passes priority (declaring no attackers or blockers, discarding the first
  card at hand size) until `stop?` holds.
  """
  def pass_until(s, stop?) do
    cond do
      stop?.(s) -> s
      decision(s).kind in [:attack, :block] -> pass_until(act!(s, :done), stop?)
      decision(s).kind == :discard -> pass_until(act!(s, hd(options(s))), stop?)
      true -> pass_until(act!(s, :pass), stop?)
    end
  end

  @doc "A test for `pass_until/2`: that turn's step, with a decision waiting."
  def at(turn, step),
    do: &(&1.turn == turn and &1.step == step and (&1.priority != nil or &1.pending != nil))

  @doc "To the start of turn 3's declare attackers step (the starting player's second turn)."
  def to_attacks(s), do: pass_until(s, &(&1.turn == 3 and &1.step == :declare_attackers))

  @doc "Declares `attackers`, then passes until the defender is asked for blocks (or none)."
  def attack(s, attackers) do
    s = Enum.reduce(attackers, s, &act!(&2, {:attack, &1})) |> act!(:done)
    pass_until(s, &(&1.pending != nil or &1.step not in [:declare_attackers]))
  end

  @doc "Declares `blocks` and `:done`."
  def block(s, blocks) do
    s = Enum.reduce(blocks, s, fn {b, a}, s -> act!(s, {:block, b, a}) end)
    act!(s, :done)
  end

  @doc "Passes until combat is over (the end of combat step), assigning damage by `assign`."
  def finish_combat(s, assign \\ &hd/1) do
    cond do
      s.step in [:end_of_combat, :main2] or s.result != nil ->
        s

      decision(s).kind == :assign_damage ->
        s |> act!(assign.(options(s))) |> finish_combat(assign)

      true ->
        s |> act!(:pass) |> finish_combat(assign)
    end
  end

  @doc "Casts a card from hand, choosing `targets` and paying from untapped lands."
  def cast(s, id, targets \\ []) do
    s = act!(s, {:cast, id})
    s = Enum.reduce(targets, s, &act!(&2, {:target, &1}))
    pay(s)
  end

  def pay(s) do
    case decision(s) do
      %{kind: :pay, options: options} ->
        option = Enum.find(options, &match?({:pay, _}, &1)) || hd(options)
        pay(act!(s, option))

      _ ->
        s
    end
  end

  @doc "Both pass until the stack is empty again."
  def resolve(s) do
    if s.stack == [] or s.pending != nil, do: s, else: s |> act!(:pass) |> resolve()
  end

  def life(s, p), do: State.player(s, p).life
  def on_battlefield?(s, id), do: State.permanent(s, id) != nil
  def graveyard(s, p), do: for(o <- State.player(s, p).graveyard, do: o.card.name)
end
