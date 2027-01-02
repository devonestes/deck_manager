# mix run networks.exs <env> <training folder>: every network of every deck as it is SAVED: there, and of today's size?
{:ok, _} = Application.ensure_all_started(:doppelgang); {:ok, _} = Application.ensure_all_started(:exla)
alias Doppelgang.{DeckNets, DeckSet, Net, NetSizes, PickModel}
[env, dir] = System.argv()
u = &NetSizes.units/1
units = fn file, net ->
  case Path.basename(file, ".etf") do
    "value" -> [{:position, Net.units(net), u.(:position)} | for({p, n} <- net[:student] || %{}, do: {p, Net.units(n), u.(p)})]
    "hand_value" -> for n <- net.nets, do: {:hand, Net.units(n), u.(:hand)}
    "deck_value" -> [{:deck, Net.units(net), u.(:deck)}]
    "timing" -> [{:timing, net, u.(:timing)}]
    "card_value" -> [{:card, net, u.(:card)}]
    "student" -> [{:build, net, u.(:build)}]
    "pick" -> [{:pick, net, u.(:pick)}]
  end
end
size = fn
  n when is_integer(n) -> n
  %{kind: :pick_timing, w2: w} -> div(byte_size(w), 4)
  %{b1: _} = n -> Net.units(n)
  %{params: %{w2: w}} -> Nx.size(w)
  %{params: {_, _, w, _, _}} -> Nx.size(w)
  n -> {:unknown, Map.keys(n)}
end
files = %{draft: ~w(pick card_value timing), build: ~w(deck_value card_value student), play: ~w(value hand_value card_value)}
rows = for {stage, names} <- files, base = DeckNets.dir(Path.join([dir, "#{stage}", "champion"])), id <- DeckSet.ids(Path.dirname(base)), name <- names do
  file = Path.join([base, id, name <> ".etf"])
  if File.exists?(file) do
    net = if name == "pick", do: PickModel.load(file), else: Net.read!(file)
    for {what, n, want} <- units.(file, net), do: {{stage, what}, size.(n) == want, {id, size.(n), want}}
  else
    [{{stage, name}, false, {id, :missing}}]
  end
end |> List.flatten()
wrong = for {k, false, x} <- rows, do: {k, x}
for {k, rs} <- Enum.group_by(rows, &elem(&1, 0)) |> Enum.sort(), do: IO.puts("#{env} #{inspect(k)}: #{length(rs)}, right #{Enum.count(rs, &elem(&1, 1))}, e.g. #{inspect(elem(hd(rs), 2))}")
if rows == [] or wrong != [], do: (IO.puts("WRONG: #{inspect(Enum.take(wrong, 10))}"); System.halt(1)), else: IO.puts("all networks there, all in today's size")
