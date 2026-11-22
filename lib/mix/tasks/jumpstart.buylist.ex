defmodule Mix.Tasks.Jumpstart.Buylist do
  @shortdoc "Fewest cards to buy for N battle-box packs, equal per color"

  @moduledoc """
  Picks `N` packs from the battle box — `N / 5` of each color — that need the
  fewest cards bought, counting the packs you own first, and writes the cards
  to buy to `jumpstart/buylist.txt` (`1 Card Name` lines, which Cardmarket
  and Moxfield both import).

      mix jumpstart.buylist 20

  Cards in your active decks don't count as available. Packs only need their
  spells; the shared land sets cover basics and Thriving lands. See
  `DeckManager.Jumpstart.Buylist`.
  """

  use Mix.Task

  alias DeckManager.Jumpstart.Buylist

  @out "jumpstart/buylist.txt"

  @impl Mix.Task
  def run(args) do
    case Enum.map(args, &Integer.parse/1) do
      [{n, ""}] when n > 0 and rem(n, 5) == 0 ->
        Mix.Task.run("app.start")
        report(Buylist.plan(div(n, 5)), n)

      _ ->
        Mix.shell().error("usage: mix jumpstart.buylist <packs>   (a multiple of 5)")
    end
  end

  defp report(plan, n) do
    plan.packs
    |> Enum.chunk_by(& &1.color)
    |> Enum.each(fn [%{color: color} | _] = packs ->
      Mix.shell().info("\n#{color}")
      Enum.each(packs, &Mix.shell().info(pack_line(&1)))
    end)

    lines =
      plan.buy
      |> Enum.sort_by(fn {name, _} -> name end)
      |> Enum.map(fn {name, count} -> "#{count} #{name}" end)

    File.write!(@out, Enum.join(lines, "\n") <> "\n")

    total = plan.buy |> Map.values() |> Enum.sum()

    Mix.shell().info(
      "\n#{n} packs: buy #{total} cards (≈ €#{:erlang.float_to_binary(plan.cost / 1, decimals: 2)}) → #{@out}"
    )
  end

  defp pack_line(%{row: row, owned?: owned?, buy: buy}) do
    status =
      cond do
        owned? and buy == %{} -> "owned"
        owned? -> "owned, but in decks: " <> names(buy)
        buy == %{} -> "complete from collection"
        true -> "buy #{buy |> Map.values() |> Enum.sum()}: " <> names(buy)
      end

    "  #{if owned?, do: "●", else: "○"} #{String.pad_trailing("#{row["set"]} #{row["name"]}", 30)} #{status}"
  end

  defp names(buy) do
    buy
    |> Enum.sort()
    |> Enum.map_join(", ", fn
      {name, 1} -> name
      {name, n} -> "#{n}× #{name}"
    end)
  end
end
