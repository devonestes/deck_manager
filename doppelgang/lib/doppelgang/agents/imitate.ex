defmodule Doppelgang.Agents.Imitate do
  @moduledoc """
  What top players do, as a guide for `Doppelgang.Agents.Rules` (option `imitate:`, a model
  of `Doppelgang.Replay.Imitation` or the path of its file). Where the rules have no strong
  reason, the agent does what top players of its deck's archetype do in the same state:

    * `:attack`: attacks with no more of its creatures than the players' share (a
      number chosen from the model's expected count, a fraction of a creature by a fixed
      draw from the turn and the creature) when the rules' plan has more and isn't lethal.
    * `:hold`: keeps an instant for the opponent's turn instead of casting it in its own main
      phase, at the model's chance of that (the same fixed draw).
    * `:spend`: the margin by which a play must beat passing (`consider_margin:`) is lowered
      when it has spent less of its mana than the players would have by now, and raised when
      it has spent more.

  `imitate_guides:` picks which of the three (default all) and `imitate_slack:` is the
  margin shift for `:spend` (default 0.1).
  """

  alias Doppelgang.{Card, PlayModel}
  alias Doppelgang.Replay.Imitation

  @doc "The agent's imitation state from its options, nil without `imitate:`."
  def init(opts) do
    with model when model != nil <- Keyword.get(opts, :imitate),
         model = Imitation.load(model),
         deck when deck != nil <- Keyword.get(opts, :deck) do
      %{
        model: model,
        archetype: model.set && PlayModel.archetype(model.set, deck),
        guides: Keyword.get(opts, :imitate_guides, [:attack, :hold, :spend]),
        slack: Keyword.get(opts, :imitate_slack, 0.1)
      }
    else
      _ -> nil
    end
  end

  @doc "Whether the guide `name` is on."
  def on?(nil, _name), do: false
  def on?(imitate, name), do: name in imitate.guides

  # Own turn number: the game's turns alternate.
  defp own_turn(view), do: div(view.turn + 1, 2)

  defp opponent(view), do: Enum.find(view.order, &(&1 != view.player))

  defp board(view) do
    me = view.player
    them = opponent(view)
    mine = Enum.filter(view.battlefield, &(&1.controller == me))
    theirs = Enum.filter(view.battlefield, &(&1.controller == them))
    lands = Enum.count(mine, &Card.land?(&1.card))

    %{
      k: own_turn(view),
      lands: lands,
      untapped: Enum.count(mine, &(Card.land?(&1.card) and not &1.tapped)),
      creatures: Enum.count(mine, &Card.creature?(&1.card)),
      creatures_oppo: Enum.count(theirs, &Card.creature?(&1.card)),
      life: view.players[me].life,
      life_oppo: view.players[them].life,
      hand_oppo: view.players[them].hand,
      hand: length(view.hand)
    }
  end

  # A number in [0, 1) fixed by the position, so the same choice is made each time it's asked.
  defp draw(view, key),
    do: :erlang.phash2({view.turn, view.player, key}, 1_000_000) / 1_000_000

  @doc """
  How many attackers the players' share of `available` (the number that could attack) allows.
  """
  def attackers(imitate, view, available) do
    ctx = view |> board() |> Map.put(:available, available)
    expected = available * Imitation.predict(imitate.model, :attack, imitate.archetype, ctx)
    whole = trunc(expected)
    if expected - whole > draw(view, :attack), do: whole + 1, else: whole
  end

  @doc """
  Whether to keep the instant `id` (in hand, castable with `instants` others) for the
  opponent's turn.
  """
  def hold?(imitate, view, id, instants) do
    b = board(view)

    ctx =
      b
      |> Map.put(:instants, instants)
      |> Map.put(:spare, b.untapped)

    Imitation.predict(imitate.model, :hold, imitate.archetype, ctx) > draw(view, {:hold, id})
  end

  @doc """
  The margin (`consider_margin`) after the players' pace of spending: `castable` is how many
  spells in hand the lands could pay for now.
  """
  def margin(imitate, view, margin, castable) do
    b = board(view)
    spent = b.lands - b.untapped
    started = castable + if spent > 0, do: 1, else: 0
    ctx = b |> Map.put(:castable, started)

    if started == 0 or b.lands == 0 do
      margin
    else
      expected = b.lands * Imitation.predict(imitate.model, :spend, imitate.archetype, ctx)
      behind = max(min((expected - spent) / b.lands, 1.0), -1.0)
      margin - imitate.slack * behind
    end
  end
end
