defmodule Doppelgang.SeventeenLands do
  @moduledoc """
  Reads 17Lands' public draft data for a set (`game_data_public.<SET>.PremierDraft.csv.gz`
  and `draft_data_public.<SET>.PremierDraft.csv.gz`) a row at a time, without holding a file
  in memory, and keeps what drafting needs.

  Data from 17lands.com, CC BY 4.0.

  `load_decks/1` gives one record per deck (a `draft_id` and `build_index`), folding its
  games together:

      %{draft_id, build, colours: "UB", splash: "", games, wins, rank, win_rate, n_games,
        cards: [{card_index, count}], gih: [{card_index, games_in_hand, wins_in_hand}]}

  `cards` are the maindeck's cards (basic lands included); a card is "in hand" in a game when it was
  in the opening hand or drawn. `load_picks/2` gives one record per draft:

      %{draft_id, rank, win_rate, n_games,
        picks: [{pack, pick, pack_card_indexes, chosen_index}]}

  in pick order; the pool before a pick is the earlier picks' cards. Cards are indexes into
  `names` (a list), so files stay small; `decode_deck/2` gives a deck's cards by name.
  A column's card name is mapped to Doppelgang's by `card_name/1`.

  ## Replay data

  `replay_data_public.<SET>.PremierDraft.csv.gz` has one row per game and about 2,500 columns
  (checked on FDN): the game (`draft_id`, `build_index`, `match_number`, `game_number`, `rank`,
  `main_colors`, `splash_colors`, `on_play`, `num_mulligans`, `opp_num_mulligans`, `opp_colors`,
  `num_turns`, `won`, `opening_hand`, `deck_<card>` counts, `user_game_win_rate_bucket`,
  `user_n_games_bucket`), game totals (`user_total_*`, `oppo_total_*`), and for each of
  the first 30 turns of each player (`user_turn_<k>` is the user's k-th turn, `oppo_turn_<k>`
  the opponent's k-th) these fields:

    * of the active player: `cards_drawn`, `cards_discarded`, `lands_played`, `creatures_cast`,
      `non_creatures_cast` (card lists), `creatures_attacked`, `creatures_blocked`,
      `creatures_unblocked`, `creatures_blocking`, `oppo_combat_damage_taken`,
      `user_combat_damage_taken`, `*_creatures_killed_combat`, `*_creatures_killed_non_combat`;
    * of either player, whoever's turn it is: `user_instants_sorceries_cast` and
      `oppo_instants_sorceries_cast` (so the user's instants on the opponent's turn),
      `user_abilities`, `oppo_abilities`, `user_mana_spent`, `oppo_mana_spent`;
    * at the end of the turn: `eot_{user,oppo}_cards_in_hand` (the user's hand as card ids, the
      opponent's as a count), `eot_*_lands_in_play`, `eot_*_creatures_in_play`,
      `eot_*_non_creatures_in_play` (card ids), `eot_user_life`, `eot_oppo_life`.

  Cards are Arena ids; `cards.csv` (17Lands' `analysis_data/cards/cards.csv`) maps them to a name, mana
  value and type line. Not recorded: which creature attacked or blocked which (only which cards),
  which targets, what the opponent held, and what the user could have done instead (a
  declined attack, a spell not cast). Those are inferred from the board and hand at the turn's
  start. `Doppelgang.SeventeenLands.Replays` keeps, per game and per turn segment, what the decisions depend on and result in as small integers.
  """

  # A deck's games-in-hand and wins-in-hand for a card are counted in one integer: games + wins * @win.
  @win 1_048_576
  @basics ["Plains", "Island", "Swamp", "Mountain", "Forest"]

  @doc "The values of one CSV line (`\"` quoting with `\"\"` for a quote), without its newline."
  def parse_line(line) do
    line = String.trim_trailing(line, "\n") |> String.trim_trailing("\r")

    if :binary.match(line, "\"") == :nomatch,
      do: :binary.split(line, ",", [:global]),
      else: quoted(line, [])
  end

  defp quoted("", acc), do: Enum.reverse(acc)

  defp quoted(<<?", rest::binary>>, acc) do
    {value, rest} = quoted_value(rest, [])

    case rest do
      "," -> Enum.reverse(["", value | acc])
      "," <> more -> quoted(more, [value | acc])
      _ -> quoted(rest, [value | acc])
    end
  end

  defp quoted(line, acc) do
    case :binary.split(line, ",") do
      [value, rest] -> quoted(rest, [value | acc])
      [value] -> Enum.reverse([value | acc])
    end
  end

  defp quoted_value(<<?", ?", rest::binary>>, acc), do: quoted_value(rest, [?" | acc])
  defp quoted_value(<<?", rest::binary>>, acc), do: {acc |> Enum.reverse() |> to_string(), rest}
  defp quoted_value(<<c::utf8, rest::binary>>, acc), do: quoted_value(rest, [c | acc])
  defp quoted_value("", acc), do: {acc |> Enum.reverse() |> to_string(), ""}

  @doc """
  Doppelgang's name for a 17Lands card name: 17Lands names a double-faced or split card
  `"Front // Back"`, Doppelgang by its front face (an adventure or prepare card by the card).
  """
  def card_name(name) do
    cond do
      Doppelgang.Card.card?(name) -> name
      true -> name |> String.split(" // ") |> hd()
    end
  end

  @doc "Whether a deck or draft record is a top player's: win-rate bucket and games bucket at least these."
  def top?(%{win_rate: rate, n_games: games}, min_rate, min_games),
    do: rate != nil and games != nil and rate >= min_rate - 1.0e-9 and games >= min_games

  @doc "Whether this name is a basic land (not recorded in decks)."
  def basic?(name), do: name in @basics

  defp rows(path) do
    path |> File.stream!([:compressed, read_ahead: 1_048_576], :line) |> Stream.map(&parse_line/1)
  end

  defp columns(header, prefix) do
    for {name, i} <- Enum.with_index(header), String.starts_with?(name, prefix) do
      {i, String.replace_prefix(name, prefix, "")}
    end
  end

  @doc """
  The decks in a game-data file: `{names, decks}`. `names` lists every card in the file
  (17Lands' own names, in column order); a deck's card indexes point into it.
  """
  def load_decks(path) do
    header = path |> rows() |> Enum.take(1) |> hd()
    body = path |> rows() |> Stream.drop(1)

    :ok = header_ok(header, ["draft_id", "main_colors", "won"])
    pos = fn name -> Enum.find_index(header, &(&1 == name)) end
    deck_cols = columns(header, "deck_")
    names = Enum.map(deck_cols, &elem(&1, 1))

    hand_cols =
      for {{di, _}, n} <- Enum.with_index(deck_cols) do
        {n, Enum.find_index(header, &(&1 == "opening_hand_" <> Enum.at(names, n))),
         Enum.find_index(header, &(&1 == "drawn_" <> Enum.at(names, n))), di}
      end

    fixed = %{
      draft: pos.("draft_id"),
      build: pos.("build_index"),
      colours: pos.("main_colors"),
      splash: pos.("splash_colors"),
      won: pos.("won"),
      rank: pos.("rank"),
      rate: pos.("user_game_win_rate_bucket"),
      games: pos.("user_n_games_bucket")
    }

    decks =
      Enum.reduce(body, %{}, fn row, decks ->
        row = List.to_tuple(row)
        key = {elem(row, fixed.draft), elem(row, fixed.build)}
        won = elem(row, fixed.won) == "True"

        decks =
          Map.update(
            decks,
            key,
            new_deck(row, fixed, hand_cols),
            &%{&1 | games: &1.games + 1, wins: &1.wins + bool(won)}
          )

        update_in(decks[key].gih, &add_gih(&1, row, hand_cols, won))
      end)

    decks =
      for {{draft, build}, d} <- decks do
        gih = for {i, x} <- Enum.sort(d.gih), do: {i, rem(x, @win), div(x, @win)}

        d
        |> Map.put(:draft_id, draft)
        |> Map.put(:build, String.to_integer(build))
        |> Map.put(:gih, gih)
      end

    {names, decks}
  end

  defp header_ok(header, needed) do
    case needed -- header do
      [] -> :ok
      missing -> raise ArgumentError, "missing columns #{inspect(missing)}"
    end
  end

  defp new_deck(row, f, hand_cols) do
    cards =
      for {n, _, _, di} <- hand_cols,
          count = String.to_integer(elem(row, di)),
          count > 0,
          do: {n, count}

    %{
      colours: elem(row, f.colours),
      splash: elem(row, f.splash),
      games: 1,
      wins: 0,
      rank: elem(row, f.rank),
      win_rate: to_float(elem(row, f.rate)),
      n_games: to_float(elem(row, f.games)),
      cards: cards,
      gih: %{}
    }
    |> then(fn d -> %{d | wins: bool(elem(row, f.won) == "True")} end)
  end

  defp add_gih(gih, row, hand_cols, won) do
    Enum.reduce(hand_cols, gih, fn {n, oh, dr, _}, acc ->
      if elem(row, oh) != "0" or elem(row, dr) != "0" do
        Map.update(acc, n, 1 + bool(won) * @win, &(&1 + 1 + bool(won) * @win))
      else
        acc
      end
    end)
  end

  defp bool(true), do: 1
  defp bool(false), do: 0

  defp to_float(""), do: nil

  defp to_float(text) do
    case Float.parse(text) do
      {x, _} -> x
      :error -> nil
    end
  end

  @doc """
  The picks in a draft-data file, for the drafts `keep?` accepts (a function of the draft id):
  `{names, drafts}`. Rows of drafts not kept are skipped after reading only their id.
  """
  def load_picks(path, keep?) do
    stream = File.stream!(path, [:compressed, read_ahead: 1_048_576], :line)
    header = stream |> Enum.take(1) |> hd() |> parse_line()
    :ok = header_ok(header, ["draft_id", "pack_number", "pick_number", "pick"])
    pos = fn name -> Enum.find_index(header, &(&1 == name)) end
    width = length(header)
    pack_cols = columns(header, "pack_card_")
    names = Enum.map(pack_cols, &elem(&1, 1))
    index = names |> Enum.with_index() |> Map.new()

    fixed = %{
      pack: pos.("pack_number"),
      pick: pos.("pick_number"),
      chosen: pos.("pick"),
      rank: pos.("rank"),
      rate: pos.("user_game_win_rate_bucket"),
      games: pos.("user_n_games_bucket")
    }

    pack_cols = for {i, _} <- pack_cols, do: i

    drafts =
      stream
      |> Stream.drop(1)
      |> Enum.reduce(%{}, fn line, acc ->
        id = draft_id(line)

        row = if keep?.(id), do: line |> parse_line() |> List.to_tuple()

        if row != nil and tuple_size(row) == width do
          pack = for {i, n} <- Enum.with_index(pack_cols), elem(row, i) != "0", do: n

          pick =
            {String.to_integer(elem(row, fixed.pack)), String.to_integer(elem(row, fixed.pick)),
             pack, Map.fetch!(index, pick_column(elem(row, fixed.chosen), index))}

          Map.update(
            acc,
            id,
            %{
              draft_id: id,
              rank: elem(row, fixed.rank),
              win_rate: to_float(elem(row, fixed.rate)),
              n_games: to_float(elem(row, fixed.games)),
              picks: [pick]
            },
            &%{&1 | picks: [pick | &1.picks]}
          )
        else
          acc
        end
      end)

    drafts =
      for {_, d} <- drafts, do: %{d | picks: Enum.sort_by(d.picks, fn {p, k, _, _} -> {p, k} end)}

    {names, drafts}
  end

  # The third value of a line (after the expansion and event type).
  defp draft_id(line) do
    [_, rest] = :binary.split(line, ",")
    [_, rest] = :binary.split(rest, ",")
    [id | _] = :binary.split(rest, ",")
    id
  end

  defp pick_column(name, index) do
    if Map.has_key?(index, name),
      do: name,
      else: raise(ArgumentError, "unknown pick #{inspect(name)}")
  end

  @doc """
  The final maindeck of each draft `keep?` accepts, from a game-data file: `%{draft_id =>
  %{colours, games, cards: %{doppelgang_name => count}}}`, the build with the most games
  (basic lands left out). Rows of drafts not kept are skipped after reading their id only.
  """
  def load_final_decks(path, keep?) do
    stream = File.stream!(path, [:compressed, read_ahead: 1_048_576], :line)
    header = stream |> Enum.take(1) |> hd() |> parse_line()
    :ok = header_ok(header, ["draft_id", "main_colors", "build_index"])
    deck_cols = columns(header, "deck_")
    colours = Enum.find_index(header, &(&1 == "main_colors"))
    build = Enum.find_index(header, &(&1 == "build_index"))

    stream
    |> Stream.drop(1)
    |> Enum.reduce(%{}, fn line, acc ->
      id = game_draft_id(line)

      row = if keep?.(id), do: line |> parse_line() |> List.to_tuple()

      if row != nil and tuple_size(row) == length(header) do
        key = {id, elem(row, build)}
        Map.update(acc, key, {1, row}, fn {n, r} -> {n + 1, r} end)
      else
        acc
      end
    end)
    |> Enum.group_by(fn {{id, _}, _} -> id end)
    |> Map.new(fn {id, builds} ->
      {_, {games, row}} = Enum.max_by(builds, fn {_, {n, _}} -> n end)

      cards =
        for {i, name} <- deck_cols,
            n = count(elem(row, i)),
            n > 0,
            not basic?(name),
            reduce: %{},
            do: (acc -> Map.update(acc, card_name(name), n, &(&1 + n)))

      {id, %{colours: elem(row, colours), games: games, cards: cards}}
    end)
  end

  defp game_draft_id(line), do: draft_id(line)

  defp count(text) do
    case Integer.parse(text) do
      {n, _} -> n
      :error -> 0
    end
  end

  @doc "A deck's cards as `%{doppelgang_name => count}`, given the file's `names`."
  def decode_deck(%{cards: cards}, names) when is_tuple(names) do
    Map.new(cards, fn {i, n} -> {card_name(elem(names, i)), n} end)
  end

  def decode_deck(deck, names), do: decode_deck(deck, List.to_tuple(names))

  @doc """
  The names in `names` that Doppelgang has no card for (after `card_name/1`), basic lands
  excluded.
  """
  def unknown(names) do
    names
    |> Enum.reject(&basic?/1)
    |> Enum.map(&card_name/1)
    |> Enum.reject(&Doppelgang.Card.card?/1)
  end
end
