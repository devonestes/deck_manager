defmodule Doppelgang.Workers do
  @moduledoc """
  How many games, drafts or decks a training plays at once when it isn't told (`--workers`): one for
  each core, so that it uses the whole machine. The VM has a scheduler for each core as it is; what
  leaves cores idle is too few workers. Run one training at a time, under `nice`.
  """

  def default, do: System.schedulers_online()
end
