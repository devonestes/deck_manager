defmodule Doppelgang.Entity.Adam do
  @moduledoc "Adam on a flat map of tensors, written with plain Nx so it traces inside a compiled step."

  @doc "`{params, m, v}` after one step (`t`, a float tensor, counts from 1) with `grads`."
  def update(params, grads, m, v, t, lr, decay \\ 0.0) do
    b1 = 0.9
    b2 = 0.999
    c1 = Nx.subtract(1.0, Nx.pow(b1, t))
    c2 = Nx.subtract(1.0, Nx.pow(b2, t))

    Enum.reduce(Map.keys(params), {%{}, %{}, %{}}, fn k, {np, nm, nv} ->
      g = Map.fetch!(grads, k)
      mk = Nx.add(Nx.multiply(Map.fetch!(m, k), b1), Nx.multiply(g, 1 - b1))
      vk = Nx.add(Nx.multiply(Map.fetch!(v, k), b2), Nx.multiply(Nx.multiply(g, g), 1 - b2))
      step = mk |> Nx.divide(c1) |> Nx.divide(Nx.add(Nx.sqrt(Nx.divide(vk, c2)), 1.0e-8))
      old = Map.fetch!(params, k)
      step = Nx.add(step, Nx.multiply(old, decay))
      p = Nx.subtract(old, Nx.multiply(step, lr))
      {Map.put(np, k, p), Map.put(nm, k, mk), Map.put(nv, k, vk)}
    end)
  end
end
