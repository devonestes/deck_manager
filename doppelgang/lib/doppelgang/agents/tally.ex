defmodule Doppelgang.Agents.Tally do
  @moduledoc """
  Who decided each choice of a game, and among how many options: off unless `start/0` was called in this VM, and then a
  counter in an ETS table for every combination, no more.

  `who` is `:only` (one legal option), `:looked` (options were imagined and judged), `:liked` (only the option networks
  judged, nothing was imagined), `:start` (as `:liked`, by networks that have had no lesson of that kind of choice yet: the
  rules' proposal stands), `:planned` (a piece of an attack or a block chosen as a whole before), `:hands`
  (the network for opening hands), or `:rule` (a fixed rule alone).
  """

  @table :doppelgang_tally
  @on {__MODULE__, :on}
  @note {__MODULE__, :note}

  @doc "Starts counting, from nothing."
  def start do
    if :ets.whereis(@table) == :undefined,
      do: :ets.new(@table, [:named_table, :public, write_concurrency: true]),
      else: :ets.delete_all_objects(@table)

    :persistent_term.put(@on, true)
  end

  def stop, do: :persistent_term.put(@on, false)

  def on?, do: :persistent_term.get(@on, false)

  @doc """
  Notes that the choice being made was weighed: how many options of how many (nil: of all there are), by whom (`:looked`,
  `:liked`, `:hands`).
  """
  def weighed(n, legal, who), do: if(on?(), do: Process.put(@note, {n, legal, who}))

  @doc """
  Counts a choice made: its `kind`, `legal` (a function that gives the number of legal options, where nobody noted
  it), the one chosen and what the rules had proposed.
  """
  def count(kind, legal, choice, proposed) do
    if on?() do
      {weighed, noted, who} = Process.delete(@note) || {0, nil, :rule}
      legal = noted || legal.()
      who = if legal < 2 and who == :rule, do: :only, else: who
      key = {kind, who}
      changed = if proposed != nil and choice != proposed, do: 1, else: 0
      unseen = if who in [:looked, :liked], do: max(legal - weighed, 0), else: 0

      # Choices, legal options, weighed ones, options never weighed, those that went against the rules.
      step = [{2, 1}, {3, legal}, {4, weighed}, {5, unseen}, {6, changed}]
      :ets.update_counter(@table, key, step, {key, 0, 0, 0, 0, 0})
    end

    :ok
  end

  @doc "`[%{kind:, who:, choices:, legal:, weighed:, unseen:, changed:}]`, the most frequent first."
  def read do
    for(
      {{kind, who}, n, legal, weighed, unseen, changed} <- :ets.tab2list(@table),
      do: %{
        kind: kind,
        who: who,
        choices: n,
        legal: legal,
        weighed: weighed,
        unseen: unseen,
        changed: changed
      }
    )
    |> Enum.sort_by(&(-&1.choices))
  end
end
