defmodule Doppelgang.Agent do
  @moduledoc """
  The plugin point for players. An agent sees only its own view of the game
  (`Doppelgang.View`) and a `Doppelgang.Decision`, and picks one of the
  decision's options. Anything that turns a list of legal options into a
  choice fits here: random, scripted, search, or a learned model.

  Agents keep their own state between decisions (a random seed, a search
  tree, a model handle), returned from `init/2` and threaded through
  `choose/3`.
  """

  alias Doppelgang.Decision

  @callback init(player :: non_neg_integer, opts :: keyword) :: state :: term
  @callback choose(view :: map, Decision.t(), state :: term) :: {Decision.action(), state :: term}
end
