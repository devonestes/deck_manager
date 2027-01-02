defmodule Doppelgang.Native do
  @moduledoc """
  The arithmetic of the learned networks, in C (`c_src/net.c`, built by `mix compile`): plain Elixir takes a time that
  grows with every weight, three milliseconds for one position with 512 units, and a game asks some ten thousand times.

  Where the library isn't there (no C compiler), the same functions are worked out in Elixir (`Doppelgang.Native.Plain`)
  with the same answers, slowly.

  The library keeps nothing: every call gets the weights as binaries of 32-bit floats, checks their sizes against the
  shape and raises an `ArgumentError` when they don't fit. An answer that isn't a number (a broken weight) counts as 0.
  """

  alias Doppelgang.Native.Plain

  @on_load :load

  # Where it was built; an application moved since has it beside its modules.
  @built Path.join(Mix.Project.app_path(), "native/net")

  @doc false
  def load do
    # Whatever is wrong with the library, there is still Elixir.
    Enum.find(places(), fn path ->
      File.exists?(path <> ".so") and :erlang.load_nif(String.to_charlist(path), 0) == :ok
    end)

    :ok
  end

  defp places do
    case :code.lib_dir(:doppelgang) do
      {:error, _} -> [@built]
      dir -> [dir |> to_string() |> Path.join("native/net"), @built]
    end
  end

  @doc "Whether the C library does the work."
  # (Asked for, so that the compiler doesn't take this answer for the only one.)
  def native?, do: Process.get({__MODULE__, :never}, false)

  @doc """
  What a network of one hidden layer says of `count` inputs `x` (a list of numbers for one, or a binary of floats):
  a list of `count * o` numbers. `shape` is `{inputs, units, outputs}`, `act` 0 for ReLU and 1 for tanh, `clip` how far
  from 0 a scaled input may be (0.0: as far as it likes), `net` is `{mean, sd, w1, b1, w2, b2, u}`; `w1` has a row a unit, `w2` a
  row a unit of its weight in each output, `u` a row an input. All but `w1` and `w2` may be empty.
  """
  def run(x, count, shape, act, clip, net), do: Plain.run(x, count, shape, act, clip, net)

  @doc "As `run/6`, for calls that take longer than a millisecond."
  def run_many(x, count, shape, act, clip, net), do: Plain.run(x, count, shape, act, clip, net)

  @doc "The mean and the spread of each of the `k` inputs of `rows` (binaries of rows; `half` 1 if of 16-bit floats): `{mean, sd}`."
  def moments(rows, half, k), do: Plain.moments(rows, half, k)

  @doc "The logits a network (`{mean, sd, w1, b1, w2, b2}`, ReLU, one output) gives `rows`, a binary of floats."
  def score(rows, half, shape, clip, net), do: Plain.score(rows, half, shape, clip, net)

  @doc """
  A network carried on by what `rows` say (`y`, chances), as it was when it foretold the `held` ones best:
  `{w1, b1, w2, b2, loss before, loss after, step of the best, steps}`, `:diverged`, or `:missing` without the library
  (`Doppelgang.Value.MLP` has another way). `dear` is how many times as fast each input's weights shrink, or empty;
  `opts` are `{rate, decay, batch, every, patience, slower, steps, seed}`.
  """
  def fit(_rows, _y, _held, _held_y, _half, _shape, _clip, _net, _dear, _opts),
    do: Process.get({__MODULE__, :never}, :missing)

  @doc """
  The logit of one position or option of a network that also reads objects (`Doppelgang.ObjectNet`): `x` its plain inputs,
  `rows` its objects (`Doppelgang.Objects`), `shape` `{inputs, units, facts, units of an object, groups, groups with their most}`,
  `set` `{embed, bias, w, scales}`.
  """
  def set_says(x, rows, shape, clip, net, set), do: Plain.set_says(x, rows, shape, clip, net, set)

  @doc "As `score/5` with objects: `{rows, blobs}`, a blob (`Doppelgang.Objects.pack/1`) or a list of two for each row; `cards` `[{hash, facts}]`."
  def set_score(rows, half, cards, shape, clip, net, set),
    do: Plain.set_score(rows, half, cards, shape, clip, net, set)

  @doc "As `fit/10` with objects, `{{w1, b1, w2, b2}, {embed, bias, w}, loss before, after, step of the best, steps}`; `:missing` without the library."
  def set_fit(_taught, _held, _half, _cards, _shape, _clip, _net, _set, _dear, _opts),
    do: Process.get({__MODULE__, :never}, :missing)

  @doc """
  What the part that reads cards one by one (`Doppelgang.CardNet`) says of each example, a binary of floats. An example is the
  blobs (`Doppelgang.Objects.pack/1`) its `r` places in `refs` (32-bit numbers, all ones for none) point at; `shape`
  `{units, facts, units of a card, groups, groups with their most}`, `net` `{embed, bias, w1, b1, w2, b2, scales}`.
  """
  def cards_says(blobs, refs, r, cards, shape, net),
    do: Plain.cards_says(blobs, refs, r, cards, shape, net)

  @doc """
  The part carried on by cases, `{blobs, refs, sizes, base, target, weight}`: of each its number of examples, of an example what is
  said without the part and what should be. `loss` is `{which, by}` (0 chances, 1 one is taken, 2 the first of two wins, 3 squares; all
  that is said is multiplied by `by` first), `opts` as for `fit/10`. `{net without scales, loss before, after, step of the best, steps}`,
  `:diverged`, or `:missing` without the library.
  """
  def cards_fit(_taught, _held, _r, _cards, _shape, _net, _loss, _opts),
    do: Process.get({__MODULE__, :never}, :missing)

  @doc "The hashes of the cards in a list of blobs."
  def set_cards(blobs), do: Plain.set_cards(blobs)

  @doc "32-bit floats as 16-bit ones, or (`back` 1) the other way."
  def half(floats, back), do: Plain.half(floats, back)

  @doc "As `half/2`, for a large binary."
  def half_many(floats, back), do: Plain.half(floats, back)
end
