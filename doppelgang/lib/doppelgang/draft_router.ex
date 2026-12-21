defmodule Doppelgang.DraftRouter do
  @moduledoc """
  STUB of the draft router (the real module comes from the `draft-router` branch and replaces
  this file). Which deck type is a drafting seat heading for, asked afresh at every pick.

  This stub has only the interface the per-deck nets integrate against and the router-less
  behaviour: the mixture rule (weight on the top type only, 0 below
  `Doppelgang.DeckNets.min_share/0`, growing to 1). A router is never trained.
  """

  alias Doppelgang.ArchetypeLean

  @min_share 0.4

  @doc "State for one seat: `table` is an `Doppelgang.ArchetypeLean` table; options `:cards_total` (picks in the whole draft) and `:colours` (per type)."
  def new_state(table, opts \\ []),
    do: %{
      table: table,
      packs: 0,
      cards_total: Keyword.get(opts, :cards_total),
      colours: Keyword.get(opts, :colours)
    }

  @doc "The state after the seat looks at a pack (names); call once per pack, before its pick."
  def see(state, _pack_names), do: %{state | packs: state.packs + 1}

  @doc "`%{types: [p per type index], unclear: p}`, summing to 1; a nil router is the mixture rule."
  def probabilities(_router, %{table: table}, pool_names) do
    lifts = for n <- pool_names, l = table.lift[n], do: l
    mix = ArchetypeLean.mixture(table, lifts)
    top = Enum.max(mix)
    w = min(max((top - @min_share) / (1.0 - @min_share), 0.0), 1.0)
    i = Enum.find_index(mix, &(&1 == top))
    types = for j <- 0..(table.k - 1), do: if(j == i, do: w, else: 0.0)
    %{types: types, unclear: 1.0 - w}
  end

  @doc "`%{types: [w per type index], shared: w}`, summing to 1: how much each type's nets and the shared ones count; the nil-router rule here."
  def weights(router, state, pool_names) do
    %{types: types, unclear: u} = probabilities(router, state, pool_names)
    %{types: types, shared: u}
  end

  @doc "Caches what depends on the table only; call once per table before `new_state/2`. Nothing to cache here."
  def prepare(table), do: table

  @doc "The environment's router, else the base router, else nil."
  def load(_env), do: nil

  @doc "Training rows of one seat; none here."
  def rows(_table, _packs, _picks, _final_deck, _opts \\ []), do: []

  @doc "`{router, report}`: the old router kept unless held-out pods improve; here never trained."
  def fine_tune(router, _rows_by_pod, _opts \\ []), do: {router, nil}

  @doc "Saves a router."
  def save(router, path) do
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, :erlang.term_to_binary(router))
  end
end
