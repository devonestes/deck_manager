defmodule Doppelgang.Card.Store do
  @moduledoc """
  Every card, face and token, read from oracle text at compile time (`Doppelgang.Oracle`) and kept
  packed: `Doppelgang.Card` asks for one by name.

  The texts are `priv/cards.txt` and the files in `priv/cards/` (one per cube, set or batch of cards, so
  work on different cards doesn't touch the same file). `all_*.txt` there are the cards no cube or set
  asked for (`core?/1`). A new file needs `mix compile --force`.

  There are far more cards than a game or a training run uses, so a card is only unpacked when it's first
  asked for, and then stays in `:persistent_term`, which costs as much to read as a literal and isn't
  copied either.
  """

  alias Doppelgang.{Card, Dungeon, Oracle}

  # The later files' tokens are the ones renamed when two are called the same (`Oracle.merge/3`),
  # so a set added later doesn't rename an older one's.
  order = fn file ->
    name = Path.basename(file)
    # (`set_foundations` was there before them.)
    name = String.replace_prefix(name, "set_foundations", "foundations")

    later =
      Enum.find_index(["neo_", "next_", "set_", "all_", "rule_c"], &String.starts_with?(name, &1))

    {if(later, do: later + 1, else: 0), String.starts_with?(name, "all_later"), file}
  end

  card_files = [
    Path.expand("../../../priv/cards.txt", __DIR__)
    | Path.expand("../../../priv/cards/*.txt", __DIR__) |> Path.wildcard() |> Enum.sort_by(order)
  ]

  for file <- card_files, do: @external_resource(file)

  # A card file added or removed is a change too (Mix asks this).
  @card_folder Path.expand("../../../priv/cards", __DIR__)
  @card_file_names @card_folder
                   |> File.ls!()
                   |> Enum.filter(&String.ends_with?(&1, ".txt"))
                   |> Enum.sort()

  @doc false
  def __mix_recompile__? do
    with {:ok, names} <- File.ls(@card_folder),
         do: Enum.sort(Enum.filter(names, &String.ends_with?(&1, ".txt"))) != @card_file_names,
         else: (_ -> false)
  end

  named? = fn file, start -> String.starts_with?(Path.basename(file), start) end

  # (What can't be read in any of them, told at once.)
  read = fn file ->
    try do
      {file, Oracle.read!(file)}
    rescue
      e in ArgumentError -> {:error, Exception.message(e)}
    end
  end

  all_read = Enum.map(card_files, read)

  case for({:error, message} <- all_read, do: message) do
    [] -> :ok
    messages -> raise ArgumentError, Enum.join(messages, "\n")
  end

  {others, core} =
    all_read
    |> Enum.split_with(fn {file, _} -> named?.(file, "all_") end)

  # A card of `all_*.txt` that a set or a cube has as well by now is that one's.
  had = Enum.flat_map(core, fn {_, %{cards: cards}} -> Map.keys(cards) end)

  others =
    for {file, read} <- others do
      kept = Map.drop(read.cards, had)
      gone = for {name, %{whole: whole}} <- read.faces, not is_map_key(kept, whole), do: name
      {file, %{read | cards: kept, faces: Map.drop(read.faces, gone)}}
    end

  merge = fn files, first ->
    Enum.reduce(files, first, fn {file, read}, acc ->
      Oracle.merge(acc, read, named?.(file, "set_") or named?.(file, "all_"))
    end)
  end

  core = merge.(tl(core), core |> hd() |> elem(1)) |> Oracle.merge(Oracle.dungeon(), true)
  all = merge.(others, core)

  {%{triggers: rooms}, cards} = Map.pop!(all.cards, Dungeon.name())
  @rooms Map.new(rooms, fn %{when: {:room, room}} = trigger -> {room, trigger} end)

  defaults = Card.__struct__()

  # A card as it is in a deck, hand or graveyard: `Card.off_battlefield/1`.
  elsewhere = fn
    %{elsewhere: nil} = card ->
      card

    %{elsewhere: there} = card ->
      %{
        card
        | types: card.types ++ there.types,
          subtypes: card.subtypes ++ there.subtypes,
          power: there.power,
          toughness: there.toughness,
          is_elsewhere: true
      }
  end

  # What differs from a card without anything.
  pack = fn attrs, finish ->
    case Map.keys(attrs) -- Map.keys(defaults) do
      [] -> :ok
      keys -> raise ArgumentError, "unknown card fields #{inspect(keys)}"
    end

    card = defaults |> Map.merge(attrs) |> finish.()

    card
    |> Map.from_struct()
    |> Map.filter(fn {k, v} -> Map.fetch!(defaults, k) !== v end)
    |> :erlang.term_to_binary([:compressed])
  end

  packed = fn map, finish -> Map.new(map, fn {name, c} -> {name, pack.(c, finish)} end) end

  @cards packed.(cards, elsewhere)
  @faces packed.(all.faces, elsewhere)
  @tokens all.tokens
          |> Map.new(fn {name, token} -> {name, Map.put(token, :name, name)} end)
          |> packed.(& &1)

  @extra Map.new(Map.keys(cards) -- Map.keys(core.cards), &{&1, true})
  @core_tokens Map.keys(core.tokens)

  # Every atom of the cards, so that all exist once this module is loaded, unpacked or not
  # (`String.to_existing_atom/1`).
  atoms = fn
    atoms, %_{} = struct, acc -> atoms.(atoms, Map.from_struct(struct), acc)
    atoms, map, acc when is_map(map) -> atoms.(atoms, Map.to_list(map), acc)
    atoms, [h | t], acc -> atoms.(atoms, t, atoms.(atoms, h, acc))
    atoms, tuple, acc when is_tuple(tuple) -> atoms.(atoms, Tuple.to_list(tuple), acc)
    _, atom, acc when is_atom(atom) -> Map.put(acc, atom, true)
    _, _, acc -> acc
  end

  @atoms atoms.(atoms, [cards, all.faces, all.tokens], %{}) |> Map.keys() |> Enum.sort()

  # An unpacked card belongs to this version of the cards (a server that reloads code).
  @version :erlang.phash2({@cards, @faces, @tokens}, 4_294_967_296)

  @doc "The card or face with this name, or nil."
  def card(name), do: unpacked({@version, name}, name, &packed_card/1)

  @doc "The token with this name, or nil."
  def token(name), do: unpacked({@version, :token, name}, name, &packed_token/1)

  defp unpacked(key, name, packed) do
    case :persistent_term.get(key, nil) do
      nil ->
        case packed.(name) do
          nil ->
            nil

          binary ->
            card = Map.merge(%Card{}, :erlang.binary_to_term(binary))
            # (Two processes that do this at once put the same.)
            :persistent_term.put(key, card)
            card
        end

      card ->
        card
    end
  end

  defp packed_card(name) do
    case @cards do
      %{^name => binary} -> binary
      _ -> Map.get(@faces, name)
    end
  end

  defp packed_token(name), do: Map.get(@tokens, name)

  @doc "Whether a card has this name (no face, no token)."
  def card?(name), do: is_map_key(@cards, name)

  @doc "Whether another face of a card has this name."
  def face?(name), do: is_map_key(@faces, name)

  @doc "Whether a token has this name."
  def token?(name), do: is_map_key(@tokens, name)

  @doc "Whether a card (`card?/1`) is one a cube or a set brought in."
  def core?(name), do: card?(name) and not is_map_key(@extra, name)

  @doc "Every card's name."
  def cards, do: Map.keys(@cards)

  @doc "Every token's name."
  def tokens, do: Map.keys(@tokens)

  @doc "The names of the tokens the `core?/1` cards make."
  def core_tokens, do: @core_tokens

  @doc "309.4c: the triggered ability of a room of `Doppelgang.Dungeon`."
  def room_ability(room), do: Map.fetch!(@rooms, room)

  @doc false
  def atoms, do: @atoms
end
