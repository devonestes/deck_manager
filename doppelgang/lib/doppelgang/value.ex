defmodule Doppelgang.Value do
  @moduledoc """
  "How likely am I to win from here?" A logistic regression over a full
  position: life totals, both hands by kind of card, lands in play and
  untapped, whose turn it is, and the Bolts left in each library.

  It reads hidden cards, so it scores a position as it really is. A player
  who can't see the opponent's hand gets their chance of winning by
  averaging it over the hands the opponent might hold, weighted by how
  likely each is: that's what `Doppelgang.Agents.Exchange` does.

  It's trained on positions from finished games, each labelled with whether
  that player went on to win, so it estimates the chance of winning if both
  players keep playing the way the games were played.

  `features/2` describes a position, `train/2` fits a model, `predict/2`
  gives the chance of winning, and `save/2` and `load/1` keep a model on disk.
  """

  alias Doppelgang.{Card, State}

  @names [
    "my life",
    "their life",
    "my Bolts in hand",
    "my Counterspells in hand",
    "my lands in hand",
    "their Bolts in hand",
    "their Counterspells in hand",
    "their lands in hand",
    "my Islands",
    "my Mountains",
    "their Islands",
    "their Mountains",
    "my untapped blue sources",
    "my untapped red sources",
    "their untapped blue sources",
    "their untapped red sources",
    "my turn",
    "Bolts left in my library",
    "Bolts left in their library",
    "my Bolts in hand are lethal",
    "their Bolts in hand are lethal",
    "turn",
    "Counterspells I can cast now",
    "Counterspells they can cast now",
    "my Bolts they can't counter now",
    "their Bolts I can't counter now"
  ]

  @doc "The names of the features, in order."
  def names, do: @names

  @doc "The features of the position in `state`, from player `me`'s side."
  @spec features(State.t(), non_neg_integer) :: [float]
  def features(%State{} = state, me) do
    them = State.next_player(state, me)
    hand = fn p -> state |> State.hand(p) |> roles() end
    library = fn p -> roles(State.player(state, p).library) end
    mine = hand.(me)
    theirs = hand.(them)

    lands = fn p, colour, untapped? ->
      Enum.count(state.battlefield, fn o ->
        o.controller == p and Card.land?(o.card) and colour in colours(o) and
          (not untapped? or not o.tapped)
      end)
    end

    my_life = State.player(state, me).life
    their_life = State.player(state, them).life

    # What each side could counter with the blue they have open (two per Counterspell),
    # and so how many of the other side's Bolts would get through.
    counters_now = fn p, hand -> min(hand[:counter], div(lands.(p, :U, true), 2)) end
    my_counters_now = counters_now.(me, mine)
    their_counters_now = counters_now.(them, theirs)

    [
      my_life,
      their_life,
      mine[:burn],
      mine[:counter],
      mine[:land],
      theirs[:burn],
      theirs[:counter],
      theirs[:land],
      lands.(me, :U, false),
      lands.(me, :R, false),
      lands.(them, :U, false),
      lands.(them, :R, false),
      lands.(me, :U, true),
      lands.(me, :R, true),
      lands.(them, :U, true),
      lands.(them, :R, true),
      if(state.active == me, do: 1, else: 0),
      library.(me)[:burn],
      library.(them)[:burn],
      if(3 * mine[:burn] >= their_life, do: 1, else: 0),
      if(3 * theirs[:burn] >= my_life, do: 1, else: 0),
      state.turn,
      my_counters_now,
      their_counters_now,
      max(mine[:burn] - their_counters_now, 0),
      max(theirs[:burn] - my_counters_now, 0)
    ]
    |> Enum.map(&(&1 * 1.0))
  end

  defp roles(objects) do
    counts = objects |> Enum.map(&Card.role(&1.card)) |> Enum.frequencies()
    Map.merge(%{land: 0, counter: 0, burn: 0, other: 0}, counts)
  end

  defp colours(object),
    do: for(%{kind: :mana, add: add} <- Card.abilities(object.card), c <- Map.keys(add), do: c)

  ## Model

  @doc "The chance of winning, given a model and a position's features."
  def predict(model, features) do
    z =
      Enum.zip([features, model.mean, model.sd, tl(model.weights)])
      |> Enum.reduce(hd(model.weights), fn {x, m, s, w}, acc -> acc + w * (x - m) / s end)

    sigmoid(z)
  end

  @doc """
  Fits a model to `rows` of `{features, won?}` by L2-regularised logistic
  regression (Newton's method on standardised features). `lambda:` sets the
  penalty (default 1.0).
  """
  def train(rows, opts \\ []) do
    lambda = Keyword.get(opts, :lambda, 1.0)
    xs = Enum.map(rows, &elem(&1, 0))
    ys = Enum.map(rows, fn {_, won?} -> if won?, do: 1.0, else: 0.0 end)
    n = length(xs)
    k = length(hd(xs))

    mean = xs |> Enum.zip_with(& &1) |> Enum.map(&(Enum.sum(&1) / n))

    sd =
      xs
      |> Enum.zip_with(& &1)
      |> Enum.zip(mean)
      |> Enum.map(fn {col, m} ->
        s = :math.sqrt(Enum.sum(for x <- col, do: (x - m) * (x - m)) / n)
        if s > 0, do: s, else: 1.0
      end)

    # Standardised, with a leading 1 for the intercept.
    zs =
      Enum.map(xs, fn x ->
        [1.0 | Enum.zip_with([x, mean, sd], fn [v, m, s] -> (v - m) / s end)]
      end)

    weights = newton(zs, ys, List.duplicate(0.0, k + 1), lambda, 0)
    %{names: @names, mean: mean, sd: sd, weights: weights, lambda: lambda}
  end

  defp newton(_zs, _ys, w, _lambda, 30), do: w

  defp newton(zs, ys, w, lambda, iteration) do
    size = length(w)
    zero = List.duplicate(0.0, size)

    {gradient, hessian} =
      Enum.zip(zs, ys)
      |> Enum.reduce({zero, List.duplicate(zero, size)}, fn {z, y}, {g, h} ->
        p = sigmoid(dot(z, w))
        g = Enum.zip_with(g, z, &(&1 + (p - y) * &2))
        c = p * (1 - p)
        h = Enum.zip_with(h, z, fn row, zi -> Enum.zip_with(row, z, &(&1 + c * zi * &2)) end)
        {g, h}
      end)

    # Penalise every weight but the intercept.
    gradient = [hd(gradient) | Enum.zip_with(tl(gradient), tl(w), &(&1 + lambda * &2))]

    hessian =
      for {row, i} <- Enum.with_index(hessian) do
        for {v, j} <- Enum.with_index(row), do: if(i == j and i > 0, do: v + lambda, else: v)
      end

    step = solve(hessian, gradient)
    w = Enum.zip_with(w, step, &(&1 - &2))

    if Enum.max(Enum.map(step, &abs/1)) < 1.0e-8,
      do: w,
      else: newton(zs, ys, w, lambda, iteration + 1)
  end

  # Gaussian elimination with partial pivoting: solves a · x = b.
  defp solve(a, b) do
    rows = Enum.zip_with(a, b, fn row, v -> row ++ [v] end)
    size = length(b)

    reduced =
      Enum.reduce(0..(size - 1), rows, fn col, rows ->
        {done, rest} = Enum.split(rows, col)
        pivot = Enum.max_by(rest, &abs(Enum.at(&1, col)))
        rest = List.delete(rest, pivot)
        p = Enum.at(pivot, col)

        rest =
          for row <- rest do
            f = Enum.at(row, col) / p
            Enum.zip_with(row, pivot, &(&1 - f * &2))
          end

        done ++ [pivot | rest]
      end)

    reduced
    |> Enum.with_index()
    |> Enum.reverse()
    |> Enum.reduce(%{}, fn {row, i}, x ->
      known = Enum.sum(for j <- (i + 1)..(size - 1)//1, do: Enum.at(row, j) * x[j])
      Map.put(x, i, (List.last(row) - known) / Enum.at(row, i))
    end)
    |> then(fn x -> for i <- 0..(size - 1), do: x[i] end)
  end

  defp dot(a, b), do: Enum.zip_with(a, b, &(&1 * &2)) |> Enum.sum()

  defp sigmoid(z) when z >= 0, do: 1 / (1 + :math.exp(-z))
  defp sigmoid(z), do: :math.exp(z) / (1 + :math.exp(z))

  ## Evaluation

  @doc """
  How well `model` predicts `rows`: log loss, Brier score, accuracy, the log
  loss of always predicting the average, and a calibration table of
  `{predicted, actual, count}` by tenths of predicted chance.
  """
  def evaluate(model, rows) do
    scored = for {x, won?} <- rows, do: {predict(model, x), if(won?, do: 1.0, else: 0.0)}
    n = length(scored)
    base = Enum.sum(for {_, y} <- scored, do: y) / n
    clip = fn p -> min(max(p, 1.0e-9), 1 - 1.0e-9) end
    loss = fn p, y -> -(y * :math.log(clip.(p)) + (1 - y) * :math.log(1 - clip.(p))) end

    calibration =
      scored
      |> Enum.group_by(fn {p, _} -> min(trunc(p * 10), 9) end)
      |> Enum.sort()
      |> Enum.map(fn {_, group} ->
        m = length(group)
        {Enum.sum(for {p, _} <- group, do: p) / m, Enum.sum(for {_, y} <- group, do: y) / m, m}
      end)

    %{
      log_loss: Enum.sum(for {p, y} <- scored, do: loss.(p, y)) / n,
      baseline_log_loss: Enum.sum(for {_, y} <- scored, do: loss.(base, y)) / n,
      brier: Enum.sum(for {p, y} <- scored, do: (p - y) * (p - y)) / n,
      accuracy:
        Enum.count(scored, fn {p, y} -> (p >= 0.5 and y == 1.0) or (p < 0.5 and y == 0.0) end) / n,
      calibration: calibration
    }
  end

  @doc """
  Each feature's effect in log-odds per unit, and in life points: how much
  life one more of it is worth, judged against the weight on your own life.
  """
  def effects(model) do
    per_unit = Enum.zip_with([tl(model.weights), model.sd], fn [w, s] -> w / s end)
    life = hd(per_unit)
    Enum.zip_with([model.names, per_unit], fn [name, w] -> {name, w, w / life} end)
  end

  ## Storage

  @doc "Saves a model to the project's `priv/value_model.etf` (or `path`)."
  def save(model, path \\ "priv/value_model.etf") do
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, :erlang.term_to_binary(model))
  end

  @doc "Loads the saved model (or the one at `path`)."
  def load(path \\ nil) do
    (path || Path.join(:code.priv_dir(:doppelgang), "value_model.etf"))
    |> File.read!()
    |> :erlang.binary_to_term()
  end
end
