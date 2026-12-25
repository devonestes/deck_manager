defmodule Doppelgang.Value.Logistic do
  @moduledoc """
  L2-regularised logistic regression, fitted by Newton's method with Nx
  (compiled by EXLA for the CPU). The value model (`Doppelgang.Value`) is
  one of these over a position's features; fitting it is the only heavy
  numerical work, so it's done on tensors, while predicting stays plain
  Elixir (one position at a time, inside the agents' search).

  Features are standardised (mean 0, standard deviation 1) before fitting,
  and the penalty applies to every weight but the intercept. Targets may be
  0/1 outcomes or chances in between (a playout's average).
  """

  import Nx.Defn

  @doc """
  Fits `x` (rows × features) to `y` (rows): returns `%{mean, sd, weights}`
  as lists, `weights` with the intercept first. `lambda:` sets the penalty
  (default 1.0); `iterations:` caps Newton steps (default 25); `type:` is
  the float type to compute in (default `:f64`; `:f32` halves the memory).
  """
  def fit(x, y, opts \\ []) do
    lambda = Keyword.get(opts, :lambda, 1.0)
    iterations = Keyword.get(opts, :iterations, 25)
    type = Keyword.get(opts, :type, :f64)
    x = Nx.as_type(x, type)
    y = Nx.as_type(y, type)
    mean = Nx.mean(x, axes: [0])
    sd = Nx.standard_deviation(x, axes: [0])
    sd = Nx.select(Nx.greater(sd, Doppelgang.Value.MLP.least_sd()), sd, 1.0)
    weights = newton(x, y, mean, sd, lambda, iterations: iterations)

    %{
      mean: Nx.to_flat_list(mean),
      sd: Nx.to_flat_list(sd),
      weights: Nx.to_flat_list(weights)
    }
  end

  @doc "The fitted chance for each row of `x` (a tensor), as a tensor of `x`'s float type."
  def predict(model, x) do
    type = if Nx.type(x) == {:f, 32}, do: :f32, else: :f64
    w = Nx.tensor(model.weights, type: type)

    z =
      Nx.divide(
        Nx.subtract(Nx.as_type(x, type), Nx.tensor(model.mean, type: type)),
        Nx.tensor(model.sd, type: type)
      )

    Nx.sigmoid(Nx.add(Nx.dot(z, w[1..-1//1]), w[0]))
  end

  defn newton(x, y, mean, sd, lambda, opts \\ []) do
    opts = keyword!(opts, iterations: 25)
    n = Nx.axis_size(x, 0)
    k = Nx.axis_size(x, 1)
    z = Nx.concatenate([Nx.broadcast(1.0, {n, 1}), (x - mean) / sd], axis: 1)
    type = Nx.type(x)

    penalty =
      Nx.concatenate([Nx.tensor([0.0], type: type), Nx.broadcast(Nx.as_type(lambda, type), {k})])

    w = Nx.broadcast(Nx.tensor(0.0, type: type), {k + 1})

    {w, _, _, _, _} =
      while {w, z, y, penalty, i = 0}, i < opts[:iterations] do
        p = Nx.sigmoid(Nx.dot(z, w))
        gradient = Nx.dot(Nx.transpose(z), p - y) + penalty * w
        c = p * (1 - p)
        hessian = Nx.dot(Nx.transpose(z * Nx.new_axis(c, 1)), z) + Nx.make_diagonal(penalty)
        {w - Nx.LinAlg.solve(hessian, gradient), z, y, penalty, i + 1}
      end

    w
  end
end
