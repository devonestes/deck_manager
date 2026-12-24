defmodule Doppelgang.SeventeenLands.Replays do
  @moduledoc """
  Reads 17Lands' public replay data (`replay_data_public.<SET>.PremierDraft.csv.gz`), one
  row per game, a row at a time and in parallel chunks, and keeps for each game what a
  play decision depends on and results in, as small integers. The columns are described in
  `Doppelgang.SeventeenLands`.

  Data from 17lands.com, CC BY 4.0.

  `load/3` gives `%{games: [game], fields: [atom]}` with, per kept game:

      %{draft_id, build, colours, splash, on_play, mulligans, opp_mulligans, num_turns,
        won, rank, win_rate, n_games, turns: [binary]}

  `turns` lists the turn segments in turn order from the first player's first turn: the
  active player's segment then the other's, so for a game on the play `user 1, oppo 1,
  user 2, ...` and on the draw `oppo 1, user 1, ...`. Use `segments/1` for `{who, k,
  %{field => integer}}` in that order. A segment holds the `fields/0` of that player's `k`th turn
  (a byte each; life is stored plus 100): what was done in it (cards drawn, lands
  played, creatures and other spells cast with their mana values, instants and sorceries
  either player cast, mana each spent, attackers, blocks, damage, creatures killed) and the
  state at its end (hands, lands, creatures, other permanents, life, and how many of the user's
  hand were spells, castable with the lands in play, instants, and castable with the mana left).
  """

  alias Doppelgang.SeventeenLands, as: SL

  @fields ~w(drawn lands_played creatures_cast creatures_mv spells_cast spells_mv is_cast
             is_mv instants_cast oppo_is_cast abilities_user abilities_oppo
             attacked blocked unblocked blocking damage_to_oppo damage_to_user user_died_combat
             oppo_died_combat user_died_other oppo_died_other mana_user mana_oppo hand
             hand_oppo lands lands_oppo creatures creatures_oppo permanents permanents_oppo
             life life_oppo hand_spells hand_castable hand_instants hand_stranded)a
  @width length(@fields) + 1
  @max_turns 30

  @doc "The fields of a turn segment, in order."
  def fields, do: @fields

  @doc "Bytes in a stored segment."
  def width, do: @width

  @doc """
  `cards.csv` as `%{arena_id => {mana_value, kind}}` with `kind` the bits 1 creature, 2 instant,
  4 land.
  """
  def card_info(path) do
    path
    |> File.stream!(:line)
    |> Stream.drop(1)
    |> Map.new(fn line ->
      [id, _set, _name, _rarity, _colours, mv, types | _] = SL.parse_line(line)
      {id, {mana_value(mv), kind(types)}}
    end)
  end

  defp mana_value(text) do
    case Float.parse(text) do
      {x, _} -> round(x)
      :error -> 0
    end
  end

  defp kind(types) do
    bit = fn word, value -> if String.contains?(types, word), do: value, else: 0 end
    bit.("Creature", 1) + bit.("Instant", 2) + bit.("Land", 4)
  end

  @doc """
  The games in a replay file whose user `keep?` accepts (a function of `%{win_rate, n_games, rank}`);
  other rows are skipped after splitting the line. `info` is `card_info/1`. Options:
  `:workers` (default 4), `:limit` (stop after that many lines, for tests).
  """
  def load(path, info, keep?, opts \\ []) do
    stream = File.stream!(path, [:compressed, read_ahead: 1_048_576], :line)
    header = stream |> Enum.take(1) |> hd() |> SL.parse_line()

    needed = [
      "draft_id",
      "build_index",
      "won",
      "on_play",
      "num_turns",
      "user_game_win_rate_bucket"
    ]

    case needed -- header do
      [] -> :ok
      missing -> raise ArgumentError, "missing columns #{inspect(missing)}"
    end

    ctx = context(header, info, keep?)
    body = stream |> Stream.drop(1)
    body = if opts[:limit], do: Stream.take(body, opts[:limit]), else: body

    games =
      body
      |> Stream.chunk_every(200)
      |> Task.async_stream(fn lines -> Enum.flat_map(lines, &game(&1, ctx)) end,
        max_concurrency: Keyword.get(opts, :workers, Doppelgang.Workers.default()),
        ordered: false,
        timeout: :infinity
      )
      |> Enum.flat_map(fn {:ok, games} -> games end)

    %{games: games, fields: @fields}
  end

  defp context(header, info, keep?) do
    index = header |> Enum.with_index() |> Map.new()
    at = fn name -> Map.fetch!(index, name) end

    segment_cols =
      for k <- 1..@max_turns, who <- ["user", "oppo"] do
        prefix = "#{who}_turn_#{k}_"
        c = fn name -> Map.get(index, prefix <> name) end
        c
      end

    segment_cols =
      for c <- segment_cols do
        %{
          drawn: c.("cards_drawn"),
          lands: c.("lands_played"),
          creatures: c.("creatures_cast"),
          spells: c.("non_creatures_cast"),
          user_is: c.("user_instants_sorceries_cast"),
          oppo_is: c.("oppo_instants_sorceries_cast"),
          user_abil: c.("user_abilities"),
          oppo_abil: c.("oppo_abilities"),
          attacked: c.("creatures_attacked"),
          blocked: c.("creatures_blocked"),
          unblocked: c.("creatures_unblocked"),
          blocking: c.("creatures_blocking"),
          dmg_oppo: c.("oppo_combat_damage_taken"),
          dmg_user: c.("user_combat_damage_taken"),
          ukc: c.("user_creatures_killed_combat"),
          okc: c.("oppo_creatures_killed_combat"),
          ukn: c.("user_creatures_killed_non_combat"),
          okn: c.("oppo_creatures_killed_non_combat"),
          mana_user: c.("user_mana_spent"),
          mana_oppo: c.("oppo_mana_spent"),
          hand: c.("eot_user_cards_in_hand"),
          hand_oppo: c.("eot_oppo_cards_in_hand"),
          lands_in: c.("eot_user_lands_in_play"),
          lands_oppo: c.("eot_oppo_lands_in_play"),
          creat: c.("eot_user_creatures_in_play"),
          creat_oppo: c.("eot_oppo_creatures_in_play"),
          perm: c.("eot_user_non_creatures_in_play"),
          perm_oppo: c.("eot_oppo_non_creatures_in_play"),
          life: c.("eot_user_life"),
          life_oppo: c.("eot_oppo_life")
        }
      end

    %{
      info: info,
      keep?: keep?,
      draft: at.("draft_id"),
      build: at.("build_index"),
      colours: at.("main_colors"),
      splash: at.("splash_colors"),
      on_play: at.("on_play"),
      mulls: at.("num_mulligans"),
      opp_mulls: at.("opp_num_mulligans"),
      turns: at.("num_turns"),
      won: at.("won"),
      rank: at.("rank"),
      rate: at.("user_game_win_rate_bucket"),
      games: at.("user_n_games_bucket"),
      segments: List.to_tuple(segment_cols)
    }
  end

  defp game(line, ctx) do
    row = line |> SL.parse_line() |> List.to_tuple()

    top = %{
      win_rate: float(elem(row, ctx.rate)),
      n_games: float(elem(row, ctx.games)),
      rank: elem(row, ctx.rank)
    }

    if ctx.keep?.(top) do
      on_play = elem(row, ctx.on_play) == "True"

      turns =
        for k <- 1..@max_turns, order <- if(on_play, do: [0, 1], else: [1, 0]) do
          segment(row, elem(ctx.segments, (k - 1) * 2 + order), ctx.info)
        end
        |> trim()

      [
        %{
          draft_id: elem(row, ctx.draft),
          build: int(elem(row, ctx.build)),
          colours: elem(row, ctx.colours),
          splash: elem(row, ctx.splash),
          on_play: on_play,
          mulligans: int(elem(row, ctx.mulls)),
          opp_mulligans: int(elem(row, ctx.opp_mulls)),
          num_turns: int(elem(row, ctx.turns)),
          won: elem(row, ctx.won) == "True",
          rank: top.rank,
          win_rate: top.win_rate,
          n_games: top.n_games,
          turns: turns
        }
      ]
    else
      []
    end
  end

  defp trim(turns) do
    turns
    |> Enum.reverse()
    |> Enum.drop_while(&(binary_part(&1, 0, 1) == <<0>>))
    |> Enum.reverse()
  end

  defp segment(row, c, info) do
    value = fn key -> if c[key], do: elem(row, c[key]), else: "" end

    # A turn that did not happen is filled with zeros (a life total of 0.0 for both players).
    if int(value.(:life)) == 0 and int(value.(:life_oppo)) == 0 do
      :binary.copy(<<0>>, @width)
    else
      ids = fn key -> ids(value.(key)) end
      cards = fn key -> Enum.map(ids.(key), &Map.get(info, &1, {0, 0})) end
      mv = fn list -> list |> Enum.map(&elem(&1, 0)) |> Enum.sum() end
      creatures = cards.(:creatures)
      spells = cards.(:spells)
      user_is = cards.(:user_is)
      hand = cards.(:hand)
      lands_in = length(ids.(:lands_in))
      spells_in_hand = Enum.filter(hand, fn {_, kind} -> Bitwise.band(kind, 4) == 0 end)
      castable = Enum.filter(spells_in_hand, fn {m, _} -> m <= lands_in end)
      left = max(lands_in - int(value.(:mana_user)), 0)
      stranded = Enum.count(spells_in_hand, fn {m, _} -> m <= left end)

      instants =
        Enum.count(user_is, fn {_, kind} -> Bitwise.band(kind, 2) != 0 end)

      hand_instants =
        Enum.count(castable, fn {_, kind} -> Bitwise.band(kind, 2) != 0 end)

      values = [
        length(ids.(:drawn)),
        length(ids.(:lands)),
        length(creatures),
        mv.(creatures),
        length(spells),
        mv.(spells),
        length(user_is),
        mv.(user_is),
        instants,
        length(ids.(:oppo_is)),
        length(ids.(:user_abil)),
        length(ids.(:oppo_abil)),
        length(ids.(:attacked)),
        length(ids.(:blocked)),
        length(ids.(:unblocked)),
        length(ids.(:blocking)),
        int(value.(:dmg_oppo)),
        int(value.(:dmg_user)),
        length(ids.(:ukc)),
        length(ids.(:okc)),
        length(ids.(:ukn)),
        length(ids.(:okn)),
        int(value.(:mana_user)),
        int(value.(:mana_oppo)),
        length(hand),
        int(value.(:hand_oppo)),
        lands_in,
        length(ids.(:lands_oppo)),
        length(ids.(:creat)),
        length(ids.(:creat_oppo)),
        length(ids.(:perm)),
        length(ids.(:perm_oppo)),
        int(value.(:life)) + 100,
        int(value.(:life_oppo)) + 100,
        length(spells_in_hand),
        length(castable),
        hand_instants,
        stranded
      ]

      for v <- [1 | values], into: <<>>, do: <<min(max(v, 0), 255)>>
    end
  end

  defp ids(""), do: []
  defp ids(text), do: :binary.split(text, "|", [:global])

  defp int(text) do
    case Float.parse(text) do
      {x, _} -> round(x)
      :error -> 0
    end
  end

  defp float(""), do: nil

  defp float(text) do
    case Float.parse(text) do
      {x, _} -> x
      :error -> nil
    end
  end

  @doc """
  A game's turn segments in order as `{who, k, %{field => integer}}` with `who` `:user` or
  `:oppo`, `k` the player's own turn number (from 1), life back to its real value. Segments
  that did not happen are left out.
  """
  def segments(%{turns: turns, on_play: on_play}) do
    order = if on_play, do: [:user, :oppo], else: [:oppo, :user]

    turns
    |> Enum.with_index()
    |> Enum.flat_map(fn {bin, i} ->
      <<present, rest::binary>> = bin

      if present == 1 do
        values = rest |> :binary.bin_to_list() |> then(&Enum.zip(@fields, &1)) |> Map.new()
        values = %{values | life: values.life - 100, life_oppo: values.life_oppo - 100}
        [{Enum.at(order, rem(i, 2)), div(i, 2) + 1, values}]
      else
        []
      end
    end)
  end
end
