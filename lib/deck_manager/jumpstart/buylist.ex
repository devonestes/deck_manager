defmodule DeckManager.Jumpstart.Buylist do
  @moduledoc """
  Works out the fewest cards to buy to get a given number of battle-box packs
  playable, the same number in each color.

  Packs only need their spells — the shared land sets cover the 7 basics and
  the Thriving land. Cards come from your collection minus whatever your
  active decks (`DeckManager.deck_names/0`) use, so building the box never
  means raiding a deck.

  Packs you own (`owned = y`) are counted first, since they're already built.
  If one of their cards is in a deck instead, it goes on the buylist too.

  The rest of each color's slots go to the box packs that need the fewest
  bought cards (ties: the cheaper buy), with packs competing for the same
  copies: if two packs both want your one Village Rites, only one gets it.
  Picking is greedy, then improved by swapping packs within a color until no
  swap buys fewer cards.
  """

  alias DeckManager.Jumpstart

  @basics ~w(Plains Island Swamp Mountain Forest Wastes)
  @prices_path "data/mtgjson/jumpstart_prices.json"

  @doc """
  Plan `per_color` packs of each color from the box. Returns
  `%{packs: [%{row, color, owned?, buy}], buy: %{name => count}, cost: euros}`
  where each pack's `buy` is what it needs bought, given the packs before it.
  """
  def plan(per_color, opts \\ []) do
    box = Keyword.get_lazy(opts, :rows, &Jumpstart.read/0) |> Jumpstart.box()
    pool = Keyword.get_lazy(opts, :pool, &free_cards/0)
    prices = Keyword.get_lazy(opts, :prices, &card_prices/0)

    need = Keyword.get(opts, :need, &needs/1)
    packs = Enum.map(box, fn row -> %{row: row, color: row["color"], need: need.(row)} end)

    {owned, rest} = Enum.split_with(packs, &Jumpstart.owned?(&1.row))

    colors = packs |> Enum.map(& &1.color) |> Enum.uniq()

    owned =
      owned
      |> Enum.group_by(& &1.color)
      |> Map.new(fn {c, ps} -> {c, Enum.take(ps, per_color)} end)

    base = owned |> Map.values() |> List.flatten()
    pool_after_owned = take(pool, demand(base))

    chosen =
      Enum.flat_map(colors, fn color ->
        slots = per_color - length(Map.get(owned, color, []))
        candidates = Enum.filter(rest, &(&1.color == color))

        if length(candidates) < slots,
          do: raise("only #{length(candidates)} unowned #{color} packs in the box")

        pick(candidates, slots, pool_after_owned, prices)
      end)
      |> improve(rest, pool_after_owned, prices)

    # Owned packs claim their cards before the rest; then list by color.
    {packs, _pool} = Enum.map_reduce(base ++ chosen, pool, &allocate/2)

    packs =
      packs
      |> Enum.map(&Map.put(&1, :owned?, Jumpstart.owned?(&1.row)))
      |> Enum.sort_by(&{color_index(&1), not &1.owned?, -total(&1.buy)})

    buy =
      packs
      |> Enum.flat_map(fn p -> Enum.to_list(p.buy) end)
      |> Enum.reduce(%{}, fn {name, n}, acc -> Map.update(acc, name, n, &(&1 + n)) end)

    %{
      packs: packs,
      buy: buy,
      cost: buy |> Enum.map(fn {name, n} -> n * Map.get(prices, name, 0.0) end) |> Enum.sum()
    }
  end

  # ── Selection ─────────────────────────────────────────────────────────────

  defp pick(candidates, slots, pool, prices) do
    Enum.reduce(1..slots//1, [], fn _, chosen ->
      best =
        candidates
        |> Enum.reject(&(&1 in chosen))
        |> Enum.min_by(&score([&1 | chosen], pool, prices))

      [best | chosen]
    end)
  end

  # Swap any chosen pack for a same-color one while that buys less.
  defp improve(chosen, candidates, pool, prices) do
    current = score(chosen, pool, prices)

    better =
      for {pack, i} <- Enum.with_index(chosen),
          alt <- candidates,
          alt.color == pack.color,
          alt not in chosen,
          trial = List.replace_at(chosen, i, alt),
          score(trial, pool, prices) < current,
          do: trial

    case better do
      [] -> chosen
      [trial | _] -> improve(trial, candidates, pool, prices)
    end
  end

  # Cards to buy first, then what they cost.
  defp score(packs, pool, prices) do
    shortfall = packs |> demand() |> shortfall(pool)

    {shortfall |> Map.values() |> Enum.sum(),
     shortfall |> Enum.map(fn {k, n} -> n * Map.get(prices, k, 0.0) end) |> Enum.sum()}
  end

  # ── Card accounting ───────────────────────────────────────────────────────

  @doc false
  def demand(packs) do
    Enum.reduce(packs, %{}, fn p, acc -> Map.merge(acc, p.need, fn _k, a, b -> a + b end) end)
  end

  @doc false
  def shortfall(demand, pool) do
    for {name, n} <- demand,
        short = n - Map.get(pool, name, 0),
        short > 0,
        into: %{},
        do: {name, short}
  end

  defp take(pool, demand) do
    Enum.reduce(demand, pool, fn {name, n}, acc -> Map.update(acc, name, 0, &max(&1 - n, 0)) end)
  end

  defp allocate(pack, pool) do
    {Map.put(pack, :buy, shortfall(pack.need, pool)), take(pool, pack.need)}
  end

  defp total(buy), do: buy |> Map.values() |> Enum.sum()

  defp color_index(pack), do: Enum.find_index(~w(W U B R G C), &(&1 == pack.color))

  # ── Inputs ────────────────────────────────────────────────────────────────

  @doc "A pack's spells by name: its list minus basics and Thriving lands."
  def needs(row) do
    row["list"]
    |> File.read!()
    |> String.split("\n", trim: true)
    |> Enum.map(&Regex.run(~r/^(\d+) (.+) \(\w+\) \S+$/, &1))
    |> Enum.reject(fn [_, _, name] ->
      name in @basics or String.starts_with?(name, "Thriving ")
    end)
    |> Enum.reduce(%{}, fn [_, n, name], acc ->
      Map.update(acc, name, String.to_integer(n), &(&1 + String.to_integer(n)))
    end)
  end

  @doc "Owned copies by name, less what the active decks use."
  def free_cards do
    owned =
      "decks/collection.csv"
      |> File.stream!()
      |> CSV.decode!(headers: true)
      |> Enum.reduce(%{}, fn row, acc ->
        Map.update(acc, normalize(row["Name"]), count(row["Count"]), &(&1 + count(row["Count"])))
      end)

    DeckManager.deck_names()
    |> Enum.flat_map(&deck_cards/1)
    |> Enum.reduce(owned, fn {name, n}, acc -> Map.update(acc, name, 0, &max(&1 - n, 0)) end)
  end

  defp deck_cards(deck) do
    path = "decks/#{deck}.txt"

    if File.exists?(path) do
      path
      |> File.read!()
      |> String.split("\n")
      |> Enum.flat_map(fn line ->
        case Regex.run(~r/^(\d+) (.+?) \(/, String.trim(line)) do
          [_, n, name] -> [{normalize(name), String.to_integer(n)}]
          nil -> []
        end
      end)
    else
      []
    end
  end

  defp count(""), do: 0
  defp count(n), do: String.to_integer(n)

  defp normalize(name), do: name |> String.replace(" / ", " // ") |> String.trim()

  # Each card's cheapest price among the Jumpstart printings we priced.
  @doc false
  def card_prices do
    if File.exists?(@prices_path) do
      prices = @prices_path |> File.read!() |> Jason.decode!()

      Jumpstart.read()
      |> Enum.flat_map(fn row ->
        row["list"]
        |> File.read!()
        |> String.split("\n", trim: true)
        |> Enum.flat_map(fn line ->
          with [_, _, name, set, number] <- Regex.run(~r/^(\d+) (.+) \((\w+)\) (\S+)$/, line),
               %{} = p <- prices["#{String.downcase(set)}/#{number}"],
               each when is_number(each) <- p["eur"] || p["usd"] do
            [{name, each}]
          else
            _ -> []
          end
        end)
      end)
      |> Enum.reduce(%{}, fn {name, p}, acc -> Map.update(acc, name, p, &min(&1, p)) end)
    else
      %{}
    end
  end
end
