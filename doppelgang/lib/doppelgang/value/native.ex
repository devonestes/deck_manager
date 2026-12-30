defmodule Doppelgang.Value.Native do
  @moduledoc """
  A position network of any size and depth (`data/size/fit.c` fits them), worked out natively: plain Elixir
  (`Doppelgang.Value.MLP.predict/2`) takes a time that grows with every weight, so networks of more than some 30,000
  can't be played with in it. An experiment: nothing loads it by itself (`load/1`).
  """

  @doc "Loads the library at `path` (without its ending)."
  def load(path), do: :erlang.load_nif(String.to_charlist(path), 0)

  @doc "The network saved at `path` (a charlist)."
  def open(_path), do: :erlang.nif_error(:not_loaded)

  @doc "The chance of winning for `features`, whose deck types are the network's inputs from `offset` on."
  def score(_net, _features, _offset), do: :erlang.nif_error(:not_loaded)
end
