defmodule Doppelgang.Agents.Waiting do
  @moduledoc """
  The rule-based agent, but keeping its mana: it passes whenever it could act on its own turn
  with the stack empty, and plays as `Doppelgang.Agents.Rules` does otherwise (attacks included).
  What `Doppelgang.Agents.Consider` imagines for a pass read as keeping everything for the opponent's turn
  (`pass_line: :waiting` or `:both`).
  """

  @behaviour Doppelgang.Agent

  alias Doppelgang.Agents.Rules

  @impl true
  def init(player, opts), do: Rules.init(player, opts)

  @impl true
  def choose(
        %{active: me, player: me, stack: []} = view,
        %{kind: :priority, by: nil} = decision,
        state
      ) do
    if :pass in decision.options,
      do: {:pass, state},
      else: Rules.choose(view, decision, state)
  end

  def choose(view, decision, state), do: Rules.choose(view, decision, state)
end
