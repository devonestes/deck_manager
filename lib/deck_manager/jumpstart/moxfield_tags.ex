defmodule DeckManager.Jumpstart.MoxfieldTags do
  @moduledoc """
  Tags every card in the battle box's Moxfield deck with the pack it belongs
  to, for pasting back into Moxfield's bulk edit so the deck can be grouped by
  pack.

  Reads the downloaded deck (`decks/jumpstart_battle_box.txt`, kept fresh by
  `mix download`) and the packs you own from `jumpstart/packs.csv`. Every pack
  card gets a printing you actually own and no other active deck lists: the
  deck's current printing when that qualifies, otherwise the pack's own set,
  otherwise whatever you have most of (foil-only copies get `*F*`). Lands are
  left as they are. Tags look like `#W-Legion` — the pack's
  color, then its theme, with a set code added when two owned packs share a
  theme. A card used by two packs gets both tags; basics and Thriving lands get
  `#Lands`.

  Moxfield counts an entry's whole quantity in every tag group it's in, so a
  `2 Starlight Snare #U-Bookworms #U-Soaring` entry makes both packs look 13
  cards big. Where you own different printings of a shared card, each pack gets
  its own printing and entry. Copies of the same printing can't be split —
  Moxfield keeps one entry per printing — so those stay shared and are reported.

  Cards whose deck name isn't their card name (Final Fantasy printings like
  "Squall Leonhart" for Danitha Capashen) are matched by set and collector
  number on Scryfall.
  """

  alias DeckManager.{Jumpstart, Scryfall}
  alias DeckManager.Jumpstart.Buylist

  @deck "decks/jumpstart_battle_box.txt"
  @basics ~w(Plains Island Swamp Mountain Forest Wastes)
  @land_tag "Lands"

  @doc """
  Returns `%{lines, untagged, missing, shared, unowned}`: the tagged deck lines;
  deck lines no pack claims; pack cards the deck doesn't have (name => count);
  entries left shared between packs; and pack cards with no free copy in the
  collection, which keep the deck's printing.
  """
  def build(opts \\ []) do
    deck = Keyword.get_lazy(opts, :deck, fn -> File.read!(@deck) end)
    packs = Keyword.get_lazy(opts, :packs, &owned_packs/0)
    resolve = Keyword.get(opts, :resolve, &resolve_name/2)
    available = Keyword.get_lazy(opts, :printings, &free_printings/0)

    shared_themes = shared_themes(packs)
    queues = tag_queues(packs)
    pack_sets = Map.new(packs, fn {row, _} -> {pack_tag(row, shared_themes), row["set"]} end)

    acc = %{
      lines: [],
      untagged: [],
      shared: [],
      unowned: [],
      queues: queues,
      available: available
    }

    acc =
      deck
      |> String.split("\n", trim: true)
      |> Enum.reduce(acc, fn line, acc ->
        case parse(line) do
          nil -> add_lines(acc, [line])
          parsed -> render(acc, line, parsed, resolve, pack_sets)
        end
      end)

    missing = for {name, tags} <- acc.queues, tags != [], into: %{}, do: {name, length(tags)}

    %{
      lines: Enum.reverse(acc.lines),
      untagged: Enum.reverse(acc.untagged),
      missing: missing,
      shared: Enum.reverse(acc.shared),
      unowned: Enum.reverse(acc.unowned)
    }
  end

  defp render(acc, line, {count, name, set, number}, resolve, pack_sets) do
    cond do
      name in @basics or String.starts_with?(name, "Thriving ") ->
        add_lines(acc, [tag_line(line, [@land_tag])])

      real = claimed_name(name, set, number, acc.queues, resolve) ->
        {tags, rest} = Enum.split(acc.queues[real], count)
        acc = %{acc | queues: Map.put(acc.queues, real, rest)}
        assign(acc, real, tags, {String.downcase(set), number}, pack_sets)

      true ->
        acc |> add_lines([line]) |> Map.update!(:untagged, &[line | &1])
    end
  end

  defp claimed_name(name, set, number, queues, resolve) do
    cond do
      Map.has_key?(queues, name) ->
        name

      true ->
        case resolve.(set, number) do
          real when is_binary(real) and is_map_key(queues, real) -> real
          _ -> nil
        end
    end
  end

  # Give each copy an owned printing, then write one entry per printing. A
  # copy prefers a printing no other pack has taken for this card (so packs
  # sharing a card get separate entries), then the deck's current printing,
  # then the pack's own set, then whichever you have most of.
  defp assign(acc, name, tags, deck_printing, pack_sets) do
    {picks, available} =
      Enum.reduce(tags, {[], acc.available}, fn tag, {picks, available} ->
        others = for {t, p} <- picks, t != tag, into: MapSet.new(), do: p.key
        pack_set = pack_sets |> Map.get(tag, "") |> String.downcase()

        choice =
          available
          |> Map.get(name, [])
          |> Enum.filter(&(&1.count > 0))
          |> Enum.min_by(
            &{MapSet.member?(others, &1.key), &1.key != deck_printing,
             elem(&1.key, 0) != pack_set, -&1.count},
            fn -> nil end
          )

        case choice do
          nil ->
            {[{tag, %{key: deck_printing, foil: false, owned: false}} | picks], available}

          p ->
            left = Map.update!(available, name, &decrement(&1, p))
            {[{tag, Map.put(p, :owned, true)} | picks], left}
        end
      end)

    picks = Enum.reverse(picks)
    order = picks |> Enum.map(fn {_tag, p} -> {p.key, p.foil} end) |> Enum.uniq()

    entries =
      picks
      |> Enum.group_by(fn {_tag, p} -> {p.key, p.foil} end)
      |> Enum.sort_by(fn {k, _} -> Enum.find_index(order, &(&1 == k)) end)
      |> Enum.map(fn {{{set, number}, foil}, group} ->
        tags = group |> Enum.map(&elem(&1, 0)) |> Enum.uniq()
        line = "#{length(group)} #{name} (#{String.upcase(set)}) #{number}#{if foil, do: " *F*"}"
        {tag_line(line, tags), length(tags) > 1, Enum.all?(group, fn {_, p} -> p.owned end)}
      end)

    lines = Enum.map(entries, &elem(&1, 0))

    %{
      add_lines(acc, lines)
      | available: available,
        shared: for({l, true, _} <- entries, do: l) ++ acc.shared,
        unowned: for({l, _, false} <- entries, do: l) ++ acc.unowned
    }
  end

  defp decrement(printings, p) do
    Enum.map(printings, fn q -> if q == p, do: %{q | count: q.count - 1}, else: q end)
  end

  defp add_lines(acc, lines), do: %{acc | lines: Enum.reverse(lines) ++ acc.lines}

  @doc "Each pack's tag: color and theme, plus set when two packs share a theme."
  def pack_tag(row, shared_themes) do
    base =
      "#{row["color"]}-#{row["theme"] |> String.replace(~r/[^\w']+/u, "-") |> String.trim("-")}"

    if MapSet.member?(shared_themes, Jumpstart.theme_key(row)),
      do: "#{base}-#{row["set"]}",
      else: base
  end

  defp shared_themes(packs) do
    packs
    |> Enum.frequencies_by(fn {row, _need} -> Jumpstart.theme_key(row) end)
    |> Enum.filter(fn {_, n} -> n > 1 end)
    |> MapSet.new(&elem(&1, 0))
  end

  # name => one tag per copy the packs need, in pack order.
  defp tag_queues(packs) do
    shared = shared_themes(packs)

    packs
    |> Enum.flat_map(fn {row, need} ->
      tag = pack_tag(row, shared)
      Enum.flat_map(need, fn {name, n} -> List.duplicate({name, tag}, n) end)
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  defp tag_line(line, []), do: line
  defp tag_line(line, tags), do: line <> " " <> Enum.map_join(tags, " ", &("#" <> &1))

  defp parse(line) do
    case Regex.run(~r/^(\d+) (.+?) \((\w+)\) (\S+)/, String.trim(line)) do
      [_, n, name, set, number] ->
        {String.to_integer(n), String.replace(name, " / ", " // "), set, number}

      nil ->
        nil
    end
  end

  defp owned_packs do
    Jumpstart.read()
    |> Jumpstart.box()
    |> Enum.filter(&Jumpstart.owned?/1)
    |> Enum.map(&{&1, Buylist.needs(&1)})
  end

  # The box's own deck doesn't count as "another deck".
  @box_deck "jumpstart_battle_box"

  # name => [%{key: {set, number}, foil, count}]: your copies of each printing,
  # less the ones your other active decks list.
  defp free_printings do
    used =
      (DeckManager.deck_names() -- [@box_deck])
      |> Enum.flat_map(fn deck ->
        path = "decks/#{deck}.txt"
        if File.exists?(path), do: path |> File.read!() |> String.split("\n"), else: []
      end)
      |> Enum.flat_map(fn line ->
        case parse(line) do
          {n, name, set, number} -> [{{name, {String.downcase(set), number}}, n}]
          nil -> []
        end
      end)
      |> Enum.reduce(%{}, fn {k, n}, acc -> Map.update(acc, k, n, &(&1 + n)) end)

    "decks/collection.csv"
    |> File.stream!()
    |> CSV.decode!(headers: true)
    |> Enum.reduce(%{}, fn row, acc ->
      name = String.replace(row["Name"], " / ", " // ")
      key = {String.downcase(row["Edition"]), row["Collector Number"]}
      foil = row["Foil"] not in [nil, ""]
      n = String.to_integer(row["Count"] || "0")
      Map.update(acc, {name, key, foil}, n, &(&1 + n))
    end)
    |> Enum.reduce({%{}, used}, fn {{name, key, foil}, n}, {acc, used} ->
      # Take other decks' copies out of the non-foils first.
      taken = min(n, Map.get(used, {name, key}, 0))
      used = Map.update(used, {name, key}, 0, &(&1 - taken))
      p = %{key: key, foil: foil, count: n - taken}
      {Map.update(acc, name, [p], &[p | &1]), used}
    end)
    |> elem(0)
  end

  defp resolve_name(set, number) do
    case Scryfall.card_by_set_number(set, number) do
      {:ok, %{"name" => name}} -> name
      _ -> nil
    end
  end
end
