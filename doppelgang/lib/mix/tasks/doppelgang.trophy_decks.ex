defmodule Mix.Tasks.Doppelgang.TrophyDecks do
  @shortdoc "Saves trophy decks of top 17lands players to play the bot with"
  @moduledoc """
  `mix doppelgang.trophy_decks [--set fdn] [--count 100] [--seed 1]` picks `--count` decks
  that went 7 wins, built by top players (`Doppelgang.SeventeenLands.top?/3`), that the engine
  can play, spread evenly over the set's archetypes (`Doppelgang.PlayModel.archetype/2`), and
  saves them to `priv/trophy_decks/<set>.txt` (`Doppelgang.TrophyDecks`). Reads
  `data/17lands/<set>_decks.etf` (`mix doppelgang.seventeen_lands load`).
  Data from 17lands.com, CC BY 4.0.
  """
  use Mix.Task

  alias Doppelgang.{ArchetypeModel, Card, PlayModel, SeventeenLands, TrophyDecks}

  @impl true
  def run(args) do
    {opts, _} = OptionParser.parse!(args, strict: [set: :string, count: :integer, seed: :integer])
    Mix.Task.run("app.start")
    set = Keyword.get(opts, :set, "fdn")
    count = Keyword.get(opts, :count, 100)
    :rand.seed(:exsss, {Keyword.get(opts, :seed, 1), 7, 7})

    blob = "data/17lands/#{set}_decks.etf" |> File.read!() |> :erlang.binary_to_term()
    names = List.to_tuple(blob.names)

    labels =
      set |> ArchetypeModel.load() |> ArchetypeModel.archetypes() |> Map.new(&{&1.id, label(&1)})

    candidates =
      for d <- blob.decks,
          d.wins >= 7 and d.build == 0 and SeventeenLands.top?(d, 0.6, 50),
          cards = Enum.flat_map(d.cards, fn {i, k} -> List.duplicate(elem(names, i), k) end),
          length(cards) == 40 and Enum.all?(cards, &Card.card?/1),
          do: {d, cards}

    groups =
      candidates
      |> Enum.shuffle()
      |> Enum.group_by(fn {_, cards} -> PlayModel.archetype(set, cards) end)

    chosen = round_robin(Map.values(groups), count)

    decks =
      chosen
      |> Enum.with_index(1)
      |> Enum.map(fn {{d, cards}, i} ->
        id = PlayModel.archetype(set, cards)
        label = labels[id] || "mixed"
        colours = d.colours || ""

        played =
          if colours == "" or String.starts_with?(label, colours <> " "),
            do: "",
            else: ", #{colours}"

        {"#{i}. #{String.replace(label, "_", " ")} (7–#{round(d.games) - 7}#{played})", cards}
      end)

    File.mkdir_p!(Path.dirname(TrophyDecks.path(set)))
    File.write!("priv/trophy_decks/#{set}.txt", TrophyDecks.format(decks))

    Mix.shell().info(
      "#{length(candidates)} playable top-player trophy decks in #{map_size(groups)} archetypes; saved #{length(decks)}"
    )
  end

  defp label(a), do: a[:label] || a[:name] || "archetype #{a.id}"

  # One deck from each group in turn until `count`.
  defp round_robin(groups, count) do
    groups
    |> Stream.unfold(fn groups ->
      case Enum.reject(groups, &(&1 == [])) do
        [] -> nil
        live -> {Enum.map(live, &hd/1), Enum.map(live, &tl/1)}
      end
    end)
    |> Enum.flat_map(& &1)
    |> Enum.take(count)
  end
end
